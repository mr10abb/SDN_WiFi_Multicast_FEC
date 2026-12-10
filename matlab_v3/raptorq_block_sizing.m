function fec = raptorq_block_sizing()
%RAPTORQ_BLOCK_SIZING Toolbox-free analytical AL-FEC block sizing & upper bounds.
%
%   fec = RAPTORQ_BLOCK_SIZING() returns a struct of function handles implementing
%   all Section II equations and Proposition 1 of `journal1_mathematical_model.tex`:
%
%     fec.fail_kernel(delta_sym, kappa_fec, beta_fec)      -> Eq. (6)
%     fec.block_fail_asym(r, l_src, l_fec, flow)           -> Eq. (7)
%     fec.block_fail_sym(r, l, K_pkt, G, kappa, beta)      -> Eq. (8)
%     fec.min_repair_exact(l_src, l_fec, flow)             -> Eq. (9) exact r_i^*
%     fec.min_repair_sym(l, K_pkt, G, eps_blk, R_max, ...) -> Symmetric exact r_i^*
%     fec.kl_upper_bound(l, K_pkt, G, eps_blk, R_max, ...) -> Prop. 1 r_i^{KL}
%     fec.chernoff_upper_bound(l, K_pkt, G, eps_blk, ...)  -> Prop. 1 closed-form r_i^{Ch} (Eq. 11)
%     fec.clt_asymptotic(l, K_pkt, G, eps_blk, R_max, ...) -> Prop. 1 CLT expansion
%     fec.legacy_mean_rate(l, K_pkt, G, delta_sym_extra, R_max) -> Legacy Thesis Eq. (7)
%     fec.beta_binomial_fail(r, E_obs, N_obs, flow)        -> Eq. (10) cold-start P_{blk}^{BB}
%
%   -------------------------------------------------------------------------
%   PLAIN-ENGLISH EXPLANATION (FOR NON-EXPERTS)
%   -------------------------------------------------------------------------
%   Suppose an application sends K_pkt = 35 UDP packets in a 200 ms block, and
%   the wireless channel randomly drops l = 20% of packets.
%     - A naive "average-rate" formula says: on average 20% are lost, so send
%       ceil(35 / (1 - 0.20)) - 35 = 9 repair packets.
%     - Why does that fail ~25-30% of blocks? Because packet loss fluctuates
%       randomly around its 20% average (like flipping a weighted coin 44 times:
%       nearly half the time you get MORE than the average number of tails!).
%     - Our exact Binomial-tail solver (r_i^*) and Proposition 1 closed-form
%       Chernoff upper bound (r_i^{Ch}) explicitly budget for random finite-block
%       fluctuations AND the RaptorQ decoder's 10^{-2(delta+1)} symbol-overhead
%       failure law, guaranteeing the block failure rate never exceeds eps_blk
%       (e.g., 10^{-3} = 0.1%).
%
%   Toolbox Dependencies: NONE (uses base MATLAB `gammaln`, `betaln`, `erfcinv`).

    fec = struct();
    fec.fail_kernel          = @fec_fail_kernel;
    fec.block_fail_asym      = @block_fail_asymmetric;
    fec.block_fail_sym       = @block_fail_symmetric;
    fec.min_repair_exact     = @min_repair_exact_flow;
    fec.min_repair_sym       = @min_repair_exact_sym;
    fec.kl_upper_bound       = @kl_repair_upper_bound;
    fec.chernoff_upper_bound = @chernoff_repair_upper_bound;
    fec.clt_asymptotic       = @clt_repair_approximation;
    fec.legacy_mean_rate     = @legacy_mean_rate_sizing;
    fec.beta_binomial_fail   = @beta_binomial_block_fail;
end

% =============================================================================
% 1. PARAMETERISED AL-FEC DECODING FAILURE KERNEL (Eq. 6)
% =============================================================================
function p_fail = fec_fail_kernel(delta_sym, kappa_fec, beta_fec)
    %FEC_FAIL_KERNEL Probability of block decode failure at symbol overhead delta_sym.
    %   RaptorQ (RFC 6330): kappa_fec = 1, beta_fec = 2 -> 10^{-2*(delta_sym + 1)}.
    %   Ideal MDS (Reed-Solomon): beta_fec = Inf -> 0 whenever delta_sym >= 0.
    if nargin < 2 || isempty(kappa_fec), kappa_fec = 1.0; end
    if nargin < 3 || isempty(beta_fec),  beta_fec  = 2.0; end

    p_fail = ones(size(delta_sym));
    non_neg = (delta_sym >= 0);
    if any(non_neg(:))
        if isinf(beta_fec)
            p_fail(non_neg) = 0.0;
        else
            p_fail(non_neg) = min(1.0, kappa_fec .* (10.0 .^ (-beta_fec .* (delta_sym(non_neg) + 1.0))));
        end
    end
end

% =============================================================================
% 2. ASYMMETRIC SOURCE / REPAIR BINOMIAL BLOCK FAILURE PROBABILITY (Eq. 7)
% =============================================================================
function p_blk = block_fail_asymmetric(r, l_src, l_fec, flow)
    %BLOCK_FAIL_ASYMMETRIC Exact block failure with decoupled (G_src, G_fec) & (l_src, l_fec).
    K_pkt = flow.K_pkt;
    G_src = flow.G_src;
    G_fec = flow.G_fec;
    K_sym = G_src * K_pkt;
    r     = round(r);

    pmf_s = binom_pmf_vector(K_pkt, 1.0 - l_src); % 1 x (K_pkt+1) for m_s = 0..K_pkt
    pmf_f = binom_pmf_vector(r,     1.0 - l_fec); % 1 x (r+1)     for m_f = 0..r

    [MS, MF] = ndgrid(0:K_pkt, 0:r);
    delta_grid = G_src .* MS + G_fec .* MF - K_sym;
    pf_grid    = fec_fail_kernel(delta_grid, flow.kappa_fec, flow.beta_fec);
    joint_pmf  = (pmf_s(:)) * (pmf_f(:).');
    p_blk      = min(1.0, max(0.0, sum(joint_pmf(:) .* pf_grid(:))));
end

% =============================================================================
% 3. SYMMETRIC PACKETISED BINOMIAL BLOCK FAILURE PROBABILITY (Eq. 8)
% =============================================================================
function p_blk = block_fail_symmetric(r, l, K_pkt, G, kappa_fec, beta_fec)
    %BLOCK_FAIL_SYMMETRIC Vandermonde-collapsed single-Binomial sum when G_src == G_fec == G.
    if nargin < 5 || isempty(kappa_fec), kappa_fec = 1.0; end
    if nargin < 6 || isempty(beta_fec),  beta_fec  = 2.0; end

    r     = round(r);
    N_pkt = K_pkt + r;
    if l <= 0.0
        p_blk = fec_fail_kernel(G * r, kappa_fec, beta_fec);
        return;
    elseif l >= 1.0
        p_blk = 1.0;
        return;
    end

    m_vec = 0:N_pkt;
    pmf   = binom_pmf_vector(N_pkt, 1.0 - l);
    pf    = fec_fail_kernel(G .* (m_vec - K_pkt), kappa_fec, beta_fec);
    p_blk = min(1.0, max(0.0, sum(pmf .* pf)));
end

% =============================================================================
% 4. EXACT MINIMUM REQUIRED REPAIR DATAGRAM COUNT r_i^* (Eq. 9)
% =============================================================================
function r_star = min_repair_exact_flow(l_src, l_fec, flow)
    %MIN_REPAIR_EXACT_FLOW Minimum r in {0..R_max} achieving P_{blk} <= eps_blk.
    is_sym = (flow.G_src == flow.G_fec) && (abs(l_src - l_fec) < 1e-15);
    if is_sym
        r_star = min_repair_exact_sym(l_src, flow.K_pkt, flow.G_src, ...
            flow.eps_blk, flow.R_max, flow.kappa_fec, flow.beta_fec);
        return;
    end
    r_star = flow.R_max;
    for r = 0:flow.R_max
        if block_fail_asymmetric(r, l_src, l_fec, flow) <= flow.eps_blk
            r_star = r;
            return;
        end
    end
end

function r_star = min_repair_exact_sym(l, K_pkt, G, eps_blk, R_max, kappa_fec, beta_fec)
    %MIN_REPAIR_EXACT_SYM Vectorised over loss array l for fast curve generation.
    if nargin < 6 || isempty(kappa_fec), kappa_fec = 1.0; end
    if nargin < 7 || isempty(beta_fec),  beta_fec  = 2.0; end

    r_star = zeros(size(l));
    for idx = 1:numel(l)
        li = l(idx);
        if li >= 1.0
            r_star(idx) = R_max;
            continue;
        end
        found = false;
        for r = 0:R_max
            if block_fail_symmetric(r, li, K_pkt, G, kappa_fec, beta_fec) <= eps_blk
                r_star(idx) = r;
                found = true;
                break;
            end
        end
        if ~found
            r_star(idx) = R_max;
        end
    end
end

% =============================================================================
% 5. PROPOSITION 1 NON-ASYMPTOTIC KL UPPER BOUND r_i^{KL}
% =============================================================================
function r_kl = kl_repair_upper_bound(l, K_pkt, G, eps_blk, R_max, kappa_fec, beta_fec, theta)
    %KL_REPAIR_UPPER_BOUND Sanov/Chernoff relative-entropy Binomial tail upper bound.
    if nargin < 6 || isempty(kappa_fec), kappa_fec = 1.0; end
    if nargin < 7 || isempty(beta_fec),  beta_fec  = 2.0; end
    if nargin < 8 || isempty(theta),     theta     = 0.01; end

    [m_req, eps_tilde] = required_packet_threshold(K_pkt, G, eps_blk, kappa_fec, beta_fec, theta);
    target = log(1.0 / eps_tilde);
    k_tail = m_req - 1;

    r_kl = zeros(size(l));
    for idx = 1:numel(l)
        li = l(idx);
        if li <= 0.0
            r_kl(idx) = min(R_max, m_req - K_pkt);
            continue;
        elseif li >= 1.0
            r_kl(idx) = R_max;
            continue;
        end
        p = 1.0 - li;
        n_start = max(m_req, ceil(k_tail / p));
        assigned = false;
        for n_pkt = n_start:(K_pkt + R_max)
            a = k_tail / n_pkt;
            if a < p
                if a <= 0
                    d_kl = -log(1.0 - p);
                else
                    d_kl = a * log(a / p) + (1.0 - a) * log((1.0 - a) / (1.0 - p));
                end
                if n_pkt * d_kl >= target
                    r_kl(idx) = n_pkt - K_pkt;
                    assigned = true;
                    break;
                end
            end
        end
        if ~assigned
            r_kl(idx) = R_max;
        end
    end
end

% =============================================================================
% 6. PROPOSITION 1 CLOSED-FORM CHERNOFF QUADRATIC UPPER BOUND r_i^{Ch} (Eq. 11)
% =============================================================================
function r_ch = chernoff_repair_upper_bound(l, K_pkt, G, eps_blk, R_max, kappa_fec, beta_fec, theta)
    %CHERNOFF_REPAIR_UPPER_BOUND Closed-form O(1) conservative upper bound (Eq. 11).
    %   Proven in Appendix A to satisfy r_i^* <= r_i^{KL} <= r_i^{Ch} strictly
    %   for all K_pkt >= 1, G >= 1, and l in [0, 1) whenever uncapped.
    if nargin < 6 || isempty(kappa_fec), kappa_fec = 1.0; end
    if nargin < 7 || isempty(beta_fec),  beta_fec  = 2.0; end
    if nargin < 8 || isempty(theta),     theta     = 0.01; end

    [m_req, eps_tilde] = required_packet_threshold(K_pkt, G, eps_blk, kappa_fec, beta_fec, theta);
    c_i    = 2.0 * log(1.0 ./ eps_tilde);
    k_tail = m_req - 1;
    num_sq = (0.5 * (sqrt(c_i) + sqrt(c_i + 4.0 * k_tail))) ^ 2;

    r_ch = zeros(size(l));
    for idx = 1:numel(l)
        li = l(idx);
        if li <= 0.0
            r_ch(idx) = min(R_max, m_req - K_pkt);
        elseif li >= 1.0
            r_ch(idx) = R_max;
        else
            n_ub = ceil(num_sq / (1.0 - li));
            r_ch(idx) = min(R_max, max(m_req, n_ub) - K_pkt);
        end
    end
end

% =============================================================================
% 7. ASYMPTOTIC CLT APPROXIMATION & LEGACY MEAN-RATE COMPARATOR
% =============================================================================
function r_clt = clt_repair_approximation(l, K_pkt, G, eps_blk, R_max, kappa_fec, beta_fec, theta)
    %CLT_REPAIR_APPROXIMATION Normal-quantile approximation (shown for comparison).
    %   Note: Unlike r_i^{Ch}, an unshifted CLT quadratic is an asymptotic
    %   approximation, NOT a non-asymptotic upper bound!
    if nargin < 6 || isempty(kappa_fec), kappa_fec = 1.0; end
    if nargin < 7 || isempty(beta_fec),  beta_fec  = 2.0; end
    if nargin < 8 || isempty(theta),     theta     = 0.01; end

    [m_req, eps_tilde] = required_packet_threshold(K_pkt, G, eps_blk, kappa_fec, beta_fec, theta);
    % Standard normal inverse CDF Phi^{-1}(1 - eps_tilde) via base MATLAB erfcinv:
    z = sqrt(2.0) * erfcinv(2.0 * eps_tilde);

    r_clt = zeros(size(l));
    for idx = 1:numel(l)
        li = l(idx);
        if li <= 0.0
            r_clt(idx) = min(R_max, m_req - K_pkt);
        elseif li >= 1.0
            r_clt(idx) = R_max;
        else
            p = 1.0 - li;
            root_u = (z * sqrt(li) + sqrt(z^2 * li + 4.0 * m_req)) / (2.0 * sqrt(p));
            n_approx = ceil(root_u^2);
            r_clt(idx) = min(R_max, max(0, n_approx - K_pkt));
        end
    end
end

function r_mean = legacy_mean_rate_sizing(l, K_pkt, G, delta_sym_extra, R_max)
    %LEGACY_MEAN_RATE_SIZING Legacy Thesis deterministic sizing N = ceil((K + E)/(1 - l)).
    %   Ignores finite-block Binomial variance, causing ~25-30% block failures at E = 2!
    K_sym  = G * K_pkt;
    r_mean = zeros(size(l));
    for idx = 1:numel(l)
        li = l(idx);
        if li >= 1.0
            r_mean(idx) = R_max;
        else
            N_sym_req = ceil((K_sym + delta_sym_extra) / (1.0 - li));
            N_pkt_req = ceil(N_sym_req / G);
            r_mean(idx) = min(R_max, max(0, N_pkt_req - K_pkt));
        end
    end
end

% =============================================================================
% 8. BETA-BINOMIAL COLD-START POSTERIOR PREDICTIVE FAILURE (Eq. 10)
% =============================================================================
function p_bb = beta_binomial_block_fail(r, E_obs, N_obs, flow)
    %BETA_BINOMIAL_BLOCK_FAIL Marginalises unknown erasure probability l over Beta posterior.
    %   Used for newly joined or roaming UEs with small sample count N_obs.
    K_pkt = flow.K_pkt;
    G     = flow.G_src;
    r     = round(r);
    N_pkt = K_pkt + r;

    alpha_post = flow.alpha0_beta + E_obs;
    beta_post  = flow.beta0_beta  + max(0, N_obs - E_obs);

    m_vec = 0:N_pkt;
    log_choose = gammaln(N_pkt + 1) - gammaln(m_vec + 1) - gammaln(N_pkt - m_vec + 1);
    log_beta_ratio = betaln(alpha_post + N_pkt - m_vec, beta_post + m_vec) ...
                     - betaln(alpha_post, beta_post);
    pmf_bb = exp(log_choose + log_beta_ratio);
    pf     = fec_fail_kernel(G .* (m_vec - K_pkt), flow.kappa_fec, flow.beta_fec);
    p_bb   = min(1.0, max(0.0, sum(pmf_bb .* pf)));
end

% =============================================================================
% INTERNAL UTILITIES
% =============================================================================
function [m_req, eps_tilde] = required_packet_threshold(K_pkt, G, eps_blk, kappa_fec, beta_fec, theta)
    %REQUIRED_PACKET_THRESHOLD Implements Eq. (11a) of Proposition 1.
    if isinf(beta_fec)
        delta_0   = 0;
        eps_tilde = eps_blk;
    else
        delta_0   = max(0, ceil((log10(kappa_fec / (theta * eps_blk))) / beta_fec - 1.0));
        eps_tilde = (1.0 - theta) * eps_blk;
    end
    m_req = K_pkt + ceil(delta_0 / G);
end

function pmf = binom_pmf_vector(n, p_surv)
    %BINOM_PMF_VECTOR Toolbox-free numerically stable Binomial(n, p_surv) PMF over 0..n.
    if n <= 0
        pmf = 1.0;
        return;
    end
    if p_surv >= 1.0
        pmf = [zeros(1, n), 1.0];
        return;
    elseif p_surv <= 0.0
        pmf = [1.0, zeros(1, n)];
        return;
    end
    m = 0:n;
    log_p = gammaln(n + 1) - gammaln(m + 1) - gammaln(n - m + 1) ...
            + m .* log(p_surv) + (n - m) .* log(1.0 - p_surv);
    pmf = exp(log_p);
end

