#include <atomic>
#include <csignal>
#include <cstdlib>
#include <iostream>
#include <limits>
#include <string>

#include "udp_rx_engine.hpp"

namespace {

std::atomic<bool> g_stop_flag{false};

void HandleSignal(int /*signum*/) {
    g_stop_flag.store(true, std::memory_order_relaxed);
}

void PrintHelp(const char* argv0) {
    std::cout
        << "Usage: " << argv0 << " [options]\n\n"
        << "RFC 3550 RTP / MPEG-TS Real-Time Receiver & Telemetry Sink (Phase 1 App 2)\n\n"
        << "Options:\n"
        << "  --listen-ip <IPv4>        Local bind IP (default: 0.0.0.0)\n"
        << "  --listen-port <1..65535>  UDP port to bind (default: 5001)\n"
        << "  --multicast-group <IPv4>  Optional multicast group to join/leave\n"
        << "  --iface <name|IP>         Network interface (e.g., wlan0, ue1-eth0)\n"
        << "  --wifi-iface <name>       Wireless interface for RF stats / power_save off\n"
        << "  --bind-device <auto|on|off>  Bind socket via SO_BINDTODEVICE (default: auto)\n"
        << "  --ue-id <1..65535>        UE ID tag (default: 1)\n"
        << "  --flow-id <1..65535>      Logical flow ID tag (default: 1)\n"
        << "  --mode <auto|rtp_probe|rtp_mpegts|raw_mpegts>  Inspection mode (default: auto)\n"
        << "  --verify-body             Verify SplitMix64 PRNG payload bytes\n"
        << "  --seed <uint64>           Expected SplitMix64 seed (default: 0x123456789ABCDEF0)\n"
        << "  --expected-dscp <-1|0..63>   Expected IPv4 DSCP (-1=disabled, default: -1)\n"
        << "  --block-window-ms <uint32>   Virtual FEC block window ms >= 10 (default: 200)\n"
        << "  --rcvbuf-bytes <int>      Kernel SO_RCVBUF/SO_RCVBUFFORCE request (default: 8388608)\n"
        << "  --rt-prio <0..90>         SCHED_FIFO real-time priority (default: 0)\n"
        << "  --cpu-core <-1..127>      CPU core affinity pin (default: -1)\n"
        << "  --disable-wifi-ps         Run 'iw dev <wifi_iface> set power_save off' if root\n"
        << "  --save-ts <path>          Write stripped 188 B MPEG-TS to RAM-disk path\n"
        << "  --min-shm-free-mb <uint32>   Minimum /dev/shm free MB >= 4 (default: 32)\n"
        << "  --tee-dst <ip:port>       Optional UDP target to forward stripped TS packets\n"
        << "  --duration-sec <double>   Measurement duration sec (0=unlimited, default: 0.0)\n"
        << "  --start-on-first-pkt <0|1>   Start duration countdown on first packet (default: 1)\n"
        << "  --max-wait-sec <double>   Abort if zero packets within N sec (default: 60.0)\n"
        << "  --idle-exit-ms <uint32>   Exit if idle for N ms after first packet (default: 0)\n"
        << "  --max-packets <uint64>    Stop after receiving N packets (default: 0)\n"
        << "  --stats-csv <path|none>   Interval CSV path (default: /dev/shm/sdn_fec_testbed/udp_rx_ue<ue>_flow<flow>.csv)\n"
        << "  --summary-json <path>     Optional final JSON summary path\n"
        << "  --interval-ms <uint32>    Interval CSV & 1 Hz host diag poll ms >= 50 (default: 1000)\n"
        << "  --quiet                   Suppress stdout completion banner\n"
        << "  --version                 Print udp_rx_app 1.0.0 and exit 0\n"
        << "  --help                    Print help and exit 0\n";
}

bool ParseUint64(const std::string& s, int base, uint64_t& out) {
    if (s.empty() || s[0] == '-') {
        return false;
    }
    try {
        size_t pos = 0;
        const unsigned long long val = std::stoull(s, &pos, base);
        if (pos != s.size()) {
            return false;
        }
        out = static_cast<uint64_t>(val);
        return true;
    } catch (...) {
        return false;
    }
}

bool ParseInt64(const std::string& s, int64_t& out) {
    if (s.empty()) {
        return false;
    }
    try {
        size_t pos = 0;
        const long long val = std::stoll(s, &pos, 10);
        if (pos != s.size()) {
            return false;
        }
        out = static_cast<int64_t>(val);
        return true;
    } catch (...) {
        return false;
    }
}

bool ParseDouble(const std::string& s, double& out) {
    if (s.empty()) {
        return false;
    }
    try {
        size_t pos = 0;
        const double val = std::stod(s, &pos);
        if (pos != s.size()) {
            return false;
        }
        out = val;
        return true;
    } catch (...) {
        return false;
    }
}

template <typename T>
bool ParseUintBounded(const std::string& s, int base, uint64_t min_v, uint64_t max_v, T& out) {
    uint64_t val = 0;
    if (!ParseUint64(s, base, val) || val < min_v || val > max_v) {
        return false;
    }
    out = static_cast<T>(val);
    return true;
}

enum class CliParseResult {
    OK = 0,
    EXIT_ZERO = 1,
    ERROR = 2,
};

CliParseResult ParseCliArgs(int argc, char** argv, sdn_testbed::RxAppConfig& cfg, std::string& err) {
    auto need_value = [&](int& idx, const std::string& flag, std::string& val) -> bool {
        if (idx + 1 >= argc) {
            err = "Missing value for flag: " + flag;
            return false;
        }
        val = argv[++idx];
        return true;
    };

    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        std::string val;

        if (arg == "--help" || arg == "-h") {
            PrintHelp(argv[0]);
            return CliParseResult::EXIT_ZERO;
        } else if (arg == "--version") {
            std::cout << "udp_rx_app 1.0.0\n";
            return CliParseResult::EXIT_ZERO;
        } else if (arg == "--verify-body") {
            cfg.verify_body = true;
        } else if (arg == "--disable-wifi-ps") {
            cfg.disable_wifi_ps = true;
        } else if (arg == "--quiet") {
            cfg.quiet = true;
        } else if (arg == "--listen-ip") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.listen_ip = val;
        } else if (arg == "--listen-port") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 1, 65535, cfg.listen_port)) {
                err = "Invalid --listen-port (expected 1..65535)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--multicast-group") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.multicast_group = val;
        } else if (arg == "--iface") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.iface = val;
        } else if (arg == "--wifi-iface") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.wifi_iface = val;
        } else if (arg == "--bind-device") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            if (val == "auto") cfg.bind_device = sdn_testbed::BindDeviceMode::AUTO;
            else if (val == "on") cfg.bind_device = sdn_testbed::BindDeviceMode::ON;
            else if (val == "off") cfg.bind_device = sdn_testbed::BindDeviceMode::OFF;
            else {
                err = "Invalid --bind-device (expected auto|on|off): " + val;
                return CliParseResult::ERROR;
            }
        } else if (arg == "--ue-id") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 1, 65535, cfg.ue_id)) {
                err = "Invalid --ue-id (expected 1..65535)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--flow-id") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 1, 65535, cfg.flow_id)) {
                err = "Invalid --flow-id (expected 1..65535)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--mode") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            if (val == "auto") cfg.mode = sdn_testbed::PayloadDetectMode::AUTO;
            else if (val == "rtp_probe") cfg.mode = sdn_testbed::PayloadDetectMode::RTP_PROBE;
            else if (val == "rtp_mpegts") cfg.mode = sdn_testbed::PayloadDetectMode::RTP_MPEGTS;
            else if (val == "raw_mpegts") cfg.mode = sdn_testbed::PayloadDetectMode::RAW_MPEGTS;
            else {
                err = "Invalid --mode (expected auto|rtp_probe|rtp_mpegts|raw_mpegts): " + val;
                return CliParseResult::ERROR;
            }
        } else if (arg == "--seed") {
            if (!need_value(i, arg, val) || !ParseUint64(val, 0, cfg.prng_seed)) {
                err = "Invalid --seed";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--expected-dscp") {
            int64_t dscp = 0;
            if (!need_value(i, arg, val) || !ParseInt64(val, dscp) || dscp < -1 || dscp > 63) {
                err = "Invalid --expected-dscp (expected -1 or 0..63)";
                return CliParseResult::ERROR;
            }
            cfg.expected_dscp = static_cast<int>(dscp);
        } else if (arg == "--block-window-ms") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 10, 0xFFFFFFFFULL, cfg.block_window_ms)) {
                err = "Invalid --block-window-ms (expected >= 10)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--rcvbuf-bytes") {
            int64_t rb = 0;
            if (!need_value(i, arg, val) || !ParseInt64(val, rb) ||
                rb < 4096 || rb > std::numeric_limits<int>::max()) {
                err = "Invalid --rcvbuf-bytes (expected >= 4096)";
                return CliParseResult::ERROR;
            }
            cfg.rcvbuf_bytes = static_cast<int>(rb);
        } else if (arg == "--rt-prio") {
            int64_t prio = 0;
            if (!need_value(i, arg, val) || !ParseInt64(val, prio) || prio < 0 || prio > 90) {
                err = "Invalid --rt-prio (expected 0..90)";
                return CliParseResult::ERROR;
            }
            cfg.rt_prio = static_cast<int>(prio);
        } else if (arg == "--cpu-core") {
            int64_t core = -1;
            if (!need_value(i, arg, val) || !ParseInt64(val, core) || core < -1 || core > 127) {
                err = "Invalid --cpu-core (expected -1..127)";
                return CliParseResult::ERROR;
            }
            cfg.cpu_core = static_cast<int>(core);
        } else if (arg == "--save-ts") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.save_ts = val;
        } else if (arg == "--min-shm-free-mb") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 4, 0xFFFFFFFFULL, cfg.min_shm_free_mb)) {
                err = "Invalid --min-shm-free-mb (expected >= 4)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--tee-dst") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.tee_dst = val;
        } else if (arg == "--duration-sec") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.duration_sec)) {
                err = "Invalid --duration-sec";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--start-on-first-pkt") {
            uint8_t b = 1;
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 0, 1, b)) {
                err = "Invalid --start-on-first-pkt (expected 0|1)";
                return CliParseResult::ERROR;
            }
            cfg.start_on_first_pkt = (b != 0U);
        } else if (arg == "--max-wait-sec") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.max_wait_sec)) {
                err = "Invalid --max-wait-sec";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--idle-exit-ms") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 0, 0xFFFFFFFFULL, cfg.idle_exit_ms)) {
                err = "Invalid --idle-exit-ms";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--max-packets") {
            if (!need_value(i, arg, val) || !ParseUint64(val, 10, cfg.max_packets)) {
                err = "Invalid --max-packets";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--stats-csv") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.stats_csv = val;
        } else if (arg == "--summary-json") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.summary_json = val;
        } else if (arg == "--interval-ms") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 50, 0xFFFFFFFFULL, cfg.interval_ms)) {
                err = "Invalid --interval-ms (expected >= 50)";
                return CliParseResult::ERROR;
            }
        } else {
            err = "Unknown argument: " + arg;
            return CliParseResult::ERROR;
        }
    }

    return CliParseResult::OK;
}

}  // namespace

int main(int argc, char** argv) {
    struct sigaction sa {};
    sa.sa_handler = HandleSignal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGINT, &sa, nullptr);
    sigaction(SIGTERM, &sa, nullptr);

    sdn_testbed::RxAppConfig cfg;
    std::string err;
    const CliParseResult res = ParseCliArgs(argc, argv, cfg, err);
    if (res == CliParseResult::EXIT_ZERO) {
        return 0;
    }
    if (res == CliParseResult::ERROR) {
        std::cerr << "[udp_rx_app] CLI error: " << err << "\n";
        return 1;
    }

    sdn_testbed::UdpRxApplication app;
    return app.Run(cfg, g_stop_flag);
}
