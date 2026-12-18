"""Mandatory Phase 3 control, telemetry, os-ken SDN, and Exp H1-H3 test suite."""

from __future__ import annotations

import asyncio
import importlib.util
import json
import math
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time
import uuid

from os_ken.controller import ofp_event
from os_ken.ofproto import ofproto_v1_3, ofproto_v1_3_parser
from os_ken.topology.switches import LLDPPacket
import pytest

from b210_awgn_client import (
    B210AwgnClient,
    B210AwgnError,
    build_arg_parser as b210_build_arg_parser,
)
from logging_server import TelemetryServer
from mininet_fabric import (
    build_ap_air_qdisc_commands,
    build_ovs_bridge_commands,
)
from nonsdn_n2plus_adapter import N2PlusAdapter, unpack_northbound_cap_8b
from sdn_fec_controller import SdnFecController
from topology_config import (
    ApZoneSpec,
    VirtualUeSpec,
    make_preset_topology,
)
from v3_control_bridge import (
    ApSubscription,
    ControllerParams,
    DomainAirtime,
    FlowConfig,
    LayerScheduleKind,
    RuleCompressionMode,
    UeRecord,
    V3ControlCore,
    build_cumulative_caps,
    compile_aligned_cidr_prefixes,
    fec_block_fail_sym,
    harrell_davis_quantile,
    make_aligned_ipv4_base,
    make_layer_sizes,
    min_repair_exact,
    wilks_order_index,
)


TESTBED_ROOT = Path(__file__).resolve().parents[2]
REPO_ROOT = TESTBED_ROOT.parent
SHM_BASE = Path("/dev/shm/sdn_fec_testbed/pytest_phase3")


def _make_shm_workdir(name: str) -> Path:
    path = SHM_BASE / f"{name}_{uuid.uuid4().hex[:8]}"
    path.mkdir(parents=True, exist_ok=True)
    return path


def _load_locked_model_module():
    model_path = REPO_ROOT / "mathematical_model_v3" / "verify_model_v3.py"
    spec = importlib.util.spec_from_file_location("verify_model_v3_ro", str(model_path))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _pack_hb14(ue_id: int, ap_id: int, seq: int, flow_bitmap: int = 1, alert: bool = False) -> bytes:
    b0 = 0x83 | (0x40 if alert else 0x00)
    return struct.pack("!BBHHHih", b0, 0, ue_id, ap_id, seq, flow_bitmap, -5400)


def _pack_diag40(
    ue_id: int,
    ap_id: int,
    seq: int,
    flow_id: int,
    loss_permille: int,
    failed_blocks: int,
    obs_blocks: int,
    obs_sys: int,
    erased_sys: int,
    max_burst: int = 3,
    surplus_x10: int = 20,
    var_x10000: int = 5000,
    alert: bool = False,
) -> bytes:
    b0 = 0x03 | (0x40 if alert else 0x00)
    base16 = struct.pack("!BBBBHHHhhH", b0, 0, 1, 1, ue_id, ap_id, seq, 2500, -5600, 1)
    item24 = struct.pack(
        "!HHBBHHHHhHBBHH",
        flow_id,
        loss_permille,
        failed_blocks,
        obs_blocks,
        obs_sys,
        erased_sys,
        max_burst,
        200,
        surplus_x10,
        var_x10000,
        0,
        2,
        20,
        obs_blocks - failed_blocks,
    )
    return base16 + item24


def _pack_rtcp_xr_96b(
    ue_id: int, ap_id: int, flow_id: int, loss_rate_u8: int, discard_rate_u8: int
) -> bytes:
    sender_ssrc = 0x53450000 | ue_id
    source_ssrc = 0x53440000 | flow_id
    rr = struct.pack(
        "!BBHII B3s IIII",
        0x81,
        201,
        7,
        sender_ssrc,
        source_ssrc,
        loss_rate_u8,
        b"\x00\x00\x12",
        400,
        100,
        0,
        0,
    )
    cname = f"ue{ue_id}@ap{ap_id}".encode("ascii")[:9]
    sdes = (
        struct.pack("!BBHI", 0x81, 202, 4, sender_ssrc)
        + struct.pack("!BB", 1, len(cname))
        + cname
        + b"\x00" * (10 - len(cname))
    )
    xr_hdr = struct.pack("!BBHI", 0x80, 207, 10, sender_ssrc)
    bt7 = struct.pack(
        "!BBHI BBBB HHHH bb BBBBBBBB HHH",
        7,
        0,
        8,
        source_ssrc,
        loss_rate_u8,
        discard_rate_u8,
        64,
        12,
        20,
        180,
        0,
        0,
        -53,
        -92,
        127,
        127,
        127,
        127,
        127,
        127,
        0,
        0,
        0,
        0,
        0,
    )
    return rr + sdes + xr_hdr + bt7


# ============================================================================
# Test 1: C++17 v3_control_core ctypes parity with locked verify_model_v3.py
# ============================================================================
def test_v3_control_core_ctypes_parity_with_locked_model() -> None:
    model = _load_locked_model_module()

    # 1. Layer sizes & cumulative caps (64, 8, LOG)
    sizes = make_layer_sizes(64, 8, LayerScheduleKind.LOG)
    caps = build_cumulative_caps(64, 8, LayerScheduleKind.LOG)
    assert sum(sizes) == 64
    assert len(sizes) == 8
    assert all(sizes[i] <= sizes[i + 1] for i in range(len(sizes) - 1))
    assert caps[0] == 0 and caps[-1] == 64

    # 2. Aligned CIDR prefix compilation parity + popcount exactness
    base = make_aligned_ipv4_base(1)
    for l_max in (8, 16, 64):
        for kappa in range(1, l_max + 1):
            c_rules = compile_aligned_cidr_prefixes(base, kappa, l_max, 32)
            py_rules = model.compile_wbit_aligned_prefixes(base, kappa, l_max, 32)
            assert [(r.val, r.mask, r.prefix_len) for r in c_rules] == py_rules
            assert len(c_rules) == kappa.bit_count()

    # 3. AL-FEC kernel & min_repair_exact parity (<= 1e-12)
    fl = FlowConfig(flow_id=1, k_pkt=35, g_src=7, g_fec=7, eps_blk=1e-3, r_max=64, l_max=8)
    for l_val in (0.01, 0.10, 0.18):
        for r_val in (4, 12, 24):
            c_fail = fec_block_fail_sym(r_val, l_val, fl.k_pkt, fl.g_src, fl.kappa_fec, fl.beta_fec)
            py_fail = model.block_fail_symmetric(r_val, l_val, fl.k_pkt, fl.g_src, fl.kappa_fec, fl.beta_fec)
            assert abs(c_fail - py_fail) <= 1e-12
        c_min = min_repair_exact(l_val, l_val, fl)
        py_min = model.min_repair_exact_sym(fl.k_pkt, fl.g_src, l_val, fl.eps_blk, fl.r_max, fl.kappa_fec, fl.beta_fec)
        assert c_min == py_min

    # 4. Q1 Wilks & Harrell-Davis checks (full-cohort ceil((n+1)*gamma) and subsampled Wilks)
    assert wilks_order_index(45, 0.90, 1.0, 0.05) == math.ceil((45 + 1) * 0.90)  # 42
    k_w_sub = wilks_order_index(45, 0.90, 0.5, 0.05)
    assert k_w_sub >= math.ceil(45 * 0.90)
    cdf_prev = sum(math.comb(45, s) * (0.90 ** s) * (0.10 ** (45 - s)) for s in range(k_w_sub - 1))
    cdf_cur = sum(math.comb(45, s) * (0.90 ** s) * (0.10 ** (45 - s)) for s in range(k_w_sub))
    assert cdf_prev < 0.95 <= cdf_cur
    hd_q = harrell_davis_quantile([0.01, 0.02, 0.03, 0.05, 0.10, 0.15, 0.22], 0.90)
    assert 0.10 <= hd_q <= 0.22

    # 5. Guarded Conformal step-up + step-down & Policy CG-QC SDN vs N2+ envelope
    params = ControllerParams(hold_sec=2.0, decay_t90_sec=4.0, downward_hyst_pkts=2)
    subs = [
        ApSubscription(flow_id=1, ap_id=1, channel_id=56, subscribed=True),
        ApSubscription(flow_id=1, ap_id=2, channel_id=149, subscribed=True),
    ]
    sdn_core = V3ControlCore(params=params, flows=[fl], nonsdn_n2plus_mode=False)
    n2p_core = V3ControlCore(params=params, flows=[fl], nonsdn_n2plus_mode=True)
    try:
        sdn_core.set_subscriptions(subs)
        n2p_core.set_subscriptions(subs)

        recs = [
            UeRecord(
                ue_id=1, ap_id=1, flow_id=1, channel_id=56,
                pre_fec_loss_hat=0.01, post_fec_fail_hat=0.0,
                obs_blocks=10, failed_blocks=0, obs_sys_pkts=350, erased_sys_pkts=4,
                min_symbol_surplus=10.0, last_report_sec=10.0,
            ),
            UeRecord(
                ue_id=2, ap_id=2, flow_id=1, channel_id=149,
                pre_fec_loss_hat=0.18, post_fec_fail_hat=0.25,
                obs_blocks=8, failed_blocks=2, obs_sys_pkts=280, erased_sys_pkts=50,
                block_erasure_var_hat=18.0, min_symbol_surplus=-4.0, last_report_sec=10.0,
            ),
        ]
        doms = [DomainAirtime(channel_id=56), DomainAirtime(channel_id=149)]

        sdn_pairs, sdn_caps = sdn_core.step_epoch(10.0, recs, doms, nonsdn_n2plus_mode=False)
        n2p_pairs, n2p_caps = n2p_core.step_epoch(10.0, recs, doms, nonsdn_n2plus_mode=True)

        sdn_by_ap = {p.ap_id: p for p in sdn_pairs}
        n2p_by_ap = {p.ap_id: p for p in n2p_pairs}
        # SDN provides strict spatial asymmetry while N2+ floods max(AP1, AP2) to AP1
        assert sdn_by_ap[1].selected_layer < sdn_by_ap[2].selected_layer
        assert n2p_by_ap[1].selected_layer == n2p_by_ap[2].selected_layer
        assert n2p_by_ap[1].selected_layer == sdn_by_ap[2].selected_layer
        assert sdn_by_ap[2].delta_r > 0.0
        assert n2p_caps[0].tx_cap_layers == sdn_by_ap[2].selected_layer

        # Step-down check after clean recovery past hold_sec=2.0
        dr_peak = sdn_by_ap[2].delta_r
        for t_s in (11.0, 12.5, 14.0):
            clean_recs = [
                UeRecord(
                    ue_id=1, ap_id=1, flow_id=1, channel_id=56,
                    pre_fec_loss_hat=0.01, post_fec_fail_hat=0.0,
                    obs_blocks=10, failed_blocks=0, obs_sys_pkts=350, erased_sys_pkts=3,
                    min_symbol_surplus=15.0, last_report_sec=t_s,
                ),
                UeRecord(
                    ue_id=2, ap_id=2, flow_id=1, channel_id=149,
                    pre_fec_loss_hat=0.02, post_fec_fail_hat=0.0,
                    obs_blocks=10, failed_blocks=0, obs_sys_pkts=350, erased_sys_pkts=7,
                    min_symbol_surplus=15.0, last_report_sec=t_s,
                ),
            ]
            sdn_pairs, _ = sdn_core.step_epoch(t_s, clean_recs, doms, nonsdn_n2plus_mode=False)
        sdn_after = {p.ap_id: p for p in sdn_pairs}
        assert sdn_after[2].delta_r < dr_peak
    finally:
        sdn_core.close()
        n2p_core.close()


# ============================================================================
# Test 2: App 5 TelemetryServer dual UDP :9100 parser, handover, k_target, lease
# ============================================================================
def test_logging_server_dual_udp_and_handover_lease() -> None:
    async def _run() -> None:
        srv = TelemetryServer(
            listen_ip="127.0.0.1",
            udp_port=0,
            tcp_ip="127.0.0.1",
            tcp_port=0,
            epoch_sec=0.3,
            min_emergency_gap_sec=0.1,
            stale_sec=1.5,
            k_target=2,
            stats_csv="none",
            summary_json="none",
            quiet=True,
        )
        await srv.start()
        try:
            reader, writer = await asyncio.open_connection("127.0.0.1", srv.bound_tcp_port)
            udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            try:
                addr = ("127.0.0.1", srv.bound_udp_port)
                # 1. 14 B Heartbeat (UE1 on AP1)
                udp.sendto(_pack_hb14(ue_id=1, ap_id=1, seq=1), addr)
                # 2. 96 B RFC 3611 RTCP XR (UE2 on AP1, ~18% loss)
                udp.sendto(_pack_rtcp_xr_96b(ue_id=2, ap_id=1, flow_id=1, loss_rate_u8=46, discard_rate_u8=0), addr)
                # 3. 40 B Compact Diag with emergency_alert=True (UE3 on AP2) -> immediate push
                udp.sendto(_pack_diag40(ue_id=3, ap_id=2, seq=1, flow_id=1, loss_permille=180, failed_blocks=1, obs_blocks=5, obs_sys=180, erased_sys=32, alert=True), addr)

                line = await asyncio.wait_for(reader.readline(), timeout=2.0)
                snap = json.loads(line.decode("utf-8"))
                assert snap["trigger"] == "emergency"
                assert snap["active_ue_count"] == 3
                assert snap["pi_fb"] == pytest.approx(2.0 / 3.0, rel=1e-4)
                assert len(snap["records"]) == 2  # O(1) cohort cap k_target=2

                # Check handover isolation (UE3 moves AP2 -> AP1)
                srv.store.ingest_packet(_pack_hb14(ue_id=3, ap_id=1, seq=2), now_sec=10.0)
                assert srv.store.totals["handovers"] == 1
                assert (3, 2, 1) not in srv.store.states
                assert (3, 1, 1) in srv.store.states

                # Check stale lease eviction after stale_sec=1.5
                evicted = srv.store.evict_stale(now_sec=12.0)
                assert evicted >= 1
                assert (3, 1, 1) not in srv.store.states
            finally:
                udp.close()
                writer.close()
        finally:
            await srv.stop()

    asyncio.run(_run())


# ============================================================================
# Test 3: Non-SDN N2+ live closed-loop cap over 127.0.0.1
# ============================================================================
def test_nonsdn_n2plus_live_closed_loop_cap() -> None:
    async def _run() -> None:
        srv = TelemetryServer(
            listen_ip="127.0.0.1",
            udp_port=0,
            tcp_ip="127.0.0.1",
            tcp_port=0,
            epoch_sec=0.15,
            min_emergency_gap_sec=0.05,
            stats_csv="none",
            summary_json="none",
            quiet=True,
        )
        await srv.start()

        cap_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        cap_sock.bind(("127.0.0.1", 0))
        cap_sock.setblocking(False)
        cap_port = cap_sock.getsockname()[1]

        adapter = N2PlusAdapter(
            params=ControllerParams(hold_sec=0.2, decay_t90_sec=0.5, min_early_epoch_gap_sec=0.05),
            flows=[FlowConfig(flow_id=1, k_pkt=35, g_src=1, g_fec=1, r_max=64, l_max=8)],
            ap_channels={1: 56, 2: 149},
            cap_dst_ip="127.0.0.1",
            cap_dst_port=cap_port,
            min_emergency_gap_sec=0.05,
            stats_csv="none",
            summary_json="none",
            quiet=True,
        )
        adapter.open_outputs()
        try:
            reader, writer = await asyncio.open_connection("127.0.0.1", srv.bound_tcp_port)
            udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            try:
                t_addr = ("127.0.0.1", srv.bound_udp_port)
                # AP1 clean (1%), AP2 noisy (18% with failed block)
                udp.sendto(_pack_diag40(1, 1, 1, 1, 10, 0, 10, 350, 4), t_addr)
                udp.sendto(_pack_diag40(2, 2, 1, 1, 180, 2, 10, 350, 63, surplus_x10=-30, alert=True), t_addr)

                raw = await asyncio.wait_for(reader.readline(), timeout=2.0)
                snap = json.loads(raw.decode("utf-8"))
                pairs, caps, pkts = adapter.process_snapshot(snap, send_udp=True)
                assert len(caps) == 1
                assert len(pkts) == 1
                magic, fid, cap_high, _ = unpack_northbound_cap_8b(pkts[0])
                assert magic == 0x4E42 and fid == 1
                # N2+ floods max AP2 layer to all APs
                assert len({p.selected_layer for p in pairs}) == 1
                assert cap_high == max(p.selected_layer for p in pairs)
                assert cap_high >= 4

                # Verify UDP packet actually arrived at cap_sock
                got_pkt, _ = cap_sock.recvfrom(128)
                assert got_pkt == pkts[0]

                # Verify step-down when both APs become clean past hold_sec
                t0 = float(snap["monotonic_sec"])
                for step in range(1, 8):
                    clean_snap = {
                        "seq": step + 10,
                        "monotonic_sec": t0 + step * 0.3,
                        "trigger": "periodic",
                        "pi_fb": 1.0,
                        "active_ue_count": 2,
                        "records": [
                            {"ue_id": 1, "ap_id": 1, "flow_id": 1, "pre_fec_loss_hat": 0.005, "post_fec_fail_hat": 0.0, "obs_blocks": 10, "failed_blocks": 0, "obs_sys_pkts": 350, "erased_sys_pkts": 2, "min_symbol_surplus": 20.0, "age_sec": 0.05},
                            {"ue_id": 2, "ap_id": 2, "flow_id": 1, "pre_fec_loss_hat": 0.005, "post_fec_fail_hat": 0.0, "obs_blocks": 10, "failed_blocks": 0, "obs_sys_pkts": 350, "erased_sys_pkts": 2, "min_symbol_surplus": 20.0, "age_sec": 0.05},
                        ],
                    }
                    _, caps2, _ = adapter.process_snapshot(clean_snap, send_udp=True)
                assert caps2[0].tx_cap_layers < cap_high
            finally:
                udp.close()
                writer.close()
        finally:
            adapter.close()
            cap_sock.close()
            await srv.stop()

    asyncio.run(_run())


# ============================================================================
# Test 4: Pure os-ken OpenFlow 1.3 SDN Controller Pipeline, Pruning & MBB
# ============================================================================
class _MockDatapath:
    def __init__(self, dpid: int) -> None:
        self.id = dpid
        self.ofproto = ofproto_v1_3
        self.ofproto_parser = ofproto_v1_3_parser
        self._xid = 1
        self.sent: list[object] = []

    def set_xid(self, msg: object) -> int:
        msg.set_xid(self._xid)  # type: ignore[attr-defined]
        self._xid += 1
        return int(msg.xid)  # type: ignore[attr-defined]

    def send_msg(self, msg: object) -> None:
        self.sent.append(msg)


def _make_ev(msg: object):
    class _Ev:
        pass
    ev = _Ev()
    ev.msg = msg
    return ev


def test_osken_sdn_controller_pipeline_tree_pruning_and_mbb() -> None:
    cap_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    cap_sock.bind(("127.0.0.1", 0))
    cap_sock.setblocking(False)
    cap_port = cap_sock.getsockname()[1]

    try:
        for mode in (0, 1):
            ctrl_dir = _make_shm_workdir(f"sdn_mode{mode}")
            sum_json_path = ctrl_dir / "sdn_controller_summary.json"
            ctrl = SdnFecController(
                runtime_config={
                    "sdn_mode": mode,
                    "enable_background_threads": False,
                    "stats_csv": "none",
                    "summary_json": str(sum_json_path),
                    "ingress_dpid": 1,
                    "ingress_port": 1,
                    "canonical_src_ips": {"1": "10.1.0.10"},
                    "ap_attachments": {"1": [2, 2], "2": [3, 2]},
                    "ap_channels": {"1": 56, "2": 149},
                    "northbound_targets": {"1": f"127.0.0.1:{cap_port}"} if mode == 1 else {},
                    "k_pkt": 35,
                    "r_max": 64,
                    "l_max": 8,
                    "layer_schedule": "log",
                    "comp_mode": "aligned_cidr",
                    "quiet": True,
                }
            )
            try:
                dps = {i: _MockDatapath(i) for i in (1, 2, 3)}
                for dpid, dp in dps.items():
                    init_rules = ctrl.build_initial_rules(dp)
                    prios = [r.priority for r in init_rules]
                    assert prios == [50000, 45000, 10, 0]
                    # Verify prio=10 multicast safety guard drops (empty instructions)
                    assert init_rules[2].instructions == []

                    feat_msg = type("_Feat", (), {"datapath": dp})()
                    ctrl.switch_features_handler(_make_ev(feat_msg))

                # Inject LLDP adjacency: s1(p2)<->s2(p1) and s1(p3)<->s3(p1)
                ctrl.handle_lldp_packet(2, 1, LLDPPacket.lldp_packet(1, 2, "02:00:00:00:01:02", 120))
                ctrl.handle_lldp_packet(1, 2, LLDPPacket.lldp_packet(2, 1, "02:00:00:00:02:01", 120))
                ctrl.handle_lldp_packet(3, 1, LLDPPacket.lldp_packet(1, 3, "02:00:00:00:01:03", 120))
                ctrl.handle_lldp_packet(1, 3, LLDPPacket.lldp_packet(3, 1, "02:00:00:00:03:01", 120))

                # IGMPv2 Joins on AP1 (dp2, p2) & AP2 (dp3, p2)
                assert ctrl.handle_igmp_packet(2, 2, "10.1.0.101", 0x16, "239.192.1.1", now_sec=1.0)
                assert ctrl.handle_igmp_packet(3, 2, "10.1.0.103", 0x16, "239.192.1.1", now_sec=1.0)

                for dp in dps.values():
                    dp.sent.clear()

                # Asymmetric telemetry: AP1=1%, AP2=18%
                recs = [
                    UeRecord(ue_id=1, ap_id=1, flow_id=1, channel_id=56, pre_fec_loss_hat=0.01, post_fec_fail_hat=0.0, obs_blocks=10, failed_blocks=0, obs_sys_pkts=350, erased_sys_pkts=4, min_symbol_surplus=10.0, last_report_sec=2.0),
                    UeRecord(ue_id=2, ap_id=2, flow_id=1, channel_id=149, pre_fec_loss_hat=0.18, post_fec_fail_hat=0.2, obs_blocks=10, failed_blocks=2, obs_sys_pkts=350, erased_sys_pkts=63, block_erasure_var_hat=15.0, min_symbol_surplus=-3.0, last_report_sec=2.0),
                ]
                pairs, caps, plans = ctrl.recompute_and_build_flow_mods(
                    now_sec=2.0, records=recs, send_live=True
                )
                by_ap = {p.ap_id: p for p in pairs}
                assert by_ap[1].selected_layer < by_ap[2].selected_layer

                # Verify s1 transit port to AP1 (p2) gets fewer rules/layers than AP2 (p3)
                s1_plan = plans[(1, 1)]
                assert s1_plan.new_gen_bit == 0
                assert any(isinstance(m, ofproto_v1_3_parser.OFPBarrierRequest) for m in dps[1].sent)

                # Trigger Make-Before-Break update by escalating AP2 loss -> new gen_bit=1 + Barrier -> old gen delete
                recs_hi = [
                    recs[0],
                    UeRecord(ue_id=2, ap_id=2, flow_id=1, channel_id=149, pre_fec_loss_hat=0.30, post_fec_fail_hat=0.5, obs_blocks=10, failed_blocks=5, obs_sys_pkts=350, erased_sys_pkts=105, block_erasure_var_hat=25.0, min_symbol_surplus=-8.0, last_report_sec=3.0),
                ]
                dps[1].sent.clear()
                _, _, plans2 = ctrl.recompute_and_build_flow_mods(
                    now_sec=3.0, records=recs_hi, send_live=True
                )
                assert (1, 1) in plans2
                assert plans2[(1, 1)].is_update is True
                assert plans2[(1, 1)].new_gen_bit == 1
                barriers = [m for m in dps[1].sent if isinstance(m, ofproto_v1_3_parser.OFPBarrierRequest)]
                assert len(barriers) == 1

                # Simulate OFPBarrierReply -> must emit old-gen OFPFC_DELETE
                dps[1].sent.clear()
                rep = type("_BarRep", (), {"datapath": dps[1], "xid": barriers[0].xid})()
                ctrl.barrier_reply_handler(_make_ev(rep))
                del_mods = [
                    m for m in dps[1].sent
                    if isinstance(m, ofproto_v1_3_parser.OFPFlowMod) and m.command == ofproto_v1_3.OFPFC_DELETE
                ]
                assert len(del_mods) == 2

                # Verify Mode 1 emits UDP :9102 cap whereas Mode 0 does not
                if mode == 0:
                    with pytest.raises(BlockingIOError):
                        cap_sock.recvfrom(128)
                else:
                    pkt, _ = cap_sock.recvfrom(128)
                    magic, fid, cap_l, _ = unpack_northbound_cap_8b(pkt)
                    assert magic == 0x4E42 and fid == 1 and cap_l >= by_ap[2].selected_layer

                # Teardown IGMP Leave clears active_layers, but last_active_layers & steady_mean_* must persist!
                assert ctrl.handle_igmp_packet(2, 2, "10.1.0.101", 0x17, "239.192.1.1", now_sec=4.0)
                assert ctrl.handle_igmp_packet(3, 2, "10.1.0.103", 0x17, "239.192.1.1", now_sec=4.0)
                assert ctrl.active_layers == {}
                ctrl.write_summary_json()
                summary = json.loads(sum_json_path.read_text(encoding="utf-8"))
                assert summary["active_layers"] == {}
                assert summary["last_active_layers"]["1:1"] == by_ap[1].selected_layer
                assert summary["last_active_layers"]["1:2"] > by_ap[1].selected_layer
                assert summary["steady_mean_layers"]["1:1"] == float(by_ap[1].selected_layer)
                assert summary["steady_mean_r_prov"]["1:2"] >= float(by_ap[2].r_prov)
            finally:
                ctrl.close()
                shutil.rmtree(ctrl_dir, ignore_errors=True)
    finally:
        cap_sock.close()


# ============================================================================
# Test 5: Topology wmm_dscp qdisc, h_ctrl, and sdn_openflow13 OVS commands
# ============================================================================
def test_phase3_topology_wmm_dscp_and_h_ctrl_commands() -> None:
    ap = ApZoneSpec(ap_id=1, name="ap1", edge_switch="s2", air_rate_mbps=32.0, air_delay_ms=0.8)
    cmds = build_ap_air_qdisc_commands("s2-ap1", ap, ap_qdisc="wmm_dscp")
    flat = [" ".join(c) for c in cmds]
    assert any("htb default 20" in s for s in flat)
    assert any("classid 1:10" in s and "prio 0" in s for s in flat)
    assert any("classid 1:20" in s and "prio 1" in s for s in flat)
    assert any("fq_codel" in s for s in flat)
    assert any("tos 0x80 0xfc flowid 1:10" in s for s in flat)

    tia_sdn = make_preset_topology(
        "tia942_6sw",
        fabric_mode="sdn_openflow13",
        enable_inband_ctrl_host=True,
        ap_qdisc="wmm_dscp",
    )
    tia_sdn.validate()
    assert tia_sdn.has_switch_cycles() is True
    assert tia_sdn.effective_rstp_enabled() is False
    assert tia_sdn.ctrl_host_ip == "10.1.0.254/16"

    ovs_sdn = build_ovs_bridge_commands(
        "s1",
        igmp_snooping=False,
        rstp_enabled=False,
        trunk_ports_towards_tx=[],
        fabric_mode="sdn_openflow13",
        controller_target="tcp:127.0.0.1:6653",
        dpid_hex="0000000000000001",
    )
    ovs_flat = [" ".join(c) for c in ovs_sdn]
    assert any("protocols=OpenFlow13" in s for s in ovs_flat)
    assert any("set-fail-mode s1 secure" in s for s in ovs_flat)
    assert any("set-controller s1 tcp:127.0.0.1:6653" in s for s in ovs_flat)
    assert any("stp_enable=false rstp_enable=false" in s for s in ovs_flat)


# ============================================================================
# Test 6: Exp H1-H3 --dry-run across architectures
# ============================================================================
def test_exp_h1_h2_h3_dry_run_all_modes() -> None:
    script = TESTBED_ROOT / "scripts" / "run_exp_h1_h2_h3.py"
    cases = [
        (["--exp", "h2", "--arch", "sdn_mode0"], ["sdn_mode0"]),
        (["--exp", "h2", "--arch", "sdn_mode1", "--vnf-placement", "dedicated_vnf_host"], ["sdn_mode1"]),
        (["--exp", "h2", "--arch", "n2plus"], ["n2plus"]),
        (["--exp", "h2", "--arch", "n4"], ["n4"]),
        (["--exp", "h1", "--arch", "sdn_mode1", "--codec", "raptorq", "--partial-decode", "on"], ["sdn_mode1"]),
        (["--exp", "h3", "--arch", "sdn_mode0", "--feedback-mode", "rfc3611_rtcp_xr"], ["sdn_mode0"]),
    ]
    for extra_args, expected_arches in cases:
        workdir = _make_shm_workdir("exp_dry")
        try:
            proc = subprocess.run(
                [sys.executable, str(script), *extra_args, "--out-dir", str(workdir), "--dry-run"],
                capture_output=True,
                text=True,
                check=False,
            )
            assert proc.returncode == 0, f"args={extra_args}\nstderr={proc.stderr}\nstdout={proc.stdout}"
            plan = json.loads((workdir / "dry_run_plan.json").read_text(encoding="utf-8"))
            assert plan["preflight_localhost"]["passed"] is True
            for arch in expected_arches:
                assert arch in plan["plans"]
                if arch in ("sdn_mode0", "sdn_mode1"):
                    cfg_p = Path(plan["plans"][arch]["sdn_ctrl_config_path"])
                    assert cfg_p.is_file()
                    cfg = json.loads(cfg_p.read_text(encoding="utf-8"))
                    assert cfg["sdn_mode"] == (1 if arch == "sdn_mode1" else 0)
        finally:
            shutil.rmtree(workdir, ignore_errors=True)


# ============================================================================
# Test 7: Pi 3B+ 64-bit aarch64 deploy_and_collect_pis.sh --dry-run
# ============================================================================
def test_pi_deploy_script_dry_run() -> None:
    pi_script = TESTBED_ROOT / "scripts" / "deploy_and_collect_pis.sh"
    assert pi_script.is_file()
    for args in (
        ["--dry-run", "deploy", "--hosts", "10.1.1.11,10.1.1.12"],
        ["--dry-run", "check-ntp", "--hosts", "10.1.1.11,10.1.1.12"],
        ["--dry-run", "start-rx", "--hosts", "10.1.1.11,10.1.1.12", "--feedback-mode", "rfc3611_rtcp_xr"],
        ["--dry-run", "stop-rx", "--hosts", "10.1.1.11,10.1.1.12"],
        ["--dry-run", "collect", "--hosts", "10.1.1.11,10.1.1.12", "--out-dir", "/dev/shm/sdn_fec_testbed/pi_test"],
        ["--dry-run", "score-qoe", "--ref-ts", "/dev/shm/ref.ts"],
    ):
        proc = subprocess.run([str(pi_script), *args], capture_output=True, text=True, check=False)
        assert proc.returncode == 0, f"args={args}\nstderr={proc.stderr}\nstdout={proc.stdout}"
        assert "[DRY-RUN]" in proc.stdout
        norm_out = proc.stdout.replace("\\ ", " ")
        if args[1] in ("deploy", "start-rx", "stop-rx"):
            assert "pi@" in norm_out
            assert "sudo -n" in norm_out
        if args[1] == "start-rx":
            assert "umask 0022" in norm_out

    proc_root = subprocess.run(
        [str(pi_script), "--dry-run", "--user", "root", "start-rx", "--hosts", "10.1.1.11"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_root.returncode == 0, proc_root.stderr
    norm_root = proc_root.stdout.replace("\\ ", " ")
    assert "root@10.1.1.11" in norm_root
    assert "sudo -n" not in norm_root


# ============================================================================
# Test 8: Steady-state ProvK/Layers CSV aggregation & TxIng/ApWire pruning
# ============================================================================
def test_exp_collect_arch_rows_steady_layers_and_wire_pruning() -> None:
    runner_path = TESTBED_ROOT / "scripts" / "run_exp_h1_h2_h3.py"
    spec = importlib.util.spec_from_file_location("run_exp_h1_h2_h3_mod", str(runner_path))
    assert spec is not None and spec.loader is not None
    runner = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(runner)

    assert "tx_ing_mbps" in runner.EXP_CSV_COLUMNS
    assert "ap_wire_mbps" in runner.EXP_CSV_COLUMNS
    assert "wired_core_mbps" not in runner.EXP_CSV_COLUMNS

    topo = make_preset_topology("tree_3sw")
    args = type(
        "_Args",
        (),
        {
            "duration_sec": 10.0,
            "static_fec_pct": 40.0,
            "r_max": 64,
            "l_max": 8,
            "layer_schedule": "log",
        },
    )()

    workdir = _make_shm_workdir("exp_collect")
    try:
        # 1. sdn_mode0: epoch 1 cold-start (L8/r=64) must be skipped; steady epoch 2..3 (AP1 L2/r=4, AP2 L6/r=48)
        # Normalizes against active stream duration (15.0s) rather than fec_tx idle-tail elapsed_sec (16.5s)
        d0 = workdir / "sdn_mode0"
        d0.mkdir()
        (d0 / "tx_summary.json").write_text(
            json.dumps({"elapsed_sec": 15.0, "avg_udp_mbps": 4.0}),
            encoding="utf-8",
        )
        (d0 / "fec_tx_summary.json").write_text(
            json.dumps(
                {
                    "elapsed_sec": 16.5,
                    "active_stream_sec": 15.0,
                    "sys_bytes_sent": 7_500_000,
                    "rep_bytes_sent": 7_500_000,
                    "sys_pkts_sent": 5700,
                }
            ),
            encoding="utf-8",
        )
        (d0 / "sdn_controller_summary.json").write_text(
            json.dumps({"active_layers": {}, "switch_tcam_counts": {"1": 16}, "flow_mods_sent": 40, "barrier_rtt_us_mean": 120.0}),
            encoding="utf-8",
        )
        (d0 / "sdn_controller_epochs.csv").write_text(
            "\n".join(
                [
                    "epoch_idx,elapsed_sec,trigger,flow_id,ap_id,k_qc,k_cg,selected_layer,r_target,r_prov,delta_r,tx_cap_layers,tcam_rules_total,flow_mods_total,barrier_rtt_us,aw_freeze",
                    "1,0.1,join,1,1,10,1,8,64,64,0,8,16,10,100,0",
                    "1,0.1,join,1,2,10,1,8,64,64,0,8,16,10,100,0",
                    "2,1.0,periodic,1,1,4,2,2,4,4,0,6,16,20,110,0",
                    "2,1.0,periodic,1,2,44,4,6,48,48,0,6,16,20,110,0",
                    "3,2.0,periodic,1,1,4,2,2,4,4,0,6,16,20,110,0",
                    "3,2.0,periodic,1,2,44,4,6,48,48,0,6,16,20,110,0",
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        rows0 = runner._collect_arch_rows("h2", "sdn_mode0", topo, d0, args)
        ap1_r0 = next(r for r in rows0 if r["ap_id"] == 1)
        ap2_r0 = next(r for r in rows0 if r["ap_id"] == 2)
        assert ap1_r0["prov_k_or_layers"] == "L2.0/r=4"
        assert ap2_r0["prov_k_or_layers"] == "L6.0/r=48"
        assert ap1_r0["tx_ing_mbps"] == pytest.approx(8.0, abs=1e-3)
        assert ap1_r0["ap_wire_mbps"] >= 4.0
        assert ap1_r0["ap_wire_mbps"] < ap2_r0["ap_wire_mbps"] < ap1_r0["tx_ing_mbps"]

        # 2. sdn_mode1 on exp h3: layer variation shows min..max range & cap-normalized pruning (using active_stream_sec fallback)
        d1 = workdir / "sdn_mode1"
        d1.mkdir()
        (d1 / "fec_tx_summary.json").write_text(
            json.dumps(
                {
                    "elapsed_sec": 16.5,
                    "active_stream_sec": 15.0,
                    "sys_bytes_sent": 7_500_000,
                    "rep_bytes_sent": 5_625_000,
                    "sys_pkts_sent": 5700,
                }
            ),
            encoding="utf-8",
        )
        (d1 / "sdn_controller_summary.json").write_text(
            json.dumps({"active_layers": {}, "switch_tcam_counts": {"1": 16}, "flow_mods_sent": 44, "barrier_rtt_us_mean": 115.0}),
            encoding="utf-8",
        )
        (d1 / "sdn_controller_epochs.csv").write_text(
            "\n".join(
                [
                    "epoch_idx,elapsed_sec,trigger,flow_id,ap_id,k_qc,k_cg,selected_layer,r_target,r_prov,delta_r,tx_cap_layers,tcam_rules_total,flow_mods_total,barrier_rtt_us,aw_freeze",
                    "1,0.1,join,1,1,10,1,8,64,64,0,8,16,10,100,0",
                    "2,1.0,periodic,1,1,4,2,2,4,4,0,6,16,20,110,0",
                    "3,2.0,periodic,1,1,4,2,2,4,4,0,6,16,20,110,0",
                    "2,1.0,periodic,1,2,8,2,3,8,8,0,6,16,20,110,0",
                    "3,2.0,periodic,1,2,44,4,6,48,48,0,6,16,20,110,0",
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        rows1 = runner._collect_arch_rows("h3", "sdn_mode1", topo, d1, args)
        ap1_r1 = next(r for r in rows1 if r["ap_id"] == 1)
        ap2_r1 = next(r for r in rows1 if r["ap_id"] == 2)
        assert ap1_r1["prov_k_or_layers"] == "L2/r=4"
        assert ap2_r1["prov_k_or_layers"] == "L4.5(3..6)/r=28"
        assert ap1_r1["tx_ing_mbps"] == pytest.approx(7.0, abs=1e-3)
        assert ap1_r1["ap_wire_mbps"] >= 4.0
        assert ap1_r1["ap_wire_mbps"] < ap1_r1["tx_ing_mbps"]

        # 3. n2plus: steady-state from n2plus_epochs.csv (epoch 1 skipped)
        dn2 = workdir / "n2plus"
        dn2.mkdir()
        (dn2 / "fec_tx_summary.json").write_text(
            json.dumps({"elapsed_sec": 10.0, "sys_bytes_sent": 5_000_000, "rep_bytes_sent": 3_750_000, "sys_pkts_sent": 3800}),
            encoding="utf-8",
        )
        (dn2 / "n2plus_epochs.csv").write_text(
            "\n".join(
                [
                    "epoch_idx,timestamp_sec,trigger,flow_id,active_ues,max_ap_layer,tx_cap_layers,r_tx_pkts,source_gated",
                    "1,0.1,initial,1,4,8,8,64,0",
                    "2,1.0,periodic,1,4,6,6,48,0",
                    "3,2.0,periodic,1,4,6,6,48,0",
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        rows_n2 = runner._collect_arch_rows("h2", "n2plus", topo, dn2, args)
        assert all(r["prov_k_or_layers"] == "L6.0/r=48" for r in rows_n2)
        assert all(r["tx_ing_mbps"] == pytest.approx(7.0, abs=1e-3) for r in rows_n2)
        assert all(r["ap_wire_mbps"] == r["tx_ing_mbps"] for r in rows_n2)

        # 4. n4: single-stream wired core rate (no multiplication by subscriber count)
        dn4 = workdir / "n4"
        dn4.mkdir()
        (dn4 / "tx_summary.json").write_text(json.dumps({"avg_udp_mbps": 4.001}), encoding="utf-8")
        rows_n4 = runner._collect_arch_rows("h2", "n4", topo, dn4, args)
        assert len(rows_n4) == 4
        assert all(r["tx_ing_mbps"] == pytest.approx(4.001, abs=1e-3) for r in rows_n4)
        assert all(r["ap_wire_mbps"] == pytest.approx(4.001, abs=1e-3) for r in rows_n4)

        table = runner._format_comparison_table(rows0 + rows1 + rows_n2 + rows_n4)
        assert "TxIngMbps" in table
        assert "ApWireMbps" in table
        assert "WiredCoreMbps" not in table
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


# ============================================================================
# Test 9: Parallel Pi SSH runner (run_on_pis.py) host parsing & --dry-run
# ============================================================================
def test_run_on_pis_host_parsing_and_dry_run() -> None:
    script_path = TESTBED_ROOT / "scripts" / "run_on_pis.py"
    assert script_path.is_file()
    spec = importlib.util.spec_from_file_location("run_on_pis_mod", str(script_path))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["run_on_pis_mod"] = mod
    spec.loader.exec_module(mod)

    assert mod.parse_host_spec("p1-p5") == ["p1", "p2", "p3", "p4", "p5"]
    assert mod.parse_host_spec("1-3,p7,10-12") == ["p1", "p2", "p3", "p7", "p10", "p11", "p12"]
    assert mod.parse_host_spec("11.0.0.41,p2,p2") == ["11.0.0.41", "p2"]
    for bad in ("", "p5-p2", "12-10", "p1,,p2", "0-5", "100"):
        with pytest.raises(ValueError):
            mod.parse_host_spec(bad)

    for args, must_contain in (
        (
            ["--dry-run", "-H", "p1-p3", "uptime"],
            ["ssh -l pi -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=4 p1 uptime", "p3 uptime"],
        ),
        (
            ["--dry-run", "-H", "1,3", "--sudo", "iw dev wlan0 info"],
            ["p1 'sudo -n iw dev wlan0 info'", "p3 'sudo -n iw dev wlan0 info'"],
        ),
        (
            ["--dry-run", "-H", "p1-p2", "--reboot"],
            ["systemctl reboot", "REBOOT_SCHEDULED", "p2 "],
        ),
        (
            ["--dry-run", "-H", "p1-p2", "--shutdown"],
            ["systemctl poweroff", "POWEROFF_SCHEDULED", "p2 "],
        ),
    ):
        proc = subprocess.run(
            [sys.executable, str(script_path), *args],
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, f"args={args}\nstderr={proc.stderr}\nstdout={proc.stdout}"
        for expected in must_contain:
            assert expected in proc.stdout

    bad_combo = subprocess.run(
        [sys.executable, str(script_path), "--dry-run", "-H", "p1", "--reboot", "uptime"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert bad_combo.returncode != 0


# ============================================================================
# Test 10: R7000 Telnet preflight verifier (verify_r7000_ap.py) --dry-run
# ============================================================================
def test_verify_r7000_ap_dry_run_and_parser() -> None:
    script_path = TESTBED_ROOT / "scripts" / "verify_r7000_ap.py"
    assert script_path.is_file()

    proc = subprocess.run(
        [sys.executable, str(script_path), "--dry-run", "--enforce"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"stderr={proc.stderr}\nstdout={proc.stdout}"
    assert "echo 0 > /sys/class/net/br0/bridge/multicast_snooping" in proc.stdout
    assert "killall acsd" in proc.stdout
    assert "wl -i eth2 wme_ac sta" in proc.stdout

    spec = importlib.util.spec_from_file_location("verify_r7000_ap_mod", str(script_path))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["verify_r7000_ap_mod"] = mod
    spec.loader.exec_module(mod)

    args = mod.build_parser().parse_args([])
    healthy_sections = {
        "BR0_IP": "br0 Link encap:Ethernet HWaddr 00:90:4C:11:22:BF\n inet addr:10.0.0.10 Bcast:10.0.0.255 Mask:255.255.255.0",
        "SNOOP": "0",
        "PS": "  1 admin 1308 S /sbin/preinit\n  599 admin 652 S utelnetd -d -i br0",
        "STATUS": 'SSID: "SP2015A-WiFi-Testbed"\nChanspec: 5GHz channel 48 20MHz (0xd030)\nPrimary channel: 48',
        "WPA": "0x80 WPA2-PSK",
        "WSEC": "68",
        "BI": "100",
        "DTIM": "1",
        "WMF": "0",
        "5G_RATE": "auto",
        "MRATE": "19.5 Mbps",
        "WME_STA": (
            "AC_BE: raw: ...\n       dec: aci 0 acm 0 aifsn 3 ecwmin 4 ecwmax 10 txop 0x0\n"
            "AC_BK: raw: ...\n       dec: aci 1 acm 0 aifsn 7 ecwmin 4 ecwmax 10 txop 0x0\n"
            "AC_VI: raw: ...\n       dec: aci 2 acm 0 aifsn 2 ecwmin 3 ecwmax 4 txop 0x5e\n"
            "AC_VO: raw: ...\n       dec: aci 3 acm 0 aifsn 2 ecwmin 2 ecwmax 3 txop 0x2f"
        ),
    }
    res, radio_drifted, wme_drifted = mod.evaluate_probe_sections(healthy_sections, args)
    assert len(res) == 8
    assert all(r.passed for r in res)
    assert radio_drifted is False
    assert wme_drifted is False

    cold_boot_sections = dict(healthy_sections)
    cold_boot_sections["SNOOP"] = "1"
    cold_boot_sections["PS"] = healthy_sections["PS"] + "\n  610 admin 1096 S /usr/sbin/acsd"
    res2, _, _ = mod.evaluate_probe_sections(cold_boot_sections, args)
    by_name = {r.name: r for r in res2}
    assert by_name["br0_mcast_snooping"].passed is False
    assert by_name["acsd_stopped"].passed is False

    # Live BusyBox Telnet echoed format (with `# <cmd>` and `# echo '===...==='` lines)
    live_telnet_raw = "\r\n".join(
        [
            "# echo '===BR0_IP==='",
            "===BR0_IP===",
            "# ifconfig br0 2>/dev/null || true",
            "br0       Link encap:Ethernet  HWaddr 00:90:4C:11:22:BF",
            "          inet addr:10.0.0.10  Bcast:10.0.0.255  Mask:255.255.255.0",
            "",
            "# echo '===SNOOP==='",
            "===SNOOP===",
            "# cat /sys/class/net/br0/bridge/multicast_snooping 2>/dev/null || echo MISSING",
            "0",
            "# echo '===PS==='",
            "===PS===",
            "# ps",
            "  1 admin 1308 S /sbin/preinit",
            "  599 admin 652 S utelnetd -d -i br0",
            "# echo '===STATUS==='",
            "===STATUS===",
            "# wl -i eth2 status 2>/dev/null || true",
            'SSID: "SP2015A-WiFi-Testbed"',
            "Chanspec: 5GHz channel 48 20MHz (0xd030)",
            "# echo '===WPA==='",
            "===WPA===",
            "# wl -i eth2 wpa_auth 2>/dev/null || true",
            "0x80 WPA2-PSK",
            "# echo '===WSEC==='",
            "===WSEC===",
            "# wl -i eth2 wsec 2>/dev/null || true",
            "68",
            "# echo '===BI==='",
            "===BI===",
            "# wl -i eth2 bi 2>/dev/null || true",
            "100",
            "# echo '===DTIM==='",
            "===DTIM===",
            "# wl -i eth2 dtim 2>/dev/null || true",
            "1",
            "# echo '===WMF==='",
            "===WMF===",
            "# wl -i eth2 wmf_bss_enable 2>/dev/null || true",
            "0",
            "# echo '===5G_RATE==='",
            "===5G_RATE===",
            "# wl -i eth2 5g_rate 2>/dev/null || true",
            "auto",
            "# echo '===MRATE==='",
            "===MRATE===",
            "# wl -i eth2 mrate 2>/dev/null || true",
            "19.5 Mbps",
            "# echo '===WME_STA==='",
            "===WME_STA===",
            "# wl -i eth2 wme_ac sta 2>/dev/null || true",
            "AC_BE: raw: ...",
            "       dec: aci 0 acm 0 aifsn 3 ecwmin 4 ecwmax 10 txop 0x0",
            "AC_BK: raw: ...",
            "       dec: aci 1 acm 0 aifsn 7 ecwmin 4 ecwmax 10 txop 0x0",
            "AC_VI: raw: ...",
            "       dec: aci 2 acm 0 aifsn 2 ecwmin 3 ecwmax 4 txop 0x5e",
            "AC_VO: raw: ...",
            "       dec: aci 3 acm 0 aifsn 2 ecwmin 2 ecwmax 3 txop 0x2f",
            "# echo '===DONE==='",
            "===DONE===",
            "__R7000_VERIFY_END__",
        ]
    )
    extracted = mod._extract_sections(live_telnet_raw)
    assert extracted["SNOOP"] == "0"
    assert extracted["WPA"] == "0x80 WPA2-PSK"
    assert extracted["MRATE"] == "19.5 Mbps"
    res3, rd3, wd3 = mod.evaluate_probe_sections(extracted, args)
    assert all(r.passed for r in res3), [r for r in res3 if not r.passed]
    assert rd3 is False and wd3 is False


# ============================================================================
# Test 11: pi_setup_wifi.sh & deploy_and_collect_pis.sh host range expansion
# ============================================================================
def test_pi_setup_wifi_and_deploy_host_ranges() -> None:
    setup_script = TESTBED_ROOT / "scripts" / "pi_setup_wifi.sh"
    deploy_script = TESTBED_ROOT / "scripts" / "deploy_and_collect_pis.sh"
    assert setup_script.is_file()
    assert deploy_script.is_file()

    for sh_path in (setup_script, deploy_script):
        chk = subprocess.run(["bash", "-n", str(sh_path)], capture_output=True, text=True, check=False)
        assert chk.returncode == 0, f"{sh_path}: {chk.stderr}"

    proc_wifi = subprocess.run(
        [str(setup_script), "--dry-run", "--ip", "10.0.0.41/24"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_wifi.returncode == 0, f"stderr={proc_wifi.stderr}\nstdout={proc_wifi.stdout}"
    for token in (
        "[DRY-RUN]",
        "SP2015A-WiFi-Testbed",
        "10.0.0.41/24",
        "/etc/sysctl.d/99-sdn-fec-multicast.conf",
        "/etc/NetworkManager/dispatcher.d/99-sdn-fec-wlan0",
        "/sbin/iwconfig wlan0 power off",
        "224.0.0.0/4",
    ):
        assert token in proc_wifi.stdout

    proc_range = subprocess.run(
        [str(deploy_script), "--dry-run", "deploy", "--hosts", "p1-p5"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_range.returncode == 0, f"stderr={proc_range.stderr}\nstdout={proc_range.stdout}"
    for idx in range(1, 6):
        assert f"pi@p{idx}" in proc_range.stdout

    proc_rx = subprocess.run(
        [str(deploy_script), "--dry-run", "start-rx", "--hosts", "1,3-4"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_rx.returncode == 0, f"stderr={proc_rx.stderr}\nstdout={proc_rx.stdout}"
    norm_rx = proc_rx.stdout.replace("\\ ", " ")
    for host in ("pi@p1", "pi@p3", "pi@p4"):
        assert host in norm_rx
    assert "/sbin/iwconfig wlan0 power off" in norm_rx


# ============================================================================
# Test 12: Stage 1 Docker packaging & run_in_docker.sh --dry-run
# ============================================================================
def test_docker_stage1_packaging_and_launcher_dry_run() -> None:
    import os
    import pwd

    dockerignore = REPO_ROOT / ".dockerignore"
    dockerfile = TESTBED_ROOT / "docker" / "Dockerfile"
    compose = TESTBED_ROOT / "docker" / "docker-compose.yml"
    entrypoint = TESTBED_ROOT / "docker" / "entrypoint.sh"
    launcher = TESTBED_ROOT / "scripts" / "run_in_docker.sh"

    for p in (dockerignore, dockerfile, compose, entrypoint, launcher):
        assert p.is_file(), f"Missing Stage 1 Docker file: {p}"

    di_txt = dockerignore.read_text(encoding="utf-8")
    assert "physical_testbed/.venv/" in di_txt
    assert "!mathematical_model_v3/verify_model_v3.py" in di_txt

    df_txt = dockerfile.read_text(encoding="utf-8")
    for token in (
        "FROM ubuntu:24.04",
        "os-ken==5.0.0",
        "g++-aarch64-linux-gnu",
        "ffmpeg",
        "PYTHONDONTWRITEBYTECODE=1",
        "/opt/sdn_fec_prebuilt",
        "/workspace/physical_testbed/build-x86_64",
        "/workspace/physical_testbed/build-aarch64",
        'ENTRYPOINT ["/workspace/physical_testbed/docker/entrypoint.sh"]',
    ):
        assert token in df_txt

    comp_txt = compose.read_text(encoding="utf-8")
    assert "network_mode: host" in comp_txt
    assert "privileged: true" in comp_txt
    assert "/dev/shm:/dev/shm" in comp_txt
    assert "sdn_fec_build_x86_64:/workspace/physical_testbed/build-x86_64" in comp_txt
    assert "sdn_fec_build_aarch64:/workspace/physical_testbed/build-aarch64" in comp_txt

    ep_txt = entrypoint.read_text(encoding="utf-8")
    assert "-o cache_dir=/tmp/pytest_cache" in ep_txt

    for sh_path in (entrypoint, launcher):
        chk = subprocess.run(["bash", "-n", str(sh_path)], capture_output=True, text=True, check=False)
        assert chk.returncode == 0, f"{sh_path}: {chk.stderr}"

    proc = subprocess.run(
        [str(launcher), "--dry-run", "--build", "self-test"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"stderr={proc.stderr}\nstdout={proc.stdout}"
    for token in (
        "[DRY-RUN] docker build",
        "--network=host",
        "--privileged",
        "sdn_fec_build_x86_64:/workspace/physical_testbed/build-x86_64",
        "sdn_fec_build_aarch64:/workspace/physical_testbed/build-aarch64",
        "/dev/shm:/dev/shm",
        "self-test",
    ):
        assert token in proc.stdout

    caller_user = os.environ.get("SUDO_USER") or pwd.getpwuid(os.getuid()).pw_name
    caller_home = Path(pwd.getpwnam(caller_user).pw_dir)
    if (caller_home / ".ssh").is_dir():
        assert ":/tmp/host_ssh:ro" in proc.stdout

    proc_reb = subprocess.run(
        [str(launcher), "--dry-run", "--rebuild", "--no-host-ovs", "bash"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_reb.returncode == 0, f"stderr={proc_reb.stderr}\nstdout={proc_reb.stdout}"
    assert "SDN_DOCKER_REBUILD=1" in proc_reb.stdout
    assert "/var/run/openvswitch:/var/run/openvswitch" not in proc_reb.stdout


# ============================================================================
# Test 13: Stage 2 Container NTP Server & 25-Pi Clock Sync / Parser
# ============================================================================
def test_stage2_container_ntp_and_pi_sync_dry_run_and_parser() -> None:
    entrypoint = TESTBED_ROOT / "docker" / "entrypoint.sh"
    launcher = TESTBED_ROOT / "scripts" / "run_in_docker.sh"
    pi_ntp = TESTBED_ROOT / "scripts" / "pi_setup_ntp.sh"
    deploy_sh = TESTBED_ROOT / "scripts" / "deploy_and_collect_pis.sh"
    compose = TESTBED_ROOT / "docker" / "docker-compose.yml"

    for sh_path in (entrypoint, launcher, pi_ntp, deploy_sh):
        assert sh_path.is_file()
        chk = subprocess.run(["bash", "-n", str(sh_path)], capture_output=True, text=True, check=False)
        assert chk.returncode == 0, f"{sh_path}: {chk.stderr}"

    comp_txt = compose.read_text(encoding="utf-8")
    assert "sdn-ntp:" in comp_txt
    assert 'command: ["ntp-server"]' in comp_txt
    assert "NET_BIND_SERVICE" in comp_txt

    for args, expected in (
        (
            ["--dry-run", "--start-ntp-daemon"],
            ["rm -f sdn-fec-ntp", "--name sdn-fec-ntp", "--cap-add=NET_BIND_SERVICE", "ntp-server"],
        ),
        (["--dry-run", "--stop-ntp-daemon"], ["rm -f sdn-fec-ntp"]),
        (["--dry-run", "--ntp-status"], ["chronyc -h /run/chrony-sdn/chronyd.sock tracking", "clients"]),
        (["--dry-run", "--no-ntp", "self-test"], ["SDN_DOCKER_NO_NTP=1", "self-test"]),
    ):
        proc = subprocess.run([str(launcher), *args], capture_output=True, text=True, check=False)
        assert proc.returncode == 0, f"args={args}\nstderr={proc.stderr}\nstdout={proc.stdout}"
        for tok in expected:
            assert tok in proc.stdout

    p_srv = subprocess.run(
        [str(pi_ntp), "--dry-run", "--server", "11.0.0.162"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert p_srv.returncode == 0, p_srv.stderr
    assert "NTP=11.0.0.162" in p_srv.stdout
    assert "99-sdn-fec-ntp.conf" in p_srv.stdout

    p_rst = subprocess.run(
        [str(pi_ntp), "--dry-run", "--reset-default"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert p_rst.returncode == 0, p_rst.stderr
    assert "99-sdn-fec-ntp.conf" in p_rst.stdout

    p_sync = subprocess.run(
        [str(deploy_sh), "--dry-run", "sync-ntp", "--hosts", "p1-p3", "--ntp-server", "11.0.0.162"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert p_sync.returncode == 0, p_sync.stderr
    norm_sync = p_sync.stdout.replace("\\ ", " ").replace("\\'", "'")
    for h in ("pi@p1", "pi@p2", "pi@p3"):
        assert h in norm_sync
    assert "--server '11.0.0.162'" in norm_sync or "--server 11.0.0.162" in norm_sync

    from ntp_status_parser import (
        evaluate_host_ntp,
        parse_time_duration_to_ms,
        parse_timesync_output,
    )

    assert parse_time_duration_to_ms("+283us") == pytest.approx(0.283, abs=1e-6)
    assert parse_time_duration_to_ms("-1.45ms") == pytest.approx(-1.45, abs=1e-6)
    assert parse_time_duration_to_ms("+0.012s") == pytest.approx(12.0, abs=1e-6)
    assert parse_time_duration_to_ms("+800ns") == pytest.approx(0.0008, abs=1e-7)
    assert parse_time_duration_to_ms("0.000123 seconds fast of NTP time") == pytest.approx(0.123, abs=1e-6)
    assert parse_time_duration_to_ms("0.000456 seconds slow of NTP time") == pytest.approx(-0.456, abs=1e-6)

    ts_good = "\n".join(
        [
            "NTPSynchronized=yes",
            "       Server: 11.0.0.162 (11.0.0.162)",
            "Poll interval: 16s (min: 16s; max 1min 4s)",
            "         Leap: normal",
            "      Version: 4",
            "      Stratum: 9",
            "    Precision: 1us (-20)",
            "Root distance: 120us (max: 5s)",
            "       Offset: +283us",
            "        Delay: 1.240ms",
            "       Jitter: 95us",
            " Packet count: 3",
        ]
    )
    pg = parse_timesync_output(ts_good)
    assert pg["synchronized"] is True
    assert pg["server"] == "11.0.0.162"
    assert pg["stratum"] == 9
    assert pg["offset_ms"] == pytest.approx(0.283, abs=1e-6)
    assert pg["delay_ms"] == pytest.approx(1.240, abs=1e-6)
    assert pg["packet_count"] == 3
    ok, _ = evaluate_host_ntp(pg, expected_server="11.0.0.162", max_offset_ms=5.0)
    assert ok is True

    # Packet count == 0 and server mismatch must fail cleanly
    ts_bad_pkt = ts_good.replace("Packet count: 3", "Packet count: 0")
    ok_pkt, msg_pkt = evaluate_host_ntp(parse_timesync_output(ts_bad_pkt), expected_server="11.0.0.162")
    assert ok_pkt is False and "packet_count=0" in msg_pkt

    ok_srv, msg_srv = evaluate_host_ntp(pg, expected_server="10.0.0.1")
    assert ok_srv is False and "server mismatch" in msg_srv

    chr_slow = "\n".join(
        [
            "NTPSynchronized=no",
            "Reference ID    : 0B0000A2 (11.0.0.162)",
            "Stratum         : 9",
            "System time     : 0.000456 seconds slow of NTP time",
            "Root delay      : 0.001200 seconds",
            "Leap status     : Normal",
        ]
    )
    pc = parse_timesync_output(chr_slow)
    assert pc["synchronized"] is True
    assert pc["server"] == "11.0.0.162"
    assert pc["offset_ms"] == pytest.approx(-0.456, abs=1e-6)
    assert pc["delay_ms"] == pytest.approx(1.2, abs=1e-6)
    ok_c, _ = evaluate_host_ntp(pc, expected_server="11.0.0.162", max_offset_ms=1.0)
    assert ok_c is True


# ============================================================================
# Test 14: Stage 3 Hardware Topology, Physical NIC Helper & run_hardware_exp
# ============================================================================
def test_stage3_hardware_topology_and_runner_dry_run() -> None:
    from mininet_fabric import _parse_ipv4_cidrs_from_ip_output
    from topology_config import TopologyConfig, make_hardware_topology

    ip_sample = (
        "3: enx000acd333e0d    inet 10.0.0.1/24 brd 10.0.0.255 scope global enx000acd333e0d\n"
        "3: enx000acd333e0d    inet 10.0.0.250/24 brd 10.0.0.255 scope global secondary enx000acd333e0d\n"
    )
    assert _parse_ipv4_cidrs_from_ip_output(ip_sample) == ["10.0.0.1/24", "10.0.0.250/24"]
    assert _parse_ipv4_cidrs_from_ip_output("") == []

    for preset in ("tree_3sw", "single_ap_1sw", "tia942_6sw"):
        hw = make_hardware_topology(preset=preset)
        hw.validate()
        assert hw.subnet_cidr == "10.0.0.0/24"
        assert hw.tx_host_ip == "10.0.0.2/24"
        assert hw.uc_server_ip == "10.0.0.3/24"
        assert hw.vnf_host_ip == "10.0.0.4/24"
        assert hw.ctrl_host_ip == "10.0.0.254/24"
        assert hw.ap_zones[0].mode == "physical"
        assert hw.ap_zones[0].physical_nic == "enx000acd333e0d"
        for ap_rem in hw.ap_zones[1:]:
            assert ap_rem.mode == "virtual"
            assert len(ap_rem.virtual_ues) == 1
            assert ap_rem.virtual_ues[0].subscribed is False

        hw2 = TopologyConfig.from_json(hw.to_json())
        assert hw2.to_dict() == hw.to_dict()

    script = TESTBED_ROOT / "scripts" / "run_hardware_exp.py"
    assert script.is_file()

    w1 = _make_shm_workdir("hw_base")
    w2 = _make_shm_workdir("hw_all")
    try:
        p1 = subprocess.run(
            [
                sys.executable,
                str(script),
                "--dry-run",
                "--arch",
                "baseline",
                "--pi-hosts",
                "p1-p25",
                "--with-iperf3",
                "--out-dir",
                str(w1),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        assert p1.returncode == 0, f"stderr={p1.stderr}\nstdout={p1.stdout}"
        assert "[HW-EXP DRY-RUN PASS]" in p1.stdout
        plan1 = json.loads((w1 / "dry_run_plan.json").read_text(encoding="utf-8"))
        assert plan1["arches"] == ["n0", "n1"]
        assert plan1["preflight_localhost"]["passed"] is True
        assert len(plan1["plans"]["n1"]["pi_commands"]) == 25
        n1_tx = " ".join(plan1["plans"]["n1"]["tx_cmds"][0])
        assert "--clock realtime" in n1_tx
        p25_cmd = plan1["plans"]["n1"]["pi_commands"][-1]
        assert "--fb-ip 10.0.0.254" in " ".join(p25_cmd["fec_rx_cmd"])
        assert "10.0.0.65" in " ".join(p25_cmd["iperf_cmd"])
        assert "-B 10.0.0.65" in " ".join(p25_cmd["iperf_cmd"])
        assert (w1 / "hardware_summary.csv").is_file()
        assert (w1 / "hardware_per_ue.csv").is_file()

        p2 = subprocess.run(
            [
                sys.executable,
                str(script),
                "--dry-run",
                "--arch",
                "all",
                "--pi-hosts",
                "p1-p5",
                "--out-dir",
                str(w2),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        assert p2.returncode == 0, f"stderr={p2.stderr}\nstdout={p2.stdout}"
        plan2 = json.loads((w2 / "dry_run_plan.json").read_text(encoding="utf-8"))
        assert plan2["arches"] == ["n0", "n1", "n2plus", "n4", "sdn_mode0", "sdn_mode1"]
        assert len(plan2["plans"]["n4"]["tx_cmds"]) == 5
        sdn_cfg = json.loads(
            Path(plan2["plans"]["sdn_mode0"]["sdn_ctrl_config_path"]).read_text(encoding="utf-8")
        )
        assert sdn_cfg["ue_ip_to_ap"]["10.0.0.41"] == 1
        assert sdn_cfg["ue_ip_to_ap"]["10.0.0.45"] == 1
    finally:
        shutil.rmtree(w1, ignore_errors=True)
        shutil.rmtree(w2, ignore_errors=True)


# ============================================================================
# Test 15: Stage 4 Hardware RF telemetry, --ap1-channel, archival & metrics
# ============================================================================
def test_stage4_hardware_closed_loop_metrics_and_plan() -> None:
    dockerignore_txt = (REPO_ROOT / ".dockerignore").read_text(encoding="utf-8")
    assert "physical_testbed/hardware_logs/" in dockerignore_txt

    script = TESTBED_ROOT / "scripts" / "run_hardware_exp.py"
    spec = importlib.util.spec_from_file_location("run_hardware_exp_mod", str(script))
    assert spec is not None and spec.loader is not None
    hw_mod = importlib.util.module_from_spec(spec)
    sys.modules["run_hardware_exp_mod"] = hw_mod
    spec.loader.exec_module(hw_mod)

    workdir = _make_shm_workdir("stage4_hw")
    out_dir = workdir / "out"
    arch_dir = workdir / "archive"
    try:
        proc = subprocess.run(
            [
                sys.executable,
                str(script),
                "--dry-run",
                "--arch",
                "all",
                "--pi-hosts",
                "p1-p4",
                "--ap1-channel",
                "48",
                "--run-id",
                "st4test",
                "--out-dir",
                str(out_dir),
                "--archive-dir",
                str(arch_dir),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, f"stderr={proc.stderr}\nstdout={proc.stdout}"
        plan = json.loads((out_dir / "dry_run_plan.json").read_text(encoding="utf-8"))
        rx_cmd_s = " ".join(plan["plans"]["sdn_mode0"]["pi_commands"][0]["rx_cmd"])
        assert "--wifi-iface wlan0" in rx_cmd_s
        n2p_cmd_s = " ".join(plan["plans"]["n2plus"]["n2plus_cmd"])
        assert "--ap-channels 1:48" in n2p_cmd_s
        sdn_cfg = json.loads(
            Path(plan["plans"]["sdn_mode0"]["sdn_ctrl_config_path"]).read_text(encoding="utf-8")
        )
        assert sdn_cfg["ap_channels"]["1"] == 48
        assert (arch_dir / "hw_st4test" / "hardware_summary.csv").is_file()

        import logging_server
        import nonsdn_n2plus_adapter
        import sdn_fec_controller

        logging_server.build_arg_parser().parse_args(
            plan["plans"]["sdn_mode0"]["logging_cmd"][2:]
        )
        nonsdn_n2plus_adapter.build_arg_parser().parse_args(
            plan["plans"]["n2plus"]["n2plus_cmd"][2:]
        )
        sdn_fec_controller.build_arg_parser().parse_args(
            plan["plans"]["sdn_mode0"]["sdn_ctrl_cmd"][2:]
        )

        args = hw_mod.build_parser().parse_args(
            ["--r-max", "64", "--l-max", "8", "--layer-schedule", "log", "--duration-sec", "10"]
        )

        # 1. n4 across 3 Pis: sum of unicast streams (3 * 4.0 = 12.0 Mbps)
        dn4 = workdir / "m_n4"
        dn4.mkdir()
        (dn4 / "tx_summary.json").write_text(json.dumps({"avg_udp_mbps": 4.0}), encoding="utf-8")
        (dn4 / "tx_ue2_summary.json").write_text(json.dumps({"avg_udp_mbps": 4.0}), encoding="utf-8")
        (dn4 / "tx_ue3_summary.json").write_text(json.dumps({"avg_udp_mbps": 4.0}), encoding="utf-8")
        pi3 = ["p1", "p2", "p3"]
        ips3 = {"p1": "10.0.0.41", "p2": "10.0.0.42", "p3": "10.0.0.43"}
        _, sum_n4 = hw_mod._collect_hw_arch_metrics("n4", dn4, pi3, ips3, "p3", args)
        assert sum_n4["tx_ing_mbps"] == pytest.approx(12.0, abs=1e-3)
        assert sum_n4["ap_wire_mbps"] == pytest.approx(12.0, abs=1e-3)
        assert sum_n4["prov_k_or_layers"] == "uc_x3"

        # 2. n2plus: steady-state n2plus_epochs.csv -> L3.0/r=7
        dn2 = workdir / "m_n2"
        dn2.mkdir()
        (dn2 / "tx_summary.json").write_text(json.dumps({"elapsed_sec": 10.0}), encoding="utf-8")
        (dn2 / "fec_tx_summary.json").write_text(
            json.dumps({"elapsed_sec": 11.0, "sys_bytes_sent": 5_000_000, "rep_bytes_sent": 875_000}),
            encoding="utf-8",
        )
        (dn2 / "n2plus_epochs.csv").write_text(
            "\n".join(
                [
                    "epoch_idx,timestamp_sec,trigger,flow_id,active_ues,max_ap_layer,tx_cap_layers,r_tx_pkts,source_gated",
                    "1,0.1,initial,1,3,8,8,64,0",
                    "2,1.0,periodic,1,3,3,3,7,0",
                    "3,2.0,periodic,1,3,3,3,7,0",
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        _, sum_n2 = hw_mod._collect_hw_arch_metrics("n2plus", dn2, pi3, ips3, "p3", args)
        assert sum_n2["prov_k_or_layers"] == "L3.0/r=7"
        assert sum_n2["tx_ing_mbps"] == pytest.approx(4.7, abs=1e-3)
        assert sum_n2["ap_wire_mbps"] == pytest.approx(4.7, abs=1e-3)

        # 3. sdn_mode0: sys=4.0, rep=2.56 -> tx_ing=6.56, r_prov=8/64 -> ap_wire=4.32 < tx_ing
        ds0 = workdir / "m_s0"
        ds0.mkdir()
        (ds0 / "tx_summary.json").write_text(json.dumps({"elapsed_sec": 10.0}), encoding="utf-8")
        (ds0 / "fec_tx_summary.json").write_text(
            json.dumps({"elapsed_sec": 11.0, "sys_bytes_sent": 5_000_000, "rep_bytes_sent": 3_200_000}),
            encoding="utf-8",
        )
        (ds0 / "sdn_controller_epochs.csv").write_text(
            "\n".join(
                [
                    "epoch_idx,elapsed_sec,trigger,flow_id,ap_id,k_qc,k_cg,selected_layer,r_target,r_prov,delta_r,tx_cap_layers,tcam_rules_total,flow_mods_total,barrier_rtt_us,aw_freeze",
                    "1,0.1,join,1,1,10,1,8,64,64,0,8,16,10,100,0",
                    "2,1.0,periodic,1,1,6,2,3,8,8,0,8,16,20,110,0",
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        _, sum_s0 = hw_mod._collect_hw_arch_metrics("sdn_mode0", ds0, pi3, ips3, "p3", args)
        assert sum_s0["prov_k_or_layers"] == "L3.0/r=8"
        assert sum_s0["tx_ing_mbps"] == pytest.approx(6.56, abs=1e-3)
        assert sum_s0["ap_wire_mbps"] == pytest.approx(4.32, abs=1e-3)
        assert sum_s0["ap_wire_mbps"] < sum_s0["tx_ing_mbps"]

        # 4. sdn_mode1: sys=4.0, rep=0.32, tx_cap_layers=3 (C[3]=8) -> tx_ing == ap_wire == 4.32
        ds1 = workdir / "m_s1"
        ds1.mkdir()
        (ds1 / "tx_summary.json").write_text(json.dumps({"elapsed_sec": 10.0}), encoding="utf-8")
        (ds1 / "fec_tx_summary.json").write_text(
            json.dumps({"elapsed_sec": 11.0, "sys_bytes_sent": 5_000_000, "rep_bytes_sent": 400_000}),
            encoding="utf-8",
        )
        (ds1 / "sdn_controller_epochs.csv").write_text(
            "\n".join(
                [
                    "epoch_idx,elapsed_sec,trigger,flow_id,ap_id,k_qc,k_cg,selected_layer,r_target,r_prov,delta_r,tx_cap_layers,tcam_rules_total,flow_mods_total,barrier_rtt_us,aw_freeze",
                    "1,0.1,join,1,1,10,1,8,64,64,0,8,16,10,100,0",
                    "2,1.0,periodic,1,1,6,2,3,8,8,0,3,16,20,110,0",
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        _, sum_s1 = hw_mod._collect_hw_arch_metrics("sdn_mode1", ds1, pi3, ips3, "p3", args)
        assert sum_s1["prov_k_or_layers"] == "L3.0/r=8"
        assert sum_s1["tx_ing_mbps"] == pytest.approx(4.32, abs=1e-3)
        assert sum_s1["ap_wire_mbps"] == pytest.approx(4.32, abs=1e-3)

        table_txt = hw_mod._format_hw_summary_table([sum_n4, sum_n2, sum_s0, sum_s1])
        assert "ProvK/Layers" in table_txt
        assert "ApWireMbps" in table_txt
        assert "BarrierUs" in table_txt
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def test_b210_awgn_client_and_binary_udp_control() -> None:
    """Test 16: UDP :9105 JSON client (mock responder + live binary subprocess when built)."""
    # 1. Verify CLI parser accepts all Stage 5 subcommands cleanly
    for argv in (
        ["status"],
        ["mute"],
        ["unmute", "--lease-ms", "5000"],
        ["reset-stats"],
        ["stop"],
        ["set", "--mode", "ctmc", "--duty-pct", "30.0", "--mean-on-ms", "3.008", "--gain-db", "42.0", "--channel", "48"],
    ):
        ns = b210_build_arg_parser().parse_args(argv)
        assert ns.subcmd == argv[0]

    # 2. In-process mock UDP JSON responder covering full command + error matrix
    state: dict[str, object] = {
        "epoch_seq": 0,
        "mode": "off",
        "muted": False,
        "channel": 48,
        "freq_hz": 5240.0e6,
        "lo_offset_hz": 12.0e6,
        "analog_bw_hz": 46.2e6,
        "noise_bw_hz": 18.0e6,
        "sample_rate_hz": 48.0e6,
        "gain_db": 0.0,
        "effective_gain_db": 0.0,
        "rms_dbfs": -10.5,
        "duty_pct": 0.0,
        "mean_on_ms": 3.008,
        "mean_off_ms": 0.0,
        "period_ms": 25.0,
        "lease_ms": 0,
        "bursts_sent": 0,
        "samples_sent": 0,
        "effective_duty_pct": 0.0,
        "underflows": 0,
        "late_commands": 0,
        "seq_errors": 0,
        "watchdog_mutes": 0,
        "lo_locked": True,
    }

    srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    srv.bind(("127.0.0.1", 0))
    srv.settimeout(0.1)
    mock_port = srv.getsockname()[1]
    stop_evt = threading.Event()

    def _serve_mock() -> None:
        while not stop_evt.is_set():
            try:
                data, addr = srv.recvfrom(4096)
            except TimeoutError:
                continue
            except OSError:
                break
            req = json.loads(data.decode("utf-8"))
            cmd = req.get("cmd", "")
            if cmd == "force_malformed":
                srv.sendto(b"{not-valid-json", addr)
                continue
            if cmd == "force_fail":
                srv.sendto(json.dumps({"ok": False, "cmd": cmd, "error": "injected failure"}).encode("utf-8"), addr)
                continue
            state["epoch_seq"] = int(state["epoch_seq"]) + 1
            if cmd == "set":
                for key in ("mode", "channel", "gain_db", "rms_dbfs", "duty_pct", "mean_on_ms", "period_ms", "lease_ms"):
                    if key in req:
                        state[key] = req[key]
                d = float(state["duty_pct"]) / 100.0
                if "mean_off_ms" in req and float(req["mean_off_ms"]) > 0.0:
                    state["mean_off_ms"] = float(req["mean_off_ms"])
                elif 0.0 < d < 1.0:
                    state["mean_off_ms"] = float(state["mean_on_ms"]) * (1.0 - d) / d
                state["bursts_sent"] = int(state["bursts_sent"]) + 5
                state["effective_gain_db"] = 0.0 if state["muted"] else state["gain_db"]
            elif cmd == "mute":
                state["muted"] = True
                state["effective_gain_db"] = 0.0
            elif cmd == "unmute":
                state["muted"] = False
                state["effective_gain_db"] = state["gain_db"]
            elif cmd == "reset_stats":
                state["bursts_sent"] = 0
                state["samples_sent"] = 0
            elif cmd == "stop":
                stop_evt.set()
            reply = {"ok": True, "cmd": cmd, "error": "", **state}
            srv.sendto(json.dumps(reply).encode("utf-8"), addr)

    th = threading.Thread(target=_serve_mock, daemon=True)
    th.start()
    try:
        with B210AwgnClient(host="127.0.0.1", port=mock_port, timeout_sec=0.5) as cli:
            st0 = cli.status()
            assert st0["ok"] is True
            assert st0["mean_on_ms"] == pytest.approx(3.008)

            st_set = cli.set_params(
                mode="ctmc",
                duty_pct=30.0,
                mean_on_ms=3.008,
                gain_db=42.0,
                channel=48,
                lease_ms=5000,
            )
            assert st_set["mean_off_ms"] == pytest.approx(3.008 * 0.7 / 0.3, rel=1e-6)
            assert st_set["freq_hz"] == pytest.approx(5240.0e6)

            assert cli.mute()["muted"] is True
            assert cli.unmute(lease_ms=3000)["muted"] is False
            assert cli.reset_stats()["bursts_sent"] == 0

            with pytest.raises(B210AwgnError, match="injected failure"):
                cli.request({"cmd": "force_fail"})
            with pytest.raises(B210AwgnError, match="Malformed JSON"):
                cli.request({"cmd": "force_malformed"})

            assert cli.stop()["ok"] is True
    finally:
        stop_evt.set()
        th.join(timeout=1.5)
        srv.close()

    # Verify timeout handling against an unbound/silent port
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as closed_s:
        closed_s.bind(("127.0.0.1", 0))
        unused_port = closed_s.getsockname()[1]
    with B210AwgnClient(host="127.0.0.1", port=unused_port, timeout_sec=0.05) as cli_tmo:
        with pytest.raises(B210AwgnError):
            cli_tmo.status()

    # 3. Live compiled b210_awgn_generator --sink mock verification (executes when C++ binary is built)
    b210_bin = Path(__file__).resolve().parents[2] / "build-x86_64" / "b210_awgn_generator"
    if b210_bin.exists():
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s_free:
            s_free.bind(("127.0.0.1", 0))
            live_port = s_free.getsockname()[1]

        proc = subprocess.Popen(
            [str(b210_bin), "--sink", "mock", "--ctrl-port", str(live_port), "--quiet"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            with B210AwgnClient(host="127.0.0.1", port=live_port, timeout_sec=1.0) as cli:
                deadline = time.monotonic() + 2.5
                st_live = None
                while time.monotonic() < deadline:
                    try:
                        st_live = cli.status()
                        break
                    except B210AwgnError:
                        time.sleep(0.05)
                assert st_live is not None and st_live["ok"] is True

                resp_set = cli.set_params(
                    mode="ctmc",
                    duty_pct=30.0,
                    mean_on_ms=3.008,
                    gain_db=42.0,
                    channel=48,
                )
                assert resp_set["ok"] is True
                assert resp_set["mean_off_ms"] == pytest.approx(3.008 * 0.7 / 0.3, rel=1e-4)
                assert resp_set["freq_hz"] == pytest.approx(5240.0e6, rel=1e-9)
                assert resp_set["lo_offset_hz"] == pytest.approx(12.0e6, rel=1e-9)

                time.sleep(0.15)
                st_active = cli.status()
                assert st_active["ok"] is True
                assert st_active["bursts_sent"] > 0

                assert cli.mute()["muted"] is True
                assert cli.unmute()["muted"] is False
                assert cli.reset_stats()["ok"] is True
                assert cli.stop()["ok"] is True

            rc = proc.wait(timeout=3.0)
            assert rc == 0, f"stderr={proc.stderr.read() if proc.stderr else ''}"
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=2.0)
                except subprocess.TimeoutExpired:
                    proc.kill()
