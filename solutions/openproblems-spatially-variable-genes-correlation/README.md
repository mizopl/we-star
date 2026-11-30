# Open Problems Spatially Variable Genes (`AMS-SVG`)

<table>
  <tr>
    <td align="center" width="38%">
      <a href="./assets/we_star_constellation_dark.svg">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
          <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
          <img alt="Repository file constellation for this package" src="./assets/we_star_constellation_light.svg" width="200">
        </picture>
      </a>
    </td>
    <td align="center" width="62%">
      <a href="./assets/we_star_tree_teaser_dark.svg">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_tree_teaser_dark.svg">
          <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_tree_teaser_light.svg">
          <img alt="Reasoning-tree branch excerpt for this package" src="./assets/we_star_tree_teaser_light.svg" width="380">
        </picture>
      </a>
    </td>
  </tr>
</table>

## Scope and Limitations

- **Simulation scope:** All 50 datasets in `openproblems-bio/task_spatially_variable_genes` (Li et al., *bioRxiv* 2023.12.02.569717) are synthetic benchmarks from `scDesign3` (rank-50 spatial GP marginals mixed with spot-permuted means across 21 levels `alpha in {0.00..1.00}`, Negative Binomial copula). High Kendall's tau on `scDesign3` does not establish biological specificity, deconvolution separation, or wet-lab performance on primary tissue.
- **Provenance and status:** Because `s3://openproblems-data` returned `403 AllAccessDisabled` on 2026-11-05 (`openproblems-bio/task_predict_modality#85`), evaluation uses Pinello Lab's [Zenodo Record 18193366](https://zenodo.org/records/18193366) (`simulation_data.zip`, `2026-01-09`, `MoranI` parity `0.196000` on `42_melanoma`), alongside [`openproblems-bio/results` v1.0.0](https://github.com/openproblems-bio/results/blob/main/spatially_variable_genes/v1.0.0/results.json) (independent RNG run). Upstream PR [`openproblems-bio/task_spatially_variable_genes#7`](https://github.com/openproblems-bio/task_spatially_variable_genes/pull/7) is open.
- **Dev/holdout split and dropout trade-off:** [`code/method.py`](./code/method.py) (`AMS-SVG`) was built on 4 Dev datasets (`42_melanoma`, `44_stereo_seq`, `34_MERFISH`, `01_Visium`) and evaluated once on 46 holdout datasets (tie-free biweight kNN requires duplicate coordinate multiplicity `m(x) <= k_eff + 1`; max observed `2`). Against cross-RNG `Seqera v1.0.0`, `nnsvg` leads on 1/50 datasets (`01_10x_Visium_mouse_brain`: `0.9695` vs `0.9775`, delta `-0.0080`; on matched Zenodo, `AMS-SVG` is `0.9695` vs `GPcounts 0.9647`, `nnSVG 0.9533`). Companion [`code/ams_svg_eb_v2.py`](./code/ams_svg_eb_v2.py) adds geodesic scale weighting and an Empirical-Bayes capture gate that wins all 5 dropout regimes (`+0.0004..+0.0025` over `v1`), but drops `-0.0198` on `11_10x_Visium_Human_Cerebellum` (1-spot layer), so `code/method.py` remains the default.

## Method Summary

[`code/method.py`](./code/method.py) (`score_svg(counts, coords)`) avoids `1 / L_s` library-size contamination on compartmented tissues via two fixed variance-stabilizing transforms (`log1p(y)` and Freeman-Tukey `sqrt(y) + sqrt(y+1) - 1`) across three density-adapted biweight kNN graphs and three rotation/scale-invariant low-rank Mercer operators, standardized with Cliff and Ord (1981) permutation moments. Mean CPU runtime across 50 datasets is `2.08 s` (`max 7.91 s`, `0` GPU).

## Aggregate Results (50 Datasets, Zenodo 18193366)

Full per-dataset scores, ablations, and Depth-Paradox dropout benchmarks are in [`results/`](./results/).

| Method | Done | 50-Dataset Mean tau | Within 0.02 of #1 | Key Limitation / Note |
| :--- | ---: | ---: | ---: | :--- |
| **`AMS-SVG` (`code/method.py`, default)** | **`50/50`** | **`0.9460`** *(holdout `0.9534`)* | **`50/50`** | `50/50` Zenodo wins; unnormalized under capture dropout |
| `AMS-SVG-EB v2` (`code/ams_svg_eb_v2.py`) | `50/50` | `0.9460` *(holdout `0.9531`)* | `50/50` | Wins all 5 dropout regimes; `-0.0198` on `11_Cerebellum` |
| *14-Method Per-Dataset Oracle* | *`50/50`* | *`0.9106`* | *`50/50`* | *Post-hoc max across all 14 baselines* |
| `SPARK-X` | `50/50` | `0.8848` | `27/50` | Heavy tails and float64 `1e-300` underflow |
| `SpatialDE2` / `nnSVG` / `MoranI` / `Spanve` | `49..50` | `0.8119` / `0.8001` / `0.7795` / `0.7734` | `8..13/50` | `1 / L_s` contamination and cavity bridging |
| Other 9 baselines (`SpatialDE`..`BOOST-GP`) | `31..50` | `0.0080..0.7101` | `0..5/50` | See `results/benchmark_50_datasets.json` |

## 9-Technology Panel (Full 12-Dataset Panel in `results/`)

| Dataset (Tech, Split) | `AMS-SVG` | `AMS-EB v2` | Zenodo #1 | Seqera #1 | CPU |
| :--- | ---: | ---: | :--- | :--- | ---: |
| `42_slide_tag_melanoma` (`slide-tags`, dev) | `0.7979` | `0.7996` | `SPARK-X 0.7042` | `spark_x 0.6982` | `2.47s` |
| `44_stereo_seq_E7` (`Stereo-seq`, dev) | `0.8076` | `0.8105` | `SPARK-X 0.7704` | `spark_x 0.7749` | `0.15s` |
| `34_MERFISH_cortex` (`MERFISH`, dev) | `0.8693` | `0.8743` | `SPARK-X 0.8060` | `spark_x 0.8001` | `1.79s` |
| `26_DBiT_seq_E10` (`DBiT-seq`, holdout) | `0.8316` | `0.8303` | `GPcounts 0.8294` | `gpcounts 0.8105` | `0.32s` |
| `21_slide_seqv2_MOB` (`Slide-seqV2`, holdout) | `0.9857` | `0.9838` | `SPARK-X 0.9242` | `nnsvg 0.9390` | `5.34s` |
| `49_STARmap_2D` (`STARmap`, holdout) | `0.9878` | `0.9878` | `SPARK-X 0.9413` | `spark_x 0.9290` | `0.46s` |
| `32_Xenium_Colon` (`10x Xenium`, holdout) | `0.9992` | `0.9992` | `Spanve 0.9952` | `spanve 0.9941` | `2.98s` |
| `39_seqFISH_Org` (`seqFISH`, holdout) | `0.9970` | `0.9973` | `nnSVG 0.9924` | `nnsvg 0.9920` | `4.14s` |
| `04_Visium_Heart` (`10x Visium`, holdout) | `0.9008` | `0.9034` | `SpatialDE2 0.8499` | `spark_x 0.7774` | `2.09s` |
| `01_Visium_brain` (`10x Visium`, dev) | `0.9695` | `0.9699` | `GPcounts 0.9647` | `nnsvg 0.9775` | `0.77s` |

Ablations (`code/ablation_p3.py`) isolate `1 / L_s` bias (`-0.1549`), cavity bridging + heavy tails (`+0.1089`, `+0.0142`), and float64 `1e-300` underflow (`+0.3450` on `alpha >= 0.5`).

## Reproduction

```sh
python3 verify.py
```

Checks the 12-dataset panel and saved JSON results in `~25 s` on CPU.

## Credits

Li et al. (*bioRxiv* 2023.12.02.569717; [Zenodo 18193366](https://zenodo.org/records/18193366)); Moran (1950); Freeman and Tukey (1950); Cliff and Ord (1981); Zelnik-Manor and Perona (2004). `@mizopl` (`we*`).
