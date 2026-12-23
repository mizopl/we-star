#!/usr/bin/env python3
"""Generates results/mhd_stable_pareto_summary.json and the 3 adaptive Dark/Light SVG figures for proxima-constellaration.

Re-runnable in <1s whenever a newer Linux 0.4.11 certified Pareto front lands.
Follows minimalist-mandala-styling: #ffffff light / #0d1117 dark, W=820 viewBox, delicate hairlines, zero em-dashes.
"""

from __future__ import annotations

import argparse
import html
import json
import sys
from pathlib import Path
from typing import Any

PKG_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PKG_DIR / "tools"))
from select_optimal_k_pareto import (  # noqa: E402
    compute_hv_2d,
    filter_pareto_2d,
    sample_by_aspect_ratio_pr228,
    select_exact_dp_k,
)


def compute_trapezoid_hv(pf: list[dict[str, Any]], a_ref: float = 20.0, l_ref: float = -1.0) -> float:
    if not pf:
        return 0.0
    total = 0.0
    for i, p in enumerate(pf):
        if i + 1 < len(pf):
            a_next = pf[i + 1]["A"]
            l_avg = 0.5 * (p["L"] + pf[i + 1]["L"])
            total += max(0.0, a_next - p["A"]) * (l_avg - l_ref)
        else:
            total += max(0.0, a_ref - p["A"]) * (p["L"] - l_ref)
    return total


def load_certified_points(extra_json_paths: list[Path]) -> list[dict[str, Any]]:
    pts: list[dict[str, Any]] = []
    for p in extra_json_paths:
        if not p.exists():
            continue
        raw = json.loads(p.read_text(encoding="utf-8"))
        items = (
            raw.get("judge_results", raw.get("pareto_points", raw.get("points", raw)))
            if isinstance(raw, dict)
            else raw
        )
        if not isinstance(items, list):
            continue
        for item in items:
            if not isinstance(item, dict):
                continue
            if "ok" in item and not item["ok"]:
                continue
            if "fsq" in item and float(item["fsq"]) > 1e-14:
                continue
            a = float(item.get("A", item.get("aspect", 99.0)))
            l_val = float(item.get("L", item.get("L_26", item.get("L_grad_B", -99.0))))
            feas = float(item.get("feas", item.get("feasibility", 0.0)))
            nfp = int(item["nfp"]) if item.get("nfp") is not None else 0
            if feas <= 0.0092 and a <= 20.0 and l_val > -1.0:
                pts.append({"A": round(a, 7), "L": round(l_val, 7), "nfp": nfp, "feas": round(feas, 7)})
    return filter_pareto_2d(pts, feas_cap=0.0092)


def palette(dark: bool) -> dict[str, str]:
    if dark:
        return {
            "bg": "#0d1117",
            "ink": "#f4f4f5",
            "soft": "#9ca3af",
            "muted": "#6e7681",
            "grid": "#21262d",
            "axis": "#30363d",
            "nfp2": "#fbbf24",
            "nfp3": "#86efac",
            "nfp4": "#93c5fd",
            "fill": "#86efac",
            "warn": "#f87171",
            "zone": "#fbbf24",
        }
    return {
        "bg": "#ffffff",
        "ink": "#18181b",
        "soft": "#52525b",
        "muted": "#71717a",
        "grid": "#e4e4e7",
        "axis": "#d4d4d8",
        "nfp2": "#92400e",
        "nfp3": "#166534",
        "nfp4": "#1e40af",
        "fill": "#166534",
        "warn": "#b91c1c",
        "zone": "#b45309",
    }


def esc(s: str) -> str:
    return html.escape(s, quote=True)


def render_fig1_phase_diagram(pf: list[dict[str, Any]], summary: dict[str, Any], dark: bool) -> str:
    c = palette(dark)
    W, H = 780, 440
    x0, x1 = 68.0, 752.0
    y0, y1 = 382.0, 66.0
    amin, amax = 4.0, 20.5
    lmin, lmax = -1.0, 35.0

    def sx(a: float) -> float:
        return x0 + (a - amin) / (amax - amin) * (x1 - x0)

    def sy(l_val: float) -> float:
        return y0 - (l_val - lmin) / (lmax - lmin) * (y0 - y1)

    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">',
        f'  <rect width="{W}" height="{H}" fill="{c["bg"]}"/>',
        '  <style>',
        '    .t-title { font-family: "Cormorant Garamond", "Georgia", serif; font-size: 15px; font-style: italic; }',
        '    .t-sub   { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 7.6px; letter-spacing: 0.01em; }',
        '    .t-lbl   { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 7.3px; letter-spacing: 0.01em; }',
        '  </style>',
    ]

    lines.append(f'  <text x="{x0:.1f}" y="27" fill="{c["ink"]}" class="t-title">ConStellaration mhd_stable: Certified 3-Species Pareto Phase Diagram (NFP = 2, 3, 4)</text>')
    sub = f"Linux vmecpp==0.4.11 | n = {summary['n_pareto']} pts | HV_2d = {summary['hv_0092']:.4f} (+{summary['hv_0092'] - 285.5007:.2f} vs live #1 285.50; baseline = 129.80)"
    lines.append(f'  <text x="{x0:.1f}" y="44" fill="{c["soft"]}" class="t-sub">{esc(sub)}</text>')

    xa_low = sx(4.909)
    xa_wall = sx(5.708)
    lines.append(f'  <rect x="{xa_low:.1f}" y="{y1:.1f}" width="{xa_wall - xa_low:.1f}" height="{y0 - y1:.1f}" fill="{c["zone"]}" fill-opacity="0.08"/>')
    lines.append(f'  <line x1="{xa_wall:.1f}" y1="{y1:.1f}" x2="{xa_wall:.1f}" y2="{y0:.1f}" stroke="{c["zone"]}" stroke-width="0.8" stroke-dasharray="3,3" stroke-opacity="0.65"/>')
    lines.append(f'  <text x="{xa_wall + 5:.1f}" y="{y1 + 15:.1f}" fill="{c["zone"]}" class="t-lbl">A = 5.708 (prior public floor: 0 entries &lt; 5.71)</text>')

    for a_tick in range(4, 21, 2):
        xp = sx(float(a_tick))
        lines.append(f'  <line x1="{xp:.1f}" y1="{y1:.1f}" x2="{xp:.1f}" y2="{y0:.1f}" stroke="{c["grid"]}" stroke-width="0.6"/>')
        lines.append(f'  <text x="{xp:.1f}" y="{y0 + 15:.1f}" fill="{c["muted"]}" text-anchor="middle" class="t-lbl">{a_tick}</text>')
    for l_tick in [0, 5, 10, 15, 20, 25, 30, 35]:
        yp = sy(float(l_tick))
        lines.append(f'  <line x1="{x0:.1f}" y1="{yp:.1f}" x2="{x1:.1f}" y2="{yp:.1f}" stroke="{c["grid"]}" stroke-width="0.6"/>')
        lines.append(f'  <text x="{x0 - 7:.1f}" y="{yp + 3:.1f}" fill="{c["muted"]}" text-anchor="end" class="t-lbl">{l_tick}</text>')

    xr = sx(20.0)
    yr = sy(-1.0)
    lines.append(f'  <line x1="{xr:.1f}" y1="{y1:.1f}" x2="{xr:.1f}" y2="{y0:.1f}" stroke="{c["axis"]}" stroke-width="0.85" stroke-dasharray="2,3"/>')
    lines.append(f'  <rect x="{x0:.1f}" y="{y1:.1f}" width="{x1 - x0:.1f}" height="{y0 - y1:.1f}" fill="none" stroke="{c["axis"]}" stroke-width="0.85"/>')
    lines.append(f'  <text x="{0.5 * (x0 + x1):.1f}" y="{H - 15}" fill="{c["soft"]}" text-anchor="middle" class="t-sub">Plasma Aspect Ratio A = R / a (reference cap A_ref = 20.0)</text>')
    lines.append(f'  <text x="19" y="{0.5 * (y0 + y1):.1f}" fill="{c["soft"]}" text-anchor="middle" transform="rotate(-90 19 {0.5 * (y0 + y1):.1f})" class="t-sub">Min Gradient Scale Length L_grad_B</text>')

    if pf:
        poly = [f"{sx(pf[0]['A']):.2f},{yr:.2f}"]
        for i, pt in enumerate(pf):
            xp, yp = sx(pt["A"]), sy(pt["L"])
            poly.append(f"{xp:.2f},{yp:.2f}")
            x_next = sx(pf[i + 1]["A"]) if i + 1 < len(pf) else sx(20.0)
            poly.append(f"{x_next:.2f},{yp:.2f}")
        poly.append(f"{sx(20.0):.2f},{yr:.2f}")
        lines.append(f'  <polygon points="{" ".join(poly)}" fill="{c["fill"]}" fill-opacity="0.09" stroke="none"/>')

        step_pts = []
        for i, pt in enumerate(pf):
            xp, yp = sx(pt["A"]), sy(pt["L"])
            step_pts.append(f"{xp:.2f},{yp:.2f}")
            x_next = sx(pf[i + 1]["A"]) if i + 1 < len(pf) else sx(20.0)
            step_pts.append(f"{x_next:.2f},{yp:.2f}")
        lines.append(f'  <polyline points="{" ".join(step_pts)}" fill="none" stroke="{c["soft"]}" stroke-width="0.85" stroke-opacity="0.75"/>')

    base_curve = [(7.8, 4.2), (9.5, 6.4), (11.5, 8.8), (14.0, 11.4), (17.0, 14.2), (20.0, 16.5)]
    b_pts = " ".join(f"{sx(a):.1f},{sy(lv):.1f}" for a, lv in base_curve)
    lines.append(f'  <polyline points="{b_pts}" fill="none" stroke="{c["muted"]}" stroke-width="0.95" stroke-dasharray="4,3"/>')
    lines.append(f'  <text x="{sx(19.7):.1f}" y="{sy(10.5):.1f}" fill="{c["muted"]}" text-anchor="end" class="t-lbl">scadena-pf NeurIPS-25 baseline (HV = 129.80)</text>')

    nfp_color = {2: c["nfp2"], 3: c["nfp3"], 4: c["nfp4"]}
    for pt in pf:
        col = nfp_color.get(pt["nfp"], c["ink"])
        lines.append(f'  <circle cx="{sx(pt["A"]):.2f}" cy="{sy(pt["L"]):.2f}" r="2.1" fill="{col}" fill-opacity="0.92"/>')

    b2 = summary["by_nfp"].get("2", {})
    b3 = summary["by_nfp"].get("3", {})
    b4 = summary["by_nfp"].get("4", {})
    ly = y1 + 35.0
    for idx, (nfp_k, lbl) in enumerate([
        (2, f"NFP = 2 compact ({b2.get('count', 0)} pts, A = {b2.get('A_min', 4.91):.2f}..{b2.get('A_max', 6.28):.2f})"),
        (3, f"NFP = 3 bridge ({b3.get('count', 0)} pts, A = {b3.get('A_min', 6.69):.2f}..{b3.get('A_max', 12.46):.2f})"),
        (4, f"NFP = 4 high-L ({b4.get('count', 0)} pts, A = {b4.get('A_min', 12.29):.2f}..{b4.get('A_max', 20.00):.2f})"),
    ]):
        yy = ly + idx * 15.0
        lines.append(f'  <circle cx="{x0 + 13:.1f}" cy="{yy - 2.5:.1f}" r="2.8" fill="{nfp_color[nfp_k]}"/>')
        lines.append(f'  <text x="{x0 + 22:.1f}" y="{yy:.1f}" fill="{c["ink"]}" class="t-lbl">{esc(lbl)}</text>')

    lines.append("</svg>")
    return "\n".join(lines) + "\n"


def render_fig2_progression_and_dp(summary: dict[str, Any], dark: bool) -> str:
    c = palette(dark)
    W, H = 780, 410
    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">',
        f'  <rect width="{W}" height="{H}" fill="{c["bg"]}"/>',
        '  <style>',
        '    .t-title { font-family: "Cormorant Garamond", "Georgia", serif; font-size: 14.5px; font-style: italic; }',
        '    .t-sub   { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 7.4px; letter-spacing: 0.01em; }',
        '    .t-lbl   { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 7.1px; letter-spacing: 0.01em; }',
        '  </style>',
        f'  <text x="36" y="25" fill="{c["ink"]}" class="t-title">A. Cold-Start Benchmark Progression  |  B. Exact O(K N^2) DP vs Uniform-A Subsampling</text>',
        f'  <text x="36" y="41" fill="{c["soft"]}" class="t-sub">Left: mhd_stable HV_2d &amp; simple_to_build #1/143. Right: constellaration-bench-v2 subset retention (K = 10..50).</text>',
    ]

    ax0, ax1 = 178.0, 336.0
    ay0 = 76.0
    bars = [
        ("scadena-pf (NeurIPS-25)", 129.796, c["muted"]),
        ("we* R3 Cold-Start", 211.601, c["soft"]),
        ("Bi Tian Yuan (HF #3)", 248.653, c["muted"]),
        ("we* R27 (+NFP=2 l=0)", 266.749, c["nfp2"]),
        ("SII-LWY (HF #2)", 285.271, c["muted"]),
        ("sl8rv (HF #1, 729 pts)", 285.501, c["muted"]),
        (f"we* Certified ({summary['n_pareto']} pts)", summary["hv_0092"], c["nfp3"]),
    ]
    vmax = 305.0
    for i, (label, val, col) in enumerate(bars):
        yy = ay0 + i * 31.0
        bw = (val / vmax) * (ax1 - ax0)
        lines.append(f'  <text x="{ax0 - 7:.1f}" y="{yy + 10:.1f}" fill="{c["ink"]}" text-anchor="end" class="t-lbl">{esc(label)}</text>')
        lines.append(f'  <rect x="{ax0:.1f}" y="{yy:.1f}" width="{bw:.1f}" height="13" fill="{col}" fill-opacity="0.78"/>')
        lines.append(f'  <text x="{ax0 + bw + 5:.1f}" y="{yy + 10:.1f}" fill="{c["ink"]}" class="t-lbl">{val:.2f}</text>')

    sy_box = 318.0
    lines.append(f'  <line x1="36" y1="{sy_box - 12:.1f}" x2="378" y2="{sy_box - 12:.1f}" stroke="{c["axis"]}" stroke-width="0.7"/>')
    lines.append(f'  <text x="36" y="{sy_box + 4:.1f}" fill="{c["ink"]}" class="t-sub">Companion Track: simple_to_build (Live HF #1/143)</text>')
    lines.append(f'  <text x="36" y="{sy_box + 20:.1f}" fill="{c["soft"]}" class="t-lbl">scadena-pf: 0.43072 -&gt; jindongdong (#2): 0.723706</text>')
    lines.append(f'  <text x="36" y="{sy_box + 35:.1f}" fill="{c["nfp3"]}" class="t-lbl">we* (mizopl #1): 0.723820 (L_26=14.4764, f=0.009998)</text>')

    bx0, bx1 = 430.0, 752.0
    by0, by1 = 348.0, 74.0
    k_rows = summary["dp_vs_pr228"]
    kmin, kmax = 10.0, 52.0
    hmin, hmax = 267.0, 293.0

    def ksx(k: float) -> float:
        return bx0 + (k - kmin) / (kmax - kmin) * (bx1 - bx0)

    def hsy(hv: float) -> float:
        return by0 - (hv - hmin) / (hmax - hmin) * (by0 - by1)

    for kt in [10, 12, 15, 20, 30, 40, 50]:
        xp = ksx(float(kt))
        lines.append(f'  <line x1="{xp:.1f}" y1="{by1:.1f}" x2="{xp:.1f}" y2="{by0:.1f}" stroke="{c["grid"]}" stroke-width="0.6"/>')
        lines.append(f'  <text x="{xp:.1f}" y="{by0 + 14:.1f}" fill="{c["muted"]}" text-anchor="middle" class="t-lbl">{kt}</text>')
    for ht in [270, 275, 280, 285, 290]:
        yp = hsy(float(ht))
        lines.append(f'  <line x1="{bx0:.1f}" y1="{yp:.1f}" x2="{bx1:.1f}" y2="{yp:.1f}" stroke="{c["grid"]}" stroke-width="0.6"/>')
        lines.append(f'  <text x="{bx0 - 6:.1f}" y="{yp + 3:.1f}" fill="{c["muted"]}" text-anchor="end" class="t-lbl">{ht}</text>')

    lines.append(f'  <rect x="{bx0:.1f}" y="{by1:.1f}" width="{bx1 - bx0:.1f}" height="{by0 - by1:.1f}" fill="none" stroke="{c["axis"]}" stroke-width="0.85"/>')
    y_full = hsy(summary["hv_0092"])
    lines.append(f'  <line x1="{bx0:.1f}" y1="{y_full:.1f}" x2="{bx1:.1f}" y2="{y_full:.1f}" stroke="{c["soft"]}" stroke-width="0.8" stroke-dasharray="3,3"/>')
    lines.append(f'  <text x="{bx1 - 6:.1f}" y="{y_full - 5:.1f}" fill="{c["soft"]}" text-anchor="end" class="t-lbl">Full ({summary["n_pareto"]} pts): {summary["hv_0092"]:.2f}</text>')

    x20 = ksx(20.0)
    lines.append(f'  <line x1="{x20:.1f}" y1="{by1:.1f}" x2="{x20:.1f}" y2="{by0:.1f}" stroke="{c["nfp2"]}" stroke-width="0.8" stroke-dasharray="2,2"/>')

    dp_pts = " ".join(f"{ksx(r['k']):.1f},{hsy(r['hv_exact_dp']):.1f}" for r in k_rows)
    un_pts = " ".join(f"{ksx(r['k']):.1f},{hsy(r['hv_uniform_a_pr228']):.1f}" for r in k_rows)
    lines.append(f'  <polyline points="{un_pts}" fill="none" stroke="{c["warn"]}" stroke-width="1.15" stroke-dasharray="4,2"/>')
    lines.append(f'  <polyline points="{dp_pts}" fill="none" stroke="{c["nfp3"]}" stroke-width="1.45"/>')

    for r in k_rows:
        lines.append(f'  <circle cx="{ksx(r["k"]):.1f}" cy="{hsy(r["hv_uniform_a_pr228"]):.1f}" r="2.4" fill="{c["warn"]}"/>')
        lines.append(f'  <circle cx="{ksx(r["k"]):.1f}" cy="{hsy(r["hv_exact_dp"]):.1f}" r="2.6" fill="{c["nfp3"]}"/>')

    r20 = next(r for r in k_rows if r["k"] == 20)
    lines.append(f'  <text x="{x20 + 6:.1f}" y="{hsy(r20["hv_uniform_a_pr228"]) + 15:.1f}" fill="{c["nfp2"]}" class="t-lbl">K=20: DP +{r20["delta_hv"]:.2f} HV</text>')

    lx = ksx(22.0)
    lines.append(f'  <circle cx="{lx:.1f}" cy="{by0 - 30:.1f}" r="2.8" fill="{c["nfp3"]}"/>')
    lines.append(f'  <text x="{lx + 8:.1f}" y="{by0 - 27:.1f}" fill="{c["ink"]}" class="t-lbl">Exact O(K N^2) Dynamic Program</text>')
    lines.append(f'  <circle cx="{lx:.1f}" cy="{by0 - 15:.1f}" r="2.8" fill="{c["warn"]}"/>')
    lines.append(f'  <text x="{lx + 8:.1f}" y="{by0 - 12:.1f}" fill="{c["ink"]}" class="t-lbl">Uniform-in-A subsampling (PR #228)</text>')
    lines.append(f'  <text x="{0.5 * (bx0 + bx1):.1f}" y="{H - 14}" fill="{c["soft"]}" text-anchor="middle" class="t-sub">Evaluated Boundary Budget K</text>')

    lines.append("</svg>")
    return "\n".join(lines) + "\n"


def render_fig3_diagnostics(dark: bool) -> str:
    c = palette(dark)
    W, H = 780, 405
    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">',
        f'  <rect width="{W}" height="{H}" fill="{c["bg"]}"/>',
        '  <style>',
        '    .t-title { font-family: "Cormorant Garamond", "Georgia", serif; font-size: 14.5px; font-style: italic; }',
        '    .t-sub   { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 7.4px; letter-spacing: 0.01em; }',
        '    .t-lbl   { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 7.1px; letter-spacing: 0.01em; }',
        '  </style>',
        f'  <text x="36" y="25" fill="{c["ink"]}" class="t-title">Upstream Simulator Diagnostics &amp; Controlled Falsifications (Negative Results Included)</text>',
        f'  <text x="36" y="41" fill="{c["soft"]}" class="t-sub">A: Upstream evaluator &amp; VMEC traps uncovered.  B: Falsified simple_to_build escape basins vs Branch-B optimum.</text>',
    ]

    ax0, ax1 = 36.0, 376.0
    lines.append(f'  <line x1="{ax0}" y1="58" x2="{ax1}" y2="58" stroke="{c["axis"]}" stroke-width="0.8"/>')
    lines.append(f'  <text x="{ax0}" y="74" fill="{c["ink"]}" class="t-sub">A1. constellaration 0.2.6 m == mpol Truncation</text>')
    lines.append(f'  <text x="{ax0}" y="88" fill="{c["soft"]}" class="t-lbl">resize_2d_coeff drops row m == mpol when m &gt;= 10:</text>')

    for idx, (lbl, val, col) in enumerate([
        ("m <= 11 (row m=11 silently chopped cold)", 12.575, c["warn"]),
        ("m <= 9, n <= 12 (0 chopped modes, +1.61 L)", 14.187, c["nfp3"]),
    ]):
        yy = 110.0 + idx * 39.0
        bw = (val / 16.0) * 235.0
        lines.append(f'  <text x="{ax0}" y="{yy - 4:.1f}" fill="{c["ink"]}" class="t-lbl">{esc(lbl)}</text>')
        lines.append(f'  <rect x="{ax0}" y="{yy:.1f}" width="{bw:.1f}" height="11" fill="{col}" fill-opacity="0.82"/>')
        lines.append(f'  <text x="{ax0 + bw + 6:.1f}" y="{yy + 8.5:.1f}" fill="{c["ink"]}" class="t-lbl">L = {val:.3f}</text>')

    lines.append(f'  <line x1="{ax0}" y1="186" x2="{ax1}" y2="186" stroke="{c["grid"]}" stroke-width="0.7"/>')
    lines.append(f'  <text x="{ax0}" y="204" fill="{c["ink"]}" class="t-sub">A2. vmecpp 0.4.11 Compact NFP=2 Convergence</text>')

    for idx, (lbl, pct, tag, col) in enumerate([
        ("R25 multi-mode gauge (Jacobian blowup)", 0.0, "0 / 11 pass", c["warn"]),
        ("Helical sin_k1_l1 gauge (600s / Jacobian)", 0.0, "0 / 3 pass", c["warn"]),
        ("Pure-gauge l=0 (sin_k1_l0, A = 4.91..6.28)", 100.0, "19 / 19 pass", c["nfp2"]),
    ]):
        yy = 228.0 + idx * 39.0
        bw = max(4.0, (pct / 100.0) * 235.0)
        lines.append(f'  <text x="{ax0}" y="{yy - 4:.1f}" fill="{c["ink"]}" class="t-lbl">{esc(lbl)}</text>')
        lines.append(f'  <rect x="{ax0}" y="{yy:.1f}" width="{bw:.1f}" height="11" fill="{col}" fill-opacity="0.82"/>')
        lines.append(f'  <text x="{ax0 + bw + 6:.1f}" y="{yy + 8.5:.1f}" fill="{c["ink"]}" class="t-lbl">{esc(tag)}</text>')

    lines.append(f'  <text x="{ax0}" y="376" fill="{c["muted"]}" class="t-lbl">Only Linux x86_64 vmecpp==0.4.11 PASS entries enter HV.</text>')

    bx0, bx1 = 412.0, 756.0
    lines.append(f'  <line x1="{bx0}" y1="58" x2="{bx1}" y2="58" stroke="{c["axis"]}" stroke-width="0.8"/>')
    lines.append(f'  <text x="{bx0}" y="74" fill="{c["ink"]}" class="t-sub">B. simple_to_build Tested Basins &amp; Falsifications</text>')
    lines.append(f'  <text x="{bx0}" y="88" fill="{c["soft"]}" class="t-lbl">Feasible (feas &lt;= 0.01) L_grad_B ceiling by topology:</text>')

    s2b_cases = [
        ("NFP=4 homotopy [REJECTED: -3.56 L]", 10.920, c["warn"]),
        ("neon4 m=0-pinned T_MID [REJECTED: -1.19 L]", 13.284, c["warn"]),
        ("S1e dual-lift escape [REJECTED: -0.19 L]", 14.290, c["muted"]),
        ("R8 Branch-A anchor (0.723287) [Control]", 14.4657, c["soft"]),
        ("jindongdong HF #2 (0.723706) [Prior #1]", 14.4741, c["nfp4"]),
        ("we* Sobolev+SOC Br-B (0.723820) [LIVE #1/143]", 14.4764, c["nfp3"]),
    ]
    for idx, (lbl, lval, col) in enumerate(s2b_cases):
        yy = 112.0 + idx * 40.0
        bw = ((lval - 9.5) / (15.2 - 9.5)) * 235.0
        lines.append(f'  <text x="{bx0}" y="{yy - 4:.1f}" fill="{c["ink"]}" class="t-lbl">{esc(lbl)}</text>')
        lines.append(f'  <rect x="{bx0}" y="{yy:.1f}" width="{bw:.1f}" height="11" fill="{col}" fill-opacity="0.82"/>')
        lines.append(f'  <text x="{bx0 + bw + 6:.1f}" y="{yy + 8.5:.1f}" fill="{c["ink"]}" class="t-lbl">L = {lval:.4f}</text>')

    lines.append(f'  <text x="{bx0}" y="376" fill="{c["muted"]}" class="t-lbl">Winner feas = 0.0099980 (1.995e-6 below 0.01 cutoff).</text>')
    lines.append("</svg>")
    return "\n".join(lines) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--inputs",
        type=Path,
        nargs="*",
        default=[
            PKG_DIR / "results" / "mhd_stable_pareto_summary.json",
        ],
        help="Certified Linux 0.4.11 JSON coordinate/result files.",
    )
    args = ap.parse_args()

    pf = load_certified_points(list(args.inputs))
    hv_full = compute_hv_2d(pf)
    hv_trap = compute_trapezoid_hv(pf)
    pf_0085 = [p for p in pf if p["feas"] <= 0.0085]
    hv_0085 = compute_hv_2d(pf_0085)
    pf_no_new_nfp2 = [p for p in pf if not (p["nfp"] == 2 and p["A"] > 5.30)]
    hv_no_new_nfp2 = compute_hv_2d(pf_no_new_nfp2)
    pf_nfp34_only = [p for p in pf if p["nfp"] in (3, 4)]
    hv_nfp34_only = compute_hv_2d(pf_nfp34_only)

    by_nfp: dict[str, Any] = {}
    for k_nfp in (2, 3, 4):
        sub = [p for p in pf if p["nfp"] == k_nfp]
        if sub:
            by_nfp[str(k_nfp)] = {
                "count": len(sub),
                "A_min": round(min(p["A"] for p in sub), 6),
                "A_max": round(max(p["A"] for p in sub), 6),
                "L_min": round(min(p["L"] for p in sub), 6),
                "L_max": round(max(p["L"] for p in sub), 6),
            }

    dp_table = []
    for k in (10, 12, 15, 20, 30, 50):
        unif = sample_by_aspect_ratio_pr228(pf, k=k)
        opt = select_exact_dp_k(pf, k=k)
        hv_u = compute_hv_2d(unif)
        hv_o = compute_hv_2d(opt)
        dp_table.append(
            {
                "k": k,
                "hv_uniform_a_pr228": round(hv_u, 6),
                "hv_exact_dp": round(hv_o, 6),
                "delta_hv": round(hv_o - hv_u, 6),
                "retention_pct_dp": round(100.0 * hv_o / hv_full, 3) if hv_full else 0.0,
            }
        )

    summary = {
        "benchmark": "proxima-fusion/constellaration-bench",
        "evaluator_env": "Linux x86_64 Python 3.10.22, constellaration==0.2.6, vmecpp==0.4.11, booz-xform==0.0.9",
        "provenance": "100% Track-A Cold-Start (0 competitor boundary_json files accessed)",
        "simple_to_build": {
            "rank": "Live World #1 / 143 (submitted 2026-12-21T19:16:06Z under mizopl)",
            "score_0411": 0.7238196773472151,
            "L_grad_B_26": 14.476393546944301,
            "feasibility_0411": 0.009998004756134726,
            "prior_world1_jindongdong": 0.7237064572413272,
            "neurips25_baseline_scadena_pf": 0.43072,
        },
        "n_pareto": len(pf),
        "hv_0092": round(hv_full, 6),
        "hv_0085": round(hv_0085, 6),
        "n_pareto_0085": len(pf_0085),
        "hv_trapezoid_envelope": round(hv_trap, 6),
        "staircase_discretization_gap": round(hv_trap - hv_full, 6),
        "hv_excluding_nfp2_above_5p30": round(hv_no_new_nfp2, 6),
        "hv_nfp34_only": round(hv_nfp34_only, 6),
        "n_pareto_nfp34_only": len(pf_nfp34_only),
        "max_feas": round(max((p["feas"] for p in pf), default=0.0), 8),
        "prior_world1_sl8rv": 285.500681,
        "prior_world1_sl8rv_n_boundaries": 729,
        "neurips25_baseline_scadena_pf": 129.796,
        "by_nfp": by_nfp,
        "dp_vs_pr228": dp_table,
        "pareto_points": pf,
    }

    res_dir = PKG_DIR / "results"
    assets_dir = PKG_DIR / "assets"
    res_dir.mkdir(parents=True, exist_ok=True)
    assets_dir.mkdir(parents=True, exist_ok=True)

    (res_dir / "mhd_stable_pareto_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")

    for dark in (False, True):
        suf = "dark" if dark else "light"
        (assets_dir / f"fig1_phase_diagram_nfp234_{suf}.svg").write_text(render_fig1_phase_diagram(pf, summary, dark), encoding="utf-8")
        (assets_dir / f"fig2_progression_and_dp20_{suf}.svg").write_text(render_fig2_progression_and_dp(summary, dark), encoding="utf-8")
        (assets_dir / f"fig3_diagnostics_and_falsifications_{suf}.svg").write_text(render_fig3_diagnostics(dark), encoding="utf-8")

    print(f"Generated summary (n={len(pf)}, HV_0092={hv_full:.6f}, trap={hv_trap:.6f}) and 6 adaptive SVGs in {assets_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
