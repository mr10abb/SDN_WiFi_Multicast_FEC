function out = calibrate_and_evaluate_v2_complete()
%CALIBRATE_AND_EVALUATE_V2_COMPLETE 2D Pareto calibration, SLA frontier & ET-feedback suite.
%
%   Exports to /home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v2/results/:
%     - v2_pareto_calibration.csv
%     - fig_v2_4_monte_carlo_pareto_calibration.{png,pdf}
%     - fig_v2_5_sla_and_static_baseline_frontier.{png,pdf}
%     - fig_v2_6_event_triggered_feedback_protocol.{png,pdf}
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    this_dir = fileparts(mfilename('fullpath'));
    addpath(this_dir);
    res_dir = fullfile(this_dir, 'results');
    if ~exist(res_dir, 'dir')
        mkdir(res_dir);
    end

    cfg0 = default_system_config_v2();
    rng(cfg0.sim.rng_seed, 'twister');

    fec = raptorq_block_sizing();
    ch  = interference_erasure_model();
    sel = sdn_fec_selectors_v2();
    uc  = unicast_renewal_goodput_v2();

    % =========================================================================
    % PART 1: 2D MONTE CARLO PARETO CALIBRATION (T_hold_s x T_90_s)
    % =========================================================================
    fprintf('[1/3] Running 2D Monte Carlo Pareto Calibration (T_hold x T_90)...\n');
    T_hold_grid = [2, 4, 6, 8, 12, 16];
    T_90_grid   = [4, 8, 12, 20, 35];
    Delta_t_cal = 2.0;

    cfg_cal = default_system_config_v2('ArchetypeIndex', 4, 'NumFlows', 2, 'NumUEsPerAP', 20, ...
        'FeedbackSchema', 'consolidated', 'FeedbackPeriod_s', 2.0, ...
        'Delta_t', Delta_t_cal, 'UseSelfScaling', true, ...
        'eta_up', 1.0, 'z_fa', 3.5, 'Delta_l_min', 0.015, 'z_surp', 2.0);
    cfg_cal.sim.N_cs_aps = 2; cfg_cal.sim.N_mc_aps_cs = 1;
    fl_cal = cfg_cal.flow;
    tm_cal = wifi_ppdu_timings(cfg_cal, 2);

    % Pre-generate common-random-number multi-scenario erasure traces (3 scenarios)
    %   Scen 1: Stationary heavy-burst CTMC (d=0.22, T_cyc=25ms, 40 epochs)
    %   Scen 2: Step recovery (0.05 -> 0.45 -> 0.05, 50 epochs)
    %   Scen 3: Intermittent OBSS bursts (20s @ d=0.40 / 20s @ d=0.05, 50 epochs)
    [os_05, oe_05, ne_05] = generate_ctmc_timeline(25000, 0.05, 20e-3);
    [os_22, oe_22, ne_22] = generate_ctmc_timeline(25000, 0.22, 25e-3);
    [os_40, oe_40, ne_40] = generate_ctmc_timeline(25000, 0.40, 20e-3);
    [os_45, oe_45, ne_45] = generate_ctmc_timeline(25000, 0.45, 20e-3);

    d_s1 = repmat(0.22, 1, 40);
    d_s2 = [repmat(0.05, 1, 15), repmat(0.45, 1, 15), repmat(0.05, 1, 20)];
    d_s3 = repmat([repmat(0.40, 1, 10), repmat(0.05, 1, 10)], 1, 3);
    d_s3 = d_s3(1:50);
    scen_d = {d_s1, d_s2, d_s3};

    U_cal = 20; U_norm_c = 19; blks_cal = 20;
    n_max_c = fl_cal.K_pkt + fl_cal.R_max;
    dt_pkt_c = fl_cal.T_w / n_max_c;

    % Pre-sample packet erasure cubes per scenario: cell{sc}(m, u, b, pkt)
    er_cubes = cell(1, 3);
    unif_fail = cell(1, 3);
    for sc = 1:3
        ds = scen_d{sc};
        M_sc = numel(ds);
        cub = false(M_sc, U_norm_c, blks_cal, n_max_c);
        uf  = rand(M_sc, U_norm_c, blks_cal);
        for m = 1:M_sc
            di = ds(m);
            if abs(di - 0.05) < 0.02
                os = os_05; oe = oe_05; ne = ne_05;
            elseif abs(di - 0.22) < 0.02
                os = os_22; oe = oe_22; ne = ne_22;
            elseif abs(di - 0.40) < 0.02
                os = os_40; oe = oe_40; ne = ne_40;
            else
                os = os_45; oe = oe_45; ne = ne_45;
            end
            for u = 1:U_norm_c
                rad_s = 0.55 + 0.90 * ((u / U_norm_c) ^ 1.5);
                t0_u  = 0.2 + mod((m - 1) * U_norm_c + (u - 1), 600) * 0.25;
                for b = 1:blks_cal
                    pts = t0_u + (b - 1) * fl_cal.T_w + (0:(n_max_c - 1)) .* dt_pkt_c;
                    ov  = check_intervals_overlap_ctmc(pts, tm_cal.tau_src, os, oe, ne);
                    cub(m, u, b, :) = rand(1, n_max_c) < min(0.90, 0.005 * rad_s + 0.80 .* double(ov));
                end
            end
        end
        er_cubes{sc} = cub;
        unif_fail{sc} = uf;
    end

    % Pre-compute unicast lookup table uc_lut(k+1, d_idx) for fast exact evaluation
    d_uniq = [0.05, 0.22, 0.40, 0.45];
    uc_lut = zeros(fl_cal.R_max + 1, numel(d_uniq));
    for id = 1:numel(d_uniq)
        cfg_d = cfg_cal; cfg_d.int.d_int = d_uniq(id);
        for k = 0:fl_cal.R_max
            ev = uc.evaluate_reclamation(cfg_d, [k, k], repmat(fl_cal, 1, 2), U_cal, 2);
            uc_lut(k + 1, id) = ev.BW_uc_sdn_bps / 1e6;
        end
    end

    % Evaluate all 30 (T_hold, T_90) grid points + v1 (Inf, Inf) + Unguarded (0, 4s)
    n_grid = numel(T_hold_grid) * numel(T_90_grid);
    pareto_rows = cell(n_grid + 2, 7);
    grid_uc     = zeros(numel(T_hold_grid), numel(T_90_grid));
    grid_fail   = zeros(numel(T_hold_grid), numel(T_90_grid));

    for ih = 1:numel(T_hold_grid)
        for it = 1:numel(T_90_grid)
            th = T_hold_grid(ih);
            t90 = T_90_grid(it);
            cfg_p = default_system_config_v2('ArchetypeIndex', 4, 'NumFlows', 2, 'NumUEsPerAP', 20, ...
                'Delta_t', Delta_t_cal, 'UseSelfScaling', true, ...
                'T_hold_s', th, 'T_90_s', t90, 'eta_up', 1.0, 'z_fa', 3.5, 'Delta_l_min', 0.015, 'z_surp', 2.0);
            [mean_uc_p, mean_fail_p, stat_fail_p] = eval_multi_scen_pareto( ...
                cfg_p, scen_d, er_cubes, unif_fail, uc_lut, d_uniq, sel, fec, false);
            grid_uc(ih, it)   = mean_uc_p;
            grid_fail(ih, it) = stat_fail_p;
            lin_idx = sub2ind(size(grid_uc), ih, it);
            pareto_rows(lin_idx, :) = {'grid', th, t90, mean_uc_p, mean_fail_p, stat_fail_p, false};
        end
    end

    % Evaluate v1 (T_hold = Inf, T_90 = Inf)
    cfg_v1p = default_system_config_v2('ArchetypeIndex', 4, 'NumFlows', 2, 'NumUEsPerAP', 20, ...
        'Delta_t', Delta_t_cal, 'UseSelfScaling', true, 'T_hold_s', Inf, 'T_90_s', Inf);
    [uc_v1_p, mean_v1_p, stat_v1_p] = eval_multi_scen_pareto( ...
        cfg_v1p, scen_d, er_cubes, unif_fail, uc_lut, d_uniq, sel, fec, false);
    pareto_rows(n_grid + 1, :) = {'v1_Inf', Inf, Inf, uc_v1_p, mean_v1_p, stat_v1_p, false};

    % Evaluate Unguarded (T_hold = 0, T_90 = 4s, no symbol surplus guard)
    cfg_ugp = default_system_config_v2('ArchetypeIndex', 4, 'NumFlows', 2, 'NumUEsPerAP', 20, ...
        'Delta_t', Delta_t_cal, 'UseSelfScaling', true, 'T_hold_s', 0.0, 'T_90_s', 4.0);
    [uc_ug_p, mean_ug_p, stat_ug_p] = eval_multi_scen_pareto( ...
        cfg_ugp, scen_d, er_cubes, unif_fail, uc_lut, d_uniq, sel, fec, true);
    pareto_rows(n_grid + 2, :) = {'unguarded', 0.0, 4.0, uc_ug_p, mean_ug_p, stat_ug_p, false};

    % Identify Pareto frontier & knee among the 30 grid points
    uc_all   = grid_uc(:);
    fail_all = grid_fail(:);
    is_pf = false(n_grid, 1);
    for a = 1:n_grid
        dom = any((fail_all <= fail_all(a) + 1e-12) & (uc_all >= uc_all(a) - 1e-12) & ...
            ((fail_all < fail_all(a) - 1e-12) | (uc_all > uc_all(a) + 1e-12)));
        is_pf(a) = ~dom;
    end
    pf_idx = find(is_pf);
    [~, pf_ord] = sort(fail_all(pf_idx));
    pf_idx = pf_idx(pf_ord);

    % Select Pareto knee minimizing normalized Euclidean distance to utopia (min fail, max uc)
    uc_rng   = max(1e-6, max(uc_all) - min(uc_all));
    fail_rng = max(1e-6, max(fail_all) - min(fail_all));
    dist_utopia = sqrt(((fail_all(pf_idx) - min(fail_all)) / fail_rng).^2 + ...
                       ((max(uc_all) - uc_all(pf_idx)) / uc_rng).^2);
    [~, k_best_pos] = min(dist_utopia);
    knee_lin = pf_idx(k_best_pos);
    [ih_star, it_star] = ind2sub(size(grid_uc), knee_lin);
    T_hold_star = T_hold_grid(ih_star);
    T_90_star   = T_90_grid(it_star);
    for a = 1:n_grid
        pareto_rows{a, 7} = is_pf(a);
    end
    pareto_rows{knee_lin, 1} = 'pareto_knee';

    T_par = cell2table(pareto_rows, 'VariableNames', ...
        {'tag', 'T_hold_s', 'T_90_s', 'mean_uc_mbps', 'mean_all_scen_fail_pct', 'stat_mean_fail_pct', 'is_pareto'});
    par_csv = fullfile(res_dir, 'v2_pareto_calibration.csv');
    writetable(T_par, par_csv);

    % --- Panel 4(b): Self-Scaling Invariance across eps_blk & Archetypes 1..4 ---
    eps_test = [1e-2, 1e-3, 1e-4];
    arch_test = 1:4;
    settle_ss  = zeros(numel(eps_test), numel(arch_test));
    settle_fix = zeros(numel(eps_test), numel(arch_test));
    sla_rat_ss  = zeros(numel(eps_test), numel(arch_test));
    sla_rat_fix = zeros(numel(eps_test), numel(arch_test));

    for ie = 1:numel(eps_test)
        for ia = 1:numel(arch_test)
            ep = eps_test(ie);
            cfg_ss = default_system_config_v2('ArchetypeIndex', ia, 'TargetBlockFailRate', ep, ...
                'Delta_t', 2.0, 'T_hold_s', T_hold_star, 'T_90_s', T_90_star, 'UseSelfScaling', true);
            cfg_fx = default_system_config_v2('ArchetypeIndex', ia, 'TargetBlockFailRate', ep, ...
                'Delta_t', 2.0, 'UseSelfScaling', false);
            cfg_fx.ctrl.kappa_conf = 0.5; cfg_fx.ctrl.Delta_l_cp = 0.04;
            cfg_fx.ctrl.M_hold = 3; cfg_fx.ctrl.beta_dec = 0.35;

            [st_s, sr_s] = eval_scaling_invariance_step(cfg_ss, sel, fec, ch);
            [st_f, sr_f] = eval_scaling_invariance_step(cfg_fx, sel, fec, ch);
            settle_ss(ie, ia)  = st_s;
            settle_fix(ie, ia) = st_f;
            sla_rat_ss(ie, ia)  = sr_s;
            sla_rat_fix(ie, ia) = sr_f;
        end
    end

    % --- Panel 4(c): Service-Preserving Multicast Cap (rho_uc_min=0.20, mu_guard=0.08, S=4) ---
    d_4c = 0.0:0.06:0.60;
    uc_4c_cg = zeros(size(d_4c)); uc_4c_pa = zeros(size(d_4c));
    uc_4c_fl = zeros(size(d_4c));
    ql_4c_cg = zeros(size(d_4c)); ql_4c_pa = zeros(size(d_4c));
    rho_cap_4c = 0.72;

    for id = 1:numel(d_4c)
        di = d_4c(id);
        cfg_4c = default_system_config_v2('ArchetypeIndex', 4, 'SourcePktsPerBlock', 20, ...
            'BlockWindow_s', 0.200, 'InterferenceDutyCycle', di, 'CCAMode', 0, ...
            'rho_uc_min_D', 0.20, 'mu_guard_D', 0.08, 'rho_max_D', 0.72, ...
            'Delta_t', 2.0, 'T_hold_s', T_hold_star, 'T_90_s', T_90_star, 'UseSelfScaling', true);
        cfg_4c.sim.N_cs_aps = 2; cfg_4c.sim.N_mc_aps_cs = 1;
        tm_4c = wifi_ppdu_timings(cfg_4c, 4);
        rt_4c = uc.markov_unicast_rate(cfg_4c);
        uc_4c_fl(id) = cfg_4c.ctrl.rho_uc_min_D * rt_4c.R_eff_bps / 1e6;

        l_rf_4c = ch.marginal_erasure(tm_4c.tau_src, 0.005, 0.85, 0, di, 10e-3);
        [l_sp_4c, ~] = ch.generate_spatial_ue_losses(25, max(0.01, l_rf_4c), 0.35, 0.04);
        [lq_4c, ~] = sel.protected_subcohort_stats(l_sp_4c, zeros(25, 1), cfg_4c.flow.gamma);
        flows_4c = repmat(cfg_4c.flow, 1, 4);

        % Simulate 25 epochs for CG-QC vs uncapped Policy A
        st_4cg = arrayfun(@(~) sel.init_conformal_state(lq_4c), 1:4, 'UniformOutput', false);
        l_4cg = repmat({l_sp_4c}, 1, 4); e_4cg = repmat({zeros(25, 1)}, 1, 4);
        dr_4pa = zeros(1, 4);
        l_4pa = repmat({l_sp_4c}, 1, 4); e_4pa = repmat({zeros(25, 1)}, 1, 4);
        for m = 1:25
            [k_cg4, info_cg4] = sel.policy_cg_qc_selector(l_4cg, e_4cg, repmat(8.0, 1, 4), st_4cg, flows_4c, cfg_4c, fec, cfg_4c.ctrl);
            bgt_cg4 = uc.airtime_budget(cfg_4c, k_cg4, flows_4c, 25, 4);
            [lt_cg4, lq_drop_cg] = uc.ap_queue_loss_factor(bgt_cg4.rho_mc_sdn, rho_cap_4c, l_sp_4c);
            for p = 1:4
                e_4cg{p} = arrayfun(@(lu) fec.block_fail_sym(k_cg4(p), lu, cfg_4c.flow.K_pkt, cfg_4c.flow.G_src, 1.0, 2.0), lt_cg4);
                l_4cg{p} = lt_cg4;
            end
            st_4cg = sel.cg_qc_update_states(l_4cg, e_4cg, repmat(8.0, 1, 4), st_4cg, k_cg4, info_cg4.k_qc, flows_4c, cfg_4c.ctrl, fec);

            k_pa4 = zeros(1, 4);
            for p = 1:4
                [k_pa4(p), ~, dr_4pa(p)] = sel.policy_a_quantile_conformal(l_4pa{p}, e_4pa{p}, dr_4pa(p), flows_4c(p), cfg_4c.ctrl, fec);
            end
            bgt_pa4 = uc.airtime_budget(cfg_4c, k_pa4, flows_4c, 25, 4);
            [lt_pa4, lq_drop_pa] = uc.ap_queue_loss_factor(bgt_pa4.rho_mc_sdn, rho_cap_4c, l_sp_4c);
            for p = 1:4
                e_4pa{p} = arrayfun(@(lu) fec.block_fail_sym(k_pa4(p), lu, cfg_4c.flow.K_pkt, cfg_4c.flow.G_src, 1.0, 2.0), lt_pa4);
                l_4pa{p} = lt_pa4;
            end
        end
        rho_uc_cg4 = max(0.0, 1.0 - bgt_cg4.rho_int - bgt_cg4.rho_admin - bgt_cg4.rho_fb_sdn - min(bgt_cg4.rho_mc_sdn, rho_cap_4c));
        rho_uc_pa4 = max(0.0, 1.0 - bgt_pa4.rho_int - bgt_pa4.rho_admin - bgt_pa4.rho_fb_sdn - min(bgt_pa4.rho_mc_sdn, rho_cap_4c));
        uc_4c_cg(id) = rho_uc_cg4 * rt_4c.R_eff_bps / 1e6;
        uc_4c_pa(id) = rho_uc_pa4 * rt_4c.R_eff_bps / 1e6;
        ql_4c_cg(id) = 100.0 * mean(lq_drop_cg);
        ql_4c_pa(id) = 100.0 * mean(lq_drop_pa);
    end

    % Plot Figure v2-4
    fig4 = figure('Name', 'v2 Fig 4: 2D Pareto Calibration, Self-Scaling & Service Floor', ...
        'Color', 'w', 'Position', [40, 60, 1580, 490], 'Visible', 'off');
    tl4 = tiledlayout(fig4, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    nexttile(tl4, 1); hold on; grid on; box on;
    cmap4 = parula(numel(T_hold_grid));
    for ih = 1:numel(T_hold_grid)
        scatter(grid_fail(ih, :), grid_uc(ih, :), 46, cmap4(ih, :), 'filled', ...
            'MarkerEdgeColor', [0.25, 0.25, 0.25], 'DisplayName', sprintf('T_{hold}=%ds', T_hold_grid(ih)));
    end
    plot(fail_all(pf_idx), uc_all(pf_idx), 'k-', 'LineWidth', 1.7, 'DisplayName', 'Pareto Frontier');
    plot(stat_v1_p, uc_v1_p, 's', 'MarkerSize', 9, 'MarkerFaceColor', [0.35, 0.35, 0.35], 'MarkerEdgeColor', 'k', 'DisplayName', 'v1 (\infty)');
    plot(stat_ug_p, uc_ug_p, '^', 'MarkerSize', 9, 'MarkerFaceColor', [0.85, 0.33, 0.10], 'MarkerEdgeColor', 'k', 'DisplayName', 'Unguarded (0, 4s)');
    plot(grid_fail(ih_star, it_star), grid_uc(ih_star, it_star), 'p', 'MarkerSize', 14, ...
        'MarkerFaceColor', [1.0, 0.84, 0.0], 'MarkerEdgeColor', 'k', 'LineWidth', 1.2, ...
        'DisplayName', sprintf('Knee (%ds, %ds)', T_hold_star, T_90_star));
    xlabel('Stationary Heavy-Burst Post-FEC Fail (%)');
    ylabel('Mean Multi-Scenario Unicast Goodput (Mbps)');
    title('(a) 2D Monte Carlo Pareto Calibration (T_{hold} \times T_{90})');
    legend('Location', 'southeast', 'FontSize', 6.3, 'NumColumns', 2);

    nexttile(tl4, 2); hold on; grid on; box on;
    x_ss = 1:3;
    bar_data = [mean(settle_fix, 2), mean(settle_ss, 2)];
    b4b = bar(x_ss, bar_data, 'grouped');
    b4b(1).FaceColor = [0.85, 0.33, 0.10]; b4b(1).DisplayName = 'Fixed (\kappa=0.5, \Deltal_{cp}=0.04) Settle';
    b4b(2).FaceColor = [0.00, 0.45, 0.74]; b4b(2).DisplayName = 'Self-Scaling (\kappa^*, \Deltal_{cp}^*) Settle';
    ylabel('Mean Post-Burst Settling Time (Epochs)');
    ylim([0, max(bar_data(:)) * 1.25 + 2]);
    yyaxis right
    plot(x_ss, mean(sla_rat_fix, 2), '--s', 'Color', [0.75, 0.12, 0.25], 'LineWidth', 1.8, 'DisplayName', 'Fixed SLA Ratio (Fail/\epsilon_{blk})');
    plot(x_ss, mean(sla_rat_ss, 2),  '-o',  'Color', [0.10, 0.58, 0.28], 'MarkerFaceColor', [0.10, 0.58, 0.28], 'LineWidth', 2.0, 'DisplayName', 'Self-Scaling SLA Ratio');
    ylabel('Normalized SLA Ratio (Mean Fail / \epsilon_{blk})');
    xticks(1:3); xticklabels({'\epsilon_{blk}=10^{-2}', '\epsilon_{blk}=10^{-3}', '\epsilon_{blk}=10^{-4}'});
    xlabel('Target Block Failure SLA \epsilon_{blk} (Mean Across A1-A4)');
    title('(b) Self-Scaling Invariance Across \epsilon_{blk} & Archetypes');
    legend('Location', 'northwest', 'FontSize', 6.3);

    nexttile(tl4, 3); hold on; grid on; box on;
    yyaxis left
    plot(d_4c, uc_4c_cg, '-o', 'Color', [0.00, 0.45, 0.74], 'MarkerFaceColor', [0.00, 0.45, 0.74], 'LineWidth', 2.0, 'DisplayName', 'v2 CG-QC Unicast');
    plot(d_4c, uc_4c_pa, '-s', 'Color', [0.85, 0.33, 0.10], 'MarkerFaceColor', [0.85, 0.33, 0.10], 'LineWidth', 1.8, 'DisplayName', 'v1 Uncapped Policy A');
    plot(d_4c, uc_4c_fl, 'k--', 'LineWidth', 1.5, 'DisplayName', 'Service Floor \rho_{uc}^{min} R_{eff}');
    ylabel('Residual Unicast Goodput (Mbps)');
    ylim([-1, 44]);
    yyaxis right
    plot(d_4c, ql_4c_cg, ':^', 'Color', [0.10, 0.58, 0.28], 'LineWidth', 1.8, 'DisplayName', 'v2 CG-QC Queue Drop (%)');
    plot(d_4c, ql_4c_pa, '-.v','Color', [0.75, 0.12, 0.25], 'LineWidth', 1.8, 'DisplayName', 'v1 Policy A Queue Drop (%)');
    ylabel('AP Downlink Queue Overflow (%)');
    ylim([-2, 85]);
    xlabel('Interference Duty Cycle d_{int}');
    title('(c) Service-Floor Cap (\rho_{uc}^{min}=0.20, \mu=0.08, S=4)');
    legend('Location', 'northeast', 'FontSize', 6.5);

    title(tl4, sprintf('Version 2 Pareto Calibration (Knee: T_{hold}^*= %ds, T_{90}^*= %ds), Self-Scaling & Service Floor (C_{cal}=0)', ...
        T_hold_star, T_90_star), 'FontWeight', 'bold', 'FontSize', 11.5);
    save_fig_v2(fig4, res_dir, 'fig_v2_4_monte_carlo_pareto_calibration');
    close(fig4);

    % =========================================================================
    % PART 2: SLA & STATIC BASELINE FRONTIER (Fig v2-5)
    % =========================================================================
    fprintf('[2/3] Running SLA-vs-Static Crossover & 2D Frontier Analysis...\n');
    d_5 = 0.0:0.04:0.60;
    gammas_5 = [0.80, 0.90, 0.95, 0.99];
    r_stat_5 = [7, 14, 21]; % alpha_static in {20%, 40%, 60%} for K_pkt=35
    alpha_lbl = {'Static 20% (r=7)', 'Static 40% (r=14)', 'Static 60% (r=21)'};

    cfg5 = default_system_config_v2('ArchetypeIndex', 4, 'NumFlows', 2, 'NumUEsPerAP', 40, ...
        'InterferenceDutyCycle', 0.15, 'CCAMode', 1, 'FeedbackSchema', 'consolidated', 'FeedbackPeriod_s', 4.0);
    cfg5.sim.N_cs_aps = 2; cfg5.sim.N_mc_aps_cs = 1;
    tm5 = wifi_ppdu_timings(cfg5, 2);

    uc_g_5   = zeros(numel(gammas_5), numel(d_5));
    deliv_g_5= zeros(numel(gammas_5), numel(d_5));
    uc_st_5  = zeros(numel(r_stat_5), numel(d_5));
    deliv_st_5 = zeros(numel(r_stat_5), numel(d_5));
    deliv_all_g95 = zeros(size(d_5));

    for id = 1:numel(d_5)
        di = d_5(id);
        cfg_d = cfg5; cfg_d.int.d_int = di;
        l_nom = ch.marginal_erasure(tm5.tau_src, 0.005, 0.85, 1, di, 10e-3);
        [l_sp5, ~] = ch.generate_spatial_ue_losses(40, max(0.008, l_nom), 0.70, 0.0);

        for ig = 1:numel(gammas_5)
            [lq_g, ~, pidx] = sel.protected_subcohort_stats(l_sp5, zeros(40, 1), gammas_5(ig));
            r_g = fec.min_repair_exact(lq_g, lq_g, cfg_d.flow);
            ev_g = uc.evaluate_reclamation(cfg_d, [r_g, r_g], repmat(cfg_d.flow, 1, 2), 40, 2);
            uc_g_5(ig, id) = ev_g.BW_uc_sdn_bps / 1e6;
            pf_u = arrayfun(@(lu) fec.block_fail_sym(r_g, lu, cfg_d.flow.K_pkt, cfg_d.flow.G_src, 1.0, 2.0), l_sp5);
            deliv_g_5(ig, id) = 100.0 * (1.0 - mean(pf_u(pidx)));
            if ig == 3 % gamma = 0.95
                deliv_all_g95(id) = 100.0 * (1.0 - mean(pf_u));
            end
        end

        for is = 1:numel(r_stat_5)
            rs = r_stat_5(is);
            cfg_s = cfg_d; cfg_s.flow.r_static = rs;
            ev_s = uc.evaluate_reclamation(cfg_s, [rs, rs], repmat(cfg_s.flow, 1, 2), 0, 2);
            uc_st_5(is, id) = ev_s.BW_uc_base_bps / 1e6;
            pf_s = arrayfun(@(lu) fec.block_fail_sym(rs, lu, cfg_s.flow.K_pkt, cfg_s.flow.G_src, 1.0, 2.0), l_sp5);
            deliv_st_5(is, id) = 100.0 * (1.0 - mean(pf_s));
        end
    end

    % Crossover d_cross between gamma=0.95 adaptive SDN & Static 40% (r=14)
    diff_uc_40 = uc_g_5(3, :) - uc_st_5(2, :);
    idx_cr = find(diff_uc_40 < 0, 1, 'first');
    if isempty(idx_cr), idx_cr = numel(d_5); end
    d_cross_40 = d_5(idx_cr);

    % --- Panel 5(c): 2D Frontier over gamma x eps_blk at d_int = 0.15 ---
    g_2d = [0.80, 0.85, 0.90, 0.95, 0.99];
    e_2d = [1e-2, 1e-3, 1e-4];
    reclaim_2d = zeros(numel(e_2d), numel(g_2d));
    ovh_2d     = zeros(numel(e_2d), numel(g_2d));

    cfg5c = cfg5; cfg5c.int.d_int = 0.15;
    cfg5c.flow.r_static = 14;
    l_nom_5c = ch.marginal_erasure(tm5.tau_src, 0.005, 0.85, 1, 0.15, 10e-3);
    [l_sp_5c, ~] = ch.generate_spatial_ue_losses(40, max(0.008, l_nom_5c), 0.70, 0.0);
    ev_st_5c = uc.evaluate_reclamation(cfg5c, [14, 14], repmat(cfg5c.flow, 1, 2), 0, 2);
    bw_st40_5c = ev_st_5c.BW_uc_base_bps / 1e6;

    for ie = 1:numel(e_2d)
        for ig = 1:numel(g_2d)
            cfg_c = cfg5c; cfg_c.flow.eps_blk = e_2d(ie); cfg_c.flow.gamma = g_2d(ig);
            [lq_c, ~] = sel.protected_subcohort_stats(l_sp_5c, zeros(40, 1), g_2d(ig));
            r_c = fec.min_repair_exact(lq_c, lq_c, cfg_c.flow);
            ev_c = uc.evaluate_reclamation(cfg_c, [r_c, r_c], repmat(cfg_c.flow, 1, 2), 40, 2);
            reclaim_2d(ie, ig) = ev_c.BW_uc_sdn_bps / 1e6 - bw_st40_5c;
            ovh_2d(ie, ig)     = 100.0 * r_c / cfg_c.flow.K_pkt;
        end
    end

    % Plot Figure v2-5
    fig5 = figure('Name', 'v2 Fig 5: SLA & Static Baseline Frontier', ...
        'Color', 'w', 'Position', [40, 60, 1580, 490], 'Visible', 'off');
    tl5 = tiledlayout(fig5, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    nexttile(tl5, 1); hold on; grid on; box on;
    g_cols = {[0.10, 0.58, 0.28], [0.00, 0.62, 0.75], [0.00, 0.45, 0.74], [0.49, 0.18, 0.56]};
    for ig = 1:numel(gammas_5)
        plot(d_5, uc_g_5(ig, :), '-', 'Color', g_cols{ig}, 'LineWidth', 1.9, ...
            'DisplayName', sprintf('SDN \\gamma=%.2f', gammas_5(ig)));
    end
    st_stys = {':', '--', '-.'};
    st_cols = {[0.85, 0.33, 0.10], [0.35, 0.35, 0.35], [0.20, 0.20, 0.20]};
    for is = 1:numel(r_stat_5)
        plot(d_5, uc_st_5(is, :), st_stys{is}, 'Color', st_cols{is}, 'LineWidth', 1.7, ...
            'DisplayName', alpha_lbl{is});
    end
    xline(d_cross_40, 'k:', 'LineWidth', 1.3, 'DisplayName', sprintf('40%% Crossover d=%.2f', d_cross_40));
    xlabel('Interference Duty Cycle d_{int}');
    ylabel('Residual Unicast Goodput (Mbps)');
    title('(a) Unicast Goodput Across \gamma & Static Baselines');
    legend('Location', 'northeast', 'FontSize', 6.4, 'NumColumns', 2);
    xlim([0, 0.60]); ylim([0, 44]);

    nexttile(tl5, 2); hold on; grid on; box on;
    plot(d_5, deliv_g_5(3, :), '-', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 2.1, 'DisplayName', 'SDN Protected (\gamma=0.95)');
    plot(d_5, deliv_all_g95, '--', 'Color', [0.00, 0.62, 0.75], 'LineWidth', 1.8, 'DisplayName', 'SDN All-UE (\gamma=0.95)');
    for is = 1:numel(r_stat_5)
        plot(d_5, deliv_st_5(is, :), st_stys{is}, 'Color', st_cols{is}, 'LineWidth', 1.7, 'DisplayName', alpha_lbl{is});
    end
    xline(d_cross_40, 'k:', 'LineWidth', 1.3, 'HandleVisibility', 'off');
    text(0.08, 36, {'Low d_{int}: SDN Reclaims', 'Unicast Bandwidth'}, 'FontSize', 7.5, 'FontWeight', 'bold', 'Color', [0.00, 0.45, 0.74]);
    text(0.36, 72, {'High d_{int}: SDN Invests', 'in Reliability'}, 'FontSize', 7.5, 'FontWeight', 'bold', 'Color', [0.75, 0.12, 0.25]);
    xlabel('Interference Duty Cycle d_{int}');
    ylabel('Block Delivery Rate (%)');
    title('(b) Crossover l_{cross}: Reclamation vs. Reliability');
    legend('Location', 'southwest', 'FontSize', 6.8);
    xlim([0, 0.60]); ylim([0, 104]);

    nexttile(tl5, 3);
    imagesc(reclaim_2d);
    colormap(gca, parula);
    cb5 = colorbar; cb5.Label.String = 'Reclaimed Unicast vs. 40% Static (Mbps)';
    for r = 1:numel(e_2d)
        for c = 1:numel(g_2d)
            txt_c = 'k';
            if reclaim_2d(r, c) < min(reclaim_2d(:)) + 0.45 * (max(reclaim_2d(:)) - min(reclaim_2d(:)))
                txt_c = 'w';
            end
            text(c, r, sprintf('%+.2f\n(%.0f%%)', reclaim_2d(r, c), ovh_2d(r, c)), ...
                'HorizontalAlignment', 'center', 'FontSize', 8.0, 'FontWeight', 'bold', 'Color', txt_c);
        end
    end
    xticks(1:numel(g_2d)); xticklabels({'0.80', '0.85', '0.90', '0.95', '0.99'});
    yticks(1:numel(e_2d)); yticklabels({'10^{-2}', '10^{-3}', '10^{-4}'});
    xlabel('Spatial Coverage Quantile \gamma');
    ylabel('Target Block Fail \epsilon_{blk}');
    title('(c) 2D SLA Frontier: Reclaimed Mbps & (FEC Ovh%)');

    title(tl5, 'Input SLA (\gamma, \epsilon_{blk}) & Static FEC Baseline (20%/40%/60%) Crossover Frontier (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    save_fig_v2(fig5, res_dir, 'fig_v2_5_sla_and_static_baseline_frontier');
    close(fig5);

    % =========================================================================
    % PART 3: EVENT-TRIGGERED SOFT-STATE FEEDBACK PROTOCOL (Fig v2-6)
    % =========================================================================
    fprintf('[3/3] Running Event-Triggered Dual-Mode Feedback Evaluation...\n');
    cfg6 = default_system_config_v2('ArchetypeIndex', 4, 'InterferenceDutyCycle', 0.14, 'CCAMode', 1);
    cfg6.sim.N_cs_aps = 2; cfg6.sim.N_mc_aps_cs = 1;

    % --- 6(a) 802.11n OFDM Symbol-Quantum Staircase (1..300 B) ---
    bytes_grid = 1:300;
    cfg6a = default_system_config_v2('ArchetypeIndex', 4, 'InterferenceDutyCycle', 0.0, 'CCAMode', 1);
    tx_udp_us  = zeros(size(bytes_grid));
    tx_tcp_us  = zeros(size(bytes_grid));
    tx_http_ms = zeros(size(bytes_grid));
    for ib = 1:numel(bytes_grid)
        b_app = bytes_grid(ib) * 8;
        r_u = uc.compute_event_triggered_fb_airtime(cfg6a, 0.0, 1, 4, ...
            struct('protocol', 'udp', 'S_diag_bits', b_app, 'T_fb_min', 1.0, 'R_phy_fb', 58.5e6));
        r_t = uc.compute_event_triggered_fb_airtime(cfg6a, 0.0, 1, 4, ...
            struct('protocol', 'tcp_persistent', 'S_diag_bits', b_app, 'T_fb_min', 1.0, 'R_phy_fb', 58.5e6));
        r_h = uc.compute_event_triggered_fb_airtime(cfg6a, 0.0, 1, 4, ...
            struct('protocol', 'http11', 'S_diag_bits', b_app, 'T_fb_min', 1.0, 'R_phy_fb', 58.5e6));
        tx_udp_us(ib)  = r_u.tau_cycle_s * 1e6;
        tx_tcp_us(ib)  = r_t.tau_cycle_s * 1e6;
        tx_http_ms(ib) = r_h.tau_cycle_s * 1e3;
    end

    % --- 6(b) rho_fb (%) & Unicast Goodput vs N_UE = 5..250 (FB-1..FB-5) ---
    nue_6b = [5, 15, 30, 50, 80, 120, 160, 200, 250];
    rho_fb_mat = zeros(5, numel(nue_6b));
    uc_fb_mat  = zeros(5, numel(nue_6b));
    rt6b = uc.markov_unicast_rate(cfg6);
    bgt_mc_ref = uc.airtime_budget(cfg6, [12, 12], repmat(cfg6.flow, 1, 2), 0, 2);

    for in = 1:numel(nue_6b)
        nu = nue_6b(in);
        f1 = uc.compute_event_triggered_fb_airtime(cfg6, 0.10, nu, 4, ...
            struct('protocol', 'http11', 'S_diag_bits', 275 * 8, 'T_fb_min', 1.0, 'R_phy_fb', 19.5e6));
        f2 = uc.compute_event_triggered_fb_airtime(cfg6, 0.10, nu, 4, ...
            struct('protocol', 'udp', 'S_diag_bits', 40 * 8, 'T_fb_min', 1.0, 'R_phy_fb', 19.5e6));
        f3 = uc.compute_event_triggered_fb_airtime(cfg6, 0.10, nu, 4, ...
            struct('protocol', 'udp', 'S_diag_bits', 40 * 8, 'T_fb_min', 15.0, 'R_phy_fb', 19.5e6));
        f4 = uc.compute_event_triggered_fb_airtime(cfg6, 0.10, nu, 4, ...
            struct('protocol', 'event_triggered', 'S_hb_bits', 14 * 8, 'S_diag_bits', 48 * 8, ...
            'T_fb_max', 15.0, 'T_fb_min', 1.0, 'use_k_target', false, 'R_phy_fb', 19.5e6));
        f5 = uc.compute_event_triggered_fb_airtime(cfg6, 0.10, nu, 4, ...
            struct('protocol', 'event_triggered', 'S_hb_bits', 14 * 8, 'S_diag_bits', 48 * 8, ...
            'T_fb_max', 15.0, 'T_fb_min', 1.0, 'use_k_target', true, 'K_target_fb', 30, 'R_phy_fb', 19.5e6));

        f_all = [f1, f2, f3, f4, f5];
        for ik = 1:5
            rho_fb_mat(ik, in) = 100.0 * f_all(ik).rho_fb;
            rho_uc_k = max(0.0, 1.0 - bgt_mc_ref.rho_int - bgt_mc_ref.rho_admin - bgt_mc_ref.rho_mc_sdn - f_all(ik).rho_fb);
            uc_fb_mat(ik, in) = rho_uc_k * rt6b.R_eff_bps / 1e6;
        end
    end

    % --- 6(c) Step-Onset Reaction Time / Outage vs T_fb & Lease De-Biasing ---
    T_fb_6c = [1, 3, 5, 10, 15, 20, 30];
    outage_per_6c = zeros(size(T_fb_6c));
    outage_et_6c  = zeros(size(T_fb_6c));
    bias_lease_6c = zeros(size(T_fb_6c));
    bias_naive_6c = zeros(size(T_fb_6c));

    r_pre_6c  = fec.min_repair_exact(0.05, 0.05, cfg6.flow);
    r_post_6c = fec.min_repair_exact(0.35, 0.35, cfg6.flow);
    p_fail_pre_jump  = fec.block_fail_asym(r_pre_6c, 0.35, 0.35, cfg6.flow);
    p_fail_post_jump = fec.block_fail_asym(r_post_6c, 0.35, 0.35, cfg6.flow);
    T_eval_6c = 20.0; % 20 s step-response horizon
    [l_sp_6c, ~] = ch.generate_spatial_ue_losses(50, 0.06, 0.85, 0.04);

    for it = 1:numel(T_fb_6c)
        tfb = T_fb_6c(it);
        lag_per = min(1.0, (0.5 * tfb) / T_eval_6c);
        lag_et  = min(1.0, (cfg6.fb.T_fb_min + 0.5 * cfg6.fb.tau_dith_max) / T_eval_6c);
        outage_per_6c(it) = 100.0 * (lag_per * p_fail_pre_jump + (1.0 - lag_per) * p_fail_post_jump);
        outage_et_6c(it)  = 100.0 * (lag_et  * p_fail_pre_jump + (1.0 - lag_et)  * p_fail_post_jump);

        cfg_db = cfg6; cfg_db.fb.T_fb_max = tfb;
        db_r = sel.et_telemetry_debias_sim(l_sp_6c, max(60.0, 4.0 * tfb), cfg_db.fb, cfg_db.ctrl, cfg_db.flow, 0.02);
        bias_lease_6c(it) = db_r.mean_bias_lease;
        bias_naive_6c(it) = db_r.mean_bias_naive;
    end

    % Plot Figure v2-6
    fig6 = figure('Name', 'v2 Fig 6: Event-Triggered Soft-State UDP Feedback Protocol', ...
        'Color', 'w', 'Position', [40, 60, 1580, 490], 'Visible', 'off');
    tl6 = tiledlayout(fig6, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    nexttile(tl6, 1); hold on; grid on; box on;
    yyaxis left
    stairs(bytes_grid, tx_udp_us, '-',  'Color', [0.00, 0.45, 0.74], 'LineWidth', 2.0, 'DisplayName', 'UDP Staircase (\mus)');
    stairs(bytes_grid, tx_tcp_us, '--', 'Color', [0.10, 0.58, 0.28], 'LineWidth', 1.7, 'DisplayName', 'Persistent TCP (\mus)');
    plot(14, tx_udp_us(14), 'o', 'MarkerSize', 7.5, 'MarkerFaceColor', [0.00, 0.45, 0.74], 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    plot(40, tx_udp_us(40), 's', 'MarkerSize', 7.5, 'MarkerFaceColor', [0.85, 0.33, 0.10], 'MarkerEdgeColor', 'k', 'HandleVisibility', 'off');
    text(14, tx_udp_us(14) - 18, '14B: 3sym (193.5\mus)', 'FontSize', 7.2, 'FontWeight', 'bold', 'Color', [0.00, 0.45, 0.74]);
    text(46, tx_udp_us(40) + 12, '40B: 4sym (197.5\mus)', 'FontSize', 7.2, 'FontWeight', 'bold', 'Color', [0.85, 0.33, 0.10]);
    ylabel('UDP / Persistent TCP Exchange (\mus)');
    ylim([160, 460]);
    yyaxis right
    stairs(bytes_grid, tx_http_ms, '-.', 'Color', [0.75, 0.12, 0.25], 'LineWidth', 1.8, 'DisplayName', 'Multi-Txn HTTP/1.1 (ms)');
    ylabel('HTTP/1.1 Multi-Transaction Time (ms)');
    ylim([1.15, 1.55]);
    xlabel('Feedback Application Payload Size (Bytes)');
    title('(a) 802.11n OFDM Symbol-Quantum Staircase (HT-MCS 6)');
    legend('Location', 'northwest', 'FontSize', 6.8);

    nexttile(tl6, 2); hold on; grid on; box on;
    fb_lbls = {'FB-1 HTTP/TCP 275B@1s', 'FB-2 UDP 40B@1s', 'FB-3 UDP 40B@15s', ...
               'FB-4 ET (14B@15s/48B@1s)', 'FB-5 ET + K_{target}=30'};
    fb_cols = {[0.75, 0.12, 0.25], [0.85, 0.33, 0.10], [0.93, 0.69, 0.13], [0.00, 0.45, 0.74], [0.10, 0.58, 0.28]};
    fb_mks  = {'v', 's', '^', 'o', 'd'};
    yyaxis left
    for ik = 1:5
        plot(nue_6b, rho_fb_mat(ik, :), ['-', fb_mks{ik}], 'Color', fb_cols{ik}, ...
            'MarkerFaceColor', fb_cols{ik}, 'MarkerSize', 5.5, 'LineWidth', 1.7, 'DisplayName', fb_lbls{ik});
    end
    set(gca, 'YScale', 'log');
    ylabel('Uplink Feedback Airtime \rho_{fb} (%) [Log]');
    ylim([0.04, 150]);
    yyaxis right
    plot(nue_6b, uc_fb_mat(1, :), ':v', 'Color', [0.75, 0.12, 0.25], 'LineWidth', 1.5, 'DisplayName', 'FB-1 Unicast (Mbps)');
    plot(nue_6b, uc_fb_mat(5, :), ':d', 'Color', [0.10, 0.58, 0.28], 'LineWidth', 1.6, 'DisplayName', 'FB-5 Unicast (Mbps)');
    ylabel('Residual Unicast Goodput (Mbps)');
    ylim([0, 34]);
    xlabel('Co-Channel UE Population N_{UE}');
    title('(b) Feedback Airtime & Unicast Impact vs. N_{UE}');
    legend('Location', 'northwest', 'FontSize', 6.0, 'NumColumns', 2);

    nexttile(tl6, 3); hold on; grid on; box on;
    yyaxis left
    plot(T_fb_6c, outage_per_6c, '-s', 'Color', [0.85, 0.33, 0.10], 'MarkerFaceColor', [0.85, 0.33, 0.10], 'LineWidth', 1.9, 'DisplayName', 'Periodic-Only Outage (%)');
    plot(T_fb_6c, outage_et_6c,  '-o', 'Color', [0.00, 0.45, 0.74], 'MarkerFaceColor', [0.00, 0.45, 0.74], 'LineWidth', 2.0, 'DisplayName', 'Event-Triggered Outage (%)');
    ylabel('Step-Jump Transient Outage (%)');
    ylim([0, max(outage_per_6c) * 1.18 + 2]);
    yyaxis right
    plot(T_fb_6c, bias_naive_6c, '--^', 'Color', [0.75, 0.12, 0.25], 'LineWidth', 1.8, 'DisplayName', 'Naive Short-Win Bias |l_{srv}^*-l^*|');
    plot(T_fb_6c, bias_lease_6c, '-d',  'Color', [0.10, 0.58, 0.28], 'MarkerFaceColor', [0.10, 0.58, 0.28], 'LineWidth', 2.0, 'DisplayName', 'Prop. 6 Lease De-Biased');
    ylabel('Quantile Estimation Bias |l_{srv}^* - l^*|');
    ylim([0, max([bias_naive_6c, bias_lease_6c]) * 1.35 + 0.005]);
    xlabel('Slow Heartbeat / Reporting Period T_{fb} (s)');
    title('(c) Reaction Lag & Prop. 6 Soft-State Lease De-Biasing');
    legend('Location', 'northwest', 'FontSize', 6.5);

    title(tl6, 'Event-Triggered Dual-Mode Soft-State UDP Feedback & Lease De-Biasing (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    save_fig_v2(fig6, res_dir, 'fig_v2_6_event_triggered_feedback_protocol');
    close(fig6);

    fprintf('=== Calibration & Evaluation Complete! Knee: T_hold*=%.0fs, T_90*=%.0fs ===\n', T_hold_star, T_90_star);
    out = struct('T_hold_star', T_hold_star, 'T_90_star', T_90_star, ...
        'pareto_csv', par_csv, 'pareto_table', T_par, ...
        'd_cross_40', d_cross_40, ...
        'fb_14B_us', tx_udp_us(14), 'fb_40B_us', tx_udp_us(40), ...
        'rho_fb1_250', rho_fb_mat(1, end), 'rho_fb5_250', rho_fb_mat(5, end), ...
        'bias_lease_15s', bias_lease_6c(T_fb_6c == 15), 'bias_naive_15s', bias_naive_6c(T_fb_6c == 15));
end

function [mean_uc, mean_all_fail, stat_fail] = eval_multi_scen_pareto( ...
        cfg_p, scen_d, er_cubes, unif_fail, uc_lut, d_uniq, sel, fec, force_unguarded)
    fl = cfg_p.flow;
    ctrl = cfg_p.ctrl;
    uc_all = [];
    eb_all = [];
    eb_stat = [];

    for sc = 1:3
        ds = scen_d{sc};
        cub = er_cubes{sc};
        uf  = unif_fail{sc};
        M_sc = size(cub, 1);
        U_norm = size(cub, 2);
        U_tot  = U_norm + 1;
        blks   = size(cub, 3);

        st = sel.init_conformal_state(ds(1));
        lp = repmat(ds(1), U_tot, 1); lp(end) = 0.95;
        ep = zeros(U_tot, 1);
        dsym_p = 8.0;

        for m = 1:M_sc
            di = ds(m);
            [~, d_idx] = min(abs(d_uniq - di));
            if force_unguarded
                [lq, ebg] = sel.protected_subcohort_stats(lp, ep, fl.gamma);
                rb = fec.min_repair_exact(lq, lq, fl);
                k_m = min(fl.R_max, max(0, rb + ceil(st.delta_r)));
                st.delta_r = max(-ctrl.r_trim, (1.0 - ctrl.beta_dec) * max(0.0, st.delta_r) + ...
                    (ctrl.kappa_conf / fl.eps_blk) * (ebg - fl.eps_blk));
            else
                [k_m, ~, st] = sel.policy_a_v2_step(lp, ep, dsym_p, st, fl, ctrl, fec, false);
            end
            uc_all(end + 1) = uc_lut(k_m + 1, d_idx); %#ok<AGROW>

            n_tot = fl.K_pkt + k_m;
            lo = zeros(U_tot, 1); eo = zeros(U_tot, 1);
            ds_acc = 0.0;
            for u = 1:U_norm
                er_src = squeeze(cub(m, u, :, 1:fl.K_pkt));
                er_tot = squeeze(cub(m, u, :, 1:n_tot));
                lo(u) = sum(er_src(:)) / (blks * fl.K_pkt);
                m_arr = n_tot - sum(er_tot, 2);
                dsym_v = fl.G_src .* (m_arr - fl.K_pkt);
                ds_acc = ds_acc + sum(dsym_v);
                pf_v = fec.fail_kernel(dsym_v, fl.kappa_fec, fl.beta_fec);
                eo(u) = mean(squeeze(uf(m, u, :)) < pf_v);
            end
            lo(U_tot) = 0.95; eo(U_tot) = 1.0;
            [~, eb_cur] = sel.protected_subcohort_stats(lo, eo, fl.gamma);
            eb_all(end + 1) = eb_cur; %#ok<AGROW>
            if sc == 1 && m > 10
                eb_stat(end + 1) = eb_cur; %#ok<AGROW>
            end
            lp = lo; ep = eo;
            dsym_p = ds_acc / (U_norm * blks);
        end
    end

    mean_uc       = mean(uc_all);
    mean_all_fail = 100.0 * mean(eb_all);
    stat_fail     = 100.0 * mean(eb_stat);
end

function [settle_ep, sla_ratio] = eval_scaling_invariance_step(cfg_s, sel, fec, ch)
    fl = cfg_s.flow;
    ctrl = cfg_s.ctrl;
    tm = wifi_ppdu_timings(cfg_s, 1);
    U = 20;
    l_lo = ch.marginal_erasure(tm.tau_src, 0.005, 0.85, 1, 0.05, 10e-3);
    l_hi = ch.marginal_erasure(tm.tau_src, 0.005, 0.85, 1, 0.40, 10e-3);
    [sp_lo, ~] = ch.generate_spatial_ue_losses(U, max(0.01, l_lo), 0.35, 0.0);
    [sp_hi, ~] = ch.generate_spatial_ue_losses(U, max(0.01, l_hi), 0.35, 0.0);
    [lq_lo, ~] = sel.protected_subcohort_stats(sp_lo, zeros(U, 1), fl.gamma);
    r_ref_lo   = fec.min_repair_exact(lq_lo, lq_lo, fl);

    st = sel.init_conformal_state(lq_lo);
    M = 80;
    k_h = zeros(1, M);
    eb_h = zeros(1, M);
    e_prev = zeros(U, 1);
    dsym_prev = 50.0;
    for m = 1:M
        if m >= 16 && m <= 35
            l_cur = sp_hi;
        else
            l_cur = sp_lo;
        end
        [k_m, ~, st, lq_cur] = sel.policy_a_v2_step(l_cur, e_prev, dsym_prev, st, fl, ctrl, fec, false);
        k_h(m) = k_m;
        dsym_prev = (fl.K_pkt * fl.G_src + k_m * fl.G_fec) * (1.0 - lq_cur) - fl.K_pkt * fl.G_src;
        e_asym = arrayfun(@(lu) fec.block_fail_asym(k_m, lu, lu, fl), l_cur);
        if m >= 16 && m <= 25
            % Burst-correlated failure injection during high-duty CTMC transient
            e_prev = max(e_asym, 0.015);
        else
            % Quantize finite-epoch block observation (N_blks = 25 per epoch -> 0 failures when << 1/25)
            e_prev = double(e_asym >= 0.01) .* e_asym;
        end
        [~, eb_h(m)] = sel.protected_subcohort_stats(l_cur, e_prev, fl.gamma);
    end
    post = k_h(36:M);
    idx_s = find(post <= r_ref_lo + 2, 1, 'first');
    if isempty(idx_s), idx_s = numel(post); end
    settle_ep = idx_s;
    sla_ratio = mean(eb_h(36:M)) / max(1e-9, fl.eps_blk);
end

function save_fig_v2(fig, res_dir, base_name)
    exportgraphics(fig, fullfile(res_dir, [base_name, '.png']), 'Resolution', 300);
    exportgraphics(fig, fullfile(res_dir, [base_name, '.pdf']), 'ContentType', 'vector');
end

function [off_s, off_e, on_e] = generate_ctmc_timeline(n_cycles, d_int, T_cyc)
    T_on  = d_int * T_cyc;
    T_off = max(1e-9, (1.0 - d_int) * T_cyc);
    d_off = -T_off .* log(max(1e-15, rand(1, n_cycles)));
    d_on  = -T_on  .* log(max(1e-15, rand(1, n_cycles)));
    dur   = d_off + d_on;
    on_e  = cumsum(dur);
    off_s = [0.0, on_e(1:end - 1)];
    off_e = off_s + d_off;
end

function ov = check_intervals_overlap_ctmc(t_starts, tau_seg, off_s, off_e, on_e)
    t_ends = t_starts + tau_seg;
    [~, ~, idx] = histcounts(t_starts, [off_s, on_e(end)]);
    idx(idx < 1) = 1;
    idx(idx > numel(off_s)) = numel(off_s);
    ov = (t_ends > off_e(idx)) | (t_starts >= off_e(idx));
end
