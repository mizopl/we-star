# Run It Yourself (`iedb-mhci-bd2009-blind-auc`)

> **Status:** `elder-plinius/V3R1T4S#763` is closed/rejected (see [`README.md`](./README.md)).

1. Ensure `python3` (`>= 3.9`) with `numpy`, `scipy`, and `scikit-learn` is available.
2. From the root of this package directory, execute:
   ```sh
   sh verify-it-yourself/run_checks.sh
   ```
3. The script runs `verify-it-yourself/verify.py`, performing in **`~0.45` seconds single-thread CPU time**:
   - **Summary & Training-Boundary Flags:** loads `object/bd2009_blind_metrics_summary.json` and `object/blind_predictions.npz` and checks the recorded split boundary metadata (`post2009_training_rows_used == 0`).
   - **Exact 87-Dataset `Blind` ROC-AUC Re-Computation (`26,861` measurements, `9,213` binders at `meas < 500.0` nM):** recomputes every per-dataset ROC-AUC directly from raw per-peptide predictions and binary labels in `object/blind_predictions.npz`, checking `0 / 87` discrepancies for both **Variant A (`Pure Sequence f(allele, seq)`: `0.889379`, `+0.006057` vs `NetMHC = 0.883322`, `+0.006331` vs `NetMHCpan = 0.883048`, `+0.041990` vs `SMM-PMBEC = 0.847389`)** and **Variant B (`Sequence + BD2009 IRT`: `0.889556`, `+0.006234` vs `NetMHC`, `+0.006508` vs `NetMHCpan`, `+0.042167` vs `SMM-PMBEC`, `57 / 87` wins vs `NetMHC`, two-sided binomial sign test `p = 0.005014`)**.
   - **Small-Allele Slice (`20` smallest training alleles, `size_cv` `57..326`):** checks Variant A (`0.850714`) and Variant B (`0.850861`) vs `NetMHC` (`0.830038`), `NetMHCpan` (`0.829313`), and `SMM-PMBEC` (`0.746466`).
   - **CV-to-Blind Optimism Gap & Leakage Curve:** checks the homology-damped 5-fold `cv_rnd` OOF mean AUC (`0.907408`; optimism gap `0.017852` / `0.018028`) and the 6-point temporal leakage curve across `42,038` unique post-2009 `(mhckey, sequence)` rows, printing `PASS`.
