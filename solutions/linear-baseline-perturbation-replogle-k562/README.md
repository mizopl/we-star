# Functional-Distance Stratification on Replogle K562 Perturbations

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

## Summary and Scope

On the `replogle_k562_essential` CRISPRi benchmark (Ahlmann-Eltze, Huber, and Anders, *Nature Methods* 22, 1657-1661, 2025; [`const-ae/linear_perturbation_prediction-Paper`](https://github.com/const-ae/linear_perturbation_prediction-Paper), commit `bfa6eeea2bd145a1af2ec0127a2e808cc38456a9`), the error reduction of a graph-resolvent model (`hollow_loo_dual_lens`) over the paper's self-trained linear baseline (`lpm_selftrained`, `K = 10` PCA, `lambda = 0.1`) is largest in close functional neighborhoods and narrows monotonically for out-of-distribution perturbations.

Across held-out K562 perturbations (`seeds 1..2`, `n = 262` Panel A; `seeds 1..5`, `n = 677` total), stratifying by nearest-training-perturbation distance gives an `L2` drop from **`-32.33%` (`-1.4049`) in `Q1`** down to **`-10.40%` (`-0.4043`) in `Q4`** (Spearman `r_s = +0.3451`, `p = 9.71e-9` hybrid; `r_s = +0.4208`, `p = 1.15e-12` pure static 2023 Gene Ontology `gene2go_all.pkl`, zero expression data).

**Scope and limitations:**
- **K562 only:** `replogle_rpe1_essential` is not evaluated.
- **No deep model retraining:** Only `mean`, `lpm_selftrained`, and the graph-resolvent model are re-run; `scGPT`, `GEARS`, `Geneformer`, `scFoundation`, `CPA`, and `scVI` are not retrained.
- **Data and pre-registration:** Expression data come from [Harvard Dataverse 7458695](https://dataverse.harvard.edu/api/access/datafile/7458695) and static May 2023 GO annotations from [Harvard Dataverse 6153417](https://dataverse.harvard.edu/api/access/datafile/6153417). Quartiles (`q = 0.25, 0.50, 0.75`) were pre-registered in [`how-we-built-it/PREREG.md`](./how-we-built-it/PREREG.md); strictly training-only leave-one-out cut points (`train-LOO`) produce the same gradient (`Q1: -29.72%`, `Q2: -20.00%`, `Q3: -11.97%`, `Q4: -11.12%`).

## Overall K562 Re-Run Summary

Plain-text top-1,000 gene predictions for all `677` held-out perturbations (`seeds 1..5`) and nearest-neighbor distances are in `object/`.

| Split Set | Method | Mean L2 | Median L2 | Mean R_delta | Median R_delta |
| :--- | :--- | ---: | ---: | ---: | ---: |
| Panel A (`seeds 1..2`, `n = 262`) | `mean` baseline | `4.1935` | `3.8211` | `0.4079` | `0.4214` |
| Panel A (`seeds 1..2`, `n = 262`) | `lpm_selftrained` (linear re-run) | `4.0970` | `3.8056` | `0.4355` | `0.4265` |
| Panel A (`seeds 1..2`, `n = 262`) | `lens1_only` / `lens2_only` | `4.0589` / `3.4629` | `3.6681` / `3.2403` | `0.4623` / `0.5830` | `0.4782` / `0.6050` |
| Panel A (`seeds 1..2`, `n = 262`) | **`hollow_loo_dual_lens`** | **`3.3203`** | **`3.0443`** | **`0.6206`** | **`0.6450`** |
| 5-Seed (`seeds 1..5`, `n = 677`) | `lpm_selftrained` / `mean` | `4.1680` / `4.2498` | `3.8714` / `3.8724` | `0.4371` / `0.4130` | `0.4350` / `0.4236` |
| 5-Seed (`seeds 1..5`, `n = 677`) | **`hollow_loo_dual_lens`** | **`3.3323`** | **`3.0859`** | **`0.6333`** | **`0.6663`** |

## Functional-Distance Quartile Stratification

Nearest-training-neighbor distance `d_NN(p) = 1 - max_{q in train} S(p, q)` shows monotonic narrowing from `Q1` to `Q4` under both hybrid (`nn_dist`) and pure static 2023 GO distance (`nn_dist_go_only`):

| Distance Metric (Split) | Quartile | n | Mean Dist | `lpm` L2 | `dual` L2 | Delta L2 (Rel. %) | Delta R_delta |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| Hybrid GO + CoExp (`n = 262`) | `Q1_closest` | 66 | `0.3550` | `4.3458` | `2.9409` | `-1.4049 (-32.33%)` | `+0.2245` |
| Hybrid GO + CoExp (`n = 262`) | `Q2_mid_close` | 65 | `0.5417` | `4.0928` | `3.3159` | `-0.7769 (-18.98%)` | `+0.2200` |
| Hybrid GO + CoExp (`n = 262`) | `Q3_mid_far` | 65 | `0.6147` | `4.0612` | `3.5444` | `-0.5169 (-12.73%)` | `+0.1724` |
| Hybrid GO + CoExp (`n = 262`) | `Q4_farthest` | 66 | `0.6921` | `3.8877` | `3.4834` | `-0.4043 (-10.40%)` | `+0.1238` |
| Static 2023 GO (`n = 262`) | `Q1_closest` | 66 | `0.2256` | `4.5775` | `3.3103` | `-1.2672 (-27.68%)` | `+0.2641` |
| Static 2023 GO (`n = 262`) | `Q2_mid_close` | 65 | `0.4683` | `4.1389` | `3.0977` | `-1.0412 (-25.16%)` | `+0.2293` |
| Static 2023 GO (`n = 262`) | `Q3_mid_far` | 65 | `0.6751` | `3.9656` | `3.4989` | `-0.4666 (-11.77%)` | `+0.1392` |
| Static 2023 GO (`n = 262`) | `Q4_farthest` | 66 | `0.8303` | `3.7048` | `3.3737` | `-0.3311 (-8.94%)` | `+0.1077` |

Across all 5 seeds (`n = 677`, static GO): `Q1` drops `-31.12%` (`Delta R_delta +0.280`) vs `Q4` `-9.32%` (`+0.109`), with Spearman `r_s(d_GO, Delta L2) = +0.4896` (`p = 4.17e-42`) and `r_s(d_GO, Delta R_delta) = -0.4325` (`p = 3.13e-32`).

## Reproduction

```sh
sh verify-it-yourself/run_checks.sh
```

Recomputes all 677 per-perturbation scores, quartile tables, and rank correlations from the plain-text TSVs in `object/` (`~3 s`).

## Credits

Ahlmann-Eltze, Huber, and Anders (*Nature Methods* 2025); Replogle et al. (*Cell* 2022); Roohani, Huang, and Leskovec (*Nature Biotechnology* 2024). Contributors: `@mizopl` (`we*`).
