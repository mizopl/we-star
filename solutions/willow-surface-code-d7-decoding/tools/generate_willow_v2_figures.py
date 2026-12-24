#!/usr/bin/env python3
"""Generates pure-monochrome Obsidian Dark/Light v2.0 figures for Willow d=7 decoding.

Outputs:
  - assets/fig1_willow_ablation_ladder_{dark,light}.svg (+ .svg & .png)
  - assets/fig2_willow_per_round_and_error_anatomy_{dark,light}.svg (+ .svg & .png)
  - assets/fig3_willow_negative_controls_and_falsifications_{dark,light}.svg (+ .svg & .png)
"""
from __future__ import annotations

import html
from pathlib import Path

PKG_DIR = Path(__file__).resolve().parent.parent
ASSETS = PKG_DIR / "assets"


def palette(dark: bool) -> dict[str, str]:
    if dark:
        return {
            "bg": "#0d1117",
            "panel": "#11161d",
            "box": "#151b23",
            "ink": "#f4f4f5",
            "mid": "#c9d1d9",
            "soft": "#9ca3af",
            "muted": "#6e7681",
            "axis": "#30363d",
            "rule": "#21262d",
            "grid": "#1c2128",
        }
    return {
        "bg": "#ffffff",
        "panel": "#fafafa",
        "box": "#ffffff",
        "ink": "#18181b",
        "mid": "#3f3f46",
        "soft": "#52525b",
        "muted": "#71717a",
        "axis": "#d4d4d8",
        "rule": "#e4e4e7",
        "grid": "#f1f5f9",
    }


def esc(s: str) -> str:
    return html.escape(s, quote=True)


def render_fig1(dark: bool) -> str:
    """8-stage strict 2-fold CV ablation ladder (1,300,000 scored shots)."""
    c = palette(dark)
    theme = "dark" if dark else "light"
    W, H = 780, 440

    rows = [
        ("PyMatching CorrMWPM (Static RL_OPT)", 2.2113, 0.0132, "0 labels", "base"),
        ("+ 10k-Block Spitz Covariance DEM", 2.1389, 0.0129, "0 labels", "base"),
        ("Tesseract A* Decoder (36.2k sub.)", 1.7964, 0.0690, "0 labels", "base"),
        ("Shipped Libra 100x (Google Anchor)", 1.7113, 0.0107, "0 labels · anchor", "anchor"),
        ("36-Matcher Free-Energy + Ancilla |2>", 1.7093, 0.0107, "0 labels", "hollow"),
        ("EBP Single-Pass (Temp.+Timelike)", 1.6841, 0.0106, "Unsup. DEM* (-2,174)", "hollow"),
        ("EBP 5-Config tanh-Margin Avg.", 1.6675, 0.0105, "Unsup. DEM* (-3,575)", "strong_hollow"),
        ("36-Matcher Neural+EM (MWPM)", 1.6640, 0.0105, "CV 3-seed (-4,200)", "mid"),
        ("Pure EBP Calibrated (No MWPM)", 1.6598, 0.0105, "CV 3-seed (-4,283)", "mid"),
        ("Log-Odds Fusion (5-Cfg EBP+MWPM)", 1.6012, 0.0102, "CV 3-seed (-10,085)", "hero"),
        ("Threshold Fallback (3-Cfg EBP->MWPM)", 1.5988, 0.0102, "CV 3-seed (-10,409)", "hero"),
        ("Ref: AlphaQubit 1 (Nature 2025, TPU)", 1.4300, 0.0300, "TPU 2e9 pretrain", "ref"),
    ]

    x_left, x_right = 248.0, 618.0
    v_min, v_max = 1.35, 2.30

    def sx(v: float) -> float:
        return x_left + (v - v_min) / (v_max - v_min) * (x_right - x_left)

    y_top, dy = 88.0, 26.0
    y_bot = y_top + (len(rows) - 1) * dy + 16.0

    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" font-family="\'JetBrains Mono\',\'SF Mono\',Menlo,Monaco,Consolas,monospace">',
        f'  <rect width="{W}" height="{H}" fill="{c["bg"]}"/>',
        f'  <text x="36" y="19" fill="{c["muted"]}" font-size="7.0" letter-spacing="0.10em">WILLOW d=7 SURFACE CODE · 1,300,000 SCORED SHOTS (STRICT 2-FOLD CV)</text>',
        f'  <text x="{W - 36}" y="19" fill="{c["muted"]}" font-size="7.0" letter-spacing="0.08em" text-anchor="end">ZENODO 13273331 · v2.0</text>',
        f'  <text x="36" y="38" fill="{c["ink"]}" font-family="\'Cormorant Garamond\',\'Georgia\',serif" font-style="italic" font-size="16.0" font-weight="600">Ablation Ladder: Static Matching to Hypergraph EBP + MWPM Fusion</text>',
        f'  <text x="36" y="52" fill="{c["soft"]}" font-size="7.3">Unsup.-DEM* 5-config EBP (1.6675e-3) cuts -3,575 errs vs Libra; EBP+MWPM fusion reaches 1.5988-1.6012e-3 (39-40% of Libra-to-AQ1 gap).</text>',
        f'  <line x1="36" y1="60" x2="{W - 36}" y2="60" stroke="{c["rule"]}" stroke-width="0.8"/>',
    ]

    # Grid & reference vertical lines
    for tick in (1.40, 1.50, 1.60, 1.70, 1.80, 1.90, 2.00, 2.10, 2.20, 2.30):
        tx = sx(tick)
        lines.append(f'  <line x1="{tx:.1f}" y1="74" x2="{tx:.1f}" y2="{y_bot:.1f}" stroke="{c["grid"]}" stroke-width="0.7"/>')
        lines.append(f'  <text x="{tx:.1f}" y="{y_bot + 13:.1f}" fill="{c["muted"]}" font-size="6.8" text-anchor="middle">{tick:.2f}</text>')

    # Vertical dashed guide at Libra (1.7113) and AlphaQubit 1 (1.43)
    lx_lib = sx(1.7113)
    lx_aq1 = sx(1.4300)
    lines.append(f'  <line x1="{lx_lib:.1f}" y1="72" x2="{lx_lib:.1f}" y2="{y_bot:.1f}" stroke="{c["soft"]}" stroke-width="0.9" stroke-dasharray="3,2.5"/>')
    lines.append(f'  <text x="{lx_lib:.1f}" y="70" fill="{c["soft"]}" font-size="6.3" text-anchor="middle">Libra 1.711</text>')
    lines.append(f'  <line x1="{lx_aq1:.1f}" y1="72" x2="{lx_aq1:.1f}" y2="{y_bot:.1f}" stroke="{c["muted"]}" stroke-width="0.85" stroke-dasharray="2,2.5"/>')
    lines.append(f'  <text x="{lx_aq1:.1f}" y="70" fill="{c["muted"]}" font-size="6.3" text-anchor="middle">AQ1 1.43</text>')

    # Horizontal axis baseline
    lines.append(f'  <line x1="{x_left:.1f}" y1="{y_bot:.1f}" x2="{x_right:.1f}" y2="{y_bot:.1f}" stroke="{c["axis"]}" stroke-width="0.9"/>')
    lines.append(f'  <text x="{(x_left + x_right)/2:.1f}" y="{y_bot + 26:.1f}" fill="{c["soft"]}" font-size="7.2" text-anchor="middle">Weighted WLS logical error per cycle ε_7 (× 10⁻³, 95% CI bars; lower is better)</text>')

    # Rows
    for idx, (label, val, ci, tag, kind) in enumerate(rows):
        y = y_top + idx * dy
        if idx % 2 == 1:
            lines.append(f'  <rect x="36" y="{y - 11:.1f}" width="708" height="22" fill="{c["panel"]}" opacity="0.55"/>')

        is_bold = kind in ("hero", "strong_hollow", "anchor")
        lbl_col = c["ink"] if is_bold else c["soft"]
        lbl_wt = ' font-weight="700"' if is_bold else ""
        lines.append(f'  <text x="{x_left - 10:.1f}" y="{y + 2.5:.1f}" fill="{lbl_col}" font-size="7.1"{lbl_wt} text-anchor="end">{esc(label)}</text>')

        vx = sx(val)
        x_lo = sx(max(v_min, val - ci))
        x_hi = sx(min(v_max, val + ci))

        # Horizontal thin track from value to right edge or bar from v_min
        bar_col = c["ink"] if kind == "hero" else (c["mid"] if kind in ("strong_hollow", "mid", "anchor") else c["muted"])
        sw_ci = "1.4" if kind == "hero" else "1.0"
        lines.append(f'  <line x1="{x_lo:.1f}" y1="{y:.1f}" x2="{x_hi:.1f}" y2="{y:.1f}" stroke="{bar_col}" stroke-width="{sw_ci}"/>')
        lines.append(f'  <line x1="{x_lo:.1f}" y1="{y - 3:.1f}" x2="{x_lo:.1f}" y2="{y + 3:.1f}" stroke="{bar_col}" stroke-width="0.9"/>')
        lines.append(f'  <line x1="{x_hi:.1f}" y1="{y - 3:.1f}" x2="{x_hi:.1f}" y2="{y + 3:.1f}" stroke="{bar_col}" stroke-width="0.9"/>')

        # Glyph encoding (pure monochrome Arbor/Obsidian grammar)
        if kind == "hero":
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="5.2" fill="none" stroke="{c["ink"]}" stroke-width="1.15"/>')
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="2.7" fill="{c["ink"]}"/>')
        elif kind == "strong_hollow":
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="4.5" fill="{c["bg"]}" stroke="{c["ink"]}" stroke-width="1.35"/>')
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="1.4" fill="{c["ink"]}"/>')
        elif kind == "hollow":
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="3.6" fill="{c["bg"]}" stroke="{c["mid"]}" stroke-width="1.15"/>')
        elif kind == "anchor":
            lines.append(f'  <rect x="{vx - 3.3:.1f}" y="{y - 3.3:.1f}" width="6.6" height="6.6" fill="{c["bg"]}" stroke="{c["ink"]}" stroke-width="1.25"/>')
        elif kind == "ref":
            lines.append(f'  <polygon points="{vx:.1f},{y - 4.2:.1f} {vx + 4.2:.1f},{y:.1f} {vx:.1f},{y + 4.2:.1f} {vx - 4.2:.1f},{y:.1f}" fill="none" stroke="{c["soft"]}" stroke-width="1.15"/>')
        else:
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="3.1" fill="{bar_col}"/>')

        # Right-side exact value + annotation
        lines.append(f'  <text x="{x_right + 10:.1f}" y="{y + 2.5:.1f}" fill="{lbl_col}" font-size="7.1"{lbl_wt}>{val:.4f}</text>')
        lines.append(f'  <text x="{x_right + 48:.1f}" y="{y + 2.5:.1f}" fill="{c["muted"]}" font-size="6.4">{esc(tag)}</text>')

    # Legend + footer
    lines.append(f'  <line x1="36" y1="{H - 22}" x2="{W - 36}" y2="{H - 22}" stroke="{c["rule"]}" stroke-width="0.7"/>')
    lines.append(f'  <text x="36" y="{H - 9}" fill="{c["muted"]}" font-size="6.3">◎ EBP+MWPM fusion · ○ Unsup. DEM (*scalars on 10% Even val; Fold 0 Odd: fusion=1.5986, 5-cfg EBP=1.6686) · □ Libra · ◇ AlphaQubit 1.</text>')
    lines.append(f'  <text x="{W - 36}" y="{H - 9}" fill="{c["muted"]}" font-size="6.7" text-anchor="end">mizopl/we-star · mono {theme}</text>')
    lines.append("</svg>")
    return "\n".join(lines) + "\n"


def render_fig2(dark: bool) -> str:
    """Pure-monochrome Figure 2: Per-round Log-Odds Fusion error deltas vs Libra + Seed/Fold stability & 36-matcher anatomy."""
    c = palette(dark)
    theme = "dark" if dark else "light"
    W, H = 780, 420

    rounds = [10, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250]
    dx = [+13, -69, -161, -348, -278, -255, -294, -274, -464, -624, -398, -678, -445]
    dz = [-7, -200, -134, -228, -726, -190, -356, -547, -596, -690, -1004, -562, -570]

    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" font-family="\'JetBrains Mono\',\'SF Mono\',Menlo,Monaco,Consolas,monospace">',
        f'  <rect width="{W}" height="{H}" fill="{c["bg"]}"/>',
        f'  <text x="36" y="19" fill="{c["muted"]}" font-size="7.0" letter-spacing="0.10em">WILLOW d=7 · PER-ROUND ERROR REDUCTIONS &amp; STABILITY (1.3M SHOTS)</text>',
        f'  <text x="{W - 36}" y="19" fill="{c["muted"]}" font-size="7.0" letter-spacing="0.08em" text-anchor="end">ZENODO 13273331 · v2.0</text>',
        f'  <text x="36" y="38" fill="{c["ink"]}" font-family="\'Cormorant Garamond\',\'Georgia\',serif" font-style="italic" font-size="16.0" font-weight="600">Per-Round Gains Over Libra, Seed/Fold Stability &amp; Error Anatomy</text>',
        f'  <text x="36" y="52" fill="{c["soft"]}" font-size="7.3">Log-odds fusion beats shipped 100x Libra on 25/26 runs (-4,275 X, -5,810 Z = -10,085 errs); largest drops occur in high-drift Z runs.</text>',
        f'  <line x1="36" y1="60" x2="{W - 36}" y2="60" stroke="{c["rule"]}" stroke-width="0.8"/>',
    ]

    # === PANEL A (Left): Per-round deltas ===
    px1, py1, pw1, ph1 = 36.0, 72.0, 412.0, 314.0
    lines.append(f'  <rect x="{px1}" y="{py1}" width="{pw1}" height="{ph1}" rx="4" fill="{c["panel"]}" stroke="{c["axis"]}" stroke-width="0.85"/>')
    lines.append(f'  <text x="{px1 + 12}" y="{py1 + 17}" fill="{c["ink"]}" font-size="7.4" font-weight="700">A. ERROR DELTA PER 50k-SHOT RUN (FUSION - LIBRA)</text>')
    lines.append(f'  <text x="{px1 + 12}" y="{py1 + 29}" fill="{c["muted"]}" font-size="6.3">Negative = fewer errors (5-config EBP + 36-matcher MWPM log-odds fusion)</text>')

    ax_l, ax_r = px1 + 44.0, px1 + pw1 - 14.0
    ay_t, ay_b = py1 + 42.0, py1 + 266.0
    v_top, v_bot = 100.0, -1100.0

    def sy(v: float) -> float:
        return ay_t + (v_top - v) / (v_top - v_bot) * (ay_b - ay_t)

    y0 = sy(0.0)
    for tick in (0, -200, -400, -600, -800, -1000):
        ty = sy(float(tick))
        sw = "1.0" if tick == 0 else "0.65"
        sc = c["ink"] if tick == 0 else c["grid"]
        lines.append(f'  <line x1="{ax_l:.1f}" y1="{ty:.1f}" x2="{ax_r:.1f}" y2="{ty:.1f}" stroke="{sc}" stroke-width="{sw}"/>')
        lines.append(f'  <text x="{ax_l - 6:.1f}" y="{ty + 2.5:.1f}" fill="{c["muted"]}" font-size="6.2" text-anchor="end">{tick:+d}</text>')

    step = (ax_r - ax_l) / len(rounds)
    bw = 8.2
    for i, (r, vx, vz) in enumerate(zip(rounds, dx, dz)):
        cx = ax_l + (i + 0.5) * step
        # X bar (left): outlined light/hollow bar
        yx = sy(float(vx))
        rx_y = min(y0, yx)
        rx_h = max(1.2, abs(yx - y0))
        lines.append(f'  <rect x="{cx - bw - 1.0:.1f}" y="{rx_y:.1f}" width="{bw:.1f}" height="{rx_h:.1f}" rx="1" fill="{c["bg"]}" stroke="{c["ink"]}" stroke-width="0.95"/>')
        # Z bar (right): solid ink bar
        yz = sy(float(vz))
        rz_y = min(y0, yz)
        rz_h = max(1.2, abs(yz - y0))
        lines.append(f'  <rect x="{cx + 1.0:.1f}" y="{rz_y:.1f}" width="{bw:.1f}" height="{rz_h:.1f}" rx="1" fill="{c["ink"]}" opacity="0.86"/>')
        # Round label
        lines.append(f'  <text x="{cx:.1f}" y="{ay_b + 12:.1f}" fill="{c["soft"]}" font-size="6.2" text-anchor="middle">{r}</text>')

    # Callout annotations for peak drift runs
    cx_90 = ax_l + 4.5 * step + 5.0
    cx_210 = ax_l + 10.5 * step + 5.0
    lines.append(f'  <text x="{cx_90:.1f}" y="{sy(-726) + 10:.1f}" fill="{c["ink"]}" font-size="6.1" font-weight="700" text-anchor="middle">Z/r90: -726</text>')
    lines.append(f'  <text x="{cx_210:.1f}" y="{sy(-1004) + 10:.1f}" fill="{c["ink"]}" font-size="6.1" font-weight="700" text-anchor="middle">Z/r210: -1,004</text>')

    lines.append(f'  <text x="{(ax_l + ax_r)/2:.1f}" y="{ay_b + 25:.1f}" fill="{c["muted"]}" font-size="6.4" text-anchor="middle">Surface-code memory rounds r (50,000 shots per run)</text>')
    # Inline monochrome legend inside Panel A bottom-left
    lg_x, lg_y = ax_l + 4.0, py1 + 299.0
    lines.append(f'  <rect x="{lg_x:.1f}" y="{lg_y - 6.5:.1f}" width="7.5" height="7.5" rx="1" fill="{c["bg"]}" stroke="{c["ink"]}" stroke-width="0.95"/>')
    lines.append(f'  <text x="{lg_x + 11:.1f}" y="{lg_y:.1f}" fill="{c["soft"]}" font-size="6.3">X basis (-4,275 errs; 12/13 runs)</text>')
    lines.append(f'  <rect x="{lg_x + 178:.1f}" y="{lg_y - 6.5:.1f}" width="7.5" height="7.5" rx="1" fill="{c["ink"]}" opacity="0.86"/>')
    lines.append(f'  <text x="{lg_x + 189:.1f}" y="{lg_y:.1f}" fill="{c["soft"]}" font-size="6.3">Z basis (-5,810 errs; 13/13 runs)</text>')

    # === PANEL B1 (Top-Right): Seed & Fold Stability ===
    px2, py2, pw2, ph2 = 460.0, 72.0, 284.0, 184.0
    lines.append(f'  <rect x="{px2}" y="{py2}" width="{pw2}" height="{ph2}" rx="4" fill="{c["panel"]}" stroke="{c["axis"]}" stroke-width="0.85"/>')
    lines.append(f'  <text x="{px2 + 12}" y="{py2 + 17}" fill="{c["ink"]}" font-size="7.3" font-weight="700">B1. SEED &amp; HOLDOUT STABILITY (ε_7 × 10⁻³)</text>')
    lines.append(f'  <text x="{px2 + 12}" y="{py2 + 29}" fill="{c["muted"]}" font-size="6.2">5-config EBP + 36-matcher MWPM log-odds fusion</text>')

    stab_rows = [
        ("Shipped Libra (Anchor)", 1.7113, "anchor"),
        ("Seed 101 (Full 1.3M)", 1.6021, "seed"),
        ("Seed 202 (Full 1.3M)", 1.6012, "seed"),
        ("Seed 303 (Full 1.3M)", 1.6014, "seed"),
        ("Fold 0 Odd (650k clean)", 1.5986, "fold"),
        ("1.17M Non-Val Holdout", 1.5998, "fold"),
        ("3-Seed Ensemble (1.3M)", 1.6012, "hero"),
    ]
    bx0, bx1 = px2 + 122.0, px2 + pw2 - 44.0
    bmin, bmax = 1.585, 1.725

    def sbx(v: float) -> float:
        return bx0 + (v - bmin) / (bmax - bmin) * (bx1 - bx0)

    for tick in (1.60, 1.64, 1.68, 1.72):
        tx = sbx(tick)
        lines.append(f'  <line x1="{tx:.1f}" y1="{py2 + 38}" x2="{tx:.1f}" y2="{py2 + 162}" stroke="{c["grid"]}" stroke-width="0.65"/>')
        lines.append(f'  <text x="{tx:.1f}" y="{py2 + 174}" fill="{c["muted"]}" font-size="6.0" text-anchor="middle">{tick:.2f}</text>')

    for i, (lbl, v, kind) in enumerate(stab_rows):
        y = py2 + 46 + i * 18.0
        vx = sbx(v)
        bold = kind in ("hero", "fold")
        col = c["ink"] if bold else c["soft"]
        wt = ' font-weight="700"' if kind == "hero" else ""
        lines.append(f'  <text x="{bx0 - 6:.1f}" y="{y + 2.2:.1f}" fill="{col}" font-size="6.2"{wt} text-anchor="end">{esc(lbl)}</text>')
        lines.append(f'  <line x1="{bx0:.1f}" y1="{y:.1f}" x2="{vx:.1f}" y2="{y:.1f}" stroke="{c["axis"] if kind == "seed" else col}" stroke-width="{"1.25" if kind == "hero" else "0.85"}"/>')
        if kind == "hero":
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="4.2" fill="none" stroke="{c["ink"]}" stroke-width="1.1"/>')
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="2.1" fill="{c["ink"]}"/>')
        elif kind == "anchor":
            lines.append(f'  <rect x="{vx - 2.8:.1f}" y="{y - 2.8:.1f}" width="5.6" height="5.6" fill="{c["bg"]}" stroke="{c["ink"]}" stroke-width="1.1"/>')
        elif kind == "fold":
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="3.0" fill="{c["bg"]}" stroke="{c["ink"]}" stroke-width="1.15"/>')
        else:
            lines.append(f'  <circle cx="{vx:.1f}" cy="{y:.1f}" r="2.4" fill="{c["soft"]}"/>')
        lines.append(f'  <text x="{bx1 + 6:.1f}" y="{y + 2.2:.1f}" fill="{col}" font-size="6.2"{wt}>{v:.4f}</text>')

    # === PANEL B2 (Bottom-Right): 36-Matcher Error Anatomy ===
    py3, ph3 = 266.0, 120.0
    lines.append(f'  <rect x="{px2}" y="{py3}" width="{pw2}" height="{ph3}" rx="4" fill="{c["panel"]}" stroke="{c["axis"]}" stroke-width="0.85"/>')
    lines.append(f'  <text x="{px2 + 12}" y="{py3 + 17}" fill="{c["ink"]}" font-size="7.3" font-weight="700">B2. 36-MATCHER ERROR ANATOMY (23,538 ERRS)</text>')
    lines.append(f'  <text x="{px2 + 12}" y="{py3 + 29}" fill="{c["muted"]}" font-size="6.1">200k Even subset (r=10, 50, 90, 210); why non-neural fusion floors</text>')

    bar_x, bar_y, bar_w, bar_h = px2 + 12.0, py3 + 39.0, pw2 - 24.0, 20.0
    w_nonun = bar_w * 0.8519
    w_un = bar_w - w_nonun - 2.0
    lines.append(f'  <rect x="{bar_x:.1f}" y="{bar_y:.1f}" width="{w_nonun:.1f}" height="{bar_h:.1f}" rx="2" fill="{c["ink"]}" opacity="0.86"/>')
    lines.append(f'  <rect x="{bar_x + w_nonun + 2.0:.1f}" y="{bar_y:.1f}" width="{w_un:.1f}" height="{bar_h:.1f}" rx="2" fill="{c["bg"]}" stroke="{c["ink"]}" stroke-width="1.05"/>')
    lines.append(f'  <text x="{bar_x + w_nonun/2:.1f}" y="{bar_y + 12.5:.1f}" fill="{c["bg"]}" font-size="6.6" font-weight="700" text-anchor="middle">85.19% non-unanimous (20,052)</text>')
    lines.append(f'  <text x="{bar_x + w_nonun + 2.0 + w_un/2:.1f}" y="{bar_y + 12.5:.1f}" fill="{c["ink"]}" font-size="6.1" font-weight="700" text-anchor="middle">14.8%</text>')

    lines.append(f'  <text x="{px2 + 12}" y="{py3 + 74}" fill="{c["soft"]}" font-size="6.1">• Non-unanimous (85.2%): correct logical class exists inside the</text>')
    lines.append(f'  <text x="{px2 + 18}" y="{py3 + 85}" fill="{c["soft"]}" font-size="6.1">36-matcher pool; limited by 1-bit shot labels without TPU scale.</text>')
    lines.append(f'  <text x="{px2 + 12}" y="{py3 + 100}" fill="{c["ink"]}" font-size="6.1">• Unanimous blind spots (14.8%, 3,486): 28% at r=10, 9.8% at r=210;</text>')
    lines.append(f'  <text x="{px2 + 18}" y="{py3 + 111}" fill="{c["muted"]}" font-size="6.1">high-weight correlated faults outside the 36-matcher candidate basin.</text>')

    # Footer
    lines.append(f'  <line x1="36" y1="{H - 22}" x2="{W - 36}" y2="{H - 22}" stroke="{c["rule"]}" stroke-width="0.7"/>')
    lines.append(f'  <text x="36" y="{H - 9}" fill="{c["muted"]}" font-size="6.5">3-seed spread: 1.6012-1.6021e-3 (Δ &lt; 0.001e-3) · Untouched Fold 0 Odd = 1.5986e-3 · XOR 0xFF data-readout invariance: 0/50,000 diffs.</text>')
    lines.append(f'  <text x="{W - 36}" y="{H - 9}" fill="{c["muted"]}" font-size="6.5" text-anchor="end">mizopl/we-star · mono {theme}</text>')
    lines.append("</svg>")
    return "\n".join(lines) + "\n"


def render_fig3(dark: bool) -> str:
    """Panel A: EBP vs MWPM orthogonality & saturation; Panel B: 5 documented falsifications incl. WillowAQ2FE."""
    c = palette(dark)
    theme = "dark" if dark else "light"
    W, H = 780, 410

    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" font-family="\'JetBrains Mono\',\'SF Mono\',Menlo,Monaco,Consolas,monospace">',
        f'  <rect width="{W}" height="{H}" fill="{c["bg"]}"/>',
        f'  <text x="36" y="19" fill="{c["muted"]}" font-size="7.0" letter-spacing="0.10em">WILLOW d=7 · COMPLEMENTARITY, SATURATION &amp; DOCUMENTED FALSIFICATIONS</text>',
        f'  <text x="{W - 36}" y="19" fill="{c["muted"]}" font-size="7.0" letter-spacing="0.08em" text-anchor="end">ABLATIONS &amp; NEGATIVE CONTROLS · v2.0</text>',
        f'  <text x="36" y="38" fill="{c["ink"]}" font-family="\'Cormorant Garamond\',\'Georgia\',serif" font-style="italic" font-size="16.0" font-weight="600">EBP ⊥ MWPM Orthogonality and Five Controlled Falsifications</text>',
        f'  <text x="36" y="52" fill="{c["soft"]}" font-size="7.3">Left: EBP+MWPM fusion cuts -5,885 (log-odds) to -6,209 (fallback) errs vs 36-matcher MWPM then saturates near 1.600e-3. Right: 5 rejected models.</text>',
        f'  <line x1="36" y1="60" x2="{W - 36}" y2="60" stroke="{c["rule"]}" stroke-width="0.8"/>',
    ]

    # === PANEL A (Left): Orthogonality & Saturation ===
    px1, py1, pw1, ph1 = 36.0, 72.0, 344.0, 304.0
    lines.append(f'  <rect x="{px1}" y="{py1}" width="{pw1}" height="{ph1}" rx="4" fill="{c["panel"]}" stroke="{c["axis"]}" stroke-width="0.85"/>')
    lines.append(f'  <text x="{px1 + 12}" y="{py1 + 17}" fill="{c["ink"]}" font-size="7.5" font-weight="700">A. EBP ⊥ MWPM ORTHOGONALITY &amp; ~1.600e-3 FLOOR</text>')
    lines.append(f'  <text x="{px1 + 12}" y="{py1 + 29}" fill="{c["muted"]}" font-size="6.4">Strict 2-fold CV (1.3M shots, X/Z average ε_7 × 10⁻³)</text>')

    bars_a = [
        ("Libra 100x", 1.7113, "anchor", "218,634 errs"),
        ("Unsup. 5-Cfg EBP*", 1.6675, "hollow", "-3,575 vs Libra"),
        ("36-Matcher Neural", 1.6640, "mid", "-4,200 vs Libra"),
        ("Pure EBP (No MWPM)", 1.6598, "mid", "beats MWPM solo"),
        ("3-Cfg Log-Odds", 1.6017, "hero", "-9,928 vs Libra"),
        ("5-Cfg Log-Odds", 1.6012, "hero", "-10,085 (flat)"),
        ("3-Cfg Fallback", 1.5988, "hero", "-10,409 (Z=1.444)"),
    ]
    ax0, ax1 = px1 + 106.0, px1 + 272.0
    amin, amax = 1.55, 1.74

    def sax(v: float) -> float:
        return ax0 + (v - amin) / (amax - amin) * (ax1 - ax0)

    for t in (1.58, 1.62, 1.66, 1.70, 1.74):
        tx = sax(t)
        lines.append(f'  <line x1="{tx:.1f}" y1="{py1 + 42}" x2="{tx:.1f}" y2="{py1 + 242}" stroke="{c["grid"]}" stroke-width="0.7"/>')
        lines.append(f'  <text x="{tx:.1f}" y="{py1 + 254}" fill="{c["muted"]}" font-size="6.3" text-anchor="middle">{t:.2f}</text>')

    for i, (lbl, v, kind, note) in enumerate(bars_a):
        y = py1 + 58 + i * 28.0
        vx = sax(v)
        bold = kind == "hero"
        col = c["ink"] if bold else c["soft"]
        wt = ' font-weight="700"' if bold else ""
        lines.append(f'  <text x="{ax0 - 6:.1f}" y="{y + 2.5:.1f}" fill="{col}" font-size="6.7"{wt} text-anchor="end">{esc(lbl)}</text>')
        bh = 10.0
        if kind == "hero":
            lines.append(f'  <rect x="{ax0:.1f}" y="{y - bh/2:.1f}" width="{max(2.0, vx - ax0):.1f}" height="{bh}" fill="{c["ink"]}" opacity="0.88"/>')
        elif kind == "hollow":
            lines.append(f'  <rect x="{ax0:.1f}" y="{y - bh/2:.1f}" width="{max(2.0, vx - ax0):.1f}" height="{bh}" fill="{c["bg"]}" stroke="{c["ink"]}" stroke-width="1.15"/>')
        elif kind == "anchor":
            lines.append(f'  <rect x="{ax0:.1f}" y="{y - bh/2:.1f}" width="{max(2.0, vx - ax0):.1f}" height="{bh}" fill="none" stroke="{c["soft"]}" stroke-width="0.95" stroke-dasharray="2.5,2"/>')
        else:
            lines.append(f'  <rect x="{ax0:.1f}" y="{y - bh/2:.1f}" width="{max(2.0, vx - ax0):.1f}" height="{bh}" fill="{c["muted"]}" opacity="0.55"/>')
        lines.append(f'  <text x="{vx + 5:.1f}" y="{y + 2.5:.1f}" fill="{col}" font-size="6.5"{wt}>{v:.4f}</text>')

    # Callout box at bottom of Panel A
    lines.append(f'  <rect x="{px1 + 12}" y="{py1 + 264}" width="{pw1 - 24}" height="30" rx="3" fill="{c["box"]}" stroke="{c["rule"]}" stroke-width="0.8"/>')
    lines.append(f'  <text x="{px1 + 20}" y="{py1 + 276}" fill="{c["ink"]}" font-size="6.5" font-weight="700">Key finding:</text>')
    lines.append(f'  <text x="{px1 + 65}" y="{py1 + 276}" fill="{c["soft"]}" font-size="6.4">Fusing EBP (1.660) + MWPM (1.664) drops -0.065e-3,</text>')
    lines.append(f'  <text x="{px1 + 20}" y="{py1 + 288}" fill="{c["soft"]}" font-size="6.4">then 5-cfg fusion hits ~1.600e-3 floor (Δ = -0.0006e-3 vs 3-cfg).</text>')

    # === PANEL B (Right): 5 Controlled Falsifications ===
    px2, py2, pw2, ph2 = 396.0, 72.0, 348.0, 304.0
    lines.append(f'  <rect x="{px2}" y="{py2}" width="{pw2}" height="{ph2}" rx="4" fill="{c["panel"]}" stroke="{c["axis"]}" stroke-width="0.85"/>')
    lines.append(f'  <text x="{px2 + 12}" y="{py2 + 17}" fill="{c["ink"]}" font-size="7.5" font-weight="700">B. FIVE DOCUMENTED FALSIFICATIONS (REJECTED)</text>')
    lines.append(f'  <text x="{px2 + 12}" y="{py2 + 29}" fill="{c["muted"]}" font-size="6.4">Every negative control logged and kept out of promoted heads</text>')

    fals = [
        ("1. Raw-Syndrome Transformer (1x T4)", "21.97e-3 (r90 = 49.2% err)", "512k Stim DEM + 3 hw epochs -> raw-syndrome compute wall"),
        ("2. Matching-Free 3D Neural Decoder", "10.41e-3 (logit decay 0.632^(r/5))", "Local next-round BCE converged, global parity collapsed"),
        ("3. 1st-Order Weight-Perturbation Feats", "1.6942 vs base 1.6900 (+0.0042)", "Tuning-slice gain reversed on 130k val & shuffled control"),
        ("4. Aux. Next-Round Stabilizer Head", "1.7042 vs 1.7033 (+66 errs, Fold 0)", "Auxiliary binary loss diluted rare decision boundary"),
        ("5. Multigrid Spacetime Coarsening", "1.7181e-3 on X-basis Even fold", "Temporal coarsening blurred 1-round diagonal CZ hooks"),
    ]

    for i, (title, stat, detail) in enumerate(fals):
        y = py2 + 44 + i * 50.0
        lines.append(f'  <rect x="{px2 + 12}" y="{y:.1f}" width="{pw2 - 24}" height="43" rx="3" fill="{c["box"]}" stroke="{c["axis"]}" stroke-width="0.8"/>')
        # Crossed circle glyph ⊗
        gx, gy = px2 + 24.0, y + 14.5
        lines.append(f'  <circle cx="{gx:.1f}" cy="{gy:.1f}" r="4.5" fill="none" stroke="{c["soft"]}" stroke-width="1.0"/>')
        lines.append(f'  <line x1="{gx - 2.8:.1f}" y1="{gy - 2.8:.1f}" x2="{gx + 2.8:.1f}" y2="{gy + 2.8:.1f}" stroke="{c["ink"]}" stroke-width="1.05"/>')
        lines.append(f'  <line x1="{gx - 2.8:.1f}" y1="{gy + 2.8:.1f}" x2="{gx + 2.8:.1f}" y2="{gy - 2.8:.1f}" stroke="{c["ink"]}" stroke-width="1.05"/>')
        lines.append(f'  <text x="{px2 + 34}" y="{y + 13.5:.1f}" fill="{c["ink"]}" font-size="6.9" font-weight="700">{esc(title)}</text>')
        lines.append(f'  <text x="{px2 + 34}" y="{y + 25.0:.1f}" fill="{c["mid"]}" font-size="6.5">{esc(stat)}</text>')
        lines.append(f'  <text x="{px2 + 34}" y="{y + 36.0:.1f}" fill="{c["muted"]}" font-size="6.1">{esc(detail)}</text>')

    lines.append(f'  <line x1="36" y1="{H - 22}" x2="{W - 36}" y2="{H - 22}" stroke="{c["rule"]}" stroke-width="0.7"/>')
    lines.append(f'  <text x="36" y="{H - 9}" fill="{c["muted"]}" font-size="6.4">⊗ Rejected by blind val or scaling ceiling · *Global scalars on 10% Even val (Fold 0 Odd untouched = 1.6686) · Full logs in HISTORY_ABLATION.tsv.</text>')
    lines.append(f'  <text x="{W - 36}" y="{H - 9}" fill="{c["muted"]}" font-size="6.7" text-anchor="end">mizopl/we-star · mono {theme}</text>')
    lines.append("</svg>")
    return "\n".join(lines) + "\n"


def main() -> int:
    ASSETS.mkdir(parents=True, exist_ok=True)
    import fitz

    for base, fn in [
        ("fig1_willow_ablation_ladder", render_fig1),
        ("fig2_willow_per_round_and_error_anatomy", render_fig2),
        ("fig3_willow_negative_controls_and_falsifications", render_fig3),
    ]:
        for dark in (False, True):
            suf = "dark" if dark else "light"
            p = ASSETS / f"{base}_{suf}.svg"
            p.write_text(fn(dark), encoding="utf-8")
            print(f"Wrote {p.name} ({p.stat().st_size} B)")
        # Update default .svg (light) and raster .png (light) for backward links
        light_p = ASSETS / f"{base}_light.svg"
        (ASSETS / f"{base}.svg").write_text(light_p.read_text(encoding="utf-8"), encoding="utf-8")
        doc = fitz.open(str(light_p))
        doc[0].get_pixmap(matrix=fitz.Matrix(2.2, 2.2)).save(str(ASSETS / f"{base}.png"))
        print(f"Updated {base}.svg & {base}.png")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
