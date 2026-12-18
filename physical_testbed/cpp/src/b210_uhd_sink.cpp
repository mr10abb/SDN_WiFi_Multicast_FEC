#include "b210_radio_sink.hpp"

#include <atomic>
#include <chrono>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <mutex>
#include <sstream>
#include <thread>

#ifndef SDN_TESTBED_HAS_UHD
#define SDN_TESTBED_HAS_UHD 0
#endif

#if SDN_TESTBED_HAS_UHD
#include <uhd/exception.hpp>
#include <uhd/stream.hpp>
#include <uhd/types/device_addr.hpp>
#include <uhd/types/metadata.hpp>
#include <uhd/types/sensors.hpp>
#include <uhd/types/time_spec.hpp>
#include <uhd/types/tune_request.hpp>
#include <uhd/types/tune_result.hpp>
#include <uhd/usrp/multi_usrp.hpp>
#include <uhd/usrp/subdev_spec.hpp>
#endif

namespace sdn_testbed::rf {

#if SDN_TESTBED_HAS_UHD

namespace {

std::string FormatRateDouble(double val) {
    std::ostringstream oss;
    oss << std::fixed << std::setprecision(0) << val;
    if (std::abs(val - std::round(val)) > 1e-6) {
        std::ostringstream oss_exact;
        oss_exact << std::setprecision(12) << val;
        return oss_exact.str();
    }
    return oss.str();
}

}  // namespace

class UhdB210RadioSink final : public IB210RadioSink {
public:
    ~UhdB210RadioSink() override { Close(); }

    bool Open(const B210AppConfig& cfg,
              const LiveNoiseParams& initial,
              TuneReport& out_report,
              std::string& out_err) override {
        std::lock_guard<std::mutex> lk(ctrl_mtx_);
        try {
            max_gain_db_ = cfg.max_gain_db;

            // Step 1: USB 3.0 transport & master clock creation
            uhd::device_addr_t dev_addr(cfg.device_args);
            if (!dev_addr.has_key("master_clock_rate")) {
                dev_addr["master_clock_rate"] = FormatRateDouble(cfg.sample_rate_hz);
            }
            if (!dev_addr.has_key("num_send_frames")) {
                dev_addr["num_send_frames"] = "256";
            }
            if (!dev_addr.has_key("send_frame_size")) {
                dev_addr["send_frame_size"] = "8192";
            }

            usrp_ = uhd::usrp::multi_usrp::make(dev_addr);
            if (!usrp_) {
                out_err = "uhd::usrp::multi_usrp::make returned null";
                return false;
            }

            const double actual_mcr = usrp_->get_master_clock_rate(0);
            if (std::abs(actual_mcr - cfg.sample_rate_hz) > 1.0e3) {
                out_err = "B210 master_clock_rate mismatch: got " +
                          std::to_string(actual_mcr) + " Hz, expected " +
                          std::to_string(cfg.sample_rate_hz) + " Hz";
                CloseUnlocked();
                return false;
            }

            // Step 2: Frontend routing & clock source
            usrp_->set_tx_subdev_spec(
                uhd::usrp::subdev_spec_t(cfg.subdev),
                uhd::usrp::multi_usrp::ALL_MBOARDS);
            usrp_->set_tx_antenna(cfg.antenna, 0);
            usrp_->set_clock_source(cfg.clock_source, 0);

            // Step 3: Mandatory silent gain BEFORE rate/tune
            usrp_->set_tx_gain(0.0, 0);
            actual_gain_db_ = 0.0;

            // Step 4: Baseband sample rate
            usrp_->set_tx_rate(cfg.sample_rate_hz, 0);
            out_report.actual_rate_hz = usrp_->get_tx_rate(0);

            // Step 5: Automatic AD9361 analog LPF widening
            const double analog_bw = ComputeRequiredAnalogBwHz(
                cfg.sample_rate_hz, cfg.noise_bw_hz, cfg.lo_offset_hz, cfg.analog_bw_hz);
            usrp_->set_tx_bandwidth(analog_bw, 0);
            out_report.actual_analog_bw_hz = usrp_->get_tx_bandwidth(0);

            // Step 6: Offset LO tuning + residual DSP verification
            uhd::tune_request_t tune_req(initial.freq_hz, cfg.lo_offset_hz);
            const uhd::tune_result_t res = usrp_->set_tx_freq(tune_req, 0);
            out_report.actual_rf_freq_hz = res.actual_rf_freq;
            out_report.actual_dsp_freq_hz = res.actual_dsp_freq;
            const double actual_tx_center = res.actual_rf_freq - res.actual_dsp_freq;
            if (std::abs(actual_tx_center - initial.freq_hz) > 50.0e3) {
                std::cerr << "[b210_uhd_sink] WARNING: TX center residual="
                          << (actual_tx_center - initial.freq_hz)
                          << " Hz (> 50 kHz)\n";
            }

            // Step 7: LO lock poll (250 ms) + AD9361 cal settle (50 ms) at 0 dB gain
            if (!WaitForLoLockAndSettle(out_err)) {
                out_report.lo_locked = false;
                CloseUnlocked();
                return false;
            }
            out_report.lo_locked = true;

            // Step 8: FPGA time anchor & burst-safe tx_streamer creation
            usrp_->set_time_now(uhd::time_spec_t(0.0));
            uhd::stream_args_t sa("sc16", "sc16");
            sa.channels = {0};
            sa.args["underflow_policy"] = "next_burst";
            tx_stream_ = usrp_->get_tx_stream(sa);
            if (!tx_stream_) {
                out_err = "usrp->get_tx_stream returned null";
                CloseUnlocked();
                return false;
            }

            opened_.store(true, std::memory_order_release);

            // Step 9: Conditional active gain application
            if (IsWaveformActive(initial)) {
                const double g = std::clamp(initial.gain_db, 0.0, max_gain_db_);
                usrp_->set_tx_gain(g, 0);
                actual_gain_db_ = g;
            }

            return true;
        } catch (const std::exception& ex) {
            out_err = std::string("UHD Open error: ") + ex.what();
            CloseUnlocked();
            return false;
        }
    }

    void Close() override {
        std::lock_guard<std::mutex> lk(ctrl_mtx_);
        CloseUnlocked();
    }

    bool SetGainDb(double gain_db, std::string& out_err) override {
        std::lock_guard<std::mutex> lk(ctrl_mtx_);
        if (!opened_.load(std::memory_order_acquire) || !usrp_) {
            out_err = "UhdB210RadioSink is not open";
            return false;
        }
        try {
            const double g = std::clamp(gain_db, 0.0, max_gain_db_);
            usrp_->set_tx_gain(g, 0);
            actual_gain_db_ = g;
            return true;
        } catch (const std::exception& ex) {
            out_err = std::string("UHD set_tx_gain error: ") + ex.what();
            return false;
        }
    }

    bool Tune(double freq_hz,
              double lo_offset_hz,
              double analog_bw_hz,
              TuneReport& out_report,
              std::string& out_err) override {
        std::lock_guard<std::mutex> lk(ctrl_mtx_);
        if (!opened_.load(std::memory_order_acquire) || !usrp_) {
            out_err = "UhdB210RadioSink is not open";
            return false;
        }
        try {
            usrp_->set_tx_gain(0.0, 0);
            actual_gain_db_ = 0.0;

            if (analog_bw_hz > 0.0) {
                usrp_->set_tx_bandwidth(std::clamp(analog_bw_hz, 200.0e3, 56.0e6), 0);
            }

            uhd::tune_request_t tune_req(freq_hz, lo_offset_hz);
            const uhd::tune_result_t res = usrp_->set_tx_freq(tune_req, 0);

            out_report.actual_rf_freq_hz = res.actual_rf_freq;
            out_report.actual_dsp_freq_hz = res.actual_dsp_freq;
            out_report.actual_rate_hz = usrp_->get_tx_rate(0);
            out_report.actual_analog_bw_hz = usrp_->get_tx_bandwidth(0);

            if (!WaitForLoLockAndSettle(out_err)) {
                out_report.lo_locked = false;
                return false;
            }
            out_report.lo_locked = true;
            return true;
        } catch (const std::exception& ex) {
            out_err = std::string("UHD Tune error: ") + ex.what();
            return false;
        }
    }

    size_t SendBurst(const ComplexSc16* samples,
                     size_t num_samples,
                     const TxBurstMetadata& meta,
                     double timeout_sec) override {
        if (!opened_.load(std::memory_order_acquire) || !tx_stream_ ||
            samples == nullptr || num_samples == 0U) {
            return 0U;
        }
        uhd::tx_metadata_t md;
        md.has_time_spec = meta.has_time_spec;
        md.time_spec = uhd::time_spec_t(meta.time_spec_sec);
        md.start_of_burst = meta.start_of_burst;
        md.end_of_burst = meta.end_of_burst;

        const void* ptr = static_cast<const void*>(samples);
        return tx_stream_->send(ptr, num_samples, md, timeout_sec);
    }

    RadioAsyncEvent RecvAsyncEvent(int timeout_ms) override {
        RadioAsyncEvent ev{};
        if (!opened_.load(std::memory_order_acquire) || !tx_stream_) {
            std::this_thread::sleep_for(std::chrono::milliseconds(std::max(1, timeout_ms)));
            return ev;
        }
        uhd::async_metadata_t amd{};
        const double timeout_s = static_cast<double>(std::max(0, timeout_ms)) * 1.0e-3;
        if (!tx_stream_->recv_async_msg(amd, timeout_s)) {
            return ev;
        }
        ev.has_time_spec = amd.has_time_spec;
        ev.time_spec_sec = amd.time_spec.get_real_secs();
        switch (amd.event_code) {
            case uhd::async_metadata_t::EVENT_CODE_BURST_ACK:
                ev.kind = AsyncEventKind::BURST_ACK;
                break;
            case uhd::async_metadata_t::EVENT_CODE_UNDERFLOW:
            case uhd::async_metadata_t::EVENT_CODE_UNDERFLOW_IN_PACKET:
                ev.kind = AsyncEventKind::UNDERFLOW;
                break;
            case uhd::async_metadata_t::EVENT_CODE_TIME_ERROR:
                ev.kind = AsyncEventKind::TIME_ERROR;
                break;
            case uhd::async_metadata_t::EVENT_CODE_SEQ_ERROR:
            case uhd::async_metadata_t::EVENT_CODE_SEQ_ERROR_IN_BURST:
                ev.kind = AsyncEventKind::SEQ_ERROR;
                break;
            default:
                ev.kind = AsyncEventKind::OTHER;
                break;
        }
        return ev;
    }

    double GetTimeNowSec() const override {
        std::lock_guard<std::mutex> lk(ctrl_mtx_);
        if (!opened_.load(std::memory_order_acquire) || !usrp_) {
            return 0.0;
        }
        return usrp_->get_time_now(0).get_real_secs();
    }

    double GetActualGainDb() const override {
        std::lock_guard<std::mutex> lk(ctrl_mtx_);
        return actual_gain_db_;
    }

private:
    bool WaitForLoLockAndSettle(std::string& out_err) {
        bool locked = false;
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(250);
        while (true) {
            try {
                if (usrp_->get_tx_sensor("lo_locked", 0).to_bool()) {
                    locked = true;
                    break;
                }
            } catch (const uhd::lookup_error&) {
                // Retry until deadline in case sensor initializes asynchronously
            }
            if (std::chrono::steady_clock::now() >= deadline) {
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        if (!locked) {
            out_err = "AD9361 TX LO failed to lock ('lo_locked' false after 250 ms)";
            return false;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
        return true;
    }

    void CloseUnlocked() {
        opened_.store(false, std::memory_order_release);
        if (usrp_) {
            try {
                usrp_->set_tx_gain(0.0, 0);
            } catch (...) {
            }
        }
        actual_gain_db_ = 0.0;
        tx_stream_.reset();
        usrp_.reset();
    }

    mutable std::mutex           ctrl_mtx_;
    std::atomic<bool>            opened_{false};
    double                       max_gain_db_ = 89.75;
    double                       actual_gain_db_ = 0.0;
    uhd::usrp::multi_usrp::sptr  usrp_;
    uhd::tx_streamer::sptr       tx_stream_;
};

std::unique_ptr<IB210RadioSink> MakeUhdB210RadioSink() {
    return std::make_unique<UhdB210RadioSink>();
}

#else

class StubUhdB210RadioSink final : public IB210RadioSink {
public:
    bool Open(const B210AppConfig& /*cfg*/,
              const LiveNoiseParams& /*initial*/,
              TuneReport& /*out_report*/,
              std::string& out_err) override {
        out_err = "UHD support not compiled in (SDN_TESTBED_HAS_UHD=0); "
                  "use --sink mock or build on a host with libuhd-dev";
        return false;
    }

    void Close() override {}

    bool SetGainDb(double /*gain_db*/, std::string& out_err) override {
        out_err = "UHD support not compiled in (SDN_TESTBED_HAS_UHD=0)";
        return false;
    }

    bool Tune(double /*freq_hz*/,
              double /*lo_offset_hz*/,
              double /*analog_bw_hz*/,
              TuneReport& /*out_report*/,
              std::string& out_err) override {
        out_err = "UHD support not compiled in (SDN_TESTBED_HAS_UHD=0)";
        return false;
    }

    size_t SendBurst(const ComplexSc16* /*samples*/,
                     size_t /*num_samples*/,
                     const TxBurstMetadata& /*meta*/,
                     double /*timeout_sec*/) override {
        return 0U;
    }

    RadioAsyncEvent RecvAsyncEvent(int timeout_ms) override {
        std::this_thread::sleep_for(std::chrono::milliseconds(std::max(1, timeout_ms)));
        return RadioAsyncEvent{};
    }

    double GetTimeNowSec() const override { return 0.0; }
    double GetActualGainDb() const override { return 0.0; }
};

std::unique_ptr<IB210RadioSink> MakeUhdB210RadioSink() {
    return std::make_unique<StubUhdB210RadioSink>();
}

#endif

}  // namespace sdn_testbed::rf
