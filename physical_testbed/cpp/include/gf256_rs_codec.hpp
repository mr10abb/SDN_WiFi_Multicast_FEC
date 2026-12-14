#ifndef SDN_TESTBED_GF256_RS_CODEC_HPP
#define SDN_TESTBED_GF256_RS_CODEC_HPP

#include <cstddef>
#include <cstdint>
#include <list>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <utility>
#include <vector>

namespace sdn_testbed {

enum class RsMatrixType : uint8_t {
    RFC6865_VANDERMONDE = 0U,
    CAUCHY = 1U,
};

inline const char* RsMatrixTypeToString(RsMatrixType t) noexcept {
    switch (t) {
        case RsMatrixType::RFC6865_VANDERMONDE: return "rfc6865_vandermonde";
        case RsMatrixType::CAUCHY: return "cauchy";
    }
    return "rfc6865_vandermonde";
}

struct RsDecodeResult {
    bool full_block_recovered = false;
    uint16_t k_sym = 0U;
    uint16_t total_present_source = 0U;
    uint16_t newly_recovered_source = 0U;
    uint16_t subblocks_total = 1U;
    uint16_t subblocks_recovered = 0U;
    std::vector<uint8_t> recovered_mask;  // length k_sym (1 = received or FEC-recovered)
    std::vector<uint8_t> symbols_flat;    // length k_sym * sym_bytes
};

struct RsParityPlan {
    uint16_t k_sub = 0U;
    RsMatrixType matrix_type = RsMatrixType::RFC6865_VANDERMONDE;
    uint16_t max_r_sub = 0U;              // 255 - k_sub
    std::vector<uint8_t> parity_rows;     // max_r_sub * k_sub bytes (row-major)
};

class Gf256RsCodec {
public:
    explicit Gf256RsCodec(size_t lru_capacity = 16U);

    static uint16_t ComputeSubBlockCount(uint32_t k_sym, uint32_t r_sym) noexcept;

    bool EncodeBlock(uint16_t k_sym,
                     uint16_t r_sym,
                     uint16_t sym_bytes,
                     RsMatrixType matrix_type,
                     const uint8_t* source_flat,
                     uint8_t* repair_flat) const;

    bool DecodeBlock(uint16_t k_sym,
                     uint16_t r_sym_hint,
                     uint16_t sym_bytes,
                     RsMatrixType matrix_type,
                     const std::vector<std::pair<uint32_t, const uint8_t*>>& received_symbols,
                     bool allow_partial_decode,
                     RsDecodeResult& out_result) const;

    size_t CacheSize() const;
    uint64_t CacheHits() const;
    uint64_t CacheMisses() const;
    void ClearCache();

private:
    struct CacheKey {
        uint16_t k_sub = 0U;
        RsMatrixType matrix_type = RsMatrixType::RFC6865_VANDERMONDE;

        bool operator==(const CacheKey& o) const noexcept {
            return k_sub == o.k_sub && matrix_type == o.matrix_type;
        }
    };

    struct CacheKeyHash {
        size_t operator()(const CacheKey& k) const noexcept {
            return (static_cast<size_t>(k.k_sub) << 8U) | static_cast<size_t>(k.matrix_type);
        }
    };

    std::shared_ptr<const RsParityPlan> GetOrBuildPlan(uint16_t k_sub,
                                                       RsMatrixType matrix_type) const;
    static std::shared_ptr<const RsParityPlan> BuildPlan(uint16_t k_sub,
                                                         RsMatrixType matrix_type);

    size_t lru_capacity_ = 16U;
    mutable std::mutex cache_mtx_;
    mutable std::list<std::pair<CacheKey, std::shared_ptr<const RsParityPlan>>> lru_list_;
    mutable std::unordered_map<
        CacheKey,
        std::list<std::pair<CacheKey, std::shared_ptr<const RsParityPlan>>>::iterator,
        CacheKeyHash>
        lru_map_;
    mutable uint64_t cache_hits_ = 0U;
    mutable uint64_t cache_misses_ = 0U;
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_GF256_RS_CODEC_HPP
