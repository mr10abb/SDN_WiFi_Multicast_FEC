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

