#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <iomanip>
#include <iostream>
#include <numeric>
#include <random>
#include <string>
#include <utility>
#include <vector>

#include "al_fec_wire.hpp"
#include "gf256_math.hpp"
#include "gf256_rs_codec.hpp"
#include "option_b_vbr3_codec.hpp"
#include "raptorq_rfc6330.hpp"

// Test-only oracle headers from third_party/libRaptorQ (never used in production targets).
#include "Decoder.hpp"
#include "Encoder.hpp"
#include "Interleaver.hpp"
#include "RaptorQ.hpp"

using namespace sdn_testbed;

namespace {

#define TEST_ASSERT(cond)                                                       \
    do {                                                                        \
        if (!(cond)) {                                                          \
            std::cerr << "ASSERTION FAILED at " << __FILE__ << ":" << __LINE__  \
                      << ": " << #cond << "\n";                                 \
            return false;                                                       \
        }                                                                       \
    } while (false)

std::vector<uint8_t> MakeDeterministicBytes(size_t len, uint32_t seed) {
    std::vector<uint8_t> out(len);
    std::mt19937 rng(seed);
    for (size_t i = 0U; i < len; ++i) {
        out[i] = static_cast<uint8_t>((rng() >> 16U) & 0xFFU);
    }
    return out;
}

bool TestGf256ArithmeticAndVectorOps() {
    const std::string backend = Gf256ActiveBackendName();
#if defined(__AVX2__)
    TEST_ASSERT(backend == "AVX2");
#elif defined(__aarch64__) && defined(__ARM_NEON)
    TEST_ASSERT(backend == "ARM64_NEON");
#else
    TEST_ASSERT(backend == "SCALAR_U64");
#endif
    std::cout << "  [Info] Active GF(2^8) SIMD backend: " << backend << "\n";

    // Field axioms & table checks over 0x11D
    TEST_ASSERT(kGf256.exp[0] == 1U);
    TEST_ASSERT(kGf256.exp[8] == 0x1DU);
    TEST_ASSERT(kGf256.exp[255] == 1U);
    TEST_ASSERT(kGf256.exp[510] == 1U);
    TEST_ASSERT(kGf256.inv[0] == 0U);
    TEST_ASSERT(kGf256.inv[1] == 1U);

    for (uint16_t a = 1U; a < 256U; ++a) {
        const uint8_t au = static_cast<uint8_t>(a);
        TEST_ASSERT(Gf256Mul(au, Gf256Inv(au)) == 1U);
        TEST_ASSERT(Gf256Div(au, au) == 1U);
        TEST_ASSERT(Gf256Div(0U, au) == 0U);
        TEST_ASSERT(Gf256Pow(au, 255U) == 1U);
    }

    // Check distributivity & commutativity on a wide sample
    for (uint16_t a = 0U; a < 256U; a += 7U) {
        for (uint16_t b = 0U; b < 256U; b += 11U) {
            const uint8_t au = static_cast<uint8_t>(a);
            const uint8_t bu = static_cast<uint8_t>(b);
            TEST_ASSERT(Gf256Mul(au, bu) == Gf256Mul(bu, au));
            const uint8_t c = static_cast<uint8_t>((a * 3U + b * 5U + 17U) & 0xFFU);
            TEST_ASSERT(Gf256Mul(au, Gf256Add(bu, c)) ==
                        Gf256Add(Gf256Mul(au, bu), Gf256Mul(au, c)));
        }
    }

    // Exhaustive verification of SIMD kernels vs Scalar reference across:
    //   all alpha in 0..255, unaligned offsets 0..15, and lengths {0,1,15,16,31,32,33,63,64,1319,4099}
    const std::array<size_t, 11> lengths{0U, 1U, 15U, 16U, 31U, 32U, 33U, 63U, 64U, 1319U, 4099U};
    const size_t max_buf = 4099U + 32U;
    const std::vector<uint8_t> master_src = MakeDeterministicBytes(max_buf, 0x13572468U);
    const std::vector<uint8_t> master_dst = MakeDeterministicBytes(max_buf, 0x9ABCDEF1U);

    std::vector<uint8_t> dst_simd(max_buf);
    std::vector<uint8_t> dst_scalar(max_buf);

    for (size_t len : lengths) {
        for (size_t off = 0U; off < 16U; ++off) {
            // 1) Gf256AddRow
            dst_simd = master_dst;
            dst_scalar = master_dst;
            Gf256AddRow(dst_simd.data() + off, master_src.data() + off, len);
            Gf256AddRowScalar(dst_scalar.data() + off, master_src.data() + off, len);
            TEST_ASSERT(dst_simd == dst_scalar);

            // 2) Gf256MulRow and Gf256MulAddRow across ALL alpha in 0..255
            // (use subset of offsets for inner alpha loop when len==4099 to stay fast,
            //  still testing all 16 offsets for smaller sizes and key offsets for 4099)
            if (len == 4099U && (off % 5U != 0U)) {
                continue;
            }
            for (uint16_t alpha = 0U; alpha < 256U; ++alpha) {
                const uint8_t a8 = static_cast<uint8_t>(alpha);
                dst_simd = master_dst;
                dst_scalar = master_dst;
                Gf256MulRow(dst_simd.data() + off, a8, len);
                Gf256MulRowScalar(dst_scalar.data() + off, a8, len);
                TEST_ASSERT(dst_simd == dst_scalar);

                dst_simd = master_dst;
                dst_scalar = master_dst;
                Gf256MulAddRow(dst_simd.data() + off, master_src.data() + off, a8, len);
                Gf256MulAddRowScalar(dst_scalar.data() + off, master_src.data() + off, a8, len);
                TEST_ASSERT(dst_simd == dst_scalar);
            }
        }
    }

    // Aliasing (dst == src) check
    for (uint8_t alpha : {uint8_t{0U}, uint8_t{1U}, uint8_t{2U}, uint8_t{173U}}) {
        dst_simd = master_dst;
        dst_scalar = master_dst;
        Gf256MulAddRow(dst_simd.data() + 3U, dst_simd.data() + 3U, alpha, 1319U);
        Gf256MulAddRowScalar(dst_scalar.data() + 3U, dst_scalar.data() + 3U, alpha, 1319U);
        TEST_ASSERT(dst_simd == dst_scalar);
    }

    return true;
}

bool TestCauchyAndVandermondeRs256AndSubBlockPartial() {
    Gf256RsCodec codec(16U);
    constexpr uint16_t kSym = 35U;
    constexpr uint16_t rSym = 15U;
    constexpr uint16_t symBytes = 1300U;

    const std::vector<uint8_t> src =
        MakeDeterministicBytes(static_cast<size_t>(kSym) * symBytes, 0xA1B2C3D4U);

    for (RsMatrixType mtype : {RsMatrixType::RFC6865_VANDERMONDE, RsMatrixType::CAUCHY}) {
        std::vector<uint8_t> rep(static_cast<size_t>(rSym) * symBytes);
        TEST_ASSERT(codec.EncodeBlock(kSym, rSym, symBytes, mtype, src.data(), rep.data()));

        // Pattern A: 15 consecutive burst systematic erasures (ESIs 5..19 lost), all 15 repairs kept
        {
            std::vector<std::pair<uint32_t, const uint8_t*>> rx;
            for (uint16_t s = 0U; s < kSym; ++s) {
                if (s >= 5U && s < 20U) {
                    continue;
                }
                rx.emplace_back(s, src.data() + static_cast<size_t>(s) * symBytes);
            }
            for (uint16_t r = 0U; r < rSym; ++r) {
                rx.emplace_back(kSym + r, rep.data() + static_cast<size_t>(r) * symBytes);
            }
            RsDecodeResult res{};
            TEST_ASSERT(codec.DecodeBlock(kSym, rSym, symBytes, mtype, rx, false, res));
            TEST_ASSERT(res.full_block_recovered);
            TEST_ASSERT(res.newly_recovered_source == 15U);
            TEST_ASSERT(res.total_present_source == kSym);
            TEST_ASSERT(res.symbols_flat == src);
        }

        // Pattern B: Mixed systematic + repair losses, leaving arbitrary 35 symbols (25 sys + 10 rep)
        {
            std::vector<std::pair<uint32_t, const uint8_t*>> rx;
            for (uint16_t s = 0U; s < kSym; ++s) {
                if (s < 5U || s == 12U || s == 15U || s == 20U || s == 27U || s == 34U) {
                    continue;  // 10 mixed systematic erasures
                }
                rx.emplace_back(s, src.data() + static_cast<size_t>(s) * symBytes);
            }
            TEST_ASSERT(rx.size() == 25U);
            // Supply 10 repair symbols from mixed positions (dropping 5 repair symbols)
            for (uint16_t r : {uint16_t{1U}, uint16_t{2U}, uint16_t{4U}, uint16_t{5U},
                               uint16_t{7U}, uint16_t{9U}, uint16_t{10U}, uint16_t{11U},
                               uint16_t{13U}, uint16_t{14U}}) {
                rx.emplace_back(kSym + r, rep.data() + static_cast<size_t>(r) * symBytes);
            }
            TEST_ASSERT(rx.size() == kSym);
            RsDecodeResult res{};
            TEST_ASSERT(codec.DecodeBlock(kSym, rSym, symBytes, mtype, rx, true, res));
            TEST_ASSERT(res.full_block_recovered);
            TEST_ASSERT(res.symbols_flat == src);
        }

        // Pattern C: Under-received (rx = 34 < 35) must fail cleanly
        {
            std::vector<std::pair<uint32_t, const uint8_t*>> rx;
            for (uint16_t s = 15U; s < kSym; ++s) {
                rx.emplace_back(s, src.data() + static_cast<size_t>(s) * symBytes);
            }
            for (uint16_t r = 0U; r < 14U; ++r) {
                rx.emplace_back(kSym + r, rep.data() + static_cast<size_t>(r) * symBytes);
            }
            TEST_ASSERT(rx.size() == 34U);
            RsDecodeResult res{};
            TEST_ASSERT(!codec.DecodeBlock(kSym, rSym, symBytes, mtype, rx, true, res));
            TEST_ASSERT(!res.full_block_recovered);
            TEST_ASSERT(res.newly_recovered_source == 0U);
        }
    }

    // Verify 16-entry LRU cache behavior across >16 distinct K_sub values
    for (uint16_t k_test = 10U; k_test < 30U; ++k_test) {
        std::vector<uint8_t> s_tmp(static_cast<size_t>(k_test) * 64U, 0x5AU);
        std::vector<uint8_t> r_tmp(4U * 64U);
        TEST_ASSERT(codec.EncodeBlock(
            k_test, 4U, 64U, RsMatrixType::RFC6865_VANDERMONDE, s_tmp.data(), r_tmp.data()));
    }
    TEST_ASSERT(codec.CacheSize() == 16U);

    // N > 255 Interleaved Sub-Block Splitting (K = 220, R = 80 -> B_sub = 2, K_0=110, K_1=110)
    constexpr uint16_t kBig = 220U;
    constexpr uint16_t rBig = 80U;
    constexpr uint16_t sbBytes = 128U;
    TEST_ASSERT(Gf256RsCodec::ComputeSubBlockCount(kBig, rBig) == 2U);

    const std::vector<uint8_t> big_src =
        MakeDeterministicBytes(static_cast<size_t>(kBig) * sbBytes, 0x778899AAU);
    std::vector<uint8_t> big_rep(static_cast<size_t>(rBig) * sbBytes);
    TEST_ASSERT(codec.EncodeBlock(
        kBig, rBig, sbBytes, RsMatrixType::RFC6865_VANDERMONDE, big_src.data(), big_rep.data()));

    // Sub-block 0 loses 50 systematic (has 60 sys + 40 rep = 100 < 110 -> FAILS)
    // Sub-block 1 loses 20 systematic (has 90 sys + 40 rep = 130 >= 110 -> SUCCEEDS)
    std::vector<std::pair<uint32_t, const uint8_t*>> partial_rx;
    for (uint16_t s = 0U; s < kBig; ++s) {
        if ((s % 2U) == 0U) {
            if (s < 100U) {
                continue;  // 50 missing from sub-block 0
            }
        } else {
            if (s < 40U) {
                continue;  // 20 missing from sub-block 1
            }
        }
        partial_rx.emplace_back(s, big_src.data() + static_cast<size_t>(s) * sbBytes);
    }
    for (uint16_t r = 0U; r < rBig; ++r) {
        partial_rx.emplace_back(kBig + r, big_rep.data() + static_cast<size_t>(r) * sbBytes);
    }

    // With allow_partial_decode = true: sub-block 1 recovers all 20 missing symbols!
    {
        RsDecodeResult res{};
        TEST_ASSERT(codec.DecodeBlock(
            kBig, rBig, sbBytes, RsMatrixType::RFC6865_VANDERMONDE, partial_rx, true, res));
        TEST_ASSERT(!res.full_block_recovered);
        TEST_ASSERT(res.subblocks_total == 2U);
        TEST_ASSERT(res.subblocks_recovered == 1U);
        TEST_ASSERT(res.newly_recovered_source == 20U);
        TEST_ASSERT(res.total_present_source == 170U);

        for (uint16_t s = 0U; s < kBig; ++s) {
            if ((s % 2U) == 1U) {
                TEST_ASSERT(res.recovered_mask[s] == 1U);
                TEST_ASSERT(std::memcmp(
                                res.symbols_flat.data() + static_cast<size_t>(s) * sbBytes,
                                big_src.data() + static_cast<size_t>(s) * sbBytes,
                                sbBytes) == 0);
            } else if (s < 100U) {
                TEST_ASSERT(res.recovered_mask[s] == 0U);
            } else {
                TEST_ASSERT(res.recovered_mask[s] == 1U);
            }
        }
    }

    // With allow_partial_decode = false: rolls back partial sub-block recovery
    {
        RsDecodeResult res{};
        TEST_ASSERT(!codec.DecodeBlock(
            kBig, rBig, sbBytes, RsMatrixType::RFC6865_VANDERMONDE, partial_rx, false, res));
        TEST_ASSERT(!res.full_block_recovered);
        TEST_ASSERT(res.newly_recovered_source == 0U);
    }

    return true;
}

bool TestRaptorQRfc6330TwoWayCrossCheckWithLibRaptorQ() {
    RaptorQRfc6330Codec native_rq(16U);

    // Check RFC 6330 OTI and 4 B FEC Payload ID helpers
    {
        Rfc6330Oti oti{};
        oti.transfer_length = 48000ULL;
        oti.symbol_size = 128U;
        oti.source_blocks = 1U;
        oti.sub_blocks = 1U;
        oti.alignment = 1U;
        std::array<uint8_t, 12> oti_buf{};
        TEST_ASSERT(PackRfc6330Oti(oti_buf.data(), oti) == 12U);
        Rfc6330Oti parsed{};
        TEST_ASSERT(ParseRfc6330Oti(oti_buf.data(), oti_buf.size(), parsed));
        TEST_ASSERT(parsed.transfer_length == oti.transfer_length);
        TEST_ASSERT(parsed.symbol_size == oti.symbol_size);
        TEST_ASSERT(parsed.source_blocks == oti.source_blocks);
        TEST_ASSERT(parsed.sub_blocks == oti.sub_blocks);
        TEST_ASSERT(parsed.alignment == oti.alignment);

        std::array<uint8_t, 4> pid_buf{};
        TEST_ASSERT(PackRfc6330FecPayloadId(pid_buf.data(), 7U, 0x012345U) == 4U);
        uint8_t sbn_out = 0U;
        uint32_t esi_out = 0U;
        TEST_ASSERT(ParseRfc6330FecPayloadId(pid_buf.data(), pid_buf.size(), sbn_out, esi_out));
        TEST_ASSERT(sbn_out == 7U);
        TEST_ASSERT(esi_out == 0x012345U);
    }

    const std::array<uint16_t, 4> k_values{10U, 38U, 100U, 300U};
    constexpr uint16_t symBytes = 64U;

    for (uint16_t K : k_values) {
        const uint16_t R = static_cast<uint16_t>(std::max<uint16_t>(6U, K / 4U + 4U));
        const size_t total_bytes = static_cast<size_t>(K) * symBytes;
        const std::vector<uint8_t> src =
            MakeDeterministicBytes(total_bytes, 0x55000000U + K);

        // 1) Native encode
        std::vector<uint8_t> native_rep(static_cast<size_t>(R) * symBytes);
        TEST_ASSERT(native_rq.EncodeBlock(K, R, symBytes, src.data(), native_rep.data()));

        // 2) libRaptorQ::Impl::Encoder (exact RFC 6330 ISI = ESI + (K'-K) mapping)
        RaptorQ::Impl::Interleaver<const uint8_t*> interleave(
            src.data(), src.data() + total_bytes, symBytes, 16U * 1024U * 1024U, symBytes);
        TEST_ASSERT(static_cast<bool>(interleave));
        TEST_ASSERT(interleave.blocks() == 1U);
        TEST_ASSERT(interleave.source_symbols(0U) == K);

        RaptorQ::Impl::Encoder<const uint8_t*, uint8_t*> lib_enc(interleave, 0U);
        TEST_ASSERT(lib_enc.generate_symbols());

        std::vector<uint8_t> lib_rep(static_cast<size_t>(R) * symBytes);
        for (uint16_t r = 0U; r < R; ++r) {
            uint8_t* out_it = lib_rep.data() + static_cast<size_t>(r) * symBytes;
            uint8_t* end_it = out_it + symBytes;
            const uint64_t written = lib_enc.Enc(static_cast<uint32_t>(K) + r, out_it, end_it);
            TEST_ASSERT(written == symBytes);
        }

        // Repair symbols MUST be bit-for-bit identical between native and libRaptorQ!
        TEST_ASSERT(native_rep == lib_rep);

        // Drop ~15% systematic packets (minimum 2, including burst at start)
        const uint16_t drop_count = static_cast<uint16_t>(std::max<uint16_t>(2U, K / 6U));

        // 3) Native encode -> libRaptorQ decode
        {
            RaptorQ::Impl::Decoder<const uint8_t*> lib_dec(K, symBytes);
            for (uint16_t s = drop_count; s < K; ++s) {
                const uint8_t* it = src.data() + static_cast<size_t>(s) * symBytes;
                TEST_ASSERT(lib_dec.add_symbol(it, it + symBytes, s));
            }
            for (uint16_t r = 0U; r < R; ++r) {
                const uint8_t* it = native_rep.data() + static_cast<size_t>(r) * symBytes;
                TEST_ASSERT(lib_dec.add_symbol(it, it + symBytes, static_cast<uint32_t>(K) + r));
            }
            TEST_ASSERT(lib_dec.decode());
            const auto* dec_mtx = lib_dec.get_symbols();
            TEST_ASSERT(dec_mtx != nullptr);
            for (uint16_t s = 0U; s < K; ++s) {
                for (uint16_t b = 0U; b < symBytes; ++b) {
                    TEST_ASSERT(static_cast<uint8_t>((*dec_mtx)(s, b)) ==
                                src[static_cast<size_t>(s) * symBytes + b]);
                }
            }
        }

        // 4) libRaptorQ encode -> Native decode
        {
            std::vector<std::pair<uint32_t, const uint8_t*>> rx;
            for (uint16_t s = drop_count; s < K; ++s) {
                rx.emplace_back(s, src.data() + static_cast<size_t>(s) * symBytes);
            }
            for (uint16_t r = 0U; r < R; ++r) {
                rx.emplace_back(static_cast<uint32_t>(K) + r,
                                lib_rep.data() + static_cast<size_t>(r) * symBytes);
            }
            RaptorQDecodeResult dec_res{};
            TEST_ASSERT(native_rq.DecodeBlock(K, symBytes, rx, false, dec_res));
            TEST_ASSERT(dec_res.full_block_recovered);
            TEST_ASSERT(dec_res.newly_recovered_source == drop_count);
            TEST_ASSERT(dec_res.symbols_flat == src);
        }
    }

    // Also verify high-level RaptorQ::Encoder <-> Native for K=10 (where K==K', zero padding)
    {
        constexpr uint16_t K = 10U;
        const std::vector<uint8_t> src = MakeDeterministicBytes(K * symBytes, 0xCAFE1010U);
        RaptorQ::Encoder<const uint8_t*, uint8_t*> pub_enc(
            src.data(), src.data() + src.size(), symBytes, symBytes, 16U * 1024U * 1024U);
        TEST_ASSERT(static_cast<bool>(pub_enc));
        pub_enc.precompute(1U, false);

        std::vector<uint8_t> pub_rep(4U * symBytes);
        for (uint16_t r = 0U; r < 4U; ++r) {
            uint8_t* out_it = pub_rep.data() + static_cast<size_t>(r) * symBytes;
            TEST_ASSERT(pub_enc.encode(out_it, out_it + symBytes, K + r, 0U) == symBytes);
        }

        std::vector<std::pair<uint32_t, const uint8_t*>> rx;
        for (uint16_t s = 3U; s < K; ++s) {
            rx.emplace_back(s, src.data() + static_cast<size_t>(s) * symBytes);
        }
        for (uint16_t r = 0U; r < 4U; ++r) {
            rx.emplace_back(K + r, pub_rep.data() + static_cast<size_t>(r) * symBytes);
        }
        RaptorQDecodeResult dec_res{};
        TEST_ASSERT(native_rq.DecodeBlock(K, symBytes, rx, false, dec_res));
        TEST_ASSERT(dec_res.full_block_recovered);
        TEST_ASSERT(dec_res.symbols_flat == src);
    }

    return true;
}

bool TestRaptorQSmallKPadding() {
    RaptorQRfc6330Codec codec(16U);
    constexpr uint16_t symBytes = 96U;

    for (uint16_t K : {uint16_t{1U}, uint16_t{4U}, uint16_t{9U}}) {
        const uint16_t R = static_cast<uint16_t>(K + 4U);
        const size_t total_bytes = static_cast<size_t>(K) * symBytes;
        const std::vector<uint8_t> src =
            MakeDeterministicBytes(total_bytes, 0xDEAD0000U + K);
        std::vector<uint8_t> rep(static_cast<size_t>(R) * symBytes);
        TEST_ASSERT(codec.EncodeBlock(K, R, symBytes, src.data(), rep.data()));

        // Cross-check repair symbols bit-for-bit against libRaptorQ::Impl::Encoder
        RaptorQ::Impl::Interleaver<const uint8_t*> interleave(
            src.data(), src.data() + total_bytes, symBytes, 16U * 1024U * 1024U, symBytes);
        RaptorQ::Impl::Encoder<const uint8_t*, uint8_t*> lib_enc(interleave, 0U);
        TEST_ASSERT(lib_enc.generate_symbols());
        for (uint16_t r = 0U; r < R; ++r) {
            std::vector<uint8_t> expected_sym(symBytes, 0U);
            uint8_t* out_it = expected_sym.data();
            TEST_ASSERT(lib_enc.Enc(static_cast<uint32_t>(K) + r, out_it, out_it + symBytes) ==
                        symBytes);
            TEST_ASSERT(std::memcmp(expected_sym.data(),
                                    rep.data() + static_cast<size_t>(r) * symBytes,
                                    symBytes) == 0);
        }

        // Pure repair recovery (ALL systematic symbols erased!)
        {
            std::vector<std::pair<uint32_t, const uint8_t*>> rx;
            for (uint16_t r = 0U; r < R; ++r) {
                rx.emplace_back(static_cast<uint32_t>(K) + r,
                                rep.data() + static_cast<size_t>(r) * symBytes);
            }
            RaptorQDecodeResult res{};
            TEST_ASSERT(codec.DecodeBlock(K, symBytes, rx, false, res));
            TEST_ASSERT(res.full_block_recovered);
            TEST_ASSERT(res.newly_recovered_source == K);
            TEST_ASSERT(res.symbols_flat == src);
        }

        // Partial recovery test for K=4 and K=9 when rx < K (Stage 2 RREF with K'-K zero-padding)
        if (K >= 4U) {
            std::vector<std::pair<uint32_t, const uint8_t*>> rx_under;
            // Drop first 2 systematic symbols, supply 1 repair symbol (total_rx = K - 1 < K)
            for (uint16_t s = 2U; s < K; ++s) {
                rx_under.emplace_back(s, src.data() + static_cast<size_t>(s) * symBytes);
            }
            rx_under.emplace_back(static_cast<uint32_t>(K), rep.data());
            RaptorQDecodeResult res{};
            (void)codec.DecodeBlock(K, symBytes, rx_under, true, res);
            TEST_ASSERT(!res.full_block_recovered);
            TEST_ASSERT(res.used_partial_rref);
            // Zero corrupted false positives: every recovered symbol must match src bit-for-bit!
            for (uint16_t s = 0U; s < K; ++s) {
                if (res.recovered_mask[s] != 0U) {
                    TEST_ASSERT(std::memcmp(
                                    res.symbols_flat.data() + static_cast<size_t>(s) * symBytes,
                                    src.data() + static_cast<size_t>(s) * symBytes,
                                    symBytes) == 0);
                }
            }
        }
    }
    return true;
}

bool TestRaptorQPartialRecoveryWhereLibRaptorQFails() {
    RaptorQRfc6330Codec codec(16U);
    constexpr uint16_t K = 40U;
    constexpr uint16_t R = 1800U;
    constexpr uint16_t symBytes = 128U;

    const std::vector<uint8_t> src =
        MakeDeterministicBytes(static_cast<size_t>(K) * symBytes, 0x31415926U);
    std::vector<uint8_t> rep(static_cast<size_t>(R) * symBytes);
    TEST_ASSERT(codec.EncodeBlock(K, R, symBytes, src.data(), rep.data()));

    // Erase 6 systematic symbols {0, 3, 7, 9, 10, 29} (34 systematic symbols received).
    auto is_erased = [](uint16_t s) noexcept {
        return s == 0U || s == 3U || s == 7U || s == 9U || s == 10U || s == 29U;
    };

    // Case A: Under-received (rx = 37 < K = 40): 34 systematic + 3 repair symbols {1236, 1502, 1231}
    // where libRaptorQ::Impl::Decoder returns false, allow_partial_decode=false recovers 0,
    // and RREF recovers {3, 10, 29} bit-for-bit with 0 corrupted!
    {
        std::vector<std::pair<uint32_t, const uint8_t*>> rx;
        for (uint16_t s = 0U; s < K; ++s) {
            if (!is_erased(s)) {
                rx.emplace_back(s, src.data() + static_cast<size_t>(s) * symBytes);
            }
        }
        for (uint16_t r : {uint16_t{1236U}, uint16_t{1502U}, uint16_t{1231U}}) {
            rx.emplace_back(static_cast<uint32_t>(K) + r,
                            rep.data() + static_cast<size_t>(r) * symBytes);
        }
        TEST_ASSERT(rx.size() == 37U);

        // libRaptorQ MUST return false
        {
            RaptorQ::Impl::Decoder<const uint8_t*> lib_dec(K, symBytes);
            for (const auto& [esi, ptr] : rx) {
                const uint8_t* it = ptr;
                TEST_ASSERT(lib_dec.add_symbol(it, it + symBytes, esi));
            }
            TEST_ASSERT(!lib_dec.decode());
        }

        // Native with allow_partial_decode == false MUST NOT recover anything
        {
            RaptorQDecodeResult res_off{};
            TEST_ASSERT(!codec.DecodeBlock(K, symBytes, rx, false, res_off));
            TEST_ASSERT(!res_off.full_block_recovered);
            TEST_ASSERT(res_off.newly_recovered_source == 0U);
        }

        // Native with allow_partial_decode == true MUST salvage erased symbols bit-for-bit!
        {
            RaptorQDecodeResult res_on{};
            TEST_ASSERT(codec.DecodeBlock(K, symBytes, rx, true, res_on));
            TEST_ASSERT(!res_on.full_block_recovered);
            TEST_ASSERT(res_on.used_partial_rref);
            TEST_ASSERT(res_on.newly_recovered_source == 3U);

            size_t corrupted = 0U;
            for (uint16_t s = 0U; s < K; ++s) {
                if (res_on.recovered_mask[s] != 0U) {
                    if (std::memcmp(
                            res_on.symbols_flat.data() + static_cast<size_t>(s) * symBytes,
                            src.data() + static_cast<size_t>(s) * symBytes,
                            symBytes) != 0) {
                        ++corrupted;
                    }
                }
            }
            TEST_ASSERT(corrupted == 0U);
            std::cout << "  [Info] RREF under-received (rx=37/40): salvaged "
                      << res_on.newly_recovered_source << "/6 erased symbols (0 corrupted)\n";
        }
    }

    // Case B: Rank-deficient block with rx = 42 > K = 40 (34 systematic + 8 repairs that all
    // have zero dependency on symbol 0, so rank(A_rx) = 62 < L = 63!).
    // libRaptorQ fails completely, whereas RREF salvages all 5 other erased symbols bit-for-bit!
    {
        std::vector<std::pair<uint32_t, const uint8_t*>> rx;
        for (uint16_t s = 0U; s < K; ++s) {
            if (!is_erased(s)) {
                rx.emplace_back(s, src.data() + static_cast<size_t>(s) * symBytes);
            }
        }
        for (uint16_t r : {uint16_t{180U}, uint16_t{234U}, uint16_t{424U}, uint16_t{543U},
                           uint16_t{890U}, uint16_t{1231U}, uint16_t{1236U}, uint16_t{1502U}}) {
            rx.emplace_back(static_cast<uint32_t>(K) + r,
                            rep.data() + static_cast<size_t>(r) * symBytes);
        }
        TEST_ASSERT(rx.size() == 42U);

        // libRaptorQ MUST return false due to rank < L
        {
            RaptorQ::Impl::Decoder<const uint8_t*> lib_dec(K, symBytes);
            for (const auto& [esi, ptr] : rx) {
                const uint8_t* it = ptr;
                TEST_ASSERT(lib_dec.add_symbol(it, it + symBytes, esi));
            }
            TEST_ASSERT(!lib_dec.decode());
        }

        // allow_partial_decode == false MUST NOT recover anything
        {
            RaptorQDecodeResult res_off{};
            TEST_ASSERT(!codec.DecodeBlock(K, symBytes, rx, false, res_off));
            TEST_ASSERT(!res_off.full_block_recovered);
            TEST_ASSERT(res_off.newly_recovered_source == 0U);
        }

        // allow_partial_decode == true salvages all 5 spanned holes while leaving hole 0 erased
        {
            RaptorQDecodeResult res_on{};
            TEST_ASSERT(codec.DecodeBlock(K, symBytes, rx, true, res_on));
            TEST_ASSERT(!res_on.full_block_recovered);
            TEST_ASSERT(res_on.used_partial_rref);
            TEST_ASSERT(res_on.rref_rank == 62U && res_on.l_dim == 63U);
            TEST_ASSERT(res_on.newly_recovered_source == 5U);
            TEST_ASSERT(res_on.recovered_mask[0] == 0U);

            size_t corrupted = 0U;
            for (uint16_t s = 0U; s < K; ++s) {
                if (res_on.recovered_mask[s] != 0U) {
                    if (std::memcmp(
                            res_on.symbols_flat.data() + static_cast<size_t>(s) * symBytes,
                            src.data() + static_cast<size_t>(s) * symBytes,
                            symBytes) != 0) {
                        ++corrupted;
                    }
                }
            }
            TEST_ASSERT(corrupted == 0U);
            std::cout << "  [Info] RREF rank-deficient (rx=42/40, rank=" << res_on.rref_rank
                      << "/" << res_on.l_dim << "): salvaged " << res_on.newly_recovered_source
                      << "/6 erased symbols (0 corrupted)\n";
        }
    }

    return true;
}

bool TestOptionBHysteresisAndAduiVbr3Framing() {
    // 1) Option B hysteresis: RS_256 -> RAPTORQ -> RS_256 with Delta_N_hyst = 15 (240..255)
    {
        OptionBConfig cfg{};
        cfg.mode = OptionBCodecMode::AUTO;
        cfg.rs_matrix = RsMatrixType::RFC6865_VANDERMONDE;
        cfg.ewma_alpha = 0.5;
        OptionBDispatcher disp(cfg);

        TEST_ASSERT(disp.SelectCodec(130U, 50U) == ActiveBlockCodec::RS_256);  // N=180
        TEST_ASSERT(disp.SelectCodec(220U, 80U) == ActiveBlockCodec::RS_256);  // EWMA=240 <= 255
        TEST_ASSERT(disp.SelectCodec(220U, 80U) == ActiveBlockCodec::RAPTORQ); // EWMA=270 > 255
        TEST_ASSERT(disp.switch_count() == 1U);

        // Inside hysteresis band [241..255] must stay RAPTORQ
        TEST_ASSERT(disp.SelectCodec(180U, 50U) == ActiveBlockCodec::RAPTORQ); // EWMA=250 > 240
        TEST_ASSERT(disp.SelectCodec(190U, 55U) == ActiveBlockCodec::RAPTORQ); // EWMA=247.5 > 240
        TEST_ASSERT(disp.switch_count() == 1U);

        // Drop N_req so EWMA <= 240 -> returns to RS_256
        TEST_ASSERT(disp.SelectCodec(150U, 40U) == ActiveBlockCodec::RS_256);  // EWMA=218.75 <= 240
        TEST_ASSERT(disp.switch_count() == 2U);
        TEST_ASSERT(disp.rs_blocks() == 3U);
        TEST_ASSERT(disp.rq_blocks() == 3U);
    }

    // 2) Standard 1-ADU-per-symbol variable-length ADUI framing & recovery
    Gf256RsCodec rs_codec(16U);
    RaptorQRfc6330Codec rq_codec(16U);
    {
        OptionBDispatcher disp(OptionBConfig{});
        const std::array<size_t, 5> lens{100U, 1300U, 450U, 75U, 900U};
        std::vector<SourceAduInput> adus(lens.size());
        for (size_t i = 0U; i < lens.size(); ++i) {
            adus[i].flow_id = 3U;
            adus[i].payload = MakeDeterministicBytes(lens[i], static_cast<uint32_t>(0x100U + i));
        }

        EncodedAduiBlock enc{};
        TEST_ASSERT(AduiBlockCodec::EncodeBlock(
            11U, adus, 3U, 0U, 1U, disp, rs_codec, rq_codec, enc));
        TEST_ASSERT(enc.k_sym == 5U);
        TEST_ASSERT(enc.sym_bytes == 1303U);  // max(L_i + 3)
        TEST_ASSERT(enc.sid == FecSchemeId::RFC6865_VANDERMONDE_RS256);
        TEST_ASSERT(enc.repair_packets.size() == 3U);

        // Lose ADUs 1 (1300 B) and 4 (900 B), recover using 2 repair packets
        std::vector<std::pair<uint32_t, const uint8_t*>> rx;
        std::vector<uint8_t> tmp_sym;
        std::vector<std::vector<uint8_t>> local_syms(enc.k_sym);
        for (size_t i = 0U; i < adus.size(); ++i) {
            if (i == 1U || i == 4U) {
                continue;
            }
            TEST_ASSERT(AduiBlockCodec::SerializeAduToAduiSymbols(
                adus[i].flow_id, adus[i].payload.data(), adus[i].payload.size(), enc.sym_bytes, tmp_sym));
            local_syms[i] = tmp_sym;
            rx.emplace_back(static_cast<uint32_t>(i), local_syms[i].data());
        }
        RepairFecHeader rh0{};
        RepairFecHeader rh1{};
        TEST_ASSERT(AduiBlockCodec::UnpackRepairPacket(
            enc.repair_packets[0].data(), enc.repair_packets[0].size(), rh0, rx));
        TEST_ASSERT(AduiBlockCodec::UnpackRepairPacket(
            enc.repair_packets[2].data(), enc.repair_packets[2].size(), rh1, rx));

        AduiDecodeSummary sum{};
        TEST_ASSERT(AduiBlockCodec::DecodeBlock(
            enc.k_sym, enc.r_sym, enc.sym_bytes, enc.sid, false, rx, {}, true, rs_codec, rq_codec, sum));
        TEST_ASSERT(sum.full_block_recovered);
        TEST_ASSERT(sum.recovered_adus.size() == 5U);
        for (size_t i = 0U; i < 5U; ++i) {
            TEST_ASSERT(sum.recovered_adus[i].flow_id == 3U);
            TEST_ASSERT(sum.recovered_adus[i].payload == adus[i].payload);
        }
    }

    // 3) VBR-3 fixed-symbol chunking (T = 160 B, m_pack = 4) + partial ADUI extraction!
    {
        OptionBConfig cfg{};
        cfg.mode = OptionBCodecMode::HARD_RAPTORQ;
        OptionBDispatcher disp(cfg);

        const std::array<size_t, 5> lens{120U, 500U, 950U, 200U, 400U};
        std::vector<SourceAduInput> adus(lens.size());
        for (size_t i = 0U; i < lens.size(); ++i) {
            adus[i].flow_id = 2U;
            adus[i].payload = MakeDeterministicBytes(lens[i], static_cast<uint32_t>(0x900U + i));
        }

        // Expected chunks for T=160:
        //   ADU0: ceil(123/160)=1 (ESI 0)
        //   ADU1: ceil(503/160)=4 (ESI 1..4)
        //   ADU2: ceil(953/160)=6 (ESI 5..10)
        //   ADU3: ceil(203/160)=2 (ESI 11..12)
        //   ADU4: ceil(403/160)=3 (ESI 13..15)
        //   Total K_sym = 16
        EncodedAduiBlock enc{};
        TEST_ASSERT(AduiBlockCodec::EncodeBlock(
            22U, adus, 10U, 160U, 4U, disp, rs_codec, rq_codec, enc));
        TEST_ASSERT(enc.k_sym == 16U);
        TEST_ASSERT(enc.sym_bytes == 160U);
        TEST_ASSERT(enc.sid == FecSchemeId::RFC6330_RAPTORQ);
        TEST_ASSERT(enc.repair_packets.size() == 3U);  // 4 + 4 + 2 symbols

        // Full recovery test using received systematic ADUs 0, 1, 4 + packed repair pkts 0, 1
        {
            std::vector<std::pair<uint32_t, const uint8_t*>> rx;
            std::vector<std::vector<uint8_t>> sym_storage;
            std::vector<SourceAduWireEntry> known_spans;
            for (size_t i : {size_t{0U}, size_t{1U}, size_t{4U}}) {
                std::vector<uint8_t> chunks;
                TEST_ASSERT(AduiBlockCodec::SerializeAduToAduiSymbols(
                    adus[i].flow_id, adus[i].payload.data(), adus[i].payload.size(), 160U, chunks));
                const size_t base_idx = sym_storage.size();
                for (uint16_t c = 0U; c < enc.adu_entries[i].num_symbols; ++c) {
                    sym_storage.emplace_back(chunks.begin() + c * 160U,
                                             chunks.begin() + (c + 1U) * 160U);
                }
                for (uint16_t c = 0U; c < enc.adu_entries[i].num_symbols; ++c) {
                    rx.emplace_back(enc.adu_entries[i].esi + c, sym_storage[base_idx + c].data());
                }
                known_spans.push_back(enc.adu_entries[i]);
            }
            RepairFecHeader rh{};
            TEST_ASSERT(AduiBlockCodec::UnpackRepairPacket(
                enc.repair_packets[0].data(), enc.repair_packets[0].size(), rh, rx));
            TEST_ASSERT(AduiBlockCodec::UnpackRepairPacket(
                enc.repair_packets[1].data(), enc.repair_packets[1].size(), rh, rx));
            TEST_ASSERT(AduiBlockCodec::UnpackRepairPacket(
                enc.repair_packets[2].data(), enc.repair_packets[2].size(), rh, rx));

            AduiDecodeSummary sum{};
            TEST_ASSERT(AduiBlockCodec::DecodeBlock(
                enc.k_sym, enc.r_sym, enc.sym_bytes, enc.sid, true, rx, known_spans, true, rs_codec, rq_codec, sum));
            TEST_ASSERT(sum.full_block_recovered);
            TEST_ASSERT(sum.recovered_adus.size() == 5U);
            for (size_t i = 0U; i < 5U; ++i) {
                TEST_ASSERT(sum.recovered_adus[i].payload == adus[i].payload);
            }
        }

        // Partial VBR-3 ADUI extraction:
        // Suppose ADU 0 (ESI 0) is MISSING, ADU 1 (ESI 1..4) is PRESENT (provides anchor ESI 5),
        // ADU 2 (ESI 5..10) has only ESIs 5..9 (missing ESI 10 -> incomplete!),
        // and ADU 3 (ESI 11..12) is PRESENT/RECOVERED (and anchors ESI 13), while ADU 4 (ESI 13..15) is RECOVERED!
        {
            std::vector<uint8_t> partial_mask(enc.k_sym, 1U);
            partial_mask[0] = 0U;   // ADU 0 missing
            partial_mask[10] = 0U;  // ADU 2 missing last chunk
            std::vector<SourceAduWireEntry> known_spans{enc.adu_entries[1]};
            std::vector<RecoveredAdu> out_adus;
            AduiBlockCodec::ExtractCompleteAdus(
                enc.k_sym, 160U, true, partial_mask, enc.source_symbols_flat, known_spans, out_adus);
            // Must extract ADU 1, ADU 3, and ADU 4 cleanly while skipping incomplete ADU 0 and ADU 2!
            TEST_ASSERT(out_adus.size() == 3U);
            TEST_ASSERT(out_adus[0].start_esi == enc.adu_entries[1].esi);
            TEST_ASSERT(out_adus[0].payload == adus[1].payload);
            TEST_ASSERT(out_adus[1].start_esi == enc.adu_entries[3].esi);
            TEST_ASSERT(out_adus[1].payload == adus[3].payload);
            TEST_ASSERT(out_adus[2].start_esi == enc.adu_entries[4].esi);
            TEST_ASSERT(out_adus[2].payload == adus[4].payload);
        }
    }

    return true;
}

bool TestAlFecWireAndRfc3611CompoundRtcpXr() {
    // 1) 4 B Source FEC Payload ID trailer
    {
        std::vector<uint8_t> pkt = MakeDeterministicBytes(100U, 0x1122U);
        AppendSourceFecTrailer(pkt, 0x1234U, 0x002AU);
        TEST_ASSERT(pkt.size() == 104U);
        size_t adu_len = 0U;
        SourceFecTrailer tr{};
        TEST_ASSERT(SplitSourcePacketWithTrailer(pkt.data(), pkt.size(), adu_len, tr));
        TEST_ASSERT(adu_len == 100U);
        TEST_ASSERT(tr.sbn == 0x1234U);
        TEST_ASSERT(tr.esi == 0x002AU);
    }

    // 2) 8 B Repair Header (6 B Format A + 2 B FSSI)
    for (FecSchemeId sid : {FecSchemeId::RFC6865_VANDERMONDE_RS256,
                            FecSchemeId::RFC6330_RAPTORQ,
                            FecSchemeId::CAUCHY_RS256}) {
        RepairFecHeader rh{};
        rh.sbn = 0xBEEFU;
        rh.esi = 350U;
        rh.sbl_k = 300U;
        rh.sid = sid;
        rh.sym_bytes = 1316U;

        std::vector<uint8_t> pkt(kRepairFecHeaderBytes + 3U * 1316U, 0x42U);
        TEST_ASSERT(PackRepairFecHeader(pkt.data(), rh) == 8U);

        RepairFecHeader parsed{};
        size_t g = 0U;
        TEST_ASSERT(ParseRepairFecPacket(pkt.data(), pkt.size(), parsed, g));
        TEST_ASSERT(parsed.sbn == rh.sbn);
        TEST_ASSERT(parsed.esi == rh.esi);
        TEST_ASSERT(parsed.sbl_k == rh.sbl_k);
        TEST_ASSERT(parsed.sid == rh.sid);
        TEST_ASSERT(parsed.sym_bytes == rh.sym_bytes);
        TEST_ASSERT(g == 3U);

        // Corrupt packet length (not multiple of T) must fail
        TEST_ASSERT(!ParseRepairFecPacket(pkt.data(), pkt.size() - 1U, parsed, g));
    }

    // 3) Compact 14 B Heartbeat
    {
        CompactHeartbeat14B hb{};
        hb.set_emergency_alert(true);
        hb.ue_id = 4U;
        hb.ap_id = 2U;
        hb.report_seq = 99U;
        hb.flow_bitmap = 0x0000000DU;
        hb.rssi_dbm_x100 = -6150;

        std::array<uint8_t, 14> buf{};
        TEST_ASSERT(PackCompactHeartbeat14B(buf.data(), hb) == 14U);
        TEST_ASSERT((buf[0] & 0x8FU) == 0x83U);
        TEST_ASSERT(DetectUplinkFeedbackKind(buf.data(), buf.size()) ==
                    UplinkFeedbackKind::COMPACT_HEARTBEAT_14B);

        CompactHeartbeat14B out{};
        TEST_ASSERT(ParseCompactHeartbeat14B(buf.data(), buf.size(), out));
        TEST_ASSERT(out.emergency_alert());
        TEST_ASSERT(out.ue_id == 4U);
        TEST_ASSERT(out.ap_id == 2U);
        TEST_ASSERT(out.report_seq == 99U);
        TEST_ASSERT(out.flow_bitmap == 0x0000000DU);
        TEST_ASSERT(out.rssi_dbm_x100 == -6150);
    }

    // 4) Compact 40 B Diagnostic (F = 1)
    {
        CompactDiagReport rep{};
        rep.frag_idx = 0U;
        rep.num_frags = 1U;
        rep.ue_id = 7U;
        rep.ap_id = 1U;
        rep.report_seq = 512U;
        rep.snr_db_x100 = 2345;
        rep.rssi_dbm_x100 = -5820;
        rep.flow_bitmap_lo16 = 0x0003U;
        CompactDiagFlowItem it{};
        it.flow_id = 1U;
        it.pre_fec_loss_permille = 125U;
        it.failed_blocks = 1U;
        it.observed_blocks = 10U;
        it.obs_sys_pkts = 400U;
        it.erased_sys_pkts = 50U;
        it.max_burst_run = 6U;
        it.mean_burst_run_x100 = 215U;
        it.min_symbol_surplus_x10 = -20;
        it.block_erasure_var_x10000 = 420U;
        it.active_codec_id = 1U;
        it.rx_max_layer_seen = 3U;
        it.rx_repair_pkts_obs = 140U;
        it.recovered_blocks = 9U;
        rep.items.push_back(it);

        std::vector<uint8_t> buf;
        TEST_ASSERT(PackCompactDiagReport(buf, rep) == 40U);
        TEST_ASSERT((buf[0] & 0x8FU) == 0x03U);
        TEST_ASSERT(DetectUplinkFeedbackKind(buf.data(), buf.size()) ==
                    UplinkFeedbackKind::COMPACT_DIAGNOSTIC);

        CompactDiagReport out{};
        TEST_ASSERT(ParseCompactDiagReport(buf.data(), buf.size(), out));
        TEST_ASSERT(out.ue_id == 7U);
        TEST_ASSERT(out.snr_db_x100 == 2345);
        TEST_ASSERT(out.rssi_dbm_x100 == -5820);
        TEST_ASSERT(out.items.size() == 1U);
        TEST_ASSERT(out.items[0].pre_fec_loss_permille == 125U);
        TEST_ASSERT(out.items[0].min_symbol_surplus_x10 == -20);
        TEST_ASSERT(out.items[0].active_codec_id == 1U);
        TEST_ASSERT(out.items[0].rx_max_layer_seen == 3U);
        TEST_ASSERT(out.items[0].rx_repair_pkts_obs == 140U);
        TEST_ASSERT(out.items[0].recovered_blocks == 9U);
    }

    // 5) Genuine 96 B Compound RFC 3550 RR + SDES + RFC 3611 XR BT=7
    {
        CompoundRtcpXrReport xr{};
        xr.sender_ssrc = 0x53450003U;
        xr.source_ssrc = 0x53440001U;
        xr.fraction_lost = ScaleRfc3611Fraction(0.125);
        xr.cum_lost = 42U;
        xr.ext_high_seq = 0x00010555U;
        xr.jitter_90k = 180U;
        xr.cname = FormatRfc3550SdesCname(3U, 2U);
        xr.loss_rate = ScaleRfc3611Fraction(0.125);
        xr.discard_rate = ScaleRfc3611Fraction(0.01);
        xr.burst_density = 64U;
        xr.gap_density = 4U;
        xr.burst_duration_ms = 24U;
        xr.gap_duration_ms = 980U;
        xr.signal_level_dbm = ClampRfc3611Dbm(-58.3);
        xr.noise_level_dbm = ClampRfc3611Dbm(-92.1);

        const std::array<uint8_t, 96> pkt = PackCompoundRtcpXr96B(xr);
        TEST_ASSERT(pkt.size() == 96U);
        TEST_ASSERT(pkt[0] == 0x81U && pkt[1] == 201U && ReadBe16(pkt.data() + 2U) == 7U);
        TEST_ASSERT(pkt[32] == 0x81U && pkt[33] == 202U && ReadBe16(pkt.data() + 34U) == 4U);
        TEST_ASSERT(pkt[40] == 1U && pkt[41] == 7U);
        TEST_ASSERT(pkt[52] == 0x80U && pkt[53] == 207U && ReadBe16(pkt.data() + 54U) == 10U);
        TEST_ASSERT(pkt[60] == 7U && ReadBe16(pkt.data() + 62U) == 8U);
        TEST_ASSERT(DetectUplinkFeedbackKind(pkt.data(), pkt.size()) ==
                    UplinkFeedbackKind::RFC3611_COMPOUND_RTCP_XR);

        CompoundRtcpXrReport parsed{};
        TEST_ASSERT(ParseCompoundRtcpXr96B(pkt.data(), pkt.size(), parsed));
        TEST_ASSERT(parsed.sender_ssrc == xr.sender_ssrc);
        TEST_ASSERT(parsed.source_ssrc == xr.source_ssrc);
        TEST_ASSERT(parsed.fraction_lost == 32U);
        TEST_ASSERT(parsed.cum_lost == 42U);
        TEST_ASSERT(parsed.ext_high_seq == 0x00010555U);
        TEST_ASSERT(parsed.cname == "ue3@ap2");
        TEST_ASSERT(parsed.loss_rate == 32U);
        TEST_ASSERT(parsed.signal_level_dbm == -58);
        TEST_ASSERT(parsed.noise_level_dbm == -92);
        TEST_ASSERT(parsed.rerl == 127U);
    }

    // 6) NorthboundCapControlHeader (8 B, 0x4E42), LoopbackShim, Virtual IP, Raw IPv4+UDP
    {
        NorthboundCapControlHeader cap{};
        cap.flow_id = 2U;
        cap.capped_repair_layers = kNorthboundGateSource;
        cap.tx_headroom = 450U;
        std::array<uint8_t, 8> cbuf{};
        TEST_ASSERT(PackNorthboundCapControl(cbuf.data(), cap) == 8U);
        NorthboundCapControlHeader c_out{};
        TEST_ASSERT(ParseNorthboundCapControl(cbuf.data(), cbuf.size(), c_out));
        TEST_ASSERT(c_out.flow_id == 2U);
        TEST_ASSERT(c_out.is_source_gated());
        TEST_ASSERT(c_out.tx_headroom == 450U);

        std::array<uint8_t, 2> sbuf{};
        TEST_ASSERT(PackLoopbackShim(sbuf.data(), true, 3U) == 2U);
        LoopbackShimHeader sh{};
        TEST_ASSERT(ParseLoopbackShim(sbuf.data(), sbuf.size(), sh));
        TEST_ASSERT(sh.is_repair && sh.layer_idx_0based == 3U);

        const uint32_t vip = MakeVirtualLayerIpv4Host(4U, 3U);  // 10.254.4.2
        uint8_t fid = 0U;
        uint8_t lid = 0U;
        TEST_ASSERT(ParseVirtualLayerIpv4Host(vip, fid, lid));
        TEST_ASSERT(fid == 4U && lid == 3U);

        // Even and odd payload length RFC 1071 IPv4 + UDP checksum tests
        for (size_t plen : {size_t{25U}, size_t{64U}, size_t{1317U}}) {
            const std::vector<uint8_t> payload = MakeDeterministicBytes(plen, static_cast<uint32_t>(plen));
            RawIpv4UdpParams p{};
            p.src_ip_host = vip;
            p.dst_ip_host = 0xEFC00402U;  // 239.192.4.2
            p.src_port = 40001U;
            p.dst_port = 5001U;
            p.dscp = kDscpCs4AcVi;
            p.ttl = 1U;
            std::vector<uint8_t> raw;
            TEST_ASSERT(BuildRawIpv4UdpPacket(p, payload.data(), payload.size(), raw) ==
                        28U + plen);
            TEST_ASSERT(raw[1] == kIpTosCs4AcVi);
            TEST_ASSERT(VerifyRawIpv4UdpPacketChecksums(raw.data(), raw.size()));
            // Flipping a payload byte invalidates UDP checksum
            raw.back() ^= 0x01U;
            TEST_ASSERT(!VerifyRawIpv4UdpPacketChecksums(raw.data(), raw.size()));
        }
    }

    return true;
}

bool TestCodecCpuMicrosecondBenchmark() {
    using Clock = std::chrono::steady_clock;

    // 1) Measure SIMD vs Scalar throughput for Gf256MulAddRow on 1316 B rows
    {
        constexpr size_t kRowLen = 1316U;
        constexpr size_t kIters = 200000U;
        const std::vector<uint8_t> src = MakeDeterministicBytes(kRowLen, 0x1234U);
        std::vector<uint8_t> dst = MakeDeterministicBytes(kRowLen, 0x5678U);

        const auto t0 = Clock::now();
        for (size_t it = 0U; it < kIters; ++it) {
            Gf256MulAddRow(dst.data(), src.data(), static_cast<uint8_t>((it % 253U) + 2U), kRowLen);
        }
        const auto t1 = Clock::now();
        const double simd_sec = std::chrono::duration<double>(t1 - t0).count();
        const double simd_gbps = (static_cast<double>(kIters) * kRowLen) / (simd_sec * 1e9);

        const auto t2 = Clock::now();
        for (size_t it = 0U; it < kIters; ++it) {
            Gf256MulAddRowScalar(
                dst.data(), src.data(), static_cast<uint8_t>((it % 253U) + 2U), kRowLen);
        }
        const auto t3 = Clock::now();
        const double scalar_sec = std::chrono::duration<double>(t3 - t2).count();
        const double scalar_gbps = (static_cast<double>(kIters) * kRowLen) / (scalar_sec * 1e9);

        std::cout << std::fixed << std::setprecision(2)
                  << "  [Bench] Gf256MulAddRow (1316 B, backend=" << Gf256ActiveBackendName()
                  << "): SIMD=" << simd_gbps << " GB/s, Scalar=" << scalar_gbps
                  << " GB/s (speedup=" << (simd_gbps / std::max(scalar_gbps, 1e-9)) << "x)\n";
        TEST_ASSERT(dst.size() == kRowLen);
    }

    // 2) Codec encode_us & decode_us for K=35, R=15, 1300 B (5 erasures = ~14% loss)
    constexpr uint16_t K = 35U;
    constexpr uint16_t R = 15U;
    constexpr uint16_t T = 1300U;
    constexpr size_t kBenchIters = 300U;

    const std::vector<uint8_t> src =
        MakeDeterministicBytes(static_cast<size_t>(K) * T, 0x7F7F7F7FU);
    std::vector<uint8_t> rep(static_cast<size_t>(R) * T);

    Gf256RsCodec rs_codec(16U);
    RaptorQRfc6330Codec rq_codec(16U);

    // Warm caches
    TEST_ASSERT(rs_codec.EncodeBlock(K, R, T, RsMatrixType::RFC6865_VANDERMONDE, src.data(), rep.data()));
    TEST_ASSERT(rs_codec.EncodeBlock(K, R, T, RsMatrixType::CAUCHY, src.data(), rep.data()));
    TEST_ASSERT(rq_codec.EncodeBlock(K, R, T, src.data(), rep.data()));

    auto build_rx_5_erased = [&](const std::vector<uint8_t>& rep_buf) {
        std::vector<std::pair<uint32_t, const uint8_t*>> rx;
        rx.reserve(K + 2U);
        for (uint16_t s = 5U; s < K; ++s) {
            rx.emplace_back(s, src.data() + static_cast<size_t>(s) * T);
        }
        for (uint16_t r = 0U; r < 6U; ++r) {
            rx.emplace_back(K + r, rep_buf.data() + static_cast<size_t>(r) * T);
        }
        return rx;
    };

    for (RsMatrixType mtype : {RsMatrixType::RFC6865_VANDERMONDE, RsMatrixType::CAUCHY}) {
        const auto e0 = Clock::now();
        for (size_t it = 0U; it < kBenchIters; ++it) {
            TEST_ASSERT(rs_codec.EncodeBlock(K, R, T, mtype, src.data(), rep.data()));
        }
        const auto e1 = Clock::now();
        const double enc_us =
            std::chrono::duration<double, std::micro>(e1 - e0).count() / kBenchIters;

        const auto rx = build_rx_5_erased(rep);
        RsDecodeResult res{};
        const auto d0 = Clock::now();
        for (size_t it = 0U; it < kBenchIters; ++it) {
            TEST_ASSERT(rs_codec.DecodeBlock(K, R, T, mtype, rx, false, res));
        }
        const auto d1 = Clock::now();
        const double dec_us =
            std::chrono::duration<double, std::micro>(d1 - d0).count() / kBenchIters;
        TEST_ASSERT(res.symbols_flat == src);

        std::cout << std::fixed << std::setprecision(2)
                  << "  [Bench] RS_256 (" << RsMatrixTypeToString(mtype)
                  << ", K=35, R=15, 1300B, 5 erasures): encode_us=" << enc_us
                  << " us, decode_us=" << dec_us << " us\n";
    }

    {
        const auto e0 = Clock::now();
        for (size_t it = 0U; it < kBenchIters; ++it) {
            TEST_ASSERT(rq_codec.EncodeBlock(K, R, T, src.data(), rep.data()));
        }
        const auto e1 = Clock::now();
        const double enc_us =
            std::chrono::duration<double, std::micro>(e1 - e0).count() / kBenchIters;

        const auto rx = build_rx_5_erased(rep);
        RaptorQDecodeResult res{};
        const auto d0 = Clock::now();
        for (size_t it = 0U; it < kBenchIters; ++it) {
            TEST_ASSERT(rq_codec.DecodeBlock(K, T, rx, false, res));
        }
        const auto d1 = Clock::now();
        const double dec_us =
            std::chrono::duration<double, std::micro>(d1 - d0).count() / kBenchIters;
        TEST_ASSERT(res.symbols_flat == src);

        std::cout << std::fixed << std::setprecision(2)
                  << "  [Bench] RaptorQ Cached (RFC6330, K=35, R=15, 1300B, 5 erasures): encode_us="
                  << enc_us << " us, decode_us=" << dec_us << " us\n";
    }

    return true;
}

}  // namespace

int main() {
    struct TestEntry {
        const char* name;
        bool (*fn)();
    };

    const std::array<TestEntry, 8> tests{{
        {"TestGf256ArithmeticAndVectorOps", TestGf256ArithmeticAndVectorOps},
        {"TestCauchyAndVandermondeRs256AndSubBlockPartial",
         TestCauchyAndVandermondeRs256AndSubBlockPartial},
        {"TestRaptorQRfc6330TwoWayCrossCheckWithLibRaptorQ",
         TestRaptorQRfc6330TwoWayCrossCheckWithLibRaptorQ},
        {"TestRaptorQSmallKPadding", TestRaptorQSmallKPadding},
        {"TestRaptorQPartialRecoveryWhereLibRaptorQFails",
         TestRaptorQPartialRecoveryWhereLibRaptorQFails},
        {"TestOptionBHysteresisAndAduiVbr3Framing", TestOptionBHysteresisAndAduiVbr3Framing},
        {"TestAlFecWireAndRfc3611CompoundRtcpXr", TestAlFecWireAndRfc3611CompoundRtcpXr},
        {"TestCodecCpuMicrosecondBenchmark", TestCodecCpuMicrosecondBenchmark},
    }};

    size_t passed = 0U;
    for (const auto& t : tests) {
        std::cout << "[RUN ] " << t.name << "\n";
        if (!t.fn()) {
            std::cerr << "[FAIL] " << t.name << "\n";
            return 1;
        }
        std::cout << "[PASS] " << t.name << "\n";
        ++passed;
    }

    std::cout << "ALL " << passed << "/" << tests.size() << " FEC CODEC TESTS PASSED.\n";
    return 0;
}
