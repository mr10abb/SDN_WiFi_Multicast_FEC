# Implementation Specification — App 2: `udp_rx_app` (+ `linux_diag_reader.hpp`, `mpegts_inspector.hpp`, and Root RT Hook)

**Document Version:** `1.0`  
**Target Directory:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/`  
**Phase:** Phase 1 — Non-SDN, Non-FEC Baseline (`App 2` completing `udp_tx_app` $\rightarrow$ Switch/AP $\rightarrow$ Pi 3B+ UEs $\rightarrow$ `udp_rx_app`), forward-compatible with Phases 2–3 (`fec_rx_decoder` $\rightarrow$ `udp_rx_app` over loopback)  
**Target Languages & Standards:** C++17 (`gnu++17` / `c++17`), IETF RFC 3550 (RTP + Appendix A.1 ROC + Sec. 6.4.1 Jitter), RFC 2250 (`PT=33`), ISO/IEC 13818-1 (MPEG-TS), ITU-T H.264 Annex-B, POSIX/Linux (`recvmsg`, `SO_TIMESTAMPNS`, `SO_RXQ_OVFL`, `IP_RECVTOS`, `adjtimex`, `SCHED_FIFO`)

---

## 1. Scope, Architectural Role, Root Privileges & Backwards-Compatible `udp_tx_app` Hook

### 1.1 Architectural Role Across Phases 1–3
`udp_rx_app` is an unmodified, standalone application-layer receiver and QoE/RF telemetry sink running on Raspberry Pi 3B+ (`64-bit aarch64`) UEs, Mininet virtual UEs, or localhost test harnesses:
- **Phase 1 (`N0` Non-SDN Non-FEC & `N4` Broadcom R7000 WMF M2U Baselines):**
  Binds to `0.0.0.0:<port>`, pins to `--iface wlan0`, issues kernel RFC 2236/3376 IGMPv2/v3 Join (`IP_ADD_MEMBERSHIP` for `--multicast-group 239.192.<flow_id>.1`), optionally forces Wi-Fi `power_save off`, receives raw wireless packets directly via `recvmsg()`, verifies integrity/latency/burst-loss/MPEG-TS Continuity Counters, and logs strictly to `/dev/shm/sdn_fec_testbed/`. Issues clean `IP_DROP_MEMBERSHIP` Leave on shutdown.
- **Phases 2–3 (`N1` Static FEC, `N2+` Smart-Tx, `Proposed SDN` `Mode 0`/`Mode 1`):**
  Binds to `127.0.0.1:<app_port>` (omitting `--multicast-group`), receiving clean `0 ms` systematic pass-through packets and deadline FEC-recovered packets emitted by local `fec_rx_decoder` with zero changes to `udp_rx_app`.
- **MPEG-TS / `ffmpeg` Unified Sink:** Automatically inspects both standard **RFC 2250 `RTP/MPEG-TS` (`PT=33`)** (`ffmpeg -f rtp_mpegts`) and **raw UDP `MPEG-TS`** (`ffmpeg -f mpegts`), optionally capturing stripped `188 B` TS files strictly to `/dev/shm/.../rx.ts` for post-run SSH retrieval & offline `PSNR`/`SSIM` computation, and optionally teeing TS datagrams to headless `ffmpeg` on loopback.

### 1.2 Root-Privileged Capabilities (With Automatic Unprivileged Fallback)
Running `udp_rx_app` (and `udp_tx_app`) as `root` on Pi 3B+ UEs and Mininet hosts enables four hardware-accuracy upgrades; every privileged call MUST inspect `errno` (`EPERM`/`EACCES`) and fall back gracefully to unprivileged alternatives with a single stderr notice so unprivileged `ctest` and desktop runs never fail:
1. **`SO_RCVBUFFORCE` / `SO_SNDBUFFORCE` (`CAP_NET_ADMIN`):** Allocates a full `8 MB` kernel socket buffer bypassing Linux's default `212 KB` `rmem_max` limit (eliminating user-space scheduling overflow drops during wireless bursts). Fallback: `SO_RCVBUF` / `SO_SNDBUF`.
2. **`SO_BINDTODEVICE` (`CAP_NET_RAW`):** Hard-binds the data socket strictly to `--iface` (e.g., `wlan0`) when `--bind-device on` or `auto` with `geteuid() == 0` and non-empty `--iface`. Prevents out-of-band `eth0` management/NTP links on Pi 3B+ from ever sending IGMP joins or leaking data packets. Fallback when unprivileged: `IP_MULTICAST_IF` / `ip_mreqn.imr_ifindex`.
3. **POSIX Real-Time Scheduling (`--rt-prio`, `--cpu-core`, `CAP_SYS_NICE` / `CAP_IPC_LOCK`):** When `rt_prio > 0`, calls `sched_setscheduler(0, SCHED_FIFO, ...)` and `mlockall(MCL_CURRENT | MCL_FUTURE)`; when `cpu_core >= 0`, calls `sched_setaffinity()`. Shrinks wake-up/pacing latency from ~1.2 ms (`SCHED_OTHER`) down to `< 50 µs`. Fallback: log non-fatal notice and continue.
4. **Pi 3B+ `brcmfmac` Wi-Fi Power-Save Disable (`--disable-wifi-ps`, `CAP_NET_ADMIN`):** On Raspberry Pi 3B+, Linux defaults `wlan0` to 802.11 Power Save Mode (`PSM = on`), causing `20–100 ms` sawtooth multicast latency spikes. With `--disable-wifi-ps` as `root`, invokes `iw dev <wifi_iface> set power_save off` cleanly via `fork`/`execvp` (`WIFEXITED` check) before starting reception.

### 1.3 Backwards-Compatible Root Upgrade to Existing App 1 (`udp_tx_app`)
Without altering any wire format, generator math, or existing CLI defaults:
- Add two shared CLI flags to `udp_tx_app.cpp` / `TxAppConfig`: `--rt-prio <0..90>` (default `0`) and `--cpu-core <-1..N>` (default `-1`), calling `ApplyRealtimeProcessTuning()` from shared `linux_diag_reader.hpp`.
- Upgrade `UdpTransportSender::Open()` in `udp_tx_engine.hpp` to attempt `SO_SNDBUFFORCE` first and fall back silently to `SO_SNDBUF` on `EPERM` (plus optional `SO_BINDTODEVICE` when `--bind-device on` and `--iface` is specified).
- Keep all **8/8 existing tests in `test_udp_tx_app.cpp` passing 100%**.

### 1.4 Workspace Hygiene Rule
Do NOT touch any file outside `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/`. Preserve `specs/`, `.venv/`, `third_party/libRaptorQ/`, and all existing validated App 1 logic.

---

## 2. Target File Layout (App 2 Additions & Shared Headers)

| File Path (relative to `physical_testbed/`) | Responsibility |
| :--- | :--- |
| `CMakeLists.txt` | Keep `udp_tx_app` & `test_udp_tx_app`; add targets `udp_rx_app` (`cpp/src/udp_rx_app.cpp`) and `test_udp_rx_app` (`cpp/tests/test_udp_rx_app.cpp`), registering `udp_rx_app_suite` in CTest. |
| `cpp/include/rtp_probe_wire.hpp` | Existing shared RFC 3550 + SD header contract. Add lightweight `TryParseRtpBaseHeader()` helper if helpful for generic `PT=33` `rtp_mpegts` header stripping (`12 + 4*CC + ext_bytes`). |
| `cpp/include/linux_diag_reader.hpp` | **Shared 1 Hz diagnostics & root tuning utility** (reused later by `fec_rx_decoder`): `HostDiagSnapshot`, `LinuxDiagReader`, `ParseProcNetWirelessText()` (pure testable helper), `ApplyRealtimeProcessTuning()`, `ConfigureWifiPowerSaveOff()`. |
| `cpp/include/mpegts_inspector.hpp` | ISO/IEC 13818-1 `188 B` MPEG-TS parser (`TEI`, per-PID `CC`, Null-PID `0x1FFF` exclusion, adaptation-field rules), ITU-T H.264 Annex-B NAL (`IDR 5` vs `Slice 1`) scanner, `/dev/shm` free-space-guarded `.ts` buffered writer, and optional UDP tee sender. |
| `cpp/include/udp_rx_engine.hpp` | `PayloadDetectMode`, `RxAppConfig`, `ValidateRxConfig()`, `AncillaryPacketMeta`, `UdpMulticastReceiver`, `SlidingSequenceTracker`, `VirtualBlockWindowTracker`, `FrameCompletionTracker`, `LatencyAndJitterEstimator`, `RxMetricsRecorder`, `UdpRxApplication`. |
| `cpp/src/udp_rx_app.cpp` | CLI argument parser, `SIGINT`/`SIGTERM` stop handler, `--help`/`--version`, executes `UdpRxApplication::Run()`. |
| `cpp/tests/test_udp_rx_app.cpp` | Automated C++17 test suite (**9 mandatory unit + live socket integration tests** registered with CTest). |

All classes live in `namespace sdn_testbed`.

---

## 3. Kernel `recvmsg()` Ancillary Metadata & Synchronized Time Measurement

### 3.1 Socket Configuration (`UdpMulticastReceiver::Open`)
1. Create `AF_INET`, `SOCK_DGRAM`, `IPPROTO_UDP` socket (`fcntl(O_NONBLOCK)` for batch draining with `poll()`).
2. Enable `SO_REUSEADDR = 1` (`SO_REUSEPORT = 1` if defined).
3. Request receive buffer: try `SO_RCVBUFFORCE` with `cfg.rcvbuf_bytes` (default `8388608`), falling back to `SO_RCVBUF` if `EPERM`/`ENOPROTOOPT`. Record actual granted buffer via `getsockopt(SO_RCVBUF)` (note Linux doubles `SO_RCVBUF` on `getsockopt`).
4. Bind interface: if `cfg.iface` is non-empty and `(cfg.bind_device == BindDeviceMode::ON || (cfg.bind_device == BindDeviceMode::AUTO && geteuid() == 0))`, call `setsockopt(SOL_SOCKET, SO_BINDTODEVICE, cfg.iface.c_str(), cfg.iface.size() + 1)` (ignoring `EPERM`/`ENODEV` in `AUTO` with warning, failing hard in `ON`).
5. Enable ancillary control messages on `SOL_SOCKET` / `IPPROTO_IP`:
   - `SO_TIMESTAMPNS = 1` (kernel nanosecond packet arrival timestamp, `CLOCK_REALTIME`)
   - `SO_RXQ_OVFL = 1` (exact cumulative kernel socket drop counter)
   - `IP_RECVTOS = 1` (`rx_tos` $\implies$ `rx_dscp = rx_tos >> 2`)
   - `IP_RECVTTL = 1` (`rx_ttl`)
   - `IP_PKTINFO = 1` (`in_pktinfo`)
6. `bind()` to `(cfg.listen_ip, cfg.listen_port)`. (Note: when receiving multicast `239.192.i.1`, bind to `0.0.0.0:<port>` or the multicast IP; defaulting `--listen-ip 0.0.0.0` works cleanly for both multicast and unicast/loopback!).
7. If `!cfg.multicast_group.empty()`: resolve `cfg.iface` via `if_nametoindex()` (or `inet_pton` IPv4) into `struct ip_mreqn`, issue `setsockopt(IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreqn, sizeof(mreqn))`. Store active membership so `Close()` cleanly issues `IP_DROP_MEMBERSHIP`!

### 3.2 Control Message Extraction (`UdpMulticastReceiver::RecvBatch / RecvOne`)
On each `recvmsg(fd, &msg, 0)` call (also sampling `uint64_t rx_mono_ns = NowMonotonicNs()` immediately upon return):
```cpp
struct AncillaryPacketMeta {
    uint64_t rx_kernel_realtime_ns = 0;  // From SCM_TIMESTAMPNS (fallback NowRealtimeNs())
    uint64_t rx_mono_ns = 0;             // Sampled at recvmsg() return for monotonic streams
    uint32_t sock_ovfl_drops = 0;        // Cumulative kernel SO_RXQ_OVFL drops
    uint32_t src_ipv4_host = 0;
    uint16_t src_port = 0;
    uint32_t dst_ipv4_host = 0;          // From IP_PKTINFO
    int ifindex = 0;                     // From IP_PKTINFO
    uint8_t rx_dscp = 0;                 // From IP_TOS cmsg (tos >> 2)
    uint8_t rx_ttl = 0;                  // From IP_TTL / IP_RECVTTL cmsg
    bool has_kernel_ts = false;
    bool has_ovfl = false;
    bool has_dscp = false;
    bool has_ttl = false;
};
```
**Important Linux `cmsg` detail:** Linux delivers `IP_TOS` as `cmsg_level == IPPROTO_IP && cmsg_type == IP_TOS` (1 byte `uint8_t`), `IP_TTL` as `cmsg_level == IPPROTO_IP && cmsg_type == IP_TTL` (4-byte `int`), `SO_TIMESTAMPNS` as `cmsg_level == SOL_SOCKET && cmsg_type == SCM_TIMESTAMPNS` (`struct timespec`), and `SO_RXQ_OVFL` as `cmsg_level == SOL_SOCKET && cmsg_type == SO_RXQ_OVFL` (`uint32_t`). Always validate `cmsg->cmsg_len >= CMSG_LEN(sizeof(T))` and `memcpy` out of `CMSG_DATA(cmsg)` for strict `aarch64` alignment safety!

### 3.3 True Synchronized One-Way Latency, Min-Adjusted Latency & RFC 3550 Jitter
When an incoming packet passes `ParseAndVerifyRtpProbeDatagram()` and `is_sd_extension == true`:
1. Select receiver clock matching sender's `EXT_FLAG_CLOCK_REALTIME` bit:
   ```cpp
   const bool sender_realtime = (pkt.ext_flags & EXT_FLAG_CLOCK_REALTIME) != 0U;
   const uint64_t rx_ns = sender_realtime ? meta.rx_kernel_realtime_ns : meta.rx_mono_ns;
   const int64_t raw_owd_ns = static_cast<int64_t>(rx_ns) - static_cast<int64_t>(pkt.tx_timestamp_ns);
   ```
   - With the user's network time server locking Pi 3B+ `CLOCK_REALTIME` to the x86 host (`sender_realtime == true`), `raw_owd_ns` equals the true end-to-end physical network + Wi-Fi + AP + kernel one-way delay!
   - With Mininet (`sender_realtime == false`), `rx_mono_ns - tx_timestamp_ns` gives exact nanosecond kernel-to-kernel one-way delay on the host!
2. Maintain **bounded reservoir / exact window vector** (store samples up to e.g. `200,000` values per run using `std::nth_element` on a scratch copy at finalize / interval flush, or exact interval + global summary vectors) for exact **`min`, `p50`, `p95`, `p99`, `max`, `mean`** of:
   - `one_way_us = raw_owd_ns / 1000.0`
   - `min_adj_latency_us = (raw_owd_ns - min_raw_owd_ns) / 1000.0` (computed across collected samples at finalize so minimum offset is known exactly $\ge 0$!).
3. **RFC 3550 Section 6.4.1 Inter-Arrival Jitter** (in 90 kHz RTP clock units, converted cleanly to microseconds `jitter_us = jitter_90khz * (1e6 / 90000.0)`):
   - Convert arrival `rx_ns` to 90 kHz ticks $R_i = (rx\_ns \cdot 90000) / 10^9$.
   - $D(i-1, i) = (R_i - R_{i-1}) - (S_i - S_{i-1})$ where $S_i = \text{pkt.rtp.rtp\_timestamp\_90khz}$ (using signed 32-bit wrap-safe diff `int32_t(S_i - S_{i-1})`).
   - Update $J \leftarrow J + (|D| - J) / 16.0$.

---

## 4. Exact Sequence, Gilbert–Elliott Burst, Virtual Block & Frame Algorithms

### 4.1 `SlidingSequenceTracker` ($W = 4096$-Packet Bitmap Window)
Handles arbitrary initial `seq32` (`first_seq32`), out-of-order MAC retries (e.g. Broadcom `N4` WMF), duplicates, and wrap-around:
1. If incoming packet has `X=0` bare `12 B` RTP (`!is_sd_extension`), extend its 16-bit `seq_lo16` to 32-bit `seq32` via **RFC 3550 Appendix A.1** (`cycles` rollover counter `uint32_t roc`: if `seq16 < max_seq_lo16` and `(max_seq_lo16 - seq16) > 32768`, increment `roc`; if `seq16 > max_seq_lo16` and `(seq16 - max_seq_lo16) > 32768` and `roc > 0`, treat as previous cycle).
2. On first packet: initialize `first_seq_ = seq32`, `max_seq_ = seq32`, `retired_next_ = seq32`, `window_bits_[seq32 % W] = {present=true, rx_ns=rx_ns}`, `unique_rx_ = 1`.
3. On subsequent packet `seq32`:
   - If `seq32 + W <= max_seq_`: too old (older than `max_seq_ - W`), increment `late_untracked_pkts_`, ignore bitmap update.
   - Else if `seq32 <= max_seq_`: check `window_bits_[seq32 % W]`:
     - If already present $\implies$ `duplicate_pkts_++`.
     - Else (`!present`): mark `present = true`, `unique_rx_++`, `out_of_order_pkts_++`, `max_reorder_dist_ = std::max(max_reorder_dist_, max_seq_ - seq32)`.
   - Else (`seq32 > max_seq_`):
     - While `retired_next_ + W <= seq32`: call `RetireSequenceSlot(retired_next_++)` (retires oldest slot, records `OK`/`LOST`, clears slot cleanly).
     - Initialize all intermediate slots `(max_seq_ + 1) .. (seq32 - 1)` with `{present = false, est_rx_ns = rx_ns}` so skipped sequences retire properly when the window advances!
     - Mark `window_bits_[seq32 % W] = {present = true, est_rx_ns = rx_ns}`, `max_seq_ = seq32`, `unique_rx_++`.
4. At `Finalize()`: call `RetireSequenceSlot(s)` for every remaining `s` from `retired_next_` through `max_seq_` inclusive!
5. **`RetireSequenceSlot(uint32_t s)` — Exact Burst-Run & 2-State Gilbert–Elliott Estimator:**
   - Let `bool ok = window_bits_[s % W].present; window_bits_[s % W].present = false;`.
   - Update transition counters against `prev_retired_ok_` (after first retired packet):
     - `(prev=true,  ok=true)  -> n_ok_to_ok++`
     - `(prev=true,  ok=false) -> n_ok_to_loss++`
     - `(prev=false, ok=true)  -> n_loss_to_ok++`
     - `(prev=false, ok=false) -> n_loss_to_loss++`
   - Update burst-loss runs:
     - If `!ok`: `lost_pkts_++`, `cur_loss_run_++`, `max_burst_loss_ = max(max_burst_loss_, cur_loss_run_)`.
     - If `ok` and `cur_loss_run_ > 0`: `total_loss_runs_++`, `sum_loss_run_lengths_ += cur_loss_run_`, `cur_loss_run_ = 0`.
   - Also forward `(ok, est_rx_ns)` into `VirtualBlockWindowTracker`!
6. Derived metrics:
   - `expected_pkts = unique_rx_ + lost_pkts_` (exact `max_seq_ - first_seq_ + 1` once finalized!)
   - `pkt_delivery_ratio = expected_pkts > 0 ? double(unique_rx_) / expected_pkts : 0.0`
   - `pre_fec_loss_rate = expected_pkts > 0 ? double(lost_pkts_) / expected_pkts : 0.0`
   - `b_max = max_burst_loss_`
   - `b_mean = total_loss_runs_ > 0 ? double(sum_loss_run_lengths_) / total_loss_runs_ : 0.0` (remember to close any trailing `cur_loss_run_ > 0` at `Finalize()`!)
   - `p_ok_to_loss = (n_ok_to_ok + n_ok_to_loss > 0) ? double(n_ok_to_loss) / (n_ok_to_ok + n_ok_to_loss) : 0.0`
   - `p_loss_to_loss = (n_loss_to_ok + n_loss_to_loss > 0) ? double(n_loss_to_loss) / (n_loss_to_ok + n_loss_to_loss) : 0.0`

### 4.2 `VirtualBlockWindowTracker` (`--block-window-ms 200`)
Bins retired `(ok, est_rx_ns)` events into non-overlapping time windows of length `block_window_ns = block_window_ms * 1e6`:
- For each closed window with $N_w \ge 1$ packets and $E_w$ lost packets:
  - Record erasure count $E_w$ and fraction $f_w = E_w / N_w$ into running Welford variance accumulators (`v_blk_count_var` over $E_w$, and `v_blk_frac_var` over $f_w$).
  - Gives direct real-channel ground truth for `Eq. 26` Beta-Binomial dispersion without needing FEC enabled!

### 4.3 `FrameCompletionTracker` (128-Slot Ring Buffer)
- Slots `FrameSlot slots_[128]` tracking `{bool active, uint32_t frame_id, uint8_t frag_count, bool is_keyframe, bool any_corrupt, uint16_t rx_unique_frags, std::array<uint64_t, 4> frag_bitmap /* 256 bits */}`.
- Indexing: look up existing active slot with `slot.frame_id == pkt.frame_id_24` (checking nearby `frame_id % 128`). If collision with an older active `frame_id`, **retire the old slot first**, then reset for the new `frame_id`.
- On receiving valid fragment `frag_idx < frag_count`: set bit `frag_idx` in 256-bit `frag_bitmap`; increment `rx_unique_frags` only if bit transitioned `0 -> 1`. Mark `any_corrupt |= corrupt`.
- When slot retires (on overwrite OR at `Finalize()`):
  - `frames_observed++`; if `rx_unique_frags == frag_count && !any_corrupt`, `frames_complete++`, else `frames_incomplete++`.
  - If `is_keyframe`: `keyframes_observed++`; if `rx_unique_frags == frag_count && !any_corrupt`, `keyframes_complete++`, else `keyframes_corrupted++`.

---

## 5. ISO/IEC 13818-1 MPEG-TS & H.264 NAL Inspector (`cpp/include/mpegts_inspector.hpp`)

### 5.1 Payload Auto-Detection (`PayloadDetectMode`)
1. `RTP_PROBE`: Pass all packets through `ParseAndVerifyRtpProbeDatagram()`.
2. `RTP_MPEGTS`: Require valid RFC 3550 v2 header (`(buf[0] >> 6) == 2`), compute header length (`12 + 4*CC + (X ? 4 + 4*ext_words : 0)`), inspect remainder as MPEG-TS.
3. `RAW_MPEGTS`: Require `len >= 188 && (len % 188 == 0) && buf[0] == 0x47`, inspect directly as MPEG-TS.
4. `AUTO` (default):
   - If `len >= 12 && (buf[0] >> 6) == 2`: parse RFC 3550 base header.
     - If `PT == 33` (`PT_MP2T`): handle as `RTP_MPEGTS` (also updating `SlidingSequenceTracker` via RTP `seq_lo16`!).
     - Else: handle as `RTP_PROBE` (`PT 96..99` or extension `0x5344`).
   - Else if `len >= 188 && (len % 188 == 0) && buf[0] == 0x47`: handle as `RAW_MPEGTS`.
   - Else: increment `unknown_format_pkts`.

### 5.2 Exact `188 B` MPEG-TS & H.264 NAL State Machine
Maintain flat `std::array<PidState, 8192> pid_states_` (zero heap allocations during packet loop!):
For each `188 B` TS packet `p`:
1. Increment `ts_pkts_total`.
2. Sync check: if `p[0] != 0x47`, increment `ts_sync_errors` and `continue`.
3. TEI check: if `(p[1] & 0x80U) != 0U`, increment `ts_tei_errors`.
4. `uint16_t pid = ((uint16_t(p[1] & 0x1FU) << 8) | p[2])`. If `pid == 0x1FFF` (Null stuffing PID), skip CC tracking (`continue`).
5. Adaptation field & CC check:
   - `uint8_t afc = (p[3] >> 4) & 0x03U;` (`has_adapt = (afc & 0x02U) != 0`, `has_payload = (afc & 0x01U) != 0`).
   - `uint8_t cc = p[3] & 0x0FU;`
   - Compute payload offset: if `has_adapt`: `uint8_t af_len = p[4];` check bounds `5 + af_len <= 188`, `discont = (af_len > 0) && ((p[5] & 0x80U) != 0U)`, `payload_off = 5 + af_len`. Else: `discont = false; payload_off = 4`.
   - Per ISO/IEC 13818-1 Sec. 2.4.3.3:
     - **Only packets with `has_payload` (`afc == 1 || afc == 3`) increment `CC`.** Adaptation-only (`afc == 2`) keeps `CC` unchanged and MUST NOT trigger a CC error!
     - If `has_payload`:
       - If `!pid_state.seen`: set `pid_state.seen = true; pid_state.last_cc = cc; pid_state.dup_count = 0; pid_state.cur_pid_corrupted = false;`.
       - Else if `discont`: set `pid_state.last_cc = cc; pid_state.dup_count = 0;`.
       - Else if `cc == pid_state.last_cc && pid_state.dup_count == 0`: increment `pid_state.dup_count`, `ts_dup_pkts++` (ISO allows at most 1 duplicate TS packet).
       - Else: `uint8_t expected = (pid_state.last_cc + 1U) & 0x0FU;`
         - If `cc != expected`:
           - `ts_cc_errors++`
           - `uint32_t gap = (static_cast<uint32_t>(cc) - static_cast<uint32_t>(expected)) & 0x0FU;` (if `gap == 0`, `16`)
           - `ts_cc_est_lost_pkts += gap`
           - Set `pid_state.cur_pid_corrupted = true;` (marks the active video access unit on this PID as having suffered loss until the next PES start / `pusi = (p[1] & 0x40) != 0`!).
         - Set `pid_state.last_cc = cc; pid_state.dup_count = 0;`.
6. **H.264 Annex-B NAL Scanner (`has_payload && payload_off < 188`):**
   - If `(p[1] & 0x40U) != 0U` (`payload_unit_start_indicator == 1`): reset `pid_state.cur_pid_corrupted = false` if no CC error occurred on *this* packet (i.e., check CC first, then update `cur_pid_corrupted`!).
   - Scan bytes `[payload_off .. 188)` using a tiny 3-byte rolling zero counter (`zero_run`) across TS packets on that PID to detect `0x00 0x00 0x01 <nal_header>`:
     - `uint8_t nal_type = nal_header & 0x1FU;`
     - `nal_type == 5` (IDR keyframe): `h264_idr_seen++`, and if `pid_state.cur_pid_corrupted` increment `h264_idr_corrupted++`.
     - `nal_type == 1` (non-IDR coded slice): `h264_non_idr_seen++`, and if `pid_state.cur_pid_corrupted` increment `h264_non_idr_corrupted++`.
7. **RAM-Disk `.ts` Writer (`--save-ts`) & Optional UDP Tee (`--tee-dst`):**
   - When `--save-ts <path>` is set, write aligned `188 B` TS bytes through a `64 KB` user-space buffer (`std::ofstream` / `FILE*` with `setvbuf(..., 65536)`). Every `1 MB` written, call `statvfs()` on its mountpoint (`statvfs` on `/dev/shm` or parent dir): if free space `< min_shm_free_mb` (default `32 MB`), pause further `.ts` writes (`shm_guard_triggered = true`, logging warning once) to guarantee `/dev/shm` never fills up and crashes the Pi!
   - When `--tee-dst <ip:port>` is set, forward the stripped `188 B`-aligned TS bytes via a non-blocking UDP socket.

---

## 6. 1 Hz Linux & Pi 3B+ Hardware Diagnostics Reader (`cpp/include/linux_diag_reader.hpp`)

Polled **strictly at CSV interval flushes** (default `1000 ms`, never in the hot packet loop!):

```cpp
struct HostDiagSnapshot {
    // Kernel NTP / Time Server Lock (adjtimex)
    bool ntp_valid = false;
    bool ntp_synced = false;          // (tx.status & STA_UNSYNC) == 0
    double ntp_offset_us = 0.0;       // Scaled us (ns->us if STA_NANO)
    double ntp_est_error_us = 0.0;    // tx.esterror
    double ntp_max_error_us = 0.0;    // tx.maxerror

    // Linux Wi-Fi stats (/proc/net/wireless + /sys/class/net + optional iw)
    bool wifi_stats_valid = false;
    double link_quality = 0.0;
    double rssi_dbm = 0.0;
    double noise_dbm = 0.0;
    uint64_t wifi_discard_nwid = 0;
    uint64_t wifi_discard_crypt = 0;
    uint64_t wifi_discard_frag = 0;
    uint64_t wifi_discard_retry = 0;
    uint64_t wifi_discard_misc = 0;
    uint64_t nic_rx_packets = 0;
    uint64_t nic_rx_dropped = 0;
    uint64_t nic_rx_crc_errors = 0;
    std::string bssid = "";
    uint32_t freq_mhz = 0;
    double rx_bitrate_mbps = 0.0;

    // Pi 3B+ / Host process health
    double app_cpu_pct = 0.0;         // Process user+sys CPU % over interval
    double soc_temp_c = 0.0;          // /sys/class/thermal/thermal_zone0/temp / 1000.0
    double cpu_freq_mhz = 0.0;        // scaling_cur_freq / 1000.0
    double shm_free_mb = 0.0;         // statvfs("/dev/shm") free MB
};
```

Also expose pure testable helpers:
- `bool ParseProcNetWirelessContent(const std::string& content, const std::string& iface, HostDiagSnapshot& out);` (tested directly in `TestLinuxDiagAndNtpReaderNonRootSafety` with a sample `/proc/net/wireless` string!)
- `bool ParseIwLinkOutput(const std::string& output, HostDiagSnapshot& out);` (parses `Connected to <bssid>`, `freq: <mhz>`, `rx bitrate: <mbps>`)
- `bool ApplyRealtimeProcessTuning(int rt_prio, int cpu_core, std::string& notice);` (safe non-fatal fallback if `EPERM`)
- `bool ConfigureWifiPowerSaveOff(const std::string& wifi_iface, std::string& notice);` (checks `/sys/class/net/<iface>/wireless` exists first; runs `iw dev <iface> set power_save off` safely without shell invocation via `fork`/`execvp`).

---

## 7. Main Event Loop (`UdpRxApplication::Run`)

```text
1. Validate RxAppConfig; determine active wifi_iface = !cfg.wifi_iface.empty() ? cfg.wifi_iface : cfg.iface.
2. Apply optional root tuning:
     a. If cfg.disable_wifi_ps && !wifi_iface.empty(): ConfigureWifiPowerSaveOff(wifi_iface, notice).
     b. If cfg.rt_prio > 0 || cfg.cpu_core >= 0: ApplyRealtimeProcessTuning(cfg.rt_prio, cfg.cpu_core, notice).
3. Open UdpMulticastReceiver(cfg) (logs SO_RCVBUF granted + SO_BINDTODEVICE + IGMP join status).
4. Init MpegTsInspector (optional --save-ts / --tee-dst), LinuxDiagReader, RxMetricsRecorder.
5. uint64_t t_proc_start_ns = NowMonotonicNs();
   uint64_t t_measure_start_ns = cfg.start_on_first_pkt ? 0 : t_proc_start_ns;
   uint64_t last_pkt_mono_ns = 0;
   uint64_t next_flush_ns = t_proc_start_ns + cfg.interval_ms * 1'000'000ULL;
6. Loop while (!stop_flag.load()):
     a. poll(&pfd, 1, 25 /*ms*/);
     b. Drain loop: while ((n = rx.RecvOne(...)) > 0):
          - If !first_pkt_seen: first_pkt_seen = true; if (cfg.start_on_first_pkt) t_measure_start_ns = meta.rx_mono_ns;
          - last_pkt_mono_ns = meta.rx_mono_ns;
          - Dispatch packet to RtpProbeAnalyzer / MpegTsInspector + LatencyAndJitterEstimator + RxMetricsRecorder.
          - If cfg.max_packets > 0 && total_rx_pkts >= cfg.max_packets: break.
     c. uint64_t now_ns = NowMonotonicNs();
     d. If !first_pkt_seen && cfg.max_wait_sec > 0 && (now_ns - t_proc_start_ns >= cfg.max_wait_sec * 1e9): break.
     e. If first_pkt_seen && cfg.duration_sec > 0 && (now_ns - t_measure_start_ns >= cfg.duration_sec * 1e9): break.
     f. If first_pkt_seen && cfg.idle_exit_ms > 0 && (now_ns - last_pkt_mono_ns >= cfg.idle_exit_ms * 1'000'000ULL): break.
     g. If now_ns >= next_flush_ns:
          - HostDiagSnapshot diag = diag_reader.Poll(now_ns);
          - metrics.FlushIntervalRow(now_ns, diag, ...);
          - next_flush_ns += cfg.interval_ms * 1'000'000ULL;
7. Finalize():
     - Retire remaining sliding sequence slots, virtual FEC window, and active frame slots.
     - Poll final LinuxDiagReader snapshot.
     - Compute exact quantiles (min, p50, p95, p99, max, mean) on one-way & min-adjusted latencies.
     - Flush final CSV row & optional --summary-json to /dev/shm/.
     - Flush/close MpegTsInspector --save-ts file and tee socket.
     - Close UdpMulticastReceiver (automatically calls IP_DROP_MEMBERSHIP!).
8. Print single-line summary banner (unless --quiet) and return 0.
```

---

## 8. Complete CLI Interface Specification (`udp_rx_app`)

| Flag | Type / Values | Default | Description |
| :--- | :--- | :--- | :--- |
| `--listen-ip` | IPv4 string | `0.0.0.0` | Local bind IP (`0.0.0.0` for multicast, `127.0.0.1` behind `fec_rx_decoder`) |
| `--listen-port` | `uint16` (`1..65535`) | `5001` | UDP port to bind |
| `--multicast-group` | IPv4 multicast string | `""` | Optional multicast group (`239.192.i.1`) to join/leave via `IP_ADD_MEMBERSHIP` |
| `--iface` | interface name or IP | `""` | Network interface (`wlan0` on Pi, `ue1-eth0` in Mininet) |
| `--wifi-iface` | interface name | `""` | Wireless interface for RF stats / `power_save off` (defaults to `--iface`) |
| `--bind-device` | `auto\|on\|off` | `auto` | Bind socket to `--iface` with `SO_BINDTODEVICE` (`auto` uses when root) |
| `--ue-id` | `uint16` (`1..65535`) | `1` | UE ID tag for logs and default `/dev/shm` filenames |
| `--flow-id` | `uint16` (`1..65535`) | `1` | Logical flow ID for logs and default `/dev/shm` filenames |
| `--mode` | `auto\|rtp_probe\|rtp_mpegts\|raw_mpegts` | `auto` | Payload inspection mode |
| `--verify-body` | flag | `false` | Verify full `SplitMix64` PRNG payload bytes (useful even with `--rtp-ext off`) |
| `--seed` | `uint64` | `0x123456789ABCDEF0` | Expected `SplitMix64` PRNG seed for `--verify-body` |
| `--expected-dscp` | `int` (`-1` or `0..63`) | `-1` (disabled) | Expected IPv4 DSCP; counts `dscp_bleach_count` when `rx_dscp != expected` |
| `--block-window-ms` | `uint32` (`>= 10`) | `200` | Virtual FEC block window size in ms for pre-FEC variance reporting |
| `--rcvbuf-bytes` | `int` (`>= 4096`) | `8388608` | Kernel socket receive buffer request (`SO_RCVBUFFORCE` fallback `SO_RCVBUF`) |
| `--rt-prio` | `int` (`0..90`) | `0` | Optional `SCHED_FIFO` real-time priority (`0` = default `SCHED_OTHER`) |
| `--cpu-core` | `int` (`-1..127`) | `-1` | Optional CPU core pin (`-1` = unpinned) |
| `--disable-wifi-ps` | flag | `false` | Run `iw dev <wifi_iface> set power_save off` if root + wireless iface |
| `--save-ts` | file path | `""` | Write stripped `188 B` MPEG-TS packets strictly to `/dev/shm/...` |
| `--min-shm-free-mb` | `uint32` (`>= 4`) | `32` | Pause `--save-ts` writes if `/dev/shm` free MB drops below threshold |
| `--tee-dst` | `ip:port` | `""` | Optional UDP target to forward stripped MPEG-TS packets |
| `--duration-sec` | `double` (`>= 0`) | `0.0` | Measurement duration (`0` = wait for `--idle-exit-ms`, `--max-packets`, or Ctrl-C) |
| `--start-on-first-pkt` | `0\|1` | `1` | Start `--duration-sec` countdown upon receiving first packet |
| `--max-wait-sec` | `double` (`>= 0`) | `60.0` | Abort cleanly if zero packets arrive within `max-wait-sec` (`0` = infinite) |
| `--idle-exit-ms` | `uint32` (`>= 0`) | `0` | Exit cleanly if no packet arrives for `N` ms after first packet (`0` = disabled) |
| `--max-packets` | `uint64` (`>= 0`) | `0` | Stop cleanly after receiving `N` packets (`0` = unlimited) |
| `--stats-csv` | path or `none` | auto `/dev/shm/...` | Interval telemetry CSV (default `/dev/shm/sdn_fec_testbed/udp_rx_ue<ue>_flow<flow>.csv`) |
| `--summary-json` | path | `""` | Optional final JSON summary output path |
| `--interval-ms` | `uint32` (`>= 50`) | `1000` | Interval CSV & 1 Hz host diag poll interval ms |
| `--quiet` | flag | `false` | Suppress stdout completion banner |
| `--version` | flag | — | Print `udp_rx_app 1.0.0` and exit `0` |
| `--help` | flag | — | Print help usage and exit `0` |

**Exit Codes:** `0` = clean completion / graceful `SIGINT`/`SIGTERM`, `1` = CLI/config validation error, `2` = socket bind / IGMP join / file error.

---

## 9. RAM-Disk Telemetry & Output Schemas (`/dev/shm`)

### 9.1 Periodic Interval CSV Schema
Exact CSV header row (`/dev/shm/sdn_fec_testbed/udp_rx_ue<ue>_flow<flow>.csv`):
```csv
interval_idx,elapsed_sec,rx_pkts,rx_udp_bytes,goodput_mbps,expected_pkts_cum,lost_pkts_cum,pdr_cum,dup_pkts_cum,ooo_pkts_cum,crc_errors_cum,sock_ovfl_drops,rx_dscp,dscp_bleach_cum,one_way_p50_us,one_way_p95_us,jitter_us,b_max,b_mean,ts_cc_errors_cum,h264_idr_corrupted_cum,ntp_synced,ntp_offset_us,rssi_dbm,noise_dbm,nic_rx_dropped,app_cpu_pct,soc_temp_c
```

### 9.2 Final Summary JSON Schema (`--summary-json`)
Must emit a valid JSON object containing:
```json
{
  "ue_id": 1,
  "flow_id": 1,
  "mode_detected": "rtp_probe",
  "listen_ip": "0.0.0.0",
  "listen_port": 5001,
  "multicast_group": "239.192.1.1",
  "iface": "wlan0",
  "bind_to_device_active": true,
  "rcvbuf_granted_bytes": 16777216,
  "elapsed_sec": 30.002,
  "total_rx_datagrams": 11398,
  "unique_rx_pkts": 11350,
  "expected_pkts": 11398,
  "lost_pkts": 48,
  "pkt_delivery_ratio": 0.995789,
  "pre_fec_loss_rate": 0.004211,
  "duplicate_pkts": 0,
  "out_of_order_pkts": 2,
  "max_reorder_dist": 1,
  "crc_errors": 0,
  "body_verify_errors": 0,
  "sock_ovfl_drops": 0,
  "goodput_mbps": 3.982,
  "frames_observed": 900,
  "frames_complete": 891,
  "frame_delivery_ratio": 0.990000,
  "keyframes_observed": 30,
  "keyframes_complete": 29,
  "keyframes_corrupted": 1,
  "b_max": 4,
  "b_mean": 2.4,
  "p_ok_to_loss": 0.0018,
  "p_loss_to_loss": 0.5833,
  "virtual_blk_windows": 150,
  "virtual_blk_erasure_count_var": 0.42,
  "last_rx_dscp": 32,
  "dscp_bleach_count": 0,
  "last_rx_ttl": 8,
  "one_way_us_min": 410.2,
  "one_way_us_p50": 620.5,
  "one_way_us_p95": 1180.0,
  "one_way_us_p99": 1950.4,
  "one_way_us_max": 3210.0,
  "min_adj_us_p50": 210.3,
  "min_adj_us_p95": 769.8,
  "min_adj_us_p99": 1540.2,
  "jitter_us": 145.6,
  "ts_pkts_total": 0,
  "ts_sync_errors": 0,
  "ts_tei_errors": 0,
  "ts_cc_errors": 0,
  "ts_cc_est_lost_pkts": 0,
  "ts_dup_pkts": 0,
  "h264_idr_seen": 0,
  "h264_idr_corrupted": 0,
  "h264_non_idr_seen": 0,
  "h264_non_idr_corrupted": 0,
  "shm_guard_triggered": false,
  "ntp_synced": true,
  "ntp_offset_us": 18.4,
  "ntp_est_error_us": 42.0,
  "rssi_dbm": -52.0,
  "noise_dbm": -92.0,
  "bssid": "aa:bb:cc:dd:ee:ff",
  "freq_mhz": 5180,
  "rx_bitrate_mbps": 433.3,
  "nic_rx_dropped": 0,
  "app_cpu_pct": 1.8,
  "soc_temp_c": 49.5,
  "cpu_freq_mhz": 1400.0,
  "shm_free_mb": 480.2
}
```

---

## 10. Mandatory Automated Unit & Integration Tests (`cpp/tests/test_udp_rx_app.cpp`)

All **9 self-contained tests** below MUST pass (`100% PASS`) under `ctest --output-on-failure`:

1. **`TestSlidingSequenceAndGilbertElliottBurstMath`**:
   - Drives `SlidingSequenceTracker` with sequences including a 1-packet single loss, a 5-packet burst loss, duplicates, and out-of-order arrivals (`seq 12` before `seq 10..11`). Calls `Finalize()`, asserting exact `unique_rx_pkts`, `lost_pkts`, `duplicate_pkts`, `out_of_order_pkts`, `max_reorder_dist == 2`, `b_max == 5`, `total_loss_runs == 2`, `b_mean == 3.0`, and exact `p_ok_to_loss` / `p_loss_to_loss`.
2. **`TestSeq16RolloverBareRtp`**:
   - Feeds `70,000` consecutive 16-bit sequence numbers (`start = 1000`, crossing `65535 -> 0` into cycle 1) using bare `X=0` RTP ROC tracking and verifies `unique_rx_pkts == 70000` and `lost_pkts == 0`.
3. **`TestFrameAndKeyframeCompletionTracker`**:
   - Feeds 6 frames (`frag_count = 4`, frames `#0` and `#3` marked `is_keyframe = true`) where 1 fragment of keyframe `#0` is omitted, 1 fragment of frame `#2` is marked corrupt (`bad_crc = true`), and frame `#4` arrives out of order. Calls `Finalize()`, asserting `frames_observed == 6`, `frames_complete == 4`, `keyframes_observed == 2`, `keyframes_complete == 1`, `keyframes_corrupted == 1`.
4. **`TestMpegTsContinuityCounterAndH264IdrInspector`**:
   - Synthesizes an RFC 2250 `12 B` `PT=33` RTP-wrapped stream containing valid `188 B` TS packets for PID `0x0100`:
     - Normal sequential packets with an H.264 Annex-B IDR start code (`00 00 01 65`),
     - Null PID `0x1FFF` stuffing packet,
     - Adaptation-only packet (`afc = 2`, same `CC` — must NOT trigger error!),
     - One valid duplicate TS packet (`afc = 1`, repeated `CC` — increments `ts_dup_pkts`, NOT `ts_cc_errors`),
     - Dropped 3 TS packets (`CC` jump of +4) followed immediately by H.264 IDR payload (`nal_type == 5`) and slice payload (`nal_type == 1`),
     - Also writes stripped TS to `/dev/shm/sdn_fec_testbed/test_rx_stripped.ts`.
   - Asserts `ts_cc_errors == 1`, `ts_cc_est_lost_pkts == 3`, `ts_dup_pkts == 1`, `h264_idr_seen >= 1`, `h264_idr_corrupted == 1`, and file size on `/dev/shm` is an exact non-zero multiple of `188`.
5. **`TestLinuxDiagAndNtpReaderNonRootSafety`**:
   - Verifies `ParseProcNetWirelessContent()` on a realistic `/proc/net/wireless` Pi 3B+ snippet (`wlan0: 0000 58. -52. -92. 0 0 0 0 12 0`) extracts `link_quality == 58`, `rssi_dbm == -52`, `noise_dbm == -92`, `wifi_discard_misc == 12`.
   - Verifies `ParseIwLinkOutput()` extracts BSSID, `freq_mhz == 5180`, `rx_bitrate_mbps == 433.3`.
   - Calls `LinuxDiagReader::Poll()` (`adjtimex`, `/proc/self/stat`, `statvfs("/dev/shm")`) and non-root `ApplyRealtimeProcessTuning()` verifying `shm_free_mb > 0` and zero crashes/throws.
6. **`TestAncillaryRecvmsgDscpTtlTimestamp`**:
   - Sends a UDP datagram over `127.0.0.1` with `IP_TOS = 0x80` (`DSCP 32`) and `IP_TTL = 11` into `UdpMulticastReceiver`; asserts `recvmsg()` reads `rx_dscp == 32`, `rx_ttl == 11`, `rx_kernel_realtime_ns > 0`, and `sock_ovfl_drops == 0`.
7. **`TestEndToEndCbrLiveTxToRx`**:
   - Spawns `UdpRxApplication` (`127.0.0.1:0` or ephemeral bound port, `--verify-body --expected-dscp 32 --idle-exit-ms 200`) on a worker thread and runs real `UdpTxApplication` (`CBR`, `5 Mbps`, `DSCP 32`, `CLOCK_REALTIME`, `0.25 s`).
   - Asserts `100%` delivery (`pkt_delivery_ratio == 1.0`), `0` CRC errors, `0` `SplitMix64` body errors, `dscp_bleach_count == 0`, `last_rx_dscp == 32`, `one_way_us_p99 < 20000.0`, and valid CSV + JSON files written in `/dev/shm/sdn_fec_testbed/`.
8. **`TestEndToEndVbrGopWithBurstDropProxy`**:
   - Launches an in-process localhost UDP proxy dropping an exact 4-packet consecutive burst once (`seq 10..13`) between `UdpTxApplication` (`VBR_VIDEO`, `fps=30`, `gop=10`, `iframe_ratio=4.0`, `duration_sec=0.35`) and `UdpRxApplication` (`--idle-exit-ms 200`).
   - Asserts `udp_rx_app` measures exact `lost_pkts == 4`, `b_max == 4`, `frames_incomplete >= 1`, and `virtual_blk_windows >= 1`.
9. **`TestMulticastJoinAndLeaveLoopback`**:
   - Joins `239.192.1.1` on `127.0.0.1` interface via `UdpRxApplication` and transmits `50` CBR packets via `UdpTxApplication` (`dst_ip=239.192.1.1`, `iface=127.0.0.1`, `mcast_loop=1`); asserts all `50` packets arrive cleanly and socket leaves group cleanly on exit.

---

## 11. Agent Acceptance Checklist

When the C++ implementation subagent executes this spec (using `Model: "flash"` since every component is fully specified):
1. Build native `x86_64` with zero errors and zero warnings (`-Wall -Wextra -Wpedantic`):
   ```bash
   cmake -S /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed \
         -B /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-x86_64 \
         -GNinja -DCMAKE_BUILD_TYPE=Release
   cmake --build /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-x86_64 -j16
   ```
2. Run full CTest suite (`udp_tx_app_suite` `8/8` + `udp_rx_app_suite` `9/9` = `100% PASS`):
   ```bash
   ctest --test-dir /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-x86_64 --output-on-failure -V
   ```
3. Cross-compile 64-bit `aarch64` Raspberry Pi 3B+ binaries (`0` errors, `0` warnings) & inspect ELF headers:
   ```bash
   cmake -S /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed \
         -B /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-aarch64 \
         -GNinja -DCMAKE_TOOLCHAIN_FILE=/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/toolchain-aarch64.cmake \
         -DCMAKE_BUILD_TYPE=Release
   cmake --build /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-aarch64 -j16
   file /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-aarch64/{udp_tx_app,udp_rx_app}
   ```
4. Live 2-process CLI loopback smoke test (`udp_tx_app` + `udp_rx_app` writing `/dev/shm` CSV & JSON, verifying `0` drops and valid `rx_dscp`).
