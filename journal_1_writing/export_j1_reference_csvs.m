function out = export_j1_reference_csvs()
%EXPORT_J1_REFERENCE_CSVS Export locked MATLAB C_cal=0 reference CSVs for Python plotting.
%
%   Generates:
%     journal_1_writing/figures/ref_fig7a_analytic_ctmc.csv
%     journal_1_writing/figures/ref_fig6_3d_ues.csv
%     journal_1_writing/figures/ref_fig6_gm_traj.csv
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    this_dir = fileparts(mfilename('fullpath'));
    repo_dir = fileparts(this_dir);
    v2_dir   = fullfile(repo_dir, 'matlab_v2');
    v3_dir   = fullfile(repo_dir, 'matlab_v3');
    fig_dir  = fullfile(this_dir, 'figures');
    if ~exist(fig_dir, 'dir'), mkdir(fig_dir); end

    % =========================================================================
    % 1. Fig. 7(a) Analytical C_cal = 0 CTMC Baselines (from matlab_v2)
    % =========================================================================
    addpath(v2_dir);
    ch_v2  = interference_erasure_model();
    fec_v2 = raptorq_block_sizing();
    uc_v2  = unicast_renewal_goodput_v2();
    cfg_an = default_system_config_v2('ArchetypeIndex', 4, 'NumFlows', 1, 'CCAMode', 1);
    cfg_an.flow.r_static   = 14;
    cfg_an.sim.N_cs_aps    = 1;
    cfg_an.sim.N_mc_aps_cs = 1;
    tm_an = wifi_ppdu_timings(cfg_an, 1);

    d_an = linspace(0.0, 0.60, 25)';
    bw_an_cca1 = zeros(size(d_an));
    bw_an_cca0 = zeros(size(d_an));
    for ii = 1:numel(d_an)
        di = d_an(ii);
        cfg_1 = cfg_an; cfg_1.int.d_int = di; cfg_1.int.chi_CCA = 1;
        l1 = ch_v2.marginal_erasure(tm_an.tau_src, cfg_1.int.p_mc_clean, cfg_1.int.p_mc_int, 1, di, cfg_1.int.T_cyc);
        k1 = min(cfg_1.flow.R_max, fec_v2.min_repair_exact(max(0.03, l1), max(0.03, l1), cfg_1.flow));
        r1 = uc_v2.evaluate_reclamation(cfg_1, k1, cfg_1.flow, 10, 1);
        bw_an_cca1(ii) = r1.BW_uc_sdn_bps / 1e6;

        cfg_0 = cfg_an; cfg_0.int.d_int = di; cfg_0.int.chi_CCA = 0;
        l0 = ch_v2.marginal_erasure(tm_an.tau_src, cfg_0.int.p_mc_clean, cfg_0.int.p_mc_int, 0, di, cfg_0.int.T_cyc);
        k0 = min(cfg_0.flow.R_max, fec_v2.min_repair_exact(max(0.03, l0), max(0.03, l0), cfg_0.flow));
        r0 = uc_v2.evaluate_reclamation(cfg_0, k0, cfg_0.flow, 10, 1);
        bw_an_cca0(ii) = r0.BW_uc_sdn_bps / 1e6;
    end
    rmpath(v2_dir);

    p_ctmc = fullfile(fig_dir, 'ref_fig7a_analytic_ctmc.csv');
    T_ctmc = table(d_an, bw_an_cca1, bw_an_cca0, ...
        'VariableNames', {'d_int', 'bw_an_cca1_mbps', 'bw_an_cca0_mbps'});
    writetable(T_ctmc, p_ctmc);

    % =========================================================================
    % 2. Fig. 6 (2b) 3D Enterprise UEs & 3D Gauss-Markov Trajectories (matlab_v3)
    % =========================================================================
    addpath(v3_dir);
    cleanup_v3 = onCleanup(@() rmpath(v3_dir));
    rng(42, 'twister');

    cfg_ent = default_system_config_v2( ...
        'ArchetypeIndex', 4, ...
        'ChannelProfile', 'enterprise_3d', ...
        'InterferenceDutyCycle', 0.25, ...
        'CCAMode', 1, ...
        'Delta_t', 2.0, ...
        'T_hold_s', 4.0, ...
        'T_90_s', 8.0, ...
        'UseSelfScaling', true);
    ch_v3 = interference_erasure_model();
    tm_v3 = wifi_ppdu_timings(cfg_ent, 1);

    % Verify reference topology vertex range for Fig. 6(a)
    topo_mod  = ieee_topologies_and_mc_v3();
    ref_names = topo_mod.list_reference_topologies();
    v_counts  = zeros(1, numel(ref_names));
    for ir = 1:numel(ref_names)
        t_ref = topo_mod.get_reference_topology(ref_names{ir});
        v_counts(ir) = t_ref.num_switches;
    end

    ap_pos = cfg_ent.spatial.ap_positions_3d;
    U_ap   = 15;
    N_tot  = 4 * U_ap;
    xyz_all   = zeros(N_tot, 3);
    los_all   = zeros(N_tot, 1);
    loss_all  = zeros(N_tot, 1);
    floor_all = zeros(N_tot, 1);
    ap_id_all = zeros(N_tot, 1);

    for a = 1:4
        sp_a = cfg_ent.spatial;
        sp_a.ap_index     = a;
        sp_a.ue_floor_idx = ap_pos(a, 4);
        coh_a = ch_v3.generate_3gpp_3d_enterprise_cohort(U_ap, sp_a, ...
            cfg_ent.int.d_int, cfg_ent.int.T_cyc, tm_v3.tau_src, cfg_ent.int.chi_CCA);
        idx_rng = ((a - 1) * U_ap + 1):(a * U_ap);
        xyz_all(idx_rng, :) = coh_a.xyz;
        los_all(idx_rng)    = double(coh_a.is_los);
        loss_all(idx_rng)   = coh_a.l_ues;
        floor_all(idx_rng)  = ap_pos(a, 4);
        ap_id_all(idx_rng)  = a;
    end

    p_ues = fullfile(fig_dir, 'ref_fig6_3d_ues.csv');
    T_ues = table(ap_id_all, floor_all, xyz_all(:, 1), xyz_all(:, 2), xyz_all(:, 3), ...
        los_all, loss_all, ...
        'VariableNames', {'ap_id', 'floor_idx', 'x_m', 'y_m', 'z_m', 'is_los', 'l_ue'});
    writetable(T_ues, p_ues);

    N_gm_steps = 160;
    bbox_f1 = [2.5, 32.5; 2.5, 27.5; cfg_ent.spatial.z_ue_min_m, cfg_ent.spatial.z_ue_max_m];
    sp_gm1 = cfg_ent.spatial;
    sp_gm1.ap_index = 1;
    [xyz_gm1, ~, ~] = ch_v3.simulate_3d_gauss_markov_trajectory( ...
        N_gm_steps, [11.0, 8.5, 1.3], bbox_f1, sp_gm1);

    bbox_f2 = [37.5, 67.5; 2.5, 27.5; ...
        cfg_ent.spatial.floor_height_m + cfg_ent.spatial.z_ue_min_m, ...
        cfg_ent.spatial.floor_height_m + cfg_ent.spatial.z_ue_max_m];
    sp_gm2 = cfg_ent.spatial;
    sp_gm2.ap_index = 4;
    [xyz_gm2, ~, ~] = ch_v3.simulate_3d_gauss_markov_trajectory( ...
        N_gm_steps, [46.0, 20.5, 4.8], bbox_f2, sp_gm2);

    traj_id = [ones(N_gm_steps, 1); 2 * ones(N_gm_steps, 1)];
    step_id = [(1:N_gm_steps)'; (1:N_gm_steps)'];
    xyz_gm  = [xyz_gm1; xyz_gm2];

    p_traj = fullfile(fig_dir, 'ref_fig6_gm_traj.csv');
    T_traj = table(traj_id, step_id, xyz_gm(:, 1), xyz_gm(:, 2), xyz_gm(:, 3), ...
        'VariableNames', {'traj_id', 'step', 'x_m', 'y_m', 'z_m'});
    writetable(T_traj, p_traj);

    clear cleanup_v3;

    out = struct( ...
        'ctmc_csv', p_ctmc, ...
        'ues_csv',  p_ues, ...
        'traj_csv', p_traj, ...
        'v_min',    min(v_counts), ...
        'v_max',    max(v_counts));
    fprintf('Exported reference CSVs:\n  %s\n  %s\n  %s\n', p_ctmc, p_ues, p_traj);
end
