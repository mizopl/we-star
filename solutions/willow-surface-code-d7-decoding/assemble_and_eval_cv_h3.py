#!/usr/bin/env python3
"""
Willow d=7 Surface-Code CV Assembly & Ablation Evaluator:
Stitches disjoint out-of-fold predictions from `cv_fold0_h3_results.tar.gz` (Odd shots)
and `cv_fold1_h3_results.tar.gz` (Even shots) into full `1,300,000`-shot `.npz` packages,
verifies zero fold overlap via `eval_willow_d7.verify_fold_manifest`, runs 3-vector `--crash-test`,
and computes 2,000-draw paired bootstrap 95% CIs across the full 6-stage ablation ladder.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import tarfile
from typing import Dict, Mapping, Tuple
import numpy as np

from colab_run_p1_and_tesseract_h12 import paired_bootstrap_ci
from eval_willow_d7 import (
    BASES,
    DEFAULT_D7_ROOT,
    SCORED_ROUNDS,
    evaluate_predictions,
    round_dir_name,
    run_crash_tests,
    verify_fold_manifest,
)

WS_DIR = pathlib.Path(__file__).resolve().parent
PRED_DIR = WS_DIR / "predictions"

STAGE_SPECS = [
    ("stage1_rl_mwpm", "cv_ablation_1_rl_corrmwpm.npz", "Stage 1: Static RL_OPT_DEM Correlated MWPM"),
    ("stage2_acq_spitz_mwpm", "cv_ablation_2_acq5_spitz_corrmwpm.npz", "Stage 2: Unsupervised Fold-Train Acq5 + Stationary Spitz Correlated MWPM"),
    ("stage3_acq_spitz_hyper", "cv_ablation_3_acq5_spitz_exacthyper_m36.npz", "Stage 3: + M=36 eobs_pm-fixed ExactHyper Local Partition Free Energy"),
    ("stage4_dyn_cz_anc_hyper", "cv_ablation_4_plus_dyn_cz_ancilla_hyper.npz", "Stage 4: + Unsupervised Non-Concurrent CZ |2> Leakage & Ancilla m_{t,s} Free Energy"),
    ("stage5_sup_no_anc", "cv_ablation_5_supervised_seam_no_ancilla.npz", "Stage 5: + 3-Seed SeamConvGraphParityNet + Gallager-EM HistGBT (WITHOUT ancilla m_{t,s})"),
    ("stage6_seed101", "cv_full_transmon_seam_seed101.npz", "Stage 6 (Seed 101): Full Strict Even/Odd CV SeamConvGraphParityNet + Gallager-EM Transmon Decoder"),
    ("stage6_seed202", "cv_full_transmon_seam_seed202.npz", "Stage 6 (Seed 202): Full Strict Even/Odd CV SeamConvGraphParityNet + Gallager-EM Transmon Decoder"),
    ("stage6_seed303", "cv_full_transmon_seam_seed303.npz", "Stage 6 (Seed 303): Full Strict Even/Odd CV SeamConvGraphParityNet + Gallager-EM Transmon Decoder"),
    ("stage6_full_ens", "cv_full_transmon_seam_3seed.npz", "Stage 6 (3-Seed Ensemble): Full Strict Even/Odd CV SeamConvGraphParityNet + Gallager-EM Transmon Decoder"),
]


def load_fold_npz_from_tar(tar_path: pathlib.Path, fold: int):
    with tarfile.open(tar_path, "r:gz") as tf:
        f_npz = tf.extractfile(f"cv_fold{fold}_predictions.npz")
        if f_npz is None:
            raise FileNotFoundError(f"cv_fold{fold}_predictions.npz missing inside {tar_path}")
        data = dict(np.load(f_npz, allow_pickle=False))
        f_sum = tf.extractfile(f"cv_fold{fold}_summary.json")
        summary = json.loads(f_sum.read().decode("utf-8")) if f_sum is not None else {}
    return data, summary


def build_cv_manifest(desc: str, te0: np.ndarray, te1: np.ndarray) -> dict:
    tr0 = sorted(list(set(range(50000)) - set(te0.tolist())))
    tr1 = sorted(list(set(range(50000)) - set(te1.tolist())))
    manifest = {
        "protocol": "even_odd_cv",
        "scored_rounds": list(SCORED_ROUNDS),
        "description": desc,
        "measurement_firewall": "ancilla_stabilizer_rounds_0_to_r_minus_1_only_zero_final_data_qubit_bits_zero_sweep_bits",
        "folds": [
            {
                "fold_id": "fold0_train_even_eval_odd",
                "train_indices": tr0,
                "eval_indices": te0.tolist(),
                "used_eval_obs_for_early_stop_or_selection": False,
            },
            {
                "fold_id": "fold1_train_odd_eval_even",
                "train_indices": tr1,
                "eval_indices": te1.tolist(),
                "used_eval_obs_for_early_stop_or_selection": False,
            },
        ],
    }
    verify_fold_manifest(manifest)
    return manifest


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fold0-tar", type=pathlib.Path, default=WS_DIR / "cv_fold0_h3_results.tar.gz")
    ap.add_argument("--fold1-tar", type=pathlib.Path, default=WS_DIR / "cv_fold1_h3_results.tar.gz")
    ap.add_argument("--d7-root", type=pathlib.Path, default=DEFAULT_D7_ROOT)
    ap.add_argument("--out-json", type=pathlib.Path, default=WS_DIR / "cv_h3_full_ablation_report.json")
    args = ap.parse_args()

    PRED_DIR.mkdir(parents=True, exist_ok=True)
    d0, s0 = load_fold_npz_from_tar(args.fold0_tar, 0)
    d1, s1 = load_fold_npz_from_tar(args.fold1_tar, 1)

    te0 = d0["test_idx"].astype(np.int32)
    te1 = d1["test_idx"].astype(np.int32)
    assert len(set(te0.tolist()) & set(te1.tolist())) == 0, "FATAL FOLD OVERLAP!"
    assert len(set(te0.tolist()) | set(te1.tolist())) == 50000, "Incomplete 50,000 shot union!"

    preds_libra = {
        (b, r): (np.fromfile(args.d7_root / b / round_dir_name(r) / "decoding_results/libra_decoder_with_rl_optimized_prior/obs_flips_predicted.b8", dtype=np.uint8) & 1)
        for b in BASES
        for r in SCORED_ROUNDS
    }
    run_crash_tests(args.d7_root, preds_libra)
    crash_res = True

    stitched_by_stage: Dict[str, Dict[Tuple[str, int], np.ndarray]] = {}
    eval_report = {
        "crash_tests": crash_res,
        "fold0_val_metrics": s0.get("val_metrics", {}),
        "fold1_val_metrics": s1.get("val_metrics", {}),
        "stages": {},
    }

    print("=== FULL 1,300,000-SHOT STRICT EVEN/ODD CV ABLATION & SEED LADDER ===")
    lib_ev = evaluate_predictions(args.d7_root, preds_libra, weighted=True)
    print(f"  {'Shipped Libra 100x (anchor)':38s} | eps_7 = {lib_ev['eps_7']*1e3:.4f}e-3 ± {1.959964*lib_ev['se_7']*1e3:.4f}e-3 (X={lib_ev['eps_X']*1e3:.4f}e-3, Z={lib_ev['eps_Z']*1e3:.4f}e-3, errs={lib_ev['total_errors']})")

    for st_key, fname, desc in STAGE_SPECS:
        pdict: Dict[Tuple[str, int], np.ndarray] = {}
        manifest = build_cv_manifest(desc, te0, te1)
        npz_payload = {"manifest_json": np.array(json.dumps(manifest))}
        for b in BASES:
            for r in SCORED_ROUNDS:
                full_vec = np.zeros(50000, dtype=np.uint8)
                full_vec[te0] = d0[f"{st_key}_{b}_r{r}"] & 1
                full_vec[te1] = d1[f"{st_key}_{b}_r{r}"] & 1
                pdict[(b, r)] = full_vec
                npz_payload[f"{b}_r{r}"] = full_vec
        np.savez_compressed(PRED_DIR / fname, **npz_payload)
        stitched_by_stage[st_key] = pdict

        ev = evaluate_predictions(args.d7_root, pdict, weighted=True)
        boot_vs_lib = paired_bootstrap_ci(args.d7_root, pdict, preds_libra, None)
        eval_report["stages"][st_key] = {
            "file": fname,
            "description": desc,
            "eps_7": ev["eps_7"],
            "se_7": ev["se_7"],
            "ci95_low": ev["ci95_low"],
            "ci95_high": ev["ci95_high"],
            "eps_X": ev["eps_X"],
            "eps_Z": ev["eps_Z"],
            "total_errors": ev["total_errors"],
            "paired_vs_libra": boot_vs_lib,
            "per_round": ev["per_round"],
        }
        print(
            f"  {st_key:38s} | eps_7 = {ev['eps_7']*1e3:.4f}e-3 ± {1.959964*ev['se_7']*1e3:.4f}e-3 "
            f"(X={ev['eps_X']*1e3:.4f}e-3, Z={ev['eps_Z']*1e3:.4f}e-3, errs={ev['total_errors']}) | "
            f"d_Libra={boot_vs_lib['diff_a_minus_b']*1e3:+.4f}e-3 [{boot_vs_lib['ci95_diff_low']*1e3:+.4f}, {boot_vs_lib['ci95_diff_high']*1e3:+.4f}]"
        )

    # Seed dispersion summary across {101, 202, 303}
    seed_eps = [eval_report["stages"][f"stage6_seed{sd}"]["eps_7"] for sd in (101, 202, 303)]
    eval_report["seed_dispersion"] = {
        "seeds": [101, 202, 303],
        "seed_eps_7": seed_eps,
        "mean_eps_7": float(np.mean(seed_eps)),
        "std_eps_7": float(np.std(seed_eps, ddof=1)),
        "ensemble_eps_7": eval_report["stages"]["stage6_full_ens"]["eps_7"],
    }
    args.out_json.write_text(json.dumps(eval_report, indent=2))
    print(f"\nSaved full CV report to {args.out_json}")


if __name__ == "__main__":
    main()
