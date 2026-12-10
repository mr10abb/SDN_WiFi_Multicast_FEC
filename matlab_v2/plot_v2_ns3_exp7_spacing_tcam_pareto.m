function out = plot_v2_ns3_exp7_spacing_tcam_pareto(show_fig)
%PLOT_V2_NS3_EXP7_SPACING_TCAM_PARETO Render Exp 7 FEC spacing vs TCAM & churn Pareto suite.
%
%   out = PLOT_V2_NS3_EXP7_SPACING_TCAM_PARETO(show_fig) reads
%   /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/experiments/results_v2/exp_v2_7_fec_spacing_tcam_pareto.csv,
%   combines exact staircase profiles from make_log_spaced_layers(64, L), and exports
%   a 2x2 publication-grade IEEE figure (300 DPI PNG + vector PDF) to:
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

    csv_path  = fullfile(root_dir, 'ns-3', 'experiments', 'results_v2', 'exp_v2_7_fec_spacing_tcam_pareto.csv');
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

    t7 = readtable(csv_path, 'TextType', 'string');
    L_order   = [64, 32, 16, 8, 4];
    x_ticks   = 1:5;
    x_labels  = {'1-sp (64)', '2-sp (32)', '4-sp (16)', '8-sp (8)', '16-sp (4)'};

    fig = figure('Name', 'Exp 7: FEC Layer Spacing, TCAM Rules & 3-Way Pareto Frontier', ...
        'Color', 'w', 'Position', [40, 40, 1340, 920], 'Visible', vis_str);
    tl = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % =========================================================================
    % PANEL (a): QUANTIZATION STAIRCASE: PROVISIONED vs. IDEAL FEC (R_max = 64)
    % =========================================================================
    ax_a = nexttile(tl, 1); hold(ax_a, 'on'); grid(ax_a, 'on'); box(ax_a, 'on');
    r_star = 0:64;

    ls_log16 = make_log_spaced_layers(64, 16);
    ls_log8  = make_log_spaced_layers(64, 8);
    ls_unif8 = repmat(8, 1, 8);
    ls_pow8  = [1, 2, 4, 8, 12, 12, 12, 13];
    ls_pow4  = [1, 2, 4, 57];

    patch(ax_a, [1, 18, 18, 1], [0, 0, 68, 68], [0.85, 0.93, 0.99], ...
        'FaceAlpha', 0.55, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    text(ax_a, 9.5, 41.0, {'Typical Wi-Fi', 'Loss Regime'}, 'HorizontalAlignment', 'center', ...
        'FontSize', 7.4, 'FontWeight', 'bold', 'Color', pal.blue);

    plot(ax_a, r_star, r_star, '--', 'Color', pal.black, 'LineWidth', 1.6, ...
        'DisplayName', '1-Spacing (L=64, \Deltar=1)');
    stairs(ax_a, r_star, eval_staircase(r_star, ls_log16), '-', 'Color', pal.blue, ...
        'LineWidth', 2.2, 'DisplayName', 'Log-Spaced (L=16)');
    stairs(ax_a, r_star, eval_staircase(r_star, ls_log8), '-', 'Color', pal.sky, ...
        'LineWidth', 1.9, 'DisplayName', 'Log-Spaced (L=8)');
    stairs(ax_a, r_star, eval_staircase(r_star, ls_unif8), '-', 'Color', pal.green, ...
        'LineWidth', 1.7, 'DisplayName', 'Uniform 8-Spacing (L=8, \Deltar=8)');
    stairs(ax_a, r_star, eval_staircase(r_star, ls_pow8), '-', 'Color', pal.amber, ...
        'LineWidth', 1.7, 'DisplayName', 'Power-of-2 (L=8)');
    stairs(ax_a, r_star, eval_staircase(r_star, ls_pow4), '-', 'Color', pal.orange, ...
        'LineWidth', 1.7, 'DisplayName', 'Power-of-2 (L=4)');

    xlim(ax_a, [0, 64]); ylim(ax_a, [0, 68]);
    xlabel(ax_a, 'Required Repair Packets r^* (per 64-pkt budget)');
    ylabel(ax_a, 'Provisioned Repair Packets r_{prov}');
    title(ax_a, '(a) Quantization Staircase: Provisioned vs. Ideal FEC');
    legend(ax_a, 'Location', 'southeast', 'FontSize', 7.0);

    % =========================================================================
    % PANEL (b): PROVISIONING MISMATCH & BLOCK FAILURE vs. SPACING
    % =========================================================================
    ax_b = nexttile(tl, 2); hold(ax_b, 'on'); grid(ax_b, 'on'); box(ax_b, 'on');
    [err_u0, ~, pf_u0] = extract_ordered_l(t7, "Uniform_AlignedCIDR_Hyst0", L_order);
    [err_u2, ~, ~]     = extract_ordered_l(t7, "Uniform_AlignedCIDR_Hyst2", L_order);
    [err_l2, ~, pf_l2] = extract_ordered_l(t7, "LogSpaced_AlignedCIDR_Hyst2", L_order);
    [err_p2, ~, pf_p2] = extract_ordered_l(t7, "Pow2_AlignedCIDR_Hyst2", L_order);

    yyaxis(ax_b, 'left');
    plot(ax_b, x_ticks, err_u0, '-^',  'Color', pal.green,  'MarkerFaceColor', pal.green,  'LineWidth', 1.7, 'DisplayName', 'Uniform s-Sp (CIDR, Hyst=0) Err');
    plot(ax_b, x_ticks, err_u2, '--v', 'Color', pal.green,  'MarkerFaceColor', 'w',        'LineWidth', 1.6, 'DisplayName', 'Uniform s-Sp (CIDR, Hyst=2) Err');
    plot(ax_b, x_ticks, err_l2, '-o',  'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'LineWidth', 2.2, 'DisplayName', 'Log-Spaced (CIDR, Hyst=2) Err');
    plot(ax_b, x_ticks, err_p2, '-s',  'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 1.8, 'DisplayName', 'Power-of-2 (CIDR, Hyst=2) Err');
    ylabel(ax_b, 'Mean FEC Provisioning Mismatch (Pkts / Block)');
    ylim(ax_b, [0, 15.5]);
    ax_b.YAxis(1).Color = pal.blue;

    yyaxis(ax_b, 'right');
    plot(ax_b, x_ticks, 100.0 * pf_l2, ':o', 'Color', pal.blue,   'MarkerFaceColor', 'w', 'LineWidth', 1.7, 'DisplayName', 'Log-Spaced (Hyst=2) Fail (%)');
    plot(ax_b, x_ticks, 100.0 * pf_p2, ':s', 'Color', pal.orange, 'MarkerFaceColor', 'w', 'LineWidth', 1.7, 'DisplayName', 'Power-of-2 (Hyst=2) Fail (%)');
    plot(ax_b, x_ticks, 100.0 * pf_u0, ':^', 'Color', pal.green,  'MarkerFaceColor', 'w', 'LineWidth', 1.5, 'DisplayName', 'Uniform (Hyst=0) Fail (%)');
    text(ax_b, 3.05, 0.72, sprintf('Log-Spaced: %.2f%%–%.2f%%', 100 * min(pf_l2), 100 * max(pf_l2)), ...
        'FontSize', 7.2, 'FontWeight', 'bold', 'Color', pal.blue, 'HorizontalAlignment', 'center');
    text(ax_b, 4.92, 4.42, sprintf('Pow2 (L=4): %.2f%%', 100 * pf_p2(end)), ...
        'FontSize', 7.2, 'FontWeight', 'bold', 'Color', pal.orange, 'HorizontalAlignment', 'right');
    ylabel(ax_b, 'Protected 90%-Cohort Post-FEC Failure (%)');
    ylim(ax_b, [0, 5.0]);
    ax_b.YAxis(2).Color = pal.black;
    set(ax_b, 'XTick', x_ticks, 'XTickLabel', x_labels);
    xlim(ax_b, [0.7, 5.3]);
    xlabel(ax_b, 'Layer Granularity / Average Spacing (L_{max})');
    title(ax_b, '(b) Provisioning Mismatch & Block Failure vs. Spacing');
    legend(ax_b, 'Location', 'northwest', 'FontSize', 6.5, 'NumColumns', 2);

    % =========================================================================
    % PANEL (c): OPENFLOW TCAM RULES & UPDATE CHURN vs. SPACING
    % =========================================================================
    ax_c = nexttile(tl, 3); hold(ax_c, 'on'); grid(ax_c, 'on'); box(ax_c, 'on');
    c_keys  = ["Uniform_ExactOF10_Hyst0", "Uniform_AlignedCIDR_Hyst0", "LogSpaced_AlignedCIDR_Hyst2"];
    c_lbls  = {'Naive Exact OF1.0 (Hyst=0)', 'Uniform + Aligned CIDR (Hyst=0)', 'Log-Spaced + Aligned CIDR (Hyst=2)'};
    c_cols  = {pal.orange, pal.green, pal.blue};
    c_mks   = {'s', '^', 'o'};
    off_c   = [-0.08, 0.0, 0.08];

    yyaxis(ax_c, 'left');
    for k = 1:3
        [~, ~, ~, r_m, r_ci] = extract_ordered_l(t7, c_keys(k), L_order);
        errorbar(ax_c, x_ticks + off_c(k), r_m, r_ci, ['-' c_mks{k}], 'Color', c_cols{k}, ...
            'MarkerFaceColor', c_cols{k}, 'MarkerSize', 6.0, 'LineWidth', 1.9, ...
            'DisplayName', [c_lbls{k} ' Rules']);
    end
    ylabel(ax_c, 'Core Switch Multicast TCAM Rules');
    ylim(ax_c, [0, 122]);
    ax_c.YAxis(1).Color = pal.blue;

    yyaxis(ax_c, 'right');
    for k = 1:3
        [~, ~, ~, ~, ~, m_m, ~] = extract_ordered_l(t7, c_keys(k), L_order);
        plot(ax_c, x_ticks + off_c(k), m_m, ['--' c_mks{k}], 'Color', c_cols{k}, ...
            'MarkerFaceColor', 'w', 'MarkerSize', 6.0, 'LineWidth', 1.7, ...
            'DisplayName', [c_lbls{k} ' Churn (/s)']);
    end
    ylabel(ax_c, 'OpenFlow Rule Updates (FlowMods/s)');
    ylim(ax_c, [0, 540]);
    ax_c.YAxis(2).Color = pal.black;
    set(ax_c, 'XTick', x_ticks, 'XTickLabel', x_labels);
    xlim(ax_c, [0.65, 5.35]);
    xlabel(ax_c, 'Layer Granularity / Average Spacing (L_{max})');
    title(ax_c, '(c) OpenFlow TCAM Rules & Update Churn vs. Spacing');
    legend(ax_c, 'Location', 'northeast', 'FontSize', 6.4);

    % =========================================================================
    % PANEL (d): 3-WAY PARETO FRONTIER (CHURN vs. ERROR & TCAM RULES)
    % =========================================================================
    ax_d = nexttile(tl, 4); hold(ax_d, 'on'); grid(ax_d, 'on'); box(ax_d, 'on');
    p_keys = ["Uniform_ExactOF10_Hyst0", "Uniform_AlignedCIDR_Hyst2", "Pow2_AlignedCIDR_Hyst2", "LogSpaced_AlignedCIDR_Hyst2"];
    p_lbls = {'Naive Exact OF1.0 (Hyst=0)', 'Uniform + Aligned CIDR (Hyst=2)', 'Power-of-2 + Aligned CIDR (Hyst=2)', 'Log-Spaced + Aligned CIDR (Hyst=2)'};
    p_cols = {pal.orange, pal.green, pal.amber, pal.blue};
    p_mks  = {'-s', '-^', '-d', '-o'};
    p_lw   = [1.7, 1.7, 1.7, 2.3];

    for k = 1:4
        [err_v, ~, ~, r_v, ~, mods_v] = extract_ordered_l(t7, p_keys(k), L_order);
        plot(ax_d, mods_v, err_v, p_mks{k}, 'Color', p_cols{k}, ...
            'MarkerFaceColor', p_cols{k}, 'MarkerSize', 6.5, 'LineWidth', p_lw(k), ...
            'DisplayName', p_lbls{k});
        if k == 1
            r_naive1 = r_v(1); m_naive1 = mods_v(1); e_naive1 = err_v(1);
        elseif k == 2
            r_unif16 = r_v(5); m_unif16 = mods_v(5); e_unif16 = err_v(5);
        elseif k == 4
            r_log = r_v; m_log = mods_v; e_log = err_v;
        end
    end

    % Single marker for CIDR 1-sp (Hyst=0)
    [err_c0, ~, ~, r_c0, ~, mods_c0] = extract_ordered_l(t7, "Uniform_AlignedCIDR_Hyst0", L_order);
    plot(ax_d, mods_c0(1), err_c0(1), 'd', 'Color', pal.black, 'MarkerFaceColor', pal.black, ...
        'MarkerSize', 8.0, 'DisplayName', 'CIDR 1-sp (Hyst=0)');

    % Ideal bottom-left star
    plot(ax_d, 28, 1.1, 'p', 'MarkerSize', 12, 'MarkerFaceColor', pal.purple, ...
        'MarkerEdgeColor', pal.black, 'DisplayName', 'Ideal (Low Error, Low Churn)');
    text(ax_d, 26.0, 2.35, {'Ideal (Low Error,', 'Low Churn)'}, 'FontSize', 6.8, ...
        'FontWeight', 'bold', 'Color', pal.purple);

    % Well-separated operating-point callouts
    text(ax_d, m_naive1, e_naive1 + 0.95, sprintf('Naive Exact 1-sp: %.0f rules', r_naive1), ...
        'HorizontalAlignment', 'right', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.orange);
    text(ax_d, mods_c0(1), err_c0(1) - 0.62, sprintf('CIDR 1-sp (Hyst=0): %.0f rules', r_c0(1)), ...
        'HorizontalAlignment', 'center', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.black);
    text(ax_d, m_log(1) * 1.05, e_log(1) + 1.25, sprintf('CIDR 1-sp (Hyst=2): %.0f rules', r_log(1)), ...
        'HorizontalAlignment', 'left', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.blue);
    text(ax_d, m_log(3), e_log(3) + 1.95, sprintf('Log-16: %.0f rules', r_log(3)), ...
        'HorizontalAlignment', 'center', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.blue);
    text(ax_d, m_log(4), e_log(4) - 0.88, sprintf('Log-8: %.0f rules', r_log(4)), ...
        'HorizontalAlignment', 'left', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.blue);
    text(ax_d, m_unif16 * 0.92, e_unif16 + 1.25, sprintf('Unif-16sp: %.0f rules', r_unif16), ...
        'HorizontalAlignment', 'left', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.green);

    set(ax_d, 'XScale', 'log', 'XTick', [30, 50, 100, 200, 400], ...
        'XTickLabel', {'30', '50', '100', '200', '400'});
    xlim(ax_d, [24, 650]); ylim(ax_d, [0.5, 15.8]);
    xlabel(ax_d, 'OpenFlow Control-Plane Update Rate (FlowMods/s) [Log]');
    ylabel(ax_d, 'Mean FEC Provisioning Mismatch (Pkts / Block)');
    title(ax_d, '(d) 3-Way Pareto: Churn vs. FEC Error & TCAM Rules');
    legend(ax_d, 'Location', 'northeast', 'FontSize', 6.5);

    title(tl, 'NS-3 Exp 7: FEC Layer Spacing, Aligned-CIDR TCAM Compression & 3-Way Pareto Frontier', ...
        'FontWeight', 'bold', 'FontSize', 11.5);

    export_to_both(fig, 'fig_v2_ns3_exp7_fec_spacing_tcam_pareto', out_dirs, brain_dir);
    close(fig);

    out = struct( ...
        'png_path_j1', fullfile(fig_dir1, 'fig_v2_ns3_exp7_fec_spacing_tcam_pareto.png'), ...
        'pdf_path_j1', fullfile(fig_dir1, 'fig_v2_ns3_exp7_fec_spacing_tcam_pareto.pdf'), ...
        'png_path_v2', fullfile(fig_dir2, 'fig_v2_ns3_exp7_fec_spacing_tcam_pareto.png'), ...
        'pdf_path_v2', fullfile(fig_dir2, 'fig_v2_ns3_exp7_fec_spacing_tcam_pareto.pdf'), ...
        'log8_err_pkts', e_log(4), ...
        'log8_fail_pct', 100.0 * pf_l2(4), ...
        'log8_rules', r_log(4), ...
        'log8_mods_per_s', m_log(4), ...
        'naive1_rules', r_naive1, ...
        'naive1_mods_per_s', m_naive1);
end

% =============================================================================
% LOCAL HELPER UTILITIES (100% BASE MATLAB)
% =============================================================================
function ensure_dir(d)
    if ~exist(d, 'dir')
        mkdir(d);
    end
end

function r_prov = eval_staircase(r_star, layer_sizes)
    bounds = [0, cumsum(layer_sizes(:)')];
    r_prov = zeros(size(r_star));
    for ii = 1:numel(r_star)
        rs = r_star(ii);
        if rs <= 0
            r_prov(ii) = 0;
        else
            idx = find(bounds >= rs, 1, 'first');
            if isempty(idx)
                r_prov(ii) = bounds(end);
            else
                r_prov(ii) = bounds(idx);
            end
        end
    end
end

function [err_m, err_ci, pf_m, rules_m, rules_ci, mods_m, mods_ci] = extract_ordered_l(tbl, series_name, L_order)
    sub = tbl(tbl.series == series_name, :);
    n   = numel(L_order);
    err_m    = zeros(1, n); err_ci   = zeros(1, n);
    pf_m     = zeros(1, n);
    rules_m  = zeros(1, n); rules_ci = zeros(1, n);
    mods_m   = zeros(1, n); mods_ci  = zeros(1, n);
    for ii = 1:n
        hit = find(double(sub.num_layers) == L_order(ii), 1, 'first');
        err_m(ii)    = double(sub.mean_meanAbsProvisioningErrorPkts(hit));
        err_ci(ii)   = double(sub.ci95_meanAbsProvisioningErrorPkts(hit));
        pf_m(ii)     = double(sub.mean_protectedCohortPostFecFail(hit));
        rules_m(ii)  = double(sub.mean_coreMulticastFecRules(hit));
        rules_ci(ii) = double(sub.ci95_coreMulticastFecRules(hit));
        mods_m(ii)   = double(sub.mean_openFlowModsPerSec(hit));
        mods_ci(ii)  = double(sub.ci95_openFlowModsPerSec(hit));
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
