# Blueprint 06 — Unmodified Non-SDN IEEE 802.11 APs & Co-Channel Unicast (`nonsdn-wifi-ap-helper.{h,cc}`)
**Owning Work Package:** `WP-3`  
**Files:** `model/nonsdn-wifi-ap-helper.{h,cc}`  
**Mathematical Reference:** Section I (non-SDN AP architecture), Section V-A (`Eq. 22–23` PPDU/A-MPDU framing), Section V-B (`Eq. 27` Mode A TXOP burst vs. Mode B EDCA, `Eq. 28` beacons), and Section V-C (`Proposition 5` unicast A-MPDU goodput) of `journal1_mathematical_model.tex`.

---

## 1. Exact `ns-3.40` Wi-Fi & L2 Bridge Rules

1. **Unmodified Layer-2 Bridge Architecture (Plus Optional IEEE 802.11aa DMS / M2U Toggle for Benchmark `N4` Only):**
   - Each Non-SDN AP node $j \in \mathcal{A}$ owns **only**:
     - `Ptr<CsmaNetDevice> wiredPort` (connected to edge switch port $p_{\text{eg}}(j)$),
     - `Ptr<WifiNetDevice> wifiApDev` (`ApWifiNetDevice` on `MultiModelSpectrumChannel`),
     - **Default Groupcast Mode (`apSpec.enableMulticastToUnicast == false` — Proposed Wired-SDN & Benchmarks `N1`–`N3`):** `Ptr<BridgeNetDevice> l2Bridge` bridging `{wiredPort, wifiApDev}` via `BridgeHelper::Install(apNode, NetDeviceContainer(wiredPort, wifiApDev))`.
     - **Benchmark `N4` In-AP Multicast-to-Unicast Mode (`apSpec.enableMulticastToUnicast == true` — Commodity Enterprise AP DMS / Linux `multicast_to_unicast=1`):** `Ptr<NonSdnApM2uBridge> m2uBridge` implementing RFC 6085 / IEEE 802.11aa Directed Multicast Service at Layer 2:
       1. Snoops wire `Igmpv2Header` (`ip_proto == 2`) frames arriving from wireless STAs on `wifiApDev`, maintaining `m_groupStaMacs[groupIp]` (the `std::set<Mac48Address>` of subscribed wireless STAs on this AP) while forwarding the IGMP report unmodified out `wiredPort->SendFrom(...)` so upstream IGMP-snooping L2 switches graft/prune the AP's wired port normally.
       2. Connects to `ApWifiMac` trace source `"DeAssociated"` (`(uint16_t aid, Mac48Address staMac)`) to immediately purge `staMac` from all `m_groupStaMacs` sets upon UE handover/disconnect (matching Linux `NL80211_CMD_DEL_STATION` MDB cleanup).
       3. For every incoming wired IPv4 multicast data packet (`01:00:5E:xx:xx:xx`, `ip_proto != 2`, `grp = ipHdr.GetDestination()`), replicates the packet at Layer 2 across each subscribed `staMac` in `m_groupStaMacs[grp]` via `wifiApDev->SendFrom(pkt->Copy(), srcMac, staMac, 0x0800)`! Because `dstMac == staMac` is a unicast 802.11 Receiver Address (`Addr1`) while the inner `Ipv4Header` preserves `dstIp = 239.192.i.1` (RFC 6085), `ApWifiMac` natively applies per-STA unicast rate adaptation (`MinstrelHtWifiManager` when `apSpec.m2uUseAutoRate == true`, or fixed `apSpec.m2uUnicastMode` when `false`), QoS A-MPDU aggregation (`BE_MaxAmpduSize = 16962`), 802.11 ACK/BlockAck, and MAC ARQ retries (`MaxSlrc = MaxSsrc = 5`), while the receiving UE's `StaWifiNetDevice` + `Ipv4L3Protocol` delivers the datagram transparently to its standard multicast UDP socket!
   - **No `InternetStackHelper` or `OFSwitch13Device` is installed on multicast AP nodes** — they remain pure IEEE 802.1D Layer-2 Ethernet-to-802.11 bridges!
2. **Exact `ns-3.40` IEEE 802.11n 5 GHz Configuration:**
   - Standard: `WifiHelper::SetStandard(WIFI_STANDARD_80211n)`.
   - PHY Helper: `SpectrumWifiPhyHelper phy;` `phy.SetChannel(spectrumChannel);`
   - Channel setting string (`ns-3.40` syntax):
     `std::string chStr = "{" + std::to_string(apSpec.wifiChannelNum) + ", 20, BAND_5GHZ, 0}";`
     `phy.Set("ChannelSettings", StringValue(chStr));`
   - Error Rate Model: `phy.SetErrorRateModel("ns3::TableBasedErrorRateModel");`
   - Guard Interval & Timings: 800 ns GI (`ShortGuardEnabled = false` on `HtConfiguration`), 5 GHz OFDM automatically sets $\sigma = 9\,\mu\text{s}$ and $\tau_{\text{SIFS}} = 16\,\mu\text{s}$!
   - Rate Manager on Multicast AP:
     - When `apSpec.enableMulticastToUnicast == false` (Groupcast mode):
       ```cpp
       wifi.SetRemoteStationManager("ns3::ConstantRateWifiManager",
                                    "DataMode", StringValue("HtMcs6"),        // Unicast/feedback acks
                                    "ControlMode", StringValue("OfdmRate24Mbps"), // R_ctrl = 24 Mbps!
                                    "NonUnicastMode", StringValue(apSpec.mcDataMode)); // Fixed groupcast MCS (default "HtMcs2" = 19.5 Mbps)!
       ```
     - When `apSpec.enableMulticastToUnicast == true` (Benchmark `N4` In-AP M2U / DMS):
       - If `apSpec.m2uUseAutoRate == true`: use `"ns3::MinstrelHtWifiManager"` (so near STAs transmit at 58.5–65 Mbps `HtMcs6/7` while cell-edge/dead-zone outlier STAs step down to 6.5 Mbps `HtMcs0` with MAC retries, authentically reproducing enterprise M2U outlier airtime collapse!).
       - If `apSpec.m2uUseAutoRate == false`: use `"ns3::ConstantRateWifiManager"` with `"DataMode", StringValue(apSpec.m2uUnicastMode)` and `"ControlMode", StringValue("OfdmRate24Mbps")`.
       - Enable `"BE_MaxAmpduSize", UintegerValue(16962)` ($B = 11$) and `"MaxSlrc" / "MaxSsrc" = 5` on the AP for M2U unicast bursts.
   - Beacon configuration on `ApWifiMac`:
     `"Ssid", SsidValue(Ssid("SDN-Multicast-SSID"))` (shared SSID across APs so roaming UEs in Profile M3 can re-associate across APs!), `"BeaconInterval", TimeValue(apSpec.beaconInterval)`, `"BeaconGeneration", BooleanValue(true)`, `"QosSupported", BooleanValue(true)`.
3. **Mode A (TXOP Burst) vs. Mode B (Per-Frame EDCA) Multicast Queueing (`Eq. 27`):**
   - Retrieve `Ptr<Txop>` / `Ptr<QosTxop>` from `ApWifiMac` (`PointerValue ptr; apMac->GetAttribute("VO_Txop", ptr)` or `"BE_Txop"`):
     - **Mode A (`MODE_A_TXOP_BURST`):** Configure the multicast-serving EDCA queue with `Aifsn = 1` (or `2`), `MinCw = 3`, and `TxopLimit = MicroSeconds(apSpec.numBurstFrames * 700)` so queued multicast frames in a block transmit back-to-back separated by $\tau_{\text{SIFS}}$ inside a TXOP burst!
     - **Mode B (`MODE_B_PER_FRAME`):** Set `TxopLimit = MicroSeconds(0)` and `MinCw = 7` (`Aifsn = 2`) so every single multicast datagram contends individually via EDCA.
4. **Co-Channel Unicast Competition Link (`UnicastCompetitorSpec`):**
   - Uses `ConstantRateWifiManager` (`DataMode = ucSpec.ucDataMode`, default `"HtMcs6"` = 58.5 Mbps or `"HtMcs7"` = 65.0 Mbps; `ControlMode = "OfdmRate24Mbps"`).
   - **Exact $B$-Subframe QoS A-MPDU Cap (`B = 11` default):**
     - One MPDU with $1470\text{ B}$ UDP + $28\text{ B}$ IP/UDP + $38\text{ B}$ QoS MAC/LLC/FCS + $4\text{ B}$ delimiter = $1540\text{ B}$.
     - Set `"BE_MaxAmpduSize", UintegerValue(ucSpec.ampduSubframes * (ucSpec.udpPayloadBytes + 72))` (e.g., `11 * 1542 = 16962` bytes for $B = 11$; `0` when $B = 1$!).
   - **RTS/CTS & Retry Limits:**
     - Set `"RtsCtsThreshold", UintegerValue(ucSpec.enableRtsCts ? 100 : 65535)` on `WifiRemoteStationManager`.
     - Set `"MaxSlrc", UintegerValue(5)` and `"MaxSsrc", UintegerValue(5)` ($N_{\text{retry}} = 5 \implies 6$ total stages $r = 0 \dots 5$, matching MATLAB `cfg.wifi.N_retry = 5`!).
   - **Traffic Generator & Sink:**
     - Install `UdpClientHelper` (or `OnOffHelper` in `ns3::UdpSocketFactory` constant-bit-rate mode at `ucSpec.offeredRate = "70Mbps"`, `PacketSize = ucSpec.udpPayloadBytes`) on `unicastServerNode` (or `unicastApNode`) sending to `PacketSinkHelper("ns3::UdpSocketFactory", InetSocketAddress(Ipv4Address::GetAny(), DEFAULT_UNICAST_PORT))` on `unicastStaNode`.

---

## 2. Exact C++ Class Declaration (`nonsdn-wifi-ap-helper.h`)

```cpp
#ifndef NONSDN_WIFI_AP_HELPER_H
#define NONSDN_WIFI_AP_HELPER_H

#include "fec-common-types.h"
#include "topology-builder.h"
#include <ns3/applications-module.h>
#include <ns3/spectrum-module.h>
#include <ns3/wifi-module.h>

namespace ns3 {
namespace sdnfec {

/**
 * Commodity Enterprise AP Layer-2 Multicast-to-Unicast (IEEE 802.11aa DMS / RFC 6085) Bridge.
 * Installed ONLY in Non-SDN Benchmark N4 (`apSpec.enableMulticastToUnicast == true`).
 */
class NonSdnApM2uBridge : public Object {
  public:
    static TypeId GetTypeId();
    NonSdnApM2uBridge() = default;
    ~NonSdnApM2uBridge() override = default;

    void Install(Ptr<Node> apNode, Ptr<NetDevice> wiredPort, Ptr<WifiNetDevice> wifiApDev);
    uint32_t GetActiveM2uSubscriberCount(Ipv4Address group) const;

  private:
    void OnWiredFrame(Ptr<NetDevice> dev, Ptr<const Packet> pkt, uint16_t proto,
                      const Address& src, const Address& dst, NetDevice::PacketType type);
    void OnWifiFrame(Ptr<NetDevice> dev, Ptr<const Packet> pkt, uint16_t proto,
                     const Address& src, const Address& dst, NetDevice::PacketType type);
    void OnStaDeAssociated(uint16_t aid, Mac48Address staMac);

    Ptr<NetDevice>     m_wiredPort;
    Ptr<WifiNetDevice> m_wifiApDev;
    std::map<Ipv4Address, std::set<Mac48Address>> m_groupStaMacs;
};

struct InstalledWifiAp {
    uint16_t               apId = 0;
    uint16_t               channelNum = 56;
    Mac48Address           bssid;
    Ptr<Node>              apNode;
    Ptr<WifiNetDevice>     wifiDev;
    Ptr<BridgeNetDevice>   bridgeDev;   // Non-null when enableMulticastToUnicast == false
    Ptr<NonSdnApM2uBridge> m2uBridge;   // Non-null when enableMulticastToUnicast == true (Benchmark N4)
};

struct InstalledUnicastLink {
    Ptr<WifiNetDevice>   txWifiDev;
    Ptr<WifiNetDevice>   rxWifiDev;
    Ptr<PacketSink>      sinkApp;
    ApplicationContainer txApps;
};

class NonSdnWifiApHelper {
  public:
    /** Create shared 5 GHz MultiModelSpectrumChannel with LogDistance + optional Matrix override. */
    static Ptr<MultiModelSpectrumChannel> CreateShared5GhzSpectrumChannel(
        double pathLossExponent = 3.0,
        double referenceLossDbAt1m = 46.67, // 5.28 GHz Friis 1m loss
        Ptr<MatrixPropagationLossModel>* outMatrixOverride = nullptr);

    /** Install pure L2-bridged non-SDN 802.11n AP onto `apNode` bridging `wiredCsmaPort`. */
    static InstalledWifiAp InstallNonSdnAp(
        Ptr<Node> apNode,
        Ptr<NetDevice> wiredCsmaPort,
        Ptr<MultiModelSpectrumChannel> channel,
        const ApCellSpec& spec);

    /** Install wireless STA `WifiNetDevice` onto UE nodes (shared SSID, active probing enabled). */
    static NetDeviceContainer InstallUeWifiStas(
        NodeContainer ueNodes,
        Ptr<MultiModelSpectrumChannel> channel,
        uint16_t initialChannelNum = 56,
        const std::string& uplinkDataMode = "HtMcs2");

    /** Install co-channel saturated unicast competition link (AP2 + STA or via wired server). */
    static InstalledUnicastLink InstallUnicastCompetitor(
        Ptr<Node> txApOrServerNode,
        Ptr<NetDevice> optionalWiredPort,
        Ptr<Node> rxStaNode,
        Ipv4Address rxStaIp,
        Ptr<MultiModelSpectrumChannel> channel,
        const UnicastCompetitorSpec& spec,
        Time startTime,
        Time stopTime);

    /** Sample current AP downlink MAC queue occupancy fraction in [0, 1] (for ERED-FEC baseline). */
    static double GetApDownlinkQueueOccupancy(const InstalledWifiAp& ap);
};

} // namespace sdnfec
} // namespace ns3

#endif // NONSDN_WIFI_AP_HELPER_H
```

