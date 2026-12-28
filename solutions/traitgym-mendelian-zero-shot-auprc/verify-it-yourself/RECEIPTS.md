# Verification Output — `traitgym-mendelian-zero-shot-auprc`

> **Status (`2026-11-03`):** All zero-shot leaderboard claims (`V3R1T4S#769`) are **permanently withdrawn** (`verdict: "ZERO_SHOT_WITHDRAWN_AUDIT_ONLY"`). See [`../README.md`](../README.md).

## Offline Consistency Check

Command:
```sh
sh verify-it-yourself/run_checks.sh
```

Runs `verify-it-yourself/verify.py` (`rc = 0`, `< 1s`, Python 3 standard library only), confirming:
- `object/metrics_summary.json` records `verdict == "ZERO_SHOT_WITHDRAWN_AUDIT_ONLY"`.
- Archived prediction CSVs (`object/predictions_mendelian_339522.csv`, `object/predictions_complex_114006.csv`) are internally consistent with the archived audit trail (zero leaderboard wins asserted).
- The two retained methodological audit findings (`Freq100bp` MAF-matching shortcut and `66.76:1` `CADD+Borzoi` isotropic L2 weight-norm dilution + block-scaling fix) match `object/metrics_summary.json`.
