#!/usr/bin/env python3
"""
Generate all 8 data & topology/3D IEEE TNSE figures at EXACT 1:1 IEEEtran
two-column physical print width (7.16 inches) with true 7.8-9.0 pt IEEE
Times/STIX serif typography, pure IEEE academic terminology (zero internal
codenames), outside-axes legends, uniform unboxed annotations, zoomed ortho 3D
enterprise layout, and high-contrast greyscale/B&W separability:
  - fig_j1_2b_topologies_and_3d_enterprise_layout.{pdf,png} (7.16 x 5.15 in, 2-row GridSpec)
  - fig_j1_3_codec_coalescing_optionb.{pdf,png}             (7.16 x 2.85 in, 1x3)
  - fig_j1_4_mimo_pareto_protocol_families.{pdf,png}        (7.16 x 5.20 in, 2x2)
  - fig_j1_5_topologies_mc_controller_scale.{pdf,png}       (7.16 x 2.90 in, 1x3)
  - fig_j1_6_ns3_zerocal_wmm_coalescing_optionb.{pdf,png}   (7.16 x 5.20 in, 2x2)
  - fig_j1_7_ns3_3d_enterprise_pareto_n2plus_mimo.{pdf,png} (7.16 x 5.20 in, 2x2)
  - fig_j1_8_ns3_transients_roaming_subsampling.{pdf,png}   (7.16 x 2.90 in, 1x3)
  - fig_j1_9_ns3_spacing_tcam_churn_pareto.{pdf,png}        (7.16 x 2.85 in, 1x2)
  - fig_j1_11_hw_empirical_results.{pdf,png}               (7.16 x 2.85 in, 1x3)
"""

import csv
import math
import os
import shutil
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, Polygon, Circle
from matplotlib.lines import Line2D
from mpl_toolkits.mplot3d.art3d import Poly3DCollection
from PIL import Image

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_DIR = os.path.dirname(SCRIPT_DIR)
V3_CSV_DIR = os.path.join(REPO_DIR, "matlab_v3", "results")
NS3_V2_DIR = os.path.join(REPO_DIR, "ns-3", "experiments", "results_v2")
NS3_V3_DIR = os.path.join(REPO_DIR, "ns-3", "experiments", "results_v3")
HW_ETUDP_DIR = os.path.join(REPO_DIR, "physical_testbed", "hardware_logs", "hw_stage4_all_etudp")
HW_RTCPXR_DIR = os.path.join(REPO_DIR, "physical_testbed", "hardware_logs", "hw_stage4_mode1_rtcpxr")
FIG_DIR = os.path.join(SCRIPT_DIR, "figures")
BRAIN_DIR_PREV = "/home/mr14aco/.gemini/antigravity/brain/358bcdd0-da13-4ad2-aff6-3884f1fb0d41"
BRAIN_DIR_CUR = "/home/mr14aco/.gemini/antigravity/brain/de52898d-fdb1-4559-85eb-656077cdb78e"
BW_AUDIT_DIR = os.path.join(BRAIN_DIR_PREV, "scratch", "bw_audit")

for d in (FIG_DIR, BRAIN_DIR_PREV, BRAIN_DIR_CUR, BW_AUDIT_DIR):
    os.makedirs(d, exist_ok=True)

# -----------------------------------------------------------------------------
# 1:1 IEEEtran Print-Scale Times/STIX Serif Configuration (8.0-9.0 pt)
# -----------------------------------------------------------------------------
plt.rcParams.update({
    "font.family": "serif",
    "font.serif": ["Nimbus Roman", "Liberation Serif", "Times New Roman", "STIXGeneral", "DejaVu Serif"],
    "mathtext.fontset": "stix",
    "pdf.fonttype": 42,
    "ps.fonttype": 42,
    "axes.linewidth": 0.75,
    "axes.labelsize": 8.5,
    "axes.titlesize": 9.0,
    "xtick.labelsize": 8.0,
    "ytick.labelsize": 8.0,
    "legend.fontsize": 7.8,
    "hatch.linewidth": 0.65,
})

BAR_STYLES = [
    {"fc": "#102A43", "hatch": None,     "ec": "#000000", "lw": 0.75},
    {"fc": "#D95F02", "hatch": "///",    "ec": "#000000", "lw": 0.75},
    {"fc": "#9ECAE1", "hatch": "\\\\\\", "ec": "#000000", "lw": 0.75},
    {"fc": "#F2F2F2", "hatch": "xxx",    "ec": "#000000", "lw": 0.75},
    {"fc": "#756BB1", "hatch": "+++",    "ec": "#000000", "lw": 0.75},
]

LINE_STYLES = [
    {"color": "#0B2545", "ls": "-",               "lw": 1.75, "marker": "o", "mfc": "#0B2545", "mec": "#0B2545", "mew": 0.7, "ms": 4.4},
    {"color": "#C84B00", "ls": "--",              "lw": 1.55, "marker": "s", "mfc": "white",   "mec": "#C84B00", "mew": 1.25,"ms": 4.4},
    {"color": "#00796B", "ls": "-.",              "lw": 1.55, "marker": "^", "mfc": "#00796B", "mec": "#00796B", "mew": 0.7, "ms": 4.6},
    {"color": "#6A1B9A", "ls": ":",               "lw": 1.75, "marker": "D", "mfc": "white",   "mec": "#6A1B9A", "mew": 1.25,"ms": 4.1},
    {"color": "#8C1D40", "ls": (0, (5, 2)),       "lw": 1.50, "marker": "v", "mfc": "#8C1D40", "mec": "#8C1D40", "mew": 0.7, "ms": 4.4},
    {"color": "#B8860B", "ls": (0, (3, 1, 1, 1)), "lw": 1.45, "marker": "o", "mfc": "white",   "mec": "#B8860B", "mew": 1.25,"ms": 4.4},
]

ARROW_KW = dict(arrowstyle="->", lw=0.70, color="#222222")


def load_csv_rows(path):
    with open(path, "r", newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f))


def fcol(rows, col):
    out = []
    for r in rows:
        v = r[col].strip()
        out.append(float("nan") if (v == "" or v.lower() == "nan") else float(v))
    return np.asarray(out, dtype=float)


def style_axes(ax, grid=True):
    if grid:
        ax.grid(True, which="major", linestyle=":", linewidth=0.50, color="#B8BEC6", alpha=0.8)
    ax.set_axisbelow(True)
    ax.tick_params(direction="in", top=True, right=True, length=2.8, width=0.65, labelsize=8.0)
    for sp in ax.spines.values():
        sp.set_linewidth(0.75)
        sp.set_color("#222222")


def put_legend_above(ax, title_str, ncol=1, rows=1, handles=None, labels=None,
                     fontsize=7.8, anchor_y=1.02, extra_pad=0):
    if handles is None:
        handles, labels = ax.get_legend_handles_labels()
    leg = ax.legend(
        handles, labels,
        loc="lower center",
        bbox_to_anchor=(0.5, anchor_y),
        ncol=ncol,
        frameon=True,
        edgecolor="#888888",
        facecolor="white",
        framealpha=1.0,
        fontsize=fontsize,
        handlelength=1.55,
        handletextpad=0.35,
        columnspacing=0.60,
        borderpad=0.25,
        labelspacing=0.22,
    )
    leg.get_frame().set_linewidth(0.6)
    pad_val = 14 + 13 * rows + extra_pad
    ax.set_title(title_str, fontsize=9.0, fontweight="bold", pad=pad_val)
    return leg


def save_ieee_fig(fig, base_name):
    pdf_path = os.path.join(FIG_DIR, f"{base_name}.pdf")
    png_path = os.path.join(FIG_DIR, f"{base_name}.png")
    fig.savefig(pdf_path, format="pdf", bbox_inches="tight", pad_inches=0.025)
    fig.savefig(png_path, format="png", dpi=300, bbox_inches="tight", pad_inches=0.025)
    shutil.copy2(png_path, os.path.join(BRAIN_DIR_PREV, f"{base_name}.png"))
    shutil.copy2(png_path, os.path.join(BRAIN_DIR_CUR, f"{base_name}.png"))
    bw_path = os.path.join(BW_AUDIT_DIR, f"{base_name}_bw.png")
    Image.open(png_path).convert("L").save(bw_path)
    plt.close(fig)
    print(f"Saved: {pdf_path} | {png_path}")


def extract_ns3_series(rows, pred_fn, x_col, metric):
    sub = [r for r in rows if pred_fn(r)]
    sub.sort(key=lambda r: float(r[x_col]))
    x = np.array([float(r[x_col]) for r in sub], dtype=float)
    ym = np.array([float(r["mean_" + metric]) for r in sub], dtype=float)
    ci_col = "ci95_" + metric
    yci = np.array([
        0.0 if (ci_col not in r or r[ci_col].strip() == "" or math.isnan(float(r[ci_col])))
        else float(r[ci_col])
        for r in sub
    ], dtype=float)
    return x, ym, yci


# =============================================================================
# FIG. 3: DUAL-CODEC FEASIBILITY, LATENCY & REAL-TIME SELECTION (7.16 x 2.85)
# =============================================================================
def build_fig3():
    rows_max = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_rs_vs_rq_max_throughput_and_crossovers.csv"))
    rows_lat = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_item4_coalescing_latency.csv"))
    rows_live = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_live_adaptive_trace.csv"))

    fig, axes = plt.subplots(1, 3, figsize=(7.16, 2.85))
    fig.subplots_adjust(wspace=0.40, top=0.66, bottom=0.16, left=0.075, right=0.985)

    # --- Panel (a): Dual-Codec Feasibility ---
    ax = axes[0]
    style_axes(ax)
    L_B = fcol(rows_max, "L_app_B")
    y_rs = fcol(rows_max, "Max_Kbps_RS") / 1e3
    y_rq = fcol(rows_max, "Max_Kbps_RQ") / 1e3
    y_coal = fcol(rows_max, "Max_Kbps_Coal_RS") / 1e3
    y_cpu = np.minimum(y_rq, fcol(rows_max, "R_cross_CPU_kbps") / 1e3)
    y_top = 15.0

    ax.fill_between(L_B, 0.0, y_cpu, facecolor="#DCEEFB", edgecolor="#8CB8D9",
                    hatch="...", linewidth=0.3, label=r"$\mathrm{RS}_{256}$ Zone")
    ax.fill_between(L_B, y_cpu, y_rq, facecolor="#FDE6D2", edgecolor="#C88B5A",
                    hatch="///", linewidth=0.3, label="RaptorQ Zone")
    ax.fill_between(L_B, y_rq, y_top, facecolor="#E5E5E5", edgecolor="none")

    ax.plot(L_B, y_rq, ls="--", color=LINE_STYLES[1]["color"], lw=1.6, label=r"Max $R_{\mathrm{src}}$ (RQ)")
    ax.plot(L_B, y_rs, ls="-", color=LINE_STYLES[0]["color"], lw=1.7, label=r"Max $R_{\mathrm{src}}$ (RS)")
    ax.plot(L_B, y_coal, ls="-.", color=LINE_STYLES[2]["color"], lw=1.55, label=r"Coalesced ($m{\leq}12$)")
    ax.plot(L_B, y_cpu, ls=":", color="#111111", lw=1.65, label="CPU Crossover")

    ax.text(90, 13.7, "Saturated (>100%)", fontsize=7.8, fontweight="bold", color="#222222", ha="left")
    ax.text(1080, 1.8, r"$\mathrm{RS}_{256}$ Wins", fontsize=7.8, fontweight="bold", color=LINE_STYLES[0]["color"], ha="center")
    ax.text(980, 8.6, "RaptorQ Wins", fontsize=7.8, fontweight="bold", color=LINE_STYLES[1]["color"], ha="center")

    ax.set_xlim(1, 1500)
    ax.set_ylim(0, y_top)
    ax.set_xticks([0, 500, 1000, 1500])
    ax.set_xlabel(r"$L_{\mathrm{app}}$ (B)", fontsize=8.5)
    ax.set_ylabel(r"$R_{\mathrm{src}}$ (Mbps)", fontsize=8.5)
    put_legend_above(ax, "(a) Dual-Codec Feasibility", ncol=2, rows=3, fontsize=7.8)

    # --- Panel (b): Systematic Pass-Through Latency ---
    ax = axes[1]
    style_axes(ax)
    tb = fcol(rows_lat, "T_blk_ms")
    s_specs = [
        ("nonsys_p99_ms",  "Non-Sys p99",    LINE_STYLES[4]),
        ("sys_p99_ms",     "Sys. p99",       LINE_STYLES[3]),
        ("nonsys_mean_ms", "Non-Sys Mean",   LINE_STYLES[1]),
        ("sys_mean_ms",    "Sys. Mean",      LINE_STYLES[0]),
        ("sys_p50_ms",     "Sys. p50 (5 ms)",LINE_STYLES[2]),
    ]
    for col, lbl, st in s_specs:
        ax.plot(tb, fcol(rows_lat, col), ls=st["ls"], color=st["color"], lw=st["lw"],
                marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"],
                ms=3.8, label=lbl)

    d_max_ms = float(rows_lat[0]["D_max_ms"])
    ax.axhline(d_max_ms, ls=":", color="#111111", lw=1.35)
    ax.text(30, d_max_ms + 8, rf"$D_{{\max}}={d_max_ms:.0f}$ ms", fontsize=7.8, color="#111111")

    ax.set_xlim(20, 255)
    ax.set_ylim(0, 290)
    ax.set_xticks([50, 150, 250])
    ax.set_xlabel(r"$T_{\mathrm{blk}}$ (ms)", fontsize=8.5)
    ax.set_ylabel("Latency (ms)", fontsize=8.5)
    put_legend_above(ax, "(b) Systematic Pass-Through Latency", ncol=2, rows=3, fontsize=7.8)

    # --- Panel (c): Real-Time FEC Selection ---
    ax = axes[2]
    style_axes(ax)
    ep = fcol(rows_live, "epoch")
    cid = fcol(rows_live, "codec_id")
    c_rs = fcol(rows_live, "cost_fixed_rs")
    c_rq = fcol(rows_live, "cost_fixed_rq")
    c_lv = fcol(rows_live, "cost_live")

    sw_idx = np.where(np.diff(cid) != 0)[0]
    if len(sw_idx) >= 2:
        ep_on = ep[sw_idx[0] + 1]
        ep_off = ep[sw_idx[1] + 1]
        ax.axvspan(ep_on, ep_off, facecolor="#EAEFF5", edgecolor="none", alpha=0.85, zorder=0)
        ax.axvline(ep_on, ls="--", color=LINE_STYLES[3]["color"], lw=1.1)
        ax.axvline(ep_off, ls="--", color=LINE_STYLES[3]["color"], lw=1.1)
        ax.text(0.5 * (ep_on + ep_off), 3.45, "RQ Active", ha="center", va="center",
                fontsize=8.0, color="#111111")

    mk_idx = np.arange(0, len(ep), 15)
    for vals, lbl, st in [
        (c_rs, r"Fixed $\mathrm{RS}_{256}$", LINE_STYLES[1]),
        (c_rq, "Fixed RaptorQ",              LINE_STYLES[2]),
        (c_lv, "Real-Time RS/RQ",            LINE_STYLES[0]),
    ]:
        ax.plot(ep, vals, ls=st["ls"], color=st["color"], lw=st["lw"],
                marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"],
                ms=3.8, markevery=mk_idx, label=lbl)

    ax.set_xlim(1, np.max(ep))
    ax.set_ylim(0, 3.75)
    ax.set_xticks([40, 80, 120])
    ax.set_xlabel(r"Epoch $t$", fontsize=8.5)
    ax.set_ylabel("Composite Cost", fontsize=8.5)
    put_legend_above(ax, "(c) Real-Time FEC Selection", ncol=1, rows=3, fontsize=7.8)

    save_ieee_fig(fig, "fig_j1_3_codec_coalescing_optionb")


# =============================================================================
# FIG. 4: MIMO STANDARDS, STATIC PARETO & PROTOCOL ALTERNATIVES (7.16 x 5.20)
# =============================================================================
def build_fig4():
    rows_mimo = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_item3_wifi_standards_mimo.csv"))
    rows_par = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_tuned_static_pareto.csv"))
    rows_n67 = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_n6_n7_baselines.csv"))

    fig, axes = plt.subplots(2, 2, figsize=(7.16, 5.20))
    fig.subplots_adjust(hspace=1.08, wspace=0.30, top=0.86, bottom=0.09, left=0.09, right=0.985)

    # --- Panel (a): Multi-Standard 802.11a/n/ac/ax ---
    ax = axes[0, 0]
    style_axes(ax)
    stds = ["802.11a", "802.11n_1x1", "802.11n_2x2", "802.11ac_2x2", "802.11ax_2x2", "802.11ax_4x4"]
    std_lbls = ["11a\n1x1", "11n\n1x1", "11n\n2x2", "11ac\n2x2", "11ax\n2x2", "11ax\n4x4"]
    pols = ["Policy_CG_QC", "Oracle_Tuned_Static_x_star", "Airtime_Matched_Static_x_eq", "N4_InAP_M2U"]
    pol_lbls = ["Bx-SDN", r"Oracle Static ($x^*\%$)", "Airtime-Eq Static", "In-AP M2U (0 Mbps)"]
    bw_mat = np.zeros((len(stds), 4))
    for i, s in enumerate(stds):
        for j, p in enumerate(pols):
            rw = [r for r in rows_mimo if r["row_type"] == "standard_comparison" and r["standard"] == s and r["policy"] == p][0]
            bw_mat[i, j] = float(rw["reclaimed_uc_mbps"])

    x = np.arange(len(stds))
    w = 0.20
    offs = [-1.5 * w, -0.5 * w, 0.5 * w, 1.5 * w]
    for j in range(4):
        st = BAR_STYLES[j]
        ax.bar(x + offs[j], bw_mat[:, j], width=w, facecolor=st["fc"],
               edgecolor=st["ec"], linewidth=st["lw"], hatch=st["hatch"], label=pol_lbls[j])
    ax.plot(x + offs[3], np.full_like(x, 4.0, dtype=float), "v", ms=4.0,
            mfc=LINE_STYLES[4]["color"], mec="black", mew=0.6)

    ax.set_xticks(x)
    ax.set_xticklabels(std_lbls)
    ax.set_ylim(0, np.max(bw_mat) * 1.15)
    ax.set_ylabel("Unicast Goodput (Mbps)", fontsize=8.5)
    put_legend_above(ax, "(a) 802.11a/n/ac/ax Reclamation", ncol=2, rows=2, fontsize=7.8, extra_pad=13)

    # --- Panel (b): Static Pareto Frontier ---
    ax = axes[0, 1]
    style_axes(ax)
    sw = [r for r in rows_par if r["row_type"] == "static_sweep" and r["standard"] == "802.11ax_4x4"]
    pol_r = [r for r in rows_par if r["row_type"] == "policy_summary" and r["standard"] == "802.11ax_4x4"]
    r_cg = [r for r in pol_r if r["policy_or_point"] == "Policy_CG_QC"][0]
    r_st = [r for r in pol_r if r["policy_or_point"] == "Oracle_Tuned_Static_x_star"][0]
    r_eq = [r for r in pol_r if r["policy_or_point"] == "Airtime_Matched_Static_x_eq"][0]

    ax.axhspan(1e-5, 1e-3, facecolor="#EAF4EE", edgecolor="none", alpha=0.85, zorder=0)
    ax.semilogy(fcol(sw, "mean_uc_mbps"), np.maximum(1e-5, fcol(sw, "worst_p_fail")),
                ls="-", color=LINE_STYLES[0]["color"], lw=1.6, marker="o", ms=3.0,
                mfc=LINE_STYLES[0]["color"], mec=LINE_STYLES[0]["color"], label="Static FEC Sweep")
    ax.axhline(1e-3, ls=":", color="#111111", lw=1.4, label=r"SLA Target $10^{-3}$")

    ax.plot(float(r_st["mean_uc_mbps"]), float(r_st["worst_p_fail"]), "s", ms=6.0,
            mfc="white", mec=LINE_STYLES[1]["color"], mew=1.4, label="Oracle Static (180.5)", zorder=5)
    ax.plot(float(r_eq["mean_uc_mbps"]), float(r_eq["worst_p_fail"]), "D", ms=5.8,
            mfc="white", mec=LINE_STYLES[3]["color"], mew=1.4, label="Airtime-Eq (57.2% Fail)", zorder=5)
    ax.plot(float(r_cg["mean_uc_mbps"]), float(r_cg["worst_p_fail"]), "p", ms=9.0,
            mfc=LINE_STYLES[2]["color"], mec="black", mew=0.8, label="Bx-SDN (207.1)", zorder=6)

    gain_b = float(r_cg["mean_uc_mbps"]) - float(r_st["mean_uc_mbps"])
    ax.annotate(rf"+{gain_b:.1f} Mbps",
                xy=(float(r_cg["mean_uc_mbps"]), float(r_cg["worst_p_fail"])),
                xytext=(205.0, 9.5e-5), ha="center", fontsize=7.8, color="#111111",
                arrowprops=ARROW_KW)
    ax.text(225.5, 2.3e-5, r"SLA $\leq 10^{-3}$", ha="right", fontsize=7.8, color="#111111")

    ax.set_xlim(172, 227)
    ax.set_ylim(1.5e-5, 2.2)
    ax.set_xlabel("Unicast Goodput (Mbps)", fontsize=8.5)
    ax.set_ylabel(r"Worst $P_{\mathrm{blk}}$ [Log]", fontsize=8.5)
    put_legend_above(ax, "(b) Static Pareto (11ax 4x4)", ncol=2, rows=3, fontsize=7.8)

    # --- Panel (c): Temporal vs Spatial Decomposition ---
    ax = axes[1, 0]
    style_axes(ax)
    p_ax = [r for r in rows_par if r["row_type"] == "policy_summary" and r["standard"] == "802.11ax_4x4"]
    p_n2 = [r for r in rows_par if r["row_type"] == "policy_summary" and r["standard"] == "802.11n_2x2"]

    def get_uc(sub, name):
        return float([r for r in sub if r["policy_or_point"] == name][0]["mean_uc_mbps"])

    lad = np.array([
        [get_uc(p_ax, "Oracle_Tuned_Static_x_star"), get_uc(p_ax, "N2_plus_Smart_Tx"), get_uc(p_ax, "Policy_CG_QC")],
        [get_uc(p_n2, "Oracle_Tuned_Static_x_star"), get_uc(p_n2, "N2_plus_Smart_Tx"), get_uc(p_n2, "Policy_CG_QC")],
    ])
    xc = np.arange(2)
    wc = 0.24
    c_lbls = ["Oracle Static", "Sender-Adaptive FEC", "Bx-SDN"]
    c_styles = [BAR_STYLES[2], BAR_STYLES[1], BAR_STYLES[0]]
    for j in range(3):
        st = c_styles[j]
        ax.bar(xc + (j - 1) * wc, lad[:, j], width=wc, facecolor=st["fc"],
               edgecolor=st["ec"], linewidth=st["lw"], hatch=st["hatch"], label=c_lbls[j])
        for i in range(2):
            ax.text(xc[i] + (j - 1) * wc, lad[i, j] + 4.5, f"{lad[i, j]:.1f}",
                    ha="center", va="bottom", fontsize=7.8, color="#111111")

    ax.set_xticks(xc)
    ax.set_xticklabels(["802.11ax 4x4", "802.11n 2x2"])
    ax.set_ylim(0, 245)
    ax.set_ylabel("Unicast Goodput (Mbps)", fontsize=8.5)
    put_legend_above(ax, "(c) Temporal vs. Spatial Gain", ncol=2, rows=2, fontsize=7.8, extra_pad=13)

    # --- Panel (d): Audience Scaling vs Multicast Alternatives ---
    ax = axes[1, 1]
    style_axes(ax)
    aud = [r for r in rows_n67 if r["row_type"] == "audience_scaling"]
    nue = fcol(aud, "x_param")
    d_specs = [
        ("metric1", "Bx-SDN",             LINE_STYLES[0]),
        ("metric3", "RFC 5740 NORM",      LINE_STYLES[2]),
        ("metric2", "Hybrid Unicast NACK",LINE_STYLES[1]),
        ("metric5", "802.11aa GCR-BA",    LINE_STYLES[3]),
        ("metric6", "In-AP M2U",          LINE_STYLES[4]),
    ]
    for col, lbl, st in d_specs:
        ax.plot(nue, fcol(aud, col), ls=st["ls"], color=st["color"], lw=st["lw"],
                marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"],
                ms=4.0, label=lbl)

    m1 = fcol(aud, "metric1")
    m2 = fcol(aud, "metric2")
    diff = m1 - m2
    ic_arr = np.where(diff >= 0)[0]
    if len(ic_arr) > 0 and ic_arr[0] > 0:
        ic = ic_arr[0]
        frac = -diff[ic - 1] / (diff[ic] - diff[ic - 1])
        n_cr = nue[ic - 1] + frac * (nue[ic] - nue[ic - 1])
        y_cr = m1[ic - 1] + frac * (m1[ic] - m1[ic - 1])
        ax.plot(n_cr, y_cr, "p", ms=8.5, mfc="#E69F00", mec="black", mew=0.8, zorder=6)
        ax.annotate(rf"Bx-SDN > Hybrid NACK ($U\approx {n_cr:.1f}$)",
                    xy=(n_cr, y_cr), xytext=(n_cr + 12, y_cr + 52),
                    fontsize=7.8, color="#111111", arrowprops=ARROW_KW)

    ax.set_xlim(0, 124)
    ax.set_ylim(-10, 360)
    ax.set_xlabel(r"Audience $N_{\mathrm{UE}}$ (11ax 4x4)", fontsize=8.5)
    ax.set_ylabel("Free Unicast (Mbps)", fontsize=8.5)
    put_legend_above(ax, "(d) Audience Scaling vs. Multicast Alternatives", ncol=2, rows=3, fontsize=7.8)

    save_ieee_fig(fig, "fig_j1_4_mimo_pareto_protocol_families")


# =============================================================================
# FIG. 5: 6 REFERENCE TOPOLOGIES, 1,000-GRAPH MC & CONTROLLER (7.16 x 2.90 in)
# =============================================================================
def build_fig5():
    rows_ref = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_reference_topologies_metrics.csv"))
    rows_mc = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_monte_carlo_1000_topologies_summary.csv"))
    rows_ctrl = load_csv_rows(os.path.join(V3_CSV_DIR, "v3_controller_scalability.csv"))

    fig, axes = plt.subplots(1, 3, figsize=(7.16, 2.90))
    fig.subplots_adjust(wspace=0.40, top=0.58, bottom=0.19, left=0.075, right=0.985)

    # --- Panel (a): 6 IEEE / Topology-Zoo Wired Loads ---
    ax = axes[0]
    style_axes(ax)
    order_names = ["TIA942_3Tier_Campus", "Clos_k4_LeafSpine", "COST239_Europe",
                   "GEANT_Europe", "NSFNET_T3", "Abilene_Internet2"]
    short_names = ["TIA", "Clos", "COST", "GÉA", "NSF", "Abi"]
    nR = len(order_names)
    bw_mat = np.zeros((nR, 5))
    sav_vec = np.zeros(nR)
    for ir, nm in enumerate(order_names):
        rw = [r for r in rows_ref if r["name"] == nm][0]
        bw_mat[ir, :] = [float(rw["bw_mode1_mbps"]), float(rw["bw_mode0_mbps"]),
                         float(rw["bw_n2plus_mbps"]), float(rw["bw_edge_mbps"]), float(rw["bw_n5b_mbps"])]
        sav_vec[ir] = float(rw["pruning_sav_pct"])

    x = np.arange(nR)
    w = 0.165
    offs = (np.arange(5) - 2.0) * w
    lbls_a = ["Bx-SDN (Cooperative)", "Bx-SDN (VNF)", "Sender-Adaptive", "Edge-Only Drop", "Per-AP VLAN"]
    for j in range(5):
        st = BAR_STYLES[j]
        ax.bar(x + offs[j], bw_mat[:, j], width=w, facecolor=st["fc"],
               edgecolor=st["ec"], linewidth=st["lw"], hatch=st["hatch"], label=lbls_a[j])

    for ir in range(nR):
        ax.text(x[ir] + offs[0], bw_mat[ir, 0] + 10, f"-{sav_vec[ir]:.0f}%",
                ha="center", va="bottom", fontsize=7.8, rotation=90, color="#111111")

    ax.set_xticks(x)
    ax.set_xticklabels(short_names, rotation=22)
    ax.set_ylim(0, 460)
    ax.set_ylabel("Wired Load (Mbps)", fontsize=8.5)
    put_legend_above(ax, "(a) 6 Reference Graphs", ncol=1, rows=5, fontsize=7.8, extra_pad=2)

    # --- Panel (b): 1,000-Graph MC Core Pruning Savings ---
    ax = axes[1]
    style_axes(ax)
    fam_keys = ["Waxman_Campus", "Waxman_Metro", "Barabasi_Albert", "Perturbed_Hier_Campus"]
    fam_lbls = ["Wax.\nCamp.", "Wax.\nMetro", "BA", "Pert.\nHier."]
    xf = np.arange(len(fam_keys))
    for jf, fk in enumerate(fam_keys):
        rw = [r for r in rows_mc if r["family"] == fk][0]
        med, iqr = float(rw["sav_median_pct"]), float(rw["sav_iqr_pct"])
        mn, p95, mx = float(rw["sav_mean_pct"]), float(rw["sav_p95_pct"]), float(rw["sav_max_pct"])
        q_lo, q_hi = med - 0.5 * iqr, med + 0.5 * iqr
        ax.plot([jf, jf], [q_hi, mx], "-", color="#111111", lw=1.1, zorder=2)
        rect = Polygon([[jf - 0.22, q_lo], [jf + 0.22, q_lo], [jf + 0.22, q_hi], [jf - 0.22, q_hi]],
                       closed=True, facecolor=BAR_STYLES[2]["fc"], edgecolor="black",
                       linewidth=1.0, hatch=BAR_STYLES[2]["hatch"], alpha=0.85, zorder=3,
                       label="IQR" if jf == 0 else None)
        ax.add_patch(rect)
        ax.plot([jf - 0.22, jf + 0.22], [med, med], "-", color="#000000", lw=1.7, zorder=4)
        ax.plot(jf, mn, "o", ms=4.8, mfc=LINE_STYLES[0]["color"], mec="black", mew=0.7, zorder=5,
                label="Mean" if jf == 0 else None)
        ax.plot(jf, p95, "^", ms=4.8, mfc="white", mec=LINE_STYLES[1]["color"], mew=1.25, zorder=5,
                label="p95" if jf == 0 else None)
        ax.plot(jf, mx, "s", ms=4.4, mfc=LINE_STYLES[2]["color"], mec="black", mew=0.7, zorder=5,
                label="Max" if jf == 0 else None)

    r_all = [r for r in rows_mc if r["family"] == "ALL_1000_MC"][0]
    ax.axhline(float(r_all["sav_mean_pct"]), ls="--", color=LINE_STYLES[0]["color"], lw=1.1)

    ax.set_xticks(xf)
    ax.set_xticklabels(fam_lbls)
    ax.set_xlim(-0.55, 3.55)
    ax.set_ylim(23.5, 31.2)
    ax.set_ylabel("Core Saved (%)", fontsize=8.5)
    put_legend_above(ax, "(b) 1,000-Graph MC", ncol=2, rows=2, fontsize=7.8, extra_pad=41)

    # --- Panel (c): Timed O(1)-UE Controller Compute ---
    ax = axes[2]
    style_axes(ax)
    r_ap = [r for r in rows_ctrl if r["row_type"] == "ap_scaling"]
    r_ue = [r for r in rows_ctrl if r["row_type"] == "ue_scaling"]
    ix = np.arange(1, len(r_ap) + 1)

    c_specs = [
        (fcol(r_ap, "time_all_ms"), "AP: All-UE",       LINE_STYLES[1]),
        (fcol(r_ap, "time_k30_ms"), "AP: K=30",         LINE_STYLES[0]),
        (fcol(r_ue, "time_all_ms"), "UE: All (A=64)",   LINE_STYLES[3]),
        (fcol(r_ue, "time_k30_ms"), r"UE: K=30 [$O(1)$]", LINE_STYLES[2]),
    ]
    for vals, lbl, st in c_specs:
        ax.semilogy(ix, vals, ls=st["ls"], color=st["color"], lw=st["lw"],
                    marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"],
                    ms=3.8, label=lbl)

    budget_ms = float(r_ap[0]["aux_k30"]) if float(r_ap[0]["aux_k30"]) > 0 else 500.0
    ax.axhline(budget_ms, ls=":", color=LINE_STYLES[4]["color"], lw=1.4, label="Budget (500 ms)")

    xt_lbls = [f"{int(float(r_ap[k]['scale_x']))}\n{float(r_ue[k]['scale_x'])/1e3:.1f}" for k in range(len(ix))]
    ax.set_xticks(ix)
    ax.set_xticklabels(xt_lbls)
    ax.set_xlim(0.7, len(ix) + 0.3)
    ax.set_ylim(0.18, 2500)
    ax.set_xlabel(r"APs $A$ / UEs $U$ ($\times 10^3$)", fontsize=8.5)
    ax.set_ylabel("Compute (ms) [Log]", fontsize=8.5)
    put_legend_above(ax, "(c) Controller Scale", ncol=1, rows=5, fontsize=7.8, extra_pad=2)

    save_ieee_fig(fig, "fig_j1_5_topologies_mc_controller_scale")


# =============================================================================
# FIG. 6 (2b): 2-ROW LAYOUT WITH ZOOMED ORTHO 3D BUILDING (7.16 x 5.15 in)
# =============================================================================
def build_fig6_topologies_and_3d():
    rows_ue = load_csv_rows(os.path.join(FIG_DIR, "ref_fig6_3d_ues.csv"))
    rows_gm = load_csv_rows(os.path.join(FIG_DIR, "ref_fig6_gm_traj.csv"))

    fig = plt.figure(figsize=(7.16, 5.15))
    gs = fig.add_gridspec(2, 2, width_ratios=[0.82, 1.38], height_ratios=[1.18, 0.92],
                          hspace=0.50, wspace=0.14, top=0.88, bottom=0.08, left=0.055, right=0.92)

    # --- Top-Left gs[0,0]: TIA-942 7-Switch Campus Test Topology ---
    ax_a = fig.add_subplot(gs[0, 0])
    ax_a.set_xlim(-0.5, 10.9)
    ax_a.set_ylim(0.7, 9.9)
    ax_a.axis("off")

    p_tx = (2.1, 8.95)
    p_ctrl = (7.6, 8.95)
    p_sw = [
        (5.0, 7.15), (2.5, 5.30), (7.5, 5.30),
        (1.1, 3.40), (3.6, 3.40), (6.4, 3.40), (8.9, 3.40),
    ]
    p_ap = [(1.1, 1.75), (3.6, 1.75), (6.4, 1.75), (8.9, 1.75)]

    st_k7 = {"color": "#0B2545", "ls": "-",  "lw": 2.5}
    st_k4 = {"color": "#2B6CB0", "ls": "--", "lw": 1.85}
    st_k2 = {"color": "#00796B", "ls": "-.", "lw": 1.65}
    st_k1 = {"color": "#C84B00", "ls": ":",  "lw": 1.55}

    for u, v in [(1, 2), (3, 4), (5, 6)]:
        ax_a.plot([p_sw[u][0], p_sw[v][0]], [p_sw[u][1], p_sw[v][1]], ls="--", color="#888888", lw=0.9, zorder=1)
    ax_a.plot([p_ctrl[0], p_sw[0][0]], [p_ctrl[1], p_sw[0][1]], ls="-.", color="#6A1B9A", lw=1.3, zorder=1)

    for q1, q2, st in [
        (p_tx, p_sw[0], st_k7), (p_sw[0], p_sw[1], st_k7), (p_sw[0], p_sw[2], st_k2),
        (p_sw[1], p_sw[3], st_k7), (p_sw[1], p_sw[4], st_k4),
        (p_sw[2], p_sw[5], st_k2), (p_sw[2], p_sw[6], st_k1),
        (p_sw[3], p_ap[0], st_k7), (p_sw[4], p_ap[1], st_k4),
        (p_sw[5], p_ap[2], st_k2), (p_sw[6], p_ap[3], st_k1),
    ]:
        ax_a.plot([q1[0], q2[0]], [q1[1], q2[1]], ls=st["ls"], color=st["color"], lw=st["lw"], zorder=2)

    ax_a.add_patch(FancyBboxPatch((p_tx[0] - 1.9, p_tx[1] - 0.56), 3.8, 1.12,
                                  boxstyle="round,pad=0,rounding_size=0.22",
                                  fc="#FFF6EE", ec="#C84B00", lw=1.05, ls="--", zorder=3))
    ax_a.text(p_tx[0], p_tx[1], "Tx / VNF", ha="center", va="center", fontsize=7.8, fontweight="bold", color="#C84B00", zorder=4)

    ax_a.add_patch(FancyBboxPatch((p_ctrl[0] - 3.1, p_ctrl[1] - 0.65), 6.2, 1.30,
                                  boxstyle="round,pad=0,rounding_size=0.22",
                                  fc="#FAF3F8", ec="#6A1B9A", lw=1.05, zorder=3))
    ax_a.text(p_ctrl[0], p_ctrl[1], "Bx-SDN Controller\n(10.1.0.254)", ha="center", va="center", fontsize=7.6, fontweight="bold", color="#6A1B9A", zorder=4)

    for idx_sw, (sx, sy) in enumerate(p_sw):
        fc_sw = "#EEF5FB" if idx_sw <= 2 else "#F5F6F8"
        ec_sw = "#0B2545" if idx_sw <= 2 else "#222222"
        ax_a.add_patch(FancyBboxPatch((sx - 0.95, sy - 0.44), 1.90, 0.88,
                                      boxstyle="round,pad=0,rounding_size=0.18",
                                      fc=fc_sw, ec=ec_sw, lw=1.0, zorder=3))
        ax_a.text(sx, sy, f"Sw{idx_sw+1}", ha="center", va="center", fontsize=7.8, fontweight="bold", color="#111111", zorder=4)

    ax_a.text(p_sw[0][0] + 1.15, p_sw[0][1] + 0.05, r"$k_{\max}{=}7$", fontsize=7.8, fontweight="bold", color="#0B2545")
    ax_a.text(p_sw[1][0] - 1.15, p_sw[1][1] + 0.08, r"$k_{\max}{=}7$", fontsize=7.8, fontweight="bold", color="#0B2545", ha="right")
    ax_a.text(p_sw[2][0] + 1.15, p_sw[2][1] + 0.08, r"$k_{\max}{=}2$", fontsize=7.8, fontweight="bold", color="#00796B")

    ax_a.text(1.50, 4.45, "k=7", fontsize=7.8, fontweight="bold", color=st_k7["color"], ha="right")
    ax_a.text(3.38, 4.45, "k=4", fontsize=7.8, fontweight="bold", color=st_k4["color"], ha="left")
    ax_a.text(6.62, 4.45, "k=2", fontsize=7.8, fontweight="bold", color=st_k2["color"], ha="right")
    ax_a.text(8.50, 4.45, "k=1", fontsize=7.8, fontweight="bold", color=st_k1["color"], ha="left")

    for ja, (ax_p, ay_p) in enumerate(p_ap):
        ax_a.plot(ax_p, ay_p, "D", ms=6.5, mfc="#6A1B9A", mec="black", mew=0.8, zorder=4)
        ax_a.text(ax_p, ay_p - 0.45, f"AP{ja+1}", ha="center", va="top", fontsize=7.8, fontweight="bold", color="#111111")

    leg_a = [
        Line2D([0], [0], color=st_k7["color"], ls=st_k7["ls"], lw=2.2, label="k=7"),
        Line2D([0], [0], color=st_k4["color"], ls=st_k4["ls"], lw=1.8, label="k=4"),
        Line2D([0], [0], color=st_k2["color"], ls=st_k2["ls"], lw=1.6, label="k=2"),
        Line2D([0], [0], color=st_k1["color"], ls=st_k1["ls"], lw=1.5, label="k=1"),
        Line2D([0], [0], color="#888888", ls="--", lw=1.0, label="Pruned"),
    ]
    put_legend_above(ax_a, "(a) TIA-942 7-Switch Graph", ncol=3, rows=2,
                     handles=leg_a, labels=[h.get_label() for h in leg_a], fontsize=7.8)

    # --- Top-Right gs[0,1]: HUGE ZOOMED ORTHO 3D Enterprise Wing ---
    ax_b = fig.add_subplot(gs[0, 1], projection="3d")
    ax_b.set_facecolor("white")
    ax_b.set_proj_type("ortho")

    f1_poly = Poly3DCollection([[(0, 0, 0), (70, 0, 0), (70, 30, 0), (0, 30, 0)]],
                               facecolors="#DCEEFB", edgecolors="#46688A", linewidths=0.95, alpha=0.28)
    f2_poly = Poly3DCollection([[(0, 0, 3.5), (70, 0, 3.5), (70, 30, 3.5), (0, 30, 3.5)]],
                               facecolors="#FDE6D2", edgecolors="#9A6700", linewidths=0.95, alpha=0.25)
    ax_b.add_collection3d(f1_poly)
    ax_b.add_collection3d(f2_poly)

    ax_b.plot([0, 70, 70, 0, 0], [0, 0, 30, 30, 0], [7, 7, 7, 7, 7], ls=":", color="#777777", lw=0.85)
    for cx, cy in [(0, 0), (70, 0), (70, 30), (0, 30)]:
        ax_b.plot([cx, cx], [cy, cy], [0, 7], ls=":", color="#888888", lw=0.75)

    ux, uy, uz = fcol(rows_ue, "x_m"), fcol(rows_ue, "y_m"), fcol(rows_ue, "z_m")
    ulos = fcol(rows_ue, "is_los") > 0.5
    uloss = 100.0 * fcol(rows_ue, "l_ue")
    ufloor = fcol(rows_ue, "floor_idx")

    ax_b.scatter(ux[ulos], uy[ulos], uz[ulos], c="#0B2545", marker="o", s=24,
                 edgecolors="black", linewidths=0.40, alpha=0.92, label="LOS (m=3)")
    ax_b.scatter(ux[~ulos], uy[~ulos], uz[~ulos], c="white", marker="^", s=28,
                 edgecolors="#C84B00", linewidths=1.15, alpha=0.96, label="NLOS (m=1)")

    for tid in [1, 2]:
        tr = [r for r in rows_gm if int(float(r["traj_id"])) == tid]
        gx, gy, gz = fcol(tr, "x_m"), fcol(tr, "y_m"), fcol(tr, "z_m")
        ax_b.plot(gx, gy, gz, "-", color="#00796B", lw=2.0, label="3D-GM" if tid == 1 else None)

    ap_3d = [(17.5, 15.0, 3.0, 1), (52.5, 15.0, 3.0, 1), (17.5, 15.0, 6.5, 2), (52.5, 15.0, 6.5, 2)]
    ax_b.scatter([a[0] for a in ap_3d], [a[1] for a in ap_3d], [a[2] for a in ap_3d],
                 c="#6A1B9A", marker="D", s=52, edgecolors="black", linewidths=0.80,
                 label="AP1–4", zorder=10)
    # Floor 1 APs: offset labels toward front-left / front-right edge with thin purple leaders
    f1_label_pos = [(10.0, 2.0, 2.55), (59.5, 2.0, 2.55)]
    for idx_a in range(2):
        axp, ayp, azp, afl = ap_3d[idx_a]
        lx, ly, lz = f1_label_pos[idx_a]
        ax_b.plot([axp, lx], [ayp, ly], [azp, lz], "-", color="#6A1B9A", lw=0.95, zorder=15)
        ax_b.text(lx, ly, lz - 0.15, f"AP{idx_a+1} (F{afl})",
                  ha="center", va="top", fontsize=8.0, fontweight="bold", color="#6A1B9A",
                  bbox=dict(boxstyle="square,pad=0.08", fc="white", ec="none", alpha=0.86), zorder=20)
    # Floor 2 APs: thin vertical stems [6.5 -> 7.65] and labels cleanly above roof at z=7.75
    for idx_a in (2, 3):
        axp, ayp, azp, afl = ap_3d[idx_a]
        ax_b.plot([axp, axp], [ayp, ayp], [azp, 7.65], "-", color="#6A1B9A", lw=0.95, zorder=15)
        ax_b.text(axp, ayp, 7.75, f"AP{idx_a+1} (F{afl})",
                  ha="center", va="bottom", fontsize=8.0, fontweight="bold", color="#6A1B9A",
                  bbox=dict(boxstyle="square,pad=0.08", fc="white", ec="none", alpha=0.86), zorder=20)

    ax_b.scatter([3.0, 66.0], [26.5, 3.5], [2.0, 2.0], c="#8C1D40", marker="*", s=78,
                 edgecolors="black", linewidths=0.60, label="OBSS", zorder=10)

    ax_b.set_box_aspect((2.20, 1.18, 1.04), zoom=1.52)
    ax_b.view_init(elev=23, azim=-54)
    ax_b.set_xlim(0, 70)
    ax_b.set_ylim(0, 30)
    ax_b.set_zlim(0, 7.8)
    ax_b.set_xticks([0, 20, 40, 60])
    ax_b.set_yticks([0, 15, 30])
    ax_b.set_zticks([0, 3.5, 7.0])
    ax_b.set_xlabel("X (m)", fontsize=8.0, labelpad=-3)
    ax_b.set_ylabel("Y (m)", fontsize=8.0, labelpad=-3)
    ax_b.set_zlabel("Z (m)", fontsize=8.0, labelpad=-2)
    ax_b.tick_params(labelsize=7.8, pad=-1)
    put_legend_above(ax_b, "(b) 3D 2-Floor Wing (70x30x7 m)", ncol=3, rows=2, fontsize=7.8)

    # --- Bottom Full-Width gs[1,:]: Dual-Floor Spatial Loss Map ---
    ax_c = fig.add_subplot(gs[1, :])
    style_axes(ax_c)
    for cx_ap in (17.5, 52.5):
        ax_c.add_patch(Circle((cx_ap, 15.0), 18.0, facecolor="#F0F5FA", edgecolor="#2B6CB0",
                              linestyle="--", linewidth=0.95, alpha=0.45, zorder=1))

    ax_c.axvline(35.0, ls="--", color="#111111", lw=1.35, zorder=2)

    f1_m = ufloor == 1
    f2_m = ufloor == 2
    cmap_loss = plt.get_cmap("YlOrBr")
    sc1 = ax_c.scatter(ux[f1_m], uy[f1_m], c=uloss[f1_m], cmap=cmap_loss, vmin=0, vmax=32,
                       marker="o", s=38, edgecolors="black", linewidths=0.55, zorder=4, label="Floor 1 UEs")
    ax_c.scatter(ux[f2_m], uy[f2_m], c=uloss[f2_m], cmap=cmap_loss, vmin=0, vmax=32,
                 marker="s", s=36, edgecolors="black", linewidths=0.55, zorder=4, label="Floor 2 UEs")

    cb = fig.colorbar(sc1, ax=ax_c, fraction=0.025, pad=0.018)
    cb.set_label(r"Pre-FEC Loss $l_u$ (%)", fontsize=8.5)
    cb.ax.tick_params(labelsize=8.0)

    x_rm = np.linspace(3.0, 67.0, 65)
    y_rm = 11.2 + 1.1 * np.sin((x_rm - 3.0) / 64.0 * 2.0 * np.pi)
    ax_c.plot(x_rm, y_rm, "-", color="#00796B", lw=2.1, zorder=5, label=r"Roam 3$\rightarrow$67 m")
    ax_c.plot(x_rm[0], y_rm[0], "o", ms=5.5, mfc="#00796B", mec="black", mew=0.8, zorder=6)
    ax_c.plot(x_rm[-1], y_rm[-1], ">", ms=6.0, mfc="#00796B", mec="black", mew=0.8, zorder=6)
    ax_c.plot(35.0, 11.2, "*", ms=10.5, mfc="#E69F00", mec="black", mew=0.7, zorder=7)

    ax_c.plot([17.5, 52.5], [15.0, 15.0], "D", ms=7.5, mfc="#6A1B9A", mec="black", mew=0.8, zorder=6, label="AP1/3 & AP2/4")
    ax_c.text(17.5, 16.9, "AP1 / AP3", ha="center", fontsize=8.0, fontweight="bold", color="#6A1B9A",
              bbox=dict(boxstyle="square,pad=0.08", fc="white", ec="none", alpha=0.82), zorder=8)
    ax_c.text(52.5, 16.9, "AP2 / AP4", ha="center", fontsize=8.0, fontweight="bold", color="#6A1B9A",
              bbox=dict(boxstyle="square,pad=0.08", fc="white", ec="none", alpha=0.82), zorder=8)
    ax_c.plot(3.0, 26.5, "*", ms=9.5, mfc="#8C1D40", mec="black", mew=0.6, zorder=6, label="OBSS")

    ax_c.text(36.2, 30.2, "x = 35 m Handover", ha="left", va="bottom", fontsize=7.8, fontweight="bold", color="#111111",
              bbox=dict(boxstyle="square,pad=0.12", fc="white", ec="none", alpha=0.90), zorder=8)
    ax_c.annotate(r"Seamless AP1$\rightarrow$AP2 Handover",
                  xy=(35.0, 11.2), xytext=(48.5, 4.2), ha="center", va="center",
                  fontsize=7.8, fontweight="bold", color="#00796B",
                  bbox=dict(boxstyle="square,pad=0.12", fc="white", ec="none", alpha=0.90),
                  arrowprops=ARROW_KW, zorder=8)

    ax_c.set_xlim(-1, 71)
    ax_c.set_ylim(-1, 33.6)
    ax_c.set_xlabel("Building X (m)", fontsize=8.5)
    ax_c.set_ylabel("Building Y (m)", fontsize=8.5)
    put_legend_above(ax_c, r"(c) Dual-Floor Spatial Pre-FEC Loss Map & AP1$\rightarrow$AP2 Roaming",
                     ncol=5, rows=1, fontsize=7.8)

    save_ieee_fig(fig, "fig_j1_2b_topologies_and_3d_enterprise_layout")


# =============================================================================
# FIG. 7 (6 in script): ANALYTICAL VS NS-3, PACING, PACKING & FEC SELECTION
# =============================================================================
def build_fig6_ns3():
    rows_an = load_csv_rows(os.path.join(FIG_DIR, "ref_fig7a_analytic_ctmc.csv"))
    t1a = load_csv_rows(os.path.join(NS3_V2_DIR, "exp_v2_1a_obss_vs_ctmc.csv"))
    t1b = load_csv_rows(os.path.join(NS3_V2_DIR, "exp_v2_1b_pacing_wmm_mcs.csv"))
    t3a = load_csv_rows(os.path.join(NS3_V3_DIR, "exp_v3_a_optionb_coalescing_passthrough.csv"))

    fig, axes = plt.subplots(2, 2, figsize=(7.16, 5.20))
    fig.subplots_adjust(hspace=1.08, wspace=0.44, top=0.86, bottom=0.09, left=0.085, right=0.915)

    # --- Panel (a): Analytical Model vs. NS-3 Validation ---
    ax = axes[0, 0]
    style_axes(ax)
    d_an = fcol(rows_an, "d_int")
    bw1, bw0 = fcol(rows_an, "bw_an_cca1_mbps"), fcol(rows_an, "bw_an_cca0_mbps")
    ctmc = [r for r in t1a if r["rf_mode"] == "ctmc"]
    d_c1, y_c1, ci_c1 = extract_ns3_series(ctmc, lambda r: r["scheme"] == "CG_QC" and int(float(r["cca_mode"])) == 1, "d_int", "unicastGoodputMbps")
    d_c0, y_c0, ci_c0 = extract_ns3_series(ctmc, lambda r: r["scheme"] == "CG_QC" and int(float(r["cca_mode"])) == 0, "d_int", "unicastGoodputMbps")
    d_n1, y_n1, ci_n1 = extract_ns3_series(ctmc, lambda r: r["scheme"] == "NonSDN_N1_Static40" and int(float(r["cca_mode"])) == 1, "d_int", "unicastGoodputMbps")
    d_n0, y_n0, ci_n0 = extract_ns3_series(ctmc, lambda r: r["scheme"] == "NonSDN_N1_Static40" and int(float(r["cca_mode"])) == 0, "d_int", "unicastGoodputMbps")

    ax.plot(100 * d_an, bw1, "-", color=LINE_STYLES[0]["color"], lw=1.7, label="Analytical (CCA=1)")
    ax.plot(100 * d_an, bw0, "--", color=LINE_STYLES[2]["color"], lw=1.6, label="Analytical (CCA=0)")
    ax.errorbar(100 * d_c1, y_c1, yerr=ci_c1, fmt="o", color=LINE_STYLES[0]["color"], mfc=LINE_STYLES[0]["color"], mec="black", mew=0.6, ms=4.5, lw=1.1, capsize=2.0, label="NS-3 Bx-SDN (CCA=1)")
    ax.errorbar(100 * d_c0, y_c0, yerr=ci_c0, fmt="s", color=LINE_STYLES[2]["color"], mfc="white", mec=LINE_STYLES[2]["color"], mew=1.25, ms=4.5, lw=1.1, capsize=2.0, label="NS-3 Bx-SDN (CCA=0)")
    ax.errorbar(100 * d_n1, y_n1, yerr=ci_n1, fmt="^:", color=LINE_STYLES[1]["color"], mfc=LINE_STYLES[1]["color"], mec="black", mew=0.6, ms=4.5, lw=1.1, capsize=2.0, label="Static 40% (CCA=1)")
    ax.errorbar(100 * d_n0, y_n0, yerr=ci_n0, fmt="D:", color=LINE_STYLES[3]["color"], mfc="white", mec=LINE_STYLES[3]["color"], mew=1.25, ms=4.2, lw=1.1, capsize=2.0, label="Static 40% (CCA=0)")

    rmse = float(np.sqrt(np.mean((np.interp(d_c1, d_an, bw1) - y_c1) ** 2)))
    ax.text(58, 44.5, rf"RMSE = {rmse:.2f} Mbps", ha="right", va="top", fontsize=7.8, fontweight="bold", color="#111111")

    ax.set_xlim(-2, 62)
    ax.set_ylim(0, 48)
    ax.set_xlabel(r"CTMC Duty Cycle $d_{\mathrm{int}}$ (%)", fontsize=8.5)
    ax.set_ylabel("Unicast Goodput (Mbps)", fontsize=8.5)
    put_legend_above(ax, "(a) Analytical Model vs. NS-3 Validation", ncol=2, rows=3, fontsize=7.8)

    # --- Panel (b): Causal Pacing & WMM AC-VI ---
    ax = axes[0, 1]
    style_axes(ax)
    cfg_1b = ["Pacing_Causal_WMM_VI", "Pacing_FrontLoaded_WMM_VI", "Pacing_Causal_WMM_BE"]
    lbl_1b = ["Causal\nAC-VI", "Front-Load\nAC-VI", "Causal\nAC-BE"]
    adu_1b = np.array([float([r for r in t1b if r["config_name"] == c][0]["mean_multicastMeanAduDelayMs"]) for c in cfg_1b])
    pf_1b = np.array([100.0 * float([r for r in t1b if r["config_name"] == c][0]["mean_protectedCohortPostFecFail"]) for c in cfg_1b])

    xb = np.arange(3)
    b1 = ax.bar(xb - 0.18, adu_1b, width=0.34, facecolor=BAR_STYLES[0]["fc"], edgecolor="black", lw=0.8, label="ADU Delay (ms)")
    for i in range(3):
        ax.text(xb[i] - 0.18, adu_1b[i] + 20, f"{adu_1b[i]:.1f}", ha="center", va="bottom", fontsize=7.8, color=BAR_STYLES[0]["fc"])
    ax.set_ylim(0, 960)
    ax.set_ylabel("Mean ADU Delay (ms)", color=BAR_STYLES[0]["fc"], fontsize=8.5)
    ax.tick_params(axis="y", colors=BAR_STYLES[0]["fc"])

    ax2 = ax.twinx()
    b2 = ax2.bar(xb + 0.18, pf_1b, width=0.34, facecolor=BAR_STYLES[1]["fc"], edgecolor="black", lw=0.8, hatch=BAR_STYLES[1]["hatch"], label="Post-FEC Fail (%)")
    for i in range(3):
        ax2.text(xb[i] + 0.18, pf_1b[i] + 0.10, f"{pf_1b[i]:.2f}%", ha="center", va="bottom", fontsize=7.8, color=BAR_STYLES[1]["fc"])
    ax2.set_ylim(0, 4.4)
    ax2.set_ylabel("Post-FEC Fail (%)", color=BAR_STYLES[1]["fc"], fontsize=8.5)
    ax2.tick_params(axis="y", colors=BAR_STYLES[1]["fc"], direction="in", labelsize=8.0)

    ax.set_xticks(xb)
    ax.set_xticklabels(lbl_1b)
    ax.set_xlim(-0.55, 2.55)
    put_legend_above(ax, "(b) Causal Pacing & WMM AC-VI", ncol=2, rows=1,
                     handles=[b1, b2], labels=["ADU Delay (ms)", "Fail (%)"], fontsize=7.8, extra_pad=26)

    # --- Panel (c): Symbol Packing & Pass-Through p50 ---
    ax = axes[1, 0]
    style_axes(ax)
    v_sch = ["VBR1_MaxPad", "VBR3_m1", "VBR3_m2", "VBR3_m4"]
    v_lbl = ["Max-Pad", "Chunk\n(m=1)", "Packed\n(m=2)", "Packed\n(m=4)"]
    t_vbr = [r for r in t3a if r["group"] == "vbr3_coalescing"]
    v_uc = np.array([float([r for r in t_vbr if r["scheme"] == s][0]["mean_unicastGoodputMbps"]) for s in v_sch])
    v_ci = np.array([float([r for r in t_vbr if r["scheme"] == s][0]["ci95_unicastGoodputMbps"]) for s in v_sch])
    v_in = np.array([float([r for r in t_vbr if r["scheme"] == s][0]["mean_totalWiredIngressMbps"]) for s in v_sch])
    v_p50 = np.array([float([r for r in t_vbr if r["scheme"] == s][0]["mean_multicastP50AduDelayMs"]) for s in v_sch])

    xv = np.arange(4)
    b_uc = ax.bar(xv, v_uc, width=0.52, facecolor=BAR_STYLES[0]["fc"], edgecolor="black", lw=0.8, label="Unicast (Mbps)")
    ax.errorbar(xv, v_uc, yerr=v_ci, fmt="none", ecolor="black", elinewidth=1.0, capsize=2.5, zorder=5)
    for i in range(4):
        ax.text(xv[i], v_uc[i] + v_ci[i] + 0.8, f"{v_uc[i]:.1f}", ha="center", va="bottom", fontsize=7.8, color=BAR_STYLES[0]["fc"])
    ax.set_ylim(0, 35.0)
    ax.set_ylabel("Unicast Goodput (Mbps)", color=BAR_STYLES[0]["fc"], fontsize=8.5)
    ax.tick_params(axis="y", colors=BAR_STYLES[0]["fc"])

    ax2 = ax.twinx()
    p_in, = ax2.plot(xv, v_in, ls="--", color=LINE_STYLES[1]["color"], lw=1.6, marker="s", mfc="white", mec=LINE_STYLES[1]["color"], mew=1.25, ms=4.5, label="Ingress (Mbps)")
    p_50, = ax2.plot(xv, v_p50, ls="-.", color=LINE_STYLES[2]["color"], lw=1.6, marker="^", mfc=LINE_STYLES[2]["color"], mec="black", mew=0.6, ms=4.5, label="p50 (ms)")
    ax2.set_ylim(0, 5.8)
    ax2.set_ylabel("Ingress / p50 (ms)", color=LINE_STYLES[1]["color"], fontsize=8.5)
    ax2.tick_params(axis="y", colors=LINE_STYLES[1]["color"], direction="in", labelsize=8.0)

    ax.set_xticks(xv)
    ax.set_xticklabels(v_lbl)
    ax.set_xlim(-0.55, 3.55)
    put_legend_above(ax, "(c) Symbol Packing & Pass-Through p50", ncol=2, rows=2,
                     handles=[b_uc, p_in, p_50], labels=["Unicast (Mbps)", "Ingress (Mbps)", "p50 (ms)"], fontsize=7.8)

    # --- Panel (d): Real-Time FEC Selection ---
    ax = axes[1, 1]
    style_axes(ax)
    ob_sch = ["OptionB_auto", "OptionB_hard_rs256", "OptionB_hard_rq"]
    ob_lbl = ["Real-Time\nRS/RQ", r"Fixed" + "\n" + r"$\mathrm{RS}_{256}$", "Fixed\nRaptorQ"]
    t_ob = [r for r in t3a if r["group"] == "optionb_live"]
    ob_pf = np.array([100.0 * float([r for r in t_ob if r["scheme"] == s][0]["mean_protectedCohortPostFecFail"]) for s in ob_sch])
    ob_rul = np.array([float([r for r in t_ob if r["scheme"] == s][0]["mean_coreMulticastFecRules"]) for s in ob_sch])

    xo = np.arange(3)
    b_pf = ax.bar(xo - 0.17, ob_pf, width=0.32, facecolor=BAR_STYLES[0]["fc"], edgecolor="black", lw=0.8, label="Fail (%)")
    for i in range(3):
        ax.text(xo[i] - 0.17, ob_pf[i] + 0.025, f"{ob_pf[i]:.2f}%", ha="center", va="bottom", fontsize=7.8, color=BAR_STYLES[0]["fc"])
    ax.set_ylim(0, 0.85)
    ax.set_ylabel("Post-FEC Fail (%)", color=BAR_STYLES[0]["fc"], fontsize=8.5)
    ax.tick_params(axis="y", colors=BAR_STYLES[0]["fc"])

    ax2 = ax.twinx()
    b_rl = ax2.bar(xo + 0.17, ob_rul, width=0.32, facecolor=BAR_STYLES[2]["fc"], edgecolor="black", lw=0.8, hatch=BAR_STYLES[2]["hatch"], label="Core Rules")
    for i in range(3):
        ax2.text(xo[i] + 0.17, ob_rul[i] + 0.22, f"{ob_rul[i]:.1f}", ha="center", va="bottom", fontsize=7.8, color="#00796B")
    ax2.set_ylim(0, 7.6)
    ax2.set_ylabel("Core FEC Rules", color="#00796B", fontsize=8.5)
    ax2.tick_params(axis="y", colors="#00796B", direction="in", labelsize=8.0)

    ax.set_xticks(xo)
    ax.set_xticklabels(ob_lbl)
    ax.set_xlim(-0.55, 2.55)
    put_legend_above(ax, "(d) Real-Time FEC Selection", ncol=2, rows=1,
                     handles=[b_pf, b_rl], labels=["Fail (%)", "Core Rules"], fontsize=7.8, extra_pad=13)

    save_ieee_fig(fig, "fig_j1_6_ns3_zerocal_wmm_coalescing_optionb")


# =============================================================================
# FIG. 8 (7 in script): 3D ENTERPRISE PARETO, SCALING & MIMO (7.16 x 5.20 in)
# =============================================================================
def build_fig7_ns3():
    t3b = load_csv_rows(os.path.join(NS3_V3_DIR, "exp_v3_b_static_pareto_and_n2plus_t2.csv"))
    t3c = load_csv_rows(os.path.join(NS3_V3_DIR, "exp_v3_c_multistandard_wifi_mimo.csv"))
    t4a = load_csv_rows(os.path.join(NS3_V2_DIR, "exp_v2_4a_twofloor_sender_modes_cgqc.csv"))

    fig, axes = plt.subplots(2, 2, figsize=(7.16, 5.20))
    fig.subplots_adjust(hspace=1.08, wspace=0.40, top=0.86, bottom=0.09, left=0.09, right=0.915)

    # --- Panel (a): Static Pareto vs Proposed SDN (S=4) ---
    ax = axes[0, 0]
    style_axes(ax)
    sp = sorted([r for r in t3b if r["group"] == "static_pareto"], key=lambda r: float(r["r_static"]))
    sp_uc, sp_ci = fcol(sp, "mean_unicastGoodputMbps"), fcol(sp, "ci95_unicastGoodputMbps")
    sp_pf = np.maximum(5e-5, fcol(sp, "mean_protectedCohortPostFecFail"))

    ax.axhspan(2e-5, 1.5e-3, facecolor="#EAF4EE", edgecolor="none", alpha=0.85, zorder=0)
    ax.errorbar(sp_uc, sp_pf, xerr=sp_ci, fmt="-o", color=LINE_STYLES[0]["color"], mfc=LINE_STYLES[0]["color"],
                mec=LINE_STYLES[0]["color"], ms=3.8, lw=1.5, capsize=1.8, label="Static Pareto")
    ax.axhline(1e-3, ls=":", color="#111111", lw=1.35, label=r"SLA $10^{-3}$")

    t2_s4 = [r for r in t3b if r["group"] == "t2_stream_scaling" and int(float(r["num_flows"])) == 4]
    pts = [
        ("Mode0_BlackBox_CG_QC",      "p", 8.5, "#00796B", "#00796B", "Bx-SDN (VNF, 114.9)"),
        ("Mode1_Cooperative_CG_QC",   "^", 6.0, "white",   "#2B6CB0", "Bx-SDN (Cooperative, 113.4)"),
        ("NonSDN_N2Plus_SmartTx",     "s", 5.5, "white",   "#6A1B9A", "Sender-Adaptive (99.8)"),
        ("NonSDN_IGMP_Static_Oracle", "D", 5.2, "#C84B00", "black",   "Oracle Static (88.0)"),
    ]
    vals_pt = {}
    for sys_k, mk, ms, mfc, mec, lbl in pts:
        rw = [r for r in t2_s4 if r["system"] == sys_k][0]
        xvp, yvp = float(rw["mean_unicastGoodputMbps"]), max(5e-5, float(rw["mean_protectedCohortPostFecFail"]))
        vals_pt[sys_k] = (xvp, yvp)
        ax.plot(xvp, yvp, mk, ms=ms, mfc=mfc, mec=mec, mew=1.2 if mfc == "white" else 0.7, label=lbl, zorder=6)

    r21 = [r for r in sp if int(float(r["r_static"])) == 21][0]
    ax.text(float(r21["mean_unicastGoodputMbps"]), 7.5e-5, "r=21", ha="center", va="bottom", fontsize=7.8, color="#111111")
    m0x, m0y = vals_pt["Mode0_BlackBox_CG_QC"]
    orx, _ = vals_pt["NonSDN_IGMP_Static_Oracle"]
    ax.annotate(rf"+{m0x - orx:.1f} Mbps", xy=(m0x, m0y), xytext=(132.0, 9.5e-5),
                ha="right", fontsize=7.8, color="#111111", arrowprops=ARROW_KW)

    ax.set_yscale("log")
    ax.set_xlim(69, 134)
    ax.set_ylim(2.2e-5, 0.45)
    ax.set_xlabel("Unicast Goodput (Mbps)", fontsize=8.5)
    ax.set_ylabel("Post-FEC Fail [Log]", fontsize=8.5)
    put_legend_above(ax, "(a) Static Pareto vs. Bx-SDN (S=4)", ncol=2, rows=3, fontsize=7.3)

    # --- Panel (b): Multi-Stream Scaling (S=1..8) ---
    ax = axes[0, 1]
    style_axes(ax)
    t2_rows = [r for r in t3b if r["group"] == "t2_stream_scaling"]
    b_specs = [
        ("Mode1_Cooperative_CG_QC",   "Bx-SDN (Cooperative)", LINE_STYLES[0]),
        ("Mode0_BlackBox_CG_QC",      "Bx-SDN (VNF)",         LINE_STYLES[1]),
        ("NonSDN_N2Plus_SmartTx",     "Sender-Adaptive",      LINE_STYLES[3]),
        ("Uncapped_PolicyA",          "Unconstrained FEC",    LINE_STYLES[4]),
        ("SDN_EdgeOnly_B2",           "Edge-Only Drop",       LINE_STYLES[5]),
        ("NonSDN_IGMP_Static_Oracle", "Oracle Static",        LINE_STYLES[2]),
    ]
    for sys_k, lbl, st in b_specs:
        sx, ug, ci = extract_ns3_series(t2_rows, lambda r, sk=sys_k: r["system"] == sk, "num_flows", "unicastGoodputMbps")
        ax.errorbar(sx, ug, yerr=ci, ls=st["ls"], color=st["color"], lw=st["lw"],
                    marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"],
                    ms=4.0, capsize=1.8, label=lbl)

    ax.set_xlim(0.7, 8.3)
    ax.set_ylim(20, 162)
    ax.set_xticks([1, 2, 4, 6, 8])
    ax.set_xlabel(r"Streams $S$", fontsize=8.5)
    ax.set_ylabel("Unicast Goodput (Mbps)", fontsize=8.5)
    put_legend_above(ax, "(b) Multi-Stream Scaling (S=1..8)", ncol=2, rows=3, fontsize=7.4)

    # --- Panel (c): Sender Ingress & Wired Core Pruning ---
    ax = axes[1, 0]
    style_axes(ax)
    c4_specs = [
        ("Mode1_Cooperative_CG_QC", "Bx-SDN (Cooperative) Core", LINE_STYLES[0]),
        ("Mode0_BlackBox_CG_QC",    "Bx-SDN (VNF) Core",         LINE_STYLES[1]),
        ("SDN_EdgeOnly",            "Edge-Only Core",            LINE_STYLES[3]),
        ("NonSDN_N2_IGMP_E2E",      "Sender-Adaptive Core",      LINE_STYLES[5]),
    ]
    h_all, l_all = [], []
    for sys_k, lbl, st in c4_specs:
        sx, wc, _ = extract_ns3_series(t4a, lambda r, sk=sys_k: r["system"] == sk, "num_flows", "totalWiredCoreMbps")
        ln, = ax.plot(sx, wc, ls=st["ls"], color=st["color"], lw=st["lw"],
                      marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"], ms=4.0, label=lbl)
        h_all.append(ln); l_all.append(lbl)
    ax.set_ylim(0, 128)
    ax.set_ylabel("MC Wired Core (Mbps)", color=LINE_STYLES[0]["color"], fontsize=8.5)
    ax.tick_params(axis="y", colors=LINE_STYLES[0]["color"])

    ax2 = ax.twinx()
    s1, in1, _ = extract_ns3_series(t2_rows, lambda r: r["system"] == "Mode1_Cooperative_CG_QC", "num_flows", "totalWiredIngressMbps")
    s0, in0, _ = extract_ns3_series(t2_rows, lambda r: r["system"] == "Mode0_BlackBox_CG_QC", "num_flows", "totalWiredIngressMbps")
    ln1, = ax2.plot(s1, in1, ls=LINE_STYLES[2]["ls"], color=LINE_STYLES[2]["color"], lw=1.5, marker="^", mfc=LINE_STYLES[2]["color"], mec="black", mew=0.6, ms=4.2, label="Bx-SDN (Cooperative) Ingress")
    ln0, = ax2.plot(s0, in0, ls=LINE_STYLES[4]["ls"], color=LINE_STYLES[4]["color"], lw=1.5, marker="v", mfc="white", mec=LINE_STYLES[4]["color"], mew=1.2, ms=4.2, label="Bx-SDN (VNF) Ingress")
    h_all.extend([ln1, ln0]); l_all.extend(["Bx-SDN (Cooperative) Ingress", "Bx-SDN (VNF) Ingress"])
    ax2.set_ylim(0, 28)
    ax2.set_ylabel("Sender Ingress (Mbps)", color=LINE_STYLES[2]["color"], fontsize=8.5)
    ax2.tick_params(axis="y", colors=LINE_STYLES[2]["color"], direction="in", labelsize=8.0)

    ax.set_xlim(0.7, 8.3)
    ax.set_xticks([1, 2, 4, 6, 8])
    ax.set_xlabel(r"Streams $S$", fontsize=8.5)
    put_legend_above(ax, "(c) Sender Ingress & Wired Core Pruning", ncol=2, rows=3,
                     handles=h_all, labels=l_all, fontsize=6.9)

    # --- Panel (d): Wi-Fi MIMO Evolution ---
    ax = axes[1, 1]
    style_axes(ax)
    stds_d = ["11a_1x1", "11n_1x1", "11n_2x2", "11ac_2x2", "11ax_2x2", "11ax_4x4"]
    lbls_d = ["11a\n1x1", "11n\n1x1", "11n\n2x2", "11ac\n2x2", "11ax\n2x2", "11ax\n4x4"]
    sys_d = ["Proposed_CG_QC", "NonSDN_N2Plus_SmartTx", "NonSDN_IGMP_Static_Oracle"]
    slbl_d = ["Bx-SDN", "Sender-Adaptive", "Oracle Static"]
    d_styles = [BAR_STYLES[0], BAR_STYLES[1], BAR_STYLES[2]]
    ug_d = np.zeros((6, 3))
    ci_d = np.zeros((6, 3))
    for i, sd in enumerate(stds_d):
        for j, sy in enumerate(sys_d):
            rw = [r for r in t3c if r["wifi_standard"] == sd and r["system"] == sy][0]
            ug_d[i, j] = float(rw["mean_unicastGoodputMbps"])
            ci_d[i, j] = float(rw["ci95_unicastGoodputMbps"])

    xd = np.arange(6)
    wd = 0.25
    for j in range(3):
        st = d_styles[j]
        ax.bar(xd + (j - 1) * wd, ug_d[:, j], width=wd, facecolor=st["fc"], edgecolor="black", lw=0.75, hatch=st["hatch"], label=slbl_d[j])
        ax.errorbar(xd + (j - 1) * wd, ug_d[:, j], yerr=ci_d[:, j], fmt="none", ecolor="black", elinewidth=0.9, capsize=1.8, zorder=5)

    ax.set_xticks(xd)
    ax.set_xticklabels(lbls_d)
    ax.set_ylim(0, 525)
    ax.set_ylabel("Unicast Goodput (Mbps)", fontsize=8.5)
    put_legend_above(ax, "(d) Wi-Fi MIMO Evolution (3D-GM)", ncol=2, rows=2, fontsize=7.8, extra_pad=13)

    save_ieee_fig(fig, "fig_j1_7_ns3_3d_enterprise_pareto_n2plus_mimo")


# =============================================================================
# FIG. 9 (8 in script): CONFORMAL DECAY, LEASE PRUNE & SUB-SAMPLING (7.16 x 2.90)
# =============================================================================
def build_fig8_ns3():
    t5a = load_csv_rows(os.path.join(NS3_V2_DIR, "exp_v2_5a_stepdown_transient_ts.csv"))
    t5c = load_csv_rows(os.path.join(NS3_V2_DIR, "exp_v2_5c_roam_and_silent_prune_ts.csv"))
    t6a = load_csv_rows(os.path.join(NS3_V2_DIR, "exp_v2_6a_subsampling_wilks_vs_ecdf.csv"))

    fig, axes = plt.subplots(1, 3, figsize=(7.16, 2.90))
    fig.subplots_adjust(wspace=0.55, top=0.58, bottom=0.17, left=0.075, right=0.925)

    # --- Panel (a): Post-Burst Conformal Decay ---
    ax = axes[0]
    style_axes(ax)
    ax.axvspan(18, 44, facecolor="#F5EAEA", edgecolor="none", alpha=0.85, zorder=0)
    a_specs = [
        ("v2_CG_QC_FastDecay_EWMA",    "Guarded Decay (4s/8s)", LINE_STYLES[0]),
        ("v1_PolicyA_NoDecay_Boxcar30s", "No-Decay (30s Win.)",   LINE_STYLES[1]),
        ("Unguarded_AggressiveDecay",  "Unguarded Decay",       LINE_STYLES[2]),
    ]
    for sk, lbl, st in a_specs:
        sub = sorted([r for r in t5a if r["scheme"] == sk], key=lambda r: float(r["epoch_sec"]))
        tk, km = fcol(sub, "epoch_sec"), fcol(sub, "mean_k_ij")
        kci = np.where(np.isnan(fcol(sub, "ci95_k_ij")), 0.0, fcol(sub, "ci95_k_ij"))
        if sk == "v2_CG_QC_FastDecay_EWMA":
            ax.fill_between(tk, np.maximum(0, km - kci), km + kci, step="post", facecolor="#CBD9E8", edgecolor="none", alpha=0.55)
        ax.step(tk, km, where="post", ls=st["ls"], color=st["color"], lw=st["lw"], label=lbl)
        mk = np.arange(0, len(tk), 7)
        ax.plot(tk[mk], km[mk], ls="none", marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"], ms=4.0, zorder=5)

    ax.axvline(44, ls=":", color=LINE_STYLES[4]["color"], lw=1.2)
    ax.text(31, 67.5, "Burst", ha="center", fontsize=7.8, color="#111111")

    ax.set_xlim(7, 75)
    ax.set_ylim(0, 74)
    ax.set_xticks([20, 40, 60])
    ax.set_xlabel(r"Time $t$ (s)", fontsize=8.5)
    ax.set_ylabel(r"FEC Layers $k_{ij}(t)$", fontsize=8.5)
    put_legend_above(ax, "(a) Post-Burst Conformal Decay", ncol=1, rows=3, fontsize=7.8, extra_pad=26)

    # --- Panel (b): Roaming & Soft-State Lease Prune ---
    ax = axes[1]
    style_axes(ax)
    rm = sorted([r for r in t5c if r["scenario"] == "roam_handover"], key=lambda r: float(r["t_sec"]))
    trm, k1, k2 = fcol(rm, "t_sec"), fcol(rm, "mean_k_ap1"), fcol(rm, "mean_k_ap2")
    mk_rm = np.arange(0, len(trm), 5)

    l1, = ax.step(trm, k1, where="post", ls=LINE_STYLES[0]["ls"], color=LINE_STYLES[0]["color"], lw=1.6, label=r"$k_{\mathrm{AP1}}(t)$")
    ax.plot(trm[mk_rm], k1[mk_rm], ls="none", marker="o", mfc=LINE_STYLES[0]["color"], mec=LINE_STYLES[0]["color"], ms=3.8)
    l2, = ax.step(trm, k2, where="post", ls=LINE_STYLES[1]["ls"], color=LINE_STYLES[1]["color"], lw=1.5, label=r"$k_{\mathrm{AP2}}(t)$")
    ax.plot(trm[mk_rm], k2[mk_rm], ls="none", marker="s", mfc="white", mec=LINE_STYLES[1]["color"], mew=1.2, ms=3.8)
    ax.axvline(23, ls=":", color="#111111", lw=1.1)
    ax.text(22.0, 45.5, "AP1 Off", ha="right", fontsize=7.8, color="#111111")
    ax.set_ylim(0, 52)
    ax.set_ylabel(r"AP Layers $k_{\mathrm{AP}}$", color=LINE_STYLES[0]["color"], fontsize=8.5)
    ax.tick_params(axis="y", colors=LINE_STYLES[0]["color"])

    ax2 = ax.twinx()
    sil = [r for r in t5c if r["scenario"] == "silent_departure"]
    ts1, ws1, _ = extract_ns3_series(sil, lambda r: r["scheme"] == "Proposed_SoftStateLease", "t_sec", "wired_mbps")
    ts2, ws2, _ = extract_ns3_series(sil, lambda r: r["scheme"] == "NonSDN_N2_IGMP_RFC4541", "t_sec", "wired_mbps")
    mk_s1 = np.arange(0, len(ts1), 4)
    l3, = ax2.plot(ts1, ws1, ls=LINE_STYLES[2]["ls"], color=LINE_STYLES[2]["color"], lw=1.5, marker="^", mfc=LINE_STYLES[2]["color"], mec="black", mew=0.5, ms=4.0, markevery=mk_s1, label="Soft-State Lease (17s)")
    l4, = ax2.plot(ts2, ws2, ls=LINE_STYLES[3]["ls"], color=LINE_STYLES[3]["color"], lw=1.55, marker="D", mfc="white", mec=LINE_STYLES[3]["color"], mew=1.1, ms=3.8, markevery=mk_s1, label="Standard IGMP (260s)")
    ax2.axvline(31, ls="-.", color=LINE_STYLES[2]["color"], lw=1.05)
    ax2.annotate("17s Lease", xy=(31.5, 0.8), xytext=(47.0, 6.8), ha="center", va="center",
                 fontsize=7.8, color="#111111", arrowprops=ARROW_KW)
    ax2.set_ylim(-0.6, 22.5)
    ax2.set_ylabel("Wired MC (Mbps)", color=LINE_STYLES[2]["color"], fontsize=8.5)
    ax2.tick_params(axis="y", colors=LINE_STYLES[2]["color"], direction="in", labelsize=8.0)

    ax.set_xlim(1, 55)
    ax.set_xticks([10, 30, 50])
    ax.set_xlabel(r"Time $t$ (s)", fontsize=8.5)
    put_legend_above(ax, "(b) Roaming & Lease Prune", ncol=1, rows=4,
                     handles=[l1, l2, l3, l4], labels=[l1.get_label(), l2.get_label(), l3.get_label(), l4.get_label()],
                     fontsize=7.8, extra_pad=13)

    # --- Panel (c): Event-Triggered Sub-Sampling ---
    ax = axes[2]
    style_axes(ax)
    sp_w, pf_w, _ = extract_ns3_series(t6a, lambda r: r["method"] == "Proposed_Wilks_Burst_HD", "sample_prob", "protectedCohortPostFecFail")
    sp_r, pf_r, _ = extract_ns3_series(t6a, lambda r: r["method"] == "Raw_ECDF", "sample_prob", "protectedCohortPostFecFail")
    sp_o, pf_o, _ = extract_ns3_series(t6a, lambda r: r["method"] == "Wilks_OrderStat_Only", "sample_prob", "protectedCohortPostFecFail")
    _, cp_w, _ = extract_ns3_series(t6a, lambda r: r["method"] == "Proposed_Wilks_Burst_HD", "sample_prob", "controlPlaneTotalKbps")

    h1, = ax.semilogy(sp_r, np.maximum(4e-5, pf_r), ls=LINE_STYLES[1]["ls"], color=LINE_STYLES[1]["color"], lw=1.55, marker="s", mfc="white", mec=LINE_STYLES[1]["color"], mew=1.25, ms=4.2, label="Raw ECDF")
    h2, = ax.semilogy(sp_w, np.maximum(4e-5, pf_w), ls=LINE_STYLES[0]["ls"], color=LINE_STYLES[0]["color"], lw=1.75, marker="o", mfc=LINE_STYLES[0]["color"], mec="black", mew=0.6, ms=4.4, label="Wilks+Burst+HD")
    h3, = ax.semilogy(sp_o, np.maximum(4e-5, pf_o), ls=LINE_STYLES[3]["ls"], color=LINE_STYLES[3]["color"], lw=1.55, marker="D", mfc="white", mec=LINE_STYLES[3]["color"], mew=1.25, ms=4.0, label="Wilks Only")
    h4 = ax.axhline(1e-3, ls=":", color="#111111", lw=1.25, label=r"SLA $10^{-3}$")
    ax.set_ylim(3e-5, 1.0)
    ax.set_ylabel("Post-FEC Fail [Log]", color=LINE_STYLES[0]["color"], fontsize=8.5)
    ax.tick_params(axis="y", colors=LINE_STYLES[0]["color"])

    ax2 = ax.twinx()
    h5, = ax2.plot(sp_w, cp_w, ls=LINE_STYLES[2]["ls"], color=LINE_STYLES[2]["color"], lw=1.55, marker="^", mfc=LINE_STYLES[2]["color"], mec="black", mew=0.6, ms=4.2, label="Ctrl (Kbps)")
    ax2.set_ylim(110, 480)
    ax2.set_ylabel("Control (Kbps)", color=LINE_STYLES[2]["color"], fontsize=8.5)
    ax2.tick_params(axis="y", colors=LINE_STYLES[2]["color"], direction="in", labelsize=8.0)

    ax.set_xlim(0.16, 1.04)
    ax.set_xticks([0.2, 0.6, 1.0])
    ax.set_xlabel(r"Ratio $\pi_{\mathrm{fb}}$", fontsize=8.5)
    put_legend_above(ax, "(c) Event-Triggered Sub-Sampling", ncol=1, rows=5,
                     handles=[h1, h2, h3, h4, h5],
                     labels=[h1.get_label(), h2.get_label(), h3.get_label(), h4.get_label(), h5.get_label()],
                     fontsize=7.8)

    save_ieee_fig(fig, "fig_j1_8_ns3_transients_roaming_subsampling")


# =============================================================================
# FIG. 10 (9 in script): SPACING, TCAM & CHURN PARETO (7.16 x 2.85 in, 1x2)
# =============================================================================
def build_fig9_ns3():
    t7 = load_csv_rows(os.path.join(NS3_V2_DIR, "exp_v2_7_fec_spacing_tcam_pareto.csv"))
    L_desc = [64, 32, 16, 8, 4]
    L_asc = [4, 8, 16, 32, 64]

    def extract_l7(sname, L_vec):
        err, rul, mod = [], [], []
        for Lv in L_vec:
            rw = [r for r in t7 if r["series"] == sname and int(float(r["num_layers"])) == Lv][0]
            err.append(float(rw["mean_meanAbsProvisioningErrorPkts"]))
            rul.append(float(rw["mean_coreMulticastFecRules"]))
            mod.append(float(rw["mean_openFlowModsPerSec"]))
        return np.array(err), np.array(rul), np.array(mod)

    fig, axes = plt.subplots(1, 2, figsize=(7.16, 2.85))
    fig.subplots_adjust(wspace=0.28, top=0.63, bottom=0.16, left=0.085, right=0.985)

    # --- Panel (a): Provisioning Mismatch vs TCAM Footprint ---
    ax = axes[0]
    style_axes(ax)
    pa_specs = [
        ("LogSpaced_AlignedCIDR_Hyst2", "Log + CIDR (H=2)",     LINE_STYLES[0]),
        ("Uniform_AlignedCIDR_Hyst2",   "Uniform + CIDR (H=2)", LINE_STYLES[2]),
        ("Pow2_AlignedCIDR_Hyst2",      "Pow2 + CIDR (H=2)",    LINE_STYLES[3]),
        ("Uniform_ExactOF10_Hyst0",     "Exact OF1.0 (H=0)",    LINE_STYLES[1]),
    ]
    r_log16 = e_log16 = r_log8 = e_log8 = r_ex64 = e_ex64 = 0.0
    for sk, lbl, st in pa_specs:
        err, rul, _ = extract_l7(sk, L_desc)
        ax.plot(rul, err, ls=st["ls"], color=st["color"], lw=st["lw"],
                marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"], ms=4.2, label=lbl)
        if sk == "LogSpaced_AlignedCIDR_Hyst2":
            r_log16, e_log16 = rul[2], err[2]
            r_log8, e_log8 = rul[3], err[3]
        elif sk == "Uniform_ExactOF10_Hyst0":
            r_ex64, e_ex64 = rul[0], err[0]

    ax.plot(r_log16, e_log16, "p", ms=9.0, mfc="#E69F00", mec="black", mew=0.8, zorder=6)
    ax.annotate(rf"Log-16 CIDR ({r_log16:.0f} rules, {e_log16:.2f} pkts)",
                xy=(r_log16, e_log16), xytext=(28, 7.6),
                fontsize=7.8, color="#111111", arrowprops=ARROW_KW)
    ax.annotate(rf"Log-8 CIDR ({r_log8:.0f} rules, {e_log8:.2f} pkts)",
                xy=(r_log8, e_log8), xytext=(27, 0.55),
                fontsize=7.8, color="#111111", arrowprops=ARROW_KW)
    ax.annotate(rf"Exact OF1.0 ({r_ex64:.0f} rules, {e_ex64:.2f} pkts)",
                xy=(r_ex64, e_ex64), xytext=(81, 4.6), ha="right",
                fontsize=7.8, color="#111111", arrowprops=ARROW_KW)

    ax.set_xlim(8, 84)
    ax.set_ylim(0, 15.5)
    ax.set_xlabel("Core Switch FEC Rules (TCAM)", fontsize=8.5)
    ax.set_ylabel("Mismatch (Pkts / Block)", fontsize=8.5)
    put_legend_above(ax, "(a) Error vs. Switch TCAM", ncol=2, rows=2, fontsize=7.8, extra_pad=13)

    # --- Panel (b): OpenFlow FlowMod Churn vs Layer Count ---
    ax = axes[1]
    style_axes(ax)
    pb_specs = [
        ("LogSpaced_AlignedCIDR_Hyst2", "Log CIDR (H=2)",     LINE_STYLES[0]),
        ("LogSpaced_AlignedCIDR_Hyst0", "Log CIDR (H=0)",     LINE_STYLES[3]),
        ("Uniform_AlignedCIDR_Hyst2",   "Uniform CIDR (H=2)", LINE_STYLES[2]),
        ("Uniform_AlignedCIDR_Hyst0",   "Uniform CIDR (H=0)", LINE_STYLES[4]),
        ("Uniform_ExactOF10_Hyst0",     "Exact OF1.0 (H=0)",  LINE_STYLES[1]),
    ]
    x_idx = np.arange(1, 6)
    m_l16_h2 = m_l8_h2 = m_ex_64 = 0.0
    for sk, lbl, st in pb_specs:
        _, _, mod = extract_l7(sk, L_asc)
        ax.semilogy(x_idx, mod, ls=st["ls"], color=st["color"], lw=st["lw"],
                    marker=st["marker"], mfc=st["mfc"], mec=st["mec"], mew=st["mew"], ms=4.2, label=lbl)
        if sk == "LogSpaced_AlignedCIDR_Hyst2":
            m_l16_h2, m_l8_h2 = mod[2], mod[1]
        elif sk == "Uniform_ExactOF10_Hyst0":
            m_ex_64 = mod[4]

    ax.plot(3, m_l16_h2, "p", ms=9.0, mfc="#E69F00", mec="black", mew=0.8, zorder=6)
    ax.annotate(rf"Log-8 CIDR ({m_l8_h2:.1f} Mods/s)",
                xy=(2, m_l8_h2), xytext=(3.65, 34.0), ha="center",
                fontsize=7.8, color="#111111", arrowprops=ARROW_KW)
    ax.annotate(rf"Log-16 CIDR ({m_l16_h2:.1f} Mods/s)",
                xy=(3, m_l16_h2), xytext=(2.15, 290), ha="center",
                fontsize=7.8, color="#111111", arrowprops=ARROW_KW)
    ax.annotate(rf"Exact OF1.0 ({m_ex_64:.1f} Mods/s)",
                xy=(5, m_ex_64), xytext=(3.65, 560), ha="center",
                fontsize=7.8, color="#111111", arrowprops=ARROW_KW)

    ax.set_xticks(x_idx)
    ax.set_xticklabels(["L=4", "L=8", "L=16", "L=32", "L=64"])
    ax.set_xlim(0.7, 5.3)
    ax.set_ylim(21, 880)
    ax.set_xlabel(r"Layer Granularity $L_{\max}$ ($R_{\max}{=}64$)", fontsize=8.5)
    ax.set_ylabel("FlowMods/s [Log]", fontsize=8.5)
    put_legend_above(ax, "(b) OpenFlow Churn vs. Layers", ncol=2, rows=3, fontsize=7.8)

    save_ieee_fig(fig, "fig_j1_9_ns3_spacing_tcam_churn_pareto")


# =============================================================================
# FIG. 12 (11 in script): PHYSICAL HARDWARE TESTBED EMPIRICAL RESULTS (7.16 x 2.85)
# =============================================================================
def build_fig11_hw_results():
    rows_sum = load_csv_rows(os.path.join(HW_ETUDP_DIR, "hardware_summary.csv"))
    rows_ue = load_csv_rows(os.path.join(HW_ETUDP_DIR, "hardware_per_ue.csv"))
    rows_rtcp = load_csv_rows(os.path.join(HW_RTCPXR_DIR, "hardware_summary.csv"))

    fig, axes = plt.subplots(1, 3, figsize=(7.16, 2.85))
    fig.subplots_adjust(wspace=0.58, top=0.69, bottom=0.31, left=0.075, right=0.925)

    # --- Panel (a): 25-UE Delivery & TCP Goodput ---
    ax = axes[0]
    style_axes(ax)
    sch_order = [
        ("n0",        "Unprotected"),
        ("n4",        "In-AP M2U"),
        ("n1",        "Static 40%"),
        ("n2plus",    "Sender-Adaptive"),
        ("sdn_mode0", "Bx-SDN (VNF)"),
        ("sdn_mode1", "Bx-SDN (Cooperative)"),
    ]
    pdr_pct, tcp_mbps, x_lbls = [], [], []
    for sk, lbl in sch_order:
        rw = [r for r in rows_sum if r["arch"] == sk][0]
        pdr_pct.append(100.0 * float(rw["mean_post_fec_pdr"]))
        tcp_mbps.append(float(rw["iperf3_tcp_mbps"]))
        x_lbls.append(lbl)

    xa = np.arange(len(sch_order))
    b_pdr = ax.bar(xa - 0.19, pdr_pct, width=0.36, facecolor=BAR_STYLES[0]["fc"],
                   edgecolor="black", lw=0.75, label="Post-FEC PDR (%)")
    for idx_i, pv in enumerate(pdr_pct):
        if idx_i > 0 and pv < 99.0:
            ax.text(xa[idx_i] - 0.19, pv + 0.5, f"{pv:.1f}", ha="center", va="bottom",
                    fontsize=7.0, color=BAR_STYLES[0]["fc"])
    ax.set_ylim(78, 104.5)
    ax.set_ylabel("Post-FEC PDR (%)", color=BAR_STYLES[0]["fc"], fontsize=8.3)
    ax.tick_params(axis="y", colors=BAR_STYLES[0]["fc"])

    ax2 = ax.twinx()
    b_tcp = ax2.bar(xa + 0.19, tcp_mbps, width=0.36, facecolor=BAR_STYLES[1]["fc"],
                    edgecolor="black", lw=0.75, hatch=BAR_STYLES[1]["hatch"], label="TCP Goodput (Mbps)")
    ax2.plot(xa[1] + 0.19, 1.5, "v", ms=4.2, mfc=LINE_STYLES[4]["color"], mec="black", mew=0.6)
    ax2.set_ylim(0, 58)
    ax2.set_ylabel("TCP Goodput (Mbps)", color=BAR_STYLES[1]["fc"], fontsize=8.3)
    ax2.tick_params(axis="y", colors=BAR_STYLES[1]["fc"], direction="in", labelsize=7.8)

    ax.set_xticks(xa)
    ax.set_xticklabels(x_lbls, rotation=32, ha="right", rotation_mode="anchor", fontsize=7.2)
    ax.set_xlim(-0.55, len(sch_order) - 0.45)
    put_legend_above(ax, "(a) 25-UE Delivery & TCP Goodput", ncol=1, rows=2,
                     handles=[b_pdr, b_tcp], labels=["Post-FEC PDR (%)", "TCP Goodput (Mbps)"],
                     fontsize=7.4, extra_pad=4)

    # --- Panel (b): 25-Pi Pre/Post-FEC PDR & Pruning ---
    ax = axes[1]
    style_axes(ax)
    ue_m0 = sorted([r for r in rows_ue if r["arch"] == "sdn_mode0"], key=lambda r: int(float(r["ue_id"])))
    uid = fcol(ue_m0, "ue_id")
    pre_pdr = 100.0 - fcol(ue_m0, "pre_fec_loss_pct")
    post_pdr = 100.0 * fcol(ue_m0, "post_fec_pdr")
    dec_ms = float(np.mean(fcol(ue_m0, "dec_us_mean"))) / 1000.0

    rw_m0 = [r for r in rows_sum if r["arch"] == "sdn_mode0"][0]
    bar_ms = float(rw_m0["barrier_us"]) / 1000.0
    tx_ing = float(rw_m0["tx_ing_mbps"])
    ap_wir = float(rw_m0["ap_wire_mbps"])
    sav_pct = 100.0 * (tx_ing - ap_wir) / tx_ing

    ax.plot(uid, pre_pdr, ls=LINE_STYLES[1]["ls"], color=LINE_STYLES[1]["color"], lw=1.45,
            marker="s", mfc="white", mec=LINE_STYLES[1]["color"], mew=1.1, ms=3.5, label="Pre-FEC PDR (%)")
    ax.plot(uid, post_pdr, ls=LINE_STYLES[0]["ls"], color=LINE_STYLES[0]["color"], lw=1.65,
            marker="o", mfc=LINE_STYLES[0]["color"], mec="black", mew=0.5, ms=3.6, label="Bx-SDN Post-FEC (%)")

    ax.text(13.0, 95.48,
            rf"{bar_ms:.2f} ms barrier | {dec_ms:.2f} ms NEON" + "\n" +
            rf"-{sav_pct:.1f}% wire ({tx_ing:.2f}$\rightarrow${ap_wir:.2f} Mbps)",
            ha="center", va="center", fontsize=7.0, color="#111111", linespacing=1.18)

    ax.set_xlim(0.2, 25.8)
    ax.set_ylim(94.80, 100.45)
    ax.set_xticks([1, 5, 10, 15, 20, 25])
    ax.set_xlabel("Raspberry Pi Wireless UE Index (1–25)", fontsize=8.3)
    ax.set_ylabel("Delivery Ratio (%)", fontsize=8.3)
    put_legend_above(ax, "(b) 25-Pi Pre/Post-FEC PDR & Pruning", ncol=1, rows=2, fontsize=7.4, extra_pad=4)

    # --- Panel (c): Live Telemetry & B210 Transient ---
    ax = axes[2]
    style_axes(ax)
    rw_m1 = [r for r in rows_sum if r["arch"] == "sdn_mode1"][0]
    rw_rt = [r for r in rows_rtcp if r["arch"] == "sdn_mode1"][0]

    fb_vals = [float(rw_m0["fb_kbps"]), float(rw_m1["fb_kbps"]), float(rw_rt["fb_kbps"])]
    br_vals = [float(rw_m0["barrier_us"]) / 1e3, float(rw_m1["barrier_us"]) / 1e3, float(rw_rt["barrier_us"]) / 1e3]
    red_pct = 100.0 * (fb_vals[2] - fb_vals[1]) / fb_vals[2]

    xc = np.arange(3)
    xc_lbl = ["ET-UDP\n(VNF)", "ET-UDP\n(Cooperative)", "RFC 3611\nRTCP-XR"]
    b_fb = ax.bar(xc, fb_vals, width=0.46, color=[BAR_STYLES[0]["fc"], BAR_STYLES[2]["fc"], BAR_STYLES[1]["fc"]],
                  edgecolor="black", lw=0.75, label="Feedback (Kbps)")
    b_fb[1].set_hatch(BAR_STYLES[2]["hatch"])
    b_fb[2].set_hatch(BAR_STYLES[1]["hatch"])
    for idx_k, fv in enumerate(fb_vals):
        ax.text(xc[idx_k], fv + 0.5, f"{fv:.2f}", ha="center", va="bottom", fontsize=7.3, fontweight="bold", color="#111111")

    ax.text(0.5, 14.3, rf"-{red_pct:.1f}% vs. RTCP-XR" + "\n(<0.02% airtime)",
            ha="center", va="center", fontsize=7.0, color=BAR_STYLES[0]["fc"], linespacing=1.15)

    ax.set_ylim(0, 28.5)
    ax.set_ylabel("Feedback Rate (Kbps)", color=BAR_STYLES[0]["fc"], fontsize=8.3)
    ax.tick_params(axis="y", colors=BAR_STYLES[0]["fc"])

    ax2 = ax.twinx()
    p_br, = ax2.plot(xc, br_vals, ls="-.", color=LINE_STYLES[2]["color"], lw=1.55,
                     marker="^", mfc=LINE_STYLES[2]["color"], mec="black", mew=0.6, ms=4.8,
                     label="OpenFlow Barrier (ms)")
    ax2.set_ylim(0, 0.98)
    ax2.set_ylabel("OpenFlow Barrier (ms)", color=LINE_STYLES[2]["color"], fontsize=8.3)
    ax2.tick_params(axis="y", colors=LINE_STYLES[2]["color"], direction="in", labelsize=7.8)

    ax.set_xticks(xc)
    ax.set_xticklabels(xc_lbl, rotation=16, ha="right", fontsize=7.2)
    ax.set_xlim(-0.55, 2.55)
    put_legend_above(ax, "(c) Live 25-UE Telemetry & Barrier", ncol=1, rows=2,
                     handles=[b_fb[0], p_br], labels=["Feedback (Kbps)", "OpenFlow Barrier (ms)"],
                     fontsize=7.4, extra_pad=4)

    save_ieee_fig(fig, "fig_j1_11_hw_empirical_results")


if __name__ == "__main__":
    build_fig3()
    build_fig4()
    build_fig5()
    build_fig6_topologies_and_3d()
    build_fig6_ns3()
    build_fig7_ns3()
    build_fig8_ns3()
    build_fig9_ns3()
    build_fig11_hw_results()
