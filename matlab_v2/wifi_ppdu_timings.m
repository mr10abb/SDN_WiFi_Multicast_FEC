function timings = wifi_ppdu_timings(cfg, n_subscribed_flows)
%WIFI_PPDU_TIMINGS Exact symbolic IEEE 802.11 PPDU, A-MPDU, and modular feedback durations.
%
%   timings = WIFI_PPDU_TIMINGS(cfg, n_subscribed_flows) evaluates the exact
%   symbol-quantised on-air frame durations and MAC interframe overheads for:
%     1. Control & management frames (Beacon, RTS, CTS, ACK, Block ACK),
%     2. Decoupled systematic source and AL-FEC repair multicast UDP frames,
%     3. Modular uplink UE feedback datagrams (including MTU fragmentation and
%        optional TCP ACK exchange), and
%     4. Aggregated unicast QoS A-MPDU data exchanges (B >= 1 subframes).
%
%   -------------------------------------------------------------------------
%   PLAIN-ENGLISH EXPLANATION (FOR NON-EXPERTS)
%   -------------------------------------------------------------------------
%   Over Wi-Fi, sending a packet takes more time than simply dividing payload
%   bits by the megabit-per-second radio speed:
%     - Every wireless frame starts with a fixed physical-layer radio preamble
%       (20 microseconds for legacy 802.11a; 36 microseconds for 802.11n HT).
%     - Payload + IP/UDP + MAC headers are padded out to an integer number of
%       4-microsecond OFDM radio symbols (via a ceiling operation).
%     - Unicast traffic bundles B packets (e.g., B = 11) into a single "A-MPDU"
%       super-frame so that the preamble and RTS/CTS/Block-ACK handshake are
%       paid only once across 11 packets.
%     - Multicast frames cannot use A-MPDU or Block-ACK in commodity 802.11n
%       APs, so every unneeded FEC repair packet directly consumes precious
%       preamble + interframe + OFDM symbol time on the shared radio channel.
%
%   Equations Implemented from `journal1_mathematical_model.tex`:
%     - Eq. (14)-(15): Modular feedback bit-length S_{fb,u}(t) & fragments N_{frag,fb}
%     - Eq. (22)     : Exact symbol-ceiling PPDU duration \tau_{ppdu}^{(\psi)}
%     - Eq. (23)     : QoS A-MPDU subframe alignment & total PSDU length L_{ampdu}
%     - Eq. (27)     : Multicast MAC interframe overhead \tau_{mac,mc} (Mode A vs Mode B)
%
%   Toolbox Dependencies: NONE.

    if nargin < 2 || isempty(n_subscribed_flows)
        n_subscribed_flows = cfg.sim.S_flows;
    end

    w = cfg.wifi;
    timings = struct();

    % =========================================================================
    % 1. CONTROL & BEACON FRAME DURATIONS (Legacy OFDM Format \psi = 'leg')
    % =========================================================================
    timings.tau_bcn = compute_ppdu_duration(w.L_bcn, w.R_bcn, 'leg', w);
    timings.tau_RTS = compute_ppdu_duration(w.L_RTS, w.R_ctrl, 'leg', w);
    timings.tau_CTS = compute_ppdu_duration(w.L_CTS, w.R_ctrl, 'leg', w);
    timings.tau_ACK = compute_ppdu_duration(w.L_ACK, w.R_ctrl, 'leg', w);
    timings.tau_BA  = compute_ppdu_duration(w.L_BA,  w.R_ctrl, 'leg', w);

    % =========================================================================
    % 2. MULTICAST SOURCE & REPAIR PPDU DURATIONS (Decoupled Payloads S_src, S_fec)
    % =========================================================================
    L_mpdu_src = compute_mpdu_bits(cfg.flow.S_src, w.L_oh_l3l4_udp, w.mac_type_mc, w);
    L_mpdu_fec = compute_mpdu_bits(cfg.flow.S_fec, w.L_oh_l3l4_udp, w.mac_type_mc, w);

    timings.L_mpdu_src = L_mpdu_src;
    timings.L_mpdu_fec = L_mpdu_fec;
    timings.tau_src    = compute_ppdu_duration(L_mpdu_src, w.R_phy_mc, w.psi_mc, w);
    timings.tau_fec    = compute_ppdu_duration(L_mpdu_fec, w.R_phy_mc, w.psi_mc, w);

    % Multicast MAC interframe overhead \tau_{mac,mc} (Eq. 27):
    %   Mode A / AC_VI: TXOP burst of N_burst frames separated by SIFS after AIFS_mc
    %   Mode B / AC_BE: Per-frame EDCA contention with AIFS_mc + (CW_min_mc / 2) * \sigma
    tau_ppdu_ref = max(timings.tau_src, timings.tau_fec);
    if isfield(w, 'wmm_mode') && strcmpi(w.wmm_mode, 'AC_BE')
        N_burst_eff = 1;
        timings.N_burst_eff = N_burst_eff;
        timings.tau_mac_mc  = w.tau_AIFS_mc + 0.5 * w.CW_min_mc * w.sigma;
    else
        if isfield(w, 'txop_mc') && w.txop_mc > 0.0
            N_burst_eff = max(1, floor(w.txop_mc / max(1e-9, tau_ppdu_ref + w.tau_SIFS)));
        else
            N_burst_eff = max(1, w.N_burst);
        end
        timings.N_burst_eff = N_burst_eff;
        switch lower(w.mc_mac_mode)
            case 'modea'
                timings.tau_mac_mc = w.tau_SIFS + (w.tau_AIFS_mc - w.tau_SIFS) / N_burst_eff;
            case 'modeb'
                timings.tau_mac_mc = w.tau_AIFS_mc + 0.5 * w.CW_min_mc * w.sigma;
            otherwise
                error('wifi_ppdu_timings:InvalidMode', 'mc_mac_mode must be "ModeA" or "ModeB".');
        end
    end

    % =========================================================================
    % 3. MODULAR UE FEEDBACK SCHEMA & FRAGMENTATION TIMINGS (Eq. 14-15)
    % =========================================================================
    [S_fb_bits, N_frag_fb, S_per_frag] = compute_feedback_payload(cfg.fb, n_subscribed_flows);
    timings.S_fb_bits  = S_fb_bits;
    timings.N_frag_fb  = N_frag_fb;
    timings.S_per_frag = S_per_frag;

    if cfg.fb.chi_tcp_fb == 1
        L_l3l4_fb = w.L_oh_l3l4_tcp;
    else
        L_l3l4_fb = w.L_oh_l3l4_udp;
    end
    L_mpdu_fb = compute_mpdu_bits(S_per_frag, L_l3l4_fb, cfg.fb.mac_type_fb, w);
    timings.tau_fb_ppdu = compute_ppdu_duration(L_mpdu_fb, cfg.fb.R_phy_fb, cfg.fb.psi_fb, w);

    % Optional downlink TCP ACK exchange when chi_tcp_fb == 1
    L_mpdu_tcp_ack = compute_mpdu_bits(cfg.fb.L_tcp_ack_app, w.L_oh_l3l4_tcp, cfg.fb.mac_type_fb, w);
    timings.tau_tcp_ack = compute_ppdu_duration(L_mpdu_tcp_ack, cfg.fb.R_phy_fb, cfg.fb.psi_fb, w);

    % Active feedback exchange duration per fragment (Section V-B):
    timings.tau_fb_ex = timings.tau_fb_ppdu + w.tau_SIFS + timings.tau_ACK ...
        + cfg.fb.chi_tcp_fb * (w.tau_DIFS + timings.tau_tcp_ack + w.tau_SIFS + timings.tau_ACK);

    % =========================================================================
    % 4. UNICAST QoS A-MPDU AGGREGATED DATA FRAME TIMINGS (Eq. 23 & Section V-C)
    % =========================================================================
    B = max(1, round(w.B_ampdu));
    chi_BA = double(w.chi_BA);
    if B == 1 && w.chi_BA == 0
        chi_BA = 0;
    end
    L_mpdu_uc = compute_mpdu_bits(w.S_uc, w.L_oh_l3l4_udp, 'qos', w);
    L_sub_uc  = w.L_delim + w.L_align * ceil(L_mpdu_uc / w.L_align);
    L_ampdu   = (B - 1) * L_sub_uc + chi_BA * w.L_delim + L_mpdu_uc;

    timings.L_mpdu_uc   = L_mpdu_uc;
    timings.L_sub_uc    = L_sub_uc;
    timings.L_ampdu     = L_ampdu;
    timings.tau_pre_uc  = select_preamble(w.psi_uc, w);
    timings.tau_data    = compute_ppdu_duration(L_ampdu, w.R_phy_uc, w.psi_uc, w);
    timings.tau_sub     = (timings.tau_data - timings.tau_pre_uc) / B;
    timings.tau_resp    = chi_BA * timings.tau_BA + (1 - chi_BA) * timings.tau_ACK;
    timings.tau_fail_hs = timings.tau_RTS + w.tau_SIFS + timings.tau_CTS;
    timings.tau_succ    = w.chi_RTS * (timings.tau_RTS + 2 * w.tau_SIFS + timings.tau_CTS) ...
                          + timings.tau_data + w.tau_SIFS + timings.tau_resp;
end

% =============================================================================
% SUBROUTINES (EXPORTED VIA FUNCTION HANDLES OR DIRECT INTERNAL CALLS)
% =============================================================================
function tau_pre = select_preamble(psi, w)
    switch lower(psi)
        case 'leg'
            tau_pre = w.tau_pre_leg;
        case 'ht'
            tau_pre = w.tau_pre_HT;
        otherwise
            error('wifi_ppdu_timings:InvalidPHY', 'Unsupported PHY format "%s".', psi);
    end
end

function L_mpdu = compute_mpdu_bits(S_app_bits, L_oh_l3l4, mac_type, w)
    switch lower(mac_type)
        case 'nonqos'
            L_mac = w.L_oh_mac_nonqos;
        case 'qos'
            L_mac = w.L_oh_mac_qos;
        otherwise
            error('wifi_ppdu_timings:InvalidMAC', 'mac_type must be "nonqos" or "qos".');
    end
    L_mpdu = S_app_bits + w.L_oh_app + L_oh_l3l4 + L_mac;
end

function tau = compute_ppdu_duration(L_psdu_bits, R_phy_bps, psi, w)
    %COMPUTE_PPDU_DURATION Exact Eq. (22) symbol-ceiling PPDU duration.
    tau_pre = select_preamble(psi, w);
    n_sym   = ceil((w.S_srv + L_psdu_bits + w.S_tail) / (R_phy_bps * w.tau_sym));
    tau     = tau_pre + w.tau_sym * n_sym + w.tau_ext;
end

function [S_fb_bits, N_frag, S_per_frag] = compute_feedback_payload(fb, n_flows)
    %COMPUTE_FEEDBACK_PAYLOAD Modular feedback schema Eq. (14)-(15).
    node_bits = sum_toggled_modules(fb.node_modules);
    flow_bits = sum_toggled_modules(fb.flow_modules);

    S_fb_bits = fb.S_fb_base + node_bits + fb.S_fb_ext ...
                + n_flows * (fb.S_fb_id + flow_bits);
    if S_fb_bits <= 0
        N_frag = 0;
        S_per_frag = 0;
    else
        N_frag     = ceil(S_fb_bits / fb.S_mtu_fb);
        S_per_frag = ceil(S_fb_bits / N_frag);
    end
end

function total_bits = sum_toggled_modules(mod_struct)
    total_bits = 0;
    fn = fieldnames(mod_struct);
    for idx = 1:numel(fn)
        pair = mod_struct.(fn{idx}); % [chi_flag, bit_width]
        if pair(1) ~= 0
            total_bits = total_bits + pair(2);
        end
    end
end

