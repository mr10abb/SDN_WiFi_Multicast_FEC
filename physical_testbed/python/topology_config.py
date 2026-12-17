"""Configurable topology graph model, validation, and Gilbert-Elliott netem solver."""

from __future__ import annotations

from collections import deque
from dataclasses import asdict, dataclass, field
import ipaddress
import json
from pathlib import Path
from typing import Any, Literal, Optional


RESERVED_TESTBED_IPS = ("10.1.0.20", "10.1.0.254")


@dataclass
class ChannelGemodelSpec:
    """Per-UE or AP-default Gilbert-Elliott channel erasure and delay spec."""

    loss_pct: float = 0.0
    mean_burst_len: float = 1.0
    extra_delay_ms: float = 0.0
    jitter_ms: float = 0.0

    def validate(self) -> None:
        """Validate parameter bounds and Markov realizability l <= b / (b + 1)."""
        if not (0.0 <= self.loss_pct <= 95.0):
            raise ValueError(
                f"loss_pct must be in [0.0, 95.0], got {self.loss_pct}"
            )
        if self.mean_burst_len < 1.0:
            raise ValueError(
                f"mean_burst_len must be >= 1.0, got {self.mean_burst_len}"
            )
        if self.extra_delay_ms < 0.0:
            raise ValueError(
                f"extra_delay_ms must be >= 0.0, got {self.extra_delay_ms}"
            )
        if self.jitter_ms < 0.0:
            raise ValueError(
                f"jitter_ms must be >= 0.0, got {self.jitter_ms}"
            )
        if self.loss_pct > 0.0:
            l = self.loss_pct / 100.0
            b = self.mean_burst_len
            max_realizable_l = b / (b + 1.0)
            if l > max_realizable_l + 1e-9:
                raise ValueError(
                    f"Infeasible Gilbert-Elliott pair (loss_pct={self.loss_pct}, "
                    f"mean_burst_len={self.mean_burst_len}): stationary loss "
                    f"l={l:.6f} exceeds realizable bound b/(b+1)={max_realizable_l:.6f}"
                )


@dataclass(frozen=True)
class NetemGemodelParams:
    """Closed-form parameters for `tc netem loss gemodel`."""

    p_pct: float
    r_pct: float
    h_pct: float = 0.0
    k_pct: float = 100.0


def solve_gemodel_params(channel: ChannelGemodelSpec) -> Optional[NetemGemodelParams]:
    """Solve exact 2-state Gilbert-Elliott parameters for `tc netem gemodel`."""
    channel.validate()
    if channel.loss_pct <= 0.0:
        return None
    l = channel.loss_pct / 100.0
    b = channel.mean_burst_len
    r = 1.0 / b
    p = min(1.0, (l * r) / (1.0 - l))
    return NetemGemodelParams(
        p_pct=100.0 * p,
        r_pct=100.0 * r,
        h_pct=0.0,
        k_pct=100.0,
    )


@dataclass
class VirtualUeSpec:
    """Virtual UE receiver host attached behind a virtual AP bridge."""

    ue_id: int
    name: str
    ip_cidr: str
    channel: Optional[ChannelGemodelSpec] = None
    subscribed: bool = True


@dataclass
class ApZoneSpec:
    """Edge AP zone (either two-stage virtual bottleneck or physical NIC)."""

    ap_id: int
    name: str
    edge_switch: str
    mode: Literal["virtual", "physical"] = "virtual"
    physical_nic: str = ""
    air_rate_mbps: float = 32.0
    air_delay_ms: float = 0.8
    air_burst_bytes: int = 32768
    air_latency_ms: float = 50.0
    default_channel: ChannelGemodelSpec = field(
        default_factory=lambda: ChannelGemodelSpec(1.0, 1.5)
    )
    virtual_ues: list[VirtualUeSpec] = field(default_factory=list)
    enable_cohosted_unicast: bool = False
    unicast_client_name: str = ""
    unicast_client_ip_cidr: str = ""


@dataclass
class SwitchSpec:
    """OVS switch bridge specification."""

    name: str
    dpid_hex: str


@dataclass
class SwitchLinkSpec:
    """Point-to-point wired link between two switches."""

    sw_u: str
    sw_v: str
    bw_mbps: float = 1000.0
    delay_ms: float = 0.2


def _parse_ipv4_iface_in_subnet(
    cidr_str: str, subnet: ipaddress.IPv4Network, label: str
) -> ipaddress.IPv4Interface:
    """Parse an IPv4 CIDR interface and verify membership in `subnet`."""
    try:
        iface = ipaddress.IPv4Interface(cidr_str)
    except (ipaddress.AddressValueError, ipaddress.NetmaskValueError, ValueError) as exc:
        raise ValueError(f"{label} invalid IPv4 CIDR '{cidr_str}': {exc}") from exc
    if iface.ip not in subnet or iface.ip == subnet.network_address or iface.ip == subnet.broadcast_address:
        raise ValueError(
            f"{label} IP '{cidr_str}' is not a valid host address inside subnet {subnet}"
        )
    if iface.network.prefixlen != subnet.prefixlen:
        raise ValueError(
            f"{label} prefixlen /{iface.network.prefixlen} does not match subnet /{subnet.prefixlen}"
        )
    return iface


def _is_valid_dpid_hex(dpid_hex: str) -> bool:
    """Return True if `dpid_hex` is exactly 16 hex digits and non-zero."""
    if len(dpid_hex) != 16:
        return False
    try:
        return int(dpid_hex, 16) > 0
    except ValueError:
        return False


@dataclass
class TopologyConfig:
    """Complete declarative topology configuration for Phase 1-3 experiments."""

    name: str = "tree_3sw"
    subnet_cidr: str = "10.1.0.0/24"
    tx_host_name: str = "h_tx"
    tx_host_ip: str = "10.1.0.10/24"
    tx_attach_switch: str = "s1"
    uc_server_name: str = "h_uc"
    uc_server_ip: str = "10.1.0.50/24"
    uc_attach_switch: str = "s1"
    multicast_group: str = "239.192.1.1"
    udp_port: int = 5001
    switch_mode: Literal["standalone_l2", "openflow13"] = "standalone_l2"
    igmp_snooping: bool = False
    stp_mode: Literal["auto", "on", "off"] = "auto"
    controller_ip: str = "127.0.0.1"
    controller_port: int = 6653
    fabric_mode: Literal["nonsdn_standalone", "sdn_openflow13"] = "nonsdn_standalone"
    ofp_controller_ip: str = "127.0.0.1"
    ofp_controller_port: int = 6653
    enable_inband_ctrl_host: bool = False
    ctrl_host_name: str = "h_ctrl"
    ctrl_host_ip: str = "10.1.0.254/16"
    ctrl_attach_switch: str = "s1"
    ap_qdisc: Literal["wmm_dscp", "fifo"] = "fifo"
    vnf_placement: Literal["colocated_tx", "dedicated_vnf_host"] = "colocated_tx"
    vnf_host_name: str = "h_vnf"
    vnf_host_ip: str = "10.1.0.20/24"
    vnf_attach_switch: str = "s1"
    vnf_in_port: int = 6000
    switches: list[SwitchSpec] = field(default_factory=list)
    links: list[SwitchLinkSpec] = field(default_factory=list)
    ap_zones: list[ApZoneSpec] = field(default_factory=list)

    def has_switch_cycles(self) -> bool:
        """Detect undirected cycles across `(switches, links)` using DFS."""
        adj: dict[str, list[str]] = {sw.name: [] for sw in self.switches}
        for link in self.links:
            if link.sw_u in adj and link.sw_v in adj:
                adj[link.sw_u].append(link.sw_v)
                adj[link.sw_v].append(link.sw_u)

        visited: set[str] = set()

        def dfs(node: str, parent: Optional[str]) -> bool:
            visited.add(node)
            for nbr in adj.get(node, []):
                if nbr == parent:
                    continue
                if nbr in visited:
                    return True
                if dfs(nbr, node):
                    return True
            return False

        for sw in self.switches:
            if sw.name not in visited:
                if dfs(sw.name, None):
                    return True
        return False

    def effective_rstp_enabled(self) -> bool:
        """Return whether OVS RSTP should be enabled for the current topology."""
        if (
            self.fabric_mode == "sdn_openflow13"
            or self.switch_mode != "standalone_l2"
        ):
            return False
        if self.stp_mode == "on":
            return True
        if self.stp_mode == "off":
            return False
        return self.has_switch_cycles()

    def validate(self) -> None:
        """Validate switches, links, connectivity, IP uniqueness, and channel specs."""
        if not self.switches:
            raise ValueError("Topology must define at least 1 switch")

        try:
            subnet = ipaddress.IPv4Network(self.subnet_cidr, strict=False)
        except ValueError as exc:
            raise ValueError(f"Invalid subnet_cidr '{self.subnet_cidr}': {exc}") from exc

        if self.switch_mode not in ("standalone_l2", "openflow13"):
            raise ValueError(f"Invalid switch_mode: {self.switch_mode}")
        if self.stp_mode not in ("auto", "on", "off"):
            raise ValueError(f"Invalid stp_mode: {self.stp_mode}")
        if self.fabric_mode not in ("nonsdn_standalone", "sdn_openflow13"):
            raise ValueError(f"Invalid fabric_mode: {self.fabric_mode}")
        if self.ap_qdisc not in ("wmm_dscp", "fifo"):
            raise ValueError(f"Invalid ap_qdisc: {self.ap_qdisc}")
        if not (1 <= self.ofp_controller_port <= 65535):
            raise ValueError(
                f"ofp_controller_port must be in [1, 65535], got {self.ofp_controller_port}"
            )
        try:
            ipaddress.IPv4Address(self.ofp_controller_ip)
        except ipaddress.AddressValueError as exc:
            raise ValueError(
                f"Invalid ofp_controller_ip '{self.ofp_controller_ip}': {exc}"
            ) from exc
        if self.vnf_placement not in ("colocated_tx", "dedicated_vnf_host"):
            raise ValueError(f"Invalid vnf_placement: {self.vnf_placement}")
        if not (1 <= self.vnf_in_port <= 65535):
            raise ValueError(f"vnf_in_port must be in [1, 65535], got {self.vnf_in_port}")

        try:
            mcast_addr = ipaddress.IPv4Address(self.multicast_group)
        except ipaddress.AddressValueError as exc:
            raise ValueError(f"Invalid multicast_group '{self.multicast_group}': {exc}") from exc
        if not mcast_addr.is_multicast:
            raise ValueError(f"multicast_group '{self.multicast_group}' is not in 224.0.0.0/4")
        if not (1 <= self.udp_port <= 65535):
            raise ValueError(f"udp_port must be in [1, 65535], got {self.udp_port}")

        switch_names: set[str] = set()
        dpids: set[str] = set()
        for sw in self.switches:
            if not sw.name or len(sw.name) > 12 or any(c.isspace() for c in sw.name):
                raise ValueError(f"Invalid switch name '{sw.name}'")
            if sw.name in switch_names:
                raise ValueError(f"Duplicate switch name '{sw.name}'")
            switch_names.add(sw.name)

            dpid_norm = sw.dpid_hex.lower()
            if not _is_valid_dpid_hex(dpid_norm):
                raise ValueError(f"Switch '{sw.name}' has invalid 16-hex dpid_hex '{sw.dpid_hex}'")
            if dpid_norm in dpids:
                raise ValueError(f"Duplicate switch dpid_hex '{sw.dpid_hex}'")
            dpids.add(dpid_norm)

        if self.tx_attach_switch not in switch_names:
            raise ValueError(f"tx_attach_switch '{self.tx_attach_switch}' not in switches")
        if self.uc_attach_switch not in switch_names:
            raise ValueError(f"uc_attach_switch '{self.uc_attach_switch}' not in switches")

        tx_iface = _parse_ipv4_iface_in_subnet(self.tx_host_ip, subnet, "tx_host_ip")
        uc_iface = _parse_ipv4_iface_in_subnet(self.uc_server_ip, subnet, "uc_server_ip")

        if not self.tx_host_name or not self.uc_server_name:
            raise ValueError("tx_host_name and uc_server_name must be non-empty")
        if self.tx_host_name == self.uc_server_name:
            raise ValueError(f"Duplicate host name '{self.tx_host_name}'")
        if tx_iface.ip == uc_iface.ip:
            raise ValueError(f"tx_host_ip and uc_server_ip collide on {tx_iface.ip}")

        used_host_names: set[str] = {self.tx_host_name, self.uc_server_name}
        used_ips: set[ipaddress.IPv4Address] = {tx_iface.ip, uc_iface.ip}
        reserved_ips = {ipaddress.IPv4Address(ip) for ip in RESERVED_TESTBED_IPS}
        for res_ip in reserved_ips:
            if res_ip in used_ips:
                raise ValueError(f"Host IP collides with reserved Phase 2/3 IP {res_ip}")

        if self.vnf_placement == "dedicated_vnf_host":
            if self.vnf_attach_switch not in switch_names:
                raise ValueError(
                    f"vnf_attach_switch '{self.vnf_attach_switch}' not in switches"
                )
            if not self.vnf_host_name or self.vnf_host_name in used_host_names:
                raise ValueError(
                    f"Invalid or duplicate vnf_host_name '{self.vnf_host_name}'"
                )
            used_host_names.add(self.vnf_host_name)
            vnf_iface = _parse_ipv4_iface_in_subnet(
                self.vnf_host_ip, subnet, "vnf_host_ip"
            )
            if vnf_iface.ip in used_ips:
                raise ValueError(
                    f"vnf_host_ip '{self.vnf_host_ip}' collides with existing host IP"
                )
            if vnf_iface.ip == ipaddress.IPv4Address("10.1.0.254"):
                raise ValueError(
                    "vnf_host_ip collides with reserved logging host IP 10.1.0.254"
                )
            used_ips.add(vnf_iface.ip)

        if self.enable_inband_ctrl_host:
            if self.ctrl_attach_switch not in switch_names:
                raise ValueError(
                    f"ctrl_attach_switch '{self.ctrl_attach_switch}' not in switches"
                )
            if not self.ctrl_host_name or self.ctrl_host_name in used_host_names:
                raise ValueError(
                    f"Invalid or duplicate ctrl_host_name '{self.ctrl_host_name}'"
                )
            used_host_names.add(self.ctrl_host_name)
            try:
                ctrl_iface = ipaddress.IPv4Interface(self.ctrl_host_ip)
            except (ipaddress.AddressValueError, ipaddress.NetmaskValueError, ValueError) as exc:
                raise ValueError(
                    f"ctrl_host_ip invalid IPv4 CIDR '{self.ctrl_host_ip}': {exc}"
                ) from exc
            if (
                ctrl_iface.ip not in subnet
                or ctrl_iface.ip == subnet.network_address
                or ctrl_iface.ip == subnet.broadcast_address
            ):
                raise ValueError(
                    f"ctrl_host_ip '{self.ctrl_host_ip}' is not a valid host address inside subnet {subnet}"
                )
            if ctrl_iface.ip in used_ips:
                raise ValueError(
                    f"ctrl_host_ip '{self.ctrl_host_ip}' collides with existing host IP"
                )
            used_ips.add(ctrl_iface.ip)

        # Validate links and connectivity
        seen_pairs: set[tuple[str, str]] = set()
        adj: dict[str, list[str]] = {name: [] for name in switch_names}
        for link in self.links:
            if link.sw_u not in switch_names:
                raise ValueError(f"Link endpoint '{link.sw_u}' not in switches")
            if link.sw_v not in switch_names:
                raise ValueError(f"Link endpoint '{link.sw_v}' not in switches")
            if link.sw_u == link.sw_v:
                raise ValueError(f"Self-loop switch link on '{link.sw_u}' is not allowed")
            if link.bw_mbps <= 0.0:
                raise ValueError(f"Link ({link.sw_u}, {link.sw_v}) bw_mbps must be > 0")
            if link.delay_ms < 0.0:
                raise ValueError(f"Link ({link.sw_u}, {link.sw_v}) delay_ms must be >= 0")
            pair = (min(link.sw_u, link.sw_v), max(link.sw_u, link.sw_v))
            if pair in seen_pairs:
                raise ValueError(f"Duplicate switch link between {pair[0]} and {pair[1]}")
            seen_pairs.add(pair)
            adj[link.sw_u].append(link.sw_v)
            adj[link.sw_v].append(link.sw_u)

        visited: set[str] = set()
        queue: deque[str] = deque([self.tx_attach_switch])
        visited.add(self.tx_attach_switch)
        while queue:
            cur = queue.popleft()
            for nbr in adj[cur]:
                if nbr not in visited:
                    visited.add(nbr)
                    queue.append(nbr)
        if len(visited) != len(switch_names):
            unreachable = sorted(switch_names - visited)
            raise ValueError(f"Disconnected switch graph; unreachable from {self.tx_attach_switch}: {unreachable}")

        # Validate AP zones and UEs
        seen_ap_ids: set[int] = set()
        seen_ap_names: set[str] = set()
        seen_ue_ids: set[int] = set()
        for ap in self.ap_zones:
            if ap.ap_id < 1 or ap.ap_id in seen_ap_ids:
                raise ValueError(f"Invalid or duplicate ap_id {ap.ap_id}")
            seen_ap_ids.add(ap.ap_id)
            if not ap.name or ap.name in seen_ap_names:
                raise ValueError(f"Invalid or duplicate AP zone name '{ap.name}'")
            seen_ap_names.add(ap.name)
            if ap.edge_switch not in switch_names:
                raise ValueError(f"AP '{ap.name}' edge_switch '{ap.edge_switch}' not in switches")
            if ap.mode == "physical":
                if not ap.physical_nic.strip():
                    raise ValueError(f"Physical AP '{ap.name}' requires non-empty physical_nic")
                continue
            if ap.mode != "virtual":
                raise ValueError(f"AP '{ap.name}' has invalid mode '{ap.mode}'")

            if ap.air_delay_ms < 0.0:
                raise ValueError(f"AP '{ap.name}' air_delay_ms must be >= 0")
            if ap.air_burst_bytes <= 0 or ap.air_latency_ms <= 0.0:
                raise ValueError(f"AP '{ap.name}' TBF burst and latency must be > 0")
            ap.default_channel.validate()

            for ue in ap.virtual_ues:
                if ue.ue_id < 1 or ue.ue_id in seen_ue_ids:
                    raise ValueError(f"Invalid or duplicate ue_id {ue.ue_id}")
                seen_ue_ids.add(ue.ue_id)
                if not ue.name or len(ue.name) > 10 or ue.name in used_host_names:
                    raise ValueError(f"Invalid or duplicate UE host name '{ue.name}'")
                used_host_names.add(ue.name)

                ue_iface = _parse_ipv4_iface_in_subnet(ue.ip_cidr, subnet, f"UE '{ue.name}' ip_cidr")
                if ue_iface.ip in used_ips or ue_iface.ip in reserved_ips:
                    raise ValueError(f"UE '{ue.name}' IP {ue_iface.ip} collides with existing or reserved IP")
                used_ips.add(ue_iface.ip)
                if ue.channel is not None:
                    ue.channel.validate()

            if ap.enable_cohosted_unicast:
                if not ap.unicast_client_name or ap.unicast_client_name in used_host_names:
                    raise ValueError(
                        f"AP '{ap.name}' invalid or duplicate unicast_client_name '{ap.unicast_client_name}'"
                    )
                used_host_names.add(ap.unicast_client_name)
                uc_cli_iface = _parse_ipv4_iface_in_subnet(
                    ap.unicast_client_ip_cidr,
                    subnet,
                    f"AP '{ap.name}' unicast_client_ip_cidr",
                )
                if uc_cli_iface.ip in used_ips or uc_cli_iface.ip in reserved_ips:
                    raise ValueError(
                        f"AP '{ap.name}' unicast_client_ip_cidr {uc_cli_iface.ip} collides with existing or reserved IP"
                    )
                used_ips.add(uc_cli_iface.ip)

    def to_dict(self) -> dict[str, Any]:
        """Serialize topology configuration to a plain JSON-compatible dictionary."""
        return asdict(self)

    def to_json(self, indent: int = 2) -> str:
        """Serialize topology configuration to a formatted JSON string."""
        return json.dumps(self.to_dict(), indent=indent) + "\n"

    def save_json(self, path: str | Path) -> Path:
        """Write topology JSON to `path` and return the resolved Path."""
        out = Path(path)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(self.to_json(), encoding="utf-8")
        return out

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> TopologyConfig:
        """Reconstruct a validated `TopologyConfig` from a parsed dictionary."""
        switches = [SwitchSpec(**sw) for sw in data.get("switches", [])]
        links = [SwitchLinkSpec(**lk) for lk in data.get("links", [])]
        ap_zones: list[ApZoneSpec] = []
        for ap_raw in data.get("ap_zones", []):
            default_ch = ChannelGemodelSpec(**ap_raw.get("default_channel", {}))
            ues = []
            for ue_raw in ap_raw.get("virtual_ues", []):
                ch_raw = ue_raw.get("channel")
                ue_ch = ChannelGemodelSpec(**ch_raw) if ch_raw is not None else None
                ues.append(
                    VirtualUeSpec(
                        ue_id=int(ue_raw["ue_id"]),
                        name=str(ue_raw["name"]),
                        ip_cidr=str(ue_raw["ip_cidr"]),
                        channel=ue_ch,
                        subscribed=bool(ue_raw.get("subscribed", True)),
                    )
                )
            ap_zones.append(
                ApZoneSpec(
                    ap_id=int(ap_raw["ap_id"]),
                    name=str(ap_raw["name"]),
                    edge_switch=str(ap_raw["edge_switch"]),
                    mode=ap_raw.get("mode", "virtual"),
                    physical_nic=str(ap_raw.get("physical_nic", "")),
                    air_rate_mbps=float(ap_raw.get("air_rate_mbps", 32.0)),
                    air_delay_ms=float(ap_raw.get("air_delay_ms", 0.8)),
                    air_burst_bytes=int(ap_raw.get("air_burst_bytes", 32768)),
                    air_latency_ms=float(ap_raw.get("air_latency_ms", 50.0)),
                    default_channel=default_ch,
                    virtual_ues=ues,
                    enable_cohosted_unicast=bool(ap_raw.get("enable_cohosted_unicast", False)),
                    unicast_client_name=str(ap_raw.get("unicast_client_name", "")),
                    unicast_client_ip_cidr=str(ap_raw.get("unicast_client_ip_cidr", "")),
                )
            )
        cfg = cls(
            name=str(data.get("name", "custom")),
            subnet_cidr=str(data.get("subnet_cidr", "10.1.0.0/24")),
            tx_host_name=str(data.get("tx_host_name", "h_tx")),
            tx_host_ip=str(data.get("tx_host_ip", "10.1.0.10/24")),
            tx_attach_switch=str(data.get("tx_attach_switch", "s1")),
            uc_server_name=str(data.get("uc_server_name", "h_uc")),
            uc_server_ip=str(data.get("uc_server_ip", "10.1.0.50/24")),
            uc_attach_switch=str(data.get("uc_attach_switch", "s1")),
            multicast_group=str(data.get("multicast_group", "239.192.1.1")),
            udp_port=int(data.get("udp_port", 5001)),
            switch_mode=data.get("switch_mode", "standalone_l2"),
            igmp_snooping=bool(data.get("igmp_snooping", False)),
            stp_mode=data.get("stp_mode", "auto"),
            controller_ip=str(data.get("controller_ip", "127.0.0.1")),
            controller_port=int(data.get("controller_port", 6653)),
            fabric_mode=data.get("fabric_mode", "nonsdn_standalone"),
            ofp_controller_ip=str(data.get("ofp_controller_ip", "127.0.0.1")),
            ofp_controller_port=int(data.get("ofp_controller_port", 6653)),
            enable_inband_ctrl_host=bool(data.get("enable_inband_ctrl_host", False)),
            ctrl_host_name=str(data.get("ctrl_host_name", "h_ctrl")),
            ctrl_host_ip=str(data.get("ctrl_host_ip", "10.1.0.254/16")),
            ctrl_attach_switch=str(data.get("ctrl_attach_switch", "s1")),
            ap_qdisc=data.get("ap_qdisc", "fifo"),
            vnf_placement=data.get("vnf_placement", "colocated_tx"),
            vnf_host_name=str(data.get("vnf_host_name", "h_vnf")),
            vnf_host_ip=str(data.get("vnf_host_ip", "10.1.0.20/24")),
            vnf_attach_switch=str(data.get("vnf_attach_switch", "s1")),
            vnf_in_port=int(data.get("vnf_in_port", 6000)),
            switches=switches,
            links=links,
            ap_zones=ap_zones,
        )
        cfg.validate()
        return cfg

    @classmethod
    def from_json(cls, text: str) -> TopologyConfig:
        """Deserialize topology configuration from a JSON string."""
        return cls.from_dict(json.loads(text))

    @classmethod
    def load_json(cls, path: str | Path) -> TopologyConfig:
        """Load and validate a topology JSON file."""
        return cls.from_json(Path(path).read_text(encoding="utf-8"))


def _make_ap_zone(
    ap_id: int,
    edge_switch: str,
    loss_pct: float,
    burst_len: float,
    ues_per_ap: int,
    next_ue_id: int,
    air_rate_mbps: float,
    enable_unicast: bool,
    subscribed: bool = True,
) -> tuple[ApZoneSpec, int]:
    """Create a virtual AP zone with sequential UE IDs and non-colliding 10.1.0.x IPs."""
    ues: list[VirtualUeSpec] = []
    ue_id = next_ue_id
    for _ in range(ues_per_ap):
        ues.append(
            VirtualUeSpec(
                ue_id=ue_id,
                name=f"ue{ue_id}",
                ip_cidr=f"10.1.0.{100 + ue_id}/24",
                channel=None,
                subscribed=subscribed,
            )
        )
        ue_id += 1

    ap = ApZoneSpec(
        ap_id=ap_id,
        name=f"ap{ap_id}",
        edge_switch=edge_switch,
        mode="virtual",
        air_rate_mbps=air_rate_mbps,
        default_channel=ChannelGemodelSpec(loss_pct=loss_pct, mean_burst_len=burst_len),
        virtual_ues=ues,
        enable_cohosted_unicast=enable_unicast,
        unicast_client_name=f"uc_ap{ap_id}" if enable_unicast else "",
        unicast_client_ip_cidr=f"10.1.0.{200 + ap_id}/24" if enable_unicast else "",
    )
    return ap, ue_id


def make_preset_topology(
    preset: str = "tree_3sw",
    ues_per_ap: int = 2,
    ap1_loss_pct: float = 1.0,
    ap1_burst: float = 1.5,
    ap2_loss_pct: float = 18.0,
    ap2_burst: float = 3.5,
    air_rate_mbps: float = 32.0,
    igmp_snooping: bool = False,
    enable_unicast: bool = False,
    linear_hops: int = 4,
    stp_mode: Literal["auto", "on", "off"] = "auto",
    vnf_placement: Literal["colocated_tx", "dedicated_vnf_host"] = "colocated_tx",
    fabric_mode: Literal["nonsdn_standalone", "sdn_openflow13"] = "nonsdn_standalone",
    ofp_controller_ip: str = "127.0.0.1",
    ofp_controller_port: int = 6653,
    enable_inband_ctrl_host: bool = False,
    ap_qdisc: Literal["wmm_dscp", "fifo"] = "fifo",
) -> TopologyConfig:
    """Build one of the turnkey preset topologies (`tree_3sw`, `single_ap_1sw`, `tia942_6sw`, `linear_n`)."""
    if ues_per_ap < 1:
        raise ValueError(f"ues_per_ap must be >= 1, got {ues_per_ap}")

    next_ue_id = 1
    if preset == "tree_3sw":
        switches = [SwitchSpec(f"s{i}", f"{i:016x}") for i in range(1, 4)]
        links = [
            SwitchLinkSpec("s1", "s2", 1000.0, 0.2),
            SwitchLinkSpec("s1", "s3", 1000.0, 0.2),
        ]
        ap1, next_ue_id = _make_ap_zone(
            1, "s2", ap1_loss_pct, ap1_burst, ues_per_ap, next_ue_id, air_rate_mbps, enable_unicast
        )
        ap2, next_ue_id = _make_ap_zone(
            2, "s3", ap2_loss_pct, ap2_burst, ues_per_ap, next_ue_id, air_rate_mbps, enable_unicast
        )
        ap_zones = [ap1, ap2]
    elif preset == "single_ap_1sw":
        switches = [SwitchSpec("s1", f"{1:016x}")]
        links = []
        ap1, next_ue_id = _make_ap_zone(
            1, "s1", ap1_loss_pct, ap1_burst, ues_per_ap, next_ue_id, air_rate_mbps, enable_unicast
        )
        ap_zones = [ap1]
    elif preset == "tia942_6sw":
        switches = [SwitchSpec(f"s{i}", f"{i:016x}") for i in range(1, 7)]
        links = [
            SwitchLinkSpec("s1", "s2", 1000.0, 0.2),
            SwitchLinkSpec("s1", "s3", 1000.0, 0.2),
            SwitchLinkSpec("s2", "s3", 1000.0, 0.2),
            SwitchLinkSpec("s2", "s4", 1000.0, 0.2),
            SwitchLinkSpec("s3", "s5", 1000.0, 0.2),
            SwitchLinkSpec("s3", "s6", 1000.0, 0.2),
        ]
        ap1, next_ue_id = _make_ap_zone(
            1, "s4", ap1_loss_pct, ap1_burst, ues_per_ap, next_ue_id, air_rate_mbps, enable_unicast
        )
        ap2, next_ue_id = _make_ap_zone(
            2, "s5", ap2_loss_pct, ap2_burst, ues_per_ap, next_ue_id, air_rate_mbps, enable_unicast
        )
        ap3, next_ue_id = _make_ap_zone(
            3, "s6", 0.0, 1.0, 1, next_ue_id, air_rate_mbps, False, subscribed=False
        )
        ap_zones = [ap1, ap2, ap3]
    elif preset == "linear_n":
        n_sw = max(2, linear_hops)
        switches = [SwitchSpec(f"s{i}", f"{i:016x}") for i in range(1, n_sw + 1)]
        links = [
            SwitchLinkSpec(f"s{i}", f"s{i + 1}", 1000.0, 0.2)
            for i in range(1, n_sw)
        ]
        ap1, next_ue_id = _make_ap_zone(
            1, "s2", ap1_loss_pct, ap1_burst, ues_per_ap, next_ue_id, air_rate_mbps, enable_unicast
        )
        ap2, next_ue_id = _make_ap_zone(
            2, f"s{n_sw}", ap2_loss_pct, ap2_burst, ues_per_ap, next_ue_id, air_rate_mbps, enable_unicast
        )
        ap_zones = [ap1, ap2]
    else:
        raise ValueError(
            f"Unknown preset '{preset}'; expected one of tree_3sw, single_ap_1sw, tia942_6sw, linear_n"
        )

    cfg = TopologyConfig(
        name=preset,
        igmp_snooping=igmp_snooping,
        stp_mode=stp_mode,
        fabric_mode=fabric_mode,
        ofp_controller_ip=ofp_controller_ip,
        ofp_controller_port=ofp_controller_port,
        enable_inband_ctrl_host=enable_inband_ctrl_host,
        ap_qdisc=ap_qdisc,
        vnf_placement=vnf_placement,
        switches=switches,
        links=links,
        ap_zones=ap_zones,
    )
    cfg.validate()
    return cfg


def make_hardware_topology(
    preset: str = "tree_3sw",
    ap1_nic: str = "enx000acd333e0d",
    ap2_nic: str = "",
    igmp_snooping: bool = False,
    linear_hops: int = 4,
    stp_mode: Literal["auto", "on", "off"] = "auto",
    vnf_placement: Literal["colocated_tx", "dedicated_vnf_host"] = "colocated_tx",
    fabric_mode: Literal["nonsdn_standalone", "sdn_openflow13"] = "nonsdn_standalone",
    ofp_controller_ip: str = "127.0.0.1",
    ofp_controller_port: int = 6653,
    enable_inband_ctrl_host: bool = True,
) -> TopologyConfig:
    """Build isolated 10.0.0.0/24 physical-NIC Mininet hardware topology (10.0.0.10 AP1, 10.0.0.41..90 Pis)."""
    cfg = make_preset_topology(
        preset=preset,
        ues_per_ap=1,
        igmp_snooping=igmp_snooping,
        enable_unicast=False,
        linear_hops=linear_hops,
        stp_mode=stp_mode,
        vnf_placement=vnf_placement,
        fabric_mode=fabric_mode,
        ofp_controller_ip=ofp_controller_ip,
        ofp_controller_port=ofp_controller_port,
        enable_inband_ctrl_host=enable_inband_ctrl_host,
        ap_qdisc="fifo",
    )
    cfg.name = f"hw_{preset}"
    cfg.subnet_cidr = "10.0.0.0/24"
    cfg.tx_host_ip = "10.0.0.2/24"
    cfg.uc_server_ip = "10.0.0.3/24"
    cfg.vnf_host_ip = "10.0.0.4/24"
    cfg.ctrl_host_ip = "10.0.0.254/24"

    new_aps: list[ApZoneSpec] = []
    for ap in cfg.ap_zones:
        if ap.ap_id == 1:
            new_aps.append(
                ApZoneSpec(
                    ap_id=1,
                    name="ap1",
                    edge_switch=ap.edge_switch,
                    mode="physical",
                    physical_nic=ap1_nic,
                    virtual_ues=[],
                )
            )
        elif ap.ap_id == 2 and ap2_nic.strip():
            new_aps.append(
                ApZoneSpec(
                    ap_id=2,
                    name="ap2",
                    edge_switch=ap.edge_switch,
                    mode="physical",
                    physical_nic=ap2_nic.strip(),
                    virtual_ues=[],
                )
            )
        else:
            new_aps.append(
                ApZoneSpec(
                    ap_id=ap.ap_id,
                    name=ap.name,
                    edge_switch=ap.edge_switch,
                    mode="virtual",
                    physical_nic="",
                    virtual_ues=[
                        VirtualUeSpec(
                            ue_id=ap.ap_id,
                            name=f"stub_ap{ap.ap_id}",
                            ip_cidr=f"10.0.0.{200 + ap.ap_id}/24",
                            subscribed=False,
                            channel=ChannelGemodelSpec(0.0, 1.0),
                        )
                    ],
                    enable_cohosted_unicast=False,
                )
            )

    cfg.ap_zones = new_aps
    cfg.validate()
    return cfg
