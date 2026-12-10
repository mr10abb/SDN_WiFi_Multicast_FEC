function cfg = default_system_config_v2(varargin)
%DEFAULT_SYSTEM_CONFIG_V2 Version 2 parameterised configuration struct (C_cal = 0).
%
%   cfg = DEFAULT_SYSTEM_CONFIG_V2() returns the v2 configuration structure
%   extending Journal 1 v1 with:
%     - Conformal recovery & anti-windup parameters under `cfg.ctrl`:
%         beta_dec, Delta_l_cp, M_hold, Delta_r_surp, mu_guard_D, rho_max_D, tau_nb_s
%     - Head-end sender signalling parameters under `cfg.sdn`:
%         chi_tx_cap (0 = Mode 0 Black-Box, 1 = Mode 1 SDN-Signalled), k_head
%
%   Setting beta_dec = 0, Delta_l_cp = Inf, rho_max_D = Inf, mu_guard_D = 0,
%   and chi_tx_cap = 0 recovers Version 1 identically.
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    cfg = struct();
    cfg.C_cal = 0.0;

    cfg.archetypes       = build_workload_archetypes();
    cfg.feedback_schemas = build_feedback_schemas();

    arch = cfg.archetypes(4);
    cfg.flow = struct();
    cfg.flow.name           = arch.name;
    cfg.flow.T_w            = arch.T_w;
    cfg.flow.K_pkt          = arch.K_pkt;
    cfg.flow.G_src          = arch.G_src;
    cfg.flow.G_fec          = arch.G_fec;
    cfg.flow.S_sym          = arch.S_sym;
    cfg.flow.S_hdr_src      = 32;
    cfg.flow.S_hdr_fec      = 32;
    cfg.flow.R_max          = 64;
    cfg.flow.r_static       = 24;
    cfg.flow.eps_blk        = arch.eps_blk;
    cfg.flow.gamma          = arch.gamma;
    cfg.flow.kappa_fec      = 1.0;
    cfg.flow.beta_fec       = 2.0;
    cfg.flow.theta_split    = 0.01;
    cfg.flow.layer_sizes    = ones(1, 64);
    cfg.flow.causal_interleaved_pacing = true;
    cfg.flow.make_log_spaced_layers    = @make_log_spaced_layers;
    cfg.flow.alpha0_beta    = 1.0;
    cfg.flow.beta0_beta     = 9.0;

    cfg.fb = cfg.feedback_schemas.consolidated;
    cfg.fb.T_fb             = 10.0;
    cfg.fb.pi_fb            = 1.0;
    cfg.fb.S_mtu_fb         = 1472 * 8;
    cfg.fb.chi_tcp_fb       = 0;
    cfg.fb.L_tcp_ack_app    = 0;
    cfg.fb.R_phy_fb         = 19.5e6;
    cfg.fb.psi_fb           = 'HT';
    cfg.fb.mac_type_fb      = 'qos';
    cfg.fb.N_retry_fb       = 5;
    cfg.fb.p_err_fb_clean   = 0.001;
    cfg.fb.p_err_fb_int     = 0.70;

    % Event-triggered dual-mode soft-state feedback parameters (v2)
    cfg.fb.S_fb_hb_bits     = 112;   % 14 B soft-state heartbeat payload [bits]
    cfg.fb.T_fb_max         = 15.0;  % Max slow heartbeat interval [s]
    cfg.fb.T_fb_min         = 1.0;   % Min fast diagnostic trigger cooldown [s]
    cfg.fb.Delta_l_trig     = 0.015; % Pre-FEC erasure change threshold for trigger
    cfg.fb.K_target_fb      = 30;    % Active feedback reporter sampling cap per AP
    cfg.fb.tau_dith_max     = 0.040; % Max random uplink dithering window [s]
    cfg.fb.Delta_t_min      = 0.5;   % Minimum controller lease-check epoch [s]
    cfg.fb.igmp_gmi_legacy_s= 260.0; % RFC 4541 legacy IGMP Group Membership Interval [s]

    % Version 1 + Version 2 controller parameters
    cfg.ctrl = struct();
    cfg.ctrl.Delta_t        = 10.0;
    cfg.ctrl.T_win          = 30.0;
    cfg.ctrl.T_stale        = 35.0;
    cfg.ctrl.k_min          = 0;
    cfg.ctrl.kappa_conf     = 0.5;
    cfg.ctrl.r_trim         = 8;
    cfg.ctrl.delta_rho      = 1e-4;
    cfg.ctrl.rho_max_domain = 0.45;  % Legacy v1 Policy B cap
    cfg.ctrl.lambda_air     = 0.20;  % Legacy v1 Policy B shadow price
    cfg.ctrl.xi_hyst        = 0.0;

    % v2 additions (Guarded Conformal Decay + Self-Scaling + Service-Floor CG-QC)
    cfg.ctrl.beta_dec       = 0.35;  % Clean-streak geometric decay factor (0 -> v1)
    cfg.ctrl.Delta_l_cp     = 0.04;  % Change-point pre-FEC drop threshold (Inf -> v1)
    cfg.ctrl.M_hold         = 3;     % Consecutive clean zero-fail epochs before decay
    cfg.ctrl.Delta_r_surp   = 4.0;   % Min protected-subcohort symbol surplus [symbols]
    cfg.ctrl.mu_guard_D     = 0.08;  % Unicast/control airtime guard margin
    cfg.ctrl.rho_uc_min_D   = 0.20;  % Guaranteed residual unicast service-floor fraction
    cfg.ctrl.rho_max_D      = 0.80;  % CG-QC safe multicast airtime cap in domain D
    cfg.ctrl.tau_nb_s       = 0.0;   % Northbound signalling latency [s]

    % v2 self-scaling dimensionless & timescale parameters
    cfg.ctrl.use_self_scaling = false;
    cfg.ctrl.eta_up           = 1.0;   % Dimensionless conformal ascent scale
    cfg.ctrl.z_fa             = 3.5;   % Change-point false-alarm Gaussian sigma
    cfg.ctrl.Delta_l_min      = 0.015; % Minimum change-point floor
    cfg.ctrl.z_surp           = 2.0;   % Symbol-surplus standard-error multiplier
    cfg.ctrl.T_hold_s         = 6.0;   % Physical clean-hold duration [s]
    cfg.ctrl.T_90_s           = 10.0;  % Physical 90% geometric retraction time [s]
    cfg.ctrl.derive_self_scaling = @derive_self_scaling_laws;

    % v2 Q1 refinement defaults
    cfg.ctrl.T_half_ewma_s      = 4.0;   % EWMA half-life [s] (Inf recovers rectangular boxcar)
    cfg.ctrl.use_wilks_quantile = true;  % Finite-sample / Binomial Wilks conformal order index
    cfg.ctrl.delta_sub_conf     = 0.05;  % Sub-sampled Wilks tolerance failure probability
    cfg.ctrl.use_burst_ranking  = true;  % Dispersion-aware UE ranking & repair inflation
    cfg.ctrl.use_harrell_davis  = false; % Optional smooth Harrell-Davis quantile
    cfg.ctrl.downward_hyst_pkts = 1;     % Downward FlowMod step-down hysteresis [pkts]

    % OpenFlow & Sender Mode parameters
    cfg.sdn = struct();
    cfg.sdn.W_bits          = 32;
    cfg.sdn.Lambda_base_32  = uint64(hex2dec('0AFE0100'));
    cfg.sdn.Lambda_base_16  = uint64(49152);
    cfg.sdn.chi_rw          = 0;
    cfg.sdn.L_oh_wire       = (14 + 4 + 20 + 8) * 8;
    cfg.sdn.C_tcam          = 2000;
    cfg.sdn.r_ctrl_base     = 12;
    cfg.sdn.r_uc_base       = 20;

    % v2 Sender Mode additions
    cfg.sdn.chi_tx_cap      = 0;     % 0 = Mode 0 (Black-Box), 1 = Mode 1 (SDN-Signalled)
    cfg.sdn.k_head          = 0;     % Mode 1 headroom layers >= 0

    cfg.topo = build_default_wired_topology();

    % Symbolic IEEE 802.11a/n 5 GHz PHY & MAC timings
    cfg.wifi = struct();
    cfg.wifi.sigma          = 9e-6;
    cfg.wifi.tau_SIFS       = 16e-6;
    cfg.wifi.tau_PIFS       = 25e-6;
    cfg.wifi.tau_DIFS       = 34e-6;
    cfg.wifi.A_ac_mc        = 1;
    cfg.wifi.tau_ext        = 0.0;

    cfg.wifi.tau_pre_leg    = 20e-6;
    cfg.wifi.tau_pre_HT     = 36e-6;
    cfg.wifi.tau_sym        = 4e-6;
    cfg.wifi.S_srv          = 16;
    cfg.wifi.S_tail         = 6;

    cfg.wifi.L_oh_app       = 0;
    cfg.wifi.L_oh_l3l4_udp  = (20 + 8) * 8;
    cfg.wifi.L_oh_l3l4_tcp  = (20 + 20) * 8;
    cfg.wifi.L_oh_mac_nonqos= (24 + 8 + 4) * 8;
    cfg.wifi.L_oh_mac_qos   = (26 + 8 + 4) * 8;
    cfg.wifi.L_delim        = 32;
    cfg.wifi.L_align        = 32;

    cfg.wifi.L_bcn          = 220 * 8;
    cfg.wifi.R_bcn          = 6e6;
    cfg.wifi.I_b            = 100 * 1024e-6;
    cfg.wifi.L_RTS          = 20 * 8;
    cfg.wifi.L_CTS          = 14 * 8;
    cfg.wifi.L_ACK          = 14 * 8;
    cfg.wifi.L_BA           = 32 * 8;
    cfg.wifi.R_ctrl         = 24e6;

    cfg.wifi.psi_mc         = 'HT';
    cfg.wifi.mac_type_mc    = 'qos';
    cfg.wifi.R_phy_mc       = 19.5e6;
    cfg.wifi.mc_mac_mode    = 'ModeA';
    cfg.wifi.wmm_mode       = 'AC_VI'; % 'AC_VI' (AIFSN=2, CW_min=7, TXOP=3.008ms) or 'AC_BE'
    cfg.wifi.txop_mc        = 3.008e-3;
    cfg.wifi.A_ac_mc        = 2;
    cfg.wifi.N_burst        = 4;
    cfg.wifi.CW_min_mc      = 7;

    cfg.wifi.psi_uc         = 'HT';
    cfg.wifi.R_phy_uc       = 58.5e6;
    cfg.wifi.B_ampdu        = 11;
    cfg.wifi.S_uc           = 1470 * 8;
    cfg.wifi.chi_RTS        = 1;
    cfg.wifi.chi_BA         = 1;
    cfg.wifi.N_retry        = 5;
    cfg.wifi.CW_min         = 15;
    cfg.wifi.CW_max         = 1023;
    cfg.wifi.e_ctrl_clean   = 0.0;
    cfg.wifi.e_ctrl_int     = 0.25;
    cfg.wifi.e_uc_clean     = 0.001;
    cfg.wifi.e_uc_int       = 0.85;

    cfg.int = struct();
    cfg.int.d_int           = 0.25;
    cfg.int.T_cyc           = 10e-3;
    cfg.int.chi_CCA         = 1;
    cfg.int.p_mc_clean      = 0.005;
    cfg.int.p_mc_int        = 0.85;

    cfg.sim = struct();
    cfg.sim.S_flows         = 4;
    cfg.sim.U_per_ap        = 40;
    cfg.sim.N_cs_aps        = 2;
    cfg.sim.N_mc_aps_cs     = 1;
    cfg.sim.outlier_frac    = 0.05;
    cfg.sim.rng_seed        = 202612;

    % Two-Tier Controlled + Standardized 3D Enterprise spatial/channel profile
    cfg.spatial = build_default_spatial_config('enterprise_3d');

    if ~isempty(varargin)
        cfg = apply_user_overrides(cfg, varargin{:});
    end

    cfg = refresh_derived_parameters(cfg);
end

function archetypes = build_workload_archetypes()
    a1 = struct('name', '1. Industrial Digital-Twin / State Sync', ...
        'T_w', 0.050, 'K_pkt', 20,  'G_src', 2, 'G_fec', 4, 'S_sym', 1024, ...
        'eps_blk', 1e-4, 'gamma', 0.98, 'T_fb', 2.0,  'schema_key', 'compact_udp');

    a2 = struct('name', '2. Edge AI Model / Firmware Carousel', ...
        'T_w', 0.500, 'K_pkt', 100, 'G_src', 8, 'G_fec', 8, 'S_sym', 1408, ...
        'eps_blk', 1e-4, 'gamma', 0.95, 'T_fb', 10.0, 'schema_key', 'consolidated');

    a3 = struct('name', '3. Vehicular / Robotics Map-Tile Feed', ...
        'T_w', 0.100, 'K_pkt', 25,  'G_src', 5, 'G_fec', 5, 'S_sym', 1600, ...
        'eps_blk', 1e-3, 'gamma', 0.90, 'T_fb', 5.0,  'schema_key', 'mobility_burst');

    a4 = struct('name', '4. Real-Time Packetised Media over UDP', ...
        'T_w', 0.200, 'K_pkt', 35,  'G_src', 7, 'G_fec', 7, 'S_sym', 1504, ...
        'eps_blk', 1e-3, 'gamma', 0.95, 'T_fb', 10.0, 'schema_key', 'extended');

    archetypes = [a1, a2, a3, a4];
end

function schemas = build_feedback_schemas()
    schemas = struct();

    s1 = struct();
    s1.label        = 'Compact Binary UDP (160 b @ S=1)';
    s1.S_fb_base    = 96;
    s1.S_fb_id      = 16;
    s1.S_fb_ext     = 0;
    s1.node_modules = struct('snr', [1, 16], 'rssi', [0, 16], 'queue', [0, 16], 'velocity', [0, 32]);
    s1.flow_modules = struct('pre_fec', [1, 16], 'post_fec', [1, 16], 'win_range', [0, 32], 'burst_len', [0, 32]);
    schemas.compact_udp = s1;

    s2 = s1;
    s2.label        = 'Consolidated Multi-Flow UDP (320 b @ S=4)';
    s2.node_modules.rssi = [1, 16];
    schemas.consolidated = s2;

    s3 = struct();
    s3.label        = 'Mobility + Burst Telemetry (448 b @ S=2)';
    s3.S_fb_base    = 128;
    s3.S_fb_id      = 16;
    s3.S_fb_ext     = 32;
    s3.node_modules = struct('snr', [1, 16], 'rssi', [1, 16], 'queue', [1, 16], 'velocity', [1, 32]);
    s3.flow_modules = struct('pre_fec', [1, 16], 'post_fec', [1, 16], 'win_range', [1, 24], 'burst_len', [1, 32]);
    schemas.mobility_burst = s3;

    s4 = struct();
    s4.label        = 'Extended Verbose Schema (2200 b @ S=1)';
    s4.S_fb_base    = 1200;
    s4.S_fb_id      = 128;
    s4.S_fb_ext     = 360;
    s4.node_modules = struct('snr', [1, 64], 'rssi', [1, 64], 'queue', [1, 64], 'velocity', [1, 64]);
    s4.flow_modules = struct('pre_fec', [1, 64], 'post_fec', [1, 64], 'win_range', [1, 64], 'burst_len', [1, 64]);
    schemas.extended = s4;
end

function topo = build_default_wired_topology()
    topo = struct();
    topo.num_switches = 7;
    topo.edges = [
        1, 2, 1.0, 1e9, 1;
        1, 3, 1.0, 1e9, 1;
        2, 4, 1.0, 1e9, 1;
        2, 5, 1.0, 1e9, 1;
        3, 6, 1.0, 1e9, 1;
        3, 7, 1.0, 1e9, 1;
        2, 3, 1.5, 1e9, 0;
        3, 2, 1.5, 1e9, 0;
        4, 5, 1.5, 1e9, 0;
        6, 7, 1.5, 1e9, 0
    ];
    topo.v_src = 1;
    topo.ap_egress_switch = [4, 5, 6, 7];
    topo.ap_egress_port   = [1, 1, 1, 1];
end

function cfg = apply_user_overrides(cfg, varargin)
    if mod(numel(varargin), 2) ~= 0
        error('default_system_config_v2:InvalidArgs', ...
            'Arguments must be provided as Name, Value pairs.');
    end
    for idx = 1:2:numel(varargin)
        key = char(varargin{idx});
        val = varargin{idx + 1};
        switch lower(key)
            case 'archetypeindex'
                arch = cfg.archetypes(val);
                cfg.flow.name    = arch.name;
                cfg.flow.T_w     = arch.T_w;
                cfg.flow.K_pkt   = arch.K_pkt;
                cfg.flow.G_src   = arch.G_src;
                cfg.flow.G_fec   = arch.G_fec;
                cfg.flow.S_sym   = arch.S_sym;
                cfg.flow.eps_blk = arch.eps_blk;
                cfg.flow.gamma   = arch.gamma;
                cfg.fb           = merge_fb_schema(cfg.fb, cfg.feedback_schemas.(arch.schema_key));
                cfg.fb.T_fb      = arch.T_fb;
            case 'feedbackschema'
                cfg.fb = merge_fb_schema(cfg.fb, cfg.feedback_schemas.(char(val)));
            case 'feedbackperiod_s'
                cfg.fb.T_fb = double(val);
            case 'feedbacksampleprob'
                cfg.fb.pi_fb = double(val);
            case 'symbolsize_bits'
                cfg.flow.S_sym = double(val);
            case 'sourcesymbolsperpkt'
                cfg.flow.G_src = double(val);
            case 'repairsymbolsperpkt'
                cfg.flow.G_fec = double(val);
            case 'sourcepktsperblock'
                cfg.flow.K_pkt = double(val);
            case 'blockwindow_s'
                cfg.flow.T_w = double(val);
            case 'targetblockfailrate'
                cfg.flow.eps_blk = double(val);
            case 'coveragequantile'
                cfg.flow.gamma = double(val);
            case 'numflows'
                cfg.sim.S_flows = double(val);
            case 'numuesperap'
                cfg.sim.U_per_ap = double(val);
            case 'interferencedutycycle'
                cfg.int.d_int = double(val);
            case 'interferencecycle_s'
                cfg.int.T_cyc = double(val);
            case 'ccamode'
                cfg.int.chi_CCA = double(val);
            case 'multicastmacmode'
                cfg.wifi.mc_mac_mode = char(val);
            case 'openflowmaskwidth'
                cfg.sdn.W_bits = double(val);
            case 'unicastampdusubframes'
                cfg.wifi.B_ampdu = double(val);
            case 'unicastpayload_bytes'
                cfg.wifi.S_uc = double(val) * 8;
            % Version 2 Name-Value overrides
            case 'beta_dec'
                cfg.ctrl.beta_dec = double(val);
            case 'delta_l_cp'
                cfg.ctrl.Delta_l_cp = double(val);
            case 'm_hold'
                cfg.ctrl.M_hold = double(val);
            case 'delta_r_surp'
                cfg.ctrl.Delta_r_surp = double(val);
            case 'mu_guard_d'
                cfg.ctrl.mu_guard_D = double(val);
            case 'rho_uc_min_d'
                cfg.ctrl.rho_uc_min_D = double(val);
            case 'rho_max_d'
                cfg.ctrl.rho_max_D = double(val);
            case 'tau_nb_s'
                cfg.ctrl.tau_nb_s = double(val);
            case 'delta_t'
                cfg.ctrl.Delta_t = double(val);
            case 'useselfscaling'
                cfg.ctrl.use_self_scaling = logical(val);
            case 'eta_up'
                cfg.ctrl.eta_up = double(val);
            case 'z_fa'
                cfg.ctrl.z_fa = double(val);
            case 'delta_l_min'
                cfg.ctrl.Delta_l_min = double(val);
            case 'z_surp'
                cfg.ctrl.z_surp = double(val);
            case 't_hold_s'
                cfg.ctrl.T_hold_s = double(val);
            case 't_90_s'
                cfg.ctrl.T_90_s = double(val);
            case 's_fb_hb_bits'
                cfg.fb.S_fb_hb_bits = double(val);
            case 't_fb_max'
                cfg.fb.T_fb_max = double(val);
            case 't_fb_min'
                cfg.fb.T_fb_min = double(val);
            case 'delta_l_trig'
                cfg.fb.Delta_l_trig = double(val);
            case 'k_target_fb'
                cfg.fb.K_target_fb = double(val);
            case 'tau_dith_max'
                cfg.fb.tau_dith_max = double(val);
            case 'delta_t_min'
                cfg.fb.Delta_t_min = double(val);
            case 'chi_tx_cap'
                cfg.sdn.chi_tx_cap = double(val);
            case 'k_head'
                cfg.sdn.k_head = double(val);
            case 'channelprofile'
                prof = lower(char(val));
                if ~ismember(prof, {'enterprise_3d', 'controlled_clean'})
                    error('default_system_config_v2:InvalidChannelProfile', ...
                        'ChannelProfile must be ''enterprise_3d'' or ''controlled_clean''.');
                end
                cfg.spatial.channel_profile = prof;
            case 't_half_ewma_s'
                cfg.ctrl.T_half_ewma_s = double(val);
            case {'usewilksquantile', 'use_wilks_quantile'}
                cfg.ctrl.use_wilks_quantile = logical(val);
            case 'delta_sub_conf'
                cfg.ctrl.delta_sub_conf = double(val);
            case {'useburstranking', 'use_burst_ranking'}
                cfg.ctrl.use_burst_ranking = logical(val);
            case {'useharrelldavis', 'use_harrell_davis'}
                cfg.ctrl.use_harrell_davis = logical(val);
            case {'downwardhystpkts', 'downward_hyst_pkts'}
                cfg.ctrl.downward_hyst_pkts = max(0, round(double(val)));
            case {'causalinterleavedpacing', 'causal_interleaved_pacing'}
                cfg.flow.causal_interleaved_pacing = logical(val);
            case {'wmmmode', 'wmm_mode'}
                wm = upper(char(val));
                if ~ismember(wm, {'AC_VI', 'AC_BE'})
                    error('default_system_config_v2:InvalidWmmMode', ...
                        'wmm_mode must be ''AC_VI'' or ''AC_BE''.');
                end
                cfg.wifi.wmm_mode = wm;
            case 'igmp_gmi_legacy_s'
                cfg.fb.igmp_gmi_legacy_s = double(val);
            case {'l_max', 'numlayers'}
                L_req = max(1, round(double(val)));
                cfg.flow.layer_sizes = make_log_spaced_layers(cfg.flow.R_max, L_req);
            otherwise
                error('default_system_config_v2:UnknownParameter', ...
                    'Unknown parameter "%s".', key);
        end
    end
end

function fb_out = merge_fb_schema(fb_old, schema_new)
    fb_out = fb_old;
    fn = fieldnames(schema_new);
    for k = 1:numel(fn)
        fb_out.(fn{k}) = schema_new.(fn{k});
    end
end

function cfg = refresh_derived_parameters(cfg)
    cfg.flow.S_src      = cfg.flow.G_src * cfg.flow.S_sym + cfg.flow.S_hdr_src;
    cfg.flow.S_fec      = cfg.flow.G_fec * cfg.flow.S_sym + cfg.flow.S_hdr_fec;
    cfg.flow.K_sym      = cfg.flow.G_src * cfg.flow.K_pkt;
    cfg.flow.R_src_bps  = (cfg.flow.K_pkt * cfg.flow.G_src * cfg.flow.S_sym) / cfg.flow.T_w;
    cfg.flow.L_max      = numel(cfg.flow.layer_sizes);
    if sum(cfg.flow.layer_sizes) ~= cfg.flow.R_max
        cfg.flow.layer_sizes = ones(1, cfg.flow.R_max);
        cfg.flow.L_max       = cfg.flow.R_max;
    end
    cfg.flow.C_layers   = [0, cumsum(cfg.flow.layer_sizes)];

    cfg.fb.f_fb         = 1.0 / cfg.fb.T_fb;
    if strcmpi(cfg.wifi.wmm_mode, 'AC_VI')
        cfg.wifi.A_ac_mc   = 2;
        cfg.wifi.CW_min_mc = 7;
        cfg.wifi.txop_mc   = 3.008e-3;
    else
        cfg.wifi.A_ac_mc   = 3;
        cfg.wifi.CW_min_mc = 15;
        cfg.wifi.txop_mc   = 0.0;
    end
    cfg.wifi.tau_AIFS_mc= cfg.wifi.tau_SIFS + cfg.wifi.A_ac_mc * cfg.wifi.sigma;

    d = cfg.int.d_int;
    cfg.int.T_on        = d * cfg.int.T_cyc;
    cfg.int.T_off       = max(1e-9, (1.0 - d) * cfg.int.T_cyc);
    if d > 0
        cfg.int.lambda_on = 1.0 / cfg.int.T_off;
        cfg.int.mu_off    = 1.0 / cfg.int.T_on;
        cfg.int.nu        = cfg.int.lambda_on + cfg.int.mu_off;
    else
        cfg.int.lambda_on = 0.0;
        cfg.int.mu_off    = Inf;
        cfg.int.nu        = Inf;
    end

    ss = derive_self_scaling_laws(cfg.flow, cfg.ctrl);
    cfg.ctrl.kappa_conf_star   = ss.kappa_conf_star;
    cfg.ctrl.M_hold_star       = ss.M_hold;
    cfg.ctrl.beta_dec_star     = ss.beta_dec;
    cfg.ctrl.Delta_l_cp_fn     = ss.Delta_l_cp_star;
    cfg.ctrl.Delta_r_surp_fn   = ss.Delta_r_surp_star;
    if cfg.ctrl.use_self_scaling
        cfg.ctrl.kappa_conf = ss.kappa_conf_star;
        cfg.ctrl.M_hold     = ss.M_hold;
        cfg.ctrl.beta_dec   = ss.beta_dec;
    end
end

function ss = derive_self_scaling_laws(flow, ctrl)
    %DERIVE_SELF_SCALING_LAWS Scale-invariant conformal laws from (flow, ctrl).
    N_samp = max(1, flow.K_pkt * max(1, round(ctrl.Delta_t / flow.T_w)));
    ss = struct();
    ss.kappa_conf_star = ctrl.eta_up * flow.eps_blk * max(1.0, flow.R_max);
    if isinf(ctrl.T_hold_s)
        ss.M_hold = Inf;
    else
        ss.M_hold = max(1, round(ctrl.T_hold_s / max(1e-6, ctrl.Delta_t)));
    end
    if isinf(ctrl.T_90_s)
        ss.beta_dec = 0.0;
    else
        ss.beta_dec = 1.0 - 0.10 ^ (ctrl.Delta_t / max(ctrl.Delta_t, ctrl.T_90_s));
    end
    ss.Delta_l_cp_star = @(l_peak) max(ctrl.Delta_l_min, ...
        ctrl.z_fa * sqrt(max(0.0, l_peak .* (1.0 - l_peak)) ./ N_samp));
    ss.Delta_r_surp_star = @(l_q, k) ctrl.z_surp * sqrt( ...
        max(0.0, l_q .* (1.0 - l_q)) .* (flow.K_pkt * (flow.G_src^2) + max(0, k) * (flow.G_fec^2)));
end

function sp = build_default_spatial_config(channel_profile)
    %BUILD_DEFAULT_SPATIAL_CONFIG Standardized 3D InH-MixedOffice + ITU-R P.1238 + 3D GM config.
    sp = struct();
    sp.channel_profile   = lower(char(channel_profile));
    sp.f_c_GHz           = 5.28;
    sp.R_cell_m          = 18.0;
    sp.z_ap_local_m      = 3.0;
    sp.z_ue_min_m        = 0.8;
    sp.z_ue_max_m        = 1.8;
    sp.floor_height_m    = 3.5;
    sp.num_floors        = 2;

    % 2x2 Two-Floor Enterprise Wing: columns [x_m, y_m, z_m, floor_idx]
    sp.ap_positions_3d   = [ ...
        17.5, 15.0, 3.0, 1; ...
        52.5, 15.0, 3.0, 1; ...
        17.5, 15.0, 6.5, 2; ...
        52.5, 15.0, 6.5, 2];

    % 3GPP TR 38.901 InH-MixedOffice coefficients
    sp.office_type       = 'mixed';
    sp.pl_los            = [32.4, 17.3, 20.0];
    sp.pl_nlos           = [17.3, 38.3, 24.9];
    sp.sigma_sf_los_dB   = 3.0;
    sp.sigma_sf_nlos_dB  = 8.03;
    sp.d_corr_los_m      = 10.0;
    sp.d_corr_nlos_m     = 6.0;

    % ITU-R P.1238 office slab penetration loss
    sp.L_floor_base_dB   = 15.0;
    sp.L_floor_slope_dB  = 4.0;

    % Nakagami-m multipath & 5 GHz link budget
    sp.nakagami_m_los    = 3.0;
    sp.nakagami_m_nlos   = 1.0;
    sp.P_tx_dBm          = 18.0;
    sp.noise_floor_dBm   = -94.0;
    sp.P_int_dBm         = -72.0;
    sp.snr_thresh_mc_dB  = 9.5;
    sp.snr_steepness_dB  = 1.6;

    % 3D Gauss-Markov mobility parameters
    sp.gm_alpha          = 0.85;
    sp.gm_dt_s           = 0.5;
    sp.gm_v_range_mps    = [0.8, 1.5];
    sp.gm_sigma_v        = 0.25;
    sp.gm_sigma_dir_rad  = 0.35;
    sp.gm_sigma_pitch_rad= 0.04;
end
