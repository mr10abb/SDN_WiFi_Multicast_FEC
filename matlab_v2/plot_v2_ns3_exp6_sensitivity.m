function out = plot_v2_ns3_exp6_sensitivity(show_fig)
%PLOT_V2_NS3_EXP6_SENSITIVITY Render Exp 6 parameter-sensitivity figure from NS-3 v2 CSVs.
%
%   out = PLOT_V2_NS3_EXP6_SENSITIVITY(show_fig) reads the 3 Exp 6 sensitivity CSV
%   datasets in /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/experiments/results_v2/:
%     - exp_v2_6a_subsampling_wilks_vs_ecdf.csv
%     - exp_v2_6b_congestion_guard_slider.csv
%     - exp_v2_6c_layer_spacing_shapes.csv
%   and exports a 2x2 publication-grade IEEE figure (300 DPI PNG + vector PDF) to:
%     - /home/mr14aco/SDN_WiFi_Multicast_FEC/journal_1_writing/figures/
%     - /home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v2/results/
%   plus copies the PNG preview to the brain artifact directory.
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

    % Okabe-Ito colorblind-safe IEEE palette (matching plot_v2_ns3_all_experiments.m)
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

    t6a = readtable(fullfile(csv_dir, 'exp_v2_6a_subsampling_wilks_vs_ecdf.csv'), 'TextType', 'string');
    t6b = readtable(fullfile(csv_dir, 'exp_v2_6b_congestion_guard_slider.csv'), 'TextType', 'string');
    t6c = readtable(fullfile(csv_dir, 'exp_v2_6c_layer_spacing_shapes.csv'), 'TextType', 'string');

    fig = figure('Name', 'Exp 6: Parameter Sensitivity (Sub-Sampling, Guard & Layer Spacing)', ...
        'Color', 'w', 'Position', [40, 40, 1340, 920], 'Visible', vis_str);
    tl = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % =========================================================================
    % PANEL (a): SUB-SAMPLING REPORTING FRACTION (exp_v2_6a)
    % =========================================================================
    ax_a = nexttile(tl, 1); hold(ax_a, 'on'); grid(ax_a, 'on'); box(ax_a, 'on');
    m_6a    = ["Proposed_Wilks_Burst_HD", "Wilks_OrderStat_Only", "Raw_ECDF"];
    lbl_6a  = {'Proposed (Wilks+Burst+HD)', 'Wilks Order-Stat Only', 'Raw ECDF'};
    col_6a  = {pal.blue, pal.green, pal.orange};
    mk_6a   = {'o', 's', '^'};
    off_6a  = [-1.5, 0.0, 1.5];

    yyaxis(ax_a, 'left');
    for k = 1:3
        [xp, pf_m, pf_ci] = extract_series(t6a, t6a.method == m_6a(k), 'sample_prob', 'protectedCohortPostFecFail');
        errorbar(ax_a, 100.0 * xp + off_6a(k), 100.0 * pf_m, 100.0 * pf_ci, ['-' mk_6a{k}], ...
            'Color', col_6a{k}, 'MarkerFaceColor', col_6a{k}, 'MarkerSize', 6.0, ...
            'LineWidth', 1.9, 'DisplayName', [lbl_6a{k} ' Fail (%)']);
    end
    ylabel(ax_a, 'Protected 90%-Cohort Post-FEC Fail (%)');
    ylim(ax_a, [0, 4.5]);
    ax_a.YAxis(1).Color = pal.blue;

    yyaxis(ax_a, 'right');
    for k = 1:3
        [xp, uc_m, uc_ci] = extract_series(t6a, t6a.method == m_6a(k), 'sample_prob', 'unicastGoodputMbps');
        errorbar(ax_a, 100.0 * xp + off_6a(k), uc_m, uc_ci, ['--' mk_6a{k}], ...
            'Color', col_6a{k}, 'MarkerFaceColor', 'w', 'MarkerSize', 6.0, ...
            'LineWidth', 1.6, 'DisplayName', [lbl_6a{k} ' Unicast (Mbps)']);
    end
    ylabel(ax_a, 'Co-Channel Unicast Goodput (Mbps)');
    ylim(ax_a, [22, 36.5]);
    ax_a.YAxis(2).Color = pal.black;
    set(ax_a, 'XTick', [20, 40, 60, 80, 100]);
    xlim(ax_a, [14, 106]);
    xlabel(ax_a, 'Feedback Reporting Probability \pi_{fb} (%)');
    title(ax_a, '(a) Feedback Sub-Sampling Sensitivity (\gamma = 0.90)');
    legend(ax_a, 'Location', 'northwest', 'FontSize', 6.5, 'NumColumns', 2);

    % =========================================================================
    % PANEL (b): CONGESTION GUARD SLIDER AT S = 6 (exp_v2_6b)
    % =========================================================================
    ax_b = nexttile(tl, 2); hold(ax_b, 'on'); grid(ax_b, 'on'); box(ax_b, 'on');
    gm_keys = ["CG_QC_MuGuard08", "CG_QC_MuGuard00"];
    gm_lbls = {'CG-QC (\mu_{guard}=0.08)', 'CG-QC (\mu_{guard}=0.00)'};
    gm_cols = {pal.blue, pal.green};
    gm_mks  = {'o', 's'};
    off_6b  = [-0.6, 0.6];

    uncap_row = t6b(t6b.guard_mode == "Uncapped_PolicyA", :);
    uncap_uc   = uncap_row.mean_unicastGoodputMbps(1);
    uncap_fail = 100.0 * uncap_row.mean_protectedCohortPostFecFail(1);

    yyaxis(ax_b, 'left');
    for k = 1:2
        [xr, uc_m, uc_ci] = extract_series(t6b, t6b.guard_mode == gm_keys(k), 'rho_uc_min', 'unicastGoodputMbps');
        errorbar(ax_b, 100.0 * xr + off_6b(k), uc_m, uc_ci, ['-' gm_mks{k}], ...
            'Color', gm_cols{k}, 'MarkerFaceColor', gm_cols{k}, 'MarkerSize', 6.5, ...
            'LineWidth', 2.0, 'DisplayName', [gm_lbls{k} ' Unicast']);
    end
    yline(ax_b, uncap_uc, '--', 'Color', pal.black, 'LineWidth', 1.4, ...
        'DisplayName', sprintf('Uncapped Policy A (%.2f Mbps)', uncap_uc));
    ylabel(ax_b, 'Co-Channel Unicast Goodput (Mbps)');
    ylim(ax_b, [6, 32]);
    ax_b.YAxis(1).Color = pal.blue;

    yyaxis(ax_b, 'right');
    for k = 1:2
        [xr, pf_m, pf_ci] = extract_series(t6b, t6b.guard_mode == gm_keys(k), 'rho_uc_min', 'protectedCohortPostFecFail');
        errorbar(ax_b, 100.0 * xr + off_6b(k), 100.0 * pf_m, 100.0 * pf_ci, ['--' gm_mks{k}], ...
            'Color', gm_cols{k}, 'MarkerFaceColor', 'w', 'MarkerSize', 6.5, ...
            'LineWidth', 1.7, 'DisplayName', [gm_lbls{k} ' Fail (%)']);
    end
    yline(ax_b, uncap_fail, ':', 'Color', pal.orange, 'LineWidth', 1.5, ...
        'DisplayName', sprintf('Uncapped Policy A Fail (%.2f%%)', uncap_fail));

    % Annotate calibrated default knee (rho_uc,min = 20%, mu_guard = 8%)
    rw_knee = t6b((t6b.guard_mode == "CG_QC_MuGuard08") & (abs(t6b.rho_uc_min - 0.20) < 1e-6), :);
    knee_uc   = rw_knee.mean_unicastGoodputMbps(1);
    knee_fail = 100.0 * rw_knee.mean_protectedCohortPostFecFail(1);
    yyaxis(ax_b, 'left');
    plot(ax_b, 20.0 - 0.6, knee_uc, 'p', 'MarkerSize', 12, 'MarkerFaceColor', pal.amber, ...
        'MarkerEdgeColor', pal.black, 'HandleVisibility', 'off');
    text(ax_b, 20.0, knee_uc + 3.2, sprintf('Calibrated Knee (20%%, 8%%):\n%.2f Mbps, %.2f%% fail', ...
        knee_uc, knee_fail), 'HorizontalAlignment', 'center', 'FontSize', 7.2, ...
        'FontWeight', 'bold', 'BackgroundColor', [1.0, 0.98, 0.92], 'EdgeColor', pal.amber, 'Color', pal.black);

    yyaxis(ax_b, 'right');
    ylabel(ax_b, 'Protected Post-FEC Block Failure (%)');
    ylim(ax_b, [0, 16.5]);
    ax_b.YAxis(2).Color = pal.black;
    set(ax_b, 'XTick', [0, 10, 20, 30, 40]);
    xlim(ax_b, [-3, 43]);
    xlabel(ax_b, 'Guaranteed Residual Unicast Floor \rho_{uc,min} (%)');
    title(ax_b, '(b) Congestion Guard Floor \rho_{uc,min} & \mu_{guard} (S = 6)');
    legend(ax_b, 'Location', 'northwest', 'FontSize', 6.5, 'NumColumns', 2);

    % =========================================================================
    % PANEL (c) & (d): LAYER SPACING SHAPE (exp_v2_6c)
    % =========================================================================
    sh_keys  = ["log", "pow2", "uniform"];
    sh_lbls  = {'Log-Spaced', 'Power-of-2', 'Uniform-Coarse'};
    sh_cols  = {pal.blue, pal.orange, pal.green};
    sh_mks   = {'o', 's', '^'};
    off_6cd  = [-0.09, 0.0, 0.09];
    L_ticks  = [4, 8, 16, 32];

    rw_u64    = t6c(t6c.layer_schedule == "unit", :);
    u64_fail  = 100.0 * rw_u64.mean_protectedCohortPostFecFail(1);
    u64_uc    = rw_u64.mean_unicastGoodputMbps(1);
    u64_core  = rw_u64.mean_totalWiredCoreMbps(1);
    u64_churn = rw_u64.mean_openFlowModsPerSec(1);

    % --- Panel (c): Reliability & Goodput ---
    ax_c = nexttile(tl, 3); hold(ax_c, 'on'); grid(ax_c, 'on'); box(ax_c, 'on');
    yyaxis(ax_c, 'left');
    for k = 1:3
        [nl, pf_m, pf_ci] = extract_categorical_series(t6c, t6c.layer_schedule == sh_keys(k), L_ticks, 'num_layers', 'protectedCohortPostFecFail');
        errorbar(ax_c, (1:numel(nl)) + off_6cd(k), 100.0 * pf_m, 100.0 * pf_ci, ['-' sh_mks{k}], ...
            'Color', sh_cols{k}, 'MarkerFaceColor', sh_cols{k}, 'MarkerSize', 6.0, ...
            'LineWidth', 1.9, 'DisplayName', [sh_lbls{k} ' Fail (%)']);
    end
    yline(ax_c, u64_fail, '--', 'Color', pal.black, 'LineWidth', 1.4, ...
        'DisplayName', sprintf('L=64 Unit Fail (%.2f%%)', u64_fail));
    ylabel(ax_c, 'Protected Post-FEC Block Failure (%)');
    ylim(ax_c, [0, 16.5]);
    ax_c.YAxis(1).Color = pal.blue;

    yyaxis(ax_c, 'right');
    for k = 1:3
        [nl, uc_m, uc_ci] = extract_categorical_series(t6c, t6c.layer_schedule == sh_keys(k), L_ticks, 'num_layers', 'unicastGoodputMbps');
        errorbar(ax_c, (1:numel(nl)) + off_6cd(k), uc_m, uc_ci, ['--' sh_mks{k}], ...
            'Color', sh_cols{k}, 'MarkerFaceColor', 'w', 'MarkerSize', 6.0, ...
            'LineWidth', 1.6, 'DisplayName', [sh_lbls{k} ' Unicast (Mbps)']);
    end
    yline(ax_c, u64_uc, ':', 'Color', pal.grey, 'LineWidth', 1.5, ...
        'DisplayName', sprintf('L=64 Unit Unicast (%.2f Mbps)', u64_uc));
    ylabel(ax_c, 'Co-Channel Unicast Goodput (Mbps)');
    ylim(ax_c, [11, 35.5]);
    ax_c.YAxis(2).Color = pal.black;

    % Callout box summarizing L=8 exact failures
    f_l8 = zeros(1, 3);
    for k = 1:3
        rw8 = t6c((t6c.layer_schedule == sh_keys(k)) & (t6c.num_layers == 8), :);
        f_l8(k) = 100.0 * rw8.mean_protectedCohortPostFecFail(1);
    end
    text(ax_c, 0.98, 0.92, sprintf('L=8 Fail: Log %.2f%% | Pow2 %.2f%% | Unif %.2f%%', ...
        f_l8(1), f_l8(2), f_l8(3)), 'Units', 'normalized', 'HorizontalAlignment', 'right', ...
        'FontSize', 7.0, 'FontWeight', 'bold', 'BackgroundColor', [0.96, 0.98, 1.0], ...
        'EdgeColor', pal.blue, 'Color', pal.blue);

    set(ax_c, 'XTick', 1:4, 'XTickLabel', {'4', '8', '16', '32'});
    xlim(ax_c, [0.65, 4.35]);
    xlabel(ax_c, 'Number of Quantized FEC Layers L_{max}');
    title(ax_c, '(c) Layer Spacing Shape: Block Failure & Unicast (R_{max}=64)');
    legend(ax_c, 'Location', 'southeast', 'FontSize', 6.2, 'NumColumns', 2);

    % --- Panel (d): Wired Core Load & Rule Churn ---
    ax_d = nexttile(tl, 4); hold(ax_d, 'on'); grid(ax_d, 'on'); box(ax_d, 'on');
    yyaxis(ax_d, 'left');
    for k = 1:3
        [nl, wc_m, wc_ci] = extract_categorical_series(t6c, t6c.layer_schedule == sh_keys(k), L_ticks, 'num_layers', 'totalWiredCoreMbps');
        errorbar(ax_d, (1:numel(nl)) + off_6cd(k), wc_m, wc_ci, ['-' sh_mks{k}], ...
            'Color', sh_cols{k}, 'MarkerFaceColor', sh_cols{k}, 'MarkerSize', 6.0, ...
            'LineWidth', 1.9, 'DisplayName', [sh_lbls{k} ' Wired Core']);
    end
    yline(ax_d, u64_core, '--', 'Color', pal.black, 'LineWidth', 1.4, ...
        'DisplayName', sprintf('L=64 Unit Core (%.2f Mbps)', u64_core));
    ylabel(ax_d, 'Total Wired Core Traffic (Mbps)');
    ylim(ax_d, [30, 65]);
    ax_d.YAxis(1).Color = pal.blue;

    yyaxis(ax_d, 'right');
    for k = 1:3
        [nl, ch_m, ch_ci] = extract_categorical_series(t6c, t6c.layer_schedule == sh_keys(k), L_ticks, 'num_layers', 'openFlowModsPerSec');
        errorbar(ax_d, (1:numel(nl)) + off_6cd(k), ch_m, ch_ci, ['--' sh_mks{k}], ...
            'Color', sh_cols{k}, 'MarkerFaceColor', 'w', 'MarkerSize', 6.0, ...
            'LineWidth', 1.6, 'DisplayName', [sh_lbls{k} ' Churn (/s)']);
    end
    yline(ax_d, u64_churn, ':', 'Color', pal.grey, 'LineWidth', 1.5, ...
        'DisplayName', sprintf('L=64 Unit Churn (%.1f/s)', u64_churn));
    ylabel(ax_d, 'Control-Plane OpenFlow Churn (FlowMods/s)');
    ylim(ax_d, [0, 145]);
    ax_d.YAxis(2).Color = pal.black;
    set(ax_d, 'XTick', 1:4, 'XTickLabel', {'4', '8', '16', '32'});
    xlim(ax_d, [0.65, 4.35]);
    xlabel(ax_d, 'Number of Quantized FEC Layers L_{max}');
    title(ax_d, '(d) Layer Spacing Shape: Wired Core Load & Churn');
    legend(ax_d, 'Location', 'northwest', 'FontSize', 6.2, 'NumColumns', 2);

    title(tl, 'NS-3 Exp 6: Feedback Sub-Sampling, Congestion Guard Floor & Layer Spacing Sensitivity', ...
        'FontWeight', 'bold', 'FontSize', 11.5);

    export_to_both(fig, 'fig_v2_ns3_exp6_parameter_sensitivity', out_dirs, brain_dir);
    close(fig);

    out = struct( ...
        'png_path_j1', fullfile(fig_dir1, 'fig_v2_ns3_exp6_parameter_sensitivity.png'), ...
        'pdf_path_j1', fullfile(fig_dir1, 'fig_v2_ns3_exp6_parameter_sensitivity.pdf'), ...
        'png_path_v2', fullfile(fig_dir2, 'fig_v2_ns3_exp6_parameter_sensitivity.png'), ...
        'pdf_path_v2', fullfile(fig_dir2, 'fig_v2_ns3_exp6_parameter_sensitivity.pdf'), ...
        'knee_uc_mbps', knee_uc, ...
        'knee_fail_pct', knee_fail, ...
        'l8_fail_log_pct', f_l8(1), ...
        'l8_fail_pow2_pct', f_l8(2), ...
        'l8_fail_unif_pct', f_l8(3));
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

function [x_ticks, y_mean, y_ci] = extract_categorical_series(tbl, mask, tick_vals, x_col, metric_name)
    sub = tbl(mask, :);
    n = numel(tick_vals);
    x_ticks = tick_vals(:);
    y_mean  = zeros(n, 1);
    y_ci    = zeros(n, 1);
    xv = double(sub.(x_col));
    ym = double(sub.(['mean_', metric_name]));
    yc = double(sub.(['ci95_', metric_name]));
    for ii = 1:n
        hit = find(abs(xv - tick_vals(ii)) < 1e-6, 1, 'first');
        y_mean(ii) = ym(hit);
        if ~isnan(yc(hit))
            y_ci(ii) = yc(hit);
        end
    end
end

function export_to_both(fig, base_name, out_dirs, brain_dir)
    for ii = 1:numel(out_dirs)
        d = out_dirs{ii};
        exportgraphics(fig, fullfile(d, [base_name, '.png']), 'Resolution', 300);
        exportgraphics(fig, fullfile(d, [base_name, '.pdf']), 'ContentType', 'vector');
    end
    copyfile(fullfile(out_dirs{2}, [base_name, '.png']), fullfile(brain_dir, [base_name, '.png']));
end
