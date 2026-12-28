# Run It Yourself — `eterna100-v2-vienna2-algorithmic-solve`

> **Correction Notice (2026-11-12):** The `p3` undesignability claim was withdrawn because `#68`, `#86`, `#90`, and `#99` are designable under stock ViennaRNA 2.6.4 (see [`CORRECTION.md`](./CORRECTION.md)).

## 1. Standalone Consistency & Folding Check (`< 1s`, Python 3 + optional ViennaRNA)

From the package root, run:

```sh
sh verify-it-yourself/run_checks.sh
```

This executes `verify-it-yourself/verify.py`, which checks:
1. Structural dot-bracket validity, base-pair sets, Watson-Crick-Wobble compatibility, and metric parity between `object/ckpt_best.json` and `object/metrics_summary.json` across all `100` Eterna100-V2 de novo designs.
2. Live Turner 2004 MFE folding (`RNA.fold` and `RNA.eval_structure_simple` at `T = 37.0 C`) when `ViennaRNA` (`import RNA`) is installed (`95/100` exact MFE solves `d_bp = 0` including `#79 Shapes and Energy` and `#71 Variation of a crop circle`; `96/100` MFE ground-state energy ties `de_mfe = 0.00 kcal/mol` including `#68 Taraxacum officinale`).

## 2. Clean-Room Cold-Start De Novo Solver Reproduction (`~4.5s` on CPU)

To re-run the frozen de novo solver (`how-we-built-it/cegis_rna_solver.py`) from a cold start without reading `ckpt_best.json`:

```sh
python3 how-we-built-it/cegis_rna_solver.py --puzzles 79,71,68 --max-seconds 25 --ckpt clean_cold_verify.json
```
