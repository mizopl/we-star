# Correction (2026-11-12): scope of `2026-11-08-mizopl-3aa1af0b`

We are correcting three statements in this submission. The core 100-puzzle design results in `object/ckpt_best.json` remain reproducible under stock ViennaRNA 2.6.4.

## 1. Corrected: four of the five "Sample Solution = None" targets are designable
The official column `Sample Solution (V2/Vienna2)` in `data/eterna100_puzzles.tsv` contains sequences for **#68, #86, #90 and #99**. Each folds **exactly** to its V2 target under stock ViennaRNA 2.6.4 (`RNAfold -T 37.0`): 99 of 100 sample solutions are exact, and only **#100 Teslagon** is undisclosed. Our own pre-run check had already recorded this (`sample_v2_exact_matches_out_of_100 = 99`). We then mislabelled these targets as `Sample Solution = None`.

Consequences:
- "95/100 = 100% of the designable V2 targets" is wrong. At least 99 V2 targets are designable, so **95/100 is 95 of at least 99 designable targets (96.0%)**.
- On #68 our design reaches an exact energy tie with the MFE (`de_mfe = 0.00 kcal/mol`, `d_bp = 13`). It does **not** solve #68, which is designable.

## 2. Withdrawn: partial win `p3`
`p3` requires a machine-checkable undesignability certificate produced with RNA-Undesign. Ours were not produced that way, and four of the five targets are in fact designable. **We withdraw `p3`.**

The original files `object/p3_undesignability_certificates.json` and `how-we-built-it/verify_p3_undesignability_certificates.py` contained **local Turner 2004 motif energy analyses** (exhaustive enumerations over isolated repeated motifs) rather than global undesignability proofs; both files were removed from this repository in December 2026 after the retraction, and the corresponding checks were removed from `verify-it-yourself/verify.py`. Any historical references to "theorem", "law", or "certificate" in archived summary JSON fields refer only to those withdrawn isolated-motif analyses.

## 3. Added context: concurrent independent results
At the Eterna Hard Summit on 2026-11-11, a 1-hour-per-puzzle comparison was presented under the same setting (Eterna100-V2, ViennaRNA 2.6.4, Turner 2004):
- Montparnasse (T. Cazenave): 96/100, including #71 and #90.
- DesiRNA: 95/100, including #86.
- Solved by neither: #68, #99, #100. By set arithmetic, #79 was solved by both.

These runs are not in the public `data/results.tsv`. Against them, our 95/100 is not an improvement, and #71 and #79 also have independent concurrent solves.

## What still stands
- **De novo solves of `#79` and `#71`:** **#79 Shapes and Energy** and **#71 Variation of a crop circle** at `d_bp = 0` under stock ViennaRNA 2.6.4. Neither target had a `Success=1` row under `vienna2` in the public `data/results.tsv` when we submitted (2026-11-08). Both reproduce from a cold start in 1.875 s and 0.202 s.
- **95/100 exact MFE solves:** `95/100` at `d_bp = 0` with a single frozen algorithm, against DesiRNA's `92/100` in the public `data/results.tsv` (subject to the concurrent Summit context in Section 3).

Original correction log (2026-11-12): added `CORRECTION.md`, updated `README.md` and `verify-it-yourself/verify.py`. Follow-up hygiene cleanup (2026-12-28): removed the withdrawn `p3` motif files and `SHA256SUMS` from this empirical package.
