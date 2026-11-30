# `magic-state-distillation-fewest-qubits`: Reed-Muller & $\mathbb{F}_2$-Linear Lower Bounds for Distance-4 Magic State Distillation

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

Exact qubit-count lower bounds and tightness witnesses in the polynomial-algebra framework of Jacinto, Valcarce, and Sangouard (`arXiv:2606.07734v2`):

1. **$N_{\text{CCZ}}(4) = 10$:** No distance-$d \ge 4$ $T$-to-$\text{CCZ}$ protocol exists on $N \le 9$ qubits ($1 \le n \le 63$), matched by the explicit $48T \to 1\,\text{CCZ}$ witness `W1_48T_to_1CCZ_N10_d4` on $N = 10$ qubits.
2. **$N_T(4) \ge 9$:** No distance-$d \ge 4$ $T$-to-$T$ protocol exists on $N \le 8$ qubits ($1 \le n \le 127$), resolving the `55 <= n <= 127` SAT timeout of `arXiv:2606.07734v2`.
3. **Six constructive witnesses (`W1..W6`):** Certify the hyperplane parity split law, `98.817%` collinearity locking in $\mathrm{RM}(3, 7)$, and parity-extension lifting from $(N, d=4, \text{even } n)$ to $(N+1, d=5, \text{odd } n+1)$.

## Limitations

- **$N_T(4) \in \{9, 10\}$ remains open:** Targeted sweeps checked `12,067` unique $r=8$ $Y$-supports (`27,430` shifted) projected from `arXiv:2610.06535v1`, `4,050` standard Plotkin lifts $(g, g \oplus h) \in \mathrm{RM}(4, 8)$, and `15,000` skewed-hyperplane Plotkin lifts (`w0 in 16..24, w1 in 36..48`) with `0` SAT hits, without exhausting $\mathrm{RM}(4, 8)/\mathrm{AGL}(8, 2)$ ($\approx 2^{92}$ orbits).
- **$N_T(5) \in \{10, 11\}$ remains open:** Sweeping `30,166` unique $r=9$ $Y$-supports (`76,650` shifted) with the linear $d \ge 5$ chain-difference rank test found `0` SAT hits, without exhausting $\mathrm{RM}(5, 9)$.
- **Scope:** Fault distances $d \ge 6$ and non-CSS catalytic protocols outside `arXiv:2606.07734v2` were not studied.

## Check It Yourself (`~35s`, Python 3 + `numpy`)

```bash
sh verify-it-yourself/run_checks.sh
python3 verify-it-yourself/verify.py --corrupt
```

- `sh verify-it-yourself/run_checks.sh` verifies `W1..W6`, all `4,194,304` $\mathrm{RM}(2, 6)$ codewords and `912` pointed supports, and all `3,486` $\mathrm{RM}(3, 7)$ orbits, `6,074,355` disjoint pairs, 8-level Schreier-Sims orders summing to $2^{64}$, and `446,208` shifted supports, printing `PASS`.
- `python3 verify-it-yourself/verify.py --corrupt` mutates an entry in memory, prints `FAIL`, and exits `1`.

## Summary of Certified Results

1. **Exact $\mathbb{F}_2$-linear Fredholm reduction:** Any minimal $d \ge 4$ $T$-to-$T$ protocol on $N = r + 1$ qubits ($u \in \mathbb{F}_2^n$, check columns $X \subseteq \mathbb{F}_2^r \setminus \{0\}$) has even completion $Y = X$ (even $n$) or $X \cup \{0\}$ (odd $n$) with $\mathbf{1}_Y \in \mathrm{RM}(r-3, r)^\perp = \mathrm{RM}(r-4, r)$. Distance-4 Eq. (19) requires $u(a) \oplus u(b) \oplus u(a \oplus b) = 0$ on every collinear triple $\{a, b, a \oplus b\} \subseteq X$, so a valid odd-weight $u \in V_4(X)$ exists iff $\mathbf{1}_X \notin \mathrm{Span}_{\mathbb{F}_2}\{x_\alpha|_X, (x_\alpha x_\beta)|_X, e_a \oplus e_b \oplus e_{a \oplus b}\}$.
2. **Proof of $N_{\text{CCZ}}(4) = 10$ ($k=3, r=6$):** Recomputing all $2^{22} = 4,194,304$ codewords of $\mathrm{RM}(2, 6)$ gives `{0: 1, 16: 2604, 24: 291648, 28: 888832, 32: 1828134, 36: 888832, 40: 291648, 48: 2604, 64: 1}` (zero in `[49, 63]`). At weight $64$ ($n=63$), the $651$ collinear triples have $\mathbb{F}_2$-rank `57/63`, forcing $\dim(V_4(X)/L_X) = 0 < 3$. Sweeping all `16` affine seeds for $m \le 6$ (`912` pointed supports) yields `0` SAT hits for $N \le 9$ $T$-to-$\text{CCZ}$ and the $N \le 7$ $T$-to-$T$ control; `W1_48T_to_1CCZ_N10_d4` matches the bound.
3. **$\mathrm{RM}(3, 7)$ orbit exhaustion for $N_T(4) \ge 9$ ($k=1, r=7$):**
   - *Disjointness:* All `3,486` $\mathrm{AGL}(7, 2)$-orbits split into `3,484` distinct `WL2 + T3_ker + pt_f01` signatures; the remaining `2` complement pairs `(2793, 2794)` and `(3390, 3391)` are proved non-isomorphic by pruned $\mathrm{AGL}(7, 2)$ search (`6,074,355` disjoint pairs).
   - *Stabilizer orders & mass:* All `9,087` affine generators are verified in $\mathrm{GL}(7, 2)$ and $f_i$-preserving. An 8-level Schreier-Sims chain on base `(0, 1, 2, 4, 8, 16, 32, 64)` certifies every stabilizer order $s_i$ (including Record `#3485` `anf="a"`, orbit size `254`, stabilizer `82,570,075,176,960`), with $\sum_{i=0}^{3485} |\mathrm{AGL}(7, 2)|/s_i = 2^{64}$.
   - *Shift sweep:* All $3,486 \times 128 = 446,208$ shifted supports (`400,256` with $n \ge 55$) give `0` SAT hits.
4. **Structural laws & `W1..W6`:** For every $d \ge 4$ $T$-to-$T$ protocol and nonzero covector $v$, logical weight splits across $X_v^0, X_v^1$ as $u_0 \equiv 1, u_1 \equiv 0 \pmod 2$. Among `3,127` $\mathrm{RM}(3, 7)$ classes with $|Y| \ge 56$, `3,090 / 3,127 = 98.817%` are collinearity-locked ($\dim(V_4/L)=0$), forcing sparse hyperplane slices (`w0 in 16..18`, verified on `W3..W6`). Parity-extension lifting $G' = \begin{pmatrix} u & 0 \\ u \oplus \mathbf{1}_n & 1 \\ X & 0 \end{pmatrix}$ maps even-$n, d=4$ on $N$ qubits to odd-$(n+1), d=5$ on $N+1$ (`W3->W5`: `52T -> 53T`; `W4->W6`: `64T -> 65T`).

## Prior Work & Credits

- **H. Ramedani Jacinto, X. Valcarce, and N. Sangouard** (`arXiv:2606.07734v2`, [`xvalcarce/compact_distillation`](https://github.com/xvalcarce/compact_distillation) `e9e2a98`); **A. Wills, M.-H. Hsieh, and H. Yamasaki** (`arXiv:2609.30860`, [`AWillsQuantum/generalised_triorthogonal_classification`](https://github.com/AWillsQuantum/generalised_triorthogonal_classification) `3f70a6b`); **S. Jain** (`arXiv:2610.06535v1`, [`shubhamj810/magic-state-factory-repo`](https://github.com/shubhamj810/magic-state-factory-repo) `612937f`); **V. Gillot and P. Langevin** (`http://langevin.univ-tln.fr/project/agl7/data/B-0-3-7.dat`).
- **Verification code (`MIT / AGPL-3.0-or-later`):** [`verify-it-yourself/verify.py`](./verify-it-yourself/verify.py), authored by `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
