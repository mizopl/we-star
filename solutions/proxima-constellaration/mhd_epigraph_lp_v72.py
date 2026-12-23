#!/usr/bin/env python3
"""Sobolev-Stiffened (p=1) Epigraph QP/LP + 1-Step Fletcher Second-Order Correction (SOC) Stellarator Optimizer.

Implements drift-adaptive cold VMEC++ re-anchoring, flock-serialized cold confirmations,
signed epigraph margin continuation, Sobolev-weighted Fourier step regularization, and
zero-extra-adjoint Fletcher second-order manifold correction for ConStellaration mhd_stable and simple_to_build.
"""
from __future__ import annotations

import argparse
import contextlib
import fcntl
import gc
import json
import math
import os
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

os.environ.setdefault("OMP_NUM_THREADS", "1")
os.environ["OPENBLAS_NUM_THREADS"] = "1"
os.environ["MKL_NUM_THREADS"] = "1"
os.environ["VECLIB_MAXIMUM_THREADS"] = "1"
os.environ["JAX_PLATFORMS"] = "cpu"
os.environ["XLA_PYTHON_CLIENT_PREALLOCATE"] = "false"
os.environ["XLA_FLAGS"] = "--xla_cpu_multi_thread_eigen=false intra_op_parallelism_threads=1"

DEFAULT_PWL_KNOTS = (0.0, 0.005, 0.02, 0.05, 0.12, 0.25, 0.45, 0.70, 1.0)
R42_COLD_LOCK_PATH = os.environ.get("R44_COLD_LOCK_PATH", "/tmp/r43e_cold.lock")


@contextlib.contextmanager
def _cold_confirm_lock():
    lf = open(R42_COLD_LOCK_PATH, "a+")
    try:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)
        finally:
            lf.close()

R32_DIR = Path(__file__).resolve().parent
ROOT = Path(os.environ.get("PROXIMA_ROOT", str(Path(__file__).resolve().parent)))
for _p in (str(R32_DIR), str(ROOT)):
    if _p not in sys.path:
        sys.path.insert(0, _p)


def save_atomic(path: Path, data: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(data, indent=2))
    os.replace(tmp, path)


def _read_rss_tree_mib() -> float:
    try:
        pid = os.getpid()
        out = subprocess.check_output(["ps", "-eo", "pid,ppid,rss"], text=True)
        rows = []
        for ln in out.splitlines()[1:]:
            parts = ln.split()
            if len(parts) == 3:
                rows.append((int(parts[0]), int(parts[1]), int(parts[2])))
        kids = {pid}
        changed = True
        while changed:
            changed = False
            for p, pp, _ in rows:
                if pp in kids and p not in kids:
                    kids.add(p)
                    changed = True
        return round(sum(r for p, _, r in rows if p in kids) / 1024.0, 1)
    except Exception:
        return 0.0


def _read_rss_live_tree_mib() -> float:
    return _read_rss_tree_mib()


def _build_cut_rows(cliff_cuts: list[dict[str, Any]], x_cur: Any, eff_scale: Any, np_: Any, max_cuts: int = 16):
    """Half-space cliff cuts ported directly from run_r8_crown.py."""
    if not cliff_cuts or x_cur is None:
        return []
    rows = []
    for ct in cliff_cuts[-max_cuts:]:
        v = ct["x_fail"] - ct["x_anchor"]
        nv = float(np_.linalg.norm(v))
        if nv < 1e-11:
            continue
        v_hat = v / nv
        frac = float(ct.get("frac", 0.25))
        rhs_dx = frac * nv - float(np_.dot(v_hat, x_cur - ct["x_anchor"]))
        row_u = v_hat * eff_scale
        rs = max(float(np_.max(np_.abs(row_u))), 1e-12)
        rows.append((row_u / rs, rhs_dx / rs))
    return rows


def _rec_score(sc: dict[str, Any], rec_lqi_tgt: float, rec_fc_tgt: float, rec_mir_cap: float, rec_well_tgt: float) -> float:
    """Max normalized excess over REC targets (<=0 means fully recentered!)."""
    return float(max(
        (sc["log10_qi"] - rec_lqi_tgt) / 3.50,
        (sc["flux_comp_exact"] - rec_fc_tgt) / 0.90,
        (rec_well_tgt - sc["well"]) / 0.10,
        (sc["mirror_exact"] - rec_mir_cap) / 0.25,
    ))


def _rec_early_done(sc: dict[str, Any]) -> bool:
    """Zero-waste REC exit (R39): switch REC -> CLI immediately once recentered."""
    return bool(
        (sc["log10_qi"] <= -3.492 and sc["flux_comp_exact"] <= 0.885 and sc["well"] >= 0.0002)
        or (sc["feas_est"] <= 0.0025 and sc["flux_comp_exact"] <= 0.885 and sc["well"] >= 0.0002)
    )


def _canon_ij(am: list[int] | tuple[int, int], nt_per: int) -> tuple[int, int]:
    return (int(am[0]) % int(nt_per), int(am[1]))


def eval_l_grid_numpy(wout: Any, nfp: int, nt: int, np_: int, np_mod: Any) -> Any:
    """Exact constellaration==0.2.6 L_grad_B * nfp on (nt, np_) grid (copied cleanly)."""
    ns = int(wout.ns)
    ds = 1.0 / float(ns - 1)
    xm = np_mod.asarray(wout.xm, dtype=np_mod.float64)[:, None, None]
    xn = np_mod.asarray(wout.xn, dtype=np_mod.float64)[:, None, None]
    xm_nyq = np_mod.asarray(wout.xm_nyq, dtype=np_mod.float64)[:, None, None]
    xn_nyq = np_mod.asarray(wout.xn_nyq, dtype=np_mod.float64)[:, None, None]

    rmnc_all = np_mod.asarray(wout.rmnc, dtype=np_mod.float64).T
    zmns_all = np_mod.asarray(wout.zmns, dtype=np_mod.float64).T
    gmnc_all = np_mod.asarray(wout.gmnc, dtype=np_mod.float64).T[1:, :]
    bmnc_all = np_mod.asarray(wout.bmnc, dtype=np_mod.float64).T[1:, :]
    bsupu_all = np_mod.asarray(wout.bsupumnc, dtype=np_mod.float64).T[1:, :]
    bsupv_all = np_mod.asarray(wout.bsupvmnc, dtype=np_mod.float64).T[1:, :]

    def _d_full(x):
        return ((11.0 / 6.0) * x[-1, :] - 3.0 * x[-2, :] + 1.5 * x[-3, :] - (1.0 / 3.0) * x[-4, :]) / ds

    def _d_half(x):
        dn = (1.5 * x[-1, :] - 2.0 * x[-2, :] + 0.5 * x[-3, :]) / ds
        dn1 = (x[-1, :] - x[-3, :]) / (2.0 * ds)
        dn2 = (x[-2, :] - x[-4, :]) / (2.0 * ds)
        return 1.75 * dn - dn1 + 0.25 * dn2

    def _v_half(x):
        return 1.75 * x[-1, :] - x[-2, :] + 0.25 * x[-3, :]

    rm = rmnc_all[-1, :][:, None, None]
    zm = zmns_all[-1, :][:, None, None]
    drm = _d_full(rmnc_all)[:, None, None]
    dzm = _d_full(zmns_all)[:, None, None]
    gm = _v_half(gmnc_all)[:, None, None]
    bm = _v_half(bmnc_all)[:, None, None]
    bu = _v_half(bsupu_all)[:, None, None]
    bv = _v_half(bsupv_all)[:, None, None]
    dbu = _d_half(bsupu_all)[:, None, None]
    dbv = _d_half(bsupv_all)[:, None, None]
    amin = float(wout.Aminor_p)

    theta = np_mod.linspace(0.0, 2.0 * np_mod.pi, int(nt))
    phi = np_mod.linspace(0.0, np_mod.pi / int(nfp), int(np_))
    T, P = np_mod.meshgrid(theta, phi, indexing="ij")
    ang = xm * T[None, :, :] - xn * P[None, :, :]
    ca, sa = np_mod.cos(ang), np_mod.sin(ang)
    ang_n = xm_nyq * T[None, :, :] - xn_nyq * P[None, :, :]
    cn, sn = np_mod.cos(ang_n), np_mod.sin(ang_n)

    R = np_mod.sum(rm * ca, axis=0)
    dR_t = np_mod.sum(rm * xm * (-sa), axis=0)
    dR_p = np_mod.sum(rm * xn * sa, axis=0)
    d2R_tt = np_mod.sum(rm * xm * xm * (-ca), axis=0)
    d2R_tp = np_mod.sum(rm * xm * xn * ca, axis=0)
    d2R_pp = np_mod.sum(rm * xn * xn * (-ca), axis=0)
    dZ_t = np_mod.sum(zm * xm * ca, axis=0)
    dZ_p = np_mod.sum(zm * (-xn) * ca, axis=0)
    d2Z_tt = np_mod.sum(zm * xm * xm * (-sa), axis=0)
    d2Z_tp = np_mod.sum(zm * xm * xn * sa, axis=0)
    d2Z_pp = np_mod.sum(zm * xn * xn * (-sa), axis=0)
    dR_s = np_mod.sum(drm * ca, axis=0)
    dZ_s = np_mod.sum(dzm * sa, axis=0)
    d2R_st = np_mod.sum(drm * xm * (-sa), axis=0)
    d2R_sp = np_mod.sum(drm * xn * sa, axis=0)
    d2Z_st = np_mod.sum(dzm * xm * ca, axis=0)
    d2Z_sp = np_mod.sum(dzm * (-xn) * ca, axis=0)

    B = np_mod.sum(bm * cn, axis=0)
    sg = np_mod.sum(gm * cn, axis=0)
    Bt = np_mod.sum(bu * cn, axis=0)
    Bp = np_mod.sum(bv * cn, axis=0)
    dBt_t = np_mod.sum(bu * xm_nyq * (-sn), axis=0)
    dBp_t = np_mod.sum(bv * xm_nyq * (-sn), axis=0)
    dBt_p = np_mod.sum(bu * xn_nyq * sn, axis=0)
    dBp_p = np_mod.sum(bv * xn_nyq * sn, axis=0)
    dBt_s = np_mod.sum(dbu * cn, axis=0)
    dBp_s = np_mod.sum(dbv * cn, axis=0)

    cp, sp = np_mod.cos(P), np_mod.sin(P)
    gs_R = -dZ_t * R / sg
    gs_phi = (dR_p * dZ_t - dR_t * dZ_p) / sg
    gs_Z = dR_t * R / sg
    gs_X, gs_Y = gs_R * cp - gs_phi * sp, gs_R * sp + gs_phi * cp
    gt_R = dZ_s * R / sg
    gt_phi = (dR_s * dZ_p - dR_p * dZ_s) / sg
    gt_Z = -dR_s * R / sg
    gt_X, gt_Y = gt_R * cp - gt_phi * sp, gt_R * sp + gt_phi * cp
    gp_X, gp_Y = -sp / R, cp / R

    dBX_s = dBt_s * dR_t * cp + Bt * d2R_st * cp + dBp_s * dR_p * cp + Bp * d2R_sp * cp - dBp_s * R * sp - Bp * dR_s * sp
    dBX_t = dBt_t * dR_t * cp + Bt * d2R_tt * cp + dBp_t * dR_p * cp + Bp * d2R_tp * cp - dBp_t * R * sp - Bp * dR_t * sp
    dBX_p = dBt_p * dR_t * cp + Bt * d2R_tp * cp - Bt * dR_t * sp + dBp_p * dR_p * cp + Bp * d2R_pp * cp - Bp * dR_p * sp - dBp_p * R * sp - Bp * dR_p * sp - Bp * R * cp
    dBY_s = dBt_s * dR_t * sp + Bt * d2R_st * sp + dBp_s * dR_p * sp + Bp * d2R_sp * sp + dBp_s * R * cp + Bp * dR_s * cp
    dBY_t = dBt_t * dR_t * sp + Bt * d2R_tt * sp + dBp_t * dR_p * sp + Bp * d2R_tp * sp + dBp_t * R * cp + Bp * dR_t * cp
    dBY_p = dBt_p * dR_t * sp + Bt * d2R_tp * sp + Bt * dR_t * cp + dBp_p * dR_p * sp + Bp * d2R_pp * sp + Bp * dR_p * cp + dBp_p * R * cp + Bp * dR_p * cp - Bp * R * sp
    dBZ_s = dBt_s * dZ_t + Bt * d2Z_st + dBp_s * dZ_p + Bp * d2Z_sp
    dBZ_t = dBt_t * dZ_t + Bt * d2Z_tt + dBp_t * dZ_p + Bp * d2Z_tp
    dBZ_p = dBt_p * dZ_t + Bt * d2Z_tp + dBp_p * dZ_p + Bp * d2Z_pp

    gB_XX = dBX_s * gs_X + dBX_t * gt_X + dBX_p * gp_X
    gB_XY = dBX_s * gs_Y + dBX_t * gt_Y + dBX_p * gp_Y
    gB_XZ = dBX_s * gs_Z + dBX_t * gt_Z
    gB_YX = dBY_s * gs_X + dBY_t * gt_X + dBY_p * gp_X
    gB_YY = dBY_s * gs_Y + dBY_t * gt_Y + dBY_p * gp_Y
    gB_YZ = dBY_s * gs_Z + dBY_t * gt_Z
    gB_ZX = dBZ_s * gs_X + dBZ_t * gt_X + dBZ_p * gp_X
    gB_ZY = dBZ_s * gs_Y + dBZ_t * gt_Y + dBZ_p * gp_Y
    gB_ZZ = dBZ_s * gs_Z + dBZ_t * gt_Z
    norm2 = (
        gB_XX ** 2 + gB_XY ** 2 + gB_XZ ** 2
        + gB_YX ** 2 + gB_YY ** 2 + gB_YZ ** 2
        + gB_ZX ** 2 + gB_ZY ** 2 + gB_ZZ ** 2
    )
    return (B * np_mod.sqrt(2.0 / norm2) / amin) * int(nfp)


def select_lowest_k_unique(lg_2d: Any, nfp: int, K: int, np_: Any):
    nt, np_g = lg_2d.shape
    nt_per = nt - 1
    thetas = np_.linspace(0.0, 2.0 * np_.pi, nt)
    phis = np_.linspace(0.0, np_.pi / int(nfp), np_g)
    grid = lg_2d[:nt_per, :]
    flat_ord = np_.argsort(grid.ravel())[: min(K, grid.size)]
    th_l, ph_l, lv_l, ij_l = [], [], [], []
    for fi in flat_ord:
        i, j = divmod(int(fi), np_g)
        th_l.append(float(thetas[i]))
        ph_l.append(float(phis[j]))
        lv_l.append(float(grid[i, j]))
        ij_l.append((i, j))
    return (
        np_.asarray(th_l, dtype=np_.float64),
        np_.asarray(ph_l, dtype=np_.float64),
        np_.asarray(lv_l, dtype=np_.float64),
        ij_l,
    )


def select_B_extrema_unique(bm_last2: Any, xm_nyq: Any, xn_nyq: Any, nfp: int, K_hi: int, K_lo: int, nt: int, np_g: int, np_: Any):
    nt_per = nt - 1
    thetas = np_.linspace(0.0, 2.0 * np_.pi, nt)
    phis = np_.linspace(0.0, np_.pi / int(nfp), np_g)
    T, P = np_.meshgrid(thetas[:nt_per], phis, indexing="ij")
    ang = xm_nyq[:, None, None] * T[None] - xn_nyq[:, None, None] * P[None]
    b_edge = 1.5 * bm_last2[:, -1] - 0.5 * bm_last2[:, -2]
    B = np_.tensordot(b_edge, np_.cos(ang), axes=([0], [0]))
    flat = B.ravel()
    ord_lo = np_.argsort(flat)[: min(K_lo, flat.size)]
    ord_hi = np_.argsort(flat)[::-1][: min(K_hi, flat.size)]

    def _pack(ords):
        th_l, ph_l, bv_l = [], [], []
        for fi in ords:
            i, j = divmod(int(fi), np_g)
            th_l.append(float(thetas[i]))
            ph_l.append(float(phis[j]))
            bv_l.append(float(flat[fi]))
        return np_.asarray(th_l, dtype=np_.float64), np_.asarray(ph_l, dtype=np_.float64), np_.asarray(bv_l, dtype=np_.float64)

    return (*_pack(ord_hi), *_pack(ord_lo))


def _pick_distinct_extrema_grid(f2d: Any, nfp: int, k_hi: int, k_lo: int, np_: Any, min_da: int = 1, min_dp: int = 4):
    n_fl, n_tp = f2d.shape
    al_grid = np_.linspace(0.0, 2.0 * np_.pi, n_fl)
    ph_grid = np_.linspace(0.0, 1.0, n_tp) * (2.0 * np_.pi / nfp)
    f_flat = f2d.ravel()

    def _pick(order, limit):
        pts = []
        for fi in order:
            ia, ip = divmod(int(fi), n_tp)
            if all(min(abs(ia - a2), n_fl - abs(ia - a2)) >= min_da or min(abs(ip - p2), n_tp - abs(ip - p2)) >= min_dp for a2, p2, _ in pts):
                pts.append((ia, ip, float(f_flat[fi])))
            if len(pts) >= limit:
                break
        while len(pts) < limit:
            pts.append(pts[-1])
        al_out = np_.asarray([al_grid[a] for a, _, _ in pts], dtype=np_.float64)
        ph_out = np_.asarray([ph_grid[p] for _, p, _ in pts], dtype=np_.float64)
        bv_out = np_.asarray([v for _, _, v in pts], dtype=np_.float64)
        return al_out, ph_out, bv_out, pts

    al_hi, ph_hi, bv_hi, hi_meta = _pick(np_.argsort(f_flat)[::-1], k_hi)
    al_lo, ph_lo, bv_lo, lo_meta = _pick(np_.argsort(f_flat), k_lo)
    return al_hi, ph_hi, bv_hi, al_lo, ph_lo, bv_lo, hi_meta, lo_meta


def make_mhd_epigraph_post_vjp(
    template: Any,
    modes: dict[str, Any],
    nfp: int,
    mp_v: int,
    nt_v: int,
    ns_orig: int,
    mirror_fn: Any,
    fc_fn: Any,
    stk: dict[str, Any],
    *,
    qi_softmax_temp: float = 0.001,
    qi_sigmoid_temp: float = 0.002,
):
    """Build exact convex MHD epigraph post-VJP bundle:
      - decomp_cons_epi: outputs (6 + K_qh + K_ql) geometry cotangent rows:
          0: A/10, 1: -iota_nfp/0.25, 2: lqi_fixed_ext/3.5, 3: mir/0.25, 4: fc_sm/0.9, 5: -well/0.1,
          6..6+K_qh-1: B_booz at peak pts, 6+K_qh..end: B_booz at valley pts
      - decomp_L_tp: exact L_grad_B at arbitrary (th_sel, ph_sel)
      - decomp_B_tp: exact edge |B| at arbitrary (th_b, ph_b)
      - qi_field_75_fn, qi_c_fn, qi_plan, lqi_exact_45_fn
    """
    jax, jnp, np_ = stk["jax"], stk["jnp"], stk["np"]
    autodiff_wout = stk["autodiff_wout"]
    E = stk["E"]
    from booz_xform_jax.jax_api import BoozerConfig, booz_xform_jax_impl, prepare_booz_xform_plan
    sizes_aw = autodiff_wout._sizes(template, ns=ns_orig)
    kernels_aw = autodiff_wout._kernels(sizes_aw)

    def profiles_for_phi(phi_val: float):
        tpl_p = template.model_copy(update={'phiedge': float(phi_val)})
        return autodiff_wout._profiles(tpl_p, sizes_aw, None)

    mboz = max(6 * mp_v, 2)
    nboz = max(2 * nt_v - 1, 0)
    plan = prepare_booz_xform_plan(
        nfp=nfp, asym=False,
        xm=modes["xm"].tolist(), xn=modes["xn"].tolist(),
        xm_nyq=modes["xm_nyq"].tolist(), xn_nyq=modes["xn_nyq"].tolist(),
        config=BoozerConfig(mboz=mboz, nboz=nboz, trig_f32=False),
    )
    ma = {k: jnp.asarray(v) for k, v in modes.items()}
    s_full = np_.linspace(0.0, 1.0, ns_orig)
    s_half = (s_full[1:] + s_full[:-1]) / 2.0
    rho_last2 = jnp.asarray(np_.sqrt(s_full[-2:]))
    rh_last = jnp.asarray(np_.sqrt(s_half[-1:]))
    odd = ma["xm"] % 2 != 0
    sel_z = jnp.asarray([0], dtype=jnp.int32)

    n_fl, n_tp, n_fc, n_out = 45, 301, 161, 601
    x = jnp.linspace(0.0, 1.0, n_tp)
    levels = jnp.linspace(0.0, 1.0, n_fc)
    output_x = jnp.linspace(0.0, 1.0, n_out)
    al45 = jnp.linspace(0.0, 2.0 * np_.pi, n_fl)
    ph301 = x * (2.0 * np_.pi / nfp)
    al75 = jnp.linspace(0.0, 2.0 * np_.pi, 75)
    ph601 = jnp.linspace(0.0, 1.0, 601) * (2.0 * np_.pi / nfp)
    dx_t = x[1] - x[0]
    midpoints = (x[:-1] + x[1:]) / 2.0
    index = jnp.arange(n_tp)
    shuffled_field = jnp.concatenate((levels[::-1], levels[1:]))

    xm_j = jnp.asarray(modes["xm"], dtype=jnp.float64)
    xn_j = jnp.asarray(modes["xn"], dtype=jnp.float64)
    xmn_j = jnp.asarray(modes["xm_nyq"], dtype=jnp.float64)
    xnn_j = jnp.asarray(modes["xn_nyq"], dtype=jnp.float64)
    w_full_d = jnp.asarray([-1.0 / 3.0, 1.5, -3.0, 11.0 / 6.0])
    w_half_v = jnp.asarray([0.25, -1.0, 7.0 / 4.0])
    w_half_d = jnp.asarray([-1.0 / 8.0, 11.0 / 8.0, -27.0 / 8.0, 17.0 / 8.0])
    ds = 1.0 / float(ns_orig - 1)

    def _hl(c):
        c2 = c[:, -2:].T
        r = c2 / rho_last2[:, None]
        return jnp.where(odd, 0.5 * (r[0] + r[1]) * rh_last[0], 0.5 * (c2[0] + c2[1]))[None, :]

    def _booz_core(bm, bsu, bsv, iot, lmn, rm, zm, dp):
        out = booz_xform_jax_impl(
            rmnc=_hl(rm), zmns=_hl(zm), lmns=lmn.T[-1:], bmnc=bm.T[-1:],
            bsubumnc=bsu.T[-1:], bsubvmnc=bsv.T[-1:], iota=iot[-1:],
            xm=ma["xm"], xn=ma["xn"], xm_nyq=ma["xm_nyq"], xn_nyq=ma["xn_nyq"],
            constants=dp.constants, grids=dp.grids, surface_indices=sel_z, plan=dp, magnetic_only=True,
        )
        axis_harm = bm[1, 1] if nt_v > 0 else 0.0
        start = jnp.where(axis_harm < 0.0, jnp.pi / nfp, 0.0)
        return out["ixm_b"], out["ixn_b"], out["bmnc_b"][0], out["iota_b"][0], start

    def _eval_field_grid(bm, bsu, bsv, iot, lmn, rm, zm, dp, al_a, ph_a):
        xb, nb, bb, ib, st = _booz_core(bm, bsu, bsv, iot, lmn, rm, zm, dp)
        po = al_a[:, None] * xb
        to = ph_a[:, None] * (ib * xb - nb) - st * nb
        return (jnp.cos(po) * bb) @ jnp.cos(to).T - (jnp.sin(po) * bb) @ jnp.sin(to).T

    def _well_res_fixed(field, f_min_ext, f_max_ext, sm_t=0.001, sg_t=0.002):
        field = (field - f_min_ext) / jnp.maximum(f_max_ext - f_min_ext, 1e-12)
        bottom = jnp.min(field, axis=-1, keepdims=True)
        minimum_weights = jax.nn.softmax(-(field - bottom) / sm_t, axis=-1)
        centers = minimum_weights @ x

        def squash(line, low, center):
            left_side = x <= center
            absent = jnp.full_like(line, -jnp.inf)
            left_max = jnp.argmax(jax.lax.select(left_side, line, absent))
            right_max = jnp.argmax(jax.lax.select(left_side, absent, line))
            left_peak, right_peak = line[left_max], line[right_max]
            left = jax.lax.associative_scan(jnp.minimum, jnp.where(index < left_max, left_peak, line))
            right = jax.lax.associative_scan(jnp.minimum, jnp.where(index > right_max, right_peak, line), reverse=True)
            left = (left - low) / jnp.maximum(left_peak - low, 1e-6)
            right = (right - low) / jnp.maximum(right_peak - low, 1e-6)
            return jnp.where(left_side, left, right)

        stretched = jax.vmap(squash)(field, bottom[:, 0], centers)
        sq = (field - stretched) ** 2
        change = (sq[:, :-1] + sq[:, 1:]).mean(axis=-1) / 2.0
        weights = 1.0 / (change + 1e-6)
        weights = weights / jnp.sum(weights)
        split = jax.nn.sigmoid((centers[:, None] - midpoints) / (0.5 * dx_t))
        mid_field = (stretched[:, :-1] + stretched[:, 1:]) / 2.0

        def bounces(level):
            above = jax.nn.sigmoid((mid_field - level) / sg_t)
            return dx_t * jnp.sum(above * split, axis=-1), 1.0 - dx_t * jnp.sum(above * (1.0 - split), axis=-1)

        left, right = jax.lax.map(bounces, levels, batch_size=16)
        left = left.at[0].set(centers).at[-1].set(0.0)
        right = right.at[0].set(centers).at[-1].set(1.0)
        half_width = ((right - left) @ weights) / 2.0
        half_width = (1.0 - 1e-6) * half_width + 0.5e-6 * levels
        midpoint = (right + left) / 2.0
        limits = (1.0 - 1e-6) * jnp.diff(half_width)[:, None]

        def keep_nested(outer, pair):
            center, limit = pair
            inner = jnp.clip(center, outer - limit, outer + limit)
            return inner, inner

        _, inner = jax.lax.scan(keep_nested, midpoint[-1], (midpoint[:-1], limits), reverse=True)
        midpoint = jnp.concatenate((inner, midpoint[-1:]))
        left = midpoint - half_width[:, None]
        right = midpoint + half_width[:, None]
        shuffled_x = jnp.concatenate((left[::-1], right[1:]), axis=0).T
        target = jax.vmap(lambda g: jnp.interp(output_x, g, shuffled_field))(shuffled_x)
        original = jax.vmap(lambda ln: jnp.interp(output_x, x, ln))(field)
        return jnp.log10(jnp.maximum(jnp.mean((target - original) ** 2), 1e-18))

    def _extract_used_mhd(gg: Any, profiles_cur: Any):
        w = autodiff_wout._wout_quantities(sizes_aw, profiles_cur, kernels_aw, gg, None, None)
        return (
            w["aspect"],             # 0
            w["iotaf"][-1],          # 1
            w["bmnc"],               # 2
            w["bsubumnc"],           # 3
            w["bsubvmnc"],           # 4
            w["iotas"],              # 5
            w["lmns"],               # 6
            w["rmnc"],               # 7
            w["zmns"],               # 8
            w["gmnc"],               # 9
            w["bsubsmns"],           # 10
            w["pres"],               # 11
            w["phi"][-1],            # 12
            w["phipf"][-1],          # 13
            w["Aminor_p"],           # 14
            w["bsupumnc"][:, -4:],   # 15
            w["bsupvmnc"][:, -4:],   # 16
        )

    def _pack_l_bar_mhd(zero_u, rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b):
        return (
            zero_u[0], zero_u[1], zero_u[2].at[:, -4:].set(bm_b), zero_u[3], zero_u[4], zero_u[5], zero_u[6],
            zero_u[7].at[:, -4:].set(rm_b), zero_u[8].at[:, -4:].set(zm_b), zero_u[9].at[:, -4:].set(gm_b),
            zero_u[10], zero_u[11], zero_u[12], zero_u[13], am_b, bu_b, bv_b,
        )

    def _l_at_tp(sub, th_sel, ph_sel):
        rm_l, zm_l, gm_l, bm_l, bu_l, bv_l, am = sub
        ang = xm_j[:, None] * th_sel[None, :] - xn_j[:, None] * ph_sel[None, :]
        cos_a, sin_a = jnp.cos(ang), jnp.sin(ang)
        ang_n = xmn_j[:, None] * th_sel[None, :] - xnn_j[:, None] * ph_sel[None, :]
        cos_n, sin_n = jnp.cos(ang_n), jnp.sin(ang_n)
        cos_phi, sin_phi = jnp.cos(ph_sel), jnp.sin(ph_sel)

        rm, zm = rm_l[:, -1], zm_l[:, -1]
        drm, dzm = (rm_l @ w_full_d) / ds, (zm_l @ w_full_d) / ds
        gm, bm = gm_l[:, -3:] @ w_half_v, bm_l[:, -3:] @ w_half_v
        bu, bv = bu_l[:, -3:] @ w_half_v, bv_l[:, -3:] @ w_half_v
        dbu, dbv = (bu_l @ w_half_d) / ds, (bv_l @ w_half_d) / ds

        R = rm @ cos_a
        dR_t, dR_p = -(rm * xm_j) @ sin_a, (rm * xn_j) @ sin_a
        d2R_tt, d2R_tp, d2R_pp = -(rm * xm_j ** 2) @ cos_a, (rm * xm_j * xn_j) @ cos_a, -(rm * xn_j ** 2) @ cos_a
        dZ_t, dZ_p = (zm * xm_j) @ cos_a, -(zm * xn_j) @ cos_a
        d2Z_tt, d2Z_tp, d2Z_pp = -(zm * xm_j ** 2) @ sin_a, (zm * xm_j * xn_j) @ sin_a, -(zm * xn_j ** 2) @ sin_a
        dR_s, dZ_s = drm @ cos_a, dzm @ sin_a
        d2R_st, d2R_sp = -(drm * xm_j) @ sin_a, (drm * xn_j) @ sin_a
        d2Z_st, d2Z_sp = (dzm * xm_j) @ cos_a, -(dzm * xn_j) @ cos_a
        B, sg, Bt, Bp = bm @ cos_n, gm @ cos_n, bu @ cos_n, bv @ cos_n
        dBt_t, dBp_t = -(bu * xmn_j) @ sin_n, -(bv * xmn_j) @ sin_n
        dBt_p, dBp_p = (bu * xnn_j) @ sin_n, (bv * xnn_j) @ sin_n
        dBt_s, dBp_s = dbu @ cos_n, dbv @ cos_n

        gs_R, gs_phi, gs_Z = -dZ_t * R / sg, (dR_p * dZ_t - dR_t * dZ_p) / sg, dR_t * R / sg
        gs_X, gs_Y = gs_R * cos_phi - gs_phi * sin_phi, gs_R * sin_phi + gs_phi * cos_phi
        gt_R, gt_phi, gt_Z = dZ_s * R / sg, (dR_s * dZ_p - dR_p * dZ_s) / sg, -dR_s * R / sg
        gt_X, gt_Y = gt_R * cos_phi - gt_phi * sin_phi, gt_R * sin_phi + gt_phi * cos_phi
        gp_X, gp_Y = -sin_phi / R, cos_phi / R

        dBX_s = dBt_s * dR_t * cos_phi + Bt * d2R_st * cos_phi + dBp_s * dR_p * cos_phi + Bp * d2R_sp * cos_phi - dBp_s * R * sin_phi - Bp * dR_s * sin_phi
        dBX_t = dBt_t * dR_t * cos_phi + Bt * d2R_tt * cos_phi + dBp_t * dR_p * cos_phi + Bp * d2R_tp * cos_phi - dBp_t * R * sin_phi - Bp * dR_t * sin_phi
        dBX_p = dBt_p * dR_t * cos_phi + Bt * d2R_tp * cos_phi - Bt * dR_t * sin_phi + dBp_p * dR_p * cos_phi + Bp * d2R_pp * cos_phi - Bp * dR_p * sin_phi - dBp_p * R * sin_phi - Bp * dR_p * sin_phi - Bp * R * cos_phi
        dBY_s = dBt_s * dR_t * sin_phi + Bt * d2R_st * sin_phi + dBp_s * dR_p * sin_phi + Bp * d2R_sp * sin_phi + dBp_s * R * cos_phi + Bp * dR_s * cos_phi
        dBY_t = dBt_t * dR_t * sin_phi + Bt * d2R_tt * sin_phi + dBp_t * dR_p * sin_phi + Bp * d2R_tp * sin_phi + dBp_t * R * cos_phi + Bp * dR_t * cos_phi
        dBY_p = dBt_p * dR_t * sin_phi + Bt * d2R_tp * sin_phi + Bt * dR_t * cos_phi + dBp_p * dR_p * sin_phi + Bp * d2R_pp * sin_phi + Bp * dR_p * cos_phi + dBp_p * R * cos_phi + Bp * dR_p * cos_phi - Bp * R * sin_phi
        dBZ_s = dBt_s * dZ_t + Bt * d2Z_st + dBp_s * dZ_p + Bp * d2Z_sp
        dBZ_t = dBt_t * dZ_t + Bt * d2Z_tt + dBp_t * dZ_p + Bp * d2Z_tp
        dBZ_p = dBt_p * dZ_t + Bt * d2Z_tp + dBp_p * dZ_p + Bp * d2Z_pp

        gB_XX = dBX_s * gs_X + dBX_t * gt_X + dBX_p * gp_X
        gB_XY = dBX_s * gs_Y + dBX_t * gt_Y + dBX_p * gp_Y
        gB_XZ = dBX_s * gs_Z + dBX_t * gt_Z
        gB_YX = dBY_s * gs_X + dBY_t * gt_X + dBY_p * gp_X
        gB_YY = dBY_s * gs_Y + dBY_t * gt_Y + dBY_p * gp_Y
        gB_YZ = dBY_s * gs_Z + dBY_t * gt_Z
        gB_ZX = dBZ_s * gs_X + dBZ_t * gt_X + dBZ_p * gp_X
        gB_ZY = dBZ_s * gs_Y + dBZ_t * gt_Y + dBZ_p * gp_Y
        gB_ZZ = dBZ_s * gs_Z + dBZ_t * gt_Z
        norm2 = gB_XX ** 2 + gB_XY ** 2 + gB_XZ ** 2 + gB_YX ** 2 + gB_YY ** 2 + gB_YZ ** 2 + gB_ZX ** 2 + gB_ZY ** 2 + gB_ZZ ** 2
        return (B * jnp.sqrt(2.0 / norm2) / am) * nfp

    @jax.jit
    def qi_field_45_fn(wq, dp):
        return _eval_field_grid(wq["bmnc"], wq["bsubumnc"], wq["bsubvmnc"], wq["iotas"], wq["lmns"], wq["rmnc"], wq["zmns"], dp, al45, ph301)

    @jax.jit
    def qi_field_75_fn(wq, dp):
        return _eval_field_grid(wq["bmnc"], wq["bsubumnc"], wq["bsubvmnc"], wq["iotas"], wq["lmns"], wq["rmnc"], wq["zmns"], dp, al75, ph601)

    @jax.jit
    def lqi_exact_45_fn(wq, dp):
        f45 = _eval_field_grid(wq["bmnc"], wq["bsubumnc"], wq["bsubvmnc"], wq["iotas"], wq["lmns"], wq["rmnc"], wq["zmns"], dp, al45, ph301)
        return _well_res_fixed(f45, jnp.min(f45), jnp.max(f45), 0.001, 0.002)

    @jax.jit
    def qi_c_fn(wq, dp):
        f45 = _eval_field_grid(wq["bmnc"], wq["bsubumnc"], wq["bsubvmnc"], wq["iotas"], wq["lmns"], wq["rmnc"], wq["zmns"], dp, al45, ph301)
        fmin0, fmax0 = jnp.min(f45), jnp.max(f45)
        c_min, c_max = jax.grad(_well_res_fixed, argnums=(1, 2))(f45, fmin0, fmax0, qi_softmax_temp, qi_sigmoid_temp)
        return fmin0, fmax0, c_min, c_max

    @jax.jit
    def _decomp_cons_epi(geom, profiles_cur, targets, fmin_fix, fmax_fix, al_pts, ph_pts, dp):
        u, u_vjp = jax.vjp(lambda gg: _extract_used_mhd(gg, profiles_cur), geom)
        (
            _asp, iota_end, bmnc, bsubu, bsubv, iotas, lmns, rmnc, zmns,
            gmnc, bsubs, pres, phi_end, phipf_end, amin, bu_4, bv_4,
        ) = u
        zero_u = jax.tree.map(jnp.zeros_like, u)

        g0 = (jnp.asarray(1.0 / 10.0, dtype=jnp.float64),) + zero_u[1:]
        d_iota = jax.grad(lambda ie: (targets[1] - jnp.abs(ie / nfp)) / 0.25)(iota_end)
        g1 = zero_u[:1] + (d_iota,) + zero_u[2:]

        @jax.checkpoint
        def _qi_fix_used(bm, bsu, bsv, iot, lmn, rm, zm):
            f45 = _eval_field_grid(bm, bsu, bsv, iot, lmn, rm, zm, dp, al45, ph301)
            return (_well_res_fixed(f45, fmin_fix, fmax_fix, qi_softmax_temp, qi_sigmoid_temp) - targets[2]) / 3.5

        dq = jax.grad(_qi_fix_used, argnums=(0, 1, 2, 3, 4, 5, 6))(bmnc, bsubu, bsubv, iotas, lmns, rmnc, zmns)
        g2 = (zero_u[0], zero_u[1]) + dq + zero_u[9:]

        d_mir = jax.grad(lambda bm: (mirror_fn(bm, temperature=0.0) - targets[3]) / 0.25)(bmnc)
        g3 = zero_u[:2] + (d_mir,) + zero_u[3:]

        @jax.checkpoint
        def _fc_used(bm, bsu, bsv, iot, lmn, rm, zm, gm, bss, pr, phi_e, phipf_e, am):
            f = fc_fn({
                "bmnc": bm, "bsubumnc": bsu, "bsubvmnc": bsv,
                "iotas": iot, "lmns": lmn, "rmnc": rm, "zmns": zm,
                "gmnc": gm, "bsubsmns": bss, "pres": pr,
                "phi": jnp.atleast_1d(phi_e), "phipf": jnp.atleast_1d(phipf_e),
                "Aminor_p": am,
            })
            return (f - targets[4]) / 0.9

        df = jax.grad(_fc_used, argnums=tuple(range(13)))(
            bmnc, bsubu, bsubv, iotas, lmns, rmnc, zmns,
            gmnc, bsubs, pres, phi_end, phipf_end, amin,
        )
        g4 = (zero_u[0], zero_u[1]) + df + (zero_u[15], zero_u[16])

        d_well = jax.grad(lambda gm: (targets[5] - E.vacuum_well_jax(gm)) / 0.1)(gmnc)
        g5 = zero_u[:9] + (d_well,) + zero_u[10:]

        cons_bars = [u_vjp(g)[0] for g in (g0, g1, g2, g3, g4, g5)]
        cons_geom = jax.tree.map(lambda *xs: jnp.stack(xs, axis=0), *cons_bars)

        def _booz_pts(bm, bsu, bsv, iot, lmn, rm, zm):
            xb, nb, bb, ib, st = _booz_core(bm, bsu, bsv, iot, lmn, rm, zm, dp)
            po = al_pts[:, None] * xb
            to = ph_pts[:, None] * (ib * xb - nb) - st * nb
            return jnp.sum(bb[None, :] * (jnp.cos(po) * jnp.cos(to) - jnp.sin(po) * jnp.sin(to)), axis=-1)

        _, b_vjp = jax.vjp(_booz_pts, bmnc, bsubu, bsubv, iotas, lmns, rmnc, zmns)
        eye_q = jnp.eye(al_pts.shape[0], dtype=jnp.float64)

        def _one_q(e_row):
            gq = b_vjp(e_row)
            return u_vjp((zero_u[0], zero_u[1]) + gq + zero_u[9:])[0]

        q_geom = jax.lax.map(_one_q, eye_q, batch_size=1)
        return jax.tree.map(lambda a, b: jnp.concatenate([a, b], axis=0), cons_geom, q_geom)

    @jax.jit
    def _decomp_L(geom, profiles_cur, th_sel, ph_sel):
        u, u_vjp = jax.vjp(lambda gg: _extract_used_mhd(gg, profiles_cur), geom)
        zero_u = jax.tree.map(jnp.zeros_like, u)
        w_sub = (u[7][:, -4:], u[8][:, -4:], u[9][:, -4:], u[2][:, -4:], u[15], u[16], u[14])
        vals, l_vjp = jax.vjp(lambda sub: _l_at_tp(sub, th_sel, ph_sel), w_sub)
        eye_k = jnp.eye(th_sel.shape[0], dtype=jnp.float64)

        def _one_l(e_row):
            (rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b), = l_vjp(e_row)
            return u_vjp(_pack_l_bar_mhd(zero_u, rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b))[0]

        return vals, jax.lax.map(_one_l, eye_k, batch_size=1)

    @jax.jit
    def _decomp_B(geom, profiles_cur, th_b, ph_b):
        def _extract_bm2(gg):
            return autodiff_wout._wout_quantities(sizes_aw, profiles_cur, kernels_aw, gg, None, None)["bmnc"][:, -2:]
        bm2, bm_vjp = jax.vjp(_extract_bm2, geom)
        ang_n = xmn_j[:, None] * th_b[None, :] - xnn_j[:, None] * ph_b[None, :]
        cos_n = jnp.cos(ang_n)
        b_edge = 1.5 * bm2[:, -1] - 0.5 * bm2[:, -2]
        vals = b_edge @ cos_n

        def _one_b(k):
            db = cos_n[:, k]
            return bm_vjp(jnp.stack([-0.5 * db, 1.5 * db], axis=1))[0]

        return vals, jax.lax.map(_one_b, jnp.arange(th_b.shape[0]), batch_size=1)

    return _decomp_cons_epi, _decomp_L, _decomp_B, qi_field_45_fn, qi_field_75_fn, qi_c_fn, plan, lqi_exact_45_fn, profiles_for_phi


def implicit_vjps_pull(model: Any, geometry_bars: Any, factorization: Any, ad_mod: Any, np_: Any):
    """Exact single-threaded batched BLAS-3 implicit VJP with always_fix_m1_gauge pullback."""
    gb = np_.asarray(geometry_bars, dtype=np_.float64).reshape(-1, np_.shape(geometry_bars)[-1])
    M = int(gb.shape[0])
    ns = int(model.ns)
    n_state = int(np_.asarray(model.get_state()).size)

    t0 = time.perf_counter()
    S_bar = np_.empty((n_state, M), dtype=np_.float64, order="F")
    for j in range(M):
        S_bar[:, j] = np_.asarray(model.geometry_state_vjp(gb[j, 2 * ns :], gb[j, ns : 2 * ns]), dtype=np_.float64)
    t_gsv = time.perf_counter() - t0

    interior = factorization.interior
    prescribed = factorization.prescribed
    gauge = factorization.gauge

    t1 = time.perf_counter()
    X_int = factorization.matrix.solve(S_bar[interior, :])
    t_sol = time.perf_counter() - t1

    t2 = time.perf_counter()
    bnd_pull = []
    max_rel_res = 0.0
    embedded = np_.zeros(n_state, dtype=np_.float64)
    full_state_bar = np_.zeros(n_state, dtype=np_.float64)
    for j in range(M):
        embedded.fill(0.0)
        embedded[interior] = X_int[:, j]
        transposed = np_.asarray(model.exact_hessian_vector_product_transpose(embedded), dtype=np_.float64)
        res_num = float(np_.linalg.norm(transposed[interior] - S_bar[interior, j]))
        res_den = max(float(np_.linalg.norm(S_bar[interior, j])), 1.0e-300)
        rel_res = res_num / res_den
        max_rel_res = max(max_rel_res, rel_res)
        if rel_res > 1.0e-5:
            raise RuntimeError(f"Implicit adjoint residual failed row {j}: rel_res={rel_res:.3e}")
        full_state_bar.fill(0.0)
        full_state_bar[prescribed] = S_bar[prescribed, j] - transposed[prescribed]
        pulled = ad_mod._pull_gauge_back_to_boundary(model, full_state_bar, gauge)
        bnd_pull.append(ad_mod._boundary_from_state_vjp(model, pulled))
    t_ht = time.perf_counter() - t2
    return np_.stack(bnd_pull), {"t_gsv": round(t_gsv, 2), "t_sol": round(t_sol, 2), "t_ht": round(t_ht, 2), "max_rel_res": max_rel_res}


def _mhd_pred_for_dx(
    dx_v: Any,
    alpha: float,
    *,
    sc_cur: dict[str, Any],
    J_c: Any,
    qi_epi: dict[str, Any],
    L26_val: Any,
    J_L26: Any,
    bv_hi: Any,
    J_Bhi: Any,
    bv_lo: Any,
    J_Blo: Any,
    np_: Any,
) -> dict[str, float]:
    """Exact linearized/epigraph predictions at x + alpha * dx_v for mhd_stable."""
    a = float(alpha)
    adx = a * dx_v
    b_hi0, b_lo0 = float(np_.max(bv_hi)), float(np_.min(bv_lo))
    p_bhi = float(np_.max(bv_hi + J_Bhi @ adx))
    p_blo = float(np_.min(bv_lo + J_Blo @ adx))
    p_dmir = (p_bhi - p_blo) / (p_bhi + p_blo) - (b_hi0 - b_lo0) / (b_hi0 + b_lo0)
    p_dlqi = float((J_c[2] @ adx) * 3.50)
    if qi_epi.get("q_hi_epi"):
        pqh = float(np_.max(qi_epi["bv_hi"] + qi_epi["J_hi"] @ adx))
        p_dlqi += float(qi_epi["c_max"] * (pqh - qi_epi["fmax0"]))
    elif qi_epi["J_hi"].shape[0] > 0 and math.isfinite(qi_epi["c_max"]):
        p_dlqi += float(qi_epi["c_max"] * (qi_epi["J_hi"][0] @ adx))
    if qi_epi.get("q_lo_epi"):
        ql_vals = qi_epi["bv_lo"] + qi_epi["J_lo"] @ adx
        pql = float(np_.max(ql_vals)) if qi_epi.get("q_lo_upper") else float(np_.min(ql_vals))
        p_dlqi += float(qi_epi["c_min"] * (pql - qi_epi["fmin0"]))
    elif qi_epi["J_lo"].shape[0] > 0 and math.isfinite(qi_epi["c_min"]):
        p_dlqi += float(qi_epi["c_min"] * (qi_epi["J_lo"][0] @ adx))
    return {
        "p_dA_a": float((J_c[0] @ adx) * 10.0),
        "p_diota_a": float(-(J_c[1] @ adx) * 0.25),
        "p_dlqi_a": p_dlqi,
        "p_dmir_a": float(p_dmir),
        "p_dfc_a": float((J_c[4] @ adx) * 0.90),
        "p_dwell_a": float(-(J_c[5] @ adx) * 0.10),
        "p_L26_a": float(np_.min(L26_val + J_L26 @ adx)),
    }


def compute_soc_shift_mhd(
    *,
    dx_1: Any,
    sc_0: dict[str, Any],
    sc_1: dict[str, Any],
    lg26_1: Any,
    lv26_0: Any,
    ij26_all: list[tuple[int, int]],
    J_L26: Any,
    J_c: Any,
    bv_hi: Any,
    J_Bhi: Any,
    bv_lo: Any,
    J_Blo: Any,
    qi_epi: dict[str, Any],
    np_: Any,
) -> dict[str, Any]:
    """Exact 1-Step Fletcher 2nd-order residual shift r_2 = f(x+dx1) - f(x) - J dx1 for mhd_stable."""
    ij = np_.asarray(ij26_all, dtype=np_.int32)
    lv26_1 = np_.asarray(lg26_1[ij[:, 0], ij[:, 1]], dtype=np_.float64)
    r_L26 = lv26_1 - (np_.asarray(lv26_0, dtype=np_.float64) + J_L26 @ dx_1)

    b_hi0, b_lo0 = float(np_.max(bv_hi)), float(np_.min(bv_lo))
    denom = (b_hi0 + b_lo0) ** 2
    a_hi = (2.0 * b_lo0 / denom) / 0.25
    a_lo = (-2.0 * b_hi0 / denom) / 0.25
    pbh_1 = float(np_.max(bv_hi + J_Bhi @ dx_1))
    pbl_1 = float(np_.min(bv_lo + J_Blo @ dx_1))
    pred_dmir_norm = a_hi * (pbh_1 - b_hi0) + a_lo * (pbl_1 - b_lo0)

    pred_dlqi_norm = float(J_c[2] @ dx_1)
    if qi_epi.get("q_hi_epi"):
        pqh_1 = float(np_.max(qi_epi["bv_hi"] + qi_epi["J_hi"] @ dx_1))
        pred_dlqi_norm += (float(qi_epi["c_max"]) / 3.50) * (pqh_1 - float(qi_epi["fmax0"]))
    elif qi_epi["J_hi"].shape[0] > 0 and math.isfinite(qi_epi["c_max"]):
        pred_dlqi_norm += (float(qi_epi["c_max"]) / 3.50) * float(qi_epi["J_hi"][0] @ dx_1)
    if qi_epi.get("q_lo_epi"):
        ql_vals_1 = qi_epi["bv_lo"] + qi_epi["J_lo"] @ dx_1
        pql_1 = float(np_.max(ql_vals_1)) if qi_epi.get("q_lo_upper") else float(np_.min(ql_vals_1))
        pred_dlqi_norm += (float(qi_epi["c_min"]) / 3.50) * (pql_1 - float(qi_epi["fmin0"]))
    elif qi_epi["J_lo"].shape[0] > 0 and math.isfinite(qi_epi["c_min"]):
        pred_dlqi_norm += (float(qi_epi["c_min"]) / 3.50) * float(qi_epi["J_lo"][0] @ dx_1)

    r_c_norm = np_.array([
        (sc_1["aspect"] - sc_0["aspect"]) / 10.0 - float(J_c[0] @ dx_1),
        (sc_0["iota_nfp"] - sc_1["iota_nfp"]) / 0.25 - float(J_c[1] @ dx_1),
        (sc_1["log10_qi"] - sc_0["log10_qi"]) / 3.50 - pred_dlqi_norm,
        (sc_1["mirror_exact"] - sc_0["mirror_exact"]) / 0.25 - pred_dmir_norm,
        (sc_1["flux_comp_exact"] - sc_0["flux_comp_exact"]) / 0.90 - float(J_c[4] @ dx_1),
        (sc_0["well"] - sc_1["well"]) / 0.10 - float(J_c[5] @ dx_1),
    ], dtype=np_.float64)

    return {
        "r_L26": r_L26,
        "r_c_norm": r_c_norm,
        "r_L_min": float(np_.min(r_L26)),
        "r_L_max": float(np_.max(r_L26)),
        "r_L_at_argmin": float(r_L26[int(np_.argmin(lv26_1))]),
        "r_A": float(r_c_norm[0] * 10.0),
        "r_iota": float(-r_c_norm[1] * 0.25),
        "r_lqi": float(r_c_norm[2] * 3.50),
        "r_mir": float(r_c_norm[3] * 0.25),
        "r_fc": float(r_c_norm[4] * 0.90),
        "r_well": float(-r_c_norm[5] * 0.10),
    }


def solve_sobolev_qp_pwl_mhd(
    *,
    sc_cur: dict[str, Any],
    tgt_vec: Any,
    cm_vec: Any,
    J_c: Any,
    qi_epi: dict[str, Any],
    L26_val: Any,
    J_L26: Any,
    L52_val: Any,
    J_L52: Any,
    l52_floor: float,
    bv_hi: Any,
    J_Bhi: Any,
    bv_lo: Any,
    J_Blo: Any,
    base_scale: Any,
    mn_w: Any,
    hi_mask: Any,
    lam: float,
    sob_p: int,
    mn_w_qp: Any = None,
    u_box: float,
    max_dL_trust: float,
    slack_pen: float,
    slack_pen_52: float,
    np_: Any,
    SS: Any,
    x_cur: Any = None,
    cliff_cuts: list[dict[str, Any]] | None = None,
    slack_pen_cliff: float = 50000.0,
    soc_shift: dict[str, Any] | None = None,
    knots: tuple[float, ...] = DEFAULT_PWL_KNOTS,
):
    """8-bin strictly-convex secant PWL Sobolev-QP (p=sob_p) in HiGHS for mhd_stable climb_L.

    Sobolev-QP objective:
      min -t + slack_pen*sum(s) + 0.5*lam*sum_j (mn_w[j]**sob_p)*u_j^2
    where u_j = dx_j / base_scale[j], v_j = u_j / u_box in [-1, 1], zero deadzone at 0.
    """
    from scipy import optimize, sparse as sp

    t0 = time.perf_counter()
    n = int(J_c.shape[1])
    K26, K52 = int(J_L26.shape[0]), int(J_L52.shape[0])
    Khi, Klo = int(J_Bhi.shape[0]), int(J_Blo.shape[0])

    r_c = soc_shift["r_c_norm"] if soc_shift is not None else np_.zeros(6, dtype=np_.float64)
    r_L = soc_shift["r_L26"] if soc_shift is not None else np_.zeros_like(L26_val)
    c_val = np_.array([
        (sc_cur["aspect"] - tgt_vec[0]) / 10.0,
        (tgt_vec[1] - sc_cur["iota_nfp"]) / 0.25,
        (sc_cur["log10_qi"] - tgt_vec[2]) / 3.50,
        (sc_cur["mirror_exact"] - tgt_vec[3]) / 0.25,
        (sc_cur["flux_comp_exact"] - tgt_vec[4]) / 0.90,
        (tgt_vec[5] - sc_cur["well"]) / 0.10,
    ], dtype=np_.float64)
    c_rhs = -(c_val + cm_vec + np_.asarray(r_c, dtype=np_.float64))
    L_eff = np_.asarray(L26_val, dtype=np_.float64) + np_.asarray(r_L, dtype=np_.float64)

    b_hi0, b_lo0 = float(np_.max(bv_hi)), float(np_.min(bv_lo))
    denom = (b_hi0 + b_lo0) ** 2
    a_hi = (2.0 * b_lo0 / denom) / 0.25
    a_lo = (-2.0 * b_hi0 / denom) / 0.25

    q_hi_epi = bool(qi_epi.get("q_hi_epi", qi_epi["use_epi"]))
    q_lo_epi = bool(qi_epi.get("q_lo_epi", qi_epi["use_epi"]))
    q_lo_upper = bool(qi_epi.get("q_lo_upper", False))
    c_max_s = float(qi_epi["c_max"]) / 3.50
    c_min_s = float(qi_epi["c_min"]) / 3.50
    q_hi0, q_lo0 = float(qi_epi["fmax0"]), float(qi_epi["fmin0"])
    qv_hi, J_Qhi = qi_epi["bv_hi"], qi_epi["J_hi"]
    qv_lo, J_Qlo = qi_epi["bv_lo"], qi_epi["J_lo"]
    Kq_hi = int(J_Qhi.shape[0]) if q_hi_epi else 0
    Kq_lo = int(J_Qlo.shape[0]) if q_lo_epi else 0

    eff_scale = base_scale * float(u_box)
    Gs = J_c * eff_scale[None, :]
    L26s = J_L26 * eff_scale[None, :]
    L52s = J_L52 * eff_scale[None, :] if K52 > 0 else None
    Bhs, Bls = J_Bhi * eff_scale[None, :], J_Blo * eff_scale[None, :]
    Qhs = J_Qhi * eff_scale[None, :] if J_Qhi.shape[0] > 0 else None
    Qls = J_Qlo * eff_scale[None, :] if J_Qlo.shape[0] > 0 else None
    cut_rows = _build_cut_rows(cliff_cuts or [], x_cur, eff_scale, np_)
    n_cuts = len(cut_rows)

    knots_arr = np_.asarray(knots, dtype=np_.float64)
    K = len(knots_arr) - 1
    widths = np_.diff(knots_arr)
    slopes = knots_arr[:-1] + knots_arr[1:]
    w_p = np_.asarray(mn_w if mn_w_qp is None else mn_w_qp, dtype=np_.float64) ** float(sob_p)
    quad_coeff = 0.5 * float(lam) * (float(u_box) ** 2) * w_p

    # Variables: [v(n), dp(K*n), dm(K*n), t(1), s(6), s52(1), bh(1), bl(1), (qh), (ql), sc(n_cuts)]
    idx_dp = n
    idx_dm = idx_dp + K * n
    idx_t = idx_dm + K * n
    o_t = 0
    o_s = 1
    o_s52 = o_s + 6
    o_bh = o_s52 + 1
    o_bl = o_bh + 1
    o_qh = (o_bl + 1) if q_hi_epi else -1
    o_ql = (o_bl + 1 + (1 if q_hi_epi else 0)) if q_lo_epi else -1
    o_sc = o_bl + 1 + (1 if q_hi_epi else 0) + (1 if q_lo_epi else 0)
    n_aux = o_sc + n_cuts
    n_vars = idx_t + n_aux

    c_obj = np_.zeros(n_vars, dtype=np_.float64)
    for k in range(K):
        ck = quad_coeff * float(slopes[k])
        c_obj[idx_dp + k * n : idx_dp + (k + 1) * n] = ck
        c_obj[idx_dm + k * n : idx_dm + (k + 1) * n] = ck
    c_obj[idx_t + o_t] = -1.0
    c_obj[idx_t + o_s : idx_t + o_s + 6] = float(slack_pen)
    c_obj[idx_t + o_s52] = float(slack_pen_52)
    if n_cuts > 0:
        c_obj[idx_t + o_sc : n_vars] = float(slack_pen_cliff)

    n_rows = 6 + Khi + Klo + Kq_hi + Kq_lo + K26 + K52 + n_cuts
    M_v = np_.zeros((n_rows, n), dtype=np_.float64)
    M_aux = np_.zeros((n_rows, n_aux), dtype=np_.float64)
    b_ub = np_.zeros(n_rows, dtype=np_.float64)
    rr = 0

    for j in (0, 1, 2, 4, 5):
        if j == 2:
            g2_row = Gs[2].copy()
            rhs2 = c_rhs[2]
            if q_hi_epi:
                M_aux[rr, o_qh] = c_max_s
                rhs2 += c_max_s * q_hi0
            elif Qhs is not None and math.isfinite(c_max_s):
                g2_row = g2_row + c_max_s * Qhs[0]
            if q_lo_epi:
                M_aux[rr, o_ql] = c_min_s
                rhs2 += c_min_s * q_lo0
            elif Qls is not None and math.isfinite(c_min_s):
                g2_row = g2_row + c_min_s * Qls[0]
            M_v[rr, :] = g2_row
            M_aux[rr, o_s + 2] = -1.0
            b_ub[rr] = rhs2
        else:
            M_v[rr, :] = Gs[j]
            M_aux[rr, o_s + j] = -1.0
            b_ub[rr] = c_rhs[j]
        rr += 1

    # Mirror convex |B| epigraph row (j = 3)
    M_aux[rr, o_bh] = a_hi
    M_aux[rr, o_bl] = a_lo
    M_aux[rr, o_s + 3] = -1.0
    b_ub[rr] = c_rhs[3] + a_hi * b_hi0 + a_lo * b_lo0
    rr += 1

    # Edge |B| epigraph rows
    M_v[rr : rr + Khi, :] = Bhs
    M_aux[rr : rr + Khi, o_bh] = -1.0
    b_ub[rr : rr + Khi] = -bv_hi
    rr += Khi
    M_v[rr : rr + Klo, :] = -Bls
    M_aux[rr : rr + Klo, o_bl] = 1.0
    b_ub[rr : rr + Klo] = bv_lo
    rr += Klo

    # Convex 45x301 Boozer QI epigraph rows
    if q_hi_epi:
        M_v[rr : rr + Kq_hi, :] = Qhs
        M_aux[rr : rr + Kq_hi, o_qh] = -1.0
        b_ub[rr : rr + Kq_hi] = -qv_hi
        rr += Kq_hi
    if q_lo_epi:
        if q_lo_upper:
            # c_min > 0: upper-epigraph guard q_lo >= Q_lo[i]
            M_v[rr : rr + Kq_lo, :] = Qls
            M_aux[rr : rr + Kq_lo, o_ql] = -1.0
            b_ub[rr : rr + Kq_lo] = -qv_lo
        else:
            # c_min < 0: lower-epigraph guard q_lo <= Q_lo[i]
            M_v[rr : rr + Kq_lo, :] = -Qls
            M_aux[rr : rr + Kq_lo, o_ql] = 1.0
            b_ub[rr : rr + Kq_lo] = qv_lo
        rr += Kq_lo

    # L_26 epigraph rows (with SOC shift r_L26!)
    M_v[rr : rr + K26, :] = -L26s
    M_aux[rr : rr + K26, o_t] = 1.0
    b_ub[rr : rr + K26] = L_eff
    rr += K26

    if K52 > 0:
        M_v[rr : rr + K52, :] = -L52s
        M_aux[rr : rr + K52, o_s52] = -1.0
        b_ub[rr : rr + K52] = L52_val - float(l52_floor)
        rr += K52

    for ci, (ru, rh) in enumerate(cut_rows):
        M_v[rr, :] = ru
        M_aux[rr, o_sc + ci] = -1.0
        b_ub[rr] = rh
        rr += 1

    A_ub = sp.hstack([sp.csc_matrix(M_v), sp.csc_matrix((n_rows, 2 * K * n)), sp.csc_matrix(M_aux)], format="csc")
    I_n = sp.eye(n, format="csc")
    A_eq = sp.hstack([I_n] + [-I_n] * K + [I_n] * K + [sp.csc_matrix((n, n_aux))], format="csc")
    b_eq = np_.zeros(n, dtype=np_.float64)

    t_min = float(np_.min(L_eff))
    bounds = (
        [(-1.0, 1.0)] * n
        + [(0.0, float(widths[k])) for k in range(K) for _ in range(n)]
        + [(0.0, float(widths[k])) for k in range(K) for _ in range(n)]
        + [(t_min - 5.0, t_min + float(max_dL_trust))]
        + [(0.0, None)] * 7
        + [(b_hi0 - 0.15, b_hi0 + 0.15), (b_lo0 - 0.15, b_lo0 + 0.15)]
        + ([(q_hi0 - 0.15, q_hi0 + 0.15)] if q_hi_epi else [])
        + ([(min(q_lo0, float(np_.min(qv_lo))) - 0.15, max(q_lo0, float(np_.max(qv_lo))) + 0.15)] if q_lo_epi else [])
        + [(0.0, None)] * n_cuts
    )
    res = optimize.linprog(c_obj, A_ub=A_ub, b_ub=b_ub, A_eq=A_eq, b_eq=b_eq, bounds=bounds, method="highs")
    if not (res.success and np_.all(np_.isfinite(res.x))):
        res = optimize.linprog(
            c_obj, A_ub=A_ub, b_ub=b_ub, A_eq=A_eq, b_eq=b_eq, bounds=bounds,
            method="highs", options={"presolve": "off"},
        )
    if not (res.success and np_.all(np_.isfinite(res.x))):
        raise RuntimeError(f"HiGHS Sobolev-QP failed: {res.message}")

    v = res.x[:n]
    dx = v * eff_scale
    u = v * float(u_box)
    hi_frac = float(SS.curvature_hi_frac(dx, mn_w, hi_mask))
    q_exact = float(0.5 * float(lam) * np_.sum(w_p * (u ** 2)))
    q_pwl = float(np_.dot(c_obj[idx_dp:idx_t], res.x[idx_dp:idx_t]))
    v_at_box = int(np_.sum(np_.abs(v) >= 0.99))
    u_l2 = float(np_.linalg.norm(u))
    u_l1 = float(np_.sum(np_.abs(u)))
    u_linf = float(np_.max(np_.abs(u)))
    dt_qp = time.perf_counter() - t0

    pd = _mhd_pred_for_dx(
        dx, 1.0, sc_cur=sc_cur, J_c=J_c, qi_epi=qi_epi,
        L26_val=L26_val, J_L26=J_L26, bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo, np_=np_,
    )
    pred_L26_eff = float(np_.min(L_eff + J_L26 @ dx))
    pred_L26_lin = float(pd["p_L26_a"])
    pred_L52 = float(np_.min(L52_val + J_L52 @ dx)) if K52 > 0 else float("nan")
    pred_viols = [
        (0.25 - (sc_cur["iota_nfp"] + pd["p_diota_a"])) / 0.25,
        ((sc_cur["log10_qi"] + pd["p_dlqi_a"]) + 3.50) / 3.50,
        ((sc_cur["mirror_exact"] + pd["p_dmir_a"]) - 0.25) / 0.25,
        ((sc_cur["flux_comp_exact"] + pd["p_dfc_a"]) - 0.90) / 0.90,
        (0.0 - (sc_cur["well"] + pd["p_dwell_a"])) / 0.10,
    ]
    pred_feas = max(0.0, max(pred_viols))
    soc_tag = "+SOC" if soc_shift is not None else ""
    tag = (
        f"sobQP_p{sob_p}{soc_tag}(lam={lam:.3g},box={u_box:.1e},K={K26}+{K52},Q={Kq_hi}+{Kq_lo},"
        f"cuts={n_cuts},u2={u_l2:.2e},uinf={u_linf:.2e},vbx={v_at_box},hi={hi_frac:.2f},{dt_qp:.2f}s)"
    )
    return {
        "dx": dx, "tag": tag, "kind": f"sob_qp_p{sob_p}",
        "l1_used": u_l1 / max(float(u_box), 1e-12), "hi_damp": 1.0,
        "lam": float(lam), "u_box": float(u_box), "sob_p": int(sob_p),
        "hi_frac": hi_frac, "v_at_box": v_at_box, "v_linf": float(np_.max(np_.abs(v))),
        "u_l2": u_l2, "u_l1": u_l1, "u_linf": u_linf,
        "q_exact": q_exact, "q_pwl": q_pwl, "dt_qp": round(dt_qp, 3),
        "pred_L26": pred_L26_eff if soc_shift is not None else pred_L26_lin,
        "pred_L26_lin": pred_L26_lin,
        "pred_L52": pred_L52, "pred_dA": pd["p_dA_a"],
        "pred_diota": pd["p_diota_a"], "pred_dlqi": pd["p_dlqi_a"],
        "pred_dmir": pd["p_dmir_a"], "pred_dfc": pd["p_dfc_a"],
        "pred_dwell": pd["p_dwell_a"], "pred_feas": pred_feas,
        "pred_viols": pred_viols,
        "slacks": [float(x) for x in res.x[idx_t + o_s : idx_t + o_s + 6]],
        "s_t": float(res.x[idx_t + o_t]), "s_L": 0.0,
        "soc": soc_shift is not None,
    }


def _solve_mhd_lp(
    *,
    mode: str,
    sc_cur: dict[str, Any],
    tgt_vec: Any,
    cm_vec: Any,
    J_c: Any,
    qi_epi: dict[str, Any],
    L26_val: Any,
    J_L26: Any,
    L52_val: Any,
    J_L52: Any,
    l52_floor: float,
    bv_hi: Any,
    J_Bhi: Any,
    bv_lo: Any,
    J_Blo: Any,
    base_scale: Any,
    mn_w: Any,
    hi_mask: Any,
    trust: float,
    b1_mult: float,
    L_floor: float,
    max_dL_trust: float,
    slack_pen: float,
    slack_pen_L: float,
    slack_pen_52: float,
    hi_curv_cap: float,
    l1_reg: float,
    sum_w: float,
    np_: Any,
    SS: Any,
    x_cur: Any = None,
    cliff_cuts: list[dict[str, Any]] | None = None,
    slack_pen_cliff: float = 50000.0,
):
    """Unified HiGHS convex Boozer epigraph LP for mhd_stable (climb_L / snap_feas / min_A).

    Constraint rows (6):
      0: (A - tgt_A) / 10.0
      1: (tgt_iota - iota_nfp) / 0.25
      2: (lqi - tgt_qi) / 3.5          [+ convex 75x601 Boozer epigraph!]
      3: (mir - tgt_mir) / 0.25        [+ convex 16+48 edge |B| epigraph!]
      4: (fc - tgt_fc) / 0.90
      5: (tgt_well - well) / 0.10
    """
    from scipy import optimize

    n = int(J_c.shape[1])
    K26, K52 = int(J_L26.shape[0]), int(J_L52.shape[0])
    Khi, Klo = int(J_Bhi.shape[0]), int(J_Blo.shape[0])

    # Current normalized constraint values vs tgt_vec
    c_val = np_.array([
        (sc_cur["aspect"] - tgt_vec[0]) / 10.0,
        (tgt_vec[1] - sc_cur["iota_nfp"]) / 0.25,
        (sc_cur["log10_qi"] - tgt_vec[2]) / 3.5,
        (sc_cur["mirror_exact"] - tgt_vec[3]) / 0.25,
        (sc_cur["flux_comp_exact"] - tgt_vec[4]) / 0.90,
        (tgt_vec[5] - sc_cur["well"]) / 0.10,
    ], dtype=np_.float64)
    c_rhs = -(c_val + cm_vec)

    b_hi0, b_lo0 = float(np_.max(bv_hi)), float(np_.min(bv_lo))
    denom = (b_hi0 + b_lo0) ** 2
    a_hi = (2.0 * b_lo0 / denom) / 0.25
    a_lo = (-2.0 * b_hi0 / denom) / 0.25

    q_hi_epi = bool(qi_epi.get("q_hi_epi", qi_epi["use_epi"]))
    q_lo_epi = bool(qi_epi.get("q_lo_epi", qi_epi["use_epi"]))
    q_lo_upper = bool(qi_epi.get("q_lo_upper", False))
    c_max_s = float(qi_epi["c_max"]) / 3.5
    c_min_s = float(qi_epi["c_min"]) / 3.5
    q_hi0, q_lo0 = float(qi_epi["fmax0"]), float(qi_epi["fmin0"])
    qv_hi, J_Qhi = qi_epi["bv_hi"], qi_epi["J_hi"]
    qv_lo, J_Qlo = qi_epi["bv_lo"], qi_epi["J_lo"]
    Kq_hi = int(J_Qhi.shape[0]) if q_hi_epi else 0
    Kq_lo = int(J_Qlo.shape[0]) if q_lo_epi else 0

    hi_damp = 1.0
    dx = np_.zeros(n, dtype=np_.float64)
    res = None
    tag = ""
    for _ in range(5):
        eff_scale = base_scale.copy()
        if hi_damp < 1.0:
            eff_scale[hi_mask] *= hi_damp
        Gs = J_c * eff_scale[None, :]
        L26s = J_L26 * eff_scale[None, :]
        L52s = J_L52 * eff_scale[None, :] if K52 > 0 else None
        Bhs, Bls = J_Bhi * eff_scale[None, :], J_Blo * eff_scale[None, :]
        Qhs = J_Qhi * eff_scale[None, :] if J_Qhi.shape[0] > 0 else None
        Qls = J_Qlo * eff_scale[None, :] if J_Qlo.shape[0] > 0 else None
        cut_rows = _build_cut_rows(cliff_cuts or [], x_cur, eff_scale, np_)
        n_cuts = len(cut_rows)

        idx_t = 2 * n          # L_min epigraph (climb_L) or s_feas minimax (snap_feas) or unused (min_A)
        idx_s = idx_t + 1      # 6 constraint slacks (0..5)
        idx_sL = idx_s + 6     # L_floor slack (snap_feas / min_A)
        idx_s52 = idx_sL + 1   # soft L_52 slack
        idx_bh = idx_s52 + 1
        idx_bl = idx_bh + 1
        idx_qh = (idx_bl + 1) if q_hi_epi else -1
        idx_ql = (idx_bl + 1 + (1 if q_hi_epi else 0)) if q_lo_epi else -1
        idx_sc = idx_bl + 1 + (1 if q_hi_epi else 0) + (1 if q_lo_epi else 0)
        n_vars = idx_sc + n_cuts

        c_obj = np_.zeros(n_vars, dtype=np_.float64)
        c_obj[: 2 * n] = float(l1_reg)
        if mode == "climb_L":
            c_obj[idx_t] = -1.0
            c_obj[idx_s : idx_s + 6] = float(slack_pen)
            c_obj[idx_sL] = 0.0
            c_obj[idx_s52] = float(slack_pen_52)
        elif mode == "snap_feas":
            c_obj[idx_t] = 1.0               # minimize minimax s_feas across constraints 1..5
            c_obj[idx_s] = 200.0             # A <= A_cap slack
            c_obj[idx_s + 1 : idx_s + 6] = float(sum_w)
            c_obj[idx_sL] = float(slack_pen_L)
            c_obj[idx_s52] = float(slack_pen_52)
        elif mode == "min_A":
            c_obj[:n] += 10.0 * Gs[0]        # minimize A!
            c_obj[n : 2 * n] -= 10.0 * Gs[0]
            c_obj[idx_s : idx_s + 6] = float(slack_pen)
            c_obj[idx_sL] = float(slack_pen_L)
            c_obj[idx_s52] = float(slack_pen_52)
        else:
            raise ValueError(f"Unknown mode={mode}")
        if n_cuts > 0:
            c_obj[idx_sc:n_vars] = float(slack_pen_cliff)

        n_minimax = 5 if mode == "snap_feas" else 0
        n_rows = 1 + 6 + n_minimax + Khi + Klo + Kq_hi + Kq_lo + K26 + K52 + n_cuts
        A_ub = np_.zeros((n_rows, n_vars), dtype=np_.float64)
        b_ub = np_.zeros(n_rows, dtype=np_.float64)
        u_cap = max(1e-8, float(trust))
        rr = 0

        # 1. L1-ball cap
        A_ub[rr, : 2 * n] = 1.0
        b_ub[rr] = float(b1_mult) * u_cap
        rr += 1

        # 2. Linear constraint rows j in (0, 1, 2, 4, 5)
        for j in (0, 1, 2, 4, 5):
            if j == 2:
                # Exact sign-generalized conservative Boozer decomposition (zero Goodharting for ALL signs of c_min, c_max!)
                g2_row = Gs[2].copy()
                rhs2 = c_rhs[2]
                if q_hi_epi:
                    A_ub[rr, idx_qh] = c_max_s
                    rhs2 += c_max_s * q_hi0
                elif Qhs is not None and math.isfinite(c_max_s):
                    g2_row = g2_row + c_max_s * Qhs[0]
                if q_lo_epi:
                    A_ub[rr, idx_ql] = c_min_s
                    rhs2 += c_min_s * q_lo0
                elif Qls is not None and math.isfinite(c_min_s):
                    g2_row = g2_row + c_min_s * Qls[0]
                A_ub[rr, :n] = g2_row
                A_ub[rr, n : 2 * n] = -g2_row
                A_ub[rr, idx_s + 2] = -1.0
                b_ub[rr] = rhs2
            else:
                A_ub[rr, :n] = Gs[j]
                A_ub[rr, n : 2 * n] = -Gs[j]
                A_ub[rr, idx_s + j] = -1.0
                b_ub[rr] = c_rhs[j]
            rr += 1

        # 3. Mirror ratio exact convex |B| epigraph row (j = 3)
        A_ub[rr, idx_bh] = a_hi
        A_ub[rr, idx_bl] = a_lo
        A_ub[rr, idx_s + 3] = -1.0
        b_ub[rr] = c_rhs[3] + a_hi * b_hi0 + a_lo * b_lo0
        rr += 1

        # 4. Minimax rows for snap_feas: s_j <= s_feas (j = 1..5)
        if mode == "snap_feas":
            for j in range(1, 6):
                A_ub[rr, idx_s + j] = 1.0
                A_ub[rr, idx_t] = -1.0
                b_ub[rr] = 0.0
                rr += 1

        # 5. Edge |B| epigraph rows (16 peaks + 48 valleys)
        A_ub[rr : rr + Khi, :n] = Bhs
        A_ub[rr : rr + Khi, n : 2 * n] = -Bhs
        A_ub[rr : rr + Khi, idx_bh] = -1.0
        b_ub[rr : rr + Khi] = -bv_hi
        rr += Khi
        A_ub[rr : rr + Klo, :n] = -Bls
        A_ub[rr : rr + Klo, n : 2 * n] = Bls
        A_ub[rr : rr + Klo, idx_bl] = 1.0
        b_ub[rr : rr + Klo] = bv_lo
        rr += Klo

        # 6. Convex 75x601 Boozer QI epigraph rows (only for convex sign terms!)
        if q_hi_epi:
            A_ub[rr : rr + Kq_hi, :n] = Qhs
            A_ub[rr : rr + Kq_hi, n : 2 * n] = -Qhs
            A_ub[rr : rr + Kq_hi, idx_qh] = -1.0
            b_ub[rr : rr + Kq_hi] = -qv_hi
            rr += Kq_hi
        if q_lo_epi:
            if q_lo_upper:
                # c_min > 0: upper-epigraph guard q_lo >= Q_lo[i]
                A_ub[rr : rr + Kq_lo, :n] = Qls
                A_ub[rr : rr + Kq_lo, n : 2 * n] = -Qls
                A_ub[rr : rr + Kq_lo, idx_ql] = -1.0
                b_ub[rr : rr + Kq_lo] = -qv_lo
            else:
                A_ub[rr : rr + Kq_lo, :n] = -Qls
                A_ub[rr : rr + Kq_lo, n : 2 * n] = Qls
                A_ub[rr : rr + Kq_lo, idx_ql] = 1.0
                b_ub[rr : rr + Kq_lo] = qv_lo
            rr += Kq_lo

        # 7. Exact L_grad_B epigraph / floor rows
        if mode == "climb_L":
            A_ub[rr : rr + K26, :n] = -L26s
            A_ub[rr : rr + K26, n : 2 * n] = L26s
            A_ub[rr : rr + K26, idx_t] = 1.0
            b_ub[rr : rr + K26] = L26_val
        else:
            A_ub[rr : rr + K26, :n] = -L26s
            A_ub[rr : rr + K26, n : 2 * n] = L26s
            A_ub[rr : rr + K26, idx_sL] = -1.0
            b_ub[rr : rr + K26] = L26_val - float(L_floor)
        rr += K26

        # 8. Optional soft L_52 guard
        if K52 > 0:
            A_ub[rr : rr + K52, :n] = -L52s
            A_ub[rr : rr + K52, n : 2 * n] = L52s
            A_ub[rr : rr + K52, idx_s52] = -1.0
            b_ub[rr : rr + K52] = L52_val - float(l52_floor)
            rr += K52

        # 9. Persisted cold-cliff half-space cuts
        for ci, (ru, rh) in enumerate(cut_rows):
            A_ub[rr, :n] = ru
            A_ub[rr, n : 2 * n] = -ru
            A_ub[rr, idx_sc + ci] = -1.0
            b_ub[rr] = rh
            rr += 1

        t_min = float(np_.min(L26_val))
        t_bounds = (t_min - 5.0, t_min + float(max_dL_trust)) if mode == "climb_L" else (0.0, None)
        bounds = (
            [(0.0, u_cap)] * (2 * n)
            + [t_bounds]
            + [(0.0, None)] * 8
            + [(b_hi0 - 0.15, b_hi0 + 0.15), (b_lo0 - 0.15, b_lo0 + 0.15)]
            + ([(q_hi0 - 0.15, q_hi0 + 0.15)] if q_hi_epi else [])
            + ([(min(q_lo0, float(np_.min(qv_lo))) - 0.15, max(q_lo0, float(np_.max(qv_lo))) + 0.15)] if q_lo_epi else [])
            + [(0.0, None)] * n_cuts
        )
        res = optimize.linprog(c_obj, A_ub=A_ub, b_ub=b_ub, bounds=bounds, method="highs")
        if not (res.success and np_.all(np_.isfinite(res.x))):
            res = optimize.linprog(c_obj, A_ub=A_ub, b_ub=b_ub, bounds=bounds, method="highs", options={"presolve": "off"})
        if not (res.success and np_.all(np_.isfinite(res.x))):
            raise RuntimeError(f"HiGHS MHD-epi LP failed ({mode}): {res.message}")
        u = res.x[:n] - res.x[n : 2 * n]
        l1_used = float(np_.sum(res.x[: 2 * n])) / u_cap
        dx = u * eff_scale
        hi_frac = SS.curvature_hi_frac(dx, mn_w, hi_mask)
        tag = f"mhd_{mode}(K={K26}+{K52},Q={Kq_hi}+{Kq_lo},cuts={n_cuts},B1={b1_mult:.0f},uL1={l1_used:.1f},u={u_cap:.2e},hd={hi_damp:.2f},qh={int(q_hi_epi)},ql={int(q_lo_epi)})"
        if hi_frac <= hi_curv_cap or hi_damp <= 0.15:
            break
        hi_damp *= 0.65

    assert res is not None
    pred_L26 = float(np_.min(L26_val + J_L26 @ dx))
    pred_L52 = float(np_.min(L52_val + J_L52 @ dx)) if K52 > 0 else float("nan")
    pred_bhi = float(np_.max(bv_hi + J_Bhi @ dx))
    pred_blo = float(np_.min(bv_lo + J_Blo @ dx))
    pred_dmir = (pred_bhi - pred_blo) / (pred_bhi + pred_blo) - (b_hi0 - b_lo0) / (b_hi0 + b_lo0)
    pred_dlqi = float((J_c[2] @ dx) * 3.5)
    if q_hi_epi:
        pqh = float(np_.max(qv_hi + J_Qhi @ dx))
        pred_dlqi += float(qi_epi["c_max"] * (pqh - q_hi0))
    elif J_Qhi.shape[0] > 0 and math.isfinite(qi_epi["c_max"]):
        pred_dlqi += float(qi_epi["c_max"] * (J_Qhi[0] @ dx))
    if q_lo_epi:
        ql_v_ = qv_lo + J_Qlo @ dx
        pql = float(np_.max(ql_v_)) if q_lo_upper else float(np_.min(ql_v_))
        pred_dlqi += float(qi_epi["c_min"] * (pql - q_lo0))
    elif J_Qlo.shape[0] > 0 and math.isfinite(qi_epi["c_min"]):
        pred_dlqi += float(qi_epi["c_min"] * (J_Qlo[0] @ dx))
    pred_dA = float((J_c[0] @ dx) * 10.0)
    pred_diota = float(-(J_c[1] @ dx) * 0.25)
    pred_dfc = float((J_c[4] @ dx) * 0.90)
    pred_dwell = float(-(J_c[5] @ dx) * 0.10)
    pred_viols = [
        (0.25 - (sc_cur["iota_nfp"] + pred_diota)) / 0.25,
        ((sc_cur["log10_qi"] + pred_dlqi) + 3.50) / 3.50,
        ((sc_cur["mirror_exact"] + pred_dmir) - 0.25) / 0.25,
        ((sc_cur["flux_comp_exact"] + pred_dfc) - 0.90) / 0.90,
        (0.0 - (sc_cur["well"] + pred_dwell)) / 0.10,
    ]
    pred_feas = max(0.0, max(pred_viols))
    return {
        "dx": dx, "tag": tag, "l1_used": l1_used, "hi_damp": hi_damp,
        "pred_L26": pred_L26, "pred_L52": pred_L52, "pred_dA": pred_dA,
        "pred_diota": pred_diota, "pred_dlqi": pred_dlqi, "pred_dmir": pred_dmir,
        "pred_dfc": pred_dfc, "pred_dwell": pred_dwell, "pred_feas": pred_feas,
        "pred_viols": pred_viols, "slacks": [float(x) for x in res.x[idx_s : idx_s + 6]],
        "s_t": float(res.x[idx_t]), "s_L": float(res.x[idx_sL]),
    }




def solve_recenter_lp_mhd_qi_epi(
    *,
    sc_cur: dict[str, Any],
    J_c: Any,
    qi_epi: dict[str, Any],
    L26_val: Any,
    J_L26: Any,
    L52_val: Any,
    J_L52: Any,
    l52_floor: float,
    bv_hi: Any,
    J_Bhi: Any,
    bv_lo: Any,
    J_Blo: Any,
    base_scale: Any,
    mn_w: Any,
    hi_mask: Any,
    trust: float,
    b1_mult: float,
    a_cap: float,
    max_dL_drop: float,
    lqi_target: float,
    fc_target: float,
    mir_cap: float,
    well_target: float,
    iota_floor: float,
    x_cur: Any,
    cliff_cuts: list[dict[str, Any]],
    l1_reg: float = 1e-4,
    sum_w: float = 0.45,
    slack_pen_L: float = 650.0,
    slack_pen_A: float = 2200.0,
    slack_pen_iot: float = 2200.0,
    slack_pen_52: float = 1.0,
    slack_pen_cliff: float = 50000.0,
    hi_curv_cap: float = 0.72,
    np_: Any,
    SS: Any,
):
    """MHD-stable convex Boozer epigraph REC LP (ported from run_r8_crown.py solve_recenter_lp_qi_epi).

    Trades <= max_dL_drop in L_26 to pull:
      - log10_qi -> <= lqi_target  (default -3.495)
      - fc       -> <= fc_target   (default 0.892)
      - well     -> >= well_target (default +0.0002)
    while keeping mirror COMPLETELY FREE up to mir_cap (default 0.248)!
    """
    from scipy import optimize

    n = int(J_c.shape[1])
    K26, K52 = int(J_L26.shape[0]), int(J_L52.shape[0])
    Khi, Klo = int(J_Bhi.shape[0]), int(J_Blo.shape[0])

    v_A = (sc_cur["aspect"] - float(a_cap)) / 10.0
    v_iot = (float(iota_floor) - sc_cur["iota_nfp"]) / 0.25
    v_lqi = (sc_cur["log10_qi"] - float(lqi_target)) / 3.50
    v_mir = (sc_cur["mirror_exact"] - float(mir_cap)) / 0.25
    v_fc = (sc_cur["flux_comp_exact"] - float(fc_target)) / 0.90
    v_well = (float(well_target) - sc_cur["well"]) / 0.10

    b_hi0, b_lo0 = float(np_.max(bv_hi)), float(np_.min(bv_lo))
    denom = (b_hi0 + b_lo0) ** 2
    a_hi = (2.0 * b_lo0 / denom) / 0.25
    a_lo = (-2.0 * b_hi0 / denom) / 0.25

    q_hi_epi = bool(qi_epi.get("q_hi_epi", qi_epi["use_epi"]))
    q_lo_epi = bool(qi_epi.get("q_lo_epi", qi_epi["use_epi"]))
    q_lo_upper = bool(qi_epi.get("q_lo_upper", False))
    c_max_s = float(qi_epi["c_max"]) / 3.50
    c_min_s = float(qi_epi["c_min"]) / 3.50
    q_hi0, q_lo0 = float(qi_epi["fmax0"]), float(qi_epi["fmin0"])
    qv_hi, J_Qhi = qi_epi["bv_hi"], qi_epi["J_hi"]
    qv_lo, J_Qlo = qi_epi["bv_lo"], qi_epi["J_lo"]
    Kq_hi = int(J_Qhi.shape[0]) if q_hi_epi else 0
    Kq_lo = int(J_Qlo.shape[0]) if q_lo_epi else 0
    l_floor = float(np_.min(L26_val)) - float(max_dL_drop)

    hi_damp = 1.0
    dx = np_.zeros(n, dtype=np_.float64)
    res = None
    tag = ""
    for _ in range(5):
        eff_scale = base_scale.copy()
        if hi_damp < 1.0:
            eff_scale[hi_mask] *= hi_damp
        Gs = J_c * eff_scale[None, :]
        L26s = J_L26 * eff_scale[None, :]
        L52s = J_L52 * eff_scale[None, :] if K52 > 0 else None
        Bhs, Bls = J_Bhi * eff_scale[None, :], J_Blo * eff_scale[None, :]
        Qhs = J_Qhi * eff_scale[None, :] if J_Qhi.shape[0] > 0 else None
        Qls = J_Qlo * eff_scale[None, :] if J_Qlo.shape[0] > 0 else None
        cut_rows = _build_cut_rows(cliff_cuts, x_cur, eff_scale, np_)
        n_cuts = len(cut_rows)

        idx_g = 2 * n
        idx_s = idx_g + 1       # 6 slacks: 0=A, 1=iot, 2=lqi, 3=mir, 4=fc, 5=well
        idx_sL = idx_s + 6
        idx_s52 = idx_sL + 1
        idx_bh = idx_s52 + 1
        idx_bl = idx_bh + 1
        idx_qh = (idx_bl + 1) if q_hi_epi else -1
        idx_ql = (idx_bl + 1 + (1 if q_hi_epi else 0)) if q_lo_epi else -1
        idx_sc = idx_bl + 1 + (1 if q_hi_epi else 0) + (1 if q_lo_epi else 0)
        n_vars = idx_sc + n_cuts

        c_obj = np_.zeros(n_vars, dtype=np_.float64)
        c_obj[: 2 * n] = float(l1_reg)
        c_obj[idx_g] = 1.0
        c_obj[idx_s + 0] = float(slack_pen_A)
        c_obj[idx_s + 1] = float(slack_pen_iot)
        c_obj[idx_s + 2] = float(sum_w)       # lqi
        c_obj[idx_s + 3] = 2000.0             # mir hard cap at 0.248 (FREE below 0.248!)
        c_obj[idx_s + 4] = float(sum_w)       # fc
        c_obj[idx_s + 5] = float(sum_w)       # well
        c_obj[idx_sL] = float(slack_pen_L)
        c_obj[idx_s52] = float(slack_pen_52)
        if n_cuts > 0:
            c_obj[idx_sc:n_vars] = float(slack_pen_cliff)

        n_rows = 1 + 6 + 4 + Khi + Klo + Kq_hi + Kq_lo + K26 + K52 + n_cuts
        A_ub = np_.zeros((n_rows, n_vars), dtype=np_.float64)
        b_ub = np_.zeros(n_rows, dtype=np_.float64)
        u_cap = max(1e-8, float(trust))
        rr = 0

        # 1. L1-ball cap
        A_ub[rr, : 2 * n] = 1.0
        b_ub[rr] = float(b1_mult) * u_cap
        rr += 1

        # 2. Constraint rows 0, 1, 2, 4, 5
        v_map = {0: v_A, 1: v_iot, 2: v_lqi, 4: v_fc, 5: v_well}
        for j in (0, 1, 2, 4, 5):
            if j == 2:
                g2_row = Gs[2].copy()
                rhs2 = -v_lqi
                if q_hi_epi:
                    A_ub[rr, idx_qh] = c_max_s
                    rhs2 += c_max_s * q_hi0
                elif Qhs is not None and math.isfinite(c_max_s):
                    g2_row = g2_row + c_max_s * Qhs[0]
                if q_lo_epi:
                    A_ub[rr, idx_ql] = c_min_s
                    rhs2 += c_min_s * q_lo0
                elif Qls is not None and math.isfinite(c_min_s):
                    g2_row = g2_row + c_min_s * Qls[0]
                A_ub[rr, :n] = g2_row
                A_ub[rr, n : 2 * n] = -g2_row
                A_ub[rr, idx_s + 2] = -1.0
                b_ub[rr] = rhs2
            else:
                A_ub[rr, :n] = Gs[j]
                A_ub[rr, n : 2 * n] = -Gs[j]
                A_ub[rr, idx_s + j] = -1.0
                b_ub[rr] = -v_map[j]
            rr += 1

        # 3. Mirror convex |B| epigraph row capped at mir_cap (FREE below 0.248!)
        A_ub[rr, idx_bh] = a_hi
        A_ub[rr, idx_bl] = a_lo
        A_ub[rr, idx_s + 3] = -1.0
        b_ub[rr] = -v_mir + a_hi * b_hi0 + a_lo * b_lo0
        rr += 1

        # 4. Minimax g >= s_j for j in (2=lqi, 3=mir_cap, 4=fc, 5=well)
        for j in (2, 3, 4, 5):
            A_ub[rr, idx_s + j] = 1.0
            A_ub[rr, idx_g] = -1.0
            b_ub[rr] = 0.0
            rr += 1

        # 5. Edge |B| epigraph rows
        A_ub[rr : rr + Khi, :n] = Bhs
        A_ub[rr : rr + Khi, n : 2 * n] = -Bhs
        A_ub[rr : rr + Khi, idx_bh] = -1.0
        b_ub[rr : rr + Khi] = -bv_hi
        rr += Khi
        A_ub[rr : rr + Klo, :n] = -Bls
        A_ub[rr : rr + Klo, n : 2 * n] = Bls
        A_ub[rr : rr + Klo, idx_bl] = 1.0
        b_ub[rr : rr + Klo] = bv_lo
        rr += Klo

        # 6. Convex 75x601 Boozer QI epigraph rows
        if q_hi_epi:
            A_ub[rr : rr + Kq_hi, :n] = Qhs
            A_ub[rr : rr + Kq_hi, n : 2 * n] = -Qhs
            A_ub[rr : rr + Kq_hi, idx_qh] = -1.0
            b_ub[rr : rr + Kq_hi] = -qv_hi
            rr += Kq_hi
        if q_lo_epi:
            if q_lo_upper:
                # c_min > 0: upper-epigraph guard q_lo >= Q_lo[i]
                A_ub[rr : rr + Kq_lo, :n] = Qls
                A_ub[rr : rr + Kq_lo, n : 2 * n] = -Qls
                A_ub[rr : rr + Kq_lo, idx_ql] = -1.0
                b_ub[rr : rr + Kq_lo] = -qv_lo
            else:
                A_ub[rr : rr + Kq_lo, :n] = -Qls
                A_ub[rr : rr + Kq_lo, n : 2 * n] = Qls
                A_ub[rr : rr + Kq_lo, idx_ql] = 1.0
                b_ub[rr : rr + Kq_lo] = qv_lo
            rr += Kq_lo

        # 7. Bounded L_26 floor (allow trading <= max_dL_drop)
        A_ub[rr : rr + K26, :n] = -L26s
        A_ub[rr : rr + K26, n : 2 * n] = L26s
        A_ub[rr : rr + K26, idx_sL] = -1.0
        b_ub[rr : rr + K26] = L26_val - l_floor
        rr += K26

        # 8. Soft L_52 guard
        if K52 > 0:
            A_ub[rr : rr + K52, :n] = -L52s
            A_ub[rr : rr + K52, n : 2 * n] = L52s
            A_ub[rr : rr + K52, idx_s52] = -1.0
            b_ub[rr : rr + K52] = L52_val - float(l52_floor)
            rr += K52

        # 9. Cliff cuts
        for ci, (ru, rh) in enumerate(cut_rows):
            A_ub[rr, :n] = ru
            A_ub[rr, n : 2 * n] = -ru
            A_ub[rr, idx_sc + ci] = -1.0
            b_ub[rr] = rh
            rr += 1

        bounds = (
            [(0.0, u_cap)] * (2 * n)
            + [(0.0, None)] * 9
            + [(b_hi0 - 0.15, b_hi0 + 0.15), (b_lo0 - 0.15, b_lo0 + 0.15)]
            + ([(q_hi0 - 0.15, q_hi0 + 0.15)] if q_hi_epi else [])
            + ([(min(q_lo0, float(np_.min(qv_lo))) - 0.15, max(q_lo0, float(np_.max(qv_lo))) + 0.15)] if q_lo_epi else [])
            + [(0.0, None)] * n_cuts
        )
        res = optimize.linprog(c_obj, A_ub=A_ub, b_ub=b_ub, bounds=bounds, method="highs")
        if not (res.success and np_.all(np_.isfinite(res.x))):
            res = optimize.linprog(c_obj, A_ub=A_ub, b_ub=b_ub, bounds=bounds, method="highs", options={"presolve": "off"})
        if not (res.success and np_.all(np_.isfinite(res.x))):
            raise RuntimeError(f"HiGHS MHD-REC LP failed: {res.message}")
        u = res.x[:n] - res.x[n : 2 * n]
        l1_used = float(np_.sum(res.x[: 2 * n])) / u_cap
        dx = u * eff_scale
        hi_frac = SS.curvature_hi_frac(dx, mn_w, hi_mask)
        tag = f"mhd_REC(g={float(res.x[idx_g]):.5f},Q={Kq_hi}+{Kq_lo},cuts={n_cuts},B1={b1_mult:.0f},uL1={l1_used:.1f},u={u_cap:.2e},hd={hi_damp:.2f})"
        if hi_frac <= hi_curv_cap or hi_damp <= 0.15:
            break
        hi_damp *= 0.65

    assert res is not None
    pred_L26 = float(np_.min(L26_val + J_L26 @ dx))
    pred_L52 = float(np_.min(L52_val + J_L52 @ dx)) if K52 > 0 else float("nan")
    pred_bhi = float(np_.max(bv_hi + J_Bhi @ dx))
    pred_blo = float(np_.min(bv_lo + J_Blo @ dx))
    pred_dmir = (pred_bhi - pred_blo) / (pred_bhi + pred_blo) - (b_hi0 - b_lo0) / (b_hi0 + b_lo0)
    pred_dlqi = float((J_c[2] @ dx) * 3.50)
    if q_hi_epi:
        pqh = float(np_.max(qv_hi + J_Qhi @ dx))
        pred_dlqi += float(qi_epi["c_max"] * (pqh - q_hi0))
    elif J_Qhi.shape[0] > 0 and math.isfinite(qi_epi["c_max"]):
        pred_dlqi += float(qi_epi["c_max"] * (J_Qhi[0] @ dx))
    if q_lo_epi:
        ql_v_ = qv_lo + J_Qlo @ dx
        pql = float(np_.max(ql_v_)) if q_lo_upper else float(np_.min(ql_v_))
        pred_dlqi += float(qi_epi["c_min"] * (pql - q_lo0))
    elif J_Qlo.shape[0] > 0 and math.isfinite(qi_epi["c_min"]):
        pred_dlqi += float(qi_epi["c_min"] * (J_Qlo[0] @ dx))
    pred_dA = float((J_c[0] @ dx) * 10.0)
    pred_diota = float(-(J_c[1] @ dx) * 0.25)
    pred_dfc = float((J_c[4] @ dx) * 0.90)
    pred_dwell = float(-(J_c[5] @ dx) * 0.10)
    pred_viols = [
        (0.25 - (sc_cur["iota_nfp"] + pred_diota)) / 0.25,
        ((sc_cur["log10_qi"] + pred_dlqi) + 3.50) / 3.50,
        ((sc_cur["mirror_exact"] + pred_dmir) - 0.25) / 0.25,
        ((sc_cur["flux_comp_exact"] + pred_dfc) - 0.90) / 0.90,
        (0.0 - (sc_cur["well"] + pred_dwell)) / 0.10,
    ]
    pred_feas = max(0.0, max(pred_viols))
    return {
        "dx": dx, "tag": tag, "l1_used": l1_used, "hi_damp": hi_damp,
        "pred_L26": pred_L26, "pred_L52": pred_L52, "pred_dA": pred_dA,
        "pred_diota": pred_diota, "pred_dlqi": pred_dlqi, "pred_dmir": pred_dmir,
        "pred_dfc": pred_dfc, "pred_dwell": pred_dwell, "pred_feas": pred_feas,
        "pred_viols": pred_viols, "slacks": [float(x) for x in res.x[idx_s : idx_s + 6]],
        "s_t": float(res.x[idx_g]), "s_L": float(res.x[idx_sL]),
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed-path", required=True)
    ap.add_argument("--mode", required=True, choices=["climb_L", "snap_feas", "min_A"])
    ap.add_argument("--auto-switch-min-a", action="store_true")
    ap.add_argument("--auto-switch-climb-L", action="store_true")
    ap.add_argument("--switch-feas", type=float, default=0.0078)
    ap.add_argument("--switch-l-floor", type=float, default=8.20)
    ap.add_argument("--switch-feas-cap", type=float, default=0.0084)
    ap.add_argument("--A-cap", type=float, required=True)
    ap.add_argument("--feas-cap", type=float, default=0.0085)
    ap.add_argument("--L-floor", type=float, default=8.70)
    ap.add_argument("--n-steps", type=int, default=40)
    ap.add_argument("--wall-s", type=float, default=900.0)
    ap.add_argument("--threads", type=int, default=3)
    ap.add_argument("--mpol", type=int, default=10)
    ap.add_argument("--ntor", type=int, default=14)
    ap.add_argument("--K", type=int, default=300)
    ap.add_argument("--guard52-k", type=int, default=16)
    ap.add_argument("--l52-margin", type=float, default=0.80)
    ap.add_argument("--kq-hi", type=int, default=10)
    ap.add_argument("--kq-lo", type=int, default=8)
    ap.add_argument("--kb-hi", type=int, default=16)
    ap.add_argument("--kb-lo", type=int, default=48)
    ap.add_argument("--chunk-modes", type=int, default=64)
    ap.add_argument("--tr-init", type=float, default=1.5e-3)
    ap.add_argument("--tr-min", type=float, default=5e-5)
    ap.add_argument("--tr-max", type=float, default=6e-3)
    ap.add_argument("--b1-mult", type=float, default=60.0)
    ap.add_argument("--qi-softmax-temp", type=float, default=0.001)
    ap.add_argument("--qi-sigmoid-temp", type=float, default=0.002)
    ap.add_argument("--max-dL-trust", type=float, default=1.20)
    ap.add_argument("--reanchor-every", type=int, default=1)
    ap.add_argument("--ftol-cold", type=float, default=1e-14)
    ap.add_argument("--ftol-scr", type=float, default=1e-13)
    ap.add_argument("--rss-hard-mib", type=float, default=6000.0)
    ap.add_argument("--cold-every", type=int, default=6)
    ap.add_argument("--cold-reanchor-dlw", type=float, default=0.025)
    ap.add_argument("--enable-rec", action="store_true")
    ap.add_argument("--init-rec", action="store_true")
    ap.add_argument("--rec-lqi-target", type=float, default=-3.495)
    ap.add_argument("--rec-fc-target", type=float, default=0.892)
    ap.add_argument("--rec-mir-cap", type=float, default=0.248)
    ap.add_argument("--rec-well-target", type=float, default=0.0002)
    ap.add_argument("--rec-feas-done", type=float, default=0.0040)
    ap.add_argument("--rec-max-dl-drop", type=float, default=0.0)
    ap.add_argument("--rec-max-consec", type=int, default=3)
    ap.add_argument("--tr-rec-init", type=float, default=2.2e-3)
    ap.add_argument("--tr-cli-after-rec", type=float, default=1.8e-3)
    ap.add_argument("--b1-rec-max", type=float, default=80.0)
    ap.add_argument("--cliff-thresh", type=float, default=0.15)
    ap.add_argument("--cliff-cut-frac", type=float, default=0.25)
    ap.add_argument("--persist-cliffs-out", default="")
    ap.add_argument("--max-stalls", type=int, default=10)
    ap.add_argument("--slack-pen-L", type=float, default=600.0)
    ap.add_argument("--ftol-polish", type=float, default=5e-14)
    ap.add_argument("--sobolev-qp-lam", type=float, default=0.0)
    ap.add_argument("--sob-p", type=int, default=1)
    ap.add_argument("--sob-low-cap", type=float, default=0.0)
    ap.add_argument("--sob-u-box", type=float, default=2.0e-2)
    ap.add_argument("--sob-lam-min", type=float, default=0.05)
    ap.add_argument("--sob-lam-open-floor", type=float, default=4.0)
    ap.add_argument("--sob-lam-max", type=float, default=500.0)
    ap.add_argument("--enable-soc", action="store_true")
    ap.add_argument("--soc-alphas", default="1.0,0.70")
    ap.add_argument("--a-cap-tol", type=float, default=1e-4)
    ap.add_argument("--cold15-soc-iters", type=int, default=3)
    ap.add_argument("--smoke-sweep-lam", default="")
    ap.add_argument("--smoke-one-step", action="store_true")
    ap.add_argument("--best-L-floor-seed", type=float, default=0.0)
    ap.add_argument("--tag", default="r31")
    ap.add_argument("--out", required=True)
    ap.add_argument("--bank-out", required=True)
    args = ap.parse_args()

    from engine_v2 import step_solvers as SS, vmec_adjoint as VA
    from check_026_mhd_r42 import canonical_boundary_sha256, run_wout_subprocess_eval

    t_start = time.perf_counter()
    stk = VA.import_science_stack(threads=1)
    jax, jnp, np_ = stk["jax"], stk["jnp"], stk["np"]
    AD, _vmecpp, E, srf_mod = stk["AD"], stk["_vmecpp"], stk["E"], stk["surface_rz_fourier"]
    su = stk["surface_utils"]
    imp026 = stk["imp026"]

    seed_raw = json.loads(Path(args.seed_path).read_text())
    seed_bj = seed_raw.get("boundary_json") or seed_raw["best_boundary_json"]
    seed_sha = canonical_boundary_sha256(seed_bj)
    surf0 = srf_mod.SurfaceRZFourier.model_validate_json(seed_bj)
    nfp = int(surf0.n_field_periods)
    mp_v, nt_v = int(args.mpol), int(args.ntor)
    d_s0 = json.loads(seed_bj)
    rc_s0 = np_.asarray(d_s0["r_cos"], dtype=np_.float64)
    zs_s0 = np_.asarray(d_s0["z_sin"], dtype=np_.float64)
    rows_s0, nt_s0 = int(rc_s0.shape[0]), (int(rc_s0.shape[1]) - 1) // 2
    nz_r0 = np_.argwhere(np_.abs(rc_s0) > 0.0)
    nz_z0 = np_.argwhere(np_.abs(zs_s0) > 0.0)
    m_nz = int(max(nz_r0[:, 0].max() if len(nz_r0) else 0, nz_z0[:, 0].max() if len(nz_z0) else 0))
    n_nz = int(max(np_.abs(nz_r0[:, 1] - nt_s0).max() if len(nz_r0) else 0, np_.abs(nz_z0[:, 1] - nt_s0).max() if len(nz_z0) else 0))
    if m_nz >= mp_v or n_nz > nt_v:
        raise RuntimeError(f"Seed nonzero modes ({m_nz},{n_nz}) exceed target (mpol={mp_v},ntor={nt_v})")
    if rows_s0 < mp_v or nt_s0 < nt_v:
        rc_pad = np_.zeros((max(rows_s0, mp_v), 2 * max(nt_s0, nt_v) + 1), dtype=np_.float64)
        zs_pad = np_.zeros_like(rc_pad)
        nt_p = max(nt_s0, nt_v)
        for ni in range(-nt_s0, nt_s0 + 1):
            rc_pad[:rows_s0, nt_p + ni] = rc_s0[:rows_s0, nt_s0 + ni]
            zs_pad[:rows_s0, nt_p + ni] = zs_s0[:rows_s0, nt_s0 + ni]
        d_s0["r_cos"], d_s0["z_sin"] = rc_pad.tolist(), zs_pad.tolist()
        surf0 = srf_mod.SurfaceRZFourier.model_validate(d_s0)
        print(f"[{args.tag}] [MODE-PAD] zero-padded seed ({rows_s0},{nt_s0}) -> ({rc_pad.shape[0]},{nt_p}) (pure l=0)", flush=True)
    else:
        print(f"[{args.tag}] [MODE-CHK] seed shape=({rows_s0},{nt_s0}) nonzero_max=({m_nz},{n_nz}) fits target=({mp_v},{nt_v})", flush=True)
    bc = E.surface_to_bnd(surf0, mp_v, nt_v)
    surf0, bc = VA.ensure_trap12_validated(bc, nfp, nt_v, e_mod=E, surf_mod=srf_mod)
    ns_arr, ns_fin = (25, 51, 99), 99
    nt_nyq, np_nyq = su.n_poloidal_toroidal_points_to_satisfy_nyquist_criterion(mp_v, nt_v)
    nt_per = nt_nyq - 1
    _, mask_idx, mn_w, hi_mask = SS.build_mode_arrays(mp_v, nt_v)
    _ms_arr = mask_idx[1]
    _ns_arr = np_.abs(mask_idx[2] - nt_v)
    _low_33 = (_ms_arr <= 3) & (_ns_arr <= 3)
    mn_w_step = np_.where(_low_33, np_.minimum(mn_w, float(args.sob_low_cap)), mn_w) if float(args.sob_low_cap) > 0.0 else mn_w
    if float(args.sob_low_cap) > 0.0:
        print(f"[{args.tag}] [SOB-LOW-CAP] cap={float(args.sob_low_cap):.2f} sob_p={int(args.sob_p)} lam={float(args.sobolev_qp_lam):.2f} n_low33={int(np_.sum(_low_33))}", flush=True)

    tpl_f_base = E.build_vmec_template(
        surf0, mpol=mp_v, ntor=nt_v, ns_array=ns_arr, ftol=float(args.ftol_cold),
        niter_array=(2000, 2000, 35000), delt=0.50,
    ).model_copy(update={
        "ftol_array": np_.array([1e-17, 1e-17, float(args.ftol_cold)]),
        "always_fix_m1_gauge": False,
        "lambda_precondition_checkerboard_terms": -1.0,
        "backup_evaluated_state": False,
    })
    tpl_f99_scr = tpl_f_base.model_copy(update={"ns_array": np_.array([ns_fin]), "ftol_array": np_.array([float(args.ftol_scr)]), "niter_array": np_.array([20000])})
    tpl_f99_pol = tpl_f_base.model_copy(update={"ns_array": np_.array([ns_fin]), "ftol_array": np_.array([float(args.ftol_polish)]), "niter_array": np_.array([35000])})
    tpl_f99_0411 = tpl_f_base.model_copy(update={"ns_array": np_.array([ns_fin]), "ftol_array": np_.array([float(args.ftol_cold)]), "niter_array": np_.array([35000])})
    tpl_cold15 = tpl_f_base.model_copy(update={"ftol_array": np_.array([1e-17, 1e-17, 1e-15]), "niter_array": np_.array([2000, 2000, 50000])})
    tpl_adj_m = tpl_f99_0411.model_copy(update={"always_fix_m1_gauge": True})

    modes = VA.safe_get_static_modes(tpl_adj_m, nfp, mp_v, nt_v, e_mod=E)
    mirror_fn = E._make_mirror_fn(modes["xm_nyq"], modes["xn_nyq"], nfp, mp_v, nt_v)
    fc_smooth_fn = VA.make_flux_compression_chunked_fn(
        modes["xm"], modes["xn"], modes["xm_nyq"], modes["xn_nyq"],
        nfp, n_lines=65, n_points=48, sigmoid_frac=0.016, batch_size=64, stk=stk,
    )
    fc_smooth_jit = jax.jit(fc_smooth_fn)
    well_jit = jax.jit(E.vacuum_well_jax)

    decomp_cons_epi, decomp_L, decomp_B, qi_field_45_fn, qi_field_75_fn, qi_c_fn, qi_plan, lqi_exact_45_fn, profiles_for_phi = make_mhd_epigraph_post_vjp(
        tpl_adj_m, modes, nfp, mp_v, nt_v, ns_fin, mirror_fn, fc_smooth_fn, stk,
        qi_softmax_temp=float(args.qi_softmax_temp), qi_sigmoid_temp=float(args.qi_sigmoid_temp),
    )

    def _bc_to_json(bc_arr: Any) -> str:
        return srf_mod.SurfaceRZFourier(
            r_cos=bc_arr[0].tolist(), z_sin=bc_arr[1].tolist(),
            n_field_periods=nfp, is_stellarator_symmetric=True,
        ).model_dump_json()

    def _phiedge_for(bc_arr: Any) -> float:
        s_t = srf_mod.SurfaceRZFourier(r_cos=bc_arr[0].tolist(), z_sin=bc_arr[1].tolist(), n_field_periods=nfp, is_stellarator_symmetric=True)
        return float(imp026.boundary_to_ideal_mhd_parameters(s_t).boundary_toroidal_flux)

    def _run_cold_vmec(bc_arr: Any):
        phi_t = _phiedge_for(bc_arr)
        ind = tpl_f_base.model_copy(update={"rbc": bc_arr[0], "zbs": bc_arr[1], "phiedge": phi_t})._to_cpp_vmecindata()
        return _vmecpp.run(ind, max_threads=int(args.threads), verbose=_vmecpp.OutputMode.SILENT).wout, phi_t

    def _run_cold15_vmec(bc_arr: Any):
        phi_t = _phiedge_for(bc_arr)
        ind = tpl_cold15.model_copy(update={"rbc": bc_arr[0], "zbs": bc_arr[1], "phiedge": phi_t})._to_cpp_vmecindata()
        return _vmecpp.run(ind, max_threads=int(args.threads), verbose=_vmecpp.OutputMode.SILENT).wout, phi_t

    def _eval_fast(w: Any):
        wq_s = {k_: jnp.asarray(getattr(w, k_), dtype=jnp.float64) for k_ in E._WOUT_FIELDS}
        lg26_ = eval_l_grid_numpy(w, nfp, nt_nyq, np_nyq, np_)
        lg52_ = eval_l_grid_numpy(w, nfp, 2 * nt_nyq, 2 * np_nyq, np_)
        am26_ = list(_canon_ij(divmod(int(np_.argmin(lg26_)), lg26_.shape[1]), nt_per))
        fsqr = float(np_.atleast_1d(w.fsqr)[-1])
        fsqz = float(np_.atleast_1d(w.fsqz)[-1])
        fsql = float(np_.atleast_1d(w.fsql)[-1])
        return {
            "aspect": float(w.aspect),
            "iota_nfp": float(abs(w.iotaf[-1]) / nfp),
            "log10_qi_jax": float(lqi_exact_45_fn(wq_s, qi_plan)),
            "mirror_jax": float(mirror_fn(wq_s["bmnc"], temperature=0.0)),
            "fc_sm_jax": float(fc_smooth_jit(wq_s)),
            "well_jax": float(well_jit(wq_s["gmnc"])),
            "L_26": float(np_.min(lg26_)),
            "L_52": float(np_.min(lg52_)),
            "argmin_26": am26_,
            "fsq": [fsqr, fsqz, fsql],
            "fsq_max": float(max(abs(fsqr), abs(fsqz), abs(fsql))),
        }, lg26_, lg52_, wq_s

    t0_init = time.perf_counter()
    with _cold_confirm_lock():
        wF_cur, phi_cur = _run_cold_vmec(bc)
        sc_raw, lg26, lg52, wq_cur = _eval_fast(wF_cur)
        bm_last2 = np_.asarray(wF_cur.bmnc[:, -2:], dtype=np_.float64).copy()
        reanchor_log: list[dict[str, Any]] = []
        r0 = run_wout_subprocess_eval(_bc_to_json(bc), wF_cur, f"{args.tag}_step0", timeout_s=60.0)
    if not r0.get("ok"):
        raise RuntimeError(f"Step-0 wout exact 0.2.6 eval failed: {r0}")
    off_lqi = float(r0["log10_qi_026"]) - float(sc_raw["log10_qi_jax"])
    off_mir = float(r0["mir_026"]) - float(sc_raw["mirror_jax"])
    off_fc = float(r0["fc_026"]) - float(sc_raw["fc_sm_jax"])
    off_well = float(r0["well_026"]) - float(sc_raw["well_jax"])
    reanchor_log.append({
        "step": 0, "feas_026": r0["feas_026"], "L_26": r0["L_26_026"],
        "off_lqi": round(off_lqi, 6), "off_mir": round(off_mir, 6),
        "off_fc": round(off_fc, 6), "off_well": round(off_well, 7),
        "dt": r0["timings_s"]["total"],
    })

    def _sc_est(raw_m: dict[str, Any]) -> dict[str, Any]:
        lqi = raw_m["log10_qi_jax"] + off_lqi
        mir = raw_m["mirror_jax"] + off_mir
        fc = raw_m["fc_sm_jax"] + off_fc
        well = raw_m["well_jax"] + off_well
        viols = [
            (0.25 - raw_m["iota_nfp"]) / 0.25,
            (lqi + 3.50) / 3.50,
            (mir - 0.25) / 0.25,
            (fc - 0.90) / 0.90,
            (0.0 - well) / 0.10,
        ]
        return {
            "aspect": float(raw_m["aspect"]),
            "iota_nfp": float(raw_m["iota_nfp"]),
            "log10_qi": float(lqi),
            "mirror_exact": float(mir),
            "flux_comp_exact": float(fc),
            "well": float(well),
            "L_26": float(raw_m["L_26"]),
            "L_52": float(raw_m["L_52"]),
            "viols": [round(float(v), 6) for v in viols],
            "feas_est": float(max(0.0, max(viols))),
            "exact_0411": False,
        }

    def _apply_exact(sc_d: dict[str, Any], rm_d: dict[str, Any], r_ex: dict[str, Any]) -> None:
        sc_d["aspect"] = float(r_ex["A"])
        sc_d["iota_nfp"] = float(r_ex["iota_nfp"])
        sc_d["log10_qi"] = float(r_ex["log10_qi_026"])
        sc_d["mirror_exact"] = float(r_ex["mir_026"])
        sc_d["flux_comp_exact"] = float(r_ex["fc_026"])
        sc_d["well"] = float(r_ex["well_026"])
        sc_d["L_26"] = float(r_ex["L_26_026"])
        sc_d["L_52"] = float(r_ex["L_52_026"])
        sc_d["viols"] = [round(float(v), 6) for v in r_ex["viols_026"]]
        sc_d["feas_est"] = float(r_ex["feas_026"])
        sc_d["exact_0411"] = True
        rm_d["L_26"] = float(r_ex["L_26_026"])
        rm_d["L_52"] = float(r_ex["L_52_026"])

    sc_cur = _sc_est(sc_raw)
    _apply_exact(sc_cur, sc_raw, r0)
    seed_sc = dict(sc_cur)

    def _adj_xF04_mhd_epi(bc_arr, phi_v, w_f04, wq_f04, th_sel, ph_sel, th_b, ph_b, tgt_vec):
        t0 = time.perf_counter()
        fmin45, fmax45, c_min_j, c_max_j = qi_c_fn(wq_f04, qi_plan)
        c_min_v, c_max_v = float(c_min_j), float(c_max_j)
        f45 = np_.asarray(qi_field_45_fn(wq_f04, qi_plan), dtype=np_.float64)
        if abs(float(f45.min()) - float(fmin45)) > 1e-10 or abs(float(f45.max()) - float(fmax45)) > 1e-10:
            raise RuntimeError(f'f45 extrema mismatch: {f45.min()},{f45.max()} vs {float(fmin45)},{float(fmax45)}')
        al_qh, ph_qh, bv_qh, al_ql, ph_ql, bv_ql, _, _ = _pick_distinct_extrema_grid(
            f45, nfp, int(args.kq_hi), int(args.kq_lo), np_, min_da=1, min_dp=4,
        )
        profiles_cur = profiles_for_phi(phi_v)
        al_qpts = np_.concatenate([al_qh, al_ql])
        ph_qpts = np_.concatenate([ph_qh, ph_ql])
        Kq_tot = int(al_qpts.shape[0])
        q_hi_epi = (c_max_v > 0.0 and math.isfinite(c_max_v))
        q_lo_epi = (c_min_v != 0.0 and math.isfinite(c_min_v))
        q_lo_upper = (c_min_v > 0.0 and math.isfinite(c_min_v))
        use_epi = (q_hi_epi and q_lo_epi and not q_lo_upper)

        ind_f99 = tpl_f99_0411.model_copy(update={"rbc": bc_arr[0], "zbs": bc_arr[1], "phiedge": phi_v})._to_cpp_vmecindata()
        hrs_f = _vmecpp.HotRestartState(w_f04, ind_f99)
        m_f_tmp = _vmecpp.VmecModel.create(ind_f99, ns_fin, hrs_f)
        sF04 = np_.ascontiguousarray(np_.asarray(m_f_tmp.get_state(), dtype=np_.float64))
        del m_f_tmp, ind_f99

        ind_t = tpl_adj_m.model_copy(update={"rbc": bc_arr[0], "zbs": bc_arr[1], "phiedge": phi_v})._to_cpp_vmecindata()
        m_adj = _vmecpp.VmecModel.create(ind_t, ns_fin, hrs_f)
        del hrs_f
        m_adj.set_state(sF04)
        m_adj.evaluate(2, 2, True)
        sf04_fsqr = float(max(abs(m_adj.fsqr), abs(m_adj.fsqz), abs(m_adj.fsql)))
        if not (math.isfinite(sf04_fsqr) and sf04_fsqr < 1e-12):
            raise RuntimeError(f"x*_F04 transfer failed: fsq={sf04_fsqr:.3e}")

        flat = AD._cpp_geometry_flat(m_adj.get_geometry(), ns_fin, mp_v, nt_v)
        geom_adj = VA.geom_from_flat(flat, ns_fin, mp_v, nt_v, nfp, AD, stk["VG"], jnp)

        gb_cq_tree = decomp_cons_epi(
            geom_adj, profiles_cur, jnp.asarray(tgt_vec, dtype=jnp.float64),
            fmin45, fmax45, jnp.asarray(al_qpts), jnp.asarray(ph_qpts), qi_plan,
        )
        jax.block_until_ready(gb_cq_tree)
        gb_cq_flat = VA.pack_geom_bars_leaf_by_leaf(gb_cq_tree, 6 + Kq_tot, AD)
        del gb_cq_tree
        gc.collect()

        K_ = int(th_sel.shape[0])
        _, gb_l_tree = decomp_L(geom_adj, profiles_cur, jnp.asarray(th_sel, dtype=jnp.float64), jnp.asarray(ph_sel, dtype=jnp.float64))
        jax.block_until_ready(gb_l_tree)
        gb_l_flat = VA.pack_geom_bars_leaf_by_leaf(gb_l_tree, K_, AD)
        del gb_l_tree
        gc.collect()

        KB_ = int(th_b.shape[0])
        _, gb_b_tree = decomp_B(geom_adj, profiles_cur, jnp.asarray(th_b, dtype=jnp.float64), jnp.asarray(ph_b, dtype=jnp.float64))
        jax.block_until_ready(gb_b_tree)
        gb_b_flat = VA.pack_geom_bars_leaf_by_leaf(gb_b_tree, KB_, AD)
        del gb_b_tree, geom_adj, flat
        gc.collect()

        gb_all = np_.concatenate([gb_cq_flat, gb_l_flat, gb_b_flat], axis=0)
        del gb_cq_flat, gb_l_flat, gb_b_flat
        gc.collect()

        m_adj.set_state(sF04)
        m_adj.evaluate(2, 2, True)
        adj_ctx = VA.CachedAdjointContext(n_threads=int(args.threads), reuse_blocks=False, chunk_modes=int(args.chunk_modes))
        fac = adj_ctx.factorize(m_adj, ind_t, sF04, AD, _vmecpp)
        bb_pull, bwd_t = implicit_vjps_pull(m_adj, gb_all, fac, AD, np_)
        del fac, m_adj, gb_all, ind_t, sF04
        adj_ctx.release_buffer()
        gc.collect()

        J_all = np_.asarray([bb[mask_idx] for bb in bb_pull], dtype=np_.float64)
        J_c = J_all[:6]
        J_Q = J_all[6 : 6 + Kq_tot]
        J_L = J_all[6 + Kq_tot : 6 + Kq_tot + K_]
        J_B = J_all[6 + Kq_tot + K_ :]
        bv_lo_use = bv_ql
        J_lo_use = J_Q[int(args.kq_hi) :]
        if q_lo_upper and bv_ql.size > 1:
            # Guard near-tied valleys against crossing without imposing huge dx=0 bias when c_min is large
            near_mask = (c_min_v * (bv_ql - float(f45.min()))) <= 0.0015
            near_mask[0] = True
            bv_lo_use = bv_ql[near_mask]
            J_lo_use = J_lo_use[near_mask]
        qi_epi = {
            "use_epi": use_epi,
            "q_hi_epi": q_hi_epi,
            "q_lo_epi": q_lo_epi,
            "q_lo_upper": q_lo_upper,
            "c_min": c_min_v, "c_max": c_max_v,
            "fmin0": float(f45.min()), "fmax0": float(f45.max()),
            "bv_hi": bv_qh, "J_hi": J_Q[: int(args.kq_hi)],
            "bv_lo": bv_lo_use, "J_lo": J_lo_use,
            "hi_gap2": round(float(bv_qh[0] - bv_qh[1]), 8) if bv_qh.size > 1 else 0.0,
            "lo_gap2": round(float(bv_ql[1] - bv_ql[0]), 8) if bv_ql.size > 1 else 0.0,
        }
        return J_c, qi_epi, J_L, J_B, round(time.perf_counter() - t0, 2), float(bwd_t["max_rel_res"]), sf04_fsqr

    mode = str(args.mode)
    a_cap_now = float(args.A_cap)
    feas_cap_now = float(args.feas_cap)
    l_floor_now = float(args.L_floor)
    tr = float(args.tr_init)
    b1_mult = float(args.b1_mult)
    lam_cur = float(args.sobolev_qp_lam)
    soc_alphas = [float(x) for x in str(args.soc_alphas).split(",") if x.strip()]
    soc_tries_total = 0
    soc_wins_total = 0
    soc_steps_tried = 0

    bank: dict[str, dict[str, Any]] = {}

    def _maybe_bank(tag_c, bc_c, sc_c, mode_c, am_c, fsq_c):
        if fsq_c < 1e-13 and sc_c["feas_est"] <= 0.012:
            bj_c = _bc_to_json(bc_c)
            sha_c = canonical_boundary_sha256(bj_c)
            prev = bank.get(sha_c)
            if prev is None or (sc_c["feas_est"] < prev["sc"]["feas_est"] - 1e-5) or (sc_c["exact_0411"] and not prev["sc"]["exact_0411"]):
                bank[sha_c] = {
                    "tag": tag_c, "sha": sha_c, "mode": mode_c,
                    "sc": dict(sc_c), "argmin_26": [int(x) for x in am_c],
                    "fsq_max": float(fsq_c), "boundary_json": bj_c,
                }

    _maybe_bank(f"{args.tag}_seed", bc, sc_cur, mode, sc_raw["argmin_26"], sc_raw["fsq_max"])
    best_bc, best_sc, best_sha = bc.copy(), dict(sc_cur), seed_sha
    peak_tree_rss = _read_rss_tree_mib()
    print(
        f"[{args.tag}] STEP0 PASS init={time.perf_counter()-t0_init:.1f}s mode={mode} nyq=({nt_nyq},{np_nyq}) "
        f"nfp={nfp} A={sc_cur['aspect']:.5f} L26={sc_cur['L_26']:.5f} L52={sc_cur['L_52']:.5f} "
        f"feas={sc_cur['feas_est']:.6f} iota={sc_cur['iota_nfp']:.5f} lqi={sc_cur['log10_qi']:.5f} "
        f"mir={sc_cur['mirror_exact']:.5f} fc={sc_cur['flux_comp_exact']:.5f} well={sc_cur['well']:+.6f} "
        f"offs=({off_lqi:+.4f},{off_mir:+.5f},{off_fc:+.4f},{off_well:+.6f}) "
        f"dt_ra={r0['timings_s']['total']}s prss={VA.max_rss_mib():.0f}M",
        flush=True,
    )

    # Track adaptive feasibility safety buffers (small, updated from actual-minus-predicted error)
    buf_lqi, buf_mir, buf_fc, buf_well = 0.0004, 0.00005, 0.0008, 0.00001
    history: list[dict[str, Any]] = []
    cliff_cuts: list[dict[str, Any]] = []
    n_acc = stall = 0
    n_acc_since_cold = 0
    n_rec_done = 0
    n_cycles = 0
    rec_steps_in_cycle = 0
    rec_rej_streak = 0
    cli_since_rec = 0
    cli_rej_streak = 0
    a_small_streak = 0
    total_cliff_hits = 0
    in_rec = bool(args.enable_rec and args.init_rec and mode == "climb_L")
    tr_rec = float(args.tr_rec_init)
    alphas = [1.0, 0.55, 0.25, 0.10, 0.03, 0.01]
    if mode == "snap_feas":
        alphas = [1.0, 0.50, 0.25, 0.12, 0.05, 0.02, 0.008]
    b1_init = float(args.b1_mult)
    switched_min_a = False
    switched_climb_L = False
    forced_ij: set[tuple[int, int]] = set()
    n_steps = 1 if args.smoke_one_step else int(args.n_steps)
    a_cap_tol = float(args.a_cap_tol)
    best_exact_cold = True
    best_cold_bc = bc.copy()
    best_cold_sc = dict(sc_cur)
    best_cold_sha = seed_sha
    best_cold_jac_snap: dict[str, Any] | None = None
    cur_is_warm_since_cold = False
    cold_reanchor_count = 0
    cold_reanchor_log: list[dict[str, Any]] = []
    best_jac_snap: dict[str, Any] | None = None
    last_cold_state = {"bc": bc.copy()}
    rss_strikes = 0
    cold15_pre_soc_sc: dict[str, Any] | None = None
    cold15_post_soc_sc: dict[str, Any] | None = None
    cold15_soc_log: list[dict[str, Any]] = []

    def _persist_cliffs():
        if args.persist_cliffs_out and cliff_cuts:
            ser = [
                {"src": c["src"], "am": c["am"], "frac": c["frac"], "dLw": c["dLw"]}
                for c in cliff_cuts
            ]
            save_atomic(Path(args.persist_cliffs_out), {"tag": args.tag, "count": len(ser), "cuts": ser})

    def _is_better_best(sc_c: dict[str, Any], best_c: dict[str, Any], m: str) -> bool:
        if m == "climb_L":
            ok_a_c = sc_c["aspect"] <= a_cap_now + a_cap_tol
            ok_a_b = best_c["aspect"] <= a_cap_now + a_cap_tol
            if sc_c["feas_est"] <= feas_cap_now + 1e-6 and ok_a_c:
                if best_c["feas_est"] > feas_cap_now + 1e-6 or not ok_a_b:
                    return True
                return sc_c["L_26"] > best_c["L_26"]
            return False
        if m == "snap_feas":
            return sc_c["feas_est"] < best_c["feas_est"] - 1e-7 and sc_c["L_26"] >= l_floor_now - 0.15
        if sc_c["feas_est"] <= feas_cap_now + 1e-6 and sc_c["L_26"] >= l_floor_now - 0.10:
            if best_c["feas_est"] > feas_cap_now + 1e-6:
                return True
            return sc_c["aspect"] < best_c["aspect"]
        return False

    def _update_best_cold(bc_c, sc_c: dict[str, Any], phase_c: str, mode_c: str, jac_c: dict[str, Any] | None = None) -> bool:
        nonlocal best_cold_bc, best_cold_sc, best_cold_sha, best_cold_jac_snap
        better = False
        if phase_c != "recenter":
            better = _is_better_best(sc_c, best_cold_sc, mode_c)
        elif mode_c == "climb_L" and sc_c["feas_est"] <= feas_cap_now + 1e-6 and sc_c["aspect"] <= a_cap_now + a_cap_tol and sc_c["L_26"] > best_cold_sc["L_26"]:
            better = True
        if better:
            best_cold_bc = bc_c.copy()
            best_cold_sc = dict(sc_c)
            best_cold_sha = canonical_boundary_sha256(_bc_to_json(best_cold_bc))
            if jac_c is not None:
                best_cold_jac_snap = jac_c
        return better

    def _run_cold_confirm_and_sync(tag_c: str, bc_c, warm_L: float, phase_c: str, step_i: int, a_try_c: float, prev_bc_c, rec_s_cur: float, use_cold15: bool = False, add_cliff: bool = True):
        nonlocal total_cliff_hits, off_lqi, off_mir, off_fc, off_well
        t_c0 = time.perf_counter()
        with _cold_confirm_lock():
            wc, phi_c = _run_cold15_vmec(bc_c) if use_cold15 else _run_cold_vmec(bc_c)
            rm_c, lg26_c, lg52_c, wq_c = _eval_fast(wc)
            sc_c = _sc_est(rm_c)
            r_ex = None
            if rm_c["fsq_max"] < 1e-13:
                r_ex = run_wout_subprocess_eval(_bc_to_json(bc_c), wc, tag_c, timeout_s=60.0)
                if r_ex.get("ok"):
                    _apply_exact(sc_c, rm_c, r_ex)
        dt_c1 = time.perf_counter() - t_c0
        dLw = float(warm_L - sc_c["L_26"])
        is_cliff = add_cliff and (dLw > float(args.cliff_thresh))
        if is_cliff:
            total_cliff_hits += 1
            forced_ij.add(_canon_ij(rm_c["argmin_26"], nt_per))
            cliff_cuts.append({
                "x_anchor": prev_bc_c[mask_idx].copy(),
                "x_fail": bc_c[mask_idx].copy(),
                "frac": float(args.cliff_cut_frac),
                "am": list(rm_c["argmin_26"]),
                "dLw": round(dLw, 5),
                "src": f"{args.tag}_s{step_i:02d}_a{a_try_c:.3f}",
            })
            _persist_cliffs()
        rec_c = {
            "a": a_try_c, "dt_s": round(dt_c1, 2),
            "A": sc_c["aspect"], "L_26": sc_c["L_26"], "L_52": sc_c["L_52"],
            "feas": sc_c["feas_est"], "iota": sc_c["iota_nfp"],
            "lqi": sc_c["log10_qi"], "mir": sc_c["mirror_exact"],
            "fc": sc_c["flux_comp_exact"], "well": sc_c["well"],
            "am": rm_c["argmin_26"], "fsq_max": rm_c["fsq_max"],
            "dLw": round(dLw, 5), "cliff": is_cliff,
            "exact": bool(r_ex and r_ex.get("ok")),
        }
        _maybe_bank(f"{args.tag}_s{step_i:02d}_{phase_c}_cold_a{a_try_c:.3f}", bc_c, sc_c, phase_c, rm_c["argmin_26"], rm_c["fsq_max"])
        if r_ex and r_ex.get("ok"):
            off_lqi = float(r_ex["log10_qi_026"]) - float(rm_c["log10_qi_jax"])
            off_mir = float(r_ex["mir_026"]) - float(rm_c["mirror_jax"])
            off_fc = float(r_ex["fc_026"]) - float(rm_c["fc_sm_jax"])
            off_well = float(r_ex["well_026"]) - float(rm_c["well_jax"])
            reanchor_log.append({
                "step": step_i, "kind": "cold", "phase": phase_c,
                "feas_026": r_ex["feas_026"], "L_26": r_ex["L_26_026"], "A": r_ex["A"],
                "dLw": round(dLw, 5), "dt": r_ex["timings_s"]["total"],
            })
        return wc, phi_c, wq_c, rm_c, sc_c, lg26_c, lg52_c, rec_c, r_ex, is_cliff

    for step in range(1, n_steps + 1):
        elapsed = time.perf_counter() - t_start
        if not args.smoke_one_step and (float(args.wall_s) - elapsed) < (95.0 if int(args.cold15_soc_iters) > 0 else 55.0):
            print(f"[{args.tag}] WALL GUARD hit ({elapsed:.1f}s).", flush=True)
            break
        live_rss_now = _read_rss_live_tree_mib()
        if live_rss_now >= float(args.rss_hard_mib):
            rss_strikes += 1
            print(f"[{args.tag}] LIVE RSS warning strike {rss_strikes}/2 ({live_rss_now:.1f} MiB >= {args.rss_hard_mib}).", flush=True)
            gc.collect()
            if rss_strikes >= 2:
                print(f"[{args.tag}] LIVE RSS GUARD hit x2 ({live_rss_now:.1f} MiB).", flush=True)
                break
        else:
            rss_strikes = 0
        if not args.smoke_one_step and stall >= int(args.max_stalls):
            print(f"[{args.tag}] Stall limit reached ({stall}).", flush=True)
            break

        # Decide CLI vs REC phase (only when enable_rec & climb_L)
        if args.enable_rec and mode == "climb_L" and in_rec and _rec_early_done(sc_cur):
            in_rec = False
            n_cycles += 1
            rec_steps_in_cycle = 0
            rec_rej_streak = 0
            cli_since_rec = 0
            cli_rej_streak = 0
            a_small_streak = 0
            tr = max(tr, float(args.tr_cli_after_rec))
            b1_mult = b1_init
            print(f"    [CYCLE #{n_cycles}] REC-EARLY->CLI (pre-step) feas={sc_cur['feas_est']:.5f} lqi={sc_cur['log10_qi']:.5f} fc={sc_cur['flux_comp_exact']:.5f} mir={sc_cur['mirror_exact']:.5f} L={sc_cur['L_26']:.5f}", flush=True)
        phase = "recenter" if (args.enable_rec and mode == "climb_L" and in_rec) else mode
        rec_sc_now = _rec_score(sc_cur, float(args.rec_lqi_target), float(args.rec_fc_target), float(args.rec_mir_cap), float(args.rec_well_target))

        # Target & safety margin vectors
        if mode == "snap_feas":
            tgt_vec = np_.array([a_cap_now, 0.25, -3.50, 0.25, 0.90, 0.0], dtype=np_.float64)
            cm_vec = np_.zeros(6, dtype=np_.float64)
        elif phase == "recenter":
            tgt_vec = np_.array([
                a_cap_now, 0.252, float(args.rec_lqi_target),
                float(args.rec_mir_cap), float(args.rec_fc_target), float(args.rec_well_target),
            ], dtype=np_.float64)
            cm_vec = np_.zeros(6, dtype=np_.float64)
        else:
            tgt_vec = np_.array([
                a_cap_now,
                0.25 * (1.0 - feas_cap_now),
                -3.50 + 3.50 * feas_cap_now,
                0.25 * (1.0 + feas_cap_now),
                0.90 * (1.0 + feas_cap_now),
                -0.10 * feas_cap_now,
            ], dtype=np_.float64)
            cm_vec = np_.array([
                2e-5 / 10.0, 0.0, buf_lqi / 3.50, buf_mir / 0.25, buf_fc / 0.90, buf_well / 0.10,
            ], dtype=np_.float64)

        th26, ph26, lv26, ij_sel = select_lowest_k_unique(lg26, nfp, int(args.K), np_)
        ij26_all = list(ij_sel)
        if forced_ij:
            thetas_g = np_.linspace(0.0, 2.0 * np_.pi, nt_nyq)
            phis_g = np_.linspace(0.0, np_.pi / nfp, np_nyq)
            ij_set = set(ij_sel)
            ex_th, ex_ph, ex_lv, ex_ij = [], [], [], []
            for ii, jj in sorted(forced_ij):
                if (ii, jj) not in ij_set and 0 <= ii < nt_per and 0 <= jj < np_nyq:
                    ex_th.append(float(thetas_g[ii]))
                    ex_ph.append(float(phis_g[jj]))
                    ex_lv.append(float(lg26[ii, jj]))
                    ex_ij.append((ii, jj))
            if ex_th:
                th26 = np_.concatenate([th26, np_.asarray(ex_th)])
                ph26 = np_.concatenate([ph26, np_.asarray(ex_ph)])
                lv26 = np_.concatenate([lv26, np_.asarray(ex_lv)])
                ij26_all.extend(ex_ij)
        K26 = int(lv26.shape[0])

        k52_use = int(args.guard52_k) if (mode == "climb_L" and int(args.guard52_k) > 0) else 0
        if k52_use > 0:
            th52, ph52, lv52, _ = select_lowest_k_unique(lg52, nfp, k52_use, np_)
            th_sel, ph_sel = np_.concatenate([th26, th52]), np_.concatenate([ph26, ph52])
        else:
            lv52 = np_.zeros(0, dtype=np_.float64)
            th_sel, ph_sel = th26, ph26

        th_hi, ph_hi, bv_hi, th_lo, ph_lo, bv_lo = select_B_extrema_unique(
            bm_last2, modes["xm_nyq"], modes["xn_nyq"], nfp, int(args.kb_hi), int(args.kb_lo), nt_nyq, np_nyq, np_,
        )
        K_hi = int(th_hi.shape[0])
        th_b, ph_b = np_.concatenate([th_hi, th_lo]), np_.concatenate([ph_hi, ph_lo])

        J_c, qi_epi, J_L_all, J_B, dt_adj, max_res, sf04_fsq = _adj_xF04_mhd_epi(
            bc, phi_cur, wF_cur, wq_cur, th_sel, ph_sel, th_b, ph_b, tgt_vec,
        )
        J_L26 = J_L_all[:K26]
        J_L52 = J_L_all[K26:] if k52_use > 0 else np_.zeros((0, J_c.shape[1]), dtype=np_.float64)
        J_Bhi, J_Blo = J_B[:K_hi], J_B[K_hi:]

        a0 = max(0.025, 0.5 * (abs(float(bc[0, 1, nt_v])) + abs(float(bc[1, 1, nt_v]))))
        sob = a0 / mn_w_step
        l52_fl = float(sc_cur["L_52"]) - float(args.l52_margin) if k52_use > 0 else 0.0

        # Optional 1-step calibration smoke sweep (Sobolev lam + L1 baseline + SOC, 1 Jacobian!)
        if args.smoke_sweep_lam and step == 1 and mode == "climb_L":
            lam_grid = [float(x) for x in args.smoke_sweep_lam.split(",") if x.strip()]
            print(f"[{args.tag}] SMOKE SWEEP on 1 Jacobian (dt_adj={dt_adj}s, res={max_res:.2e}, fsq={sf04_fsq:.2e}, lqi={sc_cur['log10_qi']:.5f}, fc={sc_cur['flux_comp_exact']:.5f}, L={sc_cur['L_26']:.5f}, c_min={qi_epi['c_min']:.3f}, c_max={qi_epi['c_max']:.3f})", flush=True)
            lp_l1_ref = _solve_mhd_lp(
                mode=mode, sc_cur=sc_cur, tgt_vec=tgt_vec, cm_vec=cm_vec,
                J_c=J_c, qi_epi=qi_epi,
                L26_val=lv26, J_L26=J_L26, L52_val=lv52, J_L52=J_L52, l52_floor=l52_fl,
                bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo,
                base_scale=sob, mn_w=mn_w, hi_mask=hi_mask,
                trust=tr, b1_mult=b1_mult, L_floor=l_floor_now,
                max_dL_trust=float(args.max_dL_trust),
                slack_pen=4500.0, slack_pen_L=float(args.slack_pen_L), slack_pen_52=2.0,
                hi_curv_cap=0.70, l1_reg=1e-4, sum_w=0.35, np_=np_, SS=SS,
                x_cur=bc[mask_idx], cliff_cuts=cliff_cuts,
            )
            print(f"  [L1-REF] {lp_l1_ref['tag']} pL={lp_l1_ref['pred_L26']-sc_cur['L_26']:+.4f} pdq={lp_l1_ref['pred_dlqi']:+.5f} pfc={lp_l1_ref['pred_dfc']:+.5f} sl={lp_l1_ref['slacks']}", flush=True)
            for lam_try in lam_grid:
                qp_t = solve_sobolev_qp_pwl_mhd(
                    sc_cur=sc_cur, tgt_vec=tgt_vec, cm_vec=cm_vec,
                    J_c=J_c, qi_epi=qi_epi,
                    L26_val=lv26, J_L26=J_L26, L52_val=lv52, J_L52=J_L52, l52_floor=l52_fl,
                    bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo,
                    base_scale=sob, mn_w=mn_w, hi_mask=hi_mask,
                    lam=lam_try, sob_p=int(args.sob_p), mn_w_qp=mn_w_step, u_box=float(args.sob_u_box),
                    max_dL_trust=float(args.max_dL_trust),
                    slack_pen=4500.0, slack_pen_52=2.0,
                    np_=np_, SS=SS, x_cur=bc[mask_idx], cliff_cuts=cliff_cuts,
                )
                print(
                    f"  [LAM={lam_try:<7.3g}] pL={qp_t['pred_L26']-sc_cur['L_26']:+.4f} pdq={qp_t['pred_dlqi']:+.5f} "
                    f"pfc={qp_t['pred_dfc']:+.5f} hi={qp_t['hi_frac']:.3f} u2={qp_t['u_l2']:.2e} "
                    f"uinf={qp_t['u_linf']:.2e} vbx={qp_t['v_at_box']} dt={qp_t['dt_qp']:.2f}s sl={round(max(qp_t['slacks']),5)}",
                    flush=True,
                )
                # Evaluate a=1.0, 0.55 and SOC for every lam with pL in [0.10, 1.50] and hi <= 0.60
                if 0.08 <= (qp_t["pred_L26"] - sc_cur["L_26"]) <= 1.55 and qp_t["hi_frac"] <= 0.65:
                    dx_t = qp_t["dx"]
                    lg_1 = None
                    sc_1 = None
                    a_s_hit = None
                    for a_ev in (1.0, 0.55):
                        bc_t = bc.copy()
                        bc_t[mask_idx] += a_ev * dx_t
                        try:
                            phi_t = _phiedge_for(bc_t)
                            ind_w = tpl_f99_scr.model_copy(update={"rbc": bc_t[0], "zbs": bc_t[1], "phiedge": phi_t})._to_cpp_vmecindata()
                            ww = _vmecpp.run(ind_w, initial_state=_vmecpp.HotRestartState(wF_cur, ind_w), max_threads=int(args.threads), verbose=_vmecpp.OutputMode.SILENT).wout
                            rm_w, lg26_w, _, _ = _eval_fast(ww)
                            sc_w = _sc_est(rm_w)
                            del ww
                            print(f"    DIR a={a_ev:.2f} dL={sc_w['L_26']-sc_cur['L_26']:+.5f} feas={sc_w['feas_est']:.5f} lqi={sc_w['log10_qi']:.5f} fc={sc_w['flux_comp_exact']:.5f} mir={sc_w['mirror_exact']:.5f} A={sc_w['aspect']:.5f} fsq={rm_w['fsq_max']:.1e}", flush=True)
                            if lg_1 is None and rm_w["fsq_max"] < 1e-12 and sc_w["feas_est"] <= 0.08:
                                lg_1, sc_1, a_s_hit = lg26_w, sc_w, a_ev
                        except Exception as exc:
                            print(f"    DIR a={a_ev:.2f} ERR {str(exc)[:80]}", flush=True)
                    if lg_1 is not None and a_s_hit is not None:
                        soc_sh = compute_soc_shift_mhd(
                            dx_1=a_s_hit * dx_t, sc_0=sc_cur, sc_1=sc_1, lg26_1=lg_1, lv26_0=lv26,
                            ij26_all=ij26_all, J_L26=J_L26, J_c=J_c, bv_hi=bv_hi, J_Bhi=J_Bhi,
                            bv_lo=bv_lo, J_Blo=J_Blo, qi_epi=qi_epi, np_=np_,
                        )
                        lam_soc = lam_try / (a_s_hit ** 2) if a_s_hit < 0.99 else lam_try
                        qp_soc = solve_sobolev_qp_pwl_mhd(
                            sc_cur=sc_cur, tgt_vec=tgt_vec, cm_vec=cm_vec,
                            J_c=J_c, qi_epi=qi_epi,
                            L26_val=lv26, J_L26=J_L26, L52_val=lv52, J_L52=J_L52, l52_floor=l52_fl,
                            bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo,
                            base_scale=sob, mn_w=mn_w, hi_mask=hi_mask,
                            lam=lam_soc, sob_p=int(args.sob_p), mn_w_qp=mn_w_step, u_box=float(args.sob_u_box),
                            max_dL_trust=float(args.max_dL_trust),
                            slack_pen=4500.0, slack_pen_52=2.0,
                            np_=np_, SS=SS, x_cur=bc[mask_idx], cliff_cuts=cliff_cuts, soc_shift=soc_sh,
                        )
                        print(f"    SOC(from a={a_s_hit:.2f}, lam_s={lam_soc:.3g}) r_lqi={soc_sh['r_lqi']:+.5f} r_fc={soc_sh['r_fc']:+.5f} r_Lmin={soc_sh['r_L_min']:+.4f} pL_soc={qp_soc['pred_L26']-sc_cur['L_26']:+.4f} dt={qp_soc['dt_qp']:.2f}s", flush=True)
                        for a_s in (1.0, 0.70):
                            bc_t = bc.copy()
                            bc_t[mask_idx] += a_s * qp_soc["dx"]
                            try:
                                phi_t = _phiedge_for(bc_t)
                                ind_w = tpl_f99_scr.model_copy(update={"rbc": bc_t[0], "zbs": bc_t[1], "phiedge": phi_t})._to_cpp_vmecindata()
                                ww = _vmecpp.run(ind_w, initial_state=_vmecpp.HotRestartState(wF_cur, ind_w), max_threads=int(args.threads), verbose=_vmecpp.OutputMode.SILENT).wout
                                rm_w, _, _, _ = _eval_fast(ww)
                                sc_w = _sc_est(rm_w)
                                del ww
                                print(f"    SOC a={a_s:.2f} dL={sc_w['L_26']-sc_cur['L_26']:+.5f} feas={sc_w['feas_est']:.5f} lqi={sc_w['log10_qi']:.5f} fc={sc_w['flux_comp_exact']:.5f} mir={sc_w['mirror_exact']:.5f} A={sc_w['aspect']:.5f} fsq={rm_w['fsq_max']:.1e}", flush=True)
                            except Exception as exc:
                                print(f"    SOC a={a_s:.2f} ERR {str(exc)[:80]}", flush=True)
            print(f"[{args.tag}] SMOKE SWEEP DONE elap={time.perf_counter()-t_start:.1f}s prss={VA.max_rss_mib():.0f}M trss={_read_rss_tree_mib():.0f}M", flush=True)
            return 0

        rec_drop_now = float(args.rec_max_dl_drop) if float(args.rec_max_dl_drop) > 0 else min(0.25, max(0.06, 0.01 * sc_cur["L_26"]))
        if phase == "recenter":
            b1_rec_use = min(float(args.b1_rec_max), max(30.0, b1_mult * 1.2))
            lp = solve_recenter_lp_mhd_qi_epi(
                sc_cur=sc_cur, J_c=J_c, qi_epi=qi_epi,
                L26_val=lv26, J_L26=J_L26, L52_val=lv52, J_L52=J_L52, l52_floor=l52_fl,
                bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo,
                base_scale=sob, mn_w=mn_w, hi_mask=hi_mask,
                trust=tr_rec, b1_mult=b1_rec_use, a_cap=a_cap_now,
                max_dL_drop=rec_drop_now,
                lqi_target=float(args.rec_lqi_target), fc_target=float(args.rec_fc_target),
                mir_cap=float(args.rec_mir_cap), well_target=float(args.rec_well_target),
                iota_floor=0.252, x_cur=bc[mask_idx], cliff_cuts=cliff_cuts,
                np_=np_, SS=SS,
            )
        elif phase == "climb_L" and lam_cur > 0.0:
            lp = solve_sobolev_qp_pwl_mhd(
                sc_cur=sc_cur, tgt_vec=tgt_vec, cm_vec=cm_vec,
                J_c=J_c, qi_epi=qi_epi,
                L26_val=lv26, J_L26=J_L26, L52_val=lv52, J_L52=J_L52, l52_floor=l52_fl,
                bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo,
                base_scale=sob, mn_w=mn_w, hi_mask=hi_mask,
                lam=lam_cur, sob_p=int(args.sob_p), mn_w_qp=mn_w_step, u_box=float(args.sob_u_box),
                max_dL_trust=float(args.max_dL_trust),
                slack_pen=4500.0, slack_pen_52=2.0,
                np_=np_, SS=SS, x_cur=bc[mask_idx], cliff_cuts=cliff_cuts,
            )
        else:
            lp = _solve_mhd_lp(
                mode=mode, sc_cur=sc_cur, tgt_vec=tgt_vec, cm_vec=cm_vec,
                J_c=J_c, qi_epi=qi_epi,
                L26_val=lv26, J_L26=J_L26, L52_val=lv52, J_L52=J_L52, l52_floor=l52_fl,
                bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo,
                base_scale=sob, mn_w=mn_w, hi_mask=hi_mask,
                trust=tr, b1_mult=b1_mult, L_floor=l_floor_now,
                max_dL_trust=float(args.max_dL_trust),
                slack_pen=4500.0, slack_pen_L=float(args.slack_pen_L), slack_pen_52=2.0,
                hi_curv_cap=0.70, l1_reg=1e-4, sum_w=0.35, np_=np_, SS=SS,
                x_cur=bc[mask_idx], cliff_cuts=cliff_cuts,
            )
        dx = lp["dx"]
        pred_dL = float(lp["pred_L26"] - sc_cur["L_26"])
        pred_dA = float(lp["pred_dA"])
        pred_dfeas = float(lp["pred_feas"] - sc_cur["feas_est"])

        # Multi-alpha warm HotRestartState screen (1e-13) + optional 1-Step Fletcher SOC (0 extra adjoints!)
        t_scr0 = time.perf_counter()
        scr_list = []
        saved_lg26: dict[float, tuple[Any, dict[str, Any]]] = {}
        early_broke_a1 = False
        for a in ([1.0, 0.5, 0.25] if args.smoke_one_step else alphas):
            bc_t = bc.copy()
            bc_t[mask_idx] += a * dx
            try:
                phi_t = _phiedge_for(bc_t)
                ind_w = tpl_f99_scr.model_copy(update={"rbc": bc_t[0], "zbs": bc_t[1], "phiedge": phi_t})._to_cpp_vmecindata()
                ww = _vmecpp.run(ind_w, initial_state=_vmecpp.HotRestartState(wF_cur, ind_w), max_threads=int(args.threads), verbose=_vmecpp.OutputMode.SILENT).wout
                rm, lg26_w, _, _ = _eval_fast(ww)
                sc_w = _sc_est(rm)
                del ww
                pd_a = _mhd_pred_for_dx(
                    dx, a, sc_cur=sc_cur, J_c=J_c, qi_epi=qi_epi,
                    L26_val=lv26, J_L26=J_L26, bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo, np_=np_,
                )
                r_sc_w = _rec_score(sc_w, float(args.rec_lqi_target), float(args.rec_fc_target), float(args.rec_mir_cap), float(args.rec_well_target))
                cand_item = {
                    "alpha": a, "ok": True, "is_soc": False, "dx_vec": dx, "pred_dL_vec": pred_dL,
                    "pred_dfc_vec": float(lp["pred_dfc"]),
                    **rm, **sc_w, "phi": phi_t, "rec_score": r_sc_w,
                    "p_dlqi_a": pd_a["p_dlqi_a"], "p_dmir_a": pd_a["p_dmir_a"],
                    "lqi_err": (sc_w["log10_qi"] - sc_cur["log10_qi"]) - pd_a["p_dlqi_a"],
                    "mir_err": (sc_w["mirror_exact"] - sc_cur["mirror_exact"]) - pd_a["p_dmir_a"],
                    "fc_err": (sc_w["flux_comp_exact"] - sc_cur["flux_comp_exact"]) - pd_a["p_dfc_a"],
                }
                scr_list.append(cand_item)
                if args.enable_soc and phase == "climb_L" and a in (1.0, 0.55) and rm["fsq_max"] < 1e-12:
                    saved_lg26[a] = (lg26_w, sc_w)
                del lg26_w
                if not args.smoke_one_step and a == 1.0 and rm["fsq_max"] < 1e-12:
                    if phase == "climb_L" and sc_w["feas_est"] <= feas_cap_now - 0.0005 and sc_w["aspect"] <= a_cap_now + a_cap_tol and sc_w["L_26"] > sc_cur["L_26"] + 0.05:
                        early_broke_a1 = True
                        break
                    if phase == "recenter" and ((r_sc_w <= 0.0 and sc_w["feas_est"] <= float(args.rec_feas_done)) or _rec_early_done(sc_w)) and sc_w["L_26"] >= sc_cur["L_26"] - rec_drop_now:
                        early_broke_a1 = True
                        break
                    if phase == "min_A" and sc_w["feas_est"] <= feas_cap_now - 0.0005 and sc_w["L_26"] >= l_floor_now and sc_w["aspect"] < sc_cur["aspect"] - 0.005:
                        early_broke_a1 = True
                        break
            except Exception as exc:
                scr_list.append({"alpha": a, "ok": False, "is_soc": False, "err": str(exc)[:120]})

        # 1-Step Fletcher SOC (0 extra adjoints!): triggered in climb_L when a=1.0 did not early-break!
        soc_diag: dict[str, Any] = {"tried": False, "won": False, "src_a": 0.0, "n_tries": 0, "r_lqi": 0.0, "r_fc": 0.0, "r_L_min": 0.0, "dir_best_L": None, "soc_best_L": None}
        if args.enable_soc and phase == "climb_L" and not early_broke_a1 and saved_lg26:
            dir_feas = [c for c in scr_list if c.get("ok") and c["fsq_max"] < 1e-12 and c["feas_est"] <= feas_cap_now + 0.0005 and c["aspect"] <= a_cap_now + a_cap_tol and c["L_26"] > sc_cur["L_26"] + 1e-4]
            dir_best_L = max((c["L_26"] for c in dir_feas), default=None)
            soc_diag["dir_best_L"] = round(dir_best_L, 5) if dir_best_L is not None else None
            soc_steps_tried += 1
            soc_diag["tried"] = True
            for a_soc in (1.0, 0.55):
                if a_soc not in saved_lg26:
                    continue
                lg_s, sc_s = saved_lg26[a_soc]
                if sc_s["feas_est"] > 0.08 or abs(sc_s["L_26"] - sc_cur["L_26"]) > 3.0:
                    continue
                # Skip SOC from a_soc=0.55 if we already got a strong SOC win from 1.0
                if a_soc < 0.99 and soc_diag["soc_best_L"] is not None and (dir_best_L is None or soc_diag["soc_best_L"] > dir_best_L + 1e-4):
                    break
                # Skip SOC from a_soc=0.55 if direct a=0.55 already passed feasibility cleanly with gain
                if a_soc < 0.99 and sc_s["feas_est"] <= feas_cap_now - 0.0002 and sc_s["aspect"] <= a_cap_now + a_cap_tol and sc_s["L_26"] > sc_cur["L_26"] + 0.04:
                    continue
                soc_sh = compute_soc_shift_mhd(
                    dx_1=a_soc * dx, sc_0=sc_cur, sc_1=sc_s, lg26_1=lg_s, lv26_0=lv26,
                    ij26_all=ij26_all, J_L26=J_L26, J_c=J_c, bv_hi=bv_hi, J_Bhi=J_Bhi,
                    bv_lo=bv_lo, J_Blo=J_Blo, qi_epi=qi_epi, np_=np_,
                )
                soc_diag["src_a"] = a_soc
                soc_diag["r_lqi"] = round(soc_sh["r_lqi"], 5)
                soc_diag["r_fc"] = round(soc_sh["r_fc"], 5)
                soc_diag["r_L_min"] = round(soc_sh["r_L_min"], 5)
                soc_tries_total += 1
                soc_diag["n_tries"] += 1
                try:
                    if lam_cur > 0.0:
                        lam_soc = lam_cur / (a_soc ** 2) if a_soc < 0.99 else lam_cur
                        lp_soc = solve_sobolev_qp_pwl_mhd(
                            sc_cur=sc_cur, tgt_vec=tgt_vec, cm_vec=cm_vec,
                            J_c=J_c, qi_epi=qi_epi,
                            L26_val=lv26, J_L26=J_L26, L52_val=lv52, J_L52=J_L52, l52_floor=l52_fl,
                            bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo,
                            base_scale=sob, mn_w=mn_w, hi_mask=hi_mask,
                            lam=lam_soc, sob_p=int(args.sob_p), mn_w_qp=mn_w_step, u_box=float(args.sob_u_box),
                            max_dL_trust=float(args.max_dL_trust),
                            slack_pen=4500.0, slack_pen_52=2.0,
                            np_=np_, SS=SS, x_cur=bc[mask_idx], cliff_cuts=cliff_cuts, soc_shift=soc_sh,
                        )
                    else:
                        lp_soc = _solve_mhd_lp(
                            mode=mode, sc_cur=sc_cur, tgt_vec=tgt_vec, cm_vec=cm_vec + soc_sh["r_c_norm"],
                            J_c=J_c, qi_epi=qi_epi,
                            L26_val=lv26 + soc_sh["r_L26"], J_L26=J_L26, L52_val=lv52, J_L52=J_L52, l52_floor=l52_fl,
                            bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo,
                            base_scale=sob, mn_w=mn_w, hi_mask=hi_mask,
                            trust=tr * a_soc, b1_mult=b1_mult, L_floor=l_floor_now,
                            max_dL_trust=float(args.max_dL_trust),
                            slack_pen=4500.0, slack_pen_L=float(args.slack_pen_L), slack_pen_52=2.0,
                            hi_curv_cap=0.70, l1_reg=1e-4, sum_w=0.35, np_=np_, SS=SS,
                            x_cur=bc[mask_idx], cliff_cuts=cliff_cuts,
                        )
                    dx_soc = lp_soc["dx"]
                    for a_s in soc_alphas:
                        eff_a = float(a_s) * float(a_soc)
                        bc_t = bc.copy()
                        bc_t[mask_idx] += float(a_s) * dx_soc
                        try:
                            phi_t = _phiedge_for(bc_t)
                            ind_w = tpl_f99_scr.model_copy(update={"rbc": bc_t[0], "zbs": bc_t[1], "phiedge": phi_t})._to_cpp_vmecindata()
                            ww = _vmecpp.run(ind_w, initial_state=_vmecpp.HotRestartState(wF_cur, ind_w), max_threads=int(args.threads), verbose=_vmecpp.OutputMode.SILENT).wout
                            rm_s, _, _, _ = _eval_fast(ww)
                            sc_s2 = _sc_est(rm_s)
                            del ww
                            pd_s = _mhd_pred_for_dx(
                                dx_soc, float(a_s), sc_cur=sc_cur, J_c=J_c, qi_epi=qi_epi,
                                L26_val=lv26, J_L26=J_L26, bv_hi=bv_hi, J_Bhi=J_Bhi, bv_lo=bv_lo, J_Blo=J_Blo, np_=np_,
                            )
                            r_sc_s = _rec_score(sc_s2, float(args.rec_lqi_target), float(args.rec_fc_target), float(args.rec_mir_cap), float(args.rec_well_target))
                            scr_list.append({
                                "alpha": eff_a, "soc_a": float(a_s), "soc_src_a": float(a_soc),
                                "ok": True, "is_soc": True, "dx_vec": dx_soc,
                                "pred_dL_vec": float(lp_soc["pred_L26"] - sc_cur["L_26"]),
                                "pred_dfc_vec": float(lp_soc["pred_dfc"]),
                                **rm_s, **sc_s2, "phi": phi_t, "rec_score": r_sc_s,
                                "p_dlqi_a": pd_s["p_dlqi_a"], "p_dmir_a": pd_s["p_dmir_a"],
                                "lqi_err": (sc_s2["log10_qi"] - sc_cur["log10_qi"]) - pd_s["p_dlqi_a"],
                                "mir_err": (sc_s2["mirror_exact"] - sc_cur["mirror_exact"]) - pd_s["p_dmir_a"],
                                "fc_err": (sc_s2["flux_comp_exact"] - sc_cur["flux_comp_exact"]) - pd_s["p_dfc_a"],
                            })
                            if rm_s["fsq_max"] < 1e-12 and sc_s2["feas_est"] <= feas_cap_now + 0.0005 and sc_s2["aspect"] <= a_cap_now + a_cap_tol and sc_s2["L_26"] > sc_cur["L_26"] + 1e-4:
                                if soc_diag["soc_best_L"] is None or sc_s2["L_26"] > soc_diag["soc_best_L"]:
                                    soc_diag["soc_best_L"] = round(float(sc_s2["L_26"]), 5)
                                if float(a_s) == 1.0 and (dir_best_L is None or sc_s2["L_26"] > dir_best_L + 1e-4):
                                    break
                        except Exception as exc:
                            scr_list.append({"alpha": eff_a, "ok": False, "is_soc": True, "err": str(exc)[:120]})
                except Exception as exc:
                    print(f"    [SOC-ERR] s={step:02d} src_a={a_soc:.2f}: {str(exc)[:100]}", flush=True)
        saved_lg26.clear()
        gc.collect()
        dt_scr = time.perf_counter() - t_scr0

        ok_scr = [c for c in scr_list if c.get("ok") and c["fsq_max"] < 1e-12]
        a_cap_sr = max(a_cap_now + a_cap_tol, sc_cur["aspect"] - 1e-5) if sc_cur["aspect"] > a_cap_now + a_cap_tol else a_cap_now + a_cap_tol
        if phase == "recenter":
            # Accept REC if rec_score strictly drops (or feas drops while fc/lqi stay <= target)
            # AND mir <= 0.2485 AND A <= a_cap_now + a_cap_tol AND L >= L_cur - rec_drop_now
            ranked = [
                c for c in ok_scr
                if (c["rec_score"] < rec_sc_now - 5e-5 or (rec_sc_now <= 0.0 and c["feas_est"] < sc_cur["feas_est"] - 2e-4))
                and c["feas_est"] <= max(sc_cur["feas_est"] + 0.0003, feas_cap_now + 0.0003)
                and c["mirror_exact"] <= float(args.rec_mir_cap) + 0.0008
                and c["aspect"] <= a_cap_sr
                and c["L_26"] >= sc_cur["L_26"] - rec_drop_now - 0.02
            ]
            ranked.sort(key=lambda x: (0 if x["rec_score"] <= 0.0 else 1, x["rec_score"], x["feas_est"], -x["L_26"]))
        elif phase == "climb_L":
            ranked = [c for c in ok_scr if c["feas_est"] <= feas_cap_now + 0.0005 and c["aspect"] <= a_cap_now + a_cap_tol and c["L_26"] > sc_cur["L_26"] + 1e-4]
            ranked.sort(key=lambda x: (0 if x["feas_est"] <= feas_cap_now + 0.0001 else 1, -x["L_26"]))
        elif phase == "snap_feas":
            ranked = [c for c in ok_scr if c["feas_est"] < sc_cur["feas_est"] - 1e-5 and c["aspect"] <= a_cap_sr and c["L_26"] >= l_floor_now - 0.15]
            ranked.sort(key=lambda x: (x["feas_est"], -x["L_26"]))
        else:  # min_A
            ranked = [c for c in ok_scr if c["feas_est"] <= feas_cap_now + 0.0004 and c["L_26"] >= l_floor_now - 0.08 and c["aspect"] < sc_cur["aspect"] - 1e-4]
            ranked.sort(key=lambda x: (0 if x["feas_est"] <= feas_cap_now + 0.0001 else 1, x["aspect"]))

        if args.smoke_one_step and not ranked and ok_scr:
            ranked = [ok_scr[0]]

        # Warm Step-Chaining: 1e-14 warm polish + exact ~2s NetCDF wout reanchor!
        # Full cold ns=(25,51,99) confirm runs ONLY every --cold-every accepted steps (or REC exit)!
        chosen = None
        cold_checked = []
        dt_cold = 0.0
        dt_ra = 0.0
        prev_bc_saved = bc.copy()
        reanchored_this_step = False

        def _reanchor_cur_to_cold(step_i: int, phase_c: str, reason_c: str, trig_dlw: float) -> bool:
            nonlocal wF_cur, wq_cur, phi_cur, sc_raw, sc_cur, lg26, lg52, bm_last2
            nonlocal cur_is_warm_since_cold, n_acc_since_cold, last_cold_state
            nonlocal best_sc, best_exact_cold, cold_reanchor_count, reanchored_this_step, dt_cold
            old_L_c = float(sc_cur["L_26"])
            old_feas_c = float(sc_cur["feas_est"])
            wc_b, phi_b, wq_b, rm_b, sc_b, lg26_b, lg52_b, rec_b, r_ex_b, _ = _run_cold_confirm_and_sync(
                f"{args.tag}_s{step_i}_reanchor_cur", bc, old_L_c, phase_c, step_i, 0.0, bc, rec_sc_now, add_cliff=False,
            )
            dt_cold += rec_b["dt_s"]
            cold_checked.append({**rec_b, "kind": "reanchor_cur", "reason": reason_c})
            if rm_b["fsq_max"] < 1e-13:
                del wF_cur, wq_cur
                wF_cur, wq_cur, phi_cur = wc_b, wq_b, phi_b
                sc_raw, sc_cur, lg26, lg52 = rm_b, dict(sc_b), lg26_b, lg52_b
                bm_last2 = np_.asarray(wF_cur.bmnc[:, -2:], dtype=np_.float64).copy()
                cur_is_warm_since_cold = False
                n_acc_since_cold = 0
                last_cold_state = {"bc": bc.copy()}
                if r_ex_b and r_ex_b.get("ok"):
                    _update_best_cold(bc, sc_b, phase_c, mode)
                cur_sha_c = canonical_boundary_sha256(_bc_to_json(bc))
                if cur_sha_c == best_sha:
                    best_sc = dict(sc_b)
                    best_exact_cold = bool(r_ex_b and r_ex_b.get("ok"))
                cold_reanchor_count += 1
                reanchored_this_step = True
                cold_reanchor_log.append({
                    "step": step_i, "phase": phase_c, "reason": reason_c,
                    "trig_dLw": round(trig_dlw, 5),
                    "old_warm_L": round(old_L_c, 5), "new_cold_L": round(sc_b["L_26"], 5),
                    "dLw_base": round(old_L_c - sc_b["L_26"], 5),
                    "old_feas": round(old_feas_c, 6), "new_feas": round(sc_b["feas_est"], 6),
                    "dt_s": rec_b["dt_s"],
                })
                print(
                    f"    [COLD-REANCHOR #{cold_reanchor_count}] s={step_i:02d} ({reason_c}) "
                    f"cur L: {old_L_c:.5f} -> {sc_b['L_26']:.5f} (dLw_base={old_L_c-sc_b['L_26']:+.5f}, trig_dLw={trig_dlw:+.5f}) "
                    f"feas: {old_feas_c:.6f} -> {sc_b['feas_est']:.6f} dt={rec_b['dt_s']}s",
                    flush=True,
                )
                gc.collect()
                return True
            del wc_b, wq_b
            gc.collect()
            return False

        for cand_w in ranked[:2]:
            a_try = float(cand_w["alpha"])
            dx_use = cand_w.get("dx_vec", dx)
            a_apply = float(cand_w["soc_a"]) if cand_w.get("is_soc") else a_try
            bc_try = bc.copy()
            bc_try[mask_idx] += a_apply * dx_use
            phi_try = float(cand_w["phi"])
            t_p0 = time.perf_counter()
            try:
                ind_p = tpl_f99_pol.model_copy(update={"rbc": bc_try[0], "zbs": bc_try[1], "phiedge": phi_try})._to_cpp_vmecindata()
                wp = _vmecpp.run(ind_p, initial_state=_vmecpp.HotRestartState(wF_cur, ind_p), max_threads=int(args.threads), verbose=_vmecpp.OutputMode.SILENT).wout
                rm_p, lg26_p, lg52_p, wq_p = _eval_fast(wp)
                sc_p = _sc_est(rm_p)
                r_ex_w = None
                if rm_p["fsq_max"] < 1e-13:
                    w_tag = f"{args.tag}_s{step}_w{int(a_try*1000)}" + ("_soc" if cand_w.get("is_soc") else "")
                    with _cold_confirm_lock():
                        r_ex_w = run_wout_subprocess_eval(_bc_to_json(bc_try), wp, w_tag, timeout_s=60.0)
                    if r_ex_w.get("ok"):
                        _apply_exact(sc_p, rm_p, r_ex_w)
                dt_ra += time.perf_counter() - t_p0
                r_sc_p = _rec_score(sc_p, float(args.rec_lqi_target), float(args.rec_fc_target), float(args.rec_mir_cap), float(args.rec_well_target))

                if phase == "recenter":
                    ok_w = (
                        rm_p["fsq_max"] < 1e-13
                        and (r_sc_p < rec_sc_now - 2e-5 or (rec_sc_now <= 0.0 and sc_p["feas_est"] < sc_cur["feas_est"] - 1e-4))
                        and sc_p["feas_est"] <= max(sc_cur["feas_est"] + 0.0002, feas_cap_now + 0.0002)
                        and sc_p["mirror_exact"] <= float(args.rec_mir_cap) + 0.0005
                        and sc_p["aspect"] <= a_cap_sr
                        and sc_p["L_26"] >= sc_cur["L_26"] - rec_drop_now - 0.02
                    )
                elif phase == "climb_L":
                    ok_w = rm_p["fsq_max"] < 1e-13 and sc_p["feas_est"] <= feas_cap_now + 1e-6 and sc_p["aspect"] <= a_cap_now + a_cap_tol and sc_p["L_26"] > sc_cur["L_26"] + 1e-4
                elif phase == "snap_feas":
                    ok_w = rm_p["fsq_max"] < 1e-13 and sc_p["feas_est"] < sc_cur["feas_est"] - 1e-5 and sc_p["aspect"] <= a_cap_sr and sc_p["L_26"] >= l_floor_now - 0.15
                else:
                    ok_w = rm_p["fsq_max"] < 1e-13 and sc_p["feas_est"] <= feas_cap_now + 1e-6 and sc_p["L_26"] >= l_floor_now - 0.08 and sc_p["aspect"] < sc_cur["aspect"] - 1e-4

                if not ok_w:
                    del wp, wq_p
                    gc.collect()
                    continue

                # Determine whether to run full cold ns=(25,51,99) confirm NOW
                rec_will_finish = (phase == "recenter") and ((r_sc_p <= 0.0 and sc_p["feas_est"] <= float(args.rec_feas_done)) or _rec_early_done(sc_p))
                snap_will_switch = (mode == "snap_feas" and args.auto_switch_climb_L and sc_p["feas_est"] <= float(args.switch_feas))
                need_cold = args.smoke_one_step or (n_acc_since_cold + 1 >= int(args.cold_every)) or rec_will_finish or snap_will_switch
                if need_cold:
                    warm_L_ref = float(sc_p["L_26"])
                    wc, phi_c, wq_c, rm_c, sc_c, lg26_c, lg52_c, rec_c, r_ex_c, is_cliff = _run_cold_confirm_and_sync(
                        f"{args.tag}_s{step}_c{int(a_try*1000)}", bc_try, warm_L_ref, phase, step, a_try, prev_bc_saved, r_sc_p,
                    )
                    dt_cold += rec_c["dt_s"]
                    cold_checked.append(rec_c)
                    del wp, wq_p
                    gc.collect()
                    if is_cliff:
                        print(f"    [CLIFF-CUT] s={step:02d} a={a_try:.3f} dLw={rec_c['dLw']:+.5f} am={rec_c['am']} cuts={len(cliff_cuts)}", flush=True)
                    bc_cold_upd = False
                    if rm_c["fsq_max"] < 1e-13 and r_ex_c and r_ex_c.get("ok"):
                        jac_cand = {
                            "J_c": J_c.copy(),
                            "qi_epi": {k_: (v_.copy() if hasattr(v_, "copy") else v_) for k_, v_ in qi_epi.items()},
                            "J_L26": J_L26.copy(), "J_L52": J_L52.copy(), "lv52": lv52.copy(),
                            "ij26_all": list(ij26_all), "bv_hi": bv_hi.copy(), "J_Bhi": J_Bhi.copy(),
                            "bv_lo": bv_lo.copy(), "J_Blo": J_Blo.copy(), "sob": sob.copy(),
                            "l52_fl": float(l52_fl), "x_jac": prev_bc_saved[mask_idx].copy(),
                            "x_best": bc_try[mask_idx].copy(),
                        }
                        bc_cold_upd = _update_best_cold(bc_try, sc_c, phase, mode, jac_cand)
                    # v7.1 Cold Re-Anchor Fix: if cur is a warm13 estimate and cold confirm saw dLw > 0.025 (or best_cold updated),
                    # re-anchor sc_cur to exact cold L_26 so an inflated warm13 baseline NEVER rejects a genuine cold improvement!
                    dlw_trig = float(rec_c["dLw"]) > float(args.cold_reanchor_dlw)
                    if cur_is_warm_since_cold and (dlw_trig or bc_cold_upd):
                        need_reanchor_base = (
                            (phase == "climb_L" and (not is_cliff) and rm_c["fsq_max"] < 1e-13 and sc_c["feas_est"] <= feas_cap_now + 1e-6 and sc_c["aspect"] <= a_cap_now + a_cap_tol and sc_c["L_26"] <= sc_cur["L_26"] + 1e-4)
                            or (phase == "recenter" and (not is_cliff) and rm_c["fsq_max"] < 1e-13 and sc_c["L_26"] < sc_cur["L_26"] - rec_drop_now - 0.02)
                            or (phase == "snap_feas" and (not is_cliff) and rm_c["fsq_max"] < 1e-13 and sc_c["feas_est"] >= sc_cur["feas_est"] - 1e-5)
                        )
                        if need_reanchor_base:
                            _reanchor_cur_to_cold(step, phase, "dLw_or_best_cold", float(rec_c["dLw"]))
                            rec_sc_now = _rec_score(sc_cur, float(args.rec_lqi_target), float(args.rec_fc_target), float(args.rec_mir_cap), float(args.rec_well_target))
                    # Check cold acceptance against (now exact-cold if re-anchored!) baseline sc_cur
                    r_sc_c = _rec_score(sc_c, float(args.rec_lqi_target), float(args.rec_fc_target), float(args.rec_mir_cap), float(args.rec_well_target))
                    if phase == "recenter":
                        ok_c = (not is_cliff) and rm_c["fsq_max"] < 1e-13 and (r_sc_c < rec_sc_now - 2e-5 or sc_c["feas_est"] < sc_cur["feas_est"] - 1e-4) and sc_c["feas_est"] <= max(sc_cur["feas_est"] + 0.0002, feas_cap_now + 0.0002) and sc_c["L_26"] >= sc_cur["L_26"] - rec_drop_now - 0.02
                    elif phase == "climb_L":
                        ok_c = (not is_cliff) and rm_c["fsq_max"] < 1e-13 and sc_c["feas_est"] <= feas_cap_now + 1e-6 and sc_c["aspect"] <= a_cap_now + a_cap_tol and sc_c["L_26"] > sc_cur["L_26"] + 1e-4
                    elif phase == "snap_feas":
                        ok_c = (not is_cliff) and rm_c["fsq_max"] < 1e-13 and sc_c["feas_est"] < sc_cur["feas_est"] - 1e-5 and sc_c["aspect"] <= a_cap_sr and sc_c["L_26"] >= l_floor_now - 0.15
                    else:
                        ok_c = (not is_cliff) and rm_c["fsq_max"] < 1e-13 and sc_c["feas_est"] <= feas_cap_now + 1e-6 and sc_c["L_26"] >= l_floor_now - 0.08 and sc_c["aspect"] < sc_cur["aspect"] - 1e-4
                    if ok_c:
                        if cur_is_warm_since_cold and (dlw_trig or bc_cold_upd):
                            cold_reanchor_count += 1
                            cold_reanchor_log.append({
                                "step": step, "phase": phase, "reason": "accept_cold_sync",
                                "trig_dLw": round(float(rec_c["dLw"]), 5),
                                "old_warm_L": round(float(sc_cur["L_26"]), 5), "new_cold_L": round(float(sc_c["L_26"]), 5),
                                "dLw_base": round(float(sc_cur["L_26"] - sc_c["L_26"]), 5),
                                "old_feas": round(float(sc_cur["feas_est"]), 6), "new_feas": round(float(sc_c["feas_est"]), 6),
                                "dt_s": rec_c["dt_s"],
                            })
                            print(
                                f"    [COLD-REANCHOR #{cold_reanchor_count}] s={step:02d} (accept_cold_sync) "
                                f"L: {sc_cur['L_26']:.5f} -> {sc_c['L_26']:.5f} (dLw_cand={rec_c['dLw']:+.5f}, best_cold_upd={int(bc_cold_upd)})",
                                flush=True,
                            )
                        chosen = (a_try, bc_try, phi_c, wc, wq_c, rm_c, sc_c, lg26_c, lg52_c, r_ex_c, cand_w, True)
                        break
                    del wc, wq_c
                    gc.collect()
                else:
                    # Accept warm-chained step with exact wout 0.2.6 reanchor!
                    _maybe_bank(f"{args.tag}_s{step:02d}_{phase}_w{a_try:.3f}", bc_try, sc_p, phase, rm_p["argmin_26"], rm_p["fsq_max"])
                    chosen = (a_try, bc_try, phi_try, wp, wq_p, rm_p, sc_p, lg26_p, lg52_p, r_ex_w, cand_w, False)
                    break
            except Exception as exc:
                cold_checked.append({"a": a_try, "err": str(exc)[:140]})

        if chosen is not None:
            best_a, bc_new, phi_new, wF_new, wq_new, rm_new, sc_new, lg26_new, lg52_new, r_ex_win, cand_win, was_cold = chosen
            act_dL = float(sc_new["L_26"] - sc_cur["L_26"])
            act_dA = float(sc_new["aspect"] - sc_cur["aspect"])
            act_dlqi = float(sc_new["log10_qi"] - sc_cur["log10_qi"])
            act_dfc = float(sc_new["flux_comp_exact"] - sc_cur["flux_comp_exact"])
            act_dmir = float(sc_new["mirror_exact"] - sc_cur["mirror_exact"])
            act_dfeas = float(sc_new["feas_est"] - sc_cur["feas_est"])
            r_sc_new = _rec_score(sc_new, float(args.rec_lqi_target), float(args.rec_fc_target), float(args.rec_mir_cap), float(args.rec_well_target))
            if phase == "climb_L":
                p_dL_ref = float(cand_win.get("pred_dL_vec", pred_dL))
                a_ref = float(cand_win["soc_a"]) if cand_win.get("is_soc") else best_a
                rho = act_dL / max(a_ref * p_dL_ref, 1e-6)
            elif phase == "recenter":
                rho = (rec_sc_now - r_sc_new) / max(best_a * max(rec_sc_now - lp["s_t"], 1e-6), 1e-6)
            elif phase == "snap_feas":
                rho = act_dfeas / min(best_a * pred_dfeas, -1e-6)
            else:
                rho = act_dA / min(best_a * pred_dA, -1e-6)

            win_is_soc = bool(cand_win.get("is_soc", False))
            if win_is_soc:
                soc_wins_total += 1
                soc_diag["won"] = True

            if r_ex_win is not None and r_ex_win.get("ok"):
                off_lqi = float(r_ex_win["log10_qi_026"]) - float(rm_new["log10_qi_jax"])
                off_mir = float(r_ex_win["mir_026"]) - float(rm_new["mirror_jax"])
                off_fc = float(r_ex_win["fc_026"]) - float(rm_new["fc_sm_jax"])
                off_well = float(r_ex_win["well_026"]) - float(rm_new["well_jax"])
                if not was_cold:
                    reanchor_log.append({
                        "step": step, "kind": "warm_wout", "phase": phase,
                        "feas_026": r_ex_win["feas_026"], "L_26": r_ex_win["L_26_026"], "A": r_ex_win["A"],
                        "dt": r_ex_win["timings_s"]["total"],
                    })

            ex_lqi = act_dlqi - cand_win["p_dlqi_a"]
            ex_mir = act_dmir - cand_win["p_dmir_a"]
            a_fc_ref = float(cand_win["soc_a"]) if cand_win.get("is_soc") else best_a
            ex_fc = act_dfc - a_fc_ref * float(cand_win.get("pred_dfc_vec", lp["pred_dfc"]))
            buf_lqi = max(0.0001, min(0.008, 0.5 * buf_lqi + 0.5 * max(0.0, ex_lqi)))
            buf_mir = max(0.00001, min(0.001, 0.5 * buf_mir + 0.5 * max(0.0, ex_mir)))
            buf_fc = max(0.0002, min(0.008, 0.5 * buf_fc + 0.5 * max(0.0, ex_fc)))

            bc, phi_cur = bc_new, phi_new
            del wF_cur, wq_cur
            wF_cur, wq_cur = wF_new, wq_new
            bm_last2 = np_.asarray(wF_cur.bmnc[:, -2:], dtype=np_.float64).copy()
            lg26, lg52, sc_raw, sc_cur = lg26_new, lg52_new, rm_new, sc_new
            gc.collect()

            n_acc += 1
            stall = 0
            if was_cold:
                n_acc_since_cold = 0
                cur_is_warm_since_cold = False
                last_cold_state = {"bc": bc.copy()}
            else:
                n_acc_since_cold += 1
                cur_is_warm_since_cold = True

            if phase == "recenter":
                n_rec_done += 1
                rec_steps_in_cycle += 1
                rec_rej_streak = 0
                if best_a >= 0.55:
                    tr_rec = min(float(args.tr_max), tr_rec * 1.25)
                elif best_a >= 0.25:
                    tr_rec = min(float(args.tr_max), tr_rec * 1.05)
                else:
                    tr_rec = max(float(args.tr_min), tr_rec * 0.85)
                if (r_sc_new <= 0.0 and sc_cur["feas_est"] <= float(args.rec_feas_done)) or _rec_early_done(sc_cur) or rec_steps_in_cycle >= int(args.rec_max_consec):
                    in_rec = False
                    n_cycles += 1
                    rec_steps_in_cycle = 0
                    cli_since_rec = 0
                    cli_rej_streak = 0
                    a_small_streak = 0
                    tr = max(tr, float(args.tr_cli_after_rec))
                    b1_mult = b1_init
                    if float(args.sobolev_qp_lam) > 0.0:
                        lam_cur = max(float(args.sob_lam_min), min(lam_cur, float(args.sobolev_qp_lam)))
                    print(f"    [CYCLE #{n_cycles}] REC->CLI feas={sc_cur['feas_est']:.5f} lqi={sc_cur['log10_qi']:.5f} fc={sc_cur['flux_comp_exact']:.5f} mir={sc_cur['mirror_exact']:.5f} L={sc_cur['L_26']:.5f}", flush=True)
            else:
                cli_since_rec += 1
                cli_rej_streak = 0
                if best_a <= 0.125:
                    a_small_streak += 1
                else:
                    a_small_streak = 0
                if lam_cur > 0.0 and phase == "climb_L":
                    open_interior = (
                        float(args.sob_lam_open_floor) > 0.0
                        and float(sc_cur["flux_comp_exact"]) < 0.85
                        and float(sc_cur["well"]) > 0.002
                        and rho >= 0.70
                    )
                    lam_floor_now = (
                        min(float(args.sob_lam_min), float(args.sob_lam_open_floor))
                        if open_interior
                        else float(args.sob_lam_min)
                    )
                    lam_prev = lam_cur
                    if best_a >= 0.70 and rho >= 0.35:
                        lam_cur = max(lam_floor_now, lam_cur * 0.70)
                    elif best_a >= 0.50 and rho >= 0.20:
                        lam_cur = max(lam_floor_now, lam_cur * 0.85)
                    elif best_a >= 0.25:
                        lam_cur = min(float(args.sob_lam_max), max(lam_floor_now, lam_cur * (0.95 if rho >= 0.35 else 1.15)))
                    else:
                        lam_cur = min(float(args.sob_lam_max), lam_cur * 1.40)
                    if open_interior and lam_cur < float(args.sob_lam_min) - 1e-9 and lam_cur < lam_prev - 1e-9:
                        print(f"    [LAM-OPEN] {lam_prev:.3f}->{lam_cur:.3f} (floor={lam_floor_now:.1f}, fc={sc_cur['flux_comp_exact']:.4f}<0.85, well={sc_cur['well']:+.5f}>0.002, rho={rho:+.2f})", flush=True)
                if best_a >= 0.55 and rho >= 0.35:
                    tr = min(float(args.tr_max), tr * 1.30)
                    b1_mult = min(b1_init, b1_mult * 1.15)
                elif best_a >= 0.25 and rho >= 0.15:
                    tr = min(float(args.tr_max), tr * 1.05)
                else:
                    tr = max(float(args.tr_min), tr * 0.80)

                if args.enable_rec and mode == "climb_L":
                    wall_hit = (
                        sc_cur["feas_est"] >= 0.0080
                        or sc_cur["log10_qi"] >= -3.472
                        or sc_cur["flux_comp_exact"] >= 0.903
                        or a_small_streak >= 2
                    )
                    need_rec_room = (sc_cur["feas_est"] >= 0.0045 or sc_cur["flux_comp_exact"] >= 0.896 or sc_cur["log10_qi"] >= -3.488)
                    if wall_hit and need_rec_room and (cli_since_rec >= 2 or sc_cur["feas_est"] >= 0.0080 or sc_cur["flux_comp_exact"] >= 0.903):
                        in_rec = True
                        rec_steps_in_cycle = 0
                        rec_rej_streak = 0
                        a_small_streak = 0
                        tr_rec = max(tr_rec, float(args.tr_rec_init))
                        print(f"    [WALL-TRIG] CLI->REC feas={sc_cur['feas_est']:.5f} lqi={sc_cur['log10_qi']:.5f} fc={sc_cur['flux_comp_exact']:.5f} mir={sc_cur['mirror_exact']:.5f} L={sc_cur['L_26']:.5f}", flush=True)

            if phase != "recenter" and (_is_better_best(sc_cur, best_sc, mode) or (was_cold and (not best_exact_cold) and canonical_boundary_sha256(_bc_to_json(bc)) == best_cold_sha)):
                best_bc, best_sc = bc.copy(), dict(sc_cur)
                best_sha = canonical_boundary_sha256(_bc_to_json(best_bc))
                best_exact_cold = bool(chosen is not None and chosen[-1])
                best_jac_snap = {
                    "J_c": J_c.copy(),
                    "qi_epi": {k_: (v_.copy() if hasattr(v_, "copy") else v_) for k_, v_ in qi_epi.items()},
                    "J_L26": J_L26.copy(), "J_L52": J_L52.copy(), "lv52": lv52.copy(),
                    "ij26_all": list(ij26_all), "bv_hi": bv_hi.copy(), "J_Bhi": J_Bhi.copy(),
                    "bv_lo": bv_lo.copy(), "J_Blo": J_Blo.copy(), "sob": sob.copy(),
                    "l52_fl": float(l52_fl), "x_jac": prev_bc_saved[mask_idx].copy(),
                    "x_best": best_bc[mask_idx].copy(),
                }
            elif phase == "recenter" and mode == "climb_L" and sc_cur["feas_est"] <= feas_cap_now + 1e-6 and sc_cur["aspect"] <= a_cap_now + a_cap_tol and (sc_cur["L_26"] > best_sc["L_26"] or (was_cold and (not best_exact_cold) and canonical_boundary_sha256(_bc_to_json(bc)) == best_cold_sha)):
                best_bc, best_sc = bc.copy(), dict(sc_cur)
                best_sha = canonical_boundary_sha256(_bc_to_json(best_bc))
                best_exact_cold = bool(chosen is not None and chosen[-1])
                best_jac_snap = {
                    "J_c": J_c.copy(),
                    "qi_epi": {k_: (v_.copy() if hasattr(v_, "copy") else v_) for k_, v_ in qi_epi.items()},
                    "J_L26": J_L26.copy(), "J_L52": J_L52.copy(), "lv52": lv52.copy(),
                    "ij26_all": list(ij26_all), "bv_hi": bv_hi.copy(), "J_Bhi": J_Bhi.copy(),
                    "bv_lo": bv_lo.copy(), "J_Blo": J_Blo.copy(), "sob": sob.copy(),
                    "l52_fl": float(l52_fl), "x_jac": prev_bc_saved[mask_idx].copy(),
                    "x_best": best_bc[mask_idx].copy(),
                }
            elif best_jac_snap is None and mode == "climb_L":
                best_jac_snap = {
                    "J_c": J_c.copy(),
                    "qi_epi": {k_: (v_.copy() if hasattr(v_, "copy") else v_) for k_, v_ in qi_epi.items()},
                    "J_L26": J_L26.copy(), "J_L52": J_L52.copy(), "lv52": lv52.copy(),
                    "ij26_all": list(ij26_all), "bv_hi": bv_hi.copy(), "J_Bhi": J_Bhi.copy(),
                    "bv_lo": bv_lo.copy(), "J_Blo": J_Blo.copy(), "sob": sob.copy(),
                    "l52_fl": float(l52_fl), "x_jac": prev_bc_saved[mask_idx].copy(),
                    "x_best": best_bc[mask_idx].copy(),
                }
            status = "ACC"
        else:
            win_is_soc = False
            best_a = act_dL = act_dA = act_dlqi = act_dfc = act_dmir = act_dfeas = rho = 0.0
            stall += 1
            if not ranked and mode == "climb_L" and cur_is_warm_since_cold and stall >= 1 and (not reanchored_this_step):
                _reanchor_cur_to_cold(step, phase, "empty_ranked", 0.0)
            if ok_scr:
                bk = min(ok_scr, key=lambda c: c["rec_score"] if phase == "recenter" else (c["feas_est"] if phase == "snap_feas" else -c["L_26"]))
                print(f"    [REJ-DIAG] {phase} best_warm a={bk['alpha']:.3f} soc={int(bk.get('is_soc',False))} feas={bk['feas_est']:.6f} lqi={bk['log10_qi']:.5f}(err={bk['lqi_err']:+.5f}) mir={bk['mirror_exact']:.5f} fc={bk['flux_comp_exact']:.5f} A={bk['aspect']:.5f} L={bk['L_26']:.5f}", flush=True)
            if phase == "recenter":
                rec_rej_streak += 1
                tr_rec = max(float(args.tr_min), tr_rec * 0.55)
                if rec_rej_streak >= 2:
                    in_rec = False
                    n_cycles += 1
                    rec_steps_in_cycle = 0
                    rec_rej_streak = 0
                    cli_since_rec = 0
                    tr = max(float(args.tr_min), float(args.tr_cli_after_rec) * 0.5)
                    print(f"    [REC-EXIT] 2 REJ -> CLI (cycle #{n_cycles})", flush=True)
            else:
                cli_rej_streak += 1
                if lam_cur > 0.0 and phase == "climb_L" and (not reanchored_this_step):
                    lam_cur = min(float(args.sob_lam_max), lam_cur * 1.85)
                tr = max(float(args.tr_min), tr * 0.55)
                b1_mult = max(12.0, b1_mult * 0.65)
                if args.enable_rec and mode == "climb_L" and cli_rej_streak >= 1 and (sc_cur["feas_est"] >= 0.0060 or sc_cur["flux_comp_exact"] >= 0.895 or sc_cur["log10_qi"] >= -3.485):
                    in_rec = True
                    rec_steps_in_cycle = 0
                    rec_rej_streak = 0
                    tr_rec = max(tr_rec, float(args.tr_rec_init))
                    print(f"    [REJ-TRIG] CLI->REC feas={sc_cur['feas_est']:.5f} lqi={sc_cur['log10_qi']:.5f} fc={sc_cur['flux_comp_exact']:.5f} mir={sc_cur['mirror_exact']:.5f}", flush=True)
            status = "REJ"

        tree_rss = _read_rss_tree_mib()
        peak_tree_rss = max(peak_tree_rss, tree_rss)
        par_rss = round(VA.max_rss_mib(), 0)
        h = {
            "step": step, "mode": mode, "phase": phase, "status": status, "a": best_a,
            "is_soc": win_is_soc, "soc": soc_diag,
            "lam": round(lam_cur, 4) if lam_cur > 0.0 else 0.0,
            "hi_frac": round(float(lp.get("hi_frac", 0.0)), 3) if "hi_frac" in lp else None,
            "v_at_box": int(lp.get("v_at_box", 0)) if "v_at_box" in lp else None,
            "tr": round(tr_rec if phase == "recenter" else tr, 6),
            "lp": lp["tag"], "cuts": len(cliff_cuts), "n_rec": n_rec_done, "n_cyc": n_cycles,
            "cold_chk": bool(cold_checked), "c_min": round(qi_epi["c_min"], 3), "c_max": round(qi_epi["c_max"], 3),
            "q_gaps": [qi_epi["hi_gap2"], qi_epi["lo_gap2"]],
            "pred_dL": round(pred_dL, 5), "act_dL": round(act_dL, 5),
            "pred_dA": round(pred_dA, 5), "act_dA": round(act_dA, 5),
            "pred_dlqi": round(lp["pred_dlqi"], 6), "act_dlqi": round(act_dlqi, 6),
            "pred_dfc": round(lp["pred_dfc"], 5), "act_dfc": round(act_dfc, 5),
            "pred_dmir": round(lp["pred_dmir"], 5), "act_dmir": round(act_dmir, 5),
            "pred_dfeas": round(pred_dfeas, 6), "act_dfeas": round(act_dfeas, 6),
            "rho": round(rho, 3), "A": round(sc_cur["aspect"], 5), "L_26": round(sc_cur["L_26"], 5),
            "L_52": round(sc_cur["L_52"], 5), "feas": round(sc_cur["feas_est"], 6),
            "iota": round(sc_cur["iota_nfp"], 5), "lqi": round(sc_cur["log10_qi"], 5),
            "mir": round(sc_cur["mirror_exact"], 5), "fc": round(sc_cur["flux_comp_exact"], 5),
            "well": round(sc_cur["well"], 6), "slacks": [round(s, 6) for s in lp["slacks"]],
            "max_res": max_res, "sf04_fsq": sf04_fsq,
            "dt_adj": dt_adj, "dt_scr": round(dt_scr, 2), "dt_ra": round(dt_ra, 2), "dt_cold": round(dt_cold, 2),
            "prss": par_rss, "trss": tree_rss, "cold_checked": cold_checked,
        }
        history.append(h)
        ph_short = "REC" if phase == "recenter" else ("CLI" if phase == "climb_L" else phase[:4].upper())
        soc_str = "+SOC" if win_is_soc else (f"(sT={soc_diag['n_tries']})" if soc_diag["tried"] else "")
        lam_str = f"lam={lam_cur:.3g}" if (phase == "climb_L" and lam_cur > 0.0) else f"tr={h['tr']:.2e}"
        print(
            f"[{args.tag}] s={step:02d} {ph_short}{soc_str} {status} a={best_a:.3f} {lam_str} c={n_cycles} "
            f"A={sc_cur['aspect']:.4f} L={sc_cur['L_26']:.4f} (p={pred_dL:+.3f},a={act_dL:+.3f}) "
            f"feas={sc_cur['feas_est']:.5f} lqi={sc_cur['log10_qi']:.4f} mir={sc_cur['mirror_exact']:.4f} fc={sc_cur['flux_comp_exact']:.4f} well={sc_cur['well']:+.5f} "
            f"rho={rho:+.2f} dt={dt_adj}+{dt_scr:.1f}+{dt_ra:.1f}+{dt_cold:.1f}s lrss={tree_rss:.0f}M elap={time.perf_counter()-t_start:.0f}s",
            flush=True,
        )
        for cc in cold_checked:
            if "err" in cc:
                print(f"    COLD a={cc['a']:.3f} ERR: {cc['err']}", flush=True)
            else:
                print(f"    COLD a={cc['a']:.3f} ex={int(cc['exact'])} dLw={cc['dLw']:+.5f} cliff={int(cc['cliff'])} A={cc['A']:.5f} L={cc['L_26']:.5f} feas={cc['feas']:.6f} lqi={cc['lqi']:.5f} mir={cc['mir']:.5f} fc={cc['fc']:.5f} well={cc['well']:+.6f} fsq={cc['fsq_max']:.1e} dt={cc['dt_s']}s", flush=True)

        if args.auto_switch_min_a and mode == "snap_feas" and sc_cur["exact_0411"] and sc_cur["feas_est"] <= float(args.switch_feas):
            print(f"[{args.tag}] AUTO-SWITCH snap_feas -> min_A! exact feas={sc_cur['feas_est']:.6f} <= {args.switch_feas} A={sc_cur['aspect']:.5f} L={sc_cur['L_26']:.5f}", flush=True)
            mode = "min_A"
            switched_min_a = True
            l_floor_now = float(args.switch_l_floor)
            feas_cap_now = float(args.switch_feas_cap)
            tr = max(float(args.tr_init), 1.5e-3)
            stall = 0
            best_bc, best_sc = bc.copy(), dict(sc_cur)
            best_sha = canonical_boundary_sha256(_bc_to_json(best_bc))

        if args.auto_switch_climb_L and mode == "snap_feas" and sc_cur["exact_0411"] and sc_cur["feas_est"] <= float(args.switch_feas):
            print(f"[{args.tag}] AUTO-SWITCH snap_feas -> climb_L! exact feas={sc_cur['feas_est']:.6f} <= {args.switch_feas} A={sc_cur['aspect']:.5f} L={sc_cur['L_26']:.5f} fc={sc_cur['flux_comp_exact']:.5f} mir={sc_cur['mirror_exact']:.5f} well={sc_cur['well']:+.6f}", flush=True)
            mode = "climb_L"
            switched_climb_L = True
            feas_cap_now = float(args.switch_feas_cap)
            in_rec = False
            rec_steps_in_cycle = 0
            rec_rej_streak = 0
            cli_since_rec = 0
            cli_rej_streak = 0
            a_small_streak = 0
            tr = max(float(args.tr_init), 2.5e-3)
            b1_mult = b1_init
            if float(args.sobolev_qp_lam) > 0.0:
                lam_cur = float(args.sobolev_qp_lam)
            alphas = [1.0, 0.55, 0.25, 0.10, 0.03, 0.01]
            stall = 0
            best_bc, best_sc = bc.copy(), dict(sc_cur)
            best_sha = canonical_boundary_sha256(_bc_to_json(best_bc))
            best_exact_cold = bool(chosen is not None and chosen[-1])
            best_cold_bc, best_cold_sc, best_cold_sha = bc.copy(), dict(sc_cur), best_sha
            best_cold_jac_snap = None

        bank_items = sorted(bank.values(), key=lambda z: (z["sc"]["feas_est"] > 0.0085, -z["sc"]["L_26"] if mode == "climb_L" else z["sc"]["aspect"]))[:80]
        save_atomic(Path(args.bank_out), {"tag": args.tag, "count": len(bank), "items": bank_items})
        save_atomic(Path(args.out), {
            "ok": True, "tag": args.tag, "mode_init": args.mode, "mode_final": mode,
            "switched_min_a": switched_min_a, "switched_climb_L": switched_climb_L, "in_progress": True,
            "elapsed_s": round(time.perf_counter() - t_start, 2),
            "peak_parent_rss_mib": round(VA.max_rss_mib(), 1),
            "peak_tree_rss_mib": round(peak_tree_rss, 1),
            "n_steps": step, "n_acc": n_acc, "n_rec_done": n_rec_done, "n_cycles": n_cycles,
            "n_cliffs": total_cliff_hits, "nfp": nfp,
            "sobolev_qp_lam_init": float(args.sobolev_qp_lam), "sobolev_qp_lam_final": float(lam_cur),
            "sob_lam_min": float(args.sob_lam_min), "sob_lam_open_floor": float(args.sob_lam_open_floor),
            "soc_enabled": bool(args.enable_soc), "soc_tries_total": soc_tries_total,
            "soc_wins_total": soc_wins_total, "soc_steps_tried": soc_steps_tried,
            "seed_sha": seed_sha, "seed_sc": seed_sc,
            "best_sha": best_sha, "best_sc": best_sc, "best_exact_cold": best_exact_cold,
            "best_cold_sha": best_cold_sha, "best_cold_sc": best_cold_sc,
            "cold_reanchor_count": cold_reanchor_count, "cold_reanchor_log": cold_reanchor_log,
            "best_boundary_json": _bc_to_json(best_bc),
            "best_cold_boundary_json": _bc_to_json(best_cold_bc),
            "cur_sc": sc_cur,
            "cur_boundary_json": _bc_to_json(bc),
            "offsets": {"lqi": off_lqi, "mir": off_mir, "fc": off_fc, "well": off_well},
            "reanchor_log": reanchor_log, "history": history,
        })

    # End-of-slot cold15 confirm + 3-iter modified-Newton Fletcher SOC polish (0 extra adjoints!)
    def _pol_clean(sc_d: dict[str, Any], fsq_v: float) -> bool:
        return bool(fsq_v <= 1e-15 and sc_d["feas_est"] <= 0.0085 and sc_d["aspect"] <= a_cap_now)

    def _pol_pen(sc_d: dict[str, Any], fsq_v: float) -> float:
        return (
            max(0.0, sc_d["aspect"] - a_cap_now) / 0.001
            + max(0.0, sc_d["feas_est"] - 0.0085) / 0.0005
            + (0.0 if fsq_v <= 1e-15 else 5.0)
        )

    if not args.smoke_one_step:
        warm_best_sc_ref = dict(best_sc)
        try:
            print(f"[{args.tag}] End-of-slot cold15 confirm on best_bc (pre L={best_sc['L_26']:.5f}, A={best_sc['aspect']:.5f}, feas={best_sc['feas_est']:.6f})...", flush=True)
            wc_f, phi_f, wq_f, rm_f, sc_f, lg26_f, lg52_f, rec_f, r_ex_f, is_cl_f = _run_cold_confirm_and_sync(
                f"{args.tag}_final_best_c15", best_bc, float(best_sc["L_26"]), mode, len(history), 1.0, last_cold_state["bc"], 0.0, use_cold15=True, add_cliff=False,
            )
            print(
                f"[{args.tag}] COLD15 PRE-SOC: A={sc_f['aspect']:.5f} L={sc_f['L_26']:.5f} feas={sc_f['feas_est']:.6f} "
                f"lqi={sc_f['log10_qi']:.5f} mir={sc_f['mirror_exact']:.5f} fc={sc_f['flux_comp_exact']:.5f} "
                f"well={sc_f['well']:+.6f} dLw={rec_f['dLw']:+.5f} fsq={rec_f['fsq_max']:.1e} dt={rec_f['dt_s']}s",
                flush=True,
            )
            # v7.1: if best_cold_bc differs from best_bc, also cold15-confirm best_cold_bc and keep whichever is strictly better clean!
            if best_cold_sha != best_sha and mode == "climb_L":
                wc_bc, phi_bc, wq_bc, rm_bc, sc_bc, lg26_bc, lg52_bc, rec_bc, r_ex_bc, _ = _run_cold_confirm_and_sync(
                    f"{args.tag}_final_bestcold_c15", best_cold_bc, float(best_cold_sc["L_26"]), mode, len(history), 1.0, best_cold_bc, 0.0, use_cold15=True, add_cliff=False,
                )
                print(
                    f"[{args.tag}] COLD15 BEST-COLD CHECK: A={sc_bc['aspect']:.5f} L={sc_bc['L_26']:.5f} feas={sc_bc['feas_est']:.6f} "
                    f"lqi={sc_bc['log10_qi']:.5f} mir={sc_bc['mirror_exact']:.5f} fc={sc_bc['flux_comp_exact']:.5f} "
                    f"well={sc_bc['well']:+.6f} fsq={rec_bc['fsq_max']:.1e} dt={rec_bc['dt_s']}s",
                    flush=True,
                )
                _maybe_bank(f"{args.tag}_cold15_bestcold", best_cold_bc, sc_bc, mode, rm_bc["argmin_26"], rm_bc["fsq_max"])
                bc_cl = _pol_clean(sc_bc, float(rm_bc["fsq_max"]))
                f_cl = _pol_clean(sc_f, float(rm_f["fsq_max"]))
                if (bc_cl and not f_cl) or (bc_cl and f_cl and sc_bc["L_26"] > sc_f["L_26"] + 1e-6):
                    print(f"[{args.tag}] COLD15 SWAP: best_cold_bc ({sc_bc['L_26']:.5f}) beats best_bc ({sc_f['L_26']:.5f})!", flush=True)
                    del wc_f, wq_f
                    wc_f, phi_f, wq_f, rm_f, sc_f, lg26_f, lg52_f, rec_f, r_ex_f = wc_bc, phi_bc, wq_bc, rm_bc, sc_bc, lg26_bc, lg52_bc, rec_bc, r_ex_bc
                    best_bc = best_cold_bc.copy()
                    best_sha = best_cold_sha
                    if best_cold_jac_snap is not None:
                        best_jac_snap = best_cold_jac_snap
                    else:
                        best_jac_snap = None
                else:
                    del wc_bc, wq_bc
                gc.collect()
            cold15_pre_soc_sc = dict(sc_f)
            cold15_pre_soc_sc["fsq_max"] = float(rm_f["fsq_max"])
            cold15_pre_soc_sc["warm_L_before_c15"] = float(warm_best_sc_ref["L_26"])
            cold15_pre_soc_sc["warm_A_before_c15"] = float(warm_best_sc_ref["aspect"])
            cold15_pre_soc_sc["dL_warm_to_cold15"] = round(float(sc_f["L_26"] - warm_best_sc_ref["L_26"]), 6)
            _maybe_bank(f"{args.tag}_cold15_pre_soc", best_bc, sc_f, mode, rm_f["argmin_26"], rm_f["fsq_max"])
            best_sc = dict(sc_f)
            best_exact_cold = True
            pre_fsq = float(rm_f["fsq_max"])
            del wc_f, wq_f
            gc.collect()

            n_pol = int(args.cold15_soc_iters)
            if n_pol > 0 and best_jac_snap is not None and mode == "climb_L":
                x_pol_0 = best_bc[mask_idx].copy()
                sc_pol_0 = dict(sc_f)
                ij_p = np_.asarray(best_jac_snap["ij26_all"], dtype=np_.int32)
                lv26_pol_0 = np_.asarray(lg26_f[ij_p[:, 0], ij_p[:, 1]], dtype=np_.float64)
                cur_bc_p = best_bc.copy()
                cur_sc_p = dict(sc_f)
                cur_lg26_p = lg26_f
                cur_fsq_p = pre_fsq
                cur_am_p = [int(x) for x in rm_f["argmin_26"]]
                feas_pol = 0.0085
                tgt_pol = np_.array([
                    a_cap_now,
                    0.25 * (1.0 - feas_pol),
                    -3.50 + 3.50 * feas_pol,
                    0.25 * (1.0 + feas_pol),
                    0.90 * (1.0 + feas_pol),
                    -0.10 * feas_pol,
                ], dtype=np_.float64)
                cm_pol = np_.array([1.0e-5 / 10.0, 0.0, 1.5e-4 / 3.50, 1.0e-5 / 0.25, 1.5e-4 / 0.90, 5.0e-6 / 0.10], dtype=np_.float64)
                lam_pol = max(float(lam_cur), 15.0) if float(lam_cur) > 0.0 else 15.0
                print(f"[{args.tag}] Running {n_pol}-iter cold15 Fletcher SOC polish (0 extra adjoints, lam={lam_pol:.2f}, A_cap={a_cap_now:.4f})...", flush=True)
                for k_pol in range(1, n_pol + 1):
                    dx_acc = cur_bc_p[mask_idx] - x_pol_0
                    if k_pol == 1 and float(np_.linalg.norm(dx_acc)) < 1e-14:
                        soc_sh_k = None
                    else:
                        soc_sh_k = compute_soc_shift_mhd(
                            dx_1=dx_acc, sc_0=sc_pol_0, sc_1=cur_sc_p, lg26_1=cur_lg26_p, lv26_0=lv26_pol_0,
                            ij26_all=best_jac_snap["ij26_all"], J_L26=best_jac_snap["J_L26"],
                            J_c=best_jac_snap["J_c"], bv_hi=best_jac_snap["bv_hi"], J_Bhi=best_jac_snap["J_Bhi"],
                            bv_lo=best_jac_snap["bv_lo"], J_Blo=best_jac_snap["J_Blo"],
                            qi_epi=best_jac_snap["qi_epi"], np_=np_,
                        )
                    try:
                        lp_pol = solve_sobolev_qp_pwl_mhd(
                            sc_cur=sc_pol_0, tgt_vec=tgt_pol, cm_vec=cm_pol,
                            J_c=best_jac_snap["J_c"], qi_epi=best_jac_snap["qi_epi"],
                            L26_val=lv26_pol_0, J_L26=best_jac_snap["J_L26"],
                            L52_val=best_jac_snap["lv52"], J_L52=best_jac_snap["J_L52"], l52_floor=best_jac_snap["l52_fl"],
                            bv_hi=best_jac_snap["bv_hi"], J_Bhi=best_jac_snap["J_Bhi"],
                            bv_lo=best_jac_snap["bv_lo"], J_Blo=best_jac_snap["J_Blo"],
                            base_scale=best_jac_snap["sob"], mn_w=mn_w, hi_mask=hi_mask,
                            lam=lam_pol, sob_p=int(args.sob_p), mn_w_qp=mn_w_step, u_box=1.0e-2,
                            max_dL_trust=0.45, slack_pen=6000.0, slack_pen_52=2.0,
                            np_=np_, SS=SS, x_cur=x_pol_0, cliff_cuts=cliff_cuts, soc_shift=soc_sh_k,
                        )
                    except Exception as exc:
                        cold15_soc_log.append({"iter": k_pol, "ok": False, "err": f"QP: {str(exc)[:120]}"})
                        print(f"    [C15-SOC k={k_pol}] QP ERR: {exc}", flush=True)
                        break
                    dx_delta = (x_pol_0 + lp_pol["dx"]) - cur_bc_p[mask_idx]
                    accepted_k = False
                    for a_p in (1.0, 0.50):
                        bc_p = cur_bc_p.copy()
                        bc_p[mask_idx] += a_p * dx_delta
                        try:
                            wc_p, _, wq_p, rm_p, sc_p, lg26_p, _, rec_p, r_ex_p, _ = _run_cold_confirm_and_sync(
                                f"{args.tag}_c15soc_k{k_pol}_a{int(a_p*100)}", bc_p, float(cur_sc_p["L_26"]),
                                "cold15_soc", len(history), a_p, cur_bc_p, 0.0, use_cold15=True,
                            )
                            del wc_p, wq_p
                            gc.collect()
                        except Exception as exc:
                            cold15_soc_log.append({"iter": k_pol, "alpha": a_p, "ok": False, "err": str(exc)[:120]})
                            print(f"    [C15-SOC k={k_pol} a={a_p:.2f}] ERR: {exc}", flush=True)
                            continue
                        fsq_p = float(rm_p["fsq_max"])
                        c_ok = _pol_clean(sc_p, fsq_p)
                        cur_ok = _pol_clean(cur_sc_p, cur_fsq_p)
                        acc_p = bool(
                            (c_ok and not cur_ok)
                            or (c_ok and cur_ok and sc_p["L_26"] > cur_sc_p["L_26"] + 1e-5)
                            or ((not cur_ok) and (not c_ok) and _pol_pen(sc_p, fsq_p) < _pol_pen(cur_sc_p, cur_fsq_p) - 1e-4)
                        )
                        cold15_soc_log.append({
                            "iter": k_pol, "alpha": a_p, "ok": True, "acc": acc_p, "lam": round(lam_pol, 3),
                            "A": round(sc_p["aspect"], 6), "L_26": round(sc_p["L_26"], 6),
                            "dL_vs_pre": round(sc_p["L_26"] - cold15_pre_soc_sc["L_26"], 6),
                            "feas": round(sc_p["feas_est"], 6), "fsq_max": fsq_p,
                            "fc": round(sc_p["flux_comp_exact"], 5), "mir": round(sc_p["mirror_exact"], 5),
                            "well": round(sc_p["well"], 6), "lqi": round(sc_p["log10_qi"], 5),
                            "dt_s": rec_p["dt_s"],
                        })
                        print(
                            f"    [C15-SOC k={k_pol} a={a_p:.2f}] {'ACC' if acc_p else 'REJ'} lam={lam_pol:.1f} "
                            f"A={sc_p['aspect']:.5f} L={sc_p['L_26']:.5f} (dL_pre={sc_p['L_26']-cold15_pre_soc_sc['L_26']:+.5f}) "
                            f"feas={sc_p['feas_est']:.6f} fsq={fsq_p:.1e} fc={sc_p['flux_comp_exact']:.4f} well={sc_p['well']:+.5f} dt={rec_p['dt_s']}s",
                            flush=True,
                        )
                        if acc_p:
                            cur_bc_p = bc_p.copy()
                            cur_sc_p = dict(sc_p)
                            cur_lg26_p = lg26_p
                            cur_fsq_p = fsq_p
                            cur_am_p = [int(x) for x in rm_p["argmin_26"]]
                            _maybe_bank(f"{args.tag}_cold15_soc_k{k_pol}_a{int(a_p*100)}", cur_bc_p, cur_sc_p, mode, rm_p["argmin_26"], fsq_p)
                            accepted_k = True
                            break
                    if not accepted_k:
                        lam_pol *= 2.0
                    else:
                        lam_pol = max(10.0, lam_pol * 0.85)
                cold15_post_soc_sc = dict(cur_sc_p)
                cold15_post_soc_sc["fsq_max"] = float(cur_fsq_p)
                cold15_post_soc_sc["dL_vs_pre_soc"] = round(float(cur_sc_p["L_26"] - cold15_pre_soc_sc["L_26"]), 6)
                if (_pol_clean(cur_sc_p, cur_fsq_p) and not _pol_clean(best_sc, pre_fsq)) or (
                    _pol_clean(cur_sc_p, cur_fsq_p) and _pol_clean(best_sc, pre_fsq) and cur_sc_p["L_26"] > best_sc["L_26"] + 1e-6
                ):
                    best_bc = cur_bc_p.copy()
                    best_sc = dict(cur_sc_p)
                    best_sha = canonical_boundary_sha256(_bc_to_json(best_bc))
                    _maybe_bank(f"{args.tag}_cold15_post_soc_best", best_bc, best_sc, mode, cur_am_p, cur_fsq_p)
            else:
                cold15_post_soc_sc = dict(cold15_pre_soc_sc)
                cold15_post_soc_sc["dL_vs_pre_soc"] = 0.0
        except Exception as exc:
            print(f"[{args.tag}] End-of-slot cold15/SOC ERR: {exc}", flush=True)

    bank_items = sorted(bank.values(), key=lambda z: (z["sc"]["feas_est"] > 0.0085, -z["sc"]["L_26"] if mode == "climb_L" else z["sc"]["aspect"]))[:80]
    save_atomic(Path(args.bank_out), {"tag": args.tag, "count": len(bank), "items": bank_items})

    payload = {
        "ok": True, "tag": args.tag, "mode_init": args.mode, "mode_final": mode,
        "switched_min_a": switched_min_a, "switched_climb_L": switched_climb_L, "in_progress": False,
        "elapsed_s": round(time.perf_counter() - t_start, 2),
        "peak_parent_rss_mib": round(VA.max_rss_mib(), 1),
        "peak_tree_rss_mib": round(peak_tree_rss, 1),
        "n_steps": len(history), "n_acc": n_acc, "n_rec_done": n_rec_done, "n_cycles": n_cycles, "n_cliffs": total_cliff_hits, "best_exact_cold": best_exact_cold, "nfp": nfp,
        "sobolev_qp_lam_init": float(args.sobolev_qp_lam), "sobolev_qp_lam_final": float(lam_cur),
        "soc_enabled": bool(args.enable_soc), "soc_tries_total": soc_tries_total,
        "soc_wins_total": soc_wins_total, "soc_steps_tried": soc_steps_tried,
        "seed_sha": seed_sha, "seed_sc": seed_sc,
        "best_sha": best_sha, "best_sc": best_sc,
        "best_cold_sha": best_cold_sha, "best_cold_sc": best_cold_sc,
        "cold_reanchor_count": cold_reanchor_count, "cold_reanchor_log": cold_reanchor_log,
        "cold15_pre_soc_sc": cold15_pre_soc_sc,
        "cold15_post_soc_sc": cold15_post_soc_sc,
        "cold15_soc_log": cold15_soc_log,
        "best_boundary_json": _bc_to_json(best_bc),
        "best_cold_boundary_json": _bc_to_json(best_cold_bc),
        "cur_sc": sc_cur,
        "cur_boundary_json": _bc_to_json(bc),
        "offsets": {"lqi": off_lqi, "mir": off_mir, "fc": off_fc, "well": off_well},
        "reanchor_log": reanchor_log, "history": history,
    }
    save_atomic(Path(args.out), payload)
    print(
        f"[{args.tag} DONE] dt={payload['elapsed_s']}s acc={n_acc}/{len(history)} mode={mode} reanchors={cold_reanchor_count} "
        f"A={best_sc['aspect']:.5f} L26={best_sc['L_26']:.5f} feas={best_sc['feas_est']:.6f} "
        f"lqi={best_sc['log10_qi']:.5f} mir={best_sc['mirror_exact']:.5f} fc={best_sc['flux_comp_exact']:.5f} well={best_sc['well']:+.6f} "
        f"prss={VA.max_rss_mib():.0f}MiB ({VA.max_rss_mib()/1024:.3f}GiB)",
        flush=True,
    )
    sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
