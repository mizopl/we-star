#!/opt/homebrew/bin/python3
"""Exact CVRPLIB (.vrp + .sol) Verifier & --corrupt Negative-Control Oracle (PROOFER v26).

Follows official PUC-Rio CVRPLIB / TSPLIB EUC_2D integer-rounding convention:
    d(i, j) = int(math.hypot(x_i - x_j, y_i - y_j) + 0.5)   # half-up (floor(d + 0.5))
Note: Python's built-in round() uses round-half-to-even and CAN disagree on exact .5 distances;
this verifier enforces TSPLIB/CVRPLIB int(d + 0.5) and reports any banker's-rounding discrepancy.
"""

from __future__ import annotations

import argparse
import json
import math
import pathlib
import re
import sys
import time
from dataclasses import dataclass
from typing import Dict, List, Optional, Tuple


@dataclass
class CVRPInstance:
    name: str
    dimension: int
    capacity: int
    edge_weight_type: str
    depot_id: int  # 1-based VRP node id (always 1 in CVRPLIB XL/Arnold)
    coords: Dict[int, Tuple[float, float]]  # 1-based node_id -> (x, y)
    demands: Dict[int, int]                 # 1-based node_id -> demand


def parse_vrp(path: pathlib.Path) -> CVRPInstance:
    text = path.read_text(encoding="utf-8", errors="replace")
    name = path.stem
    dimension = 0
    capacity = 0
    ewt = ""
    coords: Dict[int, Tuple[float, float]] = {}
    demands: Dict[int, int] = {}
    depots: List[int] = []
    section: Optional[str] = None

    for raw in text.splitlines():
        line = raw.strip()
        if not line or line == "EOF":
            continue
        upper = line.upper()
        if upper.startswith("NODE_COORD_SECTION"):
            section = "COORD"
            continue
        if upper.startswith("DEMAND_SECTION"):
            section = "DEMAND"
            continue
        if upper.startswith("DEPOT_SECTION"):
            section = "DEPOT"
            continue
        if section is None:
            if ":" in line:
                k, v = [x.strip() for x in line.split(":", 1)]
                ku = k.upper()
                if ku == "NAME":
                    name = v
                elif ku == "DIMENSION":
                    dimension = int(v)
                elif ku == "CAPACITY":
                    capacity = int(v)
                elif ku == "EDGE_WEIGHT_TYPE":
                    ewt = v.upper()
        elif section == "COORD":
            parts = line.split()
            if len(parts) >= 3:
                coords[int(parts[0])] = (float(parts[1]), float(parts[2]))
        elif section == "DEMAND":
            parts = line.split()
            if len(parts) >= 2:
                demands[int(parts[0])] = int(parts[1])
        elif section == "DEPOT":
            val = int(line.split()[0])
            if val == -1:
                section = None
            else:
                depots.append(val)

    if dimension <= 1:
        raise ValueError(f"Invalid DIMENSION={dimension} in {path}")
    if capacity <= 0:
        raise ValueError(f"Invalid CAPACITY={capacity} in {path}")
    if ewt != "EUC_2D":
        raise ValueError(f"Unsupported EDGE_WEIGHT_TYPE={ewt!r} (expected EUC_2D)")
    if len(coords) != dimension or len(demands) != dimension:
        raise ValueError(f"Missing coords/demands: coords={len(coords)}, demands={len(demands)}, dim={dimension}")
    depot_id = depots[0] if depots else 1
    if depot_id != 1:
        raise ValueError(f"Unexpected depot_id={depot_id} (expected 1)")
    if demands.get(depot_id, -1) != 0:
        raise ValueError(f"Depot demand must be 0, got {demands.get(depot_id)}")
    return CVRPInstance(name=name, dimension=dimension, capacity=capacity, edge_weight_type=ewt, depot_id=depot_id, coords=coords, demands=demands)


def parse_sol(path: pathlib.Path) -> Tuple[List[List[int]], Optional[int]]:
    routes: List[List[int]] = []
    declared_cost: Optional[int] = None
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line:
            continue
        m_route = re.match(r"^Route\s*#?\s*\d+\s*:\s*(.*)$", line, re.I)
        if m_route:
            body = m_route.group(1).strip()
            custs = [int(x) for x in body.split()] if body else []
            routes.append(custs)
            continue
        m_cost = re.match(r"^Cost\s*:?\s*([0-9]+(?:\.[0-9]+)?)\s*$", line, re.I)
        if m_cost:
            val = float(m_cost.group(1))
            if abs(val - round(val)) > 1e-6:
                raise ValueError(f"Non-integer declared Cost={val} in {path}")
            declared_cost = int(round(val))
    return routes, declared_cost


def euc2d_nint(c1: Tuple[float, float], c2: Tuple[float, float]) -> int:
    # Official TSPLIB / CVRPLIB half-up integer rounding: floor(hypot(dx, dy) + 0.5)
    return int(math.hypot(c1[0] - c2[0], c1[1] - c2[1]) + 0.5)


def verify_solution(
    inst: CVRPInstance,
    routes: List[List[int]],
    declared_cost: Optional[int] = None,
    beat_bks: Optional[int] = None,
) -> dict:
    n_customers = inst.dimension - 1
    visited = [0] * (n_customers + 1)  # 1..n_customers (sol id c -> vrp node c + 1)
    errors: List[str] = []
    total_cost_nint = 0
    total_cost_banker = 0
    total_cost_float = 0.0
    max_load = 0
    non_empty_routes = 0

    depot_xy = inst.coords[inst.depot_id]

    for r_idx, route in enumerate(routes, 1):
        if not route:
            continue
        non_empty_routes += 1
        load = 0
        prev_xy = depot_xy
        for c in route:
            if c < 1 or c > n_customers:
                errors.append(f"Route #{r_idx}: out-of-range customer id {c} (valid 1..{n_customers})")
                continue
            visited[c] += 1
            vrp_node = c + 1
            load += inst.demands[vrp_node]
            cur_xy = inst.coords[vrp_node]
            d = math.hypot(prev_xy[0] - cur_xy[0], prev_xy[1] - cur_xy[1])
            total_cost_nint += int(d + 0.5)
            total_cost_banker += round(d)
            total_cost_float += d
            prev_xy = cur_xy
        # Return to depot
        d_ret = math.hypot(prev_xy[0] - depot_xy[0], prev_xy[1] - depot_xy[1])
        total_cost_nint += int(d_ret + 0.5)
        total_cost_banker += round(d_ret)
        total_cost_float += d_ret
        if load > max_load:
            max_load = load
        if load > inst.capacity:
            errors.append(f"Route #{r_idx}: capacity overflow load={load} > Q={inst.capacity}")

    missing = [c for c in range(1, n_customers + 1) if visited[c] == 0]
    dups = [c for c in range(1, n_customers + 1) if visited[c] > 1]
    if missing:
        errors.append(f"Missing {len(missing)} customer(s), first={missing[:5]}")
    if dups:
        errors.append(f"Duplicate {len(dups)} customer(s), first={dups[:5]}")
    if declared_cost is not None and declared_cost != total_cost_nint:
        errors.append(f"Declared Cost {declared_cost} != exact TSPLIB/CVRPLIB EUC_2D cost {total_cost_nint} (banker={total_cost_banker})")
    if beat_bks is not None and total_cost_nint >= beat_bks:
        errors.append(f"Cost {total_cost_nint} does NOT strictly beat BKS {beat_bks}")

    return {
        "ok": len(errors) == 0,
        "instance": inst.name,
        "n_customers": n_customers,
        "capacity": inst.capacity,
        "n_routes": non_empty_routes,
        "max_route_load": max_load,
        "cost_nint": total_cost_nint,
        "cost_banker": total_cost_banker,
        "cost_float": round(total_cost_float, 4),
        "declared_cost": declared_cost,
        "rounding_diff_nint_vs_banker": total_cost_nint - total_cost_banker,
        "errors": errors,
    }


def run_corrupt_selftest(vrp_path: pathlib.Path, sol_path: pathlib.Path) -> int:
    inst = parse_vrp(vrp_path)
    routes, declared = parse_sol(sol_path)
    base = verify_solution(inst, routes, declared)
    if not base["ok"]:
        print(f"CORRUPT_SELFTEST_ERROR: clean baseline failed: {base['errors']}", file=sys.stderr)
        return 1

    # 4 mandatory negative controls — every single one MUST fail (ok == False)
    cases = []
    # 1. Missing customer
    r1 = [list(r) for r in routes]
    r1[0].pop()
    cases.append(("missing_customer", verify_solution(inst, r1, None)))
    # 2. Duplicate customer
    r2 = [list(r) for r in routes]
    r2[0].append(r2[1][0])
    cases.append(("duplicate_customer", verify_solution(inst, r2, None)))
    # 3. Capacity overflow (merge routes until load > Q)
    r3 = [list(r) for r in routes]
    merged = []
    acc = 0
    idx = 0
    while idx < len(r3) and acc <= inst.capacity:
        for c in r3[idx]:
            merged.append(c)
            acc += inst.demands[c + 1]
        idx += 1
    r3_bad = [merged] + r3[idx:]
    cases.append(("capacity_overflow", verify_solution(inst, r3_bad, None)))
    # 4. Wrong declared cost (-1 fake improvement)
    cases.append(("wrong_declared_cost", verify_solution(inst, routes, base["cost_nint"] - 1)))

    failed_to_catch = [name for name, res in cases if res["ok"]]
    if failed_to_catch:
        print(f"CORRUPT_SELFTEST_FAIL: missed corruptions {failed_to_catch}", file=sys.stderr)
        return 1
    print(f"CORRUPT_SELFTEST_PASS: clean={base['cost_nint']} OK; 4/4 corruptions caught ({[n for n, _ in cases]})")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Exact CVRPLIB (.vrp + .sol) Verifier (PROOFER v26)")
    ap.add_argument("--vrp", type=pathlib.Path, required=True)
    ap.add_argument("--sol", type=pathlib.Path, required=True)
    ap.add_argument("--beat-bks", type=int, default=None, help="Require strictly lower cost than this BKS")
    ap.add_argument("--corrupt", action="store_true", help="Run 4-vector negative-control corruption self-test (exits 0 only if all 4 corruptions are rejected)")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    t0 = time.perf_counter()
    if args.corrupt:
        return run_corrupt_selftest(args.vrp, args.sol)

    inst = parse_vrp(args.vrp)
    routes, declared = parse_sol(args.sol)
    res = verify_solution(inst, routes, declared, beat_bks=args.beat_bks)
    res["elapsed_ms"] = round((time.perf_counter() - t0) * 1000.0, 2)
    if args.json:
        print(json.dumps(res, indent=2))
    else:
        status = "PASS" if res["ok"] else "FAIL"
        print(
            f"[{status}] {res['instance']}: n={res['n_customers']} routes={res['n_routes']} "
            f"max_load={res['max_route_load']}/{res['capacity']} "
            f"cost_nint={res['cost_nint']} declared={res['declared_cost']} "
            f"(banker_diff={res['rounding_diff_nint_vs_banker']:+d}) [{res['elapsed_ms']} ms]"
        )
        for e in res["errors"]:
            print(f"  ERR: {e}", file=sys.stderr)
    return 0 if res["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
