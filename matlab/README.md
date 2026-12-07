# Journal 1 — Toolbox-Free MATLAB Analytical & Verification Suite

This folder contains the self-contained, **100% parameterised**, **zero-calibration ($C_{\text{cal}} = 0$)**, **toolbox-free** MATLAB reference implementation of the hardened IEEE mathematical model (`../mathematical_model/journal1_mathematical_model.tex`) for **Adaptive Application-Layer Forward Error Correction (AL-FEC) over Ubiquitous Multicast UDP Across Wired-SDN and Unmodified IEEE 802.11 Access Points**.

Every file is thoroughly commented for both **domain experts** (with exact equation, proposition, and lemma numbers matching `journal1_mathematical_model.tex`) and **non-experts** (with plain-English physical intuition). Zero paid MATLAB toolboxes are required.

---

## 1. Quick Start

### Option A — Interactive MATLAB Desktop
Open MATLAB, navigate to this `matlab/` directory, and run:
```matlab
[results, cfg] = run_journal1_model();
```
This automatically:
1. Verifies the SHA-256 cryptographic lock on `journal1_mathematical_model.tex` (when inside the project repository; gracefully skipped if this `matlab/` folder is distributed standalone),
2. Runs all 5 analytical and continuous-time Monte Carlo validation suites (`validate_matlab_monte_carlo.m`),
3. Displays and exports **6 multi-panel diagnostic & proof figures** (`results/fig1_*.png`/`.pdf` through `fig6_*.png`/`.pdf`), and
4. Saves CSV and MAT reference datasets (`results/ref_*.csv`, `results/journal1_matlab_results.mat`).

### Option B — Command-Line / Terminal Batch Execution
From a bash/terminal prompt:
```bash
matlab -batch "addpath('/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab'); run_journal1_model('ShowFigures', false)"
```
or run only the assertion/Monte Carlo verification suite:
```bash
matlab -batch "addpath('/home/mr14aco/SDN_WiFi_Multicast_FEC/matlab'); validate_matlab_monte_carlo"
```

---

## 2. Customising Any Parameter (Zero Hardcoded Constants)

You can override any UDP payload size, symbol grouping, block window, feedback period, feedback content schema, wireless interference duty cycle, Clear Channel Assessment (CCA) mode, or OpenFlow mask width directly via Name-Value pairs in `run_journal1_model(...)` or `default_system_config(...)`:

```matlab
% 1. Switch to Workload Archetype 1 (50 ms Industrial Digital-Twin UDP sync,
%    asymmetric G_src=2 / G_fec=4 packets, 2.0 s Compact 160-bit UDP feedback):
[res1, cfg1] = run_journal1_model('ArchetypeIndex', 1, 'NumFlows', 6);

% 2. Customise UDP source/repair payload sizes, feedback period, feedback sampling,
%    and test Hidden-Node interference (CCAMode = 0):
[res2, cfg2] = run_journal1_model( ...
    'SymbolSize_bits',       1024, ...          % 128-byte encoding symbols
    'SourceSymbolsPerPkt',   4, ...             % 512 B + header source UDP datagrams
    'RepairSymbolsPerPkt',   8, ...             % 1024 B + header repair UDP datagrams
    'SourcePktsPerBlock',    40, ...            % 40 source packets per block
    'BlockWindow_s',         0.100, ...         % 100 ms protection block window
    'FeedbackSchema',        'mobility_burst', ... % Toggleable telemetry modules
    'FeedbackPeriod_s',      2.5, ...           % 2.5 s feedback period (0.4 Hz)
    'FeedbackSampleProb',    0.50, ...          % 50% UE active feedback sampling
    'InterferenceDutyCycle', 0.30, ...          % 30% bursty CTMC interference
    'CCAMode',               0, ...             % 0 = Hidden-node, 1 = Carrier-sensed
    'OpenFlowMaskWidth',     32);               % 32 = strict OF 1.3 IPv4 CIDR, 16 = L4 port
```

For lower-level customisation (e.g., toggling individual node-level or per-flow telemetry fields $\chi_{\text{fb}}^{(f)}$, editing the directed wired switch graph `cfg.topo`, or changing IEEE 802.11 slot/SIFS/A-MPDU parameters), inspect and modify the `cfg` struct returned by `default_system_config()`.

---

## 3. Module Architecture & LaTeX Traceability

| File | Role & Corresponding Hardened LaTeX Equations |
| :--- | :--- |
| `run_journal1_model.m` | **Main distributable entry point:** orchestrates validation, parameter sweeps, 6 proof figures, CSV/MAT export, and console reporting. |
| `default_system_config.m` | Builds the 100% parameterised `cfg` struct ($C_{\text{cal}}=0$), Table II ubiquitous UDP workload presets, modular feedback schemas, and 7-switch wired topology. |
| `wifi_ppdu_timings.m` | Symbolic IEEE 802.11 legacy/HT PPDU symbol-ceiling durations (Eq. 22), QoS A-MPDU aggregation (Eq. 23), Mode A/B multicast overhead (Eq. 27), and modular feedback fragmentation (Eq. 14–15). |
| `raptorq_block_sizing.m` | Asymmetric & symmetric packetised AL-FEC failure probability (Eq. 6–8), exact minimum repair count $r_i^*$ (Eq. 9), Beta-Binomial cold-start (Eq. 10), and **Proposition 1** non-asymptotic KL & closed-form Chernoff upper bounds (Eq. 11). |
| `interference_erasure_model.m` | 2-state CTMC Kolmogorov matrix (Eq. 24), **Lemma 1** exact intra-block burst variance (Eq. 12), **Lemma 2** offset-dependent overlap & in-`OFF` airtime (Eq. 25–26), and spatial UE loss cohorts. |
| `sdn_fec_selectors.m` | **Policy A** Protected-Subcohort Quantile-Conformal selector & **Proposition 2** outage bound (Eq. 16–19); **Policy B** & **Proposition 3** exact Multi-Flow MCKP Dynamic Programming solver + Andrew monotone-chain upper concave hulls (Eq. 20–21); SAFEC & greedy comparators. |
| `sdn_tree_and_tcam.m` | Shortest-path multicast tree & upstream pruning $k_i^{\max}(v,t)$ (Eq. 22), wired link bandwidths (Eq. 23–25), and **Proposition 4 / Algorithm 1** $W$-bit aligned CIDR prefix compiler ($W=32$ `OFPXMT_OFB_IPV4_SRC` & $W=16$ L4 masks) + bitmask packet verifier. |
| `unicast_renewal_goodput.m` | Zero-calibration contention-domain airtime budget (Eq. 28–32), **Proposition 5** $2(N_{\text{retry}}+1)$-state Markov Renewal-Reward unicast A-MPDU goodput & closed-form $\chi_{\text{CCA}}=1$ reduction (Eq. 33–40), and **Corollary 1** multi-flow reclamation (Eq. 41–42). |
| `plot_thesis_reference_comparison.m` | **Familiar physical 1–4 video stream reference plotter:** plots Unicast Bandwidth Availability & Gain vs. Allocated FEC % for 1, 2, 3, and 4 reference video streams (`fig7_thesis_reference_video_streams`), directly comparable to Thesis Ch. 3 Fig. 22 and Ch. 7 Figs. 171–173. |
| `validate_matlab_monte_carlo.m` | Standalone 5-suite automated assertion & continuous-time timeline Monte Carlo validator. |
| `run_journal1_matlab_benchmarks.m` | Thin headless CLI batch wrapper calling `run_journal1_model('ShowFigures', false)`. |

