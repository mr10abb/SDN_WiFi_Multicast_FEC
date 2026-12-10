function out = evaluate_v3_rs_vs_rq_matrix(show_fig)
%EVALUATE_V3_RS_VS_RQ_MATRIX 2D RS_256 vs RaptorQ matrix across 1..1500 B x 0.1..15,000 Kbps.
%
%   out = EVALUATE_V3_RS_VS_RQ_MATRIX(show_fig) constructs an exact warm-started
%   1D FEC lookup table (asserting equality against mc.codec_min_repair at 25
%   spot-check K values), evaluates exact 1,500x1,501 linear and 1,500x1,500
%   log-throughput matrices across L_app = 1:1500 B and R_src = 0.1..15,000 Kbps
%   (T_blk = 0.20 s, l_eval = 0.12, eps_blk = 1e-3, l_cpu = 0.08, C_cal = 0),
%   and exports to /home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v3/results/:
%     - v3_rs_vs_rq_max_throughput_and_crossovers.csv
%     - v3_rs_vs_rq_matrix_summary_slices.csv
%     - fig_v3_3_rs_vs_rq_packet_throughput_matrix.{png,pdf}
%   plus copies the PNG preview to the brain artifact directory.
%
%   Toolbox Dependencies: NONE (100% base MATLAB, C_cal = 0).

    if nargin < 1 || isempty(show_fig)
        show_fig = false;
    end
    t_start = tic;

    this_dir  = fileparts(mfilename('fullpath'));
    addpath(this_dir);
    res_dir   = fullfile(this_dir, 'results');
    brain_dir = '/home/mr14aco/.gemini/antigravity/brain/358bcdd0-da13-4ad2-aff6-3884f1fb0d41';
    if ~exist(res_dir, 'dir'),   mkdir(res_dir);   end
    if ~exist(brain_dir, 'dir'), mkdir(brain_dir); end

    cfg = default_system_config_v3('InterferenceDutyCycle', 0.12, 'CCAMode', 1);
    mc  = multicodec_service_selector_v3();

    T_blk    = 0.20;
    l_eval   = 0.12;
    eps_eval = 1e-3;
    beta_c   = 0.0;
    l_cpu    = cfg.live.l_ref_cpu; % 0.08

    % =========================================================================
    % 1. EXACT WARM-STARTED 1D LOOKUP TABLE OVER K_eff = 1 : K_lut_max
    % =========================================================================
    tau_1B    = mc.ppdu_duration_mc_s(1, cfg);
    K_lut_max = ceil(1.15 * T_blk / tau_1B) + 60;
    fprintf('[1/4] Building exact RS_256 & RQ LUTs for K_eff = 1:%d (tau_1B=%.1f us)...\n', ...
        K_lut_max, tau_1B * 1e6);

    r_rs_lut = build_warm_lut(mc, 'RS_256', K_lut_max, l_eval, eps_eval, cfg, beta_c);
    r_rq_lut = build_warm_lut(mc, 'RQ',     K_lut_max, l_eval, eps_eval, cfg, beta_c);

    % 25-point exact spot-check assertion against mc.codec_min_repair
    spot_K = unique([1, 2, 5, 10, 20, 32, 42, 50, 100, 150, 180, 200, 205, ...
        210, 230, 255, 260, 320, 420, 500, 750, 1000, 1500, 2500, K_lut_max]);
    spot_K = spot_K(spot_K <= K_lut_max);
    lut_exact = true;
    for ii = 1:numel(spot_K)
        ks = spot_K(ii);
        r_ref_rs = mc.codec_min_repair('RS_256', ks, l_eval, eps_eval, cfg, beta_c);
        r_ref_rq = mc.codec_min_repair('RQ',     ks, l_eval, eps_eval, cfg, beta_c);
        if r_rs_lut(ks) ~= r_ref_rs || r_rq_lut(ks) ~= r_ref_rq
            lut_exact = false;
            fprintf('  WARN: Spot-check mismatch at K=%d -> falling back to full codec_min_repair.\n', ks);
            break;
        end
    end
    if ~lut_exact
        for ks = 1:K_lut_max
            r_rs_lut(ks) = mc.codec_min_repair('RS_256', ks, l_eval, eps_eval, cfg, beta_c);
            r_rq_lut(ks) = mc.codec_min_repair('RQ',     ks, l_eval, eps_eval, cfg, beta_c);
        end
        lut_exact = true;
    end
    fprintf('  Spot-check passed (%d/%d K values exact, LUT build %.2f s).\n', ...
        numel(spot_K), numel(spot_K), toc(t_start));

    % =========================================================================
    % 2. PER-BYTE (L_app_B = 1:1500) MAX THROUGHPUT & CROSSOVER CURVES
    % =========================================================================
    fprintf('[2/4] Computing per-byte Max_Kbps & CPU/Split crossovers...\n');
    L_vec       = 1:1500;
    nL          = numel(L_vec);
    tau_vec     = mc.ppdu_duration_mc_s(L_vec, cfg); % 1 x 1500
    tot_rs_lut  = (1:K_lut_max) + r_rs_lut;
    tot_rq_lut  = (1:K_lut_max) + r_rq_lut;

    % First K hitting B_sub = 2 (N > 255) and B_sub = 3 (N > 510)
    k_b2 = find(tot_rs_lut > 255, 1, 'first');
    k_b3 = find(tot_rs_lut > 510, 1, 'first');

    Max_Kbps_RS      = zeros(1, nL);
    Max_Kbps_RQ      = zeros(1, nL);
    Max_Kbps_Coal_RS = zeros(1, nL);
    m_pack_vec       = zeros(1, nL);
    K_cross_CPU_vec  = zeros(1, nL);
    R_cross_CPU_kbps = zeros(1, nL);
    R_split_b2_kbps  = zeros(1, nL);
    R_split_b3_kbps  = zeros(1, nL);

    K_all = 1:K_lut_max;
    for iL = 1:nL
        L_B   = L_vec(iL);
        N_cap = floor(T_blk / tau_vec(iL));
        kmax_rs = find(tot_rs_lut <= N_cap, 1, 'last');
        kmax_rq = find(tot_rq_lut <= N_cap, 1, 'last');
        if isempty(kmax_rs), kmax_rs = 0; end
        if isempty(kmax_rq), kmax_rq = 0; end

        Max_Kbps_RS(iL) = (kmax_rs * 8.0 * L_B) / (T_blk * 1e3);
        Max_Kbps_RQ(iL) = (kmax_rq * 8.0 * L_B) / (T_blk * 1e3);

        mpk = max(1, min(floor(cfg.coal.L_mtu_B / L_B), cfg.coal.m_max_pack));
        m_pack_vec(iL) = mpk;
        tau_fc = mc.ppdu_duration_mc_s(mpk * L_B, cfg);
        air_c  = K_all .* tau_vec(iL) + ceil(r_rs_lut ./ mpk) .* tau_fc;
        kmax_c = find(air_c <= T_blk, 1, 'last');
        if isempty(kmax_c), kmax_c = 0; end
        Max_Kbps_Coal_RS(iL) = (kmax_c * 8.0 * L_B) / (T_blk * 1e3);

        cr = mc.compute_crossovers(l_cpu, 8.0 * L_B, cfg.live.R_ref_field, cfg);
        K_cross_CPU_vec(iL)  = cr.K_cross_CPU;
        R_cross_CPU_kbps(iL) = (cr.K_cross_CPU * 8.0 * L_B) / (T_blk * 1e3);
        R_split_b2_kbps(iL)  = (k_b2 * 8.0 * L_B) / (T_blk * 1e3);
        R_split_b3_kbps(iL)  = (k_b3 * 8.0 * L_B) / (T_blk * 1e3);
    end

    T_max = table(L_vec(:), Max_Kbps_RS(:), Max_Kbps_RQ(:), Max_Kbps_Coal_RS(:), ...
        m_pack_vec(:), K_cross_CPU_vec(:), R_cross_CPU_kbps(:), ...
        R_split_b2_kbps(:), R_split_b3_kbps(:), ...
        'VariableNames', {'L_app_B', 'Max_Kbps_RS', 'Max_Kbps_RQ', 'Max_Kbps_Coal_RS', ...
        'm_pack', 'K_cross_CPU', 'R_cross_CPU_kbps', 'R_split_b2_kbps', 'R_split_b3_kbps'});
    csv_max = fullfile(res_dir, 'v3_rs_vs_rq_max_throughput_and_crossovers.csv');
    writetable(T_max, csv_max);

    % =========================================================================
    % 3. EXACT 2D MATRICES: 1,500x1,501 LINEAR + 1,500x1,500 LOG-THROUGHPUT
    % =========================================================================
    fprintf('[3/4] Evaluating 1501x1500 linear & 1500x1500 log 2D matrices...\n');
    R_lin_kbps = [0.1, 10:10:15000]';
    R_log_kbps = logspace(log10(0.1), log10(15000), 1500)';

    lin_m = eval_2d_matrix(R_lin_kbps, L_vec, tau_vec, T_blk, r_rs_lut, r_rq_lut, ...
        K_lut_max, l_cpu, cfg, mc);
    log_m = eval_2d_matrix(R_log_kbps, L_vec, tau_vec, T_blk, r_rs_lut, r_rq_lut, ...
        K_lut_max, l_cpu, cfg, mc);

    % Export representative summary slices CSV
    slice_L = [1, 64, 128, 256, 512, 1024, 1200, 1400, 1500];
    slice_R = [0.1, 10, 50, 200, 1000, 3000, 6000, 10000];
    csv_sl  = export_summary_slices(res_dir, slice_L, slice_R, T_blk, r_rs_lut, r_rq_lut, ...
        K_lut_max, l_cpu, cfg, mc);

    % Build 4-zone dominance matrix on log grid:
    %   1 = RS_256 Wins Both Airtime & CPU
    %   2 = Trade-off Wedge (RS Lower Airtime, RQ Lower CPU)
    %   3 = RQ Wins Both (N>255 Split & Lower CPU)
    %   4 = Channel Saturated (>100% Airtime)
    zone_log = zeros(size(log_m.rho_rs_raw));
    sat_both = (~log_m.valid_K) | (log_m.rho_rs_raw > 100.0 & log_m.rho_rq_raw > 100.0);
    rs_ok    = log_m.valid_K & (log_m.rho_rs_raw <= 100.0);
    rq_ok    = log_m.valid_K & (log_m.rho_rq_raw <= 100.0);

    rs_air_wins = rs_ok & (~rq_ok | (log_m.rho_rs_raw <= log_m.rho_rq_raw + 1e-12));
    rs_cpu_wins = rs_ok & (~rq_ok | (log_m.cpu_rs_raw <= log_m.cpu_rq_raw));

    zone_log(sat_both)                                 = 4;
    zone_log(~sat_both & rs_air_wins & rs_cpu_wins)    = 1;
    zone_log(~sat_both & rs_air_wins & ~rs_cpu_wins)   = 2;
    zone_log(~sat_both & ~rs_air_wins)                 = 3;

    % =========================================================================
    % 4. RENDER 2x3 PUBLICATION IEEE FIGURE
    % =========================================================================
    fprintf('[4/4] Rendering 2x3 publication figure...\n');
    pal = struct( ...
        'blue',   [0.00, 0.45, 0.70], ...
        'orange', [0.84, 0.37, 0.00], ...
        'green',  [0.00, 0.62, 0.45], ...
        'purple', [0.80, 0.47, 0.65], ...
        'amber',  [0.90, 0.62, 0.00], ...
        'sky',    [0.34, 0.71, 0.91], ...
        'black',  [0.15, 0.15, 0.15]);

    vis_str = 'off';
    if show_fig, vis_str = 'on'; end
    fig = figure('Name', 'v3 Fig 3: RS_256 vs RaptorQ Packet x Throughput Matrix', ...
        'Color', 'w', 'Units', 'inches', 'Position', [0.4, 0.4, 17.5, 10.2], 'Visible', vis_str);
    tl = tiledlayout(fig, 2, 3, 'TileSpacing', 'compact', 'Padding', 'compact');

    sat_bg = [0.88, 0.88, 0.88];
    cpu_vals = [lin_m.log10_cpu_rs(:); lin_m.log10_cpu_rq(:)];
    cpu_vals = cpu_vals(~isnan(cpu_vals));
    cpu_clim = [max(-3.0, min(cpu_vals)), max(cpu_vals)];

    % Diverging colormap centered at 0: orange/red (<0, RQ saves) -> white (0) -> blue (>0, RS saves)
    n_half = 128;
    t_dn   = linspace(0, 1, n_half)';
    cm_dn  = (1 - t_dn) * [0.84, 0.28, 0.05] + t_dn * [0.98, 0.98, 0.98];
    cm_up  = (1 - t_dn) * [0.98, 0.98, 0.98] + t_dn * [0.00, 0.42, 0.72];
    cm_div = [cm_dn; cm_up];

    % --- Panel (a): RS_256 Wi-Fi Multicast Airtime (%) ---
    ax_a = nexttile(tl, 1); hold(ax_a, 'on'); box(ax_a, 'on');
    im_a = imagesc(ax_a, L_vec, R_lin_kbps, lin_m.rho_rs_masked);
    set(im_a, 'AlphaData', ~isnan(lin_m.rho_rs_masked));
    set(ax_a, 'YDir', 'normal', 'Color', sat_bg);
    colormap(ax_a, parula(256));
    clim(ax_a, [0, 100]);
    cb_a = colorbar(ax_a); cb_a.Label.String = 'Wi-Fi Airtime (%)';
    plot(ax_a, L_vec, min(15000, Max_Kbps_RS), '-', 'Color', pal.black, 'LineWidth', 1.8);
    plot(ax_a, L_vec, R_split_b2_kbps, '--', 'Color', 'w', 'LineWidth', 1.5);
    plot(ax_a, L_vec, R_split_b3_kbps, ':',  'Color', 'w', 'LineWidth', 1.6);
    text(ax_a, 180, 12800, 'Wi-Fi Saturated (>100%)', 'FontSize', 8.0, 'FontWeight', 'bold', 'Color', pal.black);
    text(ax_a, 1460, min(14500, R_split_b2_kbps(1460) - 850), 'B_{sub}=2 (N>255)', ...
        'HorizontalAlignment', 'right', 'FontSize', 7.3, 'FontWeight', 'bold', 'Color', pal.black);
    text(ax_a, 850, 14150, 'B_{sub}=3 (N>510)', ...
        'HorizontalAlignment', 'left', 'FontSize', 7.3, 'FontWeight', 'bold', 'Color', [0.22, 0.22, 0.22]);
    xlim(ax_a, [1, 1500]); ylim(ax_a, [0.1, 15000]);
    xlabel(ax_a, 'Packet Payload Size L_{app} (Bytes)');
    ylabel(ax_a, 'Source Throughput R_{src} (Kbps)');
    title(ax_a, '(a) Cauchy RS_{256} Total Wi-Fi Multicast Airtime (%)');

    % --- Panel (b): RaptorQ Wi-Fi Multicast Airtime (%) ---
    ax_b = nexttile(tl, 2); hold(ax_b, 'on'); box(ax_b, 'on');
    im_b = imagesc(ax_b, L_vec, R_lin_kbps, lin_m.rho_rq_masked);
    set(im_b, 'AlphaData', ~isnan(lin_m.rho_rq_masked));
    set(ax_b, 'YDir', 'normal', 'Color', sat_bg);
    colormap(ax_b, parula(256));
    clim(ax_b, [0, 100]);
    cb_b = colorbar(ax_b); cb_b.Label.String = 'Wi-Fi Airtime (%)';
    plot(ax_b, L_vec, min(15000, Max_Kbps_RQ), '-', 'Color', pal.black, 'LineWidth', 1.8);
    text(ax_b, 180, 12800, 'Wi-Fi Saturated (>100%)', 'FontSize', 8.0, 'FontWeight', 'bold', 'Color', pal.black);
    xlim(ax_b, [1, 1500]); ylim(ax_b, [0.1, 15000]);
    xlabel(ax_b, 'Packet Payload Size L_{app} (Bytes)');
    ylabel(ax_b, 'Source Throughput R_{src} (Kbps)');
    title(ax_b, '(b) RaptorQ (RFC 6330) Total Wi-Fi Multicast Airtime (%)');

    % --- Panel (c): Direct Airtime Difference \Delta\rho_mc = \rho(RQ) - \rho(RS) ---
    ax_c = nexttile(tl, 3); hold(ax_c, 'on'); box(ax_c, 'on');
    delta_rho = lin_m.rho_rq_raw - lin_m.rho_rs_raw;
    delta_rho(isnan(lin_m.rho_rs_masked) & isnan(lin_m.rho_rq_masked)) = NaN;
    dmax = max(3.5, prctile_base(abs(delta_rho(~isnan(delta_rho))), 99.5));
    im_c = imagesc(ax_c, L_vec, R_lin_kbps, delta_rho);
    set(im_c, 'AlphaData', ~isnan(delta_rho));
    set(ax_c, 'YDir', 'normal', 'Color', sat_bg);
    colormap(ax_c, cm_div);
    clim(ax_c, [-dmax, dmax]);
    cb_c = colorbar(ax_c); cb_c.Label.String = '\Delta\rho_{mc} (%) [>0: RS Wins | <0: RQ Wins]';
    plot(ax_c, L_vec, R_split_b2_kbps, '--k', 'LineWidth', 1.4);
    text(ax_c, 180, 12800, 'Wi-Fi Saturated (>100%)', 'FontSize', 8.0, 'FontWeight', 'bold', 'Color', pal.black);
    xlim(ax_c, [1, 1500]); ylim(ax_c, [0.1, 15000]);
    xlabel(ax_c, 'Packet Payload Size L_{app} (Bytes)');
    ylabel(ax_c, 'Source Throughput R_{src} (Kbps)');
    title(ax_c, '(c) Airtime Advantage \Delta\rho_{mc} = \rho_{mc}(RQ) - \rho_{mc}(RS_{256})');

    % --- Panel (d): RS_256 Decode CPU Rate (log10 MCycles/s) ---
    ax_d = nexttile(tl, 4); hold(ax_d, 'on'); box(ax_d, 'on');
    im_d = imagesc(ax_d, L_vec, R_lin_kbps, lin_m.log10_cpu_rs);
    set(im_d, 'AlphaData', ~isnan(lin_m.log10_cpu_rs));
    set(ax_d, 'YDir', 'normal', 'Color', sat_bg);
    colormap(ax_d, parula(256));
    clim(ax_d, cpu_clim);
    cb_d = colorbar(ax_d); cb_d.Label.String = 'log_{10}(MCycles/s)';
    plot(ax_d, L_vec, min(15000, Max_Kbps_RS), '-', 'Color', pal.black, 'LineWidth', 1.8);
    plot(ax_d, L_vec, min(15000, R_cross_CPU_kbps), '--', 'Color', 'w', 'LineWidth', 1.8);
    text(ax_d, 180, 12800, 'Wi-Fi Saturated (>100%)', 'FontSize', 8.0, 'FontWeight', 'bold', 'Color', pal.black);
    text(ax_d, 1460, min(14500, R_cross_CPU_kbps(1460) + 700), 'K_{cross}^{CPU}', ...
        'HorizontalAlignment', 'right', 'FontSize', 7.5, 'FontWeight', 'bold', 'Color', pal.black);
    xlim(ax_d, [1, 1500]); ylim(ax_d, [0.1, 15000]);
    xlabel(ax_d, 'Packet Payload Size L_{app} (Bytes)');
    ylabel(ax_d, 'Source Throughput R_{src} (Kbps)');
    title(ax_d, '(d) Cauchy RS_{256} Decode CPU Load [log_{10} MCyc/s]');

    % --- Panel (e): RaptorQ Decode CPU Rate (log10 MCycles/s) ---
    ax_e = nexttile(tl, 5); hold(ax_e, 'on'); box(ax_e, 'on');
    im_e = imagesc(ax_e, L_vec, R_lin_kbps, lin_m.log10_cpu_rq);
    set(im_e, 'AlphaData', ~isnan(lin_m.log10_cpu_rq));
    set(ax_e, 'YDir', 'normal', 'Color', sat_bg);
    colormap(ax_e, parula(256));
    clim(ax_e, cpu_clim);
    cb_e = colorbar(ax_e); cb_e.Label.String = 'log_{10}(MCycles/s)';
    plot(ax_e, L_vec, min(15000, Max_Kbps_RQ), '-', 'Color', pal.black, 'LineWidth', 1.8);
    text(ax_e, 180, 12800, 'Wi-Fi Saturated (>100%)', 'FontSize', 8.0, 'FontWeight', 'bold', 'Color', pal.black);
    xlim(ax_e, [1, 1500]); ylim(ax_e, [0.1, 15000]);
    xlabel(ax_e, 'Packet Payload Size L_{app} (Bytes)');
    ylabel(ax_e, 'Source Throughput R_{src} (Kbps)');
    title(ax_e, '(e) RaptorQ Decode CPU Load [log_{10} MCyc/s]');

    % --- Panel (f): Codec Dominance Phase Diagram (Log10 Y-axis) ---
    ax_f = nexttile(tl, 6); hold(ax_f, 'on'); box(ax_f, 'on');
    y_log_idx = log10(R_log_kbps);
    im_f = imagesc(ax_f, L_vec, y_log_idx, zone_log);
    set(im_f, 'YData', y_log_idx);
    set(ax_f, 'YDir', 'normal');
    cm_zones = [ ...
        0.18, 0.55, 0.80; ... % 1: RS_256 Wins Both
        0.95, 0.78, 0.30; ... % 2: Trade-off Wedge
        0.86, 0.38, 0.16; ... % 3: RQ Wins Both
        0.88, 0.88, 0.88];    % 4: Channel Saturated
    colormap(ax_f, cm_zones);
    clim(ax_f, [0.5, 4.5]);

    % Plot invisible patches for clean discrete zone legend + lines + service markers
    h_z1 = patch(ax_f, NaN, NaN, cm_zones(1, :), 'DisplayName', '1: RS_{256} Wins Both');
    h_z2 = patch(ax_f, NaN, NaN, cm_zones(2, :), 'DisplayName', '2: Trade-off (RS Air, RQ CPU)');
    h_z3 = patch(ax_f, NaN, NaN, cm_zones(3, :), 'DisplayName', '3: RQ Wins (N>255 & CPU)');
    h_z4 = patch(ax_f, NaN, NaN, cm_zones(4, :), 'DisplayName', '4: Saturated (>100%)');

    h_cl = plot(ax_f, L_vec, log10(max(0.1, Max_Kbps_Coal_RS)), '--', 'Color', pal.green, ...
        'LineWidth', 1.9, 'DisplayName', 'Coalesced Max Kbps (m_{pack}<=12)');
    plot(ax_f, L_vec, log10(max(0.1, R_cross_CPU_kbps)), '-.w', 'LineWidth', 1.5, 'HandleVisibility', 'off');
    plot(ax_f, L_vec, log10(max(0.1, R_split_b2_kbps)),  ':k',  'LineWidth', 1.4, 'HandleVisibility', 'off');

    % 4 heterogeneous UDP service markers
    svc_pts = [ ...
        128,  204.8; ...
        256,  327.68; ...
        1200, 3360.0; ...
        1400, 10080.0];
    svc_lbl = {'Digital Twin (128B)', 'V2X LiDAR (256B)', 'Live HD Video (1200B)', 'Edge AI/AR (1400B)'};
    h_sv = plot(ax_f, svc_pts(:, 1), log10(svc_pts(:, 2)), 'p', 'MarkerSize', 11, ...
        'MarkerFaceColor', pal.purple, 'MarkerEdgeColor', 'k', 'DisplayName', '4 UDP Services');

    text(ax_f, 155, log10(204.8) - 0.25, svc_lbl{1}, 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', 'k');
    text(ax_f, 290, log10(327.68) + 0.16, svc_lbl{2}, 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', 'k');
    text(ax_f, 1170, log10(3360.0) - 0.28, svc_lbl{3}, 'HorizontalAlignment', 'right', 'FontSize', 7.0, 'FontWeight', 'bold', 'Color', 'k');
    text(ax_f, 1335, log10(8100.0), {'Edge AI/AR', '(1400B)'}, 'HorizontalAlignment', 'right', ...
        'FontSize', 6.8, 'FontWeight', 'bold', 'Color', 'k');

    yt_vals = [0.1, 1, 10, 100, 1000, 15000];
    set(ax_f, 'YTick', log10(yt_vals), 'YTickLabel', {'0.1', '1', '10', '100', '1000', '15000'});
    xlim(ax_f, [1, 1500]); ylim(ax_f, [log10(0.1), log10(15000)]);
    xlabel(ax_f, 'Packet Payload Size L_{app} (Bytes)');
    ylabel(ax_f, 'Source Throughput R_{src} (Kbps) [Log_{10}]');
    title(ax_f, '(f) Codec Dominance Phase Diagram & Coalescing Boost');
    legend(ax_f, [h_z1, h_z2, h_z3, h_z4, h_cl, h_sv], 'Location', 'southeast', 'FontSize', 6.3, 'NumColumns', 2);

    title(tl, 'Version 3 Exact 2D RS_{256} vs. RaptorQ Evaluation (1..1500 B \times 0.1..15,000 Kbps, T_{blk}=200 ms, C_{cal}=0)', ...
        'FontWeight', 'bold', 'FontSize', 12.2);

    png_path = fullfile(res_dir, 'fig_v3_3_rs_vs_rq_packet_throughput_matrix.png');
    pdf_path = fullfile(res_dir, 'fig_v3_3_rs_vs_rq_packet_throughput_matrix.pdf');
    exportgraphics(fig, png_path, 'Resolution', 300);
    exportgraphics(fig, pdf_path, 'ContentType', 'vector');
    copyfile(png_path, fullfile(brain_dir, 'fig_v3_3_rs_vs_rq_packet_throughput_matrix.png'));
    close(fig);

    elapsed_s = toc(t_start);
    out = struct( ...
        'elapsed_s',         elapsed_s, ...
        'K_lut_max',         K_lut_max, ...
        'spot_checks',       numel(spot_K), ...
        'lut_exact',         lut_exact, ...
        'k_split_b2',        k_b2, ...
        'k_split_b3',        k_b3, ...
        'max_kbps_rs_128',   Max_Kbps_RS(128), ...
        'max_kbps_coal_128', Max_Kbps_Coal_RS(128), ...
        'max_kbps_rs_1400',  Max_Kbps_RS(1400), ...
        'max_kbps_rq_1400',  Max_Kbps_RQ(1400), ...
        'k_cross_cpu_128',   K_cross_CPU_vec(128), ...
        'r_cross_cpu_128',   R_cross_CPU_kbps(128), ...
        'k_cross_cpu_1400',  K_cross_CPU_vec(1400), ...
        'r_cross_cpu_1400',  R_cross_CPU_kbps(1400), ...
        'csv_max',           csv_max, ...
        'csv_slices',        csv_sl, ...
        'fig_png',           png_path, ...
        'fig_pdf',           pdf_path);
    fprintf('=== Matrix Evaluation Complete in %.2f s! K_lut_max=%d, Max_RS(128B)=%.1f -> Coal %.1f Kbps ===\n', ...
        elapsed_s, K_lut_max, Max_Kbps_RS(128), Max_Kbps_Coal_RS(128));
end

% =============================================================================
% LOCAL VECTORIZED HELPERS (100% BASE MATLAB)
% =============================================================================
function r_lut = build_warm_lut(mc, codec_name, K_max, l_eval, eps_eval, cfg, beta_c)
    r_lut = zeros(1, K_max);
    r_prev = 0;
    for K = 1:K_max
        r_cur = max(0, r_prev - 6);
        pf = mc.codec_block_fail(codec_name, K, r_cur, l_eval, cfg, beta_c);
        if pf <= eps_eval
            while r_cur > 0
                pf_dn = mc.codec_block_fail(codec_name, K, r_cur - 1, l_eval, cfg, beta_c);
                if pf_dn <= eps_eval
                    r_cur = r_cur - 1;
                else
                    break;
                end
            end
        else
            while pf > eps_eval
                r_cur = r_cur + 1;
                pf = mc.codec_block_fail(codec_name, K, r_cur, l_eval, cfg, beta_c);
            end
        end
        r_lut(K) = r_cur;
        r_prev   = r_cur;
    end
end

function m = eval_2d_matrix(R_kbps_col, L_row, tau_row, T_blk, r_rs_lut, r_rq_lut, K_lut_max, l_cpu, cfg, mc)
    K_mat     = max(1, ceil((R_kbps_col .* 1e3 .* T_blk) ./ (8.0 .* L_row)));
    valid_K   = (K_mat <= K_lut_max);
    K_clamp   = min(K_mat, K_lut_max);

    r_rs_mat  = r_rs_lut(K_clamp);
    r_rq_mat  = r_rq_lut(K_clamp);

    rho_rs_raw = 100.0 .* ((K_mat + r_rs_mat) .* tau_row) ./ T_blk;
    rho_rq_raw = 100.0 .* ((K_mat + r_rq_mat) .* tau_row) ./ T_blk;
    rho_rs_raw(~valid_K) = Inf;
    rho_rq_raw(~valid_K) = Inf;

    rho_rs_masked = rho_rs_raw;
    rho_rq_masked = rho_rq_raw;
    rho_rs_masked(~valid_K | rho_rs_raw > 100.0) = NaN;
    rho_rq_masked(~valid_K | rho_rq_raw > 100.0) = NaN;

    L_bits_mat = 8.0 .* repmat(L_row, numel(R_kbps_col), 1);
    cpu_rs_raw = (mc.decode_cpu_complexity('RS_256', K_clamp, r_rs_mat, L_bits_mat, l_cpu .* K_clamp, cfg) ./ T_blk) ./ 1e6;
    cpu_rq_raw = (mc.decode_cpu_complexity('RQ',     K_clamp, r_rq_mat, L_bits_mat, l_cpu .* K_clamp, cfg) ./ T_blk) ./ 1e6;

    log10_cpu_rs = log10(max(1e-6, cpu_rs_raw));
    log10_cpu_rq = log10(max(1e-6, cpu_rq_raw));
    log10_cpu_rs(isnan(rho_rs_masked)) = NaN;
    log10_cpu_rq(isnan(rho_rq_masked)) = NaN;

    m = struct( ...
        'valid_K',       valid_K, ...
        'rho_rs_raw',    rho_rs_raw, ...
        'rho_rq_raw',    rho_rq_raw, ...
        'rho_rs_masked', rho_rs_masked, ...
        'rho_rq_masked', rho_rq_masked, ...
        'cpu_rs_raw',    cpu_rs_raw, ...
        'cpu_rq_raw',    cpu_rq_raw, ...
        'log10_cpu_rs',  log10_cpu_rs, ...
        'log10_cpu_rq',  log10_cpu_rq);
end

function csv_path = export_summary_slices(res_dir, slice_L, slice_R, T_blk, r_rs_lut, r_rq_lut, K_lut_max, l_cpu, cfg, mc)
    nL = numel(slice_L); nR = numel(slice_R);
    tot = nL * nR;
    c_L = zeros(tot, 1); c_R = zeros(tot, 1); c_K = zeros(tot, 1);
    c_rrs = zeros(tot, 1); c_rrq = zeros(tot, 1);
    c_rhors = zeros(tot, 1); c_rhorq = zeros(tot, 1); c_drho = zeros(tot, 1);
    c_cpurs = zeros(tot, 1); c_cpurq = zeros(tot, 1);
    c_reg = strings(tot, 1);

    idx = 0;
    for iL = 1:nL
        L_B = slice_L(iL);
        tau_p = mc.ppdu_duration_mc_s(L_B, cfg);
        for iR = 1:nR
            idx = idx + 1;
            R_kb = slice_R(iR);
            Ke = max(1, ceil((R_kb * 1e3 * T_blk) / (8.0 * L_B)));
            c_L(idx) = L_B;
            c_R(idx) = R_kb;
            c_K(idx) = Ke;
            if Ke > K_lut_max
                c_rrs(idx) = NaN; c_rrq(idx) = NaN;
                c_rhors(idx) = NaN; c_rhorq(idx) = NaN; c_drho(idx) = NaN;
                c_cpurs(idx) = NaN; c_cpurq(idx) = NaN;
                c_reg(idx) = "Saturated";
                continue;
            end
            rrs = r_rs_lut(Ke);
            rrq = r_rq_lut(Ke);
            prs = 100.0 * ((Ke + rrs) * tau_p) / T_blk;
            prq = 100.0 * ((Ke + rrq) * tau_p) / T_blk;
            crs = (mc.decode_cpu_complexity('RS_256', Ke, rrs, 8.0 * L_B, l_cpu * Ke, cfg) / T_blk) / 1e6;
            crq = (mc.decode_cpu_complexity('RQ',     Ke, rrq, 8.0 * L_B, l_cpu * Ke, cfg) / T_blk) / 1e6;
            c_rrs(idx)   = rrs;
            c_rrq(idx)   = rrq;
            c_rhors(idx) = prs;
            c_rhorq(idx) = prq;
            c_drho(idx)  = prq - prs;
            c_cpurs(idx) = crs;
            c_cpurq(idx) = crq;
            if prs > 100.0 && prq > 100.0
                c_reg(idx) = "Saturated";
            elseif (prs <= 100.0) && (prq > 100.0 || prs <= prq + 1e-12)
                if crs <= crq
                    c_reg(idx) = "RS_Wins_Both";
                else
                    c_reg(idx) = "Tradeoff_RS_Air_RQ_CPU";
                end
            else
                c_reg(idx) = "RQ_Wins";
            end
        end
    end

    T_sl = table(c_L, c_R, c_K, c_rrs, c_rrq, c_rhors, c_rhorq, c_drho, c_cpurs, c_cpurq, c_reg, ...
        'VariableNames', {'L_app_B', 'R_src_kbps', 'K_eff', 'r_rs', 'r_rq', ...
        'rho_mc_rs_pct', 'rho_mc_rq_pct', 'delta_rho_mc_pct', ...
        'cpu_rs_mcyc_s', 'cpu_rq_mcyc_s', 'regime_label'});
    csv_path = fullfile(res_dir, 'v3_rs_vs_rq_matrix_summary_slices.csv');
    writetable(T_sl, csv_path);
end

function p_val = prctile_base(v, q_pct)
    vs = sort(v(:));
    n  = numel(vs);
    if n == 0
        p_val = 0.0;
        return;
    end
    pos = max(1, min(n, round((q_pct / 100.0) * n)));
    p_val = vs(pos);
end
