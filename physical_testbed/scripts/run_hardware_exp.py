#!/usr/bin/env python3
"""Stage 3-4 Real-Hardware SDN + Wi-Fi Multicast AL-FEC Experiment Orchestrator."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import csv
from datetime import datetime
import ipaddress
import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
from typing import Any, Optional

SCRIPT_DIR = Path(__file__).resolve().parent
TESTBED_ROOT = SCRIPT_DIR.parent
PYTHON_DIR = TESTBED_ROOT / "python"
for _p in (str(TESTBED_ROOT), str(PYTHON_DIR), str(SCRIPT_DIR)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

from mininet_fabric import HybridMininetFabric  # noqa: E402
import ntp_status_parser  # noqa: E402
import run_exp_h1_h2_h3 as exp_helpers  # noqa: E402
from run_on_pis import parse_host_spec  # noqa: E402
from topology_config import TopologyConfig, make_hardware_topology  # noqa: E402


ALL_ARCHES = ["n0", "n1", "n2plus", "n4", "sdn_mode0", "sdn_mode1"]

PER_UE_CSV_COLUMNS = [
    "arch",
    "host",
    "ue_id",
    "wlan_ip",
    "pre_fec_loss_pct",
    "post_fec_pdr",
    "frame_delivery_ratio",
    "keyframe_delivery_ratio",
    "goodput_mbps",
    "one_way_us_p50",
    "one_way_us_p99",
    "last_rx_dscp",
    "fec_recovered_pkts",
    "partial_salvaged_pkts",
    "dec_us_mean",
    "fb_pkts_sent",
    "fb_bytes_sent",
    "rssi_dbm",
    "freq_mhz",
    "rx_bitrate_mbps",
]

SUMMARY_CSV_COLUMNS = [
    "arch",
    "num_pis",
    "mean_pre_fec_loss_pct",
    "mean_post_fec_pdr",
    "worst_post_fec_pdr",
    "mean_frame_pdr",
    "mean_kf_pdr",
    "prov_k_or_layers",
    "mean_owd_p50_us",
    "max_owd_p99_us",
    "tx_ing_mbps",
    "ap_wire_mbps",
    "iperf3_tcp_mbps",
    "tcam_rules",
    "flow_mods",
    "barrier_us",
    "fb_kbps",
]


def parse_arches(spec: str) -> list[str]:
    """Parse --arch flag ('baseline', 'all', single arch, or comma-separated list)."""
    raw = (spec or "").strip().lower()
    if not raw:
        raise ValueError("--arch cannot be empty")
    if raw == "baseline":
        return ["n0", "n1"]
    if raw == "all":
        return list(ALL_ARCHES)
    out: list[str] = []
    seen: set[str] = set()
    for part in raw.split(","):
        tok = part.strip()
        if not tok:
            continue
        if tok == "baseline":
            for a in ("n0", "n1"):
                if a not in seen:
                    seen.add(a)
                    out.append(a)
        elif tok in ALL_ARCHES:
            if tok not in seen:
                seen.add(tok)
                out.append(tok)
        else:
            raise ValueError(f"Unknown architecture '{tok}' (valid: {ALL_ARCHES + ['baseline', 'all']})")
    if not out:
        raise ValueError(f"No valid architectures in '{spec}'")
    return out


def resolve_pi_wlan_ips(
    pi_hosts: list[str],
    pi_user: str,
    wlan_iface: str,
    ip_offset: int,
    dry_run: bool,
) -> dict[str, str]:
    """Map each Pi host alias to its 5 GHz Wi-Fi IPv4 address (`10.0.0.<offset+k>`)."""
    resolved: dict[str, str] = {}
    need_ssh: list[tuple[int, str]] = []
    for idx, host in enumerate(pi_hosts, start=1):
        m = re.fullmatch(r"p(\d+)", host)
        if m:
            num = int(m.group(1))
            resolved[host] = f"10.0.0.{ip_offset + num}"
        elif dry_run:
            resolved[host] = f"10.0.0.{ip_offset + idx}"
        else:
            need_ssh.append((idx, host))

    if need_ssh:
        opts = [
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=5",
            "-o",
            "StrictHostKeyChecking=accept-new",
        ]

        def _query(item: tuple[int, str]) -> tuple[str, str]:
            idx, host = item
            cmd = [
                "ssh",
                *opts,
                f"{pi_user}@{host}",
                f"ip -4 -o addr show dev '{wlan_iface}'",
            ]
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=10, check=False)
            if proc.returncode != 0:
                raise RuntimeError(f"Failed to query {wlan_iface} IP on {host}: {proc.stderr.strip()}")
            m_ip = re.search(r"\binet\s+(\d+\.\d+\.\d+\.\d+)/\d+", proc.stdout)
            if not m_ip:
                raise RuntimeError(f"No IPv4 address found on {host} dev {wlan_iface}: {proc.stdout}")
            return host, m_ip.group(1)

        with ThreadPoolExecutor(max_workers=min(25, len(need_ssh))) as pool:
            for host, ip_addr in pool.map(_query, need_ssh):
                resolved[host] = ip_addr

    return resolved


def _resolve_hw_binaries(
    arches: list[str],
    require_iperf3: bool,
    require_tcpdump: bool,
    dry_run: bool,
) -> dict[str, Optional[str]]:
    bins = exp_helpers._resolve_binaries(
        arches=arches,
        require_iperf3=require_iperf3,
        require_tcpdump=require_tcpdump,
        dry_run=dry_run,
    )
    a64_dir = TESTBED_ROOT / "build-aarch64"
    for name in ("udp_rx_app", "fec_rx_decoder"):
        p = a64_dir / name
        if not dry_run and not p.is_file():
            raise FileNotFoundError(f"Missing aarch64 Pi binary: {p}")
    bins["verify_r7000_py"] = str(SCRIPT_DIR / "verify_r7000_ap.py")
    bins["deploy_pis_sh"] = str(SCRIPT_DIR / "deploy_and_collect_pis.sh")
    return bins


def _build_pi_remote_cmds(
    arch: str,
    ue_id: int,
    host: str,
    wlan_ip: str,
    args: argparse.Namespace,
    is_iperf_pi: bool,
    uc_srv_ip: str,
    ctrl_ip_only: str,
) -> dict[str, Any]:
    """Build remote SSH commands (`rx_app`, optional `fec_rx`, optional `iperf3`) for one Pi."""
    pi_remote_bin = "/opt/sdn_fec"
    pi_shm = "/dev/shm/sdn_fec_testbed"
    max_wait = f"{float(args.duration_sec) + 25.0:.1f}"
    fb_mode = (
        args.feedback_mode if arch in ("n2plus", "sdn_mode0", "sdn_mode1") else "off"
    )

    if arch in ("n0", "n4"):
        extra_mcast = (
            f"--multicast-group 239.192.1.1 --iface {args.pi_wlan_iface}"
            if arch == "n0"
            else f"--iface {args.pi_wlan_iface}"
        )
        rx_cmd = [
            f"{pi_remote_bin}/udp_rx_app",
            "--listen-ip",
            "0.0.0.0",
            "--listen-port",
            "5001",
            *extra_mcast.split(),
            "--wifi-iface",
            args.pi_wlan_iface,
            "--disable-wifi-ps",
            "--expected-dscp",
            "-1",
            "--ue-id",
            str(ue_id),
            "--flow-id",
            "1",
            "--rt-prio",
            "45",
            "--idle-exit-ms",
            "2500",
            "--max-wait-sec",
            max_wait,
            "--stats-csv",
            f"{pi_shm}/rx_ue{ue_id}.csv",
            "--summary-json",
            f"{pi_shm}/rx_ue{ue_id}_summary.json",
            "--quiet",
        ]
        fec_rx_cmd: list[str] = []
    else:
        rx_cmd = [
            f"{pi_remote_bin}/udp_rx_app",
            "--listen-ip",
            "127.0.0.1",
            "--listen-port",
            "5002",
            "--wifi-iface",
            args.pi_wlan_iface,
            "--expected-dscp",
            "-1",
            "--ue-id",
            str(ue_id),
            "--flow-id",
            "1",
            "--rt-prio",
            "45",
            "--idle-exit-ms",
            "3000",
            "--max-wait-sec",
            max_wait,
            "--stats-csv",
            f"{pi_shm}/rx_ue{ue_id}.csv",
            "--summary-json",
            f"{pi_shm}/rx_ue{ue_id}_summary.json",
            "--quiet",
        ]
        fec_rx_cmd = [
            f"{pi_remote_bin}/fec_rx_decoder",
            "--listen-port",
            "5001",
            "--sys-group",
            "239.192.1.1",
            "--rep-group",
            "239.192.1.2",
            "--iface",
            args.pi_wlan_iface,
            "--wifi-iface",
            args.pi_wlan_iface,
            "--disable-wifi-ps",
            "--ue-id",
            str(ue_id),
            "--ap-id",
            "1",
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
            "--rt-prio",
            "50",
            "--idle-exit-ms",
            "2500",
            "--max-wait-sec",
            max_wait,
            "--stats-csv",
            f"{pi_shm}/fec_rx_ue{ue_id}.csv",
            "--summary-json",
            f"{pi_shm}/fec_rx_ue{ue_id}_summary.json",
            "--quiet",
        ]

    iperf_cmd: list[str] = []
    if is_iperf_pi and args.with_iperf3:
        iperf_cmd = [
            "iperf3",
            "-B",
            wlan_ip,
            "-c",
            uc_srv_ip,
            "-p",
            "5201",
            "-R",
            "-t",
            str(max(1, int(round(args.duration_sec)))),
            "-J",
        ]

    return {
        "host": host,
        "ue_id": ue_id,
        "wlan_ip": wlan_ip,
        "rx_cmd": rx_cmd,
        "fec_rx_cmd": fec_rx_cmd,
        "iperf_cmd": iperf_cmd,
    }


def _build_hw_arch_plan(
    arch: str,
    topo: TopologyConfig,
    bins: dict[str, Optional[str]],
    args: argparse.Namespace,
    arch_out_dir: Path,
    pi_hosts: list[str],
    pi_ips: dict[str, str],
    iperf_pi_host: str,
) -> dict[str, Any]:
    """Build full command plan (sender, VNF, SDN/logging, and all Pis) for one architecture."""
    arch_out_dir.mkdir(parents=True, exist_ok=True)
    topo.save_json(arch_out_dir / "topology_effective.json")
    is_sdn = arch in ("sdn_mode0", "sdn_mode1")
    ctrl_ip_only = str(ipaddress.IPv4Interface(topo.ctrl_host_ip).ip)
    uc_srv_ip = str(ipaddress.IPv4Interface(topo.uc_server_ip).ip)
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
            f"{float(args.duration_sec) + 25.0:.1f}",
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
            "--listen-ip",
            "0.0.0.0",
            "--udp-port",
            "9100",
            "--tcp-ip",
            "0.0.0.0",
            "--tcp-port",
            "9101",
            "--k-target",
            str(args.k_target),
            "--stats-csv",
            str(arch_out_dir / "telemetry_events.csv"),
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
            str(exp_helpers._compute_k_pkt(args)),
            "--r-max",
            str(args.r_max),
            "--l-max",
            str(args.l_max),
            "--layer-schedule",
            args.layer_schedule,
            "--codec",
            args.codec,
            "--block-ms",
            str(args.block_ms),
            "--ap-channels",
            f"1:{int(args.ap1_channel)}",
            "--stats-csv",
            str(arch_out_dir / "n2plus_epochs.csv"),
            "--summary-json",
            str(arch_out_dir / "n2plus_summary.json"),
            "--quiet",
        ]

    sdn_ctrl_cmd: list[str] = []
    sdn_cfg_path = arch_out_dir / "sdn_ctrl_config.json"
    if is_sdn:
        mock_map = exp_helpers._mock_attachment_map(topo)
        ctrl_cfg = exp_helpers.build_sdn_ctrl_config(topo, mock_map, arch, args, arch_out_dir)
        ctrl_cfg["ap_channels"]["1"] = int(args.ap1_channel)
        ctrl_cfg["ue_ip_to_ap"] = {pi_ips[h]: 1 for h in pi_hosts}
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
    if arch == "n4":
        for idx, host in enumerate(pi_hosts, start=1):
            tx_cmds.append(
                [
                    str(bins["tx_bin"]),
                    "--dst-ip",
                    pi_ips[host],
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
                    "realtime",
                    "--duration-sec",
                    str(args.duration_sec),
                    "--stats-csv",
                    str(arch_out_dir / f"tx_ue{idx}.csv"),
                    "--summary-json",
                    str(
                        arch_out_dir
                        / ("tx_summary.json" if idx == 1 else f"tx_ue{idx}_summary.json")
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
                "realtime",
                "--duration-sec",
                str(args.duration_sec),
                "--stats-csv",
                str(arch_out_dir / "tx_flow1.csv"),
                "--summary-json",
                str(arch_out_dir / "tx_summary.json"),
                "--quiet",
            ]
        )

    pi_commands = [
        _build_pi_remote_cmds(
            arch=arch,
            ue_id=idx,
            host=host,
            wlan_ip=pi_ips[host],
            args=args,
            is_iperf_pi=(host == iperf_pi_host),
            uc_srv_ip=uc_srv_ip,
            ctrl_ip_only=ctrl_ip_only,
        )
        for idx, host in enumerate(pi_hosts, start=1)
    ]

    return {
        "arch": arch,
        "vnf_placement": topo.vnf_placement,
        "ap1_nic": args.ap1_nic,
        "ap1_ip": args.ap1_ip,
        "tx_cmds": tx_cmds,
        "fec_tx_cmd": fec_tx_cmd,
        "logging_cmd": logging_cmd,
        "n2plus_cmd": n2plus_cmd,
        "sdn_ctrl_cmd": sdn_ctrl_cmd,
        "sdn_ctrl_config_path": str(sdn_cfg_path) if is_sdn else "",
        "pi_commands": pi_commands,
        "pcap_path": str(arch_out_dir / f"{arch}_vnf_egress.pcap") if args.pcap else "",
    }


def _ssh_opts(connect_timeout: int = 5) -> list[str]:
    return [
        "-o",
        "BatchMode=yes",
        "-o",
        f"ConnectTimeout={int(connect_timeout)}",
        "-o",
        "StrictHostKeyChecking=accept-new",
    ]


def _ssh_run(user: str, host: str, cmd_str: str, timeout_sec: float = 15.0) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["ssh", *_ssh_opts(), f"{user}@{host}", cmd_str],
        capture_output=True,
        text=True,
        timeout=timeout_sec,
        check=False,
    )


def _start_pi_receivers(
    pi_cmds: list[dict[str, Any]],
    args: argparse.Namespace,
) -> None:
    """Clean stale jobs, configure Wi-Fi/IGMP, start receivers & verify PIDs across all Pis."""
    user = args.pi_user
    sudo_pfx = "sudo -n " if user != "root" else ""
    iface = args.pi_wlan_iface

    def _launch_one(entry: dict[str, Any]) -> tuple[str, bool, str]:
        host = entry["host"]
        rx_s = " ".join(entry["rx_cmd"])
        frx_s = " ".join(entry["fec_rx_cmd"]) if entry["fec_rx_cmd"] else ""
        lines = [
            "set -e",
            "umask 0022",
            f"{sudo_pfx}pkill -TERM -x fec_rx_decoder 2>/dev/null || true",
            f"{sudo_pfx}pkill -TERM -x udp_rx_app 2>/dev/null || true",
            f"{sudo_pfx}pkill -TERM -x iperf3 2>/dev/null || true",
            "sleep 0.15",
            f"{sudo_pfx}rm -rf /dev/shm/sdn_fec_testbed",
            f"{sudo_pfx}mkdir -p /dev/shm/sdn_fec_testbed",
            f"{sudo_pfx}chmod 777 /dev/shm/sdn_fec_testbed",
            f"if command -v iw >/dev/null 2>&1; then {sudo_pfx}iw dev {iface} set power_save off || true; "
            f"elif [ -x /sbin/iwconfig ]; then {sudo_pfx}/sbin/iwconfig {iface} power off || true; fi",
            f"{sudo_pfx}ip route replace 224.0.0.0/4 dev {iface} || true",
            f"{sudo_pfx}sysctl -qw net.ipv4.conf.all.rp_filter=0",
            f"{sudo_pfx}sysctl -qw net.ipv4.conf.{iface}.rp_filter=0",
            f"{sudo_pfx}sysctl -qw net.ipv4.conf.{iface}.force_igmp_version=2",
            f"nohup {sudo_pfx}{rx_s} >/dev/shm/sdn_fec_testbed/udp_rx_ue{entry['ue_id']}.log 2>&1 </dev/null &",
        ]
        if frx_s:
            lines.append("sleep 0.15")
            lines.append(
                f"nohup {sudo_pfx}{frx_s} >/dev/shm/sdn_fec_testbed/fec_rx_ue{entry['ue_id']}.log 2>&1 </dev/null &"
            )
            lines.append("sleep 0.25")
            lines.append(
                "pgrep -x udp_rx_app >/dev/null && pgrep -x fec_rx_decoder >/dev/null"
            )
        else:
            lines.append("sleep 0.25")
            lines.append("pgrep -x udp_rx_app >/dev/null")

        res = _ssh_run(user, host, "\n".join(lines), timeout_sec=20.0)
        if res.returncode != 0:
            return host, False, (res.stderr or res.stdout).strip() or f"rc={res.returncode}"
        return host, True, "started"

    with ThreadPoolExecutor(max_workers=min(25, len(pi_cmds))) as pool:
        outcomes = list(pool.map(_launch_one, pi_cmds))
    bad = [(h, msg) for h, ok, msg in outcomes if not ok]
    if bad:
        raise RuntimeError(f"Failed starting Pi receivers: {bad}")


def _wait_and_collect_pis(
    pi_cmds: list[dict[str, Any]],
    args: argparse.Namespace,
    arch_out_dir: Path,
) -> None:
    """Wait up to 6s for Pi receivers to exit cleanly, terminate stragglers, and SCP logs concurrently."""
    user = args.pi_user
    sudo_pfx = "sudo -n " if user != "root" else ""

    def _finish_and_scp(entry: dict[str, Any]) -> tuple[str, bool, str]:
        host = entry["host"]
        ue_id = entry["ue_id"]
        rx_json = f"/dev/shm/sdn_fec_testbed/rx_ue{ue_id}_summary.json"
        wait_script = (
            f"for _ in $(seq 1 24); do "
            f"if ! pgrep -x udp_rx_app >/dev/null 2>&1 && [ -s '{rx_json}' ]; then break; fi; "
            f"sleep 0.25; done; "
            f"{sudo_pfx}pkill -TERM -x fec_rx_decoder 2>/dev/null || true; "
            f"{sudo_pfx}pkill -TERM -x udp_rx_app 2>/dev/null || true; "
            f"sleep 0.3"
        )
        _ssh_run(user, host, wait_script, timeout_sec=12.0)

        pi_dir = arch_out_dir / f"pi_{host}"
        pi_dir.mkdir(parents=True, exist_ok=True)
        cp = subprocess.run(
            [
                "scp",
                *_ssh_opts(),
                "-r",
                f"{user}@{host}:/dev/shm/sdn_fec_testbed/.",
                str(pi_dir),
            ],
            capture_output=True,
            text=True,
            timeout=20.0,
            check=False,
        )
        if cp.returncode != 0:
            return host, False, (cp.stderr or cp.stdout).strip() or f"scp rc={cp.returncode}"
        return host, True, "collected"

    with ThreadPoolExecutor(max_workers=min(25, len(pi_cmds))) as pool:
        outcomes = list(pool.map(_finish_and_scp, pi_cmds))
    bad = [(h, msg) for h, ok, msg in outcomes if not ok]
    if bad:
        print(f"WARNING: Pi collection errors: {bad}", file=sys.stderr)


def _stop_all_pi_receivers(pi_hosts: list[str], user: str) -> None:
    sudo_pfx = "sudo -n " if user != "root" else ""
    cmd_s = (
        f"{sudo_pfx}pkill -TERM -x fec_rx_decoder 2>/dev/null || true; "
        f"{sudo_pfx}pkill -TERM -x udp_rx_app 2>/dev/null || true; "
        f"{sudo_pfx}pkill -TERM -x iperf3 2>/dev/null || true"
    )
    with ThreadPoolExecutor(max_workers=min(25, len(pi_hosts))) as pool:
        list(pool.map(lambda h: _ssh_run(user, h, cmd_s, timeout_sec=8.0), pi_hosts))


def _collect_hw_arch_metrics(
    arch: str,
    arch_out_dir: Path,
    pi_hosts: list[str],
    pi_ips: dict[str, str],
    iperf_pi_host: str,
    args: argparse.Namespace,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Aggregate per-Pi JSON summaries and per-arch controller/Tx summaries."""

    def _load(p: Path) -> dict[str, Any]:
        if p.is_file():
            try:
                return json.loads(p.read_text(encoding="utf-8"))
            except (json.JSONDecodeError, OSError):
                return {}
        return {}

    tx_sum = _load(arch_out_dir / "tx_summary.json")
    fec_tx_sum = _load(arch_out_dir / "fec_tx_summary.json")
    telem_sum = _load(arch_out_dir / "telemetry_summary.json")
    n2p_sum = _load(arch_out_dir / "n2plus_summary.json")
    sdn_sum = _load(arch_out_dir / "sdn_controller_summary.json")

    if arch == "n0":
        tx_ing_mbps = float(tx_sum.get("avg_udp_mbps", 0.0)) if tx_sum else 0.0
        sys_mbps = tx_ing_mbps
        rep_mbps = 0.0
    elif arch == "n4":
        tx_ing_mbps = sum(
            float(
                _load(
                    arch_out_dir
                    / ("tx_summary.json" if idx == 1 else f"tx_ue{idx}_summary.json")
                ).get("avg_udp_mbps", 0.0)
            )
            for idx in range(1, len(pi_hosts) + 1)
        )
        sys_mbps = tx_ing_mbps
        rep_mbps = 0.0
    elif fec_tx_sum:
        el = max(
            0.1,
            float(tx_sum.get("elapsed_sec", 0.0))
            or float(fec_tx_sum.get("active_stream_sec", 0.0))
            or float(fec_tx_sum.get("elapsed_sec", args.duration_sec)),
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

    if arch == "n0":
        prov_k_or_layers = "0"
        ap_wire_mbps = tx_ing_mbps
    elif arch == "n4":
        prov_k_or_layers = f"uc_x{len(pi_hosts)}"
        ap_wire_mbps = tx_ing_mbps
    elif arch == "n1":
        prov_k_or_layers = f"static({args.static_fec_pct:g}%)"
        ap_wire_mbps = tx_ing_mbps
    elif arch == "n2plus":
        n2p_stats = exp_helpers._parse_n2plus_epoch_stats(arch_out_dir / "n2plus_epochs.csv")
        if n2p_stats is not None:
            mean_l, mean_r = n2p_stats
            prov_k_or_layers = f"L{mean_l:.1f}/r={mean_r:.0f}"
        else:
            fc = (n2p_sum.get("last_flow_caps", {}) or {}).get("1", {})
            prov_k_or_layers = f"L{fc.get('tx_cap_layers', 0)}/r={fc.get('r_tx_pkts', 0)}"
        ap_wire_mbps = tx_ing_mbps
    else:
        sdn_stats = exp_helpers._parse_sdn_epoch_stats(
            arch_out_dir / "sdn_controller_epochs.csv", args
        ).get(1)
        if sdn_stats is not None:
            mean_l = float(sdn_stats["mean_layer"])
            mean_r = float(sdn_stats["mean_r_prov"])
            mean_cap_r = float(sdn_stats["mean_tx_cap_r"])
            prov_k_or_layers = f"L{mean_l:.1f}/r={mean_r:.0f}"
            if arch == "sdn_mode0":
                ap_wire_mbps = sys_mbps + rep_mbps * min(
                    1.0, mean_r / max(1.0, float(args.r_max))
                )
            else:
                ap_wire_mbps = (
                    sys_mbps + rep_mbps * min(1.0, mean_r / max(1.0, mean_cap_r))
                    if mean_cap_r > 0
                    else sys_mbps
                )
        else:
            steady_l = (sdn_sum.get("steady_mean_layers", {}) or {}).get("1:1")
            steady_r = (sdn_sum.get("steady_mean_r_prov", {}) or {}).get("1:1")
            if steady_l is not None and steady_r is not None:
                mean_r = float(steady_r)
                prov_k_or_layers = f"L{float(steady_l):.1f}/r={mean_r:.0f}"
                if arch == "sdn_mode0":
                    ap_wire_mbps = sys_mbps + rep_mbps * min(
                        1.0, mean_r / max(1.0, float(args.r_max))
                    )
                else:
                    ap_wire_mbps = tx_ing_mbps
            else:
                last_layers = sdn_sum.get("last_active_layers", {}) or {}
                act_layers = sdn_sum.get("active_layers", {}) or {}
                layer_val = (
                    last_layers.get("1:1")
                    if last_layers.get("1:1") is not None
                    else act_layers.get("1:1", 0)
                )
                prov_k_or_layers = f"L{layer_val}"
                ap_wire_mbps = tx_ing_mbps

    iperf_tcp_mbps = exp_helpers._extract_iperf_mbps(
        arch_out_dir / f"pi_{iperf_pi_host}" / "iperf_client.json"
    )
    if iperf_tcp_mbps <= 0.0:
        iperf_tcp_mbps = exp_helpers._extract_iperf_mbps(arch_out_dir / "iperf_client.json")

    tcam_rules = sum(int(v) for v in (sdn_sum.get("switch_tcam_counts", {}) or {}).values())
    flow_mods = int(sdn_sum.get("flow_mods_sent", 0))
    barrier_us = float(sdn_sum.get("barrier_rtt_us_mean", 0.0))
    telem_bytes = int((telem_sum.get("totals", {}) or {}).get("udp_bytes", 0))
    fb_kbps = (telem_bytes * 8.0) / (max(0.1, float(args.duration_sec)) * 1000.0)

    ue_rows: list[dict[str, Any]] = []
    for idx, host in enumerate(pi_hosts, start=1):
        pi_dir = arch_out_dir / f"pi_{host}"
        rx = _load(pi_dir / f"rx_ue{idx}_summary.json")
        fec_rx = _load(pi_dir / f"fec_rx_ue{idx}_summary.json")

        if arch in ("n0", "n4"):
            pre_loss = float(rx.get("pre_fec_loss_rate", 0.0)) * 100.0
        else:
            sys_sent = int(fec_tx_sum.get("sys_pkts_sent", 0))
            if sys_sent > 0 and "sys_passthrough_pkts" in fec_rx:
                pre_loss = (
                    100.0
                    * max(0, sys_sent - int(fec_rx.get("sys_passthrough_pkts", 0)))
                    / float(sys_sent)
                )
            elif "pre_fec_loss_pct" in fec_rx:
                pre_loss = float(fec_rx["pre_fec_loss_pct"])
            else:
                pre_loss = 0.0

        ue_rows.append(
            {
                "arch": arch,
                "host": host,
                "ue_id": idx,
                "wlan_ip": pi_ips[host],
                "pre_fec_loss_pct": round(pre_loss, 3),
                "post_fec_pdr": round(float(rx.get("pkt_delivery_ratio", 0.0)), 4),
                "frame_delivery_ratio": round(float(rx.get("frame_delivery_ratio", 0.0)), 4),
                "keyframe_delivery_ratio": round(float(rx.get("keyframe_delivery_ratio", 0.0)), 4),
                "goodput_mbps": round(float(rx.get("goodput_mbps", 0.0)), 3),
                "one_way_us_p50": round(float(rx.get("one_way_us_p50", 0.0)), 1),
                "one_way_us_p99": round(float(rx.get("one_way_us_p99", 0.0)), 1),
                "last_rx_dscp": int(rx.get("last_rx_dscp", -1)),
                "fec_recovered_pkts": int(fec_rx.get("fec_recovered_pkts", 0)),
                "partial_salvaged_pkts": int(fec_rx.get("partial_salvaged_pkts", 0)),
                "dec_us_mean": round(float(fec_rx.get("dec_us_mean", 0.0)), 1),
                "fb_pkts_sent": int(fec_rx.get("fb_pkts_sent", 0)),
                "fb_bytes_sent": int(fec_rx.get("fb_bytes_sent", 0)),
                "rssi_dbm": int(rx.get("rssi_dbm", 0)),
                "freq_mhz": int(rx.get("freq_mhz", 0)),
                "rx_bitrate_mbps": round(float(rx.get("rx_bitrate_mbps", 0.0)), 1),
            }
        )

    n = max(1, len(ue_rows))
    summary_row = {
        "arch": arch,
        "num_pis": len(ue_rows),
        "mean_pre_fec_loss_pct": round(sum(r["pre_fec_loss_pct"] for r in ue_rows) / n, 3),
        "mean_post_fec_pdr": round(sum(r["post_fec_pdr"] for r in ue_rows) / n, 4),
        "worst_post_fec_pdr": round(min((r["post_fec_pdr"] for r in ue_rows), default=0.0), 4),
        "mean_frame_pdr": round(sum(r["frame_delivery_ratio"] for r in ue_rows) / n, 4),
        "mean_kf_pdr": round(sum(r["keyframe_delivery_ratio"] for r in ue_rows) / n, 4),
        "prov_k_or_layers": prov_k_or_layers,
        "mean_owd_p50_us": round(sum(r["one_way_us_p50"] for r in ue_rows) / n, 1),
        "max_owd_p99_us": round(max((r["one_way_us_p99"] for r in ue_rows), default=0.0), 1),
        "tx_ing_mbps": round(tx_ing_mbps, 3),
        "ap_wire_mbps": round(ap_wire_mbps, 3),
        "iperf3_tcp_mbps": round(iperf_tcp_mbps, 2),
        "tcam_rules": tcam_rules,
        "flow_mods": flow_mods,
        "barrier_us": round(barrier_us, 1),
        "fb_kbps": round(fb_kbps, 3),
    }
    return ue_rows, summary_row


def _format_hw_summary_table(rows: list[dict[str, Any]]) -> str:
    headers = [
        "Arch",
        "Pis",
        "MeanPreLoss%",
        "MeanPostPDR",
        "WorstPostPDR",
        "FramePDR",
        "KFPDR",
        "ProvK/Layers",
        "OwdP50us",
        "OwdP99us",
        "TxIngMbps",
        "ApWireMbps",
        "TCP_Mbps",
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
                str(r["num_pis"]),
                f"{r['mean_pre_fec_loss_pct']:.2f}",
                f"{r['mean_post_fec_pdr']:.4f}",
                f"{r['worst_post_fec_pdr']:.4f}",
                f"{r['mean_frame_pdr']:.4f}",
                f"{r['mean_kf_pdr']:.4f}",
                str(r["prov_k_or_layers"]),
                f"{r['mean_owd_p50_us']:.1f}",
                f"{r['max_owd_p99_us']:.1f}",
                f"{r['tx_ing_mbps']:.3f}",
                f"{r['ap_wire_mbps']:.3f}",
                f"{r['iperf3_tcp_mbps']:.2f}",
                str(r["tcam_rules"]),
                str(r["flow_mods"]),
                f"{r['barrier_us']:.1f}",
                f"{r['fb_kbps']:.3f}",
            ]
        )
    widths = [len(h) for h in headers]
    for frow in fmt_rows:
        for i, v in enumerate(frow):
            widths[i] = max(widths[i], len(v))

    def _line(cols: list[str]) -> str:
        return " | ".join(
            val.ljust(widths[i]) if i in (0, 7) else val.rjust(widths[i])
            for i, val in enumerate(cols)
        )

    sep = "-+-".join("-" * w for w in widths)
    return "\n".join([_line(headers), sep] + [_line(r) for r in fmt_rows])


def _run_live_hw_arch(
    arch: str,
    topo: TopologyConfig,
    bins: dict[str, Optional[str]],
    args: argparse.Namespace,
    arch_out_dir: Path,
    pi_hosts: list[str],
    pi_ips: dict[str, str],
    iperf_pi_host: str,
) -> None:
    """Execute one architecture live over physical NIC -> R7000 -> Pis and cleanly restore state."""
    plan = _build_hw_arch_plan(
        arch=arch,
        topo=topo,
        bins=bins,
        args=args,
        arch_out_dir=arch_out_dir,
        pi_hosts=pi_hosts,
        pi_ips=pi_ips,
        iperf_pi_host=iperf_pi_host,
    )
    is_sdn = arch in ("sdn_mode0", "sdn_mode1")
    fabric = HybridMininetFabric(topo, enable_ctrl_mgmt_veth=True)

    sdn_proc: Any = None
    log_proc: Any = None
    n2p_proc: Any = None
    fec_tx_proc: Any = None
    pcap_proc: Any = None
    iperf_srv_proc: Any = None
    iperf_cli_future: Any = None
    iperf_pool: Any = None

    def _sig_handler(signum: int, _frame: Any) -> None:
        raise KeyboardInterrupt(f"Received signal {signum}")

    def _assert_daemon_alive(proc: Any, name: str) -> None:
        if proc is not None and proc.poll() is not None:
            try:
                out_b, err_b = proc.communicate(timeout=2.0)
            except Exception:
                out_b, err_b = b"", b""
            err_s = (err_b or out_b or b"").decode("utf-8", errors="replace").strip()
            raise RuntimeError(
                f"{name} exited prematurely (rc={proc.returncode}): {err_s}"
            )

    prev_sigint = signal.getsignal(signal.SIGINT)
    prev_sigterm = signal.getsignal(signal.SIGTERM)
    signal.signal(signal.SIGINT, _sig_handler)
    signal.signal(signal.SIGTERM, _sig_handler)

    try:
        fabric.start()

        if is_sdn:
            attach_map = fabric.export_sdn_attachment_map()
            ctrl_cfg = exp_helpers.build_sdn_ctrl_config(
                topo, attach_map, arch, args, arch_out_dir
            )
            ctrl_cfg["ap_channels"]["1"] = int(args.ap1_channel)
            ctrl_cfg["ue_ip_to_ap"] = {pi_ips[h]: 1 for h in pi_hosts}
            cfg_path = Path(plan["sdn_ctrl_config_path"])
            cfg_path.write_text(json.dumps(ctrl_cfg, indent=2) + "\n", encoding="utf-8")
            sdn_proc = subprocess.Popen(
                plan["sdn_ctrl_cmd"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            time.sleep(1.5)
            _assert_daemon_alive(sdn_proc, "sdn_fec_controller.py")

        for _attempt in range(3):
            if fabric.ping_from_tx(args.ap1_ip, count=2, timeout_sec=2):
                break
            time.sleep(0.4)
        else:
            raise RuntimeError(f"h_tx cannot ping R7000 AP1 at {args.ap1_ip}")

        first_pi_ip = pi_ips[pi_hosts[0]]
        for _attempt in range(3):
            if fabric.ping_from_tx(first_pi_ip, count=2, timeout_sec=2):
                break
            time.sleep(0.4)
        else:
            raise RuntimeError(f"h_tx cannot ping Pi '{pi_hosts[0]}' at {first_pi_ip}")

        if plan["logging_cmd"]:
            h_ctrl = fabric.hosts[topo.ctrl_host_name]
            log_proc = h_ctrl.popen(
                plan["logging_cmd"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            time.sleep(0.35)
            _assert_daemon_alive(log_proc, "logging_server.py")

        if plan["n2plus_cmd"]:
            n2p_proc = subprocess.Popen(
                plan["n2plus_cmd"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            time.sleep(0.25)
            _assert_daemon_alive(n2p_proc, "nonsdn_n2plus_adapter.py")

        _start_pi_receivers(plan["pi_commands"], args)
        time.sleep(0.6)  # Allow IGMPv2 Membership Reports to settle on R7000 + OVS

        tx_node = fabric.hosts[topo.tx_host_name]
        vnf_node = (
            fabric.hosts[topo.vnf_host_name]
            if topo.vnf_placement == "dedicated_vnf_host" and arch not in ("n0", "n4")
            else tx_node
        )
        vnf_if = fabric.host_ifaces[vnf_node.name]
        tx_if = fabric.host_ifaces[tx_node.name]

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
                    plan["pcap_path"],
                    "udp",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
            )
            time.sleep(0.2)

        if plan["fec_tx_cmd"]:
            ftx_cmd = list(plan["fec_tx_cmd"])
            idx_if = ftx_cmd.index("--iface")
            ftx_cmd[idx_if + 1] = vnf_if
            fec_tx_proc = vnf_node.popen(
                ftx_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE
            )
            time.sleep(0.25)
            _assert_daemon_alive(fec_tx_proc, "fec_tx_labeller")

        if args.with_iperf3 and bins["iperf3_bin"]:
            uc_srv_ip = str(ipaddress.IPv4Interface(topo.uc_server_ip).ip)
            h_uc = fabric.hosts[topo.uc_server_name]
            iperf_srv_proc = h_uc.popen(
                [str(bins["iperf3_bin"]), "-s", "-B", uc_srv_ip, "-p", "5201"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            time.sleep(0.25)
            iperf_entry = next(e for e in plan["pi_commands"] if e["iperf_cmd"])
            iperf_cmd_str = (
                " ".join(iperf_entry["iperf_cmd"])
                + " > /dev/shm/sdn_fec_testbed/iperf_client.json 2>/dev/null"
            )
            iperf_pool = ThreadPoolExecutor(max_workers=1)
            iperf_cli_future = iperf_pool.submit(
                _ssh_run,
                args.pi_user,
                iperf_pi_host,
                iperf_cmd_str,
                float(args.duration_sec) + 20.0,
            )

        _assert_daemon_alive(sdn_proc, "sdn_fec_controller.py")
        _assert_daemon_alive(log_proc, "logging_server.py")
        _assert_daemon_alive(n2p_proc, "nonsdn_n2plus_adapter.py")

        tx_procs: list[Any] = []
        for tcmd in plan["tx_cmds"]:
            c = list(tcmd)
            idx_if = c.index("--iface")
            c[idx_if + 1] = tx_if
            tx_procs.append(tx_node.popen(c, stdout=subprocess.PIPE, stderr=subprocess.PIPE))

        tx_wait_lim = float(args.duration_sec) + 25.0
        for tp in tx_procs:
            _, tx_err = tp.communicate(timeout=tx_wait_lim)
            if tp.returncode != 0:
                raise RuntimeError(
                    f"udp_tx_app failed (rc={tp.returncode}): {tx_err.decode('utf-8', errors='replace')}"
                )

        if fec_tx_proc is not None:
            _, ftx_err = fec_tx_proc.communicate(timeout=20.0)
            if fec_tx_proc.returncode != 0:
                raise RuntimeError(
                    f"fec_tx_labeller failed (rc={fec_tx_proc.returncode}): "
                    f"{ftx_err.decode('utf-8', errors='replace')}"
                )
            fec_tx_proc = None

        if iperf_cli_future is not None:
            try:
                iperf_cli_future.result(timeout=20.0)
            except Exception as exc:
                print(f"WARNING: remote iperf3 failed on {iperf_pi_host}: {exc}", file=sys.stderr)

        _wait_and_collect_pis(plan["pi_commands"], args, arch_out_dir)

        if args.pcap and Path(plan["pcap_path"]).is_file():
            os.chmod(plan["pcap_path"], 0o644)
    finally:
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGTERM, prev_sigterm)
        try:
            _stop_all_pi_receivers(pi_hosts, args.pi_user)
        except Exception:
            pass
        if iperf_pool is not None:
            iperf_pool.shutdown(wait=False)
        for proc in (pcap_proc, fec_tx_proc, iperf_srv_proc, n2p_proc, log_proc, sdn_proc):
            if proc is not None and proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=4.0)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
        fabric.stop()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Stage 3-4 Physical Hardware SDN + Wi-Fi Multicast AL-FEC Experiment Runner."
    )
    parser.add_argument(
        "--arch",
        default="baseline",
        help="Architecture(s): n0,n1,n2plus,n4,sdn_mode0,sdn_mode1,baseline,all or comma list (default: baseline)",
    )
    parser.add_argument(
        "--preset",
        default="tree_3sw",
        choices=["single_ap_1sw", "tree_3sw", "tia942_6sw", "linear_n"],
        help="Wired switch graph preset (default: tree_3sw)",
    )
    parser.add_argument("--linear-hops", type=int, default=4)
    parser.add_argument("--ap1-nic", default="enx000acd333e0d", help="Host USB/PCIe NIC wired to AP1 LAN port")
    parser.add_argument("--ap2-nic", default="", help="Optional host NIC wired to AP2 LAN port")
    parser.add_argument("--ap1-ip", default="10.0.0.10", help="R7000 AP1 management br0 IPv4 (default: 10.0.0.10)")
    parser.add_argument(
        "--ap1-channel",
        type=int,
        default=48,
        help="5 GHz Wi-Fi channel number of physical AP1 (default: 48)",
    )
    parser.add_argument(
        "--archive-dir",
        default="",
        help="Optional persistent directory (e.g. /workspace/physical_testbed/hardware_logs) to archive lightweight summary CSV/JSON + controller epoch CSVs",
    )
    parser.add_argument("--pi-hosts", default="p1-p25", help="Pi host list/ranges (default: p1-p25)")
    parser.add_argument("--pi-user", default="pi", help="SSH user on Pis (default: pi)")
    parser.add_argument("--pi-wlan-iface", default="wlan0", help="Pi Wi-Fi interface (default: wlan0)")
    parser.add_argument("--pi-wlan-ip-offset", type=int, default=40, help="p<k> -> 10.0.0.<offset+k> (default: 40)")
    parser.add_argument("--ntp-server", default="11.0.0.162", help="Local NTP server IPv4 (default: 11.0.0.162)")
    parser.add_argument("--max-ntp-offset-ms", type=float, default=2.0, help="Max allowed Pi clock offset ms (default: 2.0)")
    parser.add_argument("--skip-ap-verify", action="store_true", help="Skip Telnet R7000 preflight check")
    parser.add_argument("--skip-ntp-check", action="store_true", help="Skip parallel Pi NTP preflight check")
    parser.add_argument("--deploy-pis", action="store_true", help="Deploy aarch64 binaries to Pis before run")
    parser.add_argument("--with-iperf3", action="store_true", help="Run co-hosted downlink TCP competition on --iperf-pi")
    parser.add_argument("--iperf-pi", default="", help="Target Pi alias for iperf3 -R (default: last in --pi-hosts)")
    parser.add_argument("--pcap", action="store_true", help="Capture VNF egress UDP pcap")
    parser.add_argument("--vnf-placement", default="colocated_tx", choices=["colocated_tx", "dedicated_vnf_host"])
    parser.add_argument("--profile", default="cbr", choices=["cbr", "vbr_video"])
    parser.add_argument("--rate-mbps", type=float, default=4.0)
    parser.add_argument("--pkt-bytes", type=int, default=1316)
    parser.add_argument("--fps", type=float, default=30.0)
    parser.add_argument("--gop", type=int, default=30)
    parser.add_argument("--dscp", type=int, default=32)
    parser.add_argument("--block-ms", type=int, default=200)
    parser.add_argument("--codec", default="auto", choices=["auto", "rs256", "raptorq"])
    parser.add_argument("--rs-matrix", default="rfc6865_vandermonde", choices=["rfc6865_vandermonde", "cauchy"])
    parser.add_argument("--static-fec-pct", type=float, default=40.0)
    parser.add_argument("--r-max", type=int, default=64)
    parser.add_argument("--l-max", type=int, default=8)
    parser.add_argument("--layer-schedule", default="log", choices=["log", "unit", "uniform", "pow2"])
    parser.add_argument("--comp-mode", default="aligned_cidr", choices=["aligned_cidr", "unaligned_dyadic", "exact_of10"])
    parser.add_argument("--partial-decode", default="on", choices=["on", "off"])
    parser.add_argument("--feedback-mode", default="compact_et_udp", choices=["compact_et_udp", "rfc3611_rtcp_xr"])
    parser.add_argument("--k-target", type=int, default=30)
    parser.add_argument("--duration-sec", type=float, default=15.0)
    parser.add_argument("--run-id", default="")
    parser.add_argument("--out-dir", default="")
    parser.add_argument("--dry-run", action="store_true")
    return parser


def _write_csv_rows(path: Path, columns: list[str], rows: list[dict[str, Any]]) -> None:
    with path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=columns)
        writer.writeheader()
        for r in rows:
            writer.writerow(r)


def _archive_lightweight_results(
    out_dir: Path,
    archive_root: Path,
    run_id: str,
    arches: list[str],
) -> Path:
    """Copy lightweight summary CSV/JSON + controller epoch CSVs into persistent storage."""
    archive_root.mkdir(parents=True, exist_ok=True)
    dst = archive_root / f"hw_{run_id}"
    dst.mkdir(parents=True, exist_ok=True)

    for fname in (
        "hardware_summary.csv",
        "hardware_summary.json",
        "hardware_per_ue.csv",
        "dry_run_plan.json",
    ):
        src = out_dir / fname
        if src.is_file():
            shutil.copy2(src, dst / fname)

    arch_files = (
        "topology_effective.json",
        "tx_summary.json",
        "fec_tx_summary.json",
        "telemetry_summary.json",
        "n2plus_summary.json",
        "n2plus_epochs.csv",
        "sdn_ctrl_config.json",
        "sdn_controller_summary.json",
        "sdn_controller_epochs.csv",
    )
    for arch in arches:
        src_arch = out_dir / arch
        if not src_arch.is_dir():
            continue
        dst_arch = dst / arch
        dst_arch.mkdir(parents=True, exist_ok=True)
        for fname in arch_files:
            src_f = src_arch / fname
            if src_f.is_file():
                shutil.copy2(src_f, dst_arch / fname)

    if os.geteuid() == 0 and archive_root.exists():
        st = archive_root.stat()
        os.chown(dst, st.st_uid, st.st_gid)
        for root, dirs, files in os.walk(dst):
            for d in dirs:
                os.chown(Path(root) / d, st.st_uid, st.st_gid)
            for f in files:
                os.chown(Path(root) / f, st.st_uid, st.st_gid)

    return dst


def main(argv: Optional[list[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        arches = parse_arches(args.arch)
        pi_hosts = parse_host_spec(args.pi_hosts)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    iperf_pi_host = args.iperf_pi.strip() or pi_hosts[-1]
    if iperf_pi_host not in pi_hosts:
        print(f"ERROR: --iperf-pi '{iperf_pi_host}' is not in --pi-hosts ({pi_hosts})", file=sys.stderr)
        return 2

    run_id = args.run_id or datetime.now().strftime("%Y%m%d_%H%M%S")
    out_dir = Path(args.out_dir) if args.out_dir else Path(f"/dev/shm/sdn_fec_testbed/hw_{run_id}")
    out_dir.mkdir(parents=True, exist_ok=True)

    bins = _resolve_hw_binaries(
        arches=arches,
        require_iperf3=args.with_iperf3,
        require_tcpdump=args.pcap,
        dry_run=args.dry_run,
    )
    pi_ips = resolve_pi_wlan_ips(
        pi_hosts=pi_hosts,
        pi_user=args.pi_user,
        wlan_iface=args.pi_wlan_iface,
        ip_offset=args.pi_wlan_ip_offset,
        dry_run=args.dry_run,
    )

    if args.dry_run:
        preflight = exp_helpers._run_localhost_preflight(str(bins["tx_bin"]), str(bins["rx_bin"]), out_dir)
        plans: dict[str, Any] = {}
        per_ue_rows: list[dict[str, Any]] = []
        summary_rows: list[dict[str, Any]] = []
        for arch in arches:
            fabric_mode = "sdn_openflow13" if arch in ("sdn_mode0", "sdn_mode1") else "nonsdn_standalone"
            igmp_snoop = arch in ("n1", "n2plus", "n4")
            topo = make_hardware_topology(
                preset=args.preset,
                ap1_nic=args.ap1_nic,
                ap2_nic=args.ap2_nic,
                igmp_snooping=igmp_snoop,
                linear_hops=args.linear_hops,
                vnf_placement=args.vnf_placement,
                fabric_mode=fabric_mode,
                enable_inband_ctrl_host=True,
            )
            arch_dir = out_dir / arch
            plans[arch] = _build_hw_arch_plan(
                arch=arch,
                topo=topo,
                bins=bins,
                args=args,
                arch_out_dir=arch_dir,
                pi_hosts=pi_hosts,
                pi_ips=pi_ips,
                iperf_pi_host=iperf_pi_host,
            )
            ue_r, sum_r = _collect_hw_arch_metrics(
                arch=arch,
                arch_out_dir=arch_dir,
                pi_hosts=pi_hosts,
                pi_ips=pi_ips,
                iperf_pi_host=iperf_pi_host,
                args=args,
            )
            per_ue_rows.extend(ue_r)
            summary_rows.append(sum_r)

        plan_doc = {
            "dry_run": True,
            "arches": arches,
            "pi_hosts": pi_hosts,
            "pi_ips": pi_ips,
            "iperf_pi_host": iperf_pi_host,
            "preflight_localhost": preflight,
            "plans": plans,
        }
        (out_dir / "dry_run_plan.json").write_text(json.dumps(plan_doc, indent=2) + "\n", encoding="utf-8")
        _write_csv_rows(out_dir / "hardware_per_ue.csv", PER_UE_CSV_COLUMNS, per_ue_rows)
        _write_csv_rows(out_dir / "hardware_summary.csv", SUMMARY_CSV_COLUMNS, summary_rows)
        (out_dir / "hardware_summary.json").write_text(
            json.dumps({"dry_run": True, "summary": summary_rows, "per_ue": per_ue_rows}, indent=2) + "\n",
            encoding="utf-8",
        )
        archived_msg = ""
        if args.archive_dir.strip():
            arch_dst = _archive_lightweight_results(
                out_dir, Path(args.archive_dir.strip()), run_id, arches
            )
            archived_msg = f" archive={arch_dst}"
        print(
            f"[HW-EXP DRY-RUN PASS] arches={','.join(arches)} pis={len(pi_hosts)} "
            f"preflight_pkts={preflight['unique_rx_pkts']}/{preflight['sent_pkts']} "
            f"out_dir={out_dir}{archived_msg}"
        )
        return 0

    if os.geteuid() != 0:
        print(
            "ERROR: Live Mininet + physical NIC wiring requires root privileges (run with sudo).",
            file=sys.stderr,
        )
        return 1

    # Live Pre-Flight (run BEFORE OVS detaches enx000acd333e0d from 10.0.0.1/24!)
    if args.deploy_pis:
        dep = subprocess.run(
            [str(bins["deploy_pis_sh"]), "deploy", "--user", args.pi_user, "--hosts", ",".join(pi_hosts)],
            check=False,
        )
        if dep.returncode != 0:
            print("ERROR: Pi binary deployment failed.", file=sys.stderr)
            return dep.returncode

    if not args.skip_ap_verify:
        ap_rc = subprocess.run(
            [sys.executable, str(bins["verify_r7000_py"]), "--ap-ip", args.ap1_ip, "--enforce"],
            check=False,
        ).returncode
        if ap_rc != 0:
            print(f"ERROR: R7000 preflight verification failed on {args.ap1_ip}", file=sys.stderr)
            return ap_rc

    if not args.skip_ntp_check:
        ntp_rc = ntp_status_parser.main(
            [
                "--mode",
                "check-ntp",
                "--user",
                args.pi_user,
                "--ntp-server",
                args.ntp_server,
                "--max-offset-ms",
                str(args.max_ntp_offset_ms),
                *pi_hosts,
            ]
        )
        if ntp_rc != 0:
            print("ERROR: Pi NTP clock sync verification failed.", file=sys.stderr)
            return ntp_rc

    per_ue_rows = []
    summary_rows = []
    for arch in arches:
        fabric_mode = "sdn_openflow13" if arch in ("sdn_mode0", "sdn_mode1") else "nonsdn_standalone"
        igmp_snoop = arch in ("n1", "n2plus", "n4")
        topo = make_hardware_topology(
            preset=args.preset,
            ap1_nic=args.ap1_nic,
            ap2_nic=args.ap2_nic,
            igmp_snooping=igmp_snoop,
            linear_hops=args.linear_hops,
            vnf_placement=args.vnf_placement,
            fabric_mode=fabric_mode,
            enable_inband_ctrl_host=True,
        )
        arch_dir = out_dir / arch
        _run_live_hw_arch(
            arch=arch,
            topo=topo,
            bins=bins,
            args=args,
            arch_out_dir=arch_dir,
            pi_hosts=pi_hosts,
            pi_ips=pi_ips,
            iperf_pi_host=iperf_pi_host,
        )
        ue_r, sum_r = _collect_hw_arch_metrics(
            arch=arch,
            arch_out_dir=arch_dir,
            pi_hosts=pi_hosts,
            pi_ips=pi_ips,
            iperf_pi_host=iperf_pi_host,
            args=args,
        )
        per_ue_rows.extend(ue_r)
        summary_rows.append(sum_r)

    _write_csv_rows(out_dir / "hardware_per_ue.csv", PER_UE_CSV_COLUMNS, per_ue_rows)
    _write_csv_rows(out_dir / "hardware_summary.csv", SUMMARY_CSV_COLUMNS, summary_rows)
    (out_dir / "hardware_summary.json").write_text(
        json.dumps({"dry_run": False, "summary": summary_rows, "per_ue": per_ue_rows}, indent=2) + "\n",
        encoding="utf-8",
    )
    archived_msg = ""
    if args.archive_dir.strip():
        arch_dst = _archive_lightweight_results(
            out_dir, Path(args.archive_dir.strip()), run_id, arches
        )
        archived_msg = f" archive={arch_dst}"
    print(_format_hw_summary_table(summary_rows))
    print(f"[HW-EXP PASS] summary_csv={out_dir / 'hardware_summary.csv'} out_dir={out_dir}{archived_msg}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
