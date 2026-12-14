#ifndef SDN_TESTBED_GF256_MATH_HPP
#define SDN_TESTBED_GF256_MATH_HPP

#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>

#if defined(__AVX2__)
#include <immintrin.h>
#elif defined(__aarch64__) && defined(__ARM_NEON)
#include <arm_neon.h>
#endif

namespace sdn_testbed {

inline constexpr uint16_t kGf256PrimPoly = 0x11DU;

struct alignas(32) Gf256Tables {
    std::array<uint8_t, 512> exp{};
    std::array<uint8_t, 256> log{};
    std::array<uint8_t, 256> inv{};
    std::array<std::array<uint8_t, 256>, 256> mul{};
    alignas(32) std::array<std::array<uint8_t, 16>, 256> tbl_lo{};
    alignas(32) std::array<std::array<uint8_t, 16>, 256> tbl_hi{};
};

namespace detail {

constexpr Gf256Tables MakeGf256Tables() noexcept {
    Gf256Tables t{};
    uint16_t x = 1U;
    for (uint16_t i = 0; i < 255U; ++i) {
        t.exp[i] = static_cast<uint8_t>(x);
        t.log[x] = static_cast<uint8_t>(i);
        x = static_cast<uint16_t>(x << 1U);
        if ((x & 0x100U) != 0U) {
            x ^= kGf256PrimPoly;
        }
    }
    for (uint16_t i = 255U; i < 512U; ++i) {
        t.exp[i] = t.exp[i - 255U];
    }
    t.log[0] = 0U;
    t.inv[0] = 0U;
    for (uint16_t a = 1U; a < 256U; ++a) {
        t.inv[a] = t.exp[255U - t.log[a]];
    }
    for (uint16_t a = 0; a < 256U; ++a) {
        t.mul[a][0] = 0U;
        t.mul[0][a] = 0U;
    }
    for (uint16_t a = 1U; a < 256U; ++a) {
        const uint16_t la = t.log[a];
        for (uint16_t b = 1U; b < 256U; ++b) {
            t.mul[a][b] = t.exp[la + t.log[b]];
        }
    }
    for (uint16_t alpha = 0; alpha < 256U; ++alpha) {
        for (uint16_t k = 0; k < 16U; ++k) {
            t.tbl_lo[alpha][k] = t.mul[alpha][k];
            t.tbl_hi[alpha][k] = t.mul[alpha][k << 4U];
        }
    }
    return t;
}

}  // namespace detail

inline constexpr Gf256Tables kGf256 = detail::MakeGf256Tables();

inline const char* Gf256ActiveBackendName() noexcept {
#if defined(__AVX2__)
    return "AVX2";
#elif defined(__aarch64__) && defined(__ARM_NEON)
    return "ARM64_NEON";
#else
    return "SCALAR_U64";
#endif
}

inline constexpr uint8_t Gf256Add(uint8_t a, uint8_t b) noexcept {
    return static_cast<uint8_t>(a ^ b);
}

inline constexpr uint8_t Gf256Mul(uint8_t a, uint8_t b) noexcept {
    return kGf256.mul[a][b];
}

inline constexpr uint8_t Gf256Inv(uint8_t a) noexcept {
    return kGf256.inv[a];
}

inline constexpr uint8_t Gf256Div(uint8_t a, uint8_t b) noexcept {
    return kGf256.mul[a][kGf256.inv[b]];
}

inline constexpr uint8_t Gf256Pow(uint8_t a, uint32_t exponent) noexcept {
    if (exponent == 0U) {
        return 1U;
    }
    if (a == 0U) {
        return 0U;
    }
    const uint32_t log_res =
        (static_cast<uint32_t>(kGf256.log[a]) * (exponent % 255U)) % 255U;
    return kGf256.exp[log_res];
}

// Explicit scalar/uint64 reference kernels (used directly for fallback and unit tests).
inline void Gf256AddRowScalar(uint8_t* dst, const uint8_t* src, size_t len) noexcept {
    if (dst == nullptr || src == nullptr || len == 0U) {
        return;
    }
    if (dst == src) {
        std::memset(dst, 0, len);
        return;
    }
    size_t i = 0U;
    while (i + 8U <= len) {
        uint64_t dv = 0;
        uint64_t sv = 0;
        std::memcpy(&dv, dst + i, 8U);
        std::memcpy(&sv, src + i, 8U);
        dv ^= sv;
        std::memcpy(dst + i, &dv, 8U);
        i += 8U;
    }
    while (i < len) {
        dst[i] ^= src[i];
        ++i;
    }
}

inline void Gf256MulRowScalar(uint8_t* dst, uint8_t alpha, size_t len) noexcept {
    if (dst == nullptr || len == 0U || alpha == 1U) {
        return;
    }
    if (alpha == 0U) {
        std::memset(dst, 0, len);
        return;
    }
    const uint8_t* mul_row = kGf256.mul[alpha].data();
    size_t i = 0U;
    while (i + 8U <= len) {
        dst[i + 0U] = mul_row[dst[i + 0U]];
        dst[i + 1U] = mul_row[dst[i + 1U]];
        dst[i + 2U] = mul_row[dst[i + 2U]];
        dst[i + 3U] = mul_row[dst[i + 3U]];
        dst[i + 4U] = mul_row[dst[i + 4U]];
        dst[i + 5U] = mul_row[dst[i + 5U]];
        dst[i + 6U] = mul_row[dst[i + 6U]];
        dst[i + 7U] = mul_row[dst[i + 7U]];
        i += 8U;
    }
    while (i < len) {
        dst[i] = mul_row[dst[i]];
        ++i;
    }
}

inline void Gf256MulAddRowScalar(uint8_t* dst,
                                 const uint8_t* src,
                                 uint8_t alpha,
                                 size_t len) noexcept {
    if (dst == nullptr || src == nullptr || len == 0U || alpha == 0U) {
        return;
    }
    if (alpha == 1U) {
        Gf256AddRowScalar(dst, src, len);
        return;
    }
    if (dst == src) {
        Gf256MulRowScalar(dst, static_cast<uint8_t>(1U ^ alpha), len);
        return;
    }
    const uint8_t* mul_row = kGf256.mul[alpha].data();
    size_t i = 0U;
    while (i + 8U <= len) {
        dst[i + 0U] ^= mul_row[src[i + 0U]];
        dst[i + 1U] ^= mul_row[src[i + 1U]];
        dst[i + 2U] ^= mul_row[src[i + 2U]];
        dst[i + 3U] ^= mul_row[src[i + 3U]];
        dst[i + 4U] ^= mul_row[src[i + 4U]];
        dst[i + 5U] ^= mul_row[src[i + 5U]];
        dst[i + 6U] ^= mul_row[src[i + 6U]];
        dst[i + 7U] ^= mul_row[src[i + 7U]];
        i += 8U;
    }
    while (i < len) {
        dst[i] ^= mul_row[src[i]];
        ++i;
    }
}

// Hardware SIMD-accelerated GF(2^8) row kernels (AVX2 / ARM64 NEON / U64 fallback).
inline void Gf256AddRow(uint8_t* dst, const uint8_t* src, size_t len) noexcept {
    if (dst == nullptr || src == nullptr || len == 0U) {
        return;
    }
    if (dst == src) {
        std::memset(dst, 0, len);
        return;
    }
#if defined(__AVX2__)
    size_t i = 0U;
    while (i + 64U <= len) {
        const __m256i s0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(src + i));
        const __m256i s1 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(src + i + 32U));
        const __m256i d0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i));
        const __m256i d1 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i + 32U));
        _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i), _mm256_xor_si256(d0, s0));
        _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i + 32U), _mm256_xor_si256(d1, s1));
        i += 64U;
    }
    if (i + 32U <= len) {
        const __m256i s0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(src + i));
        const __m256i d0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i));
        _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i), _mm256_xor_si256(d0, s0));
        i += 32U;
    }
    if (i < len) {
        Gf256AddRowScalar(dst + i, src + i, len - i);
    }
#elif defined(__aarch64__) && defined(__ARM_NEON)
    size_t i = 0U;
    while (i + 32U <= len) {
        const uint8x16_t s0 = vld1q_u8(src + i);
        const uint8x16_t s1 = vld1q_u8(src + i + 16U);
        const uint8x16_t d0 = vld1q_u8(dst + i);
        const uint8x16_t d1 = vld1q_u8(dst + i + 16U);
        vst1q_u8(dst + i, veorq_u8(d0, s0));
        vst1q_u8(dst + i + 16U, veorq_u8(d1, s1));
        i += 32U;
    }
    if (i + 16U <= len) {
        const uint8x16_t s0 = vld1q_u8(src + i);
        const uint8x16_t d0 = vld1q_u8(dst + i);
        vst1q_u8(dst + i, veorq_u8(d0, s0));
        i += 16U;
    }
    if (i < len) {
        Gf256AddRowScalar(dst + i, src + i, len - i);
    }
#else
    Gf256AddRowScalar(dst, src, len);
#endif
}

inline void Gf256MulRow(uint8_t* dst, uint8_t alpha, size_t len) noexcept {
    if (dst == nullptr || len == 0U || alpha == 1U) {
        return;
    }
    if (alpha == 0U) {
        std::memset(dst, 0, len);
        return;
    }
#if defined(__AVX2__)
    size_t i = 0U;
    if (len >= 32U) {
        const __m128i lo128 =
            _mm_load_si128(reinterpret_cast<const __m128i*>(kGf256.tbl_lo[alpha].data()));
        const __m128i hi128 =
            _mm_load_si128(reinterpret_cast<const __m128i*>(kGf256.tbl_hi[alpha].data()));
        const __m256i tbl_lo = _mm256_broadcastsi128_si256(lo128);
        const __m256i tbl_hi = _mm256_broadcastsi128_si256(hi128);
        const __m256i mask_0f = _mm256_set1_epi8(0x0F);

        while (i + 64U <= len) {
            const __m256i v0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i));
            const __m256i v1 =
                _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i + 32U));

            const __m256i lo0 = _mm256_and_si256(v0, mask_0f);
            const __m256i hi0 = _mm256_and_si256(_mm256_srli_epi16(v0, 4), mask_0f);
            const __m256i p0 = _mm256_xor_si256(_mm256_shuffle_epi8(tbl_lo, lo0),
                                                _mm256_shuffle_epi8(tbl_hi, hi0));

            const __m256i lo1 = _mm256_and_si256(v1, mask_0f);
            const __m256i hi1 = _mm256_and_si256(_mm256_srli_epi16(v1, 4), mask_0f);
            const __m256i p1 = _mm256_xor_si256(_mm256_shuffle_epi8(tbl_lo, lo1),
                                                _mm256_shuffle_epi8(tbl_hi, hi1));

            _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i), p0);
            _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i + 32U), p1);
            i += 64U;
        }
        if (i + 32U <= len) {
            const __m256i v0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i));
            const __m256i lo0 = _mm256_and_si256(v0, mask_0f);
            const __m256i hi0 = _mm256_and_si256(_mm256_srli_epi16(v0, 4), mask_0f);
            const __m256i p0 = _mm256_xor_si256(_mm256_shuffle_epi8(tbl_lo, lo0),
                                                _mm256_shuffle_epi8(tbl_hi, hi0));
            _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i), p0);
            i += 32U;
        }
    }
    if (i < len) {
        Gf256MulRowScalar(dst + i, alpha, len - i);
    }
#elif defined(__aarch64__) && defined(__ARM_NEON)
    size_t i = 0U;
    if (len >= 16U) {
        const uint8x16_t tbl_lo = vld1q_u8(kGf256.tbl_lo[alpha].data());
        const uint8x16_t tbl_hi = vld1q_u8(kGf256.tbl_hi[alpha].data());
        const uint8x16_t mask_0f = vdupq_n_u8(0x0F);

        while (i + 32U <= len) {
            const uint8x16_t v0 = vld1q_u8(dst + i);
            const uint8x16_t v1 = vld1q_u8(dst + i + 16U);

            const uint8x16_t p0 = veorq_u8(vqtbl1q_u8(tbl_lo, vandq_u8(v0, mask_0f)),
                                           vqtbl1q_u8(tbl_hi, vshrq_n_u8(v0, 4)));
            const uint8x16_t p1 = veorq_u8(vqtbl1q_u8(tbl_lo, vandq_u8(v1, mask_0f)),
                                           vqtbl1q_u8(tbl_hi, vshrq_n_u8(v1, 4)));

            vst1q_u8(dst + i, p0);
            vst1q_u8(dst + i + 16U, p1);
            i += 32U;
        }
        if (i + 16U <= len) {
            const uint8x16_t v0 = vld1q_u8(dst + i);
            const uint8x16_t p0 = veorq_u8(vqtbl1q_u8(tbl_lo, vandq_u8(v0, mask_0f)),
                                           vqtbl1q_u8(tbl_hi, vshrq_n_u8(v0, 4)));
            vst1q_u8(dst + i, p0);
            i += 16U;
        }
    }
    if (i < len) {
        Gf256MulRowScalar(dst + i, alpha, len - i);
    }
#else
    Gf256MulRowScalar(dst, alpha, len);
#endif
}

inline void Gf256MulAddRow(uint8_t* dst,
                           const uint8_t* src,
                           uint8_t alpha,
                           size_t len) noexcept {
    if (dst == nullptr || src == nullptr || len == 0U || alpha == 0U) {
        return;
    }
    if (alpha == 1U) {
        Gf256AddRow(dst, src, len);
        return;
    }
    if (dst == src) {
        Gf256MulRow(dst, static_cast<uint8_t>(1U ^ alpha), len);
        return;
    }
#if defined(__AVX2__)
    size_t i = 0U;
    if (len >= 32U) {
        const __m128i lo128 =
            _mm_load_si128(reinterpret_cast<const __m128i*>(kGf256.tbl_lo[alpha].data()));
        const __m128i hi128 =
            _mm_load_si128(reinterpret_cast<const __m128i*>(kGf256.tbl_hi[alpha].data()));
        const __m256i tbl_lo = _mm256_broadcastsi128_si256(lo128);
        const __m256i tbl_hi = _mm256_broadcastsi128_si256(hi128);
        const __m256i mask_0f = _mm256_set1_epi8(0x0F);

        while (i + 64U <= len) {
            const __m256i s0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(src + i));
            const __m256i s1 =
                _mm256_loadu_si256(reinterpret_cast<const __m256i*>(src + i + 32U));

            const __m256i lo0 = _mm256_and_si256(s0, mask_0f);
            const __m256i hi0 = _mm256_and_si256(_mm256_srli_epi16(s0, 4), mask_0f);
            const __m256i p0 = _mm256_xor_si256(_mm256_shuffle_epi8(tbl_lo, lo0),
                                                _mm256_shuffle_epi8(tbl_hi, hi0));

            const __m256i lo1 = _mm256_and_si256(s1, mask_0f);
            const __m256i hi1 = _mm256_and_si256(_mm256_srli_epi16(s1, 4), mask_0f);
            const __m256i p1 = _mm256_xor_si256(_mm256_shuffle_epi8(tbl_lo, lo1),
                                                _mm256_shuffle_epi8(tbl_hi, hi1));

            const __m256i d0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i));
            const __m256i d1 =
                _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i + 32U));

            _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i), _mm256_xor_si256(d0, p0));
            _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i + 32U),
                                _mm256_xor_si256(d1, p1));
            i += 64U;
        }
        if (i + 32U <= len) {
            const __m256i s0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(src + i));
            const __m256i lo0 = _mm256_and_si256(s0, mask_0f);
            const __m256i hi0 = _mm256_and_si256(_mm256_srli_epi16(s0, 4), mask_0f);
            const __m256i p0 = _mm256_xor_si256(_mm256_shuffle_epi8(tbl_lo, lo0),
                                                _mm256_shuffle_epi8(tbl_hi, hi0));
            const __m256i d0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(dst + i));
            _mm256_storeu_si256(reinterpret_cast<__m256i*>(dst + i), _mm256_xor_si256(d0, p0));
            i += 32U;
        }
    }
    if (i < len) {
        Gf256MulAddRowScalar(dst + i, src + i, alpha, len - i);
    }
#elif defined(__aarch64__) && defined(__ARM_NEON)
    size_t i = 0U;
    if (len >= 16U) {
        const uint8x16_t tbl_lo = vld1q_u8(kGf256.tbl_lo[alpha].data());
        const uint8x16_t tbl_hi = vld1q_u8(kGf256.tbl_hi[alpha].data());
        const uint8x16_t mask_0f = vdupq_n_u8(0x0F);

        while (i + 32U <= len) {
            const uint8x16_t s0 = vld1q_u8(src + i);
            const uint8x16_t s1 = vld1q_u8(src + i + 16U);

            const uint8x16_t p0 = veorq_u8(vqtbl1q_u8(tbl_lo, vandq_u8(s0, mask_0f)),
                                           vqtbl1q_u8(tbl_hi, vshrq_n_u8(s0, 4)));
            const uint8x16_t p1 = veorq_u8(vqtbl1q_u8(tbl_lo, vandq_u8(s1, mask_0f)),
                                           vqtbl1q_u8(tbl_hi, vshrq_n_u8(s1, 4)));

            const uint8x16_t d0 = vld1q_u8(dst + i);
            const uint8x16_t d1 = vld1q_u8(dst + i + 16U);

            vst1q_u8(dst + i, veorq_u8(d0, p0));
            vst1q_u8(dst + i + 16U, veorq_u8(d1, p1));
            i += 32U;
        }
        if (i + 16U <= len) {
            const uint8x16_t s0 = vld1q_u8(src + i);
            const uint8x16_t p0 = veorq_u8(vqtbl1q_u8(tbl_lo, vandq_u8(s0, mask_0f)),
                                           vqtbl1q_u8(tbl_hi, vshrq_n_u8(s0, 4)));
            const uint8x16_t d0 = vld1q_u8(dst + i);
            vst1q_u8(dst + i, veorq_u8(d0, p0));
            i += 16U;
        }
    }
    if (i < len) {
        Gf256MulAddRowScalar(dst + i, src + i, alpha, len - i);
    }
#else
    Gf256MulAddRowScalar(dst, src, alpha, len);
#endif
}

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_GF256_MATH_HPP
