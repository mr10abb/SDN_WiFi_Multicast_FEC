#ifndef SDN_TESTBED_TRAFFIC_GENERATORS_HPP
#define SDN_TESTBED_TRAFFIC_GENERATORS_HPP

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <deque>
#include <fstream>
#include <memory>
#include <random>
#include <sstream>
#include <string>
#include <vector>

#include "rtp_probe_wire.hpp"

namespace sdn_testbed {

enum class TrafficProfile : uint8_t {
    CBR = 0,
    VBR_VIDEO = 1,
    DIGITAL_TWIN = 2,
    CSV_TRACE = 3,
};

enum class ClockSource : uint8_t {
    MONOTONIC = 0,
    REALTIME = 1,
};

enum class RateAccountingMode : uint8_t {
    UDP_PAYLOAD = 0,
    IPV4_WIRE = 1,
};

struct PacketPlan {
    uint16_t udp_payload_bytes = 0;
    uint64_t wait_after_ns = 0;
    uint64_t frame_rel_time_ns = 0;
    uint32_t frame_id = 0;
    uint8_t frag_idx = 0;
    uint8_t frag_count = 1;
    bool is_keyframe = false;
    bool end_of_stream = false;
};

struct TxAppConfig {
    // Destination & socket settings
    std::string dst_ip = "239.192.1.1";
    uint16_t dst_port = 5001;
    uint16_t flow_id = 1;
    uint32_t ssrc = 0;
    std::string iface = "";
    uint8_t ttl = 8;
    bool mcast_loop = true;
    uint8_t dscp = 0;
    int sndbuf_bytes = 4 * 1024 * 1024;

    // RTP & payload settings
    bool rtp_ext = true;
    int rtp_pt = -1;
    bool enable_crc32 = true;
    ClockSource clock_source = ClockSource::MONOTONIC;
    uint64_t prng_seed = kDefaultPrngSeed;

    // Traffic generator settings
    TrafficProfile profile = TrafficProfile::CBR;
    RateAccountingMode rate_mode = RateAccountingMode::UDP_PAYLOAD;
    double rate_mbps = 4.0;
    double pps = 0.0;
    uint16_t pkt_bytes = 1316;
    uint16_t max_payload = 1316;

    // VBR Video GOP settings
    double fps = 30.0;
    uint32_t gop = 30;
    double iframe_ratio = 4.0;
    double pframe_jitter = 0.25;
    double frame_pacing_span = 0.70;

    // Digital Twin settings
    double update_hz = 100.0;
    uint16_t min_bytes = 48;
    uint16_t max_bytes = 320;
    uint32_t snapshot_every = 50;
    uint16_t snapshot_bytes = 1200;

    // Trace replay settings
    std::string trace_csv = "";
    bool loop_trace = false;

    // Run duration & telemetry
    double duration_sec = 30.0;
    uint64_t max_packets = 0;
    uint64_t max_catchup_ms = 50;
    std::string stats_csv = "";
    std::string summary_json = "";
    uint32_t interval_ms = 1000;
    bool quiet = false;

    // Optional root RT tuning & socket device binding
    int rt_prio = 0;
    int cpu_core = -1;
    bool bind_device = false;
};

inline const char* ProfileToString(TrafficProfile profile) noexcept {
    switch (profile) {
        case TrafficProfile::CBR: return "cbr";
        case TrafficProfile::VBR_VIDEO: return "vbr_video";
        case TrafficProfile::DIGITAL_TWIN: return "digital_twin";
        case TrafficProfile::CSV_TRACE: return "trace";
    }
    return "cbr";
}

inline uint16_t GetHeaderLen(bool rtp_ext) noexcept {
    return rtp_ext ? static_cast<uint16_t>(kRtpExtHeaderBytes)
                   : static_cast<uint16_t>(kRtpBaseHeaderBytes);
}

// Byte-conserving fragment splitter guaranteeing H <= s_k <= M for all k and sum(s_k) == B_clamped.
inline std::vector<uint16_t> SplitFrameIntoFragments(uint64_t target_udp_bytes,
                                                     uint16_t hdr_len,
                                                     uint16_t max_payload) {
    const uint64_t H = hdr_len;
    const uint64_t M = std::max(max_payload, hdr_len);
    const uint64_t clamped_in = std::max(target_udp_bytes, H);
    const uint64_t num = (clamped_in + M - 1ULL) / M;
    const size_t F = static_cast<size_t>(std::clamp<uint64_t>(num, 1ULL, 255ULL));
    const uint64_t B = std::clamp<uint64_t>(
        clamped_in, static_cast<uint64_t>(F) * H, static_cast<uint64_t>(F) * M);

    std::vector<uint16_t> frags(F, 0U);
    if (F == 1U) {
        frags[0] = static_cast<uint16_t>(B);
        return frags;
    }

    if (M >= 2ULL * H && B >= static_cast<uint64_t>(F - 1U) * M) {
        for (size_t k = 0; k + 1 < F; ++k) {
            frags[k] = static_cast<uint16_t>(M);
        }
        const uint64_t last = B - static_cast<uint64_t>(F - 1U) * M;
        if (last < H) {
            const uint64_t shift = H - last;
            frags[F - 2U] = static_cast<uint16_t>(M - shift);
            frags[F - 1U] = static_cast<uint16_t>(H);
        } else {
            frags[F - 1U] = static_cast<uint16_t>(last);
        }
        return frags;
    }

    const uint64_t q = B / static_cast<uint64_t>(F);
    const uint64_t r = B % static_cast<uint64_t>(F);
    for (size_t k = 0; k < F; ++k) {
        frags[k] = static_cast<uint16_t>(q + (k < r ? 1ULL : 0ULL));
    }
    return frags;
}

class ITrafficGenerator {
public:
    virtual ~ITrafficGenerator() = default;
    virtual PacketPlan NextPacket(uint32_t seq32) = 0;
    virtual const char* Name() const noexcept = 0;
};

class CbrGenerator final : public ITrafficGenerator {
public:
    explicit CbrGenerator(const TxAppConfig& cfg)
        : pkt_bytes_(cfg.pkt_bytes) {
        const uint64_t b_acct = static_cast<uint64_t>(cfg.pkt_bytes) +
                                (cfg.rate_mode == RateAccountingMode::IPV4_WIRE ? 28ULL : 0ULL);
        if (cfg.pps > 0.0) {
            exact_period_ns_ = 1e9 / cfg.pps;
        } else {
            exact_period_ns_ = (8.0 * static_cast<double>(b_acct) * 1e9) / (cfg.rate_mbps * 1e6);
        }
    }

    PacketPlan NextPacket(uint32_t seq32) override {
        const double next_ideal_ns = static_cast<double>(pkt_idx_ + 1ULL) * exact_period_ns_;
        const uint64_t target_next_ns = static_cast<uint64_t>(std::llround(next_ideal_ns));
        const uint64_t wait_after_ns = (target_next_ns > emitted_ns_) ? (target_next_ns - emitted_ns_) : 0ULL;
        const uint64_t frame_rel_time_ns = emitted_ns_;
        emitted_ns_ += wait_after_ns;
        ++pkt_idx_;

        PacketPlan plan{};
        plan.udp_payload_bytes = pkt_bytes_;
        plan.wait_after_ns = wait_after_ns;
        plan.frame_rel_time_ns = frame_rel_time_ns;
        plan.frame_id = seq32;
        plan.frag_idx = 0;
        plan.frag_count = 1;
        plan.is_keyframe = true;
        plan.end_of_stream = false;
        return plan;
    }

    const char* Name() const noexcept override { return "cbr"; }

private:
    uint16_t pkt_bytes_;
    double exact_period_ns_ = 0.0;
    uint64_t pkt_idx_ = 0;
    uint64_t emitted_ns_ = 0;
};

class VbrVideoGopGenerator final : public ITrafficGenerator {
public:
    explicit VbrVideoGopGenerator(const TxAppConfig& cfg)
        : hdr_len_(GetHeaderLen(cfg.rtp_ext)),
          max_payload_(cfg.max_payload),
          rate_mode_(cfg.rate_mode),
          gop_(cfg.gop),
          pframe_jitter_(cfg.pframe_jitter),
          frame_pacing_span_(cfg.frame_pacing_span),
          seed_(cfg.prng_seed),
          frame_period_ns_(1e9 / cfg.fps) {
        const double b_gop_raw =
            (cfg.rate_mbps * 1e6 / 8.0) * (static_cast<double>(cfg.gop) / cfg.fps);
        mean_p_ = b_gop_raw / (cfg.iframe_ratio + static_cast<double>(cfg.gop - 1U));
        mean_i_ = cfg.iframe_ratio * mean_p_;
    }

    PacketPlan NextPacket(uint32_t /*seq32*/) override {
        if (queue_.empty()) {
            EnqueueNextFrame();
        }
        PacketPlan plan = queue_.front();
        queue_.pop_front();
        return plan;
    }

    const char* Name() const noexcept override { return "vbr_video"; }

private:
    void EnqueueNextFrame() {
        const uint64_t f = frame_idx_++;
        const bool is_keyframe = (f % static_cast<uint64_t>(gop_) == 0ULL);

        double target_bytes = 0.0;
        if (is_keyframe) {
            const double residual = cum_expected_bytes_ - cum_actual_bytes_;
            target_bytes = mean_i_ + residual;
        } else {
            double u = 1.0;
            if (pframe_jitter_ > 0.0) {
                std::mt19937_64 rng(seed_ + f);
                std::uniform_real_distribution<double> dist(1.0 - pframe_jitter_, 1.0 + pframe_jitter_);
                u = dist(rng);
            }
            target_bytes = mean_p_ * u;
        }

        const uint64_t b_target = static_cast<uint64_t>(
            std::llround(std::max<double>(static_cast<double>(hdr_len_), target_bytes)));

        uint64_t b_udp = b_target;
        if (rate_mode_ == RateAccountingMode::IPV4_WIRE) {
            const uint64_t denom = static_cast<uint64_t>(max_payload_) + 28ULL;
            const uint64_t f_est = std::clamp<uint64_t>((b_target + denom - 1ULL) / denom, 1ULL, 255ULL);
            const uint64_t overhead = 28ULL * f_est;
            b_udp = (b_target > overhead)
                        ? std::max<uint64_t>(f_est * static_cast<uint64_t>(hdr_len_), b_target - overhead)
                        : (f_est * static_cast<uint64_t>(hdr_len_));
        }

        const std::vector<uint16_t> frags = SplitFrameIntoFragments(b_udp, hdr_len_, max_payload_);
        const size_t F = frags.size();

        uint64_t actual_frame_bytes = 0;
        for (uint16_t sz : frags) {
            actual_frame_bytes += sz;
        }
        if (rate_mode_ == RateAccountingMode::IPV4_WIRE) {
            actual_frame_bytes += 28ULL * static_cast<uint64_t>(F);
        }
        cum_expected_bytes_ += (is_keyframe ? mean_i_ : mean_p_);
        cum_actual_bytes_ += static_cast<double>(actual_frame_bytes);

        const uint64_t frame_start_ns = static_cast<uint64_t>(
            std::llround(static_cast<double>(f) * frame_period_ns_));
        const uint64_t next_frame_start_ns = static_cast<uint64_t>(
            std::llround(static_cast<double>(f + 1ULL) * frame_period_ns_));
        const uint64_t frame_dur_ns =
            (next_frame_start_ns > frame_start_ns) ? (next_frame_start_ns - frame_start_ns) : 0ULL;

        uint64_t dt_frag = 0;
        if (F > 1U) {
            const uint64_t span_ns = static_cast<uint64_t>(
                std::llround(frame_pacing_span_ * static_cast<double>(frame_dur_ns)));
            dt_frag = span_ns / static_cast<uint64_t>(F - 1U);
        }

        for (size_t k = 0; k < F; ++k) {
            PacketPlan p{};
            p.udp_payload_bytes = frags[k];
            p.frame_rel_time_ns = frame_start_ns;
            p.frame_id = static_cast<uint32_t>(f);
            p.frag_idx = static_cast<uint8_t>(k);
            p.frag_count = static_cast<uint8_t>(F);
            p.is_keyframe = is_keyframe;
            p.end_of_stream = false;
            if (F == 1U) {
                p.wait_after_ns = frame_dur_ns;
            } else if (k + 1U < F) {
                p.wait_after_ns = dt_frag;
            } else {
                const uint64_t spent = dt_frag * static_cast<uint64_t>(F - 1U);
                p.wait_after_ns = (frame_dur_ns > spent) ? (frame_dur_ns - spent) : 0ULL;
            }
            queue_.push_back(p);
        }
    }

    uint16_t hdr_len_;
    uint16_t max_payload_;
    RateAccountingMode rate_mode_;
    uint32_t gop_;
    double pframe_jitter_;
    double frame_pacing_span_;
    uint64_t seed_;
    double frame_period_ns_;
    double mean_p_ = 0.0;
    double mean_i_ = 0.0;
    double cum_expected_bytes_ = 0.0;
    double cum_actual_bytes_ = 0.0;
    uint64_t frame_idx_ = 0;
    std::deque<PacketPlan> queue_;
};

class DigitalTwinGenerator final : public ITrafficGenerator {
public:
    explicit DigitalTwinGenerator(const TxAppConfig& cfg)
        : hdr_len_(GetHeaderLen(cfg.rtp_ext)),
          max_payload_(cfg.max_payload),
          min_bytes_(cfg.min_bytes),
          max_bytes_(cfg.max_bytes),
          snapshot_every_(cfg.snapshot_every),
          snapshot_bytes_(cfg.snapshot_bytes),
          tick_period_ns_(1e9 / cfg.update_hz),
          rng_(cfg.prng_seed) {}

    PacketPlan NextPacket(uint32_t /*seq32*/) override {
        if (queue_.empty()) {
            EnqueueNextUpdate();
        }
        PacketPlan plan = queue_.front();
        queue_.pop_front();
        return plan;
    }

    const char* Name() const noexcept override { return "digital_twin"; }

private:
    void EnqueueNextUpdate() {
        const uint64_t f = msg_idx_++;
        const bool is_snapshot = (f % static_cast<uint64_t>(snapshot_every_) == 0ULL);

        const uint64_t frame_start_ns = static_cast<uint64_t>(
            std::llround(static_cast<double>(f) * tick_period_ns_));
        const uint64_t next_frame_start_ns = static_cast<uint64_t>(
            std::llround(static_cast<double>(f + 1ULL) * tick_period_ns_));
        const uint64_t frame_dur_ns =
            (next_frame_start_ns > frame_start_ns) ? (next_frame_start_ns - frame_start_ns) : 0ULL;

        if (!is_snapshot) {
            std::uniform_int_distribution<uint16_t> dist(min_bytes_, max_bytes_);
            PacketPlan p{};
            p.udp_payload_bytes = dist(rng_);
            p.wait_after_ns = frame_dur_ns;
            p.frame_rel_time_ns = frame_start_ns;
            p.frame_id = static_cast<uint32_t>(f);
            p.frag_idx = 0;
            p.frag_count = 1;
            p.is_keyframe = false;
            p.end_of_stream = false;
            queue_.push_back(p);
            return;
        }

        const std::vector<uint16_t> frags = SplitFrameIntoFragments(
            snapshot_bytes_, hdr_len_, max_payload_);
        const size_t F = frags.size();
        uint64_t dt_frag = 0;
        if (F > 1U) {
            const uint64_t span_ns = static_cast<uint64_t>(
                std::llround(0.5 * static_cast<double>(frame_dur_ns)));
            dt_frag = span_ns / static_cast<uint64_t>(F - 1U);
        }

        for (size_t k = 0; k < F; ++k) {
            PacketPlan p{};
            p.udp_payload_bytes = frags[k];
            p.frame_rel_time_ns = frame_start_ns;
            p.frame_id = static_cast<uint32_t>(f);
            p.frag_idx = static_cast<uint8_t>(k);
            p.frag_count = static_cast<uint8_t>(F);
            p.is_keyframe = true;
            p.end_of_stream = false;
            if (F == 1U) {
                p.wait_after_ns = frame_dur_ns;
            } else if (k + 1U < F) {
                p.wait_after_ns = dt_frag;
            } else {
                const uint64_t spent = dt_frag * static_cast<uint64_t>(F - 1U);
                p.wait_after_ns = (frame_dur_ns > spent) ? (frame_dur_ns - spent) : 0ULL;
            }
            queue_.push_back(p);
        }
    }

    uint16_t hdr_len_;
    uint16_t max_payload_;
    uint16_t min_bytes_;
    uint16_t max_bytes_;
    uint32_t snapshot_every_;
    uint16_t snapshot_bytes_;
    double tick_period_ns_;
    std::mt19937_64 rng_;
    uint64_t msg_idx_ = 0;
    std::deque<PacketPlan> queue_;
};

struct CsvTraceRow {
    uint64_t delta_ns = 0;
    uint64_t payload_bytes = 0;
    uint32_t frame_id = 0;
    bool is_keyframe = false;
};

namespace detail {

inline std::string TrimCopy(const std::string& s) {
    size_t start = 0;
    while (start < s.size() && std::isspace(static_cast<unsigned char>(s[start]))) {
        ++start;
    }
    size_t end = s.size();
    while (end > start && std::isspace(static_cast<unsigned char>(s[end - 1]))) {
        --end;
    }
    return s.substr(start, end - start);
}

inline bool ParseBoolOrZeroOne(const std::string& tok, bool& out) {
    const std::string t = TrimCopy(tok);
    if (t == "1" || t == "true" || t == "TRUE") {
        out = true;
        return true;
    }
    if (t == "0" || t == "false" || t == "FALSE") {
        out = false;
        return true;
    }
    return false;
}

}  // namespace detail

inline bool LoadCsvTraceFile(const std::string& path,
                             uint16_t hdr_len,
                             std::vector<CsvTraceRow>& rows_out,
                             std::string& err) {
    rows_out.clear();
    std::ifstream ifs(path);
    if (!ifs.is_open()) {
        err = "Unable to open trace CSV file: " + path;
        return false;
    }

    std::string line;
    uint32_t row_idx = 0;
    bool checked_header = false;
    while (std::getline(ifs, line)) {
        const std::string trimmed = detail::TrimCopy(line);
        if (trimmed.empty() || trimmed[0] == '#') {
            continue;
        }
        if (!checked_header) {
            checked_header = true;
            if (!std::isdigit(static_cast<unsigned char>(trimmed[0]))) {
                continue;  // Skip header row
            }
        }

        std::vector<std::string> cols;
        std::stringstream ss(trimmed);
        std::string item;
        while (std::getline(ss, item, ',')) {
            cols.push_back(detail::TrimCopy(item));
        }
        if (cols.size() < 2U || cols.size() > 4U) {
            err = "Malformed trace CSV row (expected 2..4 columns): " + trimmed;
            return false;
        }

        try {
            size_t pos = 0;
            const double delta_us = std::stod(cols[0], &pos);
            if (pos != cols[0].size() || !std::isfinite(delta_us) || delta_us < 0.0) {
                err = "Invalid delta_us in trace CSV row: " + trimmed;
                return false;
            }
            pos = 0;
            const unsigned long long payload_b = std::stoull(cols[1], &pos, 10);
            if (pos != cols[1].size() || payload_b < hdr_len) {
                err = "Invalid payload_bytes in trace CSV row (must be >= header len): " + trimmed;
                return false;
            }

            CsvTraceRow row{};
            row.delta_ns = static_cast<uint64_t>(std::llround(delta_us * 1000.0));
            row.payload_bytes = static_cast<uint64_t>(payload_b);
            row.frame_id = row_idx;
            if (cols.size() >= 3U && !cols[2].empty()) {
                pos = 0;
                const unsigned long fid = std::stoul(cols[2], &pos, 10);
                if (pos != cols[2].size()) {
                    err = "Invalid frame_id in trace CSV row: " + trimmed;
                    return false;
                }
                row.frame_id = static_cast<uint32_t>(fid);
            }
            if (cols.size() >= 4U && !cols[3].empty()) {
                if (!detail::ParseBoolOrZeroOne(cols[3], row.is_keyframe)) {
                    err = "Invalid is_keyframe in trace CSV row: " + trimmed;
                    return false;
                }
            }
            rows_out.push_back(row);
            ++row_idx;
        } catch (...) {
            err = "Failed to parse numeric field in trace CSV row: " + trimmed;
            return false;
        }
    }

    if (rows_out.empty()) {
        err = "Trace CSV contains zero valid data rows: " + path;
        return false;
    }
    return true;
}

class CsvTraceGenerator final : public ITrafficGenerator {
public:
    explicit CsvTraceGenerator(const TxAppConfig& cfg)
        : hdr_len_(GetHeaderLen(cfg.rtp_ext)),
          max_payload_(cfg.max_payload),
          loop_trace_(cfg.loop_trace) {
        std::string err;
        (void)LoadCsvTraceFile(cfg.trace_csv, hdr_len_, rows_, err);
    }

    PacketPlan NextPacket(uint32_t /*seq32*/) override {
        if (queue_.empty()) {
            if (!EnqueueNextRow()) {
                PacketPlan eof{};
                eof.end_of_stream = true;
                return eof;
            }
        }
        PacketPlan plan = queue_.front();
        queue_.pop_front();
        return plan;
    }

    const char* Name() const noexcept override { return "trace"; }

private:
    bool EnqueueNextRow() {
        if (rows_.empty()) {
            return false;
        }
        if (cursor_ >= rows_.size()) {
            if (!loop_trace_) {
                return false;
            }
            cursor_ = 0;
        }
        const CsvTraceRow& row = rows_[cursor_++];
        const std::vector<uint16_t> frags = SplitFrameIntoFragments(
            row.payload_bytes, hdr_len_, max_payload_);
        const size_t F = frags.size();
        uint64_t dt_frag = 0;
        if (F > 1U) {
            dt_frag = (row.delta_ns / 2ULL) / static_cast<uint64_t>(F - 1U);
        }

        for (size_t k = 0; k < F; ++k) {
            PacketPlan p{};
            p.udp_payload_bytes = frags[k];
            p.frame_rel_time_ns = elapsed_trace_ns_;
            p.frame_id = row.frame_id;
            p.frag_idx = static_cast<uint8_t>(k);
            p.frag_count = static_cast<uint8_t>(F);
            p.is_keyframe = row.is_keyframe;
            p.end_of_stream = false;
            if (F == 1U) {
                p.wait_after_ns = row.delta_ns;
            } else if (k + 1U < F) {
                p.wait_after_ns = dt_frag;
            } else {
                const uint64_t spent = dt_frag * static_cast<uint64_t>(F - 1U);
                p.wait_after_ns = (row.delta_ns > spent) ? (row.delta_ns - spent) : 0ULL;
            }
            queue_.push_back(p);
        }
        elapsed_trace_ns_ += row.delta_ns;
        return true;
    }

    uint16_t hdr_len_;
    uint16_t max_payload_;
    bool loop_trace_;
    std::vector<CsvTraceRow> rows_;
    size_t cursor_ = 0;
    uint64_t elapsed_trace_ns_ = 0;
    std::deque<PacketPlan> queue_;
};

inline std::unique_ptr<ITrafficGenerator> MakeTrafficGenerator(const TxAppConfig& cfg) {
    switch (cfg.profile) {
        case TrafficProfile::CBR:
            return std::make_unique<CbrGenerator>(cfg);
        case TrafficProfile::VBR_VIDEO:
            return std::make_unique<VbrVideoGopGenerator>(cfg);
        case TrafficProfile::DIGITAL_TWIN:
            return std::make_unique<DigitalTwinGenerator>(cfg);
        case TrafficProfile::CSV_TRACE:
            return std::make_unique<CsvTraceGenerator>(cfg);
    }
    return std::make_unique<CbrGenerator>(cfg);
}

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_TRAFFIC_GENERATORS_HPP
