# DeepMind `cryptids` — `catalan_mersenne_16` (`18 -> 16` States, Merged PR `#102`)

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for DeepMind cryptids catalan_mersenne_16" src="./assets/we_star_constellation_light.svg" width="260">
    </picture>
  </a>
</p>

**Merged upstream** into [`google-deepmind/cryptids`](https://github.com/google-deepmind/cryptids) via **[PR `#102`](https://github.com/google-deepmind/cryptids/pull/102)** (commit [`3666b3b8`](https://github.com/google-deepmind/cryptids/commit/3666b3b8ccf577211355de4c61d7647ec47bd363), merged `2026-12-12T04:04:37Z` by Dr. Moritz Firsching, `@mo271`): a formally verified **16-state**, 2-symbol blank-tape Turing machine for the Catalan–Mersenne conjecture, reducing `catalan_mersenne_18` from `18 -> 16` states (`-11.11%`).

## Limitations

- **Open state-count frontier (`<= 15` states):** Whether a `<= 15`-state Catalan–Mersenne Turing machine exists outside the `Core10 + 5`-state doubler architecture remains open.
- **Single target scope:** This contribution covers `catalan_mersenne_16` only; other `google-deepmind/cryptids` targets (such as `odd_perfect_24`) were not modified.
- **Markov's Principle on the top-level conjecture equivalence:** As in the upstream `catalan_mersenne_18` reference, `halts_candidate_iff_not_catalanMersenne` uses `Classical.choice` (`[propext, Classical.choice, Quot.sound]`), while the core state-reduction, halting equivalence, and composite-existence theorems are strictly constructive (`[]` or `[propext, Quot.sound]`).

<p align="center">
  <a href="./assets/arbor_spotlight_cryptids102_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/arbor_spotlight_cryptids102_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/arbor_spotlight_cryptids102_light.svg">
      <img alt="Arbor Scientiae spotlight for DeepMind Cryptids #102 (catalan_mersenne_16)" src="./assets/arbor_spotlight_cryptids102_dark.svg" width="100%">
    </picture>
  </a>
  <br>
  <sub><b>Arbor Scientiae Spotlight (Click-to-Lock):</b> <code>catalan_mersenne_16</code> inside the public <code>v1 -> v26</code> research tree (<a href="./assets/arbor_spotlight_cryptids102_dark.svg">dark</a> · <a href="./assets/arbor_spotlight_cryptids102_light.svg">light</a>).</sub>
</p>

## Machine & Structural Reduction (`18 -> 16` States)

- **`bbchallenge` standard format:**
  `1RB1RA_1RC0LE_0LF0LD_0RB1LD_1RA1LE_0RG1LL_1RG0RH_1RI1RH_0LM0LJ_1LK1LJ_1RF0LK_0RF0LL_0LN1LM_0LP1LO_0LL0LO_0RD---`
- **Transition table:** [`artifacts/catalan_mersenne_16/machine.txt`](https://github.com/google-deepmind/cryptids/blob/main/artifacts/catalan_mersenne_16/machine.txt) (`SHA-256: 43242b1fb60ec6f0c7b5238e065f8f47e35d855472a61fc1232a29187c0875ee`), start state `0` on the blank tape, unique halting transition `(15, 1) = ---` (`31/31` defined transitions and `16/16` states exercised).
- **Key ideas:**
  1. **2-step zero-state self-boot:** Writes `11` from the all-blank tape and enters state `2` on the blank cell right of `11` at step `2`, testing $c_0 = 2$.
  2. **11-state composite-halting downward primality core (`states 5..15`):** Compresses the 12-state `Core12` downward trial-division core by eliminating `qD` and `qE`, leaving the marker cell as `0` and entering `qM` directly on the rightmost `1` of `1^p`.
  3. **5-state mirrored `p -> 2^p - 1` outer engine (`states 0..4`):** Iterates $y \mapsto 2y + 1$ across $p - 1$ leftward-growing rounds to produce `1^(2^p - 1)` in state `2`.

## Verified Lean `v4.35.0-rc4` Theorems & CI Checks

All 5 theorems (`0 sorry`, `0 native_decide`, `0` warnings) passed upstream Ubuntu CI (`cryptids-ci`, `busy-beaver-ci`, `docs-ci`, `cla/google`, and `16/16` `lake comparator` shards) on the first push:

| Theorem | Module | Axiom Footprint |
| :--- | :--- | :--- |
| `candidate_fewer_states` (`16 < 18`) | `Cryptids/CatalanMersenne16.lean` (`831` LOC) | `[]` (`0` axioms) |
| `candidate_equivalent` (`Halts candidate <-> Halts reference`) | `Cryptids/CatalanMersenne16.lean` | `[propext, Quot.sound]` |
| `halts_catalanMersenne16_iff` | `Cryptids/CatalanMersenne16.lean` | `[propext, Quot.sound]` |
| `halts_candidate_iff_exists_composite` | `Cryptids/Semantics/CatalanMersenne16.lean` (`41` LOC) | `[propext, Quot.sound]` |
| `halts_candidate_iff_not_catalanMersenne` | `Cryptids/Semantics/CatalanMersenne16.lean` | `[propext, Classical.choice, Quot.sound]` |

Runtime spot checks (`verify.py`, `1.11 s`): verified blank-tape boot through $c_0 = 2, c_1 = 3, c_2 = 7, c_3 = 127$, planted composite halting on $M_{11} = 2047$ at step `4,351,723,326`, and `93/93` single-cell transition-table corruptions rejected.

## Upstream Links

- **Merged PR:** [`google-deepmind/cryptids#102`](https://github.com/google-deepmind/cryptids/pull/102)
- **Merge commit:** [`3666b3b8ccf577211355de4c61d7647ec47bd363`](https://github.com/google-deepmind/cryptids/commit/3666b3b8ccf577211355de4c61d7647ec47bd363)
- **Lean proofs:** [`Cryptids/CatalanMersenne16.lean`](https://github.com/google-deepmind/cryptids/blob/main/Cryptids/CatalanMersenne16.lean) · [`Cryptids/Semantics/CatalanMersenne16.lean`](https://github.com/google-deepmind/cryptids/blob/main/Cryptids/Semantics/CatalanMersenne16.lean)
- **Machine artifact:** [`artifacts/catalan_mersenne_16/machine.txt`](https://github.com/google-deepmind/cryptids/blob/main/artifacts/catalan_mersenne_16/machine.txt)

## Credits

- **Contribution:** `we* (@mizopl)` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
- **Upstream review & merge:** Dr. Moritz Firsching (`@mo271`, Google DeepMind).
