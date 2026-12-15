#!/usr/bin/env python3
"""PROOFER v26 (V26-07 Wave 7 — Step 0) — Honest Same-Harness Market Baseline (`PyVRP` / `HGS-CVRP`).

STRICT CLEAN-ROOM ISOLATION:
- External benchmark competitor ONLY (`work/.venv_pyvrp`).
- NEVER imported or called by any `we*` / `clss*` / `laguerre*` From-Scratch solver.
- Uses exact TSPLIB / CVRPLIB half-up integer EUC_2D rounding `floor(hypot(dx, dy) + 0.5)` and verifies
  every `120s` and `300s` solution through `tools/cvrp_verify.py` (`0` integer discrepancy asserted).
- Enforces MacBook Thermal Lock (`K11`): `OMP/OPENBLAS/MKL/VECLIB_NUM_THREADS=1`, `<= 3` single-thread
  worker processes max at any moment.
"""

from __future__ import annotations

import argparse
import concurrent.futures as cf
import importlib.metadata
import json
import math
import os
import pathlib
import sys
import time
from typing import Dict, List, Optional, Tuple

os.environ["OMP_NUM_THREADS"] = "1"
os.environ["OPENBLAS_NUM_THREADS"] = "1"
os.environ["MKL_NUM_THREADS"] = "1"
os.environ["VECLIB_MAXIMUM_THREADS"] = "1"
os.environ["NUMEXPR_NUM_THREADS"] = "1"

import numpy as np
import pyvrp
from pyvrp import (
    IteratedLocalSearch,
    IteratedLocalSearchCallbacks,
    IteratedLocalSearchParams,
    PenaltyManager,
    SolveParams,
)
from pyvrp._pyvrp import RandomNumberGenerator, Solution
from pyvrp.search import LocalSearch, PerturbationManager, compute_neighbours

ROOT = pathlib.Path(__file__).resolve().parent.parent
PYVRP_VERSION = importlib.metadata.version("pyvrp")
sys.path.insert(0, str(ROOT / "tools"))
import cvrp_verify as cv


def tsplib_nint_array(vals: np.ndarray | float | int) -> np.ndarray | int:
    """Official TSPLIB / CVRPLIB half-up rounding: floor(x + 0.5)."""
    arr = np.asarray(vals)
    if np.issubdtype(arr.dtype, np.integer):
        return arr.astype(np.int64) if arr.ndim > 0 else int(arr)
    out = np.floor(arr.astype(np.float64) + 0.5).astype(np.int64)
    return out if arr.ndim > 0 else int(out)


def extract_cvrplib_routes(sol: Solution) -> List[List[int]]:
    """Extract 1-based CVRPLIB customer routes (`1..n`) from a PyVRP Solution."""
    routes: List[List[int]] = []
    for rt in sol.routes():
        custs = [int(act.idx) + 1 for act in rt if act.is_client()]
        if custs:
            routes.append(custs)
    return routes


class WallClockStop:
    """Wall-clock stopping criterion anchored to total solve start `t0` (including setup & initial LS)."""

    def __init__(self, t0: float, max_runtime_s: float) -> None:
        self.t0 = t0
        self.max_runtime_s = max_runtime_s

    def __call__(self, best_cost: int) -> bool:
        return (time.perf_counter() - self.t0) >= self.max_runtime_s


class CheckpointCallbacks(IteratedLocalSearchCallbacks):
    """Captures exact trajectory-identical best feasible solution at `t_ckpt_s` inside a `t_final_s` run."""

    def __init__(self, t0: float, t_ckpt_s: float, init_best: Solution) -> None:
        self.t0 = t0
        self.t_ckpt_s = t_ckpt_s
        self.ckpt_recorded = False
        self.ckpt_elapsed_s: float = 0.0
        self.ckpt_iters: int = 0
        self.ckpt_routes: Optional[List[List[int]]] = (
            extract_cvrplib_routes(init_best) if init_best.is_feasible() else None
        )
        self.ckpt_pyvrp_dist: Optional[int] = (
            int(init_best.distance()) if init_best.is_feasible() else None
        )
        self._iters = 0

    def on_iteration(self, current, candidate, best: Solution, cost_evaluator) -> None:
        self._iters += 1
        if not self.ckpt_recorded:
            el = time.perf_counter() - self.t0
            if el >= self.t_ckpt_s:
                self.ckpt_recorded = True
                self.ckpt_elapsed_s = el
                self.ckpt_iters = self._iters
                if best.is_feasible():
                    self.ckpt_routes = extract_cvrplib_routes(best)
                    self.ckpt_pyvrp_dist = int(best.distance())


def run_single_pyvrp_instance(
    task: Tuple[str, str, int, Optional[int], float, float, int]
) -> dict:
    name, vrp_str, bks_ref, our_prev_best, t_ckpt_s, t_final_s, seed = task
    vrp_path = pathlib.Path(vrp_str)
    inst = cv.parse_vrp(vrp_path)
    n_cust = inst.dimension - 1

    # Start honest total wall-clock timer BEFORE building ProblemData / neighbours / initial solution
    t0 = time.perf_counter()
    data = pyvrp.read(vrp_path, round_func=tsplib_nint_array)

    # Ensure unconstrained CVRPLIB fleet availability (num_available == num_clients)
    vts = data.vehicle_types()
    if sum(vt.num_available for vt in vts) < n_cust:
        vt0 = vts[0].replace(num_available=n_cust)
        data = data.replace(vehicle_types=[vt0])

    # Build exactTSPLIB half-up EUC_2D distance matrix from inst.coords to guarantee 0 rounding drift
    xs = np.empty(n_cust + 1, dtype=np.float64)
    ys = np.empty(n_cust + 1, dtype=np.float64)
    xs[0], ys[0] = inst.coords[1]
    for c in range(1, n_cust + 1):
        xs[c], ys[c] = inst.coords[c + 1]
    dx = xs[:, None] - xs[None, :]
    dy = ys[:, None] - ys[None, :]
    dmat = np.floor(np.hypot(dx, dy) + 0.5).astype(np.int64)
    np.fill_diagonal(dmat, 0)
    data = data.replace(distance_matrices=[dmat], duration_matrices=[dmat])

    base_params = SolveParams()
    rng = RandomNumberGenerator(seed=seed)
    neighbours = compute_neighbours(data, base_params.neighbourhood)
    perturbation = PerturbationManager(base_params.perturbation)
    ls = LocalSearch(data, rng, neighbours, perturbation)
    for op in base_params.operators:
        if op.supports(data):
            ls.add_operator(op(data))

    penalties = base_params.penalty.midpoint_penalties(data)
    pm = PenaltyManager(penalties, base_params.penalty)

    rnd_sol = Solution.make_random(data, rng)
    init_sol = ls(rnd_sol, pm.max_cost_evaluator(), exhaustive=True)
    t_setup = time.perf_counter() - t0

    cb = CheckpointCallbacks(t0=t0, t_ckpt_s=t_ckpt_s, init_best=init_sol)
    ils_params = IteratedLocalSearchParams(
        num_iters_no_improvement=base_params.ils.num_iters_no_improvement,
        history_length=base_params.ils.history_length,
        exhaustive_on_best=base_params.ils.exhaustive_on_best,
        callbacks=cb,
    )
    algo = IteratedLocalSearch(data, pm, ls, init_sol, ils_params)
    stop = WallClockStop(t0=t0, max_runtime_s=t_final_s)
    res = algo.run(stop=stop, collect_stats=False, display=False)
    total_elapsed = time.perf_counter() - t0

    if not res.is_feasible():
        raise RuntimeError(f"PyVRP failed to find feasible solution on {name}")

    routes_final = extract_cvrplib_routes(res.best)
    ver_final = cv.verify_solution(inst, routes_final, int(res.best.distance()))
    if not ver_final["ok"]:
        raise RuntimeError(f"PyVRP final solution failed cvrp_verify on {name}: {ver_final['errors']}")

    if cb.ckpt_routes is None:
        cb.ckpt_routes = routes_final
        cb.ckpt_pyvrp_dist = int(res.best.distance())
        cb.ckpt_elapsed_s = total_elapsed
        cb.ckpt_iters = res.num_iterations

    ver_ckpt = cv.verify_solution(inst, cb.ckpt_routes, cb.ckpt_pyvrp_dist)
    if not ver_ckpt["ok"]:
        raise RuntimeError(f"PyVRP 120s checkpoint failed cvrp_verify on {name}: {ver_ckpt['errors']}")

    c120 = int(ver_ckpt["cost_nint"])
    c300 = int(ver_final["cost_nint"])

    return {
        "instance": name,
        "n_customers": n_cust,
        "capacity": inst.capacity,
        "bks_catalog": bks_ref,
        "our_wave6_best": our_prev_best,
        "pyvrp_version": PYVRP_VERSION,
        "seed": seed,
        "setup_time_s": round(t_setup, 3),
        "budget_120s": {
            "target_s": t_ckpt_s,
            "elapsed_s": round(cb.ckpt_elapsed_s, 3),
            "iterations": cb.ckpt_iters,
            "cost_nint": c120,
            "n_routes": ver_ckpt["n_routes"],
            "delta_vs_bks": c120 - bks_ref,
            "gap_pct": round(100.0 * (c120 - bks_ref) / bks_ref, 4),
            "verified_ok": ver_ckpt["ok"],
            "banker_diff": ver_ckpt["rounding_diff_nint_vs_banker"],
        },
        "budget_300s": {
            "target_s": t_final_s,
            "elapsed_s": round(total_elapsed, 3),
            "iterations": int(res.num_iterations),
            "cost_nint": c300,
            "n_routes": ver_final["n_routes"],
            "delta_vs_bks": c300 - bks_ref,
            "gap_pct": round(100.0 * (c300 - bks_ref) / bks_ref, 4),
            "verified_ok": ver_final["ok"],
            "banker_diff": ver_final["rounding_diff_nint_vs_banker"],
        },
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Honest Same-Harness PyVRP Market Baseline")
    ap.add_argument("--smoke", action="store_true", help="2s smoke test on XL-n1048-k237")
    ap.add_argument("--t1", type=float, default=120.0)
    ap.add_argument("--t2", type=float, default=300.0)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--workers", type=int, default=3, help="Max concurrent single-thread workers (<= 3 per K11)")
    ap.add_argument("--part", choices=["1", "2", "all"], default="all", help="Split 5 instances into <=305s foreground batches")
    args = ap.parse_args()

    max_workers = max(1, min(3, int(args.workers)))
    ed = ROOT / "work" / "extra_data" / "instances"
    di = ROOT / "data" / "instances"

    if args.smoke:
        row = run_single_pyvrp_instance(
            ("XL-n1048-k237", str(di / "XL-n1048-k237.vrp"), 380090, 380419, 1.0, 2.5, args.seed)
        )
        print(json.dumps(row, indent=2))
        return 0

    all_targets = [
        ("XL-n1094-k157", str(ed / "XL-n1094-k157.vrp"), 112431, 112523, args.t1, args.t2, args.seed),
        ("XL-n1561-k75", str(ed / "XL-n1561-k75.vrp"), 101540, 101702, args.t1, args.t2, args.seed),
        ("XL-n1048-k237", str(di / "XL-n1048-k237.vrp"), 380090, 380419, args.t1, args.t2, args.seed),
        ("XL-n3287-k30", str(di / "XL-n3287-k30.vrp"), 40190, 40782, args.t1, args.t2, args.seed),
        ("XL-n3408-k524", str(di / "XL-n3408-k524.vrp"), 678002, None, args.t1, args.t2, args.seed),
    ]
    if args.part == "1":
        targets = all_targets[:3]
    elif args.part == "2":
        targets = all_targets[3:]
    else:
        targets = all_targets

    out_path = ROOT / "work" / "wave7_market_benchmark.json"
    existing_by_name: Dict[str, dict] = {}
    prev_wall = 0.0
    if out_path.exists() and args.part != "all":
        prev_data = json.loads(out_path.read_text(encoding="utf-8"))
        prev_wall = float(prev_data.get("wall_clock_total_s", 0.0))
        for item in prev_data.get("instances", []):
            existing_by_name[item["instance"]] = item

    t_bench0 = time.perf_counter()
    print(
        f"=== WAVE 7 STEP 0 (part={args.part}): HONEST SAME-HARNESS MARKET BASELINE (PyVRP {PYVRP_VERSION}, "
        f"seed={args.seed}, budgets={args.t1:.0f}s/{args.t2:.0f}s, workers={max_workers} <= 3 K11 lock) ==="
    )
    results_by_name: Dict[str, dict] = dict(existing_by_name)
    with cf.ProcessPoolExecutor(max_workers=min(max_workers, len(targets))) as ex:
        fut_map = {ex.submit(run_single_pyvrp_instance, task): task[0] for task in targets}
        for fut in cf.as_completed(fut_map):
            r = fut.result()
            results_by_name[r["instance"]] = r
            b120 = r["budget_120s"]
            b300 = r["budget_300s"]
            print(
                f"  [{r['instance']:<15} n={r['n_customers']:>4} Q={r['capacity']:>3} BKS={r['bks_catalog']:>7}]: "
                f"120s={b120['cost_nint']:>7} ({b120['gap_pct']:+.4f}%, k={b120['n_routes']}, it={b120['iterations']}) | "
                f"300s={b300['cost_nint']:>7} ({b300['gap_pct']:+.4f}%, k={b300['n_routes']}, it={b300['iterations']}) "
                f"[verify=OK]"
            )

    ordered = [results_by_name[t[0]] for t in all_targets if t[0] in results_by_name]
    payload = {
        "benchmark": "Wave 7 Step 0 — Honest Same-Harness Market SOTA Baseline (PyVRP / HGS-CVRP C++20)",
        "hardware": "Apple M5 Max (macOS arm64), single-thread per instance, max 3 concurrent workers (K11 <= 3 threads)",
        "pyvrp_version": PYVRP_VERSION,
        "distance_metric": "Official TSPLIB/CVRPLIB EUC_2D integer half-up floor(hypot(dx,dy)+0.5), verified via tools/cvrp_verify.py",
        "seed": args.seed,
        "wall_clock_total_s": round(prev_wall + (time.perf_counter() - t_bench0), 2),
        "instances": ordered,
    }
    out_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    print(f"Saved PyVRP market benchmark ({len(ordered)}/5 instances) -> {out_path} [cum_wall={payload['wall_clock_total_s']}s]")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
