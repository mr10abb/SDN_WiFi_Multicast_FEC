#ifndef SDN_TESTBED_AWGN_DSP_POOL_HPP
#define SDN_TESTBED_AWGN_DSP_POOL_HPP

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>

#if defined(__AVX2__)
#include <immintrin.h>
#endif

#include "b210_awgn_types.hpp"

namespace sdn_testbed::rf {

inline constexpr double  kPi                 = 3.14159265358979323846;
inline constexpr int16_t kSc16SafeClampLimit = 32760;

class Xoshiro256ss {
public:
    explicit Xoshiro256ss(uint64_t seed = 0x53444E42323130ULL) noexcept {
        Seed(seed);
    }

    void Seed(uint64_t seed) noexcept {
        uint64_t z = seed + 0x9E3779B97F4A7C15ULL;
        for (size_t i = 0; i < 4U; ++i) {
            uint64_t x = (z += 0x9E3779B97F4A7C15ULL);
            x = (x ^ (x >> 30U)) * 0xBF58476D1CE4E5B9ULL;
            x = (x ^ (x >> 27U)) * 0x94D049BB133111EBULL;
            s_[i] = x ^ (x >> 31U);
        }
        if ((s_[0] | s_[1] | s_[2] | s_[3]) == 0ULL) {
            s_[0] = 0x53444E42323130ULL;
            s_[1] = 0x9E3779B97F4A7C15ULL;
        }
    }

    uint64_t NextU64() noexcept {
        const uint64_t result = Rotl(s_[1] * 5ULL, 7U) * 9ULL;
        const uint64_t t = s_[1] << 17U;

        s_[2] ^= s_[0];
        s_[3] ^= s_[1];
        s_[1] ^= s_[2];
        s_[0] ^= s_[3];

        s_[2] ^= t;
        s_[3] = Rotl(s_[3], 45U);
        return result;
    }

    double NextUniform01() noexcept {
        return static_cast<double>(NextU64() >> 11U) * 0x1.0p-53;
    }

    double NextUniformOpen01() noexcept {
        const double u = NextUniform01();
        return (u < 0x1.0p-53) ? 0x1.0p-53 : u;
    }

    double NextExponentialMs(double mean_ms) noexcept {
        return -mean_ms * std::log(NextUniformOpen01());
    }

private:
    static inline uint64_t Rotl(uint64_t x, unsigned k) noexcept {
        return (x << k) | (x >> (64U - k));
    }

    uint64_t s_[4]{};
};

inline double BesselI0(double x) noexcept {
    double sum = 1.0;
    double term = 1.0;
    const double half_x = 0.5 * x;
    const double half_x_sq = half_x * half_x;
    for (int k = 1; k <= 40; ++k) {
        const double kf = static_cast<double>(k);
        term *= half_x_sq / (kf * kf);
        sum += term;
        if (term < 1e-15 * sum) {
            break;
        }
    }
    return sum;
}

class KaiserFirDesigner {
public:
    static std::vector<double> DesignLowpass(uint32_t num_taps,
                                             double cutoff_hz,
                                             double sample_rate_hz,
                                             double kaiser_beta) {
        std::vector<double> taps(num_taps, 0.0);
        if (num_taps == 0U || sample_rate_hz <= 0.0 || cutoff_hz <= 0.0) {
            return taps;
        }
        const int half = static_cast<int>(num_taps - 1U) / 2;
        const double fc_norm = cutoff_hz / sample_rate_hz;
        const double inv_i0_beta = 1.0 / BesselI0(kaiser_beta);

        double sum_sq = 0.0;
        for (uint32_t n = 0U; n < num_taps; ++n) {
            const int m = static_cast<int>(n) - half;
            const double sinc_val = (m == 0)
                                        ? (2.0 * fc_norm)
                                        : (std::sin(2.0 * kPi * fc_norm * static_cast<double>(m)) /
                                           (kPi * static_cast<double>(m)));
            const double ratio = (half > 0)
                                     ? (static_cast<double>(m) / static_cast<double>(half))
                                     : 0.0;
            const double arg = std::max(0.0, 1.0 - ratio * ratio);
            const double win = BesselI0(kaiser_beta * std::sqrt(arg)) * inv_i0_beta;
            const double tap = sinc_val * win;
            taps[n] = tap;
            sum_sq += tap * tap;
        }

        const double norm = std::sqrt(sum_sq);
        if (norm > 0.0) {
            const double inv_norm = 1.0 / norm;
            for (double& t : taps) {
                t *= inv_norm;
            }
        }
        return taps;
    }
};

inline int16_t ClampSc16Int32(int32_t v) noexcept {
    if (v > static_cast<int32_t>(kSc16SafeClampLimit)) {
        return kSc16SafeClampLimit;
    }
    if (v < -static_cast<int32_t>(kSc16SafeClampLimit)) {
        return -kSc16SafeClampLimit;
    }
    return static_cast<int16_t>(v);
}

inline int16_t ClampSc16Round(double v, uint64_t& clipped_count) noexcept {
    const long r = std::lround(v);
    if (r > static_cast<long>(kSc16SafeClampLimit)) {
        ++clipped_count;
        return kSc16SafeClampLimit;
    }
    if (r < -static_cast<long>(kSc16SafeClampLimit)) {
        ++clipped_count;
        return -kSc16SafeClampLimit;
    }
    return static_cast<int16_t>(r);
}

inline void ScaleSc16SliceScalar(const ComplexSc16* src,
                                 ComplexSc16* dst,
                                 size_t count,
                                 double linear_gain) noexcept {
    if (count == 0U) {
        return;
    }
    const int16_t* s_i16 = reinterpret_cast<const int16_t*>(src);
    int16_t* d_i16 = reinterpret_cast<int16_t*>(dst);
    const size_t total_i16 = count * 2U;

    if (std::abs(linear_gain - 1.0) < 1e-5) {
        for (size_t i = 0U; i < total_i16; ++i) {
            d_i16[i] = ClampSc16Int32(static_cast<int32_t>(s_i16[i]));
        }
        return;
    }

    if (linear_gain < 1.0) {
        const long q15_raw = std::lround(linear_gain * 32768.0);
        const int32_t s15 = static_cast<int32_t>(std::clamp(q15_raw, 0L, 32767L));
        for (size_t i = 0U; i < total_i16; ++i) {
            const int32_t prod = (static_cast<int32_t>(s_i16[i]) * s15 + 0x4000) >> 15;
            d_i16[i] = ClampSc16Int32(prod);
        }
        return;
    }

    if (linear_gain <= 4.0) {
        const int32_t s14 = static_cast<int32_t>(std::lround(linear_gain * 16384.0));
        for (size_t i = 0U; i < total_i16; ++i) {
            const int32_t prod = (static_cast<int32_t>(s_i16[i]) * s14 + 0x2000) >> 14;
            d_i16[i] = ClampSc16Int32(prod);
        }
        return;
    }

    for (size_t i = 0U; i < total_i16; ++i) {
        const double scaled = std::round(static_cast<double>(s_i16[i]) * linear_gain);
        const double clamped = std::clamp(scaled,
                                          static_cast<double>(-kSc16SafeClampLimit),
                                          static_cast<double>(kSc16SafeClampLimit));
        d_i16[i] = static_cast<int16_t>(clamped);
    }
}

#if defined(__AVX2__)
inline void ScaleSc16SliceAvx2(const ComplexSc16* src,
                               ComplexSc16* dst,
                               size_t count,
                               double linear_gain) noexcept {
    if (count == 0U) {
        return;
    }
    if (linear_gain > 4.0) {
        ScaleSc16SliceScalar(src, dst, count, linear_gain);
        return;
    }

    const int16_t* s_i16 = reinterpret_cast<const int16_t*>(src);
    int16_t* d_i16 = reinterpret_cast<int16_t*>(dst);
    const size_t total_i16 = count * 2U;

    const __m256i min_vec = _mm256_set1_epi16(-kSc16SafeClampLimit);
    const __m256i max_vec = _mm256_set1_epi16(kSc16SafeClampLimit);

    size_t i = 0U;
    if (std::abs(linear_gain - 1.0) < 1e-5) {
        for (; i + 16U <= total_i16; i += 16U) {
            const __m256i v = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(s_i16 + i));
            const __m256i clamped = _mm256_min_epi16(_mm256_max_epi16(v, min_vec), max_vec);
            _mm256_storeu_si256(reinterpret_cast<__m256i*>(d_i16 + i), clamped);
        }
        for (; i < total_i16; ++i) {
            d_i16[i] = ClampSc16Int32(static_cast<int32_t>(s_i16[i]));
        }
        return;
    }

    if (linear_gain < 1.0) {
        const int16_t s15 = static_cast<int16_t>(
            std::clamp(std::lround(linear_gain * 32768.0), 0L, 32767L));
        const __m256i s15_vec = _mm256_set1_epi16(s15);
        for (; i + 16U <= total_i16; i += 16U) {
            const __m256i v = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(s_i16 + i));
            __m256i r = _mm256_mulhrs_epi16(v, s15_vec);
            r = _mm256_min_epi16(_mm256_max_epi16(r, min_vec), max_vec);
            _mm256_storeu_si256(reinterpret_cast<__m256i*>(d_i16 + i), r);
        }
        for (; i < total_i16; ++i) {
            const int32_t prod =
                (static_cast<int32_t>(s_i16[i]) * static_cast<int32_t>(s15) + 0x4000) >> 15;
            d_i16[i] = ClampSc16Int32(prod);
        }
        return;
    }

    const int32_t s14 = static_cast<int32_t>(std::lround(linear_gain * 16384.0));
    const __m256i s14_vec = _mm256_set1_epi32(s14);
    const __m256i round_vec = _mm256_set1_epi32(0x2000);
    for (; i + 16U <= total_i16; i += 16U) {
        const __m256i v = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(s_i16 + i));
        __m256i lo = _mm256_cvtepi16_epi32(_mm256_castsi256_si128(v));
        __m256i hi = _mm256_cvtepi16_epi32(_mm256_extracti128_si256(v, 1));
        lo = _mm256_srai_epi32(_mm256_add_epi32(_mm256_mullo_epi32(lo, s14_vec), round_vec), 14);
        hi = _mm256_srai_epi32(_mm256_add_epi32(_mm256_mullo_epi32(hi, s14_vec), round_vec), 14);
        __m256i packed = _mm256_permute4x64_epi64(_mm256_packs_epi32(lo, hi), 0xD8);
        packed = _mm256_min_epi16(_mm256_max_epi16(packed, min_vec), max_vec);
        _mm256_storeu_si256(reinterpret_cast<__m256i*>(d_i16 + i), packed);
    }
    for (; i < total_i16; ++i) {
        const int32_t prod = (static_cast<int32_t>(s_i16[i]) * s14 + 0x2000) >> 14;
        d_i16[i] = ClampSc16Int32(prod);
    }
}
#endif

inline void ScaleSc16Slice(const ComplexSc16* src,
                           ComplexSc16* dst,
                           size_t count,
                           double linear_gain) noexcept {
#if defined(__AVX2__)
    ScaleSc16SliceAvx2(src, dst, count, linear_gain);
#else
    ScaleSc16SliceScalar(src, dst, count, linear_gain);
#endif
}

class AwgnDspPool {
public:
    explicit AwgnDspPool(const B210AppConfig& cfg) {
        Rebuild(cfg);
    }

    void Rebuild(const B210AppConfig& cfg) {
        pool_log2_len_ = cfg.pool_log2_len;
        const size_t n_pool = size_t{1} << pool_log2_len_;
        pool_mask_ = n_pool - 1U;
        pool_rms_dbfs_ = cfg.pool_rms_dbfs;
        sample_rate_hz_ = cfg.sample_rate_hz;
        clipped_pool_samples_ = 0ULL;

        fir_taps_ = KaiserFirDesigner::DesignLowpass(
            cfg.fir_taps, 0.5 * cfg.noise_bw_hz, cfg.sample_rate_hz, cfg.kaiser_beta);

        const size_t m_taps = fir_taps_.size();
        const size_t pad_head = (m_taps > 0U) ? (m_taps - 1U) : 0U;

        std::vector<float> z_re(n_pool + pad_head + 8U, 0.0f);
        std::vector<float> z_im(n_pool + pad_head + 8U, 0.0f);

        Xoshiro256ss rng(cfg.seed);
        constexpr double kInvSqrt2 = 0.70710678118654752440;
        for (size_t n = 0U; n < n_pool; ++n) {
            const double u1 = rng.NextUniformOpen01();
            const double u2 = rng.NextUniform01();
            const double mag = std::sqrt(-2.0 * std::log(u1)) * kInvSqrt2;
            const double phi = 2.0 * kPi * u2;
            z_re[pad_head + n] = static_cast<float>(mag * std::cos(phi));
            z_im[pad_head + n] = static_cast<float>(mag * std::sin(phi));
        }

        // Circular wraparound prefix so y[n] = sum_{k=0}^{M-1} h[k] * z[(n - k) mod N]
        // equals sum_{j=0}^{M-1} h[j] * z_padded[n + j] (using symmetry h[k] == h[M-1-k]).
        for (size_t i = 0U; i < pad_head; ++i) {
            z_re[i] = z_re[pad_head + (n_pool - pad_head) + i];
            z_im[i] = z_im[pad_head + (n_pool - pad_head) + i];
        }

        std::vector<float> y_re(n_pool, 0.0f);
        std::vector<float> y_im(n_pool, 0.0f);
        std::vector<float> taps_f(m_taps, 0.0f);
        for (size_t k = 0U; k < m_taps; ++k) {
            taps_f[k] = static_cast<float>(fir_taps_[k]);
        }

        ConvolveCircular(z_re.data(), z_im.data(), taps_f.data(), m_taps, n_pool, y_re.data(), y_im.data());

        double sum_sq = 0.0;
        for (size_t n = 0U; n < n_pool; ++n) {
            const double re = static_cast<double>(y_re[n]);
            const double im = static_cast<double>(y_im[n]);
            sum_sq += re * re + im * im;
        }
        const double empirical_rms = (n_pool > 0U) ? std::sqrt(sum_sq / static_cast<double>(n_pool)) : 1.0;
        const double target_rms = 32767.0 * std::pow(10.0, cfg.pool_rms_dbfs / 20.0);
        const double scale = (empirical_rms > 0.0) ? (target_rms / empirical_rms) : 0.0;

        pool_.resize(n_pool);
        double quantized_sq = 0.0;
        for (size_t n = 0U; n < n_pool; ++n) {
            const int16_t qi = ClampSc16Round(static_cast<double>(y_re[n]) * scale, clipped_pool_samples_);
            const int16_t qq = ClampSc16Round(static_cast<double>(y_im[n]) * scale, clipped_pool_samples_);
            pool_[n] = ComplexSc16{qi, qq};
            quantized_sq += static_cast<double>(qi) * static_cast<double>(qi) +
                            static_cast<double>(qq) * static_cast<double>(qq);
        }
        const double quantized_rms =
            (n_pool > 0U) ? std::sqrt(quantized_sq / static_cast<double>(n_pool)) : 0.0;
        empirical_pool_rms_dbfs_ =
            (quantized_rms > 0.0) ? (20.0 * std::log10(quantized_rms / 32767.0)) : -120.0;

        const size_t default_ramp = static_cast<size_t>(
            std::max<int64_t>(0, std::llround(cfg.ramp_us * 1.0e-6 * cfg.sample_rate_hz)));
        ramp_weights_.resize(default_ramp);
        for (size_t k = 0U; k < default_ramp; ++k) {
            ramp_weights_[k] =
                0.5 * (1.0 - std::cos(kPi * (static_cast<double>(k) + 0.5) /
                                      static_cast<double>(default_ramp)));
        }
    }

    void ExtractBurstChunk(size_t burst_start_idx,
                           uint8_t quadrant,
                           size_t chunk_offset_in_burst,
                           size_t chunk_len,
                           size_t total_burst_samples,
                           double target_rms_dbfs,
                           size_t ramp_samples_req,
                           bool apply_sob_taper,
                           bool apply_eob_taper,
                           ComplexSc16* out_buf) const noexcept {
        if (chunk_len == 0U || pool_.empty()) {
            return;
        }

        const size_t start = (burst_start_idx + chunk_offset_in_burst) & pool_mask_;
        const size_t first_part = std::min(chunk_len, pool_.size() - start);
        const size_t second_part = chunk_len - first_part;

        CopyRotateQuadrant(pool_.data() + start, out_buf, first_part, quadrant & 3U);
        if (second_part > 0U) {
            CopyRotateQuadrant(pool_.data(), out_buf + first_part, second_part, quadrant & 3U);
        }

        const double clamped_dbfs = std::clamp(target_rms_dbfs, -40.0, -6.0);
        const double linear_gain = std::pow(10.0, (clamped_dbfs - pool_rms_dbfs_) / 20.0);
        ScaleSc16Slice(out_buf, out_buf, chunk_len, linear_gain);

        const size_t eff_ramp =
            (ramp_samples_req == 0U) ? 0U : std::min(ramp_samples_req, total_burst_samples / 2U);
        if (eff_ramp == 0U) {
            return;
        }

        const size_t chunk_end = chunk_offset_in_burst + chunk_len;
        if (apply_sob_taper && chunk_offset_in_burst < eff_ramp) {
            const size_t up_end = std::min(eff_ramp, chunk_end);
            for (size_t g = chunk_offset_in_burst; g < up_end; ++g) {
                const double w = HannWeight(g, eff_ramp);
                ComplexSc16& s = out_buf[g - chunk_offset_in_burst];
                s.i = ClampSc16Int32(static_cast<int32_t>(std::lround(static_cast<double>(s.i) * w)));
                s.q = ClampSc16Int32(static_cast<int32_t>(std::lround(static_cast<double>(s.q) * w)));
            }
        }

        if (apply_eob_taper && total_burst_samples >= eff_ramp) {
            const size_t dn_begin = total_burst_samples - eff_ramp;
            if (chunk_end > dn_begin) {
                const size_t overlap_start = std::max(chunk_offset_in_burst, dn_begin);
                for (size_t g = overlap_start; g < chunk_end; ++g) {
                    const size_t m = total_burst_samples - 1U - g;
                    const double w = HannWeight(m, eff_ramp);
                    ComplexSc16& s = out_buf[g - chunk_offset_in_burst];
                    s.i = ClampSc16Int32(static_cast<int32_t>(std::lround(static_cast<double>(s.i) * w)));
                    s.q = ClampSc16Int32(static_cast<int32_t>(std::lround(static_cast<double>(s.q) * w)));
                }
            }
        }
    }

    size_t Size() const noexcept { return pool_.size(); }
    size_t Mask() const noexcept { return pool_mask_; }
    const std::vector<ComplexSc16>& Samples() const noexcept { return pool_; }
    const std::vector<double>& FirTaps() const noexcept { return fir_taps_; }
    uint64_t ClippedCount() const noexcept { return clipped_pool_samples_; }
    double PoolRmsDbfs() const noexcept { return pool_rms_dbfs_; }
    double EmpiricalPoolRmsDbfs() const noexcept { return empirical_pool_rms_dbfs_; }
    size_t DefaultRampSamples() const noexcept { return ramp_weights_.size(); }

private:
    static inline void CopyRotateQuadrant(const ComplexSc16* src,
                                          ComplexSc16* dst,
                                          size_t count,
                                          uint8_t q) noexcept {
        switch (q) {
            case 0U:
                std::memcpy(dst, src, count * sizeof(ComplexSc16));
                break;
            case 1U:
                for (size_t n = 0U; n < count; ++n) {
                    dst[n].i = static_cast<int16_t>(-src[n].q);
                    dst[n].q = src[n].i;
                }
                break;
            case 2U:
                for (size_t n = 0U; n < count; ++n) {
                    dst[n].i = static_cast<int16_t>(-src[n].i);
                    dst[n].q = static_cast<int16_t>(-src[n].q);
                }
                break;
            case 3U:
                for (size_t n = 0U; n < count; ++n) {
                    dst[n].i = src[n].q;
                    dst[n].q = static_cast<int16_t>(-src[n].i);
                }
                break;
            default:
                break;
        }
    }

    inline double HannWeight(size_t k, size_t eff_ramp) const noexcept {
        if (eff_ramp == ramp_weights_.size() && k < ramp_weights_.size()) {
            return ramp_weights_[k];
        }
        return 0.5 * (1.0 - std::cos(kPi * (static_cast<double>(k) + 0.5) /
                                     static_cast<double>(eff_ramp)));
    }

    static void ConvolveCircular(const float* z_re,
                                 const float* z_im,
                                 const float* taps,
                                 size_t m_taps,
                                 size_t n_pool,
                                 float* y_re,
                                 float* y_im) noexcept {
        size_t n = 0U;
#if defined(__AVX2__)
        for (; n + 8U <= n_pool; n += 8U) {
            __m256 acc_re = _mm256_setzero_ps();
            __m256 acc_im = _mm256_setzero_ps();
            for (size_t k = 0U; k < m_taps; ++k) {
                const __m256 hk = _mm256_set1_ps(taps[k]);
                const __m256 zr = _mm256_loadu_ps(z_re + n + k);
                const __m256 zi = _mm256_loadu_ps(z_im + n + k);
#if defined(__FMA__)
                acc_re = _mm256_fmadd_ps(hk, zr, acc_re);
                acc_im = _mm256_fmadd_ps(hk, zi, acc_im);
#else
                acc_re = _mm256_add_ps(acc_re, _mm256_mul_ps(hk, zr));
                acc_im = _mm256_add_ps(acc_im, _mm256_mul_ps(hk, zi));
#endif
            }
            _mm256_storeu_ps(y_re + n, acc_re);
            _mm256_storeu_ps(y_im + n, acc_im);
        }
#endif
        for (; n < n_pool; ++n) {
            float acc_re = 0.0f;
            float acc_im = 0.0f;
            for (size_t k = 0U; k < m_taps; ++k) {
                const float hk = taps[k];
                acc_re += hk * z_re[n + k];
                acc_im += hk * z_im[n + k];
            }
            y_re[n] = acc_re;
            y_im[n] = acc_im;
        }
    }

    uint32_t                 pool_log2_len_ = 20U;
    size_t                   pool_mask_ = (size_t{1} << 20U) - 1U;
    double                   pool_rms_dbfs_ = -10.5;
    double                   empirical_pool_rms_dbfs_ = -10.5;
    double                   sample_rate_hz_ = 48.0e6;
    uint64_t                 clipped_pool_samples_ = 0ULL;
    std::vector<double>      fir_taps_;
    std::vector<ComplexSc16> pool_;
    std::vector<double>      ramp_weights_;
};

}  // namespace sdn_testbed::rf

#endif  // SDN_TESTBED_AWGN_DSP_POOL_HPP
