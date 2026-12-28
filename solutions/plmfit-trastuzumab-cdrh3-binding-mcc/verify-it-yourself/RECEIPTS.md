# Verification Output — `plmfit-trastuzumab-cdrh3-binding-mcc`

> **Status:** `elder-plinius/V3R1T4S#1019` was withdrawn on `2026-11-30` (see [`../README.md`](../README.md)).

## Offline Consistency Check

Command:
```sh
sh verify-it-yourself/run_checks.sh
```

Expected output (`rc = 0`, `< 1s` on CPU):
```text
========================================================================
Consistency Check — plmfit-trastuzumab-cdrh3-binding-mcc (PR #1019 withdrawn)
========================================================================
[OK] Track B (CV-Learned Inductive Model, N=36,386 x 3 seeds): MCC = 0.421004 +- 0.001735 (95% CI [0.412067, 0.430182] > 0.3898), AUROC = 0.789510, AP = 0.624177, 2-body gain = +0.010601 MCC, Inductive-to-Oracle gap = 0.001752.
[OK] Track A (Parameter-Free Canonical Law, N=36,386 x 3 seeds): MCC = 0.408391 +- 0.000411 (95% CI [0.398892, 0.417982] > 0.3898), AUROC = 0.785602, AP = 0.622932, 2-body gain = +0.006512 MCC, Inductive-to-Oracle gap = 0.001402.
[NOTE] External herH3_data_full.csv not mounted (set HERH3_DATA_PATH for raw ground-truth MCC recomputation); offline prediction-matrix consistency check passed.
PASS
```

## Archived Files Checked

- `object/metrics_summary.json`
- `object/seed_{42,43,44}_{trackA_canonical,trackB_cv_learned}_part{1,2}.csv` (`12` files, `218,316` total prediction rows)
