#!/usr/bin/env python3
"""
Task 6 Milestone 1: Parallel Multi-Seed NS-3 Experiment Suite
1, 2, 3, 4 Reference Video Streams (1.50 Mbps) vs Allocated FEC Percentage (0%..40%)
Zero-Calibration (C_cal = 0) Comparison against Task 3 MATLAB Reference Curves.
"""

import concurrent.futures
import csv
import json
import math
import os
import statistics
import subprocess
import sys
import time
from collections import defaultdict
from pathlib import Path

ROOT = Path("/home/mr14aco/SDN_WiFi_Multicast_FEC")
BIN = ROOT / "ns-3/ns-3.40/build/contrib/sdn-multicast-fec/examples/ns3.40-run-journal1-experiment-default"
MATLAB_REF_CSV = ROOT / "matlab/results/ref_thesis_1to4_video_streams.csv"
OUT_DIR = ROOT / "ns-3/experiments/results"
SCRATCH_DIR = Path("/tmp/ns3_m1_runs")

SEED = 12345
RUNS = [1, 2, 3, 4, 5]
STREAMS = [1, 2, 3, 4]
FEC_PCTS = [0, 5, 10, 15, 20, 25, 30, 35, 40]
MAX_WORKERS = 16

# Two-sided 95% Student-t critical value for df = n - 1 = 4 (exact: 2.7764451051977987)
T_CRIT_DF4 = 2.7764451051977987


def r_alloc_direct(fec_pct: int, k_pkt: int = 29, g_sym: int = 7, delta_sym_extra: int = 2, r_max: int = 80) -> int:
    """Exact replica of legacy_mean_rate_sizing in matlab/raptorq_block_sizing.m."""
    k_sym = g_sym * k_pkt
    n_sym_req = math.ceil((k_sym + delta_sym_extra) / (1.0 - fec_pct / 100.0))
    n_pkt_req = math.ceil(n_sym_req / float(g_sym))
    return max(0, min(r_max, n_pkt_req - k_pkt))


def run_one_job(task: dict) -> dict:
    run_tag = task["runTag"]
    out_dir = SCRATCH_DIR / run_tag
    out_dir.mkdir(parents=True, exist_ok=True)

    cmd = [
        str(BIN),
        "--topo=T1",
        "--policy=policy_a",
        "--ucMcs=HtMcs7",
        "--ampduB=11",
        "--rtsCts=true",
        "--mcMacMode=ModeA",
        "--dInt=0.0",
        "--rfSchedule=clean",
        "--simSec=22.0",
        "--warmupSec=2.0",
        f"--seed={SEED}",
        f"--run={task['run']}",
        f"--outDir={out_dir}",
        f"--runTag={run_tag}",
    ]

    if task["streams"] == 0:
        cmd.append("--zeroFlows=true")
    else:
        cmd.extend([
            f"--numFlows={task['streams']}",
            "--kPkt=29",
            "--gSrc=7",
            "--gFec=7",
            "--symBytes=188",
            "--blockWinMs=200",
            "--rMax=80",
            f"--pinnedLayers={task['r_layers']}",
            "--numUes=50",
            "--outlierFrac=0.0",
            "--mobility=M1_static",
            "--fbPeriodSec=10.0",
            "--fbSchema=consolidated",
            "--fbSampleProb=1.0",
        ])

    t0 = time.monotonic()
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    elapsed = time.monotonic() - t0
    if proc.returncode != 0:
        raise RuntimeError(
            f"NS-3 failed for {run_tag} (rc={proc.returncode}):\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )

    json_line = None
    for line in proc.stdout.splitlines():
        line_s = line.strip()
        if line_s.startswith("{") and line_s.endswith("}"):
            json_line = json.loads(line_s)
    if json_line is None:
        raise RuntimeError(f"Missing JSON summary for {run_tag}:\n{proc.stdout}")

    if task["streams"] > 0:
        meas_layers = float(json_line["meanSelectedFecLayers"])
        if abs(meas_layers - float(task["r_layers"])) > 1e-4:
            raise AssertionError(
                f"Layer pin mismatch on {run_tag}: expected {task['r_layers']}, got {meas_layers}"
            )

    return {
        "streams": task["streams"],
        "fec_pct": task["fec_pct"],
        "r_layers": task["r_layers"],
        "run": task["run"],
        "seed": SEED,
        "elapsed_sec": round(elapsed, 3),
        **json_line,
    }


def load_matlab_reference() -> dict:
    ref = {}
    with open(MATLAB_REF_CSV, "r", newline="") as f:
        reader = csv.DictReader(f)
        for row in reader:
            pct = int(round(float(row["Allocated_FEC_Pct"])))
            ref[pct] = {
                1: (float(row["Avail_Unicast_1Stream_Mbps"]), float(row["Gain_vs_40Pct_1Stream_Mbps"])),
                2: (float(row["Avail_Unicast_2Streams_Mbps"]), float(row["Gain_vs_40Pct_2Streams_Mbps"])),
                3: (float(row["Avail_Unicast_3Streams_Mbps"]), float(row["Gain_vs_40Pct_3Streams_Mbps"])),
                4: (float(row["Avail_Unicast_4Streams_Mbps"]), float(row["Gain_vs_40Pct_4Streams_Mbps"])),
            }
    return ref


def mean_sd_ci95(vals: list) -> tuple:
    n = len(vals)
    m = statistics.mean(vals)
    sd = statistics.stdev(vals) if n > 1 else 0.0
    ci = T_CRIT_DF4 * (sd / math.sqrt(n)) if n == 5 else (1.96 * sd / math.sqrt(max(1, n)))
    return m, sd, ci


def main() -> int:
    if not BIN.exists():
        print(f"ERROR: NS-3 binary not found: {BIN}", file=sys.stderr)
        return 1
    if not MATLAB_REF_CSV.exists():
        print(f"ERROR: MATLAB reference CSV not found: {MATLAB_REF_CSV}", file=sys.stderr)
        return 1

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    SCRATCH_DIR.mkdir(parents=True, exist_ok=True)

    tasks = []
    # 0-stream ceiling runs
    for r in RUNS:
        tasks.append({
            "streams": 0,
            "fec_pct": 0,
            "r_layers": 0,
            "run": r,
            "runTag": f"m1_S0_run{r}",
        })
    # 1..4 streams x 0..40% FEC
    for s in STREAMS:
        for pct in FEC_PCTS:
            rl = r_alloc_direct(pct)
            for r in RUNS:
                tasks.append({
                    "streams": s,
                    "fec_pct": pct,
                    "r_layers": rl,
                    "run": r,
                    "runTag": f"m1_S{s}_L{pct:02d}_r{rl}_run{r}",
                })

    total = len(tasks)
    print(f"Launching {total} NS-3 runs across {MAX_WORKERS} worker processes (simSec=22s, warmup=2s)...")
    t_start = time.monotonic()
    results = []

    with concurrent.futures.ProcessPoolExecutor(max_workers=MAX_WORKERS) as pool:
        future_map = {pool.submit(run_one_job, t): t for t in tasks}
        done_cnt = 0
        for fut in concurrent.futures.as_completed(future_map):
            res = fut.result()
            results.append(res)
            done_cnt += 1
            if done_cnt % 20 == 0 or done_cnt == total:
                dt = time.monotonic() - t_start
                print(f"  [{done_cnt:3d}/{total}] elapsed={dt:.1f}s last={future_map[fut]['runTag']} "
                      f"uc={res['unicastGoodputMbps']:.3f} Mbps")

    results.sort(key=lambda x: (x["streams"], x["fec_pct"], x["run"]))

    # Save raw runs CSV
    raw_csv = OUT_DIR / "milestone1_video_1to4_raw_runs.csv"
    raw_fields = [
        "streams", "fec_pct", "r_layers", "seed", "run", "simMeasuredDurationSec",
        "unicastGoodputMbps", "protectedCohortPreFecLoss", "protectedCohortPostFecFail",
        "allCohortPostFecFail", "meanSelectedFecLayers", "totalWiredCoreMbps",
        "meanCoreSwitchTcamRules", "feedbackDeliveryRatio", "rhoCcaBusy",
        "rhoTxMulticastAndAdmin", "rhoIdle", "elapsed_sec",
    ]
    with open(raw_csv, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=raw_fields)
        w.writeheader()
        for row in results:
            w.writerow({k: row[k] for k in raw_fields})

    # Separate 0-stream ceiling
    zero_rows = [r for r in results if r["streams"] == 0]
    z_vals = [float(r["unicastGoodputMbps"]) for r in zero_rows]
    z_mean, z_sd, z_ci = mean_sd_ci95(z_vals)
    zero_csv = OUT_DIR / "milestone1_0stream_ceiling.csv"
    with open(zero_csv, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow([
            "n_runs", "ns3_0stream_mean_mbps", "ns3_0stream_sd_mbps", "ns3_0stream_ci95_mbps",
            "matlab_0stream_mbps", "thesis_table5_mbps", "abs_err_vs_matlab_mbps", "rel_err_vs_matlab_pct",
        ])
        matlab_0 = 54.3612
        thesis_0 = 54.66
        w.writerow([
            len(z_vals), f"{z_mean:.6f}", f"{z_sd:.6f}", f"{z_ci:.6f}",
            f"{matlab_0:.6f}", f"{thesis_0:.2f}", f"{abs(z_mean - matlab_0):.6f}",
            f"{100.0 * abs(z_mean - matlab_0) / matlab_0:.4f}",
        ])

    # Load MATLAB reference & aggregate S=1..4 x L=0..40
    matlab_ref = load_matlab_reference()
    by_sl = defaultdict(dict)
    for row in results:
        if row["streams"] > 0:
            by_sl[(row["streams"], row["fec_pct"])][row["run"]] = row

    comp_csv = OUT_DIR / "milestone1_video_1to4_ns3_vs_matlab.csv"
    comp_fields = [
        "streams", "fec_pct", "r_layers", "n_runs",
        "ns3_avail_mean_mbps", "ns3_avail_sd_mbps", "ns3_avail_ci95_mbps",
        "matlab_avail_mbps", "avail_abs_err_mbps", "avail_rel_err_pct",
        "ns3_gain_mean_mbps", "ns3_gain_sd_mbps", "ns3_gain_ci95_mbps",
        "matlab_gain_mbps", "gain_abs_err_mbps",
        "ns3_prot_prefec_loss_mean", "ns3_prot_postfec_fail_mean",
        "ns3_fb_delivery_mean", "ns3_core_tcam_rules_mean", "ns3_rho_mc_admin_mean",
    ]

    sq_errs_avail = []
    pct_errs_avail = []
    sq_errs_gain = []
    rows_out = []

    for s in STREAMS:
        base_40_by_run = {r: float(by_sl[(s, 40)][r]["unicastGoodputMbps"]) for r in RUNS}
        for pct in FEC_PCTS:
            rl = r_alloc_direct(pct)
            run_map = by_sl[(s, pct)]
            avail_vals = [float(run_map[r]["unicastGoodputMbps"]) for r in RUNS]
            gain_vals = [float(run_map[r]["unicastGoodputMbps"]) - base_40_by_run[r] for r in RUNS]

            av_m, av_sd, av_ci = mean_sd_ci95(avail_vals)
            gn_m, gn_sd, gn_ci = mean_sd_ci95(gain_vals)
            mat_av, mat_gn = matlab_ref[pct][s]
            av_abs = abs(av_m - mat_av)
            av_rel = 100.0 * av_abs / mat_av
            gn_abs = abs(gn_m - mat_gn)

            sq_errs_avail.append((av_m - mat_av) ** 2)
            pct_errs_avail.append(av_rel)
            sq_errs_gain.append((gn_m - mat_gn) ** 2)

            rows_out.append({
                "streams": s,
                "fec_pct": pct,
                "r_layers": rl,
                "n_runs": len(RUNS),
                "ns3_avail_mean_mbps": f"{av_m:.6f}",
                "ns3_avail_sd_mbps": f"{av_sd:.6f}",
                "ns3_avail_ci95_mbps": f"{av_ci:.6f}",
                "matlab_avail_mbps": f"{mat_av:.6f}",
                "avail_abs_err_mbps": f"{av_abs:.6f}",
                "avail_rel_err_pct": f"{av_rel:.4f}",
                "ns3_gain_mean_mbps": f"{gn_m:.6f}",
                "ns3_gain_sd_mbps": f"{gn_sd:.6f}",
                "ns3_gain_ci95_mbps": f"{gn_ci:.6f}",
                "matlab_gain_mbps": f"{mat_gn:.6f}",
                "gain_abs_err_mbps": f"{gn_abs:.6f}",
                "ns3_prot_prefec_loss_mean": f"{statistics.mean([float(run_map[r]['protectedCohortPreFecLoss']) for r in RUNS]):.6f}",
                "ns3_prot_postfec_fail_mean": f"{statistics.mean([float(run_map[r]['protectedCohortPostFecFail']) for r in RUNS]):.6f}",
                "ns3_fb_delivery_mean": f"{statistics.mean([float(run_map[r]['feedbackDeliveryRatio']) for r in RUNS]):.6f}",
                "ns3_core_tcam_rules_mean": f"{statistics.mean([float(run_map[r]['meanCoreSwitchTcamRules']) for r in RUNS]):.3f}",
                "ns3_rho_mc_admin_mean": f"{statistics.mean([float(run_map[r]['rhoTxMulticastAndAdmin']) for r in RUNS]):.6f}",
            })

    with open(comp_csv, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=comp_fields)
        w.writeheader()
        w.writerows(rows_out)

    rmse_avail = math.sqrt(statistics.mean(sq_errs_avail))
    mape_avail = statistics.mean(pct_errs_avail)
    max_pct_avail = max(pct_errs_avail)
    rmse_gain = math.sqrt(statistics.mean(sq_errs_gain))

    print("\n================ MILESTONE 1 SUMMARY ================")
    print(f"Total runtime: {time.monotonic() - t_start:.1f}s ({total} runs)")
    print(f"0-Stream Unicast Ceiling: NS-3 = {z_mean:.3f} +/- {z_ci:.3f} Mbps | MATLAB = 54.361 Mbps")
    print(f"36-Point Avail Unicast Match: RMSE = {rmse_avail:.3f} Mbps | MAPE = {mape_avail:.2f}% | MaxRelErr = {max_pct_avail:.2f}%")
    print(f"36-Point Gain vs 40% Match : RMSE = {rmse_gain:.3f} Mbps")
    print(f"Saved:\n  {raw_csv}\n  {comp_csv}\n  {zero_csv}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

