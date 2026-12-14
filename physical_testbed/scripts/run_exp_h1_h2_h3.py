#!/usr/bin/env python3
"""Phase 3 Unified Experiment Runner: Exp H1 (Pareto/Codec), H2 (Spatial Asymmetry), H3 (Step-Transient)."""

from __future__ import annotations

import argparse
import csv
from datetime import datetime
import ipaddress
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import time
from typing import Any, Optional

SCRIPT_DIR = Path(__file__).resolve().parent
TESTBED_ROOT = SCRIPT_DIR.parent
PYTHON_DIR = TESTBED_ROOT / "python"
for _p in (str(TESTBED_ROOT), str(PYTHON_DIR)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

from mininet_fabric import (  # noqa: E402
    HybridMininetFabric,
    build_ap_air_qdisc_commands,
    build_host_net_commands,
    build_netem_command,
    build_ovs_bridge_commands,
    build_physical_nic_commands,
    compute_upstream_switch_neighbors,
)
from topology_config import (  # noqa: E402
    ChannelGemodelSpec,
    TopologyConfig,
    make_preset_topology,
    solve_gemodel_params,
)
from v3_control_bridge import (  # noqa: E402
    build_cumulative_caps,
    parse_layer_schedule_kind,
)


ALL_ARCHES = ["n0", "n1", "n2plus", "n4", "sdn_mode0", "sdn_mode1"]

EXP_CSV_COLUMNS = [
    "exp",
    "arch",
    "ap_id",
    "ap_name",
    "ue_id",
    "ue_name",
    "pre_fec_loss_pct",
    "post_fec_pdr",
    "frame_delivery_ratio",
    "prov_k_or_layers",
    "tcp_mbps",
    "tx_ing_mbps",
    "ap_wire_mbps",
    "tcam_rules",
    "flow_mods",
    "barrier_us",
    "fb_kbps",
]
EXP_COMPARISON_COLUMNS = EXP_CSV_COLUMNS


def _resolve_binaries(
    arches: list[str],
    require_iperf3: bool,
    require_tcpdump: bool,
    dry_run: bool,
) -> dict[str, Optional[str]]:
    """Resolve and verify C++, Python service, and system binaries."""
    build_dir = TESTBED_ROOT / "build-x86_64"
    bins: dict[str, Optional[str]] = {
        "tx_bin": str(build_dir / "udp_tx_app"),
        "rx_bin": str(build_dir / "udp_rx_app"),
        "fec_tx_bin": str(build_dir / "fec_tx_labeller"),
        "fec_rx_bin": str(build_dir / "fec_rx_decoder"),
        "v3_lib": str(build_dir / "libsdn_v3_control_core.so"),
        "logging_server_py": str(PYTHON_DIR / "logging_server.py"),
        "n2plus_adapter_py": str(PYTHON_DIR / "nonsdn_n2plus_adapter.py"),
        "sdn_controller_py": str(PYTHON_DIR / "sdn_fec_controller.py"),
        "iperf3_bin": shutil.which("iperf3"),
        "tcpdump_bin": shutil.which("tcpdump"),
    }

    for k in ("tx_bin", "rx_bin"):
        p = Path(str(bins[k]))
        if not p.is_file() or not os.access(p, os.X_OK):
            raise FileNotFoundError(f"Required executable missing: {p}")

    needs_fec = any(a in ("n1", "n2plus", "sdn_mode0", "sdn_mode1") for a in arches)
    needs_ctrl = any(a in ("n2plus", "sdn_mode0", "sdn_mode1") for a in arches)
    needs_sdn = any(a in ("sdn_mode0", "sdn_mode1") for a in arches)

    if needs_fec:
        for k in ("fec_tx_bin", "fec_rx_bin"):
            p = Path(str(bins[k]))
            if not p.is_file() or not os.access(p, os.X_OK):
                raise FileNotFoundError(f"Required FEC executable missing: {p}")
    if needs_ctrl:
        for k in ("v3_lib", "logging_server_py"):
            p = Path(str(bins[k]))
            if not p.is_file():
                raise FileNotFoundError(f"Required Phase 3 component missing: {p}")
    if "n2plus" in arches and not Path(str(bins["n2plus_adapter_py"])).is_file():
        raise FileNotFoundError(bins["n2plus_adapter_py"])
    if needs_sdn and not Path(str(bins["sdn_controller_py"])).is_file():
        raise FileNotFoundError(bins["sdn_controller_py"])

    if require_iperf3 and not dry_run and not bins["iperf3_bin"]:
        raise FileNotFoundError("'iperf3' binary not found in PATH")
    if require_tcpdump and not dry_run and not bins["tcpdump_bin"]:
        raise FileNotFoundError("'tcpdump' binary not found in PATH")

    return bins


def _resolve_exp_defaults(args: argparse.Namespace) -> tuple[str, float, float, float, float]:
    """Resolve preset and channel loss defaults for h1 | h2 | h3 | custom."""
    if args.exp == "h1":
        preset = args.preset or "single_ap_1sw"
        ap1_loss = 10.0 if args.ap1_loss is None else args.ap1_loss
        ap1_burst = 2.5 if args.ap1_burst is None else args.ap1_burst
        ap2_loss = 18.0 if args.ap2_loss is None else args.ap2_loss
        ap2_burst = 3.5 if args.ap2_burst is None else args.ap2_burst
    elif args.exp == "h3":
        preset = args.preset or "tree_3sw"
        ap1_loss = 1.0 if args.ap1_loss is None else args.ap1_loss
        ap1_burst = 1.5 if args.ap1_burst is None else args.ap1_burst
        ap2_loss = 2.0 if args.ap2_loss is None else args.ap2_loss
        ap2_burst = 1.5 if args.ap2_burst is None else args.ap2_burst
    else:
        preset = args.preset or "tree_3sw"
        ap1_loss = 1.0 if args.ap1_loss is None else args.ap1_loss
        ap1_burst = 1.5 if args.ap1_burst is None else args.ap1_burst
        ap2_loss = 18.0 if args.ap2_loss is None else args.ap2_loss
        ap2_burst = 3.5 if args.ap2_burst is None else args.ap2_burst
    return preset, ap1_loss, ap1_burst, ap2_loss, ap2_burst


def _build_topology_for_arch(
    arch: str, args: argparse.Namespace
) -> TopologyConfig:
    """Construct validated TopologyConfig tailored to `arch`."""
    preset, ap1_loss, ap1_burst, ap2_loss, ap2_burst = _resolve_exp_defaults(args)
    is_sdn = arch in ("sdn_mode0", "sdn_mode1")
    fabric_mode = "sdn_openflow13" if is_sdn else "nonsdn_standalone"
    igmp_snooping = arch in ("n1", "n2plus", "n4")

    if args.topo_json:
        topo = TopologyConfig.load_json(args.topo_json)
        topo.vnf_placement = args.vnf_placement
        topo.fabric_mode = fabric_mode
        topo.igmp_snooping = igmp_snooping
        topo.enable_inband_ctrl_host = True
        topo.ap_qdisc = args.ap_qdisc
    else:
        topo = make_preset_topology(
            preset=preset,
            ues_per_ap=args.ues_per_ap,
            ap1_loss_pct=ap1_loss,
            ap1_burst=ap1_burst,
            ap2_loss_pct=ap2_loss,
            ap2_burst=ap2_burst,
            air_rate_mbps=args.air_rate_mbps,
            igmp_snooping=igmp_snooping,
            enable_unicast=args.with_iperf3,
            linear_hops=args.linear_hops,
            vnf_placement=args.vnf_placement,
            fabric_mode=fabric_mode,
            enable_inband_ctrl_host=True,
            ap_qdisc=args.ap_qdisc,
        )
    topo.validate()
    return topo


def _compute_k_pkt(args: argparse.Namespace) -> int:
    """Estimate source packets per coding block from bitrate, pkt size, and block window."""
    pkts_per_sec = (args.rate_mbps * 1e6 / 8.0) / max(64, args.pkt_bytes)
    return max(1, int(round(pkts_per_sec * (args.block_ms / 1000.0))))


def _ap_channel_id(ap_id: int) -> int:
    if ap_id == 1:
        return 56
    if ap_id == 2:
        return 149
    return 36 + ap_id * 4


def _mock_attachment_map(topo: TopologyConfig) -> dict[str, Any]:
    """Generate deterministic mock attachment map for unprivileged `--dry-run` plans."""
    dpid_map = {sw.name: int(sw.dpid_hex, 16) for sw in topo.switches}
    next_port: dict[str, int] = {sw.name: 1 for sw in topo.switches}
    for lk in topo.links:
        next_port[lk.sw_u] += 1
        next_port[lk.sw_v] += 1

    def _alloc(sw: str, ifname: str, ip: str) -> dict[str, Any]:
        p = next_port[sw]
        next_port[sw] += 1
        return {
            "switch": sw,
            "dpid_int": dpid_map[sw],
            "ofport_int": p,
            "sw_ifname": ifname,
            "ip": str(ipaddress.IPv4Interface(ip).ip),
        }

    hosts_out: dict[str, Any] = {
        topo.tx_host_name: _alloc(
            topo.tx_attach_switch, f"{topo.tx_attach_switch}-tx", topo.tx_host_ip
        ),
        topo.uc_server_name: _alloc(
            topo.uc_attach_switch, f"{topo.uc_attach_switch}-uc", topo.uc_server_ip
        ),
    }
    if topo.vnf_placement == "dedicated_vnf_host":
        hosts_out[topo.vnf_host_name] = _alloc(
            topo.vnf_attach_switch, f"{topo.vnf_attach_switch}-vnf", topo.vnf_host_ip
        )
    if topo.enable_inband_ctrl_host:
        hosts_out[topo.ctrl_host_name] = _alloc(
            topo.ctrl_attach_switch, f"{topo.ctrl_attach_switch}-ctrl", topo.ctrl_host_ip
        )

    aps_out: dict[str, Any] = {}
    for ap in topo.ap_zones:
        p = next_port[ap.edge_switch]
        next_port[ap.edge_switch] += 1
        aps_out[str(ap.ap_id)] = {
            "ap_id": ap.ap_id,
            "name": ap.name,
            "edge_switch": ap.edge_switch,
            "dpid_int": dpid_map[ap.edge_switch],
            "ofport_int": p,
            "sw_ifname": f"{ap.edge_switch}-ap{ap.ap_id}",
            "mode": ap.mode,
        }

    return {"switches": dpid_map, "hosts": hosts_out, "ap_zones": aps_out}


def build_sdn_ctrl_config(
    topo: TopologyConfig,
    attach_map: dict[str, Any],
    arch: str,
    args: argparse.Namespace,
    arch_out_dir: Path,
) -> dict[str, Any]:
    """Build JSON config dictionary consumed by `sdn_fec_controller.py --config`."""
    sdn_mode = 1 if arch == "sdn_mode1" else 0
    ingress_host = (
        topo.vnf_host_name
        if topo.vnf_placement == "dedicated_vnf_host"
        else topo.tx_host_name
    )
    ing_info = attach_map["hosts"][ingress_host]
    canonical_ip = str(ing_info["ip"])
    ingress_src_ips = [canonical_ip] + [f"10.254.1.{l}" for l in range(args.l_max)]

    ap_attachments = {
        ap_id_s: [int(info["dpid_int"]), int(info["ofport_int"])]
        for ap_id_s, info in attach_map["ap_zones"].items()
    }
    ap_channels = {str(ap.ap_id): _ap_channel_id(ap.ap_id) for ap in topo.ap_zones}
    ue_ip_to_ap = {
        str(ipaddress.IPv4Interface(ue.ip_cidr).ip): ap.ap_id
        for ap in topo.ap_zones
        if ap.mode == "virtual"
        for ue in ap.virtual_ues
    }
    northbound_targets = {"1": "10.102.0.2:9102"} if sdn_mode == 1 else {}

    return {
        "sdn_mode": sdn_mode,
        "telemetry_ip": "10.101.0.2",
        "telemetry_port": 9101,
        "cap_dst_port": 9102,
        "ingress_dpid": int(ing_info["dpid_int"]),
        "ingress_port": int(ing_info["ofport_int"]),
        "ingress_src_ips": ingress_src_ips,
        "canonical_src_ips": {"1": canonical_ip},
        "ap_attachments": ap_attachments,
        "ap_channels": ap_channels,
        "ue_ip_to_ap": ue_ip_to_ap,
        "northbound_targets": northbound_targets,
        "flow_id": 1,
        "k_pkt": _compute_k_pkt(args),
        "r_max": args.r_max,
        "l_max": args.l_max,
        "layer_schedule": args.layer_schedule,
        "comp_mode": args.comp_mode,
        "codec": args.codec,
        "block_ms": args.block_ms,
        "stats_csv": str(arch_out_dir / "sdn_controller_epochs.csv"),
        "summary_json": str(arch_out_dir / "sdn_controller_summary.json"),
        "quiet": True,
    }


def _extract_iperf_mbps(iperf_path: Path) -> float:
    if not iperf_path.is_file():
        return 0.0
    try:
        data = json.loads(iperf_path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError):
        return 0.0
    end = data.get("end", {})
    for key in ("sum_received", "sum_sent"):
        block = end.get(key)
        if isinstance(block, dict) and "bits_per_second" in block:
            return float(block["bits_per_second"]) / 1e6
    return 0.0


def _parse_sdn_epoch_stats(
    csv_path: Path, args: argparse.Namespace
) -> dict[int, dict[str, Any]]:
    """Aggregate steady-state (epoch >= 2 fallback >= 1) SDN controller CSV stats per AP."""
    if not csv_path.is_file():
        return {}
    raw_rows: list[dict[str, str]] = []
    try:
        with csv_path.open("r", encoding="utf-8", newline="") as fh:
            for row in csv.DictReader(fh):
                if int(row.get("flow_id", 0) or 0) == 1:
                    raw_rows.append(row)
    except (OSError, ValueError):
        return {}
    if not raw_rows:
        return {}

    steady = [r for r in raw_rows if int(r.get("epoch_idx", 0) or 0) >= 2]
    chosen = steady if steady else raw_rows

    r_max = int(getattr(args, "r_max", 64))
    l_max = int(getattr(args, "l_max", 8))
    sched_str = str(getattr(args, "layer_schedule", "log"))
    try:
        caps = build_cumulative_caps(r_max, l_max, parse_layer_schedule_kind(sched_str))
    except Exception:
        caps = [0] + [int(round(r_max * i / max(1, l_max))) for i in range(1, l_max + 1)]

    by_ap: dict[int, list[dict[str, str]]] = {}
    for r in chosen:
        ap_id = int(r.get("ap_id", 0) or 0)
        if ap_id > 0:
            by_ap.setdefault(ap_id, []).append(r)

    stats: dict[int, dict[str, Any]] = {}
    for ap_id, rows in by_ap.items():
        layers = [int(r.get("selected_layer", 0) or 0) for r in rows]
        r_provs = [int(r.get("r_prov", 0) or 0) for r in rows]
        cap_rs = []
        for r in rows:
            cap_l = int(r.get("tx_cap_layers", 0) or 0)
            cap_idx = min(max(0, cap_l), len(caps) - 1) if caps else 0
            cap_rs.append(float(caps[cap_idx]) if caps else 0.0)
        stats[ap_id] = {
            "mean_layer": sum(layers) / len(layers),
            "mean_r_prov": sum(r_provs) / len(r_provs),
            "min_layer": min(layers),
            "max_layer": max(layers),
            "mean_tx_cap_r": sum(cap_rs) / len(cap_rs),
        }
    return stats


def _parse_n2plus_epoch_stats(csv_path: Path) -> Optional[tuple[float, float]]:
    """Aggregate steady-state (epoch >= 2 fallback >= 1) N2+ adapter CSV stats."""
    if not csv_path.is_file():
        return None
    raw_rows: list[dict[str, str]] = []
    try:
        with csv_path.open("r", encoding="utf-8", newline="") as fh:
            for row in csv.DictReader(fh):
                if int(row.get("flow_id", 0) or 0) == 1:
                    raw_rows.append(row)
    except (OSError, ValueError):
        return None
    if not raw_rows:
        return None
    steady = [r for r in raw_rows if int(r.get("epoch_idx", 0) or 0) >= 2]
    chosen = steady if steady else raw_rows
    layers = [int(r.get("tx_cap_layers", 0) or 0) for r in chosen]
    r_txs = [int(r.get("r_tx_pkts", 0) or 0) for r in chosen]
    return (sum(layers) / len(layers), sum(r_txs) / len(r_txs))


def _collect_arch_rows(
    exp_name: str,
    arch: str,
    topo: TopologyConfig,
    arch_out_dir: Path,
    args: argparse.Namespace,
) -> list[dict[str, Any]]:
    """Read per-arch JSON artifacts and return normalized comparison rows."""

    def _load(path: Path) -> dict[str, Any]:
        if path.is_file():
            try:
                return json.loads(path.read_text(encoding="utf-8"))
            except (json.JSONDecodeError, OSError):
                return {}
        return {}

    tx_sum = _load(arch_out_dir / "tx_summary.json")
    fec_tx_sum = _load(arch_out_dir / "fec_tx_summary.json")
    telem_sum = _load(arch_out_dir / "telemetry_summary.json")
    n2p_sum = _load(arch_out_dir / "n2plus_summary.json")
    sdn_sum = _load(arch_out_dir / "sdn_controller_summary.json")

    sdn_epoch_stats = (
        _parse_sdn_epoch_stats(arch_out_dir / "sdn_controller_epochs.csv", args)
        if arch in ("sdn_mode0", "sdn_mode1")
        else {}
    )
    n2p_epoch_stats = (
        _parse_n2plus_epoch_stats(arch_out_dir / "n2plus_epochs.csv")
        if arch == "n2plus"
        else None
    )

    if arch in ("n0", "n4"):
        tx_ing_mbps = float(tx_sum.get("avg_udp_mbps", 0.0)) if tx_sum else 0.0
        sys_mbps = tx_ing_mbps
        rep_mbps = 0.0
    elif fec_tx_sum:
        el = max(
            0.1,
            float(tx_sum.get("elapsed_sec", 0.0))
            or float(fec_tx_sum.get("active_stream_sec", 0.0))
            or float(fec_tx_sum.get("elapsed_sec", getattr(args, "duration_sec", 20.0))),
        )
        sys_mbps = (int(fec_tx_sum.get("sys_bytes_sent", 0)) * 8.0) / (el * 1e6)
        rep_mbps = (int(fec_tx_sum.get("rep_bytes_sent", 0)) * 8.0) / (el * 1e6)
        tx_ing_mbps = sys_mbps + rep_mbps
    elif tx_sum:
        tx_ing_mbps = float(tx_sum.get("avg_udp_mbps", 0.0))
        sys_mbps = tx_ing_mbps
        rep_mbps = 0.0
    else:
        tx_ing_mbps = 0.0
        sys_mbps = 0.0
        rep_mbps = 0.0

    tcam_rules = sum(int(v) for v in (sdn_sum.get("switch_tcam_counts", {}) or {}).values())
    flow_mods = int(sdn_sum.get("flow_mods_sent", 0))
    barrier_us = float(sdn_sum.get("barrier_rtt_us_mean", 0.0))
    telem_bytes = int((telem_sum.get("totals", {}) or {}).get("udp_bytes", 0))
    fb_kbps = (telem_bytes * 8.0) / (max(0.1, float(getattr(args, "duration_sec", 20.0))) * 1000.0)
    r_max_f = max(1.0, float(getattr(args, "r_max", 64)))

    rows: list[dict[str, Any]] = []
    for ap in topo.ap_zones:
        tcp_mbps = _extract_iperf_mbps(arch_out_dir / f"iperf_ap{ap.ap_id}.json")
        ap_wire_mbps = tx_ing_mbps
        if arch in ("n0", "n4"):
            prov_str = "0"
        elif arch == "n1":
            prov_str = f"static({args.static_fec_pct:g}%)"
        elif arch == "n2plus":
            if n2p_epoch_stats is not None:
                mean_l, mean_r = n2p_epoch_stats
                prov_str = f"L{mean_l:.1f}/r={mean_r:.0f}"
            else:
                fc = (n2p_sum.get("last_flow_caps", {}) or {}).get("1", {})
                prov_str = f"L{fc.get('tx_cap_layers', 0)}/r={fc.get('r_tx_pkts', 0)}"
        else:
            ap_stat = sdn_epoch_stats.get(ap.ap_id)
            if ap_stat is not None:
                mean_l = float(ap_stat["mean_layer"])
                mean_r = float(ap_stat["mean_r_prov"])
                min_l = int(ap_stat["min_layer"])
                max_l = int(ap_stat["max_layer"])
                mean_cap_r = float(ap_stat["mean_tx_cap_r"])
                if exp_name == "h3":
                    if min_l != max_l:
                        prov_str = f"L{mean_l:.1f}({min_l}..{max_l})/r={mean_r:.0f}"
                    else:
                        prov_str = f"L{max_l}/r={mean_r:.0f}"
                else:
                    prov_str = f"L{mean_l:.1f}/r={mean_r:.0f}"
                if arch == "sdn_mode0":
                    ap_wire_mbps = sys_mbps + rep_mbps * min(1.0, mean_r / r_max_f)
                else:
                    ap_wire_mbps = sys_mbps + rep_mbps * min(1.0, mean_r / max(1.0, mean_cap_r))
            else:
                key_s = f"1:{ap.ap_id}"
                steady_l = (sdn_sum.get("steady_mean_layers", {}) or {}).get(key_s)
                steady_r = (sdn_sum.get("steady_mean_r_prov", {}) or {}).get(key_s)
                if steady_l is not None and steady_r is not None:
                    mean_r = float(steady_r)
                    prov_str = f"L{float(steady_l):.1f}/r={mean_r:.0f}"
                    if arch == "sdn_mode0":
                        ap_wire_mbps = sys_mbps + rep_mbps * min(1.0, mean_r / r_max_f)
                else:
                    layer_val = (
                        (sdn_sum.get("last_active_layers", {}) or {}).get(key_s)
                        if (sdn_sum.get("last_active_layers", {}) or {}).get(key_s) is not None
                        else (sdn_sum.get("active_layers", {}) or {}).get(key_s, 0)
                    )
                    prov_str = f"L{layer_val}"

        for ue in ap.virtual_ues:
            if not ue.subscribed:
                continue
            rx = _load(arch_out_dir / f"rx_ue{ue.ue_id}_summary.json")
            fec_rx = _load(arch_out_dir / f"fec_rx_ue{ue.ue_id}_summary.json")

            if arch in ("n0", "n4"):
                pre_loss = float(rx.get("pre_fec_loss_rate", 0.0)) * 100.0
            else:
                sys_sent = int(fec_tx_sum.get("sys_pkts_sent", 0))
                if sys_sent > 0 and "sys_passthrough_pkts" in fec_rx:
                    sys_pass = int(fec_rx.get("sys_passthrough_pkts", 0))
                    pre_loss = 100.0 * max(0, sys_sent - sys_pass) / float(sys_sent)
                elif "pre_fec_loss_pct" in fec_rx:
                    pre_loss = float(fec_rx["pre_fec_loss_pct"])
                elif "obs_sys_pkts" in fec_rx and int(fec_rx["obs_sys_pkts"]) > 0:
                    pre_loss = (
                        100.0
                        * int(fec_rx.get("erased_sys_pkts", 0))
                        / float(fec_rx["obs_sys_pkts"])
                    )
                else:
                    pre_loss = 0.0

            rows.append(
                {
                    "exp": exp_name,
                    "arch": arch,
                    "ap_id": ap.ap_id,
                    "ap_name": ap.name,
                    "ue_id": ue.ue_id,
                    "ue_name": ue.name,
                    "pre_fec_loss_pct": round(pre_loss, 3),
                    "post_fec_pdr": round(float(rx.get("pkt_delivery_ratio", 0.0)), 4),
                    "frame_delivery_ratio": round(
                        float(rx.get("frame_delivery_ratio", 0.0)), 4
                    ),
                    "prov_k_or_layers": prov_str,
                    "tcp_mbps": round(tcp_mbps, 2),
                    "tx_ing_mbps": round(tx_ing_mbps, 3),
                    "ap_wire_mbps": round(ap_wire_mbps, 3),
                    "tcam_rules": tcam_rules,
                    "flow_mods": flow_mods,
                    "barrier_us": round(barrier_us, 1),
                    "fb_kbps": round(fb_kbps, 3),
                }
            )
    return rows


def _format_comparison_table(rows: list[dict[str, Any]]) -> str:
    headers = [
        "Arch",
        "AP",
        "UE",
        "PreFEC%",
        "PostPDR",
        "FramePDR",
        "ProvK/Layers",
        "TCP_Mbps",
        "TxIngMbps",
        "ApWireMbps",
        "TCAM",
        "FlowMods",
        "BarrierUs",
        "FbKbps",
    ]
    fmt_rows: list[list[str]] = []
    for r in rows:
        fmt_rows.append(
            [
                str(r["arch"]),
                str(r["ap_name"]),
                str(r["ue_name"]),
                f"{r['pre_fec_loss_pct']:.2f}",
                f"{r['post_fec_pdr']:.4f}",
                f"{r['frame_delivery_ratio']:.4f}",
                str(r["prov_k_or_layers"]),
                f"{r['tcp_mbps']:.2f}",
                f"{r['tx_ing_mbps']:.3f}",
                f"{r['ap_wire_mbps']:.3f}",
                str(r["tcam_rules"]),
                str(r["flow_mods"]),
                f"{r['barrier_us']:.1f}",
                f"{r['fb_kbps']:.3f}",
            ]
        )
    widths = [len(h) for h in headers]
    for frow in fmt_rows:
        for i, val in enumerate(frow):
            widths[i] = max(widths[i], len(val))

    def _line(cols: list[str]) -> str:
        return " | ".join(
            val.ljust(widths[i]) if i in (0, 1, 2, 6) else val.rjust(widths[i])
            for i, val in enumerate(cols)
        )

    sep = "-+-".join("-" * w for w in widths)
    return "\n".join([_line(headers), sep] + [_line(r) for r in fmt_rows])


def write_comparison_outputs(
    exp_name: str, rows: list[dict[str, Any]], out_dir: Path, dry_run: bool
) -> dict[str, Any]:
    """Write `exp_<exp>_comparison.{csv,json}` and return formatted summary."""
    csv_path = out_dir / f"exp_{exp_name}_comparison.csv"
    with csv_path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=EXP_CSV_COLUMNS)
        writer.writeheader()
        for r in rows:
            writer.writerow(r)

    json_path = out_dir / f"exp_{exp_name}_comparison.json"
    payload = {
        "exp": exp_name,
        "dry_run": dry_run,
        "rows": rows,
    }
    json_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    return {
        "csv_path": str(csv_path),
        "json_path": str(json_path),
        "table_text": _format_comparison_table(rows),
    }


def _run_localhost_preflight(tx_bin: str, rx_bin: str, out_dir: Path) -> dict[str, Any]:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()

    rx_sum = out_dir / "preflight_rx.json"
    tx_sum = out_dir / "preflight_tx.json"
    rx_proc = subprocess.Popen(
        [
            rx_bin,
            "--listen-ip",
            "127.0.0.1",
            "--listen-port",
            str(port),
            "--ue-id",
            "1",
            "--flow-id",
            "1",
            "--duration-sec",
            "0",
            "--idle-exit-ms",
            "400",
            "--max-wait-sec",
            "5.0",
            "--stats-csv",
            "none",
            "--summary-json",
            str(rx_sum),
            "--quiet",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        time.sleep(0.15)
        tx_res = subprocess.run(
            [
                tx_bin,
                "--dst-ip",
                "127.0.0.1",
                "--dst-port",
                str(port),
                "--flow-id",
                "1",
                "--profile",
                "cbr",
                "--rate-mbps",
                "2.0",
                "--pkt-bytes",
                "1316",
                "--duration-sec",
                "0.30",
                "--stats-csv",
                "none",
                "--summary-json",
                str(tx_sum),
                "--quiet",
            ],
            capture_output=True,
            text=True,
            timeout=10.0,
            check=False,
        )
        _out, rx_err = rx_proc.communicate(timeout=10.0)
    except Exception:
        rx_proc.kill()
        rx_proc.communicate()
        raise

    if tx_res.returncode != 0:
        raise RuntimeError(f"Pre-flight udp_tx_app failed: {tx_res.stderr}")
    if rx_proc.returncode != 0:
        raise RuntimeError(f"Pre-flight udp_rx_app failed: {rx_err}")
    tx_j = json.loads(tx_sum.read_text(encoding="utf-8"))
    rx_j = json.loads(rx_sum.read_text(encoding="utf-8"))
    sent = int(tx_j.get("total_pkts", 0))
    got = int(rx_j.get("unique_rx_pkts", 0))
    lost = int(rx_j.get("lost_pkts", 0))
    if sent <= 0 or got != sent or lost != 0:
        raise RuntimeError(f"Pre-flight mismatch: sent={sent}, rx={got}, lost={lost}")
    return {"passed": True, "sent_pkts": sent, "unique_rx_pkts": got, "lost_pkts": lost}


def _build_arch_plan(
    arch: str,
    topo: TopologyConfig,
    bins: dict[str, Optional[str]],
    args: argparse.Namespace,
    arch_out_dir: Path,
) -> dict[str, Any]:
    """Construct complete command plan for one architecture (for live or dry-run)."""
    arch_out_dir.mkdir(parents=True, exist_ok=True)
    topo.save_json(arch_out_dir / "topology_effective.json")
    is_sdn = arch in ("sdn_mode0", "sdn_mode1")
    k_pkt = _compute_k_pkt(args)
    ap_ch_spec = ",".join(f"{ap.ap_id}:{_ap_channel_id(ap.ap_id)}" for ap in topo.ap_zones)
    ctrl_ip_only = str(ipaddress.IPv4Interface(topo.ctrl_host_ip).ip)

    # OVS & TC plan preview
    rstp_enabled = topo.effective_rstp_enabled()
    upstream = compute_upstream_switch_neighbors(topo)
    controller_target = (
        f"tcp:{topo.ofp_controller_ip}:{topo.ofp_controller_port}" if is_sdn else ""
    )
    ovs_cmds = {
        sw.name: build_ovs_bridge_commands(
            sw.name,
            igmp_snooping=topo.igmp_snooping,
            rstp_enabled=rstp_enabled,
            trunk_ports_towards_tx=[f"{sw.name}-{n}" for n in upstream[sw.name]],
            fabric_mode=topo.fabric_mode,
            controller_target=controller_target,
            dpid_hex=sw.dpid_hex,
        )
        for sw in topo.switches
    }
    tc_cmds: dict[str, Any] = {}
    for ap in topo.ap_zones:
        if ap.mode == "virtual":
            tc_cmds[f"ap{ap.ap_id}_air"] = build_ap_air_qdisc_commands(
                f"{ap.edge_switch}-ap{ap.ap_id}", ap, ap_qdisc=topo.ap_qdisc
            )
            for ue in ap.virtual_ues:
                ch = ue.channel or ap.default_channel
                solve_gemodel_params(ch)
                tc_cmds[f"{ue.name}_channel"] = build_netem_command(
                    f"ap{ap.ap_id}_br-{ue.name}", ch
                )

    tx_if = f"{topo.tx_host_name}-eth0"
    if arch in ("n0", "n4"):
        fec_tx_cmd: list[str] = []
        vnf_in_ip = topo.multicast_group
        vnf_in_port = topo.udp_port
        vnf_egress_if = tx_if
    else:
        if topo.vnf_placement == "dedicated_vnf_host":
            vnf_in_ip = str(ipaddress.IPv4Interface(topo.vnf_host_ip).ip)
            vnf_egress_if = f"{topo.vnf_host_name}-eth0"
        else:
            vnf_in_ip = "127.0.0.1"
            vnf_egress_if = tx_if
        vnf_in_port = topo.vnf_in_port

        if arch == "n1":
            tx_mode_args = [
                "--tx-mode",
                "static_nonsdn",
                "--static-fec-pct",
                str(args.static_fec_pct),
            ]
        elif arch == "n2plus":
            tx_mode_args = [
                "--tx-mode",
                "n2plus_nonsdn",
                "--r-max",
                str(args.r_max),
                "--l-max",
                str(args.l_max),
                "--layer-schedule",
                args.layer_schedule,
                "--cap-port",
                "9102",
                "--cap-lease-ms",
                "2000",
            ]
        else:
            sdn_mode_num = "1" if arch == "sdn_mode1" else "0"
            tx_mode_args = [
                "--tx-mode",
                "sdn_raw_cidr",
                "--sdn-mode",
                sdn_mode_num,
                "--r-max",
                str(args.r_max),
                "--l-max",
                str(args.l_max),
                "--layer-schedule",
                args.layer_schedule,
                "--cap-port",
                "9102",
                "--cap-lease-ms",
                "2000",
            ]

        fec_tx_cmd = [
            str(bins["fec_tx_bin"]),
            "--in-ip",
            vnf_in_ip,
            "--in-port",
            str(vnf_in_port),
            "--flow-id",
            "1",
            *tx_mode_args,
            "--sys-dst",
            f"239.192.1.1:{topo.udp_port}",
            "--rep-dst",
            f"239.192.1.2:{topo.udp_port}",
            "--dst-port",
            str(topo.udp_port),
            "--iface",
            vnf_egress_if,
            "--dscp",
            str(args.dscp),
            "--block-ms",
            str(args.block_ms),
            "--codec",
            args.codec,
            "--rs-matrix",
            args.rs_matrix,
            "--idle-exit-ms",
            "1500",
            "--max-wait-sec",
            str(args.duration_sec + 15.0),
            "--stats-csv",
            str(arch_out_dir / "fec_tx_flow1.csv"),
            "--summary-json",
            str(arch_out_dir / "fec_tx_summary.json"),
            "--quiet",
        ]

    logging_cmd: list[str] = []
    if arch in ("n2plus", "sdn_mode0", "sdn_mode1"):
        logging_cmd = [
            sys.executable,
            str(bins["logging_server_py"]),
            "--udp-port",
            "9100",
            "--tcp-ip",
            "0.0.0.0",
            "--tcp-port",
            "9101",
            "--k-target",
            str(args.k_target),
            "--stats-csv",
            str(arch_out_dir / "telemetry_server.csv"),
            "--summary-json",
            str(arch_out_dir / "telemetry_summary.json"),
            "--quiet",
        ]

    n2plus_cmd: list[str] = []
    if arch == "n2plus":
        n2plus_cmd = [
            sys.executable,
            str(bins["n2plus_adapter_py"]),
            "--telemetry-ip",
            "10.101.0.2",
            "--telemetry-port",
            "9101",
            "--cap-dst-ip",
            "10.102.0.2",
            "--cap-dst-port",
            "9102",
            "--flow-id",
            "1",
            "--k-pkt",
            str(k_pkt),
            "--r-max",
            str(args.r_max),
            "--l-max",
            str(args.l_max),
            "--layer-schedule",
            args.layer_schedule,
            "--block-ms",
            str(args.block_ms),
            "--codec",
            args.codec,
            "--ap-channels",
            ap_ch_spec,
            "--stats-csv",
            str(arch_out_dir / "n2plus_epochs.csv"),
            "--summary-json",
            str(arch_out_dir / "n2plus_summary.json"),
            "--quiet",
        ]

    sdn_ctrl_cmd: list[str] = []
    sdn_cfg_path = arch_out_dir / "sdn_ctrl_config.json"
    if is_sdn:
        mock_map = _mock_attachment_map(topo)
        ctrl_cfg = build_sdn_ctrl_config(topo, mock_map, arch, args, arch_out_dir)
        sdn_cfg_path.write_text(json.dumps(ctrl_cfg, indent=2) + "\n", encoding="utf-8")
        sdn_ctrl_cmd = [
            sys.executable,
            str(bins["sdn_controller_py"]),
            "--config",
            str(sdn_cfg_path),
            "--ofp-tcp-listen-port",
            str(topo.ofp_controller_port),
            "--quiet",
        ]

    tx_cmds: list[list[str]] = []
    rx_cmds: list[list[str]] = []
    fec_rx_cmds: list[list[str]] = []

    if arch == "n4":
        for ap in topo.ap_zones:
            if ap.mode != "virtual":
                continue
            for ue in ap.virtual_ues:
                if not ue.subscribed:
                    continue
                ue_ip = str(ipaddress.IPv4Interface(ue.ip_cidr).ip)
                tx_cmds.append(
                    [
                        str(bins["tx_bin"]),
                        "--dst-ip",
                        ue_ip,
                        "--dst-port",
                        str(topo.udp_port),
                        "--iface",
                        tx_if,
                        "--profile",
                        args.profile,
                        "--rate-mbps",
                        str(args.rate_mbps),
                        "--pkt-bytes",
                        str(args.pkt_bytes),
                        "--max-payload",
                        str(args.pkt_bytes),
                        "--fps",
                        str(args.fps),
                        "--gop",
                        str(args.gop),
                        "--dscp",
                        str(args.dscp),
                        "--clock",
                        "monotonic",
                        "--duration-sec",
                        str(args.duration_sec),
                        "--stats-csv",
                        str(arch_out_dir / f"tx_ue{ue.ue_id}.csv"),
                        "--summary-json",
                        str(
                            arch_out_dir
                            / ("tx_summary.json" if ue.ue_id == 1 else f"tx_ue{ue.ue_id}_summary.json")
                        ),
                        "--quiet",
                    ]
                )
    else:
        tx_cmds.append(
            [
                str(bins["tx_bin"]),
                "--dst-ip",
                vnf_in_ip,
                "--dst-port",
                str(vnf_in_port),
                "--iface",
                tx_if,
                "--profile",
                args.profile,
                "--rate-mbps",
                str(args.rate_mbps),
                "--pkt-bytes",
                str(args.pkt_bytes),
                "--max-payload",
                str(args.pkt_bytes),
                "--fps",
                str(args.fps),
                "--gop",
                str(args.gop),
                "--dscp",
                str(args.dscp),
                "--clock",
                "monotonic",
                "--duration-sec",
                str(args.duration_sec),
                "--stats-csv",
                str(arch_out_dir / "tx_flow1.csv"),
                "--summary-json",
                str(arch_out_dir / "tx_summary.json"),
                "--quiet",
            ]
        )

    fb_mode = (
        args.feedback_mode if arch in ("n2plus", "sdn_mode0", "sdn_mode1") else "off"
    )
    for ap in topo.ap_zones:
        if ap.mode != "virtual":
            continue
        for ue in ap.virtual_ues:
            if not ue.subscribed:
                continue
            ue_if = f"{ue.name}-eth0"
            if arch in ("n0", "n4"):
                extra_mcast = (
                    ["--multicast-group", topo.multicast_group, "--iface", ue_if]
                    if arch == "n0"
                    else ["--iface", ue_if]
                )
                rx_cmds.append(
                    [
                        str(bins["rx_bin"]),
                        "--listen-ip",
                        "0.0.0.0",
                        "--listen-port",
                        str(topo.udp_port),
                        *extra_mcast,
                        "--ue-id",
                        str(ue.ue_id),
                        "--flow-id",
                        "1",
                        "--idle-exit-ms",
                        "2000",
                        "--max-wait-sec",
                        str(args.duration_sec + 15.0),
                        "--stats-csv",
                        str(arch_out_dir / f"rx_ue{ue.ue_id}.csv"),
                        "--summary-json",
                        str(arch_out_dir / f"rx_ue{ue.ue_id}_summary.json"),
                        "--quiet",
                    ]
                )
            else:
                rx_cmds.append(
                    [
                        str(bins["rx_bin"]),
                        "--listen-ip",
                        "127.0.0.1",
                        "--listen-port",
                        "5002",
                        "--ue-id",
                        str(ue.ue_id),
                        "--flow-id",
                        "1",
                        "--idle-exit-ms",
                        "2500",
                        "--max-wait-sec",
                        str(args.duration_sec + 15.0),
                        "--stats-csv",
                        str(arch_out_dir / f"rx_ue{ue.ue_id}.csv"),
                        "--summary-json",
                        str(arch_out_dir / f"rx_ue{ue.ue_id}_summary.json"),
                        "--quiet",
                    ]
                )
                fec_rx_cmds.append(
                    [
                        str(bins["fec_rx_bin"]),
                        "--listen-port",
                        str(topo.udp_port),
                        "--sys-group",
                        "239.192.1.1",
                        "--rep-group",
                        "239.192.1.2",
                        "--iface",
                        ue_if,
                        "--ue-id",
                        str(ue.ue_id),
                        "--ap-id",
                        str(ap.ap_id),
                        "--flow-id",
                        "1",
                        "--app-ip",
                        "127.0.0.1",
                        "--app-port",
                        "5002",
                        "--partial-decode",
                        args.partial_decode,
                        "--decode-timeout-ms",
                        "250",
                        "--feedback-mode",
                        fb_mode,
                        "--fb-ip",
                        ctrl_ip_only,
                        "--fb-port",
                        "9100",
                        "--idle-exit-ms",
                        "2000",
                        "--max-wait-sec",
                        str(args.duration_sec + 15.0),
                        "--stats-csv",
                        str(arch_out_dir / f"fec_rx_ue{ue.ue_id}.csv"),
                        "--summary-json",
                        str(arch_out_dir / f"fec_rx_ue{ue.ue_id}_summary.json"),
                        "--quiet",
                    ]
                )

    h3_schedule: list[dict[str, Any]] = []
    if args.exp == "h3":
        t1 = round(args.duration_sec / 3.0, 2)
        t2 = round(2.0 * args.duration_sec / 3.0, 2)
        h3_schedule = [
            {"t_sec": 0.0, "ap_id": 2, "loss_pct": 2.0, "mean_burst_len": 1.5},
            {"t_sec": t1, "ap_id": 2, "loss_pct": 22.0, "mean_burst_len": 4.0},
            {"t_sec": t2, "ap_id": 2, "loss_pct": 2.0, "mean_burst_len": 1.5},
        ]

    return {
        "exp": args.exp,
        "arch": arch,
        "fabric_mode": topo.fabric_mode,
        "igmp_snooping": topo.igmp_snooping,
        "ap_qdisc": topo.ap_qdisc,
        "vnf_placement": topo.vnf_placement,
        "effective_rstp": rstp_enabled,
        "k_pkt": k_pkt,
        "ovs_commands": ovs_cmds,
        "tc_commands": tc_cmds,
        "logging_cmd": logging_cmd,
        "n2plus_cmd": n2plus_cmd,
        "sdn_ctrl_cmd": sdn_ctrl_cmd,
        "sdn_ctrl_config_path": str(sdn_cfg_path) if is_sdn else "",
        "fec_tx_cmd": fec_tx_cmd,
        "tx_cmds": tx_cmds,
        "fec_rx_cmds": fec_rx_cmds,
        "rx_cmds": rx_cmds,
        "h3_schedule": h3_schedule,
    }


def _execute_live_arch(
    arch: str,
    topo: TopologyConfig,
    bins: dict[str, Optional[str]],
    args: argparse.Namespace,
    arch_out_dir: Path,
) -> list[dict[str, Any]]:
    """Run one live Mininet architecture end-to-end and return summary rows."""
    arch_out_dir.mkdir(parents=True, exist_ok=True)
    topo.save_json(arch_out_dir / "topology_effective.json")
    plan = _build_arch_plan(arch, topo, bins, args, arch_out_dir)

    is_sdn = arch in ("sdn_mode0", "sdn_mode1")
    fabric = HybridMininetFabric(topo, enable_ctrl_mgmt_veth=True)
    bg_root_procs: list[Any] = []
    ctrl_ns_procs: list[Any] = []
    rx_procs: list[Any] = []
    fec_rx_procs: list[Any] = []
    fec_tx_proc: Any = None
    iperf_srv_procs: list[Any] = []
    iperf_cli_procs: list[tuple[Any, Any]] = []
    pcap_proc: Any = None
    pcap_path = arch_out_dir / "tx_multicast.pcap"

    try:
        fabric.start()
        attach_map = fabric.export_sdn_attachment_map()

        if is_sdn:
            ctrl_cfg = build_sdn_ctrl_config(topo, attach_map, arch, args, arch_out_dir)
            cfg_path = arch_out_dir / "sdn_ctrl_config.json"
            cfg_path.write_text(json.dumps(ctrl_cfg, indent=2) + "\n", encoding="utf-8")
            sdn_proc = subprocess.Popen(
                [
                    sys.executable,
                    str(bins["sdn_controller_py"]),
                    "--config",
                    str(cfg_path),
                    "--ofp-tcp-listen-port",
                    str(topo.ofp_controller_port),
                    "--quiet",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            bg_root_procs.append(sdn_proc)
            # Wait 1.5s for OVS OpenFlow 1.3 handshake, Table-0 rules, and LLDP discovery
            time.sleep(1.5)

        if not fabric.check_connectivity():
            raise RuntimeError(f"[{arch}] L2 connectivity check failed")

        if plan["logging_cmd"]:
            h_ctrl = fabric.hosts[topo.ctrl_host_name]
            ctrl_ns_procs.append(
                h_ctrl.popen(
                    plan["logging_cmd"],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                )
            )
            time.sleep(0.25)

        if plan["n2plus_cmd"]:
            bg_root_procs.append(
                subprocess.Popen(
                    plan["n2plus_cmd"],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                )
            )
            time.sleep(0.2)

        h_tx = fabric.hosts[topo.tx_host_name]
        tx_if = fabric.host_ifaces[topo.tx_host_name]
        if arch not in ("n0", "n4") and topo.vnf_placement == "dedicated_vnf_host":
            vnf_node = fabric.hosts[topo.vnf_host_name]
            vnf_if = fabric.host_ifaces[topo.vnf_host_name]
        else:
            vnf_node = h_tx
            vnf_if = tx_if

        # Launch UE receivers & FEC decoders
        rx_idx = 0
        for ap in topo.ap_zones:
            if ap.mode != "virtual":
                continue
            for ue in ap.virtual_ues:
                if not ue.subscribed:
                    continue
                ue_host = fabric.ue_host_by_id[ue.ue_id]
                ue_if = fabric.host_ifaces[ue.name]
                rx_cmd = list(plan["rx_cmds"][rx_idx])
                if "--iface" in rx_cmd:
                    i_pos = rx_cmd.index("--iface")
                    rx_cmd[i_pos + 1] = ue_if
                rx_procs.append(
                    ue_host.popen(rx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                )
                if plan["fec_rx_cmds"]:
                    frx_cmd = list(plan["fec_rx_cmds"][rx_idx])
                    i_pos = frx_cmd.index("--iface")
                    frx_cmd[i_pos + 1] = ue_if
                    fec_rx_procs.append(
                        ue_host.popen(
                            frx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE
                        )
                    )
                rx_idx += 1

        time.sleep(0.6)

        if args.pcap and bins["tcpdump_bin"]:
            pcap_proc = vnf_node.popen(
                [
                    str(bins["tcpdump_bin"]),
                    "-i",
                    vnf_if,
                    "-s",
                    "0",
                    "-U",
                    "-w",
                    str(pcap_path),
                    "udp",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
            )
            time.sleep(0.2)

        if plan["fec_tx_cmd"]:
            ftx_cmd = list(plan["fec_tx_cmd"])
            i_pos = ftx_cmd.index("--iface")
            ftx_cmd[i_pos + 1] = vnf_if
            fec_tx_proc = vnf_node.popen(
                ftx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE
            )
            time.sleep(0.2)

        if args.with_iperf3 and bins["iperf3_bin"]:
            uc_srv_ip = str(ipaddress.IPv4Interface(topo.uc_server_ip).ip)
            h_uc = fabric.hosts[topo.uc_server_name]
            cohosted = [
                ap
                for ap in topo.ap_zones
                if ap.mode == "virtual" and ap.enable_cohosted_unicast
            ]
            for ap in cohosted:
                iperf_srv_procs.append(
                    h_uc.popen(
                        [
                            str(bins["iperf3_bin"]),
                            "-s",
                            "-B",
                            uc_srv_ip,
                            "-p",
                            str(5200 + ap.ap_id),
                        ],
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )
                )
            if cohosted:
                time.sleep(0.25)
            iperf_dur = str(max(1, int(round(args.duration_sec))))
            for ap in cohosted:
                uc_host = fabric.unicast_host_by_ap[ap.ap_id]
                fh = (arch_out_dir / f"iperf_ap{ap.ap_id}.json").open("w", encoding="utf-8")
                proc = uc_host.popen(
                    [
                        str(bins["iperf3_bin"]),
                        "-c",
                        uc_srv_ip,
                        "-p",
                        str(5200 + ap.ap_id),
                        "-R",
                        "-t",
                        iperf_dur,
                        "-J",
                    ],
                    stdout=fh,
                    stderr=subprocess.PIPE,
                )
                iperf_cli_procs.append((proc, fh))

        tx_procs: list[Any] = []
        for tcmd in plan["tx_cmds"]:
            cmd_copy = list(tcmd)
            i_pos = cmd_copy.index("--iface")
            cmd_copy[i_pos + 1] = tx_if
            tx_procs.append(
                h_tx.popen(cmd_copy, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            )

        if args.exp == "h3" and 2 in fabric.ap_bridges:
            t_start = time.monotonic()
            t1 = args.duration_sec / 3.0
            t2 = 2.0 * args.duration_sec / 3.0
            while time.monotonic() - t_start < t1:
                time.sleep(0.2)
            fabric.update_ap_channel(2, ChannelGemodelSpec(22.0, 4.0))
            while time.monotonic() - t_start < t2:
                time.sleep(0.2)
            fabric.update_ap_channel(2, ChannelGemodelSpec(2.0, 1.5))

        for tproc in tx_procs:
            _o, err = tproc.communicate(timeout=args.duration_sec + 15.0)
            if tproc.returncode != 0:
                raise RuntimeError(
                    f"udp_tx_app failed ({tproc.returncode}): "
                    f"{err.decode('utf-8', errors='replace')}"
                )

        deadline = time.monotonic() + args.duration_sec + 8.0
        if fec_tx_proc is not None:
            try:
                fec_tx_proc.communicate(timeout=max(1.0, deadline - time.monotonic()))
            except subprocess.TimeoutExpired:
                fec_tx_proc.terminate()
                fec_tx_proc.communicate(timeout=2.0)

        for p in fec_rx_procs + rx_procs:
            try:
                p.communicate(timeout=max(1.0, deadline - time.monotonic()))
            except subprocess.TimeoutExpired:
                p.terminate()
                p.communicate(timeout=2.0)

        for p, fh in iperf_cli_procs:
            try:
                p.communicate(timeout=max(1.0, deadline - time.monotonic()))
            except subprocess.TimeoutExpired:
                p.terminate()
                p.communicate(timeout=2.0)
            finally:
                fh.close()
    finally:
        if pcap_proc is not None:
            if pcap_proc.poll() is None:
                pcap_proc.terminate()
                try:
                    pcap_proc.communicate(timeout=3.0)
                except subprocess.TimeoutExpired:
                    pcap_proc.kill()
                    pcap_proc.communicate(timeout=2.0)
            if pcap_path.is_file():
                os.chmod(pcap_path, 0o644)

        for p in ([fec_tx_proc] if fec_tx_proc is not None else []) + fec_rx_procs + rx_procs:
            if p.poll() is None:
                p.terminate()
        for p, fh in iperf_cli_procs:
            if p.poll() is None:
                p.terminate()
            if not fh.closed:
                fh.close()
        for p in iperf_srv_procs + ctrl_ns_procs + bg_root_procs:
            if p.poll() is None:
                p.terminate()
                try:
                    p.communicate(timeout=3.0)
                except subprocess.TimeoutExpired:
                    p.kill()
                    p.communicate(timeout=2.0)
        fabric.stop()

    return _collect_arch_rows(args.exp, arch, topo, arch_out_dir, args)


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    """Parse Phase 3 Exp H1–H3 CLI arguments."""
    p = argparse.ArgumentParser(
        description="Phase 3 Unified Benchmark Runner (Exp H1, H2, H3)"
    )
    p.add_argument("--exp", default="h2", choices=["h1", "h2", "h3", "custom"])
    p.add_argument(
        "--arch",
        default="sdn_mode0",
        choices=["n0", "n1", "n2plus", "n4", "sdn_mode0", "sdn_mode1", "all"],
    )
    p.add_argument(
        "--preset",
        default=None,
        choices=["single_ap_1sw", "tree_3sw", "tia942_6sw", "linear_n"],
    )
    p.add_argument("--topo-json", default="")
    p.add_argument(
        "--vnf-placement",
        default="colocated_tx",
        choices=["colocated_tx", "dedicated_vnf_host"],
    )
    p.add_argument("--ap-qdisc", default="wmm_dscp", choices=["wmm_dscp", "fifo"])
    p.add_argument("--l-max", type=int, default=8)
    p.add_argument(
        "--layer-schedule",
        default="log",
        choices=["log", "unit", "uniform", "pow2"],
    )
    p.add_argument(
        "--comp-mode",
        default="aligned_cidr",
        choices=["aligned_cidr", "unaligned_dyadic", "exact_of10"],
    )
    p.add_argument("--codec", default="auto", choices=["auto", "rs256", "raptorq"])
    p.add_argument(
        "--rs-matrix",
        default="rfc6865_vandermonde",
        choices=["rfc6865_vandermonde", "cauchy"],
    )
    p.add_argument("--partial-decode", default="on", choices=["on", "off"])
    p.add_argument(
        "--feedback-mode",
        default="compact_et_udp",
        choices=["compact_et_udp", "rfc3611_rtcp_xr"],
    )
    p.add_argument("--static-fec-pct", type=float, default=40.0)
    p.add_argument("--r-max", type=int, default=64)
    p.add_argument("--k-target", type=int, default=30)
    p.add_argument("--ap1-loss", type=float, default=None)
    p.add_argument("--ap1-burst", type=float, default=None)
    p.add_argument("--ap2-loss", type=float, default=None)
    p.add_argument("--ap2-burst", type=float, default=None)
    p.add_argument("--ues-per-ap", type=int, default=2)
    p.add_argument("--air-rate-mbps", type=float, default=32.0)
    p.add_argument("--linear-hops", type=int, default=4)
    p.add_argument("--profile", default="cbr", choices=["cbr", "vbr_video", "digital_twin", "trace"])
    p.add_argument("--rate-mbps", type=float, default=4.0)
    p.add_argument("--pkt-bytes", type=int, default=1316)
    p.add_argument("--fps", type=float, default=30.0)
    p.add_argument("--gop", type=int, default=30)
    p.add_argument("--dscp", type=int, default=32)
    p.add_argument("--block-ms", type=int, default=200)
    p.add_argument("--duration-sec", type=float, default=20.0)
    p.add_argument("--with-iperf3", action="store_true")
    p.add_argument("--pcap", action="store_true")
    p.add_argument("--run-id", default="")
    p.add_argument("--out-dir", default="")
    p.add_argument("--dry-run", action="store_true")
    return p.parse_args(argv)


def main(argv: Optional[list[str]] = None) -> int:
    """Entry point for Phase 3 unified benchmark runner."""
    args = parse_args(argv)
    arches = ALL_ARCHES if args.arch == "all" else [args.arch]
    bins = _resolve_binaries(
        arches=arches,
        require_iperf3=args.with_iperf3,
        require_tcpdump=args.pcap,
        dry_run=args.dry_run,
    )

    run_id = args.run_id or datetime.now().strftime("%Y%m%d_%H%M%S")
    out_dir = (
        Path(args.out_dir)
        if args.out_dir
        else Path("/dev/shm/sdn_fec_testbed") / f"exp_{args.exp}_{run_id}"
    )
    out_dir.mkdir(parents=True, exist_ok=True)

    if args.dry_run:
        arch_plans: dict[str, Any] = {}
        all_rows: list[dict[str, Any]] = []
        for arch in arches:
            topo = _build_topology_for_arch(arch, args)
            arch_dir = out_dir / arch if len(arches) > 1 else out_dir
            arch_plans[arch] = _build_arch_plan(arch, topo, bins, args, arch_dir)
            all_rows.extend(_collect_arch_rows(args.exp, arch, topo, arch_dir, args))

        preflight = _run_localhost_preflight(
            str(bins["tx_bin"]), str(bins["rx_bin"]), out_dir
        )
        plan_bundle = {
            "exp": args.exp,
            "arches": arches,
            "plans": arch_plans,
            "preflight_localhost": preflight,
        }
        (out_dir / "dry_run_plan.json").write_text(
            json.dumps(plan_bundle, indent=2) + "\n", encoding="utf-8"
        )
        comp = write_comparison_outputs(args.exp, all_rows, out_dir, dry_run=True)
        print(
            f"[EXP-{args.exp.upper()} DRY-RUN PASS] arches={','.join(arches)} "
            f"preflight_pkts={preflight['unique_rx_pkts']}/{preflight['sent_pkts']} "
            f"csv={comp['csv_path']} out_dir={out_dir}"
        )
        return 0

    if os.geteuid() != 0:
        print(
            f"ERROR: Live Mininet execution requires root privileges.\n"
            f"Re-run with:\n  sudo {sys.executable} {Path(__file__).resolve()} {' '.join(sys.argv[1:])}",
            file=sys.stderr,
        )
        return 1

    all_rows = []
    for arch in arches:
        topo = _build_topology_for_arch(arch, args)
        arch_dir = out_dir / arch if len(arches) > 1 else out_dir
        rows = _execute_live_arch(arch, topo, bins, args, arch_dir)
        all_rows.extend(rows)

    comp = write_comparison_outputs(args.exp, all_rows, out_dir, dry_run=False)
    print(f"\n=== Phase 3 Exp-{args.exp.upper()} Comparison (run_id={run_id}) ===")
    print(comp["table_text"])
    print(f"\nArtifacts saved under: {out_dir}")
    print(f"  CSV : {comp['csv_path']}")
    print(f"  JSON: {comp['json_path']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
