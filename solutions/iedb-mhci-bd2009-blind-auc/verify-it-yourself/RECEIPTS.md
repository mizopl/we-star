# Verification Output — `iedb-mhci-bd2009-blind-auc`

> **Status:** `elder-plinius/V3R1T4S#763` is closed/rejected (see [`../README.md`](../README.md)).

## Offline Consistency & ROC-AUC Recomputation Check

Command:
```sh
sh verify-it-yourself/run_checks.sh
```

Runs `verify-it-yourself/verify.py` (`~0.45s` CPU, `rc = 0`), recomputing all 87 Blind dataset ROC-AUC scores (`26,861` measurements, `9,213` binders) directly from `object/blind_predictions.npz` against `object/bd2009_blind_metrics_summary.json`:
- `Split-Boundary Metadata`: `PASS (0 post-2009 training rows recorded)`
- `87-Dataset Blind Mean ROC-AUC`: Variant A `0.889379` (`+0.006057` vs `NetMHC`), Variant B `0.889556` (`+0.006234` vs `NetMHC`, `57/87` wins)
- `Small-Allele Slice` (`20` smallest training alleles): Variant A `0.850714`, Variant B `0.850861` vs `NetMHC` `0.830038`
- `Homology-Damped CV Optimism Gap & Leakage Curve`: stored summary parity confirmed, prints `PASS`.
