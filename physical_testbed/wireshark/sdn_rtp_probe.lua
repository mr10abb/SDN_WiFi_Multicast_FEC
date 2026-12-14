-- Wireshark 4.2.2 Lua dissector for SDN Wi-Fi Multicast AL-FEC RTP Probe packets
-- Matches C++ wire layout in cpp/include/rtp_probe_wire.hpp bit-for-bit.

local bitlib = bit or bit32

local function u32(v)
    if v < 0 then
        return v + 4294967296
    end
    return v % 4294967296
end

local function band32(a, b)
    if bitlib then
        return u32(bitlib.band(a, b))
    end
    local res, mult = 0, 1
    local x, y = u32(a), u32(b)
    for _ = 1, 32 do
        if (x % 2 == 1) and (y % 2 == 1) then
            res = res + mult
        end
        x = math.floor(x / 2)
        y = math.floor(y / 2)
        mult = mult * 2
    end
    return res
end

local function bxor32(a, b)
    if bitlib then
        return u32(bitlib.bxor(a, b))
    end
    local res, mult = 0, 1
    local x, y = u32(a), u32(b)
    for _ = 1, 32 do
        if (x % 2) ~= (y % 2) then
            res = res + mult
        end
        x = math.floor(x / 2)
        y = math.floor(y / 2)
        mult = mult * 2
    end
    return res
end

local function rshift32(a, n)
    if bitlib then
        return u32(bitlib.rshift(a, n))
    end
    return math.floor(u32(a) / (2 ^ n))
end

-- Precompute IEEE 802.3 CRC-32 lookup table (polynomial 0xEDB88320)
local CRC32_TABLE = {}
for i = 0, 255 do
    local c = i
    for _ = 1, 8 do
        if band32(c, 1) ~= 0 then
            c = bxor32(0xEDB88320, rshift32(c, 1))
        else
            c = rshift32(c, 1)
        end
    end
    CRC32_TABLE[i] = c
end

local function compute_sdn_probe_crc32(tvb, max_len)
    local len = max_len or tvb:len()
    local ba = tvb:bytes()
    local c = 0xFFFFFFFF
    for i = 0, len - 1 do
        local byte_val
        if i >= 32 and i <= 35 then
            byte_val = 0
        else
            byte_val = ba:get_index(i)
        end
        local idx = band32(bxor32(c, byte_val), 0xFF)
        c = bxor32(CRC32_TABLE[idx], rshift32(c, 8))
    end
    return bxor32(c, 0xFFFFFFFF)
end

local PROFILE_NAMES = {
    [33] = "MPEG-TS",
    [96] = "CBR",
    [97] = "VBR_VIDEO",
    [98] = "DIGITAL_TWIN",
    [99] = "CSV_TRACE",
}

-- 1) RTP Header Extension dissector for profile ID 0x5344 ("SD")
local p_ext = Proto("sdn_rtp_ext", "SDN Testbed RTP Measurement Extension (0x5344)")

local f_ext_seq_hi16   = ProtoField.uint16("sdn_rtp_ext.seq_hi16", "Seq32 High 16", base.HEX)
local f_ext_flags      = ProtoField.uint8("sdn_rtp_ext.flags", "Extension Flags", base.HEX)
local f_ext_keyframe   = ProtoField.bool("sdn_rtp_ext.is_keyframe", "Keyframe", 8, nil, 0x01)
local f_ext_clock_rt   = ProtoField.bool("sdn_rtp_ext.clock_realtime", "Clock Realtime", 8, nil, 0x02)
local f_ext_crc_en     = ProtoField.bool("sdn_rtp_ext.crc32_enabled", "CRC-32 Enabled", 8, nil, 0x04)
local f_ext_frag_idx   = ProtoField.uint8("sdn_rtp_ext.frag_idx", "Fragment Index (0-based)", base.DEC)
local f_ext_frame_id   = ProtoField.uint24("sdn_rtp_ext.frame_id", "Frame ID (24-bit)", base.DEC)
local f_ext_frag_count = ProtoField.uint8("sdn_rtp_ext.frag_count", "Fragment Count", base.DEC)
local f_ext_tx_ts_ns   = ProtoField.uint64("sdn_rtp_ext.tx_timestamp_ns", "TX Timestamp (ns)", base.DEC)
local f_ext_adu_crc32  = ProtoField.uint32("sdn_rtp_ext.adu_crc32", "ADU CRC-32", base.HEX)

p_ext.fields = {
    f_ext_seq_hi16,
    f_ext_flags,
    f_ext_keyframe,
    f_ext_clock_rt,
    f_ext_crc_en,
    f_ext_frag_idx,
    f_ext_frame_id,
    f_ext_frag_count,
    f_ext_tx_ts_ns,
    f_ext_adu_crc32,
}

function p_ext.dissector(tvb, pinfo, tree)
    local len = tvb:len()
    local off = nil
    if len >= 24 and tvb(0, 2):uint() == 0x5344 then
        off = 4
    elseif len >= 20 then
        off = 0
    else
        return 0
    end

    local subtree = tree:add(p_ext, tvb(), "SDN Testbed Measurement Extension (0x5344)")
    subtree:add(f_ext_seq_hi16, tvb(off + 0, 2))
    local flags_item = subtree:add(f_ext_flags, tvb(off + 2, 1))
    flags_item:add(f_ext_keyframe, tvb(off + 2, 1))
    flags_item:add(f_ext_clock_rt, tvb(off + 2, 1))
    flags_item:add(f_ext_crc_en, tvb(off + 2, 1))
    subtree:add(f_ext_frag_idx, tvb(off + 3, 1))
    subtree:add(f_ext_frame_id, tvb(off + 4, 3))
    subtree:add(f_ext_frag_count, tvb(off + 7, 1))
    subtree:add(f_ext_tx_ts_ns, tvb(off + 8, 8))
    subtree:add(f_ext_adu_crc32, tvb(off + 16, 4))
    return len
end

local rtp_ext_table = DissectorTable.get("rtp.hdr_ext")
if rtp_ext_table ~= nil then
    rtp_ext_table:add(0x5344, p_ext)
end

-- 2) Full UDP/RTP Probe Dissector
local p_sdn = Proto("sdn_rtp", "SDN Testbed RTP Probe Packet")

local f_flow_id       = ProtoField.uint16("sdn_rtp.flow_id", "Flow ID", base.DEC)
local f_profile       = ProtoField.string("sdn_rtp.profile", "Traffic Profile")
local f_seq32         = ProtoField.uint32("sdn_rtp.seq32", "32-bit Sequence Number", base.DEC)
local f_frame_id      = ProtoField.uint32("sdn_rtp.frame_id", "Frame ID", base.DEC)
local f_frag_idx      = ProtoField.uint8("sdn_rtp.frag_idx", "Fragment Index", base.DEC)
local f_frag_count    = ProtoField.uint8("sdn_rtp.frag_count", "Fragment Count", base.DEC)
local f_is_keyframe   = ProtoField.bool("sdn_rtp.is_keyframe", "Is Keyframe")
local f_clock_src     = ProtoField.string("sdn_rtp.clock_src", "Clock Source")
local f_tx_ts_ns      = ProtoField.uint64("sdn_rtp.tx_timestamp_ns", "TX Timestamp (ns)", base.DEC)
local f_adu_crc32     = ProtoField.uint32("sdn_rtp.adu_crc32", "ADU CRC-32", base.HEX)
local f_crc_status    = ProtoField.string("sdn_rtp.crc_status", "CRC-32 Status")
local f_payload_bytes = ProtoField.uint32("sdn_rtp.payload_bytes", "Payload Bytes", base.DEC)

p_sdn.fields = {
    f_flow_id,
    f_profile,
    f_seq32,
    f_frame_id,
    f_frag_idx,
    f_frag_count,
    f_is_keyframe,
    f_clock_src,
    f_tx_ts_ns,
    f_adu_crc32,
    f_crc_status,
    f_payload_bytes,
}

local ef_crc_bad = ProtoExpert.new(
    "sdn_rtp.crc_mismatch.expert",
    "SDN RTP Probe ADU CRC-32 mismatch",
    expert.group.CHECKSUM,
    expert.severity.ERROR
)
p_sdn.experts = { ef_crc_bad }

local function is_sdn_rtp_probe(tvb)
    local len = tvb:len()
    if len < 12 then
        return false
    end
    local b0 = tvb(0, 1):uint()
    local version = rshift32(b0, 6)
    if version ~= 2 then
        return false
    end
    local has_ext = band32(b0, 0x10) ~= 0
    local ssrc = tvb(8, 4):uint()
    if has_ext and len >= 36 and tvb(12, 2):uint() == 0x5344 then
        return true
    end
    if band32(ssrc, 0xFFFF0000) == 0x53440000 then
        return true
    end
    return false
end

function p_sdn.dissector(tvb, pinfo, tree)
    local fec_dis = Dissector.get("sdn_al_fec")
    if not is_sdn_rtp_probe(tvb) then
        if fec_dis ~= nil then
            return fec_dis:call(tvb, pinfo, tree)
        end
        return 0
    end

    local len = tvb:len()
    if fec_dis ~= nil and len >= 16 then
        local b0_chk = tvb(0, 1):uint()
        local has_ext_chk = band32(b0_chk, 0x10) ~= 0
        if has_ext_chk and len >= 40 and tvb(12, 2):uint() == 0x5344 then
            local ext_flags_chk = tvb(18, 1):uint()
            if band32(ext_flags_chk, 0x04) ~= 0 then
                local pkt_crc = tvb(32, 4):uint()
                if compute_sdn_probe_crc32(tvb, len) ~= pkt_crc
                   and compute_sdn_probe_crc32(tvb, len - 4) == pkt_crc then
                    return fec_dis:call(tvb, pinfo, tree)
                end
            end
        elseif band32(tvb(1, 1):uint(), 0x7F) == 33 and ((len - 16) % 188 == 0)
               and tostring(pinfo.dst):match("^239%.192%.%d+%.1$") then
            return fec_dis:call(tvb, pinfo, tree)
        end
    end

    -- Invoke Wireshark's built-in RTP dissector first so native RTP + rtp.hdr_ext populate
    local rtp_dis = Dissector.get("rtp")
    if rtp_dis ~= nil then
        rtp_dis:call(tvb, pinfo, tree)
    end

    pinfo.cols.protocol = "SDN-RTP"
    local b0 = tvb(0, 1):uint()
    local b1 = tvb(1, 1):uint()
    local has_ext = band32(b0, 0x10) ~= 0
    local csrc_count = band32(b0, 0x0F)
    local pt = band32(b1, 0x7F)
    local seq_lo16 = tvb(2, 2):uint()
    local ssrc = tvb(8, 4):uint()
    local flow_id = band32(ssrc, 0xFFFF)
    local profile = PROFILE_NAMES[pt] or string.format("PT=%d", pt)

    local subtree = tree:add(p_sdn, tvb(), "SDN Testbed RTP Probe")
    subtree:add(f_flow_id, tvb(8, 4), flow_id)
    subtree:add(f_profile, profile)

    if has_ext and len >= 36 and tvb(12, 2):uint() == 0x5344 then
        local ext_words = tvb(14, 2):uint()
        local seq_hi16 = tvb(16, 2):uint()
        local seq32 = seq_hi16 * 65536 + seq_lo16
        local ext_flags = tvb(18, 1):uint()
        local is_kf = band32(ext_flags, 0x01) ~= 0
        local is_rt = band32(ext_flags, 0x02) ~= 0
        local crc_en = band32(ext_flags, 0x04) ~= 0
        local frag_idx = tvb(19, 1):uint()
        local frame_id = tvb(20, 3):uint()
        local frag_count = tvb(23, 1):uint()
        local adu_crc32 = tvb(32, 4):uint()

        local hdr_len = 12 + 4 * csrc_count + 4 + 4 * ext_words
        local payload_bytes = math.max(0, len - hdr_len)
        local clock_src = is_rt and "REALTIME" or "MONOTONIC"

        local crc_status = "DISABLED"
        if crc_en then
            local expected_crc = compute_sdn_probe_crc32(tvb)
            if expected_crc == adu_crc32 then
                crc_status = "OK"
            else
                crc_status = string.format("BAD (exp 0x%08X)", expected_crc)
                subtree:add_proto_expert_info(
                    ef_crc_bad,
                    string.format("Expected CRC-32 0x%08X, got 0x%08X", expected_crc, adu_crc32)
                )
            end
        end

        subtree:add(f_seq32, tvb(16, 2), seq32)
        subtree:add(f_frame_id, tvb(20, 3), frame_id)
        subtree:add(f_frag_idx, tvb(19, 1), frag_idx)
        subtree:add(f_frag_count, tvb(23, 1), frag_count)
        subtree:add(f_is_keyframe, tvb(18, 1), is_kf)
        subtree:add(f_clock_src, tvb(18, 1), clock_src)
        subtree:add(f_tx_ts_ns, tvb(24, 8))
        subtree:add(f_adu_crc32, tvb(32, 4))
        subtree:add(f_crc_status, tvb(32, 4), crc_status)
        if payload_bytes > 0 and hdr_len < len then
            subtree:add(f_payload_bytes, tvb(hdr_len, payload_bytes), payload_bytes)
        else
            subtree:add(f_payload_bytes, payload_bytes)
        end

        pinfo.cols.info = string.format(
            "Flow=%d [%s] Seq32=%u Frame=%u (%u/%u%s) Len=%uB CRC=%s",
            flow_id,
            profile,
            seq32,
            frame_id,
            frag_idx + 1,
            frag_count,
            is_kf and ", KF" or "",
            len,
            crc_status
        )
    else
        local hdr_len = 12 + 4 * csrc_count
        local payload_bytes = math.max(0, len - hdr_len)
        subtree:add(f_seq32, tvb(2, 2), seq_lo16)
        subtree:add(f_payload_bytes, payload_bytes)
        pinfo.cols.info = string.format(
            "Flow=%d [%s] Seq16=%u (bare RTP) Len=%uB",
            flow_id,
            profile,
            seq_lo16,
            len
        )
    end

    return len
end

local udp_table = DissectorTable.get("udp.port")
if udp_table ~= nil then
    for port = 5001, 5008 do
        udp_table:add(port, p_sdn)
    end
end

local function heur_sdn_rtp(tvb, pinfo, tree)
    if not is_sdn_rtp_probe(tvb) then
        return false
    end
    p_sdn.dissector(tvb, pinfo, tree)
    return true
end

p_sdn:register_heuristic("udp", heur_sdn_rtp)
