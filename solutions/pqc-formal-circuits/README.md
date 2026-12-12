# PQC Formal Circuits (`pqc-formal-circuits`, NIST FIPS 203 ML-KEM & HQC): Standalone Repository Pointer

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for pqc-formal-circuits" src="./assets/we_star_constellation_light.svg" width="260">
    </picture>
  </a>
</p>

All 16 machine-verified Boolean XAG circuits (JSON, **Bristol Fashion** for `MP-SPDZ`, combinational Verilog-2001, and constant-time branchless C99), zero-dependency verifiers with `--corrupt` decoy tests, and the zero-Mathlib **Lean `4.36.0`** formalization (`44` headline theorems, `88/88` audited declarations clean, `6/6` modular `leanchecker` PASS) live in the dedicated standalone repository **[`mizopl/pqc-formal-circuits`](https://github.com/mizopl/pqc-formal-circuits)** (`v1.0.0`, MIT License, DOI: [`10.5281/zenodo.25104437`](https://doi.org/10.5281/zenodo.25104437)).

## Limitations

- **Boolean XAG model only:** Counts reflect pure Boolean gates (`AND`, `XOR`, `NOT`) after `A2B` conversion and are not directly comparable to arithmetic-domain pre-shifts prior to `A2B`.
- **Combinational netlists only:** Hardware integrators must insert glitch-resistant masking gadgets (HPC2/DOM/PINI) and fresh randomness registers for physical FPGA/ASIC probing security.
- **Exact tie-breaking caveat (`cmp_tour`):** On exact ties `|a| = |b|` with `b < 0`, `cmp_tour` selects `a` (positive beats negative), whereas NIST HQC reference C uses strict `>` (lowest index wins). Our theorem `signed_abs_gt_signed_lower_bound` proves that relaxing exact tie-breaking is mathematically required to cross the `2w + 1` AND-gate barrier.
- **Negative result preserved:** A radix-256 seam decomposition targeting `<= 19 AND, AD <= 6` for `mod3329_sub13` was falsified by SAT (`UNSAT`).

<p align="center">
  <a href="./assets/arbor_spotlight_pqc_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/arbor_spotlight_pqc_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/arbor_spotlight_pqc_light.svg">
      <img alt="Arbor Scientiae spotlight for PQC Formal Circuits (ML-KEM & HQC)" src="./assets/arbor_spotlight_pqc_dark.svg" width="100%">
    </picture>
  </a>
  <br>
  <sub><b>Arbor Scientiae Spotlight (Click-to-Lock):</b> <code>pqc-formal-circuits</code> inside the public <code>v1 -> v26</code> research tree (<a href="./assets/arbor_spotlight_pqc_dark.svg">dark</a> · <a href="./assets/arbor_spotlight_pqc_light.svg">light</a>).</sub>
</p>

## Links into [`mizopl/pqc-formal-circuits`](https://github.com/mizopl/pqc-formal-circuits)

- **[`README.md`](https://github.com/mizopl/pqc-formal-circuits/blob/main/README.md):** Full 16-circuit summary table, exact baselines, `Limitations First`, and one-command verification (`./verify_all.sh`).
- **[`lean4_certs/PqcCircuits/Statements.lean`](https://github.com/mizopl/pqc-formal-circuits/blob/main/lean4_certs/PqcCircuits/Statements.lean):** Zero-import Lean `4.36.0` TCB specifications.
- **[`lean4_certs/PqcCircuits/Dichotomy.lean`](https://github.com/mizopl/pqc-formal-circuits/blob/main/lean4_certs/PqcCircuits/Dichotomy.lean):** Machine-checked universal signed-magnitude multiplicative complexity dichotomy (`forall w >= 1`: `MC(|t| > p) = MC(cmp_tour) = w` vs. `MC(|t| >= p) >= 2w` and `MC(|a| > |b|) >= 2w + 1`).
- **[`lean4_certs/PqcCircuits/LowerBounds.lean`](https://github.com/mizopl/pqc-formal-circuits/blob/main/lean4_certs/PqcCircuits/LowerBounds.lean):** Exact `MC = 10` and `AD = 4` lower bounds for ML-KEM `Compress_1` on `[0, 3328]`.
- **[`bristol_fashion/`](https://github.com/mizopl/pqc-formal-circuits/tree/main/bristol_fashion):** Standard `MP-SPDZ` Bristol Fashion netlists for all 16 circuits.
- **Zenodo Archive (`v1.0.0`):** [`doi:10.5281/zenodo.25104437`](https://doi.org/10.5281/zenodo.25104437) (Version: [`10.5281/zenodo.25104438`](https://doi.org/10.5281/zenodo.25104438)) · ORCID [`0009-0006-0288-4294`](https://orcid.org/0009-0006-0288-4294).

## Credits

- **Package authors:** `we* (@mizopl)` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
