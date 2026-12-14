#!/usr/bin/env python3
"""Non-SDN N2+ Smart-Tx Sender Adapter (TCP :9101 NDJSON -> V3ControlCore -> UDP :9102)."""

from __future__ import annotations

import argparse
import asyncio
import csv
import json
from pathlib import Path
import signal
import socket
import struct
import sys
import time
from typing import Any, Optional

from v3_control_bridge import (
    ControllerParams,
    DomainAirtime,
    FlowConfig,
    FlowTxCapDecision,
    LayerScheduleKind,
    PairDecision,
    UeRecord,
    V3ControlCore,
    parse_admin_codec_policy,
    parse_layer_schedule_kind,
)


NORTHBOUND_CAP_MAGIC = 0x4E42
NORTHBOUND_GATE_SOURCE = 0xFFFF


def pack_northbound_cap_8b(
    flow_id: int, capped_repair_layers: int, tx_headroom: int = 0
) -> bytes:
    """Pack 8 B NorthboundCapControlHeader (!HHHH)."""
    return struct.pack(
        "!HHHH",
        NORTHBOUND_CAP_MAGIC,
        int(flow_id) & 0xFFFF,
        int(capped_repair_layers) & 0xFFFF,
        int(tx_headroom) & 0xFFFF,
    )


def unpack_northbound_cap_8b(data: bytes) -> tuple[int, int, int, int]:
    """Unpack 8 B NorthboundCapControlHeader -> (magic, flow_id, cap_layers, headroom)."""
    if len(data) < 8:
        raise ValueError(f"Expected 8 B cap header, got {len(data)} B")
    return struct.unpack("!HHHH", data[:8])


def parse_ap_channel_map(spec: str) -> dict[int, int]:
    """Parse '1:56,2:149' into {1: 56, 2: 149}."""
    out: dict[int, int] = {}
    if not spec or not spec.strip():
        return out
    for part in spec.split(","):
        part = part.strip()
        if not part:
            continue
        k_s, v_s = part.split(":", 1)
        out[int(k_s.strip())] = int(v_s.strip())
    return out


class N2PlusAdapter:
    """Evaluates telemetry snapshots via V3ControlCore(nonsdn_n2plus_mode=True) and sends UDP :9102 caps."""

    def __init__(
        self,
        params: Optional[ControllerParams] = None,
        flows: Optional[list[FlowConfig]] = None,
        ap_channels: Optional[dict[int, int]] = None,
        cap_dst_ip: str = "127.0.0.1",
        cap_dst_port: int = 9102,
        min_emergency_gap_sec: float = 0.5,
        lease_refresh_sec: float = 1.0,
        gate_when_empty_after_seen: bool = True,
        stats_csv: str = "/dev/shm/sdn_fec_testbed/n2plus_epochs.csv",
        summary_json: str = "/dev/shm/sdn_fec_testbed/n2plus_summary.json",
        quiet: bool = False,
    ) -> None:
        self.params = params or ControllerParams()
        self.flows = flows or [FlowConfig()]
        self.ap_channels = dict(ap_channels or {})
        self.cap_dst_ip = cap_dst_ip
        self.cap_dst_port = int(cap_dst_port)
        self.min_emergency_gap_sec = float(min_emergency_gap_sec)
        self.lease_refresh_sec = float(lease_refresh_sec)
        self.gate_when_empty_after_seen = bool(gate_when_empty_after_seen)
        self.stats_csv = stats_csv
        self.summary_json = summary_json
        self.quiet = quiet

        self.core = V3ControlCore(
            params=self.params, flows=self.flows, nonsdn_n2plus_mode=True
        )
        self._flow_by_id = {fl.flow_id: fl for fl in self.flows}
        self._seen_telemetry_flows: set[int] = set()
        self._last_epoch_run_sec: float = -1e9
        self._last_cap_sent: dict[int, tuple[int, float]] = {}
        self._udp_sock: Optional[socket.socket] = None
        self._epochs_run: int = 0
        self._caps_sent: int = 0
        self._last_caps_by_flow: dict[int, FlowTxCapDecision] = {}
        self._csv_file: Any = None
        self._csv_writer: Any = None

    def open_outputs(self) -> None:
        if self._udp_sock is None:
            self._udp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        if self.stats_csv and self.stats_csv.lower() != "none" and self._csv_file is None:
            p = Path(self.stats_csv)
            p.parent.mkdir(parents=True, exist_ok=True)
            self._csv_file = p.open("w", encoding="utf-8", newline="")
            self._csv_writer = csv.writer(self._csv_file)
            self._csv_writer.writerow(
                [
                    "epoch_idx",
                    "timestamp_sec",
                    "trigger",
                    "flow_id",
                    "active_ues",
                    "max_ap_layer",
                    "tx_cap_layers",
                    "r_tx_pkts",
                    "source_gated",
                ]
            )
            self._csv_file.flush()

    def close(self) -> None:
        if self._udp_sock is not None:
            try:
                self._udp_sock.close()
            except Exception:
                pass
            self._udp_sock = None
        if self._csv_file is not None:
            self._csv_file.flush()
            self._csv_file.close()
            self._csv_file = None
        self.write_summary_json()
        self.core.close()

    def write_summary_json(self) -> None:
        if not self.summary_json or self.summary_json.lower() == "none":
            return
        p = Path(self.summary_json)
        p.parent.mkdir(parents=True, exist_ok=True)
        summary = {
            "mode": "nonsdn_n2plus",
            "epochs_run": self._epochs_run,
            "caps_sent": self._caps_sent,
            "cap_dst": f"{self.cap_dst_ip}:{self.cap_dst_port}",
            "last_flow_caps": {
                str(fid): {
                    "max_ap_layer": fc.max_ap_layer,
                    "tx_cap_layers": fc.tx_cap_layers,
                    "r_tx_pkts": fc.r_tx_pkts,
                    "source_gated": fc.source_gated,
                }
                for fid, fc in sorted(self._last_caps_by_flow.items())
            },
        }
        p.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    def process_snapshot(
        self,
        snapshot: dict[str, Any],
        send_udp: bool = True,
        domains: Optional[list[DomainAirtime]] = None,
    ) -> tuple[list[PairDecision], list[FlowTxCapDecision], list[bytes]]:
        """Process one NDJSON snapshot dict -> (pair_decisions, flow_caps, emitted_cap_pkts)."""
        trigger = str(snapshot.get("trigger", "periodic"))
        now_mono = float(
            snapshot.get("monotonic_sec", snapshot.get("timestamp_sec", time.monotonic()))
        )
        if trigger == "emergency" and (
            now_mono - self._last_epoch_run_sec < self.min_emergency_gap_sec
        ):
            return [], [], []
        self._last_epoch_run_sec = now_mono

        pi_fb = float(snapshot.get("pi_fb", 1.0))
        if abs(pi_fb - self.params.feedback_sample_prob) > 1e-9:
            self.params.feedback_sample_prob = pi_fb
            self.core.configure(self.params, self.flows)

        ue_records: list[UeRecord] = []
        for rec in snapshot.get("records", []):
            fid = int(rec.get("flow_id", 1))
            ap_id = int(rec.get("ap_id", 1))
            ch_id = int(rec.get("channel_id", self.ap_channels.get(ap_id, 56)))
            age_sec = float(rec.get("age_sec", 0.0))
            ue_records.append(
                UeRecord(
                    ue_id=int(rec["ue_id"]),
                    ap_id=ap_id,
                    flow_id=fid,
                    channel_id=ch_id,
                    pre_fec_loss_hat=float(rec.get("pre_fec_loss_hat", 0.0)),
                    post_fec_fail_hat=float(rec.get("post_fec_fail_hat", 0.0)),
                    obs_blocks=int(rec.get("obs_blocks", 0)),
                    failed_blocks=int(rec.get("failed_blocks", 0)),
                    obs_sys_pkts=int(rec.get("obs_sys_pkts", 0)),
                    erased_sys_pkts=int(rec.get("erased_sys_pkts", 0)),
                    block_erasure_var_hat=float(rec.get("block_erasure_var_hat", 0.0)),
                    min_symbol_surplus=float(rec.get("min_symbol_surplus", 0.0)),
                    last_report_sec=max(0.0, now_mono - max(0.0, age_sec)),
                    active_codec_id=int(rec.get("active_codec_id", 0)),
                )
            )
            self._seen_telemetry_flows.add(fid)

        pair_decisions, flow_caps = self.core.step_epoch(
            now_sec=now_mono,
            records=ue_records,
            domains=domains or [],
            nonsdn_n2plus_mode=True,
        )
        self._epochs_run += 1

        emitted_pkts: list[bytes] = []
        active_ues = int(snapshot.get("active_ue_count", len(ue_records)))
        for fc in flow_caps:
            self._last_caps_by_flow[fc.flow_id] = fc
            fl = self._flow_by_id.get(fc.flow_id, FlowConfig(flow_id=fc.flow_id))
            if fc.source_gated:
                if fc.flow_id in self._seen_telemetry_flows and self.gate_when_empty_after_seen:
                    wire_cap = NORTHBOUND_GATE_SOURCE
                else:
                    # Before first UE telemetry arrives, keep l_max open so bootstrapping succeeds.
                    wire_cap = int(fl.l_max)
            else:
                wire_cap = int(fc.tx_cap_layers)

            prev = self._last_cap_sent.get(fc.flow_id)
            should_send = (
                prev is None
                or prev[0] != wire_cap
                or (now_mono - prev[1]) >= self.lease_refresh_sec
            )
            if should_send:
                pkt = pack_northbound_cap_8b(fc.flow_id, wire_cap, 0)
                emitted_pkts.append(pkt)
                if send_udp:
                    if self._udp_sock is None:
                        self._udp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                    self._udp_sock.sendto(pkt, (self.cap_dst_ip, self.cap_dst_port))
                    self._caps_sent += 1
                self._last_cap_sent[fc.flow_id] = (wire_cap, now_mono)

            if self._csv_writer is not None:
                self._csv_writer.writerow(
                    [
                        self._epochs_run,
                        snapshot.get("timestamp_sec", now_mono),
                        trigger,
                        fc.flow_id,
                        active_ues,
                        fc.max_ap_layer,
                        wire_cap,
                        fc.r_tx_pkts,
                        1 if fc.source_gated else 0,
                    ]
                )
                self._csv_file.flush()

        return pair_decisions, flow_caps, emitted_pkts


async def run_n2plus_client(
    adapter: N2PlusAdapter,
    telemetry_ip: str,
    telemetry_port: int,
    duration_sec: float = 0.0,
) -> None:
    adapter.open_outputs()
    stop_event = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, stop_event.set)
        except NotImplementedError:
            pass

    t_start = time.monotonic()
    try:
        while not stop_event.is_set():
            if duration_sec > 0.0 and (time.monotonic() - t_start) >= duration_sec:
                break
            try:
                reader, writer = await asyncio.wait_for(
                    asyncio.open_connection(telemetry_ip, telemetry_port), timeout=1.0
                )
            except (OSError, asyncio.TimeoutError):
                try:
                    await asyncio.wait_for(stop_event.wait(), timeout=0.25)
                except asyncio.TimeoutError:
                    pass
                continue

            try:
                while not stop_event.is_set():
                    if duration_sec > 0.0 and (time.monotonic() - t_start) >= duration_sec:
                        stop_event.set()
                        break
                    try:
                        raw_line = await asyncio.wait_for(
                            reader.readline(), timeout=0.5
                        )
                    except asyncio.TimeoutError:
                        continue
                    if not raw_line:
                        break
                    line = raw_line.decode("utf-8", errors="ignore").strip()
                    if not line:
                        continue
                    try:
                        snap = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    adapter.process_snapshot(snap, send_udp=True)
            finally:
                try:
                    writer.close()
                except Exception:
                    pass
    finally:
        adapter.close()


def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="Non-SDN N2+ Smart-Tx Sender Adapter")
    p.add_argument("--telemetry-ip", default="10.1.0.254")
    p.add_argument("--telemetry-port", type=int, default=9101)
    p.add_argument("--cap-dst-ip", default="127.0.0.1")
    p.add_argument("--cap-dst-port", type=int, default=9102)
    p.add_argument("--flow-id", type=int, default=1)
    p.add_argument("--k-pkt", type=int, default=35)
    p.add_argument("--g-src", type=int, default=1)
    p.add_argument("--g-fec", type=int, default=1)
    p.add_argument("--r-max", type=int, default=64)
    p.add_argument("--l-max", type=int, default=8)
    p.add_argument("--layer-schedule", default="log")
    p.add_argument("--block-ms", type=int, default=200)
    p.add_argument("--eps-blk", type=float, default=1e-3)
    p.add_argument("--gamma", type=float, default=0.95)
    p.add_argument("--codec", default="auto")
    p.add_argument("--epoch-sec", type=float, default=1.0)
    p.add_argument("--min-emergency-gap-sec", type=float, default=0.5)
    p.add_argument("--stale-sec", type=float, default=17.0)
    p.add_argument("--hold-sec", type=float, default=4.0)
    p.add_argument("--decay-t90-sec", type=float, default=8.0)
    p.add_argument("--downward-hyst-pkts", type=int, default=2)
    p.add_argument("--mc-phy-rate-mbps", type=float, default=19.5)
    p.add_argument("--ap-channels", default="1:56,2:149")
    p.add_argument(
        "--stats-csv", default="/dev/shm/sdn_fec_testbed/n2plus_epochs.csv"
    )
    p.add_argument(
        "--summary-json", default="/dev/shm/sdn_fec_testbed/n2plus_summary.json"
    )
    p.add_argument("--duration-sec", type=float, default=0.0)
    p.add_argument("--quiet", action="store_true")
    return p


def main() -> int:
    args = build_arg_parser().parse_args()
    sched = parse_layer_schedule_kind(args.layer_schedule)
    codec_pol = parse_admin_codec_policy(args.codec)
    params = ControllerParams(
        epoch_sec=args.epoch_sec,
        stale_timeout_sec=args.stale_sec,
        hold_sec=args.hold_sec,
        decay_t90_sec=args.decay_t90_sec,
        downward_hyst_pkts=args.downward_hyst_pkts,
        min_early_epoch_gap_sec=args.min_emergency_gap_sec,
        mc_phy_rate_mbps=args.mc_phy_rate_mbps,
    )
    flow = FlowConfig(
        flow_id=args.flow_id,
        block_window_sec=args.block_ms / 1000.0,
        k_pkt=args.k_pkt,
        g_src=args.g_src,
        g_fec=args.g_fec,
        r_max=args.r_max,
        l_max=args.l_max,
        schedule_kind=sched,
        eps_blk=args.eps_blk,
        gamma_quantile=args.gamma,
        enable_option_b_codec_id=True,
        admin_codec_policy=codec_pol,
    )
    adapter = N2PlusAdapter(
        params=params,
        flows=[flow],
        ap_channels=parse_ap_channel_map(args.ap_channels),
        cap_dst_ip=args.cap_dst_ip,
        cap_dst_port=args.cap_dst_port,
        min_emergency_gap_sec=args.min_emergency_gap_sec,
        stats_csv=args.stats_csv,
        summary_json=args.summary_json,
        quiet=args.quiet,
    )
    if not args.quiet:
        print(
            f"[nonsdn_n2plus_adapter] telemetry={args.telemetry_ip}:{args.telemetry_port} "
            f"cap_dst={args.cap_dst_ip}:{args.cap_dst_port} l_max={args.l_max} sched={sched.name}",
            flush=True,
        )
    asyncio.run(
        run_n2plus_client(
            adapter,
            args.telemetry_ip,
            args.telemetry_port,
            duration_sec=args.duration_sec,
        )
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
