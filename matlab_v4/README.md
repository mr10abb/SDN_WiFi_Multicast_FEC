# Bx-SDN MATLAB v4 Verification & 900 s Experiment Suite

100% base-MATLAB, toolbox-free simulation and validation suite for the **Bx-SDN** architecture (Propositions 12–14 and Core Regressions). No Statistics, Communications, Optimization, or Parallel Computing Toolbox functions are used anywhere.

## Module Layout

| File | Purpose |
| :--- | :--- |
| `load_v4_scenario.m` | Loads `scenarios_v4/timelines/exp_v4_1..5` manifests and CRN seeds (`101..130`), computes 900 s 3D UE trajectories, 3GPP TR 38.901 (5.24 GHz) + ITU-R P.1238 path loss, hash-seeded Gudmundson shadowing, Nakagami-$m$ fading, 2-state CTMC overlap, adaptive MIMO PHY selection, and Proposition 5 A-MPDU goodput. Supports `opts.scale_A_override` (`A in {4, 8, 16, 32, 64}`) and `opts.ns3_subset_only` (`80` UEs). |
| `raptorq_rref_partial_v4.m` | Implements Proposition 12 (RFC 6330 `GF(2^8)` `0x11D` Gauss-Jordan RREF partial recovery, single-block MDS zero-salvage, multi-sub-block RS-256 salvage, `FramePDR`/`KFPDR`, codec hysteresis `RS-256 <-> RaptorQ`) and Proposition 13 (IEEE 802.11 OFDM symbol alignment, `14 B` heartbeat / `16+24*F B` diagnostic ET-UDP vs `96 B` RTCP-XR, $O(1)$ saturation at $K_{\text{target}}=30$). |
| `baselines_and_wired_v4.m` | Implements shortest-path wired fabric routing from `Sw1`, $W=32$ dyadic CIDR popcount TCAM counting with zero churn on codec switches, Policy CG-QC Bellman MCKP DP (20% unicast floor), guarded conformal feedback control, and all 15 canonical architecture variants + 2 ablations (17 total). |
| `simulate_v4_900s_scenario.m` | Runs one `(scen, arch_id)` 900 s (`t_sec = 0..899`) epoch trajectory and returns standardized `ts` (`900 x 1` trajectories) and `summary` (means, SI decimal GB integrals, `cumSlaOutageSec`, `codecSwitches`, `minApRhoUcPct`, six 150 s chapter integrals `P1..P6`). |
| `validate_matlab_v4.m` | Automated verification gate (`checkcode == 0`, Proposition 12, Proposition 13, and Proposition 14 physics across `exp_v4_1..5` on Seed 101). |
| `run_v4_all_15min_experiments.m` | Standalone or multi-process worker/aggregator batch runner for `n = 30` seeds (`101..130`), wave slicing (`wave1_n5`, `wave2_n10`, `wave3_n15`, `full_n30`), Clos campus scaling (`A = 4..64`), 80-UE ns-3 matched subset, and 2D Regime-of-Dominance Phase Map (`210` grid points × 12 canonical families). |

## Validation Checks (`validate_matlab_v4.m`)

1. **Check 1 (`checkcode` Gate):** Confirms zero `checkcode` messages across every `.m` file in `matlab_v4/`.
2. **Check 2 (Proposition 12 Gate):** Verifies RFC 6330 `GF(2^8)` RREF (`false_positives == 0`, `struct_mismatches == 0` for `T=0` vs `T=64`, `G_pad` necessity on `K in {7, 35}`, single-block MDS zero-salvage, multi-sub-block `RS-256` `N=300, B_sub=2` closed-form vs Monte Carlo `< 0.005`, and `FramePDR >= AoN`).
3. **Check 3 (Proposition 13 Gate):** Verifies exact IEEE 802.11 OFDM symbol counts `(3,4,6)` (`HtMcs6`), `(26,34,51)` (`HtMcs0`), `(6,8,12)` (`HeMcs0`) for `(14, 40, 96)` bytes, `> 60%` feedback reduction at `U=25` vs `96 B RTCP-XR`, and exact $O(1)$ saturation across `U in [30..200]`.
4. **Check 4 (Proposition 14 & Scenario Physics Gate on Seed 101):**
   - `exp_v4_1`: Clean-zone unicast superiority over `Sender-Adaptive FEC` and `Oracle Static FEC`; `wiredCoreMbps(bx_sdn_cooperative) < wiredCoreMbps(edge_only_sdn_drop)`; `18 s` SDN vs `260 s` IGMPv3 dead-branch pruning on AP 1–2.
   - `exp_v4_2`: Monotonic, linear scaling of clean-zone unicast gain with `(A - 1)` across `A in {4, 8, 16, 32, 64}`.
   - `exp_v4_3`: Under `80 ms` WAN RTT, `bx_sdn_vnf` strictly beats `bx_sdn_cooperative` over 900 s and beats `sender_adaptive_fec` across WAN-surge chapters (`P1, P3, P5, P6`) and isolated WAN surge onsets while preserving `minApRhoUcPct >= 20%`; active `RS-256 <-> RaptorQ` codec switching with zero extra TCAM churn; `bx_sdn_vnf` beats `bx_sdn_vnf_aon` on `framePdr` with `partialSalvagedPktsPerSec > 0`.
   - `exp_v4_4`: Under `S = 8` feeds, `minApRhoUcPct >= 20%` and higher `totalUnicastMbps` than `edge_only_sdn_drop` / `sender_adaptive_fec`; `wiredCoreMbps(bx_sdn_cooperative) < wiredCoreMbps(per_layer_vlan)`.
   - `exp_v4_5`: Phase 1 (`t = 0..149 s`, sparse `U = 4`) unicast/NACK advantage; `t = 150..899 s` and `900 s` `cumUnicastGb` + `cumSlaOutageSec` leadership; `-91 dBm` outlier rejection vs `safec_layered_igmp`; `AP 3` failover survival (`t = 600..750 s`); `> 60%` `feedbackKbps` reduction vs `bx_sdn_cooperative_rtcpxr`.

## Exported CSV Schemas (`matlab_v4/results/`)

All numeric columns use Student-$t$ 95% confidence intervals (`t_{0.975, df}` = `2.7764451052`, `2.2621571628`, `2.1447866879`, `2.0452296421` for `df = 4, 9, 14, 29`) and are checked for zero `NaN`/`Inf` values:

- `v4_exp{1..5}_summary_n30.csv` (`17` rows each): Full `n = 30` (`seeds 101..130`) `mean`, `std`, and `ci95` across all 32 scalar metrics (including `p1_uc_gb..p6_uc_gb`), tagged with `canonical_slot` and `is_ablation`.
- `v4_exp{1..5}_summary_waves_n5_n10_n15.csv` (`68` rows each): Pre-sliced wave summaries (`wave1_n5`, `wave2_n10`, `wave3_n15`, `full_n30`) across all 17 variants.
- `v4_exp{1..5}_timeseries_n30.csv` (`15,300` rows each = `900` epochs × `17` variants): Per-second (`t_sec = 0..899`) `mean` and `ci95` across `n = 30` for 14 core metrics (`protectedPreFecLoss`, `protectedPostFecBlkFail`, `postFecPktPdr`, `framePdr`, `totalUnicastMbps`, `cleanZoneUnicastMbps`, `impairedZoneUnicastMbps`, `wiredIngressMbps`, `wiredCoreMbps`, `prunedWiredSavingsMbps`, `meanCoreTcamRules`, `feedbackKbps`, `multicastP99DelayMs`, `slaOutageFrac`).
- `v4_exp2_campus_scaling_A4_to_64.csv` (`35` rows = `5` values of `A` × `7` architectures): Clos campus scaling sweep (`A in {4, 8, 16, 32, 64}`, `n = 30`).
- `v4_exp5_ns3_matched_80ue_summary.csv` (`68` rows): `exp_v4_5` matched to the `80`-UE subset (`ns3_subset_only = true`) across all 4 waves and 17 variants.
- `v4_dominance_phase_map.csv` (`210` rows = `14` `U_per_AP` values × `15` `delta_l_spatial` values): 2D Regime-of-Dominance Phase Map evaluated across all 12 canonical architecture families, including per-architecture `uc_mbps`, `blk_fail`, `sla_ok`, and winner/runner-up margin columns.

## Headless CLI Commands

```bash
# 1. Run full validation suite
/usr/local/bin/matlab -batch "addpath('/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v4'); validate_matlab_v4();"

# 2. Standalone full batch (computes any missing caches + exports all CSVs)
/usr/local/bin/matlab -batch "addpath('/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v4'); run_v4_all_15min_experiments();"

# 3. Fast multi-process base-MATLAB sharding (example: worker + aggregate)
/usr/local/bin/matlab -batch "addpath('/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v4'); run_v4_all_15min_experiments('worker', 'exp_v4_1', 101:115);"
/usr/local/bin/matlab -batch "addpath('/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab_v4'); run_v4_all_15min_experiments('aggregate');"
```
