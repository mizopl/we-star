# TraitGym Methodological Audit: MAF-Matching Shortcut & Isotropic L2 Weight-Norm Dilution (`V3R1T4S #769` Zero-Shot Withdrawn)

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Repository file constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

> **STATUS: ZERO-SHOT CLAIMS WITHDRAWN (`2026-11-03`, [`elder-plinius/V3R1T4S#769`](https://github.com/elder-plinius/V3R1T4S/pull/769)):**
> All zero-shot leaderboard claims (`ZS_7_cadd_free`, `AF_*`) from the original submission were **withdrawn** and PR `#769` was closed because selecting `7` of `16` leaderboard models after inspecting benchmark scores violates strict zero-shot rules (an unselected `1/16` equal-weight average scores `0.191765` on Complex, below `CADD.plus.RawScore = 0.249900`). Those withdrawn tables have been removed from this README.

## What Remains Valid: Two Reproducible Methodological Audit Findings

From the public `songlab/TraitGym` parquet files (Benegas, Eraslan & Song, *bioRxiv* 2025.02.11.637758v2), two structural evaluation artifacts reproduce cleanly via `python3 how-we-built-it/verify_full_benchmark.py`:

1. **The `Freq100bp` MAF-Matching Shortcut in Supervised `CADD.LogisticRegression.chrom` (`0.874660`):**
   - Unlike `complex_traits.smk` (which matches negatives on minor allele frequency, `max_maf_diff = 0.025`), `mendelian_traits.smk` pairs rare OMIM positives (`MAF < 0.001`) with common gnomAD controls (`MAF > 0.05`) without matching on MAF.
   - Because `CADD`'s `Freq100bp` column counts common variants (`MAF > 0.05`) within `±100 bp` *including the query variant itself*, supervised `CADD.LogisticRegression.chrom` assigns its largest standardized weight (`w = -1.6216`, `2.70×` larger than any other feature) to `Freq100bp`.
   - Removing the 9 local allele-frequency density columns (`Freq*/Rare*/Sngl*`) drops `CADD.LogisticRegression.chrom` from `0.8777` to **`0.7403`** (`-0.1374` AUPRC).

2. **The `66.76:1` Isotropic L2 Weight-Norm Dilution in `CADD + Borzoi`:**
   - Concatenating `7,611` `Borzoi_L2` columns with `114` `CADD` columns under `StandardScaler` + isotropic L2 Ridge causes `Borzoi_L2` to absorb `64.23%` of total squared weight norm `||w||_2^2`, dropping Mendelian AUPRC from `0.8747` to `0.7568` (`0.7261` locally).
   - Scaling the `Borzoi_L2` block by its dimensionality ratio `alpha = 114 / 7611 = 0.014978` on the exact same `7,731`-column matrix lowers `Borzoi_L2`'s norm share to `11.14%` and restores 19-chromosome AUPRC to `0.8857`.

## Reproducing the Audit

- **Offline summary & checksum check** (verifies archived summary JSON status `ZERO_SHOT_WITHDRAWN_AUDIT_ONLY` and the two Track C audit metrics without downloading parquets):
  ```bash
  sh verify-it-yourself/run_checks.sh
  ```
- **Full end-to-end recomputation** from public `songlab/TraitGym` parquet files:
  ```bash
  python3 how-we-built-it/verify_full_benchmark.py
  ```

*Limitations: Computational reanalysis of public `songlab/TraitGym` parquet files only; zero-shot ensemble claims remain permanently withdrawn.*
