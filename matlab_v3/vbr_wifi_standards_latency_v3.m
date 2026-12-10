function mod_v3 = vbr_wifi_standards_latency_v3()
%VBR_WIFI_STANDARDS_LATENCY_V3 v3 VBR blocking, 802.11a/n/ac/ax MIMO, & coalescing latency (C_cal = 0).
%
%   mod_v3 = VBR_WIFI_STANDARDS_LATENCY_V3() returns a struct of function handles:
%     mod_v3.evaluate_vbr_blocking(L_adu_vec_B, S_sym_B, l_loss, eps_blk, T_blk, cfg_v3)
%     mod_v3.get_wifi_standard_spec(std_name)
%     mod_v3.select_per_ue_unicast_mode(sinr_1ss_dB_vec, is_los_vec, std_spec, cfg_v3, airtime_uc_frac)
%     mod_v3.evaluate_coalescing_latency(T_blk_vec, D_max_s, lambda_pkt, L_app_B, l_loss, eps_blk, tau_wire_s, cfg_v3)
%     mod_v3.evaluate_tuned_static_pareto(r_static_grid, ap_epoch_l_mat, flow_cfg, cfg_v3, std_spec, sinr_cohort_mat)
%     mod_v3.build_4ap_enterprise_scenario(cfg_v3, std_spec)
%     mod_v3.gamma_req_from_eta(eta_bps_hz)
%     mod_v3.ppdu_duration_std_s(payload_bytes, R_phy_bps, n_ss, std_spec, cfg_v3, is_mc)
%     mod_v3.compute_std_mc_mac_overhead(tau_ppdu_ref, std_spec, cfg_v3)
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    mod_v3 = struct();
    mod_v3.evaluate_vbr_blocking        = @evaluate_vbr_blocking;
    mod_v3.get_wifi_standard_spec       = @get_wifi_standard_spec;
    mod_v3.select_per_ue_unicast_mode   = @select_per_ue_unicast_mode;
    mod_v3.evaluate_coalescing_latency  = @evaluate_coalescing_latency;
    mod_v3.evaluate_tuned_static_pareto = @evaluate_tuned_static_pareto;
    mod_v3.build_4ap_enterprise_scenario= @build_4ap_enterprise_scenario;
    mod_v3.gamma_req_from_eta           = @gamma_req_from_eta;
    mod_v3.ppdu_duration_std_s          = @ppdu_duration_std_s;
    mod_v3.compute_std_mc_mac_overhead  = @compute_std_mc_mac_overhead;
end

% =============================================================================
% 1. ITEM 2: VBR BLOCKING COMPARISON (VBR-1 PAD, VBR-2 VZP, VBR-3 CHUNK+PACK)
% =============================================================================
function res = evaluate_vbr_blocking(L_adu_vec_B, S_sym_B, l_loss, eps_blk, T_blk, cfg_v3)
    if nargin < 6 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    if nargin < 2 || isempty(S_sym_B)
        S_sym_B = max(64.0, round(cfg_v3.flow.S_sym / 8.0));
    end

    mc = multicodec_service_selector_v3();

    L_vec    = double(L_adu_vec_B(:));
    K_adu    = numel(L_vec);
    L_max_B  = max(L_vec);
    L_mean_B = mean(L_vec);
    pi_vbr   = L_max_B / max(1e-12, L_mean_B);
    S_sym_B  = max(16.0, double(S_sym_B));

    % Select ADU-level codec (RS_256 vs RQ) consistent with v3 policy
    cid_adu = select_codec_for_block(K_adu, L_max_B * 8.0, l_loss, mc, cfg_v3);
    r_adu   = mc.codec_min_repair(cid_adu, K_adu, l_loss, eps_blk, cfg_v3, 0.0);

    tau_max_ppdu = mc.ppdu_duration_mc_s(L_max_B, cfg_v3);
    tau_src_vec  = mc.ppdu_duration_mc_s(L_vec, cfg_v3);

    % VBR-1: Naive Max-Pad (all source + repair padded to L_max)
    rho_pad          = ((K_adu + r_adu) * tau_max_ppdu) / T_blk;
    repair_bytes_pad = r_adu * L_max_B;
    total_bytes_pad  = (K_adu + r_adu) * L_max_B;

    % VBR-2: RFC 6681 Virtual Zero-Pad (actual L_k for source, L_max for repair)
    rho_vzp          = (sum(tau_src_vec) + r_adu * tau_max_ppdu) / T_blk;
    repair_bytes_vzp = r_adu * L_max_B;
    total_bytes_vzp  = sum(L_vec) + repair_bytes_vzp;

    % VBR-3: Fixed-Symbol Chunking + Packing
    c_chunks = ceil(L_vec ./ S_sym_B);
    K_sym    = sum(c_chunks);

    cid_sym = select_codec_for_block(K_sym, S_sym_B * 8.0, l_loss, mc, cfg_v3);
    r_sym   = mc.codec_min_repair(cid_sym, K_sym, l_loss, eps_blk, cfg_v3, 0.0);

    m_pack = max(1, min(floor(cfg_v3.coal.L_mtu_B / S_sym_B), cfg_v3.coal.m_max_pack));
    n_full = floor(r_sym / m_pack);
    rem_r  = mod(r_sym, m_pack);

    tau_rep_chunk = 0.0;
    if n_full > 0
        tau_rep_chunk = tau_rep_chunk + n_full * mc.ppdu_duration_mc_s(m_pack * S_sym_B, cfg_v3);
    end
    if rem_r > 0
        tau_rep_chunk = tau_rep_chunk + mc.ppdu_duration_mc_s(rem_r * S_sym_B, cfg_v3);
    end

    rho_chunk          = (sum(tau_src_vec) + tau_rep_chunk) / T_blk;
    repair_bytes_chunk = r_sym * S_sym_B;
    total_bytes_chunk  = sum(L_vec) + repair_bytes_chunk;

    res = struct( ...
        'K_adu',              K_adu, ...
        'K_sym',              K_sym, ...
        'S_sym_B',            S_sym_B, ...
        'L_max_B',            L_max_B, ...
        'L_mean_B',           L_mean_B, ...
        'pi_vbr',             pi_vbr, ...
        'r_adu',              r_adu, ...
        'r_sym',              r_sym, ...
        'm_pack',             m_pack, ...
        'codec_adu',          cid_adu, ...
        'codec_sym',          cid_sym, ...
        'rho_pad',            rho_pad, ...
        'rho_vzp',            rho_vzp, ...
        'rho_chunk',          rho_chunk, ...
        'repair_bytes_pad',   repair_bytes_pad, ...
        'repair_bytes_vzp',   repair_bytes_vzp, ...
        'repair_bytes_chunk', repair_bytes_chunk, ...
        'total_bytes_pad',    total_bytes_pad, ...
        'total_bytes_vzp',    total_bytes_vzp, ...
        'total_bytes_chunk',  total_bytes_chunk);
end

function cid = select_codec_for_block(K_eff, L_sym_bits, l_loss, mc, cfg_v3)
    pol = 'AUTO';
    if isfield(cfg_v3, 'live') && isfield(cfg_v3.live, 'admin_codec_policy') && ~isempty(cfg_v3.live.admin_codec_policy)
        pol = upper(strtrim(char(cfg_v3.live.admin_codec_policy)));
    end
    switch pol
        case 'HARD_RS_256'
            cid = 0;
        case 'HARD_RQ'
            cid = 1;
        otherwise
            r_est = max(1, round(K_eff * l_loss / max(0.1, 1.0 - l_loss) + 5));
            cross = mc.compute_crossovers(l_loss, L_sym_bits, r_est, cfg_v3);
            cid = double(K_eff > cross.K_sw);
    end
end

% =============================================================================
% 2. ITEM 3: EXACT 20 MHz 5 GHz IEEE 802.11a/n/ac/ax SPECIFICATIONS
% =============================================================================
function spec = get_wifi_standard_spec(std_name)
    key = lower(strtrim(char(std_name)));
    spec = struct();
    spec.name = char(std_name);

    switch key
        case {'802.11a', '11a'}
            spec.name             = '802.11a';
            spec.label            = '802.11a 1x1';
            spec.nss_max          = 1;
            spec.B                = 1;
            spec.chi_BA           = 0;
            spec.tau_pre          = 20e-6;
            spec.tau_pre_ss       = 0.0;
            spec.tau_sym          = 4e-6;
            spec.n_sd             = 48;
            spec.base_rates       = [6, 9, 12, 18, 24, 36, 48, 54] .* 1e6;
            spec.R_phy_mc_default = 12e6;
            spec.psi              = 'leg';

        case {'802.11n_1x1', '11n_1x1'}
            spec.name             = '802.11n_1x1';
            spec.label            = '802.11n 1x1';
            spec.nss_max          = 1;
            spec.B                = 16;
            spec.chi_BA           = 1;
            spec.tau_pre          = 32e-6;
            spec.tau_pre_ss       = 4e-6;
            spec.tau_sym          = 4e-6;
            spec.n_sd             = 52;
            spec.base_rates       = [6.5, 13, 19.5, 26, 39, 52, 58.5, 65] .* 1e6;
            spec.R_phy_mc_default = 19.5e6;
            spec.psi              = 'HT';

        case {'802.11n_2x2', '11n_2x2'}
            spec.name             = '802.11n_2x2';
            spec.label            = '802.11n 2x2';
            spec.nss_max          = 2;
            spec.B                = 16;
            spec.chi_BA           = 1;
            spec.tau_pre          = 32e-6;
            spec.tau_pre_ss       = 4e-6;
            spec.tau_sym          = 4e-6;
            spec.n_sd             = 52;
            spec.base_rates       = [6.5, 13, 19.5, 26, 39, 52, 58.5, 65] .* 1e6;
            spec.R_phy_mc_default = 19.5e6;
            spec.psi              = 'HT';

        case {'802.11ac_2x2', '11ac_2x2'}
            spec.name             = '802.11ac_2x2';
            spec.label            = '802.11ac 2x2';
            spec.nss_max          = 2;
            spec.B                = 32;
            spec.chi_BA           = 1;
            spec.tau_pre          = 36e-6;
            spec.tau_pre_ss       = 4e-6;
            spec.tau_sym          = 4e-6;
            spec.n_sd             = 52;
            spec.base_rates       = [6.5, 13, 19.5, 26, 39, 52, 58.5, 65, 78] .* 1e6;
            spec.R_phy_mc_default = 19.5e6;
            spec.psi              = 'VHT';

        case {'802.11ax_2x2', '11ax_2x2'}
            spec.name             = '802.11ax_2x2';
            spec.label            = '802.11ax 2x2';
            spec.nss_max          = 2;
            spec.B                = 48;
            spec.chi_BA           = 1;
            spec.tau_pre          = 40e-6;
            spec.tau_pre_ss       = 4e-6;
            spec.tau_sym          = 13.6e-6;
            spec.n_sd             = 234;
            spec.base_rates       = [8.6, 17.2, 25.8, 34.4, 51.6, 68.8, 77.4, 86.0, 103.2, 114.7, 129.0, 143.4] .* 1e6;
            spec.R_phy_mc_default = 25.8e6;
            spec.psi              = 'HE';

        case {'802.11ax_4x4', '11ax_4x4'}
            spec.name             = '802.11ax_4x4';
            spec.label            = '802.11ax 4x4';
            spec.nss_max          = 4;
            spec.B                = 48;
            spec.chi_BA           = 1;
            spec.tau_pre          = 40e-6;
            spec.tau_pre_ss       = 4e-6;
            spec.tau_sym          = 13.6e-6;
            spec.n_sd             = 234;
            spec.base_rates       = [8.6, 17.2, 25.8, 34.4, 51.6, 68.8, 77.4, 86.0, 103.2, 114.7, 129.0, 143.4] .* 1e6;
            spec.R_phy_mc_default = 25.8e6;
            spec.psi              = 'HE';

        otherwise
            error('vbr_wifi_standards_latency_v3:UnknownStandard', ...
                'Unknown Wi-Fi standard "%s".', char(std_name));
    end

    % Spectral efficiency eta_mcs [bits/subcarrier] and smooth required SNR [dB]
    spec.eta_mcs      = (spec.base_rates .* spec.tau_sym) ./ spec.n_sd;
    spec.gamma_req_dB = gamma_req_from_eta(spec.eta_mcs);
end

function g_dB = gamma_req_from_eta(eta_vec)
    %GAMMA_REQ_FROM_ETA Smooth Shannon-gap SNR threshold calibrated to 802.11 (~4..33 dB).
    eta_c = max(0.25, double(eta_vec));
    g_dB  = 10.0 .* log10((2.0 .^ eta_c) - 1.0) + 7.5;
end

function tau = ppdu_duration_std_s(payload_bytes, R_phy_bps, n_ss, std_spec, cfg_v3, is_mc)
    if nargin < 6 || isempty(is_mc)
        is_mc = true;
    end
    w = cfg_v3.wifi;
    if is_mc
        l_psdu_bits = double(payload_bytes) * 8.0 + cfg_v3.coal.L_hdr_mac_ip_udp_bits;
        tau_pre_eff = std_spec.tau_pre + std_spec.tau_pre_ss * n_ss;
    else
        B      = max(1, round(std_spec.B));
        chi_BA = double(std_spec.chi_BA);
        if B == 1 && chi_BA == 0
            chi_BA = 0;
        end
        L_mpdu_uc   = double(payload_bytes) * 8.0 + w.L_oh_app + w.L_oh_l3l4_udp + w.L_oh_mac_qos;
        L_sub_uc    = w.L_delim + w.L_align * ceil(L_mpdu_uc / w.L_align);
        l_psdu_bits = (B - 1) * L_sub_uc + chi_BA * w.L_delim + L_mpdu_uc;
        tau_pre_eff = std_spec.tau_pre + std_spec.tau_pre_ss * n_ss;
    end
    n_sym = ceil((w.S_srv + l_psdu_bits + w.S_tail) ./ (R_phy_bps .* std_spec.tau_sym));
    tau   = tau_pre_eff + std_spec.tau_sym .* n_sym + w.tau_ext;
end

function [tau_mac_mc, N_burst_eff] = compute_std_mc_mac_overhead(tau_ppdu_ref, std_spec, cfg_v3)
    w = cfg_v3.wifi;
    if isfield(w, 'wmm_mode') && strcmpi(w.wmm_mode, 'AC_BE')
        N_burst_eff = 1;
        tau_mac_mc  = w.tau_AIFS_mc + 0.5 * w.CW_min_mc * w.sigma;
        return;
    end
    if std_spec.B <= 1 && std_spec.chi_BA == 0
        % Legacy 802.11a has no HT TXOP multi-frame block burst optimization
        N_burst_eff = 1;
        tau_mac_mc  = w.tau_AIFS_mc + 0.5 * w.CW_min_mc * w.sigma;
        return;
    end
    if isfield(w, 'txop_mc') && w.txop_mc > 0.0
        N_burst_eff = max(1, floor(w.txop_mc / max(1e-9, tau_ppdu_ref + w.tau_SIFS)));
    else
        N_burst_eff = max(1, w.N_burst);
    end
    if strcmpi(w.mc_mac_mode, 'modeb')
        tau_mac_mc = w.tau_AIFS_mc + 0.5 * w.CW_min_mc * w.sigma;
    else
        tau_mac_mc = w.tau_SIFS + (w.tau_AIFS_mc - w.tau_SIFS) / N_burst_eff;
    end
end

% =============================================================================
% 3. ITEM 3: PER-UE DYNAMIC (MCS, N_ss) SELECTION + RENEWAL-REWARD A-MPDU
% =============================================================================
function out = select_per_ue_unicast_mode(sinr_1ss_dB_vec, is_los_vec, std_spec, cfg_v3, airtime_uc_frac)
    if nargin < 4 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    if nargin < 5 || isempty(airtime_uc_frac)
        airtime_uc_frac = 1.0;
    end

    sinr_vec = double(sinr_1ss_dB_vec(:));
    los_vec  = logical(is_los_vec(:));
    U        = numel(sinr_vec);
    n_mcs    = numel(std_spec.base_rates);
    nss_max  = std_spec.nss_max;

    mcs_idx_star    = ones(U, 1);
    nss_star        = ones(U, 1);
    r_phy_star_mbps = zeros(U, 1);
    r_eff_full_mbps = zeros(U, 1);
    per_star        = zeros(U, 1);
    sinr_eff_star   = zeros(U, 1);

    % Precompute standard-independent legacy control & CTMC overhead once
    ctx = build_renewal_context(std_spec, cfg_v3);
    s_mcs_dB = 1.2;

    for u = 1:U
        kappa_cond = 3.0;
        if los_vec(u)
            kappa_cond = 1.5;
        end
        best_reff = -1.0;
        best_rphy = 0.0;
        best_mcs  = 1;
        best_nss  = 1;
        best_per  = 1.0;
        best_sinr = sinr_vec(u);

        for nss = 1:nss_max
            gamma_nss = sinr_vec(u) - 10.0 * log10(nss) - kappa_cond * (nss - 1);
            for m = 1:n_mcs
                p_sub = 1.0 ./ (1.0 + exp((gamma_nss - std_spec.gamma_req_dB(m)) / s_mcs_dB));
                r_phy = nss * std_spec.base_rates(m);
                r_eff = eval_renewal_ampdu_rate(r_phy, nss, p_sub, std_spec, cfg_v3, ctx);

                if r_eff > best_reff
                    best_reff = r_eff;
                    best_rphy = r_phy;
                    best_mcs  = m;
                    best_nss  = nss;
                    best_per  = p_sub;
                    best_sinr = gamma_nss;
                end
            end
        end

        mcs_idx_star(u)    = best_mcs;
        nss_star(u)        = best_nss;
        r_phy_star_mbps(u) = best_rphy / 1e6;
        r_eff_full_mbps(u) = best_reff / 1e6;
        per_star(u)        = best_per;
        sinr_eff_star(u)   = best_sinr;
    end

    r_eff_star_mbps = r_eff_full_mbps .* double(airtime_uc_frac(:));

    out = struct( ...
        'mcs_idx_star',    mcs_idx_star, ...
        'nss_star',        nss_star, ...
        'r_phy_star_mbps', r_phy_star_mbps, ...
        'r_eff_full_mbps', r_eff_full_mbps, ...
        'r_eff_star_mbps', r_eff_star_mbps, ...
        'per_star',        per_star, ...
        'sinr_eff_star_dB',sinr_eff_star);
end

function ctx = build_renewal_context(std_spec, cfg_v3)
    ch = interference_erasure_model();
    w  = cfg_v3.wifi;

    % Legacy OFDM control frames (always 20 us preamble + 4 us symbol)
    tau_sym_leg = 4e-6;
    tau_pre_leg = w.tau_pre_leg;
    tau_RTS = tau_pre_leg + tau_sym_leg * ceil((w.S_srv + w.L_RTS + w.S_tail) / (w.R_ctrl * tau_sym_leg)) + w.tau_ext;
    tau_CTS = tau_pre_leg + tau_sym_leg * ceil((w.S_srv + w.L_CTS + w.S_tail) / (w.R_ctrl * tau_sym_leg)) + w.tau_ext;
    tau_ACK = tau_pre_leg + tau_sym_leg * ceil((w.S_srv + w.L_ACK + w.S_tail) / (w.R_ctrl * tau_sym_leg)) + w.tau_ext;
    tau_BA  = tau_pre_leg + tau_sym_leg * ceil((w.S_srv + w.L_BA  + w.S_tail) / (w.R_ctrl * tau_sym_leg)) + w.tau_ext;

    d_int   = cfg_v3.int.d_int;
    T_cyc   = cfg_v3.int.T_cyc;
    chi_CCA = cfg_v3.int.chi_CCA;
    if d_int <= 0.0
        lam = 0.0; nu = Inf; T_off = T_cyc;
    else
        T_on  = d_int * T_cyc;
        T_off = max(1e-9, (1.0 - d_int) * T_cyc);
        lam   = 1.0 / T_off;
        nu    = lam + 1.0 / T_on;
    end

    B      = max(1, round(std_spec.B));
    chi_BA = double(std_spec.chi_BA);
    if B == 1 && chi_BA == 0
        chi_BA = 0;
    end
    L_mpdu_uc = w.S_uc + w.L_oh_app + w.L_oh_l3l4_udp + w.L_oh_mac_qos;
    L_sub_uc  = w.L_delim + w.L_align * ceil(L_mpdu_uc / w.L_align);
    L_ampdu   = (B - 1) * L_sub_uc + chi_BA * w.L_delim + L_mpdu_uc;
    tau_resp  = chi_BA * tau_BA + (1 - chi_BA) * tau_ACK;
    tau_fail_hs = tau_RTS + w.tau_SIFS + tau_CTS;

    P_sifs = ch.ctmc_P(w.tau_SIFS, d_int, nu);
    if w.chi_RTS == 1
        M_rts = seg_mat_local(ch, tau_RTS, w.e_ctrl_clean, w.e_ctrl_int, d_int, lam, nu);
        M_cts = seg_mat_local(ch, tau_CTS, w.e_ctrl_clean, w.e_ctrl_int, d_int, lam, nu);
        S_hs  = M_rts * P_sifs * M_cts;
        F_hs  = ch.ctmc_P(tau_fail_hs, d_int, nu) - S_hs;
        P_post_hs = P_sifs;
    else
        S_hs = eye(2); F_hs = zeros(2, 2); P_post_hs = eye(2);
    end
    M_resp = P_sifs * seg_mat_local(ch, tau_resp, w.e_ctrl_clean, w.e_ctrl_int, d_int, lam, nu);

    if chi_CCA == 0 || d_int <= 0.0
        tau_idle_eff = w.tau_DIFS;
        tau_slot_eff = w.sigma;
    else
        tau_idle_eff = T_off * (exp(lam * w.tau_DIFS) - 1.0);
        p_slot_ok    = exp(-lam * w.sigma);
        tau_slot_eff = (((1.0 - p_slot_ok) / lam) + (1.0 - p_slot_ok) * tau_idle_eff) / p_slot_ok;
    end

    N_ret = w.N_retry;
    W_cell = cell(1, N_ret + 1);
    tau_wait_cell = cell(1, N_ret + 1);
    for r = 0:N_ret
        CW_r = min((w.CW_min + 1) * (2^r) - 1, w.CW_max);
        if chi_CCA == 0 && d_int > 0.0
            W_r = zeros(2, 2);
            for w_slot = 0:CW_r
                W_r = W_r + ch.ctmc_P(w.tau_DIFS + w_slot * w.sigma, d_int, nu);
            end
            W_r = W_r ./ (CW_r + 1.0);
        else
            W_r = [1.0, 0.0; 1.0, 0.0];
        end
        W_cell{r + 1} = W_r;
        tau_wait_cell{r + 1} = (tau_idle_eff + 0.5 * CW_r * tau_slot_eff) .* [1.0; 1.0];
    end

    ctx = struct( ...
        'ch', ch, 'B', B, 'L_ampdu', L_ampdu, 'tau_resp', tau_resp, ...
        'tau_fail_hs', tau_fail_hs, 'd_int', d_int, 'lam', lam, 'nu', nu, ...
        'chi_CCA', chi_CCA, 'S_hs', S_hs, 'F_hs', F_hs, 'P_post_hs', P_post_hs, ...
        'M_resp', M_resp, 'N_ret', N_ret, 'W_cell', {W_cell}, ...
        'tau_wait_cell', {tau_wait_cell}, ...
        'tau_act_fail_hs', tau_act_local(ch, tau_fail_hs, chi_CCA, d_int, nu));
end

function R_eff_bps = eval_renewal_ampdu_rate(R_phy_uc, n_ss, p_sub_clean, std_spec, cfg_v3, ctx)
    w   = cfg_v3.wifi;
    ch  = ctx.ch;
    B   = ctx.B;
    lam = ctx.lam;
    nu  = ctx.nu;
    d_int = ctx.d_int;

    tau_pre_uc = std_spec.tau_pre + std_spec.tau_pre_ss * n_ss;
    n_sym      = ceil((w.S_srv + ctx.L_ampdu + w.S_tail) / (R_phy_uc * std_spec.tau_sym));
    tau_data   = tau_pre_uc + std_spec.tau_sym * n_sym + w.tau_ext;
    tau_sub    = (tau_data - tau_pre_uc) / B;
    tau_succ   = w.chi_RTS * (ctx.tau_fail_hs + w.tau_SIFS) + tau_data + w.tau_SIFS + ctx.tau_resp;

    M_pre = seg_mat_local(ch, tau_pre_uc, w.e_ctrl_clean, w.e_ctrl_int, d_int, lam, nu);
    H_pre = ctx.S_hs * ctx.P_post_hs * M_pre;

    e_sub_clean = max(p_sub_clean, w.e_uc_clean);
    e_sub_int   = max(p_sub_clean, w.e_uc_int);
    P_sub = ch.ctmc_P(tau_sub, d_int, nu);
    M_sub = seg_mat_local(ch, tau_sub, e_sub_clean, e_sub_int, d_int, lam, nu);
    F_sub = P_sub - M_sub;

    S_att = H_pre * (P_sub^B - F_sub^B) * ctx.M_resp;
    F_att = ctx.F_hs + ctx.S_hs * ch.ctmc_P(tau_succ - w.chi_RTS * ctx.tau_fail_hs, d_int, nu) - S_att;

    b_att = zeros(2, 1);
    cur_H = H_pre;
    ones2 = [1.0; 1.0];
    for b_idx = 0:(B - 1)
        term_mat = cur_H * M_sub * (P_sub^(B - 1 - b_idx)) * ctx.M_resp;
        b_att    = b_att + w.S_uc * (term_mat * ones2);
        cur_H    = cur_H * P_sub;
    end

    tau_act_succ_rem = tau_act_local(ch, tau_succ - w.chi_RTS * ctx.tau_fail_hs, ctx.chi_CCA, d_int, nu);
    tau_tx = w.chi_RTS * ctx.tau_act_fail_hs + ctx.S_hs * tau_act_succ_rem;

    N_ret    = ctx.N_ret;
    n_states = 2 * (N_ret + 1);
    Q_mc     = zeros(n_states, n_states);
    rew_st   = zeros(n_states, 1);
    time_st  = zeros(n_states, 1);

    for r = 0:N_ret
        W_r    = ctx.W_cell{r + 1};
        r_next = mod(r + 1, N_ret + 1);
        rows   = (2 * r + 1):(2 * r + 2);
        Q_mc(rows, 1:2) = Q_mc(rows, 1:2) + W_r * S_att;
        next_cols = (2 * r_next + 1):(2 * r_next + 2);
        Q_mc(rows, next_cols) = Q_mc(rows, next_cols) + W_r * F_att;
        rew_st(rows)  = W_r * b_att;
        time_st(rows) = ctx.tau_wait_cell{r + 1} + W_r * tau_tx;
    end

    A_sys = Q_mc.' - eye(n_states);
    A_sys(end, :) = 1.0;
    b_sys = zeros(n_states, 1);
    b_sys(end) = 1.0;
    pi_stat = (A_sys \ b_sys).';

    R_eff_bps = (pi_stat * rew_st) / max(1e-12, pi_stat * time_st);
end

function M = seg_mat_local(ch, tau, e0, e1, d_int, lam, nu)
    P = ch.ctmc_P(tau, d_int, nu);
    if d_int <= 0.0
        M = [1.0 - e0, 0.0; 1.0 - e0, 0.0];
        return;
    end
    M = (1.0 - e1) .* P;
    M(1, 1) = M(1, 1) + (e1 - e0) * exp(-lam * tau);
end

function v = tau_act_local(ch, tau, chi_CCA, d_int, nu)
    if chi_CCA == 0 || d_int <= 0.0
        v = [tau; tau];
    else
        v = ch.tau_in_off_vec(tau, d_int, nu);
    end
end

% =============================================================================
% 4. ITEM 4: SYSTEMATIC PASS-THROUGH VS FULL-BLOCK BUFFERING LATENCY
% =============================================================================
function lat = evaluate_coalescing_latency(T_blk_vec, D_max_s, lambda_pkt, L_app_B, l_loss, eps_blk, tau_wire_s, cfg_v3)
    if nargin < 8 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    if nargin < 7 || isempty(tau_wire_s)
        tau_wire_s = 5e-3;
    end

    mc    = multicodec_service_selector_v3();
    T_vec = double(T_blk_vec(:));
    nT    = numel(T_vec);
    f_cpu = 1.5e9; % 1.5 GHz receiver CPU clock

    m_pack      = max(1, min(floor(cfg_v3.coal.L_mtu_B / max(1.0, double(L_app_B))), cfg_v3.coal.m_max_pack));
    tau_fec_pkt = mc.ppdu_duration_mc_s(m_pack * double(L_app_B), cfg_v3);

    K_eff_vec    = zeros(nT, 1);
    r_req_vec    = zeros(nT, 1);
    tau_rep_tail = zeros(nT, 1);
    tau_cpu_vec  = zeros(nT, 1);
    p50          = zeros(nT, 1);
    mean_delay   = zeros(nT, 1);
    p95          = zeros(nT, 1);
    p99          = zeros(nT, 1);
    nonsys_mean  = zeros(nT, 1);
    nonsys_p95   = zeros(nT, 1);
    nonsys_p99   = zeros(nT, 1);

    for it = 1:nT
        Tb = T_vec(it);
        Ke = max(1, min(cfg_v3.codec.K_max_rq, floor(double(lambda_pkt) * Tb)));
        cid = select_codec_for_block(Ke, double(L_app_B) * 8.0, l_loss, mc, cfg_v3);
        rr  = mc.codec_min_repair(cid, Ke, l_loss, eps_blk, cfg_v3, 0.0);

        n_rep_pkts = ceil(rr / m_pack);
        t_tail     = n_rep_pkts * tau_fec_pkt;
        t_dec_cyc  = mc.decode_cpu_complexity(cid, Ke, rr, double(L_app_B) * 8.0, l_loss * Ke, cfg_v3);
        t_cpu      = t_dec_cyc / f_cpu;

        K_eff_vec(it)    = Ke;
        r_req_vec(it)    = rr;
        tau_rep_tail(it) = t_tail;
        tau_cpu_vec(it)  = t_cpu;

        % Systematic immediate pass-through quantiles
        p50(it) = sys_quantile(0.50, l_loss, Tb, t_tail, t_cpu, tau_wire_s);
        p95(it) = sys_quantile(0.95, l_loss, Tb, t_tail, t_cpu, tau_wire_s);
        p99(it) = sys_quantile(0.99, l_loss, Tb, t_tail, t_cpu, tau_wire_s);
        mean_delay(it) = tau_wire_s + l_loss * (0.5 * Tb + t_tail + t_cpu);

        % Non-systematic full-block buffering (must wait until block end + tail + CPU)
        nonsys_mean(it) = tau_wire_s + 0.50 * Tb + t_tail + t_cpu;
        nonsys_p95(it)  = tau_wire_s + 0.95 * Tb + t_tail + t_cpu;
        nonsys_p99(it)  = tau_wire_s + 0.99 * Tb + t_tail + t_cpu;
    end

    lat = struct( ...
        'T_blk_s',          T_vec, ...
        'D_max_s',          double(D_max_s), ...
        'K_eff',            K_eff_vec, ...
        'r_req',            r_req_vec, ...
        'm_pack',           m_pack, ...
        'tau_wire_s',       double(tau_wire_s), ...
        'tau_rep_tail_s',   tau_rep_tail, ...
        'tau_cpu_s',        tau_cpu_vec, ...
        'p50',              p50, ...
        'mean_delay',       mean_delay, ...
        'p95',              p95, ...
        'p99',              p99, ...
        'nonsys_mean',      nonsys_mean, ...
        'nonsys_p95',       nonsys_p95, ...
        'nonsys_p99',       nonsys_p99, ...
        'meets_dmax_p99',   (p99 <= double(D_max_s)));
end

function dq = sys_quantile(q, l_loss, T_blk, tau_rep_tail, tau_cpu, tau_wire)
    if l_loss <= 0.0 || q <= (1.0 - l_loss)
        dq = tau_wire;
    else
        u_q = min(1.0, max(0.0, (q - (1.0 - l_loss)) / l_loss));
        dq  = tau_wire + u_q * T_blk + tau_rep_tail + tau_cpu;
    end
end

% =============================================================================
% 5. ORACLE SLA-TUNED STATIC (x*%), AIRTIME-MATCHED (x_eq%) & PARETO FRONTIER
% =============================================================================
function scen = build_4ap_enterprise_scenario(cfg_v3, std_spec)
    %BUILD_4AP_ENTERPRISE_SCENARIO 4-AP x 24-epoch (0..120 s) 3D enterprise scenario.
    if nargin < 1 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
            'NumFlows', 4, 'NumUEsPerAP', 60, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1, ...
            'BlockWindow_s', 0.35, 'Delta_t', 5.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);
    end
    if nargin < 2 || isempty(std_spec)
        std_spec = get_wifi_standard_spec('802.11ax_4x4');
    end

    ch  = interference_erasure_model();
    sel = sdn_fec_selectors_v2();

    n_ap = 4;
    n_ep = 24;
    dt_s = 5.0;
    t_ep_s = (1:n_ep) .* dt_s;

    % Heterogeneous per-AP cell geometry, OBSS power, CCA mode & duty-cycle (t=40..80 s burst)
    r_cell_ap = [10.0, 14.0, 18.0, 12.0];
    p_int_ap  = [-84.0, -76.0, -70.0, -56.0];

    d_int_mat   = zeros(n_ap, n_ep);
    chi_cca_mat = ones(n_ap, n_ep);
    d_int_mat(1, :) = 0.015; % AP1: Quiet Office
    d_int_mat(2, :) = 0.055; % AP2: Moderate Classroom
    d_int_mat(3, :) = 0.115; % AP3: Busy Lecture Hall
    d_int_mat(4, :) = 0.025; % AP4: Clean baseline before/after OBSS hidden-node burst

    burst_mid  = (t_ep_s >= 45.0) & (t_ep_s <= 75.0);
    burst_edge = (t_ep_s == 40.0) | (t_ep_s == 80.0);
    d_int_mat(1, burst_mid)    = 0.030;
    d_int_mat(2, burst_mid)    = 0.095;
    d_int_mat(3, burst_mid)    = 0.155;
    d_int_mat(4, burst_edge)   = 0.145;
    d_int_mat(4, burst_mid)    = 0.190;
    chi_cca_mat(4, burst_edge | burst_mid) = 0; % AP4 hidden-node OBSS burst (unheard by AP4 CCA)

    U_ap     = cfg_v3.sim.U_per_ap;
    sp_base  = cfg_v3.spatial;

    eta_mc   = (std_spec.R_phy_mc_default * std_spec.tau_sym) / std_spec.n_sd;
    thr_mc   = gamma_req_from_eta(eta_mc);
    tau_src  = ppdu_duration_std_s(cfg_v3.flow.S_src / 8.0, std_spec.R_phy_mc_default, 1, std_spec, cfg_v3, true);

    sinr_1ss_mat  = zeros(U_ap, n_ap);
    sini_1ss_mat  = zeros(U_ap, n_ap);
    is_los_mat    = false(U_ap, n_ap);
    ap_epoch_l_mat= zeros(n_ap, n_ep);

    prev_rng = rng();
    for a = 1:n_ap
        rng(cfg_v3.sim.rng_seed + 950 + a, 'twister');
        sp_a = sp_base;
        sp_a.ap_index     = a;
        sp_a.ue_floor_idx = sp_base.ap_positions_3d(a, 4);
        sp_a.R_cell_m     = r_cell_ap(a);
        sp_a.P_int_dBm    = p_int_ap(a);
        I_tot_a = 10.0 * log10(10^(sp_a.noise_floor_dBm / 10.0) + 10^(sp_a.P_int_dBm / 10.0));
        coh_a = ch.generate_3gpp_3d_enterprise_cohort(U_ap, sp_a, ...
            d_int_mat(a, 1), cfg_v3.int.T_cyc, tau_src, cfg_v3.int.chi_CCA);

        P_rx_a = sp_a.P_tx_dBm - (coh_a.pl_dB + coh_a.sf_dB);
        sinr_1ss_mat(:, a) = P_rx_a - sp_a.noise_floor_dBm;
        sini_1ss_mat(:, a) = P_rx_a - I_tot_a;
        is_los_mat(:, a)   = coh_a.is_los;

        m_vec = ones(U_ap, 1);
        m_vec(coh_a.is_los) = sp_a.nakagami_m_los;
        p0_a   = nakagami_m_sc_local(sinr_1ss_mat(:, a), m_vec, thr_mc, sp_a.snr_steepness_dB);
        pint_a = nakagami_m_sc_local(sini_1ss_mat(:, a), m_vec, thr_mc, sp_a.snr_steepness_dB);

        for t = 1:n_ep
            l_ues_at = ch.marginal_erasure(tau_src, p0_a, pint_a, chi_cca_mat(a, t), ...
                d_int_mat(a, t), cfg_v3.int.T_cyc);
            ap_epoch_l_mat(a, t) = sel.protected_subcohort_stats(l_ues_at, zeros(U_ap, 1), cfg_v3.flow.gamma);
        end
    end
    rng(prev_rng);

    scen = struct( ...
        'ap_names',       {{'AP1: Quiet Office', 'AP2: Mod. Classroom', 'AP3: Busy Lecture', 'AP4: Noisy OBSS'}}, ...
        't_ep_s',         t_ep_s, ...
        'd_int_mat',      d_int_mat, ...
        'chi_cca_mat',    chi_cca_mat, ...
        'ap_epoch_l_mat', ap_epoch_l_mat, ...
        'sinr_1ss_mat',   sinr_1ss_mat, ...
        'sini_1ss_mat',   sini_1ss_mat, ...
        'is_los_mat',     is_los_mat);
end

function res = evaluate_tuned_static_pareto(r_static_grid, ap_epoch_l_mat, flow_cfg, cfg_v3, std_spec, sinr_cohort_mat)
    %EVALUATE_TUNED_STATIC_PARETO Sweep static FEC 0%..80%+ vs CG-QC, deriving x*% and x_eq%.
    if nargin < 4 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
            'NumFlows', 4, 'NumUEsPerAP', 60, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1, ...
            'BlockWindow_s', 0.35, 'Delta_t', 5.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);
    end
    if nargin < 3 || isempty(flow_cfg)
        flow_cfg = cfg_v3.flow;
    end
    if nargin < 5 || isempty(std_spec)
        std_spec = get_wifi_standard_spec('802.11ax_4x4');
    end
    if nargin < 1 || isempty(r_static_grid)
        r_static_grid = 0:max(1, round(0.85 * flow_cfg.K_pkt));
    end

    ch  = interference_erasure_model();
    fec = raptorq_block_sizing();
    sel = sdn_fec_selectors_v2();
    uc  = unicast_renewal_goodput_v2();

    scen_built = [];
    if nargin < 2 || isempty(ap_epoch_l_mat)
        scen_built     = build_4ap_enterprise_scenario(cfg_v3, std_spec);
        ap_epoch_l_mat = scen_built.ap_epoch_l_mat;
        d_int_mat      = scen_built.d_int_mat;
        chi_cca_mat    = scen_built.chi_cca_mat;
        t_ep_s         = scen_built.t_ep_s;
        ap_names       = scen_built.ap_names;
    else
        d_int_mat   = [];
        chi_cca_mat = [];
        t_ep_s      = [];
        ap_names    = {};
    end

    if iscell(ap_epoch_l_mat)
        [n_ap, n_ep] = size(ap_epoch_l_mat);
        l_mat = zeros(n_ap, n_ep);
        for a = 1:n_ap
            for t = 1:n_ep
                lv = ap_epoch_l_mat{a, t};
                l_mat(a, t) = sel.protected_subcohort_stats(lv(:), zeros(numel(lv), 1), flow_cfg.gamma);
            end
        end
    else
        l_mat = double(ap_epoch_l_mat);
        [n_ap, n_ep] = size(l_mat);
    end

    if isempty(d_int_mat)
        d_int_mat = repmat(cfg_v3.int.d_int, n_ap, n_ep);
    end
    if isempty(chi_cca_mat)
        chi_cca_mat = repmat(cfg_v3.int.chi_CCA, n_ap, n_ep);
    end
    if isempty(t_ep_s)
        t_ep_s = (1:n_ep) .* cfg_v3.ctrl.Delta_t;
    end
    if isempty(ap_names)
        ap_names = arrayfun(@(a) sprintf('AP%d', a), 1:n_ap, 'UniformOutput', false);
    end

    % Resolve per-AP unicast capacity under std_spec + sinr_cohort_mat
    mean_uc_full_ap = zeros(n_ap, 1);
    if nargin >= 6 && ~isempty(sinr_cohort_mat)
        if isstruct(sinr_cohort_mat)
            if isfield(sinr_cohort_mat, 'd_int_mat') && ~isempty(sinr_cohort_mat.d_int_mat)
                d_int_mat = sinr_cohort_mat.d_int_mat;
            end
            if isfield(sinr_cohort_mat, 't_ep_s') && ~isempty(sinr_cohort_mat.t_ep_s)
                t_ep_s = sinr_cohort_mat.t_ep_s;
            end
            if isfield(sinr_cohort_mat, 'ap_names') && ~isempty(sinr_cohort_mat.ap_names)
                ap_names = sinr_cohort_mat.ap_names;
            end
            sinr_m = sinr_cohort_mat.sinr_1ss_mat;
            los_m  = sinr_cohort_mat.is_los_mat;
            for a = 1:n_ap
                ca = min(a, size(sinr_m, 2));
                cfg_a = cfg_v3;
                cfg_a.int.d_int = mean(d_int_mat(a, :));
                u_a = select_per_ue_unicast_mode(sinr_m(:, ca), los_m(:, ca), std_spec, cfg_a, 1.0);
                mean_uc_full_ap(a) = mean(u_a.r_eff_full_mbps);
            end
        else
            sinr_m = double(sinr_cohort_mat);
            for a = 1:n_ap
                ca = min(a, size(sinr_m, 2));
                cfg_a = cfg_v3;
                cfg_a.int.d_int = mean(d_int_mat(a, :));
                los_a = (sinr_m(:, ca) >= 30.0);
                u_a = select_per_ue_unicast_mode(sinr_m(:, ca), los_a, std_spec, cfg_a, 1.0);
                mean_uc_full_ap(a) = mean(u_a.r_eff_full_mbps);
            end
        end
    elseif ~isempty(scen_built)
        for a = 1:n_ap
            cfg_a = cfg_v3;
            cfg_a.int.d_int = mean(d_int_mat(a, :));
            u_a = select_per_ue_unicast_mode(scen_built.sinr_1ss_mat(:, a), scen_built.is_los_mat(:, a), ...
                std_spec, cfg_a, 1.0);
            mean_uc_full_ap(a) = mean(u_a.r_eff_full_mbps);
        end
    else
        scen_tmp = build_4ap_enterprise_scenario(cfg_v3, std_spec);
        for a = 1:n_ap
            ca = min(a, size(scen_tmp.sinr_1ss_mat, 2));
            u_a = select_per_ue_unicast_mode(scen_tmp.sinr_1ss_mat(:, ca), scen_tmp.is_los_mat(:, ca), ...
                std_spec, cfg_v3, 1.0);
            mean_uc_full_ap(a) = mean(u_a.r_eff_full_mbps);
        end
    end

    % Multicast PPDU / MAC / admin / feedback timings for std_spec
    S_fl    = cfg_v3.sim.S_flows;
    K_pkt   = flow_cfg.K_pkt;
    T_w     = flow_cfg.T_w;
    tau_src = ppdu_duration_std_s(flow_cfg.S_src / 8.0, std_spec.R_phy_mc_default, 1, std_spec, cfg_v3, true);
    tau_fec = ppdu_duration_std_s(flow_cfg.S_fec / 8.0, std_spec.R_phy_mc_default, 1, std_spec, cfg_v3, true);
    tau_mac = compute_std_mc_mac_overhead(max(tau_src, tau_fec), std_spec, cfg_v3);

    bgt0      = uc.airtime_budget(cfg_v3, [], [], 0, 0);
    rho_admin = bgt0.rho_admin;
    fb_et     = uc.compute_event_triggered_fb_airtime(cfg_v3, 0.10, cfg_v3.sim.U_per_ap, S_fl);
    rho_fb_cg = fb_et.rho_fb;

    rho_src_mat = zeros(n_ap, n_ep);
    rho_fec_mat = zeros(n_ap, n_ep);
    rho_int_mat = double(chi_cca_mat) .* d_int_mat;
    for a = 1:n_ap
        for t = 1:n_ep
            di  = d_int_mat(a, t);
            cca = chi_cca_mat(a, t);
            rho_src_mat(a, t) = ch.eff_deduction(tau_src + tau_mac, cca, di, cfg_v3.int.T_cyc);
            rho_fec_mat(a, t) = ch.eff_deduction(tau_fec + tau_mac, cca, di, cfg_v3.int.T_cyc);
        end
    end

    % -------------------------------------------------------------------------
    % 1. Policy CG-QC Trace across (n_ap x n_ep)
    % -------------------------------------------------------------------------
    cfg_cg = cfg_v3;
    cfg_cg.ctrl.r_trim = 0; % safe lower floor so CG-QC never undercuts r_base
    cg_r_mat      = zeros(n_ap, n_ep);
    cg_p_fail_mat = zeros(n_ap, n_ep);
    cg_rho_mc_mat = zeros(n_ap, n_ep);
    cg_uc_mat     = zeros(n_ap, n_ep);

    for a = 1:n_ap
        st_a   = sel.init_conformal_state(l_mat(a, 1));
        e_prev = 0.0;
        dsym   = 10.0;
        for t = 1:n_ep
            la = l_mat(a, t);
            [k_sel, ~, st_next] = sel.policy_a_v2_step(la, e_prev, dsym, st_a, flow_cfg, cfg_cg.ctrl, fec, false);
            r_cand = flow_cfg.C_layers(k_sel + 1);

            % Check contention-domain service-floor cap rho_bar_mc
            rho_avail = max(0.0, 1.0 - rho_int_mat(a, t) - rho_admin - rho_fb_cg);
            rho_bar   = max(0.0, min(cfg_cg.ctrl.rho_max_D, ...
                (1.0 - cfg_cg.ctrl.mu_guard_D) * rho_avail - cfg_cg.ctrl.rho_uc_min_D));
            rho_cand  = S_fl * (K_pkt * rho_src_mat(a, t) + r_cand * rho_fec_mat(a, t)) / T_w;
            if rho_cand > rho_bar
                r_cap = floor(max(0.0, (rho_bar * T_w / S_fl - K_pkt * rho_src_mat(a, t)) / max(1e-12, rho_fec_mat(a, t))));
                r_use = min(r_cand, r_cap);
                [~, ~, st_a] = sel.policy_a_v2_step(la, e_prev, dsym, st_a, flow_cfg, cfg_cg.ctrl, fec, true);
            else
                r_use = r_cand;
                st_a  = st_next;
            end

            pf_at = fec.block_fail_asym(r_use, la, la, flow_cfg);
            rho_mc_at = S_fl * (K_pkt * rho_src_mat(a, t) + r_use * rho_fec_mat(a, t)) / T_w;
            rho_uc_at = max(0.0, 1.0 - rho_int_mat(a, t) - rho_admin - rho_fb_cg - rho_mc_at);

            cg_r_mat(a, t)      = r_use;
            cg_p_fail_mat(a, t) = pf_at;
            cg_rho_mc_mat(a, t) = rho_mc_at;
            cg_uc_mat(a, t)     = rho_uc_at * mean_uc_full_ap(a);

            dsym   = (K_pkt * flow_cfg.G_src + r_use * flow_cfg.G_fec) * (1.0 - la) - K_pkt * flow_cfg.G_src;
            e_prev = double(pf_at >= flow_cfg.eps_blk) * pf_at;
        end
    end

    cg_mean_airtime_pct = 100.0 * (mean(cg_rho_mc_mat(:)) + rho_fb_cg);

    % -------------------------------------------------------------------------
    % 2. Continuous Static FEC Sweep over r_static_grid
    % -------------------------------------------------------------------------
    r_vec = round(double(r_static_grid(:)));
    n_r   = numel(r_vec);
    alpha_pct       = 100.0 .* (r_vec ./ K_pkt);
    worst_p_fail    = zeros(n_r, 1);
    mean_p_fail     = zeros(n_r, 1);
    mean_rho_mc_pct = zeros(n_r, 1);
    mean_uc_mbps    = zeros(n_r, 1);

    p_fail_all = cell(n_r, 1);
    rho_mc_all = cell(n_r, 1);
    uc_all     = cell(n_r, 1);

    for ir = 1:n_r
        rr = r_vec(ir);
        pf_m  = zeros(n_ap, n_ep);
        rmc_m = zeros(n_ap, n_ep);
        uc_m  = zeros(n_ap, n_ep);
        for a = 1:n_ap
            for t = 1:n_ep
                pf_m(a, t)  = fec.block_fail_asym(rr, l_mat(a, t), l_mat(a, t), flow_cfg);
                rmc_m(a, t) = S_fl * (K_pkt * rho_src_mat(a, t) + rr * rho_fec_mat(a, t)) / T_w;
                ruc_at      = max(0.0, 1.0 - rho_int_mat(a, t) - rho_admin - rmc_m(a, t));
                uc_m(a, t)  = ruc_at * mean_uc_full_ap(a);
            end
        end
        worst_p_fail(ir)    = max(pf_m(:));
        mean_p_fail(ir)     = mean(pf_m(:));
        mean_rho_mc_pct(ir) = 100.0 * mean(rmc_m(:));
        mean_uc_mbps(ir)    = mean(uc_m(:));
        p_fail_all{ir}      = pf_m;
        rho_mc_all{ir}      = rmc_m;
        uc_all{ir}          = uc_m;
    end

    % Oracle SLA-Tuned Static x*%: minimum r keeping worst-(AP, epoch) fail <= eps_blk
    idx_star = find(worst_p_fail <= flow_cfg.eps_blk, 1, 'first');
    if isempty(idx_star)
        idx_star = n_r;
    end
    % Airtime-Matched Static x_eq%: largest r with mean_rho_mc_pct <= CG-QC mean airtime
    idx_eq = find(mean_rho_mc_pct <= cg_mean_airtime_pct, 1, 'last');
    if isempty(idx_eq)
        idx_eq = 1;
    end

    % -------------------------------------------------------------------------
    % 3. N2+ (Smart-Tx Per-Feed Non-SDN), N5a (Dynamic VLAN), N5b (Per-AP VLAN)
    % -------------------------------------------------------------------------
    n2p_r_ep       = max(cg_r_mat, [], 1);
    n2p_alpha_ep   = 100.0 .* (n2p_r_ep ./ K_pkt);
    n2p_p_fail_mat = zeros(n_ap, n_ep);
    n2p_rho_mc_mat = zeros(n_ap, n_ep);
    n2p_uc_mat     = zeros(n_ap, n_ep);
    for a = 1:n_ap
        for t = 1:n_ep
            rn2 = n2p_r_ep(t);
            n2p_p_fail_mat(a, t) = fec.block_fail_asym(rn2, l_mat(a, t), l_mat(a, t), flow_cfg);
            rmc_at = S_fl * (K_pkt * rho_src_mat(a, t) + rn2 * rho_fec_mat(a, t)) / T_w;
            ruc_at = max(0.0, 1.0 - rho_int_mat(a, t) - rho_admin - rho_fb_cg - rmc_at);
            n2p_rho_mc_mat(a, t) = rmc_at;
            n2p_uc_mat(a, t)     = ruc_at * mean_uc_full_ap(a);
        end
    end

    % N5a: Per-Layer Dynamic 802.1Q VLAN with tau_mgmt = 2.0 s SNMP/MVRP commit lag
    n5a_tau_mgmt_s = 2.0;
    dt_ep_s        = max(n5a_tau_mgmt_s, mean(diff([0, t_ep_s(:).'])));
    frac_lag       = min(1.0, n5a_tau_mgmt_s / dt_ep_s);
    n5a_p_fail_mat = cg_p_fail_mat;
    n5a_r_eff_mat  = cg_r_mat;
    for a = 1:n_ap
        for t = 2:n_ep
            r_prev = cg_r_mat(a, t - 1);
            r_cur  = cg_r_mat(a, t);
            if r_cur > r_prev
                pf_lag = fec.block_fail_asym(r_prev, l_mat(a, t), l_mat(a, t), flow_cfg);
                n5a_p_fail_mat(a, t) = frac_lag * pf_lag + (1.0 - frac_lag) * cg_p_fail_mat(a, t);
                n5a_r_eff_mat(a, t)  = frac_lag * r_prev + (1.0 - frac_lag) * r_cur;
            end
        end
    end
    n5a_vlan_count = S_fl * (1 + flow_cfg.L_max);

    % N5b: Per-AP Static VLAN Replication -> wireless matches CG-QC, wired ingress = O(A)
    L_src_wire = flow_cfg.S_src + cfg_v3.sdn.L_oh_wire;
    L_fec_wire = flow_cfg.S_fec + cfg_v3.sdn.L_oh_wire;
    n5b_r_in_ap_bps = zeros(n_ap, 1);
    for a = 1:n_ap
        r_ap_mean = mean(cg_r_mat(a, :));
        n5b_r_in_ap_bps(a) = S_fl * (K_pkt * L_src_wire + r_ap_mean * L_fec_wire) / T_w;
    end
    n5b_r_in_total_bps = sum(n5b_r_in_ap_bps);

    res = struct( ...
        'std_name',            std_spec.name, ...
        'ap_names',            {ap_names}, ...
        't_ep_s',              t_ep_s, ...
        'd_int_mat',           d_int_mat, ...
        'ap_epoch_l_mat',      l_mat, ...
        'mean_uc_full_ap',     mean_uc_full_ap, ...
        'r_static_grid',       r_vec, ...
        'alpha_pct',           alpha_pct, ...
        'worst_p_fail',        worst_p_fail, ...
        'mean_p_fail',         mean_p_fail, ...
        'mean_rho_mc_pct',     mean_rho_mc_pct, ...
        'mean_uc_mbps',        mean_uc_mbps, ...
        'idx_star',            idx_star, ...
        'r_static_star',       r_vec(idx_star), ...
        'alpha_star_pct',      alpha_pct(idx_star), ...
        'star_worst_p_fail',   worst_p_fail(idx_star), ...
        'star_mean_p_fail',    mean_p_fail(idx_star), ...
        'star_mean_rho_mc_pct',mean_rho_mc_pct(idx_star), ...
        'star_mean_uc_mbps',   mean_uc_mbps(idx_star), ...
        'star_p_fail_mat',     p_fail_all{idx_star}, ...
        'star_rho_mc_mat',     rho_mc_all{idx_star}, ...
        'star_uc_mbps_mat',    uc_all{idx_star}, ...
        'idx_eq',              idx_eq, ...
        'r_static_eq',         r_vec(idx_eq), ...
        'alpha_eq_pct',        alpha_pct(idx_eq), ...
        'eq_worst_p_fail',     worst_p_fail(idx_eq), ...
        'eq_mean_p_fail',      mean_p_fail(idx_eq), ...
        'eq_mean_rho_mc_pct',  mean_rho_mc_pct(idx_eq), ...
        'eq_mean_uc_mbps',     mean_uc_mbps(idx_eq), ...
        'eq_p_fail_mat',       p_fail_all{idx_eq}, ...
        'eq_rho_mc_mat',       rho_mc_all{idx_eq}, ...
        'eq_uc_mbps_mat',      uc_all{idx_eq}, ...
        'cg_r_mat',            cg_r_mat, ...
        'cg_alpha_mat',        100.0 .* (cg_r_mat ./ K_pkt), ...
        'cg_p_fail_mat',       cg_p_fail_mat, ...
        'cg_rho_mc_mat',       cg_rho_mc_mat, ...
        'cg_uc_mbps_mat',      cg_uc_mat, ...
        'cg_rho_fb_pct',       100.0 * rho_fb_cg, ...
        'cg_worst_p_fail',     max(cg_p_fail_mat(:)), ...
        'cg_mean_p_fail',      mean(cg_p_fail_mat(:)), ...
        'cg_mean_rho_mc_pct',  cg_mean_airtime_pct, ...
        'cg_mean_uc_mbps',     mean(cg_uc_mat(:)), ...
        'n2plus_r_ep',         n2p_r_ep, ...
        'n2plus_alpha_ep',     n2p_alpha_ep, ...
        'n2plus_p_fail_mat',   n2p_p_fail_mat, ...
        'n2plus_rho_mc_mat',   n2p_rho_mc_mat, ...
        'n2plus_uc_mbps_mat',  n2p_uc_mat, ...
        'n2plus_worst_p_fail', max(n2p_p_fail_mat(:)), ...
        'n2plus_mean_p_fail',  mean(n2p_p_fail_mat(:)), ...
        'n2plus_mean_rho_mc_pct', 100.0 * (mean(n2p_rho_mc_mat(:)) + rho_fb_cg), ...
        'n2plus_mean_uc_mbps', mean(n2p_uc_mat(:)), ...
        'n2plus_per_ap_uc_mbps', mean(n2p_uc_mat, 2), ...
        'n5a_tau_mgmt_s',      n5a_tau_mgmt_s, ...
        'n5a_r_eff_mat',       n5a_r_eff_mat, ...
        'n5a_p_fail_mat',      n5a_p_fail_mat, ...
        'n5a_worst_p_fail',    max(n5a_p_fail_mat(:)), ...
        'n5a_mean_p_fail',     mean(n5a_p_fail_mat(:)), ...
        'n5a_mean_uc_mbps',    mean(cg_uc_mat(:)), ...
        'n5a_vlan_count',      n5a_vlan_count, ...
        'n5b_r_in_ap_bps',     n5b_r_in_ap_bps, ...
        'n5b_r_in_total_bps',  n5b_r_in_total_bps, ...
        'n5b_mean_uc_mbps',    mean(cg_uc_mat(:)), ...
        'n5b_worst_p_fail',    max(cg_p_fail_mat(:)));
end

function p_out = nakagami_m_sc_local(mean_snr_dB, m_vec, snr_thresh_dB, steepness_dB)
    N_q = 120;
    u   = linspace(-16.0, 4.0, N_q);
    du  = 20.0 / (N_q - 1);
    fade_dB = 10.0 .* log10(exp(u));
    p_out   = zeros(size(mean_snr_dB));
    for idx = 1:numel(mean_snr_dB)
        m = m_vec(idx);
        w = exp(m .* u - exp(u) - gammaln(m)) .* du;
        w = w ./ sum(w);
        inst_snr = mean_snr_dB(idx) + fade_dB - 10.0 * log10(m);
        p_inst   = 1.0 ./ (1.0 + exp((inst_snr - snr_thresh_dB) ./ steepness_dB));
        p_out(idx) = sum(p_inst .* w);
    end
end
