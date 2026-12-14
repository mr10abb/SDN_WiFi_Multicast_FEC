#ifndef SDN_TESTBED_RAPTORQ_RFC6330_HPP
#define SDN_TESTBED_RAPTORQ_RFC6330_HPP

#include <cstddef>
#include <cstdint>
#include <list>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <utility>
#include <vector>

#include "rtp_probe_wire.hpp"

namespace sdn_testbed {

inline constexpr size_t kRfc6330OtiBytes = 12U;
inline constexpr size_t kRfc6330FecPayloadIdBytes = 4U;
inline constexpr uint16_t kRfc6330MaxK = 56403U;

struct Rfc6330Oti {
    uint64_t transfer_length = 0U;  // 40-bit F
    uint16_t symbol_size = 0U;      // T
    uint8_t source_blocks = 1U;     // Z
    uint16_t sub_blocks = 1U;       // N
    uint8_t alignment = 1U;         // Al

    uint64_t CommonRaw() const noexcept {
        return ((transfer_length & 0x000000FFFFFFFFFFULL) << 24U) |
               static_cast<uint64_t>(symbol_size);
    }

    uint32_t SchemeRaw() const noexcept {
        return (static_cast<uint32_t>(source_blocks) << 24U) |
               (static_cast<uint32_t>(sub_blocks) << 8U) |
               static_cast<uint32_t>(alignment);
    }
};

inline size_t PackRfc6330Oti(uint8_t* dst12, const Rfc6330Oti& oti) noexcept {
    if (dst12 == nullptr) {
        return 0U;
    }
    WriteBe64(dst12 + 0U, oti.CommonRaw());
    WriteBe32(dst12 + 8U, oti.SchemeRaw());
    return kRfc6330OtiBytes;
}

inline bool ParseRfc6330Oti(const uint8_t* src, size_t len, Rfc6330Oti& out) noexcept {
    out = Rfc6330Oti{};
    if (src == nullptr || len < kRfc6330OtiBytes) {
        return false;
    }
    const uint64_t common = ReadBe64(src + 0U);
    const uint32_t scheme = ReadBe32(src + 8U);
    out.transfer_length = common >> 24U;
    out.symbol_size = static_cast<uint16_t>(common & 0xFFFFU);
    out.source_blocks = static_cast<uint8_t>((scheme >> 24U) & 0xFFU);
    out.sub_blocks = static_cast<uint16_t>((scheme >> 8U) & 0xFFFFU);
    out.alignment = static_cast<uint8_t>(scheme & 0xFFU);
    return true;
}

inline size_t PackRfc6330FecPayloadId(uint8_t* dst4,
                                      uint8_t sbn,
                                      uint32_t esi) noexcept {
    if (dst4 == nullptr) {
        return 0U;
    }
    const uint32_t val =
        (static_cast<uint32_t>(sbn) << 24U) | (esi & 0x00FFFFFFU);
    WriteBe32(dst4, val);
    return kRfc6330FecPayloadIdBytes;
}

inline bool ParseRfc6330FecPayloadId(const uint8_t* src,
                                     size_t len,
                                     uint8_t& out_sbn,
                                     uint32_t& out_esi) noexcept {
    if (src == nullptr || len < kRfc6330FecPayloadIdBytes) {
        return false;
    }
    const uint32_t val = ReadBe32(src);
    out_sbn = static_cast<uint8_t>((val >> 24U) & 0xFFU);
    out_esi = val & 0x00FFFFFFU;
    return true;
}

struct Rfc6330Params {
    uint16_t k = 0U;
    uint16_t k_padded = 0U;
    uint16_t j = 0U;
    uint16_t s = 0U;
    uint16_t h = 0U;
    uint16_t w = 0U;
    uint16_t l = 0U;
    uint16_t p = 0U;
    uint16_t p1 = 0U;
    uint16_t u = 0U;
    uint16_t b = 0U;
};

struct Rfc6330Tuple {
    uint16_t d = 0U;
    uint16_t a = 0U;
    uint16_t b = 0U;
    uint16_t d1 = 0U;
    uint16_t a1 = 0U;
    uint16_t b1 = 0U;
};

struct RaptorQInactOp {
    enum class Kind : uint8_t {
        SWAP = 0U,
        SCALE = 1U,
        ADD = 2U,
        MUL_ADD = 3U,
    };
    Kind kind = Kind::ADD;
    uint8_t alpha = 1U;
    uint16_t dst = 0U;
    uint16_t src = 0U;
};

struct RaptorQPrecodePlan {
    Rfc6330Params params{};
    // (S + H) * L bytes: LDPC1 + I_S + LDPC2 rows (0..S-1) and HDPC + I_H rows (S..S+H-1)
    std::vector<uint8_t> precode_top_rows;
    // Precomputed LT/PI column indices for ISI = 0 .. K'-1
    std::vector<std::vector<uint16_t>> g_enc_indices;
    // Cached encoder inactivation op-tape & final column permutation
    bool enc_plan_valid = false;
    std::vector<RaptorQInactOp> enc_ops;
    std::vector<uint16_t> enc_c_perm;
};

struct RaptorQDecodeResult {
    bool full_block_recovered = false;
    bool used_partial_rref = false;
    uint16_t k_sym = 0U;
    uint16_t total_present_source = 0U;
    uint16_t newly_recovered_source = 0U;
    uint16_t rref_rank = 0U;
    uint16_t l_dim = 0U;
    std::vector<uint8_t> recovered_mask;  // length k_sym: 1 if received or recovered
    std::vector<uint8_t> symbols_flat;    // length k_sym * sym_bytes
};

class RaptorQRfc6330Codec {
public:
    explicit RaptorQRfc6330Codec(size_t lru_capacity = 16U);

    static bool ComputeParams(uint16_t k_sym, Rfc6330Params& out) noexcept;
    static uint32_t Rand(uint32_t y, uint8_t i, uint32_t m) noexcept;
    static uint16_t Deg(uint32_t v, uint16_t w) noexcept;
    static Rfc6330Tuple ComputeTuple(const Rfc6330Params& params, uint32_t isi) noexcept;
    static void GetGeneratorIndices(const Rfc6330Params& params,
                                    uint32_t isi,
                                    std::vector<uint16_t>& out_indices);

    // Generates r_sym repair symbols with ESIs [k_sym .. k_sym + r_sym - 1].
    bool EncodeBlock(uint16_t k_sym,
                     uint16_t r_sym,
                     uint16_t sym_bytes,
                     const uint8_t* source_flat,
                     uint8_t* repair_flat) const;

    // Dual-stage decoder:
    // Stage 1: Fast RFC 6330 Phase 1-5 inactivation solver when rx >= K.
    // Stage 2: Exact GF(2^8) Gauss-Jordan RREF Subspace-Projection Partial Decoder
    //          when allow_partial_decode == true and (rx < K or Stage 1 rank-deficient).
    bool DecodeBlock(uint16_t k_sym,
                     uint16_t sym_bytes,
                     const std::vector<std::pair<uint32_t, const uint8_t*>>& received_symbols,
                     bool allow_partial_decode,
                     RaptorQDecodeResult& out_result) const;

    size_t CacheSize() const;
    uint64_t CacheHits() const;
    uint64_t CacheMisses() const;
    void ClearCache();

private:
    std::shared_ptr<const RaptorQPrecodePlan> GetOrBuildPlan(uint16_t k_sym) const;
    static std::shared_ptr<const RaptorQPrecodePlan> BuildPlan(uint16_t k_sym);

    size_t lru_capacity_ = 16U;
    mutable std::mutex cache_mtx_;
    mutable std::list<std::pair<uint16_t, std::shared_ptr<const RaptorQPrecodePlan>>> lru_list_;
    mutable std::unordered_map<
        uint16_t,
        std::list<std::pair<uint16_t, std::shared_ptr<const RaptorQPrecodePlan>>>::iterator>
        lru_map_;
    mutable uint64_t cache_hits_ = 0U;
    mutable uint64_t cache_misses_ = 0U;
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_RAPTORQ_RFC6330_HPP
