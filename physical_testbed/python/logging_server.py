#!/usr/bin/env python3
"""App 5: In-Band Telemetry Collector (UDP :9100 dual parser + TCP :9101 NDJSON push)."""

from __future__ import annotations

import argparse
import asyncio
from collections import deque
import csv
from dataclasses import dataclass, field
import json
from pathlib import Path
import re
import signal
import struct
import sys
import time
from typing import Any, Optional


_CNAME_RE = re.compile(r"ue(\d+)@ap(\d+)")


@dataclass(frozen=True)
class CompactHeartbeat14B:
    byte0: int
    pad: int
    ue_id: int
    ap_id: int
    report_seq: int
    flow_bitmap: int
    rssi_dbm_x100: int

    @property
    def emergency_alert(self) -> bool:
        return (self.byte0 & 0x40) != 0


@dataclass(frozen=True)
class CompactDiagFlowItem:
    flow_id: int
    pre_fec_loss_permille: int
    failed_blocks: int
    observed_blocks: int
    obs_sys_pkts: int
    erased_sys_pkts: int
    max_burst_run: int
    mean_burst_run_x100: int
    min_symbol_surplus_x10: int
    block_erasure_var_x10000: int
    active_codec_id: int
    rx_max_layer_seen: int
    rx_repair_pkts_obs: int
    recovered_blocks: int


@dataclass(frozen=True)
class CompactDiagReport:
    byte0: int
    frag_idx: int
    num_frags: int
    ue_id: int
    ap_id: int
    report_seq: int
    snr_db_x100: int
    rssi_dbm_x100: int
    flow_bitmap_lo16: int
    items: list[CompactDiagFlowItem]

    @property
    def emergency_alert(self) -> bool:
        return (self.byte0 & 0x40) != 0


@dataclass(frozen=True)
class CompoundRtcpXrReport:
    ue_id: int
    ap_id: int
    flow_id: int
    sender_ssrc: int
    source_ssrc: int
    rr_fraction_lost: int
    rr_cum_lost: int
    rr_ext_high_seq: int
    cname: str
    xr_loss_rate: int
    xr_discard_rate: int
    xr_burst_density: int
    xr_gap_density: int
    signal_level_dbm: int
    noise_level_dbm: int


def parse_compact_heartbeat_14b(data: bytes) -> CompactHeartbeat14B:
    if len(data) != 14:
        raise ValueError(f"Expected 14 B heartbeat, got {len(data)} B")
    if (data[0] & 0x8F) != 0x83 or data[1] == 201:
        raise ValueError("Invalid CompactHeartbeat14B header")
    b0, pad, ue_id, ap_id, report_seq, flow_bitmap, rssi_x100 = struct.unpack(
        "!BBHHHih", data
    )
    return CompactHeartbeat14B(
        byte0=b0,
        pad=pad,
        ue_id=ue_id,
        ap_id=ap_id,
        report_seq=report_seq,
        flow_bitmap=flow_bitmap & 0xFFFFFFFF,
        rssi_dbm_x100=rssi_x100,
    )


def parse_compact_diag_report(data: bytes) -> CompactDiagReport:
    if len(data) < 16 or (data[0] & 0x8F) != 0x03:
        raise ValueError("Invalid CompactDiagReport header")
    (
        b0,
        frag_idx,
        num_frags,
        num_flows,
        ue_id,
        ap_id,
        report_seq,
        snr_x100,
        rssi_x100,
        fbmp16,
    ) = struct.unpack("!BBBBHHHhhH", data[:16])
    expected_len = 16 + 24 * num_flows
    if len(data) != expected_len:
        raise ValueError(
            f"CompactDiagReport length mismatch: expected {expected_len}, got {len(data)}"
        )
    items: list[CompactDiagFlowItem] = []
    for i in range(num_flows):
        off = 16 + 24 * i
        fields = struct.unpack("!HHBBHHHHhHBBHH", data[off : off + 24])
        items.append(
            CompactDiagFlowItem(
                flow_id=fields[0],
                pre_fec_loss_permille=fields[1],
                failed_blocks=fields[2],
                observed_blocks=fields[3],
                obs_sys_pkts=fields[4],
                erased_sys_pkts=fields[5],
                max_burst_run=fields[6],
                mean_burst_run_x100=fields[7],
                min_symbol_surplus_x10=fields[8],
                block_erasure_var_x10000=fields[9],
                active_codec_id=fields[10],
                rx_max_layer_seen=fields[11],
                rx_repair_pkts_obs=fields[12],
                recovered_blocks=fields[13],
            )
        )
    return CompactDiagReport(
        byte0=b0,
        frag_idx=frag_idx,
        num_frags=num_frags,
        ue_id=ue_id,
        ap_id=ap_id,
        report_seq=report_seq,
        snr_db_x100=snr_x100,
        rssi_dbm_x100=rssi_x100,
        flow_bitmap_lo16=fbmp16,
        items=items,
    )


def parse_compound_rtcp_xr_96b(data: bytes) -> CompoundRtcpXrReport:
    if len(data) < 96:
        raise ValueError(f"Expected >= 96 B compound RTCP XR, got {len(data)} B")
    if (data[0] & 0xC0) != 0x80 or (data[0] & 0x1F) < 1 or data[1] != 201:
        raise ValueError("Invalid RFC 3550 RR packet 1")
    if struct.unpack("!H", data[2:4])[0] != 7:
        raise ValueError("Unexpected RR length != 7")

    if (data[32] & 0xC0) != 0x80 or (data[32] & 0x1F) < 1 or data[33] != 202:
        raise ValueError("Invalid RFC 3550 SDES packet 2")
    if struct.unpack("!H", data[34:36])[0] != 4 or data[40] != 1 or data[41] > 9:
        raise ValueError("Invalid RFC 3550 SDES CNAME chunk")

    if (data[52] & 0xC0) != 0x80 or data[53] != 207:
        raise ValueError("Invalid RFC 3611 XR packet 3")
    if (
        struct.unpack("!H", data[54:56])[0] != 10
        or data[60] != 7
        or struct.unpack("!H", data[62:64])[0] != 8
    ):
        raise ValueError("Invalid RFC 3611 XR BT=7 block")

    sender_ssrc, source_ssrc = struct.unpack("!II", data[4:12])
    rr_fraction_lost = data[12]
    rr_cum_lost = int.from_bytes(data[13:16], "big")
    rr_ext_high_seq = struct.unpack("!I", data[16:20])[0]

    cname_len = data[41]
    cname = data[42 : 42 + cname_len].decode("ascii", errors="ignore")
    ue_id = sender_ssrc & 0xFFFF
    ap_id = 1
    m = _CNAME_RE.search(cname)
    if m:
        if ue_id == 0:
            ue_id = int(m.group(1))
        ap_id = int(m.group(2))

    xr_source_ssrc = struct.unpack("!I", data[64:68])[0]
    flow_id = (source_ssrc & 0xFFFF) or (xr_source_ssrc & 0xFFFF) or 1
    xr_loss_rate = data[68]
    xr_discard_rate = data[69]
    xr_burst_density = data[70]
    xr_gap_density = data[71]
    sig_dbm, noise_dbm = struct.unpack("!bb", data[80:82])

    return CompoundRtcpXrReport(
        ue_id=ue_id,
        ap_id=ap_id,
        flow_id=flow_id,
        sender_ssrc=sender_ssrc,
        source_ssrc=source_ssrc,
        rr_fraction_lost=rr_fraction_lost,
        rr_cum_lost=rr_cum_lost,
        rr_ext_high_seq=rr_ext_high_seq,
        cname=cname,
        xr_loss_rate=xr_loss_rate,
        xr_discard_rate=xr_discard_rate,
        xr_burst_density=xr_burst_density,
        xr_gap_density=xr_gap_density,
        signal_level_dbm=sig_dbm,
        noise_level_dbm=noise_dbm,
    )


def detect_uplink_feedback_kind(data: bytes) -> str:
    if len(data) < 2:
        return "unknown"
    if (data[0] & 0xC0) == 0x80 and data[1] == 201 and len(data) >= 96:
        return "rfc3611_rtcp_xr"
    if (data[0] & 0x8F) == 0x83 and data[1] != 201 and len(data) == 14:
        return "compact_hb14"
    if (data[0] & 0x8F) == 0x03 and len(data) >= 16:
        if len(data) == 16 + 24 * data[3]:
            return "compact_diag"
    return "unknown"


@dataclass
class UeTelemetryState:
    ue_id: int
    ap_id: int
    flow_id: int
    pre_fec_loss_hat: float = 0.0
    post_fec_fail_hat: float = 0.0
    obs_blocks: int = 0
    failed_blocks: int = 0
    obs_sys_pkts: int = 0
    erased_sys_pkts: int = 0
    block_erasure_var_hat: float = 0.0
    min_symbol_surplus: float = 0.0
    max_burst_run: int = 0
    active_codec_id: int = 0
    rx_max_layer_seen: int = 0
    rssi_dbm: float = -50.0
    snr_db: float = 30.0
    last_seen_sec: float = 0.0
    last_ext_high_seq: int = 0
    has_diag_sample: bool = False
    loss_history: deque[tuple[float, float, int, int]] = field(default_factory=deque)

    def to_snapshot_dict(self, now_sec: float) -> dict[str, Any]:
        return {
            "ue_id": self.ue_id,
            "ap_id": self.ap_id,
            "flow_id": self.flow_id,
            "pre_fec_loss_hat": round(self.pre_fec_loss_hat, 6),
            "post_fec_fail_hat": round(self.post_fec_fail_hat, 6),
            "obs_blocks": self.obs_blocks,
            "failed_blocks": self.failed_blocks,
            "obs_sys_pkts": self.obs_sys_pkts,
            "erased_sys_pkts": self.erased_sys_pkts,
            "block_erasure_var_hat": round(self.block_erasure_var_hat, 6),
            "min_symbol_surplus": round(self.min_symbol_surplus, 3),
            "max_burst_run": self.max_burst_run,
            "active_codec_id": self.active_codec_id,
            "rx_max_layer_seen": self.rx_max_layer_seen,
            "rssi_dbm": round(self.rssi_dbm, 2),
            "snr_db": round(self.snr_db, 2),
            "age_sec": round(max(0.0, now_sec - self.last_seen_sec), 4),
        }


class TelemetryStore:
    """De-biased Soft-State Lease + EWMA + Handover-Isolated UE Telemetry Store."""

    def __init__(
        self,
        win_sec: float = 10.0,
        stale_sec: float = 17.0,
        ewma_alpha: float = 0.35,
        k_target: int = 30,
    ) -> None:
        self.win_sec = float(win_sec)
        self.stale_sec = float(stale_sec)
        self.ewma_alpha = float(ewma_alpha)
        self.k_target = int(k_target)
        self.states: dict[tuple[int, int, int], UeTelemetryState] = {}
        self.ue_flow_ap: dict[tuple[int, int], int] = {}
        self.seq: int = 0
        self.totals: dict[str, int] = {
            "udp_pkts": 0,
            "udp_bytes": 0,
            "hb14_pkts": 0,
            "diag_pkts": 0,
            "rtcp_xr_pkts": 0,
            "unknown_pkts": 0,
            "handovers": 0,
        }

    def _get_or_create_with_handover(
        self, ue_id: int, ap_id: int, flow_id: int
    ) -> UeTelemetryState:
        prev_ap = self.ue_flow_ap.get((ue_id, flow_id))
        if prev_ap is not None and prev_ap != ap_id:
            self.states.pop((ue_id, prev_ap, flow_id), None)
            self.totals["handovers"] += 1
        self.ue_flow_ap[(ue_id, flow_id)] = ap_id
        key = (ue_id, ap_id, flow_id)
        st = self.states.get(key)
        if st is None:
            st = UeTelemetryState(ue_id=ue_id, ap_id=ap_id, flow_id=flow_id)
            self.states[key] = st
        return st

    def _trim_history(self, st: UeTelemetryState, now_sec: float) -> None:
        cutoff = now_sec - self.win_sec
        while st.loss_history and st.loss_history[0][0] < cutoff:
            st.loss_history.popleft()

    def ingest_packet(self, data: bytes, now_sec: Optional[float] = None) -> tuple[str, bool]:
        """Parse UDP payload and update store. Returns (kind, emergency_flag)."""
        t_now = time.monotonic() if now_sec is None else float(now_sec)
        self.totals["udp_pkts"] += 1
        self.totals["udp_bytes"] += len(data)
        kind = detect_uplink_feedback_kind(data)

        if kind == "compact_hb14":
            hb = parse_compact_heartbeat_14b(data)
            self.totals["hb14_pkts"] += 1
            flow_ids = [b + 1 for b in range(32) if (hb.flow_bitmap >> b) & 1]
            if not flow_ids:
                flow_ids = sorted(
                    {
                        k[2]
                        for k in self.states
                        if k[0] == hb.ue_id and k[1] == hb.ap_id
                    }
                ) or [1]
            rssi = hb.rssi_dbm_x100 / 100.0
            for fid in flow_ids:
                st = self._get_or_create_with_handover(hb.ue_id, hb.ap_id, fid)
                st.pre_fec_loss_hat *= 1.0 - self.ewma_alpha
                st.post_fec_fail_hat *= 1.0 - self.ewma_alpha
                st.failed_blocks = 0
                st.erased_sys_pkts = 0
                st.rssi_dbm = rssi
                st.last_seen_sec = t_now
            return kind, hb.emergency_alert

        if kind == "compact_diag":
            rep = parse_compact_diag_report(data)
            self.totals["diag_pkts"] += 1
            emergency = rep.emergency_alert
            rssi = rep.rssi_dbm_x100 / 100.0
            snr = rep.snr_db_x100 / 100.0
            for it in rep.items:
                st = self._get_or_create_with_handover(rep.ue_id, rep.ap_id, it.flow_id)
                l_sample = min(1.0, max(0.0, it.pre_fec_loss_permille / 1000.0))
                if (
                    it.obs_sys_pkts > 0
                    and it.pre_fec_loss_permille == 0
                    and it.erased_sys_pkts > 0
                ):
                    l_sample = min(1.0, it.erased_sys_pkts / float(it.obs_sys_pkts))

                if it.observed_blocks > 0:
                    e_sample = min(1.0, it.failed_blocks / float(it.observed_blocks))
                elif rep.emergency_alert:
                    e_sample = 1.0
                else:
                    e_sample = 0.0

                if not st.has_diag_sample:
                    st.pre_fec_loss_hat = l_sample
                    st.has_diag_sample = True
                else:
                    st.pre_fec_loss_hat = (
                        self.ewma_alpha * l_sample
                        + (1.0 - self.ewma_alpha) * st.pre_fec_loss_hat
                    )

                st.post_fec_fail_hat = e_sample
                st.obs_blocks = it.observed_blocks
                st.failed_blocks = it.failed_blocks
                st.obs_sys_pkts = it.obs_sys_pkts
                st.erased_sys_pkts = it.erased_sys_pkts
                st.max_burst_run = it.max_burst_run
                st.min_symbol_surplus = it.min_symbol_surplus_x10 / 10.0
                st.active_codec_id = it.active_codec_id
                st.rx_max_layer_seen = it.rx_max_layer_seen
                st.rssi_dbm = rssi
                st.snr_db = snr
                st.last_seen_sec = t_now

                st.loss_history.append(
                    (t_now, l_sample, it.obs_sys_pkts, it.observed_blocks)
                )
                self._trim_history(st, t_now)

                if it.block_erasure_var_x10000 > 0:
                    var_sample = it.block_erasure_var_x10000 / 10000.0
                    if st.block_erasure_var_hat <= 0.0:
                        st.block_erasure_var_hat = var_sample
                    else:
                        st.block_erasure_var_hat = (
                            self.ewma_alpha * var_sample
                            + (1.0 - self.ewma_alpha) * st.block_erasure_var_hat
                        )
                elif len(st.loss_history) >= 2:
                    losses = [x[1] for x in st.loss_history]
                    mean_l = sum(losses) / len(losses)
                    var_l = sum((x - mean_l) ** 2 for x in losses) / len(losses)
                    k_vals = [
                        x[2] / float(x[3])
                        for x in st.loss_history
                        if x[2] > 0 and x[3] > 0
                    ]
                    k_hat = (sum(k_vals) / len(k_vals)) if k_vals else 1.0
                    st.block_erasure_var_hat = max(0.0, var_l * k_hat * k_hat)

                if it.failed_blocks > 0:
                    emergency = True
            return kind, emergency

        if kind == "rfc3611_rtcp_xr":
            xr = parse_compound_rtcp_xr_96b(data)
            self.totals["rtcp_xr_pkts"] += 1
            st = self._get_or_create_with_handover(xr.ue_id, xr.ap_id, xr.flow_id)

            l_sample = xr.xr_loss_rate / 256.0
            if xr.xr_loss_rate == 0 and xr.rr_fraction_lost > 0:
                l_sample = xr.rr_fraction_lost / 256.0
            l_sample = min(1.0, max(0.0, l_sample))
            e_sample = min(1.0, max(0.0, xr.xr_discard_rate / 256.0))

            if not st.has_diag_sample:
                st.pre_fec_loss_hat = l_sample
                st.has_diag_sample = True
            else:
                st.pre_fec_loss_hat = (
                    self.ewma_alpha * l_sample
                    + (1.0 - self.ewma_alpha) * st.pre_fec_loss_hat
                )
            st.post_fec_fail_hat = e_sample

            delta_seq = (
                max(0, xr.rr_ext_high_seq - st.last_ext_high_seq)
                if xr.rr_ext_high_seq >= st.last_ext_high_seq
                else xr.rr_ext_high_seq
            )
            st.last_ext_high_seq = xr.rr_ext_high_seq
            st.erased_sys_pkts = xr.rr_cum_lost
            st.obs_sys_pkts = max(delta_seq, xr.rr_cum_lost)
            st.max_burst_run = max(1, round(xr.xr_burst_density / 16.0))
            rssi = float(xr.signal_level_dbm) if xr.signal_level_dbm != 127 else -52.0
            noise = float(xr.noise_level_dbm) if xr.noise_level_dbm != 127 else -92.0
            st.rssi_dbm = rssi
            st.snr_db = rssi - noise
            st.last_seen_sec = t_now
            return kind, (xr.xr_discard_rate > 0)

        self.totals["unknown_pkts"] += 1
        return "unknown", False

    def evict_stale(self, now_sec: float) -> int:
        stale_keys = [
            key
            for key, st in self.states.items()
            if (now_sec - st.last_seen_sec) > self.stale_sec
        ]
        for key in stale_keys:
            self.states.pop(key, None)
            if self.ue_flow_ap.get((key[0], key[2])) == key[1]:
                self.ue_flow_ap.pop((key[0], key[2]), None)
        return len(stale_keys)

    def build_snapshot(
        self,
        now_sec: Optional[float] = None,
        trigger: str = "periodic",
        wall_timestamp_sec: Optional[float] = None,
    ) -> dict[str, Any]:
        t_now = time.monotonic() if now_sec is None else float(now_sec)
        wall_ts = time.time() if wall_timestamp_sec is None else float(wall_timestamp_sec)
        self.evict_stale(t_now)
        self.seq += 1

        active_ues = sorted({st.ue_id for st in self.states.values()})
        active_ue_count = len(active_ues)
        if self.k_target > 0 and active_ue_count > 0:
            pi_fb = min(1.0, float(self.k_target) / float(active_ue_count))
        else:
            pi_fb = 1.0

        selected_ues: Optional[set[int]] = None
        if self.k_target > 0 and active_ue_count > self.k_target:
            start = (self.seq - 1) % active_ue_count
            chosen = [
                active_ues[(start + offset) % active_ue_count]
                for offset in range(self.k_target)
            ]
            selected_ues = set(chosen)

        records = [
            st.to_snapshot_dict(t_now)
            for key, st in sorted(self.states.items())
            if selected_ues is None or st.ue_id in selected_ues
        ]

        return {
            "seq": self.seq,
            "timestamp_sec": round(wall_ts, 6),
            "monotonic_sec": round(t_now, 6),
            "trigger": trigger,
            "k_target": self.k_target,
            "active_ue_count": active_ue_count,
            "pi_fb": round(pi_fb, 6),
            "records": records,
            "totals": {
                "udp_pkts": self.totals["udp_pkts"],
                "udp_bytes": self.totals["udp_bytes"],
                "hb14_pkts": self.totals["hb14_pkts"],
                "diag_pkts": self.totals["diag_pkts"],
                "rtcp_xr_pkts": self.totals["rtcp_xr_pkts"],
            },
        }


class _UdpTelemetryProtocol(asyncio.DatagramProtocol):
    def __init__(self, server: TelemetryServer) -> None:
        self._server = server

    def datagram_received(self, data: bytes, addr: tuple[str, int]) -> None:
        self._server.handle_udp_datagram(data)


class TelemetryServer:
    """Asyncio UDP :9100 receiver + TCP :9101 NDJSON streamer."""

    def __init__(
        self,
        listen_ip: str = "0.0.0.0",
        udp_port: int = 9100,
        tcp_ip: str = "0.0.0.0",
        tcp_port: int = 9101,
        epoch_sec: float = 1.0,
        min_emergency_gap_sec: float = 0.5,
        win_sec: float = 10.0,
        stale_sec: float = 17.0,
        ewma_alpha: float = 0.35,
        k_target: int = 30,
        stats_csv: str = "/dev/shm/sdn_fec_testbed/telemetry_server.csv",
        summary_json: str = "/dev/shm/sdn_fec_testbed/telemetry_summary.json",
        quiet: bool = False,
    ) -> None:
        self.listen_ip = listen_ip
        self.udp_port = int(udp_port)
        self.tcp_ip = tcp_ip
        self.tcp_port = int(tcp_port)
        self.epoch_sec = float(epoch_sec)
        self.min_emergency_gap_sec = float(min_emergency_gap_sec)
        self.stats_csv = stats_csv
        self.summary_json = summary_json
        self.quiet = quiet

        self.store = TelemetryStore(
            win_sec=win_sec,
            stale_sec=stale_sec,
            ewma_alpha=ewma_alpha,
            k_target=k_target,
        )
        self._clients: set[asyncio.StreamWriter] = set()
        self._udp_transport: Optional[asyncio.DatagramTransport] = None
        self._tcp_server: Optional[asyncio.AbstractServer] = None
        self._last_emergency_push_sec: float = 0.0
        self._last_snapshot: Optional[dict[str, Any]] = None
        self._csv_file: Any = None
        self._csv_writer: Any = None
        self._emergency_pushes: int = 0
        self._periodic_pushes: int = 0
        self._stop_event = asyncio.Event()

    @property
    def bound_udp_port(self) -> int:
        if self._udp_transport is None:
            return self.udp_port
        sock = self._udp_transport.get_extra_info("socket")
        return int(sock.getsockname()[1]) if sock is not None else self.udp_port

    @property
    def bound_tcp_port(self) -> int:
        if self._tcp_server is None or not self._tcp_server.sockets:
            return self.tcp_port
        return int(self._tcp_server.sockets[0].getsockname()[1])

    async def start(self) -> None:
        loop = asyncio.get_running_loop()
        if self.stats_csv and self.stats_csv.lower() != "none":
            csv_p = Path(self.stats_csv)
            csv_p.parent.mkdir(parents=True, exist_ok=True)
            self._csv_file = csv_p.open("w", encoding="utf-8", newline="")
            self._csv_writer = csv.writer(self._csv_file)
            self._csv_writer.writerow(
                [
                    "seq",
                    "timestamp_sec",
                    "trigger",
                    "active_ue_count",
                    "pi_fb",
                    "records_count",
                    "udp_pkts",
                    "udp_bytes",
                    "hb14_pkts",
                    "diag_pkts",
                    "rtcp_xr_pkts",
                ]
            )
            self._csv_file.flush()

        self._udp_transport, _ = await loop.create_datagram_endpoint(
            lambda: _UdpTelemetryProtocol(self),
            local_addr=(self.listen_ip, self.udp_port),
        )
        self._tcp_server = await asyncio.start_server(
            self._handle_tcp_client, self.tcp_ip, self.tcp_port
        )

    async def stop(self) -> None:
        self._stop_event.set()
        for writer in list(self._clients):
            try:
                writer.close()
                await writer.wait_closed()
            except Exception:
                pass
        self._clients.clear()
        if self._tcp_server is not None:
            self._tcp_server.close()
            await self._tcp_server.wait_closed()
            self._tcp_server = None
        if self._udp_transport is not None:
            self._udp_transport.close()
            self._udp_transport = None
        if self._csv_file is not None:
            self._csv_file.flush()
            self._csv_file.close()
            self._csv_file = None
        self.write_summary_json()

    def write_summary_json(self) -> None:
        if not self.summary_json or self.summary_json.lower() == "none":
            return
        p = Path(self.summary_json)
        p.parent.mkdir(parents=True, exist_ok=True)
        summary = {
            "snapshots_emitted": self.store.seq,
            "periodic_pushes": self._periodic_pushes,
            "emergency_pushes": self._emergency_pushes,
            "active_records_end": len(self.store.states),
            "totals": dict(self.store.totals),
        }
        p.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    def handle_udp_datagram(self, data: bytes) -> None:
        now_sec = time.monotonic()
        _, emergency = self.store.ingest_packet(data, now_sec=now_sec)
        if emergency and (
            now_sec - self._last_emergency_push_sec >= self.min_emergency_gap_sec
        ):
            self._last_emergency_push_sec = now_sec
            self.push_snapshot(trigger="emergency", now_sec=now_sec)

    def push_snapshot(
        self, trigger: str = "periodic", now_sec: Optional[float] = None
    ) -> dict[str, Any]:
        snap = self.store.build_snapshot(now_sec=now_sec, trigger=trigger)
        self._last_snapshot = snap
        if trigger == "emergency":
            self._emergency_pushes += 1
        else:
            self._periodic_pushes += 1

        if self._csv_writer is not None:
            t = snap["totals"]
            self._csv_writer.writerow(
                [
                    snap["seq"],
                    snap["timestamp_sec"],
                    trigger,
                    snap["active_ue_count"],
                    snap["pi_fb"],
                    len(snap["records"]),
                    t["udp_pkts"],
                    t["udp_bytes"],
                    t["hb14_pkts"],
                    t["diag_pkts"],
                    t["rtcp_xr_pkts"],
                ]
            )
            self._csv_file.flush()

        line = (json.dumps(snap, separators=(",", ":")) + "\n").encode("utf-8")
        dead: list[asyncio.StreamWriter] = []
        for writer in self._clients:
            if writer.is_closing():
                dead.append(writer)
                continue
            try:
                writer.write(line)
            except Exception:
                dead.append(writer)
        for writer in dead:
            self._clients.discard(writer)
        return snap

    async def _handle_tcp_client(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
    ) -> None:
        self._clients.add(writer)
        try:
            if self._last_snapshot is not None:
                line = (
                    json.dumps(self._last_snapshot, separators=(",", ":")) + "\n"
                ).encode("utf-8")
                writer.write(line)
                await writer.drain()
            while not self._stop_event.is_set():
                chunk = await reader.read(1024)
                if not chunk:
                    break
        except (asyncio.CancelledError, ConnectionError):
            pass
        finally:
            self._clients.discard(writer)
            try:
                writer.close()
            except Exception:
                pass

    async def run(self, duration_sec: float = 0.0) -> None:
        await self.start()
        t_start = time.monotonic()
        try:
            while not self._stop_event.is_set():
                try:
                    await asyncio.wait_for(
                        self._stop_event.wait(), timeout=max(0.05, self.epoch_sec)
                    )
                    break
                except asyncio.TimeoutError:
                    pass
                now = time.monotonic()
                self.push_snapshot(trigger="periodic", now_sec=now)
                if duration_sec > 0.0 and (now - t_start) >= duration_sec:
                    break
        finally:
            await self.stop()


def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="App 5: In-Band Telemetry Collector")
    p.add_argument("--listen-ip", default="0.0.0.0")
    p.add_argument("--udp-port", type=int, default=9100)
    p.add_argument("--tcp-ip", default="0.0.0.0")
    p.add_argument("--tcp-port", type=int, default=9101)
    p.add_argument("--epoch-sec", type=float, default=1.0)
    p.add_argument("--min-emergency-gap-sec", type=float, default=0.5)
    p.add_argument("--win-sec", type=float, default=10.0)
    p.add_argument("--stale-sec", type=float, default=17.0)
    p.add_argument("--ewma-alpha", type=float, default=0.35)
    p.add_argument("--k-target", type=int, default=30)
    p.add_argument(
        "--stats-csv", default="/dev/shm/sdn_fec_testbed/telemetry_server.csv"
    )
    p.add_argument(
        "--summary-json", default="/dev/shm/sdn_fec_testbed/telemetry_summary.json"
    )
    p.add_argument("--duration-sec", type=float, default=0.0)
    p.add_argument("--quiet", action="store_true")
    return p


async def _main_async(args: argparse.Namespace) -> int:
    srv = TelemetryServer(
        listen_ip=args.listen_ip,
        udp_port=args.udp_port,
        tcp_ip=args.tcp_ip,
        tcp_port=args.tcp_port,
        epoch_sec=args.epoch_sec,
        min_emergency_gap_sec=args.min_emergency_gap_sec,
        win_sec=args.win_sec,
        stale_sec=args.stale_sec,
        ewma_alpha=args.ewma_alpha,
        k_target=args.k_target,
        stats_csv=args.stats_csv,
        summary_json=args.summary_json,
        quiet=args.quiet,
    )
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, srv._stop_event.set)
        except NotImplementedError:
            pass
    if not args.quiet:
        print(
            f"[logging_server] UDP={args.listen_ip}:{args.udp_port} "
            f"TCP={args.tcp_ip}:{args.tcp_port} k_target={args.k_target}",
            flush=True,
        )
    await srv.run(duration_sec=args.duration_sec)
    return 0


def main() -> int:
    args = build_arg_parser().parse_args()
    return asyncio.run(_main_async(args))


if __name__ == "__main__":
    sys.exit(main())
