#!/usr/bin/env python3
"""
NS-3 Version 2 Exp 7 Multi-Seed Campaign: FEC Layer Spacing vs Provisioning Error vs TCAM Pareto.

Reuses the calibrated v2 runner infrastructure from `run_v2_flagship_experiments.py`
with n=5 seeds [101..105], smart deduplication across identical unit-schedule points at
num_layers=64 (135 unique NS-3 runs -> 30 logical summary rows), and exports atomically to:
  `ns-3/experiments/results_v2/exp_v2_7_fec_spacing_tcam_pareto.csv`.
"""

import argparse
import concurrent.futures
import sys
import time
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_v2_flagship_experiments as v2  # noqa: E402

EXP7_METRICS = list(v2.SUMMARY_METRICS) + [
    "meanTargetRepairPkts",
    "meanProvisionedRepairPkts",
    "meanOverprovisionedRepairPkts",
    "meanAbsProvisioningErrorPkts",
]

SERIES_SPECS = [
    ("Uniform_ExactOF10_Hyst0", "uniform", "exact_of10", 0),
    ("Uniform_AlignedCIDR_Hyst0", "uniform", "aligned_cidr", 0),
    ("Uniform_AlignedCIDR_Hyst2", "uniform", "aligned_cidr", 2),
    ("LogSpaced_AlignedCIDR_Hyst0", "log", "aligned_cidr", 0),
    ("LogSpaced_AlignedCIDR_Hyst2", "log", "aligned_cidr", 2),
    ("Pow2_AlignedCIDR_Hyst2", "pow2", "aligned_cidr", 2),
]

LAYER_COUNTS = [64, 32, 16, 8, 4]


def build_exp7_tasks_and_mapping() -> tuple:
    """
    Build deduplicated physical NS-3 tasks and the full 30 logical group mappings.

    Returns:
        (unique_tasks, logical_refs) where unique_tasks has 135 entries and
        logical_refs maps each of 150 (30 groups x 5 seeds) logical points to a cache key.
    """
    common_exp7 = {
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
        "--numFlows": "4",
        "--dInt": "0.14",
        "--rMax": "64",
        "--numUes": "28",
        "--simSec": "28",
        "--warmupSec": "6",
    }

    unique_by_key = {}
    unique_tasks = []
    logical_refs = []
    idx = 0

    for series_idx, (series_name, base_sched, compression, hyst) in enumerate(SERIES_SPECS):
        for nlay in LAYER_COUNTS:
            actual_sched = "unit" if nlay == 64 else base_sched
            avg_spacing = 64 // nlay
            for seed in v2.SEEDS:
                cache_key = (nlay, actual_sched, compression, hyst, seed)
                if cache_key not in unique_by_key:
                    idx += 1
                    args = v2.merge_flags(
                        common_exp7,
                        v2.BASE_V2_FLAGS,
                        {
                            "--numLayers": str(nlay),
                            "--layerSchedule": actual_sched,
                            "--compression": compression,
                            "--downwardHyst": str(hyst),
                        },
                    )
                    task = {
                        "suite": "exp7",
                        "table": "exp7",
                        "idx": idx,
                        "seed": seed,
                        "cache_key": cache_key,
                        "runTag": f"v2_7_{actual_sched}_L{nlay}_{compression}_h{hyst}_s{seed}",
                        "meta": {},
                        "args": args,
                    }
                    unique_by_key[cache_key] = task
                    unique_tasks.append(task)

                logical_refs.append({
                    "series_idx": series_idx,
                    "series": series_name,
                    "num_layers": nlay,
                    "avg_spacing_pkts": avg_spacing,
                    "layer_schedule": actual_sched,
                    "compression": compression,
                    "downward_hyst": hyst,
                    "seed": seed,
                    "cache_key": cache_key,
                })

    return unique_tasks, logical_refs


def write_exp7_csv(results_by_key: dict, logical_refs: list, out_csv: Path) -> None:
    grouped = defaultdict(list)
    order_map = {}

    for ref in logical_refs:
        gk = (
            ref["series"],
            ref["num_layers"],
            ref["avg_spacing_pkts"],
            ref["layer_schedule"],
            ref["compression"],
            ref["downward_hyst"],
        )
        order_map[gk] = (ref["series_idx"], -ref["num_layers"])
        grouped[gk].append(results_by_key[ref["cache_key"]])

    group_keys = [
        "series",
        "num_layers",
        "avg_spacing_pkts",
        "layer_schedule",
        "compression",
        "downward_hyst",
    ]
    fieldnames = list(group_keys) + ["n_runs"]
    for m in EXP7_METRICS:
        fieldnames.extend([f"mean_{m}", f"std_{m}", f"ci95_{m}"])

    out_rows = []
    for gk in sorted(grouped.keys(), key=lambda k: order_map[k]):
        grp = grouped[gk]
        out_r = {k: v for k, v in zip(group_keys, gk)}
        out_r["n_runs"] = len(grp)
        for m in EXP7_METRICS:
            vals = [float(x[m]) for x in grp]
            mean_v, std_v, ci_v = v2.stats_mean_std_ci(vals)
            out_r[f"mean_{m}"] = f"{mean_v:.6f}"
            out_r[f"std_{m}"] = f"{std_v:.6f}"
            out_r[f"ci95_{m}"] = f"{ci_v:.6f}"
        out_rows.append(out_r)

    v2.atomic_write_csv(out_csv, fieldnames, out_rows)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Run NS-3 Version 2 Exp 7 FEC Layer Spacing vs Provisioning vs TCAM Pareto"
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
        help="Print deduplicated job count and logical group count and exit 0 without running NS-3",
    )
    args = parser.parse_args()

    unique_tasks, logical_refs = build_exp7_tasks_and_mapping()
    logical_groups = len({
        (
            r["series"],
            r["num_layers"],
            r["avg_spacing_pkts"],
            r["layer_schedule"],
            r["compression"],
            r["downward_hyst"],
        )
        for r in logical_refs
    })

    if args.dryRun:
        print("Dry Run — Exp 7 FEC Spacing vs TCAM Pareto:")
        print(f"  Logical groups: {logical_groups} ({len(logical_refs)} group-seed evaluations)")
        print(f"  Deduplicated NS-3 runs: {len(unique_tasks)} jobs (workers={args.workers})")
        return 0

    if not v2.BIN.exists():
        print(f"ERROR: Optimized NS-3 binary not found: {v2.BIN}", file=sys.stderr)
        return 1

    v2.OUT_DIR.mkdir(parents=True, exist_ok=True)
    v2.SCRATCH_ROOT.mkdir(parents=True, exist_ok=True)

    print(
        f"Launching NS-3 v2 Exp 7 Pareto: unique_jobs={len(unique_tasks)}, "
        f"logical_groups={logical_groups}, workers={args.workers}",
        flush=True,
    )
    t0 = time.monotonic()
    results_by_key = {}

    with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as pool:
        futs = {pool.submit(v2.run_job, t): t for t in unique_tasks}
        done = 0
        for fut in concurrent.futures.as_completed(futs):
            task = futs[fut]
            res = fut.result()
            results_by_key[task["cache_key"]] = res
            done += 1
            if done % 15 == 0 or done == len(unique_tasks):
                dt = time.monotonic() - t0
                print(
                    f"  [exp7 {done:3d}/{len(unique_tasks)}] elapsed={dt:.1f}s "
                    f"last={task['runTag']} uc={res['unicastGoodputMbps']:.2f} "
                    f"err={res['meanAbsProvisioningErrorPkts']:.2f} "
                    f"tcam={res['coreMulticastFecRules']:.1f} "
                    f"postFail={res['protectedCohortPostFecFail']:.4f}",
                    flush=True,
                )

    out_csv = v2.OUT_DIR / "exp_v2_7_fec_spacing_tcam_pareto.csv"
    write_exp7_csv(results_by_key, logical_refs, out_csv)
    print(f"Exp 7 complete in {time.monotonic() - t0:.1f}s!", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
