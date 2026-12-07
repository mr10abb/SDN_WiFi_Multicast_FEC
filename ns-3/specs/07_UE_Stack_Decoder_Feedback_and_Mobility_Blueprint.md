# Blueprint 07 — Wireless UE Stack, AL-FEC Decoder, In-Band Feedback & Mobility (`ue-fec-rx-and-mobility.{h,cc}`)
**Owning Work Package:** `WP-4`  
**Files:** `model/ue-fec-rx-and-mobility.{h,cc}`  
**Mathematical Reference:** Section I (`\Psi(u,t)`, `\phi(u,t)`), Section II-A (`Eq. 6–8` block recovery), Section III-B (`Eq. 14–15` modular feedback schema & fragmentation), and Section V-B (`Eq. 31` in-band feedback airtime) of `journal1_mathematical_model.tex`.

---

## 1. Exact Real-Transport UE Behaviour

1. **Real IGMPv2 Wire Signalling + POSIX Multicast Socket Binding:**
   - When UE $u$ subscribes to flow $i \in \Psi(u,t)$ (at startup, on scheduled dynamic join, or immediately upon 802.11 AP handover re-association!):
     1. Opens/binds two `ns3::UdpSocketFactory` sockets:
        - `srcSock`: bound to `InetSocketAddress(Ipv4Address::GetAny(), DEFAULT_SRC_UDP_PORT + 2*(flowId - 1))`, calling `MulticastJoinGroup(0, MakeFlowSourceGroup(flowId))`.
        - `fecSock`: bound to `InetSocketAddress(Ipv4Address::GetAny(), DEFAULT_FEC_UDP_PORT + 2*(flowId - 1))`, calling `MulticastJoinGroup(0, MakeFlowRepairGroup(flowId))`. *(Accepts packets from ANY virtual layer source IP `10.254.i.(n-1)` or canonical IP `10.1.0.x`!)*
     2. Transmits **real wire-level `Igmpv2Header` (`type = 0x16` Join)** packets over an `Ipv4RawSocket` (`Protocol = 2`) addressed to `MakeFlowSourceGroup(flowId)` (TTL = 1) so the associated AP bridges the IGMP frame onto the edge OpenFlow 1.3 switch port!
   - When UE $u$ unsubscribes from flow $i$: sends `Igmpv2Header` (`type = 0x17` Leave) and closes the flow's multicast sockets.
   - **SAFEC Baseline Mode (`m_safecPerLayerIgmp == true`):** UE maintains per-layer sockets on `MakeSafecLayerGroup(flowId, n)` ($n = 1 \dots k_{\text{local}}$), dynamically issuing real `Igmpv2Header` Join/Leave packets as its locally estimated required layer count $k_{\text{local}}(t)$ changes!
2. **Per-Block Packet Buffering, Deadline Evaluation & RFC 6330 Recovery:**
   - For each `(flowId, blockId)` arriving on `srcSock` or `fecSock`:
     - Strips `AlFecPayloadHeader` (`isRepair`, `pktIdxInBlock`, `esi`, `gSymbols`, `kPkt`).
     - Inserts `pktIdxInBlock` into `rxSrcPkts` (if `!isRepair`) or `rxFecPkts` (if `isRepair`) so duplicate L2 frames are never double-counted, and records inter-arrival sequence gaps for burst-run statistics!
     - On first packet seen for `(flowId, blockId)` (or via a periodic per-flow block-boundary timer at `(w + 1) * T_{w,i} + 25 ms` jitter margin so **completely erased 100%-lost blocks are also scored accurately as failed blocks!** — **CRITICAL:** do NOT rely solely on packet-arrival triggers, or 100%-erased blocks in dead-zone outliers would never be counted!):
       - `distinctSrcPkts = rxSrcPkts.size()` ($M_{\text{src}} \in [0, K_{\text{pkt},i}]$),
       - `distinctFecPkts = rxFecPkts.size()` ($M_{\text{fec}}$),
       - `distinctSymbols = flow.gSrc * distinctSrcPkts + flow.gFec * distinctFecPkts` ($M_{\text{sym}}$),
       - `preFecErasure = 1.0 - double(distinctSrcPkts) / double(flow.kPkt)` ($\epsilon_{\text{pre},u,i,w}$),
       - `recovered = m_codec->EvaluateBlockRecovery(distinctSymbols, flow.gSrc * flow.kPkt, flow, m_rng)`,
       - `postFecFailed = !recovered` ($e_{u,i,w} \in \{0, 1\}$),
       - Notifies passive ground-truth observer callback `m_blockOutcomeTrace(m_ueId, m_currentApId, flowId, blockId, preFecErasure, distinctFecPkts, postFecFailed)`.
3. **Passive Radio Sniffing & Inter-AP Handover Detection:**
   - Connects to `StaWifiNetDevice->GetPhy()->TraceConnectWithoutContext("MonitorSnifferRx", ...)` (`ns-3.40` signature: `(Ptr<const Packet>, uint16_t freq, WifiTxVector, MpduInfo, SignalNoiseDbm signalNoise, uint16_t staId)`): updates EWMA `m_meanSnrDb` (`signalNoise.signal - signalNoise.noise`) and `m_meanRssiDbm` (`signalNoise.signal`).
   - Connects to `StaWifiMac` `"Assoc"` (`Mac48Address bssid`) and `"DeAssoc"` trace sources:
     - Maps `bssid` via `bssidToApIdMap` to update `m_currentApId` ($\phi(u,t)$).
     - Whenever `m_currentApId` changes (roaming handover!), **immediately re-emits IGMPv2 Join packets on the new AP** and triggers an immediate uplink telemetry report so the SDN controller grafts the new AP branch within milliseconds!
4. **In-Band Periodic Uplink Telemetry Sender (`Eq. 14–15`, `Eq. 31`):**
   - Initial report scheduled at `startTime + Uniform(0.05, m_fbSchema.periodSec)` (preventing artificial synchronized collisions across $U$ UEs), then every `m_fbSchema.periodSec` ($T_{\text{fb},u}$).
   - Draws `Uniform(0,1) <= m_fbSchema.sampleProb` ($\pi_{\text{fb},u}$). If active:
     - Builds `UeFullReportData` from blocks completed since previous report, calls `UeTelemetryFragmenter::BuildFragmentedPackets(reportData, m_fbSchema)`, and sends every fragment over a real unicast `UdpSocket` (`useTcp == false`) or persistent `TcpSocket` (`useTcp == true`) to `(telemetryServerIp, DEFAULT_TELEMETRY_PORT)`!

---

## 2. Exact Spatial & Mobility Builder (`UeMobilityBuilder` in `ue-fec-rx-and-mobility.{h,cc}`)

Provides `static std::vector<bool> InstallUeMobility(NodeContainer ueNodes, const std::vector<Vector>& apPositions, UeMobilityProfile profile, double outlierFrac, double cellRadiusM = 18.0, double simDurationSec = 120.0)` returning `isOutlier[u]`:
- **Profile `M1_STATIC_RADIAL_AND_OUTLIERS`:**
  - Assigns UEs evenly across `apPositions`.
  - First `(1 - outlierFrac)` normal UEs distributed across 3 concentric radial rings (`3 m` near, `9 m` mid, `15 m` cell-edge) at uniform angles (`z = 1.2 m`).
  - Remaining `outlierFrac` dead-zone outlier UEs placed at `42 m..48 m` (or tagged in `MatrixPropagationLossModel` with `+32 dB` wall/partition attenuation so they experience ~90%–96% packet loss while staying associated to beacons at 6 Mbps!).
- **Profile `M2_INTRA_CELL_RANDOM_WALK`:**
  - Installs `RandomWalk2dMobilityModel` (`Mode = Time`, `Time = Seconds(2.0)`, `Speed = Uniform[0.6, 1.5] m/s`, `Bounds = Rectangle` centered on assigned AP).
- **Profile `M3_INTER_AP_WAYPOINT_ROAMING`:**
  - Configures co-channel or multi-channel `StaWifiNetDevice` scanning and installs `WaypointMobilityModel` moving roaming UEs smoothly from `AP 1 (x = 0)` $\to$ `AP 2 (x = 35)` (and back or onward to `AP 3`) over `[15 s .. simDurationSec - 15 s]`.
- **Profile `M4_MIXED_STATIONARY_ROAMING`:**
  - 70% M1 radial stationary UEs + 25% M3 inter-AP roaming UEs + 5% dead-zone outliers.

