# Implementation Specification — Phase 3: Shared C++17 v3 Control Core (`libsdn_v3_control_core.so`), In-Band `h_ctrl` Telemetry Collector (`App 5`), Non-SDN `N2+` Adapter, Pure `os-ken` OpenFlow 1.3 SDN Controller (`App 6`), & Hardware Experiments `Exp H1–H3`

**Document Version:** `1.0`  
**Target Directory:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/`  
**Phase:** Phase 3 — Telemetry-Driven Adaptive Non-SDN (`N2+`) & Proposed Wired-SDN (`Mode 0: Black-Box` & `Mode 1: Cooperative Signalled`)  
**Target Operating Environment:** Ubuntu `x86_64` host (Mininet OVS `OpenFlow13` + Pure OpenStack `os-ken` + Physical Ethernet NICs $\rightarrow$ Unmodified Netgear R7000 Broadcom Reference OS APs $\rightarrow$ 64-bit `aarch64` Raspberry Pi 3B+ UEs running as `root` with NTP time sync and `/dev/shm` RAM logging)

---

## 1. Overview & End-to-End Phase 3 Architecture

Phase 3 closes the real-network telemetry and control loop around the verified Phase 1 (`udp_tx_app`, `udp_rx_app`, `sdn_rtp_probe.lua`) and Phase 2 (`fec_tx_labeller`, `fec_rx_decoder`, `sdn_al_fec.lua`) data plane without changing any Phase 2 wire format.

### 1.1 Real In-Band vs. Out-of-Band Plane Separation
1. **In-Band Data & Uplink Telemetry (`10.1.0.0/16`):**
   - Head-end sender (`h_tx` `10.1.0.10`) emits RTP/MPEG-TS ADUs to `fec_tx_labeller` (`127.0.0.1:6000` in `colocated_tx` or `10.1.0.20:6000` in `dedicated_vnf_host`).
   - `fec_tx_labeller` sends:
     - Unmodified systematic packets + `4 B` RFC 6363/6681 trailer (`0 ms` coding hold) to `239.192.<flow_id>.1:<dst_port>` (`DSCP = 32` / `WMM AC_VI`).
     - Cumulative AL-FEC repair packets (`8 B` RFC 6681+FSSI header + `G*T` bytes) to `239.192.<flow_id>.2:<dst_port>` stamped with virtual source IP `10.254.<flow_id>.<layer_1based - 1>` when in `--tx-mode sdn_raw_cidr`.
   - **In-Band Telemetry Collector Host `h_ctrl` (`10.1.0.254/16`, attached to core switch `s1`):**
     - Runs **App 5** (`python/logging_server.py`) inside `h_ctrl`'s network namespace.
     - UEs (virtual Mininet UEs and physical Raspberry Pi 3B+ UEs via Netgear R7000 $\rightarrow$ physical NIC $\rightarrow$ OVS) send **UDP `:9100`** feedback (`compact_et_udp` `14 B`/`40 B` or `rfc3611_rtcp_xr` `96 B`) **in-band across the real wireless + wired switches** to `10.1.0.254:9100`.
     - `logging_server.py` exposes an **NDJSON push stream on TCP `:9101`** (`0.0.0.0:9101`) delivering periodic `1.0 s` and rate-limited emergency ($\Delta t_{\min} = 0.5\text{ s}$) telemetry snapshots to either `sdn_fec_controller.py` (SDN modes) or `nonsdn_n2plus_adapter.py` (`N2+`).
     - *Host Access in Mininet:* In Mininet hybrid topologies, `h_ctrl` is attached in-band to `s1` (`10.1.0.254`) AND can optionally share a root-namespace control management bridge/veth or run `sdn_fec_controller` client connections against `10.1.0.254:9101` via a lightweight host-to-`s1` mgmt veth (`10.1.0.253/16` on root ns attached to an untagged host port on `s1`, cleanly separated from `10.254.*` multicast) OR via in-band controller socket forwarding — ensuring `:9100` feedback traverses the full wireless + wired switching fabric before reaching `logging_server.py` while keeping `os-ken` on `127.0.0.1:6653`.
2. **Northbound Sender Cap (`UDP :9102`):**
   - Used by **`N2+` Smart-Tx (`nonsdn_n2plus_adapter.py`)** and **SDN `Mode 1: Cooperative Signalled` (`--sdn-mode 1`)** to send `8 B` `NorthboundCapControlHeader` (`magic = 0x4E42`, `flow_id`, `capped_repair_layers`, `tx_headroom`) to `fec_tx_labeller` (`h_tx` or `h_vnf`).
   - Disabled in **SDN `Mode 0: Black-Box` (`--sdn-mode 0`)**, where the sender transmits all `R_max` layers (`1..L_max`) autonomously and ingress switch `s1` drops unneeded layers in hardware (`prio = 10` `224.0.0.0/4 -> DROP`).
3. **OpenFlow 1.3 Control Plane (`127.0.0.1:6653`):**
   - Pure OpenStack `os-ken` (`python/sdn_fec_controller.py`) connecting to all OVS core/aggregation/edge switches over OpenFlow 1.3 (`OFP_VERSION = 0x04`).

### 1.2 Optional Virtual AP `WMM AC_VI` Qdisc (`--ap-qdisc wmm_dscp | fifo`)
To mirror real Broadcom WMM (`wme 1`) air queueing during local Mininet benchtop verification (`h_tx -> OVS -> tc air shaper -> virtual UEs`) while remaining optional and secondary to real physical AP experiments:
- Upgrade `build_ap_air_qdisc_commands` in `python/mininet_fabric.py` to accept `ap_qdisc: Literal["wmm_dscp", "fifo"] = "wmm_dscp"`:
  - **`fifo` (legacy):** Single `tbf` + `netem delay` (existing Phase 1/2 behavior, retained via `--ap-qdisc fifo` for regression compatibility).
  - **`wmm_dscp` (default when `air_rate_mbps > 0`):** Installs a root `htb` (`default 20`, parent class `1:1` capped at `air_rate_mbps`, `quantum 15000`), high-priority child class `1:10` (`prio 0`, `rate 0.5*R`, `ceil R`, `pfifo limit 128`) for `DSCP 32` (`CS4`, `tos 0x80` masked `0xfc` via `tc filter ... u32 match ip tos 0x80 0xfc flowid 1:10`), best-effort child class `1:20` (`prio 1`, `rate 0.5*R`, `ceil R`, `fq_codel`) for `iperf3` TCP (`DSCP 0`), plus the optional `netem delay air_delay_ms` leaf on `1:10`/`1:20` (or uplink `tbf`). This prevents greedy `iperf3` TCP from inflating virtual multicast OWD to `~280 ms` behind a shared FIFO.

---

## 2. Single Shared C++17 v3 Control-Math Core (`libsdn_v3_control_core.so`)

To guarantee **mathematical bit-for-bit identity** across `fec_tx_labeller` (C++), `sdn_fec_controller.py` (Python `os-ken`), and `nonsdn_n2plus_adapter.py` (Python `N2+`), all v3 control-plane mathematics and OpenFlow prefix compilation live in **one** compiled C++17 unit:
- `cpp/include/v3_control_core.hpp`
- `cpp/src/v3_control_core.cpp`
- `python/v3_control_bridge.py` (`ctypes` wrapper loading `build-x86_64/libsdn_v3_control_core.so`)

In `CMakeLists.txt`:
- Build static library `sdn_v3_control_core` (compiled with `-fPIC ${TESTBED_CXX_FLAGS}`) linked into `fec_tx_labeller` (`x86_64` and `aarch64`) AND `test_v3_control_core`.
- When `NOT CMAKE_CROSSCOMPILING`, also build shared library `sdn_v3_control_core_shared` with `OUTPUT_NAME sdn_v3_control_core` $\rightarrow$ `/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/build-x86_64/libsdn_v3_control_core.so`.

### 2.1 Shared Layer Partition Schedules (`LayerScheduleKind`, Default = `LOG` with `L_max = 8`)
Exact port of NS-3 `fec-common-types.h` (`MakeLogSpacedLayerSizes`, `MakeUniformLayerSizes`, `MakePow2LayerSizes`, `ComputeCumulativeLayerCaps`):
- Supported schedules (`enum class LayerScheduleKind : uint8_t`):
  - `LOG = 0` (**default, Pareto knee winner from `Exp 7-v2`**): $\alpha = 3.0$, strictly non-decreasing integer block widths summing to $R_{\max}$ (`geometric` accepted as CLI alias).
  - `UNIT = 1`: 1 packet per layer ($L_{\text{eff}} = R_{\max}$ when $L_{\max} \ge R_{\max}$).
  - `UNIFORM = 2`: even integer partitioning $\lfloor R_{\max}/L_{\max} \rfloor$ + remainder distributed evenly across top/bottom layers.
  - `POW2 = 3`: powers-of-two widths scaled and rounded to sum cleanly to $R_{\max}$.
- **Exact Partition Invariant (`fec_tx_labeller` <-> `sdn_fec_controller` Parity):**
  - `fec_tx_engine.hpp` **must** stop using ad-hoc linear `idx * l_max / total` mapping and instead call `v3_control_core::BuildCumulativeLayerCaps(r_tx_or_r_max, l_max, schedule)` + `MapRepairSymbolIndexToLayer1Based(...)`:
    - When `tx_mode == SDN_RAW_CIDR` or `tx_mode == UDP_LOOPBACK_SHIM`: partition $0 \dots R_{\max}-1$ using `BuildCumulativeLayerCaps(r_max, l_max, schedule)`. Repair index $r$ belongs to layer $\ell$ iff $C_{\ell-1} \le r < C_\ell$. Thus if the SDN controller allocates cumulative layers $1 \dots k$, switches pass **exact prefix $0 \dots C_k - 1$** (`C_k` repair symbols) matching the mathematical model!
    - Also relax `--l-max` validation in `fec_tx_engine.hpp` from `[1, 16]` to **`[1, 64]`** (and change `FecTxConfig::l_max` from `uint8_t` with default `4` to `uint8_t l_max = 8` with `LayerScheduleKind::LOG` default for Phase 3 scripts; keep `fec_tx_labeller --l-max 4 --layer-schedule uniform` overrideable for any Phase 2 backward tests).
  - *Pareto Default Note:* Based on locked `Exp 7-v2` results, **`L_max = 8` with `LOG` spacing + `Aligned CIDR` + `downward_hyst_pkts = 2`** is the default Pareto knee winner (`~16.4` core TCAM rules, `~56.5 FlowMods/s` churn, `0.119%` post-FEC failure), while `--l-max 16` (`~20.0` rules, `87.8 FlowMods/s`, `1.13` excess pkts) and `--l-max 64 --layer-schedule unit` (`1`-spacing) remain directly selectable via CLI flags for live TCAM-vs-overprovisioning sweeps.

### 2.2 Exact Equations Ported 1-to-1 from Locked `mathematical_model_v3` & NS-3 `SdnFecController`
Every function below must match `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/sdn-fec-controller.cc` & `sdn-of13-switch-manager.cc` and `mathematical_model_v3/verify_model_v3.py` to numerical tolerance (`<= 1e-12`):

1. **AL-FEC Kernel & Finite-Block Sizing (`Proposition 1`):**
   - `ComputeFecBlockFailSym(r, l, k_pkt, g, kappa_fec, beta_fec)` (`\log\Gamma` stabilized Binomial sum).
     - Note codec awareness: when active codec is single-block `RS_256` ($N \le 255$), pass $\beta_{\text{fec}} = \infty$ (exact MDS threshold: fails iff recovered $< K$); when `RaptorQ` (or `RS_256` with $N > 255$ sub-block penalty), use RFC 6330 $\kappa_{\text{fec}} = 1.0, \beta_{\text{fec}} = 2.0$.
   - `ComputeFecBlockFailAsym(r, l_src, l_fec, flow)` & `ComputeBetaBinomialFail(r, e_obs, n_obs, flow)` (`alpha0 = 1.0, beta0 = 9.0` cold-start prior).
   - `ComputeMinRepairExact(l_src, l_fec, flow)` & `ComputeChernoffUpperBound(l, flow, theta=0.01)`.

2. **Q1 Estimators (`Refinement #1`):**
   - `ComputeWilksConformalOrderIndex(n_rep, gamma, pi_fb, delta_sub)` (`delta_sub = 0.05` default).
   - `ComputeBurstAwareDemand(rec, flow)` (uses observed intra-block erasure variance `block_erasure_var_hat` to compute dispersion $D = \max(1, \hat{\sigma}_E^2 / (K \hat{l}(1-\hat{l})))$ and margin $r_{\text{margin}}$).
   - `ComputeHarrellDavisQuantile(vals, gamma)` (exact 8-point Gauss–Legendre Beta-kernel quantile).

3. **Self-Scaling Guarded Conformal Tracker (`Proposition 2-v2`):**
   - State per `(flow_id, ap_id)`: `delta_r`, `l_peak`, `z_clean`, `has_k_prev`, `k_prev`.
   - `use_self_scaling = true`: $\kappa_{\text{conf}}^{\star} = \eta_{\text{up}} \epsilon_{\text{blk}} R_{\max}$, $\Delta l_{\text{cp}}^{\star} = \max(\Delta l_{\min}, z_{1-\alpha_{\text{fa}}} \sqrt{l_{\text{peak}}(1 - l_{\text{peak}})/n_{\text{win}}})$, $\Delta r_{\text{surp}}^{\star} = 1 + z_{\text{surp}}\sqrt{n_{\text{active}} l_Q(1 - l_Q) / b_{\text{ep}}}$.
   - **Step 1a (CUSUM Change-Point Contraction):** When `delta_r > 0`, `e_bar_gamma <= eps_blk`, and `l_peak - l_q >= dl_cp_eff`, contract `delta_r` proportionally to `r_now / (r_pk + 1)` and reset `l_peak = l_q`, `z_base = 0`.
   - **Step 1b (Calibrated Hold + Symbol-Surplus Geometric Decay + Anti-Windup):** Default `hold_sec = 4.0`, `decay_t90_sec = 8.0`; when `aw_freeze == false` and `e_bar_gamma <= 0`, triggers decay once `z_next >= M_hold` OR `(min_symbol_surplus - delta_0) >= G_fec * dr_surp_eff`; otherwise runs bounded conformal update $\delta_r \leftarrow \operatorname{clamp}(\delta_r + \frac{\kappa}{\epsilon_{\text{blk}}}(\bar{e}_\gamma - \epsilon_{\text{blk}}), -r_{\text{trim}}, r_{\max} + \kappa\frac{1-\epsilon}{\epsilon})$.
   - **Downward Deadband Hysteresis:** Default `downward_hyst_pkts = 2`: suppresses downward layer change when `e_bar_gamma <= eps_blk` and `cVec[k_prev] - r_target <= downward_hyst_pkts`.

4. **Unified `Policy CG-QC` & Bellman MCKP DP (`Proposition 3-v2`):**
   - Per contention domain (channel group $c$), computes available wireless airtime:
     $$\rho_{\text{avail}} = \max(0, 1 - \rho_{\text{int}} - \rho_{\text{admin}} - \rho_{\text{fb}}), \qquad \bar{\rho}_{\text{mc}} = \max\bigl(0, \min(\rho_{\max,\mathcal{D}}, (1 - \mu_{\text{guard}})\rho_{\text{avail}} - \rho_{\text{uc,min}})\bigr)$$
     with defaults `rho_uc_min = 0.20`, `mu_guard = 0.08`, `domain_airtime_cap = 0.80`, `delta_rho_quantum = 2e-4`, and configurable multicast PHY rate `mc_phy_rate_mbps` (`19.5` HT-MCS2 or `24.0` ERP-OFDM / `wl mrate`).
   - If $\sum \rho(k^{\text{QC}}) \le \bar{\rho}_{\text{mc}}$, **exact collapse:** $k^{\text{CG}} = k^{\text{QC}}$ (`aw_freeze = false`).
   - Otherwise, runs exact integer DP `SolveMckpExactDp` across `[k_min .. k_qc]` minimizing block-failure loss minus switching hysteresis under budget $\bar{\rho}_{\text{mc}}$, and sets conditional anti-windup `aw_freeze = (k_cg < k_qc) && (e_bar_gamma > eps_blk)`.

5. **Built-in SDN vs. Non-SDN `N2+` Toggle Inside `V3ControlCoreEngine::StepEpoch`:**
   - Inputs: `now_sec`, vector of `UeRecord` (`ue_id, ap_id, flow_id, channel_id, pre_fec_loss_hat, post_fec_fail_hat, obs_blocks, failed_blocks, obs_sys_pkts, erased_sys_pkts, block_erasure_var_hat, min_symbol_surplus, last_report_sec`), vector of `DomainAirtime` (`channel_id, rho_int, rho_fb`), boolean `nonsdn_n2plus_mode`.
   - Execution:
     - Computes per-`(flow_id, ap_id)` `Policy CG-QC` decision $k_{i,j}^{\text{CG}}$.
     - If `nonsdn_n2plus_mode == false` (**SDN**): each `(flow_id, ap_id)` receives its own spatial $k_{i,j} = k_{i,j}^{\text{CG}}$, and each flow outputs `tx_cap_layers = min(l_max, max_j k_{i,j} + k_head)`.
     - If `nonsdn_n2plus_mode == true` (**`N2+` Smart-Tx Non-SDN**): all subscribed APs for flow $i$ receive $k_{i,j} = \max_{j' \in \mathcal{A}_i} k_{i,j'}^{\text{CG}}$ (`tx_cap_layers = max_j k_{i,j}^{CG}`), evaluating temporal-only adaptation identically through the exact same state machine!

6. **Proposition 4 / Algorithm 1 OpenFlow Prefix Compiler:**
   - `CompileAlignedCidrPrefixes(aligned_base_ipv4, kappa, l_max, width_bits=32)`: returns minimal `popcount(kappa)` `(val_ipv4, mask_ipv4, prefix_len)` tuples covering `[aligned_base .. aligned_base + kappa - 1]`. Asserts `(val & ~mask) == 0`.
   - `CompileUnalignedDyadicCover(a_val, b_val, width_bits=32)` and `CompileExactPerLayer(aligned_base_ipv4, kappa, width_bits=32)` for baseline TCAM comparison.

---

## 3. App 5: In-Band Telemetry Collector (`python/logging_server.py`)

Runs inside host `h_ctrl` (`10.1.0.254`) as an `asyncio` single-process service with zero blocking I/O.

### 3.1 CLI Interface
- `--listen-ip 0.0.0.0`, `--udp-port 9100`, `--tcp-ip 0.0.0.0`, `--tcp-port 9101`
- `--epoch-sec 1.0`, `--min-emergency-gap-sec 0.5`
- `--win-sec 10.0`, `--stale-sec 17.0` (`> T_fb_max = 15.0 s`), `--ewma-alpha 0.35`
- `--k-target 30` (optional $O(1)$ cohort cap; `0` = all active UEs; reports effective $\pi_{\text{fb}} = \min(1.0, K_{\text{target}} / N_{\text{active}})$ in each snapshot)
- `--stats-csv /dev/shm/sdn_fec_testbed/telemetry_server.csv`, `--summary-json /dev/shm/sdn_fec_testbed/telemetry_summary.json`

### 3.2 Dual Wire Parser (`UDP :9100`) & De-Biased State Store
Reuses exact byte layout defined in `cpp/include/al_fec_wire.hpp` (Sec. 3.4):
1. **`CompactHeartbeat14B` (`14 B`, `(b0 & 0x8F) == 0x83 and b1 != 201`):**
   - Unpacks `!BBHHHih` (`byte0, pad, ue_id, ap_id, report_seq, flow_bitmap, rssi_dbm_x100`).
   - Refreshes soft-state lease (`last_seen_sec = now_sec`) for each active flow bit `f` in `flow_bitmap`, decays EWMA pre-FEC loss & post-FEC failure cleanly (`l_hat *= (1 - alpha)`, `e_hat *= (1 - alpha)`), resets counters if `ap_id` changed (handover isolation), and increments `rx_heartbeat_pkts`.
2. **`CompactDiagReport` (`16 + 24*F B`, `(b0 & 0x8F) == 0x03`):**
   - Unpacks `!BBBBHHHhhH` base + `F` items `!HHBBHHHHhHBBHH` (`flow_id, pre_fec_loss_permille, failed_blocks, observed_blocks, obs_sys_pkts, erased_sys_pkts, max_burst_run, mean_burst_run_x100, min_symbol_surplus_x10, block_erasure_var_x10000, active_codec_id, rx_max_layer_seen, rx_repair_pkts_obs, recovered_blocks`).
   - Updates per-`(ue_id, ap_id, flow_id)` EWMA estimates + block-level erasure variance + `min_symbol_surplus` (`min_symbol_surplus_x10 / 10.0`).
   - If `emergency_alert` bit (`(b0 & 0x40) != 0`) or `failed_blocks > 0` AND `(now_sec - last_emergency_push_sec >= min_emergency_gap_sec)`: immediately schedules an early TCP `:9101` snapshot push (`"trigger": "emergency"`).
3. **`Compound RFC 3550 RR + RFC 3550 SDES + RFC 3611 XR (BT=7)` (`96 B`, `(b0 & 0xC0) == 0x80 and b1 == 201`):**
   - Validates `PT=201` (`length=7`), `PT=202` (`length=4`, `CNAME` `"ue<id>@ap<id>"`), `PT=207` (`BT=7, block_length=8`).
   - Extracts `ue_id = sender_ssrc & 0xFFFF`, `flow_id = source_ssrc & 0xFFFF`, `ap_id` parsed from `SDES CNAME` regex `ue(\d+)@ap(\d+)`, `pre_fec_loss_hat = xr.loss_rate / 256.0` (falling back to `rr.fraction_lost / 256.0`), `post_fec_fail_hat = xr.discard_rate / 256.0`, `burst_run = max(1, round(xr.burst_density / 16.0))`, `rssi = xr.signal_level_dbm`.
   - Populates the **exact same canonical `UeTelemetryState`** so the SDN controller and `N2+` adapter treat Compact ET-UDP and Standard RFC 3611 RTCP XR identically!

### 3.3 TCP `:9101` NDJSON Snapshot Schema
Each newline-terminated JSON object sent to connected clients has:
```json
{
  "seq": 12,
  "timestamp_sec": 1734210000.123,
  "trigger": "periodic",
  "k_target": 30,
  "active_ue_count": 4,
  "pi_fb": 1.0,
  "records": [
    {
      "ue_id": 3, "ap_id": 2, "flow_id": 1,
      "pre_fec_loss_hat": 0.165, "post_fec_fail_hat": 0.0,
      "obs_blocks": 5, "failed_blocks": 0,
      "obs_sys_pkts": 380, "erased_sys_pkts": 62,
      "block_erasure_var_hat": 18.4, "min_symbol_surplus": 9.0,
      "max_burst_run": 8, "active_codec_id": 0,
      "rx_max_layer_seen": 5, "rssi_dbm": -50.0, "snr_db": 30.0,
      "age_sec": 0.42
    }
  ],
  "totals": {"udp_pkts": 28, "udp_bytes": 624, "hb14_pkts": 12, "diag_pkts": 16, "rtcp_xr_pkts": 0}
}
```

---

## 4. Non-SDN `N2+` Smart-Tx Sender Adapter (`python/nonsdn_n2plus_adapter.py`)

Implements benchmark **`N2+` (Spatial-Blind Adaptive Head-End over Non-SDN IGMP L2 Switches, Corollary 4)**:
- Connects as a TCP client to `logging_server.py` (`--telemetry-ip 10.1.0.254 --telemetry-port 9101`).
- Instantiates `V3ControlCore` (`python/v3_control_bridge.py` -> `libsdn_v3_control_core.so`) with `nonsdn_n2plus_mode = True` and matching `FlowConfig` / `ControllerParams`.
- On each NDJSON snapshot, invokes `StepEpoch(...)` and sends an `8 B` `NorthboundCapControlHeader` (`!HHHH`, `0x4E42, flow_id, tx_cap_layers, tx_headroom`) via UDP `:9102` to `fec_tx_labeller --tx-mode n2plus_nonsdn`.
- OVS switches remain **pure standalone L2** (`fail-mode=standalone`, `--igmp-snooping on|off`), proving pure temporal adaptation without per-AP spatial pruning (`max_j k_{i,j}^{CG}` flooded to all subscribed APs).

---

## 5. App 6: Pure `os-ken` OpenFlow 1.3 SDN Controller (`python/sdn_fec_controller.py`)

Implemented strictly with OpenStack **`os-ken`** (`os_ken.base.app_manager.OSKenApp`, `OFP_VERSION = [ofproto_v1_3.OFP_VERSION]`), **zero legacy `ryu` imports**. Launchable standalone via `osken-manager physical_testbed/python/sdn_fec_controller.py` (with environment/JSON config file generated by the experiment runner, e.g. `/dev/shm/.../sdn_ctrl_config.json`).

### 5.1 Proactive Switch Table-0 Rule Pipeline
Upon `EventOFPSwitchFeatures` (`CONFIG_SWITCH_FEATURES`):
1. **`prio = 50000` (LLDP):** `eth_type = 0x88CC` $\rightarrow$ `OFPP_CONTROLLER` (`OFPCML_NO_BUFFER`).
2. **`prio = 45000` (IGMPv2):** `eth_type = 0x0800, ip_proto = 2` $\rightarrow$ `OFPP_CONTROLLER` (`OFPCML_NO_BUFFER`).
3. **`prio = 10` (Multicast Safety Guard):** `eth_type = 0x0800, ip_dst = 224.0.0.0/4` $\rightarrow$ `actions = []` (**silent hardware DROP**, preventing any multicast `Packet-In` flood for unsubscribed or pruned repair layers).
4. **`prio = 0` (Table Miss for Non-Multicast ARP/IPv4):** `actions = [OFPP_CONTROLLER, max_len=256]`.

### 5.2 Dynamic Topology, Loop-Safe Unicast Routing & IGMP + Lease Tree Pruning
1. **1 Hz IEEE 802.1AB (`0x88CC`) LLDP Discovery:** Sends TLV-encoded DPID + Port probes out all non-local switch ports every `1.0 s`, building a directed topology graph `G = (V, E)` across **any arbitrary configurable switch topology** (`single_ap_1sw`, `tree_3sw`, `tia942_6sw`, `linear_n`, custom JSON).
2. **Shortest-Path Unicast + ARP (`prio = 40000`):** Once a host `(MAC, IPv4)` in `10.1.0.0/16` (`h_tx`, `h_vnf`, `h_ctrl`, `h_uc`, `uc*`, `ue*`, physical NIC clients) is learned via ARP/IPv4 `Packet-In` at attachment `(dpid, port)`, installs bidirectional Dijkstra shortest-path unicast OpenFlow 1.3 rules (`ip_dst = host_ip`) + loop-safe flooded/replied ARP handling so cyclic topologies (`tia942_6sw`) never broadcast-storm without requiring STP!
3. **IGMPv2 Snooping (`0x16` Report / `0x17` Leave) + `17 s` Soft-State Lease:** Maps `(flow_id, ap_id)` subscriptions dynamically from edge-port IGMP Joins and/or active telemetry leases in `h_ctrl`.
4. **Dijkstra Multicast Tree & Post-Order $k_i^{\max}(v, t)$ Pruning:**
   - Roots tree at ingress switch `(ingress_dpid, ingress_port)` (either `h_tx` switch in `colocated_tx` or `h_vnf` switch in `dedicated_vnf_host`).
   - Computes per-switch downstream port demand maps `transit_port_reqs[port] = max_{ap in subtree(port)} k_{i, ap}` and `ap_port_reqs[port] = k_{i, ap}`.
5. **Make-Before-Break Generation-Bit (`bit 55`) Compilation & Barrier Latency Logging:**
   - Systematic **`M_{i,0}` (`prio = 35000`, `eth_type=0x0800, ip_dst=239.192.<i>.1`)**: single rule forwarding out all active transit + AP ports.
   - Cumulative Repair **`M_{i,fec}` (`prio = 20000 + sub`, `eth_type=0x0800, ip_proto=17, ip_dst=239.192.<i>.2, ipv4_src = prefix`)**: compiled by calling `libsdn_v3_control_core.so`'s `v3_ctrl_compile_cidr` (`ALIGNED_WBIT_CIDR`, `UNALIGNED_DYADIC`, or `EXACT_PER_LAYER`). Actions are ordered **transit-first (`output=transit...`), optional `set_field(ipv4_src=canonical_tx_ip)`, then `output=ap...`**.
   - **Make-Before-Break Transaction (when rule digest for `(dpid, flow_id)` changed):**
     1. Toggle `gen_bit = 1 - prev_gen_bit`.
     2. Send `OFPFlowMod(OFPFC_ADD)` with cookie `(0x11 << 56) | (gen_bit << 55) | (flow_id << 32) | seq`.
     3. Send `OFPBarrierRequest`, measure exact monotonic round-trip microseconds upon `EventOFPBarrierReply` (`barrier_rtt_us`).
     4. Send single masked `OFPFlowMod(OFPFC_DELETE)` for `(0x11 << 56) | (prev_gen_bit << 55) | (flow_id << 32)` with mask `0xFF80_FFFF_0000_0000`.
6. **Mode 0 vs. Mode 1 & Live `OFPPortStats` Polling:**
   - Polls `OFPPortStatsRequest` every `1.0 s` across switches to log per-link Mbps, AP-port multicast vs. total airtime utilization, and active TCAM rule counts (`OFPFlowStatsRequest`).
   - When `sdn_mode == 1`, sends `8 B` `NorthboundCapControlHeader` (`UDP :9102`) whenever `tx_cap_layers` changes or every `1.0 s` lease refresh (`cap_lease_ms = 2000 ms`).

---

## 6. Experiment Runner (`scripts/run_exp_h1_h2_h3.py`), Pi Deployment (`scripts/deploy_and_collect_pis.sh`), & Benchtop `README.md`

### 6.1 Unified Benchmark & Experiment Runner (`scripts/run_exp_h1_h2_h3.py`)
Supports:
- `--exp h1 | h2 | h3 | custom`
- `--arch n0 | n1 | n2plus | n4 | sdn_mode0 | sdn_mode1 | all`
- `--preset single_ap_1sw | tree_3sw | tia942_6sw | linear_n` or `--topo-json <path>`
- `--vnf-placement colocated_tx | dedicated_vnf_host`
- `--ap-qdisc wmm_dscp | fifo` (default `wmm_dscp`)
- `--l-max 8` (default, configurable `1..64`), `--layer-schedule log | unit | uniform | pow2` (default `log`)
- `--comp-mode aligned_cidr | unaligned_dyadic | exact_of10` (default `aligned_cidr`)
- `--codec auto | rs256 | raptorq`, `--partial-decode on | off`
- `--feedback-mode compact_et_udp | rfc3611_rtcp_xr`
- `--static-fec-pct 40.0`, `--with-iperf3`, `--pcap`, `--duration-sec`, `--dry-run`

**Built-in Experiments (`Exp H1–H3`):**
1. **`Exp H1` (Single-AP Pareto & Codec/Partial-Decode Benchmark):** Sweeps loss / architectures (`n0`, `n1`, `n4`, `sdn_mode0`, `sdn_mode1`), comparing `RS_256` vs `RaptorQ`, `--partial-decode on|off`, and co-hosted TCP reclamation.
2. **`Exp H2` (Multi-AP Clean-vs.-Noisy Spatial Asymmetry):** Compares all 6 architectures (`n0`, `n1`, `n2plus`, `n4`, `sdn_mode0`, `sdn_mode1`) on `tree_3sw` or `tia942_6sw` (`AP1 1%` vs `AP2 18%`), logging per-AP `PreFEC%`, `PostPDR`, `BlockFail%`, `ProvisionedK`, `AP1/AP2 TCP Mbps`, `CoreWiredMbps`, `TCAM Rules`, `FlowMods/s`, and `BarrierRttUs`.
3. **`Exp H3` (Dynamic Step-Transient & Feedback Overhead):** Drives a timed channel change on `AP2` (`t=0..15s: 2%` $\rightarrow$ `t=15..35s: 22% burst` $\rightarrow$ `t=35..55s: 2%` via live `tc qdisc change netem gemodel`), verifying:
   - `1`-epoch upward jump on emergency diagnostic report (`0.5 s` trigger),
   - Fast step-down via `T_hold = 4 s` / symbol-surplus decay,
   - `OFPT_BARRIER` latency (`< 2 ms` on local OVS), and
   - Direct side-by-side uplink control overhead comparison (`compact_et_udp` `14 B / 40 B` vs `rfc3611_rtcp_xr` `96 B`).

### 6.2 Raspberry Pi 3B+ Orchestration (`scripts/deploy_and_collect_pis.sh`) & `physical_testbed/README.md`
- **`scripts/deploy_and_collect_pis.sh`:** Deploys `build-aarch64/{udp_rx_app,fec_rx_decoder}` to Pi hosts (`root@<ip>`), verifies NTP/Chrony sync (`chronyc tracking`), disables Wi-Fi power-save (`iw dev wlan0 set power_save off`), starts `fec_rx_decoder` + `udp_rx_app` pointing logs to `/dev/shm/sdn_fec_testbed/`, retrieves all CSV/JSON/TS files post-run, and optionally computes `ffmpeg` `PSNR` + `SSIM` when raw/recovered `.ts` files are saved.
- **`physical_testbed/README.md`:** Complete operator guide covering Mininet benchtop commands, Netgear R7000 Broadcom Reference OS (`wl -i eth1|eth2 wmf_bss_enable 0|1`, `emf_enable`, `mrate`, `dtim 1`, `wme 1`) M2U `N4` toggle vs. default L2 AP mode, hybrid NIC bridging, and Pi 3B+ execution.

---

## 7. Automated Verification Matrix & Subagent Split

| Stage | Subagent Model | Deliverables & Verification Gate |
| :---: | :---: | :--- |
| **`3A`** | `pro` | `v3_control_core.{hpp,cpp}`, `libsdn_v3_control_core.so`, `fec_tx_engine.hpp` / `CMakeLists.txt` integration, `test_v3_control_core.cpp` (bit-exact parity against locked `verify_model_v3.py`), `python/v3_control_bridge.py`, `python/logging_server.py`, `python/nonsdn_n2plus_adapter.py`, `python/sdn_fec_controller.py`. **Gate:** `ctest` `5/5` suites `100% PASS` (`x86_64`), `aarch64` `file` check `4/4 ARM aarch64` `0` warnings. |
| **`3B`** | `flash` | `wmm_dscp` + `h_ctrl` in `topology_config.py`/`mininet_fabric.py`, `scripts/run_exp_h1_h2_h3.py`, `scripts/deploy_and_collect_pis.sh`, `physical_testbed/README.md`, `python/tests/test_phase3_control_and_sdn.py` (testing telemetry decoders, `ctypes` parity, `os-ken` controller unit tests, `Exp H1–H3 --dry-run` + unprivileged localhost closed-loop test). **Gate:** `pytest` `100% PASS` + clean SHA-256 lock verification (`46/46 OK`). |
