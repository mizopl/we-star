# Rare-Disease Unannotated Causal Gene Prioritization (`MARG-P2`)

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Repository file constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

## Summary, Status, and Limitations

- **Status:** [`elder-plinius/V3R1T4S#1125`](https://github.com/elder-plinius/V3R1T4S/pull/1125) is **closed/withdrawn**.
- **Main finding and limits:** When a rare-disease causal gene has zero Human Phenotype Ontology (`HPO`) annotations in a pinned release, direct annotation tools such as `LIRICAL` leave it near rank `12,000` of `19,296` protein-coding genes. Phenotype-only cross-species and network transfer (`MARG-P2`) lifts unannotated genes above `LIRICAL`'s zero-annotation floor (`MRR = 0.0011` vs `0.00008` on `P2-Raw`; `0.0088` vs `0.00009` on `P2-Holdout`). However, **absolute clinical precision remains very low** (`0/127` Top-1 and `2/127` Top-50 on `P2-Raw`; `5/988` Top-1 and `9/988` Top-10 on `P2-Holdout`), and **single-route cross-species transfer (`f1`: Monarch + uPheno) outperformed the multi-route `MARG-P2` blend** on both cohorts (`MRR = 0.0042` vs `0.0011` on `P2-Raw`; `0.0110` vs `0.0088` on `P2-Holdout`).
- **Narrow scope:** Evaluated strictly on unannotated genes in `monarch-initiative/phenopacket-store` `0.1.27` (`2026-06-09`) against pre-corpus `HPOA v2026-06-06` and `19,296` HGNC protein-coding genes (`2026-05-01`), without exome VCF filtering. Full-corpus performance, sparse-term cohorts, and broader temporal audits are not claimed.
- **Cohort skew and evaluation passes:** `P2-Raw` has only `127` cases across `10` genes (`68.5%` in `U2AF2`, `MAPK8IP3`, `EZH1`), so permuting labels within `P2-Raw` overlaps `MARG-P2` in case `MRR` (`0.00037` vs `0.00109`, while macro-gene `MRR` separates `0.00020` vs `0.00433`). Two blind passes were run (before and after removing post-cutoff `mim2gene_medgen` and `en_product6.xml` with zero hyperparameter changes; both are logged in `results/`).

## Method Summary

[`code/marg_p2_ranker.py`](./code/marg_p2_ranker.py) (`MARGP2Ranker.rank_all_19296_genes`) scores all `19,296` protein-coding genes symmetrically using pre-corpus vertebrate knockout phenotypes (`Monarch KG 2026-05-09` + `uPheno v2025-10-12`, route `f1`), zero-diagonal L2-row-whitened `STRING v12.0` (`2023`, `textmining = 0`, route `f2`), and zero-diagonal `Gene Ontology 2026-05-19` + `HGNC` (`2026-05-01`) module and paralogue transfer (routes `f3`, `f4`, complex bridge, and log-concordance).

## Evaluation Summary (`19,296` Protein-Coding Genes)

Full per-gene `P2-Raw` tables, individual route ablations (`f2`, `f3`, `f4`), and top-100 predictions are in [`results/`](./results/).

| Cohort and Method | Cases (Genes) | Case MRR (95% CI) | Macro-Gene MRR | Top-1 | Top-10 | Top-50 | Median Rank |
| :--- | ---: | :--- | ---: | ---: | ---: | ---: | ---: |
| Uniform `19,296`-Gene Null | `19,296` | `0.000541` (exact) | `0.000541` | `0.0001` | `0.0005` | `0.0026` | `9648.5` |
| `P2-Raw`: `LIRICAL 2.4.1` (untouched HPOA) | `127 (10)` | `0.000083` (`[0.00008, 0.00008]`) | `0.000083` | `0` | `0` | `0` | `12109.0` |
| `P2-Raw`: Shuffled-Gene Control | `127 (10)` | `0.000366` (`[0.00017, 0.00071]`) | `0.000196` | `0` | `0` | `0` | `11021.0` |
| `P2-Raw`: Single-Route `f1` (Monarch + uPheno) | `127 (10)` | `0.004187` (`[0.00103, 0.00844]`) | `0.025575` | `0` | `4` | `4` | `13182.0` |
| **`P2-Raw`: Frozen `MARG-P2` Blend** | **`127 (10)`** | **`0.001089` (`[0.00047, 0.00190]`)** | **`0.004329`** | **`0`** | **`0`** | **`2`** | **`8957.0`** |
| `P2-Holdout`: `LIRICAL 2.4.1` (cleaned HPOA) | `988 (112)` | `0.000089` (`[0.00009, 0.00009]`) | `0.000086` | `0` | `0` | `0` | `11972.5` |
| `P2-Holdout`: Shuffled-Gene Control | `988 (112)` | `0.000991` (`[0.00044, 0.00175]`) | `0.001311` | `0` | `3` | `4` | `10352.5` |
| `P2-Holdout`: Single-Route `f1` (Monarch + uPheno) | `988 (112)` | `0.010989` (`[0.00674, 0.01583]`) | `0.010144` | `5` | `23` | `52` | `8043.0` |
| `P2-Holdout`: Equal-Weight `6/6` Baseline | `988 (112)` | `0.008274` (`[0.00421, 0.01314]`) | `0.011500` | `5` | `9` | `47` | `3818.5` |
| **`P2-Holdout`: Frozen `MARG-P2` Blend** | **`988 (112)`** | **`0.008803` (`[0.00471, 0.01374]`)** | **`0.012040`** | **`5`** | **`9`** | **`49`** | **`4052.5`** |
| `Pos-40` Annotated: `LIRICAL` / `MARG-P2` (0 self) | `40 (40)` | `0.1320` / `0.0501` | `0.1320` / `0.0501` | `3` / `1` | `10` / `4` | `15` / `6` | `231.5` / `621.5` |

## Reproduction

```sh
python3 -B ./verify.py
```

## Credits

- **Corpus and ontologies:** Monarch `phenopacket-store` `0.1.27` (Danis et al., 2025), HPO `v2026-06-06` (Gargano et al., 2024), Monarch KG (`2026-05-09`), `uPheno v2025-10-12` (Matentzoglu et al., 2025).
- **Tools and networks:** `LIRICAL v2.4.1` (Robinson et al., 2020), `STRING v12.0` (Szklarczyk et al., 2023), GO (`2026-05-19`), `HGNC` (`2026-05-01`). Contributors: `@mizopl` (`we*`).
