#!/usr/bin/env python3
"""
NS-3 Version 2 Exp 6 Multi-Seed Parameter-Sensitivity Campaign Runner.

Reuses the calibrated v2 runner infrastructure from `run_v2_flagship_experiments.py`
to sweep three key architectural sensitivity axes across n=5 seeds [101..105]:
  - 6A: Wilks sub-sampling + BurstRank + Harrell-Davis vs Wilks vs Raw ECDF
  - 6B: CG-QC congestion guard slider (rho_uc_min x mu_guard_margin) vs Policy A
  - 6C: Layer spacing shapes (log, pow2, uniform, unit) x number of layers

Exports atomically to `ns-3/experiments/results_v2/exp_v2_6{a,b,c}_*.csv`.
"""

import argparse
import concurrent.futures
import sys
import time
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_v2_flagship_experiments as v2  # noqa: E402


def build_exp6a_tasks() -> list:
    tasks = []
    idx = 0
    common_6a = {
        "--channelProfile": "enterprise_3d",
        "--outlierFrac": "0.0",
        "--cellRadius": "26",
        "--topo": "T1",
        "--numFlows": "1",
        "--numUes": "36",
        "--rfSchedule": "obss",
        "--numObssPairs": "2",
        "--obssOfferedRate": "14Mbps",
        "--dInt": "0.25",
        "--simSec": "28",
        "--warmupSec": "6",
        "--gamma": "0.90",
    }
    methods_6a = [
        ("Proposed_Wilks_Burst_HD", {
            "--useWilks": "true",
            "--useBurstRank": "true",
            "--useHarrellDavis": "true",
        }),
        ("Wilks_OrderStat_Only", {
            "--useWilks": "true",
            "--useBurstRank": "false",
            "--useHarrellDavis": "false",
        }),
        ("Raw_ECDF", {
            "--useWilks": "false",
            "--useBurstRank": "false",
            "--useHarrellDavis": "false",
        }),
    ]
    for sample_prob in ["0.20", "0.40", "0.60", "0.80", "1.00"]:
        for meth_lbl, meth_over in methods_6a:
            for seed in v2.SEEDS:
                idx += 1
                args = v2.merge_flags(
                    common_6a,
                    v2.BASE_V2_FLAGS,
                    meth_over,
                    {
                        "--kTargetCap": "36",
                        "--fbSampleProb": sample_prob,
                    },
                )
                tasks.append({
                    "suite": "exp6a",
                    "table": "exp6a",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_6a_{meth_lbl}_p{sample_prob.replace('.', '')}_s{seed}",
                    "meta": {"sample_prob": sample_prob, "method": meth_lbl},
                    "args": args,
                })
    return tasks


def build_exp6b_tasks() -> list:
    tasks = []
    idx = 0
    common_6b = {
        "--topo": "T2",
        "--channelProfile": "enterprise_3d",
        "--enable3dTwoFloorT2": "true",
        "--ap2Ch100": "true",
        "--outlierFrac": "0.0",
        "--cellRadius": "18",
        "--kPkt": "18",
        "--gamma": "0.90",
        "--subPattern": "heterogeneous",
        "--multiChannelRf": "true",
        "--numFlows": "6",
        "--numUes": "32",
        "--dInt": "0.16",
        "--rMax": "28",
        "--rStatic": "13",
        "--simSec": "28",
        "--warmupSec": "6",
    }
    guard_modes = [
        ("CG_QC_MuGuard08", "0.08"),
        ("CG_QC_MuGuard00", "0.00"),
    ]
    for rho_min in ["0.00", "0.10", "0.20", "0.30", "0.40"]:
        for guard_lbl, mu_margin in guard_modes:
            for seed in v2.SEEDS:
                idx += 1
                args = v2.merge_flags(
                    common_6b,
                    v2.BASE_V2_FLAGS,
                    {
                        "--senderMode1": "true",
                        "--senderMode1Headroom": "2",
                        "--rhoUcMinFloor": rho_min,
                        "--muGuardMargin": mu_margin,
                    },
                )
                tasks.append({
                    "suite": "exp6b",
                    "table": "exp6b",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_6b_{guard_lbl}_rho{rho_min.replace('.', '')}_s{seed}",
                    "meta": {"rho_uc_min": rho_min, "guard_mode": guard_lbl},
                    "args": args,
                })

    uncapped_flags = {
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
    }
    for seed in v2.SEEDS:
        idx += 1
        args = v2.merge_flags(common_6b, uncapped_flags)
        tasks.append({
            "suite": "exp6b",
            "table": "exp6b",
            "idx": idx,
            "seed": seed,
            "runTag": f"v2_6b_Uncapped_PolicyA_s{seed}",
            "meta": {"rho_uc_min": "0.00", "guard_mode": "Uncapped_PolicyA"},
            "args": args,
        })
    return tasks


def build_exp6c_tasks() -> list:
    tasks = []
    idx = 0
    common_6c = {
        "--topo": "T2",
        "--channelProfile": "enterprise_3d",
        "--enable3dTwoFloorT2": "true",
        "--ap2Ch100": "true",
        "--outlierFrac": "0.0",
        "--cellRadius": "18",
        "--kPkt": "18",
        "--gamma": "0.90",
        "--subPattern": "heterogeneous",
        "--multiChannelRf": "true",
        "--simSec": "28",
        "--warmupSec": "6",
    }
    extra_6c = {
        "--compression": "aligned_cidr",
        "--downwardHyst": "2",
        "--numFlows": "4",
        "--dInt": "0.14",
        "--rMax": "64",
        "--numUes": "28",
    }

    combos = []
    for nlay in [4, 8, 16, 32]:
        for sched in ["log", "pow2", "uniform"]:
            combos.append((nlay, sched))
    combos.append((64, "unit"))

    for nlay, sched in combos:
        for seed in v2.SEEDS:
            idx += 1
            args = v2.merge_flags(
                common_6c,
                v2.BASE_V2_FLAGS,
                extra_6c,
                {
                    "--numLayers": str(nlay),
                    "--layerSchedule": sched,
                },
            )
            tasks.append({
                "suite": "exp6c",
                "table": "exp6c",
                "idx": idx,
                "seed": seed,
                "runTag": f"v2_6c_{sched}_L{nlay}_s{seed}",
                "meta": {"num_layers": nlay, "layer_schedule": sched},
                "args": args,
            })
    return tasks


SUITE_BUILDERS = {
    "exp6a": build_exp6a_tasks,
    "exp6b": build_exp6b_tasks,
    "exp6c": build_exp6c_tasks,
}


def write_exp6_csv(suite_name: str, suite_results: list) -> None:
    if suite_name == "exp6a":
        v2.aggregate_summary_table(
            suite_results,
            ["sample_prob", "method"],
            v2.OUT_DIR / "exp_v2_6a_subsampling_wilks_vs_ecdf.csv",
        )
    elif suite_name == "exp6b":
        v2.aggregate_summary_table(
            suite_results,
            ["rho_uc_min", "guard_mode"],
            v2.OUT_DIR / "exp_v2_6b_congestion_guard_slider.csv",
        )
    elif suite_name == "exp6c":
        v2.aggregate_summary_table(
            suite_results,
            ["num_layers", "layer_schedule"],
            v2.OUT_DIR / "exp_v2_6c_layer_spacing_shapes.csv",
        )


def main() -> int:
    parser = argparse.ArgumentParser(description="Run NS-3 Version 2 Exp 6 Sensitivity Experiments")
    parser.add_argument(
        "--suite",
        choices=["all", "exp6a", "exp6b", "exp6c"],
        default="all",
        help="Exp 6 sub-suite to execute (default: all)",
    )
    parser.add_argument(
        "--workers",
        type=int,
        default=16,
        help="Number of parallel ProcessPoolExecutor workers (default: 16)",
    )
    parser.add_argument(
        "--dryRun",
        action="store_true",
        help="Print job count per sub-suite and exit 0 without running NS-3",
    )
    args = parser.parse_args()

    selected = ["exp6a", "exp6b", "exp6c"] if args.suite == "all" else [args.suite]
    suite_tasks = {s: SUITE_BUILDERS[s]() for s in selected}
    total_jobs = sum(len(v) for v in suite_tasks.values())

    if args.dryRun:
        print("Dry Run — Exp 6 Job Counts:")
        for s in selected:
            print(f"  {s}: {len(suite_tasks[s])} jobs")
        print(f"  TOTAL: {total_jobs} jobs (workers={args.workers})")
        return 0

    if not v2.BIN.exists():
        print(f"ERROR: Optimized NS-3 binary not found: {v2.BIN}", file=sys.stderr)
        return 1

    v2.OUT_DIR.mkdir(parents=True, exist_ok=True)
    v2.SCRATCH_ROOT.mkdir(parents=True, exist_ok=True)

    print(
        f"Launching NS-3 v2 Exp 6 Sensitivity: suites={selected}, total_jobs={total_jobs}, workers={args.workers}",
        flush=True,
    )
    campaign_t0 = time.monotonic()

    with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as pool:
        for s in selected:
            tasks = suite_tasks[s]
            s_t0 = time.monotonic()
            print(f"\n=== Running {s} ({len(tasks)} jobs) ===", flush=True)
            futs = {pool.submit(v2.run_job, t): t for t in tasks}
            suite_results = []
            done = 0
            for fut in concurrent.futures.as_completed(futs):
                res = fut.result()
                suite_results.append(res)
                done += 1
                if done % 15 == 0 or done == len(tasks):
                    dt = time.monotonic() - s_t0
                    print(
                        f"  [{s} {done:3d}/{len(tasks)}] elapsed={dt:.1f}s "
                        f"last={futs[fut]['runTag']} uc={res['unicastGoodputMbps']:.2f} "
                        f"k={res['meanSelectedFecLayers']:.2f} "
                        f"postFail={res['protectedCohortPostFecFail']:.4f}",
                        flush=True,
                    )
            write_exp6_csv(s, suite_results)
            print(f"=== {s} completed in {time.monotonic() - s_t0:.1f}s ===", flush=True)

    print(f"\nExp 6 sensitivity campaign complete in {time.monotonic() - campaign_t0:.1f}s!", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
