# Blueprint 04 — OpenFlow 1.3 Switch Manager, `dpctl` Rules & TCAM/Link Counters
**Owning Work Package:** `WP-2`  
**Files:** `model/sdn-of13-switch-manager.{h,cc}`  
**Mathematical Reference:** Section IV (`Eq. 22–28`, Proposition 4 $W$-bit dyadic CIDR compression, Algorithm 1, static switch-wide `224.0.0.0/4 -> DROP`, transit-safe egress `Set-Field` / `OFPGT_ALL`, wired core bandwidth $R_{\text{wired},e}(t)$, TCAM utilisation $\eta_v(t)$) of `journal1_mathematical_model.tex`.

---

## 1. Verified BOFUSS / `ofswitch13 5.2.3` `DpctlExecute` Syntax Rules

Verified directly from `ofsoftswitch13/sources/utilities/dpctl.c` (`commit 1b6106e3`):
1. **Exact Match Keywords:**
   - Ethernet type: `eth_type=0x0800` (IPv4), `eth_type=0x0806` (ARP), `eth_type=0x88cc` (LLDP).
   - IPv4 protocol: `ip_proto=2` (IGMP), `ip_proto=17` (UDP), `ip_proto=6` (TCP).
   - IPv4 source with CIDR prefix (`W = 32`, `OXM_OF_IPV4_SRC` / `OXM_OF_IPV4_SRC_W`):
     - When `q == 0` (`prefixLen == 32`, exact single address): `ip_src=10.254.1.4`
     - When `q > 0` (`prefixLen = 32 - q` in `0..31`): `ip_src=10.254.1.0/29` (or dotted mask `ip_src=10.254.1.0/255.255.255.248` — **note:** always ensure `(val & ~mask) == 0` as guaranteed by Proposition 4!).
   - IPv4 destination: `ip_dst=239.192.1.2` or CIDR `ip_dst=224.0.0.0/4`.
   - UDP ports: `udp_src=49152`, `udp_dst=5001` *(Note: BOFUSS `dpctl.c` `MATCH_UDP_SRC` uses unmasked `parse16`; hence `W=32` `ip_src` CIDR is the hardware-native masked mode in strict OpenFlow 1.3, while `W=16` falls back to exact `udp_src` rules unless OVS/NXM is used)*.
2. **Exact Cookie & Deletion Syntax:**
   - Add rule with cookie: `flow-mod cmd=add,table=0,prio=999,cookie=0x1100000100010001,cookie_mask=0xffffffffffffffff <match> apply:<actions>`
   - Delete all repair rules of `flowId` on switch `dpId` in a single command:
     `flow-mod cmd=del,table=0,cookie=0x1100000100000000,cookie_mask=0xffffffff00000000`
   - Hardware silent drop (empty instruction list — **omit `apply:...` completely**!):
     `flow-mod cmd=add,table=0,prio=10,cookie=0x0100000000000001 eth_type=0x0800,ip_dst=224.0.0.0/4`
3. **Transit-Safe Egress Header Rewrite ($\chi_{\text{rw},j} = 1$):**
   - In OpenFlow 1.3 `OFPIT_APPLY_ACTIONS`, actions execute strictly sequentially on the pipeline packet:
     `apply:output=2,output=3,set_field=ip_src:10.1.0.1,output=4`
     outputs the **unmodified** packet (preserving virtual layer IP `10.254.i.(n-1)`) to downstream transit switch ports `2` and `3` **first**, and *only then* rewrites `ip_src` to canonical sender IP `10.1.0.1` before outputting to local AP port `4`!
   - Alternatively (also supported via `BuildAllGroupModCmd`), `group-mod cmd=add,type=all,group=<gid> weight=0,port=any,group=any output=2 weight=0,port=any,group=any set_field=ip_src:10.1.0.1,output=4` clones an isolated packet copy per bucket. Provide **ordered `apply:` transit-first actions** as the lightweight primary compilation (zero extra group-table churn) plus optional `OFPGT_ALL` group mode!

---

## 2. Exact C++ Class Declaration (`sdn-of13-switch-manager.h`)

```cpp
#ifndef SDN_OF13_SWITCH_MANAGER_H
#define SDN_OF13_SWITCH_MANAGER_H

#include "fec-common-types.h"
#include "topology-builder.h"
#include <ns3/ofswitch13-module.h>

namespace ns3 {
namespace sdnfec {

struct PrefixRuleSpec {
    uint32_t val       = 0;  // 32-bit host-order value (or 16-bit port)
    uint32_t mask      = 0;  // 32-bit host-order mask
    uint8_t  prefixLen = 32; // W - q
};

struct SwitchTcamSnapshot {
    Time     timestamp;
    uint32_t swIdx             = 0;
    uint64_t dpId              = 0;
    uint32_t totalFlowEntries  = 0; // OFSwitch13Device::GetFlowTableEntries(0)
    uint32_t groupEntries      = 0; // OFSwitch13Device::GetGroupTableEntries()
    uint32_t capacity          = 2000;
    double   utilization       = 0.0; // \eta_v(t) = r_v(t) / C_v
};

struct WiredLinkRateSnapshot {
    Time     timestamp;
    uint32_t edgeIdx           = 0;
    uint32_t swU               = 0;
    uint32_t swV               = 0;
    uint64_t totalTxBytes      = 0;
    double   intervalRateMbps  = 0.0; // R_{wired,e}(t) in Mbps
};

class SdnOf13SwitchManager : public Object {
  public:
    static TypeId GetTypeId();
    SdnOf13SwitchManager();
    ~SdnOf13SwitchManager() override = default;

    /** Bind to BuiltTopology's OFSwitch13Devices and wiredCsma edges for passive accounting. */
    void Initialize(const BuiltTopology& topo);

    // --- Proposition 4 & Algorithm 1 Prefix Compilers (1-to-1 with matlab/sdn_tree_and_tcam.m) ---
    /**
     * Compile [alignedBase .. alignedBase + kappa - 1] into popcount(kappa) MSB CIDR prefixes.
     * Asserts alignedBase % (1 << ceil(log2(max(2, lMax)))) == 0 and (val & ~mask) == 0.
     */
    static std::vector<PrefixRuleSpec> CompileAlignedWBitPrefixes(uint32_t alignedBase,
                                                                  uint16_t kappa,
                                                                  uint16_t lMax,
                                                                  uint8_t widthBits = 32);

    /** Proposition 4(1) minimal dyadic prefix partition of arbitrary [aVal, bVal]. */
    static std::vector<PrefixRuleSpec> CompileUnalignedDyadicCover(uint32_t aVal,
                                                                   uint32_t bVal,
                                                                   uint8_t widthBits = 32);

    // --- BOFUSS Dpctl Command Builders ---
    static std::vector<std::string> BuildSwitchInitCommands();
    static std::string BuildDeleteFlowRulesCmd(uint8_t typeTag, uint16_t flowId);
    static std::string BuildBaseMulticastRuleCmd(uint16_t flowId,
                                                 Ipv4Address mcastSrcGroup,
                                                 const std::vector<uint32_t>& transitPorts,
                                                 const std::vector<uint32_t>& apPorts);
    static std::vector<std::string> BuildLayerThresholdRulesCmds(
        uint16_t flowId,
        Ipv4Address mcastFecGroup,
        uint16_t lMax,
        uint32_t alignedBase,
        uint8_t widthBits,
        RuleCompressionMode compMode,
        const std::map<uint32_t, uint16_t>& transitPortReqs, // portNo -> k_max(child)
        const std::map<uint32_t, uint16_t>& apPortReqs,      // portNo -> k_{i,j}
        bool egressRewrite,
        Ipv4Address canonicalSrcIp);

    // --- Passive Instrumentation Samplers ---
    std::vector<SwitchTcamSnapshot> SampleTcamOccupancy() const;
    std::vector<WiredLinkRateSnapshot> SampleWiredLinkRates();

  private:
    std::vector<Ptr<OFSwitch13Device>> m_switches;
    std::vector<WiredEdgeRecord>       m_edges;
    std::vector<uint64_t>              m_edgeTxBytesTotal;
    std::vector<uint64_t>              m_prevEdgeTxBytes;
    Time                               m_lastRateSampleTime = Seconds(0);
};

} // namespace sdnfec
} // namespace ns3

#endif // SDN_OF13_SWITCH_MANAGER_H
```

---

## 3. Exact Switch Initialisation & Byte-Counter Wiring (`sdn-of13-switch-manager.cc`)

1. **`BuildSwitchInitCommands()` (Executed in `HandshakeSuccessful` on Every Switch $v \in \mathcal{V}$):**
   - `"set-config miss=128"`
   - `"flow-mod cmd=add,table=0,prio=65000,cookie=0x0100000000000010 eth_type=0x88cc apply:output=ctrl:128"` (LLDP discovery punt)
   - `"flow-mod cmd=add,table=0,prio=60000,cookie=0x0100000000000020 eth_type=0x0800,ip_proto=2 apply:output=ctrl:128"` (IGMPv2 snooping punt)
   - `"flow-mod cmd=add,table=0,prio=55000,cookie=0x0100000000000030 eth_type=0x0806 apply:output=ctrl:128"` (ARP resolution punt — controller handles flood-free over spanning tree / learned table so mesh loops in T2 NEVER cause ARP broadcast storms!)
   - `"flow-mod cmd=add,table=0,prio=10,cookie=0x0100000000000040 eth_type=0x0800,ip_dst=224.0.0.0/4"` (**Static Switch-Wide Multicast Drop** — drops all unsubscribed multicast groups and all pruned repair layers $n > \kappa_D$ in hardware with **zero `PacketIn` traffic**!)
   - `"flow-mod cmd=add,table=0,prio=0,cookie=0x0100000000000050 apply:output=ctrl:128"` (Unicast table-miss punt for L2/L3 unicast learning).
2. **Wired Inter-Switch Byte Accounting (`Initialize`):**
   - Attach a `MacTx` trace callback (`devOnU->TraceConnectWithoutContext("MacTx", ...)`) on every `WiredEdgeRecord.devOnU` incrementing `m_edgeTxBytesTotal[edgeIdx] += pkt->GetSize()`.
   - `SampleWiredLinkRates()` computes `(curBytes - prevBytes) * 8.0 / ((now - m_lastRateSampleTime).GetSeconds() * 1e6)` in Mbps, matching `R_{wired,e}(t)` in Eq. (23)–(25) identically!

