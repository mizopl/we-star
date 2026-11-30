# Hadamard Maximal Determinant (`hadamard-maxdet-records`): 8 Record Determinants for `n = 81, 89, 93, 97, 101, 105, 109, 117`

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

Eight explicit $n \times n$ $\{+1, -1\}$ matrices in `object/M081.txt` through `object/M117.txt` and [`object/hadamard_maxdet_8_records.json`](./object/hadamard_maxdet_8_records.json) (`sha256: ad8e212ac8397998c64702e7a9837dd048bf833df109520d01d713111b13b190`) improve the largest known normalized determinants $D_{\text{norm}} = |\det(X)| / 2^{n-1}$ (`OEIS A003432` scaling) for eight $n \equiv 1 \pmod 4$ orders (`81, 89, 93, 97, 101, 105, 109, 117`). Architecture notes and lessons learned are in [`hadamard-maxdet/README.md`](../../hadamard-maxdet/README.md) and [`hadamard-maxdet/LESSONS_LEARNED.md`](../../hadamard-maxdet/LESSONS_LEARNED.md).

## Limitations

- **No optimality claimed:** All eight matrices have Barba ratios $R \in [0.7568, 0.8606]$ ($2n - 1$ is non-square for every order here); none is proved maximal.
- **No new records on $n \equiv 2, 3 \pmod 4$:** This package claims no strict improvement over published records for $n \equiv 2 \pmod 4$ or $n \equiv 3 \pmod 4$ (including `51, 103, 107, 111, 115, 119` from `arXiv:2608.22518v3`).
- **Review status:** Mechanically verified by exact integer arithmetic (`verify-it-yourself/verify.py`); not formally peer-reviewed.

## Check It Yourself (`~0.6s-1.2s`, Python 3.8+ Standard Library)

```sh
sh verify-it-yourself/run_checks.sh
python3 verify-it-yourself/verify.py --corrupt
```

- `sh verify-it-yourself/run_checks.sh` checks all eight matrices from scratch using fraction-free Bareiss elimination and 14-prime 61-bit CRT modular elimination (plus `sympy.Matrix.det(method="bareiss")` if `sympy` is installed), verifies exact decimal expansions against `INDEX.csv` and `object/hadamard_maxdet_8_records.json`, and prints `PASS`.
- `python3 verify-it-yourself/verify.py --corrupt` mutates an entry in memory, prints `FAIL`, and exits `1`.

## Record Table (`n = 1 (mod 4)`)

Compared against Barba's (1933) bound $\sqrt{2n - 1}\,(n - 1)^{(n - 1)/2} / 2^{n - 1}$ and prior literature snapshots recorded in [`the-record-we-beat/README.md`](./the-record-we-beat/README.md):

| Order `n` | New `D_norm` (`|det(X)| / 2^(n-1)`) | Prior Record & Baseline Holder(s) | Gain vs. Literature | Barba Ratio `R` | Matrix File |
| ---: | :--- | :--- | ---: | ---: | :--- |
| `81` | `200 * 20^39` (`1.0995e+53`) | `196 * 20^39` (N. Farmakis & S. Kounias, 1987) | `+2.0408%` | `0.788110` | `object/M081.txt` |
| `89` | `226 * 22^43` (`1.1975e+60`) | `220 * 22^43` (N. Farmakis & S. Kounias, 1987) | `+2.7273%` | `0.772145` | `object/M089.txt` |
| `93` | `243 * 23^45` (`4.6064e+63`) | `239 * 23^45` (W. P. Orrick & B. Solomon, 2003) | `+1.6736%` | `0.776770` | `object/M093.txt` |
| `97` | `264 * 24^47` (`1.9567e+67`) | `256 * 24^47` (B. Solomon & W. P. Orrick, 2003) | `+3.1250%` | `0.791797` | `object/M097.txt` |
| `101` | `7626 * 25^48` (`9.6254e+70`) | `7110 * 25^48` (W. P. Orrick & B. Solomon, 2003) | `+7.2574%` | `0.860635` | `object/M101.txt` |
| `105` | `7413 * 26^50` (`4.1559e+74`) | `3.8474e+74` (T. Rokicki, 2005; `V3R1T4S PR #539`: `7202 * 26^50`, `+2.9297%`) | `+8.0164%` | `0.758532` | `object/M105.txt` |
| `109` | `309 * 27^53` (`2.2503e+78`) | `1.8775e+78` (T. Rokicki, 2005; `V3R1T4S PR #155`: `291 * 27^53`, `+6.1856%`; `PR #540`: `297 * 27^53`, `+4.0404%`) | `+19.8565%` | `0.776900` | `object/M109.txt` |
| `117` | `335 * 29^57` (`7.6161e+85`) | `7.2315e+85` (T. Rokicki, 2005; `V3R1T4S PR #541`: `325 * 29^57`, `+3.0769%`) | `+5.3179%` | `0.756779` | `object/M117.txt` |

## Construction Methods, Open Frontier & Living Catalog

- **Construction families used:** Asymmetric 4-block Goethals-Seidel arrays with rank-4 Schur-complement border optimization (`n = 93, 97, 105, 109, 117`), `Closed-Four` $2 \times 4$ quartet switching on $H_{4k}$ (`n = 81`) and $\mathrm{Paley}(43) \otimes H_2$ (`n = 89`) prior to `[OS-1]` triplet border extraction, and doubly 3-normalized `[OS-2]` `(3, 3)` extraction on $H_{100}$ coupled with two-sided rank-2 Sherman-Morrison ascent (`n = 101`, `+7.2574%`, $R = 0.860635$).
- **Unsolved $n \equiv 2, 3 \pmod 4$ frontier:** On open $n \equiv 3 \pmod 4$ orders (`51..119`), `CP-SAT` proved 5 cyclotomic subgroup infeasibility results on $n = 51, 55$, flip-rigidity checks found `0` neutral rank-1/2 neighbors on the `arXiv:2608.22518v3` records for `103..119`, and searches produced `14` record-tying witnesses (`8` Hadamard-inequivalent, including a second Type 2 two-circulant $51 \times 51$ witness `a = "-++++--+++++-+-+++--+---+"`, `b = "++---+-++-++-+-++--+++++-"` at `D_norm = 17776121037665193653653203125`). On open $n \equiv 2 \pmod 4$ orders (`34, 58, 70, 78, 94, 106`), bordered two-circulant searches yielded `6` record-tying witnesses (`4` Hadamard-inequivalent, including a Gram-inequivalent `2+2m` witness at `n = 106`).
- **Standalone $1 \le n \le 120$ catalog:** [`https://github.com/mizopl/hadamard-maxdet`](https://github.com/mizopl/hadamard-maxdet) archives all `120` orders (`50/50` open-order matrices including the first archived $89 \times 89$ witness, all `8` new records in `catalog/new_records.json`, `27` record-tying witnesses [`19` Hadamard-inequivalent] in `catalog/tied_constructions.json`, and `catalog/references.bib`; also submitted in [`elder-plinius/V3R1T4S#1053`](https://github.com/elder-plinius/V3R1T4S/pull/1053)).

## Credits

- **W. P. Orrick and B. Solomon**, *The Hadamard Maximal Determinant Problem* (2002-2012 catalog) and *Large-determinant sign matrices of order 4k+1*, *Discrete Math.* 307 (2007), 226-236 (`arXiv:math/0311292`).
- **N. Farmakis and S. Kounias**, *The excess of Hadamard matrices and optimal designs*, *Discrete Math.* 67 (1987), 165-176 (prior records for `n = 81, 89`).
- **T. Rokicki**, *New determinant records from circulant pairs* (April 2005; prior literature records for `n = 105, 109, 117`).
- **G. Butbaia et al.**, *Reinforcement learning for the Hadamard maximal determinant problem*, `arXiv:2608.22518v3` (Oct 2026) and `Math-AI-Caltech/hadamard-maxdet`.
- **`@calgulbenkian`**, `V3R1T4S` `PR #155` (`n = 109`) and `PR #539, #540, #541`.
- **Construction & verification:** `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
