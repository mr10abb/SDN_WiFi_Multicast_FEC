#ifndef SDN_TESTBED_UDP_TX_ENGINE_HPP
#define SDN_TESTBED_UDP_TX_ENGINE_HPP

#include <arpa/inet.h>
#include <net/if.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <array>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iomanip>
#include <iostream>
#include <limits>
#include <sstream>
#include <string>

#include "linux_diag_reader.hpp"
#include "rtp_probe_wire.hpp"
#include "traffic_generators.hpp"

namespace sdn_testbed {

inline uint64_t NowMonotonicNs() noexcept {
    struct timespec ts {};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
           static_cast<uint64_t>(ts.tv_nsec);
}

inline uint64_t NowRealtimeNs() noexcept {
    struct timespec ts {};
    clock_gettime(CLOCK_REALTIME, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
           static_cast<uint64_t>(ts.tv_nsec);
}

inline uint32_t ResolveSsrc(const TxAppConfig& cfg) noexcept {
    return (cfg.ssrc != 0U) ? cfg.ssrc
                            : (0x53440000U | static_cast<uint32_t>(cfg.flow_id));
}

inline uint8_t ResolveRtpPayloadType(const TxAppConfig& cfg) noexcept {
    if (cfg.rtp_pt >= 0) {
        return static_cast<uint8_t>(cfg.rtp_pt);
    }
    switch (cfg.profile) {
        case TrafficProfile::CBR: return PT_CBR_PROBE;
        case TrafficProfile::VBR_VIDEO: return PT_VBR_VIDEO_PROBE;
        case TrafficProfile::DIGITAL_TWIN: return PT_DIGITAL_TWIN_PROBE;
        case TrafficProfile::CSV_TRACE: return PT_CSV_TRACE_PROBE;
    }
    return PT_CBR_PROBE;
}

inline std::string ResolveStatsCsvPath(const TxAppConfig& cfg) {
    if (cfg.stats_csv == "none") {
        return "";
    }
    if (!cfg.stats_csv.empty()) {
        return cfg.stats_csv;
    }
    return "/dev/shm/sdn_fec_testbed/udp_tx_flow" + std::to_string(cfg.flow_id) + ".csv";
}

inline bool ValidateTxConfig(const TxAppConfig& cfg, std::string& err) {
    struct in_addr addr {};
    if (inet_pton(AF_INET, cfg.dst_ip.c_str(), &addr) != 1) {
        err = "Invalid IPv4 --dst-ip: " + cfg.dst_ip;
        return false;
    }
    if (cfg.dst_port < 1U) {
        err = "--dst-port must be >= 1";
        return false;
    }
    if (cfg.flow_id < 1U) {
        err = "--flow-id must be >= 1";
        return false;
    }
    if (cfg.ttl < 1U) {
        err = "--ttl must be >= 1";
        return false;
    }
    if (cfg.dscp > 63U) {
        err = "--dscp must be in [0, 63]";
        return false;
    }
    if (cfg.sndbuf_bytes < 4096) {
        err = "--sndbuf-bytes must be >= 4096";
        return false;
    }
    if (!std::isfinite(cfg.duration_sec) || cfg.duration_sec < 0.0) {
        err = "--duration-sec must be finite and >= 0";
        return false;
    }
    if (cfg.interval_ms < 50U) {
        err = "--interval-ms must be >= 50";
        return false;
    }
    if (cfg.rtp_pt < -1 || cfg.rtp_pt > 127) {
        err = "--rtp-pt must be -1 or in [0, 127]";
        return false;
    }
    if (cfg.rt_prio < 0 || cfg.rt_prio > 90) {
        err = "--rt-prio must be in [0, 90]";
        return false;
    }
    if (cfg.cpu_core < -1 || cfg.cpu_core > 127) {
        err = "--cpu-core must be in [-1, 127]";
        return false;
    }

    const uint16_t hdr_len = GetHeaderLen(cfg.rtp_ext);
    if (cfg.max_payload < hdr_len || cfg.max_payload > kMaxUdpIpv4PayloadBytes) {
        err = "--max-payload must be in [" + std::to_string(hdr_len) + ", 65507]";
        return false;
    }

    switch (cfg.profile) {
        case TrafficProfile::CBR: {
            if (cfg.pkt_bytes < hdr_len || cfg.pkt_bytes > kMaxUdpIpv4PayloadBytes) {
                err = "--pkt-bytes must be in [" + std::to_string(hdr_len) + ", 65507]";
                return false;
            }
            if ((!std::isfinite(cfg.pps) || cfg.pps <= 0.0) &&
                (!std::isfinite(cfg.rate_mbps) || cfg.rate_mbps <= 0.0)) {
                err = "CBR requires --pps > 0 or --rate-mbps > 0";
                return false;
            }
            break;
        }
        case TrafficProfile::VBR_VIDEO: {
            if (!std::isfinite(cfg.rate_mbps) || cfg.rate_mbps <= 0.0) {
                err = "VBR_VIDEO requires --rate-mbps > 0";
                return false;
            }
            if (!std::isfinite(cfg.fps) || cfg.fps <= 0.0) {
                err = "VBR_VIDEO requires --fps > 0";
                return false;
            }
            if (cfg.gop < 1U) {
                err = "VBR_VIDEO requires --gop >= 1";
                return false;
            }
            if (!std::isfinite(cfg.iframe_ratio) || cfg.iframe_ratio < 1.0) {
                err = "VBR_VIDEO requires --iframe-ratio >= 1.0";
                return false;
            }
            if (!std::isfinite(cfg.pframe_jitter) || cfg.pframe_jitter < 0.0 ||
                cfg.pframe_jitter >= 1.0) {
                err = "VBR_VIDEO requires 0.0 <= --pframe-jitter < 1.0";
                return false;
            }
            if (!std::isfinite(cfg.frame_pacing_span) || cfg.frame_pacing_span < 0.0 ||
                cfg.frame_pacing_span > 0.95) {
                err = "VBR_VIDEO requires 0.0 <= --frame-pacing <= 0.95";
                return false;
            }
            const double b_gop_raw =
                (cfg.rate_mbps * 1e6 / 8.0) * (static_cast<double>(cfg.gop) / cfg.fps);
            const double mean_p =
                b_gop_raw / (cfg.iframe_ratio + static_cast<double>(cfg.gop - 1U));
            const double mean_i = cfg.iframe_ratio * mean_p;
            const double max_frame_cap =
                255.0 * static_cast<double>(cfg.max_payload +
                                            (cfg.rate_mode == RateAccountingMode::IPV4_WIRE ? 28U : 0U));
            if (mean_i > max_frame_cap) {
                err = "VBR_VIDEO GOP I-frame size exceeds 255 * max_payload at requested bitrate/fps";
                return false;
            }
            break;
        }
        case TrafficProfile::DIGITAL_TWIN: {
            if (!std::isfinite(cfg.update_hz) || cfg.update_hz <= 0.0) {
                err = "DIGITAL_TWIN requires --update-hz > 0";
                return false;
            }
            if (cfg.min_bytes < hdr_len) {
                err = "DIGITAL_TWIN requires --min-bytes >= header length";
                return false;
            }
            if (cfg.max_bytes < cfg.min_bytes || cfg.max_bytes > cfg.max_payload) {
                err = "DIGITAL_TWIN requires --min-bytes <= --max-bytes <= --max-payload";
                return false;
            }
            if (cfg.snapshot_every < 1U) {
                err = "DIGITAL_TWIN requires --snapshot-every >= 1";
                return false;
            }
            const uint32_t max_snap = 255U * static_cast<uint32_t>(cfg.max_payload);
            if (cfg.snapshot_bytes < hdr_len ||
                static_cast<uint32_t>(cfg.snapshot_bytes) > max_snap) {
                err = "DIGITAL_TWIN --snapshot-bytes must be in [hdr_len, 255 * max_payload]";
                return false;
            }
            break;
        }
        case TrafficProfile::CSV_TRACE: {
            if (cfg.trace_csv.empty()) {
                err = "CSV_TRACE requires --trace-csv <path>";
                return false;
            }
            std::vector<CsvTraceRow> rows;
            if (!LoadCsvTraceFile(cfg.trace_csv, hdr_len, rows, err)) {
                return false;
            }
            break;
        }
    }
    return true;
}

class PayloadBuilder {
public:
    PayloadBuilder(uint8_t payload_type,
                   uint32_t ssrc,
                   bool rtp_ext,
                   bool enable_crc32,
                   ClockSource clock,
                   uint64_t prng_seed) noexcept
        : payload_type_(payload_type),
          ssrc_(ssrc),
          rtp_ext_(rtp_ext),
          enable_crc32_(enable_crc32),
          clock_(clock),
          prng_seed_(prng_seed) {}

    size_t BuildDatagram(const PacketPlan& plan,
                         uint32_t seq32,
                         uint64_t tx_timestamp_ns,
                         const uint8_t** out_ptr) noexcept {
        RtpProbeMetadata meta{};
        meta.seq32 = seq32;
        meta.rtp_timestamp_90khz = ComputeRtpTimestamp90kHz(plan.frame_rel_time_ns);
        meta.ssrc = ssrc_;
        meta.payload_type = payload_type_;
        meta.marker = (static_cast<uint16_t>(plan.frag_idx) + 1U ==
                       static_cast<uint16_t>(plan.frag_count));
        meta.has_ext = rtp_ext_;
        meta.ext_flags =
            static_cast<uint8_t>((plan.is_keyframe ? EXT_FLAG_KEYFRAME : 0U) |
                                 (clock_ == ClockSource::REALTIME ? EXT_FLAG_CLOCK_REALTIME : 0U) |
                                 (enable_crc32_ ? EXT_FLAG_CRC32_ENABLED : 0U));
        meta.frag_idx = plan.frag_idx;
        meta.frag_count = plan.frag_count;
        meta.frame_id = plan.frame_id;
        meta.tx_timestamp_ns = tx_timestamp_ns;
        meta.prng_seed = prng_seed_;

        const size_t n = BuildRtpProbeDatagram(buf_.data(), plan.udp_payload_bytes, meta);
        if (out_ptr != nullptr) {
            *out_ptr = buf_.data();
        }
        return n;
    }

private:
    std::array<uint8_t, 65536> buf_{};
    uint8_t payload_type_;
    uint32_t ssrc_;
    bool rtp_ext_;
    bool enable_crc32_;
    ClockSource clock_;
    uint64_t prng_seed_;
};

class AbsoluteDeadlinePacer {
public:
    void Reset(uint64_t start_mono_ns, uint64_t max_catchup_ns) noexcept {
        (void)start_mono_ns;
        max_catchup_ns_ = max_catchup_ns;
    }

    uint64_t WaitUntilNextAndComputeLateness(uint64_t& deadline_ns,
                                             const std::atomic<bool>* stop_flag = nullptr) noexcept {
        struct timespec ts {};
        ts.tv_sec = static_cast<time_t>(deadline_ns / 1000000000ULL);
        ts.tv_nsec = static_cast<long>(deadline_ns % 1000000000ULL);
        while (true) {
            const int rc = clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, nullptr);
            if (rc == 0) {
                break;
            }
            if (rc == EINTR) {
                if (stop_flag != nullptr && stop_flag->load(std::memory_order_relaxed)) {
                    break;
                }
                continue;
            }
            break;
        }
        const uint64_t now_ns = NowMonotonicNs();
        const uint64_t lateness = (now_ns > deadline_ns) ? (now_ns - deadline_ns) : 0ULL;
        if (now_ns > deadline_ns + max_catchup_ns_) {
            deadline_ns = now_ns;
        }
        return lateness;
    }

private:
    uint64_t max_catchup_ns_ = 50000000ULL;
};

class UdpTransportSender {
public:
    UdpTransportSender() = default;
    ~UdpTransportSender() { Close(); }

    UdpTransportSender(const UdpTransportSender&) = delete;
    UdpTransportSender& operator=(const UdpTransportSender&) = delete;

    bool Open(const TxAppConfig& cfg, std::string& err) {
        Close();
        std::memset(&dst_addr_, 0, sizeof(dst_addr_));
        dst_addr_.sin_family = AF_INET;
        dst_addr_.sin_port = htons(cfg.dst_port);
        if (inet_pton(AF_INET, cfg.dst_ip.c_str(), &dst_addr_.sin_addr) != 1) {
            err = "Invalid destination IPv4 address: " + cfg.dst_ip;
            return false;
        }

        const uint32_t ip_host = ntohl(dst_addr_.sin_addr.s_addr);
        is_multicast_ = ((ip_host & 0xF0000000U) == 0xE0000000U);

        fd_ = ::socket(AF_INET, SOCK_DGRAM, 0);
        if (fd_ < 0) {
            err = std::string("socket(AF_INET, SOCK_DGRAM) failed: ") + std::strerror(errno);
            return false;
        }

        const int sndbuf = cfg.sndbuf_bytes;
#ifdef SO_SNDBUFFORCE
        if (::setsockopt(fd_, SOL_SOCKET, SO_SNDBUFFORCE, &sndbuf, sizeof(sndbuf)) < 0) {
            (void)::setsockopt(fd_, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));
        }
#else
        (void)::setsockopt(fd_, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));
#endif

        if (cfg.bind_device && !cfg.iface.empty()) {
            struct in_addr tmp_ip {};
            if (inet_pton(AF_INET, cfg.iface.c_str(), &tmp_ip) != 1) {
                if (::setsockopt(fd_, SOL_SOCKET, SO_BINDTODEVICE,
                                 cfg.iface.c_str(),
                                 static_cast<socklen_t>(cfg.iface.size() + 1U)) < 0) {
                    err = std::string("setsockopt(SO_BINDTODEVICE, ") + cfg.iface +
                          ") failed: " + std::strerror(errno);
                    Close();
                    return false;
                }
            }
        }

        const int tos = static_cast<int>(cfg.dscp) << 2;
        if (::setsockopt(fd_, IPPROTO_IP, IP_TOS, &tos, sizeof(tos)) < 0) {
            err = std::string("setsockopt(IP_TOS) failed: ") + std::strerror(errno);
            Close();
            return false;
        }

        if (is_multicast_) {
            const int ttl = static_cast<int>(cfg.ttl);
            if (::setsockopt(fd_, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, sizeof(ttl)) < 0) {
                err = std::string("setsockopt(IP_MULTICAST_TTL) failed: ") + std::strerror(errno);
                Close();
                return false;
            }
            const int loop = cfg.mcast_loop ? 1 : 0;
            if (::setsockopt(fd_, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, sizeof(loop)) < 0) {
                err = std::string("setsockopt(IP_MULTICAST_LOOP) failed: ") + std::strerror(errno);
                Close();
                return false;
            }
            if (!cfg.iface.empty()) {
                struct in_addr if_addr {};
                if (inet_pton(AF_INET, cfg.iface.c_str(), &if_addr) == 1) {
                    if (::setsockopt(fd_, IPPROTO_IP, IP_MULTICAST_IF,
                                     &if_addr, sizeof(if_addr)) < 0) {
                        err = std::string("setsockopt(IP_MULTICAST_IF addr) failed: ") +
                              std::strerror(errno);
                        Close();
                        return false;
                    }
                } else {
                    const unsigned int ifindex = if_nametoindex(cfg.iface.c_str());
                    if (ifindex == 0U) {
                        err = "Unknown multicast interface: " + cfg.iface;
                        Close();
                        return false;
                    }
                    struct ip_mreqn mreq {};
                    mreq.imr_ifindex = static_cast<int>(ifindex);
                    if (::setsockopt(fd_, IPPROTO_IP, IP_MULTICAST_IF,
                                     &mreq, sizeof(mreq)) < 0) {
                        err = std::string("setsockopt(IP_MULTICAST_IF ifindex) failed: ") +
                              std::strerror(errno);
                        Close();
                        return false;
                    }
                }
            }
        }
        return true;
    }

    bool Send(const uint8_t* data, size_t len, int& out_errno) noexcept {
        out_errno = 0;
        if (fd_ < 0) {
            out_errno = EBADF;
            return false;
        }
        while (true) {
            const ssize_t sent = ::sendto(
                fd_, data, len, 0,
                reinterpret_cast<const struct sockaddr*>(&dst_addr_),
                sizeof(dst_addr_));
            if (sent < 0) {
                if (errno == EINTR) {
                    continue;
                }
                out_errno = errno;
                return false;
            }
            if (static_cast<size_t>(sent) != len) {
                out_errno = EIO;
                return false;
            }
            return true;
        }
    }

    void Close() noexcept {
        if (fd_ >= 0) {
            ::close(fd_);
            fd_ = -1;
        }
        is_multicast_ = false;
    }

    int Fd() const noexcept { return fd_; }
    bool IsMulticast() const noexcept { return is_multicast_; }

private:
    int fd_ = -1;
    bool is_multicast_ = false;
    struct sockaddr_in dst_addr_ {};
};

struct TxIntervalStats {
    uint64_t interval_idx = 0;
    double elapsed_sec = 0.0;
    uint64_t interval_pkts = 0;
    uint64_t interval_udp_bytes = 0;
    double interval_mbps = 0.0;
    uint64_t cum_pkts = 0;
    uint64_t cum_udp_bytes = 0;
    uint64_t cum_frames = 0;
    uint64_t cum_keyframes = 0;
    uint64_t send_errors = 0;
    double max_pacing_lateness_us = 0.0;
};

struct TxSummaryStats {
    uint16_t flow_id = 1;
    uint32_t ssrc = 0;
    std::string profile = "cbr";
    std::string dst_ip = "239.192.1.1";
    uint16_t dst_port = 5001;
    bool rtp_ext = true;
    uint8_t rtp_pt = PT_CBR_PROBE;
    double elapsed_sec = 0.0;
    uint64_t total_pkts = 0;
    uint64_t total_udp_bytes = 0;
    uint64_t total_frames = 0;
    uint64_t total_keyframes = 0;
    double avg_udp_mbps = 0.0;
    uint64_t send_errors = 0;
    double max_pacing_lateness_us = 0.0;
};

class TxMetricsRecorder {
public:
    void SetContext(const TxAppConfig& cfg) {
        summary_.flow_id = cfg.flow_id;
        summary_.ssrc = ResolveSsrc(cfg);
        summary_.profile = ProfileToString(cfg.profile);
        summary_.dst_ip = cfg.dst_ip;
        summary_.dst_port = cfg.dst_port;
        summary_.rtp_ext = cfg.rtp_ext;
        summary_.rtp_pt = ResolveRtpPayloadType(cfg);
    }

    bool Init(const std::string& stats_csv_path, uint32_t interval_ms, std::string& err) {
        csv_path_ = stats_csv_path;
        interval_ns_ = static_cast<uint64_t>(interval_ms) * 1000000ULL;
        start_mono_ns_ = NowMonotonicNs();
        last_flush_mono_ns_ = start_mono_ns_;
        next_flush_mono_ns_ = start_mono_ns_ + interval_ns_;
        interval_idx_ = 0;
        cum_pkts_ = 0;
        cum_udp_bytes_ = 0;
        cum_frames_ = 0;
        cum_keyframes_ = 0;
        send_errors_ = 0;
        interval_pkts_ = 0;
        interval_udp_bytes_ = 0;
        interval_max_lateness_ns_ = 0;
        global_max_lateness_ns_ = 0;

        if (csv_path_.empty()) {
            return true;
        }

        std::error_code ec;
        const std::filesystem::path p(csv_path_);
        if (p.has_parent_path()) {
            std::filesystem::create_directories(p.parent_path(), ec);
            if (ec) {
                err = "Failed to create parent directory for stats CSV '" + csv_path_ +
                      "': " + ec.message();
                return false;
            }
        }
        csv_file_.open(csv_path_, std::ios::out | std::ios::trunc);
        if (!csv_file_.is_open()) {
            err = "Failed to open stats CSV file: " + csv_path_;
            return false;
        }
        csv_file_ << "interval_idx,elapsed_sec,interval_pkts,interval_udp_bytes,"
                     "interval_mbps,cum_pkts,cum_udp_bytes,cum_frames,cum_keyframes,"
                     "send_errors,max_pacing_lateness_us\n";
        if (!csv_file_.good()) {
            err = "Failed to write stats CSV header: " + csv_path_;
            return false;
        }
        return true;
    }

    void SetStartTimeNs(uint64_t start_mono_ns) noexcept {
        start_mono_ns_ = start_mono_ns;
        last_flush_mono_ns_ = start_mono_ns;
        next_flush_mono_ns_ = start_mono_ns + interval_ns_;
    }

    void RecordPacket(const PacketPlan& plan,
                      size_t udp_bytes,
                      bool send_ok,
                      uint64_t lateness_ns,
                      uint64_t now_mono_ns) noexcept {
        (void)now_mono_ns;
        if (lateness_ns > interval_max_lateness_ns_) {
            interval_max_lateness_ns_ = lateness_ns;
        }
        if (lateness_ns > global_max_lateness_ns_) {
            global_max_lateness_ns_ = lateness_ns;
        }
        if (send_ok) {
            ++cum_pkts_;
            cum_udp_bytes_ += static_cast<uint64_t>(udp_bytes);
            ++interval_pkts_;
            interval_udp_bytes_ += static_cast<uint64_t>(udp_bytes);
            if (plan.frag_idx == 0U) {
                ++cum_frames_;
                if (plan.is_keyframe) {
                    ++cum_keyframes_;
                }
            }
        } else {
            ++send_errors_;
        }
    }

    void MaybeFlushInterval(uint64_t now_mono_ns) {
        if (now_mono_ns < next_flush_mono_ns_) {
            return;
        }
        FlushIntervalRow(now_mono_ns);
        while (next_flush_mono_ns_ <= now_mono_ns) {
            next_flush_mono_ns_ += interval_ns_;
        }
    }

    TxSummaryStats Finalize(uint64_t elapsed_ns, const std::string& summary_json_path) {
        if (interval_pkts_ > 0U || interval_idx_ == 0U) {
            FlushIntervalRow(start_mono_ns_ + elapsed_ns);
        }
        if (csv_file_.is_open()) {
            csv_file_.flush();
            csv_file_.close();
        }

        const double elapsed_sec = static_cast<double>(elapsed_ns) / 1e9;
        summary_.elapsed_sec = elapsed_sec;
        summary_.total_pkts = cum_pkts_;
        summary_.total_udp_bytes = cum_udp_bytes_;
        summary_.total_frames = cum_frames_;
        summary_.total_keyframes = cum_keyframes_;
        summary_.avg_udp_mbps = (elapsed_sec > 0.0)
                                    ? (static_cast<double>(cum_udp_bytes_) * 8.0) /
                                          (elapsed_sec * 1e6)
                                    : 0.0;
        summary_.send_errors = send_errors_;
        summary_.max_pacing_lateness_us = static_cast<double>(global_max_lateness_ns_) / 1000.0;

        if (!summary_json_path.empty()) {
            WriteSummaryJson(summary_json_path, summary_);
        }
        return summary_;
    }

private:
    void FlushIntervalRow(uint64_t now_mono_ns) {
        if (!csv_file_.is_open()) {
            interval_pkts_ = 0;
            interval_udp_bytes_ = 0;
            interval_max_lateness_ns_ = 0;
            last_flush_mono_ns_ = now_mono_ns;
            ++interval_idx_;
            return;
        }
        const uint64_t dt_ns =
            (now_mono_ns > last_flush_mono_ns_) ? (now_mono_ns - last_flush_mono_ns_) : 1ULL;
        const double dt_sec = static_cast<double>(dt_ns) / 1e9;
        const double elapsed_sec =
            (now_mono_ns > start_mono_ns_)
                ? (static_cast<double>(now_mono_ns - start_mono_ns_) / 1e9)
                : 0.0;
        const double interval_mbps =
            (static_cast<double>(interval_udp_bytes_) * 8.0) / (dt_sec * 1e6);
        const double max_late_us =
            static_cast<double>(interval_max_lateness_ns_) / 1000.0;

        csv_file_ << interval_idx_ << ","
                  << std::fixed << std::setprecision(6) << elapsed_sec << ","
                  << interval_pkts_ << ","
                  << interval_udp_bytes_ << ","
                  << std::fixed << std::setprecision(4) << interval_mbps << ","
                  << cum_pkts_ << ","
                  << cum_udp_bytes_ << ","
                  << cum_frames_ << ","
                  << cum_keyframes_ << ","
                  << send_errors_ << ","
                  << std::fixed << std::setprecision(1) << max_late_us << "\n";

        interval_pkts_ = 0;
        interval_udp_bytes_ = 0;
        interval_max_lateness_ns_ = 0;
        last_flush_mono_ns_ = now_mono_ns;
        ++interval_idx_;
    }

    static std::string FormatHexSsrc(uint32_t ssrc) {
        char buf[16];
        std::snprintf(buf, sizeof(buf), "0x%08x", ssrc);
        return std::string(buf);
    }

    static std::string EscapeJson(const std::string& s) {
        std::string out;
        out.reserve(s.size());
        for (char c : s) {
            if (c == '\\' || c == '"') {
                out.push_back('\\');
            }
            out.push_back(c);
        }
        return out;
    }

    static void WriteSummaryJson(const std::string& path, const TxSummaryStats& s) {
        std::error_code ec;
        const std::filesystem::path p(path);
        if (p.has_parent_path()) {
            std::filesystem::create_directories(p.parent_path(), ec);
        }
        std::ofstream ofs(path, std::ios::out | std::ios::trunc);
        if (!ofs.is_open()) {
            return;
        }
        ofs << "{\n"
            << "  \"flow_id\": " << s.flow_id << ",\n"
            << "  \"ssrc\": \"" << FormatHexSsrc(s.ssrc) << "\",\n"
            << "  \"profile\": \"" << EscapeJson(s.profile) << "\",\n"
            << "  \"dst_ip\": \"" << EscapeJson(s.dst_ip) << "\",\n"
            << "  \"dst_port\": " << s.dst_port << ",\n"
            << "  \"rtp_ext\": " << (s.rtp_ext ? "true" : "false") << ",\n"
            << "  \"rtp_pt\": " << static_cast<unsigned int>(s.rtp_pt) << ",\n"
            << std::fixed << std::setprecision(4)
            << "  \"elapsed_sec\": " << s.elapsed_sec << ",\n"
            << "  \"total_pkts\": " << s.total_pkts << ",\n"
            << "  \"total_udp_bytes\": " << s.total_udp_bytes << ",\n"
            << "  \"total_frames\": " << s.total_frames << ",\n"
            << "  \"total_keyframes\": " << s.total_keyframes << ",\n"
            << std::fixed << std::setprecision(4)
            << "  \"avg_udp_mbps\": " << s.avg_udp_mbps << ",\n"
            << "  \"send_errors\": " << s.send_errors << ",\n"
            << std::fixed << std::setprecision(1)
            << "  \"max_pacing_lateness_us\": " << s.max_pacing_lateness_us << "\n"
            << "}\n";
        ofs.flush();
    }

    TxSummaryStats summary_{};
    std::string csv_path_;
    std::ofstream csv_file_;
    uint64_t interval_ns_ = 1000000000ULL;
    uint64_t start_mono_ns_ = 0;
    uint64_t last_flush_mono_ns_ = 0;
    uint64_t next_flush_mono_ns_ = 0;
    uint64_t interval_idx_ = 0;
    uint64_t cum_pkts_ = 0;
    uint64_t cum_udp_bytes_ = 0;
    uint64_t cum_frames_ = 0;
    uint64_t cum_keyframes_ = 0;
    uint64_t send_errors_ = 0;
    uint64_t interval_pkts_ = 0;
    uint64_t interval_udp_bytes_ = 0;
    uint64_t interval_max_lateness_ns_ = 0;
    uint64_t global_max_lateness_ns_ = 0;
};

class UdpTxApplication {
public:
    int Run(const TxAppConfig& cfg,
            std::atomic<bool>& stop_flag,
            const std::function<void(int)>& on_socket_ready = nullptr) {
        std::string err;
        if (!ValidateTxConfig(cfg, err)) {
            std::cerr << "[udp_tx_app] Config error: " << err << "\n";
            return 1;
        }

        if (cfg.rt_prio > 0 || cfg.cpu_core >= 0) {
            std::string notice;
            (void)ApplyRealtimeProcessTuning(cfg.rt_prio, cfg.cpu_core, notice);
            if (!notice.empty() && !cfg.quiet) {
                std::cerr << "[udp_tx_app] " << notice << "\n";
            }
        }

        UdpTransportSender sender;
        if (!sender.Open(cfg, err)) {
            std::cerr << "[udp_tx_app] Socket error: " << err << "\n";
            return 2;
        }
        if (on_socket_ready) {
            on_socket_ready(sender.Fd());
        }

        const uint32_t ssrc = ResolveSsrc(cfg);
        const uint8_t pt = ResolveRtpPayloadType(cfg);
        PayloadBuilder builder(pt, ssrc, cfg.rtp_ext, cfg.enable_crc32,
                               cfg.clock_source, cfg.prng_seed);
        std::unique_ptr<ITrafficGenerator> gen = MakeTrafficGenerator(cfg);

        TxMetricsRecorder metrics;
        metrics.SetContext(cfg);
        const std::string csv_path = ResolveStatsCsvPath(cfg);
        if (!metrics.Init(csv_path, cfg.interval_ms, err)) {
            std::cerr << "[udp_tx_app] Telemetry error: " << err << "\n";
            sender.Close();
            return 2;
        }

        const uint64_t t_start_mono = NowMonotonicNs();
        metrics.SetStartTimeNs(t_start_mono);

        uint64_t next_deadline_ns = t_start_mono;
        AbsoluteDeadlinePacer pacer;
        pacer.Reset(t_start_mono, cfg.max_catchup_ms * 1000000ULL);

        const uint64_t end_mono_ns =
            (cfg.duration_sec > 0.0)
                ? (t_start_mono + static_cast<uint64_t>(std::llround(cfg.duration_sec * 1e9)))
                : std::numeric_limits<uint64_t>::max();

        uint32_t seq32 = 0;
        uint64_t sent_pkts = 0;
        int last_errno = 0;

        while (!stop_flag.load(std::memory_order_relaxed)) {
            if (cfg.max_packets > 0ULL && sent_pkts >= cfg.max_packets) {
                break;
            }
            const PacketPlan plan = gen->NextPacket(seq32);
            if (plan.end_of_stream) {
                break;
            }
            if (next_deadline_ns >= end_mono_ns) {
                break;
            }

            const uint64_t lateness_ns =
                pacer.WaitUntilNextAndComputeLateness(next_deadline_ns, &stop_flag);
            if (stop_flag.load(std::memory_order_relaxed)) {
                break;
            }

            const uint64_t tx_ts_ns =
                (cfg.clock_source == ClockSource::MONOTONIC) ? NowMonotonicNs() : NowRealtimeNs();
            const uint8_t* pkt_ptr = nullptr;
            const size_t pkt_len = builder.BuildDatagram(plan, seq32, tx_ts_ns, &pkt_ptr);
            const bool ok = (pkt_len > 0U) && sender.Send(pkt_ptr, pkt_len, last_errno);
            const uint64_t now_mono = NowMonotonicNs();

            metrics.RecordPacket(plan, pkt_len, ok, lateness_ns, now_mono);
            metrics.MaybeFlushInterval(now_mono);

            next_deadline_ns += plan.wait_after_ns;
            ++seq32;
            ++sent_pkts;
        }

        const uint64_t elapsed_ns = NowMonotonicNs() - t_start_mono;
        const TxSummaryStats summary = metrics.Finalize(elapsed_ns, cfg.summary_json);
        sender.Close();

        if (!cfg.quiet) {
            std::cout << "[udp_tx_app] flow=" << summary.flow_id
                      << " profile=" << summary.profile
                      << " dst=" << summary.dst_ip << ":" << summary.dst_port
                      << " pkts=" << summary.total_pkts
                      << " bytes=" << summary.total_udp_bytes
                      << " avg_mbps=" << std::fixed << std::setprecision(4) << summary.avg_udp_mbps
                      << " errors=" << summary.send_errors
                      << " max_late_us=" << std::fixed << std::setprecision(1)
                      << summary.max_pacing_lateness_us << "\n";
        }
        return 0;
    }
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_UDP_TX_ENGINE_HPP
