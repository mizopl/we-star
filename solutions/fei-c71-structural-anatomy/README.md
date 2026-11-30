# Structural Anatomy of the $n = 18$ FEI Record ($C_{71}$), Fourier Homotopy & Hod (2017) `g_5` Limit (`fei-c71-structural-anatomy`)

Standalone offline verifier [`verify_fei_c71.py`](./verify_fei_c71.py) accompanying [Field Notes #006](../../news/2026-11-22_field_notes_fei_c71_paley9_homotopy_and_dead_ends.md). It checks four exact algebraic and numerical claims on the Fourier-Entropy-Influence (FEI) constant $C(f) = H(\hat{f}^2) / (I(f) - 1)$ for balanced Boolean functions.

## Limitations

- **Negative result:** This package does **not** beat the `n = 18` `[Num2026]` FEI lower-bound record (`Zenodo 21497769`) and does **not** resolve the Fourier-Entropy-Influence conjecture.
- **Scope:** It verifies an exact algebraic decomposition of `[Num2026]`, a continuous homotopy surrogate agreeing with it, an 80-digit evaluation of Hod's (2017) iterated $g_5$ limit, and a small $n = 8$ monotone example.

## Check It Yourself (`< 2s`, Zero Network)

Dependencies: Python 3 with `numpy` and `mpmath`.

```sh
python3 verify_fei_c71.py
python3 verify_fei_c71.py --corrupt   # flips 1 bit in Paley(9) core; prints [FAIL] and exits 1
```

Expected final line: `ALL FIELD NOTE #006 CHECKS PASSED.`

## Four Verified Items in `verify_fei_c71.py`

1. **`n = 18` `[Num2026]` record (`Zenodo 21497769`) as a $\mathrm{Paley}(9) = K_3 \mathbin{\square} K_3$ $3 \times 3$ Permanent / Konig cross-seam:**
   - On the 9-variable $3 \times 3$ grid, the `6` permutation transversals ($|A| = 247$ TRUE) and `6` row/column lines ($|B| = 247$ FALSE) leave `18` gap states paired into `9` isolated Konig edges, each driven by one of `9` disjoint host variables.
   - Verifies balance, monotonicity, exact influence $I = 261/128$, `100.00%` Jensen saturation on core degrees 1 (`9 x 114/512`) and 2 (`36 x 44/512`), and agreement within `1e-70` (80-digit interval arithmetic) between the $O(k 2^k)$ disjoint-host WHT and full $2^{18}$ integer FWHT.
2. **Smooth continuous Fourier homotopy surrogate:**
   - Evaluates $C_{\text{smooth}}$ on the ternary core (`-1, +1` on core, `0` on the `18` Konig-edge cells), verifying `< 1e-9` agreement with `[Num2026]` and exact origin value $C_{\text{smooth}}(0) = 4.0$ at $f = 0$.
3. **80-digit `mpmath` check of Hod (2017) Open Problem #2 (`g_5`):**
   - Evaluates $g_5(x) = (\neg x_4) \lor (x_2 \land ((\neg x_0) \lor (x_3 \land x_1)))$ at $p^* = \phi^{-1}$ (`|p_fp - p*| < 1e-75`) with $T'(p^*) = 11 - 5\sqrt{5} \approx -0.1803398875$, and iterates exact $p$-biased distributions from uniform leaves ($p_0 = 1/2$, `d = 120`) to verify $\lim_{d \to \infty} H(g_5^{(d)}) / I(g_5^{(d)}) = 6.4514260879481428837863\dots$ (`<` Hod read-once `6.4547837`).
4. **`n = 8` shared-variable monotone cascade:**
   - Verifies an 8-variable balanced monotone function (7-variable core + host group `[50, 51]`), confirming $I = 53/32$ and $C = 6.363969446288165\dots$ (`+0.016902` over the `2x2` grid `6.3470674987`).

## Credits

`[Num2026]` (`Zenodo 21497769`); Rani Hod (2017), Open Problem #2 (`g_5`); verifier by `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
