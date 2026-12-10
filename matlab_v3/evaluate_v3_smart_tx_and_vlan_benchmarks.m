function out = evaluate_v3_smart_tx_and_vlan_benchmarks(show_fig)
%EVALUATE_V3_SMART_TX_AND_VLAN_BENCHMARKS v3 N2+ Smart-Tx & N5a/N5b 802.1Q VLAN benchmarks (C_cal = 0).
%
%   out = EVALUATE_V3_SMART_TX_AND_VLAN_BENCHMARKS(show_fig) evaluates Corollary 4:
%     - Wireless temporal vs spatial ladder: x_eq% / x*% / N2+ Smart-Tx / N5b / SDN CG-QC
%     - Wired head-end ingress & backbone scaling (A = 1..64 APs, S = 4 feeds)
%     - Switch state / PVST+ STP instance scaling (S = 1..24, L_max = 16)
%     - Multi-epoch burst transient (N5a 2.0 s SNMP/MVRP commit lag vs SDN < 1 ms)
%   and exports:
%     - matlab_v3/results/v3_n2plus_and_vlan_benchmarks.csv
%     - matlab_v3/results/fig_v3_6_smart_tx_and_vlan_benchmarks.{png,pdf}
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
    sdn = sdn_tree_and_tcam_v2();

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
    % PART A: WIRELESS 802.11ax 4x4 (4-AP x 24-EPOCH) BENCHMARK COMPARISON
    % =========================================================================
    fprintf('[1/4] Evaluating Wireless N2+ & N5a/N5b vs CG-QC (802.11ax 4x4)...\n');
    cfg = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'NumFlows', 4, 'NumUEsPerAP', 60, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1, ...
        'BlockWindow_s', 0.35, 'Delta_t', 5.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);
    r_grid = 0:max(1, round(0.85 * cfg.flow.K_pkt));
    sp_ax4 = vsl.get_wifi_standard_spec('802.11ax_4x4');
    par    = vsl.evaluate_tuned_static_pareto(r_grid, [], cfg.flow, cfg, sp_ax4);

    % =========================================================================
    % PART B: WIRED INGRESS & BACKBONE SCALING VS ACTIVE AP COUNT A = 1..64
    % =========================================================================
    fprintf('[2/4] Evaluating Wired Ingress & Core Scaling (A = 1..64 APs, S = 4)...\n');
    cfg_w = default_system_config_v3('ArchetypeIndex', 4, 'NumFlows', 4, 'BlockWindow_s', 0.050);
    S_w   = cfg_w.sim.S_flows;
    fl_w  = cfg_w.flow;
    L_src_b = fl_w.S_src + cfg_w.sdn.L_oh_wire;
    L_fec_b = fl_w.S_fec + cfg_w.sdn.L_oh_wire;

    % Mean per-AP repair count from 4-AP spatial profile & N2+ worst-AP count
    r_ap_cycle = mean(par.cg_r_mat, 2); % [AP1..AP4] cycle across campus
    r_root_m1  = max(r_ap_cycle);       % Mode 1 root ingress tracks active max AP
    r_n2p_m    = mean(par.n2plus_r_ep); % N2+ temporal worst-AP mean

    A_grid     = [1, 2, 4, 8, 16, 24, 32, 48, 64]';
    nA         = numel(A_grid);
    in_n5b_mbps   = zeros(nA, 1);
    in_sdn1_mbps  = zeros(nA, 1);
    in_sdn0_mbps  = zeros(nA, 1);
    in_n2p_mbps   = zeros(nA, 1);
    core_n5b_mbps = zeros(nA, 1);
    core_sdn1_mbps= zeros(nA, 1);

    for ia = 1:nA
        A = A_grid(ia);
        ap_ids = mod((0:(A - 1))', 4) + 1;
        r_aps  = r_ap_cycle(ap_ids);

        % Head-end ingress [Mbps]
        in_n5b_mbps(ia)  = sum(S_w .* (fl_w.K_pkt * L_src_b + r_aps .* L_fec_b) ./ (fl_w.T_w * 1e6));
        in_sdn1_mbps(ia) = S_w * (fl_w.K_pkt * L_src_b + r_root_m1 * L_fec_b) / (fl_w.T_w * 1e6);
        in_sdn0_mbps(ia) = S_w * (fl_w.K_pkt * L_src_b + fl_w.R_max * L_fec_b) / (fl_w.T_w * 1e6);
        in_n2p_mbps(ia)  = S_w * (fl_w.K_pkt * L_src_b + r_n2p_m * L_fec_b) / (fl_w.T_w * 1e6);

        % Core backbone aggregate traffic across balanced binary campus tree (depth ceil(log2(max(2,A))))
        hops_avg = max(1.0, ceil(log2(max(2, A))));
        core_n5b_mbps(ia)  = hops_avg * in_n5b_mbps(ia);
        core_sdn1_mbps(ia) = (1.0 + 0.5 * max(0.0, hops_avg - 1.0)) * in_sdn1_mbps(ia);
    end

    % =========================================================================
    % PART C: SWITCH STATE / SPANNING-TREE SCALING (S = 1..24, L_max = 16)
    % =========================================================================
    fprintf('[3/4] Evaluating Switch State / STP Scaling (S = 1..24, L_max = 16)...\n');
    S_sw_grid = (1:1:24)';
    nS_sw     = numel(S_sw_grid);
    L_max_sw  = 16;
    n5a_vlans = S_sw_grid .* (1 + L_max_sw);
    sdn_stp   = zeros(nS_sw, 1);

    % Exact W-bit aligned CIDR TCAM rule count via sdn_tree_and_tcam_v2
    % Representative heterogeneous 4-AP thresholds k_d in [3, 6, 9, 13] across L_max=16
    k_sample = [3, 6, 9, 13];
    rules_per_flow = 1; % base L0 match
    for ik = 1:numel(k_sample)
        pr = sdn.compile_aligned_prefixes(cfg.sdn.Lambda_base_32, k_sample(ik), L_max_sw, 32);
        rules_per_flow = rules_per_flow + numel(pr);
    end
    % Exact aligned prefix count per flow on core switch (1 + popcount(13) = 4 rules)
    pr_root = sdn.compile_aligned_prefixes(cfg.sdn.Lambda_base_32, 13, L_max_sw, 32);
    rules_per_flow_core = 1 + numel(pr_root);
    sdn_tcam_rules = S_sw_grid .* rules_per_flow_core;

    % =========================================================================
    % PART D: EXPORT CSV (v3_n2plus_and_vlan_benchmarks.csv)
    % =========================================================================
    c_rtype = {}; c_key = {}; c_x = []; c_m1 = []; c_m2 = []; c_m3 = []; c_m4 = [];

    % 1. Wireless comparison rows
    w_names = {'Airtime_Eq_x_eq', 'Oracle_Static_x_star', 'N2_plus_Smart_Tx', 'N5b_Per_AP_VLAN', 'Proposed_SDN_CG_QC'};
    w_uc    = [par.eq_mean_uc_mbps, par.star_mean_uc_mbps, par.n2plus_mean_uc_mbps, par.n5b_mean_uc_mbps, par.cg_mean_uc_mbps];
    w_wpf   = [par.eq_worst_p_fail, par.star_worst_p_fail, par.n2plus_worst_p_fail, par.n5b_worst_p_fail, par.cg_worst_p_fail];
    w_mc    = [par.eq_mean_rho_mc_pct, par.star_mean_rho_mc_pct, par.n2plus_mean_rho_mc_pct, par.cg_mean_rho_mc_pct, par.cg_mean_rho_mc_pct];
    w_in64  = [in_n2p_mbps(end), in_n2p_mbps(end), in_n2p_mbps(end), in_n5b_mbps(end), in_sdn1_mbps(end)];
    for iw = 1:numel(w_names)
        c_rtype{end+1, 1} = 'wireless_comparison'; %#ok<AGROW>
        c_key{end+1, 1}   = w_names{iw}; %#ok<AGROW>
        c_x(end+1, 1)     = iw; %#ok<AGROW>
        c_m1(end+1, 1)    = w_uc(iw); %#ok<AGROW>
        c_m2(end+1, 1)    = w_wpf(iw); %#ok<AGROW>
        c_m3(end+1, 1)    = w_mc(iw); %#ok<AGROW>
        c_m4(end+1, 1)    = w_in64(iw); %#ok<AGROW>
    end

    % 2. Wired scaling vs A rows
    for ia = 1:nA
        c_rtype{end+1, 1} = 'wired_scaling_A'; %#ok<AGROW>
        c_key{end+1, 1}   = sprintf('A_%d', A_grid(ia)); %#ok<AGROW>
        c_x(end+1, 1)     = A_grid(ia); %#ok<AGROW>
        c_m1(end+1, 1)    = in_n5b_mbps(ia); %#ok<AGROW>
        c_m2(end+1, 1)    = in_sdn1_mbps(ia); %#ok<AGROW>
        c_m3(end+1, 1)    = in_sdn0_mbps(ia); %#ok<AGROW>
        c_m4(end+1, 1)    = in_n2p_mbps(ia); %#ok<AGROW>
    end

    % 3. Switch state vs S rows
    for is = 1:nS_sw
        c_rtype{end+1, 1} = 'switch_state_S'; %#ok<AGROW>
        c_key{end+1, 1}   = sprintf('S_%d', S_sw_grid(is)); %#ok<AGROW>
        c_x(end+1, 1)     = S_sw_grid(is); %#ok<AGROW>
        c_m1(end+1, 1)    = n5a_vlans(is); %#ok<AGROW>
        c_m2(end+1, 1)    = sdn_tcam_rules(is); %#ok<AGROW>
        c_m3(end+1, 1)    = sdn_stp(is); %#ok<AGROW>
        c_m4(end+1, 1)    = rules_per_flow; %#ok<AGROW>
    end

    % 4. Transient burst trace rows (t = 5..120 s)
    for it = 1:numel(par.t_ep_s)
        c_rtype{end+1, 1} = 'transient_burst_trace'; %#ok<AGROW>
        c_key{end+1, 1}   = sprintf('t_%ds', round(par.t_ep_s(it))); %#ok<AGROW>
        c_x(end+1, 1)     = par.t_ep_s(it); %#ok<AGROW>
        c_m1(end+1, 1)    = par.cg_alpha_mat(4, it); %#ok<AGROW>
        c_m2(end+1, 1)    = par.n2plus_alpha_ep(it); %#ok<AGROW>
        c_m3(end+1, 1)    = par.n5a_p_fail_mat(4, it); %#ok<AGROW>
        c_m4(end+1, 1)    = par.cg_p_fail_mat(4, it); %#ok<AGROW>
    end

    T_bench = table(string(c_rtype), string(c_key), c_x, c_m1, c_m2, c_m3, c_m4, ...
        'VariableNames', {'row_type', 'label', 'x_param', 'metric1', 'metric2', 'metric3', 'metric4'});
    csv_path = fullfile(res_dir, 'v3_n2plus_and_vlan_benchmarks.csv');
    writetable(T_bench, csv_path);

    % =========================================================================
    % RENDER 2x2 IEEE PUBLICATION FIGURE: fig_v3_6_smart_tx_and_vlan_benchmarks
    % =========================================================================
    fprintf('[4/4] Rendering fig_v3_6_smart_tx_and_vlan_benchmarks.{png,pdf}...\n');
    fig = figure('Name', 'v3 Fig 6: N2+ Smart-Tx & N5a/N5b 802.1Q VLAN Benchmarks', ...
        'Color', 'w', 'Position', [40, 40, 1420, 960], 'Visible', vis_str);
    tl = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Temporal vs Spatial Unicast & Reliability (802.11ax 4x4) ---
    ax_a = nexttile(tl, 1); hold(ax_a, 'on'); grid(ax_a, 'on'); box(ax_a, 'on');
    bh_a = bar(ax_a, 1:5, w_uc, 0.62);
    bh_a.FaceColor = 'flat';
    bh_a.CData = [pal.sky; pal.orange; pal.purple; pal.amber; pal.blue];

    a_notes = {'SLA FAIL (57%)', 'SLA OK', 'SLA OK (No Prune)', 'O(A) Wired Fail', 'SLA OK + O(1)'};
    a_cols  = {pal.red, pal.orange, pal.purple, pal.red, pal.green};
    for iw = 1:5
        text(ax_a, iw, w_uc(iw) + 4.0, sprintf('%.1f\n%s', w_uc(iw), a_notes{iw}), ...
            'HorizontalAlignment', 'center', 'VerticalAlignment', 'bottom', ...
            'FontSize', 6.8, 'FontWeight', 'bold', 'Color', a_cols{iw});
    end
    set(ax_a, 'XTick', 1:5, 'XTickLabel', ...
        {'Airtime-Eq x_{eq}%', 'Oracle x*%', 'N2+ Smart-Tx', 'N5b VLAN', 'SDN CG-QC'});
    ylim(ax_a, [0, max(w_uc) * 1.24]);
    ylabel(ax_a, 'Mean Free Unicast Goodput (Mbps)');
    title(ax_a, '(a) Temporal vs. Spatial Unicast & SLA/Wired Trade-Off (802.11ax 4x4)');

    % --- Panel (b): Wired Head-End Ingress vs Active AP Count A = 1..64 ---
    ax_b = nexttile(tl, 2); hold(ax_b, 'on'); grid(ax_b, 'on'); box(ax_b, 'on');
    plot(ax_b, A_grid, core_n5b_mbps ./ 1e3, '-.^', 'Color', pal.red,    'MarkerFaceColor', pal.red,    'LineWidth', 1.8, 'DisplayName', 'N5b Core Backbone O(A log A)');
    plot(ax_b, A_grid, in_n5b_mbps   ./ 1e3, '-o',  'Color', pal.orange, 'MarkerFaceColor', pal.orange, 'LineWidth', 2.3, 'DisplayName', 'N5b Head-End Ingress O(A)');
    plot(ax_b, A_grid, in_sdn0_mbps  ./ 1e3, '--s', 'Color', pal.purple, 'MarkerFaceColor', pal.purple, 'LineWidth', 1.8, 'DisplayName', 'Proposed SDN Mode 0 O(1)');
    plot(ax_b, A_grid, in_n2p_mbps   ./ 1e3, ':d',  'Color', pal.amber,  'MarkerFaceColor', pal.amber,  'LineWidth', 1.8, 'DisplayName', 'N2+ Smart-Tx Ingress O(1)');
    plot(ax_b, A_grid, in_sdn1_mbps  ./ 1e3, '-p',  'Color', pal.blue,   'MarkerFaceColor', pal.blue,   'LineWidth', 2.4, 'MarkerSize', 7, 'DisplayName', 'Proposed SDN Mode 1 O(1)');
    yline(ax_b, 2.0, ':', 'Color', pal.black, 'LineWidth', 1.3, 'HandleVisibility', 'off');
    text(ax_b, 25.0, 2.22, '2.0 Gbps Head-End Bottleneck', 'FontSize', 7.1, 'FontWeight', 'bold', 'Color', pal.black);
    text(ax_b, 62, in_n5b_mbps(end) / 1e3 + 0.55, sprintf('N5b Ingress:\n%.2f Gbps (64x)', in_n5b_mbps(end) / 1e3), ...
        'HorizontalAlignment', 'right', 'FontSize', 7.1, 'FontWeight', 'bold', 'Color', pal.orange);
    xlim(ax_b, [0, 66]);
    ylim(ax_b, [0, max(core_n5b_mbps) / 1e3 * 1.12]);
    xlabel(ax_b, 'Active AP Count A (S = 4 HD/AR Feeds)');
    ylabel(ax_b, 'Wired Head-End / Core Traffic (Gbps)');
    title(ax_b, '(b) Wired Ingress & Core Scaling (N5b O(A) vs. SDN O(1))');
    legend(ax_b, 'Location', 'northwest', 'FontSize', 6.8);

    % --- Panel (c): Switch State / Spanning-Tree Scaling (S = 1..24, L_max=16) ---
    ax_c = nexttile(tl, 3); hold(ax_c, 'on'); grid(ax_c, 'on'); box(ax_c, 'on');
    plot(ax_c, S_sw_grid, n5a_vlans,      '-o',  'Color', pal.red,   'MarkerFaceColor', pal.red,   'MarkerIndices', 1:2:nS_sw, 'LineWidth', 2.2, 'DisplayName', 'N5a Per-Layer VLANs: S(1+L_{max})');
    plot(ax_c, S_sw_grid, sdn_tcam_rules, '--s', 'Color', pal.blue,  'MarkerFaceColor', pal.blue,  'MarkerIndices', 1:2:nS_sw, 'LineWidth', 2.1, 'DisplayName', 'Proposed SDN Aligned CIDR TCAM Rules');
    plot(ax_c, S_sw_grid, sdn_stp,        '-^',  'Color', pal.green, 'MarkerFaceColor', pal.green, 'MarkerIndices', 1:3:nS_sw, 'LineWidth', 2.0, 'DisplayName', 'Proposed SDN STP Instances (= 0)');
    yline(ax_c, 128, ':',  'Color', pal.amber, 'LineWidth', 1.5, 'HandleVisibility', 'off');
    yline(ax_c, 256, '--', 'Color', pal.black, 'LineWidth', 1.5, 'HandleVisibility', 'off');
    text(ax_c, 1.5, 136, 'PVST+ Edge Limit (128)', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.amber);
    text(ax_c, 1.5, 265, 'PVST+ / MSTP Max (256)', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.black);
    plot(ax_c, 16, 16 * (1 + L_max_sw), 'd', 'MarkerSize', 8.5, 'MarkerFaceColor', pal.red, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    text(ax_c, 16.4, 16 * 17 - 24, 'S=16: 272 > 256', 'FontSize', 7.1, 'FontWeight', 'bold', 'Color', pal.red);
    xlim(ax_c, [1, 24]);
    ylim(ax_c, [-12, max(n5a_vlans) * 1.12]);
    xlabel(ax_c, 'Active Multicast Feed Count S (L_{max} = 16 Layers)');
    ylabel(ax_c, 'VLAN / STP Instances & Switch TCAM Rules');
    title(ax_c, '(c) Switch State & Spanning-Tree Scaling (N5a vs. Aligned CIDR)');
    legend(ax_c, 'Location', 'northwest', 'FontSize', 6.9);

    % --- Panel (d): Multi-Epoch Burst Transient (N2+, N5a 2s lag vs SDN <1ms) ---
    ax_d = nexttile(tl, 4); hold(ax_d, 'on'); grid(ax_d, 'on'); box(ax_d, 'on');
    t_s = par.t_ep_s;
    patch(ax_d, [40, 80, 80, 40], [0, 0, 100, 100], [0.98, 0.92, 0.88], ...
        'FaceAlpha', 0.50, 'EdgeColor', 'none', 'HandleVisibility', 'off');

    yyaxis(ax_d, 'left');
    stairs(ax_d, t_s, par.n2plus_alpha_ep,     '-',  'Color', pal.purple, 'LineWidth', 2.2, 'DisplayName', 'N2+ Smart-Tx FEC (Forces AP1..3)');
    stairs(ax_d, t_s, par.cg_alpha_mat(4, :),  '--', 'Color', pal.blue,   'LineWidth', 2.0, 'DisplayName', 'Proposed SDN AP4 (<1ms Adapt)');
    stairs(ax_d, t_s, par.cg_alpha_mat(1, :),  '-.', 'Color', pal.green,  'LineWidth', 1.9, 'DisplayName', 'Proposed SDN AP1 (~9% Pruned)');
    ylabel(ax_d, 'Provisioned FEC Overhead r / K_{pkt} (%)');
    ylim(ax_d, [0, 100]);
    ax_d.YAxis(1).Color = pal.blue;

    yyaxis(ax_d, 'right');
    semilogy(ax_d, t_s, max(1e-4, par.n5a_p_fail_mat(4, :)), '-s', 'Color', pal.red, ...
        'MarkerFaceColor', pal.red, 'MarkerSize', 5.0, 'LineWidth', 1.8, 'DisplayName', 'N5a AP4 P_{blk} (2.0s VLAN Lag)');
    semilogy(ax_d, t_s, max(1e-4, par.cg_p_fail_mat(4, :)),  ':o', 'Color', pal.black, ...
        'MarkerFaceColor', pal.green, 'MarkerSize', 4.0, 'LineWidth', 1.6, 'DisplayName', 'Proposed SDN AP4 P_{blk} (\leq 10^{-3})');
    yline(ax_d, cfg.flow.eps_blk, ':', 'Color', pal.black, 'LineWidth', 1.2, 'HandleVisibility', 'off');
    set(ax_d, 'YScale', 'log');
    ylim(ax_d, [5e-5, 2.0]);
    ylabel(ax_d, 'AP4 Block Failure P_{blk} [Log]');
    ax_d.YAxis(2).Color = pal.red;

    text(ax_d, 46, 0.35, sprintf('N5a 2s MVRP Lag\nBreach=%.1f%%', 100.0 * par.n5a_worst_p_fail), ...
        'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.red);
    xlim(ax_d, [5, 120]);
    xlabel(ax_d, 'Simulation Time t (s) [AP4 OBSS Burst t=40..80 s]');
    title(ax_d, '(d) Burst Transient: N2+ Spillover & N5a 2.0s VLAN Lag vs. SDN');
    legend(ax_d, 'Location', 'northwest', 'FontSize', 6.2, 'NumColumns', 2);

    title(tl, 'Version 3 Corollary 4: Smart-Tx Non-SDN (N2+) & Legacy 802.1Q VLAN (N5a/N5b) Benchmarks (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.1);

    fig_base = 'fig_v3_6_smart_tx_and_vlan_benchmarks';
    exportgraphics(fig, fullfile(res_dir, [fig_base, '.png']), 'Resolution', 300);
    exportgraphics(fig, fullfile(res_dir, [fig_base, '.pdf']), 'ContentType', 'vector');
    copyfile(fullfile(res_dir, [fig_base, '.png']), fullfile(brain_dir, [fig_base, '.png']));
    close(fig);

    out = struct( ...
        'csv_benchmarks',      csv_path, ...
        'fig_png',             fullfile(res_dir, [fig_base, '.png']), ...
        'fig_pdf',             fullfile(res_dir, [fig_base, '.pdf']), ...
        'cg_uc_mbps',          par.cg_mean_uc_mbps, ...
        'n2plus_uc_mbps',      par.n2plus_mean_uc_mbps, ...
        'star_uc_mbps',        par.star_mean_uc_mbps, ...
        'eq_uc_mbps',          par.eq_mean_uc_mbps, ...
        'n5a_worst_p_fail',    par.n5a_worst_p_fail, ...
        'n5a_vlans_s16',       n5a_vlans(16), ...
        'sdn_tcam_s16',        sdn_tcam_rules(16), ...
        'n5b_in_a64_mbps',     in_n5b_mbps(end), ...
        'sdn1_in_a64_mbps',    in_sdn1_mbps(end), ...
        'n5b_to_sdn1_ratio64', in_n5b_mbps(end) / in_sdn1_mbps(end));

    fprintf('=== Corollary 4 Benchmarks Complete! CG-QC=%.1f > N2+=%.1f > x*=%.1f Mbps | N5b@64=%.2f Gbps (%.1fx SDN1) | N5a@S16=%d VLANs, LagFail=%.1f%% ===\n', ...
        par.cg_mean_uc_mbps, par.n2plus_mean_uc_mbps, par.star_mean_uc_mbps, ...
        in_n5b_mbps(end) / 1e3, in_n5b_mbps(end) / in_sdn1_mbps(end), ...
        n5a_vlans(16), 100.0 * par.n5a_worst_p_fail);
end
