# Blueprint 10 — Experiment CLI Runner (`WP-5`) & Lead-Agent Validation Suite (`test/`)
**Files:**
- **Part A (`WP-5` Worker Subagent):** `examples/CMakeLists.txt`, `examples/run-journal1-experiment.cc`
- **Part B (`LEAD HIGH-CAPABILITY AGENT ONLY — "High Carbon"`):** `test/sdn-multicast-fec-test-suite.cc` (plus full build audit, V1–V5 MATLAB cross-validation, and debugging)

---

## 1. Part A (`WP-5`): Unified CLI Experiment Driver (`examples/run-journal1-experiment.cc`)

### 1.1 `examples/CMakeLists.txt`
```cmake
build_lib_example(
  NAME run-journal1-experiment
  SOURCE_FILES run-journal1-experiment.cc
  LIBRARIES_TO_LINK
    ${libsdn-multicast-fec}
    ${libcore}
    ${libnetwork}
    ${libinternet}
    ${libwifi}
    ${libspectrum}
    ${libofswitch13}
)
```

### 1.2 Full `ns3::CommandLine` Parameterisation (`examples/run-journal1-experiment.cc`)
Must expose **every** runtime parameter via `CommandLine cmd(__FILE__)` so Task 6 multi-seed Python/MATLAB/bash sweep scripts can drive all 5 flagship experiments without recompiling C++:

- `--exp=<string>`: Preset scenario selector (`"exp1_duty_sweep"`, `"exp1_thesis_1to4_streams"`, `"exp2_udp_archetypes"`, `"exp3_spatial_outliers"`, `"exp4_multiflow_multiap"`, `"exp5_transient_mobility"`, or `"custom"`).
- `--policy=<string>`:
  - **Proposed Wired-SDN Policies:** `"policy_a"`, `"open_loop"`, `"policy_b_mckp"`.
  - **True Non-SDN Benchmark Systems (`Blueprints 06 & 11`, auto-selects Topology `T3` with zero OpenFlow switches):** `"nonsdn_n1_static"` (Dumb L2 STP flood + static 40% FEC), `"nonsdn_n2_e2e_sender"` (RFC 4541 IGMPv2-snooping L2 switches + End-to-End Sender-Adaptive FEC), `"nonsdn_n3_safec_igmp"` (RFC 4541 IGMPv2-snooping L2 switches + Receiver-Driven Per-Layer Multicast / SAFEC), `"nonsdn_n4_ap_m2u"` (RFC 4541 IGMPv2-snooping L2 switches + In-AP IEEE 802.11aa DMS / RFC 6085 Multicast-to-Unicast with $r = 0$, plus `--m2uAutoRate=<bool>` default `true` for `MinstrelHtWifiManager`).
  - **SDN Ablations & Heuristic Controller Baselines:** `"sdn_edge_only"`, `"sdn_safec"`, `"ered"`, `"step_rule"`.
- `--compression=<string>`: `"aligned_cidr"`, `"unaligned_dyadic"`, `"exact_of10"`.
- `--maskWidth=<uint8>`: `32` (strict OF 1.3 IPv4 CIDR) or `16` (L4 port).
- `--egressRewrite=<bool>`: `false` or `true` ($\chi_{\text{rw},j}$).
- `--useVnf=<bool>`: `false` (integrated sender) or `true` (2-port Layer-Labelling VNF).
- `--topo=<string>`: `"T1"`, `"T2"`, `"T3"`.
- `--archetype=<uint8>`: `0` (mixed all 4 archetypes across flows) or `1..4` (homogeneous archetype).
- `--numFlows=<uint16>`: $S \in [1, 12]$.
- `--numUes=<uint32>`: $U \in [1, 200]$.
- `--outlierFrac=<double>`: Dead-zone outlier fraction in $[0.0, 0.40]$ (default `0.05`).
- `--mobility=<string>`: `"M1_static"`, `"M2_walk"`, `"M3_roam"`, `"M4_mixed"`.
- `--blockWinMs=<double>`, `--kPkt=<uint16>`, `--gSrc=<uint16>`, `--gFec=<uint16>`, `--symBytes=<uint32>`, `--rMax=<uint16>`, `--rStatic=<uint16>`, `--epsBlk=<double>`, `--gamma=<double>`.
- `--fbPeriodSec=<double>`, `--fbSampleProb=<double>`, `--fbSchema=<string>` (`"compact_udp"`, `"consolidated"`, `"mobility_burst"`, `"extended"`), `--fbUseTcp=<bool>`, `--fbMtuBytes=<uint16>`.
- `--epochSec=<double>`, `--kappaConf=<double>`.
- `--dInt=<double>`: Interference duty cycle $d_{\text{int}} \in [0.0, 0.85]$.
- `--tCycMs=<double>`: Mean interference cycle $T_{\text{cyc}}$ in ms (default `10.0`).
- `--ccaMode=<bool>`: `true` ($\chi_{\text{CCA}}=1$) or `false` ($\chi_{\text{CCA}}=0$ hidden node).
- `--rfSchedule=<string>`: `"clean"`, `"ctmc"`, `"periodic_awg"`, `"step_transient"`.
- `--mcMacMode=<string>`: `"ModeA"` or `"ModeB"`.
- `--ucMcs=<string>`: `"HtMcs6"` (`58.5 Mbps`) or `"HtMcs7"` (`65.0 Mbps`), `--ampduB=<uint16>` (`11`), `--rtsCts=<bool>` (`true`).
- `--simSec=<double>` (default `90.0`), `--warmupSec=<double>` (default `10.0`), `--seed=<uint32>` (`1`), `--run=<uint32>` (`1`), `--outDir=<string>`, `--runTag=<string>`.

### 1.3 Deterministic RNG & Clean Execution Lifecycle
1. Call `RngSeedManager::SetSeed(seed)` and `RngSeedManager::SetRun(run)` **before** creating any nodes or random variables.
2. Build `TopologyBuildConfig`, `SdnFecController`, `SdnOf13SwitchManager`, `BuiltTopology`, `SpectrumRfInterferer`, `UeMobilityBuilder`, `TelemetryServerApp`, `UbiquitousUdpFecSenderApp` (and `LayerLabellerVnfApp` if `useVnf`), `UeMulticastFecClientApp`, and `GroundTruthMetricsCollector`.
3. Schedule `Simulator::Stop(Seconds(simSec + 0.5))`, run `Simulator::Run()`, call `metrics->FinalizeAndExportCsv(outDir, runTag)`, print concise JSON/table summary to `stdout`, and call `Simulator::Destroy()`.

---

## 2. Part B (`LEAD AGENT ONLY — "High Carbon"`): Automated Validation Suite (`test/sdn-multicast-fec-test-suite.cc`)

> **IMPORTANT ORCHESTRATION RULE:** Worker subagents must **NOT** stub out or weaken `test/sdn-multicast-fec-test-suite.cc`. The Lead High-Capability Agent will author, run (`./ns3 test -s sdn-multicast-fec`), inspect, and cross-validate all 5 test cases directly against `matlab/results/ref_*.csv` and `mathematical_model/journal1_mathematical_model.tex`:

1. **`TestV1_WireHeadersAndModularFeedbackBitExactness`:**
   - Serialises and deserialises `AlFecPayloadHeader` (32-bit and 128-bit modes), `UeTelemetryReportHeader` (`compact_udp` = exact `20 B = 160 b`; `consolidated` @ $S=4$ = exact `40 B = 320 b`; fragmented multi-packet report reassembly), `Igmpv2Header` (RFC 1071 checksum verification), and `LldpDiscoveryHeader`.
2. **`TestV2_OpenFlow13WBitCidrCompressionAndZeroLeakage`:**
   - Tests `SdnOf13SwitchManager::CompileAlignedWBitPrefixes` across all $\kappa \in [1, 128]$ (asserting `rules.size() == __builtin_popcount(kappa)` and `(val & ~mask) == 0`).
   - Runs a live 7-switch `ofswitch13` (`bofuss`) network with heterogeneous AP layer demands `[3, 11, 29, 0]`, asserting:
     - Core/aggregation switch `GetFlowTableEntries(0)` matches Proposition 4 Eq. (27) identically,
     - `GetPacketInCounter()` does **not** grow when pruned repair packets `n > 29` hit `Sw1` (proving `224.0.0.0/4 -> DROP` hardware silence!),
     - Unsubscribed `Sw7` wired link carries **0 multicast repair bytes**, and `Sw4` (`k=3`) receives **exact layers `1, 2, 3` and zero packets from `4..64`**,
     - When `egressRewrite == true`, transit child switches still receive un-mutated `10.254.i.(n-1)` headers while local AP ports receive canonical `10.1.0.1`!
3. **`TestV3_SpectrumRfNoiseCtmcOverlapAndCcaRegimes`:**
   - Runs `SpectrumRfInterferer` (`W1_CTMC_EXPONENTIAL`) across $d_{\text{int}} \in \{0.0, 0.20, 0.45\}$ in both $\chi_{\text{CCA}} = 1$ and $\chi_{\text{CCA}} = 0$ modes, verifying measured `WifiPhyStateHelper` `CCA_BUSY` airtime ($\approx d_{\text{int}}$ when $\chi_{\text{CCA}}=1$ vs. $\approx 0$ when $\chi_{\text{CCA}}=0$) and packet erasure rate $l_u$ within statistical tolerance of `matlab/interference_erasure_model.m`.
4. **`TestV4_ZeroCalibrationUnicastGoodputAndMultiStreamScaling`:**
   - Runs Topology `T1` (`B = 11`, `1470 B` UDP, RTS/CTS + Block ACK, HT-MCS 6 & HT-MCS 7) across $d_{\text{int}} \in \{0.0, 0.25, 0.50\}$ and `1..4` reference streams, comparing NS-3 `PacketSink` goodput directly against `matlab/results/ref_unicast_goodput_vs_d_int.csv` and `ref_thesis_1to4_video_streams.csv` at **$C_{\text{cal}} = 0$**!
5. **`TestV5_EndToEndRealTransportClosedLoopOutliersAndRoaming`:**
   - Runs full closed-loop Policy A & Policy B with real in-band Wi-Fi UDP/TCP UE feedback, 5% dead-zone outliers, a mid-run CTMC interference step jump, and an inter-AP roaming UE (`Profile M3`), verifying:
     - Feedback packets genuinely traverse Wi-Fi + OpenFlow switches to `TelemetryServerApp`,
     - Protected $\gamma_i$-subcohort post-FEC block failure satisfies Proposition 2 (`<= eps_blk` + finite-time bound) while ignoring dead-zone outliers,
     - Roaming UE re-associates to the target AP, emits wire IGMPv2 Join, and triggers dynamic OpenFlow tree branch grafting without packet loops.
6. **`TestV6_TrueNonSdnL2IgmpSnoopingAndBenchmarksN1ToN4`:**
   - Runs Topology `T3` (zero OpenFlow switches, zero SDN controller) across all four true Non-SDN benchmarks (`N1`–`N4`):
     - Verifies `N1` floods all STP branches at fixed $r_{\text{static}}$ while `N2` (`enableIgmpSnooping = true`) prunes unsubscribed AP branches via RFC 4541 IGMPv2 snooping (with multi-UE last-member Leave correctness) yet suffers the single-rate $\max_j r_{i,j}$ bottleneck across heterogeneous multi-AP cells.
     - Verifies `N3` (`NONSDN_N3_IGMP_SAFEC_LAYERED`) pulls 100% repair layers onto any AP containing a single dead-zone outlier UE and grows `NonSdnL2Switch::GetSnoopedMulticastGroupCount()` as $O(S \cdot L_{\max})$.
     - Verifies `N4` (`NONSDN_N4_IGMP_AP_M2U`) replicates RFC 6085 L2-unicast frames transparently to subscribed UE multicast sockets (`r = 0`), exhibits low airtime at $N_{\text{UE}} = 1$ vs. linear $O(N_{\text{UE}})$ airtime saturation at $N_{\text{UE}} = 20$ (compounded by outlier `MinstrelHt` down-shifting), and purges `m_groupStaMacs` cleanly upon UE `"DeAssociated"`.

