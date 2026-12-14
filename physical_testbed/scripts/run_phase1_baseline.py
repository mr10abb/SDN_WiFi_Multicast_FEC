#!/usr/bin/env python3
"""Phase 1 configurable Non-SDN, Non-FEC Mininet baseline orchestrator."""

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


PHASE1_CSV_COLUMNS = [
    "run_id",
    "topo_name",
    "igmp_snooping",
    "ap_id",
    "ap_name",
    "ap_mode",
    "ue_id",
    "ue_name",
    "subscribed",
    "target_loss_pct",
    "target_burst_len",
    "rx_pkts",
    "expected_pkts",
    "lost_pkts",
    "meas_loss_pct",
    "pkt_delivery_ratio",
    "frame_delivery_ratio",
    "keyframe_delivery_ratio",
    "goodput_mbps",
    "b_max",
    "b_mean",
    "ge_p_ok_to_loss",
    "ge_p_loss_to_loss",
    "one_way_p50_us",
    "one_way_p99_us",
    "jitter_us",
    "last_rx_dscp",
    "sock_ovfl_drops",
    "ap_unicast_tcp_mbps",
]


def _resolve_binaries(
    require_iperf3: bool, require_tcpdump: bool = False
) -> dict[str, Optional[str]]:
    """Resolve and verify required C++ and system binaries."""
    tx_bin = TESTBED_ROOT / "build-x86_64" / "udp_tx_app"
    rx_bin = TESTBED_ROOT / "build-x86_64" / "udp_rx_app"
    for path in (tx_bin, rx_bin):
        if not path.is_file() or not os.access(path, os.X_OK):
            raise FileNotFoundError(
                f"Required executable not found or not executable: {path}"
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


def _format_summary_table(rows: list[dict[str, Any]]) -> str:
    """Format an aligned ASCII summary table of per-UE Phase 1 metrics."""
    headers = [
        "AP",
        "UE",
        "Sub",
        "Target%",
        "Meas%",
        "PDR",
        "FramePDR",
        "KFPDR",
        "Goodput",
        "b_max",
        "b_mean",
        "OWD p50/p99 us",
        "DSCP",
        "TCP Mbps",
    ]
    formatted_rows: list[list[str]] = []
    for r in rows:
        formatted_rows.append(
            [
                str(r["ap_name"]),
                str(r["ue_name"]),
                "Y" if r["subscribed"] else "N",
                f"{r['target_loss_pct']:.2f}",
                f"{r['meas_loss_pct']:.2f}",
                f"{r['pkt_delivery_ratio']:.4f}",
                f"{r['frame_delivery_ratio']:.4f}",
                f"{r['keyframe_delivery_ratio']:.4f}",
                f"{r['goodput_mbps']:.3f}",
                str(r["b_max"]),
                f"{r['b_mean']:.2f}",
                f"{r['one_way_p50_us']:.1f}/{r['one_way_p99_us']:.1f}",
                str(r["last_rx_dscp"]),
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
            if idx <= 2:
                parts.append(val.ljust(widths[idx]))
            else:
                parts.append(val.rjust(widths[idx]))
        return " | ".join(parts)

    sep = "-+-".join("-" * w for w in widths)
    lines = [_fmt_line(headers), sep]
    for frow in formatted_rows:
        lines.append(_fmt_line(frow))
    return "\n".join(lines)


def aggregate_phase1_results(
    topo: TopologyConfig,
    out_dir: str | Path,
    run_id: str = "",
    dry_run: bool = False,
) -> dict[str, Any]:
    """Aggregate TX, per-UE RX, and per-AP iperf3 JSONs into CSV, JSON, and ASCII table."""
    out_path = Path(out_dir)
    out_path.mkdir(parents=True, exist_ok=True)
    effective_run_id = run_id or out_path.name

    tx_summary_path = out_path / "tx_summary.json"
    tx_summary: dict[str, Any] = {}
    if tx_summary_path.is_file():
        tx_summary = json.loads(tx_summary_path.read_text(encoding="utf-8"))

    ap_unicast_mbps: dict[str, float] = {}
    for ap in topo.ap_zones:
        iperf_path = out_path / f"iperf_ap{ap.ap_id}.json"
        ap_unicast_mbps[ap.name] = _extract_iperf_mbps(iperf_path)

    ue_rows: list[dict[str, Any]] = []
    for ap in topo.ap_zones:
        tcp_mbps = ap_unicast_mbps.get(ap.name, 0.0)
        for ue in ap.virtual_ues:
            ch = ue.channel or ap.default_channel
            rx_path = out_path / f"rx_ue{ue.ue_id}_summary.json"
            rx: dict[str, Any] = {}
            if rx_path.is_file():
                rx = json.loads(rx_path.read_text(encoding="utf-8"))

            rx_pkts = int(rx.get("unique_rx_pkts", rx.get("total_rx_datagrams", 0)))
            expected_pkts = int(rx.get("expected_pkts", 0))
            lost_pkts = int(rx.get("lost_pkts", 0))
            if "pre_fec_loss_rate" in rx:
                meas_loss_pct = float(rx["pre_fec_loss_rate"]) * 100.0
            elif expected_pkts > 0:
                meas_loss_pct = (100.0 * lost_pkts) / expected_pkts
            else:
                meas_loss_pct = 0.0

            if "keyframe_delivery_ratio" in rx:
                kf_pdr = float(rx["keyframe_delivery_ratio"])
            else:
                kf_obs = int(rx.get("keyframes_observed", 0))
                kf_cmp = int(rx.get("keyframes_complete", 0))
                kf_pdr = (float(kf_cmp) / float(kf_obs)) if kf_obs > 0 else 0.0

            row = {
                "run_id": effective_run_id,
                "topo_name": topo.name,
                "igmp_snooping": topo.igmp_snooping,
                "ap_id": ap.ap_id,
                "ap_name": ap.name,
                "ap_mode": ap.mode,
                "ue_id": ue.ue_id,
                "ue_name": ue.name,
                "subscribed": ue.subscribed,
                "target_loss_pct": float(ch.loss_pct),
                "target_burst_len": float(ch.mean_burst_len),
                "rx_pkts": rx_pkts,
                "expected_pkts": expected_pkts,
                "lost_pkts": lost_pkts,
                "meas_loss_pct": round(meas_loss_pct, 6),
                "pkt_delivery_ratio": float(rx.get("pkt_delivery_ratio", 0.0)),
                "frame_delivery_ratio": float(rx.get("frame_delivery_ratio", 0.0)),
                "keyframe_delivery_ratio": round(kf_pdr, 6),
                "goodput_mbps": float(rx.get("goodput_mbps", 0.0)),
                "b_max": int(rx.get("b_max", 0)),
                "b_mean": float(rx.get("b_mean", 0.0)),
                "ge_p_ok_to_loss": float(rx.get("p_ok_to_loss", 0.0)),
                "ge_p_loss_to_loss": float(rx.get("p_loss_to_loss", 0.0)),
                "one_way_p50_us": float(rx.get("one_way_us_p50", 0.0)),
                "one_way_p99_us": float(rx.get("one_way_us_p99", 0.0)),
                "jitter_us": float(rx.get("jitter_us", 0.0)),
                "last_rx_dscp": int(rx.get("last_rx_dscp", 0)),
                "sock_ovfl_drops": int(rx.get("sock_ovfl_drops", 0)),
                "ap_unicast_tcp_mbps": round(tcp_mbps, 4),
            }
            ue_rows.append(row)

    csv_path = out_path / "phase1_summary.csv"
    with csv_path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=PHASE1_CSV_COLUMNS)
        writer.writeheader()
        for row in ue_rows:
            writer.writerow(row)

    table_text = _format_summary_table(ue_rows)
    summary_payload = {
        "topology_name": topo.name,
        "tx_summary": tx_summary,
        "ue_rows": ue_rows,
        "ap_unicast_mbps": ap_unicast_mbps,
        "dry_run": dry_run,
    }
    json_path = out_path / "phase1_summary.json"
    json_path.write_text(json.dumps(summary_payload, indent=2) + "\n", encoding="utf-8")

    return {
        **summary_payload,
        "csv_path": str(csv_path),
        "json_path": str(json_path),
        "table_text": table_text,
    }


def _build_tx_cmd(
    tx_bin: str,
    topo: TopologyConfig,
    tx_ifname: str,
    args: argparse.Namespace,
    out_dir: Path,
) -> list[str]:
    """Build `udp_tx_app` CLI invocation."""
    return [
        tx_bin,
        "--dst-ip",
        topo.multicast_group,
        "--dst-port",
        str(topo.udp_port),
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


def _build_rx_cmd(
    rx_bin: str,
    topo: TopologyConfig,
    ue_id: int,
    ue_ifname: str,
    args: argparse.Namespace,
    out_dir: Path,
) -> list[str]:
    """Build `udp_rx_app` CLI invocation for a subscribed UE."""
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


def _run_localhost_preflight(
    tx_bin: str, rx_bin: str, out_dir: Path
) -> dict[str, Any]:
    """Run an unprivileged 0.35s localhost `udp_tx_app -> udp_rx_app` pre-flight check."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()

    rx_summary_path = out_dir / "preflight_rx.json"
    tx_summary_path = out_dir / "preflight_tx.json"

    rx_cmd = [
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
    ]
    tx_cmd = [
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
    ]

    rx_proc = subprocess.Popen(
        rx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    try:
        time.sleep(0.15)
        tx_res = subprocess.run(
            tx_cmd, capture_output=True, text=True, timeout=10.0, check=False
        )
        rx_stdout, rx_stderr = rx_proc.communicate(timeout=10.0)
    except Exception:
        rx_proc.kill()
        rx_proc.communicate()
        raise

    if tx_res.returncode != 0:
        raise RuntimeError(
            f"Pre-flight udp_tx_app failed (rc={tx_res.returncode}): {tx_res.stderr}"
        )
    if rx_proc.returncode != 0:
        raise RuntimeError(
            f"Pre-flight udp_rx_app failed (rc={rx_proc.returncode}): {rx_stderr}"
        )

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
        "tx_avg_mbps": tx_json.get("avg_udp_mbps", 0.0),
        "rx_goodput_mbps": rx_json.get("goodput_mbps", 0.0),
    }


def _execute_dry_run(
    topo: TopologyConfig,
    bins: dict[str, Optional[str]],
    args: argparse.Namespace,
    out_dir: Path,
) -> int:
    """Generate dry-run execution plan, validate commands, and run localhost pre-flight."""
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

    tc_commands: dict[str, Any] = {}
    ap_zone_plan: list[dict[str, Any]] = []
    host_commands: dict[str, list[list[str]]] = {
        topo.tx_host_name: build_host_net_commands(f"{topo.tx_host_name}-eth0"),
        topo.uc_server_name: build_host_net_commands(f"{topo.uc_server_name}-eth0"),
    }
    physical_nic_commands: dict[str, list[list[str]]] = {}
    rx_cmds: list[list[str]] = []
    iperf_cmds: list[list[str]] = []

    uc_srv_ip = str(ipaddress.IPv4Interface(topo.uc_server_ip).ip)
    iperf_bin = bins["iperf3_bin"] or "iperf3"
    tcpdump_bin = bins["tcpdump_bin"] or "tcpdump"
    pcap_cmd: list[str] = (
        [
            tcpdump_bin,
            "-i",
            f"{topo.tx_host_name}-eth0",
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

    for ap in topo.ap_zones:
        if ap.mode == "physical":
            physical_nic_commands[ap.physical_nic] = build_physical_nic_commands(
                ap.physical_nic
            )
            ap_zone_plan.append(
                {
                    "ap_id": ap.ap_id,
                    "name": ap.name,
                    "edge_switch": ap.edge_switch,
                    "mode": "physical",
                    "physical_nic": ap.physical_nic,
                }
            )
            continue

        ap_br = f"ap{ap.ap_id}_br"
        ovs_commands[ap_br] = build_ovs_bridge_commands(
            ap_br, igmp_snooping=False, rstp_enabled=False, trunk_ports_towards_tx=[]
        )
        air_sw_if = f"{ap.edge_switch}-ap{ap.ap_id}"
        air_br_if = f"{ap_br}-{ap.edge_switch}"
        tc_commands[f"ap{ap.ap_id}_air"] = {
            "egress_from_switch": build_ap_air_qdisc_commands(air_sw_if, ap),
            "return_from_ap": build_ap_air_qdisc_commands(air_br_if, ap),
        }

        ue_entries: list[dict[str, Any]] = []
        for ue in ap.virtual_ues:
            ch = ue.channel or ap.default_channel
            gm = solve_gemodel_params(ch)
            ue_if = f"{ue.name}-eth0"
            br_if = f"{ap_br}-{ue.name}"
            host_commands[ue.name] = build_host_net_commands(ue_if)
            netem_cmd = build_netem_command(br_if, ch)
            tc_commands[f"{ue.name}_channel"] = netem_cmd
            if ue.subscribed:
                rx_cmds.append(
                    _build_rx_cmd(
                        bins["rx_bin"] or "", topo, ue.ue_id, ue_if, args, out_dir
                    )
                )
            ue_entries.append(
                {
                    "ue_id": ue.ue_id,
                    "name": ue.name,
                    "ip_cidr": ue.ip_cidr,
                    "subscribed": ue.subscribed,
                    "loss_pct": ch.loss_pct,
                    "mean_burst_len": ch.mean_burst_len,
                    "gemodel_p_pct": gm.p_pct if gm else 0.0,
                    "gemodel_r_pct": gm.r_pct if gm else 0.0,
                }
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

        ap_zone_plan.append(
            {
                "ap_id": ap.ap_id,
                "name": ap.name,
                "edge_switch": ap.edge_switch,
                "mode": "virtual",
                "air_rate_mbps": ap.air_rate_mbps,
                "enable_cohosted_unicast": ap.enable_cohosted_unicast,
                "ues": ue_entries,
            }
        )

    tx_cmd = _build_tx_cmd(
        bins["tx_bin"] or "", topo, f"{topo.tx_host_name}-eth0", args, out_dir
    )
    preflight = _run_localhost_preflight(
        bins["tx_bin"] or "", bins["rx_bin"] or "", out_dir
    )

    plan = {
        "topology_name": topo.name,
        "effective_rstp": rstp_enabled,
        "igmp_snooping": topo.igmp_snooping,
        "switches": [sw.name for sw in topo.switches],
        "links": [
            {"sw_u": l.sw_u, "sw_v": l.sw_v, "bw_mbps": l.bw_mbps, "delay_ms": l.delay_ms}
            for l in topo.links
        ],
        "ap_zones": ap_zone_plan,
        "ovs_commands": ovs_commands,
        "tc_commands": tc_commands,
        "host_commands": host_commands,
        "physical_nic_commands": physical_nic_commands,
        "tx_cmd": tx_cmd,
        "rx_cmds": rx_cmds,
        "iperf_cmds": iperf_cmds,
        "pcap_cmd": pcap_cmd,
        "preflight_localhost": preflight,
    }
    plan_path = out_dir / "dry_run_plan.json"
    plan_path.write_text(json.dumps(plan, indent=2) + "\n", encoding="utf-8")

    print(
        f"[DRY-RUN PASS] topo={topo.name} switches={len(topo.switches)} "
        f"rstp={rstp_enabled} igmp_snooping={topo.igmp_snooping} "
        f"preflight_pkts={preflight['unique_rx_pkts']}/{preflight['sent_pkts']} "
        f"lost={preflight['lost_pkts']} out_dir={out_dir}"
    )
    return 0


def _execute_live_mininet(
    topo: TopologyConfig,
    bins: dict[str, Optional[str]],
    args: argparse.Namespace,
    out_dir: Path,
    run_id: str,
) -> int:
    """Run live Mininet fabric, C++ Tx/Rx apps, and optional competing iperf3 flows."""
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
    iperf_server_procs: list[Any] = []
    iperf_client_procs: list[tuple[int, Any, Any]] = []
    pcap_proc: Any = None
    pcap_path = out_dir / "tx_multicast.pcap"

    try:
        fabric.start()
        if not fabric.check_connectivity():
            raise RuntimeError("Mininet L2 connectivity check (ping from h_tx) failed")

        h_tx = fabric.hosts[topo.tx_host_name]
        tx_if = fabric.host_ifaces[topo.tx_host_name]

        if args.pcap and bins["tcpdump_bin"]:
            pcap_proc = h_tx.popen(
                [
                    bins["tcpdump_bin"],
                    "-i",
                    tx_if,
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

        for ap in topo.ap_zones:
            if ap.mode != "virtual":
                continue
            for ue in ap.virtual_ues:
                if not ue.subscribed:
                    continue
                ue_host = fabric.ue_host_by_id[ue.ue_id]
                ue_if = fabric.host_ifaces[ue.name]
                cmd = _build_rx_cmd(
                    bins["rx_bin"] or "", topo, ue.ue_id, ue_if, args, out_dir
                )
                proc = ue_host.popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                rx_procs.append((ue.ue_id, proc))

        # Allow IGMPv2 Membership Reports to propagate through OVS bridges
        time.sleep(0.6)

        if args.with_iperf3 and bins["iperf3_bin"]:
            uc_srv_ip = str(ipaddress.IPv4Interface(topo.uc_server_ip).ip)
            h_uc = fabric.hosts[topo.uc_server_name]
            cohosted_aps = [
                ap
                for ap in topo.ap_zones
                if ap.mode == "virtual" and ap.enable_cohosted_unicast
            ]
            for ap in cohosted_aps:
                ap_port = 5200 + ap.ap_id
                srv_proc = h_uc.popen(
                    [bins["iperf3_bin"], "-s", "-B", uc_srv_ip, "-p", str(ap_port)],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                iperf_server_procs.append(srv_proc)
            if cohosted_aps:
                time.sleep(0.25)
            iperf_dur = str(max(1, int(round(args.duration_sec))))
            for ap in cohosted_aps:
                ap_port = 5200 + ap.ap_id
                uc_host = fabric.unicast_host_by_ap[ap.ap_id]
                iperf_out = out_dir / f"iperf_ap{ap.ap_id}.json"
                fh = iperf_out.open("w", encoding="utf-8")
                proc = uc_host.popen(
                    [
                        bins["iperf3_bin"],
                        "-c",
                        uc_srv_ip,
                        "-p",
                        str(ap_port),
                        "-R",
                        "-t",
                        iperf_dur,
                        "-J",
                    ],
                    stdout=fh,
                    stderr=subprocess.PIPE,
                )
                iperf_client_procs.append((ap.ap_id, proc, fh))

        tx_cmd = _build_tx_cmd(bins["tx_bin"] or "", topo, tx_if, args, out_dir)
        tx_proc = h_tx.popen(tx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        tx_out, tx_err = tx_proc.communicate(timeout=args.duration_sec + 15.0)
        if tx_proc.returncode != 0:
            raise RuntimeError(
                f"udp_tx_app exited with {tx_proc.returncode}: "
                f"{tx_err.decode('utf-8', errors='replace')}"
            )

        wait_deadline = time.monotonic() + args.duration_sec + 6.0
        for ue_id, proc in rx_procs:
            rem = max(1.0, wait_deadline - time.monotonic())
            try:
                _out, err = proc.communicate(timeout=rem)
                if proc.returncode != 0:
                    print(
                        f"WARNING: udp_rx_app (ue{ue_id}) exited {proc.returncode}: "
                        f"{err.decode('utf-8', errors='replace')}",
                        file=sys.stderr,
                    )
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.communicate(timeout=2.0)

        for ap_id, proc, fh in iperf_client_procs:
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
        for _ue_id, proc in rx_procs:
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

    summary = aggregate_phase1_results(topo, out_dir, run_id=run_id, dry_run=False)
    print(f"\n=== Phase 1 Baseline Summary ({topo.name}, run_id={run_id}) ===")
    print(summary["table_text"])
    print(f"\nArtifacts saved under: {out_dir}")
    print(f"  CSV : {summary['csv_path']}")
    print(f"  JSON: {summary['json_path']}")
    if args.pcap and pcap_path.is_file():
        print(f"  PCAP: {pcap_path}")
    return 0


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    """Parse CLI arguments matching Section 7 of the Phase 1 specification."""
    parser = argparse.ArgumentParser(
        description="Phase 1 Non-SDN Non-FEC Configurable Mininet Baseline Runner"
    )
    parser.add_argument(
        "--preset",
        default="tree_3sw",
        choices=["tree_3sw", "single_ap_1sw", "tia942_6sw", "linear_n"],
        help="Built-in topology preset",
    )
    parser.add_argument(
        "--topo-json",
        default="",
        help="Custom TopologyConfig JSON file (overrides --preset)",
    )
    parser.add_argument(
        "--save-topo-json",
        default="",
        help="Write effective TopologyConfig to JSON path and continue",
    )
    parser.add_argument("--ues-per-ap", type=int, default=2)
    parser.add_argument("--ap1-loss", type=float, default=1.0)
    parser.add_argument("--ap1-burst", type=float, default=1.5)
    parser.add_argument("--ap2-loss", type=float, default=18.0)
    parser.add_argument("--ap2-burst", type=float, default=3.5)
    parser.add_argument("--air-rate-mbps", type=float, default=32.0)
    parser.add_argument(
        "--igmp-snooping",
        default="off",
        choices=["off", "on"],
        help="OVS standalone L2 multicast flooding vs IGMPv2 snooping",
    )
    parser.add_argument(
        "--stp",
        default="auto",
        choices=["auto", "on", "off"],
        help="OVS RSTP mode (auto enables RSTP iff switch graph has cycles)",
    )
    parser.add_argument(
        "--with-iperf3",
        action="store_true",
        help="Enable competing co-hosted TCP unicast flows across AP zones",
    )
    parser.add_argument("--linear-hops", type=int, default=4)
    parser.add_argument(
        "--profile",
        default="cbr",
        choices=["cbr", "vbr_video", "digital_twin", "trace"],
    )
    parser.add_argument("--rate-mbps", type=float, default=4.0)
    parser.add_argument("--pkt-bytes", type=int, default=1316)
    parser.add_argument("--fps", type=float, default=30.0)
    parser.add_argument("--gop", type=int, default=30)
    parser.add_argument("--dscp", type=int, default=0)
    parser.add_argument("--duration-sec", type=float, default=10.0)
    parser.add_argument("--run-id", default="")
    parser.add_argument("--out-dir", default="")
    parser.add_argument("--cli", action="store_true")
    parser.add_argument(
        "--pcap",
        action="store_true",
        help="Capture multicast UDP packets on h_tx into <out_dir>/tx_multicast.pcap",
    )
    parser.add_argument("--dry-run", action="store_true")
    return parser.parse_args(argv)


def main(argv: Optional[list[str]] = None) -> int:
    """Entry point for Phase 1 Mininet baseline runner."""
    args = parse_args(argv)
    bins = _resolve_binaries(
        require_iperf3=args.with_iperf3 and not args.dry_run,
        require_tcpdump=args.pcap and not args.dry_run,
    )

    if args.topo_json:
        topo = TopologyConfig.load_json(args.topo_json)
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
            linear_hops=args.linear_hops,
            stp_mode=args.stp,
        )

    topo.validate()
    if args.save_topo_json:
        topo.save_json(args.save_topo_json)

    run_id = args.run_id or datetime.now().strftime("%Y%m%d_%H%M%S")
    out_dir = (
        Path(args.out_dir)
        if args.out_dir
        else Path("/dev/shm/sdn_fec_testbed") / f"phase1_{run_id}"
    )
    out_dir.mkdir(parents=True, exist_ok=True)
    topo.save_json(out_dir / "topology_effective.json")

    if args.dry_run:
        return _execute_dry_run(topo, bins, args, out_dir)
    return _execute_live_mininet(topo, bins, args, out_dir, run_id)


if __name__ == "__main__":
    raise SystemExit(main())
