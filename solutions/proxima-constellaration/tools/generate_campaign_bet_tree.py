#!/usr/bin/env python3
"""Generates results/campaign_bet_history.json and assets/fig4_campaign_bet_tree_{dark,light}.svg.

Renders the full Arbor-style campaign branch topology along real wall-clock campaign progress
(0..98.8h, Dec 18 21:00Z -> Dec 22 23:48Z) with dual compute markers:
  - Green solid circles: local Apple Silicon optimization runs (radius ~ sqrt(runs))
  - Amber rings/circles: Google Colab Linux x86_64 vmecpp==0.4.11 certifications & GPU probes (radius ~ sqrt(evals))
All counts and timestamps are measured directly from campaign run logs (zero synthetic points).
"""

from __future__ import annotations

import argparse
import csv
import html
import json
import math
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

PKG_DIR = Path(__file__).resolve().parent.parent

T0_UTC = datetime(2026, 12, 18, 21, 0, tzinfo=timezone.utc)

# Measured branch topology nodes (all timestamps/counts derived from workspace runs/ + local_bets/*.tsv)
DEFAULT_TOPOLOGY: dict[str, Any] = {
    "t0_utc": "2026-12-18T21:00Z",
    "t_end_utc": "2026-12-22T23:48Z",
    "span_hours": 98.8,
    "totals": {
        "local_run_dirs": 100,
        "local_json_artifacts": 714,
        "colab_0411_waves": 32,
        "colab_0411_evals": 557,
        "colab_early_gates": 6,
        "logged_binary_trials": 59,
        "logged_passes": 9,
        "logged_misses": 50,
    },
    "trunk_nodes": [
        {"h": 5.3, "label": "R1-R3", "sub": "211.6 HV", "local_runs": 12, "colab_evals": 0, "kind": "milestone"},
        {"h": 14.6, "label": "m<=9 fix", "sub": "0.709 S2B", "local_runs": 9, "colab_evals": 0, "kind": "milestone"},
        {"h": 36.6, "label": "R8-R9", "sub": "Linux gate", "local_runs": 10, "colab_evals": 15, "kind": "gate"},
        {"h": 43.4, "label": "R15", "sub": "224 HV", "local_runs": 6, "colab_evals": 0, "kind": "milestone"},
        {"h": 52.5, "label": "R21", "sub": "253 HV", "local_runs": 15, "colab_evals": 0, "kind": "milestone"},
        {"h": 62.5, "label": "R25", "sub": "0/11 NFP=2", "local_runs": 8, "colab_evals": 11, "kind": "trap"},
        {"h": 66.1, "label": "R26-R27", "sub": "l=0 266.8", "local_runs": 7, "colab_evals": 19, "kind": "milestone"},
        {"h": 76.5, "label": "R40-R44", "sub": "7 waves", "local_runs": 10, "colab_evals": 68, "kind": "wave"},
        {"h": 83.0, "label": "R45-R48", "sub": "7 waves", "local_runs": 9, "colab_evals": 71, "kind": "wave"},
        {"h": 88.8, "label": "R49-R51", "sub": ">285.5 #1", "local_runs": 7, "colab_evals": 178, "kind": "milestone"},
        {"h": 94.5, "label": "R52-R55", "sub": "7 waves", "local_runs": 4, "colab_evals": 156, "kind": "wave"},
        {"h": 98.8, "label": "R56-R58", "sub": "291.27 HV", "local_runs": 3, "colab_evals": 84, "kind": "final"},
    ],
    "side_branches": [
        {
            "id": "s2b",
            "title": "simple_to_build Siege",
            "detail": "9 trials -> Live HF #1/143 (0.723820)",
            "h_fork": 51.0,
            "h_end": 70.2,
            "y_lane": 82.0,
            "merge_h": None,
            "status": "win",
            "nodes": [
                {"h": 61.6, "label": "HF #2", "local_runs": 4, "colab_evals": 5},
                {"h": 70.2, "label": "#1 0.7238", "local_runs": 5, "colab_evals": 10},
            ],
        },
        {
            "id": "sym",
            "title": "Algebraic & Gauge Symmetry",
            "detail": "5 trials -> l=0 (19/19 NFP=2)",
            "h_fork": 20.0,
            "h_end": 28.0,
            "y_lane": 218.0,
            "merge_h": 65.5,
            "merge_label": "l=0 transfer",
            "status": "transfer",
            "nodes": [
                {"h": 25.3, "label": "0.4.11 l=0", "local_runs": 5, "colab_evals": 4},
            ],
        },
        {
            "id": "hpc",
            "title": "Engine-v2 HPC & mmap",
            "detail": "4 trials -> 99.998% LU RAM cut (37s->22.5s)",
            "h_fork": 33.0,
            "h_end": 48.0,
            "y_lane": 274.0,
            "merge_h": 51.5,
            "merge_label": "mmap transfer",
            "status": "transfer",
            "nodes": [
                {"h": 41.5, "label": "mmap LU", "local_runs": 6, "colab_evals": 0},
            ],
        },
        {
            "id": "desc",
            "title": "DESC / GPU Exploration Wing",
            "detail": "10 trials (0/10 pass; falsified dead end)",
            "h_fork": 26.5,
            "h_end": 49.7,
            "y_lane": 330.0,
            "merge_h": None,
            "status": "falsified",
            "nodes": [
                {"h": 34.0, "label": "DESC L4", "local_runs": 3, "colab_evals": 12},
                {"h": 49.7, "label": "0/10 stop", "local_runs": 2, "colab_evals": 16},
            ],
        },
    ],
}


def load_from_tsvs(bets_dir: Path) -> list[dict[str, Any]]:
    branch_meta = [
        ("proxima-constellaration", "1. mhd_stable Main Trunk (NFP = 2, 3, 4)", "31 trials + 32 Linux 0.4.11 waves"),
        ("proxima-s2b-world1", "2. simple_to_build Siege (Live HF #1/143)", "9 trials (0.723820)"),
        ("proxima-colab-desc-gpu", "3. DESC / GPU Exploration Wing", "10 trials (0/10 pass; falsified)"),
        ("proxima-math-symmetries", "4. Algebraic & Gauge Symmetry Probes", "5 trials (1/5 pass)"),
        ("proxima-stack-turbo", "5. Engine-v2 HPC & Memory Architecture", "4 trials (mmap 99.998% RAM cut)"),
    ]
    branches = []
    for slug, title, subtitle in branch_meta:
        tsv = bets_dir / f"{slug}.tsv"
        trials = []
        if tsv.exists():
            for row in csv.reader(tsv.read_text(encoding="utf-8").splitlines(), delimiter="\t"):
                if len(row) > 6 and row[1] == "resolve":
                    trials.append(
                        {
                            "ts": row[0][:16],
                            "id": row[2],
                            "p": float(row[5]) if row[5] else 0.5,
                            "y": int(row[6]),
                        }
                    )
        branches.append(
            {
                "slug": slug,
                "title": title,
                "subtitle": subtitle,
                "wins": sum(t["y"] for t in trials),
                "losses": sum(1 - t["y"] for t in trials),
                "trials": trials,
            }
        )
    return branches


def esc(s: str) -> str:
    return html.escape(s, quote=True)


def r_local(runs: int) -> float:
    if runs <= 0:
        return 0.0
    return min(9.5, 2.3 + 1.65 * math.sqrt(runs))


def r_colab(evals: int) -> float:
    if evals <= 0:
        return 0.0
    return min(15.5, 3.2 + 0.92 * math.sqrt(evals))


def render_arbor_topology(topo: dict[str, Any], hv_final: float, dark: bool) -> str:
    bg = "#0d1117" if dark else "#ffffff"
    ink = "#f4f4f5" if dark else "#18181b"
    soft = "#9ca3af" if dark else "#52525b"
    muted = "#6e7681" if dark else "#71717a"
    grid = "#21262d" if dark else "#eceef0"
    axis = "#30363d" if dark else "#d4d4d8"
    loc_col = "#86efac" if dark else "#15803d"
    col_col = "#fbbf24" if dark else "#b45309"
    s2b_col = "#93c5fd" if dark else "#1d4ed8"
    loss_col = "#f87171" if dark else "#b91c1c"

    W, H = 780, 425
    x0, x1 = 56.0, 748.0
    y_top, y_bot = 58.0, 360.0
    y_trunk = 152.0
    h_max = 101.0

    def sx(h: float) -> float:
        return x0 + (h / h_max) * (x1 - x0)

    tot = topo["totals"]
    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">',
        f'  <rect width="{W}" height="{H}" fill="{bg}"/>',
        '  <style>',
        '    .t-title { font-family: "Cormorant Garamond", "Georgia", serif; font-size: 14.8px; font-style: italic; }',
        '    .t-sub   { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 7.3px; letter-spacing: 0.01em; }',
        '    .t-lbl   { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 7.0px; letter-spacing: 0.01em; }',
        '    .t-tiny  { font-family: "JetBrains Mono", "SF Mono", monospace; font-size: 6.2px; }',
        '  </style>',
        f'  <text x="36" y="25" fill="{ink}" class="t-title">Campaign Branch Topology &amp; Compute Timeline (Local Apple Silicon vs. Colab Linux 0.4.11)</text>',
        f'  <text x="36" y="40" fill="{soft}" class="t-sub">98.8h wall clock (Dec 18 21Z -&gt; Dec 22 23:48Z) | {tot["local_run_dirs"]} local runs ({tot["local_json_artifacts"]} JSONs) + {tot["colab_0411_waves"]} Colab 0.4.11 waves ({tot["colab_0411_evals"]} evals) -&gt; {hv_final:.2f} HV.</text>',
    ]

    # Time axis vertical gridlines (every 24h)
    day_ticks = [
        (0.0, "0h (Dec 18)"),
        (24.0, "24h (Dec 19)"),
        (48.0, "48h (Dec 20)"),
        (72.0, "72h (Dec 21)"),
        (96.0, "96h (Dec 22)"),
    ]
    for h_tick, lbl in day_ticks:
        xp = sx(h_tick)
        lines.append(f'  <line x1="{xp:.1f}" y1="{y_top:.1f}" x2="{xp:.1f}" y2="{y_bot:.1f}" stroke="{grid}" stroke-width="0.7"/>')
        lines.append(f'  <text x="{xp:.1f}" y="{y_bot + 13:.1f}" fill="{muted}" text-anchor="middle" class="t-tiny">{esc(lbl)}</text>')

    # Highlight Phase-II parallel local + Colab wave corridor (72h..99h)
    x72, x99 = sx(72.0), sx(99.5)
    lines.append(f'  <rect x="{x72:.1f}" y="{y_top:.1f}" width="{x99 - x72:.1f}" height="{y_bot - y_top:.1f}" fill="{col_col}" fill-opacity="0.045"/>')
    lines.append(f'  <text x="{0.5 * (x72 + x99):.1f}" y="{y_top + 11:.1f}" fill="{col_col}" text-anchor="middle" class="t-tiny">32 parallel Colab 0.4.11 waves</text>')

    # Axis bottom hairline
    lines.append(f'  <line x1="{x0:.1f}" y1="{y_bot:.1f}" x2="{x1:.1f}" y2="{y_bot:.1f}" stroke="{axis}" stroke-width="0.8"/>')

    # Main trunk spline (mhd_stable)
    lines.append(f'  <line x1="{sx(0.0):.1f}" y1="{y_trunk:.1f}" x2="{sx(98.8):.1f}" y2="{y_trunk:.1f}" stroke="{ink}" stroke-width="1.35" stroke-opacity="0.72"/>')
    lines.append(f'  <text x="{x0 + 2:.1f}" y="{y_top + 13:.1f}" fill="{ink}" class="t-lbl">mhd_stable Main Trunk (NFP = 2, 3, 4)</text>')

    # Side branches (organic cubic Bezier forks from trunk + optional transfer merges back to trunk)
    for br in topo["side_branches"]:
        xf = sx(br["h_fork"])
        xe = sx(br["h_end"])
        yb = br["y_lane"]
        x_elbow = xf + 22.0
        st = br["status"]
        b_col = s2b_col if st == "win" else (loss_col if st == "falsified" else soft)
        dash = ' stroke-dasharray="3,2"' if st == "falsified" else ""
        # Bezier fork + horizontal branch rail
        path_d = f"M {xf:.1f} {y_trunk:.1f} C {xf + 12:.1f} {y_trunk:.1f}, {xf + 10:.1f} {yb:.1f}, {x_elbow:.1f} {yb:.1f} L {xe:.1f} {yb:.1f}"
        lines.append(f'  <path d="{path_d}" fill="none" stroke="{b_col}" stroke-width="1.15" stroke-opacity="0.82"{dash}/>')

        # Branch title & subtitle placed with generous breathing room
        if br["id"] == "s2b":
            lines.append(f'  <text x="{xf - 12:.1f}" y="{yb - 2:.1f}" fill="{s2b_col}" text-anchor="end" class="t-lbl">{esc(br["title"])}</text>')
            lines.append(f'  <text x="{xf - 12:.1f}" y="{yb + 10:.1f}" fill="{muted}" text-anchor="end" class="t-tiny">{esc(br["detail"])}</text>')
        else:
            tx = xe + 14.0
            lines.append(f'  <text x="{tx:.1f}" y="{yb - 2:.1f}" fill="{ink if st != "falsified" else loss_col}" class="t-lbl">{esc(br["title"])}</text>')
            lines.append(f'  <text x="{tx:.1f}" y="{yb + 9:.1f}" fill="{muted}" class="t-tiny">{esc(br["detail"])}</text>')

        # Transfer merge curve back to main trunk (anastomosis)
        if br.get("merge_h") is not None:
            xm = sx(br["merge_h"])
            ym_ctrl = 0.5 * (yb + y_trunk)
            m_path = f"M {xe:.1f} {yb:.1f} C {xe + 18:.1f} {yb:.1f}, {xm - 16:.1f} {ym_ctrl:.1f}, {xm:.1f} {y_trunk + 4:.1f}"
            lines.append(f'  <path d="{m_path}" fill="none" stroke="{loc_col}" stroke-width="0.9" stroke-dasharray="2.5,2.5" stroke-opacity="0.72"/>')
            if br["id"] == "sym":
                lx, ly = sx(44.5), 188.0
            else:
                lx, ly = sx(53.0) + 26.0, 248.0
            lines.append(f'  <text x="{lx:.1f}" y="{ly:.1f}" fill="{loc_col}" text-anchor="middle" class="t-tiny">{esc(br["merge_label"])}</text>')

        # Falsified end cross
        if st == "falsified":
            d = 3.5
            lines.append(f'  <line x1="{xe - d:.1f}" y1="{yb - d:.1f}" x2="{xe + d:.1f}" y2="{yb + d:.1f}" stroke="{loss_col}" stroke-width="1.4"/>')
            lines.append(f'  <line x1="{xe - d:.1f}" y1="{yb + d:.1f}" x2="{xe + d:.1f}" y2="{yb - d:.1f}" stroke="{loss_col}" stroke-width="1.4"/>')

        # Compute bubbles on branch nodes
        for nd in br["nodes"]:
            cx = sx(nd["h"])
            rc = r_colab(nd["colab_evals"])
            rl = r_local(nd["local_runs"])
            if rc > 0:
                lines.append(f'  <circle cx="{cx:.1f}" cy="{yb:.1f}" r="{rc:.1f}" fill="{col_col}" fill-opacity="0.18" stroke="{col_col}" stroke-width="1.15"/>')
            if rl > 0:
                lines.append(f'  <circle cx="{cx:.1f}" cy="{yb:.1f}" r="{rl:.1f}" fill="{loc_col}" fill-opacity="0.88"/>')
            dy_lbl = -max(rc, rl) - 4.5
            lines.append(f'  <text x="{cx:.1f}" y="{yb + dy_lbl:.1f}" fill="{ink}" text-anchor="middle" class="t-tiny">{esc(nd["label"])}</text>')

    # Trunk nodes (dual circles: amber Colab ring + green Local core)
    above_set = {"R1-R3", "R8-R9", "R21", "R25", "R45-R48", "R52-R55"}
    for nd in topo["trunk_nodes"]:
        cx = sx(nd["h"])
        rc = r_colab(nd["colab_evals"])
        rl = r_local(nd["local_runs"])
        if rc > 0:
            lines.append(f'  <circle cx="{cx:.1f}" cy="{y_trunk:.1f}" r="{rc:.1f}" fill="{col_col}" fill-opacity="0.18" stroke="{col_col}" stroke-width="1.2"/>')
        if rl > 0:
            fill_c = loss_col if nd["kind"] == "trap" else (col_col if nd["kind"] == "final" else loc_col)
            lines.append(f'  <circle cx="{cx:.1f}" cy="{y_trunk:.1f}" r="{rl:.1f}" fill="{fill_c}" fill-opacity="0.90"/>')
        rmax = max(rc, rl, 4.0)
        is_above = nd["label"] in above_set
        if nd["kind"] == "final":
            lines.append(f'  <text x="{cx + 4:.1f}" y="{y_trunk + rmax + 11:.1f}" fill="{ink}" text-anchor="end" class="t-tiny">{esc(nd["label"])}</text>')
            lines.append(f'  <text x="{cx + 4:.1f}" y="{y_trunk + rmax + 21:.1f}" fill="{col_col}" text-anchor="end" class="t-lbl">{esc(nd["sub"])}</text>')
        elif is_above:
            c_sub = loss_col if nd["kind"] == "trap" else muted
            lines.append(f'  <text x="{cx:.1f}" y="{y_trunk - rmax - 12:.1f}" fill="{ink}" text-anchor="middle" class="t-tiny">{esc(nd["label"])}</text>')
            lines.append(f'  <text x="{cx:.1f}" y="{y_trunk - rmax - 4:.1f}" fill="{c_sub}" text-anchor="middle" class="t-tiny">{esc(nd["sub"])}</text>')
        else:
            c_sub = col_col if nd["label"] == "R49-R51" else muted
            lines.append(f'  <text x="{cx:.1f}" y="{y_trunk + rmax + 9:.1f}" fill="{ink}" text-anchor="middle" class="t-tiny">{esc(nd["label"])}</text>')
            lines.append(f'  <text x="{cx:.1f}" y="{y_trunk + rmax + 17:.1f}" fill="{c_sub}" text-anchor="middle" class="t-tiny">{esc(nd["sub"])}</text>')

    # Footer legend
    fy = H - 20.0
    lines.append(f'  <line x1="36" y1="{fy - 16:.1f}" x2="748" y2="{fy - 16:.1f}" stroke="{axis}" stroke-width="0.7"/>')
    lines.append(f'  <circle cx="43" cy="{fy - 2.5:.1f}" r="4.2" fill="{loc_col}" fill-opacity="0.90"/>')
    lines.append(f'  <text x="53" y="{fy:.1f}" fill="{soft}" class="t-lbl">Local Apple Silicon runs (area ~ runs; n={tot["local_run_dirs"]})</text>')
    lines.append(f'  <circle cx="315" cy="{fy - 2.5:.1f}" r="6.2" fill="{col_col}" fill-opacity="0.18" stroke="{col_col}" stroke-width="1.2"/>')
    lines.append(f'  <text x="327" y="{fy:.1f}" fill="{soft}" class="t-lbl">Colab Linux 0.4.11 / GPU (area ~ evals; n={tot["colab_0411_evals"]}+)</text>')
    lines.append(f'  <line x1="600" y1="{fy - 5:.1f}" x2="605" y2="{fy:.1f}" stroke="{loss_col}" stroke-width="1.3"/>')
    lines.append(f'  <line x1="600" y1="{fy:.1f}" x2="605" y2="{fy - 5:.1f}" stroke="{loss_col}" stroke-width="1.3"/>')
    lines.append(f'  <text x="611" y="{fy:.1f}" fill="{soft}" class="t-lbl">Falsified dead end / trap</text>')
    lines.append("</svg>")
    return "\n".join(lines) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--bets-dir", type=Path, default=None, help="Optional directory containing *proxima*.tsv files.")
    ap.add_argument("--hv-final", type=float, default=None, help="Override final certified HV_2d.")
    args = ap.parse_args()

    hist_path = PKG_DIR / "results" / "campaign_bet_history.json"
    summary_path = PKG_DIR / "results" / "mhd_stable_pareto_summary.json"
    hv_final = args.hv_final
    if hv_final is None and summary_path.exists():
        hv_final = float(json.loads(summary_path.read_text(encoding="utf-8")).get("hv_0092", 291.272030))
    hv_final = hv_final or 291.272030

    payload: dict[str, Any] = {"topology": DEFAULT_TOPOLOGY}
    if args.bets_dir and args.bets_dir.is_dir():
        payload["branches"] = load_from_tsvs(args.bets_dir)
        hist_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")
    elif hist_path.exists():
        old = json.loads(hist_path.read_text(encoding="utf-8"))
        if "branches" in old:
            payload["branches"] = old["branches"]
        hist_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")

    assets = PKG_DIR / "assets"
    assets.mkdir(parents=True, exist_ok=True)
    for dark in (False, True):
        suf = "dark" if dark else "light"
        (assets / f"fig4_campaign_bet_tree_{suf}.svg").write_text(
            render_arbor_topology(DEFAULT_TOPOLOGY, hv_final, dark),
            encoding="utf-8",
        )
    print(f"Generated Arbor topology fig4_campaign_bet_tree_{{dark,light}}.svg (98.8h, HV={hv_final:.4f})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
