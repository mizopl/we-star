# Run It Yourself: TDC DTI Domain-Generalization (`BindingDB_Patent`)

## 1. Offline Prediction-Table & Summary Check (`~5 seconds` on CPU)

From the root of this package, run:

```sh
sh verify-it-yourself/run_checks.sh
```

What `verify-it-yourself/verify.py` checks:
1. Structural and numerical consistency between `object/metrics_summary.json` and `object/metrics_summary_phase1_cpu_p1_p2.json` (including pre-test `train_val` inner temporal validation progression `step02`–`step07` and the 6-run test-evaluation audit).
2. Reassembles all `40` keyed prediction CSV part files (`object/seed_{1..5}_{track}_part1.csv` rows `0..24,513` + `_part2.csv` rows `24,514..49,027`) for `trackA_strict_train` (`0.57942 ± 0.00299`), `trackB_trainval_refit` (`0.57106 ± 0.00260`), `erm_baseline` (`0.51310 ± 0.00271`), and `trackF1_bayes_mmse72` (exploratory Phase-2 ablation: `0.59996 ± 0.00266`), verifying row counts, key columns (`row_index,Drug_ID,Target_ID,y_pred`), full-vector `L1`/`L2`/`mean`/`std` moments, and `5x5` cross-seed dot-product matrices.
3. When official TDC `test.csv` and `train_val.csv` (from <https://dataverse.harvard.edu/api/access/datafile/4798216>) are staged in `TDC_DATA_DIR`, `verify.py` also recomputes all 5-seed Pearson correlations (`PCC`), per-year (`2019 / 2020 / 2021`) PCCs, and `Seen-Target` / `Unseen-Target` / `Unseen-Ligand` PCCs directly against `test.csv["Y"]`.

### Reassembling a Single 49,028-Row Keyed CSV in Python

```python
import pandas as pd
df_seed1 = pd.concat([
    pd.read_csv("object/seed_1_trackA_strict_train_part1.csv"),
    pd.read_csv("object/seed_1_trackA_strict_train_part2.csv"),
], ignore_index=True)
```

---

## 2. Reproducing the Pre-Test `train_val` Validation & 5-Seed Pipeline (`how-we-built-it/`)

```sh
cd how-we-built-it
python3 step01_download_manifest_and_eda.py
python3 step02_inner_temporal_anatomy.py
python3 step03_precompute_features.py
python3 step03_test_target_ligand_kernel_on_temporal_val.py
python3 step04_test_dual_kernel_splits.py
python3 step05_test_tkrr_and_cold_models.py
python3 step05b_test_homology_tkrr.py
python3 step06b_inspect_unseen_target_homology.py
python3 step06_test_universal_kriging_and_unseen.py
python3 step07_test_full_modular_stack_splits.py
python3 step08_run_5seeds_and_verify.py
```
