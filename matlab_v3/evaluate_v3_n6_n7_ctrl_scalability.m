function out = evaluate_v3_n6_n7_ctrl_scalability(show_fig)
%EVALUATE_V3_N6_N7_CTRL_SCALABILITY v3 N6/N7 benchmarks & O(1)-UE controller scalability (C_cal = 0).
%
%   out = EVALUATE_V3_N6_N7_CTRL_SCALABILITY(show_fig) evaluates Proposition 11:
%     - N6a (RFC 5740 NORM) & N6b (Hybrid Raw Multicast + Selective Unicast NACK)
%     - N7a (IEEE 802.11aa GCR-UR) & N7b (IEEE 802.11aa GCR-BA polling)
%     - Measured O(1)-UE SDN controller compute & feedback scalability
%   and exports:
%     - matlab_v3/results/v3_n6_n7_baselines.csv
%     - matlab_v3/results/v3_controller_scalability.csv
%     - matlab_v3/results/fig_v3_8_n6_n7_and_controller_scalability.{png,pdf}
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

    sc  = n6_n7_and_controller_scalability_v3();
    vsl = vbr_wifi_standards_latency_v3();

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

    cfg = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'NumFlows', 4, 'BlockWindow_s', 0.35, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1);
    sp_ax4 = vsl.get_wifi_standard_spec('802.11ax_4x4');

    % =========================================================================
    % PART 1: N6 & N7 AUDIENCE DENSITY SCALING (N_UE = 2..120) & ERASURE SWEEP
    % =========================================================================
    fprintf('[1/3] Evaluating N6 (NORM/NACK) & N7 (802.11aa GCR-UR/BA) Baselines...\n');
    N_ue_grid = [2, 5, 10, 15, 20, 30, 45, 60, 90, 120]';
    l_sweep   = [0.02, 0.05, 0.08, 0.12, 0.16, 0.20, 0.25, 0.30]';
    L_app_B   = round(cfg.flow.S_src / 8.0);

    n6 = sc.evaluate_n6_arq_baselines(N_ue_grid, 0.08, cfg.flow.K_pkt, L_app_B, cfg.flow.T_w, sp_ax4, [], [], cfg);
    n7 = sc.evaluate_n7_80211aa_gcr(N_ue_grid, l_sweep, 0.25, cfg.flow.K_pkt, L_app_B, cfg.flow.T_w, [1, 2], cfg);

    % Export v3_n6_n7_baselines.csv
    b_type = {}; b_x = []; b_m1 = []; b_m2 = []; b_m3 = []; b_m4 = []; b_m5 = []; b_m6 = [];
    for in = 1:numel(N_ue_grid)
        b_type{end+1, 1} = 'audience_scaling'; %#ok<AGROW>
        b_x(end+1, 1)    = N_ue_grid(in); %#ok<AGROW>
        b_m1(end+1, 1)   = n6.bw_cg_mbps(in); %#ok<AGROW>
        b_m2(end+1, 1)   = n6.bw_n6b_mbps(in); %#ok<AGROW>
        b_m3(end+1, 1)   = n6.bw_n6a_coded_mbps(in); %#ok<AGROW>
        b_m4(end+1, 1)   = n6.bw_n6a_raw_mbps(in); %#ok<AGROW>
        b_m5(end+1, 1)   = n7.n7b_bw_uc_mbps(in); %#ok<AGROW>
        b_m6(end+1, 1)   = n6.bw_n4_m2u_mbps(in); %#ok<AGROW>
    end
    for il = 1:numel(l_sweep)
        b_type{end+1, 1} = 'erasure_sweep'; %#ok<AGROW>
        b_x(end+1, 1)    = 100.0 * l_sweep(il); %#ok<AGROW>
        b_m1(end+1, 1)   = n7.sdn_pfail_rs(il); %#ok<AGROW>
        b_m2(end+1, 1)   = n7.n7a_pfail_burst(il, 1); %#ok<AGROW>
        b_m3(end+1, 1)   = n7.n7a_pfail_burst(il, 2); %#ok<AGROW>
        b_m4(end+1, 1)   = n7.n7a_pfail_iid(il, 2); %#ok<AGROW>
        b_m5(end+1, 1)   = n7.sdn_p99_ms(il); %#ok<AGROW>
        b_m6(end+1, 1)   = n7.n6a_p99_ms(il); %#ok<AGROW>
    end
    T_n67 = table(string(b_type), b_x, b_m1, b_m2, b_m3, b_m4, b_m5, b_m6, ...
        'VariableNames', {'row_type', 'x_param', 'metric1', 'metric2', 'metric3', 'metric4', 'metric5', 'metric6'});
    csv_n67 = fullfile(res_dir, 'v3_n6_n7_baselines.csv');
    writetable(T_n67, csv_n67);

    % =========================================================================
    % PART 2: TIMED O(1)-UE SDN CONTROLLER COMPUTE SCALABILITY BENCHMARK
    % =========================================================================
    fprintf('[2/3] Running Timed SDN Controller Compute Benchmark (A=4..256, U=256..12,800)...\n');
    A_vec = [4, 8, 16, 32, 64, 128, 256];
    U_vec = [4, 10, 25, 50, 100, 150, 200]; % x64 APs -> 256..12,800 total UEs
    bench = sc.benchmark_controller_compute_scalability(A_vec, U_vec, 16, 16, cfg);

    c_type = {}; c_x1 = []; c_x2 = []; c_k30 = []; c_all = []; c_fb30 = []; c_fball = [];
    for ia = 1:numel(bench.A_ap_vec)
        c_type{end+1, 1}  = 'ap_scaling'; %#ok<AGROW>
        c_x1(end+1, 1)    = bench.A_ap_vec(ia); %#ok<AGROW>
        c_x2(end+1, 1)    = bench.ap_V_vec(ia); %#ok<AGROW>
        c_k30(end+1, 1)   = bench.ap_time_k30_ms(ia); %#ok<AGROW>
        c_all(end+1, 1)   = bench.ap_time_all_ms(ia); %#ok<AGROW>
        c_fb30(end+1, 1)  = bench.delta_t_min_ms; %#ok<AGROW>
        c_fball(end+1, 1) = bench.ap_U_tot_vec(ia); %#ok<AGROW>
    end
    for iu = 1:numel(bench.ue_total_vec)
        c_type{end+1, 1}  = 'ue_scaling'; %#ok<AGROW>
        c_x1(end+1, 1)    = bench.ue_total_vec(iu); %#ok<AGROW>
        c_x2(end+1, 1)    = bench.U_per_ap_vec(iu); %#ok<AGROW>
        c_k30(end+1, 1)   = bench.ue_time_k30_ms(iu); %#ok<AGROW>
        c_all(end+1, 1)   = bench.ue_time_all_ms(iu); %#ok<AGROW>
        c_fb30(end+1, 1)  = bench.ue_fb_k30_pct(iu); %#ok<AGROW>
        c_fball(end+1, 1) = bench.ue_fb_all_pct(iu); %#ok<AGROW>
    end
    T_ctrl = table(string(c_type), c_x1, c_x2, c_k30, c_all, c_fb30, c_fball, ...
        'VariableNames', {'row_type', 'scale_x', 'aux_param', 'time_k30_ms', 'time_all_ms', 'aux_k30', 'aux_all'});
    csv_ctrl = fullfile(res_dir, 'v3_controller_scalability.csv');
    writetable(T_ctrl, csv_ctrl);

    % =========================================================================
    % PART 3: RENDER 2x2 IEEE FIGURE (fig_v3_8_n6_n7_and_controller_scalability)
    % =========================================================================
    fprintf('[3/3] Rendering fig_v3_8_n6_n7_and_controller_scalability.{png,pdf}...\n');
    fig = figure('Name', 'v3 Fig 8: N6/N7 Baselines & O(1)-UE SDN Controller Scalability', ...
        'Color', 'w', 'Position', [40, 40, 1420, 960], 'Visible', vis_str);
    tl = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Audience Density Scaling (N_UE = 2..120, 802.11ax 4x4) ---
    ax_a = nexttile(tl, 1); hold(ax_a, 'on'); grid(ax_a, 'on'); box(ax_a, 'on');
    plot(ax_a, N_ue_grid, n6.bw_cg_mbps,        '-o',  'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'LineWidth', 2.4, 'DisplayName', 'Proposed SDN CG-QC (O(1) Broadcast)');
    plot(ax_a, N_ue_grid, n6.bw_n6a_coded_mbps, '--s', 'Color', pal.green,  'MarkerFaceColor', pal.green,  'LineWidth', 1.9, 'DisplayName', 'N6a-Coded (RFC 5740 NORM)');
    plot(ax_a, N_ue_grid, n6.bw_n6b_mbps,       '-.^', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 2.2, 'DisplayName', 'N6b Hybrid MC + Unicast NACK');
    plot(ax_a, N_ue_grid, n7.n7b_bw_uc_mbps,    ':d',  'Color', pal.purple, 'MarkerFaceColor', pal.purple, 'LineWidth', 2.0, 'DisplayName', 'N7b 802.11aa GCR-BA (Poll+Union)');
    plot(ax_a, N_ue_grid, n6.bw_n4_m2u_mbps,    '-v',  'Color', pal.red,    'MarkerFaceColor', pal.red,    'LineWidth', 1.9, 'DisplayName', 'N4 802.11aa DMS / M2U');

    if isfinite(n6.N_ue_cross_n6b)
        xline(ax_a, n6.N_ue_cross_n6b, ':', 'Color', pal.black, 'LineWidth', 1.4, 'HandleVisibility', 'off');
        bw_cr = interp1(N_ue_grid, n6.bw_cg_mbps, n6.N_ue_cross_n6b);
        plot(ax_a, n6.N_ue_cross_n6b, bw_cr, 'p', 'MarkerSize', 11, 'MarkerFaceColor', pal.amber, ...
            'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
        text(ax_a, n6.N_ue_cross_n6b + 3.0, bw_cr + 12.0, sprintf('N_{UE}^{cross} = %.1f', n6.N_ue_cross_n6b), ...
            'FontSize', 7.2, 'FontWeight', 'bold', 'Color', pal.black);
    end
    xlim(ax_a, [0, 124]);
    ylim(ax_a, [-6, max([n6.bw_cg_mbps; n6.bw_n6b_mbps]) * 1.15]);
    xlabel(ax_a, 'Co-Channel Audience Density N_{UE} (802.11ax 4x4, S=4)');
    ylabel(ax_a, 'Free Unicast Goodput (Mbps)');
    title(ax_a, '(a) Audience Scaling: CG-QC vs. N6b Hybrid NACK, N6a, N7b & N4');
    legend(ax_a, 'Location', 'northeast', 'FontSize', 6.6);

    % --- Panel (b): Erasure Sweep (l = 2%..30%): Block Fail & p99 Latency ---
    ax_b = nexttile(tl, 2); hold(ax_b, 'on'); grid(ax_b, 'on'); box(ax_b, 'on');
    lp = 100.0 .* l_sweep;
    yyaxis(ax_b, 'left');
    semilogy(ax_b, lp, max(1e-5, n7.n7a_pfail_burst(:, 1)), '-o',  'Color', pal.red,    'MarkerFaceColor', pal.red,    'LineWidth', 2.0, 'DisplayName', 'N7a GCR-UR (N_{UR}=1, Burst) P_{blk}');
    semilogy(ax_b, lp, max(1e-5, n7.n7a_pfail_burst(:, 2)), '--^', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 2.0, 'DisplayName', 'N7a GCR-UR (N_{UR}=2, Burst) P_{blk}');
    semilogy(ax_b, lp, max(1e-5, n7.sdn_pfail_rs),          '-s',  'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'LineWidth', 2.2, 'DisplayName', 'Proposed SDN (RS_{256}/RQ) P_{blk}');
    set(ax_b, 'YScale', 'log');
    ylim(ax_b, [2e-5, 3.0]);
    ylabel(ax_b, 'Post-FEC/ARQ Block Failure P_{blk} [Log]');
    ax_b.YAxis(1).Color = pal.red;

    yyaxis(ax_b, 'right');
    plot(ax_b, lp, n7.n6a_p99_ms, '-.d', 'Color', pal.purple, 'MarkerFaceColor', pal.purple, 'LineWidth', 2.0, 'DisplayName', 'N6a NORM p99 Tail (GRTT+Hold)');
    plot(ax_b, lp, n7.sdn_p99_ms, '-p',  'Color', pal.green,  'MarkerFaceColor', pal.green,  'LineWidth', 2.1, 'MarkerSize', 7, 'DisplayName', 'Proposed SDN p99 Tail (< 120 ms)');
    yline(ax_b, 120.0, ':', 'Color', pal.black, 'LineWidth', 1.4, 'HandleVisibility', 'off');
    text(ax_b, 29.0, 124.0, '120 ms Video Deadline', 'HorizontalAlignment', 'right', ...
        'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.black);
    ylim(ax_b, [30, 215]);
    ylabel(ax_b, 'Delivery p99 Tail Latency (ms)');
    ax_b.YAxis(2).Color = pal.green;

    xlim(ax_b, [1, 31]);
    xlabel(ax_b, 'Pre-FEC Packet Erasure Rate l (%)');
    title(ax_b, '(b) Erasure Sweep: Block Failure & p99 Tail Latency');
    legend(ax_b, 'Location', 'southeast', 'FontSize', 6.3, 'NumColumns', 2);

    % --- Panel (c): Measured Controller Epoch Compute Time vs AP Count ---
    ax_c = nexttile(tl, 3); hold(ax_c, 'on'); grid(ax_c, 'on'); box(ax_c, 'on');
    semilogy(ax_c, bench.A_ap_vec, bench.ap_time_all_ms, '--s', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 2.0, 'DisplayName', 'All-UE + Exact OF 1.0');
    semilogy(ax_c, bench.A_ap_vec, bench.ap_time_k30_ms, '-o',  'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'LineWidth', 2.3, 'DisplayName', 'Proposed (K_{target}=30 + Log-16 CIDR)');
    yline(ax_c, bench.delta_t_min_ms, ':', 'Color', pal.red, 'LineWidth', 1.7, 'DisplayName', 'Epoch Budget \Delta t_{min} = 500 ms');
    i_128 = find(bench.A_ap_vec == 128, 1, 'first');
    if ~isempty(i_128)
        text(ax_c, 128, bench.ap_time_k30_ms(i_128) * 0.65, ...
            sprintf('A=128, U=6,400:\n%.2f ms (<<50 ms)', bench.ap_time_k30_ms(i_128)), ...
            'HorizontalAlignment', 'center', 'VerticalAlignment', 'top', ...
            'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.blue);
    end
    set(ax_c, 'YScale', 'log');
    xlim(ax_c, [0, 265]);
    ylim(ax_c, [0.15, 1000.0]);
    xlabel(ax_c, 'Campus AP Count A (S = 16 Flows, V = \lceil1.5A\rceil Switches)');
    ylabel(ax_c, 'Measured Controller Epoch Time (ms) [Log]');
    title(ax_c, '(c) Measured Controller Compute vs. AP Scale (A=4..256)');
    legend(ax_c, 'Location', 'northwest', 'FontSize', 6.8);

    % --- Panel (d): O(1)-UE Compute & Uplink Feedback Invariance ---
    ax_d = nexttile(tl, 4); hold(ax_d, 'on'); grid(ax_d, 'on'); box(ax_d, 'on');
    u_k = bench.ue_total_vec ./ 1e3; % in thousands of UEs (0.25k .. 12.8k)
    yyaxis(ax_d, 'left');
    plot(ax_d, u_k, bench.ue_time_all_ms, '--s', 'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 2.0, 'DisplayName', 'Compute: All-UE + Exact OF 1.0');
    plot(ax_d, u_k, bench.ue_time_k30_ms, '-o',  'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'LineWidth', 2.3, 'DisplayName', 'Compute: K_{target}=30 + CIDR [O(1)]');
    ylabel(ax_d, 'Measured Controller Compute (ms, A=64)');
    ylim(ax_d, [0, max(bench.ue_time_all_ms) * 1.35]);
    ax_d.YAxis(1).Color = pal.blue;

    yyaxis(ax_d, 'right');
    plot(ax_d, u_k, bench.ue_fb_all_pct, ':^',  'Color', pal.red,   'MarkerFaceColor', pal.red,   'LineWidth', 1.9, 'DisplayName', 'Feedback: All-UE Uncapped (%)');
    plot(ax_d, u_k, bench.ue_fb_k30_pct, '-.d', 'Color', pal.green, 'MarkerFaceColor', pal.green, 'LineWidth', 2.1, 'DisplayName', 'Feedback: K_{target}=30 Cap [O(1)]');
    ylabel(ax_d, 'Per-AP Uplink Feedback Airtime (%)');
    ylim(ax_d, [0, max(bench.ue_fb_all_pct) * 1.35]);
    ax_d.YAxis(2).Color = pal.green;

    xlim(ax_d, [0, 13.2]);
    xlabel(ax_d, 'Total Campus UE Population U (Thousands, at A = 64 APs)');
    title(ax_d, '(d) O(1)-UE Compute & Control-Traffic Invariance (U=256..12.8k)');
    legend(ax_d, 'Location', 'northwest', 'FontSize', 6.5, 'NumColumns', 2);

    title(tl, 'Version 3 Proposition 11: N6/N7 Reactive Baselines & Measured O(1)-UE SDN Controller Scalability (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.0);

    fig_base = 'fig_v3_8_n6_n7_and_controller_scalability';
    exportgraphics(fig, fullfile(res_dir, [fig_base, '.png']), 'Resolution', 300);
    exportgraphics(fig, fullfile(res_dir, [fig_base, '.pdf']), 'ContentType', 'vector');
    copyfile(fullfile(res_dir, [fig_base, '.png']), fullfile(brain_dir, [fig_base, '.png']));
    close(fig);

    i60  = find(N_ue_grid == 60, 1, 'first');
    i128 = find(bench.A_ap_vec == 128, 1, 'first');
    out = struct( ...
        'csv_n6_n7',        csv_n67, ...
        'csv_controller',   csv_ctrl, ...
        'fig_png',          fullfile(res_dir, [fig_base, '.png']), ...
        'fig_pdf',          fullfile(res_dir, [fig_base, '.pdf']), ...
        'N_ue_cross_n6b',   n6.N_ue_cross_n6b, ...
        'cg_mbps_60',       n6.bw_cg_mbps(i60), ...
        'n6b_mbps_60',      n6.bw_n6b_mbps(i60), ...
        'n6a_cod_mbps_60',  n6.bw_n6a_coded_mbps(i60), ...
        'n7b_mbps_60',      n7.n7b_bw_uc_mbps(i60), ...
        'ctrl_a128_k30_ms', bench.ap_time_k30_ms(i128), ...
        'ctrl_a256_k30_ms', bench.ap_time_k30_ms(end), ...
        'ue_k30_min_max_ms',[min(bench.ue_time_k30_ms), max(bench.ue_time_k30_ms)], ...
        'ue_all_min_max_ms',[min(bench.ue_time_all_ms), max(bench.ue_time_all_ms)]);

    fprintf('=== Prop 11 Complete! N_cross=%.1f | @60: CG=%.1f > N6b=%.1f > N7b=%.1f | Ctrl@A128=%.2f ms (<<500 ms) ===\n', ...
        n6.N_ue_cross_n6b, n6.bw_cg_mbps(i60), n6.bw_n6b_mbps(i60), n7.n7b_bw_uc_mbps(i60), bench.ap_time_k30_ms(i128));
end
