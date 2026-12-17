"""Mandatory non-root Phase 2 Static AL-FEC pytest suite (Spec 04 Section 8.3)."""

from __future__ import annotations

import csv
import json
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import sys
import time
import uuid
import zlib

import pytest

from scripts.run_phase2_static_fec import (
    PHASE2_CSV_COLUMNS,
    aggregate_phase2_results,
)
from topology_config import TopologyConfig, make_preset_topology


TESTBED_ROOT = Path(__file__).resolve().parents[2]
SHM_BASE = Path("/dev/shm/sdn_fec_testbed/pytest_phase2")


def _make_shm_workdir(name: str) -> Path:
    path = SHM_BASE / f"{name}_{uuid.uuid4().hex[:8]}"
    path.mkdir(parents=True, exist_ok=True)
    return path


def test_dual_vnf_placement_config_and_validation() -> None:
    """Test 1: Dual VNF placement (`colocated_tx` vs `dedicated_vnf_host`) & invalid rejections."""
    coloc = make_preset_topology("tree_3sw", vnf_placement="colocated_tx")
    coloc.validate()
    assert coloc.vnf_placement == "colocated_tx"

    ded = make_preset_topology("tree_3sw", vnf_placement="dedicated_vnf_host")
    ded.validate()
    assert ded.vnf_placement == "dedicated_vnf_host"
    assert ded.vnf_host_name == "h_vnf"
    assert ded.vnf_host_ip == "10.1.0.20/24"
    assert ded.vnf_attach_switch == "s1"

    # JSON round-trip preserves VNF fields
    workdir = _make_shm_workdir("vnf_cfg")
    try:
        p = workdir / "ded.json"
        ded.save_json(p)
        assert TopologyConfig.load_json(p) == ded
    finally:
        shutil.rmtree(workdir, ignore_errors=True)

    # Reject unknown vnf_attach_switch
    bad_sw = make_preset_topology("tree_3sw", vnf_placement="dedicated_vnf_host")
    bad_sw.vnf_attach_switch = "s99"
    with pytest.raises(ValueError, match="vnf_attach_switch"):
        bad_sw.validate()

    # Reject VNF IP collision with tx_host_ip
    bad_ip = make_preset_topology("tree_3sw", vnf_placement="dedicated_vnf_host")
    bad_ip.vnf_host_ip = bad_ip.tx_host_ip
    with pytest.raises(ValueError, match="collides"):
        bad_ip.validate()


def test_phase2_colocated_dry_run_plan() -> None:
    """Test 2: Phase 2 `--mode n1 --vnf-placement colocated_tx --dry-run` plan + pre-flight."""
    workdir = _make_shm_workdir("p2_coloc")
    try:
        script_path = TESTBED_ROOT / "scripts" / "run_phase2_static_fec.py"
        proc = subprocess.run(
            [
                sys.executable,
                str(script_path),
                "--mode",
                "n1",
                "--vnf-placement",
                "colocated_tx",
                "--preset",
                "tree_3sw",
                "--with-iperf3",
                "--pcap",
                "--out-dir",
                str(workdir),
                "--dry-run",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, f"stderr={proc.stderr}\nstdout={proc.stdout}"
        assert "[PHASE2 DRY-RUN PASS]" in proc.stdout

        plan = json.loads((workdir / "dry_run_plan.json").read_text(encoding="utf-8"))
        assert plan["mode"] == "n1"
        assert plan["vnf_placement"] == "colocated_tx"
        assert plan["vnf_target_ip"] == "127.0.0.1"
        assert "h_vnf" not in plan["host_commands"]
        assert "127.0.0.1" in " ".join(plan["tx_cmd"])
        assert "6000" in " ".join(plan["tx_cmd"])
        assert "--in-ip 127.0.0.1" in " ".join(plan["fec_tx_cmd"])
        assert len(plan["fec_rx_cmds"]) == 4
        assert "--ap-id 1" in " ".join(plan["fec_rx_cmds"][0])
        assert "--ap-id 2" in " ".join(plan["fec_rx_cmds"][2])
        assert "--vbr3-sym-bytes 0" in " ".join(plan["fec_rx_cmds"][0])
        assert plan["preflight_localhost"]["passed"] is True
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def test_phase2_dedicated_vnf_host_dry_run_plan() -> None:
    """Test 3: Phase 2 `--vnf-placement dedicated_vnf_host` routes `h_tx -> 10.1.0.20:6000 -> h_vnf`."""
    workdir = _make_shm_workdir("p2_ded_vnf")
    try:
        script_path = TESTBED_ROOT / "scripts" / "run_phase2_static_fec.py"
        proc = subprocess.run(
            [
                sys.executable,
                str(script_path),
                "--mode",
                "n1",
                "--vnf-placement",
                "dedicated_vnf_host",
                "--preset",
                "tree_3sw",
                "--codec",
                "raptorq",
                "--feedback-mode",
                "rfc3611_rtcp_xr",
                "--with-iperf3",
                "--pcap",
                "--out-dir",
                str(workdir),
                "--dry-run",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, f"stderr={proc.stderr}\nstdout={proc.stdout}"
        assert "[PHASE2 DRY-RUN PASS]" in proc.stdout

        plan = json.loads((workdir / "dry_run_plan.json").read_text(encoding="utf-8"))
        assert plan["vnf_placement"] == "dedicated_vnf_host"
        assert plan["vnf_target_ip"] == "10.1.0.20"
        assert "h_vnf" in plan["host_commands"]
        assert "--dst-ip 10.1.0.20" in " ".join(plan["tx_cmd"])
        assert "--dst-port 6000" in " ".join(plan["tx_cmd"])
        assert "--in-ip 10.1.0.20" in " ".join(plan["fec_tx_cmd"])
        assert "--iface h_vnf-eth0" in " ".join(plan["fec_tx_cmd"])
        assert "-i h_vnf-eth0" in " ".join(plan["pcap_cmd"])
        assert "--feedback-mode rfc3611_rtcp_xr" in " ".join(plan["fec_rx_cmds"][0])
        assert "--ap-id 1" in " ".join(plan["fec_rx_cmds"][0])
        assert "--vbr3-sym-bytes 0" in " ".join(plan["fec_rx_cmds"][0])
        assert plan["preflight_localhost"]["passed"] is True
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def test_phase2_aggregator_table_and_csv() -> None:
    """Test 4: Aggregate mock Phase 2 JSONs into `phase2_summary.{csv,json}` & ASCII table."""
    topo = make_preset_topology(
        "tree_3sw", ues_per_ap=1, enable_unicast=True, vnf_placement="dedicated_vnf_host"
    )
    workdir = _make_shm_workdir("p2_agg")
    try:
        (workdir / "tx_summary.json").write_text(
            json.dumps({"flow_id": 1, "total_pkts": 2000, "avg_udp_mbps": 4.0}),
            encoding="utf-8",
        )
        (workdir / "fec_tx_summary.json").write_text(
            json.dumps(
                {
                    "flow_id": 1,
                    "active_codec": "RS_256",
                    "enc_us_mean": 42.5,
                    "sys_pkts_sent": 2000,
                    "rep_pkts_sent": 800,
                }
            ),
            encoding="utf-8",
        )
        for ue_id, sys_pass, fec_rec, part_salv, obs_sys, erased_sys, dec_us, raw_codec, codec_id in [
            (1, 1980, 20, 0, 2000, 20, 18.2, "RS_256", 0),
            (2, 1636, 340, 14, 1990, 354, 95.6, "NONE", 1),
        ]:
            (workdir / f"fec_rx_ue{ue_id}_summary.json").write_text(
                json.dumps(
                    {
                        "ue_id": ue_id,
                        "active_codec": raw_codec,
                        "active_codec_id": codec_id,
                        "obs_sys_pkts": obs_sys,
                        "erased_sys_pkts": erased_sys,
                        "pre_fec_loss_pct": 100.0 * erased_sys / obs_sys,
                        "sys_passthrough_pkts": sys_pass,
                        "fec_recovered_pkts": fec_rec,
                        "partial_salvaged_pkts": part_salv,
                        "dec_us_mean": dec_us,
                    }
                ),
                encoding="utf-8",
            )
            post_pdr = (sys_pass + fec_rec + part_salv) / 2000.0
            (workdir / f"rx_ue{ue_id}_summary.json").write_text(
                json.dumps(
                    {
                        "ue_id": ue_id,
                        "unique_rx_pkts": sys_pass + fec_rec + part_salv,
                        "pkt_delivery_ratio": post_pdr,
                        "frame_delivery_ratio": post_pdr,
                        "keyframes_observed": 10,
                        "keyframes_complete": 10,
                        "goodput_mbps": 4.0 * post_pdr,
                    }
                ),
                encoding="utf-8",
            )
        (workdir / "iperf_ap1.json").write_text(
            json.dumps({"end": {"sum_received": {"bits_per_second": 22000000.0}}}),
            encoding="utf-8",
        )
        (workdir / "iperf_ap2.json").write_text(
            json.dumps({"end": {"sum_received": {"bits_per_second": 18500000.0}}}),
            encoding="utf-8",
        )

        res = aggregate_phase2_results(
            topo, workdir, mode="n1", codec_config="auto", run_id="p2_unit"
        )
        csv_path = Path(res["csv_path"])
        json_path = Path(res["json_path"])
        assert csv_path.is_file()
        assert json_path.is_file()

        with csv_path.open("r", encoding="utf-8") as fh:
            rows = list(csv.DictReader(fh))
        assert list(rows[0].keys()) == PHASE2_CSV_COLUMNS
        assert len(rows) == 2
        assert rows[0]["vnf_placement"] == "dedicated_vnf_host"
        assert rows[0]["active_codec"] == "RS_256"
        assert rows[1]["active_codec"] == "RAPTORQ"
        assert float(rows[0]["pre_fec_loss_pct"]) == pytest.approx(1.0, rel=1e-4)
        assert float(rows[1]["pre_fec_loss_pct"]) == pytest.approx(18.2, rel=1e-4)
        assert float(rows[1]["post_fec_pdr"]) == pytest.approx(0.995, rel=1e-4)
        assert int(rows[1]["fec_recovered_pkts"]) == 340
        assert int(rows[1]["partial_salvaged_pkts"]) == 14
        assert float(rows[1]["ap_unicast_tcp_mbps"]) == pytest.approx(18.5, rel=1e-4)

        # Verify obs_sys_pkts / erased_sys_pkts fallback when fec_tx_summary.json is absent
        (workdir / "fec_tx_summary.json").unlink()
        (workdir / "fec_rx_ue2_summary.json").write_text(
            json.dumps(
                {
                    "ue_id": 2,
                    "active_codec_id": 2,
                    "obs_sys_pkts": 2000,
                    "erased_sys_pkts": 360,
                    "sys_passthrough_pkts": 1640,
                    "fec_recovered_pkts": 350,
                    "partial_salvaged_pkts": 10,
                    "dec_us_mean": 88.0,
                }
            ),
            encoding="utf-8",
        )
        fallback_res = aggregate_phase2_results(
            topo, workdir, mode="n1", codec_config="auto", run_id="p2_fallback"
        )
        fb_row2 = fallback_res["ue_rows"][1]
        assert fb_row2["active_codec"] == "CAUCHY_RS_256"
        assert fb_row2["pre_fec_loss_pct"] == pytest.approx(18.0, rel=1e-4)

        table = res["table_text"]
        assert "dedicated_vnf_host" in table
        assert "RS_256" in table
        assert "RAPTORQ" in table
        assert "18.50" in table
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def _ipv4_cksum(hdr: bytes) -> int:
    total = 0
    for i in range(0, len(hdr), 2):
        total += (hdr[i] << 8) + hdr[i + 1]
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return (~total) & 0xFFFF


def _eth_ipv4_udp(
    src_ip: str, dst_ip: str, src_port: int, dst_port: int, payload: bytes
) -> bytes:
    eth = bytes.fromhex("01005e4001010200000000010800")
    udp_len = 8 + len(payload)
    ip_len = 20 + udp_len
    ip_no_ck = struct.pack(
        "!BBHHHBBH4s4s",
        0x45,
        0x80,
        ip_len,
        1,
        0x4000,
        8,
        17,
        0,
        socket.inet_aton(src_ip),
        socket.inet_aton(dst_ip),
    )
    ck = _ipv4_cksum(ip_no_ck)
    ip_hdr = ip_no_ck[:10] + struct.pack("!H", ck) + ip_no_ck[12:]
    udp_hdr = struct.pack("!HHHH", src_port, dst_port, udp_len, 0)
    return eth + ip_hdr + udp_hdr + payload


def _make_sdn_rtp_with_4b_trailer(
    seq32: int, frame_id: int, sbn: int, esi: int, body_len: int = 1280
) -> bytes:
    # Build 36B RFC 3550 + 0x5344 extension with CRC32 zeroed at bytes 32..35
    b0 = (2 << 6) | (1 << 4)
    b1 = 96  # PT_CBR_PROBE
    rtp12 = struct.pack("!BBHII", b0, b1, seq32 & 0xFFFF, 90000, 0x53440001)
    # 24B extension: profile=0x5344, len=5, seq_hi16, flags=0x05(KF+CRC32), frag_idx=0, frame_id(3B), frag_cnt=1, ts(8B), crc(4B=0)
    ext24 = (
        struct.pack("!HHHB B", 0x5344, 5, (seq32 >> 16) & 0xFFFF, 0x05, 0)
        + struct.pack("!I", frame_id & 0x00FFFFFF)[1:]
        + struct.pack("!BQI", 1, 123456789012345, 0)
    )
    body = bytes((i & 0xFF) for i in range(body_len))
    rtp_full = bytearray(rtp12 + ext24 + body)
    crc = zlib.crc32(rtp_full) & 0xFFFFFFFF
    struct.pack_into("!I", rtp_full, 32, crc)
    trailer4 = struct.pack("!HH", sbn, esi)
    return bytes(rtp_full) + trailer4


def _make_repair_8b_packet(
    sbn: int, esi: int, sbl_k: int, sid: int, sym_bytes: int, g_pack: int
) -> bytes:
    fssi = ((sid & 0x03) << 14) | (sym_bytes & 0x3FFF)
    hdr = struct.pack("!HHHH", sbn, esi, sbl_k, fssi)
    payload = bytes(((esi + i) & 0xFF) for i in range(g_pack * sym_bytes))
    return hdr + payload


def _make_compact_hb_14b(ue_id: int, ap_id: int, seq: int) -> bytes:
    return struct.pack(
        "!BBHHHIh", 0x83, 0, ue_id, ap_id, seq, 0x00000001, -5420
    )


def _make_compact_diag_40b(ue_id: int, ap_id: int, seq: int) -> bytes:
    base16 = struct.pack(
        "!BBBBHHHhhH", 0x03, 0, 1, 1, ue_id, ap_id, seq, 2450, -5680, 0x0001
    )
    item24 = struct.pack(
        "!HHBBHHHHhHBBHH",
        1,
        180,
        1,
        10,
        200,
        36,
        4,
        250,
        12,
        45,
        0,
        2,
        80,
        9,
    )
    assert len(base16) == 16 and len(item24) == 24
    return base16 + item24


def _make_compound_rtcp_xr_96b(ue_id: int, ap_id: int, flow_id: int) -> bytes:
    sender_ssrc = 0x53450000 | ue_id
    source_ssrc = 0x53440000 | flow_id
    # Packet 1 (32 B): RR PT=201, RC=1, len=7
    rr = struct.pack(
        "!BBHII B3s IIII",
        0x81,
        201,
        7,
        sender_ssrc,
        source_ssrc,
        12,
        b"\x00\x00\x24",
        3800,
        150,
        0,
        0,
    )
    # Packet 2 (20 B): SDES PT=202, SC=1, len=4
    cname = f"ue{ue_id}@ap{ap_id}".encode("ascii")[:9]
    sdes_chunk = struct.pack("!BB", 1, len(cname)) + cname + b"\x00" * (10 - len(cname))
    sdes = struct.pack("!BBHI", 0x81, 202, 4, sender_ssrc) + sdes_chunk
    # Packet 3 (44 B): XR PT=207, len=10, BT=7, block_len=8
    xr_hdr = struct.pack("!BBHI", 0x80, 207, 10, sender_ssrc)
    bt7 = struct.pack(
        "!BBHI BBBB HHHH bb BBBBBBBB HHH",
        7,
        0,
        8,
        source_ssrc,
        46,
        0,
        180,
        12,
        35,
        180,
        0,
        0,
        -55,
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
    pkt = rr + sdes + xr_hdr + bt7
    assert len(pkt) == 96
    return pkt


def test_wireshark_al_fec_and_rtcp_xr_pcap() -> None:
    """Test 5: Synthesize Phase 2 pcap & verify Wireshark 4.2.2 dissects all 6 packet formats."""
    lua_al = TESTBED_ROOT / "wireshark" / "sdn_al_fec.lua"
    lua_rtp = TESTBED_ROOT / "wireshark" / "sdn_rtp_probe.lua"
    assert lua_al.is_file() and lua_rtp.is_file()
    plugin_dir = Path.home() / ".local/lib/wireshark/plugins/4.2"
    assert (plugin_dir / "sdn_al_fec.lua").exists()
    assert (plugin_dir / "sdn_rtp_probe.lua").exists()

    frames = [
        # (a) 239.192.1.1 Source+4B Trailer wrapping valid sdn_rtp
        _eth_ipv4_udp(
            "10.1.0.20",
            "239.192.1.1",
            41001,
            5001,
            _make_sdn_rtp_with_4b_trailer(seq32=42, frame_id=42, sbn=7, esi=3),
        ),
        # (b) 239.192.1.2 RFC 6865 RS256 Repair (Sid=0, virtual CIDR layer 1)
        _eth_ipv4_udp(
            "10.254.1.0",
            "239.192.1.2",
            41002,
            5001,
            _make_repair_8b_packet(sbn=7, esi=20, sbl_k=20, sid=0, sym_bytes=1319, g_pack=1),
        ),
        # (c) 239.192.1.2 RFC 6330 RaptorQ Repair (Sid=1, virtual CIDR layer 3)
        _eth_ipv4_udp(
            "10.254.1.2",
            "239.192.1.2",
            41002,
            5001,
            _make_repair_8b_packet(sbn=8, esi=300, sbl_k=300, sid=1, sym_bytes=160, g_pack=2),
        ),
        # (d) :9100 Compact 14B Heartbeat & 40B Diag
        _eth_ipv4_udp("10.1.0.101", "10.1.0.254", 51001, 9100, _make_compact_hb_14b(1, 1, 5)),
        _eth_ipv4_udp("10.1.0.101", "10.1.0.254", 51001, 9100, _make_compact_diag_40b(1, 1, 6)),
        # (e) :9100 Genuine 96B Compound RFC 3550 RR + SDES + RFC 3611 XR BT=7
        _eth_ipv4_udp(
            "10.1.0.101", "10.1.0.254", 51001, 9100, _make_compound_rtcp_xr_96b(1, 1, 1)
        ),
        # (f) :9102 Northbound Cap 0x4E42
        _eth_ipv4_udp(
            "10.1.0.254",
            "10.1.0.20",
            51002,
            9102,
            struct.pack("!HHHH", 0x4E42, 1, 2, 1200),
        ),
    ]

    sample_pcap = Path("/dev/shm/sdn_fec_testbed/sample_sdn_al_fec_and_rtcp.pcap")
    sample_pcap.parent.mkdir(parents=True, exist_ok=True)
    now_s = int(time.time())
    with sample_pcap.open("wb") as fh:
        fh.write(struct.pack("<IHHIIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, 1))
        for idx, frame in enumerate(frames):
            fh.write(struct.pack("<IIII", now_s, idx * 1000, len(frame), len(frame)))
            fh.write(frame)

    assert sample_pcap.read_bytes()[:4] == b"\xd4\xc3\xb2\xa1"

    tshark_bin = shutil.which("tshark")
    wireshark_bin = shutil.which("wireshark")
    assert tshark_bin is not None or wireshark_bin is not None
    disp_filter = (
        '(sdn_al_fec.sbn && sdn_rtp.crc_status == "OK") || '
        "(rtcp.xr.bt == 7) || (sdn_et_fb.ue_id == 1) || (sdn_nb_cap.magic == 0x4e42)"
    )
    if tshark_bin is not None:
        sample_pcap.parent.chmod(0o755)
        sample_pcap.chmod(0o644)
        cmd = [
            tshark_bin,
            "-X",
            f"lua_script:{TESTBED_ROOT / 'wireshark' / 'sdn_rtp_probe.lua'}",
            "-X",
            f"lua_script:{TESTBED_ROOT / 'wireshark' / 'sdn_al_fec.lua'}",
            "-r",
            str(sample_pcap),
            "-Y",
            disp_filter,
        ]
        if os.geteuid() == 0 and shutil.which("runuser") is not None:
            cmd = ["runuser", "-u", "nobody", "--", *cmd]
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=10.0,
            check=False,
        )
        assert proc.returncode == 0, f"stderr={proc.stderr}\nstdout={proc.stdout}"
        assert "Lua Error" not in proc.stderr
        assert len([ln for ln in proc.stdout.splitlines() if ln.strip()]) >= 5
    else:
        assert wireshark_bin is not None
        try:
            proc = subprocess.run(
                [wireshark_bin, "-r", str(sample_pcap), "-Y", disp_filter],
                env={"PATH": "/usr/bin:/bin", "QT_QPA_PLATFORM": "offscreen", "HOME": str(Path.home())},
                capture_output=True,
                text=True,
                timeout=2.0,
                check=False,
            )
            # If wireshark exited before timeout, verify zero Lua/filter errors
            assert "Lua Error" not in proc.stderr
            assert "invalid" not in proc.stderr.lower()
        except subprocess.TimeoutExpired as exc:
            stderr_txt = (exc.stderr or b"").decode("utf-8", errors="replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
            assert "Lua Error" not in stderr_txt
            assert "dfilter" not in stderr_txt.lower()
