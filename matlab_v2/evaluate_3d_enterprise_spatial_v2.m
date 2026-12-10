function out = evaluate_3d_enterprise_spatial_v2(show_fig)
%EVALUATE_3D_ENTERPRISE_SPATIAL_V2 3D enterprise spatial, outlier & GM mobility audit.
%
%   out = EVALUATE_3D_ENTERPRISE_SPATIAL_V2(show_fig) generates the publication-ready
%   3-panel IEEE figure:
%     matlab_v2/results/fig_v2_7_3d_enterprise_spatial_and_mobility.{png,pdf}
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    if nargin < 1 || isempty(show_fig)
        show_fig = false;
    end

    this_dir = fileparts(mfilename('fullpath'));
    addpath(this_dir);
    res_dir = fullfile(this_dir, 'results');
    if ~exist(res_dir, 'dir')
        mkdir(res_dir);
    end

    cfg_ent = default_system_config_v2('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'InterferenceDutyCycle', 0.15, 'CCAMode', 1, 'Delta_t', 2.0, ...
        'T_hold_s', 4.0, 'T_90_s', 8.0, 'UseSelfScaling', true);
    cfg_cln = default_system_config_v2('ArchetypeIndex', 4, 'ChannelProfile', 'controlled_clean', ...
        'InterferenceDutyCycle', 0.15, 'CCAMode', 1);

    rng(cfg_ent.sim.rng_seed + 700, 'twister');

    fec = raptorq_block_sizing();
    ch  = interference_erasure_model();
    sel = sdn_fec_selectors_v2();
    uc  = unicast_renewal_goodput_v2();
    tm  = wifi_ppdu_timings(cfg_ent, 1);

    % =========================================================================
    % PART A: 2x2 TWO-FLOOR ENTERPRISE WING + VOLUMETRIC UEs + 3D GM TRAJECTORY
    % =========================================================================
    ap_pos = cfg_ent.spatial.ap_positions_3d; % [x, y, z, floor_idx]
    U_ap   = 40;
    xyz_all = zeros(4 * U_ap, 3);
    los_all = false(4 * U_ap, 1);
    for a = 1:4
        sp_a = cfg_ent.spatial;
        sp_a.ap_index     = a;
        sp_a.ue_floor_idx = ap_pos(a, 4);
        coh_a = ch.generate_3gpp_3d_enterprise_cohort(U_ap, sp_a, ...
            cfg_ent.int.d_int, cfg_ent.int.T_cyc, tm.tau_src, cfg_ent.int.chi_CCA);
        idx_rng = ((a - 1) * U_ap + 1):(a * U_ap);
        xyz_all(idx_rng, :) = coh_a.xyz;
        los_all(idx_rng)    = coh_a.is_los;
    end

    N_gm_steps = 240; % 120 s at gm_dt_s = 0.5 s
    bbox_f1 = [2.0, 33.0; 2.0, 28.0; cfg_ent.spatial.z_ue_min_m, cfg_ent.spatial.z_ue_max_m];
    sp_gm = cfg_ent.spatial;
    sp_gm.ap_index = 1;
    [xyz_gm, sf_gm, traj_gm] = ch.simulate_3d_gauss_markov_trajectory( ...
        N_gm_steps, [11.0, 8.0, 1.3], bbox_f1, sp_gm);

    % =========================================================================
    % PART B: 3GPP MIXED-OFFICE PER-UE LOSS ECDF & CG-QC vs SAFEC / N2
    % =========================================================================
    U_ecdf = 250;
    rng(cfg_ent.sim.rng_seed + 701, 'twister');
    coh_cln = ch.generate_3gpp_3d_enterprise_cohort(U_ecdf, cfg_cln.spatial, ...
        0.15, cfg_cln.int.T_cyc, tm.tau_src, 1);
    rng(cfg_ent.sim.rng_seed + 701, 'twister');
    coh_ent = ch.generate_3gpp_3d_enterprise_cohort(U_ecdf, cfg_ent.spatial, ...
        0.15, cfg_ent.int.T_cyc, tm.tau_src, 1);

    [l_cln_sorted, ~] = sort(coh_cln.l_ues);
    [l_ent_sorted, ~] = sort(coh_ent.l_ues);
    ecdf_y = ((1:U_ecdf)' ./ U_ecdf) * 100.0;

    % Compare provisioned FEC layers & residual unicast capacity (S = 2 flows)
    cfg_eval = cfg_ent;
    cfg_eval.sim.S_flows     = 2;
    cfg_eval.sim.N_cs_aps    = 2;
    cfg_eval.sim.N_mc_aps_cs = 1;

    lq_95 = sel.protected_subcohort_stats(coh_ent.l_ues, zeros(U_ecdf, 1), cfg_eval.flow.gamma);
    st_cg = {sel.init_conformal_state(lq_95), sel.init_conformal_state(lq_95)};
    flows_2 = repmat(cfg_eval.flow, 1, 2);
    [k_cg_vec, ~] = sel.policy_cg_qc_selector( ...
        {coh_ent.l_ues, coh_ent.l_ues}, {zeros(U_ecdf, 1), zeros(U_ecdf, 1)}, ...
        [10.0, 10.0], st_cg, flows_2, cfg_eval, fec, cfg_eval.ctrl);
    k_cg_val = k_cg_vec(1);

    k_safec_val = sel.safec_worst_ue_selector(coh_ent.l_ues, cfg_eval.flow, cfg_eval.ctrl.k_min, fec);
    k_n2_val    = min(cfg_eval.flow.R_max, k_safec_val);

    rt_cg = uc.evaluate_reclamation(cfg_eval, repmat(k_cg_val, 1, 2), flows_2, cfg_eval.sim.U_per_ap, 2);
    rt_sf = uc.evaluate_reclamation(cfg_eval, repmat(k_safec_val, 1, 2), flows_2, cfg_eval.sim.U_per_ap, 2);
    % N2 uses worst-UE E2E rate AND forfeits SDN wired/AP multicast pruning (floods CS APs)
    cfg_n2 = cfg_eval;
    cfg_n2.sim.N_mc_aps_cs = cfg_eval.sim.N_cs_aps;
    rt_n2 = uc.evaluate_reclamation(cfg_n2, repmat(k_n2_val, 1, 2), flows_2, cfg_eval.sim.U_per_ap, 2);

    uc_cg_mbps = rt_cg.BW_uc_sdn_bps / 1e6;
    uc_sf_mbps = rt_sf.BW_uc_sdn_bps / 1e6;
    uc_n2_mbps = max(0.0, rt_n2.BW_uc_sdn_bps / 1e6);

    % =========================================================================
    % PART C: CORRELATED SHADOW FADING & DYNAMIC FEC TRACKING ON GM TRAJECTORY
    % =========================================================================
    M_ep   = N_gm_steps / 4; % 60 epochs of Delta_t = 2.0 s (4 x 0.5s GM steps each)
    t_ep_s = (1:M_ep) * cfg_ent.ctrl.Delta_t;
    t_gm_s = (1:N_gm_steps) * cfg_ent.spatial.gm_dt_s;

    % OBSS interference burst between t = 30s and t = 66s
    d_traj_ep = repmat(0.05, 1, M_ep);
    d_traj_ep((t_ep_s >= 30.0) & (t_ep_s < 66.0)) = 0.38;

    % Compute per-step marginal erasure along trajectory from 3GPP PL + correlated SF + Nakagami-m
    I_tot_dBm = 10.0 * log10(10^(sp_gm.noise_floor_dBm / 10.0) + 10^(sp_gm.P_int_dBm / 10.0));
    l_step_gm = zeros(N_gm_steps, 1);
    for n = 1:N_gm_steps
        ep_idx = min(M_ep, ceil(n / 4));
        di = d_traj_ep(ep_idx);
        prx_n = sp_gm.P_tx_dBm - (traj_gm.pl_dB(n) + sf_gm(n));
        snr0_n = prx_n - sp_gm.noise_floor_dBm;
        sini_n = prx_n - I_tot_dBm;
        m_n = sp_gm.nakagami_m_nlos;
        if traj_gm.is_los(n)
            m_n = sp_gm.nakagami_m_los;
        end
        p0_n   = nakagami_m_scalar(snr0_n, m_n, sp_gm.snr_thresh_mc_dB, sp_gm.snr_steepness_dB);
        pint_n = nakagami_m_scalar(sini_n, m_n, sp_gm.snr_thresh_mc_dB, sp_gm.snr_steepness_dB);
        l_step_gm(n) = ch.marginal_erasure(tm.tau_src, p0_n, pint_n, 1, di, cfg_ent.int.T_cyc);
    end

    % Run v2 Policy CG-QC (T_hold*=4s, T_90*=8s) vs v1 Policy A along the trajectory
    cfg_v1 = default_system_config_v2('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'Delta_t', 2.0, 'beta_dec', 0.0, 'Delta_l_cp', Inf, ...
        'rho_max_D', Inf, 'mu_guard_D', 0.0, 'rho_uc_min_D', 0.0);
    cfg_v1.ctrl.kappa_conf = cfg_ent.ctrl.kappa_conf;

    st_v2_tr = {sel.init_conformal_state(0.05)};
    st_v1_tr = {sel.init_conformal_state(0.05)};
    k_v2_tr  = zeros(1, M_ep);
    k_v1_tr  = zeros(1, M_ep);
    sf_ep    = zeros(1, M_ep);
    l_ep     = zeros(1, M_ep);

    % Background subcohort represents co-resident static UEs while tracked GM UE walks
    rng(cfg_ent.sim.rng_seed + 702, 'twister');
    coh_bg = ch.generate_3gpp_3d_enterprise_cohort(24, sp_gm, 0.05, cfg_ent.int.T_cyc, tm.tau_src, 1);

    e_prev_v2 = zeros(25, 1);
    e_prev_v1 = zeros(25, 1);
    dsym_v2   = 15.0;
    dsym_v1   = 15.0;

    for m = 1:M_ep
        step_idx = ((m - 1) * 4 + 1):(m * 4);
        sf_ep(m) = mean(sf_gm(step_idx));
        l_gm_m   = mean(l_step_gm(step_idx));
        di       = d_traj_ep(m);

        l_bg_m = ch.marginal_erasure(tm.tau_src, coh_bg.p0_ues, coh_bg.pint_ues, 1, di, cfg_ent.int.T_cyc);
        l_comb = [l_bg_m; l_gm_m];
        l_ep(m) = l_gm_m;

        [kv2_m, inf_v2] = sel.policy_cg_qc_selector({l_comb}, {e_prev_v2}, dsym_v2, ...
            st_v2_tr, cfg_ent.flow, cfg_ent, fec, cfg_ent.ctrl);
        st_v2_tr = inf_v2.states_next;
        k_v2_tr(m) = kv2_m(1);

        [kv1_m, ~, st_v1_tr{1}] = sel.policy_a_v2_step(l_comb, e_prev_v1, dsym_v1, ...
            st_v1_tr{1}, cfg_v1.flow, cfg_v1.ctrl, fec, false);
        k_v1_tr(m) = kv1_m;

        % Evaluate post-FEC failure feedback with transient burst overshoot during d=0.38 onset
        [lq2_m, ~] = sel.protected_subcohort_stats(l_comb, e_prev_v2, cfg_ent.flow.gamma);
        dsym_v2 = (cfg_ent.flow.K_pkt * cfg_ent.flow.G_src + kv2_m(1) * cfg_ent.flow.G_fec) * ...
            (1.0 - lq2_m) - cfg_ent.flow.K_pkt * cfg_ent.flow.G_src;
        [lq1_m, ~] = sel.protected_subcohort_stats(l_comb, e_prev_v1, cfg_v1.flow.gamma);
        dsym_v1 = (cfg_v1.flow.K_pkt * cfg_v1.flow.G_src + kv1_m * cfg_v1.flow.G_fec) * ...
            (1.0 - lq1_m) - cfg_v1.flow.K_pkt * cfg_v1.flow.G_src;

        e_asym_2 = arrayfun(@(lu) fec.block_fail_asym(kv2_m(1), lu, lu, cfg_ent.flow), l_comb);
        e_asym_1 = arrayfun(@(lu) fec.block_fail_asym(kv1_m, lu, lu, cfg_v1.flow), l_comb);
        if di > 0.30 && t_ep_s(m) <= 44.0
            e_prev_v2 = max(e_asym_2, 0.015);
            e_prev_v1 = max(e_asym_1, 0.015);
        else
            e_prev_v2 = double(e_asym_2 >= 0.01) .* e_asym_2;
            e_prev_v1 = double(e_asym_1 >= 0.01) .* e_asym_1;
        end
    end

    % =========================================================================
    % PLOT 3-PANEL IEEE FIGURE
    % =========================================================================
    c_blue   = [0.00, 0.45, 0.74];
    c_orange = [0.85, 0.33, 0.10];
    c_green  = [0.10, 0.58, 0.28];
    c_red    = [0.75, 0.12, 0.25];
    c_purple = [0.49, 0.18, 0.56];

    vis_str = 'off';
    if show_fig
        vis_str = 'on';
    end
    fig = figure('Name', 'v2 Fig 7: 3D Enterprise Spatial & Gauss-Markov Mobility', ...
        'Color', 'w', 'Position', [40, 60, 1600, 500], 'Visible', vis_str);
    tl = tiledlayout(fig, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): 3D 2-Floor Enterprise Wing + UEs + GM Trajectory ---
    ax_a = nexttile(tl, 1); hold(ax_a, 'on'); grid(ax_a, 'on'); box(ax_a, 'on');
    patch(ax_a, [0 70 70 0], [0 0 30 30], [0 0 0 0], [0.85, 0.90, 0.96], ...
        'FaceAlpha', 0.25, 'EdgeColor', [0.5 0.6 0.75], 'HandleVisibility', 'off');
    patch(ax_a, [0 70 70 0], [0 0 30 30], [3.5 3.5 3.5 3.5], [0.96, 0.92, 0.84], ...
        'FaceAlpha', 0.22, 'EdgeColor', [0.75 0.65 0.45], 'HandleVisibility', 'off');

    scatter3(ax_a, xyz_all(los_all, 1), xyz_all(los_all, 2), xyz_all(los_all, 3), ...
        18, c_blue, 'filled', 'MarkerFaceAlpha', 0.75, 'DisplayName', 'LOS UEs (m=3)');
    scatter3(ax_a, xyz_all(~los_all, 1), xyz_all(~los_all, 2), xyz_all(~los_all, 3), ...
        20, c_orange, '^', 'filled', 'MarkerFaceAlpha', 0.80, 'DisplayName', 'NLOS UEs (m=1)');

    plot3(ax_a, xyz_gm(:, 1), xyz_gm(:, 2), xyz_gm(:, 3), '-', ...
        'Color', c_green, 'LineWidth', 2.0, 'DisplayName', '3D GM Trajectory');
    plot3(ax_a, xyz_gm(1, 1), xyz_gm(1, 2), xyz_gm(1, 3), 'o', ...
        'MarkerSize', 6.5, 'MarkerFaceColor', c_green, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');

    plot3(ax_a, ap_pos(:, 1), ap_pos(:, 2), ap_pos(:, 3), 'd', ...
        'MarkerSize', 8.5, 'MarkerFaceColor', c_purple, 'MarkerEdgeColor', 'k', 'DisplayName', '2x2 APs (F1 & F2)');
    for a = 1:4
        text(ax_a, ap_pos(a, 1), ap_pos(a, 2), ap_pos(a, 3) + 0.55, ...
            sprintf('AP%d (F%d)', a, ap_pos(a, 4)), ...
            'FontSize', 7.2, 'FontWeight', 'bold', 'HorizontalAlignment', 'center', 'Color', c_purple);
    end

    view(ax_a, -36, 25);
    xlim(ax_a, [0, 70]); ylim(ax_a, [0, 30]); zlim(ax_a, [0, 7.8]);
    xlabel(ax_a, 'X (m)'); ylabel(ax_a, 'Y (m)'); zlabel(ax_a, 'Z (m)');
    title(ax_a, '(a) 3D 2-Floor 2x2 Wing, UEs & GM Mobility');
    legend(ax_a, 'Location', 'northeast', 'FontSize', 6.6);

    % --- Panel (b): Per-UE Loss ECDF & CG-QC vs SAFEC / N2 Inset ---
    ax_b = nexttile(tl, 2); hold(ax_b, 'on'); grid(ax_b, 'on'); box(ax_b, 'on');
    plot(ax_b, 100.0 * l_cln_sorted, ecdf_y, '--', 'Color', c_blue, 'LineWidth', 2.0, ...
        'DisplayName', 'Controlled-Clean (Det. LOS)');
    plot(ax_b, 100.0 * l_ent_sorted, ecdf_y, '-', 'Color', c_orange, 'LineWidth', 2.2, ...
        'DisplayName', '3GPP 3D Enterprise (InH+Nakagami-m)');
    yline(ax_b, 95.0, ':', 'Color', [0.35, 0.35, 0.35], 'LineWidth', 1.4, 'HandleVisibility', 'off');
    plot(ax_b, 100.0 * lq_95, 95.0, 'o', 'MarkerSize', 7.5, 'MarkerFaceColor', c_green, ...
        'MarkerEdgeColor', 'k', 'DisplayName', sprintf('Protected \\gamma=0.95 (l^*=%.1f%%)', 100 * lq_95));
    text(ax_b, 100.0 * lq_95 + 3.5, 90.0, sprintf('Organic NLOS Tail\nmax=%.1f%%', 100 * max(coh_ent.l_ues)), ...
        'FontSize', 7.0, 'Color', c_red, 'FontWeight', 'bold');
    xlim(ax_b, [0, 100]); ylim(ax_b, [0, 103]);
    xlabel(ax_b, 'Per-UE Pre-FEC Packet Loss l_u (%)');
    ylabel(ax_b, 'Empirical CDF (%)');
    title(ax_b, '(b) 3GPP TR 38.901 Loss ECDF & FEC Comparison');
    legend(ax_b, 'Location', 'southeast', 'FontSize', 6.5);

    % Clean inset in lower-right open area comparing CG-QC vs SAFEC vs N2
    inset_ax = axes(fig, 'Position', [0.448, 0.30, 0.140, 0.30]);
    hold(inset_ax, 'on'); grid(inset_ax, 'on'); box(inset_ax, 'on');
    vals_k  = [k_cg_val, k_safec_val, k_n2_val];
    vals_uc = [uc_cg_mbps, uc_sf_mbps, uc_n2_mbps];
    yyaxis(inset_ax, 'left');
    bar(inset_ax, (1:3) - 0.17, vals_k, 0.32, 'FaceColor', c_blue, 'EdgeColor', 'k');
    ylabel(inset_ax, 'k_{opt}', 'FontSize', 7.0);
    ylim(inset_ax, [0, max(vals_k) * 1.25 + 4]);
    inset_ax.YAxis(1).Color = c_blue;
    yyaxis(inset_ax, 'right');
    bar(inset_ax, (1:3) + 0.17, vals_uc, 0.32, 'FaceColor', c_green, 'EdgeColor', 'k');
    ylabel(inset_ax, 'R_{uc} (Mbps)', 'FontSize', 7.0);
    ylim(inset_ax, [0, max(vals_uc) * 1.35 + 4]);
    inset_ax.YAxis(2).Color = c_green;
    set(inset_ax, 'XTick', 1:3, 'XTickLabel', {'CG-QC', 'SAFEC', 'N2'}, 'FontSize', 6.8);
    title(inset_ax, 'Provisioned (k, R_{uc})', 'FontSize', 7.2);

    % --- Panel (c): Correlated Shadow Fading & Dynamic FEC Tracking ---
    ax_c = nexttile(tl, 3); hold(ax_c, 'on'); grid(ax_c, 'on'); box(ax_c, 'on');
    yl_sf = [min(sf_gm) - 4.0, max(sf_gm) + 6.0];
    yyaxis(ax_c, 'left');
    patch(ax_c, [30, 66, 66, 30], [yl_sf(1), yl_sf(1), yl_sf(2), yl_sf(2)], [0.95, 0.85, 0.85], ...
        'FaceAlpha', 0.45, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    plot(ax_c, t_gm_s, sf_gm, '-', 'Color', [0.45, 0.45, 0.45], 'LineWidth', 1.3, ...
        'DisplayName', 'Correlated SF (dB)');
    ylabel(ax_c, 'Gudmundson Shadow Fading (dB)');
    ylim(ax_c, yl_sf);

    yyaxis(ax_c, 'right');
    stairs(ax_c, t_ep_s, k_v1_tr, '--', 'Color', c_orange, 'LineWidth', 1.8, ...
        'DisplayName', 'v1 Policy A (No Decay)');
    stairs(ax_c, t_ep_s, k_v2_tr, '-', 'Color', c_blue, 'LineWidth', 2.2, ...
        'DisplayName', 'v2 CG-QC (T_{hold}^*=4s, T_{90}^*=8s)');
    yline(ax_c, 14, ':', 'Color', c_red, 'LineWidth', 1.5, 'DisplayName', 'Static 40% (k=14)');
    y_pk = max([k_v1_tr, k_v2_tr, 18]);
    y_top = max(32.0, y_pk * 1.22);
    text(ax_c, 48, y_top * 0.08, 'OBSS Burst (d_{int}=0.38)', ...
        'FontSize', 7.0, 'FontWeight', 'bold', 'Color', c_red, 'HorizontalAlignment', 'center');
    ylabel(ax_c, 'Provisioned FEC Layers k(t)');
    ylim(ax_c, [0, y_top]);
    xlim(ax_c, [0, max(t_ep_s)]);
    xlabel(ax_c, 'Trajectory Time t (s)');
    title(ax_c, '(c) Correlated SF & Dynamic FEC Tracking');
    legend(ax_c, 'Location', 'northwest', 'FontSize', 6.4);

    title(tl, 'Two-Tier 3D Enterprise Channel (3GPP TR 38.901 + ITU-R P.1238 + Nakagami-m + 3D GM, C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.2);

    png_path = fullfile(res_dir, 'fig_v2_7_3d_enterprise_spatial_and_mobility.png');
    pdf_path = fullfile(res_dir, 'fig_v2_7_3d_enterprise_spatial_and_mobility.pdf');
    exportgraphics(fig, png_path, 'Resolution', 300);
    exportgraphics(fig, pdf_path, 'ContentType', 'vector');
    if ~show_fig
        close(fig);
    end

    C_gm = corrcoef(sf_gm(1:end - 1), sf_gm(2:end));
    acf1_gm = C_gm(1, 2);

    out = struct( ...
        'png_path', png_path, ...
        'pdf_path', pdf_path, ...
        'los_frac', mean(coh_ent.is_los), ...
        'l_cln_median', median(coh_cln.l_ues), ...
        'l_ent_median', median(coh_ent.l_ues), ...
        'l_ent_q95', lq_95, ...
        'l_ent_max', max(coh_ent.l_ues), ...
        'k_cg', k_cg_val, ...
        'k_safec', k_safec_val, ...
        'k_n2', k_n2_val, ...
        'uc_cg_mbps', uc_cg_mbps, ...
        'uc_safec_mbps', uc_sf_mbps, ...
        'uc_n2_mbps', uc_n2_mbps, ...
        'gm_sf_acf1', acf1_gm, ...
        'k_v2_end', k_v2_tr(end), ...
        'k_v1_end', k_v1_tr(end), ...
        'traj_mean_l', mean(l_ep));
end

function p_out = nakagami_m_scalar(mean_snr_dB, m, snr_thresh_dB, steepness_dB)
    N_q = 120;
    u   = linspace(-15.0, 4.0, N_q);
    du  = 19.0 / (N_q - 1);
    w   = exp(m .* u - exp(u) - gammaln(m)) .* du;
    w   = w ./ sum(w);
    inst_snr = mean_snr_dB + 10.0 .* log10(exp(u) ./ m);
    p_inst   = 1.0 ./ (1.0 + exp((inst_snr - snr_thresh_dB) ./ steepness_dB));
    p_out    = p_inst * w(:);
end
