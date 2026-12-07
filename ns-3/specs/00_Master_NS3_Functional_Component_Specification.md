# Task 4A — Master Functional & Architectural Specification for NS-3 Components
**Project:** Journal 1 (Q1 IEEE) — Adaptive AL-FEC for Ubiquitous Multicast UDP Over Wired-SDN and Unmodified Non-SDN IEEE 802.11 Access Points  
**Document Path:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/specs/00_Master_NS3_Functional_Component_Specification.md`  
**Stage:** **Task 4A (Functional What-To-Do Specification — For User Review & Sign-Off Before Task 4B Exact Implementation Blueprints)**  
**Upstream Reference Lock:** Hardened Task 2 IEEE LaTeX (`mathematical_model/journal1_mathematical_model.tex`, SHA-256 `1142ac68...`) & Verified Task 3 MATLAB Suite (`matlab/`, $C_{\text{cal}} = 0$)

---

## 1. Purpose, Architectural Mandates & Staged Workflow

This document defines **what** every NS-3 component and network topology must do so that the NS-3 simulation platform reproduces a real physical network with zero simulator shortcuts and achieves 1-to-1 mathematical fidelity to our hardened Task 2 LaTeX model and Task 3 MATLAB curves.

### 1.1 Five Non-Negotiable Architectural Mandates
1. **Authentic Real-Network Transport Only (Zero Simulator Cheating):**
   - No node may read another node's C++ memory, call cross-node getters for telemetry/loss/SNR, or pass out-of-band pointers.
   - Every piece of application data, AL-FEC parity, UE telemetry feedback, IGMP membership report, ARP resolution, LLDP topology probe, and OpenFlow 1.3 control message **must travel as real packetised network traffic** across NS-3 sockets, protocol stacks, NIC queues, and physical/wired channels.
   - In particular, UE feedback packets **must traverse the shared Wi-Fi radio channel in-band** (`UE Wi-Fi STA -> Associated Non-SDN AP -> Wired OpenFlow 1.3 Switches -> Telemetry/Logging Server`), naturally experiencing wireless contention, MAC retries, queueing delay, and packet loss under heavy interference.
2. **Journal 1 Architectural Scope Firewall (Unmodified Non-SDN Wi-Fi APs):**
   - Every Wi-Fi Access Point is a **commodity, unmodified Layer-2 Ethernet-to-IEEE 802.11 bridge** (`CsmaNetDevice` + `BridgeNetDevice` + `ApWifiNetDevice`) with **zero** onboard OpenFlow agent, **zero** custom Wi-Fi MAC FEC logic, **multicast-to-unicast conversion disabled**, and a **statically configured groupcast PHY MCS** ($R_{\text{phy},j}^{\text{mc}}$).
   - All adaptive per-(AP, multicast flow) FEC layer filtering occurs strictly inside the **wired OpenFlow 1.3 switching fabric** $\mathcal{G} = (\mathcal{V}, \mathcal{E})$. *(Edge `SDN-AP` and dynamic multicast PHY MCS adaptation remain strictly reserved for Journal 2.)*
3. **100% Runtime Parameterisation (Zero Hardcoded Protocol/Workload Constants):**
   - Every workload, framing, coding, feedback-period, feedback-content, OpenFlow, and IEEE 802.11 quantity is exposed via NS-3 `TypeId` attributes / CLI / JSON scenario configs so any parameter can be changed without recompiling—matching `matlab/default_system_config.m` 1-to-1.
4. **Strict OpenFlow 1.3 Hardware & `bofuss` Compatibility:**
   - Uses NS-3's `ofswitch13` (`bofuss` OpenFlow 1.3 switch library).
   - Because official ONF OpenFlow 1.3 defines `OFPXMT_OFB_UDP_SRC` as non-maskable (`Mask: No`) while `OFPXMT_OFB_IPV4_SRC` supports **arbitrary 32-bit CIDR masks (`Mask: Yes`, $W = 32$)** natively, cumulative repair layers $n \in \{1, \dots, L_{\max,i}\}$ default to contiguous power-of-two aligned virtual source IPv4 addresses $\Lambda_{i,n} = \Lambda_{\text{base},i} + (n - 1)$ on a single repair multicast group $\mathcal{M}_{i,\text{fec}}$ (Proposition 4). Extended $W = 16$ L4 UDP source-port addressing is also supported as a configurable mode.
5. **Staged Engineering Workflow (Task 4A $\to$ Task 4B $\to$ Task 5):**
   - **Task 4A (This Document):** Functional decomposition defining *what* each component and topology does $\to$ **User Sign-Off**.
   - **Task 4B (Next Phase):** Individual per-component exact C++ implementation blueprints (`ns-3/specs/01_*.md` .. `10_*.md`) specifying exact classes, headers, byte layouts, state machines, and isolated file boundaries $\to$ **User Sign-Off**.
   - **Task 5 (Implementation & High-Rigour Validation):** Orchestrated worker subagents implement the isolated C++ modules at low token cost; the lead high-capability agent performs **100% of build auditing, unit testing, quantitative cross-validation against Task 3 MATLAB (`ref_*.csv`), and integration testing**.

---

## 2. End-to-End Network Decomposition & Real-Transport Data/Control Planes

```text
  [Ubiquitous UDP Source Apps (Flows i = 1..S)]
                │  (Raw UDP ADUs — Integrated or via Ethernet to VNF)
                ▼
  [Comp. 3: AL-FEC Tx Encoder & Cumulative Layer Labeller (Head-End or VNF)]
     • Systematic flow T_{i,0}  -> Dst IP M_{i,0}   (239.192.i.1 : P_{dst,0})
     • Repair layers  T_{i,1..L}-> Dst IP M_{i,fec} (239.192.i.2 : P_{dst,fec}),
                                   Src ID \Lambda_{i,n} = \Lambda_{base,i} + (n - 1)
                │  (1 Gbps / 10 Gbps Full-Duplex Ethernet CSMA/P2P Links)
                ▼
  ┌─────────────────────────────────────────────────────────────────────────┐
  │  [Comp. 4: Wired OpenFlow 1.3 Switching Fabric  G = (V, E) (ofswitch13)]│◄═══╗
  │   • Static priority-1 switch-wide `224.0.0.0/4 -> DROP` (zero PacketIn) │    ║ OpenFlow 1.3 TCP
  │   • Upstream tree pruning k_i^{max}(v,t) + Prop. 4 W-bit CIDR prefixes  │    ║ Control Channel +
  │   • Transit-safe egress Set-Field rewrite (\chi_{rw,j}) via OFPGT_ALL   │    ║ 1 Hz LLDP (0x88CC)
  │   • Standard ARP + Unicast switching + IGMPv2/v3 edge snooping          │    ║ + Flow/Port Stats
  └──────────┬──────────────────────────┬──────────────────────────┬────────┘    ║
             │ Port p_{eg}(1)           │ Port p_{eg}(j)           │             ║
             ▼                          ▼                          ▼             ║
  [Comp. 6: Non-SDN Wi-Fi AP 1]  [Comp. 6: Non-SDN Wi-Fi AP j]  [Comp. 9: Telemetry & ]
   (Pure L2 Bridge, Fixed MCS,    (Co-channel or Orthogonal      [Logging Server Node ]
    Mcast-to-Ucast OFF, Mode A/B)  5 GHz Channel c(j))                   │       ║
             │                          │                                │       ║
     ~~~~~~~~┼~~~~~~~ 5 GHz MultiModelSpectrumChannel ~~~~~~~~           │ TCP/UDP
             │         ▲                          ▲                      │ Summary
             ▼         │ (RF SINR + CCA Energy)   │                      ▼       ║
  [Comp. 7: Wireless UEs u = 1..U]    [Comp. 8: Spectrum RF]    [Comp. 5: SDN Controller]
   • Subscriptions \Psi(u,t) (IGMP)    [Noise Source Node(s)]    • LLDP Graph Discovery
   • AL-FEC Rx Block Decoder           • 2-State CTMC Bursts     • Policy A (Conformal)
   • Clean-Frame SNR/RSSI Sniffer      • Periodic AWG Bursts     • Policy B (MCKP DP)
   • In-Band UDP/TCP Feedback ────────►• Step Transients         • Baselines (Static,
     (via Wi-Fi AP -> OF13 -> Comp. 9) • CCA=1 & Hidden CCA=0      SAFEC, ERED, Step) ═══╝
   • Mobility & Inter-AP Roaming
             +
  [Comp. 6b: Co-Channel Unicast Competition AP(s) & Endpoints (QoS A-MPDU B=11, RTS/CTS, BA)]
```

---

## 3. Detailed Functional Specification of Each NS-3 Component

All custom code will reside cleanly inside a dedicated NS-3 contrib module (`ns-3/contrib/sdn-multicast-fec/`) plus experiment scripts (`ns-3/contrib/sdn-multicast-fec/examples/` and `test/`). Below is what each of the **10 modular components** must do.

---

### Component 1: Network Topologies & Addressing Fabric (`TopologyBuilder`)
**Purpose:** Construct realistic, parameterised wired-and-wireless network topologies with clean IPv4/MAC subnetting and zero simulator shortcuts.

**What It Must Do:**
1. **Support Three Standardised Topology Families:**
   - **Topology T1 — Co-Channel Two-AP Validation Benchmark (Thesis Ch. 3/5 & Task 3 MATLAB Reference):**
     - Head-end sender + Telemetry Server + 3-switch OpenFlow 1.3 wired triangle/chain feeding **AP 1** (multicast-serving non-SDN AP on 5 GHz Channel 56, 20 MHz, HT-MCS 2 = 19.5 Mbps, serving $U$ spatially distributed UEs) alongside **AP 2** (co-channel saturated unicast AP + STA on Channel 56 at configurable HT-MCS 0–7, default MCS 6 = 58.5 Mbps or MCS 7 = 65 Mbps) and the **Spectrum RF Noise Source**.
   - **Topology T2 — Multi-Switch Tiered/Mesh Wired-SDN Core + Multi-AP Deployment (Flagship Journal 1 System Topology):**
     - Configurable tiered core/aggregation/edge OpenFlow 1.3 graph $\mathcal{G} = (\mathcal{V}, \mathcal{E})$ (default 7-switch mesh matching `matlab/default_system_config.m`, scalable to arbitrary $(\mathcal{V}, \mathcal{E})$) with redundant cross-links (requiring Spanning Tree Protocol blocking in the Legacy Non-SDN L2 mode while allowing shortest-path per-flow trees $\mathcal{T}_i(t)$ in Wired-SDN mode).
     - Feeds $A \ge 4$ unmodified non-SDN Wi-Fi APs configured across **both overlapping co-channel contention domains** $\mathcal{N}_{\text{cs}}(j)$ (testing Policy B contention-domain airtime sharing and co-channel unicast reclamation) and **orthogonal 5 GHz channels** (e.g., Ch. 36, 56, 100, 149, testing independent per-AP FEC pruning and inter-AP UE roaming).
     - Supports multiple head-end senders ($S = 1 \dots 8+$ concurrent multicast UDP flows) and supports placing the Layer Labeller either on the sender host (*Integrated Mode*) or on an intermediate 2-port wired node (*In-Network VNF Mode*).
   - **Topology T3 — True Non-SDN Layer-2 Benchmark Topology (`Benchmarks N1, N2, N3, N4`):**
     - Identical physical links, APs, UEs, and RF environment to T1/T2, but removes all OpenFlow 1.3 switches and the SDN controller, installing authentic non-SDN IEEE 802.1D Layer-2 Ethernet switches (`NonSdnL2Switch`, Blueprint 11) with toggleable RFC 4541 IGMPv2 snooping across the loop-free spanning tree (`N1`: Dumb L2 STP flood + static 40% FEC; `N2`: IGMPv2-snooping L2 + End-to-End Sender-Adaptive FEC; `N3`: IGMPv2-snooping L2 + Receiver-Driven Per-Layer SAFEC Multicast; `N4`: IGMPv2-snooping L2 + In-AP IEEE 802.11aa DMS / RFC 6085 Multicast-to-Unicast conversion with 0% AL-FEC).
2. **Real IPv4 & Multicast Addressing Plan:**
   - Unicast data/management subnet (e.g., `10.1.0.0/16`) for UEs, Unicast servers/clients, and Telemetry Server (`10.1.0.254`).
   - Virtual aligned layer-source IPv4 block `10.254.0.0/16` (e.g., flow $i$ aligned to $\Lambda_{\text{base},i} = \text{10.254.}i\text{.0}$, divisible by $2^{\lceil\log_2 L_{\max,i}\rceil} \le 256$) for $W = 32$ OpenFlow 1.3 `OFPXMT_OFB_IPV4_SRC` CIDR matching.
   - Multicast groups `239.192.i.1` ($\mathcal{M}_{i,0}$ systematic source) and `239.192.i.2` ($\mathcal{M}_{i,\text{fec}}$ all repair layers of flow $i$).
   - Dedicated out-of-band OpenFlow 1.3 TCP control network (`192.168.254.0/24`) connecting all `OFSwitch13Device` switches to `SdnFecController` (matching standard enterprise SDN management plane practice).

---

### Component 2: Wire-Format Protocol Headers & Modular Telemetry Schema (`WireHeaders`)
**Purpose:** Provide byte-accurate, network-byte-order `ns3::Header` implementations for all in-band protocol messages so wire lengths match `journal1_mathematical_model.tex` bit-for-bit.

**What It Must Do:**
1. **AL-FEC Multicast Payload ID Header (`AlFecPayloadHeader` — configurable size $S_{\text{hdr,src},i}, S_{\text{hdr,fec},i}$, default 4 or 8 bytes, RFC 6681 / RFC 6330 aligned):**
   - Carries `flow_id`, `block_id` ($w$), `is_repair` flag ($0=$ systematic source, $1=$ repair), `pkt_idx_in_block`, `encoding_symbol_id` (ESI), `g_symbols` ($G_{\text{src},i}$ or $G_{\text{fec},i}$), `k_pkt` ($K_{\text{pkt},i}$), `valid_adu_bytes` (supporting RFC 6681 virtual zero-padding/code-shortening of variable-length UDP ADUs without sending padding bytes on the wire!), and optional sender timestamp / CRC-32 for exact latency and bit-level recovery verification.
2. **Modular Parameterised UE Uplink Feedback Header (`UeTelemetryReportHeader` — exact implementation of Eq. 14–15):**
   - Base header ($S_{\text{fb,base}}$ bits: `schema_version`, `ue_id`, `assoc_ap_bssid`, `report_seq`, `timestamp_ms`, `frag_idx`, `num_frags`, `node_module_bitmask`, `flow_module_bitmask`, `num_reported_flows`).
   - **Bitmask-Toggled Node-Level Modules ($\mathcal{F}_{\text{node}}$, each enabled/disabled via $\chi_{\text{fb}}^{(f)} \in \{0,1\}$ with configurable bit width $s_{\text{node}}^{(f)}$):**
     - Clean-frame mean SNR, mean RSSI, local RX/TX queue state, UE velocity/mobility flag, plus arbitrary configurable extension bytes $S_{\text{fb,ext},u}(t)$.
   - **Bitmask-Toggled Per-Flow Modules ($\mathcal{F}_{\text{flow}}$ repeated $|\Psi_j(u,t)|$ times, each with flow ID $S_{\text{fb,id}}$ and $\chi_{\text{fb}}^{(g)} \in \{0,1\}$):**
     - Sliding-window / epoch observed blocks $|\mathcal{W}|$, systematic packets received vs. expected ($\epsilon_{\text{pre},u,i}$), total repair packets received, post-FEC failed blocks ($e_{u,i,w}$), and burst-erasure run-length statistics.
   - **Automatic Application-Level MTU Fragmentation:** Whenever $S_{\text{fb},u}(t) > S_{\text{mtu,fb}}$, splits the report into $N_{\text{frag,fb},u}(t) = \lceil S_{\text{fb},u}(t)/S_{\text{mtu,fb}}\rceil$ datagrams (matching Eq. 15).
3. **LLDP Topology Discovery Header (`LldpDiscoveryHeader`, `EtherType 0x88CC`):**
   - Carries `chassis_dpid` (64-bit OpenFlow switch Datapath ID), `out_port_no` (32-bit OpenFlow port index), and `tx_timestamp` so receiving switches punt the frame via `OFPT_PACKET_IN` to discover directed wired links $(u, p_u) \to (v, p_v)$ and link latencies dynamically.

---

### Component 3: Ubiquitous Multicast UDP Workload Generator, AL-FEC Tx Encoder & Cumulative Layer Labeller (`FecTxAndLayerLabeller`)
**Purpose:** Generate arbitrary ubiquitous multicast UDP application traffic, perform block AL-FEC encoding, and emit layer-addressed multicast UDP datagrams.

**What It Must Do:**
1. **Ubiquitous Multicast UDP Workload Profiles (Not Restricted to Video):**
   - Instantiate any of the 4 Table II archetypes out of the box—(1) *Industrial Digital-Twin / State Sync* ($T_w = 50\text{ ms}$, asymmetric $G_{\text{src}}=2, G_{\text{fec}}=4$), (2) *Edge AI Model / Firmware Carousel* ($T_w = 500\text{ ms}$), (3) *Vehicular / Robotics Map-Tile Feed* ($T_w = 100\text{ ms}$), (4) *Real-Time Packetised Media over UDP* ($T_w = 200\text{ ms}$)—as well as arbitrary user-configured constant-rate, bursty/variable-ADU, or trace-driven UDP flows.
2. **Decoupled Packetised AL-FEC Encoding ($G_{\text{src},i}$ vs. $G_{\text{fec},i}$):**
   - Partition arriving ADUs over window $T_{w,i}$ into $K_i = G_{\text{src},i} K_{\text{pkt},i}$ source symbols of $S_{\text{sym},i}$ bits (using virtual zero-padding if ADU bytes do not fill an integer symbol boundary).
   - Emit $K_{\text{pkt},i}$ systematic UDP datagrams (each of payload $S_{\text{src},i} = G_{\text{src},i} S_{\text{sym},i} + S_{\text{hdr,src},i}$ bits) and $R_{\max,i}$ repair UDP datagrams (each of payload $S_{\text{fec},i} = G_{\text{fec},i} S_{\text{sym},i} + S_{\text{hdr,fec},i}$ bits).
   - Use a **Lean Pluggable `IFecBlockCodec` Engine (`Rfc6330KernelBlockCodec`)**:
     - Emits real full-size payload packets ($S_{\text{src},i}, S_{\text{fec},i}$ bits) with real `AlFecPayloadHeader` wire headers over real sockets/switches/Wi-Fi, deduplicates received Encoding Symbol IDs (`esi`) per block, and evaluates the exact hardened RFC 6330 failure kernel $P_{\text{fail},i}^{\text{FEC}}(\delta_{\text{sym}}) = \min(1, \kappa_{\text{fec},i} 10^{-\beta_{\text{fec},i}(\delta_{\text{sym}}+1)})$ (Eq. 6, plus ideal MDS limit $\beta_{\text{fec},i} \to \infty$), avoiding unnecessary $\text{GF}(2^8)$ matrix-inversion overhead across 150-UE NS-3 runs while preserving a drop-in `IFecBlockCodec` seam for `nanorq`/`libRaptorQ` in Task 7+ physical Pi deployments.
   - Support configurable **Inter-Packet Transmission Pacing** within $[w T_{w,i}, (w+1)T_{w,i})$ (uniformly paced $\Delta t_{\text{pkt},i} = T_{w,i}/(K_{\text{pkt},i}+R_{\max,i})$ or sub-window micro-bursts, allowing direct testing of Lemma 1 intra-block burst correlation!).
3. **Integrated vs. In-Network VNF Cumulative Layer Labelling:**
   - Partition the $R_{\max,i}$ repair datagrams into $L_{\max,i}$ cumulative layers $\mathcal{B}_{i,1}, \dots, \mathcal{B}_{i,L_{\max,i}}$ of configurable sizes $|\mathcal{B}_{i,n}|$.
   - Stamp repair packet $y \in \mathcal{B}_{i,n}$ with contiguous aligned $W$-bit identifier $\Lambda_{i,n} = \Lambda_{\text{base},i} + (n - 1)$ in either `ipv4_src` ($W = 32$, via raw IPv4 socket / VNF packet stamper) or `udp_src` ($W = 16$).
   - Support running either directly inside the sender application (*Integrated Head-End*) or as a standalone 2-interface wired NS-3 node (*Layer-Labelling VNF*) receiving raw multicast UDP streams and emitting layer-stamped streams into ingress switch $v_{\text{src}}(i)$.

---

### Component 4: OpenFlow 1.3 Wired Switch Datapath & Instrumentation (`SdnOpenFlow13Switch`)
**Purpose:** Execute line-rate OpenFlow 1.3 match-action forwarding, hardware-silent multicast pruning, optional transit-safe egress header rewriting, and exact TCAM/bandwidth accounting.

**What It Must Do:**
1. **Standard `OFSwitch13Device` (`bofuss`) Pipeline:**
   - Connect to wired neighbours, edge APs, head-end/VNF, and Telemetry Server via full-duplex Ethernet ports with configurable data rates $B_e$ and link delays.
   - Maintain a clean single-table (or Table 0 classification $\to$ Table 1 multicast pruning) OpenFlow 1.3 pipeline:
     - **Priority 65000:** LLDP (`eth_type=0x88CC`) $\to$ `OUTPUT:CONTROLLER` (for live topology discovery).
     - **Priority 60000:** IGMP (`eth_type=0x0800, ip_proto=2`) on edge AP ports $\to$ `OUTPUT:CONTROLLER` (for instant group membership snooping & SAFEC baseline).
     - **Priority 40000:** ARP (`eth_type=0x0806`) and learned/routed IPv4 Unicast (`eth_type=0x0800`) $\to$ exact output port(s) (forwarding UE uplink feedback to Telemetry Server and background unicast traffic).
     - **Priority 2000:** Base systematic multicast rule matching `eth_type=0x0800, ipv4_dst=M_{i,0}` $\to$ active tree transit ports + subscribed local AP ports.
     - **Priorities `1000 - d` ($d = 1 \dots D_{v,i}$):** Algorithm 1 nested $W$-bit CIDR prefix rules matching `eth_type=0x0800, ipv4_dst=M_{i,fec}` and `ipv4_src = val/mask` ($W = 32$) $\to$ threshold-$d$ transit ports and local AP ports.
     - **Priority 10 (Static Switch-Wide Multicast Table-Miss Drop):** One permanent rule matching `eth_type=0x0800, ipv4_dst=224.0.0.0/4` with **empty action set (`DROP`)** — ensuring all unsubscribed multicast flows and all pruned repair layers $n > k_i^{\max}(v,t)$ are dropped silently in hardware **with zero `OFPT_PACKET_IN` controller storms** and zero per-flow drop entries!
2. **Transit-Safe Egress Header Rewriting ($\chi_{\text{rw},j} \in \{0, 1\}$):**
   - When $\chi_{\text{rw},j} = 1$ (legacy receiver socket requiring constant canonical source $\Lambda_{\text{canon},i}$) on a switch $v = v_{\text{eg}}(j)$ that also forwards transit traffic to child switches $(v, w) \in \mathcal{E}_i(t)$, execute **either** an `OFPGT_ALL` group entry with isolated per-bucket packet copies **or** an ordered `OFPIT_APPLY_ACTIONS` list that outputs to all transit switch ports *before* executing `Set-Field` + `Output(p_eg(j))`, guaranteeing child switches always receive un-mutated layer IDs!
3. **TCAM & Wired Link Instrumentation:**
   - Sample active flow-table entry count $r_v(t)$ (broken down into $r_{v,\text{ctrl}}$, $r_{v,\text{uc}}(t)$, and per-flow multicast entries $r_{v,i}(t)$) and per-link transmitted byte counters (`TxBytes` per switch port) every control epoch to compute $R_{\text{wired},e}(t)$ (Eq. 23–25) and $\eta_v(t) = r_v(t)/C_v$ (Eq. 28).

---

### Component 5: SDN Controller, LLDP Discovery, Tree Pruner & Decision Engine (`SdnFecController`)
**Purpose:** Act as the logically centralised OpenFlow 1.3 SDN control plane implementing topology discovery, multicast tree pruning, $W$-bit CIDR rule compilation, our two novel Journal 1 policies, and all competing literature baselines.

**What It Must Do:**
1. **Dynamic Topology & Host Discovery (Zero Omniscient Graph Cheating):**
   - Periodically emit LLDP packets out all switch ports (`1 Hz` configurable) via `OFPT_PACKET_OUT`, parse returning `OFPT_PACKET_IN` frames to construct and maintain the live directed wired graph $\mathcal{G} = (\mathcal{V}, \mathcal{E})$ (including link-failure/recovery detection).
   - Handle ARP and unicast MAC-port learning/routing so UE feedback packets and unicast competition flows traverse $\mathcal{G}$ seamlessly.
   - Snoop edge IGMPv2/v3 Join/Leave reports (and ingest Telemetry Server cohort summaries) to maintain active subscriber sets $\mathcal{U}_{i,j}(t)$, $\mathcal{S}_j(t)$, and $\mathcal{A}_i(t)$ (Eq. 2–3), immediately grafting new AP branches when a first UE joins or roams onto an AP and deleting flow-$i$ entries when $\mathcal{A}_i(t) = \emptyset$.
2. **Upstream Multicast Tree Pruner & $W$-Bit CIDR Compiler (Algorithm 1):**
   - Compute directed shortest-path multicast distribution tree $\mathcal{T}_i(t_m) = (\mathcal{V}_i, \mathcal{E}_i)$ rooted at $v_{\text{src}}(i)$ spanning $\{v_{\text{eg}}(j) : j \in \mathcal{A}_i(t_m)\}$.
   - Compute post-order downstream maximum layer $k_i^{\max}(v, t_m) = \max_{j \in \operatorname{Desc}_i(v,t_m)} k_{i,j}(t_m)$ (Eq. 22).
   - Compile sorted positive thresholds $0 < \kappa_1 < \dots < \kappa_D = k_i^{\max}(v, t_m)$ into $\sum_{d=1}^D \operatorname{popcount}(\kappa_d)$ aligned $W$-bit CIDR `OFPFlowMod` rules (or unaligned dyadic rules / OpenFlow 1.0 exact per-layer rules when running TCAM ablation experiments!), modifying only changed switch rules via delta-diff updates to avoid transient packet drops during rule updates.
3. **Pluggable Control Policies & Literature Baselines (7 Modes Using Identical Topology & Traffic):**
   - **Mode P1 — Proposed Policy A (Protected-Subcohort Quantile-Conformal SLA Selector, Eq. 16–18):** Ranks active UEs on $(i,j)$ by $\hat{l}_{u,i}(t_m)$, forms the protected $\gamma_i$-subcohort $\mathcal{U}_{i,j}^{(\gamma_i)}(t_m)$, computes exact Binomial-tail $r_i^*(l_{i,j}^*; \epsilon_{\text{blk},i})$ (or closed-form Chernoff $r_i^{\text{Ch}}$), updates conformal offset $\Delta r_{i,j}(t_{m+1})$ from pooled protected-cohort post-FEC failure $\bar{e}_{i,j}^{(\gamma_i)}(t_m)$, and selects $k_{i,j}^{\text{QC}}(t_m)$.
   - **Mode P1-OL — Proposed Open-Loop Pre-FEC ECDF Special Case ($\kappa_{\text{conf},i} = 0, \Delta r \equiv 0$):** Isolates the contribution of the conformal post-FEC outer loop under bursty CTMC interference.
   - **Mode P2 — Proposed Policy B (Contention-Domain Multi-Flow Exact MCKP DP Utility Selector, Eq. 20–21):** Uses Beta-Binomial cold-start predictive delivery $\mathcal{P}_{\text{blk},u,i}^{\text{BB}}$ (Eq. 10), conformal shift $\tilde{C}_{i,j}(k,t)$, and Proposition 3's sub-millisecond Bellman MCKP Dynamic Programming solver across co-channel conflict domains $\mathcal{D}$ discovered from AP channel/BSSID reports.
   - **Baseline B1 — Legacy Non-SDN Static FEC (40%):** Spanning-tree flooded static repair layers $r_{i,\text{static}}$, UE feedback disabled ($\pi_{\text{fb}} = 0$).
   - **Baseline B2 — SDN Edge-Only Drop:** Same adaptive $k_{i,j}(t_m)$ at AP egress ports, but disables upstream core/aggregation pruning ($k_i^{\max}(v) = L_{\max,i}$ on all internal links) to quantify wired core bandwidth savings.
   - **Baseline B3 — SAFEC (Receiver-Driven Per-Layer IGMP Union):** UEs individually join/leave cumulative repair multicast groups based on local loss without outlier quantile filtering; each AP receives $\max_{u \in \mathcal{U}_{i,j}} k_u(t)$ (pinned by worst dead-zone outlier!).
   - **Baseline B4 — ERED-FEC / Windowed Step Heuristic:** Queue-occupancy throttled FEC dropping (ERED-FEC, blind to hidden-node wireless losses that do not overflow the AP Ethernet/MAC queue!) and fixed-step ($\pm 1$ layer) windowed threshold controller (slow transient adaptation).

---

### Component 6: Unmodified Non-SDN IEEE 802.11 Access Points & Co-Channel Unicast Traffic (`NonSdnWifiApAndUnicast`)
**Purpose:** Model commodity, off-the-shelf IEEE 802.11n/ac/ax 5 GHz Access Points accurately as pure Layer-2 bridges alongside realistic co-channel unicast traffic competitors.

**What It Must Do:**
1. **Commodity Layer-2 Bridged Non-SDN AP:**
   - Bridge one wired `CsmaNetDevice` (connected to edge OpenFlow switch port $p_{\text{eg}}(j)$) to one `ApWifiNetDevice` via standard IEEE 802.1D `BridgeNetDevice`.
   - Disable multicast-to-unicast conversion; lock group-addressed (`01:00:5E:xx:xx:xx`) frame transmissions to the configured multicast PHY mode $\text{MCS}_{\text{mc},j}$ ($R_{\text{phy},j}^{\text{mc}}$, default 802.11n 5 GHz 20 MHz HT-MCS 2 = 19.5 Mbps, 800 ns GI, $\sigma = 9\,\mu\text{s}$, $\tau_{\text{SIFS}} = 16\,\mu\text{s}$).
   - Configure beacon interval $I_{b,j}$ (default 100 TU = $102.4\text{ ms}$ at 6 Mbps legacy OFDM).
   - Support **both Multicast MAC Transmission Modes** (matching Eq. 27):
     - *Mode A (Burst / TXOP Mode):* High-priority multicast queue / TXOP burst limit allowing back-to-back SIFS-separated multicast frame bursts of up to $N_{\text{burst},j}$ frames after $\tau_{\text{AIFS,mc},j}$.
     - *Mode B (Standard Per-Frame EDCA Mode):* Per-datagram EDCA contention with configurable Access Category (`AC_VO` / `AC_VI` / `AC_BE`) and $CW_{\min,\text{mc},j}$.
2. **Co-Channel Unicast Competition Links:**
   - Support dedicated co-channel unicast AP + STA pair(s) in $\mathcal{N}_{\text{cs}}(j)$ (as in Thesis Ch. 3/5 screened-room & interference setups) AND/OR unicast background flows through the same APs $j \in \mathcal{A}$.
   - Configure IEEE 802.11n QoS A-MPDU aggregation (`BE_MaxAmpduSize` matched accurately to $B$ subframes of $S_{\text{uc}}$-bit UDP datagrams, default $B = 11$, $1470\text{ B}$ UDP payload), configurable RTS/CTS handshake ($\chi_{\text{RTS}} \in \{0,1\}$), Compressed Block ACK ($\chi_{\text{BA}} \in \{0,1\}$), MAC retry limit $N_{\text{retry}}$ (`MaxSlrc` / `MaxSsrc`), $CW_{\min}, CW_{\max}$, and unicast PHY MCS (fixed HT-MCS 0–7 for exact analytical validation against Task 3 MATLAB, or `MinstrelHtWifiManager` for adaptive unicast rate experiments).

---

### Component 7: Wireless UE Stack, AL-FEC Rx Decoder, Channel Monitor & Mobility (`UeFecRxAndMobility`)
**Purpose:** Model realistic wireless client hosts subscribing to arbitrary subsets of multicast UDP feeds, decoding AL-FEC blocks, measuring radio quality, sending real in-band feedback reports, and moving/roaming across APs.

**What It Must Do:**
1. **Dynamic Multi-Flow Subscriptions ($\Psi(u,t) \subseteq \mathcal{S}$):**
   - Join and leave configured multicast groups dynamically according to a subscription schedule $\Psi(u,t)$ by sending real **IGMPv2/v3** packets and opening POSIX-style NS-3 UDP multicast sockets on $\mathcal{M}_{i,0}$ and $\mathcal{M}_{i,\text{fec}}$ (listening on wildcard source address/port when $\chi_{\text{rw},j} = 0$, or canonical source when $\chi_{\text{rw},j} = 1$).
2. **Per-Block Packet Buffering, Deadline Timer & AL-FEC Decoding:**
   - Buffer arriving systematic ($x'_{i,w,u}$) and repair ($y'_{i,w,u}$) datagrams per `(flow_id, block_id)` up to configurable block playout/delivery deadline $T_{\text{deadline},i}$ (e.g., end of block $w +$ jitter margin).
   - Execute AL-FEC recovery $\hat{x}_{i,w,u} = \mathcal{D}_i(x'_{i,w,u} \cup y'_{i,w,u})$ via `IFecBlockCodec::EvaluateBlockRecovery` (counting distinct survived symbols $M_{\text{sym}} = G_{\text{src},i} M_{\text{src}} + G_{\text{fec},i} M_{\text{fec}}$ against Eq. 6).
   - Record per-block pre-FEC erasure rate $\epsilon_{\text{pre},u,i,w}$, received repair packet count, burst-loss run lengths, and binary post-FEC block failure $e_{u,i,w} \in \{0, 1\}$.
3. **Passive Radio Sniffing & In-Band Uplink Telemetry Client:**
   - Hook `MonitorSnifferRx` on the UE's `WifiPhy` to track clean-frame SNR, RSSI, and currently associated AP `BSSID` $\phi(u,t)$.
   - Every $T_{\text{fb},u}$ seconds (with small random startup jitter in $[0, T_{\text{fb},u})$ so $U$ UEs do not artificially synchronize collisions at $t = 0$, gated by sampling probability $\pi_{\text{fb},u}$), build `UeTelemetryReportHeader` using the active modular feedback schema (`eq:s_fb_schema`) and transmit all $N_{\text{frag,fb},u}$ fragments over a **real unicast UDP socket (`chi_tcp_fb=0`) or TCP connection (`chi_tcp_fb=1`)** to the Telemetry Server's IPv4 address!
4. **Four Spatial Placement & Mobility Profiles:**
   - *Profile M1 (Static Multi-Tier Radial + Dead-Zone Outlier Cohort):* Places normal UEs across near/mid/cell-edge SNR rings around each AP plus a configurable fraction (e.g., 0%–25%) of high-attenuation dead-zone outlier UEs—directly overcoming the Thesis lab-rack spatial-clustering limitation.
   - *Profile M2 (Bounded Intra-Cell Pedestrian Walk / Gauss-Markov):* Continuous movement inside room/building boundaries causing realistic time-varying path loss and SNR drift.
   - *Profile M3 (Inter-AP Roaming & Handover):* `WaypointMobilityModel` trajectories moving UEs across multi-AP coverage cells; `StaWifiNetDevice` executes genuine IEEE 802.11 beacon/probe scanning and re-association to the stronger AP, emits an immediate IGMP/handover telemetry report on association change, and triggers controller cold-start Beta-Binomial sizing + dynamic multicast tree grafting/pruning.
   - *Profile M4 (Mixed Stationary + Roaming + Outlier Population).*

---

### Component 8: Physical-Layer Spectrum RF Noise & Interference Source (`SpectrumRfNoiseSource`)
**Purpose:** Inject physically realistic, mathematically controllable non-Wi-Fi / external RF interference into `MultiModelSpectrumChannel` so both receiver SINR packet erasures and transmitter CCA carrier-sense deferral arise organically from physics.

**What It Must Do:**
1. **True Spectrum-Level RF Waveform Injection:**
   - Attach NS-3 `WaveformGenerator` (`NonCommunicatingNetDevice`) to `MultiModelSpectrumChannel` with a 20 MHz flat power spectral density (`SpectrumValue`) centered on the target 5 GHz Wi-Fi channel(s) (e.g., Channel 56 = 5280 MHz, configurable per channel $c$ in multi-channel multi-AP topologies!).
2. **Four Configurable Temporal Burst Schedules:**
   - *Schedule W0 — Clean Channel ($d_{\text{int}} = 0$):* Interferer silent; isolates thermal-noise & distance path-loss PER.
   - *Schedule W1 — Stationary 2-State CTMC Exponential Alternating-Renewal:* Samples independent `ON` durations $T_{\text{on}} \sim \operatorname{Exp}(1/\bar{T}_{\text{on},c})$ and `OFF` gaps $T_{\text{off}} \sim \operatorname{Exp}(1/\bar{T}_{\text{off},c})$ with $\bar{T}_{\text{on},c} = d_{\text{int},c} T_{\text{cyc},c}$ and $\bar{T}_{\text{off},c} = (1 - d_{\text{int},c}) T_{\text{cyc},c}$ — matching Lemma 1 & Lemma 2 exactly and eliminating periodic beacon-beating harmonics.
   - *Schedule W2 — Deterministic Periodic Duty Cycle ($T_{\text{on}}$ / $T_{\text{cyc}} = 10\text{ ms}$):* Exact replica of the Thesis Ch. 5 Anritsu MS2690A AWG square-wave burst generator, allowing Experiment 1 to reproduce and contrast the periodic beacon-harmonic oscillation artifact against Schedule W1.
   - *Schedule W3 — Piecewise Time-Varying Schedule $\bigl\{(t_k, d_{\text{int},k}, T_{\text{cyc},k})\bigr\}$:* Step jumps and ramps for closed-loop transient response experiments (Experiment 5).
3. **Both Carrier-Sensed ($\chi_{\text{CCA}} = 1$) and Hidden-Node ($\chi_{\text{CCA}} = 0$) Spatial/Propagation Modes:**
   - *Carrier-Sensed Mode ($\chi_{\text{CCA}} = 1$):* Places/sets TX power of the RF Noise Source within CCA energy-detection range of the APs and unicast transmitters ($P_{\text{rx,int}}^{\text{AP}} \ge \Theta_{\text{CCA}}$, e.g., $> -62\text{ dBm}$), causing genuine 802.11 PHY `CCA_BUSY` deferral and backoff slot freezing!
   - *Hidden-Node Mode ($\chi_{\text{CCA}} = 0$):* Places the localized RF Noise Source near the receiving UEs / unicast receiver (or applies obstacle propagation loss toward the APs) such that $P_{\text{rx,int}}^{\text{AP}} < \Theta_{\text{CCA}}$ at the AP transmitters while $P_{\text{rx,int}}^{\text{UE}}$ degrades receiver SINR during `ON` bursts—producing unsensed hidden-node collisions purely through physical path loss!

---

### Component 9: In-Network Telemetry & Logging Server & Ground-Truth Metrics Collector (`TelemetryAndMetricsServer`)
**Purpose:** Separate real in-band operational telemetry (used by the SDN controller, subject to real network loss/delay) from passive ground-truth scientific instrumentation (used only for post-simulation plotting and statistical analysis).

**What It Must Do:**
1. **Operational In-Band Telemetry Server (`Node` on Wired Network):**
   - Bind real UDP and TCP server sockets on `10.1.0.254:P_fb` receiving fragmented or unfragmented `UeTelemetryReportHeader` packets arriving from wireless UEs across the OpenFlow switches.
   - Reassemble multi-fragment reports, evict stale UE records older than $T_{\text{stale},i}$, maintain sliding lookback window $\mathcal{W}_{u,i}(t)$ of duration $T_{\text{win},i}$, and expose/push only **genuinely received** telemetry records $(\hat{l}_{u,i}, \hat{e}_{u,i}, E_{\text{obs}}, N_{\text{obs}}, \text{assoc\_ap})$ to `SdnFecController` at every control epoch $t_m = m\Delta t$. *(If heavy wireless interference drops a UE's UDP feedback packet, the controller genuinely does not see that lost packet!)*
2. **Passive Scientific Ground-Truth Trace Collector (Strictly Read-Only Observer — Never Feeds Back to Controller):**
   - Hooks `WifiPhyStateHelper` (`IDLE`, `TX`, `RX`, `CCA_BUSY`) on every AP to measure exact empirical airtime fractions $(\hat{\rho}_{\text{int}}, \hat{\rho}_{\text{admin}}, \hat{\rho}_{\text{mc}}, \hat{\rho}_{\text{fb}}, \hat{\rho}_{\text{uc}})$ for direct validation against Eq. 28–32!
   - Records every multicast block's true pre-FEC erasure rate and post-FEC decode outcome across every UE (separating the protected $\gamma_i$-subcohort from excluded dead-zone outliers), time-series co-channel unicast goodput (Mbps), per-link wired core bandwidth (Mbps), per-switch active OpenFlow TCAM rule counts $r_v(t)$, feedback uplink airtime/drop rate, and step-response settling time.
   - Exports clean Tidy CSVs matching the exact column schemas of `matlab/results/ref_*.csv` so MATLAB-vs-NS-3 overlay scripts run without manual post-processing.

---

### Component 10: Validation & Research Experiment Harness (`ExperimentRunners`)
**Purpose:** Provide deterministic multi-seed CLI test drivers for both **Task 5 component-by-component validation against Task 3 MATLAB** and **Task 6 flagship Q1 research experiments**.

**What It Must Do:**
1. **Task 5 Unit & MATLAB Cross-Validation Suite (`sdn-multicast-fec-test-suite`):**
   - *Test V1:* IEEE 802.11 PPDU/A-MPDU frame duration, beacon airtime, Mode A/B multicast airtime, and $C_{\text{cal}}=0$ unicast goodput vs. `matlab/results/ref_unicast_goodput_vs_d_int.csv`.
   - *Test V2:* `SpectrumRfNoiseSource` overlap probability & CCA deferral ($\chi_{\text{CCA}} \in \{0, 1\}$, $d_{\text{int}} \in [0, 0.70]$) vs. `matlab/interference_erasure_model.m`.
   - *Test V3:* Packetised AL-FEC block failure & asymmetric $(G_{\text{src}}, G_{\text{fec}})$ recovery vs. `matlab/results/ref_fec_bounds_vs_loss.csv`.
   - *Test V4:* `ofswitch13` $W = 32$ IPv4 CIDR prefix compression (`popcount` rule count & zero leakage on pruned links) vs. `matlab/sdn_tree_and_tcam.m`.
   - *Test V5:* Full end-to-end real-transport closed loop (UE Wi-Fi feedback $\to$ AP $\to$ OpenFlow switches $\to$ Telemetry Server $\to$ Controller `OFPFlowMod` update + UE inter-AP handover).
2. **Task 6 Flagship Experiment Drivers (Multi-Seed + Warm-Up Exclusion + 95% CI):**
   - *Exp 1:* Zero-calibration ($C_{\text{cal}}=0$) MATLAB vs. NS-3 fidelity across $d_{\text{int}} \in [0, 0.70]$ ($\chi_{\text{CCA}} \in \{0,1\}$) + CTMC exponential vs. periodic 10 ms AWG harmonic-beating demonstration + 1–4 reference stream Unicast-vs-FEC sweep.
   - *Exp 2:* Ubiquitous Multicast UDP Workload Diversity (all 4 Table II archetypes running concurrently + decoupled UDP payload & feedback period/schema sweeps).
   - *Exp 3:* Multi-tier spatial diversity ($N_{\text{UE}} \in [10, 150]$) & dead-zone outlier immunity (0%–25%) vs. Static 40%, SAFEC, ERED-FEC, and Step Heuristic.
   - *Exp 4:* Multi-AP & Multi-Multicast Feed Scalability ($A \ge 4$ APs across 7-switch core, $S = 1 \dots 8$ feeds, wired core Mbps savings, linear/consolidated unicast reclamation, and OpenFlow TCAM compression).
   - *Exp 5:* Non-stationary interference step transients & continuous UE mobility / inter-AP roaming.

---

## 4. Complete 1-to-1 Parameterisation Map (Hardened LaTeX $\leftrightarrow$ MATLAB $\leftrightarrow$ NS-3)

Every parameter below is configurable at runtime across all components:

| Category | Mathematical Symbol (`journal1_mathematical_model.tex`) | MATLAB Field (`default_system_config.m`) | NS-3 Component & Configurable Parameter |
| :--- | :--- | :--- | :--- |
| **UDP Framing & FEC** | $T_{w,i}, K_{\text{pkt},i}, R_{\max,i}$ | `flow.T_w`, `K_pkt`, `R_max` | `Comp. 3`: `BlockWindow`, `SourcePktsPerBlock`, `MaxRepairPkts` |
| **Decoupled Payloads** | $S_{\text{sym},i}, G_{\text{src},i}, G_{\text{fec},i}$ | `flow.S_sym`, `G_src`, `G_fec` | `Comp. 3`: `SymbolSizeBits`, `SourceSymsPerPkt`, `RepairSymsPerPkt` |
| **Payload-ID Headers** | $S_{\text{hdr,src},i}, S_{\text{hdr,fec},i}$ | `flow.S_hdr_src`, `S_hdr_fec` | `Comp. 2`: `AlFecPayloadHeader` configurable byte mode |
| **FEC Failure Kernel** | $\kappa_{\text{fec},i}, \beta_{\text{fec},i}, |\mathcal{B}_{i,n}|$ | `flow.kappa_fec`, `beta_fec`, `layer_sizes` | `Comp. 3 & 7`: GF/RaptorQ byte codec or $(\kappa_{\text{fec}}, \beta_{\text{fec}})$ + layer partition vector |
| **SLA & Cohort** | $\epsilon_{\text{blk},i}, \gamma_i$ | `flow.eps_blk`, `gamma` | `Comp. 5`: `TargetBlockFailRate`, `ProtectedCohortQuantile` |
| **Feedback Timing** | $T_{\text{fb},u}, \pi_{\text{fb},u}, \chi_{\text{tcp,fb}}$ | `fb.T_fb`, `pi_fb`, `chi_tcp_fb` | `Comp. 7`: `FeedbackPeriod`, `FeedbackSampleProb`, `UseTcpFeedback` |
| **Feedback Content** | $S_{\text{fb,base}}, \mathcal{F}_{\text{node}}, \mathcal{F}_{\text{flow}}, S_{\text{mtu,fb}}$ | `fb.node_modules`, `flow_modules`, `S_mtu_fb` | `Comp. 2 & 7`: Bitmask toggles for every telemetry module + `FeedbackMtuBytes` |
| **Control & Conformal** | $\Delta t, T_{\text{win},i}, T_{\text{stale},i}, \kappa_{\text{conf},i}, r_{\text{trim},i}$ | `ctrl.Delta_t`, `T_win`, `kappa_conf`, `r_trim` | `Comp. 5 & 9`: `ControlEpoch`, `LookbackWindow`, `ConformalGain`, `TrimLimit` |
| **OpenFlow Layering** | $W, \Lambda_{\text{base},i}, \chi_{\text{rw},j}, C_v$ | `sdn.W_bits`, `Lambda_base_32`, `chi_rw`, `C_tcam` | `Comp. 3, 4 & 5`: `MaskWidthBits` (32 IPv4 CIDR / 16 L4), `AlignedBase`, `EgressRewrite` |
| **802.11 Multicast** | $R_{\text{phy},j}^{\text{mc}}$, Mode A/B, $N_{\text{burst},j}, I_{b,j}$ | `wifi.R_phy_mc`, `mc_mac_mode`, `N_burst`, `I_b` | `Comp. 6`: `MulticastDataMode`, `MulticastBurstMode`, `BeaconInterval` |
| **802.11 Unicast** | $R_{\text{phy}}^{\text{uc}}, B, S_{\text{uc}}, \chi_{\text{RTS}}, \chi_{\text{BA}}, N_{\text{retry}}$ | `wifi.R_phy_uc`, `B_ampdu`, `S_uc`, `chi_RTS` | `Comp. 6`: `UnicastDataMode`, `MaxAmpduSize`, `UdpPayloadBytes`, `RtsCts` |
| **RF Interference** | $d_{\text{int},c}, T_{\text{cyc},c}, \chi_{\text{CCA},j}$, waveform mode | `int.d_int`, `T_cyc`, `chi_CCA` | `Comp. 8`: `DutyCycle`, `MeanCycleTime`, `CcaPlacementMode`, `WaveformSchedule` |

