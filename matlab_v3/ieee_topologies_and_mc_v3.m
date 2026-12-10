function topo_mod = ieee_topologies_and_mc_v3()
%IEEE_TOPOLOGIES_AND_MC_V3 Traceable IEEE/Topology-Zoo graphs & 1,000-graph MC generator (C_cal = 0).
%
%   topo_mod = IEEE_TOPOLOGIES_AND_MC_V3() returns function handles compatible with
%   sdn_tree_and_tcam_v2() (topo.num_switches, topo.v_src, topo.ap_egress_switch,
%   topo.edges = [u, v, latency_ms, cap_bps, dist_km]):
%     topo_mod.physical_constants()
%     topo_mod.haversine_km(lat1, lon1, lat2, lon2)
%     topo_mod.compute_link_delay_ms(dist_km, cap_bps, apply_duct_tortuosity)
%     topo_mod.list_reference_topologies()
%     topo_mod.get_reference_topology(name)
%     topo_mod.generate_mc_topologies(n_per_family, seed)
%     topo_mod.is_connected(topo)
%     topo_mod.compute_tree_path_delays_ms(topo, tree)
%     topo_mod.max_node_degree(topo)
%     topo_mod.evaluate_topology_metrics(topo, r_ap_mat, flow_cfg, cfg_v3)
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    topo_mod = struct();
    topo_mod.physical_constants          = @physical_constants;
    topo_mod.haversine_km                = @haversine_km;
    topo_mod.compute_link_delay_ms       = @compute_link_delay_ms;
    topo_mod.list_reference_topologies   = @list_reference_topologies;
    topo_mod.get_reference_topology      = @get_reference_topology;
    topo_mod.generate_mc_topologies      = @generate_mc_topologies;
    topo_mod.is_connected                = @is_connected;
    topo_mod.compute_tree_path_delays_ms = @compute_tree_path_delays_ms;
    topo_mod.max_node_degree             = @max_node_degree;
    topo_mod.evaluate_topology_metrics   = @evaluate_topology_metrics;
end

% =============================================================================
% 1. TRACEABLE PHYSICAL LATENCY CONSTANTS (ITU-T G.652.D, IEEE 802.3, RFC 8239)
% =============================================================================
function p = physical_constants()
    p = struct();
    p.c_km_s       = 299792.458;             % Speed of light in vacuum [km/s]
    p.n_g          = 1.4682;                 % ITU-T Rec. G.652.D SMF group index (1550 nm)
    p.v_fiber_km_s = p.c_km_s / p.n_g;       % ~2.0419e5 km/s
    p.eta_duct     = 1.25;                   % Fiber conduit duct tortuosity factor
    p.L_wire_bits  = 12000.0;                % 1500 B frame serialization length [bits]
    p.tau_fabric_s = 2.5e-6;                 % RFC 8239 switch fabric forwarding [s/hop]
    p.tau_queue_s  = 10.0e-6;                % IEEE 802.1p bounded queueing delay [s/hop]
    p.tau_tcam_s   = 1.0e-3;                 % ONF TS-025 OpenFlow TCAM write [s]
    p.R_1g         = 1.0e9;                  % IEEE 802.3 1000BASE-X [bps]
    p.R_10g        = 10.0e9;                 % IEEE 802.3 10GBASE-LR [bps]
    p.R_40g        = 40.0e9;                 % IEEE 802.3 40GBASE-LR4 [bps]
end

function d_km = haversine_km(lat1, lon1, lat2, lon2)
    R_earth = 6371.0;
    deg2rad = pi / 180.0;
    phi1 = double(lat1) .* deg2rad;
    phi2 = double(lat2) .* deg2rad;
    dphi = (double(lat2) - double(lat1)) .* deg2rad;
    dlam = (double(lon2) - double(lon1)) .* deg2rad;
    a = sin(0.5 .* dphi).^2 + cos(phi1) .* cos(phi2) .* sin(0.5 .* dlam).^2;
    d_km = 2.0 * R_earth .* asin(min(1.0, sqrt(max(0.0, a))));
end

function lat_ms = compute_link_delay_ms(dist_km, cap_bps, apply_duct_tortuosity)
    if nargin < 3 || isempty(apply_duct_tortuosity)
        apply_duct_tortuosity = true;
    end
    p = physical_constants();
    d_eff = double(dist_km);
    if apply_duct_tortuosity
        d_eff = p.eta_duct .* d_eff;
    end
    tau_prop_s   = d_eff ./ p.v_fiber_km_s;
    tau_serial_s = p.L_wire_bits ./ double(cap_bps);
    lat_ms       = (tau_prop_s + tau_serial_s + p.tau_fabric_s + p.tau_queue_s) .* 1e3;
end

function names = list_reference_topologies()
    names = {'TIA942_3Tier_Campus', 'Clos_k4_LeafSpine', 'Abilene_Internet2', ...
             'NSFNET_T3', 'COST239_Europe', 'GEANT_Europe'};
end

% =============================================================================
% 2. 6 EXACT IEEE / TOPOLOGY-ZOO / STRUCTURED ENTERPRISE REFERENCE TOPOLOGIES
% =============================================================================
function topo = get_reference_topology(name)
    p = physical_constants();
    key = lower(strtrim(char(name)));

    switch key
        case {'tia942_3tier_campus', 'tia942'}
            % 18 switches: 1..2 Core, 3..6 Dual-Homed Dist, 7..18 Access; 33 bidirectional links
            V = 18;
            pairs = zeros(33, 2);
            dists = zeros(33, 1);
            caps  = zeros(33, 1);
            idx = 0;
            % Core-to-Core (1 link, 50 m, 10G)
            idx = idx + 1;
            pairs(idx, :) = [1, 2]; dists(idx) = 0.05; caps(idx) = p.R_10g;
            % Core-to-Dist (8 links, 100..150 m, 10G)
            for c = 1:2
                for d = 3:6
                    idx = idx + 1;
                    pairs(idx, :) = [c, d];
                    dists(idx) = 0.10 + 0.015 * (d - 3) + 0.01 * (c - 1);
                    caps(idx)  = p.R_10g;
                end
            end
            % Dist-to-Access dual-homed (24 links, 150..250 m, 1G)
            for a = 7:12
                for d = 3:4
                    idx = idx + 1;
                    pairs(idx, :) = [d, a];
                    dists(idx) = 0.15 + 0.015 * (a - 7) + 0.01 * (d - 3);
                    caps(idx)  = p.R_1g;
                end
            end
            for a = 13:18
                for d = 5:6
                    idx = idx + 1;
                    pairs(idx, :) = [d, a];
                    dists(idx) = 0.15 + 0.015 * (a - 13) + 0.01 * (d - 5);
                    caps(idx)  = p.R_1g;
                end
            end
            node_names = [arrayfun(@(k) sprintf('Core%d', k), 1:2, 'UniformOutput', false), ...
                          arrayfun(@(k) sprintf('Dist%d', k), 1:4, 'UniformOutput', false), ...
                          arrayfun(@(k) sprintf('Acc%d',  k), 1:12,'UniformOutput', false)];
            topo = assemble_topology('TIA942_3Tier_Campus', 'Campus', V, 1, 7:18, ...
                pairs, dists, caps, node_names, true);

        case {'clos_k4_leafspine', 'clos'}
            % k=4 Folded Clos (Al-Fares SIGCOMM 2008): 1..4 Spine, 5..12 Aggr, 13..20 ToR; 32 links
            V = 20;
            pairs = zeros(32, 2);
            dists = repmat(0.10, 32, 1); % 100 m OM4/SMF campus DC links
            caps  = repmat(p.R_10g, 32, 1);
            idx = 0;
            for pod = 1:4
                a1 = 4 + 2 * (pod - 1) + 1;
                a2 = a1 + 1;
                t1 = 12 + 2 * (pod - 1) + 1;
                t2 = t1 + 1;
                % Spine 1,2 -> a1; Spine 3,4 -> a2 (4 links per pod -> 16 total)
                pairs(idx + 1, :) = [1, a1];
                pairs(idx + 2, :) = [2, a1];
                pairs(idx + 3, :) = [3, a2];
                pairs(idx + 4, :) = [4, a2];
                % Pod Aggr <-> ToR bipartite (4 links per pod -> 16 total)
                pairs(idx + 5, :) = [a1, t1];
                pairs(idx + 6, :) = [a1, t2];
                pairs(idx + 7, :) = [a2, t1];
                pairs(idx + 8, :) = [a2, t2];
                idx = idx + 8;
            end
            node_names = [arrayfun(@(k) sprintf('Spine%d', k), 1:4, 'UniformOutput', false), ...
                          arrayfun(@(k) sprintf('Aggr%d',  k), 1:8, 'UniformOutput', false), ...
                          arrayfun(@(k) sprintf('ToR%d',   k), 1:8, 'UniformOutput', false)];
            topo = assemble_topology('Clos_k4_LeafSpine', 'DataCenter', V, 1, 13:20, ...
                pairs, dists, caps, node_names, true);

        case {'abilene_internet2', 'abilene'}
            node_names = {'STTL', 'SNVA', 'LOSA', 'DNVR', 'KSCY', 'HSTN', ...
                          'CHIN', 'IPLS', 'ATLA', 'WASH', 'NYCM'};
            coords = [ ...
                47.6062, -122.3321; ... % 1 STTL
                37.3688, -122.0363; ... % 2 SNVA
                34.0522, -118.2437; ... % 3 LOSA
                39.7392, -104.9903; ... % 4 DNVR
                39.0997,  -94.5786; ... % 5 KSCY
                29.7604,  -95.3698; ... % 6 HSTN
                41.8781,  -87.6298; ... % 7 CHIN
                39.7684,  -86.1581; ... % 8 IPLS
                33.7490,  -84.3880; ... % 9 ATLA
                38.9072,  -77.0369; ... % 10 WASH
                40.7128,  -74.0060];    % 11 NYCM
            pairs = [ ...
                1, 2; 1, 4; 2, 3; 2, 4; 3, 6; 4, 5; 5, 6; ...
                5, 8; 6, 9; 7, 8; 7, 11; 8, 9; 9, 10; 10, 11];
            dists = haversine_km(coords(pairs(:, 1), 1), coords(pairs(:, 1), 2), ...
                                 coords(pairs(:, 2), 1), coords(pairs(:, 2), 2));
            caps  = repmat(p.R_10g, size(pairs, 1), 1);
            topo  = assemble_topology('Abilene_Internet2', 'WAN', 11, 7, [1:6, 8:11], ...
                pairs, dists, caps, node_names, true);

        case {'nsfnet_t3', 'nsfnet'}
            node_names = {'SEA', 'PAO', 'SAN', 'SLC', 'BOU', 'LNK', 'CMI', ...
                          'ANN', 'PIT', 'ITH', 'PRI', 'COL', 'ATL', 'HOU'};
            coords = [ ...
                47.6062, -122.3321; ... % 1 SEA
                37.4419, -122.1430; ... % 2 PAO
                32.7157, -117.1611; ... % 3 SAN
                40.7608, -111.8910; ... % 4 SLC
                40.0150, -105.2705; ... % 5 BOU
                40.8136,  -96.7026; ... % 6 LNK
                40.1164,  -88.2434; ... % 7 CMI
                42.2808,  -83.7430; ... % 8 ANN
                40.4406,  -79.9959; ... % 9 PIT
                42.4430,  -76.5019; ... % 10 ITH
                40.3573,  -74.6672; ... % 11 PRI
                38.9897,  -76.9378; ... % 12 COL
                33.7490,  -84.3880; ... % 13 ATL
                29.7604,  -95.3698];    % 14 HOU
            pairs = [ ...
                1, 2; 1, 4; 1, 7; 2, 3; 2, 4; 3, 5; 3, 14; ...
                4, 5; 4, 8; 5, 6; 5, 9; 6, 7; 7, 8; 8, 10; ...
                9, 11; 9, 13; 10, 11; 10, 12; 11, 12; 12, 13; 13, 14];
            dists = haversine_km(coords(pairs(:, 1), 1), coords(pairs(:, 1), 2), ...
                                 coords(pairs(:, 2), 1), coords(pairs(:, 2), 2));
            caps  = repmat(p.R_10g, size(pairs, 1), 1);
            topo  = assemble_topology('NSFNET_T3', 'WAN', 14, 7, [1:6, 8:14], ...
                pairs, dists, caps, node_names, true);

        case {'cost239_europe', 'cost239'}
            node_names = {'London', 'Paris', 'Amsterdam', 'Brussels', 'Luxembourg', ...
                          'Frankfurt', 'Prague', 'Vienna', 'Zurich', 'Milan', 'Copenhagen'};
            coords = [ ...
                51.5074, -0.1278; ... % 1 London
                48.8566,  2.3522; ... % 2 Paris
                52.3676,  4.9041; ... % 3 Amsterdam
                50.8503,  4.3517; ... % 4 Brussels
                49.6116,  6.1319; ... % 5 Luxembourg
                50.1109,  8.6821; ... % 6 Frankfurt
                50.0755, 14.4378; ... % 7 Prague
                48.2082, 16.3738; ... % 8 Vienna
                47.3769,  8.5417; ... % 9 Zurich
                45.4642,  9.1900; ... % 10 Milan
                55.6761, 12.5683];    % 11 Copenhagen
            pairs = [ ...
                1, 2; 1, 3; 1, 4; 1, 11; ...
                2, 3; 2, 4; 2, 5; 2, 9; 2, 10; ...
                3, 4; 3, 6; 3, 11; ...
                4, 5; 4, 6; ...
                5, 6; 5, 9; ...
                6, 7; 6, 8; 6, 9; 6, 11; ...
                7, 8; 7, 9; 7, 11; ...
                8, 9; 8, 10; ...
                9, 10];
            dists = haversine_km(coords(pairs(:, 1), 1), coords(pairs(:, 1), 2), ...
                                 coords(pairs(:, 2), 1), coords(pairs(:, 2), 2));
            caps  = repmat(p.R_40g, size(pairs, 1), 1);
            topo  = assemble_topology('COST239_Europe', 'WAN', 11, 6, [1:5, 7:11], ...
                pairs, dists, caps, node_names, true);

        case {'geant_europe', 'geant'}
            node_names = {'LIS', 'MAD', 'PAR', 'LON', 'DUB', 'BRU', 'AMS', 'LUX', ...
                          'FRA', 'GEN', 'MIL', 'ATH', 'VIE', 'PRA', 'BER', 'COP', ...
                          'OSL', 'STO', 'ZAG', 'BUD', 'WAW', 'ROM'};
            coords = [ ...
                38.7223, -9.1393; ... % 1 LIS
                40.4168, -3.7038; ... % 2 MAD
                48.8566,  2.3522; ... % 3 PAR
                51.5074, -0.1278; ... % 4 LON
                53.3498, -6.2603; ... % 5 DUB
                50.8503,  4.3517; ... % 6 BRU
                52.3676,  4.9041; ... % 7 AMS
                49.6116,  6.1319; ... % 8 LUX
                50.1109,  8.6821; ... % 9 FRA
                46.2044,  6.1432; ... % 10 GEN
                45.4642,  9.1900; ... % 11 MIL
                37.9838, 23.7275; ... % 12 ATH
                48.2082, 16.3738; ... % 13 VIE
                50.0755, 14.4378; ... % 14 PRA
                52.5200, 13.4050; ... % 15 BER
                55.6761, 12.5683; ... % 16 COP
                59.9139, 10.7522; ... % 17 OSL
                59.3293, 18.0686; ... % 18 STO
                45.8150, 15.9819; ... % 19 ZAG
                47.4979, 19.0402; ... % 20 BUD
                52.2297, 21.0122; ... % 21 WAW
                41.9028, 12.4964];    % 22 ROM
            pairs = [ ...
                1, 2; 1, 4; 2, 3; 2, 10; 3, 4; 3, 6; 3, 10; ...
                4, 5; 4, 7; 5, 6; 6, 7; 6, 8; 7, 9; 7, 16; ...
                8, 9; 9, 10; 9, 14; 9, 15; 9, 21; 10, 11; ...
                11, 13; 11, 22; 12, 13; 12, 22; 13, 14; 13, 19; ...
                13, 20; 14, 15; 14, 21; 15, 16; 15, 21; 16, 17; ...
                16, 18; 17, 18; 19, 20; 20, 21];
            dists = haversine_km(coords(pairs(:, 1), 1), coords(pairs(:, 1), 2), ...
                                 coords(pairs(:, 2), 1), coords(pairs(:, 2), 2));
            caps  = repmat(p.R_40g, size(pairs, 1), 1);
            topo  = assemble_topology('GEANT_Europe', 'WAN', 22, 9, [1:8, 10:22], ...
                pairs, dists, caps, node_names, true);

        otherwise
            error('ieee_topologies_and_mc_v3:UnknownTopology', ...
                'Unknown reference topology "%s".', char(name));
    end
end

function topo = assemble_topology(name, category, V, v_src, ap_eg, pairs, dists_km, caps_bps, node_names, apply_duct)
    lat_ms = compute_link_delay_ms(dists_km, caps_bps, apply_duct);
    m = size(pairs, 1);
    edges = zeros(2 * m, 5);
    edges(1:m, :)         = [pairs(:, 1), pairs(:, 2), lat_ms, caps_bps, dists_km];
    edges((m + 1):(2*m), :) = [pairs(:, 2), pairs(:, 1), lat_ms, caps_bps, dists_km];

    topo = struct( ...
        'name',             name, ...
        'category',         category, ...
        'num_switches',     V, ...
        'v_src',            v_src, ...
        'ap_egress_switch', ap_eg(:).', ...
        'edges',            edges, ...
        'undirected_links', m, ...
        'node_names',       {node_names});
end

% =============================================================================
% 3. DETERMINISTIC 1,000-GRAPH MONTE CARLO GENERATOR (4 x 250 CONNECTED GRAPHS)
% =============================================================================
function mc_list = generate_mc_topologies(n_per_family, seed)
    if nargin < 1 || isempty(n_per_family)
        n_per_family = 250;
    end
    if nargin < 2 || isempty(seed)
        seed = 202612;
    end

    prev_rng = rng();
    rng(seed, 'twister');

    p = physical_constants();
    families = {'Waxman_Campus', 'Waxman_Metro', 'Barabasi_Albert', 'Perturbed_Hier_Campus'};
    n_tot = 4 * n_per_family;
    mc_list = cell(n_tot, 1);
    g_idx = 0;

    for ifam = 1:4
        fam = families{ifam};
        for rep = 1:n_per_family
            g_idx = g_idx + 1;
            V = 12 + mod(g_idx * 7 + rep * 3, 37); % |V| spanning [12, 48]

            switch fam
                case 'Waxman_Campus'
                    L_box = 1.0; % 1.0 x 1.0 km -> max span ~1.41 km ([0.05, 1.5] km)
                    xy = L_box .* rand(V, 2);
                    [pairs, dists] = build_waxman_edges(xy, 0.4, 0.4, 0.05, 1.5);
                    [pairs, dists] = ensure_connected_graph(pairs, dists, xy, 0.05);
                    caps = assign_tier_capacities(pairs, V, p.R_10g, p.R_1g);
                    v_src = 1;
                    ap_eg = pick_leaf_or_nonroot_aps(V, v_src, pairs);

                case 'Waxman_Metro'
                    L_box = 280.0; % 280 x 280 km -> spans [10, 400] km
                    xy = L_box .* rand(V, 2);
                    [pairs, dists] = build_waxman_edges(xy, 0.4, 0.4, 10.0, 400.0);
                    [pairs, dists] = ensure_connected_graph(pairs, dists, xy, 10.0);
                    caps = repmat(p.R_10g, size(pairs, 1), 1);
                    v_src = 1;
                    ap_eg = pick_leaf_or_nonroot_aps(V, v_src, pairs);

                case 'Barabasi_Albert'
                    xy = 1.0 .* rand(V, 2);
                    [pairs, dists] = build_ba_edges(V, 3, 2, xy, 0.05, 1.5);
                    caps = assign_tier_capacities(pairs, V, p.R_10g, p.R_1g);
                    degs = accumarray([pairs(:, 1); pairs(:, 2)], 1, [V, 1]);
                    [~, v_src] = max(degs); % highest-degree hub as ingress root
                    ap_eg = pick_leaf_or_nonroot_aps(V, v_src, pairs);

                case 'Perturbed_Hier_Campus'
                    [pairs, dists, caps, v_src, ap_eg] = build_perturbed_hier_campus(V, p);
            end

            node_names = arrayfun(@(k) sprintf('N%d', k), 1:V, 'UniformOutput', false);
            mc_list{g_idx} = assemble_topology(sprintf('%s_%03d', fam, rep), fam, ...
                V, v_src, ap_eg, pairs, dists, caps, node_names, true);
        end
    end
    rng(prev_rng);
end

function [pairs, dists] = build_waxman_edges(xy, alpha_w, beta_w, d_min, d_max)
    V = size(xy, 1);
    dx = xy(:, 1) - xy(:, 1).';
    dy = xy(:, 2) - xy(:, 2).';
    D_mat = min(d_max, max(d_min, sqrt(dx.^2 + dy.^2)));
    L_max = max(D_mat(:));
    P_mat = alpha_w .* exp(-D_mat ./ max(1e-9, beta_w * L_max));
    U_mat = rand(V, V);
    adj   = triu(U_mat < P_mat, 1);
    [u, v] = find(adj);
    pairs = [u, v];
    if isempty(pairs)
        pairs = [1, 2];
    end
    dists = D_mat(sub2ind([V, V], pairs(:, 1), pairs(:, 2)));
end

function [pairs, dists] = build_ba_edges(V, m0, m_add, xy, d_min, d_max)
    % Initial m0-clique
    pairs = [];
    for a = 1:m0
        for b = (a + 1):m0
            pairs = [pairs; a, b]; %#ok<AGROW>
        end
    end
    deg = accumarray([pairs(:, 1); pairs(:, 2)], 1, [V, 1]);

    for new_v = (m0 + 1):V
        existing = 1:(new_v - 1);
        w_deg = deg(existing);
        chosen = zeros(1, min(m_add, numel(existing)));
        c_cnt = 0;
        while c_cnt < numel(chosen)
            tot_w = sum(w_deg);
            if tot_w <= 0
                pick_idx = randi(numel(existing));
            else
                cdf_w = cumsum(w_deg) ./ tot_w;
                pick_idx = find(cdf_w >= rand(), 1, 'first');
            end
            cand = existing(pick_idx);
            if ~ismember(cand, chosen(1:c_cnt))
                c_cnt = c_cnt + 1;
                chosen(c_cnt) = cand;
                w_deg(pick_idx) = 0;
            end
        end
        for c = 1:numel(chosen)
            pairs = [pairs; chosen(c), new_v]; %#ok<AGROW>
            deg(chosen(c)) = deg(chosen(c)) + 1;
            deg(new_v)     = deg(new_v) + 1;
        end
    end

    dx = xy(pairs(:, 1), 1) - xy(pairs(:, 2), 1);
    dy = xy(pairs(:, 1), 2) - xy(pairs(:, 2), 2);
    dists = min(d_max, max(d_min, sqrt(dx.^2 + dy.^2)));
end

function [pairs, dists, caps, v_src, ap_eg] = build_perturbed_hier_campus(V, p)
    n_core = max(2, round(0.15 * V));
    n_dist = max(2, round(0.25 * V));

    c_idx = 1:n_core;
    d_idx = (n_core + 1):(n_core + n_dist);
    a_idx = (n_core + n_dist + 1):V;

    pairs = [];
    caps  = [];
    dists = [];
    % Core ring/mesh
    for i = 1:(numel(c_idx) - 1)
        pairs = [pairs; c_idx(i), c_idx(i + 1)]; %#ok<AGROW>
        dists = [dists; 0.05 + 0.05 * rand()]; %#ok<AGROW>
        caps  = [caps; p.R_10g]; %#ok<AGROW>
    end
    % Core-Dist dual uplink + perturbation
    for id = 1:numel(d_idx)
        dn = d_idx(id);
        c1 = c_idx(1 + mod(id - 1, numel(c_idx)));
        c2 = c_idx(1 + mod(id, numel(c_idx)));
        pairs = [pairs; c1, dn]; %#ok<AGROW>
        dists = [dists; 0.10 + 0.15 * rand()]; %#ok<AGROW>
        caps  = [caps; p.R_10g]; %#ok<AGROW>
        if c2 ~= c1 && rand() < 0.85
            pairs = [pairs; c2, dn]; %#ok<AGROW>
            dists = [dists; 0.10 + 0.15 * rand()]; %#ok<AGROW>
            caps  = [caps; p.R_10g]; %#ok<AGROW>
        end
    end
    % Dist-Access dual/single uplink + lateral perturbation
    for ia = 1:numel(a_idx)
        an = a_idx(ia);
        d1 = d_idx(1 + mod(ia - 1, numel(d_idx)));
        d2 = d_idx(1 + mod(ia, numel(d_idx)));
        pairs = [pairs; d1, an]; %#ok<AGROW>
        dists = [dists; 0.15 + 0.35 * rand()]; %#ok<AGROW>
        caps  = [caps; p.R_1g]; %#ok<AGROW>
        if d2 ~= d1 && rand() < 0.70
            pairs = [pairs; d2, an]; %#ok<AGROW>
            dists = [dists; 0.15 + 0.35 * rand()]; %#ok<AGROW>
            caps  = [caps; p.R_1g]; %#ok<AGROW>
        end
        if ia < numel(a_idx) && rand() < 0.20
            pairs = [pairs; an, a_idx(ia + 1)]; %#ok<AGROW>
            dists = [dists; 0.08 + 0.20 * rand()]; %#ok<AGROW>
            caps  = [caps; p.R_1g]; %#ok<AGROW>
        end
    end

    % Deduplicate undirected edges
    pairs_s = sort(pairs, 2);
    [~, uniq_idx] = unique(pairs_s, 'rows', 'stable');
    pairs = pairs_s(uniq_idx, :);
    dists = dists(uniq_idx);
    caps  = caps(uniq_idx);

    v_src = 1;
    ap_eg = a_idx;
end

function [pairs, dists] = ensure_connected_graph(pairs, dists, xy, d_min)
    V = size(xy, 1);
    while true
        vis = bfs_reachable(V, pairs, 1);
        if all(vis)
            break;
        end
        reach_nodes   = find(vis);
        unreach_nodes = find(~vis);
        best_d = Inf;
        best_u = reach_nodes(1);
        best_v = unreach_nodes(1);
        for iu = 1:numel(reach_nodes)
            u = reach_nodes(iu);
            dv = sqrt((xy(u, 1) - xy(unreach_nodes, 1)).^2 + (xy(u, 2) - xy(unreach_nodes, 2)).^2);
            [dm, loc] = min(dv);
            if dm < best_d
                best_d = dm;
                best_u = u;
                best_v = unreach_nodes(loc);
            end
        end
        pairs = [pairs; min(best_u, best_v), max(best_u, best_v)]; %#ok<AGROW>
        dists = [dists; max(d_min, best_d)]; %#ok<AGROW>
    end
end

function caps = assign_tier_capacities(pairs, V, cap_hi, cap_lo)
    degs = accumarray([pairs(:, 1); pairs(:, 2)], 1, [V, 1]);
    med_d = median(degs);
    is_core = (degs(pairs(:, 1)) >= med_d) & (degs(pairs(:, 2)) >= med_d);
    caps = repmat(cap_lo, size(pairs, 1), 1);
    caps(is_core) = cap_hi;
end

function ap_eg = pick_leaf_or_nonroot_aps(V, v_src, pairs)
    degs = accumarray([pairs(:, 1); pairs(:, 2)], 1, [V, 1]);
    non_root = setdiff(1:V, v_src);
    [~, ord] = sort(degs(non_root), 'ascend');
    n_ap = min(numel(non_root), max(4, round(0.55 * V)));
    ap_eg = sort(non_root(ord(1:n_ap)));
end

function vis = bfs_reachable(V, pairs, start_node)
    vis = false(1, V);
    q = start_node;
    vis(start_node) = true;
    head = 1;
    while head <= numel(q)
        u = q(head);
        head = head + 1;
        n1 = pairs(pairs(:, 1) == u, 2);
        n2 = pairs(pairs(:, 2) == u, 1);
        nbrs = [n1; n2];
        for k = 1:numel(nbrs)
            v = nbrs(k);
            if ~vis(v)
                vis(v) = true;
                q(end + 1) = v; %#ok<AGROW>
            end
        end
    end
end

% =============================================================================
% 4. CONNECTIVITY, TREE PATH DELAYS & DEGREE HELPERS
% =============================================================================
function ok = is_connected(topo)
    pairs = topo.edges(:, 1:2);
    vis = bfs_reachable(topo.num_switches, pairs, topo.v_src);
    ok  = all(vis);
end

function [tau_wire_ms, hop_counts] = compute_tree_path_delays_ms(topo, tree)
    A = numel(topo.ap_egress_switch);
    tau_wire_ms = zeros(A, 1);
    hop_counts  = zeros(A, 1);
    v_src = topo.v_src;
    for j = 1:A
        cur = topo.ap_egress_switch(j);
        d_ms = 0.0;
        hops = 0;
        while cur ~= v_src && cur ~= 0
            e_p = tree.parent_edge(cur);
            if e_p <= 0
                break;
            end
            d_ms = d_ms + topo.edges(e_p, 3);
            hops = hops + 1;
            cur  = tree.parent_sw(cur);
        end
        tau_wire_ms(j) = d_ms;
        hop_counts(j)  = hops;
    end
end

function d_max = max_node_degree(topo)
    pairs = sort(topo.edges(:, 1:2), 2);
    uniq_p = unique(pairs, 'rows');
    degs = accumarray([uniq_p(:, 1); uniq_p(:, 2)], 1, [topo.num_switches, 1]);
    d_max = max(degs);
end

function met = evaluate_topology_metrics(topo, r_ap_mat, flow_cfg, cfg_v3)
    %EVALUATE_TOPOLOGY_METRICS Evaluate Prop. 10 wired load, TCAM bounds & path delays.
    sdn = sdn_tree_and_tcam_v2();
    S = size(r_ap_mat, 1);
    A = numel(topo.ap_egress_switch);

    L_src = flow_cfg.S_src + cfg_v3.sdn.L_oh_wire;
    L_fec = flow_cfg.S_fec + cfg_v3.sdn.L_oh_wire;
    C_vec = flow_cfg.C_layers;
    L_max = flow_cfg.L_max;
    q_factor = floor(log2(L_max)) + 1;

    bw_mode1_bps = 0.0;
    bw_mode0_bps = 0.0;
    bw_edge_bps  = 0.0;
    bw_n2p_bps   = 0.0;
    bw_n5b_bps   = 0.0;

    max_tcam_aligned = 0;
    max_tcam_exact   = 0;
    max_prop10_bound = 0;
    all_prop10_ok    = true;
    tau_wire_all_ms  = [];

    for i = 1:S
        k_ap_vec = zeros(1, A);
        for j = 1:A
            r_req = min(flow_cfg.R_max, max(0, round(r_ap_mat(i, j))));
            k_sel = find(C_vec >= r_req, 1, 'first') - 1;
            if isempty(k_sel)
                k_sel = L_max;
            end
            k_ap_vec(j) = k_sel;
        end

        tr_i = sdn.build_multicast_tree(topo, 1:A, k_ap_vec);
        [tw_ms, hops] = compute_tree_path_delays_ms(topo, tr_i);
        if i == 1
            tau_wire_all_ms = tw_ms;
        end

        bw_i = sdn.compute_wired_and_ingress_bw(topo, tr_i, flow_cfg, cfg_v3.sdn, 1, 0);
        bw_mode1_bps = bw_mode1_bps + bw_i.total_net_mode1_bps;
        bw_mode0_bps = bw_mode0_bps + bw_i.total_net_mode0_bps;
        bw_edge_bps  = bw_edge_bps  + bw_i.total_net_edge_bps;

        k_root = tr_i.k_max_sw(topo.v_src);
        c_root = C_vec(k_root + 1);
        r_n2p_pkt = (flow_cfg.K_pkt * L_src + c_root * L_fec) / flow_cfg.T_w;
        bw_n2p_bps = bw_n2p_bps + (1 + nnz(tr_i.tree_edges)) * r_n2p_pkt;

        c_ap_vec = C_vec(k_ap_vec + 1);
        r_ap_bps = (flow_cfg.K_pkt .* L_src + c_ap_vec .* L_fec) ./ flow_cfg.T_w;
        bw_n5b_bps = bw_n5b_bps + sum((1 + hops(:).') .* r_ap_bps);

        sw_tbl = sdn.compile_switch_flow_table(topo, tr_i, k_ap_vec, ...
            cfg_v3.sdn.Lambda_base_32, L_max, cfg_v3.sdn.W_bits);
        for v = 1:topo.num_switches
            if ~sw_tbl(v).in_tree
                continue;
            end
            deg_out_T = nnz(topo.edges(:, 1) == v & tr_i.tree_edges) + ...
                        nnz(topo.ap_egress_switch == v);
            b_v = 1 + min(deg_out_T, L_max) * q_factor;
            if sw_tbl(v).r_aligned > b_v
                all_prop10_ok = false;
            end
            max_tcam_aligned = max(max_tcam_aligned, sw_tbl(v).r_aligned);
            max_prop10_bound = max(max_prop10_bound, b_v);
            r_exact_v = 1 + C_vec(tr_i.k_max_sw(v) + 1);
            max_tcam_exact = max(max_tcam_exact, r_exact_v);
        end
    end

    d_max = max_node_degree(topo);
    pruning_sav_pct = 100.0 * (1.0 - bw_mode1_bps / max(1e-12, bw_edge_bps));

    met = struct( ...
        'name',             topo.name, ...
        'category',         topo.category, ...
        'V',                topo.num_switches, ...
        'E_undir',          topo.undirected_links, ...
        'A_aps',            A, ...
        'delta_max',        d_max, ...
        'bw_mode1_mbps',    bw_mode1_bps / 1e6, ...
        'bw_mode0_mbps',    bw_mode0_bps / 1e6, ...
        'bw_edge_mbps',     bw_edge_bps  / 1e6, ...
        'bw_n2plus_mbps',   bw_n2p_bps   / 1e6, ...
        'bw_n5b_mbps',      bw_n5b_bps   / 1e6, ...
        'pruning_sav_pct',  pruning_sav_pct, ...
        'max_tcam_aligned', max_tcam_aligned, ...
        'max_tcam_exact',   max_tcam_exact, ...
        'prop10_bound_sw',  max_prop10_bound, ...
        'prop10_bound_deg', 1 + min(d_max, L_max) * q_factor, ...
        'all_prop10_ok',    all_prop10_ok, ...
        'delay_min_ms',     min(tau_wire_all_ms), ...
        'delay_mean_ms',    mean(tau_wire_all_ms), ...
        'delay_max_ms',     max(tau_wire_all_ms));
end
