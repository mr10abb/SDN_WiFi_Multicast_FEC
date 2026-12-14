#ifndef SDN_TESTBED_FEC_TX_ENGINE_HPP
#define SDN_TESTBED_FEC_TX_ENGINE_HPP

#include <arpa/inet.h>
#include <fcntl.h>
#include <net/if.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <deque>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iomanip>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

#include "al_fec_wire.hpp"
#include "gf256_rs_codec.hpp"
#include "linux_diag_reader.hpp"
#include "mpegts_inspector.hpp"
#include "option_b_vbr3_codec.hpp"
#include "raptorq_rfc6330.hpp"
#include "v3_control_core.hpp"

namespace sdn_testbed {

inline uint64_t FecTxNowMonotonicNs() noexcept {
    struct timespec ts {};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
           static_cast<uint64_t>(ts.tv_nsec);
}

enum class FecTxMode : uint8_t {
    STATIC_NONSDN = 0U,
    N2PLUS_NONSDN = 1U,
    SDN_RAW_CIDR = 2U,
    UDP_LOOPBACK_SHIM = 3U,
};

enum class LayerScheduleMode : uint8_t {
    LOG = 0U,
    UNIT = 1U,
    UNIFORM = 2U,
    POW2 = 3U,
};

inline v3ctrl::LayerScheduleKind ToV3LayerScheduleKind(LayerScheduleMode m) noexcept {
    return static_cast<v3ctrl::LayerScheduleKind>(static_cast<uint8_t>(m));
}

inline const char* FecTxModeToString(FecTxMode m) noexcept {
    switch (m) {
        case FecTxMode::STATIC_NONSDN: return "static_nonsdn";
        case FecTxMode::N2PLUS_NONSDN: return "n2plus_nonsdn";
        case FecTxMode::SDN_RAW_CIDR: return "sdn_raw_cidr";
        case FecTxMode::UDP_LOOPBACK_SHIM: return "udp_loopback_shim";
    }
    return "static_nonsdn";
}

inline const char* LayerScheduleModeToString(LayerScheduleMode m) noexcept {
    switch (m) {
        case LayerScheduleMode::LOG: return "log";
        case LayerScheduleMode::UNIT: return "unit";
        case LayerScheduleMode::UNIFORM: return "uniform";
        case LayerScheduleMode::POW2: return "pow2";
    }
    return "log";
}

struct FecTxConfig {
    std::string in_ip = "127.0.0.1";
    uint16_t in_port = 6000U;
    uint16_t flow_id = 1U;
    FecTxMode tx_mode = FecTxMode::STATIC_NONSDN;

    std::string sys_dst = "";   // Empty => 239.192.<flow_id>.1:<dst_port>
    std::string rep_dst = "";   // Empty => 239.192.<flow_id>.2:<dst_port>
    uint16_t dst_port = 5001U;
    std::string iface = "";
    uint8_t ttl = 8U;
    bool mcast_loop = true;
    uint8_t dscp = kDscpCs4AcVi;
    int rcvbuf_bytes = 8 * 1024 * 1024;
    int sndbuf_bytes = 8 * 1024 * 1024;

    uint32_t block_ms = 200U;
    uint16_t max_k = 400U;
    uint16_t vbr3_sym_bytes = 0U;
    uint16_t vbr3_m_pack = 1U;
    OptionBCodecMode codec_mode = OptionBCodecMode::AUTO;
    RsMatrixType rs_matrix = RsMatrixType::RFC6865_VANDERMONDE;

    double static_fec_pct = 40.0;
    int static_repair_pkts = -1;
    uint16_t r_max = 0U;
    uint8_t l_max = 8U;
    LayerScheduleMode layer_schedule = LayerScheduleMode::LOG;
    uint8_t sdn_mode = 0U;
    uint16_t cap_port = kNorthboundCapPort;
    uint32_t cap_lease_ms = 2000U;

    double duration_sec = 0.0;
    double max_wait_sec = 0.0;
    uint32_t idle_exit_ms = 0U;
    int rt_prio = 0;
    int cpu_core = -1;
    bool bind_device = false;

    std::string stats_csv = "";
    std::string summary_json = "";
    uint32_t interval_ms = 1000U;
    bool quiet = false;
};

inline void ResolveFecTxDestinations(const FecTxConfig& cfg,
                                     std::string& sys_ip,
                                     uint16_t& sys_port,
                                     std::string& rep_ip,
                                     uint16_t& rep_port) {
    if (!cfg.sys_dst.empty() && ParseIpPortString(cfg.sys_dst, sys_ip, sys_port)) {
        // Parsed from sys_dst
    } else {
        sys_ip = "239.192." + std::to_string(cfg.flow_id & 0xFFU) + ".1";
        sys_port = cfg.dst_port;
    }
    if (!cfg.rep_dst.empty() && ParseIpPortString(cfg.rep_dst, rep_ip, rep_port)) {
        // Parsed from rep_dst
    } else {
        rep_ip = "239.192." + std::to_string(cfg.flow_id & 0xFFU) + ".2";
        rep_port = cfg.dst_port;
    }
}

inline std::string ResolveFecTxCsvPath(const FecTxConfig& cfg) {
    if (cfg.stats_csv == "none") {
        return "";
    }
    if (!cfg.stats_csv.empty()) {
        return cfg.stats_csv;
    }
    return "/dev/shm/sdn_fec_testbed/fec_tx_flow" + std::to_string(cfg.flow_id) + ".csv";
}

inline bool ValidateFecTxConfig(const FecTxConfig& cfg, std::string& err) {
    struct in_addr addr {};
    if (inet_pton(AF_INET, cfg.in_ip.c_str(), &addr) != 1) {
        err = "Invalid IPv4 --in-ip: " + cfg.in_ip;
        return false;
    }
    if (cfg.flow_id < 1U) {
        err = "--flow-id must be >= 1";
        return false;
    }
    if (!cfg.sys_dst.empty()) {
        std::string ip;
        uint16_t p = 0U;
        if (!ParseIpPortString(cfg.sys_dst, ip, p)) {
            err = "Invalid --sys-dst (expected ip:port): " + cfg.sys_dst;
            return false;
        }
    }
    if (!cfg.rep_dst.empty()) {
        std::string ip;
        uint16_t p = 0U;
        if (!ParseIpPortString(cfg.rep_dst, ip, p)) {
            err = "Invalid --rep-dst (expected ip:port): " + cfg.rep_dst;
            return false;
        }
    }
    if (cfg.dst_port < 1U) {
        err = "--dst-port must be >= 1";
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
    if (cfg.rcvbuf_bytes < 4096 || cfg.sndbuf_bytes < 4096) {
        err = "--rcvbuf-bytes / --sndbuf-bytes must be >= 4096";
        return false;
    }
    if (cfg.block_ms < 10U) {
        err = "--block-ms must be >= 10";
        return false;
    }
    if (cfg.max_k < 1U || cfg.max_k > kMaxFecSourceBlockK) {
        err = "--max-k must be in [1, 56403]";
        return false;
    }
    if (cfg.vbr3_sym_bytes != 0U &&
        (cfg.vbr3_sym_bytes < 16U || cfg.vbr3_sym_bytes > kMaxFecSymbolBytes)) {
        err = "--vbr3-sym-bytes must be 0 or in [16, 16383]";
        return false;
    }
    if (cfg.vbr3_m_pack < 1U) {
        err = "--vbr3-m-pack must be >= 1";
        return false;
    }
    if (!std::isfinite(cfg.static_fec_pct) || cfg.static_fec_pct < 0.0) {
        err = "--static-fec-pct must be >= 0";
        return false;
    }
    if (cfg.l_max < 1U || cfg.l_max > 64U) {
        err = "--l-max must be in [1, 64]";
        return false;
    }
    if (cfg.sdn_mode > 1U) {
        err = "--sdn-mode must be 0 or 1";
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
    if (!std::isfinite(cfg.duration_sec) || cfg.duration_sec < 0.0 ||
        !std::isfinite(cfg.max_wait_sec) || cfg.max_wait_sec < 0.0) {
        err = "--duration-sec / --max-wait-sec must be finite and >= 0";
        return false;
    }
    if (cfg.interval_ms < 50U) {
        err = "--interval-ms must be >= 50";
        return false;
    }
    return true;
}

class LayerScheduleMapper {
public:
    // Maps repair symbol/packet index in [0 .. total-1] to 1-based layer via v3_control_core.
    static uint8_t MapToLayer(size_t idx,
                              size_t total,
                              uint8_t l_max,
                              LayerScheduleMode mode) noexcept {
        if (total == 0U || (l_max <= 1U && mode != LayerScheduleMode::UNIT)) {
            return 1U;
        }
        const uint16_t r_total = static_cast<uint16_t>(std::min<size_t>(total, 65535U));
        const uint16_t p_idx = static_cast<uint16_t>(std::min<size_t>(idx, 65534U));
        const uint16_t layer = v3ctrl::MapRepairPacketIndexToLayer1Based(
            p_idx, r_total, l_max, ToV3LayerScheduleKind(mode));
        return static_cast<uint8_t>(std::min<uint16_t>(layer, 255U));
    }
};

struct ScheduledRepairPacket {
    uint64_t due_mono_ns = 0;
    uint8_t layer_id = 1U;
    std::vector<uint8_t> payload;
};

class CausalInterleavedPacer {
public:
    void ScheduleBlock(std::vector<std::pair<uint8_t, std::vector<uint8_t>>>& pkts,
                       uint64_t start_mono_ns,
                       uint64_t block_window_ns) {
        if (pkts.empty()) {
            return;
        }
        const size_t m = pkts.size();
        const uint64_t window_ns = std::max<uint64_t>(1ULL, block_window_ns);
        for (size_t i = 0U; i < m; ++i) {
            ScheduledRepairPacket item{};
            item.due_mono_ns = start_mono_ns + (static_cast<uint64_t>(i) * window_ns) /
                                                   static_cast<uint64_t>(m);
            item.layer_id = pkts[i].first;
            item.payload = std::move(pkts[i].second);
            queue_.push_back(std::move(item));
        }
    }

    bool Empty() const noexcept { return queue_.empty(); }

    uint64_t NextDueNs() const noexcept {
        return queue_.empty() ? 0ULL : queue_.front().due_mono_ns;
    }

    bool PopIfDue(uint64_t now_mono_ns, ScheduledRepairPacket& out) noexcept {
        if (queue_.empty() || queue_.front().due_mono_ns > now_mono_ns) {
            return false;
        }
        out = std::move(queue_.front());
        queue_.pop_front();
        return true;
    }

    bool PopImmediate(ScheduledRepairPacket& out) noexcept {
        if (queue_.empty()) {
            return false;
        }
        out = std::move(queue_.front());
        queue_.pop_front();
        return true;
    }

private:
    std::deque<ScheduledRepairPacket> queue_;
};

class FecTxTransport {
public:
    FecTxTransport() = default;
    ~FecTxTransport() { Close(); }

    FecTxTransport(const FecTxTransport&) = delete;
    FecTxTransport& operator=(const FecTxTransport&) = delete;

    bool Open(const FecTxConfig& cfg, std::string& err) {
        Close();
        cfg_ = cfg;
        ResolveFecTxDestinations(cfg, sys_ip_, sys_port_, rep_ip_, rep_port_);

        // 1. Ingress UDP socket (non-blocking)
        in_fd_ = ::socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, IPPROTO_UDP);
        if (in_fd_ < 0) {
            err = std::string("Ingress socket() failed: ") + std::strerror(errno);
            return false;
        }
        const int one = 1;
        (void)::setsockopt(in_fd_, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        TrySetBuffer(in_fd_, SO_RCVBUF,
#ifdef SO_RCVBUFFORCE
                     SO_RCVBUFFORCE,
#else
                     SO_RCVBUF,
#endif
                     cfg.rcvbuf_bytes);

        struct sockaddr_in in_addr {};
        in_addr.sin_family = AF_INET;
        in_addr.sin_port = htons(cfg.in_port);
        (void)inet_pton(AF_INET, cfg.in_ip.c_str(), &in_addr.sin_addr);
        if (::bind(in_fd_, reinterpret_cast<const struct sockaddr*>(&in_addr),
                   sizeof(in_addr)) < 0) {
            err = std::string("Ingress bind(") + cfg.in_ip + ":" +
                  std::to_string(cfg.in_port) + ") failed: " + std::strerror(errno);
            Close();
            return false;
        }
        struct sockaddr_in bound_in {};
        socklen_t blen = sizeof(bound_in);
        if (::getsockname(in_fd_, reinterpret_cast<struct sockaddr*>(&bound_in), &blen) == 0) {
            local_in_port_ = ntohs(bound_in.sin_port);
        } else {
            local_in_port_ = cfg.in_port;
        }

        // 2. Outgoing systematic socket
        if (!SetupUdpOutSocket(sys_fd_, sys_ip_, sys_port_, sys_addr_, err)) {
            Close();
            return false;
        }

        // 3. Outgoing repair socket (standard UDP or raw IP_HDRINCL)
        if (!SetupUdpOutSocket(rep_fd_, rep_ip_, rep_port_, rep_addr_, err)) {
            Close();
            return false;
        }
        if (cfg.tx_mode == FecTxMode::SDN_RAW_CIDR) {
            raw_fd_ = ::socket(AF_INET, SOCK_RAW, IPPROTO_RAW);
            if (raw_fd_ >= 0) {
                if (::setsockopt(raw_fd_, IPPROTO_IP, IP_HDRINCL, &one, sizeof(one)) == 0) {
                    TrySetBuffer(raw_fd_, SO_SNDBUF,
#ifdef SO_SNDBUFFORCE
                                 SO_SNDBUFFORCE,
#else
                                 SO_SNDBUF,
#endif
                                 cfg.sndbuf_bytes);
                    raw_active_ = true;
                } else {
                    ::close(raw_fd_);
                    raw_fd_ = -1;
                }
            }
            if (!raw_active_ && !cfg.quiet) {
                std::cerr << "[fec_tx_labeller] Notice: IP_HDRINCL raw socket unavailable ("
                          << std::strerror(errno) << "); falling back to standard UDP repair socket.\n";
            }
        }

        // 4. Optional Northbound :9102 cap control socket (for n2plus_nonsdn / sdn_raw_cidr)
        if ((cfg.tx_mode == FecTxMode::N2PLUS_NONSDN || cfg.tx_mode == FecTxMode::SDN_RAW_CIDR) &&
            cfg.cap_port > 0U) {
            cap_fd_ = ::socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, IPPROTO_UDP);
            if (cap_fd_ >= 0) {
                (void)::setsockopt(cap_fd_, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
                struct sockaddr_in cap_addr {};
                cap_addr.sin_family = AF_INET;
                cap_addr.sin_port = htons(cfg.cap_port);
                cap_addr.sin_addr.s_addr = htonl(INADDR_ANY);
                if (::bind(cap_fd_, reinterpret_cast<const struct sockaddr*>(&cap_addr),
                           sizeof(cap_addr)) < 0) {
                    if (!cfg.quiet) {
                        std::cerr << "[fec_tx_labeller] Notice: :9102 bind skipped: "
                                  << std::strerror(errno) << "\n";
                    }
                    ::close(cap_fd_);
                    cap_fd_ = -1;
                }
            }
        }
        return true;
    }

    ssize_t RecvAdu(uint8_t* buf, size_t cap) noexcept {
        if (in_fd_ < 0) {
            return -1;
        }
        const ssize_t n = ::recv(in_fd_, buf, cap, 0);
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                return 0;
            }
            return -1;
        }
        return n;
    }

    bool PollCapControl(NorthboundCapControlHeader& out_hdr) noexcept {
        if (cap_fd_ < 0) {
            return false;
        }
        std::array<uint8_t, 64> buf{};
        bool got_any = false;
        while (true) {
            const ssize_t n = ::recv(cap_fd_, buf.data(), buf.size(), 0);
            if (n <= 0) {
                break;
            }
            NorthboundCapControlHeader parsed{};
            if (ParseNorthboundCapControl(buf.data(), static_cast<size_t>(n), parsed) &&
                (parsed.flow_id == 0U || parsed.flow_id == cfg_.flow_id)) {
                out_hdr = parsed;
                got_any = true;
            }
        }
        return got_any;
    }

    bool SendSystematic(const uint8_t* data, size_t len) noexcept {
        return SendUdp(sys_fd_, sys_addr_, data, len);
    }

    bool SendRepair(uint8_t layer_id, const uint8_t* data, size_t len) {
        if (raw_active_ && raw_fd_ >= 0) {
            RawIpv4UdpParams params{};
            params.src_ip_host = MakeVirtualLayerIpv4Host(cfg_.flow_id, layer_id);
            params.dst_ip_host = ntohl(rep_addr_.sin_addr.s_addr);
            params.src_port = static_cast<uint16_t>(40000U + (cfg_.flow_id & 0x0FFFU));
            params.dst_port = rep_port_;
            params.dscp = cfg_.dscp;
            params.ttl = cfg_.ttl;
            params.ip_id = ++raw_ip_id_;
            params.dont_fragment = false;
            params.compute_udp_checksum = true;
            if (BuildRawIpv4UdpPacket(params, data, len, raw_pkt_buf_) == 0U) {
                return false;
            }
            while (true) {
                const ssize_t sent = ::sendto(
                    raw_fd_, raw_pkt_buf_.data(), raw_pkt_buf_.size(), 0,
                    reinterpret_cast<const struct sockaddr*>(&rep_addr_), sizeof(rep_addr_));
                if (sent < 0) {
                    if (errno == EINTR) continue;
                    return false;
                }
                return static_cast<size_t>(sent) == raw_pkt_buf_.size();
            }
        }
        return SendUdp(rep_fd_, rep_addr_, data, len);
    }

    void Close() noexcept {
        auto close_fd = [](int& fd) {
            if (fd >= 0) {
                ::close(fd);
                fd = -1;
            }
        };
        close_fd(in_fd_);
        close_fd(sys_fd_);
        close_fd(rep_fd_);
        close_fd(raw_fd_);
        close_fd(cap_fd_);
        raw_active_ = false;
    }

    int InFd() const noexcept { return in_fd_; }
    uint16_t LocalInPort() const noexcept { return local_in_port_; }
    const std::string& SysIp() const noexcept { return sys_ip_; }
    uint16_t SysPort() const noexcept { return sys_port_; }
    const std::string& RepIp() const noexcept { return rep_ip_; }
    uint16_t RepPort() const noexcept { return rep_port_; }
    bool RawActive() const noexcept { return raw_active_; }

private:
    static void TrySetBuffer(int fd, int opt_norm, int opt_force, int bytes) noexcept {
        if (::setsockopt(fd, SOL_SOCKET, opt_force, &bytes, sizeof(bytes)) < 0) {
            (void)::setsockopt(fd, SOL_SOCKET, opt_norm, &bytes, sizeof(bytes));
        }
    }

    bool SetupUdpOutSocket(int& fd_out,
                           const std::string& dst_ip,
                           uint16_t dst_port,
                           struct sockaddr_in& dst_addr,
                           std::string& err) {
        std::memset(&dst_addr, 0, sizeof(dst_addr));
        dst_addr.sin_family = AF_INET;
        dst_addr.sin_port = htons(dst_port);
        if (inet_pton(AF_INET, dst_ip.c_str(), &dst_addr.sin_addr) != 1) {
            err = "Invalid destination IPv4: " + dst_ip;
            return false;
        }
        fd_out = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (fd_out < 0) {
            err = std::string("socket() failed: ") + std::strerror(errno);
            return false;
        }
        TrySetBuffer(fd_out, SO_SNDBUF,
#ifdef SO_SNDBUFFORCE
                     SO_SNDBUFFORCE,
#else
                     SO_SNDBUF,
#endif
                     cfg_.sndbuf_bytes);

        const int tos = static_cast<int>(cfg_.dscp) << 2;
        if (::setsockopt(fd_out, IPPROTO_IP, IP_TOS, &tos, sizeof(tos)) < 0) {
            err = std::string("setsockopt(IP_TOS) failed: ") + std::strerror(errno);
            return false;
        }
#ifdef IP_MTU_DISCOVER
        const int pmtu_dont = IP_PMTUDISC_DONT;
        (void)::setsockopt(fd_out, IPPROTO_IP, IP_MTU_DISCOVER, &pmtu_dont, sizeof(pmtu_dont));
#endif
        if (cfg_.bind_device && !cfg_.iface.empty()) {
            struct in_addr tmp {};
            if (inet_pton(AF_INET, cfg_.iface.c_str(), &tmp) != 1) {
                if (::setsockopt(fd_out, SOL_SOCKET, SO_BINDTODEVICE, cfg_.iface.c_str(),
                                 static_cast<socklen_t>(cfg_.iface.size() + 1U)) < 0) {
                    err = std::string("setsockopt(SO_BINDTODEVICE) failed: ") +
                          std::strerror(errno);
                    return false;
                }
            }
        }

        const bool is_mcast = ((ntohl(dst_addr.sin_addr.s_addr) & 0xF0000000U) == 0xE0000000U);
        if (is_mcast) {
            const int ttl = static_cast<int>(cfg_.ttl);
            (void)::setsockopt(fd_out, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, sizeof(ttl));
            const int loop = cfg_.mcast_loop ? 1 : 0;
            (void)::setsockopt(fd_out, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, sizeof(loop));
            if (!cfg_.iface.empty()) {
                struct in_addr if_addr {};
                if (inet_pton(AF_INET, cfg_.iface.c_str(), &if_addr) == 1) {
                    (void)::setsockopt(fd_out, IPPROTO_IP, IP_MULTICAST_IF,
                                       &if_addr, sizeof(if_addr));
                } else {
                    const unsigned int ifidx = if_nametoindex(cfg_.iface.c_str());
                    if (ifidx == 0U) {
                        err = "Unknown multicast interface: " + cfg_.iface;
                        return false;
                    }
                    struct ip_mreqn mreq {};
                    mreq.imr_ifindex = static_cast<int>(ifidx);
                    (void)::setsockopt(fd_out, IPPROTO_IP, IP_MULTICAST_IF, &mreq, sizeof(mreq));
                }
            }
        }
        return true;
    }

    static bool SendUdp(int fd,
                        const struct sockaddr_in& dst,
                        const uint8_t* data,
                        size_t len) noexcept {
        if (fd < 0) {
            return false;
        }
        while (true) {
            const ssize_t sent = ::sendto(
                fd, data, len, 0,
                reinterpret_cast<const struct sockaddr*>(&dst), sizeof(dst));
            if (sent < 0) {
                if (errno == EINTR) continue;
                return false;
            }
            return static_cast<size_t>(sent) == len;
        }
    }

    FecTxConfig cfg_{};
    std::string sys_ip_;
    uint16_t sys_port_ = 5001U;
    std::string rep_ip_;
    uint16_t rep_port_ = 5001U;
    struct sockaddr_in sys_addr_{};
    struct sockaddr_in rep_addr_{};
    int in_fd_ = -1;
    uint16_t local_in_port_ = 0U;
    int sys_fd_ = -1;
    int rep_fd_ = -1;
    int raw_fd_ = -1;
    int cap_fd_ = -1;
    bool raw_active_ = false;
    uint16_t raw_ip_id_ = 0U;
    std::vector<uint8_t> raw_pkt_buf_;
};

struct FecTxSummaryStats {
    uint16_t flow_id = 1U;
    std::string tx_mode = "static_nonsdn";
    std::string codec_mode = "auto";
    std::string active_codec = "RS_256";
    double elapsed_sec = 0.0;
    double active_stream_sec = 0.0;
    uint64_t sys_pkts_sent = 0;
    uint64_t sys_bytes_sent = 0;
    uint64_t rep_pkts_sent = 0;
    uint64_t rep_bytes_sent = 0;
    uint64_t blocks_encoded = 0;
    uint64_t codec_switches = 0;
    uint64_t rs_blocks = 0;
    uint64_t rq_blocks = 0;
    double enc_us_mean = 0.0;
    double enc_us_p95 = 0.0;
    uint64_t mtu_warnings = 0;
    uint64_t send_errors = 0;
    uint16_t cap_layers_last = 0;
};

class FecTxApplication {
public:
    int Run(const FecTxConfig& cfg,
            std::atomic<bool>& stop_flag,
            const std::function<void(uint16_t)>& on_in_bound = nullptr,
            FecTxSummaryStats* out_summary = nullptr) {
        std::string err;
        if (!ValidateFecTxConfig(cfg, err)) {
            std::cerr << "[fec_tx_labeller] Config error: " << err << "\n";
            return 1;
        }
        if (cfg.rt_prio > 0 || cfg.cpu_core >= 0) {
            std::string notice;
            (void)ApplyRealtimeProcessTuning(cfg.rt_prio, cfg.cpu_core, notice);
            if (!notice.empty() && !cfg.quiet) {
                std::cerr << "[fec_tx_labeller] " << notice << "\n";
            }
        }

        FecTxTransport tx;
        if (!tx.Open(cfg, err)) {
            std::cerr << "[fec_tx_labeller] Socket error: " << err << "\n";
            return 2;
        }
        if (on_in_bound) {
            on_in_bound(tx.LocalInPort());
        }

        const std::string csv_path = ResolveFecTxCsvPath(cfg);
        std::ofstream csv_file;
        if (!csv_path.empty()) {
            std::error_code ec;
            const std::filesystem::path p(csv_path);
            if (p.has_parent_path()) {
                std::filesystem::create_directories(p.parent_path(), ec);
            }
            csv_file.open(csv_path, std::ios::out | std::ios::trunc);
            if (csv_file.is_open()) {
                csv_file << "interval_idx,elapsed_sec,sys_pkts,rep_pkts,blocks_encoded,"
                            "active_codec,k_sym_last,r_tx_last,enc_us_mean,enc_us_p95,"
                            "mtu_warnings,cap_layers,send_errors\n";
            }
        }

        OptionBConfig opt_cfg{};
        opt_cfg.mode = cfg.codec_mode;
        opt_cfg.rs_matrix = cfg.rs_matrix;
        OptionBDispatcher dispatcher(opt_cfg);
        Gf256RsCodec rs_codec(16U);
        RaptorQRfc6330Codec rq_codec(16U);
        CausalInterleavedPacer pacer;

        std::vector<SourceAduInput> cur_adus;
        cur_adus.reserve(cfg.max_k);
        uint32_t cur_running_esi = 0U;
        uint16_t cur_sbn = 0U;
        uint64_t cur_block_start_ns = 0ULL;

        std::vector<uint8_t> sys_out_buf;
        sys_out_buf.reserve(4096U);
        std::array<uint8_t, 65536> rx_buf{};

        const uint64_t t_proc_start_ns = FecTxNowMonotonicNs();
        uint64_t first_adu_ns = 0ULL;
        uint64_t last_adu_ns = 0ULL;
        uint64_t last_tx_ns = 0ULL;
        bool any_adu_seen = false;
        const uint64_t block_ns = static_cast<uint64_t>(cfg.block_ms) * 1000000ULL;
        const uint64_t interval_ns = static_cast<uint64_t>(cfg.interval_ms) * 1000000ULL;
        uint64_t next_flush_ns = t_proc_start_ns + interval_ns;
        uint64_t last_flush_ns = t_proc_start_ns;
        uint64_t interval_idx = 0U;

        uint16_t cap_layers_active = cfg.l_max;
        uint64_t cap_lease_expire_ns = 0ULL;
        bool source_gated = false;

        uint64_t sys_pkts_sent = 0U;
        uint64_t sys_bytes_sent = 0U;
        uint64_t rep_pkts_sent = 0U;
        uint64_t rep_bytes_sent = 0U;
        uint64_t interval_sys_pkts = 0U;
        uint64_t interval_rep_pkts = 0U;
        uint64_t blocks_encoded = 0U;
        uint64_t mtu_warnings = 0U;
        uint64_t send_errors = 0U;
        uint16_t k_sym_last = 0U;
        uint16_t r_tx_last = 0U;
        std::vector<double> all_enc_us;
        std::vector<double> interval_enc_us;

        auto resolve_static_r = [&](uint16_t k_sym) -> uint16_t {
            if (cfg.static_repair_pkts >= 0) {
                return static_cast<uint16_t>(cfg.static_repair_pkts);
            }
            const long r = std::lround(std::ceil(
                static_cast<double>(k_sym) * cfg.static_fec_pct / 100.0));
            return static_cast<uint16_t>(std::max<long>(0L, r));
        };

        auto compute_r_tx_and_pool = [&](uint16_t k_sym,
                                         uint64_t now_ns,
                                         uint16_t& out_r_pool_pkts) -> uint16_t {
            const uint16_t m_pack = std::max<uint16_t>(1U, cfg.vbr3_m_pack);
            if (cfg.tx_mode == FecTxMode::STATIC_NONSDN ||
                (cfg.tx_mode == FecTxMode::UDP_LOOPBACK_SHIM && cfg.r_max == 0U)) {
                const uint16_t r_sym = resolve_static_r(k_sym);
                out_r_pool_pkts =
                    static_cast<uint16_t>((static_cast<uint32_t>(r_sym) + m_pack - 1U) / m_pack);
                return r_sym;
            }

            if (cap_lease_expire_ns > 0ULL && now_ns > cap_lease_expire_ns) {
                cap_layers_active = cfg.l_max;
                source_gated = false;
                cap_lease_expire_ns = 0ULL;
            }

            const uint16_t r_max_pkts = (cfg.r_max > 0U) ? cfg.r_max : resolve_static_r(k_sym);
            out_r_pool_pkts = r_max_pkts;

            // Mode 0 (SDN_RAW_CIDR && sdn_mode == 0) ignores :9102 cap and encodes full r_max.
            if (cfg.tx_mode == FecTxMode::SDN_RAW_CIDR && cfg.sdn_mode == 0U) {
                return static_cast<uint16_t>(
                    std::min<uint32_t>(65535U, static_cast<uint32_t>(r_max_pkts) * m_pack));
            }

            const bool cap_active =
                (cfg.tx_mode == FecTxMode::N2PLUS_NONSDN ||
                 (cfg.tx_mode == FecTxMode::SDN_RAW_CIDR && cfg.sdn_mode == 1U)) &&
                cap_lease_expire_ns > 0ULL && now_ns <= cap_lease_expire_ns;

            if (cap_active) {
                if (source_gated) {
                    return 0U;
                }
                const std::vector<uint16_t> c_vec = v3ctrl::BuildCumulativeLayerCaps(
                    r_max_pkts, cfg.l_max, ToV3LayerScheduleKind(cfg.layer_schedule));
                const size_t cap_idx =
                    c_vec.empty() ? 0U
                                  : std::min<size_t>(cap_layers_active, c_vec.size() - 1U);
                const uint16_t capped_pkts = c_vec.empty() ? 0U : c_vec[cap_idx];
                return static_cast<uint16_t>(
                    std::min<uint32_t>(65535U, static_cast<uint32_t>(capped_pkts) * m_pack));
            }

            return static_cast<uint16_t>(
                std::min<uint32_t>(65535U, static_cast<uint32_t>(r_max_pkts) * m_pack));
        };

        auto close_current_block = [&](uint64_t now_ns) {
            if (cur_adus.empty()) {
                return;
            }
            const uint16_t k_sym = static_cast<uint16_t>(cur_running_esi);
            uint16_t r_pool_pkts = 0U;
            const uint16_t r_tx = compute_r_tx_and_pool(k_sym, now_ns, r_pool_pkts);
            k_sym_last = k_sym;
            r_tx_last = r_tx;

            if (r_tx > 0U) {
                EncodedAduiBlock enc{};
                const uint64_t t0 = FecTxNowMonotonicNs();
                const bool ok = AduiBlockCodec::EncodeBlock(
                    cur_sbn, cur_adus, r_tx, cfg.vbr3_sym_bytes, cfg.vbr3_m_pack,
                    dispatcher, rs_codec, rq_codec, enc);
                const double enc_us = static_cast<double>(FecTxNowMonotonicNs() - t0) / 1000.0;
                if (ok) {
                    ++blocks_encoded;
                    all_enc_us.push_back(enc_us);
                    interval_enc_us.push_back(enc_us);

                    const size_t n_rep_pkts = enc.repair_packets.size();
                    const size_t map_total =
                        (r_pool_pkts > 0U) ? static_cast<size_t>(r_pool_pkts) : n_rep_pkts;
                    std::vector<std::pair<uint8_t, std::vector<uint8_t>>> to_pace;
                    to_pace.reserve(n_rep_pkts);

                    for (size_t idx = 0U; idx < n_rep_pkts; ++idx) {
                        const uint8_t layer = LayerScheduleMapper::MapToLayer(
                            idx, map_total, cfg.l_max, cfg.layer_schedule);
                        if (cfg.tx_mode == FecTxMode::UDP_LOOPBACK_SHIM) {
                            std::vector<uint8_t> shimmed(
                                kLoopbackShimBytes + enc.repair_packets[idx].size());
                            PackLoopbackShim(shimmed.data(), true,
                                             static_cast<uint8_t>(layer - 1U));
                            std::memcpy(shimmed.data() + kLoopbackShimBytes,
                                        enc.repair_packets[idx].data(),
                                        enc.repair_packets[idx].size());
                            to_pace.emplace_back(layer, std::move(shimmed));
                        } else {
                            to_pace.emplace_back(layer, std::move(enc.repair_packets[idx]));
                        }
                    }
                    pacer.ScheduleBlock(to_pace, now_ns, block_ns);
                }
            }

            cur_adus.clear();
            cur_running_esi = 0U;
            cur_sbn = static_cast<uint16_t>((cur_sbn + 1U) & 0xFFFFU);
            cur_block_start_ns = 0ULL;
        };

        auto flush_due_repairs = [&](uint64_t now_ns) {
            ScheduledRepairPacket pkt{};
            while (pacer.PopIfDue(now_ns, pkt)) {
                if (tx.SendRepair(pkt.layer_id, pkt.payload.data(), pkt.payload.size())) {
                    last_tx_ns = FecTxNowMonotonicNs();
                    ++rep_pkts_sent;
                    ++interval_rep_pkts;
                    rep_bytes_sent += pkt.payload.size();
                } else {
                    ++send_errors;
                }
            }
        };

        struct pollfd pfd {};
        pfd.fd = tx.InFd();
        pfd.events = POLLIN;

        const uint64_t duration_ns =
            (cfg.duration_sec > 0.0) ? static_cast<uint64_t>(std::llround(cfg.duration_sec * 1e9))
                                     : 0ULL;
        const uint64_t max_wait_ns =
            (cfg.max_wait_sec > 0.0) ? static_cast<uint64_t>(std::llround(cfg.max_wait_sec * 1e9))
                                     : 0ULL;
        const uint64_t idle_exit_ns =
            static_cast<uint64_t>(cfg.idle_exit_ms) * 1000000ULL;

        while (!stop_flag.load(std::memory_order_relaxed)) {
            const uint64_t now_before = FecTxNowMonotonicNs();
            uint64_t next_event_ns = now_before + 5000000ULL;  // max 5 ms poll
            if (!pacer.Empty()) {
                next_event_ns = std::min(next_event_ns, pacer.NextDueNs());
            }
            if (!cur_adus.empty() && cur_block_start_ns > 0ULL) {
                next_event_ns = std::min(next_event_ns, cur_block_start_ns + block_ns);
            }
            const int wait_ms =
                (next_event_ns > now_before)
                    ? static_cast<int>(std::min<uint64_t>(
                          5ULL, std::max<uint64_t>(1ULL, (next_event_ns - now_before) / 1000000ULL)))
                    : 0;
            if (wait_ms > 0) {
                const int prc = ::poll(&pfd, 1, wait_ms);
                if (prc < 0 && errno != EINTR) {
                    break;
                }
            }

            // Poll Northbound :9102 if enabled (Mode 0 ignores :9102 cap)
            NorthboundCapControlHeader cap_hdr{};
            if (tx.PollCapControl(cap_hdr)) {
                if (!(cfg.tx_mode == FecTxMode::SDN_RAW_CIDR && cfg.sdn_mode == 0U)) {
                    const uint64_t now_cap = FecTxNowMonotonicNs();
                    cap_lease_expire_ns =
                        now_cap + static_cast<uint64_t>(cfg.cap_lease_ms) * 1000000ULL;
                    if (cap_hdr.is_source_gated()) {
                        source_gated = true;
                        cap_layers_active = 0U;
                    } else {
                        source_gated = false;
                        const uint16_t max_l =
                            (cfg.layer_schedule == LayerScheduleMode::UNIT && cfg.r_max > cfg.l_max)
                                ? cfg.r_max
                                : static_cast<uint16_t>(cfg.l_max);
                        cap_layers_active = static_cast<uint16_t>(
                            std::min<uint16_t>(cap_hdr.capped_repair_layers, max_l));
                    }
                }
            }

            // Drain incoming ADUs with 0 ms systematic forward
            while (!stop_flag.load(std::memory_order_relaxed)) {
                const ssize_t n = tx.RecvAdu(rx_buf.data(), rx_buf.size());
                if (n <= 0) {
                    break;
                }
                const size_t adu_len = static_cast<size_t>(n);
                const uint64_t now_ns = FecTxNowMonotonicNs();
                if (!any_adu_seen) {
                    any_adu_seen = true;
                    first_adu_ns = now_ns;
                }
                last_adu_ns = now_ns;

                if (cfg.tx_mode != FecTxMode::UDP_LOOPBACK_SHIM &&
                    (adu_len + kSourceFecTrailerBytes > kMaxEthernetUdpPayloadBytes)) {
                    if (mtu_warnings == 0U && !cfg.quiet) {
                        std::cerr << "[fec_tx_labeller] Warning: ADU+4B ("
                                  << (adu_len + kSourceFecTrailerBytes)
                                  << " B) exceeds 1472 B RFC 8085 Ethernet UDP limit.\n";
                    }
                    ++mtu_warnings;
                }

                const uint16_t s_i =
                    (cfg.vbr3_sym_bytes == 0U)
                        ? 1U
                        : AduiBlockCodec::ComputeAduSymbolCount(adu_len, cfg.vbr3_sym_bytes);

                if (!cur_adus.empty() &&
                    (cur_running_esi + s_i > cfg.max_k ||
                     cur_running_esi + s_i > kMaxFecSourceBlockK)) {
                    close_current_block(now_ns);
                }
                if (cur_adus.empty()) {
                    cur_block_start_ns = now_ns;
                }

                // 0 ms Immediate Systematic Forward
                if (!source_gated) {
                    const size_t shim_len =
                        (cfg.tx_mode == FecTxMode::UDP_LOOPBACK_SHIM) ? kLoopbackShimBytes : 0U;
                    sys_out_buf.resize(shim_len + adu_len + kSourceFecTrailerBytes);
                    if (shim_len > 0U) {
                        PackLoopbackShim(sys_out_buf.data(), false, 0U);
                    }
                    std::memcpy(sys_out_buf.data() + shim_len, rx_buf.data(), adu_len);
                    PackSourceFecTrailer(sys_out_buf.data() + shim_len + adu_len,
                                         cur_sbn, static_cast<uint16_t>(cur_running_esi));
                    if (tx.SendSystematic(sys_out_buf.data(), sys_out_buf.size())) {
                        last_tx_ns = FecTxNowMonotonicNs();
                        ++sys_pkts_sent;
                        ++interval_sys_pkts;
                        sys_bytes_sent += sys_out_buf.size();
                    } else {
                        ++send_errors;
                    }
                }

                SourceAduInput adu_in{};
                adu_in.flow_id = static_cast<uint8_t>(cfg.flow_id & 0xFFU);
                adu_in.payload.assign(rx_buf.data(), rx_buf.data() + adu_len);
                cur_adus.push_back(std::move(adu_in));
                cur_running_esi += s_i;

                if (cur_running_esi >= cfg.max_k) {
                    close_current_block(now_ns);
                }
            }

            const uint64_t now_ns = FecTxNowMonotonicNs();
            if (!cur_adus.empty() && cur_block_start_ns > 0ULL &&
                (now_ns - cur_block_start_ns >= block_ns)) {
                close_current_block(now_ns);
            }
            flush_due_repairs(now_ns);

            if (now_ns >= next_flush_ns) {
                if (csv_file.is_open()) {
                    const double elapsed_s = static_cast<double>(now_ns - t_proc_start_ns) / 1e9;
                    double mean_u = 0.0;
                    double p95_u = 0.0;
                    ComputeMeanAndP95(interval_enc_us, mean_u, p95_u);
                    csv_file << interval_idx << ","
                             << std::fixed << std::setprecision(4) << elapsed_s << ","
                             << interval_sys_pkts << ","
                             << interval_rep_pkts << ","
                             << blocks_encoded << ","
                             << ActiveBlockCodecToString(dispatcher.active_codec()) << ","
                             << k_sym_last << ","
                             << r_tx_last << ","
                             << std::fixed << std::setprecision(2) << mean_u << ","
                             << std::fixed << std::setprecision(2) << p95_u << ","
                             << mtu_warnings << ","
                             << cap_layers_active << ","
                             << send_errors << "\n";
                }
                interval_sys_pkts = 0U;
                interval_rep_pkts = 0U;
                interval_enc_us.clear();
                last_flush_ns = now_ns;
                ++interval_idx;
                while (next_flush_ns <= now_ns) {
                    next_flush_ns += interval_ns;
                }
            }

            if (!any_adu_seen && max_wait_ns > 0ULL &&
                (now_ns - t_proc_start_ns >= max_wait_ns)) {
                break;
            }
            if (duration_ns > 0ULL && (now_ns - t_proc_start_ns >= duration_ns)) {
                break;
            }
            if (any_adu_seen && idle_exit_ns > 0ULL &&
                (now_ns - last_adu_ns >= idle_exit_ns) &&
                cur_adus.empty() && pacer.Empty()) {
                break;
            }
            // If idle_exit expired and cur_adus is non-empty, close it so final repair flushes!
            if (any_adu_seen && idle_exit_ns > 0ULL &&
                (now_ns - last_adu_ns >= idle_exit_ns) && !cur_adus.empty()) {
                close_current_block(now_ns);
            }
        }

        // Clean tail flush on exit so final block's FEC protection is not lost
        const uint64_t t_flush_ns = FecTxNowMonotonicNs();
        if (!cur_adus.empty()) {
            close_current_block(t_flush_ns);
        }
        ScheduledRepairPacket tail_pkt{};
        while (pacer.PopImmediate(tail_pkt)) {
            if (tx.SendRepair(tail_pkt.layer_id, tail_pkt.payload.data(), tail_pkt.payload.size())) {
                last_tx_ns = FecTxNowMonotonicNs();
                ++rep_pkts_sent;
                ++interval_rep_pkts;
                rep_bytes_sent += tail_pkt.payload.size();
            } else {
                ++send_errors;
            }
        }

        const uint64_t t_end_ns = FecTxNowMonotonicNs();
        const uint64_t active_ns =
            (any_adu_seen && t_end_ns > first_adu_ns) ? (t_end_ns - first_adu_ns)
                                                      : (t_end_ns - t_proc_start_ns);
        const uint64_t active_stream_ns =
            (any_adu_seen && last_tx_ns > first_adu_ns) ? (last_tx_ns - first_adu_ns) : active_ns;
        if (csv_file.is_open()) {
            if (interval_sys_pkts > 0U || interval_rep_pkts > 0U || interval_idx == 0U) {
                const double elapsed_s = static_cast<double>(t_end_ns - t_proc_start_ns) / 1e9;
                double mean_u = 0.0;
                double p95_u = 0.0;
                ComputeMeanAndP95(interval_enc_us, mean_u, p95_u);
                csv_file << interval_idx << ","
                         << std::fixed << std::setprecision(4) << elapsed_s << ","
                         << interval_sys_pkts << ","
                         << interval_rep_pkts << ","
                         << blocks_encoded << ","
                         << ActiveBlockCodecToString(dispatcher.active_codec()) << ","
                         << k_sym_last << ","
                         << r_tx_last << ","
                         << std::fixed << std::setprecision(2) << mean_u << ","
                         << std::fixed << std::setprecision(2) << p95_u << ","
                         << mtu_warnings << ","
                         << cap_layers_active << ","
                         << send_errors << "\n";
            }
            csv_file.flush();
            csv_file.close();
        }
        (void)last_flush_ns;

        FecTxSummaryStats s{};
        s.flow_id = cfg.flow_id;
        s.tx_mode = FecTxModeToString(cfg.tx_mode);
        s.codec_mode = OptionBCodecModeToString(cfg.codec_mode);
        s.active_codec = ActiveBlockCodecToString(dispatcher.active_codec());
        s.elapsed_sec = static_cast<double>(active_ns) / 1e9;
        s.active_stream_sec = static_cast<double>(active_stream_ns) / 1e9;
        s.sys_pkts_sent = sys_pkts_sent;
        s.sys_bytes_sent = sys_bytes_sent;
        s.rep_pkts_sent = rep_pkts_sent;
        s.rep_bytes_sent = rep_bytes_sent;
        s.blocks_encoded = blocks_encoded;
        s.codec_switches = dispatcher.switch_count();
        s.rs_blocks = dispatcher.rs_blocks();
        s.rq_blocks = dispatcher.rq_blocks();
        ComputeMeanAndP95(all_enc_us, s.enc_us_mean, s.enc_us_p95);
        s.mtu_warnings = mtu_warnings;
        s.send_errors = send_errors;
        s.cap_layers_last = cap_layers_active;

        if (!cfg.summary_json.empty()) {
            WriteSummaryJson(cfg.summary_json, s);
        }
        if (out_summary != nullptr) {
            *out_summary = s;
        }
        tx.Close();

        if (!cfg.quiet) {
            std::cout << "[fec_tx_labeller] flow=" << s.flow_id
                      << " mode=" << s.tx_mode
                      << " codec=" << s.active_codec
                      << " blocks=" << s.blocks_encoded
                      << " sys_pkts=" << s.sys_pkts_sent
                      << " rep_pkts=" << s.rep_pkts_sent
                      << " enc_mean_us=" << std::fixed << std::setprecision(2) << s.enc_us_mean
                      << " enc_p95_us=" << std::fixed << std::setprecision(2) << s.enc_us_p95
                      << " errors=" << s.send_errors << "\n";
        }
        return 0;
    }

private:
    static void ComputeMeanAndP95(const std::vector<double>& vals,
                                  double& out_mean,
                                  double& out_p95) {
        out_mean = 0.0;
        out_p95 = 0.0;
        if (vals.empty()) {
            return;
        }
        double sum = 0.0;
        for (double v : vals) {
            sum += v;
        }
        out_mean = sum / static_cast<double>(vals.size());
        std::vector<double> scratch = vals;
        const size_t idx = static_cast<size_t>(
            std::floor(0.95 * static_cast<double>(scratch.size() - 1U)));
        std::nth_element(scratch.begin(),
                         scratch.begin() + static_cast<std::ptrdiff_t>(idx),
                         scratch.end());
        out_p95 = scratch[idx];
    }

    static void WriteSummaryJson(const std::string& path, const FecTxSummaryStats& s) {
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
            << "  \"tx_mode\": \"" << s.tx_mode << "\",\n"
            << "  \"codec_mode\": \"" << s.codec_mode << "\",\n"
            << "  \"active_codec\": \"" << s.active_codec << "\",\n"
            << std::fixed << std::setprecision(4)
            << "  \"elapsed_sec\": " << s.elapsed_sec << ",\n"
            << "  \"active_stream_sec\": " << s.active_stream_sec << ",\n"
            << "  \"sys_pkts_sent\": " << s.sys_pkts_sent << ",\n"
            << "  \"sys_bytes_sent\": " << s.sys_bytes_sent << ",\n"
            << "  \"rep_pkts_sent\": " << s.rep_pkts_sent << ",\n"
            << "  \"rep_bytes_sent\": " << s.rep_bytes_sent << ",\n"
            << "  \"blocks_encoded\": " << s.blocks_encoded << ",\n"
            << "  \"codec_switches\": " << s.codec_switches << ",\n"
            << "  \"rs_blocks\": " << s.rs_blocks << ",\n"
            << "  \"rq_blocks\": " << s.rq_blocks << ",\n"
            << std::fixed << std::setprecision(2)
            << "  \"enc_us_mean\": " << s.enc_us_mean << ",\n"
            << "  \"enc_us_p95\": " << s.enc_us_p95 << ",\n"
            << "  \"mtu_warnings\": " << s.mtu_warnings << ",\n"
            << "  \"send_errors\": " << s.send_errors << ",\n"
            << "  \"cap_layers_last\": " << s.cap_layers_last << "\n"
            << "}\n";
        ofs.flush();
    }
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_FEC_TX_ENGINE_HPP
