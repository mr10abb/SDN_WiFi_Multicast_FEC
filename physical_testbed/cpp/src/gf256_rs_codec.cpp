#include "gf256_rs_codec.hpp"

#include <algorithm>
#include <cstring>

#include "gf256_math.hpp"

namespace sdn_testbed {

namespace {

inline uint16_t SubBlockSourceCount(uint16_t k_sym, uint16_t b_sub, uint16_t b) noexcept {
    const uint16_t base = k_sym / b_sub;
    const uint16_t rem = k_sym % b_sub;
    return static_cast<uint16_t>(base + (b < rem ? 1U : 0U));
}

inline uint16_t SubBlockRepairCount(uint16_t k_sym,
                                    uint16_t r_sym,
                                    uint16_t b_sub,
                                    uint16_t b) noexcept {
    // Repair symbol r goes to sub-block (k_sym + r) % b_sub, guaranteeing K_b + R_b <= 255.
    const uint16_t r0 = static_cast<uint16_t>((b + b_sub - (k_sym % b_sub)) % b_sub);
    if (r0 >= r_sym) {
        return 0U;
    }
    return static_cast<uint16_t>((r_sym - r0 - 1U) / b_sub + 1U);
}

inline bool InvertSquareGf256(std::vector<uint8_t>& mat,
                              std::vector<uint8_t>& inv_out,
                              uint16_t n) noexcept {
    inv_out.assign(static_cast<size_t>(n) * n, 0U);
    for (uint16_t i = 0U; i < n; ++i) {
        inv_out[static_cast<size_t>(i) * n + i] = 1U;
    }

    for (uint16_t col = 0U; col < n; ++col) {
        uint16_t piv = col;
        while (piv < n && mat[static_cast<size_t>(piv) * n + col] == 0U) {
            ++piv;
        }
        if (piv == n) {
            return false;
        }
        if (piv != col) {
            for (uint16_t c = 0U; c < n; ++c) {
                std::swap(mat[static_cast<size_t>(col) * n + c],
                          mat[static_cast<size_t>(piv) * n + c]);
                std::swap(inv_out[static_cast<size_t>(col) * n + c],
                          inv_out[static_cast<size_t>(piv) * n + c]);
            }
        }
        const uint8_t pv = mat[static_cast<size_t>(col) * n + col];
        if (pv != 1U) {
            const uint8_t inv_pv = Gf256Inv(pv);
            Gf256MulRow(&mat[static_cast<size_t>(col) * n], inv_pv, n);
            Gf256MulRow(&inv_out[static_cast<size_t>(col) * n], inv_pv, n);
        }
        for (uint16_t row = 0U; row < n; ++row) {
            if (row == col) {
                continue;
            }
            const uint8_t factor = mat[static_cast<size_t>(row) * n + col];
            if (factor != 0U) {
                Gf256MulAddRow(&mat[static_cast<size_t>(row) * n],
                               &mat[static_cast<size_t>(col) * n],
                               factor, n);
                Gf256MulAddRow(&inv_out[static_cast<size_t>(row) * n],
                               &inv_out[static_cast<size_t>(col) * n],
                               factor, n);
            }
        }
    }
    return true;
}

}  // namespace

Gf256RsCodec::Gf256RsCodec(size_t lru_capacity)
    : lru_capacity_(std::max<size_t>(1U, lru_capacity)) {}

uint16_t Gf256RsCodec::ComputeSubBlockCount(uint32_t k_sym, uint32_t r_sym) noexcept {
    const uint32_t n = k_sym + r_sym;
    if (n <= 255U) {
        return 1U;
    }
    return static_cast<uint16_t>((n + 254U) / 255U);
}

std::shared_ptr<const RsParityPlan> Gf256RsCodec::BuildPlan(uint16_t k_sub,
                                                            RsMatrixType matrix_type) {
    auto plan = std::make_shared<RsParityPlan>();
    plan->k_sub = k_sub;
    plan->matrix_type = matrix_type;
    plan->max_r_sub = static_cast<uint16_t>(255U - k_sub);
    if (plan->max_r_sub == 0U || k_sub == 0U) {
        return plan;
    }
    plan->parity_rows.assign(static_cast<size_t>(plan->max_r_sub) * k_sub, 0U);

    if (matrix_type == RsMatrixType::CAUCHY) {
        for (uint16_t r = 0U; r < plan->max_r_sub; ++r) {
            uint8_t* row = &plan->parity_rows[static_cast<size_t>(r) * k_sub];
            for (uint16_t s = 0U; s < k_sub; ++s) {
                row[s] = Gf256Inv(static_cast<uint8_t>((k_sub + r) ^ s));
            }
        }
        return plan;
    }

    // RFC6865_VANDERMONDE:
    // V_{i, j} = alpha_i^j with alpha_0 = 0, alpha_i = 2^{i-1} (i >= 1).
    // Systematic parity matrix P = V_bot * V_top^{-1}.
    std::vector<uint8_t> v_top(static_cast<size_t>(k_sub) * k_sub, 0U);
    v_top[0] = 1U;  // row 0: alpha_0 = 0 -> [1, 0, ..., 0]
    for (uint16_t i = 1U; i < k_sub; ++i) {
        const uint8_t alpha = kGf256.exp[i - 1U];
        uint8_t* row = &v_top[static_cast<size_t>(i) * k_sub];
        row[0] = 1U;
        for (uint16_t j = 1U; j < k_sub; ++j) {
            row[j] = Gf256Mul(row[j - 1U], alpha);
        }
    }

    std::vector<uint8_t> v_top_inv;
    if (!InvertSquareGf256(v_top, v_top_inv, k_sub)) {
        return plan;
    }

    for (uint16_t r = 0U; r < plan->max_r_sub; ++r) {
        const uint16_t i = static_cast<uint16_t>(k_sub + r);
        const uint8_t alpha = kGf256.exp[i - 1U];  // i >= 1 since k_sub >= 1
        uint8_t* p_row = &plan->parity_rows[static_cast<size_t>(r) * k_sub];
        uint8_t alpha_pow = 1U;
        for (uint16_t m = 0U; m < k_sub; ++m) {
            if (alpha_pow != 0U) {
                Gf256MulAddRow(p_row,
                               &v_top_inv[static_cast<size_t>(m) * k_sub],
                               alpha_pow,
                               k_sub);
            }
            alpha_pow = Gf256Mul(alpha_pow, alpha);
        }
    }
    return plan;
}

std::shared_ptr<const RsParityPlan> Gf256RsCodec::GetOrBuildPlan(
    uint16_t k_sub,
    RsMatrixType matrix_type) const {
    const CacheKey key{k_sub, matrix_type};
    {
        std::lock_guard<std::mutex> lk(cache_mtx_);
        auto it = lru_map_.find(key);
        if (it != lru_map_.end()) {
            ++cache_hits_;
            lru_list_.splice(lru_list_.begin(), lru_list_, it->second);
            return it->second->second;
        }
        ++cache_misses_;
    }

    auto plan = BuildPlan(k_sub, matrix_type);

    std::lock_guard<std::mutex> lk(cache_mtx_);
    auto it = lru_map_.find(key);
    if (it != lru_map_.end()) {
        lru_list_.splice(lru_list_.begin(), lru_list_, it->second);
        return it->second->second;
    }
    if (lru_list_.size() >= lru_capacity_) {
        const auto& last = lru_list_.back();
        lru_map_.erase(last.first);
        lru_list_.pop_back();
    }
    lru_list_.emplace_front(key, plan);
    lru_map_[key] = lru_list_.begin();
    return plan;
}

bool Gf256RsCodec::EncodeBlock(uint16_t k_sym,
                               uint16_t r_sym,
                               uint16_t sym_bytes,
                               RsMatrixType matrix_type,
                               const uint8_t* source_flat,
                               uint8_t* repair_flat) const {
    if (k_sym == 0U || sym_bytes == 0U || source_flat == nullptr) {
        return false;
    }
    if (r_sym == 0U) {
        return true;
    }
    if (repair_flat == nullptr) {
        return false;
    }

    const uint16_t b_sub = ComputeSubBlockCount(k_sym, r_sym);
    for (uint16_t b = 0U; b < b_sub; ++b) {
        const uint16_t k_b = SubBlockSourceCount(k_sym, b_sub, b);
        const uint16_t r_b = SubBlockRepairCount(k_sym, r_sym, b_sub, b);
        if (k_b == 0U || static_cast<uint32_t>(k_b) + static_cast<uint32_t>(r_b) > 255U) {
            return false;
        }
        if (r_b == 0U) {
            continue;
        }

        const auto plan = GetOrBuildPlan(k_b, matrix_type);
        if (plan->parity_rows.empty() || r_b > plan->max_r_sub) {
            return false;
        }

        const uint16_t r0 = static_cast<uint16_t>((b + b_sub - (k_sym % b_sub)) % b_sub);
        for (uint16_t rl = 0U; rl < r_b; ++rl) {
            const uint32_t r_global = static_cast<uint32_t>(rl) * b_sub + r0;
            uint8_t* dst = repair_flat + static_cast<size_t>(r_global) * sym_bytes;
            std::memset(dst, 0, sym_bytes);
            const uint8_t* p_row = &plan->parity_rows[static_cast<size_t>(rl) * k_b];
            for (uint16_t sl = 0U; sl < k_b; ++sl) {
                const uint32_t s_global = static_cast<uint32_t>(sl) * b_sub + b;
                const uint8_t* src = source_flat + static_cast<size_t>(s_global) * sym_bytes;
                Gf256MulAddRow(dst, src, p_row[sl], sym_bytes);
            }
        }
    }
    return true;
}

bool Gf256RsCodec::DecodeBlock(
    uint16_t k_sym,
    uint16_t r_sym_hint,
    uint16_t sym_bytes,
    RsMatrixType matrix_type,
    const std::vector<std::pair<uint32_t, const uint8_t*>>& received_symbols,
    bool allow_partial_decode,
    RsDecodeResult& out_result) const {
    out_result = RsDecodeResult{};
    if (k_sym == 0U || sym_bytes == 0U) {
        return false;
    }

    out_result.k_sym = k_sym;
    out_result.recovered_mask.assign(k_sym, 0U);
    out_result.symbols_flat.assign(static_cast<size_t>(k_sym) * sym_bytes, 0U);

    uint32_t max_esi = 0U;
    for (const auto& [esi, ptr] : received_symbols) {
        if (ptr != nullptr && esi > max_esi) {
            max_esi = esi;
        }
    }
    const uint32_t inferred_r =
        (max_esi + 1U > k_sym) ? (max_esi + 1U - k_sym) : 0U;
    const uint32_t effective_r = std::max<uint32_t>(r_sym_hint, inferred_r);
    const uint16_t b_sub = ComputeSubBlockCount(k_sym, effective_r);
    out_result.subblocks_total = b_sub;

    std::vector<uint8_t> initial_sys_mask(k_sym, 0U);
    struct RepairSlot {
        uint16_t rl = 0U;
        const uint8_t* ptr = nullptr;
    };
    std::vector<std::vector<RepairSlot>> sub_repairs(b_sub);
    std::vector<std::vector<uint8_t>> seen_rl(b_sub);

    for (const auto& [esi, ptr] : received_symbols) {
        if (ptr == nullptr) {
            continue;
        }
        if (esi < k_sym) {
            if (initial_sys_mask[esi] == 0U) {
                initial_sys_mask[esi] = 1U;
                out_result.recovered_mask[esi] = 1U;
                std::memcpy(out_result.symbols_flat.data() + static_cast<size_t>(esi) * sym_bytes,
                            ptr,
                            sym_bytes);
                ++out_result.total_present_source;
            }
        } else {
            const uint32_t r_global = esi - k_sym;
            const uint16_t b = static_cast<uint16_t>((k_sym + r_global) % b_sub);
            const uint32_t rl = r_global / b_sub;
            if (rl >= 255U) {
                continue;
            }
            if (seen_rl[b].empty()) {
                seen_rl[b].assign(255U, 0U);
            }
            if (seen_rl[b][rl] == 0U) {
                seen_rl[b][rl] = 1U;
                sub_repairs[b].push_back(RepairSlot{static_cast<uint16_t>(rl), ptr});
            }
        }
    }

    std::vector<uint16_t> newly_recovered_indices;
    newly_recovered_indices.reserve(k_sym);

    for (uint16_t b = 0U; b < b_sub; ++b) {
        const uint16_t k_b = SubBlockSourceCount(k_sym, b_sub, b);
        if (k_b == 0U || k_b > 255U) {
            continue;
        }

        std::vector<uint16_t> present_locals;
        std::vector<uint16_t> missing_locals;
        present_locals.reserve(k_b);
        missing_locals.reserve(k_b);

        for (uint16_t sl = 0U; sl < k_b; ++sl) {
            const uint32_t s_global = static_cast<uint32_t>(sl) * b_sub + b;
            if (initial_sys_mask[s_global] != 0U) {
                present_locals.push_back(sl);
            } else {
                missing_locals.push_back(sl);
            }
        }

        const size_t h = missing_locals.size();
        if (h == 0U) {
            ++out_result.subblocks_recovered;
            continue;
        }

        const auto plan = GetOrBuildPlan(k_b, matrix_type);
        std::vector<RepairSlot> usable_repairs;
        usable_repairs.reserve(h);
        for (const auto& rs : sub_repairs[b]) {
            if (rs.rl < plan->max_r_sub) {
                usable_repairs.push_back(rs);
                if (usable_repairs.size() == h) {
                    break;
                }
            }
        }

        if (usable_repairs.size() < h) {
            continue;
        }

        // Solve h x h system M * S_missing = B over GF(2^8)
        std::vector<uint8_t> mat(h * h, 0U);
        std::vector<uint8_t> rhs(h * sym_bytes, 0U);

        for (size_t q = 0U; q < h; ++q) {
            const uint8_t* p_row =
                &plan->parity_rows[static_cast<size_t>(usable_repairs[q].rl) * k_b];
            uint8_t* b_row = rhs.data() + q * sym_bytes;
            std::memcpy(b_row, usable_repairs[q].ptr, sym_bytes);

            for (uint16_t sl : present_locals) {
                const uint32_t s_global = static_cast<uint32_t>(sl) * b_sub + b;
                const uint8_t* s_ptr =
                    out_result.symbols_flat.data() + static_cast<size_t>(s_global) * sym_bytes;
                Gf256MulAddRow(b_row, s_ptr, p_row[sl], sym_bytes);
            }
            for (size_t p = 0U; p < h; ++p) {
                mat[q * h + p] = p_row[missing_locals[p]];
            }
        }

        bool singular = false;
        for (size_t col = 0U; col < h; ++col) {
            size_t piv = col;
            while (piv < h && mat[piv * h + col] == 0U) {
                ++piv;
            }
            if (piv == h) {
                singular = true;
                break;
            }
            if (piv != col) {
                for (size_t c = 0U; c < h; ++c) {
                    std::swap(mat[col * h + c], mat[piv * h + c]);
                }
                uint8_t* r1 = rhs.data() + col * sym_bytes;
                uint8_t* r2 = rhs.data() + piv * sym_bytes;
                for (size_t k = 0U; k < sym_bytes; ++k) {
                    std::swap(r1[k], r2[k]);
                }
            }

            const uint8_t pv = mat[col * h + col];
            if (pv != 1U) {
                const uint8_t inv_pv = Gf256Inv(pv);
                Gf256MulRow(mat.data() + col * h, inv_pv, h);
                Gf256MulRow(rhs.data() + col * sym_bytes, inv_pv, sym_bytes);
            }

            for (size_t row = 0U; row < h; ++row) {
                if (row == col) {
                    continue;
                }
                const uint8_t factor = mat[row * h + col];
                if (factor != 0U) {
                    Gf256MulAddRow(mat.data() + row * h,
                                   mat.data() + col * h,
                                   factor, h);
                    Gf256MulAddRow(rhs.data() + row * sym_bytes,
                                   rhs.data() + col * sym_bytes,
                                   factor, sym_bytes);
                }
            }
        }

        if (singular) {
            continue;
        }

        for (size_t p = 0U; p < h; ++p) {
            const uint16_t s_global = static_cast<uint16_t>(
                static_cast<uint32_t>(missing_locals[p]) * b_sub + b);
            std::memcpy(
                out_result.symbols_flat.data() + static_cast<size_t>(s_global) * sym_bytes,
                rhs.data() + p * sym_bytes,
                sym_bytes);
            out_result.recovered_mask[s_global] = 1U;
            newly_recovered_indices.push_back(s_global);
        }
        ++out_result.subblocks_recovered;
    }

    out_result.full_block_recovered =
        (out_result.subblocks_recovered == out_result.subblocks_total);

    if (!out_result.full_block_recovered && !allow_partial_decode) {
        for (uint16_t idx : newly_recovered_indices) {
            out_result.recovered_mask[idx] = 0U;
            std::memset(out_result.symbols_flat.data() + static_cast<size_t>(idx) * sym_bytes,
                        0,
                        sym_bytes);
        }
        out_result.newly_recovered_source = 0U;
        out_result.subblocks_recovered = 0U;
        return false;
    }

    out_result.newly_recovered_source =
        static_cast<uint16_t>(newly_recovered_indices.size());
    out_result.total_present_source = static_cast<uint16_t>(
        out_result.total_present_source + out_result.newly_recovered_source);
    return out_result.full_block_recovered || (out_result.newly_recovered_source > 0U);
}

size_t Gf256RsCodec::CacheSize() const {
    std::lock_guard<std::mutex> lk(cache_mtx_);
    return lru_list_.size();
}

uint64_t Gf256RsCodec::CacheHits() const {
    std::lock_guard<std::mutex> lk(cache_mtx_);
    return cache_hits_;
}

uint64_t Gf256RsCodec::CacheMisses() const {
    std::lock_guard<std::mutex> lk(cache_mtx_);
    return cache_misses_;
}

void Gf256RsCodec::ClearCache() {
    std::lock_guard<std::mutex> lk(cache_mtx_);
    lru_list_.clear();
    lru_map_.clear();
}

}  // namespace sdn_testbed
