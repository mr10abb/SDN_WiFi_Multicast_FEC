function layer_sizes = make_log_spaced_layers(R_max, L_max)
%MAKE_LOG_SPACED_LAYERS Monotonically non-decreasing log-spaced layer sizes summing to R_max.
%
%   layer_sizes = MAKE_LOG_SPACED_LAYERS(R_max, L_max) returns a 1-by-L_eff
%   integer vector of FEC repair layer increments satisfying:
%     - L_eff = min(R_max, max(1, round(L_max)))
%     - layer_sizes(k) >= 1 for all k
%     - layer_sizes(1) <= layer_sizes(2) <= ... <= layer_sizes(L_eff)
%     - sum(layer_sizes) == R_max
%
%   Toolbox Dependencies: NONE.

    R_max = max(1, round(R_max));
    L_eff = min(R_max, max(1, round(L_max)));

    if L_eff == R_max
        layer_sizes = ones(1, R_max);
        return;
    elseif L_eff == 1
        layer_sizes = R_max;
        return;
    end

    R_rem = R_max - L_eff;
    % Convex geometric spacing so early low-loss layers have fine 1-packet granularity
    t_grid = (0:L_eff) ./ L_eff;
    alpha  = 3.0;
    c_curve = (exp(alpha .* t_grid) - 1.0) ./ (exp(alpha) - 1.0);
    d_raw   = diff(c_curve) .* R_rem;

    layer_sizes = 1 + floor(d_raw);
    % Enforce non-decreasing base before residual assignment
    for k = 2:L_eff
        if layer_sizes(k) < layer_sizes(k - 1)
            layer_sizes(k) = layer_sizes(k - 1);
        end
    end

    % Reconcile sum to R_max while preserving monotonicity and positivity
    while sum(layer_sizes) > R_max
        for k = L_eff:-1:1
            if sum(layer_sizes) <= R_max
                break;
            end
            if layer_sizes(k) > 1 && (k == 1 || layer_sizes(k) > layer_sizes(k - 1))
                layer_sizes(k) = layer_sizes(k) - 1;
            end
        end
    end
    rem_pkts = R_max - sum(layer_sizes);
    if rem_pkts > 0
        idx_start = L_eff - rem_pkts + 1;
        layer_sizes(idx_start:L_eff) = layer_sizes(idx_start:L_eff) + 1;
    end
end
