function ch = interference_erasure_model()
%INTERFERENCE_ERASURE_MODEL 2-State CTMC interference, burst variance & airtime operators.
%
%   ch = INTERFERENCE_ERASURE_MODEL() returns a struct of function handles
%   implementing Lemma 1 (Section II-B) and Section V-B (Lemma 2) of the
%   hardened specification `journal1_mathematical_model.tex`:
%
%     ch.ctmc_P(Delta_t, d_int, nu)                        -> Eq. (24) 2x2 transition matrix
%     ch.overlap_prob(tau_seg, Delta_t, chi_CCA, d_int, T_cyc) -> Eq. (25) Lemma 2 P_ov
%     ch.tau_in_off_vec(tau, d_int, nu)                    -> Eq. (26) Lemma 2 \tau_{off,c}
%     ch.marginal_erasure(tau_seg, p_clean, p_int, chi_CCA, d_int, T_cyc) -> Eq. (26b) l_u
%     ch.eff_deduction(tau, chi_CCA, d_int, T_cyc)         -> \tilde{\tau}_j(\tau)
%     ch.eff_idle_wait(tau_ifs, chi_CCA, d_int, T_cyc)     -> \tilde{\tau}_{idle,j}(\tau_{ifs})
%     ch.ctmc_block_variance(N_pkt, tau_pkt, dt_pkt, p0, p1, d_int, T_cyc) -> Eq. (12) Lemma 1
%     ch.generate_spatial_ue_losses(U, l_median, spread, outlier_frac)     -> Spatial UE cohort
%
%   -------------------------------------------------------------------------
%   PLAIN-ENGLISH EXPLANATION (FOR NON-EXPERTS)
%   -------------------------------------------------------------------------
%   Real wireless interference (e.g., neighbouring Wi-Fi bursts, radar/industrial
%   ISM equipment, or hidden transmitters) alternates randomly between quiet
%   ('OFF') intervals and active ('ON') bursts. We model this as a Continuous-Time
%   Markov Chain (CTMC) with duty cycle d_int = T_on / (T_on + T_off):
%     1. Hidden-Node Regime (chi_CCA = 0): The AP cannot hear the interferer near
%        distant receivers, so it transmits blindly and may start right inside an
%        active interference burst.
%     2. Carrier-Sensed Regime (chi_CCA = 1): The AP hears the interferer via
%        Clear Channel Assessment (CCA) and pauses during 'ON' bursts, only
%        starting frames when the medium is 'OFF' (though an 'ON' burst can still
%        turn on mid-packet if the frame is long!).
%     3. Intra-Block Burstiness (Lemma 1): When multiple packets of an FEC block
%        are sent only a few milliseconds apart, a single 3 ms interference burst
%        can wipe out several packets in a row, inflating the variance of lost
%        packets above standard coin-flip (i.i.d. Binomial) models.
%
%   Toolbox Dependencies: NONE.

    ch = struct();
    ch.ctmc_P                     = @ctmc_transition_matrix;
    ch.overlap_prob               = @ctmc_overlap_prob;
    ch.tau_in_off_vec             = @ctmc_tau_in_off_vec;
    ch.marginal_erasure           = @marginal_packet_erasure;
    ch.eff_deduction              = @effective_medium_deduction;
    ch.eff_idle_wait              = @effective_idle_wait;
    ch.ctmc_block_variance        = @ctmc_intra_block_variance;
    ch.generate_spatial_ue_losses = @generate_spatial_ue_cohort;
    ch.sample_3d_volumetric_ues   = @sample_3d_volumetric_ues;
    ch.three_gpp_inh_plos         = @three_gpp_inh_plos;
    ch.generate_3gpp_3d_enterprise_cohort = @generate_3gpp_3d_enterprise_cohort;
    ch.simulate_3d_gauss_markov_trajectory = @simulate_3d_gauss_markov_trajectory;
end

% =============================================================================
% 1. 2-STATE CTMC TRANSITION MATRIX P_c(\Delta t) (Eq. 24)
% =============================================================================
function P = ctmc_transition_matrix(Delta_t, d_int, nu)
    %CTMC_TRANSITION_MATRIX Kolmogorov 2x2 transition probabilities over {0=OFF, 1=ON}.
    if d_int <= 0.0
        P = [1.0, 0.0; 1.0, 0.0];
        return;
    elseif d_int >= 1.0
        P = [0.0, 1.0; 0.0, 1.0];
        return;
    end
    e = exp(-nu * Delta_t);
    P = [ (1.0 - d_int) + d_int * e,       d_int * (1.0 - e); ...
          (1.0 - d_int) * (1.0 - e),       d_int + (1.0 - d_int) * e ];
end

% =============================================================================
% 2. LEMMA 2 OFFSET-DEPENDENT CTMC OVERLAP PROBABILITY P_{ov} (Eq. 25)
% =============================================================================
function p_ov = ctmc_overlap_prob(tau_seg, Delta_t, chi_CCA, d_int, T_cyc)
    %CTMC_OVERLAP_PROB Probability segment [t0+Delta_t, t0+Delta_t+tau_seg] hits ON.
    p_ov = zeros(size(d_int));
    for idx = 1:numel(d_int)
        di = d_int(idx);
        if di <= 0.0
            p_ov(idx) = 0.0;
        elseif di >= 1.0
            p_ov(idx) = 1.0;
        else
            T_on  = di * T_cyc;
            T_off = (1.0 - di) * T_cyc;
            nu    = (1.0 / T_off) + (1.0 / T_on);
            p_off_at_offset = (1.0 - di) + double(chi_CCA) * di * exp(-nu * Delta_t);
            p_ov(idx) = 1.0 - p_off_at_offset * exp(-tau_seg / T_off);
        end
    end
end

% =============================================================================
% 3. LEMMA 2 EXPECTED IN-OFF AIRTIME VECTOR \tau_{off,c}(\tau) (Eq. 26)
% =============================================================================
function tau_vec = ctmc_tau_in_off_vec(tau, d_int, nu)
    %CTMC_TAU_IN_OFF_VEC Expected portion of [t0, t0+tau] spent inside X_c(t) == OFF.
    %   Excludes ON-state spillover already counted in \rho_{int,j} = d_{int,c}.
    if d_int <= 0.0
        tau_vec = [tau; tau];
        return;
    elseif d_int >= 1.0
        tau_vec = [0.0; 0.0];
        return;
    end
    integ = (1.0 - exp(-nu * tau)) / nu;
    tau_0 = (1.0 - d_int) * tau + d_int * integ;
    tau_1 = (1.0 - d_int) * tau - (1.0 - d_int) * integ;
    tau_vec = [tau_0; tau_1];
end

% =============================================================================
% 4. SINGLE-PACKET MARGINAL ERASURE PROBABILITY l_u (Eq. 26b)
% =============================================================================
function l_u = marginal_packet_erasure(tau_seg, p_clean, p_int, chi_CCA, d_int, T_cyc)
    p_ov = ctmc_overlap_prob(tau_seg, 0.0, chi_CCA, d_int, T_cyc);
    l_u  = (1.0 - p_ov) .* p_clean + p_ov .* p_int;
end

% =============================================================================
% 5. EFFECTIVE MEDIUM DEDUCTION & IDLE WAIT OPERATORS (Section V-B)
% =============================================================================
function tau_eff = effective_medium_deduction(tau, chi_CCA, d_int, T_cyc)
    %EFFECTIVE_MEDIUM_DEDUCTION \tilde{\tau}_j(\tau) operator in Eq. (28)-(31).
    tau_eff = zeros(size(d_int));
    for idx = 1:numel(d_int)
        di = d_int(idx);
        if chi_CCA == 0 || di <= 0.0
            tau_eff(idx) = tau;
        elseif di >= 1.0
            tau_eff(idx) = 0.0;
        else
            T_on  = di * T_cyc;
            T_off = (1.0 - di) * T_cyc;
            nu    = (1.0 / T_off) + (1.0 / T_on);
            v     = ctmc_tau_in_off_vec(tau, di, nu);
            tau_eff(idx) = v(1); % Initiated from state s = 0 (OFF)
        end
    end
end

function tau_idle = effective_idle_wait(tau_ifs, chi_CCA, d_int, T_cyc)
    %EFFECTIVE_IDLE_WAIT \tilde{\tau}_{idle,j}(\tau_{ifs}) uninterrupted idle wait in OFF.
    tau_idle = zeros(size(d_int));
    for idx = 1:numel(d_int)
        di = d_int(idx);
        if chi_CCA == 0 || di <= 0.0
            tau_idle(idx) = tau_ifs;
        elseif di >= 1.0
            tau_idle(idx) = Inf;
        else
            T_off = (1.0 - di) * T_cyc;
            tau_idle(idx) = T_off * (exp(tau_ifs / T_off) - 1.0);
        end
    end
end

% =============================================================================
% 6. LEMMA 1 EXACT INTRA-BLOCK BURST ERASURE VARIANCE (Eq. 12)
% =============================================================================
function [var_ctmc, var_iid, l_u] = ctmc_intra_block_variance(N_pkt, tau_pkt, dt_pkt, p0, p1, d_int, T_cyc)
    %CTMC_INTRA_BLOCK_VARIANCE Exact closed-form block erasure variance under CTMC bursts.
    %   Valid for any packet spacing dt_pkt >= tau_pkt in hidden-node regime (chi_CCA = 0).
    l_u     = marginal_packet_erasure(tau_pkt, p0, p1, 0, d_int, T_cyc);
    var_iid = N_pkt .* l_u .* (1.0 - l_u);

    var_ctmc = zeros(size(dt_pkt));
    for idx = 1:numel(dt_pkt)
        dt = dt_pkt(idx);
        if d_int <= 0.0 || d_int >= 1.0 || N_pkt <= 1
            var_ctmc(idx) = var_iid;
            continue;
        end
        T_on  = d_int * T_cyc;
        T_off = (1.0 - d_int) * T_cyc;
        lam   = 1.0 / T_off;
        mu    = 1.0 / T_on;
        nu    = lam + mu;

        varrho = exp(-nu * dt);
        s_vec  = 1:(N_pkt - 1);
        cov_sum = sum((N_pkt - s_vec) .* (varrho .^ s_vec));
        prefac  = 2.0 * ((p1 - p0)^2) * d_int * (1.0 - d_int) * exp((mu - lam) * tau_pkt);
        var_ctmc(idx) = var_iid + prefac * cov_sum;
    end
end

% =============================================================================
% 7. MULTI-TIER SPATIAL UE COHORT GENERATOR (Overcoming Lab-Rack Clustering)
% =============================================================================
function [l_ues, is_outlier] = generate_spatial_ue_cohort(U, l_base, spread, outlier_frac)
    %GENERATE_SPATIAL_UE_COHORT Spatially diverse radial UE loss profile + dead-zone outliers.
    %   Models realistic indoor multi-tier UE placement (near-AP, mid-cell, cell-edge,
    %   plus a configurable fraction of obstructed dead-zone outliers).
    n_out  = min(U - 1, max(0, round(outlier_frac * U)));
    n_norm = U - n_out;

    % Smooth radial progression across normal UEs (near -> mid -> cell-edge)
    q_grid = linspace(0.0, 1.0, max(1, n_norm));
    l_norm = min(0.80, max(0.001, l_base * (0.35 + (1.0 + spread) * (q_grid .^ 1.6))));

    % Dead-zone outlier UEs (e.g., deep fade / behind metal partition: 92%..97% loss)
    if n_out > 0
        l_out = linspace(0.92, 0.97, n_out);
    else
        l_out = [];
    end

    l_ues      = [l_norm(:); l_out(:)];
    is_outlier = [false(n_norm, 1); true(n_out, 1)];
end

% =============================================================================
% 8. 3D VOLUMETRIC DISC SAMPLING & 3GPP TR 38.901 + ITU-R P.1238 + NAKAGAMI-m
% =============================================================================
function [xyz, r_2d, d_3d] = sample_3d_volumetric_ues(U, R_cell, ap_pos_xyz, z_min, z_max)
    %SAMPLE_3D_VOLUMETRIC_UES Area-uniform 2D disc + uniform height z_loc in [z_min, z_max].
    r_2d  = R_cell .* sqrt(rand(U, 1));
    theta = 2.0 * pi .* rand(U, 1);
    z_loc = z_min + (z_max - z_min) .* rand(U, 1);

    xyz = [ap_pos_xyz(1) + r_2d .* cos(theta), ...
           ap_pos_xyz(2) + r_2d .* sin(theta), ...
           z_loc];
    d_3d = sqrt(r_2d.^2 + (ap_pos_xyz(3) - z_loc).^2);
end

function p_los = three_gpp_inh_plos(d_2d, office_type)
    %THREE_GPP_INH_PLOS Exact 3GPP TR 38.901 Table 7.4.2-1 InH LOS probability.
    if nargin < 2 || isempty(office_type)
        office_type = 'mixed';
    end
    d_2d  = double(d_2d);
    p_los = ones(size(d_2d));
    switch lower(char(office_type))
        case 'mixed'
            m1 = (d_2d > 1.2) & (d_2d < 6.5);
            m2 = (d_2d >= 6.5);
            p_los(m1) = exp(-(d_2d(m1) - 1.2) ./ 4.7);
            p_los(m2) = 0.32 .* exp(-(d_2d(m2) - 6.5) ./ 32.6);
        case 'open'
            m1 = (d_2d > 5.0) & (d_2d <= 49.0);
            m2 = (d_2d > 49.0);
            p_los(m1) = exp(-(d_2d(m1) - 5.0) ./ 70.8);
            p_los(m2) = 0.54 .* exp(-(d_2d(m2) - 49.0) ./ 211.7);
        otherwise
            error('interference_erasure_model:InvalidOfficeType', ...
                'office_type must be ''mixed'' or ''open''.');
    end
    p_los = min(1.0, max(0.0, p_los));
end

function p_out = nakagami_m_per(mean_snr_dB, m, snr_thresh_dB, steepness_dB)
    %NAKAGAMI_M_PER Exact base-MATLAB Nakagami-m multipath PER expectation.
    %   Integrates E[p_inst(SNR + 10*log10(G))], G ~ Gamma(m, 1/m), in log-space
    %   over u = ln(X) in [-16, 4] using only base-MATLAB gammaln.
    if isempty(mean_snr_dB)
        p_out = mean_snr_dB;
        return;
    end
    N_q = 160;
    u   = linspace(-16.0, 4.0, N_q);
    du  = 20.0 / (N_q - 1);
    w   = exp(m .* u - exp(u) - gammaln(m)) .* du;
    w   = w ./ sum(w);

    fade_dB  = 10.0 .* log10(exp(u) ./ m);
    inst_snr = mean_snr_dB(:) + fade_dB;
    p_inst   = 1.0 ./ (1.0 + exp((inst_snr - snr_thresh_dB) ./ steepness_dB));
    p_out    = reshape(p_inst * w(:), size(mean_snr_dB));
end

function cohort = generate_3gpp_3d_enterprise_cohort(U, cfg_spatial, d_int, T_cyc, tau_pkt, chi_CCA)
    %GENERATE_3GPP_3D_ENTERPRISE_COHORT Standardized 3GPP TR 38.901 + ITU-R P.1238 + Nakagami-m cohort.
    ap_idx = 1;
    if isfield(cfg_spatial, 'ap_index') && ~isempty(cfg_spatial.ap_index)
        ap_idx = cfg_spatial.ap_index;
    end
    ap_row   = cfg_spatial.ap_positions_3d(ap_idx, :);
    ap_xyz   = ap_row(1:3);
    ap_floor = ap_row(4);

    if isfield(cfg_spatial, 'ue_floor_idx') && ~isempty(cfg_spatial.ue_floor_idx)
        ue_floor = cfg_spatial.ue_floor_idx(:);
        if isscalar(ue_floor)
            ue_floor = repmat(ue_floor, U, 1);
        end
    else
        ue_floor = repmat(ap_floor, U, 1);
    end

    [xyz, r_2d, ~] = sample_3d_volumetric_ues(U, cfg_spatial.R_cell_m, ap_xyz, ...
        cfg_spatial.z_ue_min_m, cfg_spatial.z_ue_max_m);
    z_floor_shift = (ue_floor - 1) .* cfg_spatial.floor_height_m;
    xyz(:, 3) = xyz(:, 3) + z_floor_shift;
    d_3d      = sqrt(r_2d.^2 + (ap_xyz(3) - xyz(:, 3)).^2);

    n_floors_sep = abs(ue_floor - ap_floor);
    L_floor_dB   = zeros(U, 1);
    cf_mask      = (n_floors_sep >= 1);
    L_floor_dB(cf_mask) = cfg_spatial.L_floor_base_dB + ...
        cfg_spatial.L_floor_slope_dB .* (n_floors_sep(cf_mask) - 1);

    d_3d_eff    = max(1.0, d_3d);
    log_fc      = log10(cfg_spatial.f_c_GHz);
    log_d3      = log10(d_3d_eff);
    pl_los_dB   = cfg_spatial.pl_los(1)  + cfg_spatial.pl_los(2)  .* log_d3 + cfg_spatial.pl_los(3)  .* log_fc;
    pl_nlos_raw = cfg_spatial.pl_nlos(1) + cfg_spatial.pl_nlos(2) .* log_d3 + cfg_spatial.pl_nlos(3) .* log_fc;
    pl_nlos_dB  = max(pl_los_dB, pl_nlos_raw);

    I_tot_dBm = 10.0 * log10(10^(cfg_spatial.noise_floor_dBm / 10.0) + ...
                             10^(cfg_spatial.P_int_dBm / 10.0));

    prof = lower(char(cfg_spatial.channel_profile));
    if strcmp(prof, 'controlled_clean')
        is_los = (n_floors_sep == 0);
        pl_dB  = pl_los_dB .* is_los + pl_nlos_dB .* (~is_los) + L_floor_dB;
        sf_dB  = zeros(U, 1);

        P_rx_dBm    = cfg_spatial.P_tx_dBm - (pl_dB + sf_dB);
        snr0_dB     = P_rx_dBm - cfg_spatial.noise_floor_dBm;
        sinr_int_dB = P_rx_dBm - I_tot_dBm;

        p0_ues   = 1.0 ./ (1.0 + exp((snr0_dB     - cfg_spatial.snr_thresh_mc_dB) ./ cfg_spatial.snr_steepness_dB));
        pint_ues = 1.0 ./ (1.0 + exp((sinr_int_dB - cfg_spatial.snr_thresh_mc_dB) ./ cfg_spatial.snr_steepness_dB));
    elseif strcmp(prof, 'enterprise_3d')
        p_los  = three_gpp_inh_plos(r_2d, cfg_spatial.office_type);
        is_los = (n_floors_sep == 0) & (rand(U, 1) < p_los);
        pl_dB  = pl_los_dB .* is_los + pl_nlos_dB .* (~is_los) + L_floor_dB;
        sf_dB  = (cfg_spatial.sigma_sf_los_dB .* is_los + ...
                  cfg_spatial.sigma_sf_nlos_dB .* (~is_los)) .* randn(U, 1);

        P_rx_dBm    = cfg_spatial.P_tx_dBm - (pl_dB + sf_dB);
        snr0_dB     = P_rx_dBm - cfg_spatial.noise_floor_dBm;
        sinr_int_dB = P_rx_dBm - I_tot_dBm;

        p0_ues   = zeros(U, 1);
        pint_ues = zeros(U, 1);
        if any(is_los)
            p0_ues(is_los)   = nakagami_m_per(snr0_dB(is_los), cfg_spatial.nakagami_m_los, ...
                cfg_spatial.snr_thresh_mc_dB, cfg_spatial.snr_steepness_dB);
            pint_ues(is_los) = nakagami_m_per(sinr_int_dB(is_los), cfg_spatial.nakagami_m_los, ...
                cfg_spatial.snr_thresh_mc_dB, cfg_spatial.snr_steepness_dB);
        end
        if any(~is_los)
            p0_ues(~is_los)   = nakagami_m_per(snr0_dB(~is_los), cfg_spatial.nakagami_m_nlos, ...
                cfg_spatial.snr_thresh_mc_dB, cfg_spatial.snr_steepness_dB);
            pint_ues(~is_los) = nakagami_m_per(sinr_int_dB(~is_los), cfg_spatial.nakagami_m_nlos, ...
                cfg_spatial.snr_thresh_mc_dB, cfg_spatial.snr_steepness_dB);
        end
    else
        error('interference_erasure_model:InvalidProfile', ...
            'Unknown channel_profile "%s".', prof);
    end

    l_ues = marginal_packet_erasure(tau_pkt, p0_ues, pint_ues, chi_CCA, d_int, T_cyc);

    cohort = struct( ...
        'l_ues',       l_ues, ...
        'p0_ues',      p0_ues, ...
        'pint_ues',    pint_ues, ...
        'is_los',      is_los, ...
        'd_2d',        r_2d, ...
        'd_3d',        d_3d, ...
        'pl_dB',       pl_dB, ...
        'sf_dB',       sf_dB, ...
        'xyz',         xyz, ...
        'L_floor_dB',  L_floor_dB, ...
        'snr0_dB',     snr0_dB, ...
        'sinr_int_dB', sinr_int_dB);
end

function [xyz_hist, sf_hist, traj_info] = simulate_3d_gauss_markov_trajectory( ...
        N_steps, init_xyz, bounds_box_3d, cfg_spatial)
    %SIMULATE_3D_GAUSS_MARKOV_TRAJECTORY Bounded 3D Gauss-Markov mobility + Gudmundson shadow fading.
    ap_idx = 1;
    if isfield(cfg_spatial, 'ap_index') && ~isempty(cfg_spatial.ap_index)
        ap_idx = cfg_spatial.ap_index;
    end
    ap_xyz = cfg_spatial.ap_positions_3d(ap_idx, 1:3);

    alpha   = cfg_spatial.gm_alpha;
    dt      = cfg_spatial.gm_dt_s;
    v_mean  = 0.5 * sum(cfg_spatial.gm_v_range_mps);
    sig_v   = cfg_spatial.gm_sigma_v;
    sig_dir = cfg_spatial.gm_sigma_dir_rad;
    sig_pit = cfg_spatial.gm_sigma_pitch_rad;
    noise_scale = sqrt(max(0.0, 1.0 - alpha^2));

    xyz_hist   = zeros(N_steps, 3);
    sf_hist    = zeros(N_steps, 1);
    is_los_h   = false(N_steps, 1);
    d2d_h      = zeros(N_steps, 1);
    d3d_h      = zeros(N_steps, 1);
    pl_h       = zeros(N_steps, 1);

    p_cur = init_xyz(:)';
    for ax = 1:3
        p_cur(ax) = min(bounds_box_3d(ax, 2), max(bounds_box_3d(ax, 1), p_cur(ax)));
    end
    xyz_hist(1, :) = p_cur;

    s_cur     = cfg_spatial.gm_v_range_mps(1) + diff(cfg_spatial.gm_v_range_mps) * rand();
    theta_cur = 2.0 * pi * rand();
    theta_bar = theta_cur;
    phi_cur   = 0.0;

    d2d_0 = hypot(p_cur(1) - ap_xyz(1), p_cur(2) - ap_xyz(2));
    d3d_0 = sqrt(d2d_0^2 + (p_cur(3) - ap_xyz(3))^2);
    d2d_h(1) = d2d_0;
    d3d_h(1) = d3d_0;

    u_los = randn();
    phi_u = 0.5 * (1.0 + erf(u_los / sqrt(2.0)));
    is_los_h(1) = (phi_u < three_gpp_inh_plos(d2d_0, cfg_spatial.office_type));
    if is_los_h(1)
        sf_cur = cfg_spatial.sigma_sf_los_dB * randn();
    else
        sf_cur = cfg_spatial.sigma_sf_nlos_dB * randn();
    end
    sf_hist(1) = sf_cur;
    pl_h(1) = eval_3gpp_pl_scalar(d3d_0, is_los_h(1), cfg_spatial);

    cx = 0.5 * sum(bounds_box_3d(1, :));
    cy = 0.5 * sum(bounds_box_3d(2, :));
    margin_xy = 2.0;

    for n = 2:N_steps
        % Smooth inward mean-heading steering near lateral walls
        if p_cur(1) < bounds_box_3d(1, 1) + margin_xy || p_cur(1) > bounds_box_3d(1, 2) - margin_xy || ...
           p_cur(2) < bounds_box_3d(2, 1) + margin_xy || p_cur(2) > bounds_box_3d(2, 2) - margin_xy
            theta_bar = atan2(cy - p_cur(2), cx - p_cur(1));
        end

        s_cur = alpha * s_cur + (1.0 - alpha) * v_mean + noise_scale * sig_v * randn();
        s_max = max(2.5, cfg_spatial.gm_v_range_mps(2));
        s_cur = min(s_max, max(0.2, s_cur));

        % Circularly consistent angular update around theta_bar
        d_th      = atan2(sin(theta_cur - theta_bar), cos(theta_cur - theta_bar));
        theta_cur = theta_bar + alpha * d_th + noise_scale * sig_dir * randn();
        phi_cur   = alpha * phi_cur + noise_scale * sig_pit * randn();

        dx = s_cur * cos(phi_cur) * cos(theta_cur) * dt;
        dy = s_cur * cos(phi_cur) * sin(theta_cur) * dt;
        dz = s_cur * sin(phi_cur) * dt;
        p_next = p_cur + [dx, dy, dz];

        % Strict 3D bounding-box reflection
        if p_next(1) < bounds_box_3d(1, 1)
            p_next(1) = bounds_box_3d(1, 1) + (bounds_box_3d(1, 1) - p_next(1));
            theta_cur = pi - theta_cur;
            theta_bar = atan2(cy - p_next(2), cx - p_next(1));
        elseif p_next(1) > bounds_box_3d(1, 2)
            p_next(1) = bounds_box_3d(1, 2) - (p_next(1) - bounds_box_3d(1, 2));
            theta_cur = pi - theta_cur;
            theta_bar = atan2(cy - p_next(2), cx - p_next(1));
        end
        p_next(1) = min(bounds_box_3d(1, 2), max(bounds_box_3d(1, 1), p_next(1)));

        if p_next(2) < bounds_box_3d(2, 1)
            p_next(2) = bounds_box_3d(2, 1) + (bounds_box_3d(2, 1) - p_next(2));
            theta_cur = -theta_cur;
            theta_bar = atan2(cy - p_next(2), cx - p_next(1));
        elseif p_next(2) > bounds_box_3d(2, 2)
            p_next(2) = bounds_box_3d(2, 2) - (p_next(2) - bounds_box_3d(2, 2));
            theta_cur = -theta_cur;
            theta_bar = atan2(cy - p_next(2), cx - p_next(1));
        end
        p_next(2) = min(bounds_box_3d(2, 2), max(bounds_box_3d(2, 1), p_next(2)));

        if p_next(3) < bounds_box_3d(3, 1)
            p_next(3) = bounds_box_3d(3, 1) + (bounds_box_3d(3, 1) - p_next(3));
            phi_cur   = abs(phi_cur);
        elseif p_next(3) > bounds_box_3d(3, 2)
            p_next(3) = bounds_box_3d(3, 2) - (p_next(3) - bounds_box_3d(3, 2));
            phi_cur   = -abs(phi_cur);
        end
        p_next(3) = min(bounds_box_3d(3, 2), max(bounds_box_3d(3, 1), p_next(3)));

        step_dist = norm(p_next - p_cur);
        p_cur = p_next;
        xyz_hist(n, :) = p_cur;

        d2d_n = hypot(p_cur(1) - ap_xyz(1), p_cur(2) - ap_xyz(2));
        d3d_n = sqrt(d2d_n^2 + (p_cur(3) - ap_xyz(3))^2);
        d2d_h(n) = d2d_n;
        d3d_h(n) = d3d_n;

        rho_los = exp(-step_dist / max(1e-6, cfg_spatial.d_corr_los_m));
        u_los   = rho_los * u_los + sqrt(max(0.0, 1.0 - rho_los^2)) * randn();
        phi_u   = 0.5 * (1.0 + erf(u_los / sqrt(2.0)));
        is_los_h(n) = (phi_u < three_gpp_inh_plos(d2d_n, cfg_spatial.office_type));

        if is_los_h(n)
            d_corr_n = cfg_spatial.d_corr_los_m;
            sig_sf_n = cfg_spatial.sigma_sf_los_dB;
        else
            d_corr_n = cfg_spatial.d_corr_nlos_m;
            sig_sf_n = cfg_spatial.sigma_sf_nlos_dB;
        end
        rho_sf     = exp(-step_dist / max(1e-6, d_corr_n));
        sf_cur     = rho_sf * sf_cur + sqrt(max(0.0, 1.0 - rho_sf^2)) * sig_sf_n * randn();
        sf_hist(n) = sf_cur;
        pl_h(n)    = eval_3gpp_pl_scalar(d3d_n, is_los_h(n), cfg_spatial);
    end

    traj_info = struct('is_los', is_los_h, 'd_2d', d2d_h, 'd_3d', d3d_h, 'pl_dB', pl_h);
end

function pl_dB = eval_3gpp_pl_scalar(d_3d, is_los, sp)
    d_eff = max(1.0, d_3d);
    pl_l  = sp.pl_los(1)  + sp.pl_los(2)  * log10(d_eff) + sp.pl_los(3)  * log10(sp.f_c_GHz);
    if is_los
        pl_dB = pl_l;
    else
        pl_n  = sp.pl_nlos(1) + sp.pl_nlos(2) * log10(d_eff) + sp.pl_nlos(3) * log10(sp.f_c_GHz);
        pl_dB = max(pl_l, pl_n);
    end
end

