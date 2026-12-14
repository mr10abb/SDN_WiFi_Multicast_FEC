#ifndef SDN_TESTBED_UDP_RX_ENGINE_HPP
#define SDN_TESTBED_UDP_RX_ENGINE_HPP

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
#include <filesystem>
#include <fstream>
#include <functional>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <memory>
#include <random>
#include <string>
#include <vector>

#include "linux_diag_reader.hpp"
#include "mpegts_inspector.hpp"
#include "rtp_probe_wire.hpp"

namespace sdn_testbed {

inline uint64_t RxNowMonotonicNs() noexcept {
    struct timespec ts {};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
           static_cast<uint64_t>(ts.tv_nsec);
}

inline uint64_t RxNowRealtimeNs() noexcept {
    struct timespec ts {};
    clock_gettime(CLOCK_REALTIME, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
           static_cast<uint64_t>(ts.tv_nsec);
}

enum class PayloadDetectMode : uint8_t {
    AUTO = 0,
    RTP_PROBE = 1,
    RTP_MPEGTS = 2,
    RAW_MPEGTS = 3,
};

enum class BindDeviceMode : uint8_t {
    AUTO = 0,
    ON = 1,
    OFF = 2,
};

inline const char* PayloadModeToString(PayloadDetectMode m) noexcept {
    switch (m) {
        case PayloadDetectMode::AUTO: return "auto";
        case PayloadDetectMode::RTP_PROBE: return "rtp_probe";
        case PayloadDetectMode::RTP_MPEGTS: return "rtp_mpegts";
        case PayloadDetectMode::RAW_MPEGTS: return "raw_mpegts";
    }
    return "auto";
}

struct RxAppConfig {
    std::string listen_ip = "0.0.0.0";
    uint16_t listen_port = 5001;
    std::string multicast_group = "";
    std::string iface = "";
    std::string wifi_iface = "";
    BindDeviceMode bind_device = BindDeviceMode::AUTO;
    uint16_t ue_id = 1;
    uint16_t flow_id = 1;

    PayloadDetectMode mode = PayloadDetectMode::AUTO;
    bool verify_body = false;
    uint64_t prng_seed = kDefaultPrngSeed;
    int expected_dscp = -1;
    uint32_t block_window_ms = 200;

    int rcvbuf_bytes = 8 * 1024 * 1024;
    int rt_prio = 0;
    int cpu_core = -1;
    bool disable_wifi_ps = false;

    std::string save_ts = "";
    uint32_t min_shm_free_mb = 32;
    std::string tee_dst = "";

    double duration_sec = 0.0;
    bool start_on_first_pkt = true;
    double max_wait_sec = 60.0;
    uint32_t idle_exit_ms = 0;
    uint64_t max_packets = 0;

    std::string stats_csv = "";
    std::string summary_json = "";
    uint32_t interval_ms = 1000;
    bool quiet = false;
};

inline std::string ResolveRxStatsCsvPath(const RxAppConfig& cfg) {
    if (cfg.stats_csv == "none") {
        return "";
    }
    if (!cfg.stats_csv.empty()) {
        return cfg.stats_csv;
    }
    return "/dev/shm/sdn_fec_testbed/udp_rx_ue" + std::to_string(cfg.ue_id) +
           "_flow" + std::to_string(cfg.flow_id) + ".csv";
}

inline bool ValidateRxConfig(const RxAppConfig& cfg, std::string& err) {
    struct in_addr addr {};
    if (inet_pton(AF_INET, cfg.listen_ip.c_str(), &addr) != 1) {
        err = "Invalid IPv4 --listen-ip: " + cfg.listen_ip;
        return false;
    }
    if (!cfg.multicast_group.empty()) {
        struct in_addr maddr {};
        if (inet_pton(AF_INET, cfg.multicast_group.c_str(), &maddr) != 1) {
            err = "Invalid IPv4 --multicast-group: " + cfg.multicast_group;
            return false;
        }
        if ((ntohl(maddr.s_addr) & 0xF0000000U) != 0xE0000000U) {
            err = "--multicast-group is not in 224.0.0.0/4: " + cfg.multicast_group;
            return false;
        }
    }
    if (cfg.ue_id < 1U) {
        err = "--ue-id must be >= 1";
        return false;
    }
    if (cfg.flow_id < 1U) {
        err = "--flow-id must be >= 1";
        return false;
    }
    if (cfg.expected_dscp < -1 || cfg.expected_dscp > 63) {
        err = "--expected-dscp must be -1 or in [0, 63]";
        return false;
    }
    if (cfg.block_window_ms < 10U) {
        err = "--block-window-ms must be >= 10";
        return false;
    }
    if (cfg.rcvbuf_bytes < 4096) {
        err = "--rcvbuf-bytes must be >= 4096";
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
    if (cfg.min_shm_free_mb < 4U) {
        err = "--min-shm-free-mb must be >= 4";
        return false;
    }
    if (!cfg.tee_dst.empty()) {
        std::string ip;
        uint16_t port = 0;
        if (!ParseIpPortString(cfg.tee_dst, ip, port)) {
            err = "Invalid --tee-dst (expected ip:port): " + cfg.tee_dst;
            return false;
        }
    }
    if (!std::isfinite(cfg.duration_sec) || cfg.duration_sec < 0.0) {
        err = "--duration-sec must be finite and >= 0";
        return false;
    }
    if (!std::isfinite(cfg.max_wait_sec) || cfg.max_wait_sec < 0.0) {
        err = "--max-wait-sec must be finite and >= 0";
        return false;
    }
    if (cfg.interval_ms < 50U) {
        err = "--interval-ms must be >= 50";
        return false;
    }
    return true;
}

struct AncillaryPacketMeta {
    uint64_t rx_kernel_realtime_ns = 0;
    uint64_t rx_mono_ns = 0;
    uint32_t sock_ovfl_drops = 0;
    uint32_t src_ipv4_host = 0;
    uint16_t src_port = 0;
    uint32_t dst_ipv4_host = 0;
    int ifindex = 0;
    uint8_t rx_dscp = 0;
    uint8_t rx_ttl = 0;
    bool has_kernel_ts = false;
    bool has_ovfl = false;
    bool has_dscp = false;
    bool has_ttl = false;
};

class UdpMulticastReceiver {
public:
    UdpMulticastReceiver() = default;
    ~UdpMulticastReceiver() { Close(); }

    UdpMulticastReceiver(const UdpMulticastReceiver&) = delete;
    UdpMulticastReceiver& operator=(const UdpMulticastReceiver&) = delete;

    bool Open(const RxAppConfig& cfg, std::string& err) {
        Close();
        fd_ = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (fd_ < 0) {
            err = std::string("socket(AF_INET, SOCK_DGRAM) failed: ") + std::strerror(errno);
            return false;
        }

        const int flags = ::fcntl(fd_, F_GETFL, 0);
        if (flags < 0 || ::fcntl(fd_, F_SETFL, flags | O_NONBLOCK) < 0) {
            err = std::string("fcntl(O_NONBLOCK) failed: ") + std::strerror(errno);
            Close();
            return false;
        }

        const int one = 1;
        if (::setsockopt(fd_, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one)) < 0) {
            err = std::string("setsockopt(SO_REUSEADDR) failed: ") + std::strerror(errno);
            Close();
            return false;
        }
#ifdef SO_REUSEPORT
        (void)::setsockopt(fd_, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
#endif

        // Try SO_RCVBUFFORCE (CAP_NET_ADMIN), fall back to SO_RCVBUF on EPERM/ENOPROTOOPT.
        const int rcvbuf_req = cfg.rcvbuf_bytes;
#ifdef SO_RCVBUFFORCE
        if (::setsockopt(fd_, SOL_SOCKET, SO_RCVBUFFORCE, &rcvbuf_req, sizeof(rcvbuf_req)) < 0) {
            (void)::setsockopt(fd_, SOL_SOCKET, SO_RCVBUF, &rcvbuf_req, sizeof(rcvbuf_req));
        }
#else
        (void)::setsockopt(fd_, SOL_SOCKET, SO_RCVBUF, &rcvbuf_req, sizeof(rcvbuf_req));
#endif
        socklen_t opt_len = sizeof(granted_rcvbuf_bytes_);
        if (::getsockopt(fd_, SOL_SOCKET, SO_RCVBUF, &granted_rcvbuf_bytes_, &opt_len) < 0) {
            granted_rcvbuf_bytes_ = 0;
        }

        // Optional SO_BINDTODEVICE
        if (!cfg.iface.empty() &&
            (cfg.bind_device == BindDeviceMode::ON ||
             (cfg.bind_device == BindDeviceMode::AUTO && ::geteuid() == 0))) {
            struct in_addr tmp_ip {};
            const bool is_ip_literal = (inet_pton(AF_INET, cfg.iface.c_str(), &tmp_ip) == 1);
            if (is_ip_literal) {
                if (cfg.bind_device == BindDeviceMode::ON) {
                    err = "--bind-device on requires an interface name, not IPv4: " + cfg.iface;
                    Close();
                    return false;
                }
            } else {
                if (::setsockopt(fd_, SOL_SOCKET, SO_BINDTODEVICE,
                                 cfg.iface.c_str(),
                                 static_cast<socklen_t>(cfg.iface.size() + 1U)) == 0) {
                    bind_to_device_active_ = true;
                } else if (cfg.bind_device == BindDeviceMode::ON) {
                    err = std::string("setsockopt(SO_BINDTODEVICE, ") + cfg.iface +
                          ") failed: " + std::strerror(errno);
                    Close();
                    return false;
                } else {
                    std::cerr << "[udp_rx_app] Notice: SO_BINDTODEVICE(" << cfg.iface
                              << ") skipped: " << std::strerror(errno) << "\n";
                }
            }
        }

        // Enable ancillary metadata options
        if (::setsockopt(fd_, SOL_SOCKET, SO_TIMESTAMPNS, &one, sizeof(one)) < 0) {
            err = std::string("setsockopt(SO_TIMESTAMPNS) failed: ") + std::strerror(errno);
            Close();
            return false;
        }
#ifdef SO_RXQ_OVFL
        (void)::setsockopt(fd_, SOL_SOCKET, SO_RXQ_OVFL, &one, sizeof(one));
#endif
        if (::setsockopt(fd_, IPPROTO_IP, IP_RECVTOS, &one, sizeof(one)) < 0) {
            err = std::string("setsockopt(IP_RECVTOS) failed: ") + std::strerror(errno);
            Close();
            return false;
        }
        if (::setsockopt(fd_, IPPROTO_IP, IP_RECVTTL, &one, sizeof(one)) < 0) {
            err = std::string("setsockopt(IP_RECVTTL) failed: ") + std::strerror(errno);
            Close();
            return false;
        }
        if (::setsockopt(fd_, IPPROTO_IP, IP_PKTINFO, &one, sizeof(one)) < 0) {
            err = std::string("setsockopt(IP_PKTINFO) failed: ") + std::strerror(errno);
            Close();
            return false;
        }

        struct sockaddr_in bind_addr {};
        bind_addr.sin_family = AF_INET;
        bind_addr.sin_port = htons(cfg.listen_port);
        (void)inet_pton(AF_INET, cfg.listen_ip.c_str(), &bind_addr.sin_addr);
        if (::bind(fd_, reinterpret_cast<const struct sockaddr*>(&bind_addr),
                   sizeof(bind_addr)) < 0) {
            err = std::string("bind(") + cfg.listen_ip + ":" +
                  std::to_string(cfg.listen_port) + ") failed: " + std::strerror(errno);
            Close();
            return false;
        }

        struct sockaddr_in actual_addr {};
        socklen_t actual_len = sizeof(actual_addr);
        if (::getsockname(fd_, reinterpret_cast<struct sockaddr*>(&actual_addr),
                          &actual_len) == 0) {
            local_port_ = ntohs(actual_addr.sin_port);
        } else {
            local_port_ = cfg.listen_port;
        }

        if (!cfg.multicast_group.empty()) {
            std::memset(&joined_mreq_, 0, sizeof(joined_mreq_));
            (void)inet_pton(AF_INET, cfg.multicast_group.c_str(), &joined_mreq_.imr_multiaddr);
            if (!cfg.iface.empty()) {
                struct in_addr if_addr {};
                if (inet_pton(AF_INET, cfg.iface.c_str(), &if_addr) == 1) {
                    joined_mreq_.imr_address = if_addr;
                    joined_mreq_.imr_ifindex = 0;
                } else {
                    const unsigned int ifidx = if_nametoindex(cfg.iface.c_str());
                    if (ifidx == 0U) {
                        err = "Unknown multicast interface for IP_ADD_MEMBERSHIP: " + cfg.iface;
                        Close();
                        return false;
                    }
                    joined_mreq_.imr_ifindex = static_cast<int>(ifidx);
                }
            }
            if (::setsockopt(fd_, IPPROTO_IP, IP_ADD_MEMBERSHIP,
                             &joined_mreq_, sizeof(joined_mreq_)) < 0) {
                err = std::string("setsockopt(IP_ADD_MEMBERSHIP, ") + cfg.multicast_group +
                      ") failed: " + std::strerror(errno);
                Close();
                return false;
            }
            has_joined_mcast_ = true;
        }
        return true;
    }

    ssize_t RecvOne(uint8_t* buf, size_t buf_cap, AncillaryPacketMeta& meta) noexcept {
        meta = AncillaryPacketMeta{};
        if (fd_ < 0) {
            errno = EBADF;
            return -1;
        }

        struct sockaddr_in src_addr {};
        struct iovec iov {};
        iov.iov_base = buf;
        iov.iov_len = buf_cap;

        alignas(struct cmsghdr) std::array<uint8_t, 512> cmsg_buf{};
        struct msghdr msg {};
        msg.msg_name = &src_addr;
        msg.msg_namelen = sizeof(src_addr);
        msg.msg_iov = &iov;
        msg.msg_iovlen = 1;
        msg.msg_control = cmsg_buf.data();
        msg.msg_controllen = cmsg_buf.size();

        const ssize_t n = ::recvmsg(fd_, &msg, 0);
        meta.rx_mono_ns = RxNowMonotonicNs();
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                return 0;
            }
            return -1;
        }

        meta.src_ipv4_host = ntohl(src_addr.sin_addr.s_addr);
        meta.src_port = ntohs(src_addr.sin_port);

        for (struct cmsghdr* cmsg = CMSG_FIRSTHDR(&msg);
             cmsg != nullptr;
             cmsg = CMSG_NXTHDR(&msg, cmsg)) {
            if (cmsg->cmsg_level == SOL_SOCKET) {
                if (cmsg->cmsg_type == SCM_TIMESTAMPNS &&
                    cmsg->cmsg_len >= CMSG_LEN(sizeof(struct timespec))) {
                    struct timespec ts {};
                    std::memcpy(&ts, CMSG_DATA(cmsg), sizeof(ts));
                    meta.rx_kernel_realtime_ns =
                        static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
                        static_cast<uint64_t>(ts.tv_nsec);
                    meta.has_kernel_ts = true;
                }
#ifdef SO_RXQ_OVFL
                else if (cmsg->cmsg_type == SO_RXQ_OVFL &&
                         cmsg->cmsg_len >= CMSG_LEN(sizeof(uint32_t))) {
                    uint32_t ovfl = 0;
                    std::memcpy(&ovfl, CMSG_DATA(cmsg), sizeof(ovfl));
                    meta.sock_ovfl_drops = ovfl;
                    meta.has_ovfl = true;
                }
#endif
            } else if (cmsg->cmsg_level == IPPROTO_IP) {
                if (cmsg->cmsg_type == IP_TOS &&
                    cmsg->cmsg_len >= CMSG_LEN(sizeof(uint8_t))) {
                    uint8_t tos = 0;
                    std::memcpy(&tos, CMSG_DATA(cmsg), sizeof(tos));
                    meta.rx_dscp = static_cast<uint8_t>((tos >> 2) & 0x3FU);
                    meta.has_dscp = true;
                } else if (cmsg->cmsg_type == IP_TTL &&
                           cmsg->cmsg_len >= CMSG_LEN(sizeof(int))) {
                    int ttl_i = 0;
                    std::memcpy(&ttl_i, CMSG_DATA(cmsg), sizeof(ttl_i));
                    meta.rx_ttl = static_cast<uint8_t>(ttl_i & 0xFF);
                    meta.has_ttl = true;
                } else if (cmsg->cmsg_type == IP_PKTINFO &&
                           cmsg->cmsg_len >= CMSG_LEN(sizeof(struct in_pktinfo))) {
                    struct in_pktinfo info {};
                    std::memcpy(&info, CMSG_DATA(cmsg), sizeof(info));
                    meta.dst_ipv4_host = ntohl(info.ipi_addr.s_addr);
                    meta.ifindex = info.ipi_ifindex;
                }
            }
        }

        if (!meta.has_kernel_ts) {
            meta.rx_kernel_realtime_ns = RxNowRealtimeNs();
        }
        return n;
    }

    void Close() noexcept {
        if (fd_ >= 0) {
            if (has_joined_mcast_) {
                (void)::setsockopt(fd_, IPPROTO_IP, IP_DROP_MEMBERSHIP,
                                   &joined_mreq_, sizeof(joined_mreq_));
                has_joined_mcast_ = false;
            }
            ::close(fd_);
            fd_ = -1;
        }
        bind_to_device_active_ = false;
    }

    int Fd() const noexcept { return fd_; }
    uint16_t LocalPort() const noexcept { return local_port_; }
    int GrantedRcvBufBytes() const noexcept { return granted_rcvbuf_bytes_; }
    bool BindToDeviceActive() const noexcept { return bind_to_device_active_; }
    bool HasJoinedMulticast() const noexcept { return has_joined_mcast_; }

private:
    int fd_ = -1;
    uint16_t local_port_ = 0;
    int granted_rcvbuf_bytes_ = 0;
    bool bind_to_device_active_ = false;
    bool has_joined_mcast_ = false;
    struct ip_mreqn joined_mreq_ {};
};

class VirtualBlockWindowTracker {
public:
    explicit VirtualBlockWindowTracker(uint64_t block_window_ns = 200000000ULL) noexcept
        : block_window_ns_(block_window_ns > 0ULL ? block_window_ns : 200000000ULL) {}

    void OnRetiredPacket(bool ok, uint64_t est_rx_ns) noexcept {
        if (!started_) {
            started_ = true;
            window_start_ns_ = est_rx_ns;
        } else if (est_rx_ns >= window_start_ns_ + block_window_ns_) {
            if (cur_n_ > 0U) {
                CloseWindow();
            }
            const uint64_t steps = (est_rx_ns - window_start_ns_) / block_window_ns_;
            window_start_ns_ += steps * block_window_ns_;
        }
        ++cur_n_;
        if (!ok) {
            ++cur_e_;
        }
    }

    void Finalize() noexcept {
        if (cur_n_ > 0U) {
            CloseWindow();
        }
    }

    uint64_t WindowsClosed() const noexcept { return n_windows_; }

    double ErasureCountVariance() const noexcept {
        return (n_windows_ >= 2U) ? (m2_count_ / static_cast<double>(n_windows_ - 1U)) : 0.0;
    }

    double ErasureFracVariance() const noexcept {
        return (n_windows_ >= 2U) ? (m2_frac_ / static_cast<double>(n_windows_ - 1U)) : 0.0;
    }

private:
    void CloseWindow() noexcept {
        const double e = static_cast<double>(cur_e_);
        const double f = e / static_cast<double>(cur_n_);
        ++n_windows_;
        const double inv_n = 1.0 / static_cast<double>(n_windows_);

        const double dc = e - mean_count_;
        mean_count_ += dc * inv_n;
        m2_count_ += dc * (e - mean_count_);

        const double df = f - mean_frac_;
        mean_frac_ += df * inv_n;
        m2_frac_ += df * (f - mean_frac_);

        cur_n_ = 0U;
        cur_e_ = 0U;
    }

    uint64_t block_window_ns_;
    bool started_ = false;
    uint64_t window_start_ns_ = 0;
    uint64_t cur_n_ = 0;
    uint64_t cur_e_ = 0;
    uint64_t n_windows_ = 0;
    double mean_count_ = 0.0;
    double m2_count_ = 0.0;
    double mean_frac_ = 0.0;
    double m2_frac_ = 0.0;
};

class SlidingSequenceTracker {
public:
    static constexpr uint32_t kWindowSize = 4096U;

    explicit SlidingSequenceTracker(uint64_t block_window_ns = 200000000ULL) noexcept
        : block_tracker_(block_window_ns) {}

    uint32_t ExtendSeq16ToSeq32(uint16_t seq16) noexcept {
        if (!seq16_init_) {
            seq16_init_ = true;
            max_seq_lo16_ = seq16;
            roc_ = 0U;
            return static_cast<uint32_t>(seq16);
        }
        uint32_t effective_roc = roc_;
        if (seq16 < max_seq_lo16_) {
            if (static_cast<uint32_t>(max_seq_lo16_ - seq16) > 32768U) {
                ++roc_;
                effective_roc = roc_;
                max_seq_lo16_ = seq16;
            }
        } else if (seq16 > max_seq_lo16_) {
            if (static_cast<uint32_t>(seq16 - max_seq_lo16_) > 32768U) {
                if (effective_roc > 0U) {
                    --effective_roc;
                }
            } else {
                max_seq_lo16_ = seq16;
            }
        }
        return (effective_roc << 16) | static_cast<uint32_t>(seq16);
    }

    void OnPacket16(uint16_t seq16, uint64_t rx_ns) noexcept {
        OnPacket32(ExtendSeq16ToSeq32(seq16), rx_ns);
    }

    void OnPacket32(uint32_t seq32, uint64_t rx_ns) noexcept {
        if (finalized_) {
            return;
        }
        if (!initialized_) {
            initialized_ = true;
            first_seq_ = seq32;
            max_seq_ = seq32;
            retired_next_ = seq32;
            window_[seq32 % kWindowSize] = Slot{true, rx_ns};
            unique_rx_pkts_ = 1U;
            return;
        }

        if (seq32 + kWindowSize <= max_seq_) {
            ++late_untracked_pkts_;
            return;
        }

        if (seq32 <= max_seq_) {
            Slot& slot = window_[seq32 % kWindowSize];
            if (slot.present) {
                ++duplicate_pkts_;
            } else {
                slot.present = true;
                slot.est_rx_ns = rx_ns;
                ++unique_rx_pkts_;
                ++out_of_order_pkts_;
                const uint32_t dist = max_seq_ - seq32;
                if (dist > max_reorder_dist_) {
                    max_reorder_dist_ = dist;
                }
            }
            return;
        }

        // seq32 > max_seq_
        while (retired_next_ + kWindowSize <= seq32) {
            RetireSequenceSlot(retired_next_++);
        }
        for (uint32_t s = max_seq_ + 1U; s < seq32; ++s) {
            window_[s % kWindowSize] = Slot{false, rx_ns};
        }
        window_[seq32 % kWindowSize] = Slot{true, rx_ns};
        max_seq_ = seq32;
        ++unique_rx_pkts_;
    }

    void Finalize() noexcept {
        if (finalized_) {
            return;
        }
        finalized_ = true;
        if (initialized_) {
            while (retired_next_ <= max_seq_) {
                RetireSequenceSlot(retired_next_);
                if (retired_next_ == std::numeric_limits<uint32_t>::max()) {
                    break;
                }
                ++retired_next_;
            }
        }
        if (cur_loss_run_ > 0U) {
            ++total_loss_runs_;
            sum_loss_run_lengths_ += cur_loss_run_;
            cur_loss_run_ = 0U;
        }
        block_tracker_.Finalize();
    }

    uint64_t UniqueRxPkts() const noexcept { return unique_rx_pkts_; }
    uint64_t ExpectedPkts() const noexcept {
        if (!initialized_) {
            return 0U;
        }
        return finalized_ ? (unique_rx_pkts_ + lost_pkts_)
                          : (static_cast<uint64_t>(max_seq_ - first_seq_) + 1ULL);
    }
    uint64_t LostPkts() const noexcept {
        if (finalized_) {
            return lost_pkts_;
        }
        const uint64_t exp = ExpectedPkts();
        return (exp > unique_rx_pkts_) ? (exp - unique_rx_pkts_) : 0U;
    }
    uint64_t DuplicatePkts() const noexcept { return duplicate_pkts_; }
    uint64_t OutOfOrderPkts() const noexcept { return out_of_order_pkts_; }
    uint32_t MaxReorderDist() const noexcept { return max_reorder_dist_; }
    uint64_t LateUntrackedPkts() const noexcept { return late_untracked_pkts_; }

    double PacketDeliveryRatio() const noexcept {
        const uint64_t exp = ExpectedPkts();
        return (exp > 0U) ? (static_cast<double>(unique_rx_pkts_) / static_cast<double>(exp)) : 0.0;
    }
    double PreFecLossRate() const noexcept {
        const uint64_t exp = ExpectedPkts();
        return (exp > 0U) ? (static_cast<double>(LostPkts()) / static_cast<double>(exp)) : 0.0;
    }

    uint64_t BMax() const noexcept { return max_burst_loss_; }
    uint64_t TotalLossRuns() const noexcept { return total_loss_runs_; }
    double BMean() const noexcept {
        return (total_loss_runs_ > 0U)
                   ? (static_cast<double>(sum_loss_run_lengths_) / static_cast<double>(total_loss_runs_))
                   : 0.0;
    }

    double POkToLoss() const noexcept {
        const uint64_t denom = n_ok_to_ok_ + n_ok_to_loss_;
        return (denom > 0U) ? (static_cast<double>(n_ok_to_loss_) / static_cast<double>(denom)) : 0.0;
    }
    double PLossToLoss() const noexcept {
        const uint64_t denom = n_loss_to_ok_ + n_loss_to_loss_;
        return (denom > 0U) ? (static_cast<double>(n_loss_to_loss_) / static_cast<double>(denom)) : 0.0;
    }

    const VirtualBlockWindowTracker& BlockTracker() const noexcept { return block_tracker_; }

private:
    struct Slot {
        bool present = false;
        uint64_t est_rx_ns = 0;
    };

    void RetireSequenceSlot(uint32_t s) noexcept {
        Slot& slot = window_[s % kWindowSize];
        const bool ok = slot.present;
        const uint64_t est_ns = slot.est_rx_ns;
        slot.present = false;

        if (has_prev_retired_) {
            if (prev_retired_ok_) {
                if (ok) ++n_ok_to_ok_;
                else ++n_ok_to_loss_;
            } else {
                if (ok) ++n_loss_to_ok_;
                else ++n_loss_to_loss_;
            }
        }
        has_prev_retired_ = true;
        prev_retired_ok_ = ok;

        if (!ok) {
            ++lost_pkts_;
            ++cur_loss_run_;
            if (cur_loss_run_ > max_burst_loss_) {
                max_burst_loss_ = cur_loss_run_;
            }
        } else if (cur_loss_run_ > 0U) {
            ++total_loss_runs_;
            sum_loss_run_lengths_ += cur_loss_run_;
            cur_loss_run_ = 0U;
        }

        block_tracker_.OnRetiredPacket(ok, est_ns);
    }

    std::array<Slot, kWindowSize> window_{};
    VirtualBlockWindowTracker block_tracker_;

    bool seq16_init_ = false;
    uint16_t max_seq_lo16_ = 0;
    uint32_t roc_ = 0;

    bool initialized_ = false;
    bool finalized_ = false;
    uint32_t first_seq_ = 0;
    uint32_t max_seq_ = 0;
    uint32_t retired_next_ = 0;

    uint64_t unique_rx_pkts_ = 0;
    uint64_t lost_pkts_ = 0;
    uint64_t duplicate_pkts_ = 0;
    uint64_t out_of_order_pkts_ = 0;
    uint32_t max_reorder_dist_ = 0;
    uint64_t late_untracked_pkts_ = 0;

    bool has_prev_retired_ = false;
    bool prev_retired_ok_ = true;
    uint64_t n_ok_to_ok_ = 0;
    uint64_t n_ok_to_loss_ = 0;
    uint64_t n_loss_to_ok_ = 0;
    uint64_t n_loss_to_loss_ = 0;

    uint64_t cur_loss_run_ = 0;
    uint64_t max_burst_loss_ = 0;
    uint64_t total_loss_runs_ = 0;
    uint64_t sum_loss_run_lengths_ = 0;
};

class FrameCompletionTracker {
public:
    static constexpr size_t kWindowSize = 4096U;

    void OnFragment(uint32_t frame_id,
                    uint8_t frag_idx,
                    uint8_t frag_count,
                    bool is_keyframe,
                    bool corrupt) noexcept {
        if (finalized_ || frag_count == 0U) {
            return;
        }
        const uint32_t fid = frame_id & 0x00FFFFFFU;
        if (!initialized_) {
            initialized_ = true;
            max_frame_id_ = fid;
            retired_next_ = fid;
        } else {
            const int32_t diff_max = FrameDiff24(fid, max_frame_id_);
            if (diff_max + static_cast<int32_t>(kWindowSize) <= 0) {
                return;  // Too old (> kWindowSize behind max_frame_id_)
            }
            if (diff_max > 0) {
                if (diff_max >= static_cast<int32_t>(kWindowSize)) {
                    // Retire all buffered frames up to max_frame_id_ before jumping.
                    while (true) {
                        RetireSlot(retired_next_);
                        if (retired_next_ == max_frame_id_) {
                            break;
                        }
                        retired_next_ = (retired_next_ + 1U) & 0x00FFFFFFU;
                    }
                    retired_next_ = fid;
                } else {
                    while (FrameDiff24(fid, retired_next_) >= static_cast<int32_t>(kWindowSize)) {
                        RetireSlot(retired_next_);
                        retired_next_ = (retired_next_ + 1U) & 0x00FFFFFFU;
                    }
                    uint32_t s = (max_frame_id_ + 1U) & 0x00FFFFFFU;
                    while (s != fid) {
                        slots_[s & (kWindowSize - 1U)] = FrameSlot{};
                        s = (s + 1U) & 0x00FFFFFFU;
                    }
                }
                max_frame_id_ = fid;
            }
        }

        FrameSlot& slot = slots_[fid & (kWindowSize - 1U)];
        if (!slot.seen_any) {
            slot.seen_any = true;
            slot.frame_id = fid;
            slot.frag_count = frag_count;
            slot.is_keyframe = is_keyframe;
            slot.any_corrupt = false;
            slot.rx_unique_frags = 0U;
            slot.frag_bitmap.fill(0ULL);
            UpdateKeyframeStride(fid, is_keyframe);
        }
        if (corrupt) {
            slot.any_corrupt = true;
        }
        if (frag_idx < slot.frag_count) {
            const size_t word = static_cast<size_t>(frag_idx) / 64U;
            const uint64_t mask = 1ULL << (static_cast<unsigned>(frag_idx) % 64U);
            if ((slot.frag_bitmap[word] & mask) == 0ULL) {
                slot.frag_bitmap[word] |= mask;
                ++slot.rx_unique_frags;
            }
        }
    }

    void Finalize() noexcept {
        if (finalized_) {
            return;
        }
        finalized_ = true;
        if (initialized_) {
            while (true) {
                RetireSlot(retired_next_);
                if (retired_next_ == max_frame_id_) {
                    break;
                }
                retired_next_ = (retired_next_ + 1U) & 0x00FFFFFFU;
            }
        }
    }

    uint64_t FramesObserved() const noexcept { return frames_observed_; }
    uint64_t FramesComplete() const noexcept { return frames_complete_; }
    uint64_t FramesIncomplete() const noexcept { return frames_incomplete_; }
    double FrameDeliveryRatio() const noexcept {
        return (frames_observed_ > 0U)
                   ? (static_cast<double>(frames_complete_) / static_cast<double>(frames_observed_))
                   : 0.0;
    }
    uint64_t KeyframesObserved() const noexcept { return keyframes_observed_; }
    uint64_t KeyframesComplete() const noexcept { return keyframes_complete_; }
    uint64_t KeyframesCorrupted() const noexcept { return keyframes_corrupted_; }
    double KeyframeDeliveryRatio() const noexcept {
        return (keyframes_observed_ > 0U)
                   ? (static_cast<double>(keyframes_complete_) /
                      static_cast<double>(keyframes_observed_))
                   : 0.0;
    }

private:
    struct FrameSlot {
        bool seen_any = false;
        uint32_t frame_id = 0;
        uint8_t frag_count = 1;
        bool is_keyframe = false;
        bool any_corrupt = false;
        uint16_t rx_unique_frags = 0;
        std::array<uint64_t, 4> frag_bitmap{};
    };

    static constexpr int32_t FrameDiff24(uint32_t a, uint32_t b) noexcept {
        const uint32_t d = (a - b) & 0x00FFFFFFU;
        return (d & 0x00800000U) ? static_cast<int32_t>(d | 0xFF000000U)
                                 : static_cast<int32_t>(d);
    }

    static int32_t GcdPositive(int32_t a, int32_t b) noexcept {
        while (b != 0) {
            const int32_t t = a % b;
            a = b;
            b = t;
        }
        return a;
    }

    void UpdateKeyframeStride(uint32_t fid, bool is_keyframe) noexcept {
        ++rx_frames_seen_;
        if (is_keyframe) {
            ++rx_keyframes_seen_;
            if (has_last_kf_id_) {
                const int32_t d = FrameDiff24(fid, last_kf_id_);
                if (d == 1) {
                    if (rx_frames_seen_ == rx_keyframes_seen_) {
                        detected_kf_stride_ = 1;
                    } else if (detected_kf_stride_ > 1) {
                        detected_kf_stride_ = -1;
                    }
                } else if (d > 1) {
                    if (detected_kf_stride_ == 0) {
                        detected_kf_stride_ = d;
                    } else if (detected_kf_stride_ > 0) {
                        const int32_t g = GcdPositive(detected_kf_stride_, d);
                        detected_kf_stride_ = (g > 1) ? g : -1;
                    }
                }
            }
            last_kf_id_ = fid;
            has_last_kf_id_ = true;
        } else if (detected_kf_stride_ == 1) {
            detected_kf_stride_ = -1;
        }
    }

    void RetireSlot(uint32_t fid) noexcept {
        FrameSlot& slot = slots_[fid & (kWindowSize - 1U)];
        if (!slot.seen_any) {
            ++frames_observed_;
            ++frames_incomplete_;
            const bool all_kf = (rx_frames_seen_ > 0U && rx_keyframes_seen_ == rx_frames_seen_);
            const bool stride_kf = (detected_kf_stride_ > 0 && has_last_kf_id_ &&
                                    ((FrameDiff24(fid, last_kf_id_) % detected_kf_stride_) == 0));
            if (all_kf || stride_kf) {
                ++keyframes_observed_;
                ++keyframes_corrupted_;
            }
            return;
        }

        ++frames_observed_;
        const bool complete =
            (slot.rx_unique_frags == static_cast<uint16_t>(slot.frag_count)) && !slot.any_corrupt;
        if (complete) {
            ++frames_complete_;
        } else {
            ++frames_incomplete_;
        }
        if (slot.is_keyframe) {
            ++keyframes_observed_;
            if (complete) {
                ++keyframes_complete_;
            } else {
                ++keyframes_corrupted_;
            }
        }
        slot = FrameSlot{};
    }

    std::array<FrameSlot, kWindowSize> slots_{};
    bool initialized_ = false;
    bool finalized_ = false;
    uint32_t max_frame_id_ = 0;
    uint32_t retired_next_ = 0;
    uint64_t rx_frames_seen_ = 0;
    uint64_t rx_keyframes_seen_ = 0;
    bool has_last_kf_id_ = false;
    uint32_t last_kf_id_ = 0;
    int32_t detected_kf_stride_ = 0;
    uint64_t frames_observed_ = 0;
    uint64_t frames_complete_ = 0;
    uint64_t frames_incomplete_ = 0;
    uint64_t keyframes_observed_ = 0;
    uint64_t keyframes_complete_ = 0;
    uint64_t keyframes_corrupted_ = 0;
};

struct LatencyQuantiles {
    double min_us = 0.0;
    double p50_us = 0.0;
    double p95_us = 0.0;
    double p99_us = 0.0;
    double max_us = 0.0;
    double mean_us = 0.0;
};

class LatencyAndJitterEstimator {
public:
    static constexpr size_t kMaxReservoirSamples = 200000U;

    LatencyAndJitterEstimator()
        : rng_(0x9E3779B97F4A7C15ULL) {
        global_samples_us_.reserve(4096U);
        interval_samples_us_.reserve(4096U);
    }

    void RecordRtpTiming(uint64_t rx_ns,
                         uint32_t rtp_ts_90khz,
                         bool has_sd_ext,
                         uint64_t tx_timestamp_ns) {
        // 1. RFC 3550 Sec 6.4.1 inter-arrival jitter
        __extension__ using uint128_t = unsigned __int128;
        const uint32_t r_90khz = static_cast<uint32_t>(
            (static_cast<uint128_t>(rx_ns) * 90000ULL) / 1000000000ULL);
        if (!has_prev_jitter_) {
            has_prev_jitter_ = true;
            prev_r_90khz_ = r_90khz;
            prev_s_90khz_ = rtp_ts_90khz;
        } else {
            const int32_t dr = static_cast<int32_t>(r_90khz - prev_r_90khz_);
            const int32_t ds = static_cast<int32_t>(rtp_ts_90khz - prev_s_90khz_);
            const double d = static_cast<double>(static_cast<int64_t>(dr) - static_cast<int64_t>(ds));
            jitter_90khz_ += (std::abs(d) - jitter_90khz_) / 16.0;
            prev_r_90khz_ = r_90khz;
            prev_s_90khz_ = rtp_ts_90khz;
        }

        // 2. Synchronized One-Way Delay (SD extension only)
        if (!has_sd_ext) {
            return;
        }
        const int64_t raw_owd_ns =
            static_cast<int64_t>(rx_ns) - static_cast<int64_t>(tx_timestamp_ns);
        const double owd_us = static_cast<double>(raw_owd_ns) / 1000.0;

        ++owd_count_;
        owd_sum_us_ += owd_us;
        if (owd_count_ == 1U || owd_us < owd_min_us_) {
            owd_min_us_ = owd_us;
        }
        if (owd_count_ == 1U || owd_us > owd_max_us_) {
            owd_max_us_ = owd_us;
        }

        if (global_samples_us_.size() < kMaxReservoirSamples) {
            global_samples_us_.push_back(owd_us);
        } else {
            std::uniform_int_distribution<uint64_t> dist(0ULL, owd_count_ - 1ULL);
            const uint64_t slot = dist(rng_);
            if (slot < kMaxReservoirSamples) {
                global_samples_us_[slot] = owd_us;
            }
        }
        if (interval_samples_us_.size() < kMaxReservoirSamples) {
            interval_samples_us_.push_back(owd_us);
        }
    }

    double JitterUs() const noexcept {
        return jitter_90khz_ * (1000000.0 / 90000.0);
    }

    LatencyQuantiles FlushIntervalQuantiles() {
        LatencyQuantiles q = ComputeQuantiles(interval_samples_us_);
        interval_samples_us_.clear();
        return q;
    }

    LatencyQuantiles ComputeGlobalQuantiles() {
        LatencyQuantiles q = ComputeQuantiles(global_samples_us_);
        if (owd_count_ > 0U) {
            q.min_us = owd_min_us_;
            q.max_us = owd_max_us_;
            q.mean_us = owd_sum_us_ / static_cast<double>(owd_count_);
        }
        return q;
    }

    uint64_t OwdSampleCount() const noexcept { return owd_count_; }

private:
    static LatencyQuantiles ComputeQuantiles(const std::vector<double>& samples) {
        LatencyQuantiles q{};
        if (samples.empty()) {
            return q;
        }
        std::vector<double> scratch = samples;
        const size_t n = scratch.size();
        auto at_pct = [&](double pct) -> double {
            const size_t idx = static_cast<size_t>(
                std::min<double>(static_cast<double>(n - 1U),
                                 std::floor(pct * static_cast<double>(n - 1U))));
            std::nth_element(scratch.begin(), scratch.begin() + static_cast<std::ptrdiff_t>(idx),
                             scratch.end());
            return scratch[idx];
        };
        const auto [min_it, max_it] = std::minmax_element(scratch.begin(), scratch.end());
        q.min_us = *min_it;
        q.max_us = *max_it;
        q.p50_us = at_pct(0.50);
        q.p95_us = at_pct(0.95);
        q.p99_us = at_pct(0.99);
        double sum = 0.0;
        for (double v : scratch) {
            sum += v;
        }
        q.mean_us = sum / static_cast<double>(n);
        return q;
    }

    bool has_prev_jitter_ = false;
    uint32_t prev_r_90khz_ = 0;
    uint32_t prev_s_90khz_ = 0;
    double jitter_90khz_ = 0.0;

    uint64_t owd_count_ = 0;
    double owd_sum_us_ = 0.0;
    double owd_min_us_ = 0.0;
    double owd_max_us_ = 0.0;
    std::vector<double> global_samples_us_;
    std::vector<double> interval_samples_us_;
    std::mt19937_64 rng_;
};

struct RxSummaryStats {
    uint16_t ue_id = 1;
    uint16_t flow_id = 1;
    std::string mode_detected = "auto";
    std::string listen_ip = "0.0.0.0";
    uint16_t listen_port = 5001;
    std::string multicast_group = "";
    std::string iface = "";
    bool bind_to_device_active = false;
    int rcvbuf_granted_bytes = 0;
    double elapsed_sec = 0.0;
    double active_stream_sec = 0.0;

    uint64_t total_rx_datagrams = 0;
    uint64_t unique_rx_pkts = 0;
    uint64_t expected_pkts = 0;
    uint64_t lost_pkts = 0;
    double pkt_delivery_ratio = 0.0;
    double pre_fec_loss_rate = 0.0;
    uint64_t duplicate_pkts = 0;
    uint64_t out_of_order_pkts = 0;
    uint32_t max_reorder_dist = 0;
    uint64_t crc_errors = 0;
    uint64_t body_verify_errors = 0;
    uint64_t unknown_format_pkts = 0;
    uint64_t sock_ovfl_drops = 0;
    double goodput_mbps = 0.0;

    uint64_t frames_observed = 0;
    uint64_t frames_complete = 0;
    double frame_delivery_ratio = 0.0;
    uint64_t keyframes_observed = 0;
    uint64_t keyframes_complete = 0;
    uint64_t keyframes_corrupted = 0;
    double keyframe_delivery_ratio = 0.0;

    uint64_t b_max = 0;
    double b_mean = 0.0;
    double p_ok_to_loss = 0.0;
    double p_loss_to_loss = 0.0;
    uint64_t virtual_blk_windows = 0;
    double virtual_blk_erasure_count_var = 0.0;

    uint8_t last_rx_dscp = 0;
    uint64_t dscp_bleach_count = 0;
    uint8_t last_rx_ttl = 0;

    LatencyQuantiles owd{};
    double min_adj_us_p50 = 0.0;
    double min_adj_us_p95 = 0.0;
    double min_adj_us_p99 = 0.0;
    double jitter_us = 0.0;

    MpegTsStats ts{};
    HostDiagSnapshot diag{};
};

class RxMetricsRecorder {
public:
    bool Init(const RxAppConfig& cfg,
              const std::string& csv_path,
              uint64_t t_proc_start_ns,
              std::string& err) {
        cfg_ = cfg;
        csv_path_ = csv_path;
        start_ns_ = t_proc_start_ns;
        last_flush_ns_ = t_proc_start_ns;
        interval_idx_ = 0;
        interval_rx_pkts_ = 0;
        interval_rx_bytes_ = 0;
        total_rx_datagrams_ = 0;
        total_rx_bytes_ = 0;
        crc_errors_ = 0;
        body_verify_errors_ = 0;
        unknown_format_pkts_ = 0;
        dscp_bleach_count_ = 0;
        last_rx_dscp_ = 0;
        last_rx_ttl_ = 0;
        first_ovfl_seen_ = false;
        base_ovfl_ = 0;
        last_ovfl_ = 0;

        if (csv_path_.empty()) {
            return true;
        }
        std::error_code ec;
        const std::filesystem::path p(csv_path_);
        if (p.has_parent_path()) {
            std::filesystem::create_directories(p.parent_path(), ec);
            if (ec) {
                err = "Failed to create directory for stats CSV '" + csv_path_ +
                      "': " + ec.message();
                return false;
            }
        }
        csv_file_.open(csv_path_, std::ios::out | std::ios::trunc);
        if (!csv_file_.is_open()) {
            err = "Failed to open stats CSV: " + csv_path_;
            return false;
        }
        csv_file_ << "interval_idx,elapsed_sec,rx_pkts,rx_udp_bytes,goodput_mbps,"
                     "expected_pkts_cum,lost_pkts_cum,pdr_cum,dup_pkts_cum,ooo_pkts_cum,"
                     "crc_errors_cum,sock_ovfl_drops,rx_dscp,dscp_bleach_cum,"
                     "one_way_p50_us,one_way_p95_us,jitter_us,b_max,b_mean,"
                     "ts_cc_errors_cum,h264_idr_corrupted_cum,ntp_synced,ntp_offset_us,"
                     "rssi_dbm,noise_dbm,nic_rx_dropped,app_cpu_pct,soc_temp_c\n";
        if (!csv_file_.good()) {
            err = "Failed to write CSV header: " + csv_path_;
            return false;
        }
        return true;
    }

    void SetMeasurementStartNs(uint64_t t_measure_start_ns) noexcept {
        start_ns_ = t_measure_start_ns;
    }

    void RecordDatagram(size_t udp_bytes,
                        const AncillaryPacketMeta& meta,
                        bool crc_error,
                        bool body_verify_error,
                        bool unknown_format) noexcept {
        ++total_rx_datagrams_;
        total_rx_bytes_ += static_cast<uint64_t>(udp_bytes);
        ++interval_rx_pkts_;
        interval_rx_bytes_ += static_cast<uint64_t>(udp_bytes);

        if (crc_error) {
            ++crc_errors_;
        }
        if (body_verify_error) {
            ++body_verify_errors_;
        }
        if (unknown_format) {
            ++unknown_format_pkts_;
        }
        if (meta.has_dscp) {
            last_rx_dscp_ = meta.rx_dscp;
            if (cfg_.expected_dscp >= 0 &&
                static_cast<int>(meta.rx_dscp) != cfg_.expected_dscp) {
                ++dscp_bleach_count_;
            }
        }
        if (meta.has_ttl) {
            last_rx_ttl_ = meta.rx_ttl;
        }
        if (meta.has_ovfl) {
            if (!first_ovfl_seen_) {
                first_ovfl_seen_ = true;
                base_ovfl_ = meta.sock_ovfl_drops;
            }
            last_ovfl_ = meta.sock_ovfl_drops;
        }
    }

    void FlushIntervalRow(uint64_t now_mono_ns,
                          const SlidingSequenceTracker& seq,
                          LatencyAndJitterEstimator& lat,
                          const MpegTsStats& ts_stats,
                          const HostDiagSnapshot& diag) {
        const LatencyQuantiles q = lat.FlushIntervalQuantiles();
        if (csv_file_.is_open()) {
            const uint64_t dt_ns =
                (now_mono_ns > last_flush_ns_) ? (now_mono_ns - last_flush_ns_) : 1ULL;
            const double dt_sec = static_cast<double>(dt_ns) / 1e9;
            const double elapsed_sec =
                (now_mono_ns > start_ns_)
                    ? (static_cast<double>(now_mono_ns - start_ns_) / 1e9)
                    : 0.0;
            const double goodput_mbps =
                (static_cast<double>(interval_rx_bytes_) * 8.0) / (dt_sec * 1e6);
            const uint64_t ovfl_delta =
                first_ovfl_seen_ && last_ovfl_ >= base_ovfl_ ? (last_ovfl_ - base_ovfl_) : 0ULL;

            csv_file_ << interval_idx_ << ","
                      << std::fixed << std::setprecision(6) << elapsed_sec << ","
                      << interval_rx_pkts_ << ","
                      << interval_rx_bytes_ << ","
                      << std::fixed << std::setprecision(4) << goodput_mbps << ","
                      << seq.ExpectedPkts() << ","
                      << seq.LostPkts() << ","
                      << std::fixed << std::setprecision(6) << seq.PacketDeliveryRatio() << ","
                      << seq.DuplicatePkts() << ","
                      << seq.OutOfOrderPkts() << ","
                      << crc_errors_ << ","
                      << ovfl_delta << ","
                      << static_cast<unsigned int>(last_rx_dscp_) << ","
                      << dscp_bleach_count_ << ","
                      << std::fixed << std::setprecision(2) << q.p50_us << ","
                      << std::fixed << std::setprecision(2) << q.p95_us << ","
                      << std::fixed << std::setprecision(2) << lat.JitterUs() << ","
                      << seq.BMax() << ","
                      << std::fixed << std::setprecision(2) << seq.BMean() << ","
                      << ts_stats.ts_cc_errors << ","
                      << ts_stats.h264_idr_corrupted << ","
                      << (diag.ntp_synced ? 1 : 0) << ","
                      << std::fixed << std::setprecision(2) << diag.ntp_offset_us << ","
                      << std::fixed << std::setprecision(1) << diag.rssi_dbm << ","
                      << std::fixed << std::setprecision(1) << diag.noise_dbm << ","
                      << diag.nic_rx_dropped << ","
                      << std::fixed << std::setprecision(2) << diag.app_cpu_pct << ","
                      << std::fixed << std::setprecision(1) << diag.soc_temp_c << "\n";
        }
        interval_rx_pkts_ = 0;
        interval_rx_bytes_ = 0;
        last_flush_ns_ = now_mono_ns;
        ++interval_idx_;
    }

    RxSummaryStats Finalize(uint64_t now_mono_ns,
                            uint64_t elapsed_ns,
                            uint64_t first_pkt_mono_ns,
                            uint64_t last_pkt_mono_ns,
                            const std::string& mode_detected,
                            uint16_t bound_port,
                            bool bind_to_device_active,
                            int granted_rcvbuf_bytes,
                            const SlidingSequenceTracker& seq,
                            const FrameCompletionTracker& frames,
                            LatencyAndJitterEstimator& lat,
                            const MpegTsStats& ts_stats,
                            const HostDiagSnapshot& diag,
                            const std::string& summary_json_path) {
        if (interval_rx_pkts_ > 0U || interval_idx_ == 0U) {
            FlushIntervalRow(now_mono_ns, seq, lat, ts_stats, diag);
        }
        if (csv_file_.is_open()) {
            csv_file_.flush();
            csv_file_.close();
        }

        uint64_t active_stream_ns = elapsed_ns;
        if (total_rx_datagrams_ >= 2U && last_pkt_mono_ns > first_pkt_mono_ns &&
            first_pkt_mono_ns > 0ULL) {
            const uint64_t span_pkts = std::max<uint64_t>(
                1ULL, (seq.ExpectedPkts() > 1U) ? (seq.ExpectedPkts() - 1U)
                                                : (total_rx_datagrams_ - 1U));
            const double raw_span_ns = static_cast<double>(last_pkt_mono_ns - first_pkt_mono_ns);
            const uint64_t est_active_ns = static_cast<uint64_t>(
                std::llround(raw_span_ns * (static_cast<double>(span_pkts + 1ULL) /
                                            static_cast<double>(span_pkts))));
            active_stream_ns = std::min<uint64_t>(
                elapsed_ns > 0ULL ? elapsed_ns : est_active_ns,
                std::max<uint64_t>(1ULL, est_active_ns));
        }

        RxSummaryStats s{};
        s.ue_id = cfg_.ue_id;
        s.flow_id = cfg_.flow_id;
        s.mode_detected = mode_detected;
        s.listen_ip = cfg_.listen_ip;
        s.listen_port = bound_port;
        s.multicast_group = cfg_.multicast_group;
        s.iface = cfg_.iface;
        s.bind_to_device_active = bind_to_device_active;
        s.rcvbuf_granted_bytes = granted_rcvbuf_bytes;
        s.elapsed_sec = static_cast<double>(elapsed_ns) / 1e9;
        s.active_stream_sec = static_cast<double>(active_stream_ns) / 1e9;

        s.total_rx_datagrams = total_rx_datagrams_;
        s.unique_rx_pkts = seq.UniqueRxPkts();
        s.expected_pkts = seq.ExpectedPkts();
        s.lost_pkts = seq.LostPkts();
        s.pkt_delivery_ratio = seq.PacketDeliveryRatio();
        s.pre_fec_loss_rate = seq.PreFecLossRate();
        s.duplicate_pkts = seq.DuplicatePkts();
        s.out_of_order_pkts = seq.OutOfOrderPkts();
        s.max_reorder_dist = seq.MaxReorderDist();
        s.crc_errors = crc_errors_;
        s.body_verify_errors = body_verify_errors_;
        s.unknown_format_pkts = unknown_format_pkts_;
        s.sock_ovfl_drops =
            first_ovfl_seen_ && last_ovfl_ >= base_ovfl_ ? (last_ovfl_ - base_ovfl_) : 0ULL;
        s.goodput_mbps = (s.active_stream_sec > 0.0)
                             ? (static_cast<double>(total_rx_bytes_) * 8.0) /
                                   (s.active_stream_sec * 1e6)
                             : 0.0;

        s.frames_observed = frames.FramesObserved();
        s.frames_complete = frames.FramesComplete();
        s.frame_delivery_ratio = frames.FrameDeliveryRatio();
        s.keyframes_observed = frames.KeyframesObserved();
        s.keyframes_complete = frames.KeyframesComplete();
        s.keyframes_corrupted = frames.KeyframesCorrupted();
        s.keyframe_delivery_ratio = frames.KeyframeDeliveryRatio();

        s.b_max = seq.BMax();
        s.b_mean = seq.BMean();
        s.p_ok_to_loss = seq.POkToLoss();
        s.p_loss_to_loss = seq.PLossToLoss();
        s.virtual_blk_windows = seq.BlockTracker().WindowsClosed();
        s.virtual_blk_erasure_count_var = seq.BlockTracker().ErasureCountVariance();

        s.last_rx_dscp = last_rx_dscp_;
        s.dscp_bleach_count = dscp_bleach_count_;
        s.last_rx_ttl = last_rx_ttl_;

        s.owd = lat.ComputeGlobalQuantiles();
        if (lat.OwdSampleCount() > 0U) {
            s.min_adj_us_p50 = std::max(0.0, s.owd.p50_us - s.owd.min_us);
            s.min_adj_us_p95 = std::max(0.0, s.owd.p95_us - s.owd.min_us);
            s.min_adj_us_p99 = std::max(0.0, s.owd.p99_us - s.owd.min_us);
        }
        s.jitter_us = lat.JitterUs();
        s.ts = ts_stats;
        s.diag = diag;

        if (!summary_json_path.empty()) {
            WriteSummaryJson(summary_json_path, s);
        }
        return s;
    }

private:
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

    static void WriteSummaryJson(const std::string& path, const RxSummaryStats& s) {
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
            << "  \"ue_id\": " << s.ue_id << ",\n"
            << "  \"flow_id\": " << s.flow_id << ",\n"
            << "  \"mode_detected\": \"" << EscapeJson(s.mode_detected) << "\",\n"
            << "  \"listen_ip\": \"" << EscapeJson(s.listen_ip) << "\",\n"
            << "  \"listen_port\": " << s.listen_port << ",\n"
            << "  \"multicast_group\": \"" << EscapeJson(s.multicast_group) << "\",\n"
            << "  \"iface\": \"" << EscapeJson(s.iface) << "\",\n"
            << "  \"bind_to_device_active\": " << (s.bind_to_device_active ? "true" : "false") << ",\n"
            << "  \"rcvbuf_granted_bytes\": " << s.rcvbuf_granted_bytes << ",\n"
            << std::fixed << std::setprecision(4)
            << "  \"elapsed_sec\": " << s.elapsed_sec << ",\n"
            << "  \"active_stream_sec\": " << s.active_stream_sec << ",\n"
            << "  \"total_rx_datagrams\": " << s.total_rx_datagrams << ",\n"
            << "  \"unique_rx_pkts\": " << s.unique_rx_pkts << ",\n"
            << "  \"expected_pkts\": " << s.expected_pkts << ",\n"
            << "  \"lost_pkts\": " << s.lost_pkts << ",\n"
            << std::fixed << std::setprecision(6)
            << "  \"pkt_delivery_ratio\": " << s.pkt_delivery_ratio << ",\n"
            << "  \"pre_fec_loss_rate\": " << s.pre_fec_loss_rate << ",\n"
            << "  \"duplicate_pkts\": " << s.duplicate_pkts << ",\n"
            << "  \"out_of_order_pkts\": " << s.out_of_order_pkts << ",\n"
            << "  \"max_reorder_dist\": " << s.max_reorder_dist << ",\n"
            << "  \"crc_errors\": " << s.crc_errors << ",\n"
            << "  \"body_verify_errors\": " << s.body_verify_errors << ",\n"
            << "  \"sock_ovfl_drops\": " << s.sock_ovfl_drops << ",\n"
            << std::fixed << std::setprecision(4)
            << "  \"goodput_mbps\": " << s.goodput_mbps << ",\n"
            << "  \"frames_observed\": " << s.frames_observed << ",\n"
            << "  \"frames_complete\": " << s.frames_complete << ",\n"
            << std::fixed << std::setprecision(6)
            << "  \"frame_delivery_ratio\": " << s.frame_delivery_ratio << ",\n"
            << "  \"keyframes_observed\": " << s.keyframes_observed << ",\n"
            << "  \"keyframes_complete\": " << s.keyframes_complete << ",\n"
            << "  \"keyframes_corrupted\": " << s.keyframes_corrupted << ",\n"
            << std::fixed << std::setprecision(6)
            << "  \"keyframe_delivery_ratio\": " << s.keyframe_delivery_ratio << ",\n"
            << "  \"b_max\": " << s.b_max << ",\n"
            << std::fixed << std::setprecision(4)
            << "  \"b_mean\": " << s.b_mean << ",\n"
            << std::fixed << std::setprecision(6)
            << "  \"p_ok_to_loss\": " << s.p_ok_to_loss << ",\n"
            << "  \"p_loss_to_loss\": " << s.p_loss_to_loss << ",\n"
            << "  \"virtual_blk_windows\": " << s.virtual_blk_windows << ",\n"
            << std::fixed << std::setprecision(4)
            << "  \"virtual_blk_erasure_count_var\": " << s.virtual_blk_erasure_count_var << ",\n"
            << "  \"last_rx_dscp\": " << static_cast<unsigned int>(s.last_rx_dscp) << ",\n"
            << "  \"dscp_bleach_count\": " << s.dscp_bleach_count << ",\n"
            << "  \"last_rx_ttl\": " << static_cast<unsigned int>(s.last_rx_ttl) << ",\n"
            << std::fixed << std::setprecision(2)
            << "  \"one_way_us_min\": " << s.owd.min_us << ",\n"
            << "  \"one_way_us_p50\": " << s.owd.p50_us << ",\n"
            << "  \"one_way_us_p95\": " << s.owd.p95_us << ",\n"
            << "  \"one_way_us_p99\": " << s.owd.p99_us << ",\n"
            << "  \"one_way_us_max\": " << s.owd.max_us << ",\n"
            << "  \"min_adj_us_p50\": " << s.min_adj_us_p50 << ",\n"
            << "  \"min_adj_us_p95\": " << s.min_adj_us_p95 << ",\n"
            << "  \"min_adj_us_p99\": " << s.min_adj_us_p99 << ",\n"
            << "  \"jitter_us\": " << s.jitter_us << ",\n"
            << "  \"ts_pkts_total\": " << s.ts.ts_pkts_total << ",\n"
            << "  \"ts_sync_errors\": " << s.ts.ts_sync_errors << ",\n"
            << "  \"ts_tei_errors\": " << s.ts.ts_tei_errors << ",\n"
            << "  \"ts_cc_errors\": " << s.ts.ts_cc_errors << ",\n"
            << "  \"ts_cc_est_lost_pkts\": " << s.ts.ts_cc_est_lost_pkts << ",\n"
            << "  \"ts_dup_pkts\": " << s.ts.ts_dup_pkts << ",\n"
            << "  \"h264_idr_seen\": " << s.ts.h264_idr_seen << ",\n"
            << "  \"h264_idr_corrupted\": " << s.ts.h264_idr_corrupted << ",\n"
            << "  \"h264_non_idr_seen\": " << s.ts.h264_non_idr_seen << ",\n"
            << "  \"h264_non_idr_corrupted\": " << s.ts.h264_non_idr_corrupted << ",\n"
            << "  \"shm_guard_triggered\": " << (s.ts.shm_guard_triggered ? "true" : "false") << ",\n"
            << "  \"ntp_synced\": " << (s.diag.ntp_synced ? "true" : "false") << ",\n"
            << std::fixed << std::setprecision(2)
            << "  \"ntp_offset_us\": " << s.diag.ntp_offset_us << ",\n"
            << "  \"ntp_est_error_us\": " << s.diag.ntp_est_error_us << ",\n"
            << std::fixed << std::setprecision(1)
            << "  \"rssi_dbm\": " << s.diag.rssi_dbm << ",\n"
            << "  \"noise_dbm\": " << s.diag.noise_dbm << ",\n"
            << "  \"bssid\": \"" << EscapeJson(s.diag.bssid) << "\",\n"
            << "  \"freq_mhz\": " << s.diag.freq_mhz << ",\n"
            << std::fixed << std::setprecision(1)
            << "  \"rx_bitrate_mbps\": " << s.diag.rx_bitrate_mbps << ",\n"
            << "  \"nic_rx_dropped\": " << s.diag.nic_rx_dropped << ",\n"
            << std::fixed << std::setprecision(2)
            << "  \"app_cpu_pct\": " << s.diag.app_cpu_pct << ",\n"
            << std::fixed << std::setprecision(1)
            << "  \"soc_temp_c\": " << s.diag.soc_temp_c << ",\n"
            << "  \"cpu_freq_mhz\": " << s.diag.cpu_freq_mhz << ",\n"
            << "  \"shm_free_mb\": " << s.diag.shm_free_mb << "\n"
            << "}\n";
        ofs.flush();
    }

    RxAppConfig cfg_{};
    std::string csv_path_;
    std::ofstream csv_file_;
    uint64_t start_ns_ = 0;
    uint64_t last_flush_ns_ = 0;
    uint64_t interval_idx_ = 0;
    uint64_t interval_rx_pkts_ = 0;
    uint64_t interval_rx_bytes_ = 0;
    uint64_t total_rx_datagrams_ = 0;
    uint64_t total_rx_bytes_ = 0;
    uint64_t crc_errors_ = 0;
    uint64_t body_verify_errors_ = 0;
    uint64_t unknown_format_pkts_ = 0;
    uint64_t dscp_bleach_count_ = 0;
    uint8_t last_rx_dscp_ = 0;
    uint8_t last_rx_ttl_ = 0;
    bool first_ovfl_seen_ = false;
    uint32_t base_ovfl_ = 0;
    uint32_t last_ovfl_ = 0;
};

class UdpRxApplication {
public:
    int Run(const RxAppConfig& cfg,
            std::atomic<bool>& stop_flag,
            const std::function<void(int, uint16_t)>& on_socket_ready = nullptr,
            RxSummaryStats* out_summary = nullptr) {
        std::string err;
        if (!ValidateRxConfig(cfg, err)) {
            std::cerr << "[udp_rx_app] Config error: " << err << "\n";
            return 1;
        }

        const std::string active_wifi_iface =
            !cfg.wifi_iface.empty() ? cfg.wifi_iface : cfg.iface;

        if (cfg.disable_wifi_ps && !active_wifi_iface.empty()) {
            std::string notice;
            (void)ConfigureWifiPowerSaveOff(active_wifi_iface, notice);
            if (!notice.empty() && !cfg.quiet) {
                std::cerr << "[udp_rx_app] " << notice << "\n";
            }
        }
        if (cfg.rt_prio > 0 || cfg.cpu_core >= 0) {
            std::string notice;
            (void)ApplyRealtimeProcessTuning(cfg.rt_prio, cfg.cpu_core, notice);
            if (!notice.empty() && !cfg.quiet) {
                std::cerr << "[udp_rx_app] " << notice << "\n";
            }
        }

        UdpMulticastReceiver rx;
        if (!rx.Open(cfg, err)) {
            std::cerr << "[udp_rx_app] Socket error: " << err << "\n";
            return 2;
        }
        if (on_socket_ready) {
            on_socket_ready(rx.Fd(), rx.LocalPort());
        }

        auto ts_inspector = std::make_unique<MpegTsInspector>();
        if (!ts_inspector->Init(cfg.save_ts, cfg.min_shm_free_mb, cfg.tee_dst, err)) {
            std::cerr << "[udp_rx_app] MPEG-TS inspector error: " << err << "\n";
            rx.Close();
            return 2;
        }

        const uint64_t t_proc_start_ns = RxNowMonotonicNs();
        uint64_t t_measure_start_ns = cfg.start_on_first_pkt ? 0ULL : t_proc_start_ns;
        uint64_t first_pkt_mono_ns = 0;
        uint64_t last_pkt_mono_ns = 0;
        const uint64_t interval_ns = static_cast<uint64_t>(cfg.interval_ms) * 1000000ULL;
        uint64_t next_flush_ns = t_proc_start_ns + interval_ns;

        LinuxDiagReader diag_reader(active_wifi_iface, t_proc_start_ns);
        RxMetricsRecorder metrics;
        const std::string csv_path = ResolveRxStatsCsvPath(cfg);
        if (!metrics.Init(cfg, csv_path, t_proc_start_ns, err)) {
            std::cerr << "[udp_rx_app] Telemetry error: " << err << "\n";
            ts_inspector->Close();
            rx.Close();
            return 2;
        }

        SlidingSequenceTracker seq_tracker(
            static_cast<uint64_t>(cfg.block_window_ms) * 1000000ULL);
        FrameCompletionTracker frame_tracker;
        LatencyAndJitterEstimator lat_estimator;

        struct BufferedTsPkt {
            uint64_t rx_mono_ns = 0ULL;
            std::vector<uint8_t> ts_bytes;
        };
        bool ts_reorder_init = false;
        uint32_t next_ts_seq32 = 0U;
        std::map<uint32_t, BufferedTsPkt> ts_reorder_buf;
        constexpr uint64_t kTsReorderHoldNs = 350000000ULL;  // 350 ms > 250 ms FEC deadline
        constexpr size_t kTsReorderMaxBuf = 1024U;

        auto drain_ts_contiguous = [&]() {
            while (!ts_reorder_buf.empty()) {
                auto it = ts_reorder_buf.find(next_ts_seq32);
                if (it == ts_reorder_buf.end()) {
                    break;
                }
                ts_inspector->InspectAndForward(it->second.ts_bytes.data(),
                                                it->second.ts_bytes.size());
                ts_reorder_buf.erase(it);
                ++next_ts_seq32;
            }
        };

        auto flush_expired_ts = [&](uint64_t now_ns) {
            while (!ts_reorder_buf.empty()) {
                auto first_it = ts_reorder_buf.begin();
                if (now_ns <= first_it->second.rx_mono_ns + kTsReorderHoldNs &&
                    ts_reorder_buf.size() <= kTsReorderMaxBuf) {
                    break;
                }
                next_ts_seq32 = first_it->first;
                drain_ts_contiguous();
            }
        };

        std::string mode_detected = PayloadModeToString(cfg.mode);
        bool first_pkt_seen = false;
        uint64_t total_rx_pkts = 0;

        std::array<uint8_t, 65536> rx_buf{};
        struct pollfd pfd {};
        pfd.fd = rx.Fd();
        pfd.events = POLLIN;

        const uint64_t max_wait_ns =
            (cfg.max_wait_sec > 0.0) ? static_cast<uint64_t>(std::llround(cfg.max_wait_sec * 1e9))
                                     : 0ULL;
        const uint64_t duration_ns =
            (cfg.duration_sec > 0.0) ? static_cast<uint64_t>(std::llround(cfg.duration_sec * 1e9))
                                     : 0ULL;
        const uint64_t idle_exit_ns =
            static_cast<uint64_t>(cfg.idle_exit_ms) * 1000000ULL;

        while (!stop_flag.load(std::memory_order_relaxed)) {
            const int prc = ::poll(&pfd, 1, 25);
            if (prc < 0 && errno != EINTR) {
                break;
            }

            AncillaryPacketMeta meta{};
            while (!stop_flag.load(std::memory_order_relaxed)) {
                const ssize_t n = rx.RecvOne(rx_buf.data(), rx_buf.size(), meta);
                if (n <= 0) {
                    break;
                }
                const size_t pkt_len = static_cast<size_t>(n);

                if (!first_pkt_seen) {
                    first_pkt_seen = true;
                    first_pkt_mono_ns = meta.rx_mono_ns;
                    if (cfg.start_on_first_pkt) {
                        t_measure_start_ns = meta.rx_mono_ns;
                        metrics.SetMeasurementStartNs(t_measure_start_ns);
                    }
                }
                last_pkt_mono_ns = meta.rx_mono_ns;
                ++total_rx_pkts;

                PayloadDetectMode effective_mode = cfg.mode;
                RtpHeaderView base_hdr{};
                size_t base_hdr_len = 0;

                if (effective_mode == PayloadDetectMode::AUTO) {
                    if (TryParseRtpBaseHeader(rx_buf.data(), pkt_len, base_hdr, base_hdr_len)) {
                        if (base_hdr.payload_type == PT_MP2T) {
                            effective_mode = PayloadDetectMode::RTP_MPEGTS;
                        } else {
                            effective_mode = PayloadDetectMode::RTP_PROBE;
                        }
                    } else if (pkt_len >= kMpegTsPacketBytes &&
                               (pkt_len % kMpegTsPacketBytes) == 0U &&
                               rx_buf[0] == 0x47U) {
                        effective_mode = PayloadDetectMode::RAW_MPEGTS;
                    } else {
                        mode_detected = "unknown";
                        metrics.RecordDatagram(pkt_len, meta, false, false, true);
                        if (cfg.max_packets > 0ULL && total_rx_pkts >= cfg.max_packets) {
                            break;
                        }
                        continue;
                    }
                    mode_detected = PayloadModeToString(effective_mode);
                }

                if (effective_mode == PayloadDetectMode::RAW_MPEGTS) {
                    const bool valid_ts =
                        (pkt_len >= kMpegTsPacketBytes) &&
                        ((pkt_len % kMpegTsPacketBytes) == 0U) &&
                        (rx_buf[0] == 0x47U);
                    metrics.RecordDatagram(pkt_len, meta, false, false, !valid_ts);
                    if (valid_ts) {
                        ts_inspector->InspectAndForward(rx_buf.data(), pkt_len);
                    }
                } else if (effective_mode == PayloadDetectMode::RTP_MPEGTS) {
                    if (TryParseRtpBaseHeader(rx_buf.data(), pkt_len, base_hdr, base_hdr_len)) {
                        const uint32_t seq32 = seq_tracker.ExtendSeq16ToSeq32(base_hdr.seq_lo16);
                        seq_tracker.OnPacket32(seq32, meta.rx_mono_ns);
                        lat_estimator.RecordRtpTiming(
                            meta.rx_mono_ns, base_hdr.rtp_timestamp_90khz, false, 0ULL);
                        metrics.RecordDatagram(pkt_len, meta, false, false, false);
                        if (pkt_len > base_hdr_len) {
                            const uint8_t* ts_ptr = rx_buf.data() + base_hdr_len;
                            const size_t ts_len = pkt_len - base_hdr_len;
                            if (!ts_reorder_init) {
                                ts_reorder_init = true;
                                next_ts_seq32 = seq32 + 1U;
                                ts_inspector->InspectAndForward(ts_ptr, ts_len);
                            } else if (seq32 == next_ts_seq32) {
                                ts_inspector->InspectAndForward(ts_ptr, ts_len);
                                ++next_ts_seq32;
                                drain_ts_contiguous();
                            } else if (seq32 > next_ts_seq32) {
                                if (ts_reorder_buf.find(seq32) == ts_reorder_buf.end()) {
                                    BufferedTsPkt bp{};
                                    bp.rx_mono_ns = meta.rx_mono_ns;
                                    bp.ts_bytes.assign(ts_ptr, ts_ptr + ts_len);
                                    ts_reorder_buf.emplace(seq32, std::move(bp));
                                    if (ts_reorder_buf.size() > kTsReorderMaxBuf) {
                                        flush_expired_ts(meta.rx_mono_ns);
                                    }
                                }
                            }
                        }
                    } else {
                        metrics.RecordDatagram(pkt_len, meta, false, false, true);
                    }
                } else {
                    // RTP_PROBE
                    ParsedRtpProbePacket parsed{};
                    const ParseStatus st =
                        ParseAndVerifyRtpProbeDatagram(rx_buf.data(), pkt_len, parsed);
                    const bool crc_err = (st == ParseStatus::BAD_CRC32);
                    const bool bad_hdr =
                        (st == ParseStatus::TOO_SHORT ||
                         st == ParseStatus::INVALID_RTP_VERSION ||
                         st == ParseStatus::BAD_EXTENSION_PROFILE);

                    if (bad_hdr) {
                        metrics.RecordDatagram(pkt_len, meta, false, false, true);
                    } else {
                        uint32_t seq32 = parsed.seq32;
                        if (!parsed.is_sd_extension) {
                            seq32 = seq_tracker.ExtendSeq16ToSeq32(parsed.rtp.seq_lo16);
                            seq_tracker.OnPacket32(seq32, meta.rx_mono_ns);
                        } else {
                            seq_tracker.OnPacket32(seq32, meta.rx_mono_ns);
                        }

                        bool body_err = false;
                        if (cfg.verify_body) {
                            if (!VerifySplitMix64Body(rx_buf.data(), pkt_len, parsed.hdr_len,
                                                      cfg.prng_seed, parsed.rtp.ssrc, seq32)) {
                                body_err = true;
                            }
                        }

                        const bool corrupt = crc_err || body_err;
                        if (parsed.is_sd_extension) {
                            const bool is_kf = (parsed.ext_flags & EXT_FLAG_KEYFRAME) != 0U;
                            frame_tracker.OnFragment(
                                parsed.frame_id_24, parsed.frag_idx, parsed.frag_count, is_kf, corrupt);
                            const bool sender_rt =
                                (parsed.ext_flags & EXT_FLAG_CLOCK_REALTIME) != 0U;
                            const uint64_t rx_ns =
                                sender_rt ? meta.rx_kernel_realtime_ns : meta.rx_mono_ns;
                            if (!crc_err) {
                                lat_estimator.RecordRtpTiming(
                                    rx_ns, parsed.rtp.rtp_timestamp_90khz,
                                    true, parsed.tx_timestamp_ns);
                            }
                        } else {
                            lat_estimator.RecordRtpTiming(
                                meta.rx_mono_ns, parsed.rtp.rtp_timestamp_90khz, false, 0ULL);
                        }

                        metrics.RecordDatagram(pkt_len, meta, crc_err, body_err, false);
                    }
                }

                if (cfg.max_packets > 0ULL && total_rx_pkts >= cfg.max_packets) {
                    break;
                }
            }

            if (cfg.max_packets > 0ULL && total_rx_pkts >= cfg.max_packets) {
                break;
            }

            const uint64_t now_ns = RxNowMonotonicNs();
            flush_expired_ts(now_ns);
            if (!first_pkt_seen && max_wait_ns > 0ULL &&
                (now_ns - t_proc_start_ns >= max_wait_ns)) {
                break;
            }
            if (first_pkt_seen && duration_ns > 0ULL &&
                (now_ns - t_measure_start_ns >= duration_ns)) {
                break;
            }
            if (first_pkt_seen && idle_exit_ns > 0ULL &&
                (now_ns - last_pkt_mono_ns >= idle_exit_ns)) {
                break;
            }

            if (now_ns >= next_flush_ns) {
                const HostDiagSnapshot diag = diag_reader.Poll(now_ns);
                metrics.FlushIntervalRow(now_ns, seq_tracker, lat_estimator,
                                         ts_inspector->Stats(), diag);
                while (next_flush_ns <= now_ns) {
                    next_flush_ns += interval_ns;
                }
            }
        }

        while (!ts_reorder_buf.empty()) {
            next_ts_seq32 = ts_reorder_buf.begin()->first;
            drain_ts_contiguous();
        }
        const uint64_t t_end_ns = RxNowMonotonicNs();
        seq_tracker.Finalize();
        frame_tracker.Finalize();
        const HostDiagSnapshot final_diag = diag_reader.Poll(t_end_ns);
        const uint64_t elapsed_ns =
            (t_end_ns > t_measure_start_ns && t_measure_start_ns > 0ULL)
                ? (t_end_ns - t_measure_start_ns)
                : (t_end_ns - t_proc_start_ns);

        const RxSummaryStats summary = metrics.Finalize(
            t_end_ns, elapsed_ns, first_pkt_mono_ns, last_pkt_mono_ns, mode_detected,
            rx.LocalPort(), rx.BindToDeviceActive(), rx.GrantedRcvBufBytes(),
            seq_tracker, frame_tracker, lat_estimator,
            ts_inspector->Stats(), final_diag, cfg.summary_json);

        if (out_summary != nullptr) {
            *out_summary = summary;
        }

        ts_inspector->Close();
        rx.Close();

        if (!cfg.quiet) {
            std::cout << "[udp_rx_app] ue=" << summary.ue_id
                      << " flow=" << summary.flow_id
                      << " mode=" << summary.mode_detected
                      << " rx_pkts=" << summary.unique_rx_pkts
                      << "/" << summary.expected_pkts
                      << " lost=" << summary.lost_pkts
                      << " pdr=" << std::fixed << std::setprecision(4) << summary.pkt_delivery_ratio
                      << " goodput_mbps=" << std::fixed << std::setprecision(4) << summary.goodput_mbps
                      << " owd_p50_us=" << std::fixed << std::setprecision(1) << summary.owd.p50_us
                      << " jitter_us=" << std::fixed << std::setprecision(1) << summary.jitter_us
                      << " b_max=" << summary.b_max
                      << " dscp=" << static_cast<unsigned int>(summary.last_rx_dscp)
                      << " ovfl=" << summary.sock_ovfl_drops << "\n";
        }
        return 0;
    }
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_UDP_RX_ENGINE_HPP
