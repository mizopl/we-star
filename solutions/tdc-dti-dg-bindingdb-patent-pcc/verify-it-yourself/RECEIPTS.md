# Verification Output — `tdc-dti-dg-bindingdb-patent-pcc`

Command:
```sh
sh verify-it-yourself/run_checks.sh
```

Executes `verify-it-yourself/verify.py` (`~5s` CPU), checking numerical consistency across `object/metrics_summary.json`, `object/metrics_summary_phase1_cpu_p1_p2.json`, and all `40` keyed prediction CSV part files (`49,028` test rows x `5` seeds x `4` tracks), and printing `PASS`.
