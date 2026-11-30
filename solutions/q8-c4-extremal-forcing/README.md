# `q8-c4-extremal-forcing`: Lean 4 Empty-Square Forcing, Case 5A Replay & 10-Witness Atlas for $\operatorname{ex}(Q_8, C_4) \in \{682, 683\}$

- **Status:** The Lean 4 forcing lemmas and 10-witness atlas were **merged upstream in [`lisresearchgroup/math-rsi#61`](https://github.com/lisresearchgroup/math-rsi/pull/61)**. The main question $\operatorname{ex}(Q_8, C_4) \in \{682, 683\}$ remains **open**.
- **Verifier & Lean 4:** [`verify.py`](./verify.py) (Python `>= 3.10`, `~0.1 s`; `--corrupt` exits `1`) and [`Q8EmptySquareForcing.lean`](./Q8EmptySquareForcing.lean) (Lean `4.36.0`, `6` axiom-checked theorems + `q8_convexity_identity`, `[propext, Classical.choice, Quot.sound]`, `0 sorryAx`, zero `native_decide`, zero external dependencies). Companion note: [Field Notes #007](../../news/2026-11-23_field_notes_ongoing_campaigns.md).

## Limitations

1. **Main problem remains open:** We neither constructed a $683$-edge $C_4$-free subgraph of $Q_8$ nor proved $\operatorname{ex}(Q_8, C_4) \le 682$ (Erdos #86, $n = 8$).
2. **Upstream priority (`lisresearchgroup/math-rsi` `3880f52a`):** Lower bound $\ge 682$ is due to Marinari-Parisi-Ritort (1995), Minamoto (`arXiv:2603.29127v5`, $g(8)=682$), and `math-rsi` (`seed1..seed4`); upper bound $\le 683$ (`B684_EXCLUSION.md`), the empty-square identity (`ASTRA_主证明合订.md` Lemma 6), and the stronger `>= 5 toggles` / `|delta| >= 7` (`>= 3` deletions, `>= 4` additions) odd-682 exclusions (`configs/q8.json`) already appear in `math-rsi`. We do not claim priority or replay `|delta| >= 7`; we provide an independent Lean 4 formalization, a paper reduction to Case 5A, a machine-checked 14-orbit Case 5A replay, and 10 pinned witnesses.
3. **Formal scope:** `Q8EmptySquareForcing.lean` works on the abstract structure `C4FreeCounts` (double-counting fields `h_tot`, `h_inc`, `h_wedge` assumed as axioms of the structure). Parity, `r = 0`, `|delta| = 3`, and Case 5A reduction are paper proofs; `verify.py` machine-checks the Degree-Blocking Identity on odd witnesses and the 14-orbit / 31-triple Case 5A elimination. Section 3 notes are unverified exploratory logs, not certified bounds.

## 1. Formal & Algebraic Results

### A. Lean 4 Empty-Square Forcing (`Q8EmptySquareForcing.lean`)

With $m = |E(H)|$, $S_n = \binom{n}{2}2^{n-2}$, $W = \sum_v \binom{\deg(v)}{2}$, square counts $(n_0, n_1, n_2^{\text{opp}}, n_2^{\text{adj}}, n_3)$, $\operatorname{vDefect}(d) = \binom{d}{2} + 15 - 5d \ge 0$, and $\Delta_{\text{deg}} = \sum_v \operatorname{vDefect}(\deg(v))$:
- `empty_square_forcing_identity`, `q8_convexity_identity`: $n_2^{\text{opp}} + S_n + W = n_0 + (n - 1)m$ and $W + 3840 = 10m + \Delta_{\text{deg}}$.
- `q8_683_forces_empty_square`, `q8_ge684_forces_empty_squares`: $m = 683 \implies n_0 = 1 + n_2^{\text{opp}} + \Delta_{\text{deg}} \ge 1$; $m \ge 684 \implies n_0 \ge 4$.
- `q8_odd_square_upper_682`: $n_0 = n_2^{\text{opp}} = 0 \implies m \le 682$ (for any $n_2^{\text{adj}}$).
- `q8_682_odd_square_forces_defect_2`, `q8_682_deg56_forces_n2_opp_ge_2`: Every odd-square `682` has $\Delta_{\text{deg}} = 2$ ($W = 2982$); every $\{5^{172}, 6^{84}\}$ `682` ($W = 2980$) has $n_2^{\text{opp}} = 2 + n_0 \ge 2$.

### B. Degree-Blocking Identity & 14-Orbit Case 5A Check (`verify.py`)

Every odd-square subgraph lies in $\mathcal{O}_8 = \{x_{\text{ref}} \oplus d_1(\phi)\}$ with even $|E(H_0)| \le 682$. Writing a $683$-edge $C_4$-free graph as $H = H_0 \oplus \delta$ (`a = |A|` added, `r = |R|` removed, `|delta| = a + r`): `|delta|` is odd with `a >= r + 1`, and `r = 0` is impossible (forces $n_0 = 0$).
- **Degree-Blocking Identity & `|delta| >= 5`:** For any $e = (u, v) \notin H_0 \in \mathcal{O}_8$, summing incident $H_0$-edges across the $7$ squares on $e$ gives $\deg_{H_0}(u) + \deg_{H_0}(v) = 7 + b_{H_0}(e) - q_{\text{opp}}(e) \le 7 + b_{H_0}(e)$ (checked on odd witnesses by `verify.py`). For $(a, r) = (2, 1)$ (`|E(H_0)| = 682`), each $e_i \in A$ has $b_{H_0}(e_i) \le 1$, so $\deg(u_i) + \deg(v_i) \le 8$; since $\deg \ge 4$ and $|D_4| \le 2$, $e_1 = e_2$, contradiction. Hence `|delta| >= 5`.
- **Case 5A (`0.004 s`):** For minimal `|delta| = 5`, $(a, r) = (3, 2)$, `|E(H_0)| = 682`, each $e_i \in A$ hits `s(e_i) in {1, 2}` squares through $R = \{f_1, f_2\}$, constraining endpoints to $D_4$ and forcing 3-squares into $H_0$ without $C_4$s or `|delta cap star(v)| >= 5`. Fixing $f_1 = (0, 1)$, $\operatorname{Stab}_{\operatorname{Aut}(Q_8)}(f_1)$ splits the `1,023` choices of $f_2$ into `14` orbits; `verify.py` checks all `31` candidate triples across all `14` orbits and finds `0` survivors.

## 2. Verified 10-Witness Atlas (`atlas/*.edges`)

All 10 files are verified by `verify.py` (`C4 = 0`, inclusion-maximal `min_x7 >= 1`, exact invariants, SHA-256):

| Witness (`atlas/`) | `|E|` | Odd | Degrees | `(n0,n1,n2o+n2a,n3)` | `W (+D)` | `x7`/`|d|>=` | SHA-256 (12) |
| :--- | ---: | :-: | :--- | :--- | :---: | :---: | :--- |
| `q8_682_odd_x7min1_pivot_bridge.edges` | 682 | Y | `{4^2,5^168,6^86}` | `(0,301,0+0,1491)` | `2982(+2)` | `1`/`>=0` | `e08abf55234d` |
| `q8_682_odd_deg7_vertex.edges` | 682 | Y | `{4^1,5^171,6^83,7^1}` | `(0,301,0+0,1491)` | `2982(+2)` | `3`/`>=0` | `eb026494fedc` |
| `q8_682_deg56_zero_defect_n2o2_n2a10.edges` | 682 | N | `{5^172,6^84}` | `(0,295,2+10,1485)` | `2980(+0)` | `1`/`>=2` | `31b3bdf85cfb` |
| `q8_682_deg41_nonodd_n2o1_n2a11.edges` | 682 | N | `{4^1,5^170,6^85}` | `(0,295,1+11,1485)` | `2981(+1)` | `1`/`>=2` | `d9f494b089a6` |
| `q8_682_deg42_nonodd_n2o0_n2a12.edges` | 682 | N | `{4^2,5^168,6^86}` | `(0,295,0+12,1485)` | `2982(+2)` | `1`/`>=2` | `133531616e98` |
| `q8_681_maximal_blocked_empty_sq_n0_1.edges` | 681 | N | `{4^4,5^166,6^86}` | `(1,295,2+14,1480)` | `2974(+4)` | `1`/`>=3` | `0af374579266` |
| `q8_680_maximal_blocked_n0_2_n2a_24.edges` | 680 | N | `{4^6,5^164,6^86}` | `(2,291,4+24,1471)` | `2966(+6)` | `1`/`>=5` | `a9a21b8bf56f` |
| `q8_678_maximal_blocked_n0_5_n2a_21.edges` | 678 | N | `{4^10,5^161,6^84,7^1}` | `(5,293,8+21,1465)` | `2951(+11)` | `1`/`>=5` | `0068718824c4` |
| `q8_678_maximal_high_n2a_78_n0_0.edges` | 678 | N | `{4^8,5^164,6^84}` | `(0,273,6+78,1435)` | `2948(+8)` | `1`/`>=12` | `7e5ad9fb2310` |
| `q8_675_maximal_phantom_n0_4_n2a_94.edges` | 675 | N | `{4^11,5^165,6^79,7^1}` | `(4,265,15+94,1414)` | `2922(+12)` | `1`/`>=17` | `6e484827d543` |

## 3. Exploratory Notes (Unverified Logs, Not Certified Bounds)

In [Field Notes #007](../../news/2026-11-23_field_notes_ongoing_campaigns.md), finite-pool $Q_4/Q_5$ LP+PSD diagnostics moved from `683.5770` to `683.1809` (`26,648` masks), while `m = 683` remained feasible with `Q_3` RLT cuts (`31,571+` masks). Parallel tempering, $\operatorname{Aut}(Q_7)$-gluing ($\operatorname{ex}(Q_8, C_4) = \max_{G_0, G_1 \subseteq Q_7}(|E(G_0)|+|E(G_1)|+128-\nu(G_0 \cap G_1))$), and symmetry MILPs found no `683`-edge witness.

## 4. Reproduce Offline

```bash
env -i PATH=/opt/homebrew/bin:/usr/bin:/bin python3 verify.py
env -i PATH=/opt/homebrew/bin:/usr/bin:/bin python3 verify.py --corrupt   # exits 1
shasum -a 256 -c SHA256SUMS
lean Q8EmptySquareForcing.lean
```
