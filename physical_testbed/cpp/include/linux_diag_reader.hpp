#ifndef SDN_TESTBED_LINUX_DIAG_READER_HPP
#define SDN_TESTBED_LINUX_DIAG_READER_HPP

#include <sched.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/statvfs.h>
#include <sys/timex.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cerrno>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>

namespace sdn_testbed {

struct HostDiagSnapshot {
    // Kernel NTP / Time Server Lock (adjtimex)
    bool ntp_valid = false;
    bool ntp_synced = false;
    double ntp_offset_us = 0.0;
    double ntp_est_error_us = 0.0;
    double ntp_max_error_us = 0.0;

    // Linux Wi-Fi stats (/proc/net/wireless + /sys/class/net + optional iw)
    bool wifi_stats_valid = false;
    double link_quality = 0.0;
    double rssi_dbm = 0.0;
    double noise_dbm = 0.0;
    uint64_t wifi_discard_nwid = 0;
    uint64_t wifi_discard_crypt = 0;
    uint64_t wifi_discard_frag = 0;
    uint64_t wifi_discard_retry = 0;
    uint64_t wifi_discard_misc = 0;
    uint64_t nic_rx_packets = 0;
    uint64_t nic_rx_dropped = 0;
    uint64_t nic_rx_crc_errors = 0;
    std::string bssid = "";
    uint32_t freq_mhz = 0;
    double rx_bitrate_mbps = 0.0;

    // Pi 3B+ / Host process health
    double app_cpu_pct = 0.0;
    double soc_temp_c = 0.0;
    double cpu_freq_mhz = 0.0;
    double shm_free_mb = 0.0;
};

inline bool ParseProcNetWirelessContent(const std::string& content,
                                        const std::string& iface,
                                        HostDiagSnapshot& out) {
    std::istringstream iss(content);
    std::string line;
    while (std::getline(iss, line)) {
        const size_t colon = line.find(':');
        if (colon == std::string::npos) {
            continue;
        }
        std::string name = line.substr(0, colon);
        const size_t first_ns = name.find_first_not_of(" \t");
        if (first_ns == std::string::npos) {
            continue;
        }
        name = name.substr(first_ns);
        const size_t last_ns = name.find_last_not_of(" \t");
        if (last_ns != std::string::npos) {
            name = name.substr(0, last_ns + 1U);
        }
        if (!iface.empty() && name != iface) {
            continue;
        }

        std::istringstream row_ss(line.substr(colon + 1U));
        std::string status_tok;
        std::string link_tok;
        std::string level_tok;
        std::string noise_tok;
        uint64_t nwid = 0;
        uint64_t crypt = 0;
        uint64_t frag = 0;
        uint64_t retry = 0;
        uint64_t misc = 0;
        if (!(row_ss >> status_tok >> link_tok >> level_tok >> noise_tok >>
              nwid >> crypt >> frag >> retry >> misc)) {
            continue;
        }
        try {
            out.link_quality = std::stod(link_tok);
            out.rssi_dbm = std::stod(level_tok);
            out.noise_dbm = std::stod(noise_tok);
            out.wifi_discard_nwid = nwid;
            out.wifi_discard_crypt = crypt;
            out.wifi_discard_frag = frag;
            out.wifi_discard_retry = retry;
            out.wifi_discard_misc = misc;
            out.wifi_stats_valid = true;
            return true;
        } catch (...) {
            continue;
        }
    }
    return false;
}

inline bool ParseIwLinkOutput(const std::string& output, HostDiagSnapshot& out) {
    bool parsed_any = false;
    std::istringstream iss(output);
    std::string line;
    while (std::getline(iss, line)) {
        const size_t conn_pos = line.find("Connected to ");
        if (conn_pos != std::string::npos) {
            std::istringstream ls(line.substr(conn_pos + 13U));
            std::string bssid;
            if (ls >> bssid) {
                out.bssid = bssid;
                parsed_any = true;
            }
            continue;
        }
        const size_t freq_pos = line.find("freq:");
        if (freq_pos != std::string::npos) {
            std::istringstream ls(line.substr(freq_pos + 5U));
            double f = 0.0;
            if (ls >> f && f > 0.0) {
                out.freq_mhz = static_cast<uint32_t>(f + 0.5);
                parsed_any = true;
            }
            continue;
        }
        const size_t rx_pos = line.find("rx bitrate:");
        if (rx_pos != std::string::npos) {
            std::istringstream ls(line.substr(rx_pos + 11U));
            double mbps = 0.0;
            if (ls >> mbps && mbps >= 0.0) {
                out.rx_bitrate_mbps = mbps;
                parsed_any = true;
            }
        }
    }
    return parsed_any;
}

inline bool ApplyRealtimeProcessTuning(int rt_prio, int cpu_core, std::string& notice) {
    bool all_ok = true;
    std::ostringstream msg;

    if (cpu_core >= 0) {
        if (cpu_core >= CPU_SETSIZE) {
            all_ok = false;
            msg << "cpu_core=" << cpu_core << " exceeds CPU_SETSIZE; skipped pinning. ";
        } else {
            cpu_set_t cpuset;
            CPU_ZERO(&cpuset);
            CPU_SET(cpu_core, &cpuset);
            if (sched_setaffinity(0, sizeof(cpuset), &cpuset) != 0) {
                all_ok = false;
                msg << "sched_setaffinity(core=" << cpu_core
                    << ") fallback: " << std::strerror(errno) << ". ";
            }
        }
    }

    if (rt_prio > 0) {
        struct sched_param sp {};
        sp.sched_priority = rt_prio;
        if (sched_setscheduler(0, SCHED_FIFO, &sp) != 0) {
            all_ok = false;
            msg << "sched_setscheduler(SCHED_FIFO, prio=" << rt_prio
                << ") fallback: " << std::strerror(errno) << ". ";
        } else if (mlockall(MCL_CURRENT | MCL_FUTURE) != 0) {
            all_ok = false;
            msg << "mlockall() non-fatal warning: " << std::strerror(errno) << ". ";
        }
    }

    notice = msg.str();
    return all_ok;
}

inline bool ConfigureWifiPowerSaveOff(const std::string& wifi_iface, std::string& notice) {
    if (wifi_iface.empty()) {
        notice = "No wireless interface specified for power_save off.";
        return false;
    }
    std::error_code ec;
    const std::string wireless_dir = "/sys/class/net/" + wifi_iface + "/wireless";
    if (!std::filesystem::exists(wireless_dir, ec)) {
        notice = "Interface '" + wifi_iface + "' has no wireless sysfs entry; skipping power_save off.";
        return false;
    }
    if (geteuid() != 0) {
        notice = "Unprivileged run (euid != 0); skipping 'iw dev " + wifi_iface + " set power_save off'.";
        return false;
    }

    const pid_t pid = ::fork();
    if (pid < 0) {
        notice = std::string("fork() failed for iw power_save off: ") + std::strerror(errno);
        return false;
    }
    if (pid == 0) {
        char arg0[] = "iw";
        char arg1[] = "dev";
        std::string if_copy = wifi_iface;
        char arg3[] = "set";
        char arg4[] = "power_save";
        char arg5[] = "off";
        char* const argv_exec[] = {arg0, arg1, &if_copy[0], arg3, arg4, arg5, nullptr};
        ::execvp("iw", argv_exec);
        ::_exit(127);
    }

    int status = 0;
    while (::waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) {
            notice = std::string("waitpid() failed for iw power_save off: ") + std::strerror(errno);
            return false;
        }
    }
    if (WIFEXITED(status) && WEXITSTATUS(status) == 0) {
        notice = "Disabled 802.11 power_save on " + wifi_iface + ".";
        return true;
    }
    notice = "iw dev " + wifi_iface + " set power_save off exited non-zero (fallback).";
    return false;
}

class LinuxDiagReader {
public:
    explicit LinuxDiagReader(std::string wifi_iface = "",
                             uint64_t init_mono_ns = 0)
        : wifi_iface_(std::move(wifi_iface)),
          prev_mono_ns_(init_mono_ns) {
        prev_cpu_ns_ = ReadProcessCpuNs();
    }

    HostDiagSnapshot Poll(uint64_t now_mono_ns) {
        HostDiagSnapshot snap{};

        // 1. Kernel NTP / adjtimex
        struct timex tx {};
        tx.modes = 0;
        const int ntp_state = ::adjtimex(&tx);
        if (ntp_state >= 0) {
            snap.ntp_valid = true;
            snap.ntp_synced = ((tx.status & STA_UNSYNC) == 0);
            snap.ntp_offset_us = ((tx.status & STA_NANO) != 0)
                                     ? (static_cast<double>(tx.offset) / 1000.0)
                                     : static_cast<double>(tx.offset);
            snap.ntp_est_error_us = static_cast<double>(tx.esterror);
            snap.ntp_max_error_us = static_cast<double>(tx.maxerror);
        }

        // 2. /dev/shm free space
        struct statvfs svfs {};
        if (::statvfs("/dev/shm", &svfs) == 0) {
            snap.shm_free_mb =
                (static_cast<double>(svfs.f_bavail) * static_cast<double>(svfs.f_frsize)) /
                (1024.0 * 1024.0);
        }

        // 3. Process CPU % over interval
        const uint64_t cur_cpu_ns = ReadProcessCpuNs();
        if (prev_mono_ns_ > 0 && now_mono_ns > prev_mono_ns_ && cur_cpu_ns >= prev_cpu_ns_) {
            const double wall_ns = static_cast<double>(now_mono_ns - prev_mono_ns_);
            const double cpu_ns = static_cast<double>(cur_cpu_ns - prev_cpu_ns_);
            snap.app_cpu_pct = (cpu_ns / wall_ns) * 100.0;
        }
        prev_mono_ns_ = now_mono_ns;
        prev_cpu_ns_ = cur_cpu_ns;

        // 4. SoC temperature & CPU frequency (sysfs; safe fallback if absent)
        double temp_milli = 0.0;
        if (ReadSysfsDouble("/sys/class/thermal/thermal_zone0/temp", temp_milli)) {
            snap.soc_temp_c = temp_milli / 1000.0;
        }
        double freq_khz = 0.0;
        if (ReadSysfsDouble("/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq", freq_khz)) {
            snap.cpu_freq_mhz = freq_khz / 1000.0;
        }

        // 5. Wireless & NIC statistics
        if (!wifi_iface_.empty()) {
            std::string wireless_txt;
            if (ReadWholeFile("/proc/net/wireless", wireless_txt)) {
                (void)ParseProcNetWirelessContent(wireless_txt, wifi_iface_, snap);
            }
            const std::string stats_dir = "/sys/class/net/" + wifi_iface_ + "/statistics/";
            (void)ReadSysfsUint64(stats_dir + "rx_packets", snap.nic_rx_packets);
            (void)ReadSysfsUint64(stats_dir + "rx_dropped", snap.nic_rx_dropped);
            (void)ReadSysfsUint64(stats_dir + "rx_crc_errors", snap.nic_rx_crc_errors);

            std::error_code ec;
            if (std::filesystem::exists("/sys/class/net/" + wifi_iface_ + "/wireless", ec)) {
                std::string iw_out;
                if (RunIwLink(wifi_iface_, iw_out)) {
                    (void)ParseIwLinkOutput(iw_out, snap);
                }
            }
        }

        return snap;
    }

private:
    static uint64_t ReadProcessCpuNs() noexcept {
        struct rusage ru {};
        if (::getrusage(RUSAGE_SELF, &ru) != 0) {
            return 0ULL;
        }
        const uint64_t user_ns = static_cast<uint64_t>(ru.ru_utime.tv_sec) * 1000000000ULL +
                                 static_cast<uint64_t>(ru.ru_utime.tv_usec) * 1000ULL;
        const uint64_t sys_ns = static_cast<uint64_t>(ru.ru_stime.tv_sec) * 1000000000ULL +
                                static_cast<uint64_t>(ru.ru_stime.tv_usec) * 1000ULL;
        return user_ns + sys_ns;
    }

    static bool ReadWholeFile(const std::string& path, std::string& out) {
        std::ifstream ifs(path);
        if (!ifs.is_open()) {
            return false;
        }
        std::ostringstream ss;
        ss << ifs.rdbuf();
        out = ss.str();
        return true;
    }

    static bool ReadSysfsDouble(const std::string& path, double& out) {
        std::ifstream ifs(path);
        if (!ifs.is_open()) {
            return false;
        }
        return static_cast<bool>(ifs >> out);
    }

    static bool ReadSysfsUint64(const std::string& path, uint64_t& out) {
        std::ifstream ifs(path);
        if (!ifs.is_open()) {
            return false;
        }
        return static_cast<bool>(ifs >> out);
    }

    static bool RunIwLink(const std::string& iface, std::string& out) {
        int pipefd[2]{-1, -1};
        if (::pipe(pipefd) != 0) {
            return false;
        }
        const pid_t pid = ::fork();
        if (pid < 0) {
            ::close(pipefd[0]);
            ::close(pipefd[1]);
            return false;
        }
        if (pid == 0) {
            ::close(pipefd[0]);
            ::dup2(pipefd[1], STDOUT_FILENO);
            ::close(pipefd[1]);
            char arg0[] = "iw";
            char arg1[] = "dev";
            std::string if_copy = iface;
            char arg3[] = "link";
            char* const argv_exec[] = {arg0, arg1, &if_copy[0], arg3, nullptr};
            ::execvp("iw", argv_exec);
            ::_exit(127);
        }
        ::close(pipefd[1]);
        out.clear();
        char buf[512];
        while (true) {
            const ssize_t n = ::read(pipefd[0], buf, sizeof(buf));
            if (n > 0) {
                out.append(buf, static_cast<size_t>(n));
            } else if (n == 0) {
                break;
            } else if (errno != EINTR) {
                break;
            }
        }
        ::close(pipefd[0]);
        int status = 0;
        while (::waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        return WIFEXITED(status) && WEXITSTATUS(status) == 0;
    }

    std::string wifi_iface_;
    uint64_t prev_mono_ns_ = 0;
    uint64_t prev_cpu_ns_ = 0;
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_LINUX_DIAG_READER_HPP
