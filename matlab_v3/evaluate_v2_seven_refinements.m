function out = evaluate_v2_seven_refinements(show_fig)
%EVALUATE_V2_SEVEN_REFINEMENTS Q1 7-Refinement audit & publication figure suite.
%
%   out = EVALUATE_V2_SEVEN_REFINEMENTS(show_fig) evaluates all 7 Q1 refinements
%   in 100% toolbox-free base MATLAB (C_cal = 0) and exports:
%     matlab_v2/results/fig_v2_8_seven_refinements_audit.{png,pdf}
%
%   Toolbox Dependencies: NONE.

    if nargin < 1 || isempty(show_fig)
        show_fig = false;
    end

    this_dir = fileparts(mfilename('fullpath'));
    addpath(this_dir);
    res_dir = fullfile(this_dir, 'results');
    if ~exist(res_dir, 'dir')
        mkdir(res_dir);
    end

    cfg = default_system_config_v2('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'wmm_mode', 'AC_VI', 'T_half_ewma_s', 4.0, 'delta_sub_conf', 0.05, ...
        'downward_hyst_pkts', 1, 'InterferenceDutyCycle', 0.15, 'CCAMode', 1);
    rng(cfg.sim.rng_seed + 800, 'twister');

    fec = raptorq_block_sizing();
    sel = sdn_fec_selectors_v2();
    uc  = unicast_renewal_goodput_v2();

    % =========================================================================
    % PANEL (a): SUB-SAMPLED WILKS COVERAGE (K_target) & BURST-AWARE DEMAND
    % =========================================================================
    N_pop = 250;
    gamma_sub = 0.85;
    delta_sub = 0.05;
    l_pop = sort(0.01 + 0.35 * rand(N_pop, 1));
    l_target = l_pop(ceil(gamma_sub * N_pop));

    k_grid = [10, 15, 20, 25, 35, 50, 75, 100];
    cov_wilks_k = zeros(size(k_grid));
    cov_raw_k   = zeros(size(k_grid));
    N_mc = 1200;
    for ik = 1:numel(k_grid)
        nr = k_grid(ik);
        [kw, ~] = sel.wilks_conformal_order_index(nr, gamma_sub, nr / N_pop, delta_sub);
        kr = ceil(gamma_sub * nr);
        hw = 0; hr = 0;
        for it = 1:N_mc
            sub_s = sort(l_pop(randperm(N_pop, nr)));
            hw = hw + double(sub_s(kw) >= l_target);
            hr = hr + double(sub_s(kr) >= l_target);
        end
        cov_wilks_k(ik) = 100.0 * (hw / N_mc);
        cov_raw_k(ik)   = 100.0 * (hr / N_mc);
    end

    % Burst-aware demand vs variance dispersion index at identical l_u = 10%
    disp_grid = [1.0, 2.0, 3.0, 4.0, 5.0];
    v_iid_10  = cfg.flow.K_pkt * 0.10 * 0.90;
    r_burst_v = zeros(size(disp_grid));
    r_iid_v   = zeros(size(disp_grid));
    for id = 1:numel(disp_grid)
        [rb, ~, ri] = sel.burst_aware_repair_demand(0.10, disp_grid(id) * v_iid_10, cfg.flow, true);
        r_burst_v(id) = rb;
        r_iid_v(id)   = ri;
    end

    % =========================================================================
    % PANEL (b): 30 s GHOST-ECHO ELIMINATION (EWMA vs BOXCAR) & 20s vs 260s GMI
    % =========================================================================
    dt_b = 2.0; M_b = 45; % 90 s timeline
    t_b  = (1:M_b) * dt_b;
    l_true_b = repmat(0.02, 1, M_b);
    l_true_b((t_b >= 16.0) & (t_b <= 36.0)) = 0.35;
    l_ewma_b = zeros(1, M_b);
    l_box_b  = zeros(1, M_b);
    n_box    = round(30.0 / dt_b);
    lw = 0.02; vw = 0.0;
    for m = 1:M_b
        [lw, vw] = sel.ewma_ue_stats(lw, vw, l_true_b(m), [], cfg.flow.K_pkt, dt_b, 4.0);
        l_ewma_b(m) = lw;
        i0 = max(1, m - n_box + 1);
        l_box_b(m) = mean(l_true_b(i0:m));
    end
    t_soft_depart = 20.0;
    t_igmp_depart = cfg.fb.igmp_gmi_legacy_s; % 260.0 s

    % =========================================================================
    % PANEL (c): CAUSAL INTERLEAVED vs FRONT-LOADED PACING & LOG-SPACED LAYERS
    % =========================================================================
    d_grid_c = [0.05, 0.10, 0.15, 0.20, 0.25, 0.30, 0.35];
    od_inter = zeros(size(d_grid_c));
    od_front = zeros(size(d_grid_c));
    for id = 1:numel(d_grid_c)
        pac_i = uc.pacing_variance_and_latency(cfg, 14, 0.005, 0.85, d_grid_c(id), 20e-3);
        od_inter(id) = pac_i.overdisp_interleaved;
        od_front(id) = pac_i.overdisp_frontloaded;
    end

    L_grid = [8, 16, 32, 64];
    mean_excess_L = zeros(size(L_grid));
    for il = 1:numel(L_grid)
        ls = make_log_spaced_layers(64, L_grid(il));
        Cls = [0, cumsum(ls)];
        ex_sum = 0.0;
        for rr = 1:32 % typical low-to-moderate operating range r <= 32
            kh = find(Cls >= rr, 1, 'first') - 1;
            ex_sum = ex_sum + (Cls(kh + 1) - rr);
        end
        mean_excess_L(il) = ex_sum / 32.0;
    end

    % =========================================================================
    % PANEL (d): MULTICAST PHY RATE SENSITIVITY (WMM AC_VI vs AC_BE) & CHURN
    % =========================================================================
    r_phy_vec = [6, 12, 19.5, 26] .* 1e6;
    cfg_d_vi  = cfg; cfg_d_vi.sim.S_flows = 1;
    res_vi    = uc.eval_multicast_phy_rates(cfg_d_vi, r_phy_vec, 14);
    cfg_be    = default_system_config_v2('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'wmm_mode', 'AC_BE', 'InterferenceDutyCycle', 0.15, 'CCAMode', 1, 'NumFlows', 1);
    res_be    = uc.eval_multicast_phy_rates(cfg_be, r_phy_vec, 14);

    % Downward hysteresis FlowMod churn reduction test (40 noisy oscillating epochs)
    st_h1 = sel.init_conformal_state(0.10); st_h0 = sel.init_conformal_state(0.10);
    c_h1 = cfg.ctrl; c_h1.downward_hyst_pkts = 1; c_h1.use_self_scaling = false; c_h1.beta_dec = 0.35;
    c_h0 = c_h1;     c_h0.downward_hyst_pkts = 0;
    l_noise = 0.110 + 0.005 * repmat([1, -1], 1, 20);
    kh1 = zeros(1, numel(l_noise)); kh0 = zeros(1, numel(l_noise));
    for m = 1:numel(l_noise)
        lv = repmat(l_noise(m), 20, 1); ev = repmat(cfg.flow.eps_blk, 20, 1);
        [kh1(m), ~, st_h1] = sel.policy_a_v2_step(lv, ev, 10.0, st_h1, cfg.flow, c_h1, fec, false);
        [kh0(m), ~, st_h0] = sel.policy_a_v2_step(lv, ev, 10.0, st_h0, cfg.flow, c_h0, fec, false);
    end
    churn_hyst   = sum(diff(kh1) ~= 0);
    churn_nohyst = sum(diff(kh0) ~= 0);
    churn_red_pct = 100.0 * (1.0 - churn_hyst / max(1, churn_nohyst));

    % =========================================================================
    % PLOT 4-PANEL (2x2) IEEE FIGURE
    % =========================================================================
    c_blue   = [0.00, 0.45, 0.74];
    c_orange = [0.85, 0.33, 0.10];
    c_green  = [0.10, 0.58, 0.28];
    c_red    = [0.75, 0.12, 0.25];
    c_purple = [0.49, 0.18, 0.56];

    vis_str = 'off';
    if show_fig, vis_str = 'on'; end
    fig = figure('Name', 'v2 Fig 8: Q1 Seven Refinements Audit', ...
        'Color', 'w', 'Position', [50, 50, 1380, 920], 'Visible', vis_str);
    tl = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a) ---
    ax1 = nexttile(tl, 1); hold(ax1, 'on'); grid(ax1, 'on'); box(ax1, 'on');
    yyaxis(ax1, 'left');
    plot(ax1, k_grid, cov_wilks_k, '-o', 'Color', c_blue, 'MarkerFaceColor', c_blue, ...
        'LineWidth', 2.1, 'DisplayName', 'Wilks Conformal Cov. (%)');
    plot(ax1, k_grid, cov_raw_k, '--s', 'Color', c_red, 'MarkerFaceColor', c_red, ...
        'LineWidth', 1.8, 'DisplayName', 'Naive ECDF Cov. (%)');
    yline(ax1, 95.0, ':', 'Color', [0.3 0.3 0.3], 'LineWidth', 1.4, 'DisplayName', '1-\delta_{sub} = 95% Target');
    plot(ax1, 25, cov_wilks_k(k_grid == 25), 'p', 'MarkerSize', 12, 'MarkerFaceColor', c_green, ...
        'MarkerEdgeColor', 'k', 'DisplayName', sprintf('K=25: %.1f%% vs %.1f%%', ...
        cov_wilks_k(k_grid == 25), cov_raw_k(k_grid == 25)));
    ylabel(ax1, 'Population Coverage Prob. (%)');
    ylim(ax1, [20, 108]);
    ax1.YAxis(1).Color = c_blue;

    yyaxis(ax1, 'right');
    k_disp_x = linspace(15, 95, numel(disp_grid));
    plot(ax1, k_disp_x, r_burst_v, '-^', 'Color', c_purple, 'MarkerFaceColor', c_purple, ...
        'LineWidth', 1.8, 'DisplayName', 'Burst-Aware r_{req} (disp=1..5x)');
    plot(ax1, k_disp_x, r_iid_v, ':d', 'Color', c_orange, 'LineWidth', 1.6, ...
        'DisplayName', 'Mean-Only r_{iid} (l=10%)');
    ylabel(ax1, 'Required Repair r_{req} (pkts)');
    ylim(ax1, [0, max(r_burst_v) * 1.45]);
    ax1.YAxis(2).Color = c_purple;
    xlabel(ax1, 'Sub-Sampled Reporters K_{target} (out of N=250)');
    title(ax1, '(a) Sub-Sampled Wilks Coverage & Burst-Aware Protection');
    legend(ax1, 'Location', 'southeast', 'FontSize', 7.2);

    % --- Panel (b) ---
    ax2 = nexttile(tl, 2); hold(ax2, 'on'); grid(ax2, 'on'); box(ax2, 'on');
    patch(ax2, [16, 36, 36, 16], [0, 0, 42, 42], [0.95, 0.85, 0.85], ...
        'FaceAlpha', 0.45, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    plot(ax2, t_b, 100.0 * l_true_b, ':k', 'LineWidth', 1.6, 'DisplayName', 'True Burst Trace l(t)');
    plot(ax2, t_b, 100.0 * l_box_b, '--s', 'Color', c_orange, 'MarkerSize', 4.5, ...
        'LineWidth', 1.9, 'DisplayName', '30 s Boxcar (Ghost Echo)');
    plot(ax2, t_b, 100.0 * l_ewma_b, '-o', 'Color', c_blue, 'MarkerSize', 4.5, ...
        'MarkerFaceColor', c_blue, 'LineWidth', 2.2, 'DisplayName', 'EWMA (T_{1/2} = 4 s)');
    text(ax2, 43, 29.0, 'Ghost Plateau Eliminated', 'FontSize', 7.8, 'FontWeight', 'bold', 'Color', c_orange);
    xlim(ax2, [0, 90]); ylim(ax2, [0, 40]);
    xlabel(ax2, 'Time t (s)');
    ylabel(ax2, 'Estimated Pre-FEC Erasure (%)');
    title(ax2, '(b) 30 s Ghost-Echo Elimination & Silent-Departure Pruning');
    legend(ax2, 'Location', 'northeast', 'FontSize', 7.4);

    % Clean inset in empty right region (t >= 64s, well clear of descending boxcar)
    in_b = axes(fig, 'Position', [0.815, 0.685, 0.130, 0.122]);
    hold(in_b, 'on'); grid(in_b, 'on'); box(in_b, 'on');
    barh(in_b, [1, 2], [t_soft_depart, t_igmp_depart], 0.55, 'FaceColor', 'flat');
    b_hdl = in_b.Children;
    b_hdl.CData = [c_green; c_red];
    set(in_b, 'YTick', [1, 2], 'YTickLabel', {'Soft (20s)', 'IGMP (260s)'}, 'FontSize', 6.8);
    xlabel(in_b, 'Prune Lag (s)', 'FontSize', 6.8);
    xlim(in_b, [0, 310]);
    text(in_b, 260, 1.32, '13x faster', 'FontSize', 7.0, 'FontWeight', 'bold', ...
        'Color', c_green, 'HorizontalAlignment', 'right');
    title(in_b, 'Silent-Departure', 'FontSize', 7.2);

    % --- Panel (c) ---
    ax3 = nexttile(tl, 3); hold(ax3, 'on'); grid(ax3, 'on'); box(ax3, 'on');
    yyaxis(ax3, 'left');
    plot(ax3, 100.0 * d_grid_c, od_front, '--^', 'Color', c_red, 'MarkerFaceColor', c_red, ...
        'LineWidth', 2.0, 'DisplayName', 'Front-Loaded [0, T_w] Overdisp.');
    plot(ax3, 100.0 * d_grid_c, od_inter, '-o', 'Color', c_blue, 'MarkerFaceColor', c_blue, ...
        'LineWidth', 2.2, 'DisplayName', 'Causal Interleaved Overdisp.');
    ylabel(ax3, 'CTMC Overdispersion (Var_{CTMC} / Var_{iid})');
    ylim(ax3, [0.5, max(od_front) * 1.18]);
    ax3.YAxis(1).Color = c_blue;

    yyaxis(ax3, 'right');
    x_L = linspace(8, 32, numel(L_grid));
    plot(ax3, x_L, mean_excess_L, '-s', 'Color', c_green, 'MarkerFaceColor', c_green, ...
        'LineWidth', 1.9, 'DisplayName', 'Log-Spaced Excess vs L_{max} \in \{8,16,32,64\}');
    for il = 1:numel(L_grid)
        dy_txt = 0.22;
        if L_grid(il) == 32
            dy_txt = -0.32;
        end
        text(ax3, x_L(il), mean_excess_L(il) + dy_txt, sprintf('L=%d', L_grid(il)), ...
            'FontSize', 7.2, 'Color', c_green, 'HorizontalAlignment', 'center', 'FontWeight', 'bold');
    end
    ylabel(ax3, 'Mean Layer Quantization Excess (pkts)');
    ylim(ax3, [0, max(mean_excess_L) * 1.35 + 0.5]);
    ax3.YAxis(2).Color = c_green;
    xlabel(ax3, 'Interference Duty Cycle d_{int} (%)');
    title(ax3, '(c) Causal Interleaved Pacing & Log-Spaced Layer Granularity');
    legend(ax3, 'Location', 'northwest', 'FontSize', 7.2);

    % --- Panel (d) ---
    ax4 = nexttile(tl, 4); hold(ax4, 'on'); grid(ax4, 'on'); box(ax4, 'on');
    x_r = 1:numel(r_phy_vec);
    bar_data = [res_vi.gain_mbps(:), res_be.gain_mbps(:)];
    bh = bar(ax4, x_r, bar_data, 0.68);
    bh(1).FaceColor = c_blue;
    bh(2).FaceColor = c_orange;
    set(ax4, 'XTick', x_r, 'XTickLabel', {'6 Mbps', '12 Mbps', '19.5 Mbps', '26 Mbps'});
    for ix = 1:numel(r_phy_vec)
        text(ax4, x_r(ix) - 0.16, res_vi.gain_mbps(ix) + 0.08, ...
            sprintf('N=%d', res_vi.N_burst_eff(ix)), 'FontSize', 7.2, ...
            'HorizontalAlignment', 'center', 'Color', c_blue, 'FontWeight', 'bold');
    end
    ylim(ax4, [0, max([res_vi.gain_mbps, res_be.gain_mbps]) * 1.45 + 0.4]);
    xlabel(ax4, 'Enterprise Multicast PHY Rate R_{phy,mc}');
    ylabel(ax4, 'Reclaimed Unicast Bandwidth Gain (Mbps)');
    title(ax4, '(d) Multicast Rate Sensitivity (AC_{VI} vs AC_{BE}) & Hysteresis');
    legend(ax4, {'WMM AC_{VI} (TXOP=3.008ms)', 'WMM AC_{BE} (TXOP=0)'}, 'Location', 'northeast', 'FontSize', 7.4);
    text(ax4, 0.98, 0.72, sprintf('Downward Hyst. (1 pkt):\nFlowMod Churn %d -> %d (-%.0f%%)', ...
        churn_nohyst, churn_hyst, churn_red_pct), 'Units', 'normalized', ...
        'HorizontalAlignment', 'right', 'FontSize', 7.6, 'FontWeight', 'bold', ...
        'BackgroundColor', [0.97, 0.98, 0.97], 'EdgeColor', c_green, 'Color', c_green);

    title(tl, 'Journal 1 Version 2: Seven Q1 Refinements Verification & Trade-Off Suite (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 12.0);

    png_path = fullfile(res_dir, 'fig_v2_8_seven_refinements_audit.png');
    pdf_path = fullfile(res_dir, 'fig_v2_8_seven_refinements_audit.pdf');
    exportgraphics(fig, png_path, 'Resolution', 300);
    exportgraphics(fig, pdf_path, 'ContentType', 'vector');
    if ~show_fig
        close(fig);
    end

    out = struct( ...
        'png_path', png_path, ...
        'pdf_path', pdf_path, ...
        'wilks_cov_k25_pct', cov_wilks_k(k_grid == 25), ...
        'raw_cov_k25_pct', cov_raw_k(k_grid == 25), ...
        'r_burst_5x', r_burst_v(end), ...
        'r_iid_10pct', r_iid_v(1), ...
        'ewma_10s_post_pct', 100.0 * l_ewma_b(23), ...
        'boxcar_10s_post_pct', 100.0 * l_box_b(23), ...
        'gmi_speedup', t_igmp_depart / t_soft_depart, ...
        'overdisp_inter_20', od_inter(d_grid_c == 0.20), ...
        'overdisp_front_20', od_front(d_grid_c == 0.20), ...
        'excess_L16', mean_excess_L(L_grid == 16), ...
        'gain_vi_19p5_mbps', res_vi.gain_mbps(3), ...
        'N_burst_vi_19p5', res_vi.N_burst_eff(3), ...
        'churn_nohyst', churn_nohyst, ...
        'churn_hyst', churn_hyst, ...
        'churn_red_pct', churn_red_pct);
end
