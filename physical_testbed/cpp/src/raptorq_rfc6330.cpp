#include "raptorq_rfc6330.hpp"

#include <algorithm>
#include <cstring>
#include <limits>
#include <unordered_set>

#include "gf256_math.hpp"
#include "raptorq_rfc6330_tables.hpp"

namespace sdn_testbed {

namespace {

inline bool IsPrimeU16(uint16_t n) noexcept {
    if (n <= 1U) {
        return false;
    }
    if (n <= 3U) {
        return true;
    }
    if ((n % 2U) == 0U || (n % 3U) == 0U) {
        return false;
    }
    uint32_t i = 5U;
    uint32_t w = 2U;
    while (i * i <= static_cast<uint32_t>(n)) {
        if ((n % i) == 0U) {
            return false;
        }
        i += w;
        w = 6U - w;
    }
    return true;
}

class DisjointSetGraph {
public:
    explicit DisjointSetGraph(uint16_t n) : parent_(n), sz_(n, 1U) {
        for (uint16_t i = 0U; i < n; ++i) {
            parent_[i] = i;
        }
    }

    uint16_t Find(uint16_t x) const noexcept {
        while (parent_[x] != x) {
            x = parent_[x];
        }
        return x;
    }

    void Connect(uint16_t a, uint16_t b) noexcept {
        uint16_t ra = Find(a);
        uint16_t rb = Find(b);
        if (ra == rb) {
            return;
        }
        if (sz_[ra] < sz_[rb]) {
            std::swap(ra, rb);
        }
        parent_[rb] = ra;
        sz_[ra] = static_cast<uint16_t>(sz_[ra] + sz_[rb]);
        if (sz_[ra] > max_sz_) {
            max_sz_ = sz_[ra];
        }
    }

    bool IsInMaxComponent(uint16_t x) const noexcept {
        return sz_[Find(x)] == max_sz_;
    }

private:
    std::vector<uint16_t> parent_;
    std::vector<uint16_t> sz_;
    uint16_t max_sz_ = 1U;
};

void BuildTopPrecodeRows(const Rfc6330Params& params, std::vector<uint8_t>& out_top) {
    const uint16_t S = params.s;
    const uint16_t H = params.h;
    const uint16_t B = params.b;
    const uint16_t W = params.w;
    const uint16_t P = params.p;
    const uint16_t L = params.l;
    const uint16_t M = static_cast<uint16_t>(params.k_padded + S);  // L - H

    out_top.assign(static_cast<size_t>(S + H) * L, 0U);
    auto at = [&](uint16_t r, uint16_t c) -> uint8_t& {
        return out_top[static_cast<size_t>(r) * L + c];
    };

    // 1. LDPC1 (rows 0..S-1, cols 0..B-1) + I_S (cols B..B+S-1 = W-1)
    for (uint16_t col = 0U; col < B; ++col) {
        const uint16_t a = static_cast<uint16_t>(1U + col / S);
        uint16_t b = static_cast<uint16_t>(col % S);
        at(b, col) ^= 1U;
        b = static_cast<uint16_t>((b + a) % S);
        at(b, col) ^= 1U;
        b = static_cast<uint16_t>((b + a) % S);
        at(b, col) ^= 1U;
    }
    for (uint16_t r = 0U; r < S; ++r) {
        at(r, static_cast<uint16_t>(B + r)) ^= 1U;
    }

    // 2. LDPC2 (rows 0..S-1, cols W..L-1)
    for (uint16_t r = 0U; r < S; ++r) {
        const uint16_t c0 = static_cast<uint16_t>(r % P);
        const uint16_t c1 = static_cast<uint16_t>((c0 + 1U) % P);
        at(r, static_cast<uint16_t>(W + c0)) ^= 1U;
        at(r, static_cast<uint16_t>(W + c1)) ^= 1U;
    }

    // 3. Linear-time MT * GAMMA HDPC (rows S..S+H-1, cols 0..M-1)
    // Column recurrence from c = M-1 down to 0:
    //   col_vec = MT[:, c] ^ (alpha * col_vec), where alpha = 2 in GF(2^8).
    if (H > 0U && M > 0U) {
        std::vector<uint8_t> col_vec(H, 0U);
        for (uint16_t r = 0U; r < H; ++r) {
            col_vec[r] = kGf256.exp[r];
            at(static_cast<uint16_t>(S + r), static_cast<uint16_t>(M - 1U)) = col_vec[r];
        }
        for (int32_t c = static_cast<int32_t>(M) - 2; c >= 0; --c) {
            Gf256MulRow(col_vec.data(), 2U, H);
            const uint32_t y = static_cast<uint32_t>(c) + 1U;
            const uint16_t r1 = static_cast<uint16_t>(RaptorQRfc6330Codec::Rand(y, 6U, H));
            const uint16_t r2 = static_cast<uint16_t>(
                (r1 + RaptorQRfc6330Codec::Rand(y, 7U, static_cast<uint32_t>(H - 1U)) + 1U) % H);
            col_vec[r1] ^= 1U;
            col_vec[r2] ^= 1U;
            for (uint16_t r = 0U; r < H; ++r) {
                at(static_cast<uint16_t>(S + r), static_cast<uint16_t>(c)) = col_vec[r];
            }
        }
    }

    // 4. I_H (rows S..S+H-1, cols L-H..L-1)
    for (uint16_t r = 0U; r < H; ++r) {
        at(static_cast<uint16_t>(S + r), static_cast<uint16_t>(M + r)) ^= 1U;
    }
}

struct InactTracking {
    bool is_hdpc = false;
    uint32_t orig_degree = 0U;
};

// Unified RFC 6330 Sec. 5.4.2 Phase 1-5 Inactivation Solver.
// Can either record an op-tape (when ops_out != nullptr) or apply ops directly to d_ptrs.
bool RunPhase1To5Inactivation(const Rfc6330Params& params,
                              uint16_t m_rows,
                              std::vector<uint8_t>& A,
                              uint16_t sym_bytes,
                              std::vector<uint8_t*>* d_ptrs,
                              std::vector<uint8_t>* d_nonzero,
                              std::vector<uint16_t>& c_perm,
                              std::vector<RaptorQInactOp>* ops_out) {
    const uint16_t L = params.l;
    const uint16_t S = params.s;
    const uint16_t H = params.h;

    if (m_rows < L) {
        return false;
    }

    std::vector<uint8_t> X = A;
    c_perm.resize(L);
    for (uint16_t j = 0U; j < L; ++j) {
        c_perm[j] = j;
    }

    uint16_t i = 0U;
    uint16_t u = params.p;

    std::vector<InactTracking> tracking(m_rows);
    const uint16_t init_v_cols = static_cast<uint16_t>(L - u);
    for (uint16_t row = 0U; row < m_rows; ++row) {
        uint32_t deg = 0U;
        const uint8_t* row_ptr = A.data() + static_cast<size_t>(row) * L;
        for (uint16_t col = 0U; col < init_v_cols; ++col) {
            deg += static_cast<uint32_t>(row_ptr[col]);
        }
        tracking[row].is_hdpc = (row >= S && row < static_cast<uint16_t>(S + H));
        tracking[row].orig_degree = deg;
    }

    auto emit_swap = [&](uint16_t r1, uint16_t r2) {
        if (r1 == r2) {
            return;
        }
        if (d_ptrs != nullptr) {
            std::swap((*d_ptrs)[r1], (*d_ptrs)[r2]);
        }
        if (d_nonzero != nullptr) {
            const bool nz1 = (*d_nonzero)[r1] != 0U;
            const bool nz2 = (*d_nonzero)[r2] != 0U;
            std::swap((*d_nonzero)[r1], (*d_nonzero)[r2]);
            if (ops_out != nullptr && (nz1 || nz2)) {
                ops_out->push_back(RaptorQInactOp{
                    RaptorQInactOp::Kind::SWAP, 0U, r1, r2});
            }
        } else if (ops_out != nullptr) {
            ops_out->push_back(RaptorQInactOp{
                RaptorQInactOp::Kind::SWAP, 0U, r1, r2});
        }
    };

    auto emit_scale = [&](uint16_t r, uint8_t alpha) {
        if (alpha == 1U) {
            return;
        }
        const bool is_nz = (d_nonzero == nullptr) || ((*d_nonzero)[r] != 0U);
        if (!is_nz) {
            return;
        }
        if (d_ptrs != nullptr) {
            Gf256MulRow((*d_ptrs)[r], alpha, sym_bytes);
        }
        if (ops_out != nullptr) {
            ops_out->push_back(RaptorQInactOp{
                RaptorQInactOp::Kind::SCALE, alpha, r, r});
        }
    };

    auto emit_mul_add = [&](uint16_t dst, uint16_t src, uint8_t alpha) {
        if (alpha == 0U || dst == src) {
            return;
        }
        const bool src_nz = (d_nonzero == nullptr) || ((*d_nonzero)[src] != 0U);
        if (!src_nz) {
            return;
        }
        if (d_nonzero != nullptr) {
            (*d_nonzero)[dst] = 1U;
        }
        if (d_ptrs != nullptr) {
            if (alpha == 1U) {
                Gf256AddRow((*d_ptrs)[dst], (*d_ptrs)[src], sym_bytes);
            } else {
                Gf256MulAddRow((*d_ptrs)[dst], (*d_ptrs)[src], alpha, sym_bytes);
            }
        }
        if (ops_out != nullptr) {
            ops_out->push_back(RaptorQInactOp{
                (alpha == 1U) ? RaptorQInactOp::Kind::ADD : RaptorQInactOp::Kind::MUL_ADD,
                alpha,
                dst,
                src});
        }
    };

    auto swap_a_x_rows = [&](uint16_t r1, uint16_t r2) {
        if (r1 == r2) {
            return;
        }
        uint8_t* a1 = A.data() + static_cast<size_t>(r1) * L;
        uint8_t* a2 = A.data() + static_cast<size_t>(r2) * L;
        uint8_t* x1 = X.data() + static_cast<size_t>(r1) * L;
        uint8_t* x2 = X.data() + static_cast<size_t>(r2) * L;
        for (uint16_t col = 0U; col < L; ++col) {
            std::swap(a1[col], a2[col]);
            std::swap(x1[col], x2[col]);
        }
        std::swap(tracking[r1], tracking[r2]);
        emit_swap(r1, r2);
    };

    auto swap_a_x_cols = [&](uint16_t c1, uint16_t c2) {
        if (c1 == c2) {
            return;
        }
        for (uint16_t row = 0U; row < m_rows; ++row) {
            const size_t base = static_cast<size_t>(row) * L;
            std::swap(A[base + c1], A[base + c2]);
            std::swap(X[base + c1], X[base + c2]);
        }
        std::swap(c_perm[c1], c_perm[c2]);
    };

    // Phase 1: Triangulation + Inactivation
    std::vector<std::pair<uint16_t, uint16_t>> r_rows;
    r_rows.reserve(m_rows);

    while (i + u < L) {
        const uint16_t v_rows = static_cast<uint16_t>(m_rows - i);
        const uint16_t v_cols = static_cast<uint16_t>(L - i - u);
        uint16_t min_nz = static_cast<uint16_t>(v_cols + 1U);
        bool only_two_ones = false;
        r_rows.clear();
        DisjointSetGraph graph(v_cols);

        for (uint16_t vr = 0U; vr < v_rows; ++vr) {
            const uint8_t* v_row = A.data() + static_cast<size_t>(i + vr) * L + i;
            uint16_t nz = 0U;
            uint16_t ones = 0U;
            uint16_t one_cols[2] = {0U, 0U};
            bool exceeds = false;
            for (uint16_t vc = 0U; vc < v_cols; ++vc) {
                const uint8_t val = v_row[vc];
                if (val != 0U) {
                    if (++nz > min_nz) {
                        exceeds = true;
                        break;
                    }
                    if (val == 1U && ++ones <= 2U) {
                        one_cols[ones - 1U] = vc;
                    }
                }
            }
            if (exceeds || nz == 0U) {
                continue;
            }
            if (nz == min_nz) {
                if (!only_two_ones || ones == 2U) {
                    r_rows.emplace_back(vr, one_cols[0]);
                }
            } else {
                min_nz = nz;
                if (only_two_ones && min_nz == 1U) {
                    only_two_ones = false;
                }
                r_rows.clear();
                r_rows.emplace_back(vr, one_cols[0]);
            }
            if (min_nz == 2U && ones == 2U) {
                if (!tracking[i + vr].is_hdpc) {
                    graph.Connect(one_cols[0], one_cols[1]);
                }
                if (!only_two_ones) {
                    only_two_ones = true;
                    r_rows.clear();
                    r_rows.emplace_back(vr, one_cols[0]);
                }
            }
        }

        if (min_nz > v_cols || r_rows.empty()) {
            return false;
        }

        uint16_t chosen_vr = v_rows;
        if (min_nz != 2U) {
            uint16_t min_row = v_rows;
            uint16_t min_row_hdpc = v_rows;
            uint32_t min_deg = std::numeric_limits<uint32_t>::max();
            uint32_t min_deg_hdpc = std::numeric_limits<uint32_t>::max();
            for (const auto& rp : r_rows) {
                const uint16_t vr = rp.first;
                const auto& tr = tracking[i + vr];
                if (tr.is_hdpc) {
                    if (tr.orig_degree < min_deg_hdpc) {
                        min_deg_hdpc = tr.orig_degree;
                        min_row_hdpc = vr;
                    }
                } else {
                    if (tr.orig_degree < min_deg) {
                        min_deg = tr.orig_degree;
                        min_row = vr;
                    }
                }
            }
            chosen_vr = (min_row != v_rows) ? min_row : min_row_hdpc;
        } else {
            if (only_two_ones) {
                for (const auto& rp : r_rows) {
                    if (graph.IsInMaxComponent(rp.second)) {
                        chosen_vr = rp.first;
                        break;
                    }
                }
            }
            if (chosen_vr == v_rows) {
                chosen_vr = r_rows[0].first;
            }
        }

        swap_a_x_rows(i, static_cast<uint16_t>(i + chosen_vr));

        // Column swaps so A(i, i) != 0 and remaining (min_nz - 1) nonzeros move to end of V.
        if (A[static_cast<size_t>(i) * L + i] == 0U) {
            uint16_t nz_vc = 1U;
            while (nz_vc < v_cols && A[static_cast<size_t>(i) * L + i + nz_vc] == 0U) {
                ++nz_vc;
            }
            if (nz_vc == v_cols) {
                return false;
            }
            swap_a_x_cols(i, static_cast<uint16_t>(i + nz_vc));
        }

        uint16_t swap_vc = 1U;
        for (uint16_t vc = static_cast<uint16_t>(v_cols - 1U); vc > v_cols - min_nz; --vc) {
            if (A[static_cast<size_t>(i) * L + i + vc] != 0U) {
                continue;
            }
            while (swap_vc < vc && A[static_cast<size_t>(i) * L + i + swap_vc] == 0U) {
                ++swap_vc;
            }
            if (swap_vc >= vc) {
                break;
            }
            swap_a_x_cols(static_cast<uint16_t>(i + vc), static_cast<uint16_t>(i + swap_vc));
        }

        // Normalize pivot row i if A(i, i) != 1 (so X_sub * A_elim == X holds identically).
        const uint8_t pv = A[static_cast<size_t>(i) * L + i];
        if (pv != 1U) {
            const uint8_t inv_pv = Gf256Inv(pv);
            Gf256MulRow(A.data() + static_cast<size_t>(i) * L + i, inv_pv, L - i);
            emit_scale(i, inv_pv);
        }

        // Eliminate column i from all rows below row i.
        const uint8_t* piv_row = A.data() + static_cast<size_t>(i) * L + i;
        for (uint16_t row = static_cast<uint16_t>(i + 1U); row < m_rows; ++row) {
            uint8_t* dst_row = A.data() + static_cast<size_t>(row) * L + i;
            const uint8_t factor = dst_row[0];
            if (factor != 0U) {
                Gf256MulAddRow(dst_row, piv_row, factor, L - i);
                emit_mul_add(row, i, factor);
            }
        }

        ++i;
        u = static_cast<uint16_t>(u + min_nz - 1U);
    }

    // Phase 2: Gaussian elimination on U_lower ((m_rows - i) x u, cols [L-u .. L-1])
    for (uint16_t row = i; row < L; ++row) {
        uint16_t row_nz = row;
        while (row_nz < m_rows && A[static_cast<size_t>(row_nz) * L + row] == 0U) {
            ++row_nz;
        }
        if (row_nz == m_rows) {
            return false;
        }
        if (row_nz != row) {
            // Note: Phase 2 only swaps rows >= i, never modifying X.
            uint8_t* a1 = A.data() + static_cast<size_t>(row) * L;
            uint8_t* a2 = A.data() + static_cast<size_t>(row_nz) * L;
            for (uint16_t col = row; col < L; ++col) {
                std::swap(a1[col], a2[col]);
            }
            emit_swap(row, row_nz);
        }

        const uint8_t pv = A[static_cast<size_t>(row) * L + row];
        if (pv != 1U) {
            const uint8_t inv_pv = Gf256Inv(pv);
            Gf256MulRow(A.data() + static_cast<size_t>(row) * L + row, inv_pv, L - row);
            emit_scale(row, inv_pv);
        }

        const uint8_t* piv_row = A.data() + static_cast<size_t>(row) * L + row;
        for (uint16_t del_row = i; del_row < m_rows; ++del_row) {
            if (del_row == row) {
                continue;
            }
            uint8_t* dst_row = A.data() + static_cast<size_t>(del_row) * L + row;
            const uint8_t factor = dst_row[0];
            if (factor != 0U) {
                Gf256MulAddRow(dst_row, piv_row, factor, L - row);
                emit_mul_add(del_row, row, factor);
            }
        }
    }

    // Phase 3: Multiply D[0..i-1] in-place (backwards row = i-1..0) by lower-triangular X_sub.
    // Because Phase 1 normalized pivot rows, X_sub * A_elim[0..i-1,:] == X[0..i-1,:] identically.
    for (int32_t row = static_cast<int32_t>(i) - 1; row >= 0; --row) {
        const uint8_t* x_row = X.data() + static_cast<size_t>(row) * L;
        const uint8_t diag = x_row[row];
        if (diag != 1U) {
            emit_scale(static_cast<uint16_t>(row), diag);
        }
        for (uint16_t col = 0U; col < static_cast<uint16_t>(row); ++col) {
            const uint8_t val = x_row[col];
            if (val != 0U) {
                emit_mul_add(static_cast<uint16_t>(row), col, val);
            }
        }
    }

    // Phase 4: Zero U_upper (X[0..i-1, i..L-1]) using I_u in rows [i..L-1]
    for (uint16_t row = 0U; row < i; ++row) {
        const uint8_t* x_row = X.data() + static_cast<size_t>(row) * L;
        for (uint16_t col = i; col < L; ++col) {
            const uint8_t val = x_row[col];
            if (val != 0U) {
                emit_mul_add(row, col, val);
            }
        }
    }

    // Phase 5: Forward-eliminate lower triangle of X_sub (rows 0..i-1) to I_i
    for (uint16_t j = 0U; j < i; ++j) {
        const uint8_t* x_row = X.data() + static_cast<size_t>(j) * L;
        for (uint16_t col = 0U; col < j; ++col) {
            const uint8_t val = x_row[col];
            if (val != 0U) {
                emit_mul_add(j, col, val);
            }
        }
        const uint8_t diag = x_row[j];
        if (diag != 1U) {
            emit_scale(j, Gf256Inv(diag));
        }
    }

    return true;
}

}  // namespace

RaptorQRfc6330Codec::RaptorQRfc6330Codec(size_t lru_capacity)
    : lru_capacity_(std::max<size_t>(1U, lru_capacity)) {}

bool RaptorQRfc6330Codec::ComputeParams(uint16_t k_sym, Rfc6330Params& out) noexcept {
    out = Rfc6330Params{};
    if (k_sym == 0U || k_sym > kRfc6330MaxK) {
        return false;
    }

    const auto& tbl = raptorq_tables::kTable2;
    auto it = std::lower_bound(
        tbl.begin(),
        tbl.end(),
        k_sym,
        [](const raptorq_tables::Rfc6330Table2Entry& e, uint16_t target) {
            return e.k_prime < target;
        });
    if (it == tbl.end()) {
        return false;
    }

    out.k = k_sym;
    out.k_padded = it->k_prime;
    out.j = it->j;
    out.s = it->s;
    out.h = it->h;
    out.w = it->w;
    out.l = static_cast<uint16_t>(out.k_padded + out.s + out.h);
    out.p = static_cast<uint16_t>(out.l - out.w);
    out.u = static_cast<uint16_t>(out.p - out.h);
    out.b = static_cast<uint16_t>(out.w - out.s);

    // RFC 6330 Section 5.3.3.3: smallest prime >= P
    uint16_t p1 = out.p;
    while (!IsPrimeU16(p1)) {
        ++p1;
    }
    out.p1 = p1;
    return true;
}

uint32_t RaptorQRfc6330Codec::Rand(uint32_t y, uint8_t i, uint32_t m) noexcept {
    const uint8_t x0 = static_cast<uint8_t>((y + i) & 0xFFU);
    const uint8_t x1 = static_cast<uint8_t>(((y >> 8U) + i) & 0xFFU);
    const uint8_t x2 = static_cast<uint8_t>(((y >> 16U) + i) & 0xFFU);
    const uint8_t x3 = static_cast<uint8_t>(((y >> 24U) + i) & 0xFFU);
    return (raptorq_tables::kV0[x0] ^ raptorq_tables::kV1[x1] ^
            raptorq_tables::kV2[x2] ^ raptorq_tables::kV3[x3]) % m;
}

uint16_t RaptorQRfc6330Codec::Deg(uint32_t v, uint16_t w) noexcept {
    const auto& dist = raptorq_tables::kDegreeDistribution;
    for (uint16_t d = 0U; d < static_cast<uint16_t>(dist.size()); ++d) {
        if (v < dist[d]) {
            const uint16_t w_minus_2 = static_cast<uint16_t>(w - 2U);
            return (d < w_minus_2) ? d : w_minus_2;
        }
    }
    return 0U;
}

Rfc6330Tuple RaptorQRfc6330Codec::ComputeTuple(const Rfc6330Params& params,
                                               uint32_t isi) noexcept {
    Rfc6330Tuple t{};
    uint32_t A = 53591U + static_cast<uint32_t>(params.j) * 997U;
    if ((A & 1U) == 0U) {
        ++A;
    }
    const uint32_t B1 = 10267U * (static_cast<uint32_t>(params.j) + 1U);
    const uint32_t y = static_cast<uint32_t>(
        static_cast<uint64_t>(B1) + static_cast<uint64_t>(isi) * static_cast<uint64_t>(A));
    const uint32_t v = Rand(y, 0U, 1U << 20U);

    t.d = Deg(v, params.w);
    t.a = static_cast<uint16_t>(1U + Rand(y, 1U, static_cast<uint32_t>(params.w - 1U)));
    t.b = static_cast<uint16_t>(Rand(y, 2U, params.w));
    t.d1 = (t.d < 4U) ? static_cast<uint16_t>(2U + Rand(isi, 3U, 2U)) : 2U;
    t.a1 = static_cast<uint16_t>(1U + Rand(isi, 4U, static_cast<uint32_t>(params.p1 - 1U)));
    t.b1 = static_cast<uint16_t>(Rand(isi, 5U, params.p1));
    return t;
}

void RaptorQRfc6330Codec::GetGeneratorIndices(const Rfc6330Params& params,
                                              uint32_t isi,
                                              std::vector<uint16_t>& out_indices) {
    Rfc6330Tuple t = ComputeTuple(params, isi);
    out_indices.clear();
    out_indices.reserve(static_cast<size_t>(t.d) + t.d1);

    out_indices.push_back(t.b);
    for (uint16_t j = 1U; j < t.d; ++j) {
        t.b = static_cast<uint16_t>((t.b + t.a) % params.w);
        out_indices.push_back(t.b);
    }
    while (t.b1 >= params.p) {
        t.b1 = static_cast<uint16_t>((t.b1 + t.a1) % params.p1);
    }
    out_indices.push_back(static_cast<uint16_t>(params.w + t.b1));
    for (uint16_t j = 1U; j < t.d1; ++j) {
        t.b1 = static_cast<uint16_t>((t.b1 + t.a1) % params.p1);
        while (t.b1 >= params.p) {
            t.b1 = static_cast<uint16_t>((t.b1 + t.a1) % params.p1);
        }
        out_indices.push_back(static_cast<uint16_t>(params.w + t.b1));
    }
}

std::shared_ptr<const RaptorQPrecodePlan> RaptorQRfc6330Codec::BuildPlan(uint16_t k_sym) {
    auto plan = std::make_shared<RaptorQPrecodePlan>();
    if (!ComputeParams(k_sym, plan->params)) {
        return plan;
    }

    const Rfc6330Params& pr = plan->params;
    BuildTopPrecodeRows(pr, plan->precode_top_rows);

    plan->g_enc_indices.resize(pr.k_padded);
    for (uint16_t isi = 0U; isi < pr.k_padded; ++isi) {
        GetGeneratorIndices(pr, isi, plan->g_enc_indices[isi]);
    }

    const uint16_t L = pr.l;
    std::vector<uint8_t> A_enc(static_cast<size_t>(L) * L, 0U);
    std::memcpy(A_enc.data(), plan->precode_top_rows.data(), plan->precode_top_rows.size());
    for (uint16_t isi = 0U; isi < pr.k_padded; ++isi) {
        uint8_t* a_row = A_enc.data() + static_cast<size_t>(pr.s + pr.h + isi) * L;
        for (uint16_t idx : plan->g_enc_indices[isi]) {
            a_row[idx] ^= 1U;
        }
    }

    std::vector<uint8_t> d_nonzero(L, 0U);
    for (uint16_t row = static_cast<uint16_t>(pr.s + pr.h);
         row < static_cast<uint16_t>(pr.s + pr.h + pr.k);
         ++row) {
        d_nonzero[row] = 1U;
    }

    plan->enc_ops.reserve(static_cast<size_t>(L) * 8U);
    plan->enc_plan_valid = RunPhase1To5Inactivation(
        pr, L, A_enc, 0U, nullptr, &d_nonzero, plan->enc_c_perm, &plan->enc_ops);

    return plan;
}

std::shared_ptr<const RaptorQPrecodePlan> RaptorQRfc6330Codec::GetOrBuildPlan(
    uint16_t k_sym) const {
    {
        std::lock_guard<std::mutex> lk(cache_mtx_);
        auto it = lru_map_.find(k_sym);
        if (it != lru_map_.end()) {
            ++cache_hits_;
            lru_list_.splice(lru_list_.begin(), lru_list_, it->second);
            return it->second->second;
        }
        ++cache_misses_;
    }

    auto plan = BuildPlan(k_sym);

    std::lock_guard<std::mutex> lk(cache_mtx_);
    auto it = lru_map_.find(k_sym);
    if (it != lru_map_.end()) {
        lru_list_.splice(lru_list_.begin(), lru_list_, it->second);
        return it->second->second;
    }
    if (lru_list_.size() >= lru_capacity_) {
        const auto& last = lru_list_.back();
        lru_map_.erase(last.first);
        lru_list_.pop_back();
    }
    lru_list_.emplace_front(k_sym, plan);
    lru_map_[k_sym] = lru_list_.begin();
    return plan;
}

bool RaptorQRfc6330Codec::EncodeBlock(uint16_t k_sym,
                                      uint16_t r_sym,
                                      uint16_t sym_bytes,
                                      const uint8_t* source_flat,
                                      uint8_t* repair_flat) const {
    if (k_sym == 0U || k_sym > kRfc6330MaxK || sym_bytes == 0U || source_flat == nullptr) {
        return false;
    }
    if (r_sym == 0U) {
        return true;
    }
    if (repair_flat == nullptr) {
        return false;
    }

    const auto plan = GetOrBuildPlan(k_sym);
    if (!plan->enc_plan_valid) {
        return false;
    }
    const Rfc6330Params& pr = plan->params;
    const uint16_t L = pr.l;

    std::vector<uint8_t> d_buf(static_cast<size_t>(L) * sym_bytes, 0U);
    std::memcpy(d_buf.data() + static_cast<size_t>(pr.s + pr.h) * sym_bytes,
                source_flat,
                static_cast<size_t>(k_sym) * sym_bytes);

    std::vector<uint8_t*> row_ptrs(L, nullptr);
    for (uint16_t row = 0U; row < L; ++row) {
        row_ptrs[row] = d_buf.data() + static_cast<size_t>(row) * sym_bytes;
    }

    for (const auto& op : plan->enc_ops) {
        switch (op.kind) {
            case RaptorQInactOp::Kind::SWAP:
                std::swap(row_ptrs[op.dst], row_ptrs[op.src]);
                break;
            case RaptorQInactOp::Kind::SCALE:
                Gf256MulRow(row_ptrs[op.dst], op.alpha, sym_bytes);
                break;
            case RaptorQInactOp::Kind::ADD:
                Gf256AddRow(row_ptrs[op.dst], row_ptrs[op.src], sym_bytes);
                break;
            case RaptorQInactOp::Kind::MUL_ADD:
                Gf256MulAddRow(row_ptrs[op.dst], row_ptrs[op.src], op.alpha, sym_bytes);
                break;
        }
    }

    std::vector<const uint8_t*> c_ptrs(L, nullptr);
    for (uint16_t row = 0U; row < L; ++row) {
        c_ptrs[plan->enc_c_perm[row]] = row_ptrs[row];
    }

    std::vector<uint16_t> idxs;
    for (uint16_t r = 0U; r < r_sym; ++r) {
        const uint32_t isi = static_cast<uint32_t>(pr.k_padded) + r;
        GetGeneratorIndices(pr, isi, idxs);
        uint8_t* out_sym = repair_flat + static_cast<size_t>(r) * sym_bytes;
        std::memset(out_sym, 0, sym_bytes);
        for (uint16_t idx : idxs) {
            Gf256AddRow(out_sym, c_ptrs[idx], sym_bytes);
        }
    }
    return true;
}

bool RaptorQRfc6330Codec::DecodeBlock(
    uint16_t k_sym,
    uint16_t sym_bytes,
    const std::vector<std::pair<uint32_t, const uint8_t*>>& received_symbols,
    bool allow_partial_decode,
    RaptorQDecodeResult& out_result) const {
    out_result = RaptorQDecodeResult{};
    if (k_sym == 0U || k_sym > kRfc6330MaxK || sym_bytes == 0U) {
        return false;
    }

    const auto plan = GetOrBuildPlan(k_sym);
    const Rfc6330Params& pr = plan->params;
    const uint16_t L = pr.l;

    out_result.k_sym = k_sym;
    out_result.l_dim = L;
    out_result.recovered_mask.assign(k_sym, 0U);
    out_result.symbols_flat.assign(static_cast<size_t>(k_sym) * sym_bytes, 0U);

    // Deduplicate received symbols into systematic and repair lists.
    std::vector<uint8_t> sys_present(k_sym, 0U);
    struct RxRepair {
        uint32_t esi = 0U;
        const uint8_t* ptr = nullptr;
    };
    std::vector<RxRepair> rx_repairs;
    rx_repairs.reserve(received_symbols.size());
    std::unordered_set<uint32_t> seen_rep_esis;
    seen_rep_esis.reserve(received_symbols.size());

    uint16_t rx_sys_count = 0U;
    for (const auto& [esi, ptr] : received_symbols) {
        if (ptr == nullptr) {
            continue;
        }
        if (esi < k_sym) {
            if (sys_present[esi] == 0U) {
                sys_present[esi] = 1U;
                out_result.recovered_mask[esi] = 1U;
                std::memcpy(out_result.symbols_flat.data() + static_cast<size_t>(esi) * sym_bytes,
                            ptr,
                            sym_bytes);
                ++rx_sys_count;
            }
        } else {
            if (seen_rep_esis.insert(esi).second) {
                rx_repairs.push_back(RxRepair{esi, ptr});
            }
        }
    }

    out_result.total_present_source = rx_sys_count;

    // Zero-loss fast path
    if (rx_sys_count == k_sym) {
        out_result.full_block_recovered = true;
        out_result.rref_rank = L;
        return true;
    }

    const size_t total_rx = static_cast<size_t>(rx_sys_count) + rx_repairs.size();
    const uint16_t pad_rows = static_cast<uint16_t>(pr.k_padded - k_sym);
    const size_t m_rows_sz =
        static_cast<size_t>(pr.s + pr.h) + rx_sys_count + pad_rows + rx_repairs.size();
    if (m_rows_sz > std::numeric_limits<uint16_t>::max()) {
        return false;
    }
    const uint16_t m_rows = static_cast<uint16_t>(m_rows_sz);

    // Helper to build [A_rx | D_rx] rows consistently for Stage 1 and Stage 2.
    // Row layout:
    //   [0 .. S+H-1]             : LDPC + HDPC (D = 0)
    //   [S+H .. S+H+rx_sys-1]    : received systematic symbols
    //   [+pad_rows]              : K' - K zero-padding rows (D = 0)
    //   [+rx_repairs.size()]     : received repair symbols (ISI = ESI + (K' - K))
    auto build_equation_system = [&](std::vector<uint8_t>& mat_a,
                                     std::vector<uint8_t>& mat_d,
                                     std::vector<uint8_t>* d_nonzero) {
        mat_a.assign(static_cast<size_t>(m_rows) * L, 0U);
        mat_d.assign(static_cast<size_t>(m_rows) * sym_bytes, 0U);
        if (d_nonzero != nullptr) {
            d_nonzero->assign(m_rows, 0U);
        }

        std::memcpy(mat_a.data(), plan->precode_top_rows.data(), plan->precode_top_rows.size());
        uint16_t cur_row = static_cast<uint16_t>(pr.s + pr.h);

        for (uint16_t esi = 0U; esi < k_sym; ++esi) {
            if (sys_present[esi] == 0U) {
                continue;
            }
            uint8_t* a_row = mat_a.data() + static_cast<size_t>(cur_row) * L;
            for (uint16_t idx : plan->g_enc_indices[esi]) {
                a_row[idx] ^= 1U;
            }
            std::memcpy(mat_d.data() + static_cast<size_t>(cur_row) * sym_bytes,
                        out_result.symbols_flat.data() + static_cast<size_t>(esi) * sym_bytes,
                        sym_bytes);
            if (d_nonzero != nullptr) {
                (*d_nonzero)[cur_row] = 1U;
            }
            ++cur_row;
        }

        // Exact K' - K zero-padding constraints (critical for K < 10 and whenever K < K').
        for (uint16_t p_esi = k_sym; p_esi < pr.k_padded; ++p_esi) {
            uint8_t* a_row = mat_a.data() + static_cast<size_t>(cur_row) * L;
            for (uint16_t idx : plan->g_enc_indices[p_esi]) {
                a_row[idx] ^= 1U;
            }
            ++cur_row;
        }

        std::vector<uint16_t> idxs;
        for (const auto& rep : rx_repairs) {
            const uint32_t isi = rep.esi + static_cast<uint32_t>(pad_rows);
            GetGeneratorIndices(pr, isi, idxs);
            uint8_t* a_row = mat_a.data() + static_cast<size_t>(cur_row) * L;
            for (uint16_t idx : idxs) {
                a_row[idx] ^= 1U;
            }
            std::memcpy(mat_d.data() + static_cast<size_t>(cur_row) * sym_bytes,
                        rep.ptr,
                        sym_bytes);
            if (d_nonzero != nullptr) {
                (*d_nonzero)[cur_row] = 1U;
            }
            ++cur_row;
        }
    };

    // Stage 1: Fast RFC 6330 Phase 1-5 Inactivation Solver when total_rx >= K
    if (total_rx >= k_sym) {
        std::vector<uint8_t> A;
        std::vector<uint8_t> D;
        std::vector<uint8_t> d_nonzero;
        build_equation_system(A, D, &d_nonzero);

        std::vector<uint8_t*> d_ptrs(m_rows, nullptr);
        for (uint16_t r = 0U; r < m_rows; ++r) {
            d_ptrs[r] = D.data() + static_cast<size_t>(r) * sym_bytes;
        }
        std::vector<uint16_t> c_perm;
        if (RunPhase1To5Inactivation(pr, m_rows, A, sym_bytes, &d_ptrs, &d_nonzero, c_perm, nullptr)) {
            std::vector<const uint8_t*> c_ptrs(L, nullptr);
            for (uint16_t row = 0U; row < L; ++row) {
                c_ptrs[c_perm[row]] = d_ptrs[row];
            }

            uint16_t newly_rec = 0U;
            for (uint16_t h = 0U; h < k_sym; ++h) {
                if (sys_present[h] != 0U) {
                    continue;
                }
                uint8_t* out_sym = out_result.symbols_flat.data() + static_cast<size_t>(h) * sym_bytes;
                std::memset(out_sym, 0, sym_bytes);
                for (uint16_t idx : plan->g_enc_indices[h]) {
                    Gf256AddRow(out_sym, c_ptrs[idx], sym_bytes);
                }
                out_result.recovered_mask[h] = 1U;
                ++newly_rec;
            }

            out_result.full_block_recovered = true;
            out_result.newly_recovered_source = newly_rec;
            out_result.total_present_source = k_sym;
            out_result.rref_rank = L;
            return true;
        }
    }

    // If partial decoding is disabled, return with only received systematic symbols.
    if (!allow_partial_decode) {
        return false;
    }

    // Stage 2: Exact GF(2^8) Gauss-Jordan RREF Subspace-Projection Partial Decoder
    out_result.used_partial_rref = true;
    std::vector<uint8_t> A_rx;
    std::vector<uint8_t> D_rx;
    build_equation_system(A_rx, D_rx, nullptr);

    std::vector<int32_t> pivot_row_for_col(L, -1);
    uint16_t rank = 0U;

    for (uint16_t col = 0U; col < L && rank < m_rows; ++col) {
        uint16_t piv = rank;
        while (piv < m_rows && A_rx[static_cast<size_t>(piv) * L + col] == 0U) {
            ++piv;
        }
        if (piv == m_rows) {
            continue;  // Free column
        }
        if (piv != rank) {
            uint8_t* a1 = A_rx.data() + static_cast<size_t>(rank) * L;
            uint8_t* a2 = A_rx.data() + static_cast<size_t>(piv) * L;
            for (uint16_t c = col; c < L; ++c) {
                std::swap(a1[c], a2[c]);
            }
            uint8_t* d1 = D_rx.data() + static_cast<size_t>(rank) * sym_bytes;
            uint8_t* d2 = D_rx.data() + static_cast<size_t>(piv) * sym_bytes;
            for (uint16_t b = 0U; b < sym_bytes; ++b) {
                std::swap(d1[b], d2[b]);
            }
        }

        const uint8_t pv = A_rx[static_cast<size_t>(rank) * L + col];
        if (pv != 1U) {
            const uint8_t inv_pv = Gf256Inv(pv);
            Gf256MulRow(A_rx.data() + static_cast<size_t>(rank) * L + col, inv_pv, L - col);
            Gf256MulRow(D_rx.data() + static_cast<size_t>(rank) * sym_bytes, inv_pv, sym_bytes);
        }

        const uint8_t* piv_a = A_rx.data() + static_cast<size_t>(rank) * L + col;
        const uint8_t* piv_d = D_rx.data() + static_cast<size_t>(rank) * sym_bytes;
        for (uint16_t row = 0U; row < m_rows; ++row) {
            if (row == rank) {
                continue;
            }
            uint8_t* dst_a = A_rx.data() + static_cast<size_t>(row) * L + col;
            const uint8_t factor = dst_a[0];
            if (factor != 0U) {
                Gf256MulAddRow(dst_a, piv_a, factor, L - col);
                Gf256MulAddRow(D_rx.data() + static_cast<size_t>(row) * sym_bytes,
                               piv_d,
                               factor,
                               sym_bytes);
            }
        }

        pivot_row_for_col[col] = static_cast<int32_t>(rank);
        ++rank;
    }

    out_result.rref_rank = rank;

    // Project each missing systematic symbol's LT dependency vector onto free columns.
    std::vector<uint8_t> w(L, 0U);
    std::vector<uint8_t> cand(sym_bytes, 0U);
    uint16_t newly_rec = 0U;

    for (uint16_t h = 0U; h < k_sym; ++h) {
        if (sys_present[h] != 0U) {
            continue;
        }
        std::fill(w.begin(), w.end(), 0U);
        std::fill(cand.begin(), cand.end(), 0U);
        for (uint16_t idx : plan->g_enc_indices[h]) {
            w[idx] ^= 1U;
        }

        for (uint16_t col = 0U; col < L; ++col) {
            const int32_t p_row = pivot_row_for_col[col];
            const uint8_t alpha = w[col];
            if (p_row >= 0 && alpha != 0U) {
                Gf256MulAddRow(cand.data(),
                               D_rx.data() + static_cast<size_t>(p_row) * sym_bytes,
                               alpha,
                               sym_bytes);
                Gf256MulAddRow(w.data() + col,
                               A_rx.data() + static_cast<size_t>(p_row) * L + col,
                               alpha,
                               L - col);
            }
        }

        const bool uniquely_determined = std::all_of(
            w.begin(), w.end(), [](uint8_t v) noexcept { return v == 0U; });
        if (uniquely_determined) {
            std::memcpy(out_result.symbols_flat.data() + static_cast<size_t>(h) * sym_bytes,
                        cand.data(),
                        sym_bytes);
            out_result.recovered_mask[h] = 1U;
            ++newly_rec;
        }
    }

    out_result.newly_recovered_source = newly_rec;
    out_result.total_present_source = static_cast<uint16_t>(rx_sys_count + newly_rec);
    out_result.full_block_recovered = (out_result.total_present_source == k_sym);
    return out_result.full_block_recovered || (newly_rec > 0U);
}

size_t RaptorQRfc6330Codec::CacheSize() const {
    std::lock_guard<std::mutex> lk(cache_mtx_);
    return lru_list_.size();
}

uint64_t RaptorQRfc6330Codec::CacheHits() const {
    std::lock_guard<std::mutex> lk(cache_mtx_);
    return cache_hits_;
}

uint64_t RaptorQRfc6330Codec::CacheMisses() const {
    std::lock_guard<std::mutex> lk(cache_mtx_);
    return cache_misses_;
}

void RaptorQRfc6330Codec::ClearCache() {
    std::lock_guard<std::mutex> lk(cache_mtx_);
    lru_list_.clear();
    lru_map_.clear();
}

}  // namespace sdn_testbed
