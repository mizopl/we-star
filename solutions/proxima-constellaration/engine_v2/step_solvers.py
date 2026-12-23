"""step_solvers.py - Sobolev Preconditioning, Active-Set `noNMS` Valleys, Bulk Selector,
Unified HiGHS Epigraph LP (climb / down_a / bulk_lift / el_tunnel), optional Dual-QP fallback,
and Minimax-Feasibility HiGHS LP (`A < 7.0` rescue).
"""
from __future__ import annotations

from typing import Any

import numpy as np
from scipy import optimize


def build_mode_arrays(mp_v: int, nt_v: int) -> tuple[np.ndarray, tuple[np.ndarray, ...], np.ndarray, np.ndarray]:
    """Trap #1 safe full-DOF mask (`R_{0,0}=1.0` fixed). Returns `(mask, mask_idx, mn_w, hi_mask)`."""
    assert mp_v <= 10, f"Trap #1 violation: mp_v={mp_v} > 10"
    n_tot = 2 * nt_v + 1
    mask = np.zeros((2, mp_v, n_tot), dtype=bool)
    mn_w = np.ones((2, mp_v, n_tot), dtype=np.float64)
    for m in range(mp_v):
        for n in range(-nt_v, nt_v + 1):
            if m == 0 and n <= 0:
                continue
            jn = n + nt_v
            mask[0, m, jn] = True
            mask[1, m, jn] = True
            w = 1.0 + m * m + n * n
            mn_w[0, m, jn] = w
            mn_w[1, m, jn] = w
    mask_idx = tuple(np.nonzero(mask))
    ms = mask_idx[1]
    ns_val = mask_idx[2] - nt_v
    hi_mask = (ms >= 4) | (np.abs(ns_val) >= 5)
    return mask, mask_idx, mn_w[mask], hi_mask


def curvature_hi_frac(dx: np.ndarray, mn_w: np.ndarray, hi_mask: np.ndarray) -> float:
    e = (mn_w * dx) ** 2
    tot = float(np.sum(e))
    return float(np.sum(e[hi_mask]) / tot) if tot > 0.0 else 0.0


def surface_L_stats(lg_flat: np.ndarray, nt_grid: int, np_grid: int) -> dict[str, float]:
    L_u = np.asarray(lg_flat, dtype=np.float64).reshape(nt_grid, np_grid)[: nt_grid - 1, :]
    lmin = float(np.min(L_u))
    lmed = float(np.median(L_u))
    return {
        "L_min": lmin,
        "L_med": lmed,
        "L_p10": float(np.percentile(L_u, 10)),
        "L_p60": float(np.percentile(L_u, 60)),
        "L_p90": float(np.percentile(L_u, 90)),
        "L_min_over_med": lmin / max(lmed, 1e-12),
    }


def select_bulk_indices(
    lg_flat: np.ndarray,
    nt_grid: int,
    np_grid: int,
    *,
    p_lo: float = 15.0,
    p_hi: float = 60.0,
) -> np.ndarray:
    """Return `int32` indices of unique periodic surface points in percentile band `[p_lo, p_hi]`."""
    L_u = np.asarray(lg_flat, dtype=np.float64).reshape(nt_grid, np_grid)[: nt_grid - 1, :].ravel()
    order = np.argsort(L_u, kind="stable")
    n = order.size
    i0 = max(0, min(n - 1, int(np.floor((p_lo / 100.0) * n))))
    i1 = max(i0 + 1, min(n, int(np.ceil((p_hi / 100.0) * n))))
    return np.asarray(order[i0:i1], dtype=np.int32)


def select_active_nonms_valleys(
    lg_flat: np.ndarray,
    nt_grid: int,
    np_grid: int,
    k_valleys: int,
    *,
    prev_sel_idx: np.ndarray | None = None,
    active_margin: float = 1.5,
) -> np.ndarray:
    """Adaptive Active-Set `noNMS` valley selector:
      1. Exact global minimum on unique periodic grid (`theta in [0, 2pi)`).
      2. Active valleys retained from step `k-1` if `L <= L_min + active_margin`.
      3. All `nms_radius=0` local minima (periodic in theta), lowest `L` first.
      4. Raw lowest unique remaining grid points up to `k_valleys`.
    Note: Line search ALWAYS evaluates exact `L_min` on the FULL grid!
    """
    grid = np.asarray(lg_flat, dtype=np.float64).reshape(nt_grid, np_grid)
    nt_per = nt_grid - 1
    u_flat = grid[:nt_per, :].ravel()
    n_u = u_flat.size
    k_eff = min(int(k_valleys), n_u)

    picked: list[int] = []
    used: set[int] = set()

    # 1. Exact global min
    g_idx = int(np.argmin(u_flat))
    l_min = float(u_flat[g_idx])
    picked.append(g_idx)
    used.add(g_idx)

    # 2. Warm active-set retention from step k-1 (only points still near floor)
    if prev_sel_idx is not None and len(picked) < k_eff:
        valid_prev = [int(idx) for idx in prev_sel_idx if 0 <= int(idx) < n_u and int(idx) not in used]
        valid_prev = [idx for idx in valid_prev if float(u_flat[idx]) <= l_min + active_margin]
        valid_prev.sort(key=lambda idx: float(u_flat[idx]))
        # Reserve at least half budget for fresh global local minima if needed
        keep_cap = max(1, (k_eff * 2) // 3)
        for idx in valid_prev[:keep_cap]:
            if len(picked) >= k_eff:
                break
            picked.append(idx)
            used.add(idx)

    # 3. All nms_radius=0 local minima (periodic in theta)
    local_mins: list[tuple[float, int]] = []
    for i in range(nt_per):
        for j in range(np_grid):
            v = float(grid[i, j])
            is_min = True
            for di in (-1, 0, 1):
                for dj in (-1, 0, 1):
                    if di == 0 and dj == 0:
                        continue
                    jj = j + dj
                    if 0 <= jj < np_grid and float(grid[(i + di) % nt_per, jj]) < v:
                        is_min = False
                        break
                if not is_min:
                    break
            if is_min:
                local_mins.append((v, i * np_grid + j))
    local_mins.sort(key=lambda x: x[0])

    for _, idx in local_mins:
        if len(picked) >= k_eff:
            break
        if idx not in used:
            picked.append(idx)
            used.add(idx)

    # 4. Raw lowest unique remaining grid points up to k_eff
    if len(picked) < k_eff:
        order = np.argsort(u_flat)
        for flat in order:
            if len(picked) >= k_eff:
                break
            idx = int(flat)
            if idx not in used:
                picked.append(idx)
                used.add(idx)

    assert len(picked) == k_eff, f"Expected {k_eff}, got {len(picked)}"
    return np.asarray(picked, dtype=np.int32)


def _solve_epigraph_lp_once(
    c_val: np.ndarray,
    J_c: np.ndarray,
    L_val: np.ndarray,
    J_L: np.ndarray,
    eff_scale: np.ndarray,
    trust: float,
    *,
    slack_pen: float,
    max_dL_trust: float,
    g_bulk: np.ndarray | None = None,
    beta_bulk: float = 0.0,
    min_t_pred: float | None = None,
    el_cur: float | None = None,
    el_target: float | None = None,
    g_el: np.ndarray | None = None,
    c_margin: float = 0.0,
    l1_reg: float = 1e-4,
    lp_trust_scale: float = 0.40,
) -> tuple[np.ndarray, float, float, str]:
    """Unified HiGHS Epigraph LP with optional coupled `+ beta_bulk * L_bulk`,
    hard `el >= el_target` continuation, trust-scaled `c_margin`, and tiny `L_1` stabilizer.

    Variables (length `2*n + 1 + mc`):
      `u_pos (n) >= 0`, `u_neg (n) >= 0` (`u = u_pos - u_neg`), `t (1)`, `s (mc) >= 0`.
    """
    mc, n = J_c.shape
    K = J_L.shape[0]
    u_cap = max(1e-8, float(trust) * float(lp_trust_scale))

    Gs = J_c * eff_scale[None, :]
    Ls = J_L * eff_scale[None, :]

    # Margin scaled softly by trust only for already-satisfied constraints
    c_rhs = -c_val.copy()
    if c_margin > 0.0:
        for j in range(mc):
            if c_val[j] < 0.0:
                shift = min(float(c_margin) * float(trust), 0.25 * (-float(c_val[j])))
                c_rhs[j] -= shift

    n_vars = 2 * n + 1 + mc
    c_obj = np.zeros(n_vars, dtype=np.float64)
    c_obj[:n] = float(l1_reg)
    c_obj[n : 2 * n] = float(l1_reg)
    c_obj[2 * n] = -1.0  # maximize t
    c_obj[2 * n + 1 :] = float(slack_pen)

    if g_bulk is not None and beta_bulk != 0.0:
        gb_s = np.asarray(g_bulk, dtype=np.float64) * eff_scale
        c_obj[:n] -= float(beta_bulk) * gb_s
        c_obj[n : 2 * n] += float(beta_bulk) * gb_s

    extra_rows = 1 if (el_cur is not None and el_target is not None and g_el is not None) else 0
    A_ub = np.zeros((mc + K + extra_rows, n_vars), dtype=np.float64)
    b_ub = np.zeros(mc + K + extra_rows, dtype=np.float64)

    # Constraint rows: Gs @ (u+ - u-) - s <= c_rhs
    A_ub[:mc, :n] = Gs
    A_ub[:mc, n : 2 * n] = -Gs
    A_ub[:mc, 2 * n + 1 :] = -np.eye(mc)
    b_ub[:mc] = c_rhs

    # Epigraph rows: -Ls @ (u+ - u-) + t <= L_val
    A_ub[mc : mc + K, :n] = -Ls
    A_ub[mc : mc + K, n : 2 * n] = Ls
    A_ub[mc : mc + K, 2 * n] = 1.0
    b_ub[mc : mc + K] = L_val

    # Optional hard elongation floor: g_el @ dx >= el_target - el_cur <=> -g_el_s @ u <= el_cur - el_target
    if extra_rows == 1:
        gel_s = np.asarray(g_el, dtype=np.float64) * eff_scale
        r = mc + K
        A_ub[r, :n] = -gel_s
        A_ub[r, n : 2 * n] = gel_s
        b_ub[r] = float(el_cur) - float(el_target)  # type: ignore[arg-type]

    t_min = float(np.min(L_val))
    t_lo = t_min - 5.0 if min_t_pred is None else float(min_t_pred)
    t_hi = max(t_lo + 1e-6, t_min + float(max_dL_trust))

    bounds = (
        [(0.0, u_cap)] * (2 * n)
        + [(t_lo, t_hi)]
        + [(0.0, None)] * mc
    )
    res = optimize.linprog(c_obj, A_ub=A_ub, b_ub=b_ub, bounds=bounds, method="highs")
    if not (res.success and np.all(np.isfinite(res.x))):
        # Retry without hard t_lo / el_target floor if strictly infeasible
        bounds_fb = [(0.0, u_cap)] * (2 * n) + [(t_min - 5.0, t_min + float(max_dL_trust))] + [(0.0, None)] * mc
        res = optimize.linprog(
            c_obj, A_ub=A_ub[: mc + K], b_ub=b_ub[: mc + K], bounds=bounds_fb, method="highs"
        )
        if not (res.success and np.all(np.isfinite(res.x))):
            raise RuntimeError(f"HiGHS Epigraph LP failed: {res.message}")
        tag = f"highs_lp_fb(u={u_cap:.2e})"
    else:
        tag = f"highs_lp(b={beta_bulk:.2f},u={u_cap:.2e})"

    u = res.x[:n] - res.x[n : 2 * n]
    dx = u * eff_scale
    t_pred = float(np.min(L_val + J_L @ dx))
    c_pred = float(np.max(np.maximum(0.0, c_val + J_c @ dx)))
    return dx, t_pred, c_pred, tag


def _solve_dual_qp_once(
    c_val: np.ndarray,
    J_c: np.ndarray,
    L_val: np.ndarray,
    J_L: np.ndarray,
    eff_scale: np.ndarray,
    trust: float,
    *,
    quad_reg: float,
    slack_pen: float,
    g_bulk: np.ndarray | None = None,
    beta_bulk: float = 0.0,
) -> tuple[np.ndarray, float, float, str] | None:
    """Optional warm-startable Dual-QP (`L_2` spherical trust, best for `K <= 64`)."""
    mc, _ = J_c.shape
    K = J_L.shape[0]
    Gs = J_c * eff_scale[None, :]
    Ls = J_L * eff_scale[None, :]
    A = np.vstack([Gs, -Ls])
    q_base = np.concatenate([-c_val, L_val])
    g_shift = -(float(beta_bulk) * np.asarray(g_bulk, dtype=np.float64) * eff_scale) if (g_bulk is not None and beta_bulk != 0.0) else None
    target_norm = float(trust) * 6.0

    def _dual(mu: float):
        inv_mu = 1.0 / mu
        H = (A @ A.T) * inv_mu
        H = 0.5 * (H + H.T) + 1e-13 * np.eye(H.shape[0])
        if g_shift is not None:
            q = q_base - (A @ g_shift) * inv_mu
        else:
            q = q_base

        def fun(y):
            Hy = H @ y
            return 0.5 * float(y @ Hy) + float(q @ y)

        def jac(y):
            return H @ y + q

        y0 = np.concatenate([np.zeros(mc), np.full(K, 1.0 / K)])
        bnds = [(0.0, float(slack_pen))] * mc + [(0.0, 1.0)] * K
        cons = {
            "type": "eq",
            "fun": lambda y: np.sum(y[mc:]) - 1.0,
            "jac": lambda y: np.concatenate([np.zeros(mc), np.ones(K)]),
        }
        res = optimize.minimize(
            fun, y0, jac=jac, method="SLSQP", bounds=bnds, constraints=[cons],
            options={"ftol": 1e-12, "maxiter": 250},
        )
        y = res.x
        u = -(A.T @ y) * inv_mu
        if g_shift is not None:
            u = u - g_shift * inv_mu
        return res.success, u

    gnorm_med = float(np.median(np.linalg.norm(Ls, axis=1))) + 1e-12
    mu = max(1e-6, float(quad_reg) * (gnorm_med ** 2))
    ok, u = _dual(mu)
    if not (ok and np.all(np.isfinite(u))):
        return None
    unorm = float(np.linalg.norm(u))
    tries = 0
    while unorm > target_norm and tries < 6:
        mu *= max(2.0, (unorm / target_norm) ** 1.2)
        ok2, u2 = _dual(mu)
        if not (ok2 and np.all(np.isfinite(u2))):
            break
        u, unorm = u2, float(np.linalg.norm(u2))
        tries += 1
    u_linf = float(np.max(np.abs(u)))
    if u_linf > trust * 2.5:
        u = u * ((trust * 2.5) / u_linf)
    dx = u * eff_scale
    t_pred = float(np.min(L_val + J_L @ dx))
    c_pred = float(np.max(np.maximum(0.0, c_val + J_c @ dx)))
    return dx, t_pred, c_pred, f"qp(mu={mu:.2e},|u|={unorm:.2f})"


def solve_sobolev_epigraph_step(
    c_val: np.ndarray,
    J_c: np.ndarray,
    L_val: np.ndarray,
    J_L: np.ndarray,
    base_scale: np.ndarray,
    mn_w: np.ndarray,
    hi_mask: np.ndarray,
    trust: float,
    *,
    solver: str = "highs",
    quad_reg: float = 0.020,
    slack_pen: float = 4500.0,
    max_dL_trust: float = 0.80,
    hi_curv_cap: float = 0.55,
    g_bulk: np.ndarray | None = None,
    beta_bulk: float = 0.0,
    min_t_pred: float | None = None,
    el_cur: float | None = None,
    el_target: float | None = None,
    g_el: np.ndarray | None = None,
    c_margin: float = 0.0,
    lp_trust_scale: float = 0.40,
    l1_reg: float = 1e-4,
) -> tuple[np.ndarray, float, float, str, float, float]:
    """Outer `hi_damp` Sobolev loop wrapping HiGHS Epigraph LP (default, ~0.06s) or Dual-QP."""
    hi_damp = 1.0
    dx = np.zeros_like(base_scale)
    t_pred = float(np.min(L_val))
    c_pred = float(np.max(np.maximum(0.0, c_val)))
    mode_tag = ""
    hi_frac = 0.0
    for _ in range(5):
        eff_scale = base_scale.copy()
        if hi_damp < 1.0:
            eff_scale[hi_mask] *= hi_damp
        solved_qp = None
        if solver == "qp" and J_L.shape[0] <= 64:
            solved_qp = _solve_dual_qp_once(
                c_val, J_c, L_val, J_L, eff_scale, trust,
                quad_reg=quad_reg, slack_pen=slack_pen, g_bulk=g_bulk, beta_bulk=beta_bulk,
            )
        if solved_qp is not None:
            dx, t_pred, c_pred, mode_tag = solved_qp
        else:
            dx, t_pred, c_pred, mode_tag = _solve_epigraph_lp_once(
                c_val, J_c, L_val, J_L, eff_scale, trust,
                slack_pen=slack_pen, max_dL_trust=max_dL_trust,
                g_bulk=g_bulk, beta_bulk=beta_bulk, min_t_pred=min_t_pred,
                el_cur=el_cur, el_target=el_target, g_el=g_el,
                c_margin=c_margin, l1_reg=l1_reg, lp_trust_scale=lp_trust_scale,
            )
        hi_frac = curvature_hi_frac(dx, mn_w, hi_mask)
        if hi_frac <= hi_curv_cap or hi_damp <= 0.15:
            break
        hi_damp *= 0.65
    return dx, float(t_pred), float(c_pred), str(mode_tag), float(hi_frac), float(hi_damp)


def solve_minimax_feas_lp(
    c_val: np.ndarray,
    J_c: np.ndarray,
    base_scale: np.ndarray,
    mn_w: np.ndarray,
    hi_mask: np.ndarray,
    trust: float,
    *,
    sum_weight: float = 0.10,
    l1_reg: float = 1e-4,
    hi_curv_cap: float = 0.90,
    c_weights: np.ndarray | None = None,
    lp_trust_scale: float = 1.0,
) -> tuple[np.ndarray, float, float, str, float, float]:
    """Minimax-Feasibility HiGHS LP for `feas_recover` (`A < 7.0` rescue):

        min_{u, gamma>=0, s>=0}  gamma + sum_weight * sum(s) + l1_reg * ||u||_1
        s.t.  w_j * (c_j + Gs_j @ u) <= s_j <= gamma,   ||u||_inf <= trust * lp_trust_scale

    Immune to Heaviside lockouts and `mu *= 4` Levenberg-Marquardt collapse!
    """
    mc, n = J_c.shape
    w = np.ones(mc, dtype=np.float64) if c_weights is None else np.asarray(c_weights, dtype=np.float64)
    c_w = w * np.asarray(c_val, dtype=np.float64)
    J_w = w[:, None] * np.asarray(J_c, dtype=np.float64)
    u_cap = max(1e-8, float(trust) * float(lp_trust_scale))

    hi_damp = 1.0
    dx = np.zeros(n, dtype=np.float64)
    hi_frac = 0.0
    gamma_pred = float(np.max(np.maximum(0.0, c_w)))
    max_viol_pred = gamma_pred
    for _ in range(5):
        eff_scale = base_scale.copy()
        if hi_damp < 1.0:
            eff_scale[hi_mask] *= hi_damp
        Gs = J_w * eff_scale[None, :]
        # z = [u_pos (n), u_neg (n), gamma (1), s (mc)]
        n_vars = 2 * n + 1 + mc
        c_obj = np.zeros(n_vars, dtype=np.float64)
        c_obj[: 2 * n] = float(l1_reg)
        c_obj[2 * n] = 1.0
        c_obj[2 * n + 1 :] = float(sum_weight)

        # Row 0..mc-1: Gs @ (u+ - u-) - s <= -c_w
        # Row mc..2*mc-1: s_j - gamma <= 0
        A_ub = np.zeros((2 * mc, n_vars), dtype=np.float64)
        b_ub = np.zeros(2 * mc, dtype=np.float64)
        A_ub[:mc, :n] = Gs
        A_ub[:mc, n : 2 * n] = -Gs
        A_ub[:mc, 2 * n + 1 :] = -np.eye(mc)
        b_ub[:mc] = -c_w

        A_ub[mc:, 2 * n] = -1.0
        A_ub[mc:, 2 * n + 1 :] = np.eye(mc)
        b_ub[mc:] = 0.0

        bounds = [(0.0, u_cap)] * (2 * n) + [(0.0, None)] + [(0.0, None)] * mc
        res = optimize.linprog(c_obj, A_ub=A_ub, b_ub=b_ub, bounds=bounds, method="highs")
        if not (res.success and np.all(np.isfinite(res.x))):
            raise RuntimeError(f"Minimax-Feasibility HiGHS LP failed: {res.message}")
        u = res.x[:n] - res.x[n : 2 * n]
        dx = u * eff_scale
        gamma_pred = float(res.x[2 * n])
        max_viol_pred = float(np.max(np.maximum(0.0, c_val + J_c @ dx)))
        hi_frac = curvature_hi_frac(dx, mn_w, hi_mask)
        if hi_frac <= hi_curv_cap or hi_damp <= 0.15:
            break
        hi_damp *= 0.65

    return dx, gamma_pred, max_viol_pred, f"mmx_lp(g={gamma_pred:.4f},u={u_cap:.2e})", hi_frac, hi_damp


def solve_l2_minimax_feas_step(
    c_val: np.ndarray,
    J_c: np.ndarray,
    base_scale: np.ndarray,
    mn_w: np.ndarray,
    hi_mask: np.ndarray,
    trust: float,
    *,
    hi_curv_cap: float = 0.45,
    c_weights: np.ndarray | None = None,
    dom_gap: float = 0.0010,
    l2_trust_scale: float = 0.50,
) -> tuple[np.ndarray, float, float, str, float, float]:
    """Anti-cancellation L2 Minimax-Feasibility solver for `feas_recover` (R17 Patch B).

    Avoids the `-0.95` `cos(g_qi, g_mir)` nullspace cancellation that triggers `out_g -> out_f`
    gauge sign-flips on `W1_C6`:
      - Regime 1 (Dominant single violation `v[j1] - v[j2] > dom_gap` on physics rows `1..mc-1`):
        pure Sobolev-scaled L2 descent along `-g_{j1}` (zero mirror cancellation!).
      - Regime 2 (Balanced ridge `v[j1] - v[j2] <= dom_gap`):
        exact 6-var Dual L2-QP `min_{y>=0, sum(y)=1} 0.5/mu * ||Gs_w^T y||_2^2 - c_w^T y`
        with bisection on `mu` so `||u||_2 <= trust * l2_trust_scale`, cleanly exploiting `+dA`
        slack to drop both `mir` and `qi` simultaneously.
    """
    mc, n = J_c.shape
    c_arr = np.asarray(c_val, dtype=np.float64)
    J_arr = np.asarray(J_c, dtype=np.float64)
    w = np.ones(mc, dtype=np.float64) if c_weights is None else np.asarray(c_weights, dtype=np.float64)
    c_w = w * c_arr
    r_max = max(1e-8, float(trust) * float(l2_trust_scale))

    v_phys = np.maximum(0.0, c_arr[1:])
    order = np.argsort(v_phys)[::-1]
    j1 = int(order[0]) + 1
    j2 = int(order[1]) + 1 if order.size > 1 else j1
    gap = float(v_phys[j1 - 1] - (v_phys[j2 - 1] if order.size > 1 else 0.0))
    regime1 = (v_phys[j1 - 1] > 1e-6) and (gap > float(dom_gap))

    hi_damp = 1.0
    dx = np.zeros(n, dtype=np.float64)
    hi_frac = 0.0
    tag = "l2_mmx"
    gamma_pred = float(np.max(np.maximum(0.0, c_arr[1:])))
    max_viol_pred = gamma_pred

    for _ in range(5):
        eff_scale = base_scale.copy()
        if hi_damp < 1.0:
            eff_scale[hi_mask] *= hi_damp
        Gs = J_arr * eff_scale[None, :]
        if regime1:
            g1 = Gs[j1]
            gn = float(np.linalg.norm(g1))
            if gn > 1e-14:
                u_len = min(r_max, 1.5 * gap / gn)
                u = -(u_len / gn) * g1
            else:
                u = np.zeros(n, dtype=np.float64)
            tag = f"l2_gd(j={j1},r={float(np.linalg.norm(u)):.2e})"
        else:
            G_w = (w[:, None] * Gs)
            Gram = G_w @ G_w.T + 1e-14 * np.eye(mc)

            def _solve_dual_for_mu(mu_val: float) -> tuple[np.ndarray, np.ndarray]:
                y0 = np.zeros(mc, dtype=np.float64)
                y0[j1] = 1.0

                def _obj(y: np.ndarray) -> tuple[float, np.ndarray]:
                    Gy = Gram @ y
                    val = 0.5 / mu_val * float(y @ Gy) - float(c_w @ y)
                    grad = (1.0 / mu_val) * Gy - c_w
                    return val, grad

                res = optimize.minimize(
                    _obj,
                    y0,
                    jac=True,
                    method="SLSQP",
                    bounds=[(0.0, 1.0)] * mc,
                    constraints=[{"type": "eq", "fun": lambda y: float(np.sum(y) - 1.0), "jac": lambda y: np.ones(mc)}],
                    options={"ftol": 1e-12, "maxiter": 120},
                )
                y_opt = np.clip(res.x if res.success and np.all(np.isfinite(res.x)) else y0, 0.0, 1.0)
                s_y = float(np.sum(y_opt))
                if s_y > 1e-12:
                    y_opt /= s_y
                u_opt = -(1.0 / mu_val) * (G_w.T @ y_opt)
                return u_opt, y_opt

            # Bisect log(mu) so ||u(mu)||_2 <= r_max with maximal progress
            g_scale = max(float(np.max(np.linalg.norm(G_w, axis=1))), 1e-8)
            mu_lo = max(1e-6, 1e-3 * g_scale / r_max)
            mu_hi = max(10.0, 100.0 * g_scale / r_max)
            u_best, _ = _solve_dual_for_mu(mu_hi)
            for _bi in range(14):
                mu_mid = float(np.sqrt(mu_lo * mu_hi))
                u_mid, _ = _solve_dual_for_mu(mu_mid)
                un = float(np.linalg.norm(u_mid))
                if un <= r_max:
                    u_best = u_mid
                    mu_hi = mu_mid
                else:
                    mu_lo = mu_mid
            un = float(np.linalg.norm(u_best))
            if un > r_max and un > 1e-14:
                u_best = u_best * (r_max / un)
            u = u_best
            tag = f"l2_qp(mu={mu_hi:.1e},r={float(np.linalg.norm(u)):.2e})"

        dx = u * eff_scale
        c_new = c_arr + J_arr @ dx
        gamma_pred = float(np.max(np.maximum(0.0, c_new[1:])))
        max_viol_pred = float(np.max(np.maximum(0.0, c_new)))
        hi_frac = curvature_hi_frac(dx, mn_w, hi_mask)
        if hi_frac <= hi_curv_cap or hi_damp <= 0.15:
            break
        hi_damp *= 0.65

    return dx, gamma_pred, max_viol_pred, tag, hi_frac, hi_damp
