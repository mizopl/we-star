#!/usr/bin/env python3
"""Generates assets/fig6_algorithm_loop_topology_{dark,light}.svg.

Pure-monochrome block diagram of the inner differentiable optimization loop (local Apple Silicon)
and outer independent verification loop (Colab Linux x86_64 vmecpp==0.4.11) with measured timings.
Matches the unified Obsidian / Arbor Scientiae monochrome visual grammar.
"""

from __future__ import annotations

import html
from pathlib import Path

PKG_DIR = Path(__file__).resolve().parent.parent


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
    }


def esc(s: str) -> str:
    return html.escape(s, quote=True)


def arrow_head(x: float, y: float, direction: str, color: str, size: float = 4.6) -> str:
    """Explicit polygon arrowhead so it renders identically in browsers and PyMuPDF."""
    s = size
    h = size * 0.62
    if direction == "right":
        pts = f"{x:.1f},{y:.1f} {x - s:.1f},{y - h:.1f} {x - s:.1f},{y + h:.1f}"
    elif direction == "left":
        pts = f"{x:.1f},{y:.1f} {x + s:.1f},{y - h:.1f} {x + s:.1f},{y + h:.1f}"
    elif direction == "up":
        pts = f"{x:.1f},{y:.1f} {x - h:.1f},{y + s:.1f} {x + h:.1f},{y + s:.1f}"
    elif direction == "down":
        pts = f"{x:.1f},{y:.1f} {x - h:.1f},{y - s:.1f} {x + h:.1f},{y - s:.1f}"
    else:
        raise ValueError(direction)
    return f'  <polygon points="{pts}" fill="{color}"/>'


def render_diagram(dark: bool) -> str:
    c = palette(dark)
    theme = "dark" if dark else "light"
    W, H = 780, 492

    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" font-family="\'JetBrains Mono\',\'SF Mono\',Menlo,Monaco,Consolas,monospace">',
        f'  <rect width="{W}" height="{H}" fill="{c["bg"]}"/>',

        # Header band (matching fig1..fig3)
        f'  <text x="36" y="19" fill="{c["muted"]}" font-size="7.0" letter-spacing="0.10em">CONSTELLARATION · ALGORITHM ARCHITECTURE &amp; COMPUTE TOPOLOGY</text>',
        f'  <text x="{W - 36}" y="19" fill="{c["muted"]}" font-size="7.0" letter-spacing="0.08em" text-anchor="end">MEASURED TIMINGS · DUAL-LOOP</text>',
        f'  <text x="36" y="38" fill="{c["ink"]}" font-family="\'Cormorant Garamond\',\'Georgia\',serif" font-style="italic" font-size="16.0" font-weight="600">Inner Differentiable Optimization Loop vs. Outer Cold Linux Verification</text>',
        f'  <text x="36" y="52" fill="{c["soft"]}" font-size="7.4">One outer step ~25-35 s locally (3-5 parallel workers, &lt;5 GiB/slot); batch cold Linux 0.4.11 verification ~8-15 min/wave.</text>',
        f'  <line x1="36" y1="60" x2="{W - 36}" y2="60" stroke="{c["rule"]}" stroke-width="0.8"/>',
    ]

    # === ZONE 1: INNER LOOP (LOCAL APPLE SILICON) ===
    z1_top, z1_h = 72.0, 200.0
    z1_bot = z1_top + z1_h
    lines.append(f'  <rect x="36" y="{z1_top:.1f}" width="708" height="{z1_h:.1f}" rx="4" fill="{c["panel"]}" stroke="{c["axis"]}" stroke-width="0.9"/>')
    lines.append(f'  <text x="48" y="87" fill="{c["ink"]}" font-size="7.3" font-weight="700" letter-spacing="0.06em">INNER LOOP · LOCAL DIFFERENTIABLE SOLVER (APPLE SILICON, 3-5 PARALLEL SLOTS · 30-40 STEPS ~15-25 MIN/WAVE)</text>')

    def box(x: float, y: float, w: float, h: float, title: str, badge: str, body: list[str], strong: bool = False) -> None:
        sw = "1.35" if strong else "0.85"
        sc = c["ink"] if strong else c["axis"]
        lines.append(f'  <rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="3" fill="{c["box"]}" stroke="{sc}" stroke-width="{sw}"/>')
        lines.append(f'  <text x="{x + 9:.1f}" y="{y + 15:.1f}" fill="{c["ink"]}" font-size="7.5" font-weight="700">{esc(title)}</text>')
        lines.append(f'  <text x="{x + w - 9:.1f}" y="{y + 15:.1f}" fill="{c["ink"] if strong else c["soft"]}" font-size="6.8" text-anchor="end">{esc(badge)}</text>')
        lines.append(f'  <line x1="{x + 9:.1f}" y1="{y + 21:.1f}" x2="{x + w - 9:.1f}" y2="{y + 21:.1f}" stroke="{c["rule"]}" stroke-width="0.6"/>')
        for i, ln in enumerate(body):
            lines.append(f'  <text x="{x + 9:.1f}" y="{y + 33 + i * 11.5:.1f}" fill="{c["soft"]}" font-size="6.7">{esc(ln)}</text>')

    by = 98.0
    bh = 85.0
    box(
        48, by, 154, bh,
        "1. VMEC++ Equil.", "~4.3 s warm",
        [
            "ns = 99 HotRestart (1e-13)",
            "Cold anchor every 6 steps",
            "or |warm-cold| > 0.025 (~45 s)",
            "550 DOFs (m≤9, |n|≤14)",
        ],
    )
    box(
        224, by, 158, bh,
        "2. Implicit Adjoint", "~18-22 s",
        [
            "Enzyme force Jac dF/dx",
            "Fortran mmap Block-LU",
            "Pure-JAX Boozer + QI VJP",
            "K = 120..300 active valleys",
        ],
        strong=True,
    )
    box(
        404, by, 154, bh,
        "3. Sobolev LP", "~0.2 s",
        [
            "8-seg H¹ secant HiGHS LP",
            "Mirror & QI epigraph rows",
            "Persistent cliff cuts (16)",
            "Recenter minimax on wall hit",
        ],
    )
    box(
        580, by, 152, bh,
        "4. Screen + SOC", "~4-12 s",
        [
            "Line search α ∈ [0.125, 1]",
            "1-step Fletcher SOC (0.2 s)",
            "0 extra adjoints required",
            "~50% curvature rescue rate",
        ],
        strong=True,
    )

    # Forward arrows connecting 1 -> 2 -> 3 -> 4
    ym = by + bh / 2.0
    for x_a, x_b in [(202, 224), (382, 404), (558, 580)]:
        lines.append(f'  <line x1="{x_a}" y1="{ym:.1f}" x2="{x_b - 4.5:.1f}" y2="{ym:.1f}" stroke="{c["ink"]}" stroke-width="1.2"/>')
        lines.append(arrow_head(x_b - 0.5, ym, "right", c["ink"]))

    # SOC mini-loop indicator between Box 4 and Box 3 (dashed feedback)
    y_soc = 200.0
    lines.append(f'  <path d="M 622 {by + bh:.1f} L 622 {y_soc:.1f} L 481 {y_soc:.1f} L 481 {by + bh + 4.5:.1f}" fill="none" stroke="{c["soft"]}" stroke-width="0.95" stroke-dasharray="3.5,2.5"/>')
    lines.append(arrow_head(481, by + bh + 0.5, "up", c["soft"], size=4.2))
    lines.append(f'  <text x="552" y="{y_soc - 4:.1f}" fill="{c["muted"]}" font-size="6.3" text-anchor="middle">SOC residual re-solve (0 extra adj)</text>')

    # Main inner iteration rail: Box 4 -> Box 1
    y_loop = 224.0
    lines.append(f'  <path d="M 664 {by + bh:.1f} L 664 {y_loop:.1f} L 125 {y_loop:.1f} L 125 {by + bh + 4.5:.1f}" fill="none" stroke="{c["ink"]}" stroke-width="1.15"/>')
    lines.append(arrow_head(125, by + bh + 0.5, "up", c["ink"]))
    lines.append(f'  <rect x="248" y="{y_loop - 9.5:.1f}" width="290" height="19" rx="9.5" fill="{c["box"]}" stroke="{c["axis"]}" stroke-width="0.85"/>')
    lines.append(f'  <text x="393" y="{y_loop + 2.6:.1f}" fill="{c["ink"]}" font-size="6.8" text-anchor="middle">Step accept → update λ_sob / cliff cuts (next iter)</text>')

    # RAM guard footer inside Zone 1
    lines.append(f'  <text x="48" y="261" fill="{c["muted"]}" font-size="6.6">RAM guard: mmap.close() frees 99.998% LU memory; RSS watchdog ≤ 5.0 GiB/worker; 100 local runs logged (714 JSONs).</text>')

    # === INTER-ZONE HANDOFF CORRIDOR (y=272 .. y=306, ZERO TEXT COLLISIONS) ===
    z2_top, z2_h = 306.0, 146.0
    # Left upward arrow: Zone 2 (Geometry Operators) -> Zone 1 (reparameterized seeds)
    x_up = 150.0
    lines.append(f'  <line x1="{x_up:.1f}" y1="{z2_top:.1f}" x2="{x_up:.1f}" y2="{z1_bot + 4.5:.1f}" stroke="{c["soft"]}" stroke-width="1.05" stroke-dasharray="3.5,2.5"/>')
    lines.append(arrow_head(x_up, z1_bot + 0.5, "up", c["soft"], size=4.6))
    lines.append(f'  <text x="{x_up + 8:.1f}" y="292.5" fill="{c["soft"]}" font-size="6.7">reparameterized seeds → next local wave</text>')

    # Center-right downward arrow: Zone 1 (banked wave JSON) -> Zone 2 (Colab 0.4.11 Judge)
    x_dn = 438.0
    lines.append(f'  <line x1="{x_dn:.1f}" y1="{z1_bot:.1f}" x2="{x_dn:.1f}" y2="{z2_top - 4.5:.1f}" stroke="{c["ink"]}" stroke-width="1.2"/>')
    lines.append(arrow_head(x_dn, z2_top - 0.5, "down", c["ink"], size=4.8))
    lines.append(f'  <text x="{x_dn + 8:.1f}" y="292.5" fill="{c["ink"]}" font-size="6.7" font-weight="600">banked wave JSON (10-30 candidates)</text>')

    # === ZONE 2: OUTER LOOP (GEOMETRY OPERATORS + COLAB LINUX 0.4.11 JUDGE) ===
    lines.append(f'  <rect x="36" y="{z2_top:.1f}" width="708" height="{z2_h:.1f}" rx="4" fill="{c["panel"]}" stroke="{c["axis"]}" stroke-width="0.9" stroke-dasharray="4.5,3"/>')
    lines.append(f'  <text x="48" y="{z2_top + 15:.1f}" fill="{c["ink"]}" font-size="7.3" font-weight="700" letter-spacing="0.06em">OUTER LOOP · GEOMETRIC OPERATORS &amp; INDEPENDENT LINUX 0.4.11 CERTIFICATION (32 COLAB WAVES · 557 EVALS)</text>')

    y2 = z2_top + 26.0
    h2 = 84.0
    box(
        48, y2, 206, h2,
        "5. Geometry Operators", "< 1 s",
        [
            "Pure-poloidal reparam (NFP=2, 19/19)",
            "Co-helical (R22+δ, Z22-δ) shaping",
            "Uniform m≥1 shrink (141/141 well)",
            "Zero extra PDE steps for ΔA shifts",
        ],
    )
    box(
        280, y2, 218, h2,
        "6. Cold Linux 0.4.11 Judge", "~8-15 min/wave",
        [
            "Colab x86_64: vmecpp==0.4.11 exact",
            "booz-xform==0.0.9, 10-30 pts/wave",
            "~15-25 s/design (98.6% final pass)",
            "Strict gate: feas≤0.0092, fsq≤1e-14",
        ],
        strong=True,
    )
    box(
        524, y2, 208, h2,
        "7. Pareto Front & Exact DP", "< 5 ms",
        [
            "Strict non-dominated filter: 244 pts",
            "HV_2d = 291.2720 (NFP=2:15, 3:102, 4:127)",
            "Exact O(K N²) DP: K=20 → 282.87 HV",
            "HF list[str] schema + Parquet export",
        ],
        strong=True,
    )

    # Arrows inside Zone 2: 5 -> 6 -> 7
    ym2 = y2 + h2 / 2.0
    lines.append(f'  <line x1="254" y1="{ym2:.1f}" x2="275.5" y2="{ym2:.1f}" stroke="{c["ink"]}" stroke-width="1.2"/>')
    lines.append(arrow_head(279.5, ym2, "right", c["ink"]))
    lines.append(f'  <line x1="498" y1="{ym2:.1f}" x2="519.5" y2="{ym2:.1f}" stroke="{c["ink"]}" stroke-width="1.2"/>')
    lines.append(arrow_head(523.5, ym2, "right", c["ink"]))

    # Verified front points in Box 7 feed back as gap-filling seeds to Box 5
    y_fb2 = y2 + h2 + 22.0
    lines.append(f'  <path d="M 628 {y2 + h2:.1f} L 628 {y_fb2:.1f} L 151 {y_fb2:.1f} L 151 {y2 + h2 + 4.5:.1f}" fill="none" stroke="{c["soft"]}" stroke-width="1.0" stroke-dasharray="3.5,2.5"/>')
    lines.append(arrow_head(151, y2 + h2 + 0.5, "up", c["soft"], size=4.4))
    lines.append(f'  <text x="390" y="{y_fb2 - 4.5:.1f}" fill="{c["muted"]}" font-size="6.5" text-anchor="middle">Verified Linux 0.4.11 front points feed back as seeds for neighboring aspect-ratio gaps (ΔA)</text>')

    # Footer
    lines.append(f'  <line x1="36" y1="{H - 22}" x2="{W - 36}" y2="{H - 22}" stroke="{c["rule"]}" stroke-width="0.7"/>')
    lines.append(f'  <text x="36" y="{H - 9}" fill="{c["muted"]}" font-size="6.8">Total campaign wall clock: 98.8 h (Dec 18-22) · Thick box = compute bottleneck / verification gate; dashed = feedback.</text>')
    lines.append(f'  <text x="{W - 36}" y="{H - 9}" fill="{c["muted"]}" font-size="6.8" text-anchor="end">mizopl/we-star · mono {theme}</text>')
    lines.append("</svg>")
    return "\n".join(lines) + "\n"


def main() -> int:
    assets = PKG_DIR / "assets"
    assets.mkdir(parents=True, exist_ok=True)
    for dark in (False, True):
        suf = "dark" if dark else "light"
        out = assets / f"fig6_algorithm_loop_topology_{suf}.svg"
        out.write_text(render_diagram(dark), encoding="utf-8")
        print(f"Wrote {out} ({out.stat().st_size} B)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
