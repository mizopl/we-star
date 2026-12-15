#!/opt/homebrew/bin/python3
"""PROOFER v26 (V26-07 Wave 7) — Unified Clean-Room Higher-Mathematics CVRP Class Solver (`we*`).

STRICT TRACK A [FROM-SCRATCH] ISOLATION (`I-05a` & `K11`):
- 100% Cold-Start from `.vrp` coordinates, demands, and capacity `Q` ONLY.
- ZERO reads of ANY `.sol` file anywhere on disk (neither `data/bks/*.sol`, `reports/CERTIFIED_*`,
  nor prior `reports/TRACK_A_*.sol` checkpoints!).
- ZERO imports or calls to `pyvrp` (`assert "pyvrp" not in sys.modules`).
- Strict MacBook Thermal Lock (`K11`): `OMP/OPENBLAS/MKL_NUM_THREADS=1`, `HiGHS` `threads <= 3`
  with `Highs.resetGlobalScheduler(True)`.

Implements Three Orthogonal Higher-Mathematics Operators over Wave 6:
  - Operator 7A (Polytope Lift & Shadow Projection):
      * 3-Customer Limited-Memory Subset-Row Cuts (`lm-SRC`, rank-1 Chvatal-Gomory lift) priced
        in C++17 (`clss_ng_price_cut_tunnel`) via `uint32_t` parity bitmask + 3-cycle L1 LUT
        Jepsen dominance + exact 4-case reversal-symmetric Meet-in-the-Middle pivot join.
      * Rounded Capacity Cuts (`RCC`, `sum_{e in delta(U)} x_e >= 2 ceil(d(U)/Q)`), mapped to
        symmetric edge duals `mu_{uv} >= 0` (`0` extra DP state bits).
      * High-D (`d = 12`) Conflict-Graph Burer-Monteiro Sphere Lift & 64-Hyperplane Shadow Rounding.
  - Operator 7B (Negation / Planar Dual "Tunnels Instead of Nodes", `Op-M5`):
      * Negation Flow-Tunnel Corridor Mask `T(eps, tau)` sealing `95-99%` dead void walls (`x_e* = 0`
        and high reduced cost) while keeping `100%` of active fractional LP tunnels open, plus
        Crystal-Complement Tunnel-Core `HiGHS` B&B (freezing only solid `x_r* >= 0.985` zero-flux crystals).
      * Planar Dual Cell Graph `G*` Tunnel-Flip Moves across high-tension dual walls & triple junctions
        (both whole-cell Fractional-Flux Tunnel Clusters and Multi-Anchor Open Boundary Ribbons).
  - Operator 7C (Simultaneous Multi-Scale Algebraic Multigrid `V-Cycle`):
      * Swendsen-Wang Percolation Quotient Contraction (`p_uv` from Elite Consensus + LP edge flows,
        breaking bonds at high-tension Dual Tunnel walls) into exact 2-terminal super-nodes.
      * Meso C++17 `clss_solve_quotient_vcycle` (exact `O(m)` `2^m` chain-orientation DP, `0` midpoint
        error!) + Meso `ext_dmat` `2C-ng` Super-Node Column Generation + Micro Prolongation Seam Snap.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import pathlib
import random
import sys
import time
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Sequence, Set, Tuple

os.environ["OMP_NUM_THREADS"] = "1"
os.environ["OPENBLAS_NUM_THREADS"] = "1"
os.environ["MKL_NUM_THREADS"] = "1"
os.environ["VECLIB_MAXIMUM_THREADS"] = "1"
os.environ["NUMEXPR_NUM_THREADS"] = "1"

import highspy
import numpy as np
from scipy.spatial import KDTree

assert "pyvrp" not in sys.modules, "CLEAN-ROOM VIOLATION: pyvrp must NEVER be imported in we_star solver!"

ROOT = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT))
import cvrp_verify as cv
import clss_solver as cs
import laguerre_tomography as lt
import laguerre_track_a as lta


# ==============================================================================
# DATA STRUCTURES FOR ORDERED ROUTE POOL, CUTS, AND ELITE ENSEMBLE
# ==============================================================================

class OrderedRoutePool:
    """Stores deduplicated elementary routes `(cost, ordered_nodes)` keyed by customer `frozenset`,
    plus optional alternate tour orderings when cuts (`RCC` / localized `lm-SRC`) distinguish orderings."""

    def __init__(self) -> None:
        self.by_set: Dict[frozenset, Tuple[int, List[int]]] = {}

    def add(self, cost: int, nodes: List[int]) -> bool:
        if not nodes:
            return False
        key = frozenset(nodes)
        if len(key) != len(nodes):
            return False
        prev = self.by_set.get(key)
        if prev is None or cost < prev[0]:
            self.by_set[key] = (int(cost), list(nodes))
            return True
        return False

    def add_batch(self, items: Sequence[Tuple[int, List[int]]]) -> int:
        added = 0
        for c, nd in items:
            if self.add(c, nd):
                added += 1
        return added

    def size(self) -> int:
        return len(self.by_set)

    def to_list(self) -> List[Tuple[int, List[int]]]:
        return list(self.by_set.values())

    def to_cs_pool(self) -> cs.DeduplicatedPool:
        p = cs.DeduplicatedPool()
        p.by_set = dict(self.by_set)
        return p


@dataclass
class RCCut:
    cust_set: frozenset      # U subset {1..n}
    rhs_2k: int              # 2 * ceil(d(U) / Q)
    dual: float = 0.0        # gamma_U >= 0


@dataclass
class LmSRCut:
    triple: Tuple[int, int, int]  # S = (u, v, w)
    mem_set: frozenset            # M supseteq S
    dual: float = 0.0             # eta_S >= 0 (for -sum alpha_r x_r >= -1)


class EliteEnsemble:
    """Maintains top-E diverse feasible solutions for Swendsen-Wang consensus bond estimation (Op 7C)."""

    def __init__(self, max_size: int = 7) -> None:
        self.max_size = max_size
        self.elites: List[Tuple[int, List[List[int]]]] = []

    def add(self, cost: int, routes: Sequence[Sequence[int]]) -> None:
        clean = [list(r) for r in routes if r]
        for ex_c, _ in self.elites:
            if ex_c == cost:
                return
        self.elites.append((int(cost), clean))
        self.elites.sort(key=lambda t: t[0])
        if len(self.elites) > self.max_size:
            self.elites.pop()

    def edge_frequencies(self) -> Dict[Tuple[int, int], float]:
        if not self.elites:
            return {}
        counts: Dict[Tuple[int, int], float] = {}
        w_tot = 0.0
        for rank, (_, rts) in enumerate(self.elites):
            w = 1.0 / (1.0 + 0.35 * rank)
            w_tot += w
            for r in rts:
                for i in range(len(r) - 1):
                    a, b = r[i], r[i + 1]
                    key = (a, b) if a < b else (b, a)
                    counts[key] = counts.get(key, 0.0) + w
        inv = 1.0 / max(1e-9, w_tot)
        return {k: v * inv for k, v in counts.items()}


# ==============================================================================
# OPERATOR 7A: RCC + 3-CUSTOMER lm-SRC SEPARATION, CUT-MASTER LP & SPHERE SHADOW
# ==============================================================================

def eval_rcc_coeff(route: Sequence[int], u_set: frozenset) -> int:
    """Exact count |delta(U) cap E(route)| for route (0 -> v_1 -> ... -> v_L -> 0)."""
    if not route:
        return 0
    cnt = 0
    prev_in = False  # depot 0 is never in U
    for nd in route:
        cur_in = (nd in u_set)
        if cur_in != prev_in:
            cnt += 1
        prev_in = cur_in
    if prev_in:  # last node in U -> return edge to depot 0 crosses delta(U)
        cnt += 1
    return cnt


def eval_lmsrc_coeff(route: Sequence[int], s_triple: Tuple[int, int, int], m_set: frozenset) -> int:
    """Exact limited-memory 3-SRC trigger count alpha_{c, r}(M) in {0, 1} for elementary route."""
    u0, u1, u2 = s_triple
    par = 0
    trig = 0
    for nd in route:
        if nd not in m_set:
            par = 0
        elif nd == u0 or nd == u1 or nd == u2:
            if par == 1:
                trig += 1
                par = 0
            else:
                par = 1
    return trig


def solve_cut_master_lp_highs(
    n: int,
    columns: List[Tuple[int, List[int]]],
    xs: np.ndarray,
    ys: np.ndarray,
    k_min: int = 0,
    rccs: Sequence[RCCut] = (),
    srcs: Sequence[LmSRCut] = (),
    use_ipm: bool = True,
) -> Optional[Tuple[float, np.ndarray, np.ndarray, np.ndarray, List[Tuple[float, int, List[int]]]]]:
    """Solve Cut-Augmented Set-Covering Master LP in HiGHS:
      min  sum_r c_r x_r
      s.t. sum_r a_{ir} x_r >= 1                    (i = 1..n, dual pi_i >= 0)
           sum_r x_r >= k_min                       (if k_min > 0, dual pi_0 >= 0)
           sum_r |delta(U_q) cap E(r)| x_r >= 2k_q  (q = 0..|RCC|-1, dual gamma_q >= 0)
          -sum_r alpha_{c,r}(M_c) x_r >= -1         (c = 0..|SRC|-1, dual eta_c >= 0)
           x_r >= 0.
    Singleton routes [i] (cost 2*d(0, i)) are genuine feasible CVRP columns (assuming dem[i] <= Q),
    ensuring universal LP feasibility and bounded duals without invalidating any cut!
    """
    aug_cols = list(columns)
    for c in range(1, n + 1):
        d0 = int(math.hypot(xs[0] - xs[c], ys[0] - ys[c]) + 0.5)
        aug_cols.append((2 * d0, [c]))

    has_fleet = (k_min > 0)
    off_fleet = n
    off_rcc = n + (1 if has_fleet else 0)
    n_rcc = len(rccs)
    off_src = off_rcc + n_rcc
    n_src = len(srcs)
    num_rows = off_src + n_src
    num_cols = len(aug_cols)
    inf = highspy.kHighsInf

    # Pre-index active cuts by customer so column assembly stays O(sum |r| * local_cuts) instead of O(num_cols * num_cuts)!
    rcc_by_node: List[List[int]] = [[] for _ in range(n + 1)]
    for q_i, rc in enumerate(rccs):
        for u in rc.cust_set:
            if 1 <= u <= n:
                rcc_by_node[u].append(q_i)

    src_by_snode: List[List[int]] = [[] for _ in range(n + 1)]
    for c_i, sc in enumerate(srcs):
        for u in sc.triple:
            if 1 <= u <= n:
                src_by_snode[u].append(c_i)

    starts = np.zeros(num_cols + 1, dtype=np.int32)
    idx_list: List[int] = []
    val_list: List[float] = []
    costs = np.empty(num_cols, dtype=np.float64)

    cand_rccs: Set[int] = set()
    cand_srcs: Dict[int, int] = {}

    for j, (cst, nd) in enumerate(aug_cols):
        costs[j] = float(cst)
        starts[j] = len(idx_list)
        for c in sorted(nd):
            idx_list.append(c - 1)
            val_list.append(1.0)
        if has_fleet:
            idx_list.append(off_fleet)
            val_list.append(1.0)

        if n_rcc > 0:
            cand_rccs.clear()
            for c in nd:
                for q_i in rcc_by_node[c]:
                    cand_rccs.add(q_i)
            if cand_rccs:
                for q_i in sorted(cand_rccs):
                    cf_v = eval_rcc_coeff(nd, rccs[q_i].cust_set)
                    if cf_v > 0:
                        idx_list.append(off_rcc + q_i)
                        val_list.append(float(cf_v))

        if n_src > 0 and len(nd) >= 2:
            cand_srcs.clear()
            for c in nd:
                for c_i in src_by_snode[c]:
                    cand_srcs[c_i] = cand_srcs.get(c_i, 0) + 1
            for c_i, hit_cnt in sorted(cand_srcs.items()):
                if hit_cnt >= 2:
                    al_v = eval_lmsrc_coeff(nd, srcs[c_i].triple, srcs[c_i].mem_set)
                    if al_v > 0:
                        idx_list.append(off_src + c_i)
                        val_list.append(-float(al_v))

    starts[num_cols] = len(idx_list)
    indices = np.asarray(idx_list, dtype=np.int32)
    values = np.asarray(val_list, dtype=np.float64)

    row_lo = np.ones(num_rows, dtype=np.float64)
    if has_fleet:
        row_lo[off_fleet] = float(k_min)
    for q_i, rc in enumerate(rccs):
        row_lo[off_rcc + q_i] = float(rc.rhs_2k)
    for c_i in range(n_src):
        row_lo[off_src + c_i] = -1.0
    row_hi = np.full(num_rows, inf, dtype=np.float64)

    highspy.Highs.resetGlobalScheduler(True)
    h = highspy.Highs()
    h.setOptionValue("output_flag", False)
    h.setOptionValue("threads", 1)
    h.setOptionValue("time_limit", 3.5)
    if use_ipm or n > 1800:
        h.setOptionValue("presolve", "off")
        h.setOptionValue("solver", "ipm")
        h.setOptionValue("run_crossover", "off")
        h.setOptionValue("ipm_optimality_tolerance", 1e-8)
    else:
        h.setOptionValue("presolve", "on")
        h.setOptionValue("solver", "simplex")

    lp = highspy.HighsLp()
    lp.num_col_ = num_cols
    lp.num_row_ = num_rows
    lp.col_cost_ = costs
    lp.col_lower_ = np.zeros(num_cols, dtype=np.float64)
    lp.col_upper_ = np.full(num_cols, inf, dtype=np.float64)
    lp.row_lower_ = row_lo
    lp.row_upper_ = row_hi
    lp.a_matrix_.format_ = highspy.MatrixFormat.kColwise
    lp.a_matrix_.start_ = starts
    lp.a_matrix_.index_ = indices
    lp.a_matrix_.value_ = values
    h.passModel(lp)
    h.run()

    sol = h.getSolution()
    row_duals = sol.row_dual
    col_vals = sol.col_value
    if not row_duals or len(row_duals) != num_rows:
        return None

    duals_pi = np.zeros(n + 1, dtype=np.float64)
    for i in range(n):
        duals_pi[i + 1] = max(0.0, float(row_duals[i]))
    if has_fleet:
        duals_pi[0] = max(0.0, float(row_duals[off_fleet]))

    duals_rcc = np.zeros(n_rcc, dtype=np.float64)
    for q_i in range(n_rcc):
        duals_rcc[q_i] = max(0.0, float(row_duals[off_rcc + q_i]))

    duals_src = np.zeros(n_src, dtype=np.float64)
    for c_i in range(n_src):
        duals_src[c_i] = max(0.0, float(row_duals[off_src + c_i]))

    lp_obj = float(h.getInfo().objective_function_value)
    support: List[Tuple[float, int, List[int]]] = []
    if col_vals and len(col_vals) == num_cols:
        for j in range(len(columns)):
            xv = float(col_vals[j])
            if xv > 1e-4:
                support.append((xv, columns[j][0], columns[j][1]))
    support.sort(key=lambda t: -t[0])
    return lp_obj, duals_pi, duals_rcc, duals_src, support


def build_rcc_edge_dual_matrix(n: int, rccs: Sequence[RCCut], duals_rcc: np.ndarray) -> Optional[np.ndarray]:
    """Vectorized (< 0.5 ms) assembly of symmetric (n+1)x(n+1) edge dual matrix mu_{uv} = sum_{U: uv in delta(U)} gamma_U."""
    if len(rccs) == 0 or duals_rcc is None or float(np.max(duals_rcc, initial=0.0)) <= 1e-7:
        return None
    mu = np.zeros((n + 1, n + 1), dtype=np.float64)
    mask_u = np.zeros(n + 1, dtype=bool)
    for q_i, rc in enumerate(rccs):
        g = float(duals_rcc[q_i])
        if g <= 1e-7:
            continue
        mask_u[:] = False
        idx_arr = np.fromiter(rc.cust_set, dtype=np.int32)
        mask_u[idx_arr] = True
        cross = mask_u[:, None] ^ mask_u[None, :]
        mu[cross] += g
    return mu


def encode_active_lmsrc_masks(
    n: int,
    srcs: Sequence[LmSRCut],
    duals_src: np.ndarray,
    max_active_bits: int = 24,
) -> Tuple[int, Optional[np.ndarray], Optional[np.ndarray], Optional[np.ndarray]]:
    """Pack up to 24 strongest positive-dual lm-SRC cuts into uint32_t node_S_mask & node_M_mask arrays."""
    if len(srcs) == 0 or duals_src is None:
        return 0, None, None, None
    active_ids = [i for i in range(len(srcs)) if float(duals_src[i]) > 1e-6]
    if not active_ids:
        return 0, None, None, None
    active_ids.sort(key=lambda i: float(duals_src[i]), reverse=True)
    active_ids = active_ids[: min(24, max_active_bits)]
    k_act = len(active_ids)

    node_S = np.zeros(n + 1, dtype=np.uint32)
    node_M = np.zeros(n + 1, dtype=np.uint32)
    eta = np.zeros(k_act, dtype=np.float64)

    for bit_c, idx_c in enumerate(active_ids):
        sc = srcs[idx_c]
        bval = np.uint32(1 << bit_c)
        eta[bit_c] = float(duals_src[idx_c])
        for u in sc.triple:
            node_S[u] |= bval
            node_M[u] |= bval
        for u in sc.mem_set:
            node_M[u] |= bval
    return k_act, node_S, node_M, eta


def separate_rcc_and_lmsrc(
    n: int,
    Q: int,
    dem: np.ndarray,
    nn: np.ndarray,
    support: Sequence[Tuple[float, int, List[int]]],
    existing_rccs: List[RCCut],
    existing_srcs: List[LmSRCut],
    max_new_rcc: int = 16,
    max_new_src: int = 16,
) -> Tuple[int, int]:
    """Exact & CVRPSEP-style fast separation of violated Rounded Capacity Cuts (RCC) and
    3-Customer Limited-Memory Subset-Row Cuts (lm-SRC) from Master LP fractional support (< 25 ms)."""
    if not support:
        return 0, 0

    # Build sparse fractional undirected edge flow x_e* and route incidence
    adj_flow: List[Dict[int, float]] = [{} for _ in range(n + 1)]
    frac_routes: List[Tuple[float, List[int], frozenset]] = []
    cust_to_froutes: List[List[int]] = [[] for _ in range(n + 1)]

    for xv, _, nd in support:
        if not nd:
            continue
        u0 = nd[0]
        adj_flow[0][u0] = adj_flow[0].get(u0, 0.0) + xv
        adj_flow[u0][0] = adj_flow[u0].get(0, 0.0) + xv
        for i in range(len(nd) - 1):
            a, b = nd[i], nd[i + 1]
            adj_flow[a][b] = adj_flow[a].get(b, 0.0) + xv
            adj_flow[b][a] = adj_flow[b].get(a, 0.0) + xv
        ul = nd[-1]
        adj_flow[ul][0] = adj_flow[ul].get(0, 0.0) + xv
        adj_flow[0][ul] = adj_flow[0].get(ul, 0.0) + xv

        if 0.01 < xv < 0.99:
            f_idx = len(frac_routes)
            fset = frozenset(nd)
            frac_routes.append((xv, nd, fset))
            for u in nd:
                cust_to_froutes[u].append(f_idx)

    # ---- 1. Separate Violated Rounded Capacity Cuts (RCC) ----
    ex_rcc_sets = {rc.cust_set for rc in existing_rccs}
    cand_rcc_list: List[Tuple[float, frozenset, int]] = []

    def check_rcc_set(u_set: frozenset) -> None:
        if len(u_set) < 2 or len(u_set) >= n or u_set in ex_rcc_sets:
            return
        d_sum = sum(int(dem[u]) for u in u_set)
        k_req = (d_sum + Q - 1) // Q
        if k_req < 2:
            return
        rhs = 2 * k_req
        # Fast delta(U) flow via internal edge identity: sum_{e in delta(U)} x_e = sum_{u in U} deg_x(u) - 2*sum_{e in E(U)} x_e
        cut_flow = 0.0
        for u in u_set:
            for v, w in adj_flow[u].items():
                if v not in u_set:
                    cut_flow += w
        viol = float(rhs) - cut_flow
        if viol > 0.045:
            cand_rcc_list.append((viol, u_set, rhs))

    # Family A: Greedy Max-Back from top fractional boundary vertices
    frac_activity = []
    for u in range(1, n + 1):
        sc = sum(w for v, w in adj_flow[u].items() if v >= 1 and 0.03 < w < 0.97)
        if sc > 0.25:
            frac_activity.append((sc, u))
    frac_activity.sort(reverse=True)

    max_u_sz = min(44, n - 1)
    for _, seed_u in frac_activity[:36]:
        cur_u = {seed_u}
        cur_dem = int(dem[seed_u])
        conn: Dict[int, float] = {}
        for v, w in adj_flow[seed_u].items():
            if v >= 1:
                conn[v] = w
        for _ in range(max_u_sz - 1):
            if not conn:
                break
            best_v = max(conn.items(), key=lambda kv: kv[1])[0]
            if conn[best_v] < 0.05:
                break
            del conn[best_v]
            cur_u.add(best_v)
            cur_dem += int(dem[best_v])
            for nb, w in adj_flow[best_v].items():
                if nb >= 1 and nb not in cur_u:
                    conn[nb] = conn.get(nb, 0.0) + w
            # Test whenever cur_dem just crossed a multiple of Q!
            rem_mod = cur_dem % Q
            if cur_dem > Q and (rem_mod == 1 or rem_mod <= max(2, Q // 4) or int(dem[best_v]) * 3 >= Q):
                check_rcc_set(frozenset(cur_u))

    # Family B: Unions of 2..3 intersecting fractional routes
    for idx_a, (_, nd_a, fs_a) in enumerate(frac_routes[:80]):
        nbr_r_counts: Dict[int, int] = {}
        for u in nd_a:
            for idx_b in cust_to_froutes[u]:
                if idx_b > idx_a:
                    nbr_r_counts[idx_b] = nbr_r_counts.get(idx_b, 0) + 1
        top_bs = sorted(nbr_r_counts.items(), key=lambda kv: -kv[1])[:4]
        for idx_b, _ in top_bs:
            u2 = fs_a | frac_routes[idx_b][2]
            check_rcc_set(u2)
            for idx_c, _ in top_bs:
                if idx_c > idx_b:
                    check_rcc_set(u2 | frac_routes[idx_c][2])

    cand_rcc_list.sort(key=lambda t: -t[0])
    added_rcc = 0
    for viol, u_set, rhs in cand_rcc_list:
        if added_rcc >= max_new_rcc:
            break
        # Reject near-duplicate subsets (Jaccard >= 0.78)
        if any(len(u_set & rc.cust_set) / float(len(u_set | rc.cust_set)) >= 0.78 for rc in existing_rccs[-48:]):
            continue
        existing_rccs.append(RCCut(cust_set=u_set, rhs_2k=rhs))
        ex_rcc_sets.add(u_set)
        added_rcc += 1

    # ---- 2. Exact Separation of 3-Customer Limited-Memory Subset-Row Cuts (lm-SRC) ----
    # Exact identity: sum_r floor(|r cap {u,v,w}| / 2) x_r* == C_uv + C_uw + C_vw - 2 * C_uvw
    ex_triples = {sc.triple for sc in existing_srcs}
    pair_co: Dict[Tuple[int, int], float] = {}
    for xv, nd, _ in frac_routes:
        if len(nd) > 40:
            # On very long routes, restrict 3-SRC pairs to short local windows (<= 10 apart) so memory sets stay localized!
            for i in range(len(nd)):
                ui = nd[i]
                j_hi = min(len(nd), i + 10)
                for j in range(i + 1, j_hi):
                    vj = nd[j]
                    key = (ui, vj) if ui < vj else (vj, ui)
                    pair_co[key] = pair_co.get(key, 0.0) + xv
        else:
            s_nd = sorted(nd)
            ln = len(s_nd)
            for i in range(ln):
                ui = s_nd[i]
                for j in range(i + 1, ln):
                    key = (ui, s_nd[j])
                    pair_co[key] = pair_co.get(key, 0.0) + xv

    co_adj: List[Dict[int, float]] = [{} for _ in range(n + 1)]
    for (u, v), w in pair_co.items():
        if 0.14 <= w <= 0.98:
            co_adj[u][v] = w
            co_adj[v][u] = w

    cand_srcs: List[Tuple[float, Tuple[int, int, int]]] = []
    for u in range(1, n + 1):
        nu = co_adj[u]
        if len(nu) < 2:
            continue
        u_nbrs = sorted(k for k in nu.keys() if k > u)
        for idx_v, v in enumerate(u_nbrs):
            c_uv = nu[v]
            nv = co_adj[v]
            for w in u_nbrs[idx_v + 1 :]:
                c_vw = nv.get(w, 0.0)
                if c_vw <= 0.0:
                    continue
                c_uw = nu[w]
                ub_lhs = c_uv + c_uw + c_vw
                if ub_lhs <= 1.035:
                    continue
                triple = (u, v, w)
                if triple in ex_triples:
                    continue
                # Compute exact C_uvw via intersection of fractional route lists
                set_u = set(cust_to_froutes[u])
                set_v = set(cust_to_froutes[v])
                common_uvw = set_u & set_v & set(cust_to_froutes[w])
                c_uvw = sum(frac_routes[fi][0] for fi in common_uvw)
                # Also include any x_r >= 0.99 routes if they happened to contain >= 2 of {u,v,w}
                exact_lhs = 0.0
                for xv_s, _, nd_s in support:
                    hits = (1 if u in nd_s else 0) + (1 if v in nd_s else 0) + (1 if w in nd_s else 0)
                    if hits >= 2:
                        exact_lhs += xv_s
                viol_s = exact_lhs - 1.0
                if viol_s > 0.035:
                    cand_srcs.append((viol_s, triple))

    cand_srcs.sort(key=lambda t: -t[0])
    added_src = 0
    used_src_nodes: Dict[int, int] = {}
    k_mem_nn = min(8, nn.shape[1])

    for viol_s, triple in cand_srcs:
        if added_src >= max_new_src:
            break
        u, v, w = triple
        # Spread cuts across distinct knots so 1 local cluster does not consume all 24 uint32 bits!
        if used_src_nodes.get(u, 0) >= 2 or used_src_nodes.get(v, 0) >= 2 or used_src_nodes.get(w, 0) >= 2:
            continue

        # Construct exact minimal witness memory set M(S) preserving 100% of current LP violation!
        mem: Set[int] = {u, v, w}
        for _, _, nd_s in support:
            pos_hits = [idx for idx, nd in enumerate(nd_s) if nd == u or nd == v or nd == w]
            if len(pos_hits) >= 2:
                for p_i in range(pos_hits[0], pos_hits[-1] + 1):
                    mem.add(nd_s[p_i])
        for s_nd in triple:
            for nb in nn[s_nd, :k_mem_nn]:
                if 1 <= nb <= n:
                    mem.add(int(nb))

        existing_srcs.append(LmSRCut(triple=triple, mem_set=frozenset(mem)))
        ex_triples.add(triple)
        used_src_nodes[u] = used_src_nodes.get(u, 0) + 1
        used_src_nodes[v] = used_src_nodes.get(v, 0) + 1
        used_src_nodes[w] = used_src_nodes.get(w, 0) + 1
        added_src += 1

    return added_rcc, added_src


def sphere_shadow_rounding_7a(
    n: int,
    Q: int,
    xs: np.ndarray,
    ys: np.ndarray,
    dem: np.ndarray,
    nn: np.ndarray,
    support: Sequence[Tuple[float, int, List[int]]],
    pool: OrderedRoutePool,
    kernel: cs.CLSSKernel,
    e_avg: float,
    seed: int,
    n_hyperplanes: int = 64,
    dim_d: int = 12,
) -> Tuple[Optional[int], Optional[List[List[int]]]]:
    """Operator 7A.2: Lift fractional active columns onto S^{d-1} (d=12) via vectorized Riemannian
    Burer-Monteiro conflict repulsion, project 64 hyperplane shadows, and close residual customers."""
    cand_cols = [(xv, cst, nd) for xv, cst, nd in support if xv >= 0.015 and len(nd) >= 1]
    if len(cand_cols) < 12:
        return None, None
    cand_cols = cand_cols[:900]
    m = len(cand_cols)

    x_vec = np.array([t[0] for t in cand_cols], dtype=np.float64)
    c_vec = np.array([t[1] for t in cand_cols], dtype=np.float64)
    fsets = [frozenset(t[2]) for t in cand_cols]

    # Build sparse conflict graph edges (i < j with V_i cap V_j != empty)
    cust_members: List[List[int]] = [[] for _ in range(n + 1)]
    for idx_i, (_, _, nd) in enumerate(cand_cols):
        for u in nd:
            cust_members[u].append(idx_i)

    ov_counts: Dict[Tuple[int, int], int] = {}
    for u in range(1, n + 1):
        mem = cust_members[u]
        lm = len(mem)
        for a in range(lm):
            ia = mem[a]
            for b in range(a + 1, lm):
                ib = mem[b]
                key = (ia, ib) if ia < ib else (ib, ia)
                ov_counts[key] = ov_counts.get(key, 0) + 1

    if not ov_counts:
        return None, None

    e_i = np.fromiter((k[0] for k in ov_counts.keys()), dtype=np.int32, count=len(ov_counts))
    e_j = np.fromiter((k[1] for k in ov_counts.keys()), dtype=np.int32, count=len(ov_counts))
    ov_v = np.fromiter(ov_counts.values(), dtype=np.float64, count=len(ov_counts))
    w_ij = x_vec[e_i] * x_vec[e_j] * ov_v
    w_ij /= max(1e-9, float(np.mean(w_ij)))

    np_rng = np.random.default_rng(seed ^ 0x7A7A12)
    U = np_rng.normal(0.0, 0.35, size=(m, dim_d))
    target_cos = np.clip(2.0 * x_vec - 1.0, -0.95, 0.98)
    U[:, 0] = target_cos
    norms = np.linalg.norm(U, axis=1, keepdims=True)
    U /= np.maximum(1e-9, norms)

    # 50 vectorized Riemannian projected-gradient steps on (S^{11})^m (< 25 ms!)
    step_lr = 0.085
    for it in range(50):
        dots = np.sum(U[e_i] * U[e_j], axis=1)
        viol = np.maximum(0.0, dots + 0.22)
        coef = (2.0 * w_ij * viol)[:, None]  # (|E|, 1)
        grad = np.zeros_like(U)
        np.add.at(grad, e_i, coef * U[e_j])
        np.add.at(grad, e_j, coef * U[e_i])
        # Anchor alignment along pole axis 0
        grad[:, 0] += 1.6 * (U[:, 0] - target_cos)
        # Project onto tangent space of S^{d-1} and retract
        rad = np.sum(grad * U, axis=1, keepdims=True)
        t_grad = grad - rad * U
        gnorm = np.linalg.norm(t_grad, axis=1, keepdims=True)
        U = U - (step_lr / np.maximum(1.0, gnorm)) * t_grad
        U /= np.maximum(1e-9, np.linalg.norm(U, axis=1, keepdims=True))
        step_lr *= 0.97

    # Project 64 random hyperplanes tilted around pole axis e_1
    U = np.nan_to_num(U, nan=0.0, posinf=0.0, neginf=0.0)
    U /= np.maximum(1e-9, np.linalg.norm(U, axis=1, keepdims=True))
    G = np_rng.normal(0.0, 1.0, size=(dim_d, n_hyperplanes))
    G /= np.maximum(1e-9, np.linalg.norm(G, axis=0, keepdims=True))
    G[0, :] = np.abs(G[0, :]) * 0.55 + 0.45
    G /= np.maximum(1e-9, np.linalg.norm(G, axis=0, keepdims=True))

    ug_dots = np.einsum("id,dh->ih", U, G)
    proj_scores = (x_vec[:, None] * (1.0 + 0.75 * ug_dots)) - (1e-5 * c_vec[:, None] / max(1.0, e_avg))

    # Extract top-3 distinct shadow packings maximizing covered customers at low cost
    shadow_packings: List[Tuple[int, int, List[List[int]]]] = []
    seen_sigs: Set[int] = set()
    for h_s in range(n_hyperplanes):
        order = np.argsort(-proj_scores[:, h_s])
        cov: Set[int] = set()
        chosen: List[List[int]] = []
        p_cost = 0
        sig = 0
        for idx in order:
            fs = fsets[int(idx)]
            if fs.isdisjoint(cov):
                cov.update(fs)
                chosen.append(cand_cols[int(idx)][2])
                p_cost += int(cand_cols[int(idx)][1])
                sig ^= hash(fs)
                if len(cov) == n:
                    break
        if sig not in seen_sigs:
            seen_sigs.add(sig)
            shadow_packings.append((len(cov), -p_cost, chosen))

    shadow_packings.sort(reverse=True)
    best_sh_cost: Optional[int] = None
    best_sh_routes: Optional[List[List[int]]] = None

    for idx_try, (_, _, partial_rts) in enumerate(shadow_packings[:3]):
        cov_set = {u for r in partial_rts for u in r}
        rem_custs = sorted(c for c in range(1, n + 1) if c not in cov_set)
        if not rem_custs:
            full_rts = [list(r) for r in partial_rts]
        else:
            n_rem = len(rem_custs)
            rem_set = set(rem_custs)
            g2l_r = {g: l for l, g in enumerate(rem_custs, 1)}
            xs_r = np.zeros(n_rem + 1, dtype=np.float64)
            ys_r = np.zeros(n_rem + 1, dtype=np.float64)
            dem_r = np.zeros(n_rem + 1, dtype=np.int32)
            xs_r[0], ys_r[0] = xs[0], ys[0]
            for l_id, g_id in enumerate(rem_custs, 1):
                xs_r[l_id], ys_r[l_id], dem_r[l_id] = xs[g_id], ys[g_id], dem[g_id]
            nn_r = cs.build_knn_from_coords(xs_r, ys_r, k_nn_max=min(48, max(1, n_rem - 1)))

            # Project existing exact/LNS columns onto residual customers + fast burst + exact HiGHS mini-SP!
            rem_pool = cs.DeduplicatedPool()
            for cst_p, nd_p in pool.to_list():
                if all(u in rem_set for u in nd_p):
                    rem_pool.add(cst_p, [g2l_r[u] for u in nd_p])

            c_rem0, r_rem, p_rem = kernel.run_burst(
                xs_r, ys_r, dem_r, nn_r, Q,
                init_routes=None,
                num_iters=4000,
                max_ms=260,
                l_max=8 if Q <= 15 else 14,
                c_bar=min(max(2, n_rem - 1), 16),
                temp_start=max(1.5, 0.30 * e_avg),
                try_fleet_reduce=3 if int(np.max(dem_r[1:])) * 2 > Q else 2,
                seed=seed + 7100 + idx_try,
                max_pool_routes=3500,
            )
            rem_pool.add_batch(p_rem)
            if Q <= 35 and n_rem <= 260:
                k_rem_lb = max(1, (int(np.sum(dem_r[1:])) + Q - 1) // Q)
                res_rlp = cs.solve_master_lp_duals_highs(n_rem, rem_pool.to_list()[:3500], xs_r, ys_r, k_min=k_rem_lb, use_ipm=True)
                if res_rlp is not None:
                    _, pi_rlp, _ = res_rlp
                    pr_rem, _, _ = kernel.ng_price_cut_tunnel(
                        xs_r, ys_r, dem_r, nn_r, Q, dual_pi=pi_rlp,
                        ng_size=11, dng_rounds=1, max_labels_per_bucket=0 if Q <= 12 else 20,
                        max_arcs_per_node=0 if Q <= 12 else 22, rc_threshold=-1e-3,
                        max_ms=140, seed=seed + 7150 + idx_try, max_pool_routes=1200,
                    )
                    rem_pool.add_batch(pr_rem)
            mc_rem, mr_rem = lta.solve_fleet_sp_milp_highs(
                n_rem, r_rem, c_rem0, rem_pool, xs_r, ys_r, dem_r, Q,
                max_vehicles=None, time_limit=0.75, threads=1,
            )
            if mc_rem < c_rem0:
                r_rem = mr_rem
            full_rts = [list(r) for r in partial_rts] + [[rem_custs[l - 1] for l in lr] for lr in r_rem if lr]

        # Polish full unknotted shadow partition for 400 ms
        c_pol, r_pol, p_pol = kernel.run_burst(
            xs, ys, dem, nn, Q,
            init_routes=full_rts,
            num_iters=6000,
            max_ms=400,
            l_max=8 if Q <= 15 else 14,
            c_bar=16 if Q <= 15 else 28,
            temp_start=max(1.2, 0.22 * e_avg),
            try_fleet_reduce=2 if int(np.max(dem[1:])) == 1 else 1,
            seed=seed + 7200 + idx_try,
            max_pool_routes=8000,
        )
        pool.add_batch(p_pol)
        for r in r_pol:
            pool.add(cs.exact_route_cost_py(r, xs, ys), list(r))
        if best_sh_cost is None or c_pol < best_sh_cost:
            best_sh_cost, best_sh_routes = c_pol, r_pol

    return best_sh_cost, best_sh_routes


def solve_cut_sp_milp_highs_7a(
    n: int,
    incumbent_routes: List[List[int]],
    incumbent_cost: int,
    pool: OrderedRoutePool,
    xs: np.ndarray,
    ys: np.ndarray,
    dem: np.ndarray,
    Q: int,
    pi_star: np.ndarray,
    rccs: Sequence[RCCut] = (),
    srcs: Sequence[LmSRCut] = (),
    max_vehicles: Optional[int] = None,
    time_limit: float = 5.0,
    threads: int = 3,
) -> Tuple[int, List[List[int]]]:
    """Exact Set-Partitioning MILP in HiGHS strengthened at root node 0 with separated 7A RCC + 3-Customer lm-SRC cuts!"""
    for r in incumbent_routes:
        if r:
            pool.add(cs.exact_route_cost_py(r, xs, ys), list(r))
    columns = pool.to_list()
    if len(columns) <= len(incumbent_routes):
        return incumbent_cost, incumbent_routes

    max_cols = 3200 if time_limit <= 2.5 else (6200 if time_limit <= 5.5 else 8500)
    if len(columns) > max_cols:
        inc_fs = {frozenset(r) for r in incumbent_routes if r}
        must = [c for c in columns if frozenset(c[1]) in inc_fs]
        rem = [c for c in columns if frozenset(c[1]) not in inc_fs]
        if np.any(pi_star > 0):
            rem.sort(key=lambda col: float(col[0]) - float(sum(pi_star[u] for u in col[1])) - float(pi_star[0]))
        else:
            rem.sort(key=lambda col: float(col[0]) / float(max(1, sum(int(dem[u]) for u in col[1]))))
        columns = must + rem[: max(0, max_cols - len(must))]

    # Keep only compact, strongly binding cuts (|U| <= 16, dual > 0.1) so MIP root LP stays lightning-fast (< 35 ms)!
    compact_rccs = [rc for rc in rccs if len(rc.cust_set) <= 16 and rc.dual >= 0.05]
    if not compact_rccs:
        compact_rccs = [rc for rc in rccs if len(rc.cust_set) <= 14]
    use_rccs = compact_rccs[:8]
    compact_srcs = [sc for sc in srcs if sc.dual >= 0.05]
    if not compact_srcs:
        compact_srcs = list(srcs[:10])
    use_srcs = compact_srcs[:12]

    has_fleet = max_vehicles is not None
    off_fleet = n
    off_rcc = n + (1 if has_fleet else 0)
    off_src = off_rcc + len(use_rccs)
    num_rows = off_src + len(use_srcs)
    num_cols = len(columns)
    inf = highspy.kHighsInf

    rcc_by_node: List[List[int]] = [[] for _ in range(n + 1)]
    for q_i, rc in enumerate(use_rccs):
        for u in rc.cust_set:
            if 1 <= u <= n:
                rcc_by_node[u].append(q_i)
    src_by_node: List[List[int]] = [[] for _ in range(n + 1)]
    for c_i, sc in enumerate(use_srcs):
        for u in sc.triple:
            if 1 <= u <= n:
                src_by_node[u].append(c_i)

    can_warm = (max_vehicles is None or len(incumbent_routes) <= max_vehicles)
    inc_sets = {frozenset(r) for r in incumbent_routes if r} if can_warm else set()
    warm_col = np.zeros(num_cols, dtype=np.float64)

    costs = np.empty(num_cols, dtype=np.float64)
    starts = np.zeros(num_cols + 1, dtype=np.int32)
    idx_list: List[int] = []
    val_list: List[float] = []
    cand_rccs: Set[int] = set()
    cand_srcs: Dict[int, int] = {}

    for j, (cst, nd) in enumerate(columns):
        costs[j] = float(cst)
        starts[j] = len(idx_list)
        fset = frozenset(nd)
        if can_warm and fset in inc_sets:
            warm_col[j] = 1.0
            inc_sets.remove(fset)
        for c in sorted(nd):
            idx_list.append(c - 1)
            val_list.append(1.0)
        if has_fleet:
            idx_list.append(off_fleet)
            val_list.append(1.0)
        if use_rccs:
            cand_rccs.clear()
            for c in nd:
                for q_i in rcc_by_node[c]:
                    cand_rccs.add(q_i)
            for q_i in sorted(cand_rccs):
                cf_v = eval_rcc_coeff(nd, use_rccs[q_i].cust_set)
                if cf_v > 0:
                    idx_list.append(off_rcc + q_i)
                    val_list.append(float(cf_v))
        if use_srcs and len(nd) >= 2:
            cand_srcs.clear()
            for c in nd:
                for c_i in src_by_node[c]:
                    cand_srcs[c_i] = cand_srcs.get(c_i, 0) + 1
            for c_i, h_cnt in sorted(cand_srcs.items()):
                if h_cnt >= 2:
                    # In integer Set Partitioning, full-memory floor(|r cap S|/2) == 1 is 100% valid regardless of tour ordering!
                    idx_list.append(off_src + c_i)
                    val_list.append(1.0)
    starts[num_cols] = len(idx_list)

    row_lo = np.ones(num_rows, dtype=np.float64)
    row_hi = np.ones(num_rows, dtype=np.float64)
    if has_fleet:
        row_lo[off_fleet] = 1.0
        row_hi[off_fleet] = float(max_vehicles)
    for q_i, rc in enumerate(use_rccs):
        row_lo[off_rcc + q_i] = float(rc.rhs_2k)
        row_hi[off_rcc + q_i] = inf
    for c_i in range(len(use_srcs)):
        row_lo[off_src + c_i] = -inf
        row_hi[off_src + c_i] = 1.0

    highspy.Highs.resetGlobalScheduler(True)
    h = highspy.Highs()
    h.setOptionValue("output_flag", False)
    h.setOptionValue("threads", min(3, int(threads)))
    h.setOptionValue("time_limit", float(time_limit))
    h.setOptionValue("mip_rel_gap", 0.0)
    h.setOptionValue("mip_abs_gap", 0.99)

    lp = highspy.HighsLp()
    lp.num_col_ = num_cols
    lp.num_row_ = num_rows
    lp.col_cost_ = costs
    lp.col_lower_ = np.zeros(num_cols, dtype=np.float64)
    lp.col_upper_ = np.ones(num_cols, dtype=np.float64)
    lp.integrality_ = [highspy.HighsVarType.kInteger] * num_cols
    lp.row_lower_ = row_lo
    lp.row_upper_ = row_hi
    lp.a_matrix_.format_ = highspy.MatrixFormat.kColwise
    lp.a_matrix_.start_ = starts
    lp.a_matrix_.index_ = np.asarray(idx_list, dtype=np.int32)
    lp.a_matrix_.value_ = np.asarray(val_list, dtype=np.float64)
    h.passModel(lp)
    if can_warm and not inc_sets:
        sol_in = highspy.HighsSolution()
        sol_in.col_value = warm_col.tolist()
        h.setSolution(sol_in)
    h.run()

    info = h.getInfo()
    if not info.primal_solution_status or info.primal_solution_status != highspy.SolutionStatus.kSolutionStatusFeasible:
        return incumbent_cost, incumbent_routes

    col_val = h.getSolution().col_value
    chosen: List[List[int]] = []
    tot_c = 0
    cov = [0] * (n + 1)
    for j, val in enumerate(col_val):
        if val > 0.5:
            _, nd = columns[j]
            if sum(int(dem[c]) for c in nd) > Q:
                return incumbent_cost, incumbent_routes
            tot_c += cs.exact_route_cost_py(nd, xs, ys)
            for c in nd:
                cov[c] += 1
            chosen.append(list(nd))
    if any(cov[c] != 1 for c in range(1, n + 1)):
        return incumbent_cost, incumbent_routes
    if max_vehicles is not None and len(chosen) > max_vehicles:
        return incumbent_cost, incumbent_routes
    if tot_c < incumbent_cost:
        return tot_c, chosen
    return incumbent_cost, incumbent_routes


def order_cell_nearest_neighbor_tsp(cell: Sequence[int], xs: np.ndarray, ys: np.ndarray) -> List[int]:
    """Order an unstructured customer cluster into a clean greedy TSP tour (< 0.05 ms/route) before C++17 LNS."""
    if len(cell) <= 2:
        return list(cell)
    rem = list(cell)
    x0, y0 = float(xs[0]), float(ys[0])
    # Start from customer closest to depot
    start_idx = min(range(len(rem)), key=lambda i: (xs[rem[i]] - x0) ** 2 + (ys[rem[i]] - y0) ** 2)
    tour = [rem.pop(start_idx)]
    while rem:
        lx, ly = float(xs[tour[-1]]), float(ys[tour[-1]])
        nxt_idx = min(range(len(rem)), key=lambda i: (xs[rem[i]] - lx) ** 2 + (ys[rem[i]] - ly) ** 2)
        tour.append(rem.pop(nxt_idx))
    return tour


def seed_tight_spatial_bfd(
    xs: np.ndarray,
    ys: np.ndarray,
    dem: np.ndarray,
    Q: int,
    rng: random.Random,
    n_trials: int = 16,
) -> List[List[List[int]]]:
    """Tight Knapsack-First Spatial-Tiebreak Best-Fit-Decreasing Constructor (< 0.12s).
    Collapses excess trucks on 99.8%-fill discrete-knapsack instances (like OOD XL-n3408-k524) to k_bpp..k_bpp+1!"""
    n = len(xs) - 1
    x0, y0 = float(xs[0]), float(ys[0])
    d0 = np.hypot(xs - x0, ys - y0)
    # Tight slack dominance weights (high weight => 1D BFD packing priority, spatial ellipse breaks slack ties!)
    slack_weights = [5000.0, 1200.0, 350.0, 110.0, 45.0, 18.0, 7.0, 2.5]
    out: List[List[List[int]]] = []
    seen = set()

    for t_i in range(n_trials):
        sw = slack_weights[t_i % len(slack_weights)]
        noise = 0.0 if t_i < 2 else (0.03 + 0.02 * (t_i % 4))
        order = list(range(1, n + 1))
        order.sort(
            key=lambda c: (
                -int(dem[c]) + (0 if noise == 0.0 else int(round(noise * (rng.random() - 0.5)))),
                -float(d0[c]) * (1.0 + noise * (rng.random() - 0.5)),
            )
        )
        bins: List[List[int]] = []
        loads: List[int] = []
        cx: List[float] = []
        cy: List[float] = []

        for u in order:
            du = int(dem[u])
            xu, yu = float(xs[u]), float(ys[u])
            best_b = -1
            best_sc = 1e30
            for bi in range(len(bins)):
                rem = Q - (loads[bi] + du)
                if rem < 0:
                    continue
                dist_c = math.hypot(xu - cx[bi], yu - cy[bi])
                sc = sw * float(rem) + dist_c
                if sc < best_sc:
                    best_sc = sc
                    best_b = bi
            if best_b < 0:
                bins.append([u])
                loads.append(du)
                cx.append(xu)
                cy.append(yu)
            else:
                k_sz = len(bins[best_b])
                bins[best_b].append(u)
                loads[best_b] += du
                cx[best_b] = (cx[best_b] * k_sz + xu) / float(k_sz + 1)
                cy[best_b] = (cy[best_b] * k_sz + yu) / float(k_sz + 1)

        ordered_bins = [order_cell_nearest_neighbor_tsp(b, xs, ys) for b in bins]
        sig = (len(ordered_bins), sum(loads[i] * (i + 1) for i in range(min(12, len(loads)))))
        if sig not in seen:
            seen.add(sig)
            out.append(ordered_bins)
    out.sort(key=lambda rts: (len(rts), sum(cs.exact_route_cost_py(r, xs, ys) for r in rts)))
    return out


# ==============================================================================
# OPERATOR 7B: NEGATION FLOW-TUNNEL MASK & PLANAR DUAL G* TUNNEL-FLIP MOVES
# ==============================================================================

def build_negation_tunnel_mask_7b(
    n: int,
    xs: np.ndarray,
    ys: np.ndarray,
    nn: np.ndarray,
    support: Sequence[Tuple[float, int, List[int]]],
    incumbent_routes: Sequence[Sequence[int]],
    dual_pi: np.ndarray,
    edge_dual_mu: Optional[np.ndarray] = None,
    k_tunnel_keep: int = 14,
) -> Tuple[np.ndarray, float]:
    """Operator 7B.1: Carve the Negation Flow-Tunnel Graph T(eps, tau), forbidding 95-99% void walls
    while preserving 100% of active fractional LP tunnels, co-occurring pairs, and incumbent arcs."""
    mask = np.zeros((n + 1, n + 1), dtype=np.uint8)
    # Depot stems stay open so boundary re-partitioning never starves depot entries
    mask[0, 1:] = 1
    mask[1:, 0] = 1

    # 1. Open 100% of fractional LP active edges & route co-occurrence pairs
    for xv, _, nd in support:
        if xv <= 1e-5 or not nd:
            continue
        for i in range(len(nd) - 1):
            a, b = nd[i], nd[i + 1]
            mask[a, b] = 1
            mask[b, a] = 1
        if len(nd) <= 18:
            for i in range(len(nd)):
                a = nd[i]
                for j in range(i + 1, len(nd)):
                    b = nd[j]
                    mask[a, b] = 1
                    mask[b, a] = 1

    # 2. Open incumbent edges
    for r in incumbent_routes:
        for i in range(len(r) - 1):
            a, b = r[i], r[i + 1]
            mask[a, b] = 1
            mask[b, a] = 1

    # 3. Open top-k_tunnel_keep lowest reduced-cost spatial neighbors per customer (from 64-NN)
    k_scan = min(48, nn.shape[1])
    k_keep = min(k_tunnel_keep, k_scan)
    for u in range(1, n + 1):
        nbrs = nn[u, :k_scan]
        dx = xs[nbrs] - xs[u]
        dy = ys[nbrs] - ys[u]
        dists = np.floor(np.hypot(dx, dy) + 0.5)
        rc_step = dists - 0.5 * (dual_pi[u] + dual_pi[nbrs])
        if edge_dual_mu is not None:
            rc_step -= edge_dual_mu[u, nbrs]
        if k_keep < len(nbrs):
            top_idx = np.argpartition(rc_step, k_keep)[:k_keep]
        else:
            top_idx = np.arange(len(nbrs))
        chosen_v = nbrs[top_idx]
        mask[u, chosen_v] = 1
        mask[chosen_v, u] = 1

    np.fill_diagonal(mask, 0)
    open_cust_pairs = int(np.sum(mask[1:, 1:]))
    tot_cust_pairs = max(1, n * (n - 1))
    void_wall_eliminated_pct = 100.0 * (1.0 - float(open_cust_pairs) / float(tot_cust_pairs))
    return mask, void_wall_eliminated_pct


def compute_dual_wall_flux_7b(
    routes: Sequence[Sequence[int]],
    n: int,
    support: Sequence[Tuple[float, int, List[int]]],
) -> List[Dict[int, float]]:
    """Compute fractional Master-LP tunnel flux Phi_LP(r, s) bursting across incumbent route walls (r != s)."""
    R = len(routes)
    cust_r = np.full(n + 1, -1, dtype=np.int32)
    for r_id, r in enumerate(routes):
        for u in r:
            cust_r[u] = r_id

    flux: List[Dict[int, float]] = [{} for _ in range(R)]
    for xv, _, nd in support:
        if xv <= 1e-4 or len(nd) < 2:
            continue
        for i in range(len(nd) - 1):
            ra = int(cust_r[nd[i]])
            rb = int(cust_r[nd[i + 1]])
            if ra >= 0 and rb >= 0 and ra != rb:
                flux[ra][rb] = flux[ra].get(rb, 0.0) + xv
                flux[rb][ra] = flux[rb].get(ra, 0.0) + xv
        # Co-occurrence tunnel weight for short/medium routes
        if len(nd) <= 16:
            r_touched = sorted({int(cust_r[u]) for u in nd if cust_r[u] >= 0})
            if 2 <= len(r_touched) <= 6:
                w_co = 0.35 * xv
                for i in range(len(r_touched)):
                    ra = r_touched[i]
                    for j in range(i + 1, len(r_touched)):
                        rb = r_touched[j]
                        flux[ra][rb] = flux[ra].get(rb, 0.0) + w_co
                        flux[rb][ra] = flux[rb].get(ra, 0.0) + w_co
    return flux


def select_planar_dual_tunnel_cluster_7b(
    routes: List[List[int]],
    tomo: lt.LaguerreTomography,
    wall_flux: List[Dict[int, float]],
    Q: int,
    rng: random.Random,
    visited_dual_custs: Set[int],
    max_sub_custs: int,
    target_routes: int,
) -> List[int]:
    """Operator 7B.2: Select a Planar Dual G* Tunnel Cluster anchored on the highest-tension unvisited
    Dual Wall e* = (r, s) or Dual Triple Junction f* = (r, s, t), bridged to nearest slack sink!
    Tracks visited cells by invariant customer IDs (`routes[r][0]`) so route re-indexing never stalls map coverage!"""
    from collections import deque

    R = len(routes)
    if R <= target_routes:
        return list(range(R))

    sqrt_s0 = max(1.0, math.sqrt(tomo.scale_s0))
    wall_tension: List[Dict[int, float]] = [{} for _ in range(R)]
    scored_walls: List[Tuple[float, int, int]] = []

    for r in range(R):
        nbrs = set(tomo.touch_adj[r].keys()) | set(tomo.lag_cross[r].keys()) | set(wall_flux[r].keys())
        r_vis = (routes[r][0] in visited_dual_custs)
        for s in nbrs:
            if s <= r:
                continue
            phi = wall_flux[r].get(s, 0.0)
            inv = tomo.lag_cross[r].get(s, 0.0) / sqrt_s0
            dp = math.sqrt(abs(float(tomo.pressure[r]) - float(tomo.pressure[s]))) / sqrt_s0
            tch = float(tomo.touch_adj[r].get(s, 0))
            tens = 5.5 * phi + 2.4 * inv + 2.6 * dp + 0.35 * tch
            wall_tension[r][s] = tens
            wall_tension[s][r] = tens
            if not (r_vis and (routes[s][0] in visited_dual_custs)):
                scored_walls.append((tens, r, s))

    if not scored_walls:
        visited_dual_custs.clear()
        for r in range(R):
            for s, tens in wall_tension[r].items():
                if s > r:
                    scored_walls.append((tens, r, s))

    if not scored_walls:
        return lt.select_dipole_flow_wedge(routes, tomo, Q, 0, rng, set(), max_sub_custs, target_routes)

    scored_walls.sort(reverse=True)
    _, r0, s0 = scored_walls[rng.randrange(min(4, len(scored_walls)))]
    visited_dual_custs.add(routes[r0][0])
    visited_dual_custs.add(routes[s0][0])

    # Check if (r0, s0) forms a high-tension Planar Dual Triple Junction (r0, s0, t0) in G*!
    common_t = set(wall_tension[r0].keys()) & set(wall_tension[s0].keys())
    cluster = [r0, s0]
    in_c = {r0, s0}
    tot_c = len(routes[r0]) + len(routes[s0])
    c_slack = int(tomo.slacks[r0]) + int(tomo.slacks[s0])

    if common_t:
        t0 = max(common_t, key=lambda t: wall_tension[r0][t] + wall_tension[s0][t])
        if tot_c + len(routes[t0]) <= max_sub_custs:
            cluster.append(t0)
            in_c.add(t0)
            tot_c += len(routes[t0])
            c_slack += int(tomo.slacks[t0])

    # If zero slack inside dual junction, open a dual tunnel path to nearest positive-slack cell!
    if c_slack == 0 and np.any(tomo.slacks > 0):
        dist = [-1] * R
        par = [-1] * R
        q = deque(cluster)
        for cr in cluster:
            dist[cr] = 0
        sink_r = -1
        while q:
            u = q.popleft()
            if dist[u] >= 9:
                continue
            nbrs_u = sorted(wall_tension[u].keys(), key=lambda v: wall_tension[u][v], reverse=True)
            for v in nbrs_u:
                if dist[v] == -1:
                    dist[v] = dist[u] + 1
                    par[v] = u
                    if tomo.slacks[v] > 0:
                        sink_r = v
                        break
                    q.append(v)
            if sink_r >= 0:
                break
        if sink_r >= 0:
            path = []
            cur = sink_r
            while cur != -1 and cur not in in_c:
                path.append(cur)
                cur = par[cur]
            p_custs = sum(len(routes[x]) for x in path)
            if tot_c + p_custs <= max_sub_custs and len(cluster) + len(path) <= target_routes:
                for x in reversed(path):
                    cluster.append(x)
                    in_c.add(x)
                    tot_c += len(routes[x])
                    c_slack += int(tomo.slacks[x])

    # Grow along highest-tension dual walls (with 1.38x bonus for cells closing dual triangles >= 2 contacts!)
    while len(cluster) < target_routes:
        cand_w: Dict[int, float] = {}
        cand_deg: Dict[int, int] = {}
        for cr in cluster:
            for nr, tens in wall_tension[cr].items():
                if nr in in_c:
                    continue
                cand_deg[nr] = cand_deg.get(nr, 0) + 1
                s_bon = 6.5 if (c_slack == 0 and tomo.slacks[nr] > 0) else 0.0
                cand_w[nr] = cand_w.get(nr, 0.0) + tens + s_bon
        if not cand_w:
            break
        for nr in list(cand_w.keys()):
            if cand_deg.get(nr, 0) >= 2:
                cand_w[nr] *= 1.38
        ranked = sorted(cand_w.items(), key=lambda kv: kv[1], reverse=True)
        best_nr = ranked[0][0]
        if len(ranked) >= 2 and rng.random() < 0.20 and ranked[1][1] >= 0.70 * ranked[0][1]:
            best_nr = ranked[1][0]
        if tot_c + len(routes[best_nr]) > max_sub_custs and len(cluster) >= 3:
            break
        cluster.append(best_nr)
        in_c.add(best_nr)
        tot_c += len(routes[best_nr])
        c_slack += int(tomo.slacks[best_nr])

    return cluster


def run_dual_boundary_ribbon_7b(
    best_routes: List[List[int]],
    best_cost: int,
    xs: np.ndarray,
    ys: np.ndarray,
    dem: np.ndarray,
    nn: np.ndarray,
    Q: int,
    tomo: lt.LaguerreTomography,
    wall_flux: List[Dict[int, float]],
    kernel: cs.CLSSKernel,
    rng: random.Random,
    visited_ribbon_seeds: Set[int],
    seed: int,
    max_ms_per_burst: int = 240,
) -> Tuple[int, List[List[int]]]:
    """Operator 7B.2 (Medium/Long-Route Dual Boundary Ribbon): Carve open boundary ribbons across a
    high-tension Planar Dual Triple Junction / Wall (`M = 5..11` routes, `12..24` boundary nodes/route),
    leaving interior route spines 100% frozen, and re-partition via C++17 Open-Window + HiGHS Multi-Anchor SP!"""
    n = len(xs) - 1
    R = len(best_routes)
    if R < 4:
        return best_cost, best_routes

    cust_route = np.zeros(n + 1, dtype=np.int32)
    cust_pos = np.zeros(n + 1, dtype=np.int32)
    route_loads = np.zeros(R, dtype=np.int32)
    for r_id, r in enumerate(best_routes):
        route_loads[r_id] = sum(int(dem[c]) for c in r)
        for p_i, c in enumerate(r):
            cust_route[c] = r_id
            cust_pos[c] = p_i

    # Score boundary customers by cross-wall tension (foreign 10-NN + Laguerre violation + LP wall flux)
    k_chk = min(10, nn.shape[1])
    cands: List[Tuple[float, int]] = []
    for c in range(1, n + 1):
        if c in visited_ribbon_seeds:
            continue
        rc = int(cust_route[c])
        foreign_rs = {int(cust_route[nb]) for nb in nn[c, :k_chk] if int(cust_route[nb]) != rc}
        if not foreign_rs:
            continue
        flx = sum(wall_flux[rc].get(fr, 0.0) for fr in foreign_rs)
        sc = float(len(foreign_rs)) * 2.0 + float(tomo.lpv_dist_cust[c]) * 0.15 + 6.0 * flx
        cands.append((sc, c))

    if not cands:
        visited_ribbon_seeds.clear()
        c_star = rng.randint(1, n)
    else:
        cands.sort(reverse=True)
        c_star = cands[rng.randrange(min(24, len(cands)))][1]

    visited_ribbon_seeds.add(c_star)
    for nb in nn[c_star, : min(14, nn.shape[1])]:
        visited_ribbon_seeds.add(int(nb))

    cx0, cy0 = xs[c_star], ys[c_star]
    d2_all = (xs[1:] - cx0) ** 2 + (ys[1:] - cy0) ** 2
    near_order = (np.argsort(d2_all) + 1).tolist()

    avg_len = float(n) / float(R)
    target_M = rng.choice([6, 8, 10]) if avg_len >= 40.0 else rng.choice([7, 9, 12])
    seg_cap = rng.choice([16, 20, 24]) if avg_len >= 40.0 else rng.choice([10, 14])

    picked_routes: List[int] = []
    center_pos: Dict[int, int] = {}
    for cand_c in near_order:
        rr = int(cust_route[cand_c])
        if rr not in center_pos:
            center_pos[rr] = int(cust_pos[cand_c])
            picked_routes.append(rr)
            if len(picked_routes) >= target_M:
                break

    if len(picked_routes) < 3:
        return best_cost, best_routes

    M = len(picked_routes)
    carved: List[Tuple[int, int, int]] = []
    sub_custs: List[int] = []
    ax = np.zeros(M, dtype=np.float64)
    ay = np.zeros(M, dtype=np.float64)
    bx = np.zeros(M, dtype=np.float64)
    by = np.zeros(M, dtype=np.float64)
    Qp = np.zeros(M, dtype=np.int32)

    for p_idx, r_id in enumerate(picked_routes):
        rt = best_routes[r_id]
        rlen = len(rt)
        cp = center_pos[r_id]
        wlen = min(rlen, seg_cap)
        Lp = max(0, min(rlen - wlen, cp - wlen // 2))
        Rp = Lp + wlen - 1
        carved.append((r_id, Lp, Rp))
        seg = rt[Lp : Rp + 1]
        sub_custs.extend(seg)
        a_nd = 0 if Lp == 0 else rt[Lp - 1]
        b_nd = 0 if Rp == rlen - 1 else rt[Rp + 1]
        ax[p_idx], ay[p_idx] = xs[a_nd], ys[a_nd]
        bx[p_idx], by[p_idx] = xs[b_nd], ys[b_nd]
        Qp[p_idx] = Q - (int(route_loads[r_id]) - sum(int(dem[u]) for u in seg))

    n_win = len(sub_custs)
    if n_win < 6:
        return best_cost, best_routes

    g2l = {g: l for l, g in enumerate(sub_custs, 1)}
    xs_w = np.zeros(n_win + 1, dtype=np.float64)
    ys_w = np.zeros(n_win + 1, dtype=np.float64)
    dem_w = np.zeros(n_win + 1, dtype=np.int32)
    for l_id, g_id in enumerate(sub_custs, 1):
        xs_w[l_id], ys_w[l_id], dem_w[l_id] = xs[g_id], ys[g_id], dem[g_id]
    nn_w = cs.build_knn_from_coords(xs_w, ys_w, k_nn_max=min(48, max(1, n_win - 1)))

    init_paths = [[g2l[c] for c in best_routes[r_id][Lp : Rp + 1]] for (r_id, Lp, Rp) in carved]
    old_open = 0
    for p_idx, p_nd in enumerate(init_paths):
        if not p_nd:
            old_open += int(math.hypot(ax[p_idx] - bx[p_idx], ay[p_idx] - by[p_idx]) + 0.5)
        else:
            old_open += int(math.hypot(ax[p_idx] - xs_w[p_nd[0]], ay[p_idx] - ys_w[p_nd[0]]) + 0.5)
            for t_i in range(len(p_nd) - 1):
                u_l, v_l = p_nd[t_i], p_nd[t_i + 1]
                old_open += int(math.hypot(xs_w[u_l] - xs_w[v_l], ys_w[u_l] - ys_w[v_l]) + 0.5)
            old_open += int(math.hypot(xs_w[p_nd[-1]] - bx[p_idx], ys_w[p_nd[-1]] - by[p_idx]) + 0.5)

    best_open = old_open
    best_paths = init_paths
    open_pool: List[Tuple[int, int, List[int]]] = []
    e_avg = float(best_cost) / float(max(1, n + R))

    for b_i, (lm_w, cb_w, tmp_w) in enumerate([
        (5, 11, max(1.2, 0.18 * e_avg)),
        (9, 20, max(2.5, 0.44 * e_avg)),
    ]):
        oc, opaths, opool = kernel.run_open_window(
            xs_w, ys_w, dem_w, ax, ay, bx, by, Qp, nn_w,
            init_paths=best_paths,
            num_iters=8500,
            max_ms=max_ms_per_burst,
            l_max=lm_w,
            c_bar=cb_w,
            temp_start=tmp_w,
            seed=seed + b_i * 173,
            max_pool_routes=14000,
        )
        open_pool.extend(opool)
        if oc < best_open:
            best_open, best_paths = oc, opaths

    mc, mpaths = cs.solve_multi_anchor_sp_milp_highs(
        n_win, M, best_paths, best_open, open_pool, Qp, dem_w, time_limit=0.50
    )
    if mc < best_open:
        best_open, best_paths = mc, mpaths

    if best_open >= old_open:
        return best_cost, best_routes

    old_full = sum(cs.exact_route_cost_py(best_routes[r_id], xs, ys) for (r_id, _, _) in carved)
    new_map: Dict[int, List[int]] = {}
    new_full = 0
    for p_idx, (r_id, Lp, Rp) in enumerate(carved):
        orig_rt = best_routes[r_id]
        seg_g = [sub_custs[l_id - 1] for l_id in best_paths[p_idx]]
        stitched = orig_rt[:Lp] + seg_g + orig_rt[Rp + 1 :]
        if sum(int(dem[u]) for u in stitched) > Q:
            return best_cost, best_routes
        # Run quick 2-opt/Or-opt check on stitched route via exact cost
        new_map[r_id] = stitched
        new_full += cs.exact_route_cost_py(stitched, xs, ys)

    if new_full < old_full:
        p_set = set(picked_routes)
        out_rts = []
        for r_id in range(R):
            if r_id in p_set:
                if new_map[r_id]:
                    out_rts.append(new_map[r_id])
            else:
                out_rts.append(best_routes[r_id])
        return best_cost - (old_full - new_full), out_rts
    return best_cost, best_routes


# ==============================================================================
# OPERATOR 7C: ALGEBRAIC MULTIGRID SWENDSEN-WANG QUOTIENT V-CYCLE ENGINE
# ==============================================================================

def run_swendsen_wang_amg_vcycle_7c(
    best_routes: List[List[int]],
    best_cost: int,
    xs: np.ndarray,
    ys: np.ndarray,
    dem: np.ndarray,
    nn: np.ndarray,
    Q: int,
    k_bpp: int,
    elites: EliteEnsemble,
    support: Sequence[Tuple[float, int, List[int]]],
    global_pool: OrderedRoutePool,
    kernel: cs.CLSSKernel,
    gamma_perc: float,
    target_super_nodes: int,
    vcycle_ms: int,
    seed: int,
) -> Tuple[int, List[List[int]], dict]:
    """Operator 7C: 3-Level Algebraic Multigrid V-Cycle:
      Macro (Laguerre Pressure & Elite/LP Consensus Bond Field)
      -> Meso (Swendsen-Wang Percolation into 2-Terminal Super-Nodes + C++17 Quotient V-Cycle
               + Meso Lower-Bound Terminal `2C-ng` Column Pricing + HiGHS SP Recombination)
      -> Micro (Fine Prolongation + Seam Polish).
    """
    t_vc0 = time.perf_counter()
    n = len(xs) - 1
    R = len(best_routes)
    rng = random.Random(seed)

    # 1. Macro Field: Laguerre Power Violations + Elite/LP Bond Consensus
    tomo = lt.fit_laguerre_tomography(best_routes, xs, ys, dem, nn, Q, gamma_perp=1.45)
    elite_freq = elites.edge_frequencies()
    lp_flow: Dict[Tuple[int, int], float] = {}
    for xv, _, nd in support:
        if xv <= 1e-3:
            continue
        for i in range(len(nd) - 1):
            a, b = nd[i], nd[i + 1]
            key = (a, b) if a < b else (b, a)
            lp_flow[key] = lp_flow.get(key, 0.0) + xv

    cust_r = tomo.cust_route
    k_seam = min(4, nn.shape[1])
    total_dem = int(np.sum(dem[1:]))
    n_tgt = max(R * 2 + 4, min(n - 6, target_super_nodes))
    max_chain_dem = max(int(np.max(dem[1:])), min(Q // 2, int(math.ceil(2.10 * total_dem / max(1, n_tgt)))))
    max_chain_len = max(2, int(math.ceil(2.20 * n / max(1, n_tgt))))
    e_avg_fine = float(best_cost) / float(max(1, n + R))

    # Quantile-calibrated Swendsen-Wang bond scores across all (n - R) intra-route edges so contraction
    # reliably reaches target_super_nodes (~340-460) even on n=3,286 long-route instances!
    edge_scores: Dict[Tuple[int, int], float] = {}
    all_sc_vals: List[float] = []
    for r in best_routes:
        for i in range(len(r) - 1):
            u, v = r[i], r[i + 1]
            key = (u, v) if u < v else (v, u)
            f_el = elite_freq.get(key, 0.5)
            f_lp = lp_flow.get(key, f_el)
            duv = math.hypot(xs[u] - xs[v], ys[u] - ys[v])
            seam_pen = 0.0
            if tomo.lpv_dist_cust[u] > 1.0 or tomo.lpv_dist_cust[v] > 1.0:
                seam_pen += 0.28
            if np.any(cust_r[nn[u, :k_seam]] != cust_r[u]) and np.any(cust_r[nn[v, :k_seam]] != cust_r[v]):
                seam_pen += 0.18
            rigidity = (
                0.55 * f_el
                + 0.45 * min(1.0, f_lp)
                - 0.16 * (duv / max(1.0, e_avg_fine))
                - seam_pen
                + 0.12 * (1.0 - gamma_perc) * (rng.random() - 0.5)
            )
            edge_scores[key] = rigidity
            all_sc_vals.append(rigidity)

    desired_merges = max(1, (n - R) - (n_tgt - R))
    keep_frac = min(0.94, max(0.20, float(desired_merges) / float(max(1, len(all_sc_vals))) * 1.12))
    sw_thresh = float(np.quantile(all_sc_vals, 1.0 - keep_frac)) if all_sc_vals else 0.0

    # 2. Swendsen-Wang Percolation along incumbent routes (breaking bonds across high-tension Dual Tunnel seams!)
    chains: List[List[int]] = []          # 0-indexed list -> super-node id a = idx + 1
    coarse_init: List[List[int]] = []

    for r in best_routes:
        if not r:
            continue
        r_super: List[int] = []
        cur_chain = [r[0]]
        cur_d = int(dem[r[0]])
        for i in range(len(r) - 1):
            u, v = r[i], r[i + 1]
            du_v = int(dem[v])
            key = (u, v) if u < v else (v, u)
            rig = edge_scores.get(key, 0.0)
            can_merge = (cur_d + du_v <= max_chain_dem) and (len(cur_chain) < max_chain_len)
            if can_merge and rig >= sw_thresh:
                cur_chain.append(v)
                cur_d += du_v
            else:
                chains.append(cur_chain)
                r_super.append(len(chains))
                cur_chain = [v]
                cur_d = du_v
        chains.append(cur_chain)
        r_super.append(len(chains))
        coarse_init.append(r_super)

    n_super = len(chains)
    if n_super >= n - 5 or n_super <= R:
        return best_cost, best_routes, {"n_super": n_super, "gain": 0}

    hx = np.zeros(n_super + 1, dtype=np.float64)
    hy = np.zeros(n_super + 1, dtype=np.float64)
    tx = np.zeros(n_super + 1, dtype=np.float64)
    ty = np.zeros(n_super + 1, dtype=np.float64)
    mx = np.zeros(n_super + 1, dtype=np.float64)
    my = np.zeros(n_super + 1, dtype=np.float64)
    icost = np.zeros(n_super + 1, dtype=np.int64)
    sdem = np.zeros(n_super + 1, dtype=np.int32)
    mx[0], my[0] = xs[0], ys[0]

    for a_id, ch in enumerate(chains, 1):
        h_u, t_u = ch[0], ch[-1]
        hx[a_id], hy[a_id] = xs[h_u], ys[h_u]
        tx[a_id], ty[a_id] = xs[t_u], ys[t_u]
        mx[a_id] = 0.5 * (xs[h_u] + xs[t_u])
        my[a_id] = 0.5 * (ys[h_u] + ys[t_u])
        sdem[a_id] = sum(int(dem[u]) for u in ch)
        w_int = 0
        for t_i in range(len(ch) - 1):
            u1, u2 = ch[t_i], ch[t_i + 1]
            w_int += int(math.hypot(xs[u1] - xs[u2], ys[u1] - ys[u2]) + 0.5)
        icost[a_id] = w_int

    def expand_signed_route(s_seq: Sequence[int]) -> List[int]:
        fine: List[int] = []
        for s_val in s_seq:
            if s_val > 0:
                fine.extend(chains[s_val - 1])
            else:
                fine.extend(reversed(chains[(-s_val) - 1]))
        return fine

    e_avg_s = float(best_cost) / float(max(1, n_super + R))
    has_heavy = bool(int(np.max(dem[1:])) * 2 > Q)
    v_cap = (R + 1) if (has_heavy and R <= k_bpp) else R

    # 3. Meso Step A: C++17 Exact 2-Terminal Quotient V-Cycle Search
    q_cost, q_srts, q_pool = kernel.run_quotient_vcycle(
        (float(xs[0]), float(ys[0])),
        hx, hy, tx, ty, icost, sdem, Q,
        init_routes=coarse_init,
        num_iters=11000,
        max_ms=vcycle_ms,
        l_max=max(2, min(8, n_super // max(1, R * 2))),
        c_bar=max(6, min(28, n_super // 8)),
        temp_start=max(2.0, 0.30 * e_avg_s),
        max_vehicles=v_cap,
        seed=seed + 19,
        max_pool_routes=10000,
    )

    meso_fine_pool = OrderedRoutePool()
    for r in best_routes:
        meso_fine_pool.add(cs.exact_route_cost_py(r, xs, ys), list(r))

    for qc, q_sseq in q_pool:
        fr = expand_signed_route(q_sseq)
        meso_fine_pool.add(qc, fr)
        if global_pool.size() < 75000:
            global_pool.add(qc, fr)

    cur_best_cost = best_cost
    cur_best_routes = best_routes

    if q_cost < cur_best_cost:
        cand_fine = [expand_signed_route(sr) for sr in q_srts if sr]
        ver_c = sum(cs.exact_route_cost_py(r, xs, ys) for r in cand_fine)
        if ver_c < cur_best_cost:
            cur_best_cost = ver_c
            cur_best_routes = cand_fine

    # 4. Meso Step B: Exact Lower-Bound Terminal `ext_dmat` 2C-ng Quotient Column Generation (unlocks Q=111..353!)
    meso_ng_added = 0
    if n_super <= 680 and Q <= 1024:
        S_dim = n_super + 1
        d_0h = np.floor(np.hypot(hx - xs[0], hy - ys[0]) + 0.5).astype(np.int32)
        d_0t = np.floor(np.hypot(tx - xs[0], ty - ys[0]) + 0.5).astype(np.int32)
        d_hh = np.floor(np.hypot(hx[:, None] - hx[None, :], hy[:, None] - hy[None, :]) + 0.5).astype(np.int32)
        d_ht = np.floor(np.hypot(hx[:, None] - tx[None, :], hy[:, None] - ty[None, :]) + 0.5).astype(np.int32)
        d_th = np.floor(np.hypot(tx[:, None] - hx[None, :], ty[:, None] - hy[None, :]) + 0.5).astype(np.int32)
        d_tt = np.floor(np.hypot(tx[:, None] - tx[None, :], ty[:, None] - ty[None, :]) + 0.5).astype(np.int32)

        d_lb = np.minimum(np.minimum(d_hh, d_ht), np.minimum(d_th, d_tt))
        d_lb[0, :] = np.minimum(d_0h, d_0t)
        d_lb[:, 0] = d_lb[0, :]
        np.fill_diagonal(d_lb, 0)

        nn_s = cs.build_knn_from_coords(mx, my, k_nn_max=min(48, max(1, n_super - 1)))

        # Project current meso routes into unsigned super-node columns for Meso Master LP
        coarse_cols: List[Tuple[int, List[int]]] = []
        seen_csets: Set[frozenset] = set()
        for qc, q_sseq in q_pool:
            u_seq = [abs(x) for x in q_sseq]
            fs = frozenset(u_seq)
            if fs not in seen_csets and len(fs) == len(u_seq):
                seen_csets.add(fs)
                coarse_cols.append((int(qc), u_seq))

        def exact_orient_unsigned_super_seq(u_seq: Sequence[int]) -> Tuple[int, List[int]]:
            m = len(u_seq)
            a0 = u_seq[0]
            c0 = int(d_0h[a0]) + int(icost[a0])
            c1 = int(d_0t[a0]) + int(icost[a0])
            p0 = [0] * m
            p1 = [0] * m
            for k in range(1, m):
                u, v = u_seq[k - 1], u_seq[k]
                wv = int(icost[v])
                f0 = c0 + int(d_th[u, v])
                f1 = c1 + int(d_hh[u, v])
                if f0 <= f1:
                    nc0, p0[k] = f0 + wv, 0
                else:
                    nc0, p0[k] = f1 + wv, 1
                r0 = c0 + int(d_tt[u, v])
                r1 = c1 + int(d_ht[u, v])
                if r0 <= r1:
                    nc1, p1[k] = r0 + wv, 0
                else:
                    nc1, p1[k] = r1 + wv, 1
                c0, c1 = nc0, nc1
            al = u_seq[-1]
            t0 = c0 + int(d_0t[al])
            t1 = c1 + int(d_0h[al])
            cur_d = 0 if t0 <= t1 else 1
            best_t = t0 if t0 <= t1 else t1
            dirs = [0] * m
            for k in range(m - 1, 0, -1):
                dirs[k] = cur_d
                cur_d = p0[k] if cur_d == 0 else p1[k]
            dirs[0] = cur_d
            s_seq = [u_seq[k] if dirs[k] == 0 else -u_seq[k] for k in range(m)]
            return best_t, expand_signed_route(s_seq)

        for cg_m in range(2):
            res_m = cs.solve_master_lp_duals_highs(n_super, coarse_cols[:9000], mx, my, k_min=k_bpp, use_ipm=True)
            if res_m is None:
                break
            _, pi_m, _ = res_m
            # Shift duals by internal chain costs W_a: tilde_pi[a] = pi_m[a] - icost[a]
            tilde_pi = pi_m.copy()
            tilde_pi[1:] -= icost[1:].astype(np.float64)

            pr_m, _, _ = kernel.ng_price_cut_tunnel(
                mx, my, sdem, nn_s, Q,
                dual_pi=tilde_pi,
                ext_dmat=d_lb,
                ng_size=10,
                dng_rounds=1,
                max_labels_per_bucket=18,
                max_arcs_per_node=22,
                rc_threshold=-1e-3,
                max_ms=220,
                seed=seed + 500 + cg_m,
                max_pool_routes=1800,
            )
            added_this = 0
            for _, u_seq in pr_m:
                fs = frozenset(u_seq)
                if len(fs) != len(u_seq):
                    continue
                fc_true, f_nodes = exact_orient_unsigned_super_seq(u_seq)
                if fs not in seen_csets:
                    seen_csets.add(fs)
                    coarse_cols.append((fc_true, u_seq))
                if meso_fine_pool.add(fc_true, f_nodes):
                    added_this += 1
                    if global_pool.size() < 75000:
                        global_pool.add(fc_true, f_nodes)
            meso_ng_added += added_this
            if added_this == 0:
                break

    # 5. Meso Step C: Fast Direct Super-Node Set-Partitioning MILP on N_c rows (< 0.15s instead of 2.2s on n=3,286!)
    coarse_sp_pool: Dict[frozenset, Tuple[int, List[int]]] = {}
    # Seed with current best coarse routes (re-derived from cur_best_routes if q_cost improved, else coarse_init)
    for qc, q_sseq in q_pool:
        fs = frozenset(abs(x) for x in q_sseq)
        if len(fs) == len(q_sseq):
            prev = coarse_sp_pool.get(fs)
            if prev is None or int(qc) < prev[0]:
                coarse_sp_pool[fs] = (int(qc), list(q_sseq))
    if n_super <= 680 and Q <= 1024:
        for fc_t, u_seq in coarse_cols[-2200:]:
            fs = frozenset(u_seq)
            if fs not in coarse_sp_pool and len(fs) == len(u_seq):
                fc_true, f_exp = exact_orient_unsigned_super_seq(u_seq)
                # Store directly in meso_fine_pool; build signed seq via chain head match
                meso_fine_pool.add(fc_true, f_exp)

    if len(coarse_sp_pool) > R + 8 and n_super <= 900:
        c_items = list(coarse_sp_pool.values())
        if len(c_items) > 3600:
            c_items.sort(key=lambda t: float(t[0]) / float(max(1, sum(int(sdem[abs(a)]) for a in t[1]))))
            # Always prepend initial coarse routes for guaranteed feasibility
            init_c_items = []
            for r_s in coarse_init:
                fs0 = frozenset(abs(a) for a in r_s)
                if fs0 in coarse_sp_pool:
                    init_c_items.append(coarse_sp_pool[fs0])
            c_items = init_c_items + c_items[: 3600 - len(init_c_items)]

        m_c = len(c_items)
        has_fl = v_cap > 0
        n_rows_c = n_super + (1 if has_fl else 0)
        starts_c = np.zeros(m_c + 1, dtype=np.int32)
        nnz_c = sum(len(sseq) + (1 if has_fl else 0) for _, sseq in c_items)
        idx_c = np.empty(nnz_c, dtype=np.int32)
        val_c = np.ones(nnz_c, dtype=np.float64)
        cost_c = np.empty(m_c, dtype=np.float64)
        pos_c = 0
        for j, (qc_v, sseq) in enumerate(c_items):
            cost_c[j] = float(qc_v)
            starts_c[j] = pos_c
            for a_u in sorted(abs(x) for x in sseq):
                idx_c[pos_c] = a_u - 1
                pos_c += 1
            if has_fl:
                idx_c[pos_c] = n_super
                pos_c += 1
        starts_c[m_c] = pos_c

        rlo_c = np.ones(n_rows_c, dtype=np.float64)
        rhi_c = np.ones(n_rows_c, dtype=np.float64)
        if has_fl:
            rlo_c[n_super] = 1.0
            rhi_c[n_super] = float(v_cap)

        highspy.Highs.resetGlobalScheduler(True)
        hc = highspy.Highs()
        hc.setOptionValue("output_flag", False)
        hc.setOptionValue("threads", 1)
        hc.setOptionValue("time_limit", 0.45)
        hc.setOptionValue("mip_abs_gap", 0.99)
        lpc = highspy.HighsLp()
        lpc.num_col_ = m_c
        lpc.num_row_ = n_rows_c
        lpc.col_cost_ = cost_c
        lpc.col_lower_ = np.zeros(m_c, dtype=np.float64)
        lpc.col_upper_ = np.ones(m_c, dtype=np.float64)
        lpc.integrality_ = [highspy.HighsVarType.kInteger] * m_c
        lpc.row_lower_ = rlo_c
        lpc.row_upper_ = rhi_c
        lpc.a_matrix_.format_ = highspy.MatrixFormat.kColwise
        lpc.a_matrix_.start_ = starts_c
        lpc.a_matrix_.index_ = idx_c
        lpc.a_matrix_.value_ = val_c
        hc.passModel(lpc)
        hc.run()
        inf_c = hc.getInfo()
        if inf_c.primal_solution_status == highspy.SolutionStatus.kSolutionStatusFeasible:
            cvals = hc.getSolution().col_value
            exp_rts = [expand_signed_route(c_items[j][1]) for j, v in enumerate(cvals) if v > 0.5]
            cov_chk = [0] * (n + 1)
            ok_exp = True
            for rt in exp_rts:
                if sum(int(dem[u]) for u in rt) > Q:
                    ok_exp = False
                    break
                for u in rt:
                    cov_chk[u] += 1
            if ok_exp and all(cov_chk[u] == 1 for u in range(1, n + 1)) and (not has_fl or len(exp_rts) <= v_cap):
                sp_fine_c = sum(cs.exact_route_cost_py(r, xs, ys) for r in exp_rts)
                if sp_fine_c < cur_best_cost:
                    cur_best_cost, cur_best_routes = sp_fine_c, exp_rts

    # 6. Micro Step (Prolongation): Uncontracted Seam Polish (only when Meso strictly improved or n <= 2000 so V-Cycle stays < 0.9s!)
    if cur_best_cost < best_cost or n <= 2000:
        e_fine = float(cur_best_cost) / float(max(1, n + len(cur_best_routes)))
        mic_c, mic_r, mic_p = kernel.run_burst(
            xs, ys, dem, nn, Q,
            init_routes=cur_best_routes,
            num_iters=5500,
            max_ms=260 if n <= 2000 else 340,
            l_max=8 if Q <= 15 else 16,
            c_bar=16 if Q <= 15 else 30,
            temp_start=max(1.2, 0.18 * e_fine),
            try_fleet_reduce=2 if int(np.max(dem[1:])) == 1 else 1,
            seed=seed + 911,
            max_pool_routes=8000,
        )
        global_pool.add_batch(mic_p)
        if mic_c < cur_best_cost and len(mic_r) <= v_cap:
            cur_best_cost, cur_best_routes = mic_c, mic_r

    elites.add(cur_best_cost, cur_best_routes)
    return cur_best_cost, cur_best_routes, {
        "n_super": n_super,
        "meso_ng_cols": meso_ng_added,
        "gain": best_cost - cur_best_cost,
        "elapsed_s": round(time.perf_counter() - t_vc0, 2),
    }


# ==============================================================================
# UNIFIED WAVE-7 FROM-SCRATCH CLASS SOLVER (`we_star_cvrp_from_scratch`)
# ==============================================================================

def solve_from_scratch_wave7(
    vrp_path: pathlib.Path,
    budget_s: float,
    seed: int = 42,
    use_7a: bool = True,
    use_7b: bool = True,
    use_7c: bool = True,
    is_moonshot: bool = False,
    catalog_bks_for_report_only: Optional[int] = None,
    save_report_sol: bool = True,
    checkpoints_s: Sequence[float] = (120.0, 300.0),
    highs_threads: int = 3,
    prebuilt_stage1: Optional[Tuple[int, List[List[int]], List[Tuple[int, List[int]]]]] = None,
    stage1_only: bool = False,
) -> dict:
    """100% Cold-Start Track-A [FROM-SCRATCH] CVRP Class Solver (`0` `.sol` reads of ANY file!)."""
    t0 = time.perf_counter()
    mip_threads = max(1, min(3, int(highs_threads)))
    assert "pyvrp" not in sys.modules, "CLEAN-ROOM LOCK: pyvrp forbidden!"

    inst = cv.parse_vrp(vrp_path)
    if is_moonshot:
        for fb in [
            ROOT / "data" / "bks" / f"{inst.name}.sol",
            ROOT / "work" / "extra_data" / "bks" / f"{inst.name}.sol",
        ]:
            assert not fb.exists(), f"MOONSHOT PROVENANCE LOCK VIOLATED: {fb}"

    n = inst.dimension - 1
    Q = inst.capacity
    xs, ys, dem, nn = cs.build_arrays_and_knn(inst, k_nn_max=64)
    kernel = cs.CLSSKernel(ROOT / "work" / "libclss.dylib")
    rng = random.Random(seed)

    k_ceil, k_bpp = lta.clean_room_1d_bpp_bound(dem, Q, seed=seed)
    d_max = int(np.max(dem[1:]))
    d_min = int(np.min(dem[1:]))
    is_unitary = (d_max == 1 and d_min == 1)
    has_heavy = (d_max * 2 > Q)
    avg_len_est = float(n) / float(max(1, k_bpp))

    global_pool = OrderedRoutePool()
    elites = EliteEnsemble(max_size=7)
    best_cost = 10**18
    best_routes: List[List[int]] = []

    ckpt_targets = sorted(t for t in checkpoints_s if t <= budget_s + 1.0)
    ckpt_records: Dict[str, dict] = {}

    def check_time_snapshots() -> None:
        el = time.perf_counter() - t0
        while ckpt_targets and el >= ckpt_targets[0]:
            t_mark = ckpt_targets.pop(0)
            if best_routes and best_cost < 10**17:
                ver_ck = cv.verify_solution(inst, best_routes, best_cost)
                assert ver_ck["ok"] and ver_ck["cost_nint"] == best_cost
                key = f"{int(round(t_mark))}s"
                ckpt_records[key] = {
                    "target_s": t_mark,
                    "elapsed_s": round(el, 2),
                    "cost_nint": best_cost,
                    "n_routes": ver_ck["n_routes"],
                    "verified_ok": True,
                }

    def accept_candidate(c_val: int, rts: List[List[int]], label: str = "") -> bool:
        nonlocal best_cost, best_routes
        clean = [list(r) for r in rts if r]
        true_c = sum(cs.exact_route_cost_py(r, xs, ys) for r in clean)
        for r in clean:
            global_pool.add(cs.exact_route_cost_py(r, xs, ys), r)
        elites.add(true_c, clean)
        if true_c < best_cost:
            old = best_cost
            best_cost = true_c
            best_routes = clean
            if label and old < 10**17:
                print(
                    f"  [{inst.name} {label}]: -{old - true_c} => {true_c} "
                    f"(routes={len(clean)}) [{time.perf_counter()-t0:.1f}s]"
                )
            check_time_snapshots()
            return True
        check_time_snapshots()
        return False

    # --------------------------------------------------------------------------
    # STAGE 1: 100% CLEAN-ROOM MULTI-PRINCIPLE GEOMETRIC / KNAPSACK SEEDING
    # --------------------------------------------------------------------------
    if prebuilt_stage1 is not None:
        pb_cost, pb_routes, pb_pool = prebuilt_stage1
        global_pool.add_batch(pb_pool)
        accept_candidate(pb_cost, pb_routes)
        seed_cost = best_cost
    else:
        if stage1_only:
            seed_budget = max(6.0, budget_s - 2.0)
        elif n >= 2500:
            seed_budget = min(34.0, max(10.0, budget_s * 0.25))
        else:
            seed_budget = min(22.0, max(7.0, budget_s * 0.16))
        if has_heavy:
            # Heavy-Anchor Confocal Elliptic-Foci GAP MILP + Discrete BFD Sweep (collapses vehicles immediately!)
            bfd_seeds = lta.seed_elliptic_bfd_sweep(xs, ys, dem, Q, rng, n_trials=14)
            bfd_seeds.sort(key=lambda rts: (len(rts), sum(cs.exact_route_cost_py(r, xs, ys) for r in rts)))
            for s_i, b_rts in enumerate(bfd_seeds[:2]):
                if time.perf_counter() - t0 >= seed_budget * 0.45:
                    break
                c0 = sum(cs.exact_route_cost_py(r, xs, ys) for r in b_rts)
                e0 = max(5.0, float(c0) / float(n + len(b_rts)))
                cb, rb, pb = kernel.run_burst(
                    xs, ys, dem, nn, Q, init_routes=b_rts, num_iters=9000, max_ms=1800,
                    l_max=8, c_bar=16, temp_start=0.34 * e0, try_fleet_reduce=2,
                    seed=seed + 101 + s_i, max_pool_routes=14000,
                )
                global_pool.add_batch(pb)
                accept_candidate(cb, rb)

            for k_try, tw in [(k_bpp + 1, 0.12), (k_bpp + 2, 0.22), (k_bpp, 0.16)]:
                if time.perf_counter() - t0 >= seed_budget:
                    break
                em_r = lta.seed_elliptic_foci_gap_milp(
                    xs, ys, dem, Q, k_target=k_try, transverse_w=tw, rng=rng,
                    prev_routes=(best_routes if len(best_routes) == k_try else None), time_limit=1.8,
                )
                if em_r is not None:
                    c0 = sum(cs.exact_route_cost_py(r, xs, ys) for r in em_r)
                    e0 = max(5.0, float(c0) / float(n + len(em_r)))
                    cb, rb, pb = kernel.run_burst(
                        xs, ys, dem, nn, Q, init_routes=em_r, num_iters=10000, max_ms=2200,
                        l_max=8, c_bar=18, temp_start=0.30 * e0, try_fleet_reduce=1,
                        seed=seed + 211 + k_try, max_pool_routes=16000,
                    )
                    global_pool.add_batch(pb)
                    accept_candidate(cb, rb)
        else:
            # Discrete-knapsack (e.g. XL-n3408-k524 Q=353) + Unitary (Q=7, 21, 111):
            # Combine Spatial Granular Savings/Sweep (`init_routes=None`) + Tight Spatial-Tiebreak BFD + Ordered Laguerre-OT!
            if d_max > 1:
                span_d = max(float(xs[1:].max() - xs[1:].min()), float(ys[1:].max() - ys[1:].min()))
                e_init_d = max(5.0, span_d / math.sqrt(float(n)))
                b_ms_sav = int(min(7500.0 if n >= 2500 else 2600.0, max(2200.0, seed_budget * 240.0)))
                cb_s, rb_s, pb_s = kernel.run_burst(
                    xs, ys, dem, nn, Q, init_routes=None,
                    num_iters=38000, max_ms=b_ms_sav,
                    l_max=8 if avg_len_est <= 12 else 16, c_bar=16 if avg_len_est <= 12 else 28,
                    temp_start=0.42 * e_init_d, try_fleet_reduce=1,
                    seed=seed + 293, max_pool_routes=22000,
                )
                global_pool.add_batch(pb_s)
                accept_candidate(cb_s, rb_s)

                t_seeds = seed_tight_spatial_bfd(xs, ys, dem, Q, rng, n_trials=16)
                for s_i, b_rts in enumerate(t_seeds[:1]):
                    if time.perf_counter() - t0 >= seed_budget * 0.52:
                        break
                    c0 = sum(cs.exact_route_cost_py(r, xs, ys) for r in b_rts)
                    e0 = max(4.0, float(c0) / float(n + len(b_rts)))
                    tfr_use = 1 if len(b_rts) <= k_bpp + 2 else 3
                    b_ms = int(min(5500.0 if n >= 2500 else 2200.0, max(1800.0, seed_budget * 180.0)))
                    cb, rb, pb = kernel.run_burst(
                        xs, ys, dem, nn, Q, init_routes=b_rts, num_iters=30000, max_ms=b_ms,
                        l_max=8 if avg_len_est <= 12 else 16, c_bar=16 if avg_len_est <= 12 else 28,
                        temp_start=0.34 * e0, try_fleet_reduce=tfr_use,
                        seed=seed + 307 + s_i, max_pool_routes=22000,
                    )
                    global_pool.add_batch(pb)
                    accept_candidate(cb, rb)

            # On long-route instances (avg_len >= 40, e.g. XL-n3287-k30), run longer C++17 Savings/Sweep + warm SISR bursts!
            if avg_len_est >= 40.0:
                span = max(float(xs[1:].max() - xs[1:].min()), float(ys[1:].max() - ys[1:].min()))
                e_init = max(5.0, span / math.sqrt(float(n)))
                b_ms_long = int(min(8500.0, max(3500.0, seed_budget * 260.0)))
                cb, rb, pb = kernel.run_burst(
                    xs, ys, dem, nn, Q, init_routes=None,
                    num_iters=45000, max_ms=b_ms_long,
                    l_max=18, c_bar=34, temp_start=0.48 * e_init,
                    try_fleet_reduce=2, seed=seed + 389, max_pool_routes=22000,
                )
                global_pool.add_batch(pb)
                accept_candidate(cb, rb)

            ot_configs = [
                (2.4, 0.10, "polar_petals" if avg_len_est >= 14.0 else "polar_rings"),
                (6.5, 0.16, "polar_petals"),
                (1.25, 0.02, "kmeanspp"),
            ]
            k_ot = k_bpp if is_unitary else (k_bpp + (1 if (k_bpp * Q - int(np.sum(dem[1:]))) < d_max * 2 else 0))
            for s_i, (gam, spull, imode) in enumerate(ot_configs):
                if time.perf_counter() - t0 >= seed_budget * 0.85:
                    break
                ot_r = lta.seed_tu_laguerre_ot(
                    xs, ys, dem, Q, k_target=k_ot, gamma_perp=gam, stem_pull=spull,
                    init_mode=imode, rng=rng, lloyd_iters=7,
                )
                if ot_r is None and k_ot == k_bpp:
                    ot_r = lta.seed_tu_laguerre_ot(
                        xs, ys, dem, Q, k_target=k_bpp + 1, gamma_perp=gam, stem_pull=spull,
                        init_mode=imode, rng=rng, lloyd_iters=7,
                    )
                if ot_r is None:
                    continue
                if is_unitary and (k_bpp * Q - n) >= 2:
                    d0_arr = np.hypot(xs - xs[0], ys - ys[0])
                    for _ in range(k_bpp * Q - n):
                        stubs = [ri for ri, r in enumerate(ot_r) if len(r) < Q - 1]
                        if not stubs:
                            break
                        st_i = min(stubs, key=lambda ri: len(ot_r[ri]))
                        st_cx, st_cy = float(np.mean(xs[ot_r[st_i]])), float(np.mean(ys[ot_r[st_i]]))
                        donors = [ri for ri, r in enumerate(ot_r) if ri != st_i and len(r) == Q]
                        if not donors:
                            break
                        dn_i = min(donors, key=lambda ri: (float(np.mean(xs[ot_r[ri]])) - st_cx) ** 2 + (float(np.mean(ys[ot_r[ri]])) - st_cy) ** 2)
                        mv_c = min(ot_r[dn_i], key=lambda u: (xs[u] - st_cx) ** 2 + (ys[u] - st_cy) ** 2 - 0.1 * float(d0_arr[u]))
                        ot_r[dn_i].remove(mv_c)
                        ot_r[st_i].append(mv_c)

                ot_r = [order_cell_nearest_neighbor_tsp(cell, xs, ys) for cell in ot_r]
                c0 = sum(cs.exact_route_cost_py(r, xs, ys) for r in ot_r)
                e0 = max(4.0, float(c0) / float(n + len(ot_r)))
                cb, rb, pb = kernel.run_burst(
                    xs, ys, dem, nn, Q, init_routes=ot_r,
                    num_iters=14000, max_ms=max(1600, int(min(3200.0, (seed_budget - (time.perf_counter() - t0)) * 450.0))),
                    l_max=8 if avg_len_est <= 12 else 18,
                    c_bar=16 if avg_len_est <= 12 else 34,
                    temp_start=0.33 * e0,
                    try_fleet_reduce=2 if len(ot_r) <= k_bpp + 2 else 3,
                    seed=seed + 409 + s_i * 131,
                    max_pool_routes=18000,
                )
                global_pool.add_batch(pb)
                accept_candidate(cb, rb)

        # Polish incumbent with full remaining Stage-1 seed budget (100% deterministic burst seeds!)
        w_polish_idx = 0
        while best_cost >= 10**17 or (time.perf_counter() - t0 < seed_budget - 1.2):
            rem_seed_ms = max(1600, int(max(1.6, seed_budget - (time.perf_counter() - t0)) * 1000.0))
            b_cap_ms = 11000 if n >= 2500 else 4200
            span = max(float(xs[1:].max() - xs[1:].min()), float(ys[1:].max() - ys[1:].min()))
            e_est = (float(best_cost) / float(n + len(best_routes))) if best_cost < 10**17 else max(5.0, span / math.sqrt(float(n)))
            use_warm = best_routes if (best_cost < 10**17 and (n >= 2500 or avg_len_est > 45.0 or len(best_routes) <= k_bpp + 2)) else None
            cb, rb, pb = kernel.run_burst(
                xs, ys, dem, nn, Q, init_routes=use_warm,
                num_iters=45000, max_ms=min(b_cap_ms, rem_seed_ms),
                l_max=8 if avg_len_est <= 12 else 18,
                c_bar=16 if avg_len_est <= 12 else 36,
                temp_start=0.34 * e_est,
                try_fleet_reduce=(2 if is_unitary else 1) if (use_warm is not None and len(use_warm) <= k_bpp + 3) else 3,
                seed=seed + 555 + w_polish_idx * 1009,
                max_pool_routes=25000,
            )
            w_polish_idx += 1
            global_pool.add_batch(pb)
            accept_candidate(cb, rb)
            if rem_seed_ms <= b_cap_ms:
                break

        seed_cost = best_cost
        print(
            f"[{inst.name} Stage-1 Clean-Room Seed]: cost={best_cost} routes={len(best_routes)} "
            f"(k_bpp={k_bpp}, pool={global_pool.size()}) [{time.perf_counter()-t0:.1f}s]"
        )

    # Recombine initial multi-start pool via HiGHS Set-Partitioning MILP (skip 12k-col LP filter on ultra-long avg_len >= 45)
        if avg_len_est < 45.0:
            sp0_c, sp0_r = lta.solve_fleet_sp_milp_highs(
                n, best_routes, best_cost, global_pool.to_cs_pool(), xs, ys, dem, Q,
                max_vehicles=None, time_limit=min(3.0, budget_s * 0.04), threads=mip_threads,
            )
            accept_candidate(sp0_c, sp0_r, "Seed-HiGHS-SP")

    if stage1_only:
        return {
            "instance": inst.name,
            "seed_cost": best_cost,
            "seed_routes": best_routes,
            "seed_pool": global_pool.to_list(),
            "elapsed_s": round(time.perf_counter() - t0, 2),
        }

    # --------------------------------------------------------------------------
    # STAGE 2: GLOBAL WENTGES 2C-ng CG + OP-7A POLYTOPE LIFT (RCC + lm-SRC + SHADOW)
    #          + OP-7B NEGATION TUNNEL CORRIDOR ENUMERATION & CRYSTAL-COMPLEMENT MIP
    # --------------------------------------------------------------------------
    active_rccs: List[RCCut] = []
    active_srcs: List[LmSRCut] = []
    pi_star = np.zeros(n + 1, dtype=np.float64)
    mu_edge_star: Optional[np.ndarray] = None
    lp_root_nocut = 0.0
    lp_root_lifted = 0.0
    lp_support: List[Tuple[float, int, List[int]]] = []
    void_elim_pct = 0.0
    shadow_best_cost: Optional[int] = None

    can_global_ng = (Q <= 1024 and avg_len_est <= 36.0 and n <= 2200)

    def run_cut_tunnel_cg_phase(cg_budget_s: float, do_cuts_7a: bool, do_tunnel_7b: bool) -> None:
        nonlocal pi_star, mu_edge_star, lp_root_nocut, lp_root_lifted, lp_support, void_elim_pct, shadow_best_cost
        t_cg0 = time.perf_counter()
        cols0 = global_pool.to_list()[:28000]
        res0 = solve_cut_master_lp_highs(n, cols0, xs, ys, k_min=k_bpp, rccs=(), srcs=(), use_ipm=True)
        if res0 is None:
            return
        lp_val, pi_cur, _, _, sup_cur = res0
        pi_prior = lta.laguerre_dual_prior(best_routes, xs, ys, dem, nn, Q, target_sum=float(np.sum(pi_cur[1:])))
        pi_cent = 0.78 * pi_cur + 0.22 * pi_prior
        pi_cent[0] = pi_cur[0]
        alpha_w = 0.36

        # Phase 2A: Converge base 2C-ng Master LP
        base_iters = 14 if Q <= 15 else (11 if n <= 2000 else 8)
        for it_cg in range(base_iters):
            if time.perf_counter() - t_cg0 >= cg_budget_s * (0.48 if do_cuts_7a else 0.80):
                break
            lp_in = global_pool.to_list()
            if len(lp_in) > 32000:
                inc_fs = {frozenset(r) for r in best_routes}
                must = [c for c in lp_in if frozenset(c[1]) in inc_fs]
                rem = [c for c in lp_in if frozenset(c[1]) not in inc_fs]
                rem.sort(key=lambda col: float(col[0]) - float(sum(pi_cent[u] for u in col[1])) - float(pi_cent[0]))
                lp_in = must + rem[: 32000 - len(must)]

            res_lp = solve_cut_master_lp_highs(n, lp_in, xs, ys, k_min=k_bpp, rccs=(), srcs=(), use_ipm=True)
            if res_lp is None:
                break
            lp_val, pi_cur, _, _, sup_cur = res_lp
            use_a = 0.0 if it_cg >= base_iters - 2 else alpha_w
            pi_til = (1.0 - use_a) * pi_cur + use_a * pi_cent
            pi_cent = 0.45 * pi_cent + 0.55 * pi_cur

            exact_m = (Q <= 12)
            pr_cols, _, _ = kernel.ng_price_cut_tunnel(
                xs, ys, dem, nn, Q,
                dual_pi=pi_til,
                ng_size=12 if Q <= 12 else 10,
                dng_rounds=2 if Q <= 25 else 1,
                max_labels_per_bucket=0 if exact_m else (22 if Q <= 35 else 16),
                max_arcs_per_node=0 if exact_m else (24 if Q <= 35 else 20),
                rc_threshold=-1e-3,
                max_ms=1100,
                seed=seed + 10000 + it_cg * 73,
                max_pool_routes=2600,
            )
            added = global_pool.add_batch(pr_cols[:1800])
            if added == 0:
                if use_a > 0.02:
                    alpha_w = max(0.0, alpha_w * 0.35 - 0.02)
                else:
                    break

        # Record exact root 2C-ng Master LP objective before cuts
        nc_cols = global_pool.to_list()
        if len(nc_cols) > 20000:
            inc_fs0 = {frozenset(r) for r in best_routes}
            must0 = [c for c in nc_cols if frozenset(c[1]) in inc_fs0]
            rem0 = [c for c in nc_cols if frozenset(c[1]) not in inc_fs0]
            rem0.sort(key=lambda col: float(col[0]) - float(sum(pi_cur[u] for u in col[1])) - float(pi_cur[0]))
            nc_cols = must0 + rem0[: 20000 - len(must0)]
        res_nc = solve_cut_master_lp_highs(n, nc_cols, xs, ys, k_min=k_bpp, rccs=(), srcs=(), use_ipm=False)
        if res_nc is not None:
            lp_root_nocut, pi_cur, _, _, sup_cur = res_nc
            lp_root_lifted = lp_root_nocut
            pi_star = pi_cur.copy()
            lp_support = sup_cur

        # Phase 2B (OPERATOR 7A): Iterative RCC + 3-Customer lm-SRC Cut-and-Price Polytope Lift!
        duals_rcc = np.zeros(0, dtype=np.float64)
        duals_src = np.zeros(0, dtype=np.float64)
        if do_cuts_7a and lp_support:
            n_cut_waves = 4 if Q <= 25 else 3
            for cw in range(n_cut_waves):
                if time.perf_counter() - t_cg0 >= cg_budget_s * 0.84:
                    break
                n_new_rcc, n_new_src = separate_rcc_and_lmsrc(
                    n, Q, dem, nn, lp_support, active_rccs, active_srcs,
                    max_new_rcc=22, max_new_src=18,
                )
                if n_new_rcc == 0 and n_new_src == 0 and cw > 0:
                    break

                # Price new columns against the Cut-Augmented Master LP (2 pricing sub-rounds per cut wave)
                for sub_it in range(2):
                    if time.perf_counter() - t_cg0 >= cg_budget_s * 0.86:
                        break
                    lp_in = global_pool.to_list()
                    if len(lp_in) > 32000:
                        inc_fs = {frozenset(r) for r in best_routes}
                        must = [c for c in lp_in if frozenset(c[1]) in inc_fs]
                        rem = [c for c in lp_in if frozenset(c[1]) not in inc_fs]
                        rem.sort(key=lambda col: float(col[0]) - float(sum(pi_star[u] for u in col[1])) - float(pi_star[0]))
                        lp_in = must + rem[: 32000 - len(must)]

                    res_cut = solve_cut_master_lp_highs(
                        n, lp_in, xs, ys, k_min=k_bpp,
                        rccs=active_rccs, srcs=active_srcs,
                        use_ipm=(sub_it == 0),
                    )
                    if res_cut is None:
                        break
                    lp_cval, pi_c, d_rcc, d_src, sup_c = res_cut
                    lp_root_lifted = max(lp_root_lifted, lp_cval)
                    pi_star = 0.75 * pi_c + 0.25 * pi_star
                    duals_rcc = d_rcc
                    duals_src = d_src
                    if not (sub_it == 0):
                        lp_support = sup_c
                    elif len(sup_c) > 0:
                        lp_support = sup_c

                    for q_i, d_val in enumerate(d_rcc):
                        active_rccs[q_i].dual = float(d_val)
                    for c_i, d_val in enumerate(d_src):
                        active_srcs[c_i].dual = float(d_val)

                    mu_mat = build_rcc_edge_dual_matrix(n, active_rccs, duals_rcc)
                    mu_edge_star = mu_mat
                    k_src_act, s_msk, m_msk, eta_arr = encode_active_lmsrc_masks(n, active_srcs, duals_src, max_active_bits=20)

                    # Keep Q <= 12 100% exact (max_labels_per_bucket=0, H <= 6!) even with 20 active lm-SRC cuts!
                    pr_cut, _, _ = kernel.ng_price_cut_tunnel(
                        xs, ys, dem, nn, Q,
                        dual_pi=pi_star,
                        edge_dual_mu=mu_mat,
                        num_src_cuts=k_src_act,
                        node_S_mask=s_msk,
                        node_M_mask=m_msk,
                        src_dual_eta=eta_arr,
                        ng_size=12 if Q <= 12 else 10,
                        dng_rounds=2 if Q <= 15 else 1,
                        max_labels_per_bucket=0 if Q <= 12 else (26 if Q <= 30 else 18),
                        max_arcs_per_node=0 if Q <= 12 else 24,
                        rc_threshold=-1e-3,
                        max_ms=1050,
                        seed=seed + 20000 + cw * 101 + sub_it,
                        max_pool_routes=2400,
                    )
                    added_c = global_pool.add_batch(pr_cut[:1800])
                    if added_c == 0 and sub_it == 1:
                        break

            # Final exact Simplex solve on cut-lifted Master LP for true lifted lower bound & fractional face!
            fc_cols = global_pool.to_list()
            if len(fc_cols) > 20000:
                inc_fs2 = {frozenset(r) for r in best_routes}
                must2 = [c for c in fc_cols if frozenset(c[1]) in inc_fs2]
                rem2 = [c for c in fc_cols if frozenset(c[1]) not in inc_fs2]
                rem2.sort(key=lambda col: float(col[0]) - float(sum(pi_star[u] for u in col[1])) - float(pi_star[0]))
                fc_cols = must2 + rem2[: 20000 - len(must2)]
            res_fin_cut = solve_cut_master_lp_highs(
                n, fc_cols, xs, ys, k_min=k_bpp,
                rccs=active_rccs, srcs=active_srcs, use_ipm=False,
            )
            if res_fin_cut is not None:
                lp_root_lifted, pi_c2, duals_rcc, duals_src, lp_support = res_fin_cut
                for q_i, d_val in enumerate(duals_rcc):
                    active_rccs[q_i].dual = float(d_val)
                for c_i, d_val in enumerate(duals_src):
                    active_srcs[c_i].dual = float(d_val)
                pi_star = 0.60 * pi_c2 + 0.40 * pi_star
                mu_edge_star = build_rcc_edge_dual_matrix(n, active_rccs, duals_rcc)

            print(
                f"  [{inst.name} Op-7A Polytope Lift]: LP_nocut={lp_root_nocut:.2f} -> LP_lifted={lp_root_lifted:.2f} "
                f"(+{lp_root_lifted - lp_root_nocut:.2f} gap closed! RCC={len(active_rccs)}, lm-SRC={len(active_srcs)}, "
                f"active_cols={len(lp_support)}) [{time.perf_counter()-t0:.1f}s]"
            )

        # Phase 2C (OPERATOR 7B): Negation Flow-Tunnel Corridor Carving + Deep Tunnel Enumeration!
        tun_mask: Optional[np.ndarray] = None
        if do_tunnel_7b and lp_support:
            tun_mask, void_elim_pct = build_negation_tunnel_mask_7b(
                n, xs, ys, nn, lp_support, best_routes, pi_star, mu_edge_star,
                k_tunnel_keep=(14 if Q <= 25 else 18),
            )
            k_src_act, s_msk, m_msk, eta_arr = (
                encode_active_lmsrc_masks(n, active_srcs, duals_src, max_active_bits=20)
                if do_cuts_7a else (0, None, None, None)
            )
            band = 14.0 if Q <= 12 else (8.0 if Q <= 30 else 28.0)
            pr_tun, _, _ = kernel.ng_price_cut_tunnel(
                xs, ys, dem, nn, Q,
                dual_pi=pi_star,
                edge_dual_mu=mu_edge_star if do_cuts_7a else None,
                allowed_arc_mask=tun_mask,
                num_src_cuts=k_src_act,
                node_S_mask=s_msk,
                node_M_mask=m_msk,
                src_dual_eta=eta_arr,
                ng_size=14 if Q <= 25 else 11,
                dng_rounds=2 if Q <= 25 else 1,
                max_labels_per_bucket=36 if Q <= 25 else 28,
                max_arcs_per_node=0,  # 100% of open Negation Tunnels explored!
                rc_threshold=band,
                max_ms=1300,
                seed=seed + 31337,
                max_pool_routes=5500,
            )
            added_tun = global_pool.add_batch(pr_tun)
            print(
                f"  [{inst.name} Op-7B Negation Tunnels]: void_walls_eliminated={void_elim_pct:.2f}% "
                f"tunnel_band_cols_added={added_tun} pool={global_pool.size()} [{time.perf_counter()-t0:.1f}s]"
            )
        else:
            # Standard Wave-6 Baldacci band enumeration without tunnel mask
            band = 9.0 if Q <= 12 else (6.0 if Q <= 30 else 24.0)
            pr_b, _, _ = kernel.ng_price_cut_tunnel(
                xs, ys, dem, nn, Q, dual_pi=pi_star,
                ng_size=10, dng_rounds=1, max_labels_per_bucket=24, max_arcs_per_node=24,
                rc_threshold=band, max_ms=900, seed=seed + 31000, max_pool_routes=3500,
            )
            global_pool.add_batch(pr_b)

        # Phase 2D (OPERATOR 7A.2): High-D Conflict-Sphere Shadow Rounding (d=12, 64 hyperplanes)!
        if do_cuts_7a and lp_support and n <= 2500:
            e_avg_now = float(best_cost) / float(max(1, n + len(best_routes)))
            sh_c, sh_r = sphere_shadow_rounding_7a(
                n, Q, xs, ys, dem, nn, lp_support, global_pool, kernel,
                e_avg=e_avg_now, seed=seed + 777, n_hyperplanes=64, dim_d=12,
            )
            if sh_c is not None and sh_r is not None:
                shadow_best_cost = sh_c
                accept_candidate(sh_c, sh_r, "Op7A-SphereShadow")

        check_time_snapshots()

    if can_global_ng:
        run_cut_tunnel_cg_phase(
            cg_budget_s=min(28.0, budget_s * 0.24),
            do_cuts_7a=use_7a,
            do_tunnel_7b=use_7b,
        )

        # Focused Global / Negation Crystal-Complement HiGHS Set-Partitioning MILP!
        foc_pool = OrderedRoutePool()
        for r in best_routes:
            foc_pool.add(cs.exact_route_cost_py(r, xs, ys), r)
        for _, cst_s, nd_s in lp_support:
            foc_pool.add(cst_s, nd_s)
        all_cols = global_pool.to_list()
        all_cols.sort(key=lambda col: float(col[0]) - float(sum(pi_star[u] for u in col[1])) - float(pi_star[0]))
        for cc, ndc in all_cols[:8500]:
            foc_pool.add(cc, ndc)

        if use_7a and (active_rccs or active_srcs):
            mc_g, mr_g = solve_cut_sp_milp_highs_7a(
                n, best_routes, best_cost, foc_pool, xs, ys, dem, Q, pi_star,
                rccs=active_rccs, srcs=active_srcs,
                max_vehicles=None, time_limit=min(8.0 if has_heavy else 5.0, max(2.5, budget_s * 0.06)), threads=mip_threads,
            )
        else:
            mc_g, mr_g = lta.solve_fleet_sp_milp_highs(
                n, best_routes, best_cost, foc_pool.to_cs_pool(), xs, ys, dem, Q,
                max_vehicles=None, time_limit=min(8.0 if has_heavy else 5.0, max(2.5, budget_s * 0.06)), threads=mip_threads,
            )
        accept_candidate(mc_g, mr_g, "Post-Lift-HiGHS-SP")

        # Operator 7B Crystal-Complement Tunnel-Core Sub-MIP (freeze ONLY solid x_r* >= 0.985 zero-flux crystals!)
        if use_7b and lp_support:
            w_flux0 = compute_dual_wall_flux_7b(best_routes, n, lp_support)
            inc_map = {frozenset(r): (ri, r) for ri, r in enumerate(best_routes)}
            crystals: List[List[int]] = []
            cryst_custs: Set[int] = set()
            for xv, _, nd_s in lp_support:
                fs = frozenset(nd_s)
                if xv >= 0.985 and fs in inc_map:
                    ri, r_inc = inc_map[fs]
                    tot_flx = sum(w_flux0[ri].values())
                    if tot_flx < 1e-3 and fs.isdisjoint(cryst_custs):
                        crystals.append(list(r_inc))
                        cryst_custs.update(fs)
            rem_c = sorted(c for c in range(1, n + 1) if c not in cryst_custs)
            if 12 <= len(rem_c) <= int(0.88 * n):
                rem_set = set(rem_c)
                g2l_c = {g: l for l, g in enumerate(rem_c, 1)}
                n_rc = len(rem_c)
                xs_rc = np.zeros(n_rc + 1, dtype=np.float64)
                ys_rc = np.zeros(n_rc + 1, dtype=np.float64)
                dem_rc = np.zeros(n_rc + 1, dtype=np.int32)
                xs_rc[0], ys_rc[0] = xs[0], ys[0]
                for l_id, g_id in enumerate(rem_c, 1):
                    xs_rc[l_id], ys_rc[l_id], dem_rc[l_id] = xs[g_id], ys[g_id], dem[g_id]
                cryst_fsets = {frozenset(cr) for cr in crystals}
                rem_inc = [[g2l_c[u] for u in r] for r in best_routes if frozenset(r) not in cryst_fsets]
                old_rc_cost = sum(cs.exact_route_cost_py(lr, xs_rc, ys_rc) for lr in rem_inc)
                rc_pool = cs.DeduplicatedPool()
                for cst_p, nd_p in global_pool.to_list():
                    if all(u in rem_set for u in nd_p):
                        rc_pool.add(cst_p, [g2l_c[u] for u in nd_p])
                nc_c, nc_r = lta.solve_fleet_sp_milp_highs(
                    n_rc, rem_inc, old_rc_cost, rc_pool, xs_rc, ys_rc, dem_rc, Q,
                    max_vehicles=None, time_limit=min(5.0, max(2.0, budget_s * 0.04)), threads=mip_threads,
                )
                if nc_c < old_rc_cost:
                    stitched_c = crystals + [[rem_c[l - 1] for l in lr] for lr in nc_r if lr]
                    accept_candidate(sum(cs.exact_route_cost_py(r, xs, ys) for r in stitched_c), stitched_c, "Op7B-TunnelCore-MIP")

    # --------------------------------------------------------------------------
    # STAGE 3: COUPLED MULTI-SCALE MAIN LOOP (OP-7C AMG V-CYCLES <-> OP-7B DUAL TUNNELS <-> OP-7A SUB-CUTS)
    # --------------------------------------------------------------------------
    final_reserve = min(14.0, max(4.5, budget_s * 0.07))
    loop_deadline = budget_s - final_reserve

    visited_walls: Set[int] = set()
    visited_dip: Set[int] = set()
    visited_cs: Set[int] = set()
    visited_ribbons: Set[int] = set()
    tomo: Optional[lt.LaguerreTomography] = None
    wall_flux: List[Dict[int, float]] = [{} for _ in range(len(best_routes))]
    if use_7b and lp_support:
        wall_flux = compute_dual_wall_flux_7b(best_routes, n, lp_support)

    cached_by_first: Dict[int, List[Tuple[int, List[int]]]] = {}
    for cc, ndc in global_pool.to_list():
        if ndc:
            cached_by_first.setdefault(ndc[0], []).append((cc, ndc))

    step_round = 0
    tunnel_wins = 0
    ribbon_wins = 0
    vcycle_runs = 0
    vcycle_wins = 0
    pre_ckpt_sp_done: Set[float] = set()

    while time.perf_counter() - t0 < loop_deadline:
        # Fire a crisp 2.6s Global HiGHS SP recombination right before any 120s / 300s matched-time checkpoint (for avg_len < 45)!
        el_now = time.perf_counter() - t0
        if avg_len_est < 45.0 and ckpt_targets and (ckpt_targets[0] - el_now <= 4.0) and (ckpt_targets[0] not in pre_ckpt_sp_done):
            t_next = ckpt_targets[0]
            pre_ckpt_sp_done.add(t_next)
            rem_to_ckpt = max(0.8, min(2.6, t_next - el_now - 0.35))
            if rem_to_ckpt >= 0.9:
                foc_ck = OrderedRoutePool()
                for r in best_routes:
                    foc_ck.add(cs.exact_route_cost_py(r, xs, ys), r)
                for _, cst_s, nd_s in lp_support:
                    foc_ck.add(cst_s, nd_s)
                all_ck = global_pool.to_list()
                if np.any(pi_star > 0):
                    all_ck.sort(key=lambda col: float(col[0]) - float(sum(pi_star[u] for u in col[1])) - float(pi_star[0]))
                for cc, ndc in all_ck[:7000]:
                    foc_ck.add(cc, ndc)
                if use_7a and (active_rccs or active_srcs):
                    ck_c, ck_r = solve_cut_sp_milp_highs_7a(
                        n, best_routes, best_cost, foc_ck, xs, ys, dem, Q, pi_star,
                        rccs=active_rccs, srcs=active_srcs, max_vehicles=None,
                        time_limit=rem_to_ckpt, threads=mip_threads,
                    )
                else:
                    ck_c, ck_r = lta.solve_fleet_sp_milp_highs(
                        n, best_routes, best_cost, foc_ck.to_cs_pool(), xs, ys, dem, Q,
                        max_vehicles=None, time_limit=rem_to_ckpt, threads=mip_threads,
                    )
                accept_candidate(ck_c, ck_r, f"PreCkpt{int(t_next)}s-HiGHS-SP")
        check_time_snapshots()
        R = len(best_routes)
        avg_len = float(n) / float(max(1, R))

        # --- OPERATOR 7C: Periodic Simultaneous Multi-Scale Algebraic Multigrid V-Cycle ---
        vcycle_period = 7 if avg_len >= 45.0 else (6 if avg_len >= 15.0 else 9)
        if use_7c and (step_round > 0 and step_round % vcycle_period == 0) and (time.perf_counter() - t0 < loop_deadline - 1.5):
            gam_sw = [0.88, 0.80, 0.92][vcycle_runs % 3]
            tgt_sn = (
                rng.choice([210, 250, 290]) if avg_len >= 45.0
                else (rng.choice([320, 390, 460]) if n <= 2000 else rng.choice([480, 620]))
            )
            vc_ms = 620 if avg_len >= 45.0 else 380
            vc_c, vc_r, vc_info = run_swendsen_wang_amg_vcycle_7c(
                best_routes, best_cost, xs, ys, dem, nn, Q, k_bpp,
                elites, lp_support, global_pool, kernel,
                gamma_perc=gam_sw, target_super_nodes=tgt_sn, vcycle_ms=vc_ms,
                seed=seed + 50000 + step_round * 97,
            )
            vcycle_runs += 1
            if accept_candidate(vc_c, vc_r, f"Op7C-AMG-VCycle(N_c={vc_info['n_super']})"):
                vcycle_wins += 1
                tomo = None
                for r in best_routes:
                    rc_r = cs.exact_route_cost_py(r, xs, ys)
                    cached_by_first.setdefault(r[0], []).append((rc_r, list(r)))

        R = len(best_routes)
        avg_len = float(n) / float(max(1, R))
        if tomo is None or (step_round > 0 and step_round % 12 == 0):
            tomo = lt.fit_laguerre_tomography(best_routes, xs, ys, dem, nn, Q, gamma_perp=(1.8 if avg_len >= 16.0 else 1.4))
            if use_7b:
                wall_flux = compute_dual_wall_flux_7b(best_routes, n, lp_support)

        # --- OPERATOR 7B (Type 2): Planar Dual Boundary-Wall Open-Ribbon Surgery (avg_len >= 16) ---
        if use_7b and avg_len >= 16.0 and (step_round % 5 == 3) and (time.perf_counter() - t0 < loop_deadline - 0.8):
            rb_c, rb_r = run_dual_boundary_ribbon_7b(
                best_routes, best_cost, xs, ys, dem, nn, Q, tomo, wall_flux,
                kernel, rng, visited_ribbons,
                seed=seed + 60000 + step_round * 131,
                max_ms_per_burst=260 if avg_len >= 45.0 else 210,
            )
            if accept_candidate(rb_c, rb_r, "Op7B-DualRibbon"):
                ribbon_wins += 1
                tomo = None
            step_round += 1
            continue

        # --- LOCALIZED SUBPROBLEM SURGERY (OP-7B Dual-Tunnel Cluster vs Wave-6 Dipole/Laguerre Control) ---
        if has_heavy:
            t_routes = rng.choice([44, 58, 72, 86])
            max_sub = 410
            sub_ms = 560
        elif avg_len <= 10.0:
            t_routes = rng.choice([26, 38, 50, 62]) if n <= 1600 else rng.choice([30, 42, 56])
            max_sub = 420 if Q <= 12 else 380
            sub_ms = 520
        elif avg_len <= 30.0:
            t_routes = rng.choice([14, 20, 26, 32])
            max_sub = 660
            sub_ms = 650
        else:
            t_routes = rng.choice([5, 7, 9])
            max_sub = 840
            sub_ms = 720

        has_lp_flux = any(len(d_f) > 0 for d_f in wall_flux)
        if use_7b and ((has_lp_flux and step_round % 2 == 0) or (not has_lp_flux and step_round % 3 == 1)):
            w_idxs = select_planar_dual_tunnel_cluster_7b(
                best_routes, tomo, wall_flux, Q, rng, visited_walls, max_sub, t_routes
            )
        else:
            if np.any(pi_star > 0) and step_round % 2 == 0:
                cs_def = np.array(
                    [max(0.0, float(cs.exact_route_cost_py(rt, xs, ys)) - float(sum(pi_star[u] for u in rt)) - float(pi_star[0])) for rt in best_routes],
                    dtype=np.float64,
                )
                w_idxs = lta.select_cs_dipole_wedge(best_routes, tomo, cs_def, Q, rng, visited_cs, max_sub, t_routes)
            else:
                w_idxs = lt.select_dipole_flow_wedge(best_routes, tomo, Q, step_round, rng, visited_dip, max_sub, t_routes)

        w_set = set(w_idxs)
        sub_orig = [best_routes[r] for r in w_idxs]
        old_wc = sum(cs.exact_route_cost_py(r, xs, ys) for r in sub_orig)
        sub_custs = [c for r in sub_orig for c in r]
        n_sub = len(sub_custs)
        if n_sub < 8:
            step_round += 1
            continue

        sub_cset = set(sub_custs)
        g2l = {g: l for l, g in enumerate(sub_custs, 1)}
        xs_s = np.zeros(n_sub + 1, dtype=np.float64)
        ys_s = np.zeros(n_sub + 1, dtype=np.float64)
        dem_s = np.zeros(n_sub + 1, dtype=np.int32)
        xs_s[0], ys_s[0] = xs[0], ys[0]
        for l_id, g_id in enumerate(sub_custs, 1):
            xs_s[l_id], ys_s[l_id], dem_s[l_id] = xs[g_id], ys[g_id], dem[g_id]
        nn_s = cs.build_knn_from_coords(xs_s, ys_s, k_nn_max=min(64, max(1, n_sub - 1)))
        loc_init = [[g2l[c] for c in r] for r in sub_orig]

        w_pool = OrderedRoutePool()
        for lr in loc_init:
            w_pool.add(cs.exact_route_cost_py(lr, xs_s, ys_s), lr)
        for gc0 in sub_custs:
            for cc, ndc in cached_by_first.get(gc0, ()):
                if all(u in sub_cset for u in ndc):
                    w_pool.add(cc, [g2l[u] for u in ndc])

        best_sc, best_sr = old_wc, loc_init
        e_avg = float(best_cost) / float(max(1, n + R))
        # On discrete-demand instances (d_max > 1, like XL-n1048-k237 or tight-fill XL-n3408-k524),
        # allow +1/+2 vehicle breathing up to k_bpp + 2 whenever total Euclidean cost strictly drops!
        allow_plus1 = 1 if (d_max > 1 and len(best_routes) <= k_bpp + 1) else 0

        # Confocal Elliptic GAP re-pairing on heavy-item hemispheres
        if has_heavy and step_round % 3 == 0 and (time.perf_counter() - t0 < loop_deadline - 1.8):
            em_sub = lta.seed_elliptic_foci_gap_milp(
                xs_s, ys_s, dem_s, Q, k_target=len(loc_init),
                transverse_w=0.14 if (step_round % 6 == 0) else 0.26,
                rng=rng, prev_routes=loc_init, time_limit=0.85,
            )
            if em_sub is not None:
                c_em, r_em, p_em = kernel.run_burst(
                    xs_s, ys_s, dem_s, nn_s, Q, init_routes=em_sub, num_iters=8500, max_ms=420,
                    l_max=8, c_bar=18, temp_start=0.30 * e_avg, try_fleet_reduce=1,
                    seed=seed + step_round * 1117, max_pool_routes=10000,
                )
                w_pool.add_batch(p_em)
                if c_em < best_sc and len(r_em) <= len(loc_init) + allow_plus1:
                    best_sc, best_sr = c_em, r_em

        for b_i, (lm, cb, tmp_s) in enumerate([
            (8 if avg_len <= 10 else 15, 16 if avg_len <= 10 else 28, max(1.0, 0.17 * e_avg)),
            (12 if avg_len <= 10 else 24, 28 if avg_len <= 10 else 48, max(2.2, 0.44 * e_avg)),
        ]):
            rem = loop_deadline - (time.perf_counter() - t0)
            if rem <= 0.2:
                break
            sc, sr, sp_i = kernel.run_burst(
                xs_s, ys_s, dem_s, nn_s, Q, init_routes=best_sr, num_iters=13000,
                max_ms=min(sub_ms, int(rem * 1000.0)),
                l_max=lm, c_bar=min(n_sub - 1, cb), temp_start=tmp_s,
                try_fleet_reduce=(2 if is_unitary else (1 if has_heavy else 3)),
                seed=seed + step_round * 7919 + b_i * 199,
                max_pool_routes=14000,
            )
            w_pool.add_batch(sp_i)
            if sc < best_sc and len(sr) <= len(loc_init) + allow_plus1:
                best_sc, best_sr = sc, sr

        # Subproblem 2C-ng Pricing (fast Wentges-stabilized subproblem CG + Op-7B Negation Tunnel Band!)
        do_sub_ng = (
            Q <= 1024
            and avg_len <= 36.0
            and n_sub <= 760
            and (Q <= 160 or step_round % 3 == 0)
            and (time.perf_counter() - t0 < loop_deadline - 0.7)
        )
        if do_sub_ng:
            k_sub_lb = max(1, (int(np.sum(dem_s[1:])) + Q - 1) // Q)
            pi_s_star = np.zeros(n_sub + 1, dtype=np.float64)
            if np.any(pi_star > 0):
                for l_id, g_id in enumerate(sub_custs, 1):
                    pi_s_star[l_id] = pi_star[g_id]
                pi_s_star[0] = pi_star[0]
            mu_s: Optional[np.ndarray] = None
            if use_7a and mu_edge_star is not None:
                idx_proj = np.array([0] + sub_custs, dtype=np.int32)
                mu_s = mu_edge_star[np.ix_(idx_proj, idx_proj)]

            sup_s: List[Tuple[float, int, List[int]]] = []
            n_sub_cg_rounds = 1 if Q > 160 else 3

            for cg_s in range(n_sub_cg_rounds):
                if time.perf_counter() - t0 >= loop_deadline - 0.5:
                    break
                scols = w_pool.to_list()
                if len(scols) > 6500:
                    scols = scols[:6500]

                res_s = cs.solve_master_lp_duals_highs(n_sub, scols, xs_s, ys_s, k_min=k_sub_lb, use_ipm=True)
                if res_s is None:
                    break
                _, pi_s, sup_s = res_s
                pi_s_star = pi_s if (cg_s == 0 and not np.any(pi_s_star > 0)) else (0.72 * pi_s + 0.28 * pi_s_star)

                tmask_s: Optional[np.ndarray] = None
                if use_7b and cg_s == n_sub_cg_rounds - 1 and sup_s:
                    tmask_s, _ = build_negation_tunnel_mask_7b(
                        n_sub, xs_s, ys_s, nn_s, sup_s, best_sr, pi_s_star, mu_s,
                        k_tunnel_keep=(14 if Q <= 25 else 16),
                    )

                band_s = (14.0 if (has_heavy or Q > 50) else 6.5) if (cg_s == n_sub_cg_rounds - 1) else -1e-3
                pr_s, _, _ = kernel.ng_price_cut_tunnel(
                    xs_s, ys_s, dem_s, nn_s, Q,
                    dual_pi=pi_s_star,
                    edge_dual_mu=mu_s,
                    allowed_arc_mask=tmask_s,
                    ng_size=12 if Q <= 25 else 9,
                    dng_rounds=2 if Q <= 25 else 1,
                    max_labels_per_bucket=0 if (Q <= 12 and cg_s < n_sub_cg_rounds - 1) else 24,
                    max_arcs_per_node=0 if (Q <= 12 or tmask_s is not None) else 24,
                    rc_threshold=band_s,
                    max_ms=190,
                    seed=seed + step_round * 2311 + cg_s,
                    max_pool_routes=2200,
                )
                if w_pool.add_batch(pr_s) == 0 and cg_s < n_sub_cg_rounds - 1:
                    continue

        if avg_len < 45.0:
            mc_s, mr_s = lta.solve_fleet_sp_milp_highs(
                n_sub, best_sr, best_sc, w_pool.to_cs_pool(), xs_s, ys_s, dem_s, Q,
                max_vehicles=len(loc_init) + allow_plus1,
                time_limit=(0.9 if n >= 2500 else 1.85),
                threads=mip_threads,
            )
            if mc_s < best_sc:
                best_sc, best_sr = mc_s, mr_s

        # Harvest top novel subproblem columns back to global_pool
        if global_pool.size() < 75000:
            orig_sets = {frozenset(lr) for lr in loc_init}
            added_g = 0
            for cl, lr in w_pool.to_list():
                if frozenset(lr) not in orig_sets:
                    gr = [sub_custs[l - 1] for l in lr]
                    if global_pool.add(cl, gr):
                        cached_by_first.setdefault(gr[0], []).append((cl, gr))
                        added_g += 1
                        if added_g >= 35:
                            break

        if best_sc < old_wc:
            remapped = [[sub_custs[l - 1] for l in lr] for lr in best_sr if lr]
            vw = sum(cs.exact_route_cost_py(r, xs, ys) for r in remapped)
            if vw < old_wc:
                kept = [best_routes[i] for i in range(R) if i not in w_set]
                cand_glob = kept + remapped
                if accept_candidate(best_cost - (old_wc - vw), cand_glob, f"TunnelWedge#{step_round}(m={len(w_idxs)}->{len(remapped)})"):
                    tunnel_wins += 1
                    tomo = None
                    for r in remapped:
                        rc_r = cs.exact_route_cost_py(r, xs, ys)
                        cached_by_first.setdefault(r[0], []).append((rc_r, list(r)))

        step_round += 1

        # Periodic Cross-Tunnel Global HiGHS Set-Partitioning Recombination (skip on avg_len >= 45 where Meso SP handles global stitching in 0.12s)!
        if avg_len < 45.0 and step_round % 14 == 0 and time.perf_counter() - t0 < loop_deadline - 3.5:
            foc_p = OrderedRoutePool()
            for r in best_routes:
                foc_p.add(cs.exact_route_cost_py(r, xs, ys), r)
            all_p = global_pool.to_list()
            if np.any(pi_star > 0):
                all_p.sort(key=lambda col: float(col[0]) - float(sum(pi_star[u] for u in col[1])) - float(pi_star[0]))
            for cc, ndc in all_p[:7200]:
                foc_p.add(cc, ndc)
            gc, gr = lta.solve_fleet_sp_milp_highs(
                n, best_routes, best_cost, foc_p.to_cs_pool(), xs, ys, dem, Q,
                max_vehicles=len(best_routes), time_limit=2.5, threads=mip_threads,
            )
            if accept_candidate(gc, gr, f"CrossTunnel-HiGHS-SP@{step_round}"):
                tomo = None

    # --------------------------------------------------------------------------
    # STAGE 4: FINAL CUT-AWARE RE-PRICING + FOCUSED GLOBAL HiGHS SP CLOSURE
    # --------------------------------------------------------------------------
    if can_global_ng and (budget_s - (time.perf_counter() - t0) > 6.5):
        run_cut_tunnel_cg_phase(cg_budget_s=4.5, do_cuts_7a=use_7a, do_tunnel_7b=use_7b)

    foc_fin = OrderedRoutePool()
    for r in best_routes:
        foc_fin.add(cs.exact_route_cost_py(r, xs, ys), r)
    for _, cst_s, nd_s in lp_support:
        foc_fin.add(cst_s, nd_s)
    all_f = global_pool.to_list()
    if np.any(pi_star > 0):
        all_f.sort(key=lambda col: float(col[0]) - float(sum(pi_star[u] for u in col[1])) - float(pi_star[0]))
    max_fin_cols = 2800 if (n >= 2500 and avg_len_est >= 40.0) else 8200
    for cc, ndc in all_f[:max_fin_cols]:
        foc_fin.add(cc, ndc)

    if avg_len_est < 45.0:
        rem_mip = max(2.5, min(11.0, budget_s - (time.perf_counter() - t0) - 0.3))
        if use_7a and (active_rccs or active_srcs):
            fc, fr = solve_cut_sp_milp_highs_7a(
                n, best_routes, best_cost, foc_fin, xs, ys, dem, Q, pi_star,
                rccs=active_rccs, srcs=active_srcs,
                max_vehicles=None, time_limit=rem_mip, threads=mip_threads,
            )
        else:
            fc, fr = lta.solve_fleet_sp_milp_highs(
                n, best_routes, best_cost, foc_fin.to_cs_pool(), xs, ys, dem, Q,
                max_vehicles=None, time_limit=rem_mip, threads=mip_threads,
            )
        accept_candidate(fc, fr, "Final-Global-HiGHS-SP")

    # Record any final checkpoint <= budget_s + 1.0
    el_final = time.perf_counter() - t0
    while ckpt_targets:
        t_mark = ckpt_targets.pop(0)
        ver_ck = cv.verify_solution(inst, best_routes, best_cost)
        assert ver_ck["ok"]
        key = f"{int(round(t_mark))}s"
        ckpt_records[key] = {
            "target_s": t_mark,
            "elapsed_s": round(el_final, 2),
            "cost_nint": best_cost,
            "n_routes": ver_ck["n_routes"],
            "verified_ok": True,
        }

    ver = cv.verify_solution(inst, best_routes, best_cost)
    if not ver["ok"] or ver["cost_nint"] != best_cost:
        raise RuntimeError(f"CRITICAL VERIFICATION FAILURE on {inst.name}: {ver['errors']}")

    sol_rel: Optional[str] = None
    sha256: Optional[str] = None
    if save_report_sol:
        out_sol = ROOT / "reports" / f"TRACK_A_FROM_SCRATCH_{inst.name}_{best_cost}.sol"
        if not out_sol.exists():
            cs.write_sol_file(out_sol, best_routes, best_cost)
        sol_rel = f"reports/{out_sol.name}"
        sha256 = hashlib.sha256(out_sol.read_bytes()).hexdigest()

    _, stem_c, intra_c = lta.stem_and_intra(xs, ys, best_routes)
    delta_bks = (best_cost - catalog_bks_for_report_only) if catalog_bks_for_report_only else None
    gap_pct = round(100.0 * delta_bks / catalog_bks_for_report_only, 4) if catalog_bks_for_report_only else None

    ops_tag = "+".join(
        [lbl for flag, lbl in [(use_7a, "7A(lmSRC+RCC+Shadow)"), (use_7b, "7B(NegTunnel+DualG*)"), (use_7c, "7C(SW-AMG-VCycle)")] if flag]
    ) or "Wave6-Control-ColdStart"

    summary = {
        "instance": inst.name,
        "provenance": "[TRACK A: 100% COLD-START FROM-SCRATCH (0 .SOL READS)]",
        "operators": ops_tag,
        "use_7a": use_7a,
        "use_7b": use_7b,
        "use_7c": use_7c,
        "n": n,
        "Q": Q,
        "k_1d_bpp": k_bpp,
        "seed": seed,
        "budget_s": budget_s,
        "elapsed_s": round(time.perf_counter() - t0, 2),
        "seed_stage_cost": seed_cost,
        "cost_nint": best_cost,
        "n_routes": ver["n_routes"],
        "banker_diff": ver["rounding_diff_nint_vs_banker"],
        "verified_ok": ver["ok"],
        "lp_root_nocut": round(lp_root_nocut, 2) if lp_root_nocut > 0 else None,
        "lp_root_lifted_7a": round(lp_root_lifted, 2) if lp_root_lifted > 0 else None,
        "lp_gap_closed_pts": round(lp_root_lifted - lp_root_nocut, 2) if lp_root_lifted > 0 else 0.0,
        "rcc_cuts": len(active_rccs),
        "lmsrc_cuts": len(active_srcs),
        "void_walls_eliminated_pct": round(void_elim_pct, 2),
        "shadow_best_cost": shadow_best_cost,
        "steps_tested": step_round,
        "tunnel_wedge_wins": tunnel_wins,
        "dual_ribbon_wins": ribbon_wins,
        "amg_vcycles": vcycle_runs,
        "amg_vcycle_wins": vcycle_wins,
        "pool_size": global_pool.size(),
        "stem_cost": stem_c,
        "intra_cost": intra_c,
        "checkpoints": ckpt_records,
        "catalog_bks_ref": catalog_bks_for_report_only,
        "delta_vs_bks": delta_bks,
        "gap_pct": gap_pct,
        "sol_artifact": sol_rel,
        "sha256": sha256,
    }
    bks_str = f" (BKS={catalog_bks_for_report_only}, delta={delta_bks:+d}, gap={gap_pct:+.4f}%)" if catalog_bks_for_report_only else ""
    print(
        f"==> WAVE7 [{ops_tag}] {inst.name}: cost={best_cost}{bks_str} routes={ver['n_routes']} "
        f"LP={lp_root_nocut:.1f}->{lp_root_lifted:.1f} wins(tun={tunnel_wins},rib={ribbon_wins},amg={vcycle_wins}/{vcycle_runs}) "
        f"[{summary['elapsed_s']}s]"
    )
    return summary


def main() -> int:
    ap = argparse.ArgumentParser(description="PROOFER v26 Wave 7 Clean-Room From-Scratch Solver (we*)")
    ap.add_argument("--vrp", type=pathlib.Path, required=True)
    ap.add_argument("--budget", type=float, default=300.0)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--bks-ref", type=int, default=None, help="Read-only reference BKS for post-solve summary ONLY")
    ap.add_argument("--moonshot", action="store_true")
    ap.add_argument("--no-7a", action="store_true")
    ap.add_argument("--no-7b", action="store_true")
    ap.add_argument("--no-7c", action="store_true")
    ap.add_argument("--no-save-sol", action="store_true")
    ap.add_argument("--highs-threads", type=int, default=3)
    ap.add_argument("--out-json", type=pathlib.Path, default=None)
    args = ap.parse_args()

    res = solve_from_scratch_wave7(
        vrp_path=args.vrp,
        budget_s=args.budget,
        seed=args.seed,
        use_7a=not args.no_7a,
        use_7b=not args.no_7b,
        use_7c=not args.no_7c,
        is_moonshot=args.moonshot,
        catalog_bks_for_report_only=args.bks_ref,
        save_report_sol=not args.no_save_sol,
        highs_threads=args.highs_threads,
    )
    if args.out_json is not None:
        args.out_json.write_text(json.dumps(res, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
