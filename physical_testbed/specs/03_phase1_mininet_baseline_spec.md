# Implementation Specification — Phase 1 Configurable Mininet Baseline (`udp_tx_app` $\rightarrow$ L2 Fabric $\rightarrow$ UEs $\rightarrow$ `udp_rx_app`)

**Document Version:** `1.0`  
**Target Directory:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/`  
**Phase:** Phase 1 — Complete Non-SDN, Non-FEC End-to-End Baseline (`N0` & `N4`), configurable for any wired switch graph and virtual/physical AP mix  
**Python Environment:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/.venv/bin/python` (`Python 3.12` + system `Mininet 2.3.0` + `Open vSwitch 3.3.9` + `pytest`)

---

## 1. Scope, Configurable Graph Philosophy & Forward Compatibility

### 1.1 Architectural Role
Phase 1 validates the full end-to-end **Non-SDN, Non-FEC baseline** over real Linux network namespaces and Open vSwitch (OVS) bridges before AL-FEC (`fec_tx_labeller`/`fec_rx_decoder`) and `os-ken` OpenFlow 1.3 SDN control are layered on:
- **Pipeline:** `udp_tx_app` (`h_tx`) $\rightarrow$ Configurable OVS L2 Switch Fabric (`failMode='standalone'`, toggleable flooding vs. RFC 2236/4541 IGMPv2 snooping, auto-RSTP on cyclic graphs) $\rightarrow$ Hybrid Edge AP Zones (either two-stage emulated Wi-Fi bottleneck + per-UE Gilbert–Elliott burst loss OR real physical Ethernet NICs connected to Netgear R7000 APs + 64-bit Pi 3B+ UEs) $\rightarrow$ `udp_rx_app` (`ue*`), alongside optional competing co-hosted `iperf3` TCP unicast traffic (`h_uc` $\leftrightarrow$ `uc_ap*`).

### 1.2 100% Configurable Topology (`TopologyConfig` Graph Model)
No code may hardcode a fixed 3-switch topology:
- Every switch, switch-to-switch link, AP zone (`virtual` or `physical`), AP airtime cap, per-UE burst-loss channel, and subscriber state is driven strictly by `TopologyConfig` (serializable to/from JSON via `--topo-json` / `--save-topo-json`).
- Built-in presets (`tree_3sw`, `single_ap_1sw`, `tia942_6sw`, `linear_n`) provide instant turnkey launches while arbitrary topologies load cleanly from JSON.

### 1.3 Forward Compatibility Reserved for Phases 2–3
Without renumbering or redesigning the Phase 1 topology:
- Default data/control subnet is `10.1.0.0/24` (`h_tx = 10.1.0.10/24`, `h_uc = 10.1.0.50/24`, reserved `h_vnf = 10.1.0.20/24` and `h_log = 10.1.0.254/24`, virtual UEs `10.1.0.101+`, co-hosted `iperf3` clients `10.1.0.201+`).
- Linux reverse-path filtering (`rp_filter = 0`) is disabled on all interfaces/namespaces from Phase 1 onward so Phase 3 virtual-source CIDR packets (`10.254.<i>.<layer-1>`) are never dropped by Linux kernel RPF checks.
- `TopologyConfig` includes `switch_mode: Literal["standalone_l2", "openflow13"] = "standalone_l2"` and `controller_ip`/`controller_port` fields reserved cleanly for Phase 3 (`os-ken`).

---

## 2. Target File Layout

| File Path (relative to `physical_testbed/`) | Responsibility |
| :--- | :--- |
| `pytest.ini` | Sets `[pytest]` `testpaths = python/tests` and `pythonpath = . python`. |
| `python/__init__.py` | Package marker. |
| `python/topology_config.py` | Graph dataclasses (`ChannelGemodelSpec`, `VirtualUeSpec`, `ApZoneSpec`, `SwitchSpec`, `SwitchLinkSpec`, `TopologyConfig`), validation, cycle detection, JSON serialization, `tc netem gemodel` exact bijection solver, and `make_preset_topology()` factory. |
| `python/mininet_fabric.py` | Pure command builders (non-root testable `BuildTcCommands`, `BuildOvsCommands`, `BuildHostNetCommands`, `BuildPhysicalNicCommands`) + `HybridMininetFabric` lifecycle manager wrapping Mininet 2.3.0 & `OVSSwitch`. |
| `scripts/run_phase1_baseline.py` | Turnkey CLI runner supporting `--mode` (`sudo` Mininet execution), live `iperf3` TCP competition, `/dev/shm` JSON/CSV summary aggregation + ASCII table (`AggregatePhase1Results`), interactive `--cli`, and unprivileged `--dry-run` pre-flight verification. |
| `python/tests/test_phase1_topology_and_cmds.py` | Mandatory unprivileged `pytest` suite (`8` comprehensive unit + CLI dry-run pre-flight tests). |

All live artifacts write strictly under `/dev/shm/sdn_fec_testbed/` (`--out-dir` default `/dev/shm/sdn_fec_testbed/phase1_<run_id>`).

---

## 3. Configurable Topology Data Model (`python/topology_config.py`)

### 3.1 Dataclasses
```python
@dataclass
class ChannelGemodelSpec:
    loss_pct: float = 0.0           # Stationary packet erasure rate in [0.0, 95.0] (%)
    mean_burst_len: float = 1.0     # Expected contiguous loss run length E[B] >= 1.0 pkts
    extra_delay_ms: float = 0.0     # Additional one-way air/prop delay (ms)
    jitter_ms: float = 0.0          # Netem delay jitter sigma (ms)

@dataclass
class VirtualUeSpec:
    ue_id: int
    name: str                       # Linux Mininet host name, e.g. "ue1" (<= 10 chars safe for ifnames)
    ip_cidr: str                    # e.g. "10.1.0.101/24"
    channel: Optional[ChannelGemodelSpec] = None  # None => inherits AP zone's default_channel
    subscribed: bool = True         # False => passive host that does NOT join multicast group

@dataclass
class ApZoneSpec:
    ap_id: int
    name: str                       # e.g. "ap1"
    edge_switch: str                # Switch name in switches[] where AP attaches
    mode: Literal["virtual", "physical"] = "virtual"
    physical_nic: str = ""          # Used only when mode == "physical", e.g. "enp3s0"
    air_rate_mbps: float = 32.0     # Virtual AP shared air capacity cap (<=0 disables tbf)
    air_delay_ms: float = 0.8       # Virtual AP MAC framing/propagation delay
    air_burst_bytes: int = 32768    # TBF burst buffer size (bytes)
    air_latency_ms: float = 50.0    # TBF max queue latency (ms) before tail drop
    default_channel: ChannelGemodelSpec = field(default_factory=lambda: ChannelGemodelSpec(1.0, 1.5))
    virtual_ues: list[VirtualUeSpec] = field(default_factory=list)
    enable_cohosted_unicast: bool = False
    unicast_client_name: str = ""   # Default e.g. "uc_ap1"
    unicast_client_ip_cidr: str = ""# Default e.g. "10.1.0.201/24"

@dataclass
class SwitchSpec:
    name: str                       # Short OVS bridge name <= 8 chars, e.g. "s1"
    dpid_hex: str                   # 16 hex chars, e.g. "0000000000000001"

@dataclass
class SwitchLinkSpec:
    sw_u: str
    sw_v: str
    bw_mbps: float = 1000.0
    delay_ms: float = 0.2

@dataclass
class TopologyConfig:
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
    switches: list[SwitchSpec] = field(default_factory=list)
    links: list[SwitchLinkSpec] = field(default_factory=list)
    ap_zones: list[ApZoneSpec] = field(default_factory=list)
```

### 3.2 Validation (`TopologyConfig.validate()`) & Cycle Detection (`has_switch_cycles()`)
`validate()` raises `ValueError` with explicit diagnostic message on any error:
1. At least 1 switch; unique switch names; unique valid 16-hex-digit `dpid_hex`; `tx_attach_switch` and `uc_attach_switch` exist in `switches`; `tx_host_ip` & `uc_server_ip` valid IPv4 CIDRs inside `subnet_cidr`.
2. Every link `(sw_u, sw_v)` connects two distinct existing switches, with `bw_mbps > 0`, `delay_ms >= 0`, and no parallel duplicate switch pairs unless intentional (reject duplicate `(min(u,v), max(u,v))` pairs to keep tree/RSTP unambiguous). Check switch graph connectivity via BFS from `tx_attach_switch` (all switches reachable).
3. Every `ApZoneSpec`: unique `ap_id`, `edge_switch` exists in `switches`; if `mode == "physical"` require non-empty `physical_nic`; if `mode == "virtual"` validate `default_channel` and every UE's `ip_cidr`, unique UE IDs/names/IPs, unique co-hosted unicast client names/IPs (not colliding with `tx_host_ip`, `uc_server_ip`, or `10.1.0.20` / `10.1.0.254`).
4. Valid IPv4 multicast `multicast_group` (`224.0.0.0/4`) and `udp_port in [1, 65535]`.
5. `ChannelGemodelSpec.validate()`:
   - `0.0 <= loss_pct <= 95.0`, `mean_burst_len >= 1.0`, `extra_delay_ms >= 0.0`, `jitter_ms >= 0.0`.
   - For `loss_pct > 0`: require Markov realizability $l = \text{loss\_pct}/100 \le \frac{b}{b + 1}$? Actually Wait: $p = \frac{l \cdot r}{1 - l} \le 1 \iff l \cdot \frac{1}{b} \le 1 - l \iff l \left(1 + \frac{1}{b}\right) \le 1 \iff l \le \frac{b}{b + 1}$! Reject impossible $(l, b)$ pairs where $l > \frac{b}{b + 1} + 10^{-9}$ (e.g., 80% stationary loss cannot simultaneously have mean burst length 1.5, because consecutive losses force longer bursts!).
6. `has_switch_cycles() -> bool`: DFS on undirected graph `(switches, links)`. In `standalone_l2` mode: `effective_stp = True` if `stp_mode == "on"` OR (`stp_mode == "auto" and has_switch_cycles()`).

### 3.3 Built-in Preset Topologies (`make_preset_topology(...)`)
Parameters: `preset: str = "tree_3sw"`, `ues_per_ap: int = 2`, `ap1_loss_pct: float = 1.0`, `ap1_burst: float = 1.5`, `ap2_loss_pct: float = 18.0`, `ap2_burst: float = 3.5`, `air_rate_mbps: float = 32.0`, `igmp_snooping: bool = False`, `enable_unicast: bool = False`, `linear_hops: int = 4`.

1. **`tree_3sw`** (Default):
   - Switches: `s1` (Core), `s2` (Edge-1), `s3` (Edge-2). Links: `(s1, s2)`, `(s1, s3)` (`1000 Mbps, 0.2 ms`).
   - `h_tx` & `h_uc` on `s1`.
   - `ap1` on `s2`: `default_channel = (ap1_loss_pct, ap1_burst)`, `ues_per_ap` UEs (`ue1..`).
   - `ap2` on `s3`: `default_channel = (ap2_loss_pct, ap2_burst)`, `ues_per_ap` UEs.
2. **`single_ap_1sw`**:
   - Switch `s1` only. `h_tx`, `h_uc`, and `ap1` (`ap1_loss_pct`, `ap1_burst`) on `s1`. Ideal for quick `N0` vs `N1` single-AP runs.
3. **`tia942_6sw`** (3-Tier Campus with Redundant Distribution Loop):
   - Switches: `s1` (Core), `s2` & `s3` (Distribution, with cross-link `(s2, s3)`!), `s4`, `s5`, `s6` (Access).
   - Links: `(s1, s2)`, `(s1, s3)`, `(s2, s3)` (`1000 Mbps, 0.2 ms`), `(s2, s4)`, `(s3, s5)`, `(s3, s6)`.
   - `h_tx` & `h_uc` on `s1`.
   - `ap1` on `s4` (Clean, `ap1_loss_pct`, `ues_per_ap` subscribed UEs), `ap2` on `s5` (Noisy, `ap2_loss_pct`, `ues_per_ap` subscribed UEs), `ap3` on `s6` (**Silent AP Zone**: 1 virtual UE with `subscribed=False` so we can directly verify legacy flooding vs IGMP snooping pruning!).
4. **`linear_n`** (`N = max(2, linear_hops)` switches `s1 - s2 - ... - sN`):
   - `h_tx` & `h_uc` on `s1`; `ap1` on `s2`; `ap2` on `sN`. Tests multi-hop trunk latency & propagation.

---

## 4. Two-Stage Virtual AP Emulation & Exact Gilbert–Elliott `tc netem gemodel` Bijection

### 4.1 Two-Stage Virtual AP Architecture (`edge_switch <-> ap<j>_br <-> {ue_*, uc_*}`)
Each `ApZoneSpec(mode="virtual")` MUST NOT connect UEs directly onto `edge_switch` without a shared air bottleneck, because otherwise each UE veth would get full 1 Gbps independent link bandwidth:
1. Create a helper Linux/OVS bridge `ap<ap_id>_br` (`failMode='standalone'`, `rstp_enable=false`, `mcast_snooping_enable=false` — mirroring an unmodified COTS Wi-Fi AP bridge with M2U/snooping disabled!).
2. Connect `edge_switch` $\leftrightarrow$ `ap<ap_id>_br` via one shared AP air link `ap<j>_air`:
   - Shape **both** ingress-to-AP (`edge_switch` port facing `ap<j>_br`) and return path cleanly with `tc qdisc replace dev <sw_ap_intf> root handle 1: tbf rate <air_rate_mbps>mbit burst <air_burst_bytes> latency <air_latency_ms>ms` + child `netem delay <air_delay_ms>ms`.
   - Multicast packets traverse `ap<j>_air` **once per AP** alongside any competing `uc_ap<j> -> h_uc` unicast traffic — giving authentic shared wireless airtime contention!
3. Connect every virtual UE (`ue*`) and optional co-hosted `uc_ap<j>` client in that zone to `ap<ap_id>_br`:
   - On the AP-egress interface (`ap<j>_br` port facing `ue_k`), apply the UE's resolved `ChannelGemodelSpec` (`ue.channel or ap.default_channel`) using `tc qdisc replace dev <br_ue_intf> root netem ...`. Each UE suffers **independent** Gilbert–Elliott burst erasures!

### 4.2 Exact Closed-Form `tc netem gemodel` Parameter Solver (`solve_gemodel_params`)
Implement in `topology_config.py`:
```python
@dataclass(frozen=True)
class NetemGemodelParams:
    p_pct: float   # Good -> Bad transition probability (%)
    r_pct: float   # Bad -> Good recovery probability (%)
    h_pct: float   # Pass probability in Bad state (0.0 => pure erasure in Bad state)
    k_pct: float   # Pass probability in Good state (100.0 => lossless in Good state)
```
Exact formula for `loss_pct = l_pct` ($l = l_{\text{pct}} / 100$) and `mean_burst_len = b >= 1.0`:
- If `l <= 0.0`: return `None` (no `loss gemodel` term emitted).
- Else (`0 < l <= b / (b + 1)`):
  $$r = \frac{1.0}{b}, \qquad p = \min\!\left(1.0,\; \frac{l \cdot r}{1.0 - l}\right)$$
  $$p_{\text{pct}} = 100.0 \cdot p, \qquad r_{\text{pct}} = 100.0 \cdot r, \qquad h_{\text{pct}} = 0.0, \qquad k_{\text{pct}} = 100.0.$$
- `BuildNetemCommand(ifname, channel)` generates:
  `["tc", "qdisc", "replace", "dev", ifname, "root", "netem"]` + `(["delay", f"{channel.extra_delay_ms:.3f}ms", f"{channel.jitter_ms:.3f}ms"] if channel.extra_delay_ms > 0 else [])` + `(["loss", "gemodel", f"{gm.p_pct:.6f}%", f"{gm.r_pct:.6f}%", "100%", "0%"] if gm else [])`.
  *(If both `extra_delay_ms == 0` and `loss_pct == 0`, return empty `[]` — no `netem` qdisc needed.)*

---

## 5. Linux Namespace, OVS Standalone L2, IGMP Snooping & Physical NIC Commands (`python/mininet_fabric.py`)

Isolate pure command-list generator functions at module top level so `pytest` tests every generated CLI command offline without `sudo`:
1. **`build_host_net_commands(ifname: str) -> list[list[str]]`:**
   - `["sysctl", "-qw", "net.ipv4.conf.all.rp_filter=0"]`
   - `["sysctl", "-qw", f"net.ipv4.conf.{ifname}.rp_filter=0"]`
   - `["sysctl", "-qw", f"net.ipv4.conf.{ifname}.force_igmp_version=2"]`
   - `["ip", "route", "replace", "224.0.0.0/4", "dev", ifname]`
2. **`build_ovs_bridge_commands(sw_name: str, igmp_snooping: bool, rstp_enabled: bool, trunk_ports_towards_tx: list[str]) -> list[list[str]]`:**
   - `["ovs-vsctl", "set-fail-mode", sw_name, "standalone"]`
   - `["ovs-vsctl", "set", "Bridge", sw_name, f"rstp_enable={'true' if rstp_enabled else 'false'}"]`
   - If `!igmp_snooping`:
     `["ovs-vsctl", "set", "Bridge", sw_name, "mcast_snooping_enable=false"]`
   - Else (`igmp_snooping == True`):
     - `["ovs-vsctl", "set", "Bridge", sw_name, "mcast_snooping_enable=true", "other_config:mcast-snooping-disable-flood-unregistered=true"]`
     - For each upstream trunk `port` facing `tx_attach_switch`:
       `["ovs-vsctl", "set", "Port", port, "other_config:mcast-snooping-flood-reports=true"]`
3. **`build_ap_air_qdisc_commands(sw_ap_ifname: str, ap: ApZoneSpec) -> list[list[str]]`:**
   - If `ap.air_rate_mbps > 0`:
     `tc qdisc replace dev <sw_ap_ifname> root handle 1: tbf rate <rate>mbit burst <burst> latency <lat>ms`
     followed by (if `ap.air_delay_ms > 0`):
     `tc qdisc replace dev <sw_ap_ifname> parent 1:1 handle 10: netem delay <air_delay_ms>ms`
   - Else if `ap.air_delay_ms > 0`:
     `tc qdisc replace dev <sw_ap_ifname> root netem delay <air_delay_ms>ms`
4. **`build_physical_nic_commands(nic: str) -> list[list[str]]`:**
   - `["ip", "link", "set", "dev", nic, "up", "promisc", "on"]`
   - `["ethtool", "-K", nic, "gro", "off", "gso", "off", "tso", "off", "lro", "off"]`
5. **`HybridMininetFabric` Class Methods:**
   - `start()` (builds `Mininet(controller=None, switch=OVSSwitch, link=TCLink, autoSetMacs=True)`, attaches switches/links/AP bridges/virtual UEs/physical NICs, applies host `sysctl`+multicast routes, applies OVS standalone + RSTP + IGMP commands, waits up to `10 s` for RSTP convergence when `rstp_enabled` is true, applies `tc` air & per-UE `gemodel` qdiscs).
   - `update_ap_channel(ap_id: int, channel: ChannelGemodelSpec)` (live mid-run `tc qdisc replace` update).
   - `check_connectivity() -> bool` (`h_tx` ping `1` packet to first reachable UE).
   - `stop()` (detaches physical NICs cleanly if attached and calls `net.stop()` + resets custom AP helper bridges).

---

## 6. Baseline Experiment Orchestrator (`scripts/run_phase1_baseline.py`)

### 6.1 Execution Flow
1. Parse CLI args; resolve binary paths (`physical_testbed/build-x86_64/udp_tx_app`, `udp_rx_app`, optional `iperf3` via `shutil.which("iperf3")`). Verify binaries exist and are executable.
2. Build `TopologyConfig` (either from `--topo-json` OR `make_preset_topology(...)` with CLI overrides). Call `validate()`. If `--save-topo-json` is set, write JSON cleanly.
3. Ensure output dir `/dev/shm/sdn_fec_testbed/phase1_<run_id>/` exists and save `topology_effective.json`.
4. **If `--dry-run`:**
   - Construct full execution plan (`dry_run_plan.json`: effective switches, links, AP zones, `gemodel` `(P%, R%)` parameters, OVS commands, `tc` commands, `host` commands, `udp_tx_app` CLI, per-UE `udp_rx_app` CLIs).
   - Execute a fast unprivileged `0.35 s` live localhost pre-flight verification between `build-x86_64/udp_rx_app` and `build-x86_64/udp_tx_app` (`127.0.0.1` ephemeral port) confirming the exact compiled binaries interoperate cleanly with `0` losses before exiting `0`.
5. **If Live Execution (`not --dry-run`):**
   - Check `os.geteuid() == 0`; if not root, print exact re-run `sudo` command and exit `1`.
   - Inside `try / finally` (`fabric.stop()` guaranteed even on exception/`Ctrl-C`):
     - Start `HybridMininetFabric(topo)`.
     - Verify `fabric.check_connectivity()`.
     - Start `udp_rx_app` inside each `subscribed == True` virtual UE namespace (writing CSV + JSON strictly into `/dev/shm/sdn_fec_testbed/phase1_<run_id>/`, with `--idle-exit-ms 2000 --max-wait-sec <dur + 15>`). Wait `0.6 s` so IGMPv2 Joins settle.
     - Start `iperf3 -s -D` on `h_uc` and `iperf3 -c <uc_srv> -t <duration> -J` on each enabled `uc_ap*` if `--with-iperf3`.
     - Run `udp_tx_app` on `h_tx` (`--dst-ip <mcast_group> --dst-port <port> --iface <tx_if> --profile <profile> --rate-mbps <rate> --pkt-bytes <bytes> --dscp <dscp> --clock monotonic --duration-sec <duration>`).
     - Wait for all `udp_rx_app` (up to `duration + 6 s`) and `iperf3` processes to finish.
     - Optionally launch `mininet.cli.CLI(fabric.net)` if `--cli` was requested.
6. **Aggregation (`aggregate_phase1_results(topo, out_dir)`):**
   - Reads `tx_summary.json`, every `rx_ue<id>_summary.json`, and any `iperf_ap<id>.json`, writes `phase1_summary.csv` & `phase1_summary.json`, and prints a clean human-readable summary table to stdout showing every AP Zone and UE side-by-side (`AP`, `UE`, `Sub`, `Target Loss%`, `Meas Loss%`, `PDR`, `Frame PDR`, `KF PDR`, `Goodput Mbps`, `b_max`, `b_mean`, `OWD p50/p99 us`, `DSCP`, `TCP Mbps`).

---

## 7. Complete CLI Interface (`scripts/run_phase1_baseline.py`)

| Flag | Default | Description |
| :--- | :--- | :--- |
| `--preset` | `tree_3sw` | `tree_3sw \| single_ap_1sw \| tia942_6sw \| linear_n` |
| `--topo-json` | `""` | Custom `TopologyConfig` JSON file (overrides `--preset`) |
| `--save-topo-json` | `""` | Write effective `TopologyConfig` to JSON path and continue |
| `--ues-per-ap` | `2` | Virtual UEs per active AP zone in preset mode |
| `--ap1-loss` | `1.0` | Clean AP target burst loss % |
| `--ap1-burst` | `1.5` | Clean AP mean burst run length |
| `--ap2-loss` | `18.0` | Noisy AP target burst loss % |
| `--ap2-burst` | `3.5` | Noisy AP mean burst run length |
| `--air-rate-mbps` | `32.0` | Shared virtual AP airtime cap Mbps (`0` disables shaping) |
| `--igmp-snooping` | `off` | `off \| on` (OVS standalone L2 multicast flooding vs IGMPv2 snooping) |
| `--stp` | `auto` | `auto \| on \| off` (`auto` enables RSTP iff switch graph has cycles) |
| `--with-iperf3` | `false` | Enable competing co-hosted TCP unicast flows across AP zones |
| `--linear-hops` | `4` | Switch count when `--preset linear_n` |
| `--profile` | `cbr` | `udp_tx_app` profile: `cbr \| vbr_video \| digital_twin \| trace` |
| `--rate-mbps` | `4.0` | Multicast stream target bitrate Mbps |
| `--pkt-bytes` | `1316` | CBR UDP payload bytes / VBR max-payload |
| `--fps` | `30.0` | Frame rate for `vbr_video` |
| `--gop` | `30` | GOP length for `vbr_video` |
| `--dscp` | `0` | IPv4 DSCP (`0` BE vs `32` CS4/WMM AC_VI) |
| `--duration-sec` | `10.0` | Stream duration in seconds |
| `--run-id` | timestamp/auto | Subdirectory suffix under `/dev/shm/sdn_fec_testbed/` |
| `--out-dir` | auto `/dev/shm/...` | Explicit output directory (must stay fast/tmpfs) |
| `--cli` | `false` | Open Mininet CLI after measurement before teardown |
| `--dry-run` | `false` | Unprivileged plan generation + command validation + localhost Tx->Rx pre-flight |

---

## 8. Output Summary Schemas (`/dev/shm/sdn_fec_testbed/phase1_<run_id>/`)

- **`phase1_summary.csv` columns:**
  `run_id,topo_name,igmp_snooping,ap_id,ap_name,ap_mode,ue_id,ue_name,subscribed,target_loss_pct,target_burst_len,rx_pkts,expected_pkts,lost_pkts,meas_loss_pct,pkt_delivery_ratio,frame_delivery_ratio,keyframe_delivery_ratio,goodput_mbps,b_max,b_mean,ge_p_ok_to_loss,ge_p_loss_to_loss,one_way_p50_us,one_way_p99_us,jitter_us,last_rx_dscp,sock_ovfl_drops,ap_unicast_tcp_mbps`
- **`phase1_summary.json`:** Contains `topology_name`, `tx_summary`, `ue_rows[]`, `ap_unicast_mbps{}`, `dry_run`.

---

## 9. Mandatory Non-Root `pytest` Suite (`python/tests/test_phase1_topology_and_cmds.py`)

All **8 tests** below MUST pass via `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/.venv/bin/pytest -v`:
1. `test_presets_and_json_roundtrip`: Builds & validates `tree_3sw`, `single_ap_1sw`, `tia942_6sw`, `linear_n`, saves `tia942_6sw` to `/dev/shm/...json`, reloads, asserts field-for-field equality.
2. `test_cycle_detection_and_auto_rstp`: Verifies `has_switch_cycles()` returns `False` for `tree_3sw` and `linear_n`, `True` for `tia942_6sw` and any custom cyclic switch graph.
3. `test_invalid_topology_rejection`: Verifies unknown switch names, duplicate IPs, unreachable switch components, and invalid Gilbert–Elliott `l > b/(b+1)` raise `ValueError`.
4. `test_gemodel_closed_form_bijection`: Checks `(1.0%, 1.5)`, `(18.0%, 3.5)`, and `(35.0%, 5.0)` satisfy `P / (P + R) == loss_pct / 100` and `100 / R == mean_burst_len` within `< 1e-9`.
5. `test_ovs_igmp_and_host_command_builders`: Verifies `build_host_net_commands`, `build_ap_air_qdisc_commands`, and `build_ovs_bridge_commands` produce exact `rp_filter=0`, `force_igmp_version=2`, `224.0.0.0/4`, `tbf`+`netem`, and `mcast_snooping_enable` / `mcast-snooping-flood-reports` commands.
6. `test_physical_nic_ethtool_command_builder`: Verifies `ApZoneSpec(mode="physical", physical_nic="enp3s0")` validates cleanly and `build_physical_nic_commands("enp3s0")` emits link-up promisc + `ethtool -K` offload disable.
7. `test_summary_aggregator_table_and_csv`: Writes realistic mock `tx_summary.json`, two `rx_ue*_summary.json`, and two `iperf_ap*.json` files into a temporary `/dev/shm` directory, calls `aggregate_phase1_results()`, asserts exact CSV columns/values and ASCII table output.
8. `test_cli_dry_run_preflight_execution`: Invokes `.venv/bin/python scripts/run_phase1_baseline.py --preset tia942_6sw --with-iperf3 --dry-run` end-to-end, asserting exit code `0`, valid `dry_run_plan.json`, valid `topology_effective.json`, and passing live `udp_tx_app -> udp_rx_app` localhost pre-flight check!

---

## 10. User Live Mininet `sudo` Commands (After Agent Verification)
Document in Section 10 the exact commands the user can copy-paste into their terminal once `pytest` passes:
- `tree_3sw` Baseline (`N0` Clean AP1 vs Noisy AP2 + `iperf3` competition):
  `sudo /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/.venv/bin/python /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/run_phase1_baseline.py --preset tree_3sw --with-iperf3 --duration-sec 10`
- `tia942_6sw` With Loop RSTP + IGMP Snooping (proving silent `AP3` pruning vs flooding):
  `sudo /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/.venv/bin/python /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/run_phase1_baseline.py --preset tia942_6sw --igmp-snooping on --with-iperf3 --duration-sec 10`
