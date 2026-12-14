#!/usr/bin/env python3
"""App 6: Pure OpenStack os-ken 5.0.0 OpenFlow 1.3 SDN Multicast AL-FEC Controller."""

from __future__ import annotations

import argparse
import csv
from dataclasses import dataclass, field
import heapq
import ipaddress
import json
import os
from pathlib import Path
import signal
import socket
import struct
import sys
import time
from typing import Any, Optional

from os_ken import cfg
from os_ken.base import app_manager
from os_ken.controller import ofp_event
from os_ken.controller.handler import (
    CONFIG_DISPATCHER,
    DEAD_DISPATCHER,
    MAIN_DISPATCHER,
    set_ev_cls,
)
from os_ken.lib import hub
from os_ken.lib.dpid import dpid_to_str
from os_ken.lib.packet import arp, ethernet, igmp, ipv4, lldp, packet
from os_ken.ofproto import ofproto_v1_3, ofproto_v1_3_parser
from os_ken.topology.switches import LLDPPacket

_THIS_DIR = str(Path(__file__).resolve().parent)
if _THIS_DIR not in sys.path:
    sys.path.insert(0, _THIS_DIR)

from nonsdn_n2plus_adapter import NORTHBOUND_GATE_SOURCE, pack_northbound_cap_8b
from v3_control_bridge import (
    ApSubscription,
    ControllerParams,
    DomainAirtime,
    FlowConfig,
    FlowTxCapDecision,
    LayerScheduleKind,
    PairDecision,
    PrefixRuleSpec,
    RuleCompressionMode,
    UeRecord,
    V3ControlCore,
    compile_aligned_cidr_prefixes,
    compile_exact_per_layer,
    compile_unaligned_dyadic_cover,
    make_aligned_ipv4_base,
    parse_admin_codec_policy,
    parse_layer_schedule_kind,
    parse_rule_compression_mode,
)


ETH_TYPE_LLDP = 0x88CC
ETH_TYPE_IPV4 = 0x0800
ETH_TYPE_ARP = 0x0806
IPPROTO_IGMP = 2
IPPROTO_UDP = 17

CONF = cfg.CONF


@dataclass
class DiscoveredLink:
    src_dpid: int
    src_port: int
    dst_dpid: int
    dst_port: int
    cost: float = 1.0
    last_seen_sec: float = 0.0


@dataclass
class HostLocation:
    dpid: int
    port_no: int
    mac: str
    ip: Optional[str] = None
    last_seen_sec: float = 0.0


@dataclass
class SwitchFlowModPlan:
    dpid: int
    new_gen_bit: int
    old_gen_bit: int
    is_update: bool
    digest: str
    add_msgs: list[Any] = field(default_factory=list)
    del_msgs: list[Any] = field(default_factory=list)
    rule_count: int = 0


def _parse_dpid(val: Any) -> int:
    if isinstance(val, int):
        return val
    s = str(val).strip().lower()
    if s.startswith("0x"):
        return int(s, 16)
    if all(c in "0123456789abcdef" for c in s) and len(s) >= 8:
        return int(s, 16)
    return int(s)


def _is_multicast_ip(ip_str: str) -> bool:
    try:
        return ipaddress.IPv4Address(ip_str).is_multicast
    except ValueError:
        return False


def _is_group_mac(mac_str: str) -> bool:
    try:
        first_octet = int(mac_str.split(":")[0], 16)
        return (first_octet & 0x01) != 0
    except (ValueError, IndexError):
        return False


def _format_cookie_hex(cookie: int) -> str:
    return f"0x{cookie & 0xFFFFFFFFFFFFFFFF:016x}"


class SdnFecController(app_manager.OSKenApp):
    """Pure os-ken OpenFlow 1.3 SDN controller for multi-AP multicast AL-FEC."""

    OFP_VERSION = ofproto_v1_3.OFP_VERSION
    OFP_VERSIONS = [ofproto_v1_3.OFP_VERSION]

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, **kwargs)
        runtime_cfg: dict[str, Any] = dict(kwargs.pop("runtime_config", {}) or {})
        if not runtime_cfg:
            env_json = os.environ.get("SDN_FEC_CTRL_RESOLVED_JSON", "").strip()
            env_file = os.environ.get("SDN_FEC_CTRL_CONFIG", "").strip()
            if env_json:
                runtime_cfg = json.loads(env_json)
            elif env_file and Path(env_file).is_file():
                runtime_cfg = json.loads(Path(env_file).read_text(encoding="utf-8"))

        self.runtime_cfg = runtime_cfg
        self.quiet = bool(runtime_cfg.get("quiet", False))
        self.sdn_mode = int(runtime_cfg.get("sdn_mode", 0))
        self.telemetry_ip = str(runtime_cfg.get("telemetry_ip", "10.1.0.254"))
        self.telemetry_port = int(runtime_cfg.get("telemetry_port", 9101))
        self.cap_dst_port = int(runtime_cfg.get("cap_dst_port", 9102))
        self.lease_refresh_sec = float(runtime_cfg.get("lease_refresh_sec", 1.0))
        self.lldp_interval_sec = float(runtime_cfg.get("lldp_interval_sec", 1.0))
        self.stats_interval_sec = float(runtime_cfg.get("stats_interval_sec", 1.0))
        self.duration_sec = float(runtime_cfg.get("duration_sec", 0.0))
        self.stats_csv = str(
            runtime_cfg.get("stats_csv", "/dev/shm/sdn_fec_testbed/sdn_controller_epochs.csv")
        )
        self.summary_json = str(
            runtime_cfg.get("summary_json", "/dev/shm/sdn_fec_testbed/sdn_controller_summary.json")
        )
        self.enable_background_threads = bool(
            runtime_cfg.get("enable_background_threads", True)
        )

        # Build ControllerParams & FlowConfigs
        l_max = int(runtime_cfg.get("l_max", 8))
        sched_kind = parse_layer_schedule_kind(str(runtime_cfg.get("layer_schedule", "log")))
        comp_mode = parse_rule_compression_mode(
            str(runtime_cfg.get("comp_mode", "aligned_cidr"))
        )
        codec_pol = parse_admin_codec_policy(str(runtime_cfg.get("codec", "auto")))
        self.params = ControllerParams(
            compression_mode=comp_mode,
            egress_rewrite=bool(runtime_cfg.get("egress_rewrite", False)),
            epoch_sec=float(runtime_cfg.get("epoch_sec", 1.0)),
            lookback_win_sec=float(runtime_cfg.get("win_sec", 10.0)),
            stale_timeout_sec=float(runtime_cfg.get("stale_sec", 17.0)),
            hold_sec=float(runtime_cfg.get("hold_sec", 4.0)),
            decay_t90_sec=float(runtime_cfg.get("decay_t90_sec", 8.0)),
            downward_hyst_pkts=int(runtime_cfg.get("downward_hyst_pkts", 2)),
            min_early_epoch_gap_sec=float(runtime_cfg.get("min_emergency_gap_sec", 0.5)),
            mc_phy_rate_mbps=float(runtime_cfg.get("mc_phy_rate_mbps", 19.5)),
            enable_silent_lease_pruning=bool(runtime_cfg.get("silent_lease_pruning", True)),
        )

        raw_flows = runtime_cfg.get("flows")
        if raw_flows:
            self.flows = [
                FlowConfig(
                    flow_id=int(f.get("flow_id", 1)),
                    block_window_sec=float(f.get("block_window_sec", 0.200)),
                    k_pkt=int(f.get("k_pkt", 35)),
                    g_src=int(f.get("g_src", 1)),
                    g_fec=int(f.get("g_fec", 1)),
                    r_max=int(f.get("r_max", 64)),
                    l_max=int(f.get("l_max", l_max)),
                    schedule_kind=parse_layer_schedule_kind(
                        str(f.get("layer_schedule", runtime_cfg.get("layer_schedule", "log")))
                    ),
                    eps_blk=float(f.get("eps_blk", 1e-3)),
                    gamma_quantile=float(f.get("gamma_quantile", 0.95)),
                    sender_mode1_cooperative=(self.sdn_mode == 1),
                    sender_mode1_headroom=int(f.get("sender_mode1_headroom", 0)),
                    enable_option_b_codec_id=True,
                    admin_codec_policy=parse_admin_codec_policy(
                        str(f.get("codec", runtime_cfg.get("codec", "auto")))
                    ),
                )
                for f in raw_flows
            ]
        else:
            self.flows = [
                FlowConfig(
                    flow_id=int(runtime_cfg.get("flow_id", 1)),
                    block_window_sec=float(runtime_cfg.get("block_ms", 200)) / 1000.0,
                    k_pkt=int(runtime_cfg.get("k_pkt", 35)),
                    g_src=int(runtime_cfg.get("g_src", 1)),
                    g_fec=int(runtime_cfg.get("g_fec", 1)),
                    r_max=int(runtime_cfg.get("r_max", 64)),
                    l_max=l_max,
                    schedule_kind=sched_kind,
                    eps_blk=float(runtime_cfg.get("eps_blk", 1e-3)),
                    gamma_quantile=float(runtime_cfg.get("gamma", 0.95)),
                    sender_mode1_cooperative=(self.sdn_mode == 1),
                    sender_mode1_headroom=int(runtime_cfg.get("tx_headroom", 0)),
                    enable_option_b_codec_id=True,
                    admin_codec_policy=codec_pol,
                )
            ]
        self._flow_by_id = {fl.flow_id: fl for fl in self.flows}
        self.core = V3ControlCore(
            params=self.params, flows=self.flows, nonsdn_n2plus_mode=False
        )

        # Endpoint / topology configuration
        self.ingress_dpid: int = (
            _parse_dpid(runtime_cfg["ingress_dpid"])
            if runtime_cfg.get("ingress_dpid") is not None
            else 0
        )
        self.ingress_port: int = int(runtime_cfg.get("ingress_port", 1))
        self.ingress_src_ips: set[str] = set(runtime_cfg.get("ingress_src_ips", []))
        self.canonical_src_ips: dict[int, str] = {
            int(k): str(v) for k, v in (runtime_cfg.get("canonical_src_ips", {}) or {}).items()
        }
        self.northbound_targets: dict[int, tuple[str, int]] = {}
        for k, v in (runtime_cfg.get("northbound_targets", {}) or {}).items():
            if isinstance(v, (list, tuple)):
                self.northbound_targets[int(k)] = (str(v[0]), int(v[1]))
            elif isinstance(v, str) and ":" in v:
                ip_s, p_s = v.rsplit(":", 1)
                self.northbound_targets[int(k)] = (ip_s, int(p_s))
            else:
                self.northbound_targets[int(k)] = (str(v), self.cap_dst_port)

        self.ap_attachments: dict[int, tuple[int, int]] = {}
        self.port_to_ap: dict[tuple[int, int], int] = {}
        self.port_name_to_ap: dict[tuple[int, str], int] = {}
        self.ap_channels: dict[int, int] = {
            int(k): int(v) for k, v in (runtime_cfg.get("ap_channels", {}) or {}).items()
        }
        self.ue_ip_to_ap: dict[str, int] = {
            str(k): int(v) for k, v in (runtime_cfg.get("ue_ip_to_ap", {}) or {}).items()
        }
        for ap_k, attach in (runtime_cfg.get("ap_attachments", {}) or {}).items():
            ap_id = int(ap_k)
            dpid = _parse_dpid(attach[0])
            port_spec = attach[1]
            if isinstance(port_spec, int) or str(port_spec).isdigit():
                port_no = int(port_spec)
                self.ap_attachments[ap_id] = (dpid, port_no)
                self.port_to_ap[(dpid, port_no)] = ap_id
            else:
                self.port_name_to_ap[(dpid, str(port_spec))] = ap_id

        # Datapath & topology state
        self.datapaths: dict[int, Any] = {}
        self.switch_ports: dict[int, dict[int, Any]] = {}
        self.adj: dict[int, list[DiscoveredLink]] = {}
        self.trunk_ports: dict[int, set[int]] = {}
        self.mac_location: dict[str, HostLocation] = {}
        self.ip_location: dict[str, HostLocation] = {}

        # IGMP & telemetry state
        self.igmp_subscribers: dict[tuple[int, int], set[str]] = {}
        self.igmp_last_join_time: dict[tuple[int, int], float] = {}
        self.latest_records: list[UeRecord] = []
        self.latest_domains: list[DomainAirtime] = []
        self.active_layers: dict[tuple[int, int], int] = {}
        self.last_active_layers: dict[tuple[int, int], int] = {}
        self.steady_layer_samples: dict[tuple[int, int], list[tuple[int, int]]] = {}
        self._seen_telemetry_flows: set[int] = set()

        # Make-Before-Break generation state & barrier RTT tracking
        self.installed_digest: dict[tuple[int, int], str] = {}
        self.installed_gen_bit: dict[tuple[int, int], int] = {}
        self.installed_rule_counts: dict[tuple[int, int], int] = {}
        self.pending_barriers: dict[tuple[int, int], tuple[int, int, int, int]] = {}
        self.barrier_rtts_us: list[float] = []
        self.last_barrier_rtt_us: float = 0.0

        # Mode 1 UDP sender & counters
        self._udp_cap_sock: Optional[socket.socket] = None
        self._last_cap_sent: dict[int, tuple[int, float]] = {}
        self._last_epoch_sec: float = -1e9
        self.epoch_idx: int = 0
        self.flow_mods_sent: int = 0
        self.packet_in_count: int = 0
        self.lldp_packet_in_count: int = 0
        self.igmp_packet_in_count: int = 0
        self.multicast_data_packet_in_count: int = 0
        self.port_stats_bytes: dict[tuple[int, int], tuple[int, int, float]] = {}
        self.port_rates_mbps: dict[tuple[int, int], tuple[float, float]] = {}
        self.switch_tcam_counts: dict[int, int] = {}
        self._csv_file: Any = None
        self._csv_writer: Any = None
        self._running = False
        self._start_time_mono = time.monotonic()

    def register_endpoints(
        self,
        ingress_dpid: int,
        ingress_port: int = 1,
        ap_attachments: Optional[dict[int, tuple[int, int]]] = None,
        ap_channels: Optional[dict[int, int]] = None,
        canonical_src_ips: Optional[dict[int, str]] = None,
    ) -> None:
        self.ingress_dpid = int(ingress_dpid)
        self.ingress_port = int(ingress_port)
        if ap_attachments is not None:
            self.ap_attachments = {int(k): (int(v[0]), int(v[1])) for k, v in ap_attachments.items()}
            self.port_to_ap = {v: k for k, v in self.ap_attachments.items()}
        if ap_channels is not None:
            self.ap_channels = {int(k): int(v) for k, v in ap_channels.items()}
        if canonical_src_ips is not None:
            self.canonical_src_ips = {int(k): str(v) for k, v in canonical_src_ips.items()}

    def start(self) -> Any:
        super().start()
        self._running = True
        self._start_time_mono = time.monotonic()
        self._open_csv()
        if self.enable_background_threads:
            self.threads.append(hub.spawn(self._lldp_and_stats_loop))
            self.threads.append(hub.spawn(self._telemetry_tcp_loop))
            if self.duration_sec > 0.0:
                self.threads.append(hub.spawn(self._duration_watchdog))
        return None

    def stop(self) -> None:
        self._running = False
        self.close()
        super().stop()

    def close(self) -> None:
        if self._udp_cap_sock is not None:
            try:
                self._udp_cap_sock.close()
            except Exception:
                pass
            self._udp_cap_sock = None
        if self._csv_file is not None:
            try:
                self._csv_file.flush()
                self._csv_file.close()
            except Exception:
                pass
            self._csv_file = None
        self.write_summary_json()

    def _open_csv(self) -> None:
        if self.stats_csv and self.stats_csv.lower() != "none" and self._csv_file is None:
            p = Path(self.stats_csv)
            p.parent.mkdir(parents=True, exist_ok=True)
            self._csv_file = p.open("w", encoding="utf-8", newline="")
            self._csv_writer = csv.writer(self._csv_file)
            self._csv_writer.writerow(
                [
                    "epoch_idx",
                    "elapsed_sec",
                    "trigger",
                    "flow_id",
                    "ap_id",
                    "k_qc",
                    "k_cg",
                    "selected_layer",
                    "r_target",
                    "r_prov",
                    "delta_r",
                    "tx_cap_layers",
                    "tcam_rules_total",
                    "flow_mods_total",
                    "barrier_rtt_us",
                    "aw_freeze",
                ]
            )
            self._csv_file.flush()

    def write_summary_json(self) -> None:
        if not self.summary_json or self.summary_json.lower() == "none":
            return
        p = Path(self.summary_json)
        p.parent.mkdir(parents=True, exist_ok=True)
        mean_rtt = (
            sum(self.barrier_rtts_us) / len(self.barrier_rtts_us)
            if self.barrier_rtts_us
            else 0.0
        )
        max_rtt = max(self.barrier_rtts_us) if self.barrier_rtts_us else 0.0
        steady_mean_layers = {
            f"{fid}:{ap}": round(sum(s[0] for s in samples) / len(samples), 3)
            for (fid, ap), samples in sorted(self.steady_layer_samples.items())
            if samples
        }
        steady_mean_r_prov = {
            f"{fid}:{ap}": round(sum(s[1] for s in samples) / len(samples), 3)
            for (fid, ap), samples in sorted(self.steady_layer_samples.items())
            if samples
        }
        summary = {
            "sdn_mode": self.sdn_mode,
            "epochs_run": self.epoch_idx,
            "switches_connected": len(self.datapaths),
            "discovered_directed_links": sum(len(v) for v in self.adj.values()),
            "flow_mods_sent": self.flow_mods_sent,
            "packet_in_count": self.packet_in_count,
            "lldp_packet_in_count": self.lldp_packet_in_count,
            "igmp_packet_in_count": self.igmp_packet_in_count,
            "multicast_data_packet_in_count": self.multicast_data_packet_in_count,
            "barrier_count": len(self.barrier_rtts_us),
            "barrier_rtt_us_mean": round(mean_rtt, 3),
            "barrier_rtt_us_max": round(max_rtt, 3),
            "active_layers": {
                f"{fid}:{ap}": k for (fid, ap), k in sorted(self.active_layers.items())
            },
            "last_active_layers": {
                f"{fid}:{ap}": k for (fid, ap), k in sorted(self.last_active_layers.items())
            },
            "steady_mean_layers": steady_mean_layers,
            "steady_mean_r_prov": steady_mean_r_prov,
            "switch_tcam_counts": {
                str(dpid): cnt for dpid, cnt in sorted(self.switch_tcam_counts.items())
            },
        }
        p.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    # ========================================================================
    # OpenFlow 1.3 Initial Rules & Switch Lifecycle
    # ========================================================================
    def build_initial_rules(self, datapath: Any) -> list[Any]:
        """Build proactive Table-0 rules (LLDP=50000, IGMP=45000, mcast drop=10, miss=0)."""
        ofproto = getattr(datapath, "ofproto", ofproto_v1_3)
        parser = getattr(datapath, "ofproto_parser", ofproto_v1_3_parser)

        def _inst_ctrl(max_len: int) -> list[Any]:
            return [
                parser.OFPInstructionActions(
                    ofproto.OFPIT_APPLY_ACTIONS,
                    [parser.OFPActionOutput(ofproto.OFPP_CONTROLLER, max_len)],
                )
            ]

        rules = [
            # prio=50000: LLDP -> Controller
            parser.OFPFlowMod(
                datapath=datapath,
                cookie=0x0100000000000010,
                priority=50000,
                match=parser.OFPMatch(eth_type=ETH_TYPE_LLDP),
                instructions=_inst_ctrl(ofproto.OFPCML_NO_BUFFER),
            ),
            # prio=45000: IGMPv2 -> Controller
            parser.OFPFlowMod(
                datapath=datapath,
                cookie=0x0100000000000020,
                priority=45000,
                match=parser.OFPMatch(eth_type=ETH_TYPE_IPV4, ip_proto=IPPROTO_IGMP),
                instructions=_inst_ctrl(ofproto.OFPCML_NO_BUFFER),
            ),
            # prio=10: Multicast safety guard -> silent DROP
            parser.OFPFlowMod(
                datapath=datapath,
                cookie=0x0100000000000040,
                priority=10,
                match=parser.OFPMatch(
                    eth_type=ETH_TYPE_IPV4, ipv4_dst=("224.0.0.0", "240.0.0.0")
                ),
                instructions=[],
            ),
            # prio=0: Table-miss (ARP / unicast discovery) -> Controller
            parser.OFPFlowMod(
                datapath=datapath,
                cookie=0x0100000000000050,
                priority=0,
                match=parser.OFPMatch(),
                instructions=_inst_ctrl(256),
            ),
        ]
        return rules

    @set_ev_cls(ofp_event.EventOFPSwitchFeatures, CONFIG_DISPATCHER)
    def switch_features_handler(self, ev: Any) -> None:
        datapath = ev.msg.datapath
        ofproto = datapath.ofproto
        parser = datapath.ofproto_parser
        dpid = int(datapath.id)

        self.datapaths[dpid] = datapath
        self.adj.setdefault(dpid, [])
        self.trunk_ports.setdefault(dpid, set())
        self.switch_ports.setdefault(dpid, {})

        # Clear stale flows cleanly on reconnect, then install Table-0 proactive rules
        del_all = parser.OFPFlowMod(
            datapath=datapath,
            table_id=ofproto.OFPTT_ALL,
            command=ofproto.OFPFC_DELETE,
            out_port=ofproto.OFPP_ANY,
            out_group=ofproto.OFPG_ANY,
        )
        datapath.send_msg(del_all)
        self.flow_mods_sent += 1

        for mod in self.build_initial_rules(datapath):
            datapath.send_msg(mod)
            self.flow_mods_sent += 1

        datapath.send_msg(parser.OFPPortDescStatsRequest(datapath, 0))

    @set_ev_cls(ofp_event.EventOFPStateChange, [MAIN_DISPATCHER, DEAD_DISPATCHER])
    def state_change_handler(self, ev: Any) -> None:
        datapath = ev.datapath
        dpid = getattr(datapath, "id", None)
        if dpid is None:
            return
        dpid = int(dpid)
        if ev.state == MAIN_DISPATCHER:
            self.datapaths[dpid] = datapath
            self.adj.setdefault(dpid, [])
            self.trunk_ports.setdefault(dpid, set())
        elif ev.state == DEAD_DISPATCHER:
            self.datapaths.pop(dpid, None)

    @set_ev_cls(ofp_event.EventOFPPortDescStatsReply, MAIN_DISPATCHER)
    def port_desc_stats_reply_handler(self, ev: Any) -> None:
        dp = ev.msg.datapath
        dpid = int(dp.id)
        ports = self.switch_ports.setdefault(dpid, {})
        for p in ev.msg.body:
            if p.port_no <= dp.ofproto.OFPP_MAX:
                ports[int(p.port_no)] = p
                pname = p.name.decode("utf-8", errors="ignore").rstrip("\x00")
                if (dpid, pname) in self.port_name_to_ap:
                    ap_id = self.port_name_to_ap[(dpid, pname)]
                    self.ap_attachments[ap_id] = (dpid, int(p.port_no))
                    self.port_to_ap[(dpid, int(p.port_no))] = ap_id
        self._send_lldp_probes_for_switch(dp)

    @set_ev_cls(ofp_event.EventOFPPortStatus, MAIN_DISPATCHER)
    def port_status_handler(self, ev: Any) -> None:
        msg = ev.msg
        dp = msg.datapath
        dpid = int(dp.id)
        p = msg.desc
        ofp = dp.ofproto
        if p.port_no > ofp.OFPP_MAX:
            return
        ports = self.switch_ports.setdefault(dpid, {})
        if msg.reason == ofp.OFPPR_DELETE:
            ports.pop(int(p.port_no), None)
            self._remove_port_links(dpid, int(p.port_no))
        else:
            ports[int(p.port_no)] = p
            pname = p.name.decode("utf-8", errors="ignore").rstrip("\x00")
            if (dpid, pname) in self.port_name_to_ap:
                ap_id = self.port_name_to_ap[(dpid, pname)]
                self.ap_attachments[ap_id] = (dpid, int(p.port_no))
                self.port_to_ap[(dpid, int(p.port_no))] = ap_id
            if (p.state & ofp.OFPPS_LINK_DOWN) or (p.config & ofp.OFPPC_PORT_DOWN):
                self._remove_port_links(dpid, int(p.port_no))

    def _remove_port_links(self, dpid: int, port_no: int) -> None:
        changed = False
        if dpid in self.adj:
            before = len(self.adj[dpid])
            self.adj[dpid] = [e for e in self.adj[dpid] if e.src_port != port_no]
            if len(self.adj[dpid]) != before:
                changed = True
        for src_dp, edges in self.adj.items():
            before = len(edges)
            self.adj[src_dp] = [
                e for e in edges if not (e.dst_dpid == dpid and e.dst_port == port_no)
            ]
            if len(self.adj[src_dp]) != before:
                changed = True
        if changed and self.active_layers:
            plans = self._compile_switch_tree_plans()
            self._apply_switch_plans(plans)

    # ========================================================================
    # LLDP Discovery & Topology Graph
    # ========================================================================
    def _send_lldp_probes_for_switch(self, dp: Any) -> None:
        ports = self.switch_ports.get(int(dp.id), {})
        ofp = dp.ofproto
        parser = dp.ofproto_parser
        for port_no, p in list(ports.items()):
            if port_no > ofp.OFPP_MAX:
                continue
            raw = LLDPPacket.lldp_packet(int(dp.id), int(port_no), p.hw_addr, 120)
            out = parser.OFPPacketOut(
                datapath=dp,
                buffer_id=ofp.OFP_NO_BUFFER,
                in_port=ofp.OFPP_CONTROLLER,
                actions=[parser.OFPActionOutput(int(port_no))],
                data=raw,
            )
            dp.send_msg(out)

    def handle_lldp_packet(
        self, rx_dpid: int, in_port: int, raw_data: bytes, now_sec: Optional[float] = None
    ) -> bool:
        """Process LLDP frame; returns True if topology graph changed."""
        self.lldp_packet_in_count += 1
        t_now = time.monotonic() if now_sec is None else float(now_sec)
        try:
            tx_dpid, tx_port = LLDPPacket.lldp_parse(raw_data)
        except Exception:
            return False

        tx_dpid = int(tx_dpid)
        tx_port = int(tx_port)
        rx_dpid = int(rx_dpid)
        in_port = int(in_port)
        if tx_dpid == 0 or tx_dpid == rx_dpid:
            return False

        self.trunk_ports.setdefault(tx_dpid, set()).add(tx_port)
        self.trunk_ports.setdefault(rx_dpid, set()).add(in_port)

        # Purge prematurely learned host entries on newly identified trunk ports
        for mac_k in [
            m
            for m, loc in self.mac_location.items()
            if (loc.dpid == tx_dpid and loc.port_no == tx_port)
            or (loc.dpid == rx_dpid and loc.port_no == in_port)
        ]:
            self.mac_location.pop(mac_k, None)
        for ip_k in [
            ip_s
            for ip_s, loc in self.ip_location.items()
            if (loc.dpid == tx_dpid and loc.port_no == tx_port)
            or (loc.dpid == rx_dpid and loc.port_no == in_port)
        ]:
            self.ip_location.pop(ip_k, None)

        adj_list = self.adj.setdefault(tx_dpid, [])
        for link in adj_list:
            if (
                link.dst_dpid == rx_dpid
                and link.src_port == tx_port
                and link.dst_port == in_port
            ):
                link.last_seen_sec = t_now
                return False

        adj_list.append(
            DiscoveredLink(
                src_dpid=tx_dpid,
                src_port=tx_port,
                dst_dpid=rx_dpid,
                dst_port=in_port,
                cost=1.0,
                last_seen_sec=t_now,
            )
        )
        return True

    # ========================================================================
    # IGMPv2 Snooping + Soft-State Lease
    # ========================================================================
    def _resolve_ap_for_port(
        self, dpid: int, port_no: int, host_ip: Optional[str] = None
    ) -> Optional[int]:
        ap_id = self.port_to_ap.get((dpid, port_no))
        if ap_id is not None:
            return ap_id
        if host_ip and host_ip in self.ue_ip_to_ap:
            ap_id = self.ue_ip_to_ap[host_ip]
            self.ap_attachments.setdefault(ap_id, (dpid, port_no))
            self.port_to_ap[(dpid, port_no)] = ap_id
            return ap_id
        return None

    def handle_igmp_packet(
        self,
        rx_dpid: int,
        in_port: int,
        host_ip: str,
        msg_type: int,
        group_ip: str,
        now_sec: Optional[float] = None,
    ) -> bool:
        """Process IGMPv2 Join (0x16) or Leave (0x17); returns True if active tree changed."""
        self.igmp_packet_in_count += 1
        t_now = time.monotonic() if now_sec is None else float(now_sec)
        ap_id = self._resolve_ap_for_port(int(rx_dpid), int(in_port), host_ip)
        if ap_id is None:
            return False

        try:
            grp_u32 = int(ipaddress.IPv4Address(group_ip))
        except ValueError:
            return False
        prefix16 = (grp_u32 >> 16) & 0xFFFF
        if prefix16 != ((239 << 8) | 192):
            return False
        flow_id = (grp_u32 >> 8) & 0xFF
        if flow_id not in self._flow_by_id:
            return False

        key = (flow_id, ap_id)
        tree_dirty = False
        if msg_type == igmp.IGMP_TYPE_REPORT_V2:
            # Remove host from any previous AP (handover isolation)
            for other_k, subs in list(self.igmp_subscribers.items()):
                if other_k[0] == flow_id and other_k[1] != ap_id and host_ip in subs:
                    subs.discard(host_ip)
                    if not subs:
                        self.igmp_subscribers.pop(other_k, None)
                        if other_k in self.active_layers:
                            self.active_layers.pop(other_k, None)
                            tree_dirty = True

            subs = self.igmp_subscribers.setdefault(key, set())
            was_empty = len(subs) == 0
            subs.add(host_ip)
            self.igmp_last_join_time[key] = t_now
            if was_empty and key not in self.active_layers:
                # Seed layer via V3ControlCore cold-start on first join
                fl = self._flow_by_id[flow_id]
                ch = self.ap_channels.get(ap_id, 56)
                self.core.set_subscriptions(
                    [
                        ApSubscription(flow_id=f, ap_id=a, channel_id=self.ap_channels.get(a, 56))
                        for (f, a) in set(self.igmp_subscribers.keys()) | {key}
                    ]
                )
                pairs, _ = self.core.step_epoch(t_now, self.latest_records, self.latest_domains, False)
                seeded = fl.l_max
                for p in pairs:
                    if p.flow_id == flow_id and p.ap_id == ap_id:
                        seeded = p.selected_layer
                        break
                self.active_layers[key] = seeded
                self.last_active_layers[key] = seeded
                tree_dirty = True
        elif msg_type == igmp.IGMP_TYPE_LEAVE:
            subs = self.igmp_subscribers.get(key)
            if subs is not None:
                subs.discard(host_ip)
                if not subs:
                    self.igmp_subscribers.pop(key, None)
                    if self.active_layers.pop(key, None) is not None:
                        tree_dirty = True

        return tree_dirty

    # ========================================================================
    # Dijkstra Shortest Path & Loop-Safe Unicast/ARP Routing
    # ========================================================================
    def compute_shortest_path(self, src_dpid: int, dst_dpid: int) -> Optional[list[tuple[int, int]]]:
        """Compute Dijkstra shortest path [(dpid, out_port), ...] from src_dpid to dst_dpid."""
        src_dpid = int(src_dpid)
        dst_dpid = int(dst_dpid)
        if src_dpid == dst_dpid:
            return []

        all_nodes = set(self.datapaths.keys()) | set(self.adj.keys())
        for edges in self.adj.values():
            for e in edges:
                all_nodes.add(e.src_dpid)
                all_nodes.add(e.dst_dpid)

        dist: dict[int, float] = {n: float("inf") for n in all_nodes}
        parent: dict[int, tuple[int, int]] = {}
        visited: set[int] = set()
        dist[src_dpid] = 0.0
        pq: list[tuple[float, int]] = [(0.0, src_dpid)]

        while pq:
            d_u, u = heapq.heappop(pq)
            if u in visited:
                continue
            visited.add(u)
            if u == dst_dpid:
                break
            for e in self.adj.get(u, []):
                cand = d_u + e.cost
                if cand < dist.get(e.dst_dpid, float("inf")) - 1e-12:
                    dist[e.dst_dpid] = cand
                    parent[e.dst_dpid] = (u, e.src_port)
                    heapq.heappush(pq, (cand, e.dst_dpid))

        if dst_dpid not in parent:
            return None

        hops: list[tuple[int, int]] = []
        cur = dst_dpid
        while cur != src_dpid:
            p_sw, out_p = parent[cur]
            hops.append((p_sw, out_p))
            cur = p_sw
        hops.reverse()
        return hops

    def _learn_edge_host(
        self, dpid: int, port_no: int, src_mac: str, src_ip: Optional[str], now_sec: float
    ) -> None:
        if _is_group_mac(src_mac):
            return
        if port_no in self.trunk_ports.get(dpid, set()):
            return
        self.mac_location[src_mac] = HostLocation(
            dpid=dpid, port_no=port_no, mac=src_mac, ip=src_ip, last_seen_sec=now_sec
        )
        if src_ip and src_ip != "0.0.0.0" and not _is_multicast_ip(src_ip):
            self.ip_location[src_ip] = HostLocation(
                dpid=dpid, port_no=port_no, mac=src_mac, ip=src_ip, last_seen_sec=now_sec
            )
            if self.ingress_dpid == 0 and (
                not self.ingress_src_ips or src_ip in self.ingress_src_ips
            ):
                if src_ip in self.ingress_src_ips or src_ip in self.canonical_src_ips.values():
                    self.ingress_dpid = dpid
                    self.ingress_port = port_no

    def _send_packet_out(
        self, dp: Any, in_port: int, out_port: int, raw_data: bytes
    ) -> None:
        ofp = dp.ofproto
        parser = dp.ofproto_parser
        msg = parser.OFPPacketOut(
            datapath=dp,
            buffer_id=ofp.OFP_NO_BUFFER,
            in_port=in_port,
            actions=[parser.OFPActionOutput(out_port)],
            data=raw_data,
        )
        dp.send_msg(msg)

    def _edge_flood_packet(
        self, rx_dpid: int, in_port: int, raw_data: bytes
    ) -> None:
        """Loop-safe edge flooding across non-trunk ports (zero mesh broadcast storms)."""
        if len(self.datapaths) > 1 and not any(self.trunk_ports.values()):
            return
        for sw_dpid, dp in list(self.datapaths.items()):
            trunks = self.trunk_ports.get(sw_dpid, set())
            ports = self.switch_ports.get(sw_dpid, {})
            ofp = dp.ofproto
            for p_no in ports:
                if p_no > ofp.OFPP_MAX:
                    continue
                if sw_dpid == rx_dpid and p_no == in_port:
                    continue
                if p_no in trunks:
                    continue
                eff_in = in_port if sw_dpid == rx_dpid else ofp.OFPP_CONTROLLER
                self._send_packet_out(dp, eff_in, p_no, raw_data)

    def _install_unicast_ipv4_path(
        self, src_loc: HostLocation, dst_loc: HostLocation, dst_ip: str
    ) -> Optional[int]:
        """Install prio=40000 OpenFlow 1.3 IPv4 shortest-path rules for dst_ip; returns first out_port."""
        hops = self.compute_shortest_path(src_loc.dpid, dst_loc.dpid)
        if hops is None:
            return None

        def _install_on_dp(dpid: int, out_port: int) -> None:
            dp = self.datapaths.get(dpid)
            if dp is None:
                return
            ofp = dp.ofproto
            parser = dp.ofproto_parser
            cookie = (0x02 << 56) | (int(ipaddress.IPv4Address(dst_ip)) & 0xFFFFFFFF)
            mod = parser.OFPFlowMod(
                datapath=dp,
                cookie=cookie,
                idle_timeout=30,
                priority=40000,
                match=parser.OFPMatch(eth_type=ETH_TYPE_IPV4, ipv4_dst=dst_ip),
                instructions=[
                    parser.OFPInstructionActions(
                        ofp.OFPIT_APPLY_ACTIONS, [parser.OFPActionOutput(out_port)]
                    )
                ],
            )
            dp.send_msg(mod)
            self.flow_mods_sent += 1

        for hop_dpid, hop_port in hops:
            _install_on_dp(hop_dpid, hop_port)
        _install_on_dp(dst_loc.dpid, dst_loc.port_no)
        return hops[0][1] if hops else dst_loc.port_no

    @set_ev_cls(ofp_event.EventOFPPacketIn, MAIN_DISPATCHER)
    def packet_in_handler(self, ev: Any) -> None:
        msg = ev.msg
        dp = msg.datapath
        rx_dpid = int(dp.id)
        in_port = int(msg.match.get("in_port", 0))
        raw_data = msg.data
        self.packet_in_count += 1
        now_sec = time.monotonic()

        pkt = packet.Packet(raw_data)
        eth = pkt.get_protocol(ethernet.ethernet)
        if eth is None:
            return

        if eth.ethertype == ETH_TYPE_LLDP:
            changed = self.handle_lldp_packet(rx_dpid, in_port, raw_data, now_sec=now_sec)
            if changed and self.active_layers:
                plans = self._compile_switch_tree_plans()
                self._apply_switch_plans(plans)
            return

        ip_pkt = pkt.get_protocol(ipv4.ipv4)
        if ip_pkt is not None:
            if ip_pkt.proto == IPPROTO_IGMP:
                self._learn_edge_host(rx_dpid, in_port, eth.src, ip_pkt.src, now_sec)
                igmp_pkt = pkt.get_protocol(igmp.igmp)
                tree_dirty = False
                if igmp_pkt is not None:
                    tree_dirty = self.handle_igmp_packet(
                        rx_dpid,
                        in_port,
                        ip_pkt.src,
                        int(igmp_pkt.msgtype),
                        str(igmp_pkt.address),
                        now_sec=now_sec,
                    )
                else:
                    igmp_v3 = pkt.get_protocol(igmp.igmpv3_report)
                    if igmp_v3 is not None:
                        for rec in getattr(igmp_v3, "records", []):
                            m_type = (
                                igmp.IGMP_TYPE_LEAVE
                                if (rec.type_ == igmp.CHANGE_TO_INCLUDE_MODE and not rec.srcs)
                                else igmp.IGMP_TYPE_REPORT_V2
                            )
                            if self.handle_igmp_packet(
                                rx_dpid,
                                in_port,
                                ip_pkt.src,
                                m_type,
                                str(rec.address),
                                now_sec=now_sec,
                            ):
                                tree_dirty = True
                if tree_dirty:
                    plans = self._compile_switch_tree_plans()
                    self._apply_switch_plans(plans)
                return

            if _is_multicast_ip(ip_pkt.dst):
                self.multicast_data_packet_in_count += 1
                return

            # Unicast IPv4 routing
            self._learn_edge_host(rx_dpid, in_port, eth.src, ip_pkt.src, now_sec)
            dst_loc = self.ip_location.get(ip_pkt.dst) or self.mac_location.get(eth.dst)
            if dst_loc is not None:
                src_loc = HostLocation(dpid=rx_dpid, port_no=in_port, mac=eth.src, ip=ip_pkt.src)
                first_out = self._install_unicast_ipv4_path(src_loc, dst_loc, ip_pkt.dst)
                # Install reverse path too
                self._install_unicast_ipv4_path(dst_loc, src_loc, ip_pkt.src)
                if first_out is not None and not (
                    dst_loc.dpid == rx_dpid and dst_loc.port_no == in_port
                ):
                    self._send_packet_out(dp, in_port, first_out, raw_data)
                return
            self._edge_flood_packet(rx_dpid, in_port, raw_data)
            return

        arp_pkt = pkt.get_protocol(arp.arp)
        if arp_pkt is not None:
            self._learn_edge_host(rx_dpid, in_port, eth.src, arp_pkt.src_ip, now_sec)
            dst_loc = self.ip_location.get(arp_pkt.dst_ip) or self.mac_location.get(eth.dst)
            if dst_loc is not None and (
                arp_pkt.opcode == arp.ARP_REPLY or not _is_group_mac(eth.dst)
            ):
                hops = self.compute_shortest_path(rx_dpid, dst_loc.dpid)
                if hops is not None:
                    out_p = hops[0][1] if hops else dst_loc.port_no
                    if not (dst_loc.dpid == rx_dpid and out_p == in_port):
                        self._send_packet_out(dp, in_port, out_p, raw_data)
                    return
            elif dst_loc is not None and arp_pkt.opcode == arp.ARP_REQUEST:
                hops = self.compute_shortest_path(rx_dpid, dst_loc.dpid)
                if hops is not None:
                    out_p = hops[0][1] if hops else dst_loc.port_no
                    if not (dst_loc.dpid == rx_dpid and out_p == in_port):
                        self._send_packet_out(dp, in_port, out_p, raw_data)
                    return
            self._edge_flood_packet(rx_dpid, in_port, raw_data)
            return

        # Any other non-IPv4 unicast/broadcast
        self._learn_edge_host(rx_dpid, in_port, eth.src, None, now_sec)
        dst_loc = self.mac_location.get(eth.dst)
        if dst_loc is not None and not _is_group_mac(eth.dst):
            hops = self.compute_shortest_path(rx_dpid, dst_loc.dpid)
            if hops is not None:
                out_p = hops[0][1] if hops else dst_loc.port_no
                if not (dst_loc.dpid == rx_dpid and out_p == in_port):
                    self._send_packet_out(dp, in_port, out_p, raw_data)
                return
        self._edge_flood_packet(rx_dpid, in_port, raw_data)

    # ========================================================================
    # Tree Pruning, Rule Compilation & Make-Before-Break + Barrier RTT
    # ========================================================================
    def _compile_prefix_specs(
        self, aligned_base: int, kd: int, prev_k: int, l_max: int
    ) -> list[PrefixRuleSpec]:
        mode = self.params.compression_mode
        if mode == RuleCompressionMode.ALIGNED_WBIT_CIDR:
            return compile_aligned_cidr_prefixes(aligned_base, kd, l_max, 32)
        if mode == RuleCompressionMode.UNALIGNED_DYADIC:
            return compile_unaligned_dyadic_cover(
                aligned_base + prev_k, aligned_base + kd - 1, 32
            )
        return compile_exact_per_layer(aligned_base, kd, 32)

    def _build_ordered_actions(
        self,
        parser: Any,
        transit_ports: list[int],
        ap_ports: list[int],
        canonical_src_ip: str,
    ) -> list[Any]:
        actions: list[Any] = [parser.OFPActionOutput(int(p)) for p in transit_ports]
        if ap_ports:
            if self.params.egress_rewrite and canonical_src_ip:
                actions.append(parser.OFPActionSetField(ipv4_src=canonical_src_ip))
            actions.extend(parser.OFPActionOutput(int(p)) for p in ap_ports)
        return actions

    def _build_flow_mods_for_switch_gen(
        self,
        datapath: Any,
        flow_id: int,
        l_max: int,
        transit_ports: list[int],
        ap_ports: list[int],
        transit_port_reqs: dict[int, int],
        ap_port_reqs: dict[int, int],
        canonical_src_ip: str,
        gen_bit: int,
    ) -> tuple[list[Any], str]:
        ofproto = getattr(datapath, "ofproto", ofproto_v1_3)
        parser = getattr(datapath, "ofproto_parser", ofproto_v1_3_parser)
        gen_mask = (int(gen_bit) & 1) << 55
        sys_dst_ip = f"239.192.{flow_id & 0xFF}.1"
        rep_dst_ip = f"239.192.{flow_id & 0xFF}.2"
        aligned_base = make_aligned_ipv4_base(flow_id)

        mods: list[Any] = []
        digest_lines: list[str] = []

        # 1. Systematic rule M_{i,0} (prio = 35000)
        sys_actions = [parser.OFPActionOutput(int(p)) for p in (transit_ports + ap_ports)]
        if sys_actions:
            sys_cookie = (0x10 << 56) | gen_mask | ((flow_id & 0xFFFF) << 32) | 1
            mods.append(
                parser.OFPFlowMod(
                    datapath=datapath,
                    cookie=sys_cookie,
                    priority=35000,
                    match=parser.OFPMatch(eth_type=ETH_TYPE_IPV4, ipv4_dst=sys_dst_ip),
                    instructions=[
                        parser.OFPInstructionActions(ofproto.OFPIT_APPLY_ACTIONS, sys_actions)
                    ],
                )
            )
            digest_lines.append(
                f"sys:35000:{sys_dst_ip}:tr={transit_ports}:ap={ap_ports}"
            )

        # 2. Repair layer rules M_{i,fec} (prio = 20000 + sub)
        pos_thresh = sorted(
            {r for r in list(transit_port_reqs.values()) + list(ap_port_reqs.values()) if r > 0}
        )
        if not pos_thresh:
            return mods, "\n".join(digest_lines)

        if self.params.compression_mode == RuleCompressionMode.EXACT_PER_LAYER_OF10:
            max_k = pos_thresh[-1]
            for layer_n in range(1, max_k + 1):
                tr_n = sorted(p for p, r in transit_port_reqs.items() if r >= layer_n)
                ap_n = sorted(p for p, r in ap_port_reqs.items() if r >= layer_n)
                if not tr_n and not ap_n:
                    continue
                specs = compile_exact_per_layer(aligned_base + layer_n - 1, 1, 32)
                spec = specs[0]
                prio = 20000 + layer_n
                cookie = (
                    (0x11 << 56)
                    | gen_mask
                    | ((flow_id & 0xFFFF) << 32)
                    | ((layer_n & 0xFFFF) << 16)
                    | 1
                )
                actions = self._build_ordered_actions(
                    parser, tr_n, ap_n, canonical_src_ip
                )
                mods.append(
                    parser.OFPFlowMod(
                        datapath=datapath,
                        cookie=cookie,
                        priority=prio,
                        match=parser.OFPMatch(
                            eth_type=ETH_TYPE_IPV4,
                            ip_proto=IPPROTO_UDP,
                            ipv4_dst=rep_dst_ip,
                            ipv4_src=spec.val_ipv4,
                        ),
                        instructions=[
                            parser.OFPInstructionActions(ofproto.OFPIT_APPLY_ACTIONS, actions)
                        ],
                    )
                )
                digest_lines.append(
                    f"rep:{prio}:{spec.val_ipv4}/32:tr={tr_n}:ap={ap_n}:rw={int(self.params.egress_rewrite)}"
                )
            return mods, "\n".join(digest_lines)

        prev_k = 0
        for d_idx, kd in enumerate(pos_thresh, start=1):
            tr_d = sorted(p for p, r in transit_port_reqs.items() if r >= kd)
            ap_d = sorted(p for p, r in ap_port_reqs.items() if r >= kd)
            if not tr_d and not ap_d:
                prev_k = kd
                continue

            specs = self._compile_prefix_specs(aligned_base, kd, prev_k, l_max)
            actions = self._build_ordered_actions(parser, tr_d, ap_d, canonical_src_ip)
            for rule_seq, spec in enumerate(specs, start=1):
                sub = max(0, 9000 - d_idx * 100 - min(rule_seq, 99))
                prio = 20000 + sub
                cookie = (
                    (0x11 << 56)
                    | gen_mask
                    | ((flow_id & 0xFFFF) << 32)
                    | ((d_idx & 0xFFFF) << 16)
                    | (rule_seq & 0xFFFF)
                )
                ipv4_src_match: Any = (
                    spec.val_ipv4
                    if spec.prefix_len == 32
                    else (spec.val_ipv4, spec.mask_ipv4)
                )
                mods.append(
                    parser.OFPFlowMod(
                        datapath=datapath,
                        cookie=cookie,
                        priority=prio,
                        match=parser.OFPMatch(
                            eth_type=ETH_TYPE_IPV4,
                            ip_proto=IPPROTO_UDP,
                            ipv4_dst=rep_dst_ip,
                            ipv4_src=ipv4_src_match,
                        ),
                        instructions=[
                            parser.OFPInstructionActions(ofproto.OFPIT_APPLY_ACTIONS, actions)
                        ],
                    )
                )
                digest_lines.append(
                    f"rep:{prio}:{spec.val_ipv4}/{spec.prefix_len}:tr={tr_d}:ap={ap_d}:rw={int(self.params.egress_rewrite)}"
                )
            prev_k = kd

        return mods, "\n".join(digest_lines)

    def _build_delete_gen_msgs(
        self, datapath: Any, flow_id: int, gen_bit: int
    ) -> list[Any]:
        ofproto = getattr(datapath, "ofproto", ofproto_v1_3)
        parser = getattr(datapath, "ofproto_parser", ofproto_v1_3_parser)
        gen_mask = (int(gen_bit) & 1) << 55
        cookie_mask = 0xFF80FFFF00000000
        msgs: list[Any] = []
        for tag in (0x10, 0x11):
            cookie = (tag << 56) | gen_mask | ((flow_id & 0xFFFF) << 32)
            msgs.append(
                parser.OFPFlowMod(
                    datapath=datapath,
                    cookie=cookie,
                    cookie_mask=cookie_mask,
                    table_id=0,
                    command=ofproto.OFPFC_DELETE,
                    out_port=ofproto.OFPP_ANY,
                    out_group=ofproto.OFPG_ANY,
                )
            )
        return msgs

    def _compile_switch_tree_plans(
        self, datapaths_override: Optional[dict[int, Any]] = None
    ) -> dict[tuple[int, int], SwitchFlowModPlan]:
        dp_map = datapaths_override if datapaths_override is not None else self.datapaths
        plans: dict[tuple[int, int], SwitchFlowModPlan] = {}
        if self.ingress_dpid == 0 or not dp_map:
            return plans

        # Shortest-path tree rooted at ingress_dpid over LLDP adj
        all_nodes = set(dp_map.keys()) | set(self.adj.keys())
        dist: dict[int, float] = {n: float("inf") for n in all_nodes}
        parent_link: dict[int, tuple[int, int]] = {}
        visited: set[int] = set()
        dist[self.ingress_dpid] = 0.0
        pq: list[tuple[float, int]] = [(0.0, self.ingress_dpid)]
        while pq:
            d_u, u = heapq.heappop(pq)
            if u in visited:
                continue
            visited.add(u)
            for e in self.adj.get(u, []):
                cand = d_u + e.cost
                if cand < dist.get(e.dst_dpid, float("inf")) - 1e-12:
                    dist[e.dst_dpid] = cand
                    parent_link[e.dst_dpid] = (u, e.src_port)
                    heapq.heappush(pq, (cand, e.dst_dpid))

        for flow_id, fl in self._flow_by_id.items():
            active_aps = [
                (ap_id, k_j)
                for (fid, ap_id), k_j in sorted(self.active_layers.items())
                if fid == flow_id and ap_id in self.ap_attachments
            ]
            canon_src = self.canonical_src_ips.get(flow_id, "10.1.0.10")

            in_tree: set[int] = set()
            k_max_sw: dict[int, int] = {}
            tree_child_by_port: dict[int, dict[int, int]] = {}

            for ap_id, k_j in active_aps:
                eg_dpid, _ = self.ap_attachments[ap_id]
                if eg_dpid != self.ingress_dpid and eg_dpid not in parent_link:
                    continue
                cur = eg_dpid
                while True:
                    in_tree.add(cur)
                    k_max_sw[cur] = max(k_max_sw.get(cur, 0), k_j)
                    if cur == self.ingress_dpid:
                        break
                    p_info = parent_link.get(cur)
                    if p_info is None:
                        break
                    p_sw, out_p = p_info
                    tree_child_by_port.setdefault(p_sw, {})[out_p] = cur
                    cur = p_sw

            for dpid, dp in dp_map.items():
                key = (dpid, flow_id)
                old_digest = self.installed_digest.get(key, "")
                if dpid not in in_tree:
                    if old_digest:
                        old_gen = self.installed_gen_bit.get(key, 0)
                        plans[key] = SwitchFlowModPlan(
                            dpid=dpid,
                            new_gen_bit=old_gen,
                            old_gen_bit=old_gen,
                            is_update=False,
                            digest="",
                            add_msgs=[],
                            del_msgs=self._build_delete_gen_msgs(dp, flow_id, old_gen),
                            rule_count=0,
                        )
                    continue

                transit_port_reqs: dict[int, int] = {}
                for out_p, child_dpid in tree_child_by_port.get(dpid, {}).items():
                    transit_port_reqs[out_p] = max(
                        transit_port_reqs.get(out_p, 0), k_max_sw.get(child_dpid, 0)
                    )
                transit_ports = sorted(transit_port_reqs.keys())

                ap_port_reqs: dict[int, int] = {}
                for ap_id, k_j in active_aps:
                    att_dpid, att_port = self.ap_attachments[ap_id]
                    if att_dpid == dpid:
                        ap_port_reqs[att_port] = max(ap_port_reqs.get(att_port, 0), k_j)
                ap_ports = sorted(ap_port_reqs.keys())

                _, canon_digest = self._build_flow_mods_for_switch_gen(
                    dp,
                    flow_id,
                    fl.l_max,
                    transit_ports,
                    ap_ports,
                    transit_port_reqs,
                    ap_port_reqs,
                    canon_src,
                    0,
                )
                if canon_digest == old_digest:
                    continue

                if not old_digest:
                    new_gen = 0
                    add_msgs, _ = self._build_flow_mods_for_switch_gen(
                        dp,
                        flow_id,
                        fl.l_max,
                        transit_ports,
                        ap_ports,
                        transit_port_reqs,
                        ap_port_reqs,
                        canon_src,
                        new_gen,
                    )
                    plans[key] = SwitchFlowModPlan(
                        dpid=dpid,
                        new_gen_bit=new_gen,
                        old_gen_bit=0,
                        is_update=False,
                        digest=canon_digest,
                        add_msgs=add_msgs,
                        del_msgs=[],
                        rule_count=len(add_msgs),
                    )
                else:
                    old_gen = self.installed_gen_bit.get(key, 0)
                    new_gen = old_gen ^ 1
                    add_msgs, _ = self._build_flow_mods_for_switch_gen(
                        dp,
                        flow_id,
                        fl.l_max,
                        transit_ports,
                        ap_ports,
                        transit_port_reqs,
                        ap_port_reqs,
                        canon_src,
                        new_gen,
                    )
                    del_msgs = self._build_delete_gen_msgs(dp, flow_id, old_gen)
                    plans[key] = SwitchFlowModPlan(
                        dpid=dpid,
                        new_gen_bit=new_gen,
                        old_gen_bit=old_gen,
                        is_update=True,
                        digest=canon_digest,
                        add_msgs=add_msgs,
                        del_msgs=del_msgs,
                        rule_count=len(add_msgs),
                    )

        return plans

    def _apply_switch_plans(
        self, plans: dict[tuple[int, int], SwitchFlowModPlan]
    ) -> None:
        for (dpid, flow_id), plan in plans.items():
            dp = self.datapaths.get(dpid)
            if dp is None:
                continue

            if not plan.digest:
                for dmsg in plan.del_msgs:
                    dp.send_msg(dmsg)
                    self.flow_mods_sent += 1
                self.installed_digest.pop((dpid, flow_id), None)
                self.installed_rule_counts.pop((dpid, flow_id), None)
                continue

            # If a previous barrier delete for (dpid, flow_id) is still pending, flush it first
            for (pd_dp, pd_xid) in list(self.pending_barriers.keys()):
                if pd_dp == dpid and self.pending_barriers[(pd_dp, pd_xid)][0] == flow_id:
                    pfid, pgen, _, pneed = self.pending_barriers.pop((pd_dp, pd_xid))
                    if pneed:
                        for dmsg in self._build_delete_gen_msgs(dp, pfid, pgen):
                            dp.send_msg(dmsg)
                            self.flow_mods_sent += 1

            # Step 1 & 2: Make-Before-Break OFPFC_ADD with new generation bit
            for amsg in plan.add_msgs:
                dp.send_msg(amsg)
                self.flow_mods_sent += 1

            # Step 3 & 4: Send OFPBarrierRequest -> delete old generation on EventOFPBarrierReply
            barrier = dp.ofproto_parser.OFPBarrierRequest(dp)
            xid = dp.set_xid(barrier)
            t_send_ns = time.monotonic_ns()
            if plan.is_update and plan.del_msgs:
                self.pending_barriers[(dpid, int(xid))] = (
                    flow_id,
                    plan.old_gen_bit,
                    t_send_ns,
                    1,
                )
            else:
                self.pending_barriers[(dpid, int(xid))] = (
                    flow_id,
                    plan.old_gen_bit,
                    t_send_ns,
                    0,
                )
            dp.send_msg(barrier)

            self.installed_gen_bit[(dpid, flow_id)] = plan.new_gen_bit
            self.installed_digest[(dpid, flow_id)] = plan.digest
            self.installed_rule_counts[(dpid, flow_id)] = plan.rule_count

    @set_ev_cls(ofp_event.EventOFPBarrierReply, MAIN_DISPATCHER)
    def barrier_reply_handler(self, ev: Any) -> None:
        msg = ev.msg
        dp = msg.datapath
        dpid = int(dp.id)
        xid = int(msg.xid)
        pend = self.pending_barriers.pop((dpid, xid), None)
        if pend is None:
            return
        flow_id, old_gen, t_send_ns, need_del = pend
        rtt_us = max(0.0, (time.monotonic_ns() - t_send_ns) / 1000.0)
        self.last_barrier_rtt_us = rtt_us
        self.barrier_rtts_us.append(rtt_us)
        if need_del:
            for dmsg in self._build_delete_gen_msgs(dp, flow_id, old_gen):
                dp.send_msg(dmsg)
                self.flow_mods_sent += 1

    # ========================================================================
    # Epoch Control Loop & Mode 1 Northbound Signalling
    # ========================================================================
    def recompute_and_build_flow_mods(
        self,
        now_sec: Optional[float] = None,
        records: Optional[list[UeRecord]] = None,
        domains: Optional[list[DomainAirtime]] = None,
        trigger: str = "periodic",
        pi_fb: float = 1.0,
        datapaths_override: Optional[dict[int, Any]] = None,
        send_live: bool = False,
    ) -> tuple[list[PairDecision], list[FlowTxCapDecision], dict[tuple[int, int], SwitchFlowModPlan]]:
        """Run one V3ControlCore epoch, compile switch FlowMods, and optionally apply + send Mode 1 cap."""
        t_now = time.monotonic() if now_sec is None else float(now_sec)
        if records is not None:
            self.latest_records = list(records)
            for r in records:
                self._seen_telemetry_flows.add(r.flow_id)
        if domains is not None:
            self.latest_domains = list(domains)

        if abs(pi_fb - self.params.feedback_sample_prob) > 1e-9:
            self.params.feedback_sample_prob = float(pi_fb)
            self.core.configure(self.params, self.flows)

        # Silent-departure IGMP lease pruning
        if self.params.enable_silent_lease_pruning:
            fresh_telem_pairs = {
                (r.flow_id, r.ap_id)
                for r in self.latest_records
                if r.last_report_sec < 0.0
                or (t_now - r.last_report_sec) <= self.params.stale_timeout_sec
            }
            for key in list(self.igmp_subscribers.keys()):
                if key not in fresh_telem_pairs:
                    join_t = self.igmp_last_join_time.get(key, 0.0)
                    if (t_now - join_t) >= self.params.stale_timeout_sec:
                        self.igmp_subscribers.pop(key, None)

        subs = [
            ApSubscription(
                flow_id=fid,
                ap_id=ap_id,
                channel_id=self.ap_channels.get(ap_id, 56),
                subscribed=True,
            )
            for (fid, ap_id), hosts in self.igmp_subscribers.items()
            if hosts
        ]
        self.core.set_subscriptions(subs)

        pair_decisions, flow_caps = self.core.step_epoch(
            now_sec=t_now,
            records=self.latest_records,
            domains=self.latest_domains,
            nonsdn_n2plus_mode=False,
        )
        self.epoch_idx += 1

        self.active_layers.clear()
        for pd in pair_decisions:
            key = (pd.flow_id, pd.ap_id)
            self.active_layers[key] = pd.selected_layer
            self.last_active_layers[key] = pd.selected_layer
            if self.epoch_idx >= 2:
                self.steady_layer_samples.setdefault(key, []).append(
                    (pd.selected_layer, pd.r_prov)
                )

        plans = self._compile_switch_tree_plans(datapaths_override=datapaths_override)
        if send_live:
            self._apply_switch_plans(plans)
            if self.sdn_mode == 1:
                self._emit_mode1_northbound_caps(flow_caps, t_now)

        total_tcam = sum(self.installed_rule_counts.values())
        cap_by_flow = {fc.flow_id: fc for fc in flow_caps}
        if self._csv_writer is not None:
            elapsed = t_now - self._start_time_mono
            for pd in pair_decisions:
                fc = cap_by_flow.get(pd.flow_id)
                self._csv_writer.writerow(
                    [
                        self.epoch_idx,
                        round(elapsed, 4),
                        trigger,
                        pd.flow_id,
                        pd.ap_id,
                        pd.k_qc,
                        pd.k_cg,
                        pd.selected_layer,
                        pd.r_target,
                        pd.r_prov,
                        round(pd.delta_r, 4),
                        fc.tx_cap_layers if fc else 0,
                        total_tcam,
                        self.flow_mods_sent,
                        round(self.last_barrier_rtt_us, 3),
                        1 if pd.aw_freeze else 0,
                    ]
                )
            self._csv_file.flush()

        return pair_decisions, flow_caps, plans

    def _emit_mode1_northbound_caps(
        self, flow_caps: list[FlowTxCapDecision], now_sec: float
    ) -> None:
        if self._udp_cap_sock is None:
            self._udp_cap_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        for fc in flow_caps:
            target = self.northbound_targets.get(fc.flow_id)
            if target is None:
                continue
            fl = self._flow_by_id.get(fc.flow_id, FlowConfig(flow_id=fc.flow_id))
            if fc.source_gated:
                if fc.flow_id in self._seen_telemetry_flows:
                    wire_cap = NORTHBOUND_GATE_SOURCE
                else:
                    wire_cap = int(fl.l_max)
            else:
                wire_cap = int(fc.tx_cap_layers)

            prev = self._last_cap_sent.get(fc.flow_id)
            if (
                prev is None
                or prev[0] != wire_cap
                or (now_sec - prev[1]) >= self.lease_refresh_sec
            ):
                pkt = pack_northbound_cap_8b(fc.flow_id, wire_cap, fc.tx_headroom)
                try:
                    self._udp_cap_sock.sendto(pkt, target)
                except OSError:
                    pass
                self._last_cap_sent[fc.flow_id] = (wire_cap, now_sec)

    def ingest_telemetry_snapshot(
        self, snapshot: dict[str, Any], send_live: bool = True
    ) -> tuple[list[PairDecision], list[FlowTxCapDecision], dict[tuple[int, int], SwitchFlowModPlan]]:
        trigger = str(snapshot.get("trigger", "periodic"))
        now_sec = float(
            snapshot.get("monotonic_sec", snapshot.get("timestamp_sec", time.monotonic()))
        )
        if trigger == "emergency" and (
            now_sec - self._last_epoch_sec < self.params.min_early_epoch_gap_sec
        ):
            return [], [], {}
        self._last_epoch_sec = now_sec

        pi_fb = float(snapshot.get("pi_fb", 1.0))
        recs: list[UeRecord] = []
        for rec in snapshot.get("records", []):
            ap_id = int(rec.get("ap_id", 1))
            fid = int(rec.get("flow_id", 1))
            ch_id = int(rec.get("channel_id", self.ap_channels.get(ap_id, 56)))
            age_sec = float(rec.get("age_sec", 0.0))
            recs.append(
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
                    last_report_sec=max(0.0, now_sec - max(0.0, age_sec)),
                    active_codec_id=int(rec.get("active_codec_id", 0)),
                )
            )

        return self.recompute_and_build_flow_mods(
            now_sec=now_sec,
            records=recs,
            trigger=trigger,
            pi_fb=pi_fb,
            send_live=send_live,
        )

    # ========================================================================
    # 1 Hz Port/Flow Stats & Background Hub Loops
    # ========================================================================
    @set_ev_cls(ofp_event.EventOFPPortStatsReply, MAIN_DISPATCHER)
    def port_stats_reply_handler(self, ev: Any) -> None:
        dp = ev.msg.datapath
        dpid = int(dp.id)
        now = time.monotonic()
        for stat in ev.msg.body:
            p_no = int(stat.port_no)
            if p_no > dp.ofproto.OFPP_MAX:
                continue
            prev = self.port_stats_bytes.get((dpid, p_no))
            if prev is not None:
                dt = now - prev[2]
                if dt > 1e-3:
                    rx_mbps = max(0.0, (stat.rx_bytes - prev[0]) * 8.0 / (dt * 1e6))
                    tx_mbps = max(0.0, (stat.tx_bytes - prev[1]) * 8.0 / (dt * 1e6))
                    self.port_rates_mbps[(dpid, p_no)] = (rx_mbps, tx_mbps)
            self.port_stats_bytes[(dpid, p_no)] = (
                int(stat.rx_bytes),
                int(stat.tx_bytes),
                now,
            )

    @set_ev_cls(ofp_event.EventOFPFlowStatsReply, MAIN_DISPATCHER)
    def flow_stats_reply_handler(self, ev: Any) -> None:
        dpid = int(ev.msg.datapath.id)
        self.switch_tcam_counts[dpid] = len(ev.msg.body)

    def _lldp_and_stats_loop(self) -> None:
        last_lldp = 0.0
        last_stats = 0.0
        while self._running:
            now = time.monotonic()
            if now - last_lldp >= self.lldp_interval_sec:
                for dp in list(self.datapaths.values()):
                    self._send_lldp_probes_for_switch(dp)
                last_lldp = now
            if now - last_stats >= self.stats_interval_sec:
                for dp in list(self.datapaths.values()):
                    parser = dp.ofproto_parser
                    ofp = dp.ofproto
                    dp.send_msg(parser.OFPPortStatsRequest(dp, 0, ofp.OFPP_ANY))
                    dp.send_msg(parser.OFPFlowStatsRequest(dp))
                last_stats = now
            hub.sleep(0.25)

    def _telemetry_tcp_loop(self) -> None:
        while self._running:
            sock: Optional[socket.socket] = None
            try:
                sock = socket.create_connection(
                    (self.telemetry_ip, self.telemetry_port), timeout=2.0
                )
                sock.settimeout(1.0)
                buf = b""
                while self._running:
                    try:
                        chunk = sock.recv(4096)
                    except socket.timeout:
                        continue
                    if not chunk:
                        break
                    buf += chunk
                    while b"\n" in buf:
                        line, buf = buf.split(b"\n", 1)
                        text = line.decode("utf-8", errors="ignore").strip()
                        if not text:
                            continue
                        try:
                            snap = json.loads(text)
                        except json.JSONDecodeError:
                            continue
                        self.ingest_telemetry_snapshot(snap, send_live=True)
            except OSError:
                hub.sleep(0.5)
            finally:
                if sock is not None:
                    try:
                        sock.close()
                    except Exception:
                        pass

    def _duration_watchdog(self) -> None:
        hub.sleep(self.duration_sec)
        self._running = False
        self.close()
        os._exit(0)


def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="App 6: Pure os-ken 5.0.0 OpenFlow 1.3 SDN AL-FEC Controller"
    )
    p.add_argument("--config", default="", help="Optional JSON controller config path")
    p.add_argument("--ofp-listen-host", default="0.0.0.0")
    p.add_argument("--ofp-tcp-listen-port", type=int, default=6653)
    p.add_argument("--telemetry-ip", default=None)
    p.add_argument("--telemetry-port", type=int, default=None)
    p.add_argument("--sdn-mode", type=int, choices=[0, 1], default=None)
    p.add_argument("--l-max", type=int, default=None)
    p.add_argument("--layer-schedule", default=None)
    p.add_argument("--comp-mode", default=None)
    p.add_argument("--egress-rewrite", action="store_true", default=None)
    p.add_argument("--stats-csv", default=None)
    p.add_argument("--summary-json", default=None)
    p.add_argument("--duration-sec", type=float, default=None)
    p.add_argument("--quiet", action="store_true")
    return p


def main() -> int:
    args = build_arg_parser().parse_args()
    cfg_data: dict[str, Any] = {}
    cfg_path = args.config or os.environ.get("SDN_FEC_CTRL_CONFIG", "").strip()
    if cfg_path and Path(cfg_path).is_file():
        cfg_data = json.loads(Path(cfg_path).read_text(encoding="utf-8"))

    overrides = {
        "telemetry_ip": args.telemetry_ip,
        "telemetry_port": args.telemetry_port,
        "sdn_mode": args.sdn_mode,
        "l_max": args.l_max,
        "layer_schedule": args.layer_schedule,
        "comp_mode": args.comp_mode,
        "egress_rewrite": args.egress_rewrite,
        "stats_csv": args.stats_csv,
        "summary_json": args.summary_json,
        "duration_sec": args.duration_sec,
    }
    for k, v in overrides.items():
        if v is not None:
            cfg_data[k] = v
    if args.quiet:
        cfg_data["quiet"] = True

    listen_host = str(cfg_data.get("ofp_listen_host", args.ofp_listen_host))
    listen_port = int(cfg_data.get("ofp_tcp_listen_port", args.ofp_tcp_listen_port))

    os.environ["SDN_FEC_CTRL_RESOLVED_JSON"] = json.dumps(cfg_data)
    CONF([])
    CONF.set_override("ofp_listen_host", listen_host)
    CONF.set_override("ofp_tcp_listen_port", listen_port)

    def _handle_sig(_signum: int, _frame: Any) -> None:
        brick = app_manager.lookup_service_brick("SdnFecController")
        if brick is not None:
            brick.close()
        raise SystemExit(0)

    signal.signal(signal.SIGINT, _handle_sig)
    signal.signal(signal.SIGTERM, _handle_sig)

    if not cfg_data.get("quiet", False):
        print(
            f"[sdn_fec_controller] os-ken OF1.3 listening on {listen_host}:{listen_port} "
            f"sdn_mode={cfg_data.get('sdn_mode', 0)}",
            flush=True,
        )
    app_manager.AppManager.run_apps(["sdn_fec_controller"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
