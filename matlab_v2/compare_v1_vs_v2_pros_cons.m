function summary = compare_v1_vs_v2_pros_cons()
%COMPARE_V1_VS_V2_PROS_CONS Run quantitative v1 vs v2 benchmarks (Pros & Cons)
%and generate 3 publication-grade IEEE figures + summary CSV in matlab_v2/results/.
%
%   Outputs in /home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v2/results/:
%     - v1_vs_v2_metrics.csv
%     - fig_v2_1_conformal_decay_pros_cons.{png,pdf}
%     - fig_v2_2_congestion_guarded_qc_pros_cons.{png,pdf}
%     - fig_v2_3_sender_modes_pros_cons.{png,pdf}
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
    sdn = sdn_tree_and_tcam_v2();
    uc  = unicast_renewal_goodput_v2();

    metrics_rows = {};

    % =========================================================================
    % EXPERIMENT 1: CONFORMAL DECAY PROS & CONS (Fig v2-1)
    % =========================================================================
    fprintf('[Exp 1/3] Running Conformal Decay Pros & Cons...\n');
    cfg1 = default_system_config_v2('ArchetypeIndex', 4, 'NumFlows', 2, 'NumUEsPerAP', 25, ...
        'FeedbackSchema', 'consolidated', 'FeedbackPeriod_s', 2.0, ...
        'beta_dec', 0.35, 'Delta_l_cp', 0.04, 'M_hold', 3, 'Delta_r_surp', 4.0);
    cfg1.sim.N_cs_aps = 2; cfg1.sim.N_mc_aps_cs = 1;
    cfg1.ctrl.kappa_conf = 0.6;
    fl1  = cfg1.flow;
    tm1  = wifi_ppdu_timings(cfg1, 2);

    % --- 1(a) PRO: Step-Interference Recovery (d: 0.05 -> 0.45 -> 0.05, 150 2s epochs) ---
    M1a = 150;
    d_prof_1a = [repmat(0.05, 1, 35), repmat(0.45, 1, 45), repmat(0.05, 1, 70)];
    T_cyc_1a = 20e-3;
    [os_lo, oe_lo, ne_lo] = generate_ctmc_timeline(30000, 0.05, T_cyc_1a);
    [os_hi, oe_hi, ne_hi] = generate_ctmc_timeline(30000, 0.45, T_cyc_1a);

    U1a = 25; U1a_norm = 24; blks_1a = 15; % 15 * 0.2s = 3s observation / epoch
    dr_v1_1a = 0.0; dr_ug_1a = 0.0;
    st_v2_1a = sel.init_conformal_state(0.05);
    l_init_1a = ch.marginal_erasure(tm1.tau_src, 0.005, 0.85, 1, 0.05, T_cyc_1a);
    l_prev_1a = [repmat(l_init_1a, U1a_norm, 1); 0.95];
    e_v1_p = zeros(U1a, 1); e_ug_p = zeros(U1a, 1); e_v2_p = zeros(U1a, 1);
    dsym_v2_p = 8.0;

    k_v1_1a = zeros(1, M1a); k_ug_1a = zeros(1, M1a); k_v2_1a = zeros(1, M1a);
    uc_v1_1a = zeros(1, M1a); uc_ug_1a = zeros(1, M1a); uc_v2_1a = zeros(1, M1a);

    for m = 1:M1a
        di = d_prof_1a(m);
        if di > 0.25
            os = os_hi; oe = oe_hi; ne = ne_hi;
        else
            os = os_lo; oe = oe_lo; ne = ne_lo;
        end

        [k1, ~, dr_v1_1a] = sel.policy_a_quantile_conformal(l_prev_1a, e_v1_p, dr_v1_1a, fl1, cfg1.ctrl, fec);

        % Unguarded exponential decay comparator (decays every epoch regardless of clean streak)
        [lq_ug, eb_ug] = sel.protected_subcohort_stats(l_prev_1a, e_ug_p, fl1.gamma);
        r_bug = fec.min_repair_exact(lq_ug, lq_ug, fl1);
        k_ug  = min(fl1.R_max, max(0, r_bug + ceil(dr_ug_1a)));
        dr_ug_1a = max(-cfg1.ctrl.r_trim, (1.0 - cfg1.ctrl.beta_dec) * max(0.0, dr_ug_1a) ...
            + (cfg1.ctrl.kappa_conf / fl1.eps_blk) * (eb_ug - fl1.eps_blk));

        [k2, ~, st_v2_1a] = sel.policy_a_v2_step(l_prev_1a, e_v2_p, dsym_v2_p, st_v2_1a, fl1, cfg1.ctrl, fec, false);

        k_v1_1a(m) = k1; k_ug_1a(m) = k_ug; k_v2_1a(m) = k2;

        cfg_e = cfg1; cfg_e.int.d_int = di; cfg_e.int.T_cyc = T_cyc_1a;
        ev1 = uc.evaluate_reclamation(cfg_e, [k1, k1], repmat(fl1, 1, 2), U1a, 2);
        evu = uc.evaluate_reclamation(cfg_e, [k_ug, k_ug], repmat(fl1, 1, 2), U1a, 2);
        ev2 = uc.evaluate_reclamation(cfg_e, [k2, k2], repmat(fl1, 1, 2), U1a, 2);
        uc_v1_1a(m) = ev1.BW_uc_sdn_bps / 1e6;
        uc_ug_1a(m) = evu.BW_uc_sdn_bps / 1e6;
        uc_v2_1a(m) = ev2.BW_uc_sdn_bps / 1e6;

        n_max = fl1.K_pkt + max([k1, k_ug, k2]);
        dt_p  = fl1.T_w / n_max;
        l_obs = zeros(U1a, 1);
        e1_o = zeros(U1a, 1); eu_o = zeros(U1a, 1); e2_o = zeros(U1a, 1);
        dsym_acc = 0.0;
        for u = 1:U1a_norm
            t0 = 0.3 + mod((m - 1) * U1a_norm + (u - 1), 700) * 0.25;
            rad_scale = 0.55 + 0.90 * ((u / U1a_norm) ^ 1.5);
            pl = 0; f1 = 0; fu = 0; f2 = 0;
            for b = 1:blks_1a
                tb  = t0 + (b - 1) * fl1.T_w;
                pts = tb + (0:(n_max - 1)) .* dt_p;
                ov  = check_intervals_overlap_ctmc(pts, tm1.tau_src, os, oe, ne);
                pr  = min(0.90, (0.005 * rad_scale) + 0.80 .* double(ov));
                er  = rand(1, n_max) < pr;
                pl  = pl + sum(er(1:fl1.K_pkt));
                m1 = (fl1.K_pkt + k1) - sum(er(1:(fl1.K_pkt + k1)));
                mu = (fl1.K_pkt + k_ug) - sum(er(1:(fl1.K_pkt + k_ug)));
                m2 = (fl1.K_pkt + k2) - sum(er(1:(fl1.K_pkt + k2)));
                dsym_acc = dsym_acc + fl1.G_src * (m2 - fl1.K_pkt);
                f1 = f1 + double(rand() < fec.fail_kernel(fl1.G_src * (m1 - fl1.K_pkt), 1.0, 2.0));
                fu = fu + double(rand() < fec.fail_kernel(fl1.G_src * (mu - fl1.K_pkt), 1.0, 2.0));
                f2 = f2 + double(rand() < fec.fail_kernel(fl1.G_src * (m2 - fl1.K_pkt), 1.0, 2.0));
            end
            l_obs(u) = pl / (blks_1a * fl1.K_pkt);
            e1_o(u) = f1 / blks_1a; eu_o(u) = fu / blks_1a; e2_o(u) = f2 / blks_1a;
        end
        l_obs(U1a) = 0.95; e1_o(U1a) = 1.0; eu_o(U1a) = 1.0; e2_o(U1a) = 1.0;
        l_prev_1a = l_obs; e_v1_p = e1_o; e_ug_p = eu_o; e_v2_p = e2_o;
        dsym_v2_p = dsym_acc / (U1a_norm * blks_1a);
    end
    post_idx = 81:M1a;
    settle_v1 = find(k_v1_1a(post_idx) <= k_v1_1a(30) + 2, 1, 'first');
    if isempty(settle_v1), settle_v1 = numel(post_idx); end
    settle_v2 = find(k_v2_1a(post_idx) <= k_v2_1a(30) + 2, 1, 'first');
    if isempty(settle_v2), settle_v2 = numel(post_idx); end
    metrics_rows(end + 1, :) = {'Exp1a_StepRecovery', 'v1_settle_epochs', settle_v1, 'epochs'};
    metrics_rows(end + 1, :) = {'Exp1a_StepRecovery', 'v2_settle_epochs', settle_v2, 'epochs'};
    metrics_rows(end + 1, :) = {'Exp1a_StepRecovery', 'v2_vs_v1_poststep_uc_gain_mbps', mean(uc_v2_1a(81:110) - uc_v1_1a(81:110)), 'Mbps'};

    % --- 1(b) PRO: Stationary Heavy-Burst CTMC (d_int = 0.25, T_cyc = 25 ms, 300 epochs) ---
    M1b = 300; T_cyc_1b = 25e-3; d_1b = 0.25; blks_1b = 50;
    [os_1b, oe_1b, ne_1b] = generate_ctmc_timeline(40000, d_1b, T_cyc_1b);
    dr_v1_1b = 0.0; dr_ug_1b = 0.0; st_v2_1b = sel.init_conformal_state(0.22);
    lp_1b = repmat(0.22, 20, 1);
    e1_1b_p = zeros(20, 1); eu_1b_p = zeros(20, 1); e2_1b_p = zeros(20, 1);
    dsym_1b = 8.0;
    hist_e1_1b = zeros(1, M1b); hist_eu_1b = zeros(1, M1b); hist_e2_1b = zeros(1, M1b);

    for m = 1:M1b
        [k1, ~, dr_v1_1b] = sel.policy_a_quantile_conformal(lp_1b, e1_1b_p, dr_v1_1b, fl1, cfg1.ctrl, fec);
        [lqu, ebu] = sel.protected_subcohort_stats(lp_1b, eu_1b_p, fl1.gamma);
        ku = min(fl1.R_max, max(0, fec.min_repair_exact(lqu, lqu, fl1) + ceil(dr_ug_1b)));
        dr_ug_1b = max(-cfg1.ctrl.r_trim, (1.0 - cfg1.ctrl.beta_dec) * max(0.0, dr_ug_1b) ...
            + (cfg1.ctrl.kappa_conf / fl1.eps_blk) * (ebu - fl1.eps_blk));
        [k2, ~, st_v2_1b] = sel.policy_a_v2_step(lp_1b, e2_1b_p, dsym_1b, st_v2_1b, fl1, cfg1.ctrl, fec, false);

        n_max = fl1.K_pkt + max([k1, ku, k2]); dt_p = fl1.T_w / n_max;
        lo = zeros(20, 1); e1o = zeros(20, 1); euo = zeros(20, 1); e2o = zeros(20, 1);
        ds_acc = 0.0;
        for u = 1:20
            t0 = 0.3 + mod((m - 1) * 20 + (u - 1), 700) * 0.35;
            pl = 0; f1 = 0; fu = 0; f2 = 0;
            for b = 1:blks_1b
                tb = t0 + (b - 1) * fl1.T_w;
                pts = tb + (0:(n_max - 1)) .* dt_p;
                ov  = check_intervals_overlap_ctmc(pts, tm1.tau_src, os_1b, oe_1b, ne_1b);
                er  = rand(1, n_max) < (0.005 + 0.845 .* double(ov));
                pl  = pl + sum(er(1:fl1.K_pkt));
                m1 = (fl1.K_pkt + k1) - sum(er(1:(fl1.K_pkt + k1)));
                mu = (fl1.K_pkt + ku) - sum(er(1:(fl1.K_pkt + ku)));
                m2 = (fl1.K_pkt + k2) - sum(er(1:(fl1.K_pkt + k2)));
                ds_acc = ds_acc + fl1.G_src * (m2 - fl1.K_pkt);
                f1 = f1 + double(rand() < fec.fail_kernel(fl1.G_src * (m1 - fl1.K_pkt), 1.0, 2.0));
                fu = fu + double(rand() < fec.fail_kernel(fl1.G_src * (mu - fl1.K_pkt), 1.0, 2.0));
                f2 = f2 + double(rand() < fec.fail_kernel(fl1.G_src * (m2 - fl1.K_pkt), 1.0, 2.0));
            end
            lo(u) = pl / (blks_1b * fl1.K_pkt);
            e1o(u) = f1 / blks_1b; euo(u) = fu / blks_1b; e2o(u) = f2 / blks_1b;
        end
        [~, hist_e1_1b(m)] = sel.protected_subcohort_stats(lo, e1o, fl1.gamma);
        [~, hist_eu_1b(m)] = sel.protected_subcohort_stats(lo, euo, fl1.gamma);
        [~, hist_e2_1b(m)] = sel.protected_subcohort_stats(lo, e2o, fl1.gamma);
        lp_1b = lo; e1_1b_p = e1o; eu_1b_p = euo; e2_1b_p = e2o;
        dsym_1b = ds_acc / (20 * blks_1b);
    end
    cum_e1_1b = cumsum(hist_e1_1b) ./ (1:M1b);
    cum_eu_1b = cumsum(hist_eu_1b) ./ (1:M1b);
    cum_e2_1b = cumsum(hist_e2_1b) ./ (1:M1b);
    metrics_rows(end + 1, :) = {'Exp1b_StationaryBias', 'v1_cum_fail', cum_e1_1b(end), 'prob'};
    metrics_rows(end + 1, :) = {'Exp1b_StationaryBias', 'unguarded_cum_fail', cum_eu_1b(end), 'prob'};
    metrics_rows(end + 1, :) = {'Exp1b_StationaryBias', 'v2_cum_fail', cum_e2_1b(end), 'prob'};

    % --- 1(c) CON / Trade-Off: Slow Periodic Pulsing (6s @ d=0.45 / 14s @ d=0.05) across M_hold ---
    M_hold_grid = [1, 3, 6, Inf];
    M1c = 120; % 12 cycles of (3 epochs high + 7 epochs low)
    uc_mean_1c   = zeros(size(M_hold_grid));
    onset_fail_1c = zeros(size(M_hold_grid));
    for ih = 1:numel(M_hold_grid)
        rng(cfg1.sim.rng_seed + 100, 'twister'); % Common random numbers across M_hold values
        mh = M_hold_grid(ih);
        ctrl_h = cfg1.ctrl;
        if isinf(mh)
            ctrl_h.beta_dec = 0.0; ctrl_h.Delta_l_cp = Inf; ctrl_h.M_hold = 1e6;
        else
            ctrl_h.M_hold = mh;
        end
        st_h = sel.init_conformal_state(0.05);
        lp_h = repmat(l_init_1a, U1a, 1); lp_h(end) = 0.95;
        ep_h = zeros(U1a, 1); dsym_h = 10.0;
        uc_vec_h = zeros(1, M1c);
        onset_vec = [];
        for m = 1:M1c
            pos_cyc = mod(m - 1, 10) + 1; % 1..3 high (6s), 4..10 low (14s)
            is_hi = (pos_cyc <= 3);
            di = 0.05 + 0.40 * double(is_hi);
            if is_hi, os = os_hi; oe = oe_hi; ne = ne_hi; else, os = os_lo; oe = oe_lo; ne = ne_lo; end
            [kh, ~, st_h] = sel.policy_a_v2_step(lp_h, ep_h, dsym_h, st_h, fl1, ctrl_h, fec, false);
            cfg_e = cfg1; cfg_e.int.d_int = di; cfg_e.int.T_cyc = T_cyc_1a;
            evh = uc.evaluate_reclamation(cfg_e, [kh, kh], repmat(fl1, 1, 2), U1a, 2);
            uc_vec_h(m) = evh.BW_uc_sdn_bps / 1e6;

            n_tot = fl1.K_pkt + kh; dt_p = fl1.T_w / n_tot;
            lo = zeros(U1a, 1); eo = zeros(U1a, 1); ds_acc = 0.0;
            for u = 1:U1a_norm
                t0 = 0.4 + mod((m - 1) * U1a_norm + (u - 1), 700) * 0.25;
                rad_scale = 0.55 + 0.90 * ((u / U1a_norm) ^ 1.5);
                pl = 0; fh = 0;
                for b = 1:blks_1a
                    tb = t0 + (b - 1) * fl1.T_w;
                    pts = tb + (0:(n_tot - 1)) .* dt_p;
                    ov  = check_intervals_overlap_ctmc(pts, tm1.tau_src, os, oe, ne);
                    er  = rand(1, n_tot) < min(0.90, 0.005 * rad_scale + 0.80 .* double(ov));
                    pl  = pl + sum(er(1:fl1.K_pkt));
                    mh_arr = n_tot - sum(er);
                    ds_acc = ds_acc + fl1.G_src * (mh_arr - fl1.K_pkt);
                    fh = fh + double(rand() < fec.fail_kernel(fl1.G_src * (mh_arr - fl1.K_pkt), 1.0, 2.0));
                end
                lo(u) = pl / (blks_1a * fl1.K_pkt);
                eo(u) = fh / blks_1a;
            end
            lo(U1a) = 0.95; eo(U1a) = 1.0;
            [~, eb_cur] = sel.protected_subcohort_stats(lo, eo, fl1.gamma);
            if pos_cyc == 1 && m > 10
                onset_vec(end + 1) = eb_cur; %#ok<AGROW>
            end
            lp_h = lo; ep_h = eo; dsym_h = ds_acc / (U1a_norm * blks_1a);
        end
        uc_mean_1c(ih)    = mean(uc_vec_h(11:end));
        onset_fail_1c(ih) = 100.0 * mean(onset_vec);
    end
    metrics_rows(end + 1, :) = {'Exp1c_SlowPulseTradeoff', 'Mhold1_uc_mbps', uc_mean_1c(1), 'Mbps'};
    metrics_rows(end + 1, :) = {'Exp1c_SlowPulseTradeoff', 'Mhold1_onset_fail_pct', onset_fail_1c(1), 'pct'};
    metrics_rows(end + 1, :) = {'Exp1c_SlowPulseTradeoff', 'v1_Inf_onset_fail_pct', onset_fail_1c(4), 'pct'};

    % Plot Figure v2-1
    fig1 = figure('Name', 'v2 Fig 1: Conformal Decay Pros & Cons', 'Color', 'w', ...
        'Position', [40, 60, 1560, 480], 'Visible', 'off');
    tl1 = tiledlayout(fig1, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    nexttile(tl1, 1); hold on; grid on; box on;
    t_ep = (1:M1a) * 2.0;
    patch([70, 160, 160, 70], [0, 0, 38, 38], [0.98, 0.90, 0.90], 'EdgeColor', 'none', 'HandleVisibility', 'off');
    yyaxis left
    plot(t_ep, uc_v1_1a, '-',  'Color', [0.35, 0.35, 0.35], 'LineWidth', 1.7, 'DisplayName', 'v1 Policy A (Mbps)');
    plot(t_ep, uc_ug_1a, '--', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.6, 'DisplayName', 'Unguarded Decay (Mbps)');
    plot(t_ep, uc_v2_1a, '-',  'Color', [0.00, 0.45, 0.74], 'LineWidth', 2.0, 'DisplayName', 'v2 Guarded Decay (Mbps)');
    ylabel('Residual Unicast Goodput (Mbps)');
    ylim([6, 37]);
    yyaxis right
    plot(t_ep, k_v1_1a, ':', 'Color', [0.35, 0.35, 0.35], 'LineWidth', 1.4, 'DisplayName', 'v1 Layers k(t)');
    plot(t_ep, k_v2_1a, '-.', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 1.5, 'DisplayName', 'v2 Layers k(t)');
    ylabel('Selected Repair Layers k(t)');
    ylim([0, 70]);
    text(115, 36, 'Step d_{int}=0.45', 'HorizontalAlignment', 'center', 'FontSize', 8, 'FontWeight', 'bold', 'Color', [0.7, 0.1, 0.1]);
    xlabel('Time (s) [2 s Epochs]');
    title('(a) PRO: Step-Down Recovery (d: 0.05 \rightarrow 0.45 \rightarrow 0.05)');
    legend('Location', 'southwest', 'FontSize', 6.8);
    xlim([0, 300]);

    nexttile(tl1, 2); hold on; grid on; box on;
    plot(1:M1b, 100 * cum_e1_1b, '-',  'Color', [0.35, 0.35, 0.35], 'LineWidth', 1.8, 'DisplayName', 'v1 Policy A');
    plot(1:M1b, 100 * cum_eu_1b, '--', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.8, 'DisplayName', 'Unguarded Decay (Violates SLA)');
    plot(1:M1b, 100 * cum_e2_1b, '-',  'Color', [0.00, 0.45, 0.74], 'LineWidth', 2.1, 'DisplayName', 'v2 Guarded Decay (Zero Bias)');
    yline(100 * fl1.eps_blk, 'r:', 'LineWidth', 1.5, 'DisplayName', 'Target SLA \epsilon_{blk} = 0.1%');
    xlabel('Stationary Epoch Index m (d_{int}=0.25, T_{cyc}=25 ms)');
    ylabel('Cumulative Protected Post-FEC Failure (%)');
    title('(b) PRO: Zero Stationary SLA Bias Under Heavy Bursts');
    legend('Location', 'northeast', 'FontSize', 7.2);
    ylim([0, max(0.35, 115 * max([cum_eu_1b(20:end), fl1.eps_blk]))]);

    nexttile(tl1, 3); hold on; grid on; box on;
    yyaxis left
    bar(1:4, uc_mean_1c, 0.48, 'FaceColor', [0.00, 0.45, 0.74], 'FaceAlpha', 0.80, 'DisplayName', 'Mean Unicast Goodput (Mbps)');
    ylabel('Mean Unicast Goodput (Mbps)');
    ylim([min(uc_mean_1c) - 3, max(uc_mean_1c) + 5]);
    yyaxis right
    plot(1:4, onset_fail_1c, '-s', 'Color', [0.85, 0.33, 0.10], 'MarkerFaceColor', [0.85, 0.33, 0.10], ...
        'MarkerEdgeColor', 'k', 'LineWidth', 2.0, 'MarkerSize', 7, 'DisplayName', 'Burst-Onset Block Fail (%)');
    ylabel('Burst-Onset Protected Block Fail (%)');
    ylim([0, max(onset_fail_1c) * 1.35 + 0.5]);
    xticks(1:4); xticklabels({'M_{hold}=1', 'M_{hold}=3 (v2)', 'M_{hold}=6', 'M_{hold}=\infty (v1)'});
    xlabel('Clean-Hold Hysteresis M_{hold}');
    title('(c) CON: Slow 6s/14s Pulse Re-Trigger Shock vs. M_{hold}');
    legend('Location', 'northeast', 'FontSize', 7.0);

    title(tl1, 'Version 2 Conformal Decay & Change-Point Contraction: Pros & Cons (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    save_v2_fig(fig1, res_dir, 'fig_v2_1_conformal_decay_pros_cons');
    close(fig1);

    % =========================================================================
    % EXPERIMENT 2: CONGESTION-GUARDED CG-QC PROS & CONS (Fig v2-2)
    % =========================================================================
    fprintf('[Exp 2/3] Running CG-QC Congestion-Guard Pros & Cons...\n');
    cfg2 = default_system_config_v2('ArchetypeIndex', 4, 'SourcePktsPerBlock', 20, ...
        'BlockWindow_s', 0.200, 'InterferenceDutyCycle', 0.18, 'CCAMode', 0, ...
        'rho_max_D', 0.62, 'mu_guard_D', 0.05, 'beta_dec', 0.35, 'Delta_l_cp', 0.04);
    cfg2.sim.N_cs_aps = 2; cfg2.sim.N_mc_aps_cs = 1;
    cfg2.flow.r_static = 14;
    cfg2.ctrl.kappa_conf = 0.5;
    cfg2.ctrl.lambda_air = 0.35; % v1 Policy B shadow price causing low-S under-protection gap
    rho_cap_ap = 0.82;
    tm2 = wifi_ppdu_timings(cfg2, 4);
    l_rf_base = ch.marginal_erasure(tm2.tau_src, 0.005, 0.85, 0, 0.18, 10e-3);
    U2 = 25;
    [l_sp2, ~] = ch.generate_spatial_ue_losses(U2, max(0.01, l_rf_base), 0.35, 0.04);
    [lq2, ~] = sel.protected_subcohort_stats(l_sp2, zeros(U2, 1), cfg2.flow.gamma);

    % --- 2(a) PRO: Multi-Flow Load S = 1..8 (v1 Policy A, v1 Policy B, N1, v2 CG-QC) ---
    S_vec = 1:8;
    uc_2a_pa = zeros(size(S_vec)); uc_2a_pb = zeros(size(S_vec));
    uc_2a_n1 = zeros(size(S_vec)); uc_2a_cg = zeros(size(S_vec));
    pf_2a_pa = zeros(size(S_vec)); pf_2a_pb = zeros(size(S_vec));
    pf_2a_n1 = zeros(size(S_vec)); pf_2a_cg = zeros(size(S_vec));

    M_s = 35;
    for is = 1:numel(S_vec)
        Sc = S_vec(is);
        flows_s = repmat(cfg2.flow, 1, Sc);

        % Simulate v1 Policy A (queue overflow windup at high S)
        dr_pa = zeros(1, Sc); l_pa = repmat({l_sp2}, 1, Sc); e_pa = repmat({zeros(U2, 1)}, 1, Sc);
        uc_ep_pa = zeros(1, M_s); pf_ep_pa = zeros(1, M_s);
        for m = 1:M_s
            k_vec = zeros(1, Sc);
            for p = 1:Sc
                [k_vec(p), ~, dr_pa(p)] = sel.policy_a_quantile_conformal(l_pa{p}, e_pa{p}, dr_pa(p), flows_s(p), cfg2.ctrl, fec);
            end
            bgt = uc.airtime_budget(cfg2, k_vec, flows_s, U2, Sc);
            [l_tot_v, ~] = uc.ap_queue_loss_factor(bgt.rho_mc_sdn, rho_cap_ap, l_sp2);
            rho_mc_air = min(bgt.rho_mc_sdn, rho_cap_ap);
            rho_uc_air = max(0.0, 1.0 - bgt.rho_int - bgt.rho_admin - bgt.rho_fb_sdn - rho_mc_air);
            rt = uc.markov_unicast_rate(cfg2);
            uc_ep_pa(m) = rho_uc_air * rt.R_eff_bps / 1e6;
            pf_sum = 0.0;
            for p = 1:Sc
                e_new = zeros(U2, 1);
                for u = 1:U2
                    e_new(u) = fec.block_fail_sym(k_vec(p), l_tot_v(u), flows_s(p).K_pkt, flows_s(p).G_src, 1.0, 2.0);
                end
                l_pa{p} = l_tot_v; e_pa{p} = e_new;
                [~, eb] = sel.protected_subcohort_stats(l_tot_v, e_new, flows_s(p).gamma);
                pf_sum = pf_sum + eb;
            end
            pf_ep_pa(m) = pf_sum / Sc;
        end
        uc_2a_pa(is) = mean(uc_ep_pa(20:end));
        pf_2a_pa(is) = 100.0 * mean(pf_ep_pa(20:end));

        % v1 Policy B (static MCKP DP with lambda_air shadow price & tight rho_max_domain=0.45)
        V_pb = cell(1, Sc); C_pb = cell(1, Sc);
        bgt0 = uc.airtime_budget(cfg2, zeros(1, Sc), flows_s, U2, Sc);
        A_pb = floor(min(0.45, 1.0 - bgt0.rho_int - bgt0.rho_admin - bgt0.rho_fb_sdn) / cfg2.ctrl.delta_rho);
        tau_s = ch.eff_deduction(tm2.tau_src + tm2.tau_mac_mc, cfg2.int.chi_CCA, cfg2.int.d_int, 10e-3);
        tau_f = ch.eff_deduction(tm2.tau_fec + tm2.tau_mac_mc, cfg2.int.chi_CCA, cfg2.int.d_int, 10e-3);
        for p = 1:Sc
            v_arr = zeros(1, cfg2.flow.L_max + 1);
            c_arr = zeros(1, cfg2.flow.L_max + 1);
            for k = 0:cfg2.flow.L_max
                rk = (cfg2.flow.K_pkt * tau_s + k * tau_f) / cfg2.flow.T_w;
                pf_k = fec.block_fail_sym(k, lq2, cfg2.flow.K_pkt, cfg2.flow.G_src, 1.0, 2.0);
                v_arr(k + 1) = (1.0 - pf_k) - cfg2.ctrl.lambda_air * (rk * 12.0);
                c_arr(k + 1) = ceil(rk / cfg2.ctrl.delta_rho);
            end
            V_pb{p} = v_arr; C_pb{p} = c_arr;
        end
        k_pb = sel.policy_b_mckp_dp(V_pb, C_pb, A_pb, zeros(1, Sc));
        bgt_pb = uc.airtime_budget(cfg2, k_pb, flows_s, U2, Sc);
        [l_tot_pb, ~] = uc.ap_queue_loss_factor(bgt_pb.rho_mc_sdn, rho_cap_ap, l_sp2);
        rt2 = uc.markov_unicast_rate(cfg2);
        uc_2a_pb(is) = max(0.0, 1.0 - bgt_pb.rho_int - bgt_pb.rho_admin - bgt_pb.rho_fb_sdn - min(bgt_pb.rho_mc_sdn, rho_cap_ap)) * rt2.R_eff_bps / 1e6;
        e_pb_u = arrayfun(@(lu) fec.block_fail_sym(k_pb(1), lu, cfg2.flow.K_pkt, cfg2.flow.G_src, 1.0, 2.0), l_tot_pb);
        [~, eb_pb] = sel.protected_subcohort_stats(l_tot_pb, e_pb_u, cfg2.flow.gamma);
        pf_2a_pb(is) = 100.0 * eb_pb;

        % Non-SDN N1 Static (r_static = 14)
        k_n1 = repmat(cfg2.flow.r_static, 1, Sc);
        bgt_n1 = uc.airtime_budget(cfg2, k_n1, flows_s, 0, Sc);
        [l_tot_n1, ~] = uc.ap_queue_loss_factor(bgt_n1.rho_mc_base, rho_cap_ap, l_sp2);
        uc_2a_n1(is) = max(0.0, 1.0 - bgt_n1.rho_int - bgt_n1.rho_admin - min(bgt_n1.rho_mc_base, rho_cap_ap)) * rt2.R_eff_bps / 1e6;
        e_n1_u = arrayfun(@(lu) fec.block_fail_sym(k_n1(1), lu, cfg2.flow.K_pkt, cfg2.flow.G_src, 1.0, 2.0), l_tot_n1);
        [~, eb_n1] = sel.protected_subcohort_stats(l_tot_n1, e_n1_u, cfg2.flow.gamma);
        pf_2a_n1(is) = 100.0 * eb_n1;

        % v2 CG-QC (safe airtime cap + anti-windup: select -> observe -> update)
        st_cg = arrayfun(@(~) sel.init_conformal_state(lq2), 1:Sc, 'UniformOutput', false);
        l_cg = repmat({l_sp2}, 1, Sc); e_cg = repmat({zeros(U2, 1)}, 1, Sc);
        uc_ep_cg = zeros(1, M_s); pf_ep_cg = zeros(1, M_s);
        for m = 1:M_s
            [k_cg, info_cg] = sel.policy_cg_qc_selector(l_cg, e_cg, repmat(6.0, 1, Sc), st_cg, flows_s, cfg2, fec, cfg2.ctrl);
            bgt_cg = uc.airtime_budget(cfg2, k_cg, flows_s, U2, Sc);
            [l_tot_cg, ~] = uc.ap_queue_loss_factor(bgt_cg.rho_mc_sdn, rho_cap_ap, l_sp2);
            rho_uc_cg = max(0.0, 1.0 - bgt_cg.rho_int - bgt_cg.rho_admin - bgt_cg.rho_fb_sdn - min(bgt_cg.rho_mc_sdn, rho_cap_ap));
            uc_ep_cg(m) = rho_uc_cg * rt2.R_eff_bps / 1e6;
            pf_sum = 0.0;
            for p = 1:Sc
                e_new = arrayfun(@(lu) fec.block_fail_sym(k_cg(p), lu, flows_s(p).K_pkt, flows_s(p).G_src, 1.0, 2.0), l_tot_cg);
                l_cg{p} = l_tot_cg; e_cg{p} = e_new;
                [~, eb] = sel.protected_subcohort_stats(l_tot_cg, e_new, flows_s(p).gamma);
                pf_sum = pf_sum + eb;
            end
            st_cg = sel.cg_qc_update_states(l_cg, e_cg, repmat(6.0, 1, Sc), st_cg, k_cg, info_cg.k_qc, flows_s, cfg2.ctrl, fec);
            pf_ep_cg(m) = pf_sum / Sc;
        end
        uc_2a_cg(is) = mean(uc_ep_cg(20:end));
        pf_2a_cg(is) = 100.0 * mean(pf_ep_cg(20:end));
    end
    metrics_rows(end + 1, :) = {'Exp2a_LoadSweep', 'S8_v1_PA_uc_mbps', uc_2a_pa(end), 'Mbps'};
    metrics_rows(end + 1, :) = {'Exp2a_LoadSweep', 'S8_v2_CGQC_uc_mbps', uc_2a_cg(end), 'Mbps'};
    metrics_rows(end + 1, :) = {'Exp2a_LoadSweep', 'S2_v1_PB_fail_pct', pf_2a_pb(2), 'pct'};
    metrics_rows(end + 1, :) = {'Exp2a_LoadSweep', 'S2_v2_CGQC_fail_pct', pf_2a_cg(2), 'pct'};

    % --- 2(b) PRO: Congestion Transient (S: 2 -> 7 -> 2) With vs Without Anti-Windup ---
    M2b = 60;
    S_prof_2b = [repmat(2, 1, 15), repmat(7, 1, 25), repmat(2, 1, 20)];
    st_aw = arrayfun(@(~) sel.init_conformal_state(lq2), 1:7, 'UniformOutput', false);
    st_noaw = st_aw;
    l_aw = repmat({l_sp2}, 1, 7); e_aw = repmat({zeros(U2, 1)}, 1, 7);
    l_no = l_aw; e_no = e_aw;
    dr_aw_tr = zeros(1, M2b); dr_no_tr = zeros(1, M2b);
    k_aw_tr  = zeros(1, M2b); k_no_tr  = zeros(1, M2b);
    for m = 1:M2b
        Sc = S_prof_2b(m);
        fl_m = repmat(cfg2.flow, 1, Sc);
        [k_aw, info_aw] = sel.policy_cg_qc_selector(l_aw(1:Sc), e_aw(1:Sc), repmat(6.0, 1, Sc), st_aw(1:Sc), fl_m, cfg2, fec, cfg2.ctrl);
        for p = 1:Sc
            e_aw{p} = arrayfun(@(lu) fec.block_fail_sym(k_aw(p), lu, fl_m(p).K_pkt, fl_m(p).G_src, 1.0, 2.0), l_sp2);
        end
        st_aw(1:Sc) = sel.cg_qc_update_states(l_aw(1:Sc), e_aw(1:Sc), repmat(6.0, 1, Sc), st_aw(1:Sc), k_aw, info_aw.k_qc, fl_m, cfg2.ctrl, fec);
        dr_aw_tr(m) = mean(cellfun(@(s) s.delta_r, st_aw(1:2)));
        k_aw_tr(m)  = mean(k_aw(1:2));

        % Without anti-windup (force aw_freeze = false even when k_cg < k_qc)
        [k_no, ~] = sel.policy_cg_qc_selector(l_no(1:Sc), e_no(1:Sc), repmat(6.0, 1, Sc), st_noaw(1:Sc), fl_m, cfg2, fec, cfg2.ctrl);
        for p = 1:Sc
            e_no{p} = arrayfun(@(lu) fec.block_fail_sym(k_no(p), lu, fl_m(p).K_pkt, fl_m(p).G_src, 1.0, 2.0), l_sp2);
            [~, ~, st_noaw{p}] = sel.policy_a_v2_step(l_no{p}, e_no{p}, 6.0, st_noaw{p}, fl_m(p), cfg2.ctrl, fec, false);
        end
        dr_no_tr(m) = mean(cellfun(@(s) s.delta_r, st_noaw(1:2)));
        k_no_tr(m)  = mean(k_no(1:2));
    end
    metrics_rows(end + 1, :) = {'Exp2b_CongestionAW', 'peak_delta_r_noAW', max(dr_no_tr), 'pkts'};
    metrics_rows(end + 1, :) = {'Exp2b_CongestionAW', 'peak_delta_r_withAW', max(dr_aw_tr), 'pkts'};

    % --- 2(c) CON / Trade-Off: Sensitivity to Tight Cap rho_max_D in [0.25, 0.90] at S = 4 ---
    rho_cap_grid = [0.25, 0.35, 0.45, 0.55, 0.65, 0.75, 0.85, 0.90];
    uc_2c = zeros(size(rho_cap_grid));
    deliv_2c = zeros(size(rho_cap_grid));
    flows_4 = repmat(cfg2.flow, 1, 4);
    r_qc4_ref = fec.min_repair_exact(lq2, lq2, cfg2.flow);
    bgt_qc4 = uc.airtime_budget(cfg2, repmat(r_qc4_ref, 1, 4), flows_4, U2, 4);
    rho_qc4_target = bgt_qc4.rho_mc_sdn;
    for ir = 1:numel(rho_cap_grid)
        cfg_r = cfg2; cfg_r.ctrl.rho_max_D = rho_cap_grid(ir);
        st_r = arrayfun(@(~) sel.init_conformal_state(lq2), 1:4, 'UniformOutput', false);
        l_r = repmat({l_sp2}, 1, 4); e_r = repmat({zeros(U2, 1)}, 1, 4);
        for m = 1:25
            [k_r, info_r] = sel.policy_cg_qc_selector(l_r, e_r, repmat(6.0, 1, 4), st_r, flows_4, cfg_r, fec, cfg_r.ctrl);
            for p = 1:4
                e_r{p} = arrayfun(@(lu) fec.block_fail_sym(k_r(p), lu, cfg_r.flow.K_pkt, cfg_r.flow.G_src, 1.0, 2.0), l_sp2);
            end
            st_r = sel.cg_qc_update_states(l_r, e_r, repmat(6.0, 1, 4), st_r, k_r, info_r.k_qc, flows_4, cfg_r.ctrl, fec);
        end
        ev_r = uc.evaluate_reclamation(cfg_r, k_r, flows_4, U2, 4);
        uc_2c(ir) = ev_r.BW_uc_sdn_bps / 1e6;
        eb_sum = 0.0;
        for p = 1:4
            [~, eb_p] = sel.protected_subcohort_stats(l_sp2, e_r{p}, cfg_r.flow.gamma);
            eb_sum = eb_sum + eb_p;
        end
        deliv_2c(ir) = 100.0 * (1.0 - eb_sum / 4.0);
    end
    metrics_rows(end + 1, :) = {'Exp2c_RhoMaxTradeoff', 'rho045_deliv_pct', deliv_2c(3), 'pct'};
    metrics_rows(end + 1, :) = {'Exp2c_RhoMaxTradeoff', 'rho075_deliv_pct', deliv_2c(6), 'pct'};

    % Plot Figure v2-2
    fig2 = figure('Name', 'v2 Fig 2: Congestion-Guarded CG-QC Pros & Cons', 'Color', 'w', ...
        'Position', [40, 60, 1560, 480], 'Visible', 'off');
    tl2 = tiledlayout(fig2, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    nexttile(tl2, 1); hold on; grid on; box on;
    yyaxis left
    plot(S_vec, uc_2a_cg, '-o', 'Color', [0.00, 0.45, 0.74], 'MarkerFaceColor', [0.00, 0.45, 0.74], 'LineWidth', 2.0, 'DisplayName', 'v2 CG-QC (Unicast)');
    plot(S_vec, uc_2a_pa, '-s', 'Color', [0.85, 0.33, 0.10], 'MarkerFaceColor', [0.85, 0.33, 0.10], 'LineWidth', 1.8, 'DisplayName', 'v1 Policy A (Queue Collapse)');
    plot(S_vec, uc_2a_pb, '--^', 'Color', [0.10, 0.58, 0.28], 'LineWidth', 1.7, 'DisplayName', 'v1 Policy B (Tight Cap)');
    plot(S_vec, uc_2a_n1, ':d', 'Color', [0.35, 0.35, 0.35], 'LineWidth', 1.7, 'DisplayName', 'Non-SDN N1 (Static)');
    ylabel('Residual Unicast Goodput (Mbps)');
    ylim([-1, 44]);
    yyaxis right
    plot(S_vec, pf_2a_cg, '-.o', 'Color', [0.00, 0.45, 0.74], 'LineWidth', 1.4, 'DisplayName', 'v2 CG-QC Fail (%)');
    plot(S_vec, pf_2a_pa, '-.s', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.4, 'DisplayName', 'v1 Policy A Fail (%)');
    plot(S_vec, pf_2a_pb, '-.^', 'Color', [0.10, 0.58, 0.28], 'LineWidth', 1.4, 'DisplayName', 'v1 Policy B Fail (%)');
    ylabel('Protected Post-FEC Failure (%)');
    ylim([-2, 95]);
    xlabel('Number of Concurrent Multicast Feeds S');
    title('(a) PRO: High-Load Stability & Low-S SLA Exactness');
    legend('Location', 'northeast', 'FontSize', 6.3, 'NumColumns', 2);

    nexttile(tl2, 2); hold on; grid on; box on;
    y_top2b = max([dr_no_tr, k_no_tr, dr_aw_tr, k_aw_tr, 60]) + 10;
    patch([15.5, 40.5, 40.5, 15.5], [-2, -2, y_top2b, y_top2b], [0.95, 0.93, 0.98], 'EdgeColor', 'none', 'HandleVisibility', 'off');
    plot(1:M2b, dr_no_tr, '--', 'Color', [0.85, 0.33, 0.10], 'LineWidth', 2.0, 'DisplayName', 'CG-QC w/o Anti-Windup (\Delta r)');
    plot(1:M2b, dr_aw_tr, '-',  'Color', [0.00, 0.45, 0.74], 'LineWidth', 2.2, 'DisplayName', 'CG-QC w/ Anti-Windup (\Delta r)');
    plot(1:M2b, k_no_tr,  ':',  'Color', [0.85, 0.33, 0.10], 'LineWidth', 1.6, 'DisplayName', 'Layers k(t) w/o AW');
    plot(1:M2b, k_aw_tr,  '-.', 'Color', [0.10, 0.58, 0.28], 'LineWidth', 1.7, 'DisplayName', 'Layers k(t) w/ AW');
    text(28, y_top2b * 0.56, 'Congestion S=7', 'HorizontalAlignment', 'center', 'FontSize', 8.5, 'FontWeight', 'bold', 'Color', [0.4, 0.1, 0.6]);
    xlabel('Control Epoch m (S: 2 \rightarrow 7 \rightarrow 2)');
    ylabel('Conformal Offset \Delta r / Layers k');
    title('(b) PRO: Anti-Windup Prevents Post-Congestion Over-FEC');
    legend('Location', 'northeast', 'FontSize', 6.7);
    ylim([-1, y_top2b]); xlim([1, M2b]);

    nexttile(tl2, 3); hold on; grid on; box on;
    yyaxis left
    plot(rho_cap_grid, uc_2c, '-o', 'Color', [0.00, 0.45, 0.74], 'MarkerFaceColor', [0.00, 0.45, 0.74], 'LineWidth', 2.0, 'DisplayName', 'Unicast Goodput (Mbps)');
    ylabel('Residual Unicast Goodput (Mbps)');
    ylim([min(uc_2c) - 4, max(uc_2c) + 4]);
    yyaxis right
    plot(rho_cap_grid, deliv_2c, '-s', 'Color', [0.10, 0.58, 0.28], 'MarkerFaceColor', [0.10, 0.58, 0.28], 'LineWidth', 2.0, 'DisplayName', 'Protected Block Delivery (%)');
    ylabel('Protected Block Delivery (%)');
    ylim([0, 108]);
    xline(rho_qc4_target, 'k--', 'LineWidth', 1.2, 'DisplayName', sprintf('\\Sigma \\rho(k^{QC}) \\approx %.2f', rho_qc4_target));
    xlabel('Contention-Domain Airtime Cap \rho_{max,D}');
    title('(c) CON: Overly Tight \rho_{max,D} Starves Multicast (S=4)');
    legend('Location', 'southeast', 'FontSize', 7.0);

    title(tl2, 'Version 2 Unified Congestion-Guarded Selector (CG-QC): Pros & Cons (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    save_v2_fig(fig2, res_dir, 'fig_v2_2_congestion_guarded_qc_pros_cons');
    close(fig2);

    % =========================================================================
    % EXPERIMENT 3: SENDER MODES 0 vs 1 & NORTHBOUND LATENCY (Fig v2-3)
    % =========================================================================
    fprintf('[Exp 3/3] Running Sender Modes 0 vs 1 Pros & Cons...\n');
    cfg3 = default_system_config_v2('SourcePktsPerBlock', 18, 'chi_tx_cap', 1, 'k_head', 0);
    cfg3.flow.R_max = 28; cfg3.flow.layer_sizes = ones(1, 28);
    cfg3.flow.L_max = 28; cfg3.flow.C_layers = 0:28;
    cfg3.flow.r_static = 13;

    S_3 = 1:8;
    net_n1_mbps = zeros(size(S_3)); net_n2_mbps = zeros(size(S_3));
    net_m0_mbps = zeros(size(S_3)); net_m1_mbps = zeros(size(S_3));
    sym_m0_ksps = zeros(size(S_3)); sym_m1_k0_ksps = zeros(size(S_3)); sym_m1_k4_ksps = zeros(size(S_3));

    for is = 1:numel(S_3)
        Sc = S_3(is);
        trees_s = repmat(sdn.build_multicast_tree(cfg3.topo, [], []), 1, Sc);
        flows_s = repmat(cfg3.flow, 1, Sc);
        r_n2_v  = zeros(1, Sc);
        for fi = 1:Sc
            arch_fi = cfg3.archetypes(mod(fi - 1, 4) + 1);
            fl_fi = cfg3.flow;
            fl_fi.T_w = arch_fi.T_w; fl_fi.G_src = arch_fi.G_src; fl_fi.G_fec = arch_fi.G_fec;
            fl_fi.S_sym = arch_fi.S_sym;
            fl_fi.S_src = fl_fi.G_src * fl_fi.S_sym + fl_fi.S_hdr_src;
            fl_fi.S_fec = fl_fi.G_fec * fl_fi.S_sym + fl_fi.S_hdr_fec;
            flows_s(fi) = fl_fi;
            if mod(fi, 2) == 1
                trees_s(fi) = sdn.build_multicast_tree(cfg3.topo, [1, 2, 3], [8, 4, 14, 0]);
                r_n2_v(fi)  = 24;
            else
                trees_s(fi) = sdn.build_multicast_tree(cfg3.topo, [1, 2, 4], [8, 4, 0, 4]);
                r_n2_v(fi)  = 22;
            end
        end
        bw_k0 = sdn.compute_wired_and_ingress_bw(cfg3.topo, trees_s, flows_s, cfg3.sdn, 1, 0, 1e9, r_n2_v);
        bw_k4 = sdn.compute_wired_and_ingress_bw(cfg3.topo, trees_s, flows_s, cfg3.sdn, 1, 4, 1e9, r_n2_v);

        net_n1_mbps(is) = bw_k0.total_net_n1_bps    / 1e6;
        net_n2_mbps(is) = bw_k0.total_net_n2_bps    / 1e6;
        net_m0_mbps(is) = bw_k0.total_net_mode0_bps / 1e6;
        net_m1_mbps(is) = bw_k0.total_net_mode1_bps / 1e6;

        sym_m0_ksps(is)    = bw_k0.sym_per_sec_mode0 / 1e3;
        sym_m1_k0_ksps(is) = bw_k0.sym_per_sec_mode1 / 1e3;
        sym_m1_k4_ksps(is) = bw_k4.sym_per_sec_mode1 / 1e3;
    end
    metrics_rows(end + 1, :) = {'Exp3a_WiredTotal', 'S8_Mode0_mbps', net_m0_mbps(end), 'Mbps'};
    metrics_rows(end + 1, :) = {'Exp3a_WiredTotal', 'S8_Mode1_mbps', net_m1_mbps(end), 'Mbps'};
    metrics_rows(end + 1, :) = {'Exp3a_WiredTotal', 'S8_N2_mbps', net_n2_mbps(end), 'Mbps'};
    metrics_rows(end + 1, :) = {'Exp3b_EncoderLoad', 'S8_Mode0_ksym_s', sym_m0_ksps(end), 'ksym/s'};
    metrics_rows(end + 1, :) = {'Exp3b_EncoderLoad', 'S8_Mode1_k0_ksym_s', sym_m1_k0_ksps(end), 'ksym/s'};

    % --- 3(c) CON / Trade-Off: Northbound Signalling Latency tau_nb in [0, 600] ms on 0.05 -> 0.35 Jump ---
    tau_nb_ms = linspace(0, 600, 13);
    cfg3c = default_system_config_v2('ArchetypeIndex', 4);
    fl3c = cfg3c.flow;
    r_old = fec.min_repair_exact(0.05, 0.05, fl3c);
    r_new = fec.min_repair_exact(0.35, 0.35, fl3c);
    T_win_resp = 0.800; % 800 ms transient response window (4 blocks of 200 ms)

    pf_jump_m0   = zeros(size(tau_nb_ms));
    pf_jump_m1k0 = zeros(size(tau_nb_ms));
    pf_jump_m1k4 = zeros(size(tau_nb_ms));

    p_m0_at35   = fec.block_fail_asym(fl3c.R_max, 0.35, 0.35, fl3c);
    p_m1k0_old  = fec.block_fail_asym(r_old, 0.35, 0.35, fl3c);
    p_m1k4_old  = fec.block_fail_asym(min(fl3c.R_max, r_old + 4), 0.35, 0.35, fl3c);
    p_post_upd  = fec.block_fail_asym(r_new, 0.35, 0.35, fl3c);

    for it = 1:numel(tau_nb_ms)
        t_nb = tau_nb_ms(it) * 1e-3;
        frac_lag = min(1.0, (fl3c.T_w * 0.5 + t_nb) / T_win_resp);
        pf_jump_m0(it)   = 100.0 * p_m0_at35;
        pf_jump_m1k0(it) = 100.0 * (frac_lag * p_m1k0_old + (1.0 - frac_lag) * p_post_upd);
        pf_jump_m1k4(it) = 100.0 * (frac_lag * p_m1k4_old + (1.0 - frac_lag) * p_post_upd);
    end
    metrics_rows(end + 1, :) = {'Exp3c_NbLatency', 'tau600_Mode0_outage_pct', pf_jump_m0(end), 'pct'};
    metrics_rows(end + 1, :) = {'Exp3c_NbLatency', 'tau600_Mode1_k0_outage_pct', pf_jump_m1k0(end), 'pct'};
    metrics_rows(end + 1, :) = {'Exp3c_NbLatency', 'tau600_Mode1_k4_outage_pct', pf_jump_m1k4(end), 'pct'};

    % Plot Figure v2-3
    fig3 = figure('Name', 'v2 Fig 3: Sender Modes 0 vs 1 Pros & Cons', 'Color', 'w', ...
        'Position', [40, 60, 1560, 480], 'Visible', 'off');
    tl3 = tiledlayout(fig3, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    nexttile(tl3, 1); hold on; grid on; box on;
    plot(S_3, net_n2_mbps, '-v', 'Color', [0.75, 0.12, 0.25], 'MarkerFaceColor', [0.75, 0.12, 0.25], 'LineWidth', 1.8, 'DisplayName', 'Non-SDN N2 (E2E Worst-UE)');
    plot(S_3, net_n1_mbps, '-^', 'Color', [0.35, 0.35, 0.35], 'MarkerFaceColor', [0.35, 0.35, 0.35], 'LineWidth', 1.8, 'DisplayName', 'Non-SDN N1 (STP Flood)');
    plot(S_3, net_m0_mbps, '-s', 'Color', [0.85, 0.33, 0.10], 'MarkerFaceColor', [0.85, 0.33, 0.10], 'LineWidth', 1.9, 'DisplayName', 'SDN v2 Mode 0 (Black-Box)');
    plot(S_3, net_m1_mbps, '-o', 'Color', [0.00, 0.45, 0.74], 'MarkerFaceColor', [0.00, 0.45, 0.74], 'LineWidth', 2.1, 'DisplayName', 'SDN v2 Mode 1 (Signalled)');
    xlabel('Number of Concurrent Multicast Feeds S');
    ylabel('Total Wired Traffic: Ingress + T2 Core (Mbps)');
    title('(a) PRO: Ingress + T2 Core Traffic (Mode 1 vs. Mode 0)');
    legend('Location', 'northwest', 'FontSize', 7.0);

    nexttile(tl3, 2); hold on; grid on; box on;
    plot(S_3, sym_m0_ksps,    '-s', 'Color', [0.85, 0.33, 0.10], 'MarkerFaceColor', [0.85, 0.33, 0.10], 'LineWidth', 1.9, 'DisplayName', 'Mode 0 (Black-Box R_{max})');
    plot(S_3, sym_m1_k4_ksps, '--d','Color', [0.10, 0.58, 0.28], 'MarkerFaceColor', [0.10, 0.58, 0.28], 'LineWidth', 1.8, 'DisplayName', 'Mode 1 (k_{head} = 4)');
    plot(S_3, sym_m1_k0_ksps, '-o', 'Color', [0.00, 0.45, 0.74], 'MarkerFaceColor', [0.00, 0.45, 0.74], 'LineWidth', 2.0, 'DisplayName', 'Mode 1 (k_{head} = 0)');
    xlabel('Number of Concurrent Multicast Feeds S');
    ylabel('Head-End Encoder Load (ksymbols/s)');
    title('(b) PRO: Head-End RaptorQ Symbol Encoding Reduction');
    legend('Location', 'northwest', 'FontSize', 7.2);

    nexttile(tl3, 3); hold on; grid on; box on;
    plot(tau_nb_ms, pf_jump_m1k0, '-o', 'Color', [0.85, 0.33, 0.10], 'MarkerFaceColor', [0.85, 0.33, 0.10], 'LineWidth', 2.0, 'DisplayName', 'Mode 1 (k_{head} = 0)');
    plot(tau_nb_ms, pf_jump_m1k4, '-d', 'Color', [0.10, 0.58, 0.28], 'MarkerFaceColor', [0.10, 0.58, 0.28], 'LineWidth', 1.9, 'DisplayName', 'Mode 1 (k_{head} = 4)');
    plot(tau_nb_ms, pf_jump_m0,   '--s','Color', [0.00, 0.45, 0.74], 'MarkerFaceColor', [0.00, 0.45, 0.74], 'LineWidth', 1.8, 'DisplayName', 'Mode 0 (Black-Box, \tau_{nb}-Immune)');
    xlabel('Northbound Signalling Latency \tau_{nb} (ms)');
    ylabel('Transient Post-FEC Block Outage (%)');
    title('(c) CON: Mode 1 Signalling-Lag Outage on 0.05 \rightarrow 0.35 Jump');
    legend('Location', 'northwest', 'FontSize', 7.2);
    ylim([-2, 95]);

    title(tl3, 'Version 2 Sender Operational Modes (Mode 0 vs. Mode 1): Pros & Cons (C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 11.5);
    save_v2_fig(fig3, res_dir, 'fig_v2_3_sender_modes_pros_cons');
    close(fig3);

    % Export summary metrics CSV
    T_out = cell2table(metrics_rows, 'VariableNames', {'experiment', 'metric', 'value', 'unit'});
    csv_path = fullfile(res_dir, 'v1_vs_v2_metrics.csv');
    writetable(T_out, csv_path);
    fprintf('=== Version 2 Comparison Complete! Metrics written to %s ===\n', csv_path);

    summary = struct('csv_path', csv_path, 'table', T_out);
end

function save_v2_fig(fig, res_dir, base_name)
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
