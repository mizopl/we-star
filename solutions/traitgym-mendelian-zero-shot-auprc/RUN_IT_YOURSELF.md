# Run It Yourself — `traitgym-mendelian-zero-shot-auprc` (`V3R1T4S #769` Zero-Shot Withdrawn)

> **Status (`2026-11-03`):** All zero-shot leaderboard claims (`ZS_7_cadd_free`, `AF_*`) were permanently withdrawn (`elder-plinius/V3R1T4S#769` closed). Only the two supervised methodological audit findings (`Freq100bp` MAF-matching shortcut and `CADD+Borzoi` isotropic L2 weight-norm dilution) remain valid (see [`README.md`](./README.md)).

## 1. Offline Summary & CSV Consistency Check (`< 1s`, Python 3 Standard Library)

```sh
sh verify-it-yourself/run_checks.sh
```

Runs `verify-it-yourself/verify.py` (standard library only: `csv`, `json`, `math`, `sys`, `collections`, `pathlib`), confirming `verdict == "ZERO_SHOT_WITHDRAWN_AUDIT_ONLY"` in `object/metrics_summary.json`, checking internal consistency of archived CSVs, and checking the two retained methodological audit findings (`Freq100bp` drop `0.8777 -> 0.7403`; block-scaled `CADD+Borzoi` `0.7261 -> 0.8857`).

## 2. Full End-to-End Recomputation from Public `songlab/TraitGym` Parquets

```sh
python3 how-we-built-it/verify_full_benchmark.py
```
