#ifndef SDN_TESTBED_FEC_RX_ENGINE_HPP
#define SDN_TESTBED_FEC_RX_ENGINE_HPP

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
#include <random>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "al_fec_wire.hpp"
#include "gf256_rs_codec.hpp"
#include "linux_diag_reader.hpp"
#include "option_b_vbr3_codec.hpp"
#include "raptorq_rfc6330.hpp"
#include "udp_rx_engine.hpp"

namespace sdn_testbed {

inline uint64_t FecRxNowMonotonicNs() noexcept {
    struct timespec ts {};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
           static_cast<uint64_t>(ts.tv_nsec);
}

enum class FecRxMode : uint8_t {
    STANDARD = 0U,
    UDP_LOOPBACK_SHIM = 1U,
};

enum class FeedbackMode : uint8_t {
    OFF = 0U,
    COMPACT_ET_UDP = 1U,
    RFC3611_RTCP_XR = 2U,
};

inline const char* FecRxModeToString(FecRxMode m) noexcept {
    switch (m) {
        case FecRxMode::STANDARD: return "standard";
        case FecRxMode::UDP_LOOPBACK_SHIM: return "udp_loopback_shim";
    }
    return "standard";
}

inline const char* FeedbackModeToString(FeedbackMode m) noexcept {
    switch (m) {
        case FeedbackMode::OFF: return "off";
        case FeedbackMode::COMPACT_ET_UDP: return "compact_et_udp";
        case FeedbackMode::RFC3611_RTCP_XR: return "rfc3611_rtcp_xr";
    }
    return "off";
}

struct FecRxConfig {
    std::string listen_ip = "0.0.0.0";
    uint16_t listen_port = 5001U;
    uint16_t rep_listen_port = 0U;  // Optional separate port for repair (0 = same as listen_port)
    std::string sys_group = "";     // Empty => 239.192.<flow_id>.1; "none" => no IGMP join
    std::string rep_group = "";     // Empty => 239.192.<flow_id>.2; "none" => no IGMP join
    std::string iface = "";
    std::string wifi_iface = "";
    BindDeviceMode bind_device = BindDeviceMode::AUTO;
    FecRxMode rx_mode = FecRxMode::STANDARD;

    uint16_t ue_id = 1U;
    uint16_t ap_id = 1U;
    uint16_t flow_id = 1U;

    std::string app_ip = "127.0.0.1";
    uint16_t app_port = 5002U;

    bool partial_decode = true;
    uint32_t decode_timeout_ms = 250U;
    uint16_t vbr3_sym_bytes = 0U;
    size_t max_active_blocks = 16U;

    FeedbackMode feedback_mode = FeedbackMode::OFF;
    std::string fb_ip = "127.0.0.1";
    uint16_t fb_port = kTelemetryPort;
    uint32_t fb_min_ms = 1000U;
    uint32_t fb_max_ms = 15000U;
    uint32_t fb_dither_ms = 100U;

    int rcvbuf_bytes = 8 * 1024 * 1024;
    int rt_prio = 0;
    int cpu_core = -1;
    bool disable_wifi_ps = false;

    double duration_sec = 0.0;
    double max_wait_sec = 60.0;
    uint32_t idle_exit_ms = 0U;

    std::string stats_csv = "";
    std::string summary_json = "";
    uint32_t interval_ms = 1000U;
    bool quiet = false;
};

inline void ResolveFecRxGroups(const FecRxConfig& cfg,
                                 std::string& out_sys_group,
                                 std::string& out_rep_group) {
    if (cfg.sys_group == "none") {
        out_sys_group.clear();
    } else if (!cfg.sys_group.empty()) {
        out_sys_group = cfg.sys_group;
    } else if (cfg.listen_ip == "0.0.0.0") {
        out_sys_group = "239.192." + std::to_string(cfg.flow_id & 0xFFU) + ".1";
    } else {
        out_sys_group.clear();
    }

    if (cfg.rep_group == "none") {
        out_rep_group.clear();
    } else if (!cfg.rep_group.empty()) {
        out_rep_group = cfg.rep_group;
    } else if (cfg.listen_ip == "0.0.0.0") {
        out_rep_group = "239.192." + std::to_string(cfg.flow_id & 0xFFU) + ".2";
    } else {
        out_rep_group.clear();
    }
}

inline std::string ResolveFecRxCsvPath(const FecRxConfig& cfg) {
    if (cfg.stats_csv == "none") {
        return "";
    }
    if (!cfg.stats_csv.empty()) {
        return cfg.stats_csv;
    }
    return "/dev/shm/sdn_fec_testbed/fec_rx_ue" + std::to_string(cfg.ue_id) +
           "_flow" + std::to_string(cfg.flow_id) + ".csv";
}

inline bool ValidateFecRxConfig(const FecRxConfig& cfg, std::string& err) {
    struct in_addr addr {};
    if (inet_pton(AF_INET, cfg.listen_ip.c_str(), &addr) != 1) {
        err = "Invalid IPv4 --listen-ip: " + cfg.listen_ip;
        return false;
    }
    if (inet_pton(AF_INET, cfg.app_ip.c_str(), &addr) != 1 || cfg.app_port < 1U) {
        err = "Invalid --app-ip / --app-port";
        return false;
    }
    if (inet_pton(AF_INET, cfg.fb_ip.c_str(), &addr) != 1 || cfg.fb_port < 1U) {
        err = "Invalid --fb-ip / --fb-port";
        return false;
    }

    std::string sg, rg;
    ResolveFecRxGroups(cfg, sg, rg);
    if (!sg.empty()) {
        if (inet_pton(AF_INET, sg.c_str(), &addr) != 1 ||
            (ntohl(addr.s_addr) & 0xF0000000U) != 0xE0000000U) {
            err = "Invalid multicast --sys-group: " + sg;
            return false;
        }
    }
    if (!rg.empty()) {
        if (inet_pton(AF_INET, rg.c_str(), &addr) != 1 ||
            (ntohl(addr.s_addr) & 0xF0000000U) != 0xE0000000U) {
            err = "Invalid multicast --rep-group: " + rg;
            return false;
        }
    }

    if (cfg.ue_id < 1U || cfg.flow_id < 1U) {
        err = "--ue-id and --flow-id must be >= 1";
        return false;
    }
    if (cfg.decode_timeout_ms < 10U) {
        err = "--decode-timeout-ms must be >= 10";
        return false;
    }
    if (cfg.vbr3_sym_bytes != 0U &&
        (cfg.vbr3_sym_bytes < 16U || cfg.vbr3_sym_bytes > kMaxFecSymbolBytes)) {
        err = "--vbr3-sym-bytes must be 0 or in [16, 16383]";
        return false;
    }
    if (cfg.rcvbuf_bytes < 4096) {
        err = "--rcvbuf-bytes must be >= 4096";
        return false;
    }
    if (cfg.rt_prio < 0 || cfg.rt_prio > 90 || cfg.cpu_core < -1 || cfg.cpu_core > 127) {
        err = "--rt-prio must be 0..90 and --cpu-core -1..127";
        return false;
    }
    if (cfg.fb_min_ms < 50U || cfg.fb_max_ms < cfg.fb_min_ms) {
        err = "--fb-min-ms must be >= 50 and <= --fb-max-ms";
        return false;
    }
    if (cfg.interval_ms < 50U) {
        err = "--interval-ms must be >= 50";
        return false;
    }
    if (!std::isfinite(cfg.duration_sec) || cfg.duration_sec < 0.0 ||
        !std::isfinite(cfg.max_wait_sec) || cfg.max_wait_sec < 0.0) {
        err = "--duration-sec / --max-wait-sec must be finite and >= 0";
        return false;
    }
    return true;
}

class FecRxReceiver {
public:
    FecRxReceiver() = default;
    ~FecRxReceiver() { Close(); }

    FecRxReceiver(const FecRxReceiver&) = delete;
    FecRxReceiver& operator=(const FecRxReceiver&) = delete;

    bool Open(const FecRxConfig& cfg, std::string& err) {
        Close();
        cfg_ = cfg;
        ResolveFecRxGroups(cfg, sys_group_, rep_group_);

        if (!rep_group_.empty()) {
            struct in_addr raddr {};
            (void)inet_pton(AF_INET, rep_group_.c_str(), &raddr);
            rep_group_host_ = ntohl(raddr.s_addr);
        } else {
            rep_group_host_ = 0U;
        }

        if (!OpenRxSocket(cfg.listen_ip, cfg.listen_port, true, sys_fd_, local_sys_port_, err)) {
            Close();
            return false;
        }

        if (cfg.rep_listen_port > 0U && cfg.rep_listen_port != cfg.listen_port) {
            if (!OpenRxSocket(cfg.listen_ip, cfg.rep_listen_port, false,
                              rep_fd_, local_rep_port_, err)) {
                Close();
                return false;
            }
        } else if (cfg.rep_listen_port == 0U && cfg.rx_mode == FecRxMode::STANDARD &&
                   rep_group_.empty() && cfg.listen_ip == "127.0.0.1") {
            local_rep_port_ = local_sys_port_;
        }

        // App forward socket (127.0.0.1:app_port)
        std::memset(&app_addr_, 0, sizeof(app_addr_));
        app_addr_.sin_family = AF_INET;
        app_addr_.sin_port = htons(cfg.app_port);
        (void)inet_pton(AF_INET, cfg.app_ip.c_str(), &app_addr_.sin_addr);
        app_fd_ = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (app_fd_ < 0) {
            err = std::string("Forward socket() failed: ") + std::strerror(errno);
            Close();
            return false;
        }

        // Feedback socket (:9100)
        std::memset(&fb_addr_, 0, sizeof(fb_addr_));
        fb_addr_.sin_family = AF_INET;
        fb_addr_.sin_port = htons(cfg.fb_port);
        (void)inet_pton(AF_INET, cfg.fb_ip.c_str(), &fb_addr_.sin_addr);
        fb_fd_ = ::socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, IPPROTO_UDP);
        if (fb_fd_ < 0) {
            err = std::string("Feedback socket() failed: ") + std::strerror(errno);
            Close();
            return false;
        }
        return true;
    }

    ssize_t RecvPacket(bool from_rep_fd,
                       uint8_t* buf,
                       size_t cap,
                       AncillaryPacketMeta& meta,
                       bool& out_is_repair,
                       uint8_t& out_layer_1based,
                       size_t& out_payload_offset) noexcept {
        const int fd = from_rep_fd ? rep_fd_ : sys_fd_;
        meta = AncillaryPacketMeta{};
        out_is_repair = from_rep_fd;
        out_layer_1based = 1U;
        out_payload_offset = 0U;
        if (fd < 0) {
            return -1;
        }

        struct sockaddr_in src_addr {};
        struct iovec iov {};
        iov.iov_base = buf;
        iov.iov_len = cap;
        alignas(struct cmsghdr) std::array<uint8_t, 512> cmsg_buf{};
        struct msghdr msg {};
        msg.msg_name = &src_addr;
        msg.msg_namelen = sizeof(src_addr);
        msg.msg_iov = &iov;
        msg.msg_iovlen = 1;
        msg.msg_control = cmsg_buf.data();
        msg.msg_controllen = cmsg_buf.size();

        const ssize_t n = ::recvmsg(fd, &msg, 0);
        meta.rx_mono_ns = FecRxNowMonotonicNs();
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
                if (cmsg->cmsg_type == IP_PKTINFO &&
                    cmsg->cmsg_len >= CMSG_LEN(sizeof(struct in_pktinfo))) {
                    struct in_pktinfo info {};
                    std::memcpy(&info, CMSG_DATA(cmsg), sizeof(info));
                    meta.dst_ipv4_host = ntohl(info.ipi_addr.s_addr);
                    meta.ifindex = info.ipi_ifindex;
                } else if (cmsg->cmsg_type == IP_TOS &&
                           cmsg->cmsg_len >= CMSG_LEN(sizeof(uint8_t))) {
                    uint8_t tos = 0;
                    std::memcpy(&tos, CMSG_DATA(cmsg), sizeof(tos));
                    meta.rx_dscp = static_cast<uint8_t>((tos >> 2) & 0x3FU);
                    meta.has_dscp = true;
                }
            }
        }

        if (cfg_.rx_mode == FecRxMode::UDP_LOOPBACK_SHIM) {
            LoopbackShimHeader shim{};
            if (ParseLoopbackShim(buf, static_cast<size_t>(n), shim)) {
                out_is_repair = shim.is_repair;
                out_layer_1based = static_cast<uint8_t>(shim.layer_idx_0based + 1U);
                out_payload_offset = kLoopbackShimBytes;
            }
        } else {
            if (!from_rep_fd && rep_group_host_ != 0U && meta.dst_ipv4_host == rep_group_host_) {
                out_is_repair = true;
            }
            if (out_is_repair) {
                uint8_t v_flow = 0U;
                uint8_t v_layer = 1U;
                if (ParseVirtualLayerIpv4Host(meta.src_ipv4_host, v_flow, v_layer)) {
                    out_layer_1based = v_layer;
                }
            }
        }
        return n;
    }

    bool ForwardToApp(const uint8_t* adu, size_t len) noexcept {
        if (app_fd_ < 0 || adu == nullptr || len == 0U) {
            return false;
        }
        while (true) {
            const ssize_t sent = ::sendto(
                app_fd_, adu, len, 0,
                reinterpret_cast<const struct sockaddr*>(&app_addr_), sizeof(app_addr_));
            if (sent < 0) {
                if (errno == EINTR) continue;
                return false;
            }
            return static_cast<size_t>(sent) == len;
        }
    }

    bool SendFeedback(const uint8_t* data, size_t len) noexcept {
        if (fb_fd_ < 0 || data == nullptr || len == 0U) {
            return false;
        }
        const ssize_t sent = ::sendto(
            fb_fd_, data, len, 0,
            reinterpret_cast<const struct sockaddr*>(&fb_addr_), sizeof(fb_addr_));
        return sent == static_cast<ssize_t>(len);
    }

    void Close() noexcept {
        auto drop_all = [&](int& fd, std::vector<struct ip_mreqn>& mreqs) {
            if (fd >= 0) {
                for (const auto& m : mreqs) {
                    (void)::setsockopt(fd, IPPROTO_IP, IP_DROP_MEMBERSHIP, &m, sizeof(m));
                }
                ::close(fd);
                fd = -1;
            }
            mreqs.clear();
        };
        drop_all(sys_fd_, sys_mreqs_);
        drop_all(rep_fd_, rep_mreqs_);
        if (app_fd_ >= 0) {
            ::close(app_fd_);
            app_fd_ = -1;
        }
        if (fb_fd_ >= 0) {
            ::close(fb_fd_);
            fb_fd_ = -1;
        }
    }

    int SysFd() const noexcept { return sys_fd_; }
    int RepFd() const noexcept { return rep_fd_; }
    uint16_t LocalSysPort() const noexcept { return local_sys_port_; }
    uint16_t LocalRepPort() const noexcept { return local_rep_port_; }

private:
    bool OpenRxSocket(const std::string& listen_ip,
                      uint16_t port,
                      bool join_groups,
                      int& fd_out,
                      uint16_t& port_out,
                      std::string& err) {
        fd_out = ::socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, IPPROTO_UDP);
        if (fd_out < 0) {
            err = std::string("socket() failed: ") + std::strerror(errno);
            return false;
        }
        const int one = 1;
        (void)::setsockopt(fd_out, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
#ifdef SO_REUSEPORT
        (void)::setsockopt(fd_out, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
#endif
        const int rb = cfg_.rcvbuf_bytes;
#ifdef SO_RCVBUFFORCE
        if (::setsockopt(fd_out, SOL_SOCKET, SO_RCVBUFFORCE, &rb, sizeof(rb)) < 0) {
            (void)::setsockopt(fd_out, SOL_SOCKET, SO_RCVBUF, &rb, sizeof(rb));
        }
#else
        (void)::setsockopt(fd_out, SOL_SOCKET, SO_RCVBUF, &rb, sizeof(rb));
#endif

        if (!cfg_.iface.empty() &&
            (cfg_.bind_device == BindDeviceMode::ON ||
             (cfg_.bind_device == BindDeviceMode::AUTO && ::geteuid() == 0))) {
            struct in_addr tmp {};
            if (inet_pton(AF_INET, cfg_.iface.c_str(), &tmp) != 1) {
                if (::setsockopt(fd_out, SOL_SOCKET, SO_BINDTODEVICE, cfg_.iface.c_str(),
                                 static_cast<socklen_t>(cfg_.iface.size() + 1U)) < 0) {
                    if (cfg_.bind_device == BindDeviceMode::ON) {
                        err = std::string("SO_BINDTODEVICE failed: ") + std::strerror(errno);
                        return false;
                    }
                }
            }
        }

        (void)::setsockopt(fd_out, SOL_SOCKET, SO_TIMESTAMPNS, &one, sizeof(one));
#ifdef SO_RXQ_OVFL
        (void)::setsockopt(fd_out, SOL_SOCKET, SO_RXQ_OVFL, &one, sizeof(one));
#endif
        (void)::setsockopt(fd_out, IPPROTO_IP, IP_RECVTOS, &one, sizeof(one));
        (void)::setsockopt(fd_out, IPPROTO_IP, IP_PKTINFO, &one, sizeof(one));

        struct sockaddr_in baddr {};
        baddr.sin_family = AF_INET;
        baddr.sin_port = htons(port);
        (void)inet_pton(AF_INET, listen_ip.c_str(), &baddr.sin_addr);
        if (::bind(fd_out, reinterpret_cast<const struct sockaddr*>(&baddr),
                   sizeof(baddr)) < 0) {
            err = std::string("bind(") + listen_ip + ":" + std::to_string(port) +
                  ") failed: " + std::strerror(errno);
            return false;
        }

        struct sockaddr_in actual {};
        socklen_t alen = sizeof(actual);
        if (::getsockname(fd_out, reinterpret_cast<struct sockaddr*>(&actual), &alen) == 0) {
            port_out = ntohs(actual.sin_port);
        } else {
            port_out = port;
        }

        auto join_group = [&](const std::string& grp, std::vector<struct ip_mreqn>& list) -> bool {
            if (grp.empty()) {
                return true;
            }
            struct ip_mreqn mreq {};
            (void)inet_pton(AF_INET, grp.c_str(), &mreq.imr_multiaddr);
            if (!cfg_.iface.empty()) {
                struct in_addr if_addr {};
                if (inet_pton(AF_INET, cfg_.iface.c_str(), &if_addr) == 1) {
                    mreq.imr_address = if_addr;
                } else {
                    const unsigned int ifidx = if_nametoindex(cfg_.iface.c_str());
                    if (ifidx == 0U) {
                        err = "Unknown interface for IGMP join: " + cfg_.iface;
                        return false;
                    }
                    mreq.imr_ifindex = static_cast<int>(ifidx);
                }
            }
            if (::setsockopt(fd_out, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq)) < 0) {
                err = std::string("IP_ADD_MEMBERSHIP(") + grp + ") failed: " + std::strerror(errno);
                return false;
            }
            list.push_back(mreq);
            return true;
        };

        if (join_groups) {
            if (!join_group(sys_group_, sys_mreqs_) || !join_group(rep_group_, sys_mreqs_)) {
                return false;
            }
        } else {
            if (!join_group(rep_group_, rep_mreqs_)) {
                return false;
            }
        }
        return true;
    }

    FecRxConfig cfg_{};
    std::string sys_group_;
    std::string rep_group_;
    uint32_t rep_group_host_ = 0U;
    int sys_fd_ = -1;
    int rep_fd_ = -1;
    uint16_t local_sys_port_ = 0U;
    uint16_t local_rep_port_ = 0U;
    std::vector<struct ip_mreqn> sys_mreqs_;
    std::vector<struct ip_mreqn> rep_mreqs_;
    int app_fd_ = -1;
    struct sockaddr_in app_addr_{};
    int fb_fd_ = -1;
    struct sockaddr_in fb_addr_{};
};

struct FecRxSummaryStats {
    uint16_t ue_id = 1U;
    uint16_t flow_id = 1U;
    std::string rx_mode = "standard";
    std::string feedback_mode = "off";
    bool partial_decode = true;
    double elapsed_sec = 0.0;

    uint64_t blocks_total = 0U;
    uint64_t blocks_zero_loss = 0U;
    uint64_t blocks_full_fec_recovered = 0U;
    uint64_t blocks_partial_fec_recovered = 0U;
    uint64_t blocks_unrecovered = 0U;

    uint64_t sys_rx_pkts = 0U;
    uint64_t sys_passthrough_pkts = 0U;
    uint64_t repair_rx_pkts = 0U;
    uint64_t fec_recovered_pkts = 0U;
    uint64_t partial_salvaged_pkts = 0U;
    uint64_t forward_errors = 0U;
    uint64_t sock_ovfl_drops = 0U;

    double dec_us_mean = 0.0;
    double dec_us_p95 = 0.0;

    uint64_t fb_pkts_sent = 0U;
    uint64_t fb_bytes_sent = 0U;
    uint8_t rx_max_layer_seen = 0U;
    uint8_t active_codec_id = 0U;
    uint64_t obs_sys_pkts = 0U;
    uint64_t erased_sys_pkts = 0U;
    double pre_fec_loss_pct = 0.0;
    uint16_t max_burst_run = 0U;
    std::string active_codec = "NONE";
};

class FecRxApplication {
public:
    int Run(const FecRxConfig& cfg,
            std::atomic<bool>& stop_flag,
            const std::function<void(uint16_t, uint16_t)>& on_ports_ready = nullptr,
            FecRxSummaryStats* out_summary = nullptr) {
        std::string err;
        if (!ValidateFecRxConfig(cfg, err)) {
            std::cerr << "[fec_rx_decoder] Config error: " << err << "\n";
            return 1;
        }

        const std::string active_wifi_iface =
            !cfg.wifi_iface.empty() ? cfg.wifi_iface : cfg.iface;

        if (cfg.disable_wifi_ps && !active_wifi_iface.empty()) {
            std::string notice;
            (void)ConfigureWifiPowerSaveOff(active_wifi_iface, notice);
            if (!notice.empty() && !cfg.quiet) {
                std::cerr << "[fec_rx_decoder] " << notice << "\n";
            }
        }
        if (cfg.rt_prio > 0 || cfg.cpu_core >= 0) {
            std::string notice;
            (void)ApplyRealtimeProcessTuning(cfg.rt_prio, cfg.cpu_core, notice);
            if (!notice.empty() && !cfg.quiet) {
                std::cerr << "[fec_rx_decoder] " << notice << "\n";
            }
        }

        FecRxReceiver rx;
        if (!rx.Open(cfg, err)) {
            std::cerr << "[fec_rx_decoder] Socket error: " << err << "\n";
            return 2;
        }
        if (on_ports_ready) {
            on_ports_ready(rx.LocalSysPort(), rx.LocalRepPort());
        }

        const std::string csv_path = ResolveFecRxCsvPath(cfg);
        std::ofstream csv_file;
        if (!csv_path.empty()) {
            std::error_code ec;
            const std::filesystem::path p(csv_path);
            if (p.has_parent_path()) {
                std::filesystem::create_directories(p.parent_path(), ec);
            }
            csv_file.open(csv_path, std::ios::out | std::ios::trunc);
            if (csv_file.is_open()) {
                csv_file << "interval_idx,elapsed_sec,blocks_total,blocks_zero_loss,"
                            "blocks_full_fec_recovered,blocks_partial_fec_recovered,"
                            "blocks_unrecovered,sys_passthrough_pkts,fec_recovered_pkts,"
                            "partial_salvaged_pkts,repair_rx_pkts,dec_us_mean,dec_us_p95,"
                            "fb_pkts_sent,fb_bytes_sent,sock_ovfl_drops\n";
            }
        }

        Gf256RsCodec rs_codec(16U);
        RaptorQRfc6330Codec rq_codec(16U);

        struct ActiveBlockState {
            uint16_t sbn = 0U;
            bool is_closed = false;
            bool decoded_done = false;
            bool full_recovered = false;
            bool has_repair_hdr = false;
            uint16_t k_sym = 0U;
            uint16_t sym_bytes = 0U;
            uint16_t r_sym_hint = 1U;
            FecSchemeId sid = FecSchemeId::RFC6865_VANDERMONDE_RS256;
            uint64_t created_ns = 0ULL;
            uint64_t close_ns = 0ULL;
            uint64_t last_activity_ns = 0ULL;
            uint64_t decode_deadline_ns = 0ULL;
            uint16_t max_sys_esi_seen = 0U;
            bool any_sys_seen = false;
            std::unordered_map<uint16_t, std::vector<uint8_t>> sys_adus_by_esi;
            std::unordered_set<uint16_t> forwarded_esis;
            std::unordered_set<uint16_t> fec_recovered_esis;
            std::unordered_map<uint32_t, std::vector<uint8_t>> repair_syms_by_esi;
        };

        std::deque<ActiveBlockState> active_blocks;
        const uint64_t decode_timeout_ns =
            static_cast<uint64_t>(cfg.decode_timeout_ms) * 1000000ULL;

        auto sbn_diff = [](uint16_t a, uint16_t b) noexcept -> int16_t {
            return static_cast<int16_t>(a - b);
        };

        FecRxSummaryStats summary{};
        summary.ue_id = cfg.ue_id;
        summary.flow_id = cfg.flow_id;
        summary.rx_mode = FecRxModeToString(cfg.rx_mode);
        summary.feedback_mode = FeedbackModeToString(cfg.feedback_mode);
        summary.partial_decode = cfg.partial_decode;

        std::vector<double> all_dec_us;
        std::vector<double> interval_dec_us;

        // Rolling interval telemetry counters for uplink feedback
        uint64_t fb_obs_blocks = 0U;
        uint64_t fb_failed_blocks = 0U;
        uint64_t fb_recovered_blocks = 0U;
        uint64_t fb_obs_sys_pkts = 0U;
        uint64_t fb_erased_sys_pkts = 0U;
        uint64_t fb_repair_pkts_obs = 0U;
        uint16_t fb_max_burst_run = 0U;
        int16_t fb_min_surplus_x10 = 0;
        bool fb_has_surplus = false;

        bool first_ovfl_seen = false;
        uint32_t base_ovfl = 0U;
        uint32_t last_ovfl = 0U;

        auto find_block = [&](uint16_t sbn) -> ActiveBlockState* {
            for (auto& b : active_blocks) {
                if (b.sbn == sbn) {
                    return &b;
                }
            }
            return nullptr;
        };

        auto analyze_block_symbols = [&](const ActiveBlockState& blk,
                                         bool exclude_fec_recovered,
                                         bool& out_is_vbr3,
                                         std::vector<uint8_t>& out_sys_present,
                                         uint16_t& out_present_count) {
            out_is_vbr3 = (cfg.vbr3_sym_bytes > 0U);
            if (!out_is_vbr3 && blk.sym_bytes > 0U) {
                for (const auto& kv : blk.sys_adus_by_esi) {
                    if (kv.second.size() + 3U > blk.sym_bytes) {
                        out_is_vbr3 = true;
                        break;
                    }
                }
            }
            out_sys_present.assign(blk.k_sym, 0U);
            out_present_count = 0U;
            for (const auto& kv : blk.sys_adus_by_esi) {
                const uint16_t esi = kv.first;
                if (exclude_fec_recovered &&
                    blk.fec_recovered_esis.find(esi) != blk.fec_recovered_esis.end()) {
                    continue;
                }
                const uint16_t s_i =
                    (out_is_vbr3 && blk.sym_bytes > 0U)
                        ? AduiBlockCodec::ComputeAduSymbolCount(kv.second.size(), blk.sym_bytes)
                        : 1U;
                for (uint16_t q = 0U; q < s_i; ++q) {
                    const uint32_t idx = static_cast<uint32_t>(esi) + q;
                    if (idx < blk.k_sym && out_sys_present[idx] == 0U) {
                        out_sys_present[idx] = 1U;
                        ++out_present_count;
                    }
                }
            }
        };

        auto try_decode_block = [&](ActiveBlockState& blk, bool allow_partial) -> bool {
            if (blk.decoded_done || !blk.has_repair_hdr || blk.k_sym == 0U || blk.sym_bytes < 3U) {
                return false;
            }
            bool is_vbr3 = false;
            std::vector<uint8_t> sys_present;
            uint16_t present_sys = 0U;
            analyze_block_symbols(blk, false, is_vbr3, sys_present, present_sys);

            if (present_sys >= blk.k_sym) {
                blk.decoded_done = true;
                blk.full_recovered = true;
                ++summary.blocks_zero_loss;
                return true;
            }

            const size_t total_unique =
                static_cast<size_t>(present_sys) + blk.repair_syms_by_esi.size();
            if (!allow_partial && total_unique < blk.k_sym) {
                return false;
            }

            std::vector<std::vector<uint8_t>> sym_storage;
            sym_storage.reserve(blk.sys_adus_by_esi.size());
            std::vector<SourceAduWireEntry> known_spans;
            known_spans.reserve(blk.sys_adus_by_esi.size());
            std::vector<std::pair<uint32_t, const uint8_t*>> rx_syms;
            rx_syms.reserve(total_unique);

            std::vector<uint8_t> added_mask(blk.k_sym, 0U);
            for (const auto& kv : blk.sys_adus_by_esi) {
                const uint16_t esi = kv.first;
                const auto& adu = kv.second;
                const uint16_t s_i =
                    is_vbr3 ? AduiBlockCodec::ComputeAduSymbolCount(adu.size(), blk.sym_bytes) : 1U;
                if (esi < blk.k_sym) {
                    known_spans.push_back(
                        SourceAduWireEntry{esi, s_i, static_cast<uint16_t>(adu.size())});
                    std::vector<uint8_t> chunks;
                    if (AduiBlockCodec::SerializeAduToAduiSymbols(
                            static_cast<uint8_t>(cfg.flow_id & 0xFFU),
                            adu.data(), adu.size(), blk.sym_bytes, chunks)) {
                        sym_storage.push_back(std::move(chunks));
                        const uint8_t* ptr = sym_storage.back().data();
                        for (uint16_t q = 0U; q < s_i; ++q) {
                            const uint32_t idx = static_cast<uint32_t>(esi) + q;
                            if (idx < blk.k_sym && added_mask[idx] == 0U) {
                                added_mask[idx] = 1U;
                                rx_syms.emplace_back(idx, ptr + static_cast<size_t>(q) * blk.sym_bytes);
                            }
                        }
                    }
                }
            }
            for (const auto& rkv : blk.repair_syms_by_esi) {
                if (rkv.second.size() == blk.sym_bytes) {
                    rx_syms.emplace_back(rkv.first, rkv.second.data());
                }
            }

            AduiDecodeSummary dec_sum{};
            const uint64_t t0 = FecRxNowMonotonicNs();
            (void)AduiBlockCodec::DecodeBlock(
                blk.k_sym, blk.r_sym_hint, blk.sym_bytes, blk.sid, is_vbr3,
                rx_syms, known_spans, allow_partial, rs_codec, rq_codec, dec_sum);
            const double dec_us = static_cast<double>(FecRxNowMonotonicNs() - t0) / 1000.0;
            all_dec_us.push_back(dec_us);
            interval_dec_us.push_back(dec_us);

            if (dec_sum.full_block_recovered || allow_partial) {
                uint64_t newly_forwarded = 0U;
                for (const auto& rec : dec_sum.recovered_adus) {
                    if (blk.forwarded_esis.find(rec.start_esi) == blk.forwarded_esis.end() &&
                        !rec.payload.empty()) {
                        blk.forwarded_esis.insert(rec.start_esi);
                        blk.fec_recovered_esis.insert(rec.start_esi);
                        blk.sys_adus_by_esi[rec.start_esi] = rec.payload;
                        if (rx.ForwardToApp(rec.payload.data(), rec.payload.size())) {
                            ++newly_forwarded;
                        } else {
                            ++summary.forward_errors;
                        }
                    }
                }

                if (dec_sum.full_block_recovered) {
                    blk.decoded_done = true;
                    blk.full_recovered = true;
                    ++summary.blocks_full_fec_recovered;
                    summary.fec_recovered_pkts += newly_forwarded;
                    ++fb_recovered_blocks;
                    return true;
                }
                if (allow_partial) {
                    blk.decoded_done = true;
                    ++fb_failed_blocks;
                    if (newly_forwarded > 0U || dec_sum.newly_recovered_symbols > 0U) {
                        ++summary.blocks_partial_fec_recovered;
                        summary.fec_recovered_pkts += newly_forwarded;
                        summary.partial_salvaged_pkts += newly_forwarded;
                    } else {
                        ++summary.blocks_unrecovered;
                    }
                    return true;
                }
            }
            return false;
        };

        auto retire_block = [&](ActiveBlockState& blk) {
            ++summary.blocks_total;
            ++fb_obs_blocks;

            uint64_t expected_sys_pkts = 0U;
            uint64_t lost_sys_pkts = 0U;
            uint16_t max_burst = 0U;

            if (blk.has_repair_hdr && blk.k_sym > 0U) {
                bool is_vbr3 = false;
                std::vector<uint8_t> pre_fec_present_mask;
                uint16_t pre_fec_present_sys = 0U;
                analyze_block_symbols(
                    blk, true, is_vbr3, pre_fec_present_mask, pre_fec_present_sys);
                expected_sys_pkts = blk.k_sym;
                lost_sys_pkts =
                    (blk.k_sym > pre_fec_present_sys) ? (blk.k_sym - pre_fec_present_sys) : 0U;
                uint16_t cur_run = 0U;
                for (uint16_t i = 0U; i < blk.k_sym; ++i) {
                    if (pre_fec_present_mask[i] == 0U) {
                        ++cur_run;
                        max_burst = std::max(max_burst, cur_run);
                    } else {
                        cur_run = 0U;
                    }
                }

                const int32_t end_total_unique =
                    static_cast<int32_t>(pre_fec_present_sys) +
                    static_cast<int32_t>(blk.repair_syms_by_esi.size());
                const int32_t raw_surplus_x10 =
                    (end_total_unique - static_cast<int32_t>(blk.k_sym)) * 10;
                const int16_t surplus_x10 = static_cast<int16_t>(
                    std::max<int32_t>(-32768, std::min<int32_t>(32767, raw_surplus_x10)));
                if (!fb_has_surplus || surplus_x10 < fb_min_surplus_x10) {
                    fb_has_surplus = true;
                    fb_min_surplus_x10 = surplus_x10;
                }

                if (!blk.decoded_done) {
                    if (pre_fec_present_sys >= blk.k_sym) {
                        blk.decoded_done = true;
                        blk.full_recovered = true;
                        ++summary.blocks_zero_loss;
                    } else {
                        (void)try_decode_block(blk, cfg.partial_decode);
                        if (!blk.decoded_done) {
                            blk.decoded_done = true;
                            ++summary.blocks_unrecovered;
                            ++fb_failed_blocks;
                        }
                    }
                }
            } else if (blk.any_sys_seen) {
                const uint16_t expected_span =
                    (cfg.vbr3_sym_bytes == 0U) ? static_cast<uint16_t>(blk.max_sys_esi_seen + 1U)
                                               : static_cast<uint16_t>(blk.sys_adus_by_esi.size());
                expected_sys_pkts = expected_span;
                if (blk.sys_adus_by_esi.size() < expected_span) {
                    lost_sys_pkts = expected_span - blk.sys_adus_by_esi.size();
                    ++summary.blocks_unrecovered;
                    ++fb_failed_blocks;
                    max_burst = static_cast<uint16_t>(lost_sys_pkts);
                } else {
                    ++summary.blocks_zero_loss;
                }
            } else {
                ++summary.blocks_zero_loss;
            }

            fb_obs_sys_pkts += expected_sys_pkts;
            fb_erased_sys_pkts += lost_sys_pkts;
            fb_max_burst_run = std::max(fb_max_burst_run, max_burst);
            summary.obs_sys_pkts += expected_sys_pkts;
            summary.erased_sys_pkts += lost_sys_pkts;
            summary.max_burst_run = std::max(summary.max_burst_run, max_burst);
        };

        auto get_or_create_block = [&](uint16_t sbn, uint64_t now_ns) -> ActiveBlockState& {
            if (ActiveBlockState* existing = find_block(sbn)) {
                existing->last_activity_ns = now_ns;
                return *existing;
            }
            // Mark older blocks as closed if newer sbn arrives
            for (auto& b : active_blocks) {
                if (sbn_diff(sbn, b.sbn) > 0 && !b.is_closed) {
                    b.is_closed = true;
                    b.close_ns = now_ns;
                    b.decode_deadline_ns = now_ns + decode_timeout_ns;
                }
            }
            while (!active_blocks.empty() &&
                   (active_blocks.size() >= cfg.max_active_blocks ||
                    sbn_diff(sbn, active_blocks.front().sbn) >= 3)) {
                retire_block(active_blocks.front());
                active_blocks.pop_front();
            }

            ActiveBlockState nb{};
            nb.sbn = sbn;
            nb.created_ns = now_ns;
            nb.last_activity_ns = now_ns;
            nb.decode_deadline_ns = now_ns + decode_timeout_ns * 2ULL;
            active_blocks.push_back(std::move(nb));
            return active_blocks.back();
        };

        const uint64_t t_proc_start_ns = FecRxNowMonotonicNs();
        uint64_t last_pkt_mono_ns = 0ULL;
        bool first_pkt_seen = false;
        const uint64_t interval_ns = static_cast<uint64_t>(cfg.interval_ms) * 1000000ULL;
        uint64_t next_flush_ns = t_proc_start_ns + interval_ns;

        LinuxDiagReader diag_reader(active_wifi_iface, t_proc_start_ns);
        HostDiagSnapshot latest_diag{};

        // Feedback scheduling state
        std::mt19937_64 fb_rng(0xABCDEF1234567890ULL ^ cfg.ue_id);
        uint16_t fb_seq = 0U;
        const uint64_t fb_min_ns = static_cast<uint64_t>(cfg.fb_min_ms) * 1000000ULL;
        const uint64_t fb_max_ns = static_cast<uint64_t>(cfg.fb_max_ms) * 1000000ULL;
        uint64_t last_fb_sent_ns = 0ULL;
        uint64_t cur_dither_ns = 0ULL;
        uint64_t last_emergency_fb_ns = 0ULL;

        auto maybe_send_feedback = [&](uint64_t now_ns, const HostDiagSnapshot& diag) {
            if (cfg.feedback_mode == FeedbackMode::OFF) {
                return;
            }
            const bool has_loss = (fb_erased_sys_pkts > 0U || fb_failed_blocks > 0U);
            const bool emergency_due =
                (fb_failed_blocks > 0U) &&
                (last_emergency_fb_ns == 0ULL || (now_ns - last_emergency_fb_ns >= 500000000ULL));

            if (cfg.feedback_mode == FeedbackMode::COMPACT_ET_UDP) {
                const bool diag_due =
                    has_loss &&
                    ((last_fb_sent_ns == 0ULL)
                         ? (now_ns - t_proc_start_ns >= fb_min_ns)
                         : (now_ns >= last_fb_sent_ns + fb_min_ns + cur_dither_ns));
                const bool hb_due =
                    !has_loss &&
                    ((last_fb_sent_ns == 0ULL)
                         ? (now_ns - t_proc_start_ns >= fb_max_ns)
                         : (now_ns >= last_fb_sent_ns + fb_max_ns));

                if (!emergency_due && !diag_due && !hb_due) {
                    return;
                }
                if (has_loss || emergency_due) {
                    CompactDiagReport rep{};
                    rep.ue_id = cfg.ue_id;
                    rep.ap_id = cfg.ap_id;
                    rep.report_seq = ++fb_seq;
                    rep.set_emergency_alert(fb_failed_blocks > 0U);
                    rep.rssi_dbm_x100 =
                        diag.wifi_stats_valid
                            ? static_cast<int16_t>(std::lround(diag.rssi_dbm * 100.0))
                            : -5000;
                    rep.snr_db_x100 =
                        diag.wifi_stats_valid
                            ? static_cast<int16_t>(
                                  std::lround((diag.rssi_dbm - diag.noise_dbm) * 100.0))
                            : 3000;
                    rep.flow_bitmap_lo16 =
                        static_cast<uint16_t>(1U << ((cfg.flow_id - 1U) & 0x0FU));

                    CompactDiagFlowItem it{};
                    it.flow_id = cfg.flow_id;
                    const double loss_r =
                        (fb_obs_sys_pkts > 0U)
                            ? (static_cast<double>(fb_erased_sys_pkts) /
                               static_cast<double>(fb_obs_sys_pkts))
                            : 0.0;
                    it.pre_fec_loss_permille =
                        static_cast<uint16_t>(std::min<long>(1000L, std::lround(loss_r * 1000.0)));
                    it.failed_blocks =
                        static_cast<uint8_t>(std::min<uint64_t>(255ULL, fb_failed_blocks));
                    it.observed_blocks =
                        static_cast<uint8_t>(std::min<uint64_t>(255ULL, fb_obs_blocks));
                    it.obs_sys_pkts =
                        static_cast<uint16_t>(std::min<uint64_t>(65535ULL, fb_obs_sys_pkts));
                    it.erased_sys_pkts =
                        static_cast<uint16_t>(std::min<uint64_t>(65535ULL, fb_erased_sys_pkts));
                    it.max_burst_run = fb_max_burst_run;
                    it.min_symbol_surplus_x10 = fb_has_surplus ? fb_min_surplus_x10 : 0;
                    it.active_codec_id = summary.active_codec_id;
                    it.rx_max_layer_seen = summary.rx_max_layer_seen;
                    it.rx_repair_pkts_obs =
                        static_cast<uint16_t>(std::min<uint64_t>(65535ULL, fb_repair_pkts_obs));
                    it.recovered_blocks =
                        static_cast<uint16_t>(std::min<uint64_t>(65535ULL, fb_recovered_blocks));
                    rep.items.push_back(it);

                    std::vector<uint8_t> buf;
                    const size_t n = PackCompactDiagReport(buf, rep);
                    if (rx.SendFeedback(buf.data(), n)) {
                        ++summary.fb_pkts_sent;
                        summary.fb_bytes_sent += n;
                    }
                    last_fb_sent_ns = now_ns;
                    if (fb_failed_blocks > 0U) {
                        last_emergency_fb_ns = now_ns;
                    }
                    cur_dither_ns = 0ULL;
                    if (cfg.fb_dither_ms > 0U) {
                        std::uniform_int_distribution<uint64_t> ddist(
                            0ULL, static_cast<uint64_t>(cfg.fb_dither_ms) * 1000000ULL);
                        cur_dither_ns = ddist(fb_rng);
                    }
                } else {
                    CompactHeartbeat14B hb{};
                    hb.ue_id = cfg.ue_id;
                    hb.ap_id = cfg.ap_id;
                    hb.report_seq = ++fb_seq;
                    hb.flow_bitmap = 1U << ((cfg.flow_id - 1U) & 0x1FU);
                    hb.rssi_dbm_x100 =
                        diag.wifi_stats_valid
                            ? static_cast<int16_t>(std::lround(diag.rssi_dbm * 100.0))
                            : -5000;
                    std::array<uint8_t, kCompactHeartbeatBytes> hbuf{};
                    const size_t n = PackCompactHeartbeat14B(hbuf.data(), hb);
                    if (rx.SendFeedback(hbuf.data(), n)) {
                        ++summary.fb_pkts_sent;
                        summary.fb_bytes_sent += n;
                    }
                    last_fb_sent_ns = now_ns;
                    cur_dither_ns = 0ULL;
                }
            } else if (cfg.feedback_mode == FeedbackMode::RFC3611_RTCP_XR) {
                const bool xr_due =
                    ((last_fb_sent_ns == 0ULL)
                         ? ((fb_obs_blocks > 0U && (now_ns - t_proc_start_ns >= fb_min_ns)) ||
                            (now_ns - t_proc_start_ns >= fb_max_ns))
                         : ((fb_obs_blocks > 0U && now_ns >= last_fb_sent_ns + fb_min_ns) ||
                            (now_ns >= last_fb_sent_ns + fb_max_ns)));
                if (!xr_due && !emergency_due) {
                    return;
                }
                CompoundRtcpXrReport xr{};
                xr.sender_ssrc = 0x53450000U | static_cast<uint32_t>(cfg.ue_id);
                xr.source_ssrc = 0x53440000U | static_cast<uint32_t>(cfg.flow_id);
                xr.cname = FormatRfc3550SdesCname(cfg.ue_id, cfg.ap_id);
                const double pre_loss =
                    (fb_obs_sys_pkts > 0U)
                        ? (static_cast<double>(fb_erased_sys_pkts) /
                           static_cast<double>(fb_obs_sys_pkts))
                        : 0.0;
                const double post_loss =
                    (fb_obs_blocks > 0U)
                        ? (static_cast<double>(fb_failed_blocks) /
                           static_cast<double>(fb_obs_blocks))
                        : 0.0;
                xr.fraction_lost = ScaleRfc3611Fraction(pre_loss);
                xr.cum_lost = static_cast<uint32_t>(
                    std::min<uint64_t>(0x00FFFFFFULL, fb_erased_sys_pkts));
                xr.ext_high_seq = static_cast<uint32_t>(summary.sys_rx_pkts);
                xr.loss_rate = ScaleRfc3611Fraction(pre_loss);
                xr.discard_rate = ScaleRfc3611Fraction(post_loss);
                xr.burst_density =
                    (fb_max_burst_run > 0U) ? static_cast<uint8_t>(std::min<uint16_t>(255U, fb_max_burst_run * 16U)) : 0U;
                xr.signal_level_dbm =
                    diag.wifi_stats_valid ? ClampRfc3611Dbm(diag.rssi_dbm) : static_cast<int8_t>(-52);
                xr.noise_level_dbm =
                    diag.wifi_stats_valid ? ClampRfc3611Dbm(diag.noise_dbm) : static_cast<int8_t>(-92);

                const auto raw_xr = PackCompoundRtcpXr96B(xr);
                if (rx.SendFeedback(raw_xr.data(), raw_xr.size())) {
                    ++summary.fb_pkts_sent;
                    summary.fb_bytes_sent += raw_xr.size();
                }
                last_fb_sent_ns = now_ns;
                if (fb_failed_blocks > 0U) {
                    last_emergency_fb_ns = now_ns;
                }
            }

            // Reset interval feedback accumulators
            fb_obs_blocks = 0U;
            fb_failed_blocks = 0U;
            fb_recovered_blocks = 0U;
            fb_obs_sys_pkts = 0U;
            fb_erased_sys_pkts = 0U;
            fb_repair_pkts_obs = 0U;
            fb_max_burst_run = 0U;
            fb_has_surplus = false;
            fb_min_surplus_x10 = 0;
        };

        std::array<struct pollfd, 2> pfds{};
        nfds_t nfds = 1U;
        pfds[0].fd = rx.SysFd();
        pfds[0].events = POLLIN;
        if (rx.RepFd() >= 0) {
            pfds[1].fd = rx.RepFd();
            pfds[1].events = POLLIN;
            nfds = 2U;
        }

        std::array<uint8_t, 65536> rx_buf{};
        const uint64_t max_wait_ns =
            (cfg.max_wait_sec > 0.0) ? static_cast<uint64_t>(std::llround(cfg.max_wait_sec * 1e9))
                                     : 0ULL;
        const uint64_t duration_ns =
            (cfg.duration_sec > 0.0) ? static_cast<uint64_t>(std::llround(cfg.duration_sec * 1e9))
                                     : 0ULL;
        const uint64_t idle_exit_ns =
            static_cast<uint64_t>(cfg.idle_exit_ms) * 1000000ULL;
        uint64_t interval_idx = 0U;

        auto process_datagram = [&](const uint8_t* payload,
                                    size_t len,
                                    bool is_repair,
                                    uint8_t layer_1based,
                                    const AncillaryPacketMeta& meta) {
            if (meta.has_ovfl) {
                if (!first_ovfl_seen) {
                    first_ovfl_seen = true;
                    base_ovfl = meta.sock_ovfl_drops;
                }
                last_ovfl = meta.sock_ovfl_drops;
            }
            if (!is_repair) {
                size_t adu_len = 0U;
                SourceFecTrailer tr{};
                if (!SplitSourcePacketWithTrailer(payload, len, adu_len, tr) || adu_len == 0U) {
                    return;
                }
                ++summary.sys_rx_pkts;
                ActiveBlockState& blk = get_or_create_block(tr.sbn, meta.rx_mono_ns);
                if (blk.forwarded_esis.find(tr.esi) == blk.forwarded_esis.end()) {
                    blk.forwarded_esis.insert(tr.esi);
                    blk.sys_adus_by_esi[tr.esi].assign(payload, payload + adu_len);
                    blk.any_sys_seen = true;
                    if (tr.esi > blk.max_sys_esi_seen) {
                        blk.max_sys_esi_seen = tr.esi;
                    }
                    // 0 ms Systematic Pass-Through
                    if (rx.ForwardToApp(payload, adu_len)) {
                        ++summary.sys_passthrough_pkts;
                    } else {
                        ++summary.forward_errors;
                    }
                }
                if (blk.has_repair_hdr && !blk.decoded_done) {
                    (void)try_decode_block(blk, false);
                }
            } else {
                RepairFecHeader hdr{};
                std::vector<std::pair<uint32_t, const uint8_t*>> syms;
                if (!AduiBlockCodec::UnpackRepairPacket(payload, len, hdr, syms)) {
                    return;
                }
                ++summary.repair_rx_pkts;
                ++fb_repair_pkts_obs;
                if (layer_1based > summary.rx_max_layer_seen) {
                    summary.rx_max_layer_seen = layer_1based;
                }
                summary.active_codec_id = static_cast<uint8_t>(hdr.sid);
                switch (hdr.sid) {
                    case FecSchemeId::RFC6865_VANDERMONDE_RS256:
                        summary.active_codec = "RS_256";
                        break;
                    case FecSchemeId::RFC6330_RAPTORQ:
                        summary.active_codec = "RAPTORQ";
                        break;
                    case FecSchemeId::CAUCHY_RS256:
                        summary.active_codec = "CAUCHY_RS_256";
                        break;
                    default:
                        summary.active_codec = "UNKNOWN";
                        break;
                }

                ActiveBlockState& blk = get_or_create_block(hdr.sbn, meta.rx_mono_ns);
                blk.has_repair_hdr = true;
                blk.k_sym = hdr.sbl_k;
                blk.sym_bytes = hdr.sym_bytes;
                blk.sid = hdr.sid;
                for (const auto& sp : syms) {
                    if (blk.repair_syms_by_esi.find(sp.first) == blk.repair_syms_by_esi.end()) {
                        blk.repair_syms_by_esi[sp.first].assign(
                            sp.second, sp.second + hdr.sym_bytes);
                    }
                    if (sp.first >= hdr.sbl_k) {
                        const uint16_t r_hint = static_cast<uint16_t>(sp.first - hdr.sbl_k + 1U);
                        if (r_hint > blk.r_sym_hint) {
                            blk.r_sym_hint = r_hint;
                        }
                    }
                }
                if (!blk.decoded_done) {
                    (void)try_decode_block(blk, false);
                }
            }
        };

        while (!stop_flag.load(std::memory_order_relaxed)) {
            const int prc = ::poll(pfds.data(), nfds, 10);
            if (prc < 0 && errno != EINTR) {
                break;
            }

            for (nfds_t fi = 0U; fi < nfds; ++fi) {
                const bool from_rep = (fi == 1U);
                AncillaryPacketMeta meta{};
                bool is_rep = false;
                uint8_t layer = 1U;
                size_t offset = 0U;
                while (!stop_flag.load(std::memory_order_relaxed)) {
                    const ssize_t n = rx.RecvPacket(
                        from_rep, rx_buf.data(), rx_buf.size(), meta, is_rep, layer, offset);
                    if (n <= 0) {
                        break;
                    }
                    if (!first_pkt_seen) {
                        first_pkt_seen = true;
                    }
                    last_pkt_mono_ns = meta.rx_mono_ns;
                    const size_t total_len = static_cast<size_t>(n);
                    if (total_len > offset) {
                        process_datagram(
                            rx_buf.data() + offset, total_len - offset, is_rep, layer, meta);
                    }
                }
            }

            const uint64_t now_ns = FecRxNowMonotonicNs();
            // Deadline decode & retire closed/timed-out blocks at front of queue
            while (!active_blocks.empty()) {
                ActiveBlockState& front = active_blocks.front();
                const bool expired =
                    (front.is_closed && now_ns >= front.decode_deadline_ns) ||
                    (!front.is_closed && now_ns >= front.last_activity_ns + decode_timeout_ns * 2ULL);
                if (!expired) {
                    break;
                }
                retire_block(front);
                active_blocks.pop_front();
            }

            if (now_ns >= next_flush_ns) {
                latest_diag = diag_reader.Poll(now_ns);
                if (csv_file.is_open()) {
                    const double elapsed_s = static_cast<double>(now_ns - t_proc_start_ns) / 1e9;
                    double dm = 0.0;
                    double dp = 0.0;
                    ComputeMeanAndP95(interval_dec_us, dm, dp);
                    const uint64_t ovfl =
                        first_ovfl_seen && last_ovfl >= base_ovfl ? (last_ovfl - base_ovfl) : 0ULL;
                    csv_file << interval_idx << ","
                             << std::fixed << std::setprecision(4) << elapsed_s << ","
                             << summary.blocks_total << ","
                             << summary.blocks_zero_loss << ","
                             << summary.blocks_full_fec_recovered << ","
                             << summary.blocks_partial_fec_recovered << ","
                             << summary.blocks_unrecovered << ","
                             << summary.sys_passthrough_pkts << ","
                             << summary.fec_recovered_pkts << ","
                             << summary.partial_salvaged_pkts << ","
                             << summary.repair_rx_pkts << ","
                             << std::fixed << std::setprecision(2) << dm << ","
                             << std::fixed << std::setprecision(2) << dp << ","
                             << summary.fb_pkts_sent << ","
                             << summary.fb_bytes_sent << ","
                             << ovfl << "\n";
                }
                interval_dec_us.clear();
                ++interval_idx;
                while (next_flush_ns <= now_ns) {
                    next_flush_ns += interval_ns;
                }
            }

            maybe_send_feedback(now_ns, latest_diag);

            if (!first_pkt_seen && max_wait_ns > 0ULL &&
                (now_ns - t_proc_start_ns >= max_wait_ns)) {
                break;
            }
            if (first_pkt_seen && duration_ns > 0ULL &&
                (now_ns - t_proc_start_ns >= duration_ns)) {
                break;
            }
            if (first_pkt_seen && idle_exit_ns > 0ULL &&
                (now_ns - last_pkt_mono_ns >= idle_exit_ns)) {
                break;
            }
        }

        while (!active_blocks.empty()) {
            retire_block(active_blocks.front());
            active_blocks.pop_front();
        }
        const uint64_t t_end_ns = FecRxNowMonotonicNs();
        latest_diag = diag_reader.Poll(t_end_ns);
        maybe_send_feedback(t_end_ns, latest_diag);

        summary.elapsed_sec = static_cast<double>(t_end_ns - t_proc_start_ns) / 1e9;
        summary.sock_ovfl_drops =
            first_ovfl_seen && last_ovfl >= base_ovfl ? (last_ovfl - base_ovfl) : 0ULL;
        summary.pre_fec_loss_pct =
            (summary.obs_sys_pkts > 0U)
                ? (100.0 * static_cast<double>(summary.erased_sys_pkts) /
                   static_cast<double>(summary.obs_sys_pkts))
                : 0.0;
        ComputeMeanAndP95(all_dec_us, summary.dec_us_mean, summary.dec_us_p95);

        if (csv_file.is_open()) {
            csv_file << interval_idx << ","
                     << std::fixed << std::setprecision(4) << summary.elapsed_sec << ","
                     << summary.blocks_total << ","
                     << summary.blocks_zero_loss << ","
                     << summary.blocks_full_fec_recovered << ","
                     << summary.blocks_partial_fec_recovered << ","
                     << summary.blocks_unrecovered << ","
                     << summary.sys_passthrough_pkts << ","
                     << summary.fec_recovered_pkts << ","
                     << summary.partial_salvaged_pkts << ","
                     << summary.repair_rx_pkts << ","
                     << std::fixed << std::setprecision(2) << summary.dec_us_mean << ","
                     << std::fixed << std::setprecision(2) << summary.dec_us_p95 << ","
                     << summary.fb_pkts_sent << ","
                     << summary.fb_bytes_sent << ","
                     << summary.sock_ovfl_drops << "\n";
            csv_file.flush();
            csv_file.close();
        }

        if (!cfg.summary_json.empty()) {
            WriteSummaryJson(cfg.summary_json, summary);
        }
        if (out_summary != nullptr) {
            *out_summary = summary;
        }
        rx.Close();

        if (!cfg.quiet) {
            std::cout << "[fec_rx_decoder] ue=" << summary.ue_id
                      << " flow=" << summary.flow_id
                      << " blocks=" << summary.blocks_total
                      << " zero_loss=" << summary.blocks_zero_loss
                      << " full_rec=" << summary.blocks_full_fec_recovered
                      << " part_rec=" << summary.blocks_partial_fec_recovered
                      << " unrec=" << summary.blocks_unrecovered
                      << " sys0ms=" << summary.sys_passthrough_pkts
                      << " fec_rec=" << summary.fec_recovered_pkts
                      << " salvaged=" << summary.partial_salvaged_pkts
                      << " dec_p95_us=" << std::fixed << std::setprecision(2) << summary.dec_us_p95
                      << " fb_pkts=" << summary.fb_pkts_sent << "\n";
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

    static void WriteSummaryJson(const std::string& path, const FecRxSummaryStats& s) {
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
            << "  \"rx_mode\": \"" << s.rx_mode << "\",\n"
            << "  \"feedback_mode\": \"" << s.feedback_mode << "\",\n"
            << "  \"partial_decode\": " << (s.partial_decode ? "true" : "false") << ",\n"
            << std::fixed << std::setprecision(4)
            << "  \"elapsed_sec\": " << s.elapsed_sec << ",\n"
            << "  \"blocks_total\": " << s.blocks_total << ",\n"
            << "  \"blocks_zero_loss\": " << s.blocks_zero_loss << ",\n"
            << "  \"blocks_full_fec_recovered\": " << s.blocks_full_fec_recovered << ",\n"
            << "  \"blocks_partial_fec_recovered\": " << s.blocks_partial_fec_recovered << ",\n"
            << "  \"blocks_unrecovered\": " << s.blocks_unrecovered << ",\n"
            << "  \"sys_rx_pkts\": " << s.sys_rx_pkts << ",\n"
            << "  \"sys_passthrough_pkts\": " << s.sys_passthrough_pkts << ",\n"
            << "  \"repair_rx_pkts\": " << s.repair_rx_pkts << ",\n"
            << "  \"fec_recovered_pkts\": " << s.fec_recovered_pkts << ",\n"
            << "  \"partial_salvaged_pkts\": " << s.partial_salvaged_pkts << ",\n"
            << "  \"forward_errors\": " << s.forward_errors << ",\n"
            << "  \"sock_ovfl_drops\": " << s.sock_ovfl_drops << ",\n"
            << std::fixed << std::setprecision(2)
            << "  \"dec_us_mean\": " << s.dec_us_mean << ",\n"
            << "  \"dec_us_p95\": " << s.dec_us_p95 << ",\n"
            << "  \"fb_pkts_sent\": " << s.fb_pkts_sent << ",\n"
            << "  \"fb_bytes_sent\": " << s.fb_bytes_sent << ",\n"
            << "  \"rx_max_layer_seen\": " << static_cast<unsigned int>(s.rx_max_layer_seen) << ",\n"
            << "  \"active_codec_id\": " << static_cast<unsigned int>(s.active_codec_id) << ",\n"
            << "  \"active_codec\": \"" << s.active_codec << "\",\n"
            << "  \"obs_sys_pkts\": " << s.obs_sys_pkts << ",\n"
            << "  \"erased_sys_pkts\": " << s.erased_sys_pkts << ",\n"
            << std::fixed << std::setprecision(4)
            << "  \"pre_fec_loss_pct\": " << s.pre_fec_loss_pct << ",\n"
            << "  \"max_burst_run\": " << s.max_burst_run << "\n"
            << "}\n";
        ofs.flush();
    }
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_FEC_RX_ENGINE_HPP
