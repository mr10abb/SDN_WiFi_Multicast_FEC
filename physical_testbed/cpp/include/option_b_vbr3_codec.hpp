#ifndef SDN_TESTBED_OPTION_B_VBR3_CODEC_HPP
#define SDN_TESTBED_OPTION_B_VBR3_CODEC_HPP

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <utility>
#include <vector>

#include "al_fec_wire.hpp"
#include "gf256_rs_codec.hpp"
#include "raptorq_rfc6330.hpp"

namespace sdn_testbed {

enum class OptionBCodecMode : uint8_t {
    AUTO = 0U,
    HARD_RS_256 = 1U,
    HARD_RAPTORQ = 2U,
};

enum class ActiveBlockCodec : uint8_t {
    RS_256 = 0U,
    RAPTORQ = 1U,
};

inline const char* OptionBCodecModeToString(OptionBCodecMode m) noexcept {
    switch (m) {
        case OptionBCodecMode::AUTO: return "auto";
        case OptionBCodecMode::HARD_RS_256: return "rs256";
        case OptionBCodecMode::HARD_RAPTORQ: return "raptorq";
    }
    return "auto";
}

inline const char* ActiveBlockCodecToString(ActiveBlockCodec c) noexcept {
    switch (c) {
        case ActiveBlockCodec::RS_256: return "RS_256";
        case ActiveBlockCodec::RAPTORQ: return "RaptorQ";
    }
    return "RS_256";
}

struct OptionBConfig {
    OptionBCodecMode mode = OptionBCodecMode::AUTO;
    RsMatrixType rs_matrix = RsMatrixType::RFC6865_VANDERMONDE;
    double ewma_alpha = 0.25;
    uint16_t upper_n_threshold = 255U;  // Switch RS_256 -> RAPTORQ when EWMA N_req > 255
    uint16_t lower_n_threshold = 240U;  // Switch RAPTORQ -> RS_256 when EWMA N_req <= 240 (hyst=15)
};

// Option B Dual-Codec Dispatcher with Eq. 15 EWMA + hysteresis around N = 255.
class OptionBDispatcher {
public:
    explicit OptionBDispatcher(OptionBConfig cfg = OptionBConfig{})
        : cfg_(cfg) {
        if (cfg_.mode == OptionBCodecMode::HARD_RAPTORQ) {
            active_codec_ = ActiveBlockCodec::RAPTORQ;
        } else {
            active_codec_ = ActiveBlockCodec::RS_256;
        }
    }

    ActiveBlockCodec SelectCodec(uint16_t k_sym, uint16_t r_tx) noexcept {
        const double n_cur = static_cast<double>(k_sym) + static_cast<double>(r_tx);
        if (!initialized_) {
            ewma_n_req_ = n_cur;
            initialized_ = true;
        } else {
            ewma_n_req_ = cfg_.ewma_alpha * n_cur + (1.0 - cfg_.ewma_alpha) * ewma_n_req_;
        }

        ActiveBlockCodec next_codec = active_codec_;
        if (cfg_.mode == OptionBCodecMode::HARD_RS_256) {
            next_codec = ActiveBlockCodec::RS_256;
        } else if (cfg_.mode == OptionBCodecMode::HARD_RAPTORQ) {
            next_codec = ActiveBlockCodec::RAPTORQ;
        } else {
            if (active_codec_ == ActiveBlockCodec::RS_256) {
                if (ewma_n_req_ > static_cast<double>(cfg_.upper_n_threshold)) {
                    next_codec = ActiveBlockCodec::RAPTORQ;
                }
            } else {
                if (ewma_n_req_ <= static_cast<double>(cfg_.lower_n_threshold)) {
                    next_codec = ActiveBlockCodec::RS_256;
                }
            }
        }

        if (block_count_ > 0U && next_codec != active_codec_) {
            ++switch_count_;
        }
        active_codec_ = next_codec;
        if (active_codec_ == ActiveBlockCodec::RS_256) {
            ++rs_blocks_;
        } else {
            ++rq_blocks_;
        }
        ++block_count_;
        return active_codec_;
    }

    ActiveBlockCodec active_codec() const noexcept { return active_codec_; }

    FecSchemeId ActiveFecSchemeId() const noexcept {
        if (active_codec_ == ActiveBlockCodec::RAPTORQ) {
            return FecSchemeId::RFC6330_RAPTORQ;
        }
        return (cfg_.rs_matrix == RsMatrixType::CAUCHY)
                   ? FecSchemeId::CAUCHY_RS256
                   : FecSchemeId::RFC6865_VANDERMONDE_RS256;
    }

    RsMatrixType rs_matrix() const noexcept { return cfg_.rs_matrix; }
    double ewma_n_req() const noexcept { return ewma_n_req_; }
    uint64_t switch_count() const noexcept { return switch_count_; }
    uint64_t rs_blocks() const noexcept { return rs_blocks_; }
    uint64_t rq_blocks() const noexcept { return rq_blocks_; }
    uint64_t block_count() const noexcept { return block_count_; }

    void Reset() noexcept {
        initialized_ = false;
        ewma_n_req_ = 0.0;
        switch_count_ = 0U;
        rs_blocks_ = 0U;
        rq_blocks_ = 0U;
        block_count_ = 0U;
        active_codec_ = (cfg_.mode == OptionBCodecMode::HARD_RAPTORQ)
                            ? ActiveBlockCodec::RAPTORQ
                            : ActiveBlockCodec::RS_256;
    }

private:
    OptionBConfig cfg_{};
    bool initialized_ = false;
    double ewma_n_req_ = 0.0;
    ActiveBlockCodec active_codec_ = ActiveBlockCodec::RS_256;
    uint64_t switch_count_ = 0U;
    uint64_t rs_blocks_ = 0U;
    uint64_t rq_blocks_ = 0U;
    uint64_t block_count_ = 0U;
};

// ============================================================================
// RFC 6681 / RFC 6865 3-Octet ADUI + VBR-3 Fixed-Symbol Chunking & Packing
// ============================================================================
struct SourceAduInput {
    uint8_t flow_id = 1U;
    std::vector<uint8_t> payload;
};

struct SourceAduWireEntry {
    uint16_t esi = 0U;
    uint16_t num_symbols = 1U;
    uint16_t adu_len = 0U;
};

struct EncodedAduiBlock {
    uint16_t sbn = 0U;
    uint16_t k_sym = 0U;
    uint16_t r_sym = 0U;
    uint16_t sym_bytes = 0U;
    FecSchemeId sid = FecSchemeId::RFC6865_VANDERMONDE_RS256;
    std::vector<SourceAduWireEntry> adu_entries;
    std::vector<uint8_t> source_symbols_flat;
    std::vector<uint8_t> repair_symbols_flat;
    std::vector<std::vector<uint8_t>> repair_packets;
};

struct RecoveredAdu {
    uint16_t start_esi = 0U;
    uint16_t num_symbols = 1U;
    uint8_t flow_id = 0U;
    std::vector<uint8_t> payload;
};

struct AduiDecodeSummary {
    bool full_block_recovered = false;
    bool used_partial_rref = false;
    uint16_t k_sym = 0U;
    uint16_t sym_bytes = 0U;
    uint16_t total_present_symbols = 0U;
    uint16_t newly_recovered_symbols = 0U;
    std::vector<uint8_t> recovered_mask;
    std::vector<uint8_t> symbols_flat;
    std::vector<RecoveredAdu> recovered_adus;
};

class AduiBlockCodec {
public:
    static uint16_t ComputeAduSymbolCount(size_t adu_len, uint16_t sym_bytes) noexcept {
        if (sym_bytes == 0U) {
            return 0U;
        }
        const size_t total = 3U + adu_len;
        return static_cast<uint16_t>((total + sym_bytes - 1U) / sym_bytes);
    }

    // Serializes a single ADU into s_i * sym_bytes canonical ADUI bytes:
    //   [flow_id (1B)][len (2B BE)][ADU (L B)][0x00 zero-pad to s_i * T]
    static bool SerializeAduToAduiSymbols(uint8_t flow_id,
                                          const uint8_t* adu_payload,
                                          size_t adu_len,
                                          uint16_t sym_bytes,
                                          std::vector<uint8_t>& out_symbols) {
        if (sym_bytes == 0U || adu_len > 65535U || (adu_payload == nullptr && adu_len > 0U)) {
            return false;
        }
        const uint16_t s_i = ComputeAduSymbolCount(adu_len, sym_bytes);
        out_symbols.assign(static_cast<size_t>(s_i) * sym_bytes, 0U);
        out_symbols[0] = flow_id;
        WriteBe16(out_symbols.data() + 1U, static_cast<uint16_t>(adu_len));
        if (adu_len > 0U) {
            std::memcpy(out_symbols.data() + 3U, adu_payload, adu_len);
        }
        return true;
    }

    // Builds source symbol matrix for either standard mode (vbr3_sym_bytes == 0)
    // or VBR-3 chunked mode (vbr3_sym_bytes > 0).
    static bool BuildSourceSymbols(const std::vector<SourceAduInput>& adus,
                                   uint16_t vbr3_sym_bytes,
                                   uint16_t& out_sym_bytes,
                                   uint16_t& out_k_sym,
                                   std::vector<SourceAduWireEntry>& out_entries,
                                   std::vector<uint8_t>& out_source_flat) {
        out_sym_bytes = 0U;
        out_k_sym = 0U;
        out_entries.clear();
        out_source_flat.clear();
        if (adus.empty() || vbr3_sym_bytes > kMaxFecSymbolBytes) {
            return false;
        }

        uint16_t T = vbr3_sym_bytes;
        if (T == 0U) {
            size_t max_len = 3U;
            for (const auto& adu : adus) {
                if (adu.payload.size() > 65535U) {
                    return false;
                }
                max_len = std::max(max_len, adu.payload.size() + 3U);
            }
            if (max_len > kMaxFecSymbolBytes) {
                return false;
            }
            T = static_cast<uint16_t>(max_len);
        }

        uint32_t running_esi = 0U;
        out_entries.reserve(adus.size());
        for (const auto& adu : adus) {
            if (adu.payload.size() > 65535U) {
                return false;
            }
            const uint16_t s_i = (vbr3_sym_bytes == 0U)
                                     ? 1U
                                     : ComputeAduSymbolCount(adu.payload.size(), T);
            if (running_esi + s_i > kMaxFecSourceBlockK) {
                return false;
            }
            out_entries.push_back(SourceAduWireEntry{
                static_cast<uint16_t>(running_esi),
                s_i,
                static_cast<uint16_t>(adu.payload.size())});
            running_esi += s_i;
        }

        out_sym_bytes = T;
        out_k_sym = static_cast<uint16_t>(running_esi);
        out_source_flat.assign(static_cast<size_t>(out_k_sym) * T, 0U);

        std::vector<uint8_t> chunk;
        for (size_t i = 0U; i < adus.size(); ++i) {
            if (!SerializeAduToAduiSymbols(adus[i].flow_id,
                                           adus[i].payload.data(),
                                           adus[i].payload.size(),
                                           T,
                                           chunk)) {
                return false;
            }
            const size_t dst_off = static_cast<size_t>(out_entries[i].esi) * T;
            std::memcpy(out_source_flat.data() + dst_off, chunk.data(), chunk.size());
        }
        return true;
    }

    static bool BuildPackedRepairPackets(uint16_t sbn,
                                         uint16_t k_sym,
                                         uint16_t r_sym,
                                         uint16_t sym_bytes,
                                         FecSchemeId sid,
                                         uint16_t m_pack,
                                         const uint8_t* repair_flat,
                                         std::vector<std::vector<uint8_t>>& out_packets) {
        out_packets.clear();
        if (r_sym == 0U) {
            return true;
        }
        if (repair_flat == nullptr || k_sym == 0U || sym_bytes == 0U) {
            return false;
        }
        const uint16_t pack_g = std::max<uint16_t>(1U, m_pack);
        for (uint16_t offset = 0U; offset < r_sym; offset = static_cast<uint16_t>(offset + pack_g)) {
            const uint16_t g = static_cast<uint16_t>(std::min<uint32_t>(pack_g, r_sym - offset));
            RepairFecHeader hdr{};
            hdr.sbn = sbn;
            hdr.esi = static_cast<uint16_t>(k_sym + offset);
            hdr.sbl_k = k_sym;
            hdr.sid = sid;
            hdr.sym_bytes = sym_bytes;

            std::vector<uint8_t> pkt(kRepairFecHeaderBytes + static_cast<size_t>(g) * sym_bytes);
            if (PackRepairFecHeader(pkt.data(), hdr) != kRepairFecHeaderBytes) {
                return false;
            }
            std::memcpy(pkt.data() + kRepairFecHeaderBytes,
                        repair_flat + static_cast<size_t>(offset) * sym_bytes,
                        static_cast<size_t>(g) * sym_bytes);
            out_packets.push_back(std::move(pkt));
        }
        return true;
    }

    static bool EncodeBlock(uint16_t sbn,
                            const std::vector<SourceAduInput>& adus,
                            uint16_t r_sym,
                            uint16_t vbr3_sym_bytes,
                            uint16_t m_pack,
                            OptionBDispatcher& dispatcher,
                            const Gf256RsCodec& rs_codec,
                            const RaptorQRfc6330Codec& rq_codec,
                            EncodedAduiBlock& out_block) {
        out_block = EncodedAduiBlock{};
        out_block.sbn = sbn;
        out_block.r_sym = r_sym;

        if (!BuildSourceSymbols(adus,
                                vbr3_sym_bytes,
                                out_block.sym_bytes,
                                out_block.k_sym,
                                out_block.adu_entries,
                                out_block.source_symbols_flat)) {
            return false;
        }

        const ActiveBlockCodec chosen = dispatcher.SelectCodec(out_block.k_sym, r_sym);
        out_block.sid = dispatcher.ActiveFecSchemeId();
        out_block.repair_symbols_flat.assign(
            static_cast<size_t>(r_sym) * out_block.sym_bytes, 0U);

        bool ok = false;
        if (chosen == ActiveBlockCodec::RAPTORQ) {
            ok = rq_codec.EncodeBlock(out_block.k_sym,
                                      r_sym,
                                      out_block.sym_bytes,
                                      out_block.source_symbols_flat.data(),
                                      out_block.repair_symbols_flat.data());
        } else {
            ok = rs_codec.EncodeBlock(out_block.k_sym,
                                      r_sym,
                                      out_block.sym_bytes,
                                      dispatcher.rs_matrix(),
                                      out_block.source_symbols_flat.data(),
                                      out_block.repair_symbols_flat.data());
        }
        if (!ok) {
            return false;
        }

        return BuildPackedRepairPackets(sbn,
                                        out_block.k_sym,
                                        r_sym,
                                        out_block.sym_bytes,
                                        out_block.sid,
                                        m_pack,
                                        out_block.repair_symbols_flat.data(),
                                        out_block.repair_packets);
    }

    static bool UnpackRepairPacket(
        const uint8_t* pkt,
        size_t pkt_len,
        RepairFecHeader& out_hdr,
        std::vector<std::pair<uint32_t, const uint8_t*>>& out_symbols) {
        size_t g = 0U;
        if (!ParseRepairFecPacket(pkt, pkt_len, out_hdr, g)) {
            return false;
        }
        out_symbols.reserve(out_symbols.size() + g);
        for (size_t j = 0U; j < g; ++j) {
            const uint32_t esi = static_cast<uint32_t>(out_hdr.esi) + static_cast<uint32_t>(j);
            const uint8_t* sym_ptr =
                pkt + kRepairFecHeaderBytes + j * static_cast<size_t>(out_hdr.sym_bytes);
            out_symbols.emplace_back(esi, sym_ptr);
        }
        return true;
    }

    // Extracts complete ADUs from recovered symbols (supporting both full and partial blocks).
    // In VBR-3 chunked mode, known_sys_adu_spans (e.g. received systematic ADUs' (esi, s_i))
    // provide exact boundary anchors so ADUs after an unrecovered earlier ADU can still be salvaged.
    static void ExtractCompleteAdus(uint16_t k_sym,
                                    uint16_t sym_bytes,
                                    bool is_vbr3_chunked,
                                    const std::vector<uint8_t>& recovered_mask,
                                    const std::vector<uint8_t>& symbols_flat,
                                    const std::vector<SourceAduWireEntry>& known_sys_adu_spans,
                                    std::vector<RecoveredAdu>& out_adus) {
        out_adus.clear();
        if (k_sym == 0U || sym_bytes < 3U || recovered_mask.size() < k_sym ||
            symbols_flat.size() < static_cast<size_t>(k_sym) * sym_bytes) {
            return;
        }

        auto try_extract_at = [&](uint16_t esi, uint16_t& out_span) -> bool {
            out_span = 1U;
            if (recovered_mask[esi] == 0U) {
                return false;
            }
            const uint8_t* sym0 = symbols_flat.data() + static_cast<size_t>(esi) * sym_bytes;
            const uint8_t flow_id = sym0[0];
            const uint16_t adu_len = ReadBe16(sym0 + 1U);
            const size_t max_bytes = static_cast<size_t>(k_sym - esi) * sym_bytes;
            if (static_cast<size_t>(adu_len) + 3U > max_bytes) {
                return false;
            }

            const uint16_t span = is_vbr3_chunked ? ComputeAduSymbolCount(adu_len, sym_bytes) : 1U;
            if (!is_vbr3_chunked && (static_cast<size_t>(adu_len) + 3U > sym_bytes)) {
                return false;
            }
            if (static_cast<uint32_t>(esi) + span > k_sym) {
                return false;
            }
            out_span = span;

            for (uint16_t q = 0U; q < span; ++q) {
                if (recovered_mask[esi + q] == 0U) {
                    return false;
                }
            }

            const size_t total_span_bytes = static_cast<size_t>(span) * sym_bytes;
            for (size_t pad_off = 3U + adu_len; pad_off < total_span_bytes; ++pad_off) {
                if (sym0[pad_off] != 0U) {
                    return false;
                }
            }

            RecoveredAdu rec{};
            rec.start_esi = esi;
            rec.num_symbols = span;
            rec.flow_id = flow_id;
            rec.payload.assign(sym0 + 3U, sym0 + 3U + adu_len);
            out_adus.push_back(std::move(rec));
            return true;
        };

        if (!is_vbr3_chunked) {
            for (uint16_t esi = 0U; esi < k_sym; ++esi) {
                uint16_t span = 1U;
                (void)try_extract_at(esi, span);
            }
            return;
        }

        std::vector<uint8_t> is_anchor(k_sym, 0U);
        is_anchor[0] = 1U;
        for (const auto& sp : known_sys_adu_spans) {
            if (sp.esi < k_sym) {
                is_anchor[sp.esi] = 1U;
            }
            const uint32_t next_esi = static_cast<uint32_t>(sp.esi) + sp.num_symbols;
            if (next_esi < k_sym) {
                is_anchor[next_esi] = 1U;
            }
        }

        uint16_t esi = 0U;
        while (esi < k_sym) {
            if (is_anchor[esi] == 0U || recovered_mask[esi] == 0U) {
                ++esi;
                continue;
            }
            uint16_t span = 1U;
            const bool extracted = try_extract_at(esi, span);
            // Even if tail chunks of this ADU are missing, if its header symbol was present
            // and span is valid, advance to esi + span and anchor the next ADU!
            const uint8_t* sym0 = symbols_flat.data() + static_cast<size_t>(esi) * sym_bytes;
            const uint16_t adu_len = ReadBe16(sym0 + 1U);
            const size_t max_bytes = static_cast<size_t>(k_sym - esi) * sym_bytes;
            if (extracted || (static_cast<size_t>(adu_len) + 3U <= max_bytes)) {
                const uint16_t adv = ComputeAduSymbolCount(adu_len, sym_bytes);
                if (static_cast<uint32_t>(esi) + adv < k_sym) {
                    is_anchor[esi + adv] = 1U;
                }
                esi = static_cast<uint16_t>(esi + std::max<uint16_t>(1U, adv));
            } else {
                ++esi;
            }
        }
    }

    static bool DecodeBlock(
        uint16_t k_sym,
        uint16_t r_sym_hint,
        uint16_t sym_bytes,
        FecSchemeId sid,
        bool is_vbr3_chunked,
        const std::vector<std::pair<uint32_t, const uint8_t*>>& received_symbols,
        const std::vector<SourceAduWireEntry>& known_sys_adu_spans,
        bool allow_partial_decode,
        const Gf256RsCodec& rs_codec,
        const RaptorQRfc6330Codec& rq_codec,
        AduiDecodeSummary& out_summary) {
        out_summary = AduiDecodeSummary{};
        out_summary.k_sym = k_sym;
        out_summary.sym_bytes = sym_bytes;

        if (sid == FecSchemeId::RFC6330_RAPTORQ) {
            RaptorQDecodeResult rq_res{};
            (void)rq_codec.DecodeBlock(
                k_sym, sym_bytes, received_symbols, allow_partial_decode, rq_res);
            out_summary.full_block_recovered = rq_res.full_block_recovered;
            out_summary.used_partial_rref = rq_res.used_partial_rref;
            out_summary.total_present_symbols = rq_res.total_present_source;
            out_summary.newly_recovered_symbols = rq_res.newly_recovered_source;
            out_summary.recovered_mask = std::move(rq_res.recovered_mask);
            out_summary.symbols_flat = std::move(rq_res.symbols_flat);
        } else {
            const RsMatrixType mat_type = (sid == FecSchemeId::CAUCHY_RS256)
                                              ? RsMatrixType::CAUCHY
                                              : RsMatrixType::RFC6865_VANDERMONDE;
            RsDecodeResult rs_res{};
            (void)rs_codec.DecodeBlock(
                k_sym, r_sym_hint, sym_bytes, mat_type, received_symbols, allow_partial_decode, rs_res);
            out_summary.full_block_recovered = rs_res.full_block_recovered;
            out_summary.total_present_symbols = rs_res.total_present_source;
            out_summary.newly_recovered_symbols = rs_res.newly_recovered_source;
            out_summary.recovered_mask = std::move(rs_res.recovered_mask);
            out_summary.symbols_flat = std::move(rs_res.symbols_flat);
        }

        ExtractCompleteAdus(k_sym,
                            sym_bytes,
                            is_vbr3_chunked,
                            out_summary.recovered_mask,
                            out_summary.symbols_flat,
                            known_sys_adu_spans,
                            out_summary.recovered_adus);
        return out_summary.full_block_recovered || (out_summary.newly_recovered_symbols > 0U);
    }
};

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_OPTION_B_VBR3_CODEC_HPP
