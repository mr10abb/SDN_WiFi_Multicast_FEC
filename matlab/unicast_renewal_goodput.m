function uc = unicast_renewal_goodput()
%UNICAST_RENEWAL_GOODPUT Zero-calibration 802.11 airtime budget & Markov Renewal-Reward goodput.
%
%   uc = UNICAST_RENEWAL_GOODPUT() returns a struct of function handles
%   implementing Section V-B and Section V-C (Proposition 5 and Corollary 1) of
%   `journal1_mathematical_model.tex`:
%
%     uc.airtime_budget(cfg, k_layers_vec, active_flows, U_reporting, S_rep_per_ue) -> Eq. (28)-(32)
%     uc.markov_unicast_rate(cfg, d_int_override, chi_CCA_override) -> Prop. 5 Eq. (33)-(40)
%     uc.evaluate_reclamation(cfg, k_layers_vec, d_int_override, chi_CCA_override) -> Eq. (41)
%     uc.cor1_linear_scaling(cfg, S_vec, r_sdn, U_0)     -> Corollary 1(1) Eq. (42)
%     uc.cor1_consolidated_scaling(cfg, S_vec, r_sdn, U_c) -> Corollary 1(2) affine scaling
%
%   -------------------------------------------------------------------------
%   PLAIN-ENGLISH EXPLANATION (FOR NON-EXPERTS)
%   -------------------------------------------------------------------------
%   Every second of wireless channel time (1.0 = 100% of radio airtime) on a
%   Wi-Fi channel is shared among:
%     1. External interference blocking the AP via carrier sensing (\rho_{int}),
%     2. Periodic AP beacon management frames (\rho_{admin}),
%     3. Downlink multicast source + FEC repair frames (\rho_{mc}),
%     4. Uplink UE telemetry feedback reports (\rho_{fb}), and
%     5. Remaining co-channel unicast user traffic (\rho_{uc} = 1 - sum of above).
%
%   How fast can unicast users transmit inside their remaining slice \rho_{uc}?
%   Proposition 5 models the full IEEE 802.11n A-MPDU exchange (`DIFS + Backoff
%   -> RTS -> CTS -> HT Preamble -> B Subframes -> Block ACK`) across 6 binary
%   exponential backoff retry stages as an exact 2(N_{retry}+1)-state Markov
%   Renewal-Reward process over the 2-state CTMC interference timeline — with
%   ZERO empirical fudge constants (C_cal = 0)!
%
%   Toolbox Dependencies: NONE.

    uc = struct();
    uc.airtime_budget            = @compute_airtime_budget;
    uc.markov_unicast_rate       = @compute_markov_unicast_rate;
    uc.evaluate_reclamation      = @evaluate_system_reclamation;
    uc.cor1_linear_scaling       = @corollary1_disjoint_scaling;
    uc.cor1_consolidated_scaling = @corollary1_consolidated_scaling;
end

% =============================================================================
% 1. ZERO-CALIBRATION WIRELESS CHANNEL AIRTIME BUDGET (Eq. 28-32)
% =============================================================================
function budget = compute_airtime_budget(cfg, k_layers_vec, flow_list, U_reporting, S_rep_per_ue)
    %COMPUTE_AIRTIME_BUDGET Evaluate (\rho_int, \rho_admin, \rho_mc, \rho_fb, \rho_uc) with C_cal = 0.
    ch = interference_erasure_model();
    w  = cfg.wifi;
    d_int   = cfg.int.d_int;
    T_cyc   = cfg.int.T_cyc;
    chi_CCA = cfg.int.chi_CCA;

    if nargin < 3 || isempty(flow_list)
        flow_list = repmat(cfg.flow, 1, numel(k_layers_vec));
    end
    if nargin < 4 || isempty(U_reporting)
        U_reporting = cfg.sim.U_per_ap;
    end
    if nargin < 5 || isempty(S_rep_per_ue)
        S_rep_per_ue = numel(flow_list);
    end

    tm = wifi_ppdu_timings(cfg, S_rep_per_ue);

    % 1. CCA-blocked interference & beacon management airtime (Eq. 28)
    rho_int = double(chi_CCA) * d_int;
    tau_bcn_cycle = ch.eff_idle_wait(w.tau_PIFS, chi_CCA, d_int, T_cyc) ...
                  + ch.eff_deduction(tm.tau_bcn, chi_CCA, d_int, T_cyc);
    rho_admin = cfg.sim.N_cs_aps * (tau_bcn_cycle / w.I_b);

    % 2. Multicast airtime: Wired-SDN adaptive (Eq. 29) vs Static Non-SDN baseline (Eq. 30)
    rho_mc_sdn  = 0.0;
    rho_mc_base = 0.0;
    for i = 1:numel(flow_list)
        fl = flow_list(i);
        % Recompute source/repair PPDU durations for flow i's specific S_src, S_fec
        cfg_i      = cfg;
        cfg_i.flow = fl;
        tm_i       = wifi_ppdu_timings(cfg_i, S_rep_per_ue);

        tau_src_eff = ch.eff_deduction(tm_i.tau_src + tm_i.tau_mac_mc, chi_CCA, d_int, T_cyc);
        tau_fec_eff = ch.eff_deduction(tm_i.tau_fec + tm_i.tau_mac_mc, chi_CCA, d_int, T_cyc);

        if i <= numel(k_layers_vec) && ~isnan(k_layers_vec(i)) && k_layers_vec(i) >= 0
            k_sel = min(fl.L_max, round(k_layers_vec(i)));
            c_sel = fl.C_layers(k_sel + 1);
            rho_mc_sdn = rho_mc_sdn + cfg.sim.N_mc_aps_cs * ...
                (fl.K_pkt * tau_src_eff + c_sel * tau_fec_eff) / fl.T_w;
        end

        rho_mc_base = rho_mc_base + cfg.sim.N_mc_aps_cs * ...
            (fl.K_pkt * tau_src_eff + fl.r_static * tau_fec_eff) / fl.T_w;
    end

    % 3. Parameterised uplink UE telemetry feedback airtime (Eq. 31)
    if U_reporting > 0 && tm.N_frag_fb > 0 && cfg.fb.pi_fb > 0
        p_fb_fail = ch.marginal_erasure(tm.tau_fb_ppdu, cfg.fb.p_err_fb_clean, ...
                        cfg.fb.p_err_fb_int, chi_CCA, d_int, T_cyc);
        M_bar_fb  = sum(p_fb_fail .^ (0:cfg.fb.N_retry_fb));
        tau_fb_cycle = ch.eff_idle_wait(w.tau_DIFS, chi_CCA, d_int, T_cyc) ...
                     + ch.eff_deduction(tm.tau_fb_ex, chi_CCA, d_int, T_cyc);
        rho_fb_sdn = cfg.sim.N_mc_aps_cs * U_reporting * cfg.fb.pi_fb * cfg.fb.f_fb ...
                     * tm.N_frag_fb * M_bar_fb * tau_fb_cycle;
    else
        rho_fb_sdn = 0.0;
    end

    % 4. Residual co-channel unicast airtime fraction (Eq. 32, C_cal = 0)
    rho_uc_sdn  = max(0.0, 1.0 - rho_int - rho_admin - rho_mc_sdn  - rho_fb_sdn);
    rho_uc_base = max(0.0, 1.0 - rho_int - rho_admin - rho_mc_base);

    budget = struct();
    budget.rho_int     = rho_int;
    budget.rho_admin   = rho_admin;
    budget.rho_mc_sdn  = rho_mc_sdn;
    budget.rho_mc_base = rho_mc_base;
    budget.rho_fb_sdn  = rho_fb_sdn;
    budget.rho_uc_sdn  = rho_uc_sdn;
    budget.rho_uc_base = rho_uc_base;
end

% =============================================================================
% 2. PROPOSITION 5: 2(N_retry+1)-STATE MARKOV RENEWAL-REWARD UNICAST GOODPUT
% =============================================================================
function out = compute_markov_unicast_rate(cfg, d_int_override, chi_CCA_override)
    %COMPUTE_MARKOV_UNICAST_RATE Exact active-medium rate R_{eff,j}^{uc} & closed-form check.
    if nargin >= 2 && ~isempty(d_int_override)
        cfg.int.d_int = d_int_override;
    end
    if nargin >= 3 && ~isempty(chi_CCA_override)
        cfg.int.chi_CCA = chi_CCA_override;
    end

    ch = interference_erasure_model();
    tm = wifi_ppdu_timings(cfg, 1);
    w  = cfg.wifi;

    d_int   = cfg.int.d_int;
    T_cyc   = cfg.int.T_cyc;
    chi_CCA = cfg.int.chi_CCA;
    B       = max(1, round(w.B_ampdu));

    if d_int <= 0.0
        lam = 0.0;
        nu  = Inf;
        T_off = T_cyc;
    else
        T_on  = d_int * T_cyc;
        T_off = max(1e-9, (1.0 - d_int) * T_cyc);
        lam   = 1.0 / T_off;
        mu    = 1.0 / T_on;
        nu    = lam + mu;
    end

    % Nested helper: 2x2 sub-stochastic segment-survival transition matrix M_c(tau; e0, e1) (Eq. 33)
    function M = seg_matrix(tau, e0, e1)
        P = ch.ctmc_P(tau, d_int, nu);
        if d_int <= 0.0
            M = [1.0 - e0, 0.0; 1.0 - e0, 0.0];
            return;
        end
        M = (1.0 - e1) .* P;
        M(1, 1) = M(1, 1) + (e1 - e0) * exp(-lam * tau);
    end

    function v = tau_act_vec(tau)
        if chi_CCA == 0 || d_int <= 0.0
            v = [tau; tau];
        else
            v = ch.tau_in_off_vec(tau, d_int, nu);
        end
    end

    % Step 1: Sequential segment survival & transition matrices (Eq. 34-37)
    P_sifs = ch.ctmc_P(w.tau_SIFS, d_int, nu);
    if w.chi_RTS == 1
        M_rts = seg_matrix(tm.tau_RTS, w.e_ctrl_clean, w.e_ctrl_int);
        M_cts = seg_matrix(tm.tau_CTS, w.e_ctrl_clean, w.e_ctrl_int);
        S_hs  = M_rts * P_sifs * M_cts;
        F_hs  = ch.ctmc_P(tm.tau_fail_hs, d_int, nu) - S_hs;
        P_post_hs = P_sifs;
    else
        S_hs  = eye(2);
        F_hs  = zeros(2, 2);
        P_post_hs = eye(2);
    end

    M_pre  = seg_matrix(tm.tau_pre_uc, w.e_ctrl_clean, w.e_ctrl_int);
    H_pre  = S_hs * P_post_hs * M_pre;

    P_sub  = ch.ctmc_P(tm.tau_sub, d_int, nu);
    M_sub  = seg_matrix(tm.tau_sub, w.e_uc_clean, w.e_uc_int);
    F_sub  = P_sub - M_sub;
    M_resp = P_sifs * seg_matrix(tm.tau_resp, w.e_ctrl_clean, w.e_ctrl_int);

    S_att = H_pre * (P_sub^B - F_sub^B) * M_resp;                                   % Eq. (34)
    F_att = F_hs + S_hs * ch.ctmc_P(tm.tau_succ - w.chi_RTS * tm.tau_fail_hs, d_int, nu) - S_att; % Eq. (35)

    b_att = zeros(2, 1);                                                             % Eq. (36)
    cur_H = H_pre;
    ones2 = [1.0; 1.0];
    for b_idx = 0:(B - 1)
        term_mat = cur_H * M_sub * (P_sub^(B - 1 - b_idx)) * M_resp;
        b_att    = b_att + w.S_uc * (term_mat * ones2);
        cur_H    = cur_H * P_sub;
    end

    tau_tx = w.chi_RTS * tau_act_vec(tm.tau_fail_hs) ...
           + S_hs * tau_act_vec(tm.tau_succ - w.chi_RTS * tm.tau_fail_hs);           % Eq. (37)

    % Step 2: Pre-transmission wait operators W_r and \tau_{wait,r} (Eq. 38)
    if chi_CCA == 0 || d_int <= 0.0
        tau_idle_eff = w.tau_DIFS;
        tau_slot_eff = w.sigma;
    else
        tau_idle_eff = T_off * (exp(lam * w.tau_DIFS) - 1.0);
        p_slot_ok    = exp(-lam * w.sigma);
        tau_slot_eff = (((1.0 - p_slot_ok) / lam) + (1.0 - p_slot_ok) * tau_idle_eff) / p_slot_ok;
    end

    N_ret    = w.N_retry;
    n_states = 2 * (N_ret + 1);
    Q_mc     = zeros(n_states, n_states);
    rew_st   = zeros(n_states, 1);
    time_st  = zeros(n_states, 1);

    for r = 0:N_ret
        CW_r = min((w.CW_min + 1) * (2^r) - 1, w.CW_max);
        if chi_CCA == 0 && d_int > 0.0
            % Analytical geometric matrix sum for sum_{w=0}^{CW_r} P_c(DIFS + w*sigma)
            W_r = zeros(2, 2);
            for w_slot = 0:CW_r
                W_r = W_r + ch.ctmc_P(w.tau_DIFS + w_slot * w.sigma, d_int, nu);
            end
            W_r = W_r ./ (CW_r + 1.0);
        else
            W_r = [1.0, 0.0; 1.0, 0.0]; % Deterministic OFF start under CCA=1 (or d_int=0)
        end
        tau_wait_r = (tau_idle_eff + 0.5 * CW_r * tau_slot_eff) .* ones2;

        S_stage = W_r * S_att;
        F_stage = W_r * F_att;
        r_next  = mod(r + 1, N_ret + 1);

        rows = (2 * r + 1):(2 * r + 2);
        Q_mc(rows, 1:2) = Q_mc(rows, 1:2) + S_stage;
        next_cols = (2 * r_next + 1):(2 * r_next + 2);
        Q_mc(rows, next_cols) = Q_mc(rows, next_cols) + F_stage;

        rew_st(rows)  = W_r * b_att;
        time_st(rows) = tau_wait_r + W_r * tau_tx;
    end

    % Solve stationary distribution \pi * Q_mc = \pi, sum(\pi) = 1
    A_sys = Q_mc.' - eye(n_states);
    A_sys(end, :) = 1.0;
    b_sys = zeros(n_states, 1);
    b_sys(end) = 1.0;
    pi_stat = (A_sys \ b_sys).'; % 1 x n_states

    R_eff_bps = (pi_stat * rew_st) / (pi_stat * time_st); % Eq. (39)

    % Closed-form reduction Eq. (40) (exact whenever chi_CCA == 1 or d_int == 0)
    p_f_0  = sum(F_att(1, :));
    r_vec  = 0:N_ret;
    cw_vec = min((w.CW_min + 1) .* (2 .^ r_vec) - 1, w.CW_max);
    pf_pow = p_f_0 .^ r_vec;
    W_bar  = sum(pf_pow .* (0.5 .* cw_vec)) / sum(pf_pow);
    R_eff_closed_bps = b_att(1) / (tau_idle_eff + tau_tx(1) + W_bar * tau_slot_eff);

    rho_int = double(chi_CCA) * d_int;
    out = struct();
    out.R_eff_bps        = R_eff_bps;
    out.R_eff_closed_bps = R_eff_closed_bps;
    out.BW_no_mc_bps     = (1.0 - rho_int) * R_eff_bps; % Pure saturated unicast wall-clock goodput
    out.eta_uc           = (1.0 - rho_int) * R_eff_bps / w.R_phy_uc;
    out.p_f_0            = p_f_0;
    out.b_att_0          = b_att(1);
    out.tau_tx_0         = tau_tx(1);
end

% =============================================================================
% 3. END-TO-END SYSTEM UNICAST GOODPUT & RECLAMATION \Delta BW_{uc} (Eq. 39, 41)
% =============================================================================
function res = evaluate_system_reclamation(cfg, k_layers_vec, flow_list, U_reporting, S_rep_per_ue)
    if nargin < 3 || isempty(flow_list)
        flow_list = repmat(cfg.flow, 1, numel(k_layers_vec));
    end
    if nargin < 4 || isempty(U_reporting)
        U_reporting = cfg.sim.U_per_ap;
    end
    if nargin < 5 || isempty(S_rep_per_ue)
        S_rep_per_ue = numel(flow_list);
    end

    budget = compute_airtime_budget(cfg, k_layers_vec, flow_list, U_reporting, S_rep_per_ue);
    uc_rt  = compute_markov_unicast_rate(cfg);

    res = budget;
    res.R_eff_bps      = uc_rt.R_eff_bps;
    res.eta_uc         = uc_rt.eta_uc;
    res.BW_uc_sdn_bps  = budget.rho_uc_sdn  * uc_rt.R_eff_bps;
    res.BW_uc_base_bps = budget.rho_uc_base * uc_rt.R_eff_bps;
    res.Delta_BW_bps   = res.BW_uc_sdn_bps - res.BW_uc_base_bps;
end

% =============================================================================
% 4. COROLLARY 1: LINEAR & CONSOLIDATED-FEEDBACK AFFINE MULTI-FLOW SCALING
% =============================================================================
function [Delta_BW_bps, BW_sdn_bps, BW_base_bps] = corollary1_disjoint_scaling(cfg, S_vec, r_sdn, U_0)
    %COROLLARY1_DISJOINT_SCALING Disjoint subscriber cohorts (|\mathcal{U}_j| = S*U_0, |\Psi(u)| = 1).
    Delta_BW_bps = zeros(size(S_vec));
    BW_sdn_bps   = zeros(size(S_vec));
    BW_base_bps  = zeros(size(S_vec));

    for idx = 1:numel(S_vec)
        S = S_vec(idx);
        k_vec = repmat(r_sdn, 1, S);
        flows = repmat(cfg.flow, 1, S);
        ev    = evaluate_system_reclamation(cfg, k_vec, flows, S * U_0, 1);
        BW_sdn_bps(idx)   = ev.BW_uc_sdn_bps;
        BW_base_bps(idx)  = ev.BW_uc_base_bps;
        Delta_BW_bps(idx) = ev.Delta_BW_bps;
    end
end

function [Delta_BW_bps, BW_sdn_bps, BW_base_bps] = corollary1_consolidated_scaling(cfg, S_vec, r_sdn, U_c)
    %COROLLARY1_CONSOLIDATED_SCALING Shared host population U_c reporting all S flows in 1 datagram.
    Delta_BW_bps = zeros(size(S_vec));
    BW_sdn_bps   = zeros(size(S_vec));
    BW_base_bps  = zeros(size(S_vec));

    for idx = 1:numel(S_vec)
        S = S_vec(idx);
        k_vec = repmat(r_sdn, 1, S);
        flows = repmat(cfg.flow, 1, S);
        ev    = evaluate_system_reclamation(cfg, k_vec, flows, U_c, S);
        BW_sdn_bps(idx)   = ev.BW_uc_sdn_bps;
        BW_base_bps(idx)  = ev.BW_uc_base_bps;
        Delta_BW_bps(idx) = ev.Delta_BW_bps;
    end
end

