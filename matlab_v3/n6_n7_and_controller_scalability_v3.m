function mod_sc = n6_n7_and_controller_scalability_v3()
%N6_N7_AND_CONTROLLER_SCALABILITY_V3 v3 N6 (NORM/Hybrid-NACK), N7 (802.11aa GCR) & O(1)-UE controller benchmark (C_cal = 0).
%
%   mod_sc = N6_N7_AND_CONTROLLER_SCALABILITY_V3() returns struct of function handles:
%     mod_sc.evaluate_n6_arq_baselines(N_ue_vec, l_loss, K_eff, L_app_B, T_blk, std_spec, sinr_cohort, is_los, cfg_v3)
%     mod_sc.evaluate_n7_80211aa_gcr(N_ue_vec, l_loss, beta_corr, K_eff, L_app_B, T_blk, N_ur_vec, cfg_v3)
%     mod_sc.benchmark_controller_compute_scalability(A_ap_vec, U_per_ap_vec, S_flows, L_max, cfg_v3)
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    mod_sc = struct();
    mod_sc.evaluate_n6_arq_baselines               = @evaluate_n6_arq_baselines;
    mod_sc.evaluate_n7_80211aa_gcr                 = @evaluate_n7_80211aa_gcr;
    mod_sc.benchmark_controller_compute_scalability = @benchmark_controller_compute_scalability;
end

% =============================================================================
% 1. N6 (RFC 5740 NORM & HYBRID RAW MULTICAST + SELECTIVE UNICAST NACK-ARQ)
% =============================================================================
function res = evaluate_n6_arq_baselines(N_ue_vec, l_loss, K_eff, L_app_B, T_blk, std_spec, sinr_cohort, is_los, cfg_v3)
    if nargin < 9 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
            'NumFlows', 4, 'BlockWindow_s', 0.35, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1);
    end
    vsl = vbr_wifi_standards_latency_v3();
    ch  = interference_erasure_model();
    fec = raptorq_block_sizing();
    sel = sdn_fec_selectors_v2();
    uc  = unicast_renewal_goodput_v2();

    if nargin < 6 || isempty(std_spec)
        std_spec = vsl.get_wifi_standard_spec('802.11ax_4x4');
    end
    if nargin < 3 || isempty(K_eff)
        K_eff = cfg_v3.flow.K_pkt;
    end
    if nargin < 4 || isempty(L_app_B)
        L_app_B = round(cfg_v3.flow.S_src / 8.0);
    end
    if nargin < 5 || isempty(T_blk)
        T_blk = cfg_v3.flow.T_w;
    end

    N_vec = round(double(N_ue_vec(:)));
    N_max = max(N_vec);
    S_fl  = cfg_v3.sim.S_flows;
    d_int = cfg_v3.int.d_int;
    T_cyc = cfg_v3.int.T_cyc;
    chi   = cfg_v3.int.chi_CCA;

    if nargin < 7 || isempty(sinr_cohort)
        prev_rng = rng();
        rng(cfg_v3.sim.rng_seed + 980, 'twister');
        coh = ch.generate_3gpp_3d_enterprise_cohort(N_max, cfg_v3.spatial, d_int, T_cyc, 0.9e-3, chi);
        rng(prev_rng);
        P_rx        = cfg_v3.spatial.P_tx_dBm - (coh.pl_dB + coh.sf_dB);
        sinr_cohort = P_rx - cfg_v3.spatial.noise_floor_dBm;
        is_los      = coh.is_los;
    elseif nargin < 8 || isempty(is_los)
        is_los = (sinr_cohort >= 30.0);
    end
    sinr_cohort = double(sinr_cohort(:));
    is_los      = logical(is_los(:));
    if numel(sinr_cohort) < N_max
        rep_f = ceil(N_max / numel(sinr_cohort));
        sinr_cohort = repmat(sinr_cohort, rep_f, 1);
        is_los      = repmat(is_los, rep_f, 1);
    end

    % Per-UE adaptive MIMO unicast goodput
    uc_modes = vsl.select_per_ue_unicast_mode(sinr_cohort(1:N_max), is_los(1:N_max), std_spec, cfg_v3, 1.0);
    r_eff_ues_bps = uc_modes.r_eff_full_mbps .* 1e6;
    mean_uc_mbps  = mean(uc_modes.r_eff_full_mbps);

    % Multicast PPDU & MAC overhead
    tau_mc_ppdu = vsl.ppdu_duration_std_s(L_app_B, std_spec.R_phy_mc_default, 1, std_spec, cfg_v3, true);
    tau_mac_mc  = vsl.compute_std_mc_mac_overhead(tau_mc_ppdu, std_spec, cfg_v3);
    tau_mc_eff  = ch.eff_deduction(tau_mc_ppdu + tau_mac_mc, chi, d_int, T_cyc);
    rho_src_mc  = S_fl * (K_eff * tau_mc_eff) / T_blk;

    % Beacon admin + Interference + Event-Triggered Feedback (O(1) via K_target=30)
    bgt0      = uc.airtime_budget(cfg_v3, [], [], 0, 0);
    rho_admin = bgt0.rho_admin;
    rho_int   = double(chi) * d_int;
    w         = cfg_v3.wifi;

    % Single uplink NACK frame cycle (48 B UDP NACK + SIFS + ACK + DIFS + backoff)
    tm_ref      = wifi_ppdu_timings(cfg_v3, 1);
    L_nack_mpdu = 48 * 8 + w.L_oh_l3l4_udp + w.L_oh_mac_qos;
    n_sym_nack  = ceil((w.S_srv + L_nack_mpdu + w.S_tail) / (cfg_v3.fb.R_phy_fb * 4e-6));
    tau_nack_p  = w.tau_pre_HT + 4e-6 * n_sym_nack + w.tau_ext;
    tau_nack_u  = ch.eff_idle_wait(w.tau_DIFS, chi, d_int, T_cyc) + 0.5 * w.CW_min * w.sigma ...
                + ch.eff_deduction(tau_nack_p + w.tau_SIFS + tm_ref.tau_ACK, chi, d_int, T_cyc);

    % Selective unicast top-up packet duration per UE (scaled from Renewal-Reward A-MPDU)
    % Small NACK burst (K_eff*l pkts) has smaller batching efficiency than full B_ampdu
    L_uc_pkt_bits = L_app_B * 8.0;
    tau_uc_pkt_u  = L_uc_pkt_bits ./ max(1e6, r_eff_ues_bps);

    % SDN CG-QC baseline repair count for target l_loss
    fl_tmp = cfg_v3.flow;
    fl_tmp.K_pkt = K_eff;
    fl_tmp.T_w   = T_blk;
    r_cg = fec.min_repair_exact(l_loss, l_loss, fl_tmp);
    rho_mc_cg = S_fl * ((K_eff + r_cg) * tau_mc_eff) / T_blk;

    nN = numel(N_vec);
    rho_cg_vec      = zeros(nN, 1);
    rho_n6a_raw     = zeros(nN, 1);
    rho_n6a_cod     = zeros(nN, 1);
    rho_n6b_vec     = zeros(nN, 1);
    rho_n4_m2u      = zeros(nN, 1);

    bw_cg_mbps      = zeros(nN, 1);
    bw_n6a_raw_mbps = zeros(nN, 1);
    bw_n6a_cod_mbps = zeros(nN, 1);
    bw_n6b_mbps     = zeros(nN, 1);
    bw_n4_m2u_mbps  = zeros(nN, 1);

    coupon_mult_vec = zeros(nN, 1);
    p_miss_any_vec  = zeros(nN, 1);

    R_src_tot_bps = S_fl * K_eff * L_uc_pkt_bits / T_blk;

    for in = 1:nN
        Nu = N_vec(in);
        mean_uc_n = mean(uc_modes.r_eff_full_mbps(1:Nu));

        % 1. Proposed SDN CG-QC (O(1) via K_target = 30 cap)
        fb_mode = struct('protocol', 'event_triggered', 'use_k_target', true, 'K_target_fb', 30);
        fb_res  = uc.compute_event_triggered_fb_airtime(cfg_v3, 0.10, Nu, S_fl, fb_mode);
        rho_fb_cg = fb_res.rho_fb;
        rho_cg_vec(in) = rho_mc_cg + rho_fb_cg;
        rho_uc_cg = max(0.0, 1.0 - rho_int - rho_admin - rho_cg_vec(in));
        bw_cg_mbps(in) = rho_uc_cg * mean_uc_n;

        % 2. N6a-Raw (RFC 5740 NORM raw retransmission coupon-collector)
        p_miss_any = 1.0 - (1.0 - l_loss)^Nu;
        m_vec = 0:12;
        coupon_mult = sum(1.0 - (1.0 - (l_loss .^ m_vec)) .^ Nu);
        coupon_mult_vec(in) = coupon_mult;
        p_miss_any_vec(in)  = p_miss_any;
        % NORM probabilistic NACK suppression caps concurrent responders around ~ln(Nu+1)*2.5
        n_nack_norm = min(Nu, max(1.0, 2.5 * log(Nu + 1.0)));
        rho_nack_norm = S_fl * (p_miss_any * n_nack_norm * tau_nack_u) / T_blk;
        rho_n6a_raw(in) = rho_src_mc * coupon_mult + rho_nack_norm;
        bw_n6a_raw_mbps(in) = max(0.0, 1.0 - rho_int - rho_admin - rho_n6a_raw(in)) * mean_uc_n;

        % 3. N6a-Coded (RFC 5740 NORM coded multicast covering worst of N_UE receivers)
        % Union target eps_blk / Nu across all Nu receivers + reactive NACK round overhead
        fl_norm = fl_tmp;
        fl_norm.eps_blk = fl_tmp.eps_blk / max(1, Nu);
        fl_norm.R_max   = max(64, 2 * K_eff);
        r_norm = fec.min_repair_exact(l_loss, l_loss, fl_norm);
        rho_n6a_cod(in) = S_fl * ((K_eff + r_norm) * tau_mc_eff) / T_blk + rho_nack_norm;
        bw_n6a_cod_mbps(in) = max(0.0, 1.0 - rho_int - rho_admin - rho_n6a_cod(in)) * mean_uc_n;

        % 4. N6b (Hybrid Raw Multicast + Selective Unicast NACK Top-Up per UE)
        p_any_u = 1.0 - (1.0 - l_loss)^K_eff;
        e_exp_u = K_eff * l_loss;
        rho_uc_topup = S_fl * sum(p_any_u * tau_nack_u + e_exp_u .* tau_uc_pkt_u(1:Nu)) / T_blk;
        rho_n6b_vec(in) = rho_src_mc + rho_uc_topup;
        bw_n6b_mbps(in) = max(0.0, 1.0 - rho_int - rho_admin - rho_n6b_vec(in)) * mean_uc_n;

        % 5. N4 802.11aa DMS / In-AP M2U (full unicast replication)
        rho_m2u = sum(R_src_tot_bps ./ max(1e6, r_eff_ues_bps(1:Nu)));
        rho_n4_m2u(in) = rho_m2u;
        bw_n4_m2u_mbps(in) = max(0.0, 1.0 - rho_int - rho_admin - rho_m2u) * mean_uc_n;
    end

    % Find exact crossover N_UE^cross where SDN CG-QC overtakes N6b
    diff_cg_n6b = bw_cg_mbps - bw_n6b_mbps;
    idx_cross = find(diff_cg_n6b > 0, 1, 'first');
    if isempty(idx_cross)
        N_ue_cross = Inf;
    elseif idx_cross == 1
        N_ue_cross = N_vec(1);
    else
        d0 = diff_cg_n6b(idx_cross - 1);
        d1 = diff_cg_n6b(idx_cross);
        frac = -d0 / max(1e-12, d1 - d0);
        N_ue_cross = N_vec(idx_cross - 1) + frac * (N_vec(idx_cross) - N_vec(idx_cross - 1));
    end

    % Unused helper warning guard
    [~, ~] = sel.protected_subcohort_stats(l_loss, 0.0, 0.95);

    res = struct( ...
        'N_ue_vec',        N_vec, ...
        'mean_uc_mbps',    mean_uc_mbps, ...
        'N_ue_cross_n6b',  N_ue_cross, ...
        'coupon_mult',     coupon_mult_vec, ...
        'p_miss_any',      p_miss_any_vec, ...
        'rho_cg',          rho_cg_vec, ...
        'rho_n6a_raw',     rho_n6a_raw, ...
        'rho_n6a_coded',   rho_n6a_cod, ...
        'rho_n6b',         rho_n6b_vec, ...
        'rho_n4_m2u',      rho_n4_m2u, ...
        'bw_cg_mbps',      bw_cg_mbps, ...
        'bw_n6a_raw_mbps', bw_n6a_raw_mbps, ...
        'bw_n6a_coded_mbps', bw_n6a_cod_mbps, ...
        'bw_n6b_mbps',     bw_n6b_mbps, ...
        'bw_n4_m2u_mbps',  bw_n4_m2u_mbps);
end

% =============================================================================
% 2. N7 (IEEE 802.11aa GCR-UR UNSOLICITED RETRIES & GCR-BA POLLING)
% =============================================================================
function res = evaluate_n7_80211aa_gcr(N_ue_vec, l_loss_vec, beta_corr, K_eff, L_app_B, T_blk, N_ur_vec, cfg_v3)
    if nargin < 8 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
            'NumFlows', 4, 'BlockWindow_s', 0.35, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1);
    end
    if nargin < 7 || isempty(N_ur_vec)
        N_ur_vec = [1, 2];
    end
    if nargin < 4 || isempty(K_eff)
        K_eff = cfg_v3.flow.K_pkt;
    end
    if nargin < 5 || isempty(L_app_B)
        L_app_B = round(cfg_v3.flow.S_src / 8.0);
    end
    if nargin < 6 || isempty(T_blk)
        T_blk = cfg_v3.flow.T_w;
    end
    if nargin < 3 || isempty(beta_corr)
        beta_corr = 0.25;
    end

    vsl = vbr_wifi_standards_latency_v3();
    ch  = interference_erasure_model();
    fec = raptorq_block_sizing();
    mc  = multicodec_service_selector_v3();
    uc  = unicast_renewal_goodput_v2();

    std_spec = vsl.get_wifi_standard_spec('802.11ax_4x4');
    S_fl     = cfg_v3.sim.S_flows;
    d_int    = cfg_v3.int.d_int;
    T_cyc    = cfg_v3.int.T_cyc;
    chi      = cfg_v3.int.chi_CCA;
    w        = cfg_v3.wifi;

    tau_mc_ppdu = vsl.ppdu_duration_std_s(L_app_B, std_spec.R_phy_mc_default, 1, std_spec, cfg_v3, true);
    tau_mac_mc  = vsl.compute_std_mc_mac_overhead(tau_mc_ppdu, std_spec, cfg_v3);
    tau_mc_eff  = ch.eff_deduction(tau_mc_ppdu + tau_mac_mc, chi, d_int, T_cyc);
    rho_src_mc  = S_fl * (K_eff * tau_mc_eff) / T_blk;

    % Part A: N7a GCR-UR across l_loss_vec (i.i.d. and Beta-Binomial burst correlation)
    l_vec = double(l_loss_vec(:));
    nL    = numel(l_vec);
    nU    = numel(N_ur_vec);

    n7a_pfail_iid   = zeros(nL, nU);
    n7a_pfail_burst = zeros(nL, nU);
    n7a_rho_mc      = zeros(nL, nU);

    sdn_pfail_rs    = zeros(nL, 1);
    sdn_pfail_rq    = zeros(nL, 1);
    sdn_rho_mc      = zeros(nL, 1);
    sdn_p99_ms      = zeros(nL, 1);
    n6a_p99_ms      = zeros(nL, 1);

    % Latency model parameters (HD/Interactive deadline D_max = 120 ms, T_blk = 80 ms)
    T_lat_s      = 0.080;
    tau_wire_s   = 5e-3;
    tau_grtt_s   = 45e-3;  % RFC 5740 NORM reactive GRTT
    tau_hold_s   = 20e-3;  % RFC 5740 NORM NACK hold-off

    fl_eval = cfg_v3.flow;
    fl_eval.K_pkt = K_eff;
    fl_eval.T_w   = T_blk;
    fl_eval.R_max = max(64, 2 * K_eff);

    for il = 1:nL
        lv = l_vec(il);
        for iu = 1:nU
            nur = N_ur_vec(iu);
            n7a_rho_mc(il, iu) = (1.0 + nur) * rho_src_mc;

            % i.i.d. GCR-UR packet erasure = l^(1 + N_UR)
            p_pkt_iid = lv ^ (1.0 + nur);
            n7a_pfail_iid(il, iu) = 1.0 - (1.0 - p_pkt_iid)^K_eff;

            % Beta-Binomial back-to-back retry burst correlation beta_corr
            if beta_corr <= 0.0
                p_pkt_b = p_pkt_iid;
            else
                kappa = beta_corr / max(1e-9, 1.0 - beta_corr);
                p_pkt_b = 1.0;
                for m = 0:nur
                    p_pkt_b = p_pkt_b * ((lv + m * kappa) / (1.0 + m * kappa));
                end
            end
            n7a_pfail_burst(il, iu) = 1.0 - (1.0 - p_pkt_b)^K_eff;
        end

        % Proactive SDN RS_256 / RQ at same l_loss
        r_sdn = mc.codec_min_repair('RS_256', K_eff, lv, fl_eval.eps_blk, cfg_v3, 0.0);
        sdn_pfail_rs(il) = mc.codec_block_fail('RS_256', K_eff, r_sdn, lv, cfg_v3, 0.0);
        sdn_pfail_rq(il) = mc.codec_block_fail('RQ',     K_eff, r_sdn, lv, cfg_v3, 0.0);
        sdn_rho_mc(il)   = S_fl * ((K_eff + r_sdn) * tau_mc_eff) / T_blk;

        % Delivery p99 tail latency (T_blk = 80 ms): Proactive SDN vs Reactive N6a NORM
        lat_s = vsl.evaluate_coalescing_latency(T_lat_s, 0.120, K_eff / T_lat_s, ...
            L_app_B, lv, fl_eval.eps_blk, tau_wire_s, cfg_v3);
        sdn_p99_ms(il) = 1e3 * lat_s.p99;
        % N6a NORM incurs T_blk + GRTT + NACK hold-off + repair tail
        n6a_p99_ms(il) = 1e3 * (tau_wire_s + T_lat_s + tau_grtt_s + tau_hold_s + lat_s.tau_rep_tail_s);
    end

    % Part B: N7b 802.11aa GCR-BA polling & 1x1 union retransmission across N_ue_vec
    N_vec = round(double(N_ue_vec(:)));
    nN    = numel(N_vec);
    l_ref = l_vec(min(numel(l_vec), max(1, find(l_vec >= 0.08, 1, 'first'))));

    tm_ref = wifi_ppdu_timings(cfg_v3, 1);
    % BAR (24 B) + SIFS + BA (32 B) sequential poll per STA per block burst
    tau_sym_leg = 4e-6;
    tau_BAR = w.tau_pre_leg + tau_sym_leg * ceil((w.S_srv + 24*8 + w.S_tail) / (w.R_ctrl * tau_sym_leg));
    tau_poll_1 = ch.eff_deduction(tau_BAR + w.tau_SIFS + tm_ref.tau_BA + w.tau_SIFS, chi, d_int, T_cyc);
    n_txop_polls = max(1, ceil(K_eff / 16)); % 1 BAR/BA poll round per 16-pkt multicast burst

    bgt0 = uc.airtime_budget(cfg_v3, [], [], 0, 0);
    rho_avail_base = max(0.0, 1.0 - double(chi) * d_int - bgt0.rho_admin);

    n7b_rho_poll = zeros(nN, 1);
    n7b_rho_tot  = zeros(nN, 1);
    n7b_bw_uc_mbps = zeros(nN, 1);

    % Use representative cohort unicast capacity (802.11ax 4x4)
    prev_rng = rng();
    rng(cfg_v3.sim.rng_seed + 981, 'twister');
    coh = ch.generate_3gpp_3d_enterprise_cohort(max(N_vec), cfg_v3.spatial, d_int, T_cyc, 0.9e-3, chi);
    rng(prev_rng);
    P_rx = cfg_v3.spatial.P_tx_dBm - (coh.pl_dB + coh.sf_dB);
    uc_m = vsl.select_per_ue_unicast_mode(P_rx - cfg_v3.spatial.noise_floor_dBm, coh.is_los, std_spec, cfg_v3, 1.0);

    for in = 1:nN
        Nu = N_vec(in);
        m_vec = 0:12;
        union_mult = sum(1.0 - (1.0 - (l_ref .^ m_vec)) .^ Nu);
        n7b_rho_poll(in)   = S_fl * (Nu * n_txop_polls * tau_poll_1) / T_blk;
        n7b_rho_tot(in)    = rho_src_mc * union_mult + n7b_rho_poll(in);
        rho_uc_rem         = max(0.0, rho_avail_base - n7b_rho_tot(in));
        n7b_bw_uc_mbps(in) = rho_uc_rem * mean(uc_m.r_eff_full_mbps(1:Nu));
    end

    [~] = fec.fail_kernel(0.0, 1.0, 2.0);

    res = struct( ...
        'l_loss_vec',       l_vec, ...
        'N_ur_vec',         N_ur_vec, ...
        'n7a_pfail_iid',    n7a_pfail_iid, ...
        'n7a_pfail_burst',  n7a_pfail_burst, ...
        'n7a_rho_mc',       n7a_rho_mc, ...
        'sdn_pfail_rs',     sdn_pfail_rs, ...
        'sdn_pfail_rq',     sdn_pfail_rq, ...
        'sdn_rho_mc',       sdn_rho_mc, ...
        'sdn_p99_ms',       sdn_p99_ms, ...
        'n6a_p99_ms',       n6a_p99_ms, ...
        'N_ue_vec',         N_vec, ...
        'n7b_rho_poll',     n7b_rho_poll, ...
        'n7b_rho_tot',      n7b_rho_tot, ...
        'n7b_bw_uc_mbps',   n7b_bw_uc_mbps);
end

% =============================================================================
% 3. MEASURED TIMED O(1)-UE SDN CONTROLLER COMPUTE SCALABILITY BENCHMARK
% =============================================================================
function bench = benchmark_controller_compute_scalability(A_ap_vec, U_per_ap_vec, S_flows, L_max, cfg_v3)
    if nargin < 1 || isempty(A_ap_vec)
        A_ap_vec = [4, 8, 16, 32, 64, 128, 256];
    end
    if nargin < 2 || isempty(U_per_ap_vec)
        U_per_ap_vec = [4, 10, 25, 50, 100, 150, 200];
    end
    if nargin < 3 || isempty(S_flows)
        S_flows = 16;
    end
    if nargin < 4 || isempty(L_max)
        L_max = 16;
    end
    if nargin < 5 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3('ArchetypeIndex', 4, 'NumFlows', S_flows);
    end

    sdn = sdn_tree_and_tcam_v2();
    sel = sdn_fec_selectors_v2();
    uc  = unicast_renewal_goodput_v2();
    tm  = ieee_topologies_and_mc_v3();

    layer_sz = make_log_spaced_layers(35, L_max);
    C_layers = [0, cumsum(layer_sz)];
    % Precomputed static block-failure table (1 x (L_max+1) x 101 loss bins) for real-time MCKP
    l_bins   = linspace(0.0, 0.40, 101);
    psi_tbl  = build_fast_psi_table(35, C_layers, l_bins);

    n_reps  = 25;
    K_targ  = 30;
    R_max   = 35;

    prev_rng = rng();
    rng(cfg_v3.sim.rng_seed + 990, 'twister');

    % Warm-up JIT once before timing
    warm_tp = tm.get_reference_topology('TIA942_3Tier_Campus');
    run_single_timed_epoch(warm_tp, 50, 4, L_max, K_targ, true, psi_tbl, C_layers, sdn, sel);
    run_single_timed_epoch(warm_tp, 50, 4, L_max, K_targ, false, psi_tbl, C_layers, sdn, sel);

    % -------------------------------------------------------------------------
    % Part A: AP Count Scaling A = 4..256 (S = 16 flows, V = ceil(1.5*A), U/AP=50)
    % -------------------------------------------------------------------------
    nA = numel(A_ap_vec);
    ap_V_vec       = zeros(nA, 1);
    ap_U_tot_vec   = zeros(nA, 1);
    ap_time_k30_ms = zeros(nA, 1);
    ap_time_all_ms = zeros(nA, 1);

    U_per_ap_fixed = 50; % -> U = 6,400 at A = 128
    for ia = 1:nA
        A = A_ap_vec(ia);
        V = ceil(1.5 * A);
        topo_a = build_scalable_campus_graph(V, A, tm);
        ap_V_vec(ia)     = V;
        ap_U_tot_vec(ia) = A * U_per_ap_fixed;

        t_k30 = zeros(n_reps, 1);
        t_all = zeros(n_reps, 1);
        for rep = 1:n_reps
            t0 = tic;
            run_single_timed_epoch(topo_a, U_per_ap_fixed, S_flows, L_max, K_targ, true, psi_tbl, C_layers, sdn, sel);
            t_k30(rep) = toc(t0) * 1e3;

            t1 = tic;
            run_single_timed_epoch(topo_a, U_per_ap_fixed, S_flows, L_max, K_targ, false, psi_tbl, C_layers, sdn, sel);
            t_all(rep) = toc(t1) * 1e3;
        end
        ap_time_k30_ms(ia) = mean(t_k30);
        ap_time_all_ms(ia) = mean(t_all);
    end

    % -------------------------------------------------------------------------
    % Part B: Total UE Scaling U = 200..12,800 at A = 64 APs (S = 16 flows)
    % -------------------------------------------------------------------------
    A_fixed = 64;
    V_fixed = ceil(1.5 * A_fixed); % 96 switches
    topo_64 = build_scalable_campus_graph(V_fixed, A_fixed, tm);
    nU      = numel(U_per_ap_vec);

    ue_total_vec     = zeros(nU, 1);
    ue_time_k30_ms   = zeros(nU, 1);
    ue_time_all_ms   = zeros(nU, 1);
    ue_fb_k30_pct    = zeros(nU, 1);
    ue_fb_all_pct    = zeros(nU, 1);
    ue_tcam_k30      = zeros(nU, 1);
    ue_tcam_all_ex   = zeros(nU, 1);

    for iu = 1:nU
        U_ap = U_per_ap_vec(iu);
        U_tot = A_fixed * U_ap;
        ue_total_vec(iu) = U_tot;

        t_k30 = zeros(n_reps, 1);
        t_all = zeros(n_reps, 1);
        for rep = 1:n_reps
            t0 = tic;
            tc_k30 = run_single_timed_epoch(topo_64, U_ap, S_flows, L_max, K_targ, true, psi_tbl, C_layers, sdn, sel);
            t_k30(rep) = toc(t0) * 1e3;

            t1 = tic;
            tc_all = run_single_timed_epoch(topo_64, U_ap, S_flows, L_max, K_targ, false, psi_tbl, C_layers, sdn, sel);
            t_all(rep) = toc(t1) * 1e3;
        end
        ue_time_k30_ms(iu) = mean(t_k30);
        ue_time_all_ms(iu) = mean(t_all);
        ue_tcam_k30(iu)    = tc_k30;
        ue_tcam_all_ex(iu) = tc_all + S_flows * R_max;

        fb_k30 = uc.compute_event_triggered_fb_airtime(cfg_v3, 0.10, U_ap, S_flows, ...
            struct('protocol', 'event_triggered', 'use_k_target', true, 'K_target_fb', K_targ));
        fb_all = uc.compute_event_triggered_fb_airtime(cfg_v3, 0.10, U_ap, S_flows, ...
            struct('protocol', 'event_triggered', 'use_k_target', false));
        ue_fb_k30_pct(iu) = 100.0 * fb_k30.rho_fb;
        ue_fb_all_pct(iu) = 100.0 * fb_all.rho_fb;
    end

    rng(prev_rng);

    bench = struct( ...
        'A_ap_vec',       A_ap_vec(:), ...
        'ap_V_vec',       ap_V_vec, ...
        'ap_U_tot_vec',   ap_U_tot_vec, ...
        'ap_time_k30_ms', ap_time_k30_ms, ...
        'ap_time_all_ms', ap_time_all_ms, ...
        'U_per_ap_vec',   U_per_ap_vec(:), ...
        'ue_total_vec',   ue_total_vec, ...
        'ue_time_k30_ms', ue_time_k30_ms, ...
        'ue_time_all_ms', ue_time_all_ms, ...
        'ue_fb_k30_pct',  ue_fb_k30_pct, ...
        'ue_fb_all_pct',  ue_fb_all_pct, ...
        'ue_tcam_k30',    ue_tcam_k30, ...
        'ue_tcam_all_ex', ue_tcam_all_ex, ...
        'delta_t_min_ms', cfg_v3.fb.Delta_t_min * 1e3);
end

function psi_tbl = build_fast_psi_table(K_pkt, C_layers, l_bins)
    nL = numel(C_layers);
    nB = numel(l_bins);
    psi_tbl = zeros(nL, nB);
    for il = 1:nL
        r = C_layers(il);
        N_tot = K_pkt + r;
        m = 0:N_tot;
        pf_m = zeros(1, N_tot + 1);
        ok = (m >= K_pkt);
        pf_m(~ok) = 1.0;
        pf_m(ok)  = min(1.0, 10.0 .^ (-2.0 .* (m(ok) - K_pkt + 1.0)));
        for ib = 1:nB
            lv = l_bins(ib);
            if lv <= 0
                psi_tbl(il, ib) = pf_m(end);
            elseif lv >= 1
                psi_tbl(il, ib) = 1.0;
            else
                log_p = gammaln(N_tot + 1) - gammaln(m + 1) - gammaln(N_tot - m + 1) ...
                      + m .* log(1 - lv) + (N_tot - m) .* log(lv);
                pmf = exp(log_p);
                psi_tbl(il, ib) = 1.0 - sum(pmf .* pf_m);
            end
        end
    end
end

function topo = build_scalable_campus_graph(V, A, tm)
    % Deterministic 3-tier campus graph with V switches and A egress AP switches
    n_core = max(2, round(0.12 * V));
    n_dist = max(2, round(0.22 * V));
    n_acc  = V - n_core - n_dist;
    if n_acc < 1
        n_acc = 1;
        V = n_core + n_dist + n_acc;
    end

    c_idx = 1:n_core;
    d_idx = (n_core + 1):(n_core + n_dist);
    a_idx = (n_core + n_dist + 1):V;

    pairs = [];
    caps  = [];
    dists = [];
    for i = 1:(numel(c_idx) - 1)
        pairs = [pairs; c_idx(i), c_idx(i + 1)]; %#ok<AGROW>
        dists = [dists; 0.05]; caps = [caps; 10e9]; %#ok<AGROW>
    end
    for id = 1:numel(d_idx)
        dn = d_idx(id);
        c1 = c_idx(1 + mod(id - 1, numel(c_idx)));
        pairs = [pairs; c1, dn]; %#ok<AGROW>
        dists = [dists; 0.12]; caps = [caps; 10e9]; %#ok<AGROW>
    end
    for ia = 1:numel(a_idx)
        an = a_idx(ia);
        d1 = d_idx(1 + mod(ia - 1, numel(d_idx)));
        pairs = [pairs; d1, an]; %#ok<AGROW>
        dists = [dists; 0.20]; caps = [caps; 1e9]; %#ok<AGROW>
    end

    lat_ms = tm.compute_link_delay_ms(dists, caps, true);
    m = size(pairs, 1);
    edges = [pairs(:, 1), pairs(:, 2), lat_ms, caps, dists; ...
             pairs(:, 2), pairs(:, 1), lat_ms, caps, dists];

    % Assign A APs across access (and distribution if A > numel(a_idx))
    pool = [a_idx, d_idx];
    ap_eg = pool(mod(0:(A - 1), numel(pool)) + 1);

    topo = struct( ...
        'name',             sprintf('Campus_V%d_A%d', V, A), ...
        'num_switches',     V, ...
        'v_src',            1, ...
        'ap_egress_switch', ap_eg, ...
        'edges',            edges, ...
        'undirected_links', m);
end

function worst_tcam = run_single_timed_epoch(topo, U_ap, S_flows, L_max, K_targ, use_k_target, psi_tbl, C_layers, sdn, sel)
    A = numel(topo.ap_egress_switch);
    l_q_mat = zeros(S_flows, A);

    % Step 1: Per-(AP, flow) UE telemetry ingestion & quantile selection
    % K_target=30 controller ingests & processes O(min(U_ap, 30)) reports;
    % All-UE controller ingests, EWMA-filters, & ranks all U_ap reports (O(U_ap)).
    if use_k_target
        n_rep = min(U_ap, K_targ);
        if U_ap > K_targ
            [kw_sub, ~] = sel.wilks_conformal_order_index(n_rep, 0.95, n_rep / U_ap, 0.05);
        else
            kw_sub = max(1, ceil(0.95 * n_rep));
        end
        for s = 1:S_flows
            for a = 1:A
                l_rep = 0.02 + 0.18 * rand(n_rep, 1);
                l_s   = sort(l_rep);
                l_q_mat(s, a) = l_s(kw_sub);
            end
        end
    else
        q_idx = max(1, ceil(0.95 * U_ap));
        for s = 1:S_flows
            for a = 1:A
                l_all  = 0.02 + 0.18 * rand(U_ap, 1);
                l_ewma = 0.65 .* l_all + 0.35 .* (0.02 + 0.18 * rand(U_ap, 1));
                l_s    = sort(l_ewma);
                l_q_mat(s, a) = l_s(q_idx);
            end
        end
    end

    % Step 2: Fast Policy CG-QC selection across A * S pairs
    k_mat = zeros(S_flows, A);
    for s = 1:S_flows
        for a = 1:A
            b_idx = min(size(psi_tbl, 2), max(1, 1 + round(l_q_mat(s, a) / 0.004)));
            k_sel = find(psi_tbl(:, b_idx) >= 0.999, 1, 'first') - 1;
            if isempty(k_sel)
                k_sel = L_max;
            end
            k_mat(s, a) = k_sel;
        end
    end

    % Step 3: Dijkstra shortest-path tree + post-order layer propagation (once for topology)
    V = topo.num_switches;
    dist = inf(1, V);
    vis  = false(1, V);
    parent_sw = zeros(1, V);
    dist(topo.v_src) = 0.0;
    for step = 1:V
        ud = dist; ud(vis) = Inf;
        [du, u] = min(ud);
        if isinf(du), break; end
        vis(u) = true;
        out_e = find(topo.edges(:, 1) == u);
        for m = 1:numel(out_e)
            v_nb = topo.edges(out_e(m), 2);
            w_uv = topo.edges(out_e(m), 3);
            if dist(u) + w_uv < dist(v_nb)
                dist(v_nb) = dist(u) + w_uv;
                parent_sw(v_nb) = u;
            end
        end
    end

    % Post-order layer propagation across all S flows
    k_max_sw = zeros(S_flows, V);
    for s = 1:S_flows
        for j = 1:A
            cur = topo.ap_egress_switch(j);
            kj  = k_mat(s, j);
            while cur ~= 0
                if kj > k_max_sw(s, cur)
                    k_max_sw(s, cur) = kj;
                end
                if cur == topo.v_src, break; end
                cur = parent_sw(cur);
            end
        end
    end

    % Step 4: popcount aligned CIDR prefix compilation vs Exact OF 1.0
    worst_tcam = 0;
    base_lam = uint64(hex2dec('0AFE0100'));
    if use_k_target
        for s = 1:S_flows
            r_rules = sdn.compile_aligned_prefixes(base_lam, max(1, k_max_sw(s, topo.v_src)), L_max, 32);
            worst_tcam = worst_tcam + 1 + numel(r_rules);
        end
    else
        % Uncompressed Exact OF 1.0 requires C_layers(k_max) + 1 exact rules per flow
        for s = 1:S_flows
            worst_tcam = worst_tcam + 1 + C_layers(k_max_sw(s, topo.v_src) + 1);
        end
    end
end
