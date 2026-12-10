#!/usr/bin/env python3
"""
Targeted rerun of Policy A / Policy B rows from Task 6 Suites Exp 1B, 1C, 2B, 3A, 3B
(195 runs in /tmp/ns3_task6_rerun) PLUS Batch 2 Exp 5A/5B remaining/fixed runs
(25 runs in /tmp/ns3_task6_e4_5) after fixing UE multicast startup association timing
(ueStartSec = 1.40 s for simSec >= 12 s), 2-epoch TelemetryServer lookback window,
kappaConf = 0.10, Exp 2B Policy B rhoMaxDomain = 0.52, and AP2 handover waypoint settle.

Merges Batch 1 with preserved Non-SDN / ablation rows in exp{1b,3a,3b}*.csv and
reconstructs all 7 Exp 4..5 aggregated CSVs from the complete 280 run directories in
/tmp/ns3_task6_e4_5.
"""

import argparse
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

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import run_task6_exp4_to_exp5 as e4_5

ROOT = Path("/home/mr14aco/SDN_WiFi_Multicast_FEC")
BIN = ROOT / "ns-3/ns-3.40/build/contrib/sdn-multicast-fec/examples/ns3.40-run-journal1-experiment-default"
OUT_DIR = ROOT / "ns-3/experiments/results"
SCRATCH_DIR = Path("/tmp/ns3_task6_rerun")
E4_5_SCRATCH_DIR = Path("/tmp/ns3_task6_e4_5")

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

SUMMARY_CSV_TO_METRIC = {
    "unicast_goodput_mbps": "unicastGoodputMbps",
    "protected_pre_fec_loss": "protectedCohortPreFecLoss",
    "protected_post_fec_fail": "protectedCohortPostFecFail",
    "all_post_fec_fail": "allCohortPostFecFail",
    "mean_selected_fec_layers": "meanSelectedFecLayers",
    "total_wired_core_mbps": "totalWiredCoreMbps",
    "mean_core_switch_tcam_rules": "meanCoreSwitchTcamRules",
    "feedback_delivery_ratio": "feedbackDeliveryRatio",
    "rho_cca_busy": "rhoCcaBusy",
    "rho_tx_mc_admin": "rhoTxMulticastAndAdmin",
    "rho_idle": "rhoIdle",
}


def stats_mean_sd_ci(vals: list) -> tuple:
    n = len(vals)
    m = statistics.mean(vals)
    sd = statistics.stdev(vals) if n > 1 else 0.0
    t_crit = T_CRIT_DF4 if n == 5 else 1.96
    ci = t_crit * sd / math.sqrt(max(1, n))
    return m, sd, ci


def run_job(task: dict) -> dict:
    run_tag = task["runTag"]
    out_base = Path(task.get("out_base", SCRATCH_DIR))
    out_dir = out_base / run_tag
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


def merge_and_write(rows: list, group_keys: list, out_csv: Path, preserve_existing: bool) -> None:
    fieldnames = list(group_keys) + ["n_runs"]
    for m in SUMMARY_METRICS:
        fieldnames.extend([f"{m}_mean", f"{m}_sd", f"{m}_ci95"])

    merged = {}
    if preserve_existing and out_csv.exists():
        with open(out_csv, "r", newline="") as f:
            for rec in csv.DictReader(f):
                gk = tuple(str(rec[k]) for k in group_keys)
                merged[gk] = rec

    grouped = defaultdict(list)
    for r in rows:
        gk = tuple(str(r["meta"][k]) for k in group_keys)
        grouped[gk].append(r)

    for gk, grp in grouped.items():
        out_r = {k: str(grp[0]["meta"][k]) for k in group_keys}
        out_r["n_runs"] = str(len(grp))
        for m in SUMMARY_METRICS:
            vals = [float(x[m]) for x in grp]
            mean_v, sd_v, ci_v = stats_mean_sd_ci(vals)
            out_r[f"{m}_mean"] = f"{mean_v:.6f}"
            out_r[f"{m}_sd"] = f"{sd_v:.6f}"
            out_r[f"{m}_ci95"] = f"{ci_v:.6f}"
        merged[gk] = out_r

    def sort_key(gk_item):
        out = []
        for v in gk_item[0]:
            try:
                out.append((0, float(v), v))
            except ValueError:
                out.append((1, 0.0, v))
        return tuple(out)

    sorted_rows = [v for _, v in sorted(merged.items(), key=sort_key)]
    with open(out_csv, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames)
        w.writeheader()
        w.writerows(sorted_rows)
    print(f"  -> Wrote {len(sorted_rows)} rows (updated {len(grouped)} groups) to {out_csv}")


def load_e4_5_run_from_disk(task: dict) -> dict:
    run_tag = task["runTag"]
    run_dir = E4_5_SCRATCH_DIR / run_tag
    summary_csv = run_dir / f"{run_tag}_summary.csv"
    if not summary_csv.exists():
        raise FileNotFoundError(f"Missing summary CSV for Exp 4..5 reconstruction: {summary_csv}")

    with open(summary_csv, "r", newline="") as f:
        rows = list(csv.DictReader(f))
    if not rows:
        raise ValueError(f"Empty summary CSV: {summary_csv}")
    rec = rows[0]

    row_data = {
        "suite": task["suite"],
        "meta": task["meta"],
        "seed": task["seed"],
        "run": task["run"],
        "out_dir": str(run_dir),
        "runTag": run_tag,
    }
    for csv_col, metric_key in SUMMARY_CSV_TO_METRIC.items():
        row_data[metric_key] = float(rec[csv_col])

    core_mc_fec_rules = 0.0
    tcam_csv = run_dir / f"{run_tag}_switch_tcam.csv"
    if tcam_csv.exists():
        with open(tcam_csv, "r", newline="") as ft:
            for trec in csv.DictReader(ft):
                if int(trec["sw_idx"]) == 1:
                    core_mc_fec_rules = float(trec["multicast_fec_rules"])
                    break
    row_data["coreMulticastFecRules"] = core_mc_fec_rules
    return row_data


def build_tasks() -> list:
    tasks = []

    # -------------------------------------------------------------------------
    # Batch 1 (195 runs -> /tmp/ns3_task6_rerun/<runTag>)
    # -------------------------------------------------------------------------

    # 1. EXP 1B: PolicyA_CCA1 and PolicyA_CCA0 (preserve NonSdnN1_CCA1)
    for pol, cca, lbl in [("policy_a", True, "PolicyA_CCA1"), ("policy_a", False, "PolicyA_CCA0")]:
        for d in [0.00, 0.12, 0.24, 0.36, 0.48, 0.60]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp1b",
                    "seed": 20261,
                    "run": r,
                    "runTag": f"e1b_{lbl}_d{int(round(d*100)):02d}_r{r}",
                    "out_base": SCRATCH_DIR,
                    "meta": {"config_label": lbl, "policy": pol, "cca_mode": int(cca), "d_int": d},
                    "args": [
                        "--topo=T1", f"--policy={pol}", "--numFlows=2", "--archetype=4",
                        "--numUes=25", "--outlierFrac=0.05", "--mobility=M1_static",
                        "--cellRadius=15.0", "--rStatic=24",
                        "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true", "--mcMacMode=ModeA",
                        f"--dInt={d:.2f}", f"--ccaMode={'true' if cca else 'false'}",
                        "--rfTxPowerDbm=10.0", "--tCycMs=10.0",
                        f"--rfSchedule={'clean' if d <= 0.0 else 'ctmc'}",
                        "--epochSec=4.0", "--fbPeriodSec=4.0", "--fbSchema=consolidated",
                        "--lookbackSec=8.0", "--kappaConf=0.10",
                        "--simSec=26.0", "--warmupSec=6.0",
                    ],
                })

    # 2. EXP 1C: Periodic AWG vs CTMC (all Policy A)
    for sched in ["periodic_awg", "ctmc"]:
        for d in [0.10, 0.20, 0.30, 0.40, 0.50]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp1c",
                    "seed": 20261,
                    "run": r,
                    "runTag": f"e1c_{sched}_d{int(round(d*100)):02d}_r{r}",
                    "out_base": SCRATCH_DIR,
                    "meta": {"rf_schedule": sched, "d_int": d},
                    "args": [
                        "--topo=T1", "--policy=policy_a", "--numFlows=1", "--archetype=4",
                        "--numUes=20", "--outlierFrac=0.0", "--mobility=M1_static",
                        "--cellRadius=15.0", "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                        f"--dInt={d:.2f}", "--ccaMode=true", "--rfTxPowerDbm=10.0",
                        "--tCycMs=10.0", f"--rfSchedule={sched}",
                        "--epochSec=4.0", "--fbPeriodSec=4.0",
                        "--lookbackSec=8.0", "--kappaConf=0.10",
                        "--simSec=24.0", "--warmupSec=4.0",
                    ],
                })

    # 3. EXP 2B: Mixed 4-Archetype Flows + Feedback Parameterisation (PolicyB rhoMaxDomain=0.52)
    e2b_variants = [
        ("PolicyA_Cons_5s_UDP", "policy_a", "consolidated", 5.0, "false", 0.45),
        ("PolicyB_MCKP_5s_UDP", "policy_b_mckp", "consolidated", 5.0, "false", 0.52),
        ("NonSdn_N1_Static", "nonsdn_n1_static", "consolidated", 5.0, "false", 0.45),
        ("PolicyA_Compact_1s_UDP", "policy_a", "compact_udp", 1.0, "false", 0.45),
        ("PolicyA_Cons_10s_UDP", "policy_a", "consolidated", 10.0, "false", 0.45),
        ("PolicyA_Ext_1s_TCP", "policy_a", "extended", 1.0, "true", 0.45),
    ]
    for vlbl, pol, fbs, fbp, tcp_str, rho_cap in e2b_variants:
        for r in RUNS:
            tasks.append({
                "suite": "exp2b",
                "seed": 20262,
                "run": r,
                "runTag": f"e2b_{vlbl}_r{r}",
                "out_base": SCRATCH_DIR,
                "meta": {
                    "variant_label": vlbl, "policy": pol, "fb_schema": fbs,
                    "fb_period_s": fbp, "fb_tcp": int(tcp_str == "true"),
                },
                "args": [
                    "--topo=T1", f"--policy={pol}", "--numFlows=4", "--archetype=0",
                    "--numUes=50", "--outlierFrac=0.02", "--mobility=M1_static",
                    "--cellRadius=15.0", "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                    "--dInt=0.14", "--ccaMode=true", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                    f"--rhoMaxDomain={rho_cap:.2f}",
                    f"--fbSchema={fbs}", f"--fbPeriodSec={fbp:.1f}", f"--fbUseTcp={tcp_str}",
                    "--epochSec=5.0", "--lookbackSec=10.0", "--kappaConf=0.10",
                    "--simSec=26.0", "--warmupSec=6.0",
                ],
            })

    # 4. EXP 3A: Outlier Sweep (Policy A only; preserve N1, N2, N3, ered, step_rule)
    for ofrac in [0.00, 0.025, 0.05, 0.10, 0.20]:
        for r in RUNS:
            tasks.append({
                "suite": "exp3a",
                "seed": 20263,
                "run": r,
                "runTag": f"e3a_policy_a_o{int(round(ofrac*1000)):03d}_r{r}",
                "out_base": SCRATCH_DIR,
                "meta": {"policy": "policy_a", "outlier_frac": ofrac},
                "args": [
                    "--topo=T1", "--policy=policy_a", "--numFlows=2", "--archetype=4",
                    "--numUes=40", f"--outlierFrac={ofrac:.3f}", "--mobility=M1_static",
                    "--cellRadius=16.0", "--rStatic=24",
                    "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                    "--dInt=0.14", "--ccaMode=true", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                    "--epochSec=4.0", "--fbPeriodSec=4.0", "--fbSchema=consolidated",
                    "--lookbackSec=8.0", "--kappaConf=0.10",
                    "--simSec=26.0", "--warmupSec=6.0",
                ],
            })

    # 5. EXP 3B: UE Population N_UE Sweep (PolicyA_Out5 only; preserve N1 & N4)
    for nue in [2, 5, 10, 20, 35, 50]:
        for r in RUNS:
            tasks.append({
                "suite": "exp3b",
                "seed": 20263,
                "run": r,
                "runTag": f"e3b_PolicyA_Out5_U{nue:02d}_r{r}",
                "out_base": SCRATCH_DIR,
                "meta": {"config_label": "PolicyA_Out5", "policy": "policy_a", "outlier_frac": 0.05, "num_ues": nue},
                "args": [
                    "--topo=T1", "--policy=policy_a", "--numFlows=2", "--archetype=4",
                    f"--numUes={nue}", "--outlierFrac=0.05", "--mobility=M1_static",
                    "--cellRadius=16.0", "--rStatic=24", "--m2uAutoRate=true",
                    "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                    "--dInt=0.08", "--ccaMode=true", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                    "--epochSec=4.0", "--fbPeriodSec=4.0", "--fbSchema=consolidated",
                    "--lookbackSec=8.0", "--kappaConf=0.10",
                    "--simSec=22.0", "--warmupSec=4.0",
                ],
            })

    # -------------------------------------------------------------------------
    # Batch 2 (25 runs -> /tmp/ns3_task6_e4_5/<runTag>)
    # -------------------------------------------------------------------------

    # 6. EXP 5A: policy_a fixed (5 runs)
    for r in RUNS:
        tasks.append({
            "suite": "exp5a",
            "seed": 20265,
            "run": r,
            "runTag": f"e5a_policy_a_r{r}",
            "out_base": E4_5_SCRATCH_DIR,
            "meta": {"policy": "policy_a"},
            "args": [
                "--topo=T1", "--policy=policy_a", "--numFlows=2", "--archetype=4",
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

    # 7. EXP 5B-1: M2_walk across policy_a, open_loop, nonsdn_n4_ap_m2u (15 runs)
    for pol in ["policy_a", "open_loop", "nonsdn_n4_ap_m2u"]:
        for r in RUNS:
            tasks.append({
                "suite": "exp5b_mob",
                "seed": 20265,
                "run": r,
                "runTag": f"e5b_M2_walk_{pol}_r{r}",
                "out_base": E4_5_SCRATCH_DIR,
                "meta": {"mobility": "M2_walk", "policy": pol},
                "args": [
                    "--topo=T2", f"--policy={pol}", "--numFlows=2", "--archetype=4",
                    "--numUes=32", "--outlierFrac=0.05", "--gamma=0.85", "--mobility=M2_walk",
                    "--cellRadius=15.0", "--multiChannelRf=true", "--m2uAutoRate=true",
                    "--ucMcs=HtMcs6", "--dInt=0.18", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                    "--epochSec=2.5", "--fbPeriodSec=2.5", "--lookbackSec=10.0", "--kappaConf=0.10",
                    "--fbSchema=mobility_burst",
                    "--simSec=40.0", "--warmupSec=5.0",
                ],
            })

    # 8. EXP 5B-2: Live AP1 -> AP2 Roaming Demo (5 runs)
    for r in RUNS:
        tasks.append({
            "suite": "exp5b_roam",
            "seed": 20265,
            "run": r,
            "runTag": f"e5b_roam_demo_r{r}",
            "out_base": E4_5_SCRATCH_DIR,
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


def main() -> int:
    parser = argparse.ArgumentParser(description="Targeted Task 6 rerun & Exp 4..5 reconstruction")
    parser.add_argument(
        "--aggregate-only",
        action="store_true",
        help="Skip running NS-3 jobs and only reconstruct all 7 Exp 4..5 CSVs from /tmp/ns3_task6_e4_5",
    )
    cli_args = parser.parse_args()

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    t0 = time.monotonic()

    if not cli_args.aggregate_only:
        if not BIN.exists():
            print(f"ERROR: NS-3 binary missing: {BIN}", file=sys.stderr)
            return 1

        SCRATCH_DIR.mkdir(parents=True, exist_ok=True)
        E4_5_SCRATCH_DIR.mkdir(parents=True, exist_ok=True)

        tasks = build_tasks()
        total = len(tasks)
        print(f"Launching Targeted Rerun (Batch 1 + Batch 2): {total} NS-3 runs across {MAX_WORKERS} workers...")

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
                        f"uc={res['unicastGoodputMbps']:.2f} Mbps k={res['meanSelectedFecLayers']:.2f} "
                        f"fail={res['protectedCohortPostFecFail']:.4f}",
                        flush=True,
                    )

        print("\nMerging & writing updated Exp 1B, 1C, 2B, 3A, 3B CSVs:")
        merge_and_write(results_by_suite["exp1b"], ["config_label", "policy", "cca_mode", "d_int"],
                        OUT_DIR / "exp1b_closedloop_vs_duty.csv", preserve_existing=True)
        merge_and_write(results_by_suite["exp1c"], ["rf_schedule", "d_int"],
                        OUT_DIR / "exp1c_periodic_vs_ctmc.csv", preserve_existing=False)
        merge_and_write(results_by_suite["exp2b"], ["variant_label", "policy", "fb_schema", "fb_period_s", "fb_tcp"],
                        OUT_DIR / "exp2b_mixed_and_feedback_params.csv", preserve_existing=False)
        merge_and_write(results_by_suite["exp3a"], ["policy", "outlier_frac"],
                        OUT_DIR / "exp3a_outlier_sweep.csv", preserve_existing=True)
        merge_and_write(results_by_suite["exp3b"], ["config_label", "policy", "outlier_frac", "num_ues"],
                        OUT_DIR / "exp3b_nue_m2u_crossover.csv", preserve_existing=True)

    print("\nReconstructing all 7 Exp 4..5 CSVs from 280 run directories in /tmp/ns3_task6_e4_5:")
    all_e4_5_tasks = e4_5.build_tasks()
    e4_5_by_suite = defaultdict(list)
    for t in all_e4_5_tasks:
        row_data = load_e4_5_run_from_disk(t)
        e4_5_by_suite[row_data["suite"]].append(row_data)

    e4_5.aggregate_and_write(e4_5_by_suite["exp4a"], ["policy", "num_flows"],
                             OUT_DIR / "exp4a_multifeed_core_scaling.csv")
    e4_5.aggregate_exp4a_ap_flow_matrix(e4_5_by_suite["exp4a"],
                                        OUT_DIR / "exp4a_ap_flow_matrix_S4.csv")
    e4_5.aggregate_and_write(e4_5_by_suite["exp4b"], ["compression", "r_max", "use_vnf"],
                             OUT_DIR / "exp4b_tcam_compression.csv")
    e4_5.aggregate_and_write(e4_5_by_suite["exp5a"], ["policy"],
                             OUT_DIR / "exp5a_step_transient_summary.csv")
    e4_5.aggregate_exp5a_timeseries(e4_5_by_suite["exp5a"],
                                    OUT_DIR / "exp5a_step_transient_timeseries.csv")
    e4_5.aggregate_and_write(e4_5_by_suite["exp5b_mob"], ["mobility", "policy"],
                             OUT_DIR / "exp5b_mobility_profiles.csv")
    e4_5.aggregate_exp5b_roaming_ts(e4_5_by_suite["exp5b_roam"],
                                    OUT_DIR / "exp5b_roaming_handover_timeseries.csv")

    print(f"Targeted rerun + Exp 4..5 reconstruction complete in {time.monotonic() - t0:.1f}s!")
    return 0


if __name__ == "__main__":
    sys.exit(main())
