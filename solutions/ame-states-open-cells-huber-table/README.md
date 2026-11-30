# Single-Cell Huber-Wyderka Table Certificate: `AME(17, 8)` (`[[17, 0, 9]]_8`)

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

Single-cell construction and exhaustive verification of `AME(17, 8)` (quantum MDS code `[[17, 0, 9]]_8`, $n = 17$ parties of local dimension $D = 8 = 2^3$), which was blank in the Huber-Wyderka online table ([`tp.nt.uni-siegen.de/ame/table.html`](https://tp.nt.uni-siegen.de/ame/table.html)). The state is a symmetric hollow $17 \times 17$ circulant graph state over $\mathbb{F}_8 = \mathbb{F}_2[w]/(w^3 + w + 1)$ with palindromic chord vector `a = [1, 2, 5, 1, 5, 2, 2, 2]`, verified across all $\binom{17}{8} = 24,310$ eight-party cuts over both $\mathbb{F}_8$ and the equivalent $51$-qubit binary trace-symplectic representation over $\mathbb{F}_2$.

- **Certificate file:** [`object/ame_17_8_pure_circulant_certificate.json`](./object/ame_17_8_pure_circulant_certificate.json) (`4,176` bytes, `sha256: 0bc632480b2bfb3a90117f0676e8894dc5972ea32cb315cd47e1d04077f20a28`)

## Scope & Limitations

- **Single cell only:** This package claims exclusively `AME(17, 8)` (`[[17, 0, 9]]_8`) inside the Huber-Wyderka table range $D \in \{2..10\}$ (`485` filled cells).
- **Excluded cells:** Out-of-range dimensions ($D \ge 11$), cells already known on `codetables.de` or in `arXiv:2609.11796` (`AME(15, 7)`, `AME(13, 5)`, `AME(17, 7)`, `AME(18, 7)`, `AME(15, 9)`), and symmetry-restricted searches for other cells (`AME(8, 6)`, `AME(7, 6)`, `AME(11, 10)`, `AME(12, 10)`) are not claimed here.

## Verified Numbers & Table Provenance

| Metric / Invariant | Value |
| :--- | :--- |
| **Claimed cell** | `AME(17, 8)` ($n = 17$, $D = 8 \in \{2..10\}$; pure quantum MDS code `[[17, 0, 9]]_8`) |
| **Huber-Wyderka table** | Blank (`<td></td>` at $n = 17, D = 8$; `Yes` entries in $D = 8$ stop at $n = 14$; fetched `2026-10-20T01:10:09Z` & `2026-11-07T15:09:42Z`, `230,252` bytes, `sha256: e71dda90edc6f6664bc512aaa039beea2b986c5998ca16674a8aa7c896c77082`) |
| **Prior literature** | Open: Ball (`arXiv:1907.04391`, *J. Phys. A* 2020) and `arXiv:2609.11796` construct $\operatorname{AME}(2q-1, q)$ and $\operatorname{AME}(2q, q)$ only for odd prime powers ($\operatorname{char}(\mathbb{F}_q) \ne 2$); `arXiv:2608.05781` covers `AME(12, 5)` and $D \in \{11, 13\}$; `arXiv:2608.01011` covers $n = 7$ |
| **`codetables.de` (`q=64&n=17&k=0`)** | Listed lower bound `8` (`[[17, 0, 8..9]]_8`) prior to `2026-10-21`; updated `2026-10-21` after `@mizopl` sent this circulant to Markus Grassl (`Construction type: Gajewski`, `[[17, 0, 9]]_8`, re-fetched `2026-11-07T15:09:42Z`, `9,098` bytes, `sha256: c1565d91540ffdd9c4819f30773ced9161d9158e71e6d6aa7c4d1ce3586ee981`) |
| **Finite field** | $\mathbb{F}_8 = \mathbb{F}_2[w]/(w^3 + w + 1)$ (`0xB = 11`, encoding $c_0 + 2 c_1 + 4 c_2$) |
| **Palindromic chord vector** | `[1, 2, 5, 1, 5, 2, 2, 2]` $= (1, w, w^2+1, 1, w^2+1, w, w, w)$ |
| **First row of $17 \times 17$ circulant $\Gamma$** | `[0, 1, 2, 5, 1, 5, 2, 2, 2, 2, 2, 2, 5, 1, 5, 2, 1]` |
| **Exhaustive $\mathbb{F}_8$ cut check** | `24,310 / 24,310` eight-party cuts have full $\mathbb{F}_8$-rank `8` (`0` bad cuts; `0.40s`) |
| **Exhaustive $\mathbb{F}_2$ $51$-qubit check** | `24,310 / 24,310` eight-qudit (`24`-qubit) cuts of `[I_51 | B_51]` have full $\mathbb{F}_2$-rank `24` (`0` bad cuts; `0.66s`) |
| **Null control (`400` random circulants, `seed=42`)** | `0 / 400` achieve `AME(17, 8)`; best reaches `24,140 / 24,310` full-rank cuts (`170` bad cuts) |
| **Single-entry mutant controls** | Zeroing edge `(0, 1)` causes `184 / 24,310` bad cuts; zeroing chord `d = 1` causes `918 / 24,310` bad cuts |

## Construction Sketch

A symmetric hollow $17 \times 17$ circulant $\Gamma_{i,j} = a_{\min((j-i)\bmod 17, (i-j)\bmod 17)}$ over $\mathbb{F}_8$ is parameterized by $8$ chord weights $(a_1, \dots, a_8) \in \mathbb{F}_8^8$. Fixing $a_1 = 1$ by diagonal $\mathbb{F}_8^\times$ rescaling reduces the search space to $8^7 = 2,097,152$ vectors, and dihedral symmetry $D_{17}$ partitions the $24,310$ eight-party cuts into $750$ orbits. Filtering across the $750$ orbits and then checking all $24,310$ cuts directly isolated `[1, 2, 5, 1, 5, 2, 2, 2]`. See [`HOW_WE_FOUND_IT.md`](./HOW_WE_FOUND_IT.md) and [`how-we-built-it/search_and_verify_ame_17_8_circulant.py`](./how-we-built-it/search_and_verify_ame_17_8_circulant.py).

## Check It Yourself (`~2.2s`, Python 3 Standard Library)

```sh
sh verify-it-yourself/run_checks.sh
```

`verify-it-yourself/verify.py` validates the certificate schema and circulant symmetry, checks all `24,310` cuts over $\mathbb{F}_8$ (`bad = 0`) and all `24,310` `24`-qubit cuts over $\mathbb{F}_2$ (`bad = 0`), checks the $\mathbb{F}_8 \subset \mathbb{F}_{64}$ subfield isomorphism with the `codetables.de` `[[17, 0, 9]]_8` entry, runs positive, null, and mutant controls, and prints `PASS`. See [`RUN_IT_YOURSELF.md`](./RUN_IT_YOURSELF.md) and [`verify-it-yourself/RECEIPTS.md`](./verify-it-yourself/RECEIPTS.md) for detailed logs.

## Credits

- **Discovery, certificate, and verification code:** `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
- **Independent review and verification:** `@DmitrL-dev` (independent check of all `24,310` cuts on `object/ame_17_8_pure_circulant_certificate.json`) and `@elder-plinius` (single-cell scope and provenance review).
- **Reference tables:** Felix Huber and Nikolai Wyderka ([*Table of AME States*](https://tp.nt.uni-siegen.de/ame/table.html)); Markus Grassl ([*Code Tables*](https://www.codetables.de/QECC/)).
