#!/usr/bin/env python3
"""Deterministic Common-Random-Number (CRN) timeline generator for Version 4 (Task 6-v4).

Generates 5 standardized 900-second (15-minute post-warmup) scenario manifests,
150 per-seed timeline JSON files (5 experiments x 30 seeds: 101..130), and a
summary index CSV under scenarios_v4/timelines/.
"""

from __future__ import annotations

import csv
import hashlib
import json
import math
from pathlib import Path
from typing import Any

import numpy as np

BASE_DIR = Path(__file__).resolve().parent
TIMELINES_DIR = BASE_DIR / "timelines"

WARMUP_SEC = 15.0
SIM_SEC = 900.0
DT_GRID_SEC = 1.0
N_GRID = 901
SIX_CHAPTERS = [
    [0, 150],
    [150, 300],
    [300, 450],
    [450, 600],
    [600, 750],
    [750, 900],
]
CHAPTER_LABELS = ["P1", "P2", "P3", "P4", "P5", "P6"]
SEEDS = list(range(101, 131))
RNG_DOMAINS = ("rng_mob", "rng_rf", "rng_crowd", "rng_vbr")

# ITU-T G.652.D single-mode fiber refractive index n_eff ~ 1.468 -> v_prop ~ 204.21 m/us
FIBER_PROP_M_PER_US = 204.21

CANONICAL_ARCHITECTURES: list[dict[str, Any]] = [
    {"canonical_slot": 1, "id": "bx_sdn_vnf", "display_name": "Bx-SDN (VNF)"},
    {"canonical_slot": 2, "id": "bx_sdn_cooperative", "display_name": "Bx-SDN (Cooperative)"},
    {"canonical_slot": 3, "id": "edge_only_sdn_drop", "display_name": "Edge-Only SDN Drop"},
    {"canonical_slot": 4, "id": "unprotected_multicast", "display_name": "Unprotected Multicast"},
    {"canonical_slot": 5, "id": "oracle_static_fec", "display_name": "Oracle Static FEC"},
    {"canonical_slot": 6, "id": "airtime_matched_static_fec", "display_name": "Airtime-Matched Static FEC"},
    {"canonical_slot": 7, "id": "sender_adaptive_fec", "display_name": "Sender-Adaptive FEC"},
    {"canonical_slot": 8, "id": "safec_layered_igmp", "display_name": "Receiver-Driven Layered FEC (SAFEC)"},
    {"canonical_slot": 9, "id": "in_ap_m2u", "display_name": "In-AP M2U"},
    {
        "canonical_slot": 10,
        "id": "per_layer_per_ap_vlan",
        "display_name": "Per-Layer 802.1Q VLANs / Per-AP 802.1Q VLANs",
        "variants": [
            {"id": "per_layer_vlan", "display_name": "Per-Layer 802.1Q VLANs"},
            {"id": "per_ap_static_vlan", "display_name": "Per-AP 802.1Q VLANs"},
        ],
    },
    {
        "canonical_slot": 11,
        "id": "norm_hybrid_nack",
        "display_name": "RFC 5740 NORM / Hybrid Unicast NACK",
        "variants": [
            {"id": "rfc5740_norm", "display_name": "RFC 5740 NORM"},
            {"id": "hybrid_unicast_nack", "display_name": "Hybrid Unicast NACK"},
        ],
    },
    {
        "canonical_slot": 12,
        "id": "ieee80211aa_gcr",
        "display_name": "802.11aa GCR-UR / 802.11aa GCR-BA",
        "variants": [
            {"id": "ieee80211aa_gcr_ur", "display_name": "802.11aa GCR-UR"},
            {"id": "ieee80211aa_gcr_ba", "display_name": "802.11aa GCR-BA"},
        ],
    },
]

ARCHITECTURE_VARIANTS: dict[str, str] = {
    "bx_sdn_vnf": "Bx-SDN (VNF)",
    "bx_sdn_cooperative": "Bx-SDN (Cooperative)",
    "edge_only_sdn_drop": "Edge-Only SDN Drop",
    "unprotected_multicast": "Unprotected Multicast",
    "oracle_static_fec": "Oracle Static FEC",
    "airtime_matched_static_fec": "Airtime-Matched Static FEC",
    "sender_adaptive_fec": "Sender-Adaptive FEC",
    "safec_layered_igmp": "Receiver-Driven Layered FEC (SAFEC)",
    "in_ap_m2u": "In-AP M2U",
    "per_layer_vlan": "Per-Layer 802.1Q VLANs",
    "per_ap_static_vlan": "Per-AP 802.1Q VLANs",
    "rfc5740_norm": "RFC 5740 NORM",
    "hybrid_unicast_nack": "Hybrid Unicast NACK",
    "ieee80211aa_gcr_ur": "802.11aa GCR-UR",
    "ieee80211aa_gcr_ba": "802.11aa GCR-BA",
}


def r3(val: float) -> float:
    """Round scalar float cleanly to 3 decimal places."""
    return round(float(val), 3)


def clamp_d_int(val: float) -> float:
    return r3(min(0.45, max(0.0, val)))


def clamp_t_on(val: float) -> float:
    return r3(min(15.0, max(3.008, val)))


def derive_domain_seed(exp_id: str, seed: int, domain: str) -> int:
    digest = hashlib.sha256(f"{exp_id}:{seed}:{domain}".encode("utf-8")).digest()
    return int.from_bytes(digest, "little")


def derive_rngs(exp_id: str, seed: int) -> tuple[dict[str, np.random.Generator], dict[str, int]]:
    """Derive isolated PCG64 RNG substreams per physical domain."""
    rngs: dict[str, np.random.Generator] = {}
    domain_seeds: dict[str, int] = {}
    for domain in RNG_DOMAINS:
        s_int = derive_domain_seed(exp_id, seed, domain)
        domain_seeds[domain] = s_int
        rngs[domain] = np.random.Generator(np.random.PCG64(s_int))
    return rngs, domain_seeds


def make_link(src: str, dst: str, rate_gbps: float, length_m: float) -> dict[str, Any]:
    return {
        "src": src,
        "dst": dst,
        "rate_gbps": rate_gbps,
        "length_m": r3(length_m),
        "prop_delay_us": r3(length_m / FIBER_PROP_M_PER_US),
        "fiber_type": "ITU-T G.652.D",
    }


def make_ap(
    ap_id: int,
    edge_switch: str,
    floor: int,
    room: str,
    x_m: float,
    y_m: float,
    z_m: float,
    channel: int,
    phy: str = "802.11ax",
) -> dict[str, Any]:
    return {
        "ap_id": ap_id,
        "name": f"AP{ap_id}",
        "edge_switch": edge_switch,
        "floor": floor,
        "room": room,
        "x_m": r3(x_m),
        "y_m": r3(y_m),
        "z_m": r3(z_m),
        "channel": channel,
        "phy": phy,
        "spatial_streams": 4,
        "tx_power_dbm": 20.0,
        "cca_threshold_dbm": -82.0,
    }


def build_base_manifest(
    exp_id: str,
    title: str,
    description: str,
    topology: dict[str, Any],
    streams: list[dict[str, Any]],
    scenario_params: dict[str, Any],
) -> dict[str, Any]:
    return {
        "schema_version": "4.0.0",
        "exp_id": exp_id,
        "title": title,
        "description": description,
        "horizon": {
            "warmup_sec": WARMUP_SEC,
            "sim_sec": SIM_SEC,
            "dt_grid_sec": DT_GRID_SEC,
            "n_grid_points": N_GRID,
            "six_chapters": SIX_CHAPTERS,
            "chapter_labels": CHAPTER_LABELS,
        },
        "crn": {
            "seeds_all": SEEDS,
            "seeds_ns3_waves": {
                "wave_1": list(range(101, 106)),
                "wave_2": list(range(106, 111)),
                "wave_3": list(range(111, 116)),
            },
            "seeds_matlab_n30": SEEDS,
            "rng_algorithm": "PCG64",
            "seed_derivation": "int.from_bytes(sha256(f'{exp_id}:{seed}:{domain}'.encode('utf-8')).digest(), 'little')",
            "domains": list(RNG_DOMAINS),
        },
        "architectures": CANONICAL_ARCHITECTURES,
        "architecture_variants": ARCHITECTURE_VARIANTS,
        "topology": topology,
        "streams": streams,
        "scenario_params": scenario_params,
    }


def build_manifests() -> dict[str, dict[str, Any]]:
    """Create the 5 standardized V4 scenario manifests."""
    manifests: dict[str, dict[str, Any]] = {}

    # ------------------------------------------------------------------
    # exp_v4_1: 12-switch TIA-942-B, 8 APs across 2 floors, 80 UEs, S=3
    # ------------------------------------------------------------------
    sw_1 = (
        [{"switch_id": f"Sw{i}", "tier": "core", "tcam_capacity": 4096} for i in (1, 2)]
        + [{"switch_id": f"Sw{i}", "tier": "aggregation", "tcam_capacity": 2048} for i in range(3, 7)]
        + [{"switch_id": f"Sw{i}", "tier": "edge", "tcam_capacity": 1024} for i in range(7, 13)]
    )
    links_1 = [
        make_link("Sw1", "Sw2", 2.5, 45.0),
        make_link("Sw1", "Sw3", 2.5, 110.0),
        make_link("Sw1", "Sw4", 2.5, 125.0),
        make_link("Sw2", "Sw5", 2.5, 130.0),
        make_link("Sw2", "Sw6", 2.5, 145.0),
        make_link("Sw1", "Sw5", 2.5, 150.0),
        make_link("Sw2", "Sw3", 2.5, 140.0),
        make_link("Sw3", "Sw7", 1.0, 85.0),
        make_link("Sw3", "Sw8", 1.0, 95.0),
        make_link("Sw4", "Sw9", 1.0, 90.0),
        make_link("Sw5", "Sw10", 1.0, 105.0),
        make_link("Sw5", "Sw11", 1.0, 115.0),
        make_link("Sw6", "Sw12", 1.0, 120.0),
        make_link("Sw7", "AP1", 1.0, 28.0),
        make_link("Sw8", "AP2", 1.0, 32.0),
        make_link("Sw9", "AP3", 1.0, 30.0),
        make_link("Sw9", "AP4", 1.0, 35.0),
        make_link("Sw10", "AP5", 1.0, 26.0),
        make_link("Sw10", "AP6", 1.0, 34.0),
        make_link("Sw11", "AP7", 1.0, 29.0),
        make_link("Sw12", "AP8", 1.0, 31.0),
    ]
    aps_1 = [
        make_ap(1, "Sw7", 1, "Auditorium-West", 18.0, 17.5, 3.2, 36),
        make_ap(2, "Sw8", 1, "Auditorium-East", 42.0, 17.5, 3.2, 40),
        make_ap(3, "Sw9", 1, "Atrium-West", 68.0, 17.5, 3.2, 44),
        make_ap(4, "Sw9", 1, "Atrium-East", 88.0, 17.5, 3.2, 48),
        make_ap(5, "Sw10", 2, "Seminar-West", 25.0, 17.5, 6.7, 52),
        make_ap(6, "Sw10", 2, "Seminar-East", 52.0, 17.5, 6.7, 56),
        make_ap(7, "Sw11", 2, "Lab", 90.0, 17.5, 6.7, 100),
        make_ap(8, "Sw12", 2, "Cafe", 122.0, 17.5, 6.7, 149),
    ]
    streams_1 = [
        {
            "stream_id": 1,
            "name": "Lecture-HD-Video",
            "workload_type": "live_video",
            "payload_bytes": 1316,
            "S_sym_bytes": 188,
            "m_pack": 7,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 4.5,
            "active_window_sec": [0.0, 900.0],
        },
        {
            "stream_id": 2,
            "name": "Interactive-Slides-Feed",
            "workload_type": "interactive_media",
            "payload_bytes": 800,
            "S_sym_bytes": 200,
            "m_pack": 4,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 2.0,
            "active_window_sec": [0.0, 900.0],
        },
        {
            "stream_id": 3,
            "name": "Campus-Telemetry-Carousel",
            "workload_type": "data_carousel",
            "payload_bytes": 1000,
            "S_sym_bytes": 200,
            "m_pack": 5,
            "T_w_sec": 0.25,
            "eps_blk": 1e-4,
            "gamma_target": 0.95,
            "nominal_mbps": 1.2,
            "active_window_sec": [0.0, 900.0],
        },
    ]
    manifests["exp_v4_1"] = build_base_manifest(
        "exp_v4_1",
        "Campus Lecture Changeover, Multi-Floor Roaming, & Vacated-AP Pruning",
        "12-switch ANSI/TIA-942-B 3-tier campus with 8 802.11ax 4x4 APs across 2 floors, 80 UEs, lecture egress vacating AP1-2 by t=360s, and staggered hidden/exposed interference.",
        {
            "fabric_type": "ANSI/TIA-942-B 3-tier campus",
            "building_dims_m": [140.0, 35.0, 7.0],
            "floors": 2,
            "switches": sw_1,
            "links": links_1,
            "aps": aps_1,
            "n_ues": 80,
            "wan_link": None,
            "scaling_metadata": None,
        },
        streams_1,
        {
            "igmp_v3_timeout_sec": 260.0,
            "bx_sdn_lease_prune_sec": 18.0,
            "lecture_end_sec": 300.0,
            "auditorium_vacated_by_sec": 360.0,
            "walk_speed_mps": {"mean": 1.1, "std": 0.2},
            "post_roam_split": {"Seminar_AP5_6": 32, "Cafe_AP8": 24, "Lab_AP7": 24},
        },
    )

    # ------------------------------------------------------------------
    # exp_v4_2: Clos leaf-spine (2 spines + 4 leaves = 6 switches), 8 APs, 80 UEs, S=4
    # ------------------------------------------------------------------
    sw_2 = (
        [{"switch_id": f"Sw{i}", "tier": "spine", "tcam_capacity": 4096} for i in (1, 2)]
        + [{"switch_id": f"Sw{i}", "tier": "leaf", "tcam_capacity": 2048} for i in range(3, 7)]
    )
    links_2 = []
    for sp in ("Sw1", "Sw2"):
        for idx, lf in enumerate(("Sw3", "Sw4", "Sw5", "Sw6")):
            links_2.append(make_link(sp, lf, 2.5, 95.0 + 15.0 * idx))
    ap_leaf_map_2 = [
        (1, "Sw3", 10.0, 36),
        (2, "Sw3", 30.0, 40),
        (3, "Sw4", 50.0, 44),
        (4, "Sw4", 70.0, 48),
        (5, "Sw5", 90.0, 52),
        (6, "Sw5", 110.0, 56),
        (7, "Sw6", 130.0, 100),
        (8, "Sw6", 150.0, 149),
    ]
    aps_2 = []
    for ap_id, lf, x_m, ch in ap_leaf_map_2:
        links_2.append(make_link(lf, f"AP{ap_id}", 1.0, 25.0 + ap_id * 2.0))
        aps_2.append(make_ap(ap_id, lf, 1, f"Wing-Room-{ap_id}", x_m, 20.0, 3.2, ch))
    streams_2 = [
        {
            "stream_id": i,
            "name": f"Campus-HD-Stream-{i}",
            "workload_type": "live_video",
            "payload_bytes": 1200,
            "S_sym_bytes": 200,
            "m_pack": 6,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 4.5,
            "active_window_sec": [0.0, 900.0],
        }
        for i in range(1, 5)
    ]
    manifests["exp_v4_2"] = build_base_manifest(
        "exp_v4_2",
        "\"One Bad Room\" Multi-AP Leaf-Spine Scaling & Rotating Hidden Interferers",
        "Clos leaf-spine (2 spines, 4 leaves) serving 8 802.11ax 4x4 APs (80 UEs, 4 streams x 4.5 Mbps) with rotating hidden/exposed OBSS interferers while 6-7 APs stay clean.",
        {
            "fabric_type": "Clos leaf-spine",
            "building_dims_m": [160.0, 40.0, 3.5],
            "floors": 1,
            "switches": sw_2,
            "links": links_2,
            "aps": aps_2,
            "n_ues": 80,
            "wan_link": None,
            "scaling_metadata": {
                "A_sweep": [4, 8, 16, 32, 64],
                "leaf_count_sweep": [2, 4, 8, 16, 32],
                "ues_per_ap": 10,
            },
        },
        streams_2,
        {
            "clean_aps_min_count": 6,
            "clean_d_int_max": 0.025,
            "mobile_hotspot_window_sec": [300.0, 450.0],
            "lull_window_sec": [600.0, 660.0],
        },
    )

    # ------------------------------------------------------------------
    # exp_v4_3: 80 ms WAN RTT to VNF (10.1.0.40), 7-switch TIA-942, 4 APs, 48 UEs, S=2
    # ------------------------------------------------------------------
    sw_3 = (
        [{"switch_id": "Sw1", "tier": "core", "tcam_capacity": 4096}]
        + [{"switch_id": f"Sw{i}", "tier": "aggregation", "tcam_capacity": 2048} for i in (2, 3)]
        + [{"switch_id": f"Sw{i}", "tier": "edge", "tcam_capacity": 1024} for i in range(4, 8)]
    )
    links_3 = [
        make_link("Sw1", "Sw2", 2.5, 90.0),
        make_link("Sw1", "Sw3", 2.5, 95.0),
        make_link("Sw2", "Sw4", 1.0, 75.0),
        make_link("Sw2", "Sw5", 1.0, 85.0),
        make_link("Sw3", "Sw6", 1.0, 80.0),
        make_link("Sw3", "Sw7", 1.0, 90.0),
        make_link("Sw4", "AP1", 1.0, 25.0),
        make_link("Sw5", "AP2", 1.0, 28.0),
        make_link("Sw6", "AP3", 1.0, 26.0),
        make_link("Sw7", "AP4", 1.0, 30.0),
    ]
    aps_3 = [
        make_ap(1, "Sw4", 1, "Studio-A", 15.0, 17.5, 3.2, 36, phy="802.11ax"),
        make_ap(2, "Sw5", 1, "Studio-B", 45.0, 17.5, 3.2, 44, phy="802.11ax"),
        make_ap(3, "Sw6", 1, "Studio-C", 75.0, 17.5, 3.2, 100, phy="802.11ac"),
        make_ap(4, "Sw7", 1, "Studio-D", 105.0, 17.5, 3.2, 149, phy="802.11ac"),
    ]
    streams_3 = [
        {
            "stream_id": 1,
            "name": "Remote-Live-VBR-Broadcast",
            "workload_type": "vbr_broadcast",
            "payload_bytes": 800,
            "S_sym_bytes": 200,
            "m_pack": 4,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 8.0,
            "schedule_mbps": {
                "P1": 3.2,
                "P2": 12.8,
                "P3": 3.6,
                "P4": 13.6,
                "P5": "4.0<->11.5",
                "P6": 3.4,
            },
            "rs256_raptorq_threshold_syms": 255,
            "active_window_sec": [0.0, 900.0],
        },
        {
            "stream_id": 2,
            "name": "Steady-Telemetry-Feed",
            "workload_type": "telemetry",
            "payload_bytes": 800,
            "S_sym_bytes": 200,
            "m_pack": 4,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 2.0,
            "active_window_sec": [0.0, 900.0],
        },
    ]
    manifests["exp_v4_3"] = build_base_manifest(
        "exp_v4_3",
        "Remote Live Broadcaster Over 80 ms ITU-T G.652.D Metro WAN + VBR Scene Shifts & Hidden Bursts",
        "Remote black-box broadcaster across an 80.0 ms RTT metro WAN to campus-edge VNF (10.1.0.40) feeding 7-switch TIA-942 fabric and 4 APs (48 UEs), with 3.2-13.6 Mbps VBR scene transitions and 35 s hidden-AP bursts on AP2.",
        {
            "fabric_type": "ANSI/TIA-942-B 3-tier + Metro WAN",
            "building_dims_m": [120.0, 35.0, 3.5],
            "floors": 1,
            "switches": sw_3,
            "links": links_3,
            "aps": aps_3,
            "n_ues": 48,
            "wan_link": {
                "rtt_ms": 80.0,
                "one_way_delay_ms": 40.0,
                "vnf_host_ip": "10.1.0.40",
                "fiber_standard": "ITU-T G.652.D",
                "rate_gbps": 2.5,
            },
            "scaling_metadata": None,
        },
        streams_3,
        {
            "ap2_burst_starts_sec": [60.0, 210.0, 360.0, 510.0, 660.0, 810.0],
            "ap2_burst_duration_sec": 35.0,
            "ap2_burst_d_int": 0.40,
            "ap2_burst_t_on_ms": 8.0,
        },
    )

    # ------------------------------------------------------------------
    # exp_v4_4: 7-switch TIA-942, 4 APs, 64 UEs, S = 2 -> 4 -> 8 -> 4 -> 2 (overload)
    # ------------------------------------------------------------------
    sw_4 = sw_3
    links_4 = links_3
    aps_4 = [
        make_ap(1, "Sw4", 1, "Zone-1", 15.0, 17.5, 3.2, 36),
        make_ap(2, "Sw5", 1, "Zone-2", 45.0, 17.5, 3.2, 44),
        make_ap(3, "Sw6", 1, "Zone-3", 75.0, 17.5, 3.2, 100),
        make_ap(4, "Sw7", 1, "Zone-4", 105.0, 17.5, 3.2, 149),
    ]
    streams_4 = [
        {
            "stream_id": 1,
            "name": "Digital-Twin-Sync",
            "workload_type": "digital_twin",
            "payload_bytes": 128,
            "S_sym_bytes": 128,
            "m_pack": 10,
            "T_w_sec": 0.1,
            "eps_blk": 1e-4,
            "gamma_target": 0.95,
            "nominal_mbps": 1.2,
            "active_window_sec": [0.0, 900.0],
        },
        {
            "stream_id": 2,
            "name": "V2X-LiDAR-Telemetry",
            "workload_type": "v2x_lidar",
            "payload_bytes": 200,
            "S_sym_bytes": 200,
            "m_pack": 5,
            "T_w_sec": 0.1,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 0.8,
            "active_window_sec": [0.0, 900.0],
        },
        {
            "stream_id": 3,
            "name": "Live-VBR-HD-Video-1",
            "workload_type": "live_video",
            "payload_bytes": 800,
            "S_sym_bytes": 200,
            "m_pack": 4,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 4.5,
            "active_window_sec": [90.0, 810.0],
        },
        {
            "stream_id": 4,
            "name": "Live-VBR-HD-Video-2",
            "workload_type": "live_video",
            "payload_bytes": 800,
            "S_sym_bytes": 200,
            "m_pack": 4,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 4.5,
            "active_window_sec": [90.0, 810.0],
        },
    ] + [
        {
            "stream_id": i,
            "name": f"Edge-AI-Model-Carousel-{i - 4}",
            "workload_type": "ai_model_carousel",
            "payload_bytes": 1400,
            "S_sym_bytes": 200,
            "m_pack": 7,
            "T_w_sec": 0.25,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 4.0,
            "fec_code": "RaptorQ",
            "k_sym_gt_255": True,
            "active_window_sec": [225.0, 600.0],
        }
        for i in range(5, 9)
    ]
    manifests["exp_v4_4"] = build_base_manifest(
        "exp_v4_4",
        "Multi-Service Smart-Campus Overload (S = 2 -> 8 -> 3) & Unicast Floor Survival",
        "7-switch TIA-942 fabric feeding 4 APs (64 UEs) with mixed Digital Twin, V2X LiDAR, VBR HD Video, and 4 Edge AI Model Carousels under simultaneous exposed contention and asymmetric hidden bursts.",
        {
            "fabric_type": "ANSI/TIA-942-B 3-tier",
            "building_dims_m": [120.0, 35.0, 3.5],
            "floors": 1,
            "switches": sw_4,
            "links": links_4,
            "aps": aps_4,
            "n_ues": 64,
            "wan_link": None,
            "scaling_metadata": None,
        },
        streams_4,
        {
            "unicast_tcp_floor_pct": 20.0,
            "interference_window_sec": [180.0, 630.0],
            "exposed_d_int": 0.28,
            "hidden_d_int": 0.34,
            "clean_aps": [1, 2],
            "stressed_aps": [3, 4],
        },
    )

    # ------------------------------------------------------------------
    # exp_v4_5: 9-switch TIA-942, 6 APs (AP5-6 initially off), U=4->160->8, S=3
    # ------------------------------------------------------------------
    sw_5 = (
        [{"switch_id": f"Sw{i}", "tier": "core", "tcam_capacity": 4096} for i in (1, 2)]
        + [{"switch_id": f"Sw{i}", "tier": "aggregation", "tcam_capacity": 2048} for i in (3, 4, 5)]
        + [{"switch_id": f"Sw{i}", "tier": "edge", "tcam_capacity": 1024} for i in (6, 7, 8, 9)]
    )
    links_5 = [
        make_link("Sw1", "Sw2", 2.5, 40.0),
        make_link("Sw1", "Sw3", 2.5, 95.0),
        make_link("Sw1", "Sw4", 2.5, 110.0),
        make_link("Sw2", "Sw4", 2.5, 105.0),
        make_link("Sw2", "Sw5", 2.5, 120.0),
        make_link("Sw3", "Sw6", 1.0, 70.0),
        make_link("Sw3", "Sw7", 1.0, 80.0),
        make_link("Sw4", "Sw8", 1.0, 75.0),
        make_link("Sw5", "Sw9", 1.0, 85.0),
        make_link("Sw6", "AP1", 1.0, 22.0),
        make_link("Sw6", "AP2", 1.0, 26.0),
        make_link("Sw7", "AP3", 1.0, 24.0),
        make_link("Sw8", "AP4", 1.0, 28.0),
        make_link("Sw9", "AP5", 1.0, 32.0),
        make_link("Sw9", "AP6", 1.0, 35.0),
    ]
    aps_5 = [
        make_ap(1, "Sw6", 1, "Main-Hall-NW", 20.0, 12.0, 4.5, 36),
        make_ap(2, "Sw6", 1, "Main-Hall-SW", 35.0, 28.0, 4.5, 40),
        make_ap(3, "Sw7", 1, "Main-Hall-Center", 50.0, 20.0, 4.5, 44),
        make_ap(4, "Sw8", 1, "Main-Hall-East", 65.0, 20.0, 4.5, 48),
        make_ap(5, "Sw9", 1, "Overflow-Concession", 88.0, 26.0, 4.5, 52),
        make_ap(6, "Sw9", 1, "Overflow-Balcony", 92.0, 12.0, 4.5, 100),
    ]
    streams_5 = [
        {
            "stream_id": 1,
            "name": "Auditorium-Main-4K-Downscale",
            "workload_type": "live_video",
            "payload_bytes": 1200,
            "S_sym_bytes": 200,
            "m_pack": 6,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 4.0,
            "active_window_sec": [0.0, 900.0],
        },
        {
            "stream_id": 2,
            "name": "Auditorium-Signage-Slides",
            "workload_type": "interactive_media",
            "payload_bytes": 800,
            "S_sym_bytes": 200,
            "m_pack": 4,
            "T_w_sec": 0.2,
            "eps_blk": 1e-3,
            "gamma_target": 0.95,
            "nominal_mbps": 3.0,
            "active_window_sec": [0.0, 900.0],
        },
        {
            "stream_id": 3,
            "name": "Auditorium-Telemetry-Stream",
            "workload_type": "telemetry",
            "payload_bytes": 600,
            "S_sym_bytes": 200,
            "m_pack": 3,
            "T_w_sec": 0.2,
            "eps_blk": 1e-4,
            "gamma_target": 0.95,
            "nominal_mbps": 1.5,
            "active_window_sec": [0.0, 900.0],
        },
    ]
    manifests["exp_v4_5"] = build_base_manifest(
        "exp_v4_5",
        "Auditorium Flash-Crowd Lifecycle (U = 4 -> 160 -> 8), Overflow AP Power-On/Failure, Outlier Nodes, & ET-UDP vs RTCP-XR",
        "9-switch TIA-942 fabric with 6 APs (overflow AP5-6 power on at t=240s; AP3 fails at t=600s), flash-crowd ramp U=4->160->8, 3 outlier UEs on AP1 [450,585]s, and zero controller restarts.",
        {
            "fabric_type": "ANSI/TIA-942-B 3-tier",
            "building_dims_m": [110.0, 40.0, 6.0],
            "floors": 1,
            "switches": sw_5,
            "links": links_5,
            "aps": aps_5,
            "n_ues": 160,
            "wan_link": None,
            "scaling_metadata": {
                "et_udp_k_target": 30,
                "rtcp_xr_report_bytes": 96,
                "ns3_fast_matched_ue_count": 80,
                "full_cohort_ue_count": 160,
            },
        },
        streams_5,
        {
            "controller_restart_events": 0,
            "overflow_aps_power_on_sec": 240.0,
            "concession_burst_start_sec": 270.0,
            "outlier_window_sec": [450.0, 585.0],
            "outlier_count": 3,
            "ap3_power_off_sec": 600.0,
            "ap3_failover_max_sec": 1.0,
        },
    )

    return manifests


def _gauss_markov_room_trajectory(
    rng_mob: np.random.Generator,
    t_wps: list[float],
    cx: float,
    cy: float,
    rx: float,
    ry: float,
    z_m: float,
    alpha: float = 0.75,
    sigma_pos: float = 0.45,
) -> tuple[list[float], list[float], list[float]]:
    """Generate a smooth bounded 3D Gauss-Markov drift inside an AP's coverage box."""
    x0 = float(np.clip(cx + rng_mob.uniform(-rx, rx), cx - rx, cx + rx))
    y0 = float(np.clip(cy + rng_mob.uniform(-ry, ry), cy - ry, cy + ry))
    xs, ys, zs = [r3(x0)], [r3(y0)], [r3(z_m)]
    vx, vy = 0.0, 0.0
    x, y = x0, y0
    for idx in range(1, len(t_wps)):
        dt = max(1.0, t_wps[idx] - t_wps[idx - 1])
        step_scale = min(1.0, dt / 15.0)
        vx = alpha * vx + (1.0 - alpha) * rng_mob.normal(0.0, 0.15)
        vy = alpha * vy + (1.0 - alpha) * rng_mob.normal(0.0, 0.15)
        x = float(np.clip(x + vx * step_scale + rng_mob.normal(0.0, sigma_pos * step_scale), cx - rx, cx + rx))
        y = float(np.clip(y + vy * step_scale + rng_mob.normal(0.0, sigma_pos * step_scale), cy - ry, cy + ry))
        xs.append(r3(x))
        ys.append(r3(y))
        zs.append(r3(z_m))
    return xs, ys, zs


def _interp_1d(t_wps: list[float], vals: list[float], t: float) -> float:
    if t <= t_wps[0]:
        return vals[0]
    if t >= t_wps[-1]:
        return vals[-1]
    for i in range(1, len(t_wps)):
        if t <= t_wps[i]:
            w = (t - t_wps[i - 1]) / (t_wps[i] - t_wps[i - 1])
            return vals[i - 1] + w * (vals[i] - vals[i - 1])
    return vals[-1]


def build_exp_v4_1(seed: int) -> dict[str, Any]:
    rngs, domain_seeds = derive_rngs("exp_v4_1", seed)
    rng_mob, rng_rf, rng_crowd, rng_vbr = (
        rngs["rng_mob"],
        rngs["rng_rf"],
        rngs["rng_crowd"],
        rngs["rng_vbr"],
    )

    # 1. Per-AP 901-point RF grid (rng_rf only)
    ap_timelines: dict[str, Any] = {}
    for ap_id in range(1, 9):
        d_int = [0.0] * N_GRID
        t_on = [3.5] * N_GRID
        cca = [0] * N_GRID
        pwr = [1] * N_GRID
        for t in range(N_GRID):
            base_d = 0.01
            base_ton = 3.5
            base_cca = 0
            if ap_id == 7:
                if 90 <= t < 210:
                    base_d, base_ton = 0.18, 6.5
                elif 210 <= t < 450:
                    base_d, base_ton = 0.38, 12.0
                elif 450 <= t < 540:
                    base_d, base_ton = 0.15, 5.5
                else:
                    base_d, base_ton = 0.02, 3.6
            elif ap_id == 8 and 600 <= t < 780:
                base_d, base_ton, base_cca = 0.34, 9.0, 0
            elif ap_id == 5 and 600 <= t < 780:
                base_d, base_ton, base_cca = 0.22, 6.5, 1
            jitter_d = float(rng_rf.normal(0.0, 0.008 if base_d > 0.05 else 0.002))
            jitter_ton = float(rng_rf.normal(0.0, 0.35 if base_d > 0.05 else 0.15))
            val_d = base_d + jitter_d
            if base_d <= 0.02:
                val_d = min(0.02, max(0.003, val_d))
            d_int[t] = clamp_d_int(val_d)
            t_on[t] = clamp_t_on(base_ton + jitter_ton)
            cca[t] = base_cca
        ap_timelines[f"AP{ap_id}"] = {
            "ap_id": ap_id,
            "d_int": d_int,
            "T_on_ms": t_on,
            "cca_sensed": cca,
            "ap_power_on": pwr,
        }

    # 2. Per-flow 901-point grid (rng_vbr only)
    flow_specs = [(1, 4.5, 0.22), (2, 2.0, 0.08), (3, 1.2, 0.04)]
    flow_timelines: dict[str, Any] = {}
    for sid, nom, sig in flow_specs:
        br = [r3(max(0.2, nom + float(rng_vbr.normal(0.0, sig)))) for _ in range(N_GRID)]
        flow_timelines[f"S{sid}"] = {
            "stream_id": sid,
            "bitrate_mbps": br,
            "active": [1] * N_GRID,
        }

    # 3. Crowd AP assignment choices (rng_crowd only)
    aud_order = rng_crowd.permutation(56)
    seminar_set = set(int(i) for i in aud_order[:32])
    seminar_split_half = {int(i): (idx % 2 == 0) for idx, i in enumerate(aud_order[:32])}

    # 4. UE trajectories (rng_mob only)
    # Stationary t_wp grid [0..300] step 60, [300..450] step 5, [450..900] step 60
    roam_t_wp = [0.0, 60.0, 120.0, 180.0, 240.0, 300.0] + [float(t) for t in range(305, 455, 5)] + [float(t) for t in range(510, 960, 60)]
    # Ensure exact 900.0 endpoint
    roam_t_wp[-1] = 900.0
    lab_t_wp = [float(t) for t in range(0, 901, 30)]

    ues: list[dict[str, Any]] = []
    # 56 Auditorium UEs (28 AP1, 28 AP2)
    for i in range(56):
        ue_id = i + 1
        init_ap = 1 if i < 28 else 2
        cx_start = 18.0 if init_ap == 1 else 42.0
        x0 = float(np.clip(cx_start + rng_mob.uniform(-10.0, 10.0), 8.0, 52.0))
        y0 = float(np.clip(17.5 + rng_mob.uniform(-12.5, 12.5), 4.0, 31.0))
        z0 = 1.2

        # Speed 1.1 +- 0.2 m/s, guaranteed >= 0.94 so even x=8 exits AP1-2 before t=360s
        speed = float(np.clip(1.1 + rng_mob.normal(0.0, 0.2), 0.94, 1.50))
        # Destination: Seminar AP5/6 or Cafe AP8
        if i in seminar_set:
            dest_ap = 5 if seminar_split_half[i] else 6
            dest_x = (25.0 if dest_ap == 5 else 52.0) + rng_mob.uniform(-10.0, 10.0)
            dest_y = 17.5 + rng_mob.uniform(-11.0, 11.0)
        else:
            dest_ap = 8
            dest_x = 122.0 + rng_mob.uniform(-11.0, 11.0)
            dest_y = 17.5 + rng_mob.uniform(-11.0, 11.0)
        dest_x = float(np.clip(dest_x, 12.0, 134.0))
        dest_y = float(np.clip(dest_y, 5.0, 30.0))

        # Waypoints during [300, 450]:
        # Phase A: walk east to Atrium/Stairs entrance (x_exit ~ 62..68, y ~ 13..22) by <= 355s
        atrium_x = 64.0 + rng_mob.uniform(0.0, 8.0)
        atrium_y = 17.5 + rng_mob.uniform(-5.0, 5.0)
        stair_x = 78.0 + rng_mob.uniform(0.0, 6.0)
        stair_y = 17.5 + rng_mob.uniform(-4.0, 4.0)

        # Build dense 1s simulation of 3D Gauss-Markov + waypoint drift during [300, 450]
        xs_all: list[float] = []
        ys_all: list[float] = []
        zs_all: list[float] = []

        # Precompute [300..450] at 1s steps using directed velocity + Gauss-Markov drift
        px, py, pz = x0, y0, z0
        roam_pts: dict[int, tuple[float, float, float]] = {300: (px, py, pz)}
        stage = 0  # 0: to atrium_x, 1: climb stairs to stair_x/z=4.7, 2: to dest
        arrived_time = 450.0
        for sec in range(301, 451):
            if stage == 0:
                tx, ty, tz = atrium_x, atrium_y, 1.2
                # Ensure AP1-2 completely vacated well before t=360s
                req_vx = max(speed, (58.0 - px) / max(1.0, 354.0 - sec)) if px < 58.0 else speed
            elif stage == 1:
                tx, ty, tz = stair_x, stair_y, 4.7
                req_vx = speed
            else:
                tx, ty, tz = dest_x, dest_y, 4.7
                req_vx = speed
            dx, dy, dz = tx - px, ty - py, tz - pz
            dist = math.sqrt(dx * dx + dy * dy + dz * dz)
            step_speed = max(speed, req_vx)
            if dist <= step_speed * 1.1:
                px, py, pz = tx, ty, tz
                if stage < 2:
                    stage += 1
                elif arrived_time == 450.0:
                    arrived_time = float(sec)
            else:
                ux, uy, uz = dx / dist, dy / dist, dz / dist
                jitter_x = float(rng_mob.normal(0.0, 0.08))
                jitter_y = float(rng_mob.normal(0.0, 0.08))
                px += ux * step_speed + jitter_x
                py += uy * step_speed + jitter_y
                pz += uz * step_speed
                px = float(np.clip(px, 6.0, 136.0))
                py = float(np.clip(py, 3.0, 32.0))
                pz = float(np.clip(pz, 1.2, 4.7))
            roam_pts[sec] = (px, py, pz)

        # Sample at roam_t_wp
        ap_assoc: list[list[Any]] = [[0.0, init_ap]]
        cur_ap = init_ap
        for tw in roam_t_wp:
            if tw < 300.0:
                jx = float(np.clip(x0 + rng_mob.normal(0.0, 0.25), 8.0, 52.0))
                jy = float(np.clip(y0 + rng_mob.normal(0.0, 0.25), 4.0, 31.0))
                xs_all.append(r3(jx))
                ys_all.append(r3(jy))
                zs_all.append(r3(1.2))
            elif tw <= 450.0:
                rx, ry, rz = roam_pts[int(tw)]
                xs_all.append(r3(rx))
                ys_all.append(r3(ry))
                zs_all.append(r3(rz))
            else:
                jx = float(np.clip(dest_x + rng_mob.normal(0.0, 0.35), 10.0, 136.0))
                jy = float(np.clip(dest_y + rng_mob.normal(0.0, 0.35), 4.0, 31.0))
                xs_all.append(r3(jx))
                ys_all.append(r3(jy))
                zs_all.append(r3(4.7))

        # Determine exact AP handoffs across [300..450] at 1s granularity
        for sec in range(301, 451):
            rx, _, rz = roam_pts[sec]
            if rz < 3.0:
                if rx < 30.0:
                    nxt = 1
                elif rx < 55.5:
                    nxt = 2
                elif rx < 77.0:
                    nxt = 3
                else:
                    nxt = 4
            else:
                if dest_ap in (5, 6):
                    if rx >= 64.0:
                        nxt = 4 if rz < 3.8 else 6
                    elif rx >= 38.5:
                        nxt = 6
                    else:
                        nxt = 5
                else:
                    if rx < 76.0:
                        nxt = 4
                    elif rx < 104.0:
                        nxt = 7
                    else:
                        nxt = 8
            if nxt != cur_ap:
                ap_assoc.append([float(sec), nxt])
                cur_ap = nxt
        if cur_ap != dest_ap:
            ap_assoc.append([450.0, dest_ap])

        ues.append(
            {
                "id": ue_id,
                "join_sec": 0.0,
                "leave_sec": 900.0,
                "ns3_subset": 1,
                "outlier": None,
                "t_wp": roam_t_wp,
                "x": xs_all,
                "y": ys_all,
                "z": zs_all,
                "ap_assoc": ap_assoc,
            }
        )

    # 24 Lab UEs on AP7 (x in [76, 104], y in [4, 31], z = 4.7)
    for i in range(24):
        ue_id = 57 + i
        xs, ys, zs = _gauss_markov_room_trajectory(rng_mob, lab_t_wp, 90.0, 17.5, 13.0, 12.5, 4.7)
        ues.append(
            {
                "id": ue_id,
                "join_sec": 0.0,
                "leave_sec": 900.0,
                "ns3_subset": 1,
                "outlier": None,
                "t_wp": lab_t_wp,
                "x": xs,
                "y": ys,
                "z": zs,
                "ap_assoc": [[0.0, 7]],
            }
        )

    events = [
        {"t_sec": 90.0, "type": "interference_step", "ap_id": 7, "d_int": 0.18, "cca_sensed": 0},
        {"t_sec": 210.0, "type": "interference_step", "ap_id": 7, "d_int": 0.38, "cca_sensed": 0},
        {"t_sec": 300.0, "type": "lecture_egress_start", "vacating_aps": [1, 2], "ue_count": 56},
        {"t_sec": 360.0, "type": "aps_vacated", "aps": [1, 2], "igmp_v3_timeout_sec": 260.0, "bx_sdn_prune_sec": 18.0},
        {"t_sec": 450.0, "type": "interference_step", "ap_id": 7, "d_int": 0.15, "cca_sensed": 0},
        {"t_sec": 450.0, "type": "roam_complete", "seminar_ues": 32, "cafe_ues": 24},
        {"t_sec": 540.0, "type": "interference_off", "ap_id": 7, "d_int": 0.01},
        {"t_sec": 600.0, "type": "interference_step", "ap_id": 8, "d_int": 0.34, "cca_sensed": 0},
        {"t_sec": 600.0, "type": "interference_step", "ap_id": 5, "d_int": 0.22, "cca_sensed": 1},
        {"t_sec": 780.0, "type": "recovery_clean", "aps": [5, 8], "d_int_max": 0.02},
    ]

    return {
        "schema_version": "4.0.0",
        "exp_id": "exp_v4_1",
        "seed": seed,
        "rng_domain_seeds": domain_seeds,
        "warmup_sec": WARMUP_SEC,
        "sim_sec": SIM_SEC,
        "dt_grid_sec": DT_GRID_SEC,
        "n_grid": N_GRID,
        "ap_timelines": ap_timelines,
        "flow_timelines": flow_timelines,
        "ues": ues,
        "events": events,
    }


def build_exp_v4_2(seed: int) -> dict[str, Any]:
    rngs, domain_seeds = derive_rngs("exp_v4_2", seed)
    rng_mob, rng_rf, rng_crowd, rng_vbr = (
        rngs["rng_mob"],
        rngs["rng_rf"],
        rngs["rng_crowd"],
        rngs["rng_vbr"],
    )

    ap_timelines: dict[str, Any] = {}
    for ap_id in range(1, 9):
        d_int = [0.015] * N_GRID
        t_on = [3.5] * N_GRID
        cca = [0] * N_GRID
        pwr = [1] * N_GRID
        for t in range(N_GRID):
            base_d = 0.015
            base_ton = 3.5
            base_cca = 0
            if t < 150:
                if ap_id == 1:
                    base_d, base_ton, base_cca = 0.35, 10.0, 0
            elif t < 300:
                if ap_id == 1:
                    base_d, base_ton, base_cca = 0.40, 11.5, 0
                elif ap_id == 3:
                    base_d, base_ton, base_cca = 0.26, 7.5, 1
            elif t < 450:
                if t <= 375:
                    alpha = 0.5 * (1.0 - math.cos(math.pi * (t - 300) / 75.0))
                    if ap_id == 3:
                        base_d = 0.36 * (1.0 - alpha) + 0.02 * alpha
                        base_ton = 9.5 * (1.0 - alpha) + 3.6 * alpha
                    elif ap_id == 4:
                        base_d = 0.02 * (1.0 - alpha) + 0.36 * alpha
                        base_ton = 3.6 * (1.0 - alpha) + 9.5 * alpha
                else:
                    beta = 0.5 * (1.0 - math.cos(math.pi * (t - 375) / 75.0))
                    if ap_id == 4:
                        base_d = 0.36 * (1.0 - beta) + 0.02 * beta
                        base_ton = 9.5 * (1.0 - beta) + 3.6 * beta
                    elif ap_id == 5:
                        base_d = 0.02 * (1.0 - beta) + 0.36 * beta
                        base_ton = 3.6 * (1.0 - beta) + 9.5 * beta
            elif t < 600:
                if ap_id == 8:
                    base_d, base_ton, base_cca = 0.42, 14.0, 0
            elif t < 750:
                if t >= 660:
                    if ap_id == 4:
                        base_d, base_ton, base_cca = 0.33, 9.5, 0
                    elif ap_id == 7:
                        base_d, base_ton, base_cca = 0.28, 8.5, 0
            jitter_d = float(rng_rf.normal(0.0, 0.006 if base_d > 0.03 else 0.002))
            jitter_ton = float(rng_rf.normal(0.0, 0.30 if base_d > 0.03 else 0.12))
            val_d = base_d + jitter_d
            if base_d <= 0.02:
                val_d = min(0.02, max(0.005, val_d))
            d_int[t] = clamp_d_int(val_d)
            t_on[t] = clamp_t_on(base_ton + jitter_ton)
            cca[t] = base_cca
        ap_timelines[f"AP{ap_id}"] = {
            "ap_id": ap_id,
            "d_int": d_int,
            "T_on_ms": t_on,
            "cca_sensed": cca,
            "ap_power_on": pwr,
        }

    flow_timelines: dict[str, Any] = {}
    for sid in range(1, 5):
        br = [r3(max(3.5, 4.5 + float(rng_vbr.normal(0.0, 0.12)))) for _ in range(N_GRID)]
        flow_timelines[f"S{sid}"] = {
            "stream_id": sid,
            "bitrate_mbps": br,
            "active": [1] * N_GRID,
        }

    t_wp = [float(t) for t in range(0, 901, 30)]
    ap_order = rng_crowd.permutation(80)
    ues: list[dict[str, Any]] = []
    for idx, u_num in enumerate(ap_order):
        ue_id = idx + 1
        ap_id = int(u_num // 10) + 1
        cx = 10.0 + (ap_id - 1) * 20.0
        xs, ys, zs = _gauss_markov_room_trajectory(rng_mob, t_wp, cx, 20.0, 8.5, 16.0, 1.2)
        ues.append(
            {
                "id": ue_id,
                "join_sec": 0.0,
                "leave_sec": 900.0,
                "ns3_subset": 1,
                "outlier": None,
                "t_wp": t_wp,
                "x": xs,
                "y": ys,
                "z": zs,
                "ap_assoc": [[0.0, ap_id]],
            }
        )

    events = [
        {"t_sec": 0.0, "type": "interference_step", "ap_id": 1, "d_int": 0.35, "cca_sensed": 0},
        {"t_sec": 150.0, "type": "interference_step", "ap_id": 1, "d_int": 0.40, "cca_sensed": 0},
        {"t_sec": 150.0, "type": "interference_step", "ap_id": 3, "d_int": 0.26, "cca_sensed": 1},
        {"t_sec": 300.0, "type": "mobile_hotspot_walk_start", "path_aps": [3, 4, 5], "peak_d_int": 0.36},
        {"t_sec": 375.0, "type": "mobile_hotspot_peak", "ap_id": 4, "d_int": 0.36},
        {"t_sec": 450.0, "type": "interference_step", "ap_id": 8, "d_int": 0.42, "cca_sensed": 0},
        {"t_sec": 600.0, "type": "campus_clean_lull", "d_int_max": 0.02},
        {"t_sec": 660.0, "type": "dual_burst", "aps": [4, 7], "d_int": [0.33, 0.28], "cca_sensed": 0},
        {"t_sec": 750.0, "type": "recovery_clean", "d_int": 0.015},
    ]

    return {
        "schema_version": "4.0.0",
        "exp_id": "exp_v4_2",
        "seed": seed,
        "rng_domain_seeds": domain_seeds,
        "warmup_sec": WARMUP_SEC,
        "sim_sec": SIM_SEC,
        "dt_grid_sec": DT_GRID_SEC,
        "n_grid": N_GRID,
        "ap_timelines": ap_timelines,
        "flow_timelines": flow_timelines,
        "ues": ues,
        "events": events,
    }


def build_exp_v4_3(seed: int) -> dict[str, Any]:
    rngs, domain_seeds = derive_rngs("exp_v4_3", seed)
    rng_mob, rng_rf, rng_crowd, rng_vbr = (
        rngs["rng_mob"],
        rngs["rng_rf"],
        rngs["rng_crowd"],
        rngs["rng_vbr"],
    )

    burst_starts = [60, 210, 360, 510, 660, 810]
    ap_timelines: dict[str, Any] = {}
    for ap_id in range(1, 5):
        d_int = [0.02] * N_GRID
        t_on = [3.6] * N_GRID
        cca = [0] * N_GRID
        pwr = [1] * N_GRID
        for t in range(N_GRID):
            base_d = 0.02 if ap_id != 2 else 0.02
            base_ton = 3.6
            if ap_id == 2 and any(bs <= t < bs + 35 for bs in burst_starts):
                base_d = 0.40
                base_ton = 8.0
            jitter_d = float(rng_rf.normal(0.0, 0.008 if base_d > 0.1 else 0.004))
            jitter_ton = float(rng_rf.normal(0.0, 0.25 if base_d > 0.1 else 0.15))
            val_d = base_d + jitter_d
            if base_d <= 0.04:
                val_d = min(0.04, max(0.01, val_d))
            d_int[t] = clamp_d_int(val_d)
            t_on[t] = clamp_t_on(base_ton + jitter_ton)
        ap_timelines[f"AP{ap_id}"] = {
            "ap_id": ap_id,
            "d_int": d_int,
            "T_on_ms": t_on,
            "cca_sensed": cca,
            "ap_power_on": pwr,
        }

    # Stream 1 dynamic VBR + Stream 2 steady 2.0 Mbps (rng_vbr only)
    br_s1 = [0.0] * N_GRID
    br_s2 = [0.0] * N_GRID
    for t in range(N_GRID):
        if t < 150:
            base = 3.2
        elif t < 300:
            base = 12.8
        elif t < 450:
            base = 3.6
        elif t < 600:
            base = 13.6
        elif t < 750:
            # Oscillates smoothly between 4.0 and 11.5 Mbps across P5
            base = 7.75 + 3.75 * math.sin(2.0 * math.pi * (t - 600) / 37.5)
        else:
            base = 3.4
        br_s1[t] = r3(max(1.5, base + float(rng_vbr.normal(0.0, 0.03 * base))))
        br_s2[t] = r3(max(1.0, 2.0 + float(rng_vbr.normal(0.0, 0.04))))

    flow_timelines = {
        "S1": {"stream_id": 1, "bitrate_mbps": br_s1, "active": [1] * N_GRID},
        "S2": {"stream_id": 2, "bitrate_mbps": br_s2, "active": [1] * N_GRID},
    }

    t_wp = [float(t) for t in range(0, 901, 30)]
    ap_order = rng_crowd.permutation(48)
    ues: list[dict[str, Any]] = []
    for idx, u_num in enumerate(ap_order):
        ue_id = idx + 1
        ap_id = int(u_num // 12) + 1
        cx = 15.0 + (ap_id - 1) * 30.0
        xs, ys, zs = _gauss_markov_room_trajectory(rng_mob, t_wp, cx, 17.5, 13.0, 14.0, 1.2)
        ues.append(
            {
                "id": ue_id,
                "join_sec": 0.0,
                "leave_sec": 900.0,
                "ns3_subset": 1,
                "outlier": None,
                "t_wp": t_wp,
                "x": xs,
                "y": ys,
                "z": zs,
                "ap_assoc": [[0.0, ap_id]],
            }
        )

    events: list[dict[str, Any]] = [
        {"t_sec": 150.0, "type": "vbr_scene_shift", "stream_id": 1, "bitrate_mbps": 12.8},
        {"t_sec": 300.0, "type": "vbr_scene_shift", "stream_id": 1, "bitrate_mbps": 3.6},
        {"t_sec": 450.0, "type": "vbr_scene_shift", "stream_id": 1, "bitrate_mbps": 13.6},
        {"t_sec": 600.0, "type": "vbr_oscillation_start", "stream_id": 1, "range_mbps": [4.0, 11.5]},
        {"t_sec": 750.0, "type": "vbr_scene_shift", "stream_id": 1, "bitrate_mbps": 3.4},
    ]
    for bs in burst_starts:
        events.append({"t_sec": float(bs), "type": "hidden_burst_start", "ap_id": 2, "d_int": 0.40, "duration_sec": 35.0})

    events.sort(key=lambda e: e["t_sec"])

    return {
        "schema_version": "4.0.0",
        "exp_id": "exp_v4_3",
        "seed": seed,
        "rng_domain_seeds": domain_seeds,
        "warmup_sec": WARMUP_SEC,
        "sim_sec": SIM_SEC,
        "dt_grid_sec": DT_GRID_SEC,
        "n_grid": N_GRID,
        "ap_timelines": ap_timelines,
        "flow_timelines": flow_timelines,
        "ues": ues,
        "events": events,
    }


def build_exp_v4_4(seed: int) -> dict[str, Any]:
    rngs, domain_seeds = derive_rngs("exp_v4_4", seed)
    rng_mob, rng_rf, rng_crowd, rng_vbr = (
        rngs["rng_mob"],
        rngs["rng_rf"],
        rngs["rng_crowd"],
        rngs["rng_vbr"],
    )

    ap_timelines: dict[str, Any] = {}
    for ap_id in range(1, 5):
        d_int = [0.015] * N_GRID
        t_on = [3.5] * N_GRID
        cca = [0] * N_GRID
        pwr = [1] * N_GRID
        for t in range(N_GRID):
            base_d, base_ton, base_cca = 0.015, 3.5, 0
            if 180 <= t < 630:
                if ap_id == 3:
                    if t < 360:
                        base_d, base_ton, base_cca = 0.28, 7.5, 1
                    else:
                        base_d, base_ton, base_cca = 0.34, 11.0, 0
                elif ap_id == 4:
                    if t < 450:
                        base_d, base_ton, base_cca = 0.34, 11.0, 0
                    else:
                        base_d, base_ton, base_cca = 0.28, 7.5, 1
            jitter_d = float(rng_rf.normal(0.0, 0.006 if base_d > 0.03 else 0.002))
            jitter_ton = float(rng_rf.normal(0.0, 0.25 if base_d > 0.03 else 0.12))
            val_d = base_d + jitter_d
            if base_d <= 0.02:
                val_d = min(0.02, max(0.005, val_d))
            d_int[t] = clamp_d_int(val_d)
            t_on[t] = clamp_t_on(base_ton + jitter_ton)
            cca[t] = base_cca
        ap_timelines[f"AP{ap_id}"] = {
            "ap_id": ap_id,
            "d_int": d_int,
            "T_on_ms": t_on,
            "cca_sensed": cca,
            "ap_power_on": pwr,
        }

    flow_defs = [
        (1, 1.2, 0.03, 0, 901),
        (2, 0.8, 0.02, 0, 901),
        (3, 4.5, 0.25, 90, 811),
        (4, 4.5, 0.25, 90, 811),
        (5, 4.0, 0.10, 225, 601),
        (6, 4.0, 0.10, 225, 601),
        (7, 4.0, 0.10, 225, 601),
        (8, 4.0, 0.10, 225, 601),
    ]
    flow_timelines: dict[str, Any] = {}
    for sid, nom, sig, t0, t1 in flow_defs:
        br = [0.0] * N_GRID
        act = [0] * N_GRID
        for t in range(N_GRID):
            val = max(0.2, nom + float(rng_vbr.normal(0.0, sig)))
            if t0 <= t < t1:
                br[t] = r3(val)
                act[t] = 1
        flow_timelines[f"S{sid}"] = {
            "stream_id": sid,
            "bitrate_mbps": br,
            "active": act,
        }

    t_wp = [float(t) for t in range(0, 901, 30)]
    ap_order = rng_crowd.permutation(64)
    ues: list[dict[str, Any]] = []
    for idx, u_num in enumerate(ap_order):
        ue_id = idx + 1
        ap_id = int(u_num // 16) + 1
        cx = 15.0 + (ap_id - 1) * 30.0
        xs, ys, zs = _gauss_markov_room_trajectory(rng_mob, t_wp, cx, 17.5, 13.0, 14.0, 1.2)
        ues.append(
            {
                "id": ue_id,
                "join_sec": 0.0,
                "leave_sec": 900.0,
                "ns3_subset": 1,
                "outlier": None,
                "t_wp": t_wp,
                "x": xs,
                "y": ys,
                "z": zs,
                "ap_assoc": [[0.0, ap_id]],
            }
        )

    events = [
        {"t_sec": 90.0, "type": "flows_activate", "streams": [3, 4], "active_flows": 4},
        {"t_sec": 180.0, "type": "interference_start", "exposed_ap": 3, "hidden_ap": 4, "clean_aps": [1, 2]},
        {"t_sec": 225.0, "type": "flows_activate", "streams": [5, 6, 7, 8], "active_flows": 8},
        {"t_sec": 600.0, "type": "flows_deactivate", "streams": [5, 6, 7, 8], "active_flows": 4},
        {"t_sec": 630.0, "type": "interference_end", "aps": [3, 4], "d_int_max": 0.02},
        {"t_sec": 810.0, "type": "flows_deactivate", "streams": [3, 4], "active_flows": 2},
    ]

    return {
        "schema_version": "4.0.0",
        "exp_id": "exp_v4_4",
        "seed": seed,
        "rng_domain_seeds": domain_seeds,
        "warmup_sec": WARMUP_SEC,
        "sim_sec": SIM_SEC,
        "dt_grid_sec": DT_GRID_SEC,
        "n_grid": N_GRID,
        "ap_timelines": ap_timelines,
        "flow_timelines": flow_timelines,
        "ues": ues,
        "events": events,
    }


def build_exp_v4_5(seed: int) -> dict[str, Any]:
    rngs, domain_seeds = derive_rngs("exp_v4_5", seed)
    rng_mob, rng_rf, rng_crowd, rng_vbr = (
        rngs["rng_mob"],
        rngs["rng_rf"],
        rngs["rng_crowd"],
        rngs["rng_vbr"],
    )

    # 1. Per-AP 901-point RF grid (rng_rf only)
    ap_timelines: dict[str, Any] = {}
    for ap_id in range(1, 7):
        d_int = [0.015] * N_GRID
        t_on = [3.5] * N_GRID
        cca = [0] * N_GRID
        pwr = [1] * N_GRID
        for t in range(N_GRID):
            if ap_id in (5, 6) and t < 240:
                pwr[t] = 0
            if ap_id == 3 and t >= 600:
                pwr[t] = 0
            base_d = 0.015
            base_ton = 3.5
            if ap_id in (2, 5) and 270 <= t < 750:
                base_d = 0.32
                base_ton = 10.0
            jitter_d = float(rng_rf.normal(0.0, 0.006 if base_d > 0.05 else 0.002))
            jitter_ton = float(rng_rf.normal(0.0, 0.30 if base_d > 0.05 else 0.12))
            val_d = base_d + jitter_d
            if base_d <= 0.02:
                val_d = min(0.02, max(0.005, val_d))
            d_int[t] = clamp_d_int(val_d)
            t_on[t] = clamp_t_on(base_ton + jitter_ton)
        ap_timelines[f"AP{ap_id}"] = {
            "ap_id": ap_id,
            "d_int": d_int,
            "T_on_ms": t_on,
            "cca_sensed": cca,
            "ap_power_on": pwr,
        }

    # Pre-draw outlier pre-FEC losses from rng_rf (3 outliers in [0.95, 1.00])
    outlier_losses = [r3(float(rng_rf.uniform(0.95, 1.00))) for _ in range(3)]

    # 2. Per-flow 901-point grid (rng_vbr only)
    flow_specs = [(1, 4.0, 0.18), (2, 3.0, 0.10), (3, 1.5, 0.05)]
    flow_timelines: dict[str, Any] = {}
    for sid, nom, sig in flow_specs:
        br = [r3(max(0.3, nom + float(rng_vbr.normal(0.0, sig)))) for _ in range(N_GRID)]
        flow_timelines[f"S{sid}"] = {
            "stream_id": sid,
            "bitrate_mbps": br,
            "active": [1] * N_GRID,
        }

    # 3. Crowd arrivals, departures, AP attachments, NS-3 80-UE subset, failover delays (rng_crowd only)
    ap_coords = {
        1: (20.0, 12.0),
        2: (35.0, 28.0),
        3: (50.0, 20.0),
        4: (65.0, 20.0),
        5: (88.0, 26.0),
        6: (92.0, 12.0),
    }

    join_times: list[float] = [0.0] * 4
    # +8 UEs during [75, 150) via inhomogeneous/uniform Poisson spacing
    p1_arrs = np.sort(rng_crowd.uniform(75.0, 148.0, size=8))
    join_times.extend(float(x) for x in p1_arrs)
    # +148 flash-crowd UEs during [150, 300) via Poisson arrivals (exponential inter-arrivals normalized to [150, 298])
    inter = rng_crowd.exponential(1.0, size=148)
    cum = np.cumsum(inter)
    p2_arrs = 150.0 + 148.0 * (cum / cum[-1])
    join_times.extend(float(x) for x in p2_arrs)

    # Departure times: 8 stay to 900.0 (tail), 152 depart over [750, 840)
    stay_indices = set(int(i) for i in rng_crowd.choice(160, size=8, replace=False))
    # Guarantee the 3 outlier UEs on AP1 are distinct from tail or stay cleanly (all UEs stay through 585s!)
    leave_times: list[float] = []
    for i in range(160):
        if i in stay_indices:
            leave_times.append(900.0)
        else:
            leave_times.append(r3(float(rng_crowd.uniform(750.0, 840.0))))

    # Initial AP attachment when joining
    init_aps: list[int] = []
    for i in range(160):
        jt = join_times[i]
        if i < 4:
            init_aps.append(i + 1)
        elif i < 12:
            init_aps.append(((i - 4) % 4) + 1)
        elif jt < 240.0:
            init_aps.append(int(rng_crowd.integers(1, 5)))
        else:
            # Overflow AP5-6 absorb higher share after t=240s
            init_aps.append(int(rng_crowd.choice([1, 2, 3, 4, 5, 6], p=[0.12, 0.12, 0.12, 0.12, 0.26, 0.26])))

    # Select 3 outlier UEs attached to AP1 (active through at least t=585s)
    ap1_candidates = [i for i in range(160) if init_aps[i] == 1]
    outlier_indices = [int(x) for x in rng_crowd.choice(ap1_candidates, size=3, replace=False)]
    outlier_map = {idx: [450.0, 585.0, outlier_losses[k]] for k, idx in enumerate(outlier_indices)}

    # For AP3 UEs, determine failover target (AP2 or AP4) and sub-second delay (< 1.0 s)
    ap3_failover: dict[int, tuple[float, int]] = {}
    for i in range(160):
        if init_aps[i] == 3:
            delay = float(rng_crowd.uniform(0.15, 0.85))
            tgt = int(rng_crowd.choice([2, 4]))
            ap3_failover[i] = (r3(600.0 + delay), tgt)

    # NS-3 fast-matched 80-UE subset: include initial 4, P1 8, 3 outliers, all AP3 failover UEs (up to cap), and proportional sample of rest
    ns3_set: set[int] = set(range(12)) | set(outlier_indices) | set(stay_indices)
    ap3_list = [i for i in range(12, 160) if init_aps[i] == 3 and i not in ns3_set]
    for i in ap3_list[: min(16, len(ap3_list))]:
        ns3_set.add(i)
    remaining = [i for i in range(160) if i not in ns3_set]
    need = 80 - len(ns3_set)
    if need > 0:
        picked = rng_crowd.choice(remaining, size=need, replace=False)
        ns3_set.update(int(x) for x in picked)

    # 4. Mobility waypoints (rng_mob only)
    ues: list[dict[str, Any]] = []
    for i in range(160):
        ue_id = i + 1
        jt = r3(join_times[i])
        lt = r3(leave_times[i])
        ap0 = init_aps[i]
        cx, cy = ap_coords[ap0]

        # Build compact active-window t_wp
        pts_t: list[float] = [jt]
        t_cur = math.ceil((jt + 1.0) / 30.0) * 30.0
        while t_cur < lt:
            pts_t.append(float(t_cur))
            t_cur += 30.0
        if i in ap3_failover and jt < 600.0 < lt:
            fo_t, tgt_ap = ap3_failover[i]
            for extra_t in (599.0, 600.0, fo_t, 601.0):
                if jt < extra_t < lt and extra_t not in pts_t:
                    pts_t.append(extra_t)
        if pts_t[-1] < lt:
            pts_t.append(lt)
        pts_t = sorted(set(r3(x) for x in pts_t))

        # AP3 UEs are placed in the central zone overlapping AP2 (35,28) and AP4 (65,20)
        if ap0 == 3:
            rx, ry = 10.0, 10.0
        else:
            rx, ry = 12.0, 11.0
        xs, ys, zs = _gauss_markov_room_trajectory(rng_mob, pts_t, cx, cy, rx, ry, 1.2)

        ap_assoc: list[list[Any]] = [[jt, ap0]]
        if i in ap3_failover and jt < 600.0 < lt:
            fo_t, tgt_ap = ap3_failover[i]
            ap_assoc.append([fo_t, tgt_ap])

        ues.append(
            {
                "id": ue_id,
                "join_sec": jt,
                "leave_sec": lt,
                "ns3_subset": 1 if i in ns3_set else 0,
                "outlier": outlier_map.get(i),
                "t_wp": pts_t,
                "x": xs,
                "y": ys,
                "z": zs,
                "ap_assoc": ap_assoc,
            }
        )

    events = [
        {"t_sec": 75.0, "type": "crowd_step", "target_ues": 12},
        {"t_sec": 150.0, "type": "flash_crowd_ramp_start", "from_ues": 12, "to_ues": 160},
        {"t_sec": 240.0, "type": "ap_power_on", "aps": [5, 6]},
        {"t_sec": 270.0, "type": "concession_hidden_burst_start", "aps": [2, 5], "d_int": 0.32, "cca_sensed": 0},
        {"t_sec": 300.0, "type": "flash_crowd_peak", "active_ues": 160},
        {"t_sec": 450.0, "type": "outlier_attach", "ap_id": 1, "ue_ids": [idx + 1 for idx in outlier_indices]},
        {"t_sec": 585.0, "type": "outlier_detach", "ap_id": 1, "ue_ids": [idx + 1 for idx in outlier_indices]},
        {"t_sec": 600.0, "type": "ap_power_off", "ap_id": 3},
        {"t_sec": 601.0, "type": "failover_reassoc_complete", "from_ap": 3, "to_aps": [2, 4], "max_reassoc_sec": 0.85},
        {"t_sec": 750.0, "type": "crowd_dispersal_start", "from_ues": 160, "to_ues": 8},
        {"t_sec": 840.0, "type": "sparse_tail_steady", "active_ues": 8},
    ]

    return {
        "schema_version": "4.0.0",
        "exp_id": "exp_v4_5",
        "seed": seed,
        "rng_domain_seeds": domain_seeds,
        "warmup_sec": WARMUP_SEC,
        "sim_sec": SIM_SEC,
        "dt_grid_sec": DT_GRID_SEC,
        "n_grid": N_GRID,
        "ap_timelines": ap_timelines,
        "flow_timelines": flow_timelines,
        "ues": ues,
        "events": events,
    }


BUILDERS = {
    "exp_v4_1": build_exp_v4_1,
    "exp_v4_2": build_exp_v4_2,
    "exp_v4_3": build_exp_v4_3,
    "exp_v4_4": build_exp_v4_4,
    "exp_v4_5": build_exp_v4_5,
}


def compute_spatial_spread(timeline: dict[str, Any], manifest: dict[str, Any]) -> float:
    """Compute normalized 2D building spatial spread across active UEs at mid-run (t=300s)."""
    lx, ly, _ = manifest["topology"]["building_dims_m"]
    xs, ys = [], []
    for ue in timeline["ues"]:
        if ue["join_sec"] <= 300.0 <= ue["leave_sec"]:
            xs.append(_interp_1d(ue["t_wp"], ue["x"], 300.0))
            ys.append(_interp_1d(ue["t_wp"], ue["y"], 300.0))
    if len(xs) < 2:
        return 0.0
    std_x = float(np.std(xs))
    std_y = float(np.std(ys))
    return r3(math.sqrt((std_x / lx) ** 2 + (std_y / ly) ** 2))


def write_compact_json(path: Path, obj: dict[str, Any]) -> bytes:
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(obj, separators=(",", ":"), allow_nan=False).encode("utf-8")
    path.write_bytes(payload)
    return payload


def generate_all(output_dir: Path = TIMELINES_DIR) -> list[dict[str, Any]]:
    output_dir.mkdir(parents=True, exist_ok=True)
    manifests = build_manifests()
    index_rows: list[dict[str, Any]] = []

    for exp_id, manifest in manifests.items():
        manifest_path = output_dir / f"{exp_id}_manifest.json"
        write_compact_json(manifest_path, manifest)

        builder = BUILDERS[exp_id]
        exp_dir = output_dir / exp_id
        exp_dir.mkdir(parents=True, exist_ok=True)

        n_switches = len(manifest["topology"]["switches"])
        n_aps = len(manifest["topology"]["aps"])
        n_streams = len(manifest["streams"])

        for seed in SEEDS:
            tl = builder(seed)
            seed_path = exp_dir / f"seed_{seed}.json"
            raw = write_compact_json(seed_path, tl)
            sha = hashlib.sha256(raw).hexdigest()

            max_d = max(max(ap["d_int"]) for ap in tl["ap_timelines"].values())
            min_ton = min(min(ap["T_on_ms"]) for ap in tl["ap_timelines"].values())
            n_ues_total = len(tl["ues"])
            n_ues_ns3 = sum(1 for u in tl["ues"] if u["ns3_subset"] == 1)
            spread = compute_spatial_spread(tl, manifest)
            wave = 1 if seed <= 105 else (2 if seed <= 110 else (3 if seed <= 115 else 0))

            index_rows.append(
                {
                    "exp_id": exp_id,
                    "seed": seed,
                    "ns3_wave": wave,
                    "matlab_included": 1,
                    "json_relpath": f"{exp_id}/seed_{seed}.json",
                    "file_bytes": len(raw),
                    "n_switches": n_switches,
                    "n_aps": n_aps,
                    "n_streams": n_streams,
                    "n_ues_total": n_ues_total,
                    "n_ues_ns3_subset": n_ues_ns3,
                    "sim_sec": SIM_SEC,
                    "max_d_int": r3(max_d),
                    "min_t_on_ms": r3(min_ton),
                    "spatial_spread": spread,
                    "sha256": sha,
                }
            )

    index_path = output_dir / "timeline_index.csv"
    fieldnames = list(index_rows[0].keys())
    with index_path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(index_rows)

    return index_rows


if __name__ == "__main__":
    rows = generate_all()
    total_bytes = sum(r["file_bytes"] for r in rows)
    print(
        f"Generated 5 manifests, {len(rows)} seed JSONs, and timeline_index.csv "
        f"(total seed JSON size: {total_bytes / (1024 * 1024):.2f} MiB)."
    )
