"""Mandatory non-root Phase 1 pytest suite (Section 9 of Phase 1 Spec)."""

from __future__ import annotations

import csv
import json
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import sys
import time
import uuid

import pytest

from mininet_fabric import (
    build_ap_air_qdisc_commands,
    build_host_net_commands,
    build_netem_command,
    build_ovs_bridge_commands,
    build_physical_nic_commands,
)
from scripts.run_phase1_baseline import (
    PHASE1_CSV_COLUMNS,
    aggregate_phase1_results,
)
from topology_config import (
    ApZoneSpec,
    ChannelGemodelSpec,
    SwitchLinkSpec,
    SwitchSpec,
    TopologyConfig,
    VirtualUeSpec,
    make_preset_topology,
    solve_gemodel_params,
)


TESTBED_ROOT = Path(__file__).resolve().parents[2]
SHM_BASE = Path("/dev/shm/sdn_fec_testbed/pytest_phase1")


def _make_shm_workdir(name: str) -> Path:
    path = SHM_BASE / f"{name}_{uuid.uuid4().hex[:8]}"
    path.mkdir(parents=True, exist_ok=True)
    return path


def test_presets_and_json_roundtrip() -> None:
    """Test 1: Build/validate all 4 presets and verify JSON round-trip field equality."""
    presets = [
        make_preset_topology("tree_3sw", enable_unicast=True),
        make_preset_topology("single_ap_1sw"),
        make_preset_topology("tia942_6sw", igmp_snooping=True, enable_unicast=True),
        make_preset_topology("linear_n", linear_hops=5),
    ]
    for cfg in presets:
        cfg.validate()

    tia = presets[2]
    assert len(tia.switches) == 6
    assert len(tia.ap_zones) == 3
    assert tia.ap_zones[2].virtual_ues[0].subscribed is False

    workdir = _make_shm_workdir("roundtrip")
    try:
        json_path = workdir / "tia942_6sw.json"
        tia.save_json(json_path)
        reloaded = TopologyConfig.load_json(json_path)
        assert reloaded == tia
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def test_cycle_detection_and_auto_rstp() -> None:
    """Test 2: Cycle detection and auto-RSTP on acyclic vs cyclic switch graphs."""
    tree = make_preset_topology("tree_3sw", stp_mode="auto")
    linear = make_preset_topology("linear_n", linear_hops=5, stp_mode="auto")
    tia = make_preset_topology("tia942_6sw", stp_mode="auto")

    assert tree.has_switch_cycles() is False
    assert tree.effective_rstp_enabled() is False
    assert linear.has_switch_cycles() is False
    assert linear.effective_rstp_enabled() is False

    assert tia.has_switch_cycles() is True
    assert tia.effective_rstp_enabled() is True

    # Custom 4-switch triangle + tail cyclic graph
    custom_cyclic = TopologyConfig(
        name="custom_cycle",
        stp_mode="auto",
        switches=[SwitchSpec(f"s{i}", f"{i:016x}") for i in range(1, 5)],
        links=[
            SwitchLinkSpec("s1", "s2"),
            SwitchLinkSpec("s2", "s3"),
            SwitchLinkSpec("s3", "s1"),
            SwitchLinkSpec("s3", "s4"),
        ],
        ap_zones=[
            ApZoneSpec(
                ap_id=1,
                name="ap1",
                edge_switch="s4",
                virtual_ues=[VirtualUeSpec(ue_id=1, name="ue1", ip_cidr="10.1.0.101/24")],
            )
        ],
    )
    custom_cyclic.validate()
    assert custom_cyclic.has_switch_cycles() is True
    assert custom_cyclic.effective_rstp_enabled() is True


def test_invalid_topology_rejection() -> None:
    """Test 3: Reject unknown switch names, duplicate IPs, unreachable switches, and infeasible GE pairs."""
    # Unknown switch in AP zone
    bad_ap_sw = make_preset_topology("single_ap_1sw")
    bad_ap_sw.ap_zones[0].edge_switch = "s99"
    with pytest.raises(ValueError, match="edge_switch"):
        bad_ap_sw.validate()

    # Duplicate IP across UEs
    dup_ip = make_preset_topology("tree_3sw", ues_per_ap=2)
    dup_ip.ap_zones[1].virtual_ues[0].ip_cidr = dup_ip.ap_zones[0].virtual_ues[0].ip_cidr
    with pytest.raises(ValueError, match="collides"):
        dup_ip.validate()

    # Unreachable switch component
    disconnected = make_preset_topology("tree_3sw")
    disconnected.switches.append(SwitchSpec("s4", "0000000000000004"))
    with pytest.raises(ValueError, match="Disconnected"):
        disconnected.validate()

    # Invalid Gilbert-Elliott l > b / (b + 1): e.g. 80% loss with mean burst 1.5 (max realizable = 60%)
    with pytest.raises(ValueError, match="Infeasible Gilbert"):
        ChannelGemodelSpec(loss_pct=80.0, mean_burst_len=1.5).validate()


def test_gemodel_closed_form_bijection() -> None:
    """Test 4: Verify exact closed-form P/(P+R) == loss_pct/100 and 100/R == mean_burst_len."""
    cases = [
        (1.0, 1.5),
        (18.0, 3.5),
        (35.0, 5.0),
    ]
    for loss_pct, mean_burst in cases:
        ch = ChannelGemodelSpec(loss_pct=loss_pct, mean_burst_len=mean_burst)
        gm = solve_gemodel_params(ch)
        assert gm is not None
        p_ratio = gm.p_pct / (gm.p_pct + gm.r_pct)
        recovered_burst = 100.0 / gm.r_pct
        assert abs(p_ratio - (loss_pct / 100.0)) < 1e-9
        assert abs(recovered_burst - mean_burst) < 1e-9
        assert gm.h_pct == 0.0
        assert gm.k_pct == 100.0

        cmd = build_netem_command("ap1_br-eth1", ch)
        assert cmd[:7] == ["tc", "qdisc", "replace", "dev", "ap1_br-eth1", "root", "netem"]
        assert "gemodel" in cmd
        assert cmd[-2:] == ["100%", "0%"]

    assert solve_gemodel_params(ChannelGemodelSpec(loss_pct=0.0, mean_burst_len=1.0)) is None
    assert build_netem_command("ap1_br-eth1", ChannelGemodelSpec(loss_pct=0.0)) == []


def test_ovs_igmp_and_host_command_builders() -> None:
    """Test 5: Verify exact host sysctl/route, AP TBF+netem, and OVS IGMP/RSTP command lists."""
    host_cmds = build_host_net_commands("ue1-eth0")
    assert host_cmds == [
        ["sysctl", "-qw", "net.ipv4.conf.all.rp_filter=0"],
        ["sysctl", "-qw", "net.ipv4.conf.ue1-eth0.rp_filter=0"],
        ["sysctl", "-qw", "net.ipv4.conf.ue1-eth0.force_igmp_version=2"],
        ["ip", "route", "replace", "224.0.0.0/4", "dev", "ue1-eth0"],
    ]

    ap = ApZoneSpec(
        ap_id=1,
        name="ap1",
        edge_switch="s2",
        air_rate_mbps=32.0,
        air_delay_ms=0.8,
        air_burst_bytes=32768,
        air_latency_ms=50.0,
    )
    tc_cmds = build_ap_air_qdisc_commands("s2-eth2", ap)
    assert tc_cmds == [
        [
            "tc",
            "qdisc",
            "replace",
            "dev",
            "s2-eth2",
            "root",
            "handle",
            "1:",
            "tbf",
            "rate",
            "32mbit",
            "burst",
            "32768",
            "latency",
            "50ms",
        ],
        [
            "tc",
            "qdisc",
            "replace",
            "dev",
            "s2-eth2",
            "parent",
            "1:1",
            "handle",
            "10:",
            "netem",
            "delay",
            "0.800ms",
        ],
    ]

    ovs_flood = build_ovs_bridge_commands("s2", igmp_snooping=False, rstp_enabled=False, trunk_ports_towards_tx=["s2-eth1"])
    assert ["ovs-vsctl", "set-fail-mode", "s2", "standalone"] in ovs_flood
    assert ["ovs-vsctl", "set", "Bridge", "s2", "rstp_enable=false"] in ovs_flood
    assert ["ovs-vsctl", "set", "Bridge", "s2", "mcast_snooping_enable=false"] in ovs_flood

    ovs_snoop = build_ovs_bridge_commands("s2", igmp_snooping=True, rstp_enabled=True, trunk_ports_towards_tx=["s2-eth1"])
    assert ["ovs-vsctl", "set", "Bridge", "s2", "rstp_enable=true"] in ovs_snoop
    assert [
        "ovs-vsctl",
        "set",
        "Bridge",
        "s2",
        "mcast_snooping_enable=true",
        "other_config:mcast-snooping-disable-flood-unregistered=true",
    ] in ovs_snoop
    assert [
        "ovs-vsctl",
        "set",
        "Port",
        "s2-eth1",
        "other_config:mcast-snooping-flood-reports=true",
    ] in ovs_snoop


def test_physical_nic_ethtool_command_builder() -> None:
    """Test 6: Physical AP validation and ethtool offload-disable command generation."""
    topo = TopologyConfig(
        name="phys_ap",
        switches=[SwitchSpec("s1", "0000000000000001")],
        links=[],
        ap_zones=[ApZoneSpec(ap_id=1, name="ap_phys", edge_switch="s1", mode="physical", physical_nic="enp3s0")],
    )
    topo.validate()
    cmds = build_physical_nic_commands("enp3s0")
    assert cmds == [
        ["ip", "link", "set", "dev", "enp3s0", "up", "promisc", "on"],
        ["ethtool", "-K", "enp3s0", "gro", "off", "gso", "off", "tso", "off", "lro", "off"],
    ]


def test_summary_aggregator_table_and_csv() -> None:
    """Test 7: Aggregate mock tx, rx, and iperf3 JSONs into CSV, JSON, and ASCII table."""
    topo = make_preset_topology("tree_3sw", ues_per_ap=1, enable_unicast=True)
    workdir = _make_shm_workdir("agg")
    try:
        (workdir / "tx_summary.json").write_text(
            json.dumps(
                {
                    "flow_id": 1,
                    "total_pkts": 3800,
                    "avg_udp_mbps": 4.0,
                }
            ),
            encoding="utf-8",
        )
        (workdir / "rx_ue1_summary.json").write_text(
            json.dumps(
                {
                    "ue_id": 1,
                    "unique_rx_pkts": 3762,
                    "expected_pkts": 3800,
                    "lost_pkts": 38,
                    "pkt_delivery_ratio": 0.99,
                    "pre_fec_loss_rate": 0.01,
                    "frame_delivery_ratio": 0.985,
                    "keyframes_observed": 10,
                    "keyframes_complete": 10,
                    "goodput_mbps": 3.96,
                    "b_max": 3,
                    "b_mean": 1.52,
                    "p_ok_to_loss": 0.0067,
                    "p_loss_to_loss": 0.3333,
                    "one_way_us_p50": 1250.0,
                    "one_way_us_p99": 2850.0,
                    "jitter_us": 140.0,
                    "last_rx_dscp": 32,
                    "sock_ovfl_drops": 0,
                }
            ),
            encoding="utf-8",
        )
        (workdir / "rx_ue2_summary.json").write_text(
            json.dumps(
                {
                    "ue_id": 2,
                    "unique_rx_pkts": 3116,
                    "expected_pkts": 3800,
                    "lost_pkts": 684,
                    "pkt_delivery_ratio": 0.82,
                    "pre_fec_loss_rate": 0.18,
                    "frame_delivery_ratio": 0.72,
                    "keyframes_observed": 10,
                    "keyframes_complete": 6,
                    "goodput_mbps": 3.28,
                    "b_max": 11,
                    "b_mean": 3.45,
                    "p_ok_to_loss": 0.062,
                    "p_loss_to_loss": 0.714,
                    "one_way_us_p50": 1350.0,
                    "one_way_us_p99": 4120.0,
                    "jitter_us": 290.0,
                    "last_rx_dscp": 32,
                    "sock_ovfl_drops": 0,
                }
            ),
            encoding="utf-8",
        )
        # Test primary end.sum_received path and fallback end.sum_sent path
        (workdir / "iperf_ap1.json").write_text(
            json.dumps({"end": {"sum_received": {"bits_per_second": 24500000.0}}}),
            encoding="utf-8",
        )
        (workdir / "iperf_ap2.json").write_text(
            json.dumps({"end": {"sum_sent": {"bits_per_second": 19250000.0}}}),
            encoding="utf-8",
        )

        res = aggregate_phase1_results(topo, workdir, run_id="test_run", dry_run=False)
        csv_path = Path(res["csv_path"])
        json_path = Path(res["json_path"])
        assert csv_path.is_file()
        assert json_path.is_file()

        with csv_path.open("r", encoding="utf-8") as fh:
            reader = list(csv.DictReader(fh))
        assert list(reader[0].keys()) == PHASE1_CSV_COLUMNS
        assert len(reader) == 2
        assert reader[0]["ue_name"] == "ue1"
        assert float(reader[0]["ap_unicast_tcp_mbps"]) == pytest.approx(24.5, rel=1e-4)
        assert float(reader[1]["ap_unicast_tcp_mbps"]) == pytest.approx(19.25, rel=1e-4)
        assert float(reader[1]["keyframe_delivery_ratio"]) == pytest.approx(0.6, rel=1e-4)

        table = res["table_text"]
        assert "ap1" in table and "ap2" in table
        assert "ue1" in table and "ue2" in table
        assert "24.50" in table and "19.25" in table
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def test_cli_dry_run_preflight_execution() -> None:
    """Test 8: Run `--preset tia942_6sw --with-iperf3 --dry-run` end-to-end with localhost Tx->Rx."""
    workdir = _make_shm_workdir("cli_dry_run")
    try:
        script_path = TESTBED_ROOT / "scripts" / "run_phase1_baseline.py"
        cmd = [
            sys.executable,
            str(script_path),
            "--preset",
            "tia942_6sw",
            "--with-iperf3",
            "--pcap",
            "--out-dir",
            str(workdir),
            "--dry-run",
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        assert proc.returncode == 0, f"stderr={proc.stderr}\nstdout={proc.stdout}"
        assert "[DRY-RUN PASS]" in proc.stdout

        eff_path = workdir / "topology_effective.json"
        plan_path = workdir / "dry_run_plan.json"
        assert eff_path.is_file()
        assert plan_path.is_file()

        eff_topo = TopologyConfig.load_json(eff_path)
        assert eff_topo.name == "tia942_6sw"

        plan = json.loads(plan_path.read_text(encoding="utf-8"))
        assert plan["effective_rstp"] is True
        assert plan["preflight_localhost"]["passed"] is True
        assert plan["preflight_localhost"]["sent_pkts"] > 0
        assert (
            plan["preflight_localhost"]["unique_rx_pkts"]
            == plan["preflight_localhost"]["sent_pkts"]
        )
        assert plan["preflight_localhost"]["lost_pkts"] == 0

        # Verify per-AP iperf3 server/client ports (5201, 5202) and -R downlink flag
        iperf_flat = [" ".join(c) for c in plan["iperf_cmds"]]
        assert any("-s" in c and "-p 5201" in c for c in iperf_flat)
        assert any("-s" in c and "-p 5202" in c for c in iperf_flat)
        assert any("-c" in c and "-p 5201" in c and " -R " in f" {c} " for c in iperf_flat)
        assert any("-c" in c and "-p 5202" in c and " -R " in f" {c} " for c in iperf_flat)
        assert plan["pcap_cmd"] and "tx_multicast.pcap" in " ".join(plan["pcap_cmd"])
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def _ipv4_header_checksum(hdr: bytes) -> int:
    if len(hdr) % 2 == 1:
        hdr += b"\x00"
    total = 0
    for i in range(0, len(hdr), 2):
        total += (hdr[i] << 8) + hdr[i + 1]
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return (~total) & 0xFFFF


def _wrap_eth_ipv4_udp(payload: bytes, src_port: int = 40001, dst_port: int = 5001) -> bytes:
    eth = bytes.fromhex("01005e4001010200000000010800")
    udp_len = 8 + len(payload)
    ip_total = 20 + udp_len
    ip_no_cksum = struct.pack(
        "!BBHHHBBH4s4s",
        0x45,
        0x00,
        ip_total,
        1,
        0,
        8,
        17,
        0,
        socket.inet_aton("10.1.0.10"),
        socket.inet_aton("239.192.1.1"),
    )
    cksum = _ipv4_header_checksum(ip_no_cksum)
    ip_hdr = ip_no_cksum[:10] + struct.pack("!H", cksum) + ip_no_cksum[12:]
    udp_hdr = struct.pack("!HHHH", src_port, dst_port, udp_len, 0)
    return eth + ip_hdr + udp_hdr + payload


def _capture_loopback_tx_packets(profile: str, duration_sec: float) -> list[bytes]:
    tx_bin = TESTBED_ROOT / "build-x86_64" / "udp_tx_app"
    assert tx_bin.is_file()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    sock.settimeout(2.0)
    port = sock.getsockname()[1]

    proc = subprocess.Popen(
        [
            str(tx_bin),
            "--dst-ip",
            "127.0.0.1",
            "--dst-port",
            str(port),
            "--profile",
            profile,
            "--rate-mbps",
            "2.0",
            "--pkt-bytes",
            "1316",
            "--fps",
            "30",
            "--gop",
            "15",
            "--duration-sec",
            str(duration_sec),
            "--stats-csv",
            "none",
            "--quiet",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    pkts: list[bytes] = []
    try:
        while True:
            try:
                data, _addr = sock.recvfrom(65535)
                pkts.append(data)
            except socket.timeout:
                break
            if proc.poll() is not None:
                # Drain any remaining queued datagrams non-blocking
                sock.settimeout(0.05)
                while True:
                    try:
                        data, _addr = sock.recvfrom(65535)
                        pkts.append(data)
                    except socket.timeout:
                        break
                break
        _out, err = proc.communicate(timeout=5.0)
        assert proc.returncode == 0, err.decode("utf-8", errors="replace")
    finally:
        sock.close()
    return pkts


def test_wireshark_lua_and_sample_pcap() -> None:
    """Test 9: Generate real sample pcap from udp_tx_app (CBR+VBR_VIDEO), check Lua dissector & r2q."""
    fabric_src = (TESTBED_ROOT / "python" / "mininet_fabric.py").read_text(encoding="utf-8")
    assert "r2q=max(10, int(lk.bw_mbps // 10))" in fabric_src

    lua_path = TESTBED_ROOT / "wireshark" / "sdn_rtp_probe.lua"
    assert lua_path.is_file()
    lua_src = lua_path.read_text(encoding="utf-8")
    for required_tok in (
        'Proto("sdn_rtp_ext"',
        'Proto("sdn_rtp"',
        "0x5344",
        "sdn_rtp.adu_crc32",
        "sdn_rtp.crc_status",
        'register_heuristic("udp"',
    ):
        assert required_tok in lua_src

    installed_plugin = Path.home() / ".local/lib/wireshark/plugins/4.2/sdn_rtp_probe.lua"
    assert installed_plugin.exists()

    cbr_pkts = _capture_loopback_tx_packets("cbr", 0.20)
    vbr_pkts = _capture_loopback_tx_packets("vbr_video", 0.25)
    assert len(cbr_pkts) >= 5
    assert len(vbr_pkts) >= 5

    # Verify wire headers match 0x5344 and PT 96 (CBR) / 97 (VBR_VIDEO)
    assert (cbr_pkts[0][1] & 0x7F) == 96
    assert struct.unpack("!H", cbr_pkts[0][12:14])[0] == 0x5344
    assert (vbr_pkts[0][1] & 0x7F) == 97
    assert struct.unpack("!H", vbr_pkts[0][12:14])[0] == 0x5344

    sample_pcap = Path("/dev/shm/sdn_fec_testbed/sample_sdn_rtp_probe.pcap")
    sample_pcap.parent.mkdir(parents=True, exist_ok=True)
    now_s = int(time.time())
    with sample_pcap.open("wb") as fh:
        fh.write(struct.pack("<IHHIIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, 1))
        for idx, pkt in enumerate(cbr_pkts[:10] + vbr_pkts[:10]):
            frame = _wrap_eth_ipv4_udp(pkt, src_port=40001, dst_port=5001)
            fh.write(struct.pack("<IIII", now_s, idx * 5000, len(frame), len(frame)))
            fh.write(frame)

    raw_pcap = sample_pcap.read_bytes()
    assert raw_pcap[:4] == b"\xd4\xc3\xb2\xa1"
    assert len(raw_pcap) > 24 + 20 * 42
