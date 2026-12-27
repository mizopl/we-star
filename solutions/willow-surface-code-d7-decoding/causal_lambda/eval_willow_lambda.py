#!/usr/bin/env python3
"""
Multi-Distance Nature-2025 WLS Full-Lambda Evaluator (`d in {3, 5, 7}`, all 14 patches).
Evaluates all 14 Willow surface-code patches (`9x d=3, 4x d=5, 1x d=7`) reusing `eval_willow_d7.py`.

Supports honest protocol enum:
  - `p1_prior_only` (`uses_scored_shots_for_fitting: false`, static DEM only)
  - `causal_online_syndrome_only` (`uses_scored_shots_for_fitting: true`, `uses_labels: false`,
    `strictly_causal_past_only: true`, `block_size: 1000`)
  - `even_odd_cv`
"""
from __future__ import annotations

import json
import math
import pathlib
import sys
from typing import Dict, List, Mapping, Optional, Sequence, Tuple

import numpy as np

PKG_DIR = pathlib.Path(__file__).resolve().parents[1]
if str(PKG_DIR) not in sys.path:
    sys.path.insert(0, str(PKG_DIR))
from eval_willow_d7 import BASES, SCORED_ROUNDS, fit_basis_eps, load_obs_b8, round_dir_name


def verify_v21_manifest(manifest: Mapping[str, object]) -> None:
    mode = manifest.get("protocol")
    if mode not in ("p1_prior_only", "causal_online_syndrome_only", "even_odd_cv"):
        raise ValueError(f"Invalid protocol {mode!r}")
    scored = tuple(int(x) for x in manifest.get("scored_rounds", []))
    if scored != SCORED_ROUNDS:
        raise ValueError(f"Manifest scored_rounds mismatch: {scored}")
    if mode == "p1_prior_only":
        if manifest.get("uses_scored_shots_for_fitting", False):
            raise ValueError("LEAKAGE VIOLATION: p1_prior_only cannot fit on scored shots!")
    elif mode == "causal_online_syndrome_only":
        if manifest.get("uses_labels", True):
            raise ValueError("LEAKAGE VIOLATION: causal_online_syndrome_only cannot use labels!")
        if not manifest.get("strictly_causal_past_only", False):
            raise ValueError("LEAKAGE VIOLATION: causal_online_syndrome_only must assert strictly_causal_past_only=true!")
        if int(manifest.get("block_size", 0)) <= 0:
            raise ValueError("Manifest missing positive block_size!")


def fit_patch_eps(patch_dir: pathlib.Path, preds: Mapping[Tuple[str, int], np.ndarray]) -> Dict[str, object]:
    basis_fits = {}
    tot_err = tot_shots = 0
    for b in BASES:
        errs, tots = [], []
        for r in SCORED_ROUNDS:
            y = load_obs_b8(patch_dir / b / round_dir_name(r) / "obs_flips_actual.b8")
            p = np.asarray(preds[(b, r)], dtype=np.uint8) & 1
            if p.shape != y.shape:
                raise ValueError(f"Shape mismatch {patch_dir.name} {b}/r{r}: {p.shape} vs {y.shape}")
            k = int(np.sum(p != y))
            errs.append(k)
            tots.append(int(y.size))
            tot_err += k
            tot_shots += int(y.size)
        basis_fits[b] = fit_basis_eps(SCORED_ROUNDS, errs, tots, weighted=True)
    eps_x, eps_z = basis_fits["X"]["eps"], basis_fits["Z"]["eps"]
    se_x, se_z = basis_fits["X"]["se"], basis_fits["Z"]["se"]
    eps = 0.5 * (eps_x + eps_z)
    se = 0.5 * math.hypot(se_x, se_z)
    return {
        "eps": eps, "se": se, "eps_X": eps_x, "eps_Z": eps_z,
        "se_X": se_x, "se_Z": se_z, "total_errors": tot_err, "total_shots": tot_shots,
        "basis_fits": basis_fits,
    }


def compute_lambda_fit(eps_by_d: Mapping[int, float], se_by_d: Optional[Mapping[int, float]] = None) -> Dict[str, float]:
    """
    Nature 2025 error-suppression factor Lambda:
      ln(eps_d) = ln(C) - ((d + 1) / 2) * ln(Lambda_fit)   for d in {3, 5, 7}
    (Note: slope in x = (d+1)/2 in {2, 3, 4} equals -ln(Lambda_fit)!).
    Also reports pairwise Lambda_{3/5} = eps_3 / eps_5 and Lambda_{5/7} = eps_5 / eps_7.
    """
    ds = sorted(eps_by_d.keys())
    e3, e5, e7 = eps_by_d[3], eps_by_d[5], eps_by_d[7]
    lam35 = e3 / e5
    lam57 = e5 / e7
    x = np.array([(d + 1) * 0.5 for d in ds], dtype=np.float64)
    y = np.log(np.array([eps_by_d[d] for d in ds], dtype=np.float64))
    if se_by_d is not None:
        sy = np.array([se_by_d[d] / eps_by_d[d] for d in ds], dtype=np.float64)
        w = 1.0 / (sy * sy)
    else:
        w = np.ones_like(x)
    ws = float(np.sum(w))
    xm = float(np.sum(w * x) / ws)
    ym = float(np.sum(w * y) / ws)
    sxx = float(np.sum(w * (x - xm) ** 2))
    slope = float(np.sum(w * (x - xm) * (y - ym)) / sxx)
    lam_fit = math.exp(-slope)
    return {
        "eps_3": e3, "eps_5": e5, "eps_7": e7,
        "lambda_3_5": lam35, "lambda_5_7": lam57, "lambda_fit": lam_fit,
        "log_C": ym - slope * xm, "slope_ln_eps_vs_dp1_half": slope,
    }


def summarize_full_14_patch_lambda(
    data_root: pathlib.Path,
    patch_map: Dict[int, List[str]],
    arm_preds: Mapping[Tuple[str, str, int], np.ndarray],
) -> Dict[str, object]:
    """`arm_preds` keyed by `(patch_name, basis, r)`."""
    per_patch = {}
    eps_by_d = {}
    se_by_d = {}
    for d, pnames in sorted(patch_map.items()):
        pe_list = []
        se_list = []
        for pn in pnames:
            sub = {(b, r): arm_preds[(pn, b, r)] for b in BASES for r in SCORED_ROUNDS}
            fit = fit_patch_eps(data_root / pn, sub)
            per_patch[pn] = {"d": d, **fit}
            pe_list.append(fit["eps"])
            se_list.append(fit["se"])
        # Nature 2025 averages eps across patches of identical distance d (equal patch weight)
        eps_by_d[d] = float(np.mean(pe_list))
        se_by_d[d] = float(math.sqrt(sum(s * s for s in se_list)) / len(se_list))
    lam = compute_lambda_fit(eps_by_d, se_by_d)
    # Also compute unweighted log-linear check (sensitivity)
    lam_uw = compute_lambda_fit(eps_by_d, None)
    return {
        "eps_by_d": eps_by_d,
        "se_by_d": se_by_d,
        "lambda_wls": lam,
        "lambda_unweighted_loglin": lam_uw["lambda_fit"],
        "per_patch": per_patch,
        "total_errors": int(sum(v["total_errors"] for v in per_patch.values())),
        "total_shots": int(sum(v["total_shots"] for v in per_patch.values())),
    }


def paired_bootstrap_lambda_diff(
    data_root: pathlib.Path,
    patch_map: Dict[int, List[str]],
    preds_a: Mapping[Tuple[str, str, int], np.ndarray],
    preds_b: Mapping[Tuple[str, str, int], np.ndarray],
    n_boot: int = 1000,
    seed: int = 20261224,
) -> Dict[str, object]:
    """Paired multinomial shot-level bootstrap across ALL 14 patches for eps_d and Lambda ratios."""
    rng = np.random.default_rng(seed)
    c4 = {}
    for d, pnames in sorted(patch_map.items()):
        for pn in pnames:
            for b in BASES:
                for r in SCORED_ROUNDS:
                    y = load_obs_b8(data_root / pn / b / round_dir_name(r) / "obs_flips_actual.b8")
                    ea = (preds_a[(pn, b, r)] & 1) != y
                    eb = (preds_b[(pn, b, r)] & 1) != y
                    n = int(y.size)
                    c4[(pn, b, r)] = (
                        n,
                        np.array(
                            [int(np.sum(~ea & ~eb)), int(np.sum(~ea & eb)), int(np.sum(ea & ~eb)), int(np.sum(ea & eb))],
                            dtype=np.float64,
                        ) / n,
                    )

    rec = {k: np.empty(n_boot, dtype=np.float64) for k in ("d_e3", "d_e5", "d_e7", "d_l35", "d_l57", "d_lfit", "a_lfit", "b_lfit", "a_l35", "a_l57")}
    for i in range(n_boot):
        ea_d, eb_d = {}, {}
        sa_d, sb_d = {}, {}
        for d, pnames in sorted(patch_map.items()):
            la_p, lb_p, sa_p, sb_p = [], [], [], []
            for pn in pnames:
                eax = ebx = sax = sbx = 0.0
                for b in BASES:
                    ka, kb, nl = [], [], []
                    for r in SCORED_ROUNDS:
                        n, pr = c4[(pn, b, r)]
                        dr = rng.multinomial(n, pr)
                        ka.append(int(dr[2] + dr[3]))
                        kb.append(int(dr[1] + dr[3]))
                        nl.append(n)
                    fa = fit_basis_eps(SCORED_ROUNDS, ka, nl, weighted=True)
                    fb = fit_basis_eps(SCORED_ROUNDS, kb, nl, weighted=True)
                    eax += fa["eps"]; sax += fa["se"] ** 2
                    ebx += fb["eps"]; sbx += fb["se"] ** 2
                la_p.append(0.5 * eax); lb_p.append(0.5 * ebx)
                sa_p.append(0.5 * math.sqrt(sax)); sb_p.append(0.5 * math.sqrt(sbx))
            ea_d[d] = float(np.mean(la_p)); eb_d[d] = float(np.mean(lb_p))
            sa_d[d] = float(math.sqrt(sum(s * s for s in sa_p)) / len(sa_p))
            sb_d[d] = float(math.sqrt(sum(s * s for s in sb_p)) / len(sb_p))
        fa_l = compute_lambda_fit(ea_d, sa_d)
        fb_l = compute_lambda_fit(eb_d, sb_d)
        rec["d_e3"][i] = ea_d[3] - eb_d[3]
        rec["d_e5"][i] = ea_d[5] - eb_d[5]
        rec["d_e7"][i] = ea_d[7] - eb_d[7]
        rec["d_l35"][i] = fa_l["lambda_3_5"] - fb_l["lambda_3_5"]
        rec["d_l57"][i] = fa_l["lambda_5_7"] - fb_l["lambda_5_7"]
        rec["d_lfit"][i] = fa_l["lambda_fit"] - fb_l["lambda_fit"]
        rec["a_lfit"][i] = fa_l["lambda_fit"]; rec["b_lfit"][i] = fb_l["lambda_fit"]
        rec["a_l35"][i] = fa_l["lambda_3_5"]; rec["a_l57"][i] = fa_l["lambda_5_7"]

    def ci(arr: np.ndarray) -> List[float]:
        return [float(np.percentile(arr, 2.5)), float(np.percentile(arr, 97.5))]

    return {
        "delta_eps_3": {"mean": float(rec["d_e3"].mean()), "ci95": ci(rec["d_e3"]), "p_a_worse": float(np.mean(rec["d_e3"] >= 0))},
        "delta_eps_5": {"mean": float(rec["d_e5"].mean()), "ci95": ci(rec["d_e5"]), "p_a_worse": float(np.mean(rec["d_e5"] >= 0))},
        "delta_eps_7": {"mean": float(rec["d_e7"].mean()), "ci95": ci(rec["d_e7"]), "p_a_worse": float(np.mean(rec["d_e7"] >= 0))},
        "delta_lambda_3_5": {"mean": float(rec["d_l35"].mean()), "ci95": ci(rec["d_l35"]), "p_a_lower": float(np.mean(rec["d_l35"] <= 0))},
        "delta_lambda_5_7": {"mean": float(rec["d_l57"].mean()), "ci95": ci(rec["d_l57"]), "p_a_lower": float(np.mean(rec["d_l57"] <= 0))},
        "delta_lambda_fit": {"mean": float(rec["d_lfit"].mean()), "ci95": ci(rec["d_lfit"]), "p_a_lower": float(np.mean(rec["d_lfit"] <= 0))},
        "a_lambda_fit_ci95": ci(rec["a_lfit"]),
        "b_lambda_fit_ci95": ci(rec["b_lfit"]),
        "a_lambda_3_5_ci95": ci(rec["a_l35"]),
        "a_lambda_5_7_ci95": ci(rec["a_l57"]),
    }
