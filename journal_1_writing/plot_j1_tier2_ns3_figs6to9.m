function out = plot_j1_tier2_ns3_figs6to9()
%PLOT_J1_TIER2_NS3_FIGS6TO9 Render consolidated IEEE NS-3 Figs. 6-9.
%
%   out = PLOT_J1_TIER2_NS3_FIGS6TO9() reads finalized NS-3 v2/v3 CSVs in
%   /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/experiments/results_v{2,3}/,
%   overlays exact C_cal = 0 analytical CTMC baselines in Fig. 6(a), and
%   exports 300-DPI PNG + vector PDF into journal_1_writing/figures/ while
%   mirroring PNG previews to the brain artifact directory.
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    set(0, 'DefaultFigureVisible', 'off');

    this_dir  = fileparts(mfilename('fullpath'));
    repo_dir  = fileparts(this_dir);
    v3_dir    = fullfile(repo_dir, 'ns-3', 'experiments', 'results_v3');
    v2_dir    = fullfile(repo_dir, 'ns-3', 'experiments', 'results_v2');
    v2_mat    = fullfile(repo_dir, 'matlab_v2');
    fig_dir   = fullfile(this_dir, 'figures');
    brain_dir = '/home/mr14aco/.gemini/antigravity/brain/358bcdd0-da13-4ad2-aff6-3884f1fb0d41';

    if ~exist(fig_dir, 'dir'),   mkdir(fig_dir);   end
    if ~exist(brain_dir, 'dir'), mkdir(brain_dir); end

    % Colorblind-safe Okabe-Ito IEEE palette matching plot_j1_tier1_matlab_figs3to5.m
    pal = struct( ...
        'blue',   [0.00, 0.45, 0.70], ...
        'orange', [0.84, 0.37, 0.00], ...
        'green',  [0.00, 0.62, 0.45], ...
        'purple', [0.80, 0.47, 0.65], ...
        'amber',  [0.90, 0.62, 0.00], ...
        'sky',    [0.34, 0.71, 0.91], ...
        'red',    [0.75, 0.12, 0.20], ...
        'black',  [0.15, 0.15, 0.15], ...
        'gray',   [0.55, 0.55, 0.55]);

    f6_base = 'fig_j1_6_ns3_zerocal_wmm_coalescing_optionb';
    f7_base = 'fig_j1_7_ns3_3d_enterprise_pareto_n2plus_mimo';
    f8_base = 'fig_j1_8_ns3_transients_roaming_subsampling';
    f9_base = 'fig_j1_9_ns3_spacing_tcam_churn_pareto';

    rmse_1a = render_fig6(v2_dir, v3_dir, v2_mat, fig_dir, brain_dir, f6_base, pal);
    render_fig7(v2_dir, v3_dir, fig_dir, brain_dir, f7_base, pal);
    render_fig8(v2_dir, fig_dir, brain_dir, f8_base, pal);
    render_fig9(v2_dir, fig_dir, brain_dir, f9_base, pal);

    out = struct( ...
        'fig6_png', fullfile(fig_dir, [f6_base, '.png']), ...
        'fig6_pdf', fullfile(fig_dir, [f6_base, '.pdf']), ...
        'fig7_png', fullfile(fig_dir, [f7_base, '.png']), ...
        'fig7_pdf', fullfile(fig_dir, [f7_base, '.pdf']), ...
        'fig8_png', fullfile(fig_dir, [f8_base, '.png']), ...
        'fig8_pdf', fullfile(fig_dir, [f8_base, '.pdf']), ...
        'fig9_png', fullfile(fig_dir, [f9_base, '.png']), ...
        'fig9_pdf', fullfile(fig_dir, [f9_base, '.pdf']), ...
        'exp1a_zero_cal_rmse_mbps', rmse_1a);
end

% =========================================================================
% FIGURE 6: ZERO-CAL CTMC, WMM AC_VI PACING, VBR-3 COALESCING & OPTION B
% =========================================================================
function rmse_cca1 = render_fig6(v2_dir, v3_dir, v2_mat, fig_dir, brain_dir, fig_base, pal)
    t1a = readtable(fullfile(v2_dir, 'exp_v2_1a_obss_vs_ctmc.csv'), 'TextType', 'string');
    t1b = readtable(fullfile(v2_dir, 'exp_v2_1b_pacing_wmm_mcs.csv'), 'TextType', 'string');
    t3a = readtable(fullfile(v3_dir, 'exp_v3_a_optionb_coalescing_passthrough.csv'), 'TextType', 'string');

    % Read-only analytical C_cal = 0 curves from matlab_v2
    addpath(v2_mat);
    ch  = interference_erasure_model();
    fec = raptorq_block_sizing();
    uc  = unicast_renewal_goodput_v2();
    cfg_an = default_system_config_v2('ArchetypeIndex', 4, 'NumFlows', 1, 'CCAMode', 1);
    cfg_an.flow.r_static   = 14;
    cfg_an.sim.N_cs_aps    = 1;
    cfg_an.sim.N_mc_aps_cs = 1;
    tm_an = wifi_ppdu_timings(cfg_an, 1);

    d_an = linspace(0.0, 0.60, 25);
    bw_an_cca1 = zeros(size(d_an));
    bw_an_cca0 = zeros(size(d_an));
    for ii = 1:numel(d_an)
        di = d_an(ii);
        cfg_1 = cfg_an; cfg_1.int.d_int = di; cfg_1.int.chi_CCA = 1;
        l1 = ch.marginal_erasure(tm_an.tau_src, cfg_1.int.p_mc_clean, cfg_1.int.p_mc_int, 1, di, cfg_1.int.T_cyc);
        k1 = min(cfg_1.flow.R_max, fec.min_repair_exact(max(0.03, l1), max(0.03, l1), cfg_1.flow));
        r1 = uc.evaluate_reclamation(cfg_1, k1, cfg_1.flow, 10, 1);
        bw_an_cca1(ii) = r1.BW_uc_sdn_bps / 1e6;

        cfg_0 = cfg_an; cfg_0.int.d_int = di; cfg_0.int.chi_CCA = 0;
        l0 = ch.marginal_erasure(tm_an.tau_src, cfg_0.int.p_mc_clean, cfg_0.int.p_mc_int, 0, di, cfg_0.int.T_cyc);
        k0 = min(cfg_0.flow.R_max, fec.min_repair_exact(max(0.03, l0), max(0.03, l0), cfg_0.flow));
        r0 = uc.evaluate_reclamation(cfg_0, k0, cfg_0.flow, 10, 1);
        bw_an_cca0(ii) = r0.BW_uc_sdn_bps / 1e6;
    end
    rmpath(v2_mat);

    fig = new_ieee_figure('Fig. 6: Zero-Cal CTMC, WMM Pacing, VBR-3 & Option B', [0.3, 0.3, 9.6, 6.2]);
    tl  = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Zero-Cal Analytical vs. NS-3 CTMC ---
    ax_a = nexttile(tl, 1);
    style_axes(ax_a);
    ctmc_rows = t1a(t1a.rf_mode == "ctmc", :);
    [d_c1, y_c1, ci_c1] = extract_series(ctmc_rows, (ctmc_rows.scheme == "CG_QC") & (ctmc_rows.cca_mode == 1), 'd_int', 'unicastGoodputMbps');
    [d_c0, y_c0, ci_c0] = extract_series(ctmc_rows, (ctmc_rows.scheme == "CG_QC") & (ctmc_rows.cca_mode == 0), 'd_int', 'unicastGoodputMbps');
    [d_n1, y_n1, ci_n1] = extract_series(ctmc_rows, (ctmc_rows.scheme == "NonSDN_N1_Static40") & (ctmc_rows.cca_mode == 1), 'd_int', 'unicastGoodputMbps');
    [d_n0, y_n0, ci_n0] = extract_series(ctmc_rows, (ctmc_rows.scheme == "NonSDN_N1_Static40") & (ctmc_rows.cca_mode == 0), 'd_int', 'unicastGoodputMbps');

    plot(ax_a, 100 * d_an, bw_an_cca1, '-',  'Color', pal.blue, 'LineWidth', 1.7, 'DisplayName', 'Analytic C_{cal}=0 (CCA=1)');
    plot(ax_a, 100 * d_an, bw_an_cca0, '--', 'Color', pal.sky,  'LineWidth', 1.7, 'DisplayName', 'Analytic C_{cal}=0 (CCA=0)');
    errorbar(ax_a, 100 * d_c1, y_c1, ci_c1, 'o', 'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'MarkerSize', 5.2, 'LineWidth', 1.4, 'DisplayName', 'NS-3 CG-QC (CCA=1)');
    errorbar(ax_a, 100 * d_c0, y_c0, ci_c0, 's', 'Color', pal.sky,    'MarkerFaceColor', 'w',        'MarkerSize', 5.2, 'LineWidth', 1.4, 'DisplayName', 'NS-3 CG-QC (CCA=0)');
    errorbar(ax_a, 100 * d_n1, y_n1, ci_n1, ':^','Color', pal.orange, 'MarkerFaceColor', pal.orange, 'MarkerSize', 5.0, 'LineWidth', 1.4, 'DisplayName', 'NS-3 N1 Static40 (CCA=1)');
    errorbar(ax_a, 100 * d_n0, y_n0, ci_n0, ':d','Color', pal.amber,  'MarkerFaceColor', 'w',        'MarkerSize', 5.0, 'LineWidth', 1.4, 'DisplayName', 'NS-3 N1 Static40 (CCA=0)');

    an_at_ns3 = interp1(d_an, bw_an_cca1, d_c1);
    rmse_cca1 = sqrt(mean((an_at_ns3 - y_c1).^2));

    text(ax_a, 58, 44.5, sprintf('Zero-Cal (C_{cal}=0)\nRMSE = %.2f Mbps', rmse_cca1), ...
        'HorizontalAlignment', 'right', 'VerticalAlignment', 'top', ...
        'FontSize', 6.9, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);

    xlim(ax_a, [-2, 62]);
    ylim(ax_a, [0, 48]);
    xlabel(ax_a, 'CTMC Interference Duty Cycle d_{int} (%)', 'FontSize', 8.5);
    ylabel(ax_a, 'Residual Unicast Goodput (Mbps)', 'FontSize', 8.5);
    title(ax_a, '(a) Zero-Cal Analytical vs. NS-3 CTMC', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_a, 'Location', 'southwest', 'FontSize', 6.3, 'NumColumns', 2, 'Box', 'on');

    % --- Panel (b): Causal Interleaved Pacing & WMM AC_VI Delay Reduction ---
    ax_b = nexttile(tl, 2);
    style_axes(ax_b);
    cfg_1b = ["Pacing_Causal_WMM_VI", "Pacing_FrontLoaded_WMM_VI", "Pacing_Causal_WMM_BE"];
    lbl_1b = {'Causal AC_{VI}', 'Front-Load AC_{VI}', 'Causal AC_{BE}'};
    adu_1b = zeros(1, 3);
    pf_1b  = zeros(1, 3);
    for ii = 1:3
        rw = t1b(t1b.config_name == cfg_1b(ii), :);
        adu_1b(ii) = rw.mean_multicastMeanAduDelayMs(1);
        pf_1b(ii)  = 100.0 * rw.mean_protectedCohortPostFecFail(1);
    end
    x_1b = 1:3;

    yyaxis(ax_b, 'left');
    b_del = bar(ax_b, x_1b - 0.18, adu_1b, 0.34, 'FaceColor', pal.blue, 'DisplayName', 'Multicast Mean ADU Delay (ms)');
    for ii = 1:3
        text(ax_b, x_1b(ii) - 0.18, adu_1b(ii) + 18, sprintf('%.1f ms', adu_1b(ii)), ...
            'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.blue);
    end
    ylabel(ax_b, 'Multicast Mean ADU Delay (ms)', 'FontSize', 8.5);
    ylim(ax_b, [0, 960]);
    ax_b.YAxis(1).Color = pal.blue;

    yyaxis(ax_b, 'right');
    b_pf = bar(ax_b, x_1b + 0.18, pf_1b, 0.34, 'FaceColor', pal.orange, 'DisplayName', 'Protected Post-FEC Fail (%)');
    for ii = 1:3
        text(ax_b, x_1b(ii) + 0.18, pf_1b(ii) + 0.10, sprintf('%.2f%%', pf_1b(ii)), ...
            'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.orange);
    end
    ylabel(ax_b, 'Protected Post-FEC Fail (%)', 'FontSize', 8.5);
    ylim(ax_b, [0, 4.4]);
    ax_b.YAxis(2).Color = pal.orange;

    red_x = adu_1b(3) / adu_1b(1);
    text(ax_b, 1.45, 3.15, sprintf('WMM AC_{VI} (DSCP 32):\n~%.0fx ADU Delay Reduction\n(796.2 \\rightarrow 27.5 ms)', red_x), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.9, 'FontWeight', 'bold', 'Color', pal.green, ...
        'BackgroundColor', [0.95, 0.99, 0.96], 'EdgeColor', pal.green);

    set(ax_b, 'XTick', x_1b, 'XTickLabel', lbl_1b);
    xlim(ax_b, [0.45, 3.55]);
    title(ax_b, '(b) Causal Pacing & WMM AC_{VI} vs. AC_{BE}', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_b, [b_del, b_pf], {'Mean ADU Delay (ms)', 'Post-FEC Fail (%)'}, ...
        'Location', 'northwest', 'FontSize', 6.6, 'Box', 'on');

    % --- Panel (c): VBR-3 Packet Coalescing & Pass-Through Latency ---
    ax_c = nexttile(tl, 3);
    style_axes(ax_c);
    vbr_sch  = ["VBR1_MaxPad", "VBR3_m1", "VBR3_m2", "VBR3_m4"];
    vbr_lbls = {'VBR-1 MaxPad', 'VBR-3 m=1', 'VBR-3 m=2', 'VBR-3 m=4'};
    v_uc  = zeros(1, 4); v_ci = zeros(1, 4);
    v_in  = zeros(1, 4); v_p50 = zeros(1, 4);
    t_vbr = t3a(t3a.group == "vbr3_coalescing", :);
    for ii = 1:4
        rw = t_vbr(t_vbr.scheme == vbr_sch(ii), :);
        v_uc(ii)  = rw.mean_unicastGoodputMbps(1);
        v_ci(ii)  = rw.ci95_unicastGoodputMbps(1);
        v_in(ii)  = rw.mean_totalWiredIngressMbps(1);
        v_p50(ii) = rw.mean_multicastP50AduDelayMs(1);
    end

    yyaxis(ax_c, 'left');
    b_uc = bar(ax_c, 1:4, v_uc, 0.56, 'FaceColor', pal.blue, 'DisplayName', 'Unicast Goodput (Mbps)');
    errorbar(ax_c, 1:4, v_uc, v_ci, 'k.', 'LineWidth', 1.2, 'HandleVisibility', 'off');
    for ii = 1:4
        text(ax_c, ii, v_uc(ii) + v_ci(ii) + 0.7, sprintf('%.1f', v_uc(ii)), ...
            'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.blue);
    end
    ylabel(ax_c, 'Mean Unicast Goodput (Mbps)', 'FontSize', 8.5);
    ylim(ax_c, [0, 35.5]);
    ax_c.YAxis(1).Color = pal.blue;

    yyaxis(ax_c, 'right');
    p_in  = plot(ax_c, 1:4, v_in,  '-s', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, ...
        'MarkerSize', 5.5, 'LineWidth', 1.7, 'DisplayName', 'Wired Ingress (Mbps)');
    p_p50 = plot(ax_c, 1:4, v_p50, '--d','Color', pal.green,  'MarkerFaceColor', pal.green, ...
        'MarkerSize', 5.2, 'LineWidth', 1.6, 'DisplayName', 'Sys. p50 Delay (ms)');
    ylabel(ax_c, 'Wired Ingress (Mbps) / p50 Delay (ms)', 'FontSize', 8.5);
    ylim(ax_c, [0, 6.2]);
    ax_c.YAxis(2).Color = pal.orange;

    text(ax_c, 2.5, 5.25, sprintf('Sys. Pass-Thru p50 = %.2f ms << T_{blk}=100 ms\nVBR-3 m=4: +%.1f%% Unicast, -%.0f%% Ingress', ...
        mean(v_p50(2:4)), 100 * (v_uc(4) - v_uc(1)) / v_uc(1), 100 * (v_in(1) - v_in(4)) / v_in(1)), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.6, 'FontWeight', 'bold', 'Color', pal.green, ...
        'BackgroundColor', [0.95, 0.99, 0.96], 'EdgeColor', pal.green);

    set(ax_c, 'XTick', 1:4, 'XTickLabel', vbr_lbls, 'XTickLabelRotation', 10);
    xlim(ax_c, [0.4, 4.6]);
    title(ax_c, '(c) VBR-3 Coalescing & Pass-Through p50', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_c, [b_uc, p_in, p_p50], {'Unicast Goodput', 'Wired Ingress', 'Sys. p50 Delay'}, ...
        'Location', 'southwest', 'FontSize', 6.4, 'Box', 'on');

    % --- Panel (d): Live Option B RS_256 <-> RaptorQ Adaptation ---
    ax_d = nexttile(tl, 4);
    style_axes(ax_d);
    ob_sch  = ["OptionB_auto", "OptionB_hard_rs256", "OptionB_hard_rq"];
    ob_lbls = {'Option B Auto', 'Hard RS_{256}', 'Hard RaptorQ'};
    ob_pf   = zeros(1, 3); ob_rul = zeros(1, 3);
    ob_sw   = zeros(1, 3); ob_rs  = zeros(1, 3); ob_rq = zeros(1, 3);
    t_ob = t3a(t3a.group == "optionb_live", :);
    for ii = 1:3
        rw = t_ob(t_ob.scheme == ob_sch(ii), :);
        ob_pf(ii)  = 100.0 * rw.mean_protectedCohortPostFecFail(1);
        ob_rul(ii) = rw.mean_coreMulticastFecRules(1);
        ob_sw(ii)  = rw.mean_codecSwitchCount(1);
        ob_rs(ii)  = rw.mean_rs256BlocksEmitted(1);
        ob_rq(ii)  = rw.mean_rqBlocksEmitted(1);
    end
    x_1d = 1:3;

    yyaxis(ax_d, 'left');
    b_opf = bar(ax_d, x_1d - 0.17, ob_pf, 0.32, 'FaceColor', pal.blue, 'DisplayName', 'Protected Post-FEC Fail (%)');
    for ii = 1:3
        text(ax_d, x_1d(ii) - 0.17, ob_pf(ii) + 0.025, sprintf('%.2f%%', ob_pf(ii)), ...
            'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.blue);
    end
    ylabel(ax_d, 'Protected Post-FEC Fail (%)', 'FontSize', 8.5);
    ylim(ax_d, [0, 1.08]);
    ax_d.YAxis(1).Color = pal.blue;

    yyaxis(ax_d, 'right');
    b_or = bar(ax_d, x_1d + 0.17, ob_rul, 0.32, 'FaceColor', pal.green, 'DisplayName', 'Core MC FEC Rules');
    for ii = 1:3
        text(ax_d, x_1d(ii) + 0.17, ob_rul(ii) + 0.25, sprintf('%.1f', ob_rul(ii)), ...
            'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.green);
    end
    ylabel(ax_d, 'Core Switch MC FEC Rules', 'FontSize', 8.5);
    ylim(ax_d, [0, 10.6]);
    ax_d.YAxis(2).Color = pal.green;

    text(ax_d, 2.0, 7.6, sprintf('Option B Auto: %.0f RS + %.0f RQ Blocks (%.0f Switches)\n\\DeltaTCAM = 0 vs. Fixed Codecs | Unicast = %.1f Mbps', ...
        ob_rs(1), ob_rq(1), ob_sw(1), t_ob.mean_unicastGoodputMbps(1)), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.6, 'FontWeight', 'bold', 'Color', pal.purple, ...
        'BackgroundColor', [0.98, 0.96, 0.99], 'EdgeColor', pal.purple);

    set(ax_d, 'XTick', x_1d, 'XTickLabel', ob_lbls);
    xlim(ax_d, [0.45, 3.55]);
    title(ax_d, '(d) Live Option B RS_{256} \leftrightarrow RaptorQ Switching', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_d, [b_opf, b_or], {'Post-FEC Fail (%)', 'Core MC FEC Rules'}, ...
        'Location', 'north', 'NumColumns', 2, 'FontSize', 6.5, 'Box', 'on');

    save_ieee_figure(fig, fig_dir, brain_dir, fig_base);
    close(fig);
end

% =========================================================================
% FIGURE 7: 3D ENTERPRISE PARETO, T2 STREAM SCALING, CORE PRUNING & MIMO
% =========================================================================
function render_fig7(v2_dir, v3_dir, fig_dir, brain_dir, fig_base, pal)
    t3b = readtable(fullfile(v3_dir, 'exp_v3_b_static_pareto_and_n2plus_t2.csv'), 'TextType', 'string');
    t3c = readtable(fullfile(v3_dir, 'exp_v3_c_multistandard_wifi_mimo.csv'), 'TextType', 'string');
    t4a = readtable(fullfile(v2_dir, 'exp_v2_4a_twofloor_sender_modes_cgqc.csv'), 'TextType', 'string');

    fig = new_ieee_figure('Fig. 7: 3D Enterprise Pareto, T2 Stream Scaling & MIMO', [0.3, 0.3, 9.6, 6.2]);
    tl  = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Non-SDN Static Pareto Frontier vs. Adaptive Operating Points (S=4) ---
    ax_a = nexttile(tl, 1);
    style_axes(ax_a);
    sp_rows = t3b(t3b.group == "static_pareto", :);
    [~, idx_sp] = sort(double(sp_rows.r_static));
    sp_rows = sp_rows(idx_sp, :);
    sp_uc = double(sp_rows.mean_unicastGoodputMbps);
    sp_ci = double(sp_rows.ci95_unicastGoodputMbps);
    sp_pf = max(5e-5, double(sp_rows.mean_protectedCohortPostFecFail));

    patch(ax_a, [68, 134, 134, 68], [2e-5, 2e-5, 1.5e-3, 1.5e-3], ...
        [0.88, 0.97, 0.90], 'FaceAlpha', 0.50, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    errorbar(ax_a, sp_uc, sp_pf, [], [], sp_ci, sp_ci, '-o', ...
        'Color', pal.blue, 'MarkerFaceColor', pal.blue, 'MarkerSize', 4.5, ...
        'LineWidth', 1.6, 'DisplayName', 'Static Pareto (r=0..24)');
    yline(ax_a, 1e-3, ':', 'Color', pal.black, 'LineWidth', 1.4, 'DisplayName', 'SLA Target 10^{-3}');

    t2_s4 = t3b((t3b.group == "t2_stream_scaling") & (t3b.num_flows == 4), :);
    m0 = t2_s4(t2_s4.system == "Mode0_BlackBox_CG_QC", :);
    m1 = t2_s4(t2_s4.system == "Mode1_Cooperative_CG_QC", :);
    n2 = t2_s4(t2_s4.system == "NonSDN_N2Plus_SmartTx", :);
    or = t2_s4(t2_s4.system == "NonSDN_IGMP_Static_Oracle", :);

    plot(ax_a, m0.mean_unicastGoodputMbps(1), max(5e-5, m0.mean_protectedCohortPostFecFail(1)), 'p', ...
        'MarkerSize', 10.5, 'MarkerFaceColor', pal.green, 'MarkerEdgeColor', 'k', 'DisplayName', 'Mode 0 CG-QC (114.9 Mbps)');
    plot(ax_a, m1.mean_unicastGoodputMbps(1), max(5e-5, m1.mean_protectedCohortPostFecFail(1)), '^', ...
        'MarkerSize', 7.5, 'MarkerFaceColor', pal.sky, 'MarkerEdgeColor', 'k', 'DisplayName', 'Mode 1 CG-QC (113.4 Mbps)');
    plot(ax_a, n2.mean_unicastGoodputMbps(1), max(5e-5, n2.mean_protectedCohortPostFecFail(1)), 's', ...
        'MarkerSize', 7.0, 'MarkerFaceColor', pal.purple, 'MarkerEdgeColor', 'k', 'DisplayName', 'N2+ Smart-Tx (99.8 Mbps)');
    plot(ax_a, or.mean_unicastGoodputMbps(1), max(5e-5, or.mean_protectedCohortPostFecFail(1)), 'd', ...
        'MarkerSize', 7.0, 'MarkerFaceColor', pal.orange, 'MarkerEdgeColor', 'k', 'DisplayName', 'Oracle Static r=18 (88.0 Mbps)');

    r21 = sp_rows(sp_rows.r_static == 21, :);
    text(ax_a, r21.mean_unicastGoodputMbps(1), 3.4e-5, 'r=21 (0.0 floor)', ...
        'HorizontalAlignment', 'center', 'FontSize', 6.5, 'Color', pal.blue);
    text(ax_a, m0.mean_unicastGoodputMbps(1) + 1.0, 3.2e-4, ...
        sprintf('CG-QC Outside Static Pareto\n(+%.1f Mbps vs. Oracle)', m0.mean_unicastGoodputMbps(1) - or.mean_unicastGoodputMbps(1)), ...
        'HorizontalAlignment', 'left', 'FontSize', 6.7, 'FontWeight', 'bold', 'Color', pal.green);

    set(ax_a, 'YScale', 'log');
    xlim(ax_a, [69, 134]);
    ylim(ax_a, [2.5e-5, 0.45]);
    xlabel(ax_a, 'Mean Unicast Goodput (Mbps)', 'FontSize', 8.5);
    ylabel(ax_a, 'Protected Post-FEC Fail [Log]', 'FontSize', 8.5);
    title(ax_a, '(a) Static Pareto vs. Adaptive CG-QC (S=4)', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_a, 'Location', 'northwest', 'FontSize', 6.2, 'Box', 'on');

    % --- Panel (b): 2-Floor 3D TIA-942 Stream Scaling (S=1..8) ---
    ax_b = nexttile(tl, 2);
    style_axes(ax_b);
    t2_rows = t3b(t3b.group == "t2_stream_scaling", :);
    sys_b = ["Mode1_Cooperative_CG_QC", "Mode0_BlackBox_CG_QC", "NonSDN_N2Plus_SmartTx", ...
             "Uncapped_PolicyA", "SDN_EdgeOnly_B2", "NonSDN_IGMP_Static_Oracle"];
    lbl_b = {'Mode 1 Coop CG-QC', 'Mode 0 CG-QC', 'N2+ Smart-Tx', ...
             'Uncapped Policy A', 'SDN Edge-Only B2', 'Oracle Static r=18'};
    col_b = {pal.blue, pal.sky, pal.purple, pal.orange, pal.red, pal.green};
    mks_b = {'-o', '--s', '-.^', ':d', '--v', '-.p'};

    for k = 1:6
        [s_k, ug_k, ci_k] = extract_series(t2_rows, t2_rows.system == sys_b(k), 'num_flows', 'unicastGoodputMbps');
        errorbar(ax_b, s_k, ug_k, ci_k, mks_b{k}, 'Color', col_b{k}, 'MarkerFaceColor', col_b{k}, ...
            'MarkerSize', 4.5, 'LineWidth', 1.6, 'DisplayName', lbl_b{k});
    end

    m0_s8 = t2_rows((t2_rows.num_flows == 8) & (t2_rows.system == "Mode0_BlackBox_CG_QC"), :);
    pa_s8 = t2_rows((t2_rows.num_flows == 8) & (t2_rows.system == "Uncapped_PolicyA"), :);
    gain_s8 = 100.0 * (m0_s8.mean_unicastGoodputMbps(1) - pa_s8.mean_unicastGoodputMbps(1)) / pa_s8.mean_unicastGoodputMbps(1);
    text(ax_b, 7.85, 84, sprintf('S=8 Service Floor:\nCG-QC +%.0f%% vs. Policy A\n(64.4 vs. 36.1 Mbps)', gain_s8), ...
        'HorizontalAlignment', 'right', 'FontSize', 6.7, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);

    xlim(ax_b, [0.7, 8.3]);
    ylim(ax_b, [20, 165]);
    set(ax_b, 'XTick', [1, 2, 4, 6, 8]);
    xlabel(ax_b, 'Co-Resident Multicast Streams S', 'FontSize', 8.5);
    ylabel(ax_b, 'Mean Unicast Goodput (Mbps)', 'FontSize', 8.5);
    title(ax_b, '(b) 3D Enterprise Stream Scaling (S=1..8)', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_b, 'Location', 'northeast', 'FontSize', 6.2, 'NumColumns', 2, 'Box', 'on');

    % --- Panel (c): Sender Ingress (v3_b) & Wired Core Pruning (v2_4a) ---
    ax_c = nexttile(tl, 3);
    style_axes(ax_c);
    sys_4a = ["Mode1_Cooperative_CG_QC", "Mode0_BlackBox_CG_QC", "SDN_EdgeOnly", "NonSDN_N2_IGMP_E2E"];
    lbl_4a = {'Mode 1 Core (v2_4a)', 'Mode 0 Core (v2_4a)', 'Edge-Only Core (v2_4a)', 'N2 IGMP Core (v2_4a)'};
    col_4a = {pal.blue, pal.sky, pal.purple, pal.orange};
    mks_4a = {'-o', '--s', '-.d', ':^'};

    yyaxis(ax_c, 'left');
    for k = 1:4
        [s_k, wc_k, ~] = extract_series(t4a, t4a.system == sys_4a(k), 'num_flows', 'totalWiredCoreMbps');
        plot(ax_c, s_k, wc_k, mks_4a{k}, 'Color', col_4a{k}, 'MarkerFaceColor', col_4a{k}, ...
            'MarkerSize', 4.5, 'LineWidth', 1.6, 'DisplayName', lbl_4a{k});
    end
    ylabel(ax_c, '7-Switch MC Wired Core (Mbps)', 'FontSize', 8.5);
    ylim(ax_c, [0, 128]);
    ax_c.YAxis(1).Color = pal.blue;

    yyaxis(ax_c, 'right');
    [s_m1, in_m1, ~] = extract_series(t2_rows, t2_rows.system == "Mode1_Cooperative_CG_QC", 'num_flows', 'totalWiredIngressMbps');
    [s_m0, in_m0, ~] = extract_series(t2_rows, t2_rows.system == "Mode0_BlackBox_CG_QC",    'num_flows', 'totalWiredIngressMbps');
    plot(ax_c, s_m1, in_m1, '-v', 'Color', pal.green, 'MarkerFaceColor', pal.green, 'MarkerSize', 4.5, 'LineWidth', 1.5, 'DisplayName', 'Mode 1 Ingress (v3_b)');
    plot(ax_c, s_m0, in_m0, '--p','Color', pal.red,   'MarkerFaceColor', pal.red,   'MarkerSize', 4.8, 'LineWidth', 1.5, 'DisplayName', 'Mode 0 Ingress (v3_b)');
    ylabel(ax_c, 'Sender MC+FEC Ingress (Mbps)', 'FontSize', 8.5);
    ylim(ax_c, [0, 28]);
    ax_c.YAxis(2).Color = pal.green;

    wc_m1_8 = t4a.mean_totalWiredCoreMbps((t4a.system == "Mode1_Cooperative_CG_QC") & (t4a.num_flows == 8));
    wc_n2_8 = t4a.mean_totalWiredCoreMbps((t4a.system == "NonSDN_N2_IGMP_E2E")      & (t4a.num_flows == 8));
    sav_c   = 100.0 * (wc_n2_8(1) - wc_m1_8(1)) / wc_n2_8(1);
    text(ax_c, 7.85, 5.0, sprintf('S=8 Core Pruning: -%.0f%%\n(%.1f vs. %.1f Mbps N2)', sav_c, wc_m1_8(1), wc_n2_8(1)), ...
        'HorizontalAlignment', 'right', 'FontSize', 6.6, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);

    xlim(ax_c, [0.7, 8.3]);
    set(ax_c, 'XTick', [1, 2, 4, 6, 8]);
    xlabel(ax_c, 'Co-Resident Multicast Streams S', 'FontSize', 8.5);
    title(ax_c, '(c) Sender Ingress & Wired Core Pruning', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_c, 'Location', 'northwest', 'FontSize', 6.0, 'NumColumns', 2, 'Box', 'on');

    % --- Panel (d): Multi-Standard Wi-Fi Evolution (11a 1x1 .. 11ax 4x4) ---
    ax_d = nexttile(tl, 4);
    style_axes(ax_d);
    stds_d = ["11a_1x1", "11n_1x1", "11n_2x2", "11ac_2x2", "11ax_2x2", "11ax_4x4"];
    lbls_d = {'11a 1x1', '11n 1x1', '11n 2x2', '11ac 2x2', '11ax 2x2', '11ax 4x4'};
    sys_d  = ["Proposed_CG_QC", "NonSDN_N2Plus_SmartTx", "NonSDN_IGMP_Static_Oracle"];
    slbl_d = {'Proposed CG-QC', 'N2+ Smart-Tx', 'Oracle Static'};
    cols_d = {pal.blue, pal.purple, pal.orange};

    ug_d = zeros(6, 3); ci_d = zeros(6, 3);
    for is = 1:6
        for ip = 1:3
            rw = t3c((t3c.wifi_standard == stds_d(is)) & (t3c.system == sys_d(ip)), :);
            ug_d(is, ip) = rw.mean_unicastGoodputMbps(1);
            ci_d(is, ip) = rw.ci95_unicastGoodputMbps(1);
        end
    end

    bh_d = bar(ax_d, 1:6, ug_d, 0.78);
    for ip = 1:3
        bh_d(ip).FaceColor = cols_d{ip};
        bh_d(ip).DisplayName = slbl_d{ip};
        errorbar(ax_d, bh_d(ip).XEndPoints, ug_d(:, ip), ci_d(:, ip), 'k.', 'LineWidth', 1.0, 'HandleVisibility', 'off');
    end

    cg_ax4_core = t3c.mean_totalWiredCoreMbps((t3c.wifi_standard == "11ax_4x4") & (t3c.system == "Proposed_CG_QC"));
    or_ax4_core = t3c.mean_totalWiredCoreMbps((t3c.wifi_standard == "11ax_4x4") & (t3c.system == "NonSDN_IGMP_Static_Oracle"));
    core_sav_d  = 100.0 * (or_ax4_core(1) - cg_ax4_core(1)) / or_ax4_core(1);
    text(ax_d, 2.35, 345, sprintf('11a \\rightarrow 11ax 4x4: %.1f \\rightarrow %.1f Mbps\n11ax Core Switch: -%.0f%% (%.0f vs. %.0f Mbps)', ...
        ug_d(1, 1), ug_d(6, 1), core_sav_d, cg_ax4_core(1), or_ax4_core(1)), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.6, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);

    set(ax_d, 'XTick', 1:6, 'XTickLabel', lbls_d, 'XTickLabelRotation', 14);
    ylim(ax_d, [0, 540]);
    ylabel(ax_d, 'Mean Unicast Goodput (Mbps)', 'FontSize', 8.5);
    title(ax_d, '(d) Wi-Fi MIMO Evolution (3D Gauss-Markov)', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_d, 'Location', 'northwest', 'FontSize', 6.6, 'Box', 'on');

    save_ieee_figure(fig, fig_dir, brain_dir, fig_base);
    close(fig);
end

% =========================================================================
% FIGURE 8: POST-BURST DECAY, 3D ROAM HANDOVER & SUB-SAMPLING RESILIENCE
% =========================================================================
function render_fig8(v2_dir, fig_dir, brain_dir, fig_base, pal)
    t5a = readtable(fullfile(v2_dir, 'exp_v2_5a_stepdown_transient_ts.csv'), 'TextType', 'string');
    t5c = readtable(fullfile(v2_dir, 'exp_v2_5c_roam_and_silent_prune_ts.csv'), 'TextType', 'string');
    t6a = readtable(fullfile(v2_dir, 'exp_v2_6a_subsampling_wilks_vs_ecdf.csv'), 'TextType', 'string');

    fig = new_ieee_figure('Fig. 8: Step-Down Decay, Handover & Sub-Sampling', [0.3, 0.3, 10.8, 3.35]);
    tl  = tiledlayout(fig, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Post-Burst Conformal Decay ---
    ax_a = nexttile(tl, 1);
    style_axes(ax_a);
    sch_5a = ["v2_CG_QC_FastDecay_EWMA", "v1_PolicyA_NoDecay_Boxcar30s", "Unguarded_AggressiveDecay"];
    lbl_5a = {'CG-QC FastDecay+EWMA', 'v1 Policy A (Boxcar30s)', 'Unguarded Decay'};
    col_5a = {pal.blue, pal.orange, pal.green};
    lss_5a = {'-', '--', '-.'};

    patch(ax_a, [18, 44, 44, 18], [0, 0, 72, 72], [0.98, 0.90, 0.90], ...
        'FaceAlpha', 0.55, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    for k = 1:3
        sub = t5a(t5a.scheme == sch_5a(k), :);
        [t_k, idx] = sort(double(sub.epoch_sec));
        k_m  = double(sub.mean_k_ij(idx));
        k_ci = double(sub.ci95_k_ij(idx));
        k_ci(isnan(k_ci)) = 0;
        if k == 1
            fill(ax_a, [t_k(:)', fliplr(t_k(:)')], [max(0, k_m - k_ci)', fliplr((k_m + k_ci)')], ...
                col_5a{k}, 'FaceAlpha', 0.16, 'EdgeColor', 'none', 'HandleVisibility', 'off');
        end
        stairs(ax_a, t_k, k_m, 'LineStyle', lss_5a{k}, 'Color', col_5a{k}, ...
            'LineWidth', 1.7, 'DisplayName', lbl_5a{k});
    end
    xline(ax_a, 44, ':', 'Color', pal.red, 'LineWidth', 1.3, 'HandleVisibility', 'off');
    text(ax_a, 31, 66.5, 'OBSS Burst [18,44]s', 'HorizontalAlignment', 'center', ...
        'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.red);
    text(ax_a, 59, 41, sprintf('T_{hold}=4s, T_{90%%}=8s\nCG-QC settles 24.1\\rightarrow11.3\n(v1 stuck @58.9)'), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.5, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);

    xlim(ax_a, [7, 75]);
    ylim(ax_a, [0, 72]);
    xlabel(ax_a, 'Simulation Time t (s)', 'FontSize', 8.5);
    ylabel(ax_a, 'Provisioned FEC Layers k_{ij}(t)', 'FontSize', 8.5);
    title(ax_a, '(a) Post-Burst Conformal Decay', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_a, 'Location', 'northwest', 'FontSize', 6.2, 'Box', 'on');

    % --- Panel (b): 3D Gauss-Markov Roam Handover & Silent-Departure Pruning ---
    ax_b = nexttile(tl, 2);
    style_axes(ax_b);
    roam_rows = t5c(t5c.scenario == "roam_handover", :);
    [t_rm, idx_rm] = sort(double(roam_rows.t_sec));
    k_ap1 = double(roam_rows.mean_k_ap1(idx_rm));
    k_ap2 = double(roam_rows.mean_k_ap2(idx_rm));

    sil_rows = t5c(t5c.scenario == "silent_departure", :);
    [t_s1, w_s1, ~] = extract_series(sil_rows, sil_rows.scheme == "Proposed_SoftStateLease", 't_sec', 'wired_mbps');
    [t_s2, w_s2, ~] = extract_series(sil_rows, sil_rows.scheme == "NonSDN_N2_IGMP_RFC4541", 't_sec', 'wired_mbps');

    yyaxis(ax_b, 'left');
    stairs(ax_b, t_rm, k_ap1, '-',  'Color', pal.blue,   'LineWidth', 1.7, 'DisplayName', 'Roam k_{AP1}(t)');
    stairs(ax_b, t_rm, k_ap2, '--', 'Color', pal.orange, 'LineWidth', 1.7, 'DisplayName', 'Roam k_{AP2}(t)');
    xline(ax_b, 23, ':', 'Color', pal.black, 'LineWidth', 1.2, 'HandleVisibility', 'off');
    text(ax_b, 23.8, 43.5, 'AP1 Pruned', 'FontSize', 6.6, 'FontWeight', 'bold', 'Color', pal.blue);
    ylabel(ax_b, 'Per-AP FEC Layers k_{AP}(t)', 'FontSize', 8.5);
    ylim(ax_b, [0, 50]);
    ax_b.YAxis(1).Color = pal.blue;

    yyaxis(ax_b, 'right');
    plot(ax_b, t_s1, w_s1, '-',  'Color', pal.green, 'LineWidth', 1.7, 'DisplayName', 'Soft-State Wired (17s)');
    plot(ax_b, t_s2, w_s2, '-.', 'Color', pal.red,   'LineWidth', 1.6, 'DisplayName', 'N2 IGMP Wired (260s)');
    xline(ax_b, 31, '-.', 'Color', pal.green, 'LineWidth', 1.2, 'HandleVisibility', 'off');
    text(ax_b, 32.0, 2.2, '17s Lease Expiry', 'FontSize', 6.6, 'FontWeight', 'bold', 'Color', pal.green);
    ylabel(ax_b, 'Silent-Exit Wired MC (Mbps)', 'FontSize', 8.5);
    ylim(ax_b, [-0.5, 22]);
    ax_b.YAxis(2).Color = pal.green;

    xlim(ax_b, [1, 55]);
    xlabel(ax_b, 'Trajectory / Simulation Time t (s)', 'FontSize', 8.5);
    title(ax_b, '(b) Handover & Silent-Exit Pruning', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_b, 'Location', 'northeast', 'FontSize', 6.1, 'Box', 'on');

    % --- Panel (c): 14-Byte ET-UDP Sub-Sampling Resilience ---
    ax_c = nexttile(tl, 3);
    style_axes(ax_c);
    [sp_w, pf_w, ~] = extract_series(t6a, t6a.method == "Proposed_Wilks_Burst_HD", 'sample_prob', 'protectedCohortPostFecFail');
    [sp_r, pf_r, ~] = extract_series(t6a, t6a.method == "Raw_ECDF",                'sample_prob', 'protectedCohortPostFecFail');
    [sp_o, pf_o, ~] = extract_series(t6a, t6a.method == "Wilks_OrderStat_Only",    'sample_prob', 'protectedCohortPostFecFail');
    [~,    cp_w, ~] = extract_series(t6a, t6a.method == "Proposed_Wilks_Burst_HD", 'sample_prob', 'controlPlaneTotalKbps');

    yyaxis(ax_c, 'left');
    semilogy(ax_c, sp_r, max(4e-5, pf_r), '--s', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'MarkerSize', 4.5, 'LineWidth', 1.6, 'DisplayName', 'Raw ECDF Fail');
    semilogy(ax_c, sp_w, max(4e-5, pf_w), '-o',  'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'MarkerSize', 4.8, 'LineWidth', 1.8, 'DisplayName', 'Wilks+Burst+HD Fail');
    semilogy(ax_c, sp_o, max(4e-5, pf_o), '-.^', 'Color', pal.purple, 'MarkerFaceColor', pal.purple, 'MarkerSize', 4.2, 'LineWidth', 1.5, 'DisplayName', 'Wilks Only Fail');
    yline(ax_c, 1e-3, ':', 'Color', pal.black, 'LineWidth', 1.3, 'DisplayName', 'SLA 10^{-3}');
    set(ax_c, 'YScale', 'log');
    ylabel(ax_c, 'Protected Post-FEC Fail [Log]', 'FontSize', 8.5);
    ylim(ax_c, [3e-5, 1.2]);
    ax_c.YAxis(1).Color = pal.blue;

    yyaxis(ax_c, 'right');
    plot(ax_c, sp_w, cp_w, '-d', 'Color', pal.green, 'MarkerFaceColor', pal.green, 'MarkerSize', 4.5, 'LineWidth', 1.6, 'DisplayName', 'Control Plane (Kbps)');
    ylabel(ax_c, 'Control-Plane Traffic (Kbps)', 'FontSize', 8.5);
    ylim(ax_c, [110, 560]);
    ax_c.YAxis(2).Color = pal.green;

    text(ax_c, 0.60, 392, sprintf('20%% Sub-Sample: Wilks = 0.18%% vs. 1.26%% ECDF\nControl Plane: %.0f \\rightarrow %.0f Kbps', cp_w(end), cp_w(1)), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.2, 'FontWeight', 'bold', 'Color', pal.green, ...
        'BackgroundColor', [0.95, 0.99, 0.96], 'EdgeColor', pal.green);

    xlim(ax_c, [0.16, 1.04]);
    set(ax_c, 'XTick', [0.2, 0.4, 0.6, 0.8, 1.0]);
    xlabel(ax_c, 'ET-UDP Sub-Sampling Ratio \pi_{fb}', 'FontSize', 8.5);
    title(ax_c, '(c) 14-B ET-UDP Sub-Sampling Resilience', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_c, 'Location', 'north', 'NumColumns', 2, 'FontSize', 5.8, 'Box', 'on');

    save_ieee_figure(fig, fig_dir, brain_dir, fig_base);
    close(fig);
end

% =========================================================================
% FIGURE 9: FEC LAYER SPACING, TCAM COMPRESSION & FLOWMOD CHURN PARETO
% =========================================================================
function render_fig9(v2_dir, fig_dir, brain_dir, fig_base, pal)
    t7 = readtable(fullfile(v2_dir, 'exp_v2_7_fec_spacing_tcam_pareto.csv'), 'TextType', 'string');
    L_desc = [64, 32, 16, 8, 4];
    L_asc  = [4, 8, 16, 32, 64];

    fig = new_ieee_figure('Fig. 9: FEC Spacing, TCAM Footprint & Churn Pareto', [0.3, 0.3, 8.8, 3.4]);
    tl  = tiledlayout(fig, 1, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Provisioning Mismatch vs. Core Multicast TCAM Footprint ---
    ax_a = nexttile(tl, 1);
    style_axes(ax_a);
    p_keys_a = ["LogSpaced_AlignedCIDR_Hyst2", "Uniform_AlignedCIDR_Hyst2", "Pow2_AlignedCIDR_Hyst2", "Uniform_ExactOF10_Hyst0"];
    p_lbls_a = {'Log-Spaced + CIDR (Hyst=2)', 'Uniform + CIDR (Hyst=2)', 'Power-of-2 + CIDR (Hyst=2)', 'Uniform Exact OF1.0 (Hyst=0)'};
    p_cols_a = {pal.blue, pal.green, pal.amber, pal.orange};
    p_mks_a  = {'-o', '--^', '-.d', ':s'};

    for k = 1:4
        [err_v, rul_v, ~] = extract_ordered_l7(t7, p_keys_a(k), L_desc);
        plot(ax_a, rul_v, err_v, p_mks_a{k}, 'Color', p_cols_a{k}, 'MarkerFaceColor', p_cols_a{k}, ...
            'MarkerSize', 5.2, 'LineWidth', 1.7, 'DisplayName', p_lbls_a{k});
        if k == 1
            r_log16 = rul_v(3); e_log16 = err_v(3);
            r_log8  = rul_v(4); e_log8  = err_v(4);
        elseif k == 4
            r_ex64  = rul_v(1); e_ex64  = err_v(1);
        end
    end

    plot(ax_a, r_log16, e_log16, 'p', 'MarkerSize', 10.5, 'MarkerFaceColor', pal.sky, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    text(ax_a, r_log16 + 4.0, e_log16 + 2.4, sprintf('Log-16 CIDR\n(%.0f rules, %.2f pkts)', r_log16, e_log16), ...
        'FontSize', 6.7, 'FontWeight', 'bold', 'Color', pal.blue);
    text(ax_a, r_log8 + 1.5, e_log8 - 1.1, sprintf('Log-8 (%.0f rules, %.2f pkts)', r_log8, e_log8), ...
        'FontSize', 6.5, 'FontWeight', 'bold', 'Color', pal.blue);
    text(ax_a, r_ex64 - 1.5, e_ex64 + 1.3, sprintf('Exact OF1.0 L=64\n(%.0f rules)', r_ex64), ...
        'HorizontalAlignment', 'right', 'FontSize', 6.6, 'FontWeight', 'bold', 'Color', pal.orange);

    xlim(ax_a, [8, 84]);
    ylim(ax_a, [0, 15.5]);
    xlabel(ax_a, 'Core Switch Multicast FEC Rules (TCAM)', 'FontSize', 8.5);
    ylabel(ax_a, 'Mean Provisioning Mismatch (Pkts / Block)', 'FontSize', 8.5);
    title(ax_a, '(a) FEC Error vs. Core Switch TCAM Footprint', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_a, 'Location', 'northeast', 'FontSize', 6.4, 'Box', 'on');

    % --- Panel (b): OpenFlow FlowMod Churn vs. Layer Count / Hysteresis ---
    ax_b = nexttile(tl, 2);
    style_axes(ax_b);
    p_keys_b = ["LogSpaced_AlignedCIDR_Hyst2", "LogSpaced_AlignedCIDR_Hyst0", ...
                "Uniform_AlignedCIDR_Hyst2", "Uniform_AlignedCIDR_Hyst0", "Uniform_ExactOF10_Hyst0"];
    p_lbls_b = {'Log-Spaced CIDR (Hyst=2)', 'Log-Spaced CIDR (Hyst=0)', ...
                'Uniform CIDR (Hyst=2)', 'Uniform CIDR (Hyst=0)', 'Exact OF1.0 (Hyst=0)'};
    p_cols_b = {pal.blue, pal.sky, pal.green, pal.amber, pal.orange};
    p_mks_b  = {'-o', '--o', '-^', '--^', ':s'};

    x_idx = 1:5;
    for k = 1:5
        [~, ~, mod_v] = extract_ordered_l7(t7, p_keys_b(k), L_asc);
        plot(ax_b, x_idx, mod_v, p_mks_b{k}, 'Color', p_cols_b{k}, 'MarkerFaceColor', p_cols_b{k}, ...
            'MarkerSize', 5.0, 'LineWidth', 1.7, 'DisplayName', p_lbls_b{k});
        if k == 1
            m_l16_h2 = mod_v(3);
            m_l8_h2  = mod_v(2);
        elseif k == 5
            m_ex_64  = mod_v(5);
        end
    end

    plot(ax_b, 3, m_l16_h2, 'p', 'MarkerSize', 10.5, 'MarkerFaceColor', pal.sky, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    text(ax_b, 2.55, 225, sprintf('Log-16 Hyst=2 Knee:\n%.1f Mods/s (-%.0f%% vs Exact L=64)', ...
        m_l16_h2, 100 * (m_ex_64 - m_l16_h2) / m_ex_64), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.6, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);
    text(ax_b, 2.0, 29.0, sprintf('Log-8: %.1f/s', m_l8_h2), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.5, 'FontWeight', 'bold', 'Color', pal.blue);

    set(ax_b, 'YScale', 'log', 'XTick', x_idx, 'XTickLabel', {'L=4', 'L=8', 'L=16', 'L=32', 'L=64'});
    xlim(ax_b, [0.7, 5.3]);
    ylim(ax_b, [22, 850]);
    xlabel(ax_b, 'FEC Layer Granularity L_{max} (R_{max} = 64)', 'FontSize', 8.5);
    ylabel(ax_b, 'OpenFlow Update Rate (FlowMods/s) [Log]', 'FontSize', 8.5);
    title(ax_b, '(b) OpenFlow Churn vs. Layer Count & Hysteresis', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_b, 'Location', 'northwest', 'FontSize', 6.2, 'Box', 'on');

    save_ieee_figure(fig, fig_dir, brain_dir, fig_base);
    close(fig);
end

% =========================================================================
% SHARED HELPERS (100% BASE MATLAB)
% =========================================================================
function fig = new_ieee_figure(fig_name, pos_in)
    fig = figure('Name', fig_name, 'Color', 'w', 'Units', 'inches', ...
        'Position', pos_in, 'Visible', 'off');
    set(fig, 'DefaultAxesFontName', 'Helvetica', 'DefaultTextFontName', 'Helvetica', ...
        'DefaultAxesFontSize', 8.0);
end

function style_axes(ax)
    hold(ax, 'on');
    grid(ax, 'on');
    box(ax, 'on');
    ax.GridAlpha = 0.18;
    ax.MinorGridAlpha = 0.08;
    ax.LineWidth = 0.7;
    ax.FontSize = 8.0;
end

function [x, y_mean, y_ci] = extract_series(tbl, mask, x_col, metric_name)
    sub = tbl(mask, :);
    [x, idx] = sort(double(sub.(x_col)));
    y_mean = double(sub.(['mean_', metric_name])(idx));
    y_ci   = double(sub.(['ci95_', metric_name])(idx));
    y_ci(isnan(y_ci)) = 0.0;
end

function [err_v, rul_v, mod_v] = extract_ordered_l7(tbl, series_name, L_vec)
    n = numel(L_vec);
    err_v = zeros(n, 1);
    rul_v = zeros(n, 1);
    mod_v = zeros(n, 1);
    for ii = 1:n
        rw = tbl((tbl.series == series_name) & (tbl.num_layers == L_vec(ii)), :);
        err_v(ii) = double(rw.mean_meanAbsProvisioningErrorPkts(1));
        rul_v(ii) = double(rw.mean_coreMulticastFecRules(1));
        mod_v(ii) = double(rw.mean_openFlowModsPerSec(1));
    end
end

function save_ieee_figure(fig, fig_dir, brain_dir, fig_base)
    png_path = fullfile(fig_dir, [fig_base, '.png']);
    pdf_path = fullfile(fig_dir, [fig_base, '.pdf']);
    exportgraphics(fig, png_path, 'Resolution', 300);
    exportgraphics(fig, pdf_path, 'ContentType', 'vector');
    copyfile(png_path, fullfile(brain_dir, [fig_base, '.png']));
end
