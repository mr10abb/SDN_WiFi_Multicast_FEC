#!/usr/bin/env python3
"""Phase 2 Static AL-FEC (N0 vs N1) Mininet & Dual-VNF Placement Orchestrator."""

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
    TopologyConfig,
    make_preset_topology,
    solve_gemodel_params,
)


PHASE2_CSV_COLUMNS = [
    "run_id",
    "topo_name",
    "mode",
    "vnf_placement",
    "codec_config",
    "active_codec",
    "igmp_snooping",
    "ap_id",
    "ap_name",
    "ue_id",
    "ue_name",
    "subscribed",
    "target_loss_pct",
    "target_burst_len",
    "pre_fec_loss_pct",
    "post_fec_pdr",
    "frame_delivery_ratio",
    "keyframe_delivery_ratio",
    "goodput_mbps",
    "sys_0ms_pkts",
    "fec_recovered_pkts",
    "partial_salvaged_pkts",
    "enc_us_mean",
    "dec_us_mean",
    "ap_unicast_tcp_mbps",
]


def _resolve_phase2_binaries(
    require_fec_bins: bool,
    require_iperf3: bool,
    require_tcpdump: bool,
) -> dict[str, Optional[str]]:
    """Resolve Phase 2 C++ and system binary paths."""
    build_dir = TESTBED_ROOT / "build-x86_64"
    tx_bin = build_dir / "udp_tx_app"
    rx_bin = build_dir / "udp_rx_app"
    fec_tx_bin = build_dir / "fec_tx_labeller"
    fec_rx_bin = build_dir / "fec_rx_decoder"

    for path in (tx_bin, rx_bin):
        if not path.is_file() or not os.access(path, os.X_OK):
            raise FileNotFoundError(
                f"Required executable not found or not executable: {path}"
            )
    if require_fec_bins:
        for path in (fec_tx_bin, fec_rx_bin):
            if not path.is_file() or not os.access(path, os.X_OK):
                raise FileNotFoundError(
                    f"Required FEC executable not found or not executable: {path}"
                )

    iperf3_bin = shutil.which("iperf3")
    if require_iperf3 and not iperf3_bin:
        raise FileNotFoundError("'iperf3' binary not found in PATH")
    tcpdump_bin = shutil.which("tcpdump")
    if require_tcpdump and not tcpdump_bin:
        raise FileNotFoundError("'tcpdump' binary not found in PATH")

    return {
        "tx_bin": str(tx_bin),
        "rx_bin": str(rx_bin),
        "fec_tx_bin": str(fec_tx_bin),
        "fec_rx_bin": str(fec_rx_bin),
        "iperf3_bin": iperf3_bin,
        "tcpdump_bin": tcpdump_bin,
    }


def _extract_iperf_mbps(iperf_path: Path) -> float:
    """Extract throughput Mbps from `iperf3 -J` output."""
    if not iperf_path.is_file():
        return 0.0
    try:
        data = json.loads(iperf_path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError):
        return 0.0
    end = data.get("end", {})
    sum_recv = end.get("sum_received")
    if isinstance(sum_recv, dict) and "bits_per_second" in sum_recv:
        return float(sum_recv["bits_per_second"]) / 1e6
    sum_sent = end.get("sum_sent")
    if isinstance(sum_sent, dict) and "bits_per_second" in sum_sent:
        return float(sum_sent["bits_per_second"]) / 1e6
    return 0.0


def _format_phase2_table(rows: list[dict[str, Any]]) -> str:
    """Format aligned Phase 2 summary table."""
    headers = [
        "AP",
        "UE",
        "Mode",
        "Codec",
        "Placement",
        "PreFEC%",
        "PostPDR",
        "FramePDR",
        "KFPDR",
        "Goodput",
        "Sys0ms",
        "FecRec",
        "PartSalv",
        "EncUs",
        "DecUs",
        "TCP Mbps",
    ]
    formatted_rows: list[list[str]] = []
    for r in rows:
        formatted_rows.append(
            [
                str(r["ap_name"]),
                str(r["ue_name"]),
                str(r["mode"]),
                str(r["active_codec"]),
                str(r["vnf_placement"]),
                f"{r['pre_fec_loss_pct']:.2f}",
                f"{r['post_fec_pdr']:.4f}",
                f"{r['frame_delivery_ratio']:.4f}",
                f"{r['keyframe_delivery_ratio']:.4f}",
                f"{r['goodput_mbps']:.3f}",
                str(r["sys_0ms_pkts"]),
                str(r["fec_recovered_pkts"]),
                str(r["partial_salvaged_pkts"]),
                f"{r['enc_us_mean']:.1f}",
                f"{r['dec_us_mean']:.1f}",
                f"{r['ap_unicast_tcp_mbps']:.2f}",
            ]
        )

    widths = [len(h) for h in headers]
    for frow in formatted_rows:
        for idx, val in enumerate(frow):
            widths[idx] = max(widths[idx], len(val))

    def _fmt_line(cols: list[str]) -> str:
        parts = []
        for idx, val in enumerate(cols):
            if idx <= 4:
                parts.append(val.ljust(widths[idx]))
            else:
                parts.append(val.rjust(widths[idx]))
        return " | ".join(parts)

    sep = "-+-".join("-" * w for w in widths)
    lines = [_fmt_line(headers), sep]
    for frow in formatted_rows:
        lines.append(_fmt_line(frow))
    return "\n".join(lines)


def aggregate_phase2_results(
    topo: TopologyConfig,
    out_dir: str | Path,
    mode: str = "n1",
    codec_config: str = "auto",
    run_id: str = "",
    dry_run: bool = False,
) -> dict[str, Any]:
    """Aggregate TX, FEC TX, per-UE FEC RX, per-UE App RX, and iperf3 JSONs."""
    out_path = Path(out_dir)
    out_path.mkdir(parents=True, exist_ok=True)
    effective_run_id = run_id or out_path.name

    def _load_opt(path: Path) -> dict[str, Any]:
        if path.is_file():
            return json.loads(path.read_text(encoding="utf-8"))
        return {}

    tx_summary = _load_opt(out_path / "tx_summary.json")
    fec_tx_summary = _load_opt(out_path / "fec_tx_summary.json")

    ap_unicast_mbps: dict[str, float] = {}
    for ap in topo.ap_zones:
        ap_unicast_mbps[ap.name] = _extract_iperf_mbps(
            out_path / f"iperf_ap{ap.ap_id}.json"
        )

    enc_us_mean = float(fec_tx_summary.get("enc_us_mean", 0.0))
    tx_active_codec = str(
        fec_tx_summary.get(
            "active_codec", "NONE" if mode == "n0" else codec_config.upper()
        )
    )

    ue_rows: list[dict[str, Any]] = []
    for ap in topo.ap_zones:
        tcp_mbps = ap_unicast_mbps.get(ap.name, 0.0)
        for ue in ap.virtual_ues:
            ch = ue.channel or ap.default_channel
            rx = _load_opt(out_path / f"rx_ue{ue.ue_id}_summary.json")
            fec_rx = _load_opt(out_path / f"fec_rx_ue{ue.ue_id}_summary.json")

            post_pdr = float(rx.get("pkt_delivery_ratio", 0.0))
            frame_pdr = float(rx.get("frame_delivery_ratio", 0.0))
            if "keyframe_delivery_ratio" in rx:
                kf_pdr = float(rx["keyframe_delivery_ratio"])
            else:
                kf_obs = int(rx.get("keyframes_observed", 0))
                kf_cmp = int(rx.get("keyframes_complete", 0))
                kf_pdr = (float(kf_cmp) / float(kf_obs)) if kf_obs > 0 else 0.0

            if mode == "n0":
                pre_fec_loss_pct = (
                    float(rx["pre_fec_loss_rate"]) * 100.0
                    if "pre_fec_loss_rate" in rx
                    else 0.0
                )
                sys_0ms = int(rx.get("unique_rx_pkts", rx.get("total_rx_datagrams", 0)))
                fec_rec = 0
                part_salv = 0
                dec_us = 0.0
                active_codec = "NONE"
            else:
                sys_sent = int(fec_tx_summary.get("sys_pkts_sent", 0))
                if sys_sent > 0 and "sys_passthrough_pkts" in fec_rx:
                    sys_pass = int(fec_rx.get("sys_passthrough_pkts", 0))
                    pre_fec_loss_pct = (
                        100.0 * max(0, sys_sent - sys_pass) / float(sys_sent)
                    )
                elif "pre_fec_loss_pct" in fec_rx:
                    pre_fec_loss_pct = float(fec_rx["pre_fec_loss_pct"])
                elif "pre_fec_loss_rate" in fec_rx:
                    pre_fec_loss_pct = float(fec_rx["pre_fec_loss_rate"]) * 100.0
                elif "obs_sys_pkts" in fec_rx and int(fec_rx["obs_sys_pkts"]) > 0:
                    obs_sys = int(fec_rx["obs_sys_pkts"])
                    erased_sys = int(fec_rx.get("erased_sys_pkts", 0))
                    pre_fec_loss_pct = 100.0 * erased_sys / float(obs_sys)
                else:
                    obs_sys = int(fec_rx.get("sys_pkts_observed", 0))
                    erased_sys = int(fec_rx.get("sys_pkts_erased", 0))
                    denom = obs_sys + erased_sys
                    pre_fec_loss_pct = (100.0 * erased_sys / denom) if denom > 0 else 0.0

                sys_0ms = int(
                    fec_rx.get(
                        "sys_passthrough_pkts",
                        fec_rx.get("sys_pkts_passthrough", rx.get("unique_rx_pkts", 0)),
                    )
                )
                fec_rec = int(
                    fec_rx.get(
                        "fec_recovered_pkts",
                        fec_rx.get("recovered_adus", 0),
                    )
                )
                part_salv = int(
                    fec_rx.get(
                        "partial_salvaged_pkts",
                        fec_rx.get("partial_recovered_adus", 0),
                    )
                )
                dec_us = float(fec_rx.get("dec_us_mean", 0.0))
                codec_id_map = {0: "RS_256", 1: "RAPTORQ", 2: "CAUCHY_RS_256"}
                raw_codec = str(fec_rx.get("active_codec", "")).strip()
                if raw_codec and raw_codec.upper() != "NONE":
                    active_codec = raw_codec
                elif (
                    "active_codec_id" in fec_rx
                    and int(fec_rx["active_codec_id"]) in codec_id_map
                ):
                    active_codec = codec_id_map[int(fec_rx["active_codec_id"])]
                else:
                    active_codec = tx_active_codec

            row = {
                "run_id": effective_run_id,
                "topo_name": topo.name,
                "mode": mode,
                "vnf_placement": topo.vnf_placement,
                "codec_config": codec_config,
                "active_codec": active_codec,
                "igmp_snooping": topo.igmp_snooping,
                "ap_id": ap.ap_id,
                "ap_name": ap.name,
                "ue_id": ue.ue_id,
                "ue_name": ue.name,
                "subscribed": ue.subscribed,
                "target_loss_pct": float(ch.loss_pct),
                "target_burst_len": float(ch.mean_burst_len),
                "pre_fec_loss_pct": round(pre_fec_loss_pct, 4),
                "post_fec_pdr": round(post_pdr, 6),
                "frame_delivery_ratio": round(frame_pdr, 6),
                "keyframe_delivery_ratio": round(kf_pdr, 6),
                "goodput_mbps": float(rx.get("goodput_mbps", 0.0)),
                "sys_0ms_pkts": sys_0ms,
                "fec_recovered_pkts": fec_rec,
                "partial_salvaged_pkts": part_salv,
                "enc_us_mean": round(enc_us_mean, 2),
                "dec_us_mean": round(dec_us, 2),
                "ap_unicast_tcp_mbps": round(tcp_mbps, 4),
            }
            ue_rows.append(row)

    csv_path = out_path / "phase2_summary.csv"
    with csv_path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=PHASE2_CSV_COLUMNS)
        writer.writeheader()
        for row in ue_rows:
            writer.writerow(row)

    table_text = _format_phase2_table(ue_rows)
    payload = {
        "topology_name": topo.name,
        "mode": mode,
        "vnf_placement": topo.vnf_placement,
        "tx_summary": tx_summary,
        "fec_tx_summary": fec_tx_summary,
        "ue_rows": ue_rows,
        "ap_unicast_mbps": ap_unicast_mbps,
        "dry_run": dry_run,
    }
    json_path = out_path / "phase2_summary.json"
    json_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")

    return {
        **payload,
        "csv_path": str(csv_path),
        "json_path": str(json_path),
        "table_text": table_text,
    }


def _build_tx_cmd(
    tx_bin: str,
    topo: TopologyConfig,
    dst_ip: str,
    dst_port: int,
    tx_ifname: str,
    args: argparse.Namespace,
    out_dir: Path,
) -> list[str]:
    return [
        tx_bin,
        "--dst-ip",
        dst_ip,
        "--dst-port",
        str(dst_port),
        "--iface",
        tx_ifname,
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
        str(out_dir / "tx_flow1.csv"),
        "--summary-json",
        str(out_dir / "tx_summary.json"),
        "--quiet",
    ]


def _build_fec_tx_cmd(
    fec_tx_bin: str,
    topo: TopologyConfig,
    in_ip: str,
    egress_ifname: str,
    args: argparse.Namespace,
    out_dir: Path,
) -> list[str]:
    return [
        fec_tx_bin,
        "--in-ip",
        in_ip,
        "--in-port",
        str(topo.vnf_in_port),
        "--flow-id",
        "1",
        "--tx-mode",
        "static_nonsdn",
        "--sys-dst",
        f"239.192.1.1:{topo.udp_port}",
        "--rep-dst",
        f"239.192.1.2:{topo.udp_port}",
        "--dst-port",
        str(topo.udp_port),
        "--iface",
        egress_ifname,
        "--dscp",
        str(args.dscp),
        "--block-ms",
        str(args.block_ms),
        "--vbr3-sym-bytes",
        str(args.vbr3_sym_bytes),
        "--vbr3-m-pack",
        str(args.vbr3_m_pack),
        "--codec",
        args.codec,
        "--rs-matrix",
        args.rs_matrix,
        "--static-fec-pct",
        str(args.static_fec_pct),
        "--static-repair-pkts",
        str(args.static_repair_pkts),
        "--idle-exit-ms",
        "1500",
        "--max-wait-sec",
        str(args.duration_sec + 15.0),
        "--stats-csv",
        str(out_dir / "fec_tx_flow1.csv"),
        "--summary-json",
        str(out_dir / "fec_tx_summary.json"),
        "--quiet",
    ]


def _build_fec_rx_cmd(
    fec_rx_bin: str,
    topo: TopologyConfig,
    ue_id: int,
    ap_id: int,
    ue_ifname: str,
    args: argparse.Namespace,
    out_dir: Path,
) -> list[str]:
    return [
        fec_rx_bin,
        "--listen-port",
        str(topo.udp_port),
        "--sys-group",
        "239.192.1.1",
        "--rep-group",
        "239.192.1.2",
        "--iface",
        ue_ifname,
        "--ue-id",
        str(ue_id),
        "--ap-id",
        str(ap_id),
        "--flow-id",
        "1",
        "--app-ip",
        "127.0.0.1",
        "--app-port",
        "5002",
        "--vbr3-sym-bytes",
        str(args.vbr3_sym_bytes),
        "--partial-decode",
        args.partial_decode,
        "--decode-timeout-ms",
        "250",
        "--feedback-mode",
        args.feedback_mode,
        "--idle-exit-ms",
        "2000",
        "--max-wait-sec",
        str(args.duration_sec + 15.0),
        "--stats-csv",
        str(out_dir / f"fec_rx_ue{ue_id}.csv"),
        "--summary-json",
        str(out_dir / f"fec_rx_ue{ue_id}_summary.json"),
        "--quiet",
    ]


def _build_app_rx_cmd(
    rx_bin: str,
    topo: TopologyConfig,
    ue_id: int,
    ue_ifname: str,
    args: argparse.Namespace,
    out_dir: Path,
) -> list[str]:
    if args.mode == "n0":
        return [
            rx_bin,
            "--listen-ip",
            "0.0.0.0",
            "--listen-port",
            str(topo.udp_port),
            "--multicast-group",
            topo.multicast_group,
            "--iface",
            ue_ifname,
            "--ue-id",
            str(ue_id),
            "--flow-id",
            "1",
            "--idle-exit-ms",
            "2000",
            "--max-wait-sec",
            str(args.duration_sec + 15.0),
            "--stats-csv",
            str(out_dir / f"rx_ue{ue_id}.csv"),
            "--summary-json",
            str(out_dir / f"rx_ue{ue_id}_summary.json"),
            "--quiet",
        ]
    return [
        rx_bin,
        "--listen-ip",
        "127.0.0.1",
        "--listen-port",
        "5002",
        "--ue-id",
        str(ue_id),
        "--flow-id",
        "1",
        "--idle-exit-ms",
        "2500",
        "--max-wait-sec",
        str(args.duration_sec + 15.0),
        "--stats-csv",
        str(out_dir / f"rx_ue{ue_id}.csv"),
        "--summary-json",
        str(out_dir / f"rx_ue{ue_id}_summary.json"),
        "--quiet",
    ]


def _run_localhost_preflight(
    tx_bin: str, rx_bin: str, out_dir: Path
) -> dict[str, Any]:
    """Run an unprivileged 0.35s localhost `udp_tx_app -> udp_rx_app` check."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()

    rx_summary_path = out_dir / "preflight_rx.json"
    tx_summary_path = out_dir / "preflight_tx.json"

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
            str(rx_summary_path),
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
                "0.35",
                "--stats-csv",
                "none",
                "--summary-json",
                str(tx_summary_path),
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

    tx_json = json.loads(tx_summary_path.read_text(encoding="utf-8"))
    rx_json = json.loads(rx_summary_path.read_text(encoding="utf-8"))
    sent_pkts = int(tx_json.get("total_pkts", 0))
    rx_pkts = int(rx_json.get("unique_rx_pkts", 0))
    lost_pkts = int(rx_json.get("lost_pkts", 0))
    if sent_pkts <= 0 or rx_pkts != sent_pkts or lost_pkts != 0:
        raise RuntimeError(
            f"Pre-flight packet mismatch: sent={sent_pkts}, rx={rx_pkts}, lost={lost_pkts}"
        )

    return {
        "passed": True,
        "port": port,
        "sent_pkts": sent_pkts,
        "unique_rx_pkts": rx_pkts,
        "lost_pkts": lost_pkts,
    }


def _execute_dry_run(
    topo: TopologyConfig,
    bins: dict[str, Optional[str]],
    args: argparse.Namespace,
    out_dir: Path,
) -> int:
    """Generate full Phase 2 dry-run plan and run localhost Tx->Rx pre-flight."""
    rstp_enabled = topo.effective_rstp_enabled()
    upstream = compute_upstream_switch_neighbors(topo)

    ovs_commands: dict[str, list[list[str]]] = {}
    for sw in topo.switches:
        trunk_ports = [f"{sw.name}-{nbr}" for nbr in upstream[sw.name]]
        ovs_commands[sw.name] = build_ovs_bridge_commands(
            sw.name,
            igmp_snooping=topo.igmp_snooping,
            rstp_enabled=rstp_enabled,
            trunk_ports_towards_tx=trunk_ports,
        )

    host_commands: dict[str, list[list[str]]] = {
        topo.tx_host_name: build_host_net_commands(f"{topo.tx_host_name}-eth0"),
        topo.uc_server_name: build_host_net_commands(f"{topo.uc_server_name}-eth0"),
    }
    if topo.vnf_placement == "dedicated_vnf_host":
        host_commands[topo.vnf_host_name] = build_host_net_commands(
            f"{topo.vnf_host_name}-eth0"
        )

    tc_commands: dict[str, Any] = {}
    physical_nic_commands: dict[str, list[list[str]]] = {}
    fec_rx_cmds: list[list[str]] = []
    rx_cmds: list[list[str]] = []
    iperf_cmds: list[list[str]] = []

    uc_srv_ip = str(ipaddress.IPv4Interface(topo.uc_server_ip).ip)
    iperf_bin = bins["iperf3_bin"] or "iperf3"
    tcpdump_bin = bins["tcpdump_bin"] or "tcpdump"

    for ap in topo.ap_zones:
        if ap.mode == "physical":
            physical_nic_commands[ap.physical_nic] = build_physical_nic_commands(
                ap.physical_nic
            )
            continue

        ap_br = f"ap{ap.ap_id}_br"
        ovs_commands[ap_br] = build_ovs_bridge_commands(
            ap_br, igmp_snooping=False, rstp_enabled=False, trunk_ports_towards_tx=[]
        )
        tc_commands[f"ap{ap.ap_id}_air"] = {
            "egress_from_switch": build_ap_air_qdisc_commands(
                f"{ap.edge_switch}-ap{ap.ap_id}", ap
            ),
            "return_from_ap": build_ap_air_qdisc_commands(
                f"{ap_br}-{ap.edge_switch}", ap
            ),
        }
        for ue in ap.virtual_ues:
            ch = ue.channel or ap.default_channel
            solve_gemodel_params(ch)
            ue_if = f"{ue.name}-eth0"
            br_if = f"{ap_br}-{ue.name}"
            host_commands[ue.name] = build_host_net_commands(ue_if)
            tc_commands[f"{ue.name}_channel"] = build_netem_command(br_if, ch)
            if ue.subscribed:
                if args.mode == "n1":
                    fec_rx_cmds.append(
                        _build_fec_rx_cmd(
                            bins["fec_rx_bin"] or "",
                            topo,
                            ue.ue_id,
                            ap.ap_id,
                            ue_if,
                            args,
                            out_dir,
                        )
                    )
                rx_cmds.append(
                    _build_app_rx_cmd(
                        bins["rx_bin"] or "", topo, ue.ue_id, ue_if, args, out_dir
                    )
                )

        if ap.enable_cohosted_unicast:
            host_commands[ap.unicast_client_name] = build_host_net_commands(
                f"{ap.unicast_client_name}-eth0"
            )
            if args.with_iperf3:
                ap_port = 5200 + ap.ap_id
                iperf_cmds.append(
                    [iperf_bin, "-s", "-B", uc_srv_ip, "-p", str(ap_port)]
                )
                iperf_cmds.append(
                    [
                        iperf_bin,
                        "-c",
                        uc_srv_ip,
                        "-p",
                        str(ap_port),
                        "-R",
                        "-t",
                        str(max(1, int(round(args.duration_sec)))),
                        "-J",
                    ]
                )

    tx_if = f"{topo.tx_host_name}-eth0"
    if args.mode == "n0":
        tx_dst_ip = topo.multicast_group
        tx_dst_port = topo.udp_port
        fec_tx_cmd: list[str] = []
        vnf_egress_if = tx_if
        vnf_target_ip = topo.multicast_group
    else:
        if topo.vnf_placement == "colocated_tx":
            vnf_target_ip = "127.0.0.1"
            vnf_egress_if = tx_if
        else:
            vnf_target_ip = str(ipaddress.IPv4Interface(topo.vnf_host_ip).ip)
            vnf_egress_if = f"{topo.vnf_host_name}-eth0"
        tx_dst_ip = vnf_target_ip
        tx_dst_port = topo.vnf_in_port
        fec_tx_cmd = _build_fec_tx_cmd(
            bins["fec_tx_bin"] or "", topo, vnf_target_ip, vnf_egress_if, args, out_dir
        )

    tx_cmd = _build_tx_cmd(
        bins["tx_bin"] or "", topo, tx_dst_ip, tx_dst_port, tx_if, args, out_dir
    )
    pcap_cmd = (
        [
            tcpdump_bin,
            "-i",
            vnf_egress_if,
            "-s",
            "0",
            "-U",
            "-w",
            str(out_dir / "tx_multicast.pcap"),
            "udp",
        ]
        if args.pcap
        else []
    )
    preflight = _run_localhost_preflight(
        bins["tx_bin"] or "", bins["rx_bin"] or "", out_dir
    )

    plan = {
        "topology_name": topo.name,
        "mode": args.mode,
        "vnf_placement": topo.vnf_placement,
        "vnf_target_ip": vnf_target_ip,
        "vnf_in_port": topo.vnf_in_port,
        "codec": args.codec,
        "rs_matrix": args.rs_matrix,
        "static_fec_pct": args.static_fec_pct,
        "partial_decode": args.partial_decode,
        "feedback_mode": args.feedback_mode,
        "effective_rstp": rstp_enabled,
        "igmp_snooping": topo.igmp_snooping,
        "ovs_commands": ovs_commands,
        "tc_commands": tc_commands,
        "host_commands": host_commands,
        "physical_nic_commands": physical_nic_commands,
        "tx_cmd": tx_cmd,
        "fec_tx_cmd": fec_tx_cmd,
        "fec_rx_cmds": fec_rx_cmds,
        "rx_cmds": rx_cmds,
        "iperf_cmds": iperf_cmds,
        "pcap_cmd": pcap_cmd,
        "preflight_localhost": preflight,
    }
    (out_dir / "dry_run_plan.json").write_text(
        json.dumps(plan, indent=2) + "\n", encoding="utf-8"
    )
    print(
        f"[PHASE2 DRY-RUN PASS] mode={args.mode} placement={topo.vnf_placement} "
        f"codec={args.codec} target={vnf_target_ip}:{tx_dst_port} "
        f"preflight_pkts={preflight['unique_rx_pkts']}/{preflight['sent_pkts']} "
        f"out_dir={out_dir}"
    )
    return 0


def _execute_live_mininet(
    topo: TopologyConfig,
    bins: dict[str, Optional[str]],
    args: argparse.Namespace,
    out_dir: Path,
    run_id: str,
) -> int:
    """Run live Phase 2 Mininet N0 or N1 experiment."""
    if os.geteuid() != 0:
        venv_py = sys.executable
        script_path = Path(__file__).resolve()
        forwarded = " ".join(sys.argv[1:])
        print(
            f"ERROR: Live Mininet execution requires root privileges.\n"
            f"Re-run with:\n  sudo {venv_py} {script_path} {forwarded}",
            file=sys.stderr,
        )
        return 1

    fabric = HybridMininetFabric(topo)
    rx_procs: list[tuple[int, Any]] = []
    fec_rx_procs: list[tuple[int, Any]] = []
    fec_tx_proc: Any = None
    iperf_server_procs: list[Any] = []
    iperf_client_procs: list[tuple[int, Any, Any]] = []
    pcap_proc: Any = None
    pcap_path = out_dir / "tx_multicast.pcap"

    try:
        fabric.start()
        if not fabric.check_connectivity():
            raise RuntimeError("Mininet L2 connectivity check failed")

        h_tx = fabric.hosts[topo.tx_host_name]
        tx_if = fabric.host_ifaces[topo.tx_host_name]
        if args.mode == "n1" and topo.vnf_placement == "dedicated_vnf_host":
            vnf_node = fabric.hosts[topo.vnf_host_name]
            vnf_if = fabric.host_ifaces[topo.vnf_host_name]
            vnf_in_ip = str(ipaddress.IPv4Interface(topo.vnf_host_ip).ip)
        else:
            vnf_node = h_tx
            vnf_if = tx_if
            vnf_in_ip = "127.0.0.1"

        for ap in topo.ap_zones:
            if ap.mode != "virtual":
                continue
            for ue in ap.virtual_ues:
                if not ue.subscribed:
                    continue
                ue_host = fabric.ue_host_by_id[ue.ue_id]
                ue_if = fabric.host_ifaces[ue.name]
                app_rx_cmd = _build_app_rx_cmd(
                    bins["rx_bin"] or "", topo, ue.ue_id, ue_if, args, out_dir
                )
                rx_procs.append(
                    (
                        ue.ue_id,
                        ue_host.popen(
                            app_rx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE
                        ),
                    )
                )
                if args.mode == "n1":
                    fec_rx_cmd = _build_fec_rx_cmd(
                        bins["fec_rx_bin"] or "",
                        topo,
                        ue.ue_id,
                        ap.ap_id,
                        ue_if,
                        args,
                        out_dir,
                    )
                    fec_rx_procs.append(
                        (
                            ue.ue_id,
                            ue_host.popen(
                                fec_rx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE
                            ),
                        )
                    )

        time.sleep(0.6)

        if args.pcap and bins["tcpdump_bin"]:
            pcap_proc = vnf_node.popen(
                [
                    bins["tcpdump_bin"],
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

        if args.mode == "n1":
            fec_tx_cmd = _build_fec_tx_cmd(
                bins["fec_tx_bin"] or "", topo, vnf_in_ip, vnf_if, args, out_dir
            )
            fec_tx_proc = vnf_node.popen(
                fec_tx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE
            )
            time.sleep(0.2)

        if args.with_iperf3 and bins["iperf3_bin"]:
            uc_srv_ip = str(ipaddress.IPv4Interface(topo.uc_server_ip).ip)
            h_uc = fabric.hosts[topo.uc_server_name]
            cohosted_aps = [
                ap
                for ap in topo.ap_zones
                if ap.mode == "virtual" and ap.enable_cohosted_unicast
            ]
            for ap in cohosted_aps:
                srv_proc = h_uc.popen(
                    [
                        bins["iperf3_bin"],
                        "-s",
                        "-B",
                        uc_srv_ip,
                        "-p",
                        str(5200 + ap.ap_id),
                    ],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                iperf_server_procs.append(srv_proc)
            if cohosted_aps:
                time.sleep(0.25)
            iperf_dur = str(max(1, int(round(args.duration_sec))))
            for ap in cohosted_aps:
                uc_host = fabric.unicast_host_by_ap[ap.ap_id]
                fh = (out_dir / f"iperf_ap{ap.ap_id}.json").open("w", encoding="utf-8")
                proc = uc_host.popen(
                    [
                        bins["iperf3_bin"],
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
                iperf_client_procs.append((ap.ap_id, proc, fh))

        tx_dst_ip = topo.multicast_group if args.mode == "n0" else vnf_in_ip
        tx_dst_port = topo.udp_port if args.mode == "n0" else topo.vnf_in_port
        tx_cmd = _build_tx_cmd(
            bins["tx_bin"] or "", topo, tx_dst_ip, tx_dst_port, tx_if, args, out_dir
        )
        tx_proc = h_tx.popen(tx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        _tx_out, tx_err = tx_proc.communicate(timeout=args.duration_sec + 15.0)
        if tx_proc.returncode != 0:
            raise RuntimeError(
                f"udp_tx_app failed ({tx_proc.returncode}): "
                f"{tx_err.decode('utf-8', errors='replace')}"
            )

        wait_deadline = time.monotonic() + args.duration_sec + 8.0
        if fec_tx_proc is not None:
            rem = max(1.0, wait_deadline - time.monotonic())
            try:
                fec_tx_proc.communicate(timeout=rem)
            except subprocess.TimeoutExpired:
                fec_tx_proc.terminate()
                fec_tx_proc.communicate(timeout=2.0)

        for _ue_id, proc in fec_rx_procs + rx_procs:
            rem = max(1.0, wait_deadline - time.monotonic())
            try:
                proc.communicate(timeout=rem)
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.communicate(timeout=2.0)

        for _ap_id, proc, fh in iperf_client_procs:
            rem = max(1.0, wait_deadline - time.monotonic())
            try:
                proc.communicate(timeout=rem)
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.communicate(timeout=2.0)
            finally:
                fh.close()

        if args.cli:
            from mininet.cli import CLI

            CLI(fabric.net)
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
        if fec_tx_proc is not None and fec_tx_proc.poll() is None:
            fec_tx_proc.terminate()
        for _ue_id, proc in fec_rx_procs + rx_procs:
            if proc.poll() is None:
                proc.terminate()
        for _ap_id, proc, fh in iperf_client_procs:
            if proc.poll() is None:
                proc.terminate()
            if not fh.closed:
                fh.close()
        for srv_proc in iperf_server_procs:
            if srv_proc.poll() is None:
                srv_proc.terminate()
                try:
                    srv_proc.wait(timeout=2.0)
                except subprocess.TimeoutExpired:
                    srv_proc.kill()
        fabric.stop()

    summary = aggregate_phase2_results(
        topo,
        out_dir,
        mode=args.mode,
        codec_config=args.codec,
        run_id=run_id,
        dry_run=False,
    )
    print(
        f"\n=== Phase 2 Summary ({topo.name}, mode={args.mode}, "
        f"placement={topo.vnf_placement}, run_id={run_id}) ==="
    )
    print(summary["table_text"])
    print(f"\nArtifacts saved under: {out_dir}")
    print(f"  CSV : {summary['csv_path']}")
    print(f"  JSON: {summary['json_path']}")
    if args.pcap and pcap_path.is_file():
        print(f"  PCAP: {pcap_path}")
    return 0


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    """Parse Phase 2 Static AL-FEC CLI flags."""
    parser = argparse.ArgumentParser(
        description="Phase 2 Static AL-FEC (N0 vs N1) Mininet Runner"
    )
    parser.add_argument("--mode", default="n1", choices=["n0", "n1"])
    parser.add_argument(
        "--vnf-placement",
        default="colocated_tx",
        choices=["colocated_tx", "dedicated_vnf_host"],
    )
    parser.add_argument(
        "--codec", default="auto", choices=["auto", "rs256", "raptorq"]
    )
    parser.add_argument(
        "--rs-matrix",
        default="rfc6865_vandermonde",
        choices=["rfc6865_vandermonde", "cauchy"],
    )
    parser.add_argument("--static-fec-pct", type=float, default=40.0)
    parser.add_argument("--static-repair-pkts", type=int, default=-1)
    parser.add_argument("--partial-decode", default="on", choices=["on", "off"])
    parser.add_argument(
        "--feedback-mode",
        default="off",
        choices=["off", "compact_et_udp", "rfc3611_rtcp_xr"],
    )
    parser.add_argument("--vbr3-sym-bytes", type=int, default=0)
    parser.add_argument("--vbr3-m-pack", type=int, default=1)
    parser.add_argument("--block-ms", type=int, default=200)
    parser.add_argument(
        "--preset",
        default="tree_3sw",
        choices=["tree_3sw", "single_ap_1sw", "tia942_6sw", "linear_n"],
    )
    parser.add_argument("--topo-json", default="")
    parser.add_argument("--ues-per-ap", type=int, default=2)
    parser.add_argument("--ap1-loss", type=float, default=1.0)
    parser.add_argument("--ap1-burst", type=float, default=1.5)
    parser.add_argument("--ap2-loss", type=float, default=18.0)
    parser.add_argument("--ap2-burst", type=float, default=3.5)
    parser.add_argument("--air-rate-mbps", type=float, default=32.0)
    parser.add_argument("--igmp-snooping", default="off", choices=["off", "on"])
    parser.add_argument("--with-iperf3", action="store_true")
    parser.add_argument("--profile", default="cbr", choices=["cbr", "vbr_video", "digital_twin", "trace"])
    parser.add_argument("--rate-mbps", type=float, default=4.0)
    parser.add_argument("--pkt-bytes", type=int, default=1316)
    parser.add_argument("--fps", type=float, default=30.0)
    parser.add_argument("--gop", type=int, default=30)
    parser.add_argument("--dscp", type=int, default=32)
    parser.add_argument("--duration-sec", type=float, default=10.0)
    parser.add_argument("--pcap", action="store_true")
    parser.add_argument("--run-id", default="")
    parser.add_argument("--out-dir", default="")
    parser.add_argument("--cli", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    return parser.parse_args(argv)


def main(argv: Optional[list[str]] = None) -> int:
    """Entry point for Phase 2 Static AL-FEC runner."""
    args = parse_args(argv)
    bins = _resolve_phase2_binaries(
        require_fec_bins=(args.mode == "n1" and not args.dry_run),
        require_iperf3=(args.with_iperf3 and not args.dry_run),
        require_tcpdump=(args.pcap and not args.dry_run),
    )

    if args.topo_json:
        topo = TopologyConfig.load_json(args.topo_json)
        topo.vnf_placement = args.vnf_placement
    else:
        topo = make_preset_topology(
            preset=args.preset,
            ues_per_ap=args.ues_per_ap,
            ap1_loss_pct=args.ap1_loss,
            ap1_burst=args.ap1_burst,
            ap2_loss_pct=args.ap2_loss,
            ap2_burst=args.ap2_burst,
            air_rate_mbps=args.air_rate_mbps,
            igmp_snooping=(args.igmp_snooping == "on"),
            enable_unicast=args.with_iperf3,
            vnf_placement=args.vnf_placement,
        )

    topo.validate()
    run_id = args.run_id or datetime.now().strftime("%Y%m%d_%H%M%S")
    out_dir = (
        Path(args.out_dir)
        if args.out_dir
        else Path("/dev/shm/sdn_fec_testbed") / f"phase2_{run_id}"
    )
    out_dir.mkdir(parents=True, exist_ok=True)
    topo.save_json(out_dir / "topology_effective.json")

    if args.dry_run:
        return _execute_dry_run(topo, bins, args, out_dir)
    return _execute_live_mininet(topo, bins, args, out_dir, run_id)


if __name__ == "__main__":
    raise SystemExit(main())
