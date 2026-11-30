# `magic-state-stabilizer-rank-exponents`: Galois-Quotient Lower Bounds, 135-Fiber Slice Homomorphism & Face-Cat Contractions

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

Standalone Python lower-bound certificates and exact constructive stabilizer decompositions over $\mathbb{Z}[i]$ and $\mathbb{Z}[i, \sqrt{3}]$. Companion Lean 4 formalizations were **merged upstream in [`unitaryfoundation/stabrank #193`](https://github.com/unitaryfoundation/stabrank/pull/193), [`#194`](https://github.com/unitaryfoundation/stabrank/pull/194), and [`#200`](https://github.com/unitaryfoundation/stabrank/pull/200)**.

## Limitations

- **Asymptotic exponents $\alpha_T, \alpha_F$ were not improved:** We do not improve $\alpha_T < 0.3952$ or $\alpha_F < 0.374$ at $m \ge 7$.
- **Unconditional vs. symmetry-restricted bounds:** $\chi(|F\rangle^{\otimes 5,6}) \ge 5$, $\chi(|T\rangle^{\otimes 5,6}) \ge 5$, and $\chi(|\psi_0\rangle^{\otimes 3}) = 4$ are unconditional over the full stabilizer dictionary $D_m$. By contrast, $r_{\text{sym}}(|\mathbb{N}\rangle^{\otimes 6}) = 16$, $\chi_{\text{untwisted-}\mathbb{Z}_4}(|H_3\rangle^{\otimes 4}) \ge 7$, and $R_5(A_4^\Delta; |F\rangle^{\otimes 10}) = 15$ hold only within their stated symmetry or dictionary strata.
- **Unexplored frontier:** Unrestricted $D_m$ for $m \ge 7$ (`|D_7| = 999,492,096`), 5-cover slice extensions to close $5 \le \chi \le 6$ at $m = 5, 6$, twisted phase orbits ($v + i^k g v$) on $|H_3\rangle^{\otimes 4}$, and prime qudits $d \ge 5$ or $\pi/2^k$ ($k \ge 4$) rotations were not exhausted.

## Check It Yourself (`~8.5s`, Python 3 + `numpy`)

```bash
sh verify-it-yourself/run_checks.sh
python3 verify-it-yourself/verify.py --corrupt
```

- `sh verify-it-yourself/run_checks.sh` checks all `10` witnesses in [`object/constructive_witnesses.json`](./object/constructive_witnesses.json) (`60` QlAb terms across all $2^m$ bitstrings, `0` integer residual) and all lower-bound/obstruction certificates from first principles, printing `PASS`.
- `python3 verify-it-yourself/verify.py --corrupt` perturbs an integer coefficient in memory, prints `FAIL`, and exits `1`.

## Summary of Certified Results

1. **Unconditional Rank-4 Exclusion for $|F\rangle^{\otimes 5,6}$ and $|T\rangle^{\otimes 5,6}$ (`~2.1s`):**
   - Partitioning all `1,080` 3-qubit stabilizer states $D_3$ (`[8, 28, 14, 1]` affine flats) into `135` Pauli-Tableau fibers of `8` states shows that slicing any 5-qubit stabilizer state over $u \in \{00, 01, 10, 11\}$ preserves fiber membership and enforces $k(11) = k(00) \oplus k(01) \oplus k(10)$ in $\mathbb{F}_2^3$.
   - Exhausting all `2,372` (`|G_3| = 162`, `qubit_T`) and `2,406` (`|G_3| = 48`, `qubit_H`) symmetry-reduced 4-covers on $u = 00$ leaves `0` completions, proving $\chi(|F\rangle^{\otimes 5,6}) \ge 5$ and $\chi(|T\rangle^{\otimes 5,6}) \ge 5$.
2. **Even-Qubit Slice Rank for $|CS\rangle^{\otimes 3}$:**
   - $P_{000}|CS\rangle^{\otimes 3} = (2|0\rangle + (1+i)|1\rangle)^{\otimes 3} \in \mathbb{Z}[i]^8$ has `0` rank-2/3 decompositions over $D_3$ (`270` $S_3$-pivot roots) and an exact rank-4 decomposition `idx = [0, 7, 568, 624]` with weights `[4, -2+2i, 2+2i, 2-2i]`, proving $\chi(|\psi_0\rangle^{\otimes 3}) = 4$.
3. **Symmetry-Restricted Qutrit, Norrell, and Tetrahedral Obstructions:**
   - *Qutrit $|H_3\rangle^{\otimes 4}$ (untwisted $\mathbb{Z}_4$-cycles):* Across all `132` $g^2$-invariant flats of $\mathbb{F}_3^4$ (`192` $g$-fixed states, `6,960` untwisted pair orbits), projecting modulo $\text{span}(|H_3^+\rangle^{\otimes 4}, |H_3^-\rangle^{\otimes 4})$ yields `max_k3_run = 2 < 3`, `k4_hits = 0`, and `hits_1p4f = 0` across all `144` off-fixed orbits, proving $\chi_{\text{untwisted-}\mathbb{Z}_4}(|H_3\rangle^{\otimes 4}) \ge 7$.
   - *Norrell ($m = 6$, $\tau$-invariant real MILP):* $r_{\text{sym}}(|\mathbb{N}\rangle^{\otimes 6}) = 16$ (`r <= 15` infeasible in $S_0$).
   - *Tetrahedral $A_4^\Delta$ ($m = 10$, `243` words):* $R_5(|F\rangle^{\otimes 10}) = 15$ (`r <= 14` infeasible), orbit split `[1, 1, 1, 12]`.
4. **Face-Cat Contraction & 10 Constructive Witnesses (`W01..W10`):**
   - Since $|\bar{F}\rangle = Z|F\rangle$ under $\sqrt{3} \mapsto -\sqrt{3}$, $|\text{cat}_{2k}(F)\rangle = \frac{1}{2}(|F\rangle^{\otimes 2k} + (Z|F\rangle)^{\otimes 2k})$ drops from $\mathbb{Q}(i, \sqrt{3})$ to $\mathbb{Q}(i)$, giving $\chi(|\text{cat}_6(F)\rangle) = 3 < 6 = \chi(|F\rangle^{\otimes 6})$ and $\chi(|\text{cat}_{10}(F)\rangle) \le 9 < 15$.
   - [`object/constructive_witnesses.json`](./object/constructive_witnesses.json) stores `10` integer-verified witnesses (`60` QlAb terms, `251` block-symmetry orbits): `W01..W02` ($|\text{cat}_4(F)\rangle$, $R=3$), `W03..W04` ($|\text{cat}_6(F)\rangle$, $R=3$ on `(3,3)`, `(2,2,2)`), `W05` ($|\text{cat}_8(F)\rangle$, $R=9$ on `(4,4)`), `W06..W07` ($|\text{cat}_{10}(F)\rangle$, $R=9$ on `(5,5)`, `(2,3,5)`), `W08..W09` (non-product rank-6 $|F\rangle^{\otimes 6}$), and `W10` ($(S_2 \times S_5)$-symmetric rank-9 $|F\rangle^{\otimes 7}$).

## Credits & Code Reuse

[`verify-it-yourself/verify.py`](./verify-it-yourself/verify.py) (`MIT / AGPL-3.0-or-later`) implements 2D Galois splitting, quotient-plane determinant pruning, 135-fiber XOR slice matching, face-cat parity decomposition, and $\tau$-invariant real MILP folding. Upstream ledgers: [`unitaryfoundation/stabrank`](https://github.com/unitaryfoundation/stabrank) (`edde871`, `docs/ledger.json` `sha256: 4e097d4ea559e00ae6701287bdc1372ce8be923d901ffabf8bff785585b1c3ad`) and [`kuyanov/stabzoo`](https://github.com/kuyanov/stabzoo) (`b56ae82`). Package by `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
