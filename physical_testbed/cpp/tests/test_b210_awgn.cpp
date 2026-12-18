#include "awgn_dsp_pool.hpp"
#include "b210_awgn_engine.hpp"
#include "b210_awgn_types.hpp"
#include "b210_radio_sink.hpp"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <complex>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <numeric>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace {

using namespace sdn_testbed::rf;

#define TEST_ASSERT(cond)                                                          \
    do {                                                                           \
        if (!(cond)) {                                                             \
            std::cerr << "[FAIL] Assertion failed at " << __FILE__ << ":"          \
                      << __LINE__ << ": " << #cond << "\n";                        \
            return false;                                                          \
        }                                                                          \
    } while (0)

void Radix2Fft(std::vector<std::complex<double>>& a) {
    const size_t n = a.size();
    for (size_t i = 1U, j = 0U; i < n; ++i) {
        size_t bit = n >> 1U;
        for (; (j & bit) != 0U; bit >>= 1U) {
            j ^= bit;
        }
        j ^= bit;
        if (i < j) {
            std::swap(a[i], a[j]);
        }
    }
    for (size_t len = 2U; len <= n; len <<= 1U) {
        const double ang = -2.0 * kPi / static_cast<double>(len);
        const std::complex<double> wlen(std::cos(ang), std::sin(ang));
        for (size_t i = 0U; i < n; i += len) {
            std::complex<double> w(1.0, 0.0);
            for (size_t j = 0U; j < len / 2U; ++j) {
                const std::complex<double> u = a[i + j];
                const std::complex<double> v = a[i + j + len / 2U] * w;
                a[i + j] = u + v;
                a[i + j + len / 2U] = u - v;
                w *= wlen;
            }
        }
    }
}

std::string UdpRpc(uint16_t port, const std::string& payload) {
    const int fd = ::socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        return "";
    }
    struct timeval tv {};
    tv.tv_sec = 1;
    tv.tv_usec = 500000;
    ::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    struct sockaddr_in dst {};
    dst.sin_family = AF_INET;
    dst.sin_port = htons(port);
    ::inet_pton(AF_INET, "127.0.0.1", &dst.sin_addr);

    ::sendto(fd, payload.data(), payload.size(), 0,
             reinterpret_cast<const struct sockaddr*>(&dst), sizeof(dst));

    char buf[8192];
    const ssize_t n = ::recvfrom(fd, buf, sizeof(buf) - 1U, 0, nullptr, nullptr);
    ::close(fd);
    if (n <= 0) {
        return "";
    }
    return std::string(buf, static_cast<size_t>(n));
}

bool CheckAll28ResponseKeys(const std::map<std::string, json_lite::JsonValue>& obj) {
    static constexpr std::array<const char*, 28> kKeys = {
        "ok", "cmd", "error", "epoch_seq", "mode", "muted", "channel",
        "freq_hz", "lo_offset_hz", "analog_bw_hz", "noise_bw_hz", "sample_rate_hz",
        "gain_db", "effective_gain_db", "rms_dbfs", "duty_pct", "mean_on_ms",
        "mean_off_ms", "period_ms", "lease_ms", "bursts_sent", "samples_sent",
        "effective_duty_pct", "underflows", "late_commands", "seq_errors",
        "watchdog_mutes", "lo_locked"
    };
    for (const char* k : kKeys) {
        if (obj.find(k) == obj.end()) {
            std::cerr << "[FAIL] Missing JSON response key: " << k << "\n";
            return false;
        }
    }
    return true;
}

bool TestWifiChannelAndBwMath() {
    // 5 GHz UNII-1/2/2e/3
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(36U) - 5180.0e6) < 1.0);
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(48U) - 5240.0e6) < 1.0);
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(56U) - 5280.0e6) < 1.0);
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(100U) - 5500.0e6) < 1.0);
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(149U) - 5745.0e6) < 1.0);
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(177U) - 5885.0e6) < 1.0);

    // 2.4 GHz
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(1U) - 2412.0e6) < 1.0);
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(6U) - 2437.0e6) < 1.0);
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(11U) - 2462.0e6) < 1.0);
    TEST_ASSERT(std::abs(WifiChannelToFreqHz(14U) - 2484.0e6) < 1.0);

    // Invalid channels
    TEST_ASSERT(WifiChannelToFreqHz(0U) == 0.0);
    TEST_ASSERT(WifiChannelToFreqHz(15U) == 0.0);
    TEST_ASSERT(WifiChannelToFreqHz(49U) == 0.0);
    TEST_ASSERT(WifiChannelToFreqHz(999U) == 0.0);

    // Reverse lookup
    TEST_ASSERT(FreqHzToWifiChannel(5240.0e6) == 48U);
    TEST_ASSERT(FreqHzToWifiChannel(2484.0e6) == 14U);
    TEST_ASSERT(FreqHzToWifiChannel(5245.0e6) == 0U);

    // Analog LPF widening formula: (9e6 + 12e6) * 2 * 1.1 = 46.2e6
    TEST_ASSERT(std::abs(ComputeRequiredAnalogBwHz(48.0e6, 18.0e6, 12.0e6) - 46.2e6) < 1.0);
    TEST_ASSERT(std::abs(ComputeRequiredAnalogBwHz(48.0e6, 18.0e6, -12.0e6) - 46.2e6) < 1.0);
    TEST_ASSERT(std::abs(ComputeRequiredAnalogBwHz(48.0e6, 18.0e6, 12.0e6, 32.0e6) - 32.0e6) < 1.0);
    TEST_ASSERT(std::abs(ComputeRequiredAnalogBwHz(48.0e6, 18.0e6, 12.0e6, 50.0e3) - 200.0e3) < 1.0);
    TEST_ASSERT(std::abs(ComputeRequiredAnalogBwHz(48.0e6, 18.0e6, 12.0e6, 80.0e6) - 56.0e6) < 1.0);
    TEST_ASSERT(std::abs(ComputeRequiredAnalogBwHz(48.0e6, 18.0e6, 20.0e6) - 56.0e6) < 1.0);

    // Zero 10.0 ms legacy defaults
    const B210AppConfig cfg{};
    const LiveNoiseParams p{};
    TEST_ASSERT(std::abs(p.mean_on_ms - 3.008) < 1e-9);
    TEST_ASSERT(p.mean_off_ms == 0.0);
    TEST_ASSERT(std::abs(p.period_ms - 25.0) < 1e-9);
    TEST_ASSERT(std::abs(cfg.sample_rate_hz - 48.0e6) < 1.0);
    TEST_ASSERT(std::abs(cfg.noise_bw_hz - 18.0e6) < 1.0);
    TEST_ASSERT(std::abs(cfg.lo_offset_hz - 12.0e6) < 1.0);
    TEST_ASSERT(std::abs(cfg.lookahead_ms - 15.0) < 1e-9);
    TEST_ASSERT(std::abs(cfg.ramp_us - 2.0) < 1e-9);
    TEST_ASSERT(cfg.fir_taps == 129U);
    TEST_ASSERT(std::abs(cfg.kaiser_beta - 8.65) < 1e-9);
    TEST_ASSERT(cfg.pool_log2_len == 20U);

    return true;
}

bool TestKaiserFirAndPoolPsdAndZeroClip() {
    B210AppConfig cfg{};
    cfg.pool_log2_len = 18U;  // 262,144 samples (~3 ms build, 1023 Welch frames)
    cfg.sample_rate_hz = 48.0e6;
    cfg.noise_bw_hz = 18.0e6;
    cfg.fir_taps = 129U;
    cfg.kaiser_beta = 8.65;
    cfg.pool_rms_dbfs = -10.5;

    AwgnDspPool pool(cfg);
    TEST_ASSERT(pool.Size() == 262144U);
    TEST_ASSERT(pool.FirTaps().size() == 129U);
    TEST_ASSERT(std::abs(pool.EmpiricalPoolRmsDbfs() - (-10.5)) <= 0.25);

    // Zero wrap-around or saturation breach
    for (const ComplexSc16& s : pool.Samples()) {
        TEST_ASSERT(s.i >= -kSc16SafeClampLimit && s.i <= kSc16SafeClampLimit);
        TEST_ASSERT(s.q >= -kSc16SafeClampLimit && s.q <= kSc16SafeClampLimit);
    }

    // Verify deterministic Kaiser FIR frequency response (> 85 dB stopband)
    {
        constexpr size_t kFirFft = 4096U;
        std::vector<std::complex<double>> h_fft(kFirFft, {0.0, 0.0});
        for (size_t i = 0U; i < pool.FirTaps().size(); ++i) {
            h_fft[i] = {pool.FirTaps()[i], 0.0};
        }
        Radix2Fft(h_fft);
        double max_pb_db = -1e9;
        double min_pb_db = 1e9;
        double max_sb_db = -1e9;
        const double dc_mag = std::abs(h_fft[0]);
        for (size_t bin = 0U; bin < kFirFft; ++bin) {
            const double signed_bin =
                (bin < kFirFft / 2U) ? static_cast<double>(bin)
                                     : static_cast<double>(bin) - static_cast<double>(kFirFft);
            const double f_hz = signed_bin * cfg.sample_rate_hz / static_cast<double>(kFirFft);
            const double rel_db = 20.0 * std::log10(std::max(std::abs(h_fft[bin]) / dc_mag, 1e-12));
            if (std::abs(f_hz) <= 8.0e6) {
                max_pb_db = std::max(max_pb_db, rel_db);
                min_pb_db = std::min(min_pb_db, rel_db);
            } else if (std::abs(f_hz) >= 11.0e6) {
                max_sb_db = std::max(max_sb_db, rel_db);
            }
        }
        TEST_ASSERT((max_pb_db - min_pb_db) <= 0.1);
        TEST_ASSERT(max_sb_db <= -85.0);
    }

    // Averaged Welch PSD across quantized sc16 pool
    constexpr size_t kFft = 512U;
    constexpr size_t kHop = 256U;
    std::vector<double> win(kFft, 0.0);
    for (size_t n = 0U; n < kFft; ++n) {
        win[n] = 0.5 * (1.0 - std::cos(2.0 * kPi * static_cast<double>(n) / static_cast<double>(kFft)));
    }

    std::vector<double> psd(kFft, 0.0);
    size_t frames = 0U;
    const auto& samps = pool.Samples();
    for (size_t off = 0U; off + kFft <= samps.size(); off += kHop) {
        std::vector<std::complex<double>> frame(kFft);
        for (size_t n = 0U; n < kFft; ++n) {
            frame[n] = {static_cast<double>(samps[off + n].i) * win[n],
                        static_cast<double>(samps[off + n].q) * win[n]};
        }
        Radix2Fft(frame);
        for (size_t b = 0U; b < kFft; ++b) {
            psd[b] += std::norm(frame[b]);
        }
        ++frames;
    }
    TEST_ASSERT(frames >= 100U);

    std::vector<double> pb_vals_db;
    double max_sb_db = -1e9;
    for (size_t b = 0U; b < kFft; ++b) {
        const double db = 10.0 * std::log10(std::max(psd[b] / static_cast<double>(frames), 1e-12));
        const double signed_b =
            (b < kFft / 2U) ? static_cast<double>(b)
                            : static_cast<double>(b) - static_cast<double>(kFft);
        const double f_hz = signed_b * cfg.sample_rate_hz / static_cast<double>(kFft);
        if (std::abs(f_hz) <= 8.0e6) {
            pb_vals_db.push_back(db);
        } else if (std::abs(f_hz) >= 11.5e6) {
            max_sb_db = std::max(max_sb_db, db);
        }
    }

    const double pb_min = *std::min_element(pb_vals_db.begin(), pb_vals_db.end());
    const double pb_max = *std::max_element(pb_vals_db.begin(), pb_vals_db.end());
    const double pb_mean =
        std::accumulate(pb_vals_db.begin(), pb_vals_db.end(), 0.0) /
        static_cast<double>(pb_vals_db.size());

    TEST_ASSERT((pb_max - pb_min) <= 2.0);
    TEST_ASSERT((pb_mean - max_sb_db) >= 75.0);

    return true;
}

bool TestAvx2VsScalarScalingParity() {
    constexpr size_t kLen = 1027U;  // Non-multiple-of-8 to exercise SIMD tail
    std::vector<ComplexSc16> src(kLen);
    Xoshiro256ss rng(0x123456789ABCDEF0ULL);
    for (size_t n = 0U; n < kLen - 4U; ++n) {
        const int16_t ri = static_cast<int16_t>((static_cast<int64_t>(rng.NextU64() % 40001ULL)) - 20000);
        const int16_t rq = static_cast<int16_t>((static_cast<int64_t>(rng.NextU64() % 40001ULL)) - 20000);
        src[n] = ComplexSc16{ri, rq};
    }
    // Extremal saturation test vectors
    src[kLen - 4U] = ComplexSc16{32760, -32760};
    src[kLen - 3U] = ComplexSc16{-32760, 32760};
    src[kLen - 2U] = ComplexSc16{28000, -28000};
    src[kLen - 1U] = ComplexSc16{0, 0};

    std::vector<ComplexSc16> out_scalar(kLen);
    std::vector<ComplexSc16> out_simd(kLen);

    for (double rms_dbfs : {-10.5, -18.0, -30.0, -7.5, -6.0}) {
        const double g_lin = std::pow(10.0, (rms_dbfs - (-10.5)) / 20.0);
        ScaleSc16SliceScalar(src.data(), out_scalar.data(), kLen, g_lin);
#if defined(__AVX2__)
        ScaleSc16SliceAvx2(src.data(), out_simd.data(), kLen, g_lin);
#else
        ScaleSc16Slice(src.data(), out_simd.data(), kLen, g_lin);
#endif
        for (size_t n = 0U; n < kLen; ++n) {
            TEST_ASSERT(std::abs(static_cast<int>(out_simd[n].i) -
                                 static_cast<int>(out_scalar[n].i)) <= 1);
            TEST_ASSERT(std::abs(static_cast<int>(out_simd[n].q) -
                                 static_cast<int>(out_scalar[n].q)) <= 1);
            TEST_ASSERT(out_simd[n].i >= -kSc16SafeClampLimit &&
                        out_simd[n].i <= kSc16SafeClampLimit);
            TEST_ASSERT(out_simd[n].q >= -kSc16SafeClampLimit &&
                        out_simd[n].q <= kSc16SafeClampLimit);
        }
    }

    // Verify extremal rail saturation at -6.0 dBFS without wrap-around
    TEST_ASSERT(out_simd[kLen - 4U].i == kSc16SafeClampLimit);
    TEST_ASSERT(out_simd[kLen - 4U].q == -kSc16SafeClampLimit);
    TEST_ASSERT(out_simd[kLen - 3U].i == -kSc16SafeClampLimit);
    TEST_ASSERT(out_simd[kLen - 3U].q == kSc16SafeClampLimit);

    return true;
}

bool TestTimedBurstSobEobAndHannTaper() {
    B210AppConfig cfg{};
    cfg.sink_kind = "mock";
    cfg.pool_log2_len = 16U;
    cfg.sample_rate_hz = 48.0e6;
    cfg.ramp_us = 2.0;
    cfg.lookahead_ms = 15.0;
    cfg.quiet = true;

    LiveNoiseParams init{};
    init.mode = WaveformMode::PERIODIC;
    init.wifi_channel = 48U;
    init.freq_hz = WifiChannelToFreqHz(48U);
    init.gain_db = 40.0;
    init.duty_pct = 25.0;
    init.period_ms = 25.0;  // ON = 6.25 ms = 300,000 samples, OFF = 18.75 ms

    auto sink_up = std::make_unique<MockB210RadioSink>(false);
    MockB210RadioSink* sink = sink_up.get();

    B210AwgnEngine engine(cfg, init, std::move(sink_up));
    std::string err;
    TEST_ASSERT(engine.Start(err));

    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(1500);
    while (std::chrono::steady_clock::now() < deadline) {
        const auto cur = sink->LogicalBurstsSnapshot();
        if (cur.size() >= 4U && cur[3U].saw_eob) {
            break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    engine.Stop();

    const auto chunks = sink->ChunksSnapshot();
    const auto bursts = sink->LogicalBurstsSnapshot();
    TEST_ASSERT(bursts.size() >= 4U);

    // Zero all-zero IQ=[0,0] chunks emitted during OFF gaps
    for (const auto& c : chunks) {
        TEST_ASSERT(!c.all_zero);
        TEST_ASSERT(c.num_samples > 0U);
    }

    for (size_t i = 0U; i < 4U; ++i) {
        const auto& b = bursts[i];
        TEST_ASSERT(b.saw_sob);
        TEST_ASSERT(b.saw_eob);
        TEST_ASSERT(b.has_time_spec);
        TEST_ASSERT(b.total_samples == 300000U);
        if (i > 0U) {
            const double dt = b.time_spec_sec - bursts[i - 1U].time_spec_sec;
            TEST_ASSERT(std::abs(dt - 25.0e-3) < 1.0e-7);
        }
        if (b.samples.size() == 300000U) {
            // Check 96-sample (2.0 us) Hann SOB/EOB taper envelope
            TEST_ASSERT(std::abs(b.samples[0].i) <= 5 && std::abs(b.samples[0].q) <= 5);
            TEST_ASSERT(std::abs(b.samples.back().i) <= 5 && std::abs(b.samples.back().q) <= 5);

            auto slice_rms = [&](size_t begin, size_t end) {
                double sq = 0.0;
                for (size_t k = begin; k < end; ++k) {
                    sq += static_cast<double>(b.samples[k].i) * b.samples[k].i +
                          static_cast<double>(b.samples[k].q) * b.samples[k].q;
                }
                return std::sqrt(sq / static_cast<double>(end - begin));
            };
            const double sob_edge_rms = slice_rms(0U, 16U);
            const double eob_edge_rms = slice_rms(300000U - 16U, 300000U);
            const double interior_rms = slice_rms(96U, 2096U);
            TEST_ASSERT(interior_rms > 1000.0);
            TEST_ASSERT(sob_edge_rms < 0.1 * interior_rms);
            TEST_ASSERT(eob_edge_rms < 0.1 * interior_rms);
        }
    }

    return true;
}

bool TestCtmcExponentialStatisticsAndBijection() {
    // 1. Verify duty_pct <-> mean_off_ms bijection
    {
        LiveNoiseParams p{};
        p.mode = WaveformMode::CTMC;
        p.mean_on_ms = 3.008;
        p.duty_pct = 25.0;
        p.mean_off_ms = 0.0;
        ResolveCtmcTiming(p, true, false);
        TEST_ASSERT(std::abs(p.mean_off_ms - 9.024) < 1e-9);

        LiveNoiseParams p2{};
        p2.mode = WaveformMode::CTMC;
        p2.mean_on_ms = 3.008;
        p2.duty_pct = 0.0;
        p2.mean_off_ms = 9.024;
        ResolveCtmcTiming(p2, false, true);
        TEST_ASSERT(std::abs(p2.duty_pct - 25.0) < 1e-9);

        LiveNoiseParams p_silent{};
        p_silent.mode = WaveformMode::CTMC;
        p_silent.duty_pct = 0.0;
        p_silent.mean_off_ms = 0.0;
        ResolveCtmcTiming(p_silent, true, true);
        TEST_ASSERT(!IsWaveformActive(p_silent));

        LiveNoiseParams p_full{};
        p_full.mode = WaveformMode::CTMC;
        p_full.duty_pct = 100.0;
        p_full.mean_off_ms = 0.0;
        ResolveCtmcTiming(p_full, true, false);
        TEST_ASSERT(p_full.mean_off_ms == 0.0);
        TEST_ASSERT(IsWaveformActive(p_full));
    }

    // 2. Verify stationary CTMC startup coin flip (u_0 < d) across 48 distinct seeds
    {
        size_t immediate_starts = 0U;
        size_t delayed_starts = 0U;
        for (uint64_t s = 1ULL; s <= 48ULL; ++s) {
            B210AppConfig cfg{};
            cfg.sink_kind = "mock";
            cfg.pool_log2_len = 12U;
            cfg.lookahead_ms = 15.0;
            cfg.seed = 0x9000ULL + s * 7919ULL;
            cfg.quiet = true;

            LiveNoiseParams init{};
            init.mode = WaveformMode::CTMC;
            init.gain_db = 30.0;
            init.mean_on_ms = 3.008;
            init.duty_pct = 25.0;
            ResolveCtmcTiming(init, true, false);

            auto sink_up = std::make_unique<MockB210RadioSink>(true, 0U);
            MockB210RadioSink* sink = sink_up.get();
            B210AwgnEngine engine(cfg, init, std::move(sink_up));
            std::string err;
            TEST_ASSERT(engine.Start(err));
            const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(500);
            while (std::chrono::steady_clock::now() < deadline &&
                   sink->LogicalBurstsSnapshot().empty()) {
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
            }
            engine.Stop();
            const auto bursts = sink->LogicalBurstsSnapshot();
            TEST_ASSERT(!bursts.empty());
            if (std::abs(bursts[0].time_spec_sec - 0.015) < 1e-9) {
                ++immediate_starts;
            } else if (bursts[0].time_spec_sec > 0.015 + 5.0e-6) {
                ++delayed_starts;
            }
        }
        TEST_ASSERT(immediate_starts >= 3U);
        TEST_ASSERT(delayed_starts >= 20U);
    }

    // 3. Full 450-burst virtual-clock CTMC exponential distribution test
    {
        B210AppConfig cfg{};
        cfg.sink_kind = "mock";
        cfg.pool_log2_len = 15U;
        cfg.sample_rate_hz = 48.0e6;
        cfg.ramp_us = 2.0;
        cfg.lookahead_ms = 15.0;
        cfg.quiet = true;

        LiveNoiseParams init{};
        init.mode = WaveformMode::CTMC;
        init.gain_db = 35.0;
        init.mean_on_ms = 3.008;
        init.duty_pct = 25.0;
        ResolveCtmcTiming(init, true, false);

        auto sink_up = std::make_unique<MockB210RadioSink>(true, 0U);
        MockB210RadioSink* sink = sink_up.get();
        B210AwgnEngine engine(cfg, init, std::move(sink_up));
        std::string err;
        TEST_ASSERT(engine.Start(err));

        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(1500);
        while (std::chrono::steady_clock::now() < deadline) {
            const auto cur = sink->LogicalBurstsSnapshot();
            if (cur.size() >= 450U && cur[449U].saw_eob) {
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }
        engine.Stop();

        const auto bursts = sink->LogicalBurstsSnapshot();
        TEST_ASSERT(bursts.size() >= 450U);

        double sum_on_ms = 0.0;
        double sum_off_ms = 0.0;
        size_t off_count = 0U;
        size_t distinct_first_samples = 0U;

        for (size_t i = 0U; i < 450U; ++i) {
            const double on_ms =
                (static_cast<double>(bursts[i].total_samples) / cfg.sample_rate_hz) * 1.0e3;
            TEST_ASSERT(on_ms >= 0.0199);  // >= 20 us clamp
            sum_on_ms += on_ms;

            if (i > 0U) {
                const double prev_end_s =
                    bursts[i - 1U].time_spec_sec +
                    static_cast<double>(bursts[i - 1U].total_samples) / cfg.sample_rate_hz;
                const double off_ms = (bursts[i].time_spec_sec - prev_end_s) * 1.0e3;
                TEST_ASSERT(off_ms >= 0.0099);  // >= 10 us clamp
                sum_off_ms += off_ms;
                ++off_count;
                if (bursts[i].first_sample.i != bursts[i - 1U].first_sample.i ||
                    bursts[i].first_sample.q != bursts[i - 1U].first_sample.q) {
                    ++distinct_first_samples;
                }
            }
        }

        const double emp_mean_on = sum_on_ms / 450.0;
        const double emp_mean_off = sum_off_ms / static_cast<double>(off_count);
        const double emp_duty = emp_mean_on / (emp_mean_on + emp_mean_off);

        TEST_ASSERT(emp_mean_on >= 3.008 * 0.80 && emp_mean_on <= 3.008 * 1.20);
        TEST_ASSERT(emp_mean_off >= 9.024 * 0.80 && emp_mean_off <= 9.024 * 1.20);
        TEST_ASSERT(emp_duty >= 0.20 && emp_duty <= 0.30);
        TEST_ASSERT(distinct_first_samples >= 225U);
    }

    // 4. Verify CTMC duty_pct == 0 stays silent, duty_pct == 100 emits back-to-back without OFF gap
    {
        B210AppConfig cfg{};
        cfg.sink_kind = "mock";
        cfg.pool_log2_len = 14U;
        cfg.quiet = true;

        LiveNoiseParams silent{};
        silent.mode = WaveformMode::CTMC;
        silent.gain_db = 40.0;
        silent.duty_pct = 0.0;
        silent.mean_off_ms = 0.0;

        auto sink_up = std::make_unique<MockB210RadioSink>(true, 0U);
        MockB210RadioSink* sink = sink_up.get();
        B210AwgnEngine engine(cfg, silent, std::move(sink_up));
        std::string err;
        TEST_ASSERT(engine.Start(err));
        std::this_thread::sleep_for(std::chrono::milliseconds(30));
        engine.Stop();
        TEST_ASSERT(sink->LogicalBurstsSnapshot().empty());
        TEST_ASSERT(sink->GetActualGainDb() == 0.0);
    }
    {
        B210AppConfig cfg{};
        cfg.sink_kind = "mock";
        cfg.pool_log2_len = 14U;
        cfg.sample_rate_hz = 48.0e6;
        cfg.quiet = true;

        LiveNoiseParams full{};
        full.mode = WaveformMode::CTMC;
        full.gain_db = 40.0;
        full.duty_pct = 100.0;
        ResolveCtmcTiming(full, true, false);

        auto sink_up = std::make_unique<MockB210RadioSink>(true, 0U);
        MockB210RadioSink* sink = sink_up.get();
        B210AwgnEngine engine(cfg, full, std::move(sink_up));
        std::string err;
        TEST_ASSERT(engine.Start(err));
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(500);
        while (std::chrono::steady_clock::now() < deadline) {
            const auto cur = sink->LogicalBurstsSnapshot();
            if (cur.size() >= 20U && cur[19U].saw_eob) {
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }
        engine.Stop();
        const auto bursts = sink->LogicalBurstsSnapshot();
        TEST_ASSERT(bursts.size() >= 20U);
        for (size_t i = 1U; i < 20U; ++i) {
            const double prev_end_s =
                bursts[i - 1U].time_spec_sec +
                static_cast<double>(bursts[i - 1U].total_samples) / cfg.sample_rate_hz;
            TEST_ASSERT(std::abs(bursts[i].time_spec_sec - prev_end_s) < 1.0e-9);
        }
    }

    return true;
}

bool TestSilentOpenTuneAndLoOffsetAccounting() {
    // 1. Start in OFF mode with nonzero configured gain_db -> hardware gain remains 0.0
    {
        B210AppConfig cfg{};
        cfg.sink_kind = "mock";
        cfg.pool_log2_len = 14U;
        cfg.lo_offset_hz = 12.0e6;
        cfg.analog_bw_hz = 0.0;
        cfg.quiet = true;

        LiveNoiseParams init{};
        init.mode = WaveformMode::OFF;
        init.wifi_channel = 48U;
        init.freq_hz = WifiChannelToFreqHz(48U);
        init.gain_db = 55.0;

        auto sink_up = std::make_unique<MockB210RadioSink>(false, 0U);
        MockB210RadioSink* sink = sink_up.get();
        B210AwgnEngine engine(cfg, init, std::move(sink_up));
        std::string err;
        TEST_ASSERT(engine.Start(err));

        TEST_ASSERT(sink->GetActualGainDb() == 0.0);
        const TuneReport tr = engine.GetTuneReport();
        TEST_ASSERT(tr.lo_locked);
        TEST_ASSERT(std::abs(tr.actual_analog_bw_hz - 46.2e6) < 1.0);
        TEST_ASSERT(std::abs(tr.actual_rf_freq_hz - (5240.0e6 + 12.0e6)) < 1.0);

        const auto trace = sink->TraceSnapshot();
        int idx_zero_gain = -1;
        int idx_rate = -1;
        int idx_bw = -1;
        int idx_tune = -1;
        for (size_t i = 0U; i < trace.size(); ++i) {
            if (trace[i].op == "set_gain" && trace[i].arg1 == 0.0 && idx_zero_gain < 0) {
                idx_zero_gain = static_cast<int>(i);
            } else if (trace[i].op == "set_rate" && idx_rate < 0) {
                idx_rate = static_cast<int>(i);
            } else if (trace[i].op == "set_analog_bw" && idx_bw < 0) {
                idx_bw = static_cast<int>(i);
                TEST_ASSERT(std::abs(trace[i].arg1 - 46.2e6) < 1.0);
            } else if (trace[i].op == "tune" && idx_tune < 0) {
                idx_tune = static_cast<int>(i);
                TEST_ASSERT(std::abs(trace[i].arg1 - 5240.0e6) < 1.0);
                TEST_ASSERT(std::abs(trace[i].arg2 - 12.0e6) < 1.0);
            }
        }
        TEST_ASSERT(idx_zero_gain >= 0 && idx_rate > idx_zero_gain &&
                    idx_bw > idx_rate && idx_tune > idx_zero_gain);
        engine.Stop();
    }

    // 2. Start in active PERIODIC mode -> gain applied ONLY AFTER settle
    {
        B210AppConfig cfg{};
        cfg.sink_kind = "mock";
        cfg.pool_log2_len = 14U;
        cfg.quiet = true;

        LiveNoiseParams init{};
        init.mode = WaveformMode::PERIODIC;
        init.wifi_channel = 48U;
        init.freq_hz = WifiChannelToFreqHz(48U);
        init.gain_db = 55.0;
        init.duty_pct = 25.0;

        auto sink_up = std::make_unique<MockB210RadioSink>(false, 0U);
        MockB210RadioSink* sink = sink_up.get();
        B210AwgnEngine engine(cfg, init, std::move(sink_up));
        std::string err;
        TEST_ASSERT(engine.Start(err));
        TEST_ASSERT(std::abs(sink->GetActualGainDb() - 55.0) < 1e-6);

        const auto trace = sink->TraceSnapshot();
        int idx_zero = -1;
        int idx_settle = -1;
        int idx_active = -1;
        for (size_t i = 0U; i < trace.size(); ++i) {
            if (trace[i].op == "set_gain" && trace[i].arg1 == 0.0 && idx_zero < 0) {
                idx_zero = static_cast<int>(i);
            } else if (trace[i].op == "settle" && idx_settle < 0) {
                idx_settle = static_cast<int>(i);
            } else if (trace[i].op == "set_gain" && std::abs(trace[i].arg1 - 55.0) < 1e-6) {
                idx_active = static_cast<int>(i);
            }
        }
        TEST_ASSERT(idx_zero >= 0 && idx_settle > idx_zero && idx_active > idx_settle);
        engine.Stop();
    }

    return true;
}

bool TestUdpJsonControlRoundTrip() {
    B210AppConfig cfg{};
    cfg.sink_kind = "mock";
    cfg.pool_log2_len = 14U;
    cfg.ctrl_bind_ip = "127.0.0.1";
    cfg.ctrl_port = 0U;  // OS-assigned ephemeral UDP port
    cfg.quiet = true;

    LiveNoiseParams init{};
    init.mode = WaveformMode::OFF;
    init.wifi_channel = 48U;
    init.freq_hz = WifiChannelToFreqHz(48U);

    auto sink_up = std::make_unique<MockB210RadioSink>(false, 0U);
    MockB210RadioSink* sink = sink_up.get();
    B210AwgnEngine engine(cfg, init, std::move(sink_up));
    std::string err;
    TEST_ASSERT(engine.Start(err));
    const uint16_t port = engine.CtrlPort();
    TEST_ASSERT(port != 0U);

    auto parse_ok = [&](const std::string& resp,
                        std::map<std::string, json_lite::JsonValue>& obj) -> bool {
        std::string perr;
        if (!json_lite::Parser(resp).ParseRootObject(obj, perr)) {
            std::cerr << "[FAIL] Failed parsing response JSON: " << perr << " raw=" << resp << "\n";
            return false;
        }
        return CheckAll28ResponseKeys(obj);
    };

    // 1. status
    {
        std::map<std::string, json_lite::JsonValue> obj;
        TEST_ASSERT(parse_ok(UdpRpc(port, R"({"cmd":"status"})"), obj));
        bool ok = false;
        std::string mode;
        double f = 0.0;
        double mean_on = 0.0;
        double per = 0.0;
        TEST_ASSERT(obj["ok"].AsBool(ok) && ok);
        TEST_ASSERT(obj["mode"].AsString(mode) && mode == "off");
        TEST_ASSERT(obj["freq_hz"].AsDouble(f) && std::abs(f - 5240.0e6) < 1.0);
        TEST_ASSERT(obj["mean_on_ms"].AsDouble(mean_on) && std::abs(mean_on - 3.008) < 1e-6);
        TEST_ASSERT(obj["period_ms"].AsDouble(per) && std::abs(per - 25.0) < 1e-6);
    }

    // 2. set (retune to ch 36 = 5180 MHz, periodic 30%, tx_gain_db=45.0)
    {
        std::map<std::string, json_lite::JsonValue> obj;
        const std::string resp = UdpRpc(
            port,
            R"({"cmd":"set","mode":"periodic","wifi_channel":36,"tx_gain_db":45.0,"duty_pct":30.0})");
        TEST_ASSERT(parse_ok(resp, obj));
        bool ok = false;
        bool locked = false;
        uint64_t ch = 0;
        double f = 0.0;
        double g = 0.0;
        double eg = 0.0;
        double duty = 0.0;
        TEST_ASSERT(obj["ok"].AsBool(ok) && ok);
        TEST_ASSERT(obj["lo_locked"].AsBool(locked) && locked);
        TEST_ASSERT(obj["channel"].AsUint64(ch) && ch == 36ULL);
        TEST_ASSERT(obj["freq_hz"].AsDouble(f) && std::abs(f - 5180.0e6) < 1.0);
        TEST_ASSERT(obj["gain_db"].AsDouble(g) && std::abs(g - 45.0) < 1e-6);
        TEST_ASSERT(obj["effective_gain_db"].AsDouble(eg) && std::abs(eg - 45.0) < 1e-6);
        TEST_ASSERT(obj["duty_pct"].AsDouble(duty) && std::abs(duty - 30.0) < 1e-6);
        TEST_ASSERT(std::abs(sink->GetActualGainDb() - 45.0) < 1e-6);
    }

    // Wait for bursts to emit
    std::this_thread::sleep_for(std::chrono::milliseconds(70));
    {
        std::map<std::string, json_lite::JsonValue> obj;
        TEST_ASSERT(parse_ok(UdpRpc(port, R"({"cmd":"status"})"), obj));
        uint64_t bursts = 0;
        uint64_t samps = 0;
        TEST_ASSERT(obj["bursts_sent"].AsUint64(bursts) && bursts >= 1ULL);
        TEST_ASSERT(obj["samples_sent"].AsUint64(samps) && samps > 0ULL);
    }

    // 3. mute & unmute
    {
        std::map<std::string, json_lite::JsonValue> obj;
        TEST_ASSERT(parse_ok(UdpRpc(port, R"({"cmd":"mute"})"), obj));
        bool ok = false;
        bool muted = false;
        double eg = 1.0;
        TEST_ASSERT(obj["ok"].AsBool(ok) && ok);
        TEST_ASSERT(obj["muted"].AsBool(muted) && muted);
        TEST_ASSERT(obj["effective_gain_db"].AsDouble(eg) && eg == 0.0);
        TEST_ASSERT(sink->GetActualGainDb() == 0.0);
    }
    {
        std::map<std::string, json_lite::JsonValue> obj;
        TEST_ASSERT(parse_ok(UdpRpc(port, R"({"cmd":"unmute","lease_ms":5000})"), obj));
        bool ok = false;
        bool muted = true;
        double eg = 0.0;
        uint64_t lease = 0;
        TEST_ASSERT(obj["ok"].AsBool(ok) && ok);
        TEST_ASSERT(obj["muted"].AsBool(muted) && !muted);
        TEST_ASSERT(obj["effective_gain_db"].AsDouble(eg) && std::abs(eg - 45.0) < 1e-6);
        TEST_ASSERT(obj["lease_ms"].AsUint64(lease) && lease == 5000ULL);
    }

    // 4. Validation error handling (must preserve active state)
    const std::array<const char*, 6> kBadRequests = {
        R"({not valid json)",
        R"({"cmd":"bogus_cmd"})",
        R"({"cmd":"set","mode":"chirp"})",
        R"({"cmd":"set","gain_db":-5.0})",
        R"({"cmd":"set","channel":49})",
        R"({"cmd":"set","duty_pct":150.0})",
    };
    for (const char* bad : kBadRequests) {
        std::map<std::string, json_lite::JsonValue> obj;
        TEST_ASSERT(parse_ok(UdpRpc(port, bad), obj));
        bool ok = true;
        std::string err_msg;
        double f = 0.0;
        double g = 0.0;
        TEST_ASSERT(obj["ok"].AsBool(ok) && !ok);
        TEST_ASSERT(obj["error"].AsString(err_msg) && !err_msg.empty());
        TEST_ASSERT(obj["freq_hz"].AsDouble(f) && std::abs(f - 5180.0e6) < 1.0);
        TEST_ASSERT(obj["gain_db"].AsDouble(g) && std::abs(g - 45.0) < 1e-6);
    }

    // 5. reset_stats
    {
        std::map<std::string, json_lite::JsonValue> obj;
        TEST_ASSERT(parse_ok(UdpRpc(port, R"({"cmd":"reset_stats"})"), obj));
        bool ok = false;
        uint64_t bursts = 99;
        uint64_t samps = 99;
        TEST_ASSERT(obj["ok"].AsBool(ok) && ok);
        TEST_ASSERT(obj["bursts_sent"].AsUint64(bursts) && bursts == 0ULL);
        TEST_ASSERT(obj["samples_sent"].AsUint64(samps) && samps == 0ULL);
    }

    // 6. stop
    {
        std::map<std::string, json_lite::JsonValue> obj;
        TEST_ASSERT(parse_ok(UdpRpc(port, R"({"cmd":"stop"})"), obj));
        bool ok = false;
        TEST_ASSERT(obj["ok"].AsBool(ok) && ok);
    }

    const auto stop_deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(500);
    while (std::chrono::steady_clock::now() < stop_deadline && engine.IsRunning()) {
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    TEST_ASSERT(!engine.IsRunning());
    engine.Stop();
    TEST_ASSERT(sink->GetActualGainDb() == 0.0);

    return true;
}

bool TestDeadmanWatchdogAndSignalHardMute() {
    const std::string csv_path = "/dev/shm/sdn_fec_testbed/test_b210_awgn_stats.csv";
    const std::string json_path = "/dev/shm/sdn_fec_testbed/test_b210_awgn_summary.json";
    std::filesystem::remove(csv_path);
    std::filesystem::remove(json_path);

    B210AppConfig cfg{};
    cfg.sink_kind = "mock";
    cfg.pool_log2_len = 14U;
    cfg.ctrl_bind_ip = "127.0.0.1";
    cfg.ctrl_port = 0U;
    cfg.watchdog_ms = 120U;
    cfg.stats_csv_path = csv_path;
    cfg.summary_json_path = json_path;
    cfg.quiet = true;

    LiveNoiseParams init{};
    init.mode = WaveformMode::OFF;
    init.wifi_channel = 48U;
    init.freq_hz = WifiChannelToFreqHz(48U);

    auto sink_up = std::make_unique<MockB210RadioSink>(false, 0U);
    MockB210RadioSink* sink = sink_up.get();
    B210AwgnEngine engine(cfg, init, std::move(sink_up));
    std::string err;
    TEST_ASSERT(engine.Start(err));
    const uint16_t port = engine.CtrlPort();

    const std::string set_resp =
        UdpRpc(port, R"({"cmd":"set","mode":"continuous","gain_db":50.0})");
    {
        std::map<std::string, json_lite::JsonValue> obj;
        std::string perr;
        TEST_ASSERT(json_lite::Parser(set_resp).ParseRootObject(obj, perr));
        bool ok = false;
        TEST_ASSERT(obj["ok"].AsBool(ok) && ok);
    }

    std::this_thread::sleep_for(std::chrono::milliseconds(35));
    TEST_ASSERT(std::abs(sink->GetActualGainDb() - 50.0) < 1e-6);

    // Wait beyond watchdog_ms without lease renewal
    std::this_thread::sleep_for(std::chrono::milliseconds(240));
    const B210TelemetryCounters c = engine.Telemetry();
    const LiveNoiseParams ps = engine.ParamsSnapshot();
    TEST_ASSERT(c.watchdog_mutes >= 1ULL);
    TEST_ASSERT(ps.muted);
    TEST_ASSERT(sink->GetActualGainDb() == 0.0);

    const auto bursts = sink->LogicalBurstsSnapshot();
    TEST_ASSERT(!bursts.empty());
    TEST_ASSERT(bursts.back().saw_eob);

    engine.Stop();
    TEST_ASSERT(!sink->IsOpen());
    TEST_ASSERT(sink->GetActualGainDb() == 0.0);

    // Verify CSV header + data row
    TEST_ASSERT(std::filesystem::exists(csv_path));
    {
        std::ifstream ifs(csv_path);
        std::string header;
        std::string row;
        TEST_ASSERT(std::getline(ifs, header));
        TEST_ASSERT(header ==
                    "elapsed_s,mode,muted,freq_hz,gain_db,effective_gain_db,rms_dbfs,"
                    "bursts_sent,samples_sent,effective_duty_pct,underflows,late_commands,"
                    "seq_errors,watchdog_mutes");
        TEST_ASSERT(std::getline(ifs, row) && !row.empty());
    }

    // Verify summary JSON
    TEST_ASSERT(std::filesystem::exists(json_path));
    {
        std::ifstream ifs(json_path);
        std::ostringstream ss;
        ss << ifs.rdbuf();
        std::map<std::string, json_lite::JsonValue> summary;
        std::string perr;
        TEST_ASSERT(json_lite::Parser(ss.str()).ParseRootObject(summary, perr));
        TEST_ASSERT(summary.count("sink_kind") == 1U);
        TEST_ASSERT(summary.count("actual_analog_bw_hz") == 1U);
        TEST_ASSERT(summary.count("bursts_sent") == 1U);
        TEST_ASSERT(summary.count("samples_sent") == 1U);
        TEST_ASSERT(summary.count("watchdog_mutes") == 1U);
    }

    std::filesystem::remove(csv_path);
    std::filesystem::remove(json_path);
    return true;
}

}  // namespace

int main() {
    struct NamedTest {
        const char* name;
        bool (*fn)();
    };

    const std::array<NamedTest, 8> kTests = {{
        {"TestWifiChannelAndBwMath", TestWifiChannelAndBwMath},
        {"TestKaiserFirAndPoolPsdAndZeroClip", TestKaiserFirAndPoolPsdAndZeroClip},
        {"TestAvx2VsScalarScalingParity", TestAvx2VsScalarScalingParity},
        {"TestTimedBurstSobEobAndHannTaper", TestTimedBurstSobEobAndHannTaper},
        {"TestCtmcExponentialStatisticsAndBijection", TestCtmcExponentialStatisticsAndBijection},
        {"TestSilentOpenTuneAndLoOffsetAccounting", TestSilentOpenTuneAndLoOffsetAccounting},
        {"TestUdpJsonControlRoundTrip", TestUdpJsonControlRoundTrip},
        {"TestDeadmanWatchdogAndSignalHardMute", TestDeadmanWatchdogAndSignalHardMute},
    }};

    int passed = 0;
    for (const auto& t : kTests) {
        std::cout << "[RUN ] " << t.name << std::endl;
        if (!t.fn()) {
            std::cerr << "[FAIL] " << t.name << "\n";
            return 1;
        }
        std::cout << "[PASS] " << t.name << std::endl;
        ++passed;
    }
    std::cout << "[SUMMARY] Passed " << passed << "/" << kTests.size()
              << " b210_awgn tests.\n";
    return 0;
}
