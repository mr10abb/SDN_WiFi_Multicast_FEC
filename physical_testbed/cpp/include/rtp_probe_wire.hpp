#ifndef SDN_TESTBED_RTP_PROBE_WIRE_HPP
#define SDN_TESTBED_RTP_PROBE_WIRE_HPP

#include <array>
#include <cstddef>
#include <cstdint>

namespace sdn_testbed {

inline constexpr size_t kRtpBaseHeaderBytes = 12;
inline constexpr size_t kRtpExtBytes = 24;
inline constexpr size_t kRtpExtHeaderBytes = 36;
inline constexpr size_t kMaxUdpIpv4PayloadBytes = 65507;

inline constexpr uint16_t kSdExtProfileId = 0x5344U;
inline constexpr uint16_t kSdExtLengthWords = 5U;

inline constexpr uint8_t EXT_FLAG_KEYFRAME = 0x01U;
inline constexpr uint8_t EXT_FLAG_CLOCK_REALTIME = 0x02U;
inline constexpr uint8_t EXT_FLAG_CRC32_ENABLED = 0x04U;

inline constexpr uint8_t PT_MP2T = 33U;
inline constexpr uint8_t PT_CBR_PROBE = 96U;
inline constexpr uint8_t PT_VBR_VIDEO_PROBE = 97U;
inline constexpr uint8_t PT_DIGITAL_TWIN_PROBE = 98U;
inline constexpr uint8_t PT_CSV_TRACE_PROBE = 99U;

inline constexpr uint64_t kDefaultPrngSeed = 0x123456789ABCDEF0ULL;

// Alignment-safe big-endian serialization helpers (no packed struct casts).
inline void WriteBe16(uint8_t* dst, uint16_t val) noexcept {
    dst[0] = static_cast<uint8_t>((val >> 8) & 0xFFU);
    dst[1] = static_cast<uint8_t>(val & 0xFFU);
}

inline void WriteBe24(uint8_t* dst, uint32_t val) noexcept {
    dst[0] = static_cast<uint8_t>((val >> 16) & 0xFFU);
    dst[1] = static_cast<uint8_t>((val >> 8) & 0xFFU);
    dst[2] = static_cast<uint8_t>(val & 0xFFU);
}

inline void WriteBe32(uint8_t* dst, uint32_t val) noexcept {
    dst[0] = static_cast<uint8_t>((val >> 24) & 0xFFU);
    dst[1] = static_cast<uint8_t>((val >> 16) & 0xFFU);
    dst[2] = static_cast<uint8_t>((val >> 8) & 0xFFU);
    dst[3] = static_cast<uint8_t>(val & 0xFFU);
}

inline void WriteBe64(uint8_t* dst, uint64_t val) noexcept {
    dst[0] = static_cast<uint8_t>((val >> 56) & 0xFFU);
    dst[1] = static_cast<uint8_t>((val >> 48) & 0xFFU);
    dst[2] = static_cast<uint8_t>((val >> 40) & 0xFFU);
    dst[3] = static_cast<uint8_t>((val >> 32) & 0xFFU);
    dst[4] = static_cast<uint8_t>((val >> 24) & 0xFFU);
    dst[5] = static_cast<uint8_t>((val >> 16) & 0xFFU);
    dst[6] = static_cast<uint8_t>((val >> 8) & 0xFFU);
    dst[7] = static_cast<uint8_t>(val & 0xFFU);
}

inline uint16_t ReadBe16(const uint8_t* src) noexcept {
    return static_cast<uint16_t>((static_cast<uint16_t>(src[0]) << 8) |
                                 static_cast<uint16_t>(src[1]));
}

inline uint32_t ReadBe24(const uint8_t* src) noexcept {
    return (static_cast<uint32_t>(src[0]) << 16) |
           (static_cast<uint32_t>(src[1]) << 8) |
           static_cast<uint32_t>(src[2]);
}

inline uint32_t ReadBe32(const uint8_t* src) noexcept {
    return (static_cast<uint32_t>(src[0]) << 24) |
           (static_cast<uint32_t>(src[1]) << 16) |
           (static_cast<uint32_t>(src[2]) << 8) |
           static_cast<uint32_t>(src[3]);
}

inline uint64_t ReadBe64(const uint8_t* src) noexcept {
    return (static_cast<uint64_t>(src[0]) << 56) |
           (static_cast<uint64_t>(src[1]) << 48) |
           (static_cast<uint64_t>(src[2]) << 40) |
           (static_cast<uint64_t>(src[3]) << 32) |
           (static_cast<uint64_t>(src[4]) << 24) |
           (static_cast<uint64_t>(src[5]) << 16) |
           (static_cast<uint64_t>(src[6]) << 8) |
           static_cast<uint64_t>(src[7]);
}

namespace detail {

constexpr std::array<uint32_t, 256> MakeCrc32Table() noexcept {
    std::array<uint32_t, 256> table{};
    for (uint32_t i = 0; i < 256; ++i) {
        uint32_t c = i;
        for (int b = 0; b < 8; ++b) {
            c = (c & 1U) ? (0xEDB88320U ^ (c >> 1)) : (c >> 1);
        }
        table[i] = c;
    }
    return table;
}

inline constexpr std::array<uint32_t, 256> kCrc32Table = MakeCrc32Table();

}  // namespace detail

inline uint32_t Crc32Update(uint32_t crc_state, const uint8_t* data, size_t len) noexcept {
    uint32_t c = crc_state;
    for (size_t i = 0; i < len; ++i) {
        c = detail::kCrc32Table[(c ^ data[i]) & 0xFFU] ^ (c >> 8);
    }
    return c;
}

inline uint32_t ComputeCrc32(const uint8_t* data, size_t len) noexcept {
    if (data == nullptr && len > 0) {
        return 0U;
    }
    return Crc32Update(0xFFFFFFFFU, data, len) ^ 0xFFFFFFFFU;
}

inline uint64_t InitSplitMix64State(uint64_t prng_seed, uint32_t ssrc, uint32_t seq32) noexcept {
    return prng_seed ^ (static_cast<uint64_t>(ssrc) << 32) ^ static_cast<uint64_t>(seq32);
}

inline uint64_t NextSplitMix64(uint64_t& state) noexcept {
    state += 0x9E3779B97F4A7C15ULL;
    uint64_t z = state;
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
    return z ^ (z >> 31);
}

inline void FillSplitMix64Body(uint8_t* buf,
                               size_t total_len,
                               size_t hdr_len,
                               uint64_t prng_seed,
                               uint32_t ssrc,
                               uint32_t seq32) noexcept {
    if (buf == nullptr || total_len <= hdr_len) {
        return;
    }
    uint64_t state = InitSplitMix64State(prng_seed, ssrc, seq32);
    size_t offset = hdr_len;
    while (offset + 8 <= total_len) {
        WriteBe64(buf + offset, NextSplitMix64(state));
        offset += 8;
    }
    if (offset < total_len) {
        const uint64_t val = NextSplitMix64(state);
        const size_t rem = total_len - offset;
        for (size_t j = 0; j < rem; ++j) {
            buf[offset + j] = static_cast<uint8_t>((val >> (56U - 8U * j)) & 0xFFU);
        }
    }
}

inline bool VerifySplitMix64Body(const uint8_t* buf,
                                 size_t total_len,
                                 size_t hdr_len,
                                 uint64_t prng_seed,
                                 uint32_t ssrc,
                                 uint32_t seq32) noexcept {
    if (buf == nullptr || total_len < hdr_len) {
        return false;
    }
    uint64_t state = InitSplitMix64State(prng_seed, ssrc, seq32);
    size_t offset = hdr_len;
    while (offset + 8 <= total_len) {
        const uint64_t expected = NextSplitMix64(state);
        if (ReadBe64(buf + offset) != expected) {
            return false;
        }
        offset += 8;
    }
    if (offset < total_len) {
        const uint64_t val = NextSplitMix64(state);
        const size_t rem = total_len - offset;
        for (size_t j = 0; j < rem; ++j) {
            const uint8_t expected_byte = static_cast<uint8_t>((val >> (56U - 8U * j)) & 0xFFU);
            if (buf[offset + j] != expected_byte) {
                return false;
            }
        }
    }
    return true;
}

inline uint32_t ComputeRtpTimestamp90kHz(uint64_t frame_rel_time_ns) noexcept {
    __extension__ using uint128_t = unsigned __int128;
    return static_cast<uint32_t>(
        (static_cast<uint128_t>(frame_rel_time_ns) * 90000ULL) / 1000000000ULL);
}

struct RtpProbeMetadata {
    uint32_t seq32 = 0;
    uint32_t rtp_timestamp_90khz = 0;
    uint32_t ssrc = 0x53440001U;
    uint8_t payload_type = PT_CBR_PROBE;
    bool marker = false;
    bool has_ext = true;
    uint8_t ext_flags = EXT_FLAG_CRC32_ENABLED;
    uint8_t frag_idx = 0;
    uint8_t frag_count = 1;
    uint32_t frame_id = 0;
    uint64_t tx_timestamp_ns = 0;
    uint64_t prng_seed = kDefaultPrngSeed;
};

struct RtpHeaderView {
    uint8_t version = 0;
    bool padding = false;
    bool has_ext = false;
    uint8_t csrc_count = 0;
    bool marker = false;
    uint8_t payload_type = 0;
    uint16_t seq_lo16 = 0;
    uint32_t rtp_timestamp_90khz = 0;
    uint32_t ssrc = 0;
};

struct ParsedRtpProbePacket {
    RtpHeaderView rtp{};
    uint16_t ext_profile_id = 0;
    uint16_t ext_length_words = 0;
    bool is_sd_extension = false;
    uint32_t seq32 = 0;
    uint16_t seq_hi16 = 0;
    uint8_t ext_flags = 0;
    uint8_t frag_idx = 0;
    uint8_t frag_count = 1;
    uint32_t frame_id_24 = 0;
    uint64_t tx_timestamp_ns = 0;
    uint32_t adu_crc32 = 0;
    size_t hdr_len = kRtpBaseHeaderBytes;
    size_t payload_len = 0;
    size_t total_len = 0;
};

enum class ParseStatus : uint8_t {
    OK = 0,
    TOO_SHORT = 1,
    INVALID_RTP_VERSION = 2,
    BAD_EXTENSION_PROFILE = 3,
    BAD_CRC32 = 4,
};

inline size_t BuildRtpProbeDatagram(uint8_t* out_buf,
                                    size_t total_udp_bytes,
                                    const RtpProbeMetadata& meta) noexcept {
    const size_t hdr_len = meta.has_ext ? kRtpExtHeaderBytes : kRtpBaseHeaderBytes;
    if (out_buf == nullptr || total_udp_bytes < hdr_len ||
        total_udp_bytes > kMaxUdpIpv4PayloadBytes) {
        return 0;
    }

    // Fixed 12-byte RFC 3550 header (Bytes 0..11)
    out_buf[0] = static_cast<uint8_t>((2U << 6) | ((meta.has_ext ? 1U : 0U) << 4));
    out_buf[1] = static_cast<uint8_t>(((meta.marker ? 1U : 0U) << 7) |
                                      (meta.payload_type & 0x7FU));
    WriteBe16(out_buf + 2, static_cast<uint16_t>(meta.seq32 & 0xFFFFU));
    WriteBe32(out_buf + 4, meta.rtp_timestamp_90khz);
    WriteBe32(out_buf + 8, meta.ssrc);

    // Optional 24-byte RFC 3550 Section 5.3.1 SD Header Extension (Bytes 12..35)
    if (meta.has_ext) {
        WriteBe16(out_buf + 12, kSdExtProfileId);
        WriteBe16(out_buf + 14, kSdExtLengthWords);
        WriteBe16(out_buf + 16, static_cast<uint16_t>((meta.seq32 >> 16) & 0xFFFFU));
        out_buf[18] = static_cast<uint8_t>(meta.ext_flags & 0x07U);
        out_buf[19] = meta.frag_idx;
        WriteBe24(out_buf + 20, meta.frame_id & 0x00FFFFFFU);
        out_buf[23] = meta.frag_count;
        WriteBe64(out_buf + 24, meta.tx_timestamp_ns);
        // Zero CRC field during body generation & CRC calculation.
        WriteBe32(out_buf + 32, 0U);
    }

    FillSplitMix64Body(out_buf, total_udp_bytes, hdr_len,
                       meta.prng_seed, meta.ssrc, meta.seq32);

    if (meta.has_ext && ((meta.ext_flags & EXT_FLAG_CRC32_ENABLED) != 0U)) {
        const uint32_t crc = ComputeCrc32(out_buf, total_udp_bytes);
        WriteBe32(out_buf + 32, crc);
    }

    return total_udp_bytes;
}

inline ParseStatus ParseAndVerifyRtpProbeDatagram(const uint8_t* buf,
                                                   size_t len,
                                                   ParsedRtpProbePacket& out) noexcept {
    out = ParsedRtpProbePacket{};
    if (buf == nullptr || len < kRtpBaseHeaderBytes) {
        return ParseStatus::TOO_SHORT;
    }

    out.rtp.version = static_cast<uint8_t>((buf[0] >> 6) & 0x03U);
    if (out.rtp.version != 2U) {
        return ParseStatus::INVALID_RTP_VERSION;
    }

    out.rtp.padding = ((buf[0] >> 5) & 0x01U) != 0U;
    out.rtp.has_ext = ((buf[0] >> 4) & 0x01U) != 0U;
    out.rtp.csrc_count = static_cast<uint8_t>(buf[0] & 0x0FU);
    out.rtp.marker = ((buf[1] >> 7) & 0x01U) != 0U;
    out.rtp.payload_type = static_cast<uint8_t>(buf[1] & 0x7FU);
    out.rtp.seq_lo16 = ReadBe16(buf + 2);
    out.rtp.rtp_timestamp_90khz = ReadBe32(buf + 4);
    out.rtp.ssrc = ReadBe32(buf + 8);
    out.total_len = len;

    const size_t csrc_end = kRtpBaseHeaderBytes + 4U * static_cast<size_t>(out.rtp.csrc_count);
    if (len < csrc_end) {
        return ParseStatus::TOO_SHORT;
    }

    if (!out.rtp.has_ext) {
        out.hdr_len = csrc_end;
        out.payload_len = len - out.hdr_len;
        out.seq32 = static_cast<uint32_t>(out.rtp.seq_lo16);
        return ParseStatus::OK;
    }

    if (len < csrc_end + 4U) {
        return ParseStatus::TOO_SHORT;
    }

    out.ext_profile_id = ReadBe16(buf + csrc_end);
    out.ext_length_words = ReadBe16(buf + csrc_end + 2U);
    const size_t ext_total_hdr = csrc_end + 4U + 4U * static_cast<size_t>(out.ext_length_words);
    if (len < ext_total_hdr) {
        return ParseStatus::TOO_SHORT;
    }

    if (out.ext_profile_id == kSdExtProfileId) {
        if (out.rtp.csrc_count != 0U || out.ext_length_words < kSdExtLengthWords) {
            return ParseStatus::BAD_EXTENSION_PROFILE;
        }
        out.is_sd_extension = true;
        out.seq_hi16 = ReadBe16(buf + 16);
        out.seq32 = (static_cast<uint32_t>(out.seq_hi16) << 16) |
                    static_cast<uint32_t>(out.rtp.seq_lo16);
        out.ext_flags = buf[18];
        out.frag_idx = buf[19];
        out.frame_id_24 = ReadBe24(buf + 20);
        out.frag_count = buf[23];
        out.tx_timestamp_ns = ReadBe64(buf + 24);
        out.adu_crc32 = ReadBe32(buf + 32);
        out.hdr_len = ext_total_hdr;
        out.payload_len = len - out.hdr_len;

        if ((out.ext_flags & EXT_FLAG_CRC32_ENABLED) != 0U) {
            static constexpr std::array<uint8_t, 4> kZeroCrc{0U, 0U, 0U, 0U};
            uint32_t crc_state = 0xFFFFFFFFU;
            crc_state = Crc32Update(crc_state, buf, 32U);
            crc_state = Crc32Update(crc_state, kZeroCrc.data(), kZeroCrc.size());
            if (len > 36U) {
                crc_state = Crc32Update(crc_state, buf + 36U, len - 36U);
            }
            const uint32_t computed_crc = crc_state ^ 0xFFFFFFFFU;
            if (computed_crc != out.adu_crc32) {
                return ParseStatus::BAD_CRC32;
            }
        }
        return ParseStatus::OK;
    }

    // Generic RFC 3550 extension interoperability path
    out.is_sd_extension = false;
    out.seq32 = static_cast<uint32_t>(out.rtp.seq_lo16);
    out.hdr_len = ext_total_hdr;
    out.payload_len = len - out.hdr_len;
    return ParseStatus::OK;
}

// Lightweight RFC 3550 base+extension header parser (used e.g. for PT=33 RFC 2250 stripping).
inline bool TryParseRtpBaseHeader(const uint8_t* buf,
                                  size_t len,
                                  RtpHeaderView& out_hdr,
                                  size_t& out_hdr_len) noexcept {
    out_hdr = RtpHeaderView{};
    out_hdr_len = 0U;
    if (buf == nullptr || len < kRtpBaseHeaderBytes) {
        return false;
    }
    const uint8_t version = static_cast<uint8_t>((buf[0] >> 6) & 0x03U);
    if (version != 2U) {
        return false;
    }
    out_hdr.version = version;
    out_hdr.padding = ((buf[0] >> 5) & 0x01U) != 0U;
    out_hdr.has_ext = ((buf[0] >> 4) & 0x01U) != 0U;
    out_hdr.csrc_count = static_cast<uint8_t>(buf[0] & 0x0FU);
    out_hdr.marker = ((buf[1] >> 7) & 0x01U) != 0U;
    out_hdr.payload_type = static_cast<uint8_t>(buf[1] & 0x7FU);
    out_hdr.seq_lo16 = ReadBe16(buf + 2);
    out_hdr.rtp_timestamp_90khz = ReadBe32(buf + 4);
    out_hdr.ssrc = ReadBe32(buf + 8);

    size_t hdr_len = kRtpBaseHeaderBytes + 4U * static_cast<size_t>(out_hdr.csrc_count);
    if (len < hdr_len) {
        return false;
    }
    if (out_hdr.has_ext) {
        if (len < hdr_len + 4U) {
            return false;
        }
        const uint16_t ext_words = ReadBe16(buf + hdr_len + 2U);
        hdr_len += 4U + 4U * static_cast<size_t>(ext_words);
        if (len < hdr_len) {
            return false;
        }
    }
    out_hdr_len = hdr_len;
    return true;
}

}  // namespace sdn_testbed

#endif  // SDN_TESTBED_RTP_PROBE_WIRE_HPP
