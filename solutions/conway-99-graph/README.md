# Conway's 99-Graph Problem (`conway-99-graph`, $\mathrm{srg}(99, 14, 1, 2)$): Standalone Repository Pointer

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

All executable verifiers, `.lrat`/`.cnf` SAT proofs (~40 MB), Lean 4 files, and solver scripts for Conway's 99-Graph Problem live in the dedicated standalone repository **[`mizopl/conway-99-graph`](https://github.com/mizopl/conway-99-graph)** rather than being duplicated here.

## Limitations

Existence of $\mathrm{srg}(99, 14, 1, 2)$ remains open; the linked repository provides structural reductions, automorphism exclusions, and sector-level non-existence proofs, not a complete resolution of Conway's problem.

## Links into [`mizopl/conway-99-graph`](https://github.com/mizopl/conway-99-graph)

- **[`README.md`](https://github.com/mizopl/conway-99-graph/blob/main/README.md):** Overview of all `27` theorems (`54` dual-encoded Sinz vs. Totalizer Pure-RUP LRAT `0 RAT` certificates), covering `5` forced-structure reductions / `10` certificates ([`V3R1T4S PR #774`](https://github.com/elder-plinius/V3R1T4S/pull/774), including `r4_s6_p3_fix9` with `n_clauses = 442`) and `22` automorphism exclusions / `44` certificates ([`V3R1T4S PR #840`](https://github.com/elder-plinius/V3R1T4S/pull/840)), `42` zero-axiom (`0 sorryAx`) Lean 4 theorems, and the `(0, 7, 0)` involution sector reduction.
- **[`SIGN_OFF_TABLE.md`](https://github.com/mizopl/conway-99-graph/blob/main/SIGN_OFF_TABLE.md):** Case-partition matrix (`C99-01` through `C99-09b`), including the unconditional $B_0$-free closure of all $k_{\text{type1}}(S_r) \ge 1$ strata: `1+2+3`, `1+1+2+2`, and `1+1+4` re-certified across all `56 / 56` `Stab8` classes in 8-domain mode with sorted row-mask pools (`tot_b1 = 338,775,503`, `tot_nodes = 42,659,924,261`, `sols = 0`, commit [`4ca6b95`](https://github.com/mizopl/conway-99-graph/commit/4ca6b95d3feea1c2a8c618c307497777f5c8ff3b), in collaboration with `@ibenarb`), plus `1+5` via Lean 4 `Theorem 4: seven_triangle_type1_handshaking`.
- **[`lean/Conway99/ChiralNullspaceAndHandshaking.lean`](https://github.com/mizopl/conway-99-graph/blob/main/lean/Conway99/ChiralNullspaceAndHandshaking.lean):** Lean 4 formalization (`42` theorems, `0 sorryAx`).
- **[`RUN_IT_YOURSELF.md`](https://github.com/mizopl/conway-99-graph/blob/main/RUN_IT_YOURSELF.md) & [`verify-it-yourself/`](https://github.com/mizopl/conway-99-graph/tree/main/verify-it-yourself):** Pure-Python standard-library verification suite (`verify.py` and `null_ktype1_ge1_unconditional_lego_summary.json`).

## Credits

- **Collaboration on the `56 / 56` `Stab8` 8-domain re-certification:** `@ibenarb`.
- **Package authors:** `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
