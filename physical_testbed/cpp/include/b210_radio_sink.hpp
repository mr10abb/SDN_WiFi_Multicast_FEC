#ifndef SDN_TESTBED_B210_RADIO_SINK_HPP
#define SDN_TESTBED_B210_RADIO_SINK_HPP

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "b210_awgn_types.hpp"

namespace sdn_testbed::rf {

struct TxBurstMetadata {
    bool   has_time_spec  = false;
    double time_spec_sec  = 0.0;
    bool   start_of_burst = false;
    bool   end_of_burst   = false;
};

enum class AsyncEventKind : uint8_t {
    NONE       = 0,
    BURST_ACK  = 1,
    UNDERFLOW  = 2,
    TIME_ERROR = 3,
    SEQ_ERROR  = 4,
    OTHER      = 5,
};

struct RadioAsyncEvent {
    AsyncEventKind kind          = AsyncEventKind::NONE;
    bool           has_time_spec = false;
    double         time_spec_sec = 0.0;
};

class IB210RadioSink {
public:
    virtual ~IB210RadioSink() = default;

    virtual bool Open(const B210AppConfig& cfg,
                      const LiveNoiseParams& initial,
                      TuneReport& out_report,
                      std::string& out_err) = 0;
    virtual void Close() = 0;

    virtual bool SetGainDb(double gain_db, std::string& out_err) = 0;
    virtual bool Tune(double freq_hz,
                      double lo_offset_hz,
                      double analog_bw_hz,
                      TuneReport& out_report,
                      std::string& out_err) = 0;

    virtual size_t SendBurst(const ComplexSc16* samples,
                             size_t num_samples,
                             const TxBurstMetadata& meta,
                             double timeout_sec = 0.5) = 0;

    virtual RadioAsyncEvent RecvAsyncEvent(int timeout_ms) = 0;
    virtual double GetTimeNowSec() const = 0;
    virtual double GetActualGainDb() const = 0;

    virtual bool IsVirtualClock() const { return false; }
    virtual void AdvanceVirtualTimeTo(double /*target_sec*/) {}
    virtual void NotifyStop() {}
};

class MockB210RadioSink final : public IB210RadioSink {
public:
    struct TraceEvent {
        std::string op;
        double      arg1 = 0.0;
        double      arg2 = 0.0;
        double      arg3 = 0.0;
    };

    struct ChunkRecord {
        TxBurstMetadata meta;
        size_t          num_samples = 0;
        bool            all_zero    = false;
    };

    struct LogicalBurstRecord {
        bool                     has_time_spec    = false;
        double                   time_spec_sec    = 0.0;
        bool                     saw_sob          = false;
        bool                     saw_eob          = false;
        size_t                   total_samples    = 0;
        size_t                   chunk_count      = 0;
        double                   gain_db_at_send  = 0.0;
        ComplexSc16              first_sample{};
        ComplexSc16              last_sample{};
        std::vector<ComplexSc16> samples;  // Populated while total captured < cap
    };

    explicit MockB210RadioSink(bool virtual_clock = false,
                               size_t max_captured_samples = 4000000U)
        : virtual_clock_(virtual_clock),
          max_captured_samples_(max_captured_samples) {}

    void SetVirtualClockMode(bool enabled) {
        std::lock_guard<std::mutex> lk(mtx_);
        virtual_clock_ = enabled;
    }

    bool Open(const B210AppConfig& cfg,
              const LiveNoiseParams& initial,
              TuneReport& out_report,
              std::string& out_err) override {
        (void)out_err;
        std::lock_guard<std::mutex> lk(mtx_);
        trace_.clear();
        chunks_.clear();
        logical_bursts_.clear();
        captured_samples_count_ = 0U;
        in_open_burst_ = false;
        stopping_ = false;
        virtual_time_sec_ = 0.0;
        max_gain_db_ = cfg.max_gain_db;

        // Mirror exact 9-step UHD AD9361 initialization sequence
        trace_.push_back({"set_subdev", 0.0, 0.0, 0.0});
        trace_.push_back({"set_antenna", 0.0, 0.0, 0.0});
        trace_.push_back({"set_clock_source", 0.0, 0.0, 0.0});

        // Mandatory silent gain BEFORE rate/tune
        actual_gain_db_ = 0.0;
        trace_.push_back({"set_gain", 0.0, 0.0, 0.0});

        actual_rate_hz_ = cfg.sample_rate_hz;
        trace_.push_back({"set_rate", actual_rate_hz_, 0.0, 0.0});

        actual_analog_bw_hz_ = ComputeRequiredAnalogBwHz(
            cfg.sample_rate_hz, cfg.noise_bw_hz, cfg.lo_offset_hz, cfg.analog_bw_hz);
        trace_.push_back({"set_analog_bw", actual_analog_bw_hz_, 0.0, 0.0});

        actual_rf_freq_hz_ = initial.freq_hz + cfg.lo_offset_hz;
        actual_dsp_freq_hz_ = cfg.lo_offset_hz;
        trace_.push_back({"tune", initial.freq_hz, cfg.lo_offset_hz, actual_analog_bw_hz_});

        lo_locked_ = true;
        trace_.push_back({"lo_lock_poll", 1.0, 0.0, 0.0});
        trace_.push_back({"settle", 50.0, 0.0, 0.0});

        time_origin_ = std::chrono::steady_clock::now();
        trace_.push_back({"set_time_now", 0.0, 0.0, 0.0});
        opened_ = true;

        if (IsWaveformActive(initial)) {
            actual_gain_db_ = std::clamp(initial.gain_db, 0.0, max_gain_db_);
            trace_.push_back({"set_gain", actual_gain_db_, 0.0, 0.0});
        }

        out_report.actual_rf_freq_hz = actual_rf_freq_hz_;
        out_report.actual_dsp_freq_hz = actual_dsp_freq_hz_;
        out_report.actual_rate_hz = actual_rate_hz_;
        out_report.actual_analog_bw_hz = actual_analog_bw_hz_;
        out_report.lo_locked = lo_locked_;
        return true;
    }

    void Close() override {
        std::lock_guard<std::mutex> lk(mtx_);
        stopping_ = true;
        if (opened_) {
            actual_gain_db_ = 0.0;
            trace_.push_back({"close", 0.0, 0.0, 0.0});
            opened_ = false;
        }
        async_cv_.notify_all();
    }

    void NotifyStop() override {
        std::lock_guard<std::mutex> lk(mtx_);
        stopping_ = true;
        async_cv_.notify_all();
    }

    bool SetGainDb(double gain_db, std::string& out_err) override {
        std::lock_guard<std::mutex> lk(mtx_);
        if (!opened_) {
            out_err = "MockB210RadioSink is not open";
            return false;
        }
        actual_gain_db_ = std::clamp(gain_db, 0.0, max_gain_db_);
        trace_.push_back({"set_gain", actual_gain_db_, 0.0, 0.0});
        return true;
    }

    bool Tune(double freq_hz,
              double lo_offset_hz,
              double analog_bw_hz,
              TuneReport& out_report,
              std::string& out_err) override {
        std::lock_guard<std::mutex> lk(mtx_);
        if (!opened_) {
            out_err = "MockB210RadioSink is not open";
            return false;
        }
        if (analog_bw_hz > 0.0) {
            actual_analog_bw_hz_ = std::clamp(analog_bw_hz, 200.0e3, 56.0e6);
            trace_.push_back({"set_analog_bw", actual_analog_bw_hz_, 0.0, 0.0});
        }
        actual_rf_freq_hz_ = freq_hz + lo_offset_hz;
        actual_dsp_freq_hz_ = lo_offset_hz;
        lo_locked_ = true;
        trace_.push_back({"tune", freq_hz, lo_offset_hz, actual_analog_bw_hz_});
        trace_.push_back({"lo_lock_poll", 1.0, 0.0, 0.0});
        trace_.push_back({"settle", 50.0, 0.0, 0.0});

        out_report.actual_rf_freq_hz = actual_rf_freq_hz_;
        out_report.actual_dsp_freq_hz = actual_dsp_freq_hz_;
        out_report.actual_rate_hz = actual_rate_hz_;
        out_report.actual_analog_bw_hz = actual_analog_bw_hz_;
        out_report.lo_locked = lo_locked_;
        return true;
    }

    size_t SendBurst(const ComplexSc16* samples,
                     size_t num_samples,
                     const TxBurstMetadata& meta,
                     double /*timeout_sec*/) override {
        std::lock_guard<std::mutex> lk(mtx_);
        if (!opened_ || samples == nullptr || num_samples == 0U) {
            return 0U;
        }

        bool all_zero = true;
        for (size_t i = 0U; i < num_samples; ++i) {
            if (samples[i].i != 0 || samples[i].q != 0) {
                all_zero = false;
                break;
            }
        }
        chunks_.push_back(ChunkRecord{meta, num_samples, all_zero});

        if (meta.start_of_burst || !in_open_burst_) {
            LogicalBurstRecord rec{};
            rec.has_time_spec = meta.has_time_spec;
            rec.time_spec_sec = meta.time_spec_sec;
            rec.saw_sob = meta.start_of_burst;
            rec.gain_db_at_send = actual_gain_db_;
            rec.first_sample = samples[0];
            logical_bursts_.push_back(std::move(rec));
            in_open_burst_ = true;
        }

        LogicalBurstRecord& cur = logical_bursts_.back();
        cur.total_samples += num_samples;
        cur.chunk_count += 1U;
        cur.last_sample = samples[num_samples - 1U];
        if (meta.end_of_burst) {
            cur.saw_eob = true;
            in_open_burst_ = false;
        }

        if (captured_samples_count_ < max_captured_samples_) {
            const size_t room = max_captured_samples_ - captured_samples_count_;
            const size_t to_copy = std::min(room, num_samples);
            cur.samples.insert(cur.samples.end(), samples, samples + to_copy);
            captured_samples_count_ += to_copy;
        }

        return num_samples;
    }

    RadioAsyncEvent RecvAsyncEvent(int timeout_ms) override {
        std::unique_lock<std::mutex> lk(mtx_);
        if (async_queue_.empty() && opened_ && !stopping_ && timeout_ms > 0) {
            async_cv_.wait_for(lk, std::chrono::milliseconds(timeout_ms), [this]() {
                return !async_queue_.empty() || !opened_ || stopping_;
            });
        }
        if (async_queue_.empty()) {
            return RadioAsyncEvent{};
        }
        RadioAsyncEvent ev = async_queue_.front();
        async_queue_.pop_front();
        return ev;
    }

    double GetTimeNowSec() const override {
        std::lock_guard<std::mutex> lk(mtx_);
        if (!opened_) {
            return 0.0;
        }
        if (virtual_clock_) {
            return virtual_time_sec_;
        }
        const auto now = std::chrono::steady_clock::now();
        return std::chrono::duration<double>(now - time_origin_).count();
    }

    double GetActualGainDb() const override {
        std::lock_guard<std::mutex> lk(mtx_);
        return actual_gain_db_;
    }

    bool IsVirtualClock() const override {
        std::lock_guard<std::mutex> lk(mtx_);
        return virtual_clock_;
    }

    void AdvanceVirtualTimeTo(double target_sec) override {
        std::lock_guard<std::mutex> lk(mtx_);
        if (virtual_clock_ && target_sec > virtual_time_sec_) {
            virtual_time_sec_ = target_sec;
        }
    }

    void InjectAsyncEvent(const RadioAsyncEvent& ev) {
        std::lock_guard<std::mutex> lk(mtx_);
        async_queue_.push_back(ev);
        async_cv_.notify_one();
    }

    std::vector<TraceEvent> TraceSnapshot() const {
        std::lock_guard<std::mutex> lk(mtx_);
        return trace_;
    }

    std::vector<ChunkRecord> ChunksSnapshot() const {
        std::lock_guard<std::mutex> lk(mtx_);
        return chunks_;
    }

    std::vector<LogicalBurstRecord> LogicalBurstsSnapshot() const {
        std::lock_guard<std::mutex> lk(mtx_);
        return logical_bursts_;
    }

    bool IsOpen() const {
        std::lock_guard<std::mutex> lk(mtx_);
        return opened_;
    }

private:
    mutable std::mutex                mtx_;
    std::condition_variable           async_cv_;
    bool                              opened_ = false;
    bool                              stopping_ = false;
    bool                              virtual_clock_ = false;
    size_t                            max_captured_samples_ = 4000000U;
    size_t                            captured_samples_count_ = 0U;
    double                            max_gain_db_ = 89.75;
    double                            actual_gain_db_ = 0.0;
    double                            actual_rate_hz_ = 0.0;
    double                            actual_analog_bw_hz_ = 0.0;
    double                            actual_rf_freq_hz_ = 0.0;
    double                            actual_dsp_freq_hz_ = 0.0;
    bool                              lo_locked_ = false;
    double                            virtual_time_sec_ = 0.0;
    std::chrono::steady_clock::time_point time_origin_{};
    bool                              in_open_burst_ = false;
    std::vector<TraceEvent>           trace_;
    std::vector<ChunkRecord>          chunks_;
    std::vector<LogicalBurstRecord>   logical_bursts_;
    std::deque<RadioAsyncEvent>       async_queue_;
};

std::unique_ptr<IB210RadioSink> MakeUhdB210RadioSink();

}  // namespace sdn_testbed::rf

#endif  // SDN_TESTBED_B210_RADIO_SINK_HPP
