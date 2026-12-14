-- Wireshark 4.2.2 Lua dissector for SDN AL-FEC (RFC 6363/6681/6865/6330),
-- Dual Uplink Telemetry (:9100 Compact ET-UDP + RFC 3550/3611 RTCP XR),
-- and Northbound Repair Cap Control (:9102).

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

local FEC_SCHEME_NAMES = {
    [0] = "RFC6865-RS256",
    [1] = "RFC6330-RaptorQ",
    [2] = "Cauchy-RS256",
    [3] = "Reserved",
}

-- ============================================================================
-- 1. SDN AL-FEC FECFRAME Dissector (Source+4B Trailer & 8B Repair Header)
-- ============================================================================
local p_fec = Proto("sdn_al_fec", "SDN AL-FEC FECFRAME Packet")

local f_fec_pkt_type       = ProtoField.string("sdn_al_fec.pkt_type", "Packet Type")
local f_fec_sbn            = ProtoField.uint16("sdn_al_fec.sbn", "Source Block Number (SBN)", base.DEC)
local f_fec_esi            = ProtoField.uint16("sdn_al_fec.esi", "Encoding Symbol ID (ESI)", base.DEC)
local f_fec_sbl_k          = ProtoField.uint16("sdn_al_fec.sbl_k", "Source Block Length (K)", base.DEC)
local f_fec_scheme         = ProtoField.string("sdn_al_fec.scheme", "FEC Scheme")
local f_fec_scheme_id      = ProtoField.uint8("sdn_al_fec.scheme_id", "FEC Scheme ID (Sid)", base.DEC)
local f_fec_sym_bytes      = ProtoField.uint16("sdn_al_fec.sym_bytes", "Symbol Size T (bytes)", base.DEC)
local f_fec_packed_symbols = ProtoField.uint16("sdn_al_fec.packed_symbols", "Packed Symbols (G)", base.DEC)
local f_fec_cidr_layer     = ProtoField.uint8("sdn_al_fec.cidr_layer", "SDN Virtual CIDR Layer", base.DEC)

p_fec.fields = {
    f_fec_pkt_type,
    f_fec_sbn,
    f_fec_esi,
    f_fec_sbl_k,
    f_fec_scheme,
    f_fec_scheme_id,
    f_fec_sym_bytes,
    f_fec_packed_symbols,
    f_fec_cidr_layer,
}

local function is_source_with_trailer(tvb, pinfo)
    local len = tvb:len()
    if len < 16 then
        return false
    end
    local b0 = tvb(0, 1):uint()
    if band32(b0, 0xC0) ~= 0x80 then
        return false
    end
    local has_ext = band32(b0, 0x10) ~= 0
    local ssrc = tvb(8, 4):uint()
    if has_ext and len >= 40 and tvb(12, 2):uint() == 0x5344 then
        return true
    end
    if band32(ssrc, 0xFFFF0000) == 0x53440000 then
        return true
    end
    local pt = band32(tvb(1, 1):uint(), 0x7F)
    local dst_ip = tostring(pinfo.dst)
    if dst_ip:match("^239%.192%.%d+%.1$") and (pt == 33 or (pt >= 96 and pt <= 99)) then
        return true
    end
    return false
end

local function is_repair_packet(tvb, pinfo, allow_generic_port)
    local len = tvb:len()
    if len <= 8 then
        return false
    end
    local esi = tvb(2, 2):uint()
    local sbl_k = tvb(4, 2):uint()
    local fssi = tvb(6, 2):uint()
    local sid = band32(rshift32(fssi, 14), 0x03)
    local sym_bytes = band32(fssi, 0x3FFF)
    if sbl_k == 0 or sbl_k > 56403 or sym_bytes == 0 then
        return false
    end
    if (len - 8) % sym_bytes ~= 0 then
        return false
    end
    local dst_ip = tostring(pinfo.dst)
    if dst_ip:match("^239%.192%.%d+%.2$") then
        return true
    end
    if allow_generic_port and esi >= sbl_k and sid <= 2 then
        return true
    end
    return false
end

local function dissect_fec_source_trailer(tvb, pinfo, tree)
    local len = tvb:len()
    local inner_len = len - 4
    local sbn = tvb(inner_len, 2):uint()
    local esi = tvb(inner_len + 2, 2):uint()

    local sdn_rtp_dis = Dissector.get("sdn_rtp")
    if sdn_rtp_dis ~= nil then
        sdn_rtp_dis:call(tvb(0, inner_len):tvb(), pinfo, tree)
    end

    local subtree = tree:add(
        p_fec,
        tvb(inner_len, 4),
        string.format("SDN FECFRAME Source Trailer (SBN=%u, ESI=%u)", sbn, esi)
    )
    subtree:add(f_fec_pkt_type, "Source+Trailer(4B)")
    subtree:add(f_fec_sbn, tvb(inner_len, 2))
    subtree:add(f_fec_esi, tvb(inner_len + 2, 2))

    pinfo.cols.protocol = "SDN-FEC-SRC"
    local old_info = tostring(pinfo.cols.info)
    pinfo.cols.info = string.format("%s [SBN=%u ESI=%u]", old_info, sbn, esi)
    return len
end

local function dissect_fec_repair(tvb, pinfo, tree)
    local len = tvb:len()
    local sbn = tvb(0, 2):uint()
    local esi = tvb(2, 2):uint()
    local sbl_k = tvb(4, 2):uint()
    local fssi = tvb(6, 2):uint()
    local sid = band32(rshift32(fssi, 14), 0x03)
    local sym_bytes = band32(fssi, 0x3FFF)
    local packed_g = math.floor((len - 8) / sym_bytes)
    local scheme_name = FEC_SCHEME_NAMES[sid] or "Unknown"

    local subtree = tree:add(
        p_fec,
        tvb(),
        string.format("SDN FECFRAME Repair (%s, SBN=%u, ESI=%u)", scheme_name, sbn, esi)
    )
    subtree:add(f_fec_pkt_type, "Repair(8B+Payload)")
    subtree:add(f_fec_sbn, tvb(0, 2))
    subtree:add(f_fec_esi, tvb(2, 2))
    subtree:add(f_fec_sbl_k, tvb(4, 2))
    subtree:add(f_fec_scheme_id, tvb(6, 1), sid)
    subtree:add(f_fec_scheme, tvb(6, 2), scheme_name)
    subtree:add(f_fec_sym_bytes, tvb(6, 2), sym_bytes)
    subtree:add(f_fec_packed_symbols, tvb(8, len - 8), packed_g)

    local src_ip = tostring(pinfo.src)
    local _, layer_oct = src_ip:match("^10%.254%.(%d+)%.(%d+)$")
    local layer_tag = ""
    if layer_oct ~= nil then
        local cidr_layer = tonumber(layer_oct) + 1
        subtree:add(f_fec_cidr_layer, cidr_layer)
        layer_tag = string.format(" L%u", cidr_layer)
    end

    pinfo.cols.protocol = "SDN-FEC-REP"
    pinfo.cols.info = string.format(
        "Repair [%s] SBN=%u ESI=%u..%u K=%u T=%uB G=%u%s",
        scheme_name,
        sbn,
        esi,
        esi + packed_g - 1,
        sbl_k,
        sym_bytes,
        packed_g,
        layer_tag
    )
    return len
end

function p_fec.dissector(tvb, pinfo, tree)
    local dst_ip = tostring(pinfo.dst)
    if dst_ip:match("^239%.192%.%d+%.2$") and is_repair_packet(tvb, pinfo, false) then
        return dissect_fec_repair(tvb, pinfo, tree)
    end
    if is_source_with_trailer(tvb, pinfo) then
        return dissect_fec_source_trailer(tvb, pinfo, tree)
    end
    if is_repair_packet(tvb, pinfo, true) then
        return dissect_fec_repair(tvb, pinfo, tree)
    end
    return 0
end

local function heur_sdn_al_fec(tvb, pinfo, tree)
    if not (pinfo.dst_port >= 5001 and pinfo.dst_port <= 5008) then
        return false
    end
    if tostring(pinfo.dst):match("^239%.192%.%d+%.2$") and is_repair_packet(tvb, pinfo, false) then
        dissect_fec_repair(tvb, pinfo, tree)
        return true
    end
    if is_repair_packet(tvb, pinfo, true) then
        dissect_fec_repair(tvb, pinfo, tree)
        return true
    end
    return false
end

p_fec:register_heuristic("udp", heur_sdn_al_fec)

-- ============================================================================
-- 2. Dual Uplink Feedback Dissector on UDP :9100 (RFC 3611 RTCP XR + Compact ET-UDP)
-- ============================================================================
local p_fb = Proto("sdn_et_fb", "SDN Dual Uplink Telemetry (:9100)")

local f_fb_msg_type     = ProtoField.string("sdn_et_fb.msg_type", "Message Type")
local f_fb_alert        = ProtoField.bool("sdn_et_fb.alert", "Emergency Alert")
local f_fb_frag_idx     = ProtoField.uint8("sdn_et_fb.frag_idx", "Fragment Index", base.DEC)
local f_fb_num_frags    = ProtoField.uint8("sdn_et_fb.num_frags", "Fragment Count", base.DEC)
local f_fb_num_flows    = ProtoField.uint8("sdn_et_fb.num_flows", "Flow Item Count", base.DEC)
local f_fb_ue_id        = ProtoField.uint16("sdn_et_fb.ue_id", "UE ID", base.DEC)
local f_fb_ap_id        = ProtoField.uint16("sdn_et_fb.ap_id", "AP ID", base.DEC)
local f_fb_report_seq   = ProtoField.uint16("sdn_et_fb.report_seq", "Report Sequence", base.DEC)
local f_fb_flow_bitmap  = ProtoField.uint32("sdn_et_fb.flow_bitmap", "Flow Bitmap", base.HEX)
local f_fb_snr_db       = ProtoField.float("sdn_et_fb.snr_db", "SNR (dB)")
local f_fb_rssi_dbm     = ProtoField.float("sdn_et_fb.rssi_dbm", "RSSI (dBm)")

local f_fb_item_flow_id       = ProtoField.uint16("sdn_et_fb.flow_id", "Flow ID", base.DEC)
local f_fb_item_loss_pm       = ProtoField.uint16("sdn_et_fb.pre_fec_loss_permille", "Pre-FEC Loss (permille)", base.DEC)
local f_fb_item_failed_blk    = ProtoField.uint8("sdn_et_fb.failed_blocks", "Failed Blocks", base.DEC)
local f_fb_item_obs_blk       = ProtoField.uint8("sdn_et_fb.observed_blocks", "Observed Blocks", base.DEC)
local f_fb_item_obs_sys       = ProtoField.uint16("sdn_et_fb.obs_sys_pkts", "Observed Sys Packets", base.DEC)
local f_fb_item_erased_sys    = ProtoField.uint16("sdn_et_fb.erased_sys_pkts", "Erased Sys Packets", base.DEC)
local f_fb_item_max_burst     = ProtoField.uint16("sdn_et_fb.max_burst_run", "Max Burst Run", base.DEC)
local f_fb_item_mean_burst    = ProtoField.float("sdn_et_fb.mean_burst_run", "Mean Burst Run")
local f_fb_item_surplus       = ProtoField.float("sdn_et_fb.min_symbol_surplus", "Min Symbol Surplus")
local f_fb_item_blk_var       = ProtoField.float("sdn_et_fb.block_erasure_var", "Block Erasure Variance")
local f_fb_item_codec_id      = ProtoField.uint8("sdn_et_fb.active_codec_id", "Active Codec ID", base.DEC)
local f_fb_item_max_layer     = ProtoField.uint8("sdn_et_fb.rx_max_layer_seen", "Max Repair Layer Seen", base.DEC)
local f_fb_item_rep_obs       = ProtoField.uint16("sdn_et_fb.rx_repair_pkts_obs", "Repair Packets Observed", base.DEC)
local f_fb_item_rec_blk       = ProtoField.uint16("sdn_et_fb.recovered_blocks", "Recovered Blocks", base.DEC)

p_fb.fields = {
    f_fb_msg_type,
    f_fb_alert,
    f_fb_frag_idx,
    f_fb_num_frags,
    f_fb_num_flows,
    f_fb_ue_id,
    f_fb_ap_id,
    f_fb_report_seq,
    f_fb_flow_bitmap,
    f_fb_snr_db,
    f_fb_rssi_dbm,
    f_fb_item_flow_id,
    f_fb_item_loss_pm,
    f_fb_item_failed_blk,
    f_fb_item_obs_blk,
    f_fb_item_obs_sys,
    f_fb_item_erased_sys,
    f_fb_item_max_burst,
    f_fb_item_mean_burst,
    f_fb_item_surplus,
    f_fb_item_blk_var,
    f_fb_item_codec_id,
    f_fb_item_max_layer,
    f_fb_item_rep_obs,
    f_fb_item_rec_blk,
}

function p_fb.dissector(tvb, pinfo, tree)
    local len = tvb:len()
    if len < 2 then
        return 0
    end
    local b0 = tvb(0, 1):uint()
    local b1 = tvb(1, 1):uint()

    -- RFC 3550 + RFC 3611 Compound RTCP XR (PT=201 RR + SDES + XR BT=7)
    if band32(b0, 0xC0) == 0x80 and b1 == 201 then
        local rtcp_dis = Dissector.get("rtcp")
        if rtcp_dis ~= nil then
            return rtcp_dis:call(tvb, pinfo, tree)
        end
        return 0
    end

    -- 14 B Compact Quiet Heartbeat
    if len == 14 and band32(b0, 0x8F) == 0x83 and b1 ~= 201 then
        local alert = band32(b0, 0x40) ~= 0
        local ue_id = tvb(2, 2):uint()
        local ap_id = tvb(4, 2):uint()
        local seq = tvb(6, 2):uint()
        local fbmp = tvb(8, 4):uint()
        local rssi_dbm = tvb(12, 2):int() / 100.0

        local subtree = tree:add(p_fb, tvb(), "SDN Compact Heartbeat (14B)")
        subtree:add(f_fb_msg_type, "Compact Heartbeat (14B)")
        subtree:add(f_fb_alert, tvb(0, 1), alert)
        subtree:add(f_fb_ue_id, tvb(2, 2))
        subtree:add(f_fb_ap_id, tvb(4, 2))
        subtree:add(f_fb_report_seq, tvb(6, 2))
        subtree:add(f_fb_flow_bitmap, tvb(8, 4))
        subtree:add(f_fb_rssi_dbm, tvb(12, 2), rssi_dbm)

        pinfo.cols.protocol = "SDN-FB-HB"
        pinfo.cols.info = string.format(
            "HB14B UE=%u AP=%u Seq=%u Flows=0x%08X RSSI=%.1fdBm%s",
            ue_id,
            ap_id,
            seq,
            fbmp,
            rssi_dbm,
            alert and " ALERT" or ""
        )
        return len
    end

    -- 16 + 24*F Compact ET-UDP Diagnostic Report
    if len >= 16 and band32(b0, 0x8F) == 0x03 then
        local num_flows = tvb(3, 1):uint()
        local expected_len = 16 + 24 * num_flows
        if len ~= expected_len then
            return 0
        end
        local alert = band32(b0, 0x40) ~= 0
        local ue_id = tvb(4, 2):uint()
        local ap_id = tvb(6, 2):uint()
        local seq = tvb(8, 2):uint()
        local snr_db = tvb(10, 2):int() / 100.0
        local rssi_dbm = tvb(12, 2):int() / 100.0
        local fbmp16 = tvb(14, 2):uint()

        local subtree = tree:add(
            p_fb,
            tvb(),
            string.format("SDN Compact ET-UDP Diagnostic (%uB, F=%u)", len, num_flows)
        )
        subtree:add(f_fb_msg_type, string.format("Compact Diagnostic (%uB)", len))
        subtree:add(f_fb_alert, tvb(0, 1), alert)
        subtree:add(f_fb_frag_idx, tvb(1, 1))
        subtree:add(f_fb_num_frags, tvb(2, 1))
        subtree:add(f_fb_num_flows, tvb(3, 1))
        subtree:add(f_fb_ue_id, tvb(4, 2))
        subtree:add(f_fb_ap_id, tvb(6, 2))
        subtree:add(f_fb_report_seq, tvb(8, 2))
        subtree:add(f_fb_snr_db, tvb(10, 2), snr_db)
        subtree:add(f_fb_rssi_dbm, tvb(12, 2), rssi_dbm)
        subtree:add(f_fb_flow_bitmap, tvb(14, 2), fbmp16)

        for i = 0, num_flows - 1 do
            local off = 16 + 24 * i
            local fid = tvb(off, 2):uint()
            local item_tree = subtree:add(
                p_fb,
                tvb(off, 24),
                string.format("Flow %u Diagnostics", fid)
            )
            item_tree:add(f_fb_item_flow_id, tvb(off + 0, 2))
            item_tree:add(f_fb_item_loss_pm, tvb(off + 2, 2))
            item_tree:add(f_fb_item_failed_blk, tvb(off + 4, 1))
            item_tree:add(f_fb_item_obs_blk, tvb(off + 5, 1))
            item_tree:add(f_fb_item_obs_sys, tvb(off + 6, 2))
            item_tree:add(f_fb_item_erased_sys, tvb(off + 8, 2))
            item_tree:add(f_fb_item_max_burst, tvb(off + 10, 2))
            item_tree:add(f_fb_item_mean_burst, tvb(off + 12, 2), tvb(off + 12, 2):uint() / 100.0)
            item_tree:add(f_fb_item_surplus, tvb(off + 14, 2), tvb(off + 14, 2):int() / 10.0)
            item_tree:add(f_fb_item_blk_var, tvb(off + 16, 2), tvb(off + 16, 2):uint() / 10000.0)
            item_tree:add(f_fb_item_codec_id, tvb(off + 18, 1))
            item_tree:add(f_fb_item_max_layer, tvb(off + 19, 1))
            item_tree:add(f_fb_item_rep_obs, tvb(off + 20, 2))
            item_tree:add(f_fb_item_rec_blk, tvb(off + 22, 2))
        end

        pinfo.cols.protocol = "SDN-FB-DIAG"
        pinfo.cols.info = string.format(
            "Diag%uB UE=%u AP=%u Seq=%u Flows=%u SNR=%.1fdB RSSI=%.1fdBm%s",
            len,
            ue_id,
            ap_id,
            seq,
            num_flows,
            snr_db,
            rssi_dbm,
            alert and " ALERT" or ""
        )
        return len
    end

    return 0
end

-- ============================================================================
-- 3. Northbound Repair Cap Control Dissector on UDP :9102 (0x4E42)
-- ============================================================================
local p_nb = Proto("sdn_nb_cap", "SDN Northbound Repair Cap Control (:9102)")

local f_nb_magic     = ProtoField.uint16("sdn_nb_cap.magic", "Magic", base.HEX)
local f_nb_flow_id   = ProtoField.uint16("sdn_nb_cap.flow_id", "Flow ID", base.DEC)
local f_nb_cap       = ProtoField.uint16("sdn_nb_cap.capped_repair_layers", "Capped Repair Layers", base.DEC)
local f_nb_headroom  = ProtoField.uint16("sdn_nb_cap.tx_headroom", "TX Headroom", base.DEC)

p_nb.fields = {
    f_nb_magic,
    f_nb_flow_id,
    f_nb_cap,
    f_nb_headroom,
}

function p_nb.dissector(tvb, pinfo, tree)
    local len = tvb:len()
    if len < 8 or tvb(0, 2):uint() ~= 0x4E42 then
        return 0
    end
    local flow_id = tvb(2, 2):uint()
    local cap = tvb(4, 2):uint()
    local headroom = tvb(6, 2):uint()
    local cap_str = (cap == 0xFFFF) and "GATE_SOURCE(0xFFFF)" or tostring(cap)

    local subtree = tree:add(p_nb, tvb(0, 8), "SDN Northbound Cap Control")
    subtree:add(f_nb_magic, tvb(0, 2))
    subtree:add(f_nb_flow_id, tvb(2, 2))
    subtree:add(f_nb_cap, tvb(4, 2))
    subtree:add(f_nb_headroom, tvb(6, 2))

    pinfo.cols.protocol = "SDN-NB-CAP"
    pinfo.cols.info = string.format(
        "Flow=%u CapLayers=%s Headroom=%u",
        flow_id,
        cap_str,
        headroom
    )
    return 8
end

local udp_table = DissectorTable.get("udp.port")
if udp_table ~= nil then
    udp_table:add(9100, p_fb)
    udp_table:add(9102, p_nb)
end
