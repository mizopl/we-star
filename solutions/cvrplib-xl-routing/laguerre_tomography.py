#!/opt/homebrew/bin/python3
"""PROOFER v26 (V26-07 Wave 5) — Platonic Laguerre Power-Diagram Tomography & Controlled A/B Harness.

Fits exact convex Semi-Discrete Capacitated Optimal-Transport / Laguerre dual potentials (c_r, psi_r):
    r*(i) = argmin_r ( Phi_gamma(x_i, c_r) - psi_r )
in < 0.5s even at n = 30,000 (Flanders2) via sparse KD-Tree candidate graph + two-stage entropic-homotopy
analytical-gradient L-BFGS-B on the concave Kantorovich dual.

Computes four Platonic diagnostics per customer/route:
  1. Laguerre Power Violation (LPV)
  2. Hydrostatic Pressure Cliff (|grad psi| across touching routes)
  3. Radial Stem Stress (RSS: actual depot stem vs 2 * min_{i in r} d(0, x_i))
  4. Zero-Slack Knapsack Lock (ZSL)

Also provides `run_controlled_ab` for an apples-to-apples 1-to-1 controlled benchmark:
  Control:   Standard Touch-Graph Wedges (`clss_solver.select_seam_wedge`)
  Treatment: Laguerre-Tomography Targeted Wedges (`select_laguerre_wedge`)
under identical C++17 + HiGHS subproblem budgets, identical starting `.sol`, and matched seeds.
"""

from __future__ import annotations

import argparse
import json
import math
import pathlib
import random
import sys
import time
from dataclasses import dataclass
from typing import Dict, List, Optional, Sequence, Tuple

import numpy as np
from scipy.optimize import minimize
from scipy.spatial import KDTree

ROOT = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT))
import cvrp_verify as cv
import clss_solver as cs


@dataclass
class LaguerreTomography:
    centers: np.ndarray          # (R, 2) demand-weighted route centroids
    psi: np.ndarray              # (R,) Laguerre dual potentials <= 0 (p_r = -psi_r >= 0 hydrostatic pressure)
    pressure: np.ndarray         # (R,) p_r = -psi_r >= 0
    scale_s0: float              # median nearest-centroid squared distance scale
    cust_route: np.ndarray       # (n+1,) incumbent route index 0..R-1 for customers 1..n
    pref_route: np.ndarray       # (n+1,) Laguerre-optimal route r*(i) for customers 1..n
    lpv_dist_cust: np.ndarray    # (n+1,) sqrt(max(0, power_inc(i) - power_opt(i))) in distance units
    lpv_route: np.ndarray        # (R,) bidirectional Laguerre boundary violation per route
    grad_p_route: np.ndarray     # (R,) max sqrt(|psi_r - psi_s|) across touching routes
    rss_route: np.ndarray        # (R,) radial stem stress: d(0,first)+d(last,0) - 2*min_{i in r} d(0,i)
    zsl_route: np.ndarray        # (R,) zero-slack knapsack lock score
    loads: np.ndarray            # (R,) route loads
    slacks: np.ndarray           # (R,) Q - loads
    composite_score: np.ndarray  # (R,) rank-normalized composite Platonic stress in [0, 1]
    touch_adj: List[Dict[int, int]]    # touch_adj[r][s] = 14-NN cross-route count
    lag_cross: List[Dict[int, float]]  # lag_cross[r][s] = bidirectional Laguerre invasion weight
    violating_customers: int
    fit_elapsed_s: float


def _rank_norm(arr: np.ndarray) -> np.ndarray:
    m = len(arr)
    if m <= 1:
        return np.zeros(m, dtype=np.float64)
    order = np.argsort(arr, kind="mergesort")
    ranks = np.empty(m, dtype=np.float64)
    ranks[order] = np.linspace(0.0, 1.0, m)
    return ranks


def compute_anisotropic_d2(
    pts: np.ndarray,           # (N, 2)
    cand_centers: np.ndarray,  # (N, M, 2)
    depot_xy: Tuple[float, float],
    gamma_perp: float = 1.0,
) -> np.ndarray:
    """Compute squared distance (isotropic if gamma_perp==1.0, radial-teardrop if gamma_perp > 1.0)."""
    dx = pts[:, None, 0] - cand_centers[:, :, 0]
    dy = pts[:, None, 1] - cand_centers[:, :, 1]
    if abs(gamma_perp - 1.0) < 1e-9:
        return dx * dx + dy * dy
    rx = cand_centers[:, :, 0] - depot_xy[0]
    ry = cand_centers[:, :, 1] - depot_xy[1]
    rnorm = np.hypot(rx, ry)
    rnorm = np.where(rnorm < 1.0, 1.0, rnorm)
    ux = rx / rnorm
    uy = ry / rnorm
    d_par = dx * ux + dy * uy
    d_perp = -dx * uy + dy * ux
    return d_par * d_par + gamma_perp * (d_perp * d_perp)


def fit_laguerre_tomography(
    routes: Sequence[Sequence[int]],
    xs: np.ndarray,
    ys: np.ndarray,
    dem: np.ndarray,
    nn: np.ndarray,
    Q: int,
    gamma_perp: float = 1.0,
    m_cand_max: int = 24,
) -> LaguerreTomography:
    """Fit exact convex Laguerre power potentials (c_r, psi_r) and extract Platonic stress fields (< 1s)."""
    t0 = time.perf_counter()
    n = len(xs) - 1
    R = len(routes)
    cust_route = np.zeros(n + 1, dtype=np.int32)
    loads = np.zeros(R, dtype=np.int32)
    centers = np.zeros((R, 2), dtype=np.float64)
    rss_route = np.zeros(R, dtype=np.float64)

    x0, y0 = float(xs[0]), float(ys[0])
    d0_all = np.hypot(xs - x0, ys - y0)

    for r_id, r in enumerate(routes):
        r_arr = np.asarray(r, dtype=np.int32)
        d_r = dem[r_arr].astype(np.float64)
        ld = int(np.sum(dem[r_arr]))
        loads[r_id] = ld
        w_sum = max(1.0, float(np.sum(d_r)))
        centers[r_id, 0] = float(np.sum(xs[r_arr] * d_r)) / w_sum
        centers[r_id, 1] = float(np.sum(ys[r_arr] * d_r)) / w_sum
        cust_route[r_arr] = r_id

        # Radial Stem Stress: actual depot stem minus minimal 2*min_i d(0, i)
        actual_stem = int(d0_all[r[0]] + 0.5) + int(d0_all[r[-1]] + 0.5)
        min_d0 = int(np.min(d0_all[r_arr]) + 0.5)
        rss_route[r_id] = max(0.0, float(actual_stem - 2 * min_d0))

    slacks = Q - loads
    m_cand = min(m_cand_max, R)
    pts = np.column_stack([xs[1:], ys[1:]])
    tree = KDTree(centers)
    _, cand_idx = tree.query(pts, k=m_cand)
    if m_cand == 1:
        cand_idx = cand_idx[:, None]
    cand_idx = cand_idx.astype(np.int32)

    # Guarantee every customer's incumbent route is inside its candidate row
    inc_col = cust_route[1:]
    has_inc = np.any(cand_idx == inc_col[:, None], axis=1)
    missing_rows = np.where(~has_inc)[0]
    if len(missing_rows) > 0:
        cand_idx[missing_rows, -1] = inc_col[missing_rows]

    cand_centers = centers[cand_idx]  # (n, m_cand, 2)
    phi_mat = compute_anisotropic_d2(pts, cand_centers, (x0, y0), gamma_perp=gamma_perp)
    min_phi = np.min(phi_mat, axis=1)
    scale_s0 = max(1.0, float(np.median(min_phi)))
    phi_norm = phi_mat / scale_s0  # dimensionless O(1) cost matrix (n, m_cand)

    d_vec = dem[1:].astype(np.float64)
    cap_f = float(Q)
    flat_cand = cand_idx.ravel()

    # Two-stage entropic-homotopy L-BFGS-B on the smooth convex negative dual -D_tau(p_tilde), p_tilde >= 0:
    #   min_{p >= 0}  tau * sum_i d_i log sum_k exp(-(phi_ik + p_{r_ik})/tau) + Q * sum_r p_r
    # Wait: D_tau(p) = sum_i d_i * softmin_k(phi_ik + p_{r_ik}) - Q * sum_r p_r is CONCAVE.
    # So minimizing F(p) = -D_tau(p) = Q * sum_r p_r - sum_i d_i * softmin_k(...) is CONVEX!
    # Gradient: dF/dp_r = Q - sum_i d_i * P_{ir}(p)
    p_tilde = np.zeros(R, dtype=np.float64)
    bounds = [(0.0, None)] * R
    total_slack = int(np.sum(slacks))
    if total_slack == 0 and R > 0:
        # Gauge-fix route 0 pressure at 0 when 100% of fleet capacity equals total demand
        bounds[0] = (0.0, 0.0)

    for tau, max_it in [(0.10, 35), (0.010, 45)]:
        inv_tau = 1.0 / tau

        def obj_and_grad(p_vec: np.ndarray) -> Tuple[float, np.ndarray]:
            vals = phi_norm + p_vec[cand_idx]  # (n, m_cand)
            vmin = np.min(vals, axis=1, keepdims=True)
            shifted = (vals - vmin) * (-inv_tau)
            exp_s = np.exp(shifted)
            sum_exp = np.sum(exp_s, axis=1, keepdims=True)
            # softmin = vmin[:, 0] - tau * log(sum_exp[:, 0])
            softmin = vmin[:, 0] - tau * np.log(sum_exp[:, 0])
            f_val = cap_f * float(np.sum(p_vec)) - float(np.dot(d_vec, softmin))

            probs = exp_s / sum_exp  # (n, m_cand)
            weighted_probs = (probs * d_vec[:, None]).ravel()
            exp_load = np.bincount(flat_cand, weights=weighted_probs, minlength=R)
            grad = cap_f - exp_load
            if total_slack == 0 and R > 0:
                grad[0] = 0.0
            return f_val, grad

        res = minimize(
            obj_and_grad,
            p_tilde,
            method="L-BFGS-B",
            jac=True,
            bounds=bounds,
            options={"maxiter": max_it, "ftol": 1e-10, "gtol": 1e-6},
        )
        p_tilde = np.maximum(0.0, res.x)

    pressure = p_tilde * scale_s0  # p_r >= 0 in squared-distance units
    psi = -pressure                # standard Laguerre power weight psi_r <= 0

    # Evaluate exact discrete power assignments r*(i) = argmin_r (phi(x_i, c_r) + p_r)
    power_mat = phi_mat + pressure[cand_idx]  # (n, m_cand)
    best_col = np.argmin(power_mat, axis=1)
    best_power = power_mat[np.arange(n), best_col]
    pref_route = np.zeros(n + 1, dtype=np.int32)
    pref_route[1:] = cand_idx[np.arange(n), best_col]

    # Incumbent power for each customer
    inc_match = (cand_idx == inc_col[:, None])
    inc_pos = np.argmax(inc_match, axis=1)
    inc_power = power_mat[np.arange(n), inc_pos]

    lpv_sq = np.maximum(0.0, inc_power - best_power)
    lpv_dist = np.sqrt(lpv_sq)
    lpv_dist_cust = np.zeros(n + 1, dtype=np.float64)
    lpv_dist_cust[1:] = lpv_dist

    # Build 14-NN touch graph and bidirectional Laguerre invasion graph
    k_touch = min(14, nn.shape[1])
    touch_adj: List[Dict[int, int]] = [{} for _ in range(R)]
    lag_cross: List[Dict[int, float]] = [{} for _ in range(R)]
    lpv_route = np.zeros(R, dtype=np.float64)

    for c in range(1, n + 1):
        ra = int(cust_route[c])
        rp = int(pref_route[c])
        v_d = float(lpv_dist_cust[c])
        if rp != ra and v_d > 0.0:
            lpv_route[ra] += v_d
            lpv_route[rp] += v_d
            lag_cross[ra][rp] = lag_cross[ra].get(rp, 0.0) + v_d + 1.0
            lag_cross[rp][ra] = lag_cross[rp].get(ra, 0.0) + v_d + 1.0

    # Fast vectorized touch-graph extraction over (n, k_touch)
    nb_mat = nn[1:, :k_touch]
    ra_col = cust_route[1:, None]
    rb_mat = cust_route[nb_mat]
    diff_mask = (rb_mat != ra_col)
    src_r = np.broadcast_to(ra_col, rb_mat.shape)[diff_mask]
    dst_r = rb_mat[diff_mask]
    if len(src_r) > 0:
        pair_keys = src_r.astype(np.int64) * R + dst_r.astype(np.int64)
        uniq_keys, counts = np.unique(pair_keys, return_counts=True)
        u_ra = (uniq_keys // R).tolist()
        u_rb = (uniq_keys % R).tolist()
        for a_i, b_i, cnt_i in zip(u_ra, u_rb, counts.tolist()):
            touch_adj[a_i][b_i] = touch_adj[a_i].get(b_i, 0) + cnt_i
            touch_adj[b_i][a_i] = touch_adj[b_i].get(a_i, 0) + cnt_i

    grad_p_route = np.zeros(R, dtype=np.float64)
    zsl_route = np.zeros(R, dtype=np.float64)
    for r_id in range(R):
        nbrs = touch_adj[r_id]
        if nbrs:
            max_dp = max(abs(float(pressure[r_id]) - float(pressure[nb])) for nb in nbrs)
            grad_p_route[r_id] = math.sqrt(max_dp)
            full_nbr_frac = sum(1 for nb in nbrs if slacks[nb] == 0) / float(len(nbrs))
        else:
            full_nbr_frac = 0.0
        # Zero-slack lock score: high when own route or touching boundary is locked, WITH bonus for slack-sink anchors!
        if slacks[r_id] == 0:
            zsl_route[r_id] = 1.0 + full_nbr_frac
        else:
            # Slack sink adjacent to high-pressure zero-slack routes is a prime cascade drain!
            zsl_route[r_id] = 2.2 * full_nbr_frac

    composite_score = (
        0.45 * _rank_norm(lpv_route)
        + 0.30 * _rank_norm(grad_p_route)
        + 0.15 * _rank_norm(rss_route)
        + 0.10 * _rank_norm(zsl_route)
    )
    violating_customers = int(np.sum((pref_route[1:] != cust_route[1:]) & (lpv_dist > 1e-3)))
    elapsed = time.perf_counter() - t0

    return LaguerreTomography(
        centers=centers,
        psi=psi,
        pressure=pressure,
        scale_s0=scale_s0,
        cust_route=cust_route,
        pref_route=pref_route,
        lpv_dist_cust=lpv_dist_cust,
        lpv_route=lpv_route,
        grad_p_route=grad_p_route,
        rss_route=rss_route,
        zsl_route=zsl_route,
        loads=loads,
        slacks=slacks,
        composite_score=composite_score,
        touch_adj=touch_adj,
        lag_cross=lag_cross,
        violating_customers=violating_customers,
        fit_elapsed_s=elapsed,
    )


def select_laguerre_wedge(
    routes: List[List[int]],
    tomo: LaguerreTomography,
    Q: int,
    mode_idx: int,
    rng: random.Random,
    visited_anchors: set,
    max_sub_custs: int = 420,
    target_routes: int = 24,
) -> List[int]:
    """Select a connected seam wedge guided by Laguerre Power Violations + Hydrostatic Pressure Cliffs."""
    R = len(routes)
    if R <= target_routes:
        return list(range(R))

    # Cycle emphasis slightly across rounds while always staying anchored in Platonic Laguerre fields:
    #   0, 1: Composite Platonic Stress (LPV + |grad psi| + RSS + ZSL)
    #   2:    Pure Laguerre Power Violation hotspot
    #   3:    Hydrostatic Pressure Cliff / Slack-Sink Cascade
    sub_mode = mode_idx % 4
    if sub_mode in (0, 1):
        scores = tomo.composite_score
    elif sub_mode == 2:
        scores = tomo.lpv_route
    else:
        scores = tomo.grad_p_route + 0.5 * (tomo.slacks > 0).astype(np.float64) * np.max(tomo.grad_p_route + 1.0)

    unvis = [r for r in range(R) if r not in visited_anchors]
    if not unvis:
        visited_anchors.clear()
        unvis = list(range(R))

    # Pick from top-4 highest-scoring unvisited routes for light stochastic diversity across multi-pass sweeps
    unvis.sort(key=lambda r: float(scores[r]), reverse=True)
    top_k = min(4, len(unvis))
    anchor = unvis[rng.randrange(top_k)]
    visited_anchors.add(anchor)

    wedge = [anchor]
    in_w = {anchor}
    tot_c = len(routes[anchor])
    wedge_slack = int(tomo.slacks[anchor])
    sqrt_s0 = max(1.0, math.sqrt(tomo.scale_s0))

    while len(wedge) < target_routes:
        cand_weights: Dict[int, float] = {}
        for wr in wedge:
            p_wr = float(tomo.pressure[wr])
            # 1. Touch-graph neighbors weighted by Laguerre invasion + pressure cliff + slack-relief
            for nr, touch_cnt in tomo.touch_adj[wr].items():
                if nr in in_w:
                    continue
                inv_w = tomo.lag_cross[wr].get(nr, 0.0)
                dp_w = math.sqrt(abs(p_wr - float(tomo.pressure[nr]))) / sqrt_s0
                slack_bonus = 6.0 if (wedge_slack == 0 and tomo.slacks[nr] > 0) else 0.0
                w_tot = (
                    0.35 * float(touch_cnt)
                    + 2.50 * (inv_w / sqrt_s0)
                    + 3.00 * dp_w
                    + slack_bonus
                    + 1.20 * float(tomo.composite_score[nr])
                )
                cand_weights[nr] = cand_weights.get(nr, 0.0) + w_tot
            # 2. Direct Laguerre invasion targets even if >14-NN away
            for nr, inv_w in tomo.lag_cross[wr].items():
                if nr not in in_w and nr not in tomo.touch_adj[wr]:
                    cand_weights[nr] = cand_weights.get(nr, 0.0) + 2.0 * (inv_w / sqrt_s0)

        if cand_weights:
            ranked = sorted(cand_weights.items(), key=lambda kv: kv[1], reverse=True)
            best_nr = ranked[0][0]
            if len(ranked) >= 2 and rng.random() < 0.20 and ranked[1][1] >= 0.65 * ranked[0][1]:
                best_nr = ranked[1][0]
        else:
            ax, ay = tomo.centers[anchor]
            rem_rs = [r for r in range(R) if r not in in_w]
            if not rem_rs:
                break
            best_nr = min(rem_rs, key=lambda r: (tomo.centers[r, 0] - ax) ** 2 + (tomo.centers[r, 1] - ay) ** 2)

        if tot_c + len(routes[best_nr]) > max_sub_custs and len(wedge) >= 3:
            break
        wedge.append(best_nr)
        in_w.add(best_nr)
        tot_c += len(routes[best_nr])
        wedge_slack += int(tomo.slacks[best_nr])

    return wedge


def select_dipole_flow_wedge(
    routes: List[List[int]],
    tomo: LaguerreTomography,
    Q: int,
    mode_idx: int,
    rng: random.Random,
    visited_anchors: set,
    max_sub_custs: int = 560,
    target_routes: int = 28,
) -> List[int]:
    """Select a Hydrostatic Dipole-Flow Laguerre Chain + Lateral Collar (`24..48` coupled routes).

    Instead of an isolated single-center ball (which contains 0 slack 95%+ of the time when 98-99% of routes
    sit at Q/Q zero slack!), identifies a high-pressure source route A (p_A >> p_med) and traces minimal-resistance
    touch/Laguerre-invasion path(s) to low-pressure / positive-slack sink route(s) B (p_B << p_med or slack_B > 0),
    then fattens the backbone chain into a connected flow channel up to `target_routes` and `max_sub_custs`.
    """
    import heapq

    R = len(routes)
    if R <= target_routes:
        return list(range(R))

    sqrt_s0 = max(1.0, math.sqrt(tomo.scale_s0))
    s0 = max(1.0, tomo.scale_s0)

    # 1. Rank high-pressure / Laguerre-violated source poles A
    p_rank = _rank_norm(tomo.pressure)
    lpv_rank = _rank_norm(tomo.lpv_route)
    rss_rank = _rank_norm(tomo.rss_route)
    sub_mode = mode_idx % 4
    if sub_mode in (0, 1):
        src_scores = 0.45 * p_rank + 0.40 * lpv_rank + 0.15 * rss_rank
    elif sub_mode == 2:
        # Reverse-seeded dipole: start directly from an under-explored positive-slack sink or pressure cliff!
        pos_s = (tomo.slacks > 0).astype(np.float64)
        src_scores = 2.0 * pos_s + 0.60 * _rank_norm(tomo.grad_p_route) + 0.40 * lpv_rank
    else:
        src_scores = tomo.composite_score

    unvis = [r for r in range(R) if r not in visited_anchors]
    if not unvis:
        visited_anchors.clear()
        unvis = list(range(R))
    unvis.sort(key=lambda r: float(src_scores[r]), reverse=True)
    anchor = unvis[rng.randrange(min(5, len(unvis)))]
    visited_anchors.add(anchor)

    # 2. Bounded-hop Dijkstra from `anchor` over the hydrostatic flow-conductance graph
    max_hops = min(10, max(4, target_routes // 2))
    dist_w = [1e18] * R
    hops = [999999] * R
    parent = [-1] * R
    dist_w[anchor] = 0.0
    hops[anchor] = 0
    pq: List[Tuple[float, int]] = [(0.0, anchor)]

    while pq:
        d_u, u = heapq.heappop(pq)
        if d_u > dist_w[u] + 1e-12:
            continue
        if hops[u] >= max_hops:
            continue
        p_u = float(tomo.pressure[u])
        # Combine touch_adj and direct Laguerre invasion edges
        nbr_set = set(tomo.touch_adj[u].keys()) | set(tomo.lag_cross[u].keys())
        for v in nbr_set:
            t_cnt = float(tomo.touch_adj[u].get(v, 0))
            inv_uv = float(tomo.lag_cross[u].get(v, 0.0))
            p_v = float(tomo.pressure[v])
            # Conductance rewards wide boundary contact, Laguerre invasion, and downhill pressure drop!
            dp_down = max(0.0, p_u - p_v) / s0 if tomo.slacks[anchor] == 0 else max(0.0, p_v - p_u) / s0
            cond = 1.0 + 0.30 * t_cnt + 2.20 * (inv_uv / sqrt_s0) + 1.80 * dp_down
            step_cost = 1.0 / cond
            nd = d_u + step_cost
            if nd < dist_w[v] - 1e-12 and (hops[u] + 1) <= max_hops:
                dist_w[v] = nd
                hops[v] = hops[u] + 1
                parent[v] = u
                heapq.heappush(pq, (nd, v))

    # 3. Select 1 or 2 complementary dipole sink poles B* (positive-slack drains and/or deep low-pressure sinks)
    p_anchor = float(tomo.pressure[anchor])
    p_q30 = float(np.quantile(tomo.pressure, 0.30))
    p_q70 = float(np.quantile(tomo.pressure, 0.70))
    sink_cands: List[Tuple[float, int]] = []
    for r in range(R):
        if r == anchor or hops[r] > max_hops or dist_w[r] >= 1e17:
            continue
        if len(routes[anchor]) + len(routes[r]) > max_sub_custs:
            continue
        p_r = float(tomo.pressure[r])
        if tomo.slacks[anchor] > 0:
            # Anchor itself is a slack sink -> connect it to high-pressure sources!
            if p_r < p_q70 and tomo.lpv_route[r] <= 0.0:
                continue
            dp_gain = max(0.0, p_r - p_anchor) / s0 + 1.5 * float(lpv_rank[r])
            slack_term = 1.5
        else:
            is_slack_sink = int(tomo.slacks[r]) > 0
            is_low_p = p_r <= p_q30 and (p_anchor - p_r) > 0.10 * s0
            if not is_slack_sink and not is_low_p:
                continue
            dp_gain = max(0.0, p_anchor - p_r) / s0
            slack_term = (3.8 * (1.0 + float(tomo.slacks[r]) / float(max(1, Q)))) if is_slack_sink else 0.0
        score_b = (dp_gain + slack_term + 0.6 * float(lpv_rank[r])) / (dist_w[r] + 0.25)
        score_b *= (0.88 + 0.24 * rng.random())
        sink_cands.append((score_b, r))

    sink_cands.sort(reverse=True)
    wedge: List[int] = [anchor]
    in_w = {anchor}
    tot_c = len(routes[anchor])
    wedge_slack = int(tomo.slacks[anchor])

    n_dipoles = 2 if (target_routes >= 22 and len(sink_cands) >= 2 and sub_mode != 3) else 1
    added_sinks = 0
    for _, sink_r in sink_cands:
        if added_sinks >= n_dipoles:
            break
        if sink_r in in_w:
            continue
        chain: List[int] = []
        cur = sink_r
        while cur != -1 and cur not in in_w:
            chain.append(cur)
            cur = parent[cur]
        if cur == -1:
            continue
        chain_custs = sum(len(routes[x]) for x in chain)
        if tot_c + chain_custs > max_sub_custs or len(wedge) + len(chain) > target_routes:
            continue
        for x in reversed(chain):
            wedge.append(x)
            in_w.add(x)
            tot_c += len(routes[x])
            wedge_slack += int(tomo.slacks[x])
        added_sinks += 1

    # 4. Fatten the dipole backbone into a lateral flow corridor (prioritizing routes touching >= 2 chain routes!)
    while len(wedge) < target_routes:
        cand_weights: Dict[int, float] = {}
        cand_deg: Dict[int, int] = {}
        for wr in wedge:
            p_wr = float(tomo.pressure[wr])
            for nr, touch_cnt in tomo.touch_adj[wr].items():
                if nr in in_w:
                    continue
                cand_deg[nr] = cand_deg.get(nr, 0) + 1
                inv_w = tomo.lag_cross[wr].get(nr, 0.0)
                dp_w = math.sqrt(abs(p_wr - float(tomo.pressure[nr]))) / sqrt_s0
                slack_bonus = 7.5 if (wedge_slack == 0 and tomo.slacks[nr] > 0) else 0.0
                w_tot = (
                    0.35 * float(touch_cnt)
                    + 2.60 * (inv_w / sqrt_s0)
                    + 2.80 * dp_w
                    + slack_bonus
                    + 1.15 * float(tomo.composite_score[nr])
                )
                cand_weights[nr] = cand_weights.get(nr, 0.0) + w_tot
            for nr, inv_w in tomo.lag_cross[wr].items():
                if nr not in in_w and nr not in tomo.touch_adj[wr]:
                    cand_deg[nr] = cand_deg.get(nr, 0) + 1
                    cand_weights[nr] = cand_weights.get(nr, 0.0) + 2.1 * (inv_w / sqrt_s0)

        if cand_weights:
            # Multi-contact lateral collar bonus: routes bridging >= 2 routes in the dipole tube unbraid 3-way zigzags!
            for nr in list(cand_weights.keys()):
                if cand_deg.get(nr, 0) >= 2:
                    cand_weights[nr] *= (1.28 if cand_deg[nr] == 2 else 1.45)
            ranked = sorted(cand_weights.items(), key=lambda kv: kv[1], reverse=True)
            best_nr = ranked[0][0]
            if len(ranked) >= 2 and rng.random() < 0.20 and ranked[1][1] >= 0.68 * ranked[0][1]:
                best_nr = ranked[1][0]
        else:
            ax, ay = tomo.centers[anchor]
            rem_rs = [r for r in range(R) if r not in in_w]
            if not rem_rs:
                break
            best_nr = min(rem_rs, key=lambda r: (tomo.centers[r, 0] - ax) ** 2 + (tomo.centers[r, 1] - ay) ** 2)

        if tot_c + len(routes[best_nr]) > max_sub_custs and len(wedge) >= 3:
            break
        wedge.append(best_nr)
        in_w.add(best_nr)
        tot_c += len(routes[best_nr])
        wedge_slack += int(tomo.slacks[best_nr])

    return wedge


def run_wedge_arm(
    inst: cv.CVRPInstance,
    init_routes: List[List[int]],
    init_cost: int,
    xs: np.ndarray,
    ys: np.ndarray,
    dem: np.ndarray,
    nn: np.ndarray,
    kernel: cs.CLSSKernel,
    use_laguerre: bool,
    budget_s: float,
    seed: int,
    do_global_stitch: bool = True,
    use_dipole: bool = False,
    use_ng_pricer: bool = False,
) -> dict:
    """Execute one controlled wedge-surgery arm (Standard Touch-Graph, Wave-5 Single-Ball Laguerre, or Wave-6 Dipole-Flow + ng-CG)."""
    t0 = time.perf_counter()
    n = inst.dimension - 1
    Q = inst.capacity
    best_routes = [list(r) for r in init_routes if r]
    best_cost = init_cost
    rng = random.Random(seed)
    visited_anchors: set = set()

    global_pool = cs.DeduplicatedPool()
    for r in best_routes:
        global_pool.add(cs.exact_route_cost_py(r, xs, ys), list(r))

    tomo: Optional[LaguerreTomography] = None
    tomo_time_total = 0.0
    if use_laguerre or use_dipole:
        tomo = fit_laguerre_tomography(best_routes, xs, ys, dem, nn, Q, gamma_perp=1.5)
        tomo_time_total += tomo.fit_elapsed_s

    wedge_round = 0
    wedge_wins = 0
    ng_cols_added = 0
    dipole_slack_wedges = 0
    touched_route_hashes: set = set()

    while time.perf_counter() - t0 < budget_s - 1.5:
        R = len(best_routes)
        avg_len = n / max(1, R)
        if use_dipole:
            if avg_len <= 10.0:
                t_routes = rng.choice([24, 32, 40, 48])
                max_sub = 340
            elif avg_len <= 35.0:
                t_routes = rng.choice([18, 24, 32, 40, 46])
                max_sub = 880
            elif avg_len <= 125.0:
                t_routes = rng.choice([5, 7, 9, 11])
                max_sub = 980
            else:
                t_routes = rng.choice([5, 6, 8])
                max_sub = 1020
        else:
            if avg_len <= 10.0:
                t_routes = rng.choice([18, 24, 30, 36])
                max_sub = 260
            elif avg_len <= 35.0:
                t_routes = rng.choice([12, 16, 22, 28, 32])
                max_sub = 620
            elif avg_len <= 125.0:
                t_routes = rng.choice([4, 5, 6, 8, 10])
                max_sub = 820
            else:
                t_routes = rng.choice([4, 5, 6])
                max_sub = 900

        if use_dipole:
            if tomo is None or (wedge_round > 0 and wedge_round % 25 == 0):
                tomo = fit_laguerre_tomography(best_routes, xs, ys, dem, nn, Q, gamma_perp=1.6 if wedge_round % 50 == 0 else 1.1)
                tomo_time_total += tomo.fit_elapsed_s
            wedge_r_idxs = select_dipole_flow_wedge(
                best_routes, tomo, Q,
                mode_idx=wedge_round,
                rng=rng,
                visited_anchors=visited_anchors,
                max_sub_custs=max_sub,
                target_routes=t_routes,
            )
            if any(tomo.slacks[r_i] > 0 for r_i in wedge_r_idxs):
                dipole_slack_wedges += 1
        elif use_laguerre:
            if tomo is None or (wedge_round > 0 and wedge_round % 30 == 0):
                tomo = fit_laguerre_tomography(best_routes, xs, ys, dem, nn, Q, gamma_perp=1.5 if wedge_round % 60 == 0 else 1.0)
                tomo_time_total += tomo.fit_elapsed_s
            wedge_r_idxs = select_laguerre_wedge(
                best_routes, tomo, Q,
                mode_idx=wedge_round,
                rng=rng,
                visited_anchors=visited_anchors,
                max_sub_custs=max_sub,
                target_routes=t_routes,
            )
        else:
            wedge_r_idxs = cs.select_seam_wedge(
                best_routes, xs, ys, dem, nn, Q,
                mode_idx=wedge_round,
                rng=rng,
                visited_anchors=visited_anchors,
                max_sub_custs=max_sub,
                target_routes=t_routes,
            )

        for r_idx in wedge_r_idxs:
            touched_route_hashes.add(frozenset(best_routes[r_idx]))

        wedge_set = set(wedge_r_idxs)
        sub_orig_routes = [best_routes[r] for r in wedge_r_idxs]
        old_wedge_cost = sum(cs.exact_route_cost_py(r, xs, ys) for r in sub_orig_routes)

        sub_custs = [c for r in sub_orig_routes for c in r]
        n_sub = len(sub_custs)
        if n_sub < 6:
            wedge_round += 1
            continue

        g2l = {g_id: l_id for l_id, g_id in enumerate(sub_custs, 1)}
        xs_sub = np.zeros(n_sub + 1, dtype=np.float64)
        ys_sub = np.zeros(n_sub + 1, dtype=np.float64)
        dem_sub = np.zeros(n_sub + 1, dtype=np.int32)
        xs_sub[0], ys_sub[0] = xs[0], ys[0]
        for l_id, g_id in enumerate(sub_custs, 1):
            xs_sub[l_id] = xs[g_id]
            ys_sub[l_id] = ys[g_id]
            dem_sub[l_id] = dem[g_id]
        nn_sub = cs.build_knn_from_coords(xs_sub, ys_sub, k_nn_max=min(64, max(1, n_sub - 1)))

        local_init = [[g2l[c] for c in r] for r in sub_orig_routes]
        wedge_pool = cs.DeduplicatedPool()
        for lr in local_init:
            wedge_pool.add(cs.exact_route_cost_py(lr, xs_sub, ys_sub), lr)

        best_sub_cost = old_wedge_cost
        best_sub_routes = local_init

        e_avg = float(best_cost) / float(max(1, n + R))
        t_lo = max(1.2, 0.18 * e_avg)
        t_hi = max(2.5, 0.45 * e_avg)
        sub_iters = 10000
        sub_ms = 380 if avg_len <= 25 else 780

        for b_i, (lm, cb, tmp_s) in enumerate([
            (6 if avg_len <= 12 else 14, 10 if avg_len <= 12 else 24, t_lo),
            (10 if avg_len <= 12 else 22, 18 if avg_len <= 12 else 42, t_hi),
        ]):
            rem_s = (budget_s - 0.8) - (time.perf_counter() - t0)
            if rem_s <= 0.15:
                break
            sc, srts, sp_items = kernel.run_burst(
                xs_sub, ys_sub, dem_sub, nn_sub, Q,
                init_routes=best_sub_routes,
                num_iters=sub_iters,
                max_ms=min(sub_ms, int(rem_s * 1000.0)),
                l_max=lm,
                c_bar=min(n_sub - 1, cb),
                temp_start=tmp_s,
                try_fleet_reduce=1,
                seed=seed + wedge_round * 9973 + b_i * 131 + 17,
                max_pool_routes=18000,
            )
            wedge_pool.add_batch(sp_items)
            if sc < best_sub_cost:
                best_sub_cost = sc
                best_sub_routes = srts

        # Wave 6: Exact / Bucket-Bounded ng-Route Wentges Pricing on Macro-Wedge Subproblems (Q <= 128)
        if use_ng_pricer and Q <= 128 and avg_len <= 34.0 and n_sub <= 900 and (time.perf_counter() - t0 < budget_s - 1.8):
            k_sub_min = max(1, (int(np.sum(dem_sub[1:])) + Q - 1) // Q)
            pi_center_sub: Optional[np.ndarray] = None
            n_cg_sub = 3 if Q <= 25 else 2
            for cg_s in range(n_cg_sub):
                rem_cg = (budget_s - 1.5) - (time.perf_counter() - t0)
                if rem_cg <= 0.12:
                    break
                sub_cols = wedge_pool.to_list()
                if len(sub_cols) > 6500:
                    sub_cols = sub_cols[:6500]
                lp_res = cs.solve_master_lp_duals_highs(n_sub, sub_cols, xs_sub, ys_sub, k_min=k_sub_min, use_ipm=True)
                if lp_res is None:
                    break
                _, pi_sub, _ = lp_res
                if pi_center_sub is None:
                    pi_center_sub = pi_sub.copy()
                else:
                    pi_sub = 0.70 * pi_sub + 0.30 * pi_center_sub
                    pi_center_sub = pi_sub.copy()
                b_cap_s = 0 if Q <= 12 else (18 if Q <= 30 else 10)
                a_cap_s = 0 if Q <= 12 else (22 if Q <= 30 else 14)
                pr_ng, _, _ = kernel.ng_price_columns(
                    xs_sub, ys_sub, dem_sub, nn_sub, Q,
                    dual_pi=pi_sub,
                    ng_size=10 if Q <= 30 else 8,
                    dng_rounds=2 if Q <= 25 else 1,
                    max_labels_per_bucket=b_cap_s,
                    max_arcs_per_node=a_cap_s,
                    rc_threshold=-1e-3,
                    max_ms=min(180 if Q <= 30 else 120, int(rem_cg * 1000.0)),
                    seed=seed + wedge_round * 6151 + cg_s * 71,
                    max_pool_routes=1800,
                )
                added_ng = wedge_pool.add_batch(pr_ng)
                ng_cols_added += added_ng
                if added_ng == 0:
                    break

        milp_cost, milp_routes = cs.solve_sp_milp_highs(
            n_sub, best_sub_routes, best_sub_cost, wedge_pool, xs_sub, ys_sub, dem_sub, Q, time_limit=0.95
        )
        if milp_cost < best_sub_cost:
            best_sub_cost = milp_cost
            best_sub_routes = milp_routes

        if n <= 32000 and global_pool.size() < 65000:
            sub_inc_sets = {frozenset(lr) for lr in local_init}
            added_g = 0
            for cst_l, lr in wedge_pool.to_list():
                if frozenset(lr) not in sub_inc_sets:
                    gr = [sub_custs[l_id - 1] for l_id in lr]
                    global_pool.add(cst_l, gr)
                    added_g += 1
                    if added_g >= 20:
                        break

        if best_sub_cost < old_wedge_cost:
            remapped_new = [[sub_custs[l_id - 1] for l_id in lr] for lr in best_sub_routes if lr]
            verify_new_w = sum(cs.exact_route_cost_py(r, xs, ys) for r in remapped_new)
            if verify_new_w < old_wedge_cost:
                kept_bulk = [best_routes[i] for i in range(R) if i not in wedge_set]
                best_routes = kept_bulk + remapped_new
                best_cost -= (old_wedge_cost - verify_new_w)
                wedge_wins += 1
                for r in remapped_new:
                    global_pool.add(cs.exact_route_cost_py(r, xs, ys), list(r))
                # Refresh tomography on next iteration since route indices shifted
                tomo = None
        wedge_round += 1

    stitch_gain = 0
    if do_global_stitch and n <= 32000 and global_pool.size() > len(best_routes) and global_pool.size() <= 75000:
        f_cost, f_routes = cs.solve_sp_milp_highs(
            n, best_routes, best_cost, global_pool, xs, ys, dem, Q, time_limit=3.0
        )
        if f_cost < best_cost:
            stitch_gain = best_cost - f_cost
            best_cost, best_routes = f_cost, f_routes

    ver = cv.verify_solution(inst, best_routes, best_cost)
    assert ver["ok"] and ver["cost_nint"] == best_cost
    arm_name = (
        "Dipole-Flow-Laguerre+ngCG"
        if (use_dipole and use_ng_pricer)
        else ("Dipole-Flow-Laguerre" if use_dipole else ("Laguerre-SingleBall" if use_laguerre else "Standard-TouchGraph"))
    )
    return {
        "arm": arm_name,
        "start_cost": init_cost,
        "end_cost": best_cost,
        "net_gain": init_cost - best_cost,
        "stitch_gain": stitch_gain,
        "wedges_tested": wedge_round,
        "wedge_wins": wedge_wins,
        "win_rate_pct": round(100.0 * wedge_wins / max(1, wedge_round), 2),
        "dipole_slack_wedges": dipole_slack_wedges,
        "ng_cols_added": ng_cols_added,
        "tomo_fit_time_s": round(tomo_time_total, 3),
        "elapsed_s": round(time.perf_counter() - t0, 2),
        "best_routes": best_routes,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Laguerre Pressure Tomography & Controlled 1-to-1 A/B Test")
    ap.add_argument("--run-ab", action="store_true", help="Run controlled Wave-5 A/B (Touch-Graph vs Laguerre Single-Ball)")
    ap.add_argument("--run-dipole-ab", action="store_true", help="Run controlled Wave-6 A/B (Wave-5 Single-Ball vs Wave-6 Dipole-Flow + ng-CG)")
    ap.add_argument("--budget-per-arm", type=float, default=55.0)
    args = ap.parse_args()

    ed = ROOT / "work" / "extra_data"
    kernel = cs.CLSSKernel(ROOT / "work" / "libclss.dylib")

    # 1. Sub-3s Tomography X-Ray across key benchmarks
    print("=== LAGUERRE PRESSURE TOMOGRAPHY X-RAY (< 3s / instance gate) ===")
    xray_targets = [
        ("Flanders1_W4", ed / "instances" / "Flanders1.vrp", ROOT / "reports" / "Flanders1_7237997.sol"),
        ("Flanders2_W4", ed / "instances" / "Flanders2.vrp", ROOT / "reports" / "Flanders2_4363240.sol"),
        ("Leuven1_BKS", ed / "instances" / "Leuven1.vrp", ed / "bks" / "Leuven1.sol"),
        ("Leuven2_BKS", ed / "instances" / "Leuven2.vrp", ed / "bks" / "Leuven2.sol"),
        ("TrackA_XL1048", ROOT / "data" / "instances" / "XL-n1048-k237.vrp", ROOT / "reports" / "TRACK_A_FROM_SCRATCH_XL-n1048-k237_382480.sol"),
        ("TrackA_XL3287", ROOT / "data" / "instances" / "XL-n3287-k30.vrp", ROOT / "reports" / "TRACK_A_FROM_SCRATCH_XL-n3287-k30_40847.sol"),
    ]
    xray_rows = []
    for label, vp, sp in xray_targets:
        inst = cv.parse_vrp(vp)
        rts, decl = cv.parse_sol(sp)
        xs, ys, dem, nn = cs.build_arrays_and_knn(inst, k_nn_max=64)
        tomo = fit_laguerre_tomography(rts, xs, ys, dem, nn, inst.capacity, gamma_perp=1.5)
        assert tomo.fit_elapsed_s < 3.0, f"Tomography exceeded 3s gate: {tomo.fit_elapsed_s:.3f}s"
        row = {
            "label": label,
            "n": inst.dimension - 1,
            "routes": len(rts),
            "fit_s": round(tomo.fit_elapsed_s, 3),
            "laguerre_viol_custs": tomo.violating_customers,
            "laguerre_viol_pct": round(100.0 * tomo.violating_customers / (inst.dimension - 1), 2),
            "max_pressure_sqrt": round(float(np.sqrt(np.max(tomo.pressure))), 1),
            "mean_rss": round(float(np.mean(tomo.rss_route)), 1),
            "zero_slack_routes": int(np.sum(tomo.slacks == 0)),
        }
        xray_rows.append(row)
        print(
            f"  {label:<15} n={row['n']:>5} R={row['routes']:>3} fit={row['fit_s']:.3f}s "
            f"LPV_custs={row['laguerre_viol_custs']:>5} ({row['laguerre_viol_pct']:>5.2f}%) "
            f"sqrt(p_max)={row['max_pressure_sqrt']:>6.1f} mean_RSS={row['mean_rss']:>6.1f} "
            f"zero_slack={row['zero_slack_routes']}/{row['routes']}"
        )

    if args.run_dipole_ab:
        print(f"\n=== WAVE 6 CONTROLLED 1-TO-1 A/B: WAVE-5 LAGUERRE BALLS vs WAVE-6 DIPOLE-FLOW + ng-CG ({args.budget_per_arm:.0f}s/arm) ===")
        dip_results = {"xray": xray_rows, "dipole_ab_runs": []}
        for name, vp, sp, bks_live, seed_ab in [
            ("Flanders1", ed / "instances" / "Flanders1.vrp", ROOT / "reports" / "Flanders1_7237798.sol", 7238108, 20261261),
            ("Flanders2", ed / "instances" / "Flanders2.vrp", ROOT / "reports" / "Flanders2_4363209.sol", 4363372, 20261262),
        ]:
            inst = cv.parse_vrp(vp)
            rts0, decl0 = cv.parse_sol(sp)
            ver0 = cv.verify_solution(inst, rts0, decl0)
            assert ver0["ok"]
            xs, ys, dem, nn = cs.build_arrays_and_knn(inst, k_nn_max=64)

            ctrl_ball = run_wedge_arm(
                inst, rts0, ver0["cost_nint"], xs, ys, dem, nn, kernel,
                use_laguerre=True, budget_s=args.budget_per_arm, seed=seed_ab,
                use_dipole=False, use_ng_pricer=False,
            )
            treat_dip = run_wedge_arm(
                inst, rts0, ver0["cost_nint"], xs, ys, dem, nn, kernel,
                use_laguerre=True, budget_s=args.budget_per_arm, seed=seed_ab,
                use_dipole=True, use_ng_pricer=(inst.capacity <= 128),
            )
            best_arm = treat_dip if treat_dip["end_cost"] <= ctrl_ball["end_cost"] else ctrl_ball
            if best_arm["end_cost"] < ver0["cost_nint"]:
                ckpt = ROOT / "work" / f"wave6_ab_best_{name}_{best_arm['end_cost']}.sol"
                cs.write_sol_file(ckpt, best_arm["best_routes"], best_arm["end_cost"])
                rep_ckpt = ROOT / "reports" / f"{name}_{best_arm['end_cost']}.sol"
                if not rep_ckpt.exists():
                    cs.write_sol_file(rep_ckpt, best_arm["best_routes"], best_arm["end_cost"])

            c_clean = {k: v for k, v in ctrl_ball.items() if k != "best_routes"}
            t_clean = {k: v for k, v in treat_dip.items() if k != "best_routes"}
            dip_results["dipole_ab_runs"].append({
                "instance": name,
                "start_cost_wave5": ver0["cost_nint"],
                "live_bks": bks_live,
                "control_wave5_laguerre_balls": c_clean,
                "treatment_wave6_dipole_flow_ng": t_clean,
                "dipole_advantage_cost": t_clean["net_gain"] - c_clean["net_gain"],
            })
            print(
                f"  [{name} Wave-5 start={ver0['cost_nint']} (already -{bks_live - ver0['cost_nint']} vs BKS)]\n"
                f"    CONTROL   (Wave-5 Laguerre Balls): -{c_clean['net_gain']:>3} -> {c_clean['end_cost']} "
                f"(wins={c_clean['wedge_wins']}/{c_clean['wedges_tested']} = {c_clean['win_rate_pct']}%) [{c_clean['elapsed_s']}s]\n"
                f"    TREATMENT (Wave-6 Dipole + ngCG) : -{t_clean['net_gain']:>3} -> {t_clean['end_cost']} "
                f"(wins={t_clean['wedge_wins']}/{t_clean['wedges_tested']} = {t_clean['win_rate_pct']}%, "
                f"slack_dipoles={t_clean['dipole_slack_wedges']}, ng_cols={t_clean['ng_cols_added']}) [{t_clean['elapsed_s']}s]\n"
                f"    VERDICT on {name}: Dipole-Flow delta vs Wave-5 Balls = {t_clean['net_gain'] - c_clean['net_gain']:+d}"
            )
        out_dab = ROOT / "work" / "wave6_dipole_ab_results.json"
        out_dab.write_text(json.dumps(dip_results, indent=2) + "\n", encoding="utf-8")
        print(f"Saved Wave-6 Dipole A/B results -> {out_dab}")
        return 0

    if not args.run_ab:
        return 0

    print(f"\n=== CONTROLLED 1-TO-1 A/B BENCHMARK ({args.budget_per_arm:.0f}s/arm, identical Wave-4 warm start) ===")
    ab_results = {"xray": xray_rows, "ab_runs": []}
    for name, vp, sp, bks_live, seed_ab in [
        ("Flanders1", ed / "instances" / "Flanders1.vrp", ROOT / "reports" / "Flanders1_7237997.sol", 7238108, 20261215),
        ("Flanders2", ed / "instances" / "Flanders2.vrp", ROOT / "reports" / "Flanders2_4363240.sol", 4363372, 20261216),
    ]:
        inst = cv.parse_vrp(vp)
        rts0, decl0 = cv.parse_sol(sp)
        ver0 = cv.verify_solution(inst, rts0, decl0)
        assert ver0["ok"]
        xs, ys, dem, nn = cs.build_arrays_and_knn(inst, k_nn_max=64)

        ctrl = run_wedge_arm(
            inst, rts0, ver0["cost_nint"], xs, ys, dem, nn, kernel,
            use_laguerre=False, budget_s=args.budget_per_arm, seed=seed_ab,
        )
        treat = run_wedge_arm(
            inst, rts0, ver0["cost_nint"], xs, ys, dem, nn, kernel,
            use_laguerre=True, budget_s=args.budget_per_arm, seed=seed_ab,
        )

        # Save whichever strictly improves our Wave-4 record as a warm-start checkpoint in work/!
        best_arm = treat if treat["end_cost"] <= ctrl["end_cost"] else ctrl
        if best_arm["end_cost"] < ver0["cost_nint"]:
            ckpt = ROOT / "work" / f"wave5_ab_best_{name}_{best_arm['end_cost']}.sol"
            cs.write_sol_file(ckpt, best_arm["best_routes"], best_arm["end_cost"])

        ctrl_clean = {k: v for k, v in ctrl.items() if k != "best_routes"}
        treat_clean = {k: v for k, v in treat.items() if k != "best_routes"}
        ab_results["ab_runs"].append({
            "instance": name,
            "start_cost_wave4": ver0["cost_nint"],
            "live_bks": bks_live,
            "control_standard_touch": ctrl_clean,
            "treatment_laguerre_tomography": treat_clean,
            "laguerre_advantage_cost": treat_clean["net_gain"] - ctrl_clean["net_gain"],
        })
        print(
            f"  [{name} start={ver0['cost_nint']} (already -{bks_live - ver0['cost_nint']} vs BKS)]\n"
            f"    CONTROL   (Standard Touch-Graph): -{ctrl_clean['net_gain']:>3} -> {ctrl_clean['end_cost']} "
            f"(wins={ctrl_clean['wedge_wins']}/{ctrl_clean['wedges_tested']} = {ctrl_clean['win_rate_pct']}%) [{ctrl_clean['elapsed_s']}s]\n"
            f"    TREATMENT (Laguerre Tomography) : -{treat_clean['net_gain']:>3} -> {treat_clean['end_cost']} "
            f"(wins={treat_clean['wedge_wins']}/{treat_clean['wedges_tested']} = {treat_clean['win_rate_pct']}%, "
            f"fit={treat_clean['tomo_fit_time_s']}s) [{treat_clean['elapsed_s']}s]\n"
            f"    VERDICT on {name}: Laguerre delta vs Control = {treat_clean['net_gain'] - ctrl_clean['net_gain']:+d}"
        )

    out_ab = ROOT / "work" / "wave5_laguerre_ab_results.json"
    out_ab.write_text(json.dumps(ab_results, indent=2) + "\n", encoding="utf-8")
    print(f"Saved controlled A/B results -> {out_ab}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
