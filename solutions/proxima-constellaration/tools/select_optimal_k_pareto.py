#!/usr/bin/env python3
"""Exact O(K * N^2) 2D-Hypervolume Dynamic-Programming Subset Selector for ConStellaration mhd_stable.

Selects an exact hypervolume-maximizing subset of size K (e.g. K = 20 for constellaration-bench-v2
MAX_NUMBER_OF_MULTI_DESIGN_DESIGNS = 20) from a certified N-point Pareto front {(A_i, L_i)}, where:
  - A_i = aspect ratio (minimized, reference cap A_ref = 20.0),
  - L_i = minimum normalized magnetic gradient scale length L_grad_B (maximized, reference floor L_ref = -1.0).

Also benchmarks the exact DP subset directly against uniform-in-aspect-ratio subsampling
(proximafusion/constellaration PR #228 `sample_by_aspect_ratio`) and runs a 3-vector `--crash-test`.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

A_REF_DEFAULT = 20.0
L_REF_DEFAULT = -1.0


def filter_pareto_2d(
    points: list[dict[str, Any]],
    a_ref: float = A_REF_DEFAULT,
    l_ref: float = L_REF_DEFAULT,
    feas_cap: float = 0.01,
) -> list[dict[str, Any]]:
    """Filters feasible points (feas <= feas_cap, A <= a_ref, L > l_ref) to the strict non-dominated front."""
    cands = []
    for p in points:
        a = float(p.get("A", p.get("aspect")))
        l_val = float(p.get("L", p.get("L_26", p.get("L_grad_B"))))
        feas = float(p.get("feas", p.get("feasibility", 0.0)))
        if feas <= feas_cap and a <= a_ref and l_val > l_ref:
            item = dict(p)
            item["A"] = a
            item["L"] = l_val
            item["feas"] = feas
            cands.append(item)
    cands.sort(key=lambda r: (r["A"], -r["L"]))
    front: list[dict[str, Any]] = []
    best_l = l_ref
    for item in cands:
        if item["L"] > best_l:
            front.append(item)
            best_l = item["L"]
    return front


def compute_hv_2d(
    front: list[dict[str, Any]],
    a_ref: float = A_REF_DEFAULT,
    l_ref: float = L_REF_DEFAULT,
) -> float:
    """Computes exact 2D staircase hypervolume dominated by `front` relative to (a_ref, l_ref)."""
    pf = filter_pareto_2d(front, a_ref=a_ref, l_ref=l_ref, feas_cap=1e9)
    if not pf:
        return 0.0
    total = 0.0
    for idx, pt in enumerate(pf):
        a_next = pf[idx + 1]["A"] if idx + 1 < len(pf) else a_ref
        if a_next > pt["A"]:
            total += (a_next - pt["A"]) * (pt["L"] - l_ref)
    return total


def sample_by_aspect_ratio_pr228(
    front: list[dict[str, Any]],
    k: int = 20,
) -> list[dict[str, Any]]:
    """Reproduces proximafusion/constellaration PR #228 uniform-in-aspect-ratio greedy subsampler."""
    if len(front) <= k:
        return list(front)
    order = sorted(range(len(front)), key=lambda i: front[i]["A"])
    ratios = [front[i]["A"] for i in order]
    low, high = ratios[0], ratios[-1]
    targets = [low + (high - low) * idx / (k - 1) for idx in range(k)] if k > 1 else [low]
    taken: set[int] = set()
    for target in targets:
        best_j = min(
            (j for j in range(len(order)) if j not in taken),
            key=lambda j: (abs(ratios[j] - target), j),
        )
        taken.add(best_j)
    return [front[order[j]] for j in sorted(taken)]


def select_exact_dp_k(
    front: list[dict[str, Any]],
    k: int = 20,
    a_ref: float = A_REF_DEFAULT,
    l_ref: float = L_REF_DEFAULT,
) -> list[dict[str, Any]]:
    """Selects the exact hypervolume-maximizing subset of size <= k in O(k * N^2) time."""
    pf = filter_pareto_2d(front, a_ref=a_ref, l_ref=l_ref, feas_cap=1e9)
    n = len(pf)
    if n <= k or k <= 0:
        return pf[: max(0, k)]

    dp = [[-1e18] * n for _ in range(k + 1)]
    nxt = [[-1] * n for _ in range(k + 1)]

    for i in range(n):
        dp[1][i] = (a_ref - pf[i]["A"]) * (pf[i]["L"] - l_ref)

    for step in range(2, k + 1):
        for i in range(n - step + 1):
            best_val = -1e18
            best_j = -1
            height_i = pf[i]["L"] - l_ref
            a_i = pf[i]["A"]
            for j in range(i + 1, n - step + 2):
                cand = (pf[j]["A"] - a_i) * height_i + dp[step - 1][j]
                if cand > best_val:
                    best_val = cand
                    best_j = j
            dp[step][i] = best_val
            nxt[step][i] = best_j

    start = max(range(n - k + 1), key=lambda i: dp[k][i])
    selected: list[dict[str, Any]] = []
    cur = start
    for step in range(k, 0, -1):
        selected.append(pf[cur])
        cur = nxt[step][cur]
    return selected


def run_crash_test() -> None:
    """Runs 3 deterministic verification & negative-control checks."""
    # Vector 1: Exactness against brute-force combinations on a 12-point non-uniform 3-regime curve
    import itertools

    toy = [
        {"A": 5.0, "L": 3.8, "feas": 0.008},
        {"A": 5.4, "L": 4.6, "feas": 0.008},
        {"A": 6.2, "L": 6.0, "feas": 0.008},
        {"A": 6.6, "L": 7.7, "feas": 0.008},
        {"A": 6.9, "L": 8.3, "feas": 0.008},
        {"A": 7.9, "L": 9.2, "feas": 0.008},
        {"A": 9.2, "L": 12.7, "feas": 0.008},
        {"A": 11.4, "L": 16.0, "feas": 0.008},
        {"A": 12.5, "L": 18.3, "feas": 0.008},
        {"A": 13.2, "L": 19.8, "feas": 0.008},
        {"A": 16.5, "L": 25.4, "feas": 0.008},
        {"A": 19.5, "L": 31.8, "feas": 0.008},
    ]
    dp5 = select_exact_dp_k(toy, k=5)
    hv_dp5 = compute_hv_2d(dp5)
    hv_bf5 = max(compute_hv_2d(list(sub)) for sub in itertools.combinations(toy, 5))
    assert abs(hv_dp5 - hv_bf5) <= 1e-12, f"DP mismatch vs brute-force: {hv_dp5} != {hv_bf5}"

    # Vector 2: DP-5 strictly dominates or equals uniform-A subsampling
    hv_unif5 = compute_hv_2d(sample_by_aspect_ratio_pr228(toy, k=5))
    assert hv_dp5 >= hv_unif5 + 1e-6, f"Expected DP > uniform-A on clustered phase jumps: {hv_dp5} vs {hv_unif5}"

    # Vector 3: Negative control - infeasible point (feas = 0.02 > 0.01) MUST be rejected by filter_pareto_2d
    corrupted = list(toy) + [{"A": 4.0, "L": 40.0, "feas": 0.020}]
    pf_clean = filter_pareto_2d(corrupted, feas_cap=0.01)
    assert all(p["A"] >= 5.0 for p in pf_clean), "Negative control failed: infeasible point leaked into Pareto front!"
    print(f"[CRASH-TEST PASS] 3/3 checks passed (brute-force parity diff={abs(hv_dp5 - hv_bf5):.2e}, DP5={hv_dp5:.4f} > unif5={hv_unif5:.4f}).")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--input", type=Path, help="Input JSON containing list of Pareto dicts with A, L, feas (and optional boundary_json).")
    ap.add_argument("--k", type=int, default=20, help="Target subset size K (default: 20 for constellaration-bench-v2).")
    ap.add_argument("--feas-cap", type=float, default=0.0092, help="Feasibility threshold (default: 0.0092).")
    ap.add_argument("--out-hf-json", type=Path, help="Optional output path for HF list[str] boundary_json submission.")
    ap.add_argument("--crash-test", action="store_true", help="Run 3-vector brute-force parity and negative-control test.")
    args = ap.parse_args()

    if args.crash_test:
        run_crash_test()
        if not args.input:
            return 0

    if not args.input:
        ap.error("--input is required unless --crash-test is passed.")

    raw = json.loads(args.input.read_text(encoding="utf-8"))
    pts = raw["pareto_points"] if isinstance(raw, dict) and "pareto_points" in raw else raw
    pf = filter_pareto_2d(pts, feas_cap=args.feas_cap)
    hv_full = compute_hv_2d(pf)
    dp_sub = select_exact_dp_k(pf, k=args.k)
    unif_sub = sample_by_aspect_ratio_pr228(pf, k=args.k)
    hv_dp = compute_hv_2d(dp_sub)
    hv_unif = compute_hv_2d(unif_sub)

    print(f"Full Pareto front (n={len(pf)}, feas<={args.feas_cap}): HV_2d = {hv_full:.6f}")
    print(f"PR #228 uniform-A (K={args.k}):                   HV_2d = {hv_unif:.6f} ({hv_unif - hv_full:+.6f} vs full)")
    print(f"Exact O(K*N^2) DP (K={args.k}):                   HV_2d = {hv_dp:.6f} ({hv_dp - hv_full:+.6f} vs full, +{hv_dp - hv_unif:.6f} vs uniform-A)")

    if args.out_hf_json:
        bjs = [p["boundary_json"] for p in dp_sub if "boundary_json" in p]
        if len(bjs) != len(dp_sub):
            print("WARNING: Not all input entries contain 'boundary_json'; skipping HF JSON export.", file=sys.stderr)
        else:
            assert all(isinstance(b, str) for b in bjs), "HF Space schema requires list[str] elements!"
            args.out_hf_json.parent.mkdir(parents=True, exist_ok=True)
            args.out_hf_json.write_text(json.dumps(bjs), encoding="utf-8")
            print(f"Wrote {len(bjs)}-boundary HF list[str] JSON -> {args.out_hf_json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
