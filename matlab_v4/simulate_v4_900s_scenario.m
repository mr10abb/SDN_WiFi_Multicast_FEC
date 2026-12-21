function [ts, summary] = simulate_v4_900s_scenario(scen, arch_id, codec_lut, ref_cache)
%SIMULATE_V4_900S_SCENARIO Run a 900 s dynamic Bx-SDN v4 simulation for one seed/architecture.
%
%   [ts, summary] = SIMULATE_V4_900S_SCENARIO(scen, arch_id, codec_lut, ref_cache)
%   executes the 900 x 1 s epoch simulation of architecture `arch_id` (any of
%   the 15 canonical manifest variants plus 2 targeted ablations) over the
%   precomputed scenario struct `scen` returned by `load_v4_scenario`.
%
%   Outputs:
%     ts      - struct of 900 x 1 double trajectories (t_sec = 0..899 plus all
%               21 standardized reliability, airtime, wired, TCAM, feedback,
%               latency, and codec metrics).
%     summary - scalar struct with 900 s means, cumulative SI decimal gigabyte
%               integrals (cumUnicastGb, cumWiredCoreGb, cumPrunedWiredSavedGb),
%               cumSlaOutageSec, total codecSwitches, six-chapter unicast GB
%               breakdown, and cache helper scalars (meanMcRho).
%
%   Toolbox Dependencies: NONE (100% base MATLAB).

    if nargin < 3 || isempty(codec_lut)
        codec_lut = raptorq_rref_partial_v4('init');
    end
    if nargin < 4 || isempty(ref_cache)
        ref_cache = struct();
    end

    out = baselines_and_wired_v4('run', scen, arch_id, codec_lut, ref_cache);

    ts = struct();
    ts.t_sec                     = double(scen.t_ep(:));
    ts.protectedPreFecLoss       = out.protectedPreFecLoss;
    ts.protectedPostFecBlkFail   = out.protectedPostFecBlkFail;
    ts.allCohortPostFecBlkFail   = out.allCohortPostFecBlkFail;
    ts.postFecPktPdr             = out.postFecPktPdr;
    ts.framePdr                  = out.framePdr;
    ts.keyframePdr               = out.keyframePdr;
    ts.partialSalvagedPktsPerSec = out.partialSalvagedPktsPerSec;
    ts.totalUnicastMbps          = out.totalUnicastMbps;
    ts.cleanZoneUnicastMbps      = out.cleanZoneUnicastMbps;
    ts.impairedZoneUnicastMbps   = out.impairedZoneUnicastMbps;
    ts.wiredIngressMbps          = out.wiredIngressMbps;
    ts.wiredCoreMbps             = out.wiredCoreMbps;
    ts.prunedWiredSavingsMbps    = out.prunedWiredSavingsMbps;
    ts.meanCoreTcamRules         = out.meanCoreTcamRules;
    ts.openFlowModsPerSec        = out.openFlowModsPerSec;
    ts.feedbackKbps              = out.feedbackKbps;
    ts.feedbackAirtimePct        = out.feedbackAirtimePct;
    ts.multicastP50DelayMs       = out.multicastP50DelayMs;
    ts.multicastP99DelayMs       = out.multicastP99DelayMs;
    ts.rs256BlockFrac            = out.rs256BlockFrac;
    ts.codecSwitches             = out.codecSwitches;
    ts.slaOutageSec              = out.slaOutageSec;

    % Six 150 s chapters (P1..P6) cumulative unicast goodput [GB]
    six_uc_gb = zeros(1, 6);
    for ch = 1:6
        i0 = (ch - 1) * 150 + 1;
        i1 = min(scen.T_ep, ch * 150);
        six_uc_gb(ch) = sum(ts.totalUnicastMbps(i0:i1)) * 1e6 / 8e9;
    end

    summary = struct();
    summary.exp_id                    = scen.exp_id;
    summary.seed_id                   = scen.seed_id;
    summary.arch_id                   = out.arch_id;
    summary.display_name              = out.display_name;
    summary.protectedPreFecLoss       = mean(ts.protectedPreFecLoss);
    summary.protectedPostFecBlkFail   = mean(ts.protectedPostFecBlkFail);
    summary.allCohortPostFecBlkFail   = mean(ts.allCohortPostFecBlkFail);
    summary.postFecPktPdr             = mean(ts.postFecPktPdr);
    summary.framePdr                  = mean(ts.framePdr);
    summary.keyframePdr               = mean(ts.keyframePdr);
    summary.partialSalvagedPktsPerSec = mean(ts.partialSalvagedPktsPerSec);
    summary.totalUnicastMbps          = mean(ts.totalUnicastMbps);
    summary.cleanZoneUnicastMbps      = mean(ts.cleanZoneUnicastMbps);
    summary.impairedZoneUnicastMbps   = mean(ts.impairedZoneUnicastMbps);
    summary.wiredIngressMbps          = mean(ts.wiredIngressMbps);
    summary.wiredCoreMbps             = mean(ts.wiredCoreMbps);
    summary.prunedWiredSavingsMbps    = mean(ts.prunedWiredSavingsMbps);
    summary.meanCoreTcamRules         = mean(ts.meanCoreTcamRules);
    summary.openFlowModsPerSec        = mean(ts.openFlowModsPerSec);
    summary.feedbackKbps              = mean(ts.feedbackKbps);
    summary.feedbackAirtimePct        = mean(ts.feedbackAirtimePct);
    summary.multicastP50DelayMs       = mean(ts.multicastP50DelayMs);
    summary.multicastP99DelayMs       = mean(ts.multicastP99DelayMs);
    summary.rs256BlockFrac            = mean(ts.rs256BlockFrac);
    summary.codecSwitches             = sum(ts.codecSwitches);
    summary.cumUnicastGb              = sum(ts.totalUnicastMbps) * 1e6 / 8e9;
    summary.cumWiredCoreGb            = sum(ts.wiredCoreMbps) * 1e6 / 8e9;
    summary.cumPrunedWiredSavedGb     = sum(ts.prunedWiredSavingsMbps) * 1e6 / 8e9;
    summary.cumSlaOutageSec           = sum(out.slaOutageSec);
    summary.meanMcRho                 = out.mean_mc_rho;
    summary.minApRhoUcPct             = out.min_ap_rho_uc_pct;
    summary.maxCoreTcamRules          = max(ts.meanCoreTcamRules);
    summary.peakOpenFlowModsPerSec    = max(ts.openFlowModsPerSec);
    summary.peakFeedbackKbps          = max(ts.feedbackKbps);
    summary.p99DelayMaxMs             = max(ts.multicastP99DelayMs);
    summary.sixChapterUnicastGb       = six_uc_gb;
end
