# Blueprint 03 — Pluggable RFC 6330 Symbol-Accurate Codec, Ubiquitous UDP Workload & Layer Labeller
**Owning Work Package:** `WP-1`  
**Files:** `model/fec-block-codec.{h,cc}`, `model/fec-tx-and-labeller.{h,cc}`  
**Mathematical Reference:** Section II-A (`Eq. 4–8`, decoupled $(G_{\text{src},i}, G_{\text{fec},i})$, RFC 6681 virtual padding/shortening, failure kernel $P_{\text{fail},i}^{\text{FEC}}(\delta_{\text{sym}})$) and Section III-A (`Eq. 13`, $\Lambda_{i,n} = \Lambda_{\text{base},i} + (n - 1)$) of `journal1_mathematical_model.tex`.

---

## 1. Part A: Lean Pluggable RFC 6330 Symbol-Accurate Block Codec (`fec-block-codec.{h,cc}`)

### 1.1 Rationale & Future-Proof Seam for Task 7+ Physical Pi Testbed
Per explicit architectural decision:
- In NS-3 (Tasks 4–6), every UDP datagram carries the **exact physical byte length** ($S_{\text{src},i}/8$ or $S_{\text{fec},i}/8$ bytes) and the **exact byte-serialised `AlFecPayloadHeader`** (`flowId`, `blockId`, `isRepair`, `esi`, `gSymbols`, `kPkt`, `validAduBytes`) over real sockets, OpenFlow 1.3 switches, L2-bridged Wi-Fi APs, and `MultiModelSpectrumChannel`.
- Rather than wasting CPU cycles and worker tokens implementing 4,000 lines of $\text{GF}(2^8)$/HDPC/LT matrix inactivation decoding inside NS-3, block encoding/decoding sits behind a clean 2-method interface `IFecBlockCodec`, instantiated in NS-3 by `Rfc6330KernelBlockCodec`:
  1. Deduplicates received packet Encoding Symbol IDs (`esi`) within block $w$ to compute exact distinct received symbol count $M_{\text{sym}} = G_{\text{src},i} M_{\text{src}} + G_{\text{fec},i} M_{\text{fec}}$ and symbol overhead $\delta_{\text{sym}} = M_{\text{sym}} - K_i$ ($K_i = G_{\text{src},i} K_{\text{pkt},i}$).
  2. Evaluates the hardened Eq. (6) failure probability:
     $$P_{\text{fail},i}^{\text{FEC}}(\delta_{\text{sym}}) = \begin{cases} 1, & \delta_{\text{sym}} < 0, \\ 0, & \delta_{\text{sym}} \ge 0 \text{ and } (\text{mode} = \text{MDS} \text{ or } \beta_{\text{fec},i} = \infty), \\ \min\bigl(1,\; \kappa_{\text{fec},i}\, 10^{-\beta_{\text{fec},i}(\delta_{\text{sym}} + 1)}\bigr), & \delta_{\text{sym}} \ge 0. \end{cases}$$
- Later in **Task 7+ (Physical Raspberry Pi SDN Testbed)**, a C library adapter (`NanorqBlockCodec` / `LibRaptorQBlockCodec`) implements `IFecBlockCodec` with zero changes to `FecTx`, `FecRx`, or `WireHeaders`!

### 1.2 Exact Class Declarations (`fec-block-codec.h`)
```cpp
#ifndef FEC_BLOCK_CODEC_H
#define FEC_BLOCK_CODEC_H

#include "fec-common-types.h"
#include <ns3/packet.h>
#include <ns3/random-variable-stream.h>
#include <set>

namespace ns3 {
namespace sdnfec {

class IFecBlockCodec : public SimpleRefCount<IFecBlockCodec> {
  public:
    virtual ~IFecBlockCodec() = default;

    /** Build dummy/application payload Packet of exact byte size `payloadBytes` (excluding header). */
    virtual Ptr<Packet> CreatePayloadPacket(uint32_t payloadBytes) const = 0;

    /** Evaluate whether block `blockId` with `distinctRxSymbols` out of `kSymRequired` succeeds. */
    virtual bool EvaluateBlockRecovery(uint32_t distinctRxSymbols,
                                       uint32_t kSymRequired,
                                       const FlowConfig& flowCfg,
                                       Ptr<UniformRandomVariable> rng) const = 0;
};

class Rfc6330KernelBlockCodec : public IFecBlockCodec {
  public:
    explicit Rfc6330KernelBlockCodec(FecCodecMode mode = FecCodecMode::RFC6330_SYMBOL_ACCURATE_KERNEL);
    ~Rfc6330KernelBlockCodec() override = default;

    static double ComputeFailureProbability(int32_t deltaSym,
                                            double kappaFec,
                                            double betaFec,
                                            FecCodecMode mode = FecCodecMode::RFC6330_SYMBOL_ACCURATE_KERNEL);

    Ptr<Packet> CreatePayloadPacket(uint32_t payloadBytes) const override;

    bool EvaluateBlockRecovery(uint32_t distinctRxSymbols,
                               uint32_t kSymRequired,
                               const FlowConfig& flowCfg,
                               Ptr<UniformRandomVariable> rng) const override;

  private:
    FecCodecMode m_mode;
};

} // namespace sdnfec
} // namespace ns3

#endif // FEC_BLOCK_CODEC_H
```
*(Implementation note for `CreatePayloadPacket(uint32_t payloadBytes)`: simply call `Create<Packet>(payloadBytes)`! NS-3's zero-filled virtual payload buffer occupies 0 heap allocation overhead while carrying the **exact** wire byte length `payloadBytes + header.GetSerializedSize()` across every Ethernet/IP/UDP/802.11 layer!)*

---

## 2. Part B: Ubiquitous UDP Workload Generator & Cumulative Layer Labeller (`fec-tx-and-labeller.{h,cc}`)

### 2.1 Archetype Preset Factory
Provide `FlowConfig MakeArchetypeFlowConfig(uint8_t archetypeIdx1To4, uint16_t flowId)` returning the exact 4 ubiquitous multicast UDP workload configurations from Table II of `journal1_mathematical_model.tex` and `matlab/default_system_config.m`:
- `1`: Industrial Digital-Twin / State Sync (`T_w=0.050`, `K_pkt=20`, `G_src=2`, `G_fec=4`, `S_sym=1024`, `hdr=32`, `eps_blk=1e-4`, `gamma=0.98`)
- `2`: Edge AI Model / Firmware Carousel (`T_w=0.500`, `K_pkt=100`, `G_src=8`, `G_fec=8`, `S_sym=1408`, `hdr=32`, `eps_blk=1e-4`, `gamma=0.95`)
- `3`: Vehicular / Robotics Map-Tile Feed (`T_w=0.100`, `K_pkt=25`, `G_src=5`, `G_fec=5`, `S_sym=1600`, `hdr=32`, `eps_blk=1e-3`, `gamma=0.90`)
- `4`: Real-Time Packetised Media over UDP (`T_w=0.200`, `K_pkt=35`, `G_src=7`, `G_fec=7`, `S_sym=1504`, `hdr=32`, `eps_blk=1e-3`, `gamma=0.95`)

### 2.2 Exact Class Declarations (`fec-tx-and-labeller.h`)
```cpp
#ifndef FEC_TX_AND_LABELLER_H
#define FEC_TX_AND_LABELLER_H

#include "fec-block-codec.h"
#include "fec-common-types.h"
#include "wire-headers.h"
#include <ns3/application.h>
#include <ns3/csma-net-device.h>
#include <ns3/socket.h>

namespace ns3 {
namespace sdnfec {

FlowConfig MakeArchetypeFlowConfig(uint8_t archetypeIdx1To4, uint16_t flowId = 1);

/** Map 0-based repair packet index `repIdx` in [0..R_max-1] to 1-based layer n in [1..L_max]. */
uint16_t MapRepairPacketToLayer(uint16_t repIdx, const std::vector<uint16_t>& layerSizes);

/** Convert IPv4 multicast address (224.0.0.0/4) to RFC 1112 Ethernet MAC 01:00:5E:xx:xx:xx. */
Mac48Address MakeMulticastEthernetMac(Ipv4Address mcastGroup);

class UbiquitousUdpFecSenderApp : public Application {
  public:
    static TypeId GetTypeId();
    UbiquitousUdpFecSenderApp();
    ~UbiquitousUdpFecSenderApp() override;

    void Configure(const FlowConfig& flowCfg,
                   Ptr<NetDevice> egressDev,
                   Ipv4Address canonicalSrcIp,
                   uint8_t maskWidthBits = 32,
                   bool sendToVnfFirst = false,
                   Ipv4Address vnfIp = Ipv4Address("10.1.0.40"),
                   bool safecPerLayerGroups = false,
                   uint16_t staticCapOverride = 0xFFFF, // Set to r_static in T3 Non-SDN baseline!
                   double intraBlockPacingFrac = 1.0);  // 1.0 = paced over T_w; <1.0 = bursty

    uint64_t GetEmittedBlocks() const { return m_blockCounter; }
    uint64_t GetEmittedSourcePkts() const { return m_txSrcPkts; }
    uint64_t GetEmittedRepairPkts() const { return m_txFecPkts; }

    /** Dynamic global repair cap setter used by NonSdnSenderFecAdapter in Non-SDN Benchmark N2. */
    void SetDynamicRepairCap(uint16_t maxRepairPkts) {
        m_maxRepairEmit = std::min(maxRepairPkts, m_flow.rMax);
    }
    uint16_t GetDynamicRepairCap() const { return m_maxRepairEmit; }

  protected:
    void StartApplication() override;
    void StopApplication() override;

  private:
    void StartNextBlock();
    void TransmitSingleDatagram(uint32_t blockId, bool isRepair, uint16_t pktIdxInBlock,
                                uint16_t layerIdx1Based);
    void SendRawStampedMulticastUdp(Ptr<Packet> appPayloadWithFecHdr,
                                    Ipv4Address srcIp,
                                    Ipv4Address dstMcastIp,
                                    uint16_t srcPort,
                                    uint16_t dstPort);

    FlowConfig         m_flow;
    Ptr<IFecBlockCodec> m_codec;
    Ptr<NetDevice>     m_egressDev;
    Ipv4Address        m_canonicalSrcIp;
    uint8_t            m_maskWidthBits = 32;
    bool               m_sendToVnf     = false;
    Ipv4Address        m_vnfIp;
    bool               m_safecMode     = false;
    uint16_t           m_maxRepairEmit = 64; // R_max in SDN modes; r_static in Non-SDN mode!
    double             m_pacingFrac    = 1.0;

    Ptr<Socket>        m_stdUdpSocket; // Used for T_{i,0} and VNF/SAFEC forwarding
    EventId            m_blockTimer;
    std::vector<EventId> m_pktTimers;
    uint32_t           m_blockCounter  = 0;
    uint64_t           m_txSrcPkts     = 0;
    uint64_t           m_txFecPkts     = 0;
};

/**
 * Optional 2-Port In-Network Layer-Labelling VNF Application (installed on `vnfNode`).
 * Receives raw un-stamped UDP packets on Port 0 (`10.1.0.40`), reads `AlFecPayloadHeader`,
 * stamps `ip_src = alignedBase + (n - 1)` (W=32) or `udp_src` (W=16), and emits out Port 1
 * into the ingress OpenFlow 1.3 switch `v_src`.
 */
class LayerLabellerVnfApp : public Application {
  public:
    static TypeId GetTypeId();
    LayerLabellerVnfApp() = default;
    ~LayerLabellerVnfApp() override = default;

    void Configure(const std::vector<FlowConfig>& flows,
                   Ptr<NetDevice> egressToSwitchDev,
                   const std::map<uint16_t, Ipv4Address>& canonicalSrcIps,
                   uint8_t maskWidthBits = 32);

  protected:
    void StartApplication() override;
    void StopApplication() override;

  private:
    void HandleIngressUdp(Ptr<Socket> sock);

    std::map<uint16_t, FlowConfig>  m_flows;
    std::map<uint16_t, Ipv4Address> m_canonIps;
    Ptr<NetDevice>                  m_egressDev;
    uint8_t                         m_maskWidthBits = 32;
    std::vector<Ptr<Socket>>        m_rxSockets;
};

} // namespace sdnfec
} // namespace ns3

#endif // FEC_TX_AND_LABELLER_H
```

---

## 3. Critical Wire-Length & Checksum Details (`SendRawStampedMulticastUdp`)

1. **Exact Payload Sizing (`Eq. 4a–4b`):**
   - Systematic packet: `payloadBytes = (flow.gSrc * flow.symbolSizeBits) / 8` (or shorter unpadded ADU length on the last packet of a block if `flow.variableAduMode == true`, recording `validAduBytes` in `AlFecPayloadHeader`). Total UDP payload = `payloadBytes + (flow.hdrSrcBits / 8)` = $S_{\text{src},i}/8$ bytes!
   - Repair packet: `payloadBytes = (flow.gFec * flow.symbolSizeBits) / 8`. Total UDP payload = `payloadBytes + (flow.hdrFecBits / 8)` = $S_{\text{fec},i}/8$ bytes!
2. **Exact Raw Ethernet/IPv4/UDP Framing for $W = 32$ Virtual Source Stamping:**
   - Build `UdpHeader`: `SetSourcePort(srcPort)`, `SetDestinationPort(dstPort)`. If `Node::ChecksumEnabled()` is active, call `udpHdr.InitializeChecksum(srcIp, dstMcastIp, 17)` before `pkt->AddHeader(udpHdr)`.
   - Build `Ipv4Header`: `SetSource(srcIp)`, `SetDestination(dstMcastIp)`, `SetProtocol(17)`, `SetTtl(64)`, `SetPayloadSize(pkt->GetSize())`, `EnableChecksum()`, then `pkt->AddHeader(ipHdr)`.
   - Compute `Mac48Address dstMac = MakeMulticastEthernetMac(dstMcastIp)` (`01:00:5E` + `(ip & 0x007FFFFF)`).
   - Transmit via `m_egressDev->Send(pkt, dstMac, 0x0800)`. This produces an authentic IEEE 802.3 + IPv4 + UDP multicast frame on the CSMA link into `OFSwitch13Device`.
