function sdn = sdn_tree_and_tcam()
%SDN_TREE_AND_TCAM Wired-SDN multicast tree pruning, wired core savings & W-bit CIDR rules.
%
%   sdn = SDN_TREE_AND_TCAM() returns a struct of function handles implementing
%   Section IV (Proposition 4 and Algorithm 1) of `journal1_mathematical_model.tex`:
%
%     sdn.build_multicast_tree(topo, active_aps, k_ap_vec) -> Shortest-path tree & Eq. (22) k_i^{max}(v)
%     sdn.compute_wired_bandwidth(topo, flow_trees, flows, C_layers_cell) -> Eq. (23)-(25)
%     sdn.compile_aligned_prefixes(Lambda_base, kappa, L_max, W_bits) -> Prop. 4(2) & Alg. 1
%     sdn.compile_unaligned_dyadic_cover(a, b, W_bits)     -> Prop. 4(1) minimal dyadic cover
%     sdn.compile_switch_flow_table(topo, tree_info, Lambda_base, L_max, W_bits) -> Full switch table
%     sdn.verify_packet_forwarding(switch_rules, Lambda_base, layer_n) -> Bitmask hardware check
%
%   -------------------------------------------------------------------------
%   PLAIN-ENGLISH EXPLANATION (FOR NON-EXPERTS)
%   -------------------------------------------------------------------------
%   Two big challenges arise in real OpenFlow SDN hardware switches:
%     1. Where to drop unneeded FEC repair packets:
%        Instead of sending all 64 repair layers across the entire wired core
%        network and only dropping them right before each Wi-Fi AP ("edge-only
%        dropping"), our controller computes the maximum layer needed anywhere
%        downstream of every switch (`k_i^{max}(v,t)`), pruning unneeded layers
%        at the earliest possible core or aggregation switch!
%     2. Switch Flow-Table (TCAM) Memory Compression:
%        Hardware switches have tiny high-speed Ternary Content Addressable
%        Memory (TCAM) tables (often only 1,000-4,000 rules). Installing one
%        rule per FEC layer (e.g., 64 rules per stream) fills up TCAM rapidly.
%        By aligning layer header IDs (such as virtual IPv4 source addresses in
%        strict OpenFlow 1.3 `OFPXMT_OFB_IPV4_SRC`, W=32, or L4 ports, W=16) to
%        a power of two, Proposition 4 compresses ANY cumulative range [1..kappa]
%        into just `popcount(kappa)` CIDR prefix rules (e.g., 64 layers -> 1 rule;
%        any threshold in 1..64 -> average 3.5 rules instead of 32.5!).
%
%   Toolbox Dependencies: NONE (uses base MATLAB `uint64`, `bitand`, `bitxor`, `bitshift`).

    sdn = struct();
    sdn.build_multicast_tree       = @build_multicast_tree;
    sdn.compute_wired_bandwidth    = @compute_wired_link_bandwidths;
    sdn.compile_aligned_prefixes   = @compile_wbit_aligned_prefixes;
    sdn.compile_unaligned_cover    = @compile_unaligned_dyadic_cover;
    sdn.compile_switch_flow_table  = @compile_switch_flow_table;
    sdn.verify_packet_forwarding   = @simulate_switch_bitmask_match;
end

% =============================================================================
% 1. SHORTEST-PATH MULTICAST TREE & UPSTREAM PRUNING k_i^{max}(v,t) (Eq. 22)
% =============================================================================
function tree = build_multicast_tree(topo, active_ap_indices, k_ap_vec)
    %BUILD_MULTICAST_TREE Compute directed tree T_i(t) and post-order maxima k_i^{max}(v,t).
    %   k_ap_vec(j) is the selected active FEC layer k_{i,j}(t) for AP j = 1..A.
    V     = topo.num_switches;
    v_src = topo.v_src;

    tree = struct();
    tree.active_aps  = active_ap_indices(:).';
    tree.in_tree_sw  = false(1, V);
    tree.tree_edges  = false(size(topo.edges, 1), 1);
    tree.k_max_sw    = zeros(1, V);
    tree.parent_sw   = zeros(1, V);
    tree.parent_edge = zeros(1, V);

    if isempty(active_ap_indices)
        return;
    end

    % Toolbox-free Dijkstra shortest paths from v_src over directed graph topo.edges
    dist = inf(1, V);
    vis  = false(1, V);
    dist(v_src) = 0.0;

    for step = 1:V
        unvis_dist = dist;
        unvis_dist(vis) = Inf;
        [d_u, u] = min(unvis_dist);
        if isinf(d_u)
            break;
        end
        vis(u) = true;
        out_idx = find(topo.edges(:, 1) == u);
        for m = 1:numel(out_idx)
            e_id = out_idx(m);
            v_nb = topo.edges(e_id, 2);
            w_uv = topo.edges(e_id, 3);
            if dist(u) + w_uv < dist(v_nb)
                dist(v_nb)             = dist(u) + w_uv;
                tree.parent_sw(v_nb)   = u;
                tree.parent_edge(v_nb) = e_id;
            end
        end
    end

    % Mark union of shortest paths to all active AP egress switches and propagate k_i^{max}
    for idx = 1:numel(active_ap_indices)
        j    = active_ap_indices(idx);
        v_eg = topo.ap_egress_switch(j);
        k_j  = k_ap_vec(j);

        cur = v_eg;
        while cur ~= 0
            tree.in_tree_sw(cur) = true;
            tree.k_max_sw(cur)   = max(tree.k_max_sw(cur), k_j);
            e_p = tree.parent_edge(cur);
            if e_p > 0
                tree.tree_edges(e_p) = true;
            end
            if cur == v_src
                break;
            end
            cur = tree.parent_sw(cur);
        end
    end
end

% =============================================================================
% 2. WIRED CORE INTER-SWITCH BANDWIDTH COMPARISON (Eq. 23-25)
% =============================================================================
function bw = compute_wired_link_bandwidths(topo, tree_list, flow_list, sdn_cfg)
    %COMPUTE_WIRED_LINK_BANDWIDTHS Compare Upstream Pruning vs Edge-Only Drop vs Legacy L2 Flood.
    n_edges = size(topo.edges, 1);
    S       = numel(flow_list);

    R_prune = zeros(n_edges, 1);
    R_edge  = zeros(n_edges, 1);
    R_flood = zeros(n_edges, 1);

    for e = 1:n_edges
        v_child = topo.edges(e, 2);
        in_stp  = (topo.edges(e, 5) ~= 0);

        for i = 1:S
            fl     = flow_list(i);
            tr     = tree_list(i);
            L_src  = fl.S_src + sdn_cfg.L_oh_wire;
            L_fec  = fl.S_fec + sdn_cfg.L_oh_wire;

            if tr.tree_edges(e)
                k_child = tr.k_max_sw(v_child);
                C_child = fl.C_layers(k_child + 1);
                R_prune(e) = R_prune(e) + (fl.K_pkt * L_src + C_child * L_fec) / fl.T_w;
                R_edge(e)  = R_edge(e)  + (fl.K_pkt * L_src + fl.R_max * L_fec) / fl.T_w;
            end
            if in_stp
                R_flood(e) = R_flood(e) + (fl.K_pkt * L_src + fl.r_static * L_fec) / fl.T_w;
            end
        end
    end

    bw = struct();
    bw.per_edge_prune_bps = R_prune;
    bw.per_edge_edge_bps  = R_edge;
    bw.per_edge_flood_bps = R_flood;
    bw.total_prune_bps    = sum(R_prune);
    bw.total_edge_bps     = sum(R_edge);
    bw.total_flood_bps    = sum(R_flood);
end

% =============================================================================
% 3. PROPOSITION 4(2) & ALGORITHM 1: ALIGNED W-BIT CIDR PREFIX COMPILER
% =============================================================================
function rules = compile_wbit_aligned_prefixes(Lambda_base, kappa, L_max, W_bits)
    %COMPILE_WBIT_ALIGNED_PREFIXES Compile [Lambda_base .. Lambda_base+kappa-1] into popcount(kappa) CIDR rules.
    %   Supports W_bits = 32 (strict OpenFlow 1.3 IPv4 source CIDR) and W_bits = 16 (L4 port mask).
    Lambda_base = uint64(Lambda_base);
    kappa       = round(kappa);
    if kappa <= 0
        rules = struct('val', {}, 'mask', {}, 'prefix_len', {});
        return;
    end

    if L_max <= 1
        Q_max = 0;
    else
        Q_max = ceil(log2(double(L_max)));
    end
    align_mod = bitshift(uint64(1), Q_max);
    if mod(Lambda_base, align_mod) ~= 0
        error('sdn_tree_and_tcam:AlignmentViolation', ...
            'Lambda_base (%d) must be divisible by 2^ceil(log2(L_max)) = %d.', ...
            Lambda_base, align_mod);
    end

    if W_bits == 32
        full_mask = uint64(hex2dec('FFFFFFFF'));
    elseif W_bits == 16
        full_mask = uint64(hex2dec('FFFF'));
    else
        full_mask = bitshift(uint64(1), W_bits) - uint64(1);
    end

    rules  = struct('val', {}, 'mask', {}, 'prefix_len', {});
    offset = uint64(0);
    r_idx  = 0;

    for q = Q_max:-1:0
        bit_q = bitand(bitshift(uint64(kappa), -q), uint64(1));
        if bit_q == uint64(1)
            low_wildcard = bitshift(uint64(1), q) - uint64(1);
            mask_q       = bitxor(full_mask, low_wildcard);
            val_q        = Lambda_base + offset;

            % Strict OpenFlow 1.3 OXM prerequisite check: (val & ~mask) == 0
            if bitand(val_q, low_wildcard) ~= uint64(0)
                error('sdn_tree_and_tcam:OXMMaskPrerequisite', ...
                    'Non-zero wildcarded bit in generated OpenFlow prefix rule!');
            end

            r_idx = r_idx + 1;
            rules(r_idx).val        = val_q;
            rules(r_idx).mask       = mask_q;
            rules(r_idx).prefix_len = W_bits - q;
            offset = offset + bitshift(uint64(1), q);
        end
    end
end

% =============================================================================
% 4. PROPOSITION 4(1): MINIMAL UNALIGNED DYADIC INTERVAL COVER [a, b]
% =============================================================================
function blocks = compile_unaligned_dyadic_cover(a_val, b_val, W_bits)
    %COMPILE_UNALIGNED_DYADIC_COVER Minimal exact dyadic prefix partition of arbitrary [a_val, b_val].
    %   Guaranteed by Proposition 4(1) to emit <= 2*floor(log2(L_max)) prefixes per interval.
    if W_bits == 32
        full_mask = uint64(hex2dec('FFFFFFFF'));
    elseif W_bits == 16
        full_mask = uint64(hex2dec('FFFF'));
    else
        full_mask = bitshift(uint64(1), W_bits) - uint64(1);
    end

    cur = double(a_val);
    hi  = double(b_val);
    blocks = struct('val', {}, 'mask', {}, 'prefix_len', {});
    idx = 0;

    while cur <= hi
        rem_len = hi - cur + 1;
        q_max   = floor(log2(rem_len));
        % Reduce q until cur is divisible by 2^q
        q_sel = 0;
        for q = q_max:-1:0
            blk_sz = 2^q;
            if mod(cur, blk_sz) == 0
                q_sel = q;
                break;
            end
        end
        low_wild = bitshift(uint64(1), q_sel) - uint64(1);
        idx = idx + 1;
        blocks(idx).val        = uint64(cur);
        blocks(idx).mask       = bitxor(full_mask, low_wild);
        blocks(idx).prefix_len = W_bits - q_sel;
        cur = cur + 2^q_sel;
    end
end

% =============================================================================
% 5. COMPLETE SWITCH FLOW-TABLE COMPILER & BITMASK FORWARDING VERIFIER
% =============================================================================
function sw_tables = compile_switch_flow_table(topo, tree, k_ap_vec, Lambda_base, L_max, W_bits)
    %COMPILE_SWITCH_FLOW_TABLE Compile Algorithm 1 OpenFlow rules across all switches v in V.
    V = topo.num_switches;
    sw_tables = repmat(struct('in_tree', false, 'r_exact', 0, 'r_unaligned', 0, ...
        'r_aligned', 0, 'thresholds', [], 'fec_rules', []), 1, V);

    for v = 1:V
        if ~tree.in_tree_sw(v)
            continue;
        end
        sw_tables(v).in_tree = true;

        % Collect outgoing tree switch edges (v -> w) and attached active APs at switch v
        out_reqs = [];
        out_tags = {};

        e_out = find(topo.edges(:, 1) == v & tree.tree_edges);
        for m = 1:numel(e_out)
            w_child = topo.edges(e_out(m), 2);
            out_reqs(end + 1) = tree.k_max_sw(w_child); %#ok<AGROW>
            out_tags{end + 1} = sprintf('sw_%d', w_child); %#ok<AGROW>
        end

        for idx = 1:numel(tree.active_aps)
            j = tree.active_aps(idx);
            if topo.ap_egress_switch(j) == v
                out_reqs(end + 1) = k_ap_vec(j); %#ok<AGROW>
                out_tags{end + 1} = sprintf('ap_%d', j); %#ok<AGROW>
            end
        end

        pos_thresh = unique(sort(out_reqs(out_reqs > 0)));
        sw_tables(v).thresholds = pos_thresh;
        sw_tables(v).r_exact    = 1 + tree.k_max_sw(v); % 1 base rule + k_max exact rules

        % Compile aligned nested CIDR rules (Algorithm 1) & unaligned disjoint interval rules
        fec_rules = struct('priority', {}, 'val', {}, 'mask', {}, 'out_ports', {});
        r_unalign_cnt = 1; % 1 base rule on M_{i,0}
        prev_k = 0;
        unaligned_base = double(Lambda_base) + 3; % Intentionally odd unaligned offset for comparator

        for d = 1:numel(pos_thresh)
            kd   = pos_thresh(d);
            prio = 1000 - d;
            ports_d = out_tags(out_reqs >= kd);

            p_rules = compile_wbit_aligned_prefixes(Lambda_base, kd, L_max, W_bits);
            for h = 1:numel(p_rules)
                fec_rules(end + 1).priority  = prio; %#ok<AGROW>
                fec_rules(end).val           = p_rules(h).val;
                fec_rules(end).mask          = p_rules(h).mask;
                fec_rules(end).out_ports     = ports_d;
            end

            % Count exact minimal unaligned dyadic rules for disjoint interval [prev_k+1 .. kd]
            u_blks = compile_unaligned_dyadic_cover( ...
                unaligned_base + prev_k, unaligned_base + kd - 1, W_bits);
            r_unalign_cnt = r_unalign_cnt + numel(u_blks);
            prev_k = kd;
        end

        sw_tables(v).fec_rules   = fec_rules;
        sw_tables(v).r_aligned   = 1 + numel(fec_rules); % Eq. (27): 1 + sum popcount(kappa_d)
        sw_tables(v).r_unaligned = r_unalign_cnt;
    end
end

function out_ports = simulate_switch_bitmask_match(fec_rules, Lambda_base, layer_n)
    %SIMULATE_SWITCH_BITMASK_MATCH Emulate OpenFlow highest-priority TCAM match on packet header.
    out_ports = {};
    if isempty(fec_rules)
        return;
    end
    pkt_hdr = uint64(Lambda_base) + uint64(layer_n - 1);

    % Ensure evaluation in strictly descending OpenFlow priority order
    prios = [fec_rules.priority];
    [~, ord] = sort(prios, 'descend');
    for idx = 1:numel(ord)
        rl = fec_rules(ord(idx));
        if bitand(pkt_hdr, rl.mask) == rl.val
            out_ports = rl.out_ports;
            return; % Highest-priority match wins; if none match, hits 224.0.0.0/4 -> DROP!
        end
    end
end

