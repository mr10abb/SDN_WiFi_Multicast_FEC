function cfg = default_system_config_v3(varargin)
%DEFAULT_SYSTEM_CONFIG_V3 Version 3 parameterised configuration struct (C_cal = 0).
%
%   cfg = DEFAULT_SYSTEM_CONFIG_V3(varargin) extends default_system_config_v2
%   with Version 3 multi-codec AL-FEC taxonomy (RS_256, RQ, LDPC, XOR_2D),
%   CPU decode complexity constants, 4-service UDP taxonomy, dual-dimension
%   small-packet coalescing, and live EWMA traffic-monitored codec switching.
%
%   Setting static codec='RQ' and enable_coalescing=false (eta_coal=1)
%   recovers Version 2 identically.
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    if mod(numel(varargin), 2) ~= 0
        error('default_system_config_v3:InvalidArgs', ...
            'Arguments must be provided as Name, Value pairs.');
    end

    % Partition v2 vs v3 Name-Value overrides cleanly
    v2_args = {};
    v3_args = {};
    v3_keys = {'codecmode', 'codec_id', 'admincodecpolicy', 'serviceindex', 'enablecoalescing', ...
        'l_mtu_b', 'm_max_pack', 'enableliveswitching', 'alpha_ewma_traffic', ...
        'delta_k_hyst_codec', 'r_ref_field', 'c_inv_rs', 'c_setup_rq', ...
        'ldpc_c1', 'ldpc_c2', 'eta_coal'};
    for idx = 1:2:numel(varargin)
        k = lower(char(varargin{idx}));
        if ismember(k, v3_keys)
            v3_args = [v3_args, varargin(idx:idx + 1)]; %#ok<AGROW>
        else
            v2_args = [v2_args, varargin(idx:idx + 1)]; %#ok<AGROW>
        end
    end

    cfg = default_system_config_v2(v2_args{:});
    cfg.version = 3;

    % 1. Four-Codec AL-FEC Taxonomy (RS_256, RQ, LDPC, XOR_2D)
    cfg.codec = struct();
    cfg.codec.taxonomy      = {'RS_256', 'RQ', 'LDPC', 'XOR_2D'};
    cfg.codec.active_codec  = 'RQ';
    cfg.codec.codec_id      = 1;        % 0=RS_256, 1=RQ, 2=LDPC, 3=XOR_2D
    cfg.codec.N_max_rs      = 255;      % GF(2^8) field ceiling
    cfg.codec.K_max_rq      = 56403;    % RFC 6330 maximum source symbols per block
    cfg.codec.rq_p0_floor   = 0.85;     % Eq. (P_fail^RQ) constant
    cfg.codec.rq_decay_base = 0.567;    % Eq. (P_fail^RQ) exponential decay base
    cfg.codec.ldpc_c1       = 0.32;     % Finite-length peeling K^-1/2 term
    cfg.codec.ldpc_c2       = 0.06;     % Finite-length peeling asymptotic floor
    cfg.codec.xor2d_min_dim = 2;

    % 2. Per-Block CPU Decode Complexity Constants (Eq. T_dec^(c))
    cfg.cpu = struct();
    cfg.cpu.c_inv_rs       = 35.0;      % GF(2^8) matrix inversion factor
    cfg.cpu.c_gf_rs        = 0.06;      % GF(2^8) symbol multiply-XOR factor
    cfg.cpu.c_setup_rq     = 1.8e5;     % RFC 6330 inactivation matrix setup [cycles]
    cfg.cpu.c_lin_rq       = 0.45;      % RQ linear XOR pass factor
    cfg.cpu.c_inact_rq     = 4.0;       % RQ quadratic inactivation factor
    cfg.cpu.c_xor_ldpc     = 0.08;      % Binary LDPC XOR cost per bit-edge
    cfg.cpu.d_bar_deg_ldpc = 4.5;       % Mean LDPC variable/check degree
    cfg.cpu.c_xor_2d       = 0.12;      % 2D row/col XOR cost per bit
    cfg.cpu.T_cpu_norm_cyc = 1.0e6;     % Reference cycle normalization for composite cost

    % 3. Heterogeneous 4-Service UDP Taxonomy
    cfg.services = build_v3_service_taxonomy();

    % 4. Dual-Dimension Small-Packet Coalescing Parameters
    cfg.coal = struct();
    cfg.coal.enable_coalescing      = false; % Default false (eta_coal=1) for v2 compatibility
    cfg.coal.L_mtu_B                = 1400;
    cfg.coal.m_max_pack             = 12;
    cfg.coal.eta_coal               = 1;
    cfg.coal.L_hdr_mac_ip_udp_bits  = (30 + 8 + 20 + 8) * 8; % 66 B = 528 bits

    % 5. Live Traffic-Monitored Codec & Coalescing Switching (2-bit codec_id)
    cfg.live = struct();
    cfg.live.admin_codec_policy    = 'AUTO';
    cfg.live.enable_live_switching = true;
    cfg.live.alpha_ewma            = 0.35;
    cfg.live.Delta_K_hyst_codec    = 20.0;
    cfg.live.R_ref_field           = 25;
    cfg.live.l_ref_cpu             = 0.08;
    cfg.live.L_sym_ref_bits        = 1024;

    % Apply v3 Name-Value overrides
    admin_policy_explicit = false;
    for idx = 1:2:numel(v3_args)
        key = lower(char(v3_args{idx}));
        val = v3_args{idx + 1};
        switch key
            case 'codecmode'
                cm = char(val);
                map_id = find(strcmpi(cfg.codec.taxonomy, cm), 1, 'first');
                if isempty(map_id)
                    error('default_system_config_v3:InvalidCodec', ...
                        'CodecMode must be one of RS_256, RQ, LDPC, XOR_2D.');
                end
                cfg.codec.active_codec = cfg.codec.taxonomy{map_id};
                cfg.codec.codec_id     = map_id - 1;
            case 'codec_id'
                cid = round(double(val));
                if cid < 0 || cid > 3
                    error('default_system_config_v3:InvalidCodecId', 'codec_id must be in 0..3.');
                end
                cfg.codec.codec_id     = cid;
                cfg.codec.active_codec = cfg.codec.taxonomy{cid + 1};
            case 'admincodecpolicy'
                admin_policy_explicit = true;
                pol = upper(strtrim(char(val)));
                switch pol
                    case 'AUTO'
                        cfg.live.admin_codec_policy    = 'AUTO';
                        cfg.live.enable_live_switching = true;
                    case 'HARD_RS_256'
                        cfg.live.admin_codec_policy    = 'HARD_RS_256';
                        cfg.live.enable_live_switching = false;
                        cfg.codec.active_codec         = 'RS_256';
                        cfg.codec.codec_id             = 0;
                    case 'HARD_RQ'
                        cfg.live.admin_codec_policy    = 'HARD_RQ';
                        cfg.live.enable_live_switching = false;
                        cfg.codec.active_codec         = 'RQ';
                        cfg.codec.codec_id             = 1;
                    otherwise
                        error('default_system_config_v3:InvalidAdminCodecPolicy', ...
                            'AdminCodecPolicy must be AUTO, HARD_RS_256, or HARD_RQ.');
                end
            case 'serviceindex'
                svc = cfg.services(round(double(val)));
                cfg.flow.name          = svc.name;
                cfg.flow.eps_blk       = svc.eps_blk;
                cfg.flow.gamma         = svc.gamma;
                cfg.flow.S_sym         = svc.L_app_B * 8;
                cfg.flow.T_w           = svc.D_max_s;
                cfg.flow.K_pkt         = max(1, round(svc.lambda_pkt_hz * svc.D_max_s));
                cfg.flow.G_src         = 1;
                cfg.flow.G_fec         = 1;
                cfg.flow.S_src         = cfg.flow.G_src * cfg.flow.S_sym + cfg.flow.S_hdr_src;
                cfg.flow.S_fec         = cfg.flow.G_fec * cfg.flow.S_sym + cfg.flow.S_hdr_fec;
                cfg.flow.K_sym         = cfg.flow.G_src * cfg.flow.K_pkt;
                cfg.flow.R_src_bps     = (cfg.flow.K_pkt * cfg.flow.G_src * cfg.flow.S_sym) / cfg.flow.T_w;
            case 'enablecoalescing'
                cfg.coal.enable_coalescing = logical(val);
            case 'l_mtu_b'
                cfg.coal.L_mtu_B = double(val);
            case 'm_max_pack'
                cfg.coal.m_max_pack = max(1, round(double(val)));
            case 'eta_coal'
                cfg.coal.eta_coal = max(1, round(double(val)));
            case 'enableliveswitching'
                cfg.live.enable_live_switching = logical(val);
            case 'alpha_ewma_traffic'
                cfg.live.alpha_ewma = double(val);
            case 'delta_k_hyst_codec'
                cfg.live.Delta_K_hyst_codec = double(val);
            case 'r_ref_field'
                cfg.live.R_ref_field = double(val);
            case 'c_inv_rs'
                cfg.cpu.c_inv_rs = double(val);
            case 'c_setup_rq'
                cfg.cpu.c_setup_rq = double(val);
            case 'ldpc_c1'
                cfg.codec.ldpc_c1 = double(val);
            case 'ldpc_c2'
                cfg.codec.ldpc_c2 = double(val);
        end
    end

    if admin_policy_explicit
        if strcmp(cfg.live.admin_codec_policy, 'HARD_RS_256')
            cfg.live.enable_live_switching = false;
            cfg.codec.active_codec         = 'RS_256';
            cfg.codec.codec_id             = 0;
        elseif strcmp(cfg.live.admin_codec_policy, 'HARD_RQ')
            cfg.live.enable_live_switching = false;
            cfg.codec.active_codec         = 'RQ';
            cfg.codec.codec_id             = 1;
        end
    elseif ~cfg.live.enable_live_switching
        if cfg.codec.codec_id == 0
            cfg.live.admin_codec_policy = 'HARD_RS_256';
        else
            cfg.live.admin_codec_policy = 'HARD_RQ';
        end
    end

    if cfg.coal.enable_coalescing
        l_app_B = max(1, round(cfg.flow.S_sym / 8));
        cfg.coal.eta_coal = max(1, min(floor(cfg.coal.L_mtu_B / l_app_B), cfg.coal.m_max_pack));
    end
end

function svcs = build_v3_service_taxonomy()
    s1 = struct('id', 1, 'name', 'Digital Twin', ...
        'L_app_B', 128, 'lambda_pkt_hz', 200.0, 'D_max_s', 0.25, ...
        'eps_blk', 1e-3, 'gamma', 0.95);
    s2 = struct('id', 2, 'name', 'V2X LiDAR Map', ...
        'L_app_B', 256, 'lambda_pkt_hz', 160.0, 'D_max_s', 0.20, ...
        'eps_blk', 1e-3, 'gamma', 0.90);
    s3 = struct('id', 3, 'name', 'Live HD Video', ...
        'L_app_B', 1200, 'lambda_pkt_hz', 350.0, 'D_max_s', 0.12, ...
        'eps_blk', 1e-3, 'gamma', 0.95);
    s4 = struct('id', 4, 'name', 'Edge AI/AR Carousel', ...
        'L_app_B', 1400, 'lambda_pkt_hz', 900.0, 'D_max_s', 0.30, ...
        'eps_blk', 1e-4, 'gamma', 0.95);
    svcs = [s1, s2, s3, s4];
end
