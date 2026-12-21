#!/usr/bin/env python3
"""
Parallel NS-3 v4 15-minute flagship campaign runner and wave aggregator.

Calls the compiled run-v4-experiment binary directly (never via ./ns3 run),
manages atomic .tmp -> .csv checkpointing with resume-skip, validates finite CSV
outputs, supports --preflight-60s runtime profiling, and aggregates Student-t
95% CI summary and timeseries wave CSVs across exp_v4_1..exp_v4_5.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import csv
import json
import math
import os
import resource
import signal
import subprocess
import sys
import threading
import time
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Set, Tuple

REPO_ROOT = Path("/home/mr14aco/SDN_WiFi_Multicast_FEC")
NS3_ROOT = REPO_ROOT / "ns-3" / "ns-3.40"
EXAMPLES_BUILD_DIR = NS3_ROOT / "build" / "contrib" / "sdn-multicast-fec" / "examples"
NS3_LIB_DIR = NS3_ROOT / "build" / "lib"
DEFAULT_TIMELINES_DIR = REPO_ROOT / "scenarios_v4" / "timelines"
DEFAULT_RESULTS_DIR = REPO_ROOT / "ns-3" / "experiments" / "results_v4"

ALL_EXPS = ["exp_v4_1", "exp_v4_2", "exp_v4_3", "exp_v4_4", "exp_v4_5"]

ALL_ARCHS = [
    "bx_sdn_vnf",
    "bx_sdn_cooperative",
    "edge_only_sdn_drop",
    "unprotected_multicast",
    "oracle_static_fec",
    "airtime_matched_static_fec",
    "sender_adaptive_fec",
    "safec_layered_igmp",
    "in_ap_m2u",
    "per_layer_vlan",
    "per_ap_static_vlan",
    "rfc5740_norm",
    "hybrid_unicast_nack",
    "ieee80211aa_gcr_ur",
    "ieee80211aa_gcr_ba",
    "bx_sdn_vnf_aon",
    "bx_sdn_cooperative_rtcpxr",
]

CORE12_ARCHS = [
    "bx_sdn_vnf",
    "bx_sdn_cooperative",
    "edge_only_sdn_drop",
    "unprotected_multicast",
    "oracle_static_fec",
    "sender_adaptive_fec",
    "in_ap_m2u",
    "per_ap_static_vlan",
    "hybrid_unicast_nack",
    "ieee80211aa_gcr_ba",
    "bx_sdn_vnf_aon",
    "bx_sdn_cooperative_rtcpxr",
]

CORE8_ARCHS = [
    "bx_sdn_vnf",
    "bx_sdn_cooperative",
    "edge_only_sdn_drop",
    "unprotected_multicast",
    "oracle_static_fec",
    "sender_adaptive_fec",
    "in_ap_m2u",
    "per_ap_static_vlan",
]

PREFLIGHT_ARCHS = [
    "bx_sdn_vnf",
    "bx_sdn_cooperative",
    "sender_adaptive_fec",
    "in_ap_m2u",
    "per_ap_static_vlan",
    "hybrid_unicast_nack",
    "ieee80211aa_gcr_ba",
]

WAVE_SEEDS: Dict[int, List[int]] = {
    1: [101, 102, 103, 104, 105],
    2: [106, 107, 108, 109, 110],
    3: [111, 112, 113, 114, 115],
}

FULL30_SEEDS: List[int] = list(range(101, 131))

TIER_A: List[str] = list(CORE8_ARCHS)
TIER_B: List[str] = [a for a in CORE12_ARCHS if a not in CORE8_ARCHS]
TIER_C: List[str] = [a for a in ALL_ARCHS if a not in CORE12_ARCHS]
LPT_EXPS: List[str] = ["exp_v4_2", "exp_v4_1", "exp_v4_4", "exp_v4_5", "exp_v4_3"]

# Empirical baseline from validated 60 s preflight (12 workers, 0.6241 sim_s/wall_s)
PREFLIGHT_BASE_THROUGHPUT_12W = 0.6241

STOP_EVENT = threading.Event()
ACTIVE_LOCK = threading.Lock()
ACTIVE_PROCS: Set[subprocess.Popen] = set()
ACTIVE_JOBS: Dict[str, float] = {}


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _handle_stop_signal(signum: int, _frame: object) -> None:
    STOP_EVENT.set()
    with ACTIVE_LOCK:
        procs = list(ACTIVE_PROCS)
    for proc in procs:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        except OSError:
            pass


def install_signal_handlers() -> None:
    signal.signal(signal.SIGINT, _handle_stop_signal)
    signal.signal(signal.SIGTERM, _handle_stop_signal)


def _order_exps_lpt(selected_exps: Sequence[str]) -> List[str]:
    exp_set = set(selected_exps)
    ordered = [e for e in LPT_EXPS if e in exp_set]
    for e in selected_exps:
        if e not in ordered:
            ordered.append(e)
    return ordered


def _order_archs(tier: Sequence[str], selected_set: Set[str]) -> List[str]:
    return [a for a in tier if a in selected_set]


def build_smart_ordered_jobs(
    seeds: Sequence[int],
    selected_exps: Sequence[str],
    selected_archs: Sequence[str],
) -> Tuple[List[Tuple[str, int, str]], Dict[Tuple[str, int, str], str], List[Tuple[str, int]]]:
    """Build figure-first progressive milestone schedule (M1..M9 + optional M_extra)."""
    seed_set = set(seeds)
    arch_set = set(selected_archs)
    exp_order = _order_exps_lpt(selected_exps)

    tier_a = _order_archs(TIER_A, arch_set)
    tier_b = _order_archs(TIER_B, arch_set)
    tier_c = _order_archs(TIER_C, arch_set)
    known_arch_set = set(tier_a) | set(tier_b) | set(tier_c)
    tier_other = [a for a in selected_archs if a not in known_arch_set]

    ordered_jobs: List[Tuple[str, int, str]] = []
    job_to_milestone: Dict[Tuple[str, int, str], str] = {}
    milestone_counts: Dict[str, int] = {}
    milestone_order: List[str] = []
    seen: Set[Tuple[str, int, str]] = set()

    def add_block(ms_name: str, seed_list: Sequence[int], arch_tiers: Sequence[Sequence[str]]) -> None:
        if ms_name not in milestone_counts:
            milestone_counts[ms_name] = 0
            milestone_order.append(ms_name)
        for seed in seed_list:
            if seed not in seed_set:
                continue
            for tier in arch_tiers:
                for exp_id in exp_order:
                    for arch in tier:
                        key = (exp_id, seed, arch)
                        if key in seen:
                            continue
                        seen.add(key)
                        ordered_jobs.append(key)
                        job_to_milestone[key] = ms_name
                        milestone_counts[ms_name] += 1

    # M1..M6: Wave 1 progressive figure-first refinement
    add_block("M1_core8_n1", [101], [tier_a])
    add_block("M2_all17_n1", [101], [tier_b, tier_c, tier_other])
    add_block("M3_core8_n3", [102, 103], [tier_a])
    add_block("M4_all17_n3", [102, 103], [tier_b, tier_c, tier_other])
    add_block("M5_core8_n5", [104, 105], [tier_a])
    add_block("M6_wave1_all17_n5", [104, 105], [tier_b, tier_c, tier_other])

    # M7..M9: Seed-by-seed expansion (each seed ordered Tier A -> B -> C)
    add_block("M7_wave2_all17_n10", list(range(106, 111)), [tier_a, tier_b, tier_c, tier_other])
    add_block("M8_wave3_all17_n15", list(range(111, 116)), [tier_a, tier_b, tier_c, tier_other])
    add_block("M9_full30_all17_n30", list(range(116, 131)), [tier_a, tier_b, tier_c, tier_other])

    # Custom seeds outside 101..130 (if ever supplied via --seeds)
    extra_seeds = [s for s in seeds if s not in set(FULL30_SEEDS)]
    if extra_seeds:
        add_block("M_extra", extra_seeds, [tier_a, tier_b, tier_c, tier_other])

    milestone_totals = [(m, milestone_counts[m]) for m in milestone_order if milestone_counts[m] > 0]
    return ordered_jobs, job_to_milestone, milestone_totals

# Two-sided 95% Student-t critical values for df = 1..30
T_CRIT_95 = {
    1: 12.706205, 2: 4.302653, 3: 3.182446, 4: 2.776445, 5: 2.570582,
    6: 2.446912, 7: 2.364624, 8: 2.306004, 9: 2.262157, 10: 2.228139,
    11: 2.200985, 12: 2.178813, 13: 2.160369, 14: 2.144787, 15: 2.131450,
    16: 2.119905, 17: 2.109816, 18: 2.100922, 19: 2.093024, 20: 2.085963,
    21: 2.079614, 22: 2.073873, 23: 2.068658, 24: 2.063899, 25: 2.059539,
    26: 2.055529, 27: 2.051831, 28: 2.048407, 29: 2.045230, 30: 2.042272,
}

NON_NUMERIC_COLS = {
    "exp_id", "seed_id", "arch_id", "display_name", "canonical_slot", "is_ablation", "t_sec",
}


def resolve_binary() -> Path:
    candidates = [
        EXAMPLES_BUILD_DIR / "ns3.40-run-v4-experiment-optimized",
        EXAMPLES_BUILD_DIR / "ns3.40-run-v4-experiment-default",
        EXAMPLES_BUILD_DIR / "ns3.40-run-v4-experiment",
    ]
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return path
    raise FileNotFoundError(
        "No compiled run-v4-experiment binary found in "
        f"{EXAMPLES_BUILD_DIR} (checked {[c.name for c in candidates]})."
    )


def build_env() -> Dict[str, str]:
    env = os.environ.copy()
    ld_path = str(NS3_LIB_DIR)
    existing = env.get("LD_LIBRARY_PATH", "")
    env["LD_LIBRARY_PATH"] = f"{ld_path}:{existing}" if existing else ld_path
    return env


def validate_csv(csv_path: Path, min_data_rows: int = 1) -> Tuple[bool, str]:
    if not csv_path.is_file() or csv_path.stat().st_size == 0:
        return False, f"missing or empty: {csv_path}"
    try:
        with csv_path.open("r", newline="", encoding="utf-8") as fh:
            reader = csv.DictReader(fh)
            if not reader.fieldnames:
                return False, f"missing header: {csv_path}"
            rows = 0
            for row in reader:
                rows += 1
                for col, val in row.items():
                    if val is None or val == "":
                        return False, f"blank field '{col}' row {rows} in {csv_path}"
                    if col not in NON_NUMERIC_COLS:
                        fval = float(val)
                        if not math.isfinite(fval):
                            return False, f"non-finite '{col}={val}' row {rows} in {csv_path}"
            if rows < min_data_rows:
                return False, f"only {rows} rows (< {min_data_rows}) in {csv_path}"
    except Exception as exc:
        return False, f"parse error in {csv_path}: {exc}"
    return True, "ok"


def atomic_commit_pair(tmp_dir: Path, final_dir: Path, prefix: str) -> None:
    final_dir.mkdir(parents=True, exist_ok=True)
    for suffix in ("_summary.csv", "_timeseries.csv"):
        src = tmp_dir / f"{prefix}{suffix}"
        dst = final_dir / f"{prefix}{suffix}"
        if not src.is_file():
            raise FileNotFoundError(f"Expected output missing: {src}")
        ok, msg = validate_csv(src, min_data_rows=1)
        if not ok:
            raise ValueError(f"Invalid CSV output: {msg}")
        os.replace(src, dst)


def run_single_job(
    binary: Path,
    env: Dict[str, str],
    exp_id: str,
    seed: int,
    arch: str,
    timelines_dir: Path,
    raw_dir: Path,
    sim_duration_sec: float,
    warmup_sec: float,
    resume: bool,
) -> Dict[str, object]:
    prefix = f"{exp_id}_seed{seed}_{arch}"
    sum_csv = raw_dir / f"{prefix}_summary.csv"
    ts_csv = raw_dir / f"{prefix}_timeseries.csv"

    if STOP_EVENT.is_set():
        return {
            "exp_id": exp_id,
            "seed": seed,
            "arch": arch,
            "status": "cancelled",
            "wall_sec": 0.0,
            "peak_rss_mb": 0.0,
            "sim_duration_sec": sim_duration_sec,
            "warmup_sec": warmup_sec,
        }

    if resume and sum_csv.is_file() and ts_csv.is_file():
        ok1, _ = validate_csv(sum_csv, 1)
        ok2, _ = validate_csv(ts_csv, 1)
        if ok1 and ok2:
            return {
                "exp_id": exp_id,
                "seed": seed,
                "arch": arch,
                "status": "skipped",
                "wall_sec": 0.0,
                "peak_rss_mb": 0.0,
                "sim_duration_sec": sim_duration_sec,
                "warmup_sec": warmup_sec,
            }

    if STOP_EVENT.is_set():
        return {
            "exp_id": exp_id,
            "seed": seed,
            "arch": arch,
            "status": "cancelled",
            "wall_sec": 0.0,
            "peak_rss_mb": 0.0,
            "sim_duration_sec": sim_duration_sec,
            "warmup_sec": warmup_sec,
        }

    tmp_dir = raw_dir / ".tmp" / f"{prefix}_{os.getpid()}_{time.monotonic_ns()}"
    tmp_dir.mkdir(parents=True, exist_ok=True)

    cmd = [
        str(binary),
        f"--expId={exp_id}",
        f"--seed={seed}",
        f"--arch={arch}",
        f"--timelinesDir={timelines_dir}",
        f"--outputDir={tmp_dir}",
        f"--simDurationSec={sim_duration_sec}",
        f"--warmupSec={warmup_sec}",
    ]
    if exp_id == "exp_v4_5":
        cmd.append("--ns3SubsetOnly=true")

    t0 = time.monotonic()
    # Use /usr/bin/time -f %M when available to measure child peak RSS accurately.
    use_gnu_time = Path("/usr/bin/time").is_file()
    rss_file = tmp_dir / "peak_rss_kb.txt"
    if use_gnu_time:
        exec_cmd = ["/usr/bin/time", "-f", "%M", "-o", str(rss_file)] + cmd
    else:
        exec_cmd = cmd

    proc: Optional[subprocess.Popen] = None
    stdout_text = ""
    stderr_text = ""
    returncode = -1
    with ACTIVE_LOCK:
        ACTIVE_JOBS[prefix] = time.time()
    try:
        proc = subprocess.Popen(
            exec_cmd,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            start_new_session=True,
        )
        with ACTIVE_LOCK:
            ACTIVE_PROCS.add(proc)
        if STOP_EVENT.is_set():
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except OSError:
                pass
        stdout_text, stderr_text = proc.communicate()
        returncode = proc.returncode if proc.returncode is not None else -1
    except Exception as exc:
        stderr_text = str(exc)
    finally:
        with ACTIVE_LOCK:
            ACTIVE_JOBS.pop(prefix, None)
            if proc is not None:
                ACTIVE_PROCS.discard(proc)

    wall_sec = time.monotonic() - t0

    peak_rss_mb = 0.0
    if use_gnu_time and rss_file.is_file():
        try:
            peak_rss_mb = float(rss_file.read_text(encoding="utf-8").strip().splitlines()[-1]) / 1024.0
        except Exception:
            peak_rss_mb = 0.0
    if peak_rss_mb <= 0.0:
        peak_rss_mb = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / 1024.0

    try:
        if STOP_EVENT.is_set():
            return {
                "exp_id": exp_id,
                "seed": seed,
                "arch": arch,
                "status": "cancelled",
                "wall_sec": wall_sec,
                "peak_rss_mb": peak_rss_mb,
                "sim_duration_sec": sim_duration_sec,
                "warmup_sec": warmup_sec,
            }

        if returncode != 0:
            return {
                "exp_id": exp_id,
                "seed": seed,
                "arch": arch,
                "status": "failed",
                "returncode": returncode,
                "wall_sec": wall_sec,
                "peak_rss_mb": peak_rss_mb,
                "stderr_tail": (stderr_text or "")[-600:],
                "stdout_tail": (stdout_text or "")[-400:],
                "sim_duration_sec": sim_duration_sec,
                "warmup_sec": warmup_sec,
            }

        summary_json = None
        for line in (stdout_text or "").splitlines():
            if line.startswith("V4_SUMMARY_JSON="):
                summary_json = json.loads(line[len("V4_SUMMARY_JSON="):])

        atomic_commit_pair(tmp_dir, raw_dir, prefix)
        return {
            "exp_id": exp_id,
            "seed": seed,
            "arch": arch,
            "status": "ok",
            "wall_sec": wall_sec,
            "peak_rss_mb": peak_rss_mb,
            "sim_duration_sec": sim_duration_sec,
            "warmup_sec": warmup_sec,
            "summary": summary_json,
        }
    except Exception as exc:
        return {
            "exp_id": exp_id,
            "seed": seed,
            "arch": arch,
            "status": "failed",
            "returncode": returncode,
            "wall_sec": wall_sec,
            "peak_rss_mb": peak_rss_mb,
            "stderr_tail": str(exc),
            "sim_duration_sec": sim_duration_sec,
            "warmup_sec": warmup_sec,
        }
    finally:
        for p in tmp_dir.glob("*"):
            try:
                p.unlink()
            except OSError:
                pass
        try:
            tmp_dir.rmdir()
        except OSError:
            pass


def mean_and_ci95(values: Sequence[float]) -> Tuple[float, float, float]:
    n = len(values)
    if n == 0:
        return 0.0, 0.0, 0.0
    m = sum(values) / n
    if n < 2:
        return m, 0.0, 0.0
    var = sum((v - m) ** 2 for v in values) / (n - 1)
    sd = math.sqrt(max(0.0, var))
    df = min(30, n - 1)
    t_crit = T_CRIT_95[df]
    ci95 = t_crit * sd / math.sqrt(n)
    return m, sd, ci95


def aggregate_waves(raw_dir: Path, out_dir: Path, seeds: Sequence[int]) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    seed_set = set(seeds)

    for exp_idx, exp_id in enumerate(ALL_EXPS, start=1):
        # 1. Summary aggregation
        by_arch: Dict[str, List[Dict[str, str]]] = defaultdict(list)
        summary_cols: List[str] = []
        for sum_path in sorted(raw_dir.glob(f"{exp_id}_seed*_summary.csv")):
            with sum_path.open("r", newline="", encoding="utf-8") as fh:
                reader = csv.DictReader(fh)
                if reader.fieldnames and not summary_cols:
                    summary_cols = list(reader.fieldnames)
                for row in reader:
                    s_id = int(row["seed_id"])
                    if s_id in seed_set:
                        by_arch[row["arch_id"]].append(row)

        if by_arch and summary_cols:
            metric_cols = [c for c in summary_cols if c not in NON_NUMERIC_COLS]
            out_fields = [
                "exp_id", "arch_id", "display_name", "canonical_slot", "is_ablation", "n_seeds",
            ]
            for c in metric_cols:
                out_fields.extend([f"{c}_mean", f"{c}_std", f"{c}_ci95"])

            sum_out_path = out_dir / f"ns3_v4_exp{exp_idx}_summary_waves.csv"
            tmp_out = sum_out_path.with_suffix(".csv.tmp")
            with tmp_out.open("w", newline="", encoding="utf-8") as fh:
                writer = csv.DictWriter(fh, fieldnames=out_fields)
                writer.writeheader()
                for arch in ALL_ARCHS:
                    rows = by_arch.get(arch, [])
                    if not rows:
                        continue
                    out_row: Dict[str, object] = {
                        "exp_id": exp_id,
                        "arch_id": arch,
                        "display_name": rows[0]["display_name"],
                        "canonical_slot": rows[0]["canonical_slot"],
                        "is_ablation": rows[0]["is_ablation"],
                        "n_seeds": len(rows),
                    }
                    for c in metric_cols:
                        vals = [float(r[c]) for r in rows]
                        m, sd, ci = mean_and_ci95(vals)
                        out_row[f"{c}_mean"] = f"{m:.6f}"
                        out_row[f"{c}_std"] = f"{sd:.6f}"
                        out_row[f"{c}_ci95"] = f"{ci:.6f}"
                    writer.writerow(out_row)
            os.replace(tmp_out, sum_out_path)

        # 2. Timeseries aggregation keyed by (arch_id, t_sec)
        ts_by_key: Dict[Tuple[str, str], List[Dict[str, str]]] = defaultdict(list)
        ts_cols: List[str] = []
        for ts_path in sorted(raw_dir.glob(f"{exp_id}_seed*_timeseries.csv")):
            with ts_path.open("r", newline="", encoding="utf-8") as fh:
                reader = csv.DictReader(fh)
                if reader.fieldnames and not ts_cols:
                    ts_cols = list(reader.fieldnames)
                for row in reader:
                    s_id = int(row["seed_id"])
                    if s_id in seed_set:
                        ts_by_key[(row["arch_id"], row["t_sec"])].append(row)

        if ts_by_key and ts_cols:
            ts_metric_cols = [c for c in ts_cols if c not in NON_NUMERIC_COLS]
            ts_fields = [
                "exp_id", "t_sec", "arch_id", "display_name", "canonical_slot", "is_ablation", "n_seeds",
            ]
            for c in ts_metric_cols:
                ts_fields.extend([f"{c}_mean", f"{c}_ci95"])

            ts_out_path = out_dir / f"ns3_v4_exp{exp_idx}_timeseries_waves.csv"
            tmp_ts = ts_out_path.with_suffix(".csv.tmp")
            with tmp_ts.open("w", newline="", encoding="utf-8") as fh:
                writer = csv.DictWriter(fh, fieldnames=ts_fields)
                writer.writeheader()
                for (arch, t_sec) in sorted(
                    ts_by_key.keys(), key=lambda k: (ALL_ARCHS.index(k[0]) if k[0] in ALL_ARCHS else 999, float(k[1]))
                ):
                    rows = ts_by_key[(arch, t_sec)]
                    out_row = {
                        "exp_id": exp_id,
                        "t_sec": t_sec,
                        "arch_id": arch,
                        "display_name": rows[0]["display_name"],
                        "canonical_slot": rows[0]["canonical_slot"],
                        "is_ablation": rows[0]["is_ablation"],
                        "n_seeds": len(rows),
                    }
                    for c in ts_metric_cols:
                        vals = [float(r[c]) for r in rows]
                        m, _sd, ci = mean_and_ci95(vals)
                        out_row[f"{c}_mean"] = f"{m:.6f}"
                        out_row[f"{c}_ci95"] = f"{ci:.6f}"
                    writer.writerow(out_row)
            os.replace(tmp_ts, ts_out_path)


def print_preflight_table(
    results: List[Dict[str, object]],
    workers: int,
    batch_elapsed_sec: float,
) -> None:
    print("\n=== PREFLIGHT-60S BENCHMARK RESULTS ===")
    print(
        f"{'exp_id':<10} {'arch_id':<24} {'status':<8} {'wall_s':>8} "
        f"{'tot_sim':>8} {'w/tot_s':>9} {'rss_MB':>8}"
    )
    print("-" * 82)

    ratios_by_exp: Dict[str, List[float]] = defaultdict(list)
    total_ok_sim_sec = 0.0
    max_rss = 0.0
    n_fail = 0
    for r in sorted(results, key=lambda x: (str(x["exp_id"]), str(x["arch"]))):
        wall = float(r["wall_sec"])
        total_sim = max(1e-6, float(r.get("warmup_sec", 0.0)) + float(r["sim_duration_sec"]))
        ratio = wall / total_sim
        rss = float(r["peak_rss_mb"])
        max_rss = max(max_rss, rss)
        status = str(r["status"])
        if status == "ok":
            ratios_by_exp[str(r["exp_id"])].append(ratio)
            total_ok_sim_sec += total_sim
        elif status == "failed":
            n_fail += 1
        print(
            f"{r['exp_id']:<10} {r['arch']:<24} {status:<8} {wall:8.2f} "
            f"{total_sim:8.1f} {ratio:9.4f} {rss:8.1f}"
        )
        if status == "failed":
            print(f"  ERROR: {r.get('stderr_tail', '')}")

    eff_workers = max(1, workers)
    agg_sim_per_wall = total_ok_sim_sec / max(1e-6, batch_elapsed_sec)
    print("\n=== PER-SCENARIO PROJECTION (915.0 s total sim = 15 s warmup + 900 s measured) ===")
    for exp_id in ALL_EXPS:
        rlist = ratios_by_exp.get(exp_id, [])
        avg_ratio = sum(rlist) / len(rlist) if rlist else 0.0
        job_915_min = (avg_ratio * 915.0) / 60.0
        print(f"  {exp_id}: mean {avg_ratio:.4f} wall/total_sim -> ~{job_915_min:.2f} min/job")

    print(
        f"\nWorkers={eff_workers} | BatchWall={batch_elapsed_sec:.1f}s | "
        f"OkSimSec={total_ok_sim_sec:.1f}s | AggThroughput={agg_sim_per_wall:.4f} sim_s/wall_s | "
        f"PeakRSS={max_rss:.1f} MB | Failed={n_fail}"
    )
    print("\n=== EMPIRICAL MULTI-CORE BATCH PROJECTIONS (915.0 s total sim/job) ===")
    if agg_sim_per_wall > 0.0:
        projections = [
            ("Core-8 x n=3 + Rem-9 x n=1 (165 jobs x 915 s)", 165),
            ("All-17 x n=3 (255 jobs x 915 s)", 255),
            ("Core-12 x n=5 + Rem-5 x n=1 (325 jobs x 915 s)", 325),
            ("Wave 1 All-17 x n=5 (425 jobs x 915 s)", 425),
            ("Wave 1+2 All-17 x n=10 (850 jobs x 915 s)", 850),
        ]
        for label, n_jobs in projections:
            est_hours = (n_jobs * 915.0) / agg_sim_per_wall / 3600.0
            print(f"  {label:<48}: ~{est_hours:.2f} hours")
    else:
        print("  Unavailable (0 successful preflight jobs).")


def write_progress_json(
    progress_path: Path,
    *,
    state: str,
    workers: int,
    started_utc: str,
    elapsed_sec: float,
    total_jobs: int,
    ok_count: int,
    skipped_count: int,
    failed_count: int,
    cancelled_count: int,
    total_ok_sim_sec: float,
    sim_total_per_job: float,
    peak_rss_mb: float,
    milestone_totals: Sequence[Tuple[str, int]],
    milestone_done: Dict[str, int],
    per_exp_done: Dict[str, int],
    per_exp_total: Dict[str, int],
    last_wave_aggregation_utc: Optional[str],
    smart_order: bool,
) -> None:
    progress_path.parent.mkdir(parents=True, exist_ok=True)
    done_total = ok_count + skipped_count
    if ok_count > 0 and elapsed_sec > 0.0:
        agg_throughput = total_ok_sim_sec / elapsed_sec
    else:
        agg_throughput = PREFLIGHT_BASE_THROUGHPUT_12W * (max(1, workers) / 12.0)

    now_epoch = time.time()
    with ACTIVE_LOCK:
        active_items = sorted(
            [
                {
                    "job": job_key,
                    "elapsed_min": round((now_epoch - start_ts) / 60.0, 2),
                }
                for job_key, start_ts in ACTIVE_JOBS.items()
            ],
            key=lambda x: (-x["elapsed_min"], x["job"]),
        )

    milestones_payload: List[Dict[str, object]] = []
    cum_total = 0
    cum_done = 0
    cum_remaining = 0
    for ms_name, ms_total in milestone_totals:
        ms_d = milestone_done.get(ms_name, 0)
        ms_rem = max(0, ms_total - ms_d)
        cum_total += ms_total
        cum_done += ms_d
        cum_remaining += ms_rem
        eta_hours = (
            round((cum_remaining * sim_total_per_job) / max(1e-6, agg_throughput) / 3600.0, 2)
            if cum_remaining > 0 and agg_throughput > 0.0
            else 0.0
        )
        milestones_payload.append({
            "name": ms_name,
            "done": ms_d,
            "total": ms_total,
            "cumulative_done": cum_done,
            "cumulative_total": cum_total,
            "status": "done" if ms_d >= ms_total else ("in_progress" if ms_d > 0 else "pending"),
            "eta_hours_cumulative": eta_hours,
        })

    payload: Dict[str, object] = {
        "updated_utc": utc_now_iso(),
        "started_utc": started_utc,
        "state": state,
        "smart_figure_order": smart_order,
        "workers": workers,
        "elapsed_hours": round(elapsed_sec / 3600.0, 4),
        "counts": {
            "total": total_jobs,
            "done": done_total,
            "ok": ok_count,
            "skipped": skipped_count,
            "failed": failed_count,
            "cancelled": cancelled_count,
            "in_flight": len(active_items),
            "remaining": max(0, total_jobs - done_total),
        },
        "throughput_sim_s_per_wall_s": round(agg_throughput, 4),
        "throughput_source": "empirical" if ok_count > 0 else "preflight_scaled",
        "peak_rss_mb": round(peak_rss_mb, 1),
        "last_wave_aggregation_utc": last_wave_aggregation_utc,
        "per_exp_done": {e: per_exp_done.get(e, 0) for e in ALL_EXPS},
        "per_exp_total": {e: per_exp_total.get(e, 0) for e in ALL_EXPS},
        "milestones": milestones_payload,
        "active_jobs": active_items,
    }
    tmp_path = progress_path.with_suffix(".json.tmp")
    tmp_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp_path, progress_path)


def append_job_log(log_path: Path, res: Dict[str, object], milestone: str) -> None:
    log_path.parent.mkdir(parents=True, exist_ok=True)
    record: Dict[str, object] = {
        "ts_utc": utc_now_iso(),
        "milestone": milestone,
        "exp_id": res["exp_id"],
        "seed": res["seed"],
        "arch": res["arch"],
        "status": res["status"],
        "wall_sec": round(float(res.get("wall_sec", 0.0)), 2),
        "peak_rss_mb": round(float(res.get("peak_rss_mb", 0.0)), 1),
    }
    if res["status"] == "failed":
        record["returncode"] = res.get("returncode")
        record["stderr_tail"] = str(res.get("stderr_tail", ""))[-300:]
    with log_path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(record) + "\n")


def main() -> int:
    parser = argparse.ArgumentParser(description="Run NS-3 v4 15-minute flagship campaign waves.")
    parser.add_argument("--preflight-60s", action="store_true",
                        help="Run 60s warmup=5s Seed 101 profiling across 5 exps x 7 archs (35 jobs).")
    parser.add_argument("--wave", choices=["1", "2", "3", "all", "full30"], default="1",
                        help="Campaign wave (1: 101..105, 2: 106..110, 3: 111..115, all: 101..115, full30: 101..130).")
    parser.add_argument("--workers", type=int, default=12, help="Parallel worker processes.")
    parser.add_argument("--seeds", nargs="+", type=int, default=None,
                        help="Optional explicit seed list overriding --wave.")
    parser.add_argument("--tier", choices=["full17", "core12", "rem5", "core8", "rem9"], default="full17",
                        help="Architecture tier when --archs is omitted.")
    parser.add_argument("--smart-figure-order", action="store_true",
                        help="Order jobs by figure-first milestones (M1..M9) with LPT experiments first.")
    parser.add_argument("--aggregate-only", action="store_true",
                        help="Aggregate currently valid raw/*.csv files into wave CSVs and exit 0.")
    parser.add_argument("--timelinesDir", type=Path, default=DEFAULT_TIMELINES_DIR)
    parser.add_argument("--resultsDir", type=Path, default=DEFAULT_RESULTS_DIR)
    parser.add_argument("--no-resume", action="store_true", help="Re-run even if valid CSV exists.")
    parser.add_argument("--exps", nargs="+", default=None, help="Optional subset of exp IDs.")
    parser.add_argument("--archs", nargs="+", default=None, help="Optional subset of arch IDs.")
    args = parser.parse_args()

    if args.seeds is not None:
        seeds = list(args.seeds)
    elif args.wave == "full30":
        seeds = list(FULL30_SEEDS)
    elif args.wave == "all":
        seeds = WAVE_SEEDS[1] + WAVE_SEEDS[2] + WAVE_SEEDS[3]
    else:
        seeds = WAVE_SEEDS[int(args.wave)]

    if args.aggregate_only:
        raw_dir = args.resultsDir / "raw"
        agg_seeds = list(seeds) if args.seeds is not None else list(FULL30_SEEDS)
        if not raw_dir.is_dir():
            print(f"[run_v4_15min_flagship_campaign] No raw dir found at {raw_dir}; nothing to aggregate.")
            return 0
        aggregate_waves(raw_dir, args.resultsDir, agg_seeds)
        print(f"[run_v4_15min_flagship_campaign] Aggregation complete from {raw_dir} -> {args.resultsDir}")
        return 0

    install_signal_handlers()
    binary = resolve_binary()
    env = build_env()
    print(f"[run_v4_15min_flagship_campaign] Using binary: {binary}")

    job_to_milestone: Dict[Tuple[str, int, str], str] = {}
    milestone_totals: List[Tuple[str, int]] = []

    if args.preflight_60s:
        jobs = [
            (exp_id, 101, arch)
            for exp_id in (args.exps or ALL_EXPS)
            for arch in (args.archs or PREFLIGHT_ARCHS)
        ]
        raw_dir = args.resultsDir / "preflight_60s"
        raw_dir.mkdir(parents=True, exist_ok=True)
        sim_dur = 60.0
        warmup = 5.0
        resume = False
        agg_seeds: List[int] = [101]
    else:
        if args.archs is not None:
            selected_archs = list(args.archs)
        elif args.tier == "core12":
            selected_archs = list(CORE12_ARCHS)
        elif args.tier == "rem5":
            selected_archs = [a for a in ALL_ARCHS if a not in CORE12_ARCHS]
        elif args.tier == "core8":
            selected_archs = list(CORE8_ARCHS)
        elif args.tier == "rem9":
            selected_archs = [a for a in ALL_ARCHS if a not in CORE8_ARCHS]
        else:
            selected_archs = list(ALL_ARCHS)
        selected_exps = list(args.exps or ALL_EXPS)

        if args.smart_figure_order:
            jobs, job_to_milestone, milestone_totals = build_smart_ordered_jobs(
                seeds, selected_exps, selected_archs
            )
        else:
            jobs = [
                (exp_id, seed, arch)
                for seed in seeds
                for exp_id in selected_exps
                for arch in selected_archs
            ]
            job_to_milestone = {j: "default" for j in jobs}
            milestone_totals = [("default", len(jobs))]

        raw_dir = args.resultsDir / "raw"
        raw_dir.mkdir(parents=True, exist_ok=True)
        sim_dur = 900.0
        warmup = 15.0
        resume = not args.no_resume
        if args.seeds is not None:
            agg_seeds = list(args.seeds)
        elif args.wave == "full30":
            agg_seeds = list(FULL30_SEEDS)
        elif args.wave == "all":
            agg_seeds = WAVE_SEEDS[1] + WAVE_SEEDS[2] + WAVE_SEEDS[3]
        else:
            w_num = int(args.wave)
            agg_seeds = []
            for k in range(1, w_num + 1):
                agg_seeds.extend(WAVE_SEEDS[k])

    progress_path = args.resultsDir / "campaign_progress.json"
    jobs_log_path = args.resultsDir / "campaign_jobs.jsonl"
    started_utc = utc_now_iso()
    sim_total_per_job = sim_dur + warmup

    per_exp_total: Dict[str, int] = defaultdict(int)
    for exp_id, _seed, _arch in jobs:
        per_exp_total[exp_id] += 1
    per_exp_done: Dict[str, int] = defaultdict(int)
    milestone_done: Dict[str, int] = defaultdict(int)
    milestone_target_map: Dict[str, int] = dict(milestone_totals)
    milestone_reported_done: Set[str] = set()

    print(
        f"[run_v4_15min_flagship_campaign] Dispatching {len(jobs)} jobs with "
        f"workers={args.workers} (smart_figure_order={args.smart_figure_order})..."
    )
    if not args.preflight_60s and milestone_totals:
        cum = 0
        for ms_name, ms_cnt in milestone_totals:
            cum += ms_cnt
            print(f"  milestone {ms_name:<22}: +{ms_cnt:4d} (cum {cum:4d}/{len(jobs)})")

    t_all = time.monotonic()
    last_agg_mono = t_all
    ok_since_last_agg = 0
    last_wave_agg_utc: Optional[str] = None
    ok_count = 0
    skipped_count = 0
    failed_count = 0
    cancelled_count = 0
    total_ok_sim_sec = 0.0
    max_rss_mb = 0.0
    results: List[Dict[str, object]] = []

    if not args.preflight_60s:
        write_progress_json(
            progress_path,
            state="running",
            workers=args.workers,
            started_utc=started_utc,
            elapsed_sec=0.0,
            total_jobs=len(jobs),
            ok_count=0,
            skipped_count=0,
            failed_count=0,
            cancelled_count=0,
            total_ok_sim_sec=0.0,
            sim_total_per_job=sim_total_per_job,
            peak_rss_mb=0.0,
            milestone_totals=milestone_totals,
            milestone_done=milestone_done,
            per_exp_done=per_exp_done,
            per_exp_total=per_exp_total,
            last_wave_aggregation_utc=None,
            smart_order=args.smart_figure_order,
        )

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, args.workers)) as pool:
        futs = [
            pool.submit(
                run_single_job,
                binary, env, exp_id, seed, arch,
                args.timelinesDir, raw_dir, sim_dur, warmup, resume,
            )
            for (exp_id, seed, arch) in jobs
        ]
        done_seen = 0
        for fut in concurrent.futures.as_completed(futs):
            res = fut.result()
            results.append(res)
            done_seen += 1
            status = str(res["status"])
            exp_id = str(res["exp_id"])
            seed = int(res["seed"])
            arch = str(res["arch"])
            ms_name = job_to_milestone.get((exp_id, seed, arch), "default")
            max_rss_mb = max(max_rss_mb, float(res.get("peak_rss_mb", 0.0)))

            if status == "ok":
                ok_count += 1
                ok_since_last_agg += 1
                total_ok_sim_sec += float(res.get("warmup_sec", 0.0)) + float(res.get("sim_duration_sec", 0.0))
                milestone_done[ms_name] += 1
                per_exp_done[exp_id] += 1
            elif status == "skipped":
                skipped_count += 1
                milestone_done[ms_name] += 1
                per_exp_done[exp_id] += 1
            elif status == "failed":
                failed_count += 1
            elif status == "cancelled":
                cancelled_count += 1

            if not args.preflight_60s:
                if status in ("ok", "failed"):
                    append_job_log(jobs_log_path, res, ms_name)
                    print(
                        f"[{ok_count + skipped_count:4d}/{len(jobs):4d}] ({ms_name}) "
                        f"{exp_id} s{seed} {arch}: {status} ({float(res['wall_sec']):.1f}s)"
                    )

                newly_completed_ms = False
                if (
                    ms_name not in milestone_reported_done
                    and milestone_done.get(ms_name, 0) >= milestone_target_map.get(ms_name, 10**9)
                ):
                    milestone_reported_done.add(ms_name)
                    if ok_since_last_agg >= 1:
                        newly_completed_ms = True
                    print(f"[MILESTONE DONE] {ms_name} ({milestone_done[ms_name]}/{milestone_target_map[ms_name]})")

                now_mono = time.monotonic()
                periodic_agg = (ok_since_last_agg >= 15) and ((now_mono - last_agg_mono) >= 1800.0)
                if newly_completed_ms or periodic_agg:
                    try:
                        aggregate_waves(raw_dir, args.resultsDir, agg_seeds)
                        last_wave_agg_utc = utc_now_iso()
                        last_agg_mono = now_mono
                        ok_since_last_agg = 0
                        print(f"[AGGREGATE] Updated wave CSVs at {last_wave_agg_utc}")
                    except Exception as exc:
                        print(f"[AGGREGATE WARN] Incremental wave aggregation failed: {exc}")

                write_progress_json(
                    progress_path,
                    state="interrupted" if STOP_EVENT.is_set() else "running",
                    workers=args.workers,
                    started_utc=started_utc,
                    elapsed_sec=now_mono - t_all,
                    total_jobs=len(jobs),
                    ok_count=ok_count,
                    skipped_count=skipped_count,
                    failed_count=failed_count,
                    cancelled_count=cancelled_count,
                    total_ok_sim_sec=total_ok_sim_sec,
                    sim_total_per_job=sim_total_per_job,
                    peak_rss_mb=max_rss_mb,
                    milestone_totals=milestone_totals,
                    milestone_done=milestone_done,
                    per_exp_done=per_exp_done,
                    per_exp_total=per_exp_total,
                    last_wave_aggregation_utc=last_wave_agg_utc,
                    smart_order=args.smart_figure_order,
                )

    elapsed = time.monotonic() - t_all

    if args.preflight_60s:
        print_preflight_table(results, args.workers, elapsed)
        print(f"Total preflight wall time: {elapsed:.1f}s")
        return 1 if failed_count else 0

    has_any_raw = any(raw_dir.glob("*_summary.csv"))
    if has_any_raw:
        aggregate_waves(raw_dir, args.resultsDir, agg_seeds)
        last_wave_agg_utc = utc_now_iso()

    if STOP_EVENT.is_set():
        final_state = "interrupted"
    elif failed_count > 0:
        final_state = "failed"
    else:
        final_state = "completed"

    write_progress_json(
        progress_path,
        state=final_state,
        workers=args.workers,
        started_utc=started_utc,
        elapsed_sec=elapsed,
        total_jobs=len(jobs),
        ok_count=ok_count,
        skipped_count=skipped_count,
        failed_count=failed_count,
        cancelled_count=cancelled_count,
        total_ok_sim_sec=total_ok_sim_sec,
        sim_total_per_job=sim_total_per_job,
        peak_rss_mb=max_rss_mb,
        milestone_totals=milestone_totals,
        milestone_done=milestone_done,
        per_exp_done=per_exp_done,
        per_exp_total=per_exp_total,
        last_wave_aggregation_utc=last_wave_agg_utc,
        smart_order=args.smart_figure_order,
    )
    print(
        f"[run_v4_15min_flagship_campaign] State={final_state} | "
        f"ok={ok_count} skipped={skipped_count} failed={failed_count} cancelled={cancelled_count} "
        f"in {elapsed/60.0:.2f} min."
    )
    if final_state == "interrupted":
        return 130
    return 1 if failed_count else 0


if __name__ == "__main__":
    sys.exit(main())
