#include <atomic>
#include <csignal>
#include <cstdlib>
#include <iostream>
#include <limits>
#include <string>

#include "udp_tx_engine.hpp"

namespace {

std::atomic<bool> g_stop_flag{false};

void HandleSignal(int /*signum*/) {
    g_stop_flag.store(true, std::memory_order_relaxed);
}

void PrintHelp(const char* argv0) {
    std::cout
        << "Usage: " << argv0 << " [options]\n\n"
        << "RFC 3550 RTP Real-Time Traffic Generator (Phase 1 App 1)\n\n"
        << "Options:\n"
        << "  --dst-ip <IPv4>           Target multicast/unicast IPv4 (default: 239.192.1.1)\n"
        << "  --dst-port <1..65535>     Target UDP port (default: 5001)\n"
        << "  --flow-id <1..65535>      Logical flow ID (default: 1)\n"
        << "  --ssrc <uint32>           Explicit RTP SSRC override (default: 0x53440000|flow_id)\n"
        << "  --profile <name>          cbr|vbr_video|digital_twin|trace (default: cbr)\n"
        << "  --rate-mbps <double>      Target bitrate Mbps for CBR/VBR_VIDEO (default: 4.0)\n"
        << "  --rate-mode <udp|ipv4>    Rate accounting mode (default: udp)\n"
        << "  --pps <double>            Explicit packets/sec override for CBR (default: 0)\n"
        << "  --pkt-bytes <uint16>      UDP payload bytes per packet for CBR (default: 1316)\n"
        << "  --max-payload <uint16>    Max UDP fragment bytes (default: 1316)\n"
        << "  --fps <double>            Video frame rate for VBR_VIDEO (default: 30.0)\n"
        << "  --gop <uint32>            Frames per GOP for VBR_VIDEO (default: 30)\n"
        << "  --iframe-ratio <double>   I-frame / mean P-frame ratio (default: 4.0)\n"
        << "  --pframe-jitter <double>  Uniform P-frame jitter in [0, 0.9] (default: 0.25)\n"
        << "  --frame-pacing <double>   Intra-frame pacing span in [0, 0.95] (default: 0.70)\n"
        << "  --update-hz <double>      Telemetry update Hz for DIGITAL_TWIN (default: 100.0)\n"
        << "  --min-bytes <uint16>      Min regular update bytes (default: 48)\n"
        << "  --max-bytes <uint16>      Max regular update bytes (default: 320)\n"
        << "  --snapshot-every <uint32> Full-state snapshot period (default: 50)\n"
        << "  --snapshot-bytes <uint16> Full-state snapshot size (default: 1200)\n"
        << "  --trace-csv <path>        Input trace CSV path for TRACE profile\n"
        << "  --loop-trace              Loop trace CSV until duration/max-packets ends\n"
        << "  --rtp-ext <on|off>        36 B SD extension vs 12 B bare RTP (default: on)\n"
        << "  --rtp-pt <-1|0..127>      Override RTP payload type (default: -1 auto)\n"
        << "  --no-crc                  Disable per-packet CRC-32 in 36 B extension\n"
        << "  --clock <monotonic|realtime>  Timestamp clock source (default: monotonic)\n"
        << "  --seed <uint64>           PRNG seed (default: 0x123456789ABCDEF0)\n"
        << "  --duration-sec <double>   Duration seconds, 0=unlimited (default: 30.0)\n"
        << "  --max-packets <uint64>    Max packets, 0=unlimited (default: 0)\n"
        << "  --max-catchup-ms <uint64> Anti-burst pacing clamp ms (default: 50)\n"
        << "  --iface <name|IPv4>       Outgoing multicast interface (IP_MULTICAST_IF)\n"
        << "  --ttl <1..255>            Multicast IP TTL (default: 8)\n"
        << "  --mcast-loop <0|1>        Multicast loopback (default: 1)\n"
        << "  --dscp <0..63>            IPv4 DSCP value (default: 0)\n"
        << "  --sndbuf-bytes <int>      Socket SO_SNDBUF/SO_SNDBUFFORCE request (default: 4194304)\n"
        << "  --rt-prio <0..90>         SCHED_FIFO real-time priority (default: 0)\n"
        << "  --cpu-core <-1..127>      CPU core affinity pin (default: -1)\n"
        << "  --bind-device <on|off>    Bind socket via SO_BINDTODEVICE (default: off)\n"
        << "  --stats-csv <path|none>   Periodic CSV path (default: /dev/shm/sdn_fec_testbed/udp_tx_flow<id>.csv)\n"
        << "  --summary-json <path>     Optional final JSON summary path\n"
        << "  --interval-ms <uint32>    CSV flush interval ms >= 50 (default: 1000)\n"
        << "  --quiet                   Suppress stdout completion banner\n"
        << "  --version                 Print version and exit 0\n"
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

CliParseResult ParseCliArgs(int argc, char** argv, sdn_testbed::TxAppConfig& cfg, std::string& err) {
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
            std::cout << "udp_tx_app 1.0.0\n";
            return CliParseResult::EXIT_ZERO;
        } else if (arg == "--loop-trace") {
            cfg.loop_trace = true;
        } else if (arg == "--no-crc") {
            cfg.enable_crc32 = false;
        } else if (arg == "--quiet") {
            cfg.quiet = true;
        } else if (arg == "--dst-ip") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.dst_ip = val;
        } else if (arg == "--dst-port") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 1, 65535, cfg.dst_port)) {
                err = "Invalid --dst-port (expected 1..65535)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--flow-id") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 1, 65535, cfg.flow_id)) {
                err = "Invalid --flow-id (expected 1..65535)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--ssrc") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 0, 0, 0xFFFFFFFFULL, cfg.ssrc)) {
                err = "Invalid --ssrc (expected uint32)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--profile") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            if (val == "cbr") cfg.profile = sdn_testbed::TrafficProfile::CBR;
            else if (val == "vbr_video") cfg.profile = sdn_testbed::TrafficProfile::VBR_VIDEO;
            else if (val == "digital_twin") cfg.profile = sdn_testbed::TrafficProfile::DIGITAL_TWIN;
            else if (val == "trace") cfg.profile = sdn_testbed::TrafficProfile::CSV_TRACE;
            else {
                err = "Invalid --profile: " + val;
                return CliParseResult::ERROR;
            }
        } else if (arg == "--rate-mbps") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.rate_mbps)) {
                err = "Invalid --rate-mbps";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--rate-mode") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            if (val == "udp") cfg.rate_mode = sdn_testbed::RateAccountingMode::UDP_PAYLOAD;
            else if (val == "ipv4") cfg.rate_mode = sdn_testbed::RateAccountingMode::IPV4_WIRE;
            else {
                err = "Invalid --rate-mode (expected udp|ipv4): " + val;
                return CliParseResult::ERROR;
            }
        } else if (arg == "--pps") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.pps)) {
                err = "Invalid --pps";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--pkt-bytes") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 0, 65507, cfg.pkt_bytes)) {
                err = "Invalid --pkt-bytes";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--max-payload") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 0, 65507, cfg.max_payload)) {
                err = "Invalid --max-payload";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--fps") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.fps)) {
                err = "Invalid --fps";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--gop") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 1, 0xFFFFFFFFULL, cfg.gop)) {
                err = "Invalid --gop";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--iframe-ratio") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.iframe_ratio)) {
                err = "Invalid --iframe-ratio";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--pframe-jitter") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.pframe_jitter)) {
                err = "Invalid --pframe-jitter";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--frame-pacing") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.frame_pacing_span)) {
                err = "Invalid --frame-pacing";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--update-hz") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.update_hz)) {
                err = "Invalid --update-hz";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--min-bytes") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 0, 65507, cfg.min_bytes)) {
                err = "Invalid --min-bytes";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--max-bytes") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 0, 65507, cfg.max_bytes)) {
                err = "Invalid --max-bytes";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--snapshot-every") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 1, 0xFFFFFFFFULL, cfg.snapshot_every)) {
                err = "Invalid --snapshot-every";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--snapshot-bytes") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 0, 65507, cfg.snapshot_bytes)) {
                err = "Invalid --snapshot-bytes";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--trace-csv") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.trace_csv = val;
        } else if (arg == "--rtp-ext") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            if (val == "on") cfg.rtp_ext = true;
            else if (val == "off") cfg.rtp_ext = false;
            else {
                err = "Invalid --rtp-ext (expected on|off): " + val;
                return CliParseResult::ERROR;
            }
        } else if (arg == "--rtp-pt") {
            int64_t pt = 0;
            if (!need_value(i, arg, val) || !ParseInt64(val, pt) || pt < -1 || pt > 127) {
                err = "Invalid --rtp-pt (expected -1 or 0..127)";
                return CliParseResult::ERROR;
            }
            cfg.rtp_pt = static_cast<int>(pt);
        } else if (arg == "--clock") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            if (val == "monotonic") cfg.clock_source = sdn_testbed::ClockSource::MONOTONIC;
            else if (val == "realtime") cfg.clock_source = sdn_testbed::ClockSource::REALTIME;
            else {
                err = "Invalid --clock (expected monotonic|realtime): " + val;
                return CliParseResult::ERROR;
            }
        } else if (arg == "--seed") {
            if (!need_value(i, arg, val) || !ParseUint64(val, 0, cfg.prng_seed)) {
                err = "Invalid --seed";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--duration-sec") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.duration_sec)) {
                err = "Invalid --duration-sec";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--max-packets") {
            if (!need_value(i, arg, val) || !ParseUint64(val, 10, cfg.max_packets)) {
                err = "Invalid --max-packets";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--max-catchup-ms") {
            if (!need_value(i, arg, val) || !ParseUint64(val, 10, cfg.max_catchup_ms)) {
                err = "Invalid --max-catchup-ms";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--iface") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.iface = val;
        } else if (arg == "--ttl") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 1, 255, cfg.ttl)) {
                err = "Invalid --ttl (expected 1..255)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--mcast-loop") {
            uint8_t loop_v = 1;
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 0, 1, loop_v)) {
                err = "Invalid --mcast-loop (expected 0|1)";
                return CliParseResult::ERROR;
            }
            cfg.mcast_loop = (loop_v != 0U);
        } else if (arg == "--dscp") {
            if (!need_value(i, arg, val) || !ParseUintBounded(val, 10, 0, 63, cfg.dscp)) {
                err = "Invalid --dscp (expected 0..63)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--sndbuf-bytes") {
            int64_t sb = 0;
            if (!need_value(i, arg, val) || !ParseInt64(val, sb) ||
                sb < 4096 || sb > std::numeric_limits<int>::max()) {
                err = "Invalid --sndbuf-bytes";
                return CliParseResult::ERROR;
            }
            cfg.sndbuf_bytes = static_cast<int>(sb);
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
        } else if (arg == "--bind-device") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            if (val == "on") cfg.bind_device = true;
            else if (val == "off") cfg.bind_device = false;
            else {
                err = "Invalid --bind-device (expected on|off): " + val;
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

    sdn_testbed::TxAppConfig cfg;
    std::string err;
    const CliParseResult res = ParseCliArgs(argc, argv, cfg, err);
    if (res == CliParseResult::EXIT_ZERO) {
        return 0;
    }
    if (res == CliParseResult::ERROR) {
        std::cerr << "[udp_tx_app] CLI error: " << err << "\n";
        return 1;
    }

    sdn_testbed::UdpTxApplication app;
    return app.Run(cfg, g_stop_flag);
}
