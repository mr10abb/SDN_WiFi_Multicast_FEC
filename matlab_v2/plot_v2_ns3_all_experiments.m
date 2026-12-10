function out = plot_v2_ns3_all_experiments(show_fig)
%PLOT_V2_NS3_ALL_EXPERIMENTS Render 5 IEEE Transactions figures from NS-3 v2 CSVs.
%
%   out = PLOT_V2_NS3_ALL_EXPERIMENTS(show_fig) reads the 11 finalized NS-3 v2
%   CSV datasets in /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/experiments/results_v2/,
%   overlays exact C_cal = 0 analytical v2 curves from default_system_config_v2()
%   and unicast_renewal_goodput_v2(), and exports 5 multi-panel IEEE figures
%   (300 DPI PNG + vector PDF) to BOTH:
%     - /home/mr14aco/SDN_WiFi_Multicast_FEC/journal_1_writing/figures/
%     - /home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v2/results/
%   and copies PNG previews to the brain artifact directory.
%
%   Toolbox Dependencies: NONE (100% base MATLAB R2022b+, C_cal = 0).

    if nargin < 1 || isempty(show_fig)
        show_fig = false;
    end

    this_dir  = fileparts(mfilename('fullpath'));
    root_dir  = fileparts(this_dir);
    addpath(this_dir);

    csv_dir   = fullfile(root_dir, 'ns-3', 'experiments', 'results_v2');
    fig_dir1  = fullfile(root_dir, 'journal_1_writing', 'figures');
    fig_dir2  = fullfile(this_dir, 'results');
    brain_dir = '/home/mr14aco/.gemini/antigravity/brain/358bcdd0-da13-4ad2-aff6-3884f1fb0d41';

    ensure_dir(fig_dir1);
    ensure_dir(fig_dir2);
    ensure_dir(brain_dir);
    out_dirs = {fig_dir1, fig_dir2};

    % Okabe-Ito colorblind-safe IEEE palette
    pal = struct( ...
        'blue',   [0.00, 0.45, 0.70], ...
        'orange', [0.84, 0.37, 0.00], ...
        'green',  [0.00, 0.62, 0.45], ...
        'purple', [0.80, 0.47, 0.65], ...
        'amber',  [0.90, 0.62, 0.00], ...
        'sky',    [0.34, 0.71, 0.91], ...
        'black',  [0.15, 0.15, 0.15], ...
        'grey',   [0.50, 0.50, 0.50]);

    vis_str = 'off';
    if show_fig
        vis_str = 'on';
    end

    out = struct();

    % =========================================================================
    % FIGURE 1: EXP 1 (OBSS vs CTMC, PACING, WMM AC_VI vs AC_BE, PHY RATES)
    % =========================================================================
    t1a = readtable(fullfile(csv_dir, 'exp_v2_1a_obss_vs_ctmc.csv'), 'TextType', 'string');
    t1b = readtable(fullfile(csv_dir, 'exp_v2_1b_pacing_wmm_mcs.csv'), 'TextType', 'string');

    % Analytical Zero-Cal v2 curves (C_cal = 0) for kPkt=35, S=1, HtMcs6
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
        % CCA = 1
        cfg_1 = cfg_an; cfg_1.int.d_int = di; cfg_1.int.chi_CCA = 1;
        l1 = ch.marginal_erasure(tm_an.tau_src, cfg_1.int.p_mc_clean, cfg_1.int.p_mc_int, 1, di, cfg_1.int.T_cyc);
        k1 = min(cfg_1.flow.R_max, fec.min_repair_exact(max(0.03, l1), max(0.03, l1), cfg_1.flow));
        r1 = uc.evaluate_reclamation(cfg_1, k1, cfg_1.flow, 10, 1);
        bw_an_cca1(ii) = r1.BW_uc_sdn_bps / 1e6;
        % CCA = 0
        cfg_0 = cfg_an; cfg_0.int.d_int = di; cfg_0.int.chi_CCA = 0;
        l0 = ch.marginal_erasure(tm_an.tau_src, cfg_0.int.p_mc_clean, cfg_0.int.p_mc_int, 0, di, cfg_0.int.T_cyc);
        k0 = min(cfg_0.flow.R_max, fec.min_repair_exact(max(0.03, l0), max(0.03, l0), cfg_0.flow));
        r0 = uc.evaluate_reclamation(cfg_0, k0, cfg_0.flow, 10, 1);
        bw_an_cca0(ii) = r0.BW_uc_sdn_bps / 1e6;
    end

    fig1 = figure('Name', 'Exp 1: Zero-Cal CTMC, OBSS, Pacing, WMM & MCS', ...
        'Color', 'w', 'Position', [40, 40, 1340, 920], 'Visible', vis_str);
    tl1 = tiledlayout(fig1, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % 1(a)
    ax1a = nexttile(tl1, 1); hold(ax1a, 'on'); grid(ax1a, 'on'); box(ax1a, 'on');
    plot(ax1a, 100 * d_an, bw_an_cca1, '-',  'Color', pal.blue,   'LineWidth', 1.9, 'DisplayName', 'Analytical v2 C_{cal}=0 (CCA=1)');
    plot(ax1a, 100 * d_an, bw_an_cca0, '--', 'Color', pal.sky,    'LineWidth', 1.9, 'DisplayName', 'Analytical v2 C_{cal}=0 (CCA=0)');

    ctmc_rows = t1a(t1a.rf_mode == "ctmc", :);
    [d_c1, y_c1, ci_c1] = extract_series(ctmc_rows, (ctmc_rows.scheme == "CG_QC") & (ctmc_rows.cca_mode == 1), 'd_int', 'unicastGoodputMbps');
    [d_c0, y_c0, ci_c0] = extract_series(ctmc_rows, (ctmc_rows.scheme == "CG_QC") & (ctmc_rows.cca_mode == 0), 'd_int', 'unicastGoodputMbps');
    [d_n1, y_n1, ci_n1] = extract_series(ctmc_rows, (ctmc_rows.scheme == "NonSDN_N1_Static40") & (ctmc_rows.cca_mode == 1), 'd_int', 'unicastGoodputMbps');
    [d_n0, y_n0, ci_n0] = extract_series(ctmc_rows, (ctmc_rows.scheme == "NonSDN_N1_Static40") & (ctmc_rows.cca_mode == 0), 'd_int', 'unicastGoodputMbps');

    errorbar(ax1a, 100 * d_c1, y_c1, ci_c1, 'o', 'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'MarkerSize', 6.5, 'LineWidth', 1.4, 'DisplayName', 'NS-3 CG-QC (CCA=1)');
    errorbar(ax1a, 100 * d_c0, y_c0, ci_c0, 's', 'Color', pal.sky,    'MarkerFaceColor', 'w',        'MarkerSize', 6.5, 'LineWidth', 1.4, 'DisplayName', 'NS-3 CG-QC (CCA=0)');
    errorbar(ax1a, 100 * d_n1, y_n1, ci_n1, ':^','Color', pal.orange, 'MarkerFaceColor', pal.orange, 'MarkerSize', 6.0, 'LineWidth', 1.4, 'DisplayName', 'NS-3 N1 Static40 (CCA=1)');
    errorbar(ax1a, 100 * d_n0, y_n0, ci_n0, ':d','Color', pal.amber,  'MarkerFaceColor', 'w',        'MarkerSize', 6.0, 'LineWidth', 1.4, 'DisplayName', 'NS-3 N1 Static40 (CCA=0)');

    % Compute zero-cal RMSE against NS-3 CG-QC CCA=1
    an_at_ns3 = interp1(d_an, bw_an_cca1, d_c1);
    out.exp1a_rmse_mbps = sqrt(mean((an_at_ns3 - y_c1).^2));
    out.exp1a_mape_pct  = 100.0 * mean(abs(an_at_ns3 - y_c1) ./ max(1e-6, y_c1));

    xlim(ax1a, [-2, 62]); ylim(ax1a, [0, 48]);
    xlabel(ax1a, 'CTMC Interference Duty Cycle d_{int} (%)');
    ylabel(ax1a, 'Residual Unicast Goodput (Mbps)');
    title(ax1a, sprintf('(a) Zero-Cal Analytical (C_{cal}=0, RMSE=%.2f Mbps) vs. NS-3', out.exp1a_rmse_mbps));
    legend(ax1a, 'Location', 'southwest', 'FontSize', 7.0, 'NumColumns', 2);

    % 1(b)
    ax1b = nexttile(tl1, 2); hold(ax1b, 'on'); grid(ax1b, 'on'); box(ax1b, 'on');
    obss_rows = t1a(t1a.rf_mode == "obss", :);
    ob_str = obss_rows.obss_rate;
    ob_num = zeros(numel(ob_str), 1);
    for ii = 1:numel(ob_str)
        ob_num(ii) = str2double(erase(ob_str(ii), "Mbps"));
    end
    obss_rows.obss_mbps = ob_num;
    [r_ob_cg, ug_ob_cg, ci_ob_cg] = extract_series(obss_rows, obss_rows.scheme == "CG_QC", 'obss_mbps', 'unicastGoodputMbps');
    [r_ob_n1, ug_ob_n1, ci_ob_n1] = extract_series(obss_rows, obss_rows.scheme == "NonSDN_N1_Static40", 'obss_mbps', 'unicastGoodputMbps');
    [~, pf_ob_cg, ~] = extract_series(obss_rows, obss_rows.scheme == "CG_QC", 'obss_mbps', 'protectedCohortPostFecFail');
    [~, cca_ob, ~]   = extract_series(obss_rows, obss_rows.scheme == "CG_QC", 'obss_mbps', 'rhoCcaBusy');

    yyaxis(ax1b, 'left');
    errorbar(ax1b, r_ob_cg, ug_ob_cg, ci_ob_cg, '-o', 'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'LineWidth', 2.0, 'DisplayName', 'CG-QC Unicast (Mbps)');
    errorbar(ax1b, r_ob_n1, ug_ob_n1, ci_ob_n1, '--s','Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 1.8, 'DisplayName', 'N1 Static40 Unicast (Mbps)');
    ylabel(ax1b, 'Residual Unicast Goodput (Mbps)');
    ylim(ax1b, [0, 45]);
    ax1b.YAxis(1).Color = pal.blue;

    yyaxis(ax1b, 'right');
    plot(ax1b, r_ob_cg, 100.0 * cca_ob,   '-.^', 'Color', pal.green,  'MarkerFaceColor', pal.green, 'LineWidth', 1.7, 'DisplayName', 'Measured CCA Busy (%)');
    plot(ax1b, r_ob_cg, 100.0 * pf_ob_cg, ':d',  'Color', pal.purple, 'MarkerFaceColor', pal.purple,'LineWidth', 1.8, 'DisplayName', 'CG-QC Post-FEC Fail (%)');
    ylabel(ax1b, 'CCA Busy (%) / Post-FEC Fail (%)');
    ylim(ax1b, [0, 95]);
    ax1b.YAxis(2).Color = pal.green;
    xlim(ax1b, [1, 43]);
    xlabel(ax1b, 'Real 802.11n OBSS Interferer Rate (Mbps)');
    title(ax1b, '(b) Contending 802.11n OBSS Wi-Fi: Goodput, CCA Busy & SLA');
    legend(ax1b, 'Location', 'north', 'FontSize', 7.0, 'NumColumns', 2);

    % 1(c)
    ax1c = nexttile(tl1, 3); hold(ax1c, 'on'); grid(ax1c, 'on'); box(ax1c, 'on');
    cfg_1c = ["Pacing_Causal_WMM_VI", "Pacing_FrontLoaded_WMM_VI", "Pacing_Causal_WMM_BE"];
    lbl_1c = {'Causal WMM AC_{VI}', 'Front-Load AC_{VI}', 'Causal WMM AC_{BE}'};
    p95_1c = zeros(1, 3); adu_1c = zeros(1, 3); pf_1c = zeros(1, 3); jfi_1c = zeros(1, 3);
    for ii = 1:3
        rw = t1b(t1b.config_name == cfg_1c(ii), :);
        p95_1c(ii) = rw.mean_unicastP95DelayMs(1);
        adu_1c(ii) = rw.mean_multicastMeanAduDelayMs(1);
        pf_1c(ii)  = 100.0 * rw.mean_protectedCohortPostFecFail(1);
        jfi_1c(ii) = rw.mean_unicastJainFairness(1);
    end
    bh1c = bar(ax1c, 1:3, [p95_1c(:), adu_1c(:)], 0.68);
    bh1c(1).FaceColor = pal.blue;
    bh1c(2).FaceColor = pal.amber;
    set(ax1c, 'XTick', 1:3, 'XTickLabel', lbl_1c, 'FontSize', 8.5);
    for ii = 1:3
        text(ax1c, ii - 0.16, p95_1c(ii) + 22, sprintf('%.0f ms', p95_1c(ii)), 'HorizontalAlignment', 'center', 'FontSize', 7.5, 'Color', pal.blue, 'FontWeight', 'bold');
        text(ax1c, ii + 0.18, adu_1c(ii) + 22, sprintf('%.1f ms', adu_1c(ii)), 'HorizontalAlignment', 'center', 'FontSize', 7.5, 'Color', [0.65, 0.40, 0.00], 'FontWeight', 'bold');
        text(ax1c, ii, max(p95_1c(ii), adu_1c(ii)) + 85, sprintf('Fail: %.2f%% | JFI: %.2f', pf_1c(ii), jfi_1c(ii)), ...
            'HorizontalAlignment', 'center', 'FontSize', 7.2, 'FontWeight', 'bold', 'Color', pal.black);
    end
    ylim(ax1c, [0, max([p95_1c, adu_1c]) * 1.24]);
    ylabel(ax1c, 'Delay (ms)');
    title(ax1c, '(c) WMM AC_{VI} vs. AC_{BE} & Causal vs. Front-Loaded Pacing');
    legend(ax1c, {'Co-Hosted TCP p95 Delay (ms)', 'Multicast Mean ADU Delay (ms)'}, 'Location', 'northwest', 'FontSize', 7.4);

    % 1(d)
    ax1d = nexttile(tl1, 4); hold(ax1d, 'on'); grid(ax1d, 'on'); box(ax1d, 'on');
    mcs_names = ["StaticMCS_6Mbps", "StaticMCS_12Mbps", "StaticMCS_19p5Mbps_HtMcs2", "StaticMCS_26Mbps_HtMcs3"];
    ug_1d = zeros(1, 4); ci_ug_1d = zeros(1, 4); p95_1d = zeros(1, 4); cpr_1d = zeros(1, 4);
    for ii = 1:4
        rw = t1b(t1b.config_name == mcs_names(ii), :);
        ug_1d(ii)    = rw.mean_unicastGoodputMbps(1);
        ci_ug_1d(ii) = rw.ci95_unicastGoodputMbps(1);
        p95_1d(ii)   = rw.mean_unicastP95DelayMs(1);
        cpr_1d(ii)   = 100.0 * rw.mean_multicastCleanPassRatio(1);
    end
    yyaxis(ax1d, 'left');
    errorbar(ax1d, 1:4, ug_1d, ci_ug_1d, '-o', 'Color', pal.blue, 'MarkerFaceColor', pal.blue, 'LineWidth', 2.0, 'DisplayName', 'Unicast Goodput (Mbps)');
    ylabel(ax1d, 'Unicast Goodput (Mbps)');
    ylim(ax1d, [5, 32]);
    ax1d.YAxis(1).Color = pal.blue;
    yyaxis(ax1d, 'right');
    plot(ax1d, 1:4, p95_1d, '--s', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 1.9, 'DisplayName', 'TCP p95 Delay (ms)');
    for ii = 1:4
        text(ax1d, ii, p95_1d(ii) - 17, sprintf('Clean: %.1f%%', cpr_1d(ii)), 'HorizontalAlignment', 'center', ...
            'FontSize', 7.3, 'FontWeight', 'bold', 'Color', pal.green);
    end
    ylabel(ax1d, 'Co-Hosted TCP p95 Delay (ms)');
    ylim(ax1d, [140, 440]);
    ax1d.YAxis(2).Color = pal.orange;
    set(ax1d, 'XTick', 1:4, 'XTickLabel', {'6 Mbps', '12 Mbps', '19.5 Mbps', '26 Mbps'});
    xlim(ax1d, [0.7, 4.3]);
    xlabel(ax1d, 'Enterprise Multicast PHY Rate Preset');
    title(ax1d, '(d) Static Multicast Rate Sweep: Goodput, TCP p95 & Clean-Pass');
    legend(ax1d, 'Location', 'north', 'FontSize', 7.4);

    title(tl1, 'NS-3 Exp 1: Zero-Calibration CTMC vs. Real 802.11n OBSS, WMM AC_{VI}, Pacing & MCS Presets', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    export_to_both(fig1, 'fig_v2_ns3_exp1_obss_pacing_wmm_delay', out_dirs, brain_dir);
    close(fig1);

    % =========================================================================
    % FIGURE 2: EXP 2 (4 ARCHETYPES, GF(256) EQUIVALENCE & ET FEEDBACK)
    % =========================================================================
    t2a = readtable(fullfile(csv_dir, 'exp_v2_2a_archetypes_gf256.csv'), 'TextType', 'string');
    t2b = readtable(fullfile(csv_dir, 'exp_v2_2b_feedback_protocols.csv'), 'TextType', 'string');

    sch_2a  = ["CG_QC_RFC6330", "CG_QC_GF256_Cauchy", "PolicyA_Chernoff", "OpenLoop_LegacyMean"];
    lbl_2a  = {'CG-QC RFC6330', 'CG-QC GF(256)', 'Policy A Chernoff', 'Open-Loop Mean'};
    col_2a  = {pal.blue, pal.sky, pal.green, pal.orange};
    arch_lb = {'A1 Twin (50ms)', 'A2 EdgeAI (500ms)', 'A3 Map (100ms)', 'A4 Media (200ms)'};

    fig2 = figure('Name', 'Exp 2: UDP Archetypes, GF(256) Equivalence & ET Feedback', ...
        'Color', 'w', 'Position', [40, 40, 1340, 920], 'Visible', vis_str);
    tl2 = tiledlayout(fig2, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % 2(a)
    ax2a = nexttile(tl2, 1); hold(ax2a, 'on'); grid(ax2a, 'on'); box(ax2a, 'on');
    ug_mat_2a = zeros(4, 4); ci_mat_2a = zeros(4, 4);
    pf_mat_2a = zeros(4, 4); adu_vec_2a = zeros(4, 1);
    for a = 1:4
        for s = 1:4
            rw = t2a((t2a.archetype == a) & (t2a.scheme == sch_2a(s)), :);
            ug_mat_2a(a, s) = rw.mean_unicastGoodputMbps(1);
            ci_mat_2a(a, s) = rw.ci95_unicastGoodputMbps(1);
            pf_mat_2a(a, s) = rw.mean_protectedCohortPostFecFail(1);
            if s == 1
                adu_vec_2a(a) = rw.mean_multicastMeanAduDelayMs(1);
            end
        end
    end
    gf_diff = max(abs(ug_mat_2a(:, 1) - ug_mat_2a(:, 2)));
    out.exp2a_rfc_gf256_max_diff = gf_diff;
    bh2a = bar(ax2a, 1:4, ug_mat_2a, 0.78);
    for s = 1:4
        bh2a(s).FaceColor = col_2a{s};
        x_pts = bh2a(s).XEndPoints;
        errorbar(ax2a, x_pts, ug_mat_2a(:, s), ci_mat_2a(:, s), 'k.', 'LineWidth', 1.0, 'HandleVisibility', 'off');
    end
    text(ax2a, 0.98, 0.97, sprintf('RFC6330 == GF(256):\nmax |\\Delta| = %.6f Mbps', gf_diff), ...
        'Units', 'normalized', 'HorizontalAlignment', 'right', 'VerticalAlignment', 'top', ...
        'FontSize', 7.3, 'FontWeight', 'bold', 'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue, 'Color', pal.blue);
    set(ax2a, 'XTick', 1:4, 'XTickLabel', arch_lb, 'FontSize', 8.0); xtickangle(ax2a, 12);
    ylim(ax2a, [0, 41.5]);
    ylabel(ax2a, 'Residual Unicast Goodput (Mbps)');
    title(ax2a, '(a) 4 UDP Archetypes & Exact GF(256) vs. RFC 6330 Equivalence');
    legend(ax2a, lbl_2a, 'Location', 'northwest', 'FontSize', 6.9, 'NumColumns', 2);

    % 2(b)
    ax2b = nexttile(tl2, 2); hold(ax2b, 'on'); grid(ax2b, 'on'); box(ax2b, 'on');
    yyaxis(ax2b, 'left');
    mks_2b = {'-o', '--s', '-.^', ':d'};
    for s = 1:4
        semilogy(ax2b, 1:4, max(1e-4, pf_mat_2a(:, s)), mks_2b{s}, 'Color', col_2a{s}, ...
            'MarkerFaceColor', col_2a{s}, 'LineWidth', 1.8, 'DisplayName', lbl_2a{s});
    end
    yline(ax2b, 1e-3, '--k', 'LineWidth', 1.4, 'DisplayName', '\epsilon_{blk} = 10^{-3}');
    set(ax2b, 'YScale', 'log');
    ylim(ax2b, [5e-5, 0.35]);
    ylabel(ax2b, 'Protected Post-FEC Block Fail [Log]');
    ax2b.YAxis(1).Color = pal.blue;

    yyaxis(ax2b, 'right');
    plot(ax2b, 1:4, adu_vec_2a, '-p', 'Color', pal.purple, 'MarkerFaceColor', pal.purple, ...
        'MarkerSize', 9.0, 'LineWidth', 1.8, 'DisplayName', 'CG-QC ADU Delay (ms)');
    ylabel(ax2b, 'Multicast Mean ADU Delay (ms)');
    ylim(ax2b, [0, max(adu_vec_2a) * 1.25]);
    ax2b.YAxis(2).Color = pal.purple;
    set(ax2b, 'XTick', 1:4, 'XTickLabel', arch_lb, 'FontSize', 8.0); xtickangle(ax2b, 12);
    xlim(ax2b, [0.7, 4.3]);
    title(ax2b, '(b) Archetype Post-FEC SLA (Log) & ADU Delivery Delay');
    legend(ax2b, 'Location', 'northwest', 'FontSize', 6.8, 'NumColumns', 2);

    % 2(c) & 2(d): Feedback protocols across N_UE = 10..150
    fb_keys = ["FB1_TCP_Periodic", "FB2_UDP_Periodic", "FB4_ET_UDP_Unleased_ShortWin", "FB5_Proposed_14B_ET_UDP_Lease"];
    fb_lbls = {'FB-1 TCP Periodic', 'FB-2 UDP Periodic', 'FB-4 ET-UDP Unleased', 'FB-5 Proposed 14B ET-Lease'};
    fb_cols = {pal.orange, pal.amber, pal.purple, pal.blue};
    fb_mks  = {'--v', '-.s', ':^', '-o'};

    ax2c = nexttile(tl2, 3); hold(ax2c, 'on'); grid(ax2c, 'on'); box(ax2c, 'on');
    for k = 1:4
        [nu_k, pf_k, ~] = extract_series(t2b, t2b.protocol == fb_keys(k), 'num_ues', 'protectedCohortPostFecFail');
        semilogy(ax2c, nu_k, max(1e-4, pf_k), fb_mks{k}, 'Color', fb_cols{k}, ...
            'MarkerFaceColor', fb_cols{k}, 'LineWidth', 1.9, 'DisplayName', fb_lbls{k});
    end
    yline(ax2c, 1e-3, '--k', 'LineWidth', 1.4, 'DisplayName', '\epsilon_{blk} = 10^{-3}');
    set(ax2c, 'YScale', 'log');
    ylim(ax2c, [6e-5, 0.04]); xlim(ax2c, [0, 160]);
    xlabel(ax2c, 'Co-Channel UE Population N_{UE}');
    ylabel(ax2c, 'Protected Post-FEC Block Fail [Log]');
    title(ax2c, '(c) Feedback Protocol Scalability: Post-FEC Block Failure');
    legend(ax2c, 'Location', 'northeast', 'FontSize', 7.0);

    ax2d = nexttile(tl2, 4); hold(ax2d, 'on'); grid(ax2d, 'on'); box(ax2d, 'on');
    yyaxis(ax2d, 'left');
    for k = 1:4
        [nu_k, ug_k, ci_k] = extract_series(t2b, t2b.protocol == fb_keys(k), 'num_ues', 'unicastGoodputMbps');
        errorbar(ax2d, nu_k, ug_k, ci_k, fb_mks{k}, 'Color', fb_cols{k}, ...
            'MarkerFaceColor', fb_cols{k}, 'LineWidth', 1.8, 'DisplayName', fb_lbls{k});
    end
    ylabel(ax2d, 'Residual Unicast Goodput (Mbps)');
    ylim(ax2d, [22.0, 30.5]);
    ax2d.YAxis(1).Color = pal.blue;
    yyaxis(ax2d, 'right');
    [nu_fb5, fdr_5, ~] = extract_series(t2b, t2b.protocol == "FB5_Proposed_14B_ET_UDP_Lease", 'num_ues', 'feedbackDeliveryRatio');
    [nu_fb1, fdr_1, ~] = extract_series(t2b, t2b.protocol == "FB1_TCP_Periodic", 'num_ues', 'feedbackDeliveryRatio');
    plot(ax2d, nu_fb5, 100.0 * fdr_5, '-d', 'Color', pal.green, 'MarkerFaceColor', pal.green, 'LineWidth', 1.7, 'DisplayName', 'FB-5 FDR (%)');
    plot(ax2d, nu_fb1, 100.0 * fdr_1, ':x', 'Color', pal.black, 'LineWidth', 1.7, 'DisplayName', 'FB-1 FDR (%)');
    ylabel(ax2d, 'Feedback Delivery Ratio (%)');
    ylim(ax2d, [40, 105]);
    ax2d.YAxis(2).Color = pal.green;
    xlim(ax2d, [0, 160]);
    xlabel(ax2d, 'Co-Channel UE Population N_{UE}');
    title(ax2d, '(d) Feedback Scalability: Unicast Goodput & Delivery Ratio');
    legend(ax2d, 'Location', 'southwest', 'FontSize', 6.8, 'NumColumns', 2);

    title(tl2, 'NS-3 Exp 2: UDP Archetypes, GF(256) vs. RFC 6330 & Event-Triggered Soft-State Feedback', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    export_to_both(fig2, 'fig_v2_ns3_exp2_archetypes_gf256_et_feedback', out_dirs, brain_dir);
    close(fig2);

    % =========================================================================
    % FIGURE 3: EXP 3 (3GPP TR 38.901 SLA FRONTIER, WILKS & NON-SDN BENCHMARKS)
    % =========================================================================
    t3a = readtable(fullfile(csv_dir, 'exp_v2_3a_sla_frontier_wilks.csv'), 'TextType', 'string');
    t3b = readtable(fullfile(csv_dir, 'exp_v2_3b_3d_nonsdn_benchmarks.csv'), 'TextType', 'string');

    fig3 = figure('Name', 'Exp 3: 3GPP 3D SLA Frontier, Wilks & Non-SDN Benchmarks', ...
        'Color', 'w', 'Position', [40, 40, 1340, 920], 'Visible', vis_str);
    tl3 = tiledlayout(fig3, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % 3(a)
    ax3a = nexttile(tl3, 1); hold(ax3a, 'on'); grid(ax3a, 'on'); box(ax3a, 'on');
    [g_w, ug_w, ci_w] = extract_series(t3a, t3a.method == "Proposed_Wilks_Burst_HD", 'gamma', 'unicastGoodputMbps');
    [g_r, ug_r, ci_r] = extract_series(t3a, t3a.method == "Raw_ECDF_Subsampled", 'gamma', 'unicastGoodputMbps');
    [~, wc_w, ~]       = extract_series(t3a, t3a.method == "Proposed_Wilks_Burst_HD", 'gamma', 'totalWiredCoreMbps');

    yyaxis(ax3a, 'left');
    errorbar(ax3a, g_w, ug_w, ci_w, '-o', 'Color', pal.blue, 'MarkerFaceColor', pal.blue, 'LineWidth', 2.0, 'DisplayName', 'Wilks+Burst+HD Unicast');
    errorbar(ax3a, g_r, ug_r, ci_r, '--s','Color', pal.sky,  'MarkerFaceColor', pal.sky,  'LineWidth', 1.8, 'DisplayName', 'Raw ECDF Unicast');
    st_names = ["Static_20pct", "Static_40pct", "Static_60pct"];
    st_lbls  = {'Static 20%', 'Static 40%', 'Static 60%'};
    st_mks   = {'^', 'd', 'v'};
    st_cols  = {pal.green, pal.amber, pal.orange};
    for k = 1:3
        rw = t3a(t3a.method == st_names(k), :);
        errorbar(ax3a, rw.gamma(1), rw.mean_unicastGoodputMbps(1), rw.ci95_unicastGoodputMbps(1), ...
            st_mks{k}, 'Color', st_cols{k}, 'MarkerFaceColor', st_cols{k}, 'MarkerSize', 8.0, 'LineWidth', 1.5, 'DisplayName', st_lbls{k});
    end
    ylabel(ax3a, 'Residual Unicast Goodput (Mbps)');
    ylim(ax3a, [20, 32.5]);
    ax3a.YAxis(1).Color = pal.blue;
    yyaxis(ax3a, 'right');
    plot(ax3a, g_w, wc_w, '-.p', 'Color', pal.purple, 'MarkerFaceColor', pal.purple, 'LineWidth', 1.8, 'DisplayName', 'Wilks Wired Core (Mbps)');
    ylabel(ax3a, '7-Switch Wired Core (Mbps)');
    ylim(ax3a, [0.0, 9.0]);
    ax3a.YAxis(2).Color = pal.purple;
    xlim(ax3a, [0.835, 1.005]);
    xlabel(ax3a, 'Input Spatial Coverage Quantile \gamma');
    title(ax3a, '(a) 3GPP 3D Input SLA Frontier vs. Static FEC Presets');
    legend(ax3a, 'Location', 'southwest', 'FontSize', 6.8, 'NumColumns', 2);

    % 3(b)
    ax3b = nexttile(tl3, 2); hold(ax3b, 'on'); grid(ax3b, 'on'); box(ax3b, 'on');
    [~, pf_w, ~] = extract_series(t3a, t3a.method == "Proposed_Wilks_Burst_HD", 'gamma', 'protectedCohortPostFecFail');
    [~, pf_r, ~] = extract_series(t3a, t3a.method == "Raw_ECDF_Subsampled", 'gamma', 'protectedCohortPostFecFail');
    semilogy(ax3b, g_w, max(1e-5, pf_w), '-o',  'Color', pal.blue, 'MarkerFaceColor', pal.blue, 'LineWidth', 2.0, 'DisplayName', 'Proposed Wilks+Burst+HD');
    semilogy(ax3b, g_r, max(1e-5, pf_r), '--s', 'Color', pal.sky,  'MarkerFaceColor', pal.sky,  'LineWidth', 1.8, 'DisplayName', 'Raw ECDF (Sub-sampled)');
    for k = 1:3
        rw = t3a(t3a.method == st_names(k), :);
        semilogy(ax3b, rw.gamma(1), max(1e-5, rw.mean_protectedCohortPostFecFail(1)), ...
            st_mks{k}, 'Color', st_cols{k}, 'MarkerFaceColor', st_cols{k}, 'MarkerSize', 8.5, 'LineWidth', 1.5, 'DisplayName', st_lbls{k});
    end
    yline(ax3b, 1e-3, '--k', 'LineWidth', 1.4, 'DisplayName', '\epsilon_{blk} = 10^{-3}');
    set(ax3b, 'YScale', 'log');
    ylim(ax3b, [3e-5, 0.12]); xlim(ax3b, [0.835, 1.005]);
    xlabel(ax3b, 'Input Spatial Coverage Quantile \gamma');
    ylabel(ax3b, 'Protected Post-FEC Block Fail [Log]');
    title(ax3b, '(b) Sub-Sampled (\pi_{fb}=0.4, K=14) SLA Enforcement vs. \gamma');
    legend(ax3b, 'Location', 'northwest', 'FontSize', 7.0, 'NumColumns', 2);

    % 3(c) & 3(d): 3D Non-SDN Benchmarks across N_UE = 5..100
    sys_3b = ["Proposed_CG_QC", "NonSDN_N1_Static40", "NonSDN_N2_IGMP_E2E", "NonSDN_N3_SAFEC_IGMP", "NonSDN_N4_InAP_M2U"];
    lbl_3b = {'Proposed CG-QC', 'N1 Static40', 'N2 IGMP E2E', 'N3 SAFEC IGMP', 'N4 In-AP M2U'};
    col_3b = {pal.blue, pal.green, pal.amber, pal.purple, pal.orange};
    mks_3b = {'-o', '--s', '-.d', ':^', '-v'};

    ax3c = nexttile(tl3, 3); hold(ax3c, 'on'); grid(ax3c, 'on'); box(ax3c, 'on');
    for k = 1:5
        [nu_k, ug_k, ci_k] = extract_series(t3b, t3b.system == sys_3b(k), 'num_ues', 'unicastGoodputMbps');
        errorbar(ax3c, nu_k, ug_k, ci_k, mks_3b{k}, 'Color', col_3b{k}, 'MarkerFaceColor', col_3b{k}, 'LineWidth', 1.8, 'DisplayName', lbl_3b{k});
    end
    xlim(ax3c, [0, 108]); ylim(ax3c, [0, 25]);
    xlabel(ax3c, 'Enterprise 3D UE Population N_{UE}');
    ylabel(ax3c, 'Residual Unicast Goodput (Mbps)');
    title(ax3c, '(c) 3GPP 3D Enterprise: CG-QC vs. True Non-SDN Benchmarks');
    legend(ax3c, 'Location', 'southwest', 'FontSize', 7.0, 'NumColumns', 2);

    ax3d = nexttile(tl3, 4); hold(ax3d, 'on'); grid(ax3d, 'on'); box(ax3d, 'on');
    yyaxis(ax3d, 'left');
    for k = 1:5
        [nu_k, pf_k, ~] = extract_series(t3b, t3b.system == sys_3b(k), 'num_ues', 'protectedCohortPostFecFail');
        semilogy(ax3d, nu_k, max(1e-5, pf_k), mks_3b{k}, 'Color', col_3b{k}, 'MarkerFaceColor', col_3b{k}, 'LineWidth', 1.8, 'DisplayName', lbl_3b{k});
    end
    set(ax3d, 'YScale', 'log');
    ylim(ax3d, [1e-5, 2.5]);
    ylabel(ax3d, 'Protected Post-FEC Block Fail [Log]');
    ax3d.YAxis(1).Color = pal.blue;

    yyaxis(ax3d, 'right');
    [nu_cg, wc_cg, ~] = extract_series(t3b, t3b.system == "Proposed_CG_QC", 'num_ues', 'totalWiredCoreMbps');
    [nu_n2, wc_n2, ~] = extract_series(t3b, t3b.system == "NonSDN_N2_IGMP_E2E", 'num_ues', 'totalWiredCoreMbps');
    plot(ax3d, nu_cg, wc_cg, '-p',  'Color', pal.black, 'MarkerFaceColor', pal.black, 'LineWidth', 1.5, 'DisplayName', 'CG-QC Wired Core');
    plot(ax3d, nu_n2, wc_n2, '--x', 'Color', pal.grey,  'LineWidth', 1.5, 'DisplayName', 'N2 Wired Core');
    ylabel(ax3d, '7-Switch Wired Core (Mbps)');
    ylim(ax3d, [0, max(wc_n2) * 1.45]);
    ax3d.YAxis(2).Color = pal.black;
    xlim(ax3d, [0, 108]);
    xlabel(ax3d, 'Enterprise 3D UE Population N_{UE}');
    title(ax3d, '(d) 3D Benchmark Reliability (N4 M2U Collapse) & Core Load');
    legend(ax3d, 'Location', 'east', 'FontSize', 6.6);

    title(tl3, 'NS-3 Exp 3: 3GPP TR 38.901 3D SLA Frontier, Sub-Sampled Wilks & Non-SDN Benchmarks', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    export_to_both(fig3, 'fig_v2_ns3_exp3_3gpp_sla_wilks_nonsdn', out_dirs, brain_dir);
    close(fig3);

    % =========================================================================
    % FIGURE 4: EXP 4 (TWO-FLOOR SENDER MODES, CG-QC, LOG-LAYERS & TCAM)
    % =========================================================================
    t4a = readtable(fullfile(csv_dir, 'exp_v2_4a_twofloor_sender_modes_cgqc.csv'), 'TextType', 'string');
    t4b = readtable(fullfile(csv_dir, 'exp_v2_4b_loglayers_tcam_churn.csv'), 'TextType', 'string');

    sys_4a = ["Mode0_BlackBox_CG_QC", "Mode1_Cooperative_CG_QC", "Uncapped_PolicyA", ...
              "SDN_EdgeOnly", "NonSDN_N1_Static40", "NonSDN_N2_IGMP_E2E"];
    lbl_4a = {'Mode 0 CG-QC', 'Mode 1 Coop CG-QC', 'Uncapped Policy A', ...
              'SDN Edge-Only', 'N1 Static40', 'N2 IGMP E2E'};
    col_4a = {pal.sky, pal.blue, pal.orange, pal.purple, pal.green, pal.amber};
    mks_4a = {'--s', '-o', ':^', '-.d', '--v', '-.p'};

    fig4 = figure('Name', 'Exp 4: Two-Floor Sender Modes, CG-QC & Log-Layers TCAM', ...
        'Color', 'w', 'Position', [40, 40, 1340, 920], 'Visible', vis_str);
    tl4 = tiledlayout(fig4, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % 4(a)
    ax4a = nexttile(tl4, 1); hold(ax4a, 'on'); grid(ax4a, 'on'); box(ax4a, 'on');
    for k = 1:6
        [s_k, ug_k, ci_k] = extract_series(t4a, t4a.system == sys_4a(k), 'num_flows', 'unicastGoodputMbps');
        errorbar(ax4a, s_k, ug_k, ci_k, mks_4a{k}, 'Color', col_4a{k}, 'MarkerFaceColor', col_4a{k}, 'LineWidth', 1.8, 'DisplayName', lbl_4a{k});
    end
    text(ax4a, 7.85, 20.3, 'CG-QC Floor: ~17.8 Mbps', 'HorizontalAlignment', 'right', ...
        'FontSize', 7.5, 'FontWeight', 'bold', 'Color', pal.blue);
    text(ax4a, 7.85, 2.0, 'Uncapped Collapse: 6.1 Mbps', 'HorizontalAlignment', 'right', ...
        'FontSize', 7.5, 'FontWeight', 'bold', 'Color', pal.orange);
    xlim(ax4a, [0.7, 8.3]); ylim(ax4a, [0, 40]);
    xlabel(ax4a, 'Co-Resident Multicast Flows S');
    ylabel(ax4a, 'Residual Unicast Goodput (Mbps)');
    title(ax4a, '(a) 3D Two-Floor 2x2 Wing: CG-QC Service-Floor vs. Collapse');
    legend(ax4a, 'Location', 'northeast', 'FontSize', 6.8, 'NumColumns', 2);

    % 4(b)
    ax4b = nexttile(tl4, 2); hold(ax4b, 'on'); grid(ax4b, 'on'); box(ax4b, 'on');
    sys_4b = ["Mode1_Cooperative_CG_QC", "Mode0_BlackBox_CG_QC", "NonSDN_N1_Static40", "NonSDN_N2_IGMP_E2E"];
    lbl_4b = {'Mode 1 Coop', 'Mode 0 Black-Box', 'N1 Static40', 'N2 IGMP E2E'};
    col_4b = {pal.blue, pal.sky, pal.green, pal.orange};
    for k = 1:4
        [s_k, wc_k, ~] = extract_series(t4a, t4a.system == sys_4b(k), 'num_flows', 'totalWiredCoreMbps');
        [s_i, wi_k, ~] = extract_series(t4a, t4a.system == sys_4b(k), 'num_flows', 'totalWiredIngressMbps');
        plot(ax4b, s_k, wc_k, '-o',  'Color', col_4b{k}, 'MarkerFaceColor', col_4b{k}, 'LineWidth', 1.9, 'DisplayName', [lbl_4b{k}, ' Core']);
        plot(ax4b, s_i, wi_k, '--s', 'Color', col_4b{k}, 'MarkerFaceColor', 'w',        'LineWidth', 1.6, 'DisplayName', [lbl_4b{k}, ' Ingress']);
    end
    xlim(ax4b, [0.7, 8.3]); ylim(ax4b, [0, 125]);
    xlabel(ax4b, 'Co-Resident Multicast Flows S');
    ylabel(ax4b, 'Wired Throughput (Mbps)');
    title(ax4b, '(b) Dual Sender Modes (Ingress) & 7-Switch Wired Core Bottleneck');
    legend(ax4b, 'Location', 'northwest', 'FontSize', 6.6, 'NumColumns', 2);

    % 4(c) & 4(d): Log-spaced layers & TCAM rule modes
    rmodes   = ["Aligned_CIDR_Hyst2", "Aligned_CIDR_Hyst0", "Unaligned_Dyadic", "Exact_OF10"];
    rm_lbls  = {'Aligned CIDR + Hyst2', 'Aligned CIDR + Hyst0', 'Unaligned Dyadic', 'Exact OF 1.0'};
    rm_cols  = {pal.blue, pal.sky, pal.amber, pal.orange};
    L_vals   = [8, 16, 32, 64];

    rules_mat = zeros(4, 4); rules_ci = zeros(4, 4);
    mods_mat  = zeros(4, 4); mods_ci  = zeros(4, 4);
    pf_mat_4d = zeros(4, 4);
    for il = 1:4
        for ir = 1:4
            rw = t4b((t4b.num_layers == L_vals(il)) & (t4b.rule_mode == rmodes(ir)), :);
            rules_mat(il, ir) = rw.mean_coreMulticastFecRules(1);
            rules_ci(il, ir)  = rw.ci95_coreMulticastFecRules(1);
            mods_mat(il, ir)  = rw.mean_openFlowModsPerSec(1);
            mods_ci(il, ir)   = rw.ci95_openFlowModsPerSec(1);
            pf_mat_4d(il, ir) = rw.mean_protectedCohortPostFecFail(1);
        end
    end

    ax4c = nexttile(tl4, 3); hold(ax4c, 'on'); grid(ax4c, 'on'); box(ax4c, 'on');
    bh4c = bar(ax4c, 1:4, rules_mat, 0.78);
    for ir = 1:4
        bh4c(ir).FaceColor = rm_cols{ir};
        errorbar(ax4c, bh4c(ir).XEndPoints, rules_mat(:, ir), rules_ci(:, ir), 'k.', 'LineWidth', 1.0, 'HandleVisibility', 'off');
    end
    set(ax4c, 'XTick', 1:4, 'XTickLabel', {'8 (Log)', '16 (Log)', '32 (Log)', '64 (Unit)'});
    ylim(ax4c, [0, 96]);
    xlabel(ax4c, 'Layer Granularity L_{max} (R_{max} = 64)');
    ylabel(ax4c, 'Core Switch Multicast FEC Rules');
    title(ax4c, '(c) Log-Spaced Layering & Aligned-CIDR TCAM Rule Compression');
    legend(ax4c, rm_lbls, 'Location', 'northwest', 'FontSize', 7.0);

    ax4d = nexttile(tl4, 4); hold(ax4d, 'on'); grid(ax4d, 'on'); box(ax4d, 'on');
    yyaxis(ax4d, 'left');
    mks_4d = {'-o', '--s', '-.d', ':^'};
    for ir = 1:4
        errorbar(ax4d, 1:4, mods_mat(:, ir), mods_ci(:, ir), mks_4d{ir}, 'Color', rm_cols{ir}, ...
            'MarkerFaceColor', rm_cols{ir}, 'LineWidth', 1.8, 'DisplayName', rm_lbls{ir});
    end
    ylabel(ax4d, 'OpenFlow Rule Updates (Mods/s)');
    ylim(ax4d, [0, 495]);
    ax4d.YAxis(1).Color = pal.blue;

    yyaxis(ax4d, 'right');
    plot(ax4d, 1:4, 100.0 * pf_mat_4d(:, 1), '-p', 'Color', pal.green, 'MarkerFaceColor', pal.green, ...
        'MarkerSize', 8.5, 'LineWidth', 1.7, 'DisplayName', 'CIDR+Hyst2 Post-FEC Fail (%)');
    ylabel(ax4d, 'Protected Post-FEC Block Fail (%)');
    ylim(ax4d, [0, 0.8]);
    ax4d.YAxis(2).Color = pal.green;
    set(ax4d, 'XTick', 1:4, 'XTickLabel', {'8 (Log)', '16 (Log)', '32 (Log)', '64 (Unit)'});
    xlim(ax4d, [0.7, 4.3]);
    xlabel(ax4d, 'Layer Granularity L_{max} (R_{max} = 64)');
    title(ax4d, '(d) Downward Hysteresis FlowMod Churn & SLA Invariance');
    legend(ax4d, 'Location', 'northwest', 'FontSize', 6.8);

    title(tl4, 'NS-3 Exp 4: 3D Two-Floor CG-QC Congestion Guard, Sender Modes & Aligned-CIDR TCAM', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    export_to_both(fig4, 'fig_v2_ns3_exp4_twofloor_modes_cgqc_tcam', out_dirs, brain_dir);
    close(fig4);

    % =========================================================================
    % FIGURE 5: EXP 5 (STEP-DOWN, 3D GM MOBILITY, ROAM HANDOVER & SILENT PRUNE)
    % =========================================================================
    t5a = readtable(fullfile(csv_dir, 'exp_v2_5a_stepdown_transient_ts.csv'), 'TextType', 'string');
    t5b = readtable(fullfile(csv_dir, 'exp_v2_5b_3d_gaussmarkov_mobility.csv'), 'TextType', 'string');
    t5c = readtable(fullfile(csv_dir, 'exp_v2_5c_roam_and_silent_prune_ts.csv'), 'TextType', 'string');

    fig5 = figure('Name', 'Exp 5: Fast Decay, 3D GM Mobility, Handover & Silent Prune', ...
        'Color', 'w', 'Position', [40, 40, 1340, 920], 'Visible', vis_str);
    tl5 = tiledlayout(fig5, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % 5(a): Step-down transient (t = 7..75 s, burst [18, 44])
    ax5a = nexttile(tl5, 1); hold(ax5a, 'on'); grid(ax5a, 'on'); box(ax5a, 'on');
    sch_5a = ["v2_CG_QC_FastDecay_EWMA", "v1_PolicyA_NoDecay_Boxcar30s", "Unguarded_AggressiveDecay"];
    lbl_5a = {'v2 CG-QC FastDecay+EWMA', 'v1 Policy A (NoDecay+30s)', 'Unguarded Decay'};
    col_5a = {pal.blue, pal.orange, pal.green};

    yyaxis(ax5a, 'left');
    patch(ax5a, [18, 44, 44, 18], [0, 0, 42, 42], [0.96, 0.86, 0.86], ...
        'FaceAlpha', 0.45, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    for k = 1:3
        [t_k, ug_k, ci_k] = extract_series(t5a, t5a.scheme == sch_5a(k), 'epoch_sec', 'unicast_mbps');
        plot_ci_band(ax5a, t_k, ug_k, ci_k, col_5a{k}, 0.14);
        plot(ax5a, t_k, ug_k, '-', 'Color', col_5a{k}, 'LineWidth', 2.0, 'DisplayName', [lbl_5a{k}, ' (Mbps)']);
    end
    text(ax5a, 31, 37.5, 'OBSS Burst [18,44]s', 'HorizontalAlignment', 'center', ...
        'FontSize', 7.3, 'FontWeight', 'bold', 'Color', [0.75, 0.12, 0.20]);
    ylabel(ax5a, 'Unicast Goodput (Mbps)');
    ylim(ax5a, [0, 41]);
    ax5a.YAxis(1).Color = pal.blue;

    yyaxis(ax5a, 'right');
    for k = 1:2
        [t_k, kk, ~] = extract_series(t5a, t5a.scheme == sch_5a(k), 'epoch_sec', 'k_ij');
        stairs(ax5a, t_k, kk, '--', 'Color', col_5a{k}, 'LineWidth', 1.6, 'DisplayName', [lbl_5a{k}, ' k(t)']);
    end
    ylabel(ax5a, 'Provisioned FEC Layers k(t)');
    ylim(ax5a, [0, 72]);
    ax5a.YAxis(2).Color = pal.orange;
    xlim(ax5a, [7, 75]);
    xlabel(ax5a, 'Simulation Time t (s)');
    title(ax5a, '(a) Burst Step-Down: v2 EWMA Recovery vs. v1 Boxcar Plateau');
    legend(ax5a, 'Location', 'southwest', 'FontSize', 6.5, 'NumColumns', 2);

    % 5(b): 3D Gauss-Markov & Mobility modes
    ax5b = nexttile(tl5, 2); hold(ax5b, 'on'); grid(ax5b, 'on'); box(ax5b, 'on');
    mob_keys = ["M1_static", "M2_walk", "M3_roam", "M4_mixed"];
    mob_lbls = {'M1 Static', 'M2 Walk', 'M3 Roam', 'M4 Mixed'};
    pol_keys = ["CG_QC", "NonSDN_N1_Static40", "NonSDN_N2_IGMP_E2E"];
    pol_lbls = {'CG-QC', 'N1 Static40', 'N2 IGMP E2E'};
    pol_cols = {pal.blue, pal.green, pal.orange};

    ug_5b = zeros(4, 3); ci_5b = zeros(4, 3); pf_5b = zeros(4, 3);
    for im = 1:4
        for ip = 1:3
            rw = t5b((t5b.mobility == mob_keys(im)) & (t5b.policy == pol_keys(ip)), :);
            ug_5b(im, ip) = rw.mean_unicastGoodputMbps(1);
            ci_5b(im, ip) = rw.ci95_unicastGoodputMbps(1);
            pf_5b(im, ip) = 100.0 * rw.mean_protectedCohortPostFecFail(1);
        end
    end
    yyaxis(ax5b, 'left');
    bh5b = bar(ax5b, 1:4, ug_5b, 0.72);
    for ip = 1:3
        bh5b(ip).FaceColor = pol_cols{ip};
        errorbar(ax5b, bh5b(ip).XEndPoints, ug_5b(:, ip), ci_5b(:, ip), 'k.', 'LineWidth', 1.0, 'HandleVisibility', 'off');
    end
    ylabel(ax5b, 'Residual Unicast Goodput (Mbps)');
    ylim(ax5b, [0, 38]);
    ax5b.YAxis(1).Color = pal.blue;

    yyaxis(ax5b, 'right');
    plot(ax5b, 1:4, pf_5b(:, 1), '-d',  'Color', pal.black,  'MarkerFaceColor', pal.blue,   'MarkerSize', 7.0, 'LineWidth', 1.6, 'DisplayName', 'CG-QC Fail (%)');
    plot(ax5b, 1:4, pf_5b(:, 2), '--^', 'Color', pal.purple, 'MarkerFaceColor', pal.purple, 'MarkerSize', 7.0, 'LineWidth', 1.5, 'DisplayName', 'N1 Fail (%)');
    ylabel(ax5b, 'Protected Post-FEC Block Fail (%)');
    ylim(ax5b, [0, 2.2]);
    ax5b.YAxis(2).Color = pal.purple;
    set(ax5b, 'XTick', 1:4, 'XTickLabel', mob_lbls);
    xlabel(ax5b, '3D Gauss-Markov Mobility Regime');
    title(ax5b, '(b) 3D Gauss-Markov & Intra-Wing Mobility Performance');
    legend(ax5b, [pol_lbls, {'CG-QC Fail (%)', 'N1 Fail (%)'}], 'Location', 'northwest', 'FontSize', 6.8, 'NumColumns', 2);

    % 5(c): Live AP 1 -> AP 2 Handover trajectory
    ax5c = nexttile(tl5, 3); hold(ax5c, 'on'); grid(ax5c, 'on'); box(ax5c, 'on');
    roam_rows = t5c(t5c.scenario == "roam_handover", :);
    [t_rm, idx_rm] = sort(roam_rows.t_sec);
    k_ap1 = roam_rows.mean_k_ap1(idx_rm);
    k_ap2 = roam_rows.mean_k_ap2(idx_rm);
    ug_rm = roam_rows.mean_unicast_mbps(idx_rm);
    ci_rm = roam_rows.ci95_unicast_mbps(idx_rm);

    yyaxis(ax5c, 'left');
    stairs(ax5c, t_rm, k_ap1, '-',  'Color', pal.blue,   'LineWidth', 2.0, 'DisplayName', 'k_{AP1}(t) (Source AP)');
    stairs(ax5c, t_rm, k_ap2, '--', 'Color', pal.orange, 'LineWidth', 2.0, 'DisplayName', 'k_{AP2}(t) (Target AP)');
    xline(ax5c, 23, ':k', 'LineWidth', 1.3, 'HandleVisibility', 'off');
    text(ax5c, 23.6, 46, 'AP1 Pruned', 'FontSize', 7.3, 'FontWeight', 'bold', 'Color', pal.blue);
    ylabel(ax5c, 'Per-AP FEC Layers k_{AP}(t)');
    ylim(ax5c, [0, 52]);
    ax5c.YAxis(1).Color = pal.blue;

    yyaxis(ax5c, 'right');
    valid_ug = ~isnan(ug_rm);
    plot_ci_band(ax5c, t_rm(valid_ug), ug_rm(valid_ug), ci_rm(valid_ug), pal.green, 0.16);
    plot(ax5c, t_rm(valid_ug), ug_rm(valid_ug), '-', 'Color', pal.green, 'LineWidth', 2.0, 'DisplayName', 'Unicast Goodput (Mbps)');
    ylabel(ax5c, 'Unicast Goodput (Mbps)');
    ylim(ax5c, [15, 45]);
    ax5c.YAxis(2).Color = pal.green;
    xlim(ax5c, [1, 55]);
    xlabel(ax5c, 'Trajectory Time t (s)');
    title(ax5c, '(c) Live AP 1 \rightarrow AP 2 Handover & Instant AP 1 Pruning');
    legend(ax5c, 'Location', 'southeast', 'FontSize', 7.2);

    % 5(d): Silent UE Departure at t=14 s
    ax5d = nexttile(tl5, 4); hold(ax5d, 'on'); grid(ax5d, 'on'); box(ax5d, 'on');
    sil_rows = t5c(t5c.scenario == "silent_departure", :);
    [t_s1, w_s1, ciw_s1] = extract_series(sil_rows, sil_rows.scheme == "Proposed_SoftStateLease", 't_sec', 'wired_mbps');
    [t_s2, w_s2, ciw_s2] = extract_series(sil_rows, sil_rows.scheme == "NonSDN_N2_IGMP_RFC4541", 't_sec', 'wired_mbps');
    [~,    u_s1, ciu_s1] = extract_series(sil_rows, sil_rows.scheme == "Proposed_SoftStateLease", 't_sec', 'unicast_mbps');
    [~,    u_s2, ciu_s2] = extract_series(sil_rows, sil_rows.scheme == "NonSDN_N2_IGMP_RFC4541", 't_sec', 'unicast_mbps');

    yyaxis(ax5d, 'left');
    plot_ci_band(ax5d, t_s1, w_s1, ciw_s1, pal.blue, 0.15);
    plot_ci_band(ax5d, t_s2, w_s2, ciw_s2, pal.orange, 0.15);
    plot(ax5d, t_s1, w_s1, '-',  'Color', pal.blue,   'LineWidth', 2.1, 'DisplayName', 'Soft-State Wired (Mbps)');
    plot(ax5d, t_s2, w_s2, '--', 'Color', pal.orange, 'LineWidth', 1.9, 'DisplayName', 'N2 IGMP 260s Wired (Mbps)');
    xline(ax5d, 14, ':k', 'LineWidth', 1.4, 'HandleVisibility', 'off');
    xline(ax5d, 31, '-.', 'Color', pal.green, 'LineWidth', 1.4, 'HandleVisibility', 'off');
    text(ax5d, 14.5, 13.8, 'UE Silent Exit', 'FontSize', 7.2, 'FontWeight', 'bold', 'Color', pal.black);
    text(ax5d, 31.6, 17.8, 'Lease Expiry (t=31s)', 'FontSize', 7.2, 'FontWeight', 'bold', 'Color', pal.green);
    ylabel(ax5d, 'Wired Core Multicast (Mbps)');
    ylim(ax5d, [0, 22.5]);
    ax5d.YAxis(1).Color = pal.blue;

    yyaxis(ax5d, 'right');
    plot_ci_band(ax5d, t_s1, u_s1, ciu_s1, pal.green, 0.14);
    plot_ci_band(ax5d, t_s2, u_s2, ciu_s2, pal.purple, 0.10);
    plot(ax5d, t_s1, u_s1, '-',  'Color', pal.green,  'LineWidth', 2.0, 'DisplayName', 'Soft-State Unicast (Mbps)');
    plot(ax5d, t_s2, u_s2, '-.', 'Color', pal.purple, 'LineWidth', 1.8, 'DisplayName', 'N2 IGMP Unicast (Mbps)');
    ylabel(ax5d, 'Residual Unicast Goodput (Mbps)');
    ylim(ax5d, [15, 56]);
    ax5d.YAxis(2).Color = pal.green;
    xlim(ax5d, [5, 55]);
    xlabel(ax5d, 'Time t (s)');
    title(ax5d, '(d) Silent UE Departure: 17 s Lease Pruning vs. 260 s IGMP GMI');
    legend(ax5d, 'Location', 'northwest', 'FontSize', 6.8, 'NumColumns', 2);

    title(tl5, 'NS-3 Exp 5: Non-Stationary Step-Down, 3D Gauss-Markov, Live Handover & Silent Pruning', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    export_to_both(fig5, 'fig_v2_ns3_exp5_fast_decay_3d_gm_silent_prune', out_dirs, brain_dir);
    close(fig5);

    fprintf('=== All 5 NS-3 v2 IEEE Figures Exported Successfully! Exp1a Zero-Cal RMSE=%.3f Mbps (MAPE=%.2f%%), RFC6330 vs GF(256) max|diff|=%.6f Mbps ===\n', ...
        out.exp1a_rmse_mbps, out.exp1a_mape_pct, out.exp2a_rfc_gf256_max_diff);
end

% =============================================================================
% LOCAL HELPER UTILITIES (100% BASE MATLAB)
% =============================================================================
function ensure_dir(d)
    if ~exist(d, 'dir')
        mkdir(d);
    end
end

function [x, y_mean, y_ci] = extract_series(tbl, mask, x_col, metric_name)
    sub = tbl(mask, :);
    [x, idx] = sort(double(sub.(x_col)));
    y_mean = double(sub.(['mean_', metric_name])(idx));
    y_ci   = double(sub.(['ci95_', metric_name])(idx));
    y_ci(isnan(y_ci)) = 0.0;
end

function plot_ci_band(ax, x, y, ci, col, alpha_val)
    if numel(x) < 2
        return;
    end
    x = x(:)'; y = y(:)'; ci = ci(:)';
    ci(isnan(ci)) = 0.0;
    fill(ax, [x, fliplr(x)], [y - ci, fliplr(y + ci)], col, ...
        'FaceAlpha', alpha_val, 'EdgeColor', 'none', 'HandleVisibility', 'off');
end

function export_to_both(fig, base_name, out_dirs, brain_dir)
    for ii = 1:numel(out_dirs)
        d = out_dirs{ii};
        exportgraphics(fig, fullfile(d, [base_name, '.png']), 'Resolution', 300);
        exportgraphics(fig, fullfile(d, [base_name, '.pdf']), 'ContentType', 'vector');
    end
    copyfile(fullfile(out_dirs{2}, [base_name, '.png']), fullfile(brain_dir, [base_name, '.png']));
end
