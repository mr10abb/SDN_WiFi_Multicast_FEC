function report = validate_matlab_v2(verbose)
%VALIDATE_MATLAB_V2 Automated CI verification suite for Journal 1 MATLAB Version 2.
%
%   report = VALIDATE_MATLAB_V2(verbose) verifies:
%     [Test 1] Backward compatibility of v2 conformal selector to v1 (beta_dec=0, Delta_l_cp=Inf)
%              and AP queue overflow factor monotonicity.
%     [Test 2] Prop. 2-v2: Logarithmic/fast step-down settling AND zero stationary SLA bias
%              under heavy-burst CTMC (200 epochs, eps_blk = 1e-3).
%     [Test 3] Prop. 3-v2: CG-QC exact collapse to Policy A v2 when uncongested, strict
%              airtime cap enforcement & anti-windup freeze under congestion transient (S: 2->7->2).
%     [Test 4] Corollary 2-v2: Mode 0 / Mode 1 / N1 / N2 wired & symbol-load ordering.
%     [Test 5] Self-scaling conformal regret & T_90 invariance across eps_blk & Delta_t.
%     [Test 6] Prop. 6 Event-triggered soft-state lease de-biasing & 802.11n OFDM symbols.
%     [Test 7] Two-tier 3GPP TR 38.901 + ITU-R P.1238 + Nakagami-m + 3D Gauss-Markov suite.
%     [Test 8] Q1 Refinements: Wilks sub-sampled coverage, burst-aware ranking, EWMA ghost
%              elimination, causal interleaved pacing, log-spaced layers + WMM AC_VI,
%              downward hysteresis + 20s soft-state vs 260s GMI, Jain fairness & latency.
%
%   Toolbox Dependencies: NONE.

    if nargin < 1 || isempty(verbose)
        verbose = true;
    end

    this_dir = fileparts(mfilename('fullpath'));
    addpath(this_dir);

    cfg = default_system_config_v2();
    rng(cfg.sim.rng_seed, 'twister');

    fec = raptorq_block_sizing();
    ch  = interference_erasure_model();
    sel = sdn_fec_selectors_v2();
    sdn = sdn_tree_and_tcam_v2();
    uc  = unicast_renewal_goodput_v2();

    report = struct('all_passed', false);
    if verbose
        fprintf('=====================================================================\n');
        fprintf('  JOURNAL 1 MATLAB VERSION 2 AUTOMATED VALIDATION SUITE (C_cal = 0)\n');
        fprintf('=====================================================================\n');
    end

    % =========================================================================
    % TEST 1: EXACT v1 BACKWARD COMPATIBILITY & AP QUEUE LOSS MODEL
    % =========================================================================
    cfg_compat = default_system_config_v2('beta_dec', 0.0, 'Delta_l_cp', Inf, ...
        'rho_max_D', Inf, 'mu_guard_D', 0.0, 'rho_uc_min_D', 0.0, 'chi_tx_cap', 0);
    fl_c = cfg_compat.flow;
    ctrl_c = cfg_compat.ctrl;
    st_v2 = sel.init_conformal_state(0.05);
    dr_v1 = 0.0;

    for m = 1:100
        l_vec = 0.02 + 0.25 * rand(20, 1);
        e_vec = (rand(20, 1) < 0.08) .* 0.02;
        [k1, r1, dr_v1, lq1, eb1] = sel.policy_a_quantile_conformal(l_vec, e_vec, dr_v1, fl_c, ctrl_c, fec);
        [k2, r2, st_v2, lq2, eb2] = sel.policy_a_v2_step(l_vec, e_vec, 10.0, st_v2, fl_c, ctrl_c, fec, false);
        assert(k1 == k2 && r1 == r2, 'v1/v2 layer selection mismatch in compat mode!');
        assert(abs(dr_v1 - st_v2.delta_r) < 1e-12, 'v1/v2 delta_r mismatch in compat mode!');
        assert(abs(lq1 - lq2) < 1e-12 && abs(eb1 - eb2) < 1e-12, 'v1/v2 subcohort stats mismatch!');
    end

    [lt0, lq0] = uc.ap_queue_loss_factor(0.40, 0.70, 0.10);
    assert(lq0 == 0.0 && abs(lt0 - 0.10) < 1e-12, 'AP queue loss must be zero below cap!');
    [lt1, lq1] = uc.ap_queue_loss_factor(1.00, 0.50, 0.10);
    assert(abs(lq1 - 0.50) < 1e-12 && abs(lt1 - 0.55) < 1e-12, 'AP queue loss formula mismatch!');
    if verbose
        fprintf('[Test 1/8] PASS: Bit-exact v1 backward compatibility & AP queue loss verified.\n');
    end

    % =========================================================================
    % TEST 2: PROP. 2-v2 STEP-DOWN SETTLING & ZERO STATIONARY BIAS
    % =========================================================================
    cfg2 = default_system_config_v2('ArchetypeIndex', 4, 'beta_dec', 0.35, 'Delta_l_cp', 0.04, ...
        'M_hold', 3, 'Delta_r_surp', 4.0);
    fl2 = cfg2.flow;
    ctrl2 = cfg2.ctrl;
    ctrl2.kappa_conf = 0.6;
    tm2 = wifi_ppdu_timings(cfg2, 1);

    % 2a. Step-down settling test (d_int: 0.05 -> 0.45 -> 0.05)
    U_t2 = 25;
    dr_v1_st = 0.0;
    st_v2_st = sel.init_conformal_state(0.05);
    k_v1_hist = zeros(1, 150);
    k_v2_hist = zeros(1, 150);

    d_seq = [repmat(0.05, 1, 35), repmat(0.45, 1, 45), repmat(0.05, 1, 70)];
    for m = 1:150
        di = d_seq(m);
        l_nom = ch.marginal_erasure(tm2.tau_src, 0.005, 0.85, 1, di, 10e-3);
        [l_sp, ~] = ch.generate_spatial_ue_losses(U_t2, max(0.01, l_nom), 0.35, 0.04);
        e_sp = zeros(U_t2, 1);
        if di > 0.30 && m <= 55
            % Transient CTMC burst overshoot before conformal offset absorbs burst variance
            e_sp(1:(U_t2 - 1)) = 0.004;
        end
        [k1, ~, dr_v1_st] = sel.policy_a_quantile_conformal(l_sp, e_sp, dr_v1_st, fl2, ctrl2, fec);
        [k2, ~, st_v2_st] = sel.policy_a_v2_step(l_sp, e_sp, 14.0, st_v2_st, fl2, ctrl2, fec, false);
        k_v1_hist(m) = k1;
        k_v2_hist(m) = k2;
    end
    l_clean_nom = max(0.01, ch.marginal_erasure(tm2.tau_src, 0.005, 0.85, 1, 0.05, 10e-3));
    [l_sp_c, ~] = ch.generate_spatial_ue_losses(U_t2, l_clean_nom, 0.35, 0.04);
    [lq_c, ~]   = sel.protected_subcohort_stats(l_sp_c, zeros(U_t2, 1), fl2.gamma);
    r_clean_ref = fec.min_repair_exact(lq_c, lq_c, fl2);
    % After step-down at m=81, v2 settles within <= 4 epochs while v1 stays elevated much longer
    k_v2_after4 = k_v2_hist(84);
    k_v1_after4 = k_v1_hist(84);
    assert(k_v2_after4 <= r_clean_ref + 4, sprintf('v2 failed fast settling: k=%d vs ref=%d', k_v2_after4, r_clean_ref));
    assert(k_v2_after4 < k_v1_after4, 'v2 should settle strictly faster than v1 after step-down!');

    % 2b. Stationary heavy-burst CTMC test (200 epochs, T_cyc = 25 ms, d_int = 0.25)
    M_stat = 200;
    blks_ep = 60;
    T_cyc_h = 25e-3;
    d_stat  = 0.25;
    [off_s, off_e, on_e] = generate_ctmc_timeline(50000, d_stat, T_cyc_h);
    st_stat = sel.init_conformal_state(0.20);
    e_stat_v2 = zeros(1, M_stat);
    e_stat_un = zeros(1, M_stat);
    dr_un = 0.0;
    l_prev_v2 = repmat(0.20, 20, 1);
    l_prev_un = repmat(0.20, 20, 1);
    e_prev_v2 = zeros(20, 1);
    e_prev_un = zeros(20, 1);
    dsym_prev = 8.0;

    for m = 1:M_stat
        [k_v2_m, ~, st_stat] = sel.policy_a_v2_step(l_prev_v2, e_prev_v2, dsym_prev, st_stat, fl2, ctrl2, fec, false);

        % Unguarded decay comparator: decays delta_r every epoch regardless of clean streak
        [lq_u, eb_u] = sel.protected_subcohort_stats(l_prev_un, e_prev_un, fl2.gamma);
        r_bu = fec.min_repair_exact(lq_u, lq_u, fl2);
        k_un_m = min(fl2.R_max, max(0, r_bu + ceil(dr_un)));
        dr_un  = max(-ctrl2.r_trim, (1.0 - ctrl2.beta_dec) * max(0.0, dr_un) + ...
            (ctrl2.kappa_conf / fl2.eps_blk) * (eb_u - fl2.eps_blk));

        n_max = fl2.K_pkt + max(k_v2_m, k_un_m);
        dt_p  = fl2.T_w / n_max;
        l_obs_v2 = zeros(20, 1); e_obs_v2 = zeros(20, 1);
        l_obs_un = zeros(20, 1); e_obs_un = zeros(20, 1);
        dsym_acc = 0.0;
        for u = 1:20
            t0 = 0.3 + mod((m - 1) * 20 + (u - 1), 800) * 0.35;
            pre_l = 0; f_v2 = 0; f_un = 0;
            for b = 1:blks_ep
                tb = t0 + (b - 1) * fl2.T_w;
                pts = tb + (0:(n_max - 1)) .* dt_p;
                ov  = check_intervals_overlap_ctmc(pts, tm2.tau_src, off_s, off_e, on_e);
                er  = rand(1, n_max) < (0.005 + 0.845 .* double(ov));
                pre_l = pre_l + sum(er(1:fl2.K_pkt));
                m_v2 = (fl2.K_pkt + k_v2_m) - sum(er(1:(fl2.K_pkt + k_v2_m)));
                dsym_acc = dsym_acc + fl2.G_src * (m_v2 - fl2.K_pkt);
                if rand() < fec.fail_kernel(fl2.G_src * (m_v2 - fl2.K_pkt), 1.0, 2.0)
                    f_v2 = f_v2 + 1;
                end
                m_un = (fl2.K_pkt + k_un_m) - sum(er(1:(fl2.K_pkt + k_un_m)));
                if rand() < fec.fail_kernel(fl2.G_src * (m_un - fl2.K_pkt), 1.0, 2.0)
                    f_un = f_un + 1;
                end
            end
            l_obs_v2(u) = pre_l / (blks_ep * fl2.K_pkt);
            e_obs_v2(u) = f_v2 / blks_ep;
            l_obs_un(u) = l_obs_v2(u);
            e_obs_un(u) = f_un / blks_ep;
        end
        [~, e_stat_v2(m)] = sel.protected_subcohort_stats(l_obs_v2, e_obs_v2, fl2.gamma);
        [~, e_stat_un(m)] = sel.protected_subcohort_stats(l_obs_un, e_obs_un, fl2.gamma);
        l_prev_v2 = l_obs_v2; e_prev_v2 = e_obs_v2;
        l_prev_un = l_obs_un; e_prev_un = e_obs_un;
        dsym_prev = dsym_acc / (20 * blks_ep);
    end
    cum_v2 = mean(e_stat_v2);
    cum_un = mean(e_stat_un);
    bound_v2 = sel.conformal_outage_bound(M_stat, fl2.eps_blk, fl2.R_max, ctrl2.r_trim, ctrl2.kappa_conf);
    assert(cum_v2 <= bound_v2, sprintf('v2 exceeded conformal bound: %.4f > %.4f', cum_v2, bound_v2));
    assert(cum_v2 <= cum_un + 1e-6, 'Guarded v2 should outperform or match unguarded decay on SLA!');

    report.test2 = struct('k_v2_after4', k_v2_after4, 'k_v1_after4', k_v1_after4, ...
        'cum_fail_v2', cum_v2, 'cum_fail_unguarded', cum_un, 'prop2_bound', bound_v2);
    if verbose
        fprintf('[Test 2/8] PASS: Step-down k_v2(t+4)=%d < k_v1(t+4)=%d | Stat. Fail v2=%.4f <= Bound %.4f (Unguarded=%.4f).\n', ...
            k_v2_after4, k_v1_after4, cum_v2, bound_v2, cum_un);
    end

    % =========================================================================
    % TEST 3: PROP. 3-v2 CG-QC COLLAPSE, SERVICE-FLOOR & ANTI-WINDUP
    % =========================================================================
    cfg3 = default_system_config_v2('ArchetypeIndex', 4, 'InterferenceDutyCycle', 0.12, ...
        'CCAMode', 1, 'rho_max_D', 0.80, 'mu_guard_D', 0.08, 'rho_uc_min_D', 0.20);
    cfg3.sim.N_cs_aps = 2; cfg3.sim.N_mc_aps_cs = 1;
    cfg3.ctrl.kappa_conf = 0.5;

    % 3a. Uncongested S = 2 -> CG-QC must collapse identically to Policy A v2
    S_low = 2;
    flows_low = repmat(cfg3.flow, 1, S_low);
    l_c_low = cell(1, S_low); e_c_low = cell(1, S_low); st_low = cell(1, S_low);
    for p = 1:S_low
        l_c_low{p} = linspace(0.02, 0.12, 25)';
        e_c_low{p} = zeros(25, 1);
        st_low{p}  = sel.init_conformal_state(0.10);
    end
    [k_cg_low, info_low] = sel.policy_cg_qc_selector(l_c_low, e_c_low, [10, 10], st_low, flows_low, cfg3, fec, cfg3.ctrl);
    assert(~info_low.is_congested, 'S=2 should be uncongested!');
    assert(isequal(k_cg_low, info_low.k_qc), 'CG-QC failed exact collapse to Policy A v2 when uncongested!');
    assert(~any(info_low.aw_freeze_vec), 'Anti-windup must be inactive when uncongested!');

    % 3b. Congested S = 5 (Archetype 4, rho_uc_min_D = 0.20) -> CG-QC obeys rho_bar_mc, protects rho_uc > rho_uc_min_D & triggers aw_freeze_vec
    S_hi = 5;
    flows_hi = repmat(cfg3.flow, 1, S_hi);
    l_c_hi = cell(1, S_hi); e_c_hi = cell(1, S_hi); st_hi = cell(1, S_hi);
    for p = 1:S_hi
        l_c_hi{p} = linspace(0.05, 0.25, 25)';
        e_c_hi{p} = repmat(0.15, 25, 1); % > eps_blk = 1e-3
        st_hi{p}  = sel.init_conformal_state(0.20);
        st_hi{p}.delta_r = 5.0;
    end
    [k_cg_hi, info_hi] = sel.policy_cg_qc_selector(l_c_hi, e_c_hi, repmat(2.0, 1, S_hi), st_hi, flows_hi, cfg3, fec, cfg3.ctrl);
    assert(all(k_cg_hi <= info_hi.k_qc), 'CG-QC must stay SLA-capped below k_qc!');
    assert(info_hi.is_congested, 'S=5 should trigger congestion mode under service-floor cap!');
    assert(info_hi.rho_cg_sum <= info_hi.rho_bar_mc + 1e-9, 'CG-QC exceeded safe airtime budget rho_bar_mc!');
    rho_uc_floor_actual = 1.0 - info_hi.rho_int - info_hi.rho_admin - info_hi.rho_fb - info_hi.rho_cg_sum;
    assert(rho_uc_floor_actual > cfg3.ctrl.rho_uc_min_D - 1e-9, ...
        sprintf('Service-floor violated: rho_uc=%.4f < %.4f', rho_uc_floor_actual, cfg3.ctrl.rho_uc_min_D));
    assert(any(info_hi.aw_freeze_vec), 'Anti-windup freeze should trigger when k_cg < k_qc & e > eps_blk!');
    for p = 1:S_hi
        if info_hi.aw_freeze_vec(p)
            assert(info_hi.states_next{p}.delta_r <= st_hi{p}.delta_r + 1e-12, ...
                'Anti-windup failed to freeze delta_r upward drift!');
        end
    end
    report.test3 = struct('k_cg_low', k_cg_low, 'rho_cg_hi', info_hi.rho_cg_sum, ...
        'rho_bar_mc', info_hi.rho_bar_mc, 'rho_uc_actual', rho_uc_floor_actual, ...
        'aw_frozen_count', sum(info_hi.aw_freeze_vec));
    if verbose
        fprintf('[Test 3/8] PASS: CG-QC exact collapse (S=2), service-floor rho_uc=%.3f > %.2f, & %d/%d AW-frozen (S=5).\n', ...
            rho_uc_floor_actual, cfg3.ctrl.rho_uc_min_D, sum(info_hi.aw_freeze_vec), S_hi);
    end

    % =========================================================================
    % TEST 4: COROLLARY 2-v2 MODE 0 / MODE 1 / N1 / N2 ORDERING
    % =========================================================================
    cfg4 = default_system_config_v2('SourcePktsPerBlock', 18, 'chi_tx_cap', 1, 'k_head', 0);
    cfg4.flow.R_max = 28; cfg4.flow.layer_sizes = ones(1, 28);
    cfg4.flow.L_max = 28; cfg4.flow.C_layers = 0:28;
    cfg4.flow.r_static = 13;

    for S_c = [1, 4, 8]
        trees_s = repmat(sdn.build_multicast_tree(cfg4.topo, [], []), 1, S_c);
        flows_s = repmat(cfg4.flow, 1, S_c);
        for fi = 1:S_c
            arch_fi = cfg4.archetypes(mod(fi - 1, 4) + 1);
            fl_fi = cfg4.flow;
            fl_fi.T_w = arch_fi.T_w; fl_fi.G_src = arch_fi.G_src; fl_fi.G_fec = arch_fi.G_fec;
            fl_fi.S_sym = arch_fi.S_sym;
            fl_fi.S_src = fl_fi.G_src * fl_fi.S_sym + fl_fi.S_hdr_src;
            fl_fi.S_fec = fl_fi.G_fec * fl_fi.S_sym + fl_fi.S_hdr_fec;
            flows_s(fi) = fl_fi;
            if mod(fi, 2) == 1
                trees_s(fi) = sdn.build_multicast_tree(cfg4.topo, [1, 2, 3], [8, 4, 14, 0]);
            else
                trees_s(fi) = sdn.build_multicast_tree(cfg4.topo, [1, 2, 4], [8, 4, 0, 4]);
            end
        end
        bw4 = sdn.compute_wired_and_ingress_bw(cfg4.topo, trees_s, flows_s, cfg4.sdn, 1, 0, 1e9);
        assert(bw4.R_in_mode1_bps <= bw4.R_in_mode0_bps, 'Mode 1 ingress must be <= Mode 0!');
        assert(bw4.sym_per_sec_mode1 <= bw4.sym_per_sec_mode0, 'Mode 1 symbol rate must be <= Mode 0!');
        assert(bw4.total_net_mode1_bps <= bw4.total_net_mode0_bps, 'Mode 1 total net must be <= Mode 0!');
        assert(bw4.total_net_mode0_bps <= bw4.total_net_n2_bps, 'Mode 0 total net must be <= N2!');
    end

    % Empty subscriber set A_i = empty -> Mode 1 sends 0 bps while Mode 0 sends R_max
    tr_empty = sdn.build_multicast_tree(cfg4.topo, [], []);
    bw_empty = sdn.compute_wired_and_ingress_bw(cfg4.topo, tr_empty, cfg4.flow, cfg4.sdn, 1, 0, 1e9);
    assert(bw_empty.R_in_mode1_bps == 0.0 && bw_empty.R_in_mode0_bps > 0.0, ...
        'Mode 1 failed zero-subscriber ingress silence!');

    if verbose
        fprintf('[Test 4/8] PASS: Corollary 2-v2 Mode 1 <= Mode 0 <= N2 ordering & empty-subscriber silence verified.\n');
    end

    % =========================================================================
    % TEST 5: SELF-SCALING CONFORMAL INVARIANCE (eps_blk & Delta_t)
    % =========================================================================
    for ep_t = [1e-2, 1e-3, 1e-4]
        cfg_ss = default_system_config_v2('ArchetypeIndex', 4, 'TargetBlockFailRate', ep_t, ...
            'Delta_t', 2.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);
        regret_ratio = (ep_t * cfg_ss.flow.R_max) / cfg_ss.ctrl.kappa_conf;
        assert(abs(regret_ratio - 1.0 / cfg_ss.ctrl.eta_up) < 1e-12, ...
            'Self-scaling regret invariance violated!');
        assert(cfg_ss.ctrl.Delta_l_cp_fn(0.01) >= cfg_ss.ctrl.Delta_l_min - 1e-12, ...
            'Delta_l_cp_star violated Delta_l_min floor!');
    end
    cfg_dt1 = default_system_config_v2('Delta_t', 1.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);
    cfg_dt2 = default_system_config_v2('Delta_t', 2.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);
    rem_dt1 = (1.0 - cfg_dt1.ctrl.beta_dec) ^ (10.0 / 1.0);
    rem_dt2 = (1.0 - cfg_dt2.ctrl.beta_dec) ^ (10.0 / 2.0);
    assert(abs(rem_dt1 - 0.10) < 1e-10 && abs(rem_dt2 - 0.10) < 1e-10, ...
        'Physical T_90_s invariance violated across Delta_t!');
    if verbose
        fprintf('[Test 5/8] PASS: Self-scaling conformal regret & T_90 invariance verified across eps_blk & Delta_t.\n');
    end

    % =========================================================================
    % TEST 6: PROP. 6 EVENT-TRIGGERED SOFT-STATE LEASE DE-BIASING & 802.11n SYMBOLS
    % =========================================================================
    cfg_fb = default_system_config_v2('ArchetypeIndex', 4, 'InterferenceDutyCycle', 0.0, 'CCAMode', 1);
    fb_hb = uc.compute_event_triggered_fb_airtime(cfg_fb, 0.0, 1, 4, ...
        struct('protocol', 'udp', 'S_diag_bits', 14 * 8, 'T_fb_min', 1.0, 'R_phy_fb', 58.5e6));
    fb_dg = uc.compute_event_triggered_fb_airtime(cfg_fb, 0.0, 1, 4, ...
        struct('protocol', 'udp', 'S_diag_bits', 40 * 8, 'T_fb_min', 1.0, 'R_phy_fb', 58.5e6));
    assert(fb_hb.n_sym == 3 && abs(fb_hb.tau_cycle_s * 1e6 - 193.5) < 0.1, ...
        sprintf('14B UDP expected 3 sym (193.5 us), got %d sym (%.2f us)', fb_hb.n_sym, fb_hb.tau_cycle_s * 1e6));
    assert(fb_dg.n_sym == 4 && abs(fb_dg.tau_cycle_s * 1e6 - 197.5) < 0.1, ...
        sprintf('40B UDP expected 4 sym (197.5 us), got %d sym (%.2f us)', fb_dg.n_sym, fb_dg.tau_cycle_s * 1e6));

    [l_spatial_6, ~] = ch.generate_spatial_ue_losses(50, 0.06, 0.85, 0.04);
    db_res = sel.et_telemetry_debias_sim(l_spatial_6, 60.0, cfg_fb.fb, cfg_fb.ctrl, cfg_fb.flow, 0.02);
    assert(db_res.mean_bias_lease < db_res.mean_bias_naive, ...
        sprintf('Lease de-biasing (%.4f) should beat naive short-window (%.4f)!', ...
        db_res.mean_bias_lease, db_res.mean_bias_naive));
    assert(db_res.mean_bias_lease < 0.025, ...
        sprintf('Lease de-biased quantile bias too high: %.4f', db_res.mean_bias_lease));
    report.test6 = struct('hb_sym', fb_hb.n_sym, 'hb_us', fb_hb.tau_cycle_s * 1e6, ...
        'dg_sym', fb_dg.n_sym, 'dg_us', fb_dg.tau_cycle_s * 1e6, ...
        'bias_lease', db_res.mean_bias_lease, 'bias_naive', db_res.mean_bias_naive);
    if verbose
        fprintf('[Test 6/8] PASS: 14B=%dsym (%.1fus), 40B=%dsym (%.1fus) | Lease bias=%.4f < Naive=%.4f.\n', ...
            fb_hb.n_sym, fb_hb.tau_cycle_s * 1e6, fb_dg.n_sym, fb_dg.tau_cycle_s * 1e6, ...
            db_res.mean_bias_lease, db_res.mean_bias_naive);
    end

    % =========================================================================
    % TEST 7: 3D VOLUMETRIC DISC, 3GPP TR 38.901, ITU-R P.1238 & 3D GAUSS-MARKOV
    % =========================================================================
    cfg7_ent = default_system_config_v2('ChannelProfile', 'enterprise_3d', 'InterferenceDutyCycle', 0.15);
    cfg7_cln = default_system_config_v2('ChannelProfile', 'controlled_clean', 'InterferenceDutyCycle', 0.15);
    tm7 = wifi_ppdu_timings(cfg7_ent, 1);

    % 7a. 3D volumetric disc moments: E[r] ~ 2/3*R, E[r^2] ~ 1/2*R^2
    R_test = cfg7_ent.spatial.R_cell_m;
    [xyz_m, r2d_m, d3d_m] = ch.sample_3d_volumetric_ues(20000, R_test, [17.5, 15.0, 3.0], 0.8, 1.8);
    err_er  = abs(mean(r2d_m) - (2.0 / 3.0) * R_test) / ((2.0 / 3.0) * R_test);
    err_er2 = abs(mean(r2d_m.^2) - 0.5 * R_test^2) / (0.5 * R_test^2);
    assert(err_er < 0.02 && err_er2 < 0.03, ...
        sprintf('Volumetric disc moments failed: rel err E[r]=%.4f, E[r^2]=%.4f', err_er, err_er2));
    assert(all(xyz_m(:, 3) >= 0.8 - 1e-12 & xyz_m(:, 3) <= 1.8 + 1e-12), ...
        'Volumetric UE heights exceeded [0.8, 1.8] m!');
    assert(all(d3d_m >= r2d_m - 1e-12), '3D distance must be >= 2D distance!');

    % 7b. 3GPP TR 38.901 + ITU-R P.1238 2-floor attenuation (>= 15 dB cross-floor delta)
    sp_f1 = cfg7_cln.spatial; sp_f1.ap_index = 1; sp_f1.ue_floor_idx = 1;
    sp_f2 = cfg7_cln.spatial; sp_f2.ap_index = 1; sp_f2.ue_floor_idx = 2;
    rng(cfg7_ent.sim.rng_seed + 71, 'twister');
    coh_f1 = ch.generate_3gpp_3d_enterprise_cohort(500, sp_f1, 0.15, 10e-3, tm7.tau_src, 1);
    rng(cfg7_ent.sim.rng_seed + 71, 'twister');
    coh_f2 = ch.generate_3gpp_3d_enterprise_cohort(500, sp_f2, 0.15, 10e-3, tm7.tau_src, 1);
    cross_floor_delta_dB = median(coh_f2.pl_dB - coh_f1.pl_dB);
    assert(cross_floor_delta_dB >= 15.0 - 1e-9, ...
        sprintf('Cross-floor attenuation %.2f dB < 15.0 dB ITU-R P.1238 floor!', cross_floor_delta_dB));

    % 7c. Controlled-clean vs 3D-enterprise organic NLOS outlier emergence
    rng(cfg7_ent.sim.rng_seed + 72, 'twister');
    coh_cln = ch.generate_3gpp_3d_enterprise_cohort(250, cfg7_cln.spatial, 0.15, 10e-3, tm7.tau_src, 1);
    rng(cfg7_ent.sim.rng_seed + 72, 'twister');
    coh_ent = ch.generate_3gpp_3d_enterprise_cohort(250, cfg7_ent.spatial, 0.15, 10e-3, tm7.tau_src, 1);
    spread_cln = max(coh_cln.l_ues) - median(coh_cln.l_ues);
    spread_ent = max(coh_ent.l_ues) - median(coh_ent.l_ues);
    assert(spread_ent > spread_cln + 0.15 && spread_ent > 3.0 * max(1e-4, spread_cln), ...
        sprintf('Organic NLOS outlier spread failed: ent=%.4f vs cln=%.4f', spread_ent, spread_cln));

    % 7d. 3D Gauss-Markov strict bounding-box & lag-1 shadow-fading autocorrelation (> 0.90)
    bbox = [0.0, 35.0; 0.0, 30.0; 0.8, 1.8];
    rng(cfg7_ent.sim.rng_seed + 73, 'twister');
    [xyz_gm, sf_gm] = ch.simulate_3d_gauss_markov_trajectory(800, [17.5, 15.0, 1.3], bbox, cfg7_ent.spatial);
    assert(all(xyz_gm(:, 1) >= bbox(1, 1) - 1e-12 & xyz_gm(:, 1) <= bbox(1, 2) + 1e-12) && ...
           all(xyz_gm(:, 2) >= bbox(2, 1) - 1e-12 & xyz_gm(:, 2) <= bbox(2, 2) + 1e-12) && ...
           all(xyz_gm(:, 3) >= bbox(3, 1) - 1e-12 & xyz_gm(:, 3) <= bbox(3, 2) + 1e-12), ...
           '3D Gauss-Markov trajectory violated 3D bounding box!');
    C_gm = corrcoef(sf_gm(1:end - 1), sf_gm(2:end));
    acf1_gm = C_gm(1, 2);

    % Memoryless random-direction / independent step baseline (alpha = 0, step ~ 4 m)
    sp_mem = cfg7_ent.spatial;
    sp_mem.gm_alpha = 0.0;
    sp_mem.gm_v_range_mps = [6.0, 10.0];
    sp_mem.gm_sigma_v = 2.0;
    sp_mem.gm_sigma_dir_rad = pi;
    rng(cfg7_ent.sim.rng_seed + 74, 'twister');
    [~, sf_mem] = ch.simulate_3d_gauss_markov_trajectory(800, [17.5, 15.0, 1.3], bbox, sp_mem);
    C_mem = corrcoef(sf_mem(1:end - 1), sf_mem(2:end));
    acf1_mem = C_mem(1, 2);

    assert(acf1_gm > 0.90, sprintf('Gauss-Markov SF lag-1 ACF %.4f <= 0.90!', acf1_gm));
    assert(acf1_gm > acf1_mem + 0.10, ...
        sprintf('Gauss-Markov ACF (%.4f) must exceed memoryless switching (%.4f)!', acf1_gm, acf1_mem));

    report.test7 = struct('err_er', err_er, 'err_er2', err_er2, ...
        'cross_floor_delta_dB', cross_floor_delta_dB, ...
        'spread_ent', spread_ent, 'spread_cln', spread_cln, ...
        'acf1_gm', acf1_gm, 'acf1_memless', acf1_mem);
    if verbose
        fprintf('[Test 7/8] PASS: 3D disc (err=%.3f/%.3f), 2-floor delta=%.1fdB, ent spread=%.3f>cln %.3f, GM ACF1=%.3f>%.3f.\n', ...
            err_er, err_er2, cross_floor_delta_dB, spread_ent, spread_cln, acf1_gm, acf1_mem);
    end

    % =========================================================================
    % TEST 8: ALL 7 Q1 REFINEMENTS
    % =========================================================================
    cfg8 = default_system_config_v2('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'wmm_mode', 'AC_VI', 'T_half_ewma_s', 4.0, 'delta_sub_conf', 0.05, ...
        'downward_hyst_pkts', 1);

    % 8.1 Sub-sampled Wilks conformal coverage >= 1 - delta_sub (n=25 out of 250) vs naive ECDF
    N_pop = 250; n_sub = 25; gamma_sub = 0.85; delta_sub = 0.05;
    rng(cfg8.sim.rng_seed + 81, 'twister');
    l_pop = sort(0.01 + 0.35 * rand(N_pop, 1));
    l_pop_target = l_pop(ceil(gamma_sub * N_pop));
    [k_wilks, cov_guar] = sel.wilks_conformal_order_index(n_sub, gamma_sub, n_sub / N_pop, delta_sub);
    k_raw_ecdf = ceil(gamma_sub * n_sub);
    hit_w = 0; hit_r = 0; N_mc_w = 2000;
    for it = 1:N_mc_w
        perm = randperm(N_pop, n_sub);
        sub_s = sort(l_pop(perm));
        hit_w = hit_w + double(sub_s(k_wilks) >= l_pop_target);
        hit_r = hit_r + double(sub_s(k_raw_ecdf) >= l_pop_target);
    end
    cov_wilks = hit_w / N_mc_w;
    cov_raw   = hit_r / N_mc_w;
    assert(cov_guar >= 1.0 - delta_sub - 1e-12 && cov_wilks >= 1.0 - delta_sub, ...
        sprintf('Wilks coverage %.4f < %.4f!', cov_wilks, 1.0 - delta_sub));
    assert(cov_wilks > cov_raw + 0.20, ...
        sprintf('Wilks (%.4f) must strongly beat raw ECDF (%.4f)!', cov_wilks, cov_raw));
    q_hd = sel.harrell_davis_quantile(l_pop, 0.95);
    assert(q_hd >= l_pop(1) && q_hd <= l_pop(end), 'Harrell-Davis quantile out of range!');

    % 8.2 Burst-aware ranking identifies & rescues bursty UEs at identical 10% mean loss
    fl8 = cfg8.flow;
    l_eq   = [0.10; 0.10];
    v_iid  = fl8.K_pkt * 0.10 * 0.90;
    var_eq = [v_iid; 4.0 * v_iid]; % UE 1 is i.i.d., UE 2 has 4x CTMC burst variance
    [r_ba, disp_ba] = sel.burst_aware_repair_demand(l_eq, var_eq, fl8, true);
    assert(disp_ba(2) > 3.5 * disp_ba(1) && r_ba(2) > r_ba(1), ...
        'Burst-aware ranking failed to inflate demand for bursty UE at identical 10% mean loss!');

    % 8.3 EWMA (T_half=4s) eliminates 30s rectangular boxcar ghost plateau after burst ends
    dt_ep = 2.0; T_win_box = 30.0; n_box = round(T_win_box / dt_ep); % 15 epochs
    M_gh = 40;
    l_stream = [repmat(0.02, 1, 10), repmat(0.35, 1, 10), repmat(0.02, 1, 20)];
    l_ewma_hist = zeros(1, M_gh); l_box_hist = zeros(1, M_gh);
    lw_cur = 0.02; vw_cur = 0.0;
    for m = 1:M_gh
        [lw_cur, vw_cur] = sel.ewma_ue_stats(lw_cur, vw_cur, l_stream(m), [], fl8.K_pkt, dt_ep, 4.0);
        l_ewma_hist(m) = lw_cur;
        i0 = max(1, m - n_box + 1);
        l_box_hist(m) = mean(l_stream(i0:m));
    end
    % 10s (5 epochs) after burst ends at m=20 -> m=25
    assert(l_ewma_hist(25) < 0.08 && l_box_hist(25) > 0.20, ...
        sprintf('EWMA failed ghost elimination at +10s: ewma=%.3f vs boxcar=%.3f', l_ewma_hist(25), l_box_hist(25)));

    % 8.4 Causal interleaved pacing lowers Lemma 1 CTMC variance vs front-loaded [0, T_w]
    pac = uc.pacing_variance_and_latency(cfg8, 14, 0.005, 0.85, 0.20, 20e-3);
    assert(pac.var_interleaved < pac.var_frontloaded, ...
        sprintf('Interleaved var (%.3f) must be < front-loaded (%.3f)!', pac.var_interleaved, pac.var_frontloaded));

    % 8.5 Log-spaced layers sum exactly to R_max with excess < |B_{i,k}| & WMM AC_VI TXOP N_burst
    for L_req = [8, 16, 32, 64]
        ls = make_log_spaced_layers(64, L_req);
        assert(sum(ls) == 64 && all(diff(ls) >= 0) && numel(ls) == L_req, ...
            sprintf('Log-spaced layers invalid for L=%d!', L_req));
        C_ls = [0, cumsum(ls)];
        for rr = 1:64
            k_hit = find(C_ls >= rr, 1, 'first') - 1;
            assert((C_ls(k_hit + 1) - rr) < ls(k_hit), 'Quantization excess >= |B_{i,k}|!');
        end
    end
    tm_vi = wifi_ppdu_timings(cfg8, 1);
    cfg_be = default_system_config_v2('ArchetypeIndex', 4, 'wmm_mode', 'AC_BE');
    tm_be = wifi_ppdu_timings(cfg_be, 1);
    assert(tm_vi.N_burst_eff >= 1 && tm_vi.N_burst_eff == floor(tm_vi.N_burst_eff) && tm_vi.tau_mac_mc < tm_be.tau_mac_mc, ...
        'WMM AC_VI TXOP auto-N_burst / AC_BE comparison failed!');

    % 8.6 Downward hysteresis reduces FlowMod churn without delaying upward jumps + 20s vs 260s GMI
    st_hy = sel.init_conformal_state(0.05); st_nh = sel.init_conformal_state(0.05);
    c_hy = cfg8.ctrl; c_hy.downward_hyst_pkts = 1; c_hy.use_self_scaling = false; c_hy.beta_dec = 0.35;
    c_nh = c_hy;      c_nh.downward_hyst_pkts = 0;
    % Oscillating loss around boundary +/- 1 pkt, plus an upward emergency jump at step 12
    l_osc = [0.115, 0.105, 0.115, 0.105, 0.115, 0.105, 0.115, 0.105, 0.115, 0.105, 0.115, 0.35];
    k_hy_seq = zeros(1, numel(l_osc)); k_nh_seq = zeros(1, numel(l_osc));
    for m = 1:numel(l_osc)
        lv = repmat(l_osc(m), 20, 1); ev = repmat(fl8.eps_blk, 20, 1);
        [k_hy_seq(m), ~, st_hy] = sel.policy_a_v2_step(lv, ev, 10.0, st_hy, fl8, c_hy, fec, false);
        [k_nh_seq(m), ~, st_nh] = sel.policy_a_v2_step(lv, ev, 10.0, st_nh, fl8, c_nh, fec, false);
    end
    churn_hy = sum(diff(k_hy_seq(1:11)) ~= 0);
    churn_nh = sum(diff(k_nh_seq(1:11)) ~= 0);
    assert(churn_hy < churn_nh && k_hy_seq(12) == k_nh_seq(12), ...
        sprintf('Downward hysteresis churn=%d vs no-hyst=%d or delayed upward jump!', churn_hy, churn_nh));
    T_soft_depart = 20.0;
    gmi_speedup = cfg8.fb.igmp_gmi_legacy_s / T_soft_depart;
    assert(abs(gmi_speedup - 13.0) < 1e-9, '260s / 20s soft-state departure speedup must be 13x!');

    % 8.7 Jain's fairness & causal ADU delivery latency
    jfi_eq = uc.jain_fairness([10, 10, 10, 10]);
    jfi_un = uc.jain_fairness([40, 0, 0, 0]);
    assert(abs(jfi_eq - 1.0) < 1e-12 && abs(jfi_un - 0.25) < 1e-12, 'Jain fairness failed!');
    assert(pac.lat_clean_s == 0.0 && pac.lat_erased_bound_s <= 2.0 * fl8.T_w + 1e-12, ...
        'Causal ADU delivery latency bounds failed!');

    report.test8 = struct('cov_wilks', cov_wilks, 'cov_raw', cov_raw, ...
        'r_ba_burst', r_ba(2), 'r_ba_iid', r_ba(1), ...
        'ewma_at_10s', l_ewma_hist(25), 'boxcar_at_10s', l_box_hist(25), ...
        'var_interleaved', pac.var_interleaved, 'var_frontloaded', pac.var_frontloaded, ...
        'N_burst_vi', tm_vi.N_burst_eff, 'churn_hy', churn_hy, 'churn_nh', churn_nh, ...
        'gmi_speedup', gmi_speedup);
    if verbose
        fprintf('[Test 8/8] PASS: Wilks cov=%.3f>%.3f | Burst r=%d>%d | EWMA=%.3f<Box=%.3f | Var=%.2f<%.2f | N_vi=%d | Churn %d<%d | 13x GMI.\n', ...
            cov_wilks, cov_raw, r_ba(2), r_ba(1), l_ewma_hist(25), l_box_hist(25), ...
            pac.var_interleaved, pac.var_frontloaded, tm_vi.N_burst_eff, churn_hy, churn_nh);
        fprintf('ALL 8 VERSION 2 VALIDATION TESTS PASSED (100%%).\n');
    end
    report.all_passed = true;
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
