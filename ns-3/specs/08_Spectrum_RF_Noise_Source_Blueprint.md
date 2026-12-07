# Blueprint 08 — Physical-Layer Spectrum RF Noise & Interference Source (`spectrum-rf-noise-source.{h,cc}`)
**Owning Work Package:** `WP-3`  
**Files:** `model/spectrum-rf-noise-source.{h,cc}`  
**Mathematical Reference:** Section II-B (`Lemma 1` CTMC burst variance) and Section V-B (`Eq. 24–26`, `Lemma 2` 2-state CTMC interference across Carrier-Sensed $\chi_{\text{CCA}}=1$ and Hidden-Node $\chi_{\text{CCA}}=0$ regimes) of `journal1_mathematical_model.tex`; `matlab/interference_erasure_model.m`.

---

## 1. Exact `ns-3.40` Spectrum Waveform Physics

1. **Matching `SpectrumWifiPhy` 5 GHz Band Power Spectral Density:**
   - Uses `WifiSpectrumValueHelper::CreateHtOfdmTxPowerSpectralDensity(centerFreqMhz, channelWidthMhz, txPowerW, guardBandwidthMhz)` (standard `ns-3.40` `<ns3/wifi-spectrum-value-helper.h>`!) so the interferer's `SpectrumModel` frequency sub-bands align seamlessly with `SpectrumWifiPhy` on `MultiModelSpectrumChannel`!
   - Center frequency mapping helper `ChannelNumToCenterFreqMhz(uint16_t ch)`: `5000 + 5 * ch` (e.g., Channel 56 $\to$ `5280 MHz`, Channel 36 $\to$ `5180 MHz`, Channel 100 $\to$ `5500 MHz`, Channel 149 $\to$ `5745 MHz`).
2. **Driving `WaveformGenerator` Across All 4 Temporal Burst Schedules:**
   - Note that stock `WaveformGenerator` has `Start()` (begins emitting continuous waveform PSD into `MultiModelSpectrumChannel`) and `Stop()` (ceases waveform emission).
   - Driving `Start()` and `Stop()` directly from our custom `Simulator::Schedule(...)` event state machine inside `SpectrumRfInterferer` gives **exact microsecond control** over arbitrary random exponential CTMC durations AND deterministic periodic square waves without relying on `WaveformGenerator`'s fixed-period internal timer:
     - **Schedule `W0_CLEAN_NO_INTERFERENCE` (`d_int <= 0`):** Interferer never calls `Start()`.
     - **Schedule `W1_CTMC_EXPONENTIAL` (Default Hardened Model — 2-State CTMC):**
       - $\bar{T}_{\text{on}} = d_{\text{int}} T_{\text{cyc}}$, $\bar{T}_{\text{off}} = (1 - d_{\text{int}}) T_{\text{cyc}}$.
       - Initial state at $t = 0$ drawn from stationary distribution: `ON` w.p. $d_{\text{int}}$, `OFF` w.p. $1 - d_{\text{int}}$.
       - In `OFF`: calls `m_waveformGen->Stop()`, samples $\Delta t_{\text{off}} = \text{m\_expRng}->\text{GetValue}(\bar{T}_{\text{off}}, 0.0)$, schedules transition to `ON`.
       - In `ON`: calls `m_waveformGen->Start()`, samples $\Delta t_{\text{on}} = \text{m\_expRng}->\text{GetValue}(\bar{T}_{\text{on}}, 0.0)$, schedules transition to `OFF`.
     - **Schedule `W2_PERIODIC_SQUARE_AWG` (Thesis Ch. 5 Anritsu MS2690A Comparator):**
       - Deterministic $T_{\text{on}} = d_{\text{int}} T_{\text{cyc}}$ and $T_{\text{off}} = (1 - d_{\text{int}}) T_{\text{cyc}}$ (`T_cyc = 10 ms` default), reproducing periodic beacon-harmonic oscillations when contrasted against `W1`.
     - **Schedule `W3_PIECEWISE_TRANSIENT`:**
       - Accepts vector of `InterferencePhase { double startTimeSec; double dutyCycle; double meanCycleSec; }`, updating $(d_{\text{int}}, T_{\text{cyc}})$ dynamically at each phase boundary `startTimeSec` (e.g., $0.10 \to 0.35 \to 0.12$ for Experiment 5 step-response tests!).
3. **Carrier-Sensed ($\chi_{\text{CCA}} = 1$) vs. Hidden-Node ($\chi_{\text{CCA}} = 0$) Physical Realisation:**
   - **When `ccaMode == true` ($\chi_{\text{CCA}} = 1$):**
     - Interferer node placed close to the target AP(s) (e.g., `2.0 m` from AP 1 & AP 2 at `txPowerDbm = +10 dBm`), delivering $\approx -43\text{ dBm} \gg -62\text{ dBm}$ (`CcaEdThreshold`) to both the APs (triggering genuine `SpectrumWifiPhy` `CCA_BUSY` deferral & backoff freezing!) and nearby receivers.
   - **When `ccaMode == false` ($\chi_{\text{CCA}} = 0$, Hidden-Node Regime):**
     - Uses the topology's chained `MatrixPropagationLossModel` override (or spatial shielding) to set propagation loss between `interfererMobility` and `apTxMobility` to `140 dB` (so received power at AP transmitters is `-130 dBm < -82 dBm`, guaranteeing **zero CCA deferral at the APs**!) while setting propagation loss to target UEs / unicast receiver STA such that `ON` bursts drop receiver SINR below the MCS decoding threshold (`p_err^(int) ≈ 0.85`)! This realises a 100% physically clean hidden-node interferer without touching a single line of `ns-3` Wi-Fi MAC/PHY code!

---

## 2. Exact C++ Class Declaration (`spectrum-rf-noise-source.h`)

```cpp
#ifndef SPECTRUM_RF_NOISE_SOURCE_H
#define SPECTRUM_RF_NOISE_SOURCE_H

#include "fec-common-types.h"
#include <ns3/mobility-model.h>
#include <ns3/non-communicating-net-device.h>
#include <ns3/propagation-loss-model.h>
#include <ns3/random-variable-stream.h>
#include <ns3/spectrum-channel.h>
#include <ns3/waveform-generator.h>

namespace ns3 {
namespace sdnfec {

struct InterferencePhase {
    double startTimeSec = 0.0;
    double dutyCycle    = 0.25; // d_{int} \in [0, 0.98]
    double cycleTimeSec = 0.010;// T_{cyc} [s]
};

struct RfNoiseConfig {
    RfWaveformSchedule schedule     = RfWaveformSchedule::W1_CTMC_EXPONENTIAL;
    uint16_t           channelNum   = 56;     // 5 GHz Wi-Fi channel
    uint16_t           bandwidthMhz = 20;
    double             txPowerDbm   = 10.0;
    double             dutyCycle    = 0.25;   // Used by W1 & W2
    double             cycleTimeSec = 0.010;  // T_{cyc} = \bar{T}_{on} + \bar{T}_{off}
    bool               ccaSensedByAp= true;   // true -> \chi_{CCA}=1; false -> \chi_{CCA}=0 hidden node
    Vector             position     = Vector(1.5, 1.5, 2.0);
    std::vector<InterferencePhase> phases;    // Used by W3
};

class SpectrumRfInterferer : public Object {
  public:
    static TypeId GetTypeId();
    SpectrumRfInterferer();
    ~SpectrumRfInterferer() override;

    void Install(Ptr<MultiModelSpectrumChannel> channel,
                 const RfNoiseConfig& cfg,
                 Ptr<MatrixPropagationLossModel> optionalHiddenNodeMatrix,
                 const NodeContainer& apAndTxNodesToShieldInHiddenMode,
                 Time startTime,
                 Time stopTime);

    /** Empirical ground-truth ON-time fraction over [tStart, now] for validation Test V2. */
    double GetMeasuredDutyCycle() const;
    bool   IsCurrentlyOn() const { return m_isOn; }

  private:
    void ApplyPhase(double dutyCycle, double cycleTimeSec);
    void TransitionToOn();
    void TransitionToOff();

    RfNoiseConfig                   m_cfg;
    Ptr<Node>                       m_node;
    Ptr<NonCommunicatingNetDevice>  m_dev;
    Ptr<WaveformGenerator>          m_waveformGen;
    Ptr<UniformRandomVariable>      m_uniRng;
    Ptr<ExponentialRandomVariable>  m_expRng;

    bool    m_isOn        = false;
    Time    m_stopTime    = Seconds(0);
    Time    m_lastOnStart = Seconds(0);
    Time    m_totalOnTime = Seconds(0);
    Time    m_measureStart= Seconds(0);
    EventId m_nextEvent;
};

} // namespace sdnfec
} // namespace ns3

#endif // SPECTRUM_RF_NOISE_SOURCE_H
```

