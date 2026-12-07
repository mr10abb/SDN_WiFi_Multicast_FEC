function out = plot_milestone1_ns3_vs_matlab_video_1to4(varargin)
%PLOT_MILESTONE1_NS3_VS_MATLAB_VIDEO_1TO4 Overlay NS-3 multi-seed simulations
%on the Task 3 MATLAB zero-calibration (C_cal = 0) curves for 1..4 Video Streams.
%
%   Reads:
%     - ns-3/experiments/results/milestone1_video_1to4_ns3_vs_matlab.csv
%     - ns-3/experiments/results/milestone1_0stream_ceiling.csv
%   Produces:
%     - journal_1_writing/figures/fig_milestone1_video_1to4_ns3_vs_matlab.{png,pdf}
%     - matlab/results/fig_milestone1_video_1to4_ns3_vs_matlab.{png,pdf}

    this_dir = fileparts(mfilename('fullpath'));
    root_dir = fileparts(this_dir);
    addpath(this_dir);

    comp_csv = fullfile(root_dir, 'ns-3', 'experiments', 'results', 'milestone1_video_1to4_ns3_vs_matlab.csv');
    zero_csv = fullfile(root_dir, 'ns-3', 'experiments', 'results', 'milestone1_0stream_ceiling.csv');

    if ~exist(comp_csv, 'file')
        error('plot_milestone1:MissingCsv', 'Missing %s', comp_csv);
    end
    if ~exist(zero_csv, 'file')
        error('plot_milestone1:MissingZeroCsv', 'Missing %s', zero_csv);
    end

    % 1. Recompute exact Task 3 MATLAB reference curves (C_cal = 0)
    ref = plot_thesis_reference_comparison('ShowFigures', false, 'SaveResults', false);
    T_ns3 = readtable(comp_csv);
    T_z0  = readtable(zero_csv);

    rmse_avail = sqrt(mean((T_ns3.ns3_avail_mean_mbps - T_ns3.matlab_avail_mbps).^2));
    mape_avail = mean(T_ns3.avail_rel_err_pct);
    max_err_pct = max(T_ns3.avail_rel_err_pct);
    rmse_gain = sqrt(mean((T_ns3.ns3_gain_mean_mbps - T_ns3.matlab_gain_mbps).^2));

    % 2. Figure layout matching fig7_thesis_reference_video_streams
    fig = figure('Name', 'Milestone 1: NS-3 vs MATLAB Reference Video Streams (1..4)', ...
        'Color', 'w', 'Position', [70, 70, 1520, 490], 'Visible', 'off');
    tl = tiledlayout(fig, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');
    title(tl, sprintf(['NS-3 Multi-Seed (n=5, 95%% CI) vs. MATLAB C_{cal}=0 Model (1..4 Video Streams, HtMcs7 65 Mbps) ' ...
        '| Avail RMSE = %.2f Mbps (MAPE = %.2f%%, Max = %.2f%%)'], ...
        rmse_avail, mape_avail, max_err_pct), 'FontWeight', 'bold', 'FontSize', 11.5);

    st_cols    = {[0.00, 0.45, 0.74], [0.85, 0.33, 0.10], [0.93, 0.69, 0.13], [0.49, 0.18, 0.56]};
    st_markers = {'o', 's', '^', 'd'};
    st_styles  = {'-', '-.', '-', '-'};

    % --- Panel (a): Available Unicast Bandwidth vs Allocated FEC % ---
    nexttile(tl, 1);
    hold on; grid on; box on;
    for is = 1:4
        % MATLAB analytical curve
        plot(ref.fec_pct_vec, ref.BW_avail_direct_Mbps(is, :), st_styles{is}, ...
            'Color', st_cols{is}, 'LineWidth', 2.0, ...
            'DisplayName', sprintf('%d Stream(s) MATLAB (C_{cal}=0)', is));
        % Dotted Binomial SLA curve
        plot(ref.fec_pct_vec, ref.BW_avail_q1_Mbps(is, :), ':', ...
            'Color', st_cols{is}, 'LineWidth', 1.2, 'HandleVisibility', 'off');
        % NS-3 multi-seed points with 95% CI
        sub = T_ns3(T_ns3.streams == is, :);
        errorbar(sub.fec_pct, sub.ns3_avail_mean_mbps, sub.ns3_avail_ci95_mbps, ...
            'LineStyle', 'none', 'Marker', st_markers{is}, 'MarkerSize', 6.5, ...
            'MarkerFaceColor', st_cols{is}, 'MarkerEdgeColor', 'k', ...
            'Color', st_cols{is}, 'LineWidth', 1.4, 'CapSize', 5, ...
            'DisplayName', sprintf('%d Stream(s) NS-3 (95%% CI)', is));
    end
    yline(ref.unicast_0stream_Mbps, 'k--', 'LineWidth', 1.0, 'HandleVisibility', 'off');
    text(1.0, 56.6, sprintf('0-Stream Ceiling: MATLAB %.2f vs. NS-3 %.2f \\pm %.2f Mbps', ...
        T_z0.matlab_0stream_mbps(1), T_z0.ns3_0stream_mean_mbps(1), T_z0.ns3_0stream_ci95_mbps(1)), ...
        'FontSize', 8.0, 'FontWeight', 'bold', 'Color', [0.15, 0.15, 0.15]);
    xlabel('Allocated FEC / Target Loss Percentage (%)');
    ylabel('Available Unicast Bandwidth (Mbps)');
    title('(a) Available Unicast Bandwidth vs. FEC % (cf. Fig. 171)');
    legend('Location', 'southwest', 'FontSize', 7.2, 'NumColumns', 2);
    xlim([0, 41]); ylim([0, 60]);

    % --- Panel (b): Unicast Bandwidth Gained vs 40% Baseline ---
    nexttile(tl, 2);
    hold on; grid on; box on;
    for is = 1:4
        plot(ref.fec_pct_vec, ref.BW_gain_direct_Mbps(is, :), st_styles{is}, ...
            'Color', st_cols{is}, 'LineWidth', 2.0, ...
            'DisplayName', sprintf('%d Stream(s) MATLAB', is));
        sub = T_ns3(T_ns3.streams == is, :);
        errorbar(sub.fec_pct, sub.ns3_gain_mean_mbps, sub.ns3_gain_ci95_mbps, ...
            'LineStyle', 'none', 'Marker', st_markers{is}, 'MarkerSize', 6.5, ...
            'MarkerFaceColor', st_cols{is}, 'MarkerEdgeColor', 'k', ...
            'Color', st_cols{is}, 'LineWidth', 1.4, 'CapSize', 5, ...
            'DisplayName', sprintf('%d Stream(s) NS-3', is));
    end
    row_4_20 = T_ns3(T_ns3.streams == 4 & T_ns3.fec_pct == 20, :);
    plot(20, row_4_20.matlab_gain_mbps(1), 'kp', 'MarkerFaceColor', 'y', 'MarkerSize', 11, ...
        'DisplayName', sprintf('4S @ 20%%: MATLAB +%.2f | NS-3 +%.2f \\pm %.2f', ...
        row_4_20.matlab_gain_mbps(1), row_4_20.ns3_gain_mean_mbps(1), row_4_20.ns3_gain_ci95_mbps(1)));
    xlabel('Allocated FEC Percentage (%) [Reduced From 40% Baseline]');
    ylabel('Additional Unicast Bandwidth Made Available (Mbps)');
    title('(b) Unicast Bandwidth Gained vs. 40% Baseline (cf. Figs. 22, 172)');
    legend('Location', 'northeast', 'FontSize', 7.3, 'NumColumns', 2);
    xlim([0, 41]); ylim([0, max(22, ceil(max(ref.BW_gain_direct_Mbps(:)) + 2))]);

    % --- Panel (c): Linear Scalability vs Number of Video Streams ---
    nexttile(tl, 3);
    hold on; grid on; box on;
    key_pcts = [0, 10, 20, 30];
    lvl_cols = {[0.08, 0.55, 0.25], [0.00, 0.62, 0.73], [0.55, 0.12, 0.58], [0.85, 0.38, 0.05]};
    lvl_mk   = {'o', 's', 'd', '^'};
    streams_vec = [1, 2, 3, 4];
    for ik = 1:numel(key_pcts)
        pct = key_pcts(ik);
        plot(streams_vec, ref.gain_at_keys_direct(:, ik), '-', ...
            'Color', lvl_cols{ik}, 'LineWidth', 2.0, ...
            'DisplayName', sprintf('FEC %d%% MATLAB', pct));
        sub = T_ns3(T_ns3.fec_pct == pct, :);
        [~, ord] = sort(sub.streams);
        sub = sub(ord, :);
        errorbar(sub.streams, sub.ns3_gain_mean_mbps, sub.ns3_gain_ci95_mbps, ...
            'LineStyle', '--', 'Marker', lvl_mk{ik}, 'MarkerSize', 6.5, ...
            'MarkerFaceColor', lvl_cols{ik}, 'MarkerEdgeColor', 'k', ...
            'Color', lvl_cols{ik}, 'LineWidth', 1.4, 'CapSize', 5, ...
            'DisplayName', sprintf('FEC %d%% NS-3', pct));
    end
    xticks([1, 2, 3, 4]);
    xlabel('Number of Concurrent Reference Video Streams (S)');
    ylabel('Unicast Bandwidth Gain vs. 40% Baseline (Mbps)');
    title('(c) Linear Scaling vs. Number of Streams (cf. Fig. 173)');
    legend('Location', 'northwest', 'FontSize', 7.5, 'NumColumns', 2);
    xlim([0.8, 4.2]); ylim([0, max(22, ceil(max(ref.gain_at_keys_direct(:)) + 2))]);

    out_dirs = {
        fullfile(root_dir, 'journal_1_writing', 'figures'),
        fullfile(root_dir, 'matlab', 'results')
    };
    saved_files = {};
    for d = 1:numel(out_dirs)
        if ~exist(out_dirs{d}, 'dir'), mkdir(out_dirs{d}); end
        png_p = fullfile(out_dirs{d}, 'fig_milestone1_video_1to4_ns3_vs_matlab.png');
        pdf_p = fullfile(out_dirs{d}, 'fig_milestone1_video_1to4_ns3_vs_matlab.pdf');
        exportgraphics(fig, png_p, 'Resolution', 300);
        exportgraphics(fig, pdf_p, 'ContentType', 'vector');
        saved_files{end + 1} = png_p; %#ok<AGROW>
        saved_files{end + 1} = pdf_p; %#ok<AGROW>
    end
    close(fig);

    fprintf('\n=== MATLAB + NS-3 Overlay Complete ===\n');
    fprintf('Avail Unicast RMSE = %.3f Mbps | MAPE = %.2f%% | MaxRelErr = %.2f%% | Gain RMSE = %.3f Mbps\n', ...
        rmse_avail, mape_avail, max_err_pct, rmse_gain);

    out = struct('rmse_avail', rmse_avail, 'mape_avail', mape_avail, ...
        'max_err_pct', max_err_pct, 'rmse_gain', rmse_gain, 'saved_files', {saved_files});
end

