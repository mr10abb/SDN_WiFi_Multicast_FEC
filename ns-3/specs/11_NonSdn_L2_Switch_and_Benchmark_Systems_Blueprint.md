# Blueprint 11 — True Non-SDN Benchmark Systems (`nonsdn-l2-switch-and-baselines.{h,cc}`)
**Owning Work Package:** `WP-3`  
**Files:** `ns-3.40/contrib/sdn-multicast-fec/model/nonsdn-l2-switch-and-baselines.h`, `model/nonsdn-l2-switch-and-baselines.cc`  
**Purpose:** Implement **authentic, 100% Non-SDN wired switching and end-to-end non-SDN adaptive baselines** (running with **zero** `OFSwitch13Device` and **zero** `SdnFecController`) so Journal 1 benchmarks Wired-SDN not only against legacy static 40% flooding, but also against the strongest possible modern non-SDN multicast alternatives that Q1 IEEE reviewers expect.

---

## 1. Why Four True Non-SDN Benchmarks Make Journal 1 Reviewer-Proof

A top-tier Q1 IEEE reviewer will ask: *"Why do you need an OpenFlow 1.3 SDN fabric or groupcast AL-FEC? Couldn't an operator just use commodity non-SDN IGMP-snooping Ethernet switches with (a) sender-side adaptive FEC, (b) receiver-driven per-layer IGMP multicast, or (c) commodity in-AP Multicast-to-Unicast conversion (IEEE 802.11aa DMS)?"*

By combining this compact (~180-line) non-SDN wired switch module with the ~55-line `NonSdnApM2uBridge` in `Blueprint 06` on Topology `T3` (identical physical wired links, identical non-SDN Wi-Fi APs, identical UEs, and identical RF interference, with **no OpenFlow switches and no SDN controller**), we evaluate **four genuine Non-SDN benchmark architectures**:

1. **Benchmark `N1` — Legacy Non-SDN Dumb Layer-2 STP + Static Worst-Case FEC (40%)** *(Thesis Non-SDN Baseline)*:
   - Wired switches run standard IEEE 802.1D MAC learning over the loop-free Spanning Tree (`inLegacyStp == true`) with **IGMP snooping disabled** (`enableIgmpSnooping = false`).
   - Every multicast frame (`01:00:5E:xx:xx:xx`) is flooded across all STP branches (including APs with zero active subscribers, Eq. 25 & Eq. 30).
   - Head-end sender transmits fixed $r_{i,\text{static}}$ (e.g., 40% loss protection); UE feedback is disabled ($\pi_{\text{fb}} = 0$).
2. **Benchmark `N2` — Non-SDN IGMPv2-Snooping Layer-2 Switches + End-to-End Sender-Adaptive FEC** *(Strong Modern Non-SDN Single-Rate Competitor)*:
   - Wired switches run standard non-SDN IEEE 802.1D MAC learning + **RFC 4541 IGMPv2 Snooping** (`enableIgmpSnooping = true`), pruning unsubscribed AP branches (`239.192.i.1` / `239.192.i.2`) without SDN!
   - UEs send their periodic UDP/TCP telemetry feedback packets across the non-SDN L2 switches to `TelemetryServerApp`, which forwards the global cohort summary to `NonSdnSenderFecController` at the **Head-End Sender**.
   - Even when we give the Head-End Sender our exact Q1 Protected-Subcohort Quantile-Conformal math (Eq. 16–18), **without in-network SDN layer filtering the sender can emit only ONE global repair count $r_i(t_m) = \max_{j \in \mathcal{A}_i(t_m)} r_{i,j}(t_m)$ to all subscribed APs**—exposing the severe multi-AP "crying-baby" bottleneck whenever APs have heterogeneous interference/loss!
3. **Benchmark `N3` — Non-SDN IGMPv2-Snooping Layer-2 Switches + Receiver-Driven Per-Layer Multicast (Authentic Non-SDN SAFEC / RLM)**:
   - Wired switches run pure non-SDN **RFC 4541 IGMPv2 Snooping** (`enableIgmpSnooping = true`).
   - Head-end sender emits $L_{\max,i}$ separate IPv4 multicast groups `239.193.i.1` .. `239.193.i.L_max` (`MakeSafecLayerGroup(flowId, n)`).
   - Each UE independently estimates its required layer count $k_u(t)$ from its local pre/post-FEC loss and emits real wire `Igmpv2Header` Join (`0x16`) / Leave (`0x17`) packets for groups `1 .. k_u(t)`.
   - Because standard non-SDN IGMP-snooping switches forward group `n` out an AP port whenever **at least one UE** on that AP has joined group `n`, each AP receives $\max_{u \in \mathcal{U}_{i,j}} k_u(t)$ — demonstrating authentically on a real non-SDN L2 network both (i) **complete vulnerability to 5% dead-zone outlier UEs** and (ii) **$O(S \cdot L_{\max})$ L2 multicast forwarding state explosion** (`GetSnoopedMulticastGroupCount()`) compared to Wired-SDN's $\operatorname{popcount}(\kappa_d)$ CIDR rules!
4. **Benchmark `N4` — Non-SDN IGMPv2-Snooping Layer-2 Switches + In-AP Multicast-to-Unicast Conversion (IEEE 802.11aa DMS / Enterprise AP M2U, 0% AL-FEC)**:
   - Wired switches run non-SDN **RFC 4541 IGMPv2 Snooping** (`enableIgmpSnooping = true`); head-end sender emits systematic packets only ($r = 0$, 0% AL-FEC; UE application telemetry disabled $\pi_{\text{fb}} = 0$).
   - Each non-SDN Wi-Fi AP enables standard commodity **Layer-2 Multicast-to-Unicast conversion** (`NonSdnApM2uBridge` in `Blueprint 06`, matching Linux bridge `multicast_to_unicast=1`, Cisco VideoStream / Aruba DMO, and IEEE 802.11aa DMS / RFC 6085): snooping wireless STA MAC addresses from `Igmpv2Header` Joins/Leaves and replicating each multicast frame into $U_j$ individual IEEE 802.11 QoS unicast frames (`dstMac = staMac`, `dstIp = 239.192.i.1`) benefiting from `MinstrelHtWifiManager` auto-rate adaptation, A-MPDU aggregation, and 802.11 MAC ARQ retries.
   - **What it demonstrates scientifically:** At $N_{\text{UE}} = 1\text{–}2$ UEs/AP, `N4` performs excellently; beyond the crossover ($N_{\text{UE}} \gtrsim 4\text{–}6$, collapsing at $N_{\text{UE}} = 15\text{–}50+$), wireless airtime explodes linearly as $O(U_j)$ (versus $O(1)$ for Wired-SDN + Groupcast AL-FEC), and even a single 5% cell-edge/dead-zone outlier UE steps `MinstrelHt` down to 6.5 Mbps `HtMcs0` with 5 MAC retries per packet, saturating the AP TX queue and starving co-channel unicast traffic!

---

## 2. Exact C++ Class Declarations (`nonsdn-l2-switch-and-baselines.h`)

```cpp
#ifndef NONSDN_L2_SWITCH_AND_BASELINES_H
#define NONSDN_L2_SWITCH_AND_BASELINES_H

#include "fec-common-types.h"
#include "fec-tx-and-labeller.h"
#include <ns3/ipv4-address.h>
#include <ns3/mac48-address.h>
#include <ns3/net-device-container.h>
#include <ns3/node.h>
#include <map>
#include <set>

namespace ns3 {
namespace sdnfec {

/**
 * Pure Non-SDN IEEE 802.1D Layer-2 Ethernet Switch with optional RFC 4541 IGMPv2 Snooping.
 * Installed on switch nodes in Topology T3 (across loop-free STP ports `inLegacyStp == true`).
 */
class NonSdnL2Switch : public Object {
  public:
    static TypeId GetTypeId();
    NonSdnL2Switch();
    ~NonSdnL2Switch() override = default;

    /**
     * Attach loop-free switch `CsmaNetDevice` ports.
     * \param switchNode Switch node.
     * \param ports Active STP CsmaNetDevices on this switch.
     * \param enableIgmpSnooping False = Dumb L2 flood (N1); True = RFC 4541 IGMPv2 snooping (N2, N3).
     * \param upstreamRouterPortIdx Optional 0-based index of port facing head-end sender (mrouter port).
     */
    void Install(Ptr<Node> switchNode,
                 const NetDeviceContainer& ports,
                 bool enableIgmpSnooping,
                 int32_t upstreamRouterPortIdx = -1);

    /** Equivalent state-memory metric to switch TCAM entries: learned unicast MACs + snooped (Group,Port) entries. */
    uint32_t GetForwardingStateEntries() const;
    uint32_t GetSnoopedMulticastGroupCount() const { return static_cast<uint32_t>(m_igmpGroupPorts.size()); }

  private:
    void ReceiveFromPort(uint32_t inPortIdx,
                         Ptr<NetDevice> dev,
                         Ptr<const Packet> packet,
                         uint16_t protocol,
                         const Address& src,
                         const Address& dst,
                         NetDevice::PacketType packetType);

    void InspectIgmpFrame(uint32_t inPortIdx, Ptr<const Packet> ipPayloadCopy);
    void EvictExpiredEntries();

    Ptr<Node> m_node;
    std::vector<Ptr<NetDevice>> m_ports;
    bool    m_enableIgmpSnooping = false;
    int32_t m_mrouterPortIdx     = -1;

    // Standard 802.1D Unicast FDB: Mac48Address -> (portIdx, lastSeen)
    std::map<Mac48Address, std::pair<uint32_t, Time>> m_fdb;

    // RFC 4541 IGMPv2 Snooping MDB: MulticastGroupIp -> (portIdx -> lastJoinTime)
    // Note: Tracks active subscriber host IPs per (group, portIdx) so a Leave (0x17) from one UE
    // only prunes `portIdx` when the LAST subscribed UE on that port leaves (or expires after 125s)!
    std::map<Ipv4Address, std::map<uint32_t, std::set<Ipv4Address>>> m_igmpGroupHosts;
    std::map<Ipv4Address, std::set<uint32_t>>                        m_igmpGroupPorts;
};

/**
 * Non-SDN End-to-End Sender-Adaptive FEC Controller (Benchmark N2).
 * Runs at the Head-End Sender (NO SDN switches): ingests TelemetryServerApp UE records and
 * adjusts `UbiquitousUdpFecSenderApp::SetDynamicRepairCap(r_global)` globally across all APs.
 */
class NonSdnSenderFecAdapter : public Object {
  public:
    static TypeId GetTypeId();
    NonSdnSenderFecAdapter() = default;
    ~NonSdnSenderFecAdapter() override = default;

    void Configure(const std::vector<FlowConfig>& flows,
                   const std::map<uint16_t, Ptr<UbiquitousUdpFecSenderApp>>& senderApps,
                   double kappaConf = 0.5,
                   double rTrim = 8.0);

    /** Called each epoch by TelemetryServerApp in Benchmark N2. */
    void IngestGlobalTelemetry(const std::vector<AggregatedUeRecord>& records);

    uint16_t GetCurrentEmittedRepairCount(uint16_t flowId) const;

  private:
    std::map<uint16_t, FlowConfig> m_flows;
    std::map<uint16_t, Ptr<UbiquitousUdpFecSenderApp>> m_senders;
    std::map<uint16_t, double>   m_globalDeltaR; // Global per-flow conformal offset
    std::map<uint16_t, uint16_t> m_currentR;
    double m_kappaConf = 0.5;
    double m_rTrim     = 8.0;
};

} // namespace sdnfec
} // namespace ns3

#endif // NONSDN_L2_SWITCH_AND_BASELINES_H
```

---

## 3. Exact Non-SDN L2 Switch & IGMPv2 Snooping Logic (`nonsdn-l2-switch-and-baselines.cc`)

1. **Promiscuous Port Hook:**
   - For each `portIdx` in `0 .. m_ports.size() - 1`, call `m_ports[portIdx]->SetPromiscReceiveCallback(...)` (exact same mechanism `ns3::BridgeNetDevice` uses, forwarding via `outPort->SendFrom(pkt->Copy(), srcMac, dstMac, protocol)` so original source/destination MAC addresses are preserved identically across hops!).
   - Ignore `PACKET_OUTGOING` (`if (packetType == NetDevice::PACKET_OUTGOING) return;`) so switches never re-ingest their own transmitted frames.
2. **Unicast Learning & Forwarding:**
   - If `!srcMac.IsGroup()`, record `m_fdb[srcMac] = {inPortIdx, Simulator::Now()}`.
   - If `!dstMac.IsGroup()` (unicast Ethernet): look up `dstMac` in `m_fdb`; if found and `outPort != inPortIdx`, `SendFrom` on `m_ports[outPort]`; otherwise flood across all `p != inPortIdx`.
3. **Broadcast (`FF:FF:FF:FF:FF:FF`, e.g., ARP):**
   - Flood across all active STP ports `p != inPortIdx`.
4. **IPv4 Multicast (`01:00:5E:xx:xx:xx`, `protocol == 0x0800`):**
   - Peek `Ipv4Header ipHdr` on a packet copy.
   - **If `ipHdr.GetProtocol() == 2` (IGMPv2 Signalling Frame):**
     - If `m_enableIgmpSnooping`: remove `ipHdr`, deserialise `Igmpv2Header igmp`, extract `Ipv4Address grp = igmp.GetGroupAddress()` and `Ipv4Address hostIp = ipHdr.GetSource()`:
       - On `type == 0x16` (Join): insert `hostIp` into `m_igmpGroupHosts[grp][inPortIdx]`; insert `inPortIdx` into `m_igmpGroupPorts[grp]`.
       - On `type == 0x17` (Leave): erase `hostIp` from `m_igmpGroupHosts[grp][inPortIdx]`; if that set becomes empty, erase `inPortIdx` from `m_igmpGroupPorts[grp]`!
     - Forward the IGMP report upstream toward `m_mrouterPortIdx` (or flood if `m_mrouterPortIdx < 0`) so upstream switches in the multi-tier L2 tree also snoop `(grp, childSwitchPort)` automatically! *(Important detail: because `hostIp` is preserved in `ipHdr.GetSource()`, every upstream L2 switch in the tree accurately tracks the exact set of downstream subscribed `hostIp`s per port too—so multi-switch IGMP snooping across all 7 switches works out of the box with zero extra protocol messages!)*
   - **If Multicast Data Frame (`ipHdr.GetDestination().IsMulticast()` and `ipHdr.GetProtocol() != 2`):**
     - If `!m_enableIgmpSnooping` (**Benchmark N1**): flood out all `p != inPortIdx`.
     - If `m_enableIgmpSnooping` (**Benchmarks N2 & N3**): look up `grp = ipHdr.GetDestination()` in `m_igmpGroupPorts`; forward **only** out ports `p != inPortIdx` present in `m_igmpGroupPorts[grp]` (dropping silently if no downstream port has joined `grp`)!

*(Note in `fec-tx-and-labeller.h`: add trivial 1-line setter `void SetDynamicRepairCap(uint16_t maxRepairPkts) { m_maxRepairEmit = std::min(maxRepairPkts, m_flow.rMax); }` on `UbiquitousUdpFecSenderApp` so `NonSdnSenderFecAdapter` in Benchmark N2 can adjust the sender's emitted repair count dynamically at each epoch!)*

