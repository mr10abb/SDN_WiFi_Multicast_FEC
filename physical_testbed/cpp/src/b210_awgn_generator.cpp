#include <sys/mman.h>

#include <atomic>
#include <cerrno>
#include <csignal>
#include <cstdint>
#include <cstring>
#include <iomanip>
#include <iostream>
#include <limits>
#include <memory>
#include <string>

#include "b210_awgn_engine.hpp"
#include "b210_awgn_types.hpp"
#include "b210_radio_sink.hpp"

namespace {

using sdn_testbed::rf::B210AppConfig;
using sdn_testbed::rf::B210AwgnEngine;
using sdn_testbed::rf::B210TelemetryCounters;
using sdn_testbed::rf::ComputeRequiredAnalogBwHz;
using sdn_testbed::rf::FreqHzToWifiChannel;
using sdn_testbed::rf::IB210RadioSink;
using sdn_testbed::rf::LiveNoiseParams;
using sdn_testbed::rf::MakeUhdB210RadioSink;
using sdn_testbed::rf::MockB210RadioSink;
using sdn_testbed::rf::ParseWaveformMode;
using sdn_testbed::rf::ResolveCtmcTiming;
using sdn_testbed::rf::TuneReport;
using sdn_testbed::rf::ValidateB210Config;
using sdn_testbed::rf::WaveformModeToString;
using sdn_testbed::rf::WifiChannelToFreqHz;

std::atomic<bool> g_stop_requested{false};

void HandleSignal(int /*signum*/) {
    g_stop_requested.store(true, std::memory_order_release);
}

void PrintHelp(const char* argv0) {
    std::cout
        << "Usage: " << argv0 << " [options]\n\n"
        << "USRP B210 Programmable IEEE 802.11 Band-Limited AWGN / CTMC Generator\n\n"
        << "Options:\n"
        << "  --sink <uhd|mock>             Radio sink backend (default: uhd)\n"
        << "  --mock-uhd                    Alias for --sink mock\n"
        << "  --args <str>                  UHD device args (default: type=b200)\n"
        << "  --subdev <str>                UHD TX subdevice spec (default: A:A)\n"
        << "  --antenna <str>               UHD TX antenna (default: TX/RX)\n"
        << "  --clock-source <str>          internal | external | gpsdo (default: internal)\n"
        << "  --channel <uint16>            IEEE 802.11 2.4/5 GHz channel (default: 48)\n"
        << "  --freq-hz <double>            Center freq Hz override; 0=from channel (default: 0.0)\n"
        << "  --sample-rate-hz <double>     Complex baseband sample rate Hz (default: 48000000.0)\n"
        << "  --noise-bw-hz <double>        Kaiser-FIR noise bandwidth Hz (default: 18000000.0)\n"
        << "  --lo-offset-hz <double>       AD9361 out-of-band LO offset Hz (default: 12000000.0)\n"
        << "  --analog-bw-hz <double>       TX analog LPF Hz; 0=auto (default: 0.0)\n"
        << "  --mode <off|ctmc|periodic|continuous>\n"
        << "                                Startup waveform mode (default: off)\n"
        << "  --gain-db <double>            Startup TX gain dB (default: 0.0)\n"
        << "  --max-gain-db <double>        Hardware TX gain ceiling dB (default: 89.75)\n"
        << "  --rms-dbfs <double>           Baseband RMS dBFS [-40.0, -6.0] (default: -10.5)\n"
        << "  --duty-pct <double>           Target duty cycle % [0.0, 100.0] (default: 0.0)\n"
        << "  --mean-on-ms <double>         CTMC exponential mean ON ms (default: 3.008)\n"
        << "  --mean-off-ms <double>        CTMC mean OFF ms; <=0 auto from duty (default: 0.0)\n"
        << "  --period-ms <double>          PERIODIC cycle period ms (default: 25.0)\n"
        << "  --ramp-us <double>            Hann SOB/EOB edge taper us (default: 2.0)\n"
        << "  --fir-taps <uint32>           Odd Kaiser FIR tap count (default: 129)\n"
        << "  --kaiser-beta <double>        Kaiser beta parameter (default: 8.65)\n"
        << "  --pool-log2-len <uint32>      Circular pool log2 length (default: 20)\n"
        << "  --lookahead-ms <double>       FPGA timed-burst lookahead ms (default: 15.0)\n"
        << "  --ctrl-ip <ipv4>              UDP JSON control bind IP (default: 127.0.0.1)\n"
        << "  --ctrl-port <uint16>          UDP JSON control port (default: 9105)\n"
        << "  --watchdog-ms <uint32>        Dead-man lease timeout ms (default: 0)\n"
        << "  --duration-sec <double>       Run duration s; 0=until signal/stop (default: 0.0)\n"
        << "  --rt-prio <int>               SCHED_FIFO priority; 0=off (default: 60)\n"
        << "  --no-mlock                    Disable mlockall(MCL_CURRENT | MCL_FUTURE)\n"
        << "  --seed <uint64>               PRNG seed (default: 0x53444E42323130)\n"
        << "  --stats-csv <path>            Optional 1 Hz CSV telemetry path (default: \"\")\n"
        << "  --summary-json <path>         Optional final JSON summary path (default: \"\")\n"
        << "  --quiet                       Suppress stdout status messages\n"
        << "  -h, --help                    Print help and exit 0\n";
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
        if (pos != s.size() || !std::isfinite(val)) {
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

CliParseResult ParseCliArgs(int argc,
                            char** argv,
                            B210AppConfig& cfg,
                            LiveNoiseParams& initial,
                            std::string& err) {
    auto need_value = [&](int& idx, const std::string& flag, std::string& val) -> bool {
        if (idx + 1 >= argc) {
            err = "Missing value for flag: " + flag;
            return false;
        }
        val = argv[++idx];
        return true;
    };

    bool freq_supplied = false;
    double explicit_freq_hz = 0.0;
    bool channel_supplied = false;
    bool duty_supplied = false;
    bool mean_off_supplied = false;

    // Reset freq_hz to 0 so channel resolution applies unless --freq-hz > 0 is passed
    initial.freq_hz = 0.0;

    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        std::string val;

        if (arg == "-h" || arg == "--help") {
            PrintHelp(argv[0]);
            return CliParseResult::EXIT_ZERO;
        } else if (arg == "--mock-uhd") {
            cfg.sink_kind = "mock";
        } else if (arg == "--no-mlock") {
            cfg.mlock_mem = false;
        } else if (arg == "--quiet") {
            cfg.quiet = true;
        } else if (arg == "--sink") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.sink_kind = val;
        } else if (arg == "--args") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.device_args = val;
        } else if (arg == "--subdev") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.subdev = val;
        } else if (arg == "--antenna") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.antenna = val;
        } else if (arg == "--clock-source") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.clock_source = val;
        } else if (arg == "--channel") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 1, 65535, initial.wifi_channel)) {
                err = "Invalid --channel";
                return CliParseResult::ERROR;
            }
            channel_supplied = true;
        } else if (arg == "--freq-hz") {
            if (!need_value(i, arg, val) || !ParseDouble(val, explicit_freq_hz) ||
                explicit_freq_hz < 0.0) {
                err = "Invalid --freq-hz";
                return CliParseResult::ERROR;
            }
            freq_supplied = (explicit_freq_hz > 0.0);
        } else if (arg == "--sample-rate-hz") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.sample_rate_hz)) {
                err = "Invalid --sample-rate-hz";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--noise-bw-hz") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.noise_bw_hz)) {
                err = "Invalid --noise-bw-hz";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--lo-offset-hz") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.lo_offset_hz)) {
                err = "Invalid --lo-offset-hz";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--analog-bw-hz") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.analog_bw_hz)) {
                err = "Invalid --analog-bw-hz";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--mode") {
            if (!need_value(i, arg, val) || !ParseWaveformMode(val, initial.mode)) {
                err = "Invalid --mode (expected off|ctmc|periodic|continuous)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--gain-db") {
            if (!need_value(i, arg, val) || !ParseDouble(val, initial.gain_db)) {
                err = "Invalid --gain-db";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--max-gain-db") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.max_gain_db)) {
                err = "Invalid --max-gain-db";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--rms-dbfs") {
            if (!need_value(i, arg, val) || !ParseDouble(val, initial.rms_dbfs)) {
                err = "Invalid --rms-dbfs";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--duty-pct") {
            if (!need_value(i, arg, val) || !ParseDouble(val, initial.duty_pct)) {
                err = "Invalid --duty-pct";
                return CliParseResult::ERROR;
            }
            duty_supplied = true;
        } else if (arg == "--mean-on-ms") {
            if (!need_value(i, arg, val) || !ParseDouble(val, initial.mean_on_ms)) {
                err = "Invalid --mean-on-ms";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--mean-off-ms") {
            if (!need_value(i, arg, val) || !ParseDouble(val, initial.mean_off_ms)) {
                err = "Invalid --mean-off-ms";
                return CliParseResult::ERROR;
            }
            mean_off_supplied = true;
        } else if (arg == "--period-ms") {
            if (!need_value(i, arg, val) || !ParseDouble(val, initial.period_ms)) {
                err = "Invalid --period-ms";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--ramp-us") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.ramp_us)) {
                err = "Invalid --ramp-us";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--fir-taps") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 1, 65535, cfg.fir_taps)) {
                err = "Invalid --fir-taps";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--kaiser-beta") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.kaiser_beta)) {
                err = "Invalid --kaiser-beta";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--pool-log2-len") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 1, 30, cfg.pool_log2_len)) {
                err = "Invalid --pool-log2-len";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--lookahead-ms") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.lookahead_ms)) {
                err = "Invalid --lookahead-ms";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--ctrl-ip") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.ctrl_bind_ip = val;
        } else if (arg == "--ctrl-port") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 0, 65535, cfg.ctrl_port)) {
                err = "Invalid --ctrl-port (expected 0..65535)";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--watchdog-ms") {
            if (!need_value(i, arg, val) ||
                !ParseUintBounded(val, 10, 0, 0xFFFFFFFFULL, cfg.watchdog_ms)) {
                err = "Invalid --watchdog-ms";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--duration-sec") {
            if (!need_value(i, arg, val) || !ParseDouble(val, cfg.duration_sec)) {
                err = "Invalid --duration-sec";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--rt-prio") {
            int64_t prio = 0;
            if (!need_value(i, arg, val) || !ParseInt64(val, prio) || prio < 0 || prio > 99) {
                err = "Invalid --rt-prio (expected 0..99)";
                return CliParseResult::ERROR;
            }
            cfg.rt_prio = static_cast<int>(prio);
        } else if (arg == "--seed") {
            if (!need_value(i, arg, val) || !ParseUint64(val, 0, cfg.seed)) {
                err = "Invalid --seed";
                return CliParseResult::ERROR;
            }
        } else if (arg == "--stats-csv") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.stats_csv_path = val;
        } else if (arg == "--summary-json") {
            if (!need_value(i, arg, val)) return CliParseResult::ERROR;
            cfg.summary_json_path = val;
        } else {
            err = "Unknown option: " + arg;
            return CliParseResult::ERROR;
        }
    }

    if (freq_supplied) {
        initial.freq_hz = explicit_freq_hz;
        if (!channel_supplied) {
            initial.wifi_channel = FreqHzToWifiChannel(explicit_freq_hz);
        }
    } else {
        initial.freq_hz = WifiChannelToFreqHz(initial.wifi_channel);
        if (initial.freq_hz <= 0.0) {
            err = "Unsupported Wi-Fi channel: " + std::to_string(initial.wifi_channel);
            return CliParseResult::ERROR;
        }
    }

    ResolveCtmcTiming(initial, duty_supplied, mean_off_supplied);

    if (!ValidateB210Config(cfg, initial, err)) {
        return CliParseResult::ERROR;
    }

    return CliParseResult::OK;
}

}  // namespace

int main(int argc, char** argv) {
    B210AppConfig cfg{};
    LiveNoiseParams initial{};
    std::string err;

    const CliParseResult parse_res = ParseCliArgs(argc, argv, cfg, initial, err);
    if (parse_res == CliParseResult::EXIT_ZERO) {
        return 0;
    }
    if (parse_res == CliParseResult::ERROR) {
        std::cerr << "[b210_awgn_generator] Error: " << err << "\n";
        return 2;
    }

    struct sigaction sa {};
    sa.sa_handler = HandleSignal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0;  // No SA_RESTART so blocking syscalls wake cleanly
    ::sigaction(SIGINT, &sa, nullptr);
    ::sigaction(SIGTERM, &sa, nullptr);

    if (cfg.mlock_mem) {
        if (::mlockall(MCL_CURRENT | MCL_FUTURE) != 0 && !cfg.quiet) {
            std::cerr << "[b210_awgn_generator] Non-fatal notice: mlockall() failed ("
                      << std::strerror(errno) << ")\n";
        }
    }

    std::unique_ptr<IB210RadioSink> sink =
        (cfg.sink_kind == "mock") ? std::make_unique<MockB210RadioSink>(false)
                                  : MakeUhdB210RadioSink();

    B210AwgnEngine engine(cfg, initial, std::move(sink));
    if (!engine.Start(err)) {
        std::cerr << "[b210_awgn_generator] Startup failed: " << err << "\n";
        return 1;
    }

    if (!cfg.quiet) {
        const TuneReport tr = engine.GetTuneReport();
        const LiveNoiseParams p = engine.ParamsSnapshot();
        std::cout << std::fixed << std::setprecision(3)
                  << "[b210_awgn_generator] Ready: sink=" << cfg.sink_kind
                  << " mode=" << WaveformModeToString(p.mode)
                  << " ch=" << p.wifi_channel
                  << " freq_mhz=" << (p.freq_hz * 1.0e-6)
                  << " lo_offset_mhz=" << (cfg.lo_offset_hz * 1.0e-6)
                  << " analog_bw_mhz=" << (tr.actual_analog_bw_hz * 1.0e-6)
                  << " fs_msps=" << (tr.actual_rate_hz * 1.0e-6)
                  << " ctrl=" << cfg.ctrl_bind_ip << ":" << engine.CtrlPort()
                  << " lo_locked=" << (tr.lo_locked ? "true" : "false")
                  << std::endl;
    }

    engine.WaitForStop(&g_stop_requested);
    engine.Stop();

    if (!cfg.quiet) {
        const B210TelemetryCounters c = engine.Telemetry();
        std::cout << std::fixed << std::setprecision(2)
                  << "[b210_awgn_generator] Stopped cleanly: bursts=" << c.bursts_sent
                  << " samples=" << c.samples_sent
                  << " eff_duty_pct=" << c.effective_duty_pct
                  << " underflows=" << c.underflows
                  << " late_cmds=" << c.late_commands
                  << " seq_errors=" << c.seq_errors
                  << " watchdog_mutes=" << c.watchdog_mutes
                  << std::endl;
    }

    return 0;
}
