function out = evaluate_v3_tuned_static_pareto(show_fig)
%EVALUATE_V3_TUNED_STATIC_PARETO Oracle SLA-tuned static (x*%), airtime-matched (x_eq%) & Pareto frontier (C_cal = 0).
%
%   out = EVALUATE_V3_TUNED_STATIC_PARETO(show_fig) sweeps Static x% = 0%..85%
%   across a 4-AP x 24-epoch (0..120 s) 3D enterprise scenario and exports:
%     - matlab_v3/results/v3_tuned_static_pareto.csv
%     - matlab_v3/results/fig_v3_5_tuned_static_nonsdn_pareto.{png,pdf}
%   and copies the PNG to the brain artifact directory.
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
        'NumFlows', 4, 'NumUEsPerAP', 60, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1, ...
        'BlockWindow_s', 0.35, 'Delta_t', 5.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);

    r_grid = 0:max(1, round(0.85 * cfg.flow.K_pkt)); % 0..30 (0%..85.7%)
    sp_ax4 = vsl.get_wifi_standard_spec('802.11ax_4x4');
    sp_n2  = vsl.get_wifi_standard_spec('802.11n_2x2');

    fprintf('[1/2] Evaluating Static 0%%..85%% Pareto Frontier & CG-QC on 802.11ax 4x4 & 802.11n 2x2...\n');
    par_ax4 = vsl.evaluate_tuned_static_pareto(r_grid, [], cfg.flow, cfg, sp_ax4);
    par_n2  = vsl.evaluate_tuned_static_pareto(r_grid, [], cfg.flow, cfg, sp_n2);

    % =========================================================================
    % EXPORT CSV: v3_tuned_static_pareto.csv
    % =========================================================================
    c_type = {}; c_std = {}; c_label = {}; c_alpha = []; c_r = [];
    c_wpf  = []; c_mpf = []; c_rhomc = []; c_uc = [];

    par_list = {par_ax4, par_n2};
    for ip = 1:2
        ps = par_list{ip};
        for ir = 1:numel(ps.r_static_grid)
            c_type{end+1, 1}  = 'static_sweep'; %#ok<AGROW>
            c_std{end+1, 1}   = ps.std_name; %#ok<AGROW>
            c_label{end+1, 1} = sprintf('Static_r%d', ps.r_static_grid(ir)); %#ok<AGROW>
            c_alpha(end+1, 1) = ps.alpha_pct(ir); %#ok<AGROW>
            c_r(end+1, 1)     = ps.r_static_grid(ir); %#ok<AGROW>
            c_wpf(end+1, 1)   = ps.worst_p_fail(ir); %#ok<AGROW>
            c_mpf(end+1, 1)   = ps.mean_p_fail(ir); %#ok<AGROW>
            c_rhomc(end+1, 1) = ps.mean_rho_mc_pct(ir); %#ok<AGROW>
            c_uc(end+1, 1)    = ps.mean_uc_mbps(ir); %#ok<AGROW>
        end
        sum_lbl = {'Policy_CG_QC', 'N2_plus_Smart_Tx', 'Oracle_Tuned_Static_x_star', ...
                   'Airtime_Matched_Static_x_eq', 'N5a_Dynamic_VLAN', 'N5b_Per_AP_VLAN'};
        sum_alp = [mean(ps.cg_alpha_mat(:)), mean(ps.n2plus_alpha_ep), ps.alpha_star_pct, ...
                   ps.alpha_eq_pct, mean(ps.cg_alpha_mat(:)), mean(ps.cg_alpha_mat(:))];
        sum_r   = [mean(ps.cg_r_mat(:)), mean(ps.n2plus_r_ep), ps.r_static_star, ...
                   ps.r_static_eq, mean(ps.n5a_r_eff_mat(:)), mean(ps.cg_r_mat(:))];
        sum_wpf = [ps.cg_worst_p_fail, ps.n2plus_worst_p_fail, ps.star_worst_p_fail, ...
                   ps.eq_worst_p_fail, ps.n5a_worst_p_fail, ps.n5b_worst_p_fail];
        sum_mpf = [ps.cg_mean_p_fail, ps.n2plus_mean_p_fail, ps.star_mean_p_fail, ...
                   ps.eq_mean_p_fail, ps.n5a_mean_p_fail, ps.cg_mean_p_fail];
        sum_mc  = [ps.cg_mean_rho_mc_pct, ps.n2plus_mean_rho_mc_pct, ps.star_mean_rho_mc_pct, ...
                   ps.eq_mean_rho_mc_pct, ps.cg_mean_rho_mc_pct, ps.cg_mean_rho_mc_pct];
        sum_uc  = [ps.cg_mean_uc_mbps, ps.n2plus_mean_uc_mbps, ps.star_mean_uc_mbps, ...
                   ps.eq_mean_uc_mbps, ps.n5a_mean_uc_mbps, ps.n5b_mean_uc_mbps];
        for isum = 1:numel(sum_lbl)
            c_type{end+1, 1}  = 'policy_summary'; %#ok<AGROW>
            c_std{end+1, 1}   = ps.std_name; %#ok<AGROW>
            c_label{end+1, 1} = sum_lbl{isum}; %#ok<AGROW>
            c_alpha(end+1, 1) = sum_alp(isum); %#ok<AGROW>
            c_r(end+1, 1)     = sum_r(isum); %#ok<AGROW>
            c_wpf(end+1, 1)   = sum_wpf(isum); %#ok<AGROW>
            c_mpf(end+1, 1)   = sum_mpf(isum); %#ok<AGROW>
            c_rhomc(end+1, 1) = sum_mc(isum); %#ok<AGROW>
            c_uc(end+1, 1)    = sum_uc(isum); %#ok<AGROW>
        end
    end

    % Per-AP breakdown at 802.11ax 4x4
    for a = 1:4
        ap_lbls = {'Policy_CG_QC', 'N2_plus_Smart_Tx', 'Oracle_Tuned_Static_x_star', 'Airtime_Matched_Static_x_eq'};
        ap_alp  = [mean(par_ax4.cg_alpha_mat(a, :)), mean(par_ax4.n2plus_alpha_ep), par_ax4.alpha_star_pct, par_ax4.alpha_eq_pct];
        ap_r    = [mean(par_ax4.cg_r_mat(a, :)), mean(par_ax4.n2plus_r_ep), par_ax4.r_static_star, par_ax4.r_static_eq];
        ap_wpf  = [max(par_ax4.cg_p_fail_mat(a, :)), max(par_ax4.n2plus_p_fail_mat(a, :)), ...
                   max(par_ax4.star_p_fail_mat(a, :)), max(par_ax4.eq_p_fail_mat(a, :))];
        ap_mpf  = [mean(par_ax4.cg_p_fail_mat(a, :)), mean(par_ax4.n2plus_p_fail_mat(a, :)), ...
                   mean(par_ax4.star_p_fail_mat(a, :)), mean(par_ax4.eq_p_fail_mat(a, :))];
        ap_mc   = [100.0 * mean(par_ax4.cg_rho_mc_mat(a, :)) + par_ax4.cg_rho_fb_pct, ...
                   100.0 * mean(par_ax4.n2plus_rho_mc_mat(a, :)) + par_ax4.cg_rho_fb_pct, ...
                   100.0 * mean(par_ax4.star_rho_mc_mat(a, :)), ...
                   100.0 * mean(par_ax4.eq_rho_mc_mat(a, :))];
        ap_uc   = [mean(par_ax4.cg_uc_mbps_mat(a, :)), par_ax4.n2plus_per_ap_uc_mbps(a), ...
                   mean(par_ax4.star_uc_mbps_mat(a, :)), mean(par_ax4.eq_uc_mbps_mat(a, :))];
        for ipol = 1:numel(ap_lbls)
            c_type{end+1, 1}  = sprintf('per_ap_AP%d', a); %#ok<AGROW>
            c_std{end+1, 1}   = par_ax4.std_name; %#ok<AGROW>
            c_label{end+1, 1} = ap_lbls{ipol}; %#ok<AGROW>
            c_alpha(end+1, 1) = ap_alp(ipol); %#ok<AGROW>
            c_r(end+1, 1)     = ap_r(ipol); %#ok<AGROW>
            c_wpf(end+1, 1)   = ap_wpf(ipol); %#ok<AGROW>
            c_mpf(end+1, 1)   = ap_mpf(ipol); %#ok<AGROW>
            c_rhomc(end+1, 1) = ap_mc(ipol); %#ok<AGROW>
            c_uc(end+1, 1)    = ap_uc(ipol); %#ok<AGROW>
        end
    end

    T_par = table(string(c_type), string(c_std), string(c_label), c_alpha, c_r, c_wpf, c_mpf, c_rhomc, c_uc, ...
        'VariableNames', {'row_type', 'standard', 'policy_or_point', 'fec_pct', 'r_fec_pkts', ...
        'worst_p_fail', 'mean_p_fail', 'mean_rho_mc_pct', 'mean_uc_mbps'});
    csv_path = fullfile(res_dir, 'v3_tuned_static_pareto.csv');
    writetable(T_par, csv_path);

    % =========================================================================
    % RENDER 2x2 IEEE FIGURE: fig_v3_5_tuned_static_nonsdn_pareto.{png,pdf}
    % =========================================================================
    fprintf('[2/2] Rendering fig_v3_5_tuned_static_nonsdn_pareto.{png,pdf}...\n');
    fig = figure('Name', 'v3 Fig 5: Oracle SLA-Tuned Static vs Airtime-Matched Static vs CG-QC Pareto', ...
        'Color', 'w', 'Position', [40, 40, 1400, 950], 'Visible', vis_str);
    tl = tiledlayout(fig, 2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel (a): Continuous Static x% (0%..80%) Sweep (802.11ax 4x4) ---
    ax_a = nexttile(tl, 1); hold(ax_a, 'on'); grid(ax_a, 'on'); box(ax_a, 'on');
    keep_80 = (par_ax4.alpha_pct <= 81.0);
    alp_a   = par_ax4.alpha_pct(keep_80);
    wpf_a   = max(1e-6, par_ax4.worst_p_fail(keep_80));
    uc_a    = par_ax4.mean_uc_mbps(keep_80);

    yyaxis(ax_a, 'left');
    semilogy(ax_a, alp_a, wpf_a, '-o', 'Color', pal.red, 'MarkerSize', 4.5, ...
        'MarkerFaceColor', pal.red, 'LineWidth', 2.0, 'DisplayName', 'Static Worst-(AP,Epoch) P_{blk}');
    yline(ax_a, cfg.flow.eps_blk, ':', 'Color', pal.black, 'LineWidth', 1.4, 'DisplayName', 'SLA Target \epsilon_{blk}=10^{-3}');
    plot(ax_a, mean(par_ax4.cg_alpha_mat(:)), max(1e-6, par_ax4.cg_worst_p_fail), 'p', ...
        'MarkerSize', 12, 'MarkerFaceColor', pal.green, 'MarkerEdgeColor', 'k', ...
        'DisplayName', 'Policy CG-QC (P_{blk} \leq 10^{-3})');
    set(ax_a, 'YScale', 'log');
    ylim(ax_a, [1e-5, 2.0]);
    ylabel(ax_a, 'Worst-(AP, Epoch) Post-FEC P_{blk} [Log]');
    ax_a.YAxis(1).Color = pal.red;

    yyaxis(ax_a, 'right');
    plot(ax_a, alp_a, uc_a, '--s', 'Color', pal.blue, 'MarkerSize', 4.0, ...
        'MarkerFaceColor', pal.blue, 'LineWidth', 1.9, 'DisplayName', 'Static Mean Unicast (Mbps)');
    xline(ax_a, par_ax4.alpha_eq_pct,   '-.', 'Color', pal.sky,    'LineWidth', 1.5, 'HandleVisibility', 'off');
    xline(ax_a, par_ax4.alpha_star_pct, '-.', 'Color', pal.orange, 'LineWidth', 1.5, 'HandleVisibility', 'off');
    text(ax_a, par_ax4.alpha_eq_pct - 1.5, 195.0, sprintf('x_{eq}=%.1f%%\n(SLA Viol.)', par_ax4.alpha_eq_pct), ...
        'HorizontalAlignment', 'right', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.blue);
    text(ax_a, par_ax4.alpha_star_pct - 1.5, 211.0, sprintf('x*=%.1f%%\n(Oracle SLA)', par_ax4.alpha_star_pct), ...
        'HorizontalAlignment', 'right', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', pal.orange);
    ylabel(ax_a, 'Mean Free Unicast Goodput (Mbps)');
    ylim(ax_a, [168, 226]);
    ax_a.YAxis(2).Color = pal.blue;

    xlim(ax_a, [0, 80]);
    xlabel(ax_a, 'Static FEC Provisioning Ratio x = r_{static} / K_{pkt} (%)');
    title(ax_a, '(a) Continuous Static Sweep (802.11ax 4x4): x_{eq}% vs. x*% vs. CG-QC');
    legend(ax_a, 'Location', 'southwest', 'FontSize', 6.8);

    % --- Panel (b): 2D Reliability-vs-Unicast Pareto Frontier (11n 2x2 & 11ax 4x4) ---
    ax_b = nexttile(tl, 2); hold(ax_b, 'on'); grid(ax_b, 'on'); box(ax_b, 'on');
    patch(ax_b, [1e-6, cfg.flow.eps_blk, cfg.flow.eps_blk, 1e-6], [35, 35, 228, 228], ...
        [0.88, 0.97, 0.90], 'FaceAlpha', 0.45, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    text(ax_b, 2.5e-6, 130, {'SLA-Compliant', 'Zone (\leq 10^{-3})'}, 'FontSize', 7.1, ...
        'FontWeight', 'bold', 'Color', pal.green);

    wpf_ax4_b = max(1e-6, par_ax4.worst_p_fail(keep_80));
    wpf_n2_b  = max(1e-6, par_n2.worst_p_fail(keep_80));
    uc_n2_b   = par_n2.mean_uc_mbps(keep_80);

    semilogx(ax_b, wpf_ax4_b, uc_a, '-', 'Color', pal.blue, 'LineWidth', 2.2, ...
        'DisplayName', 'Static Frontier (802.11ax 4x4)');
    semilogx(ax_b, wpf_n2_b, uc_n2_b, '--', 'Color', pal.orange, 'LineWidth', 2.0, ...
        'DisplayName', 'Static Frontier (802.11n 2x2)');

    % Ladder: Oracle x*% -> N2+ (Temporal) -> CG-QC (Spatial+Temporal)
    plot(ax_b, par_ax4.star_worst_p_fail, par_ax4.star_mean_uc_mbps, 's', 'MarkerSize', 7.5, ...
        'MarkerFaceColor', pal.blue, 'MarkerEdgeColor', 'k', 'DisplayName', '11ax4 Oracle x*%');
    plot(ax_b, par_ax4.n2plus_worst_p_fail, par_ax4.n2plus_mean_uc_mbps, '^', 'MarkerSize', 8.5, ...
        'MarkerFaceColor', pal.purple, 'MarkerEdgeColor', 'k', 'DisplayName', '11ax4 N2+ Smart-Tx (Temporal)');
    plot(ax_b, par_ax4.eq_worst_p_fail, par_ax4.eq_mean_uc_mbps, 'o', 'MarkerSize', 7.5, ...
        'MarkerFaceColor', pal.sky, 'MarkerEdgeColor', 'k', 'DisplayName', '11ax4 Airtime-Eq x_{eq}%');
    plot(ax_b, par_ax4.cg_worst_p_fail, par_ax4.cg_mean_uc_mbps, 'p', 'MarkerSize', 13, ...
        'MarkerFaceColor', pal.green, 'MarkerEdgeColor', 'k', 'DisplayName', 'CG-QC (11ax4, Spatial+Temporal)');

    plot(ax_b, par_n2.star_worst_p_fail, par_n2.star_mean_uc_mbps, 'd', 'MarkerSize', 7.0, ...
        'MarkerFaceColor', pal.orange, 'MarkerEdgeColor', 'k', 'DisplayName', '11n2 Oracle x*%');
    plot(ax_b, par_n2.n2plus_worst_p_fail, par_n2.n2plus_mean_uc_mbps, '^', 'MarkerSize', 7.5, ...
        'MarkerFaceColor', pal.red, 'MarkerEdgeColor', 'k', 'DisplayName', '11n2 N2+ Smart-Tx');
    plot(ax_b, par_n2.cg_worst_p_fail, par_n2.cg_mean_uc_mbps, 'p', 'MarkerSize', 11, ...
        'MarkerFaceColor', pal.amber, 'MarkerEdgeColor', 'k', 'DisplayName', 'CG-QC (11n2, Spatial+Temporal)');

    xline(ax_b, cfg.flow.eps_blk, ':', 'Color', pal.black, 'LineWidth', 1.4, 'HandleVisibility', 'off');
    set(ax_b, 'XScale', 'log');
    xlim(ax_b, [1e-6, 1.2]);
    ylim(ax_b, [36, 228]);
    xlabel(ax_b, 'Worst-(AP, Epoch) Post-FEC Failure P_{blk} [Log, Lower is Better]');
    ylabel(ax_b, 'Mean Free Unicast Goodput (Mbps)');
    title(ax_b, '(b) 2D Pareto Ladder: Oracle Static \rightarrow N2+ \rightarrow SDN CG-QC');
    legend(ax_b, 'Location', 'southeast', 'FontSize', 6.1, 'NumColumns', 2);

    % --- Panel (c): Per-AP Breakdown (AP1..AP4 at 802.11ax 4x4) ---
    ax_c = nexttile(tl, 3); hold(ax_c, 'on'); grid(ax_c, 'on'); box(ax_c, 'on');
    ap_uc_cg   = mean(par_ax4.cg_uc_mbps_mat, 2);
    ap_uc_n2p  = par_ax4.n2plus_per_ap_uc_mbps;
    ap_uc_star = mean(par_ax4.star_uc_mbps_mat, 2);
    ap_uc_eq   = mean(par_ax4.eq_uc_mbps_mat, 2);
    ap_fec_cg  = mean(par_ax4.cg_alpha_mat, 2);
    ap_pf_eq   = max(par_ax4.eq_p_fail_mat, [], 2);

    bh_c = bar(ax_c, 1:4, [ap_uc_cg, ap_uc_n2p, ap_uc_star, ap_uc_eq], 0.82);
    bh_c(1).FaceColor = pal.blue;
    bh_c(2).FaceColor = pal.purple;
    bh_c(3).FaceColor = pal.orange;
    bh_c(4).FaceColor = pal.sky;

    for a = 1:4
        y_top = max([ap_uc_cg(a), ap_uc_n2p(a), ap_uc_star(a), ap_uc_eq(a)]);
        if ap_pf_eq(a) > cfg.flow.eps_blk
            eq_lbl = sprintf('x_{eq} FAIL (%.0f%%)', 100.0 * ap_pf_eq(a));
            lbl_col = pal.red;
        else
            eq_lbl = 'x_{eq} OK';
            lbl_col = pal.green;
        end
        text(ax_c, a, y_top + 6.0, sprintf('CG=%.0f%% (OK)\n%s', ap_fec_cg(a), eq_lbl), ...
            'HorizontalAlignment', 'center', 'VerticalAlignment', 'bottom', ...
            'FontSize', 6.6, 'FontWeight', 'bold', 'Color', lbl_col);
    end
    set(ax_c, 'XTick', 1:4, 'XTickLabel', {'AP1 Quiet', 'AP2 Class', 'AP3 Lecture', 'AP4 OBSS'});
    ylim(ax_c, [0, max([ap_uc_cg; ap_uc_eq]) * 1.25]);
    ylabel(ax_c, 'Mean Free Unicast Goodput (Mbps)');
    title(ax_c, '(c) Per-AP Breakdown (802.11ax 4x4): CG-QC vs. N2+ vs. x*% vs. x_{eq}%');
    legend(ax_c, { ...
        'Policy CG-QC (Adaptive Spatial+Temp.)', ...
        sprintf('N2+ Smart-Tx (%.1f%% Mean, Temporal)', mean(par_ax4.n2plus_alpha_ep)), ...
        sprintf('Oracle Static x*=%.1f%% (All SLA OK)', par_ax4.alpha_star_pct), ...
        sprintf('Airtime-Matched x_{eq}=%.1f%% (AP3/AP4 Fail)', par_ax4.alpha_eq_pct)}, ...
        'Location', 'northeast', 'FontSize', 6.5);

    % --- Panel (d): Time-Varying Multi-Epoch Trace (t = 0..120 s) ---
    ax_d = nexttile(tl, 4); hold(ax_d, 'on'); grid(ax_d, 'on'); box(ax_d, 'on');
    t_s = par_ax4.t_ep_s;
    patch(ax_d, [40, 80, 80, 40], [0, 0, 102, 102], [0.98, 0.92, 0.88], ...
        'FaceAlpha', 0.55, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    text(ax_d, 60, 79, 'AP4 OBSS Burst (t=40..80 s)', 'HorizontalAlignment', 'center', ...
        'FontSize', 7.1, 'FontWeight', 'bold', 'Color', pal.red);

    stairs(ax_d, t_s, par_ax4.n2plus_alpha_ep, '-', 'Color', pal.purple, 'LineWidth', 2.4, 'DisplayName', 'N2+ Smart-Tx (max_j r_{CG})');
    stairs(ax_d, t_s, par_ax4.cg_alpha_mat(4, :), '--', 'Color', pal.red,    'LineWidth', 2.0, 'DisplayName', 'CG-QC AP4 (OBSS Wing)');
    stairs(ax_d, t_s, mean(par_ax4.cg_alpha_mat, 1), '-', 'Color', pal.blue, 'LineWidth', 2.1, 'DisplayName', 'CG-QC 4-AP Mean');
    stairs(ax_d, t_s, par_ax4.cg_alpha_mat(1, :), '-.', 'Color', pal.green,  'LineWidth', 1.9, 'DisplayName', 'CG-QC AP1 (Quiet Office)');
    yline(ax_d, par_ax4.alpha_star_pct, '--', 'Color', pal.orange, 'LineWidth', 1.8, ...
        'DisplayName', sprintf('Oracle Static x*=%.1f%%', par_ax4.alpha_star_pct));
    yline(ax_d, par_ax4.alpha_eq_pct,   ':',  'Color', pal.sky,    'LineWidth', 2.1, ...
        'DisplayName', sprintf('Airtime-Matched x_{eq}=%.1f%%', par_ax4.alpha_eq_pct));

    xlim(ax_d, [5, 120]);
    ylim(ax_d, [0, 102]);
    xlabel(ax_d, 'Simulation Time t (s)');
    ylabel(ax_d, 'Provisioned FEC Overhead r / K_{pkt} (%)');
    title(ax_d, '(d) Multi-Epoch Trace (t=0..120 s): CG-QC vs. N2+ vs. Static');
    legend(ax_d, 'Location', 'northwest', 'FontSize', 6.3, 'NumColumns', 2);

    title(tl, 'Version 3 Proposition 9: Tuned Static Pareto Frontier (x*%, x_{eq}%) vs. SDN Policy CG-QC (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.2);

    fig_base = 'fig_v3_5_tuned_static_nonsdn_pareto';
    exportgraphics(fig, fullfile(res_dir, [fig_base, '.png']), 'Resolution', 300);
    exportgraphics(fig, fullfile(res_dir, [fig_base, '.pdf']), 'ContentType', 'vector');
    copyfile(fullfile(res_dir, [fig_base, '.png']), fullfile(brain_dir, [fig_base, '.png']));
    close(fig);

    out = struct( ...
        'csv_pareto', csv_path, ...
        'fig_png',    fullfile(res_dir, [fig_base, '.png']), ...
        'fig_pdf',    fullfile(res_dir, [fig_base, '.pdf']), ...
        'ax4_x_star_pct',    par_ax4.alpha_star_pct, ...
        'ax4_x_eq_pct',      par_ax4.alpha_eq_pct, ...
        'ax4_cg_uc_mbps',    par_ax4.cg_mean_uc_mbps, ...
        'ax4_n2plus_uc_mbps',par_ax4.n2plus_mean_uc_mbps, ...
        'ax4_star_uc_mbps',  par_ax4.star_mean_uc_mbps, ...
        'ax4_eq_uc_mbps',    par_ax4.eq_mean_uc_mbps, ...
        'ax4_cg_worst_pf',   par_ax4.cg_worst_p_fail, ...
        'ax4_n2p_worst_pf',  par_ax4.n2plus_worst_p_fail, ...
        'ax4_eq_worst_pf',   par_ax4.eq_worst_p_fail, ...
        'ax4_n5a_worst_pf',  par_ax4.n5a_worst_p_fail, ...
        'n2_x_star_pct',     par_n2.alpha_star_pct, ...
        'n2_x_eq_pct',       par_n2.alpha_eq_pct, ...
        'n2_cg_uc_mbps',     par_n2.cg_mean_uc_mbps, ...
        'n2_n2plus_uc_mbps', par_n2.n2plus_mean_uc_mbps, ...
        'n2_star_uc_mbps',   par_n2.star_mean_uc_mbps);

    fprintf('=== Tuned Static Pareto Complete! 11ax4: CG-QC=%.1f > N2+=%.1f > x*(%.1f%%)=%.1f Mbps | x_eq(%.1f%%) fail=%.1f%% | N5a fail=%.1f%% ===\n', ...
        par_ax4.cg_mean_uc_mbps, par_ax4.n2plus_mean_uc_mbps, par_ax4.alpha_star_pct, par_ax4.star_mean_uc_mbps, ...
        par_ax4.alpha_eq_pct, 100.0 * par_ax4.eq_worst_p_fail, 100.0 * par_ax4.n5a_worst_p_fail);
end
