# IEDB MHC-I `BD2009 -> Blind` Peptide Binding Benchmark Analysis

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

- **Status:** [`elder-plinius/V3R1T4S#763`](https://github.com/elder-plinius/V3R1T4S/pull/763) is **closed/rejected**.
- **Legacy benchmark scope:** Evaluates in-vitro peptide-MHC class I binding (`IC50 < 500 nM`) strictly on the historical `BD2009 -> Blind` split from Kim et al. (*BMC Bioinformatics* 2014; `137,654` `BD2009` training rows, `26,861` blind test rows with `9,213` binders across `87` allele-length datasets, `0` post-2009 rows, `0` pretrained protein language models). Comparisons are against 2008-era tools (`NetMHC`, `NetMHCpan`, `SMM-PMBEC`), **not** modern mass-spectrometry eluted-ligand predictors (`NetMHCpan-4.1`, `MHCflurry 2.0`), with no claim on clinical neoantigen immunogenicity or antigen processing.
- **Modest overall margin:** Across the 87 blind datasets, our CPU models reach mean ROC-AUC `0.889379` (pure sequence Variant A, `+0.0061` over `NetMHC` `0.883322` and `+0.0063` over `NetMHCpan` `0.883048`) and `0.889556` (sequence + `BD2009` item-response bias Variant B, `+0.0062` over `NetMHC`, `57/87` dataset wins, sign-test `p = 0.0050`). Both are below a `+0.010` full-benchmark bar.
- **Specific findings:** (1) `+0.0207` / `+0.0208` ROC-AUC over `NetMHC` on the 20 smallest training alleles (`size_cv` `57..326`); (2) homology-damped 5-fold CV shrinking the `cv_rnd - blind` optimism gap from `NetMHCpan`'s `0.0346` (`0.0317` paper) to `0.0179` (`0.0180` Variant A); and (3) a 6-point temporal leakage curve across `42,038` unique post-2009 `(mhckey, sequence)` rows in `(BD2013 U Blind) \ BD2009`.

## Method Summary

All models run single-threaded on CPU (`~0.45 s` verification; `~58-86 s` training), combining pocket-factorized censored majorization-minimization (`how-we-built-it/test_modular_pan.py`), a supertype-pooled Nystrom groove kernel, Sidney-2008 `HLA` supertypes, exon-2/exon-3 split, and scarcity-gated empirical-Bayes ensembling (`how-we-built-it/test_lens2_blind.py`). Cross-validation (`verify_p2_optimism_gap.py`) applies inverse homology-cluster density weighting (`w_i = d_i^-1.15`) and a capped supertype kernel (`G <= 0.65`) on `bdata.2009.mhci.public.1.cv_rnd.txt` (`131,558` rows). The leakage audit (`run_cv_and_p3_audit.py`) injects post-2009 rows at fractions `f in {0.00, 0.10, 0.25, 0.50, 0.75, 1.00}`.

## Benchmark Results (`87` Blind Datasets, `26,861` Measurements)

| Metric | `NetMHC` | `NetMHCpan` | `SMM-PMBEC` | Variant A (Pure Seq) | Variant B (Seq + IRT) |
| :--- | ---: | ---: | ---: | ---: | ---: |
| 87-Dataset Mean Blind ROC-AUC | `0.883322` | `0.883048` | `0.847389` | **`0.889379`** (`+0.0061`) | **`0.889556`** (`+0.0062`) |
| Wins vs `NetMHC` / `NetMHCpan` / `SMM` | n/a | `44` / n/a / `71` | `15` / `16` / n/a | `55` / `45` / `73` | `57` / `47` / `74` |
| 20 Smallest Alleles (`size_cv` `57..326`) | `0.830038` | `0.829313` | `0.746466` | **`0.850714`** (`+0.0207`) | **`0.850861`** (`+0.0208`) |
| 20 Smallest Blind Sets (`size_bl` `53..164`) | `0.876992` | `0.872336` | `0.812827` | `0.888622` | `0.888725` |
| 5-Fold `cv_rnd` Mean ROC-AUC | `0.892983` | `0.917601` | `0.898925` | `0.907408` | `0.907408` |
| `cv_rnd - blind` Optimism Gap | `0.009661` | `0.034553` | `0.051536` | `0.018028` | `0.017852` |
| `BD2013` Leakage (`f = 0 -> 1`, `42,038` rows) | n/a | n/a | n/a | Cross-allele: `0.8889 -> 0.8918` | Full: `0.8889 -> 0.9022 (0.1) -> 0.9807 (1.0)` |

## Reproduction

```sh
sh verify-it-yourself/run_checks.sh
```

Recomputes all 87 blind ROC-AUC scores (`object/blind_predictions.npz`), small-allele slices, CV optimism gaps, and leakage curves in `~0.45 s` on CPU. Upstream data: [`benchmark_mhci_reliability.tar.gz`](https://tools.iedb.org/static/main/benchmark_mhci_reliability.tar.gz).

## Credits

- **Benchmark:** Yohan Kim, John Sidney, Soren Buus, Alessandro Sette, Morten Nielsen, and Bjoern Peters (*BMC Bioinformatics* 15:241, 2014).
- **References:** Sidney et al. (2008); Lundegaard et al. (2008); Henikoff and Henikoff (1992, `BLOSUM62`); O'Donnell et al. (2020, `MHCflurry 2.0`). Contributors: `@mizopl` (`we*`).
