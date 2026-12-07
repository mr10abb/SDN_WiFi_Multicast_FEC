function cfg = default_system_config(varargin)
%DEFAULT_SYSTEM_CONFIG Build a 100% parameterised configuration struct for Journal 1.
%
%   cfg = DEFAULT_SYSTEM_CONFIG() returns the default configuration structure
%   for the Wired-SDN + Unmodified Non-SDN IEEE 802.11 Access Point adaptive
%   Application-Layer Forward Error Correction (AL-FEC) mathematical model for
%   ubiquitous multicast UDP applications.
%
%   cfg = DEFAULT_SYSTEM_CONFIG('Name', Value, ...) overrides high-level
%   parameters cleanly using convenient Name-Value pairs so both domain experts
%   and non-experts can experiment with different UDP payload sizes, feedback
%   periods, feedback packet schemas, wireless interference regimes, or number
%   of multicast streams without editing source files.
%
%   -------------------------------------------------------------------------
%   PLAIN-ENGLISH OVERVIEW (FOR NON-EXPERTS)
%   -------------------------------------------------------------------------
%   In standard Wi-Fi networks, multicast UDP packets (one-to-many traffic such
%   as industrial digital-twin updates, firmware/AI-model carousels, robotics
%   map tiles, or live media) are transmitted by the Wi-Fi Access Point (AP)
%   without acknowledgements or retransmissions. To prevent packet loss, senders
%   add extra "repair" packets using Forward Error Correction (FEC, e.g.,
%   RaptorQ). However:
%     - Sending fixed worst-case FEC (e.g., 40% extra packets) everywhere wastes
%       wireless airtime on clean APs and starves regular unicast Wi-Fi users.
%     - Commodity Wi-Fi APs are "non-SDN" Layer-2 bridges that cannot run custom
%       FEC logic themselves.
%
%   Our system keeps the Wi-Fi APs 100% unmodified and instead uses the wired
%   Software-Defined Networking (SDN) switches upstream of the APs to forward
%   only the exact number of cumulative FEC repair layers each AP needs, based
%   on lightweight periodic feedback packets sent by wireless receivers (UEs).
%
%   Every parameter in this struct is symbolic (ZERO hardcoded protocol sizes
%   and ZERO empirical calibration fudge factors: C_cal = 0).
%
%   -------------------------------------------------------------------------
%   SUPPORTED NAME-VALUE OVERRIDES
%   -------------------------------------------------------------------------
%   'ArchetypeIndex'         : 1..4 preset workload from Table II (default: 4)
%   'FeedbackSchema'         : 'compact_udp' | 'consolidated' | 'mobility_burst' | 'extended'
%   'FeedbackPeriod_s'       : UE feedback reporting interval T_fb [s] (default: 10.0)
%   'FeedbackSampleProb'     : Active UE reporting probability pi_fb [0..1] (default: 1.0)
%   'SymbolSize_bits'        : Encoding symbol size S_sym [bits] (default: from archetype)
%   'SourceSymbolsPerPkt'    : Source symbols per UDP packet G_src (default: from archetype)
%   'RepairSymbolsPerPkt'    : Repair symbols per UDP packet G_fec (default: from archetype)
%   'SourcePktsPerBlock'     : Systematic packets per block K_pkt (default: from archetype)
%   'BlockWindow_s'          : Protection block window T_w [s] (default: from archetype)
%   'TargetBlockFailRate'    : Post-FEC block failure SLA eps_blk (default: from archetype)
%   'CoverageQuantile'       : Protected UE spatial quantile gamma (default: from archetype)
%   'NumFlows'               : Number of concurrent multicast UDP flows S (default: 4)
%   'NumUEsPerAP'            : Active wireless UEs per multicast AP (default: 40)
%   'InterferenceDutyCycle'  : Mean active interference duty cycle d_int [0..0.95] (default: 0.25)
%   'InterferenceCycle_s'    : Mean ON+OFF interference cycle T_on+T_off [s] (default: 0.010)
%   'CCAMode'                : 0 = Hidden-node interferer, 1 = Carrier-sensed (default: 1)
%   'MulticastMACMode'       : 'ModeA' (DTIM/TXOP burst) | 'ModeB' (EDCA) (default: 'ModeA')
%   'OpenFlowMaskWidth'      : 32 (strict OF 1.3 IPv4 CIDR) | 16 (L4 port mask) (default: 32)
%   'UnicastAmpduSubframes'  : Unicast A-MPDU aggregation depth B (default: 11)
%   'UnicastPayload_bytes'   : Unicast UDP payload size [bytes] (default: 1470)
%
%   Reference: Hardened Specification `journal1_mathematical_model.tex` (Tables I-II).
%   Toolbox Dependencies: NONE (100% base MATLAB).

    % =========================================================================
    % 1. ZERO-CALIBRATION MANDATE (Section VI-B)
    % =========================================================================
    % Unlike legacy empirical Wi-Fi airtime models that add a tuned offset C_cal,
    % this first-principles formulation locks C_cal = 0 identically.
    cfg = struct();
    cfg.C_cal = 0.0;

    % =========================================================================
    % 2. LIBRARY OF UBIQUITOUS MULTICAST UDP WORKLOAD ARCHETYPES (Table II)
    % =========================================================================
    % Users can select any preset archetype or override any individual parameter.
    cfg.archetypes = build_workload_archetypes();

    % =========================================================================
    % 3. LIBRARY OF MODULAR UE FEEDBACK CONTENT SCHEMAS (Section III-B, Eq. 14-15)
    % =========================================================================
    % Feedback packet size is NOT fixed: node-level and per-flow telemetry fields
    % can be toggled on/off or resized freely via binary indicators chi_fb.
    cfg.feedback_schemas = build_feedback_schemas();

    % =========================================================================
    % 4. DEFAULT ACTIVE MULTICAST FLOW PARAMETERS (Section II-A, Eq. 4-6)
    % =========================================================================
    % Default primary flow uses Archetype 4 (200 ms block, K_pkt = 35, G = 7),
    % while multi-flow experiments also instantiate all 4 archetypes together.
    arch = cfg.archetypes(4);
    cfg.flow = struct();
    cfg.flow.name           = arch.name;
    cfg.flow.T_w            = arch.T_w;            % Block protection window T_{w,i} [s]
    cfg.flow.K_pkt          = arch.K_pkt;          % Source UDP datagrams per block K_{pkt,i}
    cfg.flow.G_src          = arch.G_src;          % Encoding symbols per source UDP packet G_{src,i}
    cfg.flow.G_fec          = arch.G_fec;          % Encoding symbols per repair UDP packet G_{fec,i}
    cfg.flow.S_sym          = arch.S_sym;          % Size of one encoding symbol S_{sym,i} [bits]
    cfg.flow.S_hdr_src      = 32;                  % RFC 6681/6330 FEC Payload ID header on source pkt [bits] (4 B)
    cfg.flow.S_hdr_fec      = 32;                  % RFC 6681/6330 FEC Payload ID header on repair pkt [bits] (4 B)
    cfg.flow.R_max          = 64;                  % Head-end repair packet pool R_{max,i} [packets/block]
    cfg.flow.r_static       = 24;                  % Legacy non-SDN static 40% FEC baseline: ceil(35/(1-0.4))-35 = 24 pkts
    cfg.flow.eps_blk        = arch.eps_blk;        % Target per-UE post-FEC block failure SLA \epsilon_{blk,i}
    cfg.flow.gamma          = arch.gamma;          % Spatial UE cohort coverage quantile \gamma_i (e.g., 0.95 = 95%)
    cfg.flow.kappa_fec      = 1.0;                 % AL-FEC kernel scale \kappa_{fec,i} (1.0 for RFC 6330 RaptorQ)
    cfg.flow.beta_fec       = 2.0;                 % AL-FEC kernel exponent \beta_{fec,i} (2.0 -> 10^{-2(\delta+1)}; Inf -> MDS)
    cfg.flow.theta_split    = 0.01;                % Residual kernel budget split \theta in Proposition 1 (0 < \theta < 1)
    cfg.flow.layer_sizes    = ones(1, 64);         % |\mathcal{B}_{i,n}|: repair packets per layer (unit layering C_i(k) = k)
    cfg.flow.alpha0_beta    = 1.0;                 % Cold-start Beta(\alpha_0, \beta_0) prior pseudo-failures (Eq. 9)
    cfg.flow.beta0_beta     = 9.0;                 % Cold-start Beta(\alpha_0, \beta_0) prior pseudo-successes (Eq. 9)

    % =========================================================================
    % 5. DEFAULT UE FEEDBACK PERIOD, SAMPLING & CONTENT SCHEMA (Section III-B)
    % =========================================================================
    cfg.fb = cfg.feedback_schemas.consolidated;
    cfg.fb.T_fb             = 10.0;                % UE reporting period T_{fb,u} [s] (f_fb = 0.1 Hz)
    cfg.fb.pi_fb            = 1.0;                 % Active UE reporting/sampling probability \pi_{fb,u} \in [0, 1]
    cfg.fb.S_mtu_fb         = 1472 * 8;            % Maximum unfragmented UDP feedback payload S_{mtu,fb} [bits]
    cfg.fb.chi_tcp_fb       = 0;                   % 0 = lightweight UDP feedback, 1 = TCP feedback (+ TCP ACK exchange)
    cfg.fb.L_tcp_ack_app    = 0;                   % TCP pure-ACK application payload (0 bits; L3/L4 TCP+IP = 40 B)
    cfg.fb.R_phy_fb         = 19.5e6;              % Uplink feedback PHY rate [bps] (conservative HT-MCS 2)
    cfg.fb.psi_fb           = 'HT';                % Feedback PHY format ('leg' or 'HT')
    cfg.fb.mac_type_fb      = 'qos';               % Feedback MAC header format ('nonqos' or 'qos')
    cfg.fb.N_retry_fb       = 5;                   % Max MAC retries for unicast uplink feedback frames
    cfg.fb.p_err_fb_clean   = 0.001;               % Clean thermal-noise PER on short uplink feedback frames
    cfg.fb.p_err_fb_int     = 0.70;                % Interfered PER on uplink feedback frames

    % =========================================================================
    % 6. SDN CONTROLLER & CONFORMAL / UTILITY POLICY PARAMETERS (Section III-C)
    % =========================================================================
    cfg.ctrl = struct();
    cfg.ctrl.Delta_t        = 10.0;                % SDN control epoch period \Delta t [s]
    cfg.ctrl.T_win          = 30.0;                % Sliding telemetry lookback window T_{win,i} [s]
    cfg.ctrl.T_stale        = 35.0;                % Stale host eviction timeout T_{stale,i} [s]
    cfg.ctrl.k_min          = 0;                   % Minimum layer floor k_{min,i} \in {0..L_max} (0 = zero floor)
    cfg.ctrl.kappa_conf     = 0.5;                 % Conformal step gain \kappa_{conf,i} [repair pkts per unit norm. error]
    cfg.ctrl.r_trim         = 8;                   % Lower conformal trim limit r_{trim,i} [repair pkts]
    cfg.ctrl.delta_rho      = 1e-4;                % Airtime discretisation quantum \delta_\rho for Policy B MCKP DP
    cfg.ctrl.rho_max_domain = 0.45;                % Contention-domain multicast airtime cap \rho_{max,D} for Policy B
    cfg.ctrl.lambda_air     = 0.20;                % Baseline airtime shadow price \lambda_{air,D}
    cfg.ctrl.xi_hyst        = 0.0;                 % Layer-switching hysteresis weight \xi_i

    % =========================================================================
    % 7. OPENFLOW DATA-PLANE & WIRED CORE TOPOLOGY PARAMETERS (Section IV)
    % =========================================================================
    % W = 32 models strict ONF OpenFlow 1.3 `OFPXMT_OFB_IPV4_SRC` CIDR masks
    % (e.g. 10.254.1.0 = 0x0AFE0100, aligned to 2^7 = 128 for L_max <= 128).
    % W = 16 models extended L4 UDP source-port masks (`NXM_OF_UDP_SRC_W`, e.g. 49152).
    cfg.sdn = struct();
    cfg.sdn.W_bits          = 32;                  % Maskable layer field width W \in {16, 32}
    cfg.sdn.Lambda_base_32  = uint64(hex2dec('0AFE0100')); % 10.254.1.0 (divisible by 256)
    cfg.sdn.Lambda_base_16  = uint64(49152);       % 0xC000 UDP source port (divisible by 16384)
    cfg.sdn.chi_rw          = 0;                   % Egress Set-Field rewrite toggle \chi_{rw,j} \in {0, 1}
    cfg.sdn.L_oh_wire       = (14 + 4 + 20 + 8) * 8; % Ethernet(14B)+FCS(4B)+IPv4(20B)+UDP(8B) = 368 bits
    cfg.sdn.C_tcam          = 2000;                % Switch flow-table / slice rule capacity C_v
    cfg.sdn.r_ctrl_base     = 12;                  % Static baseline control entries r_{v,ctrl} (incl. 224.0.0.0/4->DROP)
    cfg.sdn.r_uc_base       = 20;                  % Active unicast forwarding rules r_{v,uc}

    % Default 7-switch 3-tier wired SDN graph (Core -> Aggregation -> Edge -> 4 APs)
    cfg.topo = build_default_wired_topology();

    % =========================================================================
    % 8. SYMBOLIC IEEE 802.11a/n 5 GHz PHY & MAC TIMINGS (Section V-A, Eq. 22-23)
    % =========================================================================
    cfg.wifi = struct();
    cfg.wifi.sigma          = 9e-6;                % 5 GHz OFDM MAC slot duration \sigma [s] (9 us)
    cfg.wifi.tau_SIFS       = 16e-6;               % Short Interframe Space \tau_{SIFS} [s] (16 us)
    cfg.wifi.tau_PIFS       = 25e-6;               % PIFS = SIFS + \sigma [s] (25 us)
    cfg.wifi.tau_DIFS       = 34e-6;               % DIFS = SIFS + 2\sigma [s] (34 us)
    cfg.wifi.A_ac_mc        = 1;                   % Multicast burst arbitration slots (PIFS -> A_ac = 1; EDCA VO -> 2)
    cfg.wifi.tau_ext        = 0.0;                 % Signal extension \tau_{ext} (0 s in 5 GHz; 6 us in 2.4 GHz)

    % Legacy OFDM ('leg', IEEE 802.11a) and High-Throughput ('HT', IEEE 802.11n HT-Mixed)
    cfg.wifi.tau_pre_leg    = 20e-6;               % Legacy PLCP preamble [s]
    cfg.wifi.tau_pre_HT     = 36e-6;               % HT-Mixed PLCP preamble [s]
    cfg.wifi.tau_sym        = 4e-6;                % OFDM symbol duration (800 ns GI) [s]
    cfg.wifi.S_srv          = 16;                  % PLCP SERVICE field [bits]
    cfg.wifi.S_tail         = 6;                   % Convolutional encoder tail bits [bits] (0 for LDPC)

    % Protocol header overheads [bits]
    cfg.wifi.L_oh_app       = 0;                   % Optional extra app/transport framing [bits]
    cfg.wifi.L_oh_l3l4_udp  = (20 + 8) * 8;        % IPv4 (20 B) + UDP (8 B) = 224 bits
    cfg.wifi.L_oh_l3l4_tcp  = (20 + 20) * 8;       % IPv4 (20 B) + TCP (20 B) = 320 bits
    cfg.wifi.L_oh_mac_nonqos= (24 + 8 + 4) * 8;    % Non-QoS MAC (24 B) + LLC/SNAP (8 B) + FCS (4 B) = 288 bits
    cfg.wifi.L_oh_mac_qos   = (26 + 8 + 4) * 8;    % QoS Data MAC (26 B) + LLC/SNAP (8 B) + FCS (4 B) = 304 bits
    cfg.wifi.L_delim        = 32;                  % A-MPDU MPDU delimiter [bits] (4 B)
    cfg.wifi.L_align        = 32;                  % A-MPDU subframe padding alignment modulus [bits] (4 B)

    % Control & management frame sizes [bits] and PHY rates [bps]
    cfg.wifi.L_bcn          = 220 * 8;             % Beacon PSDU size [bits] (220 B)
    cfg.wifi.R_bcn          = 6e6;                 % Beacon PHY rate [bps] (6 Mbps mandatory basic rate)
    cfg.wifi.I_b            = 100 * 1024e-6;       % Beacon interval I_b = 100 TU = 102.4 ms
    cfg.wifi.L_RTS          = 20 * 8;              % RTS frame length [bits] (160 b)
    cfg.wifi.L_CTS          = 14 * 8;              % CTS frame length [bits] (112 b)
    cfg.wifi.L_ACK          = 14 * 8;              % Legacy ACK frame length [bits] (112 b)
    cfg.wifi.L_BA           = 32 * 8;              % Compressed Block ACK length [bits] (256 b)
    cfg.wifi.R_ctrl         = 24e6;                % Control response PHY rate [bps] (24 Mbps basic rate)

    % Non-SDN AP multicast radio configuration
    cfg.wifi.psi_mc         = 'HT';                % Multicast PPDU format ('HT' 802.11n)
    cfg.wifi.mac_type_mc    = 'qos';               % HT frames carry QoS Data MAC header (304 b)
    cfg.wifi.R_phy_mc       = 19.5e6;              % Fixed groupcast PHY rate [bps] (HT-MCS 2, QPSK 3/4, 20 MHz)
    cfg.wifi.mc_mac_mode    = 'ModeA';             % 'ModeA' (DTIM/TXOP SIFS burst) or 'ModeB' (per-frame EDCA)
    cfg.wifi.N_burst        = 16;                  % Mean frames per DTIM/TXOP burst in Mode A
    cfg.wifi.CW_min_mc      = 7;                   % Multicast EDCA CW_min for Mode B

    % Co-channel saturated unicast competition link parameters (Section V-C)
    cfg.wifi.psi_uc         = 'HT';                % Unicast PPDU format ('HT')
    cfg.wifi.R_phy_uc       = 58.5e6;              % Unicast PHY rate [bps] (HT-MCS 6, 64-QAM 3/4, 20 MHz)
    cfg.wifi.B_ampdu        = 11;                  % Unicast A-MPDU subframe depth B >= 1
    cfg.wifi.S_uc           = 1470 * 8;            % Unicast UDP payload per subframe [bits] (1470 B)
    cfg.wifi.chi_RTS        = 1;                   % 1 = RTS/CTS enabled, 0 = basic access
    cfg.wifi.chi_BA         = 1;                   % 1 = Compressed Block ACK, 0 = legacy ACK (for B=1)
    cfg.wifi.N_retry        = 5;                   % Unicast MAC retry limit (6 total stages: r = 0..5)
    cfg.wifi.CW_min         = 15;                  % Minimum contention window CW_min
    cfg.wifi.CW_max         = 1023;                % Maximum contention window CW_max
    cfg.wifi.e_ctrl_clean   = 0.0;                 % Clean control-frame error probability e_{ctrl}^{(0)}
    cfg.wifi.e_ctrl_int     = 0.25;                % Interfered control-frame error probability e_{ctrl}^{(int)}
    cfg.wifi.e_uc_clean     = 0.001;               % Clean unicast subframe error probability e_{uc}^{(0)}
    cfg.wifi.e_uc_int       = 0.85;                % Interfered unicast subframe error probability e_{uc}^{(int)}

    % =========================================================================
    % 9. 2-STATE CTMC INTERFERENCE & SCENARIO DEFAULTS (Section V-B)
    % =========================================================================
    cfg.int = struct();
    cfg.int.d_int           = 0.25;                % Interference duty cycle d_{int,c} \in [0, 1)
    cfg.int.T_cyc           = 10e-3;               % Mean ON+OFF cycle (\bar{T}_{on} + \bar{T}_{off}) [s]
    cfg.int.chi_CCA         = 1;                   % 1 = Carrier-Sensed deferral, 0 = Hidden-Node interferer
    cfg.int.p_mc_clean      = 0.005;               % Baseline clean multicast thermal PER p_{err,u}^{(0)}
    cfg.int.p_mc_int        = 0.85;                % Baseline interfered multicast PER p_{err,u}^{(int)}

    cfg.sim = struct();
    cfg.sim.S_flows         = 4;                   % Number of concurrent multicast UDP feeds S
    cfg.sim.U_per_ap        = 40;                  % Active wireless UEs on reference AP
    cfg.sim.N_cs_aps        = 2;                   % Total co-channel APs in contention domain |\mathcal{N}_{cs}(j)| (AP1 mc + AP2 uc)
    cfg.sim.N_mc_aps_cs     = 1;                   % Multicast-serving APs in contention domain |\mathcal{N}_{mc}(j)|
    cfg.sim.outlier_frac    = 0.05;                % Fraction of dead-zone outlier UEs (e.g. 5% <= 1 - \gamma)
    cfg.sim.rng_seed        = 202612;              % Deterministic RNG seed for reproducible Monte Carlo checks

    % =========================================================================
    % 10. APPLY OPTIONAL USER NAME-VALUE OVERRIDES
    % =========================================================================
    if ~isempty(varargin)
        cfg = apply_user_overrides(cfg, varargin{:});
    end

    % Recompute derived dependent parameters so cfg is always self-consistent
    cfg = refresh_derived_parameters(cfg);
end

% =============================================================================
% HELPER FUNCTIONS
% =============================================================================
function archetypes = build_workload_archetypes()
    %BUILD_WORKLOAD_ARCHETYPES Instantiate Table II of journal1_mathematical_model.tex.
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
    %BUILD_FEEDBACK_SCHEMAS Modular toggleable feedback schemas (Section III-B, Eq. 14).
    % Each node_modules / flow_modules entry has [chi_toggle (0 or 1), bit_width].
    schemas = struct();

    % 1. Compact Binary UDP Schema: 160 bits (20 B) for 1 subscribed flow
    s1 = struct();
    s1.label        = 'Compact Binary UDP (160 b @ S=1)';
    s1.S_fb_base    = 96;   % 12 B base header (version, UE UUID, AP BSSID hash, seq)
    s1.S_fb_id      = 16;   % 2 B multicast flow identifier
    s1.S_fb_ext     = 0;    % 0 B extension
    s1.node_modules = struct('snr', [1, 16], 'rssi', [0, 16], 'queue', [0, 16], 'velocity', [0, 32]);
    s1.flow_modules = struct('pre_fec', [1, 16], 'post_fec', [1, 16], 'win_range', [0, 32], 'burst_len', [0, 32]);
    schemas.compact_udp = s1;

    % 2. Consolidated Multi-Flow Binary Schema: 320 bits (40 B) when reporting S=4 flows
    s2 = s1;
    s2.label        = 'Consolidated Multi-Flow UDP (320 b @ S=4)';
    s2.node_modules.rssi = [1, 16]; % 96 + 32 + 4*(16+32) = 320 bits at S=4!
    schemas.consolidated = s2;

    % 3. Mobility + Burst Telemetry Schema: 448 bits (56 B) at S=2 flows
    s3 = struct();
    s3.label        = 'Mobility + Burst Telemetry (448 b @ S=2)';
    s3.S_fb_base    = 128;
    s3.S_fb_id      = 16;
    s3.S_fb_ext     = 32;
    s3.node_modules = struct('snr', [1, 16], 'rssi', [1, 16], 'queue', [1, 16], 'velocity', [1, 32]);
    s3.flow_modules = struct('pre_fec', [1, 16], 'post_fec', [1, 16], 'win_range', [1, 24], 'burst_len', [1, 32]);
    schemas.mobility_burst = s3;

    % 4. Extended JSON/REST-like Schema: 2200 bits (275 B) matching legacy high-verbosity telemetry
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
    %BUILD_DEFAULT_WIRED_TOPOLOGY 7-Switch Tiered Wired-SDN Graph feeding 4 Non-SDN APs.
    %
    %   Switch 1 (Core Ingress, head-end connected here)
    %     ├── Switch 2 (Aggregation West)
    %     │     ├── Switch 4 (Edge 1) --> AP 1 (clean lab zone, k = 3)
    %     │     └── Switch 5 (Edge 2) --> AP 2 (moderate interference, k = 11)
    %     └── Switch 3 (Aggregation East)
    %           ├── Switch 6 (Edge 3) --> AP 3 (heavy bursty zone, k = 29)
    %           └── Switch 7 (Edge 4) --> AP 4 (unsubscribed or clean, k = 0 or 5)
    %   Plus cross-links (2->3, 4->5, 6->7) forming a mesh that requires STP in legacy L2!
    topo = struct();
    topo.num_switches = 7;
    % Directed edges [u, v, cost, capacity_bps, in_legacy_stp]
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
    topo.v_src = 1;                  % Head-end ingress switch v_{src}
    topo.ap_egress_switch = [4, 5, 6, 7]; % v_{eg}(j) for APs j = 1..4
    topo.ap_egress_port   = [1, 1, 1, 1]; % p_{eg}(j) switch port per AP
end

function cfg = apply_user_overrides(cfg, varargin)
    %APPLY_USER_OVERRIDES Parse Name-Value overrides cleanly with helpful error messages.
    if mod(numel(varargin), 2) ~= 0
        error('default_system_config:InvalidArgs', ...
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
            otherwise
                error('default_system_config:UnknownParameter', ...
                    'Unknown parameter "%s". Type "help default_system_config" for valid names.', key);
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
    %REFRESH_DERIVED_PARAMETERS Ensure all dependent payload, rate & CTMC fields match Eq. (4)-(5), (24).
    cfg.flow.S_src      = cfg.flow.G_src * cfg.flow.S_sym + cfg.flow.S_hdr_src; % Eq. (4a) [bits]
    cfg.flow.S_fec      = cfg.flow.G_fec * cfg.flow.S_sym + cfg.flow.S_hdr_fec; % Eq. (4b) [bits]
    cfg.flow.K_sym      = cfg.flow.G_src * cfg.flow.K_pkt;                      % Eq. (5b) [symbols]
    cfg.flow.R_src_bps  = (cfg.flow.K_pkt * cfg.flow.G_src * cfg.flow.S_sym) / cfg.flow.T_w;
    cfg.flow.L_max      = numel(cfg.flow.layer_sizes);
    if sum(cfg.flow.layer_sizes) ~= cfg.flow.R_max
        % Default to unit layering 1..R_max if R_max was overridden
        cfg.flow.layer_sizes = ones(1, cfg.flow.R_max);
        cfg.flow.L_max       = cfg.flow.R_max;
    end
    cfg.flow.C_layers   = [0, cumsum(cfg.flow.layer_sizes)]; % C_i(0)=0, C_i(k) for k=1..L_max

    cfg.fb.f_fb         = 1.0 / cfg.fb.T_fb;                 % Reporting frequency [Hz]
    cfg.wifi.tau_AIFS_mc= cfg.wifi.tau_SIFS + cfg.wifi.A_ac_mc * cfg.wifi.sigma;

    % 2-State CTMC rates (\bar{T}_{on}, \bar{T}_{off}, \lambda_{on}, \mu_{off}, \nu)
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
end

