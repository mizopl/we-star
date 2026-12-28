# Verification Output — `eterna100-v2-vienna2-algorithmic-solve`

## Running the Local Check

Command:
```sh
sh verify-it-yourself/run_checks.sh
```

Expected output (`rc = 0`, `< 1s` on CPU with `ViennaRNA` installed):
```text
========================================================================
Consistency Check — eterna100-v2-vienna2-algorithmic-solve (95/100 MFE)
NOTE: p3 undesignability claim was WITHDRAWN on 2026-11-12 (see CORRECTION.md).
========================================================================
[OK] 100-puzzle designs checked (live ViennaRNA ...): 95/100 exact MFE (d_bp=0, vs DesiRNA 92/100) and 96/100 MFE ground state (de_mfe=0.00 kcal/mol), including #79 Shapes and Energy (d_bp=0, E=-18.80), #71 Variation of a crop circle (d_bp=0, E=-6.50), and #68 Taraxacum officinale (de_mfe=0.00, E=-100.60).
PASS
```

## Archived Artifacts Checked

- `object/ckpt_best.json`: 100 Eterna100-V2 de novo RNA designs (`95/100` `d_bp = 0`, `96/100` `de_mfe = 0.00 kcal/mol`).
- `object/metrics_summary.json`: summary metric vectors across all 100 puzzles.
- `how-we-built-it/cegis_rna_solver.py`: cold-start de novo solver.
