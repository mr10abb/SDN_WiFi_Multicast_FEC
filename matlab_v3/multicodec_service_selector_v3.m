function mc = multicodec_service_selector_v3()
%MULTICODEC_SERVICE_SELECTOR_V3 v3 4-codec AL-FEC, coalescing & live codec switching.
%
%   mc = MULTICODEC_SERVICE_SELECTOR_V3() returns function handles implementing
%   Section II-C and Proposition 7 of `journal1_mathematical_model_v3.tex`:
%     mc.codec_block_fail(codec_spec, K_eff, R, l_loss, cfg_v3, beta_corr)
%     mc.codec_min_repair(codec_spec, K_eff, l_loss, eps_blk, cfg_v3, beta_corr)
%     mc.ldpc_overhead_ratio(K_eff, cfg_v3)
%     mc.xor2d_peel_sim(L_row, L_col, p_loss, p_on_stay, n_trials, seed)
%     mc.decode_cpu_complexity(codec_spec, K_eff, R, L_sym_bits, e_erased, cfg_v3)
%     mc.compute_crossovers(l_loss, L_sym_bits, R_field, cfg_v3)
%     mc.ppdu_duration_mc_s(payload_bytes, cfg_v3)
%     mc.evaluate_service_coalescing(service_cfg, l_loss, eps_blk, cfg_v3, T_blk_override, m_pack_override)
%     mc.init_live_state(codec_id_init, K_init, L_app_init)
%     mc.live_ewma_codec_step(state, obs_lambda, obs_L_app, obs_l_loss, T_blk, cfg_v3)
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    mc = struct();
    mc.codec_block_fail           = @codec_block_fail;
    mc.codec_min_repair           = @codec_min_repair;
    mc.ldpc_overhead_ratio        = @ldpc_overhead_ratio;
    mc.xor2d_peel_sim             = @xor2d_peel_sim;
    mc.decode_cpu_complexity      = @decode_cpu_complexity;
    mc.compute_crossovers         = @compute_crossovers;
    mc.ppdu_duration_mc_s         = @ppdu_duration_mc_s;
    mc.evaluate_service_coalescing= @evaluate_service_coalescing;
    mc.init_live_state            = @init_live_state;
    mc.live_ewma_codec_step       = @live_ewma_codec_step;
end

% =============================================================================
% 1. FOUR-CODEC BLOCK FAILURE MODELS (RS_256, RQ, LDPC, XOR_2D)
% =============================================================================
function cid = resolve_codec_id(codec_spec)
    if isnumeric(codec_spec)
        cid = round(double(codec_spec));
        return;
    end
    switch upper(char(codec_spec))
        case {'RS_256', 'RS', 'RS256'}
            cid = 0;
        case {'RQ', 'RAPTORQ', 'RFC6330'}
            cid = 1;
        case {'LDPC', 'LDPC_STAIRCASE'}
            cid = 2;
        case {'XOR_2D', 'XOR2D', 'SMPTE2022'}
            cid = 3;
        otherwise
            error('multicodec_service_selector_v3:InvalidCodec', ...
                'Unknown codec "%s".', char(codec_spec));
    end
end

function pmf = erasure_pmf(N, l_loss, rho_corr)
    %ERASURE_PMF Vectorized Binomial (rho=0) or Beta-Binomial (rho>0) PMF over e=0..N.
    N = max(0, round(N));
    pmf = zeros(1, N + 1);
    if l_loss <= 0.0
        pmf(1) = 1.0;
        return;
    elseif l_loss >= 1.0
        pmf(N + 1) = 1.0;
        return;
    end
    e = 0:N;
    log_comb = gammaln(N + 1.0) - gammaln(e + 1.0) - gammaln(N - e + 1.0);
    if rho_corr <= 0.0
        log_p = log_comb + e .* log(l_loss) + (N - e) .* log(1.0 - l_loss);
    else
        kappa = (1.0 / min(0.95, rho_corr)) - 1.0;
        alpha_bb = max(1e-6, l_loss * kappa);
        beta_bb  = max(1e-6, (1.0 - l_loss) * kappa);
        log_denom = gammaln(alpha_bb + beta_bb) - gammaln(alpha_bb) - gammaln(beta_bb);
        log_b = gammaln(alpha_bb + e) + gammaln(beta_bb + (N - e)) ...
              - gammaln(alpha_bb + beta_bb + N);
        log_p = log_comb + log_b + log_denom;
    end
    pmf = exp(log_p);
    s = sum(pmf);
    if s > 0
        pmf = pmf ./ s;
    end
end

function p_blk = codec_block_fail(codec_spec, K_eff, R, l_loss, cfg_v3, beta_corr)
    if nargin < 5 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    if nargin < 6 || isempty(beta_corr)
        beta_corr = 0.0;
    end
    cid   = resolve_codec_id(codec_spec);
    K_eff = max(1, round(K_eff));
    R     = max(0, round(R));

    switch cid
        case 0 % RS_256 (GF(2^8), N_max = 255 sub-block splitting)
            b_sub  = max(1, ceil((K_eff + R) / cfg_v3.codec.N_max_rs));
            K_base = floor(K_eff / b_sub);
            rem_K  = mod(K_eff, b_sub);
            R_base = floor(R / b_sub);
            rem_R  = mod(R, b_sub);
            p_surv_all = 1.0;
            for m = 1:b_sub
                Km = K_base + double(m <= rem_K);
                Rm = R_base + double(m <= rem_R);
                pmf_m = erasure_pmf(Km + Rm, l_loss, beta_corr);
                if Rm + 2 <= numel(pmf_m)
                    p_fail_m = sum(pmf_m((Rm + 2):end));
                else
                    p_fail_m = 0.0;
                end
                p_surv_all = p_surv_all * max(0.0, 1.0 - p_fail_m);
            end
            p_blk = min(1.0, max(0.0, 1.0 - p_surv_all));

        case 1 % RQ (RFC 6330 single unified block with inactivation floor)
            N_tot = K_eff + R;
            pmf   = erasure_pmf(N_tot, l_loss, beta_corr);
            e_vec = 0:N_tot;
            pf_e  = ones(1, N_tot + 1);
            le_mask = (e_vec <= R);
            pf_e(le_mask) = min(1.0, cfg_v3.codec.rq_p0_floor .* ...
                (cfg_v3.codec.rq_decay_base .^ (R - e_vec(le_mask))));
            p_blk = min(1.0, max(0.0, sum(pmf .* pf_e)));

        case 2 % LDPC (RFC 5170 finite-length peeling overhead)
            ovh_r = ldpc_overhead_ratio(K_eff, cfg_v3);
            R_eff = max(0, R - ceil(ovh_r * K_eff));
            pmf   = erasure_pmf(K_eff + R, l_loss, beta_corr);
            if R_eff + 2 <= numel(pmf)
                p_blk = min(1.0, max(0.0, sum(pmf((R_eff + 2):end))));
            else
                p_blk = 0.0;
            end

        case 3 % XOR_2D (SMPTE 2022-1 2x2 trapping-set error floor)
            L_row = max(cfg_v3.codec.xor2d_min_dim, floor(sqrt(K_eff)));
            L_col = max(cfg_v3.codec.xor2d_min_dim, ceil(K_eff / L_row));
            p_on_stay = 0.0;
            if beta_corr > 0.0
                p_on_stay = min(0.85, 0.65 * (beta_corr / 0.25));
            end
            p_trap = xor2d_peel_sim(L_row, L_col, l_loss, p_on_stay, 1500, 303 + K_eff);
            R_grid = L_row + L_col;
            if R < R_grid
                p_blk = min(1.0, max(p_trap, 1.0 - (1.0 - p_trap) * (R / max(1, R_grid))));
            else
                p_blk = p_trap;
            end
    end
end

function [r_req, p_fail_at_r] = codec_min_repair(codec_spec, K_eff, l_loss, eps_blk, cfg_v3, beta_corr)
    if nargin < 5 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    if nargin < 6 || isempty(beta_corr)
        beta_corr = 0.0;
    end
    cid   = resolve_codec_id(codec_spec);
    K_eff = max(1, round(K_eff));
    r_max_search = max(4 * K_eff + 40, 800);

    if cid == 3
        L_row = max(cfg_v3.codec.xor2d_min_dim, floor(sqrt(K_eff)));
        L_col = max(cfg_v3.codec.xor2d_min_dim, ceil(K_eff / L_row));
        r_req = L_row + L_col;
        p_fail_at_r = codec_block_fail(cid, K_eff, r_req, l_loss, cfg_v3, beta_corr);
        return;
    end

    % Coarse step then exact local refinement (handles sub-block jump cleanly)
    step = max(1, floor(K_eff / 40));
    r_cand = r_max_search;
    for r = 0:step:r_max_search
        pf = codec_block_fail(cid, K_eff, r, l_loss, cfg_v3, beta_corr);
        if pf <= eps_blk
            r_lo = max(0, r - step);
            for rf = r_lo:r
                pff = codec_block_fail(cid, K_eff, rf, l_loss, cfg_v3, beta_corr);
                if pff <= eps_blk
                    r_req = rf;
                    p_fail_at_r = pff;
                    return;
                end
            end
            r_cand = r;
            break;
        end
    end
    r_req = r_cand;
    p_fail_at_r = codec_block_fail(cid, K_eff, r_req, l_loss, cfg_v3, beta_corr);
end

function ovh_r = ldpc_overhead_ratio(K_eff, cfg_v3)
    if nargin < 2 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    ovh_r = cfg_v3.codec.ldpc_c1 ./ sqrt(max(1.0, double(K_eff))) + cfg_v3.codec.ldpc_c2;
end

function p_fail = xor2d_peel_sim(L_row, L_col, p_loss, p_on_stay, n_trials, seed)
    %XOR2D_PEEL_SIM Deterministic seeded 2D row/col XOR peeling stopping-set floor.
    if p_loss <= 0.0
        p_fail = 0.0;
        return;
    elseif p_loss >= 1.0
        p_fail = 1.0;
        return;
    end
    if nargin < 4 || isempty(p_on_stay), p_on_stay = 0.0; end
    if nargin < 5 || isempty(n_trials),  n_trials  = 2000; end
    if nargin < 6 || isempty(seed),      seed      = 303; end

    prev_rng = rng();
    rng(seed, 'twister');

    n_cells = L_row * L_col;
    fails = 0;
    if p_on_stay > 0.0
        p_off_to_on = (p_loss / (1.0 - p_loss)) * (1.0 - p_on_stay);
    else
        p_off_to_on = p_loss;
    end

    for t = 1:n_trials
        if p_on_stay <= 0.0
            grid_lost = rand(L_row, L_col) < p_loss;
        else
            seq = false(n_cells, 1);
            st  = rand() < p_loss;
            u_r = rand(n_cells, 1);
            for ii = 1:n_cells
                seq(ii) = st;
                if st
                    st = u_r(ii) < p_on_stay;
                else
                    st = u_r(ii) < p_off_to_on;
                end
            end
            grid_lost = reshape(seq, L_row, L_col);
        end

        changed = true;
        while changed
            changed = false;
            rs = sum(grid_lost, 2);
            r1 = (rs == 1);
            if any(r1)
                grid_lost(r1, :) = false;
                changed = true;
            end
            cs = sum(grid_lost, 1);
            c1 = (cs == 1);
            if any(c1)
                grid_lost(:, c1) = false;
                changed = true;
            end
        end
        if any(grid_lost(:))
            fails = fails + 1;
        end
    end
    p_fail = fails / n_trials;
    rng(prev_rng);
end

% =============================================================================
% 2. PER-BLOCK CPU DECODE COMPLEXITY & CROSSOVER SOLVERS (Eq. T_dec)
% =============================================================================
function t_dec = decode_cpu_complexity(codec_spec, K_eff, R, L_sym_bits, e_erased, cfg_v3)
    if nargin < 6 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    cid  = resolve_codec_id(codec_spec);
    cpu  = cfg_v3.cpu;
    K_v  = double(K_eff);
    R_v  = double(R);
    e_v  = double(e_erased);

    switch cid
        case 0 % RS_256
            b_sub = max(1.0, ceil((K_v + R_v) ./ cfg_v3.codec.N_max_rs));
            t_dec = cpu.c_inv_rs .* (e_v .^ 3) ./ (b_sub .^ 2) ...
                  + cpu.c_gf_rs  .* (e_v .* K_v ./ b_sub) .* L_sym_bits;
        case 1 % RQ
            t_dec = cpu.c_setup_rq + cpu.c_lin_rq .* K_v .* L_sym_bits + cpu.c_inact_rq .* (e_v .^ 2);
        case 2 % LDPC
            t_dec = cpu.c_xor_ldpc .* cpu.d_bar_deg_ldpc .* K_v .* L_sym_bits;
        case 3 % XOR_2D
            t_dec = cpu.c_xor_2d .* K_v .* L_sym_bits;
    end
end

function cross = compute_crossovers(l_loss, L_sym_bits, R_field, cfg_v3)
    if nargin < 4 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    cpu = cfg_v3.cpu;
    t_rs_1blk = @(ke) cpu.c_inv_rs .* ((l_loss .* ke) .^ 3) ...
                    + cpu.c_gf_rs .* (l_loss .* ke) .* ke .* L_sym_bits;
    t_rq_fn   = @(ke) cpu.c_setup_rq + cpu.c_lin_rq .* ke .* L_sym_bits ...
                    + cpu.c_inact_rq .* ((l_loss .* ke) .^ 2);

    lo = 1.0; hi = 400.0;
    while (t_rs_1blk(hi) < t_rq_fn(hi)) && (hi < 2000.0)
        hi = hi * 1.5;
    end
    for it = 1:80
        mid = 0.5 * (lo + hi);
        if t_rs_1blk(mid) < t_rq_fn(mid)
            lo = mid;
        else
            hi = mid;
        end
    end
    k_cross_cpu   = 0.5 * (lo + hi);
    k_cross_field = max(1.0, cfg_v3.codec.N_max_rs - R_field);

    cross = struct( ...
        'K_cross_CPU',   k_cross_cpu, ...
        'K_cross_field', k_cross_field, ...
        'K_sw',          min(k_cross_field, k_cross_cpu));
end

% =============================================================================
% 3. SERVICE-AWARE DUAL-DIMENSION SMALL-PACKET COALESCING (Eq. coal_airtime_ratio)
% =============================================================================
function tau = ppdu_duration_mc_s(payload_bytes, cfg_v3)
    w = cfg_v3.wifi;
    tm = wifi_ppdu_timings(cfg_v3, 1);
    l_psdu_bits = payload_bytes * 8.0 + cfg_v3.coal.L_hdr_mac_ip_udp_bits;
    n_sym = ceil((w.S_srv + l_psdu_bits + w.S_tail) ./ (w.R_phy_mc * w.tau_sym));
    tau = tm.tau_mac_mc + w.tau_pre_HT + w.tau_ext + n_sym .* w.tau_sym;
end

function svc_res = evaluate_service_coalescing(svc, l_loss, eps_blk, cfg_v3, T_blk_override, m_pack_override)
    if nargin < 4 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    if nargin < 5 || isempty(T_blk_override)
        T_blk_coal = svc.D_max_s;
    else
        T_blk_coal = min(svc.D_max_s, T_blk_override);
    end
    if nargin < 6 || isempty(m_pack_override)
        m_pack_coal = max(1, min(floor(cfg_v3.coal.L_mtu_B / svc.L_app_B), cfg_v3.coal.m_max_pack));
    else
        m_pack_coal = max(1, round(m_pack_override));
    end

    % Baseline uncoalesced short window (m_pack = 1, short 25ms block window)
    T_blk_0 = min(0.025, svc.D_max_s);
    K_eff_0 = max(1, min(cfg_v3.codec.K_max_rq, floor(svc.lambda_pkt_hz * T_blk_0)));
    K_eff_c = max(1, min(cfg_v3.codec.K_max_rq, floor(svc.lambda_pkt_hz * T_blk_coal)));

    % Choose optimal codec (RS_256 vs RQ) for block size
    cross = compute_crossovers(l_loss, svc.L_app_B * 8.0, round(K_eff_c * l_loss / max(0.1, 1 - l_loss) + 5), cfg_v3);
    cid_0 = double(K_eff_0 > cross.K_sw);
    cid_c = double(K_eff_c > cross.K_sw);

    r_req_0 = codec_min_repair(cid_0, K_eff_0, l_loss, eps_blk, cfg_v3, 0.0);
    r_req_c = codec_min_repair(cid_c, K_eff_c, l_loss, eps_blk, cfg_v3, 0.0);

    margin_0 = max(0.0, (r_req_0 / K_eff_0) - (l_loss / (1.0 - l_loss)));
    margin_c = max(0.0, (r_req_c / K_eff_c) - (l_loss / (1.0 - l_loss)));

    tau_src_1 = ppdu_duration_mc_s(svc.L_app_B, cfg_v3);
    tau_fec_c = ppdu_duration_mc_s(m_pack_coal * svc.L_app_B, cfg_v3);

    % Uncoalesced airtime over T_blk_0 (m_pack = 1)
    rho_src_0 = (K_eff_0 * tau_src_1) / T_blk_0;
    rho_fec_0 = (r_req_0 * tau_src_1) / T_blk_0;
    rho_mc_0  = rho_src_0 + rho_fec_0;

    % Coalesced airtime over T_blk_coal (window coalescing + m_pack repair packing)
    n_fec_pkts_c = ceil(r_req_c / m_pack_coal);
    rho_src_c    = (K_eff_c * tau_src_1) / T_blk_coal;
    rho_fec_c    = (n_fec_pkts_c * tau_fec_c) / T_blk_coal;
    rho_mc_c     = rho_src_c + rho_fec_c;

    % Eq. (coal_airtime_ratio) at actual r_req_c and divisible R_sym = k * m_pack
    airtime_ratio_fec     = (ceil(r_req_c / m_pack_coal) / max(1, r_req_c)) * (tau_fec_c / tau_src_1);
    airtime_ratio_fec_div = (1.0 / m_pack_coal) * (tau_fec_c / tau_src_1);
    airtime_saved_pct     = 100.0 * (1.0 - rho_mc_c / max(1e-12, rho_mc_0));

    uc = unicast_renewal_goodput_v2();
    uc_rt = uc.markov_unicast_rate(cfg_v3);
    uc_gain_mbps = max(0.0, (rho_mc_0 - rho_mc_c)) * (uc_rt.R_eff_bps / 1e6);

    svc_res = struct( ...
        'service_name',          svc.name, ...
        'L_app_B',               svc.L_app_B, ...
        'lambda_pkt_hz',         svc.lambda_pkt_hz, ...
        'D_max_s',               svc.D_max_s, ...
        'T_blk_0_s',             T_blk_0, ...
        'T_blk_coal_s',          T_blk_coal, ...
        'K_eff_0',               K_eff_0, ...
        'K_eff_coal',            K_eff_c, ...
        'r_req_0',               r_req_0, ...
        'r_req_coal',            r_req_c, ...
        'm_pack',                m_pack_coal, ...
        'margin_0',              margin_0, ...
        'margin_coal',           margin_c, ...
        'rho_mc_uncoal',         rho_mc_0, ...
        'rho_mc_coal',           rho_mc_c, ...
        'rho_fec_uncoal',        rho_fec_0, ...
        'rho_fec_coal',          rho_fec_c, ...
        'fec_airtime_ratio',     airtime_ratio_fec, ...
        'fec_airtime_ratio_div', airtime_ratio_fec_div, ...
        'airtime_saved_pct',     airtime_saved_pct, ...
        'uc_gain_mbps',          uc_gain_mbps);
end

% =============================================================================
% 4. LIVE TRAFFIC-MONITORED EWMA CODEC & COALESCING SWITCHING (PROP. 7)
% =============================================================================
function state = init_live_state(codec_id_init, K_init, L_app_init)
    if nargin < 1 || isempty(codec_id_init), codec_id_init = 0; end
    if nargin < 2 || isempty(K_init),        K_init        = 50.0; end
    if nargin < 3 || isempty(L_app_init),    L_app_init    = 128.0; end
    state = struct( ...
        'codec_id',      round(double(codec_id_init)), ...
        'K_hat',         double(K_init), ...
        'L_app_hat',     double(L_app_init), ...
        'lambda_hat',    double(K_init) / 0.25, ...
        'switch_count',  0, ...
        'delta_tcam',    0, ...
        'delta_flowmod', 0);
end

function step_res = live_ewma_codec_step(state, obs_lambda, obs_L_app, obs_l_loss, T_blk, cfg_v3)
    if nargin < 6 || isempty(cfg_v3)
        cfg_v3 = default_system_config_v3();
    end
    al = cfg_v3.live.alpha_ewma;
    obs_K = obs_lambda * T_blk;

    K_hat_new   = (1.0 - al) * state.K_hat      + al * obs_K;
    L_hat_new   = (1.0 - al) * state.L_app_hat  + al * obs_L_app;
    lam_hat_new = (1.0 - al) * state.lambda_hat + al * obs_lambda;

    cross = compute_crossovers(obs_l_loss, L_hat_new * 8.0, cfg_v3.live.R_ref_field, cfg_v3);
    K_sw  = cross.K_sw;
    dk    = cfg_v3.live.Delta_K_hyst_codec;

    prev_cid = state.codec_id;
    new_cid  = prev_cid;
    pol = 'AUTO';
    if isfield(cfg_v3.live, 'admin_codec_policy') && ~isempty(cfg_v3.live.admin_codec_policy)
        pol = upper(strtrim(char(cfg_v3.live.admin_codec_policy)));
    elseif isfield(cfg_v3.live, 'enable_live_switching') && ~cfg_v3.live.enable_live_switching
        if prev_cid == 0
            pol = 'HARD_RS_256';
        else
            pol = 'HARD_RQ';
        end
    end

    switch pol
        case 'HARD_RS_256'
            new_cid = 0;
        case 'HARD_RQ'
            new_cid = 1;
        otherwise
            if ~isfield(cfg_v3.live, 'enable_live_switching') || cfg_v3.live.enable_live_switching
                if prev_cid == 0 && K_hat_new > K_sw + dk
                    new_cid = 1; % RS_256 -> RQ
                elseif prev_cid == 1 && K_hat_new < K_sw - dk
                    new_cid = 0; % RQ -> RS_256
                end
            end
    end

    switched = (new_cid ~= prev_cid);
    m_pack   = max(1, min(floor(cfg_v3.coal.L_mtu_B / max(1.0, L_hat_new)), cfg_v3.coal.m_max_pack));

    % In-band 2-bit codec_id inside L7 header -> zero OpenFlow switch changes
    next_state = struct( ...
        'codec_id',      new_cid, ...
        'K_hat',         K_hat_new, ...
        'L_app_hat',     L_hat_new, ...
        'lambda_hat',    lam_hat_new, ...
        'switch_count',  state.switch_count + double(switched), ...
        'delta_tcam',    0, ...
        'delta_flowmod', 0);

    step_res = struct( ...
        'state_next',    next_state, ...
        'codec_id',      new_cid, ...
        'm_pack',        m_pack, ...
        'K_hat',         K_hat_new, ...
        'L_app_hat',     L_hat_new, ...
        'K_sw',          K_sw, ...
        'switched',      switched, ...
        'delta_tcam',    0, ...
        'delta_flowmod', 0);
end
