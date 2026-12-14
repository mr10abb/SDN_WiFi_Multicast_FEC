# Implementation Specification — Phase 2: IETF FECFRAME (`RFC 6363/6681/6865/6330`), Native Partial-Capable `RaptorQ` & `RS_256`, Dual Feedback (`RFC 3611 RTCP XR` + Compact ET-UDP), `fec_tx_labeller`, `fec_rx_decoder`, Wireshark `sdn_al_fec.lua`, & Static-FEC Mininet (`N1`)

**Document Version:** `2.0` (Upgraded with IETF FECFRAME `4 B` Trailer, `3 B` `ADUI`, Vandermonde+Cauchy RS, & Dual `RFC 3611 RTCP XR` / Compact `14 B–40 B` Feedback)  
**Target Directory:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/`  
**Phase:** Phase 2 — Non-SDN Static AL-FEC (`N1`), forward-compatible with Phase 3 (`N2+` & Proposed Wired-SDN `Mode 0`/`Mode 1`)  
**Target Architectures:** Host `x86_64` (`/usr/bin/g++`, `-O3 -march=native`) & Raspberry Pi 3B+ `64-bit aarch64` (`/usr/bin/aarch64-linux-gnu-g++`, `-O3 -mcpu=cortex-a53`), C++17 (`-Wall -Wextra -Wpedantic`)

---

## 1. Scope, `libRaptorQ` Audit & IETF Standards Architecture

### 1.1 Source-Code Audit of Vendored `libRaptorQ` (Why We Build Our Own Native RFC 6330 Engine)
Inspection of `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/third_party/libRaptorQ/` proved that `libRaptorQ` is strictly **all-or-nothing**:
1. `Decoder.hpp` (lines 149–150): `if (received_repair.size() < mask.get_holes()) return false;` aborts immediately with `0` recovered symbols whenever total received symbols $< K$, even when low-degree LT equations determine several missing packets!
2. `Precode_Matrix_solver.cpp` (lines 60–65, 398): aborts with empty matrix if Phase 1/2 sees `rank < u` ($\operatorname{rank}(A_{\text{rx}}) < L$).
3. `libRaptorQ` allocates `Bitmask` using `sizeof(size_t)` bytes instead of bits and re-builds the $L \times L$ precode matrix from scratch on every block.

Therefore, production binaries (`fec_tx_labeller`, `fec_rx_decoder`) link **zero** external FEC libraries and run our own native C++17 IETF RFC 6330 engine (`raptorq_rfc6330.{hpp,cpp}`) featuring:
- Exact RFC 6330 Section 5 systematic encoding + Phase 1–5 inactivation decoding,
- **$\mathrm{GF}(2^8)$ Gauss–Jordan Reduced Row-Echelon Form (`RREF`) Subspace-Projection Partial Decoder** (`--partial-decode on|off`, default `on`) salvaging every uniquely spanned erased source symbol when $r < m$ or $\operatorname{rank}(A_{\text{rx}}) < L$,
- **16-entry LRU Precode Matrix Cache** keyed by $K$, and
- **CTest Two-Way Oracle Proof:** `test_fec_codecs` compiles `third_party/libRaptorQ` *solely inside the test suite* to verify bit-exact two-way interoperability (`native encode -> libRaptorQ decode` AND `libRaptorQ encode -> native decode`) plus tests where our RREF partial solver recovers erased symbols while `libRaptorQ` returns `false`.

### 1.2 Full IETF & IEEE Standards Compliance Matrix
1. **RFC 6363 / RFC 6681 (*FECFRAME & RaptorQ Schemes*):** `4-byte` appended `Explicit Source FEC Payload ID` trailer on unmodified systematic source packets (`239.192.<i>.1`), `6-byte` `Repair FEC Payload ID` (`SBN|ESI|SBL`) + `2-byte` RFC 6363 `FSSI` on repair packets (`239.192.<i>.2`), and `3-octet ADUI` framing (`F | L | ADU | Pad`).
2. **RFC 6865 / RFC 5510 (*Reed–Solomon for FECFRAME*):** Over $\mathrm{GF}(2^8)$ (`0x11D`), supporting **both** standard systematic **Vandermonde** (`rfc6865_vandermonde`, default) and fast **Cauchy** (`cauchy`), plus `Eq. 11` interleaved sub-blocks ($B_{\text{sub}} = \lceil (K+R)/255 \rceil$) when $N > 255$.
3. **RFC 8085 (*UDP Usage Guidelines*, BCP 145) & RFC 8084 (*Circuit Breakers*, BCP 208):** Paced transmission (`CausalInterleavedPacer`), no-fragmentation MTU check (`L_adu + 4 <= 1472`, `IP_PMTUDISC_DONT`), and circuit-breaker headroom/lease hooks.
4. **RFC 8325 & RFC 4594:** `DSCP 32` (`CS4`, `IP_TOS = 0x80`) $\rightarrow$ 802.11 `UP 4` $\rightarrow$ WMM `AC_VI`.
5. **Dual Uplink Telemetry (`--feedback-mode off | compact_et_udp | rfc3611_rtcp_xr`):** Implements **both** standards-track **IETF RFC 3550 + RFC 3611 Compound RTCP XR (`96 B`, `RR + SDES + XR BT=7`)** AND our **802.11 OFDM-aligned Compact ET-UDP (`14 B` quiet heartbeat @ `15 s` & `40 B` diagnostic @ `1 s` / `0.5 s`)** so direct airtime & QoE comparisons can run identically on the physical testbed!

---

## 2. Target File Layout & Agent Model Assignment

| File Path (relative to `physical_testbed/`) | Stage / Model | Responsibility |
| :--- | :---: | :--- |
| `cpp/include/al_fec_wire.hpp` | `2A / pro` | Wire packers/parsers: RFC 6363/6681 `4 B` source trailer, `8 B` repair header (`6 B` Format A + `2 B` FSSI), RFC 6681/6865 `3 B` `ADUI`, compact `14 B`/`40 B` `UeTelemetryReportHeader`, `96 B` Compound `RFC 3550 RR + SDES + RFC 3611 XR BT=7` report, `8 B` `:9102` `NorthboundCapControlHeader`, RFC 1071 raw IPv4/UDP builder, and `2 B` loopback shim. |
| `cpp/include/gf256_math.hpp` | `2A / pro` | $\mathrm{GF}(2^8)$ (`0x11D`) `exp[512]`, `log[256]`, `inv[256]`, `mul[256][256]` + `uint64_t` `Gf256AddRow` & `Gf256MulAddRow`. |
| `cpp/include/gf256_rs_codec.hpp`, `cpp/src/gf256_rs_codec.cpp` | `2A / pro` | Both `rfc6865_vandermonde` (systematic $G = [I_K \mid V_{\text{top}}^{-1} V_{\text{bot}}]$ with 16-entry $K$-cache) and `cauchy` `RS_256`, plus $N > 255$ interleaved sub-blocks with independent sub-block partial recovery. |
| `cpp/include/raptorq_rfc6330_tables.hpp`, `cpp/include/raptorq_rfc6330.hpp`, `cpp/src/raptorq_rfc6330.cpp` | `2A / pro` | Native C++17 IETF RFC 6330 RaptorQ encoder + LRU precode cache + Phase 1–5 inactivation solver + $\mathrm{GF}(2^8)$ RREF partial-recovery subspace projection (`--partial-decode on|off`). |
| `cpp/include/option_b_vbr3_codec.hpp` | `2A / pro` | `OptionBDispatcher` (`AUTO` EWMA hysteresis $\Delta N_{\text{hyst}} = 15$ around $N=255$, `HARD_RS_256`, `HARD_RQ`, `Eq. 15`) + unified RFC 6681/6865 `AduiBlockCodec` (`1`-pkt-per-sym AND `VBR-3` fixed `T` chunking + `m_pack` coalescing). |
| `cpp/tests/test_fec_codecs.cpp` | `2A / pro` | 8 rigorous tests (linking `third_party/libRaptorQ` ONLY here as gold-standard RFC 6330 interop & partial-recovery comparison oracle). |
| `cpp/include/fec_tx_engine.hpp`, `cpp/src/fec_tx_labeller.cpp` | `2B / flash` | App 3: UDP ADU ingress, block accumulator, `Option B` + `ADUI`/`VBR-3`, `CausalInterleavedPacer`, `:9102` listener, and `static_nonsdn`/`n2plus_nonsdn`/`sdn_raw_cidr`/`udp_loopback_shim` emitter. |
| `cpp/include/fec_rx_engine.hpp`, `cpp/src/fec_rx_decoder.cpp` | `2B / flash` | App 4: Joins `(239.192.i.1, 239.192.i.2)`, **`0 ms` systematic trailer-strip pass-through**, early/deadline full+partial decode, and `--feedback-mode off\|compact_et_udp\|rfc3611_rtcp_xr`. |
| `cpp/tests/test_fec_pipeline.cpp` | `2B / flash` | 5 live socket integration tests (`0 ms` pass-through, `RS_256` & `RaptorQ` burst recovery, partial decode, `VBR-3`, live `/usr/bin/ffmpeg` `PT=33` MPEG-TS recovery + telemetry mode checks). |
| `CMakeLists.txt` | `2A+2B` | Adds `sdn_fec_codecs`, `test_fec_codecs` (`2A`), then `fec_tx_labeller`, `fec_rx_decoder`, `test_fec_pipeline` (`2B`). |
| `wireshark/sdn_al_fec.lua`, `wireshark/install_wireshark_plugin.sh` | `2B / flash` | Dissects `4 B` source trailer + inner `sdn_rtp`, `8 B` repair header, `14 B/40 B` compact ET-UDP on `:9100`, routes `96 B` `RFC 3611 RTCP XR` on `:9100` to Wireshark native `rtcp` dissector, and `:9102` cap header. |
| `python/topology_config.py`, `python/mininet_fabric.py`, `scripts/run_phase2_static_fec.py`, `python/tests/test_phase2_static_fec.py` | `2B / flash` | Dual VNF placement (`colocated_tx` on `h_tx` OR `dedicated_vnf_host` `h_vnf` `10.1.0.20`), `N0` vs `N1` Mininet runner, and 5 `pytest` tests + Wireshark `.pcap` sample check. |

---

## 3. Exact Wire Formats (`cpp/include/al_fec_wire.hpp`)

All integers are big-endian (network byte order) via shift helpers (zero packed-struct pointer casts).

### 3.1 RFC 6363 / RFC 6681 Format A Source Packet (`239.192.<flow_id>.1`)
**Source packet wire layout (`L_adu + 4` bytes total):**
```text
 0                              L_adu - 1  L_adu .. L_adu+1   L_adu+2 .. L_adu+3
+----------------------------------------+------------------+-------------------+
| Unmodified ADU (e.g. RFC 3550 RTP pkt) |   SBN (16 bits)  |   ESI (16 bits)   |
+----------------------------------------+------------------+-------------------+
                                          |<-- RFC 6681 Format A Source ID (4B)->|
```
- `SBN = static_cast<uint16_t>(block_id & 0xFFFFU)`
- `ESI`: Starting symbol index (`0 .. K_sym - 1`) of this ADU's `ADUI` inside the source block. (In standard 1-ADU-per-symbol mode, `ESI = adu_idx`; in `VBR-3` chunked mode, `ESI` is the exact starting chunk index $\sum_{q < \text{adu}} s[q]$!).
- Because bytes `0 .. L_adu - 1` remain **100% untouched**, `fec_tx_labeller` strips/ignores nothing on byte 0 and `fec_rx_decoder` forwards `buf[0 .. pkt_len - 4]` immediately (`0 ms` hold) to `127.0.0.1:<app_port>`, where `udp_rx_app` and Wireshark see an unmodified RFC 3550 RTP / MPEG-TS datagram!
- **RFC 8085 MTU Check:** Require `L_adu + 4 <= 1472` on standard Ethernet (`1500` MTU), enabling `IP_PMTUDISC_DONT`.

### 3.2 RFC 6363 / RFC 6681 `3-Octet ADUI` & Block Serialization
Per RFC 6681 Sec. 8.1.1 and RFC 6865 Sec. 4.2, every source ADU $i$ (`flow_id` $F$, payload length $L_i$, bytes $A_i$) inside a block maps to a canonical `ADUI` byte segment:
```text
[Byte 0: uint8(flow_id & 0xFF)] || [Bytes 1..2: uint16(L_i)] || [ADU bytes (L_i B)] || [0x00 zero-pad up to s_i * T bytes]
```
where:
- **Standard Packet-Per-Symbol Mode (`vbr3_sym_bytes == 0`):** Choose $T = \max_{i=0}^{K-1}(L_i + 3)$ (so $s_i = 1$ symbol per ADU and `ESI = i`). When ADU $i$ arrives via the systematic stream, `fec_rx_decoder` locally builds its row `[flow_id_lo8, hi(L_i), lo(L_i), ADU_i..., zeros]`; when ADU $i^*$ is **lost** and row $i^*$ is recovered (full or partial RREF!), reading `[flow_id, L_{i*}]` at bytes `0..2` yields exact bit-for-bit original ADU length `L_{i*}`!
- **`VBR-3` Fixed-Symbol Chunked Mode (`vbr3_sym_bytes > 0`, e.g. `160 B`, `Eq. 18`):** Fixed $T = \text{vbr3\_sym\_bytes}$. ADU $i$ occupies $s_i = \lceil (3 + L_i) / T \rceil$ consecutive source symbols `[ESI_i .. ESI_i + s_i - 1]`. Note that because each arriving source packet carries its exact starting symbol `ESI_i` in its `4 B` Source FEC Payload ID trailer, even out-of-order ADU arrivals map cleanly into exact symbol rows `ESI_i .. ESI_i + s_i - 1` without ambiguity! At block decode (full or partial), scan every completed ADUI run `[flow, len, payload]` whose entire byte span $3 + L$ is recovered and emit any ADU not already delivered by `0 ms` pass-through!

### 3.3 RFC 6681 Format A + RFC 6363 FSSI Repair Packet (`239.192.<flow_id>.2`)
**Repair packet header (`8 bytes` total: `6 B` RFC 6681 Format A Repair FEC Payload ID + `2 B` FSSI):**
```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|         SBN (16 bits)         |     Start Repair ESI (16b)    |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|         SBL = K_sym (16b)     |Sid|   Symbol Size T (14 bits) |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                G * T Packed Repair Symbol Bytes               |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```
- `SBN (16b)`: `uint16(block_id & 0xFFFF)`
- `ESI (16b)`: Starting encoding symbol ID ($\ge K_{\text{sym}}$; for packed repair packets containing $G = \text{m\_pack} \ge 1$ consecutive symbols, this is the first repair symbol's `ESI`, and symbols occupy `ESI, ESI+1, ..., ESI+G-1`).
- `SBL (16b)`: `K_sym` ($1 \dots 56403$ total source symbols in block).
- `Sid (2b)` (`bits 15..14` of word 1): FEC Scheme ID: `0 = RFC 6865 Vandermonde RS_256`, `1 = RFC 6681/6330 RaptorQ`, `2 = Cauchy RS_256`.
- `T (14b)` (`bits 13..0` of word 1): Symbol width in bytes ($1 \dots 16383$). Number of packed symbols is exact: $G = (\text{udp\_len} - 8) / T \ge 1$ (validating `(udp_len - 8) % T == 0` and `(udp_len > 8)`!).
- Note on Virtual Source Layer Stamping (`--tx-mode sdn_raw_cidr`): For OpenFlow `Algorithm 1` CIDR pruning, virtual source IP `10.254.<flow_id>.<layer_id - 1>` is stamped in the IPv4 header (outside this 8-byte repair header). Inside `2 B` `--tx-mode udp_loopback_shim`, prefix `[is_repair (1B), layer_idx_0based (1B)]`.

### 3.4 Dual Uplink Feedback Formats (`UDP :9100`, Self-Describing on Byte 1)
`fec_rx_decoder` supports `--feedback-mode off | compact_et_udp | rfc3611_rtcp_xr`:
1. **`compact_et_udp` (`14 B` Heartbeat / `16 + 24*F B` Diagnostic):**
   - `byte0 & 0x8F == 0x83`: **`14 B` Quiet Heartbeat** (`byte0`, `pad`, `ue_id (u16)`, `ap_id (u16)`, `report_seq (u16)`, `flow_bitmap (u32)`, `rssi_dbm_x100 (i16)`).
   - `byte0 & 0x8F == 0x03`: **`40 B` Diagnostic (`F=1`)**: `16 B` base (`byte0`, `frag_idx`, `num_frags`, `num_flows`, `ue_id`, `ap_id`, `report_seq`, `snr_db_x100`, `rssi_dbm_x100`, `flow_bitmap_lo16`) + `24 B` item (`flow_id`, `pre_fec_loss_permille`, `failed_blocks`, `observed_blocks`, `obs_sys_pkts`, `erased_sys_pkts`, `max_burst_run`, `mean_burst_run_x100`, `min_symbol_surplus_x10`, `block_erasure_var_x10000`, `active_codec_id`, `rx_max_layer_seen`, `rx_repair_pkts_obs`, `recovered_blocks`).
2. **`rfc3611_rtcp_xr` (Genuine `96-byte` RFC 3550 + RFC 3611 Compound RTCP Packet):**
   Valid `(byte0 & 0xC0) == 0x80` AND `byte1 == 201` (`PT=201 RR`):
   - **Packet 1 (`32 B` — RFC 3550 `RR` Sec. 6.4.2):** `0x81`, `PT=201`, `length=7` (8 × 32-bit words), `sender_ssrc = 0x53450000 | ue_id`, 1 Report Block for `source_ssrc = 0x53440000 | flow_id` (`fraction_lost (8b)`, `cum_lost (24b)`, `ext_high_seq (32b)`, `jitter_90k (32b)`, `lsr=0`, `dlsr=0`).
   - **Packet 2 (`20 B` — RFC 3550 `SDES CNAME` Sec. 6.5):** `0x81`, `PT=202`, `length=4`, `sender_ssrc`, chunk item `type=1 (CNAME)`, string `"ue<id>@ap<ap>"` zero-padded inside 12 B (`+ 0x00 END`), exact multiple of 4 bytes.
   - **Packet 3 (`44 B` — RFC 3611 `XR` with `BT=7` VoIP Metrics Report Block):** `0x80`, `PT=207`, `length=10` (11 × 32-bit words), `sender_ssrc`, then `BT=7` block (`BT=7`, `reserved=0`, `block_length=8`, `source_ssrc`, `loss_rate = min(255, round(l_hat * 256))`, `discard_rate = min(255, round(e_hat * 256))`, `burst_density`, `gap_density`, `burst_duration_ms (u16)`, `gap_duration_ms (u16)`, `round_trip_delay=0 (u16)`, `end_system_delay=0 (u16)`, `signal_level = int8(clamp(round(rssi_dbm), -127, 0))`, `noise_level = int8(clamp(round(noise_dbm), -127, 0))`, remaining RFC 3611 BT=7 `RERL/Gmin/R/MOS/JB` fields set to standard `127` / `0` defaults).
3. **`NorthboundCapControlHeader` (`8 B`, `UDP :9102`):** `magic = 0x4E42`, `flow_id (u16)`, `capped_repair_layers (u16, 0xFFFF = GATE_SOURCE)`, `tx_headroom (u16)`.

---

## 4. Codec Engines (`gf256_rs_codec.*`, `raptorq_rfc6330.*`, `option_b_vbr3_codec.hpp`)

### 4.1 Hardware SIMD $\mathrm{GF}(2^8)$ (`AVX2` + `ARM64 NEON`) & `RS_256` (`gf256_math.hpp`, `gf256_rs_codec.{hpp,cpp}`)
- Over $\mathrm{GF}(2^8)$ (`0x11D`), precompute 16-byte aligned 8 KB split-nibble lookup tables `tbl_lo[alpha][0..15]` and `tbl_hi[alpha][0..15]` (`alpha * x == tbl_lo[alpha][x & 0xF] ^ tbl_hi[alpha][x >> 4]`) powering three hot-loop vector primitives (`Gf256AddRow`, `Gf256MulAddRow`, `Gf256MulRow`, plus scalar reference checks):
  - **`x86_64 AVX2` (`#if defined(__AVX2__)`, `-mavx2`):** 256-bit `vpxor` (`64 B/iter` unrolled) and `_mm256_broadcastsi128_si256` + `_mm256_shuffle_epi8` (`vpshufb`) 32-byte parallel nibble lookups.
  - **`aarch64 Pi 3B+ NEON` (`#elif defined(__ARM_NEON) || defined(__aarch64__)`, `-mcpu=cortex-a53`):** 128-bit `veorq_u8` (`32 B/iter` unrolled) and ARMv8 `vqtbl1q_u8` (`tbl`) 16-byte parallel nibble lookups.
- Both `RS_256` AND `RaptorQ` (encoding, `HDPC`, LT generation, inactivation `D` updates, and Stage 2 RREF elimination) route ALL symbol-row arithmetic through these SIMD primitives (with fast `alpha == 0` skip and `alpha == 1` pure-XOR dispatch).
- **RS Matrices:**
  - **`RsMatrixType::RFC6865_VANDERMONDE` (default):** Build $(K_{\text{sub}} + R_{\text{sub}}) \times K_{\text{sub}}$ Vandermonde matrix $V_{i,j} = \alpha_i^j$ where $\alpha_0 = 0$, $\alpha_i = g^{i-1}$ ($g=2 \in \mathrm{GF}(2^8)$). Invert top $K_{\text{sub}} \times K_{\text{sub}}$ block $V_{\text{top}}$ once (cached by `K_sub` in 16-entry LRU!) to form exact systematic parity matrix $P = V_{\text{bot}} V_{\text{top}}^{-1}$ ($R_{\text{sub}} \times K_{\text{sub}}$), satisfying **every $K_{\text{sub}} \times K_{\text{sub}}$ submatrix of $[I_K; P]$ is invertible (exact MDS)**!
  - **`RsMatrixType::CAUCHY`:** Systematic Cauchy matrix $P_{r,s} = \operatorname{GfInv}((K_{\text{sub}} + r) \oplus s)$.
- **Interleaved Sub-Block Splitting ($N = K + R > 255$, `Eq. 11`):** Partition source symbols $0 \dots K-1$ round-robin into $B_{\text{sub}} = \lceil (K+R)/255 \rceil$ independent sub-blocks (`sym s -> sub_block s % B_sub`), encode/decode each sub-block independently, and when `allow_partial_decode == true`, recover all sub-blocks with $\ge K_b$ received symbols even if another sub-block fails!

### 4.2 Native Partial-Capable IETF RFC 6330 `RaptorQ` (`raptorq_rfc6330.{hpp,cpp}`)
1. **Standard Compliance:** Implement full RFC 6330 Section 5 (`Table 2`, `V0..V3`, `Deg`, `Rand`, `Tuple`, `LDPC1/2`, linear-time `MT*GAMMA` `HDPC`, `G_ENC`, and RFC 6330 Sec. 5.4.2 Phase 1–5 inactivation solver) without external library dependencies.
2. **Precode Cache:** LRU cache (capacity `16`) storing pre-built systematic $L \times L$ structure / precode factors keyed by $K$.
3. **Dual-Stage Decoder (`full` + `GF(2^8) RREF Subspace Projection`):**
   - Stage 1 (Fast Full Block): Whenever total received unique symbols $\ge K$, run Phase 1–5 inactivation solver. If $\operatorname{rank} == L$, reconstruct all missing systematic symbols, set `full_block_recovered = true`, return.
   - Stage 2 (`allow_partial_decode == true` fallback when `rx < K` OR Stage 1 rank-deficient): Run exact $\mathrm{GF}(2^8)$ Gauss–Jordan RREF on $[A_{\text{rx}} \mid D_{\text{rx}}]$ using `Gf256MulAddRow` (keeping all $S+H$ precode rows, $K'-K$ padding rows, received systematic rows, and received repair rows). Track `pivot_row_for_col[0..L-1]` and free columns $\mathcal{F}$. For each missing systematic index $h \in \mathcal{H}$, evaluate its LT dependency sum modulo free columns (`w_free`): **iff `w_free` is identically all-zeros**, output exact recovered symbol $S_h = \bigoplus \tilde{D}_{\text{pivot}}$! Guarantees **zero false-positive corrupt recoveries**.

### 4.3 `Option B` Dispatcher & `VBR-3` / `ADUI` Block Framer (`option_b_vbr3_codec.hpp`)
- **`OptionBDispatcher` (`--codec auto|rs256|raptorq`):** Tracks EWMA $N_{\text{req}} = K_{\text{sym}} + R_{\text{tx}}$; in `auto` mode switches `RS_256 -> RAPTORQ` if $N_{\text{req}} > 255$ and returns `RAPTORQ -> RS_256` iff $N_{\text{req}} \le 240$ ($\Delta N_{\text{hyst}} = 15$, `Eq. 15`).
- **`AduiBlockCodec`:** Implements RFC 6681/6865 `ADUI` packing (`3 B` `F|L|ADU|Pad`) for both standard 1-ADU-per-symbol ($T = \max(L_i+3)$) and `VBR-3` fixed-chunk ($T = \text{vbr3\_sym\_bytes}$) modes, plus `m_pack` repair packing (`g` consecutive symbols per repair UDP packet).

---

## 5. App 3 (`fec_tx_labeller`) & App 4 (`fec_rx_decoder`) Specifications

### 5.1 App 3: `fec_tx_labeller`
- Listens on `--in-ip` (`127.0.0.1` or `10.1.0.20`) / `--in-port` (`6000`) for incoming UDP ADUs (`udp_tx_app` or `ffmpeg`).
- Accumulates ADUs for `--block-ms` (`200 ms`, configurable) or `--max-k` (`400`), forwarding each arriving systematic ADU **with `0 ms` coding delay** appended with its `4 B` RFC 6681 Source FEC Payload ID trailer `(SBN, ESI)` onto `--sys-dst 239.192.<flow_id>.1:<dst_port>` (marking `DSCP = 32` `WMM AC_VI` via `IP_TOS` and `IP_PMTUDISC_DONT`).
- Closes block $w$, encodes $R_{\text{tx}}$ repair symbols via `OptionBDispatcher` + `gf256_rs` / `raptorq_rfc6330`, maps symbol index $r \to \ell \in \{1..L_{\max}\}$ via `--layer-schedule`, and paces block $w-1$'s repair packets (`8 B` RFC 6681+FSSI header + `G * T` bytes) uniformly across block $w$'s interval onto `--rep-dst 239.192.<flow_id>.2:<dst_port>`.
- Transport modes (`--tx-mode`):
  - `static_nonsdn`: Standard UDP multicast sockets emitting fixed `--static-fec-pct` / `--static-repair-pkts` (`Phase 2 N1`).
  - `n2plus_nonsdn`: Standard UDP sockets adjusted by non-blocking `:9102` listener (`Phase 3 N2+`).
  - `sdn_raw_cidr`: `IP_HDRINCL` raw sockets stamping virtual source IP `10.254.<flow_id>.<layer-1>` on repair packets (`Phase 3 SDN`).
  - `udp_loopback_shim`: Standard unprivileged localhost sockets with `2 B` `[is_repair, layer-1]` prefix for `ctest`.
- Root tuning (`--rt-prio`, `--cpu-core`, `SO_RCVBUFFORCE` / `SO_SNDBUFFORCE` fallback) via `linux_diag_reader.hpp`. Writes `/dev/shm/sdn_fec_testbed/fec_tx_flow<id>.csv` + optional JSON summary.

### 5.2 App 4: `fec_rx_decoder`
- Joins `--sys-group 239.192.1.1` & `--rep-group 239.192.1.2` on `--listen-port 5001` (`SO_BINDTODEVICE`, `SO_RCVBUFFORCE`).
- **`0 ms` Systematic Pass-Through:** On valid systematic packet `(ADU || 4B SBN|ESI)`, strips the `4 B` trailer and forwards `ADU` immediately (`< 50 µs`) to `--app-ip 127.0.0.1 --app-port 5002` (`udp_rx_app`), while caching `ADUI[ESI]` in the sliding active block map (`max_active_blocks = 16`).
- **Early & Deadline Decoding (`--partial-decode on|off`, `--decode-timeout-ms 250`):** Triggers immediate decode if missing holes > 0 and received symbols reach recoverable threshold, or runs at deadline (`decode_timeout_ms` after block close / newer block + 2); calls full-rank or partial RREF / sub-block solver matching `Sid` (`0/1/2` from repair FSSI!), extracts recovered ADUs from decoded `ADUI`s, and forwards un-forwarded ADUs to `udp_rx_app`!
- **Telemetry (`--feedback-mode off | compact_et_udp | rfc3611_rtcp_xr`):** Phase 2 `N1` sets `--feedback-mode off` (`0 bps` uplink); `compact_et_udp` sends `14 B` heartbeats / `40 B` dithered reports (`FB-5`); `rfc3611_rtcp_xr` sends `96 B` Compound RTCP XR (`RR + SDES + XR BT=7`) using RSSI/noise from `linux_diag_reader.hpp`! Writes `/dev/shm` CSV + JSON summary.

---

## 6. Wireshark 4.2.2 Dissector Update (`wireshark/sdn_al_fec.lua`)

Create `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/wireshark/sdn_al_fec.lua` and update `install_wireshark_plugin.sh`:
1. On multicast group `239.192.x.1` (or heuristic match on `SBN/ESI` trailer where inner `buf[0..L-5]` is RTP v2 `PT in {33, 96..99}`): strips the trailing `4 B` `Explicit Source FEC Payload ID` (`sdn_al_fec.sbn`, `sdn_al_fec.esi`), displays it cleanly under **SDN FECFRAME Source Trailer**, and calls `Dissector.get("sdn_rtp"):call(tvb(0, len-4):tvb(), pinfo, tree)`!
2. On multicast group `239.192.x.2` (UDP `5001..5008`): dissects the `8 B` Repair header (`sdn_al_fec.sbn`, `sdn_al_fec.esi`, `sdn_al_fec.sbl_k`, `sdn_al_fec.scheme` (`RFC6865-RS256` / `RFC6330-RaptorQ` / `Cauchy-RS256`), `sdn_al_fec.sym_bytes`, `sdn_al_fec.packed_symbols`, plus decoded `ip.src` virtual layer ID if `10.254.*`).
3. On UDP `:9100`: auto-branches on `byte1`:
   - `byte1 == 201`: delegates straight to Wireshark's native `Dissector.get("rtcp"):call(tvb, pinfo, tree)` so Wireshark dissects **all 3 RFC 3550/3611 blocks (`RR`, `SDES`, `XR BT=7`) natively**!
   - `byte0 & 0x8F in {0x83, 0x03}`: dissects our compact `14 B` Heartbeat / `40 B` ET-UDP Diagnostic report (`sdn_et_fb.*`).
4. On UDP `:9102`: dissects `8 B` `NorthboundCapControlHeader` (`0x4E42`).

---

## 7. Dual-VNF Phase 2 Mininet Support & Orchestrator (`scripts/run_phase2_static_fec.py`)

- Update `python/topology_config.py` and `python/mininet_fabric.py` cleanly (keeping all Phase 1 tests passing):
  - Add `vnf_placement: Literal["colocated_tx", "dedicated_vnf_host"] = "colocated_tx"`, `vnf_host_name: str = "h_vnf"`, `vnf_host_ip: str = "10.1.0.20/24"`, `vnf_attach_switch: str = "s1"`, `vnf_in_port: int = 6000`.
  - When `vnf_placement == "dedicated_vnf_host"`, `HybridMininetFabric` adds Mininet host `h_vnf` (`10.1.0.20/24`) attached to `vnf_attach_switch` with `rp_filter=0`, `force_igmp_version=2`, and `224.0.0.0/4` route.
- Create `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/run_phase2_static_fec.py`:
  - Supports `--mode n0 | n1`, `--vnf-placement colocated_tx | dedicated_vnf_host`, `--codec auto | rs256 | raptorq`, `--rs-matrix rfc6865_vandermonde | cauchy`, `--static-fec-pct 40.0`, `--partial-decode on | off`, `--feedback-mode off | compact_et_udp | rfc3611_rtcp_xr`, `--vbr3-sym-bytes 0`, `--vbr3-m-pack 1`, `--pcap`, `--with-iperf3`, `--dry-run`.
  - Prints unified table (`PreFEC%`, `PostPDR`, `FramePDR`, `KFPDR`, `Goodput`, `Sys0ms`, `FecRec`, `PartialSalvaged`, `EncUs`, `DecUs`, `TCP Mbps`).

---

## 8. Mandatory Automated Acceptance Suites
1. **`test_fec_codecs` (`8` tests, `pro`):** `Gf256` split-nibble `AVX2` vs scalar exhaustive verification across `alpha in 0..255` & unaligned buffers (`Gf256ActiveBackendName() == "AVX2"` on x86); `RS_256` Vandermonde & Cauchy exact MDS + sub-block `N=300` partial recovery; **two-way bit-exact `RaptorQRfc6330` $\leftrightarrow$ `libRaptorQ` cross-check (`K=10, 38, 100, 300`)**; small `K < 10` padding; **RREF partial recovery on blocks where `libRaptorQ` returns `false`** (`0` false positives); `Option B` `AUTO` + `ADUI`/`VBR-3` partial/full recovery; wire headers (`4 B` trailer, `8 B` repair, `14 B` heartbeat, `40 B` diag, `96 B` Compound `RFC 3611 RTCP XR` round-trip); SIMD GB/s vs Scalar GB/s + microsecond CPU table.
2. **`test_fec_pipeline` (`5` tests, `flash`):** Raw IPv4/UDP + loopback shim; `< 2 ms` systematic pass-through under `200 ms` blocks; `VBR_VIDEO` 40% recovery over 15% burst loss (`RS_256` + `RaptorQ` $\implies$ `PDR=1.0`); end-to-end `--partial-decode on` vs `off` comparison; live `/usr/bin/ffmpeg` `PT=33` MPEG-TS `0` `CC` errors under 12% burst loss + `--feedback-mode compact_et_udp` vs `rfc3611_rtcp_xr` exact `14 B / 40 B / 96 B` verification.
3. **`test_phase2_static_fec.py` (`5` tests, `flash`):** Dual VNF placement validation (`colocated_tx` & `dedicated_vnf_host`), `--dry-run` across both placements, and Wireshark 4.2.2 headless `sdn_al_fec.lua` + `rtcp` validation against a generated `/dev/shm` sample `.pcap` containing Source+Trailer, Repair, Compact ET-UDP (`14 B`/`40 B`), and `96 B` RFC 3611 Compound RTCP XR packets!
4. **Cross-Compilation & SIMD Disassembly Check:** Zero warnings/errors on `x86_64` (`objdump` verifies `vpshufb`) and `aarch64` (`file build-aarch64/{udp_tx_app,udp_rx_app,fec_tx_labeller,fec_rx_decoder}` all `ARM aarch64`, `aarch64-linux-gnu-objdump` verifies NEON `tbl` instructions).
