function run_v4_all_15min_experiments(action, varargin)
%RUN_V4_ALL_15MIN_EXPERIMENTS Batch runner & CSV exporter for Bx-SDN MATLAB v4.
%
%   Usage:
%     RUN_V4_ALL_15MIN_EXPERIMENTS()
%       Computes any missing per-seed caches across exp_v4_1..5 (seeds 101..130),
%       exp_v4_2 Clos campus scaling (A in {4, 8, 16, 32, 64}), and exp_v4_5
%       ns-3 matched 80-UE subset, then aggregates and exports all CSVs.
%
%     RUN_V4_ALL_15MIN_EXPERIMENTS('worker', task_tag, seeds)
%       Multi-process worker mode (100% base MATLAB, zero Parallel Computing
%       Toolbox). Computes atomic per-seed .mat files inside results/_seed_cache/
%       for task_tag in {'exp_v4_1'..'exp_v4_5', 'exp_v4_2_scaling', 'exp_v4_5_80ue'}.
%
%     RUN_V4_ALL_15MIN_EXPERIMENTS('aggregate')
%       Aggregates all cached seed files, computes the 2D Regime-of-Dominance
%       Phase Map, validates zero NaN/Inf across all numeric outputs, and writes
%       all CSVs into matlab_v4/results/.
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    if nargin < 1 || isempty(action)
        action = 'all';
    end

    root_dir    = fileparts(mfilename('fullpath'));
    results_dir = fullfile(root_dir, 'results');
    cache_dir   = fullfile(results_dir, '_seed_cache');
    addpath(root_dir);
    ensure_dir(results_dir);
    ensure_dir(cache_dir);

    act_key = lower(strtrim(char(action)));
    switch act_key
        case 'worker'
            assert(numel(varargin) >= 2, 'run_v4_all_15min_experiments:WorkerArgs', ...
                'Usage: run_v4_all_15min_experiments(''worker'', task_tag, seeds)');
            task_tag = char(varargin{1});
            seeds    = double(varargin{2}(:))';
            run_worker_task(task_tag, seeds, cache_dir);
        case 'aggregate'
            run_aggregate_and_export(results_dir, cache_dir, false);
        case 'all'
            all_seeds = 101:130;
            tags = {'exp_v4_1', 'exp_v4_2', 'exp_v4_3', 'exp_v4_4', 'exp_v4_5', ...
                    'exp_v4_2_scaling', 'exp_v4_5_80ue'};
            for ti = 1:numel(tags)
                run_worker_task(tags{ti}, all_seeds, cache_dir);
            end
            run_aggregate_and_export(results_dir, cache_dir, true);
        otherwise
            error('run_v4_all_15min_experiments:UnknownAction', ...
                'Unknown action "%s".', char(action));
    end
end

% =============================================================================
% 1. WORKER EXECUTION & ATOMIC PER-SEED .MAT CACHING
% =============================================================================
function run_worker_task(task_tag, seeds, cache_dir)
    lut       = raptorq_rref_partial_v4('init');
    arch_list = baselines_and_wired_v4('list');
    n_arch    = numel(arch_list);
    scale_A_vec = [4, 8, 16, 32, 64];
    scale_archs = {'bx_sdn_vnf', 'bx_sdn_cooperative', 'edge_only_sdn_drop', ...
                   'sender_adaptive_fec', 'oracle_static_fec', 'safec_layered_igmp', 'in_ap_m2u'};

    for si = 1:numel(seeds)
        sd = round(seeds(si));
        out_path = fullfile(cache_dir, sprintf('%s_seed_%d.mat', task_tag, sd));
        if exist(out_path, 'file') == 2
            continue;
        end
        t0 = tic;
        if strcmp(task_tag, 'exp_v4_2_scaling')
            nA = numel(scale_A_vec);
            nS = numel(scale_archs);
            summaries = zeros(nA, nS, 32);
            for ai = 1:nA
                A_val = scale_A_vec(ai);
                scen = load_v4_scenario('exp_v4_2', sd, struct('scale_A_override', A_val));
                rc   = build_ref_cache_base(scen, lut);
                for ki = 1:nS
                    [ts, sm] = simulate_v4_900s_scenario(scen, scale_archs{ki}, lut, rc);
                    summaries(ai, ki, :) = pack_summary_vec(sm);
                    if strcmp(scale_archs{ki}, 'bx_sdn_vnf')
                        rc.bx_sdn_vnf_mean_mc_rho = sm.meanMcRho;
                    elseif strcmp(scale_archs{ki}, 'edge_only_sdn_drop')
                        rc.edge_only_wired_core_mbps = ts.wiredCoreMbps;
                    end
                end
            end
            atomic_save_mat(out_path, struct('task_tag', task_tag, 'seed', sd, ...
                'A_vec', scale_A_vec, 'arch_ids', {scale_archs}, 'summaries', summaries));
        elseif strcmp(task_tag, 'exp_v4_5_80ue')
            scen = load_v4_scenario('exp_v4_5', sd, struct('ns3_subset_only', true));
            [summaries, ~] = run_all_17_archs_for_scen(scen, arch_list, lut, false);
            atomic_save_mat(out_path, struct('task_tag', task_tag, 'seed', sd, ...
                'n_arch', n_arch, 'summaries', summaries));
        else
            scen = load_v4_scenario(task_tag, sd);
            [summaries, ts_core] = run_all_17_archs_for_scen(scen, arch_list, lut, true);
            atomic_save_mat(out_path, struct('task_tag', task_tag, 'seed', sd, ...
                'n_arch', n_arch, 'summaries', summaries, 'ts_core', ts_core));
        end
        fprintf('[worker] %s seed=%d saved in %.2fs\n', task_tag, sd, toc(t0));
    end
end

function rc = build_ref_cache_base(scen, lut)
    topo = baselines_and_wired_v4('build_topology', scen);
    sh   = baselines_and_wired_v4('precompute_shared', scen, lut);
    cc   = containers.Map('KeyType', 'double', 'ValueType', 'any');
    rc   = struct('topo', topo, 'shared', sh, 'curve_cache', cc);
end

function [summaries, ts_core] = run_all_17_archs_for_scen(scen, arch_list, lut, store_ts)
    n_arch = numel(arch_list);
    rc     = build_ref_cache_base(scen, lut);
    summaries = zeros(n_arch, 32);
    if store_ts
        ts_core = zeros(scen.T_ep, 14, n_arch);
    else
        ts_core = [];
    end

    % Run bx_sdn_vnf and edge_only_sdn_drop first to populate shared reference caches
    order = 1:n_arch;
    idx_vnf  = find(strcmp({arch_list.id}, 'bx_sdn_vnf'), 1);
    idx_edge = find(strcmp({arch_list.id}, 'edge_only_sdn_drop'), 1);
    rest = setdiff(order, [idx_vnf, idx_edge], 'stable');
    exec_order = [idx_vnf, idx_edge, rest];

    for k = 1:numel(exec_order)
        ai = exec_order(k);
        aid = arch_list(ai).id;
        [ts, sm] = simulate_v4_900s_scenario(scen, aid, lut, rc);
        summaries(ai, :) = pack_summary_vec(sm);
        if store_ts
            ts_core(:, :, ai) = pack_ts_matrix(ts);
        end
        if ai == idx_vnf
            rc.bx_sdn_vnf_mean_mc_rho = sm.meanMcRho;
        elseif ai == idx_edge
            rc.edge_only_wired_core_mbps = ts.wiredCoreMbps;
        end
    end
end

function atomic_save_mat(final_path, payload)
    [parent_dir, fname, ext] = fileparts(final_path);
    [~, tmp_tok] = fileparts(tempname);
    tmp_path = fullfile(parent_dir, sprintf('.tmp_%s_%s%s', fname, tmp_tok, ext));
    save(tmp_path, '-struct', 'payload');
    movefile(tmp_path, final_path, 'f');
end

% =============================================================================
% 2. AGGREGATION & CSV EXPORTS
% =============================================================================
function run_aggregate_and_export(results_dir, cache_dir, already_checked)
    all_seeds = 101:130;
    if ~already_checked
        tags = {'exp_v4_1', 'exp_v4_2', 'exp_v4_3', 'exp_v4_4', 'exp_v4_5', ...
                'exp_v4_2_scaling', 'exp_v4_5_80ue'};
        for ti = 1:numel(tags)
            missing = [];
            for si = 1:numel(all_seeds)
                p = fullfile(cache_dir, sprintf('%s_seed_%d.mat', tags{ti}, all_seeds(si)));
                if exist(p, 'file') ~= 2
                    missing(end + 1) = all_seeds(si); %#ok<AGROW>
                end
            end
            if ~isempty(missing)
                fprintf('[aggregate] Computing %d missing seeds for %s...\n', numel(missing), tags{ti});
                run_worker_task(tags{ti}, missing, cache_dir);
            end
        end
    end

    arch_list = baselines_and_wired_v4('list');
    n_arch    = numel(arch_list);
    n_seeds   = numel(all_seeds);
    sum_names = get_summary_metric_names();
    ts_names  = get_ts_metric_names();

    waves = { ...
        'wave1_n5',  1:5;  ...
        'wave2_n10', 1:10; ...
        'wave3_n15', 1:15; ...
        'full_n30',  1:30};

    for exp_num = 1:5
        exp_str = sprintf('exp_v4_%d', exp_num);
        sum_cube = zeros(n_seeds, n_arch, numel(sum_names));
        ts_cube  = zeros(900, numel(ts_names), n_arch, n_seeds);
        for si = 1:n_seeds
            sd = all_seeds(si);
            d  = load(fullfile(cache_dir, sprintf('%s_seed_%d.mat', exp_str, sd)));
            sum_cube(si, :, :)  = d.summaries;
            ts_cube(:, :, :, si) = d.ts_core;
        end

        % 1. v4_exp{k}_summary_n30.csv
        p_n30 = fullfile(results_dir, sprintf('v4_exp%d_summary_n30.csv', exp_num));
        write_summary_csv(p_n30, exp_str, arch_list, sum_names, sum_cube, false, '');

        % 2. v4_exp{k}_summary_waves_n5_n10_n15.csv
        p_wav = fullfile(results_dir, sprintf('v4_exp%d_summary_waves_n5_n10_n15.csv', exp_num));
        write_waves_csv(p_wav, exp_str, arch_list, sum_names, sum_cube, waves, []);

        % 3. v4_exp{k}_timeseries_n30.csv
        p_ts = fullfile(results_dir, sprintf('v4_exp%d_timeseries_n30.csv', exp_num));
        write_timeseries_csv(p_ts, exp_str, arch_list, ts_names, ts_cube);
    end

    % 4. v4_exp2_campus_scaling_A4_to_64.csv
    d0 = load(fullfile(cache_dir, sprintf('exp_v4_2_scaling_seed_%d.mat', all_seeds(1))));
    A_vec       = d0.A_vec;
    scale_ids   = d0.arch_ids;
    nA          = numel(A_vec);
    nS          = numel(scale_ids);
    scale_cube  = zeros(n_seeds, nA, nS, numel(sum_names));
    for si = 1:n_seeds
        d = load(fullfile(cache_dir, sprintf('exp_v4_2_scaling_seed_%d.mat', all_seeds(si))));
        scale_cube(si, :, :, :) = d.summaries;
    end
    p_sc = fullfile(results_dir, 'v4_exp2_campus_scaling_A4_to_64.csv');
    write_scaling_csv(p_sc, arch_list, scale_ids, A_vec, sum_names, scale_cube);

    % 5. v4_exp5_ns3_matched_80ue_summary.csv
    sum80_cube = zeros(n_seeds, n_arch, numel(sum_names));
    for si = 1:n_seeds
        d = load(fullfile(cache_dir, sprintf('exp_v4_5_80ue_seed_%d.mat', all_seeds(si))));
        sum80_cube(si, :, :) = d.summaries;
    end
    p_80 = fullfile(results_dir, 'v4_exp5_ns3_matched_80ue_summary.csv');
    write_waves_csv(p_80, 'exp_v4_5', arch_list, sum_names, sum80_cube, waves, 80);

    % 6. v4_dominance_phase_map.csv
    p_pm = fullfile(results_dir, 'v4_dominance_phase_map.csv');
    export_dominance_phase_map(p_pm);
    fprintf('All CSV exports completed in %s\n', results_dir);
end

% =============================================================================
% 3. 2D REGIME-OF-DOMINANCE PHASE MAP (210 GRID POINTS x 12 FAMILIES)
% =============================================================================
function export_dominance_phase_map(csv_path)
    lut = raptorq_rref_partial_v4('init');

    % 12 canonical architecture families (slots 1..12)
    fam_defs = { ...
        'bx_sdn_vnf',                  'Bx-SDN (VNF)',                      1; ...
        'bx_sdn_cooperative',          'Bx-SDN (Cooperative)',              2; ...
        'edge_only_sdn_drop',          'Edge-Only SDN Drop',                3; ...
        'unprotected_multicast',       'Unprotected Multicast',             4; ...
        'oracle_static_fec',           'Oracle Static FEC',                 5; ...
        'airtime_matched_static_fec',  'Airtime-Matched Static FEC',        6; ...
        'sender_adaptive_fec',         'Sender-Adaptive FEC',               7; ...
        'safec_layered_igmp',          'Receiver-Driven Layered FEC (SAFEC)', 8; ...
        'in_ap_m2u',                   'In-AP M2U',                         9; ...
        'per_layer_vlan',              'Per-Layer 802.1Q VLANs',           10; ...
        'hybrid_unicast_nack',         'Hybrid Unicast NACK',              11; ...
        'ieee80211aa_gcr_ur',          '802.11aa GCR-UR',                  12};
    n_fam = size(fam_defs, 1);

    U_grid  = [1, 2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 25, 30, 40];
    dl_grid = 0.00:0.025:0.35;

    % Campus baseline (A = 8 APs, 1 impaired room + 7 clean rooms, K = 50, Tw = 0.20 s)
    A_tot     = 8;
    A_imp     = 1;
    A_cln     = A_tot - A_imp;
    K_pkt     = 50;
    g_sym     = 1;
    T_w       = 0.20;
    eps_blk   = 1e-3;
    R_max     = 60;
    l_cln     = 0.015;
    R_phy_mc  = 19.5e6;
    tau_pre   = 36e-6;
    tau_sym   = 4e-6;
    l_src_b   = (1200 + 4 + 66) * 8;
    l_rep_b   = (1200 + 8 + 66) * 8;
    tau_src   = 34e-6 + 67.5e-6 + tau_pre + tau_sym * ceil((22 + l_src_b) / (R_phy_mc * tau_sym));
    tau_rep   = 34e-6 + 67.5e-6 + tau_pre + tau_sym * ceil((22 + l_rep_b) / (R_phy_mc * tau_sym));
    tau_uc    = 140e-6;
    tau_nack  = 220e-6;
    R_eff_cln = 180.0;
    R_eff_imp = 95.0;
    rho_bg    = 0.04;
    rho_adm   = 0.002;
    rho_src   = K_pkt * tau_src / T_w;
    r_cln_req = raptorq_rref_partial_v4('min_repair', lut, K_pkt, g_sym, l_cln, eps_blk, R_max, 'rs256');
    l_vec_cap = [repmat(l_cln, 1, A_cln), l_cln];

    fid = fopen(csv_path, 'w');
    assert(fid > 0, 'run_v4_all_15min_experiments:FileOpenFail', 'Cannot open %s', csv_path);
    fprintf(fid, 'U_per_AP,delta_l_spatial');
    for f = 1:n_fam
        fprintf(fid, ',%s_uc_mbps,%s_blk_fail,%s_sla_ok', fam_defs{f, 1}, fam_defs{f, 1}, fam_defs{f, 1});
    end
    fprintf(fid, ',winnerArchId,winnerDisplayName,winnerSlot,winnerUnicastMbps,secondBestArchId,secondBestUnicastMbps,marginOverSecondBestMbps\n');

    for ui = 1:numel(U_grid)
        U_ap = U_grid(ui);
        fb_et  = raptorq_rref_partial_v4('feedback', U_ap, 0.05, 1, 'et_udp', 'htmcs6');
        fb_xr5 = raptorq_rref_partial_v4('feedback', U_ap, 0.05, 1, 'rtcp_xr_5s', 'htmcs6');
        rho_fb_et = fb_et.rho_fb;
        rho_fb_xr = fb_xr5.rho_fb;

        for di = 1:numel(dl_grid)
            dl    = dl_grid(di);
            l_imp = min(0.80, l_cln + dl);
            r_imp_req = raptorq_rref_partial_v4('min_repair', lut, K_pkt, g_sym, l_imp, eps_blk, R_max, 'rs256');
            l_ap      = l_vec_cap;
            l_ap(end) = l_imp;

            uc_vals  = zeros(n_fam, 1);
            bf_vals  = zeros(n_fam, 1);
            ok_vals  = false(n_fam, 1);

            % Reference Bx-SDN (VNF) airtime for airtime_matched_static_fec
            rho_bx_mean = (A_cln * (rho_src + r_cln_req * tau_rep / T_w) + ...
                           A_imp * (rho_src + r_imp_req * tau_rep / T_w)) / A_tot;
            r_eq = max(0, round((rho_bx_mean * T_w - K_pkt * tau_src) / tau_rep));

            for f = 1:n_fam
                aid = fam_defs{f, 1};
                r_ap = zeros(1, A_tot);
                rho_extra = zeros(1, A_tot);
                rho_fb_f  = zeros(1, A_tot);
                is_m2u = false;
                is_hnk = false;
                is_gur = false;

                switch aid
                    case {'bx_sdn_vnf', 'bx_sdn_cooperative'}
                        r_ap(1:A_cln) = r_cln_req;
                        r_ap(A_tot)   = r_imp_req;
                        rho_fb_f(:)   = rho_fb_et;
                    case 'edge_only_sdn_drop'
                        r_ap(1:A_cln) = r_cln_req;
                        r_ap(A_tot)   = r_imp_req;
                        rho_fb_f(:)   = rho_fb_et + 0.002;
                    case 'unprotected_multicast'
                        r_ap(:) = 0;
                    case 'oracle_static_fec'
                        r_ap(:) = r_imp_req;
                    case 'airtime_matched_static_fec'
                        r_ap(:) = r_eq;
                    case 'sender_adaptive_fec'
                        r_ap(:)     = r_imp_req;
                        rho_fb_f(:) = rho_fb_xr;
                    case 'safec_layered_igmp'
                        r_ap(1:A_cln) = r_cln_req + 1;
                        r_ap(A_tot)   = r_imp_req + 1;
                        rho_fb_f(:)   = 0.0002 * min(U_ap, 30);
                    case 'in_ap_m2u'
                        is_m2u = true;
                        rho_extra = U_ap .* ((K_pkt .* tau_uc ./ (1.0 - l_ap)) ./ T_w);
                    case 'per_layer_vlan'
                        r_ap(1:A_cln) = r_cln_req;
                        r_ap(A_tot)   = r_imp_req;
                        rho_fb_f(:)   = rho_fb_et + 0.004;
                    case 'hybrid_unicast_nack'
                        is_hnk = true;
                        p_any_ap = 1.0 - (1.0 - l_ap) .^ K_pkt;
                        rho_extra = U_ap .* ((p_any_ap .* tau_nack + (K_pkt .* l_ap) .* tau_uc) ./ T_w);
                    case 'ieee80211aa_gcr_ur'
                        is_gur = true;
                        rho_extra(:) = 2.0 * rho_src;
                end

                uc_tot = 0.0;
                bf_acc = 0.0;
                for j = 1:A_tot
                    rho_cap = max(0.01, 1.0 - rho_bg - rho_adm - rho_fb_f(j));
                    if is_m2u
                        rho_raw = rho_extra(j);
                    else
                        rho_raw = rho_src + (r_ap(j) * tau_rep) / T_w + rho_extra(j);
                    end
                    if rho_raw > rho_cap
                        lq = (rho_raw - rho_cap) / rho_raw;
                    else
                        lq = 0.0;
                    end
                    rho_uc = max(0.0, 1.0 - rho_bg - rho_adm - rho_fb_f(j) - rho_raw);
                    if j <= A_cln
                        uc_tot = uc_tot + rho_uc * R_eff_cln;
                    else
                        uc_tot = uc_tot + rho_uc * R_eff_imp;
                    end

                    l_eff = 1.0 - (1.0 - lq) * (1.0 - l_ap(j));
                    if is_m2u || is_hnk
                        bf_j = 1.0 - (1.0 - lq) ^ K_pkt;
                    elseif is_gur
                        kap = 0.25 / 0.75;
                        p_p = l_eff * ((l_eff + kap) / (1.0 + kap)) * ((l_eff + 2.0 * kap) / (1.0 + 2.0 * kap));
                        bf_j = 1.0 - (1.0 - p_p) ^ K_pkt;
                    else
                        m_j = raptorq_rref_partial_v4('eval', lut, K_pkt, g_sym, r_ap(j), l_eff, 'rs256', true);
                        bf_j = m_j.p_blk_fail;
                    end
                    bf_acc = bf_acc + bf_j;
                end
                uc_vals(f) = uc_tot;
                bf_vals(f) = bf_acc / A_tot;
                ok_vals(f) = (bf_vals(f) <= eps_blk + 1e-9);
            end

            feas = find(ok_vals);
            if isempty(feas)
                feas = (1:n_fam)';
            end
            [~, ord] = sort(uc_vals(feas), 'descend');
            w_idx = feas(ord(1));
            if numel(ord) >= 2
                s_idx = feas(ord(2));
            else
                s_idx = w_idx;
            end
            margin = uc_vals(w_idx) - uc_vals(s_idx);

            assert(all(isfinite(uc_vals)) && all(isfinite(bf_vals)) && isfinite(margin), ...
                'run_v4_all_15min_experiments:NaNPhaseMap', 'Non-finite phase map value.');

            fprintf(fid, '%d,%.3f', U_ap, dl);
            for f = 1:n_fam
                fprintf(fid, ',%.6f,%.8f,%d', uc_vals(f), bf_vals(f), double(ok_vals(f)));
            end
            fprintf(fid, ',%s,%s,%d,%.6f,%s,%.6f,%.6f\n', ...
                fam_defs{w_idx, 1}, fam_defs{w_idx, 2}, fam_defs{w_idx, 3}, uc_vals(w_idx), ...
                fam_defs{s_idx, 1}, uc_vals(s_idx), margin);
        end
    end
    fclose(fid);
end

% =============================================================================
% 4. CSV WRITERS & ZERO NaN/Inf ASSERTIONS
% =============================================================================
function write_summary_csv(csv_path, exp_str, arch_list, sum_names, sum_cube, has_wave, wave_name)
    n_seeds = size(sum_cube, 1);
    n_met   = numel(sum_names);
    t_crit  = student_t_crit_975(n_seeds - 1);

    fid = fopen(csv_path, 'w');
    assert(fid > 0, 'run_v4_all_15min_experiments:FileOpenFail', 'Cannot open %s', csv_path);
    if has_wave
        fprintf(fid, 'exp_id,wave_name,n_seeds,arch_id,display_name,canonical_slot,is_ablation');
    else
        fprintf(fid, 'exp_id,arch_id,display_name,canonical_slot,is_ablation,n_seeds');
    end
    for m = 1:n_met
        fprintf(fid, ',%s_mean,%s_std,%s_ci95', sum_names{m}, sum_names{m}, sum_names{m});
    end
    fprintf(fid, '\n');

    write_summary_rows(fid, exp_str, arch_list, sum_cube, t_crit, has_wave, wave_name, []);
    fclose(fid);
end

function write_waves_csv(csv_path, exp_str, arch_list, sum_names, sum_cube, waves, fixed_ues)
    n_met = numel(sum_names);
    fid = fopen(csv_path, 'w');
    assert(fid > 0, 'run_v4_all_15min_experiments:FileOpenFail', 'Cannot open %s', csv_path);
    if isempty(fixed_ues)
        fprintf(fid, 'exp_id,wave_name,n_seeds,arch_id,display_name,canonical_slot,is_ablation');
    else
        fprintf(fid, 'exp_id,wave_name,n_seeds,n_ues,arch_id,display_name,canonical_slot,is_ablation');
    end
    for m = 1:n_met
        fprintf(fid, ',%s_mean,%s_std,%s_ci95', sum_names{m}, sum_names{m}, sum_names{m});
    end
    fprintf(fid, '\n');

    for wi = 1:size(waves, 1)
        w_name = waves{wi, 1};
        w_idx  = waves{wi, 2};
        sub    = sum_cube(w_idx, :, :);
        t_crit = student_t_crit_975(numel(w_idx) - 1);
        write_summary_rows(fid, exp_str, arch_list, sub, t_crit, true, w_name, fixed_ues);
    end
    fclose(fid);
end

function write_summary_rows(fid, exp_str, arch_list, sub_cube, t_crit, has_wave, wave_name, fixed_ues)
    n_seeds = size(sub_cube, 1);
    n_arch  = numel(arch_list);
    n_met   = size(sub_cube, 3);
    mu_mat  = reshape(mean(sub_cube, 1), n_arch, n_met);
    sd_mat  = reshape(std(sub_cube, 0, 1), n_arch, n_met);
    ci_mat  = t_crit .* sd_mat ./ sqrt(n_seeds);

    assert(all(isfinite(mu_mat(:))) && all(isfinite(sd_mat(:))) && all(isfinite(ci_mat(:))), ...
        'run_v4_all_15min_experiments:NonFiniteSummary', 'Detected NaN/Inf in %s summary.', exp_str);

    for ai = 1:n_arch
        if has_wave && isempty(fixed_ues)
            fprintf(fid, '%s,%s,%d,%s,%s,%d,%d', exp_str, wave_name, n_seeds, ...
                arch_list(ai).id, arch_list(ai).display_name, ...
                arch_list(ai).canonical_slot, double(arch_list(ai).is_ablation));
        elseif has_wave
            fprintf(fid, '%s,%s,%d,%d,%s,%s,%d,%d', exp_str, wave_name, n_seeds, fixed_ues, ...
                arch_list(ai).id, arch_list(ai).display_name, ...
                arch_list(ai).canonical_slot, double(arch_list(ai).is_ablation));
        else
            fprintf(fid, '%s,%s,%s,%d,%d,%d', exp_str, arch_list(ai).id, ...
                arch_list(ai).display_name, arch_list(ai).canonical_slot, ...
                double(arch_list(ai).is_ablation), n_seeds);
        end
        for m = 1:n_met
            fprintf(fid, ',%.8g,%.8g,%.8g', mu_mat(ai, m), sd_mat(ai, m), ci_mat(ai, m));
        end
        fprintf(fid, '\n');
    end
end

function write_timeseries_csv(csv_path, exp_str, arch_list, ts_names, ts_cube)
    [T_ep, n_met, n_arch, n_seeds] = size(ts_cube);
    t_crit = student_t_crit_975(n_seeds - 1);
    mu_arr = mean(ts_cube, 4);
    ci_arr = t_crit .* std(ts_cube, 0, 4) ./ sqrt(n_seeds);

    assert(all(isfinite(mu_arr(:))) && all(isfinite(ci_arr(:))), ...
        'run_v4_all_15min_experiments:NonFiniteTS', 'Detected NaN/Inf in %s timeseries.', exp_str);

    fid = fopen(csv_path, 'w');
    assert(fid > 0, 'run_v4_all_15min_experiments:FileOpenFail', 'Cannot open %s', csv_path);
    fprintf(fid, 'exp_id,t_sec,arch_id,display_name,canonical_slot,is_ablation');
    for m = 1:n_met
        fprintf(fid, ',%s_mean,%s_ci95', ts_names{m}, ts_names{m});
    end
    fprintf(fid, '\n');

    for ai = 1:n_arch
        aid  = arch_list(ai).id;
        dnm  = arch_list(ai).display_name;
        slot = arch_list(ai).canonical_slot;
        is_a = double(arch_list(ai).is_ablation);
        for t = 1:T_ep
            fprintf(fid, '%s,%d,%s,%s,%d,%d', exp_str, t - 1, aid, dnm, slot, is_a);
            for m = 1:n_met
                fprintf(fid, ',%.6g,%.6g', mu_arr(t, m, ai), ci_arr(t, m, ai));
            end
            fprintf(fid, '\n');
        end
    end
    fclose(fid);
end

function write_scaling_csv(csv_path, arch_list, scale_ids, A_vec, sum_names, scale_cube)
    [n_seeds, nA, nS, n_met] = size(scale_cube);
    t_crit = student_t_crit_975(n_seeds - 1);

    fid = fopen(csv_path, 'w');
    assert(fid > 0, 'run_v4_all_15min_experiments:FileOpenFail', 'Cannot open %s', csv_path);
    fprintf(fid, 'exp_id,A,n_seeds,arch_id,display_name,canonical_slot,is_ablation');
    for m = 1:n_met
        fprintf(fid, ',%s_mean,%s_std,%s_ci95', sum_names{m}, sum_names{m}, sum_names{m});
    end
    fprintf(fid, '\n');

    all_ids = {arch_list.id};
    for ai = 1:nA
        for si = 1:nS
            aid  = scale_ids{si};
            hit  = find(strcmp(all_ids, aid), 1);
            meta = arch_list(hit);
            sub  = reshape(scale_cube(:, ai, si, :), n_seeds, n_met);
            mu   = mean(sub, 1);
            sd   = std(sub, 0, 1);
            ci   = t_crit .* sd ./ sqrt(n_seeds);
            assert(all(isfinite(mu)) && all(isfinite(sd)) && all(isfinite(ci)), ...
                'run_v4_all_15min_experiments:NonFiniteScale', 'Detected NaN/Inf in scaling.');
            fprintf(fid, 'exp_v4_2,%d,%d,%s,%s,%d,%d', A_vec(ai), n_seeds, ...
                meta.id, meta.display_name, meta.canonical_slot, double(meta.is_ablation));
            for m = 1:n_met
                fprintf(fid, ',%.8g,%.8g,%.8g', mu(m), sd(m), ci(m));
            end
            fprintf(fid, '\n');
        end
    end
    fclose(fid);
end

% =============================================================================
% 5. METRIC PACKING & BASE-MATLAB STUDENT-t CRITICAL VALUES
% =============================================================================
function names = get_summary_metric_names()
    names = { ...
        'protectedPreFecLoss', 'protectedPostFecBlkFail', 'allCohortPostFecBlkFail', ...
        'postFecPktPdr', 'framePdr', 'keyframePdr', 'partialSalvagedPktsPerSec', ...
        'totalUnicastMbps', 'cleanZoneUnicastMbps', 'impairedZoneUnicastMbps', ...
        'wiredIngressMbps', 'wiredCoreMbps', 'prunedWiredSavingsMbps', ...
        'meanCoreTcamRules', 'openFlowModsPerSec', 'feedbackKbps', 'feedbackAirtimePct', ...
        'multicastP50DelayMs', 'multicastP99DelayMs', 'rs256BlockFrac', 'codecSwitches', ...
        'cumUnicastGb', 'cumWiredCoreGb', 'cumPrunedWiredSavedGb', ...
        'cumSlaOutageSec', 'minApRhoUcPct', ...
        'p1_uc_gb', 'p2_uc_gb', 'p3_uc_gb', 'p4_uc_gb', 'p5_uc_gb', 'p6_uc_gb'};
end

function names = get_ts_metric_names()
    names = { ...
        'protectedPreFecLoss', 'protectedPostFecBlkFail', 'postFecPktPdr', 'framePdr', ...
        'totalUnicastMbps', 'cleanZoneUnicastMbps', 'impairedZoneUnicastMbps', ...
        'wiredIngressMbps', 'wiredCoreMbps', 'prunedWiredSavingsMbps', ...
        'meanCoreTcamRules', 'feedbackKbps', 'multicastP99DelayMs', 'slaOutageFrac'};
end

function vec = pack_summary_vec(sm)
    vec = [ ...
        sm.protectedPreFecLoss, sm.protectedPostFecBlkFail, sm.allCohortPostFecBlkFail, ...
        sm.postFecPktPdr, sm.framePdr, sm.keyframePdr, sm.partialSalvagedPktsPerSec, ...
        sm.totalUnicastMbps, sm.cleanZoneUnicastMbps, sm.impairedZoneUnicastMbps, ...
        sm.wiredIngressMbps, sm.wiredCoreMbps, sm.prunedWiredSavingsMbps, ...
        sm.meanCoreTcamRules, sm.openFlowModsPerSec, sm.feedbackKbps, sm.feedbackAirtimePct, ...
        sm.multicastP50DelayMs, sm.multicastP99DelayMs, sm.rs256BlockFrac, sm.codecSwitches, ...
        sm.cumUnicastGb, sm.cumWiredCoreGb, sm.cumPrunedWiredSavedGb, ...
        sm.cumSlaOutageSec, sm.minApRhoUcPct, sm.sixChapterUnicastGb];
end

function mat = pack_ts_matrix(ts)
    mat = [ ...
        ts.protectedPreFecLoss, ts.protectedPostFecBlkFail, ts.postFecPktPdr, ts.framePdr, ...
        ts.totalUnicastMbps, ts.cleanZoneUnicastMbps, ts.impairedZoneUnicastMbps, ...
        ts.wiredIngressMbps, ts.wiredCoreMbps, ts.prunedWiredSavingsMbps, ...
        ts.meanCoreTcamRules, ts.feedbackKbps, ts.multicastP99DelayMs, ts.slaOutageSec];
end

function t_crit = student_t_crit_975(df)
    if df == 4
        t_crit = 2.7764451052;
    elseif df == 9
        t_crit = 2.2621571628;
    elseif df == 14
        t_crit = 2.1447866879;
    elseif df == 29
        t_crit = 2.0452296421;
    elseif df <= 0
        t_crit = 0.0;
    else
        lo = 0.0;
        hi = 20.0;
        while betainc(df / (df + hi * hi), 0.5 * df, 0.5) > 0.05
            hi = hi * 2.0;
        end
        for it = 1:60
            mid = 0.5 * (lo + hi);
            if betainc(df / (df + mid * mid), 0.5 * df, 0.5) > 0.05
                lo = mid;
            else
                hi = mid;
            end
        end
        t_crit = 0.5 * (lo + hi);
    end
end

function ensure_dir(dpath)
    if exist(dpath, 'dir') ~= 7
        mkdir(dpath);
    end
end
