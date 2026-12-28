# Run It Yourself — `plmfit-trastuzumab-cdrh3-binding-mcc`

> **Status:** `elder-plinius/V3R1T4S#1019` was withdrawn on `2026-11-30` due to repeated outer-loop test evaluations (`11` variants). See [`README.md`](./README.md).

## 1. Fast Offline Consistency Check (`< 1s`, Python 3 + NumPy)

From the package root, run:

```sh
sh verify-it-yourself/run_checks.sh
```

This executes `verify-it-yourself/verify.py`, which checks:
1. Structural and numerical invariants in `object/metrics_summary.json` (including Empirical-Bayes `P_eb` / `M_prior` matrices, stacking weights, and `3 x 3` cross-seed dot-product matrices).
2. All `12` keyed prediction CSV part files (`object/seed_{42,43,44}_{trackB_cv_learned,trackA_canonical}_part{1,2}.csv`, `36,386` test rows per seed), confirming zero embedded sequences/labels, per-part `L1`/`L2`/`mean`/`std` moments, and exact threshold parity `pred_2body == (score_2body >= tau_cv)` and `pred_1body == (score_1body >= tau_cv_1b)`.

## 2. Full End-to-End Retraining & Live Ground-Truth Recomputation (`< 90s` on CPU)

1. Download the official `LSSI-ETH/plmfit` `herH3` dataset (`17,149,024` bytes):

```sh
mkdir -p how-we-built-it/data
curl -sSL https://raw.githubusercontent.com/LSSI-ETH/plmfit/main/data/herH3/herH3_data_full.csv -o how-we-built-it/data/herH3_data_full.csv
```

2. Re-run `sh verify-it-yourself/run_checks.sh` (which detects `how-we-built-it/data/herH3_data_full.csv` and recomputes `MCC`, `AUROC`, and `AP` directly against `binary_score`), or retrain both `Track A` and `Track B` from scratch across seeds `42, 43, 44`:

```sh
python3 how-we-built-it/bet11_dual_canonical_and_cv_learned_solver.py
```
