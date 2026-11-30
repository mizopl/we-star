# FLAb Antibody Developability Zero-Shot: Sequence-Only Regional Biophysical Z-Score Baseline

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

## Scope, Status, and Limitations

- **Status:** Upstream PR [`Graylab/FLAb#15`](https://github.com/Graylab/FLAb/pull/15) is open; [`elder-plinius/V3R1T4S#767`](https://github.com/elder-plinius/V3R1T4S/pull/767) is closed/withdrawn.
- **No overall benchmark win claimed:** Evaluated on `Graylab/FLAb` (commit `e05e3f0135783ffb7de412df6a1467e7a0031911`, Chungyoun and Gray, *bioRxiv* 2025, `doi:10.64898/2025.12.27.696706`), this sequence-only baseline is **not** a general antibody fitness predictor. It fails on binding (`-0.0060` vs `-K_d` on `score/binding` against `iglm +0.1742`; `-0.0987` across all 80 `data/binding` CSVs) and trails released models on aggregation (`-0.0704`), expression (`-0.1954`), and immunogenicity (`-0.3474`).
- **Selection-history caveat:** The frozen 8-feature formula (`clss_reg8_allbp_imgt_z` in `object/predictions_*.csv` and `how-we-built-it/verify_full_benchmark.py`) was frozen on 2026-10-26 after inspecting `Wittrup2017_CST_Tm` in `score/tm`, and an earlier equal-weight variant had been scored on `score/polyreactivity`. Category-level wins on thermostability and polyreactivity are not claimed.
- **Specific empirical findings:** Directional sign consistency reaches `14/15 (93.3%)` on `score/tm`, `16/20 (80.0%)` on standard Fv `data/thermostability` (`20/25 = 80.0%` on their union), and `6/6 (100.0%)` on `score/polyreactivity`, and correlation persists inside exact `(L_H, L_L, V_germline, L_germline)` matched strata (`+0.4308` on `score/tm`; `+0.5262` on `score/polyreactivity`).

## Method Summary

With zero assay-label fitting and zero neural weights, the baseline splits each Fv into IMGT framework (`FWR1-4`) and loop (`CDR1-3`) regions, computes 7 Biopython `ProtParam` descriptors (`flexibility`, `-gravy`, `-instability_index` on `FWR1-4`; `-aromaticity`, `-isoelectric_point`, `-charge_at_7_4` on `CDR1-3`; whole-sequence `molecular_weight`) plus human IMGT germline identity, z-scores each feature, and averages them equally (`1/8` each). All other variants in `verify_full_benchmark.py` are exploratory ablations.

## Performance Across FLAb Categories

Row-indexed predictions (`109,236` rows across `172` dataset evaluations, zero copied third-party sequences) live in `object/predictions_tm_polyreactivity.csv` and `object/predictions_binding_part1..8.csv`.

| Category (Subset) | N | Variants | Best Released (`score/`) | Z-Score Mean rho | Positive | Notes |
| :--- | ---: | ---: | :--- | ---: | ---: | :--- |
| Thermostability (`score/tm`) | 15 | 2,167 | `progen/xlarge` / `iglm` (`+0.2169`) | `+0.4636` | `14/15 (93.3%)` | Inspected before freeze |
| Thermostability (`data/` Fv / union) | 20 / 25 | 956 / 2,424 | n/a | `+0.3270` / `+0.2834` | `80.0%` / `80.0%` | `11` unseen CSVs: `+0.1190` |
| Polyreactivity (`score/` / `data/`) | 6 / 25 | 561 / 2,265 | `progen/xlarge` / `esmif` (`+0.1936`) | `+0.4467` / `+0.1407` | `6/6` / `17/25` | `20` unseen CSVs: `+0.0844` |
| Binding (`score/` `-K_d` / `data/` 80) | 16 / 80 | 6,959 / 97,778 | `iglm (+ppl)` (`+0.1742`) | `-0.0060` / `-0.0987` | `6/16` / `36/80` | Fails across all subsets |
| Pharmacokinetics (`data/`) | 9 | 785 | n/a | `+0.2287` | `6/9 (66.7%)` | No `score/` baselines |
| Aggregation (`score/aggregation`) | 6 | 749 | `esmif (-ppl)` (`+0.2847`) | `+0.2143` | `5/6 (83.3%)` | `-0.0704` below `esmif` |
| Expression (`score/expression`) | 7 | 6,162 | `progen/small (-ppl)` (`+0.1509`) | `-0.0445` | `3/7 (42.9%)` | `-0.1954` below `progen/small` |
| Immunogenicity (`score/`) | 1 | 217 | `progen/oas (-ppl)` (`+0.5200`) | `+0.1726` | `1/1 (100.0%)` | `-0.3474` below `progen/oas` |

## Germline and Length Confound Control

Matched across `78` exact `(L_H, L_L, V_germline, L_germline)` strata (`11` `score/tm` datasets) and `61` strata (`4` `score/polyreactivity` datasets):

| Category | Method | Raw rho | Partial (L) | Partial (G) | Partial (L,G) | Matched-Stratum rho |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| `score/tm` (`N=15`) | **Regional Z-Score Baseline** | **`+0.4636`** | **`+0.3910`** | **`+0.4158`** | **`+0.3694`** | **`+0.4308`** |
| `score/tm` (`N=15`) | `progen/xlarge (-ppl)` | `+0.1763` | `+0.1930` | `+0.0445` | `+0.0369` | `+0.2193` |
| `score/tm` (`N=15`) | `antiberty (-ppl)` | `+0.1306` | `+0.0878` | `+0.0145` | `-0.0155` | `+0.0725` |
| `score/polyreactivity` (`N=6`) | **Regional Z-Score Baseline** | **`+0.4467`** | **`+0.4716`** | **`+0.4494`** | **`+0.4706`** | **`+0.5262`** |
| `score/polyreactivity` (`N=6`) | `esmif (-ppl)` | `+0.1936` | `+0.2586` | `+0.2427` | `+0.2512` | `+0.2463` |
| `score/polyreactivity` (`N=6`) | `progen/xlarge (-ppl)` | `-0.1936` | `-0.1469` | `-0.2462` | `-0.2233` | `-0.1194` |

## Reproduction

```sh
sh verify-it-yourself/run_checks.sh                # ~1.5 s offline check of saved predictions
python3 how-we-built-it/verify_full_benchmark.py   # ~46 s full recomputation from Graylab/FLAb
```

## Credits

Chungyoun and Gray (*bioRxiv* 2025, `doi:10.64898/2025.12.27.696706`; [Graylab/FLAb](https://github.com/Graylab/FLAb)); Cock et al. (2009); Kyte and Doolittle (1982); Guruprasad et al. (1990); Vihinen et al. (1994); Bjellqvist et al. (1993); Lefranc et al. (2003). Contributors: `@mizopl` (`we*`).
