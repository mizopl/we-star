# Run It Yourself (`RUN_IT_YOURSELF.md`)

## 1. Quick Offline Consistency Check (`~1.5 seconds`)

From the root of this package, run:
```bash
sh verify-it-yourself/run_checks.sh
```
This requires only the Python 3.8+ standard library (`csv`, `json`, `math`, `os`, `sys`). It loads `object/metrics_summary.json`, `object/predictions_tm_polyreactivity.csv`, and `object/predictions_binding_part1..8.csv`, confirms that all `109,236` prediction rows across `172` dataset evaluations (`76` in `predictions_tm_polyreactivity.csv` + `96` in `predictions_binding_part1..8.csv`) embed zero third-party sequence data, checks row counts and column sums, verifies unweighted and sample-size-weighted means across all 6 `score/` categories and `data/` universes for the frozen sequence-only regional z-score baseline (`CLSS_Reg8_AllBP_IMGT_Z`), checks the stored confound-control and permutation-null summaries, and prints `PASS`.

## 2. Full Re-Computation from the `Graylab/FLAb` Benchmark Repository (`~46.0 seconds`)

To re-run the entire zero-shot scoring pipeline across all `54,131` unique antibody Fv/VHH pairs (`190` upstream FLAb CSV files), all thermostability, polyreactivity, binding, aggregation, expression, immunogenicity, and pharmacokinetics universes, all partial and matched-stratum germline/length confound controls, and the `B = 1,000` permutation null battery from scratch:

1. Clone `https://github.com/Graylab/FLAb` at commit `e05e3f0135783ffb7de412df6a1467e7a0031911` into `data/FLAb`:
   ```bash
   git clone https://github.com/Graylab/FLAb data/FLAb
   git -C data/FLAb checkout e05e3f0135783ffb7de412df6a1467e7a0031911
   ```
2. Run the full recomputation script (`requires numpy, scipy, pandas`):
   ```bash
   python3 how-we-built-it/verify_full_benchmark.py
   ```
   This finishes in `~46.0 seconds` on a single CPU core with zero GPU usage.
