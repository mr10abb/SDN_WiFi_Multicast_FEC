function out = plot_task6_all_experiments()
%PLOT_TASK6_ALL_EXPERIMENTS Generate all 5 publication-grade Task 6 IEEE figures
%overlaying Task 3 MATLAB C_cal=0 analytical curves onto multi-seed NS-3 results (n=5, 95% CI).
%
%   Produces 300-DPI PNG and vector PDF in both:
%     - journal_1_writing/figures/
%     - matlab/results/

    this_dir = fileparts(mfilename('fullpath'));
    root_dir = fileparts(this_dir);
    addpath(this_dir);

    res_dir = fullfile(root_dir, 'ns-3', 'experiments', 'results');
    out_dirs = {
        fullfile(root_dir, 'journal_1_writing', 'figures');
        fullfile(root_dir, 'matlab', 'results')
    };
    for i = 1:numel(out_dirs)
        if ~exist(out_dirs{i}, 'dir')
            mkdir(out_dirs{i});
        end
    end

    ch  = interference_erasure_model();
    fec = raptorq_block_sizing();
    sel = sdn_fec_selectors();
    sdn = sdn_tree_and_tcam();
    uc  = unicast_renewal_goodput();

    saved = {};
    metrics = struct();

    % =========================================================================
    % FIGURE 1: Exp 1A (Prop. 5 Zero-Cal), Exp 1B (Policy A vs N1), Exp 1C (Beating)
    % =========================================================================
    T1a = readtable(fullfile(res_dir, 'exp1a_pure_unicast_vs_duty.csv'));
    T1b = readtable(fullfile(res_dir, 'exp1b_closedloop_vs_duty.csv'));
    T1c = readtable(fullfile(res_dir, 'exp1c_periodic_vs_ctmc.csv'));

    fig1 = figure('Name', 'Exp 1: Zero-Cal Markov Renewal-Reward & Beating', ...
        'Color', 'w', 'Position', [50, 60, 1540, 480], 'Visible', 'off');
    tl1 = tiledlayout(fig1, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel 1(a): Pure Unicast Renewal-Reward vs d_int (CCA=1 vs CCA=0) ---
    nexttile(tl1, 1);
    hold on; grid on; box on;
    d_grid = linspace(0.0, 0.62, 63);
    cfg1a = default_system_config('NumFlows', 0, 'NumUEsPerAP', 0, 'FeedbackSampleProb', 0.0);
    cfg1a.sim.N_cs_aps = 2; % AP1 + dedicated AP_uc beacons on Ch.56
    cfg1a.sim.N_mc_aps_cs = 0;

    bw1a_cca1 = zeros(size(d_grid));
    bw1a_cca0 = zeros(size(d_grid));
    for id = 1:numel(d_grid)
        cfg_t1 = cfg1a; cfg_t1.int.d_int = d_grid(id); cfg_t1.int.chi_CCA = 1;
        ev1 = uc.evaluate_reclamation(cfg_t1, [], [], 0, 0);
        bw1a_cca1(id) = ev1.BW_uc_sdn_bps / 1e6;

        cfg_t0 = cfg1a; cfg_t0.int.d_int = d_grid(id); cfg_t0.int.chi_CCA = 0;
        ev0 = uc.evaluate_reclamation(cfg_t0, [], [], 0, 0);
        bw1a_cca0(id) = ev0.BW_uc_sdn_bps / 1e6;
    end
    plot(d_grid, bw1a_cca1, '-', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 2.0, ...
        'DisplayName', 'MATLAB CCA=1 (C_{cal}=0)');
    plot(d_grid, bw1a_cca0, '--', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 2.0, ...
        'DisplayName', 'MATLAB CCA=0 (Hidden Node)');

    sub1 = T1a(T1a.cca_mode == 1, :); [~, o1] = sort(sub1.d_int); sub1 = sub1(o1, :);
    sub0 = T1a(T1a.cca_mode == 0, :); [~, o0] = sort(sub0.d_int); sub0 = sub0(o0, :);
    errorbar(sub1.d_int, sub1.unicastGoodputMbps_mean, sub1.unicastGoodputMbps_ci95, ...
        'LineStyle', 'none', 'Marker', 'o', 'MarkerSize', 6.5, 'MarkerFaceColor', [0.00, 0.45, 0.74], ...
        'MarkerEdgeColor', 'k', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 1.4, 'CapSize', 5, ...
        'DisplayName', 'NS-3 CCA=1 (n=5, 95% CI)');
    errorbar(sub0.d_int, sub0.unicastGoodputMbps_mean, sub0.unicastGoodputMbps_ci95, ...
        'LineStyle', 'none', 'Marker', 's', 'MarkerSize', 6.5, 'MarkerFaceColor', [0.85, 0.33, 0.10], ...
        'MarkerEdgeColor', 'k', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.4, 'CapSize', 5, ...
        'DisplayName', 'NS-3 CCA=0 (n=5, 95% CI)');

    % Compute exact zero-cal RMSE at NS-3 duty points
    pred_cca1 = interp1(d_grid, bw1a_cca1, sub1.d_int);
    pred_cca0 = interp1(d_grid, bw1a_cca0, sub0.d_int);
    rmse_1a = sqrt(mean([sub1.unicastGoodputMbps_mean - pred_cca1; sub0.unicastGoodputMbps_mean - pred_cca0].^2));
    mape_1a = 100.0 * mean(abs([sub1.unicastGoodputMbps_mean - pred_cca1; sub0.unicastGoodputMbps_mean - pred_cca0]) ./ ...
        [sub1.unicastGoodputMbps_mean; sub0.unicastGoodputMbps_mean]);
    metrics.exp1a_rmse_mbps = rmse_1a;
    metrics.exp1a_mape_pct  = mape_1a;

    text(0.03, 18.0, sprintf('Prop. 5 Zero-Cal:\nRMSE = %.2f Mbps\nMAPE = %.2f%%', rmse_1a, mape_1a), ...
        'FontSize', 8.5, 'FontWeight', 'bold', 'BackgroundColor', [0.97, 0.97, 0.99], 'EdgeColor', [0.7, 0.7, 0.8]);
    xlabel('Interference Duty Cycle d_{int}');
    ylabel('Pure Unicast Goodput (Mbps)');
    title('(a) Exp 1A: Pure Unicast Renewal-Reward (HtMcs6)');
    legend('Location', 'northeast', 'FontSize', 7.5);
    xlim([-0.02, 0.63]); ylim([10, 54]);

    % --- Panel 1(b): Closed-Loop Policy A vs Static N1 across d_int ---
    nexttile(tl1, 2);
    hold on; grid on; box on;
    cfg1b = default_system_config('ArchetypeIndex', 4, 'NumFlows', 2, 'NumUEsPerAP', 25, ...
        'FeedbackSchema', 'consolidated', 'FeedbackPeriod_s', 4.0);
    cfg1b.sim.N_cs_aps = 2; cfg1b.sim.N_mc_aps_cs = 1;
    cfg1b.flow.r_static = 24;
    tm1b = wifi_ppdu_timings(cfg1b, 2);

    bw1b_pa_cca1 = zeros(size(d_grid));
    bw1b_n1_cca1 = zeros(size(d_grid));
    bw1b_pa_cca0 = zeros(size(d_grid));
    for id = 1:numel(d_grid)
        di = d_grid(id);
        for cca_v = [1, 0]
            cfg_t = cfg1b; cfg_t.int.d_int = di; cfg_t.int.chi_CCA = cca_v;
            l_nom = ch.marginal_erasure(tm1b.tau_src, cfg_t.int.p_mc_clean, cfg_t.int.p_mc_int, cca_v, di, cfg_t.int.T_cyc);
            % Radial heterogeneity representative 95% protected quantile ~ 1.4x cell center at d=0
            [l_sp, ~] = ch.generate_spatial_ue_losses(25, max(0.008, l_nom), 0.35, 0.05);
            [l_q, ~]  = sel.protected_subcohort_stats(l_sp, zeros(size(l_sp)), cfg_t.flow.gamma);
            r_opt = fec.min_repair_exact(l_q, l_q, cfg_t.flow);
            ev = uc.evaluate_reclamation(cfg_t, [r_opt, r_opt], repmat(cfg_t.flow, 1, 2), 25, 2);
            if cca_v == 1
                bw1b_pa_cca1(id) = ev.BW_uc_sdn_bps / 1e6;
                bw1b_n1_cca1(id) = ev.BW_uc_base_bps / 1e6;
            else
                bw1b_pa_cca0(id) = ev.BW_uc_sdn_bps / 1e6;
            end
        end
    end
    plot(d_grid, bw1b_pa_cca1, '-', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 1.8, 'DisplayName', 'Policy A CCA=1 MATLAB');
    plot(d_grid, bw1b_n1_cca1, ':', 'Color', [0.35, 0.35, 0.35], 'LineWidth', 1.8, 'DisplayName', 'Static N1 CCA=1 MATLAB');
    plot(d_grid, bw1b_pa_cca0, '--', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.8, 'DisplayName', 'Policy A CCA=0 MATLAB');

    lbls1b = {'PolicyA_CCA1', 'NonSdnN1_CCA1', 'PolicyA_CCA0'};
    cols1b = {[0.00, 0.45, 0.74], [0.25, 0.25, 0.25], [0.85, 0.33, 0.10]};
    mk1b   = {'o', '^', 's'};
    dnm1b  = {'Policy A CCA=1 NS-3', 'Static N1 (r=24) NS-3', 'Policy A CCA=0 NS-3'};
    for k = 1:3
        sub = T1b(strcmp(string(T1b.config_label), lbls1b{k}), :);
        [~, ord] = sort(sub.d_int); sub = sub(ord, :);
        errorbar(sub.d_int, sub.unicastGoodputMbps_mean, sub.unicastGoodputMbps_ci95, ...
            'LineStyle', '-', 'Marker', mk1b{k}, 'MarkerSize', 6, ...
            'MarkerFaceColor', cols1b{k}, 'MarkerEdgeColor', 'k', 'Color', cols1b{k}, ...
            'LineWidth', 1.2, 'CapSize', 4, 'DisplayName', dnm1b{k});
    end
    sub_n1 = T1b(strcmp(string(T1b.config_label), 'NonSdnN1_CCA1'), :);
    [~, o_n1] = sort(sub_n1.d_int); sub_n1 = sub_n1(o_n1, :);
    if ~isempty(sub_n1)
        text(0.03, 3.2, sprintf('N1 @ d=0.60:\nfail = %.1f%%', 100*sub_n1.protectedCohortPostFecFail_mean(end)), ...
            'FontSize', 7.8, 'Color', [0.75, 0.10, 0.10], 'FontWeight', 'bold');
    end
    xlabel('Interference Duty Cycle d_{int}');
    ylabel('Residual Unicast Goodput (Mbps)');
    title('(b) Exp 1B: Policy A vs. Static Non-SDN N1 (2 Feeds)');
    legend('Location', 'northeast', 'FontSize', 6.8, 'NumColumns', 1);
    xlim([-0.02, 0.63]); ylim([0, 38]);

    % --- Panel 1(c): Periodic AWG Square-Wave Beating vs Memoryless CTMC ---
    nexttile(tl1, 3);
    hold on; grid on; box on;
    sub_awg  = T1c(strcmp(string(T1c.rf_schedule), 'periodic_awg'), :); [~, oa] = sort(sub_awg.d_int); sub_awg = sub_awg(oa, :);
    sub_ctmc = T1c(strcmp(string(T1c.rf_schedule), 'ctmc'), :); [~, oc] = sort(sub_ctmc.d_int); sub_ctmc = sub_ctmc(oc, :);

    yyaxis left
    errorbar(sub_ctmc.d_int, sub_ctmc.unicastGoodputMbps_mean, sub_ctmc.unicastGoodputMbps_ci95, ...
        '-o', 'Color', [0.00, 0.45, 0.74], 'MarkerFaceColor', [0.00, 0.45, 0.74], 'MarkerEdgeColor', 'k', ...
        'LineWidth', 1.6, 'CapSize', 4, 'DisplayName', 'CTMC Unicast (Mbps)');
    errorbar(sub_awg.d_int, sub_awg.unicastGoodputMbps_mean, sub_awg.unicastGoodputMbps_ci95, ...
        '--s', 'Color', [0.85, 0.33, 0.10], 'MarkerFaceColor', [0.85, 0.33, 0.10], 'MarkerEdgeColor', 'k', ...
        'LineWidth', 1.6, 'CapSize', 4, 'DisplayName', '10 ms Periodic AWG Unicast (Mbps)');
    ylabel('Unicast Goodput (Mbps)');
    ylim([8, 40]);

    yyaxis right
    plot(sub_ctmc.d_int, 100*sub_ctmc.protectedCohortPreFecLoss_mean, ':^', ...
        'Color', [0.00, 0.55, 0.25], 'LineWidth', 1.6, 'MarkerSize', 6, 'DisplayName', 'CTMC Pre-FEC Loss (%)');
    plot(sub_awg.d_int, 100*sub_awg.protectedCohortPreFecLoss_mean, '-.d', ...
        'Color', [0.55, 0.12, 0.58], 'LineWidth', 1.6, 'MarkerSize', 6, 'DisplayName', 'Periodic AWG Pre-FEC Loss (%)');
    ylabel('Pre-FEC Packet Loss (%)');
    ylim([0, 22]);

    xlabel('Interference Duty Cycle d_{int}');
    title('(c) Exp 1C: 10 ms Periodic Beating vs. Memoryless CTMC');
    legend('Location', 'southwest', 'FontSize', 7.3);
    xlim([0.08, 0.52]);

    title(tl1, 'Experiment 1: Zero-Cal Markov Renewal-Reward Validation, Closed-Loop Duty Sweep & Periodic Beating (n=5, 95% CI)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);

    saved = [saved, save_fig_both(fig1, out_dirs, 'fig_exp1_zerocal_duty_and_beating')];
    close(fig1);

    % =========================================================================
    % FIGURE 2: Exp 2A (4 Archetypes x 4 Sizing Laws) & Exp 2B (Mixed + Feedback)
    % =========================================================================
    T2a = readtable(fullfile(res_dir, 'exp2a_archetypes_sizing.csv'));
    T2b = readtable(fullfile(res_dir, 'exp2b_mixed_and_feedback_params.csv'));

    fig2 = figure('Name', 'Exp 2: Ubiquitous UDP Archetypes, Sizing & Feedback', ...
        'Color', 'w', 'Position', [50, 60, 1540, 490], 'Visible', 'off');
    tl2 = tiledlayout(fig2, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    sizing_order = {'LegacyMean', 'ExactBinomial', 'Chernoff', 'PolicyA_Conformal'};
    sizing_disp  = {'Legacy Mean', 'Exact Binomial', 'Chernoff UB', 'Policy A Conformal'};
    s_cols = [0.85, 0.33, 0.10; 0.00, 0.45, 0.74; 0.93, 0.69, 0.13; 0.10, 0.58, 0.28];

    % --- Panel 2(a): Post-FEC Block Failure Rate across Archetypes 1..4 ---
    nexttile(tl2, 1);
    hold on; grid on; box on;
    fail_mat = zeros(4, 4);
    fail_ci  = zeros(4, 4);
    k_mat    = zeros(4, 4);
    uc_mat   = zeros(4, 4);
    uc_ci    = zeros(4, 4);
    for a = 1:4
        for j = 1:4
            sub = T2a(T2a.archetype == a & strcmp(string(T2a.sizing_label), sizing_order{j}), :);
            fail_mat(a, j) = max(1e-4, sub.protectedCohortPostFecFail_mean(1));
            fail_ci(a, j)  = sub.protectedCohortPostFecFail_ci95(1);
            k_mat(a, j)    = sub.meanSelectedFecLayers_mean(1);
            uc_mat(a, j)   = sub.unicastGoodputMbps_mean(1);
            uc_ci(a, j)    = sub.unicastGoodputMbps_ci95(1);
        end
    end
    b2a = bar(1:4, fail_mat, 'grouped');
    for j = 1:4
        b2a(j).FaceColor = s_cols(j, :);
        b2a(j).DisplayName = sizing_disp{j};
    end
    x_offsets = [-0.27, -0.09, 0.09, 0.27];
    for j = 1:4
        err_lo = fail_mat(:, j) - max(7e-5, fail_mat(:, j) - fail_ci(:, j));
        errorbar((1:4) + x_offsets(j), fail_mat(:, j), err_lo, fail_ci(:, j), ...
            'k', 'LineStyle', 'none', 'LineWidth', 1.0, 'CapSize', 3, 'HandleVisibility', 'off');
    end
    set(gca, 'YScale', 'log');
    yline(1e-3, 'r--', 'LineWidth', 1.4, 'DisplayName', 'Media/Map SLA (10^{-3})');
    yline(1e-4, 'k:', 'LineWidth', 1.3, 'DisplayName', 'Digital-Twin/AI SLA (10^{-4})');
    xticks(1:4);
    xticklabels({'A1 Twin (50ms)', 'A2 EdgeAI (500ms)', 'A3 Map (100ms)', 'A4 Media (200ms)'});
    xtickangle(18);
    ylabel('Protected Post-FEC Block Fail (Floor 10^{-4})');
    title('(a) Exp 2A: SLA Reliability Across Finite-Block Laws');
    legend('Location', 'northeast', 'FontSize', 6.8, 'NumColumns', 2);
    ylim([7e-5, 0.25]);

    % --- Panel 2(b): Selected Layers k & Unicast Goodput across Archetypes ---
    nexttile(tl2, 2);
    hold on; grid on; box on;
    b2b = bar(1:4, uc_mat, 'grouped');
    for j = 1:4
        b2b(j).FaceColor = s_cols(j, :);
        b2b(j).DisplayName = sizing_disp{j};
    end
    uc_ana_2a = zeros(4, 4);
    for a = 1:4
        cfg_2a = default_system_config('ArchetypeIndex', a, 'NumFlows', 1, 'NumUEsPerAP', 25, ...
            'InterferenceDutyCycle', 0.20, 'CCAMode', 0, ...
            'FeedbackSchema', 'consolidated', 'FeedbackPeriod_s', 3.0);
        cfg_2a.sim.N_cs_aps = 2;
        cfg_2a.sim.N_mc_aps_cs = 1;
        for j = 1:4
            ev_2a = uc.evaluate_reclamation(cfg_2a, round(k_mat(a, j)), cfg_2a.flow, 25, 1);
            uc_ana_2a(a, j) = ev_2a.BW_uc_sdn_bps / 1e6;
        end
    end
    metrics.exp2a_uc_rmse_mbps = sqrt(mean((uc_mat(:) - uc_ana_2a(:)).^2));
    metrics.exp2a_uc_mape_pct  = 100.0 * mean(abs(uc_mat(:) - uc_ana_2a(:)) ./ max(1e-6, uc_mat(:)));
    % Overlay errorbars and MATLAB C_cal=0 analytical markers at grouped bar centers
    for j = 1:4
        errorbar((1:4) + x_offsets(j), uc_mat(:, j), uc_ci(:, j), 'k', 'LineStyle', 'none', 'LineWidth', 1.1, 'HandleVisibility', 'off');
        if j == 1
            plot((1:4) + x_offsets(j), uc_ana_2a(:, j), 'd', 'MarkerSize', 6.5, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', 'k', 'LineWidth', 1.2, ...
                'DisplayName', 'MATLAB C_{cal}=0 (Prop. 5)');
        else
            plot((1:4) + x_offsets(j), uc_ana_2a(:, j), 'd', 'MarkerSize', 6.5, ...
                'MarkerFaceColor', 'w', 'MarkerEdgeColor', 'k', 'LineWidth', 1.2, ...
                'HandleVisibility', 'off');
        end
    end
    xticks(1:4);
    xticklabels({'A1 Twin (50ms)', 'A2 EdgeAI (500ms)', 'A3 Map (100ms)', 'A4 Media (200ms)'});
    xtickangle(18);
    ylabel('Residual Unicast Goodput (Mbps)');
    title('(b) Exp 2A: Bandwidth Cost of Conservative Sizing');
    legend('Location', 'southwest', 'FontSize', 7.0);
    ylim([0, 36]);

    % --- Panel 2(c): Exp 2B Mixed 4-Archetype Contention & Feedback Parameterisation ---
    nexttile(tl2, 3);
    hold on; grid on; box on;
    v_order = {'PolicyA_Cons_5s_UDP', 'PolicyA_Cons_10s_UDP', 'PolicyA_Compact_1s_UDP', ...
               'PolicyB_MCKP_5s_UDP', 'NonSdn_N1_Static', 'PolicyA_Ext_1s_TCP'};
    v_short = {'PA Cons 5s', 'PA Cons 10s', 'PA Cmp 1s', 'PB MCKP', 'N1 Static', 'PA Ext TCP'};
    uc2b = zeros(1, numel(v_order)); ci2b = zeros(1, numel(v_order));
    k2b  = zeros(1, numel(v_order)); pf2b = zeros(1, numel(v_order));
    for iv = 1:numel(v_order)
        sub = T2b(strcmp(string(T2b.variant_label), v_order{iv}), :);
        uc2b(iv) = sub.unicastGoodputMbps_mean(1);
        ci2b(iv) = sub.unicastGoodputMbps_ci95(1);
        k2b(iv)  = sub.meanSelectedFecLayers_mean(1);
        pf2b(iv) = sub.protectedCohortPostFecFail_mean(1);
    end
    cols2b = [0.00, 0.45, 0.74; 0.15, 0.62, 0.85; 0.30, 0.75, 0.93; ...
              0.10, 0.58, 0.28; 0.45, 0.45, 0.45; 0.85, 0.33, 0.10];
    b2c = bar(1:numel(v_order), uc2b, 'FaceColor', 'flat');
    b2c.CData = cols2b;
    errorbar(1:numel(v_order), uc2b, ci2b, 'k', 'LineStyle', 'none', 'LineWidth', 1.3, 'CapSize', 5);
    for iv = 1:numel(v_order)
        text(iv, uc2b(iv) + ci2b(iv) + 0.6, sprintf('fail=%.2f%%', 100*pf2b(iv)), ...
            'HorizontalAlignment', 'center', 'FontSize', 7.2, 'FontWeight', 'bold');
    end
    xticks(1:numel(v_order));
    xticklabels(v_short);
    xtickangle(22);
    ylabel('Residual Unicast Goodput (Mbps)');
    title('(c) Exp 2B: Mixed 4-Flow Contention & Feedback Overhead');
    ylim([0, max(uc2b + ci2b) + 5]);

    title(tl2, 'Experiment 2: Ubiquitous UDP Archetypes, Finite-Block Sizing Laws & Telemetry Overhead Trade-Offs (n=5, 95% CI)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    saved = [saved, save_fig_both(fig2, out_dirs, 'fig_exp2_udp_archetypes_and_sizing')];
    close(fig2);

    % =========================================================================
    % FIGURE 3: Exp 3A (Spatial Outliers & Benchmarks) & Exp 3B (N_UE M2U Crossover)
    % =========================================================================
    T3a = readtable(fullfile(res_dir, 'exp3a_outlier_sweep.csv'));
    T3b = readtable(fullfile(res_dir, 'exp3b_nue_m2u_crossover.csv'));

    fig3 = figure('Name', 'Exp 3: Dead-Zone Outliers & Non-SDN Benchmarks (N1-N4)', ...
        'Color', 'w', 'Position', [50, 60, 1540, 490], 'Visible', 'off');
    tl3 = tiledlayout(fig3, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    p3_keys = {'policy_a', 'step_rule', 'ered', 'nonsdn_n1_static', 'nonsdn_n3_safec_igmp', 'nonsdn_n2_e2e_sender'};
    p3_lbls = {'Policy A (SDN Quantile-Conf.)', 'Step-Rule Ablation', 'ERED Queue Ablation', ...
               'Non-SDN N1 (Static L2)', 'Non-SDN N3 (SAFEC IGMP)', 'Non-SDN N2 (E2E Sender)'};
    p3_cols = {[0.00, 0.45, 0.74], [0.00, 0.65, 0.55], [0.55, 0.35, 0.75], ...
               [0.35, 0.35, 0.35], [0.85, 0.33, 0.10], [0.75, 0.12, 0.25]};
    p3_mks  = {'o', '^', 'd', 's', 'v', 'p'};

    % --- Panel 3(a): Exp 3A Unicast Goodput vs Outlier Fraction ---
    nexttile(tl3, 1);
    hold on; grid on; box on;
    for ip = 1:numel(p3_keys)
        sub = T3a(strcmp(string(T3a.policy), p3_keys{ip}), :);
        [~, ord] = sort(sub.outlier_frac); sub = sub(ord, :);
        errorbar(100*sub.outlier_frac, sub.unicastGoodputMbps_mean, sub.unicastGoodputMbps_ci95, ...
            'LineStyle', '-', 'Marker', p3_mks{ip}, 'MarkerSize', 6, ...
            'MarkerFaceColor', p3_cols{ip}, 'MarkerEdgeColor', 'k', ...
            'Color', p3_cols{ip}, 'LineWidth', 1.5, 'CapSize', 4, 'DisplayName', p3_lbls{ip});
    end
    xline(5.0, 'k--', 'LineWidth', 1.3, 'DisplayName', 'Protected Bound 1-\gamma = 5%');
    xlabel('Dead-Zone Outlier Fraction (%)');
    ylabel('Residual Unicast Goodput (Mbps)');
    title('(a) Exp 3A: Dead-Zone Immunity vs. N1/N2/N3 & Ablations');
    legend('Location', 'southwest', 'FontSize', 6.8);
    xlim([-1, 21]); ylim([8, 34]);

    % --- Panel 3(b): Exp 3A Post-FEC Failure & Selected Layers ---
    nexttile(tl3, 2);
    hold on; grid on; box on;
    for ip = 1:numel(p3_keys)
        sub = T3a(strcmp(string(T3a.policy), p3_keys{ip}), :);
        [~, ord] = sort(sub.outlier_frac); sub = sub(ord, :);
        plot(100*sub.outlier_frac, 100*sub.protectedCohortPostFecFail_mean, ...
            'LineStyle', '-', 'Marker', p3_mks{ip}, 'MarkerSize', 6, ...
            'MarkerFaceColor', p3_cols{ip}, 'MarkerEdgeColor', 'k', ...
            'Color', p3_cols{ip}, 'LineWidth', 1.5, 'DisplayName', p3_lbls{ip});
    end
    xline(5.0, 'k--', 'LineWidth', 1.3, 'HandleVisibility', 'off');
    yline(0.1, 'r:', 'LineWidth', 1.4, 'DisplayName', 'Target SLA \epsilon_{blk} = 0.1%');
    xlabel('Dead-Zone Outlier Fraction (%)');
    ylabel('Protected-Cohort Post-FEC Failure (%)');
    title('(b) Exp 3A: Protected SLA Within & Beyond 1-\gamma = 5%');
    legend('Location', 'northwest', 'FontSize', 7.0);
    xlim([-1, 21]); ylim([-0.5, 18]);

    % --- Panel 3(c): Exp 3B UE Population N_UE & Non-SDN N4 M2U Collapse ---
    nexttile(tl3, 3);
    hold on; grid on; box on;
    % MATLAB N4 M2U analytical bandwidth vs N_UE curve (unicast A-MPDU @ HT-MCS 6, C_cal=0)
    nue_grid = 2:2:50;
    cfg3b = default_system_config('ArchetypeIndex', 4, 'NumFlows', 2, 'InterferenceDutyCycle', 0.08, 'CCAMode', 1);
    cfg3b.sim.N_cs_aps = 2; cfg3b.sim.N_mc_aps_cs = 1;
    cfg3b_m2u = cfg3b;
    cfg3b_m2u.wifi.S_uc = cfg3b.flow.S_src;
    tm3b_m2u = wifi_ppdu_timings(cfg3b_m2u, 2);
    bgt3b_base = uc.airtime_budget(cfg3b, [], [], 0, 0);
    uc_rt3b = uc.markov_unicast_rate(cfg3b, 0.08, 1);
    tau_m2u_ampdu = ch.eff_idle_wait(cfg3b.wifi.tau_DIFS, 1, 0.08, cfg3b.int.T_cyc) ...
        + 0.5 * cfg3b.wifi.CW_min * cfg3b.wifi.sigma ...
        + ch.eff_deduction(tm3b_m2u.tau_succ, 1, 0.08, cfg3b.int.T_cyc);
    bw_m2u_ana = zeros(size(nue_grid));
    for iu = 1:numel(nue_grid)
        nu = nue_grid(iu);
        rho_m2u = nu * 2 * (cfg3b.flow.K_pkt / cfg3b.wifi.B_ampdu) * tau_m2u_ampdu / cfg3b.flow.T_w;
        rho_rem = max(0.0, 1.0 - bgt3b_base.rho_int - bgt3b_base.rho_admin - rho_m2u);
        bw_m2u_ana(iu) = rho_rem * uc_rt3b.R_eff_bps / 1e6;
    end
    plot(nue_grid, bw_m2u_ana, '--', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.8, ...
        'DisplayName', 'MATLAB N4 M2U Bound (C_{cal}=0)');

    c3b_lbls = {'PolicyA_Out5', 'NonSdnN1_Out5', 'NonSdnN4_M2U_Out5', 'NonSdnN4_M2U_Out0'};
    c3b_dnm  = {'Policy A (5% out) NS-3', 'Non-SDN N1 (5% out) NS-3', 'Non-SDN N4 M2U (5% out) NS-3', 'Non-SDN N4 M2U (0% out) NS-3'};
    c3b_cols = {[0.00, 0.45, 0.74], [0.35, 0.35, 0.35], [0.85, 0.33, 0.10], [0.93, 0.69, 0.13]};
    c3b_mks  = {'o', 's', '^', 'v'};
    for ic = 1:4
        sub = T3b(strcmp(string(T3b.config_label), c3b_lbls{ic}), :);
        [~, ord] = sort(sub.num_ues); sub = sub(ord, :);
        errorbar(sub.num_ues, sub.unicastGoodputMbps_mean, sub.unicastGoodputMbps_ci95, ...
            'LineStyle', '-', 'Marker', c3b_mks{ic}, 'MarkerSize', 6, ...
            'MarkerFaceColor', c3b_cols{ic}, 'MarkerEdgeColor', 'k', ...
            'Color', c3b_cols{ic}, 'LineWidth', 1.5, 'CapSize', 4, 'DisplayName', c3b_dnm{ic});
    end
    text(21, 5.5, {'N4 M2U Collapse:', '~0.1-0.2 Mbps', '(78-92% fail)'}, ...
        'FontSize', 7.8, 'FontWeight', 'bold', 'Color', [0.75, 0.15, 0.05]);
    xlabel('Co-Channel UE Population N_{UE}');
    ylabel('Residual Unicast Goodput (Mbps)');
    title('(c) Exp 3B: Multicast Scale vs. N4 In-AP M2U Crossover');
    legend('Location', 'northeast', 'FontSize', 6.8);
    xlim([0, 52]); ylim([-1, 40]);

    title(tl3, 'Experiment 3: Spatial Dead-Zone Immunity, True Non-SDN Benchmarks (N1-N4) & M2U Crossover (n=5, 95% CI)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    saved = [saved, save_fig_both(fig3, out_dirs, 'fig_exp3_spatial_outliers_and_nonsdn_benchmarks')];
    close(fig3);

    % =========================================================================
    % FIGURE 4: Exp 4A (T2 Wired Core Tree Pruning + Matrix) & Exp 4B (TCAM Prop 4)
    % =========================================================================
    T4a   = readtable(fullfile(res_dir, 'exp4a_multifeed_core_scaling.csv'));
    T4mat = readtable(fullfile(res_dir, 'exp4a_ap_flow_matrix_S4.csv'));
    T4b   = readtable(fullfile(res_dir, 'exp4b_tcam_compression.csv'));

    fig4 = figure('Name', 'Exp 4: 7-Switch Multi-AP Tree Pruning & Prop 4 TCAM Compression', ...
        'Color', 'w', 'Position', [50, 60, 1540, 490], 'Visible', 'off');
    tl4 = tiledlayout(fig4, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel 4(a): Wired Core Bandwidth Scaling S = 1..8 ---
    nexttile(tl4, 1);
    hold on; grid on; box on;
    S_vec_ana = [1, 2, 4, 6, 8];
    wired_ana_prune = zeros(size(S_vec_ana));
    wired_ana_edge  = zeros(size(S_vec_ana));
    wired_ana_flood = zeros(size(S_vec_ana));
    cfg4a = default_system_config('SourcePktsPerBlock', 18, 'OpenFlowMaskWidth', 32);
    cfg4a.flow.R_max = 28; cfg4a.flow.layer_sizes = ones(1, 28); cfg4a.flow.L_max = 28; cfg4a.flow.C_layers = 0:28;
    cfg4a.flow.r_static = 13;
    for is = 1:numel(S_vec_ana)
        S_c = S_vec_ana(is);
        trees_s = repmat(sdn.build_multicast_tree(cfg4a.topo, [], []), 1, S_c);
        flows_s = repmat(cfg4a.flow, 1, S_c);
        for fi = 1:S_c
            arch_fi = cfg4a.archetypes(mod(fi - 1, 4) + 1);
            fl_fi = cfg4a.flow;
            fl_fi.T_w = arch_fi.T_w; fl_fi.G_src = arch_fi.G_src; fl_fi.G_fec = arch_fi.G_fec;
            fl_fi.S_sym = arch_fi.S_sym;
            fl_fi.S_src = fl_fi.G_src * fl_fi.S_sym + fl_fi.S_hdr_src;
            fl_fi.S_fec = fl_fi.G_fec * fl_fi.S_sym + fl_fi.S_hdr_fec;
            flows_s(fi) = fl_fi;
            if mod(fi, 2) == 1
                trees_s(fi) = sdn.build_multicast_tree(cfg4a.topo, [1, 2, 3], [8, 4, 14, 0]);
            else
                trees_s(fi) = sdn.build_multicast_tree(cfg4a.topo, [1, 2, 4], [8, 4, 0, 4]);
            end
        end
        bwa = sdn.compute_wired_bandwidth(cfg4a.topo, trees_s, flows_s, cfg4a.sdn);
        wired_ana_prune(is) = bwa.total_prune_bps / 1e6;
        wired_ana_edge(is)  = bwa.total_edge_bps  / 1e6;
        wired_ana_flood(is) = bwa.total_flood_bps / 1e6;
    end
    plot(S_vec_ana, wired_ana_prune, '-', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 1.8, 'DisplayName', 'MATLAB Core Prune (Eq. 23)');
    plot(S_vec_ana, wired_ana_edge, '--', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.8, 'DisplayName', 'MATLAB Edge-Only (Eq. 24)');
    plot(S_vec_ana, wired_ana_flood, ':', 'Color', [0.35, 0.35, 0.35], 'LineWidth', 1.8, 'DisplayName', 'MATLAB STP Flood (Eq. 25)');

    p4_keys = {'policy_a', 'policy_b_mckp', 'sdn_edge_only', 'nonsdn_n1_static', 'nonsdn_n2_e2e_sender'};
    p4_lbls = {'Policy A (Core Prune) NS-3', 'Policy B (MCKP Prune) NS-3', 'SDN Edge-Only Drop NS-3', ...
               'Non-SDN N1 (L2 STP Flood) NS-3', 'Non-SDN N2 (E2E Sender) NS-3'};
    p4_cols = {[0.00, 0.45, 0.74], [0.10, 0.58, 0.28], [0.85, 0.33, 0.10], [0.35, 0.35, 0.35], [0.75, 0.12, 0.25]};
    p4_mks  = {'o', 'p', 's', '^', 'v'};
    for ip = 1:numel(p4_keys)
        sub = T4a(strcmp(string(T4a.policy), p4_keys{ip}), :);
        [~, ord] = sort(sub.num_flows); sub = sub(ord, :);
        errorbar(sub.num_flows, sub.totalWiredCoreMbps_mean, sub.totalWiredCoreMbps_ci95, ...
            'LineStyle', '-', 'Marker', p4_mks{ip}, 'MarkerSize', 6, ...
            'MarkerFaceColor', p4_cols{ip}, 'MarkerEdgeColor', 'k', ...
            'Color', p4_cols{ip}, 'LineWidth', 1.3, 'CapSize', 4, 'DisplayName', p4_lbls{ip});
    end
    xlabel('Number of Concurrent Multicast Feeds S');
    ylabel('Aggregate Switch-to-Switch Traffic (Mbps)');
    title('(a) Exp 4A: 7-Switch T2 Wired Core Bandwidth');
    legend('Location', 'northwest', 'FontSize', 6.5, 'NumColumns', 1);
    xlim([0.7, 8.3]);

    % --- Panel 4(b): Heterogeneous 4-AP x 4-Flow Selected Layer Matrix ---
    nexttile(tl4, 2);
    k_grid = zeros(4, 4);
    for idx = 1:height(T4mat)
        f_id = T4mat.flow_id(idx);
        a_id = T4mat.ap_id(idx);
        if f_id >= 1 && f_id <= 4 && a_id >= 1 && a_id <= 4
            k_grid(f_id, a_id) = T4mat.selected_k_mean(idx);
        end
    end
    imagesc(k_grid);
    colormap(gca, parula);
    cb = colorbar; cb.Label.String = 'Mean Selected Repair Layers k_{i,j}';
    for r = 1:4
        for c = 1:4
            val_txt = sprintf('%.1f', k_grid(r, c));
            if k_grid(r, c) < 0.05
                val_txt = '0 (Pruned)';
            end
            txt_col = 'k';
            if k_grid(r, c) < 0.45 * max(1, max(k_grid(:)))
                txt_col = 'w';
            end
            text(c, r, val_txt, 'HorizontalAlignment', 'center', 'FontWeight', 'bold', 'FontSize', 9, 'Color', txt_col);
        end
    end
    xticks(1:4);
    xticklabels({'AP 1 (Ch.56)', 'AP 2 (Ch.100)', 'AP 3 (Ch.36+RF)', 'AP 4 (Ch.149)'});
    xtickangle(15);
    yticks(1:4); yticklabels({'Flow 1 (Odd)', 'Flow 2 (Even)', 'Flow 3 (Odd)', 'Flow 4 (Even)'});
    title('(b) Exp 4A: Per-(Flow, AP) Subtree Adaptation (S=4)');

    % --- Panel 4(c): Prop 4 TCAM Rule Compression across L_max = 16..128 ---
    nexttile(tl4, 3);
    hold on; grid on; box on;
    Lm_grid = [16, 32, 64, 128];
    % MATLAB Proposition 4 analytical core switch multicast FEC rule counts (4 heterogeneous flows + guard)
    r4b_exact_ana   = zeros(size(Lm_grid));
    r4b_unalign_ana = zeros(size(Lm_grid));
    r4b_aligned_ana = zeros(size(Lm_grid));
    for il = 1:numel(Lm_grid)
        Lm = Lm_grid(il);
        re_acc = 1; ru_acc = 1; ra_acc = 1; % 1 switch-wide 224.0.0.0/4 -> DROP guard rule
        for fi = 1:4
            if mod(fi, 2) == 1
                k_aps = [8, 4, min(Lm, 14), 0];
                tr_fi = sdn.build_multicast_tree(cfg4a.topo, [1, 2, 3], k_aps);
            else
                k_aps = [8, 4, 0, 4];
                tr_fi = sdn.build_multicast_tree(cfg4a.topo, [1, 2, 4], k_aps);
            end
            sw_fi = sdn.compile_switch_flow_table(cfg4a.topo, tr_fi, k_aps, cfg4a.sdn.Lambda_base_32, Lm, 32);
            re_acc = re_acc + sw_fi(1).r_exact;
            ru_acc = ru_acc + sw_fi(1).r_unaligned;
            ra_acc = ra_acc + sw_fi(1).r_aligned;
        end
        r4b_exact_ana(il)   = re_acc;
        r4b_unalign_ana(il) = ru_acc;
        r4b_aligned_ana(il) = ra_acc;
    end
    plot(Lm_grid, r4b_exact_ana, '--', 'Color', [0.75, 0.12, 0.25], 'LineWidth', 1.5, ...
        'DisplayName', 'MATLAB Exact OF1.0 (Prop. 4)');
    plot(Lm_grid, r4b_unalign_ana, '--', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.5, ...
        'DisplayName', 'MATLAB Unaligned Dyadic (Prop. 4-1)');
    plot(Lm_grid, r4b_aligned_ana, '--', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 1.5, ...
        'DisplayName', 'MATLAB Aligned CIDR (Alg. 1)');

    c4_keys = {'exact_of10', 'unaligned_dyadic', 'aligned_cidr', 'aligned_cidr_vnf_rewr'};
    c4_lbls = {'Exact OF1.0 (1/layer) NS-3', 'Unaligned Dyadic (Prop. 4-1) NS-3', ...
               'Aligned W-bit CIDR (Alg. 1) NS-3', 'Aligned CIDR + VNF + Rewrite NS-3'};
    c4_cols = {[0.75, 0.12, 0.25], [0.85, 0.33, 0.10], [0.00, 0.45, 0.74], [0.10, 0.58, 0.28]};
    c4_mks  = {'s', 'd', 'o', 'p'};
    for ic = 1:numel(c4_keys)
        sub = T4b(strcmp(string(T4b.compression), c4_keys{ic}), :);
        [~, ord] = sort(sub.r_max); sub = sub(ord, :);
        errorbar(sub.r_max, sub.coreMulticastFecRules_mean, sub.coreMulticastFecRules_ci95, ...
            'LineStyle', '-', 'Marker', c4_mks{ic}, 'MarkerSize', 7, ...
            'MarkerFaceColor', c4_cols{ic}, 'MarkerEdgeColor', 'k', ...
            'Color', c4_cols{ic}, 'LineWidth', 1.6, 'CapSize', 5, 'DisplayName', c4_lbls{ic});
    end
    set(gca, 'XScale', 'log', 'YScale', 'log');
    xticks(Lm_grid); xticklabels({'16', '32', '64', '128'});
    xlabel('FEC Layer Granularity L_{max}');
    ylabel('Core Switch Multicast FEC TCAM Rules');
    title('(c) Exp 4B: Prop. 4 OpenFlow 1.3 TCAM Compression');
    legend('Location', 'northwest', 'FontSize', 6.4);
    xlim([13, 155]); ylim([13, 85]);

    title(tl4, 'Experiment 4: Multi-AP Wired Tree Pruning, Heterogeneous Flows & Prop. 4 TCAM Compression (n=5, 95% CI)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    saved = [saved, save_fig_both(fig4, out_dirs, 'fig_exp4_multiap_multifeed_core_and_tcam')];
    close(fig4);

    % =========================================================================
    % FIGURE 5: Exp 5A (75s Step Transient), Exp 5B-1 (M1..M4), Exp 5B-2 (Roaming)
    % =========================================================================
    T5ts   = readtable(fullfile(res_dir, 'exp5a_step_transient_timeseries.csv'));
    T5mob  = readtable(fullfile(res_dir, 'exp5b_mobility_profiles.csv'));
    T5roam = readtable(fullfile(res_dir, 'exp5b_roaming_handover_timeseries.csv'));

    fig5 = figure('Name', 'Exp 5: Non-Stationary Step Transients & UE Mobility/Roaming', ...
        'Color', 'w', 'Position', [50, 60, 1540, 490], 'Visible', 'off');
    tl5 = tiledlayout(fig5, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    % --- Panel 5(a): 75 s Step-Interference Transient ---
    nexttile(tl5, 1);
    hold on; grid on; box on;
    p5_keys = {'policy_a', 'open_loop', 'step_rule', 'ered', 'nonsdn_n1_static'};
    p5_lbls = {'Policy A (Closed-Loop)', 'Open-Loop ECDF', 'Step-Rule', 'ERED Queue', 'Static N1'};
    p5_cols = {[0.00, 0.45, 0.74], [0.10, 0.58, 0.28], [0.93, 0.69, 0.13], [0.55, 0.35, 0.75], [0.35, 0.35, 0.35]};
    p5_stys = {'-', '--', '-.', ':', '-'};
    for ip = 1:numel(p5_keys)
        sub = T5ts(strcmp(string(T5ts.policy), p5_keys{ip}), :);
        [~, ord] = sort(sub.epoch_sec); sub = sub(ord, :);
        t = sub.epoch_sec(:)';
        y = sub.unicast_mbps_mean(:)';
        ci = sub.unicast_mbps_ci95(:)';
        fill([t, fliplr(t)], [y - ci, fliplr(y + ci)], p5_cols{ip}, ...
            'FaceAlpha', 0.14, 'EdgeColor', 'none', 'HandleVisibility', 'off');
        plot(t, y, p5_stys{ip}, 'Color', p5_cols{ip}, 'LineWidth', 1.8, 'DisplayName', p5_lbls{ip});
    end
    xline(25, 'k--', 'LineWidth', 1.1, 'HandleVisibility', 'off');
    xline(50, 'k--', 'LineWidth', 1.1, 'HandleVisibility', 'off');
    text(12, 33.5, 'd=0.05', 'HorizontalAlignment', 'center', 'FontSize', 8.0, 'FontWeight', 'bold');
    text(37.5, 33.5, 'Step d=0.45', 'HorizontalAlignment', 'center', 'FontSize', 8.0, 'FontWeight', 'bold', 'Color', [0.75, 0.10, 0.10]);
    text(62.5, 33.5, 'd=0.05', 'HorizontalAlignment', 'center', 'FontSize', 8.0, 'FontWeight', 'bold');
    xlabel('Simulation Time (s)');
    ylabel('Unicast Goodput (Mbps, 95% CI Band)');
    title('(a) Exp 5A: 75 s Step-Interference Recovery (d: 0.05 -> 0.45 -> 0.05)');
    legend('Location', 'southwest', 'FontSize', 6.8, 'NumColumns', 2);
    xlim([4, 76]); ylim([0, 36]);

    % --- Panel 5(b): Mobility Profiles M1..M4 ---
    nexttile(tl5, 2);
    hold on; grid on; box on;
    m5_keys = {'M1_static', 'M2_walk', 'M3_roam', 'M4_mixed'};
    m5_lbls = {'M1 Static', 'M2 Walk', 'M3 Roam', 'M4 Mixed'};
    mp_keys = {'policy_a', 'open_loop', 'nonsdn_n4_ap_m2u'};
    mp_lbls = {'Policy A (Closed-Loop)', 'Open-Loop ECDF', 'Non-SDN N4 (M2U)'};
    mp_cols = [0.00, 0.45, 0.74; 0.10, 0.58, 0.28; 0.85, 0.33, 0.10];
    uc5m = zeros(4, 3); ci5m = zeros(4, 3); pf5m = zeros(4, 3);
    for im = 1:4
        for ip = 1:3
            sub = T5mob(strcmp(string(T5mob.mobility), m5_keys{im}) & strcmp(string(T5mob.policy), mp_keys{ip}), :);
            uc5m(im, ip) = sub.unicastGoodputMbps_mean(1);
            ci5m(im, ip) = sub.unicastGoodputMbps_ci95(1);
            pf5m(im, ip) = sub.protectedCohortPostFecFail_mean(1);
        end
    end
    b5b = bar(1:4, uc5m, 'grouped');
    for ip = 1:3
        b5b(ip).FaceColor = mp_cols(ip, :);
        b5b(ip).DisplayName = mp_lbls{ip};
    end
    xoff5 = [-0.22, 0.0, 0.22];
    for ip = 1:3
        errorbar((1:4) + xoff5(ip), uc5m(:, ip), ci5m(:, ip), 'k', 'LineStyle', 'none', 'LineWidth', 1.1, 'HandleVisibility', 'off');
        for im = 1:4
            text(im + xoff5(ip), uc5m(im, ip) + ci5m(im, ip) + 0.6, sprintf('%.1f%%', 100*pf5m(im, ip)), ...
                'HorizontalAlignment', 'center', 'FontSize', 6.8, 'FontWeight', 'bold');
        end
    end
    xticks(1:4); xticklabels(m5_lbls);
    ylabel('Residual Unicast Goodput (Mbps) [% = Post-FEC Fail]');
    title('(b) Exp 5B-1: Multi-AP Mobility Profiles (M1-M4)');
    legend('Location', 'northeast', 'FontSize', 7.2);
    ylim([0, max(uc5m(:) + ci5m(:)) + 5]);

    % --- Panel 5(c): Live AP1 -> AP2 Roaming Graft/Prune Trajectory ---
    nexttile(tl5, 3);
    hold on; grid on; box on;
    tr = T5roam.t_sec(:)';
    k1 = T5roam.k_ap1_mean(:)'; k1c = T5roam.k_ap1_ci95(:)';
    k2 = T5roam.k_ap2_mean(:)'; k2c = T5roam.k_ap2_ci95(:)';
    wb = T5roam.wired_mbps_mean(:)'; wbc = T5roam.wired_mbps_ci95(:)';

    yyaxis left
    fill([tr, fliplr(tr)], [k1 - k1c, fliplr(k1 + k1c)], [0.00, 0.45, 0.74], 'FaceAlpha', 0.16, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    fill([tr, fliplr(tr)], [k2 - k2c, fliplr(k2 + k2c)], [0.85, 0.33, 0.10], 'FaceAlpha', 0.16, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    plot(tr, k1, '-o', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 1.8, 'MarkerSize', 4.5, 'DisplayName', 'AP 1 Layers k_{1,1}(t)');
    plot(tr, k2, '-s', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.8, 'MarkerSize', 4.5, 'DisplayName', 'AP 2 Layers k_{1,2}(t)');
    ylabel('Selected AP FEC Layers k_{1,j}(t)');

    yyaxis right
    fill([tr, fliplr(tr)], [wb - wbc, fliplr(wb + wbc)], [0.10, 0.58, 0.28], 'FaceAlpha', 0.12, 'EdgeColor', 'none', 'HandleVisibility', 'off');
    plot(tr, wb, '--^', 'Color', [0.10, 0.58, 0.28], 'LineWidth', 1.6, 'MarkerSize', 4.5, 'DisplayName', 'Wired Core BW (Mbps)');
    ylabel('Wired Core Multicast BW (Mbps)');

    xline(11, 'k:', 'LineWidth', 1.2, 'Label', 'Roam Start', ...
        'LabelVerticalAlignment', 'top', 'FontSize', 7.2, 'HandleVisibility', 'off');
    xline(21, 'k:', 'LineWidth', 1.2, 'Label', 'Arrive AP 2', ...
        'LabelVerticalAlignment', 'top', 'FontSize', 7.2, 'HandleVisibility', 'off');
    xlabel('Simulation Time (s)');
    title('(c) Exp 5B-2: Live AP 1 \rightarrow AP 2 Roaming Graft & Prune');
    legend('Location', 'best', 'FontSize', 7.2);
    if numel(tr) > 1
        xlim([min(tr), max(tr)]);
    end

    title(tl5, 'Experiment 5: Step-Interference Recovery, Mobility Regimes (M1-M4) & Live Inter-AP Handover (n=5, 95% CI)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    saved = [saved, save_fig_both(fig5, out_dirs, 'fig_exp5_transients_and_mobility_roaming')];
    close(fig5);

    fprintf('\n=== Task 6 Figure Generation Complete (%d files) ===\n', numel(saved));
    out = struct('saved_files', {saved}, 'metrics', metrics);
end

function paths = save_fig_both(fig, out_dirs, base_name)
    paths = {};
    for d = 1:numel(out_dirs)
        png_p = fullfile(out_dirs{d}, [base_name, '.png']);
        pdf_p = fullfile(out_dirs{d}, [base_name, '.pdf']);
        exportgraphics(fig, png_p, 'Resolution', 300);
        exportgraphics(fig, pdf_p, 'ContentType', 'vector');
        paths{end + 1} = png_p; %#ok<AGROW>
        paths{end + 1} = pdf_p; %#ok<AGROW>
    end
end
