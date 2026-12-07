# Blueprint 01 — Network Topologies & Real-Transport Addressing (`topology-builder.{h,cc}`)
**Owning Work Package:** `WP-3`  
**Files:** `ns-3.40/contrib/sdn-multicast-fec/model/topology-builder.h`, `model/topology-builder.cc`  
**Mathematical Reference:** Section I (`\mathcal{G}=(\mathcal{V},\mathcal{E})`, conflict graph `\mathcal{G}_{cs}`) & Section IV (`\mathcal{T}_i(t)`) of `journal1_mathematical_model.tex`; `build_default_wired_topology()` in `matlab/default_system_config.m`.

---

## 1. Exact Responsibilities & Non-Shortcut Rules

1. **Zero `Ipv4GlobalRoutingHelper` Cheating:**
   - Never call `Ipv4GlobalRoutingHelper::PopulateRoutingTables()`. It fails across `OFSwitch13Device` and `BridgeNetDevice` and violates real-network realism.
   - Instead, configure every IPv4 end host (Senders, Telemetry Server, Unicast Server/Clients, and Wireless UEs) as a real host on flat Layer-2/SDN subnet `10.1.0.0/16` (`netmask = 255.255.0.0`) with a local default multicast route `Ipv4StaticRouting::SetDefaultMulticastRoute(outIfIndex)` so all ARP, IPv4 unicast, IGMP (`ip_proto = 2`), and `239.x.x.x` multicast frames enter the physical `CsmaNetDevice` or `StaWifiNetDevice` natively.
2. **Strict `ofswitch13` Node Rules (Verified From `ofswitch13 5.2.3`):**
   - **Do NOT** call `InternetStackHelper::Install(...)` on `switchNodes` or `controllerNode` (`OFSwitch13InternalHelper` installs the stack on `controllerNode` internally and crashes if called twice or if a second `Application` is installed on `controllerNode`!).
   - **Do NOT** assign IPv4 addresses to `CsmaNetDevice` ports that belong to switches or AP `BridgeNetDevice` ports.
   - Place `TelemetryServerApp` on its own dedicated wired `Node` (`telemetryServerNode`, IPv4 `10.1.0.254`), never on `controllerNode`.
   - Use 2-device point-to-point `CsmaChannel` links (`Config::SetDefault("ns3::CsmaChannel::FullDuplex", BooleanValue(true))`, `DataRate = B_e`, `Delay = linkDelay`, default `1Gbps` / `100us`) for every directed/bidirectional wired link `(u, v)`, recording the exact 1-based OpenFlow switch port numbers `(portOnU, portOnV)` returned by `OFSwitch13Device::AddSwitchPort(portDev)` (ports in OpenFlow 1.3 start at `1`).

---

## 2. Exact C++ Data Structures & Class Declaration (`topology-builder.h`)

```cpp
#ifndef TOPOLOGY_BUILDER_H
#define TOPOLOGY_BUILDER_H

#include "fec-common-types.h"
#include "nonsdn-l2-switch-and-baselines.h"
#include <ns3/bridge-module.h>
#include <ns3/csma-module.h>
#include <ns3/internet-module.h>
#include <ns3/network-module.h>
#include <ns3/ofswitch13-module.h>
#include <ns3/spectrum-module.h>
#include <ns3/wifi-module.h>

namespace ns3 {
namespace sdnfec {

struct WiredLinkSpec {
    uint32_t swU           = 1;     // 1-based switch index u \in {1..V}
    uint32_t swV           = 2;     // 1-based switch index v \in {1..V}
    double   cost          = 1.0;   // Routing metric
    std::string dataRate   = "1Gbps";
    std::string delay      = "100us";
    bool     inLegacyStp   = true;  // Active in T3 Legacy L2 spanning tree
};

struct ApCellSpec {
    uint16_t apId          = 1;     // 1-based AP index j \in {1..A}
    uint32_t attachSwitch  = 1;     // 1-based egress switch v_{eg}(j)
    uint16_t wifiChannelNum= 56;    // 5 GHz channel (e.g., 56 = 5280 MHz, 36 = 5180 MHz, 100, 149)
    Vector   position      = Vector(0.0, 0.0, 3.0);
    std::string mcDataMode = "HtMcs2"; // 19.5 Mbps fixed multicast MCS
    MulticastMacMode macMode = MulticastMacMode::MODE_A_TXOP_BURST;
    uint16_t numBurstFrames= 16;
    Time     beaconInterval= MicroSeconds(102400); // 100 TU
    // Benchmark N4 ONLY (False in Proposed Wired-SDN & N1..N3!):
    bool     enableMulticastToUnicast = false; // IEEE 802.11aa DMS / RFC 6085 L2 M2U conversion
    bool     m2uUseAutoRate           = true;  // True = MinstrelHtWifiManager; False = fixed m2uUnicastMode
    std::string m2uUnicastMode        = "HtMcs6";
};

struct UnicastCompetitorSpec {
    bool     enabled       = true;
    uint16_t wifiChannelNum= 56;
    bool     dedicatedAp   = true;  // True -> AP2 + STA on Ch. 56 (Thesis Ch. 3/5); False -> via AP 1
    uint32_t attachSwitch  = 3;     // Switch feeding unicast server/AP
    Vector   apPosition    = Vector(4.0, 0.0, 3.0);
    Vector   staPosition   = Vector(4.0, 3.0, 1.2);
    std::string ucDataMode = "HtMcs6"; // 58.5 Mbps (or "HtMcs7" = 65.0 Mbps)
    uint16_t ampduSubframes= 11;    // B = 11 subframes
    uint32_t udpPayloadBytes= 1470; // S_{uc} / 8
    bool     enableRtsCts  = true;  // \chi_{RTS}
    bool     enableBlockAck= true;  // \chi_{BA}
    std::string offeredRate= "70Mbps"; // Saturated UDP load
};

struct TopologyBuildConfig {
    TopologyPreset preset          = TopologyPreset::T1_TWO_AP_COCHANNEL_BENCHMARK;
    bool     enableNonSdnIgmpSnooping = false; // T3 only: false = N1 Dumb L2 flood; true = N2/N3/N4 RFC 4541 IGMPv2 snooping
    bool     enableApMulticastToUnicast = false; // True in Benchmark N4 ONLY (propagated to ApCellSpec)
    bool     m2uUseAutoRate        = true;     // Benchmark N4 rate manager toggle
    bool     useInNetworkVnf       = false; // False = Integrated sender; True = 2-port VNF node
    uint16_t numSenders            = 1;     // Head-end sender hosts (flows can share or split senders)
    uint32_t numUesTotal           = 40;    // Distributed across APs or explicit per-AP counts
    std::vector<uint32_t> uesPerAp;         // Optional explicit UE count per AP j
    uint32_t switchTcamCapacity    = 2000;  // C_v (FlowTableSize on OFSwitch13Device)
    std::vector<WiredLinkSpec> customLinks; // Empty -> auto populate from preset (T1 or T2 7-switch)
    std::vector<ApCellSpec>    customAps;   // Empty -> auto populate from preset
    UnicastCompetitorSpec      unicastSpec;
};

// Complete wired + wireless handles returned after construction
struct WiredEdgeRecord {
    uint32_t edgeIdx       = 0;
    uint32_t swU           = 0; // 1-based switch index
    uint32_t swV           = 0; // 1-based switch index
    uint64_t dpIdU         = 0; // OpenFlow Datapath ID of swU
    uint64_t dpIdV         = 0; // OpenFlow Datapath ID of swV
    uint32_t portOnU       = 0; // 1-based OpenFlow port on swU
    uint32_t portOnV       = 0; // 1-based OpenFlow port on swV
    double   cost          = 1.0;
    bool     inLegacyStp   = true;
    Ptr<CsmaNetDevice> devOnU;
    Ptr<CsmaNetDevice> devOnV;
};

struct BuiltTopology {
    TopologyBuildConfig config;
    Ptr<MultiModelSpectrumChannel> spectrumChannel; // Shared 5 GHz RF spectrum medium
    Ptr<MatrixPropagationLossModel> customLossOverride; // Used for Hidden-Node (\chi_{CCA}=0) isolation

    NodeContainer senderNodes;
    Ptr<Node>     vnfNode;               // Non-null iff useInNetworkVnf == true
    NodeContainer switchNodes;           // Size V
    Ptr<Node>     controllerNode;        // Null in T3 Legacy L2 baseline
    Ptr<Node>     telemetryServerNode;   // Dedicated wired node at 10.1.0.254
    NodeContainer multicastApNodes;      // Size A (pure L2-bridged non-SDN APs)
    NodeContainer unicastApNodes;        // Co-channel unicast AP2 (if dedicatedAp)
    NodeContainer unicastServerNodes;    // Wired unicast source/sink host
    NodeContainer unicastStaNodes;       // Wireless unicast receiver STA
    NodeContainer ueNodes;               // Size U wireless multicast STAs

    Ptr<OFSwitch13InternalHelper> of13Helper;
    OFSwitch13DeviceContainer     of13Devices;
    std::vector<Ptr<NonSdnL2Switch>> nonSdnSwitches; // Populated in T3_LEGACY_L2_STP_BASELINE (size V; zero OpenFlow!)

    std::vector<uint64_t> swIdxToDpId;   // 1-based swIdx -> dpId
    std::map<uint64_t, uint32_t> dpIdToSwIdx;
    std::vector<WiredEdgeRecord> wiredEdges; // Bidirectional entries (u->v and v->u)

    // Egress attachment map for each AP j \in {1..A}: (egressSwIdx, egressOfPortNo)
    std::map<uint16_t, std::pair<uint32_t, uint32_t>> apAttachment;
    std::map<uint16_t, Mac48Address> apBssidMap; // apId -> ApWifiNetDevice MAC (BSSID)

    // Ingress attachment for head-end / VNF: (ingressSwIdx, ingressOfPortNo)
    std::pair<uint32_t, uint32_t> ingressAttachment;
    std::pair<uint32_t, uint32_t> telemetryAttachment;

    Ipv4Address telemetryServerIp = Ipv4Address("10.1.0.254");
    std::vector<Ipv4Address> senderIps;
    std::vector<Ipv4Address> ueIps;
};

class TopologyBuilder {
  public:
    /**
     * Construct complete wired + wireless topology and install custom controller app.
     * \param cfg Parameterised topology spec.
     * \param controllerApp Pre-created SdnFecController instance (ignored in T3_LEGACY_L2).
     */
    static BuiltTopology Build(const TopologyBuildConfig& cfg,
                               Ptr<OFSwitch13Controller> controllerApp);

    /** Populate default 3-switch T1 or 7-switch T2 link/AP lists matching MATLAB `cfg.topo`. */
    static void PopulatePresetDefaults(TopologyBuildConfig& cfg);
};

} // namespace sdnfec
} // namespace ns3

#endif // TOPOLOGY_BUILDER_H
```

---

## 3. Exact Preset Topologies & Wiring Sequence (`topology-builder.cc`)

1. **Preset `T1_TWO_AP_COCHANNEL_BENCHMARK`:**
   - $V = 3$ OpenFlow 1.3 switches: `Sw1` (Ingress Core: attaches Sender/VNF and Telemetry Server), `Sw2` (Edge Multicast: attaches `AP 1` on Ch. 56 at `(0, 0, 3.0)`), `Sw3` (Edge Unicast/Redundant: attaches `AP 2` or Unicast Server on Ch. 56 at `(4.0, 0, 3.0)`), connected via triangle `(1-2, cost 1.0, STP=true)`, `(1-3, cost 1.0, STP=true)`, `(2-3, cost 1.5, STP=false)`.
2. **Preset `T2_SEVEN_SWITCH_MULTI_AP_MESH` (Exact Match to `matlab/default_system_config.m`):**
   - $V = 7$ OpenFlow 1.3 switches:
     - Core `Sw1` (attaches Head-End Senders/VNF + Telemetry Server `10.1.0.254`),
     - Aggregation `Sw2` (West), `Sw3` (East),
     - Edge `Sw4 -> AP 1` `(0, 0, 3.0, Ch. 56)`, `Sw5 -> AP 2` `(35, 0, 3.0, Ch. 56 co-channel contention pair!)`, `Sw6 -> AP 3` `(80, 0, 3.0, Ch. 36 orthogonal roaming cell)`, `Sw7 -> AP 4` `(125, 0, 3.0, Ch. 149 orthogonal cell)`.
     - Tree links (`STP=true`, cost `1.0`): `(1,2), (1,3), (2,4), (2,5), (3,6), (3,7)`.
     - Mesh cross-links (`STP=false`, cost `1.5`): `(2,3), (4,5), (6,7)`.
3. **Preset `T3_LEGACY_L2_STP_BASELINE` (True Non-SDN Wired Switching for Benchmarks `N1`, `N2`, `N3`):**
   - Identical physical links, wireless channel, APs, and UEs, with **zero `OFSwitch13Device` and zero `controllerNode`**.
   - Each switch $v \in \{1 \dots V\}$ installs `NonSdnL2Switch` (`Blueprint 11`) strictly across links marked `inLegacyStp == true` (preventing L2 broadcast loops on cross-links), passing `cfg.enableNonSdnIgmpSnooping` (`false` for Benchmark `N1` Dumb L2 flood matching Eq. 25; `true` for Benchmarks `N2` & `N3` RFC 4541 IGMPv2 snooping) and setting `upstreamRouterPortIdx` to the 0-based port index on switch $v$ along the STP parent edge toward `Sw1` / head-end sender ingress so wire IGMPv2 Joins/Leaves propagate up all tiers of the non-SDN L2 tree.
4. **OpenFlow Switch Setup Sequence (for `T1` and `T2`):**
   - Create all switch-to-switch, sender-to-switch, telemetry-to-switch, and switch-to-AP `CsmaHelper` 2-node links first, collecting `NetDeviceContainer switchPorts[v]` and recording the 1-based port index (`switchPorts[v].GetN()`) in `wiredEdges` and `apAttachment`.
   - Instantiate `of13Helper = CreateObject<OFSwitch13InternalHelper>()`.
   - Set `Config::SetDefault("ns3::OFSwitch13Device::FlowTableSize", UintegerValue(cfg.switchTcamCapacity))`.
   - Call `of13Helper->InstallController(controllerNode, controllerApp)`.
   - For each switch $v = 1 \dots V$: `Ptr<OFSwitch13Device> dev = of13Helper->InstallSwitch(switchNodes.Get(v-1), switchPorts[v])`, storing `dev->GetDpId()`.
   - Call `of13Helper->CreateOpenFlowChannels()` once at the end.
5. **Host IPv4 & Multicast Route Wiring Helper (`ConfigureEndHostIpv4`):**
   - Assign `10.1.x.y/16` directly via `Ipv4InterfaceContainer` on end-host devices (`senderDevs`, `telemetryDev`, `unicastServerDev`, `unicastStaDev`, `ueWifiDevs`).
   - On every end host, retrieve `Ptr<Ipv4StaticRouting> sr = Ipv4RoutingHelper::GetRouting<Ipv4StaticRouting>(node->GetObject<Ipv4>()->GetRoutingProtocol())` and call `sr->SetDefaultMulticastRoute(1)` so `224.0.0.0/4` traffic exits the host's network interface without needing `GlobalRouting`.

