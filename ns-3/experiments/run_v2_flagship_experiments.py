#!/usr/bin/env python3
"""
NS-3 Version 2 Flagship Multi-Seed Experiment Campaign Runner.

Executes Suites Exp 1..5 against `ns3.40-run-journal1-experiment-optimized`
with ProcessPoolExecutor(max_workers=18), streaming per-job scratch cleanup,
atomic per-suite CSV exports to `ns-3/experiments/results_v2/`, and exact
Student-t 95% confidence intervals across all 21 JSON summary metrics.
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
OUT_DIR = ROOT / "ns-3/experiments/results_v2"
SCRATCH_ROOT = Path("/tmp/ns3_v2_runs")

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

        ts_rows = []
        if task.get("read_timeseries", False):
            ts_path = scratch_dir / f"{run_tag}_timeseries.csv"
            if not ts_path.exists():
                raise RuntimeError(f"Missing timeseries CSV for {run_tag}: {ts_path}")
            with open(ts_path, "r", newline="") as f:
                for rec in csv.DictReader(f):
                    ts_rows.append({
                        "epoch_sec": float(rec["epoch_sec"]),
                        "unicast_mbps": float(rec["unicast_mbps"]),
                        "k_ij": float(rec["k_ij"]),
                        "wired_mbps": float(rec["wired_mbps"]),
                        "tcam_rules": float(rec["tcam_rules"]),
                        "post_fec_fail": float(rec["post_fec_fail"]),
                    })

        ap_layers_ts_rows = []
        if task.get("read_ap_layers_ts", False):
            ap_ts_path = scratch_dir / f"{run_tag}_ap_layers_ts.csv"
            if not ap_ts_path.exists():
                raise RuntimeError(f"Missing ap_layers_ts CSV for {run_tag}: {ap_ts_path}")
            with open(ap_ts_path, "r", newline="") as f:
                for rec in csv.DictReader(f):
                    ap_layers_ts_rows.append({
                        "t_sec": float(rec["t_sec"]),
                        "k_ap1": float(rec["k_ap1"]),
                        "k_ap2": float(rec["k_ap2"]),
                    })

        return {
            "suite": suite,
            "table": task["table"],
            "meta": task["meta"],
            "seed": seed,
            "elapsed_sec": round(elapsed, 3),
            "ts_rows": ts_rows,
            "ap_layers_ts_rows": ap_layers_ts_rows,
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


def aggregate_exp5a_timeseries(rows: list, out_csv: Path) -> None:
    ts_metrics = ["unicast_mbps", "k_ij", "wired_mbps", "tcam_rules", "post_fec_fail"]
    grouped = defaultdict(lambda: defaultdict(list))
    for r in rows:
        scheme = r["meta"]["scheme"]
        for trow in r["ts_rows"]:
            t_sec = int(round(trow["epoch_sec"]))
            for m in ts_metrics:
                grouped[(scheme, t_sec)][m].append(float(trow[m]))

    fieldnames = ["scheme", "epoch_sec", "n_runs"]
    for m in ts_metrics:
        fieldnames.extend([f"mean_{m}", f"std_{m}", f"ci95_{m}"])

    out_rows = []
    for (scheme, t_sec) in sorted(grouped.keys()):
        d = grouped[(scheme, t_sec)]
        out_r = {
            "scheme": scheme,
            "epoch_sec": t_sec,
            "n_runs": len(d["unicast_mbps"]),
        }
        for m in ts_metrics:
            mean_v, std_v, ci_v = stats_mean_std_ci(d[m])
            out_r[f"mean_{m}"] = f"{mean_v:.6f}"
            out_r[f"std_{m}"] = f"{std_v:.6f}"
            out_r[f"ci95_{m}"] = f"{ci_v:.6f}"
        out_rows.append(out_r)

    atomic_write_csv(out_csv, fieldnames, out_rows)


def aggregate_exp5c_roam_and_silent_ts(rows: list, out_csv: Path) -> None:
    cols = ["k_ap1", "k_ap2", "k_ij", "wired_mbps", "unicast_mbps"]
    grouped = defaultdict(lambda: defaultdict(list))

    for r in rows:
        scenario = r["meta"]["scenario"]
        scheme = r["meta"]["scheme"]
        ts_by_t = {int(round(tr["epoch_sec"])): tr for tr in r["ts_rows"]}

        if scenario == "roam_handover":
            for arow in r["ap_layers_ts_rows"]:
                t_sec = int(round(arow["t_sec"]))
                grouped[(scenario, scheme, t_sec)]["k_ap1"].append(float(arow["k_ap1"]))
                grouped[(scenario, scheme, t_sec)]["k_ap2"].append(float(arow["k_ap2"]))
                if t_sec in ts_by_t:
                    grouped[(scenario, scheme, t_sec)]["k_ij"].append(float(ts_by_t[t_sec]["k_ij"]))
                    grouped[(scenario, scheme, t_sec)]["wired_mbps"].append(float(ts_by_t[t_sec]["wired_mbps"]))
                    grouped[(scenario, scheme, t_sec)]["unicast_mbps"].append(float(ts_by_t[t_sec]["unicast_mbps"]))
        else:
            for trow in r["ts_rows"]:
                t_sec = int(round(trow["epoch_sec"]))
                grouped[(scenario, scheme, t_sec)]["k_ij"].append(float(trow["k_ij"]))
                grouped[(scenario, scheme, t_sec)]["wired_mbps"].append(float(trow["wired_mbps"]))
                grouped[(scenario, scheme, t_sec)]["unicast_mbps"].append(float(trow["unicast_mbps"]))

    fieldnames = ["scenario", "scheme", "t_sec", "n_runs"]
    for c in cols:
        fieldnames.extend([f"mean_{c}", f"std_{c}", f"ci95_{c}"])

    out_rows = []
    for (scenario, scheme, t_sec) in sorted(grouped.keys()):
        d = grouped[(scenario, scheme, t_sec)]
        n_runs = max((len(d[c]) for c in cols), default=0)
        out_r = {
            "scenario": scenario,
            "scheme": scheme,
            "t_sec": t_sec,
            "n_runs": n_runs,
        }
        for c in cols:
            if d[c]:
                mean_v, std_v, ci_v = stats_mean_std_ci(d[c])
                out_r[f"mean_{c}"] = f"{mean_v:.6f}"
                out_r[f"std_{c}"] = f"{std_v:.6f}"
                out_r[f"ci95_{c}"] = f"{ci_v:.6f}"
            else:
                out_r[f"mean_{c}"] = ""
                out_r[f"std_{c}"] = ""
                out_r[f"ci95_{c}"] = ""
        out_rows.append(out_r)

    atomic_write_csv(out_csv, fieldnames, out_rows)


def build_exp1_tasks() -> list:
    tasks = []
    seeds = SEEDS  # n=5
    common_exp1 = {
        "--channelProfile": "controlled_clean",
        "--topo": "T1",
        "--numFlows": "1",
        "--numUes": "12",
        "--gamma": "0.95",
        "--simSec": "28",
        "--warmupSec": "6",
    }
    n1_flags = {
        "--policy": "nonsdn_n1_static",
        "--rStatic": "24",
        "--enableWmmMac": "true",
        "--ipDscp": "32",
    }

    idx = 0
    # 1A: CTMC sweep
    for d in [0.0, 0.15, 0.30, 0.45, 0.60]:
        for cca in [True, False]:
            for scheme_lbl, scheme_flags in [("CG_QC", BASE_V2_FLAGS), ("NonSDN_N1_Static40", n1_flags)]:
                for seed in seeds:
                    idx += 1
                    cca_str = "true" if cca else "false"
                    args = merge_flags(
                        common_exp1,
                        scheme_flags,
                        {
                            "--rfSchedule": "ctmc",
                            "--dInt": f"{d:.2f}",
                            "--ccaMode": cca_str,
                        },
                    )
                    tasks.append({
                        "suite": "exp1",
                        "table": "exp1a",
                        "idx": idx,
                        "seed": seed,
                        "runTag": f"v2_1a_ctmc_{scheme_lbl}_d{int(round(d*100)):02d}_c{int(cca)}_s{seed}",
                        "meta": {
                            "rf_mode": "ctmc",
                            "d_int": f"{d:.2f}",
                            "cca_mode": int(cca),
                            "obss_rate": "none",
                            "scheme": scheme_lbl,
                        },
                        "args": args,
                    })

    # 1A: OBSS sweep
    for rate in ["4Mbps", "10Mbps", "18Mbps", "28Mbps", "40Mbps"]:
        for scheme_lbl, scheme_flags in [("CG_QC", BASE_V2_FLAGS), ("NonSDN_N1_Static40", n1_flags)]:
            for seed in seeds:
                idx += 1
                args = merge_flags(
                    common_exp1,
                    scheme_flags,
                    {
                        "--rfSchedule": "obss",
                        "--numObssPairs": "2",
                        "--obssUsePareto": "true",
                        "--dInt": "0.25",
                        "--obssOfferedRate": rate,
                    },
                )
                tasks.append({
                    "suite": "exp1",
                    "table": "exp1a",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_1a_obss_{scheme_lbl}_{rate}_s{seed}",
                    "meta": {
                        "rf_mode": "obss",
                        "d_int": "0.25",
                        "cca_mode": 1,
                        "obss_rate": rate,
                        "scheme": scheme_lbl,
                    },
                    "args": args,
                })

    # 1B: Pacing, WMM AC_VI vs AC_BE, and Static MCS
    e1b_configs = [
        ("Pacing_Causal_WMM_VI", {"--causalPacing": "true", "--ipDscp": "32", "--mcDataMode": "HtMcs2"}),
        ("Pacing_FrontLoaded_WMM_VI", {"--causalPacing": "false", "--ipDscp": "32", "--mcDataMode": "HtMcs2"}),
        ("Pacing_Causal_WMM_BE", {"--causalPacing": "true", "--ipDscp": "0", "--mcDataMode": "HtMcs2"}),
        ("StaticMCS_6Mbps", {"--causalPacing": "true", "--ipDscp": "32", "--mcDataMode": "OfdmRate6Mbps"}),
        ("StaticMCS_12Mbps", {"--causalPacing": "true", "--ipDscp": "32", "--mcDataMode": "OfdmRate12Mbps"}),
        ("StaticMCS_19p5Mbps_HtMcs2", {"--causalPacing": "true", "--ipDscp": "32", "--mcDataMode": "HtMcs2"}),
        ("StaticMCS_26Mbps_HtMcs3", {"--causalPacing": "true", "--ipDscp": "32", "--mcDataMode": "HtMcs3"}),
    ]
    for cfg_name, cfg_over in e1b_configs:
        for seed in seeds:
            idx += 1
            args = merge_flags(
                common_exp1,
                BASE_V2_FLAGS,
                {
                    "--rfSchedule": "obss",
                    "--numObssPairs": "2",
                    "--obssOfferedRate": "16Mbps",
                    "--dInt": "0.25",
                    "--enableCoHostedUnicast": "true",
                    "--numCoHostedTcpClients": "4",
                },
                cfg_over,
            )
            tasks.append({
                "suite": "exp1",
                "table": "exp1b",
                "idx": idx,
                "seed": seed,
                "runTag": f"v2_1b_{cfg_name}_s{seed}",
                "meta": {"config_name": cfg_name},
                "args": args,
            })

    return tasks


def build_exp2_tasks() -> list:
    tasks = []
    idx = 0

    # 2A: Archetypes x Codec / Sizing schemes (n=5)
    seeds_2a = SEEDS
    common_2a = {
        "--channelProfile": "enterprise_3d",
        "--outlierFrac": "0.0",
        "--cellRadius": "24",
        "--gamma": "0.90",
        "--topo": "T1",
        "--numFlows": "1",
        "--numUes": "20",
        "--rfSchedule": "obss",
        "--numObssPairs": "2",
        "--obssOfferedRate": "14Mbps",
        "--dInt": "0.25",
        "--simSec": "28",
        "--warmupSec": "6",
    }
    schemes_2a = [
        ("CG_QC_RFC6330", merge_flags_dict(BASE_V2_FLAGS, {"--codecMode": "rfc6330", "--sizingMode": "exact_binomial"})),
        ("CG_QC_GF256_Cauchy", merge_flags_dict(BASE_V2_FLAGS, {"--codecMode": "gf256", "--sizingMode": "exact_binomial"})),
        ("PolicyA_Chernoff", {"--policy": "policy_a", "--codecMode": "rfc6330", "--sizingMode": "chernoff", "--enableWmmMac": "true", "--ipDscp": "32"}),
        ("OpenLoop_LegacyMean", {"--policy": "open_loop", "--codecMode": "rfc6330", "--sizingMode": "legacy_mean", "--enableWmmMac": "true", "--ipDscp": "32"}),
    ]
    for arch in [1, 2, 3, 4]:
        for scheme_lbl, scheme_dict in schemes_2a:
            for seed in seeds_2a:
                idx += 1
                args = merge_flags(common_2a, scheme_dict, {"--archetype": str(arch)})
                tasks.append({
                    "suite": "exp2",
                    "table": "exp2a",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_2a_A{arch}_{scheme_lbl}_s{seed}",
                    "meta": {"archetype": arch, "scheme": scheme_lbl},
                    "args": args,
                })

    # 2B: Feedback Protocols x UE Population (n=5)
    seeds_2b = SEEDS
    common_2b = {
        "--channelProfile": "enterprise_3d",
        "--outlierFrac": "0.0",
        "--cellRadius": "24",
        "--gamma": "0.90",
        "--topo": "T1",
        "--numFlows": "1",
        "--archetype": "4",
        "--rfSchedule": "ctmc",
        "--dInt": "0.20",
        "--simSec": "28",
        "--warmupSec": "6",
    }
    protocols_2b = [
        ("FB1_TCP_Periodic", {
            "--fbUseTcp": "true", "--eventTriggeredFb": "false", "--fbPeriodSec": "1.0",
            "--softStateLease": "false", "--ewmaHalfLifeSec": "1e9", "--compactHb14B": "false",
        }),
        ("FB2_UDP_Periodic", {
            "--fbUseTcp": "false", "--eventTriggeredFb": "false", "--fbPeriodSec": "1.0",
            "--softStateLease": "false", "--ewmaHalfLifeSec": "1e9", "--compactHb14B": "false",
        }),
        ("FB4_ET_UDP_Unleased_ShortWin", {
            "--fbUseTcp": "false", "--eventTriggeredFb": "true", "--compactHb14B": "false",
            "--softStateLease": "false", "--lookbackSec": "6.0", "--hbMaxSec": "15.0",
        }),
        ("FB5_Proposed_14B_ET_UDP_Lease", {
            "--fbUseTcp": "false", "--eventTriggeredFb": "true", "--compactHb14B": "true",
            "--softStateLease": "true", "--kTargetCap": "30", "--hbMaxSec": "15.0", "--useTcpCtrlSync": "true",
        }),
    ]
    for nue in [10, 30, 60, 100, 150]:
        for proto_lbl, proto_over in protocols_2b:
            for seed in seeds_2b:
                idx += 1
                args = merge_flags(common_2b, BASE_V2_FLAGS, proto_over, {"--numUes": str(nue)})
                tasks.append({
                    "suite": "exp2",
                    "table": "exp2b",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_2b_{proto_lbl}_U{nue}_s{seed}",
                    "meta": {"num_ues": nue, "protocol": proto_lbl},
                    "args": args,
                })

    return tasks


def merge_flags_dict(*flag_dicts: dict) -> dict:
    out = {}
    for d in flag_dicts:
        if d:
            out.update(d)
    return out


def build_exp3_tasks() -> list:
    tasks = []
    idx = 0

    # 3A: SLA Frontier + Wilks + Burst + Harrell-Davis (n=5)
    seeds_3a = SEEDS
    common_3a = {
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
    }
    methods_3a = [
        ("Proposed_Wilks_Burst_HD", {
            "--useWilks": "true", "--useBurstRank": "true", "--useHarrellDavis": "true",
            "--kTargetCap": "14", "--fbSampleProb": "0.40",
        }),
        ("Raw_ECDF_Subsampled", {
            "--useWilks": "false", "--useBurstRank": "false", "--useHarrellDavis": "false",
            "--kTargetCap": "14", "--fbSampleProb": "0.40",
        }),
    ]
    for gamma in [0.85, 0.90, 0.95, 0.99]:
        for meth_lbl, meth_over in methods_3a:
            for seed in seeds_3a:
                idx += 1
                args = merge_flags(common_3a, BASE_V2_FLAGS, meth_over, {"--gamma": f"{gamma:.2f}"})
                tasks.append({
                    "suite": "exp3",
                    "table": "exp3a",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_3a_{meth_lbl}_g{int(round(gamma*100))}_s{seed}",
                    "meta": {"gamma": f"{gamma:.2f}", "method": meth_lbl},
                    "args": args,
                })

    for lbl, r_stat in [("Static_20pct", 12), ("Static_40pct", 24), ("Static_60pct", 36)]:
        for seed in seeds_3a:
            idx += 1
            args = merge_flags(
                common_3a,
                {
                    "--policy": "nonsdn_n1_static",
                    "--rStatic": str(r_stat),
                    "--enableWmmMac": "true",
                    "--ipDscp": "32",
                    "--gamma": "0.90",
                },
            )
            tasks.append({
                "suite": "exp3",
                "table": "exp3a",
                "idx": idx,
                "seed": seed,
                "runTag": f"v2_3a_{lbl}_s{seed}",
                "meta": {"gamma": "0.90", "method": lbl},
                "args": args,
            })

    # 3B: 3D Enterprise Non-SDN Benchmarks N1..N4 vs CG_QC (n=5)
    seeds_3b = SEEDS
    common_3b = {
        "--channelProfile": "enterprise_3d",
        "--outlierFrac": "0.0",
        "--cellRadius": "25",
        "--gamma": "0.90",
        "--topo": "T1",
        "--numFlows": "2",
        "--rfSchedule": "ctmc",
        "--dInt": "0.20",
        "--simSec": "28",
        "--warmupSec": "6",
    }
    systems_3b = [
        ("Proposed_CG_QC", BASE_V2_FLAGS),
        ("NonSDN_N1_Static40", {"--policy": "nonsdn_n1_static", "--rStatic": "24", "--enableWmmMac": "true", "--ipDscp": "32"}),
        ("NonSDN_N2_IGMP_E2E", {"--policy": "nonsdn_n2_e2e_sender", "--enableWmmMac": "true", "--ipDscp": "32", "--epochSec": "2.0", "--lookbackSec": "10.0"}),
        ("NonSDN_N3_SAFEC_IGMP", {"--policy": "nonsdn_n3_safec_igmp", "--enableWmmMac": "true", "--ipDscp": "32"}),
        ("NonSDN_N4_InAP_M2U", {"--policy": "nonsdn_n4_ap_m2u", "--m2uAutoRate": "true", "--enableWmmMac": "true", "--ipDscp": "32"}),
    ]
    for nue in [5, 15, 30, 60, 100]:
        for sys_lbl, sys_dict in systems_3b:
            for seed in seeds_3b:
                idx += 1
                args = merge_flags(common_3b, sys_dict, {"--numUes": str(nue)})
                tasks.append({
                    "suite": "exp3",
                    "table": "exp3b",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_3b_{sys_lbl}_U{nue}_s{seed}",
                    "meta": {"num_ues": nue, "system": sys_lbl},
                    "args": args,
                })

    return tasks


def build_exp4_tasks() -> list:
    tasks = []
    idx = 0
    seeds = SEEDS  # n=5
    common_exp4 = {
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

    # 4A: 2-Floor T2 Sender Mode 0 vs Mode 1 & CG-QC (numFlows = 1,2,4,6,8)
    systems_4a = [
        ("Mode0_BlackBox_CG_QC", merge_flags_dict(BASE_V2_FLAGS, {"--senderMode1": "false", "--rhoUcMinFloor": "0.20"})),
        ("Mode1_Cooperative_CG_QC", merge_flags_dict(BASE_V2_FLAGS, {"--senderMode1": "true", "--senderMode1Headroom": "2", "--rhoUcMinFloor": "0.20"})),
        ("Uncapped_PolicyA", {
            "--policy": "policy_a", "--useV2Conformal": "false", "--senderMode1": "false",
            "--enableWmmMac": "true", "--ipDscp": "32", "--causalPacing": "true",
            "--enableManagementLinks": "true", "--useTcpCtrlSync": "true",
            "--epochSec": "2.0", "--lookbackSec": "10.0",
        }),
        ("SDN_EdgeOnly", {"--policy": "sdn_edge_only", "--enableWmmMac": "true", "--ipDscp": "32", "--epochSec": "2.0", "--lookbackSec": "10.0"}),
        ("NonSDN_N1_Static40", {"--policy": "nonsdn_n1_static", "--rStatic": "13", "--enableWmmMac": "true", "--ipDscp": "32"}),
        ("NonSDN_N2_IGMP_E2E", {"--policy": "nonsdn_n2_e2e_sender", "--enableWmmMac": "true", "--ipDscp": "32", "--epochSec": "2.0", "--lookbackSec": "10.0"}),
    ]
    for nf in [1, 2, 4, 6, 8]:
        for sys_lbl, sys_dict in systems_4a:
            for seed in seeds:
                idx += 1
                args = merge_flags(
                    common_exp4,
                    sys_dict,
                    {
                        "--numFlows": str(nf),
                        "--numUes": "32",
                        "--dInt": "0.16",
                        "--rMax": "28",
                        "--rStatic": "13",
                    },
                )
                tasks.append({
                    "suite": "exp4",
                    "table": "exp4a",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_4a_{sys_lbl}_S{nf}_s{seed}",
                    "meta": {"num_flows": nf, "system": sys_lbl},
                    "args": args,
                })

    # 4B: Log-Spaced Layering & TCAM Rule Modes + Churn Hysteresis
    rule_modes_4b = [
        ("Aligned_CIDR_Hyst2", {"--compression": "aligned_cidr", "--downwardHyst": "2"}),
        ("Aligned_CIDR_Hyst0", {"--compression": "aligned_cidr", "--downwardHyst": "0"}),
        ("Unaligned_Dyadic", {"--compression": "unaligned_dyadic", "--downwardHyst": "2"}),
        ("Exact_OF10", {"--compression": "exact_of10", "--downwardHyst": "2"}),
    ]
    for nlay in [8, 16, 32, 64]:
        l_sched = "unit" if nlay == 64 else "log"
        for mode_lbl, mode_over in rule_modes_4b:
            for seed in seeds:
                idx += 1
                args = merge_flags(
                    common_exp4,
                    BASE_V2_FLAGS,
                    mode_over,
                    {
                        "--numFlows": "4",
                        "--dInt": "0.14",
                        "--rMax": "64",
                        "--numUes": "28",
                        "--numLayers": str(nlay),
                        "--layerSchedule": l_sched,
                    },
                )
                tasks.append({
                    "suite": "exp4",
                    "table": "exp4b",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_4b_{mode_lbl}_L{nlay}_s{seed}",
                    "meta": {"num_layers": nlay, "layer_schedule": l_sched, "rule_mode": mode_lbl},
                    "args": args,
                })

    return tasks


def build_exp5_tasks() -> list:
    tasks = []
    idx = 0

    # 5A: Step-down transient timeseries (n=5)
    seeds_5a = SEEDS
    common_5a = {
        "--channelProfile": "controlled_clean",
        "--topo": "T1",
        "--rfSchedule": "step_transient",
        "--stepUpSec": "18",
        "--stepDnSec": "44",
        "--stepLowDuty": "0.04",
        "--dInt": "0.45",
        "--numFlows": "2",
        "--numUes": "20",
        "--epochSec": "2.0",
        "--simSec": "76",
        "--warmupSec": "6",
    }
    schemes_5a = [
        ("v2_CG_QC_FastDecay_EWMA", merge_flags_dict(BASE_V2_FLAGS, {
            "--useV2Conformal": "true", "--holdSec": "4.0", "--decayT90Sec": "8.0",
            "--useSelfScaling": "true", "--ewmaHalfLifeSec": "4.0", "--lookbackSec": "10.0",
        })),
        ("v1_PolicyA_NoDecay_Boxcar30s", {
            "--policy": "policy_a", "--useV2Conformal": "false", "--ewmaHalfLifeSec": "1e9",
            "--lookbackSec": "30.0", "--eventTriggeredFb": "false", "--fbPeriodSec": "1.0",
            "--enableWmmMac": "true", "--ipDscp": "32",
        }),
        ("Unguarded_AggressiveDecay", merge_flags_dict(BASE_V2_FLAGS, {
            "--policy": "policy_a", "--useV2Conformal": "true", "--holdSec": "0.0",
            "--decayT90Sec": "2.0", "--useSelfScaling": "false",
            "--ewmaHalfLifeSec": "2.0", "--lookbackSec": "6.0",
        })),
    ]
    for sch_lbl, sch_dict in schemes_5a:
        for seed in seeds_5a:
            idx += 1
            args = merge_flags(common_5a, sch_dict)
            tasks.append({
                "suite": "exp5",
                "table": "exp5a",
                "idx": idx,
                "seed": seed,
                "runTag": f"v2_5a_{sch_lbl}_s{seed}",
                "meta": {"scheme": sch_lbl},
                "args": args,
                "read_timeseries": True,
            })

    # 5B: 3D Gauss-Markov & Roaming Mobility (n=5)
    seeds_5bc = SEEDS
    common_5b = {
        "--topo": "T2",
        "--channelProfile": "enterprise_3d",
        "--enable3dTwoFloorT2": "true",
        "--ap2Ch100": "true",
        "--multiChannelRf": "true",
        "--outlierFrac": "0.0",
        "--cellRadius": "18",
        "--gamma": "0.90",
        "--numFlows": "2",
        "--numUes": "32",
        "--dInt": "0.18",
        "--kPkt": "18",
        "--rMax": "28",
        "--rStatic": "13",
        "--simSec": "28",
        "--warmupSec": "6",
    }
    policies_5b = [
        ("CG_QC", BASE_V2_FLAGS),
        ("NonSDN_N1_Static40", {"--policy": "nonsdn_n1_static", "--rStatic": "13", "--enableWmmMac": "true", "--ipDscp": "32"}),
        ("NonSDN_N2_IGMP_E2E", {"--policy": "nonsdn_n2_e2e_sender", "--enableWmmMac": "true", "--ipDscp": "32", "--epochSec": "2.0", "--lookbackSec": "10.0"}),
    ]
    for mob in ["M1_static", "M2_walk", "M3_roam", "M4_mixed"]:
        for pol_lbl, pol_dict in policies_5b:
            for seed in seeds_5bc:
                idx += 1
                args = merge_flags(common_5b, pol_dict, {"--mobility": mob})
                tasks.append({
                    "suite": "exp5",
                    "table": "exp5b",
                    "idx": idx,
                    "seed": seed,
                    "runTag": f"v2_5b_{mob}_{pol_lbl}_s{seed}",
                    "meta": {"mobility": mob, "policy": pol_lbl},
                    "args": args,
                })

    # 5C-1: Roam Handover Timeseries (n=5)
    for seed in seeds_5bc:
        idx += 1
        args = merge_flags(
            BASE_V2_FLAGS,
            {
                "--roamHandoverDemo": "true",
                "--mobility": "M3_roam",
                "--channelProfile": "controlled_clean",
                "--dInt": "0.30",
                "--numFlows": "1",
                "--numUes": "10",
                "--epochSec": "2.0",
                "--simSec": "56",
                "--warmupSec": "4",
            },
        )
        tasks.append({
            "suite": "exp5",
            "table": "exp5c",
            "idx": idx,
            "seed": seed,
            "runTag": f"v2_5c_roam_s{seed}",
            "meta": {"scenario": "roam_handover", "scheme": "CG_QC"},
            "args": args,
            "read_timeseries": True,
            "read_ap_layers_ts": True,
        })

    # 5C-2: Silent Departure Soft-State Lease Pruning vs RFC 4541 IGMP 260s (n=5)
    common_5c_silent = {
        "--topo": "T2",
        "--channelProfile": "controlled_clean",
        "--numFlows": "2",
        "--numUes": "1",
        "--dInt": "0.15",
        "--silentStopUeSec": "14.0",
        "--lookbackSec": "10.0",
        "--epochSec": "2.0",
        "--simSec": "56",
        "--warmupSec": "4",
    }
    silent_schemes = [
        ("Proposed_SoftStateLease", merge_flags_dict(BASE_V2_FLAGS, {
            "--enableSilentLeasePruning": "true",
            "--senderMode1": "true",
            "--hbMaxSec": "6.0",
        })),
        ("NonSDN_N2_IGMP_RFC4541", {
            "--policy": "nonsdn_n2_e2e_sender",
            "--igmpGroupTimeoutSec": "260.0",
            "--enableWmmMac": "true",
            "--ipDscp": "32",
            "--epochSec": "2.0",
            "--lookbackSec": "10.0",
        }),
    ]
    for sch_lbl, sch_dict in silent_schemes:
        for seed in seeds_5bc:
            idx += 1
            args = merge_flags(common_5c_silent, sch_dict)
            tasks.append({
                "suite": "exp5",
                "table": "exp5c",
                "idx": idx,
                "seed": seed,
                "runTag": f"v2_5c_silent_{sch_lbl}_s{seed}",
                "meta": {"scenario": "silent_departure", "scheme": sch_lbl},
                "args": args,
                "read_timeseries": True,
            })

    return tasks


SUITE_BUILDERS = {
    "exp1": build_exp1_tasks,
    "exp2": build_exp2_tasks,
    "exp3": build_exp3_tasks,
    "exp4": build_exp4_tasks,
    "exp5": build_exp5_tasks,
    "exp5b": lambda: [t for t in build_exp5_tasks() if t["table"] == "exp5b"],
}


def write_suite_csvs(suite_name: str, suite_results: list) -> None:
    by_table = defaultdict(list)
    for r in suite_results:
        by_table[r["table"]].append(r)

    if suite_name == "exp1":
        aggregate_summary_table(
            by_table["exp1a"],
            ["rf_mode", "d_int", "cca_mode", "obss_rate", "scheme"],
            OUT_DIR / "exp_v2_1a_obss_vs_ctmc.csv",
        )
        aggregate_summary_table(
            by_table["exp1b"],
            ["config_name"],
            OUT_DIR / "exp_v2_1b_pacing_wmm_mcs.csv",
        )
    elif suite_name == "exp2":
        aggregate_summary_table(
            by_table["exp2a"],
            ["archetype", "scheme"],
            OUT_DIR / "exp_v2_2a_archetypes_gf256.csv",
        )
        aggregate_summary_table(
            by_table["exp2b"],
            ["num_ues", "protocol"],
            OUT_DIR / "exp_v2_2b_feedback_protocols.csv",
        )
    elif suite_name == "exp3":
        aggregate_summary_table(
            by_table["exp3a"],
            ["gamma", "method"],
            OUT_DIR / "exp_v2_3a_sla_frontier_wilks.csv",
        )
        aggregate_summary_table(
            by_table["exp3b"],
            ["num_ues", "system"],
            OUT_DIR / "exp_v2_3b_3d_nonsdn_benchmarks.csv",
        )
    elif suite_name == "exp4":
        aggregate_summary_table(
            by_table["exp4a"],
            ["num_flows", "system"],
            OUT_DIR / "exp_v2_4a_twofloor_sender_modes_cgqc.csv",
        )
        aggregate_summary_table(
            by_table["exp4b"],
            ["num_layers", "layer_schedule", "rule_mode"],
            OUT_DIR / "exp_v2_4b_loglayers_tcam_churn.csv",
        )
    elif suite_name == "exp5":
        aggregate_exp5a_timeseries(
            by_table["exp5a"],
            OUT_DIR / "exp_v2_5a_stepdown_transient_ts.csv",
        )
        aggregate_summary_table(
            by_table["exp5b"],
            ["mobility", "policy"],
            OUT_DIR / "exp_v2_5b_3d_gaussmarkov_mobility.csv",
        )
        aggregate_exp5c_roam_and_silent_ts(
            by_table["exp5c"],
            OUT_DIR / "exp_v2_5c_roam_and_silent_prune_ts.csv",
        )
    elif suite_name == "exp5b":
        aggregate_summary_table(
            by_table["exp5b"],
            ["mobility", "policy"],
            OUT_DIR / "exp_v2_5b_3d_gaussmarkov_mobility.csv",
        )


def main() -> int:
    parser = argparse.ArgumentParser(description="Run NS-3 Version 2 Flagship Multi-Seed Experiments")
    parser.add_argument(
        "--suite",
        choices=["all", "exp1", "exp2", "exp3", "exp4", "exp5", "exp5b"],
        default="all",
        help="Suite to execute (default: all)",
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
        help="Print job count per suite and exit 0 without running NS-3",
    )
    args = parser.parse_args()

    selected_suites = ["exp1", "exp2", "exp3", "exp4", "exp5"] if args.suite == "all" else [args.suite]
    suite_tasks = {s: SUITE_BUILDERS[s]() for s in selected_suites}
    total_jobs = sum(len(v) for v in suite_tasks.values())

    if args.dryRun:
        print("Dry Run — Job Counts per Suite:")
        for s in selected_suites:
            by_tbl = defaultdict(int)
            for t in suite_tasks[s]:
                by_tbl[t["table"]] += 1
            tbl_str = ", ".join(f"{k}={v}" for k, v in sorted(by_tbl.items()))
            print(f"  {s}: {len(suite_tasks[s])} jobs ({tbl_str})")
        print(f"  TOTAL: {total_jobs} jobs (workers={args.workers})")
        return 0

    if not BIN.exists():
        print(f"ERROR: Optimized NS-3 binary not found: {BIN}", file=sys.stderr)
        return 1

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    SCRATCH_ROOT.mkdir(parents=True, exist_ok=True)

    print(
        f"Launching NS-3 v2 Campaign: suites={selected_suites}, total_jobs={total_jobs}, workers={args.workers}",
        flush=True,
    )
    campaign_t0 = time.monotonic()

    with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as pool:
        for s in selected_suites:
            tasks = suite_tasks[s]
            s_t0 = time.monotonic()
            print(f"\n=== Running Suite {s} ({len(tasks)} jobs) ===", flush=True)
            futs = {pool.submit(run_job, t): t for t in tasks}
            suite_results = []
            done = 0
            for fut in concurrent.futures.as_completed(futs):
                res = fut.result()
                suite_results.append(res)
                done += 1
                if done % 25 == 0 or done == len(tasks):
                    dt = time.monotonic() - s_t0
                    print(
                        f"  [{s} {done:3d}/{len(tasks)}] elapsed={dt:.1f}s "
                        f"last={futs[fut]['runTag']} uc={res['unicastGoodputMbps']:.2f} "
                        f"k={res['meanSelectedFecLayers']:.2f} "
                        f"postFail={res['protectedCohortPostFecFail']:.4f}",
                        flush=True,
                    )

            print(f"Exporting CSVs for Suite {s}:", flush=True)
            write_suite_csvs(s, suite_results)
            print(f"=== Suite {s} completed in {time.monotonic() - s_t0:.1f}s ===", flush=True)

    print(f"\nAll selected suites complete in {time.monotonic() - campaign_t0:.1f}s!", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
