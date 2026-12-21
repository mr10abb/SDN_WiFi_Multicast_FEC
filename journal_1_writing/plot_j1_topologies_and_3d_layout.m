function out = plot_j1_topologies_and_3d_layout(show_fig)
%PLOT_J1_TOPOLOGIES_AND_3D_LAYOUT Render Fig. 2b: Topologies & 3D Enterprise Layout.
%
%   out = PLOT_J1_TOPOLOGIES_AND_3D_LAYOUT(show_fig) uses locked read-only
%   models from matlab_v3/ (C_cal = 0, rng(42)) to generate a 3-panel
%   2-column IEEE figure:
%     journal_1_writing/figures/fig_j1_2b_topologies_and_3d_enterprise_layout.{pdf,png}
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    if nargin < 1 || isempty(show_fig)
        show_fig = false;
    end

    this_dir  = fileparts(mfilename('fullpath'));
    repo_dir  = fileparts(this_dir);
    v3_dir    = fullfile(repo_dir, 'matlab_v3');
    fig_dir   = fullfile(this_dir, 'figures');
    brain_dir = '/home/mr14aco/.gemini/antigravity/brain/358bcdd0-da13-4ad2-aff6-3884f1fb0d41';

    if ~exist(fig_dir, 'dir'),   mkdir(fig_dir);   end
    if ~exist(brain_dir, 'dir'), mkdir(brain_dir); end

    addpath(v3_dir);
    cleanup_obj = onCleanup(@() rmpath(v3_dir));

    rng(42, 'twister');

    % Okabe-Ito colorblind-safe IEEE palette matching Figs. 1-9
    pal = struct( ...
        'blue',   [0.00, 0.45, 0.70], ...
        'sky',    [0.34, 0.71, 0.91], ...
        'orange', [0.84, 0.37, 0.00], ...
        'green',  [0.00, 0.62, 0.45], ...
        'purple', [0.80, 0.47, 0.65], ...
        'violet', [0.49, 0.18, 0.56], ...
        'amber',  [0.90, 0.62, 0.00], ...
        'red',    [0.75, 0.12, 0.20], ...
        'black',  [0.15, 0.15, 0.15], ...
        'gray',   [0.55, 0.55, 0.55]);

    % =========================================================================
    % LOAD CANONICAL PARAMETERS & GENERATE 3D ENTERPRISE COHORT (C_cal = 0)
    % =========================================================================
    cfg_ent = default_system_config_v2( ...
        'ArchetypeIndex', 4, ...
        'ChannelProfile', 'enterprise_3d', ...
        'InterferenceDutyCycle', 0.25, ...
        'CCAMode', 1, ...
        'Delta_t', 2.0, ...
        'T_hold_s', 4.0, ...
        'T_90_s', 8.0, ...
        'UseSelfScaling', true);

    ch = interference_erasure_model();
    tm = wifi_ppdu_timings(cfg_ent, 1);

    % Query reference topologies and MC bounds (read-only verification)
    topo_mod = ieee_topologies_and_mc_v3();
    ref_names = topo_mod.list_reference_topologies();
    n_ref = numel(ref_names);
    v_counts = zeros(1, n_ref);
    for ir = 1:n_ref
        t_ref = topo_mod.get_reference_topology(ref_names{ir});
        v_counts(ir) = t_ref.num_switches;
    end
    v_min_ref = min(v_counts);
    v_max_ref = max(v_counts);

    % Generate 60 volumetric-disc UEs (15 per AP across 4 APs on Floors 1 & 2)
    ap_pos = cfg_ent.spatial.ap_positions_3d; % [x, y, z, floor_idx]
    U_ap   = 15;
    N_tot  = 4 * U_ap;
    xyz_all   = zeros(N_tot, 3);
    los_all   = false(N_tot, 1);
    loss_all  = zeros(N_tot, 1);
    floor_all = zeros(N_tot, 1);

    for a = 1:4
        sp_a = cfg_ent.spatial;
        sp_a.ap_index     = a;
        sp_a.ue_floor_idx = ap_pos(a, 4);
        coh_a = ch.generate_3gpp_3d_enterprise_cohort(U_ap, sp_a, ...
            cfg_ent.int.d_int, cfg_ent.int.T_cyc, tm.tau_src, cfg_ent.int.chi_CCA);
        idx_rng = ((a - 1) * U_ap + 1):(a * U_ap);
        xyz_all(idx_rng, :)  = coh_a.xyz;
        los_all(idx_rng)     = coh_a.is_los;
        loss_all(idx_rng)    = coh_a.l_ues;
        floor_all(idx_rng)   = ap_pos(a, 4);
    end

    % Two smooth 3D Gauss-Markov trajectories (alpha_GM = 0.85): Floor 1 & Floor 2
    N_gm_steps = 160;
    bbox_f1 = [2.5, 32.5; 2.5, 27.5; cfg_ent.spatial.z_ue_min_m, cfg_ent.spatial.z_ue_max_m];
    sp_gm1 = cfg_ent.spatial;
    sp_gm1.ap_index = 1;
    [xyz_gm1, ~, ~] = ch.simulate_3d_gauss_markov_trajectory( ...
        N_gm_steps, [11.0, 8.5, 1.3], bbox_f1, sp_gm1);

    bbox_f2 = [37.5, 67.5; 2.5, 27.5; ...
        cfg_ent.spatial.floor_height_m + cfg_ent.spatial.z_ue_min_m, ...
        cfg_ent.spatial.floor_height_m + cfg_ent.spatial.z_ue_max_m];
    sp_gm2 = cfg_ent.spatial;
    sp_gm2.ap_index = 4;
    [xyz_gm2, ~, ~] = ch.simulate_3d_gauss_markov_trajectory( ...
        N_gm_steps, [46.0, 20.5, 4.8], bbox_f2, sp_gm2);

    % =========================================================================
    % CREATE 3-PANEL 2-COLUMN IEEE FIGURE
    % =========================================================================
    vis_str = 'off';
    if show_fig
        vis_str = 'on';
    end

    fig = figure('Name', 'Fig. 2b: Topologies & 3D Enterprise Layout', ...
        'Color', 'w', 'Position', [40, 60, 1560, 470], 'Visible', vis_str);
    set(fig, 'DefaultAxesFontName', 'Helvetica', 'DefaultTextFontName', 'Helvetica', ...
        'DefaultAxesFontSize', 8.5);
    tl = tiledlayout(fig, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    % =========================================================================
    % PANEL (a): TIA-942 7-SWITCH CAMPUS & WAN TOPOLOGIES
    % =========================================================================
    ax_a = nexttile(tl, 1);
    hold(ax_a, 'on');
    box(ax_a, 'on');
    axis(ax_a, 'off');

    % Node positions in [0, 10] x [0, 10]
    p_tx   = [2.7, 9.15];
    p_ctrl = [7.3, 9.15];
    p_sw   = [ ...
        5.0, 7.45; ... % Sw1 Core
        2.7, 5.75; ... % Sw2 Dist
        7.3, 5.75; ... % Sw3 Dist
        1.3, 4.05; ... % Sw4 Edge
        3.7, 4.05; ... % Sw5 Edge
        6.3, 4.05; ... % Sw6 Edge
        8.7, 4.05];    % Sw7 Edge
    p_ap   = [ ...
        1.3, 2.45; ... % AP1 (F1)
        3.7, 2.45; ... % AP2 (F1)
        6.3, 2.45; ... % AP3 (F2)
        8.7, 2.45];    % AP4 (F2)

    % Layer-demand colors & widths (k_ap = [7, 4, 2, 1])
    c_k7 = pal.blue;
    c_k4 = pal.sky;
    c_k2 = pal.green;
    c_k1 = pal.amber;

    % Redundant non-tree cross-links (dashed gray)
    plot(ax_a, [p_sw(2,1), p_sw(3,1)], [p_sw(2,2), p_sw(3,2)], '--', ...
        'Color', [0.65, 0.65, 0.65], 'LineWidth', 1.1);
    plot(ax_a, [p_sw(4,1), p_sw(5,1)], [p_sw(4,2), p_sw(5,2)], '--', ...
        'Color', [0.65, 0.65, 0.65], 'LineWidth', 1.0);
    plot(ax_a, [p_sw(6,1), p_sw(7,1)], [p_sw(6,2), p_sw(7,2)], '--', ...
        'Color', [0.65, 0.65, 0.65], 'LineWidth', 1.0);

    % Control-plane FlowMod link (SDN Ctrl -> Sw1)
    plot(ax_a, [p_ctrl(1), p_sw(1,1)], [p_ctrl(2), p_sw(1,2)], '-.', ...
        'Color', pal.violet, 'LineWidth', 1.4);

    % Active multicast tree edges (thickness & color proportional to k_max)
    plot(ax_a, [p_tx(1), p_sw(1,1)],   [p_tx(2), p_sw(1,2)],   '-', 'Color', c_k7, 'LineWidth', 3.2);
    plot(ax_a, [p_sw(1,1), p_sw(2,1)], [p_sw(1,2), p_sw(2,2)], '-', 'Color', c_k7, 'LineWidth', 3.2);
    plot(ax_a, [p_sw(1,1), p_sw(3,1)], [p_sw(1,2), p_sw(3,2)], '-', 'Color', c_k2, 'LineWidth', 1.8);
    plot(ax_a, [p_sw(2,1), p_sw(4,1)], [p_sw(2,2), p_sw(4,2)], '-', 'Color', c_k7, 'LineWidth', 3.2);
    plot(ax_a, [p_sw(2,1), p_sw(5,1)], [p_sw(2,2), p_sw(5,2)], '-', 'Color', c_k4, 'LineWidth', 2.4);
    plot(ax_a, [p_sw(3,1), p_sw(6,1)], [p_sw(3,2), p_sw(6,2)], '-', 'Color', c_k2, 'LineWidth', 1.8);
    plot(ax_a, [p_sw(3,1), p_sw(7,1)], [p_sw(3,2), p_sw(7,2)], '-', 'Color', c_k1, 'LineWidth', 1.3);

    % Access switch -> AP links
    ap_cols = {c_k7, c_k4, c_k2, c_k1};
    ap_lws  = [3.2, 2.4, 1.8, 1.3];
    for ja = 1:4
        sw_idx = ja + 3;
        plot(ax_a, [p_sw(sw_idx,1), p_ap(ja,1)], [p_sw(sw_idx,2), p_ap(ja,2)], ...
            '-', 'Color', ap_cols{ja}, 'LineWidth', ap_lws(ja));
    end

    % Draw Tx / VNF & SDN Ctrl nodes
    rectangle(ax_a, 'Position', [p_tx(1) - 1.35, p_tx(2) - 0.45, 2.7, 0.9], ...
        'Curvature', 0.25, 'FaceColor', [0.99, 0.94, 0.88], 'EdgeColor', pal.orange, 'LineWidth', 1.3);
    text(ax_a, p_tx(1), p_tx(2), 'Tx / VNF', 'HorizontalAlignment', 'center', ...
        'VerticalAlignment', 'middle', 'FontSize', 7.5, 'FontWeight', 'bold', 'Color', pal.orange);

    rectangle(ax_a, 'Position', [p_ctrl(1) - 1.75, p_ctrl(2) - 0.48, 3.5, 0.96], ...
        'Curvature', 0.25, 'FaceColor', [0.96, 0.92, 0.98], 'EdgeColor', pal.violet, 'LineWidth', 1.3);
    text(ax_a, p_ctrl(1), p_ctrl(2), sprintf('SDN Ctrl\n(10.1.0.254)'), ...
        'HorizontalAlignment', 'center', 'VerticalAlignment', 'middle', ...
        'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.violet);

    % Draw Switches Sw1..Sw7
    sw_lbls = {'Sw1', 'Sw2', 'Sw3', 'Sw4', 'Sw5', 'Sw6', 'Sw7'};
    sw_k    = [7, 7, 2, 7, 4, 2, 1];
    for s_i = 1:7
        if s_i == 1
            fc = [0.90, 0.95, 1.00];
            ec = pal.blue;
        elseif s_i <= 3
            fc = [0.94, 0.98, 1.00];
            ec = pal.blue;
        else
            fc = [0.95, 0.97, 0.98];
            ec = pal.black;
        end
        rectangle(ax_a, 'Position', [p_sw(s_i,1) - 0.65, p_sw(s_i,2) - 0.36, 1.3, 0.72], ...
            'Curvature', 0.2, 'FaceColor', fc, 'EdgeColor', ec, 'LineWidth', 1.2);
        text(ax_a, p_sw(s_i,1), p_sw(s_i,2), sw_lbls{s_i}, ...
            'HorizontalAlignment', 'center', 'VerticalAlignment', 'middle', ...
            'FontSize', 7.3, 'FontWeight', 'bold', 'Color', pal.black);
    end

    % Post-order k_max annotations cleanly beside Sw1..Sw3
    text(ax_a, p_sw(1,1) + 0.85, p_sw(1,2) + 0.05, sprintf('k_{max}=%d', sw_k(1)), ...
        'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.blue, 'HorizontalAlignment', 'left');
    text(ax_a, p_sw(2,1) - 0.85, p_sw(2,2) + 0.15, sprintf('k_{max}=%d', sw_k(2)), ...
        'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.blue, 'HorizontalAlignment', 'right');
    text(ax_a, p_sw(3,1) + 0.85, p_sw(3,2) + 0.15, sprintf('k_{max}=%d', sw_k(3)), ...
        'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.green, 'HorizontalAlignment', 'left');

    % Edge link pruning annotations (offset cleanly from lines)
    text(ax_a, 1.72, 4.95, 'k=7', 'FontSize', 6.8, 'FontWeight', 'bold', ...
        'Color', c_k7, 'HorizontalAlignment', 'right');
    text(ax_a, 3.45, 4.95, 'k=4', 'FontSize', 6.8, 'FontWeight', 'bold', ...
        'Color', c_k4, 'HorizontalAlignment', 'left');
    text(ax_a, 6.55, 4.95, 'k=2', 'FontSize', 6.8, 'FontWeight', 'bold', ...
        'Color', c_k2, 'HorizontalAlignment', 'right');
    text(ax_a, 8.22, 4.95, 'k=1', 'FontSize', 6.8, 'FontWeight', 'bold', ...
        'Color', c_k1, 'HorizontalAlignment', 'left');

    % Redundant link legend note
    text(ax_a, 5.0, 6.02, 'Redundant (pruned)', 'HorizontalAlignment', 'center', ...
        'FontSize', 6.2, 'Color', [0.45, 0.45, 0.45], 'FontAngle', 'italic');
    text(ax_a, 6.75, 8.25, 'FlowMod', 'HorizontalAlignment', 'left', ...
        'FontSize', 6.5, 'Color', pal.violet, 'FontWeight', 'bold');

    % Draw AP1..AP4 markers & labels
    ap_names = {'AP1 (F1)', 'AP2 (F1)', 'AP3 (F2)', 'AP4 (F2)'};
    ap_k_str = {'k=7', 'k=4', 'k=2', 'k=1'};
    for ja = 1:4
        plot(ax_a, p_ap(ja,1), p_ap(ja,2), 'd', 'MarkerSize', 7.5, ...
            'MarkerFaceColor', pal.violet, 'MarkerEdgeColor', 'k');
        text(ax_a, p_ap(ja,1), p_ap(ja,2) - 0.38, ...
            sprintf('%s\n%s', ap_names{ja}, ap_k_str{ja}), ...
            'HorizontalAlignment', 'center', 'VerticalAlignment', 'top', ...
            'FontSize', 6.8, 'FontWeight', 'bold', 'Color', pal.black);
    end

    % Compact Topology-Zoo & Monte Carlo Summary Box at bottom
    rectangle(ax_a, 'Position', [0.15, 0.08, 9.7, 0.98], 'Curvature', 0.12, ...
        'FaceColor', [0.96, 0.98, 1.00], 'EdgeColor', pal.blue, 'LineWidth', 0.9);
    text(ax_a, 5.0, 0.57, sprintf( ...
        'Evaluated: 6 IEEE/Zoo (TIA-942, Clos k=4, COST239, GÉANT, NSFNET, Abilene; |V|=%d..%d)\n+ T2 7-Switch Campus & 1,000 MC Graphs (Waxman, BA, Hier.; |V|=12..48)', ...
        v_min_ref, v_max_ref), ...
        'HorizontalAlignment', 'center', 'VerticalAlignment', 'middle', ...
        'FontSize', 6.1, 'FontWeight', 'bold', 'Color', pal.black);

    xlim(ax_a, [0, 10]);
    ylim(ax_a, [0, 9.7]);
    title(ax_a, '(a) TIA-942 7-Switch Campus & WAN Topologies', ...
        'FontSize', 9.2, 'FontWeight', 'bold');

    % =========================================================================
    % PANEL (b): 3D 2-FLOOR ENTERPRISE WING, APs, UEs & 3D-GM MOBILITY
    % =========================================================================
    ax_b = nexttile(tl, 2);
    hold(ax_b, 'on');
    grid(ax_b, 'on');
    box(ax_b, 'on');
    ax_b.GridAlpha = 0.22;

    % Floor 1 (z = 0) and ITU-R P.1238 15 dB Slab (z = 3.5 m)
    patch(ax_b, [0 70 70 0], [0 0 30 30], [0 0 0 0], [0.85, 0.91, 0.97], ...
        'FaceAlpha', 0.28, 'EdgeColor', [0.45, 0.58, 0.72], 'LineWidth', 0.9, ...
        'HandleVisibility', 'off');
    patch(ax_b, [0 70 70 0], [0 0 30 30], [3.5 3.5 3.5 3.5], [0.97, 0.92, 0.82], ...
        'FaceAlpha', 0.25, 'EdgeColor', [0.75, 0.60, 0.35], 'LineWidth', 0.9, ...
        'HandleVisibility', 'off');

    % Subtle roof wireframe at z = 7.0 m to bound 70x30x7 m volume
    plot3(ax_b, [0 70 70 0 0], [0 0 30 30 0], [7 7 7 7 7], ':', ...
        'Color', [0.55, 0.55, 0.55], 'LineWidth', 0.8, 'HandleVisibility', 'off');
    corner_xy = [0, 0; 70, 0; 70, 30; 0, 30];
    for ic = 1:4
        plot3(ax_b, [corner_xy(ic,1), corner_xy(ic,1)], ...
            [corner_xy(ic,2), corner_xy(ic,2)], [0, 7], ':', ...
            'Color', [0.65, 0.65, 0.65], 'LineWidth', 0.7, 'HandleVisibility', 'off');
    end

    % 60 UEs coded by LOS (m=3) vs NLOS (m=1)
    scatter3(ax_b, xyz_all(los_all, 1), xyz_all(los_all, 2), xyz_all(los_all, 3), ...
        22, pal.blue, 'o', 'filled', 'MarkerFaceAlpha', 0.85, ...
        'MarkerEdgeColor', 'k', 'LineWidth', 0.35, 'DisplayName', 'LOS UEs (m=3)');
    scatter3(ax_b, xyz_all(~los_all, 1), xyz_all(~los_all, 2), xyz_all(~los_all, 3), ...
        24, pal.orange, '^', 'filled', 'MarkerFaceAlpha', 0.88, ...
        'MarkerEdgeColor', 'k', 'LineWidth', 0.35, 'DisplayName', 'NLOS UEs (m=1)');

    % Smooth 3D Gauss-Markov trajectories (alpha_GM = 0.85)
    plot3(ax_b, xyz_gm1(:, 1), xyz_gm1(:, 2), xyz_gm1(:, 3), '-', ...
        'Color', pal.green, 'LineWidth', 1.8, 'DisplayName', '3D-GM (\alpha=0.85)');
    plot3(ax_b, xyz_gm2(:, 1), xyz_gm2(:, 2), xyz_gm2(:, 3), '-', ...
        'Color', pal.green, 'LineWidth', 1.8, 'HandleVisibility', 'off');
    plot3(ax_b, xyz_gm1(1, 1), xyz_gm1(1, 2), xyz_gm1(1, 3), 'o', ...
        'MarkerSize', 5.0, 'MarkerFaceColor', pal.green, 'MarkerEdgeColor', 'k', ...
        'HandleVisibility', 'off');
    plot3(ax_b, xyz_gm2(1, 1), xyz_gm2(1, 2), xyz_gm2(1, 3), 'o', ...
        'MarkerSize', 5.0, 'MarkerFaceColor', pal.green, 'MarkerEdgeColor', 'k', ...
        'HandleVisibility', 'off');

    % Ceiling-mounted 2x2 APs
    plot3(ax_b, ap_pos(:, 1), ap_pos(:, 2), ap_pos(:, 3), 'd', ...
        'MarkerSize', 8.0, 'MarkerFaceColor', pal.violet, 'MarkerEdgeColor', 'k', ...
        'DisplayName', '2x2 APs (F1 & F2)');
    for a = 1:4
        text(ax_b, ap_pos(a, 1), ap_pos(a, 2), ap_pos(a, 3) + 0.62, ...
            sprintf('AP%d (F%d)', a, ap_pos(a, 4)), ...
            'FontSize', 7.0, 'FontWeight', 'bold', 'HorizontalAlignment', 'center', ...
            'Color', pal.violet, 'BackgroundColor', 'w', 'Margin', 0.4);
    end

    % OBSS Interferer markers placed clearly in Floor 1 & Floor 2 corners
    obss_xyz = [3.0, 26.5, 2.0; 66.0, 3.5, 2.0];
    plot3(ax_b, obss_xyz(:, 1), obss_xyz(:, 2), obss_xyz(:, 3), 'p', ...
        'MarkerSize', 9.5, 'MarkerFaceColor', pal.red, 'MarkerEdgeColor', 'k', ...
        'DisplayName', 'OBSS Interferer');

    % Floor slab label (placed cleanly with subtle backing away from UE markers)
    text(ax_b, 53.0, 1.8, 3.68, 'ITU-R P.1238 Slab (15 dB, z=3.5 m)', ...
        'FontSize', 6.2, 'FontWeight', 'bold', 'Color', [0.45, 0.32, 0.10], ...
        'HorizontalAlignment', 'center', 'BackgroundColor', [0.99, 0.97, 0.92], 'Margin', 1.0);

    view(ax_b, -34, 24);
    xlim(ax_b, [-2, 72]);
    ylim(ax_b, [-2, 32]);
    zlim(ax_b, [0, 7.6]);
    xlabel(ax_b, 'X (m)', 'FontSize', 8.5);
    ylabel(ax_b, 'Y (m)', 'FontSize', 8.5);
    zlabel(ax_b, 'Z (m)', 'FontSize', 8.5);
    title(ax_b, '(b) 3D 2-Floor Enterprise Wing, APs, UEs & 3D-GM Mobility', ...
        'FontSize', 9.2, 'FontWeight', 'bold');
    legend(ax_b, 'Location', 'north', 'NumColumns', 2, 'FontSize', 6.5, 'Box', 'on');

    % =========================================================================
    % PANEL (c): DUAL-FLOOR SPATIAL LOSS MAP & AP1->AP2 ROAMING
    % =========================================================================
    ax_c = nexttile(tl, 3);
    hold(ax_c, 'on');
    grid(ax_c, 'on');
    box(ax_c, 'on');
    ax_c.GridAlpha = 0.20;

    % Cell coverage discs (R_cell = 18 m) around AP1/AP3 (17.5,15) and AP2/AP4 (52.5,15)
    th_circ = linspace(0, 2 * pi, 120);
    R_c = cfg_ent.spatial.R_cell_m;
    for cx_ap = [17.5, 52.5]
        xc = cx_ap + R_c * cos(th_circ);
        yc = 15.0  + R_c * sin(th_circ);
        patch(ax_c, xc, yc, [0.90, 0.95, 0.99], 'FaceAlpha', 0.24, ...
            'EdgeColor', pal.blue, 'LineStyle', '--', 'LineWidth', 1.0, ...
            'HandleVisibility', 'off');
    end

    % Inter-AP handover boundary at x = 35 m
    xline(ax_c, 35.0, '--', 'Color', pal.black, 'LineWidth', 1.4, 'HandleVisibility', 'off');
    text(ax_c, 35.0, 28.4, 'x = 35 m Handover', ...
        'HorizontalAlignment', 'center', 'VerticalAlignment', 'top', ...
        'FontSize', 6.9, 'FontWeight', 'bold', 'Color', pal.black, ...
        'BackgroundColor', 'w', 'Margin', 1.5);

    % Per-UE spatial pre-FEC packet loss l_u (%) across Floor 1 & Floor 2
    loss_pct = 100.0 * loss_all;
    f1_mask = (floor_all == 1);
    f2_mask = (floor_all == 2);

    scatter(ax_c, xyz_all(f1_mask, 1), xyz_all(f1_mask, 2), 34, loss_pct(f1_mask), ...
        'o', 'filled', 'MarkerEdgeColor', 'k', 'LineWidth', 0.45, 'DisplayName', 'Floor 1 UEs');
    scatter(ax_c, xyz_all(f2_mask, 1), xyz_all(f2_mask, 2), 34, loss_pct(f2_mask), ...
        's', 'filled', 'MarkerEdgeColor', 'k', 'LineWidth', 0.45, 'DisplayName', 'Floor 2 UEs');

    colormap(ax_c, build_loss_colormap());
    clim(ax_c, [0, 32]);
    cb = colorbar(ax_c);
    cb.Label.String = 'Pre-FEC Loss l_u (%)';
    cb.Label.FontSize = 8.0;
    cb.FontSize = 7.5;

    % Roaming UE trajectory: 3.0 m -> 67.0 m (AP1 -> AP2)
    x_roam = linspace(3.0, 67.0, 65);
    y_roam = 11.2 + 1.1 * sin((x_roam - 3.0) / 64.0 * 2.0 * pi);
    plot(ax_c, x_roam, y_roam, '-', 'Color', pal.green, 'LineWidth', 2.2, ...
        'DisplayName', 'Roam 3 -> 67 m');
    plot(ax_c, x_roam(1), y_roam(1), 'o', 'MarkerSize', 6.0, ...
        'MarkerFaceColor', pal.green, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    plot(ax_c, x_roam(end), y_roam(end), '>', 'MarkerSize', 6.5, ...
        'MarkerFaceColor', pal.green, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    plot(ax_c, 35.0, 11.2, 'p', 'MarkerSize', 9.0, ...
        'MarkerFaceColor', pal.amber, 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');

    % AP positions (Floor 1 & 2 share x,y)
    plot(ax_c, [17.5, 52.5], [15.0, 15.0], 'd', 'MarkerSize', 8.5, ...
        'MarkerFaceColor', pal.violet, 'MarkerEdgeColor', 'k', 'DisplayName', 'AP1/3 & AP2/4');
    text(ax_c, 17.5, 17.0, 'AP1 / AP3', 'HorizontalAlignment', 'center', ...
        'FontSize', 7.1, 'FontWeight', 'bold', 'Color', pal.violet);
    text(ax_c, 52.5, 17.0, 'AP2 / AP4', 'HorizontalAlignment', 'center', ...
        'FontSize', 7.1, 'FontWeight', 'bold', 'Color', pal.violet);

    % OBSS corner marker
    plot(ax_c, 3.0, 26.5, 'p', 'MarkerSize', 8.5, ...
        'MarkerFaceColor', pal.red, 'MarkerEdgeColor', 'k', 'DisplayName', 'OBSS');

    % Clean annotation on roaming handover & loss regimes
    text(ax_c, 35.0, 7.6, 'Seamless AP1 -> AP2 Handover', ...
        'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold', ...
        'Color', pal.green, 'BackgroundColor', [0.95, 0.99, 0.96], 'Margin', 1.5);

    xlim(ax_c, [-1, 71]);
    ylim(ax_c, [-1, 31]);
    xlabel(ax_c, 'Building X (m)', 'FontSize', 8.5);
    ylabel(ax_c, 'Building Y (m)', 'FontSize', 8.5);
    title(ax_c, '(c) Dual-Floor Spatial Loss Map & AP1 -> AP2 Roaming', ...
        'FontSize', 9.2, 'FontWeight', 'bold');
    legend(ax_c, 'Location', 'southoutside', 'NumColumns', 3, 'FontSize', 6.5, 'Box', 'on');

    % =========================================================================
    % EXPORT VECTOR PDF & 300-DPI PNG
    % =========================================================================
    fig_base = 'fig_j1_2b_topologies_and_3d_enterprise_layout';
    pdf_path = fullfile(fig_dir, [fig_base, '.pdf']);
    png_path = fullfile(fig_dir, [fig_base, '.png']);
    exportgraphics(fig, png_path, 'Resolution', 300);
    exportgraphics(fig, pdf_path, 'ContentType', 'vector');
    copyfile(png_path, fullfile(brain_dir, [fig_base, '.png']));

    if ~show_fig
        close(fig);
    end

    out = struct('pdf_path', pdf_path, 'png_path', png_path, ...
        'num_ues', N_tot, 'los_ues', nnz(los_all), 'nlos_ues', nnz(~los_all));
    fprintf('Saved: %s\nSaved: %s\n', pdf_path, png_path);
end

function cmap = build_loss_colormap()
%BUILD_LOSS_COLORMAP Perceptual blue -> teal -> amber -> red colormap (0..38%).
    anchors = [ ...
        0.00, 0.45, 0.70; ... % Clean (<2%): blue
        0.00, 0.62, 0.45; ... % Low-mid: teal/green
        0.90, 0.62, 0.00; ... % Cell-edge: amber
        0.75, 0.12, 0.20];    % NLOS tail: crimson
    t_in  = linspace(0, 1, size(anchors, 1));
    t_out = linspace(0, 1, 256);
    cmap  = interp1(t_in, anchors, t_out, 'linear');
end
