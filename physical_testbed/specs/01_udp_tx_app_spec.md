# Implementation Specification — App 1: `udp_tx_app` (RFC 3550 RTP Real-Time Traffic Generator)

**Document Version:** `1.0`  
**Target Directory:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/`  
**Phase:** Phase 1 — Non-SDN, Non-FEC Baseline (`App 1` of the `udp_tx_app` $\rightarrow$ Switch/AP $\rightarrow$ UEs $\rightarrow$ `udp_rx_app` pipeline)  
**Target Languages & Standards:** C++17 (`gnu++17` / `c++17`), IETF RFC 3550 (RTP + Header Extension), IETF RFC 2250 (`PT=33` compatibility), POSIX/Linux Sockets

---

## 1. Scope, Architectural Role & Clean-Slate Rules

### 1.1 Architectural Role Across Phases 1–3
`udp_tx_app` is an unmodified, standalone real-time UDP/RTP application traffic source designed to be completely decoupled from AL-FEC encoding, telemetry collection, and OpenFlow SDN control:
- **Phase 1 (`N0` Non-SDN Non-FEC Multicast Baseline):** Sends directly to multicast group `239.192.<flow_id>.1:<port>` across a legacy L2 switch and a COTS Wi-Fi AP (e.g., Netgear R7000 with Broadcom `wl wmf_bss_enable 0`).
- **Phase 1 (`N4` Broadcom WMF In-AP M2U Baseline):** Identical invocation of `udp_tx_app` sending to `239.192.<flow_id>.1:<port>`, while the R7000 converts the stream on the radio (`wl wmf_bss_enable 1`). `udp_tx_app` never maintains UE unicast lists.
- **Phase 2 (`N1` Static FEC Baseline) & Phase 3 (`N2+` Smart-Tx / `Proposed SDN` `Mode 0` & `Mode 1`):** Sends to local VNF ingress (`127.0.0.1:<vnf_in_port>`), where `fec_tx_labeller` treats each incoming UDP datagram as an opaque Application Data Unit (ADU), interchangeable 1-for-1 with stock `/usr/bin/ffmpeg -re -f rtp_mpegts ...`.

### 1.2 Clean-Slate Hygiene Rule for the Implementing Agent
Earlier interrupted draft files exist under `physical_testbed/cpp/` and `physical_testbed/build-*`. When implementing App 1 (`udp_tx_app`):
1. Remove old draft files in `physical_testbed/cpp/` and stale artifacts in `physical_testbed/build-x86_64/` and `physical_testbed/build-aarch64/` so only the approved clean Phase 1 App 1 files exist and build.
2. **Preserve** `physical_testbed/specs/`, `physical_testbed/.venv/`, and `physical_testbed/third_party/libRaptorQ/`.
3. **Never** create or modify files outside `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/`.

### 1.3 Dual Target Architectures
All C++17 source code must compile with zero errors and zero warnings (`-Wall -Wextra -Wpedantic`) on **both**:
1. **x86_64 Host (Ubuntu 24.04 Linux):** `/usr/bin/g++`, flags `-O3 -march=native`.
2. **64-bit ARM `aarch64` (Raspberry Pi 3B+, ARM Cortex-A53):** `/usr/bin/aarch64-linux-gnu-g++`, flags `-O3 -mcpu=cortex-a53`.

---

## 2. Target File Layout for App 1

| File Path (relative to `physical_testbed/`) | Responsibility |
| :--- | :--- |
| `CMakeLists.txt` | C++17 CMake config building `udp_tx_app` and `test_udp_tx_app`, registering `test_udp_tx_app` with `enable_testing()` / `add_test()`, structured cleanly to add `udp_rx_app` next. |
| `toolchain-aarch64.cmake` | CMake cross-compilation toolchain file selecting `/usr/bin/aarch64-linux-gnu-gcc` and `/usr/bin/aarch64-linux-gnu-g++`. |
| `cpp/include/rtp_probe_wire.hpp` | **Shared wire contract** (reused later by `udp_rx_app`): alignment-safe big-endian load/store helpers, IEEE 802.3 CRC-32 table & helper, `SplitMix64` PRNG body generator/verifier, `RtpHeaderView` / `RtpProbeMetadata`, `BuildRtpProbeDatagram()`, and `ParseAndVerifyRtpProbeDatagram()`. |
| `cpp/include/traffic_generators.hpp` | `TrafficProfile`, `RateAccountingMode`, `PacketPlan`, `ITrafficGenerator`, `CbrGenerator`, `VbrVideoGopGenerator`, `DigitalTwinGenerator`, `CsvTraceGenerator`, and `MakeTrafficGenerator()`. |
| `cpp/include/udp_tx_engine.hpp` | `ClockSource`, `TxAppConfig`, `ValidateTxConfig()`, `PayloadBuilder`, `AbsoluteDeadlinePacer`, `UdpTransportSender`, `TxIntervalStats`, `TxSummaryStats`, `TxMetricsRecorder`, `UdpTxApplication`. |
| `cpp/src/udp_tx_app.cpp` | CLI argument parser (`ParseCliArgs`), POSIX signal handlers (`SIGINT`, `SIGTERM`), help/version output, instantiates and executes `UdpTxApplication`. |
| `cpp/tests/test_udp_tx_app.cpp` | Automated C++ test suite (`8` self-contained unit + live socket tests registered with CTest). |

Namespace convention: put all shared testbed C++ classes in `namespace sdn_testbed`.

---

## 3. Exact Wire Protocol Specification (`cpp/include/rtp_probe_wire.hpp`)

### 3.1 Endianness and ARM `aarch64` Alignment Safety
- Every multi-byte wire integer is **big-endian (network byte order)**.
- All serialization and deserialization functions MUST operate directly on `uint8_t*` / `const uint8_t*` byte pointers using explicit bit-shifts (`WriteBe16`, `WriteBe24`, `WriteBe32`, `WriteBe64`, `ReadBe16`, `ReadBe24`, `ReadBe32`, `ReadBe64`). **Do NOT cast byte buffers to packed C structs with `reinterpret_cast`**, preventing unaligned memory faults or UB on `aarch64`.

### 3.2 Standard 12-Byte IETF RFC 3550 Fixed RTP Header (`Bytes 0..11`)

```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|V=2|P|X|  CC=0 |M|     PT      |       Sequence Number (lo16)  |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                     Timestamp (90 kHz clock)                  |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                 Synchronization Source (SSRC)                 |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

Exact field encoding:
- **`Byte 0`:** `(2U << 6) | (0U << 5) | ((has_ext ? 1U : 0U) << 4) | 0U`
  - `0x90` when `--rtp-ext on` (default, `36 B` total header).
  - `0x80` when `--rtp-ext off` (bare `12 B` RFC 3550 header).
- **`Byte 1`:** `((marker ? 1U : 0U) << 7) | (payload_type & 0x7FU)`
  - `marker` (`M`): `1` iff `frag_idx + 1 == frag_count` (marks the last packet of an application frame/ADU per RFC 3550 / RFC 6184); `0` otherwise.
  - `payload_type` (`PT`, 7-bit): defaults automatically by profile unless overridden with `--rtp-pt`:
    - `33` (`PT_MP2T`): RFC 2250 MPEG-2 Transport Stream
    - `96` (`PT_CBR_PROBE`): `TrafficProfile::CBR`
    - `97` (`PT_VBR_VIDEO_PROBE`): `TrafficProfile::VBR_VIDEO`
    - `98` (`PT_DIGITAL_TWIN_PROBE`): `TrafficProfile::DIGITAL_TWIN`
    - `99` (`PT_CSV_TRACE_PROBE`): `TrafficProfile::CSV_TRACE`
- **`Bytes 2..3` (`seq_lo16`):** `static_cast<uint16_t>(seq32 & 0xFFFFU)` (wraps cleanly mod $2^{16}$ per RFC 3550).
- **`Bytes 4..7` (`rtp_timestamp_90khz`):** `static_cast<uint32_t>((frame_rel_time_ns * 90000ULL) / 1000000000ULL)`. All fragments sharing the same `frame_id` MUST emit the exact same `rtp_timestamp_90khz`. Use `__uint128_t` (supported on both `x86_64` and `aarch64` GCC) for intermediate multiplication `(static_cast<unsigned __int128>(frame_rel_time_ns) * 90000ULL) / 1000000000ULL` to avoid 64-bit overflow on multi-day runs.
- **`Bytes 8..11` (`ssrc`):** `uint32_t`, defaults to `0x53440000U | static_cast<uint32_t>(flow_id)` (`flow_id` $\in [1, 65535]$), overrideable via `--ssrc <uint32>`.

### 3.3 Standard 24-Byte IETF RFC 3550 Section 5.3.1 Header Extension (`Bytes 12..35`, present iff `X == 1`)

```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|  Profile ID = 0x5344 ("SD")   |     Length = 5 (32-bit words) |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|       seq_hi16 (Word 0)       |   ext_flags   |   frag_idx    |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|               frame_id_24 (Word 1)            |  frag_count   |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                   tx_timestamp_ns [63..32] (Word 2)           |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                   tx_timestamp_ns [31..0]  (Word 3)           |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                        adu_crc32 (Word 4)                     |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

Exact byte layout (`Bytes 12..35`):
- **`Bytes 12..13`:** `ext_profile_id = 0x5344U` (`"SD"` measurement extension).
- **`Bytes 14..15`:** `ext_length_words = 5U` (`5` × 32-bit words = `20 B` body + `4 B` ext header = `24 B`; `12 + 24 = 36 B` total header `kRtpExtHeaderBytes = 36`).
- **`Bytes 16..17` (`Word 0 hi`):** `seq_hi16 = static_cast<uint16_t>((seq32 >> 16) & 0xFFFFU)` (receiver reconstructs non-wrapping `seq32 = (uint32_t(seq_hi16) << 16) | seq_lo16`).
- **`Byte 18` (`Word 0 byte 2`):** `ext_flags`:
  - Bit `0` (`0x01`, `EXT_FLAG_KEYFRAME`): `1` for keyframe / critical snapshot frames, else `0`.
  - Bit `1` (`0x02`, `EXT_FLAG_CLOCK_REALTIME`): `1` if `tx_timestamp_ns` is `CLOCK_REALTIME`, `0` if `CLOCK_MONOTONIC`.
  - Bit `2` (`0x04`, `EXT_FLAG_CRC32_ENABLED`): `1` if `adu_crc32` is computed, `0` if `--no-crc` is enabled (`adu_crc32 = 0`).
  - Bits `3..7`: reserved, must be `0`.
- **`Byte 19` (`Word 0 byte 3`):** `frag_idx` (`0 .. frag_count - 1`).
- **`Bytes 20..22` (`Word 1 [31..8]`):** `frame_id_24 = frame_id & 0x00FFFFFFU` (big-endian 24-bit unsigned integer).
- **`Byte 23` (`Word 1 [7..0]`):** `frag_count` (`1 .. 255`).
- **`Bytes 24..31` (`Words 2..3`):** `uint64_t tx_timestamp_ns` (8-byte aligned offset `24`, sampled immediately before `sendto()`).
- **`Bytes 32..35` (`Word 4`):** `uint32_t adu_crc32`:
  - Computed via standard IEEE 802.3 CRC-32 (`poly = 0xEDB88320U`, initial `0xFFFFFFFFU`, final `^ 0xFFFFFFFFU`, 256-entry lookup table) over **all bytes `[0 .. total_udp_bytes - 1]` of the complete datagram with bytes `32..35` temporarily zeroed (`0x00000000`)**.
  - Covers fixed RTP header, extension metadata, packet length (detecting truncation), and payload body simultaneously.

### 3.4 Deterministic High-Entropy Payload Body (`Bytes hdr_len .. total_udp_bytes - 1`)
Where `hdr_len = has_ext ? 36U : 12U`:
1. Initialize `SplitMix64` state:
   ```cpp
   uint64_t state = prng_seed ^ (static_cast<uint64_t>(ssrc) << 32) ^ static_cast<uint64_t>(seq32);
   ```
2. Advance function `NextSplitMix64(uint64_t& state)`:
   ```cpp
   state += 0x9E3779B97F4A7C15ULL;
   uint64_t z = state;
   z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
   z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
   return z ^ (z >> 31);
   ```
3. Starting at `offset = hdr_len`, write `NextSplitMix64(state)` as **8 big-endian bytes** while `offset + 8 <= total_udp_bytes`; for any final `rem = total_udp_bytes - offset` ($1 \dots 7$ bytes), draw one final `val = NextSplitMix64(state)` and write the top `rem` big-endian bytes: `out[offset + j] = static_cast<uint8_t>((val >> (56 - 8 * j)) & 0xFFU)`.
4. Provide matching `VerifySplitMix64Body(const uint8_t* buf, size_t total_len, size_t hdr_len, uint64_t prng_seed, uint32_t ssrc, uint32_t seq32)` so `udp_rx_app` and unit tests can validate body bit-exactness even in `X=0` bare `12 B` RTP mode.

### 3.5 Parsing & Verification Function (`ParseAndVerifyRtpProbeDatagram`)
Provide a structured parser struct `ParsedRtpProbePacket` and function returning `{enum class ParseStatus { OK, TOO_SHORT, INVALID_RTP_VERSION, BAD_EXTENSION_PROFILE, BAD_CRC32 }}` that:
1. Checks `len >= 12` and `(buf[0] >> 6) == 2`.
2. Parses `version`, `padding`, `has_ext`, `csrc_count`, `marker`, `payload_type`, `seq_lo16`, `rtp_timestamp_90khz`, `ssrc`.
3. If `has_ext == true`, checks `len >= 16`, reads `ext_profile_id` and `ext_length_words`; if `ext_profile_id == 0x5344` and `ext_length_words >= 5`, verifies `len >= 36`, extracts `seq32`, `ext_flags`, `frag_idx`, `frag_count`, `frame_id_24`, `tx_timestamp_ns`, `adu_crc32`, and if `(ext_flags & EXT_FLAG_CRC32_ENABLED)` verifies IEEE CRC-32 with bytes `32..35` masked to zero (`BAD_CRC32` on mismatch). (If `ext_profile_id != 0x5344`, parses generic RFC 3550 extension length `12 + 4 + 4 * ext_length_words` gracefully for future interoperability!).

---

## 4. Data Structures & Class Interfaces (`traffic_generators.hpp` & `udp_tx_engine.hpp`)

### 4.1 Enumerations & Value Structs
```cpp
namespace sdn_testbed {

enum class TrafficProfile : uint8_t {
    CBR = 0,
    VBR_VIDEO = 1,
    DIGITAL_TWIN = 2,
    CSV_TRACE = 3,
};

enum class ClockSource : uint8_t {
    MONOTONIC = 0,
    REALTIME = 1,
};

enum class RateAccountingMode : uint8_t {
    UDP_PAYLOAD = 0,  // Target rate matches exact UDP payload bytes
    IPV4_WIRE = 1,    // Adds 28 B/pkt (20 B IPv4 + 8 B UDP) to rate budgeting
};

struct PacketPlan {
    uint16_t udp_payload_bytes = 0;  // Full UDP payload size (hdr_len .. max_payload)
    uint64_t wait_after_ns = 0;      // Wait before sending the NEXT packet
    uint64_t frame_rel_time_ns = 0;  // Elapsed stream time of this frame_id (ns)
    uint32_t frame_id = 0;           // Application frame / message ID
    uint8_t frag_idx = 0;            // 0 .. frag_count - 1
    uint8_t frag_count = 1;          // 1 .. 255
    bool is_keyframe = false;        // I-frame / critical state snapshot
    bool end_of_stream = false;      // Set true by finite non-looping trace at EOF
};

struct TxAppConfig {
    // Destination & socket settings
    std::string dst_ip = "239.192.1.1";
    uint16_t dst_port = 5001;
    uint16_t flow_id = 1;
    uint32_t ssrc = 0;               // 0 => auto 0x53440000U | flow_id
    std::string iface = "";          // Empty => kernel default route; else IP_MULTICAST_IF
    uint8_t ttl = 8;
    bool mcast_loop = true;
    uint8_t dscp = 0;                // 0 => AC_BE; 32 (CS4) => AC_VI
    int sndbuf_bytes = 4 * 1024 * 1024;

    // RTP & payload settings
    bool rtp_ext = true;             // true => 36 B header; false => 12 B bare RTP
    int rtp_pt = -1;                 // -1 => auto by profile (96..99); else 0..127
    bool enable_crc32 = true;
    ClockSource clock_source = ClockSource::MONOTONIC;
    uint64_t prng_seed = 0x123456789ABCDEF0ULL;

    // Traffic generator settings
    TrafficProfile profile = TrafficProfile::CBR;
    RateAccountingMode rate_mode = RateAccountingMode::UDP_PAYLOAD;
    double rate_mbps = 4.0;
    double pps = 0.0;                // CBR override when > 0 (ignores rate_mbps)
    uint16_t pkt_bytes = 1316;       // CBR UDP payload bytes
    uint16_t max_payload = 1316;     // Fragmentation MTU cap for VBR / DigitalTwin / Trace

    // VBR Video GOP settings
    double fps = 30.0;
    uint32_t gop = 30;
    double iframe_ratio = 4.0;
    double pframe_jitter = 0.25;     // Relative uniform jitter delta_P in [0, 0.9]
    double frame_pacing_span = 0.70; // Spread intra-frame fragments across 0.70 * T_frame

    // Digital Twin settings
    double update_hz = 100.0;
    uint16_t min_bytes = 48;
    uint16_t max_bytes = 320;
    uint32_t snapshot_every = 50;
    uint16_t snapshot_bytes = 1200;

    // Trace replay settings
    std::string trace_csv = "";
    bool loop_trace = false;

    // Run duration & telemetry
    double duration_sec = 30.0;      // 0 => run until max_packets or SIGINT
    uint64_t max_packets = 0;        // 0 => unlimited within duration
    uint64_t max_catchup_ms = 50;    // Anti-burst pacing clamp
    std::string stats_csv = "";      // Empty => auto /dev/shm/sdn_fec_testbed/udp_tx_flow<id>.csv; "none" => disable
    std::string summary_json = "";   // Optional JSON output path (e.g. under /dev/shm)
    uint32_t interval_ms = 1000;
    bool quiet = false;
};
```

### 4.2 Config Validation Rules (`ValidateTxConfig(const TxAppConfig&, std::string& err)`)
Must reject invalid configs with clear error strings and exit code `1`:
1. Valid IPv4 address parse via `inet_pton(AF_INET, dst_ip.c_str(), ...)` and `dst_port >= 1`.
2. `flow_id >= 1`, `ttl >= 1`, `dscp <= 63`.
3. `hdr_len = rtp_ext ? 36 : 12`; `max_payload >= hdr_len` and `max_payload <= 65507`.
4. For `CBR`: `pkt_bytes >= hdr_len && pkt_bytes <= 65507`; either `pps > 0.0` or `rate_mbps > 0.0`.
5. For `VBR_VIDEO`: `rate_mbps > 0.0`, `fps > 0.0`, `gop >= 1`, `iframe_ratio >= 1.0`, `0.0 <= pframe_jitter < 1.0`, `0.0 <= frame_pacing_span <= 0.95`. Also verify a GOP I-frame doesn't exceed `255 * max_payload` (`err` if impossible at requested bitrate/fps).
6. For `DIGITAL_TWIN`: `update_hz > 0.0`, `min_bytes >= hdr_len`, `max_bytes >= min_bytes`, `max_bytes <= max_payload`, `snapshot_every >= 1`, `snapshot_bytes >= hdr_len && snapshot_bytes <= 255U * max_payload`.
7. For `CSV_TRACE`: `!trace_csv.empty()` and readable file with $\ge 1$ valid data row.
8. Resolved `ssrc = (cfg.ssrc != 0) ? cfg.ssrc : (0x53440000U | cfg.flow_id)`.
9. Resolved `rtp_pt`: if `cfg.rtp_pt < 0`, map profile `CBR->96, VBR_VIDEO->97, DIGITAL_TWIN->98, CSV_TRACE->99`; else require `0 <= cfg.rtp_pt <= 127`.

### 4.3 Class Interfaces
- **`class ITrafficGenerator`:**
  - `virtual ~ITrafficGenerator() = default;`
  - `virtual PacketPlan NextPacket(uint32_t seq32) = 0;`
  - `virtual const char* Name() const noexcept = 0;`
- **Concrete Classes:** `CbrGenerator`, `VbrVideoGopGenerator`, `DigitalTwinGenerator`, `CsvTraceGenerator`, created via `std::unique_ptr<ITrafficGenerator> MakeTrafficGenerator(const TxAppConfig&)`.
- **`class PayloadBuilder`:**
  - Owns `std::array<uint8_t, 65536> buf_{}` (zero hot-loop heap allocations).
  - Constructed from `(uint8_t payload_type, uint32_t ssrc, bool rtp_ext, bool enable_crc32, ClockSource clock, uint64_t prng_seed)`.
  - `size_t BuildDatagram(const PacketPlan& plan, uint32_t seq32, uint64_t tx_timestamp_ns, const uint8_t** out_ptr);`
- **`class AbsoluteDeadlinePacer`:**
  - `void Reset(uint64_t start_mono_ns, uint64_t max_catchup_ns);`
  - `uint64_t WaitUntilNextAndComputeLateness(uint64_t& deadline_ns);`
    - Calls `clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, nullptr)` looping on `EINTR`.
    - Measures `now_ns = NowMonotonicNs()`.
    - If `now_ns > deadline_ns + max_catchup_ns`, clamps `deadline_ns = now_ns` (anti-burst runaway protection after OS pause) and returns `now_ns - old_deadline_ns` as lateness.
- **`class UdpTransportSender`:**
  - `bool Open(const TxAppConfig& cfg, std::string& err);`
  - `bool Send(const uint8_t* data, size_t len, int& out_errno);`
  - `void Close();`
  - `int Fd() const noexcept;` (for testing `getsockopt(IP_TOS)` etc.).
  - `bool IsMulticast() const noexcept;`
  - Multicast interface binding (`IP_MULTICAST_IF`): if `!cfg.iface.empty()`, inspect via `inet_pton` first (if IPv4 literal, pass `struct in_addr` to `IP_MULTICAST_IF`; otherwise resolve interface index with `if_nametoindex(cfg.iface.c_str())` and pass `struct ip_mreqn` with `imr_ifindex`).
- **`class TxMetricsRecorder`:**
  - `bool Init(const std::string& stats_csv_path, uint32_t interval_ms, std::string& err);`
  - `void RecordPacket(const PacketPlan& plan, size_t udp_bytes, bool send_ok, uint64_t lateness_ns, uint64_t now_mono_ns);`
  - `void MaybeFlushInterval(uint64_t now_mono_ns);`
  - `TxSummaryStats Finalize(uint64_t elapsed_ns, const std::string& summary_json_path);`
- **`class UdpTxApplication`:**
  - `int Run(const TxAppConfig& cfg, std::atomic<bool>& stop_flag);`

---

## 5. Exact Algorithms & Equations for the 4 Traffic Generators

### 5.1 Helper: Exact Byte-Conserving Fragment Split (`SplitFrameIntoFragments`)
Given a target total frame UDP byte budget $B_{\text{udp}} \ge H$ (`hdr_len`, $12$ or $36$) and MTU cap $M = \text{max\_payload}$ ($M \ge \max(H + 1, 2H)$ preferred; works for any $M \ge H + 1$), define:
1. Compute number of fragments:
   $$F = \operatorname{clamp}\!\left(\left\lceil \frac{B_{\text{udp}}}{M} \right\rceil,\; 1,\; 255\right),$$
   and clamp $B_{\text{udp}} \leftarrow \operatorname{clamp}\!\left(B_{\text{udp}},\; F \cdot H,\; F \cdot M\right)$ so every fragment fits inside $[H, M]$.
2. Distribute $B_{\text{udp}}$ evenly across the $F$ fragments when balanced, OR emit full $M$-byte fragments except balancing the tail two fragments when remainder $< H$:
   - **Recommended simple invariant (guaranteed $H \le s_k \le M$ for every $k \in \{0,\dots,F-1\}$ and $\sum_k s_k = B_{\text{udp}}$):**
     Let $q = \lfloor B_{\text{udp}} / F \rfloor$ and $r = B_{\text{udp}} \bmod F$. Then fragment $k$ has:
     $$s_k = q + \mathbf{1}\{k < r\} \quad \forall k \in \{0,\dots,F-1\}.$$
   - Because $F \cdot H \le B_{\text{udp}} \le F \cdot M$, $H \le s_k \le M$ holds unconditionally! (Note: alternatively, full $M$-byte packets for $k < F-2$ and balancing only the last two packets also satisfies $H \le s_k \le M$; either is valid as long as $\sum s_k = B_{\text{udp}}$ and $s_k \in [H, M]$ — specify the full-$M$-prefix + safe-tail variant for realistic MPEG-TS/RTP MTU packing: fill $s_0 = \dots = s_{F-2} = M$, and if $s_{F-1} = B_{\text{udp}} - (F-1)M < H$, transfer $H - s_{F-1}$ bytes from $s_{F-2}$ to $s_{F-1}$ when $M \ge 2H$, otherwise fall back to $q + \mathbf{1}\{k<r\}$!).

### 5.2 Generator 1: `CbrGenerator`
- `udp_bytes = cfg.pkt_bytes`.
- Accounted bytes per packet:
  $$B_{\text{acct}} = \text{pkt\_bytes} + \mathbf{1}\{\text{rate\_mode} == \text{IPV4\_WIRE}\} \cdot 28.$$
- Exact wait between packets:
  - If `cfg.pps > 0`: $\Delta t_{\text{ns}} = \operatorname{llround}(10^9 / \text{pps})$.
  - Else: $\Delta t_{\text{ns}} = \operatorname{llround}\!\left(\frac{8 \cdot B_{\text{acct}} \cdot 10^9}{\text{rate\_mbps} \cdot 10^6}\right)$.
- Accumulate fractional nanoseconds using exact `double` / `__int128` Bresenham error accumulator (`accum_ns`) so integer rounding never introduces >1 ns/pkt drift!
- Emit `{pkt_bytes, wait_after_ns, frame_rel_time_ns = seq32 * delta_t_ns, frame_id = seq32, frag_idx = 0, frag_count = 1, is_keyframe = true}`.

### 5.3 Generator 2: `VbrVideoGopGenerator`
Simulates realistic constant-frame-rate VBR video (`fps`, GOP length $N_{\text{GOP}}$, I-frame ratio $\alpha_I = \text{iframe\_ratio} \ge 1$, P-frame jitter $\delta_P \in [0, 0.9]$):
- Frame period: $T_f = 10^9 / \text{fps}$ (ns).
- GOP total byte budget (at the UDP level first; or accounting $+28$ B/pkt in `IPV4_WIRE` mode):
  $$B_{\text{GOP,raw}} = \frac{\text{rate\_mbps} \cdot 10^6}{8} \cdot \frac{N_{\text{GOP}}}{\text{fps}}.$$
- Mean P-frame and I-frame sizes:
  $$\bar{B}_P = \frac{B_{\text{GOP,raw}}}{\alpha_I + N_{\text{GOP}} - 1}, \qquad \bar{B}_I = \alpha_I \bar{B}_P.$$
- When starting frame index $f = 0, 1, 2, \dots$:
  - `is_keyframe = (f % gop == 0)`.
  - If `is_keyframe`: raw target $B_{\text{target}} = \operatorname{llround}(\bar{B}_I)$, **and at the start of every GOP carry over zero-sum P-frame budget residual** (so multi-GOP average rate equals `rate_mbps` within $< 1\%$).
  - Else (`P-frame`): draw $u \sim U[1 - \delta_P, 1 + \delta_P]$ from `std::mt19937_64(seed + f)`, set $B_{\text{target}} = \operatorname{llround}(\bar{B}_P \cdot u)$.
  - In `IPV4_WIRE` mode: compute $F_{\text{est}} = \operatorname{clamp}(\lceil B_{\text{target}} / (M + 28)\rceil, 1, 255)$ and convert to UDP target $B_{\text{udp}} = \max(F_{\text{est}} H,\, B_{\text{target}} - 28 F_{\text{est}})$; in `UDP_PAYLOAD` mode: $B_{\text{udp}} = B_{\text{target}}$.
  - Split $B_{\text{udp}}$ via `SplitFrameIntoFragments` into fragments $k = 0 \dots F - 1$.
- **Intra-frame pacing (`wait_after_ns`):**
  - If $F == 1$: single packet waits exact frame interval `round_frame_end_ns - current_frame_start_ns`.
  - If $F > 1$: spread the first $F - 1$ waits uniformly across $\text{frame\_pacing\_span} \cdot T_f$ ($\Delta t_{\text{frag}} = \lfloor \frac{\text{frame\_pacing\_span} \cdot T_f}{F - 1} \rfloor$), and set the final fragment ($k = F - 1$) `wait_after_ns` so cumulative waits across the entire frame equal exact $T_f$ (via exact cumulative GOP clock `frame_end_ns - last_frag_time_ns`).

### 5.4 Generator 3: `DigitalTwinGenerator`
- Message index $f = 0, 1, 2, \dots$ emitted at fixed tick period $T_{\text{dt}} = 10^9 / \text{update\_hz}$:
  - Regular state delta ($f \bmod \text{snapshot\_every} \ne 0$): `is_keyframe = false`, draw integer UDP payload size uniformly in `[min_bytes, max_bytes]` using `std::mt19937_64(seed)`.
  - Full-state snapshot ($f \bmod \text{snapshot\_every} == 0$): `is_keyframe = true`, target UDP bytes `snapshot_bytes`, fragmented via `SplitFrameIntoFragments` across `max_payload` with fragments paced evenly over $0.5 \cdot T_{\text{dt}}$ and final gap completing exact $T_{\text{dt}}$.

### 5.5 Generator 4: `CsvTraceGenerator`
- Reads text CSV skipping blank lines, `#` comments, and optional header row starting with non-digit characters (`delta_us,...`).
- Row columns: `delta_us,payload_bytes[,frame_id[,is_keyframe]]` (4th col defaults to `0`, 3rd col defaults to row index).
- If `payload_bytes > max_payload`, automatically fragments via `SplitFrameIntoFragments` keeping all fragments of the row inside `delta_us` before the next trace row begins.
- At EOF: if `loop_trace == true`, wrap back to row `0`; else return `PacketPlan{.end_of_stream = true}` on next `NextPacket` after finishing the final row's fragments cleanly.

---

## 6. Main Execution Algorithm (`UdpTxApplication::Run`)

```text
1. Resolve & validate TxAppConfig.
2. Open UdpTransportSender(cfg); allocate PayloadBuilder; instantiate ITrafficGenerator; initialize TxMetricsRecorder (auto-create parent dir in /dev/shm if needed).
3. t_start_mono = NowMonotonicNs(); next_deadline_ns = t_start_mono; pacer.Reset(t_start_mono, cfg.max_catchup_ms * 1'000'000ULL).
4. uint64_t end_mono_ns = (cfg.duration_sec > 0) ? t_start_mono + llround(cfg.duration_sec * 1e9) : UINT64_MAX;
5. uint32_t seq32 = 0; uint64_t sent_pkts = 0;
6. Loop while (!stop_flag.load()):
     a. If cfg.max_packets > 0 && sent_pkts >= cfg.max_packets: break.
     b. PacketPlan plan = gen->NextPacket(seq32).
     c. If plan.end_of_stream: break.
     d. If next_deadline_ns >= end_mono_ns: break.
     e. uint64_t lateness_ns = pacer.WaitUntilNextAndComputeLateness(next_deadline_ns).
     f. If stop_flag.load(): break.
     g. uint64_t tx_ts_ns = (cfg.clock_source == MONOTONIC) ? NowMonotonicNs() : NowRealtimeNs().
     h. size_t pkt_len = builder.BuildDatagram(plan, seq32, tx_ts_ns, &pkt_ptr).
     i. bool ok = sender.Send(pkt_ptr, pkt_len, last_errno).
     j. uint64_t now_mono = NowMonotonicNs().
     k. metrics.RecordPacket(plan, pkt_len, ok, lateness_ns, now_mono).
     l. metrics.MaybeFlushInterval(now_mono).
     m. next_deadline_ns += plan.wait_after_ns; ++seq32; ++sent_pkts.
7. metrics.Finalize(NowMonotonicNs() - t_start_mono, cfg.summary_json).
8. Close socket cleanly and return 0.
```

---

## 7. Complete CLI Specification (`udp_tx_app`)

| Flag | Type / Values | Default | Description |
| :--- | :--- | :--- | :--- |
| `--dst-ip` | IPv4 string | `239.192.1.1` | Target multicast group or unicast VNF IP |
| `--dst-port` | `uint16` (`1..65535`) | `5001` | Target UDP destination port |
| `--flow-id` | `uint16` (`1..65535`) | `1` | Logical stream ID (sets default SSRC `0x53440000 \| flow_id` and default CSV filename) |
| `--ssrc` | `uint32` | `0` (auto) | Explicit RTP 32-bit SSRC override |
| `--profile` | `cbr\|vbr_video\|digital_twin\|trace` | `cbr` | Traffic generator strategy |
| `--rate-mbps` | `double` (`> 0`) | `4.0` | Target bitrate in Mbps (`CBR` and `VBR_VIDEO`) |
| `--rate-mode` | `udp\|ipv4` | `udp` | `udp` (`UDP_PAYLOAD`) or `ipv4` (`IPV4_WIRE`, `+28 B/pkt`) |
| `--pps` | `double` (`>= 0`) | `0` | Explicit packets/sec override (`CBR` only) |
| `--pkt-bytes` | `uint16` (`hdr..65507`) | `1316` | UDP payload bytes per packet (`CBR`) |
| `--max-payload` | `uint16` (`hdr..65507`) | `1316` | Max UDP fragment size (`VBR_VIDEO`, `DIGITAL_TWIN`, `TRACE`) |
| `--fps` | `double` (`> 0`) | `30.0` | Video frame rate (`VBR_VIDEO`) |
| `--gop` | `uint32` (`>= 1`) | `30` | Frames per GOP (`VBR_VIDEO`) |
| `--iframe-ratio` | `double` (`>= 1.0`) | `4.0` | I-frame / mean P-frame byte ratio (`VBR_VIDEO`) |
| `--pframe-jitter` | `double` (`0.0..0.9`) | `0.25` | Relative uniform frame-size jitter (`VBR_VIDEO`) |
| `--frame-pacing` | `double` (`0.0..0.95`) | `0.70` | Fraction of frame interval over which multi-fragment packets spread |
| `--update-hz` | `double` (`> 0`) | `100.0` | Telemetry tick rate Hz (`DIGITAL_TWIN`) |
| `--min-bytes` | `uint16` (`>= hdr`) | `48` | Minimum regular update size (`DIGITAL_TWIN`) |
| `--max-bytes` | `uint16` (`>= min_bytes`) | `320` | Maximum regular update size (`DIGITAL_TWIN`) |
| `--snapshot-every` | `uint32` (`>= 1`) | `50` | Full-state snapshot period in updates (`DIGITAL_TWIN`) |
| `--snapshot-bytes` | `uint16` (`>= hdr`) | `1200` | Full-state snapshot size (`DIGITAL_TWIN`) |
| `--trace-csv` | file path | `""` | Input trace CSV path (`TRACE`) |
| `--loop-trace` | flag | `false` | Loop trace CSV until duration/max-packets ends |
| `--rtp-ext` | `on\|off` | `on` | `on` = `36 B` RFC 3550 + SD extension; `off` = `12 B` bare RFC 3550 |
| `--rtp-pt` | `int` (`-1` or `0..127`) | `-1` (auto) | Override RTP 7-bit payload type (`33` for RFC 2250 MP2T) |
| `--no-crc` | flag | `false` | Disable per-packet CRC-32 computation in `36 B` extension |
| `--clock` | `monotonic\|realtime` | `monotonic` | Clock stamped into `tx_timestamp_ns` |
| `--seed` | `uint64` | `0x123456789ABCDEF0` | PRNG seed for GOP/DigitalTwin sizing & `SplitMix64` body |
| `--duration-sec` | `double` (`>= 0`) | `30.0` | Run duration in seconds (`0` = unlimited until Ctrl-C / `--max-packets`) |
| `--max-packets` | `uint64` (`>= 0`) | `0` | Max packets to send (`0` = unlimited) |
| `--iface` | interface name or IP | `""` | Outgoing multicast interface (`IP_MULTICAST_IF`) |
| `--ttl` | `uint8` (`1..255`) | `8` | Multicast IP TTL (`IP_MULTICAST_TTL`) |
| `--mcast-loop` | `0\|1` | `1` | Kernel multicast loopback flag (`IP_MULTICAST_LOOP`) |
| `--dscp` | `uint8` (`0..63`) | `0` | IPv4 DSCP value (`32` = `CS4` / WMM `AC_VI`, maps to `IP_TOS = dscp << 2`) |
| `--sndbuf-bytes` | `int` (`>= 4096`) | `4194304` | Socket `SO_SNDBUF` request |
| `--stats-csv` | path or `none` | auto `/dev/shm/...` | Periodic RAM-disk CSV log path |
| `--summary-json` | path | `""` | Optional final JSON summary path |
| `--interval-ms` | `uint32` (`>= 50`) | `1000` | CSV flush interval in ms |
| `--quiet` | flag | `false` | Suppress stdout completion banner |
| `--help` | flag | — | Print help usage and exit `0` |

**Exit Codes:** `0` = clean completion / `SIGINT` or `SIGTERM` graceful stop, `1` = CLI parse / validation failure, `2` = socket creation / I/O setup failure.

---

## 8. RAM-Disk Telemetry & Output Schema (`/dev/shm`)

- Default CSV path when `--stats-csv` is omitted: `/dev/shm/sdn_fec_testbed/udp_tx_flow<flow_id>.csv`. Automatically create parent directories via `std::filesystem::create_directories` (using `std::error_code`). Never write live logs to SD card / root FS by default.
- Exact CSV header row:
  ```csv
  interval_idx,elapsed_sec,interval_pkts,interval_udp_bytes,interval_mbps,cum_pkts,cum_udp_bytes,cum_frames,cum_keyframes,send_errors,max_pacing_lateness_us
  ```
- Optional `--summary-json` schema (single JSON object):
  ```json
  {
    "flow_id": 1,
    "ssrc": "0x53440001",
    "profile": "cbr",
    "dst_ip": "239.192.1.1",
    "dst_port": 5001,
    "rtp_ext": true,
    "rtp_pt": 96,
    "elapsed_sec": 30.001,
    "total_pkts": 11398,
    "total_udp_bytes": 14999768,
    "total_frames": 11398,
    "total_keyframes": 11398,
    "avg_udp_mbps": 3.9998,
    "send_errors": 0,
    "max_pacing_lateness_us": 412.3
  }
  ```

---

## 9. CMake & Cross-Compilation Build Configuration

- **`toolchain-aarch64.cmake`:**
  ```cmake
  set(CMAKE_SYSTEM_NAME Linux)
  set(CMAKE_SYSTEM_PROCESSOR aarch64)
  set(CMAKE_C_COMPILER /usr/bin/aarch64-linux-gnu-gcc)
  set(CMAKE_CXX_COMPILER /usr/bin/aarch64-linux-gnu-g++)
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
  ```
- **`CMakeLists.txt`:**
  - `cmake_minimum_required(VERSION 3.20)`
  - `project(sdn_wifi_multicast_fec_testbed LANGUAGES CXX)`
  - `set(CMAKE_CXX_STANDARD 17)`, `set(CMAKE_CXX_STANDARD_REQUIRED ON)`, `set(CMAKE_CXX_EXTENSIONS OFF)`
  - Arch flags: if `CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64"` add `-O3 -mcpu=cortex-a53 -Wall -Wextra -Wpedantic`, else `-O3 -march=native -Wall -Wextra -Wpedantic`.
  - Targets: `udp_tx_app` (`cpp/src/udp_tx_app.cpp`), `test_udp_tx_app` (`cpp/tests/test_udp_tx_app.cpp`), `find_package(Threads REQUIRED)`, `target_include_directories(... cpp/include)`.
  - `enable_testing()` and `add_test(NAME udp_tx_app_suite COMMAND test_udp_tx_app)`.

---

## 10. Mandatory Automated Unit & Integration Tests (`test_udp_tx_app.cpp`)

All **8 tests** below MUST execute and pass (`100% PASS`) under `ctest --output-on-failure`:

1. **`TestRfc3550WireLayoutHexVector`**:
   - Builds a `64 B` datagram (`seq32 = 0x00010002`, `flow_id = 1`, `frame_id = 0x000042`, `frag_idx = 1`, `frag_count = 2`, `marker = true`, `PT = 97`, `is_keyframe = true`, `CLOCK_MONOTONIC`, `tx_timestamp_ns = 1234567890123ULL`, `frame_rel_time_ns = 1000000000ULL` $\implies$ `rtp_ts = 90000`).
   - Asserts exact bytes: `buf[0] == 0x90`, `buf[1] == (0x80 | 97)`, `ReadBe16(buf+2) == 0x0002`, `ReadBe32(buf+4) == 90000`, `ReadBe32(buf+8) == 0x53440001`, `ReadBe16(buf+12) == 0x5344`, `ReadBe16(buf+14) == 5`, `ReadBe16(buf+16) == 0x0001`, `buf[18] == (0x01 | 0x04)`, `buf[19] == 1`, `ReadBe32(buf+20) == 0x00004202`, `ReadBe64(buf+24) == 1234567890123ULL`, and `ParseAndVerifyRtpProbeDatagram(...) == ParseStatus::OK`.
   - Also verifies `rtp_ext = false` emits `12 B` header with `buf[0] == 0x80`.

2. **`TestCrc32AndSplitMix64Integrity`**:
   - Verifies IEEE CRC-32 matches known standard check value (`CRC32("123456789") == 0xCBF43926U`).
   - Verifies flipping any bit at byte `0` (RTP fixed header), byte `19` (`frag_idx`), byte `24` (`tx_timestamp_ns`), or last payload byte causes `ParseAndVerifyRtpProbeDatagram` to return `BAD_CRC32`.
   - Verifies `VerifySplitMix64Body` succeeds for payload lengths `12, 36, 37, 64, 1316, 1472`.

3. **`TestSeq32RolloverAcross65536`**:
   - Verifies `seq32 = 65535, 65536, 65537, 131075` serialize into `seq_lo16` / `seq_hi16` and parse back identically.

4. **`TestCbrGeneratorAccuracy`**:
   - Runs `CbrGenerator` for `2000` packets in both `UDP_PAYLOAD` and `IPV4_WIRE` modes (`4.0 Mbps`, `1316 B`); checks exact packet sizes and verifies average theoretical rate from cumulative `wait_after_ns` is within `< 1e-5` relative error.

5. **`TestVbrVideoGopGeneratorBitrateAndFragments`**:
   - Simulates `300` frames (`10` GOPs at `6.0 Mbps`, `30 fps`, `gop = 30`, `iframe_ratio = 4.0`, `max_payload = 1316`); asserts every packet size is in `[36, 1316]`, `M=1` iff final fragment of frame, all fragments of a frame share identical `frame_id`, `frag_count`, `is_keyframe`, and `rtp_timestamp_90khz`, I-frame starts every 30th frame, and overall mean bitrate matches `6.0 Mbps` within `±1.5%`.

6. **`TestDigitalTwinAndCsvTraceGenerators`**:
   - Verifies `DigitalTwinGenerator` emits small updates (`48..320 B`, `frag_count == 1`, `is_keyframe == false`) and periodic fragmented snapshots (`1200 B` across `max_payload = 500 B`, `frag_count == 3`, `is_keyframe == true`).
   - Writes a temporary 3-row trace file in `/dev/shm/sdn_fec_testbed/test_trace.csv` (with a `2500 B` row requiring multi-packet fragmentation at `max_payload = 1000`), tests both `loop_trace = false` (`end_of_stream == true` after row 3) and `loop_trace = true`.

7. **`TestLiveUdpLoopbackAndDscpSocket`**:
   - Binds an unprivileged IPv4 loopback receiver socket on `127.0.0.1:0` (OS-assigned ephemeral port).
   - Runs `UdpTxApplication` with `dst_ip = "127.0.0.1"`, `dscp = 32`, `rate_mbps = 5.0`, `duration_sec = 0.25`, `--stats-csv /dev/shm/sdn_fec_testbed/test_udp_tx_live.csv`, `--summary-json /dev/shm/sdn_fec_testbed/test_udp_tx_live.json`.
   - Asserts `getsockopt(IPPROTO_IP, IP_TOS)` on sender socket equals `32 << 2 == 0x80` (`DSCP CS4`), received packets pass `ParseAndVerifyRtpProbeDatagram == OK` and `VerifySplitMix64Body == true` (`100%`), `seq32` is strictly monotonic with zero gaps over loopback, and both CSV & JSON files exist in `/dev/shm` and parse cleanly.

8. **`TestMulticastSocketConfig`**:
   - Opens `UdpTransportSender` pointing to `239.192.1.1:5001` (`ttl = 8`, `mcast_loop = false`, `dscp = 32`) without root privileges and verifies `Open()` succeeds and `IP_MULTICAST_TTL` / `IP_MULTICAST_LOOP` / `IP_TOS` socket options read back correctly via `getsockopt()`.

---

## 11. Agent Acceptance Checklist

When the C++ implementation subagent later executes this specification, it must run and report all outputs for:
1. Clean `x86_64` configure & Release build:
   ```bash
   cmake -S /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed \
         -B /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-x86_64 \
         -GNinja -DCMAKE_BUILD_TYPE=Release
   cmake --build /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-x86_64 -j16
   ```
2. Automated test suite:
   ```bash
   ctest --test-dir /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-x86_64 --output-on-failure
   ```
3. Clean 64-bit Pi 3B+ `aarch64` cross-compile & ELF check:
   ```bash
   cmake -S /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed \
         -B /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-aarch64 \
         -GNinja -DCMAKE_TOOLCHAIN_FILE=/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/toolchain-aarch64.cmake \
         -DCMAKE_BUILD_TYPE=Release
   cmake --build /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-aarch64 -j16
   file /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-aarch64/udp_tx_app
   ```
4. Live CLI smoke run check (`--help` + 0.5 s localhost smoke test to `/dev/shm/`).
