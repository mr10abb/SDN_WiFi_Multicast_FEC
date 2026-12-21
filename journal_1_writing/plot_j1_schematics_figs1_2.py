#!/usr/bin/env python3
"""
Generate 1:1 IEEEtran two-column print-scale (7.16 in wide) vector PDF and
300-DPI PNG schematics with true 7.8-9.0 pt IEEE Times/STIX serif typography,
pure IEEE academic terminology (zero internal dev codenames), and B&W contrast:
  - Fig. 1:  fig_j1_1_system_architecture.{pdf,png}       (7.16 x 3.45 in)
  - Fig. 2:  fig_j1_2_wire_protocol_and_cidr.{pdf,png}    (7.16 x 3.75 in)
  - Fig. 11: fig_j1_10_hw_testbed_diagram.{pdf,png}       (7.16 x 2.75 in)
"""

import os
import shutil
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, FancyArrowPatch, Rectangle
from PIL import Image

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
FIG_DIR = os.path.join(SCRIPT_DIR, "figures")
BRAIN_DIR_PREV = "/home/mr14aco/.gemini/antigravity/brain/358bcdd0-da13-4ad2-aff6-3884f1fb0d41"
BRAIN_DIR_CUR = "/home/mr14aco/.gemini/antigravity/brain/de52898d-fdb1-4559-85eb-656077cdb78e"
BW_AUDIT_DIR = os.path.join(BRAIN_DIR_PREV, "scratch", "bw_audit")
for d in (FIG_DIR, BRAIN_DIR_PREV, BRAIN_DIR_CUR, BW_AUDIT_DIR):
    os.makedirs(d, exist_ok=True)

PAL = {
    "navy":       "#102A43",
    "navy_lt":    "#F4F8FB",
    "sky_lt":     "#EEF5FB",
    "orange":     "#B84200",
    "orange_lt":  "#FFF6EE",
    "teal":       "#00695C",
    "teal_lt":    "#F2FBF6",
    "purple":     "#6A1B9A",
    "purple_lt":  "#FAF3F8",
    "amber_lt":   "#FEF9E6",
    "red":        "#9B1C1C",
    "black":      "#111418",
    "gray":       "#555C65",
    "gray_lt":    "#F5F6F8",
    "white":      "#FFFFFF",
}

plt.rcParams.update({
    "font.family": "serif",
    "font.serif": ["Nimbus Roman", "Liberation Serif", "Times New Roman", "STIXGeneral", "DejaVu Serif"],
    "mathtext.fontset": "stix",
    "pdf.fonttype": 42,
    "ps.fonttype": 42,
    "axes.linewidth": 0.8,
})


def draw_box(ax, x, y, w, h, fc=PAL["white"], ec=PAL["black"], lw=0.95,
             ls="-", pad=0.0, rounding=0.8, zorder=2):
    patch = FancyBboxPatch(
        (x, y), w, h,
        boxstyle=f"round,pad={pad},rounding_size={rounding}",
        facecolor=fc, edgecolor=ec, linewidth=lw, linestyle=ls, zorder=zorder
    )
    ax.add_patch(patch)
    return patch


def draw_rect(ax, x, y, w, h, fc=PAL["white"], ec=PAL["black"], lw=0.9,
              ls="-", zorder=2):
    rect = Rectangle((x, y), w, h, facecolor=fc, edgecolor=ec,
                     linewidth=lw, linestyle=ls, zorder=zorder)
    ax.add_patch(rect)
    return rect


def draw_arrow(ax, p1, p2, color=PAL["black"], lw=1.1, ls="-",
               mutation_scale=8.0, zorder=3):
    arr = FancyArrowPatch(
        p1, p2, arrowstyle="-|>", mutation_scale=mutation_scale,
        color=color, linewidth=lw, linestyle=ls, zorder=zorder,
        shrinkA=0.0, shrinkB=0.0
    )
    ax.add_patch(arr)
    return arr


def save_fig(fig, base_name):
    pdf_path = os.path.join(FIG_DIR, f"{base_name}.pdf")
    png_path = os.path.join(FIG_DIR, f"{base_name}.png")
    fig.savefig(pdf_path, format="pdf", bbox_inches="tight", pad_inches=0.02)
    fig.savefig(png_path, format="png", dpi=300, bbox_inches="tight", pad_inches=0.02)
    shutil.copy2(png_path, os.path.join(BRAIN_DIR_PREV, f"{base_name}.png"))
    shutil.copy2(png_path, os.path.join(BRAIN_DIR_CUR, f"{base_name}.png"))
    bw_path = os.path.join(BW_AUDIT_DIR, f"{base_name}_bw.png")
    Image.open(png_path).convert("L").save(bw_path)
    plt.close(fig)
    print(f"Saved: {pdf_path} | {png_path}")


# =============================================================================
# FIGURE 1: END-TO-END SYSTEM ARCHITECTURE (7.16 x 3.45 in)
# =============================================================================
def build_fig1_architecture():
    fig, ax = plt.subplots(figsize=(7.16, 3.45))
    fig.subplots_adjust(left=0.005, right=0.995, top=0.99, bottom=0.01)
    ax.set_xlim(0, 100)
    ax.set_ylim(0, 58)
    ax.axis("off")

    # Zone Containers
    draw_box(ax, 0.4, 15.5, 22.4, 41.5, fc=PAL["gray_lt"], ec=PAL["gray"],
             lw=0.85, ls="--", rounding=1.1, zorder=1)
    ax.text(11.6, 54.8, "Dual Sender Ingress", ha="center", va="center",
            fontsize=8.5, fontweight="bold", color=PAL["black"], zorder=4)

    draw_box(ax, 24.0, 15.5, 36.2, 41.5, fc=PAL["navy_lt"], ec=PAL["navy"],
             lw=1.05, ls="-", rounding=1.1, zorder=1)
    ax.text(42.1, 54.8, r"OpenFlow 1.3 SDN Fabric $G=(V,E)$",
            ha="center", va="center", fontsize=8.5, fontweight="bold",
            color=PAL["navy"], zorder=4)

    draw_box(ax, 61.4, 15.5, 38.2, 41.5, fc=PAL["teal_lt"], ec=PAL["teal"],
             lw=1.0, ls="-.", rounding=1.1, zorder=1)
    ax.text(80.5, 54.8, "COTS Wi-Fi APs & Wireless UEs",
            ha="center", va="center", fontsize=8.5, fontweight="bold",
            color=PAL["teal"], zorder=4)

    # LEFT: Black-Box Sender + VNF & Cooperative Sender
    draw_box(ax, 1.2, 43.2, 20.8, 9.2, fc=PAL["white"], ec=PAL["orange"],
             lw=0.95, ls="--", rounding=0.8, zorder=2)
    ax.text(11.6, 49.9, "Black-Box Sender", ha="center", va="center",
            fontsize=7.9, fontweight="bold", color=PAL["orange"], zorder=4)
    ax.text(11.6, 45.8, "Unmodified UDP\nMulticast (0 lag)", ha="center", va="center",
            fontsize=7.8, color=PAL["black"], linespacing=1.12, zorder=4)

    draw_box(ax, 1.2, 29.8, 20.8, 10.6, fc=PAL["orange_lt"], ec=PAL["orange"],
             lw=0.95, ls="--", rounding=0.8, zorder=2)
    ax.text(11.6, 36.8, "AL-FEC Layer-\nLabelling VNF", ha="center", va="center",
            fontsize=7.8, fontweight="bold", color=PAL["orange"], linespacing=1.10, zorder=4)
    ax.text(11.6, 31.8, r"Emits $R_{\max}$ layers", ha="center", va="center",
            fontsize=7.8, color=PAL["black"], zorder=4)
    draw_arrow(ax, (11.6, 43.2), (11.6, 40.5), color=PAL["orange"], lw=1.0, ls="--", mutation_scale=7.0)

    draw_box(ax, 1.2, 16.5, 20.8, 10.8, fc=PAL["sky_lt"], ec=PAL["navy"],
             lw=1.15, ls="-", rounding=0.8, zorder=2)
    ax.text(11.6, 24.8, "Cooperative Sender", ha="center", va="center",
            fontsize=7.9, fontweight="bold", color=PAL["navy"], zorder=4)
    ax.text(11.6, 19.8, "Native AL-FEC +\nSymbol Packing",
            ha="center", va="center", fontsize=7.8, color=PAL["black"], linespacing=1.15, zorder=4)

    # CENTER: OpenFlow 1.3 Switches Sw1..Sw7
    draw_box(ax, 24.9, 46.2, 34.4, 6.2, fc=PAL["white"], ec=PAL["navy"],
             lw=0.8, rounding=0.6, zorder=3)
    ax.text(42.1, 49.3,
            r"Post-order: $k_{\max}(v)=\max_c k_{\max}(c)$ (~16–20 CIDR)" + "\n" +
            r"Static $\mathtt{224.0.0.0/4}\rightarrow\mathrm{DROP}$",
            ha="center", va="center", fontsize=7.8, color=PAL["black"], linespacing=1.15, zorder=4)

    draw_box(ax, 24.9, 29.0, 6.6, 9.6, fc=PAL["white"], ec=PAL["navy"],
             lw=1.15, rounding=0.8, zorder=3)
    ax.text(28.2, 35.4, "Sw1", ha="center", va="center", fontsize=8.0, fontweight="bold", color=PAL["navy"], zorder=4)
    ax.text(28.2, 31.6, "Core", ha="center", va="center", fontsize=7.8, color=PAL["black"], zorder=4)

    draw_arrow(ax, (22.0, 34.8), (24.8, 34.8), color=PAL["orange"], lw=1.1, ls="--", mutation_scale=7.0)
    draw_arrow(ax, (22.0, 21.9), (24.8, 31.8), color=PAL["navy"], lw=1.2, ls="-", mutation_scale=7.0)

    draw_box(ax, 34.9, 36.6, 8.8, 8.2, fc=PAL["white"], ec=PAL["teal"],
             lw=1.0, ls="-", rounding=0.8, zorder=3)
    ax.text(39.3, 42.2, "Sw2", ha="center", va="center", fontsize=8.0, fontweight="bold", color=PAL["teal"], zorder=4)
    ax.text(39.3, 38.8, "Clean", ha="center", va="center", fontsize=7.8, color=PAL["black"], zorder=4)

    draw_box(ax, 34.9, 22.4, 8.8, 8.2, fc=PAL["white"], ec=PAL["orange"],
             lw=1.05, ls="--", rounding=0.8, zorder=3)
    ax.text(39.3, 28.0, "Sw3", ha="center", va="center", fontsize=8.0, fontweight="bold", color=PAL["orange"], zorder=4)
    ax.text(39.3, 24.6, "Noisy", ha="center", va="center", fontsize=7.8, color=PAL["black"], zorder=4)

    ax.plot([39.3, 39.3], [30.7, 36.5], ls=":", lw=1.0, color=PAL["gray"], zorder=2)

    draw_arrow(ax, (31.5, 35.2), (34.8, 40.4), color=PAL["teal"], lw=1.0, ls="-", mutation_scale=6.8)
    draw_arrow(ax, (31.5, 31.8), (34.8, 26.6), color=PAL["orange"], lw=1.7, ls="-", mutation_scale=7.5)

    draw_box(ax, 49.0, 36.2, 10.2, 9.0, fc=PAL["teal_lt"], ec=PAL["teal"],
             lw=1.0, ls="-", rounding=0.8, zorder=3)
    ax.text(54.1, 42.6, "Sw4..5", ha="center", va="center", fontsize=7.9, fontweight="bold", color=PAL["teal"], zorder=4)
    ax.text(54.1, 38.5, "OFPGT\n" + r"$k=2$", ha="center", va="center", fontsize=7.8, color=PAL["black"], linespacing=1.1, zorder=4)

    draw_box(ax, 49.0, 22.0, 10.2, 9.0, fc=PAL["orange_lt"], ec=PAL["orange"],
             lw=1.05, ls="--", rounding=0.8, zorder=3)
    ax.text(54.1, 28.4, "Sw6..7", ha="center", va="center", fontsize=7.9, fontweight="bold", color=PAL["orange"], zorder=4)
    ax.text(54.1, 24.3, "OFPGT\n" + r"$k=8$", ha="center", va="center", fontsize=7.8, color=PAL["black"], linespacing=1.1, zorder=4)

    draw_arrow(ax, (43.7, 40.7), (48.9, 40.7), color=PAL["teal"], lw=1.0, ls="-", mutation_scale=6.8)
    draw_arrow(ax, (43.7, 26.5), (48.9, 26.5), color=PAL["orange"], lw=1.7, ls="-", mutation_scale=7.5)

    ax.text(46.3, 41.8, "k=2", ha="center", va="bottom", fontsize=7.8, color=PAL["teal"], fontweight="bold", zorder=4)
    ax.text(46.3, 27.6, "k=8", ha="center", va="bottom", fontsize=7.8, color=PAL["orange"], fontweight="bold", zorder=4)

    draw_box(ax, 24.9, 16.5, 34.4, 4.2, fc=PAL["white"], ec=PAL["gray"],
             lw=0.75, rounding=0.6, zorder=3)
    ax.text(42.1, 18.6,
            r"AP-port $\mathrm{OFPGT\_ALL}$: $\Lambda_{i,n}\rightarrow\Lambda_{\mathrm{canon}}$",
            ha="center", va="center", fontsize=7.8, color=PAL["black"], zorder=4)

    # RIGHT: COTS Wi-Fi APs & UEs
    draw_box(ax, 62.2, 41.0, 17.6, 11.4, fc=PAL["white"], ec=PAL["teal"],
             lw=1.0, ls="-", rounding=0.8, zorder=3)
    ax.text(71.0, 50.0, "AP 1 (Clean)", ha="center", va="center", fontsize=7.9, fontweight="bold", color=PAL["teal"], zorder=4)
    ax.text(71.0, 44.5, "COTS IEEE 802.11 AP\nL2 Bridge (M2U Off)", ha="center", va="center",
            fontsize=7.6, color=PAL["black"], linespacing=1.15, zorder=4)

    draw_box(ax, 62.2, 16.4, 17.6, 11.4, fc=PAL["white"], ec=PAL["orange"],
             lw=1.05, ls="--", rounding=0.8, zorder=3)
    ax.text(71.0, 25.4, "AP 2..A (Noisy)", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["orange"], zorder=4)
    ax.text(71.0, 19.9, "COTS IEEE 802.11 AP\nL2 Bridge (M2U Off)", ha="center", va="center",
            fontsize=7.6, color=PAL["black"], linespacing=1.15, zorder=4)

    draw_arrow(ax, (59.2, 42.2), (62.1, 45.8), color=PAL["teal"], lw=1.0, mutation_scale=6.8)
    draw_arrow(ax, (59.2, 24.5), (62.1, 22.0), color=PAL["orange"], lw=1.7, mutation_scale=7.5)

    draw_box(ax, 62.2, 29.6, 36.6, 9.6, fc=PAL["sky_lt"], ec=PAL["navy"],
             lw=0.85, rounding=0.7, zorder=3)
    ax.text(80.5, 36.5,
            r"DSCP 32 $\rightarrow$ AC-VI (TXOP 3.008 ms) | 1x1 MC",
            ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["navy"], zorder=4)
    ax.text(80.5, 32.1,
            r"Reclaimed $\rightarrow$ MinstrelHt/HE $N{\times}N$ Unicast",
            ha="center", va="center", fontsize=7.8, color=PAL["black"], zorder=4)

    draw_box(ax, 82.0, 41.0, 16.8, 11.4, fc=PAL["white"], ec=PAL["purple"],
             lw=1.0, ls="-", rounding=0.8, zorder=3)
    ax.text(90.4, 50.0, "UEs (10–150+)", ha="center", va="center", fontsize=7.9, fontweight="bold", color=PAL["purple"], zorder=4)
    ax.text(90.4, 44.5, r"$p_{50}=\tau_{\mathrm{wire}}$ | Real-Time" + "\n" + r"$\mathrm{RS}_{256}$ / RaptorQ",
            ha="center", va="center", fontsize=7.8, color=PAL["black"], linespacing=1.15, zorder=4)

    draw_box(ax, 82.0, 16.4, 16.8, 11.4, fc=PAL["white"], ec=PAL["purple"],
             lw=1.0, ls="--", rounding=0.8, zorder=3)
    ax.text(90.4, 25.4, "UEs (10–150+)", ha="center", va="center", fontsize=7.9, fontweight="bold", color=PAL["purple"], zorder=4)
    ax.text(90.4, 19.9, "Zero-Hold | Real-Time\n" + r"$\mathrm{RS}_{256}$ / RaptorQ",
            ha="center", va="center", fontsize=7.8, color=PAL["black"], linespacing=1.15, zorder=4)

    draw_arrow(ax, (79.8, 46.7), (81.9, 46.7), color=PAL["teal"], lw=1.0, ls=":", mutation_scale=6.8)
    draw_arrow(ax, (79.8, 22.1), (81.9, 22.1), color=PAL["orange"], lw=1.4, ls=":", mutation_scale=7.5)

    # BOTTOM: Controller
    draw_box(ax, 23.2, 0.8, 53.6, 11.8, fc=PAL["purple_lt"], ec=PAL["purple"],
             lw=1.1, rounding=1.0, zorder=3)
    ax.text(50.0, 10.1, "Bx-SDN Controller & Guarded Conformal FEC Engine", ha="center", va="center",
            fontsize=8.2, fontweight="bold", color=PAL["black"], zorder=4)
    ax.text(50.0, 6.4, r"Wilks+Burst (4s/8s) | $O(S L_{\max})$ MCKP (20% floor)",
            ha="center", va="center", fontsize=7.8, color=PAL["black"], zorder=4)
    ax.text(50.0, 2.9, r"UDP :9100 ($K_{\mathrm{target}}=30$, soft-state) $\rightarrow$ MBB FlowMod",
            ha="center", va="center", fontsize=7.8, color=PAL["purple"], fontweight="bold", zorder=4)

    ax.plot([90.4, 90.4], [16.4, 6.2], color=PAL["purple"], lw=1.1, ls="-.", zorder=2)
    draw_arrow(ax, (90.4, 6.2), (76.9, 6.2), color=PAL["purple"], lw=1.1, ls="-.", mutation_scale=7.5)
    ax.text(89.6, 10.4, "UDP :9100\n14B/40B ET", ha="center", va="center",
            fontsize=7.8, fontweight="bold", color=PAL["purple"], linespacing=1.12,
            bbox=dict(boxstyle="round,pad=0.18", fc=PAL["white"], ec=PAL["purple"], lw=0.7), zorder=5)

    draw_arrow(ax, (42.1, 12.6), (42.1, 15.5), color=PAL["navy"], lw=1.2, mutation_scale=7.5)
    ax.text(43.2, 13.9, "MBB (<1 ms)", ha="left", va="center", fontsize=7.8, fontweight="bold", color=PAL["navy"], zorder=5)

    ax.plot([23.2, 11.6], [6.2, 6.2], color=PAL["navy"], lw=1.1, ls="--", zorder=2)
    draw_arrow(ax, (11.6, 6.2), (11.6, 16.4), color=PAL["navy"], lw=1.1, ls="--", mutation_scale=7.5)
    ax.text(11.6, 10.4, "Northbound Cap\n(UDP :9102)", ha="center", va="center",
            fontsize=7.8, fontweight="bold", color=PAL["navy"], linespacing=1.12,
            bbox=dict(boxstyle="round,pad=0.18", fc=PAL["white"], ec=PAL["navy"], lw=0.7), zorder=5)

    save_fig(fig, "fig_j1_1_system_architecture")


# =============================================================================
# FIGURE 2: WIRE PROTOCOL & MASKABLE CUMULATIVE CIDR ADDRESSING (7.16 x 3.75 in)
# =============================================================================
def build_fig2_wire_and_cidr():
    fig = plt.figure(figsize=(7.16, 3.75))
    fig.subplots_adjust(left=0.005, right=0.995, top=0.99, bottom=0.01)
    gs = fig.add_gridspec(2, 1, height_ratios=[1.02, 1.12], hspace=0.16)

    # PANEL (a)
    ax_a = fig.add_subplot(gs[0, 0])
    ax_a.set_xlim(0, 100)
    ax_a.set_ylim(0, 39)
    ax_a.axis("off")

    draw_box(ax_a, 0.3, 0.3, 99.4, 38.4, fc=PAL["gray_lt"], ec=PAL["gray"], lw=0.8, rounding=1.0, zorder=1)
    ax_a.text(1.8, 36.2, "(a) Dual-Codec AL-FEC Wire Framing & Coalesced Symbol Packing",
              ha="left", va="center", fontsize=8.8, fontweight="bold", color=PAL["black"], zorder=4)

    ax_a.text(2.0, 32.1, r"Systematic Source UDP Packet (0 ms hold, $p_{50}=\tau_{\mathrm{wire}}$)",
              ha="left", va="center", fontsize=8.0, fontweight="bold", color=PAL["navy"], zorder=4)

    y_src, h_pkt = 25.8, 4.4
    draw_rect(ax_a, 2.0, y_src, 21.0, h_pkt, fc=PAL["sky_lt"], ec=PAL["navy"], lw=0.95)
    ax_a.text(12.5, y_src + 2.2, "IP/UDP (DSCP 32)", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["navy"])

    draw_rect(ax_a, 23.0, y_src, 49.0, h_pkt, fc=PAL["white"], ec=PAL["black"], lw=0.95)
    ax_a.text(47.5, y_src + 2.2, r"Unpadded Native ADU ($L_k$, bytes)", ha="center", va="center", fontsize=7.9, color=PAL["black"])

    draw_rect(ax_a, 72.0, y_src, 26.0, h_pkt, fc=PAL["teal_lt"], ec=PAL["teal"], lw=1.0)
    ax_a.text(85.0, y_src + 2.2, "4 B Source Trailer", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["teal"])

    y_z1, h_z = 20.5, 3.4
    ax_a.plot([72.0, 34.0], [y_src, y_z1 + h_z], ls=":", lw=0.8, color=PAL["teal"])
    ax_a.plot([98.0, 98.0], [y_src, y_z1 + h_z], ls=":", lw=0.8, color=PAL["teal"])

    src_fields = [
        (34.0, 16.0, "SBN (16b)", PAL["teal_lt"], PAL["teal"]),
        (50.0, 16.0, "ESI (12b)", PAL["white"], PAL["teal"]),
        (66.0, 17.5, "codec_id (2b)", PAL["amber_lt"], PAL["orange"]),
        (83.5, 14.5, "flags (2b)", PAL["white"], PAL["teal"]),
    ]
    for fx, fw, flbl, ffc, fec in src_fields:
        draw_rect(ax_a, fx, y_z1, fw, h_z, fc=ffc, ec=fec, lw=0.85)
        ax_a.text(fx + fw / 2.0, y_z1 + h_z / 2.0, flbl, ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["black"])

    ax_a.text(2.0, 17.0,
              r"Coalesced Repair UDP Packet — Real-Time Codec Selection via 2-bit $\mathrm{codec\_id}$ ($\Delta\mathrm{TCAM}=0$)",
              ha="left", va="center", fontsize=7.9, fontweight="bold", color=PAL["orange"], zorder=4)

    y_rep = 10.8
    draw_rect(ax_a, 2.0, y_rep, 25.0, h_pkt, fc=PAL["sky_lt"], ec=PAL["navy"], lw=0.95)
    ax_a.text(14.5, y_rep + 2.2, "IP/UDP (Layer Src IP)", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["navy"])

    draw_rect(ax_a, 27.0, y_rep, 31.0, h_pkt, fc=PAL["orange_lt"], ec=PAL["orange"], lw=1.0)
    ax_a.text(42.5, y_rep + 2.2, "8 B Repair Header (64b)", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["orange"])

    draw_rect(ax_a, 58.0, y_rep, 40.0, h_pkt, fc=PAL["white"], ec=PAL["black"], lw=0.95)
    for k_seg in range(1, 4):
        sx = 58.0 + k_seg * 10.0
        ax_a.plot([sx, sx], [y_rep, y_rep + h_pkt], ls="--", lw=0.6, color=PAL["gray"])
    ax_a.text(78.0, y_rep + 2.2, r"$m_{\mathrm{pack}} \times S_{\mathrm{sym}}$ Repair Symbols",
              ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["black"],
              bbox=dict(boxstyle="round,pad=0.10", fc=PAL["white"], ec="none"))

    y_z2 = 5.2
    ax_a.plot([27.0, 2.0],  [y_rep, y_z2 + h_z], ls=":", lw=0.8, color=PAL["orange"])
    ax_a.plot([58.0, 98.0], [y_rep, y_z2 + h_z], ls=":", lw=0.8, color=PAL["orange"])

    rep_fields = [
        (2.0,  14.5, "SBN (16b)", PAL["orange_lt"], PAL["orange"]),
        (16.5, 14.5, "ESI (16b)", PAL["white"], PAL["orange"]),
        (31.0, 16.5, "K_sym (16b)", PAL["orange_lt"], PAL["orange"]),
        (47.5, 17.5, "codec_id (2b)", PAL["amber_lt"], PAL["red"]),
        (65.0, 16.0, "m_pack (6b)", PAL["white"], PAL["orange"]),
        (81.0, 17.0, "sym_B (8b)", PAL["orange_lt"], PAL["orange"]),
    ]
    for fx, fw, flbl, ffc, fec in rep_fields:
        draw_rect(ax_a, fx, y_z2, fw, h_z, fc=ffc, ec=fec, lw=0.85)
        ax_a.text(fx + fw / 2.0, y_z2 + h_z / 2.0, flbl, ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["black"])

    ax_a.text(50.0, 2.3,
              r"$\mathrm{codec\_id}$: 00 = Raw | 01 = $\mathrm{RS}_{256}$ ($N{\leq}255$) | 10 = RaptorQ (RFC 6330) — Fixed-symbol repair packing",
              ha="center", va="center", fontsize=7.8, color=PAL["black"], zorder=4)

    # PANEL (b)
    ax_b = fig.add_subplot(gs[1, 0])
    ax_b.set_xlim(0, 100)
    ax_b.set_ylim(0, 42)
    ax_b.axis("off")

    draw_box(ax_b, 0.3, 0.3, 99.4, 41.4, fc=PAL["gray_lt"], ec=PAL["gray"], lw=0.8, rounding=1.0, zorder=1)
    ax_b.text(1.8, 39.1, r"(b) Cumulative CIDR Layer Addressing ($W{=}32/128$) & $\mathrm{OFPGT\_ALL}$",
              ha="left", va="center", fontsize=8.8, fontweight="bold", color=PAL["black"], zorder=4)

    ax_b.text(2.0, 34.8, r"$\mathtt{IPV4\_SRC}$ ($\mathtt{10.254.}i\mathtt{.0{+}(n{-}1)}$) / $\mathtt{IPV6\_SRC}$ ($\mathtt{/120}$):",
              ha="left", va="center", fontsize=7.9, fontweight="bold", color=PAL["navy"], zorder=4)

    draw_rect(ax_b, 2.0, 28.2, 55.0, 4.6, fc=PAL["sky_lt"], ec=PAL["navy"], lw=1.0)
    ax_b.text(29.5, 30.5, r"Network Prefix ($W{-}b$ bits)", ha="center", va="center", fontsize=7.9, fontweight="bold", color=PAL["navy"])

    draw_rect(ax_b, 57.0, 28.2, 41.0, 4.6, fc=PAL["amber_lt"], ec=PAL["orange"], lw=1.0)
    ax_b.text(77.5, 30.5, r"Layer Bits ($b=\lceil\log_2(L_{\max}{+}1)\rceil$)", ha="center", va="center", fontsize=7.9, fontweight="bold", color=PAL["orange"])

    draw_box(ax_b, 2.0, 14.6, 46.5, 11.8, fc=PAL["white"], ec=PAL["navy"], lw=0.9, rounding=0.7, zorder=2)
    ax_b.text(25.25, 24.1, r"$\kappa=6$ (layers $1..6$, $\mathtt{0b000..101}$)", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["black"], zorder=4)
    draw_box(ax_b, 3.2, 16.0, 21.5, 5.4, fc=PAL["sky_lt"], ec=PAL["navy"], lw=0.85, rounding=0.5, zorder=3)
    ax_b.text(13.95, 18.7, r"$\mathtt{10.254.}i\mathtt{.0/30}$" + "\n(0..3)", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["navy"], linespacing=1.08, zorder=4)
    draw_box(ax_b, 26.0, 16.0, 21.3, 5.4, fc=PAL["amber_lt"], ec=PAL["orange"], lw=0.85, ls="--", rounding=0.5, zorder=3)
    ax_b.text(36.65, 18.7, r"$\mathtt{10.254.}i\mathtt{.4/31}$" + "\n(4..5)", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["orange"], linespacing=1.08, zorder=4)

    draw_box(ax_b, 2.0, 1.8, 46.5, 11.4, fc=PAL["white"], ec=PAL["purple"], lw=0.9, rounding=0.7, zorder=2)
    ax_b.text(25.25, 11.0, "TCAM & Reordering Immunity", ha="center", va="center", fontsize=7.9, fontweight="bold", color=PAL["purple"], zorder=4)
    ax_b.text(25.25, 5.6,
              r"$O(d_{\mathrm{out}}\log L_{\max})$ rules (~16–20 CIDR)" + "\n" +
              r"$\mathtt{224.0.0.0/4}\rightarrow\mathrm{DROP}$ | (SBN, ESI, cid)",
              ha="center", va="center", fontsize=7.8, color=PAL["black"], linespacing=1.22, zorder=4)

    draw_box(ax_b, 50.0, 1.8, 48.0, 24.6, fc=PAL["white"], ec=PAL["teal"], lw=0.95, rounding=0.8, zorder=2)
    ax_b.text(74.0, 24.2, r"$\mathrm{OFPGT\_ALL}$ Transit-First Split", ha="center", va="center", fontsize=8.0, fontweight="bold", color=PAL["teal"], zorder=4)

    draw_box(ax_b, 51.2, 10.6, 12.6, 7.0, fc=PAL["sky_lt"], ec=PAL["navy"], lw=0.9, rounding=0.6, zorder=3)
    ax_b.text(57.5, 14.1, "Match\n" + r"$\Lambda_{i,n}$", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["navy"], linespacing=1.12, zorder=4)

    draw_box(ax_b, 67.0, 14.8, 29.6, 6.8, fc=PAL["sky_lt"], ec=PAL["navy"], lw=0.9, ls="-", rounding=0.6, zorder=3)
    ax_b.text(81.8, 18.2, "Bucket 1: Transit\n" + r"Fwd $\Lambda_{i,n}$ unmodified", ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["navy"], linespacing=1.12, zorder=4)

    draw_box(ax_b, 67.0, 3.4, 29.6, 9.6, fc=PAL["teal_lt"], ec=PAL["teal"], lw=0.95, ls="--", rounding=0.6, zorder=3)
    ax_b.text(81.8, 8.2, r"Bucket 2: AP ($\chi_{\mathrm{rw}}{=}1$)" + "\n" + r"Set $\Lambda_{\mathrm{canon}}$, Out($p_{\mathrm{eg}}$)",
              ha="center", va="center", fontsize=7.8, fontweight="bold", color=PAL["teal"], linespacing=1.18, zorder=4)

    draw_arrow(ax_b, (63.8, 15.2), (66.9, 18.2), color=PAL["navy"], lw=1.05, ls="-", mutation_scale=7.0)
    draw_arrow(ax_b, (63.8, 12.8), (66.9, 8.2), color=PAL["teal"], lw=1.05, ls="--", mutation_scale=7.0)

    save_fig(fig, "fig_j1_2_wire_protocol_and_cidr")


# =============================================================================
# FIGURE 11: PHYSICAL HARDWARE TESTBED ARCHITECTURE & BENCH PANEL (7.16 x 2.75)
# =============================================================================
def build_fig10_hw_testbed():
    fig = plt.figure(figsize=(7.16, 2.75))
    fig.subplots_adjust(left=0.005, right=0.995, top=0.985, bottom=0.015)
    gs = fig.add_gridspec(1, 2, width_ratios=[1.82, 1.0], wspace=0.03)

    # --- Panel (a): Physical Testbed Architecture (~64%) ---
    ax = fig.add_subplot(gs[0, 0])
    ax.set_xlim(0, 100)
    ax.set_ylim(0, 62)
    ax.axis("off")

    draw_box(ax, 0.3, 0.4, 99.4, 61.2, fc=PAL["white"], ec=PAL["gray"], lw=0.8, rounding=1.0, zorder=0)
    ax.text(50.0, 59.0, "(a) Bx-SDN Physical Testbed Architecture",
            ha="center", va="center", fontsize=8.6, fontweight="bold", color=PAL["black"], zorder=5)

    # Ubuntu 24.04 x86 Host (Docker & UHD)
    draw_box(ax, 1.2, 6.4, 33.6, 50.4, fc=PAL["navy_lt"], ec=PAL["navy"], lw=1.0, rounding=0.9, zorder=1)
    ax.text(18.0, 53.7, "Ubuntu 24.04 x86 Host\n(Docker & UHD)", ha="center", va="center",
            fontsize=6.8, fontweight="bold", color=PAL["navy"], linespacing=1.08, zorder=4)

    draw_box(ax, 2.2, 42.6, 31.6, 7.6, fc=PAL["white"], ec=PAL["navy"], lw=0.85, rounding=0.6, zorder=2)
    ax.text(18.0, 46.4, "C++17 Tx / FEC Labeller\n(AVX2 RS-256 & RaptorQ)",
            ha="center", va="center", fontsize=6.6, color=PAL["black"], linespacing=1.12, zorder=4)

    draw_box(ax, 2.2, 34.0, 31.6, 6.6, fc=PAL["sky_lt"], ec=PAL["navy"], lw=0.9, rounding=0.6, zorder=2)
    ax.text(18.0, 37.3, "Open vSwitch 3.3 (OpenFlow 1.3)",
            ha="center", va="center", fontsize=6.7, fontweight="bold", color=PAL["navy"], zorder=4)

    draw_box(ax, 2.2, 24.4, 31.6, 7.6, fc=PAL["purple_lt"], ec=PAL["purple"], lw=0.85, rounding=0.6, zorder=2)
    ax.text(18.0, 28.2, "OS-Ken Bx-SDN Controller\n& C++17 Policy CG-QC Core",
            ha="center", va="center", fontsize=6.6, fontweight="bold", color=PAL["purple"], linespacing=1.12, zorder=4)

    draw_box(ax, 2.2, 15.6, 14.8, 6.8, fc=PAL["white"], ec=PAL["gray"], lw=0.8, ls="--", rounding=0.5, zorder=2)
    ax.text(9.6, 19.0, "Chrony NTP\n(11.0.0.1)", ha="center", va="center",
            fontsize=6.4, color=PAL["black"], linespacing=1.08, zorder=4)

    draw_box(ax, 18.0, 15.6, 15.8, 6.8, fc=PAL["white"], ec=PAL["purple"], lw=0.8, rounding=0.5, zorder=2)
    ax.text(25.9, 19.0, "UDP :9100\nTelemetry", ha="center", va="center",
            fontsize=6.4, color=PAL["black"], linespacing=1.08, zorder=4)

    draw_box(ax, 2.2, 7.4, 31.6, 6.8, fc=PAL["orange_lt"], ec=PAL["orange"], lw=0.85, ls="--", rounding=0.6, zorder=2)
    ax.text(18.0, 10.8, "UHD C++17 CTMC AWGN\nGenerator (UDP :9105)",
            ha="center", va="center", fontsize=6.4, fontweight="bold", color=PAL["orange"], linespacing=1.10, zorder=4)

    draw_arrow(ax, (18.0, 42.6), (18.0, 40.7), color=PAL["navy"], lw=0.95, mutation_scale=6.5)
    draw_arrow(ax, (18.0, 32.0), (18.0, 33.9), color=PAL["purple"], lw=0.95, mutation_scale=6.5)

    # Middle-Top: Netgear R7000 COTS AP
    draw_box(ax, 44.8, 32.8, 21.2, 22.6, fc=PAL["teal_lt"], ec=PAL["teal"], lw=1.0, rounding=0.9, zorder=2)
    ax.text(55.4, 52.2, "Netgear R7000\nCOTS AP", ha="center", va="center",
            fontsize=7.3, fontweight="bold", color=PAL["teal"], linespacing=1.1, zorder=4)
    ax.text(55.4, 41.4, "10.0.0.10\n802.11ac Ch 48\n(5240 MHz)\nL2 Bridge | M2U Off",
            ha="center", va="center", fontsize=6.6, color=PAL["black"], linespacing=1.18, zorder=4)

    # Middle-Bottom: USRP B210 SDR Interferer
    draw_box(ax, 44.8, 7.2, 21.2, 16.4, fc=PAL["orange_lt"], ec=PAL["orange"], lw=1.0, ls="--", rounding=0.9, zorder=2)
    ax.text(55.4, 20.8, "USRP B210 SDR", ha="center", va="center",
            fontsize=7.3, fontweight="bold", color=PAL["orange"], zorder=4)
    ax.text(55.4, 13.0, "28 MS/s, +15 MHz LO\n2-State CTMC AWGN\nRadiated on Ch 48",
            ha="center", va="center", fontsize=6.5, color=PAL["black"], linespacing=1.18, zorder=4)

    # Right: 25x Raspberry Pi 3B+ Wireless UEs
    draw_box(ax, 73.0, 11.4, 26.0, 44.0, fc=PAL["purple_lt"], ec=PAL["purple"], lw=1.0, rounding=0.9, zorder=2)
    ax.text(86.0, 52.0, "25x Raspberry Pi 3B+\nWireless UEs", ha="center", va="center",
            fontsize=7.2, fontweight="bold", color=PAL["purple"], linespacing=1.1, zorder=4)
    draw_box(ax, 73.8, 12.8, 24.4, 34.6, fc=PAL["white"], ec=PAL["purple"], lw=0.75, rounding=0.6, zorder=3)
    ax.text(86.0, 30.1,
            "ARM Cortex-A53 NEON\n"
            "AL-FEC Decoder +\n"
            "iPerf3 TCP Client\n"
            "Wi-Fi: 10.0.0.41..65\n"
            "In-Band 14/40 B\n"
            "ET-UDP (:9100)",
            ha="center", va="center", fontsize=6.35, color=PAL["black"], linespacing=1.32, zorder=4)

    # Links & Arrows
    # 1. OVS -> AP (Ethernet 10.0.0.0/24)
    draw_arrow(ax, (33.8, 37.3), (44.7, 41.2), color=PAL["navy"], lw=1.3, mutation_scale=6.8)
    ax.text(39.8, 43.0, "10.0.0.0/24\nDSCP 32", ha="center", va="bottom",
            fontsize=6.0, fontweight="bold", color=PAL["navy"], linespacing=1.08,
            bbox=dict(boxstyle="square,pad=0.10", fc=PAL["white"], ec="none", alpha=0.95), zorder=5)

    # 2. AP -> 25x RPi UEs (802.11ac Wireless)
    draw_arrow(ax, (66.0, 43.8), (72.9, 43.8), color=PAL["teal"], lw=1.3, mutation_scale=6.8)
    ax.text(69.45, 45.2, "Ch 48\nMC+UC", ha="center", va="bottom",
            fontsize=6.1, fontweight="bold", color=PAL["teal"], linespacing=1.05,
            bbox=dict(boxstyle="square,pad=0.06", fc=PAL["white"], ec="none", alpha=0.92), zorder=5)

    # 3. Host UHD -> USRP B210
    draw_arrow(ax, (33.8, 10.9), (44.7, 13.5), color=PAL["orange"], lw=1.1, ls="--", mutation_scale=6.5)
    ax.text(39.8, 13.6, "USB3", ha="center", va="bottom", fontsize=6.1, fontweight="bold", color=PAL["orange"],
            bbox=dict(boxstyle="square,pad=0.06", fc=PAL["white"], ec="none", alpha=0.92), zorder=5)

    # 4. USRP B210 -> Wi-Fi Channel / UEs
    draw_arrow(ax, (66.0, 17.5), (72.9, 20.5), color=PAL["orange"], lw=1.15, ls="--", mutation_scale=6.5)
    ax.text(69.45, 20.6, "AWGN", ha="center", va="bottom", fontsize=6.1, fontweight="bold", color=PAL["orange"],
            bbox=dict(boxstyle="square,pad=0.06", fc=PAL["white"], ec="none", alpha=0.92), zorder=5)

    # 5. In-band ET-UDP Feedback (RPi -> :9100 through clear horizontal corridor y=27.8 above USRP B210)
    ax.plot([73.0, 39.2, 39.2, 33.8], [27.8, 27.8, 19.5, 19.5],
            ls="-.", lw=1.05, color=PAL["purple"], zorder=3)
    draw_arrow(ax, (34.4, 19.5), (33.8, 19.5), color=PAL["purple"], lw=1.05, ls="-.", mutation_scale=6.2)
    ax.text(55.4, 28.4, "ET-UDP :9100", ha="center", va="bottom",
            fontsize=6.4, fontweight="bold", color=PAL["purple"],
            bbox=dict(boxstyle="square,pad=0.08", fc=PAL["white"], ec="none", alpha=0.92), zorder=5)

    # 6. Out-of-band Ethernet Management / NTP (route via left edge to avoid UHD box)
    ax.plot([2.2, 0.7, 0.7, 86.0], [19.5, 19.5, 3.0, 3.0], ls=":", lw=1.05, color=PAL["gray"], zorder=2)
    draw_arrow(ax, (86.0, 3.0), (86.0, 11.3), color=PAL["gray"], lw=1.05, ls=":", mutation_scale=6.5)
    ax.text(50.5, 3.4, "Out-of-Band Ethernet 11.0.0.41..65 (Chrony NTP & Management)",
            ha="center", va="bottom", fontsize=6.3, fontweight="bold", color=PAL["gray"],
            bbox=dict(boxstyle="square,pad=0.08", fc=PAL["white"], ec="none", alpha=0.92), zorder=5)

    # --- Panel (b): Laboratory Testbed Photograph (~36%) ---
    ax_b = fig.add_subplot(gs[0, 1])
    ax_b.set_xlim(0, 100)
    ax_b.set_ylim(0, 62)
    ax_b.axis("off")

    draw_box(ax_b, 0.5, 0.4, 99.0, 61.2, fc="#F7F9FC", ec=PAL["gray"], lw=0.85, rounding=1.0, zorder=0)
    # Subtle architectural grid inside photograph placeholder
    for gx in range(10, 95, 10):
        ax_b.plot([gx, gx], [3.5, 55.0], lw=0.45, color="#DDE4EC", zorder=1)
    for gy in range(8, 55, 8):
        ax_b.plot([4.0, 96.0], [gy, gy], lw=0.45, color="#DDE4EC", zorder=1)

    draw_rect(ax_b, 4.0, 3.5, 92.0, 51.5, fc="none", ec=PAL["navy"], lw=0.9, ls="--", zorder=2)
    ax_b.text(50.0, 59.0, "(b) Laboratory Testbed Photograph",
              ha="center", va="center", fontsize=8.6, fontweight="bold", color=PAL["black"], zorder=5)

    ax_b.text(50.0, 30.0,
              "25x Raspberry Pi 3B+ Wireless Cohort,\n"
              "Netgear R7000 COTS AP (Ch 48, 5240 MHz),\n"
              "Ubuntu 24.04 OpenFlow 1.3 Host & USRP B210\n\n"
              "[Reserved for Final Multi-AP Bench Photograph]",
              ha="center", va="center", fontsize=7.5, color=PAL["black"], linespacing=1.42,
              bbox=dict(boxstyle="round,pad=0.45", fc=PAL["white"], ec=PAL["gray"], lw=0.7, alpha=0.92),
              zorder=4)

    save_fig(fig, "fig_j1_10_hw_testbed_diagram")


if __name__ == "__main__":
    build_fig1_architecture()
    build_fig2_wire_and_cidr()
    build_fig10_hw_testbed()
