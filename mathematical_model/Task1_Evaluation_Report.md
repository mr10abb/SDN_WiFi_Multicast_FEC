# Task 1 Evaluation Report: Critical First-Principles Audit of `Gemini_online_output.txt`

**Project:** Journal 1 (Q1 IEEE) — Ubiquitous Multicast UDP Adaptive AL-FEC over Wired-SDN and Unmodified Non-SDN IEEE 802.11 Access Points  
**Evaluated Inputs:**  
- `/home/mr14aco/SDN_WiFi_Multicast_FEC/read_only/Gemini_online_output.txt` (1,153 lines)  
- `/home/mr14aco/SDN_WiFi_Multicast_FEC/read_only/Thesis_M_Robinson.pdf` (272 pages; core concept retained, legacy mathematics/results discarded per First-Principles Top-Tier Q1 Mandate)  
**Supporting Executable Audit:** `/home/mr14aco/SDN_WiFi_Multicast_FEC/mathematical_model/audit_task1.py`  
**Date:** 2026-12-07

---

## 1. Executive Verdict

### 1.1 High-Level Strategic & Architectural Thoughts: **Directionally Strong, With Key Protocol & Citation Corrections Required**
Gemini Online correctly diagnoses *why* the original thesis mathematics and experimental framing are below Q1 IEEE Transactions level (deterministic mean-rate RaptorQ sizing, unphysical periodic linear overlap $(T_{\text{on}}+\tau)/T_{\text{cyc}}$, single-transmission retry accounting in unicast backoff, drifting empirical calibration constants $C_{\text{cal}} \in \{-0.0646, +0.12, +0.17\}$, linear $O(L_{\max})$ switch rules, and video-only framing). Its two-journal architectural split—**Journal 1: Wired-SDN upstream-pruned AL-FEC over unmodified non-SDN Wi-Fi APs** vs. **Journal 2: Edge SDN-AP joint PHY MCS + AL-FEC optimisation**—is clean, non-overlapping, and well-motivated.

However, **four major architectural, standards, and scholarly errors** in Gemini Online's thoughts would fail Q1 peer review or fail at implementation time if not corrected:
1. **OpenFlow 1.3 Standards Violation (`OFPXMT_OFB_UDP_SRC` Masking):** Gemini Online's flagship TCAM compression scheme (`Proposition 3` and `Algorithms 1–2`) assumes standard OpenFlow 1.3 supports bitwise masks on UDP source ports (`udp_src = val/mask`). **In the official ONF OpenFlow 1.3 specification (and in NS-3's `ofswitch13` / `bofuss` switch datapath), L4 transport ports (`OFPXMT_OFB_UDP_SRC`, `UDP_DST`, `TCP_SRC`, `TCP_DST`) have `Mask: No`!** Masked `udp_src` exists only as a proprietary Open vSwitch Nicira extension (`NXM_OF_UDP_SRC_W`) or in later extensions, whereas **strict ONF OpenFlow 1.3** supports arbitrary/CIDR bitmasks natively on **`OFPXMT_OFB_IPV4_SRC`**, **`IPV4_DST`**, **`ETH_SRC/DST`**, and **`METADATA`**.
2. **Garbled / Hallucinated Bibliography Entries & Mischaracterised Baselines:** Several key literature citations in `Gemini_online_output.txt` (lines 77–81) have wrong authors, fabricated titles, wrong issue/page numbers, or misstated mechanisms (most notably **AMuSe/MuDRA**, which is attributed to the wrong authors and treated as an AL-FEC selector when MuDRA actually adapts *uncoded Wi-Fi multicast PHY MCS*).
3. **Incomplete Transition from Video to Ubiquitous Multicast UDP:** Lines 1–206 remain hardcoded around MPEG-TS/video (`35 packets x 7 x 188 B`, *IEEE Transactions on Broadcasting* targeting), and even lines 210–1153 assume constant-bitrate fixed-$K_{\text{pkt},i}$ blocks and bloated 275-byte HTTP-legacy UE feedback packets, missing bursty/variable-rate UDP ADU streams and lightweight binary UDP telemetry.
4. **IEEE 802.11n MAC/PHY Framing & Queuing Inaccuracies:** Gemini Online feeds 24-byte non-QoS MAC headers into HT-Mixed 802.11n PPDUs (IEEE 802.11-2020 Clause 9.2.4.5.1 requires 26-byte QoS Data headers for HT PPDUs), uses `DIFS` ($34\,\mu\text{s}$) instead of `AIFS[AC_BE]` ($43\,\mu\text{s}$) in Mode B EDCA, and suggests `AC_VI` `TxopLimit` in NS-3 as an exact equivalent to 35–100 packet SIFS bursts (ignoring that standard 802.11 `AC_VI` `TxopLimit` is $3.008\text{ ms}$, fitting only ~5 packets at MCS 2 before re-contending).

---

### 1.2 Mathematical Model Rigour: **Not Yet Q1-Rigorous — 8 Concrete Mathematical Defects Proven & Quantified**
While Gemini Online's mathematical structure is a huge leap beyond the thesis, **first-principles mathematical analysis and continuous-time Monte Carlo verification (`audit_task1.py`) uncovered 8 concrete mathematical flaws** across its propositions, proofs, and equations:

| # | Location in `Gemini_online_output.txt` | Defect Summary | Quantitative Severity (`audit_task1.py`) |
| :- | :--- | :--- | :--- |
| **M1** | **Prop. 1, Eq. (7)** (`Closed-Form Gaussian-Quantile Repair Bound`) | **False "Bound":** Uncorrected normal quantile ignores negative skewness of discrete Binomial lower tails and residual RaptorQ failure at $m = K_{\text{req}}$. | Under-predicts $r_i^*$ in **200 / 1,200 (16.7%)** tested cases; violates $\mathcal{P}_{\text{blk}} \le \epsilon_{\text{blk}}$ by up to **$26.5\times$**. |
| **M2** | **Eq. (11)–(15) & Prop. 2** (`Dual-Loop Conformal Offset`) | **Fatal SLA Target Conflation & Unscaled Step Size:** Compares cohort-mean block failure $\bar{e}_{i,j}$ against spatial outlier allowance $1 - \gamma_i$ ($0.05$) instead of comparing $\gamma_i$-quantile UE post-FEC failure against $\epsilon_{\text{blk},i}$ ($10^{-3}$). | Degrades homogeneous cells by **$50\times$** (towards 5% block loss), ratchets $\Delta r \to R_{\max}$ under $\ge 5\%$ dead-zone outliers, and moves at $0.02\text{ pkts}/10\text{ s}$! |
| **M3** | **Eq. (5)–(6) vs. Sec. 4.2** (`Binomial Sizing under Bursty CTMC Noise`) | **Unmodelled Intra-Block Temporal Correlation:** Assumes i.i.d. Binomial erasures inside a window $T_{w,i}$ even though Section 4.2 defines multi-millisecond `ON` bursts erasing consecutive packets together. | Actual erasure variance is **$1.64\times$** (paced) to **$6.18\times$** (burst) higher than i.i.d. Binomial; causes **$9.2\times$ to $110.8\times$** block-failure SLA violation! |
| **M4** | **Prop. 3, Eq. (20)–(21) & Alg. 1–2** (`Port-Mask Compression & Egress Rewrite`) | **(a)** `UDP_SRC` not maskable in strict ONF OF 1.3 / `bofuss`; **(b)** internal modulus self-contradiction ($2^{\lceil \log_2 L_{\max}\rceil}$ vs. $2^{\lfloor \log_2 L_{\max}\rfloor+1}$); **(c)** egress `Set-Field` corrupts transit branches unless isolated; **(d)** missing non-root drop rule causes `PacketIn` storms. | Breaks standard `ofswitch13`/`bofuss` compilation unless formulated on maskable `IPV4_SRC` CIDR prefixes (or OVS NXM); loose by $2\times$ on unaligned powers of two. |
| **M5** | **Prop. 4, Eq. (35)–(38)** (`Unicast A-MPDU Goodput under CTMC`) | **Non-Contiguous Vulnerability Merging & i.i.d. Subframe Assumption:** Merges `HT-Preamble` and `BA` (separated by $2.3\text{ ms}$ of data!) into one $84\,\mu\text{s}$ interval and uses $p_{\text{sub}}^B$ ($10^{-7}$) under $3\text{ ms}$ bursts. | Over-estimates active unicast rate $R_{\text{eff}}^{\text{uc}}$ under $\chi_{\text{CCA}}=1$ by up to **+23.6%** (`47.86` vs. `38.71 Mbps` at $d_{\text{int}}=0.5$), skewing $\Delta BW_{\text{uc}}$ slope! |
| **M6** | **Sec. 4.3, Eq. (29)–(34)** (`CCA Airtime Budget`) | **Spillover & Post-Busy Deferral Neglect:** Subtracts full $\rho_{\text{int}} = d_{\text{int}}$ *plus* full duration of frames spilling across `OFF -> ON` edges, while omitting post-`ON` DIFS resets and multi-AP co-channel contention domains. | Causes partial error cancellation in total $BW_{\text{uc}}$ (+1–3% net wall error) that breaks down when computing marginal $\Delta BW_{\text{uc}}$ reclamation! |
| **M7** | **Prop. 5, Eq. (17), (57)–(58)** (`Upper-Concave-Envelope Utility Solver`) | **Sigmoidal Giant-Chord Stalling & Tie-Break Omission:** On sigmoidal FEC utility curves, a single upper-concave-envelope chord jumps across the entire inflection valley $[0, k_{\text{knee}}]$; also omits `min argmax` tie-breaking required for $s_{i,m} > 0$. | "1-chord gap" hides up to **195.6% relative utility loss** vs. exact integer DP, whereas exact integer MCKP DP runs in **$< 0.2\text{ ms}$** with **0% gap**! |
| **M8** | **Section 10 MATLAB Script** (`lines 836–1153`) | **Code/Plot Mismatches:** Passes `S_flows=1` for a plot titled `S = 2 Flows`; uses `L_mac_nonqos=288` in `ppdu_ht`; uses `DIFS` for Mode B EDCA; omits `p_ctrl_0`; silently scales UEs as $50 \cdot S$ in Plot 3. | Produces mislabelled and physically inconsistent reference curves. |

Every single one of these 8 mathematical defects has a **clean, closed-form or polynomial-time first-principles fix**, detailed in Section 4 of this report so Task 2 can build a genuinely airtight Q1 IEEE Transactions model.

---

## 2. Evaluation of Architectural, Protocol, and Literature Thoughts

### 2.1 What Gemini Online Got Right (Keep & Build Upon)
1. **Two-Paper Architectural Separation:**
   - Keeping **Journal 1** strictly on **Wired-SDN + Unmodified Non-SDN Wi-Fi APs** (fixed multicast PHY rate, upstream core + edge switch layer pruning) and reserving **Edge SDN-AP + Joint PHY MCS & FEC control** for **Journal 2** gives each paper a distinct deployment model, distinct mathematical problem, and zero self-plagiarism/cannibalisation.
2. **Ubiquitous Multicast UDP Generalisation (IETF FECFRAME):**
   - Elevating the target from "SatIP / Bx-WiFi broadcast video" to **arbitrary sequenced multicast UDP datagram flows** (industrial telemetry, digital-twin state synchronisation, edge AI model/firmware push, vehicular map/sensor tiles, publish–subscribe messaging, and real-time media) dramatically broadens Q1 venue appeal (*IEEE/ACM ToN*, *IEEE TNSM*, *IEEE TMC*, *IEEE TWC*).
3. **Elimination of Calibration Constants ($C_{\text{cal}} = 0$) and Replacement of Periodic Interference:**
   - Replacing the thesis's deterministic $10\text{ ms}$ periodic square-wave overlap (which beat harmonically against the $20.48\text{ ms}$ / $204.8\text{ ms}$ beacon interval) with a **memoryless alternating-renewal / CTMC interference model** and exact IEEE 802.11 symbol-quantised framing with $C_{\text{cal}} = 0$ is essential for Q1 credibility.
4. **Upstream Multicast Tree Pruning + Dyadic Prefix TCAM Compression:**
   - Combining post-order multicast tree pruning ($k_i^{\max}(v,t) = \max_{j \in \operatorname{Desc}_i(v,t)} k_{i,j}(t)$) with power-of-two aligned dyadic range-to-prefix decomposition (`popcount` rule scaling $O(\log_2 L_{\max})$ vs. $O(L_{\max})$) is an elegant, provable systems-and-theory contribution for Journal 1—*once mapped onto a truly maskable OpenFlow 1.3 header field*.

### 2.2 Architectural & Standards Corrections Required
1. **Fixing OpenFlow 1.3 Header Masking (`IPV4_SRC` CIDR Prefixes vs. OVS `NXM_OF_UDP_SRC_W`):**
   - **Fact:** In ONF OpenFlow Switch Specification 1.3.x (Table 11, Section A.2.3.7) and in NS-3's `ofswitch13` (`bofuss`), `OFPXMT_OFB_UDP_SRC` has `Has mask = No`. Attempting to install `udp_src = val/mask` in `ofswitch13` fails validation (`OFPBMC_BAD_MASK`).
   - **Clean First-Principles Solution:** Formulate the cumulative layer header tuple and Proposition 3 over an **aligned $W$-bit maskable layer-index field**, with **two concrete, standard-compliant instantiations**:
     - **Primary (100% Pure ONF OpenFlow 1.3 + Unmodified `bofuss`/Hardware ASICs):** All repair layers of flow $i$ share a **single** multicast destination group $\mathcal{M}_{i,\text{fec}}$ and UDP destination port $P_{\text{dst},i,\text{fec}}$, while the head-end sender / Layer-Labelling VNF encodes layer index $n \in \{1, \dots, L_{\max,i}\}$ into the lower bits of an aligned virtual **IPv4 source address** $A_{\text{src},i,n} = A_{\text{base},i} + (n - 1)$ (e.g., inside `10.254.i.0/24` with $A_{\text{base},i} \equiv 0 \pmod{2^{\lceil \log_2 L_{\max,i}\rceil}}$). Because every dyadic mask `~((1 << q) - 1)` is a **contiguous CIDR prefix `/(32 - q)`** on `OFPXMT_OFB_IPV4_SRC`, it is 100% supported by strict ONF OpenFlow 1.3, hardware LPM/TCAM ASICs, and unmodified NS-3 `bofuss`; requires **only one IGMP multicast group** $\mathcal{M}_{i,\text{fec}}$; and is transparently received by standard `INADDR_ANY` multicast UDP sockets with **zero egress header rewriting**!
     - **Secondary (Open vSwitch / OpenFlow 1.5+ Software Switches):** Aligned UDP source ports $P_{\text{src},n} = P_{\text{base},i} + (n - 1)$ matched via OVS `NXM_OF_UDP_SRC_W` ($W = 16$). The mathematics ($\operatorname{popcount}(\kappa_d)$ CIDR prefixes) is **identical** for both!
2. **Literature Audit & Citation Corrections:**
   - Auditing lines 64–89 of `Gemini_online_output.txt` against IEEE Xplore / IETF RFC records revealed several citation errors that must be corrected before writing Journal 1:

| Gemini Online Citation (Lines 64–89) | Audit Finding | Verified Canonical Citation |
| :--- | :--- | :--- |
| `RFC 6681` cited as *"IETF FEC Framework (FECFRAME, RFC 6681)"* (lines 210, 269, 552) | **Conflated RFCs:** RFC 6363 is the FECFRAME architecture; RFC 6681 specifies Raptor & RaptorQ schemes *for* FECFRAME. | Cite **both** M. Watson et al., *Forward Error Correction (FEC) Framework*, IETF RFC 6363 (2011) **and** M. Luby et al., *Raptor FEC Schemes for FECFRAME*, IETF RFC 6681 (2012), alongside RFC 6330 (2011). |
| `Gupta, A., & Mohapatra, P. / Sheth, A. et al. (2016/2018): AMuSe: Empowering Panoramic... & MuDRA: Multicast Dynamic Rate Adaptation...` (line 80) | **Hallucinated authors & titles + misstated mechanism:** Real authors are V. Gupta, C. Gutterman, Y. Bejerano, G. Zussman. Furthermore, MuDRA adapts *uncoded PHY multicast rate (MCS)*, not AL-FEC layers! | V. Gupta, C. Gutterman, Y. Bejerano, and G. Zussman, *"Light-Weight Feedback Mechanism for WiFi Multicast to Very Large Groups—Experimental Evaluation,"* *IEEE/ACM Trans. Netw.*, vol. 24, no. 6, pp. 3826–3840, Dec. 2016 (AMuSe); and *"Experimental Evaluation of Large Scale WiFi Multicast Rate Control,"* *IEEE Trans. Wireless Commun.*, vol. 17, no. 4, pp. 2319–2332, Apr. 2018 (MuDRA). *(If adapting its 95%-quantile AIMD logic to FEC stepping as a baseline, explicitly name it an "AMuSe-inspired AIMD FEC baseline", not literal MuDRA.)* |
| `Lin, C.-H., Shieh, C.-K., & Hwang, W.-S. (2013)... IEEE Trans. Multimedia, 15(7), 1629–1642` (line 77) | **Wrong title, issue, and pages.** | C.-H. Lin, C.-K. Shieh, and W.-S. Hwang, *"An Access Point-Based FEC Mechanism for Video Transmission Over Wireless LANs,"* *IEEE Trans. Multimedia*, vol. 15, no. 1, pp. 195–206, Jan. 2013. |
| `Geithner, T., Sivrikaya, F., & Albayrak, S. (2022). DEWRiM: Dynamic Link Rate Selection... IEEE OJCOMS, 3, 1184–1201` (line 81) | **Wrong title and pages.** | T. Geithner, F. Sivrikaya, and S. Albayrak, *"Joint Link Rate Selection and Adaptive Forward Error Correction for High-Rate Wireless Multicast,"* *IEEE Open J. Commun. Soc.*, vol. 3, pp. 830–846, Apr. 2022. |
| `Imran, M. A. et al. (2024)... Proc. IEEE, 112(7), 912–945` (line 69) | **Real citation, poor topical fit:** Focuses on rural/hard-to-reach connectivity (LoRa, TVWS, FSO), not SDN/WLAN multicast. | Replace with directly relevant IETF/IEEE multicast UDP, digital-twin/edge distribution, and IEEE 802.11aa/ax groupcast references. |

3. **Target Q1 Venue Re-Alignment:**
   - Because Journal 1 targets **ubiquitous multicast UDP** rather than broadcast TV, primary Q1 IEEE target venues should be ***IEEE Transactions on Network and Service Management (TNSM)***, ***IEEE/ACM Transactions on Networking (ToN)***, or ***IEEE Transactions on Wireless Communications (TWC)*** (dropping *IEEE Transactions on Broadcasting* as primary target).

---

## 3. Detailed Equation-by-Equation Mathematical Rigour Audit

### 3.1 Topology & Ubiquitous UDP Block Model (Gemini Sections 1–2, Eq. 1–7)

1. **Restrictive "Unique Egress Switch" Wording (Section 1, line 263):**
   - Line 263 states each AP $j \in \mathcal{A}$ connects to a *"unique egress switch $v_{\text{eg}}(j) \in \mathcal{V}$"*, whereas Algorithm 2 (line 484) allows multiple APs on the same switch `{p_eg(j) : v_eg(j) = v}`.
   - **Fix:** Define each AP attachment as a unique **(egress switch, switch port) pair** $(v_{\text{eg}}(j), p_{\text{eg}}(j))$ so one edge switch can serve multiple APs on distinct ports, matching real enterprise PoE switch deployments.
2. **Co-Channel Contention Neighbourhoods vs. Single Global Channel $c$ (Section 1, line 267):**
   - Formulating wireless airtime over a single global channel $c$ obscures spatial reuse in multi-AP networks where distant co-channel APs or orthogonal-channel APs operate simultaneously.
   - **Fix:** Assign each AP $j$ an operating channel $c(j)$ and carrier-sense conflict neighbourhood $\mathcal{N}_{\text{cs}}(j) \subseteq \mathcal{A}_{\text{all}}$ from a symmetric conflict graph $\mathcal{G}_{\text{cs}}$, so every AP (or unicast link $e_{\text{uc}}$) has a well-defined local wireless airtime budget $\rho_{\text{uc},j}(t) \in [0,1]$.
3. **Variable-Rate / Bursty Ubiquitous UDP Flows (Eq. 3):**
   - Eq. (3) assumes fixed $K_{\text{pkt},i}$ per window $T_{w,i}$ from a constant bitrate $R_{\text{src},i}$. Real ubiquitous UDP flows (telemetry bursts, pub/sub batches, variable-size ADUs) may either use fixed-block framing ($K_{\text{pkt},i}$ datagrams per block) or window-based framing ($K_{\text{pkt},i,w}$ datagrams arriving in $T_{w,i}$ with mean $\bar{K}_{\text{pkt},i}$). Supporting block-header-signalled $K_{\text{pkt},i,w}$ (with stationary mean $\mathbb{E}[K_{\text{pkt},i,w}] = \bar{K}_{\text{pkt},i}$ in the airtime expectation) makes the protocol and model genuinely ubiquitous without complicating closed-form sizing.
4. **Defect M1 — Proposition 1 ("Closed-Form Gaussian-Quantile Repair Bound", Eq. 7) Is NOT a Mathematical Upper Bound:**
   - **Proof of Failure:** For $M_{\text{pkt}} \sim \operatorname{Binomial}(N_{\text{pkt}}, 1-l)$, when $l < 0.5$ the third central moment is $\mu_3 = -N_{\text{pkt}} l(1-l)(1-2l) < 0$ (negative skewness: heavier lower tail than $\mathcal{N}(N_{\text{pkt}}(1-l), N_{\text{pkt}} l(1-l))$). Moreover, Appendix A drops the residual RaptorQ decoding failure term $\sum_{m \ge \lceil K_{\text{req},i}\rceil} \binom{N_{\text{pkt}}}{m}(1-l)^m l^{N_{\text{pkt}}-m} 10^{-2(G_i(m-K_{\text{pkt},i})+1)} \le 10^{-2}\epsilon_{\text{blk},i}$ instead of budgeting $\epsilon_{\text{tail},i} = (1 - 10^{-2})\epsilon_{\text{blk},i}$.
   - **Empirical Audit (`audit_task1.py` Test 1):** Across 1,200 combinations of $(K_{\text{pkt}}, G, l, \epsilon_{\text{blk}})$, Gemini's Eq. (7) **under-predicts** $r_i^*$ in **200 / 1,200 cases (16.7%)**, producing post-FEC block failure rates up to **$26.5\times$ higher than $\epsilon_{\text{blk},i}$** (e.g., at $K_{\text{pkt}}=10, G=8, l=0.01, \epsilon_{\text{blk}}=10^{-5}$, $r_i^* = 3$ while $\tilde{r}_i = 2$, giving $\mathcal{P}_{\text{blk}} = 2.65 \times 10^{-4} > 10^{-5}$).
   - **First-Principles Fix for Task 2:**
     1. Note first that exact evaluation of $r_i^*$ via log-gamma / recursive Binomial PMFs over $r \in \{0, \dots, R_{\max,i}\}$ takes $O(R_{\max,i}(K_{\text{pkt},i}+R_{\max,i})) \approx 10^4$ flops ($< 20\,\mu\text{s}$) and is used directly by the controller (or precomputed into an $O(1)$ lookup table).
     2. For analytical scaling proofs, provide **both**:
        - A **provably strict Chernoff–Kullback–Leibler (Relative-Entropy) Analytical Upper Bound** $r_i^{\text{KL}}(l;\epsilon_{\text{blk},i}) \ge r_i^*(l;\epsilon_{\text{blk},i})$ derived from Sanov's Binomial tail inequality $\mathbb{P}(M_{\text{pkt}} \le m_{\text{req},i}-1) \le \exp\bigl(-N_{\text{pkt}} D_{\text{KL}}(\frac{m_{\text{req},i}-1}{N_{\text{pkt}}} \,\|\, 1-l)\bigr) \le (1 - 10^{-2})\epsilon_{\text{blk},i}$ (**verified 0 / 1,200 violations in `audit_task1.py`!**), **and**
        - Present Eq. (7) accurately as an **asymptotic second-order Gaussian quantile approximation** $\tilde{r}_i^{\text{approx}}(l;\epsilon_{\text{blk},i}) = \frac{l}{1-l}K_{\text{req},i} + O\!\bigl(\frac{z\sqrt{l K_{\text{req},i}}}{1-l}\bigr)$ explaining the $\Theta(\sqrt{K_{\text{pkt},i}})$ finite-block variance margin over naive mean-rate sizing!

---

### 3.2 Intra-Block Temporal Correlation & Dual-Loop Conformal Control (Gemini Section 3.2, Eq. 10–15 & Prop. 2)

1. **Defect M3 — Severe Finite-Block Overdispersion Under Bursty CTMC Interference:**
   - **Analytical Proof:** Under Section 4.2's alternating-renewal interference process $X(t) \in \{\text{OFF}, \text{ON}\}$ with $\bar{T}_{\text{on}} > 0$, indicator erasures $E_{w,1}, \dots, E_{w,N_{\text{pkt}}}$ of packets spaced by $\Delta t_{\text{pkt}}$ within block $w$ form a **positively correlated 2-state Markov (Gilbert–Elliott) chain** with lag-$s$ covariance:
     $$\operatorname{Cov}(E_{w,a}, E_{w,a+s}) = (p_{\text{err}}^{(\text{int})} - p_{\text{err}}^{(0)})^2 d_{\text{int}}(1 - d_{\text{int}}) \exp\!\bigl(-(\mu_{\text{on}} + \mu_{\text{off}}) s \Delta t_{\text{pkt}}\bigr) > 0.$$
     Consequently, $\operatorname{Var}\!\bigl(\sum_{a=1}^{N_{\text{pkt}}} E_{w,a}\bigr) > N_{\text{pkt}} l_u(1 - l_u)$ whenever $(\mu_{\text{on}} + \mu_{\text{off}})\Delta t_{\text{pkt}}$ is not $\gg 1$.
   - **Empirical Audit (`audit_task1.py` Test 4):** At $d_{\text{int}} = 0.30$ ($\bar{T}_{\text{on}} = 3\text{ ms}, \bar{T}_{\text{off}} = 7\text{ ms}$), sizing $r$ via i.i.d. Binomial Eq. (6) for target $\epsilon_{\text{blk}} = 10^{-3}$ yielded an actual block failure rate of **$9.2 \times 10^{-3}$ ($9.2\times$ target violation)** for evenly paced $200\text{ ms}$ packets ($\operatorname{Var} = 1.64\times$ Binomial) and **$0.1108$ ($110.8\times$ target violation!)** for SIFS-spaced bursts ($\operatorname{Var} = 6.18\times$ Binomial)!
   - **First-Principles Fix for Task 2:** Explicitly derive the **Gilbert–Elliott / 2-State CTMC Sampled Block-Failure Recursion** (and closed-form Markov variance inflation factor $\Phi_{\text{corr}} = \frac{1 + \varrho}{1 - \varrho}$ where $\varrho = e^{-(\mu_{\text{on}}+\mu_{\text{off}})\Delta t_{\text{pkt}}}$) in the stochastic channel analysis, proving rigorously *why* memoryless i.i.d. pre-FEC sizing under-protects bursty channels and motivating closed-loop post-FEC calibration!

2. **Defect M2 — Fatal SLA Contradiction & Unscaled Step Size in Gemini's Conformal Outer Loop (Eq. 11–15 & Prop. 2):**
   - **Proof of Failure:** Flow $i$'s SLA has **two orthogonal parameters**:
     1. $\gamma_i \in (0, 1]$: fraction of subscribed UEs on AP $j$ to be covered (excluding up to $1 - \gamma_i$ extreme spatial outliers), and
     2. $\epsilon_{\text{blk},i} \in (0, 1)$: maximum permissible post-FEC block failure probability *for each covered UE* (typically $10^{-4}$ to $10^{-3}$, whereas $1 - \gamma_i$ is typically $0.05$ to $0.10$).
     Gemini's Eq. (11)–(12) averages post-FEC failure across *all* UEs $\bar{e}_{i,j}(t_m)$ and drives $\bar{e}_{i,j}(t_m) \to 1 - \gamma_i$:
     - *Failure Mode A (Homogeneous/Clean Cell Degradation):* If all UEs have equal loss $l = 0.20$, inner sizing achieves $\bar{e}_{i,j} \approx 5 \times 10^{-4} \ll 0.05 = 1 - \gamma_i$. Eq. (12) then drives $\Delta r_{i,j}$ **negative** down toward $-r_{\text{trim},i}$ until **every UE in the cell suffers a 5% block failure rate ($50\times$ worse than $\epsilon_{\text{blk},i} = 10^{-3}$)** (`audit_task1.py` Test 2A)!
     - *Failure Mode B (Outlier Immunity Collapse):* If $\ge 1 - \gamma_i$ fraction of UEs are dead-zone outliers ($e_{u,i,w} = 1$), then $\bar{e}_{i,j} \ge (1-\gamma_i)\cdot 1 + \gamma_i \bar{e}_{\text{covered}} > 1 - \gamma_i$ at every finite $r$, causing Eq. (12) to ratchet $\Delta r_{i,j} \to R_{\max,i}$ (`audit_task1.py` Test 2B), destroying outlier filtering and violating Proposition 2's feasibility hypothesis!
     - *Failure Mode C (Glacial Convergence):* Updating packet offset $\Delta r_{i,j}$ by $\eta_{\text{dn}}((1-\gamma_i) - \bar{e}_{i,j}) \approx 0.4 \times 0.05 = 0.02\text{ pkts/epoch}$ takes **50 epochs (500 seconds)** just to adjust by **1 packet**!
   - **First-Principles Fix for Task 2 (True Spatial-Quantile Adaptive Conformal Inference):**
     - For each UE $u \in \mathcal{U}_{i,j}(t_m)$, compute UE $u$'s epoch post-FEC block failure rate $\hat{e}_{u,i}(t_m) = \frac{1}{|\mathcal{W}_i^{\text{ep}}(t_m)|}\sum_{w \in \mathcal{W}_i^{\text{ep}}(t_m)} e_{u,i,w}$, and take the **$\gamma_i$-spatial quantile across the cohort**:
       $$e_{i,j}^{(\gamma_i)}(t_m) = \inf\Bigl\{ e \in [0, 1] : \frac{1}{|\mathcal{U}_{i,j}(t_m)|}\sum_{u \in \mathcal{U}_{i,j}(t_m)} \mathbf{1}\{\hat{e}_{u,i}(t_m) \le e\} \ge \gamma_i \Bigr\}.$$
     - Apply Gibbs–Candès Adaptive Conformal Inference (or packet-scaled proportional-quantile control) directly on the **SLA violation indicator / excess** of $e_{i,j}^{(\gamma_i)}(t_m)$ relative to **$\epsilon_{\text{blk},i}$** (with step scale $\Delta_{\text{step}} \ge 1$ packets on violation, or indicator violation target $\alpha_{\text{ep}}$):
       - Eliminates all $\le 1 - \gamma_i$ dead-zone spatial outliers automatically via $Q_{\gamma_i}$,
       - Targets $\epsilon_{\text{blk},i}$ ($10^{-3}$) rather than $1 - \gamma_i$ ($0.05$) on homogeneous cells,
       - Converges in **2–5 epochs** under sudden burst-correlation shifts, and
       - Preserves an exact telescoping finite-time coverage regret proof!

---

### 3.3 Multi-Flow Utility Optimisation & Upper-Concave-Envelope Solver (Gemini Eq. 16–17, 57–58 & Prop. 5)

- **Defect M7 — Sigmoidal Single-Chord Stalling in Proposition 5:**
  - **Proof & Audit (`audit_task1.py` Test 7):** Proposition 5's mathematical bound (*"within at most one stopping envelope chord of the integer optimum"*) is technically true (held in 300/300 trials), **but** on a sigmoidal RaptorQ block-recovery curve $1 - \mathcal{P}_{\text{blk}}(K_{\text{pkt}}+r, l)$, the upper concave envelope skips the entire convex lower-tail region $[0, k_{\text{knee}}]$ in **one single chord**! When the residual airtime budget is slightly smaller than that giant chord (e.g., 22 repair layers available vs. a 24-layer chord), Gemini's algorithm terminates immediately without testing smaller feasible chords of other flows or intermediate points, yielding up to **195.6% relative utility loss** compared to the true integer optimum! In addition, Eq. (58) requires defining $k_{i,j}^\circ = \min \arg\max_k V_{i,j}(k)$ (smallest maximiser) to prevent zero-slope plateau ties ($s_{i,M_i} = 0$).
  - **First-Principles Fix for Task 2:**
    - Formulate the multi-flow airtime-constrained problem over **contention domain $c$** (coupling all co-channel multicast APs $j \in \mathcal{A}_{\text{mc}}(c)$, which simplifies to per-AP when channels are orthogonal!).
    - Discretising airtime into integer microsecond / packet quanta (or solving the Multiple-Choice Knapsack Problem directly over repair packet budget / airtime quanta via standard **Exact Dynamic Programming** when constrained, plus LP upper-concave-envelope relaxation with residual-chord greedy fallback for analytical duality insight) finds the **exact global integer optimum** in $O\!\bigl(|\mathcal{S}_c| \cdot L_{\max} \cdot B_{\text{pkt}}\bigr) \lesssim 3 \times 10^5$ operations (**$< 0.2\text{ ms}$** per 10-second epoch)! Combining the exact polynomial/pseudo-polynomial DP solver with the analytical Lagrangian KKT / concave-envelope interpretation gives both **0% optimality gap** in execution and clean theoretical insight.

---

### 3.4 Multicast Tree Pruning & Bitwise Prefix Rule Compression (Gemini Section 3.3 & 7.3, Prop. 3, Alg. 1–2)

- **Defect M4 Audit Results (`audit_task1.py` Test 3):**
  1. **Header Field Generalisation (Fixing OpenFlow 1.3 `UDP_SRC` Non-Maskability):** State Proposition 3 for any $W$-bit prefix/ternary-maskable layer-identifier field $\mathcal{F}_{\text{layer}}$—instantiated natively in **strict ONF OpenFlow 1.3** via `OFPXMT_OFB_IPV4_SRC` CIDR prefixes (`W = 32`, single multicast group $\mathcal{M}_{i,\text{fec}}$) and in Open vSwitch via `NXM_OF_UDP_SRC_W` (`W = 16`).
  2. **Resolving Gemini's Internal Modulus Contradiction:** Line 318 specifies $P_{\text{base},i} \equiv 0 \pmod{2^{\lceil \log_2 L_{\max,i}\rceil}}$, whereas Lines 440 and 708 claim $2^{\lfloor \log_2 L_{\max,i}\rfloor + 1}$ is required when $L_{\max,i} = 2^m$. `audit_task1.py` Test 3 verified across all $\kappa_d \in \{1, \dots, 64\}$ at $L_{\max,i} = 64, P_{\text{base},i} = 49216$ (divisible by $2^6 = 64$, not $128$) that $2^{\lceil \log_2 L_{\max,i}\rceil}$ produces **exact coverage and zero OpenFlow wildcard-bit violations** (`(val & ~mask) == 0`). Thus $2^{\lceil \log_2 L_{\max,i}\rceil}$ (for $L_{\max,i} \ge 1$) is both **necessary and sufficient**!
  3. **Tightening the Arbitrary Unaligned Base Bound (Eq. 20):** Gemini bounds the minimal dyadic cover of any interval of length $L \le L_{\max,i}$ by $2\lfloor \log_2 L_{\max,i}\rfloor + 2$. By segment-tree dyadic decomposition, for $L_{\max,i} \ge 2$ the tight maximum over all starting alignments is **$2\lfloor \log_2 L_{\max,i}\rfloor$** (achieved at $L = 2^m - 2$ starting at an odd address, e.g. `[1, 126]` uses 12 rules $= 2\lfloor \log_2 126\rfloor$, whereas $L = 128$ uses at most 8 rules).
  4. **Preventing Multicast `PacketIn` Storms & Egress Rewrite Transit Corruption:**
     - Include **one static switch-wide low-priority multicast drop rule** (`ipv4_dst = 239.0.0.0/8 -> DROP`, counted in $r_{v,\text{ctrl}}$) at every switch $v \in \mathcal{V}$. This eliminates all `OFPT_PACKET_IN` controller storms at non-root switches during asynchronous rule updates *and* removes the $+ \mathbf{1}\{v = v_{\text{src}}(i)\}$ per-flow drop-rule overhead!
     - Specify that whenever optional egress header rewriting is enabled for a legacy fixed-tuple receiver on AP $j$ attached to a transit switch $v_{\text{eg}}(j)$, OpenFlow 1.3 must either output to all transit switch ports **before** executing `Set-Field` + `Output(p_eg(j))` in `OFPIT_APPLY_ACTIONS`, or use an `OFPGT_ALL` Group Table entry with isolated per-bucket packet copies.

---

### 3.5 IEEE 802.11 Framing, CTMC Interference, Airtime Budget & Unicast Goodput (Gemini Sections 4–5, Lemma 1, Prop. 4, Cor. 1)

1. **IEEE 802.11n Framing & EDCA Timing Fixes:**
   - **HT QoS Header:** All IEEE 802.11n HT-Mixed Data PPDUs (`HtMcs0`–`HtMcs7`) carry a 26-byte QoS Data MAC header (+ 8 B LLC/SNAP + 4 B FCS = $38\text{ B} = 304\text{ bits}$); legacy non-QoS headers ($288\text{ bits}$) apply only to non-HT legacy OFDM ($6\text{–}54\text{ Mbps}$) groupcast. Formulate $L_{\text{oh,mac}}^{\text{mc}} \in \{288, 304\}$ consistently with the PHY format (and note NS-3 `ApWifiMac` uses $304\text{ bits}$ when `QosSupported=true`).
   - **EDCA Mode A / Mode B:** In Mode B (standard EDCA `AC_BE` groupcast), $\tau_{\text{AIFS,BE}} = \tau_{\text{SIFS}} + 3\sigma = 43\,\mu\text{s}$ (not $\tau_{\text{DIFS}} = 34\,\mu\text{s}$, which corresponds to `AIFSN = 2` in `AC_VI`/`AC_VO` or legacy DCF!). In Mode A (DTIM / TXOP burst), account for the finite `TxopLimit` (or DTIM CAB burst duration) if bursts are segmented across multiple TXOPs: $\lceil N_{\text{burst}} / N_{\text{txop}}\rceil$ channel acquisitions.
2. **Defects M5 & M6 — Exact 2-State CTMC Timeline Analysis for Unicast A-MPDU Goodput (`audit_task1.py` Test 6):**
   - **Root Cause of +23.6% Error in $R_{\text{eff}}^{\text{uc}}$ under $\chi_{\text{CCA}} = 1$:**
     In an RTS/CTS + A-MPDU + Block-ACK exchange of total duration $\tau_{\text{succ}} \approx 2.5\text{ ms}$, `HT-Preamble` starts at $t_{\text{data}} = t_0 + \tau_{\text{RTS}} + 2\tau_{\text{SIFS}} + \tau_{\text{CTS}}$, subframe $b \in \{1,\dots,B\}$ occupies $[t_{\text{sub},b}, t_{\text{sub},b} + \tau_{\text{sub}}]$, and `Block ACK` starts at $t_{\text{BA}} = t_{\text{data}} + \tau_{\text{data}} + \tau_{\text{SIFS}}$.
     Under $\chi_{\text{CCA}} = 1$, $X(t_0) = \text{OFF}$ at `RTS` initiation, **not** at $t_{\text{BA}}$! Over the $2.4\text{ ms}$ elapsed between $t_0$ and $t_{\text{BA}}$, the 2-state CTMC $X(t) \in \{\text{OFF}, \text{ON}\}$ (with transition rates $\lambda_{\text{on}} = 1/\bar{T}_{\text{off}}$ and $\mu_{\text{off}} = 1/\bar{T}_{\text{on}}$, total rate $\nu = \lambda_{\text{on}} + \mu_{\text{off}}$) evolves according to its **exact Kolmogorov transition matrix**:
     $$P_{\text{OFF}\to\text{ON}}(\Delta t) = d_{\text{int}}\bigl(1 - e^{-\nu \Delta t}\bigr), \qquad P_{\text{OFF}\to\text{OFF}}(\Delta t) = (1 - d_{\text{int}}) + d_{\text{int}} e^{-\nu \Delta t}.$$
   - **Exact Closed-Form CTMC Subframe & Exchange Survival (For Task 2):**
     - At any offset $\Delta t \ge 0$ after frame-exchange initiation $t_0$ (where $\mathbb{P}(X(t_0)=\text{OFF}) = 1$ if $\chi_{\text{CCA}}=1$, and $1 - d_{\text{int}}$ if $\chi_{\text{CCA}}=0$), the exact probability that $X(t_0 + \Delta t) = \text{OFF}$ is:
       $$q_{\text{off}}(\Delta t) = (1 - d_{\text{int}}) + \chi_{\text{CCA}}\, d_{\text{int}} e^{-\nu \Delta t},$$
       and therefore the **exact probability that a sub-segment $[t_0 + \Delta t,\, t_0 + \Delta t + \tau_{\text{seg}}]$ avoids interference completely** is:
       $$S_{\text{clean}}(\Delta t, \tau_{\text{seg}}) = q_{\text{off}}(\Delta t)\exp\!\left(-\frac{\tau_{\text{seg}}}{\bar{T}_{\text{off}}}\right)!$$
     - Look how compact, closed-form, and **100% exact** $S_{\text{clean}}(\Delta t, \tau_{\text{seg}})$ is!
       - At $\Delta t = 0$, $1 - S_{\text{clean}}(0, \tau) = 1 - [(1-d_{\text{int}}) + \chi_{\text{CCA}} d_{\text{int}}]e^{-\tau/\bar{T}_{\text{off}}} = 1 - (1-d_{\text{int}})^{1-\chi_{\text{CCA}}} e^{-\tau/\bar{T}_{\text{off}}}$, **recovering Lemma 1 identically at $\Delta t = 0$**!
       - At $\Delta t = t_{\text{sub},b} - t_0 > 0$, it gives the **exact** offset-dependent erasure rate $p_{\text{sub},b}$ of each subframe $b \in \{1, \dots, B\}$ across the A-MPDU (showing how later subframes in a long A-MPDU under $\chi_{\text{CCA}}=1$ suffer progressively higher erasure risk as `OFF` ages—a real physical effect in 802.11n!) and the exact survival probability of `CTS` and `Block ACK` at their true timeline offsets!
       - Furthermore, under $\chi_{\text{CCA}} = 1$, calculating the exact expected **in-`OFF` airtime** expended per unicast renewal cycle (excluding spillover portion $\tau_{\text{spill}}$ already counted inside $\rho_{\text{int}} = d_{\text{int}}$, and adding post-`ON` DIFS resets) eliminates the $+23.6\%$ error in $R_{\text{eff}}^{\text{uc}}$ completely!

---

### 3.6 Audit of Gemini Online's MATLAB Reference Script (Lines 836–1153)

Five concrete implementation bugs were identified in `wired_sdn_multicast_udp_model.m` (to be avoided cleanly in Task 3):
1. **Flow-Count Mismatch (Lines 936 vs. 954):** Calls `eval_system_point(cfg_out, 1, d, 0)` (`S_flows = 1`), while labelling the plot `Hidden-Node Regime (\chi_{CCA} = 0, S = 2 Flows)`.
2. **Silent UE Population Multiplication (Lines 1106, 1111):** Multiplies uplink feedback airtime $\rho_{\text{fb}}$ by `S_flows` assuming $50 \times S$ disjoint UEs (`250` UEs at $S=5$) rather than testing a fixed physical population of UEs subscribing to multiple flows with consolidated header amortisation (`S_fb_hdr + S * S_fb_rec`).
3. **HT Non-QoS Header & EDCA AIFS Bugs (Lines 1071–1076):** Passes `L_mac_nonqos = 288` into `ppdu_ht(...)` and uses `cfg.DIFS` ($34\,\mu\text{s}$) instead of `AIFS[AC_BE]` ($43\,\mu\text{s}$) in Mode B.
4. **Clean-Channel Control Error Omission (Lines 1131–1132):** Sets `p_hs` and `p_hdr` to `overlap_prob(...) * cfg.p_ctrl_int`, implicitly hardcoding `p_ctrl_0 = 0` while data frames use `p_uc_0 > 0`.
5. **Merged Vulnerability Windows & i.i.d. `p_sub^B` (Lines 1131–1136):** Suffers from Defect M5 above.

---

## 4. Summary of Approved Blueprint for Task 2 (Hardened IEEE LaTeX Mathematical Model)

To achieve top-tier Q1 IEEE Transactions rigour in **Task 2**, the mathematical formulation in `mathematical_model/journal1_mathematical_model.tex` will incorporate the following upgrades from first principles:

1. **System & Multi-Cell Conflict Graph Model:** Directed wired OpenFlow 1.3 graph $\mathcal{G} = (\mathcal{V}, \mathcal{E})$, multiple APs per egress switch via unique $(v_{\text{eg}}(j), p_{\text{eg}}(j))$ attachments, arbitrary multi-flow UE subscriptions $\Psi(u,t) \subseteq \mathcal{S}$, and a wireless carrier-sense conflict graph defining co-channel contention domains $\mathcal{N}_{\text{cs}}(j)$ across multi-AP deployments.
2. **Ubiquitous Multicast UDP & Packetised RaptorQ Model (RFC 6363 / RFC 6681 / RFC 6330):** Generic sequenced UDP ADU blocks $(T_{w,i}, K_{\text{pkt},i}, G_i, S_{\text{sym},i}, \epsilon_{\text{blk},i}, \gamma_i)$; exact Binomial-tail sizing $r_i^*$ + **Gilbert–Elliott / 2-State CTMC correlated-erasure block-failure recursion & variance-inflation analysis** + **provably strict Chernoff–KL analytical upper bound** $r_i^{\text{KL}} \ge r_i^*$ alongside the asymptotic Gaussian quantile scaling law + Beta-Binomial cold-start regularisation.
3. **Corrected Spatial-Quantile Adaptive Conformal & Exact Multi-Flow Utility Control:**
   - **Policy A (Spatial-Quantile Conformal SLA Selector):** Calibrates repair offset $\Delta r_{i,j}(t_m)$ using the **$\gamma_i$-quantile UE post-FEC failure rate** $e_{i,j}^{(\gamma_i)}(t_m)$ against **$\epsilon_{\text{blk},i}$** with packet-scaled conformal steps and an airtight finite-time coverage theorem that preserves both outlier immunity and $\epsilon_{\text{blk},i}$ fidelity.
   - **Policy B (Airtime-Constrained Multi-Flow Utility Selector):** Solves the contention-domain multi-flow Multiple-Choice Knapsack Problem to **exact global integer optimality** via sub-millisecond Dynamic Programming, paired with upper-concave-envelope Lagrangian KKT analysis.
4. **Upstream Multicast Tree Pruning & Strict OpenFlow 1.3 Dyadic Prefix Compression:**
   - Post-order tree pruning $k_i^{\max}(v,t)$ + single static switch-wide multicast table-miss drop rule (zero `PacketIn` storms, zero per-flow drop-rule overhead).
   - Exact $\operatorname{popcount}(\kappa_d)$ dyadic range-to-prefix theorem with tight alignment condition $\equiv 0 \pmod{2^{\lceil \log_2 L_{\max,i}\rceil}}$ and tight unaligned bound $2\lfloor \log_2 L_{\max,i}\rfloor$, instantiated natively in **strict ONF OpenFlow 1.3** via `OFPXMT_OFB_IPV4_SRC` CIDR prefixes (`bofuss`/hardware-compatible) and OVS `NXM_OF_UDP_SRC_W`, plus transit-safe egress `Set-Field` / `OFPGT_ALL` semantics.
5. **Exact 2-State CTMC Timeline Airtime & Renewal-Reward Unicast Goodput Model ($C_{\text{cal}} = 0$):**
   - Exact IEEE 802.11a/n QoS HT symbol-quantised framing, Mode A (DTIM / finite-TXOP SIFS bursts) and Mode B (EDCA `AIFS`), offset-exact CTMC clean-segment survival $S_{\text{clean}}(\Delta t, \tau_{\text{seg}})$, spillover-consistent $\chi_{\text{CCA}} \in \{0,1\}$ airtime budget, exact Renewal-Reward A-MPDU goodput $R_{\text{eff}}^{\text{uc}}$, and linear/affine multi-flow unicast reclamation laws.

