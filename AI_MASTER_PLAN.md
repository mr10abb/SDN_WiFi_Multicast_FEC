# AI Master Plan & Context Document — Journal 1 (Q1 IEEE)
**Project:** Ubiquitous Multicast UDP Adaptive AL-FEC over Wired-SDN and Unmodified Non-SDN IEEE 802.11 Access Points  
**Workspace Root:** `/home/mr14aco/SDN_WiFi_Multicast_FEC`  
**Document Path:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/AI_MASTER_PLAN.md`  
**Last Updated:** 2026-12-07  
**Current Active Phase:** **Task 6 Milestone 1 COMPLETED (1–4 Video Feeds NS-3 vs. MATLAB $C_{\text{cal}}=0$ Match Verified: 0.98% MAPE / 0.402 Mbps RMSE across 185 multi-seed runs)** — Ready for User Confirmation to Execute Task 6 Full Suites (`Exp 1`–`Exp 5`)

---

## 0. Mandatory Operating Rules for Every AI Session (READ FIRST)

> **CRITICAL CONTEXT-LOSS ASSUMPTION:** Any AI agent working on this repository may start in a fresh session with **zero prior conversation memory**. This document is the single source of truth for project scope, complete Thesis & Gemini Online context, architectural invariants, task specifications, and live execution state.

1. **Read Before Acting:** At the start of every session, read this entire `AI_MASTER_PLAN.md` file and inspect the **Live Project Dashboard (Section 1)** and **Handoff Notes (Section 9)** before modifying any files or running builds.
2. **First-Principles Top-Tier Q1 Mandate (Concept Retained, Mathematics & Results Rebuilt Cleanly):**
   - **Neither the Thesis mathematics/results nor `Gemini_online_output.txt` are ground truth.** The Thesis mathematics, heuristic implementation shortcuts, and lab results are explicitly **not Q1-worthy**, and our goal is **not** to curve-fit, preserve, or reproduce old Thesis equations, quirks, or experimental numbers.
   - **What is retained from the Thesis is the core architectural concept** (wired SDN dynamically filtering/pruning network-addressable cumulative AL-FEC repair layers per unmodified non-SDN Wi-Fi AP and per multicast stream using receiver feedback to reclaim wireless/wired capacity while meeting target receiver reliability), generalised cleanly to **ubiquitous multicast UDP applications**.
   - Every mathematical derivation, control algorithm, protocol header, MATLAB solver, NS-3 model, and experiment must be built from **first principles** to top-tier Q1 IEEE Transactions rigour (e.g., *IEEE/ACM ToN*, *IEEE TWC*, *IEEE TMC*, *IEEE TNSM*): exact assumptions, airtight proofs, zero empirical fudge factors ($C_{\text{cal}} = 0$), clean protocol engineering, and statistically rigorous evaluation.
3. **Always Keep This Document Updated:** Whenever you complete a sub-task, make a mathematical or engineering design decision, create or move a file, pass a validation check, or pause for user input, **immediately update**:
   - Section 1 (Live Task Status Table & Lock Status),
   - Section 7 (Repository File & Deliverable Registry),
   - Section 8 (Decision, Verification & Change Log), and
   - Section 9 (Next-Session Handoff Block).
4. **Strict `read_only/` Immutability:**
   - `/home/mr14aco/SDN_WiFi_Multicast_FEC/read_only/Thesis_M_Robinson.pdf`
   - `/home/mr14aco/SDN_WiFi_Multicast_FEC/read_only/Gemini_online_output.txt`
   - These two files are **strictly read-only reference inputs**. Never edit, overwrite, rename, or delete anything in `read_only/`.
5. **Journal 1 vs. Journal 2 Scope Firewall:**
   - **Journal 1 (THIS PROJECT):** **Wired-SDN switching fabric + unmodified (non-SDN) IEEE 802.11 Wi-Fi Access Points** providing dynamic per-(AP, multicast flow) variable Application-Layer Forward Error Correction (AL-FEC) for **ubiquitous multicast UDP applications** (not restricted to video). The wireless APs are commodity Layer-2 bridges with fixed multicast PHY MCS, multicast-to-unicast conversion disabled, and no onboard OpenFlow agent or custom Wi-Fi MAC driver.
   - **Journal 2 (OUT OF SCOPE FOR JOURNAL 1):** Edge SDN-enabled Access Points (`SDN-AP`) over unmanaged Layer-2 networks (Thesis Chapters 6–7) extended with joint wireless multicast PHY MCS + FEC optimisation (Thesis Section 8.5 future direction & Gemini Online Paper 2). **Never leak Edge SDN-AP / dynamic multicast PHY MCS adaptation into Journal 1**, so neither Q1 IEEE journal cannibalises the novelty of the other.
6. **Hardened Mathematical Model Invariant (Post-Task 2):**
   - Once **Task 2** finishes and the user approves the IEEEtran LaTeX mathematical model (`mathematical_model/journal1_mathematical_model.tex`), that file must be **hardened** (`chmod 444` + SHA-256 hash recorded in Section 1.2 and `mathematical_model/HARDENED_MODEL_LOCK.sha256`).
   - No subsequent task (Task 3 MATLAB, Task 4 NS-3 Specs, Task 5 NS-3 Code, Task 6 Experiments) may alter the hardened LaTeX equations or silently diverge from them. If an implementation constraint ever requires revisiting an equation, stop and obtain explicit user authorisation first.
7. **MATLAB-First Numerical Baseline Before NS-3 (Task 3 -> Tasks 4–6):**
   - Before specifying or coding NS-3, **Task 3** implements the complete hardened Task 2 mathematical model in MATLAB (`matlab/`), validates every equation against independent Monte Carlo checks, and establishes the exact zero-calibration ($C_{\text{cal}} = 0$) theoretical baseline against which NS-3 components (Task 5) and research experiments (Task 6) are validated.
8. **Real-Network Transport Realism Invariant (Tasks 4–6):**
   - In NS-3, **no simulator shortcuts or global-memory cheating** between nodes are permitted.
   - Every network entity (FEC Tx / Layer Labeller, OpenFlow 1.3 Wired Switches, SDN Controller, Non-SDN Wi-Fi APs, Wireless UEs, Telemetry/Logging Server, and RF Noise Source) must operate using real packetised network transport (`IPv4`, `UDP`, `TCP`, `ARP`, `IGMP` where applicable, `LLDP`, `OpenFlow 1.3`, and `IEEE 802.11` frames over `MultiModelSpectrumChannel`) matching how packets traverse a real physical network.
9. **100% Parameterisation Invariant (Zero Hardcoded Protocol/Workload Constants):**
   - The mathematical model (Task 2), MATLAB suite (Task 3), and NS-3 implementation (Tasks 4–6) must keep **all** system, workload, feedback, coding, SDN, and wireless parameters completely symbolic and configurable at runtime—never hardcoding payload sizes, symbol sizes/groupings ($G_{\text{src},i}, G_{\text{fec},i}, S_{\text{sym},i}$), block windows ($T_{w,i}, K_{\text{pkt},i}$), FEC failure curves, layer partition steps ($|\mathcal{B}_{i,n}|$), feedback periods/rates ($T_{\text{fb},u}, \pi_{\text{fb},u}$), modular feedback packet content fields ($S_{\text{fb},u}(t)$ decomposed into toggleable node-level, per-flow, and extension fields + UDP/TCP transport headers), control epochs ($\Delta t, T_{\text{win},i}$), maskable OpenFlow header bit-widths ($W$), or IEEE 802.11 PHY/MAC timings ($\sigma, \tau_{\text{SIFS}}, \tau_{\text{AIFS}}, \tau_{\text{pre}}, \tau_{\text{sym}}, \tau_{\text{ext}}, B, S_{\text{uc}}, I_{b,j}, R_{\text{phy},j}^{\text{mc}}$).

---

## 1. Live Project Dashboard & Master Task Checklist

### 1.1 Master Task Status Table

| Task ID | Task Name | Primary Directory | Status | User Sign-Off |
| :--- | :--- | :--- | :--- | :--- |
| **Task 0** | Full Thesis (Ch. 1–8 + App. A–C) & Gemini Audit + Master Plan Setup | `/` (root) | `DONE` | Approved |
| **Task 1** | Rigorous Evaluation of Gemini Online Thoughts & Math Model Changes | `mathematical_model/` | `DONE` | Approved |
| **Task 2** | Formulate, Verify & Harden Ubiquitous-UDP IEEE LaTeX Math Model | `mathematical_model/` | `DONE` | Approved |
| **Task 3** | MATLAB Implementation & Validation of Hardened Mathematical Model | `matlab/` | `DONE` | Approved |
| **Task 4A** | NS-3 Functional Component & Real-Transport Decomposition Spec (What To Do) | `ns-3/specs/` | `DONE` | Approved |
| **Task 4B** | Exact Per-Component NS-3 C++ Implementation Blueprints (How To Implement) | `ns-3/specs/` | `DONE` | Approved |
| **Task 5** | Worker-Coded NS-3 Implementation + Lead-Agent ("High Carbon") Validation & Integration | `ns-3/` | `DONE` | `WP-1`..`WP-5` coded by 5 parallel flash workers; `TestV1`–`TestV6` & MATLAB $C_{\text{cal}}=0$ validation 100% PASSED by High Carbon (awaiting user go-ahead for Task 6) |
| **Task 6** | Novel Research Experiments (incl. Multi-AP & Multi-Multicast Feeds) | `ns-3/`, `matlab/`, `journal_1_writing/` | `IN_PROGRESS` | **Milestone 1 DONE** (`1..4` Video Feeds NS-3 vs. MATLAB $C_{\text{cal}}=0$ comparison verified: 0.98% MAPE across 185 runs; awaiting user sign-off to launch `Exp 1`–`Exp 5`) |
| **Task 7+** | Future Phase (Likely Pi-Based Real-Life SDN Testbed — Hold for User) | `physical_testbed/` | `ON_HOLD` | Deferred by user |

### 1.2 Hardened LaTeX Integrity Lock (Populated Upon Task 2 Completion)

- **Canonical LaTeX File:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/journal1_mathematical_model.tex`
- **Compiled Reference PDF:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/journal1_mathematical_model.pdf`
- **Lock Status:** `LOCKED (chmod 444 read-only + SHA-256 verified)`
- **SHA-256 Checksum (`.tex`):** `1142ac682aac709fc9f5d114b3b78009a71edbe3d9f412bf1e3326734c6949a0`
- **SHA-256 Checksum (`.pdf`):** `c3065847cf6f47a2ff74990b4df6e2694f5ce323cfc47a1a7622a05257320cfc`
- **Verification Command:** `sha256sum -c /home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/HARDENED_MODEL_LOCK.sha256`

---

## 2. Workspace Layout & Host Environment Reference

### 2.1 Directory Map

```text
/home/mr14aco/SDN_WiFi_Multicast_FEC/
├── AI_MASTER_PLAN.md          # THIS FILE — Master plan, full Thesis/Gemini context, and live tracker
├── read_only/                 # IMMUTABLE INPUTS (NEVER MODIFY)
│   ├── Thesis_M_Robinson.pdf  # Matthew Robinson PhD Thesis (Univ. of Hertfordshire, Jan 2026, 272 pp.)
│   └── Gemini_online_output.txt # Prior Gemini Online roadmap, math draft, LaTeX & MATLAB (1153 lines)
├── mathematical_model/        # Task 1 evaluation report + Task 2 hardened IEEEtran LaTeX model & checks
├── matlab/                    # Task 3 MATLAB analytical reference suite, Monte Carlo checks & curves
├── ns-3/                      # Task 4 specs (`ns-3/specs/`), Task 5 NS-3 tree & module, Task 6 experiments
├── journal_1_writing/         # Journal 1 manuscript assets, figures, tables (Wired-SDN + Non-SDN AP)
├── journal_2_writing/         # Reserved for future Journal 2 (Edge SDN-AP — untouched in Journal 1)
└── physical_testbed/          # Reserved for Task 7+ (Pi SDN testbed — do not touch until Task 7)
```

### 2.2 Verified Host System Capabilities (Audited 2026-12-07)

- **OS & Hardware:** Ubuntu 24.04.5 LTS (Linux x86_64), 20 CPU threads (`nproc = 20`), 31 GiB RAM.
- **Installed Build & Analysis Tools:**
  - `g++` 13.3.0, `cmake` 3.28.3, `python3` 3.12.3
  - `matlab` (`/usr/local/bin/matlab` — directly available for Task 3 via `matlab -batch "..."`!)
  - `pdftotext` (`/usr/bin/pdftotext`, Poppler utilities), `pdfinfo` (`/usr/bin/pdfinfo`)
  - `tectonic` (`/home/mr14aco/.local/bin/tectonic` v0.17.0 — user-space LaTeX engine with cached TeX Live CTAN bundle including `IEEEtran.cls`, `amsmath`, `mathtools`, `bm`, `booktabs`, `algorithm2e`, and T1 Type1 fonts in `~/.cache/Tectonic`)
  - C++ libraries present: Boost 1.83 (`libboost1.83-dev`), Eigen 3.4 (`libeigen3-dev`), GSL 2.7 (`libgsl27`), SQLite 3.45 (`libsqlite3-0`). *(Note: `libraptor2-0` on host is RDF XML parser, NOT RFC 6330 RaptorQ!)*
- **Tools Missing / To Install When Reached:**
  - **Task 5 Prerequisite:** Bootstrap `ns-3.40` + `ofswitch13 5.2.3` (auto-building `BOFUSS` commit `1b6106e3e3814c50b323e43b6bb2dec5ab13ffe7`, with `ofswitch13-3_40.patch` applied) inside `/home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/ns-3.40/` per `ns-3/specs/00B_Module_Layout_and_Worker_Orchestration_Contract.md` (`WP-0`). All build tools (`g++ 13.3`, `cmake 3.28`, `ninja`, `make`, `pkg-config`, `git`, `patch`, `libboost 1.83`) are verified present on host; AL-FEC uses the lean pluggable `IFecBlockCodec` (`Rfc6330KernelBlockCodec`) requiring zero external RaptorQ libraries in NS-3.

---

## 3. Complete Scientific Context From `read_only/` Inputs (All Chapters Read)

All 272 pages (12,227 extracted lines: Front Matter, Chapters 1–8, References [1]–[159], and Appendices A–C) of `Thesis_M_Robinson.pdf` and all 1,153 lines of `Gemini_online_output.txt` have been read in full. Key details are archived below so no context is ever lost across sessions.

### 3.1 Complete Chapter-by-Chapter Summary of `Thesis_M_Robinson.pdf`

- **Front Matter & Patents (pp. i–xxi):**
  - Author: Matthew Robinson (PhD Thesis, University of Hertfordshire, January 2026), *"Software Defined Networking Enabled Satellite and Terrestrial Distribution Networks"*.
  - Core patents on dynamic SDN-controlled layered multicast FEC: GB2612705A / WO2023079287A1 (*"Improvements to video data distribution networks"*, Global Invacom Ltd., filed Nov 2022, published May 2023), plus prior ICTON 2016/2017, SPIE 2015, and IET 5G book chapter publications.

- **Chapter 1 — Introduction (pp. 1–7):**
  - Motivates multicast over Wi-Fi via exponential mobile/IP traffic growth (Ericsson 2021–2025 reports, BBC iPlayer live traffic growth to 21%, UK IP television transition via Freely).
  - Contrasts cellular eMBMS/MBS (large cell footprint, dedicated middleware/UE requirements) against Wi-Fi multicast (commodity UEs, small cell granularity allowing per-AP stream customisation, but lacking native MAC ARQ/HARQ up to 802.11ax).
  - Introduces Global Invacom's **Bx-WiFi** (SatIP + RaptorQ AL-FEC + Wi-Fi multicast) and identifies its core flaw: static worst-case 40% FEC provisioning across all APs wastes wireless airtime and suppresses co-channel unicast throughput.
  - Defines 4 Research Aims and 7 Research Objectives (RO1–RO7), including NFV/network-slicing readiness and HetNet offloading.

- **Chapter 2 — Literature Review: SDN for Cellular, Wi-Fi, and Video Distribution (pp. 8–43):**
  - Reviews centralised vs. flat (East/West) vs. hierarchical SDN control planes, OpenFlow flow tables, and network slicing (`FlowVisor`, `OpenVirteX`, datapath-centric virtualisation, 5G SBA slices for eMBB/mMTC/URLLC, C-RAN/Cloud-RAN/Xhaul, CPRIoE/eCPRI, IEEE 802.1Qbu/Qbv TSN, PON SDN, and IMT-2030 / 6G digital-twin & sensing use cases).
  - Reviews SDN in Wi-Fi: `Odin` LVAPs (OpenWrt + OVS), VLAN service slicing, RSSI/load-aware AP association (tested in NS-3 + POX/Floodlight [108]), `SDNMesh`, load-balanced handovers, POF wireless slicing, and Noh et al. [120] multi-AP unicast fountain-coded DASH over multi-dongle UEs (contrasted against true single-radio 802.11 multicast).
  - Reviews multicast error recovery: systematic **RaptorQ (RFC 6330)** vs. Type 1/2/3 **HARQ** (ruled out for commodity Wi-Fi due to lack of MAC/PHY support and NACK/ACK feedback storms).
  - Details IEEE 802.11 timings (Table 2, p. 34: 5 GHz slot $\sigma = 9\,\mu\text{s}$, $\text{SIFS} = 16\,\mu\text{s}$, $\text{PIFS} = 25\,\mu\text{s}$, $\text{DIFS} = 34\,\mu\text{s}$; $1\,\text{TU} = 1024\,\mu\text{s}$), true L2 multicast (`01:00:5E:xx:xx:xx`) with multicast-to-unicast disabled, and **DTIM buffering** (20 TU = $20.48\,\text{ms}$ in Bx-WiFi; multicast bursts contend/initiate after beacons using PIFS priority ahead of DIFS unicast traffic).
  - Reviews video SDN works (MPTCP GA routing [140], MEC DRL A3C [141], Q-learning multimedia routing [142], `OSCAR` VRP/VTF MILP multicast transcoding [143], `SDN@Play` [151], and Shen's OpenFlow SVC multicast layer control [152]).
  - Documents baseline Bx-WiFi parameters (Table 1, p. 31: 802.11n 20 MHz, 1 spatial stream, 52 data subcarriers, QPSK 3/4 = HT-MCS 2 = 19.5 Mbps, 800 ns GI, $4\,\mu\text{s}$ symbol; 200 ms RaptorQ window; static 40% loss protection consuming 53.5% of total Bx-WiFi bandwidth; `239.1.0.0:5000` source & `239.1.0.1:5001` FEC).

- **Chapter 3 — Wired-SDN Architecture & Theoretical Formulation (pp. 44–69) [CORE JOURNAL 1 FOUNDATION]:**
  - *Section 3.2 (Eq. 5–12):* Static Bx-WiFi formulation: window $T_w$, source packets $x_w = \{x_1, \dots, x_K\}$, mean-rate symbol threshold $N = \lceil (K + \delta)/(1 - \ell_{\text{static}}) \rceil$ ($\delta = 2$), $R = N - K$, pre/post-FEC packet error rates $\varepsilon_{\text{pre}}, \varepsilon_{\text{post}}$.
  - *Section 3.3 (Eq. 13–22, Fig. 18–23, Tables 4–6):* Airtime competition model deducting $N_{\text{AP}} T_{\text{admin}}$ and $T_{\text{mc}}$ from 1 s to predict saturated co-channel unicast A-MPDU goodput ($B = 11$ packets/block observed on Netgear R7000, $1470\text{ B}$ payload, RTS/CTS + Block ACK across HT-MCS 0–7, 6.5–65 Mbps). Validated experimentally in a screened room on Channel 56 (AP1 multicast 0–14 Mbps at MCS 2; AP2 unicast 60 Mbps iPerf across MCS 0–7). Derives linear relation $D_u = M \cdot D_m + C$ (Table 5) and shows reducing FEC from 40% to 20% across 4 streams reclaims ~9 Mbps (+53%) unicast throughput at MCS 7.
  - *Section 3.4 (Fig. 24–34):* **University of Hertfordshire 3-AP Field Trial** (~85–120 concurrent student sessions in a lecture theatre). Empirically proves (i) packet loss distributions differ markedly across APs and over time, and (ii) 100% lossless targeting would require 89% static FEC due to extreme outlier devices, whereas targeting $\gamma = 0.95$ (95% lossless cohort via ECDF) drastically cuts required FEC and frees per-AP unicast capacity.
  - *Sections 3.5–3.6 (Eq. 23–32, Fig. 35–37):* Proposes **Wired-SDN cumulative FEC layering** (inspired by SVC enhancement layering [152], but preserving lossless payload quality by dropping unneeded RaptorQ parity layers $\mathcal{B}_n$ instead of video quality layers!). Supports either VNF-based FEC layer labelling (Fig. 36) or integrated head-end labelling (Fig. 37). Formulates layer tuples $T_0, T_1 \dots T_{N_{\text{layers}}}$, UE feedback $(\varepsilon_{\text{pre}}, \varepsilon_{\text{post}}, a_j, s_i)$, per-AP ECDF quantile $l_j^* = \min\{l : F_{\varepsilon_{\text{pre}}}^{(j)}(l) \ge \gamma\}$, path rule set size $|\mathcal{R}_{i,j}|$ (Eq. 30), and switch TCAM utilisation $\eta_v = r_v / C_v$ (Eq. 31–32, including slice SLA capacity $C_v$).

- **Chapter 4 — Wired-SDN Testbed Design, Implementation & Demonstration (pp. 70–107) [CORE JOURNAL 1 FOUNDATION]:**
  - Explains why multi-second asynchronous control (e.g., 10 s UE reporting) works: 200–1000 ms AL-FEC blocks absorb millisecond PHY coherence fluctuations while SDN tracks sustained interference/channel trends.
  - Implements hybrid testbed: SatIP server ($7 \times 188\text{ B}$ TS packets per UDP datagram, $K_{\text{pkt}} = 35$ packets = $K = 245$ symbols per 200 ms window) -> Python multi-threaded `FEC Splitter` (divides first RTP seq by 7 to assign cumulative IPv4 multicast addresses `239.1.0.x`) -> 3-switch Mininet Open vSwitch wired SDN topology bridged to physical Intel I350 GbE NICs -> POX SDN controller (`Network Discovery` via 1 Hz LLDP port cookies, `Network`, `Video Stream`, `AP`, `Video Stream to AP Path` using `networkx` Dijkstra, and `Switch` handling ARP/DHCP/unicast/multicast + **egress-switch OpenFlow header rewrite** back to `239.1.0.1` so `FEC Combiner` on the UE can be omitted!) + `Matlab Rx` UDP listener -> MATLAB Analysis VM polling BBC REST/DB logging server -> unmodified Netgear R7000 AP -> 25–50 Raspberry Pi 3B+ wireless UEs (out-of-band Ethernet for SSH orchestration only).
  - **Crucial Empirical Detail in Ch. 4 Fig. 53 (pp. 89–90):** Whereas Ch. 3 Eq. 7 and Ch. 5 Table 11 state symbol overhead $E = 2$, the actual live MATLAB controller pseudocode (Fig. 53) used $K = 245$, **$E = 30$ symbols**, `FEC_Symbols_Per_Packet = 7`, **`Min_FEC_Layers = 5`**, `Max_FEC_Layers = 100`, and took **`maximum(UUID[pre-FEC])` over a 30 s sliding window** before computing the 95% ECDF! That extra conservative margin ($E=30$, floor of 5 packets, and 30 s per-UE max) masked the finite-block Binomial variance bug in hardware testing at the cost of heuristic over-provisioning.

- **Chapter 5 & Appendix B — Wired-SDN Experimentation & Probabilistic Airtime Model (pp. 108–143, 245–247) [CORE JOURNAL 1 FOUNDATION]:**
  - *Section 5.2:* Tests continuous WGN via Anritsu MS2690A + log-periodic antenna (rejected because Wi-Fi hits a sharp digital SNR cliff at $-8\text{ dBm}$, disassociating STAs before exercising gradual FEC adaptation) vs. **variable duty-cycle bursty WGN** ($0\text{ dBm}$ power, $T_{\text{cyc}} = 10\text{ ms}$, $T_{\text{on}} \in \{0, 1, \dots, 7\}\text{ ms}$; STAs stayed associated up to 6:4 / 7:3).
  - *Sections 5.3–5.5:* Co-channel Channel 56 experiments (AP1 multicast locked to MCS 2; AP2 saturated unicast iPerf locked to MCS 6; 15-minute runs per duty cycle; wired OVS SDN vs. legacy non-SDN 40% FEC). SDN maintained $\approx 0\%$ post-FEC median/IQR loss for the top 95% UEs (outperforming static 40% FEC at 4:6 and 5:5!) while increasing mean co-channel unicast goodput across every duty cycle (+5.9% at no noise, +0.3% to +4.1% under interference).
  - *Section 5.6 & Appendix B (Eq. 35–52, Tables 11–13, Fig. 96–102, 177):* Formulates the Unicast Bandwidth Availability Model under periodic bursty interference, introducing overlap $P_{\text{overlap}}(\tau) = (T_{\text{on}} + \tau)/T_{\text{cyc}}$, adaptive expansion $\alpha = \frac{1}{K}\lceil (K+E)/(1-L) \rceil$, UE uplink report airtime $\mathbb{E}[T_{\text{reports}}]$ ($N_{\text{UE}}=50, f_{\text{report}}=0.1\text{ Hz}, S_{\text{report}}=275\text{ B}$, rightly excluding idle UE backoff slots), carrier-sense delay $2\delta_{\text{CS}} = T_{\text{on}}^2 / T_{\text{cyc}}$, 6-stage binary exponential backoff ($CW \in [15, 1023]$), and empirical calibration offset $C_{\text{cal}}$ ($C_{\text{cal}} = -0.0646$ in Table 13 vs. $0.12$ in App. B, with $\text{PER}_{\text{mc\_int}} = 0.45, \text{PER}_{\text{uc\_int}} = 0.85$). Model matches qualitative downward trend but over-predicts unicast bandwidth severely at high duty cycles (6:4 and 7:3).

- **Chapter 6 — Edge SDN-Enabled APs (SDN-APs) Architecture & Implementation (pp. 144–181) [JOURNAL 2 TERRITORY, WITH USEFUL PROTOCOL INSIGHTS]:**
  - Moves OpenFlow filtering out of the wired core into an **Edge SDN-AP** (implemented via an inline Raspberry Pi 4B with dual ASIX AX88179 USB3 GbE NICs at MTU 1530 running Open vSwitch in front of a Netgear R7000 AP, because commercial Aruba OpenFlow APs and open-source OpenWrt `ath9k`/`ath10k` drivers had poor multicast support) over an unmanaged legacy L2 Ethernet switch (IGMP snooping disabled).
  - Migrates controller from POX (OF 1.0) to **Ryu (OpenFlow 1.3)** (`Bx-WiFi_fec_analysis` + `Bx-WiFi_of13` using `OFPP_NORMAL` default rule + per-port drop/forward rules tracked via cookies) and migrates head-end to x86 `BxServer` + local logging DB.
  - **Key Protocol Evolution in Section 6.5.3 (pp. 164–168):** Updates `FEC_Splitter.py` to keep the FEC multicast destination IP constant and instead **relabel UDP source ports (`60000`–`60099`)**, while updating the UE socket to receive from wildcard source ports (eliminating egress header rewriting!). However, instead of exact RaptorQ Binomial math or bitwise port masks, Ch. 6 fits an empirical regression $y = 0.141 e^{0.0428 L}$ (Eq. 57–58, Table 14) to map packet ratios to integer loss-percentage ports and installs $1 + N_{\text{total\_layers}}$ individual OpenFlow rules per stream (Eq. 53–56).

- **Chapter 7 & Appendix C — SDN-AP Experimentation, Multi-Stream & Non-Video Data Carousel Model (pp. 182–219, 248–250) [JOURNAL 2 TERRITORY, WITH KEY MODELLING INSIGHTS]:**
  - Runs Test Suite 1 (1 stream, 50 UEs: +0.7% to +2.5% unicast gain, plus an anomalous ~8% jump at 3:7) and Test Suite 2 (2 streams, $2 \times 25$ UEs with independent simultaneous SDN FEC loops: +6.6% to +13.6% unicast gain, 0% post-FEC loss for top 95% UEs).
  - **Important Non-Video Multicast Precedent (Section 7.5.1, Eq. 59–61):** Models `BxServer`'s continuous **multicast UDP Data Carousel** ($\lambda_{\text{dc}} = 30.55\text{ Hz}$, $1030\text{ B}$ UDP payload distributing application assets/files) alongside multi-stream video (`Eq. 62–65`), requiring $C_{\text{cal}} = +0.17$ in Table 18 / App. C!
  - **Author's Own Critical Self-Diagnosis of Testbed & Model Discrepancies (Sections 7.3.2 & 7.5.2, pp. 195, 210–212):**
    1. *Harmonic oscillation artifact (p. 195):* Explicitly notes that the deterministic 10 ms repeating AWG noise source and the periodic beacon frame interval oscillate/beat together (explaining the 3:7 outlier!).
    2. *Lack of spatial diversity in lab rack (pp. 210–212):* Stacking 25–50 identical Broadcom `BCM43438` Pis inside a $35 \times 25 \times 20\text{ cm}$ cuboid forced nearly identical SNR/interference across all UEs (unlike the spatially dispersed 3-AP UH lecture-theatre trial in Section 3.4).
    3. *Idealised airtime packing & backoff approximations (p. 211).*
  - *Section 7.5.3 (Eq. 66–69, Fig. 171–173, Table 20):* Proves exact **linear scaling** of reclaimed unicast bandwidth with the number of concurrent multicast streams ($1\times, 2\times, 3\times, 4\times$: e.g., $5.32 \to 21.28\text{ Mbps}$ at 0% loss, $3.24 \to 12.95\text{ Mbps}$ at 20% loss).

- **Chapter 8 — Conclusion, Contributions & Future Directions (pp. 220–227):**
  - Summarises both architectures (Wired-SDN in Ch. 3–5 = **Journal 1**; Edge SDN-AP in Ch. 6–7 = **Journal 2**), VNF/network-slicing compatibility, and patent filings.
  - *Section 8.5 Future Directions:* Explicitly proposes (1) dynamic multicast PHY MCS + FEC trade-off on SDN-APs (**reserved for Journal 2!**), (2) statistical/scheduled subset UE feedback reporting to avoid uplink feedback storms at $10^4$ UEs, (3) 4G/5G eMBMS/MBS core-to-gateway SDN FEC pruning & Wi-Fi/cellular HetNet integration, and (4) hybrid multicast + selective unicast top-up repair for extreme outlier UEs.

### 3.2 Consolidated List of Thesis Math Flaws vs. Gemini Online Proposals

`Gemini_online_output.txt` (1,153 lines) proposes upgrading the Thesis Chapters 3–5 Wired-SDN system into a rigorous Q1 IEEE journal targeting **ubiquitous multicast UDP** (RFC 6681 FECFRAME + RFC 6330 systematic RaptorQ) by resolving six mathematical defects in the Thesis:
1. **Codec-Agnostic Ubiquitous Multicast UDP Generalisation:** Replaces MPEG-TS/RTP video assumptions with arbitrary sequenced UDP ADU source blocks $(T_{w,i}, K_{\text{pkt},i}, G_i, S_{\text{sym},i}, \epsilon_{\text{blk},i}, \gamma_i)$ and multi-group per-UE subscriptions $\Psi(u,t) \subseteq \mathcal{S}$ (naturally encompassing telemetry, digital-twin sync, edge model/firmware push, map tiles, data carousels, and real-time media).
2. **Packetised RaptorQ Binomial-Tail Sizing:** Replaces deterministic mean-rate sizing $N = \lceil (K+E)/(1-L) \rceil$ (which fails ~25–30% of finite blocks at $E=2$ and required ad-hoc $E=30$, 5-layer floors, and 30 s max-filters in Ch. 4 Fig. 53) with exact Binomial packet-arrival tail summation over RFC 6330's $10^{-2(\delta_{\text{sym}}+1)}$ failure law, a closed-form Gaussian-quantile repair approximation (**Proposition 1**), and Beta-Binomial cold-start regularisation.
3. **Dual-Loop Post-FEC Conformal Calibration & Utility Optimisation:** Supplements open-loop spatial ECDF quantile selection with a post-FEC outer offset $\Delta r_{i,j}(t_m)$ (**Proposition 2**) and a multi-flow airtime–reliability Lagrangian utility selector solved via upper-concave-envelope MCKP (**Proposition 5**).
4. **Upstream Multicast Tree Pruning & OpenFlow 1.3 Bitwise Port-Mask Compression:** Replaces per-layer exact flow rules ($O(L_{\max})$ rules per switch in Ch. 3 Eq. 30–31 and Ch. 6 Eq. 53–54) with post-order downstream maximum pruning $k_i^{\max}(v,t)$ and power-of-two aligned UDP source-port masking (`0xC000 = 49152` base), compressing flow entries to $\operatorname{popcount}(\kappa_d) = O(\log_2 L_{\max})$ (**Proposition 3**).
5. **Memoryless Alternating-Renewal Interference & Zero-Calibration ($C_{\text{cal}} = 0$) 802.11 Airtime Budget:** Replaces deterministic periodic overlap $(T_{\text{on}}+\tau)/T_{\text{cyc}}$ (which exceeded 1 and caused the harmonic beacon-beating artifact noted on Thesis p. 195) and eliminates the drifting calibration fudge factor ($C_{\text{cal}} \in \{-0.0646, +0.12, +0.17\}$) using exact IEEE 802.11a/n symbol-ceiling PPDU durations, unified hidden-node ($\chi_{\text{CCA}}=0$) vs. carrier-sensed ($\chi_{\text{CCA}}=1$) exponential residual-idle overlap (**Lemma 1**), CCA-blocked airtime $\rho_{\text{int}} = \chi_{\text{CCA}} d_{\text{int}}$, Mode A (DTIM/TXOP SIFS burst) vs. Mode B (EDCA contention), and retrying consolidated uplink feedback airtime.
6. **Renewal-Reward Unicast A-MPDU Goodput & Multi-Flow Scaling:** Fixes Thesis Eq. 48–52 (which counted `DIFS + T_vul` only once across 6 retry stages and mixed 802.11a 14-byte ACKs with 11-frame 802.11n A-MPDUs) via a Renewal-Reward formulation counting full frame exchange duration on every retry stage and partial subframe survival under Compressed Block ACK (**Proposition 4** & **Corollary 1**).

---

## 4. Detailed Step-by-Step Execution Plan (Tasks 1 to 7+)

### TASK 1: Rigorous Evaluation of Gemini Online's Thoughts & Mathematical Model Changes

- **Goal:** Critically evaluate whether Gemini Online's roadmap, positioning, and mathematical model changes (`read_only/Gemini_online_output.txt`) are genuinely top-tier Q1 IEEE Transactions quality—keeping only the core architectural concept from `read_only/Thesis_M_Robinson.pdf` and rebuilding all mathematics and system mechanisms from first principles without being constrained by flawed Thesis equations, legacy Bx-WiFi constants, or unverified claims in `Gemini_online_output.txt`. **Every claim, equation, proof, algorithm, and MATLAB line in `Gemini_online_output.txt` must be audited independently—nothing is accepted on faith.**
- **Mandatory 9-Point Technical & Mathematical Audit Checklist:**
  1. **First-Principles Concept Extraction vs. Legacy Thesis Baggage:** Separate the core novel concept (wired-SDN upstream-pruned cumulative AL-FEC layering over unmodified non-SDN Wi-Fi APs) from legacy Thesis/Bx-WiFi artefacts that must be discarded or generalised (video-only framing, ad-hoc heuristics, hardware-specific quirks) and verify whether `Gemini_online_output.txt` still carries over any arbitrary Bx-WiFi assumptions unnecessarily.
  2. **Packetised RaptorQ & Proposition 1 (Gaussian-Quantile Bound) Audit:**
     - Check RFC 6330 $10^{-2(\delta_{\text{sym}}+1)}$ validity and RFC 6681 variable-length UDP ADU block padding/shortening.
     - Test Eq. (7) numerically against exact Binomial Eq. (6) over exhaustive parameter grids $(K_{\text{pkt}} \in [5, 500], G \in [1, 16], l \in [0, 0.90], \epsilon_{\text{blk}} \in [10^{-5}, 10^{-2}])$: check whether omitting a Binomial continuity correction causes $\tilde{r}_i < r_i^*$ (under-prediction!) in skewed regimes—if so, determine whether it is an *approximation* or derive a true conservative analytical upper bound!
  3. **Dual-Loop Conformal Offset & Proposition 2 Audit (Critical Consistency Check!):**
     - Audit Eq. (11)–(15) and Appendix B proof:
       - **Cohort-Mean vs. Outlier-Quantile Mismatch:** $\bar{e}_{i,j}(t)$ in Eq. (11) averages post-FEC block failures across **all** UEs in $\mathcal{U}_{i,j}(t)$ (including the $1-\gamma_i$ outlier UEs intentionally excluded by the $\gamma_i$-quantile!). If $1-\gamma_i$ outliers fail 100% of blocks while the protected $\gamma_i$ UEs experience residual block failure $\epsilon \in (0, \epsilon_{\text{blk},i}]$, then $\bar{e}_{i,j} \approx (1-\gamma_i) + \gamma_i \epsilon > 1-\gamma_i$, causing Eq. (12) to ratchet $\Delta r_{i,j}$ upward endlessly trying to rescue the excluded outliers, OR check whether the spatial target is per-block cohort coverage vs. per-UE SLA!
       - **Units & Convergence Timescale:** $\Delta r_{i,j}$ has units of *repair datagrams*, whereas $\eta_{\text{up}}(\bar{e}_{i,j} - (1-\gamma_i))$ with $\eta_{\text{up}} \le 1$ moves by at most $< 1-\gamma_i$ or $< 1$ packet per 10 s control epoch (taking minutes to add 10 repair packets!), and check the Appendix B proof step claiming $r_i^*(l;\epsilon_{\text{blk},i}) \ge 1$ always holds and upper clipping never activates under non-unit layering $C_i(k)$ or $k_{\min,i} > 0$.
  4. **Policy B Lagrangian Utility & Proposition 5 (MCKP Upper-Concave-Envelope) Audit:**
     - Check whether switching penalty $-\xi |k_{i,j} - k_{i,j}(t-\Delta t)|$ violates anything in the Graham-scan envelope proof, verify how $\tilde{C}_{i,j}(k,t) = \max(0, C_i(k) - \lceil \Delta r_{i,j}(t)\rceil)$ shifts the utility curve in the right direction (check sign: subtracting $\Delta r > 0$ makes the model pessimistic so argmax picks a *larger* $k$—verify consistency!), and check co-channel multi-AP airtime budget coupling when $|\mathcal{A}_{\text{mc}}(c)| > 1$.
  5. **OpenFlow 1.3 Bitwise Port-Masking & Proposition 3 Audit:**
     - Check the arbitrary-base dyadic cover bound Eq. (20) ($2\lfloor \log_2 L_{\max,i}\rfloor + 2$ vs. exact tightest dyadic segment-tree bound $2\lfloor \log_2(L+1)\rfloor$ or $2\lceil \log_2 L\rceil - 2$, and whether disjoint intervals $[a_d, b_d]$ vs. nested priority prefixes reduce the constant factor).
     - Check the aligned-base `popcount` formula Eq. (21) and modulus $2^{\lceil \log_2 L_{\max,i}\rceil}$ (line 318, which fails at $\kappa_d = L_{\max,i} = 2^m$!) vs. $2^{\lfloor \log_2 L_{\max,i}\rfloor + 1}$ (line 440/708, which succeeds!).
     - Check **Upstream Port-Masking vs. Egress Header-Rewrite Compatibility**: if switch $v = v_{\text{eg}}(j)$ both feeds local AP $j$ (needing `Set-Field` port rewrite for legacy sockets) AND forwards downstream to child switch $w$ (needing original un-rewritten `udp_src` for $w$'s port-mask rules!), verify how OpenFlow 1.3 `OFPGT_ALL` group buckets or action ordering must be formulated mathematically and architecturally.
  6. **Alternating-Renewal Interference (Lemma 1) & Airtime Budget Audit:**
     - Check Appendix D carefully: under $\chi_{\text{CCA}}=1$ (carrier-sensed interference), frames queued *during* an `ON` burst do **not** start at a stationary random point inside `OFF`; they contend immediately at the `ON -> OFF` boundary (after DIFS/PIFS + backoff), where the full idle period $T_{\text{off}} \sim \operatorname{Exp}(1/\bar{T}_{\text{off}})$ also has the same exponential distribution by memorylessness! Verify whether memorylessness makes $\exp(-\tau/\bar{T}_{\text{off}})$ exact even at the `ON -> OFF` boundary, AND check what happens to DIFS/backoff freezing during `ON` bursts and post-burst collisions between co-channel APs!
     - Check Mode A (DTIM / PIFS + SIFS burst) vs. Mode B (EDCA contention) framing details (e.g., non-QoS 24 B vs. QoS 26 B MAC header, LLC/SNAP 8 B, FCS 4 B, beacon PIFS vs. DTIM burst initiation).
  7. **Renewal-Reward Unicast Goodput (Proposition 4) & Corollary 1 Audit:**
     - Verify Renewal-Reward expectation $\mathbb{E}[S_{\text{reward}}]/\mathbb{E}[T_{\text{cycle}}]$ across finite retry limit $N_{\text{retry}}$ (specifically checking stage $r = N_{\text{retry}}$ packet drop vs. surviving subframe reward, `p_hs` and `p_hdr` vulnerability durations, `B=1` ACK vs. `B>1` Compressed Block ACK, and `pall_sub` under bursty vs. i.i.d. subframe errors).
     - Verify multi-AP and multi-flow scaling in Eq. (40)–(41) when multiple co-channel APs contend or when UEs subscribe to overlapping flow subsets.
  8. **Gemini MATLAB Script Bug Audit (Lines 836–1153):**
     - Document concrete bugs in `wired_sdn_multicast_udp_model.m` (e.g., `S_flows=1` passed in line 936 while plot title says `S=2 Flows` in line 954; `p_hs` / `p_hdr` multiplying `overlap_prob` by `p_ctrl_int` assuming `p_ctrl_0 = 0`; `L_mac_nonqos` used in HT frames where 802.11n requires QoS Data headers for HT PPDUs!; multi-AP scaling omissions).
  9. **Journal 1 Positioning & Scope Check:**
     - Confirm Q1 IEEE venue fit (e.g., *IEEE TNSM*, *IEEE TWC*, *IEEE TMC*, *IEEE TBC*) and verify clean separation from Journal 2.
- **Deliverables:**
  - `/home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/Task1_Evaluation_Report.md`
  - `/home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/audit_task1.py` (reproducible numerical verification & counterexample tests)
- **Verification Gate:** User reviews Task 1 evaluation findings and approves mathematical refinements for Task 2; update `AI_MASTER_PLAN.md`.

---

### TASK 2: Formulate, Verify & Harden the Ubiquitous-UDP Mathematical Model in IEEE LaTeX

- **Goal:** Formulate the complete, corrected, 100% mathematically rigorous model for **Wired-SDN with unmodified Non-SDN Wi-Fi APs supporting variable AL-FEC over ubiquitous multicast UDP**, write it in standalone `IEEEtran.cls` LaTeX, compile & check every proof and equation, and **harden** the LaTeX so it cannot change.
- **Concrete Sub-Tasks:**
  1. **Install/Verify LaTeX Toolchain:** Ensure `pdflatex` + `IEEEtran.cls` + standard IEEE math/algorithm/table packages compile cleanly on this host.
  2. **Complete Ubiquitous-UDP Mathematical Formulation:**
     - Formulate generic application-agnostic UDP ADU streams (covering telemetry, digital-twin state sync, industrial pub/sub, edge AI model/firmware/carousel push, vehicular sensor tiles, and real-time media) via RFC 6681 / RFC 6330 block parameters $(T_{w,i}, K_{\text{pkt},i}, G_i, S_{\text{sym},i}, R_{\max,i}, \epsilon_{\text{blk},i}, \gamma_i)$ and arbitrary multi-flow UE subscriptions $\Psi(u,t) \subseteq \mathcal{S}$.
     - Resolve every mathematical defect uncovered in Task 1 (exact 802.11n QoS HT framing, airtight RaptorQ Binomial-tail & closed-form bound with proven conservatism/conditions, consistent dual-loop / utility / open-loop ECDF control laws, exact OpenFlow 1.3 tree pruning & bitwise port-mask theorems including egress rewrite group-bucket semantics, exact alternating-renewal interference & zero-calibration airtime budget $C_{\text{cal}}=0$, and exact Renewal-Reward unicast goodput & multi-AP/multi-flow scaling laws).
  3. **Write & Compile IEEE-Style LaTeX:**
     - Author `/home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/journal1_mathematical_model.tex` (`\documentclass[journal]{IEEEtran}`).
     - Compile to `journal1_mathematical_model.pdf` with zero errors, zero undefined references, and clean two-column equation layout (zero overfull margin collisions).
  4. **Independent Python Symbolic/Numerical Audit Before Hardening:**
     - Run `/home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/verify_hardened_model.py` checking every equation, proof step, limit ($l \to 0, l \to 1, d_{\text{int}} \to 0, d_{\text{int}} \to 1$), port-mask cover across all $1 \le \kappa \le L_{\max}$, and Monte Carlo renewal/Binomial simulations.
  5. **Harden the LaTeX Specification:**
     - Compute and store SHA-256 hash in `/home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/HARDENED_MODEL_LOCK.sha256` and Section 1.2 of `AI_MASTER_PLAN.md`.
     - Lock `journal1_mathematical_model.tex` and `HARDENED_MODEL_LOCK.sha256` read-only (`chmod 444`).
- **Verification Gate:** Clean `pdflatex` PDF build + 100% pass on `verify_hardened_model.py` + user sign-off + `chmod 444` & SHA-256 lock recorded in `AI_MASTER_PLAN.md`.

---

### TASK 3: MATLAB Implementation & Validation of the Hardened Mathematical Model

- **Goal:** Build a clean, modular, toolbox-free **MATLAB reference implementation** (`/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab/`) of the hardened Task 2 IEEE LaTeX mathematical model with $C_{\text{cal}} = 0$, validate every analytical subroutine against Monte Carlo discrete-event/stochastic checks in MATLAB, and generate the theoretical reference datasets & curves for Tasks 5 and 6.
- **Concrete Sub-Tasks:**
  1. **Verify Hardened LaTeX Lock:** Run `sha256sum -c mathematical_model/HARDENED_MODEL_LOCK.sha256` before writing a single line of MATLAB.
  2. **Modular MATLAB Architecture (`/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab/`):**
     - `default_system_config.m` — Fully parameterised configuration struct ($C_{\text{cal}} = 0$) covering decoupled source/repair UDP payloads $(G_{\text{src},i}, G_{\text{fec},i}, S_{\text{sym},i}, S_{\text{hdr,src},i}, S_{\text{hdr,fec},i})$, parameterised FEC kernel $(\kappa_{\text{fec},i}, \beta_{\text{fec},i})$, modular feedback period/sampling/schema $(T_{\text{fb},u}, \pi_{\text{fb},u}, \mathcal{F}_{\text{node}}, \mathcal{F}_{\text{flow}}, S_{\text{mtu,fb}})$, $W$-bit OpenFlow layer field ($W \in \{16, 32\}$), IEEE 802.11 PHY/MAC timings, and the 4 **Ubiquitous Multicast UDP Workload Archetypes** (Table II of `journal1_mathematical_model.tex`).
     - `wifi_ppdu_timings.m` — Exact symbol-quantised IEEE 802.11 legacy OFDM and HT-Mixed PPDU (`eq:ppdu_gen`), QoS A-MPDU ($B$ subframes with $L_{\text{delim}}, L_{\text{align}}, \chi_{\text{BA}}$, `eq:ampdu_len`), Mode A (DTIM/TXOP burst) and Mode B (EDCA contention) airtime subroutines (`eq:tau_mac_mc`), and modular feedback fragmentation (`eq:s_fb_schema`–`eq:n_frag_fb`).
     - `raptorq_block_sizing.m` — Exact asymmetric & symmetric Binomial-tail block failure (`eq:p_blk_asym`–`eq:p_blk_sym`), exact minimum repair count $r_i^*$ (`eq:r_star`), Proposition 1 non-asymptotic KL bound $r_i^{\text{KL}}$ and closed-form Chernoff quadratic upper bound $r_i^{\text{Ch}}$ (`eq:r_chernoff`), naive deterministic mean-rate comparator, and Beta-Binomial cold-start predictive failure $\mathcal{P}_{\text{blk}}^{\text{BB}}$ (`eq:beta_binom`, using base MATLAB `gammaln`, `betaln`, `erfcinv`—zero paid toolbox dependencies).
     - `interference_erasure_model.m` — 2-state CTMC transition matrix $\mathbf{P}_c(\Delta t)$ (`eq:ctmc_matrix`), Lemma 1 finite-block burst-erasure variance $\Var_{\text{CTMC}}(E_{\text{blk}})$ (`eq:ctmc_var`), Lemma 2 offset-dependent overlap $P_{\text{ov}}(\tau_{\text{seg}}; \Delta t, \chi_{\text{CCA},j})$ (`eq:p_ov_offset`) & expected in-`OFF` airtime $\bm{\tau}_{\text{off},c}(\tau)$ (`eq:tau_in_off`), and spatial multi-tier SNR/SINR-to-erasure mapping.
     - `sdn_fec_selectors.m` — All control policies: Proposed Open-Loop ECDF ($\kappa_{\text{conf},i}=0$), Policy A Protected-Subcohort Quantile-Conformal SLA Selector (`eq:e_bar_gamma`–`eq:k_qc`, Proposition 2), Policy B Contention-Domain Multi-Flow MCKP Dynamic Programming Solver + Andrew Monotone-Chain Upper Concave Hull dual solver (`eq:v_ij`–`eq:k_util`, Proposition 3), plus competing baselines (Static 40%, SAFEC worst-UE IGMP union, ERED-FEC, MuDRA).
     - `sdn_tree_and_tcam.m` — Arbitrary directed wired-SDN graph $\mathcal{G}=(\mathcal{V},\mathcal{E})$ shortest-path multicast tree builder, post-order upstream pruning $k_i^{\max}(v,t)$ (`eq:k_max_tree`), wired link bandwidth calculator (`eq:wired_bw_prune`–`eq:wired_bw_flood`), and Proposition 4 $W$-bit dyadic CIDR range-to-prefix compiler (Algorithm 1, covering both strict OpenFlow 1.3 $W=32$ `OFPXMT_OFB_IPV4_SRC` CIDR prefixes and $W=16$ L4 masks, unaligned dyadic cover, and OpenFlow 1.0 exact-rule comparator).
     - `unicast_renewal_goodput.m` — Complete zero-calibration channel airtime budget (`eq:rho_int_admin`–`eq:rho_uc`), Proposition 5 $2(N_{\text{retry}}+1)$-state Markov Renewal-Reward saturated unicast A-MPDU goodput $R_{\text{eff},j}^{\text{uc}}$ (`eq:seg_matrix`–`eq:r_eff_closed`), and Corollary 1 multi-AP / multi-flow reclamation $\Delta BW_{\text{uc},j}$ (`eq:delta_bw_uc`–`eq:linear_s`).
     - `validate_matlab_monte_carlo.m` — Automated MATLAB validation suite comparing closed-form analytical outputs against synthetic Monte Carlo packet/burst/backoff/RaptorQ trials and checking exact bitwise port-mask coverage for every threshold $\kappa \in [1, L_{\max}]$.
     - `run_journal1_matlab_benchmarks.m` — Batch runner (`matlab -batch "run_journal1_matlab_benchmarks"`) exporting CSV/MAT reference curves and publication-ready diagnostic plots (`matlab/results/`).
- **Verification Gate:** `matlab -batch "validate_matlab_monte_carlo"` exits with code 0 and 100% assertion pass; all analytical curves generated and saved for direct NS-3 comparison; `AI_MASTER_PLAN.md` updated.

---

### TASK 4: Two-Stage NS-3 Network Decomposition & Exact Implementation Blueprints (`Task 4A` -> `Task 4B`)

- **User-Mandated Staged Workflow:**
  - **Stage 4A (`00_Master_NS3_Functional_Component_Specification.md` — COMPLETED & USER-APPROVED):** Detailed functional specification defining **what** each NS-3 component, 3 topology families, real-network transport protocols, RF noise source modes, UE mobility profiles, true Non-SDN benchmark architectures (`N1`, `N2`, `N3`), literature baselines, and metrics collectors must do (with 1-to-1 parameter mapping to hardened Task 2 LaTeX and Task 3 MATLAB).
  - **Stage 4B (`00B_*.md` and `01_*.md` through `11_*.md` — COMPLETED, AWAITING USER SIGN-OFF):** Exhaustive per-component C++ implementation blueprints specifying **how** each component must be coded in `ns-3.40/contrib/sdn-multicast-fec/` (exact class hierarchies, `TypeId` attributes, byte-level packet `Header` serialisation layouts, socket bindings, `ofswitch13 5.2.3`/`bofuss` `dpctl` message builders, true Non-SDN IEEE 802.1D + RFC 4541 IGMPv2-snooping L2 switches & benchmarks, state machines, timers, and strict file-ownership boundaries so parallel worker subagents can code each component cleanly at low token cost).
- **11 Modular NS-3 Component Blueprints + Master Contract (`ns-3/specs/`):**
  - `00_Master_NS3_Functional_Component_Specification.md` (**Stage 4A Master Functional Spec — DONE**)
  - `01_Topology_Builder_and_Addressing_Blueprint.md` (Component 1: Topologies T1 Co-Channel Benchmark, T2 Multi-Switch Tiered/Mesh Core + Multi-AP, T3 Legacy L2 STP Baseline; IPv4/Multicast/Control addressing)
  - `02_Wire_Headers_and_Modular_Telemetry_Blueprint.md` (Component 2: Byte-accurate `AlFecPayloadHeader`, bitmask-toggled `UeTelemetryReportHeader` + MTU fragmentation, `LldpDiscoveryHeader`)
  - `03_Fec_Tx_Workload_and_Layer_Labeller_Blueprint.md` (Component 3: Ubiquitous UDP ADU generator, decoupled $(G_{\text{src},i}, G_{\text{fec},i})$ systematic GF(256)/RaptorQ codec + analytical kernel mode, Integrated & In-Network VNF $W$-bit layer stamper)
  - `04_Sdn_OpenFlow13_Switch_and_TCAM_Blueprint.md` (Component 4: `OFSwitch13Device` pipeline, static `224.0.0.0/4 -> DROP` rule, $W=32$ `OFPXMT_OFB_IPV4_SRC` CIDR rules, transit-safe `OFPGT_ALL` egress `Set-Field` rewrite, TCAM & per-port byte counters)
  - `05_Sdn_Controller_Tree_Pruner_and_Policies_Blueprint.md` (Component 5: 1 Hz LLDP discovery, ARP/unicast switching, IGMP snooping, Dijkstra tree + post-order $k_i^{\max}(v,t)$, Algorithm 1 $W$-bit CIDR compiler, Policy A Conformal, Policy B MCKP DP, and Baselines B1–B4)
  - `06_NonSdn_WiFi_AP_and_Unicast_Traffic_Blueprint.md` (Component 6: Pure L2-bridged non-SDN 802.11n 5 GHz AP, multicast-to-unicast OFF, Mode A burst & Mode B EDCA, co-channel QoS A-MPDU $B=11$ unicast competition)
  - `07_UE_Stack_Decoder_Feedback_and_Mobility_Blueprint.md` (Component 7: Dynamic IGMP multi-flow subscriptions $\Psi(u,t)$, block decoder, `MonitorSnifferRx` clean-frame SNR/RSSI, real in-band UDP/TCP uplink feedback client, and 4 spatial/mobility/inter-AP roaming profiles)
  - `08_Spectrum_RF_Noise_Source_Blueprint.md` (Component 8: `WaveformGenerator` on `MultiModelSpectrumChannel` supporting Clean, 2-State CTMC Exponential, Periodic 10 ms AWG, and Piecewise Step-Transient schedules across $\chi_{\text{CCA}} \in \{0, 1\}$)
  - `09_Telemetry_Server_and_Metrics_Collector_Blueprint.md` (Component 9: Real in-band wired UDP/TCP Telemetry Server with sliding window $T_{\text{win},i}$ vs. strictly passive ground-truth `WifiPhyStateHelper` airtime & block-delivery CSV logger)
  - `10_Validation_and_Experiment_Runners_Blueprint.md` (Component 10: Task 5 MATLAB cross-validation test suite V1–V6 and Task 6 multi-seed research experiment drivers Exp 1–Exp 5)
  - `11_NonSdn_L2_Switch_and_Benchmark_Systems_Blueprint.md` (Component 11: Authentic Non-SDN IEEE 802.1D L2 switch with toggleable RFC 4541 IGMPv2 snooping + `NonSdnSenderFecAdapter` powering 3 true zero-OpenFlow Non-SDN benchmarks `N1`, `N2`, `N3`)
- **Verification Gates:**
  - *Gate 4A:* User approves `00_Master_NS3_Functional_Component_Specification.md`.
  - *Gate 4B:* Every symbol, header byte, state machine, and isolated file boundary across `01..10` audited for 100% fidelity to hardened Task 2 LaTeX and Task 3 MATLAB; user approves before worker subagents are launched.

---

### TASK 5: Worker-Coded NS-3 Implementation + Lead-Agent ("High Carbon") Validation & Integration

- **Goal & Division of Labour (Explicit User Directive):**
  - **Coding Execution (Low-Token Orchestrated Worker Subagents):** Once Task 4B blueprints are signed off, the user kicks off orchestrator/subagent workers to code the isolated C++ component work packages strictly following `ns-3/specs/01..10`.
  - **Testing, Auditing & Scientific Verification (100% Lead High-Capability Agent — "High Carbon"):** All compilation auditing, debugging, unit testing, quantitative cross-validation against Task 3 MATLAB (`matlab/results/ref_*.csv`) and hardened Task 2 LaTeX, and full closed-loop integration verification are executed directly by the lead high-capability agent to guarantee top-tier Q1 correctness.
- **Concrete Sub-Tasks:**
  1. **Bootstrap NS-3 + `ofswitch13` (`bofuss`):**
     - Download/configure `ns-3.4x` + `ofswitch13` inside `ns-3/` with reproducible CMake build scripts using all 20 host threads (`-j20`).
     - Audit and unit-test `bofuss` `OFPXMT_OFB_UDP_SRC` bitwise masking (`tp_src=val/mask`); if `bofuss` enforces exact-only L4 port matches by default, implement and unit-test full 16-bit OXM mask matching in `bofuss` cleanly so OpenFlow 1.3 port-mask rules execute natively in the switch datapath!
  2. **Implement Custom NS-3 Module (`ns-3/contrib/sdn-multicast-fec/`):**
     - Implement wire headers, Ubiquitous UDP + RaptorQ Tx/Labeller, UE Rx/Decoder/Telemetry client, Logging Server app, OpenFlow 1.3 Controller + all decision/baseline policies, Non-SDN AP & Unicast helpers, Mobility helpers, and `WaveformGenerator` RF Noise Source strictly per `ns-3/specs/00..09`.
  3. **Component-by-Component Validation Against Task 3 MATLAB (`ns-3/contrib/sdn-multicast-fec/test/`):**
     - *Validation 1 (802.11 Framing & Airtime Alignment):* Compare NS-3 PCAP frame durations, beacon airtime, Mode A / Mode B multicast airtime, and saturated A-MPDU unicast goodput directly against `matlab/unicast_renewal_goodput.m` at $C_{\text{cal}} = 0$.
     - *Validation 2 (RF Noise Source & Overlap Lemma):* Compare NS-3 empirical packet erasure rates and AP CCA deferral behaviour across $d_{\text{int}} \in [0, 0.7]$ ($\chi_{\text{CCA}} \in \{0, 1\}$) directly against `matlab/interference_erasure_model.m`.
     - *Validation 3 (Packetised RaptorQ Block Recovery):* Verify empirical NS-3 block failure rates across loss sweeps match `matlab/raptorq_block_sizing.m`.
     - *Validation 4 (OpenFlow 1.3 Tree Pruning & Bitwise Port-Mask Rule Count):* Verify switch flow-table occupancy matches `matlab/sdn_tree_and_tcam.m` (`popcount` formula) exactly, with zero repair packet leakage on pruned wired links.
     - *Validation 5 (End-to-End Real-Transport Closed Loop & Mobility):* Verify UE feedback packets traverse Wi-Fi + OpenFlow switches to the Logging Server, controller updates flow tables dynamically without loops/drops, and roaming UEs trigger clean AP re-association and multicast tree grafting/pruning.
- **Verification Gate:** All automated NS-3 unit and integration tests pass; quantitative NS-3 vs. MATLAB validation table logged; `AI_MASTER_PLAN.md` updated.

---

### TASK 6: Write & Execute Novel Research Experiments (Including Multi-AP & Multi-Multicast Feeds)

- **Goal:** Execute the complete publication-grade experimental campaign showcasing Journal 1's novel contributions, overlaying **Task 3 MATLAB analytical curves** with **Task 5 NS-3 simulation measurements** (multi-seed means + 95% confidence intervals).
- **Required Experimental Suites:**
  1. **Experiment 1 — Zero-Calibration Analytical vs. NS-3 Model Fidelity ($C_{\text{cal}} = 0$):**
     - Sweep interference duty cycle $d_{\text{int}} \in [0, 0.70]$ across Hidden-Node ($\chi_{\text{CCA}}=0$) and Carrier-Sensed ($\chi_{\text{CCA}}=1$) regimes (plus periodic vs. memoryless exponential bursts to demonstrate elimination of the Thesis p. 195 harmonic beacon-beating artifact!).
     - Overlay Task 3 MATLAB theoretical predictions and Task 5 NS-3 results for co-channel unicast goodput, pre-FEC loss, and post-FEC block recovery.
  2. **Experiment 2 — Ubiquitous Multicast UDP Workload Diversity & Finite-Block RaptorQ Sizing:**
     - Evaluate heterogeneous non-video and streaming UDP workloads concurrently (50 ms industrial telemetry / digital-twin sync, 100 ms vehicular/sensor map updates, 200 ms real-time media, 500 ms edge model/data carousel push) with distinct $(T_{w,i}, K_{\text{pkt},i}, G_i, S_{\text{sym},i}, \epsilon_{\text{blk},i}, \gamma_i)$.
     - Contrast Binomial-tail / closed-form repair sizing against naive deterministic mean-rate sizing.
  3. **Experiment 3 — Spatial Diversity, Outlier Immunity & Literature Baselines:**
     - Sweep spatially distributed UE populations ($N_{\text{UE}} \in [10, 150]$ across radial SNR tiers, overcoming the Thesis lab-rack clustering limitation!) and cell-edge outlier fraction (0%–25%).
     - Benchmark Proposed Wired-SDN Policies against all **4 True Non-SDN Architectures** (`N1` Dumb L2 + Static 40%, `N2` IGMP-Snooping L2 + E2E Sender-Adaptive FEC, `N3` IGMP-Snooping L2 + Receiver-Driven SAFEC, and `N4` IGMP-Snooping L2 + In-AP IEEE 802.11aa DMS Multicast-to-Unicast showing the $N_{\text{UE}}$ crossover & outlier rate-collapse), plus **ERED-FEC** and **Windowed Step Heuristic**.
  4. **Experiment 4 — Multi-AP & Multi-Multicast Feed Scalability (Flagship System Showcase):**
     - Multi-switch wired OpenFlow 1.3 core (e.g., 6–8 switches in a tiered core/aggregation/edge topology) feeding **multiple unmodified Wi-Fi APs** (both co-channel overlapping cells and multi-channel distinct interference cells) serving **multiple concurrent multicast UDP feeds** ($S = 1 \dots 8$) with heterogeneous per-UE multi-feed subscriptions $\Psi(u,t)$.
     - Quantify: (a) independent per-(AP, feed) adaptive FEC provisioning, (b) complete upstream pruning of unsubscribed feeds, (c) wired core inter-switch bandwidth savings of upstream ingress/branch pruning vs. edge-only dropping vs. legacy L2 flooding, (d) linear/affine co-channel unicast goodput reclamation scaling vs. $S$ (overlaying Task 3 MATLAB Corollary 1 predictions with NS-3), and (e) OpenFlow 1.3 bitwise port-mask TCAM compression (`popcount` aligned masks vs. unaligned masks vs. OpenFlow 1.0 exact per-layer rules across $L_{\max} \in [16, 128]$).
  5. **Experiment 5 — Non-Stationary Interference Transients & UE Mobility / Inter-AP Roaming:**
     - Step-response trials ($d_{\text{int}}: 0.05 \to 0.45 \to 0.05$) measuring adaptation lag, transient post-FEC outage behaviour, and unicast recovery speed across competing controllers.
     - Mobile UE trials: continuous intra-cell radial/walk mobility and **inter-AP roaming across multiple APs** demonstrating cold-start regularisation, dynamic multicast tree branch grafting/pruning, and sustained SLA compliance.
- **Deliverables:**
  - Automated multi-seed experiment runners & configs in `ns-3/experiments/`
  - Raw & summary CSV/JSON datasets (mean, std, 95% CI)
  - MATLAB/Python IEEE publication figure scripts overlaying MATLAB theory + NS-3 data into `journal_1_writing/figures/`
- **Verification Gate:** All 5 experimental suites complete with multi-seed 95% CIs, MATLAB-vs-NS-3 overlays verified, and `AI_MASTER_PLAN.md` updated.

---

### TASK 7 ONWARDS: Future Physical Testbed Phase (DEFERRED — DO NOT EXECUTE NOW)

- **User Directive:** *"Sixth task onwards [now Task 7+ after inserting MATLAB Task 3] - that I will decide when we get there - but will most likely be re-implementation of my Pi based SDN real-life testbed for testing - do not worry about this for now."*
- **Design Readiness:** Keeping real wire packet formats, standard OpenFlow 1.3 `OFPFlowMod` rules, standard UDP multicast sockets, and in-band UDP/TCP telemetry in Tasks 4–5 guarantees clean portability when the user defines Task 7+.

---

## 5. Quality & Rigour Checklist (Q1 IEEE Standard)

- [ ] **Ubiquitous UDP Generality:** Zero hard-coded dependence on video/MPEG-TS/RTP codecs in the mathematical model, MATLAB suite, NS-3 protocol headers, or SDN controller.
- [ ] **Mathematical Rigour:** Every theorem/proposition/lemma states exact assumptions, domain limits, and complete proofs; zero empirical fudge constants ($C_{\text{cal}} = 0$).
- [ ] **Hardened LaTeX -> MATLAB -> NS-3 Traceability:** 1-to-1 symbol and equation correspondence from `mathematical_model/journal1_mathematical_model.tex` to `matlab/*.m`, `ns-3/specs/*.md`, `ns-3/contrib/sdn-multicast-fec/`, and final experiment figures.
- [ ] **Real-Network Transport:** Zero omniscient cross-node function calls or out-of-simulator shared memory in NS-3 for data, control, or UE feedback traffic.
- [ ] **Statistical Reproducibility:** Deterministic multi-seed RNG control, 95% confidence intervals, warm-up transient exclusion for steady-state metrics, and scripted plot generation.

---

## 6. Quick Commands for Future AI Sessions

```bash
# 1. Check repository status and verify read_only/ is untouched
git -C /home/mr14aco/SDN_WiFi_Multicast_FEC status

# 2. Verify Hardened Task 2 LaTeX Model integrity (mandatory before Tasks 3, 4, 5, 6)
sha256sum -c /home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/HARDENED_MODEL_LOCK.sha256

# 3. Run MATLAB headless validation & full 6-figure benchmark suite (Task 3)
matlab -batch "addpath('/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab'); validate_matlab_monte_carlo"
matlab -batch "addpath('/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab'); run_journal1_model('ShowFigures', false)"

# 4. Incremental Ninja build & validation tests of NS-3.40 + ofswitch13 + sdn-multicast-fec (Task 5)
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/ns-3.40 && ./ns3 build -j20
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/ns-3.40 && ./test.py -s sdn-multicast-fec
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/ns-3.40 && ./ns3 run "test-runner --suite=sdn-multicast-fec --verbose"
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/ns-3.40 && ./build/contrib/sdn-multicast-fec/examples/ns3.40-run-journal1-experiment-default --policy=policy_a --topo=T1 --simSec=30 --warmupSec=5
```

---

## 7. Repository File & Deliverable Registry

*(Update this table every time a project file is created, locked, or retired.)*

| Path (relative to `/home/mr14aco/SDN_WiFi_Multicast_FEC`) | Role / Description | Status | Created / Updated |
| :--- | :--- | :--- | :--- |
| `read_only/Thesis_M_Robinson.pdf` | PhD Thesis by Matthew Robinson (Jan 2026, 272 pp. — all Ch. 1–8 + App. A–C read) | `READ_ONLY` | Initial commit |
| `read_only/Gemini_online_output.txt` | Gemini Online roadmap, math draft, LaTeX & MATLAB (1153 lines — fully read) | `READ_ONLY` | Initial commit |
| `AI_MASTER_PLAN.md` | Self-contained AI Master Plan, full Thesis/Gemini context archive & live tracker | `ACTIVE` | 2026-12-07 |
| `mathematical_model/audit_task1.py` | Executable numerical & continuous-time Monte Carlo verification script for Task 1 (~2 s runtime) | `VERIFIED` | 2026-12-07 |
| `mathematical_model/Task1_Evaluation_Report.md` | Formal Task 1 critical evaluation of Gemini Online thoughts, citations, standards & math proofs | `COMPLETED` | 2026-12-07 |
| `mathematical_model/verify_hardened_model.py` | Independent numerical & continuous-time Monte Carlo verification suite for Task 2 (100% pass across all 5 suites) | `VERIFIED` | 2026-12-07 |
| `mathematical_model/journal1_mathematical_model.tex` | Canonical hardened `IEEEtran.cls` two-column LaTeX mathematical specification (657 lines, 0 warnings/errors/overfulls) | `HARDENED_READ_ONLY` | 2026-12-07 |
| `mathematical_model/journal1_mathematical_model.pdf` | Compiled 10-page IEEE reference PDF corresponding to `journal1_mathematical_model.tex` | `HARDENED_READ_ONLY` | 2026-12-07 |
| `mathematical_model/HARDENED_MODEL_LOCK.sha256` | Cryptographic SHA-256 integrity manifest locking `.tex` and `.pdf` (`chmod 444`) | `HARDENED_READ_ONLY` | 2026-12-07 |
| `matlab/README.md` | User & developer documentation for the standalone distributable toolbox-free MATLAB suite | `COMPLETED` | 2026-12-07 |
| `matlab/run_journal1_model.m` | Flagship distributable main MATLAB function (`[results, cfg] = run_journal1_model(varargin)`) with Name-Value parameter overrides, 6 multi-panel proof plots, and CSV/MAT export | `VERIFIED` | 2026-12-07 |
| `matlab/run_journal1_matlab_benchmarks.m` | Headless CLI batch runner executing `run_journal1_model('ShowFigures', false)` | `VERIFIED` | 2026-12-07 |
| `matlab/default_system_config.m` | 100% parameterised `cfg` struct ($C_{\text{cal}}=0$), Table II ubiquitous UDP workload presets, modular feedback schemas, and 7-switch wired topology | `VERIFIED` | 2026-12-07 |
| `matlab/wifi_ppdu_timings.m` | Symbolic IEEE 802.11 legacy/HT PPDU, QoS A-MPDU, Mode A/B multicast overhead, and modular feedback MTU fragmentation | `VERIFIED` | 2026-12-07 |
| `matlab/raptorq_block_sizing.m` | Asymmetric/symmetric AL-FEC Binomial failure, exact $r_i^*$, Prop. 1 non-asymptotic KL & closed-form Chernoff bounds, and Beta-Binomial cold-start | `VERIFIED` | 2026-12-07 |
| `matlab/interference_erasure_model.m` | 2-state CTMC matrix, Lemma 1 intra-block burst variance, Lemma 2 overlap & in-`OFF` airtime, and spatial UE cohorts | `VERIFIED` | 2026-12-07 |
| `matlab/sdn_fec_selectors.m` | Policy A Protected-Subcohort Quantile-Conformal selector (Prop. 2), Policy B Multi-Flow Exact MCKP DP + Andrew upper concave hulls (Prop. 3), and baselines | `VERIFIED` | 2026-12-07 |
| `matlab/sdn_tree_and_tcam.m` | Shortest-path multicast tree, upstream pruning $k_i^{\max}(v,t)$, wired link bandwidths, and Prop. 4 / Alg. 1 $W$-bit CIDR prefix compiler ($W \in \{16,32\}$) | `VERIFIED` | 2026-12-07 |
| `matlab/unicast_renewal_goodput.m` | Zero-calibration airtime budget, Prop. 5 $2(N_{\text{retry}}+1)$-state Markov Renewal-Reward unicast A-MPDU goodput, and Corollary 1 scaling | `VERIFIED` | 2026-12-07 |
| `matlab/plot_thesis_reference_comparison.m` | Familiar physical 1–4 reference video stream plotter (`Unicast Bandwidth & Gain vs. Allocated FEC %`, directly comparable to Thesis Fig. 22 & Figs. 171–173) | `VERIFIED` | 2026-12-07 |
| `matlab/validate_matlab_monte_carlo.m` | Automated 5-suite analytical & continuous-time timeline Monte Carlo validator (100% pass, exit code 0) | `VERIFIED` | 2026-12-07 |
| `matlab/results/` | Exported 300-DPI PNG + vector PDF figures (`fig1_*`..`fig7_*`), `journal1_matlab_results.mat`, and 4 reference CSV tables for NS-3 & Thesis comparison | `VERIFIED` | 2026-12-07 |
| `ns-3/specs/00_Master_NS3_Functional_Component_Specification.md` | **Task 4A Deliverable (Approved):** Detailed functional & architectural specification of all 10 NS-3 components, 3 topology families, real-network transport protocols, RF noise source, UE mobility, and 1-to-1 parameter map | `APPROVED` | 2026-12-07 |
| `ns-3/specs/00B_Module_Layout_and_Worker_Orchestration_Contract.md` | **Task 4B Master Contract:** Pinned `ns-3.40` + `ofswitch13 5.2.3` bootstrap recipe, `CMakeLists.txt`, shared `fec-common-types.h`, 64-bit OpenFlow cookie convention, and non-overlapping `WP-0`..`WP-5` worker assignment vs. Lead-Agent validation boundary | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/01_Topology_Builder_and_Addressing_Blueprint.md` | **Task 4B Blueprint 01 (`WP-3`):** `topology-builder.{h,cc}` for Topologies T1, T2 (7-switch mesh), T3 (Legacy L2 STP), `Ipv4StaticRouting` multicast setup (zero `GlobalRouting` shortcuts), and `OFSwitch13InternalHelper` rules | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/02_Wire_Headers_and_Modular_Telemetry_Blueprint.md` | **Task 4B Blueprint 02 (`WP-1`):** `wire-headers.{h,cc}` byte-exact `AlFecPayloadHeader`, bitmask-toggled `UeTelemetryReportHeader` + MTU fragmenter (`160 b`/`320 b` exact), RFC 2236 `Igmpv2Header` (`ip_proto=2`), and `0x88CC` `LldpDiscoveryHeader` | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/03_Fec_Tx_Workload_and_Layer_Labeller_Blueprint.md` | **Task 4B Blueprint 03 (`WP-1`):** `fec-block-codec.{h,cc}` (lean pluggable `IFecBlockCodec` + `Rfc6330KernelBlockCodec`) and `fec-tx-and-labeller.{h,cc}` (Table II UDP archetypes, intra-block pacing, Integrated & 2-Port VNF $W$-bit stamping) | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/04_Sdn_OpenFlow13_Switch_and_TCAM_Blueprint.md` | **Task 4B Blueprint 04 (`WP-2`):** `sdn-of13-switch-manager.{h,cc}` verified BOFUSS `DpctlExecute` templates (`ip_src=val/prefix`, static `ip_dst=224.0.0.0/4` drop, transit-first `apply:` egress `set_field`), Prop. 4 CIDR compiler, TCAM & per-port byte counters | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/05_Sdn_Controller_Tree_Pruner_and_Policies_Blueprint.md` | **Task 4B Blueprint 05 (`WP-2`):** `sdn-fec-controller.{h,cc}` 1 Hz LLDP discovery, mesh-loop-safe ARP/unicast learning, IGMPv2 snooping, Dijkstra tree + post-order $k_i^{\max}(v,t)$, delta-diff `FlowMod` installer, Policy A, Policy B MCKP DP, and Baselines B1–B4 | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/06_NonSdn_WiFi_AP_and_Unicast_Traffic_Blueprint.md` | **Task 4B Blueprint 06 (`WP-3`):** `nonsdn-wifi-ap-helper.{h,cc}` pure L2-bridged non-SDN `ns-3.40` 802.11n 5 GHz AP (plus optional `NonSdnApM2uBridge` RFC 6085 / IEEE 802.11aa DMS toggle for Non-SDN Benchmark `N4`), Mode A TXOP burst & Mode B EDCA, and co-channel $B=11$ QoS A-MPDU unicast competition | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/07_UE_Stack_Decoder_Feedback_and_Mobility_Blueprint.md` | **Task 4B Blueprint 07 (`WP-4`):** `ue-fec-rx-and-mobility.{h,cc}` real `Ipv4RawSocket(proto=2)` IGMPv2 client, wildcard-source multicast sockets, deadline block decoder, `MonitorSnifferRx`, handover callback, in-band UDP/TCP feedback, and Mobility Profiles M1–M4 | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/08_Spectrum_RF_Noise_Source_Blueprint.md` | **Task 4B Blueprint 08 (`WP-3`):** `spectrum-rf-noise-source.{h,cc}` `WaveformGenerator` + `WifiSpectrumValueHelper` 20 MHz 5 GHz PSD across Schedules W0–W3 and physical $\chi_{\text{CCA}} \in \{0,1\}$ propagation placement | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/09_Telemetry_Server_and_Metrics_Collector_Blueprint.md` | **Task 4B Blueprint 09 (`WP-4`):** `telemetry-and-metrics.{h,cc}` wired UDP/TCP `TelemetryServerApp` (with fragment reassembly & sliding window $T_{\text{win},i}$) strictly separated from passive `GroundTruthMetricsCollector` (`WifiPhyStateHelper` airtime & CSV export) | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/10_Validation_and_Experiment_Runners_Blueprint.md` | **Task 4B Blueprint 10 (`WP-5` + Lead Agent):** `examples/run-journal1-experiment.cc` CLI driver (`WP-5`) and `test/sdn-multicast-fec-test-suite.cc` V1–V6 validation suite (**Lead Agent Only**) | `COMPLETED` | 2026-12-07 |
| `ns-3/specs/11_NonSdn_L2_Switch_and_Benchmark_Systems_Blueprint.md` | **Task 4B Blueprint 11 (`WP-3`):** `nonsdn-l2-switch-and-baselines.{h,cc}` implementing true Non-SDN IEEE 802.1D + RFC 4541 IGMPv2-snooping L2 switches and `NonSdnSenderFecAdapter` for all 4 true Non-SDN Benchmarks `N1`–`N4` (with `N4` using `NonSdnApM2uBridge` in Blueprint 06) | `COMPLETED` | 2026-12-07 |
| `ns-3/ns-3.40/` | **Task 5 `WP-0` Bootstrapped & Compiled NS-3 Tree:** `ns-3.40` + `contrib/ofswitch13` (`5.2.3`) + `bofuss` (`1b6106e3`) + `ofswitch13-3_40.patch` + `csma-full-duplex-3_40.patch` + Ubuntu 24.04 `HAVE_STRLCPY` fix (`1041/1041` Ninja targets built cleanly) | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/CMakeLists.txt` | **Task 5 `WP-0` Auto-Discovery Module Manifest:** Compiles `libsdn-multicast-fec` and automatically picks up `WP-1`..`WP-4` model files and Lead-Agent `test/` without shared-file worker edits | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/fec-common-types.h` | **Task 5 `WP-0` Shared Interface Header:** Compiled & linked against `ns-3.40` and `ofswitch13` (`build/lib/libns3.40-sdn-multicast-fec-default.so`) | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/wire-headers.{h,cc}` | **Task 5 `WP-1` Wire Headers:** `AlFecPayloadHeader` (`32/64/128 b`), `UeTelemetryReportHeader` + `UeTelemetryFragmenter`, `Igmpv2Header`, `LldpDiscoveryHeader` | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/fec-block-codec.{h,cc}` | **Task 5 `WP-1` Block Codec:** Pluggable `IFecBlockCodec` + hardened RFC 6330 / Ideal MDS kernel (`Rfc6330KernelBlockCodec`) | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/fec-tx-and-labeller.{h,cc}` | **Task 5 `WP-1` Head-End Tx & VNF:** `UbiquitousUdpFecSenderApp`, `LayerLabellerVnfApp` (2-port VNF), Table II archetypes & UDP checksum framing | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/sdn-of13-switch-manager.{h,cc}` | **Task 5 `WP-2` Switch Pipeline & CIDR Compiler:** Proposition 4 / Algorithm 1 compiler, BOFUSS `DpctlExecute` builders & passive TCAM/rate samplers | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/sdn-fec-controller.{h,cc}` | **Task 5 `WP-2` SDN Control Plane:** LLDP discovery, ARP/unicast routing, IGMPv2 snooping, shortest-path tree pruning, Policy A/B & SDN baselines | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/nonsdn-wifi-ap-helper.{h,cc}` | **Task 5 `WP-3` Wi-Fi AP & Competition Helper:** Pure L2 802.11n 5 GHz AP, `NonSdnApM2uBridge` (RFC 6085 M2U for `N4`), STA installer & $B=11$ unicast link | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/nonsdn-l2-switch-and-baselines.{h,cc}` | **Task 5 `WP-3` Non-SDN L2 Switch & `N2` Adapter:** Pure 802.1D switch with toggleable RFC 4541 IGMPv2 snooping (`N1`–`N4`) & `NonSdnSenderFecAdapter` (`N2`) | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/spectrum-rf-noise-source.{h,cc}` | **Task 5 `WP-3` RF Interference Source:** `SpectrumRfInterferer` (`W0`–`W3` waveforms, $\chi_{\text{CCA}} \in \{0,1\}$ hidden-node isolation) | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/topology-builder.{h,cc}` | **Task 5 `WP-3` Topology Builder:** Topologies `T1`, `T2` (7-switch mesh) and `T3` (zero-OpenFlow L2 STP), `10.1.0.0/16` static routing | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/ue-fec-rx-and-mobility.{h,cc}` | **Task 5 `WP-4` UE Client & Mobility Builder:** `UeMulticastFecClientApp` (raw IGMPv2, block decoder, uplink telemetry, handover) & M1–M4 placement | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/model/telemetry-and-metrics.{h,cc}` | **Task 5 `WP-4` Telemetry Server & Ground Truth:** `TelemetryServerApp` (reassembly & sliding window) & passive `GroundTruthMetricsCollector` + CSV export | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/examples/run-journal1-experiment.cc` | **Task 5 `WP-5` CLI Experiment Runner:** Unified multi-policy, multi-topology, JSON/CSV experiment executable (`ns3.40-run-journal1-experiment-default`) | `VERIFIED` | 2026-12-07 |
| `ns-3/ns-3.40/contrib/sdn-multicast-fec/test/sdn-multicast-fec-test-suite.cc` | **Task 5 High-Carbon Validation Suite:** 6 unit/integration/MATLAB-cross-validation suites (`TestV1`–`TestV6`, registered via `./ns3 configure --enable-tests`) | `VERIFIED` | 2026-12-07 |
| `ns-3/experiments/run_milestone1_video_1to4_fec.py` | **Task 6 Milestone 1 Sweep Driver:** Parallel 16-worker multi-seed (`n=5`) NS-3 sweep for 0..4 video feeds across 0%..40% FEC (`185` runs) | `VERIFIED` | 2026-12-07 |
| `ns-3/experiments/results/milestone1_*.csv` | **Task 6 Milestone 1 Data:** Raw (`185` runs), 0-stream ceiling, and 36-point NS-3 vs. MATLAB comparison CSVs | `VERIFIED` | 2026-12-07 |
| `matlab/plot_milestone1_ns3_vs_matlab_video_1to4.m` | **Task 6 Milestone 1 Plotter:** 3-panel publication-grade overlay of NS-3 (`mean ± 95% CI`) onto Task 3 MATLAB $C_{\text{cal}}=0$ curves | `VERIFIED` | 2026-12-07 |
| `journal_1_writing/figures/fig_milestone1_video_1to4_ns3_vs_matlab.{png,pdf}` | **Task 6 Milestone 1 Figure:** 300-DPI PNG + vector PDF comparing NS-3 and MATLAB 1–4 video stream curves | `VERIFIED` | 2026-12-07 |

---

## 8. Decision, Verification & Change Log

*(Append chronologically whenever significant findings, user decisions, or verification milestones occur.)*

- **2026-12-07 (Session 1 — Initial Audit & Full Thesis Reading + MATLAB Phase Insertion):**
  - Read **all 1,153 lines** of `read_only/Gemini_online_output.txt` and **all 272 pages (Chapters 1–8, References, and Appendices A–C)** of `read_only/Thesis_M_Robinson.pdf`.
  - Recorded critical cross-chapter Thesis insights into Section 3.1:
    - Ch. 3–5 form the Wired-SDN + Non-SDN AP foundation (Journal 1), while Ch. 6–7 + Ch. 8.5 dynamic MCS form the Edge SDN-AP foundation (reserved strictly for Journal 2).
    - Ch. 4 Fig. 53 revealed the live MATLAB controller actually used $E = 30$, `Min_FEC_Layers = 5`, and 30 s per-UE `maximum(pre-FEC)` rather than $E = 2$ mean-rate sizing.
    - Ch. 6 Section 6.5.3 introduced OpenFlow 1.3 (Ryu) and UDP source-port FEC layer labelling (`60000+` via empirical curve $y = 0.141 e^{0.0428 L}$) eliminating egress header rewrites when UE sockets listen on wildcard source ports.
    - Ch. 7 Section 7.5.1 already included a non-video multicast UDP Data Carousel ($\lambda_{\text{dc}} = 30.55\text{ Hz}, 1030\text{ B}$) alongside multi-stream video, diagnosed the harmonic oscillation artifact between periodic 10 ms AWG noise and periodic beacons (p. 195) as well as lab-rack spatial clustering (pp. 210–212), and showed $C_{\text{cal}}$ drifting across $\{-0.0646, +0.12, +0.17\}$.
  - Per explicit user instruction, inserted **Task 3 (MATLAB Implementation & Validation of Hardened Mathematical Model)** directly between **Task 2 (Hardened IEEE LaTeX Mathematical Model)** and **Task 4 (NS-3 Component & Topology Specifications)**, renumbering Tasks 4–7+ accordingly.
  - Per explicit user mandate, recorded the **First-Principles Top-Tier Q1 Mandate** (Rule 2 in Section 0): the Thesis provides the core architectural concept to build upon, while neither Thesis mathematics/results nor `Gemini_online_output.txt` are treated as ground truth—all theory, protocols, MATLAB models, NS-3 simulations, and experiments are to be rebuilt cleanly from first principles to top-tier Q1 IEEE Transactions standards.
- **2026-12-07 (Session 1 — Task 1 Execution & Mathematical/Standards Audit Completed):**
  - Verified all literature citations and protocol standards in `Gemini_online_output.txt` and executed `mathematical_model/audit_task1.py` (~2 s runtime), producing `mathematical_model/Task1_Evaluation_Report.md`.
  - **Key Standards & Architectural Findings Recorded for Tasks 2–6:**
    1. *OpenFlow 1.3 `UDP_SRC` Non-Maskability:* Official ONF OpenFlow 1.3 and NS-3 `ofswitch13`/`bofuss` set `Mask: No` on `OFPXMT_OFB_UDP_SRC` (masked UDP ports are an OVS Nicira extension `NXM_OF_UDP_SRC_W`). Task 2 will formulate the dyadic range-to-prefix `popcount` theorem over a generic $W$-bit maskable layer field, instantiated natively in **strict ONF OpenFlow 1.3** via aligned virtual `OFPXMT_OFB_IPV4_SRC` CIDR prefixes (`bofuss` & hardware ASIC compatible, single multicast group $\mathcal{M}_{i,\text{fec}}$, zero egress rewrite needed on wildcard-source sockets) alongside OVS `NXM_OF_UDP_SRC_W`.
    2. *Literature Corrections:* Fixed garbled authors/titles/pages in Gemini's list (AMuSe & MuDRA are by V. Gupta, C. Gutterman, Y. Bejerano, G. Zussman—and MuDRA adapts PHY MCS, not AL-FEC; corrected Lin et al. *IEEE TMM* 2013 and Geithner et al. *IEEE OJCOMS* 2022; distinguished RFC 6363 FECFRAME from RFC 6681 Raptor/RaptorQ FECFRAME schemes).
  - **8 Concrete Mathematical Defects Proven & Resolved for Task 2 (`Task1_Evaluation_Report.md` Section 1.2 & 3):**
    - *M1 (Prop. 1 Eq. 7):* Gaussian formula under-predicts $r_i^*$ in 16.7% (200/1200) of tested cases (up to $26.5\times$ SLA violation)—Task 2 will pair exact Binomial sizing with a true **Chernoff–KL upper bound** (0/1200 violations) and frame Gaussian quantile as an asymptotic approximation.
    - *M2 (Prop. 2 Eq. 11–15):* Gemini's outer loop compared population-mean $\bar{e}_{i,j}$ to $1-\gamma_i$ ($0.05$), degrading homogeneous cells toward 5% block failure ($50\times$ worse than $\epsilon_{\text{blk}}=10^{-3}$) and ratcheting to $R_{\max}$ under $\ge 5\%$ dead-zone outliers—Task 2 replaces this with **$\gamma_i$-spatial-quantile post-FEC failure $e_{i,j}^{(\gamma_i)}(t_m)$ calibrated against $\epsilon_{\text{blk},i}$**.
    - *M3 (Intra-Block Burst Overdispersion):* Under 3 ms CTMC `ON` bursts, i.i.d. Binomial variance under-estimates true block erasure variance by $1.64\times$ (paced) to $6.18\times$ (burst), causing $9.2\times$–$110.8\times$ block failure—Task 2 adds **2-state CTMC / Gilbert–Elliott correlated block-failure analysis**.
    - *M4 (Prop. 3):* Resolved modulus contradiction ($2^{\lceil \log_2 L_{\max,i}\rceil}$ proven exact), tightened unaligned bound to $2\lfloor \log_2 L_{\max,i}\rfloor$, added static switch-wide multicast table-miss drop rule (`PacketIn`-storm free), and specified transit-safe egress `Set-Field` / `OFPGT_ALL` semantics.
    - *M5 & M6 (Prop. 4 & CCA Airtime):* Fixed $+23.6\%$ active-rate error in $\chi_{\text{CCA}}=1$ unicast goodput using the exact Kolmogorov 2-state CTMC offset survival $S_{\text{clean}}(\Delta t, \tau_{\text{seg}}) = [(1-d_{\text{int}}) + \chi_{\text{CCA}} d_{\text{int}} e^{-\nu \Delta t}] e^{-\tau_{\text{seg}}/\bar{T}_{\text{off}}}$ and in-`OFF` airtime accounting, plus QoS HT 304-bit headers and EDCA `AIFS`.
    - *M7 (Prop. 5):* Exposed 195.6% single-chord stalling gap of greedy concave-envelope stopping on sigmoidal utility curves; Task 2 uses **exact $<0.2\text{ ms}$ Dynamic Programming** for the integer MCKP alongside KKT envelope duality.
    - *M8:* Documented all 5 MATLAB script bugs to prevent carry-over into Task 3.
- **2026-12-07 (Session 1 — 100% Parameterisation Mandate & Task 2 Hardened IEEE LaTeX Model Completed):**
  - Per explicit user instruction (*"Does our model allow all parameters to be changed later on? For example the size of UDP payloads, the period of feedback packets, the content of feedback packets, etc? If not then make the changes to allow all to be parameterised. Once complete, continue to task 2."*), enforced **Rule 9 (100% Parameterisation Invariant)** across the entire mathematical formulation:
    - Decoupled systematic source and repair UDP datagram framing ($G_{\text{src},i}, G_{\text{fec},i}, S_{\text{sym},i}, S_{\text{hdr,src},i}, S_{\text{hdr,fec},i} \implies S_{\text{src},i}, S_{\text{fec},i}$), protection windows ($T_{w,i}, K_{\text{pkt},i}, R_{\max,i}$), arbitrary layer step sizes $|\mathcal{B}_{i,n}|$, and AL-FEC decoding failure kernel $(\kappa_{\text{fec},i}, \beta_{\text{fec},i})$.
    - Formulated a completely modular UE feedback schema (`eq:s_fb_schema`–`eq:n_frag_fb`) parameterising feedback period $T_{\text{fb},u}$ ($f_{\text{fb},u}=1/T_{\text{fb},u}$), active sampling/gating rate $\pi_{\text{fb},u}$, base header $S_{\text{fb,base}}$, toggleable node-level modules $\mathcal{F}_{\text{node}}$ ($\chi_{\text{fb}}^{(f)} s_{\text{node}}^{(f)}$), toggleable per-flow modules $\mathcal{F}_{\text{flow}}$ ($\chi_{\text{fb}}^{(g)} s_{\text{flow}}^{(g)}$), variable extension payload $S_{\text{fb,ext},u}(t)$, MTU fragmentation $N_{\text{frag,fb},u}(t)$, and UDP vs. TCP feedback transport ($\chi_{\text{tcp,fb}}$).
    - Parameterised $W$-bit maskable OpenFlow layer field $\mathcal{F}_{\text{layer}}$ ($W=32$ strict ONF OpenFlow 1.3 `OFPXMT_OFB_IPV4_SRC` CIDR prefixes and $W=16$ `NXM_OF_UDP_SRC_W`), egress rewrite toggle $\chi_{\text{rw},j}$, lookback/staleness/epoch windows ($T_{\text{win},i}, T_{\text{stale},i}, \Delta t$), and symbolic IEEE 802.11 PHY/MAC timings ($\sigma, \tau_{\text{SIFS}}, \tau_{\text{AIFS}}, \tau_{\text{pre}}^{(\psi)}, \tau_{\text{sym}}^{(\psi)}, \tau_{\text{ext}}, B, S_{\text{uc}}, L_{\text{delim}}, L_{\text{align}}, \chi_{\text{BA}}, \chi_{\text{RTS}}, N_{\text{retry}}, CW_{\min}, CW_{\max}, I_{b,j}, N_{\text{burst},j}$).
  - Formulated, proved, and independently verified (`mathematical_model/verify_hardened_model.py` — **100% pass across all 5 suites**) all Propositions, Lemmas, and Corollaries in `mathematical_model/journal1_mathematical_model.tex`:
    - *Proposition 1:* Strict non-asymptotic ordering $r_i^*(l;\epsilon_{\text{blk},i}) \le r_i^{\text{KL}}(l;\epsilon_{\text{blk},i}) \le r_i^{\text{Ch}}(l;\epsilon_{\text{blk},i})$ verified across 1,440/1,440 grid configurations with **0 SLA violations**.
    - *Lemma 1 & Proposition 2:* Exact closed-form 2-state CTMC finite-block erasure variance $\Var_{\text{CTMC}}(E_{\text{blk}})$ (matched MC within 0.9%, `31.90` vs `31.61`) and finite-time post-FEC outage bound on the pre-FEC ranked protected $\gamma_i$-subcohort $\bar{e}_{i,j}^{(\gamma_i)}(t_m)$ (`0.00105` vs `0.00100` target while ignoring 5% dead-zone outliers).
    - *Proposition 3:* Exact global integer Multi-Flow MCKP Dynamic Programming solver + Andrew monotone-chain upper concave hull LP dual characterisation.
    - *Proposition 4 & Algorithm 1:* Exact $\popcount(\kappa_d)$ aligned $W$-bit CIDR rule count (`W=32` IPv4 & `W=16` L4), tight $2\lfloor \log_2 L_{\max,i}\rfloor$ unaligned bound, static switch-wide `224.0.0.0/4 -> DROP` rule, wired core inter-switch bandwidth equations, and transit-safe egress `Set-Field` ordering.
    - *Lemma 2, Proposition 5 & Corollary 1:* Exact $2(N_{\text{retry}}+1)$-state Markov Renewal-Reward unicast A-MPDU goodput and closed-form $\chi_{\text{CCA}}=1$ reduction, matching continuous-time Monte Carlo within **0.03%–1.04%** across all $\chi_{\text{CCA}} \in \{0,1\}$ and $d_{\text{int}}$ regimes ($C_{\text{cal}} = 0$).
  - Compiled `journal1_mathematical_model.tex` via `~/.local/bin/tectonic` into the 10-page two-column IEEE PDF `journal1_mathematical_model.pdf` with **zero errors, zero LaTeX/font warnings, zero undefined references, and zero `Overfull \hbox` warnings**, and locked `.tex`, `.pdf`, and `HARDENED_MODEL_LOCK.sha256` with `chmod 444`.
- **2026-12-07 (Session 1 — Task 3 Toolbox-Free Distributable MATLAB Suite, Monte Carlo Validation & 6 Proof Figures Completed):**
  - Verified `HARDENED_MODEL_LOCK.sha256` (`OK`) and implemented the complete, 100% toolbox-free, richly commented (both expert LaTeX equation traceability and non-expert plain-English intuition) MATLAB package in `/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab/` (`MATLAB R2026b`).
  - Built the distributable user-facing main function `run_journal1_model.m` (`[results, cfg] = run_journal1_model(varargin)`), supporting arbitrary Name-Value runtime overrides (`ArchetypeIndex`, `FeedbackSchema`, `FeedbackPeriod_s`, `FeedbackSampleProb`, `SymbolSize_bits`, `SourceSymbolsPerPkt`, `RepairSymbolsPerPkt`, `SourcePktsPerBlock`, `BlockWindow_s`, `TargetBlockFailRate`, `CoverageQuantile`, `NumFlows`, `NumUEsPerAP`, `InterferenceDutyCycle`, `CCAMode`, `MulticastMACMode`, `OpenFlowMaskWidth`, etc.) and graceful standalone distribution when run outside the repo.
  - Executed `validate_matlab_monte_carlo.m` and `run_journal1_matlab_benchmarks.m` (`exit code 0` in ~42 s) — **100% PASS across all 5 verification suites**:
    - *Suite 1 (Prop. 1):* 1,440/1,440 parameter configurations satisfied $r_i^* \le r_i^{\text{KL}} \le r_i^{\text{Ch}}$ with **0 SLA violations**, plus exact asymmetric-to-symmetric collapse and decoupled asymmetric IoT framing (`G_src=2, G_fec=4`).
    - *Suite 2 (Lemma 1 & Prop. 2):* Closed-form CTMC finite-block burst-erasure variance matched continuous-time Monte Carlo across $\Delta t_{\text{pkt}} \in [0.8, 10]\text{ ms}$ (max error 5.41%), and 150-epoch closed-loop Policy A simulation under non-stationary step interference ($d_{\text{int}}: 0.10 \to 0.30 \to 0.12$) + 5% dead-zone outliers achieved cumulative protected-cohort block failure `0.00104` vs. `0.00100` target SLA (`<= 0.00826` Prop. 2 upper bound, outperforming Open-Loop `0.00450` and avoiding the outlier wind-up trap that pinned Naive Whole-Cohort Mean and SAFEC at $R_{\max}=64$).
    - *Suite 3 (Prop. 3):* 30/30 randomised multi-flow trials of Exact MCKP Dynamic Programming matched exhaustive brute-force global integer optima identically.
    - *Suite 4 (Prop. 4 & Alg. 1):* Exhaustive bitmask verification across both strict OpenFlow 1.3 $W=32$ `OFPXMT_OFB_IPV4_SRC` (`10.254.1.0`) and $W=16$ L4 port masks (`49152`) across $L_{\max} \in \{16, 64, 128\}$ and 7-switch tiered tree routing (`89.6%` TCAM rule reduction at $L_{\max}=64$, `102.1 Mbps` upstream-pruned core bandwidth vs. `216.4 Mbps` edge-only drop and `154.7 Mbps` L2 STP flood at $S=8$).
    - *Suite 5 (Lemma 2 & Prop. 5):* Zero-calibration ($C_{\text{cal}}=0$) $2(N_{\text{retry}}+1)$-state Markov Renewal-Reward 802.11n A-MPDU unicast goodput matched 75-second continuous-time timeline Monte Carlo within **0.00%–1.65%** across all 10 $(\chi_{\text{CCA}} \in \{0,1\}, d_{\text{int}} \in [0, 0.55])$ test points (e.g., $\chi_{\text{CCA}}=1, d_{\text{int}}=0.40$: `47.33 vs 47.33 Mbps`, `0.00%` error!).
  - Generated, exported (`matlab/results/`), and visually audited all **6 multi-panel 300-DPI PNG & vector PDF proof figures** (`fig1_*`..`fig6_*`) plus **Figure 7 (`plot_thesis_reference_comparison.m` -> `fig7_thesis_reference_video_streams.png`/`.pdf` & `ref_thesis_1to4_video_streams.csv`)** comparing 1, 2, 3, and 4 reference video streams (`0%..40%` allocated FEC at Unicast MCS 7 = 65 Mbps and Multicast MCS 2 = 19.5 Mbps) directly against Thesis Ch. 3 Fig. 22 / Table 5 (`54.36 Mbps` zero-calibration 0-stream unicast ceiling vs. Thesis Table 5 `54.66 Mbps`; `+8.16` to `+9.28 Mbps` 4-stream gain reducing `40% -> 20%` FEC vs. Thesis p. 55 `~9 Mbps`) and Ch. 7 Figs. 171–173, alongside 3 NS-3 reference CSV tables and `journal1_matlab_results.mat`.
- **2026-12-07 (Session 1 — Task 3 User Sign-Off & Task 4A Master NS-3 Functional Component Specification Completed):**
  - User approved Task 3 MATLAB model & reference comparison plots and defined a strict 3-stage workflow for Tasks 4–5:
    1. **Task 4A (Completed this turn):** Author the detailed functional specification defining *what* every NS-3 component, topology, protocol, RF noise source, and mobility profile needs to do (`ns-3/specs/00_Master_NS3_Functional_Component_Specification.md`), and report back for user review.
    2. **Task 4B (Next, upon user agreement):** Author individual per-component exact C++ implementation blueprints (`ns-3/specs/01_*.md` .. `10_*.md`) detailing *how* every class, header, state machine, and file boundary must be coded.
    3. **Task 5 (Upon user agreement to Task 4B):** User launches orchestrator/subagent workers for low-token C++ coding, while the **lead high-capability agent ("high carbon") performs 100% of testing, MATLAB cross-validation, debugging, and integration verification**.
- **2026-12-07 (Session 1 — Task 4A Sign-Off, Lean RFC 6330 Codec Decision & Task 4B Exact C++ Blueprints Completed):**
  - User approved `00_Master_NS3_Functional_Component_Specification.md` (`proceed to Task 4B`) and confirmed (`Yes`) using the **lean pluggable `IFecBlockCodec` (`Rfc6330KernelBlockCodec`)** inside NS-3 (transmitting real full-length packets + real `AlFecPayloadHeader` wire headers over real sockets/switches/Wi-Fi and evaluating distinct arrived symbols against the standardized RFC 6330 failure law Eq. 6, eliminating unnecessary $\text{GF}(2^8)$ matrix-inversion CPU/token overhead across 150 UEs while preserving a clean 2-method plug-in seam for `nanorq`/`libRaptorQ` in Task 7+ physical Raspberry Pi tests).
  - Audited upstream `ns-3.40`, `ofswitch13 5.2.3`, and `BOFUSS` (`commit 1b6106e3`, `sources/utilities/dpctl.c`) directly to guarantee zero version/syntax friction for worker subagents:
    - Pinned `ns-3.40` + `ofswitch13 5.2.3` (`ofswitch13-3_40.patch`); verified BOFUSS `DpctlExecute` keywords (`ip_src=val/prefix`, `ip_dst=224.0.0.0/4` empty-action silent drop, ordered `apply:output=...,set_field=ip_src:...,output=...`, `cookie`/`cookie_mask`).
    - Verified `OFSwitch13InternalHelper` rules (never install `InternetStackHelper` on switch/controller nodes; place `TelemetryServerApp` on dedicated node `10.1.0.254` rather than `controllerNode`; `10.100.0.0/24` control subnet has zero overlap with `10.1.0.0/16` data & `10.254.0.0/16` virtual layer prefixes).
    - Caught and solved stock NS-3 `MulticastJoinGroup` not emitting wire IGMP packets by specifying an explicit RFC 2236 8-byte `Igmpv2Header` transmitted over `Ipv4RawSocket(protocol=2)`.
    - Verified `ns-3.40` `WIFI_STANDARD_80211n` + `ChannelSettings "{56, 20, BAND_5GHZ, 0}"`, `WifiSpectrumValueHelper`, `MonitorSnifferRxCallback`, and `WifiPhyStateHelper` signatures.
  - Authored `00B_Module_Layout_and_Worker_Orchestration_Contract.md` and all 11 individual exact C++ blueprints (`01_*.md` through `11_*.md`), partitioning worker coding into 5 zero-overlap work packages (`WP-1`..`WP-5`, after `WP-0` bootstrap) while reserving `test/sdn-multicast-fec-test-suite.cc` and all validation/debugging strictly for the Lead High-Capability Agent.
  - Per user questions on Non-SDN benchmark systems and In-AP Multicast-to-Unicast conversion, added **Blueprint 11 (`11_NonSdn_L2_Switch_and_Benchmark_Systems_Blueprint.md`, `WP-3`)** and `NonSdnApM2uBridge` in **Blueprint 06 (`06_NonSdn_WiFi_AP_and_Unicast_Traffic_Blueprint.md`, `WP-3`)**, integrated across `00B`, `01`, `03`, `06`, `09`, `10`, `11`, and `00_Master`: enables **four authentic, 100% zero-OpenFlow Non-SDN benchmark architectures** on Topology `T3`—**`N1`** (Legacy Dumb L2 STP + Static 40% FEC), **`N2`** (Non-SDN RFC 4541 IGMPv2-Snooping L2 + End-to-End Sender-Adaptive FEC), **`N3`** (Non-SDN RFC 4541 IGMPv2-Snooping L2 + Receiver-Driven Per-Layer SAFEC Multicast), and **`N4`** (Non-SDN RFC 4541 IGMPv2-Snooping L2 + Commodity In-AP IEEE 802.11aa DMS / RFC 6085 Multicast-to-Unicast conversion with `MinstrelHtWifiManager` auto-rate, A-MPDU, MAC retries, and 0% AL-FEC, demonstrating the $N_{\text{UE}}$ crossover curve and dead-zone outlier rate collapse).
- **2026-12-07 (Session 1 — Task 5 `WP-0` Bootstrap Executed & 100% Build/Runtime Smoke-Tested):**
  - Cloned `ns-3.40` (`tag ns-3.40`) and `ofswitch13` (`tag 5.2.3`) into `/home/mr14aco/SDN_WiFi_Multicast_FEC/ns-3/ns-3.40/` and applied both `ofswitch13-3_40.patch` and `csma-full-duplex-3_40.patch` cleanly (0 fuzz, 0 rejects).
  - Caught and permanently resolved an Ubuntu 24.04 (`glibc 2.39 >= 2.38`) `strlcpy` C/C++ header conflict between `bofuss/util.h` and `<string.h>` by adding `check_symbol_exists(strlcpy "string.h" SYSTEM_HAS_STRLCPY)` $\implies$ `add_definitions(-DHAVE_STRLCPY=1)` in `contrib/ofswitch13/CMakeLists.txt` and `contrib/sdn-multicast-fec/CMakeLists.txt` (plus a `__GLIBC__` guard in `build/include/bofuss/util.h`).
  - Created `contrib/sdn-multicast-fec/CMakeLists.txt` (with automatic `if(EXISTS ...)` file discovery so parallel `WP-1`..`WP-4` workers never collide on `CMakeLists.txt`), `model/fec-common-types.h`, and `model/fec-bootstrap-anchor.cc`.
  - Built all **1,041/1,041 Ninja targets** (`libbofuss.a`, `libns3.40-ofswitch13-default.so`, `libns3.40-sdn-multicast-fec-default.so`, `libns3.40-wifi-default.so`, etc.) with exit code 0, and passed live runtime smoke tests `./ns3 run ofswitch13-first` (`9/9` OpenFlow 1.3 pings, `0%` loss) and `./ns3 run csma-duplex` (`833,536 B` symmetric full-duplex throughput).
- **2026-12-07 (Session 1 — Task 5 `WP-1`..`WP-5` Worker Coding & High-Carbon Scientific Validation Completed):**
  - Orchestrated **5 parallel low-token `flash` worker subagents** (`WP-1`..`WP-5`), delivering all 12 model components + CLI experiment runner with zero file collisions.
  - Executed comprehensive **High-Carbon audit, debugging, and 6-suite NS-3 validation (`test/sdn-multicast-fec-test-suite.cc`, `TestV1`–`TestV6`)**, discovering and resolving five subtle real-stack integration bugs:
    1. *Upstream BOFUSS `match_std.c:338` `strict_mask*` C precedence bug (`((*mask_a == *mask_b) && ...) == 0`):* Rules with distinct netmasks (`/27`, `/29`, `/30`) at identical priority were erroneously treated as strictly equal and overwritten on `OFPFC_ADD`. Bypassed cleanly inside `SdnOf13SwitchManager::BuildLayerThresholdRulesCmds` via unique descending sub-priorities `30000 - dIdx * 64 - min(ruleSeq, 63)` (and `prio=35000` for `M_{i,0}`), preserving exact Proposition 4 TCAM counts across all 7 switches.
    2. *`OFSwitch13Device::m_cpuTokens` & `OFSwitch13Port::Send` framing:* Initial `m_cpuTokens == 0` until the first `100 ms` `DatapathTimeout` refill (`t = 0.100 s`), and `OFSwitch13Port::Send` strips both `EthernetTrailer` (`4 B`) and `EthernetHeader` (`14 B`). Scheduled LLDP probes at `t = 0.115 s / 0.160 s` using complete 64-byte IEEE 802.3 Ethernet frames with `EthernetTrailer` FCS (`18/18` T2 directed links discovered cleanly).
    3. *`UdpHeader::EnableChecksums()` under `OFSwitch13` `ChecksumEnabled=true`:* Added explicit `udpHdr.EnableChecksums()` in `TransmitRawMulticastUdpFrame` so UE `UdpL4Protocol` accepts multicast packets natively while BOFUSS `dp_actions.c` `set_field=ip_src` recalculates IPv4/UDP checksums at AP egress ports.
    4. *Co-channel broadcast ARP immediate-access collisions:* Added a `400 us` per-switch stagger on non-origin edge floods in `SdnFecController::HandleL2LearningAndForward` and started the unicast competitor at `t = 0.22 s`, eliminating deterministic simultaneous Wi-Fi broadcast collisions between `AP 1` and `AP_uc`.
    5. *Contiguous per-AP STA slice alignment & mobility fixes:* Aligned `UeMobilityBuilder::InstallUeMobility` slices identically to `TopologyBuilder::Build` channel assignments, connected `StaWifiMac` traces in `Configure()`, set `MaxMissedBeacons=5`, and fixed `WaypointMobilityModel` `InitialPositionIsWaypoint=false` duplicate `t=0` assertion; added `SetWiredEdges()` passive `MacTx` metering for `T3` benchmarks.
  - **Quantitative Verification Results (`./test.py -s sdn-multicast-fec`: 1/1 PASS; `./ns3 run "test-runner --suite=sdn-multicast-fec --verbose"`: 6/6 PASS in 14.901 s; $C_{\text{cal}} = 0$):**
    - *`TestV1` (Wire Headers & Solvers):* Exact `32/64/128 b` `AlFecPayloadHeader`, `8 B` RFC 1071 `Igmpv2Header`, `22 B` `LldpDiscoveryHeader`, `20 B`/`40 B` + MTU-fragmented `UeTelemetryReportHeader`; Archetype-4 binomial solver matched `matlab/results/ref_fec_bounds_vs_loss.csv` identically (`r*=8/16/26`, `rCh=34/42/52`); `SolveMckpExactDp` matched $9^4$ brute-force optimum (`< 1e-12`).
    - *`TestV2` (OF 1.3 `W`-bit CIDR & Zero Leakage):* Exhaustive `popcount(kappa)` check (`kappa=1..64`); live 7-switch `T2` simulation discovered all `18` directed links, matched Proposition 4 TCAM counts **exactly** (`Sw1..Sw7 = 13, 11, 10, 8, 9, 10, 5`), delivered exact layer counts `(80/30, 80/110, 80/290, 0/0)` with `egressRewrite=true`, and produced **`0` multicast data `PacketIn` leaks**.
    - *`TestV3` (Spectrum RF CTMC & CCA Modes):* Clean `rhoCCA=0, loss=0`; `d_int=0.24 CCA=1` `duty=0.245, rhoCCA=0.236, loss=0.056`; `d_int=0.50 CCA=1` `duty=0.495, rhoCCA=0.477, loss=0.128`; hidden node `d_int=0.50 CCA=0` `duty=0.512, rhoCCA=0.000, loss=0.527`.
    - *`TestV4` (Zero-Calibration Unicast Goodput vs. MATLAB `ref_unicast_goodput_vs_d_int.csv`):* `HtMcs6` @ `d_int=0.00`: **`49.436 vs 49.832 Mbps` (`0.8%` delta)**; @ `d_int=0.24`: **`36.068 vs 36.394 Mbps` (`0.9%` delta)**; @ `d_int=0.50`: **`22.841 vs 23.427 Mbps` (`2.5%` delta)**; `HtMcs7` `S=2` reclamation (`k=3` vs `k=24`): `41.025 vs 33.666 Mbps` (**`+7.359 Mbps`**).
    - *`TestV5` (Closed-Loop Policy A & Live Roaming):* Protected `90%` cohort under 10% dead-zone outliers (`rxReports=136, fbDelivery=0.900, finalK=27 < 32, protPostFail=0.000, allPostFail=0.100`); live 70 m `AP 1 -> AP 2` walk transitioned `curAp: 1 -> 2` and grafted `AP 2` while pruning `AP 1` (`k(1,1): 22 -> 0, k(1,2): 0 -> 24`).
    - *`TestV6` (True Non-SDN Benchmarks `N1`–`N4` on `T3`, Zero OpenFlow):* `N1` flooded unsubscribed `AP 4` (`483` pkts) vs `N2` pruned `0` pkts + global head-end bottleneck (`1 -> 13`); `N3` SAFEC created `5` L2 IGMP group states pushing `24` repair pkts to clean UEs; `N4` IEEE 802.11aa DMS / RFC 6085 AP M2U scaled TX airtime by **`8.6x`** from 1 UE (`rhoTx=0.064`) to 10 UEs (`rhoTx=0.550`).
    - **2026-12-07 (Session 1 — Task 6 Milestone 1 Completed: 1–4 Video Feeds Unicast Bandwidth Availability & Gain vs. FEC %, NS-3 vs. MATLAB $C_{\text{cal}}=0$):**
  - Added `--pinnedLayers` and `--zeroFlows` CLI flags to `run-journal1-experiment.cc`, and fixed an upstream `ns-3.40` `WifiPhy::SetOffMode()` / `ResumeFromOff()` bug in `src/wifi/model/wifi-phy.cc:1366` (clearing dangling `m_currentEvent` and `m_currentPreambleEvents` when `StaWifiMac` disassociates mid-preamble-detection) plus switched UE association to passive beacon scanning (`ActiveProbing=false`, `MaxMissedBeacons=8`, unicast start at `0.45 s`). Verified `./test.py -s sdn-multicast-fec` (`1/1 PASS`, zero regressions).
  - Executed `ns-3/experiments/run_milestone1_video_1to4_fec.py` across 16 parallel workers (`185` runs: 0-stream baseline + $S \in \{1,2,3,4\} \times L \in \{0,5,\dots,40\}\% \times 5$ RNG seeds, `simSec=22s, warmup=2s`, `K_pkt=29`, `HtMcs7`, `numUes=50`, `d_int=0`) in `1565.6 s`.
  - **Headline Zero-Calibration ($C_{\text{cal}} = 0$) Match:**
    - 0-stream pure unicast ceiling: NS-3 `54.282 ± 0.009 Mbps` vs. MATLAB `54.361 Mbps` (`0.15%` error; Thesis Table 5 `54.66 Mbps`).
    - All 36 `(S, L)` points: Available Unicast **RMSE = `0.402 Mbps`**, **MAPE = `0.98%`**, **MaxRelErr = `1.57%`**; Reclaimed Gain **RMSE = `0.119 Mbps`**; 4-stream `40% -> 20%` gain NS-3 `+8.24 ± 0.04 Mbps` vs. MATLAB `+8.16 Mbps`.
  - Generated `fig_milestone1_video_1to4_ns3_vs_matlab.{png,pdf}` via `matlab/plot_milestone1_ns3_vs_matlab_video_1to4.m`, visually audited both figures, verified `HARDENED_MODEL_LOCK.sha256` (`OK`) and clean `read_only/`, and presented Milestone 1 to the user.

---

## 9. Next-Session Handoff Block (Keep Current!)

- **Completed So Far:**
  - **Task 0:** Full Thesis (Ch. 1–8 + App. A–C) and `Gemini_online_output.txt` read; `AI_MASTER_PLAN.md` established.
  - **Task 1:** Critical first-principles audit of `Gemini_online_output.txt` (`mathematical_model/Task1_Evaluation_Report.md` + `mathematical_model/audit_task1.py`).
  - **Task 2:** Hardened 100% parameterised `IEEEtran.cls` LaTeX mathematical model (`mathematical_model/journal1_mathematical_model.tex` -> `.pdf`, `HARDENED_MODEL_LOCK.sha256`, `chmod 444`, 100% pass on `verify_hardened_model.py`).
  - **Task 3 (User Approved):** Standalone distributable toolbox-free MATLAB suite (`matlab/run_journal1_model.m`, `validate_matlab_monte_carlo.m`, `plot_thesis_reference_comparison.m`, and `fig1`..`fig7` + CSVs in `matlab/results/`).
  - **Task 4A (User Approved):** Master NS-3 functional component & real-transport specification (`ns-3/specs/00_Master_NS3_Functional_Component_Specification.md`).
  - **Task 4B (User Approved):** Master C++ contract & worker orchestration plan (`ns-3/specs/00B_Module_Layout_and_Worker_Orchestration_Contract.md`) + all 11 exact per-component C++ implementation blueprints (`ns-3/specs/01_*.md` .. `11_*.md`), including all 4 true Non-SDN benchmarks (`N1`–`N4`).
  - **Task 5 (`WP-0`..`WP-5` + `TestV1`–`TestV6` — DONE & VERIFIED):** Full `contrib/sdn-multicast-fec` NS-3.40 module implemented (`WP-1`..`WP-5`), debugged, and 100% passed across `./test.py -s sdn-multicast-fec`.
  - **Task 6 Milestone 1 (DONE & VERIFIED):** 1–4 video feeds (`0%..40%` FEC) multi-seed (`n=5`, `185` runs) NS-3 vs. MATLAB $C_{\text{cal}}=0$ comparison (`0.98%` MAPE, `0.402 Mbps` RMSE) exported to `journal_1_writing/figures/fig_milestone1_video_1to4_ns3_vs_matlab.{png,pdf}`.
- **Immediate Next Step (Remaining Task 6 Flagship Suites):**
  - Upon user confirmation of Milestone 1, execute the remaining **5 multi-seed flagship research experiments (`Exp 1`–`Exp 5`)** (`ns-3/experiments/`), compute 95% confidence intervals, and generate publication-grade IEEE figures overlaying Task 3 MATLAB curves with Task 5 NS-3 measurements into `journal_1_writing/figures/`.
- **Open Questions / Blockers:** None. Hardened Task 2 lockfile verified (`OK`); `read_only/` untouched. Ready for user authorization to begin Task 6.
