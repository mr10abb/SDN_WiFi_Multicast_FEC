function sel = sdn_fec_selectors()
%SDN_FEC_SELECTORS Control-plane AL-FEC layer selectors & Multi-Flow MCKP DP solver.
%
%   sel = SDN_FEC_SELECTORS() returns a struct of function handles implementing
%   Section III-C (Propositions 2 & 3) of `journal1_mathematical_model.tex`,
%   alongside literature baselines for rigorous comparative evaluation:
%
%     sel.protected_subcohort_stats(l_hat, e_hat, gamma)   -> Eq. (16) l^* & \bar{e}^{(\gamma)}
%     sel.policy_a_quantile_conformal(...)                 -> Eq. (17)-(18) Policy A & Prop. 2
%     sel.conformal_outage_bound(M, eps_blk, R_max, r_trim, kappa_conf) -> Eq. (19) Prop. 2 bound
%     sel.policy_b_mckp_dp(V_cell, cost_cell, A_max, k_min_vec) -> Eq. (20)-(21) Prop. 3 Exact DP
%     sel.upper_concave_hull(x_vec, y_vec)                 -> Andrew monotone-chain hull (Prop. 3)
%     sel.greedy_hull_baseline(V_cell, rho_cell, rho_budget, k_min_vec) -> Greedy comparator
%     sel.safec_worst_ue_selector(l_hat, flow, k_min)      -> SAFEC worst-UE IGMP union baseline
%
%   -------------------------------------------------------------------------
%   PLAIN-ENGLISH EXPLANATION (FOR NON-EXPERTS)
%   -------------------------------------------------------------------------
%   How does the SDN controller decide how many FEC repair layers to send to
%   each Wi-Fi Access Point (AP)?
%     - Policy A (Protected-Subcohort Quantile-Conformal Selector):
%       1. Ranks the UEs on AP j from lowest to highest pre-FEC packet loss and
%          takes the top gamma (e.g., 95%) "protected subcohort" — preventing a
%          handful of dead-zone devices (e.g., someone walking out of building
%          range) from forcing 100% FEC for everyone else.
%       2. Uses the 95th-percentile pre-FEC loss to compute the baseline repair
%          count r_i^*, AND adjusts a continuous calibration offset \Delta r
%          upward or downward using actual observed post-FEC block failures on
%          that protected subcohort so bursty interference is automatically
%          absorbed (Proposition 2).
%     - Policy B (Multi-Flow MCKP Dynamic Programming Utility Selector):
%       When many multicast streams compete on a congested radio channel with a
%       hard airtime cap, Policy B uses exact Multiple-Choice Knapsack Dynamic
%       Programming (Proposition 3) to allocate repair layers across all streams
%       globally and optimally in less than a millisecond.
%
%   Toolbox Dependencies: NONE.

    sel = struct();
    sel.protected_subcohort_stats = @protected_subcohort_stats;
    sel.policy_a_quantile_conformal = @policy_a_quantile_conformal;
    sel.conformal_outage_bound    = @conformal_outage_upper_bound;
    sel.policy_b_mckp_dp          = @solve_mckp_exact_dp;
    sel.upper_concave_hull        = @andrew_upper_concave_hull;
    sel.greedy_hull_baseline      = @greedy_single_chord_hull;
    sel.safec_worst_ue_selector   = @safec_worst_ue_selector;
end

% =============================================================================
% 1. PROTECTED \gamma_i-SUBCOHORT RANKING & POOLED POST-FEC LOSS (Eq. 16)
% =============================================================================
function [l_quantile, e_bar_gamma, prot_idx] = protected_subcohort_stats(l_hat, e_hat, gamma)
    %PROTECTED_SUBCOHORT_STATS Sort UEs by pre-FEC loss (tie-breaking by post-FEC loss).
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
% 2. POLICY A: PROTECTED-SUBCOHORT QUANTILE-CONFORMAL SELECTOR (Eq. 17-18)
% =============================================================================
function [k_sel, r_req, delta_r_next, l_q, e_bar_g] = policy_a_quantile_conformal( ...
        l_hat, e_hat, delta_r_cur, flow, ctrl, fec)
    %POLICY_A_QUANTILE_CONFORMAL Select layer k_{i,j}^{QC}(t_m) and update \Delta r_{i,j}.
    %   Setting ctrl.kappa_conf = 0 with delta_r_cur = 0 recovers pure open-loop ECDF.
    [l_q, e_bar_g] = protected_subcohort_stats(l_hat, e_hat, flow.gamma);

    % Base memoryless Binomial-tail repair requirement at \gamma-quantile loss l_q
    r_base = fec.min_repair_exact(l_q, l_q, flow);
    r_req  = min(flow.R_max, max(0, r_base + ceil(delta_r_cur)));

    % Smallest layer index k in {k_min .. L_max} whose cumulative repair count C_i(k) >= r_req
    C_vec = flow.C_layers; % length L_max + 1, corresponding to k = 0..L_max
    k_sel = flow.L_max;
    for k = ctrl.k_min:flow.L_max
        if C_vec(k + 1) >= r_req
            k_sel = k;
            break;
        end
    end

    % Conformal offset update Eq. (17) for next epoch t_{m+1}
    if ctrl.kappa_conf > 0
        R_hi = flow.R_max + ctrl.kappa_conf * (1.0 - flow.eps_blk) / flow.eps_blk;
        step = (ctrl.kappa_conf / flow.eps_blk) * (e_bar_g - flow.eps_blk);
        delta_r_next = min(R_hi, max(-ctrl.r_trim, delta_r_cur + step));
    else
        delta_r_next = delta_r_cur;
    end
end

% =============================================================================
% 3. PROPOSITION 2 FINITE-TIME PROTECTED-SUBCOHORT OUTAGE UPPER BOUND (Eq. 19)
% =============================================================================
function bound_val = conformal_outage_upper_bound(M_epochs, eps_blk, R_max, r_trim, kappa_conf)
    %CONFORMAL_OUTAGE_UPPER_BOUND Worst-case average protected-subcohort failure over M epochs.
    bound_val = eps_blk ...
        + (eps_blk .* (R_max + r_trim)) ./ (kappa_conf .* M_epochs) ...
        + (1.0 - eps_blk) ./ M_epochs;
end

% =============================================================================
% 4. POLICY B: EXACT MULTI-FLOW MCKP DYNAMIC PROGRAMMING SOLVER (Proposition 3)
% =============================================================================
function [k_opt, V_opt, used_cost] = solve_mckp_exact_dp(V_cell, cost_cell, A_max, k_min_vec)
    %SOLVE_MCKP_EXACT_DP Exact Bellman Multiple-Choice Knapsack solver for Eq. (21).
    %
    %   Inputs:
    %     V_cell    : 1xP cell array; V_cell{p}(k+1) is net utility V_p(k) for k=0..L_{max,p}
    %     cost_cell : 1xP cell array; cost_cell{p}(k+1) is non-negative integer weight a_p(k)
    %     A_max     : Integer contention-domain airtime budget A_{max,D} >= 0
    %     k_min_vec : 1xP vector of minimum layer floors k_{min,p} (default: zeros)
    %
    %   Outputs:
    %     k_opt     : 1xP vector of globally optimal integer layer indices (0-based: 0..L_max)
    %     V_opt     : Optimal total domain utility
    %     used_cost : Total integer airtime quanta consumed by k_opt

    P = numel(V_cell);
    if nargin < 4 || isempty(k_min_vec)
        k_min_vec = zeros(1, P);
    end
    A_max = max(0, floor(A_max));

    % Step 1 (Prop. 3): Find smallest unconstrained maximiser k_p^\circ for each pair p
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

    % Unconstrained fast path: O(\sum L_max) when budget constraint is slack!
    if circ_cost_sum <= A_max
        k_opt = k_circ;
        V_opt = 0.0;
        for p = 1:P
            V_opt = V_opt + V_cell{p}(k_opt(p) + 1);
        end
        used_cost = circ_cost_sum;
        return;
    end

    % Infeasible floor fallback: clamp to k_min_vec if floors exceed A_max
    if min_cost_sum > A_max
        k_opt = k_min_vec;
        V_opt = 0.0;
        for p = 1:P
            V_opt = V_opt + V_cell{p}(k_opt(p) + 1);
        end
        used_cost = min_cost_sum;
        return;
    end

    % Step 2 (Prop. 3): Bellman MCKP recursion pruning dominated layers k > k_p^\circ
    neg_inf = -1e18;
    dp     = repmat(neg_inf, P + 1, A_max + 1); % Column b_col = b + 1 for b = 0..A_max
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

% =============================================================================
% 5. ANDREW MONOTONE-CHAIN UPPER CONCAVE HULL (LP-Relaxation Dual Characterisation)
% =============================================================================
function hull_idx = andrew_upper_concave_hull(x_vec, y_vec)
    %ANDREW_UPPER_CONCAVE_HULL O(L_max) upper concave envelope indices (1-based).
    n = numel(x_vec);
    hull_idx = zeros(1, n);
    sz = 0;
    for i = 1:n
        % Skip non-increasing utility points that cannot be on the increasing upper hull
        if sz >= 1 && y_vec(i) <= y_vec(hull_idx(sz)) + 1e-15 && x_vec(i) >= x_vec(hull_idx(sz))
            continue;
        end
        while sz >= 2
            i1 = hull_idx(sz - 1);
            i2 = hull_idx(sz);
            slope_prev = (y_vec(i2) - y_vec(i1)) / max(1e-15, x_vec(i2) - x_vec(i1));
            slope_new  = (y_vec(i)  - y_vec(i2)) / max(1e-15, x_vec(i)  - x_vec(i2));
            if slope_new >= slope_prev - 1e-12
                sz = sz - 1; % Pop interior non-concave vertex
            else
                break;
            end
        end
        sz = sz + 1;
        hull_idx(sz) = i;
    end
    hull_idx = hull_idx(1:sz);
end

% =============================================================================
% 6. GREEDY SINGLE-CHORD HULL COMPARATOR & SAFEC BASELINE
% =============================================================================
function [k_greedy, V_greedy] = greedy_single_chord_hull(V_cell, rho_cell, rho_budget, k_min_vec)
    %GREEDY_SINGLE_CHORD_HULL Greedy marginal-slope allocator stopping on first infeasible chord.
    %   Included to demonstrate Proposition 3's advantage on sigmoidal utility curves.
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
        hulls{p} = (rel_hull - 1) + k_lo; % 0-based layer indices on upper hull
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
            % Single-chord stopping defect: halts when widest chord exceeds residual budget!
            break;
        end
    end

    V_greedy = 0.0;
    for p = 1:P
        V_greedy = V_greedy + V_cell{p}(k_greedy(p) + 1);
    end
end

function k_safec = safec_worst_ue_selector(l_hat, flow, k_min, fec)
    %SAFEC_WORST_UE_SELECTOR Receiver-driven IGMP union baseline (determined by max UE loss).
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

