function sdn = sdn_tree_and_tcam_v2()
%SDN_TREE_AND_TCAM_V2 v2 Wired-SDN multicast tree pruning, ingress Mode 0/1 & W-bit CIDR rules.
%
%   sdn = SDN_TREE_AND_TCAM_V2() returns function handles extending v1 with:
%     sdn.compute_wired_and_ingress_bw(topo, tree_list, flow_list, sdn_cfg, ...
%         chi_tx_cap_vec, k_head_vec, B_in_bps, r_n2_vec) -> Corollary 2-v2 Mode 0/1/N1/N2
%
%   Toolbox Dependencies: NONE (uses base MATLAB `uint64`, `bitand`, `bitxor`, `bitshift`).

    sdn = struct();
    sdn.build_multicast_tree         = @build_multicast_tree;
    sdn.compute_wired_bandwidth      = @compute_wired_link_bandwidths;
    sdn.compute_wired_and_ingress_bw = @compute_wired_and_ingress_bw;
    sdn.compile_aligned_prefixes     = @compile_wbit_aligned_prefixes;
    sdn.compile_unaligned_cover      = @compile_unaligned_dyadic_cover;
    sdn.compile_switch_flow_table    = @compile_switch_flow_table;
    sdn.verify_packet_forwarding     = @simulate_switch_bitmask_match;
end

function tree = build_multicast_tree(topo, active_ap_indices, k_ap_vec)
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

function bw = compute_wired_link_bandwidths(topo, tree_list, flow_list, sdn_cfg)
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

function res = compute_wired_and_ingress_bw(topo, tree_list, flow_list, sdn_cfg, ...
        chi_tx_cap_vec, k_head_vec, B_in_bps, r_n2_vec)
    %COMPUTE_WIRED_AND_INGRESS_BW Evaluate Corollary 2-v2 ingress + core traffic & symbol load.
    S = numel(flow_list);
    if nargin < 5 || isempty(chi_tx_cap_vec)
        chi_tx_cap_vec = repmat(sdn_cfg.chi_tx_cap, 1, S);
    elseif isscalar(chi_tx_cap_vec)
        chi_tx_cap_vec = repmat(chi_tx_cap_vec, 1, S);
    end
    if nargin < 6 || isempty(k_head_vec)
        k_head_vec = repmat(sdn_cfg.k_head, 1, S);
    elseif isscalar(k_head_vec)
        k_head_vec = repmat(k_head_vec, 1, S);
    end
    if nargin < 7 || isempty(B_in_bps)
        B_in_bps = 1e9;
    end
    if nargin < 8 || isempty(r_n2_vec)
        r_n2_vec = zeros(1, S);
        for i = 1:S
            r_n2_vec(i) = flow_list(i).R_max;
        end
    elseif isscalar(r_n2_vec)
        r_n2_vec = repmat(r_n2_vec, 1, S);
    end

    bw_core = compute_wired_link_bandwidths(topo, tree_list, flow_list, sdn_cfg);
    n_stp_edges = nnz(topo.edges(:, 5) ~= 0);

    R_in_mode0 = zeros(1, S);
    R_in_mode1 = zeros(1, S);
    R_in_act   = zeros(1, S);
    R_in_n1    = zeros(1, S);
    R_in_n2    = zeros(1, S);

    sym_m0     = zeros(1, S);
    sym_m1     = zeros(1, S);
    rep_sym_m0 = zeros(1, S);
    rep_sym_m1 = zeros(1, S);

    for i = 1:S
        fl    = flow_list(i);
        tr    = tree_list(i);
        L_src = fl.S_src + sdn_cfg.L_oh_wire;
        L_fec = fl.S_fec + sdn_cfg.L_oh_wire;

        has_subs = ~isempty(tr.active_aps);
        k_root   = tr.k_max_sw(topo.v_src);

        % Mode 0: Black-Box Head-End Sender emits full K_pkt + R_max
        R_in_mode0(i) = (fl.K_pkt * L_src + fl.R_max * L_fec) / fl.T_w;
        sym_m0(i)     = (fl.K_pkt * fl.G_src + fl.R_max * fl.G_fec) / fl.T_w;
        rep_sym_m0(i) = (fl.R_max * fl.G_fec) / fl.T_w;

        % Mode 1: SDN-Signalled Sender emits C_i(min(L_max, k_root + k_head)) when A_i ~= empty
        if has_subs
            k_tx = min(fl.L_max, max(0, round(k_root + k_head_vec(i))));
            c_tx = fl.C_layers(k_tx + 1);
            R_in_mode1(i) = (fl.K_pkt * L_src + c_tx * L_fec) / fl.T_w;
            sym_m1(i)     = (fl.K_pkt * fl.G_src + c_tx * fl.G_fec) / fl.T_w;
            rep_sym_m1(i) = (c_tx * fl.G_fec) / fl.T_w;
        else
            R_in_mode1(i) = 0.0;
            sym_m1(i)     = 0.0;
            rep_sym_m1(i) = 0.0;
        end

        if chi_tx_cap_vec(i) ~= 0
            R_in_act(i) = R_in_mode1(i);
        else
            R_in_act(i) = R_in_mode0(i);
        end

        R_in_n1(i) = (fl.K_pkt * L_src + fl.r_static * L_fec) / fl.T_w;
        R_in_n2(i) = (fl.K_pkt * L_src + r_n2_vec(i) * L_fec) / fl.T_w;
    end

    res = bw_core;
    res.R_in_mode0_bps           = sum(R_in_mode0);
    res.R_in_mode1_bps           = sum(R_in_mode1);
    res.R_in_active_bps          = sum(R_in_act);
    res.R_in_n1_bps              = sum(R_in_n1);
    res.R_in_n2_bps              = sum(R_in_n2);
    res.total_n2_core_bps        = n_stp_edges * res.R_in_n2_bps;

    res.total_net_mode0_bps      = res.R_in_mode0_bps + bw_core.total_prune_bps;
    res.total_net_mode1_bps      = res.R_in_mode1_bps + bw_core.total_prune_bps;
    res.total_net_edge_bps       = res.R_in_mode0_bps + bw_core.total_edge_bps;
    res.total_net_n1_bps         = res.R_in_n1_bps    + bw_core.total_flood_bps;
    res.total_net_n2_bps         = res.R_in_n2_bps    + res.total_n2_core_bps;

    res.sym_per_sec_mode0        = sum(sym_m0);
    res.sym_per_sec_mode1        = sum(sym_m1);
    res.repair_sym_per_sec_mode0 = sum(rep_sym_m0);
    res.repair_sym_per_sec_mode1 = sum(rep_sym_m1);
    res.ingress_util_mode0       = res.R_in_mode0_bps / B_in_bps;
    res.ingress_util_mode1       = res.R_in_mode1_bps / B_in_bps;
end

function rules = compile_wbit_aligned_prefixes(Lambda_base, kappa, L_max, W_bits)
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
        error('sdn_tree_and_tcam_v2:AlignmentViolation', ...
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

            if bitand(val_q, low_wildcard) ~= uint64(0)
                error('sdn_tree_and_tcam_v2:OXMMaskPrerequisite', ...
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

function blocks = compile_unaligned_dyadic_cover(a_val, b_val, W_bits)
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

function sw_tables = compile_switch_flow_table(topo, tree, k_ap_vec, Lambda_base, L_max, W_bits)
    V = topo.num_switches;
    sw_tables = repmat(struct('in_tree', false, 'r_exact', 0, 'r_unaligned', 0, ...
        'r_aligned', 0, 'thresholds', [], 'fec_rules', []), 1, V);

    for v = 1:V
        if ~tree.in_tree_sw(v)
            continue;
        end
        sw_tables(v).in_tree = true;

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
        sw_tables(v).r_exact    = 1 + tree.k_max_sw(v);

        fec_rules = struct('priority', {}, 'val', {}, 'mask', {}, 'out_ports', {});
        r_unalign_cnt = 1;
        prev_k = 0;
        unaligned_base = double(Lambda_base) + 3;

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

            u_blks = compile_unaligned_dyadic_cover( ...
                unaligned_base + prev_k, unaligned_base + kd - 1, W_bits);
            r_unalign_cnt = r_unalign_cnt + numel(u_blks);
            prev_k = kd;
        end

        sw_tables(v).fec_rules   = fec_rules;
        sw_tables(v).r_aligned   = 1 + numel(fec_rules);
        sw_tables(v).r_unaligned = r_unalign_cnt;
    end
end

function out_ports = simulate_switch_bitmask_match(fec_rules, Lambda_base, layer_n)
    out_ports = {};
    if isempty(fec_rules)
        return;
    end
    pkt_hdr = uint64(Lambda_base) + uint64(layer_n - 1);

    prios = [fec_rules.priority];
    [~, ord] = sort(prios, 'descend');
    for idx = 1:numel(ord)
        rl = fec_rules(ord(idx));
        if bitand(pkt_hdr, rl.mask) == rl.val
            out_ports = rl.out_ports;
            return;
        end
    end
end
