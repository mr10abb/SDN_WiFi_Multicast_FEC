function report = validate_matlab_v3(verbose)
%VALIDATE_MATLAB_V3 Automated CI verification suite for Journal 1 MATLAB Version 3.
%
%   report = VALIDATE_MATLAB_V3(verbose) runs all 8 Version 2 validation suites
%   followed by Suites 9-14 (Propositions 7-11 & Corollary 4) (14/14 PASS):
%     - Suite 9:  4-codec failure/splitting, crossovers, 4-service coalescing, EWMA switching
%     - Suite 10: VBR blocking, 802.11a/n/ac/ax adaptive MIMO, & systematic latency
%     - Suite 11: Oracle SLA-tuned static (x*%), airtime-matched (x_eq%) & Pareto frontier
%     - Suite 12: Corollary 4 N2+ Smart-Tx Non-SDN & N5a/N5b 802.1Q VLAN benchmarks
%     - Suite 13: Prop. 10 6 IEEE topologies + 1,000 MC graphs, G.652.D latency & CIDR bounds
%     - Suite 14: Prop. 11 N6 (NORM/Hybrid NACK), N7 (802.11aa GCR) & O(1)-UE controller
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    if nargin < 1 || isempty(verbose)
        verbose = true;
    end

    this_dir = fileparts(mfilename('fullpath'));
    addpath(this_dir);

    if verbose
        fprintf('=====================================================================\n');
        fprintf('  JOURNAL 1 MATLAB VERSION 3 AUTOMATED VALIDATION SUITE (C_cal = 0)\n');
        fprintf('=====================================================================\n');
    end

    rep_v2 = validate_matlab_v2(verbose);
    assert(rep_v2.all_passed, 'Version 2 base suites failed!');

    report = rep_v2;
    report.all_passed = false;

    cfg3 = default_system_config_v3();
    cfg2 = default_system_config_v2();
    assert(strcmp(cfg3.codec.active_codec, 'RQ') && cfg3.coal.eta_coal == 1, ...
        'v3 default backward compatibility flags mismatch!');
    assert(abs(cfg3.ctrl.beta_dec - cfg2.ctrl.beta_dec) < 1e-12 && ...
        abs(cfg3.flow.R_src_bps - cfg2.flow.R_src_bps) < 1e-9, ...
        'v3 default flow/ctrl backward compatibility mismatch!');

    mc = multicodec_service_selector_v3();
    rng(cfg3.sim.rng_seed + 900, 'twister');

    % 9.1 RS_256 single-block exactness (<=255) vs sub-block splitting (>255) & RQ
    k_sm = 100; r_sm = 18;
    assert(k_sm + r_sm <= cfg3.codec.N_max_rs);
    p_rs_sm = mc.codec_block_fail('RS_256', k_sm, r_sm, 0.0, cfg3, 0.0);
    p_rq_sm = cfg3.codec.rq_p0_floor * (cfg3.codec.rq_decay_base ^ 0);
    assert(p_rs_sm == 0.0 && abs(p_rq_sm - 0.85) < 1e-12);

    k_lg = 420; r_lg = 80; l_sp = 0.145;
    p_rs_split = mc.codec_block_fail('RS_256', k_lg, r_lg, l_sp, cfg3, 0.0);
    p_rq_uni   = mc.codec_block_fail('RQ',     k_lg, r_lg, l_sp, cfg3, 0.0);
    assert(p_rq_uni < p_rs_split, ...
        sprintf('Expected RQ (%.4f) < RS sub-block split (%.4f) above 255!', p_rq_uni, p_rs_split));

    % Verify Beta-Binomial burst penalty amplifies sub-block splitting failure
    p_rs_bb = mc.codec_block_fail('RS_256', k_lg, r_lg, l_sp, cfg3, 0.10);
    assert(p_rs_bb > p_rs_split, 'Beta-Binomial correlation must amplify RS sub-block fail!');

    % Monte Carlo cross-check of sub-block splitting (5000 trials)
    N_mc = 5000;
    mc_rs = 0;
    km = 210; rm = 40;
    for it = 1:N_mc
        lost = rand(1, k_lg + r_lg) < l_sp;
        e1 = sum(lost(1:2:end));
        e2 = sum(lost(2:2:end));
        if e1 > rm || e2 > rm
            mc_rs = mc_rs + 1;
        end
    end
    assert(km == 210 && abs((mc_rs / N_mc) - p_rs_split) < 0.02, ...
        sprintf('RS sub-block MC (%.4f) vs analytic (%.4f) mismatch!', mc_rs / N_mc, p_rs_split));

    % 9.2 LDPC peeling overhead & XOR_2D 2x2 trapping-set floor
    ovh_16  = mc.ldpc_overhead_ratio(16,  cfg3);
    ovh_100 = mc.ldpc_overhead_ratio(100, cfg3);
    ovh_400 = mc.ldpc_overhead_ratio(400, cfg3);
    assert(ovh_16 > ovh_100 && ovh_100 > ovh_400, 'LDPC peeling overhead must decrease with K!');
    assert(ovh_100 >= 0.07 && ovh_100 <= 0.18, 'LDPC(K=100) overhead outside [7%, 18%]!');

    f_xor_iid   = mc.xor2d_peel_sim(10, 10, 0.06, 0.0,  2500, 303);
    f_xor_burst = mc.xor2d_peel_sim(10, 10, 0.06, 0.65, 2500, 304);
    assert(f_xor_iid > 0.01 && f_xor_burst > f_xor_iid, ...
        sprintf('XOR_2D stopping-set floor failed: iid=%.4f, burst=%.4f', f_xor_iid, f_xor_burst));

    % 9.3 Unique CPU Crossover K_cross^CPU & Field Crossover K_cross^field
    cross = mc.compute_crossovers(0.08, 1024.0, 25, cfg3);
    assert(cross.K_cross_CPU > 60.0 && cross.K_cross_CPU < 230.0, ...
        sprintf('K_cross_CPU=%.2f out of expected (60,230) range!', cross.K_cross_CPU));
    assert(abs(cross.K_cross_field - 230.0) < 1e-9, 'K_cross_field != 255 - 25!');
    k_lo = max(10, floor(cross.K_cross_CPU - 15));
    k_hi = min(230, ceil(cross.K_cross_CPU + 15));
    t_rs_lo = mc.decode_cpu_complexity('RS_256', k_lo, 20, 1024, 0.08 * k_lo, cfg3);
    t_rq_lo = mc.decode_cpu_complexity('RQ',     k_lo, 20, 1024, 0.08 * k_lo, cfg3);
    t_rs_hi = mc.decode_cpu_complexity('RS_256', k_hi, 20, 1024, 0.08 * k_hi, cfg3);
    t_rq_hi = mc.decode_cpu_complexity('RQ',     k_hi, 20, 1024, 0.08 * k_hi, cfg3);
    assert(t_rs_lo < t_rq_lo && t_rs_hi > t_rq_hi, 'CPU complexity crossover monotonicity violated!');

    % 9.4 4-Service Taxonomy & Dual-Dimension Small-Packet Coalescing
    svcs = cfg3.services;
    res_dt  = mc.evaluate_service_coalescing(svcs(1), 0.08, 1e-3, cfg3);
    res_v2x = mc.evaluate_service_coalescing(svcs(2), 0.08, 1e-3, cfg3);
    res_vid = mc.evaluate_service_coalescing(svcs(3), 0.08, 1e-3, cfg3);
    res_ai  = mc.evaluate_service_coalescing(svcs(4), 0.08, 1e-4, cfg3);

    fec_saved_dt     = 100.0 * (1.0 - res_dt.fec_airtime_ratio);
    fec_saved_dt_div = 100.0 * (1.0 - res_dt.fec_airtime_ratio_div);
    fec_saved_v2x    = 100.0 * (1.0 - res_v2x.fec_airtime_ratio);
    cfg_be_coal = default_system_config_v3('wmm_mode', 'AC_BE');
    res_v2x_be  = mc.evaluate_service_coalescing(svcs(2), 0.08, 1e-3, cfg_be_coal);
    fec_saved_v2x_div_be = 100.0 * (1.0 - res_v2x_be.fec_airtime_ratio_div);

    assert(res_dt.m_pack == 10 && fec_saved_dt > 25.0 && fec_saved_dt_div > 55.0, ...
        sprintf('Digital Twin m_pack=%d or fec_saved=%.1f%% (div=%.1f%%) invalid!', ...
        res_dt.m_pack, fec_saved_dt, fec_saved_dt_div));
    assert(res_v2x.m_pack == 5 && fec_saved_v2x > 15.0 && fec_saved_v2x_div_be > 40.0, ...
        sprintf('V2X LiDAR m_pack=%d or fec_saved=%.1f%% (BE div=%.1f%%) invalid!', ...
        res_v2x.m_pack, fec_saved_v2x, fec_saved_v2x_div_be));
    assert(res_vid.m_pack == 1 && res_ai.m_pack == 1, 'Full-MTU services must use m_pack=1!');
    assert(res_dt.margin_coal < res_dt.margin_0, ...
        'Coding-window coalescing must shrink O(K^-1/2) relative safety margin!');

    % 9.5 Live EWMA Traffic-Monitored Codec Switching, Hard-Select Overrides & Zero-TCAM Invariance
    cfg_live = default_system_config_v3('AdminCodecPolicy', 'AUTO', ...
        'alpha_ewma_traffic', 0.35, 'Delta_K_hyst_codec', 20.0, 'R_ref_field', 25);
    cfg_hrs  = default_system_config_v3('AdminCodecPolicy', 'HARD_RS_256', ...
        'alpha_ewma_traffic', 0.35, 'Delta_K_hyst_codec', 20.0, 'R_ref_field', 25);
    cfg_hrq  = default_system_config_v3('AdminCodecPolicy', 'HARD_RQ', ...
        'alpha_ewma_traffic', 0.35, 'Delta_K_hyst_codec', 20.0, 'R_ref_field', 25);
    cfg_imp  = default_system_config_v3('CodecMode', 'RS_256', 'EnableLiveSwitching', false);
    assert(strcmp(cfg_live.live.admin_codec_policy, 'AUTO') && cfg_live.live.enable_live_switching, ...
        'AUTO AdminCodecPolicy must enable live switching.');
    assert(strcmp(cfg_hrs.live.admin_codec_policy, 'HARD_RS_256') && ~cfg_hrs.live.enable_live_switching && cfg_hrs.codec.codec_id == 0, ...
        'HARD_RS_256 AdminCodecPolicy sync failed.');
    assert(strcmp(cfg_hrq.live.admin_codec_policy, 'HARD_RQ') && ~cfg_hrq.live.enable_live_switching && cfg_hrq.codec.codec_id == 1, ...
        'HARD_RQ AdminCodecPolicy sync failed.');
    assert(strcmp(cfg_imp.live.admin_codec_policy, 'HARD_RS_256'), ...
        'Implicit EnableLiveSwitching=false mapping to HARD_RS_256 failed.');

    st_live = mc.init_live_state(0, 50.0, 128.0);
    st_hrs  = mc.init_live_state(0, 50.0, 128.0);
    st_hrq  = mc.init_live_state(1, 50.0, 128.0);
    cross_ref = mc.compute_crossovers(0.08, 600.0 * 8.0, 25, cfg_live);
    k_sw_ref = cross_ref.K_sw;

    cid_hist = zeros(1, 120);
    cid_hrs  = zeros(1, 120);
    cid_hrq  = zeros(1, 120);
    mpk_hist = zeros(1, 120);
    tcam_sum = 0; fmod_sum = 0;
    tcam_hrs = 0; fmod_hrs = 0;
    tcam_hrq = 0; fmod_hrq = 0;
    for ep = 1:120
        if ep <= 40
            obs_K = 50.0 + 2.0 * randn();
            obs_L = 128.0;
        elseif ep <= 80
            % Oscillates strictly inside +/- Delta_K_hyst_codec around K_sw_ref
            obs_K = k_sw_ref + 10.0 * sin(0.8 * ep);
            obs_L = 600.0;
        else
            obs_K = 270.0 + 3.0 * randn();
            obs_L = 1400.0;
        end
        T_ep = 0.25;
        step_r   = mc.live_ewma_codec_step(st_live, obs_K / T_ep, obs_L, 0.08, T_ep, cfg_live);
        step_hrs = mc.live_ewma_codec_step(st_hrs,  obs_K / T_ep, obs_L, 0.08, T_ep, cfg_hrs);
        step_hrq = mc.live_ewma_codec_step(st_hrq,  obs_K / T_ep, obs_L, 0.08, T_ep, cfg_hrq);
        st_live = step_r.state_next;
        st_hrs  = step_hrs.state_next;
        st_hrq  = step_hrq.state_next;
        cid_hist(ep) = step_r.codec_id;
        cid_hrs(ep)  = step_hrs.codec_id;
        cid_hrq(ep)  = step_hrq.codec_id;
        mpk_hist(ep) = step_r.m_pack;
        tcam_sum = tcam_sum + step_r.delta_tcam;
        fmod_sum = fmod_sum + step_r.delta_flowmod;
        tcam_hrs = tcam_hrs + step_hrs.delta_tcam;
        fmod_hrs = fmod_hrs + step_hrs.delta_flowmod;
        tcam_hrq = tcam_hrq + step_hrq.delta_tcam;
        fmod_hrq = fmod_hrq + step_hrq.delta_flowmod;
    end
    assert(all(cid_hist(1:80) == 0), 'Live switcher ping-ponged inside DT/hysteresis zone!');
    assert(all(mpk_hist(10:40) == 10), 'DT phase failed to hold m_pack=10!');
    assert(cid_hist(end) == 1 && mpk_hist(end) == 1, 'Edge AI phase failed to switch to RQ & m_pack=1!');
    assert(st_live.switch_count == 1 && tcam_sum == 0 && fmod_sum == 0, ...
        sprintf('Expected 1 switch & 0 TCAM/FlowMod delta, got sw=%d', st_live.switch_count));
    assert(all(cid_hrs == 0) && st_hrs.switch_count == 0 && tcam_hrs == 0 && fmod_hrs == 0, ...
        'HARD_RS_256 override failed to lock codec_id==0 with 0 switches and 0 TCAM/FlowMod delta!');
    assert(all(cid_hrq == 1) && st_hrq.switch_count == 0 && tcam_hrq == 0 && fmod_hrq == 0, ...
        'HARD_RQ override failed to lock codec_id==1 with 0 switches and 0 TCAM/FlowMod delta!');

    report.test9 = struct( ...
        'p_rs_split', p_rs_split, 'p_rq_uni', p_rq_uni, ...
        'ldpc_ovh_100', ovh_100, 'xor_iid', f_xor_iid, 'xor_burst', f_xor_burst, ...
        'K_cross_CPU', cross.K_cross_CPU, 'K_cross_field', cross.K_cross_field, ...
        'dt_fec_saved_pct', fec_saved_dt, 'v2x_fec_saved_pct', fec_saved_v2x, ...
        'live_switches', st_live.switch_count, 'hard_rs_switches', st_hrs.switch_count, ...
        'hard_rq_switches', st_hrq.switch_count, 'delta_tcam', tcam_sum, 'delta_flowmod', fmod_sum);

    if verbose
        fprintf('[Test 9/9] PASS (v3 Prop 7): RQ<RS split (%.4f<%.4f) | K_cpu=%.1f | DT save=%.1f%% | AUTO sw=%d, HARD_RS sw=%d, HARD_RQ sw=%d, dTCAM=%d.\n', ...
            p_rq_uni, p_rs_split, cross.K_cross_CPU, fec_saved_dt, st_live.switch_count, st_hrs.switch_count, st_hrq.switch_count, tcam_sum);
    end

    % =========================================================================
    % SUITE 10: VERSION 3 PROPOSITION 8 (VBR, 802.11a/n/ac/ax MIMO, LATENCY)
    % =========================================================================
    vsl = vbr_wifi_standards_latency_v3();

    % 10.1 VBR chunking < VZP < pad on bimodal I/P video (12x1400B + 38x200B)
    L_ip_video = [repmat(1400, 12, 1); repmat(200, 38, 1)];
    vbr_res = vsl.evaluate_vbr_blocking(L_ip_video, 200, 0.08, 1e-3, 0.20, cfg3);
    assert(vbr_res.pi_vbr > 2.8 && vbr_res.pi_vbr < 3.0, ...
        sprintf('Unexpected bimodal Pi_VBR=%.3f', vbr_res.pi_vbr));
    assert(vbr_res.rho_chunk < vbr_res.rho_vzp && vbr_res.rho_vzp < vbr_res.rho_pad, ...
        sprintf('VBR airtime ordering failed: chunk=%.4f, vzp=%.4f, pad=%.4f', ...
        vbr_res.rho_chunk, vbr_res.rho_vzp, vbr_res.rho_pad));
    assert(vbr_res.repair_bytes_chunk < vbr_res.repair_bytes_vzp && ...
        vbr_res.repair_bytes_vzp == vbr_res.repair_bytes_pad, ...
        'VBR repair bytes ordering failed!');

    % 10.2 Per-UE dynamic N_ss step-down (4 -> 2 -> 1) & 802.11 standard ordering
    sp_11a   = vsl.get_wifi_standard_spec('802.11a');
    sp_11n1  = vsl.get_wifi_standard_spec('802.11n_1x1');
    sp_11n2  = vsl.get_wifi_standard_spec('802.11n_2x2');
    sp_11ac2 = vsl.get_wifi_standard_spec('802.11ac_2x2');
    sp_11ax4 = vsl.get_wifi_standard_spec('802.11ax_4x4');

    ue_step = vsl.select_per_ue_unicast_mode([45; 22; 10], [true; false; false], sp_11ax4, cfg3, 1.0);
    assert(isequal(ue_step.nss_star, [4; 2; 1]), ...
        sprintf('Expected N_ss [4; 2; 1], got [%d; %d; %d]!', ...
        ue_step.nss_star(1), ue_step.nss_star(2), ue_step.nss_star(3)));
    assert(ue_step.r_eff_full_mbps(1) > ue_step.r_eff_full_mbps(2) && ...
        ue_step.r_eff_full_mbps(2) > ue_step.r_eff_full_mbps(3), ...
        'Per-UE Renewal-Reward goodput must decrease with SINR!');

    % Enterprise cohort reclaimed unicast ordering across 11a..11ax 4x4
    ch = interference_erasure_model();
    fec = raptorq_block_sizing();
    sel = sdn_fec_selectors_v2();
    cfg_s = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'NumFlows', 4, 'NumUEsPerAP', 60, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1, 'BlockWindow_s', 0.35);
    cfg_s.sim.N_cs_aps = 2; cfg_s.sim.N_mc_aps_cs = 1;
    rng(cfg_s.sim.rng_seed + 920, 'twister');
    coh_s = ch.generate_3gpp_3d_enterprise_cohort(60, cfg_s.spatial, 0.10, cfg_s.int.T_cyc, 0.9e-3, 1);
    P_rx_s   = cfg_s.spatial.P_tx_dBm - (coh_s.pl_dB + coh_s.sf_dB);
    sinr_1ss = P_rx_s - cfg_s.spatial.noise_floor_dBm;
    I_tot_s  = 10.0 * log10(10^(cfg_s.spatial.noise_floor_dBm / 10.0) + 10^(cfg_s.spatial.P_int_dBm / 10.0));
    sini_1ss = P_rx_s - I_tot_s;

    specs_5 = {sp_11a, sp_11n1, sp_11n2, sp_11ac2, sp_11ax4};
    bw_uc_5 = zeros(1, 5);
    for is = 1:5
        sps = specs_5{is};
        uc_s = vsl.select_per_ue_unicast_mode(sinr_1ss, coh_s.is_los, sps, cfg_s, 1.0);
        eta_mc = (sps.R_phy_mc_default * sps.tau_sym) / sps.n_sd;
        thr_mc = vsl.gamma_req_from_eta(eta_mc);
        tau_src = vsl.ppdu_duration_std_s(cfg_s.flow.S_src / 8.0, sps.R_phy_mc_default, 1, sps, cfg_s, true);
        tau_fec = vsl.ppdu_duration_std_s(cfg_s.flow.S_fec / 8.0, sps.R_phy_mc_default, 1, sps, cfg_s, true);
        tau_mac = vsl.compute_std_mc_mac_overhead(max(tau_src, tau_fec), sps, cfg_s);
        p0_s    = 1.0 ./ (1.0 + exp((sinr_1ss - thr_mc) ./ cfg_s.spatial.snr_steepness_dB));
        pint_s  = 1.0 ./ (1.0 + exp((sini_1ss - thr_mc) ./ cfg_s.spatial.snr_steepness_dB));
        l_s     = ch.marginal_erasure(tau_src, p0_s, pint_s, 1, 0.10, cfg_s.int.T_cyc);
        lq_s    = sel.protected_subcohort_stats(l_s, zeros(60, 1), cfg_s.flow.gamma);
        r_s     = fec.min_repair_exact(lq_s, lq_s, cfg_s.flow);
        rho_mc  = 4.0 * (cfg_s.flow.K_pkt * ch.eff_deduction(tau_src + tau_mac, 1, 0.10, cfg_s.int.T_cyc) ...
                       + r_s * ch.eff_deduction(tau_fec + tau_mac, 1, 0.10, cfg_s.int.T_cyc)) / cfg_s.flow.T_w;
        rho_uc  = max(0.0, 1.0 - 0.10 - 0.02 - rho_mc);
        bw_uc_5(is) = rho_uc * mean(uc_s.r_eff_full_mbps);
    end
    assert(bw_uc_5(5) > bw_uc_5(4) && bw_uc_5(4) > bw_uc_5(3) && ...
        bw_uc_5(3) > bw_uc_5(2) && bw_uc_5(2) > bw_uc_5(1), ...
        sprintf('Wi-Fi standard ordering failed: [%.1f, %.1f, %.1f, %.1f, %.1f]', bw_uc_5));

    % 10.3 Systematic pass-through p50 == tau_wire & p99 < D_max < nonsys_p99
    tau_wire_test = 5e-3;
    D_max_test    = 0.250;
    lat_res = vsl.evaluate_coalescing_latency(0.250, D_max_test, 200.0, 128.0, 0.08, 1e-3, tau_wire_test, cfg3);
    assert(abs(lat_res.p50 - tau_wire_test) < 1e-12, ...
        sprintf('Expected p50 == tau_wire (%.4f), got %.4f!', tau_wire_test, lat_res.p50));
    assert(lat_res.p99 < D_max_test && D_max_test < lat_res.nonsys_p99, ...
        sprintf('Expected p99 (%.4f) < D_max (%.4f) < nonsys_p99 (%.4f)!', ...
        lat_res.p99, D_max_test, lat_res.nonsys_p99));

    report.test10 = struct( ...
        'vbr_rho_chunk', vbr_res.rho_chunk, 'vbr_rho_vzp', vbr_res.rho_vzp, 'vbr_rho_pad', vbr_res.rho_pad, ...
        'nss_step', ue_step.nss_star.', 'bw_uc_11a_to_11ax4', bw_uc_5, ...
        'lat_p50', lat_res.p50, 'lat_p99', lat_res.p99, 'lat_nonsys_p99', lat_res.nonsys_p99);

    if verbose
        fprintf('[Test 10/10] PASS (v3 Prop 8): VBR chk<vzp<pad (%.3f<%.3f<%.3f) | Nss=[%d,%d,%d] | 11ax4>11ac2>11n2>11n1>11a (%.1f>%.1f>%.1f>%.1f>%.1f Mbps) | p50=%.1fms, p99=%.1fms<250ms<%.1fms.\n', ...
            vbr_res.rho_chunk, vbr_res.rho_vzp, vbr_res.rho_pad, ue_step.nss_star(1), ue_step.nss_star(2), ue_step.nss_star(3), ...
            bw_uc_5(5), bw_uc_5(4), bw_uc_5(3), bw_uc_5(2), bw_uc_5(1), ...
            1e3 * lat_res.p50, 1e3 * lat_res.p99, 1e3 * lat_res.nonsys_p99);
    end

    % =========================================================================
    % SUITE 11: VERSION 3 PROPOSITION 9 (TUNED STATIC x*%, x_eq% & PARETO)
    % =========================================================================
    cfg_p = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'NumFlows', 4, 'NumUEsPerAP', 60, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1, ...
        'BlockWindow_s', 0.35, 'Delta_t', 5.0, 'T_hold_s', 6.0, 'T_90_s', 10.0, 'UseSelfScaling', true);
    r_grid_p = 0:max(1, round(0.85 * cfg_p.flow.K_pkt));
    p_ax4 = vsl.evaluate_tuned_static_pareto(r_grid_p, [], cfg_p.flow, cfg_p, sp_11ax4);
    p_n2  = vsl.evaluate_tuned_static_pareto(r_grid_p, [], cfg_p.flow, cfg_p, sp_11n2);

    assert(p_ax4.alpha_eq_pct < p_ax4.alpha_star_pct, ...
        sprintf('11ax4 expected x_eq (%.1f%%) < x* (%.1f%%)!', p_ax4.alpha_eq_pct, p_ax4.alpha_star_pct));
    assert(p_ax4.star_worst_p_fail <= cfg_p.flow.eps_blk && p_ax4.cg_worst_p_fail <= cfg_p.flow.eps_blk, ...
        '11ax4 Oracle Static x* and CG-QC must both satisfy SLA <= eps_blk!');
    assert(p_ax4.eq_worst_p_fail > 10.0 * cfg_p.flow.eps_blk, ...
        '11ax4 Airtime-matched Static x_eq must violate SLA substantially!');
    assert(p_ax4.cg_mean_uc_mbps > p_ax4.star_mean_uc_mbps, ...
        sprintf('11ax4 CG-QC (%.2f) must strictly beat Oracle x* (%.2f)!', p_ax4.cg_mean_uc_mbps, p_ax4.star_mean_uc_mbps));

    assert(p_n2.alpha_eq_pct < p_n2.alpha_star_pct && ...
        p_n2.star_worst_p_fail <= cfg_p.flow.eps_blk && ...
        p_n2.cg_worst_p_fail <= cfg_p.flow.eps_blk && ...
        p_n2.eq_worst_p_fail > 10.0 * cfg_p.flow.eps_blk && ...
        p_n2.cg_mean_uc_mbps > p_n2.star_mean_uc_mbps, ...
        '11n2 Pareto frontier dominance assertion failed!');

    report.test11 = struct( ...
        'ax4_x_star_pct', p_ax4.alpha_star_pct, 'ax4_x_eq_pct', p_ax4.alpha_eq_pct, ...
        'ax4_cg_uc', p_ax4.cg_mean_uc_mbps, 'ax4_star_uc', p_ax4.star_mean_uc_mbps, ...
        'ax4_eq_worst_pf', p_ax4.eq_worst_p_fail, 'ax4_cg_worst_pf', p_ax4.cg_worst_p_fail, ...
        'n2_x_star_pct', p_n2.alpha_star_pct, 'n2_x_eq_pct', p_n2.alpha_eq_pct, ...
        'n2_cg_uc', p_n2.cg_mean_uc_mbps, 'n2_star_uc', p_n2.star_mean_uc_mbps);

    if verbose
        fprintf('[Test 11/11] PASS (v3 Prop 9): 11ax4 CG-QC=%.1f > x*(%.1f%%)=%.1f Mbps | x_eq(%.1f%%) fail=%.2e>>1e-3 | 11n2 CG-QC=%.1f > x*(%.1f%%)=%.1f Mbps.\n', ...
            p_ax4.cg_mean_uc_mbps, p_ax4.alpha_star_pct, p_ax4.star_mean_uc_mbps, ...
            p_ax4.alpha_eq_pct, p_ax4.eq_worst_p_fail, ...
            p_n2.cg_mean_uc_mbps, p_n2.alpha_star_pct, p_n2.star_mean_uc_mbps);
    end

    % =========================================================================
    % SUITE 12: VERSION 3 COROLLARY 4 (N2+ SMART-TX & N5a/N5b 802.1Q VLANS)
    % =========================================================================
    % 12.1 Strict ladder SDN CG-QC > N2+ > Oracle Static x*% with <= 1e-3 SLA
    assert(p_ax4.cg_worst_p_fail <= cfg_p.flow.eps_blk && ...
        p_ax4.n2plus_worst_p_fail <= cfg_p.flow.eps_blk && ...
        p_ax4.star_worst_p_fail <= cfg_p.flow.eps_blk, ...
        '11ax4 CG-QC, N2+, and Oracle x* must all satisfy <= 1e-3 SLA!');
    assert(p_ax4.cg_mean_uc_mbps > p_ax4.n2plus_mean_uc_mbps && ...
        p_ax4.n2plus_mean_uc_mbps > p_ax4.star_mean_uc_mbps, ...
        sprintf('11ax4 ladder failed: CG=%.2f, N2+=%.2f, x*=%.2f!', ...
        p_ax4.cg_mean_uc_mbps, p_ax4.n2plus_mean_uc_mbps, p_ax4.star_mean_uc_mbps));
    assert(p_n2.cg_worst_p_fail <= cfg_p.flow.eps_blk && ...
        p_n2.n2plus_worst_p_fail <= cfg_p.flow.eps_blk && ...
        p_n2.cg_mean_uc_mbps > p_n2.n2plus_mean_uc_mbps && ...
        p_n2.n2plus_mean_uc_mbps > p_n2.star_mean_uc_mbps, ...
        sprintf('11n2 ladder failed: CG=%.2f, N2+=%.2f, x*=%.2f!', ...
        p_n2.cg_mean_uc_mbps, p_n2.n2plus_mean_uc_mbps, p_n2.star_mean_uc_mbps));

    % 12.2 N5a PVST+ VLAN count S=16, L_max=16 -> 272 > 256 & 2.0s lag SLA breach
    S_n5a = 16; Lmax_n5a = 16;
    n_vlan_s16 = S_n5a * (1 + Lmax_n5a);
    assert(n_vlan_s16 == 272 && n_vlan_s16 > 256, ...
        sprintf('Expected N5a S=16,L=16 -> 272 > 256, got %d!', n_vlan_s16));
    assert(p_ax4.n5a_worst_p_fail > 10.0 * cfg_p.flow.eps_blk, ...
        sprintf('Expected N5a 2.0s commit lag transient SLA breach, got %.4e!', p_ax4.n5a_worst_p_fail));

    % 12.3 N5b Per-AP VLAN 64x wired ingress blow-up at A = 64 vs O(1) SDN Mode 1
    cfg_w64 = default_system_config_v3('ArchetypeIndex', 4, 'NumFlows', 4, 'BlockWindow_s', 0.050);
    fl_w64  = cfg_w64.flow;
    L_src64 = fl_w64.S_src + cfg_w64.sdn.L_oh_wire;
    L_fec64 = fl_w64.S_fec + cfg_w64.sdn.L_oh_wire;
    r_ap4   = mean(p_ax4.cg_r_mat, 2);
    r_aps64 = r_ap4(mod((0:63)', 4) + 1);
    in_n5b_64_mbps  = sum(4 .* (fl_w64.K_pkt * L_src64 + r_aps64 .* L_fec64) ./ (fl_w64.T_w * 1e6));
    in_n5b_1_mean   = mean(4 .* (fl_w64.K_pkt * L_src64 + r_ap4 .* L_fec64) ./ (fl_w64.T_w * 1e6));
    in_sdn1_64_mbps = 4 * (fl_w64.K_pkt * L_src64 + max(r_ap4) * L_fec64) / (fl_w64.T_w * 1e6);
    blowup_64 = in_n5b_64_mbps / in_n5b_1_mean;
    assert(abs(blowup_64 - 64.0) < 1e-9 && in_n5b_64_mbps > 2000.0 && ...
        (in_n5b_64_mbps / in_sdn1_64_mbps) > 45.0, ...
        sprintf('N5b A=64 blow-up failed: %.1fx (%.1f Mbps vs SDN1 %.1f Mbps)!', ...
        blowup_64, in_n5b_64_mbps, in_sdn1_64_mbps));

    report.test12 = struct( ...
        'ax4_cg_uc', p_ax4.cg_mean_uc_mbps, 'ax4_n2p_uc', p_ax4.n2plus_mean_uc_mbps, 'ax4_star_uc', p_ax4.star_mean_uc_mbps, ...
        'n2_cg_uc', p_n2.cg_mean_uc_mbps, 'n2_n2p_uc', p_n2.n2plus_mean_uc_mbps, 'n2_star_uc', p_n2.star_mean_uc_mbps, ...
        'n5a_vlans_s16', n_vlan_s16, 'n5a_worst_pf', p_ax4.n5a_worst_p_fail, ...
        'n5b_in_a64_mbps', in_n5b_64_mbps, 'sdn1_in_a64_mbps', in_sdn1_64_mbps, 'n5b_blowup_factor', blowup_64);

    if verbose
        fprintf('[Test 12/12] PASS (v3 Cor 4): 11ax4 SDN %.1f > N2+ %.1f > x* %.1f | N5a VLAN=%d>256, LagFail=%.1f%% | N5b@A64=%.2f Gbps (%.0fx, %.1fx SDN1).\n', ...
            p_ax4.cg_mean_uc_mbps, p_ax4.n2plus_mean_uc_mbps, p_ax4.star_mean_uc_mbps, ...
            n_vlan_s16, 100.0 * p_ax4.n5a_worst_p_fail, in_n5b_64_mbps / 1e3, blowup_64, in_n5b_64_mbps / in_sdn1_64_mbps);
    end

    % =========================================================================
    % SUITE 13: VERSION 3 PROPOSITION 10 (6 IEEE + 1,000 MC TOPOLOGIES & G.652.D)
    % =========================================================================
    tm = ieee_topologies_and_mc_v3();
    cfg_t = default_system_config_v3('ArchetypeIndex', 4, 'NumFlows', 4, 'BlockWindow_s', 0.35);
    cfg_t.flow.R_max       = 35;
    cfg_t.flow.layer_sizes = make_log_spaced_layers(35, 16);
    cfg_t.flow.L_max       = 16;
    cfg_t.flow.C_layers    = [0, cumsum(cfg_t.flow.layer_sizes)];
    r_tier_t = [3, 9, 15, 26];

    ref_names_t = tm.list_reference_topologies();
    ref_delay_mean = zeros(1, numel(ref_names_t));
    ref_sav_t      = zeros(1, numel(ref_names_t));
    for ir = 1:numel(ref_names_t)
        tp = tm.get_reference_topology(ref_names_t{ir});
        assert(tm.is_connected(tp), sprintf('Reference topology %s not connected!', tp.name));
        At = numel(tp.ap_egress_switch);
        rm = zeros(4, At);
        for s = 1:4
            rm(s, :) = r_tier_t(mod((0:(At - 1)) + (s - 1), 4) + 1);
        end
        mt = tm.evaluate_topology_metrics(tp, rm, cfg_t.flow, cfg_t);
        assert(mt.bw_mode1_mbps <= mt.bw_mode0_mbps + 1e-9 && ...
               mt.bw_mode0_mbps <= mt.bw_edge_mbps + 1e-9 && ...
               mt.bw_edge_mbps  <= mt.bw_n5b_mbps + 1e-9, ...
               sprintf('Prop. 10(1) ordering failed on %s!', tp.name));
        assert(mt.all_prop10_ok, sprintf('Prop. 10(2) CIDR bound failed on %s!', tp.name));
        ref_delay_mean(ir) = mt.delay_mean_ms;
        ref_sav_t(ir)      = mt.pruning_sav_pct;
    end
    % Physical G.652.D latency ordering: TIA942/Clos (< 0.1 ms) < COST239 < GEANT < NSFNET/Abilene
    assert(max(ref_delay_mean(1:2)) < 0.1 && ...
           max(ref_delay_mean(1:2)) < ref_delay_mean(5) && ...
           ref_delay_mean(5) < ref_delay_mean(6) && ...
           ref_delay_mean(6) < min(ref_delay_mean(3:4)), ...
           sprintf('G.652.D latency ordering failed: [%.3f, %.3f, %.2f, %.2f, %.2f, %.2f]', ref_delay_mean));

    % Verify all 1,000 connected MC graphs
    mc_1000 = tm.generate_mc_topologies(250, cfg_t.sim.rng_seed);
    assert(numel(mc_1000) == 1000, 'Expected 1000 MC topologies!');
    mc_sav_all = zeros(1000, 1);
    mc_tcam_all= zeros(1000, 1);
    for ig = 1:1000
        tp = mc_1000{ig};
        assert(tm.is_connected(tp), sprintf('MC graph %d disconnected!', ig));
        At = numel(tp.ap_egress_switch);
        rm = zeros(4, At);
        for s = 1:4
            rm(s, :) = r_tier_t(mod((0:(At - 1)) + (s - 1), 4) + 1);
        end
        mt = tm.evaluate_topology_metrics(tp, rm, cfg_t.flow, cfg_t);
        assert(mt.bw_mode1_mbps <= mt.bw_mode0_mbps + 1e-9 && ...
               mt.bw_mode0_mbps <= mt.bw_edge_mbps + 1e-9 && ...
               mt.bw_edge_mbps  <= mt.bw_n5b_mbps + 1e-9, ...
               sprintf('Prop. 10(1) ordering failed on MC graph %d!', ig));
        assert(mt.all_prop10_ok, sprintf('Prop. 10(2) CIDR bound failed on MC graph %d!', ig));
        mc_sav_all(ig)  = mt.pruning_sav_pct;
        mc_tcam_all(ig) = mt.max_tcam_aligned;
    end

    report.test13 = struct( ...
        'ref_delays_ms', ref_delay_mean, 'ref_sav_pct', ref_sav_t, ...
        'n_mc', 1000, 'mc_sav_mean_pct', mean(mc_sav_all), ...
        'mc_sav_max_pct', max(mc_sav_all), 'mc_worst_tcam_aligned', max(mc_tcam_all));

    if verbose
        fprintf('[Test 13/13] PASS (v3 Prop 10): 6 IEEE + 1,000 MC graphs 100%% conn & Prop.10(1)-(2) | Clos/TIA942 (%.3f/%.3fms)<COST239(%.2f)<GEANT(%.2f)<NSFNET/Abilene(%.2f/%.2f) | MC sav=%.1f%%, worst CIDR=%d.\n', ...
            ref_delay_mean(2), ref_delay_mean(1), ref_delay_mean(5), ref_delay_mean(6), ...
            ref_delay_mean(4), ref_delay_mean(3), mean(mc_sav_all), max(mc_tcam_all));
    end

    % =========================================================================
    % SUITE 14: VERSION 3 PROPOSITION 11 (N6, N7 & O(1)-UE CONTROLLER BENCHMARK)
    % =========================================================================
    sc = n6_n7_and_controller_scalability_v3();
    cfg_11 = default_system_config_v3('ArchetypeIndex', 4, 'ChannelProfile', 'enterprise_3d', ...
        'NumFlows', 4, 'BlockWindow_s', 0.35, 'InterferenceDutyCycle', 0.10, 'CCAMode', 1);
    N_ue_t = [2, 10, 30, 60, 120];
    l_t    = [0.05, 0.08, 0.15, 0.25];
    L_app_t = round(cfg_11.flow.S_src / 8.0);

    n6_t = sc.evaluate_n6_arq_baselines(N_ue_t, 0.08, cfg_11.flow.K_pkt, L_app_t, cfg_11.flow.T_w, sp_11ax4, [], [], cfg_11);
    assert(isfinite(n6_t.N_ue_cross_n6b) && n6_t.N_ue_cross_n6b > 1.0 && n6_t.N_ue_cross_n6b < 60.0, ...
        sprintf('Expected finite N6b crossover in (1, 60), got %.2f!', n6_t.N_ue_cross_n6b));
    assert(n6_t.bw_cg_mbps(4) > n6_t.bw_n6b_mbps(4), ...
        sprintf('At N_UE=60 expected SDN (%.1f) > N6b (%.1f)!', n6_t.bw_cg_mbps(4), n6_t.bw_n6b_mbps(4)));

    n7_t = sc.evaluate_n7_80211aa_gcr(N_ue_t, l_t, 0.25, cfg_11.flow.K_pkt, L_app_t, cfg_11.flow.T_w, [1, 2], cfg_11);
    assert(all(n7_t.sdn_pfail_rs <= cfg_11.flow.eps_blk) && ...
           all(n7_t.sdn_pfail_rs < n7_t.n7a_pfail_burst(:, 1)) && ...
           all(n7_t.sdn_pfail_rs < n7_t.n7a_pfail_burst(:, 2)), ...
        'SDN must strictly beat N7a GCR-UR in post-FEC failure across l=5%..25%!');
    assert(all(n7_t.sdn_rho_mc < n7_t.n7a_rho_mc(:, 1)) && ...
           all(n7_t.sdn_rho_mc < n7_t.n7a_rho_mc(:, 2)), ...
        'SDN must use strictly less multicast airtime than N7a GCR-UR!');
    assert(all(diff(n7_t.n7b_rho_tot) > 0), ...
        'N7b GCR-BA total airtime must grow monotonically with N_UE!');

    bench_t = sc.benchmark_controller_compute_scalability([16, 64, 128], [10, 50, 200], 16, 16, cfg_11);
    i128_t  = find(bench_t.A_ap_vec == 128, 1, 'first');
    assert(bench_t.ap_time_k30_ms(i128_t) < 50.0 && bench_t.ap_time_k30_ms(i128_t) < bench_t.delta_t_min_ms, ...
        sprintf('Controller runtime at A=128, U=6400 too high: %.2f ms!', bench_t.ap_time_k30_ms(i128_t)));
    assert(bench_t.ue_time_k30_ms(end) < bench_t.ue_time_all_ms(end) && ...
           bench_t.ue_fb_k30_pct(end) < bench_t.ue_fb_all_pct(end), ...
        'K_target=30 must strictly beat All-UE in compute & feedback at U=12,800!');

    report.test14 = struct( ...
        'N_ue_cross_n6b', n6_t.N_ue_cross_n6b, ...
        'cg_60_mbps', n6_t.bw_cg_mbps(4), 'n6b_60_mbps', n6_t.bw_n6b_mbps(4), ...
        'ctrl_a128_k30_ms', bench_t.ap_time_k30_ms(i128_t), ...
        'ue_k30_200_ms', bench_t.ue_time_k30_ms(end), 'ue_all_200_ms', bench_t.ue_time_all_ms(end));

    if verbose
        fprintf('[Test 14/14] PASS (v3 Prop 11): N6b cross=%.1f (CG@60=%.1f>%.1f) | SDN<N7a fail&air | N7b mono | Ctrl@A128,U6400=%.2fms<<500ms.\n', ...
            n6_t.N_ue_cross_n6b, n6_t.bw_cg_mbps(4), n6_t.bw_n6b_mbps(4), bench_t.ap_time_k30_ms(i128_t));
        fprintf('ALL 14 VERSION 3 VALIDATION TESTS PASSED (100%%, 14/14).\n');
    end
    report.all_passed = true;
end
