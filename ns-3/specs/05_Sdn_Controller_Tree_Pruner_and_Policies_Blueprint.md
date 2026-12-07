# Blueprint 05 — SDN Controller, LLDP Discovery, Tree Pruner & Policies (`sdn-fec-controller.{h,cc}`)
**Owning Work Package:** `WP-2`  
**Files:** `model/sdn-fec-controller.{h,cc}`  
**Mathematical Reference:** Section II (Proposition 1), Section III-C (Policy A Eq. 16–19 Proposition 2; Policy B Eq. 20–21 Proposition 3 MCKP DP), and Section IV (Algorithm 1) of `journal1_mathematical_model.tex`; `matlab/raptorq_block_sizing.m`, `matlab/sdn_fec_selectors.m`, `matlab/sdn_tree_and_tcam.m`.

---

## 1. Critical Architectural Requirements

1. **Loop-Safe ARP & Unicast Handling Across Redundant Mesh Topologies (`T2`):**
   - Because Topology `T2` contains mesh cross-links (`2-3`, `4-5`, `6-7`), naive `OFPP_FLOOD` on ARP broadcasts or unknown unicast would create an instant infinite broadcast storm!
   - **Solution:** `SdnFecController` maintains:
     - `m_hostTable`: `Mac48Address -> (dpId, portNo)` and `Ipv4Address -> Mac48Address` learned from incoming ARP/unicast `PacketIn` frames (only learning from **edge non-inter-switch ports** once LLDP identifies switch-to-switch ports!).
     - When an ARP request or unknown unicast arrives before its target MAC is learned, the controller floods it **only out non-inter-switch edge ports** across all connected switches via `OFPT_PACKET_OUT` (zero mesh-loop risk!), and once destination `(dstDpId, dstPort)` is known, installs shortest-path unicast `OFPFlowMod` rules (`prio=40000`) along the Dijkstra path from `srcDpId` to `dstDpId`!
2. **Live 1 Hz LLDP Topology Discovery (`0x88CC`):**
   - Every `1.0 s` (starting at `t = 0.05 s` after switch handshakes), `EmitLldpProbes()` sends an Ethernet frame (`srcMac = localMac`, `dstMac = 01:80:C2:00:00:0E`, `ethType = 0x88CC`, `LldpDiscoveryHeader(dpId, portNo, nowMicros)`) out every port `1 .. GetNSwitchPorts()` of every registered switch via `OFPT_PACKET_OUT`.
   - When `HandlePacketIn` receives `eth_type == 0x88CC` on `(rxDpId, rxInPort)`, it inserts directed link `(txDpId, txOutPort) -> (rxDpId, rxInPort)` into `m_discoveredGraph` and marks both endpoints as **inter-switch trunk ports**.
3. **IGMPv2 Edge Snooping (`ip_proto == 2`):**
   - When `HandlePacketIn` receives `eth_type == 0x0800` and `ip_proto == 2` on a non-trunk edge port `(dpId, inPort)` attached to AP $j$:
     - Deserialises `Ipv4Header` + `Igmpv2Header`.
     - Maps `groupAddress` (`239.192.i.1` / `239.192.i.2`, or `239.193.i.n` in SAFEC mode) to `flowId` (and `layerIdx` for SAFEC).
     - On `Join (0x16)`: adds `srcIp` to active IGMP host set on `(flowId, apId)`; if AP $j$ was previously inactive on `flowId`, **immediately grafts** AP $j$ onto $\mathcal{T}_i(t)$ with initial cold-start layer $k_{i,j}$!
     - On `Leave (0x17)`: removes `srcIp` (and prunes AP $j$ if no active subscribers remain).

---

## 2. Exact C++ Class Declaration (`sdn-fec-controller.h`)

```cpp
#ifndef SDN_FEC_CONTROLLER_H
#define SDN_FEC_CONTROLLER_H

#include "fec-common-types.h"
#include "sdn-of13-switch-manager.h"
#include <ns3/ofswitch13-module.h>

namespace ns3 {
namespace sdnfec {

struct ControllerParams {
    ControlPolicyMode   policyMode      = ControlPolicyMode::POLICY_A_QUANTILE_CONFORMAL;
    RuleCompressionMode compressionMode = RuleCompressionMode::ALIGNED_WBIT_CIDR;
    uint8_t             maskWidthBits   = 32;    // 32 = strict OF 1.3 ip_src CIDR; 16 = udp_src
    bool                egressRewrite   = false; // \chi_{rw,j}
    double              epochSec        = 10.0;  // \Delta t [s]
    double              lookbackWinSec  = 30.0;  // T_{win,i} [s]
    double              staleTimeoutSec = 35.0;  // T_{stale,i} [s]
    uint16_t            kMinFloor       = 0;     // k_{min,i}
    double              kappaConf       = 0.5;   // \kappa_{conf,i}
    double              rTrim           = 8.0;   // r_{trim,i}
    double              rhoMaxDomain    = 0.45;  // \rho_{max,D} for Policy B
    double              deltaRhoQuantum = 2e-4;  // \delta_\rho for Policy B MCKP DP
    double              lambdaAir       = 0.20;  // \lambda_{air,D}
    double              xiHysteresis    = 0.0;   // \xi_i
    bool                useChernoffFast = false; // False = exact Binomial r_i^*; True = Prop. 1 r_i^{Ch}
};

class SdnFecController : public OFSwitch13Controller {
  public:
    static TypeId GetTypeId();
    SdnFecController();
    ~SdnFecController() override;

    void Configure(const ControllerParams& params,
                   const std::vector<FlowConfig>& flows,
                   Ptr<SdnOf13SwitchManager> swManager);

    /** Register physical port attachments for ingress sender/VNF and APs (port -> apId). */
    void RegisterEndpoints(uint64_t ingressDpId, uint32_t ingressPort,
                           const std::map<uint16_t, std::pair<uint64_t, uint32_t>>& apAttachments,
                           const std::map<uint16_t, uint16_t>& apChannels,
                           const std::map<uint16_t, Ipv4Address>& flowCanonicalSrcIps);

    /** Invoked over real TCP/UDP loopback/control socket or service hook by TelemetryServerApp. */
    void IngestTelemetrySnapshot(const std::vector<AggregatedUeRecord>& records);

    /** Optional hook for Baseline B4a (ERED-FEC): AP downlink queue occupancy fraction [0,1]. */
    void UpdateApQueueOccupancy(uint16_t apId, double queueOccupancyFrac);

    // --- Self-Contained C++ Analytical Solvers (Exact Match to Task 3 MATLAB!) ---
    static double ComputeFecBlockFailSym(uint16_t r, double l, uint16_t kPkt, uint16_t g,
                                         double kappaFec, double betaFec);
    static double ComputeFecBlockFailAsym(uint16_t r, double lSrc, double lFec,
                                          const FlowConfig& flow);
    static double ComputeBetaBinomialFail(uint16_t r, uint32_t eObs, uint32_t nObs,
                                          const FlowConfig& flow);
    static uint16_t ComputeMinRepairExact(double lSrc, double lFec, const FlowConfig& flow);
    static uint16_t ComputeChernoffUpperBound(double l, const FlowConfig& flow, double theta = 0.01);

    /** Proposition 3 Exact Bellman MCKP Dynamic Programming Solver. */
    static std::vector<uint16_t> SolveMckpExactDp(
        const std::vector<std::vector<double>>& utilityCurves,
        const std::vector<std::vector<uint32_t>>& costQuanta,
        uint32_t budgetMax,
        const std::vector<uint16_t>& kMinVec);

    /** Diagnostic getter for current active layer allocation k_{i,j}(t_m). */
    uint16_t GetSelectedLayer(uint16_t flowId, uint16_t apId) const;
    double   GetConformalOffset(uint16_t flowId, uint16_t apId) const;

  protected:
    void HandshakeSuccessful(Ptr<const RemoteSwitch> swtch) override;
    ofl_err HandlePacketIn(struct ofl_msg_packet_in* msg,
                           Ptr<const RemoteSwitch> swtch,
                           uint32_t xid) override;

  private:
    void EmitLldpProbes();
    void RunControlEpoch(); // Scheduled every m_params.epochSec (\Delta t)
    void RecompileAndInstallFlowTrees();

    void SendPacketOut(uint64_t dpId, uint32_t inPort, uint32_t outPort,
                       const uint8_t* data, size_t len);

    ControllerParams m_params;
    std::map<uint16_t, FlowConfig> m_flows;
    Ptr<SdnOf13SwitchManager> m_swManager;

    // Live LLDP-discovered directed topology: srcDpId -> (dstDpId -> (outPortOnSrc, cost))
    struct DiscoveredLink { uint64_t dstDpId; uint32_t srcPort; uint32_t dstPort; double cost; };
    std::map<uint64_t, std::vector<DiscoveredLink>> m_adj;
    std::map<uint64_t, std::set<uint32_t>> m_trunkPorts; // Inter-switch ports excluded from edge flood
    std::map<uint64_t, Ptr<const RemoteSwitch>> m_switches;

    // Learned unicast MAC location: Mac48Address -> (edgeDpId, edgePort)
    std::map<Mac48Address, std::pair<uint64_t, uint32_t>> m_macLocation;

    // Active state per (flowId, apId)
    std::map<std::pair<uint16_t, uint16_t>, uint16_t> m_activeLayers;   // k_{i,j}(t_m)
    std::map<std::pair<uint16_t, uint16_t>, double>   m_deltaR;         // \Delta r_{i,j}(t_m)
    std::map<std::pair<uint16_t, uint16_t>, std::string> m_installedRuleDigest; // Delta-diff cache
};

} // namespace sdnfec
} // namespace ns3

#endif // SDN_FEC_CONTROLLER_H
```

---

## 3. Exact C++ Mathematical Subroutines (`sdn-fec-controller.cc`)

1. **Binomial & Beta-Binomial Log-Gamma Stability:**
   - Use standard C++ `<cmath>` `std::lgamma(x)` (`betaln(a,b) = lgamma(a) + lgamma(b) - lgamma(a+b)`) — 100% identical to `matlab/raptorq_block_sizing.m`!
2. **Policy A (`POLICY_A_QUANTILE_CONFORMAL` & `POLICY_A_OPEN_LOOP_ECDF`):**
   - For each `(flowId, apId)` with active UEs $\mathcal{U}_{i,j}(t_m)$:
     - Sort active UEs by `(preFecLossHat, postFecFailHat)` ascending.
     - $N_\gamma = \max(1, \lceil \gamma_i |\mathcal{U}_{i,j}| \rceil)$; $l_{i,j}^* = \text{sorted}[N_\gamma - 1].\text{preFecLossHat}$; $\bar{e}_{i,j}^{(\gamma_i)} = \frac{1}{N_\gamma}\sum_{m=0}^{N_\gamma - 1} \text{sorted}[m].\text{postFecFailHat}$.
     - Compute $r_{\text{base}} = \text{useChernoffFast} ? r_i^{\text{Ch}}(l_{i,j}^*) : r_i^*(l_{i,j}^*, l_{i,j}^*)$.
     - $r_{\text{req}} = \text{ std::clamp}(int(r_{\text{base}}) + int(\text{std::ceil}(\Delta r_{i,j})), 0, int(R_{\max,i}))$.
     - Pick smallest $k \in [k_{\min,i}, L_{\max,i}]$ with $C_i(k) \ge r_{\text{req}}$.
     - If `policyMode == POLICY_A_QUANTILE_CONFORMAL` ($\kappa_{\text{conf}} > 0$): update $\Delta r_{i,j}$ via Eq. (17) (`std::clamp(deltaR + (kappaConf / epsBlk) * (eBarGamma - epsBlk), -rTrim, rHi)`).
3. **Policy B (`POLICY_B_MCKP_UTILITY_DP`):**
   - Partition active APs by wireless channel `apChannels[apId]` (forming co-channel contention domains $\mathcal{D}$).
   - For each $(i,j) \in \mathcal{P}_{\mathcal{D}}(t_m)$, evaluate $\bar{\Psi}_{i,j}(k)$ using `ComputeBetaBinomialFail` at $\tilde{C}_{i,j}(k) = \max(0, C_i(k) - \lceil \Delta r_{i,j}\rceil)$, form $V_{i,j}(k)$ (Eq. 20) and integer airtime weights $a_{i,j}(k) = \lceil \Delta\rho_{i,j}(k)/\delta_\rho \rceil$, and call `SolveMckpExactDp(...)`.
4. **Delta-Diff `OFPFlowMod` Installation:**
   - Serialize each switch `(dpId, flowId)`'s generated command list into a string digest. Only issue `BuildDeleteFlowRulesCmd` + `Add` commands on switches whose rule digest actually changed since epoch $t_{m-1}$ — eliminating transient rule-churn packet drops when $k_{i,j}$ is steady!

