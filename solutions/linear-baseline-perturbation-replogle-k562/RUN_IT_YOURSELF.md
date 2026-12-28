# Run It Yourself (`RUN_IT_YOURSELF.md`)

## 1. Fast Standalone Verification of Saved Plain-Text Predictions (`~3s`)

From the package root, run:

```sh
sh verify-it-yourself/run_checks.sh
```

This executes `verify-it-yourself/verify.py` against `object/metrics_summary_replogle_k562.json` and the 16 plain-text TSVs in `object/`:
- Verifies that every held-out K562 perturbation across all 5 splits (`seed = 1..5`, `n = 677` in-readout perturbations; `n = 262` Panel A perturbations in `seeds = 1..2`) appears keyed by `perturbation` ID, each once per split, in `object/k562_seed{1..5}_{dual,lpm}_predictions.tsv` with its nearest training perturbation ID and functional distance (`nn_dist` and `nn_dist_go_only`).
- Recomputes all `677` per-perturbation $L_2$ errors and Pearson $R_{\Delta}$ correlations directly from the plain-text 1,000-gene predicted expression matrices against `object/k562_seed{1..5}_observed_top1000.tsv`.
- Recomputes all functional-distance quartile tables (`Q1_closest` .. `Q4_farthest`), Spearman rank correlations, and paired Wilcoxon tests from `object/k562_p2_per_perturbation_metrics.tsv`.

---

## 2. Optional Full Raw-Data Regeneration (`~4.2 min`)

If you wish to regenerate `object/metrics_summary_replogle_k562.json` and all 16 plain-text TSVs in `object/` from the upstream Harvard Dataverse archives and Source Data:

1. Download the upstream files listed below (URLs recorded in `object/metrics_summary_replogle_k562.json` and [`README.md`](./README.md)) into a local `./data` directory:
   - `./data/single_perturbation_prediction.xlsx`
   - `./data/suppl-pearson_delta_performance_single_pert.xlsx`
   - `./data/gears_pert_data/gene2go_all.pkl`
   - `./data/gears_pert_data/essential_all_data_pert_genes.pkl`
   - `./data/gears_pert_data/go_essential_all/go_essential_all.csv`
   - `./data/gears_pert_data/replogle_k562_essential/perturb_processed.h5ad`
2. Run the regeneration and export script:
   ```sh
   REPLOGLE_DATA_DIR=./data python3 how-we-built-it/certify_all_splits_and_controls.py
   ```
