function varargout = baselines_and_wired_v4(mode, varargin)
%BASELINES_AND_WIRED_V4 Wired SDN fabric, CIDR TCAM, and 17 baseline/ablation policies.
%
%   Supported call modes:
%     list = BASELINES_AND_WIRED_V4('list')
%     topo = BASELINES_AND_WIRED_V4('build_topology', scen)
%     out  = BASELINES_AND_WIRED_V4('run', scen, arch_id, codec_lut, ref_cache)
%
%   Implements shortest-path wired routing from head-end Sw1 over arbitrary
%   manifests (including optional WAN links), W=32 aligned dyadic CIDR popcount
%   TCAM counting with zero churn on codec switches (Propositions 4 and 7),
%   and stateful 900 s policies for all 15 canonical manifest architecture
%   variants plus 2 targeted ablations (17 total).
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    switch lower(strtrim(char(mode)))
        case 'list'
            varargout{1} = get_architecture_list();
        case 'build_topology'
            varargout{1} = build_wired_topology(varargin{1});
        case 'precompute_shared'
            varargout{1} = precompute_shared_state(varargin{1}, varargin{2});
        case 'run'
            varargout{1} = run_architecture(varargin{:});
        otherwise
            error('baselines_and_wired_v4:UnknownMode', 'Unknown mode "%s".', char(mode));
    end
end

% =============================================================================
% 1. CANONICAL 17 ARCHITECTURES (15 MANIFEST VARIANTS + 2 ABLATIONS)
% =============================================================================
function list = get_architecture_list()
    defs = { ...
        'bx_sdn_vnf',                  'Bx-SDN (VNF)',                      1, false; ...
        'bx_sdn_cooperative',          'Bx-SDN (Cooperative)',              2, false; ...
        'edge_only_sdn_drop',          'Edge-Only SDN Drop',                3, false; ...
        'unprotected_multicast',       'Unprotected Multicast',             4, false; ...
        'oracle_static_fec',           'Oracle Static FEC',                 5, false; ...
        'airtime_matched_static_fec',  'Airtime-Matched Static FEC',        6, false; ...
        'sender_adaptive_fec',         'Sender-Adaptive FEC',               7, false; ...
        'safec_layered_igmp',          'Receiver-Driven Layered FEC (SAFEC)', 8, false; ...
        'in_ap_m2u',                   'In-AP M2U',                         9, false; ...
        'per_layer_vlan',              'Per-Layer 802.1Q VLANs',           10, false; ...
        'per_ap_static_vlan',          'Per-AP 802.1Q VLANs',              10, false; ...
        'rfc5740_norm',                'RFC 5740 NORM',                    11, false; ...
        'hybrid_unicast_nack',         'Hybrid Unicast NACK',              11, false; ...
        'ieee80211aa_gcr_ur',          '802.11aa GCR-UR',                  12, false; ...
        'ieee80211aa_gcr_ba',          '802.11aa GCR-BA',                  12, false; ...
        'bx_sdn_vnf_aon',              'Bx-SDN (All-or-Nothing Decode)',    1, true;  ...
        'bx_sdn_cooperative_rtcpxr',   'Bx-SDN (RTCP-XR 96 B Feedback)',    2, true};
    n = size(defs, 1);
    list = repmat(struct('id', '', 'display_name', '', 'canonical_slot', 0, 'is_ablation', false), n, 1);
    for k = 1:n
        list(k).id             = defs{k, 1};
        list(k).display_name   = defs{k, 2};
        list(k).canonical_slot = defs{k, 3};
        list(k).is_ablation    = defs{k, 4};
    end
end

function meta = lookup_arch_meta(arch_id)
    list = get_architecture_list();
    key  = strtrim(char(arch_id));
    for k = 1:numel(list)
        if strcmpi(list(k).id, key)
            meta = list(k);
            return;
        end
    end
    error('baselines_and_wired_v4:UnknownArch', 'Unknown architecture "%s".', char(arch_id));
end

% =============================================================================
% 2. SHORTEST-PATH WIRED TOPOLOGY BUILDER FROM HEAD-END Sw1
% =============================================================================
function topo = build_wired_topology(scen)
    sw_names = {scen.switches.switch_id};
    n_sw     = numel(sw_names);
    A        = scen.A;
    src_idx  = find(strcmp(sw_names, 'Sw1'), 1, 'first');
    if isempty(src_idx)
        src_idx = 1;
    end

    core_mask = false(n_sw, 1);
    for v = 1:n_sw
        tr = lower(char(scen.switches(v).tier));
        if strcmp(tr, 'core') || strcmp(tr, 'spine')
            core_mask(v) = true;
        end
    end
    if ~any(core_mask)
        core_mask(src_idx) = true;
    end

    n_links   = numel(scen.links);
    edge_src  = zeros(n_links, 1);
    edge_dst  = zeros(n_links, 1);
    edge_is_ap = false(n_links, 1);
    edge_ap   = zeros(n_links, 1);
    edge_del  = zeros(n_links, 1);
    edge_len  = zeros(n_links, 1);

    ap_names = cell(A, 1);
    for j = 1:A
        ap_names{j} = sprintf('AP%d', scen.ap_ids(j));
    end

    for e = 1:n_links
        lk = scen.links(e);
        si = find(strcmp(sw_names, char(lk.src)), 1, 'first');
        di = find(strcmp(sw_names, char(lk.dst)), 1, 'first');
        if ~isempty(si)
            edge_src(e) = si;
        end
        if ~isempty(di)
            edge_dst(e) = di;
        else
            aj = find(strcmp(ap_names, char(lk.dst)), 1, 'first');
            if ~isempty(aj)
                edge_is_ap(e) = true;
                edge_ap(e)    = aj;
            end
        end
        edge_del(e) = double(lk.prop_delay_us) + 0.01;
        edge_len(e) = double(lk.length_m);
    end

    % Shortest-path tree from Sw1 across inter-switch links (directed, with undirected fallback)
    sw_edges = find(~edge_is_ap & edge_src > 0 & edge_dst > 0);
    dist     = inf(n_sw, 1);
    vis      = false(n_sw, 1);
    par_sw   = zeros(n_sw, 1);
    par_edge = zeros(n_sw, 1);
    dist(src_idx) = 0.0;

    for iter = 1:n_sw
        d_tmp = dist;
        d_tmp(vis) = Inf;
        [d_u, u] = min(d_tmp);
        if isinf(d_u)
            break;
        end
        vis(u) = true;
        out_e = sw_edges(edge_src(sw_edges) == u);
        for m = 1:numel(out_e)
            eid = out_e(m);
            vn  = edge_dst(eid);
            nd  = dist(u) + edge_del(eid);
            if nd < dist(vn)
                dist(vn)     = nd;
                par_sw(vn)   = u;
                par_edge(vn) = eid;
            end
        end
    end

    % Undirected fallback for any unreachable switch
    if any(isinf(dist))
        for iter = 1:n_sw
            if ~any(isinf(dist))
                break;
            end
            prog = false;
            for m = 1:numel(sw_edges)
                eid = sw_edges(m);
                su  = edge_src(eid);
                dv  = edge_dst(eid);
                if ~isinf(dist(su)) && isinf(dist(dv))
                    dist(dv) = dist(su) + edge_del(eid);
                    par_sw(dv) = su;
                    par_edge(dv) = eid;
                    prog = true;
                elseif ~isinf(dist(dv)) && isinf(dist(su))
                    dist(su) = dist(dv) + edge_del(eid);
                    par_sw(su) = dv;
                    par_edge(su) = eid;
                    prog = true;
                end
            end
            if ~prog
                break;
            end
        end
    end

    % Map each AP to its edge-to-AP access link & ancestor path from Sw1
    ap_acc_edge  = zeros(A, 1);
    ap_anc_edges = cell(A, 1);
    ap_anc_sw    = cell(A, 1);
    ap_hop_cnt   = zeros(A, 1);
    for j = 1:A
        e_hit = find(edge_is_ap & edge_ap == j, 1, 'first');
        if ~isempty(e_hit)
            ap_acc_edge(j) = e_hit;
        end
        cur = scen.ap_edge_sw_idx(j);
        sw_list = cur;
        e_list  = [];
        guard   = 0;
        while cur > 0 && cur ~= src_idx && guard < n_sw + 2
            pe = par_edge(cur);
            if pe > 0
                e_list(end + 1) = pe; %#ok<AGROW>
            end
            cur = par_sw(cur);
            if cur > 0
                sw_list(end + 1) = cur; %#ok<AGROW>
            end
            guard = guard + 1;
        end
        ap_anc_sw{j}    = fliplr(sw_list);
        ap_anc_edges{j} = fliplr(e_list);
        ap_hop_cnt(j)   = numel(e_list) + double(ap_acc_edge(j) > 0);
    end

    % Tree child switches & attached APs for each switch (for exact TCAM thresholds)
    sw_tree_child_sw = cell(n_sw, 1);
    sw_attached_aps  = cell(n_sw, 1);
    for v = 1:n_sw
        sw_tree_child_sw{v} = find(par_sw == v);
        sw_attached_aps{v}  = find(scen.ap_edge_sw_idx == v);
    end

    % Precompute descendant AP list per switch
    sw_desc_aps = cell(n_sw, 1);
    for j = 1:A
        anc = ap_anc_sw{j};
        for m = 1:numel(anc)
            v = anc(m);
            sw_desc_aps{v}(end + 1) = j;
        end
    end

    % Post-order traversal depth for tree aggregation
    sw_depth = zeros(n_sw, 1);
    for v = 1:n_sw
        cur = v;
        d_cnt = 0;
        while cur > 0 && cur ~= src_idx && d_cnt < n_sw + 2
            cur = par_sw(cur);
            d_cnt = d_cnt + 1;
        end
        sw_depth(v) = d_cnt;
    end
    [~, sw_postorder] = sort(sw_depth, 'descend');

    topo = struct();
    topo.n_sw             = n_sw;
    topo.n_links          = n_links;
    topo.src_idx          = src_idx;
    topo.core_sw_mask     = core_mask;
    topo.core_sw_indices  = find(core_mask);
    topo.edge_src         = edge_src;
    topo.edge_dst         = edge_dst;
    topo.edge_is_ap       = edge_is_ap;
    topo.edge_ap          = edge_ap;
    topo.edge_del_us      = edge_del;
    topo.edge_len_m       = edge_len;
    topo.parent_sw        = par_sw;
    topo.parent_edge      = par_edge;
    topo.ap_acc_edge      = ap_acc_edge;
    topo.ap_anc_edges     = ap_anc_edges;
    topo.ap_anc_sw        = ap_anc_sw;
    topo.ap_hop_cnt       = ap_hop_cnt;
    topo.sw_tree_child_sw = sw_tree_child_sw;
    topo.sw_attached_aps  = sw_attached_aps;
    topo.sw_desc_aps      = sw_desc_aps;
    topo.sw_postorder     = sw_postorder;
end

% =============================================================================
% 3. MAIN STATEFUL 900 s RUNNER FOR ANY OF THE 17 ARCHITECTURES
% =============================================================================
function out = run_architecture(scen, arch_id, codec_lut, ref_cache)
    if nargin < 4 || isempty(ref_cache)
        ref_cache = struct();
    end
    meta = lookup_arch_meta(arch_id);
    aid  = meta.id;

    S    = scen.S;
    A    = scen.A;
    T_ep = scen.T_ep;
    if isfield(ref_cache, 'topo') && ~isempty(ref_cache.topo)
        topo = ref_cache.topo;
    else
        topo = build_wired_topology(scen);
    end

    % Build shared per-(i,j,t) cohort & forwarding matrices once
    if isfield(ref_cache, 'shared') && ~isempty(ref_cache.shared)
        sh = ref_cache.shared;
    else
        sh = precompute_shared_state(scen, codec_lut);
    end

    % Architecture flags
    is_bx_core   = any(strcmp(aid, {'bx_sdn_vnf', 'bx_sdn_cooperative', 'bx_sdn_vnf_aon', 'bx_sdn_cooperative_rtcpxr'}));
    is_vnf_local = any(strcmp(aid, {'bx_sdn_vnf', 'bx_sdn_vnf_aon'}));
    is_coop      = any(strcmp(aid, {'bx_sdn_cooperative', 'bx_sdn_cooperative_rtcpxr'}));
    is_edge_only = strcmp(aid, 'edge_only_sdn_drop');
    partial_on   = any(strcmp(aid, {'bx_sdn_vnf', 'bx_sdn_cooperative', 'bx_sdn_cooperative_rtcpxr', 'edge_only_sdn_drop'}));
    use_cg_qc    = is_bx_core;
    use_rtcpxr   = strcmp(aid, 'bx_sdn_cooperative_rtcpxr');
    use_sdn_tcam = is_bx_core || is_edge_only;
    use_igmp_260 = ~use_sdn_tcam;

    % Compute static reference counts if needed
    r_oracle_st = zeros(S, T_ep);
    if strcmp(aid, 'oracle_static_fec')
        for i = 1:S
            r_max_i = 0;
            for t = 1:T_ep
                if scen.flow_active(i, t) == 0
                    continue;
                end
                act_j = find(sh.ap_has_sub(:, t));
                if ~isempty(act_j)
                    r_max_i = max(r_max_i, max(sh.r_req_prot(i, act_j, t)));
                end
            end
            r_oracle_st(i, :) = r_max_i;
        end
    end

    r_eq_st = zeros(S, T_ep);
    if strcmp(aid, 'airtime_matched_static_fec')
        if isfield(ref_cache, 'bx_sdn_vnf_mean_mc_rho') && ~isempty(ref_cache.bx_sdn_vnf_mean_mc_rho)
            target_mc_rho = ref_cache.bx_sdn_vnf_mean_mc_rho;
        else
            tmp_rc = struct('topo', topo, 'shared', sh);
            bx_tmp = run_architecture(scen, 'bx_sdn_vnf', codec_lut, tmp_rc);
            target_mc_rho = bx_tmp.mean_mc_rho;
        end
        r_eq_st = solve_airtime_matched_static(scen, sh, target_mc_rho);
    end

    % Shared curve cache & per-(i,j,t) state
    if isfield(ref_cache, 'curve_cache') && ~isempty(ref_cache.curve_cache)
        curve_cache = ref_cache.curve_cache;
    else
        curve_cache = containers.Map('KeyType', 'double', 'ValueType', 'any');
    end

    % Allocate per-epoch outputs (900 x 1)
    prot_pre_loss   = zeros(T_ep, 1);
    prot_blk_fail   = zeros(T_ep, 1);
    all_blk_fail    = zeros(T_ep, 1);
    post_pkt_pdr    = zeros(T_ep, 1);
    frame_pdr       = zeros(T_ep, 1);
    kf_pdr          = zeros(T_ep, 1);
    salv_pkts_s     = zeros(T_ep, 1);
    tot_uc_mbps     = zeros(T_ep, 1);
    cln_uc_mbps     = zeros(T_ep, 1);
    imp_uc_mbps     = zeros(T_ep, 1);
    wired_in_mbps   = zeros(T_ep, 1);
    wired_core_mbps = zeros(T_ep, 1);
    mean_core_tcam  = zeros(T_ep, 1);
    of_mods_s       = zeros(T_ep, 1);
    fb_kbps         = zeros(T_ep, 1);
    fb_air_pct      = zeros(T_ep, 1);
    p50_delay_ms    = zeros(T_ep, 1);
    p99_delay_ms    = zeros(T_ep, 1);
    rs256_frac      = zeros(T_ep, 1);
    codec_sw_ts     = zeros(T_ep, 1);
    sla_out_sec_ts  = zeros(T_ep, 1);
    mc_rho_acc      = 0.0;
    mc_rho_cnt      = 0;
    min_ap_rho_uc   = 1.0;

    % Guarded conformal state (M_hold = 4 s, T_90 = 8 s -> beta_dec = 1 - 10^(-1/8))
    M_hold       = 4;
    beta_dec     = 1.0 - 10.0 ^ (-1.0 / 8.0);
    dr_state     = zeros(S, A);
    l_peak_st    = zeros(S, A);
    z_clean_st   = zeros(S, A);
    prev_codec   = zeros(S, 1);
    r_vlan_buf   = zeros(S, A, 2); % 2 s MVRP propagation buffer
    r_safec_prev = zeros(S, A);    % 1 s IGMPv3 join/leave lag
    roam_rem_s   = zeros(scen.U, 1);
    prev_sw_sig  = cell(topo.n_sw, 1);
    for v = 1:topo.n_sw
        prev_sw_sig{v} = [];
    end

    % Detect WAN burst surge onsets (for 80 ms WAN-RTT outage deficit, Prop. 14 Part 4)
    wan_surge_t = false(T_ep, 1);
    if scen.has_wan
        for t = 2:T_ep
            if any(scen.ap_d_int(:, t) - scen.ap_d_int(:, t - 1) > 0.15)
                wan_surge_t(t) = true;
            end
        end
    end

    % Per-stream dynamic layer table (16 log-spaced layers covering 0..R_max)
    L_max = 16;
    C_tbl = cell(S, 1);
    R_max_st = zeros(S, T_ep);
    for i = 1:S
        k_pk_max = max(1, max(scen.flow_K_pkt(i, :)));
        rm_i = max(32, ceil(1.10 * k_pk_max));
        R_max_st(i, :) = rm_i;
        lsz = log_spaced_layers(rm_i, L_max);
        C_tbl{i} = [0, cumsum(lsz)];
    end

    % Forwarding masks (18 s soft-state lease vs 260 s RFC 3376 IGMPv3)
    if use_igmp_260
        fwd_ap = sh.igmp_fwd;
    else
        fwd_ap = sh.sdn_fwd;
    end

    % Precompute unicast clean/impaired AP masks (threshold d_int > 0.05)
    ap_is_imp = (scen.ap_d_int > 0.05);

    % Main 900-second epoch loop (t = 1..900 corresponds to t_sec = 0..899)
    wan_rtt_s  = scen.wan_rtt_ms * 1e-3;
    base_wire_ms = 2.0 + scen.wan_one_way_ms;
    n_core_sw  = numel(topo.core_sw_indices);

    for t = 1:T_ep
        act_flows = find(scen.flow_active(:, t) > 0);
        n_act_f   = numel(act_flows);
        if n_act_f == 0
            continue;
        end

        % ---------------------------------------------------------------------
        % A. Codec Selection (zero TCAM churn, Prop. 7)
        % ---------------------------------------------------------------------
        cur_codec = ones(S, 1);
        for fi = 1:n_act_f
            i = act_flows(fi);
            kp_i = scen.flow_K_pkt(i, t);
            r_est_i = max(1, round(kp_i * 0.15));
            cid = raptorq_rref_partial_v4('select_codec', kp_i, r_est_i, ...
                scen.streams(i).force_raptorq, prev_codec(i));
            if prev_codec(i) > 0 && cid ~= prev_codec(i)
                codec_sw_ts(t) = codec_sw_ts(t) + 1.0;
            end
            cur_codec(i)  = cid;
            prev_codec(i) = cid;
        end

        % ---------------------------------------------------------------------
        % B. Feedback Overhead (Proposition 13, O(1) saturation at K_target=30)
        % ---------------------------------------------------------------------
        rho_fb_ap = zeros(A, 1);
        bps_fb_ap = zeros(A, 1);
        for j = 1:A
            if scen.ap_power_on(j, t) == 0 || scen.ap_ue_count(j, t) == 0
                continue;
            end
            uj     = scen.ap_ue_count(j, t);
            p_trig = min(1.0, max(0.02, scen.ap_d_int(j, t)));
            r_fb_m = scen.ap_fb_phy_mbps(j, t);
            if use_rtcpxr
                fb_j = raptorq_rref_partial_v4('feedback', uj, p_trig, n_act_f, 'rtcp_xr_1s', r_fb_m);
            elseif is_bx_core || is_edge_only
                fb_j = raptorq_rref_partial_v4('feedback', uj, p_trig, n_act_f, 'et_udp', r_fb_m);
            elseif strcmp(aid, 'sender_adaptive_fec') || strcmp(aid, 'rfc5740_norm')
                fb_j = raptorq_rref_partial_v4('feedback', uj, p_trig, n_act_f, 'rtcp_xr_5s', r_fb_m);
            elseif strcmp(aid, 'per_layer_vlan') || strcmp(aid, 'per_ap_static_vlan')
                fb_j = raptorq_rref_partial_v4('feedback', uj, p_trig, n_act_f, 'et_udp', r_fb_m);
            elseif strcmp(aid, 'safec_layered_igmp')
                % IGMPv3 periodic membership report (~46 B @ 125 s/2 -> tiny control)
                fb_j = struct('rho_fb', 0.0001 * min(uj, 30), 'kbps', 0.01 * min(uj, 30));
            else
                fb_j = struct('rho_fb', 0.0, 'kbps', 0.0);
            end
            rho_fb_ap(j) = fb_j.rho_fb;
            bps_fb_ap(j) = fb_j.kbps;
        end
        fb_kbps(t) = sum(bps_fb_ap);
        act_ap_now = find(scen.ap_power_on(:, t) > 0 & scen.ap_ue_count(:, t) > 0);
        if ~isempty(act_ap_now)
            fb_air_pct(t) = 100.0 * mean(rho_fb_ap(act_ap_now));
        end

        % ---------------------------------------------------------------------
        % C. Per-(flow, AP) Repair Count & Layer Selection
        % ---------------------------------------------------------------------
        r_tx_mat  = zeros(S, A); % repair packets transmitted (or source-equiv symbols for packed)
        k_tx_mat  = zeros(S, A); % layer index 0..L_max
        shed_mask = false(S, A); % true if Policy CG-QC sheds elastic carousel stream at congested AP
        extra_rho_ap = zeros(A, 1); % non-FEC overhead (M2U, NACK, GCR-BA polling, GCR-UR)

        for j = 1:A
            if scen.ap_power_on(j, t) == 0
                continue;
            end
            di  = scen.ap_d_int(j, t);
            to  = scen.ap_T_on_ms(j, t) * 1e-3;
            cc  = scen.ap_cca(j, t);
            uj  = scen.ap_ue_count(j, t);
            rho_int_j = cc * di;
            rho_adm_j = scen.rho_admin_ap(j);
            a_avail_j = max(0.0, 1.0 - rho_int_j - rho_adm_j - rho_fb_ap(j));
            rho_bar_j = max(0.0, min(0.80, (1.0 - 0.08) * a_avail_j - 0.20));

            if is_bx_core || is_edge_only
                k_qc_j   = zeros(n_act_f, 1);
                rho_src_j = zeros(n_act_f, 1);
                rho_k_cells = cell(n_act_f, 1);
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    kp_i = scen.flow_K_pkt(i, t);
                    tw_i = scen.streams(i).T_w_sec;
                    tau_s_eff = eff_deduct_s(scen.tau_mc_src_pkt(i, j), cc, di, to);
                    tau_r_eff = eff_deduct_s(scen.tau_mc_rep_pkt(i, j), cc, di, to);
                    rho_src_j(fi) = kp_i * tau_s_eff / tw_i;
                    if ~fwd_ap(j, t)
                        rho_k_cells{fi} = 0.0;
                        continue;
                    end
                    C_vec = C_tbl{i};
                    lq_ij = sh.l_q_prot(i, j, t);
                    r_b   = sh.r_req_prot(i, j, t);
                    % Conformal guarded update (M_hold=4, T_90=8)
                    dr_cur = dr_state(i, j);
                    r_req  = min(R_max_st(i, t), max(0, r_b + ceil(dr_cur)));
                    k_sel  = find_layer_idx(C_vec, r_req);
                    k_qc_j(fi) = k_sel;
                    k_arr = 0:k_sel;
                    pr_i  = scen.rep_pack_ratio(i);
                    rep_pkts_arr = ceil(C_vec(k_arr + 1) ./ pr_i);
                    rho_k_cells{fi} = rho_src_j(fi) + (rep_pkts_arr .* tau_r_eff) ./ tw_i;

                    % Update l_peak & clean streak for uncongested pass-through
                    l_pk = max(l_peak_st(i, j), lq_ij);
                    l_peak_st(i, j) = l_pk;
                end

                if use_cg_qc && fwd_ap(j, t)
                    qc_sum = 0.0;
                    for fi = 1:n_act_f
                        qc_sum = qc_sum + rho_k_cells{fi}(end);
                    end
                    if qc_sum <= rho_bar_j + 1e-12
                        k_cg_j = k_qc_j;
                        is_cong_j = false;
                    else
                        is_cong_j = true;
                        [k_cg_j, shed_f] = solve_cg_qc_ap_dp( ...
                            scen, sh, act_flows, j, t, k_qc_j, rho_src_j, rho_k_cells, rho_bar_j, C_tbl);
                        for fi = 1:n_act_f
                            if shed_f(fi)
                                shed_mask(act_flows(fi), j) = true;
                            end
                        end
                    end
                else
                    k_cg_j = k_qc_j;
                    is_cong_j = false;
                end

                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if ~fwd_ap(j, t)
                        continue;
                    end
                    C_vec = C_tbl{i};
                    if shed_mask(i, j)
                        k_tx_mat(i, j) = 0;
                        r_tx_mat(i, j) = 0;
                    else
                        k_tx_mat(i, j) = k_cg_j(fi);
                        r_tx_mat(i, j) = C_vec(k_cg_j(fi) + 1);
                    end
                    % Conformal step + conditional anti-windup freeze (Prop. 2 & 3)
                    lq_ij = sh.l_q_prot(i, j, t);
                    eps_i = scen.streams(i).eps_blk;
                    [m_chk, curve_cache] = eval_curve_cached(curve_cache, codec_lut, scen.flow_K_pkt(i, t), ...
                        scen.g_sym(i), r_tx_mat(i, j), lq_ij, cur_codec(i), partial_on);
                    eb_g  = m_chk.p_blk_fail;
                    aw_fr = is_cong_j && (k_cg_j(fi) < k_qc_j(fi)) && (eb_g > eps_i);
                    if ~aw_fr
                        dr_t = dr_state(i, j);
                        if (l_peak_st(i, j) - lq_ij) >= 0.04
                            dr_t = max(0.0, dr_t) * 0.5;
                            l_peak_st(i, j) = lq_ij;
                            z_clean_st(i, j) = 0;
                        end
                        if eb_g <= eps_i
                            z_clean_st(i, j) = z_clean_st(i, j) + 1;
                        else
                            z_clean_st(i, j) = 0;
                        end
                        chi_dec = double(z_clean_st(i, j) >= M_hold && eb_g <= eps_i);
                        dr_dec  = (1.0 - chi_dec * beta_dec) * max(0.0, dr_t);
                        kappa_c = 1.0 * eps_i * max(1.0, R_max_st(i, t));
                        step_c  = (kappa_c / eps_i) * (eb_g - eps_i);
                        dr_state(i, j) = min(R_max_st(i, t), max(0.0, dr_dec + step_c));
                    end
                end

            elseif strcmp(aid, 'unprotected_multicast')
                % r = 0 everywhere

            elseif strcmp(aid, 'oracle_static_fec')
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if fwd_ap(j, t)
                        r_tx_mat(i, j) = r_oracle_st(i, t);
                    end
                end

            elseif strcmp(aid, 'airtime_matched_static_fec')
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if fwd_ap(j, t)
                        r_tx_mat(i, j) = r_eq_st(i, t);
                    end
                end

            elseif strcmp(aid, 'sender_adaptive_fec')
                act_aps_t = find(sh.ap_has_sub(:, t));
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if isempty(act_aps_t)
                        r_env = 0;
                    else
                        r_env = max(sh.r_req_prot(i, act_aps_t, t));
                    end
                    if fwd_ap(j, t)
                        r_tx_mat(i, j) = r_env;
                    end
                end

            elseif strcmp(aid, 'safec_layered_igmp')
                % Per-AP max_u (NO outlier rejection -> poisoned by -91 dBm outliers!) + 1 s IGMP lag
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if fwd_ap(j, t)
                        l_w = sh.l_max_raw(j, t);
                        r_cur = raptorq_rref_partial_v4('min_repair', codec_lut, ...
                            scen.flow_K_pkt(i, t), scen.g_sym(i), l_w, ...
                            scen.streams(i).eps_blk, R_max_st(i, t), cur_codec(i));
                        if t == 1
                            r_tx_mat(i, j) = r_cur;
                        else
                            r_tx_mat(i, j) = r_safec_prev(i, j);
                        end
                        r_safec_prev(i, j) = r_cur;
                    else
                        r_safec_prev(i, j) = 0;
                    end
                end

            elseif strcmp(aid, 'per_layer_vlan')
                % 2.0 s MVRP propagation lag on layer changes
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if fwd_ap(j, t)
                        r_cur = sh.r_req_prot(i, j, t);
                        if t <= 2
                            r_use = r_cur;
                        else
                            r_use = r_vlan_buf(i, j, 2);
                        end
                        r_vlan_buf(i, j, 2) = r_vlan_buf(i, j, 1);
                        r_vlan_buf(i, j, 1) = r_cur;
                        r_tx_mat(i, j) = r_use;
                    end
                end

            elseif strcmp(aid, 'per_ap_static_vlan')
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if fwd_ap(j, t)
                        r_tx_mat(i, j) = sh.r_req_prot(i, j, t);
                    end
                end

            elseif strcmp(aid, 'rfc5740_norm')
                % Global max AP + union target eps_blk / max(1, U_j) + NACK suppression rounds
                act_aps_t = find(sh.ap_has_sub(:, t));
                u_tot_max = max(1, max(scen.ap_ue_count(act_aps_t, t)));
                n_nack    = min(u_tot_max, max(1.0, 2.5 * log(u_tot_max + 1.0)));
                cyc_nack  = fb_nack_cycle_s(48.0, scen.ap_fb_phy_mbps(j, t));
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if ~fwd_ap(j, t)
                        continue;
                    end
                    kp_i = scen.flow_K_pkt(i, t);
                    tw_i = scen.streams(i).T_w_sec;
                    l_env = max(sh.l_q_prot(i, act_aps_t, t));
                    eps_u = scen.streams(i).eps_blk / max(1.0, u_tot_max);
                    r_nrm = raptorq_rref_partial_v4('min_repair', codec_lut, ...
                        kp_i, scen.g_sym(i), l_env, eps_u, R_max_st(i, t), cur_codec(i));
                    r_tx_mat(i, j) = r_nrm;
                    p_miss_any = 1.0 - (1.0 - min(0.99, l_env)) ^ max(1, min(uj, 30));
                    extra_rho_ap(j) = extra_rho_ap(j) + (p_miss_any * n_nack * cyc_nack) / tw_i;
                end

            elseif strcmp(aid, 'in_ap_m2u')
                % RFC 6085 / DMS: source replicated as unicast per STA (r_tx = 0, extra_rho = M2U)
                if uj > 0
                    m_jt = scen.ue_active(:, t) & (scen.ue_ap(:, t) == j);
                    r_ues_bps = max(6.5e6, scen.ue_uc_reff_clean(m_jt, t) .* 1e6);
                    tot_src_bps = sum(scen.flow_bitrate_mbps(act_flows, t)) * 1e6;
                    extra_rho_ap(j) = sum(tot_src_bps ./ r_ues_bps);
                end

            elseif strcmp(aid, 'hybrid_unicast_nack')
                % Raw multicast source (r = 0) + selective per-UE NACK & unicast retx top-up
                if uj > 0
                    m_jt   = scen.ue_active(:, t) & (scen.ue_ap(:, t) == j);
                    l_ues  = min(0.95, scen.ue_loss(m_jt, t));
                    r_ues  = max(6.5e6, scen.ue_uc_reff_clean(m_jt, t) .* 1e6);
                    t_nack = fb_nack_cycle_s(48.0, scen.ap_fb_phy_mbps(j, t));
                    rho_top = 0.0;
                    for fi = 1:n_act_f
                        i    = act_flows(fi);
                        kp_i = scen.flow_K_pkt(i, t);
                        tw_i = scen.streams(i).T_w_sec;
                        pl_b = scen.streams(i).L_src_app_bytes * 8.0;
                        p_any = 1.0 - (1.0 - l_ues) .^ kp_i;
                        e_exp = kp_i .* l_ues;
                        rho_top = rho_top + sum(p_any .* t_nack + e_exp .* (pl_b ./ r_ues)) / tw_i;
                    end
                    extra_rho_ap(j) = rho_top;
                end

            elseif strcmp(aid, 'ieee80211aa_gcr_ur')
                % Unsolicited retries N_UR = 2 -> 3x source airtime (2 extra copies)
                if fwd_ap(j, t)
                    for fi = 1:n_act_f
                        i    = act_flows(fi);
                        kp_i = scen.flow_K_pkt(i, t);
                        tw_i = scen.streams(i).T_w_sec;
                        ts_e = eff_deduct_s(scen.tau_mc_src_pkt(i, j), cc, di, to);
                        extra_rho_ap(j) = extra_rho_ap(j) + 2.0 * (kp_i * ts_e / tw_i);
                    end
                end

            elseif strcmp(aid, 'ieee80211aa_gcr_ba')
                % BAR (24 B) + SIFS + BA (32 B) sequential poll per STA + union retx mult
                if uj > 0
                    tau_bar  = 20e-6 + 4e-6 * ceil((22 + 24 * 8) / (24e6 * 4e-6));
                    tau_ba   = 20e-6 + 4e-6 * ceil((22 + 32 * 8) / (24e6 * 4e-6));
                    tau_poll = eff_deduct_s(tau_bar + 32e-6 + tau_ba, cc, di, to);
                    m_jt     = scen.ue_active(:, t) & (scen.ue_ap(:, t) == j);
                    l_ref    = min(0.95, max(0.005, median(scen.ue_loss(m_jt, t))));
                    mv       = 0:12;
                    u_mult   = sum(1.0 - (1.0 - (l_ref .^ mv)) .^ uj);
                    rho_p    = 0.0;
                    rho_ret  = 0.0;
                    for fi = 1:n_act_f
                        i    = act_flows(fi);
                        kp_i = scen.flow_K_pkt(i, t);
                        tw_i = scen.streams(i).T_w_sec;
                        ts_e = eff_deduct_s(scen.tau_mc_src_pkt(i, j), cc, di, to);
                        n_rd = max(1, ceil(kp_i / 16));
                        rho_p   = rho_p + (uj * n_rd * tau_poll) / tw_i;
                        rho_ret = rho_ret + max(0.0, u_mult - 1.0) * (kp_i * ts_e / tw_i);
                    end
                    extra_rho_ap(j) = rho_p + rho_ret;
                end
            end
        end

        % ---------------------------------------------------------------------
        % D. Wireless Airtime Budget, Queue Overflow Loss, & Zone Unicast Goodput
        % ---------------------------------------------------------------------
        rho_mc_ap = zeros(A, 1);
        l_q_ap    = zeros(A, 1);
        for j = 1:A
            if scen.ap_power_on(j, t) == 0
                continue;
            end
            di = scen.ap_d_int(j, t);
            to = scen.ap_T_on_ms(j, t) * 1e-3;
            cc = scen.ap_cca(j, t);
            rho_int_j = cc * di;
            rho_adm_j = scen.rho_admin_ap(j);
            rho_cap_j = max(0.01, 1.0 - rho_int_j - rho_adm_j - rho_fb_ap(j));

            rho_m_j = 0.0;
            if ~strcmp(aid, 'in_ap_m2u')
                for fi = 1:n_act_f
                    i = act_flows(fi);
                    if fwd_ap(j, t) && ~shed_mask(i, j)
                        kp_i = scen.flow_K_pkt(i, t);
                        tw_i = scen.streams(i).T_w_sec;
                        pr_i = scen.rep_pack_ratio(i);
                        r_pk = ceil(r_tx_mat(i, j) / pr_i);
                        ts_e = eff_deduct_s(scen.tau_mc_src_pkt(i, j), cc, di, to);
                        tr_e = eff_deduct_s(scen.tau_mc_rep_pkt(i, j), cc, di, to);
                        rho_m_j = rho_m_j + (kp_i * ts_e + r_pk * tr_e) / tw_i;
                    end
                end
            end
            rho_raw_j = rho_m_j + extra_rho_ap(j);
            if rho_raw_j > rho_cap_j
                l_q_ap(j) = 1.0 - rho_cap_j / rho_raw_j;
            end
            rho_mc_ap(j) = min(rho_cap_j, rho_raw_j);
            rho_uc_j     = max(0.0, 1.0 - rho_int_j - rho_adm_j - rho_fb_ap(j) - rho_raw_j);
            if scen.ap_ue_count(j, t) > 0 && rho_uc_j < min_ap_rho_uc
                min_ap_rho_uc = rho_uc_j;
            end
            bw_uc_j      = rho_uc_j * scen.ap_R_eff_uc_mbps(j, t);
            tot_uc_mbps(t) = tot_uc_mbps(t) + bw_uc_j;
            if ap_is_imp(j, t)
                imp_uc_mbps(t) = imp_uc_mbps(t) + bw_uc_j;
            else
                cln_uc_mbps(t) = cln_uc_mbps(t) + bw_uc_j;
            end
            if fwd_ap(j, t)
                mc_rho_acc = mc_rho_acc + rho_raw_j;
                mc_rho_cnt = mc_rho_cnt + 1;
            end
        end

        % ---------------------------------------------------------------------
        % E. Delivery Reliability, Partial Recovery, & Latency Metrics
        % ---------------------------------------------------------------------
        sum_pre = 0.0; sum_pbf = 0.0; sum_abf = 0.0;
        sum_pp  = 0.0; sum_fr  = 0.0; sum_kf  = 0.0;
        sum_sv  = 0.0;
        cnt_p   = 0;   cnt_a   = 0;
        any_wireless_sla_breach = false;
        any_wan_sla_breach      = false;
        n_rs_blk = 0;
        d50_acc = 0.0; d99_acc = 0.0; d_cnt = 0;

        % Update VLAN roaming countdown timers (1.5 s per-layer, 3.0 s per-AP)
        if strcmp(aid, 'per_layer_vlan')
            roam_rem_s = max(0.0, roam_rem_s - 1.0);
            roam_rem_s(scen.ue_edge_sw_changed(:, t)) = 1.5;
        elseif strcmp(aid, 'per_ap_static_vlan')
            roam_rem_s = max(0.0, roam_rem_s - 1.0);
            roam_rem_s(scen.ue_edge_sw_changed(:, t)) = 3.0;
        end

        wan_deficit_now = scen.has_wan && wan_surge_t(t) && ...
            (is_coop || strcmp(aid, 'sender_adaptive_fec') || strcmp(aid, 'rfc5740_norm'));

        for j = 1:A
            if scen.ap_power_on(j, t) == 0
                continue;
            end
            m_all = scen.ue_active(:, t) & (scen.ue_ap(:, t) == j);
            if ~any(m_all)
                continue;
            end
            l_all_rf = scen.ue_loss(m_all, t);
            out_all  = scen.ue_outlier_on(m_all, t) | (l_all_rf >= 0.85);
            l_all    = 1.0 - (1.0 - l_q_ap(j)) .* (1.0 - l_all_rf);
            n_a_j    = numel(l_all);
            no_pos   = find(~out_all);
            if isempty(no_pos)
                l_no_sorted = [];
            else
                [l_no_sorted, ord_no] = sort(l_all(no_pos), 'ascend');
                no_pos = no_pos(ord_no);
            end

            % Fractional VLAN roaming break active on edge-switch change
            roam_brk = 0.0;
            if strcmp(aid, 'per_layer_vlan') || strcmp(aid, 'per_ap_static_vlan')
                roam_brk = sum(min(1.0, roam_rem_s(m_all))) / n_a_j;
            end

            for fi = 1:n_act_f
                i     = act_flows(fi);
                kp_i  = scen.flow_K_pkt(i, t);
                gs_i  = scen.g_sym(i);
                tw_i  = scen.streams(i).T_w_sec;
                eps_i = scen.streams(i).eps_blk;
                gam_i = scen.streams(i).gamma_target;
                cid_i = cur_codec(i);
                if cid_i == 1
                    n_rs_blk = n_rs_blk + 1;
                end

                % Protected gamma_i-subcohort indices within m_all (Prop. 2 & Eq. cum_outage)
                if isempty(no_pos)
                    prot_idx = [];
                    l_prot   = [];
                    n_p_j    = 0;
                else
                    n_p_j    = max(1, min(numel(no_pos), ceil(gam_i * numel(no_pos))));
                    prot_idx = no_pos(1:n_p_j);
                    l_prot   = l_no_sorted(1:n_p_j);
                end

                if shed_mask(i, j)
                    % Elastic carousel deferred one cycle to preserve 20% unicast floor
                    sum_pre = sum_pre + sum(l_prot);
                    sum_pbf = sum_pbf + n_p_j;
                    sum_abf = sum_abf + n_a_j;
                    cnt_p   = cnt_p + n_p_j;
                    cnt_a   = cnt_a + n_a_j;
                    d50_acc = d50_acc + n_p_j * (base_wire_ms + tw_i * 1e3);
                    d99_acc = d99_acc + n_p_j * (base_wire_ms + tw_i * 1.5e3);
                    d_cnt   = d_cnt + n_p_j;
                    if n_p_j > 0
                        any_wireless_sla_breach = true;
                    end
                    continue;
                end

                if strcmp(aid, 'in_ap_m2u') || strcmp(aid, 'hybrid_unicast_nack')
                    if l_q_ap(j) <= 1e-6
                        pbf_a = zeros(n_a_j, 1);
                        pp_a  = ones(n_a_j, 1);
                        fr_a  = ones(n_a_j, 1);
                        kf_a  = ones(n_a_j, 1);
                    else
                        pbf_a = (1.0 - (1.0 - l_q_ap(j)) ^ kp_i) .* ones(n_a_j, 1);
                        pp_a  = (1.0 - l_q_ap(j)) .* ones(n_a_j, 1);
                        fr_a  = ((1.0 - l_q_ap(j)) ^ min(kp_i, 4)) .* ones(n_a_j, 1);
                        kf_a  = ((1.0 - l_q_ap(j)) ^ min(kp_i, 12)) .* ones(n_a_j, 1);
                    end
                    sv_p  = 0.0;
                    pbf_p = pbf_a(prot_idx);
                    pp_p  = pp_a(prot_idx);
                    fr_p  = fr_a(prot_idx);
                    kf_p  = kf_a(prot_idx);
                    extra_d50 = 2.0 + 15.0 * min(1.0, rho_mc_ap(j));
                    extra_d99 = 8.0 + 45.0 * min(1.0, rho_mc_ap(j)) + 150.0 * l_q_ap(j);
                    if strcmp(aid, 'hybrid_unicast_nack')
                        extra_d99 = extra_d99 + 12.0;
                    end
                elseif strcmp(aid, 'ieee80211aa_gcr_ur')
                    beta_c  = 0.25;
                    kap     = beta_c / (1.0 - beta_c);
                    p_pkt_a = l_all .* ((l_all + kap) ./ (1.0 + kap)) .* ((l_all + 2.0 * kap) ./ (1.0 + 2.0 * kap));
                    pbf_a = 1.0 - (1.0 - p_pkt_a) .^ kp_i;
                    pp_a  = 1.0 - p_pkt_a;
                    fr_a  = (1.0 - p_pkt_a) .^ min(kp_i, 4);
                    kf_a  = (1.0 - p_pkt_a) .^ min(kp_i, 12);
                    pbf_p = pbf_a(prot_idx);
                    pp_p  = pp_a(prot_idx);
                    fr_p  = fr_a(prot_idx);
                    kf_p  = kf_a(prot_idx);
                    sv_p  = 0.0;
                    extra_d50 = 1.5;
                    extra_d99 = 6.0 + 100.0 * l_q_ap(j);
                elseif strcmp(aid, 'ieee80211aa_gcr_ba')
                    if l_q_ap(j) <= 1e-6
                        p_pkt_a = zeros(n_a_j, 1);
                    else
                        p_pkt_a = l_q_ap(j) .* ones(n_a_j, 1);
                    end
                    pbf_a = 1.0 - (1.0 - p_pkt_a) .^ kp_i;
                    pp_a  = 1.0 - p_pkt_a;
                    fr_a  = (1.0 - p_pkt_a) .^ min(kp_i, 4);
                    kf_a  = (1.0 - p_pkt_a) .^ min(kp_i, 12);
                    pbf_p = pbf_a(prot_idx);
                    pp_p  = pp_a(prot_idx);
                    fr_p  = fr_a(prot_idx);
                    kf_p  = kf_a(prot_idx);
                    sv_p  = 0.0;
                    poll_ms = min(200.0, 0.35 * scen.ap_ue_count(j, t));
                    extra_d50 = 0.5 * poll_ms;
                    extra_d99 = poll_ms + 120.0 * l_q_ap(j);
                else
                    r_use = r_tx_mat(i, j);
                    [m_all_c, curve_cache] = eval_curve_cached(curve_cache, codec_lut, kp_i, gs_i, ...
                        r_use, l_all, cid_i, partial_on);
                    pbf_a = m_all_c.p_blk_fail;
                    pp_a  = m_all_c.pkt_pdr;
                    fr_a  = m_all_c.frame_pdr;
                    kf_a  = m_all_c.kf_pdr;
                    sv_a  = m_all_c.salv_pkts;
                    pbf_p = pbf_a(prot_idx);
                    pp_p  = pp_a(prot_idx);
                    fr_p  = fr_a(prot_idx);
                    kf_p  = kf_a(prot_idx);
                    sv_p  = sum(sv_a(prot_idx)) / tw_i;

                    % Apply VLAN roaming break
                    if roam_brk > 0.0
                        pbf_p = min(1.0, pbf_p + 0.5 * roam_brk);
                        pp_p  = max(0.0, pp_p * (1.0 - 0.5 * roam_brk));
                        pbf_a(prot_idx) = pbf_p;
                    end
                    if n_p_j > 0 && mean(pbf_p) > eps_i
                        any_wireless_sla_breach = true;
                    end
                    % Apply WAN-RTT deficit slice on sudden burst onset (Prop. 14 Part 4)
                    if wan_deficit_now && j == 2
                        n_def_blk = ceil(wan_rtt_s / tw_i);
                        frac_def  = min(1.0, (n_def_blk * tw_i) / 1.0);
                        pbf_p = max(pbf_p, frac_def * 0.50);
                        pbf_a(prot_idx) = pbf_p;
                        if ~is_vnf_local && n_p_j > 0 && mean(pbf_p) > eps_i
                            any_wan_sla_breach = true;
                        end
                    end

                    % Latency (Proposition 8 zero-hold pass-through)
                    l_med_p = 0.0;
                    if n_p_j > 0
                        l_med_p = median(l_prot);
                    end
                    cpu_ms = 0.15;
                    if cid_i == 2
                        cpu_ms = 0.35;
                    end
                    if l_med_p < 0.50
                        extra_d50 = 0.0;
                    else
                        extra_d50 = 0.5 * tw_i * 1e3 + cpu_ms;
                    end
                    if l_med_p < 0.01 && r_use == 0
                        extra_d99 = 0.0;
                    elseif r_use == 0
                        extra_d99 = tw_i * 1e3;
                    else
                        extra_d99 = tw_i * 1e3 + 2.0 + cpu_ms;
                    end
                    if strcmp(aid, 'rfc5740_norm')
                        extra_d50 = extra_d50 + 20.0;
                        extra_d99 = extra_d99 + 65.0; % 45 ms GRTT + 20 ms hold-off
                    end
                    if roam_brk > 0.0
                        extra_d99 = extra_d99 + 300.0 * roam_brk;
                    end
                end

                sum_pre = sum_pre + sum(l_prot);
                sum_pbf = sum_pbf + sum(pbf_p);
                sum_abf = sum_abf + sum(pbf_a);
                sum_pp  = sum_pp  + sum(pp_p);
                sum_fr  = sum_fr  + sum(fr_p);
                sum_kf  = sum_kf  + sum(kf_p);
                sum_sv  = sum_sv  + sv_p;
                cnt_p   = cnt_p + n_p_j;
                cnt_a   = cnt_a + n_a_j;
                d50_acc = d50_acc + n_p_j * (base_wire_ms + extra_d50);
                d99_acc = d99_acc + n_p_j * (base_wire_ms + extra_d99);
                d_cnt   = d_cnt + n_p_j;

                if (strcmp(aid, 'in_ap_m2u') || strcmp(aid, 'hybrid_unicast_nack') || ...
                        strcmp(aid, 'ieee80211aa_gcr_ur') || strcmp(aid, 'ieee80211aa_gcr_ba')) && ...
                        n_p_j > 0 && mean(pbf_p) > eps_i
                    any_wireless_sla_breach = true;
                end
            end
        end

        if cnt_p > 0
            prot_pre_loss(t) = sum_pre / cnt_p;
            prot_blk_fail(t) = sum_pbf / cnt_p;
            post_pkt_pdr(t)  = sum_pp  / cnt_p;
            frame_pdr(t)     = sum_fr  / cnt_p;
            kf_pdr(t)        = sum_kf  / cnt_p;
            salv_pkts_s(t)   = sum_sv;
        end
        if cnt_a > 0
            all_blk_fail(t)  = sum_abf / cnt_a;
        end
        if d_cnt > 0
            p50_delay_ms(t) = d50_acc / d_cnt;
            p99_delay_ms(t) = d99_acc / d_cnt;
        end
        if n_act_f > 0
            rs256_frac(t) = n_rs_blk / (n_act_f * max(1, numel(act_ap_now)));
        end
        if any_wireless_sla_breach
            sla_out_sec_ts(t) = 1.0;
        elseif any_wan_sla_breach
            sla_out_sec_ts(t) = min(1.0, wan_rtt_s);
        end

        % ---------------------------------------------------------------------
        % F. Wired Fabric Traffic (Ingress + Core/Edge), TCAM, & FlowMod Churn
        % ---------------------------------------------------------------------
        [w_in, w_core, core_tcam, mod_cnt, prev_sw_sig] = compute_wired_tcam_epoch( ...
            scen, topo, aid, act_flows, t, fwd_ap(:, t), r_tx_mat, k_tx_mat, ...
            shed_mask, R_max_st(:, t), is_bx_core, is_coop, is_edge_only, use_sdn_tcam, prev_sw_sig);
        wired_in_mbps(t)   = w_in;
        wired_core_mbps(t) = w_core;
        if n_core_sw > 0
            mean_core_tcam(t) = core_tcam / n_core_sw;
        end
        of_mods_s(t) = mod_cnt;
    end

    % Compute prunedWiredSavingsMbps relative to edge_only_sdn_drop reference
    if strcmp(aid, 'edge_only_sdn_drop')
        edge_ref = wired_core_mbps;
    elseif isfield(ref_cache, 'edge_only_wired_core_mbps') && ~isempty(ref_cache.edge_only_wired_core_mbps)
        edge_ref = ref_cache.edge_only_wired_core_mbps;
    else
        tmp_rc = struct('topo', topo, 'shared', sh);
        eo_tmp = run_architecture(scen, 'edge_only_sdn_drop', codec_lut, tmp_rc);
        edge_ref = eo_tmp.wired_core_mbps;
    end
    pruned_save_mbps = edge_ref - wired_core_mbps;

    out = struct();
    out.arch_id                 = aid;
    out.display_name            = meta.display_name;
    out.protectedPreFecLoss     = prot_pre_loss;
    out.protectedPostFecBlkFail = prot_blk_fail;
    out.allCohortPostFecBlkFail = all_blk_fail;
    out.postFecPktPdr           = post_pkt_pdr;
    out.framePdr                = frame_pdr;
    out.keyframePdr             = kf_pdr;
    out.partialSalvagedPktsPerSec = salv_pkts_s;
    out.totalUnicastMbps        = tot_uc_mbps;
    out.cleanZoneUnicastMbps    = cln_uc_mbps;
    out.impairedZoneUnicastMbps = imp_uc_mbps;
    out.wiredIngressMbps        = wired_in_mbps;
    out.wiredCoreMbps           = wired_core_mbps;
    out.prunedWiredSavingsMbps  = pruned_save_mbps;
    out.meanCoreTcamRules       = mean_core_tcam;
    out.openFlowModsPerSec      = of_mods_s;
    out.feedbackKbps            = fb_kbps;
    out.feedbackAirtimePct      = fb_air_pct;
    out.multicastP50DelayMs     = p50_delay_ms;
    out.multicastP99DelayMs     = p99_delay_ms;
    out.rs256BlockFrac          = rs256_frac;
    out.codecSwitches           = codec_sw_ts;
    out.slaOutageSec            = sla_out_sec_ts;
    out.mean_mc_rho             = mc_rho_acc / max(1, mc_rho_cnt);
    out.wired_core_mbps         = wired_core_mbps;
    out.min_ap_rho_uc_pct       = 100.0 * min_ap_rho_uc;
end

% =============================================================================
% 4. SHARED PRECOMPUTATION (IGMP 260 s vs 18 s LEASE, WILKS + BURST RANK)
% =============================================================================
function sh = precompute_shared_state(scen, codec_lut)
    S    = scen.S;
    A    = scen.A;
    T_ep = scen.T_ep;

    ap_has_sub = false(A, T_ep);
    for j = 1:A
        ap_has_sub(j, :) = (scen.ap_power_on(j, :) > 0) & (scen.ap_ue_count(j, :) > 0);
    end

    % Track dead-branch overhang: Bx-SDN 18 s lease vs RFC 3376 IGMPv3 260 s
    sdn_fwd  = false(A, T_ep);
    igmp_fwd = false(A, T_ep);
    silent_cnt = zeros(A, 1);
    ever_had_sub = false(A, 1);
    % Warmup state at t = 0: APs with initial subscribers at t=0 start subscribed
    for j = 1:A
        if ap_has_sub(j, 1)
            ever_had_sub(j) = true;
        end
    end
    for t = 1:T_ep
        for j = 1:A
            if scen.ap_power_on(j, t) == 0
                sdn_fwd(j, t)  = false;
                igmp_fwd(j, t) = false;
                silent_cnt(j)  = 9999;
                continue;
            end
            if ap_has_sub(j, t)
                sdn_fwd(j, t)   = true;
                igmp_fwd(j, t)  = true;
                silent_cnt(j)   = 0;
                ever_had_sub(j) = true;
            elseif ever_had_sub(j)
                silent_cnt(j) = silent_cnt(j) + 1;
                sdn_fwd(j, t)  = (silent_cnt(j) <= 18);
                igmp_fwd(j, t) = (silent_cnt(j) <= 260);
            end
        end
    end

    l_q_prot   = zeros(S, A, T_ep);
    l_max_raw  = zeros(A, T_ep);
    r_req_prot = zeros(S, A, T_ep);
    r_cache    = containers.Map('KeyType', 'double', 'ValueType', 'double');

    for t = 1:T_ep
        act_flows = find(scen.flow_active(:, t) > 0);
        for j = 1:A
            if ~ap_has_sub(j, t)
                continue;
            end
            m_jt = scen.ue_active(:, t) & (scen.ue_ap(:, t) == j);
            l_all = scen.ue_loss(m_jt, t);
            l_max_raw(j, t) = max(l_all);
            out_m = scen.ue_outlier_on(m_jt, t) | (l_all >= 0.85);
            l_ok  = sort(l_all(~out_m));
            if isempty(l_ok)
                continue;
            end
            n_ok = numel(l_ok);
            for fi = 1:numel(act_flows)
                i     = act_flows(fi);
                kp_i  = scen.flow_K_pkt(i, t);
                gs_i  = scen.g_sym(i);
                eps_i = scen.streams(i).eps_blk;
                gam_i = scen.streams(i).gamma_target;
                % Wilks upper-confidence order index over reporting cohort (capped at 30)
                n_rep = min(n_ok, 30);
                if n_ok > 30
                    pi_fb = 30.0 / n_ok;
                    k_ord = wilks_idx(n_rep, gam_i, pi_fb);
                    idx_sel = min(n_ok, max(1, round(k_ord * (n_ok / n_rep))));
                else
                    k_ord = wilks_idx(n_ok, gam_i, 1.0);
                    idx_sel = k_ord;
                end
                lq = l_ok(idx_sel);
                l_q_prot(i, j, t) = lq;

                rm_i = max(32, ceil(1.10 * kp_i));
                lq_bin = round(lq * 500) / 500;
                eps_idx = round(-log10(max(1e-12, eps_i)));
                ckey = double(kp_i) * 1e8 + double(gs_i) * 1e6 + double(round(lq_bin * 1000)) * 1e2 + double(eps_idx) * 2 + double(scen.streams(i).force_raptorq);
                if isKey(r_cache, ckey)
                    r_base = r_cache(ckey);
                else
                    cid_i = raptorq_rref_partial_v4('select_codec', kp_i, round(kp_i * 0.15), ...
                        scen.streams(i).force_raptorq, 0);
                    r_base = raptorq_rref_partial_v4('min_repair', codec_lut, ...
                        kp_i, gs_i, lq_bin, eps_i, rm_i, cid_i);
                    r_cache(ckey) = r_base;
                end
                % Lemma 1 CTMC burst-dispersion margin (only when hidden burst active)
                di = scen.ap_d_int(j, t);
                cc = scen.ap_cca(j, t);
                r_burst = 0;
                if cc == 0 && di > 0.05
                    t_on = scen.ap_T_on_ms(j, t) * 1e-3;
                    t_off = max(1e-6, t_on * (1.0 - di) / di);
                    nu = 1.0 / t_on + 1.0 / t_off;
                    dt_pkt = scen.streams(i).T_w_sec / max(1, kp_i);
                    rho_c = exp(-nu * dt_pkt);
                    if rho_c > 0.05
                        disp_fac = 1.0 + 0.35 * rho_c;
                        var_iid  = max(1e-6, kp_i * lq * (1.0 - lq));
                        z_t = sqrt(max(1.0, -2.0 * log(max(1e-12, eps_i))));
                        r_burst = ceil((sqrt(disp_fac) - 1.0) * sqrt(var_iid) * z_t);
                    end
                end
                r_req_prot(i, j, t) = min(rm_i, r_base + r_burst);
            end
        end
    end

    sh = struct( ...
        'ap_has_sub', ap_has_sub, ...
        'sdn_fwd',    sdn_fwd, ...
        'igmp_fwd',   igmp_fwd, ...
        'l_q_prot',   l_q_prot, ...
        'l_max_raw',  l_max_raw, ...
        'r_req_prot', r_req_prot);
end

function k_ord = wilks_idx(n_rep, gamma, pi_fb)
    if pi_fb >= 1.0 - 1e-12
        k_ord = min(n_rep, max(1, ceil((n_rep + 1) * gamma)));
    else
        k_ord = n_rep;
        for r = 1:n_rep
            if betainc(1.0 - gamma, n_rep - r + 1, r) >= 0.95
                k_ord = r;
                break;
            end
        end
    end
end

% =============================================================================
% 5. POLICY CG-QC EXACT BELLMAN MCKP DP (PROPOSITION 3)
% =============================================================================
function [k_cg, shed_f] = solve_cg_qc_ap_dp( ...
        scen, sh, act_flows, j, t, k_qc_j, rho_src_j, rho_k_cells, rho_bar_j, C_tbl)
    P = numel(act_flows);
    shed_f = false(P, 1);
    delta_rho = 0.002;
    A_max = max(0, floor(rho_bar_j / delta_rho));

    % Check if source traffic alone exceeds rho_bar_j (exp_v4_4 exposed overload!)
    src_sum = sum(rho_src_j);
    if src_sum > rho_bar_j
        % Shed lowest-priority elastic carousels first to strictly hold 20% unicast floor
        prio = zeros(P, 1);
        for fi = 1:P
            wt = lower(scen.streams(act_flows(fi)).workload_type);
            if contains(wt, 'twin')
                prio(fi) = 4;
            elseif contains(wt, 'lidar') || contains(wt, 'telemetry')
                prio(fi) = 3;
            elseif contains(wt, 'video') || contains(wt, 'interactive')
                prio(fi) = 2;
            else
                prio(fi) = 1;
            end
        end
        [~, ord] = sort(prio, 'ascend');
        rem_src  = src_sum;
        for oi = 1:P
            if rem_src <= rho_bar_j
                break;
            end
            idx = ord(oi);
            shed_f(idx) = true;
            rem_src = rem_src - rho_src_j(idx);
        end
        % Zero budget left for repair layers on active admitted flows unless slack remains
        k_cg = zeros(P, 1);
        slack = max(0.0, rho_bar_j - rem_src);
        for oi = P:-1:1
            idx = ord(oi);
            if shed_f(idx) || k_qc_j(idx) == 0
                continue;
            end
            rc = rho_k_cells{idx} - rho_src_j(idx);
            best_k = 0;
            for k = 1:k_qc_j(idx)
                if rc(k + 1) <= slack
                    best_k = k;
                end
            end
            k_cg(idx) = best_k;
            slack = slack - rc(best_k + 1);
        end
        return;
    end

    % Standard Bellman MCKP DP across admitted flows (k in 0..k_qc_j(fi))
    cost_c = cell(P, 1);
    val_c  = cell(P, 1);
    for fi = 1:P
        i = act_flows(fi);
        kp_i = scen.flow_K_pkt(i, t);
        lq_i = max(0.001, sh.l_q_prot(i, j, t));
        wt   = lower(scen.streams(i).workload_type);
        w_p  = 1.0;
        if contains(wt, 'twin')
            w_p = 4.0;
        elseif contains(wt, 'lidar') || contains(wt, 'telemetry')
            w_p = 2.5;
        elseif contains(wt, 'video')
            w_p = 1.8;
        end
        rk = rho_k_cells{fi};
        cost_c{fi} = ceil(rk ./ delta_rho);
        C_vec = C_tbl{i};
        v_arr = zeros(1, k_qc_j(fi) + 1);
        for k = 0:k_qc_j(fi)
            ck = C_vec(k + 1);
            p_pass = betainc(max(1e-6, min(1.0 - 1e-6, 1.0 - lq_i)), kp_i, ck + 1);
            v_arr(k + 1) = w_p * p_pass - 1e-6 * k;
        end
        val_c{fi} = v_arr;
    end

    neg_inf = -1e18;
    dp     = repmat(neg_inf, P + 1, A_max + 1);
    choice = zeros(P + 1, A_max + 1);
    dp(1, 1) = 0.0;
    for fi = 1:P
        vp = val_c{fi};
        cp = cost_c{fi};
        prev_r = dp(fi, :);
        next_r = repmat(neg_inf, 1, A_max + 1);
        next_c = zeros(1, A_max + 1);
        for k = 0:k_qc_j(fi)
            c = cp(k + 1);
            v = vp(k + 1);
            if c > A_max
                continue;
            end
            src_col = 1:(A_max + 1 - c);
            dst_col = (c + 1):(A_max + 1);
            cand    = prev_r(src_col) + v;
            better  = (prev_r(src_col) > -1e17) & (cand > next_r(dst_col));
            if any(better)
                uc = dst_col(better);
                next_r(uc) = cand(better);
                next_c(uc) = k;
            end
        end
        dp(fi + 1, :)     = next_r;
        choice(fi + 1, :) = next_c;
    end
    [~, best_col] = max(dp(P + 1, :));
    k_cg = zeros(P, 1);
    cur_b = best_col - 1;
    if cur_b < 0 || dp(P + 1, best_col) <= -1e17
        return;
    end
    for fi = P:-1:1
        ks = choice(fi + 1, cur_b + 1);
        k_cg(fi) = ks;
        cur_b = cur_b - cost_c{fi}(ks + 1);
    end
end

% =============================================================================
% 6. WIRED TRAFFIC, W=32 DYADIC CIDR POPCOUNT TCAM, & MAKE-BEFORE-BREAK DIFF
% =============================================================================
function [w_in_mbps, w_core_mbps, core_tcam_tot, mod_cnt, sw_sig_out] = compute_wired_tcam_epoch( ...
        scen, topo, aid, act_flows, t, fwd_ap_t, r_tx_mat, k_tx_mat, ...
        shed_mask, r_max_t, is_bx_core, is_coop, is_edge_only, use_sdn_tcam, prev_sw_sig)
    n_sw = topo.n_sw;
    w_in_bps   = 0.0;
    w_core_bps = 0.0;
    sw_sig_out = prev_sw_sig;
    core_tcam_tot = 0;
    mod_cnt = 0;

    is_per_ap_vlan = strcmp(aid, 'per_ap_static_vlan');
    is_m2u_wired   = any(strcmp(aid, {'in_ap_m2u', 'hybrid_unicast_nack', 'unprotected_multicast', ...
        'ieee80211aa_gcr_ur', 'ieee80211aa_gcr_ba'}));

    % Per-switch rule counts & fast numeric signature hashes
    n_af          = numel(act_flows);
    sw_has_flow   = false(n_af, n_sw);
    sw_tcam_rules = ones(n_sw, 1); % Base priority-1 224.0.0.0/4 -> DROP entry
    sw_sig_hash   = zeros(n_sw, 1);

    for fi = 1:n_af
        i    = act_flows(fi);
        kp_i = scen.flow_K_pkt(i, t);
        tw_i = scen.streams(i).T_w_sec;
        ws_b = scen.wire_src_bits(i);
        wr_b = scen.wire_rep_bits(i);
        pr_i = scen.rep_pack_ratio(i);

        act_aps = find(fwd_ap_t & ~shed_mask(i, :)');
        if isempty(act_aps)
            continue;
        end

        if is_per_ap_vlan
            % Separate dedicated VLAN trunk per (stream, AP) -> Theta(A) blow-up
            for ai = 1:numel(act_aps)
                j = act_aps(ai);
                r_pk = ceil(r_tx_mat(i, j) / pr_i);
                bps_j = (kp_i * ws_b + r_pk * wr_b) / tw_i;
                w_in_bps   = w_in_bps + bps_j;
                w_core_bps = w_core_bps + topo.ap_hop_cnt(j) * bps_j;
            end
            continue;
        end

        % Shared multicast tree from Sw1
        r_max_pk = ceil(r_max_t(i) / pr_i);
        if is_bx_core
            if is_coop
                k_root = max(k_tx_mat(i, act_aps));
                r_root = max(r_tx_mat(i, act_aps));
                r_in_pk = ceil(min(r_max_t(i), r_root + max(2, round(0.05 * kp_i))) / pr_i);
                if k_root == 0 && r_root == 0
                    r_in_pk = 0;
                end
            else
                r_in_pk = r_max_pk;
            end
        elseif is_edge_only
            r_in_pk = r_max_pk;
        elseif is_m2u_wired
            r_in_pk = 0;
        else
            r_in_pk = ceil(max(r_tx_mat(i, act_aps)) / pr_i);
        end
        w_in_bps = w_in_bps + (kp_i * ws_b + r_in_pk * wr_b) / tw_i;

        % Edge-to-AP access links
        for ai = 1:numel(act_aps)
            j = act_aps(ai);
            if is_m2u_wired
                r_j_pk = 0;
            else
                r_j_pk = ceil(r_tx_mat(i, j) / pr_i);
            end
            w_core_bps = w_core_bps + (kp_i * ws_b + r_j_pk * wr_b) / tw_i;
        end

        % Propagate max repair count & layer upward along shortest-path tree
        r_sw_max = zeros(n_sw, 1);
        k_sw_max = zeros(n_sw, 1);
        in_sw    = false(n_sw, 1);
        for ai = 1:numel(act_aps)
            j = act_aps(ai);
            if is_m2u_wired
                rj = 0; kj = 0;
            elseif is_edge_only
                rj = r_max_t(i); kj = 16;
            else
                rj = r_tx_mat(i, j); kj = k_tx_mat(i, j);
            end
            anc = topo.ap_anc_sw{j};
            for m = 1:numel(anc)
                v = anc(m);
                in_sw(v) = true;
                if rj > r_sw_max(v)
                    r_sw_max(v) = rj;
                end
                if kj > k_sw_max(v)
                    k_sw_max(v) = kj;
                end
            end
        end
        sw_has_flow(fi, :) = in_sw';

        % Inter-switch tree links (parent -> child)
        for v = 1:n_sw
            if in_sw(v) && topo.parent_edge(v) > 0
                rv_pk = ceil(r_sw_max(v) / pr_i);
                w_core_bps = w_core_bps + (kp_i * ws_b + rv_pk * wr_b) / tw_i;
            end
        end

        % Exact W=32 aligned dyadic CIDR popcount TCAM rules (Prop. 4)
        if use_sdn_tcam
            for v = 1:n_sw
                if ~in_sw(v)
                    continue;
                end
                if is_edge_only && topo.core_sw_mask(v)
                    sw_tcam_rules(v) = sw_tcam_rules(v) + 1;
                    sw_sig_hash(v)   = mod(sw_sig_hash(v) * 131 + i * 17 + 99, 1e13);
                else
                    reqs = [];
                    ch_sw = topo.sw_tree_child_sw{v};
                    for m = 1:numel(ch_sw)
                        wc = ch_sw(m);
                        if in_sw(wc)
                            reqs(end + 1) = k_sw_max(wc); %#ok<AGROW>
                        end
                    end
                    att_ap = topo.sw_attached_aps{v};
                    for m = 1:numel(att_ap)
                        ja = att_ap(m);
                        if fwd_ap_t(ja) && ~shed_mask(i, ja)
                            reqs(end + 1) = k_tx_mat(i, ja); %#ok<AGROW>
                        end
                    end
                    pos_k = unique(reqs(reqs > 0));
                    n_r = 1;
                    h_acc = i * 31 + 1;
                    for d = 1:numel(pos_k)
                        n_r = n_r + popcount_u32(pos_k(d));
                        h_acc = mod(h_acc * 37 + pos_k(d) + 3, 1e11);
                    end
                    sw_tcam_rules(v) = sw_tcam_rules(v) + n_r;
                    sw_sig_hash(v)   = mod(sw_sig_hash(v) * 131 + h_acc, 1e13);
                end
            end
        end
    end

    if use_sdn_tcam
        core_tcam_tot = sum(sw_tcam_rules(topo.core_sw_indices));
        for v = 1:n_sw
            prev_h = prev_sw_sig{v};
            cur_h  = sw_sig_hash(v);
            if isempty(prev_h)
                mod_cnt = mod_cnt + sw_tcam_rules(v);
                sw_sig_out{v} = cur_h;
            elseif cur_h ~= prev_h
                mod_cnt = mod_cnt + max(1, nnz(sw_has_flow(:, v)));
                sw_sig_out{v} = cur_h;
            end
        end
    end

    w_in_mbps   = w_in_bps / 1e6;
    w_core_mbps = w_core_bps / 1e6;
end

% =============================================================================
% 7. SMALL UTILITIES
% =============================================================================
function cnt = popcount_u32(val)
    x = uint32(max(0, round(val)));
    cnt = 0;
    while x > 0
        cnt = cnt + double(bitand(x, uint32(1)));
        x = bitshift(x, -1);
    end
end

function layers = log_spaced_layers(R_max, L_max)
    if R_max <= L_max
        layers = ones(1, max(1, R_max));
        return;
    end
    edges = round(logspace(0, log10(R_max), L_max + 1));
    edges(1) = 0;
    edges(end) = R_max;
    for k = 2:(L_max + 1)
        if edges(k) <= edges(k - 1)
            edges(k) = edges(k - 1) + 1;
        end
    end
    if edges(end) > R_max
        edges = round(linspace(0, R_max, L_max + 1));
    end
    layers = diff(edges);
end

function k_sel = find_layer_idx(C_vec, r_req)
    k_sel = numel(C_vec) - 1;
    for k = 0:(numel(C_vec) - 1)
        if C_vec(k + 1) >= r_req
            k_sel = k;
            return;
        end
    end
end

function tau_eff = eff_deduct_s(tau, chi_CCA, d_int, T_on_s)
    if chi_CCA == 0 || d_int <= 0.0
        tau_eff = tau;
    elseif d_int >= 1.0
        tau_eff = 0.0;
    else
        t_on  = max(1e-6, T_on_s);
        t_off = max(1e-6, t_on * (1.0 - d_int) / d_int);
        nu    = 1.0 / t_on + 1.0 / t_off;
        integ = (1.0 - exp(-nu * tau)) / nu;
        tau_eff = (1.0 - d_int) * tau + d_int * integ;
    end
end

function cyc_s = fb_nack_cycle_s(pld_bytes, r_phy_mbps)
    n_sym = ceil((22.0 + 528.0 + pld_bytes * 8.0) / (r_phy_mbps * 1e6 * 4e-6));
    tau_ack = 28e-6;
    cyc_s = 34e-6 + 7.5 * 9e-6 + 36e-6 + n_sym * 4e-6 + 16e-6 + tau_ack;
end

function [m, cache] = eval_curve_cached(cache, codec_lut, kp, gs, r_pk, l_vec, cid, partial_on)
    key = double(kp) * 1e8 + double(gs) * 1e6 + double(r_pk) * 10.0 + double(cid);
    if isKey(cache, key)
        cv = cache(key);
    else
        cv = raptorq_rref_partial_v4('eval_curve', codec_lut, kp, gs, r_pk, cid);
        cache(key) = cv;
    end
    idx = min(501, max(1, 1 + round(double(l_vec) .* 500.0)));
    if partial_on
        m = struct( ...
            'p_blk_fail', cv.p_fail(idx), ...
            'pkt_pdr',    cv.pkt_part(idx), ...
            'frame_pdr',  cv.fr_part(idx), ...
            'kf_pdr',     cv.kf_part(idx), ...
            'salv_pkts',  cv.salv_pkt(idx));
    else
        m = struct( ...
            'p_blk_fail', cv.p_fail(idx), ...
            'pkt_pdr',    cv.pkt_aon(idx), ...
            'frame_pdr',  cv.fr_aon(idx), ...
            'kf_pdr',     cv.kf_aon(idx), ...
            'salv_pkts',  zeros(size(idx)));
    end
end

function r_eq_mat = solve_airtime_matched_static(scen, sh, target_mc_rho)
    S    = scen.S;
    A    = scen.A;
    T_ep = scen.T_ep;
    lo = 0.0;
    hi = 0.90;
    for iter = 1:14
        fr  = 0.5 * (lo + hi);
        acc = 0.0;
        cnt = 0;
        for t = 1:T_ep
            af = find(scen.flow_active(:, t) > 0);
            for j = 1:A
                if ~sh.igmp_fwd(j, t) || scen.ap_power_on(j, t) == 0
                    continue;
                end
                di = scen.ap_d_int(j, t);
                to = scen.ap_T_on_ms(j, t) * 1e-3;
                cc = scen.ap_cca(j, t);
                rm = 0.0;
                for fi = 1:numel(af)
                    i = af(fi);
                    kp = scen.flow_K_pkt(i, t);
                    tw = scen.streams(i).T_w_sec;
                    rq = ceil(round(fr * kp) / scen.rep_pack_ratio(i));
                    rm = rm + (kp * eff_deduct_s(scen.tau_mc_src_pkt(i, j), cc, di, to) + ...
                               rq * eff_deduct_s(scen.tau_mc_rep_pkt(i, j), cc, di, to)) / tw;
                end
                acc = acc + rm;
                cnt = cnt + 1;
            end
        end
        if acc / max(1, cnt) < target_mc_rho
            lo = fr;
        else
            hi = fr;
        end
    end
    best_frac = 0.5 * (lo + hi);
    r_eq_mat = zeros(S, T_ep);
    for i = 1:S
        r_eq_mat(i, :) = round(best_frac .* scen.flow_K_pkt(i, :));
    end
end
