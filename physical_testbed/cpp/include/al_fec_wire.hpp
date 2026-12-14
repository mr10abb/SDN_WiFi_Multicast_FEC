#ifndef SDN_TESTBED_AL_FEC_WIRE_HPP
#define SDN_TESTBED_AL_FEC_WIRE_HPP

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "rtp_probe_wire.hpp"

namespace sdn_testbed {

inline constexpr size_t kSourceFecTrailerBytes = 4U;
inline constexpr size_t kRepairFecHeaderBytes = 8U;
inline constexpr size_t kMaxEthernetUdpPayloadBytes = 1472U;
inline constexpr size_t kMaxFecSourceBlockK = 56403U;
inline constexpr size_t kMaxFecSymbolBytes = 16383U;
inline constexpr size_t kCompactHeartbeatBytes = 14U;
inline constexpr size_t kCompactDiagBaseBytes = 16U;
inline constexpr size_t kCompactDiagItemBytes = 24U;
inline constexpr size_t kCompoundRtcpXrBytes = 96U;
inline constexpr size_t kNorthboundCapControlBytes = 8U;
inline constexpr size_t kLoopbackShimBytes = 2U;
inline constexpr size_t kRawIpv4HeaderBytes = 20U;
inline constexpr size_t kRawUdpHeaderBytes = 8U;

inline constexpr uint16_t kNorthboundCapMagic = 0x4E42U;
inline constexpr uint16_t kNorthboundGateSource = 0xFFFFU;
inline constexpr uint16_t kTelemetryPort = 9100U;
inline constexpr uint16_t kNorthboundCapPort = 9102U;
inline constexpr uint8_t kDscpCs4AcVi = 32U;
inline constexpr uint8_t kIpTosCs4AcVi = 0x80U;

// 2-bit FEC Scheme ID (Sid) in RFC 6363 FSSI field.
enum class FecSchemeId : uint8_t {
    RFC6865_VANDERMONDE_RS256 = 0U,
    RFC6330_RAPTORQ = 1U,
    CAUCHY_RS256 = 2U,
    RESERVED = 3U,
};

inline const char* FecSchemeIdToString(FecSchemeId sid) noexcept {
    switch (sid) {
        case FecSchemeId::RFC6865_VANDERMONDE_RS256: return "RFC6865-RS256";
        case FecSchemeId::RFC6330_RAPTORQ: return "RFC6330-RaptorQ";
        case FecSchemeId::CAUCHY_RS256: return "Cauchy-RS256";
        case FecSchemeId::RESERVED: return "Reserved";
    }
    return "Unknown";
}

// ============================================================================
// 1. RFC 6363 / RFC 6681 Format A 4 B Appended Source FEC Payload ID Trailer
// ============================================================================
struct SourceFecTrailer {
    uint16_t sbn = 0U;
    uint16_t esi = 0U;
};

inline size_t PackSourceFecTrailer(uint8_t* dst, uint16_t sbn, uint16_t esi) noexcept {
    if (dst == nullptr) {
        return 0U;
    }
    WriteBe16(dst + 0U, sbn);
    WriteBe16(dst + 2U, esi);
    return kSourceFecTrailerBytes;
}

inline size_t PackSourceFecTrailer(uint8_t* dst, const SourceFecTrailer& trailer) noexcept {
    return PackSourceFecTrailer(dst, trailer.sbn, trailer.esi);
}

inline void AppendSourceFecTrailer(std::vector<uint8_t>& pkt,
                                   uint16_t sbn,
                                   uint16_t esi) {
    const size_t old_sz = pkt.size();
    pkt.resize(old_sz + kSourceFecTrailerBytes);
    PackSourceFecTrailer(pkt.data() + old_sz, sbn, esi);
}

inline bool ParseSourceFecTrailer(const uint8_t* trailer_src,
                                  size_t trailer_len,
                                  SourceFecTrailer& out) noexcept {
    if (trailer_src == nullptr || trailer_len < kSourceFecTrailerBytes) {
        return false;
    }
    out.sbn = ReadBe16(trailer_src + 0U);
    out.esi = ReadBe16(trailer_src + 2U);
    return true;
}

inline bool SplitSourcePacketWithTrailer(const uint8_t* pkt,
                                         size_t pkt_len,
                                         size_t& out_adu_len,
                                         SourceFecTrailer& out_trailer) noexcept {
    if (pkt == nullptr || pkt_len < kSourceFecTrailerBytes) {
        return false;
    }
    out_adu_len = pkt_len - kSourceFecTrailerBytes;
    return ParseSourceFecTrailer(pkt + out_adu_len, kSourceFecTrailerBytes, out_trailer);
}

// ============================================================================
// 2. RFC 6681 Format A (6 B) + RFC 6363 FSSI (2 B) = 8 B Repair Header
// ============================================================================
struct RepairFecHeader {
    uint16_t sbn = 0U;
    uint16_t esi = 0U;        // Starting repair ESI (>= sbl_k)
    uint16_t sbl_k = 0U;      // Source Block Length K_sym (1 .. 56403)
    FecSchemeId sid = FecSchemeId::RFC6865_VANDERMONDE_RS256;
    uint16_t sym_bytes = 0U;  // T (1 .. 16383)
};

inline size_t PackRepairFecHeader(uint8_t* dst, const RepairFecHeader& hdr) noexcept {
    if (dst == nullptr || hdr.sbl_k == 0U || hdr.sbl_k > kMaxFecSourceBlockK ||
        hdr.sym_bytes == 0U || hdr.sym_bytes > kMaxFecSymbolBytes) {
        return 0U;
    }
    WriteBe16(dst + 0U, hdr.sbn);
    WriteBe16(dst + 2U, hdr.esi);
    WriteBe16(dst + 4U, hdr.sbl_k);
    const uint16_t fssi = static_cast<uint16_t>(
        ((static_cast<uint16_t>(hdr.sid) & 0x03U) << 14U) |
        (hdr.sym_bytes & 0x3FFFU));
    WriteBe16(dst + 6U, fssi);
    return kRepairFecHeaderBytes;
}

inline bool ParseRepairFecHeader(const uint8_t* src,
                                 size_t len,
                                 RepairFecHeader& out) noexcept {
    out = RepairFecHeader{};
    if (src == nullptr || len < kRepairFecHeaderBytes) {
        return false;
    }
    out.sbn = ReadBe16(src + 0U);
    out.esi = ReadBe16(src + 2U);
    out.sbl_k = ReadBe16(src + 4U);
    const uint16_t fssi = ReadBe16(src + 6U);
    out.sid = static_cast<FecSchemeId>((fssi >> 14U) & 0x03U);
    out.sym_bytes = static_cast<uint16_t>(fssi & 0x3FFFU);
    if (out.sbl_k == 0U || out.sbl_k > kMaxFecSourceBlockK || out.sym_bytes == 0U) {
        return false;
    }
    return true;
}

inline bool ParseRepairFecPacket(const uint8_t* pkt,
                                 size_t pkt_len,
                                 RepairFecHeader& out_hdr,
                                 size_t& out_packed_g) noexcept {
    out_packed_g = 0U;
    if (!ParseRepairFecHeader(pkt, pkt_len, out_hdr)) {
        return false;
    }
    if (pkt_len <= kRepairFecHeaderBytes) {
        return false;
    }
    const size_t payload_bytes = pkt_len - kRepairFecHeaderBytes;
    if ((payload_bytes % static_cast<size_t>(out_hdr.sym_bytes)) != 0U) {
        return false;
    }
    out_packed_g = payload_bytes / static_cast<size_t>(out_hdr.sym_bytes);
    return out_packed_g >= 1U;
}

// ============================================================================
// 3. Compact ET-UDP Telemetry (14 B Quiet Heartbeat / 16+24*F B Diagnostic)
// ============================================================================
struct CompactHeartbeat14B {
    uint8_t byte0 = 0x83U;  // Must satisfy (byte0 & 0x8FU) == 0x83U
    uint8_t pad = 0U;       // Must not be 201 (RTCP RR PT)
    uint16_t ue_id = 0U;
    uint16_t ap_id = 0U;
    uint16_t report_seq = 0U;
    uint32_t flow_bitmap = 0U;
    int16_t rssi_dbm_x100 = 0;

    bool emergency_alert() const noexcept { return (byte0 & 0x40U) != 0U; }
    void set_emergency_alert(bool alert) noexcept {
        byte0 = static_cast<uint8_t>((byte0 & 0xB0U) | (alert ? 0x40U : 0x00U) | 0x83U);
    }
};

inline size_t PackCompactHeartbeat14B(uint8_t* dst,
                                      const CompactHeartbeat14B& hb) noexcept {
    if (dst == nullptr) {
        return 0U;
    }
    const uint8_t b0 = static_cast<uint8_t>((hb.byte0 & 0x70U) | 0x83U);
    const uint8_t pad = (hb.pad == 201U) ? 0U : hb.pad;
    dst[0] = b0;
    dst[1] = pad;
    WriteBe16(dst + 2U, hb.ue_id);
    WriteBe16(dst + 4U, hb.ap_id);
    WriteBe16(dst + 6U, hb.report_seq);
    WriteBe32(dst + 8U, hb.flow_bitmap);
    WriteBe16(dst + 12U, static_cast<uint16_t>(hb.rssi_dbm_x100));
    return kCompactHeartbeatBytes;
}

inline bool ParseCompactHeartbeat14B(const uint8_t* src,
                                     size_t len,
                                     CompactHeartbeat14B& out) noexcept {
    out = CompactHeartbeat14B{};
    if (src == nullptr || len != kCompactHeartbeatBytes) {
        return false;
    }
    if ((src[0] & 0x8FU) != 0x83U || src[1] == 201U) {
        return false;
    }
    out.byte0 = src[0];
    out.pad = src[1];
    out.ue_id = ReadBe16(src + 2U);
    out.ap_id = ReadBe16(src + 4U);
    out.report_seq = ReadBe16(src + 6U);
    out.flow_bitmap = ReadBe32(src + 8U);
    out.rssi_dbm_x100 = static_cast<int16_t>(ReadBe16(src + 12U));
    return true;
}

struct CompactDiagFlowItem {
    uint16_t flow_id = 0U;
    uint16_t pre_fec_loss_permille = 0U;
    uint8_t failed_blocks = 0U;
    uint8_t observed_blocks = 0U;
    uint16_t obs_sys_pkts = 0U;
    uint16_t erased_sys_pkts = 0U;
    uint16_t max_burst_run = 0U;
    uint16_t mean_burst_run_x100 = 0U;
    int16_t min_symbol_surplus_x10 = 0;
    uint16_t block_erasure_var_x10000 = 0U;
    uint8_t active_codec_id = 0U;
    uint8_t rx_max_layer_seen = 0U;
    uint16_t rx_repair_pkts_obs = 0U;
    uint16_t recovered_blocks = 0U;
};

struct CompactDiagReport {
    uint8_t byte0 = 0x03U;  // Must satisfy (byte0 & 0x8FU) == 0x03U
    uint8_t frag_idx = 0U;
    uint8_t num_frags = 1U;
    uint16_t ue_id = 0U;
    uint16_t ap_id = 0U;
    uint16_t report_seq = 0U;
    int16_t snr_db_x100 = 0;
    int16_t rssi_dbm_x100 = 0;
    uint16_t flow_bitmap_lo16 = 0U;
    std::vector<CompactDiagFlowItem> items;

    size_t SerializedSize() const noexcept {
        const size_t f = std::min<size_t>(items.size(), 255U);
        return kCompactDiagBaseBytes + f * kCompactDiagItemBytes;
    }

    bool emergency_alert() const noexcept { return (byte0 & 0x40U) != 0U; }
    void set_emergency_alert(bool alert) noexcept {
        byte0 = static_cast<uint8_t>((byte0 & 0x30U) | (alert ? 0x40U : 0x00U) | 0x03U);
    }
};

inline size_t PackCompactDiagReport(std::vector<uint8_t>& out_buf,
                                    const CompactDiagReport& rep) {
    const uint8_t num_flows = static_cast<uint8_t>(std::min<size_t>(rep.items.size(), 255U));
    const size_t total_len =
        kCompactDiagBaseBytes + static_cast<size_t>(num_flows) * kCompactDiagItemBytes;
    out_buf.resize(total_len);

    uint8_t* p = out_buf.data();
    p[0] = static_cast<uint8_t>((rep.byte0 & 0x70U) | 0x03U);
    p[1] = rep.frag_idx;
    p[2] = rep.num_frags;
    p[3] = num_flows;
    WriteBe16(p + 4U, rep.ue_id);
    WriteBe16(p + 6U, rep.ap_id);
    WriteBe16(p + 8U, rep.report_seq);
    WriteBe16(p + 10U, static_cast<uint16_t>(rep.snr_db_x100));
    WriteBe16(p + 12U, static_cast<uint16_t>(rep.rssi_dbm_x100));
    WriteBe16(p + 14U, rep.flow_bitmap_lo16);

    for (uint8_t i = 0U; i < num_flows; ++i) {
        const CompactDiagFlowItem& it = rep.items[i];
        uint8_t* q = p + kCompactDiagBaseBytes + static_cast<size_t>(i) * kCompactDiagItemBytes;
        WriteBe16(q + 0U, it.flow_id);
        WriteBe16(q + 2U, it.pre_fec_loss_permille);
        q[4] = it.failed_blocks;
        q[5] = it.observed_blocks;
        WriteBe16(q + 6U, it.obs_sys_pkts);
        WriteBe16(q + 8U, it.erased_sys_pkts);
        WriteBe16(q + 10U, it.max_burst_run);
        WriteBe16(q + 12U, it.mean_burst_run_x100);
        WriteBe16(q + 14U, static_cast<uint16_t>(it.min_symbol_surplus_x10));
        WriteBe16(q + 16U, it.block_erasure_var_x10000);
        q[18] = it.active_codec_id;
        q[19] = it.rx_max_layer_seen;
        WriteBe16(q + 20U, it.rx_repair_pkts_obs);
        WriteBe16(q + 22U, it.recovered_blocks);
    }
    return total_len;
}

inline bool ParseCompactDiagReport(const uint8_t* src,
                                   size_t len,
                                   CompactDiagReport& out) {
    out = CompactDiagReport{};
    if (src == nullptr || len < kCompactDiagBaseBytes || (src[0] & 0x8FU) != 0x03U) {
        return false;
    }
    const uint8_t num_flows = src[3];
    const size_t expected_len =
        kCompactDiagBaseBytes + static_cast<size_t>(num_flows) * kCompactDiagItemBytes;
    if (len != expected_len) {
        return false;
    }
    out.byte0 = src[0];
    out.frag_idx = src[1];
    out.num_frags = src[2];
    out.ue_id = ReadBe16(src + 4U);
    out.ap_id = ReadBe16(src + 6U);
    out.report_seq = ReadBe16(src + 8U);
    out.snr_db_x100 = static_cast<int16_t>(ReadBe16(src + 10U));
    out.rssi_dbm_x100 = static_cast<int16_t>(ReadBe16(src + 12U));
    out.flow_bitmap_lo16 = ReadBe16(src + 14U);

    out.items.resize(num_flows);
    for (uint8_t i = 0U; i < num_flows; ++i) {
        const uint8_t* q =
            src + kCompactDiagBaseBytes + static_cast<size_t>(i) * kCompactDiagItemBytes;
        CompactDiagFlowItem& it = out.items[i];
        it.flow_id = ReadBe16(q + 0U);
        it.pre_fec_loss_permille = ReadBe16(q + 2U);
        it.failed_blocks = q[4];
        it.observed_blocks = q[5];
        it.obs_sys_pkts = ReadBe16(q + 6U);
        it.erased_sys_pkts = ReadBe16(q + 8U);
        it.max_burst_run = ReadBe16(q + 10U);
        it.mean_burst_run_x100 = ReadBe16(q + 12U);
        it.min_symbol_surplus_x10 = static_cast<int16_t>(ReadBe16(q + 14U));
        it.block_erasure_var_x10000 = ReadBe16(q + 16U);
        it.active_codec_id = q[18];
        it.rx_max_layer_seen = q[19];
        it.rx_repair_pkts_obs = ReadBe16(q + 20U);
        it.recovered_blocks = ReadBe16(q + 22U);
    }
    return true;
}

// ============================================================================
// 4. Genuine 96 B IETF RFC 3550 + RFC 3611 Compound RTCP XR (RR + SDES + XR BT=7)
// ============================================================================
struct CompoundRtcpXrReport {
    // Common SSRC identifiers
    uint32_t sender_ssrc = 0x53450001U;  // 0x53450000 | ue_id
    uint32_t source_ssrc = 0x53440001U;  // 0x53440000 | flow_id

    // Packet 1 (32 B): RFC 3550 RR Report Block
    uint8_t fraction_lost = 0U;
    uint32_t cum_lost = 0U;              // 24-bit unsigned/signed clamped to 0..0xFFFFFF
    uint32_t ext_high_seq = 0U;
    uint32_t jitter_90k = 0U;
    uint32_t lsr = 0U;
    uint32_t dlsr = 0U;

    // Packet 2 (20 B): RFC 3550 SDES CNAME (max 9 ASCII chars inside 12 B chunk)
    std::string cname = "ue1@ap1";

    // Packet 3 (44 B): RFC 3611 XR BT=7 VoIP Metrics Report Block
    uint8_t loss_rate = 0U;              // min(255, round(l_hat * 256))
    uint8_t discard_rate = 0U;           // min(255, round(e_hat * 256))
    uint8_t burst_density = 0U;
    uint8_t gap_density = 0U;
    uint16_t burst_duration_ms = 0U;
    uint16_t gap_duration_ms = 0U;
    uint16_t round_trip_delay_ms = 0U;
    uint16_t end_system_delay_ms = 0U;
    int8_t signal_level_dbm = 127;       // [-127, 0] dBm or 127 (unavailable)
    int8_t noise_level_dbm = 127;        // [-127, 0] dBm or 127 (unavailable)
    uint8_t rerl = 127U;
    uint8_t gmin = 127U;
    uint8_t r_factor = 127U;
    uint8_t ext_r_factor = 127U;
    uint8_t mos_lq = 127U;
    uint8_t mos_cq = 127U;
    uint8_t rx_config = 0U;
    uint8_t xr_reserved = 0U;
    uint16_t jb_nominal_ms = 0U;
    uint16_t jb_maximum_ms = 0U;
    uint16_t jb_abs_max_ms = 0U;
};

inline uint8_t ScaleRfc3611Fraction(double rate) noexcept {
    if (!std::isfinite(rate) || rate <= 0.0) {
        return 0U;
    }
    const long v = std::lround(rate * 256.0);
    if (v <= 0L) {
        return 0U;
    }
    if (v >= 255L) {
        return 255U;
    }
    return static_cast<uint8_t>(v);
}

inline int8_t ClampRfc3611Dbm(double dbm) noexcept {
    if (!std::isfinite(dbm)) {
        return 127;
    }
    const long v = std::lround(dbm);
    if (v < -127L) {
        return -127;
    }
    if (v > 0L) {
        return 0;
    }
    return static_cast<int8_t>(v);
}

inline std::string FormatRfc3550SdesCname(uint16_t ue_id, uint16_t ap_id) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "ue%u@ap%u",
                  static_cast<unsigned>(ue_id), static_cast<unsigned>(ap_id));
    std::string s(buf);
    if (s.size() > 9U) {
        s.resize(9U);
    }
    return s;
}

inline std::array<uint8_t, kCompoundRtcpXrBytes> PackCompoundRtcpXr96B(
    const CompoundRtcpXrReport& rep) noexcept {
    std::array<uint8_t, kCompoundRtcpXrBytes> buf{};
    uint8_t* p = buf.data();

    // Packet 1 (32 B, offsets 0..31): RFC 3550 RR (PT=201, RC=1, length=7)
    p[0] = 0x81U;
    p[1] = 201U;
    WriteBe16(p + 2U, 7U);
    WriteBe32(p + 4U, rep.sender_ssrc);
    WriteBe32(p + 8U, rep.source_ssrc);
    p[12] = rep.fraction_lost;
    WriteBe24(p + 13U, rep.cum_lost & 0x00FFFFFFU);
    WriteBe32(p + 16U, rep.ext_high_seq);
    WriteBe32(p + 20U, rep.jitter_90k);
    WriteBe32(p + 24U, rep.lsr);
    WriteBe32(p + 28U, rep.dlsr);

    // Packet 2 (20 B, offsets 32..51): RFC 3550 SDES CNAME (PT=202, SC=1, length=4)
    p[32] = 0x81U;
    p[33] = 202U;
    WriteBe16(p + 34U, 4U);
    WriteBe32(p + 36U, rep.sender_ssrc);
    const size_t cname_len = std::min<size_t>(rep.cname.size(), 9U);
    p[40] = 1U;  // SDES item type = CNAME
    p[41] = static_cast<uint8_t>(cname_len);
    for (size_t i = 0U; i < cname_len; ++i) {
        p[42U + i] = static_cast<uint8_t>(rep.cname[i]);
    }
    for (size_t i = 42U + cname_len; i < 52U; ++i) {
        p[i] = 0U;  // END (0x00) + 32-bit padding
    }

    // Packet 3 (44 B, offsets 52..95): RFC 3611 XR (PT=207, length=10) + BT=7 (block_len=8)
    p[52] = 0x80U;
    p[53] = 207U;
    WriteBe16(p + 54U, 10U);
    WriteBe32(p + 56U, rep.sender_ssrc);

    p[60] = 7U;    // BT = 7 (VoIP Metrics Report Block)
    p[61] = 0U;    // Type-specific reserved
    WriteBe16(p + 62U, 8U);
    WriteBe32(p + 64U, rep.source_ssrc);
    p[68] = rep.loss_rate;
    p[69] = rep.discard_rate;
    p[70] = rep.burst_density;
    p[71] = rep.gap_density;
    WriteBe16(p + 72U, rep.burst_duration_ms);
    WriteBe16(p + 74U, rep.gap_duration_ms);
    WriteBe16(p + 76U, rep.round_trip_delay_ms);
    WriteBe16(p + 78U, rep.end_system_delay_ms);
    p[80] = static_cast<uint8_t>(rep.signal_level_dbm);
    p[81] = static_cast<uint8_t>(rep.noise_level_dbm);
    p[82] = rep.rerl;
    p[83] = rep.gmin;
    p[84] = rep.r_factor;
    p[85] = rep.ext_r_factor;
    p[86] = rep.mos_lq;
    p[87] = rep.mos_cq;
    p[88] = rep.rx_config;
    p[89] = rep.xr_reserved;
    WriteBe16(p + 90U, rep.jb_nominal_ms);
    WriteBe16(p + 92U, rep.jb_maximum_ms);
    WriteBe16(p + 94U, rep.jb_abs_max_ms);

    return buf;
}

inline bool ParseCompoundRtcpXr96B(const uint8_t* src,
                                   size_t len,
                                   CompoundRtcpXrReport& out) {
    out = CompoundRtcpXrReport{};
    if (src == nullptr || len < kCompoundRtcpXrBytes) {
        return false;
    }
    // Validate Packet 1 (RR PT=201)
    if ((src[0] & 0xC0U) != 0x80U || (src[0] & 0x1FU) < 1U || src[1] != 201U ||
        ReadBe16(src + 2U) != 7U) {
        return false;
    }
    // Validate Packet 2 (SDES PT=202)
    if ((src[32] & 0xC0U) != 0x80U || (src[32] & 0x1FU) < 1U || src[33] != 202U ||
        ReadBe16(src + 34U) != 4U || src[40] != 1U || src[41] > 9U) {
        return false;
    }
    // Validate Packet 3 (XR PT=207, BT=7, block_length=8)
    if ((src[52] & 0xC0U) != 0x80U || src[53] != 207U || ReadBe16(src + 54U) != 10U ||
        src[60] != 7U || ReadBe16(src + 62U) != 8U) {
        return false;
    }

    out.sender_ssrc = ReadBe32(src + 4U);
    out.source_ssrc = ReadBe32(src + 8U);
    out.fraction_lost = src[12];
    out.cum_lost = ReadBe24(src + 13U);
    out.ext_high_seq = ReadBe32(src + 16U);
    out.jitter_90k = ReadBe32(src + 20U);
    out.lsr = ReadBe32(src + 24U);
    out.dlsr = ReadBe32(src + 28U);

    const uint8_t cname_len = src[41];
    out.cname.assign(reinterpret_cast<const char*>(src + 42U), cname_len);

    out.loss_rate = src[68];
    out.discard_rate = src[69];
    out.burst_density = src[70];
    out.gap_density = src[71];
    out.burst_duration_ms = ReadBe16(src + 72U);
    out.gap_duration_ms = ReadBe16(src + 74U);
    out.round_trip_delay_ms = ReadBe16(src + 76U);
    out.end_system_delay_ms = ReadBe16(src + 78U);
    out.signal_level_dbm = static_cast<int8_t>(src[80]);
    out.noise_level_dbm = static_cast<int8_t>(src[81]);
    out.rerl = src[82];
    out.gmin = src[83];
    out.r_factor = src[84];
    out.ext_r_factor = src[85];
    out.mos_lq = src[86];
    out.mos_cq = src[87];
    out.rx_config = src[88];
    out.xr_reserved = src[89];
    out.jb_nominal_ms = ReadBe16(src + 90U);
    out.jb_maximum_ms = ReadBe16(src + 92U);
    out.jb_abs_max_ms = ReadBe16(src + 94U);

    return true;
}

enum class UplinkFeedbackKind : uint8_t {
    UNKNOWN = 0U,
    COMPACT_HEARTBEAT_14B = 1U,
    COMPACT_DIAGNOSTIC = 2U,
    RFC3611_COMPOUND_RTCP_XR = 3U,
};

inline UplinkFeedbackKind DetectUplinkFeedbackKind(const uint8_t* buf, size_t len) noexcept {
    if (buf == nullptr || len < 2U) {
        return UplinkFeedbackKind::UNKNOWN;
    }
    if (len >= kCompoundRtcpXrBytes && (buf[0] & 0xC0U) == 0x80U && buf[1] == 201U) {
        return UplinkFeedbackKind::RFC3611_COMPOUND_RTCP_XR;
    }
    if (len == kCompactHeartbeatBytes && (buf[0] & 0x8FU) == 0x83U && buf[1] != 201U) {
        return UplinkFeedbackKind::COMPACT_HEARTBEAT_14B;
    }
    if (len >= kCompactDiagBaseBytes && (buf[0] & 0x8FU) == 0x03U) {
        const size_t expected =
            kCompactDiagBaseBytes + static_cast<size_t>(buf[3]) * kCompactDiagItemBytes;
        if (len == expected) {
            return UplinkFeedbackKind::COMPACT_DIAGNOSTIC;
        }
    }
    return UplinkFeedbackKind::UNKNOWN;
}

// ============================================================================
// 5. NorthboundCapControlHeader (8 B, UDP :9102)
// ============================================================================
struct NorthboundCapControlHeader {
    uint16_t magic = kNorthboundCapMagic;
    uint16_t flow_id = 0U;
    uint16_t capped_repair_layers = 0U;
    uint16_t tx_headroom = 0U;

    bool is_source_gated() const noexcept {
        return capped_repair_layers == kNorthboundGateSource;
    }
};

inline size_t PackNorthboundCapControl(uint8_t* dst,
                                       const NorthboundCapControlHeader& hdr) noexcept {
    if (dst == nullptr) {
        return 0U;
    }
    WriteBe16(dst + 0U, hdr.magic);
    WriteBe16(dst + 2U, hdr.flow_id);
    WriteBe16(dst + 4U, hdr.capped_repair_layers);
    WriteBe16(dst + 6U, hdr.tx_headroom);
    return kNorthboundCapControlBytes;
}

inline bool ParseNorthboundCapControl(const uint8_t* src,
                                      size_t len,
                                      NorthboundCapControlHeader& out) noexcept {
    out = NorthboundCapControlHeader{};
    if (src == nullptr || len < kNorthboundCapControlBytes) {
        return false;
    }
    out.magic = ReadBe16(src + 0U);
    out.flow_id = ReadBe16(src + 2U);
    out.capped_repair_layers = ReadBe16(src + 4U);
    out.tx_headroom = ReadBe16(src + 6U);
    return out.magic == kNorthboundCapMagic;
}

// ============================================================================
// 6. RFC 1071 IPv4/UDP Checksum Builder + 2 B Loopback Shim + Virtual Layer IP
// ============================================================================
struct RawIpv4UdpParams {
    uint32_t src_ip_host = 0x7F000001U;
    uint32_t dst_ip_host = 0x7F000001U;
    uint16_t src_port = 0U;
    uint16_t dst_port = 0U;
    uint8_t dscp = kDscpCs4AcVi;
    uint8_t ttl = 1U;
    uint16_t ip_id = 0U;
    bool dont_fragment = false;
    bool compute_udp_checksum = true;
};

inline uint32_t Rfc1071SumBytes(uint32_t acc, const uint8_t* data, size_t len) noexcept {
    size_t i = 0U;
    while (i + 1U < len) {
        const uint16_t word = static_cast<uint16_t>(
            (static_cast<uint16_t>(data[i]) << 8U) | static_cast<uint16_t>(data[i + 1U]));
        acc += static_cast<uint32_t>(word);
        i += 2U;
    }
    if (i < len) {
        acc += static_cast<uint32_t>(static_cast<uint16_t>(data[i]) << 8U);
    }
    return acc;
}

inline uint16_t Rfc1071Fold(uint32_t acc) noexcept {
    while ((acc >> 16U) != 0U) {
        acc = (acc & 0xFFFFU) + (acc >> 16U);
    }
    return static_cast<uint16_t>(~acc & 0xFFFFU);
}

inline uint16_t ComputeIpv4HeaderChecksum(const uint8_t* ip_hdr20) noexcept {
    if (ip_hdr20 == nullptr) {
        return 0U;
    }
    uint32_t acc = 0U;
    for (size_t i = 0U; i < kRawIpv4HeaderBytes; i += 2U) {
        if (i == 10U) {
            continue;
        }
        acc += static_cast<uint32_t>(ReadBe16(ip_hdr20 + i));
    }
    return Rfc1071Fold(acc);
}

inline uint16_t ComputeUdpIpv4Checksum(const uint8_t* ip_hdr20,
                                       const uint8_t* udp_hdr8,
                                       const uint8_t* payload,
                                       size_t payload_len) noexcept {
    if (ip_hdr20 == nullptr || udp_hdr8 == nullptr) {
        return 0U;
    }
    const uint16_t udp_len = static_cast<uint16_t>(kRawUdpHeaderBytes + payload_len);
    uint32_t acc = 0U;
    // IPv4 pseudo-header (src IP, dst IP, 0x00, proto=17, udp_len)
    acc += static_cast<uint32_t>(ReadBe16(ip_hdr20 + 12U));
    acc += static_cast<uint32_t>(ReadBe16(ip_hdr20 + 14U));
    acc += static_cast<uint32_t>(ReadBe16(ip_hdr20 + 16U));
    acc += static_cast<uint32_t>(ReadBe16(ip_hdr20 + 18U));
    acc += 17U;
    acc += static_cast<uint32_t>(udp_len);

    // UDP header (skip checksum at offset 6..7)
    acc += static_cast<uint32_t>(ReadBe16(udp_hdr8 + 0U));
    acc += static_cast<uint32_t>(ReadBe16(udp_hdr8 + 2U));
    acc += static_cast<uint32_t>(ReadBe16(udp_hdr8 + 4U));

    if (payload != nullptr && payload_len > 0U) {
        acc = Rfc1071SumBytes(acc, payload, payload_len);
    }
    const uint16_t csum = Rfc1071Fold(acc);
    return (csum == 0U) ? 0xFFFFU : csum;
}

inline size_t BuildRawIpv4UdpPacket(const RawIpv4UdpParams& params,
                                    const uint8_t* payload,
                                    size_t payload_len,
                                    std::vector<uint8_t>& out_pkt) {
    if (payload == nullptr && payload_len > 0U) {
        out_pkt.clear();
        return 0U;
    }
    const size_t total_len = kRawIpv4HeaderBytes + kRawUdpHeaderBytes + payload_len;
    if (total_len > 65535U) {
        out_pkt.clear();
        return 0U;
    }

    out_pkt.resize(total_len);
    uint8_t* ip = out_pkt.data();
    uint8_t* udp = ip + kRawIpv4HeaderBytes;
    uint8_t* body = udp + kRawUdpHeaderBytes;

    // 20 B IPv4 header
    ip[0] = 0x45U;
    ip[1] = static_cast<uint8_t>((params.dscp & 0x3FU) << 2U);
    WriteBe16(ip + 2U, static_cast<uint16_t>(total_len));
    WriteBe16(ip + 4U, params.ip_id);
    WriteBe16(ip + 6U, params.dont_fragment ? 0x4000U : 0x0000U);
    ip[8] = params.ttl;
    ip[9] = 17U;  // IPPROTO_UDP
    WriteBe16(ip + 10U, 0U);
    WriteBe32(ip + 12U, params.src_ip_host);
    WriteBe32(ip + 16U, params.dst_ip_host);
    WriteBe16(ip + 10U, ComputeIpv4HeaderChecksum(ip));

    // 8 B UDP header + payload
    const uint16_t udp_len = static_cast<uint16_t>(kRawUdpHeaderBytes + payload_len);
    WriteBe16(udp + 0U, params.src_port);
    WriteBe16(udp + 2U, params.dst_port);
    WriteBe16(udp + 4U, udp_len);
    WriteBe16(udp + 6U, 0U);
    if (payload_len > 0U) {
        std::memcpy(body, payload, payload_len);
    }
    if (params.compute_udp_checksum) {
        WriteBe16(udp + 6U, ComputeUdpIpv4Checksum(ip, udp, body, payload_len));
    }
    return total_len;
}

inline bool VerifyRawIpv4UdpPacketChecksums(const uint8_t* pkt, size_t pkt_len) noexcept {
    if (pkt == nullptr || pkt_len < kRawIpv4HeaderBytes + kRawUdpHeaderBytes) {
        return false;
    }
    if (pkt[0] != 0x45U || pkt[9] != 17U) {
        return false;
    }
    const uint16_t ip_tot = ReadBe16(pkt + 2U);
    const uint16_t udp_len = ReadBe16(pkt + kRawIpv4HeaderBytes + 4U);
    if (ip_tot != pkt_len ||
        udp_len != static_cast<uint16_t>(pkt_len - kRawIpv4HeaderBytes) ||
        udp_len < kRawUdpHeaderBytes) {
        return false;
    }
    if (ReadBe16(pkt + 10U) != ComputeIpv4HeaderChecksum(pkt)) {
        return false;
    }
    const uint16_t pkt_udp_csum = ReadBe16(pkt + kRawIpv4HeaderBytes + 6U);
    if (pkt_udp_csum != 0U) {
        const uint8_t* body = pkt + kRawIpv4HeaderBytes + kRawUdpHeaderBytes;
        const size_t payload_len = static_cast<size_t>(udp_len) - kRawUdpHeaderBytes;
        const uint16_t expected =
            ComputeUdpIpv4Checksum(pkt, pkt + kRawIpv4HeaderBytes, body, payload_len);
        if (pkt_udp_csum != expected) {
            return false;
        }
    }
    return true;
}

struct LoopbackShimHeader {
    bool is_repair = false;
    uint8_t layer_idx_0based = 0U;
};

inline size_t PackLoopbackShim(uint8_t* dst,
                               bool is_repair,
                               uint8_t layer_idx_0based) noexcept {
    if (dst == nullptr) {
        return 0U;
    }
    dst[0] = is_repair ? 1U : 0U;
    dst[1] = layer_idx_0based;
    return kLoopbackShimBytes;
}

inline bool ParseLoopbackShim(const uint8_t* src,
                              size_t len,
                              LoopbackShimHeader& out) noexcept {
    out = LoopbackShimHeader{};
    if (src == nullptr || len < kLoopbackShimBytes || src[0] > 1U) {
        return false;
    }
    out.is_repair = (src[0] == 1U);
    out.layer_idx_0based = src[1];
    return true;
}

// Virtual source layer IPv4 address for SDN CIDR pruning: 10.254.<flow_id>.<layer_id - 1>
inline constexpr uint32_t MakeVirtualLayerIpv4Host(uint16_t flow_id,
                                                   uint8_t layer_id_1based) noexcept {
    const uint8_t layer_0based =
        (layer_id_1based > 0U) ? static_cast<uint8_t>(layer_id_1based - 1U) : 0U;
    return (10U << 24U) | (254U << 16U) | (static_cast<uint32_t>(flow_id & 0xFFU) << 8U) |
           static_cast<uint32_t>(layer_0based);
}

inline bool ParseVirtualLayerIpv4Host(uint32_t ip_host,
                                       uint8_t& out_flow_id,
                                       uint8_t& out_layer_id_1based) noexcept {
    if ((ip_host >> 16U) != ((10U << 8U) | 254U)) {
        return false;
    }
    out_flow_id = static_cast<uint8_t>((ip_host >> 8U) & 0xFFU);
    out_layer_id_1based = static_cast<uint8_t>((ip_host & 0xFFU) + 1U);
    return true;
}

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_AL_FEC_WIRE_HPP
