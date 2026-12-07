function ref_out = plot_thesis_reference_comparison(varargin)
%PLOT_THESIS_REFERENCE_COMPARISON Plot Unicast Bandwidth vs. Allocated FEC % for 1..4 Video Streams.
%
%   ref_out = PLOT_THESIS_REFERENCE_COMPARISON() runs our zero-calibration
%   (C_cal = 0) first-principles Journal 1 MATLAB mathematical model configured
%   with the exact reference video stream setup from the PhD Thesis (Chapters 3
%   and 7: 1.5 Mbps MPEG-TS/UDP streams, 7 x 188-byte = 1316-byte payload,
%   19.5 Mbps Multicast HT-MCS 2, and 65 Mbps Unicast HT-MCS 7 with B = 11
%   A-MPDU aggregation) across 1, 2, 3, and 4 concurrent streams and 0%..45%
%   allocated FEC percentage.
%
%   Generates a clear, intuitive 3-panel figure (`fig7_thesis_reference_video_streams`)
%   directly comparable to the Thesis benchmark graphs:
%     - Panel (a) [cf. Thesis Fig. 171]: Available Unicast Bandwidth (Mbps) vs.
%                 Allocated FEC Percentage (%) for 1, 2, 3, and 4 Video Streams.
%     - Panel (b) [cf. Thesis Fig. 22 & Fig. 172]: Additional Unicast Bandwidth
%                 Gained (Mbps) by reducing FEC from the 40% non-SDN baseline
%                 down to 0%..40% for 1, 2, 3, and 4 Video Streams.
%     - Panel (c) [cf. Thesis Fig. 173 & Table 20]: Linear Scalability of
%                 Unicast Bandwidth Gain (Mbps) vs. Number of Video Streams (1..4)
%                 at 0%, 10%, 20%, and 30% allocated FEC levels.
%
%   Optional Name-Value Pairs:
%     'ShowFigures'       : true (default interactive) | false (batch)
%     'SaveResults'       : true (default) | false
%     'OutputDir'         : directory for PNG/PDF/CSV (default: `<matlab>/results`)
%     'UnicastRate_Mbps'  : Unicast PHY rate in Mbps (default: 65.0 = HT-MCS 7;
%                           can also pass 58.5 for HT-MCS 6, etc.)
%     'StreamBitrate_Mbps': Source video rate per stream (default: 1.50 Mbps,
%                           matching Thesis Table 6; pass 1.84 for K_pkt=35)
%
%   Toolbox Dependencies: NONE.

    this_dir = fileparts(mfilename('fullpath'));
    addpath(this_dir);

    % Parse optional Name-Value settings
    is_interactive = usejava('desktop') && ~batchStartupOptionUsed;
    opts = struct();
    opts.ShowFigures        = is_interactive;
    opts.SaveResults        = true;
    opts.OutputDir          = fullfile(this_dir, 'results');
    opts.UnicastRate_Mbps   = 65.0; % HT-MCS 7 (65 Mbps), matching Thesis Fig. 22 & Fig. 171
    opts.StreamBitrate_Mbps = 1.50; % 1500 kbps reference video stream, matching Thesis Table 6

    if mod(numel(varargin), 2) ~= 0
        error('plot_thesis_reference_comparison:InvalidArgs', 'Arguments must be Name, Value pairs.');
    end
    for idx = 1:2:numel(varargin)
        k = lower(char(varargin{idx}));
        v = varargin{idx + 1};
        switch k
            case 'showfigures',        opts.ShowFigures        = logical(v);
            case 'saveresults',        opts.SaveResults        = logical(v);
            case 'outputdir',          opts.OutputDir          = char(v);
            case 'unicastrate_mbps',   opts.UnicastRate_Mbps   = double(v);
            case 'streambitrate_mbps', opts.StreamBitrate_Mbps = double(v);
            otherwise
                error('plot_thesis_reference_comparison:UnknownOption', 'Unknown option "%s".', k);
        end
    end

    % =========================================================================
    % 1. CONFIGURE REFERENCE VIDEO STREAM PARAMETERS (MATCHING THESIS CH. 3 & 7)
    % =========================================================================
    % - 7 x 188-byte MPEG-TS packets per UDP datagram (S_sym = 188*8 = 1504 bits, G = 7)
    % - 200 ms protection block window (T_w = 0.200 s)
    % - At 1.50 Mbps video rate: K_pkt = ceil(1.50e6 * 0.200 / (7 * 1504)) = 29 packets/block
    % - Multicast PHY rate = 19.5 Mbps (802.11n HT-MCS 2, 20 MHz)
    % - Unicast PHY rate   = 65.0 Mbps (802.11n HT-MCS 7, 20 MHz, B = 11 A-MPDU, RTS/CTS + BA)
    % - Clean channel (d_int = 0) so we isolate the exact Unicast-vs-Allocated-FEC relationship,
    %   plus U = 50 reporting UEs (1 report every 10 s, consolidated UDP feedback).
    S_sym_bits = 188 * 8; % 1504 bits
    G_sym      = 7;       % 7 MPEG-TS packets per UDP datagram (1316 B + 4 B FEC hdr = 1320 B)
    T_w_sec    = 0.200;   % 200 ms RaptorQ window
    K_pkt_ref  = ceil((opts.StreamBitrate_Mbps * 1e6 * T_w_sec) / (G_sym * S_sym_bits));

    cfg = default_system_config( ...
        'BlockWindow_s',       T_w_sec, ...
        'SourcePktsPerBlock',  K_pkt_ref, ...
        'SourceSymbolsPerPkt', G_sym, ...
        'RepairSymbolsPerPkt', G_sym, ...
        'SymbolSize_bits',     S_sym_bits, ...
        'FeedbackPeriod_s',    10.0, ...
        'FeedbackSchema',      'consolidated', ...
        'NumUEsPerAP',         50, ...
        'InterferenceDutyCycle', 0.0, ...
        'CCAMode',             1);

    cfg.wifi.R_phy_uc = opts.UnicastRate_Mbps * 1e6;
    cfg.flow.R_max    = 80;
    cfg.flow.layer_sizes = ones(1, 80);
    cfg.flow.L_max    = 80;
    cfg.flow.C_layers = 0:80;

    uc  = unicast_renewal_goodput();
    fec = raptorq_block_sizing();

    % =========================================================================
    % 2. SWEEP ALLOCATED FEC PERCENTAGE (0% TO 40%) FOR 1, 2, 3, 4 VIDEO STREAMS
    % =========================================================================
    % Note on X-axis convention in the Thesis (Fig. 22 & Fig. 171):
    % "Allocated FEC Percentage L (%)" in Bx-WiFi specifies the protected channel
    % loss percentage L in [0%, 40%], where total packets sent per block are:
    %   (i)  Direct percentage allocation: N_pkt = ceil((K + E)/(1 - L)), E = 2 symbols
    %        (at L = 40%, r_40 = ceil((29*7 + 2)/(7*(1 - 0.40))) - 29 = 20 repair pkts).
    %   (ii) Rigorous Q1 Binomial-tail SLA allocation: r_i^*(L; eps_blk = 10^{-3}),
    %        which adds finite-block statistical margin so 99.9% of 200 ms blocks decode!
    % We compute BOTH so the user can see the exact 1-to-1 comparison with their Thesis!

    fec_pct_vec = 0:1:40; % 0% to 40% in 1% steps (matching Thesis Fig. 171 & Fig. 22!)
    n_fec       = numel(fec_pct_vec);
    streams_vec = [1, 2, 3, 4];

    % Precompute repair packet count at each allocated FEC % (0%..40%)
    r_alloc_direct = fec.legacy_mean_rate(fec_pct_vec / 100.0, K_pkt_ref, G_sym, 2, cfg.flow.R_max);
    r_alloc_q1_sla = fec.min_repair_sym(fec_pct_vec / 100.0, K_pkt_ref, G_sym, 1e-3, cfg.flow.R_max, 1.0, 2.0);

    r_baseline_40_direct = r_alloc_direct(end); % Static 40% non-SDN baseline
    r_baseline_40_q1     = r_alloc_q1_sla(end); % Static 40% SLA-rigorous baseline

    BW_avail_direct_Mbps = zeros(numel(streams_vec), n_fec);
    BW_gain_direct_Mbps  = zeros(numel(streams_vec), n_fec);
    BW_avail_q1_Mbps     = zeros(numel(streams_vec), n_fec);
    BW_gain_q1_Mbps      = zeros(numel(streams_vec), n_fec);

    for is = 1:numel(streams_vec)
        S = streams_vec(is);
        cfg_s = cfg;
        cfg_s.sim.S_flows = S;
        flows_s = repmat(cfg_s.flow, 1, S);

        for il = 1:n_fec
            % (i) Direct allocated FEC percentage L (0%..40%)
            cfg_s.flow.r_static = r_baseline_40_direct;
            for f_idx = 1:S, flows_s(f_idx).r_static = r_baseline_40_direct; end
            ev_dir = uc.evaluate_reclamation(cfg_s, repmat(r_alloc_direct(il), 1, S), flows_s, 50, S);
            BW_avail_direct_Mbps(is, il) = ev_dir.BW_uc_sdn_bps / 1e6;
            BW_gain_direct_Mbps(is, il)  = (ev_dir.BW_uc_sdn_bps - ev_dir.BW_uc_base_bps) / 1e6;

            % (ii) Rigorous Q1 Binomial-tail SLA sizing for pre-FEC loss L (0%..40%)
            cfg_s.flow.r_static = r_baseline_40_q1;
            for f_idx = 1:S, flows_s(f_idx).r_static = r_baseline_40_q1; end
            ev_q1 = uc.evaluate_reclamation(cfg_s, repmat(r_alloc_q1_sla(il), 1, S), flows_s, 50, S);
            BW_avail_q1_Mbps(is, il) = ev_q1.BW_uc_sdn_bps / 1e6;
            BW_gain_q1_Mbps(is, il)  = (ev_q1.BW_uc_sdn_bps - ev_q1.BW_uc_base_bps) / 1e6;
        end
    end

    % Pure 0-stream saturated unicast ceiling (to compare against Thesis Ch. 3 Table 5 C = 54.66 Mbps!)
    uc_pure = uc.markov_unicast_rate(cfg, 0.0, 1);
    bud_0   = uc.airtime_budget(cfg, [], [], 0, 0);
    unicast_0stream_Mbps = (1.0 - bud_0.rho_admin) * uc_pure.R_eff_bps / 1e6;

    % Extract Table 20 equivalent values at [0%, 10%, 20%, 30%] allocated FEC
    key_pcts = [0, 10, 20, 30];
    key_cols = [1, 11, 21, 31];
    gain_at_keys_direct = BW_gain_direct_Mbps(:, key_cols);
    gain_at_keys_q1     = BW_gain_q1_Mbps(:, key_cols);

    % =========================================================================
    % 3. PLOT FAMILIAR THESIS-STYLE 3-PANEL REFERENCE COMPARISON FIGURE
    % =========================================================================
    if opts.ShowFigures, vis_mode = 'on'; else, vis_mode = 'off'; end
    fig = figure('Name', 'Thesis Reference Comparison: Unicast Bandwidth vs Allocated FEC % (1-4 Streams)', ...
        'Color', 'w', 'Position', [70, 70, 1460, 470], 'Visible', vis_mode);
    tl = tiledlayout(fig, 1, 3, 'TileSpacing', 'compact', 'Padding', 'compact');
    title(tl, sprintf('Reference Video Stream Check (cf. Thesis Figs. 22 & 171-173): Unicast MCS=%.0f Mbps, Multicast MCS=19.5 Mbps, C_{cal}=0', ...
        opts.UnicastRate_Mbps), 'FontWeight', 'bold', 'FontSize', 12);

    % Colours and markers deliberately aligned with Thesis Figs. 171-172 for instant recognition!
    st_cols    = {[0.00, 0.45, 0.74], [0.85, 0.33, 0.10], [0.93, 0.69, 0.13], [0.49, 0.18, 0.56]};
    st_markers = {'x', 's', '^', 'o'};
    st_styles  = {'-', '-.', '-', '-'};

    % --- Panel (a): Available Unicast Bandwidth vs Allocated FEC % (cf. Thesis Fig. 171) ---
    nexttile(tl, 1);
    hold on; grid on; box on;
    mk_idx = 1:4:n_fec; % Place clear markers every 4% so lines aren't cluttered
    for is = 1:4
        plot(fec_pct_vec, BW_avail_direct_Mbps(is, :), st_styles{is}, ...
            'Color', st_cols{is}, 'LineWidth', 2.1, ...
            'Marker', st_markers{is}, 'MarkerIndices', mk_idx, 'MarkerSize', 6, ...
            'DisplayName', sprintf('%d Video Stream(s) [Direct FEC %%]', is));
        % Faint dotted line showing exact Q1 Binomial-tail SLA sizing for the same pre-FEC loss %
        plot(fec_pct_vec, BW_avail_q1_Mbps(is, :), ':', ...
            'Color', st_cols{is}, 'LineWidth', 1.5, 'HandleVisibility', 'off');
    end
    % Dummy legend entry explaining dotted overlay
    plot(nan, nan, 'k:', 'LineWidth', 1.5, 'DisplayName', 'Dotted = Exact Binomial SLA Sizing');
    xlabel('Allocated FEC / Target Loss Percentage (%)');
    ylabel('Available Unicast Bandwidth (Mbps)');
    title('(a) Available Unicast Bandwidth vs. FEC % (cf. Fig. 171)');
    legend('Location', 'southwest', 'FontSize', 8);
    xlim([0, 40]); ylim([0, 60]);

    % --- Panel (b): Unicast Bandwidth Gained vs 40% Baseline (cf. Thesis Fig. 22 & Fig. 172) ---
    nexttile(tl, 2);
    hold on; grid on; box on;
    for is = 1:4
        plot(fec_pct_vec, BW_gain_direct_Mbps(is, :), st_styles{is}, ...
            'Color', st_cols{is}, 'LineWidth', 2.1, ...
            'Marker', st_markers{is}, 'MarkerIndices', mk_idx, 'MarkerSize', 6, ...
            'DisplayName', sprintf('%d Video Stream(s)', is));
    end
    % Annotate the Thesis p. 55 reference check point (4 streams, 40% -> 20% FEC)
    g_4s_20 = BW_gain_direct_Mbps(4, 21);
    plot(20, g_4s_20, 'kp', 'MarkerFaceColor', 'y', 'MarkerSize', 11, ...
        'DisplayName', sprintf('4 Streams @ 20%% FEC: +%.2f Mbps', g_4s_20));
    xlabel('Allocated FEC Percentage (%) [Reduced From 40% Baseline]');
    ylabel('Additional Unicast Bandwidth Made Available (Mbps)');
    title('(b) Unicast Bandwidth Gained vs. 40% Baseline (cf. Figs. 22, 172)');
    legend('Location', 'northeast', 'FontSize', 8);
    xlim([0, 40]); ylim([0, max(22, ceil(max(BW_gain_direct_Mbps(:)) + 2))]);

    % --- Panel (c): Linear Scalability vs Number of Video Streams (cf. Thesis Fig. 173) ---
    nexttile(tl, 3);
    hold on; grid on; box on;
    lvl_cols = {[0.08, 0.55, 0.25], [0.00, 0.62, 0.73], [0.55, 0.12, 0.58], [0.85, 0.38, 0.05]};
    lvl_mk   = {'o', 's', 'd', '^'};
    for ik = 1:numel(key_pcts)
        plot(streams_vec, gain_at_keys_direct(:, ik), '-', ...
            'Color', lvl_cols{ik}, 'LineWidth', 2.2, ...
            'Marker', lvl_mk{ik}, 'MarkerFaceColor', lvl_cols{ik}, 'MarkerSize', 7, ...
            'DisplayName', sprintf('Allocated FEC: %d%%', key_pcts(ik)));
    end
    xticks([1, 2, 3, 4]);
    xlabel('Number of Concurrent Reference Video Streams (S)');
    ylabel('Unicast Bandwidth Gain vs. 40% Baseline (Mbps)');
    title('(c) Linear Scaling vs. Number of Streams (cf. Fig. 173)');
    legend('Location', 'northwest', 'FontSize', 8.5);
    xlim([0.8, 4.2]); ylim([0, max(22, ceil(max(gain_at_keys_direct(:)) + 2))]);

    saved_files = {};
    if opts.SaveResults
        if ~exist(opts.OutputDir, 'dir'), mkdir(opts.OutputDir); end
        png_p = fullfile(opts.OutputDir, 'fig7_thesis_reference_video_streams.png');
        pdf_p = fullfile(opts.OutputDir, 'fig7_thesis_reference_video_streams.pdf');
        exportgraphics(fig, png_p, 'Resolution', 300);
        exportgraphics(fig, pdf_p, 'ContentType', 'vector');
        saved_files = {png_p, pdf_p};

        % Export CSV side-by-side table for easy inspection in Excel / MATLAB
        T_ref = table(fec_pct_vec(:), ...
            BW_avail_direct_Mbps(1,:).', BW_avail_direct_Mbps(2,:).', ...
            BW_avail_direct_Mbps(3,:).', BW_avail_direct_Mbps(4,:).', ...
            BW_gain_direct_Mbps(1,:).',  BW_gain_direct_Mbps(2,:).', ...
            BW_gain_direct_Mbps(3,:).',  BW_gain_direct_Mbps(4,:).', ...
            'VariableNames', {'Allocated_FEC_Pct', ...
            'Avail_Unicast_1Stream_Mbps', 'Avail_Unicast_2Streams_Mbps', ...
            'Avail_Unicast_3Streams_Mbps', 'Avail_Unicast_4Streams_Mbps', ...
            'Gain_vs_40Pct_1Stream_Mbps', 'Gain_vs_40Pct_2Streams_Mbps', ...
            'Gain_vs_40Pct_3Streams_Mbps', 'Gain_vs_40Pct_4Streams_Mbps'});
        writetable(T_ref, fullfile(opts.OutputDir, 'ref_thesis_1to4_video_streams.csv'));
    end
    if ~opts.ShowFigures
        close(fig);
    end

    % Print clear human-readable comparison table to console
    fprintf('\n=========================================================================\n');
    fprintf('  THESIS REFERENCE VIDEO STREAM COMPARISON (1..4 STREAMS, MCS=7 65 Mbps)\n');
    fprintf('=========================================================================\n');
    fprintf('  0-Stream Pure Unicast Goodput (C_cal=0): %.2f Mbps (cf. Thesis Ch.3 Table 5: 54.66 Mbps)\n', ...
        unicast_0stream_Mbps);
    fprintf('  4-Stream Gain Reducing 40%% -> 20%% FEC  : +%.2f Mbps (cf. Thesis Ch.3 p.55: ~9.00 Mbps)\n', ...
        g_4s_20);
    fprintf('\n  Unicast Bandwidth Gain vs. 40%% Baseline (Mbps) [cf. Thesis Table 20]:\n');
    fprintf('  Streams |   0%% FEC  |  10%% FEC  |  20%% FEC  |  30%% FEC  | Scaling\n');
    fprintf('  --------+-----------+-----------+-----------+-----------+---------\n');
    for is = 1:4
        mult = gain_at_keys_direct(is, 3) / max(1e-9, gain_at_keys_direct(1, 3));
        fprintf('     %d    |  +%5.2f   |  +%5.2f   |  +%5.2f   |  +%5.2f   |  %.2fx\n', ...
            is, gain_at_keys_direct(is, 1), gain_at_keys_direct(is, 2), ...
            gain_at_keys_direct(is, 3), gain_at_keys_direct(is, 4), mult);
    end
    fprintf('=========================================================================\n');

    ref_out = struct();
    ref_out.fec_pct_vec          = fec_pct_vec;
    ref_out.streams_vec          = streams_vec;
    ref_out.unicast_0stream_Mbps = unicast_0stream_Mbps;
    ref_out.BW_avail_direct_Mbps = BW_avail_direct_Mbps;
    ref_out.BW_gain_direct_Mbps  = BW_gain_direct_Mbps;
    ref_out.BW_avail_q1_Mbps     = BW_avail_q1_Mbps;
    ref_out.BW_gain_q1_Mbps      = BW_gain_q1_Mbps;
    ref_out.gain_at_keys_direct  = gain_at_keys_direct;
    ref_out.gain_at_keys_q1      = gain_at_keys_q1;
    ref_out.saved_files          = saved_files;
end

