#!/usr/bin/env python3
"""
NS-3 Version 3 Scoped Multi-Seed Journal1 Experiment Runner.

Executes Suites A, B (B1 Pareto calibration -> B2 T2 scaling), and C
against `ns3.40-run-journal1-experiment-optimized` with
ProcessPoolExecutor(max_workers=18), per-job scratch cleanup in
`/tmp/ns3_v3_runs`, atomic CSV exports to `ns-3/experiments/results_v3/`,
and exact Student-t 95% confidence intervals across all 27 JSON metrics.
"""

import argparse
import concurrent.futures
import csv
import json
import math
import os
import shutil
import statistics
import subprocess
import sys
import time
from collections import defaultdict
from pathlib import Path

try:
    from scipy.stats import t as scipy_t
except Exception:
    scipy_t = None

ROOT = Path("/home/mr14aco/SDN_WiFi_Multicast_FEC")
BIN = ROOT / "ns-3/ns-3.40/build/contrib/sdn-multicast-fec/examples/ns3.40-run-journal1-experiment-optimized"
OUT_DIR = ROOT / "ns-3/experiments/results_v3"
SCRATCH_ROOT = Path("/tmp/ns3_v3_runs")

T_CRIT_95_TABLE = {
    2: 12.706204736432095,
    3: 4.302652729911275,
    4: 3.182446305284263,
    5: 2.7764451051977987,
    6: 2.5705818366147395,
    7: 2.4469118487916806,
    8: 2.3646242510102993,
    9: 2.3060041350333704,
    10: 2.2621571627409915,
}

SUMMARY_METRICS = [
    "unicastGoodputMbps",
    "protectedCohortPreFecLoss",
    "protectedCohortPostFecFail",
    "allCohortPostFecFail",
    "meanSelectedFecLayers",
    "totalWiredCoreMbps",
    "totalWiredIngressMbps",
    "meanCoreSwitchTcamRules",
    "coreMulticastFecRules",
    "feedbackDeliveryRatio",
    "rhoCcaBusy",
    "rhoTxMulticastAndAdmin",
    "rhoIdle",
    "unicastMeanDelayMs",
    "unicastP95DelayMs",
    "unicastMeanJitterMs",
    "unicastJainFairness",
    "multicastCleanPassRatio",
    "multicastMeanAduDelayMs",
    "controlPlaneTotalKbps",
    "openFlowModsPerSec",
    "multicastP50AduDelayMs",
    "multicastP95AduDelayMs",
    "multicastP99AduDelayMs",
    "codecSwitchCount",
    "rs256BlocksEmitted",
    "rqBlocksEmitted",
]

BASE_V2_FLAGS = {
    "--policy": "cg_qc",
    "--enableWmmMac": "true",
    "--ipDscp": "32",
    "--causalPacing": "true",
    "--enableManagementLinks": "true",
    "--useTcpCtrlSync": "true",
    "--useV2Conformal": "true",
    "--holdSec": "4.0",
    "--decayT90Sec": "8.0",
    "--useSelfScaling": "true",
    "--useWilks": "true",
    "--useBurstRank": "true",
    "--useHarrellDavis": "true",
    "--ewmaHalfLifeSec": "4.0",
    "--softStateLease": "true",
    "--eventTriggeredFb": "true",
    "--compactHb14B": "true",
    "--kTargetCap": "30",
    "--downwardHyst": "1",
    "--epochSec": "2.0",
    "--lookbackSec": "10.0",
}

SEEDS = [101, 102, 103, 104, 105]


def merge_flags(*flag_dicts: dict) -> list:
    merged = {"--outlierFrac": "0.0"}
    for d in flag_dicts:
        if d:
            merged.update(d)
    return [f"{k}={v}" for k, v in merged.items()]


def merge_flags_dict(*flag_dicts: dict) -> dict:
    out = {}
    for d in flag_dicts:
        if d:
            out.update(d)
    return out


def t_crit_95(n: int) -> float:
    if n <= 1:
        return 0.0
    if scipy_t is not None:
        return float(scipy_t.ppf(0.975, n - 1))
    return T_CRIT_95_TABLE.get(n, 1.96)


def stats_mean_std_ci(vals: list) -> tuple:
    n = len(vals)
    if n == 0:
        return 0.0, 0.0, 0.0
    mean_v = statistics.mean(vals)
    std_v = statistics.stdev(vals) if n > 1 else 0.0
    ci_v = t_crit_95(n) * std_v / math.sqrt(n)
    return mean_v, std_v, ci_v


def atomic_write_csv(out_csv: Path, fieldnames: list, rows: list) -> None:
    out_csv.parent.mkdir(parents=True, exist_ok=True)
    tmp_csv = out_csv.with_suffix(out_csv.suffix + ".tmp")
    with open(tmp_csv, "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)
    os.replace(tmp_csv, out_csv)
    print(f"  -> Wrote {len(rows)} rows to {out_csv}", flush=True)


def run_job(task: dict) -> dict:
    suite = task["suite"]
    idx = task["idx"]
    seed = task["seed"]
    run_tag = task["runTag"]
    scratch_dir = SCRATCH_ROOT / f"{suite}_{idx}_{seed}"
    if scratch_dir.exists():
        shutil.rmtree(scratch_dir, ignore_errors=True)
    scratch_dir.mkdir(parents=True, exist_ok=True)

    cmd = [
        str(BIN),
        *task["args"],
        f"--seed={seed}",
        "--run=1",
        f"--outputDir={scratch_dir}",
        f"--runTag={run_tag}",
    ]

    t0 = time.monotonic()
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        elapsed = time.monotonic() - t0
        if proc.returncode != 0:
            raise RuntimeError(
                f"NS-3 failed on {run_tag} (rc={proc.returncode}, suite={suite}, seed={seed}):\n"
                f"CMD: {' '.join(cmd)}\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
            )

        parsed = None
        for line in proc.stdout.splitlines():
            ls = line.strip()
            if ls.startswith("{") and ls.endswith("}"):
                parsed = json.loads(ls)
        if parsed is None:
            raise RuntimeError(
                f"Missing JSON line for {run_tag} (suite={suite}, seed={seed}):\n"
                f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
            )

        missing = [m for m in SUMMARY_METRICS if m not in parsed]
        if missing:
            raise RuntimeError(
                f"Missing JSON metrics {missing} for {run_tag} (suite={suite}, seed={seed})"
            )

        return {
            "suite": suite,
            "table": task["table"],
            "meta": task["meta"],
            "seed": seed,
            "elapsed_sec": round(elapsed, 3),
            **parsed,
        }
    finally:
        shutil.rmtree(scratch_dir, ignore_errors=True)


def aggregate_summary_table(rows: list, group_keys: list, out_csv: Path) -> None:
    grouped = defaultdict(list)
    for r in rows:
        gk = tuple(r["meta"][k] for k in group_keys)
        grouped[gk].append(r)

    fieldnames = list(group_keys) + ["n_runs"]
    for m in SUMMARY_METRICS:
        fieldnames.extend([f"mean_{m}", f"std_{m}", f"ci95_{m}"])

    out_rows = []
    for gk in sorted(grouped.keys()):
        grp = grouped[gk]
        out_r = {k: v for k, v in zip(group_keys, gk)}
        out_r["n_runs"] = len(grp)
        for m in SUMMARY_METRICS:
            vals = [float(x[m]) for x in grp]
            mean_v, std_v, ci_v = stats_mean_std_ci(vals)
            out_r[f"mean_{m}"] = f"{mean_v:.6f}"
            out_r[f"std_{m}"] = f"{std_v:.6f}"
            out_r[f"ci95_{m}"] = f"{ci_v:.6f}"
        out_rows.append(out_r)

    atomic_write_csv(out_csv, fieldnames, out_rows)


def build_suite_a_tasks() -> list:
    tasks = []
    idx = 0

    # A1: Live Option B Zero-TCAM Switching Across Burst Shift (n=5)
    common_optionb = {
        "--policy": "cg_qc",
        "--enableOptionB": "true",
        "--topo": "T1",
        "--channelProfile": "enterprise_3d",
        "--numFlows": "1",
        "--numUes": "24",
        "--cellRadius": "20",
        "--kPkt": "20",
        "--gSrc": "3",
        "--gFec": "3",
        "--symBytes": "160",
        "--blockWinMs": "200",
        "--rMax": "44",
        "--liveShiftSec": "9.0",
        "--liveShiftKPkt": "72",
        "--liveShiftRMax": "44",
        "--liveShiftBackSec": "19.0",
        "--rfSchedule": "obss",
        "--numObssPairs": "2",
        "--obssOfferedRate": "12Mbps",
        "--dInt": "0.16",
        "--simSec": "28",
        "--warmupSec": "2",
    }
    for pol in ["auto", "hard_rs256", "hard_rq"]:
        for seed in SEEDS:
            idx += 1
            args = merge_flags(
                BASE_V2_FLAGS,
                common_optionb,
                {"--adminCodecPolicy": pol},
            )
            tasks.append({
                "suite": "a",
                "table": "suite_a",
                "idx": idx,
                "seed": seed,
                "runTag": f"v3_a_optb_{pol}_s{seed}",
                "meta": {
                    "group": "optionb_live",
                    "scheme": f"OptionB_{pol}",
                    "admin_codec_policy": pol,
                    "vbr_mode": "none",
                    "m_pack": 1,
                },
                "args": args,
            })

    # A2: Digital Twin VBR-1 Max-Pad vs. VBR-3 Chunk+Pack m_pack = 1, 2, 4 (n=5)
    common_vbr = {
        "--topo": "T1",
        "--channelProfile": "enterprise_3d",
        "--numFlows": "3",
        "--numUes": "20",
        "--cellRadius": "18",
        "--blockWinMs": "100",
        "--kPkt": "36",
        "--gSrc": "1",
        "--gFec": "1",
        "--symBytes": "96",
        "--rMax": "32",
        "--enableOptionB": "true",
        "--adminCodecPolicy": "hard_rq",
        "--vbrPeakToMean": "2.5",
        "--rfSchedule": "ctmc",
        "--dInt": "0.16",
        "--unicastEnabled": "false",
        "--enableCoHostedUnicast": "true",
        "--numCoHostedTcpClients": "3",
        "--simSec": "24",
        "--warmupSec": "4",
    }
    vbr_schemes = [
        ("VBR1_MaxPad", "vbr1_max_pad", 1, {"--vbrMaxPadVbr1": "true", "--vbr3PackFactor": "1"}),
        ("VBR3_m1", "vbr3_chunk_pack", 1, {"--vbrMaxPadVbr1": "false", "--vbr3PackFactor": "1"}),
        ("VBR3_m2", "vbr3_chunk_pack", 2, {"--vbrMaxPadVbr1": "false", "--vbr3PackFactor": "2"}),
        ("VBR3_m4", "vbr3_chunk_pack", 4, {"--vbrMaxPadVbr1": "false", "--vbr3PackFactor": "4"}),
    ]
    for sch_lbl, vbr_mode, m_pack, vbr_over in vbr_schemes:
        for seed in SEEDS:
            idx += 1
            args = merge_flags(BASE_V2_FLAGS, common_vbr, vbr_over)
            tasks.append({
                "suite": "a",
                "table": "suite_a",
                "idx": idx,
                "seed": seed,
                "runTag": f"v3_a_{sch_lbl}_s{seed}",
                "meta": {
                    "group": "vbr3_coalescing",
                    "scheme": sch_lbl,
                    "admin_codec_policy": "hard_rq",
                    "vbr_mode": vbr_mode,
                    "m_pack": m_pack,
                },
                "args": args,
            })

    return tasks


COMMON_B_FLAGS = {
    "--topo": "T2",
    "--channelProfile": "enterprise_3d",
    "--enable3dTwoFloorT2": "true",
    "--tia942Wired": "true",
    "--ap2Ch100": "true",
    "--unicastEnabled": "false",
    "--enableCoHostedUnicast": "true",
    "--coHostedAllAps": "true",
    "--numCoHostedTcpClients": "2",
    "--mobility": "M2_walk",
    "--outlierFrac": "0.0",
    "--cellRadius": "12",
    "--kPkt": "18",
    "--rMax": "28",
    "--gamma": "0.90",
    "--subPattern": "heterogeneous",
    "--multiChannelRf": "false",
    "--rfSchedule": "step_transient",
    "--stepUpSec": "3.0",
    "--stepDnSec": "11.0",
    "--stepLowDuty": "0.00",
    "--dInt": "0.38",
    "--numUes": "32",
    "--simSec": "34",
    "--warmupSec": "6",
}

B1_R_STATIC_VALUES = [0, 3, 6, 9, 12, 15, 18, 21, 24]

N2PLUS_V3_FLAGS = {
    "--policy": "nonsdn_n2plus_smart_tx",
    "--enableWmmMac": "true",
    "--ipDscp": "32",
    "--causalPacing": "true",
    "--epochSec": "2.0",
    "--lookbackSec": "6.0",
    "--ewmaHalfLifeSec": "3.0",
    "--softStateLease": "true",
    "--eventTriggeredFb": "true",
    "--compactHb14B": "true",
    "--kTargetCap": "30",
    "--holdSec": "4.0",
    "--decayT90Sec": "8.0",
    "--useWilks": "true",
    "--useBurstRank": "true",
    "--etaUpScale": "0.25",
    "--deltaLCpMin": "0.015",
}


def build_suite_b1_tasks() -> list:
    tasks = []
    idx = 0
    for r_stat in B1_R_STATIC_VALUES:
        assert r_stat <= int(COMMON_B_FLAGS["--rMax"]), f"rStatic={r_stat} exceeds rMax"
        for seed in SEEDS:
            idx += 1
            args = merge_flags(
                COMMON_B_FLAGS,
                {
                    "--numFlows": "4",
                    "--policy": "nonsdn_n1_igmp_static",
                    "--rStatic": str(r_stat),
                    "--enableWmmMac": "true",
                    "--ipDscp": "32",
                },
            )
            tasks.append({
                "suite": "b1",
                "table": "suite_b",
                "idx": idx,
                "seed": seed,
                "runTag": f"v3_b1_static_R{r_stat}_s{seed}",
                "meta": {
                    "group": "static_pareto",
                    "num_flows": 4,
                    "system": f"NonSDN_IGMP_Static_R{r_stat}",
                    "r_static": r_stat,
                    "fec_pct": f"{100.0 * r_stat / 18.0:.1f}",
                    "oracle_r_static": "pending",
                },
                "args": args,
            })
    return tasks


def select_oracle_r_static(b1_results: list) -> int:
    by_r = defaultdict(list)
    for r in b1_results:
        by_r[int(r["meta"]["r_static"])].append(float(r["protectedCohortPostFecFail"]))

    means = {r_val: statistics.mean(vals) for r_val, vals in sorted(by_r.items())}
    print("\n  [B1 Pareto Calibration] Mean protectedCohortPostFecFail by rStatic:", flush=True)
    for r_val, m_fail in sorted(means.items()):
        print(f"    rStatic={r_val:2d} ({100.0 * r_val / 18.0:5.1f}%): postFail={m_fail:.6f}", flush=True)

    candidates = [r_val for r_val, m_fail in sorted(means.items()) if m_fail <= 0.0015]
    if candidates:
        chosen = candidates[0]
    else:
        chosen = min(sorted(means.keys()), key=lambda rv: means[rv])

    r_oracle = max(18, chosen)
    print(f"  [B1 Pareto Calibration] Selected oracle_r_static={r_oracle} (raw_chosen={chosen})", flush=True)
    return r_oracle


def build_suite_b2_tasks(r_oracle: int) -> list:
    tasks = []
    idx = 0
    systems_b2 = [
        ("Mode0_BlackBox_CG_QC", merge_flags_dict(BASE_V2_FLAGS, {"--lookbackSec": "6.0", "--ewmaHalfLifeSec": "3.0", "--etaUpScale": "0.25", "--senderMode1": "false", "--rhoUcMinFloor": "0.20"})),
        ("Mode1_Cooperative_CG_QC", merge_flags_dict(BASE_V2_FLAGS, {"--lookbackSec": "6.0", "--ewmaHalfLifeSec": "3.0", "--etaUpScale": "0.25", "--senderMode1": "true", "--senderMode1Headroom": "0", "--rhoUcMinFloor": "0.20"})),
        ("Uncapped_PolicyA", {
            "--policy": "policy_a",
            "--useV2Conformal": "false",
            "--senderMode1": "false",
            "--enableWmmMac": "true",
            "--ipDscp": "32",
            "--causalPacing": "true",
            "--enableManagementLinks": "true",
            "--useTcpCtrlSync": "true",
            "--epochSec": "2.0",
            "--lookbackSec": "10.0",
        }),
        ("SDN_EdgeOnly_B2", {
            "--policy": "sdn_edge_only",
            "--enableWmmMac": "true",
            "--ipDscp": "32",
            "--epochSec": "2.0",
            "--lookbackSec": "10.0",
        }),
        ("NonSDN_N2Plus_SmartTx", N2PLUS_V3_FLAGS),
        ("NonSDN_IGMP_Static_Oracle", {
            "--policy": "nonsdn_n1_igmp_static",
            "--rStatic": str(r_oracle),
            "--enableWmmMac": "true",
            "--ipDscp": "32",
            "--causalPacing": "true",
        }),
    ]

    for nf in [1, 2, 4, 6, 8]:
        for sys_lbl, sys_dict in systems_b2:
            r_stat_meta = r_oracle if sys_lbl == "NonSDN_IGMP_Static_Oracle" else -1
            fec_pct_meta = f"{100.0 * r_oracle / 18.0:.1f}" if sys_lbl == "NonSDN_IGMP_Static_Oracle" else "adaptive"
            for seed in SEEDS:
                idx += 1
                args = merge_flags(COMMON_B_FLAGS, sys_dict, {"--numFlows": str(nf)})
                tasks.append({
                    "suite": "b2",
                    "table": "suite_b",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v3_b2_{sys_lbl}_S{nf}_s{seed}",
                    "meta": {
                        "group": "t2_stream_scaling",
                        "num_flows": nf,
                        "system": sys_lbl,
                        "r_static": r_stat_meta,
                        "fec_pct": fec_pct_meta,
                        "oracle_r_static": str(r_oracle),
                    },
                    "args": args,
                })
    return tasks


def build_suite_c_tasks() -> list:
    tasks = []
    idx = 0
    common_c = {
        "--topo": "T2",
        "--channelProfile": "enterprise_3d",
        "--enable3dTwoFloorT2": "true",
        "--tia942Wired": "true",
        "--ap2Ch100": "true",
        "--unicastEnabled": "false",
        "--enableCoHostedUnicast": "true",
        "--coHostedAllAps": "true",
        "--numCoHostedTcpClients": "2",
        "--mobility": "M2_walk",
        "--outlierFrac": "0.0",
        "--cellRadius": "12",
        "--gamma": "0.90",
        "--numFlows": "3",
        "--numUes": "32",
        "--kPkt": "18",
        "--gSrc": "4",
        "--gFec": "4",
        "--symBytes": "188",
        "--blockWinMs": "200",
        "--rMax": "28",
        "--multiChannelRf": "false",
        "--rfSchedule": "step_transient",
        "--stepUpSec": "3.0",
        "--stepDnSec": "11.0",
        "--stepLowDuty": "0.00",
        "--dInt": "0.38",
        "--simSec": "34",
        "--warmupSec": "6",
    }
    systems_c = [
        ("Proposed_CG_QC", merge_flags_dict(BASE_V2_FLAGS, {"--lookbackSec": "6.0", "--ewmaHalfLifeSec": "3.0", "--etaUpScale": "0.25"})),
        ("NonSDN_N2Plus_SmartTx", N2PLUS_V3_FLAGS),
        ("NonSDN_IGMP_Static_Oracle", {
            "--policy": "nonsdn_n1_igmp_static",
            "--rStatic": "20",
            "--enableWmmMac": "true",
            "--ipDscp": "32",
            "--causalPacing": "true",
        }),
    ]
    standards = ["11a_1x1", "11n_1x1", "11n_2x2", "11ac_2x2", "11ax_2x2", "11ax_4x4"]
    for std in standards:
        for sys_lbl, sys_dict in systems_c:
            for seed in SEEDS:
                idx += 1
                args = merge_flags(common_c, sys_dict, {"--wifiStandard": std})
                tasks.append({
                    "suite": "c",
                    "table": "suite_c",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v3_c_{std}_{sys_lbl}_s{seed}",
                    "meta": {"wifi_standard": std, "system": sys_lbl},
                    "args": args,
                })
    return tasks


def run_task_batch(pool: concurrent.futures.ProcessPoolExecutor, label: str, tasks: list) -> list:
    s_t0 = time.monotonic()
    print(f"\n=== Running {label} ({len(tasks)} jobs) ===", flush=True)
    futs = {pool.submit(run_job, t): t for t in tasks}
    results = []
    done = 0
    for fut in concurrent.futures.as_completed(futs):
        res = fut.result()
        results.append(res)
        done += 1
        if done % 10 == 0 or done == len(tasks):
            dt = time.monotonic() - s_t0
            print(
                f"  [{label} {done:3d}/{len(tasks)}] elapsed={dt:.1f}s "
                f"last={futs[fut]['runTag']} uc={res['unicastGoodputMbps']:.2f} "
                f"k={res['meanSelectedFecLayers']:.2f} "
                f"postFail={res['protectedCohortPostFecFail']:.4f}",
                flush=True,
            )
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description="Run NS-3 Version 3 Scoped Journal1 Experiments")
    parser.add_argument(
        "--suite",
        choices=["all", "a", "b", "c", "bc"],
        default="all",
        help="Suite to execute (default: all)",
    )
    parser.add_argument(
        "--workers",
        type=int,
        default=18,
        help="Number of parallel ProcessPoolExecutor workers (default: 18)",
    )
    parser.add_argument(
        "--dryRun",
        action="store_true",
        help="Print job counts per suite and exit 0 without running NS-3",
    )
    args = parser.parse_args()

    if args.suite == "all":
        selected_suites = ["a", "b", "c"]
    elif args.suite == "bc":
        selected_suites = ["b", "c"]
    else:
        selected_suites = [args.suite]

    if args.dryRun:
        print("Dry Run — Job Counts per Suite:")
        total = 0
        if "a" in selected_suites:
            ta = build_suite_a_tasks()
            total += len(ta)
            print(f"  a: {len(ta)} jobs (optionb_live=15, vbr3_coalescing=20)")
        if "b" in selected_suites:
            tb1 = build_suite_b1_tasks()
            tb2 = build_suite_b2_tasks(18)
            total += len(tb1) + len(tb2)
            print(f"  b: {len(tb1) + len(tb2)} jobs (static_pareto={len(tb1)}, t2_stream_scaling={len(tb2)})")
        if "c" in selected_suites:
            tc = build_suite_c_tasks()
            total += len(tc)
            print(f"  c: {len(tc)} jobs (6 wifiStandards x 3 systems x 5 seeds)")
        print(f"  TOTAL: {total} jobs (workers={args.workers})")
        return 0

    if not BIN.exists():
        print(f"ERROR: Optimized NS-3 binary not found: {BIN}", file=sys.stderr)
        return 1

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    SCRATCH_ROOT.mkdir(parents=True, exist_ok=True)

    print(
        f"Launching NS-3 v3 Scoped Campaign: suites={selected_suites}, workers={args.workers}",
        flush=True,
    )
    campaign_t0 = time.monotonic()

    with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as pool:
        if "a" in selected_suites:
            t0 = time.monotonic()
            tasks_a = build_suite_a_tasks()
            res_a = run_task_batch(pool, "suite_a", tasks_a)
            aggregate_summary_table(
                res_a,
                ["group", "scheme", "admin_codec_policy", "vbr_mode", "m_pack"],
                OUT_DIR / "exp_v3_a_optionb_coalescing_passthrough.csv",
            )
            print(f"=== Suite A completed in {time.monotonic() - t0:.1f}s ===", flush=True)

        if "b" in selected_suites:
            t0 = time.monotonic()
            tasks_b1 = build_suite_b1_tasks()
            res_b1 = run_task_batch(pool, "suite_b1_pareto", tasks_b1)
            r_oracle = select_oracle_r_static(res_b1)
            for r in res_b1:
                r["meta"]["oracle_r_static"] = str(r_oracle)

            tasks_b2 = build_suite_b2_tasks(r_oracle)
            res_b2 = run_task_batch(pool, "suite_b2_t2_scaling", tasks_b2)
            aggregate_summary_table(
                res_b1 + res_b2,
                ["group", "num_flows", "system", "r_static", "fec_pct", "oracle_r_static"],
                OUT_DIR / "exp_v3_b_static_pareto_and_n2plus_t2.csv",
            )
            print(f"=== Suite B completed in {time.monotonic() - t0:.1f}s ===", flush=True)

        if "c" in selected_suites:
            t0 = time.monotonic()
            tasks_c = build_suite_c_tasks()
            res_c = run_task_batch(pool, "suite_c", tasks_c)
            aggregate_summary_table(
                res_c,
                ["wifi_standard", "system"],
                OUT_DIR / "exp_v3_c_multistandard_wifi_mimo.csv",
            )
            print(f"=== Suite C completed in {time.monotonic() - t0:.1f}s ===", flush=True)

    print(f"\nAll selected v3 suites complete in {time.monotonic() - campaign_t0:.1f}s!", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
