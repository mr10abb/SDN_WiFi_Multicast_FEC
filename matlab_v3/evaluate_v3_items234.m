function out = evaluate_v3_items234(show_fig)
%EVALUATE_V3_ITEMS234 v3 Items 2, 3, and 4 evaluation & IEEE 2x2 figure (C_cal = 0).
%
%   out = EVALUATE_V3_ITEMS234(show_fig) evaluates:
%     - Item 2: VBR variable-size ADU blocking (Naive Max-Pad vs RFC 6681 VZP vs Chunk+Pack)
%     - Item 3: IEEE 802.11a/n/ac/ax adaptive (MCS, N_ss) MIMO & reclaimed unicast capacity
%     - Item 4: Systematic pass-through vs full-block buffering ADU latency (Digital Twin)
%   and exports:
%     - matlab_v3/results/v3_item2_vbr_blocking.csv
%     - matlab_v3/results/v3_item3_wifi_standards_mimo.csv
%     - matlab_v3/results/v3_item4_coalescing_latency.csv
%     - matlab_v3/results/fig_v3_4_vbr_wifistandards_latency.{png,pdf}
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    if nargin < 1 || isempty(show_fig)
        show_fig = false;
    end

    this_dir  = fileparts(mfilename('fullpath'));
    addpath(this_dir);
    res_dir   = fullfile(this_dir, 'results');
    brain_dir = '/home/mr14aco/.gemini/antigravity/brain/358bcdd0-da13-4ad2-aff6-3884f1fb0d41';
    if ~exist(res_dir, 'dir'),   mkdir(res_dir);   end
    if ~exist(brain_dir, 'dir'), mkdir(brain_dir); end

    vsl = vbr_wifi_standards_latency_v3();
    ch  = interference_erasure_model();
    fec = raptorq_block_sizing();
    sel = sdn_fec_selectors_v2();
    uc  = unicast_renewal_goodput_v2();

    % Okabe-Ito colorblind-safe IEEE palette
    pal = struct( ...
        'blue',   [0.00, 0.45, 0.70], ...
        'orange', [0.84, 0.37, 0.00], ...
        'green',  [0.00, 0.62, 0.45], ...
        'purple', [0.80, 0.47, 0.65], ...
        'amber',  [0.90, 0.62, 0.00], ...
        'sky',    [0.34, 0.71, 0.91], ...
        'black',  [0.15, 0.15, 0.15], ...
        'red',    [0.75, 0.12, 0.20]);

    vis_str = 'off';
    if show_fig, vis_str = 'on'; end

    % =========================================================================
    % PART 1 (ITEM 2): VBR BLOCKING SWEEP (Pi_VBR = 1..6)
    % =========================================================================
    fprintf('[1/3] Evaluating Item 2: VBR ADU Blocking (Max-Pad vs VZP vs Chunk+Pack)...\n');
    cfg_vbr = default_system_config_v3('InterferenceDutyCycle', 0.12, 'CCAMode', 1);
    pi_targets = [1.0, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0, 6.0];
    n_pi       = numel(pi_targets);
    K_adu_vbr  = 50;
    L_I_B      = 1400;
    S_sym_vbr  = 200;
    T_blk_vbr  = 0.20;
    l_vbr      = 0.08;
    eps_vbr    = 1e-3;

    pi_act    = zeros(n_pi, 1); Lp_vec    = zeros(n_pi, 1);
    K_sym_vec = zeros(n_pi, 1); mpk_vec   = zeros(n_pi, 1);
    r_adu_vec = zeros(n_pi, 1); r_sym_vec = zeros(n_pi, 1);
    rho_pad   = zeros(n_pi, 1); rho_vzp   = zeros(n_pi, 1); rho_chk = zeros(n_pi, 1);
    repB_pad  = zeros(n_pi, 1); repB_vzp  = zeros(n_pi, 1); repB_chk = zeros(n_pi, 1);
    sav_pad   = zeros(n_pi, 1); sav_vzp   = zeros(n_pi, 1);

    for ip = 1:n_pi
        pt = pi_targets(ip);
        if abs(pt - 1.0) < 1e-9
            Lp = L_I_B;
            L_vec = repmat(L_I_B, K_adu_vbr, 1);
        else
            n_I = 6;
            n_P = K_adu_vbr - n_I;
            L_mean_target = L_I_B / pt;
            Lp = max(64, round((K_adu_vbr * L_mean_target - n_I * L_I_B) / n_P));
            L_vec = [repmat(L_I_B, n_I, 1); repmat(Lp, n_P, 1)];
        end
        vr = vsl.evaluate_vbr_blocking(L_vec, S_sym_vbr, l_vbr, eps_vbr, T_blk_vbr, cfg_vbr);
        pi_act(ip)    = vr.pi_vbr;
        Lp_vec(ip)    = Lp;
        K_sym_vec(ip) = vr.K_sym;
        mpk_vec(ip)   = vr.m_pack;
        r_adu_vec(ip) = vr.r_adu;
        r_sym_vec(ip) = vr.r_sym;
        rho_pad(ip)   = 100.0 * vr.rho_pad;
        rho_vzp(ip)   = 100.0 * vr.rho_vzp;
        rho_chk(ip)   = 100.0 * vr.rho_chunk;
        repB_pad(ip)  = vr.repair_bytes_pad;
        repB_vzp(ip)  = vr.repair_bytes_vzp;
        repB_chk(ip)  = vr.repair_bytes_chunk;
        sav_pad(ip)   = 100.0 * (1.0 - vr.rho_chunk / vr.rho_pad);
        sav_vzp(ip)   = 100.0 * (1.0 - vr.rho_chunk / vr.rho_vzp);
    end

    T_vbr = table(pi_act, Lp_vec, repmat(K_adu_vbr, n_pi, 1), K_sym_vec, mpk_vec, ...
        r_adu_vec, r_sym_vec, rho_pad, rho_vzp, rho_chk, repB_pad, repB_vzp, repB_chk, sav_pad, sav_vzp, ...
        'VariableNames', {'Pi_VBR', 'L_P_B', 'K_adu', 'K_sym', 'm_pack', 'r_adu', 'r_sym', ...
        'rho_pad_pct', 'rho_vzp_pct', 'rho_chunk_pct', 'repair_bytes_pad', 'repair_bytes_vzp', ...
        'repair_bytes_chunk', 'airtime_saved_vs_pad_pct', 'airtime_saved_vs_vzp_pct'});
    csv_item2 = fullfile(res_dir, 'v3_item2_vbr_blocking.csv');
    writetable(T_vbr, csv_item2);

    % =========================================================================
    % PART 2 (ITEM 3A & 3B): 802.11a/n/ac/ax ADAPTIVE (MCS, N_ss) & MIMO COHORT
    % =========================================================================
    fprintf('[2/3] Evaluating Item 3: 802.11a/n/ac/ax Adaptive (MCS, N_ss) & 60-UE Cohort...\n');
    cfg_mimo = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'NumFlows', 4, 'NumUEsPerAP', 60, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1, 'BlockWindow_s', 0.35);
    cfg_mimo.sim.N_cs_aps    = 2;
    cfg_mimo.sim.N_mc_aps_cs = 1;

    % Item 3A: Distance sweep 2..40 m (indoor LOS <= 10 m, NLOS > 10 m)
    d3d_grid = (2:1:40)';
    n_d      = numel(d3d_grid);
    is_los_d = (d3d_grid <= 10.0);
    sp_st    = cfg_mimo.spatial;
    pl_los_d = sp_st.pl_los(1)  + sp_st.pl_los(2)  .* log10(d3d_grid) + sp_st.pl_los(3)  .* log10(sp_st.f_c_GHz);
    pl_nlos_d= max(pl_los_d, sp_st.pl_nlos(1) + sp_st.pl_nlos(2) .* log10(d3d_grid) + sp_st.pl_nlos(3) .* log10(sp_st.f_c_GHz));
    pl_d_vec = pl_los_d .* is_los_d + pl_nlos_d .* (~is_los_d);
    sinr_d   = (sp_st.P_tx_dBm - pl_d_vec) - sp_st.noise_floor_dBm;

    stds_3a  = {'802.11a', '802.11n_2x2', '802.11ac_2x2', '802.11ax_4x4'};
    reff_3a  = zeros(n_d, numel(stds_3a));
    nss_ax4  = zeros(n_d, 1);
    for is = 1:numel(stds_3a)
        sp_cur = vsl.get_wifi_standard_spec(stds_3a{is});
        u_d = vsl.select_per_ue_unicast_mode(sinr_d, is_los_d, sp_cur, cfg_mimo, 1.0);
        reff_3a(:, is) = u_d.r_eff_full_mbps;
        if is == 4
            nss_ax4 = u_d.nss_star;
        end
    end

    % Item 3B: 4-AP x 24-epoch 3D enterprise cohort (N_UE=60/AP, S=4) across 6 standards
    % Comparing Policy CG-QC vs Oracle Tuned Static (x*%) vs Airtime-Matched Static (x_eq%) vs N4 M2U
    cfg_mimo_4ap = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'NumFlows', 4, 'NumUEsPerAP', 60, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1, ...
        'BlockWindow_s', 0.35, 'Delta_t', 5.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);
    rng(cfg_mimo_4ap.sim.rng_seed + 920, 'twister');
    coh = ch.generate_3gpp_3d_enterprise_cohort(60, cfg_mimo_4ap.spatial, ...
        cfg_mimo_4ap.int.d_int, cfg_mimo_4ap.int.T_cyc, 0.9e-3, cfg_mimo_4ap.int.chi_CCA);
    P_rx_coh  = sp_st.P_tx_dBm - (coh.pl_dB + coh.sf_dB);
    sinr_coh  = P_rx_coh - sp_st.noise_floor_dBm;
    I_tot_dBm = 10.0 * log10(10^(sp_st.noise_floor_dBm / 10.0) + 10^(sp_st.P_int_dBm / 10.0));
    sini_coh  = P_rx_coh - I_tot_dBm;

    bgt_base  = uc.airtime_budget(cfg_mimo_4ap, [], [], 0, 0);
    rho_admin = bgt_base.rho_admin;
    fb_et     = uc.compute_event_triggered_fb_airtime(cfg_mimo_4ap, 0.10, 60, 4);
    rho_fb_et = fb_et.rho_fb;
    rho_int   = double(cfg_mimo_4ap.int.chi_CCA) * cfg_mimo_4ap.int.d_int;

    stds_6 = {'802.11a', '802.11n_1x1', '802.11n_2x2', '802.11ac_2x2', '802.11ax_2x2', '802.11ax_4x4'};
    n_std  = numel(stds_6);
    bw_cg   = zeros(n_std, 1);
    bw_star = zeros(n_std, 1);
    bw_eq   = zeros(n_std, 1);
    bw_m2u  = zeros(n_std, 1);
    x_star_pct = zeros(n_std, 1);
    x_eq_pct   = zeros(n_std, 1);
    pf_eq_vec  = zeros(n_std, 1);

    % Table accumulators for CSV export
    row_type = {}; col_std = {}; col_pol = {}; col_mc_r = [];
    col_uc_full = []; col_rfec = []; col_fec_pct = []; col_lprot = [];
    col_rhomc = []; col_rhofb = []; col_rhouc = []; col_bwuc = []; col_wpf = [];

    S_fl = cfg_mimo_4ap.sim.S_flows;
    K_fl = cfg_mimo_4ap.flow.K_pkt;
    Tw_fl = cfg_mimo_4ap.flow.T_w;
    R_src_tot_mbps = S_fl * (K_fl * cfg_mimo_4ap.flow.S_src) / (Tw_fl * 1e6);
    r_grid_3b = 0:max(1, round(0.85 * K_fl));

    for is = 1:n_std
        sps = vsl.get_wifi_standard_spec(stds_6{is});
        par_s = vsl.evaluate_tuned_static_pareto(r_grid_3b, [], cfg_mimo_4ap.flow, cfg_mimo_4ap, sps);

        u_coh = vsl.select_per_ue_unicast_mode(sinr_coh, coh.is_los, sps, cfg_mimo_4ap, 1.0);
        rho_m2u   = sum(R_src_tot_mbps ./ max(1e-3, u_coh.r_eff_full_mbps));
        rho_uc_m2u= max(0.0, 1.0 - rho_int - rho_admin - rho_m2u);
        bw_m2u_is = rho_uc_m2u * mean(par_s.mean_uc_full_ap);

        bw_cg(is)      = par_s.cg_mean_uc_mbps;
        bw_star(is)    = par_s.star_mean_uc_mbps;
        bw_eq(is)      = par_s.eq_mean_uc_mbps;
        bw_m2u(is)     = bw_m2u_is;
        x_star_pct(is) = par_s.alpha_star_pct;
        x_eq_pct(is)   = par_s.alpha_eq_pct;
        pf_eq_vec(is)  = par_s.eq_worst_p_fail;

        mean_uc_4ap = mean(par_s.mean_uc_full_ap);
        lq_mean_4ap = mean(par_s.ap_epoch_l_mat(:));
        pols    = {'Policy_CG_QC', 'Oracle_Tuned_Static_x_star', 'Airtime_Matched_Static_x_eq', 'N4_InAP_M2U'};
        r_vals  = [mean(par_s.cg_r_mat(:)), par_s.r_static_star, par_s.r_static_eq, 0];
        fp_vals = [mean(par_s.cg_alpha_mat(:)), par_s.alpha_star_pct, par_s.alpha_eq_pct, 0.0];
        mc_vals = [100.0 * mean(par_s.cg_rho_mc_mat(:)), par_s.star_mean_rho_mc_pct, par_s.eq_mean_rho_mc_pct, 100.0 * rho_m2u];
        fb_vals = [par_s.cg_rho_fb_pct, 0.0, 0.0, 0.0];
        uc_vals = [100.0 * par_s.cg_mean_uc_mbps / mean_uc_4ap, ...
                   100.0 * par_s.star_mean_uc_mbps / mean_uc_4ap, ...
                   100.0 * par_s.eq_mean_uc_mbps / mean_uc_4ap, ...
                   100.0 * rho_uc_m2u];
        bw_vals = [par_s.cg_mean_uc_mbps, par_s.star_mean_uc_mbps, par_s.eq_mean_uc_mbps, bw_m2u_is];
        pf_vals = [par_s.cg_worst_p_fail, par_s.star_worst_p_fail, par_s.eq_worst_p_fail, 1.0];

        for ipol = 1:4
            row_type{end+1, 1}    = 'standard_comparison'; %#ok<AGROW>
            col_std{end+1, 1}     = sps.name; %#ok<AGROW>
            col_pol{end+1, 1}     = pols{ipol}; %#ok<AGROW>
            col_mc_r(end+1, 1)    = sps.R_phy_mc_default / 1e6; %#ok<AGROW>
            col_uc_full(end+1, 1) = mean_uc_4ap; %#ok<AGROW>
            col_rfec(end+1, 1)    = r_vals(ipol); %#ok<AGROW>
            col_fec_pct(end+1, 1) = fp_vals(ipol); %#ok<AGROW>
            col_lprot(end+1, 1)   = 100.0 * lq_mean_4ap; %#ok<AGROW>
            col_rhomc(end+1, 1)   = mc_vals(ipol); %#ok<AGROW>
            col_rhofb(end+1, 1)   = fb_vals(ipol); %#ok<AGROW>
            col_rhouc(end+1, 1)   = uc_vals(ipol); %#ok<AGROW>
            col_bwuc(end+1, 1)    = bw_vals(ipol); %#ok<AGROW>
            col_wpf(end+1, 1)     = pf_vals(ipol); %#ok<AGROW>
        end
    end

    % Also include fixed multicast rate sensitivity 6..34.4 Mbps on 802.11ax_4x4
    sp_ax4 = vsl.get_wifi_standard_spec('802.11ax_4x4');
    u_ax4  = vsl.select_per_ue_unicast_mode(sinr_coh, coh.is_los, sp_ax4, cfg_mimo_4ap, 1.0);
    mean_ax4_mbps = mean(u_ax4.r_eff_full_mbps);
    mc_rates_sens = [6.0, 8.6, 12.0, 17.2, 19.5, 25.8, 34.4] .* 1e6;
    for ir = 1:numel(mc_rates_sens)
        rmc = mc_rates_sens(ir);
        [ev_r, lq_r, pf_r] = eval_std_multicast(rmc, sp_ax4, cfg_mimo_4ap, ...
            sinr_coh, sini_coh, coh.is_los, rho_int, rho_admin, rho_fb_et, mean_ax4_mbps, ...
            S_fl, K_fl, Tw_fl, vsl, ch, fec, sel);
        row_type{end+1, 1}    = 'mc_rate_sensitivity'; %#ok<AGROW>
        col_std{end+1, 1}     = '802.11ax_4x4'; %#ok<AGROW>
        col_pol{end+1, 1}     = 'Policy_CG_QC'; %#ok<AGROW>
        col_mc_r(end+1, 1)    = rmc / 1e6; %#ok<AGROW>
        col_uc_full(end+1, 1) = mean_ax4_mbps; %#ok<AGROW>
        col_rfec(end+1, 1)    = ev_r.r_cg; %#ok<AGROW>
        col_fec_pct(end+1, 1) = 100.0 * (ev_r.r_cg / K_fl); %#ok<AGROW>
        col_lprot(end+1, 1)   = 100.0 * lq_r; %#ok<AGROW>
        col_rhomc(end+1, 1)   = 100.0 * ev_r.rho_mc_cg; %#ok<AGROW>
        col_rhofb(end+1, 1)   = 100.0 * rho_fb_et; %#ok<AGROW>
        col_rhouc(end+1, 1)   = 100.0 * ev_r.rho_uc_cg; %#ok<AGROW>
        col_bwuc(end+1, 1)    = ev_r.bw_cg_mbps; %#ok<AGROW>
        col_wpf(end+1, 1)     = pf_r; %#ok<AGROW>
    end

    T_mimo = table(string(row_type), string(col_std), string(col_pol), col_mc_r, ...
        col_uc_full, col_rfec, col_fec_pct, col_lprot, col_rhomc, col_rhofb, col_rhouc, col_bwuc, col_wpf, ...
        'VariableNames', {'row_type', 'standard', 'policy', 'mc_rate_mbps', ...
        'mean_uc_full_mbps', 'r_fec_pkts', 'fec_pct', 'l_protected_pct', 'rho_mc_pct', ...
        'rho_fb_pct', 'rho_uc_pct', 'reclaimed_uc_mbps', 'worst_p_fail'});
    csv_item3 = fullfile(res_dir, 'v3_item3_wifi_standards_mimo.csv');
    writetable(T_mimo, csv_item3);

    % =========================================================================
    % PART 3 (ITEM 4): COALESCING LATENCY SWEEP (Digital Twin, T_blk = 25..250 ms)
    % =========================================================================
    fprintf('[3/3] Evaluating Item 4: Systematic Pass-Through vs Full-Block Buffering Latency...\n');
    cfg_lat = default_system_config_v3('InterferenceDutyCycle', 0.12, 'CCAMode', 1);
    dt_svc  = cfg_lat.services(1); % Digital Twin: L_app=128B, lambda=200Hz, D_max=250ms, eps=1e-3
    T_blk_lat = [0.025, 0.050, 0.075, 0.100, 0.125, 0.150, 0.175, 0.200, 0.225, 0.250]';
    tau_wire  = 5e-3;

    lat = vsl.evaluate_coalescing_latency(T_blk_lat, dt_svc.D_max_s, dt_svc.lambda_pkt_hz, ...
        dt_svc.L_app_B, 0.08, dt_svc.eps_blk, tau_wire, cfg_lat);

    T_lat = table(1e3 .* lat.T_blk_s, 1e3 .* repmat(lat.D_max_s, numel(T_blk_lat), 1), ...
        lat.K_eff, lat.r_req, repmat(lat.m_pack, numel(T_blk_lat), 1), ...
        1e3 .* lat.tau_rep_tail_s, 1e3 .* lat.tau_cpu_s, ...
        1e3 .* lat.p50, 1e3 .* lat.mean_delay, 1e3 .* lat.p95, 1e3 .* lat.p99, ...
        1e3 .* lat.nonsys_mean, 1e3 .* lat.nonsys_p95, 1e3 .* lat.nonsys_p99, lat.meets_dmax_p99, ...
        'VariableNames', {'T_blk_ms', 'D_max_ms', 'K_eff', 'r_req', 'm_pack', ...
        'tau_rep_tail_ms', 'tau_cpu_ms', 'sys_p50_ms', 'sys_mean_ms', 'sys_p95_ms', 'sys_p99_ms', ...
        'nonsys_mean_ms', 'nonsys_p95_ms', 'nonsys_p99_ms', 'meets_dmax_p99'});
    csv_item4 = fullfile(res_dir, 'v3_item4_coalescing_latency.csv');
    writetable(T_lat, csv_item4);

    % =========================================================================
    % PLOT 2x2 IEEE PUBLICATION FIGURE
    % =========================================================================
    fig = figure('Name', 'v3 Fig 4: VBR Blocking, 802.11a/n/ac/ax MIMO & Coalescing Latency', ...
        'Color', 'w', 'Position', [40, 40, 1380, 940], 'Visible', vis_str);
    tl = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Item 2 VBR Blocking ---
    ax_a = nexttile(tl, 1); hold(ax_a, 'on'); grid(ax_a, 'on'); box(ax_a, 'on');
    plot(ax_a, pi_act, rho_pad, '--s', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, ...
        'LineWidth', 2.0, 'DisplayName', 'VBR-1: Naive Max-Pad');
    plot(ax_a, pi_act, rho_vzp, '-.^', 'Color', pal.purple, 'MarkerFaceColor', pal.purple, ...
        'LineWidth', 2.0, 'DisplayName', 'VBR-2: RFC 6681 Virtual Zero-Pad');
    plot(ax_a, pi_act, rho_chk, '-o',  'Color', pal.blue,   'MarkerFaceColor', pal.blue, ...
        'LineWidth', 2.3, 'DisplayName', 'VBR-3: Fixed-Symbol Chunk + Pack');
    text(ax_a, 5.95, rho_chk(end) - 1.5, sprintf('-%.0f%% vs Pad\n-%.0f%% vs VZP', sav_pad(end), sav_vzp(end)), ...
        'HorizontalAlignment', 'right', 'VerticalAlignment', 'top', ...
        'FontSize', 7.3, 'FontWeight', 'bold', 'Color', pal.blue);
    xlim(ax_a, [0.9, 6.2]);
    ylim(ax_a, [0, max(rho_pad) * 1.24]);
    xlabel(ax_a, 'VBR Burstiness Ratio \Pi_{VBR} = L_{max} / L_{mean}');
    ylabel(ax_a, 'Multicast Airtime Utilization \rho_{mc} (%)');
    title(ax_a, '(a) Item 2: VBR Blocking (\Pi_{VBR} = 1..6, S_{sym} = 200 B)');
    legend(ax_a, 'Location', 'northeast', 'FontSize', 7.2);

    % --- Panel (b): Item 3A Per-UE Dynamic Unicast vs 3D Distance ---
    ax_b = nexttile(tl, 2); hold(ax_b, 'on'); grid(ax_b, 'on'); box(ax_b, 'on');
    plot(ax_b, d3d_grid, reff_3a(:, 4), '-',  'Color', pal.blue,   'LineWidth', 2.3, 'DisplayName', '802.11ax 4x4 (HE, B=48)');
    plot(ax_b, d3d_grid, reff_3a(:, 3), '--', 'Color', pal.green,  'LineWidth', 2.0, 'DisplayName', '802.11ac 2x2 (VHT, B=32)');
    plot(ax_b, d3d_grid, reff_3a(:, 2), '-.', 'Color', pal.amber,  'LineWidth', 1.9, 'DisplayName', '802.11n 2x2 (HT, B=16)');
    plot(ax_b, d3d_grid, reff_3a(:, 1), ':',  'Color', pal.orange, 'LineWidth', 2.0, 'DisplayName', '802.11a 1x1 (Leg, B=1)');
    xline(ax_b, 10.5, ':', 'Color', pal.black, 'LineWidth', 1.2, 'HandleVisibility', 'off');
    text(ax_b, 6.0, 260, {'LOS', '(N_{ss}=4)'}, 'HorizontalAlignment', 'center', ...
        'FontSize', 7.2, 'FontWeight', 'bold', 'Color', pal.blue);
    i_n2 = find(nss_ax4 == 2, 1, 'first');
    i_n1 = find(nss_ax4 == 1, 1, 'first');
    if ~isempty(i_n2)
        plot(ax_b, d3d_grid(i_n2), reff_3a(i_n2, 4), 'o', 'MarkerSize', 7, ...
            'MarkerFaceColor', pal.sky, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
        text(ax_b, d3d_grid(i_n2) + 1.0, reff_3a(i_n2, 4) + 22, 'Step 4\rightarrow2', ...
            'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.blue);
    end
    if ~isempty(i_n1)
        plot(ax_b, d3d_grid(i_n1), reff_3a(i_n1, 4), 'd', 'MarkerSize', 7, ...
            'MarkerFaceColor', pal.red, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
        text(ax_b, d3d_grid(i_n1) - 1.5, reff_3a(i_n1, 4) + 25, 'Step 2\rightarrow1', ...
            'HorizontalAlignment', 'center', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.red);
    end
    xlim(ax_b, [2, 40]);
    ylim(ax_b, [0, max(reff_3a(:, 4)) * 1.15]);
    xlabel(ax_b, '3D Distance d_{3D} (m) [LOS \leq 10 m, NLOS > 10 m]');
    ylabel(ax_b, 'Achievable Unicast Goodput R_{eff}^{uc} (Mbps)');
    title(ax_b, '(b) Item 3A: Per-UE Adaptive (MCS, N_{ss}) vs. 3D Distance');
    legend(ax_b, 'Location', 'northeast', 'FontSize', 7.1);

    % --- Panel (c): Item 3B Reclaimed Unicast Capacity Across 6 Standards ---
    ax_c = nexttile(tl, 3); hold(ax_c, 'on'); grid(ax_c, 'on'); box(ax_c, 'on');
    bh = bar(ax_c, 1:n_std, [bw_cg, bw_star, bw_eq, bw_m2u], 0.80);
    bh(1).FaceColor = pal.blue;
    bh(2).FaceColor = pal.orange;
    bh(3).FaceColor = pal.sky;
    bh(4).FaceColor = pal.purple;
    for ix = 1:n_std
        text(ax_c, ix - 0.27, bw_cg(ix) + 3.5, sprintf('%.1f', bw_cg(ix)), ...
            'HorizontalAlignment', 'center', 'FontSize', 6.4, 'FontWeight', 'bold', 'Color', pal.blue);
        text(ax_c, ix - 0.07, bw_star(ix) + 3.5, sprintf('%.1f', bw_star(ix)), ...
            'HorizontalAlignment', 'center', 'FontSize', 6.0, 'Color', pal.orange);
    end
    text(ax_c, 2.55, 118.0, sprintf('x_{eq}%% matches airtime ONLY via SLA violation (P_{blk} = %.0f%%..%.0f%% >> 0.1%%)\nN4 In-AP M2U = 0 Mbps across all standards (60x unicast collapse)', ...
        100 * min(pf_eq_vec), 100 * max(pf_eq_vec)), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold', ...
        'BackgroundColor', [1.0, 0.96, 0.96], 'EdgeColor', pal.red, 'Color', pal.red);
    set(ax_c, 'XTick', 1:n_std, 'XTickLabel', {'11a 1x1', '11n 1x1', '11n 2x2', '11ac 2x2', '11ax 2x2', '11ax 4x4'});
    ylim(ax_c, [0, max([bw_cg; bw_eq]) * 1.26]);
    ylabel(ax_c, 'Reclaimed Cohort Unicast Capacity (Mbps)');
    title(ax_c, '(c) Item 3B: Reclaimed Unicast (N_{UE}=60, S=4, 4-AP 3D Enterprise)');
    legend(ax_c, { ...
        'Policy CG-QC (Adaptive MIMO)', ...
        sprintf('Oracle Tuned Static x*%% (%.0f-%.0f%%, SLA\\leq10^{-3})', min(x_star_pct), max(x_star_pct)), ...
        sprintf('Airtime-Matched Static x_{eq}%% (%.0f-%.0f%%, SLA Viol.)', min(x_eq_pct), max(x_eq_pct)), ...
        'N4 In-AP M2U (Unicast Repl.)'}, ...
        'Location', 'northwest', 'FontSize', 6.7);

    % --- Panel (d): Item 4 Coalescing Latency ---
    ax_d = nexttile(tl, 4); hold(ax_d, 'on'); grid(ax_d, 'on'); box(ax_d, 'on');
    t_ms = 1e3 .* lat.T_blk_s;
    plot(ax_d, t_ms, 1e3 .* lat.nonsys_p99,  '--s', 'Color', pal.red,    'MarkerFaceColor', pal.red,    'LineWidth', 1.9, 'DisplayName', 'Non-Sys Full-Block p99');
    plot(ax_d, t_ms, 1e3 .* lat.nonsys_mean, '-.d', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 1.8, 'DisplayName', 'Non-Sys Full-Block Mean');
    plot(ax_d, t_ms, 1e3 .* lat.p99,         '-o',  'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'LineWidth', 2.2, 'DisplayName', 'Systematic Pass-Through p99');
    plot(ax_d, t_ms, 1e3 .* lat.p95,         '-^',  'Color', pal.sky,    'MarkerFaceColor', pal.sky,    'LineWidth', 1.8, 'DisplayName', 'Systematic Pass-Through p95');
    plot(ax_d, t_ms, 1e3 .* lat.mean_delay,  '-v',  'Color', pal.green,  'MarkerFaceColor', pal.green,  'LineWidth', 1.9, 'DisplayName', 'Systematic Mean Delay');
    plot(ax_d, t_ms, 1e3 .* lat.p50,         '-',   'Color', pal.black,  'LineWidth', 2.2, 'DisplayName', 'Systematic p50 (= \tau_{wire} = 5 ms)');
    yline(ax_d, 1e3 * dt_svc.D_max_s, ':', 'Color', pal.red, 'LineWidth', 1.6, 'HandleVisibility', 'off');
    text(ax_d, 26, 254, 'Digital Twin Deadline D_{max} = 250 ms', ...
        'HorizontalAlignment', 'left', 'VerticalAlignment', 'bottom', ...
        'FontSize', 7.3, 'FontWeight', 'bold', 'Color', pal.red);
    xlim(ax_d, [20, 260]);
    ylim(ax_d, [0, 345]);
    xlabel(ax_d, 'Coalescing Block Window T_{blk} (ms)');
    ylabel(ax_d, 'ADU Delivery Latency (ms)');
    title(ax_d, '(d) Item 4: Systematic Pass-Through vs. Full-Block Buffering');
    legend(ax_d, 'Location', 'northwest', 'FontSize', 6.8, 'NumColumns', 2);

    title(tl, 'Version 3 Proposition 8: VBR Blocking, 802.11a/n/ac/ax Adaptive MIMO & Coalescing Latency (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.2);

    fig_base = 'fig_v3_4_vbr_wifistandards_latency';
    exportgraphics(fig, fullfile(res_dir, [fig_base, '.png']), 'Resolution', 300);
    exportgraphics(fig, fullfile(res_dir, [fig_base, '.pdf']), 'ContentType', 'vector');
    copyfile(fullfile(res_dir, [fig_base, '.png']), fullfile(brain_dir, [fig_base, '.png']));
    close(fig);

    out = struct( ...
        'csv_item2', csv_item2, ...
        'csv_item3', csv_item3, ...
        'csv_item4', csv_item4, ...
        'fig_png',   fullfile(res_dir, [fig_base, '.png']), ...
        'fig_pdf',   fullfile(res_dir, [fig_base, '.pdf']), ...
        'bw_cg_mbps',    bw_cg.', ...
        'bw_star_mbps',  bw_star.', ...
        'bw_eq_mbps',    bw_eq.', ...
        'bw_m2u_mbps',   bw_m2u.', ...
        'x_star_pct',    x_star_pct.', ...
        'x_eq_pct',      x_eq_pct.', ...
        'vbr_sav_pad_pi6_pct', sav_pad(end), ...
        'vbr_sav_vzp_pi6_pct', sav_vzp(end), ...
        'lat_p50_250_ms', 1e3 * lat.p50(end), ...
        'lat_mean_250_ms', 1e3 * lat.mean_delay(end), ...
        'lat_p99_250_ms', 1e3 * lat.p99(end), ...
        'lat_nonsys_p99_250_ms', 1e3 * lat.nonsys_p99(end));

    fprintf('=== Items 2, 3 & 4 Complete! 11ax4 CG-QC=%.1f vs Oracle x*(%.1f%%)=%.1f vs Eq x_eq(%.1f%%)=%.1f (SLA fail=%.1f%%) vs M2U=%.1f Mbps ===\n', ...
        bw_cg(end), x_star_pct(end), bw_star(end), x_eq_pct(end), bw_eq(end), 100.0 * pf_eq_vec(end), bw_m2u(end));
end

function [ev, lq, pf_cg] = eval_std_multicast(R_mc_bps, sps, cfg_mimo, sinr_coh, sini_coh, is_los, ...
        rho_int, rho_admin, rho_fb_et, mean_uc_mbps, S_fl, K_fl, Tw_fl, vsl, ch, fec, sel)

    eta_mc  = (R_mc_bps * sps.tau_sym) / sps.n_sd;
    thr_mc  = vsl.gamma_req_from_eta(eta_mc);
    tau_src = vsl.ppdu_duration_std_s(cfg_mimo.flow.S_src / 8.0, R_mc_bps, 1, sps, cfg_mimo, true);
    tau_fec = vsl.ppdu_duration_std_s(cfg_mimo.flow.S_fec / 8.0, R_mc_bps, 1, sps, cfg_mimo, true);
    tau_mac = vsl.compute_std_mc_mac_overhead(max(tau_src, tau_fec), sps, cfg_mimo);

    m_vec = ones(numel(sinr_coh), 1);
    m_vec(is_los) = cfg_mimo.spatial.nakagami_m_los;
    p0   = nakagami_m_local(sinr_coh, m_vec, thr_mc, cfg_mimo.spatial.snr_steepness_dB);
    pint = nakagami_m_local(sini_coh, m_vec, thr_mc, cfg_mimo.spatial.snr_steepness_dB);

    l_ues = ch.marginal_erasure(tau_src, p0, pint, 1, cfg_mimo.int.d_int, cfg_mimo.int.T_cyc);
    lq    = sel.protected_subcohort_stats(l_ues, zeros(numel(l_ues), 1), cfg_mimo.flow.gamma);
    r_cg  = fec.min_repair_exact(lq, lq, cfg_mimo.flow);
    pf_cg = fec.block_fail_asym(r_cg, lq, lq, cfg_mimo.flow);

    rho_src_eff = ch.eff_deduction(tau_src + tau_mac, 1, cfg_mimo.int.d_int, cfg_mimo.int.T_cyc);
    rho_fec_eff = ch.eff_deduction(tau_fec + tau_mac, 1, cfg_mimo.int.d_int, cfg_mimo.int.T_cyc);

    rho_mc_cg = cfg_mimo.sim.N_mc_aps_cs * S_fl * (K_fl * rho_src_eff + r_cg * rho_fec_eff) / Tw_fl;
    rho_uc_cg = max(0.0, 1.0 - rho_int - rho_admin - rho_mc_cg - rho_fb_et);

    ev = struct( ...
        'r_cg',        r_cg, ...
        'rho_mc_cg',   rho_mc_cg, ...
        'rho_uc_cg',   rho_uc_cg, ...
        'bw_cg_mbps',  rho_uc_cg * mean_uc_mbps);
end

function p_out = nakagami_m_local(mean_snr_dB, m_vec, snr_thresh_dB, steepness_dB)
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
