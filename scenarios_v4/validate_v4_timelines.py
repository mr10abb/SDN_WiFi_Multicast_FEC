#!/usr/bin/env python3
"""Comprehensive validator for Version 4 (Task 6-v4) CRN scenario timelines.

Verifies:
1. File inventory & timeline_index.csv SHA-256 / byte-size consistency.
2. Manifest schemas, 12 canonical architectures + 15 variant IDs (zero N0..N7 labels).
3. Common 900 s grid, 0.0 <= d_int <= 0.45, T_on_ms >= 3.008, spatial spread >= 0.25.
4. Experiment-specific operational invariants across all 5 x 30 = 150 seed JSONs.
5. Exact SHA-256 CRN determinism across in-memory re-generation & RNG domain isolation.
"""

from __future__ import annotations

import csv
import hashlib
import json
import math
import re
import sys
from pathlib import Path
from typing import Any

from generate_v4_timelines import (
    ARCHITECTURE_VARIANTS,
    BUILDERS,
    N_GRID,
    RNG_DOMAINS,
    SEEDS,
    SIM_SEC,
    SIX_CHAPTERS,
    TIMELINES_DIR,
    WARMUP_SEC,
    compute_spatial_spread,
    derive_rngs,
)

FORBIDDEN_CODENAME_RE = re.compile(r"\bN[0-7]\b")
EXPECTED_EXPS = ("exp_v4_1", "exp_v4_2", "exp_v4_3", "exp_v4_4", "exp_v4_5")
MAX_BYTES_PER_FILE = 300 * 1024
MAX_TOTAL_BYTES = 35 * 1024 * 1024


def _active_ap_at(ue: dict[str, Any], t: float) -> int:
    if t < ue["join_sec"] or t > ue["leave_sec"]:
        return 0
    ap = 0
    for ts, ap_id in ue["ap_assoc"]:
        if ts <= t:
            ap = ap_id
        else:
            break
    return ap


def validate_manifest(exp_id: str, manifest_path: Path) -> dict[str, Any]:
    assert manifest_path.exists(), f"Missing manifest: {manifest_path}"
    m = json.loads(manifest_path.read_text(encoding="utf-8"))
    assert m["exp_id"] == exp_id
    h = m["horizon"]
    assert h["warmup_sec"] == WARMUP_SEC
    assert h["sim_sec"] == SIM_SEC
    assert h["dt_grid_sec"] == 1.0
    assert h["n_grid_points"] == N_GRID
    assert h["six_chapters"] == SIX_CHAPTERS

    archs = m["architectures"]
    assert len(archs) == 12, f"{exp_id}: expected 12 canonical architectures, got {len(archs)}"
    for idx, entry in enumerate(archs, start=1):
        assert entry["canonical_slot"] == idx
        assert not FORBIDDEN_CODENAME_RE.search(entry["display_name"]), (
            f"Forbidden N0..N7 codename in display_name: {entry['display_name']}"
        )
        for v in entry.get("variants", []):
            assert not FORBIDDEN_CODENAME_RE.search(v["display_name"]), (
                f"Forbidden N0..N7 codename in variant display_name: {v['display_name']}"
            )

    variants = m["architecture_variants"]
    assert set(variants.keys()) == set(ARCHITECTURE_VARIANTS.keys())
    for k, disp in variants.items():
        assert disp == ARCHITECTURE_VARIANTS[k]
        assert not FORBIDDEN_CODENAME_RE.search(disp)

    topo = m["topology"]
    exp_Topology_expect = {
        "exp_v4_1": (12, 8, 3, 80),
        "exp_v4_2": (6, 8, 4, 80),
        "exp_v4_3": (7, 4, 2, 48),
        "exp_v4_4": (7, 4, 8, 64),
        "exp_v4_5": (9, 6, 3, 160),
    }
    n_sw, n_ap, n_st, n_ue = exp_Topology_expect[exp_id]
    assert len(topo["switches"]) == n_sw, f"{exp_id}: switches={len(topo['switches'])}"
    assert len(topo["aps"]) == n_ap, f"{exp_id}: aps={len(topo['aps'])}"
    assert len(m["streams"]) == n_st, f"{exp_id}: streams={len(m['streams'])}"
    assert topo["n_ues"] == n_ue, f"{exp_id}: n_ues={topo['n_ues']}"

    if exp_id == "exp_v4_1":
        assert [ap["channel"] for ap in topo["aps"]] == [36, 40, 44, 48, 52, 56, 100, 149]
    elif exp_id == "exp_v4_2":
        assert topo["scaling_metadata"]["A_sweep"] == [4, 8, 16, 32, 64]
    elif exp_id == "exp_v4_3":
        assert topo["wan_link"]["rtt_ms"] == 80.0
        assert topo["wan_link"]["vnf_host_ip"] == "10.1.0.40"
    elif exp_id == "exp_v4_5":
        assert topo["scaling_metadata"]["et_udp_k_target"] == 30
        assert topo["scaling_metadata"]["rtcp_xr_report_bytes"] == 96
        assert m["scenario_params"]["controller_restart_events"] == 0

    return m


def validate_seed_common(tl: dict[str, Any], manifest: dict[str, Any], raw_bytes: bytes) -> float:
    assert tl["sim_sec"] == 900.0
    assert tl["warmup_sec"] == 15.0
    assert tl["dt_grid_sec"] == 1.0
    assert tl["n_grid"] == N_GRID
    assert len(raw_bytes) <= MAX_BYTES_PER_FILE, (
        f"{tl['exp_id']} seed {tl['seed']} exceeds {MAX_BYTES_PER_FILE} B: {len(raw_bytes)} B"
    )

    n_aps = len(manifest["topology"]["aps"])
    assert len(tl["ap_timelines"]) == n_aps
    for ap_id in range(1, n_aps + 1):
        ap = tl["ap_timelines"][f"AP{ap_id}"]
        for key in ("d_int", "T_on_ms", "cca_sensed", "ap_power_on"):
            assert len(ap[key]) == N_GRID, f"{tl['exp_id']} AP{ap_id} {key} len != {N_GRID}"
        for t in range(N_GRID):
            d = ap["d_int"][t]
            ton = ap["T_on_ms"][t]
            cca = ap["cca_sensed"][t]
            pwr = ap["ap_power_on"][t]
            assert 0.0 <= d <= 0.45, f"d_int out of bounds: {d}"
            assert 3.008 <= ton <= 15.0, f"T_on_ms out of bounds: {ton}"
            assert cca in (0, 1)
            assert pwr in (0, 1)

    n_streams = len(manifest["streams"])
    assert len(tl["flow_timelines"]) == n_streams
    for sid in range(1, n_streams + 1):
        fl = tl["flow_timelines"][f"S{sid}"]
        assert len(fl["bitrate_mbps"]) == N_GRID
        assert len(fl["active"]) == N_GRID
        for t in range(N_GRID):
            assert fl["bitrate_mbps"][t] >= 0.0 and math.isfinite(fl["bitrate_mbps"][t])
            assert fl["active"][t] in (0, 1)

    lx, ly, lz = manifest["topology"]["building_dims_m"]
    for ue in tl["ues"]:
        tw = ue["t_wp"]
        assert len(tw) >= 2
        assert len(ue["x"]) == len(tw) and len(ue["y"]) == len(tw) and len(ue["z"]) == len(tw)
        assert all(tw[i] < tw[i + 1] for i in range(len(tw) - 1)), "t_wp not strictly increasing"
        assert all(0.0 <= x <= lx for x in ue["x"]), "UE x out of building bounds"
        assert all(0.0 <= y <= ly for y in ue["y"]), "UE y out of building bounds"
        assert all(0.0 <= z <= lz for z in ue["z"]), "UE z out of building bounds"
        assert len(ue["ap_assoc"]) >= 1

    spread = compute_spatial_spread(tl, manifest)
    assert spread >= 0.25, f"{tl['exp_id']} seed {tl['seed']}: spatial_spread={spread} < 0.25"
    return spread


def validate_scenario_specific(exp_id: str, tl: dict[str, Any]) -> None:
    aps = tl["ap_timelines"]
    ues = tl["ues"]

    if exp_id == "exp_v4_1":
        assert len(ues) == 80
        # AP1-2 completely vacated by t=360s through 900s
        for t in (360.0, 450.0, 620.0, 900.0):
            c12 = sum(1 for u in ues if _active_ap_at(u, t) in (1, 2))
            assert c12 == 0, f"exp_v4_1 seed {tl['seed']} AP1-2 not vacated at t={t}: {c12}"
        # Post-roam split: 32 Seminar (AP5-6), 24 Cafe (AP8), 24 Lab (AP7)
        c_sem = sum(1 for u in ues if _active_ap_at(u, 500.0) in (5, 6))
        c_cafe = sum(1 for u in ues if _active_ap_at(u, 500.0) == 8)
        c_lab = sum(1 for u in ues if _active_ap_at(u, 500.0) == 7)
        assert (c_sem, c_cafe, c_lab) == (32, 24, 24), f"Unexpected split: {(c_sem, c_cafe, c_lab)}"
        assert max(aps["AP7"]["d_int"][210:450]) >= 0.34
        assert aps["AP8"]["cca_sensed"][650] == 0 and aps["AP8"]["d_int"][650] >= 0.30
        assert aps["AP5"]["cca_sensed"][650] == 1 and aps["AP5"]["d_int"][650] >= 0.18
        assert max(aps[f"AP{k}"]["d_int"][t] for k in range(1, 9) for t in range(780, 901)) <= 0.025

    elif exp_id == "exp_v4_2":
        assert len(ues) == 80
        for t in range(N_GRID):
            clean_cnt = sum(1 for k in range(1, 9) if aps[f"AP{k}"]["d_int"][t] <= 0.025)
            assert clean_cnt >= 6, f"exp_v4_2 seed {tl['seed']} t={t}: only {clean_cnt} clean APs"
        assert aps["AP4"]["d_int"][375] >= 0.32
        assert aps["AP8"]["d_int"][500] >= 0.38
        assert max(aps[f"AP{k}"]["d_int"][t] for k in range(1, 9) for t in range(600, 660)) <= 0.025

    elif exp_id == "exp_v4_3":
        assert len(ues) == 48
        s1 = tl["flow_timelines"]["S1"]["bitrate_mbps"]
        assert s1[50] < 4.0 and s1[200] > 11.0 and s1[350] < 4.5 and s1[500] > 12.0 and s1[800] < 4.5
        for bs in (60, 210, 360, 510, 660, 810):
            assert min(aps["AP2"]["d_int"][bs : bs + 35]) >= 0.35
            assert all(aps["AP2"]["cca_sensed"][t] == 0 for t in range(bs, bs + 35))
        for k in (1, 3, 4):
            assert max(aps[f"AP{k}"]["d_int"]) <= 0.045

    elif exp_id == "exp_v4_4":
        assert len(ues) == 64
        fl = tl["flow_timelines"]
        for t, exp_cnt in ((30, 2), (150, 4), (400, 8), (700, 4), (850, 2)):
            cnt = sum(fl[f"S{s}"]["active"][t] for s in range(1, 9))
            assert cnt == exp_cnt, f"exp_v4_4 t={t}: active={cnt} != {exp_cnt}"
        for k in (1, 2):
            assert max(aps[f"AP{k}"]["d_int"]) <= 0.025
        assert any(aps["AP3"]["cca_sensed"][t] == 1 for t in range(180, 630))
        assert any(aps["AP4"]["cca_sensed"][t] == 0 and aps["AP4"]["d_int"][t] >= 0.30 for t in range(180, 630))

    elif exp_id == "exp_v4_5":
        assert len(ues) == 160
        assert sum(1 for u in ues if u["ns3_subset"] == 1) == 80
        assert not any("restart" in ev["type"] for ev in tl["events"]), "Forbidden controller restart event!"
        u_0 = sum(1 for u in ues if u["join_sec"] <= 0.0 <= u["leave_sec"])
        u_149 = sum(1 for u in ues if u["join_sec"] <= 149.0 <= u["leave_sec"])
        u_400 = sum(1 for u in ues if u["join_sec"] <= 400.0 <= u["leave_sec"])
        u_850 = sum(1 for u in ues if u["join_sec"] <= 850.0 <= u["leave_sec"])
        assert (u_0, u_149, u_400, u_850) == (4, 12, 160, 8), f"Unexpected crowd counts: {(u_0, u_149, u_400, u_850)}"
        assert all(aps[f"AP{k}"]["ap_power_on"][t] == 0 for k in (5, 6) for t in range(240))
        assert all(aps[f"AP{k}"]["ap_power_on"][t] == 1 for k in (5, 6) for t in range(240, N_GRID))
        assert all(aps["AP3"]["ap_power_on"][t] == 1 for t in range(600))
        assert all(aps["AP3"]["ap_power_on"][t] == 0 for t in range(600, N_GRID))
        # AP3 failover within < 1.0 s
        ap3_ues = [u for u in ues if u["ap_assoc"][0][1] == 3 and u["join_sec"] < 600.0 < u["leave_sec"]]
        assert len(ap3_ues) > 0
        for u in ap3_ues:
            assert len(u["ap_assoc"]) == 2
            t_fo, tgt = u["ap_assoc"][1]
            assert 600.0 < t_fo < 601.0 and tgt in (2, 4)
        # 3 outlier UEs on AP1 during [450, 585]
        outliers = [u for u in ues if u["outlier"] is not None]
        assert len(outliers) == 3
        for u in outliers:
            assert _active_ap_at(u, 500.0) == 1
            t0, t1, loss = u["outlier"]
            assert t0 == 450.0 and t1 == 585.0 and 0.95 <= loss <= 1.00


def verify_crn_determinism_and_isolation() -> None:
    """Verify exact SHA-256 re-generation determinism and independent domain RNG seeds."""
    # 1. Domain RNG isolation: verify distinct 256-bit seeds & non-interference
    rngs_a, seeds_a = derive_rngs("exp_v4_1", 101)
    rngs_b, seeds_b = derive_rngs("exp_v4_1", 101)
    assert len(set(seeds_a.values())) == len(RNG_DOMAINS)
    # Perturb rng_mob heavily in rngs_b; rng_rf, rng_crowd, rng_vbr must stay bit-exact
    _ = rngs_b["rng_mob"].normal(size=10000)
    for dom in ("rng_rf", "rng_crowd", "rng_vbr"):
        assert rngs_a[dom].random() == rngs_b[dom].random(), f"RNG domain {dom} perturbed!"

    # 2. Exact SHA-256 match against on-disk JSON across all 5 experiments (waves 1..3 sample + 130)
    checked = 0
    for exp_id in EXPECTED_EXPS:
        builder = BUILDERS[exp_id]
        for seed in (101, 105, 110, 115, 130):
            disk_path = TIMELINES_DIR / exp_id / f"seed_{seed}.json"
            disk_sha = hashlib.sha256(disk_path.read_bytes()).hexdigest()
            regen_bytes = json.dumps(builder(seed), separators=(",", ":"), allow_nan=False).encode("utf-8")
            regen_sha = hashlib.sha256(regen_bytes).hexdigest()
            assert disk_sha == regen_sha, f"CRN SHA-256 mismatch for {exp_id} seed {seed}"
            checked += 1
    print(f"CRN determinism & RNG isolation verified ({checked} regenerated SHA-256 matches).")


def main() -> int:
    index_path = TIMELINES_DIR / "timeline_index.csv"
    assert index_path.exists(), f"Missing {index_path}"

    manifests: dict[str, dict[str, Any]] = {}
    for exp_id in EXPECTED_EXPS:
        manifests[exp_id] = validate_manifest(exp_id, TIMELINES_DIR / f"{exp_id}_manifest.json")

    with index_path.open("r", encoding="utf-8") as fh:
        rows = list(csv.DictReader(fh))
    assert len(rows) == 150, f"Expected 150 rows in timeline_index.csv, got {len(rows)}"

    seen_pairs: set[tuple[str, int]] = set()
    total_bytes = 0
    for row in rows:
        exp_id = row["exp_id"]
        seed = int(row["seed"])
        assert exp_id in EXPECTED_EXPS
        assert seed in SEEDS
        seen_pairs.add((exp_id, seed))

        seed_path = TIMELINES_DIR / row["json_relpath"]
        assert seed_path.exists(), f"Missing seed file: {seed_path}"
        raw = seed_path.read_bytes()
        total_bytes += len(raw)

        assert int(row["file_bytes"]) == len(raw)
        disk_sha = hashlib.sha256(raw).hexdigest()
        assert row["sha256"] == disk_sha, f"CSV SHA mismatch for {exp_id} seed {seed}"

        tl = json.loads(raw.decode("utf-8"))
        spread = validate_seed_common(tl, manifests[exp_id], raw)
        assert abs(spread - float(row["spatial_spread"])) < 1e-6
        validate_scenario_specific(exp_id, tl)

    assert len(seen_pairs) == 150
    assert total_bytes <= MAX_TOTAL_BYTES, f"Total size {total_bytes} exceeds {MAX_TOTAL_BYTES}"

    verify_crn_determinism_and_isolation()
    print(
        f"ALL VALIDATION CHECKS PASSED: 5 manifests, 150 seed JSONs, "
        f"total size = {total_bytes / (1024 * 1024):.2f} MiB."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
