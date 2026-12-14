#include <atomic>
#include <csignal>
#include <iostream>
#include <limits>
#include <string>

#include "fec_rx_engine.hpp"

namespace {

std::atomic<bool> g_stop_flag{false};

void HandleSignal(int /*signum*/) {
    g_stop_flag.store(true, std::memory_order_relaxed);
}

void PrintHelp(const char* argv0) {
    std::cout
        << "Usage: " << argv0 << " [options]\n\n"
        << "IETF FECFRAME AL-FEC Rx Decoder & Uplink Telemetry Emitter (Phase 2 App 4)\n\n"
        << "Options:\n"
        << "  --listen-ip <IPv4>        Bind IP (default: 0.0.0.0)\n"
        << "  --listen-port <1..65535>  Multicast/systematic listen port (default: 5001)\n"
        << "  --rep-listen-port <0..65535> Optional separate repair port (default: 0 = shared)\n"
        << "  --sys-group <IPv4|none>   Systematic multicast group (default: 239.192.<flow>.1)\n"
        << "  --rep-group <IPv4|none>   Repair multicast group (default: 239.192.<flow>.2)\n"
        << "  --iface <name|IPv4>       Network interface for IGMP/SO_BINDTODEVICE\n"
        << "  --wifi-iface <name>       Wireless interface for RF stats / power_save off\n"
        << "  --bind-device <auto|on|off>  SO_BINDTODEVICE mode (default: auto)\n"
        << "  --rx-mode <standard|udp_loopback_shim>  Packet demux mode (default: standard)\n"
        << "  --ue-id <1..65535>        UE ID (default: 1)\n"
        << "  --ap-id <1..65535>        Associated AP ID (default: 1)\n"
        << "  --flow-id <1..65535>      Logical flow ID (default: 1)\n"
        << "  --app-ip <IPv4>           Local udp_rx_app sink IP (default: 127.0.0.1)\n"
        << "  --app-port <1..65535>     Local udp_rx_app sink port (default: 5002)\n"
        << "  --partial-decode <on|off> Enable GF(2^8) RREF / sub-block partial recovery (default: on)\n"
        << "  --decode-timeout-ms <uint32> Block deadline timeout ms >= 10 (default: 250)\n"
        << "  --vbr3-sym-bytes <uint16> 0=auto/1-pkt-per-sym, else fixed chunk T (default: 0)\n"
        << "  --feedback-mode <off|compact_et_udp|rfc3611_rtcp_xr>  Uplink feedback (default: off)\n"
        << "  --fb-ip <IPv4>            Uplink feedback collector IP (default: 127.0.0.1)\n"
        << "  --fb-port <1..65535>      Uplink feedback UDP port (default: 9100)\n"
        << "  --fb-min-ms <uint32>      Min feedback interval ms (default: 1000)\n"
        << "  --fb-max-ms <uint32>      Max heartbeat interval ms (default: 15000)\n"
        << "  --fb-dither-ms <uint32>   Random dither ms on compact diag reports (default: 100)\n"
        << "  --rcvbuf-bytes <int>      Kernel SO_RCVBUF/SO_RCVBUFFORCE (default: 8388608)\n"
        << "  --rt-prio <0..90>         SCHED_FIFO real-time priority (default: 0)\n"
        << "  --cpu-core <-1..127>      CPU core pin (default: -1)\n"
        << "  --disable-wifi-ps         Disable 802.11 power_save via iw if root\n"
        << "  --duration-sec <double>   Duration sec, 0=unlimited (default: 0.0)\n"
        << "  --max-wait-sec <double>   Abort if zero packets within N sec (default: 60.0)\n"
        << "  --idle-exit-ms <uint32>   Exit if idle for N ms post-first packet (default: 0)\n"
        << "  --stats-csv <path|none>   CSV log path (default: /dev/shm/sdn_fec_testbed/fec_rx_ue<ue>_flow<flow>.csv)\n"
        << "  --summary-json <path>     Optional final JSON summary path\n"
        << "  --interval-ms <uint32>    CSV interval ms >= 50 (default: 1000)\n"
        << "  --quiet                   Suppress stdout banner\n"
        << "  --version                 Print version and exit 0\n"
        << "  --help                    Print help and exit 0\n";
}

bool ParseUint64(const std::string& s, uint64_t& out) {
    if (s.empty() || s[0] == '-') return false;
    try {
        size_t pos = 0;
        const unsigned long long val = std::stoull(s, &pos, 10);
        if (pos != s.size()) return false;
        out = static_cast<uint64_t>(val);
        return true;
    } catch (...) {
        return false;
    }
}

bool ParseInt64(const std::string& s, int64_t& out) {
    if (s.empty()) return false;
    try {
        size_t pos = 0;
        const long long val = std::stoll(s, &pos, 10);
        if (pos != s.size()) return false;
        out = static_cast<int64_t>(val);
        return true;
    } catch (...) {
        return false;
    }
}

bool ParseDouble(const std::string& s, double& out) {
    if (s.empty()) return false;
    try {
        size_t pos = 0;
        const double val = std::stod(s, &pos);
        if (pos != s.size()) return false;
        out = val;
        return true;
    } catch (...) {
        return false;
    }
}

template <typename T>
bool ParseUintBounded(const std::string& s, uint64_t min_v, uint64_t max_v, T& out) {
    uint64_t val = 0;
    if (!ParseUint64(s, val) || val < min_v || val > max_v) return false;
    out = static_cast<T>(val);
    return true;
}

enum class CliRes { OK, EXIT_ZERO, ERR };

CliRes ParseCli(int argc, char** argv, sdn_testbed::FecRxConfig& cfg, std::string& err) {
    auto need = [&](int& idx, const std::string& flag, std::string& v) -> bool {
        if (idx + 1 >= argc) {
            err = "Missing value for " + flag;
            return false;
        }
        v = argv[++idx];
        return true;
    };

    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        std::string v;
        if (a == "--help" || a == "-h") {
            PrintHelp(argv[0]);
            return CliRes::EXIT_ZERO;
        } else if (a == "--version") {
            std::cout << "fec_rx_decoder 2.0.0\n";
            return CliRes::EXIT_ZERO;
        } else if (a == "--disable-wifi-ps") {
            cfg.disable_wifi_ps = true;
        } else if (a == "--quiet") {
            cfg.quiet = true;
        } else if (a == "--listen-ip") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.listen_ip = v;
        } else if (a == "--listen-port") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.listen_port)) {
                err = "Invalid --listen-port";
                return CliRes::ERR;
            }
        } else if (a == "--rep-listen-port") {
            if (!need(i, a, v) || !ParseUintBounded(v, 0, 65535, cfg.rep_listen_port)) {
                err = "Invalid --rep-listen-port";
                return CliRes::ERR;
            }
        } else if (a == "--sys-group") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.sys_group = v;
        } else if (a == "--rep-group") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.rep_group = v;
        } else if (a == "--iface") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.iface = v;
        } else if (a == "--wifi-iface") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.wifi_iface = v;
        } else if (a == "--bind-device") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "auto") cfg.bind_device = sdn_testbed::BindDeviceMode::AUTO;
            else if (v == "on") cfg.bind_device = sdn_testbed::BindDeviceMode::ON;
            else if (v == "off") cfg.bind_device = sdn_testbed::BindDeviceMode::OFF;
            else {
                err = "Invalid --bind-device";
                return CliRes::ERR;
            }
        } else if (a == "--rx-mode") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "standard") cfg.rx_mode = sdn_testbed::FecRxMode::STANDARD;
            else if (v == "udp_loopback_shim") cfg.rx_mode = sdn_testbed::FecRxMode::UDP_LOOPBACK_SHIM;
            else {
                err = "Invalid --rx-mode: " + v;
                return CliRes::ERR;
            }
        } else if (a == "--ue-id") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.ue_id)) {
                err = "Invalid --ue-id";
                return CliRes::ERR;
            }
        } else if (a == "--ap-id") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.ap_id)) {
                err = "Invalid --ap-id";
                return CliRes::ERR;
            }
        } else if (a == "--flow-id") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.flow_id)) {
                err = "Invalid --flow-id";
                return CliRes::ERR;
            }
        } else if (a == "--app-ip") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.app_ip = v;
        } else if (a == "--app-port") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.app_port)) {
                err = "Invalid --app-port";
                return CliRes::ERR;
            }
        } else if (a == "--partial-decode") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "on") cfg.partial_decode = true;
            else if (v == "off") cfg.partial_decode = false;
            else {
                err = "Invalid --partial-decode (expected on|off)";
                return CliRes::ERR;
            }
        } else if (a == "--decode-timeout-ms") {
            if (!need(i, a, v) || !ParseUintBounded(v, 10, 0xFFFFFFFFULL, cfg.decode_timeout_ms)) {
                err = "Invalid --decode-timeout-ms";
                return CliRes::ERR;
            }
        } else if (a == "--vbr3-sym-bytes") {
            if (!need(i, a, v) ||
                !ParseUintBounded(v, 0, sdn_testbed::kMaxFecSymbolBytes, cfg.vbr3_sym_bytes)) {
                err = "Invalid --vbr3-sym-bytes";
                return CliRes::ERR;
            }
        } else if (a == "--feedback-mode") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "off") cfg.feedback_mode = sdn_testbed::FeedbackMode::OFF;
            else if (v == "compact_et_udp") cfg.feedback_mode = sdn_testbed::FeedbackMode::COMPACT_ET_UDP;
            else if (v == "rfc3611_rtcp_xr") cfg.feedback_mode = sdn_testbed::FeedbackMode::RFC3611_RTCP_XR;
            else {
                err = "Invalid --feedback-mode: " + v;
                return CliRes::ERR;
            }
        } else if (a == "--fb-ip") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.fb_ip = v;
        } else if (a == "--fb-port") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.fb_port)) {
                err = "Invalid --fb-port";
                return CliRes::ERR;
            }
        } else if (a == "--fb-min-ms") {
            if (!need(i, a, v) || !ParseUintBounded(v, 50, 0xFFFFFFFFULL, cfg.fb_min_ms)) {
                err = "Invalid --fb-min-ms";
                return CliRes::ERR;
            }
        } else if (a == "--fb-max-ms") {
            if (!need(i, a, v) || !ParseUintBounded(v, 50, 0xFFFFFFFFULL, cfg.fb_max_ms)) {
                err = "Invalid --fb-max-ms";
                return CliRes::ERR;
            }
        } else if (a == "--fb-dither-ms") {
            if (!need(i, a, v) || !ParseUintBounded(v, 0, 0xFFFFFFFFULL, cfg.fb_dither_ms)) {
                err = "Invalid --fb-dither-ms";
                return CliRes::ERR;
            }
        } else if (a == "--rcvbuf-bytes") {
            int64_t rb = 0;
            if (!need(i, a, v) || !ParseInt64(v, rb) || rb < 4096 ||
                rb > std::numeric_limits<int>::max()) {
                err = "Invalid --rcvbuf-bytes";
                return CliRes::ERR;
            }
            cfg.rcvbuf_bytes = static_cast<int>(rb);
        } else if (a == "--rt-prio") {
            int64_t prio = 0;
            if (!need(i, a, v) || !ParseInt64(v, prio) || prio < 0 || prio > 90) {
                err = "Invalid --rt-prio";
                return CliRes::ERR;
            }
            cfg.rt_prio = static_cast<int>(prio);
        } else if (a == "--cpu-core") {
            int64_t core = -1;
            if (!need(i, a, v) || !ParseInt64(v, core) || core < -1 || core > 127) {
                err = "Invalid --cpu-core";
                return CliRes::ERR;
            }
            cfg.cpu_core = static_cast<int>(core);
        } else if (a == "--duration-sec") {
            if (!need(i, a, v) || !ParseDouble(v, cfg.duration_sec)) {
                err = "Invalid --duration-sec";
                return CliRes::ERR;
            }
        } else if (a == "--max-wait-sec") {
            if (!need(i, a, v) || !ParseDouble(v, cfg.max_wait_sec)) {
                err = "Invalid --max-wait-sec";
                return CliRes::ERR;
            }
        } else if (a == "--idle-exit-ms") {
            if (!need(i, a, v) || !ParseUintBounded(v, 0, 0xFFFFFFFFULL, cfg.idle_exit_ms)) {
                err = "Invalid --idle-exit-ms";
                return CliRes::ERR;
            }
        } else if (a == "--stats-csv") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.stats_csv = v;
        } else if (a == "--summary-json") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.summary_json = v;
        } else if (a == "--interval-ms") {
            if (!need(i, a, v) || !ParseUintBounded(v, 50, 0xFFFFFFFFULL, cfg.interval_ms)) {
                err = "Invalid --interval-ms";
                return CliRes::ERR;
            }
        } else {
            err = "Unknown argument: " + a;
            return CliRes::ERR;
        }
    }
    return CliRes::OK;
}

}  // namespace

int main(int argc, char** argv) {
    struct sigaction sa {};
    sa.sa_handler = HandleSignal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGINT, &sa, nullptr);
    sigaction(SIGTERM, &sa, nullptr);

    sdn_testbed::FecRxConfig cfg;
    std::string err;
    const CliRes res = ParseCli(argc, argv, cfg, err);
    if (res == CliRes::EXIT_ZERO) return 0;
    if (res == CliRes::ERR) {
        std::cerr << "[fec_rx_decoder] CLI error: " << err << "\n";
        return 1;
    }

    sdn_testbed::FecRxApplication app;
    return app.Run(cfg, g_stop_flag);
}
