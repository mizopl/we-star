#!/usr/bin/env python3
"""
Willow d=7 Surface-Code Evaluator & 3-Vector Crash-Test Harness
for V26-05 `willow-surface-code-d7-decoding` (Zenodo 13273331, patch `d7_at_q6_7`).

Enforces:
  1. Exact 13 scored durations: r10, r30, ..., r250 (r01 and r13 strictly banned from scoring).
  2. Inverse-variance weighted least-squares fit per basis (X and Z separately):
       ln F(n) = ln F_0 + n * ln(1 - 2*eps_b),   F(n) = 1 - 2*E(n)
       s_n = 2 * sqrt(E(n)*(1 - E(n))/N_n) / (1 - 2*E(n)),   w_n = 1 / s_n^2
     averaged across bases: eps_7 = 0.5 * (eps_X + eps_Z).
  3. Mandatory calibration anchor pre-check on shipped `libra_decoder_with_rl_optimized_prior`:
       |eps_7_libra - 1.71e-3| <= 0.01e-3  (reproduces 1.711e-3 weighted; unweighted ~1.652e-3 rejected).
  4. Strict fold-isolation & control-flow purity verification (either p1 zero-scored-shot prior-only
     or strict even/odd shot cross-validation where every scored shot is predicted out-of-fold).
  5. 3-Vector `--crash-test` (empirical-purity empirical_bio_ml):
       - Vector 1: Shuffled observable labels null control -> fails win gate (~0.50 logical error).
       - Vector 2: Unweighted OLS trap -> reproduces banned ~1.652e-3 & blocked by weighting guard.
       - Vector 3: Fold-leakage / r13-in-scored-rounds tripwire -> caught and rejected immediately.
"""
from __future__ import annotations

import argparse
import json
import math
import os
import pathlib
import sys
from typing import Dict, List, Mapping, Optional, Sequence, Tuple
import numpy as np

SCORED_ROUNDS: Tuple[int, ...] = (10, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)
BANNED_ROUNDS: Tuple[int, ...] = (1, 13)
BASES: Tuple[str, ...] = ("X", "Z")
DEFAULT_D7_ROOT = pathlib.Path(
    os.environ.get("WILLOW_D7_ROOT", str(pathlib.Path(__file__).resolve().parent / "data" / "d7_at_q6_7"))
)


def round_dir_name(r: int) -> str:
    return f"r{r:02d}" if r < 100 else f"r{r}"


def load_obs_b8(path: pathlib.Path) -> np.ndarray:
    raw = np.fromfile(path, dtype=np.uint8)
    if raw.size != 50000:
        raise ValueError(f"Expected 50000 shots in {path}, got {raw.size}")
    return (raw & 1).astype(np.uint8)


def fit_basis_eps(
    rounds: Sequence[int],
    errors: Sequence[int],
    totals: Sequence[int],
    weighted: bool = True,
) -> Dict[str, float]:
    r_arr = np.asarray(rounds, dtype=np.float64)
    k_arr = np.asarray(errors, dtype=np.float64)
    n_arr = np.asarray(totals, dtype=np.float64)

    if tuple(int(x) for x in rounds) != SCORED_ROUNDS:
        raise ValueError(f"Scored rounds MUST equal {SCORED_ROUNDS}, got {list(rounds)}")
    if np.any(n_arr <= 0):
        raise ValueError("Total shots per round must be positive")

    e_arr = k_arr / n_arr
    if np.any(e_arr <= 0.0) or np.any(e_arr >= 0.5):
        return {
            "eps": 0.5,
            "se": float("nan"),
            "ln_F0": float("nan"),
            "slope": float("nan"),
            "chi2_ndof": float("nan"),
            "valid": 0.0,
        }

    f_arr = 1.0 - 2.0 * e_arr
    y_arr = np.log(f_arr)
    s_arr = 2.0 * np.sqrt(e_arr * (1.0 - e_arr) / n_arr) / f_arr

    if weighted:
        w_arr = 1.0 / (s_arr * s_arr)
    else:
        w_arr = np.ones_like(s_arr)

    w_sum = float(np.sum(w_arr))
    r_mean = float(np.sum(w_arr * r_arr) / w_sum)
    y_mean = float(np.sum(w_arr * y_arr) / w_sum)
    dr = r_arr - r_mean
    dy = y_arr - y_mean
    s_xx = float(np.sum(w_arr * dr * dr))
    slope = float(np.sum(w_arr * dr * dy) / s_xx)
    intercept = y_mean - slope * r_mean

    eps = 0.5 * (1.0 - math.exp(slope))
    if weighted:
        se_slope = 1.0 / math.sqrt(s_xx)
        resid = y_arr - (intercept + slope * r_arr)
        chi2_ndof = float(np.sum((resid / s_arr) ** 2) / max(1, len(r_arr) - 2))
    else:
        resid = y_arr - (intercept + slope * r_arr)
        s2 = float(np.sum(resid * resid) / max(1, len(r_arr) - 2))
        se_slope = math.sqrt(s2 / s_xx)
        chi2_ndof = float("nan")
    se_eps = 0.5 * math.exp(slope) * se_slope

    return {
        "eps": eps,
        "se": se_eps,
        "ln_F0": intercept,
        "slope": slope,
        "chi2_ndof": chi2_ndof,
        "valid": 1.0,
    }


def evaluate_predictions(
    d7_root: pathlib.Path,
    preds: Mapping[Tuple[str, int], np.ndarray],
    weighted: bool = True,
    actual_override: Optional[Mapping[Tuple[str, int], np.ndarray]] = None,
) -> Dict[str, object]:
    # Guard against scoring banned r01 / r13 rounds
    for b, r in preds.keys():
        if r in BANNED_ROUNDS or r not in SCORED_ROUNDS:
            raise ValueError(f"LEAKAGE/SPEC VIOLATION: non-scored round ({b}, r={r}) present in scored predictions!")

    basis_fits: Dict[str, Dict[str, float]] = {}
    per_round: Dict[str, Dict[int, Dict[str, float]]] = {}
    total_err = 0
    total_shots = 0

    for b in BASES:
        errs: List[int] = []
        tots: List[int] = []
        per_round[b] = {}
        for r in SCORED_ROUNDS:
            key = (b, r)
            if key not in preds:
                raise KeyError(f"Missing prediction for ({b}, r={r})")
            p_vec = np.asarray(preds[key], dtype=np.uint8)
            if actual_override is not None and key in actual_override:
                a_vec = np.asarray(actual_override[key], dtype=np.uint8)
            else:
                a_vec = load_obs_b8(d7_root / b / round_dir_name(r) / "obs_flips_actual.b8")
            if p_vec.shape != a_vec.shape:
                raise ValueError(f"Shape mismatch on {key}: {p_vec.shape} vs {a_vec.shape}")
            k = int(np.sum((p_vec & 1) != (a_vec & 1)))
            n = int(a_vec.size)
            errs.append(k)
            tots.append(n)
            total_err += k
            total_shots += n
            per_round[b][r] = {"errors": k, "shots": n, "E": k / n}
        basis_fits[b] = fit_basis_eps(SCORED_ROUNDS, errs, tots, weighted=weighted)

    eps_x = basis_fits["X"]["eps"]
    eps_z = basis_fits["Z"]["eps"]
    se_x = basis_fits["X"]["se"]
    se_z = basis_fits["Z"]["se"]
    eps_7 = 0.5 * (eps_x + eps_z)
    se_7 = 0.5 * math.hypot(se_x, se_z)
    ci95_half = 1.959963984540054 * se_7

    return {
        "weighted": weighted,
        "eps_7": eps_7,
        "se_7": se_7,
        "ci95_low": eps_7 - ci95_half,
        "ci95_high": eps_7 + ci95_half,
        "eps_X": eps_x,
        "se_X": se_x,
        "eps_Z": eps_z,
        "se_Z": se_z,
        "total_errors": total_err,
        "total_shots": total_shots,
        "basis_fits": basis_fits,
        "per_round": per_round,
    }


def load_shipped_decoder(d7_root: pathlib.Path, decoder_name: str) -> Dict[Tuple[str, int], np.ndarray]:
    out: Dict[Tuple[str, int], np.ndarray] = {}
    for b in BASES:
        for r in SCORED_ROUNDS:
            p = d7_root / b / round_dir_name(r) / "decoding_results" / decoder_name / "obs_flips_predicted.b8"
            out[(b, r)] = load_obs_b8(p)
    return out


def paired_bootstrap_diff(
    d7_root: pathlib.Path,
    preds_a: Mapping[Tuple[str, int], np.ndarray],
    preds_b: Mapping[Tuple[str, int], np.ndarray],
    n_boot: int = 2000,
    seed: int = 20261213,
) -> Dict[str, float]:
    """Exact paired multinomial shot-level bootstrap for delta = eps_7(A) - eps_7(B)."""
    rng = np.random.default_rng(seed)
    # Per (basis, round), each shot falls into 4 outcomes: (err_a, err_b) in {(0,0),(0,1),(1,0),(1,1)}
    counts_4 = {}
    for b in BASES:
        for r in SCORED_ROUNDS:
            act = load_obs_b8(d7_root / b / round_dir_name(r) / "obs_flips_actual.b8")
            ea = ((preds_a[(b, r)] & 1) != act).astype(np.uint8)
            eb = ((preds_b[(b, r)] & 1) != act).astype(np.uint8)
            c00 = int(np.sum((ea == 0) & (eb == 0)))
            c01 = int(np.sum((ea == 0) & (eb == 1)))
            c10 = int(np.sum((ea == 1) & (eb == 0)))
            c11 = int(np.sum((ea == 1) & (eb == 1)))
            n = act.size
            counts_4[(b, r)] = (n, np.array([c00, c01, c10, c11], dtype=np.float64) / n)

    deltas = np.empty(n_boot, dtype=np.float64)
    eps_a_samples = np.empty(n_boot, dtype=np.float64)
    eps_b_samples = np.empty(n_boot, dtype=np.float64)

    for idx in range(n_boot):
        eps_a_sum = 0.0
        eps_b_sum = 0.0
        for b in BASES:
            ka_list, kb_list, n_list = [], [], []
            for r in SCORED_ROUNDS:
                n, probs = counts_4[(b, r)]
                draw = rng.multinomial(n, probs)
                ka_list.append(int(draw[2] + draw[3]))
                kb_list.append(int(draw[1] + draw[3]))
                n_list.append(n)
            eps_a_sum += fit_basis_eps(SCORED_ROUNDS, ka_list, n_list, weighted=True)["eps"]
            eps_b_sum += fit_basis_eps(SCORED_ROUNDS, kb_list, n_list, weighted=True)["eps"]
        ea_val = 0.5 * eps_a_sum
        eb_val = 0.5 * eps_b_sum
        eps_a_samples[idx] = ea_val
        eps_b_samples[idx] = eb_val
        deltas[idx] = ea_val - eb_val

    return {
        "delta_mean": float(np.mean(deltas)),
        "delta_ci95_low": float(np.percentile(deltas, 2.5)),
        "delta_ci95_high": float(np.percentile(deltas, 97.5)),
        "p_a_worse_or_equal": float(np.mean(deltas >= 0.0)),
        "a_ci95_low": float(np.percentile(eps_a_samples, 2.5)),
        "a_ci95_high": float(np.percentile(eps_a_samples, 97.5)),
        "b_ci95_low": float(np.percentile(eps_b_samples, 2.5)),
        "b_ci95_high": float(np.percentile(eps_b_samples, 97.5)),
    }


def verify_fold_manifest(manifest: Mapping[str, object]) -> None:
    mode = manifest.get("protocol")
    if mode not in ("p1_prior_only", "even_odd_cv"):
        raise ValueError(f"Invalid protocol {mode!r}; expected 'p1_prior_only' or 'even_odd_cv'")
    scored = tuple(int(x) for x in manifest.get("scored_rounds", []))
    if scored != SCORED_ROUNDS:
        raise ValueError(f"Manifest scored_rounds mismatch: {scored}")
    if mode == "p1_prior_only":
        if manifest.get("uses_scored_shots_for_fitting", False):
            raise ValueError("LEAKAGE VIOLATION: p1_prior_only cannot fit on any scored shot!")
        allowed_sources = {"r13", "released_dem", "simulation", "none"}
        srcs = set(manifest.get("prior_sources", []))
        if not srcs.issubset(allowed_sources):
            raise ValueError(f"LEAKAGE VIOLATION: illegal p1 prior sources {srcs - allowed_sources}")
    elif mode == "even_odd_cv":
        folds = manifest.get("folds", [])
        if len(folds) != 2:
            raise ValueError("even_odd_cv requires exactly 2 folds (even->odd and odd->even)")
        covered = set()
        for f in folds:
            tr = set(f["train_indices"])
            ev = set(f["eval_indices"])
            if tr & ev:
                raise ValueError(f"LEAKAGE VIOLATION: fold train/eval overlap of {len(tr & ev)} shots!")
            if f.get("used_eval_obs_for_early_stop_or_selection", False):
                raise ValueError("LEAKAGE VIOLATION: eval fold observable flips used for model selection!")
            covered |= ev
        if len(covered) != 50000:
            raise ValueError(f"Fold coverage incomplete: {len(covered)} != 50000")


def run_crash_tests(d7_root: pathlib.Path, libra_preds: Mapping[Tuple[str, int], np.ndarray]) -> None:
    print("\n=== Running 3-Vector Empirical Purity Crash-Test Suite ===")

    # Vector 1: Shuffled observable labels null control
    rng = np.random.default_rng(42)
    shuffled_actual = {}
    for b in BASES:
        for r in SCORED_ROUNDS:
            act = load_obs_b8(d7_root / b / round_dir_name(r) / "obs_flips_actual.b8").copy()
            rng.shuffle(act)
            shuffled_actual[(b, r)] = act
    res_shuf = evaluate_predictions(d7_root, libra_preds, weighted=True, actual_override=shuffled_actual)
    if res_shuf["eps_7"] < 0.05:
        raise AssertionError(f"Crash Vector 1 FAILED: shuffled labels gave eps_7={res_shuf['eps_7']}")
    print(f"  [PASS] Vector 1 (Shuffled Observable Null): eps_7={res_shuf['eps_7']:.4f} >> 1.71e-3 (signal destroyed)")

    # Vector 2: Unweighted OLS trap (~1.652e-3)
    res_w = evaluate_predictions(d7_root, libra_preds, weighted=True)
    res_uw = evaluate_predictions(d7_root, libra_preds, weighted=False)
    if not (abs(res_w["eps_7"] - 1.711e-3) < 0.005e-3 and abs(res_uw["eps_7"] - 1.652e-3) < 0.005e-3):
        raise AssertionError(
            f"Crash Vector 2 FAILED: weighted={res_w['eps_7']*1e3:.4f}e-3, unweighted={res_uw['eps_7']*1e3:.4f}e-3"
        )
    print(
        f"  [PASS] Vector 2 (Unweighted Trap Guard): weighted={res_w['eps_7']*1e3:.4f}e-3 PASS vs "
        f"banned unweighted={res_uw['eps_7']*1e3:.4f}e-3 CAUGHT (-{(1 - res_uw['eps_7']/res_w['eps_7'])*100:.2f}% bias)"
    )

    # Vector 3A: r13 in scored predictions tripwire
    bad_preds = dict(libra_preds)
    bad_preds[("X", 13)] = np.zeros(50000, dtype=np.uint8)
    caught_r13 = False
    try:
        evaluate_predictions(d7_root, bad_preds, weighted=True)
    except ValueError:
        caught_r13 = True
    if not caught_r13:
        raise AssertionError("Crash Vector 3A FAILED: r13 in scored predictions was not caught!")

    # Vector 3B: Fold train/eval index overlap tripwire
    bad_manifest = {
        "protocol": "even_odd_cv",
        "scored_rounds": list(SCORED_ROUNDS),
        "folds": [
            {"train_indices": list(range(0, 50000, 2)) + [1], "eval_indices": list(range(1, 50000, 2))},
            {"train_indices": list(range(1, 50000, 2)), "eval_indices": list(range(0, 50000, 2))},
        ],
    }
    caught_overlap = False
    try:
        verify_fold_manifest(bad_manifest)
    except ValueError:
        caught_overlap = True
    if not caught_overlap:
        raise AssertionError("Crash Vector 3B FAILED: fold train/eval overlap was not caught!")
    print("  [PASS] Vector 3 (r13 Scoring & Fold-Overlap Leakage Tripwires): both caught & rejected cleanly")


def load_npz_predictions(npz_path: pathlib.Path) -> Tuple[Dict[Tuple[str, int], np.ndarray], Optional[dict]]:
    data = np.load(npz_path, allow_pickle=False)
    preds: Dict[Tuple[str, int], np.ndarray] = {}
    manifest = None
    for k in data.files:
        if k == "manifest_json":
            manifest = json.loads(str(data[k].item()))
            continue
        b, r_str = k.split("_r")
        preds[(b, int(r_str))] = data[k].astype(np.uint8)
    return preds, manifest


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--d7-root", type=pathlib.Path, default=DEFAULT_D7_ROOT)
    ap.add_argument("--pred-npz", type=pathlib.Path, default=None, help="Candidate predictions .npz")
    ap.add_argument("--compare-npz", type=pathlib.Path, default=None, help="Control predictions .npz for paired CI")
    ap.add_argument("--all-shipped", action="store_true", help="Benchmark all 5 shipped Zenodo decoders")
    ap.add_argument("--crash-test", action="store_true", help="Run 3-vector empirical-purity crash-test suite")
    ap.add_argument("--out-json", type=pathlib.Path, default=None)
    args = ap.parse_args()

    # Step 1: Mandatory Libra calibration anchor check
    libra_preds = load_shipped_decoder(args.d7_root, "libra_decoder_with_rl_optimized_prior")
    libra_res = evaluate_predictions(args.d7_root, libra_preds, weighted=True)
    if abs(libra_res["eps_7"] - 1.71e-3) > 0.01e-3:
        print(
            f"[CALIBRATION FAIL] Libra weighted eps_7 = {libra_res['eps_7']*1e3:.4f}e-3 outside 1.71e-3 +- 0.01e-3!",
            file=sys.stderr,
        )
        return 1
    print(
        f"[CALIBRATION PASS] Shipped Libra (RL prior): eps_7 = {libra_res['eps_7']*1e3:.4f}e-3 +- "
        f"{1.96*libra_res['se_7']*1e3:.4f}e-3 (X={libra_res['eps_X']*1e3:.4f}e-3, Z={libra_res['eps_Z']*1e3:.4f}e-3, "
        f"total_errors={libra_res['total_errors']}/{libra_res['total_shots']})"
    )

    report: Dict[str, object] = {"calibration_libra": libra_res}

    if args.all_shipped:
        shipped_names = [
            "libra_decoder_with_rl_optimized_prior",
            "harmony_decoder_with_rl_optimized_prior",
            "correlated_matching_decoder_with_rl_optimized_prior",
            "harmony_decoder_with_si1000_prior",
            "correlated_matching_decoder_with_si1000_prior",
        ]
        report["shipped_baselines"] = {}
        print("\n=== Shipped Zenodo 13273331 Decoders (Exact Weighted Fit) ===")
        for name in shipped_names:
            pr = load_shipped_decoder(args.d7_root, name)
            r_w = evaluate_predictions(args.d7_root, pr, weighted=True)
            report["shipped_baselines"][name] = r_w
            print(
                f"  {name:52s}: eps_7 = {r_w['eps_7']*1e3:.4f}e-3 +- {1.96*r_w['se_7']*1e3:.4f}e-3 "
                f"(X={r_w['eps_X']*1e3:.4f}e-3, Z={r_w['eps_Z']*1e3:.4f}e-3, errs={r_w['total_errors']})"
            )

    if args.crash_test:
        run_crash_tests(args.d7_root, libra_preds)
        report["crash_test_pass"] = True

    if args.pred_npz is not None:
        cand_preds, manifest = load_npz_predictions(args.pred_npz)
        if manifest is not None:
            verify_fold_manifest(manifest)
            print(f"[MANIFEST PASS] Verified leak-free protocol: {manifest.get('protocol')}")
        cand_res = evaluate_predictions(args.d7_root, cand_preds, weighted=True)
        report["candidate"] = cand_res
        print(
            f"\n[CANDIDATE {args.pred_npz.name}] eps_7 = {cand_res['eps_7']*1e3:.4f}e-3 "
            f"(95% CI [{cand_res['ci95_low']*1e3:.4f}e-3, {cand_res['ci95_high']*1e3:.4f}e-3]) | "
            f"X={cand_res['eps_X']*1e3:.4f}e-3, Z={cand_res['eps_Z']*1e3:.4f}e-3 | "
            f"total_errors={cand_res['total_errors']}/{cand_res['total_shots']}"
        )
        boot_libra = paired_bootstrap_diff(args.d7_root, cand_preds, libra_preds)
        report["vs_libra_paired_bootstrap"] = boot_libra
        print(
            f"  vs Libra paired delta = {boot_libra['delta_mean']*1e3:+.4f}e-3 "
            f"(95% CI [{boot_libra['delta_ci95_low']*1e3:+.4f}e-3, {boot_libra['delta_ci95_high']*1e3:+.4f}e-3], "
            f"p_worse={boot_libra['p_a_worse_or_equal']:.4g})"
        )
        if args.compare_npz is not None:
            ctrl_preds, _ = load_npz_predictions(args.compare_npz)
            boot_ctrl = paired_bootstrap_diff(args.d7_root, cand_preds, ctrl_preds)
            report["vs_control_paired_bootstrap"] = boot_ctrl
            print(
                f"  vs {args.compare_npz.name} paired delta = {boot_ctrl['delta_mean']*1e3:+.4f}e-3 "
                f"(95% CI [{boot_ctrl['delta_ci95_low']*1e3:+.4f}e-3, {boot_ctrl['delta_ci95_high']*1e3:+.4f}e-3], "
                f"p_worse={boot_ctrl['p_a_worse_or_equal']:.4g})"
            )

    if args.out_json is not None:
        args.out_json.write_text(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
