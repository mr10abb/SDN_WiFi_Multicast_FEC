# Blueprint 09 — In-Network Telemetry Server & Passive Ground-Truth Metrics (`telemetry-and-metrics.{h,cc}`)
**Owning Work Package:** `WP-4`  
**Files:** `model/telemetry-and-metrics.{h,cc}`  
**Mathematical Reference:** Section III-B (`T_{\text{win},i}, T_{\text{stale},i}`, `\hat{l}_{u,i}(t)`, `\hat{e}_{u,i}(t_m)`), Section IV (`R_{\text{wired},e}(t)`, `r_v(t)`), and Section V-B/C (`\rho_{\text{int}}, \rho_{\text{admin}}, \rho_{\text{mc}}, \rho_{\text{fb}}, \rho_{\text{uc}}`, `BW_{\text{uc}}`) of `journal1_mathematical_model.tex`; CSV schemas of `matlab/results/ref_*.csv`.

---

## 1. Strict Firewall Between Operational Telemetry & Scientific Ground Truth

To guarantee **zero simulator cheating**:
1. **`TelemetryServerApp` (Operational Network Application on `10.1.0.254`):**
   - Receives **only** real `UeTelemetryReportHeader` packets that physically traversed `UE Wi-Fi STA -> Non-SDN AP Bridge -> OpenFlow 1.3 Switches -> Telemetry Server NIC`.
   - Reassembles multi-fragment reports (`numFrags > 1`) keyed by `(ueId, reportSeq)` (discarding incomplete fragmented reports if any fragment is lost after a `1.0 s` reassembly timeout, realistically modelling MTU-fragmentation vulnerability!).
   - Stores timestamped observations `(rxTime, apId, flowId, erasedPkts, expectedPkts, failedBlocks, observedBlocks, snrDb)` per UE.
   - Every control epoch $\Delta t$ (just prior to controller decision, or via real UDP/TCP control packet to `controllerNode`), computes sliding-window estimates over `[now - T_win, now]` for UEs with `now - lastRxTime <= T_stale` and pushes `std::vector<AggregatedUeRecord>` to `SdnFecController::IngestTelemetrySnapshot(...)`.
2. **`GroundTruthMetricsCollector` (Strictly Read-Only Scientific Observer):**
   - Never accessed by `SdnFecController`, `SdnOf13SwitchManager` decision logic, or any UE/AP!
   - Collects exact simulation-wide measurements (after configurable `warmupSec`, default `10.0 s`) and writes publication-ready CSV & JSON summary files directly comparable to `matlab/results/ref_*.csv`.

---

## 2. Exact `ns-3.40` Wireless Airtime Breakdown Instrumentation (`WifiPhyStateHelper`)

Every `WifiPhy` in `ns-3.40` aggregates a `WifiPhyStateHelper` (`PointerValue statePtr; wifiPhy->GetAttribute("State", statePtr); Ptr<WifiPhyStateHelper> state = statePtr.Get<WifiPhyStateHelper>();`) with trace source:
`"State"` (`typedef void (*StateTracedCallback)(Time start, Time duration, WifiPhyState state)`), where `WifiPhyState` $\in$ `{IDLE, CCA_BUSY, TX, RX, SWITCHING, SLEEP, OFF}`!
- Attaching to `"State"` on reference AP $j$ (and tagging `MacTx` frame types on AP $j$ and UE feedback STAs) accumulates exact microsecond durations over `[warmupSec, stopSec]`:
  - `T_tx_bcn` (AP Beacon TX time),
  - `T_tx_mc` (AP Multicast groupcast TX time),
  - `T_rx_fb` (Uplink UE feedback + ACK exchange time),
  - `T_tx_uc` (Co-channel unicast exchange time),
  - `T_cca_busy_int` (Residual `CCA_BUSY` time attributable to `SpectrumRfInterferer` when $\chi_{\text{CCA}} = 1$),
  - `T_idle` (Channel `IDLE` time).
- Dividing by `(stopSec - warmupSec)` yields empirical $(\hat{\rho}_{\text{int}}, \hat{\rho}_{\text{admin}}, \hat{\rho}_{\text{mc}}, \hat{\rho}_{\text{fb}}, \hat{\rho}_{\text{uc}})$ for direct 1-to-1 validation against Task 3 MATLAB Figure 5(b)!

---

## 3. Exact C++ Class Declarations (`telemetry-and-metrics.h`)

```cpp
#ifndef TELEMETRY_AND_METRICS_H
#define TELEMETRY_AND_METRICS_H

#include "fec-common-types.h"
#include "nonsdn-l2-switch-and-baselines.h"
#include "nonsdn-wifi-ap-helper.h"
#include "sdn-fec-controller.h"
#include "sdn-of13-switch-manager.h"
#include "wire-headers.h"
#include <ns3/application.h>
#include <ns3/packet-sink.h>
#include <ns3/wifi-phy-state-helper.h>

namespace ns3 {
namespace sdnfec {

class TelemetryServerApp : public Application {
  public:
    static TypeId GetTypeId();
    TelemetryServerApp();
    ~TelemetryServerApp() override;

    void Configure(uint16_t listenPort,
                   double lookbackWinSec,
                   double staleTimeoutSec,
                   double pushPeriodSec,
                   Ptr<SdnFecController> controllerSink);

    /** Used in True Non-SDN Benchmark N2 (`controllerSink == nullptr`) to push global records to Head-End Sender. */
    void SetNonSdnSenderAdapter(Ptr<NonSdnSenderFecAdapter> adapter) { m_nonSdnAdapter = adapter; }

    uint64_t GetReceivedReportPackets() const { return m_rxReportPkts; }
    uint64_t GetCompletedReports() const { return m_completedReports; }

  protected:
    void StartApplication() override;
    void StopApplication() override;

  private:
    void HandleUdpRead(Ptr<Socket> socket);
    bool HandleTcpAcceptRequest(Ptr<Socket> socket, const Address& from);
    void HandleTcpAccept(Ptr<Socket> socket, const Address& from);
    void HandleTcpRead(Ptr<Socket> socket);
    void ProcessReportFragment(const UeTelemetryReportHeader& hdr);
    void PushSlidingWindowToController();

    uint16_t m_port            = DEFAULT_TELEMETRY_PORT;
    double   m_lookbackWinSec  = 30.0;
    double   m_staleTimeoutSec = 35.0;
    double   m_pushPeriodSec   = 10.0;
    Ptr<SdnFecController>       m_controller;
    Ptr<NonSdnSenderFecAdapter> m_nonSdnAdapter;

    Ptr<Socket> m_udpSocket;
    Ptr<Socket> m_tcpListenSocket;
    std::vector<Ptr<Socket>> m_tcpClientSockets;
    EventId     m_pushTimer;

    uint64_t m_rxReportPkts     = 0;
    uint64_t m_completedReports = 0;
    // Internal per-UE sliding deque of completed observations + fragment reassembly map
};

struct SimulationSummaryMetrics {
    double   simMeasuredDurationSec      = 0.0; // Post-warmup duration
    double   unicastGoodputMbps          = 0.0; // Co-channel unicast PacketSink throughput
    double   protectedCohortPreFecLoss   = 0.0; // Mean pre-FEC erasure on protected \gamma_i UEs
    double   protectedCohortPostFecFail  = 0.0; // Pooled post-FEC block failure \bar{e}^{(\gamma_i)}
    double   allCohortPostFecFail        = 0.0; // Including dead-zone outliers
    double   meanSelectedFecLayers       = 0.0; // Time-averaged k_{i,j}
    double   totalWiredCoreMbps          = 0.0; // Sum over inter-switch wired links
    double   meanCoreSwitchTcamRules     = 0.0; // Active OpenFlow entries at core switch
    double   feedbackDeliveryRatio       = 1.0; // Received reports / emitted UE reports
    double   rhoCcaBusy                  = 0.0;
    double   rhoTxMulticastAndAdmin      = 0.0;
    double   rhoIdle                     = 0.0;
};

class GroundTruthMetricsCollector : public Object {
  public:
    static TypeId GetTypeId();
    GroundTruthMetricsCollector();
    ~GroundTruthMetricsCollector() override = default;

    void Configure(double warmupSec,
                   double sampleIntervalSec,
                   const std::vector<bool>& ueIsOutlier,
                   double protectedGamma,
                   Ptr<PacketSink> unicastSink,
                   Ptr<SdnOf13SwitchManager> swManager,
                   Ptr<SdnFecController> controller,
                   const std::vector<InstalledWifiAp>& aps);

    /** Callback connected to every UeMulticastFecClientApp's ground-truth block outcome trace. */
    void RecordBlockOutcome(uint32_t ueId, uint16_t apId, uint16_t flowId, uint32_t blockId,
                            double preFecLoss, uint16_t rxFecPkts, bool postFecFailed);

    void RecordUeFeedbackEmitted() { if (Simulator::Now().GetSeconds() >= m_warmupSec) m_txFbReports++; }
    void SetTelemetryServerRef(Ptr<TelemetryServerApp> srv) { m_telemetrySrv = srv; }
    /** In Non-SDN Topology T3 (`swManager == nullptr`), tracks NonSdnL2Switch FDB+IGMP state entries. */
    void SetNonSdnSwitches(const std::vector<Ptr<NonSdnL2Switch>>& l2Switches) { m_nonSdnSwitches = l2Switches; }

    /** Finalise metrics at simulation end and export Tidy CSVs to `outputPrefix`_*.csv. */
    SimulationSummaryMetrics FinalizeAndExportCsv(const std::string& outputDir,
                                                  const std::string& runTag);

  private:
    void PeriodicTimeSeriesSample();
    void OnApPhyStateChange(Time start, Time duration, WifiPhyState state);

    double m_warmupSec         = 10.0;
    double m_sampleIntervalSec = 1.0;
    std::vector<Ptr<NonSdnL2Switch>> m_nonSdnSwitches;
    // Accumulators & time-series vectors for CSV export:
    //   `<runTag>_timeseries.csv` (epoch t, unicast_mbps, k_ij, wired_mbps, tcam_rules, post_fec_fail)
    //   `<runTag>_summary.csv`    (single-row Tidy summary for multi-seed CI aggregation)
};

} // namespace sdnfec
} // namespace ns3

#endif // TELEMETRY_AND_METRICS_H
```

