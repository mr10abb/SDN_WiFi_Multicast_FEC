# Implementation Specification — Host RF Tool: `b210_awgn_generator` (USRP B210 Programmable IEEE 802.11 Band-Limited AWGN / CTMC Interference Generator)

**Document Version:** `1.0`  
**Target Directory:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/`  
**Phase:** Task 7 / Stage 5 — Controlled Physical-Layer Interference Injection (`Exp H1`, `Exp H2`, `Exp H3` on Unmodified COTS Netgear R7000 + Pi 3B+ Testbed)  
**Target Runtime & Languages:** Native Ubuntu 24.04 `x86_64` Host (`C++17`, `UHD 4.6.0.0`, `AVX2`) + Portable Python 3 Client (`python/b210_awgn_client.py`)

---

## 1. Scope, Host-OS Architecture & CMake Build Contract

### 1.1 Why `b210_awgn_generator` Runs Natively on the Ubuntu 24.04 `x86_64` Host OS
Unlike the data-plane/control-plane stack (`os-ken`, Mininet/OVS, `fec_tx_labeller`), which runs cleanly inside the Ubuntu 24.04 Docker container, `b210_awgn_generator` **MUST run natively on the Ubuntu 24.04 `x86_64` Host OS**:
1. **Cypress FX3 USB 3.0 DFU Re-Enumeration & `udev` Permissions:** A cold-plugged Ettus USRP B210 initially enumerates on the host USB 3.0 bus as a bare Cypress FX3 bootloader (`VID:PID 2500:0020`). Host `uhd-host` udev rules (`/lib/udev/rules.d/10-uhd-usrp.rules`) and `/usr/share/uhd/images/` drive the two-stage `usrp_b200_fw.hex` $\rightarrow$ `usrp_b210_fpga.bin` DFU transition, causing the USB device node to disconnect and re-enumerate with a new bus/device address that breaks static container device mappings without full host `/dev/bus/usb` passthrough.
2. **Sustained `192 MB/s` `usbfs` Isochronous/Bulk Streaming:** At the default complex sampling rate $f_s = 48.0\text{ MS/s}$ with `sc16` (`4 B/sample`), USB 3.0 SuperSpeed sustains **`192.0 MB/s`** continuously (`num_send_frames=256`, `send_frame_size=8192`). Direct host `libusb` / `usbfs` access avoids container cgroup/overlayfs jitter and allows `mlockall(MCL_CURRENT | MCL_FUTURE)` + `SCHED_FIFO` priority `60` on the TX burst scheduler thread (`CAP_SYS_NICE` / host privilege).
3. **Power Stability Recommendation:** Use the external **`6 V DC` barrel supply** on the USRP B210 whenever streaming at `48 MS/s` and high TX gain (`> 60 dB`) so USB 3.0 bus-power droop does not cause FX3 resets or AD9361 PLL unlock.
4. **Clean Container Interoperability over UDP `:9105`:** The native host daemon exposes a lightweight UDP JSON control plane on `127.0.0.1:9105` (or `<lan_ip>:9105`). Host scripts and `--network=host` Docker SDN runners (e.g. `scripts/run_hardware_exp.py` during `Exp H3` dynamic interference transients) steer gain, duty cycle, CTMC dwell times, channel, or emergency mute remotely with zero dependency on `libuhd` inside the Docker image.

### 1.2 CMake Build Contract (`CMakeLists.txt`)
All targets in this specification must follow the existing `physical_testbed/CMakeLists.txt` dual-architecture rules without modifying `build-aarch64/` or forcing `libuhd` inside Docker:

1. **Strict Host Guard (`if(NOT CMAKE_CROSSCOMPILING)`):**
   - Raspberry Pi 3B+ (`toolchain-aarch64.cmake`, `build-aarch64/`) **must never** configure or compile `b210_awgn_generator` or `test_b210_awgn`.
   - All new compile flags inherit `-Wall -Wextra -Wpedantic` and `-O3 -march=${TESTBED_X86_ARCH}` (`native` on host, `x86-64-v3` in portable Docker).
2. **Optional UHD Detection (`find_package(UHD QUIET)`):**
   - On the Ubuntu 24.04 Host OS (`libuhd-dev` `4.6.0.0` installed): `UHD_FOUND` is true. CMake links `${UHD_LIBRARIES}`, adds `${UHD_INCLUDE_DIRS}`, compiles `cpp/src/b210_uhd_sink.cpp`, and defines `SDN_TESTBED_HAS_UHD=1`.
   - Inside Docker (or hosts without `libuhd-dev`): `UHD_FOUND` is false (`SDN_TESTBED_HAS_UHD=0`). CMake **still compiles** `b210_awgn_generator` (linked against `MockB210RadioSink` only, failing cleanly with a clear error if `--sink uhd` is requested without UHD) and **still compiles and registers** `test_b210_awgn` in CTest (`add_test(NAME b210_awgn_suite COMMAND test_b210_awgn)`), so `./scripts/run_in_docker.sh --build self-test` passes **`6/6` CTest suites** cleanly without adding `libuhd` (~`150 MB+` Boost/UHD deps) to the SDN container.
3. **Header-Only DSP & Engine Core + Clean Sink Abstraction:**
   - Keep `b210_awgn_types.hpp`, `awgn_dsp_pool.hpp`, `b210_radio_sink.hpp`, and `b210_awgn_engine.hpp` self-contained C++17 headers under `cpp/include/` (only requiring `Threads::Threads`), isolating all `<uhd/...>` includes strictly inside `cpp/src/b210_uhd_sink.cpp`.

---

## 2. Complete Target File & Class Layout (`namespace sdn_testbed::rf`)

### 2.1 File Inventory

| File Path (relative to `physical_testbed/`) | Owner / Build Guard | Primary Responsibility & Key Symbols |
| :--- | :--- | :--- |
| `CMakeLists.txt` | `if(NOT CMAKE_CROSSCOMPILING)` | `find_package(UHD QUIET)`, builds `b210_awgn_generator` + `test_b210_awgn`, adds `b210_uhd_sink.cpp` & `SDN_TESTBED_HAS_UHD=1` when `UHD_FOUND`, registers `b210_awgn_suite` in CTest. |
| `cpp/include/b210_awgn_types.hpp` | Always on non-cross | `WaveformMode` (`OFF`, `CTMC`, `PERIODIC`, `CONTINUOUS`), `B210AppConfig`, `LiveNoiseParams`, `TuneReport`, `B210TelemetryCounters`, `WifiChannelToFreqHz()`, `ComputeRequiredAnalogBwHz()`, `ValidateB210Config()`. |
| `cpp/include/awgn_dsp_pool.hpp` | Always on non-cross | `Xoshiro256ss` PRNG, `KaiserFirDesigner` (129-tap Kaiser-windowed sinc + $I_0$ Bessel), `AwgnDspPool` ($2^{20}$ circular complex `sc16` pool, circular convolution, `-10.5 dBFS` ref, saturating `[-32760, 32760]` clamp, `AVX2` + scalar Q15 scaling, `2.0 us` Hann edge taper). |
| `cpp/include/b210_radio_sink.hpp` | Always on non-cross | Pure virtual `IB210RadioSink` (`Open`, `Close`, `SetGainDb`, `Tune`, `SendBurst`, `RecvAsyncEvent`, `GetTimeNowSec`), `MockB210RadioSink` (recording bursts/tunes/gains for offline tests & `--sink mock`), `MakeUhdB210RadioSink()`. |
| `cpp/src/b210_uhd_sink.cpp` | Only when `UHD_FOUND` (`SDN_TESTBED_HAS_UHD=1`) | `UhdB210RadioSink` wrapping `uhd::usrp::multi_usrp`, `uhd::tx_streamer`, `uhd::tx_metadata_t`, `uhd::async_metadata_t`, 9-step silent startup & LO-offset verification. |
| `cpp/include/b210_awgn_engine.hpp` | Always on non-cross | `B210AwgnEngine` 3-thread timed-burst engine (`SCHED_FIFO` prio 60 TX scheduler, UDP `:9105` JSON server, async UHD monitor + lease watchdog + 1 Hz CSV/JSON writer) + zero-dependency JSON parser/formatter. |
| `cpp/src/b210_awgn_generator.cpp` | Always on non-cross | `ParseCliArgs()`, signal-safe `SIGINT`/`SIGTERM` hard mute (`gain -> 0 dB`, `mode -> OFF`), `mlockall()` best-effort setup, `main()`. |
| `cpp/tests/test_b210_awgn.cpp` | Always on non-cross | `8` offline deterministic CTest cases (`b210_awgn_suite`): channel map, Kaiser FIR & FFT PSD + zero-clipping, `AVX2` vs scalar parity, `SOB`/`EOB` & taper verification, CTMC exponential statistics, silent-gain tuning & LO-offset math, live UDP `:9105` JSON round-trip, watchdog & signal mute. |
| `python/b210_awgn_client.py` | Python library + CLI | `B210AwgnClient` UDP `:9105` client (`set`, `mute`, `unmute`, `status`, `reset_stats`, `stop`) + standalone `python3 -m` / script CLI wrapper. |
| `python/tests/test_phase3_control_and_sdn.py` | Existing `pytest` suite | Adds **`Test 16`**: `B210AwgnClient` live loopback test against mock/C++ UDP `:9105` responder + `ParseCliArgs` / schema validation. |

### 2.2 Core Data Types (`cpp/include/b210_awgn_types.hpp`)

```cpp
namespace sdn_testbed::rf {

enum class WaveformMode : uint8_t {
    OFF        = 0,  // Hard silent: zero TX streaming, TX gain pinned to 0.0 dB
    CTMC       = 1,  // Continuous-time Markov ON/OFF bursts (Exp mean_on_ms, Exp mean_off_ms)
    PERIODIC   = 2,  // Deterministic period_ms + duty_pct ON/OFF bursts
    CONTINUOUS = 3,  // Uninterrupted block-aligned sc16 streaming at duty_pct=100
};

struct B210AppConfig {
    std::string sink_kind          = "uhd";          // "uhd" | "mock"
    std::string device_args        = "type=b200";    // UHD device args
    std::string subdev             = "A:A";          // 1R1T single TX/RX chain
    std::string antenna            = "TX/RX";
    std::string clock_source       = "internal";     // "internal" | "external" | "gpsdo"
    double      sample_rate_hz     = 48.0e6;
    double      analog_bw_hz       = 0.0;            // 0 => auto ComputeRequiredAnalogBwHz()
    double      noise_bw_hz        = 18.0e6;         // Occupied flat AWGN bandwidth (+-9.0 MHz)
    double      lo_offset_hz       = 12.0e6;         // Out-of-band LO shift (+12.0 MHz default)
    double      max_gain_db        = 89.75;          // Hardware AD9361 clamp
    double      pool_rms_dbfs      = -10.5;          // Reference baseband RMS inside pool
    uint32_t    pool_log2_len      = 20;             // 2^20 = 1,048,576 complex samples
    uint32_t    fir_taps           = 129;            // Odd symmetric Kaiser FIR length
    double      kaiser_beta        = 8.65;           // >85 dB stopband attenuation
    double      ramp_us            = 2.0;            // Raised-cosine SOB/EOB edge taper
    double      lookahead_ms       = 15.0;           // FPGA hardware-time queue depth
    double      reanchor_sec       = 0.5;            // Host-vs-FPGA monotonic clock re-anchor
    std::string ctrl_bind_ip       = "127.0.0.1";
    uint16_t    ctrl_port          = 9105;
    uint32_t    watchdog_ms        = 0;              // >0 auto-mutes if control lease expires
    int         rt_prio            = 60;             // SCHED_FIFO target priority (best-effort)
    bool        mlock_mem          = true;           // mlockall(MCL_CURRENT | MCL_FUTURE)
    std::string stats_csv_path     = "";             // Optional 1 Hz CSV telemetry path
    std::string summary_json_path  = "";             // Optional exit summary JSON path
    uint64_t    seed               = 0x53444E42323130ULL; // Deterministic PRNG seed
};

struct LiveNoiseParams {
    WaveformMode mode          = WaveformMode::OFF;
    uint16_t     wifi_channel  = 48;       // Used if freq_hz <= 0
    double       freq_hz       = 5240.0e6; // Target Wi-Fi channel center frequency
    double       gain_db       = 0.0;      // Clamped to [0.0, max_gain_db]
    double       rms_dbfs      = -10.5;    // Clamped to [-40.0, -6.0]
    double       duty_pct      = 0.0;      // Primary duty driver [0, 100] for PERIODIC & CTMC
    double       period_ms     = 25.0;     // Used in PERIODIC (>= 0.1 ms)
    double       mean_on_ms    = 3.008;    // IEEE Std 802.11-2020 Table 9-155 WMM AC_VI TXOP
    double       mean_off_ms   = 0.0;      // 0 => auto mean_on_ms * (1 - d) / d when d > 0
    bool         muted         = false;    // Independent emergency mute latch
    uint32_t     lease_ms      = 0;        // Per-command dead-man lease override (0 = config default)
};

struct TuneReport {
    double actual_rf_freq_hz   = 0.0;
    double actual_dsp_freq_hz  = 0.0;
    double actual_rate_hz      = 0.0;
    double actual_analog_bw_hz = 0.0;
    bool   lo_locked           = false;
};

struct B210TelemetryCounters {
    uint64_t bursts_sent         = 0;
    uint64_t samples_sent        = 0;
    uint64_t underflows          = 0;   // EVENT_CODE_UNDERFLOW / UNDERFLOW_IN_PACKET
    uint64_t late_commands       = 0;   // EVENT_CODE_TIME_ERROR (L)
    uint64_t seq_errors          = 0;   // EVENT_CODE_SEQ_ERROR / SEQ_ERROR_IN_BURST
    uint64_t clipped_pool_samples= 0;   // Saturation hits during pool synthesis (target ~ 0-5 / 2^20)
    uint64_t ctrl_cmds_ok        = 0;
    uint64_t ctrl_cmds_err       = 0;
    uint64_t watchdog_mutes      = 0;
    double   effective_duty_pct  = 0.0;
};
```

#### Wi-Fi Channel Mapping (`WifiChannelToFreqHz`)
Validates and maps standard 2.4 GHz and 5 GHz UNII-1/2/2e/3 channel numbers to exact IEEE 802.11 center frequencies in Hz (`0.0` returned for unsupported channel numbers):
- **2.4 GHz (`1..13`):** $f_c = (2407 + 5 \cdot \text{ch}) \times 10^6\text{ Hz}$ (`Ch 1 -> 2412e6`, `Ch 6 -> 2437e6`, `Ch 11 -> 2462e6`, `Ch 14 -> 2484e6`).
- **5 GHz UNII-1 / UNII-2 / UNII-2e / UNII-3 (`36..177`):** $f_c = (5000 + 5 \cdot \text{ch}) \times 10^6\text{ Hz}$ for standard valid 5 GHz channels `{36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165, 169, 173, 177}`:
  - `Ch 36 -> 5180.0e6`
  - `Ch 48 -> 5240.0e6` (Netgear R7000 testbed default)
  - `Ch 56 -> 5280.0e6`
  - `Ch 149 -> 5745.0e6`

#### Required Analog LPF Helper (`ComputeRequiredAnalogBwHz`)
```cpp
inline double ComputeRequiredAnalogBwHz(double noise_bw_hz,
                                        double lo_offset_hz,
                                        double requested_analog_bw_hz) {
    const double auto_bw = 2.2 * (std::abs(lo_offset_hz) + 0.5 * noise_bw_hz);
    const double chosen  = (requested_analog_bw_hz > 0.0)
                             ? std::max(requested_analog_bw_hz, auto_bw)
                             : auto_bw;
    return std::min(56.0e6, chosen);
}
```
At default parameters (`noise_bw_hz = 18.0e6`, `lo_offset_hz = 12.0e6`, `requested_analog_bw_hz = 0.0`), this evaluates cleanly to **`46.2e6` Hz** (`46.2 MHz`).

---

## 3. Exact RF & DSP Mathematics (`18.0 MHz` Kaiser-FIR AWGN + Out-of-Band LO + Saturating `sc16`)

### 3.1 IEEE 802.11 `HT20`/`VHT20` Occupied Bandwidth Justification
In IEEE 802.11n/ac `20 MHz` (`HT20`/`VHT20`) OFDM on Channel 48 (`5240 MHz`):
- Subcarrier spacing is $\Delta f = 20\text{ MHz} / 64 = 312.5\text{ kHz}$.
- Active data + pilot + guard subcarriers span indices $[-28, +28]$ ($56$ occupied subcarrier slots, excluding DC index $0$):
  $$B_{\text{occ,802.11}} = 56 \times 312.5\text{ kHz} = 17.50\text{ MHz} \quad (f_c \pm 8.75\text{ MHz}).$$
- Choosing **`noise_bw_hz = 18.0e6`** ($\pm 9.0\text{ MHz}$ around `5240 MHz`, i.e., `[5231.0, 5249.0] MHz`) blankets all 56 active OFDM subcarriers uniformly (flat PSD within $\pm 0.25\text{ dB}$) while guaranteeing sharp stopband roll-off before the adjacent non-overlapping `20 MHz` channels (`Ch 44` upper edge `5228.75 MHz`, `Ch 52` lower edge `5251.25 MHz`) and before the `+12.0 MHz` AD9361 LO leakage bin (`5252.0 MHz`).
- Choosing **`sample_rate_hz = 48.0e6`** gives a Nyquist edge at $\pm 24.0\text{ MHz}$ with comfortable transition room for the `129`-tap FIR (`18.0 MHz` passband vs `48.0 MS/s` sample rate, normalized cutoff $f_c / f_s = 9.0 / 48.0 = 0.1875$) and puts the `+12.0 MHz` LO spur cleanly inside the digital Nyquist span (`|lo_offset| + B_noise/2 = 21.0 MHz < 24.0 MHz`).

### 3.2 Circular Complex Pool Synthesis (`Xoshiro256ss` + Box-Muller)
`AwgnDspPool` precomputes one high-entropy complex baseband pool of length:
$$N_{\text{pool}} = 2^{20} = 1{,}048{,}576 \text{ complex samples}$$
- **Ring Duration at `48 MS/s`:** $T_{\text{pool}} = 2^{20} / (48 \times 10^6) \approx 21.8453\text{ ms}$ ($\gg$ typical Wi-Fi PPDU `0.2–4 ms`, avoiding short-period spectral line combs).
- **Memory Footprint:** $2^{20} \times 4\text{ B} = 4{,}194{,}304\text{ B} \approx 4.19\text{ MB}$ (`sc16`), fitting cleanly in L3 cache / locked RAM (`mlockall`).
- **PRNG (`Xoshiro256ss`):** SplitMix64 expands the 64-bit `--seed` into a 256-bit state `[s0, s1, s2, s3]` for `xoshiro256**` (`uint64_t NextU64()`, `double NextUniformOpen01()` mapped to $(0, 1)$ via `(NextU64() >> 11) * 0x1.0p-53` with `1.0p-53` floor on $u_1$ so $\ln(u_1)$ never hits $-\infty$).
- **Box-Muller Complex Normal $\mathcal{CN}(0, 1)$:** Each pair $(u_1, u_2) \in (0, 1)^2$ yields:
  $$r = \sqrt{-\ln(u_1)}, \quad \phi = 2\pi u_2, \quad z_n = r\cos\phi + j\,r\sin\phi,$$
  where $\mathbb{E}[\Re(z_n)^2] = \mathbb{E}[\Im(z_n)^2] = \tfrac{1}{2}$ so $\mathbb{E}[|z_n|^2] = 1$.

### 3.3 Exact 129-Tap Kaiser-Windowed Sinc Lowpass FIR (`KaiserFirDesigner`)
With odd tap count $M = 129$ ($K_{\text{half}} = (M - 1)/2 = 64$), Kaiser shape $\beta = 8.65$, and cutoff frequency $f_{\text{cut}} = B_{\text{noise}} / 2 = 9.0\text{ MHz}$:
1. **Normalized Cutoff:** $\omega_{\text{norm}} = 2 f_{\text{cut}} / f_s = B_{\text{noise}} / f_s = 0.375$ (`f_cut / f_s = 0.1875`).
2. **Inline Modified Bessel Function $I_0(x)$:**
   $$I_0(x) = 1 + \sum_{k=1}^{25} \left(\frac{(x/2)^k}{k!}\right)^2,$$
   evaluated iteratively until term $< 10^{-14} \cdot \text{sum}$ (zero external math/Boost dependencies).
3. **Ideal Windowed Impulse Response ($n \in \{0, \dots, M-1\}$, offset $m = n - K_{\text{half}}$):**
   $$h_{\text{raw}}[n] =
   \begin{cases}
   \dfrac{2 f_{\text{cut}}}{f_s} \cdot \dfrac{I_0(\beta)}{I_0(\beta)} = \dfrac{B_{\text{noise}}}{f_s}, & m = 0, \\
   \dfrac{\sin(2\pi (f_{\text{cut}}/f_s) m)}{\pi m} \cdot \dfrac{I_0\!\left(\beta \sqrt{1 - (m / K_{\text{half}})^2}\right)}{I_0(\beta)}, & m \neq 0.
   \end{cases}$$
4. **Stopband & Transition Width Check:** At $\beta = 8.65$ and $M = 129$:
   - Expected sidelobe attenuation: $A_{\text{sl}} \approx 2.285(M-1)\,\Delta\omega / \pi + 7.95\text{ dB}$ / Kaiser rule $\beta = 0.1102(A - 8.7) \implies A \approx \mathbf{87.2\text{ dB}}$ (`> 85 dB` guaranteed!).
   - Transition bandwidth $\Delta f = \frac{A - 7.95}{2.285 \times 2\pi \cdot (M-1)} \cdot f_s \approx \mathbf{3.1\text{ MHz}}$ (`±9.0 MHz` passband corner $\rightarrow$ `±10.8 MHz` deep stopband), fully rejecting the `+12.0 MHz` AD9361 LO leakage bin (`5252 MHz`) and protecting adjacent Wi-Fi channels (`Ch 44` / `Ch 52`).
5. **Exact Variance Normalization (Circular Convolution):**
   To preserve $\mathbb{E}[|y_n|^2] = 1$ across passband-filtered white noise (and avoid zero-boundary discontinuities when wrapping $N_{\text{pool}}-1 \rightarrow 0$), normalize taps by $L_2$-norm $\tilde{h}[k] = h_{\text{raw}}[k] / \sqrt{\sum_i h_{\text{raw}}[i]^2}$, perform **exact circular convolution** modulo $N_{\text{pool}}$:
   $$y[n] = \sum_{k=0}^{M-1} \tilde{h}[k] \, z\!\left[(n - k) \bmod N_{\text{pool}}\right],$$
   and re-normalize the resulting complex sequence $y[0..N_{\text{pool}}-1]$ by its measured empirical RMS $\hat{\sigma}_{\text{pool}} = \sqrt{\frac{1}{N_{\text{pool}}} \sum_{n=0}^{N_{\text{pool}}-1} |y[n]|^2}$ so unit complex variance $\frac{1}{N_{\text{pool}}} \sum |y[n]|^2 = 1.0$ holds exactly.
6. **Optional Residual Digital NCO Shift (`f_resid`):**
   If UHD `Tune` reports a non-zero residual digital shift $f_{\text{resid}} = \text{actual\_dsp\_freq\_hz} - (-\text{lo\_offset\_hz})$ (typically $0\text{ Hz}$ when $f_{\text{LO}}$ lands on an exact PLL step or is handled inside the AD9361/FPGA DUC), multiply in-place by $e^{-j 2\pi f_{\text{resid}} n / f_s}$ (only invoked if $|f_{\text{resid}}| > 1.0\text{ Hz}$ and caller explicitly requests software compensation, keeping $f_{\text{resid}}$ phase-continuous across the ring when integer-cycle aligned or handling arbitrary shift via per-burst NCO). Normally UHD's FPGA DUC absorbs any fractional PLL offset automatically (see Section 4.1 Step 6).

### 3.4 Reference `-10.5 dBFS` Pool Quantization & Mandatory Saturating `sc16` Clamp
Let full-scale signed 16-bit magnitude be $I_{\max} = 32767.0$ and safe hardware saturation ceiling be $S_{\text{cap}} = 32760$:
- At reference pool level `pool_rms_dbfs = -10.5 dBFS`:
  $$A_{\text{rms,ref}} = 32767 \cdot 10^{-10.5 / 20} \approx \mathbf{9782.20},$$
  $$\sigma_{I,\text{ref}} = \sigma_{Q,\text{ref}} = \frac{A_{\text{rms,ref}}}{\sqrt{2}} \approx \mathbf{6917.06}.$$
- Peak headroom before saturation equals $32760 / 6917.06 \approx \mathbf{4.74\,\sigma}$ (theoretical Gaussian clipping rate $\approx 2.1 \times 10^{-6}$ per rail, i.e., ~`2–4` rare peaks across $2^{20}$ complex samples, contributing $< 0.001\text{ dB}$ spectral regrowth while maximizing DAC dynamic range).
- **Mandatory Saturating Clamp (Zero Integer Wrap-Around):** Every quantized sample MUST pass through:
  ```cpp
  inline int16_t ClampSc16(double v) {
      const long r = std::lround(v);
      if (r >  32760L) { ++clipped_count; return  32760; }
      if (r < -32760L) { ++clipped_count; return -32760; }
      return static_cast<int16_t>(r);
  }
  ```
  Signed `int16_t` wrap-around (`+32768 -> -32768`) is strictly forbidden because single wrap impulses inject broadband white-noise spurs across the entire `48 MHz` Nyquist band.

### 3.5 Per-Burst Decorrelation, `AVX2` Fine Scaling & `2.0 us` Raised-Cosine Edge Taper
To eliminate any periodic repetition signature when consecutive `ON` bursts are drawn from the $21.85\text{ ms}$ ring:
1. **Randomized Ring Offset + 4-Quadrant Phase Rotation:** At the start of every burst, draw a random start index $idx_0 \in [0, N_{\text{pool}} - 1]$ and a random 2-bit quadrant rotation $q \in \{0, 1, 2, 3\}$ from `Xoshiro256ss`:
   - $q = 0$: $(I, Q) \mapsto (I, Q)$ ($\times 1$)
   - $q = 1$: $(I, Q) \mapsto (-Q, I)$ ($\times j$)
   - $q = 2$: $(I, Q) \mapsto (-I, -Q)$ ($\times -1$)
   - $q = 3$: $(I, Q) \mapsto (Q, -I)$ ($\times -j$)
   Each transformation is exact, lossless, preserves complex Gaussianity/PSD, and requires zero trigonometric runtime ops.
2. **Fine Live `rms_dbfs` Scaling (`AVX2` + Scalar Fallback):**
   Given live `rms_dbfs` (clamped to `[-40.0, -6.0]` dBFS), linear amplitude ratio relative to `pool_rms_dbfs = -10.5` is:
   $$g_{\text{lin}} = 10^{(\text{rms\_dbfs} - \text{pool\_rms\_dbfs}) / 20}.$$
   - When `g_lin <= 1.0` (`rms_dbfs <= -10.5`): encode Q15 scale $s_{15} = \operatorname{lround}(g_{\text{lin}} \cdot 32768.0)$ (`<= 32768`, stored in `int16_t` up to `32767` with exact unity fast-path when $|g_{\text{lin}} - 1| < 10^{-4}$). Under `#if defined(__AVX2__)`, execute `_mm256_mulhrs_epi16(vec, scale_vec)` across 16 `int16_t` rails (8 complex samples) per instruction.
   - When `g_lin > 1.0` (`-10.5 < rms_dbfs <= -6.0`, up to `1.6788x`): use saturating shift/multiply (`int32_t` intermediate via `_mm256_mullo_epi32` / `_mm256_packs_epi32` saturated to `[-32760, 32760]`) so boost never overflows.
   - Provide an identical portable C++17 scalar path (`SaturatingScaleQ15`) compiled cleanly when `__AVX2__` is absent; Test 3 verifies `max |AVX2 - scalar| <= 1 LSB`.
3. **Raised-Cosine (`Hann`) Burst Edge Taper (`ramp_us = 2.0 us`):**
   - Number of taper samples at each boundary: $N_{\text{ramp}} = \operatorname{llround}(\text{ramp\_us} \times 10^{-6} \cdot f_s) = \mathbf{96\text{ samples}}$ at `48 MS/s`.
   - For an `ON` burst of length $N_{\text{burst}}$ samples (enforcing $N_{\text{burst}} \ge 2 N_{\text{ramp}}$ whenever `ramp_us > 0`, or shrinking effective edge ramp cleanly to $N_{\text{burst}} / 2$ if a shorter burst is ever requested in unit tests):
     - **Rising Edge (`SOB`, $0 \le k < N_{\text{ramp}}$):** $w_{\text{up}}[k] = \tfrac{1}{2}\left(1 - \cos\!\left(\frac{\pi (k + 0.5)}{N_{\text{ramp}}}\right)\right)$.
     - **Falling Edge (`EOB`, $0 \le m < N_{\text{ramp}}$ at sample $N_{\text{burst}} - 1 - m$):** $w_{\text{dn}}[m] = w_{\text{up}}[m]$.
   - **Why Mandatory:** Without a `2.0 us` taper, hard rectangular `SOB`/`EOB` switching steps convolve the spectrum with $\operatorname{sinc}(\Delta f \cdot T)$, throwing wideband spectral splatter (`~ -26 dB` sidelobes) outside `Ch 48`. A `2.0 us` Hann taper cuts switching sidelobes below the `-85 dB` FIR floor within `< 1 MHz`.

---

## 4. UHD 4.6 / AD9361 Initialization, LO Non-Suppression Mitigation & Timed-Burst (`SOB`/`EOB`) Engine

### 4.1 Exact 9-Step `UhdB210RadioSink::Open()` Startup Sequence
AD9361 transceivers exhibit two classic pitfalls during cold startup on Wi-Fi channels: (a) unmuted quadrature/DC startup calibration spurs leaking from `TX/RX` onto the air, and (b) centered LO leakage (`~ -40 dBc` carrier spike directly in the middle of the victim IEEE 802.11 OFDM DC/center subcarriers) + attenuated passband corners if the default analog filter stays narrowed around `18 MHz`. `UhdB210RadioSink::Open(const B210AppConfig& cfg, const LiveNoiseParams& initial)` **MUST** execute these 9 steps in strict order:

1. **USB 3.0 Transport & Master Clock Creation:**
   Append `master_clock_rate=<sample_rate_hz>,num_send_frames=256,send_frame_size=8192` to `cfg.device_args` (unless the user explicitly supplied those keys) and call `uhd::usrp::multi_usrp::make(args_str)`.
   Verify `master_clock_rate` equals `cfg.sample_rate_hz` (`48.0e6`).
2. **Frontend Routing & Clock Source:**
   Set `usrp->set_tx_subdev_spec(uhd::usrp::subdev_spec_t(cfg.subdev))` (`"A:A"`), `usrp->set_tx_antenna(cfg.antenna, 0)` (`"TX/RX"`), and `usrp->set_clock_source(cfg.clock_source)` (`"internal"`).
3. **Mandatory Silent Gain BEFORE Tuning (`0.0 dB`):**
   Immediately call `usrp->set_tx_gain(0.0, 0)` **before** setting TX rate or calling `set_tx_freq()`. This suppresses AD9361 TX quad-cal / VCO startup tones across the `5 GHz` band prior to experiment start.
4. **Baseband Sample Rate:**
   Call `usrp->set_tx_rate(cfg.sample_rate_hz, 0)` (`48.0e6`), reading back `report.actual_rate_hz = usrp->get_tx_rate(0)`.
5. **Automatic AD9361 Analog Lowpass Filter Widening:**
   Compute `analog_bw = ComputeRequiredAnalogBwHz(cfg.noise_bw_hz, cfg.lo_offset_hz, cfg.analog_bw_hz)` (**`46.2 MHz`** by default) and call `usrp->set_tx_bandwidth(analog_bw, 0)`, reading back `report.actual_analog_bw_hz = usrp->get_tx_bandwidth(0)`.
   - **Spectral Placement Proof (Channel 48, `5240 MHz`, `+12.0 MHz` LO Offset):**
     - AD9361 RF LO sits at $f_{\text{LO}} = 5240 + 12 = \mathbf{5252.0\text{ MHz}}$ (completely outside Channel 48 `[5231.25, 5248.75] MHz`, sitting inside the inter-channel guard gap above Ch 48).
     - Baseband FIR noise sits at $[-9.0, +9.0]\text{ MHz}$ digitally shifted by the FPGA DUC to $f_{\text{DUC}} = -\text{lo\_offset\_hz} = -12.0\text{ MHz}$, i.e., $[-21.0, -3.0]\text{ MHz}$ relative to $f_{\text{LO}}$, landing RF energy squarely at **`[5231.0, 5249.0] MHz`** (`Ch 48`).
     - Any residual AD9361 IQ-imbalance image (`[-21.0, -3.0]` mirrored to `[+3.0, +21.0] MHz` around `5252 MHz`) falls at **`5255.0–5273.0 MHz`**, completely outside Channel 48!
     - Because the AD9361 analog LPF is symmetric around $f_{\text{LO}} = 5252\text{ MHz}$ with double-sided bandwidth $46.2\text{ MHz}$ ($\pm 23.1\text{ MHz}$), the full signal band $[-21.0, -3.0]\text{ MHz}$ lies comfortably inside the flat analog passband (`2.1 MHz` margin before the analog roll-off corner).
6. **Offset LO Tuning (`uhd::tune_request_t`) + Residual DSP Verification:**
   Construct `uhd::tune_request_t req(initial.freq_hz, cfg.lo_offset_hz);` (default `5240.0e6, +12.0e6`), execute `const uhd::tune_result_t res = usrp->set_tx_freq(req, 0);`, record `report.actual_rf_freq_hz = res.actual_rf_freq` and `report.actual_dsp_freq_hz = res.actual_dsp_freq`. Check `|res.actual_dsp_freq - (-cfg.lo_offset_hz)| <= 50.0e3` (verify UHD absorbed RF synthesizer step quantization cleanly into the FPGA DUC; log warning if residual > `50 kHz`).
7. **LO Lock Poll + AD9361 Cal Settle (`250 ms` Budget):**
   Poll `usrp->get_tx_sensor("lo_locked", 0).to_bool()` every `5 ms` up to `250 ms` (throwing/returning error if unlocked), then sleep `50 ms` (`std::this_thread::sleep_for(50ms)`) so AD9361 baseband TX quad calibration settles while gain remains `0.0 dB`.
8. **FPGA Time Anchor & Burst-Safe `tx_streamer` Creation:**
   Call `usrp->set_time_now(uhd::time_spec_t(0.0))`. Create `uhd::stream_args_t sa("sc16", "sc16"); sa.channels = {0}; sa.args["underflow_policy"] = "next_burst";`, obtaining `tx_stream_ = usrp->get_tx_stream(sa)`.
   (`underflow_policy = "next_burst"` guarantees that if USB 3.0 ever drops behind on one burst, the FPGA drops the remainder of that broken burst cleanly rather than latching stale data or jamming subsequent `SOB` schedules.)
9. **Conditional Active Gain Application:**
   Remain at `tx_gain = 0.0 dB` unless `initial.mode != WaveformMode::OFF && !initial.muted && (initial.mode == WaveformMode::CONTINUOUS || initial.duty_pct > 0.0)`. Only then apply `std::clamp(initial.gain_db, 0.0, cfg.max_gain_db)`.

### 4.2 Three-Thread Engine Architecture (`B210AwgnEngine`)

```text
  [Thread 2: UDP :9105 JSON Control] ──(atomic seq + mutex params + condvar)──┐
                                                                              ▼
  [Thread 1: SCHED_FIFO Prio 60 Burst Scheduler] ──(SendBurst SOB/EOB)──► [IB210RadioSink]
        │  (15.0 ms lookahead, 0.5 s clock re-anchor)                         │
        └──────────────────(atomic counters)──────────────────────────────────┼──► [Thread 3]
                                                                                   │
  [Thread 3: Async UHD Monitor + Watchdog + 1 Hz CSV / Exit Summary] ◄─────────────┘
             (recv_async_msg 50 ms poll, lease_ms dead-man mute, telemetry)
```

1. **Thread 1 — Real-Time Burst TX Scheduler (`SCHED_FIFO`, prio `60` best-effort):**
   - **No Zero-Sample Padding During OFF Intervals:** When transitioning to or remaining in `OFF` (or during `CTMC` / `PERIODIC` `OFF` gaps), Thread 1 **does not transmit zero samples** (`IQ=[0,0]`). Instead, every `ON` burst ends with `end_of_burst = true`, forcing the B210 FPGA `gpio_atr` state machine back to `ATR_IDLE` within **`< 2 us`**, eliminating AD9361 LO/DC leakage completely between interference bursts!
   - **Timed `SOB` + Lookahead Queueing (`15.0 ms`):**
     - Tracks hardware TX cursor `next_tx_time_s` initialized from `sink->GetTimeNowSec() + lookahead_s` (`lookahead_s = cfg.lookahead_ms * 1e-3`).
     - Re-anchors against `sink->GetTimeNowSec()` every `cfg.reanchor_sec` (`0.5 s`), or immediately upon waking from `OFF`/`muted` or detecting `next_tx_time_s < hw_now + 0.002`.
     - If `next_tx_time_s > hw_now + lookahead_s`, sleeps finely until `next_tx_time_s - lookahead_s` (using `std::condition_variable::wait_until` so a live `set`/`mute`/`stop` command wakes Thread 1 in microseconds without waiting for the lookahead window!).
     - Every burst starts with `start_of_burst = true`, `has_time_spec = true`, `time_spec_sec = burst_start_s`, and streams chunks (`<= 65536` complex samples per `send()` call) with middle chunks having `start_of_burst = false, end_of_burst = false`, and the final chunk having `end_of_burst = true`.
   - **Exact Waveform Modes:**
     - **`OFF` / `muted`:** Thread 1 parks on `ctrl_cv_` while keeping `sink->SetGainDb(0.0)`. No `SendBurst` calls are issued.
     - **`CONTINUOUS`:** Streams seamless `20.0 ms` chunks (`960,000` samples @ `48 MS/s`) with `start_of_burst=true` on the very first burst after activation and continuous `has_time_spec=false` streaming until mode/channel/gain/mute/stop changes, at which point a final `end_of_burst=true` sample closes cleanly (or bounded chunks if sub-block accounting is enabled, keeping edge taper **disabled** across contiguous internal chunks and **enabled** only on true transition `SOB`/`EOB`).
     - **`PERIODIC`:** `T_on = period_ms * (duty_pct / 100.0) * 1e-3`, `T_off = period_ms * (1.0 - duty_pct / 100.0) * 1e-3`.
       - Edge case: if `duty_pct <= 0.0`, treat as silent (`OFF`-equivalent, `gain=0 dB`). If `duty_pct >= 100.0`, behave like `CONTINUOUS`. Otherwise enforce minimum `ON` duration $\max(20\text{ us}, 2 \cdot \text{ramp\_us})$ and minimum `OFF` `10 us`. Advance `next_tx_time_s += (T_on_quantized + T_off_quantized)` where $N_{\text{on}} = \max(N_{\min,\text{on}}, \operatorname{llround}(T_{\text{on}} f_s))$.
     - **`CTMC` (Continuous-Time Markov Chain):** Independent two-state alternating renewal process using `Xoshiro256ss` (`seed ^ 0x43544D43ULL`):
       - **Primary Parameterization (`duty_pct` + `mean_on_ms`):** Default `mean_on_ms = 3.008 ms` (IEEE Std 802.11-2020 Table 9-155 `WMM AC_VI` TXOP limit). With $d = \text{duty\_pct} / 100 \in (0, 1)$ and `mean_off_ms <= 0` (auto mode), derive:
         $$\bar{T}_{\text{off}} = \bar{T}_{\text{on}} \cdot \frac{1 - d}{d}.$$
       - **Inverse Parameterization (`mean_off_ms > 0` without `duty_pct`):** When explicit `mean_off_ms > 0` is supplied without `duty_pct`, derive `duty_pct = 100.0 * mean_on_ms / (mean_on_ms + mean_off_ms)`.
       - **Stationary Startup Coin Flip:** Upon entering `CTMC` (or unmuting/re-seeding), draw $u_0 \in (0, 1)$: if $u_0 < d$, start immediately in the `ON` state; otherwise (`u_0 >= d`) precede the first `ON` burst with an initial `OFF` gap drawn from $\operatorname{Exp}(1/\bar{T}_{\text{off}})$ (`>= 10 us`).
       - Sample raw dwell times:
         $$T_{\text{on}} = -\bar{T}_{\text{on}} \ln(u_1), \qquad T_{\text{off}} = -\bar{T}_{\text{off}} \ln(u_2), \quad u_1, u_2 \in (0, 1).$$
       - Apply exact safety clamps:
         $$T_{\text{on,clamped}} = \max\!\left(T_{\text{on}}, \; \max(20\text{ us}, 2 \cdot \text{ramp\_us})\right), \qquad T_{\text{off,clamped}} = \max(T_{\text{off}}, \; 10\text{ us}).$$
       - When a drawn `T_on` exceeds `25.0 ms` (`1,200,000` samples), stream it as contiguous sub-chunks (`<= 256,000` samples each) so `SOB` Hann taper applies **only** to the first sub-chunk and `EOB` Hann taper + `end_of_burst=true` apply **only** to the last sub-chunk, while allowing Thread 1 to abort mid-burst immediately on `mute` or `stop` with an early `EOB`!
2. **Thread 2 — UDP `:9105` JSON Control Server:**
   - Binds `AF_INET` `SOCK_DGRAM` to `cfg.ctrl_bind_ip:cfg.ctrl_port` (`SO_REUSEADDR`, `200 ms` `SO_RCVTIMEO`).
   - Parses incoming JSON object using a strict, zero-dependency recursive/tokenizing C++17 JSON object parser (supports strings, booleans, signed ints/floats, nested ignores).
   - Updates `LiveNoiseParams`, applies `Tune()` when `freq_hz` (or `wifi_channel`) changes while keeping `gain_db == 0.0` during re-tune, updates `SetGainDb()` immediately when active, bumps `epoch_seq_`, notifies `ctrl_cv_`, refreshes `last_lease_refresh_ns_`, and replies via `sendto()` to the sender socket.
3. **Thread 3 — Async UHD Monitor, Watchdog Lease & 1 Hz Telemetry Writer:**
   - Polls `sink->RecvAsyncEvent(50)` in a loop until shutdown, incrementing `underflows`, `late_commands`, and `seq_errors`.
   - **Dead-Man Lease Watchdog:** Whenever active (`mode != OFF && !muted`) and `effective_lease_ms > 0` (`params.lease_ms > 0 ? params.lease_ms : cfg.watchdog_ms`), checks elapsed steady clock since last `set` / `unmute` / `status`-heartbeat? (*Note:* `set` and `unmute` always refresh the dead-man lease; `status` does **not** refresh the lease unless explicitly desired, preventing passive monitoring from masking a crashed experiment controller!). When `now_ms - last_lease_ms > effective_lease_ms`, Thread 3 atomically sets `muted = true`, calls `sink->SetGainDb(0.0)`, increments `watchdog_mutes`, and wakes Thread 1 to park silently.
   - Emits 1 Hz CSV rows to `--stats-csv` (when configured) and writes `--summary-json` cleanly on shutdown.

### 4.3 Signal-Safe Emergency Hard Mute (`SIGINT` / `SIGTERM`)
- Install POSIX `sigaction` (without `SA_RESTART`) for `SIGINT` and `SIGTERM`, setting `static std::atomic<bool> g_stop_requested{true}`.
- On shutdown trigger (via signal, UDP `{"cmd":"stop"}`, or `--duration-sec` expiry), Thread 1 immediately terminates any open burst with `end_of_burst = true`, calls `sink->SetGainDb(0.0)`, exits `SendBurst` loops, joins Threads 2 and 3, writes `--summary-json`, and calls `sink->Close()`.

---

## 5. Complete CLI Flags, Optimised Defaults, UDP JSON Control Protocol (`:9105`), CSV/JSON & Python Client

### 5.1 Complete CLI Flag Reference (`b210_awgn_generator`)

| CLI Flag | Type | Default | Description & Bounds |
| :--- | :--- | :--- | :--- |
| `--sink <uhd\|mock>` | `string` | `uhd` | Radio sink backend (`mock` forces offline `MockB210RadioSink`). |
| `--mock-uhd` | `flag` | `false` | Convenience alias for `--sink mock`. |
| `--args <str>` | `string` | `type=b200` | UHD device identification arguments (`serial=...`, etc.). |
| `--subdev <str>` | `string` | `A:A` | UHD TX subdevice spec (`A:A` or `A:B`). |
| `--antenna <str>` | `string` | `TX/RX` | UHD TX antenna port (`TX/RX`). |
| `--clock-source <str>` | `string` | `internal` | `internal`, `external`, or `gpsdo`. |
| `--channel <uint16>` | `uint16` | `48` | IEEE 802.11 2.4/5 GHz channel (`WifiChannelToFreqHz`). |
| `--freq-hz <double>` | `double` | `0.0` (`>0` overrides `--channel`) | Explicit RF center frequency in Hz (default derived from `--channel 48` $\rightarrow$ `5240e6`). |
| `--sample-rate-hz <double>` | `double` | `48000000.0` | Baseband complex sampling rate (`> 0`). |
| `--noise-bw-hz <double>` | `double` | `18000000.0` | Occupied Kaiser-FIR noise bandwidth (`0 < noise_bw < 0.9 * sample_rate`). |
| `--lo-offset-hz <double>` | `double` | `12000000.0` | AD9361 LO offset in Hz (`+12 MHz` pushes LO out of `Ch 48`). |
| `--analog-bw-hz <double>` | `double` | `0.0` (`auto`) | AD9361 TX analog LPF width; `0` selects `ComputeRequiredAnalogBwHz()` (`46.2 MHz`). |
| `--mode <str>` | `string` | `off` | Startup mode: `off`, `ctmc`, `periodic`, `continuous`. |
| `--gain-db <double>` | `double` | `0.0` | Startup TX gain in dB (`[0.0, --max-gain-db]`). |
| `--max-gain-db <double>` | `double` | `89.75` | Hard AD9361 TX gain safety ceiling (`(0.0, 89.75]`). |
| `--rms-dbfs <double>` | `double` | `-10.5` | Startup baseband RMS inside `[-40.0, -6.0]` dBFS. |
| `--duty-pct <double>` | `double` | `0.0` | Primary duty cycle `[0.0, 100.0]` (`PERIODIC` and `CTMC`). |
| `--period-ms <double>` | `double` | `25.0` | Initial `PERIODIC` period in ms (`>= 0.1`). |
| `--mean-on-ms <double>` | `double` | `3.008` | Initial `CTMC` exponential mean `ON` dwell time (`> 0`, `WMM AC_VI` TXOP). |
| `--mean-off-ms <double>` | `double` | `0.0` | Initial `CTMC` exponential mean `OFF` dwell (`0.0` = auto from `duty_pct`). |
| `--ramp-us <double>` | `double` | `2.0` | Raised-cosine `SOB`/`EOB` edge taper in microseconds (`>= 0.0`). |
| `--fir-taps <uint32>` | `uint32` | `129` | Odd Kaiser FIR tap count (`>= 17`, odd). |
| `--kaiser-beta <double>` | `double` | `8.65` | Kaiser window $\beta$ (`>= 0.0`). |
| `--pool-log2-len <uint32>` | `uint32` | `20` | Circular pool size exponent (`[14, 22]`, default `2^20`). |
| `--lookahead-ms <double>` | `double` | `15.0` | FPGA hardware timestamp lookahead (`[2.0, 100.0]`). |
| `--ctrl-ip <ipv4>` | `string` | `127.0.0.1` | UDP JSON control server bind IP (`0.0.0.0` for LAN control). |
| `--ctrl-port <uint16>` | `uint16` | `9105` | UDP JSON control server bind port. |
| `--watchdog-ms <uint32>` | `uint32` | `0` | Default dead-man lease timeout in ms (`0` disables unless set via JSON). |
| `--duration-sec <double>` | `double` | `0.0` | Auto-exit timer in seconds (`0` = run until `SIGINT`/`SIGTERM`/UDP `stop`). |
| `--rt-prio <int>` | `int` | `60` | `SCHED_FIFO` priority (`0` disables RT scheduling). |
| `--no-mlock` | `flag` | `false` | Disable `mlockall(MCL_CURRENT | MCL_FUTURE)`. |
| `--seed <uint64>` | `uint64` | `0x53444E42323130` | PRNG seed (`Xoshiro256ss`). |
| `--stats-csv <path>` | `string` | `""` | Optional 1 Hz CSV telemetry output path. |
| `--summary-json <path>` | `string` | `""` | Optional end-of-run JSON summary path. |
| `--quiet` | `flag` | `false` | Suppress non-error stdout startup/telemetry banner lines. |
| `-h`, `--help` | `flag` | — | Print usage & exit `0`. |

### 5.2 UDP JSON Control Protocol (`:9105`)

Every request is a single UTF-8 JSON object datagram (`<= 2048 B`), and every response is a single JSON object datagram sent back to the requester's `(ip, port)`:

1. **`set` (Partial Update + Activation + Optional Lease & Reseed):**
   ```json
   {
     "cmd": "set",
     "mode": "ctmc",
     "channel": 48,
     "freq_hz": 5240000000.0,
     "gain_db": 55.0,
     "rms_dbfs": -10.5,
     "duty_pct": 25.0,
     "mean_on_ms": 3.008,
     "mean_off_ms": 0.0,
     "period_ms": 25.0,
     "muted": false,
     "lease_ms": 30000,
     "seed": 123456789
   }
   ```
   - All fields except `"cmd"` are optional (`set` updates only supplied keys and preserves others).
   - Accepted key aliases: `"wifi_channel"` (alias for `"channel"`) and `"tx_gain_db"` (alias for `"gain_db"`).
   - In `CTMC`, if `"duty_pct"` is supplied without explicit `"mean_off_ms" > 0` (or `"mean_off_ms": 0`), compute `mean_off_ms = mean_on_ms * (1 - d) / d`; if explicit `"mean_off_ms" > 0` is supplied without `"duty_pct"`, derive `duty_pct = 100.0 * mean_on_ms / (mean_on_ms + mean_off_ms)`.
   - If both `"channel"`/`"wifi_channel"` and `"freq_hz"` are supplied, `"freq_hz"` takes precedence when `> 0`. If only channel is supplied, `WifiChannelToFreqHz(channel)` resolves `freq_hz` (invalid channel returns `"ok": false` without modifying RF state).
   - Supplying `"seed"` re-seeds Thread 1's CTMC/burst-decorrelation PRNG without regenerating the FIR pool.
   - Refreshes the dead-man watchdog timestamp.

2. **`mute` (Immediate Zero-Gain + Zero-TX Park):**
   ```json
   { "cmd": "mute" }
   ```
   Sets `muted = true` (preserving `mode`, `gain_db`, and timing params for clean `unmute`), drops `tx_gain` to `0.0 dB`, and wakes Thread 1 to stop TX cleanly with `end_of_burst = true`.

3. **`unmute` (Resume Active Profile + Refresh Lease):**
   ```json
   { "cmd": "unmute", "lease_ms": 30000 }
   ```
   Clears `muted = false`, refreshes the dead-man lease, restores configured `gain_db`, and resumes Thread 1 burst scheduling.

4. **`status` (Non-Mutating Snapshot Query):**
   ```json
   { "cmd": "status" }
   ```

5. **`reset_stats` (Zero Runtime Telemetry Counters):**
   ```json
   { "cmd": "reset_stats" }
   ```

6. **`stop` (Graceful Hard-Mute & Process Exit):**
   ```json
   { "cmd": "stop" }
   ```

#### Standard JSON ACK / Status Response Schema
```json
{
  "ok": true,
  "cmd": "status",
  "error": "",
  "epoch_seq": 4,
  "mode": "ctmc",
  "muted": false,
  "channel": 48,
  "freq_hz": 5240000000.0,
  "lo_offset_hz": 12000000.0,
  "analog_bw_hz": 46200000.0,
  "noise_bw_hz": 18000000.0,
  "sample_rate_hz": 48000000.0,
  "gain_db": 55.0,
  "effective_gain_db": 55.0,
  "rms_dbfs": -10.5,
  "duty_pct": 25.0,
  "mean_on_ms": 3.008,
  "mean_off_ms": 9.024,
  "period_ms": 25.0,
  "lease_ms": 30000,
  "bursts_sent": 412,
  "samples_sent": 98880000,
  "effective_duty_pct": 24.87,
  "underflows": 0,
  "late_commands": 0,
  "seq_errors": 0,
  "watchdog_mutes": 0,
  "lo_locked": true
}
```
On validation failure (unknown `cmd`, invalid JSON, unknown channel, `gain_db < 0`, `gain_db > max_gain_db`, `rms_dbfs` outside `[-40, -6]`, invalid `mode`, negative timing), return `{"ok": false, "cmd": "...", "error": "<descriptive reason>", ...}` without mutating active RF parameters, and increment `ctrl_cmds_err`.

### 5.3 Telemetry Files (`--stats-csv` & `--summary-json`)
- **1 Hz `--stats-csv` Header Columns:**
  `elapsed_s,mode,muted,freq_hz,gain_db,effective_gain_db,rms_dbfs,bursts_sent,samples_sent,effective_duty_pct,underflows,late_commands,seq_errors,watchdog_mutes`
- **End-of-Run `--summary-json` Keys:**
  Includes `elapsed_s`, `sink_kind`, `mode`, `muted`, `freq_hz`, `lo_offset_hz`, `actual_rf_freq_hz`, `actual_dsp_freq_hz`, `actual_rate_hz`, `actual_analog_bw_hz`, `noise_bw_hz`, `gain_db`, `rms_dbfs`, `bursts_sent`, `samples_sent`, `effective_duty_pct`, `underflows`, `late_commands`, `seq_errors`, `clipped_pool_samples`, `ctrl_cmds_ok`, `ctrl_cmds_err`, `watchdog_mutes`.

### 5.4 Python Client (`python/b210_awgn_client.py`)
Zero-third-party-dependency stdlib Python 3 module (`socket`, `json`, `argparse`, `dataclasses`):
- Class `B210AwgnClient(host: str = "127.0.0.1", port: int = 9105, timeout_sec: float = 1.5)`:
  - Context manager (`__enter__` / `__exit__`, closing UDP socket).
  - `request(payload: dict[str, Any]) -> dict[str, Any]` (validates `resp.get("ok") is True`, raising `B210AwgnError` with server `"error"` string on failure or timeout).
  - `set_params(*, mode=None, channel=None, freq_hz=None, gain_db=None, rms_dbfs=None, duty_pct=None, period_ms=None, mean_on_ms=None, mean_off_ms=None, muted=None, lease_ms=None, seed=None) -> dict[str, Any]`
  - `mute() -> dict[str, Any]`
  - `unmute(*, lease_ms: int | None = None) -> dict[str, Any]`
  - `status() -> dict[str, Any]`
  - `reset_stats() -> dict[str, Any]`
  - `stop() -> dict[str, Any]`
- Executable CLI (`python3 -m python.b210_awgn_client` / `python/b210_awgn_client.py`) supporting `--host`, `--port`, and subcommands `set`, `mute`, `unmute`, `status`, `reset-stats`, `stop` for quick manual lab debugging or `Exp H3` orchestration scripts.

---

## 6. Offline Acceptance Test Suite (`8` C++ `ctest` Tests + `Test 16` `pytest`)

### 6.1 C++ Test Suite (`cpp/tests/test_b210_awgn.cpp` $\rightarrow$ CTest `b210_awgn_suite`)
All 8 tests run offline against `AwgnDspPool` and `MockB210RadioSink` (zero UHD hardware required, fast `< 2 s` execution in both host `build-x86_64` and Docker `self-test`):

1. **`TestWifiChannelAndBwMath`:**
   - Verifies `WifiChannelToFreqHz`: `48 -> 5240e6`, `36 -> 5180e6`, `56 -> 5280e6`, `149 -> 5745e6`, `6 -> 2437e6`, invalid `0 / 49 / 999 -> 0.0`.
   - Verifies `ComputeRequiredAnalogBwHz(18e6, 12e6, 0.0) == 46.2e6`, respects explicit larger `requested_analog_bw_hz`, and clamps cleanly at `56.0e6`.
2. **`TestKaiserFirAndPoolPsdAndZeroClip`:**
   - Synthesizes a pool (`pool_log2_len=16` for fast test runtime or default config, `noise_bw_hz=18e6`, `sample_rate_hz=48e6`, `fir_taps=129`, `kaiser_beta=8.65`, `pool_rms_dbfs=-10.5`).
   - Checks empirical RMS matches `-10.5 dBFS` within `±0.25 dB`, zero samples exceed `[-32760, +32760]`, and radix-2 FFT averaged Welch PSD across `[−8.0, +8.0] MHz` is flat (`max - min <= 2.0 dB` over averaged periodograms) while stopband bins `[+11.5, +24.0] MHz` & `[−24.0, −11.5] MHz` are attenuated **`>= 75 dB`** below passband floor (confirming >85 dB design margin + finite-sample variance).
3. **`TestAvx2VsScalarScalingParity`:**
   - Scales identical slices at `rms_dbfs = -10.5`, `-18.0`, `-30.0`, and `-7.5` using both `ScaleBurstAvx2` (when `__AVX2__` compiled) and `ScaleBurstScalar`, asserting `max |I_avx2 - I_scalar| <= 1` and `max |Q_avx2 - Q_scalar| <= 1` and strict `[-32760, +32760]` saturation at `-6.0 dBFS`.
4. **`TestTimedBurstSobEobAndHannTaper`:**
   - Configures `MockB210RadioSink` in `PERIODIC` mode (`duty_pct=25`, `period_ms=25`, `ramp_us=2.0`, `sample_rate_hz=48e6`).
   - Verifies zero samples are emitted during `OFF` intervals, first chunk of every burst has `start_of_burst=true` and `has_time_spec=true`, last chunk has `end_of_burst=true`, `burst[i].time_spec - burst[i-1].time_spec == 25.0 ms`, and sample `[0]` / `[N-1]` amplitudes match the `2.0 us` (`96`-sample) Hann taper envelope (`|z[0]| << |z[96]|`).
5. **`TestCtmcExponentialStatistics`:**
   - Drives `CTMC` (`duty_pct=25.0`, `mean_on_ms=3.008`, `mean_off_ms=0.0` $\rightarrow$ derived `mean_off_ms=9.024`) over >= `200` bursts in accelerated `MockB210RadioSink` virtual/burst-history mode, verifying empirical mean `ON`, mean `OFF`, stationary startup coin flip, and duty ratio $\hat{D} \approx 0.25$ match within statistical tolerance (`±20%` and exact minimum clamps `>= 20 us` ON, `>= 10 us` OFF) with distinct randomized pool offsets across consecutive bursts.
6. **`TestSilentOpenTuneAndLoOffsetAccounting`:**
   - Records exact ordered API call trace in `MockB210RadioSink` during `B210AwgnEngine::Start()`: asserts `SetGainDb(0.0)` occurred **before** `SetTxRate` and **before** `Tune(5240e6, +12e6)`, analog BW was widened to `46.2e6`, `SetGainDb(target_gain)` occurred only after startup settle when initially unmuted & active, and `effective_gain_db == 0.0` when started in `OFF`.
7. **`TestUdpJsonControlRoundTrip`:**
   - Binds `B210AwgnEngine` on `127.0.0.1:0` (ephemeral OS-assigned port retrieved via `GetCtrlPort()`), sends `status`, `set` (`mode=periodic, channel=36, gain_db=45, duty_pct=30`), `mute`, `unmute`, invalid JSON / invalid channel / over-limit gain (`ok == false`), `reset_stats`, and `stop` over real UDP sockets, verifying all ACK schemas and live `MockB210RadioSink` transitions (`5180e6` tune + `0.0 dB` gain on mute + restoration on unmute).
8. **`TestDeadmanWatchdogAndSignalHardMute`:**
   - Launches `B210AwgnEngine` with `watchdog_ms = 120`, sends active `set` (`mode=continuous, gain_db=50`), waits `~250 ms` without lease renewal, and asserts `watchdog_mutes >= 1`, `muted == true`, and final `MockB210RadioSink` gain == `0.0 dB`. Also tests immediate `RequestStop()` / hard mute leaving `effective_gain_db == 0.0` and writing valid `--stats-csv` and `--summary-json`.

### 6.2 Python Integration Test (`Test 16` in `python/tests/test_phase3_control_and_sdn.py`)
- **`test_b210_awgn_client_and_binary_udp_control` (`Test 16`):**
  1. Verifies `B210AwgnClient` against an ephemeral localhost UDP responder (or live compiled `build-x86_64/b210_awgn_generator --sink mock --ctrl-port <port> --quiet` subprocess when built): tests `status()`, `set_params(mode="ctmc", duty_pct=30.0, mean_on_ms=3.008, gain_db=42.0, channel=48, lease_ms=2000)`, `mute()`, `unmute()`, `reset_stats()`, `B210AwgnError` raised on server `{"ok": false, ...}` error replies/timeouts, and `stop()`.
  2. Verifies CLI subprocess `--help` and `--sink mock --duration-sec 0.25 --mode periodic --duty-pct 25 --stats-csv ... --summary-json ...` end-to-end exit `0` + CSV header + valid JSON summary schema when `build-x86_64/b210_awgn_generator` exists.
