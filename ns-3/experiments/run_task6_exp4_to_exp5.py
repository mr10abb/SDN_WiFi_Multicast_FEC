#!/usr/bin/env python3
"""
Task 6 Flagship Research Experiments — Suites Exp 4 and Exp 5.
Multi-seed NS-3 simulations (n = 5 runs, two-sided 95% Student-t CIs) across 16 cores.
"""

import concurrent.futures
import csv
import json
import math
import statistics
import subprocess
import sys
import time
from collections import defaultdict
from pathlib import Path

ROOT = Path("/home/mr14aco/SDN_WiFi_Multicast_FEC")
BIN = ROOT / "ns-3/ns-3.40/build/contrib/sdn-multicast-fec/examples/ns3.40-run-journal1-experiment-default"
OUT_DIR = ROOT / "ns-3/experiments/results"
SCRATCH_DIR = Path("/tmp/ns3_task6_e4_5")

RUNS = [1, 2, 3, 4, 5]
MAX_WORKERS = 16
T_CRIT_DF4 = 2.7764451051977987

SUMMARY_METRICS = [
    "unicastGoodputMbps",
    "protectedCohortPreFecLoss",
    "protectedCohortPostFecFail",
    "allCohortPostFecFail",
    "meanSelectedFecLayers",
    "totalWiredCoreMbps",
    "meanCoreSwitchTcamRules",
    "coreMulticastFecRules",
    "feedbackDeliveryRatio",
    "rhoCcaBusy",
    "rhoTxMulticastAndAdmin",
    "rhoIdle",
]


def stats_mean_sd_ci(vals: list) -> tuple:
    n = len(vals)
    m = statistics.mean(vals)
    sd = statistics.stdev(vals) if n > 1 else 0.0
    t_crit = T_CRIT_DF4 if n == 5 else 1.96
    ci = t_crit * sd / math.sqrt(max(1, n))
    return m, sd, ci


def run_job(task: dict) -> dict:
    run_tag = task["runTag"]
    out_dir = SCRATCH_DIR / run_tag
    out_dir.mkdir(parents=True, exist_ok=True)
    cmd = [
        str(BIN),
        *task["args"],
        f"--seed={task['seed']}",
        f"--run={task['run']}",
        f"--outDir={out_dir}",
        f"--runTag={run_tag}",
    ]
    t0 = time.monotonic()
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    elapsed = time.monotonic() - t0
    if proc.returncode != 0:
        raise RuntimeError(
            f"NS-3 failed on {run_tag} (rc={proc.returncode}):\n{proc.stdout}\n{proc.stderr}"
        )
    parsed = None
    for line in proc.stdout.splitlines():
        ls = line.strip()
        if ls.startswith("{") and ls.endswith("}"):
            parsed = json.loads(ls)
    if parsed is None:
        raise RuntimeError(f"Missing JSON line for {run_tag}:\n{proc.stdout}")

    return {
        "suite": task["suite"],
        "meta": task["meta"],
        "seed": task["seed"],
        "run": task["run"],
        "out_dir": str(out_dir),
        "runTag": run_tag,
        "elapsed_sec": round(elapsed, 3),
        **parsed,
    }


def aggregate_and_write(rows: list, group_keys: list, out_csv: Path) -> None:
    grouped = defaultdict(list)
    for r in rows:
        gk = tuple(r["meta"][k] for k in group_keys)
        grouped[gk].append(r)

    fieldnames = list(group_keys) + ["n_runs"]
    for m in SUMMARY_METRICS:
        fieldnames.extend([f"{m}_mean", f"{m}_sd", f"{m}_ci95"])

    out_rows = []
    for gk in sorted(grouped.keys()):
        grp = grouped[gk]
        out_r = {k: v for k, v in zip(group_keys, gk)}
        out_r["n_runs"] = len(grp)
        for m in SUMMARY_METRICS:
            vals = [float(x[m]) for x in grp]
            mean_v, sd_v, ci_v = stats_mean_sd_ci(vals)
            out_r[f"{m}_mean"] = f"{mean_v:.6f}"
            out_r[f"{m}_sd"] = f"{sd_v:.6f}"
            out_r[f"{m}_ci95"] = f"{ci_v:.6f}"
        out_rows.append(out_r)

    with open(out_csv, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames)
        w.writeheader()
        w.writerows(out_rows)
    print(f"  -> Wrote {len(out_rows)} aggregated rows to {out_csv}")


def build_tasks() -> list:
    tasks = []

    # -------------------------------------------------------------------------
    # EXP 4A: 7-Switch T2 Multi-AP & Multi-Feed Scalability (S = 1..8)
    # -------------------------------------------------------------------------
    e4a_policies = [
        ("policy_a", 0.45),
        ("policy_b_mckp", 0.40),
        ("sdn_edge_only", 0.45),
        ("nonsdn_n1_static", 0.45),
        ("nonsdn_n2_e2e_sender", 0.45),
    ]
    for pol, rho_cap in e4a_policies:
        for s in [1, 2, 4, 6, 8]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp4a",
                    "seed": 20264,
                    "run": r,
                    "runTag": f"e4a_{pol}_S{s}_r{r}",
                    "meta": {"policy": pol, "num_flows": s},
                    "args": [
                        "--topo=T2", "--ap2Ch100=true", f"--policy={pol}", f"--numFlows={s}", "--archetype=0",
                        "--kPkt=18", "--rMax=28", "--rStatic=13",
                        "--numUes=40", "--outlierFrac=0.05", "--gamma=0.88", "--mobility=M1_static",
                        "--cellRadius=15.0", "--subPattern=heterogeneous", "--multiChannelRf=true",
                        "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                        "--dInt=0.14", "--ccaMode=true", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                        f"--rhoMaxDomain={rho_cap:.2f}",
                        "--epochSec=4.0", "--fbPeriodSec=4.0", "--fbSchema=consolidated",
                        "--lookbackSec=8.0", "--kappaConf=0.10",
                        "--simSec=24.0", "--warmupSec=6.0",
                    ],
                })

    # -------------------------------------------------------------------------
    # EXP 4B: Proposition 4 TCAM Rule Compression (L_max = 16, 32, 64, 128)
    # -------------------------------------------------------------------------
    for rmax in [16, 32, 64, 128]:
        for comp in ["aligned_cidr", "unaligned_dyadic", "exact_of10"]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp4b",
                    "seed": 20264,
                    "run": r,
                    "runTag": f"e4b_{comp}_L{rmax}_r{r}",
                    "meta": {"compression": comp, "r_max": rmax, "use_vnf": 0},
                    "args": [
                        "--topo=T2", "--ap2Ch100=true", "--policy=policy_a", f"--compression={comp}",
                        "--numFlows=4", "--archetype=4", "--kPkt=18", f"--rMax={rmax}",
                        "--numUes=40", "--outlierFrac=0.05", "--gamma=0.88", "--mobility=M1_static",
                        "--subPattern=heterogeneous", "--multiChannelRf=true",
                        "--ucMcs=HtMcs6", "--dInt=0.14", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                        "--epochSec=4.0", "--fbPeriodSec=4.0",
                        "--lookbackSec=8.0", "--kappaConf=0.10",
                        "--simSec=16.0", "--warmupSec=6.0",
                    ],
                })
    # Also verify VNF + egressRewrite at rMax=64
    for r in RUNS:
        tasks.append({
            "suite": "exp4b",
            "seed": 20264,
            "run": r,
            "runTag": f"e4b_aligned_cidr_vnf_rewr_L64_r{r}",
            "meta": {"compression": "aligned_cidr_vnf_rewr", "r_max": 64, "use_vnf": 1},
            "args": [
                "--topo=T2", "--ap2Ch100=true", "--policy=policy_a", "--compression=aligned_cidr",
                "--useVnf=true", "--egressRewrite=true",
                "--numFlows=4", "--archetype=4", "--kPkt=18", "--rMax=64",
                "--numUes=40", "--outlierFrac=0.05", "--gamma=0.88", "--mobility=M1_static",
                "--subPattern=heterogeneous", "--multiChannelRf=true",
                "--ucMcs=HtMcs6", "--dInt=0.14", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                "--epochSec=4.0", "--fbPeriodSec=4.0",
                "--lookbackSec=8.0", "--kappaConf=0.10",
                "--simSec=16.0", "--warmupSec=6.0",
            ],
        })

    # -------------------------------------------------------------------------
    # EXP 5A: 75 s Step-Interference Transient (0.05 -> 0.45 -> 0.05)
    # -------------------------------------------------------------------------
    for pol in ["policy_a", "open_loop", "step_rule", "ered", "nonsdn_n1_static"]:
        for r in RUNS:
            tasks.append({
                "suite": "exp5a",
                "seed": 20265,
                "run": r,
                "runTag": f"e5a_{pol}_r{r}",
                "meta": {"policy": pol},
                "args": [
                    "--topo=T1", f"--policy={pol}", "--numFlows=2", "--archetype=4",
                    "--numUes=30", "--outlierFrac=0.033", "--mobility=M1_static",
                    "--cellRadius=15.0", "--rStatic=24",
                    "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                    "--rfSchedule=step_transient", "--stepLowDuty=0.05",
                    "--dInt=0.45", "--stepUpSec=25.0", "--stepDnSec=50.0",
                    "--ccaMode=true", "--rfTxPowerDbm=10.0",
                    "--epochSec=2.0", "--fbPeriodSec=2.0", "--lookbackSec=8.0", "--kappaConf=0.10",
                    "--simSec=75.0", "--warmupSec=5.0",
                ],
            })

    # -------------------------------------------------------------------------
    # EXP 5B-1: Mobility Profiles M1..M4 across Policy A, Open-Loop, Non-SDN N4 M2U
    # -------------------------------------------------------------------------
    for mob in ["M1_static", "M2_walk", "M3_roam", "M4_mixed"]:
        for pol in ["policy_a", "open_loop", "nonsdn_n4_ap_m2u"]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp5b_mob",
                    "seed": 20265,
                    "run": r,
                    "runTag": f"e5b_{mob}_{pol}_r{r}",
                    "meta": {"mobility": mob, "policy": pol},
                    "args": [
                        "--topo=T2", f"--policy={pol}", "--numFlows=2", "--archetype=4",
                        "--numUes=32", "--outlierFrac=0.05", "--gamma=0.85", f"--mobility={mob}",
                        "--cellRadius=15.0", "--multiChannelRf=true", "--m2uAutoRate=true",
                        "--ucMcs=HtMcs6", "--dInt=0.18", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                        "--epochSec=2.5", "--fbPeriodSec=2.5", "--lookbackSec=10.0", "--kappaConf=0.10",
                        "--fbSchema=mobility_burst",
                        "--simSec=40.0", "--warmupSec=5.0",
                    ],
                })

    # -------------------------------------------------------------------------
    # EXP 5B-2: Live AP1 -> AP2 Inter-AP Roaming Graft/Prune Trajectory
    # -------------------------------------------------------------------------
    for r in RUNS:
        tasks.append({
            "suite": "exp5b_roam",
            "seed": 20265,
            "run": r,
            "runTag": f"e5b_roam_demo_r{r}",
            "meta": {"policy": "policy_a"},
            "args": [
                "--topo=T2", "--roamHandoverDemo=true", "--policy=policy_a",
                "--numFlows=1", "--archetype=4", "--numUes=8", "--outlierFrac=0.0",
                "--ucMcs=HtMcs6", "--dInt=0.14", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                "--epochSec=2.0", "--fbPeriodSec=2.0", "--lookbackSec=8.0",
                "--fbSchema=mobility_burst", "--kappaConf=0.05",
                "--simSec=50.0", "--warmupSec=3.0",
            ],
        })

    return tasks


def aggregate_exp4a_ap_flow_matrix(exp4a_rows: list, out_csv: Path) -> None:
    s4_rows = [r for r in exp4a_rows if r["meta"]["policy"] == "policy_a" and r["meta"]["num_flows"] == 4]
    by_fa = defaultdict(list)
    for row in s4_rows:
        p = Path(row["out_dir"]) / f"{row['runTag']}_ap_flow_layers.csv"
        with open(p, "r", newline="") as f:
            for rec in csv.DictReader(f):
                by_fa[(int(rec["flow_id"]), int(rec["ap_id"]))].append(float(rec["selected_k"]))

    with open(out_csv, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["flow_id", "ap_id", "n_runs", "selected_k_mean", "selected_k_sd", "selected_k_ci95"])
        for (fid, apid) in sorted(by_fa.keys()):
            m, sd, ci = stats_mean_sd_ci(by_fa[(fid, apid)])
            w.writerow([fid, apid, len(by_fa[(fid, apid)]), f"{m:.6f}", f"{sd:.6f}", f"{ci:.6f}"])
    print(f"  -> Wrote Exp 4A AP-Flow matrix to {out_csv}")


def aggregate_exp5a_timeseries(exp5a_rows: list, out_csv: Path) -> None:
    by_pt = defaultdict(lambda: defaultdict(list))
    for row in exp5a_rows:
        pol = row["meta"]["policy"]
        p = Path(row["out_dir"]) / f"{row['runTag']}_timeseries.csv"
        with open(p, "r", newline="") as f:
            for rec in csv.DictReader(f):
                t_sec = int(round(float(rec["epoch_sec"])))
                by_pt[(pol, t_sec)]["unicast_mbps"].append(float(rec["unicast_mbps"]))
                by_pt[(pol, t_sec)]["k_ij"].append(float(rec["k_ij"]))
                by_pt[(pol, t_sec)]["post_fec_fail"].append(float(rec["post_fec_fail"]))

    with open(out_csv, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow([
            "policy", "epoch_sec", "n_runs",
            "unicast_mbps_mean", "unicast_mbps_ci95",
            "k_ij_mean", "k_ij_ci95",
            "post_fec_fail_mean", "post_fec_fail_ci95",
        ])
        for (pol, t_sec) in sorted(by_pt.keys()):
            d = by_pt[(pol, t_sec)]
            uc_m, _, uc_ci = stats_mean_sd_ci(d["unicast_mbps"])
            k_m, _, k_ci = stats_mean_sd_ci(d["k_ij"])
            pf_m, _, pf_ci = stats_mean_sd_ci(d["post_fec_fail"])
            w.writerow([
                pol, t_sec, len(d["unicast_mbps"]),
                f"{uc_m:.6f}", f"{uc_ci:.6f}",
                f"{k_m:.6f}", f"{k_ci:.6f}",
                f"{pf_m:.6f}", f"{pf_ci:.6f}",
            ])
    print(f"  -> Wrote Exp 5A step-transient time-series to {out_csv}")


def aggregate_exp5b_roaming_ts(roam_rows: list, out_csv: Path) -> None:
    by_t = defaultdict(lambda: defaultdict(list))
    for row in roam_rows:
        p = Path(row["out_dir"]) / f"{row['runTag']}_ap_layers_ts.csv"
        ts_p = Path(row["out_dir"]) / f"{row['runTag']}_timeseries.csv"
        wired_map = {}
        if ts_p.exists():
            with open(ts_p, "r", newline="") as ft:
                for rec in csv.DictReader(ft):
                    wired_map[int(round(float(rec["epoch_sec"])))] = float(rec["wired_mbps"])
        with open(p, "r", newline="") as f:
            for rec in csv.DictReader(f):
                t_sec = int(round(float(rec["t_sec"])))
                by_t[t_sec]["k_ap1"].append(float(rec["k_ap1"]))
                by_t[t_sec]["k_ap2"].append(float(rec["k_ap2"]))
                if t_sec in wired_map:
                    by_t[t_sec]["wired_mbps"].append(wired_map[t_sec])

    with open(out_csv, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow([
            "t_sec", "n_runs",
            "k_ap1_mean", "k_ap1_ci95",
            "k_ap2_mean", "k_ap2_ci95",
            "wired_mbps_mean", "wired_mbps_ci95",
        ])
        for t_sec in sorted(by_t.keys()):
            d = by_t[t_sec]
            if not d["wired_mbps"]:
                continue
            k1_m, _, k1_ci = stats_mean_sd_ci(d["k_ap1"])
            k2_m, _, k2_ci = stats_mean_sd_ci(d["k_ap2"])
            w_m, _, w_ci = stats_mean_sd_ci(d["wired_mbps"])
            w.writerow([
                t_sec, len(d["k_ap1"]),
                f"{k1_m:.6f}", f"{k1_ci:.6f}",
                f"{k2_m:.6f}", f"{k2_ci:.6f}",
                f"{w_m:.6f}", f"{w_ci:.6f}",
            ])
    print(f"  -> Wrote Exp 5B live handover time-series to {out_csv}")


def main() -> int:
    if not BIN.exists():
        print(f"ERROR: NS-3 binary missing: {BIN}", file=sys.stderr)
        return 1

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    SCRATCH_DIR.mkdir(parents=True, exist_ok=True)

    tasks = build_tasks()
    total = len(tasks)
    print(f"Launching Task 6 Suites Exp 4..5: {total} NS-3 runs across {MAX_WORKERS} workers...")
    t0 = time.monotonic()

    results_by_suite = defaultdict(list)
    with concurrent.futures.ProcessPoolExecutor(max_workers=MAX_WORKERS) as pool:
        futs = {pool.submit(run_job, t): t for t in tasks}
        done = 0
        for fut in concurrent.futures.as_completed(futs):
            res = fut.result()
            results_by_suite[res["suite"]].append(res)
            done += 1
            if done % 20 == 0 or done == total:
                dt = time.monotonic() - t0
                print(
                    f"  [{done:3d}/{total}] elapsed={dt:.1f}s last={futs[fut]['runTag']} "
                    f"wired={res['totalWiredCoreMbps']:.2f} Mbps tcamMc={res['coreMulticastFecRules']}",
                    flush=True,
                )

    print("\nAggregating Exp 4..5 summary CSVs:")
    aggregate_and_write(results_by_suite["exp4a"], ["policy", "num_flows"], OUT_DIR / "exp4a_multifeed_core_scaling.csv")
    aggregate_exp4a_ap_flow_matrix(results_by_suite["exp4a"], OUT_DIR / "exp4a_ap_flow_matrix_S4.csv")
    aggregate_and_write(results_by_suite["exp4b"], ["compression", "r_max", "use_vnf"], OUT_DIR / "exp4b_tcam_compression.csv")
    aggregate_and_write(results_by_suite["exp5a"], ["policy"], OUT_DIR / "exp5a_step_transient_summary.csv")
    aggregate_exp5a_timeseries(results_by_suite["exp5a"], OUT_DIR / "exp5a_step_transient_timeseries.csv")
    aggregate_and_write(results_by_suite["exp5b_mob"], ["mobility", "policy"], OUT_DIR / "exp5b_mobility_profiles.csv")
    aggregate_exp5b_roaming_ts(results_by_suite["exp5b_roam"], OUT_DIR / "exp5b_roaming_handover_timeseries.csv")

    print(f"Exp 4..5 complete in {time.monotonic() - t0:.1f}s!")
    return 0


if __name__ == "__main__":
    sys.exit(main())

