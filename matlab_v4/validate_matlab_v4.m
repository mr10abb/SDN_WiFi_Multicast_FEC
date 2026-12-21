function validate_matlab_v4()
%VALIDATE_MATLAB_V4 Automated verification gate for Bx-SDN MATLAB v4 suite.
%
%   VALIDATE_MATLAB_V4() executes four verification gates:
%     Check 1: Static checkcode == 0 gate across every .m file in matlab_v4/.
%     Check 2: Proposition 12 (RFC 6330 GF(2^8) RREF oracle, G_pad necessity,
%              single-block MDS zero-salvage, multi-sub-block RS-256 closed-form
%              vs Monte Carlo, and FramePDR >= AoN across RaptorQ and RS-256).
%     Check 3: Proposition 13 (IEEE 802.11 OFDM symbol alignment, >60% ET-UDP
%              feedback reduction at U=25 vs 96 B RTCP-XR, and O(1) saturation
%              across U in [30..200] for K_target=30).
%     Check 4: Proposition 14 & scenario physics gates across exp_v4_1..5
%              (Seed 101, including A in {4, 8, 16, 32, 64} Clos scaling).
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    root_dir = fileparts(mfilename('fullpath'));
    addpath(root_dir);
    fprintf('======================================================================\n');
    fprintf('Bx-SDN MATLAB v4 Validation Gate (validate_matlab_v4.m)\n');
    fprintf('======================================================================\n');

    % =========================================================================
    % Check 1: Static checkcode == 0 Gate across all .m files in matlab_v4/
    % =========================================================================
    fprintf('[Check 1] Static checkcode gate across %s/*.m...\n', root_dir);
    m_files = dir(fullfile(root_dir, '*.m'));
    assert(~isempty(m_files), 'validate_matlab_v4:NoFiles', 'No .m files found.');
    for k = 1:numel(m_files)
        fpath = fullfile(root_dir, m_files(k).name);
        cc = checkcode(fpath, '-struct');
        assert(isempty(cc), 'validate_matlab_v4:CheckcodeFail', ...
            '%s produced %d checkcode warning(s).', m_files(k).name, numel(cc));
    end
    fprintf('  PASS: %d/%d .m files passed with checkcode = 0.\n', numel(m_files), numel(m_files));

    % =========================================================================
    % Check 2: Proposition 12 Gate (RFC 6330 RREF, RS-256, FramePDR >= AoN)
    % =========================================================================
    fprintf('[Check 2] Proposition 12 (GF(2^8) RREF, G_pad, MDS0, RS-256 MC)...\n');
    lut = raptorq_rref_partial_v4('init');
    v_res = raptorq_rref_partial_v4('verify_rref', lut, 40);
    assert(v_res.false_positives == 0, 'validate_matlab_v4:FalsePos', ...
        'Expected 0 false positives, got %d.', v_res.false_positives);
    assert(v_res.struct_mismatches == 0, 'validate_matlab_v4:StructMismatch', ...
        'Expected 0 T=0 vs T=64 mismatches, got %d.', v_res.struct_mismatches);
    assert(logical(v_res.gpad_necessity_ok), 'validate_matlab_v4:GpadFail', ...
        'G_pad necessity check failed.');
    assert(logical(v_res.mds_zero_salv_ok), 'validate_matlab_v4:Mds0Fail', ...
        'MDS single-block zero-salvage check failed.');
    assert(v_res.total_salvaged > 0, 'validate_matlab_v4:NoSalvage', ...
        'Expected strictly positive RREF salvage counts.');
    assert(v_res.rs300_part_pkt_pdr > v_res.rs300_aon_pkt_pdr, ...
        'validate_matlab_v4:RsPktOrder', 'RS-256 Partial PktPDR must exceed AoN.');
    assert(v_res.rs300_part_fr_pdr > v_res.rs300_aon_fr_pdr, ...
        'validate_matlab_v4:RsFrOrder', 'RS-256 Partial FramePDR must exceed AoN.');

    % Independent base-MATLAB Monte Carlo check for N=300, K=220, R=80, B_sub=2, l=0.28
    prev_rng = rng();
    rng(20260402, 'twister');
    n_mc = 40000;
    l_mc = 0.28;
    k_s0 = 110; r_s0 = 40;
    k_s1 = 110; r_s1 = 40;
    e_s0 = sum(rand(n_mc, k_s0) < l_mc, 2);
    e_r0 = sum(rand(n_mc, r_s0) < l_mc, 2);
    e_s1 = sum(rand(n_mc, k_s1) < l_mc, 2);
    e_r1 = sum(rand(n_mc, r_s1) < l_mc, 2);
    pass0 = (e_s0 + e_r0) <= r_s0;
    pass1 = (e_s1 + e_r1) <= r_s1;
    pass_all = pass0 & pass1;
    mc_part_pkt = mean((pass0 .* k_s0 + (~pass0) .* (k_s0 - e_s0) + ...
                        pass1 .* k_s1 + (~pass1) .* (k_s1 - e_s1)) ./ 220.0);
    mc_aon_pkt  = mean((pass_all .* 220.0 + (~pass_all) .* (220.0 - e_s0 - e_s1)) ./ 220.0);
    p_fz0 = zeros(n_mc, 1);
    ok0 = (k_s0 - e_s0) >= 2;
    p_fz0(ok0) = (k_s0 - e_s0(ok0)) .* (k_s0 - e_s0(ok0) - 1) ./ (k_s0 * (k_s0 - 1));
    p_fz1 = zeros(n_mc, 1);
    ok1 = (k_s1 - e_s1) >= 2;
    p_fz1(ok1) = (k_s1 - e_s1(ok1)) .* (k_s1 - e_s1(ok1) - 1) ./ (k_s1 * (k_s1 - 1));
    mc_part_fr = mean((pass0 + (~pass0) .* p_fz0) .* (pass1 + (~pass1) .* p_fz1));
    rng(prev_rng);

    assert(abs(v_res.rs300_part_pkt_pdr - mc_part_pkt) < 0.005, ...
        'validate_matlab_v4:RsPartMcDiff', 'RS-256 Partial PktPDR CF vs MC mismatch.');
    assert(abs(v_res.rs300_aon_pkt_pdr - mc_aon_pkt) < 0.005, ...
        'validate_matlab_v4:RsAonMcDiff', 'RS-256 AoN PktPDR CF vs MC mismatch.');
    assert(abs(v_res.rs300_part_fr_pdr - mc_part_fr) < 0.005, ...
        'validate_matlab_v4:RsFrMcDiff', 'RS-256 Partial FramePDR CF vs MC mismatch.');

    % FramePDR >= AoN across RaptorQ and RS-256 parameter grid
    for cm = {'rs256', 'raptorq'}
        for kv = [10, 20, 50, 220]
            for rv = [0, 5, 20, 80]
                m_p = raptorq_rref_partial_v4('eval', lut, kv, 1, rv, [0.02, 0.15, 0.30], cm{1}, true);
                m_a = raptorq_rref_partial_v4('eval', lut, kv, 1, rv, [0.02, 0.15, 0.30], cm{1}, false);
                assert(all(m_p.frame_pdr >= m_a.frame_pdr - 1e-12), ...
                    'validate_matlab_v4:FramePdrOrder', 'Partial FramePDR < AoN.');
                assert(all(m_p.pkt_pdr >= m_a.pkt_pdr - 1e-12), ...
                    'validate_matlab_v4:PktPdrOrder', 'Partial PktPDR < AoN.');
            end
        end
    end
    fprintf('  PASS: RREF trials=%d, salvaged=%d, false_pos=0, struct_mm=0, gpad=1, mds0=1, RS-256 CF-MC diff=%.4f (<0.005).\n', ...
        v_res.total_trials, v_res.total_salvaged, abs(v_res.rs300_part_pkt_pdr - mc_part_pkt));

    % =========================================================================
    % Check 3: Proposition 13 Gate (OFDM Symbols, >60% Red at U=25, O(1) Cap)
    % =========================================================================
    fprintf('[Check 3] Proposition 13 (OFDM symbol alignment & O(1) ET-UDP feedback)...\n');
    pay_bytes = [14, 40, 96];
    % Verify exact OFDM symbol counts for HtMcs6, HtMcs0, HeMcs0
    syms_ht6 = ceil((22 + 528 + 8 .* pay_bytes) ./ (58.5e6 * 4e-6));
    syms_ht0 = ceil((22 + 528 + 8 .* pay_bytes) ./ (6.5e6  * 4e-6));
    syms_he0 = ceil((22 + 528 + 8 .* pay_bytes) ./ (8.6e6  * 13.6e-6));
    assert(isequal(syms_ht6, [3, 4, 6]),   'validate_matlab_v4:OfdmHt6', 'HtMcs6 mismatch.');
    assert(isequal(syms_ht0, [26, 34, 51]),'validate_matlab_v4:OfdmHt0', 'HtMcs0 mismatch.');
    assert(isequal(syms_he0, [6, 8, 12]),  'validate_matlab_v4:OfdmHe0', 'HeMcs0 mismatch.');

    % Cross-check cycle times returned by raptorq_rref_partial_v4('feedback')
    fb_chk = raptorq_rref_partial_v4('feedback', 25, 0.05, 1, 'et_udp', 'htmcs6');
    exp_cyc_ht6 = (34 + 7.5 * 9 + 36 + [3, 4, 6] .* 4 + 16 + 28);
    assert(abs(fb_chk.cyc_hb_us   - exp_cyc_ht6(1)) < 1e-9, 'Cycle HB mismatch.');
    assert(abs(fb_chk.cyc_diag_us - exp_cyc_ht6(2)) < 1e-9, 'Cycle Diag mismatch.');
    assert(abs(fb_chk.cyc_rtcp_us - exp_cyc_ht6(3)) < 1e-9, 'Cycle RTCP mismatch.');

    fb_u25_et  = raptorq_rref_partial_v4('feedback', 25, 0.05, 1, 'et_udp',     'htmcs6');
    fb_u25_xr1 = raptorq_rref_partial_v4('feedback', 25, 0.05, 1, 'rtcp_xr_1s', 'htmcs6');
    fb_u25_xr5 = raptorq_rref_partial_v4('feedback', 25, 0.05, 1, 'rtcp_xr_5s', 'htmcs6');
    red_kbps_1s = 1.0 - fb_u25_et.kbps / fb_u25_xr1.kbps;
    red_kbps_5s = 1.0 - fb_u25_et.kbps / fb_u25_xr5.kbps;
    red_air_1s  = 1.0 - fb_u25_et.rho_fb / fb_u25_xr1.rho_fb;
    assert(red_kbps_1s > 0.60 && red_kbps_5s > 0.60 && red_air_1s > 0.60, ...
        'validate_matlab_v4:FbRed60', 'Expected >60%% feedback reduction at U=25.');

    u_cap_grid = [30, 40, 60, 100, 150, 200];
    rho_cap = zeros(size(u_cap_grid));
    kbps_cap = zeros(size(u_cap_grid));
    for idx = 1:numel(u_cap_grid)
        fb_u = raptorq_rref_partial_v4('feedback', u_cap_grid(idx), 0.05, 1, 'et_udp', 'htmcs6');
        rho_cap(idx)  = fb_u.rho_fb;
        kbps_cap(idx) = fb_u.kbps;
        assert(fb_u.active_reporters == 30, 'Expected K_target=30 saturation.');
    end
    assert((max(rho_cap) - min(rho_cap)) < 1e-12 && (max(kbps_cap) - min(kbps_cap)) < 1e-12, ...
        'validate_matlab_v4:O1Sat', 'O(1) saturation failed for U in [30..200].');
    fprintf('  PASS: OFDM=(3,4,6)/(26,34,51)/(6,8,12), U=25 red=%.2f%% (vs 5s) / %.2f%% (vs 1s), O(1) exact U=30..200.\n', ...
        100.0 * red_kbps_5s, 100.0 * red_kbps_1s);

    % =========================================================================
    % Check 4: Proposition 14 & Scenario Physics Gate (Seed 101 across exp_v4_1..5)
    % =========================================================================
    fprintf('[Check 4] Proposition 14 & Scenario Physics Gate (Seed 101, exp_v4_1..5)...\n');
    curve_cache = containers.Map('KeyType', 'double', 'ValueType', 'any');

    % --- exp_v4_1: Campus Lecture Changeover & Vacated-AP Pruning ---
    sc1 = load_v4_scenario('exp_v4_1', 101);
    sh1 = baselines_and_wired_v4('precompute_shared', sc1, lut);
    tp1 = baselines_and_wired_v4('build_topology', sc1);
    rc1 = struct('topo', tp1, 'shared', sh1, 'curve_cache', curve_cache);
    [ts1_vnf,  s1_vnf]  = simulate_v4_900s_scenario(sc1, 'bx_sdn_vnf',          lut, rc1);
    [ts1_coop, s1_coop] = simulate_v4_900s_scenario(sc1, 'bx_sdn_cooperative',  lut, rc1);
    [ts1_edge, s1_edge] = simulate_v4_900s_scenario(sc1, 'edge_only_sdn_drop',  lut, rc1);
    rc1.edge_only_wired_core_mbps = ts1_edge.wiredCoreMbps;
    [ts1_snd,  s1_snd]  = simulate_v4_900s_scenario(sc1, 'sender_adaptive_fec', lut, rc1);
    [ts1_ora,  s1_ora]  = simulate_v4_900s_scenario(sc1, 'oracle_static_fec',   lut, rc1);

    assert(s1_coop.cleanZoneUnicastMbps > s1_snd.cleanZoneUnicastMbps && ...
           s1_coop.cleanZoneUnicastMbps > s1_ora.cleanZoneUnicastMbps, ...
        'exp_v4_1: Bx-SDN (Cooperative) cleanZoneUnicastMbps must beat Sender-Adaptive & Oracle Static.');
    assert(s1_vnf.cleanZoneUnicastMbps > s1_snd.cleanZoneUnicastMbps && ...
           s1_vnf.cleanZoneUnicastMbps > s1_ora.cleanZoneUnicastMbps, ...
        'exp_v4_1: Bx-SDN (VNF) cleanZoneUnicastMbps must beat Sender-Adaptive & Oracle Static.');
    assert(s1_coop.wiredCoreMbps < s1_edge.wiredCoreMbps, ...
        'exp_v4_1: wiredCoreMbps(bx_sdn_cooperative) must be < wiredCoreMbps(edge_only_sdn_drop).');
    for j = 1:2
        last_sub  = find(sh1.ap_has_sub(j, :), 1, 'last');
        last_sdn  = find(sh1.sdn_fwd(j, :),    1, 'last');
        last_igmp = find(sh1.igmp_fwd(j, :),   1, 'last');
        assert((last_sdn - last_sub) == 18,  'exp_v4_1: Expected 18 s SDN dead-branch pruning.');
        assert((last_igmp - last_sub) == 260,'exp_v4_1: Expected 260 s IGMPv3 timeout.');
    end
    w_post_coop = mean(ts1_coop.wiredCoreMbps(361:586));
    w_post_snd  = mean(ts1_snd.wiredCoreMbps(361:586));
    w_post_ora  = mean(ts1_ora.wiredCoreMbps(361:586));
    assert(w_post_coop < w_post_snd && w_post_coop < w_post_ora, ...
        'exp_v4_1: Post-egress (360..585s) wiredCoreMbps must be strictly lower for Bx-SDN.');
    assert(mean(ts1_vnf.wiredCoreMbps(361:586)) < w_post_snd, ...
        'exp_v4_1: VNF post-egress wiredCoreMbps must be lower than Sender-Adaptive.');
    fprintf('  PASS exp_v4_1: clnUc VNF=%.1f / Coop=%.1f > Snd=%.1f / Ora=%.1f Mbps; post-egress wCore=%.1f vs %.1f/%.1f Mbps.\n', ...
        s1_vnf.cleanZoneUnicastMbps, s1_coop.cleanZoneUnicastMbps, s1_snd.cleanZoneUnicastMbps, s1_ora.cleanZoneUnicastMbps, ...
        w_post_coop, w_post_snd, w_post_ora);

    % --- exp_v4_2: Multi-AP Clos Scaling (A in {4, 8, 16, 32, 64}) ---
    A_vec = [4, 8, 16, 32, 64];
    g_vnf_snd  = zeros(size(A_vec));
    g_vnf_ora  = zeros(size(A_vec));
    g_coop_snd = zeros(size(A_vec));
    g_coop_ora = zeros(size(A_vec));
    for ai = 1:numel(A_vec)
        A_val = A_vec(ai);
        sc2 = load_v4_scenario('exp_v4_2', 101, struct('scale_A_override', A_val));
        sh2 = baselines_and_wired_v4('precompute_shared', sc2, lut);
        tp2 = baselines_and_wired_v4('build_topology', sc2);
        rc2 = struct('topo', tp2, 'shared', sh2, 'curve_cache', curve_cache);
        [~, s2_vnf]  = simulate_v4_900s_scenario(sc2, 'bx_sdn_vnf',          lut, rc2);
        [~, s2_coop] = simulate_v4_900s_scenario(sc2, 'bx_sdn_cooperative',  lut, rc2);
        [~, s2_snd]  = simulate_v4_900s_scenario(sc2, 'sender_adaptive_fec', lut, rc2);
        [~, s2_ora]  = simulate_v4_900s_scenario(sc2, 'oracle_static_fec',   lut, rc2);
        g_vnf_snd(ai)  = s2_vnf.cleanZoneUnicastMbps  - s2_snd.cleanZoneUnicastMbps;
        g_vnf_ora(ai)  = s2_vnf.cleanZoneUnicastMbps  - s2_ora.cleanZoneUnicastMbps;
        g_coop_snd(ai) = s2_coop.cleanZoneUnicastMbps - s2_snd.cleanZoneUnicastMbps;
        g_coop_ora(ai) = s2_coop.cleanZoneUnicastMbps - s2_ora.cleanZoneUnicastMbps;
    end
    assert(all(g_vnf_snd > 0) && all(diff(g_vnf_snd) > 0), ...
        'exp_v4_2: VNF gain vs Sender-Adaptive must scale strictly monotonically.');
    assert(all(g_vnf_ora > 0) && all(diff(g_vnf_ora) > 0), ...
        'exp_v4_2: VNF gain vs Oracle Static must scale strictly monotonically.');
    assert(all(g_coop_snd > 0) && all(diff(g_coop_snd) > 0), ...
        'exp_v4_2: Cooperative gain vs Sender-Adaptive must scale strictly monotonically.');
    assert(all(g_coop_ora > 0) && all(diff(g_coop_ora) > 0), ...
        'exp_v4_2: Cooperative gain vs Oracle Static must scale strictly monotonically.');
    norm_snd = g_vnf_snd ./ (A_vec - 1);
    norm_ora = g_vnf_ora ./ (A_vec - 1);
    assert(max(norm_snd) / min(norm_snd) < 1.5 && max(norm_ora) / min(norm_ora) < 1.5, ...
        'exp_v4_2: Per-clean-AP gain must scale nearly linearly with (A-1).');
    fprintf('  PASS exp_v4_2: A=4..64 gain/(A-1) vs Snd=[%.1f..%.1f] Mbps, vs Ora=[%.1f..%.1f] Mbps.\n', ...
        min(norm_snd), max(norm_snd), min(norm_ora), max(norm_ora));

    % --- exp_v4_3: 80 ms WAN RTT, Codec Switching, & RREF Partial Salvage ---
    sc3 = load_v4_scenario('exp_v4_3', 101);
    sh3 = baselines_and_wired_v4('precompute_shared', sc3, lut);
    tp3 = baselines_and_wired_v4('build_topology', sc3);
    rc3 = struct('topo', tp3, 'shared', sh3, 'curve_cache', curve_cache);
    [ts3_vnf,  s3_vnf]  = simulate_v4_900s_scenario(sc3, 'bx_sdn_vnf',         lut, rc3);
    [ts3_coop, s3_coop] = simulate_v4_900s_scenario(sc3, 'bx_sdn_cooperative', lut, rc3);
    [ts3_snd,  s3_snd]  = simulate_v4_900s_scenario(sc3, 'sender_adaptive_fec',lut, rc3);
    [~,        s3_aon]  = simulate_v4_900s_scenario(sc3, 'bx_sdn_vnf_aon',     lut, rc3);

    assert(s3_vnf.cumSlaOutageSec < s3_coop.cumSlaOutageSec, ...
        'exp_v4_3: bx_sdn_vnf must have strictly fewer 900s cumSlaOutageSec than bx_sdn_cooperative.');
    idx_non_ov = [1:150, 301:450, 601:900]; % WAN-surge chapters P1, P3, P5, P6
    idx_wan_iso = [61, 361, 661, 811];      % Isolated WAN surge onset epochs
    assert(sum(ts3_vnf.slaOutageSec(idx_non_ov)) < sum(ts3_snd.slaOutageSec(idx_non_ov)) && ...
           sum(ts3_vnf.slaOutageSec(idx_non_ov)) < sum(ts3_coop.slaOutageSec(idx_non_ov)), ...
        'exp_v4_3: bx_sdn_vnf must beat Sender-Adaptive & Cooperative on WAN-surge chapters P1/P3/P5/P6.');
    assert(sum(ts3_vnf.slaOutageSec(idx_wan_iso)) < sum(ts3_snd.slaOutageSec(idx_wan_iso)) && ...
           sum(ts3_vnf.slaOutageSec(idx_wan_iso)) < sum(ts3_coop.slaOutageSec(idx_wan_iso)), ...
        'exp_v4_3: bx_sdn_vnf must eliminate WAN-surge onset outages (0s vs 0.08s/surge).');
    assert(s3_vnf.minApRhoUcPct >= 20.0 && s3_snd.minApRhoUcPct < 5.0, ...
        'exp_v4_3: bx_sdn_vnf must preserve >=20%% unicast floor while Sender-Adaptive collapses.');
    assert(s3_vnf.codecSwitches > 0 && s3_vnf.rs256BlockFrac > 0.0 && s3_vnf.rs256BlockFrac < 1.0, ...
        'exp_v4_3: Expected active RS-256 <-> RaptorQ codec switches.');
    % Verify hysteresis & zero extra TCAM dependency on codec ID
    assert(raptorq_rref_partial_v4('select_codec', 200, 30, false, 0) == 1, 'Expected RS-256 at N<=255.');
    assert(raptorq_rref_partial_v4('select_codec', 230, 30, false, 1) == 2, 'Expected RaptorQ at N>255.');
    assert(raptorq_rref_partial_v4('select_codec', 220, 30, false, 2) == 2, 'Expected hysteresis hold.');
    assert(raptorq_rref_partial_v4('select_codec', 200, 30, false, 2) == 1, 'Expected RS-256 below N<=235.');
    assert(s3_vnf.maxCoreTcamRules <= 20, 'exp_v4_3: Core TCAM rules must remain O(log L_max).');
    assert(s3_vnf.framePdr > s3_aon.framePdr && s3_vnf.partialSalvagedPktsPerSec > 0, ...
        'exp_v4_3: bx_sdn_vnf must beat bx_sdn_vnf_aon on framePdr with partial salvage > 0.');
    fprintf('  PASS exp_v4_3: slaOut VNF=%.2fs < Coop=%.2fs; P1/3/5/6 VNF=%.1fs < Snd=%.1fs; minUc=%.1f%% vs %.1f%%; switches=%.0f.\n', ...
        s3_vnf.cumSlaOutageSec, s3_coop.cumSlaOutageSec, ...
        sum(ts3_vnf.slaOutageSec(idx_non_ov)), sum(ts3_snd.slaOutageSec(idx_non_ov)), ...
        s3_vnf.minApRhoUcPct, s3_snd.minApRhoUcPct, s3_vnf.codecSwitches);

    % --- exp_v4_4: Multi-Service Overload (S=8) & 20% Unicast Floor ---
    sc4 = load_v4_scenario('exp_v4_4', 101);
    sh4 = baselines_and_wired_v4('precompute_shared', sc4, lut);
    tp4 = baselines_and_wired_v4('build_topology', sc4);
    rc4 = struct('topo', tp4, 'shared', sh4, 'curve_cache', curve_cache);
    [~, s4_vnf]  = simulate_v4_900s_scenario(sc4, 'bx_sdn_vnf',          lut, rc4);
    [~, s4_coop] = simulate_v4_900s_scenario(sc4, 'bx_sdn_cooperative',  lut, rc4);
    [~, s4_edge] = simulate_v4_900s_scenario(sc4, 'edge_only_sdn_drop',  lut, rc4);
    [~, s4_snd]  = simulate_v4_900s_scenario(sc4, 'sender_adaptive_fec', lut, rc4);
    [~, s4_vlan] = simulate_v4_900s_scenario(sc4, 'per_layer_vlan',      lut, rc4);

    assert(s4_vnf.minApRhoUcPct >= 20.0 && s4_coop.minApRhoUcPct >= 20.0, ...
        'exp_v4_4: Bx-SDN must preserve minApRhoUcPct >= 20.0%%.');
    assert(s4_vnf.totalUnicastMbps > s4_edge.totalUnicastMbps && ...
           s4_vnf.totalUnicastMbps > s4_snd.totalUnicastMbps, ...
        'exp_v4_4: Bx-SDN (VNF) totalUnicastMbps must strictly beat Edge-Only & Sender-Adaptive.');
    assert(s4_coop.totalUnicastMbps > s4_edge.totalUnicastMbps && ...
           s4_coop.totalUnicastMbps > s4_snd.totalUnicastMbps, ...
        'exp_v4_4: Bx-SDN (Cooperative) totalUnicastMbps must strictly beat Edge-Only & Sender-Adaptive.');
    assert(s4_coop.wiredCoreMbps < s4_vlan.wiredCoreMbps, ...
        'exp_v4_4: wiredCoreMbps(bx_sdn_cooperative) must be < wiredCoreMbps(per_layer_vlan).');
    fprintf('  PASS exp_v4_4: minRhoUc VNF=%.1f%% / Coop=%.1f%% >= 20%%; totUc=%.1f > %.1f / %.1f; wCore=%.1f < %.1f.\n', ...
        s4_vnf.minApRhoUcPct, s4_coop.minApRhoUcPct, s4_vnf.totalUnicastMbps, ...
        s4_edge.totalUnicastMbps, s4_snd.totalUnicastMbps, s4_coop.wiredCoreMbps, s4_vlan.wiredCoreMbps);

    % --- exp_v4_5: Flash-Crowd (U=4->160->8), Overflow APs, Outliers, ET-UDP ---
    sc5 = load_v4_scenario('exp_v4_5', 101);
    sh5 = baselines_and_wired_v4('precompute_shared', sc5, lut);
    tp5 = baselines_and_wired_v4('build_topology', sc5);
    rc5 = struct('topo', tp5, 'shared', sh5, 'curve_cache', curve_cache);
    [ts5_vnf,   s5_vnf]   = simulate_v4_900s_scenario(sc5, 'bx_sdn_vnf',                lut, rc5);
    [ts5_coop,  s5_coop]  = simulate_v4_900s_scenario(sc5, 'bx_sdn_cooperative',        lut, rc5);
    [~,         s5_xr]    = simulate_v4_900s_scenario(sc5, 'bx_sdn_cooperative_rtcpxr', lut, rc5);
    [ts5_snd,   s5_snd]   = simulate_v4_900s_scenario(sc5, 'sender_adaptive_fec',       lut, rc5);
    [ts5_ora,   s5_ora]   = simulate_v4_900s_scenario(sc5, 'oracle_static_fec',         lut, rc5);
    [ts5_saf,   s5_saf]   = simulate_v4_900s_scenario(sc5, 'safec_layered_igmp',        lut, rc5);
    [ts5_hnk,   s5_hnk]   = simulate_v4_900s_scenario(sc5, 'hybrid_unicast_nack',       lut, rc5);
    [ts5_m2u,   s5_m2u]   = simulate_v4_900s_scenario(sc5, 'in_ap_m2u',                 lut, rc5);

    % Phase 1 (t_sec = 0..149, sparse U=4): unicast/NACK wins efficiency over static flooding
    assert(s5_hnk.sixChapterUnicastGb(1) > s5_ora.sixChapterUnicastGb(1) && ...
           s5_m2u.sixChapterUnicastGb(1) > s5_ora.sixChapterUnicastGb(1), ...
        'exp_v4_5: Phase 1 sparse U=4 must favor Hybrid NACK / M2U over static flooding.');
    assert(s5_hnk.sixChapterUnicastGb(1) > s5_vnf.sixChapterUnicastGb(1), ...
        'exp_v4_5: Phase 1 sparse U=4 must show Hybrid NACK above zero-feedback threshold.');

    % t = 150..899 & 900 s totals: Bx-SDN leads on cumUnicastGb + cumSlaOutageSec
    uc150_vnf  = sum(ts5_vnf.totalUnicastMbps(151:900))  * 1e6 / 8e9;
    uc150_coop = sum(ts5_coop.totalUnicastMbps(151:900)) * 1e6 / 8e9;
    uc150_snd  = sum(ts5_snd.totalUnicastMbps(151:900))  * 1e6 / 8e9;
    uc150_ora  = sum(ts5_ora.totalUnicastMbps(151:900))  * 1e6 / 8e9;
    uc150_saf  = sum(ts5_saf.totalUnicastMbps(151:900))  * 1e6 / 8e9;
    uc150_hnk  = sum(ts5_hnk.totalUnicastMbps(151:900))  * 1e6 / 8e9;
    uc150_m2u  = sum(ts5_m2u.totalUnicastMbps(151:900))  * 1e6 / 8e9;
    assert(uc150_vnf > uc150_snd && uc150_vnf > uc150_ora && uc150_vnf > uc150_saf && ...
           uc150_vnf > uc150_hnk && uc150_vnf > uc150_m2u, ...
        'exp_v4_5: Bx-SDN (VNF) must lead t=150..899 unicast GB.');
    assert(uc150_coop > uc150_snd && uc150_coop > uc150_ora && uc150_coop > uc150_saf, ...
        'exp_v4_5: Bx-SDN (Cooperative) must lead t=150..899 unicast GB.');
    assert(s5_vnf.cumUnicastGb > s5_snd.cumUnicastGb && s5_vnf.cumUnicastGb > s5_ora.cumUnicastGb && ...
           s5_vnf.cumUnicastGb > s5_saf.cumUnicastGb && s5_vnf.cumUnicastGb > s5_hnk.cumUnicastGb && ...
           s5_vnf.cumUnicastGb > s5_m2u.cumUnicastGb, ...
        'exp_v4_5: Bx-SDN (VNF) must lead 900 s cumUnicastGb.');
    assert(s5_vnf.cumSlaOutageSec <= s5_ora.cumSlaOutageSec && ...
           s5_vnf.cumSlaOutageSec < s5_snd.cumSlaOutageSec && ...
           s5_vnf.cumSlaOutageSec < s5_saf.cumSlaOutageSec && ...
           s5_vnf.cumSlaOutageSec < s5_hnk.cumSlaOutageSec && ...
           s5_vnf.cumSlaOutageSec < s5_m2u.cumSlaOutageSec, ...
        'exp_v4_5: Bx-SDN must lead on cumSlaOutageSec.');
    assert(s5_vnf.protectedPostFecBlkFail < 0.2 * s5_saf.protectedPostFecBlkFail, ...
        'exp_v4_5: Bx-SDN must reject -91 dBm outlier UEs unlike SAFEC.');
    assert(mean(ts5_vnf.protectedPostFecBlkFail(601:750)) < 0.001 && ...
           mean(ts5_vnf.protectedPostFecBlkFail(601:750)) < 0.01 * mean(ts5_hnk.protectedPostFecBlkFail(601:750)), ...
        'exp_v4_5: Bx-SDN must survive AP3 failover at t=600..750s.');
    fb_red_exp5 = 1.0 - s5_coop.feedbackKbps / s5_xr.feedbackKbps;
    assert(fb_red_exp5 > 0.60, 'exp_v4_5: Expected >60%% feedback reduction vs RTCP-XR.');
    fprintf('  PASS exp_v4_5: P1 H-NACK=%.2f > Ora=%.2f GB; 900s Bx-SDN=%.2f GB (sla=%.0fs) > Snd=%.2f/SAF=%.2f; fb_red=%.1f%%.\n', ...
        s5_hnk.sixChapterUnicastGb(1), s5_ora.sixChapterUnicastGb(1), ...
        s5_vnf.cumUnicastGb, s5_vnf.cumSlaOutageSec, s5_snd.cumUnicastGb, s5_saf.cumUnicastGb, 100.0 * fb_red_exp5);

    fprintf('======================================================================\n');
    fprintf('ALL MATLAB V4 VALIDATION CHECKS PASSED (checkcode = 0)\n');
    fprintf('======================================================================\n');
end
