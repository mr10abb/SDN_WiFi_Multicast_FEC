"""Pure Linux/OVS/tc command builders and HybridMininetFabric lifecycle manager."""

from __future__ import annotations

from collections import deque
import ipaddress
from pathlib import Path
import re
import subprocess
import time
from typing import Any, Optional

from topology_config import (
    ApZoneSpec,
    ChannelGemodelSpec,
    TopologyConfig,
    solve_gemodel_params,
)


def build_host_net_commands(ifname: str) -> list[list[str]]:
    """Build namespace sysctl and multicast route commands for a testbed host."""
    return [
        ["sysctl", "-qw", "net.ipv4.conf.all.rp_filter=0"],
        ["sysctl", "-qw", f"net.ipv4.conf.{ifname}.rp_filter=0"],
        ["sysctl", "-qw", f"net.ipv4.conf.{ifname}.force_igmp_version=2"],
        ["ip", "route", "replace", "224.0.0.0/4", "dev", ifname],
    ]


def build_ovs_bridge_commands(
    sw_name: str,
    igmp_snooping: bool,
    rstp_enabled: bool,
    trunk_ports_towards_tx: list[str],
    fabric_mode: str = "nonsdn_standalone",
    controller_target: str = "",
    dpid_hex: str = "",
) -> list[list[str]]:
    """Build OVS standalone L2 or OpenFlow 1.3 bridge configuration commands."""
    if fabric_mode == "sdn_openflow13":
        cmds: list[list[str]] = [
            ["ovs-vsctl", "set", "Bridge", sw_name, "protocols=OpenFlow13"],
            ["ovs-vsctl", "set-fail-mode", sw_name, "secure"],
        ]
        if dpid_hex:
            cmds.append(
                [
                    "ovs-vsctl",
                    "set",
                    "Bridge",
                    sw_name,
                    f"other-config:datapath-id={dpid_hex}",
                ]
            )
        cmds.extend(
            [
                [
                    "ovs-vsctl",
                    "set",
                    "Bridge",
                    sw_name,
                    "stp_enable=false",
                    "rstp_enable=false",
                ],
                [
                    "ovs-vsctl",
                    "set",
                    "Bridge",
                    sw_name,
                    "mcast_snooping_enable=false",
                ],
            ]
        )
        if controller_target:
            cmds.append(["ovs-vsctl", "set-controller", sw_name, controller_target])
        return cmds

    cmds = [
        ["ovs-vsctl", "set-fail-mode", sw_name, "standalone"],
        [
            "ovs-vsctl",
            "set",
            "Bridge",
            sw_name,
            f"rstp_enable={'true' if rstp_enabled else 'false'}",
        ],
    ]
    if not igmp_snooping:
        cmds.append(
            ["ovs-vsctl", "set", "Bridge", sw_name, "mcast_snooping_enable=false"]
        )
    else:
        cmds.append(
            [
                "ovs-vsctl",
                "set",
                "Bridge",
                sw_name,
                "mcast_snooping_enable=true",
                "other_config:mcast-snooping-disable-flood-unregistered=true",
            ]
        )
        for port in trunk_ports_towards_tx:
            cmds.append(
                [
                    "ovs-vsctl",
                    "set",
                    "Port",
                    port,
                    "other_config:mcast-snooping-flood-reports=true",
                ]
            )
    return cmds


def build_ap_air_qdisc_commands(
    sw_ap_ifname: str, ap: ApZoneSpec, ap_qdisc: str = "fifo"
) -> list[list[str]]:
    """Build AP air bottleneck qdisc commands (`fifo` TBF or `wmm_dscp` HTB AC_VI/BE)."""
    cmds: list[list[str]] = []
    if ap.air_rate_mbps > 0.0 and ap_qdisc == "wmm_dscp":
        r_mbit = ap.air_rate_mbps
        half_mbit = max(0.5, 0.5 * r_mbit)
        cmds.extend(
            [
                [
                    "tc",
                    "qdisc",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "root",
                    "handle",
                    "1:",
                    "htb",
                    "default",
                    "20",
                ],
                [
                    "tc",
                    "class",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "parent",
                    "1:",
                    "classid",
                    "1:1",
                    "htb",
                    "rate",
                    f"{r_mbit:g}mbit",
                    "ceil",
                    f"{r_mbit:g}mbit",
                    "quantum",
                    "15000",
                ],
                [
                    "tc",
                    "class",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "parent",
                    "1:1",
                    "classid",
                    "1:10",
                    "htb",
                    "rate",
                    f"{half_mbit:g}mbit",
                    "ceil",
                    f"{r_mbit:g}mbit",
                    "prio",
                    "0",
                    "quantum",
                    "15000",
                ],
                [
                    "tc",
                    "class",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "parent",
                    "1:1",
                    "classid",
                    "1:20",
                    "htb",
                    "rate",
                    f"{half_mbit:g}mbit",
                    "ceil",
                    f"{r_mbit:g}mbit",
                    "prio",
                    "1",
                    "quantum",
                    "15000",
                ],
            ]
        )
        if ap.air_delay_ms > 0.0:
            cmds.append(
                [
                    "tc",
                    "qdisc",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "parent",
                    "1:10",
                    "handle",
                    "10:",
                    "netem",
                    "delay",
                    f"{ap.air_delay_ms:.3f}ms",
                    "limit",
                    "128",
                ]
            )
        else:
            cmds.append(
                [
                    "tc",
                    "qdisc",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "parent",
                    "1:10",
                    "handle",
                    "10:",
                    "pfifo",
                    "limit",
                    "128",
                ]
            )
        cmds.extend(
            [
                [
                    "tc",
                    "qdisc",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "parent",
                    "1:20",
                    "handle",
                    "20:",
                    "fq_codel",
                ],
                [
                    "tc",
                    "filter",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "protocol",
                    "ip",
                    "parent",
                    "1:",
                    "prio",
                    "1",
                    "u32",
                    "match",
                    "ip",
                    "tos",
                    "0x80",
                    "0xfc",
                    "flowid",
                    "1:10",
                ],
            ]
        )
        return cmds

    if ap.air_rate_mbps > 0.0:
        cmds.append(
            [
                "tc",
                "qdisc",
                "replace",
                "dev",
                sw_ap_ifname,
                "root",
                "handle",
                "1:",
                "tbf",
                "rate",
                f"{ap.air_rate_mbps:g}mbit",
                "burst",
                str(ap.air_burst_bytes),
                "latency",
                f"{ap.air_latency_ms:g}ms",
            ]
        )
        if ap.air_delay_ms > 0.0:
            cmds.append(
                [
                    "tc",
                    "qdisc",
                    "replace",
                    "dev",
                    sw_ap_ifname,
                    "parent",
                    "1:1",
                    "handle",
                    "10:",
                    "netem",
                    "delay",
                    f"{ap.air_delay_ms:.3f}ms",
                ]
            )
    elif ap.air_delay_ms > 0.0:
        cmds.append(
            [
                "tc",
                "qdisc",
                "replace",
                "dev",
                sw_ap_ifname,
                "root",
                "netem",
                "delay",
                f"{ap.air_delay_ms:.3f}ms",
            ]
        )
    return cmds


def build_netem_command(ifname: str, channel: ChannelGemodelSpec) -> list[str]:
    """Build `tc qdisc replace ... netem` command from a `ChannelGemodelSpec`."""
    gm = solve_gemodel_params(channel)
    if channel.extra_delay_ms <= 0.0 and gm is None:
        return []
    cmd = ["tc", "qdisc", "replace", "dev", ifname, "root", "netem"]
    if channel.extra_delay_ms > 0.0:
        cmd.extend(["delay", f"{channel.extra_delay_ms:.3f}ms", f"{channel.jitter_ms:.3f}ms"])
    if gm is not None:
        cmd.extend(
            ["loss", "gemodel", f"{gm.p_pct:.6f}%", f"{gm.r_pct:.6f}%", "100%", "0%"]
        )
    return cmd


def build_physical_nic_commands(nic: str) -> list[list[str]]:
    """Build link-up promisc and ethtool offload-disable commands for a physical NIC."""
    return [
        ["ip", "link", "set", "dev", nic, "up", "promisc", "on"],
        [
            "ethtool",
            "-K",
            nic,
            "gro",
            "off",
            "gso",
            "off",
            "tso",
            "off",
            "lro",
            "off",
        ],
    ]


# PascalCase aliases matching spec summary table naming if referenced externally
BuildHostNetCommands = build_host_net_commands
BuildOvsCommands = build_ovs_bridge_commands
BuildTcCommands = build_ap_air_qdisc_commands
BuildPhysicalNicCommands = build_physical_nic_commands
BuildNetemCommand = build_netem_command


def compute_upstream_switch_neighbors(topo: TopologyConfig) -> dict[str, list[str]]:
    """Compute BFS distances from `tx_attach_switch` and return upstream neighbor switch names."""
    adj: dict[str, list[str]] = {sw.name: [] for sw in topo.switches}
    for link in topo.links:
        adj[link.sw_u].append(link.sw_v)
        adj[link.sw_v].append(link.sw_u)

    dist: dict[str, int] = {topo.tx_attach_switch: 0}
    queue: deque[str] = deque([topo.tx_attach_switch])
    while queue:
        cur = queue.popleft()
        for nbr in adj[cur]:
            if nbr not in dist:
                dist[nbr] = dist[cur] + 1
                queue.append(nbr)

    upstream: dict[str, list[str]] = {}
    for sw in topo.switches:
        d_self = dist[sw.name]
        # Include equal-distance neighbors so RSTP backup distribution links also forward IGMP reports.
        upstream[sw.name] = [nbr for nbr in adj[sw.name] if dist[nbr] <= d_self]
    return upstream


def _parse_ipv4_cidrs_from_ip_output(text: str) -> list[str]:
    """Extract IPv4 CIDR addresses (e.g. '10.0.0.1/24') from `ip -o -4 addr show` output."""
    return re.findall(r"\binet\s+(\d+\.\d+\.\d+\.\d+/\d+)\b", text or "")


def _snapshot_ipv4_cidrs(nic: str) -> list[str]:
    """Snapshot all currently assigned IPv4 CIDRs on a Linux network interface."""
    res = subprocess.run(
        ["ip", "-o", "-4", "addr", "show", "dev", nic],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        return []
    return _parse_ipv4_cidrs_from_ip_output(res.stdout)


def _run_host_cmd(cmd: list[str]) -> None:
    """Execute a root-namespace system command, raising RuntimeError on failure."""
    res = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if res.returncode != 0:
        raise RuntimeError(
            f"Command failed (rc={res.returncode}): {' '.join(cmd)}\n"
            f"stdout={res.stdout.strip()}\nstderr={res.stderr.strip()}"
        )


class HybridMininetFabric:
    """Manages a configurable Mininet + OVS L2 fabric with two-stage virtual APs and physical NICs."""

    def __init__(
        self,
        topo: TopologyConfig,
        enable_ctrl_mgmt_veth: Optional[bool] = None,
    ) -> None:
        topo.validate()
        self.topo = topo
        self.enable_ctrl_mgmt_veth = (
            enable_ctrl_mgmt_veth
            if enable_ctrl_mgmt_veth is not None
            else (
                topo.enable_inband_ctrl_host
                or topo.fabric_mode == "sdn_openflow13"
            )
        )
        self.net: Any = None
        self.switches: dict[str, Any] = {}
        self.ap_bridges: dict[int, Any] = {}
        self.hosts: dict[str, Any] = {}
        self.host_ifaces: dict[str, str] = {}
        self.host_ips: dict[str, str] = {}
        self.host_switch_ports: dict[str, tuple[str, str]] = {}
        self.switch_link_ports: dict[tuple[str, str], str] = {}
        self.ap_air_ifaces: dict[int, tuple[str, str]] = {}
        self.ap_switch_ports: dict[int, tuple[str, str]] = {}
        self.ue_bridge_ifaces: dict[int, list[tuple[int, str]]] = {}
        self.ue_host_by_id: dict[int, Any] = {}
        self.unicast_host_by_ap: dict[int, Any] = {}
        self.physical_attachments: list[tuple[str, str]] = []
        self._mgmt_veths: list[str] = []
        self._saved_physical_nic_addrs: dict[str, list[str]] = {}

    def start(self) -> None:
        """Instantiate Mininet switches/hosts/links and configure OVS, sysctl, RSTP, and tc qdiscs."""
        try:
            self._start_impl()
        except Exception:
            self.stop()
            raise

    def _start_impl(self) -> None:
        try:
            from mininet.link import Intf, Link, TCIntf, TCLink
            from mininet.net import Mininet
            from mininet.node import OVSSwitch
        except ImportError as exc:
            raise RuntimeError(
                "Mininet Python bindings are required for live execution"
            ) from exc

        class _R2qTCIntf(TCIntf):
            """TCIntf subclass that applies explicit HTB r2q and bounded class quantum."""

            def config(self, r2q: Optional[int] = None, **params: Any) -> Any:
                self._r2q = r2q
                return super().config(**params)

            def bwCmds(
                self,
                bw: Optional[float] = None,
                speedup: float = 0,
                use_hfsc: bool = False,
                use_tbf: bool = False,
                latency_ms: Optional[float] = None,
                enable_ecn: bool = False,
                enable_red: bool = False,
            ) -> tuple[list[str], str]:
                cmds, parent = super().bwCmds(
                    bw=bw,
                    speedup=speedup,
                    use_hfsc=use_hfsc,
                    use_tbf=use_tbf,
                    latency_ms=latency_ms,
                    enable_ecn=enable_ecn,
                    enable_red=enable_red,
                )
                r2q = getattr(self, "_r2q", None)
                if r2q and not use_hfsc and not use_tbf and len(cmds) >= 2:
                    cmds[0] = f"{cmds[0]} r2q {int(r2q)}"
                    cmds[1] = f"{cmds[1]} quantum 15000"
                return cmds, parent

        class _R2qTCLink(TCLink):
            """TCLink wrapper using `_R2qTCIntf` to prevent kernel HTB quantum warnings."""

            def __init__(self, *args: Any, **kwargs: Any) -> None:
                kwargs.setdefault("cls1", _R2qTCIntf)
                kwargs.setdefault("cls2", _R2qTCIntf)
                super().__init__(*args, **kwargs)

        net = Mininet(
            controller=None,
            switch=OVSSwitch,
            link=TCLink,
            autoSetMacs=True,
            cleanup=False,
        )
        self.net = net

        for sw in self.topo.switches:
            self.switches[sw.name] = net.addSwitch(
                sw.name, dpid=sw.dpid_hex, failMode="standalone"
            )

        for lk in self.topo.links:
            link_obj = net.addLink(
                self.switches[lk.sw_u],
                self.switches[lk.sw_v],
                cls=_R2qTCLink,
                bw=lk.bw_mbps,
                delay=f"{lk.delay_ms:.3f}ms",
                r2q=max(10, int(lk.bw_mbps // 10)),
            )
            self.switch_link_ports[(lk.sw_u, lk.sw_v)] = link_obj.intf1.name
            self.switch_link_ports[(lk.sw_v, lk.sw_u)] = link_obj.intf2.name

        # Core sender, unicast server, optional VNF host, and optional in-band ctrl host
        h_tx = net.addHost(self.topo.tx_host_name, ip=self.topo.tx_host_ip)
        self.hosts[self.topo.tx_host_name] = h_tx
        tx_link = net.addLink(h_tx, self.switches[self.topo.tx_attach_switch], cls=Link)
        self.host_ifaces[self.topo.tx_host_name] = tx_link.intf1.name
        self.host_ips[self.topo.tx_host_name] = str(
            ipaddress.IPv4Interface(self.topo.tx_host_ip).ip
        )
        self.host_switch_ports[self.topo.tx_host_name] = (
            self.topo.tx_attach_switch,
            tx_link.intf2.name,
        )

        h_uc = net.addHost(self.topo.uc_server_name, ip=self.topo.uc_server_ip)
        self.hosts[self.topo.uc_server_name] = h_uc
        uc_link = net.addLink(h_uc, self.switches[self.topo.uc_attach_switch], cls=Link)
        self.host_ifaces[self.topo.uc_server_name] = uc_link.intf1.name
        self.host_ips[self.topo.uc_server_name] = str(
            ipaddress.IPv4Interface(self.topo.uc_server_ip).ip
        )
        self.host_switch_ports[self.topo.uc_server_name] = (
            self.topo.uc_attach_switch,
            uc_link.intf2.name,
        )

        if self.topo.vnf_placement == "dedicated_vnf_host":
            h_vnf = net.addHost(self.topo.vnf_host_name, ip=self.topo.vnf_host_ip)
            self.hosts[self.topo.vnf_host_name] = h_vnf
            vnf_link = net.addLink(
                h_vnf, self.switches[self.topo.vnf_attach_switch], cls=Link
            )
            self.host_ifaces[self.topo.vnf_host_name] = vnf_link.intf1.name
            self.host_ips[self.topo.vnf_host_name] = str(
                ipaddress.IPv4Interface(self.topo.vnf_host_ip).ip
            )
            self.host_switch_ports[self.topo.vnf_host_name] = (
                self.topo.vnf_attach_switch,
                vnf_link.intf2.name,
            )

        if self.topo.enable_inband_ctrl_host:
            h_ctrl = net.addHost(self.topo.ctrl_host_name, ip=self.topo.ctrl_host_ip)
            self.hosts[self.topo.ctrl_host_name] = h_ctrl
            ctrl_link = net.addLink(
                h_ctrl, self.switches[self.topo.ctrl_attach_switch], cls=Link
            )
            self.host_ifaces[self.topo.ctrl_host_name] = ctrl_link.intf1.name
            self.host_ips[self.topo.ctrl_host_name] = str(
                ipaddress.IPv4Interface(self.topo.ctrl_host_ip).ip
            )
            self.host_switch_ports[self.topo.ctrl_host_name] = (
                self.topo.ctrl_attach_switch,
                ctrl_link.intf2.name,
            )

        # Edge AP zones
        for ap in self.topo.ap_zones:
            if ap.mode == "physical":
                self.physical_attachments.append((ap.edge_switch, ap.physical_nic))
                self.ap_switch_ports[ap.ap_id] = (ap.edge_switch, ap.physical_nic)
                continue

            ap_br_name = f"ap{ap.ap_id}_br"
            ap_dpid = f"{(0xA000 + ap.ap_id):016x}"
            ap_br = net.addSwitch(ap_br_name, dpid=ap_dpid, failMode="standalone")
            self.ap_bridges[ap.ap_id] = ap_br

            air_link = net.addLink(self.switches[ap.edge_switch], ap_br, cls=Link)
            self.ap_air_ifaces[ap.ap_id] = (air_link.intf1.name, air_link.intf2.name)
            self.ap_switch_ports[ap.ap_id] = (ap.edge_switch, air_link.intf1.name)
            self.ue_bridge_ifaces[ap.ap_id] = []

            for ue in ap.virtual_ues:
                ue_host = net.addHost(ue.name, ip=ue.ip_cidr)
                self.hosts[ue.name] = ue_host
                self.ue_host_by_id[ue.ue_id] = ue_host
                ue_link = net.addLink(ue_host, ap_br, cls=Link)
                self.host_ifaces[ue.name] = ue_link.intf1.name
                self.ue_bridge_ifaces[ap.ap_id].append((ue.ue_id, ue_link.intf2.name))

            if ap.enable_cohosted_unicast:
                uc_cli = net.addHost(
                    ap.unicast_client_name, ip=ap.unicast_client_ip_cidr
                )
                self.hosts[ap.unicast_client_name] = uc_cli
                self.unicast_host_by_ap[ap.ap_id] = uc_cli
                cli_link = net.addLink(uc_cli, ap_br, cls=Link)
                self.host_ifaces[ap.unicast_client_name] = cli_link.intf1.name

        net.start()

        # Configure host network sysctls and multicast routes
        for host_name, host_node in self.hosts.items():
            ifname = self.host_ifaces[host_name]
            for cmd in build_host_net_commands(ifname):
                out = host_node.cmd(" ".join(cmd))
                if out and "error" in out.lower():
                    raise RuntimeError(f"Host {host_name} cmd '{cmd}' output: {out}")

        # Configure OVS bridges (standalone L2 or OpenFlow 1.3)
        rstp_enabled = self.topo.effective_rstp_enabled()
        upstream_nbrs = compute_upstream_switch_neighbors(self.topo)
        controller_target = (
            f"tcp:{self.topo.ofp_controller_ip}:{self.topo.ofp_controller_port}"
            if self.topo.fabric_mode == "sdn_openflow13"
            else ""
        )
        for sw in self.topo.switches:
            trunk_ports = [
                self.switch_link_ports[(sw.name, nbr)]
                for nbr in upstream_nbrs[sw.name]
                if (sw.name, nbr) in self.switch_link_ports
            ]
            for cmd in build_ovs_bridge_commands(
                sw.name,
                igmp_snooping=self.topo.igmp_snooping,
                rstp_enabled=rstp_enabled,
                trunk_ports_towards_tx=trunk_ports,
                fabric_mode=self.topo.fabric_mode,
                controller_target=controller_target,
                dpid_hex=sw.dpid_hex,
            ):
                _run_host_cmd(cmd)

        # Virtual AP bridges mimic unmodified COTS Wi-Fi APs (always standalone L2)
        for ap_id in self.ap_bridges:
            ap_br_name = f"ap{ap_id}_br"
            for cmd in build_ovs_bridge_commands(
                ap_br_name,
                igmp_snooping=False,
                rstp_enabled=False,
                trunk_ports_towards_tx=[],
                fabric_mode="nonsdn_standalone",
            ):
                _run_host_cmd(cmd)

        # Optional root-ns management veths for :9101 (h_ctrl) and :9102 (Tx/VNF host)
        if self.enable_ctrl_mgmt_veth:
            if self.topo.enable_inband_ctrl_host:
                self._attach_mgmt_veth(
                    root_if="ctrl_mgmt0",
                    ns_if="ctrl_mgmt1",
                    root_cidr="10.101.0.1/30",
                    ns_cidr="10.101.0.2/30",
                    host_node=self.hosts[self.topo.ctrl_host_name],
                )
            active_vnf_host = (
                self.topo.vnf_host_name
                if self.topo.vnf_placement == "dedicated_vnf_host"
                else self.topo.tx_host_name
            )
            self._attach_mgmt_veth(
                root_if="nb_mgmt0",
                ns_if="nb_mgmt1",
                root_cidr="10.102.0.1/30",
                ns_cidr="10.102.0.2/30",
                host_node=self.hosts[active_vnf_host],
            )

        # Attach physical NICs if configured
        for edge_sw, nic in self.physical_attachments:
            if not Path(f"/sys/class/net/{nic}").exists():
                raise RuntimeError(f"Physical NIC '{nic}' not found under /sys/class/net/")
            port_chk = subprocess.run(
                ["ovs-vsctl", "port-to-br", nic],
                capture_output=True,
                text=True,
                check=False,
            )
            if port_chk.returncode == 0 and port_chk.stdout.strip():
                old_br = port_chk.stdout.strip()
                _run_host_cmd(["ovs-vsctl", "--if-exists", "del-port", old_br, nic])
            if nic not in self._saved_physical_nic_addrs:
                self._saved_physical_nic_addrs[nic] = _snapshot_ipv4_cidrs(nic)
            _run_host_cmd(["ip", "-4", "addr", "flush", "dev", nic])
            _run_host_cmd(["ip", "link", "set", "dev", nic, "up", "promisc", "on"])
            for feat in ("gro", "gso", "tso", "lro"):
                subprocess.run(
                    ["ethtool", "-K", nic, feat, "off"],
                    capture_output=True,
                    check=False,
                )
            Intf(nic, node=self.switches[edge_sw])
            _run_host_cmd(["ovs-vsctl", "--may-exist", "add-port", edge_sw, nic])

        if rstp_enabled:
            self._wait_for_rstp_convergence(timeout_sec=10.0)

        # Apply virtual AP air bottlenecks and per-UE Gilbert-Elliott netem channels
        for ap in self.topo.ap_zones:
            if ap.mode != "virtual":
                continue
            sw_ap_if, br_sw_if = self.ap_air_ifaces[ap.ap_id]
            for ifname in (sw_ap_if, br_sw_if):
                for cmd in build_ap_air_qdisc_commands(
                    ifname, ap, ap_qdisc=self.topo.ap_qdisc
                ):
                    _run_host_cmd(cmd)

            ue_map = {ue.ue_id: ue for ue in ap.virtual_ues}
            for ue_id, br_ue_if in self.ue_bridge_ifaces[ap.ap_id]:
                ch = ue_map[ue_id].channel or ap.default_channel
                cmd = build_netem_command(br_ue_if, ch)
                if cmd:
                    _run_host_cmd(cmd)

    def _wait_for_rstp_convergence(self, timeout_sec: float = 10.0) -> None:
        """Poll OVS RSTP state across switches until forwarding settles or timeout expires."""
        deadline = time.monotonic() + timeout_sec
        settled_streak = 0
        while time.monotonic() < deadline:
            all_settled = True
            for sw in self.topo.switches:
                res = subprocess.run(
                    ["ovs-appctl", "rstp/show", sw.name],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                if res.returncode != 0:
                    all_settled = False
                    break
                lines = res.stdout.splitlines()
                has_forwarding = any("Forwarding" in ln for ln in lines)
                has_learning = any("Learning" in ln for ln in lines)
                if not has_forwarding or has_learning:
                    all_settled = False
                    break
            if all_settled:
                settled_streak += 1
                if settled_streak >= 2:
                    return
            else:
                settled_streak = 0
            time.sleep(0.25)

    def _attach_mgmt_veth(
        self,
        root_if: str,
        ns_if: str,
        root_cidr: str,
        ns_cidr: str,
        host_node: Any,
    ) -> None:
        """Create a point-to-point /30 management veth between root ns and a Mininet host."""
        subprocess.run(
            ["ip", "link", "del", root_if], capture_output=True, check=False
        )
        _run_host_cmd(
            ["ip", "link", "add", root_if, "type", "veth", "peer", "name", ns_if]
        )
        self._mgmt_veths.append(root_if)
        _run_host_cmd(["ip", "addr", "replace", root_cidr, "dev", root_if])
        _run_host_cmd(["ip", "link", "set", root_if, "up"])
        _run_host_cmd(["ip", "link", "set", ns_if, "netns", str(host_node.pid)])
        host_node.cmd(f"ip addr replace {ns_cidr} dev {ns_if}")
        host_node.cmd(f"ip link set {ns_if} up")
        host_node.cmd(f"sysctl -qw net.ipv4.conf.{ns_if}.rp_filter=0")

    def export_sdn_attachment_map(self) -> dict[str, Any]:
        """Query OVS OpenFlow port numbers for hosts and AP zones."""
        dpid_map = {sw.name: int(sw.dpid_hex, 16) for sw in self.topo.switches}

        def _query_ofport(ifname: str) -> int:
            res = subprocess.run(
                ["ovs-vsctl", "get", "Interface", ifname, "ofport"],
                capture_output=True,
                text=True,
                check=False,
            )
            if res.returncode != 0:
                return -1
            try:
                return int(res.stdout.strip())
            except ValueError:
                return -1

        hosts_out: dict[str, Any] = {}
        for host_name, (sw_name, sw_if) in self.host_switch_ports.items():
            hosts_out[host_name] = {
                "switch": sw_name,
                "dpid_int": dpid_map[sw_name],
                "ofport_int": _query_ofport(sw_if),
                "sw_ifname": sw_if,
                "ip": self.host_ips.get(host_name, ""),
            }

        aps_out: dict[str, Any] = {}
        for ap in self.topo.ap_zones:
            if ap.ap_id not in self.ap_switch_ports:
                continue
            sw_name, sw_if = self.ap_switch_ports[ap.ap_id]
            aps_out[str(ap.ap_id)] = {
                "ap_id": ap.ap_id,
                "name": ap.name,
                "edge_switch": sw_name,
                "dpid_int": dpid_map[sw_name],
                "ofport_int": _query_ofport(sw_if),
                "sw_ifname": sw_if,
                "mode": ap.mode,
            }

        return {
            "switches": dpid_map,
            "hosts": hosts_out,
            "ap_zones": aps_out,
        }

    def update_ue_channel(self, ue_id: int, new_channel: ChannelGemodelSpec) -> None:
        """Live mid-run update of Gilbert-Elliott netem qdisc for a single virtual UE."""
        new_channel.validate()
        target_if: Optional[str] = None
        for _ap_id, ue_if_list in self.ue_bridge_ifaces.items():
            for uid, br_ue_if in ue_if_list:
                if uid == ue_id:
                    target_if = br_ue_if
                    break
            if target_if is not None:
                break
        if target_if is None:
            raise ValueError(f"Virtual UE id {ue_id} not found in active fabric")
        cmd = build_netem_command(target_if, new_channel)
        if cmd:
            _run_host_cmd(cmd)
        else:
            subprocess.run(
                ["tc", "qdisc", "del", "dev", target_if, "root"],
                capture_output=True,
                check=False,
            )

    def update_ap_channel(self, ap_id: int, channel: ChannelGemodelSpec) -> None:
        """Live mid-run update of Gilbert-Elliott netem qdisc on all UEs of an AP zone."""
        channel.validate()
        if ap_id not in self.ue_bridge_ifaces:
            raise ValueError(f"Virtual AP id {ap_id} not found in active fabric")
        cmd_template = build_netem_command("__IF__", channel)
        for _ue_id, br_ue_if in self.ue_bridge_ifaces[ap_id]:
            if cmd_template:
                cmd = build_netem_command(br_ue_if, channel)
                _run_host_cmd(cmd)
            else:
                subprocess.run(
                    ["tc", "qdisc", "del", "dev", br_ue_if, "root"],
                    capture_output=True,
                    check=False,
                )

    def check_connectivity(self) -> bool:
        """Ping the first virtual UE from `h_tx` to verify end-to-end L2 reachability."""
        h_tx = self.hosts.get(self.topo.tx_host_name)
        if h_tx is None:
            return False
        target_ip: Optional[str] = None
        for ap in self.topo.ap_zones:
            if ap.mode == "virtual" and ap.virtual_ues:
                target_ip = str(ipaddress.IPv4Interface(ap.virtual_ues[0].ip_cidr).ip)
                break
        if target_ip is None:
            return True
        res = h_tx.cmd(f"ping -c 1 -W 2 {target_ip} >/dev/null 2>&1; echo $?")
        try:
            return int(res.strip().splitlines()[-1]) == 0
        except (ValueError, IndexError):
            return False

    def ping_from_tx(self, target_ip: str, count: int = 2, timeout_sec: int = 2) -> bool:
        """Ping an arbitrary IPv4 address from `h_tx` inside the Mininet fabric."""
        h_tx = self.hosts.get(self.topo.tx_host_name)
        if h_tx is None:
            return False
        res = h_tx.cmd(f"ping -c {int(count)} -W {int(timeout_sec)} {target_ip} >/dev/null 2>&1; echo $?")
        try:
            return int(res.strip().splitlines()[-1]) == 0
        except (ValueError, IndexError):
            return False

    def stop(self) -> None:
        """Detach physical NICs, clean up mgmt veths, stop Mininet, delete helper bridges, and restore NIC IPs."""
        try:
            for veth_if in self._mgmt_veths:
                subprocess.run(
                    ["ip", "link", "del", veth_if],
                    capture_output=True,
                    check=False,
                )
            self._mgmt_veths.clear()
            for edge_sw, nic in self.physical_attachments:
                subprocess.run(
                    ["ovs-vsctl", "--if-exists", "del-port", edge_sw, nic],
                    capture_output=True,
                    check=False,
                )
            if self.net is not None:
                try:
                    self.net.stop()
                finally:
                    for ap_id in list(self.ap_bridges):
                        subprocess.run(
                            ["ovs-vsctl", "--if-exists", "del-br", f"ap{ap_id}_br"],
                            capture_output=True,
                            check=False,
                        )
                    self.net = None
        finally:
            for nic, cidrs in list(self._saved_physical_nic_addrs.items()):
                subprocess.run(
                    ["ip", "link", "set", "dev", nic, "promisc", "off", "up"],
                    capture_output=True,
                    check=False,
                )
                for cidr in cidrs:
                    subprocess.run(
                        ["ip", "addr", "replace", cidr, "dev", nic],
                        capture_output=True,
                        check=False,
                    )
            self._saved_physical_nic_addrs.clear()
