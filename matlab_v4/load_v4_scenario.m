function scen = load_v4_scenario(exp_id, seed_id, opts)
%LOAD_V4_SCENARIO Load and precompute 900 s dynamic CRN scenario for Bx-SDN v4.
%
%   scen = LOAD_V4_SCENARIO(exp_id, seed_id, opts) loads the scenario manifest
%   and per-seed CRN timeline JSON from scenarios_v4/timelines/ and precomputes
%   all 900 x 1 s epoch arrays (t = 0..899, plus 15 s warmup initial state at
%   t = 0): 3D UE trajectories, active masks, AP associations with powered-off
%   failover and 1 s handover flags, 3GPP TR 38.901 InH-MixedOffice 3D path
%   loss (5.24 GHz), ITU-R P.1238 slab loss, deterministic hash-seeded
%   Gudmundson correlated shadowing, distance-scaled Nakagami-m fading,
%   2-state CTMC overlap, outlier loss overrides, per-UE adaptive MIMO PHY
%   selection (802.11ax/ac), Proposition 5 saturated unicast A-MPDU goodput,
%   and Proposition 13 FECFRAME packet timings.
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    if nargin < 3 || isempty(opts)
        opts = struct();
    end
    ns3_subset_only  = logical(get_field_or(opts, 'ns3_subset_only', false));
    scale_A_override = get_field_or(opts, 'scale_A_override', []);
    timelines_dir    = char(get_field_or(opts, 'timelines_dir', ...
        '/home/mr14aco/SDN_WiFi_Multicast_FEC/scenarios_v4/timelines'));

    if isnumeric(exp_id)
        exp_num = round(double(exp_id));
        exp_str = sprintf('exp_v4_%d', exp_num);
    else
        exp_str = char(exp_id);
        parsed  = sscanf(exp_str, 'exp_v4_%d');
        if isempty(parsed)
            error('load_v4_scenario:InvalidExpId', 'Cannot parse exp_id "%s".', exp_str);
        end
        exp_num = parsed(1);
    end
    seed_num = round(double(seed_id));

    manifest_path = fullfile(timelines_dir, sprintf('%s_manifest.json', exp_str));
    seed_path     = fullfile(timelines_dir, exp_str, sprintf('seed_%d.json', seed_num));
    manifest      = jsondecode(fileread(manifest_path));
    seed_data     = jsondecode(fileread(seed_path));

    T_ep = 900;
    t_ep = (0:(T_ep - 1))';

    % =========================================================================
    % 1. Topology, APs, Streams, & Optional Symmetric Clos Scaling (exp_v4_2)
    % =========================================================================
    topo_raw    = manifest.topology;
    topo_floors = double(get_field_or(topo_raw, 'floors', 1));
    wan_raw     = get_field_or(topo_raw, 'wan_link', []);
    if isempty(wan_raw) || ~isstruct(wan_raw)
        wan_rtt_ms     = 0.0;
        wan_one_way_ms = 0.0;
        has_wan        = false;
    else
        wan_rtt_ms     = double(get_field_or(wan_raw, 'rtt_ms', 0.0));
        wan_one_way_ms = double(get_field_or(wan_raw, 'one_way_delay_ms', 0.5 * wan_rtt_ms));
        has_wan        = (wan_rtt_ms > 0.0);
    end

    use_scale_A = ~isempty(scale_A_override) && isnumeric(scale_A_override) && scale_A_override > 0;
    if use_scale_A
        A_target = max(2, round(double(scale_A_override)));
        [switches, links, aps, ap_d_int, ap_T_on_ms, ap_cca, ap_power_on, ues_raw] = ...
            build_scaled_clos_scenario(manifest, seed_data, A_target, T_ep);
        topo_floors = 1;
    else
        switches = normalize_struct_list(topo_raw.switches);
        links    = normalize_struct_list(topo_raw.links);
        aps      = normalize_struct_list(topo_raw.aps);
        A_cnt    = numel(aps);

        ap_d_int    = zeros(A_cnt, T_ep);
        ap_T_on_ms  = zeros(A_cnt, T_ep);
        ap_cca      = zeros(A_cnt, T_ep);
        ap_power_on = ones(A_cnt, T_ep);
        for j = 1:A_cnt
            ap_key = sprintf('AP%d', round(double(aps(j).ap_id)));
            atl    = seed_data.ap_timelines.(ap_key);
            ap_d_int(j, :)    = reshape(double(atl.d_int(1:T_ep)), 1, T_ep);
            ap_T_on_ms(j, :)  = reshape(double(atl.T_on_ms(1:T_ep)), 1, T_ep);
            ap_cca(j, :)      = reshape(double(atl.cca_sensed(1:T_ep)), 1, T_ep);
            ap_power_on(j, :) = reshape(double(atl.ap_power_on(1:T_ep)), 1, T_ep);
        end
        ues_raw = seed_data.ues;
    end

    A = numel(aps);
    ap_ids   = zeros(A, 1);
    ap_xyz   = zeros(A, 3);
    ap_tx_dbm = zeros(A, 1);
    ap_floor = zeros(A, 1);
    ap_edge_sw_id = cell(A, 1);
    ap_phy_spec = cell(A, 1);
    ap_nss_max  = zeros(A, 1);
    ap_mc_phy_bps = zeros(A, 1);

    sw_names = {switches.switch_id};
    ap_edge_sw_idx = zeros(A, 1);
    for j = 1:A
        ap_ids(j)        = round(double(aps(j).ap_id));
        ap_xyz(j, :)     = [double(aps(j).x_m), double(aps(j).y_m), double(aps(j).z_m)];
        ap_tx_dbm(j)     = double(get_field_or(aps(j), 'tx_power_dbm', 20.0));
        ap_floor(j)      = round(double(get_field_or(aps(j), 'floor', 1)));
        ap_edge_sw_id{j} = char(aps(j).edge_switch);
        sw_hit           = find(strcmp(sw_names, ap_edge_sw_id{j}), 1, 'first');
        if isempty(sw_hit)
            ap_edge_sw_idx(j) = 1;
        else
            ap_edge_sw_idx(j) = sw_hit;
        end
        nss_j = max(1, round(double(get_field_or(aps(j), 'spatial_streams', 4))));
        phy_j = char(get_field_or(aps(j), 'phy', '802.11ax'));
        ap_phy_spec{j}   = get_wifi_spec_v4(phy_j, nss_j);
        ap_nss_max(j)    = nss_j;
        ap_mc_phy_bps(j) = ap_phy_spec{j}.R_phy_mc;
    end

    ap_id_to_idx = zeros(max(ap_ids), 1);
    for j = 1:A
        ap_id_to_idx(ap_ids(j)) = j;
    end

    % Parse streams (heterogeneous fields -> handle both cell and struct arrays)
    n_stream_raw = numel(manifest.streams);
    S = n_stream_raw;
    streams = repmat(struct('stream_id', 0, 'name', '', 'workload_type', '', ...
        'payload_bytes', 0, 'S_sym_bytes', 0, 'm_pack', 1, 'T_w_sec', 0.2, ...
        'eps_blk', 1e-3, 'gamma_target', 0.95, 'nominal_mbps', 0.0, ...
        'force_raptorq', false, 'adui_oh_bytes', 0, 's_k', 1, 'g_sym', 1, ...
        'rep_pack_ratio', 1, 'L_src_app_bytes', 0, 'L_rep_app_bytes', 0, ...
        'wire_src_bits', 0, 'wire_rep_bits', 0), S, 1);

    flow_bitrate_mbps = zeros(S, T_ep);
    flow_active       = zeros(S, T_ep);
    flow_K_pkt        = zeros(S, T_ep);
    flow_K_sym        = zeros(S, T_ep);
    L_oh_wire_bits    = (14 + 4 + 20 + 8) * 8; % Ethernet + 802.1Q + IPv4 + UDP (46 B)

    for i = 1:S
        st_raw = get_elem(manifest.streams, i);
        sid    = round(double(st_raw.stream_id));
        pl_b   = round(double(st_raw.payload_bytes));
        sym_b  = round(double(st_raw.S_sym_bytes));
        m_pk   = max(1, round(double(st_raw.m_pack)));
        tw_s   = double(st_raw.T_w_sec);
        is_chk = (sym_b < pl_b);
        adui_b = 3 * double(is_chk);
        if is_chk
            s_k_i = ceil((adui_b + pl_b) / sym_b);
            g_i   = max(1, floor(pl_b / sym_b));
            pack_ratio_i = 1;
        else
            s_k_i = 1;
            g_i   = 1;
            pack_ratio_i = m_pk;
        end
        l_src_app = pl_b + 4;             % Proposition 13: +4 B source FEC trailer
        l_rep_app = min(1472, 8 + m_pk * sym_b); % Proposition 13: +8 B repair header
        force_rq  = logical(get_field_or(st_raw, 'k_sym_gt_255', false));

        streams(i).stream_id       = sid;
        streams(i).name            = char(st_raw.name);
        streams(i).workload_type   = char(st_raw.workload_type);
        streams(i).payload_bytes   = pl_b;
        streams(i).S_sym_bytes     = sym_b;
        streams(i).m_pack          = m_pk;
        streams(i).T_w_sec         = tw_s;
        streams(i).eps_blk         = double(st_raw.eps_blk);
        streams(i).gamma_target    = double(st_raw.gamma_target);
        streams(i).nominal_mbps    = double(st_raw.nominal_mbps);
        streams(i).force_raptorq   = force_rq;
        streams(i).adui_oh_bytes   = adui_b;
        streams(i).s_k             = s_k_i;
        streams(i).g_sym           = g_i;
        streams(i).rep_pack_ratio  = pack_ratio_i;
        streams(i).L_src_app_bytes = l_src_app;
        streams(i).L_rep_app_bytes = l_rep_app;
        streams(i).wire_src_bits   = (l_src_app * 8) + L_oh_wire_bits;
        streams(i).wire_rep_bits   = (l_rep_app * 8) + L_oh_wire_bits;

        fl_key = sprintf('S%d', sid);
        ftl    = seed_data.flow_timelines.(fl_key);
        br_vec = reshape(double(ftl.bitrate_mbps(1:T_ep)), 1, T_ep);
        ac_vec = reshape(double(ftl.active(1:T_ep)) > 0, 1, T_ep);
        flow_bitrate_mbps(i, :) = br_vec;
        flow_active(i, :)       = double(ac_vec);
        k_vec = ceil((br_vec .* 1e6 .* tw_s) ./ (pl_b * 8.0));
        k_vec(~ac_vec) = 0;
        k_vec(ac_vec & k_vec < 1) = 1;
        flow_K_pkt(i, :) = k_vec;
        flow_K_sym(i, :) = k_vec .* s_k_i;
    end

    % Proposition 13 multicast PPDU + AC_VI MAC timings per (stream, AP)
    tau_mc_src_pkt = zeros(S, A);
    tau_mc_rep_pkt = zeros(S, A);
    tau_mc_mac_ap  = zeros(A, 1);
    rho_admin_ap   = zeros(A, 1);
    for j = 1:A
        sp_j = ap_phy_spec{j};
        for i = 1:S
            ts_p = mc_ppdu_duration_s(streams(i).L_src_app_bytes, sp_j.R_phy_mc, sp_j);
            tr_p = mc_ppdu_duration_s(streams(i).L_rep_app_bytes, sp_j.R_phy_mc, sp_j);
            tau_mac_s = mc_ac_vi_mac_overhead(ts_p);
            tau_mac_r = mc_ac_vi_mac_overhead(tr_p);
            tau_mc_src_pkt(i, j) = ts_p + tau_mac_s;
            tau_mc_rep_pkt(i, j) = tr_p + tau_mac_r;
        end
        tau_mc_mac_ap(j) = mc_ac_vi_mac_overhead(mean(tau_mc_src_pkt(:, j)));
        tau_bcn = legacy_ppdu_duration_s(220 * 8, 6e6);
        rho_admin_ap(j) = (25e-6 + tau_bcn) / (100 * 1024e-6);
    end

    % =========================================================================
    % 2. UE Trajectories, Active Masks, & Raw Associations (t = 0..899)
    % =========================================================================
    n_ues_all = numel(ues_raw);
    keep_idx  = true(n_ues_all, 1);
    if ns3_subset_only
        for u = 1:n_ues_all
            ue_u = get_elem(ues_raw, u);
            keep_idx(u) = (double(get_field_or(ue_u, 'ns3_subset', 1)) == 1);
        end
    end
    sel_pos = find(keep_idx);
    U       = numel(sel_pos);

    ue_ids         = zeros(U, 1);
    ue_x           = zeros(U, T_ep);
    ue_y           = zeros(U, T_ep);
    ue_z           = zeros(U, T_ep);
    ue_active      = false(U, T_ep);
    ue_ap          = ones(U, T_ep);
    ue_outlier_on  = false(U, T_ep);
    ue_outlier_val = zeros(U, T_ep);
    ue_join_sec    = zeros(U, 1);
    ue_leave_sec   = zeros(U, 1);
    t_ep_row       = t_ep';

    for idx = 1:U
        ue_u = get_elem(ues_raw, sel_pos(idx));
        ue_ids(idx) = round(double(ue_u.id));
        t_join      = double(ue_u.join_sec);
        t_leave     = double(ue_u.leave_sec);
        ue_join_sec(idx)  = t_join;
        ue_leave_sec(idx) = t_leave;
        ue_active(idx, :) = (t_ep_row >= t_join) & (t_ep_row < t_leave);

        t_wp = double(ue_u.t_wp(:));
        xw   = double(ue_u.x(:));
        yw   = double(ue_u.y(:));
        zw   = double(ue_u.z(:));
        if isscalar(t_wp)
            ue_x(idx, :) = xw(1);
            ue_y(idx, :) = yw(1);
            ue_z(idx, :) = zw(1);
        else
            ue_x(idx, :) = interp1(t_wp, xw, t_ep_row, 'linear', 'extrap');
            ue_y(idx, :) = interp1(t_wp, yw, t_ep_row, 'linear', 'extrap');
            ue_z(idx, :) = interp1(t_wp, zw, t_ep_row, 'linear', 'extrap');
            % Clamp outside keyframe range
            below = t_ep_row <= t_wp(1);
            above = t_ep_row >= t_wp(end);
            ue_x(idx, below) = xw(1); ue_y(idx, below) = yw(1); ue_z(idx, below) = zw(1);
            ue_x(idx, above) = xw(end); ue_y(idx, above) = yw(end); ue_z(idx, above) = zw(end);
        end

        assoc_mat = parse_ap_assoc(ue_u.ap_assoc);
        ap_cur_vec = zeros(1, T_ep);
        n_sw = size(assoc_mat, 1);
        for s_idx = 1:n_sw
            t_start = assoc_mat(s_idx, 1);
            ap_id_s = round(assoc_mat(s_idx, 2));
            if ap_id_s >= 1 && ap_id_s <= numel(ap_id_to_idx) && ap_id_to_idx(ap_id_s) > 0
                j_s = ap_id_to_idx(ap_id_s);
            else
                j_s = 1;
            end
            if s_idx == 1
                ap_cur_vec(:) = j_s;
            else
                ap_cur_vec(t_ep_row >= t_start) = j_s;
            end
        end
        ue_ap(idx, :) = ap_cur_vec;

        out_raw = get_field_or(ue_u, 'outlier', []);
        if ~isempty(out_raw)
            out_vec = parse_numeric_vec(out_raw);
            if numel(out_vec) >= 3
                m_out = (t_ep_row >= out_vec(1)) & (t_ep_row < out_vec(2));
                ue_outlier_on(idx, m_out)  = true;
                ue_outlier_val(idx, m_out) = max(ue_outlier_val(idx, m_out), out_vec(3));
            end
        end
    end

    % =========================================================================
    % 3. 3GPP TR 38.901 (5.24 GHz), ITU-R P.1238, Hash-Seeded Gudmundson SF,
    %    Failover on ap_power_on == 0, & 1 s Handover / Edge-Switch Flags
    % =========================================================================
    f_c_GHz          = 5.24;
    log_fc           = log10(f_c_GHz);
    sigma_sf_los_dB  = 3.0;
    sigma_sf_nlos_dB = 8.03;
    d_corr_los_m     = 10.0;
    d_corr_nlos_m    = 6.0;
    noise_floor_dBm  = -94.0;
    P_int_dBm        = -72.0;
    I_tot_dBm        = 10.0 * log10(10.0^(noise_floor_dBm / 10.0) + 10.0^(P_int_dBm / 10.0));
    snr_thresh_mc_dB = 9.5;
    snr_steep_mc_dB  = 1.6;
    p_mc_clean_floor = 0.005;
    p_mc_int_floor   = 0.85;

    % Handle dynamic AP power-off failover (e.g., exp_v4_5 AP3 at t = 600..899)
    ue_handover_flag    = false(U, T_ep);
    ue_edge_sw_changed  = false(U, T_ep);
    off_mask_any = any(ap_power_on == 0, 1);
    if any(off_mask_any)
        off_epochs = find(off_mask_any);
        for ti_idx = 1:numel(off_epochs)
            t = off_epochs(ti_idx);
            on_aps = find(ap_power_on(:, t) > 0);
            if isempty(on_aps)
                continue;
            end
            cur_ap_t = ue_ap(:, t);
            bad_ues  = find(ap_power_on(cur_ap_t, t) == 0);
            if isempty(bad_ues)
                continue;
            end
            for bi = 1:numel(bad_ues)
                u = bad_ues(bi);
                best_rx = -Inf;
                best_j  = on_aps(1);
                for oj = 1:numel(on_aps)
                    jc = on_aps(oj);
                    d2 = hypot(ue_x(u, t) - ap_xyz(jc, 1), ue_y(u, t) - ap_xyz(jc, 2));
                    dz = abs(ue_z(u, t) - ap_xyz(jc, 3));
                    d3 = max(1.0, hypot(d2, dz));
                    nf = floor_sep_count(dz, topo_floors);
                    lf = slab_loss_db(nf);
                    pl_l = 32.4 + 17.3 * log10(d3) + 20.0 * log_fc;
                    pl_n = max(pl_l, 17.3 + 38.3 * log10(d3) + 24.9 * log_fc);
                    if nf == 0
                        p_los_c = inh_mixed_plos(d2);
                        pl_c = p_los_c * pl_l + (1.0 - p_los_c) * pl_n;
                    else
                        pl_c = pl_n;
                    end
                    z_c = hash_randn_scalar(exp_num, seed_num, ue_ids(u), jc, 991);
                    rx_c = ap_tx_dbm(jc) - (pl_c + lf + 3.0 * z_c);
                    if rx_c > best_rx
                        best_rx = rx_c;
                        best_j  = jc;
                    end
                end
                ue_ap(u, t) = best_j;
            end
        end
    end

    % Detect 1 s handover events & edge-switch transitions
    if T_ep > 1
        sw_changed = (ue_ap(:, 2:T_ep) ~= ue_ap(:, 1:(T_ep - 1)));
        ue_handover_flag(:, 2:T_ep) = sw_changed & ue_active(:, 2:T_ep) & ue_active(:, 1:(T_ep - 1));
        ap_sw_prev = ap_edge_sw_idx(ue_ap(:, 1:(T_ep - 1)));
        ap_sw_cur  = ap_edge_sw_idx(ue_ap(:, 2:T_ep));
        ue_edge_sw_changed(:, 2:T_ep) = (ap_sw_cur ~= ap_sw_prev) & ue_active(:, 2:T_ep) & ue_active(:, 1:(T_ep - 1));
    end

    % Step distances for Gudmundson correlation (U x T_ep)
    step_d = zeros(U, T_ep);
    if T_ep > 1
        dx = ue_x(:, 2:T_ep) - ue_x(:, 1:(T_ep - 1));
        dy = ue_y(:, 2:T_ep) - ue_y(:, 1:(T_ep - 1));
        dz = ue_z(:, 2:T_ep) - ue_z(:, 1:(T_ep - 1));
        step_d(:, 2:T_ep) = sqrt(dx .* dx + dy .* dy + dz .* dz);
    end

    % Geometry relative to associated AP (fully vectorized!)
    lin_ap_x = reshape(ap_xyz(ue_ap, 1), U, T_ep);
    lin_ap_y = reshape(ap_xyz(ue_ap, 2), U, T_ep);
    lin_ap_z = reshape(ap_xyz(ue_ap, 3), U, T_ep);
    lin_tx   = reshape(ap_tx_dbm(ue_ap), U, T_ep);

    d2d = hypot(ue_x - lin_ap_x, ue_y - lin_ap_y);
    dz_abs = abs(ue_z - lin_ap_z);
    d3d = max(1.0, hypot(d2d, dz_abs));

    if topo_floors <= 1
        n_fl = zeros(U, T_ep);
        L_floor = zeros(U, T_ep);
    else
        n_fl = zeros(U, T_ep);
        n_fl(dz_abs >= 3.0 & dz_abs < 6.0) = 1.0;
        n_fl(dz_abs >= 6.0) = 2.0 + floor((dz_abs(dz_abs >= 6.0) - 6.0) ./ 3.0);
        L_floor = zeros(U, T_ep);
        L_floor(n_fl == 1.0) = 15.0;
        L_floor(n_fl >= 2.0) = 22.0 + 7.0 .* (n_fl(n_fl >= 2.0) - 2.0);
    end

    log_d3  = log10(d3d);
    pl_los  = 32.4 + 17.3 .* log_d3 + 20.0 * log_fc;
    pl_nlos = max(pl_los, 17.3 + 38.3 .* log_d3 + 24.9 * log_fc);
    p_los   = inh_mixed_plos(d2d);

    % Deterministic hash-seeded Gudmundson correlated normal processes
    u_vec = double(ue_ids);
    t_vec = double(0:(T_ep - 1));
    [z_los_raw, z_sf_raw] = hash_randn_pair_matrix(exp_num, seed_num, u_vec, ue_ap, t_vec);

    z_los = zeros(U, T_ep);
    z_sf  = zeros(U, T_ep);
    z_los(:, 1) = z_los_raw(:, 1);
    z_sf(:, 1)  = z_sf_raw(:, 1);
    is_los = false(U, T_ep);
    is_los(:, 1) = (n_fl(:, 1) == 0.0) & (0.5 * erfc(-z_los(:, 1) ./ sqrt(2.0)) < p_los(:, 1));

    for t = 2:T_ep
        ap_same  = (ue_ap(:, t) == ue_ap(:, t - 1));
        rho_l    = exp(-step_d(:, t) ./ d_corr_los_m) .* double(ap_same);
        z_los(:, t) = rho_l .* z_los(:, t - 1) + sqrt(max(0.0, 1.0 - rho_l .* rho_l)) .* z_los_raw(:, t);
        los_t = (n_fl(:, t) == 0.0) & (0.5 * erfc(-z_los(:, t) ./ sqrt(2.0)) < p_los(:, t));
        is_los(:, t) = los_t;
        d_corr_t = d_corr_nlos_m + (d_corr_los_m - d_corr_nlos_m) .* double(los_t);
        rho_s    = exp(-step_d(:, t) ./ d_corr_t) .* double(ap_same);
        z_sf(:, t) = rho_s .* z_sf(:, t - 1) + sqrt(max(0.0, 1.0 - rho_s .* rho_s)) .* z_sf_raw(:, t);
    end

    sf_dB = z_sf .* (sigma_sf_nlos_dB + (sigma_sf_los_dB - sigma_sf_nlos_dB) .* double(is_los));
    pl_dB = pl_nlos + (pl_los - pl_nlos) .* double(is_los) + L_floor;
    P_rx_dBm    = lin_tx - (pl_dB + sf_dB);
    snr0_dB     = P_rx_dBm - noise_floor_dBm;
    sinr_int_dB = P_rx_dBm - I_tot_dBm;

    % Distance-scaled Nakagami-m fading LUT (m = 1.0..3.5, SNR in [-25, 65] dB)
    nak_lut = build_nakagami_lut(snr_thresh_mc_dB, snr_steep_mc_dB);
    m_los_mat = max(1.5, min(3.5, 3.5 - 0.05 .* d2d));
    m_mat = ones(U, T_ep);
    m_mat(is_los) = m_los_mat(is_los);

    p0_nak   = eval_nakagami_lut(nak_lut, snr0_dB, m_mat);
    pint_nak = eval_nakagami_lut(nak_lut, sinr_int_dB, m_mat);
    p0_ue    = max(p_mc_clean_floor, p0_nak);
    pint_ue  = max(p_mc_int_floor, pint_nak);

    % 2-state CTMC overlap probability (Lemma 2) with reference frame duration
    ref_tau_pkt = mean(tau_mc_src_pkt(:));
    d_int_mat   = ap_d_int(ue_ap + repmat((0:(T_ep - 1)) .* A, U, 1));
    t_on_mat    = ap_T_on_ms(ue_ap + repmat((0:(T_ep - 1)) .* A, U, 1)) .* 1e-3;
    cca_mat     = ap_cca(ue_ap + repmat((0:(T_ep - 1)) .* A, U, 1));
    t_off_mat   = max(1e-6, t_on_mat .* (1.0 - d_int_mat) ./ max(1e-6, d_int_mat));
    p_ov_mat    = zeros(U, T_ep);
    pos_d       = (d_int_mat > 0.0) & (d_int_mat < 1.0);
    p_ov_mat(pos_d) = 1.0 - ((1.0 - d_int_mat(pos_d)) + cca_mat(pos_d) .* d_int_mat(pos_d)) ...
        .* exp(-ref_tau_pkt ./ t_off_mat(pos_d));
    p_ov_mat(d_int_mat >= 1.0) = 1.0;

    ue_loss = (1.0 - p_ov_mat) .* p0_ue + p_ov_mat .* pint_ue;
    ue_loss = min(1.0, max(0.0, ue_loss));
    % Apply outlier loss override (max)
    ue_loss(ue_outlier_on) = max(ue_loss(ue_outlier_on), ue_outlier_val(ue_outlier_on));
    ue_snr_dB = snr0_dB;

    % =========================================================================
    % 4. Per-UE Adaptive MIMO Unicast Rate & Prop. 5 AP Goodput R_eff_uc(j, t)
    % =========================================================================
    uniq_phys = {};
    ap_phy_grp = zeros(A, 1);
    for j = 1:A
        tag = sprintf('%s_%d', ap_phy_spec{j}.std_name, ap_nss_max(j));
        hit = find(strcmp(uniq_phys, tag), 1, 'first');
        if isempty(hit)
            uniq_phys{end + 1} = tag; %#ok<AGROW>
            hit = numel(uniq_phys);
        end
        ap_phy_grp(j) = hit;
    end
    n_grps = numel(uniq_phys);
    phy_luts = cell(n_grps, 1);
    for g = 1:n_grps
        first_ap = find(ap_phy_grp == g, 1, 'first');
        phy_luts{g} = build_mimo_mode_lut(ap_phy_spec{first_ap});
    end

    ue_uc_rphy_mbps = zeros(U, T_ep);
    ue_uc_nss       = ones(U, T_ep);
    ue_uc_per       = zeros(U, T_ep);
    ue_uc_reff_clean = zeros(U, T_ep);
    for g = 1:n_grps
        ap_in_g = (ap_phy_grp == g);
        mask_g  = ap_in_g(ue_ap);
        if any(mask_g(:))
            lut_g = phy_luts{g};
            snr_q = max(lut_g.snr_min, min(lut_g.snr_max, ue_snr_dB(mask_g)));
            idx_q = 1 + round((snr_q - lut_g.snr_min) ./ lut_g.snr_step);
            los_g = is_los(mask_g);
            rp = zeros(size(idx_q));
            ns = zeros(size(idx_q));
            pr = zeros(size(idx_q));
            rf = zeros(size(idx_q));
            rp(los_g)  = lut_g.los_rphy_mbps(idx_q(los_g));
            ns(los_g)  = lut_g.los_nss(idx_q(los_g));
            pr(los_g)  = lut_g.los_per(idx_q(los_g));
            rf(los_g)  = lut_g.los_reff_mbps(idx_q(los_g));
            nl = ~los_g;
            rp(nl) = lut_g.nlos_rphy_mbps(idx_q(nl));
            ns(nl) = lut_g.nlos_nss(idx_q(nl));
            pr(nl) = lut_g.nlos_per(idx_q(nl));
            rf(nl) = lut_g.nlos_reff_mbps(idx_q(nl));
            ue_uc_rphy_mbps(mask_g)  = rp;
            ue_uc_nss(mask_g)        = ns;
            ue_uc_per(mask_g)        = pr;
            ue_uc_reff_clean(mask_g) = rf;
        end
    end

    % Compute exact Proposition 5 saturated unicast A-MPDU goodput per (j, t)
    ap_R_eff_uc_mbps = zeros(A, T_ep);
    ap_fb_phy_mbps   = zeros(A, T_ep);
    ap_ue_count      = zeros(A, T_ep);
    prop5_cache      = containers.Map('KeyType', 'double', 'ValueType', 'double');

    for j = 1:A
        sp_j = ap_phy_spec{j};
        lut_j = phy_luts{ap_phy_grp(j)};
        default_rphy = lut_j.los_rphy_mbps(end - 20);
        default_nss  = lut_j.los_nss(end - 20);
        for t = 1:T_ep
            if ap_power_on(j, t) == 0
                ap_R_eff_uc_mbps(j, t) = 0.0;
                ap_fb_phy_mbps(j, t)   = 58.5;
                continue;
            end
            mask_jt = ue_active(:, t) & (ue_ap(:, t) == j);
            cnt_jt  = nnz(mask_jt);
            ap_ue_count(j, t) = cnt_jt;
            if cnt_jt > 0
                non_out = mask_jt & (~ue_outlier_on(:, t));
                if any(non_out)
                    use_m = non_out;
                else
                    use_m = mask_jt;
                end
                % Harmonic mean PHY rate captures saturated round-robin airtime fairness
                r_vec = max(6.5, ue_uc_rphy_mbps(use_m, t));
                r_eff_sel = numel(r_vec) / sum(1.0 ./ r_vec);
                nss_sel   = max(1, round(median(ue_uc_nss(use_m, t))));
                per_sel   = min(0.25, median(ue_uc_per(use_m, t)));
                snr_med   = median(ue_snr_dB(use_m, t));
                ap_fb_phy_mbps(j, t) = select_fb_ht_rate(snr_med);
            else
                r_eff_sel = default_rphy;
                nss_sel   = default_nss;
                per_sel   = 0.001;
                ap_fb_phy_mbps(j, t) = 58.5;
            end

            di = ap_d_int(j, t);
            to = ap_T_on_ms(j, t);
            cc = ap_cca(j, t);
            ckey = double(ap_phy_grp(j)) * 1e10 + double(round(r_eff_sel * 0.5)) * 1e6 + ...
                double(nss_sel) * 1e5 + double(round(di * 100)) * 1e2 + double(round(to)) * 2 + double(cc > 0);
            if isKey(prop5_cache, ckey)
                ap_R_eff_uc_mbps(j, t) = prop5_cache(ckey);
            else
                r_mbps = prop5_unicast_goodput_mbps(r_eff_sel * 1e6, nss_sel, per_sel, ...
                    sp_j, di, to * 1e-3, cc);
                prop5_cache(ckey) = r_mbps;
                ap_R_eff_uc_mbps(j, t) = r_mbps;
            end
        end
    end

    % =========================================================================
    % 5. Assemble Output Scenario Struct
    % =========================================================================
    scen = struct();
    scen.exp_id             = exp_str;
    scen.exp_num            = exp_num;
    scen.seed_id            = seed_num;
    scen.title              = char(manifest.title);
    scen.warmup_sec         = double(manifest.horizon.warmup_sec);
    scen.T_ep               = T_ep;
    scen.t_ep               = t_ep;
    scen.ns3_subset_only    = ns3_subset_only;
    scen.scale_A_override   = scale_A_override;
    scen.has_wan            = has_wan;
    scen.wan_rtt_ms         = wan_rtt_ms;
    scen.wan_one_way_ms     = wan_one_way_ms;
    scen.switches           = switches;
    scen.links              = links;
    scen.aps                = aps;
    scen.ap_ids             = ap_ids;
    scen.ap_xyz             = ap_xyz;
    scen.ap_edge_sw_id      = ap_edge_sw_id;
    scen.ap_edge_sw_idx     = ap_edge_sw_idx;
    scen.ap_mc_phy_bps      = ap_mc_phy_bps;
    scen.ap_nss_max         = ap_nss_max;
    scen.ap_d_int           = ap_d_int;
    scen.ap_T_on_ms         = ap_T_on_ms;
    scen.ap_cca             = ap_cca;
    scen.ap_power_on        = ap_power_on;
    scen.ap_ue_count        = ap_ue_count;
    scen.ap_R_eff_uc_mbps   = ap_R_eff_uc_mbps;
    scen.ap_fb_phy_mbps     = ap_fb_phy_mbps;
    scen.rho_admin_ap       = rho_admin_ap;
    scen.tau_mc_mac_ap      = tau_mc_mac_ap;
    scen.streams            = streams;
    scen.S                  = S;
    scen.A                  = A;
    scen.U                  = U;
    scen.flow_bitrate_mbps  = flow_bitrate_mbps;
    scen.flow_active        = flow_active;
    scen.flow_K_pkt         = flow_K_pkt;
    scen.flow_K_sym         = flow_K_sym;
    scen.tau_mc_src_pkt     = tau_mc_src_pkt;
    scen.tau_mc_rep_pkt     = tau_mc_rep_pkt;
    scen.wire_src_bits      = [streams.wire_src_bits]';
    scen.wire_rep_bits      = [streams.wire_rep_bits]';
    scen.g_sym              = [streams.g_sym]';
    scen.rep_pack_ratio     = [streams.rep_pack_ratio]';
    scen.ue_ids             = ue_ids;
    scen.ue_join_sec        = ue_join_sec;
    scen.ue_leave_sec       = ue_leave_sec;
    scen.ue_x               = ue_x;
    scen.ue_y               = ue_y;
    scen.ue_z               = ue_z;
    scen.ue_active          = ue_active;
    scen.ue_ap              = ue_ap;
    scen.ue_handover_flag   = ue_handover_flag;
    scen.ue_edge_sw_changed = ue_edge_sw_changed;
    scen.ue_outlier_on      = ue_outlier_on;
    scen.ue_outlier_val     = ue_outlier_val;
    scen.ue_snr_dB          = ue_snr_dB;
    scen.ue_is_los          = is_los;
    scen.ue_loss            = ue_loss;
    scen.ue_uc_rphy_mbps    = ue_uc_rphy_mbps;
    scen.ue_uc_nss          = ue_uc_nss;
    scen.ue_uc_reff_clean   = ue_uc_reff_clean;
    scen.events             = get_field_or(seed_data, 'events', []);
    scen.scenario_params    = get_field_or(manifest, 'scenario_params', struct());
end

% =============================================================================
% JSON & TOPOLOGY HELPERS
% =============================================================================
function elem = get_elem(arr, idx)
    if iscell(arr)
        elem = arr{idx};
    else
        elem = arr(idx);
    end
end

function val = get_field_or(s, name, default_val)
    if isstruct(s) && isfield(s, name)
        v = s.(name);
        if isempty(v)
            val = default_val;
        else
            val = v;
        end
    else
        val = default_val;
    end
end

function out = normalize_struct_list(arr)
    if isstruct(arr)
        out = arr(:);
    elseif iscell(arr)
        n = numel(arr);
        out = arr{1};
        out = repmat(out, n, 1);
        for k = 2:n
            out(k) = arr{k};
        end
    else
        error('load_v4_scenario:InvalidList', 'Expected struct or cell array.');
    end
end

function mat = parse_ap_assoc(raw)
    if iscell(raw)
        n = numel(raw);
        mat = zeros(n, 2);
        for k = 1:n
            row = parse_numeric_vec(raw{k});
            mat(k, :) = row(1:2);
        end
    elseif isnumeric(raw)
        if isempty(raw)
            mat = [0.0, 1.0];
        elseif isvector(raw) && numel(raw) == 2
            mat = reshape(double(raw), 1, 2);
        elseif size(raw, 2) == 2
            mat = double(raw);
        elseif size(raw, 1) == 2
            mat = double(raw');
        else
            mat = [0.0, double(raw(1))];
        end
    else
        mat = [0.0, 1.0];
    end
    [~, ord] = sort(mat(:, 1));
    mat = mat(ord, :);
end

function vec = parse_numeric_vec(raw)
    if isnumeric(raw)
        vec = double(raw(:)');
    elseif iscell(raw)
        n = numel(raw);
        vec = zeros(1, n);
        for k = 1:n
            vec(k) = double(raw{k});
        end
    else
        vec = [];
    end
end

function [switches, links, aps, ap_d_int, ap_T_on_ms, ap_cca, ap_power_on, ues_out] = ...
        build_scaled_clos_scenario(manifest, seed_data, A_target, T_ep)
    n_leaves = max(2, ceil(A_target / 2));
    switches = repmat(struct('switch_id', '', 'tier', '', 'tcam_capacity', 2048), 2 + n_leaves, 1);
    switches(1) = struct('switch_id', 'Sw1', 'tier', 'spine', 'tcam_capacity', 4096);
    switches(2) = struct('switch_id', 'Sw2', 'tier', 'spine', 'tcam_capacity', 4096);
    for l = 1:n_leaves
        switches(2 + l) = struct('switch_id', sprintf('Sw%d', 2 + l), 'tier', 'leaf', 'tcam_capacity', 2048);
    end

    n_links = 2 * n_leaves + A_target;
    links = repmat(struct('src', '', 'dst', '', 'rate_gbps', 2.5, ...
        'length_m', 100.0, 'prop_delay_us', 0.49, 'fiber_type', 'ITU-T G.652.D'), n_links, 1);
    li = 0;
    for s = 1:2
        for l = 1:n_leaves
            li = li + 1;
            len_m = 95.0 + 45.0 * ((l - 1) / max(1, n_leaves - 1));
            links(li) = struct('src', sprintf('Sw%d', s), 'dst', sprintf('Sw%d', 2 + l), ...
                'rate_gbps', 2.5, 'length_m', len_m, 'prop_delay_us', len_m * 0.0049, ...
                'fiber_type', 'ITU-T G.652.D');
        end
    end

    chan_pool = [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 132, 136, 140, 149, 153, 157, 161];
    aps = repmat(struct('ap_id', 1, 'name', 'AP1', 'edge_switch', 'Sw3', 'floor', 1, ...
        'room', 'Wing-Room-1', 'x_m', 10.0, 'y_m', 20.0, 'z_m', 3.2, 'channel', 36, ...
        'phy', '802.11ax', 'spatial_streams', 4, 'tx_power_dbm', 20.0, 'cca_threshold_dbm', -82.0), A_target, 1);
    for j = 1:A_target
        leaf_idx = 2 + ceil(j / 2);
        li = li + 1;
        len_m = 27.0 + 2.0 * mod(j - 1, 8);
        links(li) = struct('src', sprintf('Sw%d', leaf_idx), 'dst', sprintf('AP%d', j), ...
            'rate_gbps', 1.0, 'length_m', len_m, 'prop_delay_us', len_m * 0.0049, ...
            'fiber_type', 'ITU-T G.652.D');
        aps(j) = struct('ap_id', j, 'name', sprintf('AP%d', j), ...
            'edge_switch', sprintf('Sw%d', leaf_idx), 'floor', 1, ...
            'room', sprintf('Wing-Room-%d', j), 'x_m', 10.0 + 20.0 * (j - 1), ...
            'y_m', 20.0, 'z_m', 3.2, 'channel', chan_pool(1 + mod(j - 1, numel(chan_pool))), ...
            'phy', '802.11ax', 'spatial_streams', 4, 'tx_power_dbm', 20.0, 'cca_threshold_dbm', -82.0);
    end

    % Single impaired AP (AP1) tracks worst-case seed burst envelope; AP2..A stay clean
    orig_aps = normalize_struct_list(manifest.topology.aps);
    A_orig   = numel(orig_aps);
    d_orig   = zeros(A_orig, T_ep);
    to_orig  = zeros(A_orig, T_ep);
    cc_orig  = zeros(A_orig, T_ep);
    for j = 1:A_orig
        atl = seed_data.ap_timelines.(sprintf('AP%d', round(double(orig_aps(j).ap_id))));
        d_orig(j, :)  = reshape(double(atl.d_int(1:T_ep)), 1, T_ep);
        to_orig(j, :) = reshape(double(atl.T_on_ms(1:T_ep)), 1, T_ep);
        cc_orig(j, :) = reshape(double(atl.cca_sensed(1:T_ep)), 1, T_ep);
    end
    [d_max, arg_j] = max(d_orig, [], 1);
    lin_idx = arg_j + (0:(T_ep - 1)) .* A_orig;
    ap_d_int    = zeros(A_target, T_ep);
    ap_T_on_ms  = zeros(A_target, T_ep);
    ap_cca      = zeros(A_target, T_ep);
    ap_power_on = ones(A_target, T_ep);
    ap_d_int(1, :)   = d_max;
    ap_T_on_ms(1, :) = to_orig(lin_idx);
    ap_cca(1, :)     = cc_orig(lin_idx);

    % Clean AP template from seed AP2 (strictly <= 0.025 hidden-free baseline)
    clean_tl = seed_data.ap_timelines.AP2;
    cln_d    = reshape(double(clean_tl.d_int(1:T_ep)), 1, T_ep);
    cln_to   = reshape(double(clean_tl.T_on_ms(1:T_ep)), 1, T_ep);
    for j = 2:A_target
        shift = mod((j - 2) * 37, T_ep);
        ap_d_int(j, :)   = circshift(cln_d, shift);
        ap_T_on_ms(j, :) = circshift(cln_to, shift);
        ap_cca(j, :)     = 0.0;
    end

    % Symmetrically replicate 10 UEs/AP from clean AP2 spatial cohort template
    ues_per_ap = 10;
    if isstruct(manifest.topology.scaling_metadata) && isfield(manifest.topology.scaling_metadata, 'ues_per_ap')
        ues_per_ap = max(1, round(double(manifest.topology.scaling_metadata.ues_per_ap)));
    end
    orig_ues = seed_data.ues;
    tmpl_ues = {};
    for u = 1:numel(orig_ues)
        uu = get_elem(orig_ues, u);
        am = parse_ap_assoc(uu.ap_assoc);
        if round(am(1, 2)) == 2
            tmpl_ues{end + 1} = uu; %#ok<AGROW>
        end
    end
    if isempty(tmpl_ues)
        for u = 1:min(ues_per_ap, numel(orig_ues))
            tmpl_ues{end + 1} = get_elem(orig_ues, u); %#ok<AGROW>
        end
    end
    x_ap2 = double(orig_aps(2).x_m);
    y_ap2 = double(orig_aps(2).y_m);

    U_tot   = A_target * ues_per_ap;
    ues_out = cell(U_tot, 1);
    uid = 0;
    for j = 1:A_target
        xj = aps(j).x_m;
        yj = aps(j).y_m;
        for m = 1:ues_per_ap
            uid = uid + 1;
            tm = tmpl_ues{1 + mod(m - 1, numel(tmpl_ues))};
            new_u = struct();
            new_u.id         = uid;
            new_u.join_sec   = 0.0;
            new_u.leave_sec  = 900.0;
            new_u.ns3_subset = 1;
            new_u.outlier    = [];
            new_u.t_wp       = tm.t_wp;
            new_u.x          = xj + (double(tm.x) - x_ap2);
            new_u.y          = yj + (double(tm.y) - y_ap2);
            new_u.z          = tm.z;
            new_u.ap_assoc   = [0.0, double(j)];
            ues_out{uid}     = new_u;
        end
    end
end

% =============================================================================
% PROPAGATION, HASH-SEEDED GUDMUNDSON SHADOWING, & NAKAGAMI-m HELPERS
% =============================================================================
function nf = floor_sep_count(dz, topo_floors)
    if topo_floors <= 1
        nf = 0;
    elseif dz >= 6.0
        nf = 2;
    elseif dz >= 3.0
        nf = 1;
    else
        nf = 0;
    end
end

function lf = slab_loss_db(nf)
    if nf <= 0
        lf = 0.0;
    elseif nf == 1
        lf = 15.0;
    else
        lf = 22.0 + 7.0 * (nf - 2);
    end
end

function p_los = inh_mixed_plos(d_2d)
    p_los = ones(size(d_2d));
    m1 = (d_2d > 1.2) & (d_2d < 6.5);
    m2 = (d_2d >= 6.5);
    p_los(m1) = exp(-(d_2d(m1) - 1.2) ./ 4.7);
    p_los(m2) = 0.32 .* exp(-(d_2d(m2) - 6.5) ./ 32.6);
    p_los = min(1.0, max(0.0, p_los));
end

function h = mix32_u64(x)
    % Exact wraparound 32-bit Murmur3/SplitMix finalizer avoiding MATLAB uint64 saturation
    mask32 = uint64(4294967295);
    x = bitand(x, mask32);
    x = bitxor(x, bitshift(x, -16));
    x = mul32_exact(x, uint64(2246822507));
    x = bitxor(x, bitshift(x, -13));
    x = mul32_exact(x, uint64(3266489909));
    h = bitxor(x, bitshift(x, -16));
end

function p = mul32_exact(a, b)
    % Exact (a * b) mod 2^32 using 16-bit splits (max intermediate < 2^48 << 2^53)
    mask16 = uint64(65535);
    mask32 = uint64(4294967295);
    a_lo = bitand(a, mask16);
    a_hi = bitshift(a, -16);
    b_lo = bitand(b, mask16);
    b_hi = bitshift(b, -16);
    lo   = a_lo .* b_lo;
    mid  = bitand(a_lo .* b_hi + a_hi .* b_lo, mask16);
    p    = bitand(lo + bitshift(mid, 16), mask32);
end

function u = hash_u01(key)
    h = mix32_u64(key);
    u = (double(h) + 0.5) ./ 4294967296.0;
end

function z = hash_randn_scalar(exp_num, seed_num, uid, ap_idx, salt)
    mask32 = uint64(4294967295);
    base = bitand(uint64(exp_num) .* uint64(1000003) + uint64(seed_num) .* uint64(99991) + ...
        uint64(uid) .* uint64(7919) + uint64(ap_idx) .* uint64(3571) + uint64(salt) .* uint64(131), mask32);
    u1 = max(1e-12, hash_u01(base));
    u2 = hash_u01(bitand(base + uint64(2654435761), mask32));
    z  = sqrt(-2.0 .* log(u1)) .* cos(2.0 * pi .* u2);
end

function [z_los, z_sf] = hash_randn_pair_matrix(exp_num, seed_num, u_vec, ue_ap, t_vec)
    % Vectorized deterministic SplitMix32 Box-Muller over (U x T_ep)
    mask32 = uint64(4294967295);
    [U, T_ep] = size(ue_ap);
    exp_term  = uint64(exp_num) * uint64(1000003);
    seed_term = uint64(seed_num) * uint64(99991);
    u_col     = uint64(u_vec(:)) * uint64(7919);
    t_row     = uint64(t_vec(:)') * uint64(104729);

    k_base = bitand(repmat(u_col, 1, T_ep) + repmat(t_row, U, 1) + ...
        uint64(ue_ap) * uint64(3571) + exp_term + seed_term, mask32);

    u1 = max(1e-12, hash_u01(k_base));
    u2 = hash_u01(bitand(k_base + uint64(2654435761), mask32));
    r  = sqrt(-2.0 .* log(u1));
    th = 2.0 * pi .* u2;
    z_los = r .* cos(th);
    z_sf  = r .* sin(th);
end

function lut = build_nakagami_lut(snr_thresh_dB, steepness_dB)
    snr_grid = (-25.0:0.5:65.0)';
    m_grid   = [1.0, 1.5, 2.0, 2.5, 3.0, 3.5];
    N_q      = 128;
    u        = linspace(-16.0, 4.0, N_q);
    du       = 20.0 / (N_q - 1);
    table    = zeros(numel(snr_grid), numel(m_grid));
    for im = 1:numel(m_grid)
        m = m_grid(im);
        w = exp(m .* u - exp(u) - gammaln(m)) .* du;
        w = w ./ sum(w);
        fade_dB  = 10.0 .* log10(exp(u) ./ m);
        inst_snr = snr_grid + fade_dB;
        p_inst   = 1.0 ./ (1.0 + exp((inst_snr - snr_thresh_dB) ./ steepness_dB));
        table(:, im) = p_inst * w(:);
    end
    lut = struct('snr_min', -25.0, 'snr_max', 65.0, 'snr_step', 0.5, ...
        'm_min', 1.0, 'm_max', 3.5, 'm_step', 0.5, 'table', table);
end

function p_out = eval_nakagami_lut(lut, snr_dB, m_mat)
    sz = size(snr_dB);
    s_pos = (max(lut.snr_min, min(lut.snr_max, snr_dB(:))) - lut.snr_min) ./ lut.snr_step + 1.0;
    m_pos = (max(lut.m_min,   min(lut.m_max,   m_mat(:)))  - lut.m_min)   ./ lut.m_step   + 1.0;
    s0 = min(size(lut.table, 1) - 1, max(1, floor(s_pos)));
    m0 = min(size(lut.table, 2) - 1, max(1, floor(m_pos)));
    fs = s_pos - s0;
    fm = m_pos - m0;
    nR = size(lut.table, 1);
    i00 = s0 + (m0 - 1) * nR;
    i10 = i00 + 1;
    i01 = i00 + nR;
    i11 = i10 + nR;
    v00 = lut.table(i00);
    v10 = lut.table(i10);
    v01 = lut.table(i01);
    v11 = lut.table(i11);
    p_flat = (1.0 - fm) .* ((1.0 - fs) .* v00 + fs .* v10) + ...
                    fm  .* ((1.0 - fs) .* v01 + fs .* v11);
    p_out = reshape(p_flat, sz);
end

% =============================================================================
% IEEE 802.11ax/ac PHY, PPDU, & PROPOSITION 5 RENEWAL GOODPUT HELPERS
% =============================================================================
function spec = get_wifi_spec_v4(phy_name, nss_max)
    key = lower(strtrim(phy_name));
    spec = struct();
    if contains(key, '11ax')
        spec.std_name   = '802.11ax';
        spec.nss_max    = nss_max;
        spec.B          = 48;
        spec.chi_BA     = 1;
        spec.tau_pre    = 40e-6;
        spec.tau_pre_ss = 4e-6;
        spec.tau_sym    = 13.6e-6;
        spec.n_sd       = 234;
        spec.base_rates = [8.6, 17.2, 25.8, 34.4, 51.6, 68.8, 77.4, 86.0, 103.2, 114.7, 129.0, 143.4] .* 1e6;
        spec.R_phy_mc   = 68.8e6; % HE MCS5 1x1 20 MHz (64-QAM 2/3)
    else
        spec.std_name   = '802.11ac';
        spec.nss_max    = nss_max;
        spec.B          = 32;
        spec.chi_BA     = 1;
        spec.tau_pre    = 36e-6;
        spec.tau_pre_ss = 4e-6;
        spec.tau_sym    = 4.0e-6;
        spec.n_sd       = 52;
        spec.base_rates = [6.5, 13.0, 19.5, 26.0, 39.0, 52.0, 58.5, 65.0, 78.0] .* 1e6;
        spec.R_phy_mc   = 52.0e6; % VHT MCS5 1x1 20 MHz (64-QAM 2/3)
    end
    eta_mcs = (spec.base_rates .* spec.tau_sym) ./ spec.n_sd;
    spec.gamma_req_dB = 10.0 .* log10((2.0 .^ max(0.25, eta_mcs)) - 1.0) + 7.5;
end

function tau = legacy_ppdu_duration_s(L_bits, R_bps)
    n_sym = ceil((22.0 + L_bits) / (R_bps * 4e-6));
    tau   = 20e-6 + 4e-6 * n_sym;
end

function tau = mc_ppdu_duration_s(app_bytes, R_phy_bps, spec)
    l_psdu = double(app_bytes) * 8.0 + (38 + 20 + 8) * 8.0; % MAC+LLC/SNAP+FCS+IPv4+UDP = 528 b
    tau_pre = spec.tau_pre + spec.tau_pre_ss;
    n_sym   = ceil((22.0 + l_psdu) / (R_phy_bps * spec.tau_sym));
    tau     = tau_pre + spec.tau_sym * n_sym;
end

function tau_mac = mc_ac_vi_mac_overhead(tau_ppdu_ref)
    sigma   = 9e-6;
    sifs    = 16e-6;
    aifs_mc = sifs + 2.0 * sigma;
    txop_mc = 3.008e-3;
    n_burst = max(1, floor(txop_mc / max(1e-9, tau_ppdu_ref + sifs)));
    tau_mac = sifs + (aifs_mc - sifs) / n_burst;
end

function r_fb = select_fb_ht_rate(snr_dB)
    if snr_dB >= 24.0
        r_fb = 58.5;
    elseif snr_dB >= 18.0
        r_fb = 39.0;
    elseif snr_dB >= 12.0
        r_fb = 19.5;
    else
        r_fb = 6.5;
    end
end

function lut = build_mimo_mode_lut(spec)
    snr_grid = (-5.0:0.5:55.0)';
    nG       = numel(snr_grid);
    n_mcs    = numel(spec.base_rates);
    nss_max  = spec.nss_max;
    lut = struct('snr_min', -5.0, 'snr_max', 55.0, 'snr_step', 0.5, ...
        'los_rphy_mbps', zeros(nG, 1), 'los_nss', ones(nG, 1), ...
        'los_per', zeros(nG, 1), 'los_reff_mbps', zeros(nG, 1), ...
        'nlos_rphy_mbps', zeros(nG, 1), 'nlos_nss', ones(nG, 1), ...
        'nlos_per', zeros(nG, 1), 'nlos_reff_mbps', zeros(nG, 1));

    for cond = 1:2
        kappa_cond = 1.5;
        if cond == 2
            kappa_cond = 3.0;
        end
        best_rphy = zeros(nG, 1);
        best_nss  = ones(nG, 1);
        best_per  = zeros(nG, 1);
        best_reff = -ones(nG, 1);

        for nss = 1:nss_max
            g_nss = snr_grid - 10.0 * log10(nss) - kappa_cond * (nss - 1);
            for m = 1:n_mcs
                p_sub = 1.0 ./ (1.0 + exp((g_nss - spec.gamma_req_dB(m)) ./ 1.2));
                r_phy = nss * spec.base_rates(m);
                r_eff_vec = fast_clean_ampdu_rate(r_phy, nss, p_sub, spec);
                upd = r_eff_vec > best_reff;
                best_reff(upd) = r_eff_vec(upd);
                best_rphy(upd) = r_phy / 1e6;
                best_nss(upd)  = nss;
                best_per(upd)  = p_sub(upd);
            end
        end
        if cond == 1
            lut.los_rphy_mbps = best_rphy;
            lut.los_nss       = best_nss;
            lut.los_per       = best_per;
            lut.los_reff_mbps = best_reff / 1e6;
        else
            lut.nlos_rphy_mbps = best_rphy;
            lut.nlos_nss       = best_nss;
            lut.nlos_per       = best_per;
            lut.nlos_reff_mbps = best_reff / 1e6;
        end
    end
end

function r_eff_bps = fast_clean_ampdu_rate(r_phy_bps, nss, p_sub_vec, spec)
    B        = spec.B;
    S_uc     = 1470 * 8;
    L_mpdu   = S_uc + (20 + 8 + 38) * 8;
    L_sub    = 32 + 32 * ceil(L_mpdu / 32);
    L_ampdu  = (B - 1) * L_sub + 32 + L_mpdu;
    tau_pre  = spec.tau_pre + spec.tau_pre_ss * nss;
    tau_data = tau_pre + spec.tau_sym * ceil((22 + L_ampdu) / (r_phy_bps * spec.tau_sym));
    tau_rts  = legacy_ppdu_duration_s(20 * 8, 24e6);
    tau_cts  = legacy_ppdu_duration_s(14 * 8, 24e6);
    tau_ba   = legacy_ppdu_duration_s(32 * 8, 24e6);
    tau_tx   = tau_rts + 3 * 16e-6 + tau_cts + tau_data + tau_ba;

    e_sub = max(0.001, p_sub_vec);
    p_fail = e_sub .^ B;
    b_att  = B .* S_uc .* (1.0 - e_sub);
    r_vec  = 0:5;
    cw_vec = min(16 .* (2 .^ r_vec) - 1, 1023);
    pf_pow = p_fail .^ r_vec;
    w_bar  = sum(pf_pow .* (0.5 .* cw_vec), 2) ./ max(1e-12, sum(pf_pow, 2));
    r_eff_bps = b_att ./ (34e-6 + tau_tx + w_bar .* 9e-6);
end

function R_eff_mbps = prop5_unicast_goodput_mbps(r_phy_bps, nss, p_sub_clean, spec, d_int, T_on_s, chi_CCA)
    % Exact Proposition 5 2x2 CTMC Markov renewal-reward A-MPDU goodput
    sigma   = 9e-6;
    sifs    = 16e-6;
    difs    = 34e-6;
    B       = spec.B;
    S_uc    = 1470 * 8;
    L_mpdu  = S_uc + (20 + 8 + 38) * 8;
    L_sub   = 32 + 32 * ceil(L_mpdu / 32);
    L_ampdu = (B - 1) * L_sub + 32 + L_mpdu;

    tau_rts  = legacy_ppdu_duration_s(20 * 8, 24e6);
    tau_cts  = legacy_ppdu_duration_s(14 * 8, 24e6);
    tau_ba   = legacy_ppdu_duration_s(32 * 8, 24e6);
    tau_pre  = spec.tau_pre + spec.tau_pre_ss * nss;
    tau_data = tau_pre + spec.tau_sym * ceil((22 + L_ampdu) / (r_phy_bps * spec.tau_sym));
    tau_sub  = (tau_data - tau_pre) / B;
    tau_fhs  = tau_rts + sifs + tau_cts;
    tau_succ = tau_fhs + 2 * sifs + tau_data + tau_ba;

    if d_int <= 1e-9
        e_sub = max(0.001, p_sub_clean);
        p_fail = e_sub ^ B;
        b_att  = B * S_uc * (1.0 - e_sub);
        r_vec  = 0:5;
        cw_vec = min(16 .* (2 .^ r_vec) - 1, 1023);
        pf_pow = p_fail .^ r_vec;
        w_bar  = sum(pf_pow .* (0.5 .* cw_vec)) / sum(pf_pow);
        R_eff_mbps = (b_att / (difs + tau_succ + w_bar * sigma)) / 1e6;
        return;
    end

    T_on  = max(1e-6, T_on_s);
    T_off = max(1e-6, T_on * (1.0 - d_int) / max(1e-6, d_int));
    lam   = 1.0 / T_off;
    nu    = lam + 1.0 / T_on;

    e_sub0 = max(0.001, p_sub_clean);
    e_sub1 = max(e_sub0, 0.85);
    P_sifs = ctmc_P2(sifs, d_int, nu);
    M_rts  = seg_M2(tau_rts, 0.0, 0.25, d_int, lam, nu);
    M_cts  = seg_M2(tau_cts, 0.0, 0.25, d_int, lam, nu);
    S_hs   = M_rts * P_sifs * M_cts;
    F_hs   = ctmc_P2(tau_fhs, d_int, nu) - S_hs;
    M_pre  = seg_M2(tau_pre, 0.0, 0.25, d_int, lam, nu);
    H_pre  = S_hs * P_sifs * M_pre;
    P_sub  = ctmc_P2(tau_sub, d_int, nu);
    M_sub  = seg_M2(tau_sub, e_sub0, e_sub1, d_int, lam, nu);
    F_sub  = P_sub - M_sub;
    M_resp = P_sifs * seg_M2(tau_ba, 0.0, 0.25, d_int, lam, nu);

    S_att = H_pre * (P_sub^B - F_sub^B) * M_resp;
    F_att = F_hs + S_hs * ctmc_P2(tau_succ - tau_fhs, d_int, nu) - S_att;

    b_att = zeros(2, 1);
    cur_H = H_pre;
    ones2 = [1.0; 1.0];
    P_pow = cell(B, 1);
    P_pow{1} = eye(2);
    for idx = 2:B
        P_pow{idx} = P_pow{idx - 1} * P_sub;
    end
    for bi = 1:B
        b_att = b_att + S_uc .* ((cur_H * M_sub * P_pow{B - bi + 1} * M_resp) * ones2);
        cur_H = cur_H * P_sub;
    end

    if chi_CCA == 0
        tau_tx = [tau_fhs; tau_fhs] + S_hs * [tau_succ - tau_fhs; tau_succ - tau_fhs];
        tau_idle_eff = difs;
        tau_slot_eff = sigma;
    else
        v_fhs  = tau_in_off2(tau_fhs, d_int, nu);
        v_rest = tau_in_off2(tau_succ - tau_fhs, d_int, nu);
        tau_tx = v_fhs + S_hs * v_rest;
        tau_idle_eff = T_off * (exp(lam * difs) - 1.0);
        p_ok         = exp(-lam * sigma);
        tau_slot_eff = (((1.0 - p_ok) / lam) + (1.0 - p_ok) * tau_idle_eff) / p_ok;
        p_f0   = sum(F_att(1, :));
        r_vec  = 0:5;
        cw_vec = min(16 .* (2 .^ r_vec) - 1, 1023);
        pf_pow = p_f0 .^ r_vec;
        w_bar  = sum(pf_pow .* (0.5 .* cw_vec)) / sum(pf_pow);
        R_eff_mbps = (b_att(1) / (tau_idle_eff + tau_tx(1) + w_bar * tau_slot_eff)) / 1e6;
        return;
    end

    % Hidden-node regime (chi_CCA == 0): exact 12-state renewal linear system
    N_ret = 5;
    n_st  = 2 * (N_ret + 1);
    Q_mc  = zeros(n_st, n_st);
    rew   = zeros(n_st, 1);
    tim   = zeros(n_st, 1);
    for r = 0:N_ret
        CW_r = min(16 * (2^r) - 1, 1023);
        % Exact geometric average over slots 0..CW_r: (1/(CW+1)) sum e^{-nu*(difs+w*sigma)}
        er = exp(-nu * sigma);
        e_mean = exp(-nu * difs) * (1.0 - er^(CW_r + 1)) / ((CW_r + 1) * (1.0 - er));
        W_r = [(1.0 - d_int) + d_int * e_mean, d_int * (1.0 - e_mean); ...
               (1.0 - d_int) * (1.0 - e_mean), d_int + (1.0 - d_int) * e_mean];
        r_next = mod(r + 1, N_ret + 1);
        rows = (2 * r + 1):(2 * r + 2);
        next_cols = (2 * r_next + 1):(2 * r_next + 2);
        Q_mc(rows, 1:2)       = Q_mc(rows, 1:2)       + W_r * S_att;
        Q_mc(rows, next_cols) = Q_mc(rows, next_cols) + W_r * F_att;
        rew(rows) = W_r * b_att;
        tim(rows) = (tau_idle_eff + 0.5 * CW_r * tau_slot_eff) .* ones2 + W_r * tau_tx;
    end
    A_sys = Q_mc.' - eye(n_st);
    A_sys(end, :) = 1.0;
    b_sys = zeros(n_st, 1);
    b_sys(end) = 1.0;
    pi_stat = (A_sys \ b_sys).';
    R_eff_mbps = ((pi_stat * rew) / (pi_stat * tim)) / 1e6;
end

function P = ctmc_P2(dt, d_int, nu)
    e = exp(-nu * dt);
    P = [(1.0 - d_int) + d_int * e,       d_int * (1.0 - e); ...
         (1.0 - d_int) * (1.0 - e),       d_int + (1.0 - d_int) * e];
end

function M = seg_M2(tau, e0, e1, d_int, lam, nu)
    P = ctmc_P2(tau, d_int, nu);
    M = (1.0 - e1) .* P;
    M(1, 1) = M(1, 1) + (e1 - e0) * exp(-lam * tau);
end

function v = tau_in_off2(tau, d_int, nu)
    integ = (1.0 - exp(-nu * tau)) / nu;
    v = [(1.0 - d_int) * tau + d_int * integ; ...
         (1.0 - d_int) * tau - (1.0 - d_int) * integ];
end
