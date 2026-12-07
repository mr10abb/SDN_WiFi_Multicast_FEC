function report = validate_matlab_monte_carlo(cfg, verbose)
%VALIDATE_MATLAB_MONTE_CARLO Comprehensive analytical & continuous-time Monte Carlo test suite.
%
%   report = VALIDATE_MATLAB_MONTE_CARLO() runs all 5 formal verification suites
%   comparing every closed-form theorem, proposition, lemma, and bitmask compiler
%   in the MATLAB implementation against:
%     - Exact discrete enumeration / brute-force integer optimisation, and
%     - Independent continuous-time Markov chain (CTMC) timeline Monte Carlo
%       simulations of bursty packet erasures, closed-loop SDN control with
%       dead-zone outliers, and IEEE 802.11n A-MPDU carrier-sense / backoff /
%       RTS-CTS / subframe / Block-ACK frame exchanges.
%
%   report = VALIDATE_MATLAB_MONTE_CARLO(cfg, verbose) uses a custom cfg struct
%   and controls console printing (default verbose = true).
%
%   Throws an error (`assert`) immediately if any mathematical invariant fails,
%   making it suitable for automated CI / headless batch verification:
%       matlab -batch "validate_matlab_monte_carlo"
%
%   Toolbox Dependencies: NONE (uses base MATLAB `rand`, `-log(rand)` exponential
%   variates, `histcounts` binary-search interval lookup, `gammaln`, `uint64`).

    if nargin < 1 || isempty(cfg)
        cfg = default_system_config();
    end
    if nargin < 2 || isempty(verbose)
        verbose = true;
    end

    % Ensure deterministic reproducibility across all Monte Carlo runs
    rng(cfg.sim.rng_seed, 'twister');

    fec = raptorq_block_sizing();
    ch  = interference_erasure_model();
    sel = sdn_fec_selectors();
    sdn = sdn_tree_and_tcam();
    uc  = unicast_renewal_goodput();

    report = struct();
    report.all_passed = false;

    if verbose
        fprintf('=========================================================================\n');
        fprintf('  JOURNAL 1 MATLAB ANALYTICAL & CONTINUOUS-TIME MONTE CARLO VALIDATION\n');
        fprintf('=========================================================================\n');
    end

    % =========================================================================
    % SUITE 1: ASYMMETRIC FRAMING & PROPOSITION 1 STRICT UPPER BOUNDS (1,440 CASES)
    % =========================================================================
    if verbose
        fprintf('[Suite 1/5] Testing Asymmetric Framing & Proposition 1 Bounds (1,440 grids)...\n');
    end

    % 1a. Asymmetric -> Symmetric Vandermonde collapse identity
    test_flow = cfg.flow;
    test_flow.K_pkt = 20; test_flow.G_src = 4; test_flow.G_fec = 4;
    for r_chk = [0, 5, 14]
        p_asym = fec.block_fail_asym(r_chk, 0.18, 0.18, test_flow);
        p_sym  = fec.block_fail_sym(r_chk, 0.18, 20, 4, test_flow.kappa_fec, test_flow.beta_fec);
        assert(abs(p_asym - p_sym) < 1e-12, 'Asymmetric-to-symmetric collapse failed!');
    end

    % 1b. Decoupled asymmetric source/repair grouping (Archetype 1: G_src=2, G_fec=4)
    iot_flow = cfg.flow;
    iot_flow.K_pkt = 20; iot_flow.G_src = 2; iot_flow.G_fec = 4; iot_flow.eps_blk = 1e-4;
    r_iot = fec.min_repair_exact(0.12, 0.15, iot_flow);
    p_iot = fec.block_fail_asym(r_iot, 0.12, 0.15, iot_flow);
    assert(p_iot <= iot_flow.eps_blk, 'Asymmetric IoT repair sizing violated SLA!');

    % 1c. Exhaustive 1,440-point grid verification of r_i^* <= r_i^{KL} <= r_i^{Ch}
    K_grid   = [5, 10, 20, 35, 50, 100];
    G_grid   = [1, 2, 4, 7, 8, 12];
    l_grid   = [0.0, 0.01, 0.03, 0.05, 0.10, 0.20, 0.35, 0.50, 0.65, 0.75];
    eps_grid = [1e-2, 1e-3, 1e-4, 1e-5];
    R_cap    = 700;

    n_checked = 0;
    for ik = 1:numel(K_grid)
        kp = K_grid(ik);
        for ig = 1:numel(G_grid)
            gp = G_grid(ig);
            for ie = 1:numel(eps_grid)
                ep = eps_grid(ie);
                r_ex_vec = fec.min_repair_sym(l_grid, kp, gp, ep, R_cap, 1.0, 2.0);
                r_kl_vec = fec.kl_upper_bound(l_grid, kp, gp, ep, R_cap, 1.0, 2.0, 0.01);
                r_ch_vec = fec.chernoff_upper_bound(l_grid, kp, gp, ep, R_cap, 1.0, 2.0, 0.01);

                for il = 1:numel(l_grid)
                    if r_ex_vec(il) >= R_cap
                        continue;
                    end
                    assert(r_ex_vec(il) <= r_kl_vec(il) && r_kl_vec(il) <= r_ch_vec(il), ...
                        sprintf('Prop. 1 ordering violated at K=%d,G=%d,l=%.2f,eps=%g', ...
                        kp, gp, l_grid(il), ep));
                    p_at_ch = fec.block_fail_sym(r_ch_vec(il), l_grid(il), kp, gp, 1.0, 2.0);
                    assert(p_at_ch <= ep + 1e-15, 'Chernoff bound violated post-FEC SLA!');
                    n_checked = n_checked + 1;
                end
            end
        end
    end
    report.prop1_checked = n_checked;
    report.prop1_violations = 0;
    if verbose
        fprintf('  PASS: %d/%d configurations satisfied r* <= r_KL <= r_Ch with ZERO SLA violations.\n', ...
            n_checked, n_checked);
    end

    % =========================================================================
    % SUITE 2: LEMMA 1 CTMC BURST VARIANCE & PROPOSITION 2 CONFORMAL CONTROLLER
    % =========================================================================
    if verbose
        fprintf('[Suite 2/5] Testing Lemma 1 CTMC Burst Variance & Prop. 2 Conformal Loop...\n');
    end

    % 2a. Sweep inter-packet spacing dt_pkt across [0.8 ms .. 10 ms] vs continuous-time MC
    d_burst  = 0.30;
    T_cyc_b  = 10e-3;
    tau_pkt  = 500e-6;
    p0_b     = 0.01;
    p1_b     = 0.95;
    N_pkt_b  = 60;
    dt_sweep = [0.8e-3, 1.5e-3, 2.5e-3, 4.0e-3, 7.0e-3, 10.0e-3];

    [var_th_vec, var_iid_val, l_u_b] = ch.ctmc_block_variance( ...
        N_pkt_b, tau_pkt, dt_sweep, p0_b, p1_b, d_burst, T_cyc_b);

    % Generate a CTMC timeline guaranteed to exceed the longest block sweep (~860 s)
    [off_s, off_e, on_e] = generate_ctmc_timeline(120000, d_burst, T_cyc_b);
    var_mc_vec = zeros(size(dt_sweep));
    n_mc_blks  = 1400;

    for idt = 1:numel(dt_sweep)
        dt_cur = dt_sweep(idt);
        blk_span = max(0.08, N_pkt_b * dt_cur + 0.005);
        erased_counts = zeros(n_mc_blks, 1);
        for b = 1:n_mc_blks
            t0  = 0.05 + (b - 1) * blk_span;
            pts = t0 + (0:(N_pkt_b - 1)) .* dt_cur;
            ov  = check_intervals_overlap_ctmc(pts, tau_pkt, off_s, off_e, on_e);
            pr  = p0_b + (p1_b - p0_b) .* double(ov);
            erased_counts(b) = sum(rand(1, N_pkt_b) < pr);
        end
        var_mc_vec(idt) = var(erased_counts, 1);
    end

    rel_var_err = max(abs(var_mc_vec - var_th_vec) ./ var_th_vec);
    assert(rel_var_err < 0.09, sprintf('CTMC variance mismatch: max rel err = %.3f', rel_var_err));

    report.lemma1 = struct('dt_sweep_ms', dt_sweep * 1e3, 'var_theory', var_th_vec, ...
        'var_mc', var_mc_vec, 'var_iid', repmat(var_iid_val, size(dt_sweep)), ...
        'l_u', l_u_b, 'max_rel_err', rel_var_err);

    % 2b. Closed-loop 150-epoch simulation with non-stationary step d_int: 0.10 -> 0.30 -> 0.12
    %     and 5% dead-zone outliers (2 of 40 UEs at 95% loss), with feasible head-end pool R_max = 64
    M_ep       = 150;
    blks_ep    = 40;
    U_tot      = 40;
    U_norm     = 38;
    flow_cl    = cfg.flow;
    flow_cl.R_max = 64;
    flow_cl.layer_sizes = ones(1, 64);
    flow_cl.L_max = 64;
    flow_cl.C_layers = 0:64;

    ctrl_qc = cfg.ctrl; ctrl_qc.kappa_conf = 0.8; ctrl_qc.r_trim = 8;
    ctrl_ol = cfg.ctrl; ctrl_ol.kappa_conf = 0.0; % Pure open-loop pre-FEC ECDF

    d_profile = [repmat(0.10, 1, 45), repmat(0.30, 1, 60), repmat(0.12, 1, 45)];

    % Pre-generate 3 CTMC timelines (500 s each, > 2x max t_u0 + blks_ep*T_w)
    [off_s1, off_e1, on_e1] = generate_ctmc_timeline(50000, 0.10, T_cyc_b);
    [off_s2, off_e2, on_e2] = generate_ctmc_timeline(50000, 0.30, T_cyc_b);
    [off_s3, off_e3, on_e3] = generate_ctmc_timeline(50000, 0.12, T_cyc_b);

    delta_r_qc    = 0.0;
    delta_r_naive = 0.0; % Naive whole-cohort mean outer loop (broken by 5% outliers!)

    hist_k_qc     = zeros(1, M_ep);
    hist_k_ol     = zeros(1, M_ep);
    hist_k_naive  = zeros(1, M_ep);
    hist_k_safec  = zeros(1, M_ep);
    hist_e_qc     = zeros(1, M_ep);
    hist_e_ol     = zeros(1, M_ep);
    hist_dr_qc    = zeros(1, M_ep);

    % Initialize UE pre-FEC loss estimate
    l_init = ch.marginal_erasure(tau_pkt, p0_b, p1_b, 0, d_profile(1), T_cyc_b);
    l_hat_prev = [repmat(l_init, U_norm, 1); 0.95; 0.96];

    for m = 1:M_ep
        if m <= 45
            os = off_s1; oe = off_e1; ne = on_e1;
        elseif m <= 105
            os = off_s2; oe = off_e2; ne = on_e2;
        else
            os = off_s3; oe = off_e3; ne = on_e3;
        end

        % Select active layers under each policy at start of epoch m
        [l_q_cur, ~] = sel.protected_subcohort_stats(l_hat_prev, zeros(U_tot, 1), flow_cl.gamma);
        r_base_cur   = fec.min_repair_exact(l_q_cur, l_q_cur, flow_cl);

        k_qc    = min(flow_cl.R_max, max(0, r_base_cur + ceil(delta_r_qc)));
        k_ol    = min(flow_cl.R_max, max(0, r_base_cur));
        k_naive = min(flow_cl.R_max, max(0, r_base_cur + ceil(delta_r_naive)));
        k_safec = sel.safec_worst_ue_selector(l_hat_prev, flow_cl, 0, fec);

        hist_k_qc(m)    = k_qc;
        hist_k_ol(m)    = k_ol;
        hist_k_naive(m) = k_naive;
        hist_k_safec(m) = k_safec;
        hist_dr_qc(m)   = delta_r_qc;

        % Simulate bursty packet arrivals for the 38 normal UEs + 2 dead-zone outliers
        n_tot_qc = flow_cl.K_pkt + k_qc;
        n_tot_ol = flow_cl.K_pkt + k_ol;
        n_max_sim = max(n_tot_qc, n_tot_ol);
        dt_paced = flow_cl.T_w / n_max_sim;

        l_obs_epoch   = zeros(U_tot, 1);
        e_obs_qc      = zeros(U_tot, 1);
        e_obs_ol      = zeros(U_tot, 1);

        for u = 1:U_norm
            t_u0 = 0.2 + mod((m - 1) * U_norm + (u - 1), 900) * 0.25;
            pre_lost = 0;
            fail_qc  = 0;
            fail_ol  = 0;
            for w_blk = 1:blks_ep
                tb  = t_u0 + (w_blk - 1) * flow_cl.T_w;
                pts = tb + (0:(n_max_sim - 1)) .* dt_paced;
                ov  = check_intervals_overlap_ctmc(pts, tau_pkt, os, oe, ne);
                er  = rand(1, n_max_sim) < (p0_b + (p1_b - p0_b) .* double(ov));

                pre_lost = pre_lost + sum(er(1:flow_cl.K_pkt));

                m_arr_qc = n_tot_qc - sum(er(1:n_tot_qc));
                if rand() < fec.fail_kernel(flow_cl.G_src * (m_arr_qc - flow_cl.K_pkt), 1.0, 2.0)
                    fail_qc = fail_qc + 1;
                end

                m_arr_ol = n_tot_ol - sum(er(1:n_tot_ol));
                if rand() < fec.fail_kernel(flow_cl.G_src * (m_arr_ol - flow_cl.K_pkt), 1.0, 2.0)
                    fail_ol = fail_ol + 1;
                end
            end
            l_obs_epoch(u) = pre_lost / (blks_ep * flow_cl.K_pkt);
            e_obs_qc(u)    = fail_qc / blks_ep;
            e_obs_ol(u)    = fail_ol / blks_ep;
        end
        % 2 dead-zone outlier UEs (95%-96% loss -> 100% block failure)
        l_obs_epoch(U_norm + 1:U_tot) = [0.95; 0.96];
        e_obs_qc(U_norm + 1:U_tot)    = [1.0; 1.0];
        e_obs_ol(U_norm + 1:U_tot)    = [1.0; 1.0];

        % Update Policy A conformal state using protected gamma-subcohort (Eq. 16-17)
        [~, ~, delta_r_qc, ~, e_bar_g_qc] = sel.policy_a_quantile_conformal( ...
            l_obs_epoch, e_obs_qc, delta_r_qc, flow_cl, ctrl_qc, fec);
        [~, e_bar_g_ol] = sel.protected_subcohort_stats(l_obs_epoch, e_obs_ol, flow_cl.gamma);

        % Update Naive Whole-Cohort Mean comparator (includes the 2 dead-zone outliers!)
        e_whole_mean = mean(e_obs_qc);
        R_hi = flow_cl.R_max + ctrl_qc.kappa_conf * (1.0 - flow_cl.eps_blk) / flow_cl.eps_blk;
        delta_r_naive = min(R_hi, max(-ctrl_qc.r_trim, ...
            delta_r_naive + (ctrl_qc.kappa_conf / flow_cl.eps_blk) * (e_whole_mean - flow_cl.eps_blk)));

        hist_e_qc(m) = e_bar_g_qc;
        hist_e_ol(m) = e_bar_g_ol;
        l_hat_prev   = l_obs_epoch;
    end

    cum_e_qc  = cumsum(hist_e_qc) ./ (1:M_ep);
    bound_vec = sel.conformal_outage_bound(1:M_ep, flow_cl.eps_blk, flow_cl.R_max, ...
                    ctrl_qc.r_trim, ctrl_qc.kappa_conf);
    assert(cum_e_qc(end) <= bound_vec(end) + 1e-9, 'Proposition 2 finite-time conformal bound violated!');

    report.prop2 = struct('epochs', 1:M_ep, 'd_profile', d_profile, ...
        'k_qc', hist_k_qc, 'k_openloop', hist_k_ol, 'k_naive_mean', hist_k_naive, ...
        'k_safec', hist_k_safec, 'e_qc', hist_e_qc, 'e_openloop', hist_e_ol, ...
        'cum_e_qc', cum_e_qc, 'bound_vec', bound_vec, 'delta_r_qc', hist_dr_qc);

    if verbose
        fprintf('  PASS: Lemma 1 Variance max error = %.2f%% | Prop. 2 Cum. Outage %.5f <= Bound %.5f (Open-Loop=%.5f).\n', ...
            rel_var_err * 100, cum_e_qc(end), bound_vec(end), mean(hist_e_ol));
    end

    % =========================================================================
    % SUITE 3: PROPOSITION 3 EXACT MULTI-FLOW MCKP DP VS BRUTE FORCE (30 TRIALS)
    % =========================================================================
    if verbose
        fprintf('[Suite 3/5] Testing Proposition 3 Multi-Flow MCKP DP vs Exhaustive Search...\n');
    end
    S_dp  = 3;
    L_dp  = 12; % 13^3 = 2,197 combinations per trial -> fast exact brute-force verification!
    for tr = 1:30
        A_bud = randi([6, 24]);
        V_c   = cell(1, S_dp);
        C_c   = cell(1, S_dp);
        for s_i = 1:S_dp
            st_i = randi([1, 3]);
            li   = 0.08 + 0.35 * rand();
            wi   = 10.0 + 30.0 * rand();
            v_arr = zeros(1, L_dp + 1);
            c_arr = zeros(1, L_dp + 1);
            for k = 0:L_dp
                p_f = fec.block_fail_sym(k * st_i, li, 20, 4, 1.0, 2.0);
                v_arr(k + 1) = wi * (1.0 - p_f) - 0.15 * k * st_i;
                c_arr(k + 1) = k * st_i;
            end
            V_c{s_i} = v_arr;
            C_c{s_i} = c_arr;
        end
        [~, V_dp, used_c] = sel.policy_b_mckp_dp(V_c, C_c, A_bud, zeros(1, S_dp));
        assert(used_c <= A_bud, 'MCKP DP exceeded airtime budget!');

        % Exhaustive brute-force check across all (L_dp+1)^3 integer combinations
        best_bf = -1e18;
        for k1 = 0:L_dp
            for k2 = 0:L_dp
                for k3 = 0:L_dp
                    if C_c{1}(k1+1) + C_c{2}(k2+1) + C_c{3}(k3+1) <= A_bud
                        v_tot = V_c{1}(k1+1) + V_c{2}(k2+1) + V_c{3}(k3+1);
                        if v_tot > best_bf
                            best_bf = v_tot;
                        end
                    end
                end
            end
        end
        assert(abs(V_dp - best_bf) < 1e-9, 'MCKP DP differed from brute-force global optimum!');
    end
    report.prop3_trials_passed = 30;
    if verbose
        fprintf('  PASS: 30/30 randomised multi-flow trials matched global brute-force optimum identically.\n');
    end

    % =========================================================================
    % SUITE 4: PROPOSITION 4 W-BIT CIDR PREFIX COMPILER (W=32 IPv4 & W=16 L4)
    % =========================================================================
    if verbose
        fprintf('[Suite 4/5] Testing Proposition 4 W-Bit CIDR Rules (W=32 IPv4 & W=16 L4)...\n');
    end
    for W_test = [32, 16]
        if W_test == 32
            base_val = cfg.sdn.Lambda_base_32; % 10.254.1.0
        else
            base_val = cfg.sdn.Lambda_base_16; % 49152
        end
        for L_m = [16, 64, 128]
            for kap = 1:L_m
                rls = sdn.compile_aligned_prefixes(base_val, kap, L_m, W_test);
                expected_cnt = sum(dec2bin(kap) == '1');
                assert(numel(rls) == expected_cnt, 'Rule count differed from popcount(kappa)!');
                % Verify exact packet header matching across [base-1 .. base+L_m+1]
                for offset_chk = -1:(L_m + 1)
                    hdr = uint64(double(base_val) + offset_chk);
                    hit = false;
                    for h = 1:numel(rls)
                        if bitand(hdr, rls(h).mask) == rls(h).val
                            hit = true;
                            break;
                        end
                    end
                    should_hit = (offset_chk >= 0) && (offset_chk <= kap - 1);
                    assert(hit == should_hit, 'CIDR prefix bitmask matched wrong packet!');
                end
            end
        end
    end

    % Verify full 7-switch tree compilation & multi-branch packet forwarding
    k_aps_demo = [3, 11, 29, 5];
    tree_demo  = sdn.build_multicast_tree(cfg.topo, [1, 2, 3, 4], k_aps_demo);
    sw_tabs    = sdn.compile_switch_flow_table(cfg.topo, tree_demo, k_aps_demo, ...
                    cfg.sdn.Lambda_base_32, 64, 32);

    % Check ingress switch 1 (branches to sw_2 needing max(3,11)=11 and sw_3 needing max(29,5)=29)
    for layer_n = 1:64
        ports = sdn.verify_packet_forwarding(sw_tabs(1).fec_rules, cfg.sdn.Lambda_base_32, layer_n);
        exp_sw2 = (layer_n <= 11);
        exp_sw3 = (layer_n <= 29);
        assert(ismember('sw_2', ports) == exp_sw2 && ismember('sw_3', ports) == exp_sw3, ...
            sprintf('Switch 1 misrouted repair layer %d!', layer_n));
    end
    report.prop4_verified = true;
    if verbose
        fprintf('  PASS: Exhaustive W=32 IPv4 CIDR & W=16 L4 bitmasks verified across all thresholds & branches.\n');
    end

    % =========================================================================
    % SUITE 5: PROPOSITION 5 MARKOV RENEWAL-REWARD UNICAST GOODPUT VS TIMELINE MC
    % =========================================================================
    if verbose
        fprintf('[Suite 5/5] Testing Prop. 5 Zero-Calibration 802.11n Unicast vs Timeline MC...\n');
    end

    % 5a. Check modular feedback schema exact bit-widths & MTU fragmentation
    cfg_c1 = default_system_config('FeedbackSchema', 'compact_udp');
    tm_c1  = wifi_ppdu_timings(cfg_c1, 1);
    assert(tm_c1.S_fb_bits == 160 && tm_c1.N_frag_fb == 1, 'Compact UDP schema should be 160 bits!');

    cfg_c2 = default_system_config('FeedbackSchema', 'consolidated');
    tm_c2  = wifi_ppdu_timings(cfg_c2, 4);
    assert(tm_c2.S_fb_bits == 320 && tm_c2.N_frag_fb == 1, 'Consolidated S=4 schema should be 320 bits!');

    cfg_c4 = default_system_config('FeedbackSchema', 'extended');
    tm_c4  = wifi_ppdu_timings(cfg_c4, 8); % Large multi-flow extended report -> check fragmentation
    assert(tm_c4.N_frag_fb == ceil(tm_c4.S_fb_bits / cfg_c4.fb.S_mtu_fb), 'MTU fragmentation mismatch!');

    % 5b. Continuous-time 802.11n A-MPDU timeline Monte Carlo across chi_CCA in {0,1} & d_int sweep
    d_mc_pts = [0.0, 0.10, 0.25, 0.40, 0.55];
    mc_grid  = struct();
    mc_grid.d_pts           = d_mc_pts;
    mc_grid.R_eff_th_cca0   = zeros(size(d_mc_pts));
    mc_grid.R_eff_mc_cca0   = zeros(size(d_mc_pts));
    mc_grid.BW_wall_th_cca0 = zeros(size(d_mc_pts));
    mc_grid.BW_wall_mc_cca0 = zeros(size(d_mc_pts));
    mc_grid.R_eff_th_cca1   = zeros(size(d_mc_pts));
    mc_grid.R_eff_mc_cca1   = zeros(size(d_mc_pts));
    mc_grid.BW_wall_th_cca1 = zeros(size(d_mc_pts));
    mc_grid.BW_wall_mc_cca1 = zeros(size(d_mc_pts));

    max_uc_err = 0.0;
    for icca = 1:2
        chi_mode = icca - 1; % 0 then 1
        for id = 1:numel(d_mc_pts)
            di = d_mc_pts(id);
            th = uc.markov_unicast_rate(cfg, di, chi_mode);

            % Verify Eq. (39) == Eq. (40) closed-form reduction when chi_CCA == 1 or d_int == 0
            if chi_mode == 1 || di == 0.0
                assert(abs(th.R_eff_bps - th.R_eff_closed_bps) / th.R_eff_bps < 1e-12, ...
                    'Eq. (39) Markov and Eq. (40) closed-form formulas diverged under CCA=1!');
            end

            [r_eff_sim, bw_wall_sim] = simulate_ctmc_unicast_timeline(cfg, di, chi_mode);
            err_r = abs(th.R_eff_bps    - r_eff_sim)   / r_eff_sim;
            err_w = abs(th.BW_no_mc_bps - bw_wall_sim) / bw_wall_sim;
            max_uc_err = max([max_uc_err, err_r, err_w]);

            if verbose
                fprintf('    chi_CCA=%d, d_int=%.2f: R_eff Theory=%5.2f vs MC=%5.2f Mbps (err=%.2f%%) | Wall=%5.2f vs %5.2f Mbps\n', ...
                    chi_mode, di, th.R_eff_bps/1e6, r_eff_sim/1e6, err_r*100, th.BW_no_mc_bps/1e6, bw_wall_sim/1e6);
            end
            assert(err_r < 0.022 && err_w < 0.022, ...
                sprintf('Unicast goodput MC error exceeded 2.2%% at CCA=%d, d=%.2f', chi_mode, di));

            if chi_mode == 0
                mc_grid.R_eff_th_cca0(id)   = th.R_eff_bps;
                mc_grid.R_eff_mc_cca0(id)   = r_eff_sim;
                mc_grid.BW_wall_th_cca0(id) = th.BW_no_mc_bps;
                mc_grid.BW_wall_mc_cca0(id) = bw_wall_sim;
            else
                mc_grid.R_eff_th_cca1(id)   = th.R_eff_bps;
                mc_grid.R_eff_mc_cca1(id)   = r_eff_sim;
                mc_grid.BW_wall_th_cca1(id) = th.BW_no_mc_bps;
                mc_grid.BW_wall_mc_cca1(id) = bw_wall_sim;
            end
        end
    end

    report.prop5 = mc_grid;
    report.prop5.max_rel_err = max_uc_err;
    report.all_passed = true;

    if verbose
        fprintf('  PASS: Prop. 5 Unicast Goodput matched Timeline Monte Carlo within max %.2f%% error (C_cal = 0).\n', ...
            max_uc_err * 100);
        fprintf('=========================================================================\n');
        fprintf('  ALL 5 MATLAB VERIFICATION SUITES PASSED (100%%).\n');
        fprintf('=========================================================================\n');
    end
end

% =============================================================================
% FAST TOOLBOX-FREE CONTINUOUS-TIME CTMC TIMELINE HELPERS
% =============================================================================
function [off_s, off_e, on_e] = generate_ctmc_timeline(n_cycles, d_int, T_cyc)
    %GENERATE_CTMC_TIMELINE Toolbox-free alternating exponential OFF/ON intervals.
    if d_int <= 0.0
        off_s = 0.0;
        off_e = 1e6;
        on_e  = 1e6;
        return;
    end
    T_on  = d_int * T_cyc;
    T_off = (1.0 - d_int) * T_cyc;

    % Inverse-transform exponential sampling: Exp(mean) = -mean * log(U)
    offs = -T_off .* log(max(1e-15, rand(n_cycles, 1)));
    ons  = -T_on  .* log(max(1e-15, rand(n_cycles, 1)));

    cyc_dur = offs + ons;
    on_e    = cumsum(cyc_dur);
    off_s   = [0.0; on_e(1:end-1)];
    off_e   = off_s + offs;
end

function ov = check_intervals_overlap_ctmc(t_starts, dur, off_s, off_e, on_e)
    %CHECK_INTERVALS_OVERLAP_CTMC Vectorised O(N log M) interval overlap lookup via discretize.
    %   An interval [t, t+dur] is completely clean iff it lies inside a single OFF window.
    n_cyc = numel(on_e);
    edges = [0.0; on_e(:)];
    bins  = discretize(t_starts, edges); % bin k means edges(k) <= t < edges(k+1) = on_e(k)
    ov    = true(size(t_starts));
    valid = ~isnan(bins) & (bins >= 1) & (bins <= n_cyc);
    if any(valid)
        idx = bins(valid);
        t_v = t_starts(valid);
        clean = (t_v >= off_s(idx).') & ((t_v + dur) <= off_e(idx).');
        ov(valid) = ~clean;
    end
end

function [r_eff_mc, bw_wall_mc] = simulate_ctmc_unicast_timeline(cfg, d_int, chi_CCA)
    %SIMULATE_CTMC_UNICAST_TIMELINE Event-driven continuous-time IEEE 802.11n A-MPDU simulator.
    w  = cfg.wifi;
    tm = wifi_ppdu_timings(cfg, 1);
    B  = max(1, round(w.B_ampdu));

    if d_int <= 0.0
        n_cyc = 1;
        off_s = 0.0; off_e = 100.0; on_e = 100.0;
        t_max = 20.0; % 20 seconds of continuous saturated 802.11n exchanges
    else
        n_cyc = 9000;
        [off_s, off_e, on_e] = generate_ctmc_timeline(n_cyc, d_int, cfg.int.T_cyc);
        t_max = min(75.0, on_e(end) - 0.25); % ~7,500 CTMC cycles so empirical duty cycle variance < 0.7%
    end

    sigma     = w.sigma;
    sifs      = w.tau_SIFS;
    difs      = w.tau_DIFS;
    t_rts     = tm.tau_RTS;
    t_cts     = tm.tau_CTS;
    t_pre     = tm.tau_pre_uc;
    t_data    = tm.tau_data;
    t_sub     = tm.tau_sub;
    t_resp    = tm.tau_resp;
    t_fail_hs = tm.tau_fail_hs;
    N_ret     = w.N_retry;

    e_c0 = w.e_ctrl_clean; e_c1 = w.e_ctrl_int;
    e_u0 = w.e_uc_clean;   e_u1 = w.e_uc_int;

    t_clock  = 0.02;
    t_start0 = t_clock;
    off_used = 0.0;
    bits_del = 0.0;
    stage    = 0;
    cur_idx  = 1; % Monotonic pointer into CTMC cycle arrays (O(1) amortised lookup!)

    % Inline pointer advance helper: find smallest cur_idx >= 1 with on_e(cur_idx) > t
    function idx = locate_cycle(t_val, start_hint)
        idx = start_hint;
        while idx <= n_cyc && on_e(idx) <= t_val
            idx = idx + 1;
        end
    end

    function is_ov = seg_overlaps(t0, dur, hint_idx)
        ix = locate_cycle(t0, hint_idx);
        if ix > n_cyc
            is_ov = false;
        else
            is_ov = ~((t0 >= off_s(ix)) && ((t0 + dur) <= off_e(ix)));
        end
    end

    function t_off_acc = accum_off_time(ta, tb, hint_idx)
        if chi_CCA == 0 || d_int <= 0.0
            t_off_acc = tb - ta;
            return;
        end
        ix = locate_cycle(ta, hint_idx);
        t_off_acc = 0.0;
        while ix <= n_cyc && off_s(ix) < tb
            lo = max(ta, off_s(ix));
            hi = min(tb, off_e(ix));
            if hi > lo
                t_off_acc = t_off_acc + (hi - lo);
            end
            if on_e(ix) >= tb
                break;
            end
            ix = ix + 1;
        end
    end

    while t_clock < t_max
        cur_idx = locate_cycle(t_clock, cur_idx);
        if cur_idx > n_cyc
            break;
        end
        cw = min((w.CW_min + 1) * (2^stage) - 1, w.CW_max);
        bo = floor((cw + 1) * rand());

        if chi_CCA == 0 || d_int <= 0.0
            t_tx = t_clock + difs + bo * sigma;
            off_used = off_used + difs + bo * sigma;
        else
            % Carrier-sensed uninterrupted DIFS wait + slot-by-slot backoff freezing
            tc = t_clock;
            ix = cur_idx;
            % 1. Wait uninterrupted DIFS in OFF
            while tc < t_max && ix <= n_cyc
                ix = locate_cycle(tc, ix);
                if ix > n_cyc, tc = t_max; break; end
                if tc >= off_e(ix)
                    tc = on_e(ix);
                    continue;
                end
                if tc + difs <= off_e(ix)
                    tc = tc + difs;
                    off_used = off_used + difs;
                    break;
                else
                    off_used = off_used + (off_e(ix) - tc);
                    tc = on_e(ix);
                end
            end

            % 2. Count down `rem` backoff slots, resetting DIFS whenever interrupted by ON
            rem_slots = bo;
            while rem_slots > 0 && tc < t_max && ix <= n_cyc
                ix = locate_cycle(tc, ix);
                if ix > n_cyc, tc = t_max; break; end
                if tc >= off_e(ix)
                    tc = on_e(ix);
                    % Post-busy DIFS deferral before resuming frozen backoff counter
                    while tc < t_max && ix <= n_cyc
                        ix = locate_cycle(tc, ix);
                        if ix > n_cyc, tc = t_max; break; end
                        if tc >= off_e(ix), tc = on_e(ix); continue; end
                        if tc + difs <= off_e(ix)
                            tc = tc + difs;
                            off_used = off_used + difs;
                            break;
                        else
                            off_used = off_used + (off_e(ix) - tc);
                            tc = on_e(ix);
                        end
                    end
                    continue;
                end
                avail = off_e(ix) - tc;
                can_do = floor(avail / sigma);
                if can_do >= rem_slots
                    tc = tc + rem_slots * sigma;
                    off_used = off_used + rem_slots * sigma;
                    rem_slots = 0;
                else
                    if can_do > 0
                        tc = tc + can_do * sigma;
                        off_used = off_used + can_do * sigma;
                        rem_slots = rem_slots - can_do;
                    end
                    % Interrupted mid-slot by ON transition!
                    off_used = off_used + (off_e(ix) - tc);
                    tc = on_e(ix);
                end
            end
            t_tx    = tc;
            cur_idx = ix;
        end

        if t_tx >= t_max
            break;
        end
        cur_idx = locate_cycle(t_tx, cur_idx);

        % 3. RTS / CTS Handshake (if chi_RTS == 1)
        if w.chi_RTS == 1
            if seg_overlaps(t_tx, t_rts, cur_idx), p_rts = e_c1; else, p_rts = e_c0; end
            rts_fail = (rand() < p_rts);
            cts_s    = t_tx + t_rts + sifs;
            if ~rts_fail
                if seg_overlaps(cts_s, t_cts, cur_idx), p_cts = e_c1; else, p_cts = e_c0; end
                cts_fail = (rand() < p_cts);
            else
                cts_fail = true;
            end
            if rts_fail || cts_fail
                t_end    = t_tx + t_fail_hs;
                off_used = off_used + accum_off_time(t_tx, t_end, cur_idx);
                t_clock  = t_end;
                if stage >= N_ret, stage = 0; else, stage = stage + 1; end
                continue;
            end
            data_s = cts_s + t_cts + sifs;
        else
            data_s = t_tx;
        end

        % 4. HT Data Preamble + B A-MPDU Subframes + Block ACK
        if seg_overlaps(data_s, t_pre, cur_idx), p_pre = e_c1; else, p_pre = e_c0; end
        pre_fail = (rand() < p_pre);

        resp_s = data_s + t_data + sifs;
        if seg_overlaps(resp_s, t_resp, cur_idx), p_ba = e_c1; else, p_ba = e_c0; end
        ba_fail = (rand() < p_ba);

        good_subs = 0;
        if ~pre_fail
            for bi = 0:(B - 1)
                sb_s = data_s + t_pre + bi * t_sub;
                if seg_overlaps(sb_s, t_sub, cur_idx), p_sb = e_u1; else, p_sb = e_u0; end
                if rand() >= p_sb
                    good_subs = good_subs + 1;
                end
            end
        end

        t_end    = resp_s + t_resp;
        off_used = off_used + accum_off_time(t_tx, t_end, cur_idx);
        t_clock  = t_end;

        if (~pre_fail) && (~ba_fail) && (good_subs > 0)
            bits_del = bits_del + good_subs * w.S_uc;
            stage    = 0;
        else
            if stage >= N_ret, stage = 0; else, stage = stage + 1; end
        end
    end

    r_eff_mc   = bits_del / off_used;
    bw_wall_mc = bits_del / (t_clock - t_start0);
end
