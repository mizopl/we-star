#!/usr/bin/env python3
"""
Willow v2.1 Causal Full-Lambda Benchmark: Exact Binomial-MLE & 3-Way Sensitivity Evaluator.

Statistical motivation:
  - `eval_willow_d7.py`'s `log(1 - 2*E(n))` WLS is exact for `E(n) < 0.5`, which holds on ALL 364/364 runs
    for `st_ebp`, `ca_ebp`, `st_bm20`, `ca_bm20`, `st_bm_d65b75`, `shipped_libra`, `shipped_harmony`, `shipped_corr`.
  - On the noisiest `d=3` patches (`d3_at_q6_7 X/r250`, `d3_at_q8_9 X/r210,r230,r250, Z/r250`), 4 weaker arms
    (`st_corr`, `ca_corr`, `ca_bm_d65b75_T20`, `ca_bm_d65b75_T60`) fluctuate to `0.50048..0.50206` (0.2-0.9 sigma
    binomial fluctuation around the 0.50 ceiling), triggering `eval_willow_d7.py`'s `E >= 0.5 -> eps=0.5, se=NaN`
    sentinel — and causing ~10-30% of multinomial bootstrap draws on `d3_at_q8_9` to hit NaN even for `Libra`!
  - Exact 2-parameter Binomial MLE on the physical decay curve
        E(n) = 0.5 * (1 - F0 * (1 - 2*eps)^n)
    has ZERO `log(<=0)` singularity, exact Fisher-information SE, is asymptotically equivalent to inverse-variance
    log-WLS whenever `E(n) < 0.5`, and yields NaN-free exact `n_boot=2000` paired bootstrap 95% CIs across ALL
    15 decoders and ALL 29 comparisons!
  - Reports all three conventions side-by-side:
      (1) `binom_mle_r10_250` (primary NaN-free full-data fit + bootstrap)
      (2) `log_wls_exact_r10_250` (untouched `eval_willow_d7.py` on valid arms)
      (3) `log_wls_skip_sat_r10_250` (log-WLS skipping only `E(n) >= 0.5` points)
"""
from __future__ import annotations

import json
import math
import pathlib
import sys
import time
from typing import Dict, List, Tuple

import numpy as np

import argparse
import os

PKG_DIR = pathlib.Path(__file__).resolve().parents[1]
if str(PKG_DIR) not in sys.path:
    sys.path.insert(0, str(PKG_DIR))

from eval_willow_d7 import BASES, SCORED_ROUNDS, fit_basis_eps, load_obs_b8, round_dir_name
from causal_lambda.eval_willow_lambda import compute_lambda_fit

ARM_KEYS = (
    "st_corr", "st_bm20", "st_bm_d65b75_T20", "st_bm_d65b75_T60", "st_ebp_T20", "st_ebp_T60",
    "ca_corr", "ca_bm20", "ca_bm_d65b75_T20", "ca_bm_d65b75_T60", "ca_ebp_T20", "ca_ebp_T60",
)
R_ARR = np.asarray(SCORED_ROUNDS, dtype=np.float64)


def fit_binom_mle_batch(k_mat: np.ndarray, n_arr: np.ndarray, r_arr: np.ndarray = R_ARR, n_iter: int = 12) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """
    Vectorized exact 2-parameter Binomial MLE for E(n) = 0.5 * (1 - exp(a + b * n))
    where a = ln(F0), b = ln(1 - 2*eps). Works cleanly for E(n) >= 0.5!
    `k_mat`: shape (M, R) error counts. Returns (eps (M,), se_eps (M,), f0 (M,)).
    """
    k = np.asarray(k_mat, dtype=np.float64)
    if k.ndim == 1:
        k = k[None, :]
    n = np.asarray(n_arr, dtype=np.float64)[None, :]
    r = np.asarray(r_arr, dtype=np.float64)[None, :]

    # Safe initialization from clipped log-WLS (only uses points with E < 0.45 if available)
    e0 = np.clip(k / n, 1e-5, 0.45)
    f0_init = 1.0 - 2.0 * e0
    y0 = np.log(f0_init)
    w0 = np.where((k / n) < 0.45, 1.0 / (4.0 * e0 * (1.0 - e0) / n / (f0_init * f0_init)), 1e-6)
    ws = np.sum(w0, axis=1, keepdims=True)
    rm = np.sum(w0 * r, axis=1, keepdims=True) / ws
    ym = np.sum(w0 * y0, axis=1, keepdims=True) / ws
    sxx = np.sum(w0 * (r - rm) ** 2, axis=1, keepdims=True)
    b = np.clip(np.sum(w0 * (r - rm) * (y0 - ym), axis=1, keepdims=True) / np.maximum(sxx, 1e-12), -0.5, -1e-6)
    a = np.clip(ym - b * rm, -1.0, 0.05)

    # Exact Fisher scoring (expected Hessian = I(a,b)) — guaranteed SPD, quadratic convergence!
    for _ in range(n_iter):
        eta = np.clip(a + b * r, -30.0, 0.0)
        F = np.exp(eta)
        E = np.clip(0.5 * (1.0 - F), 1e-12, 1.0 - 1e-12)
        # dE/d(eta) = -0.5 * F; logL = sum [k log E + (n-k) log(1-E)]
        # score_eta = (k - n*E) / (E*(1-E)) * (-0.5*F)
        inv_var = 1.0 / (E * (1.0 - E))
        g_eta = -0.5 * F * (k - n * E) * inv_var
        w_fi = 0.25 * n * F * F * inv_var  # Fisher information weight per round
        g_a = np.sum(g_eta, axis=1, keepdims=True)
        g_b = np.sum(g_eta * r, axis=1, keepdims=True)
        h_aa = np.sum(w_fi, axis=1, keepdims=True)
        h_ab = np.sum(w_fi * r, axis=1, keepdims=True)
        h_bb = np.sum(w_fi * r * r, axis=1, keepdims=True)
        det = h_aa * h_bb - h_ab * h_ab
        da = (h_bb * g_a - h_ab * g_b) / np.maximum(det, 1e-18)
        db = (-h_ab * g_a + h_aa * g_b) / np.maximum(det, 1e-18)
        # Backtracking damping for rare huge step
        step = np.maximum(np.abs(da), 50.0 * np.abs(db))
        sc = np.where(step > 0.5, 0.5 / np.maximum(step, 1e-12), 1.0)
        a = np.clip(a + sc * da, -2.0, 0.2)
        b = np.clip(b + sc * db, -1.0, -1e-7)

    # Final Fisher SE for b
    eta = np.clip(a + b * r, -30.0, 0.0)
    F = np.exp(eta)
    E = np.clip(0.5 * (1.0 - F), 1e-12, 1.0 - 1e-12)
    w_fi = 0.25 * n * F * F / (E * (1.0 - E))
    h_aa = np.sum(w_fi, axis=1)
    h_ab = np.sum(w_fi * r, axis=1)
    h_bb = np.sum(w_fi * r * r, axis=1)
    var_b = h_aa / np.maximum(h_aa * h_bb - h_ab * h_ab, 1e-18)
    b1 = b[:, 0]
    eps = 0.5 * (1.0 - np.exp(b1))
    se_eps = 0.5 * np.exp(b1) * np.sqrt(var_b)
    return eps, se_eps, np.exp(a[:, 0])


def fit_log_wls_skip_sat(k_arr: np.ndarray, n_arr: np.ndarray) -> Tuple[float, float, int]:
    e = k_arr / n_arr
    m = (e > 0.0) & (e < 0.5)
    n_drop = int(np.sum(~m))
    r = R_ARR[m]; e = e[m]; n = n_arr[m]
    f = 1.0 - 2.0 * e
    y = np.log(f)
    s = 2.0 * np.sqrt(e * (1.0 - e) / n) / f
    w = 1.0 / (s * s)
    ws = float(np.sum(w))
    rm = float(np.sum(w * r) / ws)
    ym = float(np.sum(w * y) / ws)
    sxx = float(np.sum(w * (r - rm) ** 2))
    slope = float(np.sum(w * (r - rm) * (y - ym)) / sxx)
    return 0.5 * (1.0 - math.exp(slope)), 0.5 * math.exp(slope) / math.sqrt(sxx), n_drop


def fit_log_wls_skip_sat_batch(k_mat: np.ndarray, n_arr: np.ndarray, r_arr: np.ndarray = R_ARR) -> Tuple[np.ndarray, np.ndarray]:
    """Vectorized log-WLS skipping only points where E(n) <= 0 or E(n) >= 0.5."""
    k = np.asarray(k_mat, dtype=np.float64)
    if k.ndim == 1:
        k = k[None, :]
    n = np.asarray(n_arr, dtype=np.float64)[None, :]
    r = np.asarray(r_arr, dtype=np.float64)[None, :]
    e = k / n
    valid = (e > 0.0) & (e < 0.5)
    ec = np.clip(e, 1e-12, 0.499999)
    fc = 1.0 - 2.0 * ec
    y = np.log(fc)
    w = np.where(valid, (fc * fc) / (4.0 * ec * (1.0 - ec) / n), 0.0)
    ws = np.sum(w, axis=1, keepdims=True)
    rm = np.sum(w * r, axis=1, keepdims=True) / ws
    ym = np.sum(w * y, axis=1, keepdims=True) / ws
    sxx = np.sum(w * (r - rm) ** 2, axis=1)
    slope = np.sum(w * (r - rm) * (y - ym), axis=1) / sxx
    eps = 0.5 * (1.0 - np.exp(slope))
    se_eps = 0.5 * np.exp(slope) / np.sqrt(sxx)
    return eps, se_eps


def compute_lambda_batch(e3, e5, e7, s3, s5, s7):
    """Vectorized WLS Lambda_fit for shape (M,) arrays."""
    Y = np.log(np.stack([e3, e5, e7], axis=1))
    SY = np.stack([s3 / e3, s5 / e5, s7 / e7], axis=1)
    W = 1.0 / (SY * SY)
    X = np.array([[2.0, 3.0, 4.0]], dtype=np.float64)
    ws = np.sum(W, axis=1, keepdims=True)
    xm = np.sum(W * X, axis=1, keepdims=True) / ws
    ym = np.sum(W * Y, axis=1, keepdims=True) / ws
    sxx = np.sum(W * (X - xm) ** 2, axis=1)
    slope = np.sum(W * (X - xm) * (Y - ym), axis=1) / sxx
    return e3 / e5, e5 / e7, np.exp(-slope)


def main():
    ap = argparse.ArgumentParser(description="Recompute exact Binomial-MLE + 3-way sensitivity Lambda report from per-run checkpoints.")
    ap.add_argument("--data-root", type=pathlib.Path, default=pathlib.Path(os.environ.get("WILLOW_DATA_ROOT", str(PKG_DIR / "data"))))
    ap.add_argument("--ckpt-dir", type=pathlib.Path, default=PKG_DIR / "causal_lambda_out" / "ckpt")
    ap.add_argument("--ref-report", type=pathlib.Path, default=PKG_DIR / "results" / "causal_lambda_14patch_exact_mle.json")
    ap.add_argument("--out-json", type=pathlib.Path, default=PKG_DIR / "results" / "causal_lambda_14patch_exact_mle.recomputed.json")
    args = ap.parse_args()
    DATA_ROOT = args.data_root
    nested_root = DATA_ROOT / "google_105Q_surface_code_d3_d5_d7"
    if nested_root.is_dir() and not (DATA_ROOT / "d7_at_q6_7").is_dir():
        DATA_ROOT = nested_root
    t0 = time.perf_counter()
    ckpt_dir = args.ckpt_dir
    prev_rep = json.loads(args.ref_report.read_text())
    patch_map = {int(k): v for k, v in prev_rep["patch_map"].items()}
    names_all = list(ARM_KEYS) + ["shipped_libra", "shipped_harmony", "shipped_corr"]

    # Load actuals, predictions & per-run checkpoint metadata once
    y_map = {}
    preds = {nm: {} for nm in names_all}
    k_counts = {nm: {} for nm in names_all}
    backend_counts: Dict[str, int] = {}
    resets_by_patch: Dict[str, Dict[str, int]] = {}
    n_tot = None
    for d in (3, 5, 7):
        for pn in patch_map[d]:
            resets_by_patch[pn] = {"X": 0, "Z": 0}
            for b in BASES:
                for r in SCORED_ROUNDS:
                    rp = DATA_ROOT / pn / b / round_dir_name(r)
                    y = load_obs_b8(rp / "obs_flips_actual.b8")
                    y_map[(pn, b, r)] = y
                    if n_tot is None:
                        n_tot = np.full(len(SCORED_ROUNDS), float(y.size), dtype=np.float64)
                    with np.load(ckpt_dir / f"{pn}_{b}_r{r}.npz", allow_pickle=False) as cd:
                        if "meta_json" in cd.files:
                            md = json.loads(str(cd["meta_json"].item()))
                            bk_name = str(md.get("backend", "mlx_fp32"))
                            backend_counts[bk_name] = backend_counts.get(bk_name, 0) + 1
                            resets_by_patch[pn][b] += int(md.get("jump_resets", 0))
                        for ak in ARM_KEYS:
                            p = cd[ak].astype(np.uint8) & 1
                            preds[ak][(pn, b, r)] = p
                            k_counts[ak][(pn, b, r)] = int((p != y).sum())
                    for sk, sdir in (
                        ("shipped_libra", "libra_decoder_with_rl_optimized_prior"),
                        ("shipped_harmony", "harmony_decoder_with_rl_optimized_prior"),
                        ("shipped_corr", "correlated_matching_decoder_with_rl_optimized_prior"),
                    ):
                        p = load_obs_b8(rp / "decoding_results" / sdir / "obs_flips_predicted.b8")
                        preds[sk][(pn, b, r)] = p
                        k_counts[sk][(pn, b, r)] = int((p != y).sum())

    # 1. Compute 3-way point estimates for all 15 decoders
    mle_res = {}
    skip_sat_res = {}
    exact_wls_res = {}
    per_patch_mle = {}
    for nm in names_all:
        e_d_m, s_d_m = {}, {}
        e_d_s, s_d_s = {}, {}
        e_d_x, s_d_x = {}, {}
        bx_d, bz_d, sx_d, sz_d = {}, {}, {}, {}
        sat_pts = 0
        any_invalid_exact = False
        pp_m = {}
        for d, pnames in sorted(patch_map.items()):
            pe_m, ps_m, pe_s, ps_s, pe_x, ps_x = [], [], [], [], [], []
            px_l, pz_l, sx_l, sz_l = [], [], [], []
            for pn in pnames:
                fit_b_m, fit_b_s, fit_b_x = {}, {}, {}
                tot_e = 0
                for b in BASES:
                    ks = np.array([k_counts[nm][(pn, b, r)] for r in SCORED_ROUNDS], dtype=np.float64)
                    tot_e += int(ks.sum())
                    em, sm, fm = fit_binom_mle_batch(ks, n_tot)
                    fit_b_m[b] = (float(em[0]), float(sm[0]), float(fm[0]))
                    es, ss, nd = fit_log_wls_skip_sat(ks, n_tot)
                    fit_b_s[b] = (es, ss)
                    sat_pts += nd
                    fx = fit_basis_eps(SCORED_ROUNDS, ks.tolist(), n_tot.tolist(), weighted=True)
                    fit_b_x[b] = (fx["eps"], fx["se"])
                    if fx["valid"] == 0.0:
                        any_invalid_exact = True
                ex_m, sx_m, fx_m = fit_b_m["X"]; ez_m, sz_m, fz_m = fit_b_m["Z"]
                ep_m = 0.5 * (ex_m + ez_m); sp_m = 0.5 * math.hypot(sx_m, sz_m)
                pp_m[pn] = {"d": d, "eps": ep_m, "se": sp_m, "eps_X": ex_m, "se_X": sx_m, "F0_X": fx_m, "eps_Z": ez_m, "se_Z": sz_m, "F0_Z": fz_m, "total_errors": tot_e}
                pe_m.append(ep_m); ps_m.append(sp_m)
                px_l.append(ex_m); sx_l.append(sx_m); pz_l.append(ez_m); sz_l.append(sz_m)
                pe_s.append(0.5 * (fit_b_s["X"][0] + fit_b_s["Z"][0])); ps_s.append(0.5 * math.hypot(fit_b_s["X"][1], fit_b_s["Z"][1]))
                pe_x.append(0.5 * (fit_b_x["X"][0] + fit_b_x["Z"][0])); ps_x.append(0.5 * math.hypot(fit_b_x["X"][1], fit_b_x["Z"][1]))
            e_d_m[d] = float(np.mean(pe_m)); s_d_m[d] = float(math.sqrt(sum(s*s for s in ps_m)) / len(ps_m))
            e_d_s[d] = float(np.mean(pe_s)); s_d_s[d] = float(math.sqrt(sum(s*s for s in ps_s)) / len(ps_s))
            e_d_x[d] = float(np.mean(pe_x)); s_d_x[d] = float(math.sqrt(sum(s*s for s in ps_x)) / len(ps_x))
            bx_d[d] = float(np.mean(px_l)); sx_d[d] = float(math.sqrt(sum(s*s for s in sx_l)) / len(sx_l))
            bz_d[d] = float(np.mean(pz_l)); sz_d[d] = float(math.sqrt(sum(s*s for s in sz_l)) / len(sz_l))
        lm = compute_lambda_fit(e_d_m, s_d_m)
        lm_uw = compute_lambda_fit(e_d_m, None)["lambda_fit"]
        mle_res[nm] = {
            **lm, "se_3": s_d_m[3], "se_5": s_d_m[5], "se_7": s_d_m[7],
            "lambda_unweighted_loglin": lm_uw,
            "basis_X": compute_lambda_fit(bx_d, sx_d),
            "basis_Z": compute_lambda_fit(bz_d, sz_d),
            "n_sat_pts_ge_0p5": sat_pts,
            "total_errors": int(sum(v["total_errors"] for v in pp_m.values())),
        }
        skip_sat_res[nm] = {**compute_lambda_fit(e_d_s, s_d_s), "n_sat_pts_dropped": sat_pts}
        exact_wls_res[nm] = None if any_invalid_exact else compute_lambda_fit(e_d_x, s_d_x)
        per_patch_mle[nm] = pp_m

    # Verify calibration anchor on shipped_libra d=7 (note slight difference vs log-WLS from model-vs-empirical variance weights!)
    lib_e7_mle = mle_res["shipped_libra"]["eps_7"]
    assert abs(lib_e7_mle - 1.7113e-3) < 0.03e-3, f"Anchor drift: {lib_e7_mle}"
    print(f"[ANCHOR CHECK] shipped_libra d=7 binom_mle={lib_e7_mle*1e3:.4f}e-3 vs log_wls={exact_wls_res['shipped_libra']['eps_7']*1e3:.4f}e-3 (diff={(lib_e7_mle-exact_wls_res['shipped_libra']['eps_7'])*1e3:+.5f}e-3, F0_X={per_patch_mle['shipped_libra']['d7_at_q6_7']['F0_X']:.5f}, F0_Z={per_patch_mle['shipped_libra']['d7_at_q6_7']['F0_Z']:.5f})", flush=True)

    # 2. Vectorized NaN-free exact paired multinomial bootstrap (n_boot=2000!)
    n_boot = 2000
    pairs = [
        ("st_ebp_T20", "st_corr"), ("st_ebp_T20", "st_bm20"), ("st_ebp_T20", "st_bm_d65b75_T20"),
        ("st_ebp_T60", "st_bm_d65b75_T60"), ("st_ebp_T60", "st_ebp_T20"),
        ("st_ebp_T20", "shipped_libra"), ("st_ebp_T60", "shipped_libra"),
        ("ca_ebp_T20", "ca_corr"), ("ca_ebp_T20", "ca_bm20"), ("ca_ebp_T20", "ca_bm_d65b75_T20"),
        ("ca_ebp_T20", "shipped_libra"), ("ca_ebp_T20", "shipped_corr"),
        ("ca_ebp_T60", "ca_corr"), ("ca_ebp_T60", "ca_bm20"), ("ca_ebp_T60", "ca_bm_d65b75_T60"),
        ("ca_ebp_T60", "ca_ebp_T20"), ("ca_ebp_T60", "shipped_libra"), ("ca_ebp_T60", "shipped_corr"),
        ("ca_ebp_T20", "st_ebp_T20"), ("ca_ebp_T60", "st_ebp_T60"),
        ("ca_corr", "st_corr"), ("ca_bm20", "st_bm20"), ("ca_bm_d65b75_T60", "st_bm_d65b75_T60"),
        ("st_bm_d65b75_T20", "st_bm20"), ("ca_bm_d65b75_T20", "ca_bm20"),
        ("st_bm_d65b75_T60", "st_bm20"), ("ca_bm_d65b75_T60", "ca_bm20"),
        ("st_bm_d65b75_T60", "st_bm_d65b75_T20"), ("ca_bm_d65b75_T60", "ca_bm_d65b75_T20"),
    ]
    def ci(arr):
        assert np.all(np.isfinite(arr)), "Non-finite bootstrap value!"
        return [float(np.percentile(arr, 2.5)), float(np.percentile(arr, 97.5))]

    boot = {}
    for pi, (a, bn) in enumerate(pairs):
        rng = np.random.default_rng(20261224 + pi)
        ea_d, sa_d, eb_d, sb_d = {}, {}, {}, {}
        for d, pnames in sorted(patch_map.items()):
            pa_l, pb_l, psa_l, psb_l = [], [], [], []
            for pn in pnames:
                ea_b = np.zeros(n_boot); va_b = np.zeros(n_boot)
                eb_b = np.zeros(n_boot); vb_b = np.zeros(n_boot)
                for b in BASES:
                    ka = np.empty((n_boot, len(SCORED_ROUNDS)), dtype=np.float64)
                    kb = np.empty((n_boot, len(SCORED_ROUNDS)), dtype=np.float64)
                    for ri, r in enumerate(SCORED_ROUNDS):
                        y = y_map[(pn, b, r)]
                        n_r = int(y.size)
                        ea = preds[a][(pn, b, r)] != y
                        eb = preds[bn][(pn, b, r)] != y
                        p4 = np.array([
                            int(np.sum(~ea & ~eb)), int(np.sum(~ea & eb)),
                            int(np.sum(ea & ~eb)), int(np.sum(ea & eb)),
                        ], dtype=np.float64) / float(n_r)
                        dr = rng.multinomial(n_r, p4, size=n_boot)
                        ka[:, ri] = dr[:, 2] + dr[:, 3]
                        kb[:, ri] = dr[:, 1] + dr[:, 3]
                    ea_r, sa_r, _ = fit_binom_mle_batch(ka, n_tot, n_iter=8)
                    eb_r, sb_r, _ = fit_binom_mle_batch(kb, n_tot, n_iter=8)
                    ea_b += 0.5 * ea_r; va_b += 0.25 * sa_r * sa_r
                    eb_b += 0.5 * eb_r; vb_b += 0.25 * sb_r * sb_r
                pa_l.append(ea_b); psa_l.append(va_b)
                pb_l.append(eb_b); psb_l.append(vb_b)
            ea_d[d] = np.mean(pa_l, axis=0)
            sa_d[d] = np.sqrt(np.sum(psa_l, axis=0)) / len(pnames)
            eb_d[d] = np.mean(pb_l, axis=0)
            sb_d[d] = np.sqrt(np.sum(psb_l, axis=0)) / len(pnames)
        al35, al57, alfit = compute_lambda_batch(ea_d[3], ea_d[5], ea_d[7], sa_d[3], sa_d[5], sa_d[7])
        bl35, bl57, blfit = compute_lambda_batch(eb_d[3], eb_d[5], eb_d[7], sb_d[3], sb_d[5], sb_d[7])
        de3 = ea_d[3] - eb_d[3]; de5 = ea_d[5] - eb_d[5]; de7 = ea_d[7] - eb_d[7]
        dl35 = al35 - bl35; dl57 = al57 - bl57; dlfit = alfit - blfit
        boot[f"{a}_vs_{bn}"] = {
            "delta_eps_3": {"mean": float(de3.mean()), "ci95": ci(de3), "p_a_worse": float(np.mean(de3 >= 0))},
            "delta_eps_5": {"mean": float(de5.mean()), "ci95": ci(de5), "p_a_worse": float(np.mean(de5 >= 0))},
            "delta_eps_7": {"mean": float(de7.mean()), "ci95": ci(de7), "p_a_worse": float(np.mean(de7 >= 0))},
            "delta_lambda_3_5": {"mean": float(dl35.mean()), "ci95": ci(dl35), "p_a_lower": float(np.mean(dl35 <= 0))},
            "delta_lambda_5_7": {"mean": float(dl57.mean()), "ci95": ci(dl57), "p_a_lower": float(np.mean(dl57 <= 0))},
            "delta_lambda_fit": {"mean": float(dlfit.mean()), "ci95": ci(dlfit), "p_a_lower": float(np.mean(dlfit <= 0))},
            "a_lambda_fit_ci95": ci(alfit), "b_lambda_fit_ci95": ci(blfit),
            "a_lambda_3_5_ci95": ci(al35), "a_lambda_5_7_ci95": ci(al57),
        }

    # 3. Paired log_wls_skip_sat bootstrap (n_boot=2000, skipping only E>=0.5 points per draw)
    boot_skip_sat = {}
    for pi, (a, bn) in enumerate(pairs):
        rng = np.random.default_rng(20261299 + pi)
        ea_d, sa_d, eb_d, sb_d = {}, {}, {}, {}
        for d, pnames in sorted(patch_map.items()):
            pa_l, pb_l, psa_l, psb_l = [], [], [], []
            for pn in pnames:
                ea_b = np.zeros(n_boot); va_b = np.zeros(n_boot)
                eb_b = np.zeros(n_boot); vb_b = np.zeros(n_boot)
                for b in BASES:
                    ka = np.empty((n_boot, len(SCORED_ROUNDS)), dtype=np.float64)
                    kb = np.empty((n_boot, len(SCORED_ROUNDS)), dtype=np.float64)
                    for ri, r in enumerate(SCORED_ROUNDS):
                        y = y_map[(pn, b, r)]
                        n_r = int(y.size)
                        ea = preds[a][(pn, b, r)] != y
                        eb = preds[bn][(pn, b, r)] != y
                        p4 = np.array([
                            int(np.sum(~ea & ~eb)), int(np.sum(~ea & eb)),
                            int(np.sum(ea & ~eb)), int(np.sum(ea & eb)),
                        ], dtype=np.float64) / float(n_r)
                        dr = rng.multinomial(n_r, p4, size=n_boot)
                        ka[:, ri] = dr[:, 2] + dr[:, 3]
                        kb[:, ri] = dr[:, 1] + dr[:, 3]
                    ea_r, sa_r = fit_log_wls_skip_sat_batch(ka, n_tot)
                    eb_r, sb_r = fit_log_wls_skip_sat_batch(kb, n_tot)
                    ea_b += 0.5 * ea_r; va_b += 0.25 * sa_r * sa_r
                    eb_b += 0.5 * eb_r; vb_b += 0.25 * sb_r * sb_r
                pa_l.append(ea_b); psa_l.append(va_b)
                pb_l.append(eb_b); psb_l.append(vb_b)
            ea_d[d] = np.mean(pa_l, axis=0)
            sa_d[d] = np.sqrt(np.sum(psa_l, axis=0)) / len(pnames)
            eb_d[d] = np.mean(pb_l, axis=0)
            sb_d[d] = np.sqrt(np.sum(psb_l, axis=0)) / len(pnames)
        al35, al57, alfit = compute_lambda_batch(ea_d[3], ea_d[5], ea_d[7], sa_d[3], sa_d[5], sa_d[7])
        bl35, bl57, blfit = compute_lambda_batch(eb_d[3], eb_d[5], eb_d[7], sb_d[3], sb_d[5], sb_d[7])
        dlfit = alfit - blfit
        de3 = ea_d[3] - eb_d[3]; de5 = ea_d[5] - eb_d[5]; de7 = ea_d[7] - eb_d[7]
        boot_skip_sat[f"{a}_vs_{bn}"] = {
            "delta_eps_3": {"mean": float(de3.mean()), "ci95": ci(de3), "p_a_worse": float(np.mean(de3 >= 0))},
            "delta_eps_5": {"mean": float(de5.mean()), "ci95": ci(de5), "p_a_worse": float(np.mean(de5 >= 0))},
            "delta_eps_7": {"mean": float(de7.mean()), "ci95": ci(de7), "p_a_worse": float(np.mean(de7 >= 0))},
            "delta_lambda_fit": {"mean": float(dlfit.mean()), "ci95": ci(dlfit), "p_a_lower": float(np.mean(dlfit <= 0))},
            "a_lambda_fit_ci95": ci(alfit), "b_lambda_fit_ci95": ci(blfit),
        }

    # 4. Contiguous 10k-shot block-bootstrap (5 blocks/run, n_boot=2000 resamples)
    #    for BOTH absolute Lambda_fit 95% CIs (all 15 decoders) AND paired diffs!
    BLK_LEN = 10000
    N_BLK = int(n_tot[0]) // BLK_LEN
    n_tot_blk = n_tot.copy()
    blk_k = {nm: {} for nm in names_all}
    for nm in names_all:
        for d in (3, 5, 7):
            for pn in patch_map[d]:
                for b in BASES:
                    mat = np.empty((N_BLK, len(SCORED_ROUNDS)), dtype=np.float64)
                    for ri, r in enumerate(SCORED_ROUNDS):
                        err = (preds[nm][(pn, b, r)] != y_map[(pn, b, r)]).reshape(N_BLK, BLK_LEN)
                        mat[:, ri] = err.sum(axis=1)
                    blk_k[nm][(pn, b)] = mat

    rng_blk = np.random.default_rng(20261277)
    # Draw shared block indices per (patch, basis, r) so ALL 15 arms are 100% paired across blocks!
    draw_idx = {
        (pn, b, ri): rng_blk.integers(0, N_BLK, size=(n_boot, N_BLK))
        for d in (3, 5, 7) for pn in patch_map[d] for b in BASES for ri in range(len(SCORED_ROUNDS))
    }
    blk_eps_d = {nm: {} for nm in names_all}
    blk_lfit = {}
    blk_l35 = {}
    blk_l57 = {}
    for nm in names_all:
        ed, sd = {}, {}
        for d, pnames in sorted(patch_map.items()):
            pl, psl = [], []
            for pn in pnames:
                eb = np.zeros(n_boot); vb = np.zeros(n_boot)
                for b in BASES:
                    km = blk_k[nm][(pn, b)]
                    ks = np.empty((n_boot, len(SCORED_ROUNDS)), dtype=np.float64)
                    for ri in range(len(SCORED_ROUNDS)):
                        ks[:, ri] = km[draw_idx[(pn, b, ri)], ri].sum(axis=1)
                    er, sr, _ = fit_binom_mle_batch(ks, n_tot_blk, n_iter=8)
                    eb += 0.5 * er; vb += 0.25 * sr * sr
                pl.append(eb); psl.append(vb)
            ed[d] = np.mean(pl, axis=0)
            sd[d] = np.sqrt(np.sum(psl, axis=0)) / len(pnames)
        blk_eps_d[nm] = ed
        l35, l57, lfit = compute_lambda_batch(ed[3], ed[5], ed[7], sd[3], sd[5], sd[7])
        blk_l35[nm], blk_l57[nm], blk_lfit[nm] = l35, l57, lfit

    block_boot_abs = {
        nm: {
            "eps_3_ci95": ci(blk_eps_d[nm][3]),
            "eps_5_ci95": ci(blk_eps_d[nm][5]),
            "eps_7_ci95": ci(blk_eps_d[nm][7]),
            "lambda_3_5_ci95": ci(blk_l35[nm]),
            "lambda_5_7_ci95": ci(blk_l57[nm]),
            "lambda_fit_ci95": ci(blk_lfit[nm]),
        }
        for nm in names_all
    }
    block_boot_pairs = {}
    for a, bn in pairs:
        de3 = blk_eps_d[a][3] - blk_eps_d[bn][3]
        de5 = blk_eps_d[a][5] - blk_eps_d[bn][5]
        de7 = blk_eps_d[a][7] - blk_eps_d[bn][7]
        dlfit = blk_lfit[a] - blk_lfit[bn]
        block_boot_pairs[f"{a}_vs_{bn}"] = {
            "delta_eps_3": {"mean": float(de3.mean()), "ci95": ci(de3), "p_a_worse": float(np.mean(de3 >= 0))},
            "delta_eps_5": {"mean": float(de5.mean()), "ci95": ci(de5), "p_a_worse": float(np.mean(de5 >= 0))},
            "delta_eps_7": {"mean": float(de7.mean()), "ci95": ci(de7), "p_a_worse": float(np.mean(de7 >= 0))},
            "delta_lambda_fit": {"mean": float(dlfit.mean()), "ci95": ci(dlfit), "p_a_lower": float(np.mean(dlfit <= 0))},
            "a_lambda_fit_ci95": ci(blk_lfit[a]),
            "b_lambda_fit_ci95": ci(blk_lfit[bn]),
        }

    # Per-patch & per-run head-to-head summaries + auditable per-run error counts (15 decoders x 364 runs)
    h2h = {}
    for arm in ("ca_ebp_T20", "ca_ebp_T60"):
        wins = {}
        for d in (3, 5, 7):
            pns = patch_map[d]
            w = sum(1 for pn in pns if per_patch_mle[arm][pn]["eps"] < per_patch_mle["shipped_libra"][pn]["eps"])
            wins[f"d{d}"] = f"{w}/{len(pns)}"
        h2h[f"{arm}_beats_libra_patches"] = wins

    per_run_error_counts = {
        nm: {
            f"{pn}/{b}/r{r}": int(k_counts[nm][(pn, b, r)])
            for d in (3, 5, 7)
            for pn in patch_map[d]
            for b in BASES
            for r in SCORED_ROUNDS
        }
        for nm in names_all
    }
    per_run_h2h = {}
    for a, bn in pairs:
        w_all = t_all = l_all = 0
        w_57 = n_57 = 0
        by_d = {}
        for d in (3, 5, 7):
            wd = td = ld = 0
            err_diff_d = 0
            for pn in patch_map[d]:
                for b in BASES:
                    for r in SCORED_ROUNDS:
                        ea = k_counts[a][(pn, b, r)]
                        eb = k_counts[bn][(pn, b, r)]
                        err_diff_d += (ea - eb)
                        if ea < eb:
                            wd += 1
                        elif ea == eb:
                            td += 1
                        else:
                            ld += 1
            by_d[f"d{d}"] = {"wins": wd, "ties": td, "losses": ld, "total": wd + td + ld, "net_error_diff": int(err_diff_d)}
            w_all += wd; t_all += td; l_all += ld
            if d >= 5:
                w_57 += wd; n_57 += (wd + td + ld)
        per_run_h2h[f"{a}_vs_{bn}"] = {
            "all_364": {"wins": w_all, "ties": t_all, "losses": l_all, "total": w_all + t_all + l_all},
            "d5_d7_130": {"wins": w_57, "total": n_57},
            "by_distance": by_d,
        }

    d7_run_diffs_vs_libra = {}
    for arm in ("ca_ebp_T20", "ca_ebp_T60", "st_ebp_T60"):
        rows = []
        for b in BASES:
            for r in SCORED_ROUNDS:
                ea = int(k_counts[arm][("d7_at_q6_7", b, r)])
                el = int(k_counts["shipped_libra"][("d7_at_q6_7", b, r)])
                rows.append({"run": f"{b}/r{r}", "arm_errs": ea, "libra_errs": el, "diff": ea - el})
        rows.sort(key=lambda x: x["diff"])
        d7_run_diffs_vs_libra[arm] = {
            "net_error_diff": int(sum(x["diff"] for x in rows)),
            "wins": int(sum(1 for x in rows if x["diff"] < 0)),
            "ties": int(sum(1 for x in rows if x["diff"] == 0)),
            "losses": int(sum(1 for x in rows if x["diff"] > 0)),
            "best_5": rows[:5],
            "worst_3": rows[-3:],
        }

    caveats = list(prev_rep["caveats_limitations_first"])
    out = {
        "PRIMARY_REPORT": True,
        "benchmark": "Willow Full 14-Patch Zero-Label Causal Lambda Benchmark (9x d=3, 4x d=5, 1x d=7; 18.2M scored shots)",
        "version": "v2.1",
        "fitting_note": "Exact 2-param Binomial MLE E(n)=0.5*(1-F0*(1-2*eps)^n) resolves the 7/5,460 arm-run evaluations (across 4 weak d=3 arms) with E(n)>=0.5005 cleanly with zero NaN and exact Fisher SE. Untouched eval_willow_d7.py log-WLS, skip-sat log-WLS (point + paired n_boot=2000 CIs), and 10k-shot block-bootstrap (5 blocks/run, n_boot=2000 resamples; note 5-block resampling widens absolute Lambda CIs 1.21-1.38x while slightly tightening paired deltas via (5-1)/5 small-sample variance shrinkage) are all reported side-by-side.",
        "caveats_limitations_first": caveats,
        "patch_map": patch_map,
        "backend_run_counts": backend_counts if backend_counts else prev_rep["backend_run_counts"],
        "parity_gate_cuda_vs_mlx": prev_rep.get("parity_gate_cuda_vs_mlx"),
        "jump_resets_by_patch": resets_by_patch if any(v["X"] + v["Z"] > 0 for v in resets_by_patch.values()) else prev_rep["jump_resets_by_patch"],
        "binom_mle_results": mle_res,
        "log_wls_exact_results": exact_wls_res,
        "log_wls_skip_sat_results": skip_sat_res,
        "per_patch_binom_mle": per_patch_mle,
        "per_run_error_counts": per_run_error_counts,
        "per_run_head_to_head": per_run_h2h,
        "d7_run_diffs_vs_libra": d7_run_diffs_vs_libra,
        "patch_head_to_head_vs_libra": h2h,
        "paired_bootstrap_binom_mle_n2000": boot,
        "paired_bootstrap_log_wls_skip_sat_n2000": boot_skip_sat,
        "block_bootstrap_10k_5blk_abs_n2000": block_boot_abs,
        "block_bootstrap_10k_5blk_paired_n2000": block_boot_pairs,
        "wall_s": round(time.perf_counter() - t0, 1),
    }
    out_p = args.out_json
    out_p.write_text(json.dumps(out, indent=2))

    print(f"\n=== FULL 14-PATCH BINOMIAL-MLE TABLE (18.2M shots, 0 NaNs, wall={out['wall_s']}s) ===")
    print(f"{'arm':18s} | {'e3':>7s} {'e5':>7s} {'e7':>7s} | {'L35':>6s} {'L57':>6s} {'Lfit':>6s} | {'wls_L':>6s} {'skipL':>6s} {'sat':>3s} | {'errs':>8s}")
    for nm in names_all:
        m = mle_res[nm]
        ex_l = f"{exact_wls_res[nm]['lambda_fit']:.4f}" if exact_wls_res[nm] is not None else "  sat*"
        sk_l = f"{skip_sat_res[nm]['lambda_fit']:.4f}"
        print(
            f"{nm:18s} | {m['eps_3']*1e3:7.4f} {m['eps_5']*1e3:7.4f} {m['eps_7']*1e3:7.4f} | "
            f"{m['lambda_3_5']:6.4f} {m['lambda_5_7']:6.4f} {m['lambda_fit']:6.4f} | "
            f"{ex_l:>6s} {sk_l:>6s} {m['n_sat_pts_ge_0p5']:3d} | {m['total_errors']:8d}"
        )
    print(f"\n=== PER-PATCH WINS VS SHIPPED LIBRA (BINOM-MLE): {h2h} ===")
    print("\n=== PAIRED BOOTSTRAP 95% CIs (n_boot=2000, BINOM-MLE, 0 NaNs!) ===")
    for k, v in boot.items():
        print(
            f"  {k:36s}: "
            f"de3={v['delta_eps_3']['mean']*1e3:+.4f}[{v['delta_eps_3']['ci95'][0]*1e3:+.4f},{v['delta_eps_3']['ci95'][1]*1e3:+.4f}] "
            f"de5={v['delta_eps_5']['mean']*1e3:+.4f}[{v['delta_eps_5']['ci95'][0]*1e3:+.4f},{v['delta_eps_5']['ci95'][1]*1e3:+.4f}] "
            f"de7={v['delta_eps_7']['mean']*1e3:+.4f}[{v['delta_eps_7']['ci95'][0]*1e3:+.4f},{v['delta_eps_7']['ci95'][1]*1e3:+.4f}] | "
            f"dL={v['delta_lambda_fit']['mean']:+.4f}[{v['delta_lambda_fit']['ci95'][0]:+.4f},{v['delta_lambda_fit']['ci95'][1]:+.4f}] (p_lo={v['delta_lambda_fit']['p_a_lower']:.4f})"
        )
    print(f"\n[SAVED] {out_p}", flush=True)


if __name__ == "__main__":
    main()
