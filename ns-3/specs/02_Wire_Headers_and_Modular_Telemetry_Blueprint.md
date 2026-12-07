# Blueprint 02 — Wire-Format Protocol Headers & Modular Telemetry (`wire-headers.{h,cc}`)
**Owning Work Package:** `WP-1`  
**Files:** `ns-3.40/contrib/sdn-multicast-fec/model/wire-headers.h`, `model/wire-headers.cc`  
**Mathematical Reference:** Section II-A (`S_{hdr,src,i}, S_{hdr,fec,i}`), Section III-B (`Eq. 14–15`, modular feedback schema `S_{fb,u}(t)` & fragmentation `N_{frag,fb,u}(t)`), and Section IV (LLDP & IGMP discovery) of `journal1_mathematical_model.tex`.

---

## 1. Exact Wire Headers Overview

All four wire headers inherit from `ns3::Header`, register via `NS_OBJECT_ENSURE_REGISTERED`, and serialise fields strictly in **network byte order (`WriteHtonU16`, `WriteHtonU32`, `WriteHtonU64`)** with zero struct-padding reliance.

---

## 2. Header 1: `AlFecPayloadHeader` (RFC 6681 / RFC 6330 Aligned)

Supports two runtime-configurable wire sizes via `SetCompactMode(bool)` so `S_{hdr,src,i}` and `S_{hdr,fec,i}` can be parameterised (4-byte minimal RFC 6330 FEC Payload ID, 8-byte standard mode, or 16-byte extended timestamp+CRC mode):

### 2.1 Exact Byte Layout
- **Mode A — 4-Byte Minimal Mode (`hdrBits == 32`, matching MATLAB default `S_hdr = 32` bits):**
  - `Byte 0` (`uint8_t`): `[Bit 7: isRepair (0=src,1=fec)] [Bits 6..0: flowId (1..127)]`
  - `Bytes 1..2` (`uint16_t`): `blockId` (wrapping modulo 65536)
  - `Byte 3` (`uint8_t`): `pktIdxInBlock` (`0 .. K_pkt-1` if source; `0 .. R_max-1` repair index if repair)
- **Mode B — 16-Byte Extended Self-Describing Mode (`hdrBits == 128`, for variable-ADU & latency/CRC verification):**
  - `Byte 0` (`uint8_t`): `flags` (`Bit 0: isRepair`, `Bit 1: hasExtendedFields = 1`)
  - `Byte 1` (`uint8_t`): `flowId`
  - `Bytes 2..5` (`uint32_t`): `blockId` ($w$)
  - `Bytes 6..7` (`uint16_t`): `esi` (Encoding Symbol ID of first symbol in packet)
  - `Byte 8` (`uint8_t`): `gSymbols` ($G_{\text{src},i}$ or $G_{\text{fec},i}$)
  - `Byte 9` (`uint8_t`): `kPkt` ($K_{\text{pkt},i}$)
  - `Bytes 10..11` (`uint16_t`): `validAduBytes` (RFC 6681 actual unpadded ADU byte count in this packet)
  - `Bytes 12..15` (`uint32_t`): `blockCrc32` (CRC-32 of original source block $w$ for bit-exact recovery check)
*(Note: Bit 7 of Byte 0 or packet length disambiguates Mode A vs Mode B cleanly; provide explicit `SetHeaderSizeBits(uint32_t bits)` supporting `32` or `128`, plus optional padding bytes if a user requests any arbitrary multiple of 8 bits `>= 32`!)*

---

## 3. Header 2: `UeTelemetryReportHeader` (Exact Implementation of Eq. 14–15)

Implements the modular feedback payload schema:
$$S_{\text{fb},u}(t) = S_{\text{fb,base}} + \sum_{f \in \mathcal{F}_{\text{node}}} \chi_{\text{fb}}^{(f)} s_{\text{node}}^{(f)} + S_{\text{fb,ext},u}(t) + |\Psi_j(u,t)| \left( S_{\text{fb,id}} + \sum_{g \in \mathcal{F}_{\text{flow}}} \chi_{\text{fb}}^{(g)} s_{\text{flow}}^{(g)} \right)$$

### 3.1 Exact Byte Layout
1. **Base Header ($S_{\text{fb,base}} = 96\text{ bits} = 12\text{ bytes}$, matching MATLAB `compact_udp.S_fb_base = 96`):**
   - `Byte 0` (`uint8_t`): `versionAndFrag` (`[Bits 7..4: version=1] [Bits 3..0: fragIdx (0..15)]`)
   - `Byte 1` (`uint8_t`): `totalFragsAndCount` (`[Bits 7..4: numFrags (1..15)] [Bits 3..0: numFlowRecords]`)
   - `Bytes 2..3` (`uint16_t`): `ueId`
   - `Bytes 4..5` (`uint16_t`): `assocApId` (resolved from associated AP BSSID low 16 bits / AP ID)
   - `Bytes 6..7` (`uint16_t`): `reportSeq`
   - `Byte 8` (`uint8_t`): `nodeModuleMask` (`NodeTelemetryFlags`: `SNR=0x01`, `RSSI=0x02`, `QUEUE=0x04`, `VELOCITY=0x08`)
   - `Byte 9` (`uint8_t`): `flowModuleMask` (`FlowTelemetryFlags`: `PRE_FEC=0x01`, `POST_FEC=0x02`, `WIN_RANGE=0x04`, `BURST_STAT=0x08`)
   - `Bytes 10..11` (`uint16_t`): `extPayloadBytes` ($S_{\text{fb,ext},u}/8$)
2. **Optional Node-Level Modules (Present on Fragment 0 iff bit set in `nodeModuleMask`):**
   - `SNR` (`0x01`, `16 bits`): `int16_t snrDbTimes100` (e.g., `2450` = `24.50 dB`)
   - `RSSI` (`0x02`, `16 bits`): `int16_t rssiDbmTimes100` (e.g., `-6120` = `-61.20 dBm`)
   - `QUEUE` (`0x04`, `16 bits`): `uint16_t queuePkts`
   - `VELOCITY` (`0x08`, `32 bits`): `uint16_t speedCmPerSec`, `int16_t headingDeg`
3. **Optional Extension Bytes (`extPayloadBytes` bytes on Fragment 0):**
   - Raw configurable vector `std::vector<uint8_t> extBytes` (allows testing large schemas like `2200 bits = 275 B`!).
4. **Repeated Per-Flow Records (`numFlowRecords` entries):**
   - `flowId` ($S_{\text{fb,id}} = 16\text{ bits} = 2\text{ bytes}$: `uint16_t`)
   - If `PRE_FEC` (`0x01`, `16 bits`): `uint16_t preFecLossPermille` (`0..10000` = `0.00%..100.00%`) — *or when `WIN_RANGE` is also enabled, exact `erasedPkts` & `expectedPkts`!*
   - If `POST_FEC` (`0x02`, `16 bits`): `uint8_t failedBlocks`, `uint8_t observedBlocks` (exact fraction $\hat{e}_{u,i} = \text{failedBlocks}/\max(1,\text{observedBlocks})$!)
   - If `WIN_RANGE` (`0x04`, `32 bits`): `uint16_t totalObsSystematicPkts`, `uint16_t totalErasedSystematicPkts` (gives exact integer $(E_{\text{obs}}, N_{\text{obs}})$ for Beta-Binomial cold-start Eq. 10!)
   - If `BURST_STAT` (`0x08`, `32 bits`): `uint16_t maxBurstRun`, `uint16_t meanBurstRunTimes100`

*(Exact Bit-Width Check: Base `96 b` + `SNR` (`16 b`) + 1 flow (`16 b` ID + `16 b` PRE + `16 b` POST) = **`160 bits` (`20 bytes`)**, matching MATLAB `compact_udp` (`160 b`) and Table II Archetype 1 to the single bit! With `SNR+RSSI` (`32 b`) + 4 flows (`4 * 48 = 192 b`) + Base (`96 b`) = **`320 bits` (`40 bytes`)**, matching MATLAB `consolidated` (`320 b`) to the single bit!)*

### 3.2 Automatic MTU Fragmentation Helper (`UeTelemetryFragmenter`)
Provide static helper methods in `wire-headers.{h,cc}`:
- `static std::vector<Ptr<Packet>> BuildFragmentedPackets(const UeFullReportData& data, const FeedbackSchemaConfig& schema);`
  - Splits `flowRecords` and `extBytes` across `N_frag = ceil(totalBits / (schema.mtuPayloadBytes * 8))` packets, setting `fragIdx` (`0 .. N_frag-1`) and `numFrags = N_frag` on each `UeTelemetryReportHeader`.

---

## 4. Header 3: `Igmpv2Header` (Real Wire-Level RFC 2236 IP-Protocol-2 Signalling)

Because stock NS-3 `UdpSocket::MulticastJoinGroup` updates only local socket filters without transmitting wire IGMP frames, UEs emit real 8-byte RFC 2236 IGMPv2 packets over `Ipv4RawSocket` (`protocol = 2`):
- `Byte 0` (`uint8_t`): `type` (`0x16` = V2 Membership Report / Join, `0x17` = Leave Group, `0x11` = Membership Query)
- `Byte 1` (`uint8_t`): `maxRespTime` (`0` for reports)
- `Bytes 2..3` (`uint16_t`): `checksum` (standard RFC 1071 16-bit one's-complement checksum over the 8-byte IGMP message)
- `Bytes 4..7` (`uint32_t`): `groupAddress` (IPv4 multicast group in network byte order, e.g., `239.192.i.1`)

---

## 5. Header 4: `LldpDiscoveryHeader` (`EtherType 0x88CC` Live Topology Probe)

 Compact TLV-compliant 22-byte LLDP payload encapsulated inside Ethernet frames with `EtherType = 0x88CC`:
- `Bytes 0..1` (`uint16_t`): `Chassis TLV header (type=1, len=8)` + `Bytes 2..9` (`uint64_t`): `chassisDpId`
- `Bytes 10..11` (`uint16_t`): `Port TLV header (type=2, len=4)` + `Bytes 12..15` (`uint32_t`): `outPortNo`
- `Bytes 16..19` (`uint32_t`): `txTimeMicros` (for link delay measurement)
- `Bytes 20..21` (`uint16_t`): `End-of-LLDPDU TLV (0x0000)`

---

## 6. Exact Class Signatures (`wire-headers.h`)

Ensure all getters/setters, `GetTypeId()`, `GetInstanceTypeId()`, `GetSerializedSize()`, `Serialize(Buffer::Iterator)`, `Deserialize(Buffer::Iterator)`, and `Print(std::ostream&)` are implemented cleanly with zero memory leaks and bounds checks on `Deserialize`.

