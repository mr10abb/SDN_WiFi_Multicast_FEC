#include <atomic>
#include <csignal>
#include <iostream>
#include <limits>
#include <string>

#include "fec_tx_engine.hpp"

namespace {

std::atomic<bool> g_stop_flag{false};

void HandleSignal(int /*signum*/) {
    g_stop_flag.store(true, std::memory_order_relaxed);
}

void PrintHelp(const char* argv0) {
    std::cout
        << "Usage: " << argv0 << " [options]\n\n"
        << "IETF FECFRAME AL-FEC Tx Labeller & Causal Pacer (Phase 2 App 3)\n\n"
        << "Options:\n"
        << "  --in-ip <IPv4>            ADU ingress bind IP (default: 127.0.0.1)\n"
        << "  --in-port <1..65535>      ADU ingress UDP port (default: 6000)\n"
        << "  --flow-id <1..65535>      Logical flow ID (default: 1)\n"
        << "  --tx-mode <mode>          static_nonsdn|n2plus_nonsdn|sdn_raw_cidr|udp_loopback_shim\n"
        << "  --sys-dst <ip:port>       Systematic destination (default: 239.192.<flow>.1:<dst-port>)\n"
        << "  --rep-dst <ip:port>       Repair destination (default: 239.192.<flow>.2:<dst-port>)\n"
        << "  --dst-port <1..65535>     Default multicast destination port (default: 5001)\n"
        << "  --iface <name|IPv4>       Outgoing multicast interface\n"
        << "  --ttl <1..255>            Multicast IP TTL (default: 8)\n"
        << "  --mcast-loop <0|1>        Kernel multicast loopback (default: 1)\n"
        << "  --dscp <0..63>            IPv4 DSCP value (default: 32 = CS4/AC_VI)\n"
        << "  --rcvbuf-bytes <int>      Ingress SO_RCVBUF/SO_RCVBUFFORCE (default: 8388608)\n"
        << "  --sndbuf-bytes <int>      Egress SO_SNDBUF/SO_SNDBUFFORCE (default: 8388608)\n"
        << "  --block-ms <uint32>       Block accumulation window ms >= 10 (default: 200)\n"
        << "  --max-k <1..56403>        Max source symbols per block (default: 400)\n"
        << "  --vbr3-sym-bytes <uint16> 0=1-pkt-per-sym, else fixed chunk T (default: 0)\n"
        << "  --vbr3-m-pack <uint16>    Packed repair symbols per packet G (default: 1)\n"
        << "  --codec <name>            auto|rs256|raptorq (default: auto)\n"
        << "  --rs-matrix <name>        rfc6865_vandermonde|cauchy (default: rfc6865_vandermonde)\n"
        << "  --static-fec-pct <double> Static redundancy % (default: 40.0)\n"
        << "  --static-repair-pkts <int> Explicit repair symbols override (-1=pct, default: -1)\n"
        << "  --r-max <uint16>          Max repair symbols in N2+/SDN modes (default: 0)\n"
        << "  --l-max <1..64>           Max hierarchical repair layers (default: 8)\n"
        << "  --layer-schedule <name>   log|unit|uniform|pow2|geometric (default: log)\n"
        << "  --sdn-mode <0|1>          SDN mode flag (default: 0)\n"
        << "  --cap-port <0..65535>     Northbound cap control UDP port (default: 9102)\n"
        << "  --cap-lease-ms <uint32>   Northbound cap lease timeout ms (default: 2000)\n"
        << "  --duration-sec <double>   Duration limit sec, 0=unlimited (default: 0.0)\n"
        << "  --max-wait-sec <double>   Idle wait abort sec, 0=unlimited (default: 0.0)\n"
        << "  --idle-exit-ms <uint32>   Exit cleanly after idle ms post-ADU (default: 0)\n"
        << "  --rt-prio <0..90>         SCHED_FIFO real-time priority (default: 0)\n"
        << "  --cpu-core <-1..127>      CPU core affinity pin (default: -1)\n"
        << "  --bind-device <on|off>    SO_BINDTODEVICE on egress sockets (default: off)\n"
        << "  --stats-csv <path|none>   Periodic CSV path (default: /dev/shm/sdn_fec_testbed/fec_tx_flow<id>.csv)\n"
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

CliRes ParseCli(int argc, char** argv, sdn_testbed::FecTxConfig& cfg, std::string& err) {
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
            std::cout << "fec_tx_labeller 2.0.0\n";
            return CliRes::EXIT_ZERO;
        } else if (a == "--quiet") {
            cfg.quiet = true;
        } else if (a == "--in-ip") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.in_ip = v;
        } else if (a == "--in-port") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.in_port)) {
                err = "Invalid --in-port";
                return CliRes::ERR;
            }
        } else if (a == "--flow-id") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.flow_id)) {
                err = "Invalid --flow-id";
                return CliRes::ERR;
            }
        } else if (a == "--tx-mode") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "static_nonsdn") cfg.tx_mode = sdn_testbed::FecTxMode::STATIC_NONSDN;
            else if (v == "n2plus_nonsdn") cfg.tx_mode = sdn_testbed::FecTxMode::N2PLUS_NONSDN;
            else if (v == "sdn_raw_cidr") cfg.tx_mode = sdn_testbed::FecTxMode::SDN_RAW_CIDR;
            else if (v == "udp_loopback_shim") cfg.tx_mode = sdn_testbed::FecTxMode::UDP_LOOPBACK_SHIM;
            else {
                err = "Invalid --tx-mode: " + v;
                return CliRes::ERR;
            }
        } else if (a == "--sys-dst") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.sys_dst = v;
        } else if (a == "--rep-dst") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.rep_dst = v;
        } else if (a == "--dst-port") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.dst_port)) {
                err = "Invalid --dst-port";
                return CliRes::ERR;
            }
        } else if (a == "--iface") {
            if (!need(i, a, v)) return CliRes::ERR;
            cfg.iface = v;
        } else if (a == "--ttl") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 255, cfg.ttl)) {
                err = "Invalid --ttl";
                return CliRes::ERR;
            }
        } else if (a == "--mcast-loop") {
            uint8_t b = 1;
            if (!need(i, a, v) || !ParseUintBounded(v, 0, 1, b)) {
                err = "Invalid --mcast-loop";
                return CliRes::ERR;
            }
            cfg.mcast_loop = (b != 0U);
        } else if (a == "--dscp") {
            if (!need(i, a, v) || !ParseUintBounded(v, 0, 63, cfg.dscp)) {
                err = "Invalid --dscp";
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
        } else if (a == "--sndbuf-bytes") {
            int64_t sb = 0;
            if (!need(i, a, v) || !ParseInt64(v, sb) || sb < 4096 ||
                sb > std::numeric_limits<int>::max()) {
                err = "Invalid --sndbuf-bytes";
                return CliRes::ERR;
            }
            cfg.sndbuf_bytes = static_cast<int>(sb);
        } else if (a == "--block-ms") {
            if (!need(i, a, v) || !ParseUintBounded(v, 10, 0xFFFFFFFFULL, cfg.block_ms)) {
                err = "Invalid --block-ms";
                return CliRes::ERR;
            }
        } else if (a == "--max-k") {
            if (!need(i, a, v) ||
                !ParseUintBounded(v, 1, sdn_testbed::kMaxFecSourceBlockK, cfg.max_k)) {
                err = "Invalid --max-k";
                return CliRes::ERR;
            }
        } else if (a == "--vbr3-sym-bytes") {
            if (!need(i, a, v) ||
                !ParseUintBounded(v, 0, sdn_testbed::kMaxFecSymbolBytes, cfg.vbr3_sym_bytes)) {
                err = "Invalid --vbr3-sym-bytes";
                return CliRes::ERR;
            }
        } else if (a == "--vbr3-m-pack") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 65535, cfg.vbr3_m_pack)) {
                err = "Invalid --vbr3-m-pack";
                return CliRes::ERR;
            }
        } else if (a == "--codec") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "auto") cfg.codec_mode = sdn_testbed::OptionBCodecMode::AUTO;
            else if (v == "rs256") cfg.codec_mode = sdn_testbed::OptionBCodecMode::HARD_RS_256;
            else if (v == "raptorq") cfg.codec_mode = sdn_testbed::OptionBCodecMode::HARD_RAPTORQ;
            else {
                err = "Invalid --codec: " + v;
                return CliRes::ERR;
            }
        } else if (a == "--rs-matrix") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "rfc6865_vandermonde") cfg.rs_matrix = sdn_testbed::RsMatrixType::RFC6865_VANDERMONDE;
            else if (v == "cauchy") cfg.rs_matrix = sdn_testbed::RsMatrixType::CAUCHY;
            else {
                err = "Invalid --rs-matrix: " + v;
                return CliRes::ERR;
            }
        } else if (a == "--static-fec-pct") {
            if (!need(i, a, v) || !ParseDouble(v, cfg.static_fec_pct)) {
                err = "Invalid --static-fec-pct";
                return CliRes::ERR;
            }
        } else if (a == "--static-repair-pkts") {
            int64_t r = -1;
            if (!need(i, a, v) || !ParseInt64(v, r) || r < -1 || r > 65535) {
                err = "Invalid --static-repair-pkts";
                return CliRes::ERR;
            }
            cfg.static_repair_pkts = static_cast<int>(r);
        } else if (a == "--r-max") {
            if (!need(i, a, v) || !ParseUintBounded(v, 0, 65535, cfg.r_max)) {
                err = "Invalid --r-max";
                return CliRes::ERR;
            }
        } else if (a == "--l-max") {
            if (!need(i, a, v) || !ParseUintBounded(v, 1, 64, cfg.l_max)) {
                err = "Invalid --l-max";
                return CliRes::ERR;
            }
        } else if (a == "--layer-schedule") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "log" || v == "geometric" || v == "compact") {
                cfg.layer_schedule = sdn_testbed::LayerScheduleMode::LOG;
            } else if (v == "unit") {
                cfg.layer_schedule = sdn_testbed::LayerScheduleMode::UNIT;
            } else if (v == "uniform" || v == "equal") {
                cfg.layer_schedule = sdn_testbed::LayerScheduleMode::UNIFORM;
            } else if (v == "pow2") {
                cfg.layer_schedule = sdn_testbed::LayerScheduleMode::POW2;
            } else {
                err = "Invalid --layer-schedule: " + v;
                return CliRes::ERR;
            }
        } else if (a == "--sdn-mode") {
            if (!need(i, a, v) || !ParseUintBounded(v, 0, 1, cfg.sdn_mode)) {
                err = "Invalid --sdn-mode";
                return CliRes::ERR;
            }
        } else if (a == "--cap-port") {
            if (!need(i, a, v) || !ParseUintBounded(v, 0, 65535, cfg.cap_port)) {
                err = "Invalid --cap-port";
                return CliRes::ERR;
            }
        } else if (a == "--cap-lease-ms") {
            if (!need(i, a, v) || !ParseUintBounded(v, 100, 0xFFFFFFFFULL, cfg.cap_lease_ms)) {
                err = "Invalid --cap-lease-ms";
                return CliRes::ERR;
            }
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
        } else if (a == "--bind-device") {
            if (!need(i, a, v)) return CliRes::ERR;
            if (v == "on") cfg.bind_device = true;
            else if (v == "off") cfg.bind_device = false;
            else {
                err = "Invalid --bind-device";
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

    sdn_testbed::FecTxConfig cfg;
    std::string err;
    const CliRes res = ParseCli(argc, argv, cfg, err);
    if (res == CliRes::EXIT_ZERO) return 0;
    if (res == CliRes::ERR) {
        std::cerr << "[fec_tx_labeller] CLI error: " << err << "\n";
        return 1;
    }

    sdn_testbed::FecTxApplication app;
    return app.Run(cfg, g_stop_flag);
}
