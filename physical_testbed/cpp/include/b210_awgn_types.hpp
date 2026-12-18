#ifndef SDN_TESTBED_B210_AWGN_TYPES_HPP
#define SDN_TESTBED_B210_AWGN_TYPES_HPP

#include <arpa/inet.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <string>

namespace sdn_testbed::rf {

struct alignas(4) ComplexSc16 {
    int16_t i = 0;
    int16_t q = 0;
};

static_assert(sizeof(ComplexSc16) == 4, "ComplexSc16 must be packed 4 bytes (sc16)");
static_assert(alignof(ComplexSc16) >= 4, "ComplexSc16 must be at least 4-byte aligned");

enum class WaveformMode : uint8_t {
    OFF        = 0,
    CTMC       = 1,
    PERIODIC   = 2,
    CONTINUOUS = 3,
};

inline const char* WaveformModeToString(WaveformMode mode) noexcept {
    switch (mode) {
        case WaveformMode::OFF: return "off";
        case WaveformMode::CTMC: return "ctmc";
        case WaveformMode::PERIODIC: return "periodic";
        case WaveformMode::CONTINUOUS: return "continuous";
    }
    return "off";
}

inline bool ParseWaveformMode(const std::string& s, WaveformMode& out) noexcept {
    if (s == "off") {
        out = WaveformMode::OFF;
        return true;
    }
    if (s == "ctmc") {
        out = WaveformMode::CTMC;
        return true;
    }
    if (s == "periodic") {
        out = WaveformMode::PERIODIC;
        return true;
    }
    if (s == "continuous") {
        out = WaveformMode::CONTINUOUS;
        return true;
    }
    return false;
}

struct B210AppConfig {
    std::string sink_kind          = "uhd";
    std::string device_args        = "type=b200";
    std::string subdev             = "A:A";
    std::string antenna            = "TX/RX";
    std::string clock_source       = "internal";
    double      sample_rate_hz     = 48.0e6;
    double      analog_bw_hz       = 0.0;
    double      noise_bw_hz        = 18.0e6;
    double      lo_offset_hz       = 12.0e6;
    double      max_gain_db        = 89.75;
    double      pool_rms_dbfs      = -10.5;
    uint32_t    pool_log2_len      = 20U;
    uint32_t    fir_taps           = 129U;
    double      kaiser_beta        = 8.65;
    double      ramp_us            = 2.0;
    double      lookahead_ms       = 15.0;
    double      reanchor_sec       = 0.5;
    std::string ctrl_bind_ip       = "127.0.0.1";
    uint16_t    ctrl_port          = 9105U;
    uint32_t    watchdog_ms        = 0U;
    double      duration_sec       = 0.0;
    int         rt_prio            = 60;
    bool        mlock_mem          = true;
    std::string stats_csv_path     = "";
    std::string summary_json_path  = "";
    bool        quiet              = false;
    uint64_t    seed               = 0x53444E42323130ULL;
};

struct LiveNoiseParams {
    WaveformMode mode              = WaveformMode::OFF;
    uint16_t     wifi_channel      = 48U;
    double       freq_hz           = 5240.0e6;
    double       gain_db           = 0.0;
    double       rms_dbfs          = -10.5;
    double       duty_pct          = 0.0;
    double       mean_on_ms        = 3.008;  // IEEE Std 802.11-2020 Table 9-155 WMM AC_VI TXOP
    double       mean_off_ms       = 0.0;    // Auto-derived from duty_pct when <= 0
    double       period_ms         = 25.0;
    bool         muted             = false;
    uint32_t     lease_ms          = 0U;
    bool         mean_off_explicit = false;
};

struct TuneReport {
    double actual_rf_freq_hz   = 0.0;
    double actual_dsp_freq_hz  = 0.0;
    double actual_rate_hz      = 0.0;
    double actual_analog_bw_hz = 0.0;
    bool   lo_locked           = false;
};

struct B210TelemetryCounters {
    uint64_t bursts_sent          = 0;
    uint64_t samples_sent         = 0;
    uint64_t underflows           = 0;
    uint64_t late_commands        = 0;
    uint64_t seq_errors           = 0;
    uint64_t clipped_pool_samples = 0;
    uint64_t ctrl_cmds_ok         = 0;
    uint64_t ctrl_cmds_err        = 0;
    uint64_t watchdog_mutes       = 0;
    double   effective_duty_pct   = 0.0;
};

inline constexpr std::array<uint16_t, 28> kValid5GhzChannels = {
    36U, 40U, 44U, 48U, 52U, 56U, 60U, 64U,
    100U, 104U, 108U, 112U, 116U, 120U, 124U, 128U, 132U, 136U, 140U, 144U,
    149U, 153U, 157U, 161U, 165U, 169U, 173U, 177U
};

inline double WifiChannelToFreqHz(uint16_t channel) noexcept {
    if (channel >= 1U && channel <= 13U) {
        return (2407.0 + 5.0 * static_cast<double>(channel)) * 1.0e6;
    }
    if (channel == 14U) {
        return 2484.0e6;
    }
    for (uint16_t valid_ch : kValid5GhzChannels) {
        if (channel == valid_ch) {
            return (5000.0 + 5.0 * static_cast<double>(channel)) * 1.0e6;
        }
    }
    return 0.0;
}

inline uint16_t FreqHzToWifiChannel(double freq_hz) noexcept {
    if (!std::isfinite(freq_hz) || freq_hz <= 0.0) {
        return 0U;
    }
    for (uint16_t ch = 1U; ch <= 14U; ++ch) {
        if (std::abs(WifiChannelToFreqHz(ch) - freq_hz) <= 1000.0) {
            return ch;
        }
    }
    for (uint16_t ch : kValid5GhzChannels) {
        if (std::abs(WifiChannelToFreqHz(ch) - freq_hz) <= 1000.0) {
            return ch;
        }
    }
    return 0U;
}

inline double ComputeRequiredAnalogBwHz(double sample_rate_hz,
                                        double noise_bw_hz,
                                        double lo_offset_hz,
                                        double requested_analog_bw_hz = 0.0) noexcept {
    (void)sample_rate_hz;
    const double auto_bw =
        (0.5 * std::abs(noise_bw_hz) + std::abs(lo_offset_hz)) * 2.0 * 1.1;
    const double chosen = (requested_analog_bw_hz > 0.0) ? requested_analog_bw_hz : auto_bw;
    return std::clamp(chosen, 200.0e3, 56.0e6);
}

inline void ResolveCtmcTiming(LiveNoiseParams& p,
                              bool duty_supplied,
                              bool mean_off_supplied) noexcept {
    if (mean_off_supplied && p.mean_off_ms > 0.0 && (!duty_supplied || p.duty_pct <= 0.0)) {
        p.duty_pct = 100.0 * p.mean_on_ms / (p.mean_on_ms + p.mean_off_ms);
        p.mean_off_explicit = true;
        return;
    }
    if (duty_supplied && !mean_off_supplied) {
        p.mean_off_explicit = false;
        if (p.duty_pct <= 0.0) {
            p.duty_pct = 0.0;
            p.mean_off_ms = 0.0;
        } else if (p.duty_pct >= 100.0) {
            p.duty_pct = 100.0;
            p.mean_off_ms = 0.0;
        } else {
            const double d = p.duty_pct / 100.0;
            p.mean_off_ms = p.mean_on_ms * (1.0 - d) / d;
        }
        return;
    }
    if (!duty_supplied && !mean_off_supplied) {
        if (p.mean_off_explicit && p.mean_off_ms > 0.0) {
            p.duty_pct = 100.0 * p.mean_on_ms / (p.mean_on_ms + p.mean_off_ms);
        } else if (p.duty_pct > 0.0 && p.duty_pct < 100.0) {
            const double d = p.duty_pct / 100.0;
            p.mean_off_ms = p.mean_on_ms * (1.0 - d) / d;
        } else if (p.duty_pct >= 100.0) {
            p.duty_pct = 100.0;
            p.mean_off_ms = 0.0;
        } else if (p.mean_off_ms > 0.0) {
            p.duty_pct = 100.0 * p.mean_on_ms / (p.mean_on_ms + p.mean_off_ms);
            p.mean_off_explicit = true;
        } else {
            p.mean_off_ms = 0.0;
        }
        return;
    }

    // Both duty_supplied and mean_off_supplied
    if (p.duty_pct > 0.0 && p.mean_off_ms <= 0.0) {
        p.mean_off_explicit = false;
        if (p.duty_pct >= 100.0) {
            p.duty_pct = 100.0;
            p.mean_off_ms = 0.0;
        } else {
            const double d = p.duty_pct / 100.0;
            p.mean_off_ms = p.mean_on_ms * (1.0 - d) / d;
        }
    } else if (p.mean_off_ms > 0.0) {
        p.mean_off_explicit = true;
        if (p.mode == WaveformMode::CTMC) {
            p.duty_pct = 100.0 * p.mean_on_ms / (p.mean_on_ms + p.mean_off_ms);
        }
    } else {
        p.duty_pct = 0.0;
        p.mean_off_ms = 0.0;
        p.mean_off_explicit = false;
    }
}

inline bool IsWaveformActive(const LiveNoiseParams& p) noexcept {
    if (p.muted) {
        return false;
    }
    switch (p.mode) {
        case WaveformMode::OFF:
            return false;
        case WaveformMode::CONTINUOUS:
            return true;
        case WaveformMode::PERIODIC:
            return p.duty_pct > 0.0;
        case WaveformMode::CTMC:
            return (p.duty_pct > 0.0) || (p.mean_off_ms > 0.0);
    }
    return false;
}

inline double EffectiveGainDb(const B210AppConfig& cfg, const LiveNoiseParams& p) noexcept {
    return IsWaveformActive(p) ? std::clamp(p.gain_db, 0.0, cfg.max_gain_db) : 0.0;
}

inline bool ValidateB210Config(const B210AppConfig& cfg,
                               const LiveNoiseParams& initial,
                               std::string& err) {
    if (cfg.sink_kind != "uhd" && cfg.sink_kind != "mock") {
        err = "Invalid --sink (expected uhd|mock): " + cfg.sink_kind;
        return false;
    }
    if (cfg.clock_source != "internal" && cfg.clock_source != "external" &&
        cfg.clock_source != "gpsdo") {
        err = "Invalid --clock-source (expected internal|external|gpsdo): " + cfg.clock_source;
        return false;
    }
    if (!std::isfinite(cfg.sample_rate_hz) || cfg.sample_rate_hz <= 0.0) {
        err = "--sample-rate-hz must be finite and > 0";
        return false;
    }
    if (!std::isfinite(cfg.noise_bw_hz) || cfg.noise_bw_hz <= 0.0 ||
        cfg.noise_bw_hz >= 0.95 * cfg.sample_rate_hz) {
        err = "--noise-bw-hz must be in (0, 0.95 * sample_rate_hz)";
        return false;
    }
    if (!std::isfinite(cfg.lo_offset_hz)) {
        err = "--lo-offset-hz must be finite";
        return false;
    }
    if (!std::isfinite(cfg.analog_bw_hz) || cfg.analog_bw_hz < 0.0) {
        err = "--analog-bw-hz must be finite and >= 0";
        return false;
    }
    if (!std::isfinite(cfg.max_gain_db) || cfg.max_gain_db <= 0.0 || cfg.max_gain_db > 89.75) {
        err = "--max-gain-db must be in (0, 89.75]";
        return false;
    }
    if (!std::isfinite(cfg.pool_rms_dbfs) || cfg.pool_rms_dbfs < -40.0 ||
        cfg.pool_rms_dbfs > -6.0) {
        err = "pool_rms_dbfs must be in [-40.0, -6.0]";
        return false;
    }
    if (cfg.pool_log2_len < 12U || cfg.pool_log2_len > 22U) {
        err = "--pool-log2-len must be in [12, 22]";
        return false;
    }
    if (cfg.fir_taps < 17U || (cfg.fir_taps % 2U) == 0U) {
        err = "--fir-taps must be odd and >= 17";
        return false;
    }
    if (!std::isfinite(cfg.kaiser_beta) || cfg.kaiser_beta < 0.0) {
        err = "--kaiser-beta must be finite and >= 0";
        return false;
    }
    if (!std::isfinite(cfg.ramp_us) || cfg.ramp_us < 0.0) {
        err = "--ramp-us must be finite and >= 0";
        return false;
    }
    if (!std::isfinite(cfg.lookahead_ms) || cfg.lookahead_ms < 1.0 || cfg.lookahead_ms > 200.0) {
        err = "--lookahead-ms must be in [1.0, 200.0]";
        return false;
    }
    if (!std::isfinite(cfg.reanchor_sec) || cfg.reanchor_sec <= 0.0) {
        err = "reanchor_sec must be finite and > 0";
        return false;
    }
    struct in_addr bind_addr {};
    if (inet_pton(AF_INET, cfg.ctrl_bind_ip.c_str(), &bind_addr) != 1) {
        err = "Invalid IPv4 --ctrl-ip: " + cfg.ctrl_bind_ip;
        return false;
    }
    if (!std::isfinite(cfg.duration_sec) || cfg.duration_sec < 0.0) {
        err = "--duration-sec must be finite and >= 0";
        return false;
    }
    if (cfg.rt_prio < 0 || cfg.rt_prio > 99) {
        err = "--rt-prio must be in [0, 99]";
        return false;
    }
    if (!std::isfinite(initial.freq_hz) || initial.freq_hz < 70.0e6 ||
        initial.freq_hz > 6000.0e6) {
        err = "Resolved RF frequency must be in [70e6, 6000e6] Hz (invalid --channel or --freq-hz)";
        return false;
    }
    if (!std::isfinite(initial.gain_db) || initial.gain_db < 0.0 ||
        initial.gain_db > cfg.max_gain_db) {
        err = "--gain-db must be in [0.0, max_gain_db]";
        return false;
    }
    if (!std::isfinite(initial.rms_dbfs) || initial.rms_dbfs < -40.0 ||
        initial.rms_dbfs > -6.0) {
        err = "--rms-dbfs must be in [-40.0, -6.0]";
        return false;
    }
    if (!std::isfinite(initial.duty_pct) || initial.duty_pct < 0.0 ||
        initial.duty_pct > 100.0) {
        err = "--duty-pct must be in [0.0, 100.0]";
        return false;
    }
    if (!std::isfinite(initial.mean_on_ms) || initial.mean_on_ms <= 0.0) {
        err = "--mean-on-ms must be finite and > 0";
        return false;
    }
    if (!std::isfinite(initial.mean_off_ms) || initial.mean_off_ms < 0.0) {
        err = "--mean-off-ms must be finite and >= 0";
        return false;
    }
    if (!std::isfinite(initial.period_ms) || initial.period_ms < 0.1) {
        err = "--period-ms must be finite and >= 0.1";
        return false;
    }
    return true;
}

}  // namespace sdn_testbed::rf

#endif  // SDN_TESTBED_B210_AWGN_TYPES_HPP
