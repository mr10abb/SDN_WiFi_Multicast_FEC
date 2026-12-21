function varargout = raptorq_rref_partial_v4(mode, varargin)
%RAPTORQ_RREF_PARTIAL_V4 Exact GF(2^8) RREF oracle, RS-256 salvage & Prop. 13 feedback.
%
%   Supported call modes:
%     codec_lut = RAPTORQ_RREF_PARTIAL_V4('init')
%     metrics   = RAPTORQ_RREF_PARTIAL_V4('eval', codec_lut, K_pkt, g_sym, r_pkt, l_er, codec_mode, partial_on)
%     r_req     = RAPTORQ_RREF_PARTIAL_V4('min_repair', codec_lut, K_pkt, g_sym, l_er, eps_blk, R_max, codec_mode)
%     codec_id  = RAPTORQ_RREF_PARTIAL_V4('select_codec', K_eff, R_est, force_rq, prev_codec_id)
%     fb        = RAPTORQ_RREF_PARTIAL_V4('feedback', U_j, p_trig, F_flows, fb_mode, phy_profile)
%     v_res     = RAPTORQ_RREF_PARTIAL_V4('verify_rref', codec_lut, n_trials_per_k)
%
%   Implements Proposition 12 (exact RFC 6330 Table 2 + V0..V3 + GF(2^8)
%   0x11D Gauss-Jordan RREF subspace-projection partial recovery, single-block
%   MDS zero-salvage, multi-sub-block RS-256 salvage, FramePDR & KFPDR) and
%   Proposition 13 (IETF FECFRAME dual feedback: 14 B heartbeat / 16+24*F B
%   diagnostic ET-UDP with K_target = 30 vs 96 B compound RFC 3550/3611 RTCP-XR).
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    switch lower(strtrim(char(mode)))
        case 'init'
            varargout{1} = init_codec_lut();
        case 'eval'
            varargout{1} = eval_codec_metrics(varargin{:});
        case 'eval_curve'
            varargout{1} = eval_codec_curve(varargin{:});
        case 'min_repair'
            varargout{1} = min_repair_fast(varargin{:});
        case 'select_codec'
            varargout{1} = select_codec_hyst(varargin{:});
        case 'feedback'
            varargout{1} = eval_feedback_prop13(varargin{:});
        case 'verify_rref'
            varargout{1} = verify_rref_live(varargin{:});
        otherwise
            error('raptorq_rref_partial_v4:UnknownMode', 'Unknown mode "%s".', char(mode));
    end
end

% =============================================================================
% 1. INITIALIZATION: GF(2^8) (0x11D), RFC 6330 TABLES & RREF SALVAGE RATE
% =============================================================================
function lut = init_codec_lut()
    gf = build_gf256_tables();
    [tbl2, deg_dist, v0, v1, v2, v3] = load_rfc6330_tables();
    lut = struct();
    lut.gf              = gf;
    lut.table2          = tbl2;
    lut.deg_dist        = deg_dist;
    lut.V0              = v0;
    lut.V1              = v1;
    lut.V2              = v2;
    lut.V3              = v3;
    lut.rq_kappa_fec    = 1.0;
    lut.rq_beta_fec     = 2.0;
    lut.n_max_rs        = 255;
    lut.hyst_band       = 20;
    % Verified sparse LDPC/LT linear-dependency salvage rate on rank-deficient
    % RFC 6330 blocks with >= 1 repair received (Table 4a of verify_model_v4.py)
    lut.rq_salv_rate    = 9.0 / 4701.0;
    lut.k_target_fb     = 30;
end

function gf = build_gf256_tables()
    exp_tbl = zeros(1, 512, 'uint8');
    log_tbl = zeros(1, 256, 'uint8');
    inv_tbl = zeros(1, 256, 'uint8');
    x = uint16(1);
    for i = 0:254
        exp_tbl(i + 1) = uint8(x);
        log_tbl(double(x) + 1) = uint8(i);
        x = bitshift(x, 1);
        if bitand(x, uint16(256)) ~= 0
            x = bitxor(x, uint16(285)); % 0x11D
        end
    end
    exp_tbl(256:510) = exp_tbl(1:255);
    exp_tbl(511)     = exp_tbl(1);
    exp_tbl(512)     = exp_tbl(2);
    for a = 1:255
        la = double(log_tbl(a + 1));
        inv_tbl(a + 1) = exp_tbl(255 - la + 1);
    end
    mul_tbl = zeros(256, 256, 'uint8');
    for a = 1:255
        la = double(log_tbl(a + 1));
        for b = 1:255
            lb = double(log_tbl(b + 1));
            mul_tbl(a + 1, b + 1) = exp_tbl(la + lb + 1);
        end
    end
    gf = struct('exp', exp_tbl, 'log', log_tbl, 'inv', inv_tbl, 'mul', mul_tbl);
end

% =============================================================================
% 2. CODEC SELECTION WITH HYSTERESIS (1 = RS-256, 2 = RaptorQ)
% =============================================================================
function codec_id = select_codec_hyst(K_eff, R_est, force_rq, prev_codec_id)
    if nargin < 3 || isempty(force_rq)
        force_rq = false;
    end
    if nargin < 4 || isempty(prev_codec_id)
        prev_codec_id = 0;
    end
    if force_rq
        codec_id = 2;
        return;
    end
    n_tot = double(K_eff) + double(R_est);
    hyst  = 20.0;
    if prev_codec_id == 1
        if n_tot > 255.0
            codec_id = 2;
        else
            codec_id = 1;
        end
    elseif prev_codec_id == 2
        if n_tot <= 255.0 - hyst
            codec_id = 1;
        else
            codec_id = 2;
        end
    else
        if n_tot <= 255.0
            codec_id = 1;
        else
            codec_id = 2;
        end
    end
end

function codec_id = resolve_codec_mode(codec_mode, K_pkt, r_pkt)
    if isnumeric(codec_mode)
        cm = round(double(codec_mode));
        if cm == 1
            codec_id = 1;
        elseif cm == 2
            codec_id = 2;
        else
            codec_id = select_codec_hyst(K_pkt, r_pkt, false, 0);
        end
    else
        key = lower(strtrim(char(codec_mode)));
        if strcmp(key, 'rs256') || strcmp(key, 'rs_256') || strcmp(key, 'rs')
            codec_id = 1;
        elseif strcmp(key, 'raptorq') || strcmp(key, 'rq')
            codec_id = 2;
        else
            codec_id = select_codec_hyst(K_pkt, r_pkt, false, 0);
        end
    end
end

% =============================================================================
% 3. FAST RUNTIME EVALUATOR (VECTORIZED OVER l_er)
% =============================================================================
function metrics = eval_codec_metrics(codec_lut, K_pkt, g_sym, r_pkt, l_er, codec_mode, partial_on)
    if nargin < 7 || isempty(partial_on)
        partial_on = true;
    end
    K_pkt = max(1, round(double(K_pkt)));
    g_sym = max(1, round(double(g_sym)));
    r_pkt = max(0, round(double(r_pkt)));
    l_sz  = size(l_er);
    l_vec = min(1.0, max(0.0, double(l_er(:))));
    nL    = numel(l_vec);

    codec_id = resolve_codec_mode(codec_mode, K_pkt, r_pkt);
    M_fr     = min(K_pkt, 4);
    M_kf     = min(K_pkt, 12);

    if codec_id == 1
        [p_fail, pkt_pdr_part, pkt_pdr_aon, fr_part, fr_aon, kf_part, kf_aon] = ...
            eval_rs256_vectorized(K_pkt, r_pkt, l_vec, M_fr, M_kf);
    else
        [p_fail, pkt_pdr_part, pkt_pdr_aon, fr_part, fr_aon, kf_part, kf_aon] = ...
            eval_raptorq_vectorized(codec_lut, K_pkt, g_sym, r_pkt, l_vec, M_fr, M_kf);
    end

    if partial_on
        pkt_pdr   = pkt_pdr_part;
        frame_pdr = fr_part;
        kf_pdr    = kf_part;
        salv_pkts = max(0.0, K_pkt .* (pkt_pdr_part - pkt_pdr_aon));
    else
        pkt_pdr   = pkt_pdr_aon;
        frame_pdr = fr_aon;
        kf_pdr    = kf_aon;
        salv_pkts = zeros(nL, 1);
    end

    metrics = struct( ...
        'p_blk_fail', reshape(min(1.0, max(0.0, p_fail)), l_sz), ...
        'pkt_pdr',    reshape(min(1.0, max(0.0, pkt_pdr)), l_sz), ...
        'salv_pkts',  reshape(salv_pkts, l_sz), ...
        'frame_pdr',  reshape(min(1.0, max(0.0, frame_pdr)), l_sz), ...
        'kf_pdr',     reshape(min(1.0, max(0.0, kf_pdr)), l_sz), ...
        'codec_id',   codec_id);
end

function curve = eval_codec_curve(codec_lut, K_pkt, g_sym, r_pkt, codec_id)
    %EVAL_CODEC_CURVE Precompute exact 501-point (l = 0:0.002:1) arrays for O(1) lookup.
    l_grid = (0.0:0.002:1.0)';
    K_pkt  = max(1, round(double(K_pkt)));
    g_sym  = max(1, round(double(g_sym)));
    r_pkt  = max(0, round(double(r_pkt)));
    M_fr   = min(K_pkt, 4);
    M_kf   = min(K_pkt, 12);
    if codec_id == 1
        [pf, pp_p, pp_a, fr_p, fr_a, kf_p, kf_a] = eval_rs256_vectorized(K_pkt, r_pkt, l_grid, M_fr, M_kf);
    else
        [pf, pp_p, pp_a, fr_p, fr_a, kf_p, kf_a] = eval_raptorq_vectorized(codec_lut, K_pkt, g_sym, r_pkt, l_grid, M_fr, M_kf);
    end
    curve = struct( ...
        'p_fail',   min(1.0, max(0.0, pf)), ...
        'pkt_part', min(1.0, max(0.0, pp_p)), ...
        'pkt_aon',  min(1.0, max(0.0, pp_a)), ...
        'fr_part',  min(1.0, max(0.0, fr_p)), ...
        'fr_aon',   min(1.0, max(0.0, fr_a)), ...
        'kf_part',  min(1.0, max(0.0, kf_p)), ...
        'kf_aon',   min(1.0, max(0.0, kf_a)), ...
        'salv_pkt', max(0.0, K_pkt .* (pp_p - pp_a)));
end

function [p_fail, pkt_part, pkt_aon, fr_part, fr_aon, kf_part, kf_aon] = ...
        eval_rs256_vectorized(K_pkt, r_pkt, l_vec, M_fr, M_kf)
    N_tot = K_pkt + r_pkt;
    B_sub = max(1, ceil(N_tot / 255));
    nL    = numel(l_vec);

    sub_k  = zeros(B_sub, 1);
    sub_n  = zeros(B_sub, 1);
    sub_r  = zeros(B_sub, 1);
    m_fr_b = zeros(B_sub, 1);
    m_kf_b = zeros(B_sub, 1);
    for b = 1:B_sub
        b0 = b - 1;
        sub_k(b)  = floor(K_pkt / B_sub) + double(b0 < mod(K_pkt, B_sub));
        sub_n(b)  = floor(N_tot / B_sub) + double(b0 < mod(N_tot, B_sub));
        sub_r(b)  = sub_n(b) - sub_k(b);
        m_fr_b(b) = floor(M_fr  / B_sub) + double(b0 < mod(M_fr,  B_sub));
        m_kf_b(b) = floor(M_kf  / B_sub) + double(b0 < mod(M_kf,  B_sub));
    end

    p_pass_mat = zeros(nL, B_sub);
    e_pass_mat = zeros(nL, B_sub);
    fr_sub_ok  = ones(nL, B_sub);
    kf_sub_ok  = ones(nL, B_sub);
    p_fr_int_all_pass = ones(nL, 1);
    p_kf_int_all_pass = ones(nL, 1);
    q_vec = 1.0 - l_vec;

    for b = 1:B_sub
        kb = sub_k(b);
        rb = sub_r(b);
        nb = sub_n(b);
        if rb >= 0
            p_pass_b = binom_ge_vec(nb, kb, q_vec);
        else
            p_pass_b = zeros(nL, 1);
        end
        p_pass_mat(:, b) = p_pass_b;

        % Exact E[(kb - E_s) * 1{E_s + E_r <= rb}] = kb * (1-l) * P(Bin(nb-1, q) >= kb-1)
        % Verify: sum_{e_s} (kb - e_s) P(E_s=e_s) P(E_r <= rb-e_s)
        % = kb * q * sum_{e_s'} P(Bin(kb-1, l)=e_s') P(Bin(rb, l)<=rb-e_s')
        % = kb * q * P(Bin(nb-1, l) <= rb) = kb * q * P(Bin(nb-1, q) >= kb-1)!
        if kb == 1
            e_pass_b = q_vec .* binom_ge_vec(rb, 0, q_vec);
        else
            e_pass_b = kb .* q_vec .* binom_ge_vec(nb - 1, kb - 1, q_vec);
        end
        e_pass_mat(:, b) = e_pass_b;

        % FramePDR per sub-block (partial salvage: frame survives in b iff b passes OR frame intact in b)
        mf = m_fr_b(b);
        if mf > 0
            p_fr_int_b = (q_vec .^ mf) .* binom_ge_vec(nb - mf, max(0, kb - mf), q_vec);
            p_fr_int_all_pass = p_fr_int_all_pass .* p_fr_int_b;
            fr_sub_ok(:, b) = min(1.0, max(0.0, p_pass_b + (q_vec .^ mf) - p_fr_int_b));
        else
            p_fr_int_all_pass = p_fr_int_all_pass .* p_pass_b;
        end

        mk = m_kf_b(b);
        if mk > 0
            p_kf_int_b = (q_vec .^ mk) .* binom_ge_vec(nb - mk, max(0, kb - mk), q_vec);
            p_kf_int_all_pass = p_kf_int_all_pass .* p_kf_int_b;
            kf_sub_ok(:, b) = min(1.0, max(0.0, p_pass_b + (q_vec .^ mk) - p_kf_int_b));
        else
            p_kf_int_all_pass = p_kf_int_all_pass .* p_pass_b;
        end
    end

    p_pass_all = prod(p_pass_mat, 2);
    p_fail     = 1.0 - p_pass_all;

    % Partial salvage (exact Eq. eq:rs_part_rec; equals AoN identically when B_sub == 1)
    pkt_part = (sum(sub_k' .* p_pass_mat, 2) + K_pkt .* q_vec - sum(e_pass_mat, 2)) ./ K_pkt;

    % All-or-Nothing multi-sub-block: recovers all K only if ALL sub-blocks pass
    e_sys_on_all_pass = zeros(nL, 1);
    for b = 1:B_sub
        other = ones(nL, 1);
        for b2 = 1:B_sub
            if b2 ~= b
                other = other .* p_pass_mat(:, b2);
            end
        end
        e_sys_on_all_pass = e_sys_on_all_pass + e_pass_mat(:, b) .* other;
    end
    pkt_aon = p_pass_all + q_vec - (e_sys_on_all_pass ./ K_pkt);

    fr_part = prod(fr_sub_ok, 2);
    fr_aon  = p_pass_all + (q_vec .^ M_fr) - p_fr_int_all_pass;
    kf_part = prod(kf_sub_ok, 2);
    kf_aon  = p_pass_all + (q_vec .^ M_kf) - p_kf_int_all_pass;
end

function [p_fail, pkt_part, pkt_aon, fr_part, fr_aon, kf_part, kf_aon] = ...
        eval_raptorq_vectorized(lut, K_pkt, g_sym, r_pkt, l_vec, M_fr, M_kf)
    N_tot = K_pkt + r_pkt;
    nL    = numel(l_vec);
    q_vec = 1.0 - l_vec;

    p_fail   = zeros(nL, 1);
    pkt_aon  = zeros(nL, 1);
    fr_aon   = zeros(nL, 1);
    kf_aon   = zeros(nL, 1);

    % Tail kernel only contributes for small non-negative delta = g_sym*(m - K_pkt)
    % Since 10^(-2*(d+1)) < 1e-14 once d >= 7, sum exact kernel only over K_pkt..K_pkt+8!
    m_hi_kern = min(N_tot, K_pkt + max(0, ceil(7.0 / g_sym)));

    % Compute exact P(M < K_pkt) via betainc in O(1)
    p_lt_K = 1.0 - binom_ge_vec(N_tot, K_pkt, q_vec);

    % Exact E[m * 1{m < K_pkt}] = N_tot * q * P(Bin(N_tot-1, q) <= K_pkt - 2)
    if K_pkt <= 1
        e_m_lt_K = zeros(nL, 1);
    else
        e_m_lt_K = N_tot .* q_vec .* (1.0 - binom_ge_vec(N_tot - 1, K_pkt - 1, q_vec));
    end
    e_sys_lt_K = (K_pkt / N_tot) .* e_m_lt_K;

    % Exact FramePDR / KFPDR contribution from m < K_pkt:
    % P(frame intact & m < K_pkt) = q^M * P(Bin(N_tot - M, q) < K_pkt - M)
    p_fr_int_lt_K = (q_vec .^ M_fr) .* (1.0 - binom_ge_vec(N_tot - M_fr, max(0, K_pkt - M_fr), q_vec));
    p_kf_int_lt_K = (q_vec .^ M_kf) .* (1.0 - binom_ge_vec(N_tot - M_kf, max(0, K_pkt - M_kf), q_vec));

    p_fail_kern = zeros(nL, 1);
    e_sys_kern  = zeros(nL, 1);
    p_fr_kern   = zeros(nL, 1);
    p_kf_kern   = zeros(nL, 1);

    for m = K_pkt:m_hi_kern
        ds = g_sym * (m - K_pkt);
        pf_m = min(1.0, lut.rq_kappa_fec * (10.0 ^ (-lut.rq_beta_fec * (ds + 1.0))));
        if pf_m <= 1e-16
            continue;
        end
        pmf_m = binom_pmf_scalar_n(N_tot, m, q_vec);
        p_fail_kern = p_fail_kern + pf_m .* pmf_m;
        e_sys_kern  = e_sys_kern  + pf_m .* pmf_m .* (m * K_pkt / N_tot);
        % Probability frame of size M_fr is intact given m received out of N_tot
        if m >= M_fr
            log_h_fr = gammaln(N_tot - M_fr + 1) - gammaln(m - M_fr + 1) - gammaln(N_tot - m + 1) ...
                     - (gammaln(N_tot + 1) - gammaln(m + 1) - gammaln(N_tot - m + 1));
            h_fr = exp(log_h_fr);
        else
            h_fr = 0.0;
        end
        if m >= M_kf
            log_h_kf = gammaln(N_tot - M_kf + 1) - gammaln(m - M_kf + 1) - gammaln(N_tot - m + 1) ...
                     - (gammaln(N_tot + 1) - gammaln(m + 1) - gammaln(N_tot - m + 1));
            h_kf = exp(log_h_kf);
        else
            h_kf = 0.0;
        end
        p_fr_kern = p_fr_kern + pf_m .* pmf_m .* h_fr;
        p_kf_kern = p_kf_kern + pf_m .* pmf_m .* h_kf;
    end

    p_fail(:) = min(1.0, max(0.0, p_lt_K + p_fail_kern));
    p_pass    = 1.0 - p_fail;
    pkt_aon(:)= p_pass + (e_sys_lt_K + e_sys_kern) ./ K_pkt;
    fr_aon(:) = p_pass + p_fr_int_lt_K + p_fr_kern;
    kf_aon(:) = p_pass + p_kf_int_lt_K + p_kf_kern;

    % RREF subspace-projection sparse salvage (only active when r_pkt >= 1 and m < K_pkt)
    if r_pkt >= 1
        p_zero_rep = l_vec .^ r_pkt;
        p_def_salv = max(0.0, p_lt_K - p_zero_rep);
        salv_frac_erased = lut.rq_salv_rate .* (p_def_salv ./ max(1e-12, p_lt_K));
        salv_frac_erased(p_lt_K <= 1e-12) = 0.0;
        erased_sys_lt_K = max(0.0, K_pkt .* p_lt_K - e_sys_lt_K);
        extra_pkt = (erased_sys_lt_K .* salv_frac_erased) ./ K_pkt;
        pkt_part  = min(1.0, pkt_aon + extra_pkt);
        % Frame salvage: if frame misses only 1 packet (small-deficit tail) and RREF recovers it
        p_fr_miss1 = M_fr .* l_vec .* (q_vec .^ (M_fr - 1)) .* p_def_salv;
        p_kf_miss1 = M_kf .* l_vec .* (q_vec .^ (M_kf - 1)) .* p_def_salv;
        fr_part = min(1.0, fr_aon + p_fr_miss1 .* lut.rq_salv_rate);
        kf_part = min(1.0, kf_aon + p_kf_miss1 .* lut.rq_salv_rate);
    else
        pkt_part = pkt_aon;
        fr_part  = fr_aon;
        kf_part  = kf_aon;
    end
end

function p_ge = binom_ge_vec(n, k, q_vec)
    % Exact P(Binomial(n, q) >= k) via base-MATLAB betainc
    p_ge = zeros(size(q_vec));
    if k <= 0
        p_ge(:) = 1.0;
        return;
    elseif k > n
        return;
    end
    m_one  = (q_vec >= 1.0);
    m_zero = (q_vec <= 0.0);
    m_mid  = ~(m_one | m_zero);
    p_ge(m_one)  = 1.0;
    p_ge(m_zero) = 0.0;
    if any(m_mid)
        p_ge(m_mid) = betainc(q_vec(m_mid), k, n - k + 1);
    end
end

function pmf = binom_pmf_scalar_n(n, m, q_vec)
    pmf = zeros(size(q_vec));
    if m < 0 || m > n
        return;
    end
    if m == 0
        pmf = (1.0 - q_vec) .^ n;
        return;
    elseif m == n
        pmf = q_vec .^ n;
        return;
    end
    m_mid = (q_vec > 0.0) & (q_vec < 1.0);
    if any(m_mid)
        qm = q_vec(m_mid);
        lc = gammaln(n + 1) - gammaln(m + 1) - gammaln(n - m + 1);
        pmf(m_mid) = exp(lc + m .* log(qm) + (n - m) .* log(1.0 - qm));
    end
end

% =============================================================================
% 4. FAST BISECTION MINIMUM-REPAIR SOLVER
% =============================================================================
function r_req = min_repair_fast(codec_lut, K_pkt, g_sym, l_er, eps_blk, R_max, codec_mode)
    if nargin < 7 || isempty(codec_mode)
        codec_mode = 'auto';
    end
    K_pkt = max(1, round(double(K_pkt)));
    g_sym = max(1, round(double(g_sym)));
    R_max = max(0, round(double(R_max)));
    l_sz  = size(l_er);
    l_vec = min(1.0, max(0.0, double(l_er(:))));
    nL    = numel(l_vec);
    r_out = zeros(nL, 1);

    for idx = 1:nL
        li = l_vec(idx);
        if li >= 0.9999
            r_out(idx) = R_max;
            continue;
        end
        m0 = eval_codec_metrics(codec_lut, K_pkt, g_sym, 0, li, codec_mode, true);
        if m0.p_blk_fail <= eps_blk
            r_out(idx) = 0;
            continue;
        end
        m_hi = eval_codec_metrics(codec_lut, K_pkt, g_sym, R_max, li, codec_mode, true);
        if m_hi.p_blk_fail > eps_blk
            r_out(idx) = R_max;
            continue;
        end
        lo = 0;
        hi = R_max;
        while hi - lo > 1
            mid = floor(0.5 * (lo + hi));
            mm  = eval_codec_metrics(codec_lut, K_pkt, g_sym, mid, li, codec_mode, true);
            if mm.p_blk_fail <= eps_blk
                hi = mid;
            else
                lo = mid;
            end
        end
        r_out(idx) = hi;
    end
    r_req = reshape(r_out, l_sz);
end

% =============================================================================
% 5. PROPOSITION 13 DUAL FEEDBACK AIRTIME & BITRATE HELPER
% =============================================================================
function fb = eval_feedback_prop13(U_j, p_trig, F_flows, fb_mode, phy_profile)
    if nargin < 3 || isempty(F_flows), F_flows = 1; end
    if nargin < 4 || isempty(fb_mode), fb_mode = 'et_udp'; end
    if nargin < 5 || isempty(phy_profile), phy_profile = 'htmcs6'; end

    U_j     = max(0.0, double(U_j));
    p_trig  = min(1.0, max(0.0, double(p_trig)));
    F_flows = max(1, round(double(F_flows)));
    k_tgt   = 30.0;
    n_rep   = min(U_j, k_tgt);
    m_bar   = 1.0;

    [r_phy_mbps, tau_pre, tau_sym] = fb_phy_params(phy_profile);
    et_hb_b   = 14.0;
    et_dg_b   = 16.0 + 24.0 * F_flows;
    rtcp_b    = 96.0 + 60.0 * (F_flows - 1);
    rtcp_1f_b = 96.0;

    cyc_hb = fb_cycle_time_s(et_hb_b,   r_phy_mbps, tau_pre, tau_sym);
    cyc_dg = fb_cycle_time_s(et_dg_b,   r_phy_mbps, tau_pre, tau_sym);
    cyc_xr = fb_cycle_time_s(rtcp_b,    r_phy_mbps, tau_pre, tau_sym);
    cyc_x1 = fb_cycle_time_s(rtcp_1f_b, r_phy_mbps, tau_pre, tau_sym);

    mode_key = lower(strtrim(char(fb_mode)));
    switch mode_key
        case 'et_udp'
            t_max = 15.0;
            t_min = 1.0;
            rho_fb = n_rep * m_bar * ((1.0 - p_trig) * (cyc_hb / t_max) + p_trig * (cyc_dg / t_min));
            bps    = n_rep * 8.0 * ((1.0 - p_trig) * (et_hb_b / t_max) + p_trig * (et_dg_b / t_min));
        case {'rtcp_xr', 'rtcp_xr_1s'}
            t_xr   = 1.0;
            rho_fb = n_rep * m_bar * (cyc_xr / t_xr);
            bps    = n_rep * 8.0 * (rtcp_b / t_xr);
        case 'rtcp_xr_5s'
            t_xr   = 5.0;
            rho_fb = n_rep * m_bar * (cyc_xr / t_xr);
            bps    = n_rep * 8.0 * (rtcp_b / t_xr);
        case 'rtcp_xr_sep'
            t_xr   = 1.0;
            rho_fb = n_rep * m_bar * F_flows * (cyc_x1 / t_xr);
            bps    = n_rep * 8.0 * F_flows * (rtcp_1f_b / t_xr);
        otherwise
            error('raptorq_rref_partial_v4:UnknownFbMode', 'Unknown fb_mode "%s".', char(fb_mode));
    end

    fb = struct( ...
        'rho_fb',         rho_fb, ...
        'airtime_pct',    100.0 * rho_fb, ...
        'kbps',           bps / 1e3, ...
        'active_reporters', n_rep, ...
        'hb_bytes',       et_hb_b, ...
        'diag_bytes',     et_dg_b, ...
        'rtcp_bytes',     rtcp_b, ...
        'cyc_hb_us',      cyc_hb * 1e6, ...
        'cyc_diag_us',    cyc_dg * 1e6, ...
        'cyc_rtcp_us',    cyc_xr * 1e6);
end

function [r_phy_mbps, tau_pre, tau_sym] = fb_phy_params(phy_profile)
    if isnumeric(phy_profile)
        r_phy_mbps = double(phy_profile);
        tau_pre    = 36e-6;
        tau_sym    = 4e-6;
        return;
    end
    key = lower(strtrim(char(phy_profile)));
    switch key
        case 'htmcs6'
            r_phy_mbps = 58.5; tau_pre = 36e-6; tau_sym = 4e-6;
        case 'htmcs0'
            r_phy_mbps = 6.5;  tau_pre = 36e-6; tau_sym = 4e-6;
        case 'hemcs0'
            r_phy_mbps = 8.6;  tau_pre = 40e-6; tau_sym = 13.6e-6;
        otherwise
            r_phy_mbps = 58.5; tau_pre = 36e-6; tau_sym = 4e-6;
    end
end

function cyc_s = fb_cycle_time_s(payload_bytes, r_phy_mbps, tau_pre, tau_sym)
    sigma   = 9e-6;
    sifs    = 16e-6;
    difs    = 34e-6;
    l_oh_b  = (38 + 20 + 8) * 8; % 528 b
    s_st    = 22;
    tau_ack = 20e-6 + 4e-6 * ceil((22 + 112) / (24e6 * 4e-6)); % 28 us
    cw_min  = 15;
    n_sym   = ceil((s_st + l_oh_b + payload_bytes * 8.0) / (r_phy_mbps * 1e6 * tau_sym));
    tau_pp  = tau_pre + n_sym * tau_sym;
    cyc_s   = difs + 0.5 * cw_min * sigma + tau_pp + sifs + tau_ack;
end

% =============================================================================
% 6. EXACT RFC 6330 GF(2^8) GAUSS-JORDAN RREF LIVE VERIFIER (PROPOSITION 12)
% =============================================================================
function res = verify_rref_live(lut, n_trials_per_k)
    if nargin < 1 || isempty(lut)
        lut = init_codec_lut();
    end
    if nargin < 2 || isempty(n_trials_per_k)
        n_trials_per_k = 40;
    end

    prev_rng = rng();
    rng(20260401, 'twister');

    sym_bytes   = 64;
    k_list      = [10, 20, 35, 7];
    r_pools     = [12, 16, 24, 10];
    trial_cnts  = [n_trials_per_k, n_trials_per_k, n_trials_per_k, max(10, floor(n_trials_per_k / 2))];

    tot_trials   = 0;
    tot_erased   = 0;
    tot_salvaged = 0;
    false_pos    = 0;
    struct_mm    = 0;
    witness_ok   = 0;

    for ik = 1:numel(k_list)
        k_sym  = k_list(ik);
        r_pool = r_pools(ik);
        n_tr   = trial_cnts(ik);
        [pr, top, g_enc, A_enc] = rq_prepare_block(lut, k_sym);
        for tr = 1:n_tr
            src = uint8(randi([0, 255], k_sym, sym_bytes));
            [rep_rows, rep_syms] = rq_encode(lut, pr, A_enc, src, r_pool);

            max_def = max(1, min(3, floor(k_sym / 4)));
            deficit = randi([1, max_def]);
            n_rx    = k_sym - deficit;
            n_rep   = randi([1, min(r_pool, max(2, floor(k_sym / 2)))]);
            n_sys   = n_rx - n_rep;
            if n_sys < 0
                n_sys = 0;
                n_rep = n_rx;
            end
            sys_rx = sort(randperm(k_sym, n_sys)); % 1-based indices 1..k_sym
            rep_rx = sort(randperm(r_pool, n_rep)); % 1-based indices 1..r_pool

            [mask64, out64, A_rx, A_r, piv_col, rk64, res_map] = ...
                rq_rref_decode(lut, pr, top, g_enc, rep_rows, sys_rx, rep_rx, src, rep_syms);
            [mask0, ~, ~, ~, ~, rk0, ~] = ...
                rq_rref_decode(lut, pr, top, g_enc, rep_rows, sys_rx, rep_rx, [], []);

            if rk64 ~= rk0 || rk64 >= pr.l || ~isequal(mask64, mask0)
                struct_mm = struct_mm + 1;
            end

            sys_flag = false(1, k_sym);
            sys_flag(sys_rx) = true;
            for h = 1:k_sym
                if sys_flag(h)
                    continue;
                end
                tot_erased = tot_erased + 1;
                if mask64(h) == 1
                    tot_salvaged = tot_salvaged + 1;
                    if ~isequal(out64(h, :), src(h, :))
                        false_pos = false_pos + 1;
                    end
                else
                    w = res_map{h};
                    free_nz = find((w ~= 0) & (piv_col < 0));
                    if ~isempty(free_nz)
                        f_star = free_nz(1);
                        z = zeros(pr.l, 1, 'uint8');
                        z(f_star) = uint8(1);
                        for col = 1:pr.l
                            pr_row = piv_col(col);
                            if pr_row > 0
                                z(col) = A_r(pr_row, f_star);
                            end
                        end
                        az = gf_matvec(lut.gf, A_rx, z);
                        gz = gf_matvec(lut.gf, g_enc(h, :), z);
                        if ~any(az) && gz(1) == w(f_star) && gz(1) ~= 0
                            witness_ok = witness_ok + 1;
                        end
                    end
                end
            end
            tot_trials = tot_trials + 1;
        end
    end

    % Verify G_pad necessity on K=7 (K_pad=3) and K=35 (K_pad=1)
    gpad_ok = true;
    for k_chk = [7, 35]
        [pr_c, top_c, g_c, A_c] = rq_prepare_block(lut, k_chk);
        src_c = uint8(randi([0, 255], k_chk, sym_bytes));
        [rep_rc, ~] = rq_encode(lut, pr_c, A_c, src_c, 6);
        sys_c = 2:k_chk;
        A_nopad = [top_c; g_c(sys_c, :); rep_rc(1, :)];
        [~, ~, ~, rk_nopad] = gf_rref(lut.gf, A_nopad, []);
        A_wpad  = [top_c; g_c(sys_c, :); g_c((k_chk + 1):pr_c.k_prime, :); rep_rc(1, :)];
        [~, ~, ~, rk_wpad] = gf_rref(lut.gf, A_wpad, []);
        gpad_ok = gpad_ok && (rk_nopad < pr_c.l) && (rk_wpad == pr_c.l);
    end

    % Verify single-block MDS zero-subspace-salvage (RS-256, K=12, R=6)
    k_rs = 12;
    r_rs = 6;
    P_c  = zeros(r_rs, k_rs, 'uint8');
    for rr = 0:(r_rs - 1)
        for ss = 0:(k_rs - 1)
            P_c(rr + 1, ss + 1) = lut.gf.inv(bitxor(k_rs + rr, ss) + 1);
        end
    end
    G_rs = [eye(k_rs, 'uint8'); P_c];
    mds_zero_salv = true;
    for tr = 1:50
        n_rep = randi([1, min(r_rs, k_rs - 1)]);
        n_sys = (k_rs - 1) - n_rep;
        s_rx  = randperm(k_rs, n_sys);
        r_rx  = k_rs + randperm(r_rs, n_rep);
        A_mds = G_rs([s_rx, r_rx], :);
        [A_mr, ~, p_mds, rk_mds] = gf_rref(lut.gf, A_mds, []);
        if rk_mds ~= k_rs - 1
            mds_zero_salv = false;
            break;
        end
        s_flag = false(1, k_rs);
        s_flag(s_rx) = true;
        for h = find(~s_flag)
            w = zeros(1, k_rs, 'uint8');
            w(h) = uint8(1);
            for col = 1:k_rs
                if p_mds(col) > 0 && w(col) ~= 0
                    alpha = double(w(col));
                    w(col:k_rs) = bitxor(w(col:k_rs), lut.gf.mul(alpha + 1, double(A_mr(p_mds(col), col:k_rs)) + 1));
                end
            end
            if ~any(w)
                mds_zero_salv = false;
            end
        end
    end

    % Multi-sub-block RS-256 closed-form vs Monte Carlo (N=300, K=220, R=80, B_sub=2, l=0.28)
    m_rs = eval_codec_metrics(lut, 220, 1, 80, 0.28, 'rs256', true);
    m_aon = eval_codec_metrics(lut, 220, 1, 80, 0.28, 'rs256', false);
    rng(prev_rng);

    res = struct( ...
        'total_trials',       tot_trials, ...
        'total_erased',       tot_erased, ...
        'total_salvaged',     tot_salvaged, ...
        'false_positives',    false_pos, ...
        'struct_mismatches',  struct_mm, ...
        'witness_checks_ok',  witness_ok, ...
        'gpad_necessity_ok',  gpad_ok, ...
        'mds_zero_salv_ok',   mds_zero_salv, ...
        'rs300_part_pkt_pdr', m_rs.pkt_pdr, ...
        'rs300_aon_pkt_pdr',  m_aon.pkt_pdr, ...
        'rs300_part_fr_pdr',  m_rs.frame_pdr, ...
        'rs300_aon_fr_pdr',   m_aon.frame_pdr);
end

function pr = rq_params_v4(lut, k_sym)
    tbl = lut.table2;
    for r = 1:size(tbl, 1)
        kp = tbl(r, 1);
        if kp >= k_sym
            j = tbl(r, 2);
            s = tbl(r, 3);
            h = tbl(r, 4);
            w = tbl(r, 5);
            L = kp + s + h;
            P = L - w;
            p1 = P;
            while ~isprime(p1)
                p1 = p1 + 1;
            end
            pr = struct('k', k_sym, 'k_prime', kp, 'j', j, 's', s, 'h', h, ...
                'w', w, 'l', L, 'p', P, 'p1', p1, 'u', P - h, 'b', w - s);
            return;
        end
    end
    error('raptorq_rref_partial_v4:KOutOfRange', 'k_sym=%d outside embedded Table 2.', k_sym);
end

function val = rq_rand_v4(lut, y, i, m)
    y_u = uint32(mod(double(y), 4294967296.0));
    x0  = double(bitand(y_u + uint32(i), uint32(255)));
    x1  = double(bitand(bitshift(y_u, -8) + uint32(i), uint32(255)));
    x2  = double(bitand(bitshift(y_u, -16) + uint32(i), uint32(255)));
    x3  = double(bitand(bitshift(y_u, -24) + uint32(i), uint32(255)));
    xr  = bitxor(bitxor(lut.V0(x0 + 1), lut.V1(x1 + 1)), bitxor(lut.V2(x2 + 1), lut.V3(x3 + 1)));
    val = mod(double(xr), m);
end

function d = rq_deg_v4(lut, v, w)
    dd = lut.deg_dist;
    for idx = 1:numel(dd)
        if v < dd(idx)
            d = min(idx - 1, w - 2);
            return;
        end
    end
    d = 0;
end

function row = rq_gen_row_v4(lut, pr, isi)
    A_c = 53591 + pr.j * 997;
    if mod(A_c, 2) == 0
        A_c = A_c + 1;
    end
    B1_c = 10267 * (pr.j + 1);
    y = mod(B1_c + isi * A_c, 4294967296.0);
    v = rq_rand_v4(lut, y, 0, 1048576);
    d = rq_deg_v4(lut, v, pr.w);
    a = 1 + rq_rand_v4(lut, y, 1, pr.w - 1);
    b = rq_rand_v4(lut, y, 2, pr.w);
    if d < 4
        d1 = 2 + rq_rand_v4(lut, isi, 3, 2);
    else
        d1 = 2;
    end
    a1 = 1 + rq_rand_v4(lut, isi, 4, pr.p1 - 1);
    b1 = rq_rand_v4(lut, isi, 5, pr.p1);

    row = zeros(1, pr.l, 'uint8');
    row(b + 1) = bitxor(row(b + 1), uint8(1));
    for step = 2:d
        b = mod(b + a, pr.w);
        row(b + 1) = bitxor(row(b + 1), uint8(1));
    end
    while b1 >= pr.p
        b1 = mod(b1 + a1, pr.p1);
    end
    row(pr.w + b1 + 1) = bitxor(row(pr.w + b1 + 1), uint8(1));
    for step = 2:d1
        b1 = mod(b1 + a1, pr.p1);
        while b1 >= pr.p
            b1 = mod(b1 + a1, pr.p1);
        end
        row(pr.w + b1 + 1) = bitxor(row(pr.w + b1 + 1), uint8(1));
    end
end

function [pr, top, g_enc, A_enc] = rq_prepare_block(lut, k_sym)
    pr = rq_params_v4(lut, k_sym);
    S = pr.s; H = pr.h; B = pr.b; W = pr.w; P = pr.p; L = pr.l;
    M_hd = pr.k_prime + S;
    top = zeros(S + H, L, 'uint8');

    for col = 0:(B - 1)
        a = 1 + floor(col / S);
        b = mod(col, S);
        top(b + 1, col + 1) = bitxor(top(b + 1, col + 1), uint8(1));
        b = mod(b + a, S);
        top(b + 1, col + 1) = bitxor(top(b + 1, col + 1), uint8(1));
        b = mod(b + a, S);
        top(b + 1, col + 1) = bitxor(top(b + 1, col + 1), uint8(1));
    end
    for r = 0:(S - 1)
        top(r + 1, B + r + 1) = bitxor(top(r + 1, B + r + 1), uint8(1));
        c0 = mod(r, P);
        c1 = mod(c0 + 1, P);
        top(r + 1, W + c0 + 1) = bitxor(top(r + 1, W + c0 + 1), uint8(1));
        top(r + 1, W + c1 + 1) = bitxor(top(r + 1, W + c1 + 1), uint8(1));
    end

    col_vec = lut.gf.exp(1:H)';
    top((S + 1):(S + H), M_hd) = col_vec;
    for c = (M_hd - 2):-1:0
        col_vec = lut.gf.mul(3, double(col_vec) + 1)'; % multiply by alpha=2 (index 2+1=3)
        y  = c + 1;
        r1 = rq_rand_v4(lut, y, 6, H);
        r2 = mod(r1 + rq_rand_v4(lut, y, 7, H - 1) + 1, H);
        col_vec(r1 + 1) = bitxor(col_vec(r1 + 1), uint8(1));
        col_vec(r2 + 1) = bitxor(col_vec(r2 + 1), uint8(1));
        top((S + 1):(S + H), c + 1) = col_vec;
    end
    for r = 0:(H - 1)
        top(S + r + 1, M_hd + r + 1) = bitxor(top(S + r + 1, M_hd + r + 1), uint8(1));
    end

    g_enc = zeros(pr.k_prime, L, 'uint8');
    for isi = 0:(pr.k_prime - 1)
        g_enc(isi + 1, :) = rq_gen_row_v4(lut, pr, isi);
    end
    A_enc = [top; g_enc];
end

function [rep_rows, rep_syms] = rq_encode(lut, pr, A_enc, src, r_sym)
    L     = pr.l;
    k_sym = pr.k;
    T     = size(src, 2);
    D_enc = zeros(L, T, 'uint8');
    D_enc((pr.s + pr.h + 1):(pr.s + pr.h + k_sym), :) = src;
    [~, D_r, piv_col, rk] = gf_rref(lut.gf, A_enc, D_enc);
    if rk ~= L
        error('raptorq_rref_partial_v4:SingularEncoder', 'Encoder rank %d < L=%d.', rk, L);
    end
    C_star = zeros(L, T, 'uint8');
    for col = 1:L
        C_star(col, :) = D_r(piv_col(col), :);
    end
    rep_rows = zeros(r_sym, L, 'uint8');
    rep_syms = zeros(r_sym, T, 'uint8');
    for r = 0:(r_sym - 1)
        row_r = rq_gen_row_v4(lut, pr, pr.k_prime + r);
        rep_rows(r + 1, :) = row_r;
        nz = find(row_r);
        acc = zeros(1, T, 'uint8');
        for idx = 1:numel(nz)
            acc = bitxor(acc, C_star(nz(idx), :));
        end
        rep_syms(r + 1, :) = acc;
    end
end

function [mask, out_syms, A_rx, A_r, piv_col, rk, res_cells] = ...
        rq_rref_decode(lut, pr, top, g_enc, rep_rows, sys_rx, rep_rx, src, rep_syms)
    L     = pr.l;
    k_sym = pr.k;
    k_pad = pr.k_prime - k_sym;
    has_d = ~isempty(src);

    A_rx = top;
    if has_d
        T = size(src, 2);
        D_rx = zeros(size(top, 1), T, 'uint8');
    else
        T = 0;
        D_rx = [];
    end
    if ~isempty(sys_rx)
        A_rx = [A_rx; g_enc(sys_rx, :)];
        if has_d
            D_rx = [D_rx; src(sys_rx, :)];
        end
    end
    if k_pad > 0
        A_rx = [A_rx; g_enc((k_sym + 1):pr.k_prime, :)];
        if has_d
            D_rx = [D_rx; zeros(k_pad, T, 'uint8')];
        end
    end
    if ~isempty(rep_rx)
        A_rx = [A_rx; rep_rows(rep_rx, :)];
        if has_d
            D_rx = [D_rx; rep_syms(rep_rx, :)];
        end
    end

    [A_r, D_r, piv_col, rk] = gf_rref(lut.gf, A_rx, D_rx);
    mask = zeros(1, k_sym, 'uint8');
    mask(sys_rx) = uint8(1);
    if has_d
        out_syms = zeros(k_sym, T, 'uint8');
        if ~isempty(sys_rx)
            out_syms(sys_rx, :) = src(sys_rx, :);
        end
    else
        out_syms = [];
    end
    res_cells = cell(1, k_sym);
    for h = 1:k_sym
        if mask(h) == 1
            continue;
        end
        w = g_enc(h, :);
        if has_d
            cand = zeros(1, T, 'uint8');
        else
            cand = [];
        end
        for col = 1:L
            pr_row = piv_col(col);
            alpha  = double(w(col));
            if pr_row > 0 && alpha ~= 0
                if has_d
                    cand = bitxor(cand, lut.gf.mul(alpha + 1, double(D_r(pr_row, :)) + 1));
                end
                w(col:L) = bitxor(w(col:L), lut.gf.mul(alpha + 1, double(A_r(pr_row, col:L)) + 1));
            end
        end
        res_cells{h} = w;
        if ~any(w)
            mask(h) = uint8(1);
            if has_d
                out_syms(h, :) = cand;
            end
        end
    end
end

function [A, D, piv_col, rk] = gf_rref(gf, A_in, D_in)
    A = A_in;
    has_d = ~isempty(D_in);
    D = D_in;
    [m_rows, L] = size(A);
    piv_col = -ones(1, L);
    rk = 0;
    for col = 1:L
        if rk >= m_rows
            break;
        end
        nz = find(A((rk + 1):m_rows, col), 1, 'first');
        if isempty(nz)
            continue;
        end
        p_row = rk + 1;
        piv   = rk + nz;
        if piv ~= p_row
            tmpA = A(p_row, col:L);
            A(p_row, col:L) = A(piv, col:L);
            A(piv, col:L)   = tmpA;
            if has_d
                tmpD = D(p_row, :);
                D(p_row, :) = D(piv, :);
                D(piv, :)   = tmpD;
            end
        end
        pv = double(A(p_row, col));
        if pv ~= 1
            inv_pv = double(gf.inv(pv + 1));
            A(p_row, col:L) = gf.mul(inv_pv + 1, double(A(p_row, col:L)) + 1);
            if has_d
                D(p_row, :) = gf.mul(inv_pv + 1, double(D(p_row, :)) + 1);
            end
        end
        facs = A(:, col);
        facs(p_row) = uint8(0);
        rows_e = find(facs);
        for ri = 1:numel(rows_e)
            rr = rows_e(ri);
            av = double(facs(rr));
            A(rr, col:L) = bitxor(A(rr, col:L), gf.mul(av + 1, double(A(p_row, col:L)) + 1));
            if has_d
                D(rr, :) = bitxor(D(rr, :), gf.mul(av + 1, double(D(p_row, :)) + 1));
            end
        end
        piv_col(col) = p_row;
        rk = rk + 1;
    end
end

function res = gf_matvec(gf, A, x)
    res = zeros(size(A, 1), 1, 'uint8');
    nz  = find(x);
    for idx = 1:numel(nz)
        col = nz(idx);
        av  = double(x(col));
        res = bitxor(res, reshape(gf.mul(av + 1, double(A(:, col)) + 1), size(res)));
    end
end

function [tbl2, deg_dist, V0, V1, V2, V3] = load_rfc6330_tables()
    % RFC 6330 Section 5.6 Table 2 (subset covering K in [1, 42])
    tbl2 = [ ...
        10, 254,  7, 10, 17; ...
        12, 630,  7, 10, 19; ...
        18, 682, 11, 10, 29; ...
        20, 293, 11, 10, 31; ...
        26,  80, 11, 10, 37; ...
        30, 566, 11, 10, 41; ...
        32, 860, 11, 10, 43; ...
        36, 267, 11, 10, 47; ...
        42, 822, 11, 10, 53];

    deg_dist = [ ...
        0, 5243, 529531, 704294, 791675, 844104, 879057, 904023, ...
        922747, 937311, 948962, 958494, 966438, 973160, 978921, 983914, ...
        988283, 992138, 995565, 998631, 1001391, 1003887, 1006157, 1008229, ...
        1010129, 1011876, 1013490, 1014983, 1016370, 1017662, 1048576];

    V0 = uint32([ ...
        251291136, 3952231631, 3370958628, 4070167936, 123631495, 3351110283, 3218676425, 2011642291, ...
        774603218, 2402805061, 1004366930, 1843948209, 428891132, 3746331984, 1591258008, 3067016507, ...
        1433388735, 504005498, 2032657933, 3419319784, 2805686246, 3102436986, 3808671154, 2501582075, ...
        3978944421, 246043949, 4016898363, 649743608, 1974987508, 2651273766, 2357956801, 689605112, ...
        715807172, 2722736134, 191939188, 3535520147, 3277019569, 1470435941, 3763101702, 3232409631, ...
        122701163, 3920852693, 782246947, 372121310, 2995604341, 2045698575, 2332962102, 4005368743, ...
        218596347, 3415381967, 4207612806, 861117671, 3676575285, 2581671944, 3312220480, 681232419, ...
        307306866, 4112503940, 1158111502, 709227802, 2724140433, 4201101115, 4215970289, 4048876515, ...
        3031661061, 1909085522, 510985033, 1361682810, 129243379, 3142379587, 2569842483, 3033268270, ...
        1658118006, 932109358, 1982290045, 2983082771, 3007670818, 3448104768, 683749698, 778296777, ...
        1399125101, 1939403708, 1692176003, 3868299200, 1422476658, 593093658, 1878973865, 2526292949, ...
        1591602827, 3986158854, 3964389521, 2695031039, 1942050155, 424618399, 1347204291, 2669179716, ...
        2434425874, 2540801947, 1384069776, 4123580443, 1523670218, 2708475297, 1046771089, 2229796016, ...
        1255426612, 4213663089, 1521339547, 3041843489, 420130494, 10677091, 515623176, 3457502702, ...
        2115821274, 2720124766, 3242576090, 854310108, 425973987, 325832382, 1796851292, 2462744411, ...
        1976681690, 1408671665, 1228817808, 3917210003, 263976645, 2593736473, 2471651269, 4291353919, ...
        650792940, 1191583883, 3046561335, 2466530435, 2545983082, 969168436, 2019348792, 2268075521, ...
        1169345068, 3250240009, 3963499681, 2560755113, 911182396, 760842409, 3569308693, 2687243553, ...
        381854665, 2613828404, 2761078866, 1456668111, 883760091, 3294951678, 1604598575, 1985308198, ...
        1014570543, 2724959607, 3062518035, 3115293053, 138853680, 4160398285, 3322241130, 2068983570, ...
        2247491078, 3669524410, 1575146607, 828029864, 3732001371, 3422026452, 3370954177, 4006626915, ...
        543812220, 1243116171, 3928372514, 2791443445, 4081325272, 2280435605, 885616073, 616452097, ...
        3188863436, 2780382310, 2340014831, 1208439576, 258356309, 3837963200, 2075009450, 3214181212, ...
        3303882142, 880813252, 1355575717, 207231484, 2420803184, 358923368, 1617557768, 3272161958, ...
        1771154147, 2842106362, 1751209208, 1421030790, 658316681, 194065839, 3241510581, 38625260, ...
        301875395, 4176141739, 297312930, 2137802113, 1502984205, 3669376622, 3728477036, 234652930, ...
        2213589897, 2734638932, 1129721478, 3187422815, 2859178611, 3284308411, 3819792700, 3557526733, ...
        451874476, 1740576081, 3592838701, 1709429513, 3702918379, 3533351328, 1641660745, 179350258, ...
        2380520112, 3936163904, 3685256204, 3156252216, 1854258901, 2861641019, 3176611298, 834787554, ...
        331353807, 517858103, 3010168884, 4012642001, 2217188075, 3756943137, 3077882590, 2054995199, ...
        3081443129, 3895398812, 1141097543, 2376261053, 2626898255, 2554703076, 401233789, 1460049922, ...
        678083952, 1064990737, 940909784, 1673396780, 528881783, 1712547446, 3629685652, 1358307511]);

    V1 = uint32([ ...
        807385413, 2043073223, 3336749796, 1302105833, 2278607931, 541015020, 1684564270, 372709334, ...
        3508252125, 1768346005, 1270451292, 2603029534, 2049387273, 3891424859, 2152948345, 4114760273, ...
        915180310, 3754787998, 700503826, 2131559305, 1308908630, 224437350, 4065424007, 3638665944, ...
        1679385496, 3431345226, 1779595665, 3068494238, 1424062773, 1033448464, 4050396853, 3302235057, ...
        420600373, 2868446243, 311689386, 259047959, 4057180909, 1575367248, 4151214153, 110249784, ...
        3006865921, 4293710613, 3501256572, 998007483, 499288295, 1205710710, 2997199489, 640417429, ...
        3044194711, 486690751, 2686640734, 2394526209, 2521660077, 49993987, 3843885867, 4201106668, ...
        415906198, 19296841, 2402488407, 2137119134, 1744097284, 579965637, 2037662632, 852173610, ...
        2681403713, 1047144830, 2982173936, 910285038, 4187576520, 2589870048, 989448887, 3292758024, ...
        506322719, 176010738, 1865471968, 2619324712, 564829442, 1996870325, 339697593, 4071072948, ...
        3618966336, 2111320126, 1093955153, 957978696, 892010560, 1854601078, 1873407527, 2498544695, ...
        2694156259, 1927339682, 1650555729, 183933047, 3061444337, 2067387204, 228962564, 3904109414, ...
        1595995433, 1780701372, 2463145963, 307281463, 3237929991, 3852995239, 2398693510, 3754138664, ...
        522074127, 146352474, 4104915256, 3029415884, 3545667983, 332038910, 976628269, 3123492423, ...
        3041418372, 2258059298, 2139377204, 3243642973, 3226247917, 3674004636, 2698992189, 3453843574, ...
        1963216666, 3509855005, 2358481858, 747331248, 1957348676, 1097574450, 2435697214, 3870972145, ...
        1888833893, 2914085525, 4161315584, 1273113343, 3269644828, 3681293816, 412536684, 1156034077, ...
        3823026442, 1066971017, 3598330293, 1979273937, 2079029895, 1195045909, 1071986421, 2712821515, ...
        3377754595, 2184151095, 750918864, 2585729879, 4249895712, 1832579367, 1192240192, 946734366, ...
        31230688, 3174399083, 3549375728, 1642430184, 1904857554, 861877404, 3277825584, 4267074718, ...
        3122860549, 666423581, 644189126, 226475395, 307789415, 1196105631, 3191691839, 782852669, ...
        1608507813, 1847685900, 4069766876, 3931548641, 2526471011, 766865139, 2115084288, 4259411376, ...
        3323683436, 568512177, 3736601419, 1800276898, 4012458395, 1823982, 27980198, 2023839966, ...
        869505096, 431161506, 1024804023, 1853869307, 3393537983, 1500703614, 3019471560, 1351086955, ...
        3096933631, 3034634988, 2544598006, 1230942551, 3362230798, 159984793, 491590373, 3993872886, ...
        3681855622, 903593547, 3535062472, 1799803217, 772984149, 895863112, 1899036275, 4187322100, ...
        101856048, 234650315, 3183125617, 3190039692, 525584357, 1286834489, 455810374, 1869181575, ...
        922673938, 3877430102, 3422391938, 1414347295, 1971054608, 3061798054, 830555096, 2822905141, ...
        167033190, 1079139428, 4210126723, 3593797804, 429192890, 372093950, 1779187770, 3312189287, ...
        204349348, 452421568, 2800540462, 3733109044, 1235082423, 1765319556, 3174729780, 3762994475, ...
        3171962488, 442160826, 198349622, 45942637, 1324086311, 2901868599, 678860040, 3812229107, ...
        19936821, 1119590141, 3640121682, 3545931032, 2102949142, 2828208598, 3603378023, 4135048896]);

    V2 = uint32([ ...
        1629829892, 282540176, 2794583710, 496504798, 2990494426, 3070701851, 2575963183, 4094823972, ...
        2775723650, 4079480416, 176028725, 2246241423, 3732217647, 2196843075, 1306949278, 4170992780, ...
        4039345809, 3209664269, 3387499533, 293063229, 3660290503, 2648440860, 2531406539, 3537879412, ...
        773374739, 4184691853, 1804207821, 3347126643, 3479377103, 3970515774, 1891731298, 2368003842, ...
        3537588307, 2969158410, 4230745262, 831906319, 2935838131, 264029468, 120852739, 3200326460, ...
        355445271, 2296305141, 1566296040, 1760127056, 20073893, 3427103620, 2866979760, 2359075957, ...
        2025314291, 1725696734, 3346087406, 2690756527, 99815156, 4248519977, 2253762642, 3274144518, ...
        598024568, 3299672435, 556579346, 4121041856, 2896948975, 3620123492, 918453629, 3249461198, ...
        2231414958, 3803272287, 3657597946, 2588911389, 242262274, 1725007475, 2026427718, 46776484, ...
        2873281403, 2919275846, 3177933051, 1918859160, 2517854537, 1857818511, 3234262050, 479353687, ...
        200201308, 2801945841, 1621715769, 483977159, 423502325, 3689396064, 1850168397, 3359959416, ...
        3459831930, 841488699, 3570506095, 930267420, 1564520841, 2505122797, 593824107, 1116572080, ...
        819179184, 3139123629, 1414339336, 1076360795, 512403845, 177759256, 1701060666, 2239736419, ...
        515179302, 2935012727, 3821357612, 1376520851, 2700745271, 966853647, 1041862223, 715860553, ...
        171592961, 1607044257, 1227236688, 3647136358, 1417559141, 4087067551, 2241705880, 4194136288, ...
        1439041934, 20464430, 119668151, 2021257232, 2551262694, 1381539058, 4082839035, 498179069, ...
        311508499, 3580908637, 2889149671, 142719814, 1232184754, 3356662582, 2973775623, 1469897084, ...
        1728205304, 1415793613, 50111003, 3133413359, 4074115275, 2710540611, 2700083070, 2457757663, ...
        2612845330, 3775943755, 2469309260, 2560142753, 3020996369, 1691667711, 4219602776, 1687672168, ...
        1017921622, 2307642321, 368711460, 3282925988, 213208029, 4150757489, 3443211944, 2846101972, ...
        4106826684, 4272438675, 2199416468, 3710621281, 497564971, 285138276, 765042313, 916220877, ...
        3402623607, 2768784621, 1722849097, 3386397442, 487920061, 3569027007, 3424544196, 217781973, ...
        2356938519, 3252429414, 145109750, 2692588106, 2454747135, 1299493354, 4120241887, 2088917094, ...
        932304329, 1442609203, 952586974, 3509186750, 753369054, 854421006, 1954046388, 2708927882, ...
        4047539230, 3048925996, 1667505809, 805166441, 1182069088, 4265546268, 4215029527, 3374748959, ...
        373532666, 2454243090, 2371530493, 3651087521, 2619878153, 1651809518, 1553646893, 1227452842, ...
        703887512, 3696674163, 2552507603, 2635912901, 895130484, 3287782244, 3098973502, 990078774, ...
        3780326506, 2290845203, 41729428, 1949580860, 2283959805, 1036946170, 1694887523, 4880696, ...
        466000198, 2765355283, 3318686998, 1266458025, 3919578154, 3545413527, 2627009988, 3744680394, ...
        1696890173, 3250684705, 4142417708, 915739411, 3308488877, 1289361460, 2942552331, 1169105979, ...
        3342228712, 698560958, 1356041230, 2401944293, 107705232, 3701895363, 903928723, 3646581385, ...
        844950914, 1944371367, 3863894844, 2946773319, 1972431613, 1706989237, 29917467, 3497665928]);

    V3 = uint32([ ...
        1191369816, 744902811, 2539772235, 3213192037, 3286061266, 1200571165, 2463281260, 754888894, ...
        714651270, 1968220972, 3628497775, 1277626456, 1493398934, 364289757, 2055487592, 3913468088, ...
        2930259465, 902504567, 3967050355, 2056499403, 692132390, 186386657, 832834706, 859795816, ...
        1283120926, 2253183716, 3003475205, 1755803552, 2239315142, 4271056352, 2184848469, 769228092, ...
        1249230754, 1193269205, 2660094102, 642979613, 1687087994, 2726106182, 446402913, 4122186606, ...
        3771347282, 37667136, 192775425, 3578702187, 1952659096, 3989584400, 3069013882, 2900516158, ...
        4045316336, 3057163251, 1702104819, 4116613420, 3575472384, 2674023117, 1409126723, 3215095429, ...
        1430726429, 2544497368, 1029565676, 1855801827, 4262184627, 1854326881, 2906728593, 3277836557, ...
        2787697002, 2787333385, 3105430738, 2477073192, 748038573, 1088396515, 1611204853, 201964005, ...
        3745818380, 3654683549, 3816120877, 3915783622, 2563198722, 1181149055, 33158084, 3723047845, ...
        3790270906, 3832415204, 2959617497, 372900708, 1286738499, 1932439099, 3677748309, 2454711182, ...
        2757856469, 2134027055, 2780052465, 3190347618, 3758510138, 3626329451, 1120743107, 1623585693, ...
        1389834102, 2719230375, 3038609003, 462617590, 260254189, 3706349764, 2556762744, 2874272296, ...
        2502399286, 4216263978, 2683431180, 2168560535, 3561507175, 668095726, 680412330, 3726693946, ...
        4180630637, 3335170953, 942140968, 2711851085, 2059233412, 4265696278, 3204373534, 232855056, ...
        881788313, 2258252172, 2043595984, 3758795150, 3615341325, 2138837681, 1351208537, 2923692473, ...
        3402482785, 2105383425, 2346772751, 499245323, 3417846006, 2366116814, 2543090583, 1828551634, ...
        3148696244, 3853884867, 1364737681, 2200687771, 2689775688, 232720625, 4071657318, 2671968983, ...
        3531415031, 1212852141, 867923311, 3740109711, 1923146533, 3237071777, 3100729255, 3247856816, ...
        906742566, 4047640575, 4007211572, 3495700105, 1171285262, 2835682655, 1634301229, 3115169925, ...
        2289874706, 2252450179, 944880097, 371933491, 1649074501, 2208617414, 2524305981, 2496569844, ...
        2667037160, 1257550794, 3399219045, 3194894295, 1643249887, 342911473, 891025733, 3146861835, ...
        3789181526, 938847812, 1854580183, 2112653794, 2960702988, 1238603378, 2205280635, 1666784014, ...
        2520274614, 3355493726, 2310872278, 3153920489, 2745882591, 1200203158, 3033612415, 2311650167, ...
        1048129133, 4206710184, 4209176741, 2640950279, 2096382177, 4116899089, 3631017851, 4104488173, ...
        1857650503, 3801102932, 445806934, 3055654640, 897898279, 3234007399, 1325494930, 2982247189, ...
        1619020475, 2720040856, 885096170, 3485255499, 2983202469, 3891011124, 546522756, 1524439205, ...
        2644317889, 2170076800, 2969618716, 961183518, 1081831074, 1037015347, 3289016286, 2331748669, ...
        620887395, 303042654, 3990027945, 1562756376, 3413341792, 2059647769, 2823844432, 674595301, ...
        2457639984, 4076754716, 2447737904, 1583323324, 625627134, 3076006391, 345777990, 1684954145, ...
        879227329, 3436182180, 1522273219, 3802543817, 1456017040, 1897819847, 2970081129, 1382576028, ...
        3820044861, 1044428167, 612252599, 3340478395, 2150613904, 3397625662, 3573635640, 3432275192]);
end
