# Eterna100-V2 De Novo RNA Design Under Stock ViennaRNA 2.6.4

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

> [!IMPORTANT]
> **Correction (2026-11-12; full details in [`CORRECTION.md`](./CORRECTION.md)):**
> 1. **Targets `#68`, `#86`, `#90`, and `#99` are designable.** Their official `Sample Solution (V2/Vienna2)` sequences fold exactly to target under stock ViennaRNA 2.6.4; only `#100` is undisclosed. Our earlier label `Sample Solution = None` was wrong, so `95/100` is **95 of at least 99 designable targets (`96.0%`)**, not `100%`.
> 2. **Undesignability claim withdrawn.** Files named `p3_undesignability_certificates` contain local Turner 2004 motif energy analyses, not global proofs.
> 3. **Concurrent independent results:** At the Eterna Hard Summit (2026-11-11), 1-hour runs under the same setting were presented: Montparnasse (`T. Cazenave`) solved `96/100` (including `#71`, `#90`) and `DesiRNA` solved `95/100` (including `#86`); by set arithmetic `#79` was solved by both. These runs are not in the public `results.tsv`.

## Summary and Scope

Using a single deterministic de novo design script ([`how-we-built-it/cegis_rna_solver.py`](./how-we-built-it/cegis_rna_solver.py)) under stock `ViennaRNA 2.6.4` (`RNAfold -T 37.0`, default Turner 2004 parameters, reading only the dot-bracket target and seed, with zero access to sample solutions or sequence databases):

- **De novo solves of two targets unsolved in public `results.tsv`:**
  - **`#79 Shapes and Energy`** (`L = 101`, `d_bp = 0`, `de_mfe = 0.00 kcal/mol`, `E = -18.80 kcal/mol`, `1.875 s` cold start): `AAAAAAGAGGGCAGGCCAAAAGGAACAGACGGGAGCAUCUGCAACGGCCAGGCUAAAAAGGCGAAAACGCUGCGGCCCGCAAAAAAAAAAAACAAAUAAAA`
  - **`#71 Variation of a crop circle`** (`L = 88`, `d_bp = 0`, `de_mfe = 0.00 kcal/mol`, `E = -6.50 kcal/mol`, `0.202 s` cold start): `AAAGGCGAAUCCGAAUCCGAAUGCGUGGGGCGAAACGAACCUAAAGCUAAAAAGGUAAAAAAGGUAAAAAAAAGCGAAAAAAAAAAAA`
- **Full 100-puzzle sweep (`object/ckpt_best.json`):** `95/100` exact MFE solves (`d_bp = 0`, `95/99 = 96.0%` of designable targets, `+3` over `DesiRNA` `92/100` in public `results.tsv`, behind concurrent Montparnasse `96/100` and tied with concurrent DesiRNA `95/100`) and `96/100` ground-state designs (`de_mfe = 0.00 kcal/mol`).
- **Energy tie on `#68` (not a solve):** Reaches `de_mfe = 0.00 kcal/mol` (`E = -100.60 kcal/mol`, `d_bp = 13`, `2.386 s` cold start), which is an energy tie rather than a solve. Our solver fails on `#68`, `#86`, `#90`, `#99`, and `#100`.

## Benchmark Comparison (Public `results.tsv`, Stock ViennaRNA 2)

Upstream tables fetched 2026-11-08 from `eternagame/eterna100-benchmarking` ([`data/results.tsv`](https://raw.githubusercontent.com/eternagame/eterna100-benchmarking/master/data/results.tsv), [`data/eterna100_puzzles.tsv`](https://raw.githubusercontent.com/eternagame/eterna100-benchmarking/master/data/eterna100_puzzles.tsv)). Concurrent Nov 2026 summit results are noted above and in [`CORRECTION.md`](./CORRECTION.md).

| Solver | Exact (`d_bp = 0`) | Ground State (`de_mfe = 0`) | Fraction of Designable (`>= 99`) | `#79` (`L=101`) | `#71` (`L=88`) | `#68` (`L=282`) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **`cegis_rna_solver.py` (`object/ckpt_best.json`)** | **`95 / 100`** | **`96 / 100`** | **`95 / 99 (96.0%)`** | `d_bp = 0` (`1.875 s`) | `d_bp = 0` (`0.202 s`) | `de_mfe = 0, d_bp = 13` |
| `DesiRNA` (public `results.tsv`) | `92 / 100` | `92 / 100` | `92 / 99 (92.9%)` | `0 / 5` | `0 / 5` | `0 / 5` |
| `NEMO` (public `results.tsv`) | `85 / 100` | `85 / 100` | `85 / 99 (85.9%)` | `0 / 5` | `0 / 5` | `0 / 5` |
| `RNAinverse` (public `results.tsv`) | `72 / 100` | `72 / 100` | `72 / 99 (72.7%)` | `0 / 5` | `0 / 5` | `0 / 5` |
| `EternaBrain` (public `results.tsv`) | `61 / 100` | `61 / 100` | `61 / 99 (61.6%)` | `0 / 5` | `0 / 5` | `0 / 5` |
| `LEARNA` (public `results.tsv`) | `55 / 100` | `55 / 100` | `55 / 99 (55.6%)` | `0 / 5` | `0 / 5` | `0 / 5` |
| `SentRNA` (public `results.tsv`) | `42 / 100` | `42 / 100` | `42 / 99 (42.4%)` | `0 / 5` | `0 / 5` | `0 / 5` |

## Withdrawn Local Motif Analyses

Earlier versions of this README tabled local Turner 2004 motif energy enumerations (`object/p3_undesignability_certificates.json`) as undesignability results for `#68`, `#86`, `#90`, `#99`, and `#100`.
That claim was withdrawn on 2026-11-12 because `#68`, `#86`, `#90`, and `#99` are designable under stock ViennaRNA 2.6.4 and the enumerations apply only to isolated motifs.
Note on legacy `verify.py`: while `verify.py` runs live `ViennaRNA 2.6.4` folding on all 100 sequences in `object/ckpt_best.json` (`95/100` exact MFE solves, `96/100` ground-state), its archived `p3` section only checks hardcoded pre-retraction JSON fields (`sample_solution_none = [68,86,90,99,100]`, `designable_2_unsolved = [71,79]`, `all_5_certified = True`) without recomputing `p3`. Treat those legacy `p3` fields in `verify.py` as frozen pre-retraction archive checks superseded by [`CORRECTION.md`](./CORRECTION.md).

## Reproduction

```sh
sh verify-it-yourself/run_checks.sh  # live ViennaRNA 2.6.4 fold check of 100 designs + legacy archived JSON schema checks
python3 how-we-built-it/cegis_rna_solver.py --puzzles 79,71,68 --max-seconds 25 --ckpt clean_cold_verify.json
```

## Credits

- **Benchmark:** Rohan V. Koodli, Boris Rudolfs, Romano, Hannah K. Wayment-Steele, Kyle E. Dunlap, Eterna participants, and Rhiju Das (`eternagame/eterna100-benchmarking`, *bioRxiv* 2025); Tianshuo Zhou, Wei Yu Tang, David H. Mathews, and Liang Huang (`RNA-Undesign`, *arXiv:2402.17206*, 2024).
- **Contributors:** `@mizopl` (`we*`).
