#ifndef SDN_TESTBED_MPEGTS_INSPECTOR_HPP
#define SDN_TESTBED_MPEGTS_INSPECTOR_HPP

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/statvfs.h>
#include <unistd.h>

#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <iostream>
#include <string>

namespace sdn_testbed {

inline constexpr size_t kMpegTsPacketBytes = 188U;
inline constexpr uint16_t kMpegTsNullPid = 0x1FFFU;

struct MpegTsStats {
    uint64_t ts_pkts_total = 0;
    uint64_t ts_sync_errors = 0;
    uint64_t ts_tei_errors = 0;
    uint64_t ts_cc_errors = 0;
    uint64_t ts_cc_est_lost_pkts = 0;
    uint64_t ts_dup_pkts = 0;
    uint64_t h264_idr_seen = 0;
    uint64_t h264_idr_corrupted = 0;
    uint64_t h264_non_idr_seen = 0;
    uint64_t h264_non_idr_corrupted = 0;
    bool shm_guard_triggered = false;
};

struct PidState {
    bool seen = false;
    uint8_t last_cc = 0;
    uint8_t dup_count = 0;
    bool cur_pid_corrupted = false;
    uint8_t zero_run = 0;
    bool expect_nal_header = false;
};

inline bool ParseIpPortString(const std::string& ip_port,
                              std::string& ip_out,
                              uint16_t& port_out) {
    const size_t colon = ip_port.rfind(':');
    if (colon == std::string::npos || colon == 0U || colon + 1U >= ip_port.size()) {
        return false;
    }
    ip_out = ip_port.substr(0, colon);
    struct in_addr addr {};
    if (inet_pton(AF_INET, ip_out.c_str(), &addr) != 1) {
        return false;
    }
    const std::string port_str = ip_port.substr(colon + 1U);
    if (port_str[0] == '-') {
        return false;
    }
    try {
        size_t pos = 0;
        const unsigned long p = std::stoul(port_str, &pos, 10);
        if (pos != port_str.size() || p < 1UL || p > 65535UL) {
            return false;
        }
        port_out = static_cast<uint16_t>(p);
        return true;
    } catch (...) {
        return false;
    }
}

class MpegTsInspector {
public:
    MpegTsInspector() = default;
    ~MpegTsInspector() { Close(); }

    MpegTsInspector(const MpegTsInspector&) = delete;
    MpegTsInspector& operator=(const MpegTsInspector&) = delete;

    bool Init(const std::string& save_ts_path,
              uint32_t min_shm_free_mb,
              const std::string& tee_dst,
              std::string& err) {
        Close();
        stats_ = MpegTsStats{};
        pid_states_.fill(PidState{});
        min_shm_free_mb_ = min_shm_free_mb;
        bytes_written_ = 0;
        next_shm_check_bytes_ = 1048576ULL;  // Check statvfs every 1 MB written

        if (!save_ts_path.empty()) {
            std::error_code ec;
            const std::filesystem::path p(save_ts_path);
            if (p.has_parent_path()) {
                std::filesystem::create_directories(p.parent_path(), ec);
                if (ec) {
                    err = "Failed to create directory for --save-ts '" + save_ts_path +
                          "': " + ec.message();
                    return false;
                }
                shm_check_path_ = p.parent_path().string();
            } else {
                shm_check_path_ = ".";
            }

            ts_file_ = std::fopen(save_ts_path.c_str(), "wb");
            if (ts_file_ == nullptr) {
                err = "Failed to open --save-ts file: " + save_ts_path;
                return false;
            }
            (void)std::setvbuf(ts_file_, nullptr, _IOFBF, 65536);

            if (!CheckFreeSpaceOk()) {
                stats_.shm_guard_triggered = true;
                std::cerr << "[udp_rx_app] Warning: free space below " << min_shm_free_mb_
                          << " MB at " << shm_check_path_ << "; pausing --save-ts writes.\n";
            }
        }

        if (!tee_dst.empty()) {
            std::string ip;
            uint16_t port = 0;
            if (!ParseIpPortString(tee_dst, ip, port)) {
                err = "Invalid --tee-dst (expected ip:port): " + tee_dst;
                Close();
                return false;
            }
            std::memset(&tee_addr_, 0, sizeof(tee_addr_));
            tee_addr_.sin_family = AF_INET;
            tee_addr_.sin_port = htons(port);
            (void)inet_pton(AF_INET, ip.c_str(), &tee_addr_.sin_addr);

            tee_fd_ = ::socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, 0);
            if (tee_fd_ < 0) {
                err = "Failed to open UDP tee socket for --tee-dst";
                Close();
                return false;
            }
        }
        return true;
    }

    void InspectAndForward(const uint8_t* ts_data, size_t ts_len) noexcept {
        if (ts_data == nullptr || ts_len == 0U) {
            return;
        }
        const size_t full_pkts = ts_len / kMpegTsPacketBytes;
        const size_t trailing = ts_len % kMpegTsPacketBytes;
        if (trailing != 0U) {
            ++stats_.ts_sync_errors;
        }

        for (size_t idx = 0; idx < full_pkts; ++idx) {
            const uint8_t* p = ts_data + idx * kMpegTsPacketBytes;
            ++stats_.ts_pkts_total;

            if (p[0] != 0x47U) {
                ++stats_.ts_sync_errors;
                continue;
            }
            if ((p[1] & 0x80U) != 0U) {
                ++stats_.ts_tei_errors;
            }

            const uint16_t pid = static_cast<uint16_t>(
                (static_cast<uint16_t>(p[1] & 0x1FU) << 8) | static_cast<uint16_t>(p[2]));
            if (pid == kMpegTsNullPid) {
                continue;
            }

            const bool pusi = (p[1] & 0x40U) != 0U;
            const uint8_t afc = static_cast<uint8_t>((p[3] >> 4) & 0x03U);
            const bool has_adapt = (afc & 0x02U) != 0U;
            const bool has_payload = (afc & 0x01U) != 0U;
            const uint8_t cc = static_cast<uint8_t>(p[3] & 0x0FU);

            bool discont = false;
            size_t payload_off = 4U;
            if (has_adapt) {
                const uint8_t af_len = p[4];
                if (5U + static_cast<size_t>(af_len) > kMpegTsPacketBytes) {
                    ++stats_.ts_sync_errors;
                    continue;
                }
                discont = (af_len > 0U) && ((p[5] & 0x80U) != 0U);
                payload_off = 5U + static_cast<size_t>(af_len);
            }

            PidState& ps = pid_states_[pid];
            bool cc_error_this_pkt = false;
            bool is_dup_pkt = false;

            if (has_payload) {
                if (!ps.seen) {
                    ps.seen = true;
                    ps.last_cc = cc;
                    ps.dup_count = 0U;
                    ps.cur_pid_corrupted = false;
                } else if (discont) {
                    ps.last_cc = cc;
                    ps.dup_count = 0U;
                } else if (cc == ps.last_cc && ps.dup_count == 0U) {
                    ++ps.dup_count;
                    ++stats_.ts_dup_pkts;
                    is_dup_pkt = true;
                } else {
                    const uint8_t expected = static_cast<uint8_t>((ps.last_cc + 1U) & 0x0FU);
                    if (cc != expected) {
                        ++stats_.ts_cc_errors;
                        uint32_t gap =
                            (static_cast<uint32_t>(cc) - static_cast<uint32_t>(expected)) & 0x0FU;
                        if (gap == 0U) {
                            gap = 16U;
                        }
                        stats_.ts_cc_est_lost_pkts += gap;
                        ps.cur_pid_corrupted = true;
                        ps.zero_run = 0U;
                        ps.expect_nal_header = false;
                        cc_error_this_pkt = true;
                    }
                    ps.last_cc = cc;
                    ps.dup_count = 0U;
                }

                if (pusi && !cc_error_this_pkt) {
                    ps.cur_pid_corrupted = false;
                }

                if (!is_dup_pkt && payload_off < kMpegTsPacketBytes) {
                    for (size_t i = payload_off; i < kMpegTsPacketBytes; ++i) {
                        const uint8_t b = p[i];
                        if (ps.expect_nal_header) {
                            ps.expect_nal_header = false;
                            const uint8_t nal_type = static_cast<uint8_t>(b & 0x1FU);
                            if (nal_type == 5U) {
                                ++stats_.h264_idr_seen;
                                if (ps.cur_pid_corrupted) {
                                    ++stats_.h264_idr_corrupted;
                                }
                            } else if (nal_type == 1U) {
                                ++stats_.h264_non_idr_seen;
                                if (ps.cur_pid_corrupted) {
                                    ++stats_.h264_non_idr_corrupted;
                                }
                            }
                            ps.zero_run = (b == 0x00U) ? 1U : 0U;
                            continue;
                        }
                        if (b == 0x00U) {
                            if (ps.zero_run < 3U) {
                                ++ps.zero_run;
                            }
                        } else if (b == 0x01U && ps.zero_run >= 2U) {
                            ps.expect_nal_header = true;
                            ps.zero_run = 0U;
                        } else {
                            ps.zero_run = 0U;
                        }
                    }
                }
            }
        }

        const size_t aligned_bytes = full_pkts * kMpegTsPacketBytes;
        if (ts_file_ != nullptr && !stats_.shm_guard_triggered && aligned_bytes > 0U) {
            const size_t written = std::fwrite(ts_data, 1U, aligned_bytes, ts_file_);
            bytes_written_ += written;
            if (bytes_written_ >= next_shm_check_bytes_) {
                next_shm_check_bytes_ = bytes_written_ + 1048576ULL;
                if (!CheckFreeSpaceOk()) {
                    stats_.shm_guard_triggered = true;
                    std::fflush(ts_file_);
                    std::cerr << "[udp_rx_app] Warning: free space below " << min_shm_free_mb_
                              << " MB; pausing --save-ts writes.\n";
                }
            }
        }

        if (tee_fd_ >= 0 && aligned_bytes > 0U) {
            (void)::sendto(tee_fd_, ts_data, aligned_bytes, 0,
                           reinterpret_cast<const struct sockaddr*>(&tee_addr_),
                           sizeof(tee_addr_));
        }
    }

    void Close() noexcept {
        if (ts_file_ != nullptr) {
            std::fflush(ts_file_);
            std::fclose(ts_file_);
            ts_file_ = nullptr;
        }
        if (tee_fd_ >= 0) {
            ::close(tee_fd_);
            tee_fd_ = -1;
        }
    }

    const MpegTsStats& Stats() const noexcept { return stats_; }

private:
    bool CheckFreeSpaceOk() const noexcept {
        struct statvfs svfs {};
        if (::statvfs(shm_check_path_.c_str(), &svfs) != 0) {
            return true;
        }
        const double free_mb =
            (static_cast<double>(svfs.f_bavail) * static_cast<double>(svfs.f_frsize)) /
            (1024.0 * 1024.0);
        return free_mb >= static_cast<double>(min_shm_free_mb_);
    }

    std::array<PidState, 8192> pid_states_{};
    MpegTsStats stats_{};
    std::FILE* ts_file_ = nullptr;
    std::string shm_check_path_;
    uint32_t min_shm_free_mb_ = 32U;
    uint64_t bytes_written_ = 0;
    uint64_t next_shm_check_bytes_ = 1048576ULL;
    int tee_fd_ = -1;
    struct sockaddr_in tee_addr_{};
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_MPEGTS_INSPECTOR_HPP
