# Task 4B — Shared NS-3 Module Layout, C++ Interface Contract & Worker Orchestration Plan
**Project:** Journal 1 (Q1 IEEE) — Adaptive AL-FEC for Ubiquitous Multicast UDP Over Wired-SDN and Unmodified Non-SDN IEEE 802.11 Access Points  
**Document Path:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/specs/00B_Module_Layout_and_Worker_Orchestration_Contract.md`  
**Role:** Master integration contract shared by all Task 4B blueprints (`01`–`11`) so parallel worker subagents write 100% compatible C++20 code on the first pass while all testing and validation remain exclusively with the Lead High-Capability Agent ("High Carbon").

---

## 1. Pinned Upstream Software Versions & Reproducible Bootstrap Recipe

To eliminate API drift across NS-3 and `ofswitch13` releases, the workspace builds inside `/home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/ns-3.40/`:
- **NS-3 Release:** `ns-3.40` (`https://gitlab.com/nsnam/ns-3-dev.git`, tag `ns-3.40`) — officially supported CMake + C++20 release for `ofswitch13 5.2.3` on Ubuntu 24.04 (`g++ 13.3.0`, `cmake 3.28.3`, `ninja`, `libboost 1.83`).
- **OpenFlow 1.3 Module:** `ofswitch13` tag `5.2.3` (`https://github.com/ljerezchaves/ofswitch13.git` cloned into `ns-3.40/contrib/ofswitch13`).
- **BOFUSS Switch Library:** Automatically fetched and built by `ofswitch13/CMakeLists.txt` (`https://github.com/ljerezchaves/ofsoftswitch13.git`, commit `1b6106e3e3814c50b323e43b6bb2dec5ab13ffe7`, pre-generated `./configure`).
- **Required NS-3 & Ubuntu 24.04 Patches (Applied & Verified During `WP-0` Bootstrap):**
  1. `patch -p1 < contrib/ofswitch13/utils/ofswitch13-3_40.patch` (adds raw OpenFlow receive hooks on `CsmaNetDevice` and `VirtualNetDevice`).
  2. `patch -p1 < contrib/ofswitch13/utils/csma-full-duplex-3_40.patch` (enables true full-duplex switched Ethernet via `Config::SetDefault("ns3::CsmaChannel::FullDuplex", BooleanValue(true))` on 2-device `CsmaChannel` links so inter-switch and switch-to-AP wired links never suffer half-duplex CSMA/CD collisions).
  3. Ubuntu 24.04 (`glibc >= 2.38`) `strlcpy` C/C++ guard: `check_symbol_exists(strlcpy "string.h" SYSTEM_HAS_STRLCPY)` $\implies$ `add_definitions(-DHAVE_STRLCPY=1)` applied in `contrib/ofswitch13/CMakeLists.txt`, `contrib/sdn-multicast-fec/CMakeLists.txt`, and `build/include/bofuss/util.h`.

```bash
# Exact Bootstrap Sequence (Executed at Start of Task 5 Before Worker Coding)
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3
git clone --branch ns-3.40 --depth 1 https://gitlab.com/nsnam/ns-3-dev.git ns-3.40
cd ns-3.40/contrib
git clone --branch 5.2.3 --depth 1 https://github.com/ljerezchaves/ofswitch13.git ofswitch13
cd ..
patch -p1 < contrib/ofswitch13/utils/ofswitch13-3_40.patch
# Apply csma-full-duplex patch if present in contrib/ofswitch13/utils/
./ns3 configure --enable-tests --enable-examples
./ns3 build -j20
```

---

## 2. Exact Contrib Module File Tree (`ns-3.40/contrib/sdn-multicast-fec/`)

Every file has **one single owning component** (zero shared-file edit collisions across parallel worker subagents):

```text
ns-3.40/contrib/sdn-multicast-fec/
├── CMakeLists.txt                                # Module build manifest (WP-0)
├── model/
│   ├── fec-common-types.h                        # Shared enums, config structs & constants (WP-0)
│   ├── wire-headers.h                            # Component 2 (WP-1)
│   ├── wire-headers.cc                           # Component 2 (WP-1)
│   ├── fec-block-codec.h                         # Component 3a: IFecBlockCodec + RFC 6330 kernel (WP-1)
│   ├── fec-block-codec.cc                        # Component 3a (WP-1)
│   ├── fec-tx-and-labeller.h                     # Component 3b (WP-1)
│   ├── fec-tx-and-labeller.cc                    # Component 3b (WP-1)
│   ├── sdn-of13-switch-manager.h                 # Component 4 (WP-2)
│   ├── sdn-of13-switch-manager.cc                # Component 4 (WP-2)
│   ├── sdn-fec-controller.h                      # Component 5 (WP-2)
│   ├── sdn-fec-controller.cc                     # Component 5 (WP-2)
│   ├── nonsdn-wifi-ap-helper.h                   # Component 6 (WP-3)
│   ├── nonsdn-wifi-ap-helper.cc                  # Component 6 (WP-3)
│   ├── nonsdn-l2-switch-and-baselines.h          # Component 11: True Non-SDN L2/IGMP & N1-N3 (WP-3)
│   ├── nonsdn-l2-switch-and-baselines.cc         # Component 11 (WP-3)
│   ├── spectrum-rf-noise-source.h                # Component 8 (WP-3)
│   ├── spectrum-rf-noise-source.cc               # Component 8 (WP-3)
│   ├── topology-builder.h                        # Component 1 (WP-3)
│   ├── topology-builder.cc                       # Component 1 (WP-3)
│   ├── ue-fec-rx-and-mobility.h                  # Component 7 (WP-4)
│   ├── ue-fec-rx-and-mobility.cc                 # Component 7 (WP-4)
│   ├── telemetry-and-metrics.h                   # Component 9 (WP-4)
│   └── telemetry-and-metrics.cc                  # Component 9 (WP-4)
├── examples/
│   ├── CMakeLists.txt                            # Example targets manifest (WP-5)
│   └── run-journal1-experiment.cc                # Component 10 CLI driver for Exp 1..5 (WP-5)
└── test/
    └── sdn-multicast-fec-test-suite.cc           # Component 10 V1..V5 Validation (LEAD AGENT ONLY!)
```

### 2.1 `contrib/sdn-multicast-fec/CMakeLists.txt`
```cmake
build_lib(
  LIBNAME sdn-multicast-fec
  SOURCE_FILES
    model/wire-headers.cc
    model/fec-block-codec.cc
    model/fec-tx-and-labeller.cc
    model/sdn-of13-switch-manager.cc
    model/sdn-fec-controller.cc
    model/nonsdn-wifi-ap-helper.cc
    model/nonsdn-l2-switch-and-baselines.cc
    model/spectrum-rf-noise-source.cc
    model/topology-builder.cc
    model/ue-fec-rx-and-mobility.cc
    model/telemetry-and-metrics.cc
  HEADER_FILES
    model/fec-common-types.h
    model/wire-headers.h
    model/fec-block-codec.h
    model/fec-tx-and-labeller.h
    model/sdn-of13-switch-manager.h
    model/sdn-fec-controller.h
    model/nonsdn-wifi-ap-helper.h
    model/nonsdn-l2-switch-and-baselines.h
    model/spectrum-rf-noise-source.h
    model/topology-builder.h
    model/ue-fec-rx-and-mobility.h
    model/telemetry-and-metrics.h
  LIBRARIES_TO_LINK
    ${libcore}
    ${libnetwork}
    ${libinternet}
    ${libcsma}
    ${libbridge}
    ${libwifi}
    ${libspectrum}
    ${libpropagation}
    ${libmobility}
    ${libapplications}
    ${libofswitch13}
  TEST_SOURCES
    test/sdn-multicast-fec-test-suite.cc
)
```

---

## 3. Shared C++ Interface Contract (`model/fec-common-types.h`)

All components `#include "fec-common-types.h"` inside `namespace ns3::sdnfec`. **No worker subagent may rename or alter signatures in `fec-common-types.h`.**

```cpp
#ifndef FEC_COMMON_TYPES_H
#define FEC_COMMON_TYPES_H

#include <ns3/core-module.h>
#include <ns3/ipv4-address.h>
#include <ns3/mac48-address.h>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

namespace ns3 {
namespace sdnfec {

// ============================================================================
// 1. PROTOCOL & ADDRESSING CONSTANTS (ZERO COLLISION WITH OFSWITCH13 10.100.0.0/24)
// ============================================================================
constexpr uint16_t ETHERTYPE_LLDP_DISC   = 0x88CC;
constexpr uint8_t  IPPROTO_IGMP_V2       = 2;
constexpr uint16_t DEFAULT_SRC_UDP_PORT  = 5000;  // P_{dst,i,0} base (+ 2*(i-1))
constexpr uint16_t DEFAULT_FEC_UDP_PORT  = 5001;  // P_{dst,i,fec} base (+ 2*(i-1))
constexpr uint16_t DEFAULT_TELEMETRY_PORT= 9100;  // Telemetry Server UDP/TCP port
constexpr uint16_t DEFAULT_CTRL_SYNC_PORT= 9101;  // Telemetry Server -> Controller TCP/UDP port
constexpr uint16_t DEFAULT_UNICAST_PORT  = 7000;  // Co-channel unicast competition sink port

// Canonical IPv4 helpers:
//   Data-plane host subnet: 10.1.0.0/16
//     - Head-end senders   : 10.1.0.1 .. 10.1.0.32
//     - Layer-Labeller VNF : 10.1.0.40
//     - Unicast server/STA : 10.1.0.50 .. 10.1.0.99
//     - Telemetry Server   : 10.1.0.254
//     - Wireless UEs       : 10.1.1.1 .. 10.1.250.254
//   Aligned W=32 Virtual Layer Source Block: 10.254.<i>.0 (aligned to 2^8 = 256 >= L_max)
//   Multicast Source Group M_{i,0}  : 239.192.<i>.1
//   Multicast Repair Group M_{i,fec}: 239.192.<i>.2
//   SAFEC Per-Layer Group (Baseline): 239.193.<i>.<n> (n = 1..L_max, Baseline B3 only)

inline Ipv4Address MakeFlowSourceGroup(uint16_t flowId) {
    uint32_t ip = (239U << 24) | (192U << 16) | ((uint32_t(flowId) & 0xFFU) << 8) | 1U;
    return Ipv4Address(ip);
}
inline Ipv4Address MakeFlowRepairGroup(uint16_t flowId) {
    uint32_t ip = (239U << 24) | (192U << 16) | ((uint32_t(flowId) & 0xFFU) << 8) | 2U;
    return Ipv4Address(ip);
}
inline Ipv4Address MakeSafecLayerGroup(uint16_t flowId, uint16_t layerIdx1Based) {
    uint32_t ip = (239U << 24) | (193U << 16) | ((uint32_t(flowId) & 0xFFU) << 8) |
                  (uint32_t(layerIdx1Based) & 0xFFU);
    return Ipv4Address(ip);
}
inline uint32_t MakeAlignedIpv4Base(uint16_t flowId) {
    // 10.254.<flowId>.0 -> divisible by 256 (supports L_max up to 256 with W=32)
    return (10U << 24) | (254U << 16) | ((uint32_t(flowId) & 0xFFU) << 8) | 0U;
}

// ============================================================================
// 2. ENUMERATIONS FOR POLICIES, CODECS, SCHEMAS, TOPOLOGIES & RF SCHEDULES
// ============================================================================
enum class ControlPolicyMode : uint8_t {
    POLICY_A_QUANTILE_CONFORMAL  = 0, // Proposed Wired-SDN Policy A (Eq. 16-18, kappa_conf > 0)
    POLICY_A_OPEN_LOOP_ECDF      = 1, // Proposed Wired-SDN Open-Loop special case (kappa_conf = 0)
    POLICY_B_MCKP_UTILITY_DP     = 2, // Proposed Wired-SDN Policy B (Eq. 20-21, Prop. 3 Exact MCKP DP)
    NONSDN_N1_STATIC_DUMB_L2     = 3, // True Non-SDN N1: Fixed r_static (40%), Dumb L2 STP flood (zero OpenFlow)
    NONSDN_N2_IGMP_E2E_SENDER    = 4, // True Non-SDN N2: RFC 4541 IGMPv2-snooping L2 + E2E Sender-Adaptive FEC (zero OpenFlow)
    NONSDN_N3_IGMP_SAFEC_LAYERED = 5, // True Non-SDN N3: RFC 4541 IGMPv2-snooping L2 + Receiver-Driven Per-Layer IGMP / SAFEC (zero OpenFlow)
    NONSDN_N4_IGMP_AP_M2U        = 6, // True Non-SDN N4: RFC 4541 IGMPv2-snooping L2 + In-AP Multicast-to-Unicast (IEEE 802.11aa DMS / RFC 6085, r=0)
    BASELINE_SDN_EDGE_ONLY_DROP  = 7, // SDN Ablation B2: Adaptive at AP egress port, no core tree pruning
    BASELINE_SDN_SAFEC_UNION     = 8, // SDN Ablation B3: Worst-UE union over OpenFlow switches
    BASELINE_ERED_QUEUE_FEC      = 9, // Heuristic Baseline B4a: AP queue-threshold FEC throttling
    BASELINE_WINDOW_STEP_RULE    = 10 // Heuristic Baseline B4b: Fixed +-1 layer windowed step rule
};

enum class RuleCompressionMode : uint8_t {
    ALIGNED_WBIT_CIDR   = 0, // Proposition 4(2) & Algorithm 1: popcount(kappa_d) CIDR prefixes
    UNALIGNED_DYADIC    = 1, // Proposition 4(1): disjoint interval minimal dyadic cover
    EXACT_PER_LAYER_OF10= 2  // OpenFlow 1.0 exact 1-rule-per-layer baseline (1 + k_max)
};

enum class FecCodecMode : uint8_t {
    RFC6330_SYMBOL_ACCURATE_KERNEL = 0, // Default NS-3 mode: real packet sizes & ESIs + hardened Eq. (6) kernel
    IDEAL_MDS_THRESHOLD_KERNEL     = 1  // Ideal MDS limit (\beta_{fec} -> \infty: decodes iff \delta_{sym} >= 0)
};

enum class MulticastMacMode : uint8_t {
    MODE_A_TXOP_BURST = 0, // Back-to-back SIFS burst (TXOP limit) after AIFS_mc (Eq. 27a)
    MODE_B_PER_FRAME  = 1  // Standard per-frame EDCA contention (Eq. 27b)
};

enum class RfWaveformSchedule : uint8_t {
    W0_CLEAN_NO_INTERFERENCE = 0,
    W1_CTMC_EXPONENTIAL      = 1, // Stationary 2-state CTMC Exp(1/T_on), Exp(1/T_off)
    W2_PERIODIC_SQUARE_AWG   = 2, // Deterministic repeating T_on / T_cyc (Thesis Ch. 5 AWG)
    W3_PIECEWISE_TRANSIENT   = 3  // Time-scheduled step/ramp profile {(t_k, d_int_k, T_cyc_k)}
};

enum class UeMobilityProfile : uint8_t {
    M1_STATIC_RADIAL_AND_OUTLIERS = 0,
    M2_INTRA_CELL_RANDOM_WALK     = 1,
    M3_INTER_AP_WAYPOINT_ROAMING  = 2,
    M4_MIXED_STATIONARY_ROAMING   = 3
};

enum class TopologyPreset : uint8_t {
    T1_TWO_AP_COCHANNEL_BENCHMARK = 0, // 3 OF13 switches, AP1 multicast + AP2 unicast (Ch. 56)
    T2_SEVEN_SWITCH_MULTI_AP_MESH = 1, // 7 OF13 switches (Core/Agg/Edge mesh) + 4+ APs
    T3_LEGACY_L2_STP_BASELINE     = 2  // Loop-free spanning-tree L2 bridges (non-SDN baseline)
};

// ============================================================================
// 3. FULLY PARAMETERISED CONFIGURATION STRUCTS (1-TO-1 WITH MATLAB `cfg`)
// ============================================================================
struct FlowConfig {
    uint16_t flowId            = 1;
    std::string name           = "UbiquitousMulticastUdpFlow";
    double   blockWindowSec    = 0.200; // T_{w,i} [s]
    uint16_t kPkt              = 35;    // K_{pkt,i} systematic packets/block
    uint16_t gSrc              = 7;     // G_{src,i} source symbols/packet
    uint16_t gFec              = 7;     // G_{fec,i} repair symbols/packet
    uint32_t symbolSizeBits    = 1504;  // S_{sym,i} [bits] (188 B default; arbitrary byte multiple)
    uint32_t hdrSrcBits        = 64;    // S_{hdr,src,i} [bits] (8 B AlFecPayloadHeader compact mode)
    uint32_t hdrFecBits        = 64;    // S_{hdr,fec,i} [bits]
    uint16_t rMax              = 64;    // R_{max,i} head-end repair pool
    uint16_t rStatic           = 24;    // r_{i,static} (legacy 40% baseline)
    double   epsBlk            = 1e-3;  // \epsilon_{blk,i} target post-FEC block failure SLA
    double   gammaQuantile     = 0.95;  // \gamma_i protected spatial UE quantile
    double   kappaFec          = 1.0;   // \kappa_{fec,i} kernel scale
    double   betaFec           = 2.0;   // \beta_{fec,i} kernel exponent (2.0 -> RFC 6330 RaptorQ)
    double   alpha0Beta        = 1.0;   // Beta(\alpha_0, \beta_0) cold-start prior
    double   beta0Beta         = 9.0;
    double   priorityWeight    = 25.0;  // w_{i,j} for Policy B utility
    std::vector<uint16_t> layerSizes;   // |\mathcal{B}_{i,n}|; empty -> unit layering (all 1s)
    bool     variableAduMode   = false; // True -> test RFC 6681 virtual zero-padding shortening
    uint32_t alignedIpv4Base   = 0;     // 0 -> auto MakeAlignedIpv4Base(flowId)
    uint16_t alignedPortBase   = 49152; // 0xC000 when W=16
};

// Bitmask flags for modular UE telemetry schema (Eq. 14):
namespace NodeTelemetryFlags {
    constexpr uint8_t NONE     = 0x00;
    constexpr uint8_t SNR      = 0x01; // 16 bits
    constexpr uint8_t RSSI     = 0x02; // 16 bits
    constexpr uint8_t QUEUE    = 0x04; // 16 bits
    constexpr uint8_t VELOCITY = 0x08; // 32 bits
}
namespace FlowTelemetryFlags {
    constexpr uint8_t NONE       = 0x00;
    constexpr uint8_t PRE_FEC    = 0x01; // 16 bits (erased/expected ratio or counts)
    constexpr uint8_t POST_FEC   = 0x02; // 16 bits (failed/observed block counts)
    constexpr uint8_t WIN_RANGE  = 0x04; // 32 bits (first/last block ID)
    constexpr uint8_t BURST_STAT = 0x08; // 32 bits (mean/max burst erasure run)
}

struct FeedbackSchemaConfig {
    double   periodSec         = 10.0;  // T_{fb,u} [s]
    double   sampleProb        = 1.0;   // \pi_{fb,u} \in [0, 1]
    uint8_t  nodeMask          = NodeTelemetryFlags::SNR | NodeTelemetryFlags::RSSI;
    uint8_t  flowMask          = FlowTelemetryFlags::PRE_FEC | FlowTelemetryFlags::POST_FEC;
    uint16_t extPayloadBytes   = 0;     // S_{fb,ext,u} / 8 configurable extension bytes
    uint16_t mtuPayloadBytes   = 1400;  // S_{mtu,fb} / 8 fragmentation threshold
    bool     useTcp            = false; // \chi_{tcp,fb}: false = UDP, true = TCP
};

// Aggregated UE telemetry record produced by TelemetryServerApp for SdnFecController
struct AggregatedUeRecord {
    uint32_t ueId              = 0;
    uint16_t apId              = 0;     // 1-based AP index j \in \mathcal{A}
    uint16_t flowId            = 0;     // 1-based flow index i \in \mathcal{S}
    double   preFecLossHat     = 0.0;   // \hat{l}_{u,i}(t_m) over lookback T_{win,i}
    double   postFecFailHat    = 0.0;   // \hat{e}_{u,i}(t_m) over latest epoch \Delta t
    uint32_t obsErasedPkts     = 0;     // E_{obs,u,i} for Beta-Binomial cold-start
    uint32_t obsTotalPkts      = 0;     // N_{obs,u,i}
    double   meanSnrDb         = 0.0;
    Time     lastReportTime    = Seconds(0);
};

} // namespace sdnfec
} // namespace ns3

#endif // FEC_COMMON_TYPES_H
```

---

## 4. OpenFlow 64-Bit Rule Cookie Convention (Zero Rule Collision Across Switches)

Every `OFPFlowMod` rule installed by `SdnFecController` carries a structured 64-bit `cookie` so rules for a single `(flowId)` can be updated or deleted cleanly via `cookie=...,cookie_mask=...` without touching ARP, LLDP, IGMP, unicast, or other multicast flows:

- `Bits [63..56]` (`type_tag`):
  - `0x01` = Static switch control rule (`224.0.0.0/4 -> DROP`, LLDP punt, IGMP punt, table-miss)
  - `0x02` = Learned ARP / IPv4 unicast forwarding rule
  - `0x10` = Multicast Flow-$i$ Base Systematic rule ($\mathcal{M}_{i,0}$)
  - `0x11` = Multicast Flow-$i$ Repair Layer rule ($\mathcal{M}_{i,\text{fec}}$)
- `Bits [47..32]`: `flowId` (`uint16_t`, $1 \dots S$)
- `Bits [31..16]`: `thresholdIdx` ($d \in \{1 \dots D_{v,i}\}$)
- `Bits [15..0]` : `ruleSeq` ($h \in \{1 \dots H\}$)

Thus, deleting or replacing **all** repair rules of flow $i$ on switch `dpId` uses:
`cookie = (0x11ULL << 56) | (uint64_t(flowId) << 32)`, `cookie_mask = 0xFFFFFFFF00000000ULL`.

---

## 5. Parallel Worker Subagent Work-Package Partition (For Task 5 Execution)

| Work Package | Executor | Assigned Files (Strict Exclusive Ownership) | Blueprint Specs |
| :--- | :--- | :--- | :--- |
| **WP-0 (Bootstrap)** | Lead Agent or Setup Worker | `ns-3.40` + `ofswitch13 5.2.3` bootstrap, `CMakeLists.txt`, `model/fec-common-types.h` | `00B` |
| **WP-1 (Headers, Codec & Tx)** | Worker Subagent 1 | `model/wire-headers.{h,cc}`, `model/fec-block-codec.{h,cc}`, `model/fec-tx-and-labeller.{h,cc}` | `02`, `03` |
| **WP-2 (SDN Switch & Controller)** | Worker Subagent 2 | `model/sdn-of13-switch-manager.{h,cc}`, `model/sdn-fec-controller.{h,cc}` | `04`, `05` |
| **WP-3 (Wi-Fi AP, Non-SDN L2, RF Noise & Topo)** | Worker Subagent 3 | `model/nonsdn-wifi-ap-helper.{h,cc}`, `model/nonsdn-l2-switch-and-baselines.{h,cc}`, `model/spectrum-rf-noise-source.{h,cc}`, `model/topology-builder.{h,cc}` | `01`, `06`, `08`, `11` |
| **WP-4 (UE Client, Mobility & Telemetry)** | Worker Subagent 4 | `model/ue-fec-rx-and-mobility.{h,cc}`, `model/telemetry-and-metrics.{h,cc}` | `07`, `09` |
| **WP-5 (Experiment CLI Runner)** | Worker Subagent 5 | `examples/CMakeLists.txt`, `examples/run-journal1-experiment.cc` | `10` (Part A) |
| **VALIDATION & TESTING** | **LEAD AGENT ONLY ("High Carbon")** | `test/sdn-multicast-fec-test-suite.cc`, full compilation audit, V1–V5 MATLAB cross-validation, integration debugging | `10` (Part B) |

