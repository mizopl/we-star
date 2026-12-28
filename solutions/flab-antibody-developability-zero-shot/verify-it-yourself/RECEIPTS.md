# Verification Output — `flab-antibody-developability-zero-shot`

Command:
```sh
sh verify-it-yourself/run_checks.sh
```

Executes `verify-it-yourself/verify.py` (`~1.5s`, Python 3 standard library only), checking `object/metrics_summary.json`, `object/predictions_tm_polyreactivity.csv`, and `object/predictions_binding_part1..8.csv` (`109,236` prediction rows across `172` evaluations, zero embedded sequences), and printing `PASS`.
