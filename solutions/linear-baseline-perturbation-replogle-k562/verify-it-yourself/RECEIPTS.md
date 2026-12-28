# Verification Output — `linear-baseline-perturbation-replogle-k562`

Command:
```sh
sh verify-it-yourself/run_checks.sh
```

Executes `verify-it-yourself/verify.py` against `object/metrics_summary_replogle_k562.json` and the 16 plain-text prediction/observation TSVs in `object/`, recomputing all `677` per-perturbation $L_2$ and $R_{\Delta}$ metrics, functional-distance quartile tables (`Q1`..`Q4`), Spearman rank correlations, and paired Wilcoxon tests (`~3s`, exits `0`).
