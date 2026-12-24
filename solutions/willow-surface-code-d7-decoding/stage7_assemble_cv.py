#!/usr/bin/env python3
"""
Stage-7 2-Fold Even/Odd CV Assembler & Evaluator:
Combines per-run Stage-7 EBP cache files (`f{fold}_{basis}_r{r}.npz` produced by `stage7_ebp_cv.py`)
into full 1.3M-shot prediction archives and evaluates WLS eps_7 + paired bootstrap CIs:
  - Fold 0 (Odd test, 650k): calibrates 3-seed {101, 202, 303} LogReg + HistGBT + MLP strictly on Even-Val ({8} mod 10).
  - Fold 1 (Even test, 650k): symmetric, calibrates strictly on Odd-Val ({9} mod 10).
  - Fuses calibrated EBP logits with fold-matched Stage 6 (`alpha_s6 = 0.40`) and evaluates the
    fixed-rule tanh-consensus handoff (`c_tanh = 0.35`, `w_rl = 0.5`, `tau_mg = 2.5 / 3.5`).
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import sys

import numpy as np
from sklearn.ensemble import HistGradientBoostingClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.neural_network import MLPClassifier
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

WS_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(WS_DIR))

from colab_run_cv_fold_h3 import BASES, SCORED_ROUNDS, get_fold_split_indices
from ebp_lib import rdir
from eval_willow_d7 import DEFAULT_D7_ROOT, evaluate_predictions, fit_basis_eps, load_shipped_decoder, paired_bootstrap_diff


def build_ebp_features(cd, split: str, bi: int, r: int) -> np.ndarray:
    """Unsupervised EBP margins and matching-seam geometry features (no Stage-6 reads, no labels)."""
    ga = cd[f"g_a80_{split}"].astype(np.float32)
    gs = cd[f"g_st4_{split}"].astype(np.float32)
    gr = cd[f"g_rl_{split}"].astype(np.float32)
    slen = cd[f"seam_len_{split}"].astype(np.float32)
    sw = cd[f"seam_w_{split}"].astype(np.float32)
    snn = cd[f"seam_nneg_{split}"].astype(np.float32)
    nnt = cd[f"nneg_tot_{split}"].astype(np.float32)
    sr = cd[f"sr_{split}"].astype(np.float32)
    m1 = cd[f"m1_{split}"].astype(np.float32)
    st3 = cd[f"st3_{split}"].astype(np.float32)

    ta, ts, tr = np.tanh(0.35 * ga), np.tanh(0.35 * gs), np.tanh(0.35 * gr)
    mg = ta + ts + 0.5 * tr
    n = len(ga)
    return np.column_stack([
        ga, gs, gr, ta, ts, tr, mg, np.abs(mg),
        gs - ga, ga - gr, gs - gr,
        np.std(np.stack([ta, ts, tr], axis=1), axis=1),
        np.log1p(slen), np.log1p(np.maximum(0.0, sw)), np.log1p(snn), np.log1p(nnt),
        sw / np.maximum(1.0, slen), snn / np.maximum(1.0, slen),
        sr, m1, st3,
        np.full(n, r / 250.0, dtype=np.float32),
        np.full(n, float(bi), dtype=np.float32),
        gs / np.maximum(1.0, np.sqrt(slen)),
        mg / np.maximum(1.0, np.sqrt(slen)),
    ]).astype(np.float32)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--d7-root", default=os.environ.get("WILLOW_D7_ROOT", str(DEFAULT_D7_ROOT)))
    ap.add_argument("--cache-dir", default=str(WS_DIR / "stage7_cv_cache"))
    ap.add_argument("--stage6-npz", default=str(WS_DIR / "predictions/cv_full_transmon_seam_3seed.npz"))
    ap.add_argument("--pred-dir", default=str(WS_DIR / "predictions"))
    ap.add_argument("--report-out", default=str(WS_DIR / "results/stage7_cv_report.json"))
    ap.add_argument("--alpha-s6", type=float, default=0.40)
    ap.add_argument("--tau-mg", type=float, default=2.5 / 3.5)
    args = ap.parse_args()

    d7_root = pathlib.Path(args.d7_root)
    cache_dir = pathlib.Path(args.cache_dir)
    pred_dir = pathlib.Path(args.pred_dir)
    pred_dir.mkdir(parents=True, exist_ok=True)
    seeds = (101, 202, 303)
    st6_all = np.load(args.stage6_npz, allow_pickle=False)

    full = {
        k: {f"{b}_r{r}": np.zeros(50000, dtype=np.uint8) for b in BASES for r in SCORED_ROUNDS}
        for k in (
            "ebp_rl", "ebp_acq5", "ebp_st4", "ebp_3arm_lse", "ebp_only_3seed",
            "stage7_handoff", "stage7_bayes_s101", "stage7_bayes_s202", "stage7_bayes_s303", "stage7_bayes_3seed",
        )
    }

    for fold in (0, 1):
        _, va_idx, te_idx = get_fold_split_indices(fold)
        X_va_l, y_va_l, X_te_map = [], [], {}
        for bi, b in enumerate(BASES):
            for r in SCORED_ROUNDS:
                cd = np.load(cache_dir / f"f{fold}_{b}_r{r}.npz", allow_pickle=False)
                assert np.array_equal(cd["va_idx"], va_idx) and np.array_equal(cd["te_idx"], te_idx)
                y_file = np.fromfile(d7_root / b / rdir(r) / "obs_flips_actual.b8", dtype=np.uint8) & 1
                X_va_l.append(build_ebp_features(cd, "va", bi, r))
                y_va_l.append(y_file[va_idx].copy())
                X_te_map[(b, r)] = build_ebp_features(cd, "te", bi, r)

                ga_t = cd["g_a80_te"].astype(np.float32)
                gs_t = cd["g_st4_te"].astype(np.float32)
                gr_t = cd["g_rl_te"].astype(np.float32)
                mg_t = np.tanh(0.35 * ga_t) + np.tanh(0.35 * gs_t) + 0.5 * np.tanh(0.35 * gr_t)
                p_cons = (mg_t > 0.0).astype(np.uint8)
                s6_t = st6_all[f"{b}_r{r}"][te_idx] & 1
                full["ebp_rl"][f"{b}_r{r}"][te_idx] = (gr_t > 0.0).astype(np.uint8)
                full["ebp_acq5"][f"{b}_r{r}"][te_idx] = (ga_t > 0.0).astype(np.uint8)
                full["ebp_st4"][f"{b}_r{r}"][te_idx] = (gs_t > 0.0).astype(np.uint8)
                full["ebp_3arm_lse"][f"{b}_r{r}"][te_idx] = p_cons
                full["stage7_handoff"][f"{b}_r{r}"][te_idx] = np.where(np.abs(mg_t) >= args.tau_mg, p_cons, s6_t)

        X_va = np.vstack(X_va_l)
        y_va = np.concatenate(y_va_l)
        lg_ebp_ens = {k: np.zeros(len(te_idx), dtype=np.float64) for k in X_te_map}
        for sd in seeds:
            clf_lr = make_pipeline(StandardScaler(), LogisticRegression(C=0.25, max_iter=500, random_state=sd)).fit(X_va, y_va)
            clf_gbt = HistGradientBoostingClassifier(
                max_iter=200, max_depth=5, learning_rate=0.04, min_samples_leaf=100, l2_regularization=5.0, random_state=sd
            ).fit(X_va, y_va)
            clf_mlp = make_pipeline(
                StandardScaler(), MLPClassifier(hidden_layer_sizes=(64, 32), alpha=0.05, max_iter=40, early_stopping=True, random_state=sd)
            ).fit(X_va, y_va)
            for (b, r), X_te in X_te_map.items():
                p_sd = np.clip(
                    0.30 * clf_lr.predict_proba(X_te)[:, 1]
                    + 0.45 * clf_gbt.predict_proba(X_te)[:, 1]
                    + 0.25 * clf_mlp.predict_proba(X_te)[:, 1],
                    1e-5, 1.0 - 1e-5,
                )
                lg_sd = np.log(p_sd / (1.0 - p_sd))
                lg_ebp_ens[(b, r)] += lg_sd / len(seeds)
                s6_sgn = 2.0 * (st6_all[f"{b}_r{r}"][te_idx] & 1).astype(np.float64) - 1.0
                full[f"stage7_bayes_s{sd}"][f"{b}_r{r}"][te_idx] = ((lg_sd + args.alpha_s6 * s6_sgn) > 0.0).astype(np.uint8)

        for (b, r), lg_m in lg_ebp_ens.items():
            s6_sgn = 2.0 * (st6_all[f"{b}_r{r}"][te_idx] & 1).astype(np.float64) - 1.0
            full["ebp_only_3seed"][f"{b}_r{r}"][te_idx] = (lg_m > 0.0).astype(np.uint8)
            full["stage7_bayes_3seed"][f"{b}_r{r}"][te_idx] = ((lg_m + args.alpha_s6 * s6_sgn) > 0.0).astype(np.uint8)

    tr0, va0, te0 = get_fold_split_indices(0)
    tr1, va1, te1 = get_fold_split_indices(1)
    base_meta = {
        "stage": "Stage7",
        "alpha_s6": args.alpha_s6,
        "tau_mg": args.tau_mg,
        "c_tanh": 0.35,
        "w_rl": 0.5,
        "seeds": list(seeds),
        "global_hparam_disclosure": "Global scalars selected on 10% validation slice ({8} mod 10 inside Fold 1 Even); Fold 0 Odd (650k) and 1.17M excl {8} are strictly untouched.",
    }

    def make_manifest(desc: str) -> np.ndarray:
        return np.array(json.dumps({
            "protocol": "even_odd_cv",
            "scored_rounds": list(SCORED_ROUNDS),
            "description": desc,
            "measurement_firewall": "ancilla_stabilizer_rounds_0_to_r_minus_1_only_zero_final_data_qubit_bits_zero_sweep_bits",
            "folds": [
                {"fold_id": "fold0_train_even_eval_odd", "train_indices": sorted(set(tr0.tolist()) | set(va0.tolist())), "eval_indices": te0.tolist(), "used_eval_obs_for_early_stop_or_selection": False},
                {"fold_id": "fold1_train_odd_eval_even", "train_indices": sorted(set(tr1.tolist()) | set(va1.tolist())), "eval_indices": te1.tolist(), "used_eval_obs_for_early_stop_or_selection": False},
            ],
            "stage7_meta": base_meta,
        }))

    for fname, key, desc in [
        ("cv_stage7_ebp_dyn_3seed.npz", "stage7_bayes_3seed", "Stage 7 (3-Seed Ensemble): 3-arm EBP + seam Bayes Fusion (alpha_s6=0.40) + Fold-matched Stage 6"),
        ("cv_stage7_ebp_only_3seed.npz", "ebp_only_3seed", "Stage 7 Ablation: 3-Seed EBP-Only Calibrated Probability Ensemble (no Stage 6)"),
        ("cv_stage7_ebp_3arm_lse_0label.npz", "ebp_3arm_lse", "Stage 7 Ablation: 3-arm EBP tanh-consensus (Acq5+Dyn+0.5*RL; unsupervised per-fold DEMs)"),
        ("cv_stage7_zero_param_handoff.npz", "stage7_handoff", "Stage 7 Co-Result: Fixed-Rule Margin Handoff (c_tanh=0.35, w_rl=0.5, tau_mg=2.5/3.5) + Fold-matched Stage 6"),
        ("cv_stage7_ebp_st4_m1_0label.npz", "ebp_st4", "Stage 7 Ablation: M=1 EBP Acq5 + dynamic |2>/T1 (w_dw=0.85; unsupervised per-fold DEMs)"),
        ("cv_stage7_ebp_dyn_s101.npz", "stage7_bayes_s101", "Stage 7 Seed 101"),
        ("cv_stage7_ebp_dyn_s202.npz", "stage7_bayes_s202", "Stage 7 Seed 202"),
        ("cv_stage7_ebp_dyn_s303.npz", "stage7_bayes_s303", "Stage 7 Seed 303"),
    ]:
        np.savez_compressed(pred_dir / fname, manifest_json=make_manifest(desc), **full[key])

    st6_dict = {(b, r): st6_all[f"{b}_r{r}"] & 1 for b in BASES for r in SCORED_ROUNDS}
    lib_dict = load_shipped_decoder(d7_root, "libra_decoder_with_rl_optimized_prior")
    report = {"alpha_s6": args.alpha_s6, "tau_mg": args.tau_mg, "results": {}}
    for nm in ("ebp_rl", "ebp_acq5", "ebp_st4", "ebp_3arm_lse", "ebp_only_3seed", "stage7_handoff", "stage7_bayes_s101", "stage7_bayes_s202", "stage7_bayes_s303", "stage7_bayes_3seed"):
        pt = {(b, r): full[nm][f"{b}_r{r}"] for b in BASES for r in SCORED_ROUNDS}
        ev = evaluate_predictions(d7_root, pt, weighted=True)
        report["results"][nm] = {
            "eps_7": ev["eps_7"], "se_7": ev["se_7"], "eps_X": ev["eps_X"], "eps_Z": ev["eps_Z"],
            "total_errors": ev["total_errors"],
            "delta_vs_st6": paired_bootstrap_diff(d7_root, pt, st6_dict, n_boot=2000),
            "delta_vs_libra": paired_bootstrap_diff(d7_root, pt, lib_dict, n_boot=2000),
        }
        print(f"  {nm:20s}: eps_7={ev['eps_7']*1e3:.4f}e-3 (X={ev['eps_X']*1e3:.4f}, Z={ev['eps_Z']*1e3:.4f}) tot={ev['total_errors']:,}")
    pathlib.Path(args.report_out).write_text(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
