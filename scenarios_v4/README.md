# `scenarios_v4/` — Version 4 (`Task 6-v4`) Deterministic CRN Simulation Schedules

This directory provides the **1:1 matched Common-Random-Number (CRN) scenario timelines** shared by `mathematical_model_v4/`, `matlab_v4/` (`n = 30` seeds: `101..130`), and full-stack `ns-3` `v4` (`n = 15` progressive Waves 1–3: `101..115`).

---

## 1. Directory Layout

```text
scenarios_v4/
├── generate_v4_timelines.py        # Self-contained deterministic CRN timeline generator
├── validate_v4_timelines.py        # Full structural, physical, bounds, and SHA-256 validator
├── README.md                       # This specification
└── timelines/
    ├── timeline_index.csv          # 150-row summary index (5 experiments x 30 seeds)
    ├── exp_v4_{1..5}_manifest.json # 5 scenario manifests (topology, streams, 12 architectures)
    └── exp_v4_{1..5}/
        └── seed_{101..130}.json    # 150 compact per-seed CRN timeline files
```

---

## 2. Common Horizon, CRN Isolation, & Seed Mapping

- **Common Horizon:** `warmup_sec = 15.0` ($t \in [-15.0, 0.0)$), `sim_sec = 900.0` ($t \in [0.0, 900.0]$), `dt_grid_sec = 1.0` (`901` integer grid points `0..900`), partitioned into six `150 s` chapters: `[[0,150], [150,300], [300,450], [450,600], [600,750], [750,900]]` (`P1..P6`).
- **Isolated CRN RNG Substreams:** For each `(exp_id, seed)` and physical domain $d \in \{\text{rng\_mob}, \text{rng\_rf}, \text{rng\_crowd}, \text{rng\_vbr}\}$, an independent `PCG64` generator is initialized from:
  ```python
  int.from_bytes(hashlib.sha256(f"{exp_id}:{seed}:{domain}".encode("utf-8")).digest(), "little")
  ```
  Querying or perturbing one domain never alters any other domain's sequence.
- **Seed Allocation:**
  - `101..105`: NS-3 Wave 1 (`n = 5`)
  - `106..110`: NS-3 Wave 2 (`n = 10` cumulative)
  - `111..115`: NS-3 Wave 3 (`n = 15` cumulative)
  - `101..130`: `matlab_v4` (`n = 30`)

---

## 3. Canonical 12 Architectures (Clean Academic Display Names)

Every manifest lists all 12 canonical architecture slots (15 variant IDs total):

| Slot | Variant ID(s) | Clean Academic Display Name |
|---:|---|---|
| 1 | `bx_sdn_vnf` | `Bx-SDN (VNF)` |
| 2 | `bx_sdn_cooperative` | `Bx-SDN (Cooperative)` |
| 3 | `edge_only_sdn_drop` | `Edge-Only SDN Drop` |
| 4 | `unprotected_multicast` | `Unprotected Multicast` |
| 5 | `oracle_static_fec` | `Oracle Static FEC` |
| 6 | `airtime_matched_static_fec` | `Airtime-Matched Static FEC` |
| 7 | `sender_adaptive_fec` | `Sender-Adaptive FEC` |
| 8 | `safec_layered_igmp` | `Receiver-Driven Layered FEC (SAFEC)` |
| 9 | `in_ap_m2u` | `In-AP M2U` |
| 10 | `per_layer_vlan`, `per_ap_static_vlan` | `Per-Layer 802.1Q VLANs`, `Per-AP 802.1Q VLANs` |
| 11 | `rfc5740_norm`, `hybrid_unicast_nack` | `RFC 5740 NORM`, `Hybrid Unicast NACK` |
| 12 | `ieee80211aa_gcr_ur`, `ieee80211aa_gcr_ba` | `802.11aa GCR-UR`, `802.11aa GCR-BA` |

---

## 4. Five Standardized `900 s` Scenarios

| Experiment | Topology | UEs / Streams | Key Operational Mechanisms |
|---|---|---|---|
| `exp_v4_1` | 12-switch `ANSI/TIA-942-B` (2 core, 4 agg, 6 edge), 8 `802.11ax` APs across 2 floors | `80` UEs, `S = 3` | Lab `AP 7` stepped hidden interference (`90–540 s`), `56` Auditorium UEs egress at `1.1 ± 0.2 m/s` vacating `AP 1–2` by `t = 360 s` (`260 s` IGMPv3 overhang vs `~18 s` `Bx-SDN` prune), Seminar/Cafe split + `600–780 s` interference |
| `exp_v4_2` | `Clos` leaf-spine (2 spines, 4 leaves = 6 switches), 8 `802.11ax` APs + `A ∈ {4..64}` scaling metadata | `80` UEs (`10`/AP), `S = 4` (`4.5 Mbps` each) | `6–7` APs stay clean (`d_int <= 0.025`) at all times while rotating hidden/exposed bursts and a `300–450 s` walking mobile hotspot (`AP 3 -> 4 -> 5`) shift across wings |
| `exp_v4_3` | `80.0 ms` RTT (`40.0 ms` one-way) `ITU-T G.652.D` metro WAN to VNF `10.1.0.40`, 7-switch `TIA-942`, 4 APs | `48` UEs, `S = 2` | VBR scene shifts (`3.2 -> 12.8 -> 3.6 -> 13.6 -> 4.0<->11.5 -> 3.4 Mbps`, crossing `RS-256 <-> RaptorQ` at `255` symbols) + six `35 s` hidden bursts (`d_int = 0.40`) on `AP 2` |
| `exp_v4_4` | 7-switch `TIA-942`, 4 APs | `64` UEs, `S = 8` (`2 -> 4 -> 8 -> 4 -> 2`) | Digital Twin (`128 B`), V2X LiDAR (`200 B`), VBR HD Video (`90–810 s`), 4 Edge AI Model Carousels (`225–600 s`, `1400 B` `RaptorQ`), simultaneous exposed (`cca=1, 0.28`) & hidden (`cca=0, 0.34`) stress on `AP 3–4` while `AP 1–2` stay clean (`0.02`) |
| `exp_v4_5` | 9-switch `TIA-942`, 6 APs (`AP 5–6` overflow initially OFF) | `160` UEs (`80` `ns3_subset`), `S = 3` | Flash-crowd `U = 4 -> 12 -> 160 -> 8`, overflow `AP 5–6` ON at `t = 240 s`, hidden concession bursts (`270–750 s`), `3` outlier UEs on clean `AP 1` (`450–585 s`), `AP 3` power-off at `t = 600 s` with `< 1 s` UE failover (`ET-UDP K_target=30` vs `RTCP-XR 96 B`), zero controller restarts |

---

## 5. Seed JSON Schema Summary

Each `exp_v4_k/seed_s.json` uses compact JSON (`round(val, 3)`) with:
- `ap_timelines["AP{j}"]`: `901`-element arrays `d_int` ($\in [0.0, 0.45]$), `T_on_ms` ($\ge 3.008$), `cca_sensed` ($\in \{0,1\}$), `ap_power_on` ($\in \{0,1\}$).
- `flow_timelines["S{i}"]`: `901`-element arrays `bitrate_mbps`, `active` ($\in \{0,1\}$).
- `ues`: per-UE `id`, `join_sec`, `leave_sec`, `ns3_subset`, `outlier`, piecewise-linear keyframes `(t_wp, x, y, z)`, and association timeline `ap_assoc` (`[[t_sec, ap_id], ...]`).
- `events`: sorted discrete scenario events.

---

## 6. Regenerate & Validate

```bash
python3 /home/mr14aco/SDN_WiFi_Multicast_FEC/scenarios_v4/generate_v4_timelines.py
python3 /home/mr14aco/SDN_WiFi_Multicast_FEC/scenarios_v4/validate_v4_timelines.py
```
