function out = plot_j1_tier1_matlab_figs3to5(show_fig)
%PLOT_J1_TIER1_MATLAB_FIGS3TO5 Render consolidated IEEE Figs. 3, 4, 5 from v3 CSVs.
%
%   out = PLOT_J1_TIER1_MATLAB_FIGS3TO5(show_fig) reads the locked v3 CSV
%   outputs in /home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v3/results/ and
%   renders three Tier-1 IEEE double-column publication figures (300-DPI PNG
%   and vector PDF) in /home/mr14aco/SDN_WiFi_Multicast_FEC/journal_1_writing/figures/,
%   mirroring the PNG previews to the brain artifact directory.
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    if nargin < 1 || isempty(show_fig)
        show_fig = false;
    end

    this_dir = fileparts(mfilename('fullpath'));
    repo_dir = fileparts(this_dir);
    csv_dir  = fullfile(repo_dir, 'matlab_v3', 'results');
    fig_dir  = fullfile(this_dir, 'figures');
    brain_dir = '/home/mr14aco/.gemini/antigravity/brain/358bcdd0-da13-4ad2-aff6-3884f1fb0d41';

    if ~exist(fig_dir, 'dir'),   mkdir(fig_dir);   end
    if ~exist(brain_dir, 'dir'), mkdir(brain_dir); end

    vis_str = 'off';
    if show_fig
        vis_str = 'on';
    end

    % Colorblind-safe Okabe-Ito IEEE palette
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

    f3_base = 'fig_j1_3_codec_coalescing_optionb';
    f4_base = 'fig_j1_4_mimo_pareto_protocol_families';
    f5_base = 'fig_j1_5_topologies_mc_controller_scale';

    render_fig3(csv_dir, fig_dir, brain_dir, f3_base, pal, vis_str);
    render_fig4(csv_dir, fig_dir, brain_dir, f4_base, pal, vis_str);
    render_fig5(csv_dir, fig_dir, brain_dir, f5_base, pal, vis_str);

    out = struct( ...
        'fig3_png', fullfile(fig_dir, [f3_base, '.png']), ...
        'fig3_pdf', fullfile(fig_dir, [f3_base, '.pdf']), ...
        'fig4_png', fullfile(fig_dir, [f4_base, '.png']), ...
        'fig4_pdf', fullfile(fig_dir, [f4_base, '.pdf']), ...
        'fig5_png', fullfile(fig_dir, [f5_base, '.png']), ...
        'fig5_pdf', fullfile(fig_dir, [f5_base, '.pdf']));
end

% =========================================================================
% FIGURE 3: CODEC FEASIBILITY, VBR/COALESCING LATENCY & LIVE OPTION B TRACE
% =========================================================================
function render_fig3(csv_dir, fig_dir, brain_dir, fig_base, pal, vis_str)
    T_max  = readtable(fullfile(csv_dir, 'v3_rs_vs_rq_max_throughput_and_crossovers.csv'));
    T_sl   = readtable(fullfile(csv_dir, 'v3_rs_vs_rq_matrix_summary_slices.csv'));
    T_vbr  = readtable(fullfile(csv_dir, 'v3_item2_vbr_blocking.csv'));
    T_lat  = readtable(fullfile(csv_dir, 'v3_item4_coalescing_latency.csv'));
    T_live = readtable(fullfile(csv_dir, 'v3_live_adaptive_trace.csv'));

    fig = new_ieee_figure('Fig. 3: Codec Feasibility, Coalescing Latency & Option B', ...
        [0.3, 0.3, 10.6, 3.35], vis_str);
    tl = tiledlayout(fig, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): RS_256 vs RaptorQ 2D Feasibility & Ceiling ---
    ax_a = nexttile(tl, 1);
    style_axes(ax_a);
    L_B = T_max.L_app_B;
    y_rs   = T_max.Max_Kbps_RS ./ 1e3;       % Mbps
    y_rq   = T_max.Max_Kbps_RQ ./ 1e3;       % Mbps
    y_coal = T_max.Max_Kbps_Coal_RS ./ 1e3;  % Mbps
    y_cpu  = min(y_rq, T_max.R_cross_CPU_kbps ./ 1e3);

    y_top = 15.0;
    fill(ax_a, [L_B; flipud(L_B)], [zeros(size(L_B)); flipud(y_cpu)], ...
        [0.85, 0.93, 0.98], 'EdgeColor', 'none', 'DisplayName', 'RS_{256} Wins (Air & CPU)');
    fill(ax_a, [L_B; flipud(L_B)], [y_cpu; flipud(y_rq)], ...
        [0.99, 0.91, 0.84], 'EdgeColor', 'none', 'DisplayName', 'RaptorQ Wins (CPU / N>255)');
    fill(ax_a, [L_B; flipud(L_B)], [y_rq; y_top * ones(size(L_B))], ...
        [0.92, 0.92, 0.92], 'EdgeColor', 'none', 'HandleVisibility', 'off');

    plot(ax_a, L_B, y_rq,   '--', 'Color', pal.orange, 'LineWidth', 1.7, ...
        'DisplayName', 'Max R_{src} (RaptorQ)');
    plot(ax_a, L_B, y_rs,   '-',  'Color', pal.blue,   'LineWidth', 1.7, ...
        'DisplayName', 'Max R_{src} (RS_{256})');
    plot(ax_a, L_B, y_coal, '-.', 'Color', pal.green,  'LineWidth', 1.6, ...
        'DisplayName', 'Coalesced RS_{256} (m\leq12)');
    plot(ax_a, L_B, y_cpu,  ':',  'Color', pal.black,  'LineWidth', 1.6, ...
        'DisplayName', 'R_{cross}^{CPU} Boundary');

    % Representative operating points from summary slices CSV
    sl_rq = T_sl(strcmp(T_sl.regime_label, 'RQ_Wins') & T_sl.L_app_B == 128 & T_sl.R_src_kbps == 3000, :);
    sl_rs = T_sl(strcmp(T_sl.regime_label, 'RS_Wins_Both') & T_sl.L_app_B == 1024 & T_sl.R_src_kbps == 3000, :);
    if ~isempty(sl_rq)
        plot(ax_a, sl_rq.L_app_B(1), sl_rq.R_src_kbps(1) / 1e3, '^', 'MarkerSize', 5.5, ...
            'MarkerFaceColor', pal.orange, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    end
    if ~isempty(sl_rs)
        plot(ax_a, sl_rs.L_app_B(1), sl_rs.R_src_kbps(1) / 1e3, 'o', 'MarkerSize', 5.5, ...
            'MarkerFaceColor', pal.blue, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    end

    text(ax_a, 240, 12.8, 'Saturated (>100%)', 'FontSize', 7.3, 'FontWeight', 'bold', 'Color', [0.35, 0.35, 0.35]);
    text(ax_a, 1080, 2.2, 'RS_{256} Wins', 'FontSize', 7.6, 'FontWeight', 'bold', ...
        'Color', pal.blue, 'HorizontalAlignment', 'center');
    text(ax_a, 960, 8.9, 'RaptorQ Wins', 'FontSize', 7.6, 'FontWeight', 'bold', ...
        'Color', pal.orange, 'HorizontalAlignment', 'center');

    xlim(ax_a, [1, 1500]);
    ylim(ax_a, [0, y_top]);
    xlabel(ax_a, 'Payload Size L_{app} (Bytes)', 'FontSize', 8.5);
    ylabel(ax_a, 'Pre-FEC Throughput R_{src} (Mbps)', 'FontSize', 8.5);
    title(ax_a, '(a) RS_{256} vs. RaptorQ 2D Feasibility', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_a, 'Location', 'northwest', 'FontSize', 6.7, 'Box', 'on');

    % --- Panel (b): Systematic Pass-Through Latency & VBR-3 Savings ---
    ax_b = nexttile(tl, 2);
    style_axes(ax_b);
    tb = T_lat.T_blk_ms;
    plot(ax_b, tb, T_lat.nonsys_p99_ms,  ':d',  'Color', pal.red,    'MarkerSize', 4.0, ...
        'MarkerFaceColor', pal.red,    'LineWidth', 1.5, 'DisplayName', 'Non-Sys p99 (Full Block)');
    plot(ax_b, tb, T_lat.sys_p99_ms,     '--^', 'Color', pal.purple, 'MarkerSize', 4.2, ...
        'MarkerFaceColor', pal.purple, 'LineWidth', 1.6, 'DisplayName', 'Sys. Pass-Thru p99');
    plot(ax_b, tb, T_lat.nonsys_mean_ms, '-.s', 'Color', pal.orange, 'MarkerSize', 4.0, ...
        'MarkerFaceColor', pal.orange, 'LineWidth', 1.5, 'DisplayName', 'Non-Sys Mean');
    plot(ax_b, tb, T_lat.sys_mean_ms,    '-o',  'Color', pal.blue,   'MarkerSize', 4.2, ...
        'MarkerFaceColor', pal.blue,   'LineWidth', 1.7, 'DisplayName', 'Sys. Pass-Thru Mean');
    plot(ax_b, tb, T_lat.sys_p50_ms,     '-v',  'Color', pal.green,  'MarkerSize', 4.2, ...
        'MarkerFaceColor', pal.green,  'LineWidth', 1.7, 'DisplayName', 'Sys. p50 = 5 ms (Flat)');

    yline(ax_b, T_lat.D_max_ms(1), ':', 'Color', pal.black, 'LineWidth', 1.4, 'HandleVisibility', 'off');
    text(ax_b, 28, T_lat.D_max_ms(1) + 7, sprintf('D_{max} = %.0f ms', T_lat.D_max_ms(1)), ...
        'FontSize', 7.2, 'FontWeight', 'bold', 'Color', pal.black);

    idx_v15 = find(T_vbr.Pi_VBR >= 1.49, 1, 'first');
    idx_v30 = find(T_vbr.Pi_VBR >= 3.00, 1, 'first');
    sav_lo  = T_vbr.airtime_saved_vs_pad_pct(idx_v15);
    sav_hi  = T_vbr.airtime_saved_vs_pad_pct(idx_v30);
    sav_max = T_vbr.airtime_saved_vs_pad_pct(end);
    vbr_box = sprintf('VBR-3 Chunk+Pack:\n-%.0f%% to -%.0f%% (\\Pi=1.5..3)\n-%.0f%% vs Pad @ \\Pi=6', ...
        sav_lo, sav_hi, sav_max);
    text(ax_b, 248, 56, vbr_box, 'HorizontalAlignment', 'right', 'VerticalAlignment', 'middle', ...
        'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);

    xlim(ax_b, [20, 255]);
    ylim(ax_b, [0, 278]);
    xlabel(ax_b, 'Block Coalescing Window T_{blk} (ms)', 'FontSize', 8.5);
    ylabel(ax_b, 'Packet Delivery Latency (ms)', 'FontSize', 8.5);
    title(ax_b, '(b) Pass-Through Latency & VBR-3 Savings', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_b, 'Location', 'northwest', 'FontSize', 6.6, 'Box', 'on');

    % --- Panel (c): Live Option B EWMA Trace ---
    ax_c = nexttile(tl, 3);
    style_axes(ax_c);
    ep   = T_live.epoch;
    cid  = T_live.codec_id;
    sw_idx = find(diff(cid) ~= 0);
    y_lim_c = max([T_live.cost_fixed_rs; T_live.cost_fixed_rq; T_live.cost_live]) * 1.28;

    if numel(sw_idx) >= 2
        ep_on  = ep(sw_idx(1) + 1);
        ep_off = ep(sw_idx(2) + 1);
        patch(ax_c, [ep_on, ep_off, ep_off, ep_on], [0, 0, y_lim_c, y_lim_c], ...
            [0.92, 0.96, 1.0], 'FaceAlpha', 0.65, 'EdgeColor', 'none', 'HandleVisibility', 'off');
        xline(ax_c, ep_on,  '--', 'Color', pal.purple, 'LineWidth', 1.3, 'HandleVisibility', 'off');
        xline(ax_c, ep_off, '--', 'Color', pal.purple, 'LineWidth', 1.3, 'HandleVisibility', 'off');
        text(ax_c, 0.5 * (ep_on + ep_off), 1.45, 'codec\_id = 1 (RQ)', ...
            'HorizontalAlignment', 'center', 'FontSize', 7.1, 'FontWeight', 'bold', 'Color', pal.purple);
    end

    plot(ax_c, ep, T_live.cost_fixed_rs, '-.', 'Color', pal.orange, 'LineWidth', 1.5, ...
        'DisplayName', 'Fixed RS_{256} (m=1)');
    plot(ax_c, ep, T_live.cost_fixed_rq, '--', 'Color', pal.green,  'LineWidth', 1.5, ...
        'DisplayName', 'Fixed RQ (m=1)');
    plot(ax_c, ep, T_live.cost_live,     '-',  'Color', pal.blue,   'LineWidth', 1.8, ...
        'DisplayName', 'Live Option B (RS\leftrightarrowRQ)');

    dtcam = max(T_live.tcam_rules) - min(T_live.tcam_rules);
    dfm   = max(T_live.cum_flowmod_codec_delta);
    text(ax_c, 36, y_lim_c * 0.52, sprintf('2-bit codec\\_id\n\\DeltaTCAM = %d (%d rules)\n\\DeltaFlowMod = %d', ...
        dtcam, T_live.tcam_rules(1), dfm), 'HorizontalAlignment', 'center', ...
        'FontSize', 6.9, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.97, 0.99, 1.0], 'EdgeColor', pal.blue);

    xlim(ax_c, [1, max(ep)]);
    ylim(ax_c, [0, y_lim_c]);
    xlabel(ax_c, 'Control Epoch t', 'FontSize', 8.5);
    ylabel(ax_c, 'Composite Cost (\rho_{mc} + T_{dec}/10^6 cyc)', 'FontSize', 8.5);
    title(ax_c, '(c) Live Option B EWMA Adaptation', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_c, 'Location', 'northeast', 'FontSize', 6.7, 'Box', 'on');

    save_ieee_figure(fig, fig_dir, brain_dir, fig_base);
    close(fig);
end

% =========================================================================
% FIGURE 4: MIMO STANDARDS, STATIC PARETO, DECOMPOSITION & PROTOCOL FAMILIES
% =========================================================================
function render_fig4(csv_dir, fig_dir, brain_dir, fig_base, pal, vis_str)
    T_mimo = readtable(fullfile(csv_dir, 'v3_item3_wifi_standards_mimo.csv'));
    T_par  = readtable(fullfile(csv_dir, 'v3_tuned_static_pareto.csv'));
    T_n2v  = readtable(fullfile(csv_dir, 'v3_n2plus_and_vlan_benchmarks.csv'));
    T_n67  = readtable(fullfile(csv_dir, 'v3_n6_n7_baselines.csv'));

    fig = new_ieee_figure('Fig. 4: MIMO Standards, Pareto Frontier & Protocol Families', ...
        [0.3, 0.3, 9.6, 6.2], vis_str);
    tl = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Multi-Standard 802.11a/n/ac/ax Unicast Reclamation ---
    ax_a = nexttile(tl, 1);
    style_axes(ax_a);
    stds = {'802.11a', '802.11n_1x1', '802.11n_2x2', '802.11ac_2x2', '802.11ax_2x2', '802.11ax_4x4'};
    std_lbls = {'11a 1x1', '11n 1x1', '11n 2x2', '11ac 2x2', '11ax 2x2', '11ax 4x4'};
    pols = {'Policy_CG_QC', 'Oracle_Tuned_Static_x_star', 'Airtime_Matched_Static_x_eq', 'N4_InAP_M2U'};
    nS = numel(stds);
    nP = numel(pols);
    bw_mat = zeros(nS, nP);
    pf_eq  = zeros(nS, 1);

    T_std = T_mimo(strcmp(T_mimo.row_type, 'standard_comparison'), :);
    for is = 1:nS
        for ip = 1:nP
            row = T_std(strcmp(T_std.standard, stds{is}) & strcmp(T_std.policy, pols{ip}), :);
            bw_mat(is, ip) = row.reclaimed_uc_mbps(1);
            if ip == 3
                pf_eq(is) = row.worst_p_fail(1);
            end
        end
    end

    bh_a = bar(ax_a, 1:nS, bw_mat, 0.82);
    bh_a(1).FaceColor = pal.blue;
    bh_a(2).FaceColor = pal.orange;
    bh_a(3).FaceColor = pal.sky;
    bh_a(4).FaceColor = pal.red;
    bh_a(1).DisplayName = 'Proposed SDN CG-QC';
    bh_a(2).DisplayName = 'Oracle Static x*%';
    bh_a(3).DisplayName = 'Airtime-Eq x_{eq}% (SLA Fail)';
    bh_a(4).DisplayName = 'N4 In-AP M2U (0 Mbps)';

    % Mark N4 M2U zero collapse cleanly on baseline
    plot(ax_a, (1:nS) + 0.28, zeros(1, nS) + 2.0, 'v', 'MarkerSize', 4.5, ...
        'MarkerFaceColor', pal.red, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    text(ax_a, 2.5, 162, sprintf('x_{eq}%% SLA FAIL: P_{blk}=%.0f%%..%.0f%% >> 0.1%%\nN4 M2U = 0 Mbps (Unicast Collapse)', ...
        100 * min(pf_eq), 100 * max(pf_eq)), 'HorizontalAlignment', 'center', ...
        'FontSize', 6.9, 'FontWeight', 'bold', 'Color', pal.red, ...
        'BackgroundColor', [1.0, 0.97, 0.97], 'EdgeColor', pal.red);

    set(ax_a, 'XTick', 1:nS, 'XTickLabel', std_lbls, 'XTickLabelRotation', 12);
    ylim(ax_a, [0, max(bw_mat(:)) * 1.18]);
    ylabel(ax_a, 'Reclaimed Unicast Goodput (Mbps)', 'FontSize', 8.5);
    title(ax_a, '(a) 802.11a/n/ac/ax (1x1..4x4) Unicast Reclamation', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_a, 'Location', 'northwest', 'FontSize', 6.8, 'Box', 'on');

    % --- Panel (b): 0%..85% Non-SDN Static Pareto Frontier (802.11ax 4x4) ---
    ax_b = nexttile(tl, 2);
    style_axes(ax_b);
    T_sw  = T_par(strcmp(T_par.row_type, 'static_sweep') & strcmp(T_par.standard, '802.11ax_4x4'), :);
    T_pol = T_par(strcmp(T_par.row_type, 'policy_summary') & strcmp(T_par.standard, '802.11ax_4x4'), :);

    r_cg   = T_pol(strcmp(T_pol.policy_or_point, 'Policy_CG_QC'), :);
    r_star = T_pol(strcmp(T_pol.policy_or_point, 'Oracle_Tuned_Static_x_star'), :);
    r_eq   = T_pol(strcmp(T_pol.policy_or_point, 'Airtime_Matched_Static_x_eq'), :);

    patch(ax_b, [170, 228, 228, 170], [1e-5, 1e-5, 1e-3, 1e-3], ...
        [0.88, 0.97, 0.90], 'FaceAlpha', 0.55, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    semilogy(ax_b, T_sw.mean_uc_mbps, max(1e-5, T_sw.worst_p_fail), '-o', ...
        'Color', pal.blue, 'MarkerSize', 3.4, 'MarkerFaceColor', pal.blue, ...
        'LineWidth', 1.7, 'DisplayName', 'Static Sweep (0%..85.7%)');
    yline(ax_b, 1e-3, ':', 'Color', pal.black, 'LineWidth', 1.4, ...
        'DisplayName', 'SLA Target \epsilon_{blk} = 10^{-3}');

    plot(ax_b, r_star.mean_uc_mbps, r_star.worst_p_fail, 's', 'MarkerSize', 7.5, ...
        'MarkerFaceColor', pal.orange, 'MarkerEdgeColor', 'k', ...
        'DisplayName', sprintf('Oracle x* = %.1f%% (%.1f Mbps)', r_star.fec_pct, r_star.mean_uc_mbps));
    plot(ax_b, r_eq.mean_uc_mbps, r_eq.worst_p_fail, 'd', 'MarkerSize', 7.5, ...
        'MarkerFaceColor', pal.sky, 'MarkerEdgeColor', 'k', ...
        'DisplayName', sprintf('Airtime-Eq x_{eq} = %.1f%% (%.1f%% Fail)', r_eq.fec_pct, 100 * r_eq.worst_p_fail));
    plot(ax_b, r_cg.mean_uc_mbps, r_cg.worst_p_fail, 'p', 'MarkerSize', 11.5, ...
        'MarkerFaceColor', pal.green, 'MarkerEdgeColor', 'k', ...
        'DisplayName', sprintf('Proposed SDN CG-QC (%.1f Mbps)', r_cg.mean_uc_mbps));

    text(ax_b, r_cg.mean_uc_mbps + 1.8, r_cg.worst_p_fail * 0.42, ...
        sprintf('CG-QC Strictly Outside\nStatic Pareto (+%.1f Mbps)', r_cg.mean_uc_mbps - r_star.mean_uc_mbps), ...
        'HorizontalAlignment', 'left', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.green);
    text(ax_b, 226, 2.5e-5, 'SLA-Compliant (\leq 10^{-3})', 'HorizontalAlignment', 'right', ...
        'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.green);

    set(ax_b, 'YScale', 'log');
    xlim(ax_b, [172, 227]);
    ylim(ax_b, [1.5e-5, 2.0]);
    xlabel(ax_b, 'Mean Reclaimed Unicast Goodput (Mbps)', 'FontSize', 8.5);
    ylabel(ax_b, 'Worst-(AP, Epoch) P_{blk} [Log]', 'FontSize', 8.5);
    title(ax_b, '(b) Static Pareto Frontier (802.11ax 4x4)', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_b, 'Location', 'southwest', 'FontSize', 6.5, 'Box', 'on');

    % --- Panel (c): Temporal vs Spatial Decomposition + N5b VLAN Blow-Up ---
    ax_c = nexttile(tl, 3);
    style_axes(ax_c);
    T_ax4_p = T_par(strcmp(T_par.row_type, 'policy_summary') & strcmp(T_par.standard, '802.11ax_4x4'), :);
    T_n2_p  = T_par(strcmp(T_par.row_type, 'policy_summary') & strcmp(T_par.standard, '802.11n_2x2'), :);

    lad_ax4 = [ ...
        get_pol_uc(T_ax4_p, 'Oracle_Tuned_Static_x_star'), ...
        get_pol_uc(T_ax4_p, 'N2_plus_Smart_Tx'), ...
        get_pol_uc(T_ax4_p, 'Policy_CG_QC')];
    lad_n2  = [ ...
        get_pol_uc(T_n2_p, 'Oracle_Tuned_Static_x_star'), ...
        get_pol_uc(T_n2_p, 'N2_plus_Smart_Tx'), ...
        get_pol_uc(T_n2_p, 'Policy_CG_QC')];

    bh_c = bar(ax_c, 1:2, [lad_ax4; lad_n2], 0.72);
    bh_c(1).FaceColor = pal.orange;
    bh_c(2).FaceColor = pal.purple;
    bh_c(3).FaceColor = pal.blue;
    bh_c(1).DisplayName = 'Oracle Static x*% (Baseline)';
    bh_c(2).DisplayName = 'N2+ Smart-Tx (Temporal Only)';
    bh_c(3).DisplayName = 'SDN CG-QC (Temporal + Spatial)';

    lbl_mats = [lad_ax4; lad_n2];
    x_offs   = [-0.22, 0.0, 0.22];
    for ig = 1:2
        for jb = 1:3
            text(ax_c, ig + x_offs(jb), lbl_mats(ig, jb) + 3.5, sprintf('%.1f', lbl_mats(ig, jb)), ...
                'HorizontalAlignment', 'center', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.black);
        end
    end

    T_w64 = T_n2v(strcmp(T_n2v.row_type, 'wired_scaling_A') & T_n2v.x_param == 64, :);
    n5b_a64 = T_w64.metric1(1);
    sdn_a64 = T_w64.metric2(1);
    ratio64 = n5b_a64 / sdn_a64;
    vlan_box = sprintf(['N5b Per-AP VLAN Blow-Up (A=64):\n' ...
        'Wired Ingress = %.0f Mbps (%.1fx Mode 1 %.1f Mbps)\n' ...
        '11ax Gain: +%.1f Temporal, +%.1f Spatial Mbps'], ...
        n5b_a64, ratio64, sdn_a64, lad_ax4(2) - lad_ax4(1), lad_ax4(3) - lad_ax4(2));
    text(ax_c, 1.98, 178, vlan_box, 'HorizontalAlignment', 'center', 'VerticalAlignment', 'middle', ...
        'FontSize', 6.7, 'FontWeight', 'bold', 'Color', pal.red, ...
        'BackgroundColor', [1.0, 0.97, 0.96], 'EdgeColor', pal.red);

    set(ax_c, 'XTick', 1:2, 'XTickLabel', {'802.11ax 4x4', '802.11n 2x2'});
    ylim(ax_c, [0, 245]);
    ylabel(ax_c, 'Mean Reclaimed Unicast Goodput (Mbps)', 'FontSize', 8.5);
    title(ax_c, '(c) Temporal vs. Spatial Decomposition & VLAN Blow-Up', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_c, 'Location', 'northeast', 'FontSize', 6.7, 'Box', 'on');

    % --- Panel (d): Audience Scaling vs N4 M2U, N6a, N6b & N7b ---
    ax_d = nexttile(tl, 4);
    style_axes(ax_d);
    T_aud = T_n67(strcmp(T_n67.row_type, 'audience_scaling'), :);
    nue = T_aud.x_param;
    % metric1=CG-QC, metric2=N6b Hybrid NACK, metric3=N6a Coded NORM,
    % metric5=N7b GCR-BA Poll, metric6=N4 M2U
    plot(ax_d, nue, T_aud.metric1, '-o',  'Color', pal.blue,   'MarkerSize', 4.5, ...
        'MarkerFaceColor', pal.blue,   'LineWidth', 1.8, 'DisplayName', 'Proposed SDN CG-QC (O(1))');
    plot(ax_d, nue, T_aud.metric3, '--s', 'Color', pal.green,  'MarkerSize', 4.2, ...
        'MarkerFaceColor', pal.green,  'LineWidth', 1.6, 'DisplayName', 'N6a (RFC 5740 NORM, Coded)');
    plot(ax_d, nue, T_aud.metric2, '-.^', 'Color', pal.orange, 'MarkerSize', 4.5, ...
        'MarkerFaceColor', pal.orange, 'LineWidth', 1.7, 'DisplayName', 'N6b (Unicast NACK Hybrid)');
    plot(ax_d, nue, T_aud.metric5, ':d',  'Color', pal.purple, 'MarkerSize', 4.2, ...
        'MarkerFaceColor', pal.purple, 'LineWidth', 1.6, 'DisplayName', 'N7b (802.11aa GCR-BA)');
    plot(ax_d, nue, T_aud.metric6, '-v',  'Color', pal.red,    'MarkerSize', 4.2, ...
        'MarkerFaceColor', pal.red,    'LineWidth', 1.6, 'DisplayName', 'N4 (802.11aa M2U)');

    % Locate crossover where CG-QC surpasses N6b
    diff_cg_n6b = T_aud.metric1 - T_aud.metric2;
    ic = find(diff_cg_n6b >= 0, 1, 'first');
    if ~isempty(ic) && ic > 1
        frac = -diff_cg_n6b(ic - 1) / (diff_cg_n6b(ic) - diff_cg_n6b(ic - 1));
        n_cr = nue(ic - 1) + frac * (nue(ic) - nue(ic - 1));
        y_cr = T_aud.metric1(ic - 1) + frac * (T_aud.metric1(ic) - T_aud.metric1(ic - 1));
        plot(ax_d, n_cr, y_cr, 'p', 'MarkerSize', 9.5, 'MarkerFaceColor', pal.amber, ...
            'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
        text(ax_d, n_cr + 4, y_cr + 22, sprintf('CG > N6b\n(N_{UE}\\approx%.1f)', n_cr), ...
            'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.black);
    end

    xlim(ax_d, [0, 124]);
    ylim(ax_d, [-8, 360]);
    xlabel(ax_d, 'Co-Channel Audience Density N_{UE} (802.11ax 4x4)', 'FontSize', 8.5);
    ylabel(ax_d, 'Free Unicast Goodput (Mbps)', 'FontSize', 8.5);
    title(ax_d, '(d) Audience Scaling vs. N4, N6a, N6b & N7b', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_d, 'Location', 'northeast', 'FontSize', 6.5, 'Box', 'on');

    save_ieee_figure(fig, fig_dir, brain_dir, fig_base);
    close(fig);
end

% =========================================================================
% FIGURE 5: 6 REFERENCE TOPOLOGIES, 1,000-GRAPH MC & CONTROLLER SCALING
% =========================================================================
function render_fig5(csv_dir, fig_dir, brain_dir, fig_base, pal, vis_str)
    T_ref  = readtable(fullfile(csv_dir, 'v3_reference_topologies_metrics.csv'));
    T_mc   = readtable(fullfile(csv_dir, 'v3_monte_carlo_1000_topologies_summary.csv'));
    T_ctrl = readtable(fullfile(csv_dir, 'v3_controller_scalability.csv'));

    fig = new_ieee_figure('Fig. 5: Topologies, 1,000-Graph MC & Controller Scaling', ...
        [0.3, 0.3, 10.6, 3.35], vis_str);
    tl = tiledlayout(fig, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): 6 IEEE / Topology-Zoo Reference Networks ---
    ax_a = nexttile(tl, 1);
    style_axes(ax_a);
    order_names = {'TIA942_3Tier_Campus', 'Clos_k4_LeafSpine', 'COST239_Europe', ...
                   'GEANT_Europe', 'NSFNET_T3', 'Abilene_Internet2'};
    short_names = {'TIA-942', 'Clos k=4', 'COST239', 'GÉANT', 'NSFNET', 'Abilene'};
    nR = numel(order_names);
    bw_mat = zeros(nR, 5);
    sav_vec = zeros(nR, 1);
    tcam_al = zeros(nR, 1);
    tcam_ex = zeros(nR, 1);

    for ir = 1:nR
        row = T_ref(strcmp(T_ref.name, order_names{ir}), :);
        bw_mat(ir, :) = [row.bw_mode1_mbps(1), row.bw_mode0_mbps(1), row.bw_n2plus_mbps(1), ...
                         row.bw_edge_mbps(1), row.bw_n5b_mbps(1)];
        sav_vec(ir) = row.pruning_sav_pct(1);
        tcam_al(ir) = row.max_tcam_aligned(1);
        tcam_ex(ir) = row.max_tcam_exact(1);
    end

    bh_a = bar(ax_a, 1:nR, bw_mat, 0.82);
    bh_a(1).FaceColor = pal.blue;
    bh_a(2).FaceColor = pal.sky;
    bh_a(3).FaceColor = pal.purple;
    bh_a(4).FaceColor = pal.amber;
    bh_a(5).FaceColor = pal.orange;
    bh_a(1).DisplayName = 'Mode 1';
    bh_a(2).DisplayName = 'Mode 0';
    bh_a(3).DisplayName = 'N2+ Smart-Tx';
    bh_a(4).DisplayName = 'Edge-Only';
    bh_a(5).DisplayName = 'N5b VLAN';

    for ir = 1:nR
        text(ax_a, ir - 0.27, bw_mat(ir, 1) + 12, sprintf('-%.0f%%', sav_vec(ir)), ...
            'HorizontalAlignment', 'center', 'FontSize', 6.3, 'FontWeight', 'bold', 'Color', pal.blue);
    end
    text(ax_a, 3.0, max(bw_mat(:)) * 0.72, ...
        sprintf('Aligned CIDR TCAM: %d-%d << %d Exact', min(tcam_al), max(tcam_al), max(tcam_ex)), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.7, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);

    set(ax_a, 'XTick', 1:nR, 'XTickLabel', short_names, 'XTickLabelRotation', 15);
    ylim(ax_a, [0, max(bw_mat(:)) * 1.32]);
    ylabel(ax_a, 'Wired Fabric Load (Mbps, S=4)', 'FontSize', 8.5);
    title(ax_a, '(a) 6 IEEE/Topology-Zoo Wired Loads', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_a, 'Location', 'northwest', 'FontSize', 6.2, 'NumColumns', 2, 'Box', 'on');

    % --- Panel (b): 1,000-Graph Monte Carlo Core Pruning Savings ---
    ax_b = nexttile(tl, 2);
    style_axes(ax_b);
    fam_keys = {'Waxman_Campus', 'Waxman_Metro', 'Barabasi_Albert', 'Perturbed_Hier_Campus'};
    fam_lbls = {'Waxman\newlineCampus', 'Waxman\newlineMetro', 'Barabási–\newlineAlbert', 'Perturbed\newlineCampus'};
    nF = numel(fam_keys);

    h_iqr = gobjects(1);
    h_mn  = gobjects(1);
    h_p95 = gobjects(1);
    h_mx  = gobjects(1);
    for jf = 1:nF
        row = T_mc(strcmp(T_mc.family, fam_keys{jf}), :);
        med = row.sav_median_pct(1);
        iqr = row.sav_iqr_pct(1);
        mn  = row.sav_mean_pct(1);
        p95 = row.sav_p95_pct(1);
        mx  = row.sav_max_pct(1);
        q_lo = med - 0.5 * iqr;
        q_hi = med + 0.5 * iqr;

        plot(ax_b, [jf, jf], [q_hi, mx], '-', 'Color', pal.black, 'LineWidth', 1.2, 'HandleVisibility', 'off');
        h_p = patch(ax_b, [jf - 0.22, jf + 0.22, jf + 0.22, jf - 0.22], [q_lo, q_lo, q_hi, q_hi], ...
            pal.sky, 'FaceAlpha', 0.65, 'EdgeColor', pal.blue, 'LineWidth', 1.3);
        plot(ax_b, [jf - 0.22, jf + 0.22], [med, med], '-', 'Color', pal.black, 'LineWidth', 1.6, 'HandleVisibility', 'off');
        h1 = plot(ax_b, jf, mn,  'o', 'MarkerSize', 5.5, 'MarkerFaceColor', pal.blue,   'MarkerEdgeColor', 'k');
        h2 = plot(ax_b, jf, p95, '^', 'MarkerSize', 5.5, 'MarkerFaceColor', pal.orange, 'MarkerEdgeColor', 'k');
        h3 = plot(ax_b, jf, mx,  's', 'MarkerSize', 5.0, 'MarkerFaceColor', pal.green,  'MarkerEdgeColor', 'k');
        if jf == 1
            h_iqr = h_p;
            h_mn  = h1;
            h_p95 = h2;
            h_mx  = h3;
        end
    end

    row_all = T_mc(strcmp(T_mc.family, 'ALL_1000_MC'), :);
    yline(ax_b, row_all.sav_mean_pct(1), '--', 'Color', pal.blue, 'LineWidth', 1.2, 'HandleVisibility', 'off');
    text(ax_b, 2.5, 21.8, ...
        sprintf('100%% Prop. 10 Compliant (%d/1,000)\nOverall Mean = %.1f%% | Max CIDR = %d << %d', ...
        round(10 * row_all.prop10_compliance_pct(1)), row_all.sav_mean_pct(1), ...
        row_all.worst_tcam_aligned(1), row_all.worst_tcam_exact(1)), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.green, ...
        'BackgroundColor', [0.95, 0.99, 0.96], 'EdgeColor', pal.green);

    set(ax_b, 'XTick', 1:nF, 'XTickLabel', fam_lbls);
    xlim(ax_b, [0.4, 4.6]);
    ylim(ax_b, [20.0, 32.8]);
    ylabel(ax_b, 'Core Bandwidth Saved vs. Edge-Only (%)', 'FontSize', 8.5);
    title(ax_b, '(b) 1,000-Graph MC Core Pruning Savings', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_b, [h_iqr, h_mn, h_p95, h_mx], {'IQR (Med \pm IQR/2)', 'Mean', 'p95', 'Max'}, ...
        'Location', 'northwest', 'FontSize', 6.6, 'NumColumns', 2, 'Box', 'on');

    % --- Panel (c): Timed O(1)-UE Controller Compute Scalability ---
    ax_c = nexttile(tl, 3);
    style_axes(ax_c);
    T_ap = T_ctrl(strcmp(T_ctrl.row_type, 'ap_scaling'), :);
    T_ue = T_ctrl(strcmp(T_ctrl.row_type, 'ue_scaling'), :);
    ix = 1:height(T_ap);

    semilogy(ax_c, ix, T_ap.time_all_ms, '--s', 'Color', pal.orange, 'MarkerSize', 4.5, ...
        'MarkerFaceColor', pal.orange, 'LineWidth', 1.6, 'DisplayName', 'AP Sweep: All-UE');
    semilogy(ax_c, ix, T_ap.time_k30_ms, '-o',  'Color', pal.blue,   'MarkerSize', 4.5, ...
        'MarkerFaceColor', pal.blue,   'LineWidth', 1.8, 'DisplayName', 'AP Sweep: K=30 CIDR');
    semilogy(ax_c, ix, T_ue.time_all_ms, '-.^', 'Color', pal.purple, 'MarkerSize', 4.5, ...
        'MarkerFaceColor', pal.purple, 'LineWidth', 1.6, 'DisplayName', 'UE Sweep: All-UE (A=64)');
    semilogy(ax_c, ix, T_ue.time_k30_ms, '-d',  'Color', pal.green,  'MarkerSize', 4.5, ...
        'MarkerFaceColor', pal.green,  'LineWidth', 1.8, 'DisplayName', 'UE Sweep: K=30 [O(1)]');

    budget_ms = T_ap.aux_param(1) * 0 + 500.0; % 500 ms SDN epoch budget (aux_k30 = 500)
    if any(T_ap.aux_k30 > 0)
        budget_ms = T_ap.aux_k30(1);
    end
    yline(ax_c, budget_ms, ':', 'Color', pal.red, 'LineWidth', 1.6, ...
        'DisplayName', sprintf('Epoch Budget = %.0f ms', budget_ms));

    text(ax_c, 5.1, 34, sprintf('Max K=30: %.2f ms (A=256)\nO(1)-UE: %.2f-%.2f ms << %.0f ms', ...
        max(T_ap.time_k30_ms), min(T_ue.time_k30_ms), max(T_ue.time_k30_ms), budget_ms), ...
        'HorizontalAlignment', 'center', 'FontSize', 6.7, 'FontWeight', 'bold', 'Color', pal.blue, ...
        'BackgroundColor', [0.96, 0.98, 1.0], 'EdgeColor', pal.blue);

    xt_lbls = cell(numel(ix), 1);
    for k = 1:numel(ix)
        xt_lbls{k} = sprintf('%d\\newline%.1fk', T_ap.scale_x(k), T_ue.scale_x(k) / 1e3);
    end
    set(ax_c, 'YScale', 'log', 'XTick', ix, 'XTickLabel', xt_lbls);
    xlim(ax_c, [0.7, numel(ix) + 0.3]);
    ylim(ax_c, [0.18, 4800]);
    xlabel(ax_c, 'Scale Tier: APs A (top) / Total UEs U (bottom)', 'FontSize', 8.5);
    ylabel(ax_c, 'Controller Epoch Time (ms) [Log]', 'FontSize', 8.5);
    title(ax_c, '(c) Timed O(1)-UE Controller Compute Scale', 'FontSize', 9.0, 'FontWeight', 'bold');
    legend(ax_c, 'Location', 'northwest', 'FontSize', 6.2, 'NumColumns', 2, 'Box', 'on');

    save_ieee_figure(fig, fig_dir, brain_dir, fig_base);
    close(fig);
end

% =========================================================================
% SHARED HELPERS
% =========================================================================
function fig = new_ieee_figure(fig_name, pos_in, vis_str)
    fig = figure('Name', fig_name, 'Color', 'w', 'Units', 'inches', ...
        'Position', pos_in, 'Visible', vis_str);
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

function uc_val = get_pol_uc(T_sub, pol_name)
    row = T_sub(strcmp(T_sub.policy_or_point, pol_name), :);
    uc_val = row.mean_uc_mbps(1);
end

function save_ieee_figure(fig, fig_dir, brain_dir, fig_base)
    png_path = fullfile(fig_dir, [fig_base, '.png']);
    pdf_path = fullfile(fig_dir, [fig_base, '.pdf']);
    exportgraphics(fig, png_path, 'Resolution', 300);
    exportgraphics(fig, pdf_path, 'ContentType', 'vector');
    copyfile(png_path, fullfile(brain_dir, [fig_base, '.png']));
end
