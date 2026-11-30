# TDC DTI Domain-Generalization (`BindingDB_Patent`): CPU-Only Kernel Baseline

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Repository file constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

## Summary and Scope

On the Therapeutics Data Commons (`TDC`) `BindingDB_Patent` temporal split (`2013-2018` `train_val`, `183,430` rows -> `2019-2021` `test`, `49,028` rows across seeds `1..5`), a CPU-only baseline (`Track A`) with zero protein language models, zero GPUs, and zero external data achieves **`0.579 +/- 0.003` Pearson `r`** (exact 5-seed mean `0.57942 +/- 0.00299`; official `group.evaluate_many` rounded display `0.580 +/- 0.003`). It beats leaderboard `#2` `OrangeBalls-ProtBertMorgan` (`0.538 +/- 0.008`, `+0.0414`) and our reproduced 5-seed `ERM` (`0.513 +/- 0.003`, `+0.0663`), while remaining below `#1` `Otter-Knowledge-Ensemble` (`0.588 +/- 0.002`).

**Scope and limitations:**
- **Pre-test freeze (`Track A`):** All architecture and kernel hyperparameters were fixed on two inner temporal splits inside `train_val` (`2013-2016 -> 2017-2018`, `n = 58,283`, `r = 0.6239`; `2013-2017 -> 2018`, `n = 24,499`, `r = 0.6061`) before the first test run (`how-we-built-it/step08_run_5seeds_and_verify.py`).
- **Phase-2 PLM runs are exploratory:** Five post-`step08` runs (`step11`..`step16`) added frozen `esm2_t12_35M_UR50D` features (`Track F1`, `0.600 +/- 0.003`). Because they were developed after inspecting `Track A` test scores, `Track F1` is reported as an exploratory ablation only, not a blind leaderboard win.
- **Unseen-target correlation remains weak:** `Track A` scores `0.5972` on seen targets, `0.5016` on unseen ligands (`ERM 0.4844`), and `0.2058` on completely unseen protein targets (`ERM 0.1220`). Per-year test `r` (`2019 / 2020 / 2021`): `0.5563 / 0.7468 / 0.8621` vs `ERM 0.4972 / 0.6416 / 0.0761`.

## Method Summary

`Track A` (`step07_test_full_modular_stack_splits.py`, `step08_run_5seeds_and_verify.py`) combines four CPU components trained strictly on `train_val`: smoothed target and ligand main effects, per-target multi-view Tanimoto kernel ridge regression over molecular fingerprints, protein-sequence homology transfer across related targets, and a homology-gated stacker that interpolates smoothly from same-target kernel regression to cross-target transfer when target data are scarce.

## 5-Seed Test Results (`N = 49,028`, Patents `2019-2021`)

Row-aligned test predictions (`object/seed_{1..5}_{track}_part{1,2}.csv`) match `group.get('BindingDB_Patent')['test']` one-to-one.

| Model / Entry | Role | PLM / External Data | Official `PCC` | Exact 5-Seed Mean +/- SD | Seeds 1..5 Pearson `r` |
| :--- | :--- | :--- | ---: | ---: | :--- |
| **`Track A` (`trackA_strict_train`)** | **Primary CPU Baseline** | **No (`0` PLM, `0` GPU)** | **`0.580 +/- 0.003`** | **`0.57942 +/- 0.00299`** | `0.5786, 0.5806, 0.5809, 0.5829, 0.5741` |
| `Track B` (`trackB_trainval_refit`) | Exploratory CPU refit | No (`0` PLM, `0` GPU) | `0.571 +/- 0.003` | `0.57106 +/- 0.00260` | `0.5719, 0.5725, 0.5680, 0.5748, 0.5682` |
| Reproduced `ERM` (`erm_baseline`) | Reproduced baseline | No | `0.513 +/- 0.003` | `0.51310 +/- 0.00271` | `0.5118, 0.5147, 0.5122, 0.5174, 0.5094` |
| `Track F1` (`trackF1_bayes_mmse72`) | Exploratory Phase-2 | Frozen `esm2_t12_35M` | `0.600 +/- 0.003` | `0.59996 +/- 0.00266` | `0.5997, 0.6014, 0.6034, 0.5999, 0.5953` |
| Leaderboard #1: `Otter-Knowledge-Ensemble` | External ref (IBM) | KG + PLM | `0.588 +/- 0.002` | `0.588 +/- 0.002` | n/a |
| Leaderboard #2: `OrangeBalls-ProtBertMorgan` | External ref (MIT) | ProtBert + Morgan | `0.538 +/- 0.008` | `0.538 +/- 0.008` | n/a |
| Leaderboard #3 / #5: `MMD` / `ERM` | External ref | No | `0.433` / `0.427` | `0.433` / `0.427` | n/a |

## Reproduction

```sh
sh verify-it-yourself/run_checks.sh
```

Official dataset: [Harvard Dataverse 4798216](https://dataverse.harvard.edu/api/access/datafile/4798216) (`tdc.benchmark_group.dti_dg_group`, `BindingDB_Patent`; [leaderboard](https://tdcommons.ai/benchmark/dti_dg_group/bindingdb_patent/)).

## Credits

- **Benchmark:** Therapeutics Data Commons (`BindingDB_Patent`, Huang et al., *NeurIPS Datasets and Benchmarks* 2021). Contributors: `@mizopl` (`we*`).
