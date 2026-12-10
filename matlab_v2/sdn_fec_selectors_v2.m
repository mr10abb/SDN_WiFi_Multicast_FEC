function sel = sdn_fec_selectors_v2()
%SDN_FEC_SELECTORS_V2 v2 Control-plane AL-FEC selectors: Guarded Conformal Decay & CG-QC.
%
%   sel = SDN_FEC_SELECTORS_V2() returns function handles extending v1 with:
%     sel.init_conformal_state(l_init)
%     sel.policy_a_v2_step(l_hat, e_hat, mean_delta_sym, state, flow, ctrl, fec, aw_freeze)
%     sel.policy_cg_qc_selector(l_hat_cell, e_hat_cell, mean_dsym_cell, states_cell, flows, cfg_domain, fec, ctrl)
%     sel.cg_qc_update_states(l_hat_cell, e_hat_cell, mean_dsym_cell, states_cell, k_cg, k_qc, flows, ctrl, fec)
%
%   All v1 handles are preserved for direct v1 vs. v2 benchmarking:
%     sel.protected_subcohort_stats, sel.policy_a_quantile_conformal,
%     sel.conformal_outage_bound, sel.policy_b_mckp_dp,
%     sel.upper_concave_hull, sel.greedy_hull_baseline, sel.safec_worst_ue_selector.
%
%   Toolbox Dependencies: NONE.

    sel = struct();
    % v1 selectors & helpers
    sel.protected_subcohort_stats  = @protected_subcohort_stats;
    sel.policy_a_quantile_conformal= @policy_a_quantile_conformal;
    sel.conformal_outage_bound     = @conformal_outage_upper_bound;
    sel.policy_b_mckp_dp           = @solve_mckp_exact_dp;
    sel.upper_concave_hull         = @andrew_upper_concave_hull;
    sel.greedy_hull_baseline       = @greedy_single_chord_hull;
    sel.safec_worst_ue_selector    = @safec_worst_ue_selector;

    % v2 selectors & state management
    sel.init_conformal_state        = @init_conformal_state;
    sel.policy_a_v2_step            = @policy_a_v2_step;
    sel.policy_cg_qc_selector       = @policy_cg_qc_selector;
    sel.cg_qc_update_states         = @cg_qc_update_states;
    sel.et_telemetry_debias_sim     = @et_telemetry_debias_sim;

    % v2 Q1 refinements
    sel.ewma_ue_stats               = @ewma_ue_stats;
    sel.wilks_conformal_order_index = @wilks_conformal_order_index;
    sel.harrell_davis_quantile      = @harrell_davis_quantile;
    sel.burst_aware_repair_demand   = @burst_aware_repair_demand;
end

% =============================================================================
% 1. PROTECTED \gamma_i-SUBCOHORT RANKING & POOLED POST-FEC LOSS (Eq. 16)
% =============================================================================
function [l_quantile, e_bar_gamma, prot_idx] = protected_subcohort_stats(l_hat, e_hat, gamma)
    l_col = l_hat(:);
    e_col = e_hat(:);
    U     = numel(l_col);
    if U == 0
        l_quantile  = 0.0;
        e_bar_gamma = 0.0;
        prot_idx    = [];
        return;
    end
    [~, order]  = sortrows([l_col, e_col], [1, 2]);
    N_gamma     = max(1, min(U, ceil(gamma * U)));
    prot_idx    = order(1:N_gamma);
    l_quantile  = l_col(order(N_gamma));
    e_bar_gamma = mean(e_col(prot_idx));
end

% =============================================================================
% 2. v1 POLICY A (KEPT FOR DIRECT v1 vs. v2 HEAD-TO-HEAD BENCHMARKING)
% =============================================================================
function [k_sel, r_req, delta_r_next, l_q, e_bar_g] = policy_a_quantile_conformal( ...
        l_hat, e_hat, delta_r_cur, flow, ctrl, fec)
    [l_q, e_bar_g] = protected_subcohort_stats(l_hat, e_hat, flow.gamma);

    r_base = fec.min_repair_exact(l_q, l_q, flow);
    r_req  = min(flow.R_max, max(0, r_base + ceil(delta_r_cur)));

    C_vec = flow.C_layers;
    k_sel = flow.L_max;
    for k = ctrl.k_min:flow.L_max
        if C_vec(k + 1) >= r_req
            k_sel = k;
            break;
        end
    end

    if ctrl.kappa_conf > 0
        R_hi = flow.R_max + ctrl.kappa_conf * (1.0 - flow.eps_blk) / flow.eps_blk;
        step = (ctrl.kappa_conf / flow.eps_blk) * (e_bar_g - flow.eps_blk);
        delta_r_next = min(R_hi, max(-ctrl.r_trim, delta_r_cur + step));
    else
        delta_r_next = delta_r_cur;
    end
end

% =============================================================================
% 3. v2 CONFORMAL STATE & POLICY A v2 (STEP 1a CHANGE-POINT + STEP 1b DECAY)
% =============================================================================
function state = init_conformal_state(l_init)
    %INIT_CONFORMAL_STATE Create v2 conformal tracking state (delta_r, l_peak, z_clean, k_prev).
    if nargin < 1 || isempty(l_init)
        l_init = 0.0;
    end
    state = struct('delta_r', 0.0, 'l_peak', double(l_init), 'z_clean', 0, 'k_prev', []);
end

function [k_sel, r_req, state_next, l_q, e_bar_g] = policy_a_v2_step( ...
        l_hat, e_hat, mean_delta_sym, state, flow, ctrl, fec, aw_freeze)
    %POLICY_A_V2_STEP v2 Conformal update with change-point contraction, guarded decay & anti-windup.
    %   Setting ctrl.beta_dec = 0, ctrl.Delta_l_cp = Inf, aw_freeze = false recovers v1 identically.
    if nargin < 8 || isempty(aw_freeze)
        aw_freeze = false;
    end

    [l_q, e_bar_g] = protected_subcohort_stats(l_hat, e_hat, flow.gamma);

    % Current epoch layer selection (identical mapping to v1 for given state.delta_r)
    v1_compat = (ctrl.beta_dec == 0.0) && isinf(ctrl.Delta_l_cp);
    r_base = fec.min_repair_exact(l_q, l_q, flow);
    r_req  = min(flow.R_max, max(0, r_base + ceil(state.delta_r)));

    C_vec = flow.C_layers;
    k_sel = flow.L_max;
    for k = ctrl.k_min:flow.L_max
        if C_vec(k + 1) >= r_req
            k_sel = k;
            break;
        end
    end

    if ~v1_compat && isfield(ctrl, 'downward_hyst_pkts') && ctrl.downward_hyst_pkts > 0 ...
            && isfield(state, 'k_prev') && ~isempty(state.k_prev)
        k_prev = min(flow.L_max, max(ctrl.k_min, state.k_prev));
        if k_sel < k_prev
            r_drop = C_vec(k_prev + 1) - C_vec(k_sel + 1);
            if r_drop <= ctrl.downward_hyst_pkts
                k_sel = k_prev;
            end
        end
    end

    % Resolve self-scaling vs explicit conformal parameters
    l_peak_cur = max(state.l_peak, l_q);
    if isfield(ctrl, 'use_self_scaling') && ctrl.use_self_scaling && isfield(ctrl, 'derive_self_scaling')
        ss           = ctrl.derive_self_scaling(flow, ctrl);
        kappa_eff    = ss.kappa_conf_star;
        dl_cp_eff    = ss.Delta_l_cp_star(l_peak_cur);
        dr_surp_eff  = ss.Delta_r_surp_star(l_q, k_sel);
        m_hold_eff   = ss.M_hold;
        beta_dec_eff = ss.beta_dec;
    else
        kappa_eff    = ctrl.kappa_conf;
        dl_cp_eff    = ctrl.Delta_l_cp;
        dr_surp_eff  = ctrl.Delta_r_surp;
        m_hold_eff   = ctrl.M_hold;
        beta_dec_eff = ctrl.beta_dec;
    end

    % Step 1a: Change-point contraction when protected loss drops >= dl_cp_eff
    if ~isinf(dl_cp_eff) && ((l_peak_cur - l_q) >= dl_cp_eff)
        r_pk        = fec.min_repair_exact(l_peak_cur, l_peak_cur, flow);
        scale_cp    = r_base / (r_pk + 1.0);
        dr_tilde    = max(0.0, state.delta_r) * scale_cp - max(0.0, -state.delta_r);
        l_peak_next = l_q;
        z_base      = 0;
    else
        dr_tilde    = state.delta_r;
        l_peak_next = l_peak_cur;
        z_base      = state.z_clean;
    end

    % Step 1b: Guarded clean-streak + symbol-surplus geometric decay & anti-windup freeze
    R_hi = flow.R_max + kappa_eff * (1.0 - flow.eps_blk) / flow.eps_blk;
    step = (kappa_eff / flow.eps_blk) * (e_bar_g - flow.eps_blk);

    if aw_freeze
        % Congestion-throttled freeze: prevent positive delta_r windup, reset clean streak
        dr_next = dr_tilde;
        z_next  = 0;
    else
        if e_bar_g <= 0.0
            z_next = z_base + 1;
        else
            z_next = 0;
        end

        if isempty(mean_delta_sym) || isnan(mean_delta_sym)
            has_surp = false;
        else
            has_surp = (mean_delta_sym >= dr_surp_eff);
        end

        chi_dec    = double((e_bar_g <= 0.0) && (z_next >= m_hold_eff) && has_surp);
        dr_decayed = (1.0 - chi_dec * beta_dec_eff) * max(0.0, dr_tilde) - max(0.0, -dr_tilde);

        if kappa_eff > 0
            dr_next = min(R_hi, max(-ctrl.r_trim, dr_decayed + step));
        else
            dr_next = dr_decayed;
        end
    end

    state_next = struct('delta_r', dr_next, 'l_peak', l_peak_next, 'z_clean', z_next, 'k_prev', k_sel);
end

% =============================================================================
% 4. v2 UNIFIED CONGESTION-GUARDED QUANTILE-CONFORMAL SELECTOR (CG-QC)
% =============================================================================
function [k_cg, info] = policy_cg_qc_selector( ...
        l_hat_cell, e_hat_cell, mean_dsym_cell, states_cell, flows, cfg_domain, fec, ctrl)
    %POLICY_CG_QC_SELECTOR Unified Congestion-Guarded Quantile-Conformal Selector (Prop. 3-v2).
    %   - Collapses identically to Policy A v2 when sum rho_p(k_qc(p)) <= rho_bar_mc.
    %   - Under congestion, solves SLA-capped (k <= k_qc) MCKP DP over protected-subcohort
    %     expected block delivery Psi_bar^{(gamma_p)}(k) and sets aw_freeze_vec.
    P = numel(flows);
    ch = interference_erasure_model();

    if nargin < 8 || isempty(ctrl)
        ctrl = cfg_domain.ctrl;
    end

    % Compute contention-domain safe multicast airtime budget rho_bar_mc
    if isfield(cfg_domain, 'rho_bar_mc') && ~isempty(cfg_domain.rho_bar_mc)
        rho_bar_mc = cfg_domain.rho_bar_mc;
        rho_int    = 0.0;
        rho_admin  = 0.0;
        rho_fb     = 0.0;
        d_int      = cfg_domain.int.d_int;
        T_cyc      = cfg_domain.int.T_cyc;
        chi_CCA    = cfg_domain.int.chi_CCA;
        N_mc_aps   = cfg_domain.sim.N_mc_aps_cs;
        cfg_base   = cfg_domain;
    else
        if isfield(cfg_domain, 'cfg')
            cfg_base = cfg_domain.cfg;
        else
            cfg_base = cfg_domain;
        end
        if isfield(cfg_domain, 'U_reporting')
            U_rep = cfg_domain.U_reporting;
        else
            U_rep = cfg_base.sim.U_per_ap;
        end
        if isfield(cfg_domain, 'S_rep_per_ue')
            S_rep = cfg_domain.S_rep_per_ue;
        else
            S_rep = P;
        end
        uc = unicast_renewal_goodput_v2();
        bgt0 = uc.airtime_budget(cfg_base, zeros(1, P), flows, U_rep, S_rep);
        rho_int   = bgt0.rho_int;
        rho_admin = bgt0.rho_admin;
        rho_fb    = bgt0.rho_fb_sdn;
        rho_avail = max(0.0, 1.0 - rho_int - rho_admin - rho_fb);
        if isfield(ctrl, 'rho_uc_min_D')
            rho_uc_min = ctrl.rho_uc_min_D;
        else
            rho_uc_min = 0.0;
        end
        rho_bar_mc = max(0.0, min(ctrl.rho_max_D, (1.0 - ctrl.mu_guard_D) * rho_avail - rho_uc_min));
        d_int    = cfg_base.int.d_int;
        T_cyc    = cfg_base.int.T_cyc;
        chi_CCA  = cfg_base.int.chi_CCA;
        N_mc_aps = cfg_base.sim.N_mc_aps_cs;
    end

    % Step 1: Per-pair unconstrained Policy A v2 target k_qc(p) & airtime table
    k_qc        = zeros(1, P);
    l_q_vec     = zeros(1, P);
    e_bar_vec   = zeros(1, P);
    eps_blk_vec = zeros(1, P);
    k_min_vec   = repmat(ctrl.k_min, 1, P);
    prot_cells  = cell(1, P);
    rho_cells   = cell(1, P);
    rho_qc_sum  = 0.0;

    for p = 1:P
        fl_p = flows(p);
        [lq, eb, pidx] = protected_subcohort_stats(l_hat_cell{p}, e_hat_cell{p}, fl_p.gamma);
        l_q_vec(p)     = lq;
        e_bar_vec(p)   = eb;
        eps_blk_vec(p) = fl_p.eps_blk;
        prot_cells{p}  = pidx;

        r_base = fec.min_repair_exact(lq, lq, fl_p);
        r_req  = min(fl_p.R_max, max(0, r_base + ceil(states_cell{p}.delta_r)));
        k_sel_p = fl_p.L_max;
        for k = ctrl.k_min:fl_p.L_max
            if fl_p.C_layers(k + 1) >= r_req
                k_sel_p = k;
                break;
            end
        end
        k_qc(p) = k_sel_p;

        cfg_p = cfg_base;
        cfg_p.flow = fl_p;
        tm_p = wifi_ppdu_timings(cfg_p, P);
        tau_src_eff = ch.eff_deduction(tm_p.tau_src + tm_p.tau_mac_mc, chi_CCA, d_int, T_cyc);
        tau_fec_eff = ch.eff_deduction(tm_p.tau_fec + tm_p.tau_mac_mc, chi_CCA, d_int, T_cyc);
        k_arr = 0:k_sel_p;
        rho_arr = N_mc_aps * (fl_p.K_pkt * tau_src_eff + fl_p.C_layers(k_arr + 1) * tau_fec_eff) / fl_p.T_w;
        rho_cells{p} = rho_arr;
        rho_qc_sum   = rho_qc_sum + rho_arr(end);
    end

    % Step 2: Uncongested exact collapse vs. Congested SLA-capped MCKP DP
    A_max = max(0, floor(rho_bar_mc / ctrl.delta_rho));
    cost_cell = cell(1, P);
    for p = 1:P
        cost_cell{p} = ceil(rho_cells{p} ./ ctrl.delta_rho);
    end

    if rho_qc_sum <= rho_bar_mc + 1e-12
        k_cg          = k_qc;
        is_congested  = false;
        aw_freeze_vec = false(1, P);
    else
        is_congested = true;
        V_cell = cell(1, P);
        for p = 1:P
            fl_p   = flows(p);
            kp_max = k_qc(p);
            l_col  = l_hat_cell{p}(:);
            pidx   = prot_cells{p};
            if numel(pidx) > 5
                q_idx = unique(round(linspace(1, numel(pidx), 5)));
                l_samp = l_col(pidx(q_idx));
            else
                l_samp = l_col(pidx);
            end
            if isfield(fl_p, 'w_prio')
                w_p = fl_p.w_prio;
            else
                w_p = 1.0;
            end
            is_sym = (fl_p.G_src == fl_p.G_fec);
            v_arr  = zeros(1, kp_max + 1);
            for k = 0:kp_max
                c_k = fl_p.C_layers(k + 1);
                pf_acc = 0.0;
                for iu = 1:numel(l_samp)
                    lu = l_samp(iu);
                    if is_sym
                        pf_acc = pf_acc + fec.block_fail_sym(c_k, lu, fl_p.K_pkt, fl_p.G_src, fl_p.kappa_fec, fl_p.beta_fec);
                    else
                        pf_acc = pf_acc + fec.block_fail_asym(c_k, lu, lu, fl_p);
                    end
                end
                psi_bar = 1.0 - pf_acc / max(1, numel(l_samp));
                v_arr(k + 1) = w_p * psi_bar - 1e-6 * k;
            end
            V_cell{p} = v_arr;
        end
        [k_cg, ~, ~] = solve_mckp_exact_dp(V_cell, cost_cell, A_max, k_min_vec);
        aw_freeze_vec = (k_cg < k_qc) & (e_bar_vec > eps_blk_vec);
    end

    v1_compat = (ctrl.beta_dec == 0.0) && isinf(ctrl.Delta_l_cp);
    if ~v1_compat && isfield(ctrl, 'downward_hyst_pkts') && ctrl.downward_hyst_pkts > 0
        for p = 1:P
            if isfield(states_cell{p}, 'k_prev') && ~isempty(states_cell{p}.k_prev)
                k_prev_p = min(flows(p).L_max, max(ctrl.k_min, states_cell{p}.k_prev));
                if k_cg(p) < k_prev_p
                    r_drop = flows(p).C_layers(k_prev_p + 1) - flows(p).C_layers(k_cg(p) + 1);
                    if r_drop <= ctrl.downward_hyst_pkts
                        % Respect airtime budget when holding previous layer
                        if rho_cells{p}(k_prev_p + 1) - rho_cells{p}(k_cg(p) + 1) <= max(0.0, rho_bar_mc - sum_vec_rho(rho_cells, k_cg)) + 1e-12
                            k_cg(p) = k_prev_p;
                        end
                    end
                end
            end
        end
    end

    if is_congested
        aw_freeze_vec = (k_cg < k_qc) & (e_bar_vec > eps_blk_vec);
    end

    rho_cg_sum = 0.0;
    for p = 1:P
        rho_cg_sum = rho_cg_sum + rho_cells{p}(k_cg(p) + 1);
    end

    % Step 3: Optionally produce updated conformal states with conditional anti-windup
    states_next = cg_qc_update_states(l_hat_cell, e_hat_cell, mean_dsym_cell, states_cell, ...
        k_cg, k_qc, flows, ctrl, fec);
    for p = 1:P
        states_next{p}.k_prev = k_cg(p);
    end

    info = struct();
    info.k_qc          = k_qc;
    info.k_cg          = k_cg;
    info.is_congested  = is_congested;
    info.aw_freeze_vec = aw_freeze_vec;
    info.rho_bar_mc    = rho_bar_mc;
    info.rho_qc_sum    = rho_qc_sum;
    info.rho_cg_sum    = rho_cg_sum;
    info.rho_int       = rho_int;
    info.rho_admin     = rho_admin;
    info.rho_fb        = rho_fb;
    info.l_q_vec       = l_q_vec;
    info.e_bar_vec     = e_bar_vec;
    info.states_next   = states_next;
end

function states_next = cg_qc_update_states(l_hat_cell, e_hat_cell, mean_dsym_cell, states_cell, ...
        k_cg, k_qc, flows, ctrl, fec)
    %CG_QC_UPDATE_STATES Apply Policy A v2 update with conditional anti-windup freeze.
    P = numel(flows);
    states_next = cell(1, P);
    for p = 1:P
        [~, eb_p] = protected_subcohort_stats(l_hat_cell{p}, e_hat_cell{p}, flows(p).gamma);
        aw_p = (k_cg(p) < k_qc(p)) && (eb_p > flows(p).eps_blk);
        if iscell(mean_dsym_cell)
            ds_p = mean_dsym_cell{p};
        else
            ds_p = mean_dsym_cell(p);
        end
        [~, ~, states_next{p}] = policy_a_v2_step( ...
            l_hat_cell{p}, e_hat_cell{p}, ds_p, states_cell{p}, flows(p), ctrl, fec, aw_p);
    end
end

% =============================================================================
% 5. PROPOSITION 2 BOUND, MCKP DP & COMPARATORS (PRESERVED FROM v1)
% =============================================================================
function res = et_telemetry_debias_sim(l_true_ues, T_sim_s, fb_cfg, ctrl_cfg, flow_cfg, p_fb_drop)
    %ET_TELEMETRY_DEBIAS_SIM Proposition 6 event-triggered soft-state lease de-biasing simulation.
    %   Compares Quantile Estimation Bias |l_srv^* - l^*| between:
    %     - Soft-State Lease De-Biased table (14 B heartbeats @ T_fb_max + 48 B event triggers)
    %     - Naive Short-Window filtering (no leases; retains only recently triggered reporters)
    if nargin < 6 || isempty(p_fb_drop)
        p_fb_drop = 0.02;
    end
    l_true = l_true_ues(:);
    U      = numel(l_true);
    dt     = max(0.25, fb_cfg.Delta_t_min);
    n_step = max(2, round(T_sim_s / dt));
    T_lease = fb_cfg.T_fb_max + 2.0 * max(1.0, ctrl_cfg.Delta_t);
    T_short = min(3.0, 0.25 * fb_cfg.T_fb_max);
    K_tick  = max(10, round((dt / max(0.02, flow_cfg.T_w)) * flow_cfg.K_pkt));

    [l_true_q, ~] = protected_subcohort_stats(l_true, zeros(U, 1), flow_cfg.gamma);

    % Staggered initial soft-state registration & EWMA loss tracker (T_ewma = 5 s)
    alpha_ewma  = min(1.0, dt / 5.0);
    t_last_tx   = -fb_cfg.T_fb_max * rand(U, 1);
    l_ewma      = l_true;
    l_last_sent = max(0.0, min(1.0, l_true + 0.003 * randn(U, 1)));
    srv_l       = l_last_sent;
    srv_rx_t    = t_last_tx;
    srv_trig_t  = -inf(U, 1);

    bias_lease_vec = zeros(1, n_step);
    bias_naive_vec = zeros(1, n_step);
    trig_cnt       = 0;
    hb_cnt         = 0;

    for s = 1:n_step
        t_cur = s * dt;
        % Per-UE smoothed pre-FEC loss estimate over dt
        l_tick = sum(rand(U, K_tick) < l_true, 2) ./ K_tick;
        l_ewma = (1.0 - alpha_ewma) .* l_ewma + alpha_ewma .* l_tick;

        for u = 1:U
            elapsed = t_cur - t_last_tx(u);
            % Event trigger when |l_ewma - l_last_sent| >= Delta_l_trig (noisy/high-loss UEs trigger more often)
            if (elapsed >= fb_cfg.T_fb_min) && (abs(l_ewma(u) - l_last_sent(u)) >= fb_cfg.Delta_l_trig)
                trig_cnt = trig_cnt + 1;
                t_last_tx(u)   = t_cur;
                l_last_sent(u) = l_ewma(u);
                if rand() >= p_fb_drop
                    srv_l(u)      = l_ewma(u);
                    srv_rx_t(u)   = t_cur;
                    srv_trig_t(u) = t_cur;
                end
            elseif elapsed >= fb_cfg.T_fb_max
                hb_cnt = hb_cnt + 1;
                t_last_tx(u)   = t_cur;
                l_last_sent(u) = l_ewma(u);
                if rand() >= p_fb_drop
                    srv_l(u)    = l_ewma(u);
                    srv_rx_t(u) = t_cur;
                end
            end
        end

        % 1. Prop. 6 Soft-State Lease table (keeps all UEs whose lease t_cur - srv_rx_t <= T_lease)
        active_lease = (t_cur - srv_rx_t) <= T_lease;
        if any(active_lease)
            [l_lease_q, ~] = protected_subcohort_stats(srv_l(active_lease), zeros(nnz(active_lease), 1), flow_cfg.gamma);
        else
            l_lease_q = 0.0;
        end

        % 2. Naive short-window event-only filter (no leases; drops quiet UEs not triggering in T_short)
        active_naive = (t_cur - srv_trig_t) <= T_short;
        if any(active_naive)
            [l_naive_q, ~] = protected_subcohort_stats(srv_l(active_naive), zeros(nnz(active_naive), 1), flow_cfg.gamma);
        else
            l_naive_q = l_lease_q;
        end

        bias_lease_vec(s) = abs(l_lease_q - l_true_q);
        bias_naive_vec(s) = abs(l_naive_q - l_true_q);
    end

    % Evaluate steady-state post-warmup (second half of simulation)
    h_idx = max(1, floor(n_step / 2)):n_step;
    res = struct();
    res.l_true_q        = l_true_q;
    res.mean_bias_lease = mean(bias_lease_vec(h_idx));
    res.mean_bias_naive = mean(bias_naive_vec(h_idx));
    res.bias_lease_vec  = bias_lease_vec;
    res.bias_naive_vec  = bias_naive_vec;
    res.trig_rate_hz    = trig_cnt / (U * T_sim_s);
    res.hb_rate_hz      = hb_cnt / (U * T_sim_s);
end

function bound_val = conformal_outage_upper_bound(M_epochs, eps_blk, R_max, r_trim, kappa_conf)
    bound_val = eps_blk ...
        + (eps_blk .* (R_max + r_trim)) ./ (kappa_conf .* M_epochs) ...
        + (1.0 - eps_blk) ./ M_epochs;
end

function [k_opt, V_opt, used_cost] = solve_mckp_exact_dp(V_cell, cost_cell, A_max, k_min_vec)
    P = numel(V_cell);
    if nargin < 4 || isempty(k_min_vec)
        k_min_vec = zeros(1, P);
    end
    A_max = max(0, floor(A_max));

    k_circ = zeros(1, P);
    min_cost_sum  = 0;
    circ_cost_sum = 0;
    for p = 1:P
        Vp = V_cell{p};
        cp = cost_cell{p};
        L_max_p = numel(Vp) - 1;
        k_lo = k_min_vec(p);
        best_v = max(Vp((k_lo + 1):(L_max_p + 1)));
        for k = k_lo:L_max_p
            if abs(Vp(k + 1) - best_v) <= 1e-12
                k_circ(p) = k;
                break;
            end
        end
        min_cost_sum  = min_cost_sum  + cp(k_lo + 1);
        circ_cost_sum = circ_cost_sum + cp(k_circ(p) + 1);
    end

    if circ_cost_sum <= A_max
        k_opt = k_circ;
        V_opt = 0.0;
        for p = 1:P
            V_opt = V_opt + V_cell{p}(k_opt(p) + 1);
        end
        used_cost = circ_cost_sum;
        return;
    end

    if min_cost_sum > A_max
        k_opt = k_min_vec;
        V_opt = 0.0;
        for p = 1:P
            V_opt = V_opt + V_cell{p}(k_opt(p) + 1);
        end
        used_cost = min_cost_sum;
        return;
    end

    neg_inf = -1e18;
    dp     = repmat(neg_inf, P + 1, A_max + 1);
    choice = zeros(P + 1, A_max + 1);
    dp(1, 1) = 0.0;

    for p = 1:P
        Vp = V_cell{p};
        cp = cost_cell{p};
        prev_row = dp(p, :);
        next_row = repmat(neg_inf, 1, A_max + 1);
        next_ch  = zeros(1, A_max + 1);

        for k = k_min_vec(p):k_circ(p)
            c   = cp(k + 1);
            val = Vp(k + 1);
            if c > A_max
                continue;
            end
            src_cols = 1:(A_max + 1 - c);
            dst_cols = (c + 1):(A_max + 1);
            cand     = prev_row(src_cols) + val;
            better   = (prev_row(src_cols) > -1e17) & (cand > next_row(dst_cols));
            if any(better)
                upd_cols = dst_cols(better);
                next_row(upd_cols) = cand(better);
                next_ch(upd_cols)  = k;
            end
        end
        dp(p + 1, :)     = next_row;
        choice(p + 1, :) = next_ch;
    end

    [V_opt, best_col] = max(dp(P + 1, :));
    k_opt = zeros(1, P);
    cur_b = best_col - 1;
    for p = P:-1:1
        k_sel    = choice(p + 1, cur_b + 1);
        k_opt(p) = k_sel;
        cur_b    = cur_b - cost_cell{p}(k_sel + 1);
    end
    used_cost = best_col - 1;
end

function hull_idx = andrew_upper_concave_hull(x_vec, y_vec)
    n = numel(x_vec);
    hull_idx = zeros(1, n);
    sz = 0;
    for i = 1:n
        if sz >= 1 && y_vec(i) <= y_vec(hull_idx(sz)) + 1e-15 && x_vec(i) >= x_vec(hull_idx(sz))
            continue;
        end
        while sz >= 2
            i1 = hull_idx(sz - 1);
            i2 = hull_idx(sz);
            slope_prev = (y_vec(i2) - y_vec(i1)) / max(1e-15, x_vec(i2) - x_vec(i1));
            slope_new  = (y_vec(i)  - y_vec(i2)) / max(1e-15, x_vec(i)  - x_vec(i2));
            if slope_new >= slope_prev - 1e-12
                sz = sz - 1;
            else
                break;
            end
        end
        sz = sz + 1;
        hull_idx(sz) = i;
    end
    hull_idx = hull_idx(1:sz);
end

function [k_greedy, V_greedy] = greedy_single_chord_hull(V_cell, rho_cell, rho_budget, k_min_vec)
    P = numel(V_cell);
    if nargin < 4 || isempty(k_min_vec), k_min_vec = zeros(1, P); end

    hulls = cell(1, P);
    ptr   = ones(1, P);
    k_greedy = k_min_vec;
    rho_used = 0.0;
    for p = 1:P
        k_lo = k_min_vec(p);
        Vp = V_cell{p}((k_lo + 1):end);
        rp = rho_cell{p}((k_lo + 1):end);
        [~, rel_max] = max(Vp);
        rel_hull = andrew_upper_concave_hull(rp(1:rel_max), Vp(1:rel_max));
        hulls{p} = (rel_hull - 1) + k_lo;
        rho_used = rho_used + rho_cell{p}(k_lo + 1);
    end

    while true
        best_slope = 0.0;
        best_p     = 0;
        for p = 1:P
            hp = hulls{p};
            if ptr(p) < numel(hp)
                k_cur = hp(ptr(p));
                k_nxt = hp(ptr(p) + 1);
                dV    = V_cell{p}(k_nxt + 1) - V_cell{p}(k_cur + 1);
                dR    = rho_cell{p}(k_nxt + 1) - rho_cell{p}(k_cur + 1);
                sl    = dV / max(1e-15, dR);
                if sl > best_slope
                    best_slope = sl;
                    best_p     = p;
                end
            end
        end
        if best_p == 0
            break;
        end
        hp    = hulls{best_p};
        k_cur = hp(ptr(best_p));
        k_nxt = hp(ptr(best_p) + 1);
        dR    = rho_cell{best_p}(k_nxt + 1) - rho_cell{best_p}(k_cur + 1);
        if rho_used + dR <= rho_budget + 1e-12
            rho_used = rho_used + dR;
            ptr(best_p) = ptr(best_p) + 1;
            k_greedy(best_p) = k_nxt;
        else
            break;
        end
    end

    V_greedy = 0.0;
    for p = 1:P
        V_greedy = V_greedy + V_cell{p}(k_greedy(p) + 1);
    end
end

function k_safec = safec_worst_ue_selector(l_hat, flow, k_min, fec)
    l_worst = max(l_hat(:));
    r_req   = fec.min_repair_exact(l_worst, l_worst, flow);
    C_vec   = flow.C_layers;
    k_safec = flow.L_max;
    for k = k_min:flow.L_max
        if C_vec(k + 1) >= r_req
            k_safec = k;
            break;
        end
    end
end

function s_rho = sum_vec_rho(rho_cells, k_vec)
    s_rho = 0.0;
    for p = 1:numel(k_vec)
        s_rho = s_rho + rho_cells{p}(k_vec(p) + 1);
    end
end

% =============================================================================
% 6. Q1 REFINEMENTS: EWMA STATS, WILKS CONFORMAL, HARRELL-DAVIS, BURST DEMAND
% =============================================================================
function [l_ewma, var_ewma, alpha] = ewma_ue_stats(prev_l, prev_var, l_new, e_pkt_blk, K_pkt, dt_blk, T_half)
    %EWMA_UE_STATS Exponentially weighted moving-average loss & block erasure variance.
    if nargin < 7 || isempty(T_half)
        T_half = 4.0;
    end
    if isinf(T_half)
        alpha = min(1.0, dt_blk / 30.0);
    elseif T_half <= 0.0
        alpha = 1.0;
    else
        alpha = 1.0 - 2.0 ^ (-dt_blk / T_half);
    end

    l_new_col = l_new(:);
    if isempty(prev_l)
        prev_l_col = l_new_col;
    else
        prev_l_col = prev_l(:);
    end

    if ~isempty(e_pkt_blk)
        if size(e_pkt_blk, 2) > 1
            var_new = var(double(e_pkt_blk), 0, 2);
        else
            var_new = double(e_pkt_blk(:));
        end
    else
        var_new = K_pkt .* l_new_col .* (1.0 - l_new_col);
    end

    if isempty(prev_var)
        prev_var_col = var_new;
    else
        prev_var_col = prev_var(:);
    end

    l_ewma   = (1.0 - alpha) .* prev_l_col   + alpha .* l_new_col;
    var_ewma = (1.0 - alpha) .* prev_var_col + alpha .* var_new;
end

function [k_ord, cov_guar] = wilks_conformal_order_index(n_rep, gamma, pi_fb, delta_sub)
    %WILKS_CONFORMAL_ORDER_INDEX Finite-sample conformal (pi=1) or Wilks Binomial index (pi<1).
    if nargin < 3 || isempty(pi_fb)
        pi_fb = 1.0;
    end
    if nargin < 4 || isempty(delta_sub)
        delta_sub = 0.05;
    end
    n_rep = max(1, round(n_rep));
    gamma = min(1.0 - 1e-12, max(1e-12, double(gamma)));

    if pi_fb >= 1.0 - 1e-12
        k_ord    = min(n_rep, max(1, ceil((n_rep + 1) * gamma)));
        cov_guar = min(1.0, k_ord / (n_rep + 1));
    else
        target_conf = 1.0 - delta_sub;
        k_ord       = n_rep;
        cov_guar    = 1.0 - gamma ^ n_rep;
        for r = 1:n_rep
            cov_r = betainc(1.0 - gamma, n_rep - r + 1, r);
            if cov_r >= target_conf - 1e-12
                k_ord    = r;
                cov_guar = cov_r;
                break;
            end
        end
    end
end

function q_hd = harrell_davis_quantile(x_sorted, gamma)
    %HARRELL_DAVIS_QUANTILE Toolbox-free Harrell-Davis quantile via regularized incomplete beta.
    xs = sort(double(x_sorted(:)));
    n  = numel(xs);
    if n == 0
        q_hd = 0.0;
        return;
    elseif n == 1
        q_hd = xs(1);
        return;
    end
    a     = gamma * (n + 1.0);
    b     = (1.0 - gamma) * (n + 1.0);
    edges = (0:n)' ./ n;
    w     = diff(betainc(edges, a, b));
    w     = w ./ max(1e-15, sum(w));
    q_hd  = sum(w .* xs);
end

function [r_req, disp_idx, r_iid] = burst_aware_repair_demand(l_ue, var_blk, fl, enable_burst)
    %BURST_AWARE_REPAIR_DEMAND Dispersion-adjusted repair packet demand per UE.
    if nargin < 4 || isempty(enable_burst)
        enable_burst = true;
    end
    l_col   = l_ue(:);
    fec_loc = raptorq_block_sizing();
    r_iid   = zeros(size(l_col));
    for iu = 1:numel(l_col)
        r_iid(iu) = fec_loc.min_repair_exact(l_col(iu), l_col(iu), fl);
    end
    if ~enable_burst || isempty(var_blk)
        r_req    = r_iid;
        disp_idx = ones(size(l_col));
        return;
    end
    var_col  = var_blk(:);
    var_iid  = max(1e-9, fl.K_pkt .* l_col .* (1.0 - l_col));
    disp_idx = max(1.0, var_col ./ var_iid);
    z_tail   = sqrt(max(1.0, -2.0 * log(max(1e-12, fl.eps_blk))));
    r_margin = ceil(max(0.0, (sqrt(disp_idx) - 1.0) .* sqrt(var_iid) .* z_tail));
    r_req    = min(fl.R_max, r_iid + r_margin);
end
