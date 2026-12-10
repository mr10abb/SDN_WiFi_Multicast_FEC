function uc = unicast_renewal_goodput_v2()
%UNICAST_RENEWAL_GOODPUT_V2 v2 zero-calibration 802.11 airtime budget, Prop. 5 goodput & AP queue overflow.
%
%   uc = UNICAST_RENEWAL_GOODPUT_V2() returns function handles:
%     uc.airtime_budget(cfg, k_layers_vec, flow_list, U_reporting, S_rep_per_ue)
%     uc.markov_unicast_rate(cfg, d_int_override, chi_CCA_override)
%     uc.evaluate_reclamation(cfg, k_layers_vec, flow_list, U_reporting, S_rep_per_ue)
%     uc.cor1_linear_scaling(cfg, S_vec, r_sdn, U_0)
%     uc.cor1_consolidated_scaling(cfg, S_vec, r_sdn, U_c)
%     uc.ap_queue_loss_factor(rho_mc_raw, rho_cap_ap, l_rf)  -> v2 AP queue overflow model
%
%   Toolbox Dependencies: NONE.

    uc = struct();
    uc.airtime_budget            = @compute_airtime_budget;
    uc.markov_unicast_rate       = @compute_markov_unicast_rate;
    uc.evaluate_reclamation      = @evaluate_system_reclamation;
    uc.cor1_linear_scaling       = @corollary1_disjoint_scaling;
    uc.cor1_consolidated_scaling = @corollary1_consolidated_scaling;
    uc.ap_queue_loss_factor      = @compute_ap_queue_loss_factor;
    uc.compute_event_triggered_fb_airtime = @compute_event_triggered_fb_airtime;
    uc.eval_multicast_phy_rates  = @eval_multicast_phy_rates;
    uc.pacing_variance_and_latency = @pacing_variance_and_latency;
    uc.jain_fairness             = @jain_fairness;
    uc.ctrl_to_data_overhead     = @ctrl_to_data_overhead;
end

function [l_tot, l_q] = compute_ap_queue_loss_factor(rho_mc_raw, rho_cap_ap, l_rf)
    %COMPUTE_AP_QUEUE_LOSS_FACTOR Finite-capacity AP downlink queue overflow loss model.
    %   l_q = max(0, 1 - rho_cap_ap / rho_mc_raw) when overloaded (rho_mc_raw > rho_cap_ap).
    %   Combined with RF erasure l_rf: l_tot = 1 - (1 - l_q) * (1 - l_rf).
    l_q = max(0.0, 1.0 - rho_cap_ap ./ max(1e-12, rho_mc_raw));
    l_q(rho_mc_raw <= rho_cap_ap) = 0.0;
    if nargin < 3 || isempty(l_rf)
        l_tot = l_q;
    else
        l_tot = 1.0 - (1.0 - l_q) .* (1.0 - l_rf);
    end
end

function fb_res = compute_event_triggered_fb_airtime(cfg, p_trig_vec, U_reporting, S_rep_per_ue, mode_cfg)
    %COMPUTE_EVENT_TRIGGERED_FB_AIRTIME Exact 802.11n OFDM symbol-quantum feedback airtime.
    %   Supports UDP, persistent TCP, multi-transaction HTTP/1.1, and dual-mode event-triggered
    %   feedback (14 B heartbeat @ T_fb_max + 48 B diagnostic @ T_fb_min) with optional K_target cap.
    if nargin < 2 || isempty(p_trig_vec)
        p_trig_vec = 0.10;
    end
    if nargin < 3 || isempty(U_reporting)
        U_reporting = cfg.sim.U_per_ap;
    end
    if nargin < 4 || isempty(S_rep_per_ue)
        S_rep_per_ue = cfg.sim.S_flows;
    end
    if nargin < 5 || isempty(mode_cfg)
        mode_cfg = struct();
    end

    ch = interference_erasure_model();
    w  = cfg.wifi;
    d_int   = cfg.int.d_int;
    T_cyc   = cfg.int.T_cyc;
    chi_CCA = cfg.int.chi_CCA;

    protocol     = get_opt_field(mode_cfg, 'protocol', 'event_triggered');
    R_phy_fb     = get_opt_field(mode_cfg, 'R_phy_fb', cfg.fb.R_phy_fb);
    S_hb_bits    = get_opt_field(mode_cfg, 'S_hb_bits', cfg.fb.S_fb_hb_bits);
    S_diag_bits  = get_opt_field(mode_cfg, 'S_diag_bits', 48 * 8);
    T_fb_max     = get_opt_field(mode_cfg, 'T_fb_max', cfg.fb.T_fb_max);
    T_fb_min     = get_opt_field(mode_cfg, 'T_fb_min', cfg.fb.T_fb_min);
    use_k_target = get_opt_field(mode_cfg, 'use_k_target', false);
    K_target_fb  = get_opt_field(mode_cfg, 'K_target_fb', cfg.fb.K_target_fb);

    tm_ref = wifi_ppdu_timings(cfg, S_rep_per_ue);
    tau_ack = tm_ref.tau_ACK;

    function [tau_cyc_s, tau_ppdu_s, n_sym] = single_frame_cycle(S_app_bits, l3l4_bits)
        if strcmpi(cfg.fb.mac_type_fb, 'qos')
            L_mac = w.L_oh_mac_qos;
        else
            L_mac = w.L_oh_mac_nonqos;
        end
        if strcmpi(cfg.fb.psi_fb, 'leg')
            tau_pre = w.tau_pre_leg;
        else
            tau_pre = w.tau_pre_HT;
        end
        L_mpdu     = S_app_bits + w.L_oh_app + l3l4_bits + L_mac;
        n_sym      = ceil((w.S_srv + L_mpdu + w.S_tail) / (R_phy_fb * w.tau_sym));
        tau_ppdu_s = tau_pre + n_sym * w.tau_sym + w.tau_ext;
        tau_ex_raw = tau_ppdu_s + w.tau_SIFS + tau_ack;
        tau_bo     = 0.5 * w.CW_min * w.sigma;
        tau_cyc_s  = ch.eff_idle_wait(w.tau_DIFS, chi_CCA, d_int, T_cyc) + tau_bo ...
                   + ch.eff_deduction(tau_ex_raw, chi_CCA, d_int, T_cyc);
    end

    function M_ret = expected_retries(tau_ppdu_s)
        p_fail = ch.marginal_erasure(tau_ppdu_s, cfg.fb.p_err_fb_clean, ...
            cfg.fb.p_err_fb_int, chi_CCA, d_int, T_cyc);
        M_ret  = sum(p_fail .^ (0:cfg.fb.N_retry_fb));
    end

    p_trig = mean(p_trig_vec(:));

    switch lower(protocol)
        case 'udp'
            [tau_c, tau_p, n_sym_out] = single_frame_cycle(S_diag_bits, w.L_oh_l3l4_udp);
            M_ret = expected_retries(tau_p);
            rho_fb = cfg.sim.N_mc_aps_cs * U_reporting * (1.0 / T_fb_min) * M_ret * tau_c;
            tau_cyc_out = tau_c; tau_ppdu_out = tau_p;

        case 'tcp_persistent'
            [tau_data, tau_p, n_sym_out] = single_frame_cycle(S_diag_bits, w.L_oh_l3l4_tcp);
            [tau_tack, tau_tp, ~]        = single_frame_cycle(0, w.L_oh_l3l4_tcp);
            M_d = expected_retries(tau_p);
            M_a = expected_retries(tau_tp);
            tau_cyc_out  = M_d * tau_data + M_a * tau_tack;
            tau_ppdu_out = tau_p;
            rho_fb = cfg.sim.N_mc_aps_cs * U_reporting * (1.0 / T_fb_min) * tau_cyc_out;

        case 'http11'
            % Multi-transaction HTTP/1.1: TCP SYN, SYN-ACK, ACK, HTTP POST, HTTP 200 OK, ACK, FIN/ACK
            [tau_post, tau_p, n_sym_out] = single_frame_cycle(S_diag_bits, w.L_oh_l3l4_tcp);
            [tau_ctrl, tau_cp, ~]        = single_frame_cycle(0, w.L_oh_l3l4_tcp);
            [tau_resp, tau_rp, ~]        = single_frame_cycle(160 * 8, w.L_oh_l3l4_tcp);
            M_post = expected_retries(tau_p);
            M_ctrl = expected_retries(tau_cp);
            M_resp = expected_retries(tau_rp);
            tau_cyc_out  = M_post * tau_post + M_resp * tau_resp + 5.0 * M_ctrl * tau_ctrl;
            tau_ppdu_out = tau_p;
            rho_fb = cfg.sim.N_mc_aps_cs * U_reporting * (1.0 / T_fb_min) * tau_cyc_out;

        case 'event_triggered'
            [tau_hb_c, tau_hb_p, n_sym_out] = single_frame_cycle(S_hb_bits, w.L_oh_l3l4_udp);
            [tau_dg_c, tau_dg_p, ~]         = single_frame_cycle(S_diag_bits, w.L_oh_l3l4_udp);
            M_hb = expected_retries(tau_hb_p);
            M_dg = expected_retries(tau_dg_p);
            if use_k_target
                scale_k = min(1.0, K_target_fb / max(1e-9, U_reporting));
            else
                scale_k = 1.0;
            end
            U_quiet_eff = U_reporting * (1.0 - p_trig) * scale_k;
            U_trig_eff  = U_reporting * p_trig * scale_k;
            rho_fb = cfg.sim.N_mc_aps_cs * ( ...
                U_quiet_eff * (1.0 / T_fb_max) * M_hb * tau_hb_c + ...
                U_trig_eff  * (1.0 / T_fb_min) * M_dg * tau_dg_c );
            tau_cyc_out  = (1.0 - p_trig) * tau_hb_c + p_trig * tau_dg_c;
            tau_ppdu_out = tau_hb_p;

        otherwise
            error('unicast_renewal_goodput_v2:InvalidProtocol', 'Unknown protocol "%s".', protocol);
    end

    fb_res = struct();
    fb_res.rho_fb       = rho_fb;
    fb_res.n_sym        = n_sym_out;
    fb_res.tau_cycle_s  = tau_cyc_out;
    fb_res.tau_ppdu_s   = tau_ppdu_out;
end

function v = get_opt_field(s, name, default_val)
    if isfield(s, name) && ~isempty(s.(name))
        v = s.(name);
    else
        v = default_val;
    end
end

function budget = compute_airtime_budget(cfg, k_layers_vec, flow_list, U_reporting, S_rep_per_ue)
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

    rho_int = double(chi_CCA) * d_int;
    tau_bcn_cycle = ch.eff_idle_wait(w.tau_PIFS, chi_CCA, d_int, T_cyc) ...
                  + ch.eff_deduction(tm.tau_bcn, chi_CCA, d_int, T_cyc);
    rho_admin = cfg.sim.N_cs_aps * (tau_bcn_cycle / w.I_b);

    rho_mc_sdn  = 0.0;
    rho_mc_base = 0.0;
    for i = 1:numel(flow_list)
        fl = flow_list(i);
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

function out = compute_markov_unicast_rate(cfg, d_int_override, chi_CCA_override)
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

    S_att = H_pre * (P_sub^B - F_sub^B) * M_resp;
    F_att = F_hs + S_hs * ch.ctmc_P(tm.tau_succ - w.chi_RTS * tm.tau_fail_hs, d_int, nu) - S_att;

    b_att = zeros(2, 1);
    cur_H = H_pre;
    ones2 = [1.0; 1.0];
    for b_idx = 0:(B - 1)
        term_mat = cur_H * M_sub * (P_sub^(B - 1 - b_idx)) * M_resp;
        b_att    = b_att + w.S_uc * (term_mat * ones2);
        cur_H    = cur_H * P_sub;
    end

    tau_tx = w.chi_RTS * tau_act_vec(tm.tau_fail_hs) ...
           + S_hs * tau_act_vec(tm.tau_succ - w.chi_RTS * tm.tau_fail_hs);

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
            W_r = zeros(2, 2);
            for w_slot = 0:CW_r
                W_r = W_r + ch.ctmc_P(w.tau_DIFS + w_slot * w.sigma, d_int, nu);
            end
            W_r = W_r ./ (CW_r + 1.0);
        else
            W_r = [1.0, 0.0; 1.0, 0.0];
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

    A_sys = Q_mc.' - eye(n_states);
    A_sys(end, :) = 1.0;
    b_sys = zeros(n_states, 1);
    b_sys(end) = 1.0;
    pi_stat = (A_sys \ b_sys).';

    R_eff_bps = (pi_stat * rew_st) / (pi_stat * time_st);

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
    out.BW_no_mc_bps     = (1.0 - rho_int) * R_eff_bps;
    out.eta_uc           = (1.0 - rho_int) * R_eff_bps / w.R_phy_uc;
    out.p_f_0            = p_f_0;
    out.b_att_0          = b_att(1);
    out.tau_tx_0         = tau_tx(1);
end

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

function [Delta_BW_bps, BW_sdn_bps, BW_base_bps] = corollary1_disjoint_scaling(cfg, S_vec, r_sdn, U_0)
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

function res = eval_multicast_phy_rates(cfg, r_phy_vec, k_layers_vec)
    %EVAL_MULTICAST_PHY_RATES Static enterprise multicast PHY rate sensitivity under WMM mode.
    if nargin < 2 || isempty(r_phy_vec)
        r_phy_vec = [6, 12, 19.5, 26] .* 1e6;
    end
    if nargin < 3 || isempty(k_layers_vec)
        k_layers_vec = repmat(14, 1, cfg.sim.S_flows);
    end
    n = numel(r_phy_vec);
    res = struct();
    res.R_phy_mc_mbps   = r_phy_vec(:)' ./ 1e6;
    res.rho_mc_sdn      = zeros(1, n);
    res.rho_mc_base     = zeros(1, n);
    res.rho_uc_sdn      = zeros(1, n);
    res.BW_uc_sdn_mbps  = zeros(1, n);
    res.BW_uc_base_mbps = zeros(1, n);
    res.gain_mbps       = zeros(1, n);
    res.N_burst_eff     = zeros(1, n);

    for idx = 1:n
        cfg_r = cfg;
        cfg_r.wifi.R_phy_mc = r_phy_vec(idx);
        tm_r = wifi_ppdu_timings(cfg_r, numel(k_layers_vec));
        ev_r = evaluate_system_reclamation(cfg_r, k_layers_vec);
        res.rho_mc_sdn(idx)      = ev_r.rho_mc_sdn;
        res.rho_mc_base(idx)     = ev_r.rho_mc_base;
        res.rho_uc_sdn(idx)      = ev_r.rho_uc_sdn;
        res.BW_uc_sdn_mbps(idx)  = ev_r.BW_uc_sdn_bps / 1e6;
        res.BW_uc_base_mbps(idx) = ev_r.BW_uc_base_bps / 1e6;
        res.gain_mbps(idx)       = ev_r.Delta_BW_bps / 1e6;
        res.N_burst_eff(idx)     = tm_r.N_burst_eff;
    end
end

function pac = pacing_variance_and_latency(cfg, k_fec, p0, p1, d_int, T_cyc)
    %PACING_VARIANCE_AND_LATENCY Lemma 1 CTMC variance & causal ADU delivery latency comparison.
    ch = interference_erasure_model();
    fl = cfg.flow;
    tm = wifi_ppdu_timings(cfg, 1);

    k_use = max(0, round(k_fec));
    N_pkt = fl.K_pkt + k_use;
    tau_pkt = (fl.K_pkt * tm.tau_src + k_use * tm.tau_fec) / max(1, N_pkt);

    dt_interleaved = fl.T_w / max(1, N_pkt);
    dt_frontloaded = max(tau_pkt, tau_pkt + tm.tau_mac_mc);

    [v_ctmc, v_iid, l_u] = ch.ctmc_block_variance( ...
        N_pkt, tau_pkt, [dt_interleaved, dt_frontloaded], p0, p1, d_int, T_cyc);

    pac = struct();
    pac.N_pkt                = N_pkt;
    pac.dt_interleaved_s     = dt_interleaved;
    pac.dt_frontloaded_s     = dt_frontloaded;
    pac.var_interleaved      = v_ctmc(1);
    pac.var_frontloaded      = v_ctmc(2);
    pac.var_iid              = v_iid;
    pac.overdisp_interleaved = v_ctmc(1) / max(1e-12, v_iid);
    pac.overdisp_frontloaded = v_ctmc(2) / max(1e-12, v_iid);
    pac.l_u                  = l_u;
    pac.lat_clean_s          = 0.0;
    pac.lat_erased_bound_s   = 2.0 * fl.T_w;
end

function jfi = jain_fairness(x_vec)
    %JAIN_FAIRNESS Exact Jain's fairness index (\sum x_i)^2 / (n \sum x_i^2).
    x = double(x_vec(:));
    n = numel(x);
    if n == 0
        jfi = 1.0;
        return;
    end
    denom = n * sum(x .^ 2);
    if denom <= 0.0
        jfi = 1.0;
    else
        jfi = (sum(x) ^ 2) / denom;
    end
end

function ovh = ctrl_to_data_overhead(cfg, k_layers_vec, U_reporting, S_rep_per_ue, mode_cfg)
    %CTRL_TO_DATA_OVERHEAD Control-plane (feedback + beacon) vs data-plane airtime ratio.
    if nargin < 3 || isempty(U_reporting)
        U_reporting = cfg.sim.U_per_ap;
    end
    if nargin < 4 || isempty(S_rep_per_ue)
        S_rep_per_ue = numel(k_layers_vec);
    end
    flows = repmat(cfg.flow, 1, numel(k_layers_vec));
    bgt = compute_airtime_budget(cfg, k_layers_vec, flows, U_reporting, S_rep_per_ue);
    if nargin >= 5 && ~isempty(mode_cfg)
        fb_r = compute_event_triggered_fb_airtime(cfg, get_opt_field(mode_cfg, 'p_trig', 0.10), ...
            U_reporting, S_rep_per_ue, mode_cfg);
        rho_fb = fb_r.rho_fb;
        rho_uc = max(0.0, 1.0 - bgt.rho_int - bgt.rho_admin - bgt.rho_mc_sdn - rho_fb);
    else
        rho_fb = bgt.rho_fb_sdn;
        rho_uc = bgt.rho_uc_sdn;
    end
    rho_ctrl = rho_fb + bgt.rho_admin;
    rho_data = bgt.rho_mc_sdn + rho_uc;
    ovh = struct();
    ovh.rho_fb            = rho_fb;
    ovh.rho_admin         = bgt.rho_admin;
    ovh.rho_ctrl          = rho_ctrl;
    ovh.rho_data          = rho_data;
    ovh.ctrl_to_data_ratio = rho_ctrl / max(1e-12, rho_data);
    ovh.ctrl_share_pct    = 100.0 * rho_ctrl;
end
