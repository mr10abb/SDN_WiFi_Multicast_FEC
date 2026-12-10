#!/usr/bin/env python3
"""
Task 6 Flagship Research Experiments — Suites Exp 1, Exp 2, and Exp 3.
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
SCRATCH_DIR = Path("/tmp/ns3_task6_e1_3")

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
    # EXP 1A: Pure Unicast Renewal-Reward vs d_int & CCA (zeroFlows=true)
    # -------------------------------------------------------------------------
    for cca in [True, False]:
        cca_lbl = "CCA1" if cca else "CCA0"
        for d in [0.00, 0.10, 0.20, 0.30, 0.40, 0.50, 0.60]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp1a",
                    "seed": 20261,
                    "run": r,
                    "runTag": f"e1a_{cca_lbl}_d{int(round(d*100)):02d}_r{r}",
                    "meta": {"cca_mode": int(cca), "d_int": d},
                    "args": [
                        "--topo=T1", "--policy=policy_a", "--zeroFlows=true",
                        "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                        f"--dInt={d:.2f}", f"--ccaMode={'true' if cca else 'false'}",
                        "--rfTxPowerDbm=10.0", "--tCycMs=10.0",
                        f"--rfSchedule={'clean' if d <= 0.0 else 'ctmc'}",
                        "--simSec=18.0", "--warmupSec=2.0",
                    ],
                })

    # -------------------------------------------------------------------------
    # EXP 1B: Closed-Loop Policy A vs Static N1 across d_int & CCA (2 feeds)
    # -------------------------------------------------------------------------
    e1b_configs = [
        ("policy_a", True, "PolicyA_CCA1"),
        ("nonsdn_n1_static", True, "NonSdnN1_CCA1"),
        ("policy_a", False, "PolicyA_CCA0"),
    ]
    for pol, cca, lbl in e1b_configs:
        for d in [0.00, 0.12, 0.24, 0.36, 0.48, 0.60]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp1b",
                    "seed": 20261,
                    "run": r,
                    "runTag": f"e1b_{lbl}_d{int(round(d*100)):02d}_r{r}",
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

    # -------------------------------------------------------------------------
    # EXP 1C: Periodic 10 ms AWG Square Wave vs Memoryless CTMC (Beating Artifact)
    # -------------------------------------------------------------------------
    for sched in ["periodic_awg", "ctmc"]:
        for d in [0.10, 0.20, 0.30, 0.40, 0.50]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp1c",
                    "seed": 20261,
                    "run": r,
                    "runTag": f"e1c_{sched}_d{int(round(d*100)):02d}_r{r}",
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

    # -------------------------------------------------------------------------
    # EXP 2A: 4 Ubiquitous UDP Archetypes x 4 Finite-Block Sizing Laws
    # -------------------------------------------------------------------------
    sizing_modes = [
        ("open_loop", "legacy_mean", "LegacyMean"),
        ("open_loop", "exact_binomial", "ExactBinomial"),
        ("open_loop", "chernoff", "Chernoff"),
        ("policy_a", "exact_binomial", "PolicyA_Conformal"),
    ]
    for arch in [1, 2, 3, 4]:
        for pol, smode, slbl in sizing_modes:
            for r in RUNS:
                tasks.append({
                    "suite": "exp2a",
                    "seed": 20262,
                    "run": r,
                    "runTag": f"e2a_A{arch}_{slbl}_r{r}",
                    "meta": {"archetype": arch, "sizing_label": slbl, "policy": pol, "sizing_mode": smode},
                    "args": [
                        "--topo=T1", f"--policy={pol}", "--numFlows=1", f"--archetype={arch}",
                        f"--sizingMode={smode}", "--numUes=25", "--outlierFrac=0.0",
                        "--mobility=M1_static", "--cellRadius=15.0",
                        "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                        "--dInt=0.20", "--ccaMode=false", "--rfTxPowerDbm=12.0",
                        "--tCycMs=10.0", "--rfSchedule=ctmc",
                        "--epochSec=3.0", "--fbPeriodSec=3.0", "--fbSchema=consolidated",
                        "--simSec=26.0", "--warmupSec=6.0",
                    ],
                })

    # -------------------------------------------------------------------------
    # EXP 2B: Mixed 4-Archetype Concurrent Flows + Feedback Parameterisation
    # -------------------------------------------------------------------------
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

    # -------------------------------------------------------------------------
    # EXP 3A: Dead-Zone Outlier Sweep (0%..20%) & 3 True Non-SDN + Ablation Benchmarks
    # -------------------------------------------------------------------------
    e3a_policies = [
        "policy_a",
        "nonsdn_n1_static",
        "nonsdn_n2_e2e_sender",
        "nonsdn_n3_safec_igmp",
        "ered",
        "step_rule",
    ]
    for pol in e3a_policies:
        for ofrac in [0.00, 0.025, 0.05, 0.10, 0.20]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp3a",
                    "seed": 20263,
                    "run": r,
                    "runTag": f"e3a_{pol}_o{int(round(ofrac*1000)):03d}_r{r}",
                    "meta": {"policy": pol, "outlier_frac": ofrac},
                    "args": [
                        "--topo=T1", f"--policy={pol}", "--numFlows=2", "--archetype=4",
                        "--numUes=40", f"--outlierFrac={ofrac:.3f}", "--mobility=M1_static",
                        "--cellRadius=16.0", "--rStatic=24",
                        "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                        "--dInt=0.14", "--ccaMode=true", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                        "--epochSec=4.0", "--fbPeriodSec=4.0", "--fbSchema=consolidated",
                        "--lookbackSec=8.0", "--kappaConf=0.10",
                        "--simSec=26.0", "--warmupSec=6.0",
                    ],
                })

    # -------------------------------------------------------------------------
    # EXP 3B: UE Population N_UE Sweep & In-AP Multicast-to-Unicast N4 Crossover
    # -------------------------------------------------------------------------
    e3b_configs = [
        ("policy_a", 0.05, "PolicyA_Out5"),
        ("nonsdn_n1_static", 0.05, "NonSdnN1_Out5"),
        ("nonsdn_n4_ap_m2u", 0.00, "NonSdnN4_M2U_Out0"),
        ("nonsdn_n4_ap_m2u", 0.05, "NonSdnN4_M2U_Out5"),
    ]
    for pol, ofrac, lbl in e3b_configs:
        for nue in [2, 5, 10, 20, 35, 50]:
            for r in RUNS:
                tasks.append({
                    "suite": "exp3b",
                    "seed": 20263,
                    "run": r,
                    "runTag": f"e3b_{lbl}_U{nue:02d}_r{r}",
                    "meta": {"config_label": lbl, "policy": pol, "outlier_frac": ofrac, "num_ues": nue},
                    "args": [
                        "--topo=T1", f"--policy={pol}", "--numFlows=2", "--archetype=4",
                        f"--numUes={nue}", f"--outlierFrac={ofrac:.2f}", "--mobility=M1_static",
                        "--cellRadius=16.0", "--rStatic=24", "--m2uAutoRate=true",
                        "--ucMcs=HtMcs6", "--ampduB=11", "--rtsCts=true",
                        "--dInt=0.08", "--ccaMode=true", "--rfTxPowerDbm=10.0", "--rfSchedule=ctmc",
                        "--epochSec=4.0", "--fbPeriodSec=4.0", "--fbSchema=consolidated",
                        "--lookbackSec=8.0", "--kappaConf=0.10",
                        "--simSec=22.0", "--warmupSec=4.0",
                    ],
                })

    return tasks


def main() -> int:
    if not BIN.exists():
        print(f"ERROR: NS-3 binary missing: {BIN}", file=sys.stderr)
        return 1

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    SCRATCH_DIR.mkdir(parents=True, exist_ok=True)

    tasks = build_tasks()
    total = len(tasks)
    print(f"Launching Task 6 Suites Exp 1..3: {total} NS-3 runs across {MAX_WORKERS} workers...")
    t0 = time.monotonic()

    results_by_suite = defaultdict(list)
    with concurrent.futures.ProcessPoolExecutor(max_workers=MAX_WORKERS) as pool:
        futs = {pool.submit(run_job, t): t for t in tasks}
        done = 0
        for fut in concurrent.futures.as_completed(futs):
            res = fut.result()
            results_by_suite[res["suite"]].append(res)
            done += 1
            if done % 25 == 0 or done == total:
                dt = time.monotonic() - t0
                print(
                    f"  [{done:3d}/{total}] elapsed={dt:.1f}s last={futs[fut]['runTag']} "
                    f"uc={res['unicastGoodputMbps']:.2f} Mbps fail={res['protectedCohortPostFecFail']:.4f}",
                    flush=True,
                )

    print("\nAggregating Exp 1..3 summary CSVs:")
    aggregate_and_write(results_by_suite["exp1a"], ["cca_mode", "d_int"], OUT_DIR / "exp1a_pure_unicast_vs_duty.csv")
    aggregate_and_write(results_by_suite["exp1b"], ["config_label", "policy", "cca_mode", "d_int"], OUT_DIR / "exp1b_closedloop_vs_duty.csv")
    aggregate_and_write(results_by_suite["exp1c"], ["rf_schedule", "d_int"], OUT_DIR / "exp1c_periodic_vs_ctmc.csv")
    aggregate_and_write(results_by_suite["exp2a"], ["archetype", "sizing_label", "policy", "sizing_mode"], OUT_DIR / "exp2a_archetypes_sizing.csv")
    aggregate_and_write(results_by_suite["exp2b"], ["variant_label", "policy", "fb_schema", "fb_period_s", "fb_tcp"], OUT_DIR / "exp2b_mixed_and_feedback_params.csv")
    aggregate_and_write(results_by_suite["exp3a"], ["policy", "outlier_frac"], OUT_DIR / "exp3a_outlier_sweep.csv")
    aggregate_and_write(results_by_suite["exp3b"], ["config_label", "policy", "outlier_frac", "num_ues"], OUT_DIR / "exp3b_nue_m2u_crossover.csv")

    print(f"Exp 1..3 complete in {time.monotonic() - t0:.1f}s!")
    return 0


if __name__ == "__main__":
    sys.exit(main())

