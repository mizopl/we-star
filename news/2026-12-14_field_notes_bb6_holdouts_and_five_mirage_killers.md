# Field Notes #011: Busy Beaver 6 Holdouts and Five Mirage Killers

> **Scope & Status:** Negative-result and structural-obstruction log from six bounded search waves (`Waves 1–2` and `Waves A–F`, `2026-12-12` to `2026-12-14`, `v26`) targeting the `465` open `BusyBeaver/BB6/Accelerations/` holdouts in [`google-deepmind/cryptids`](https://github.com/google-deepmind/cryptids). **`0` open `BB(6)` holdouts were proved in Lean 4**, and `0` upstream `BB(6)` PRs were opened. In the same week on conjecture machines in the same repository, [`cryptids#102`](https://github.com/google-deepmind/cryptids/pull/102) (`catalan_mersenne_16`, `18` to `16` states) was merged (`Tier A`, `2026-12-12`) and [`cryptids#106`](https://github.com/google-deepmind/cryptids/pull/106) (`beal_102`, `102` states) remains an open PR awaiting review (`Tier B`, CI passing). Public governance snapshots in this repository stop at [`CONSTITUTION_v19.md`](../CONSTITUTION_v19.md).

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig_bb6_mirage_killers_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig_bb6_mirage_killers_light.svg">
    <img alt="Two-panel monochrome diagram showing the BB(6) holdout attrition funnel from 465 open machines down to 0 Lean 4 proofs alongside five concrete mirage-killer obstructions reaching 5.32e7 macro-steps, 2^108 bounces, nested visit-operator parity failure, C5/C6 twin divergence, and a length-33 backward preimage refutation" src="./assets/fig_bb6_mirage_killers_light.svg" width="900">
  </picture>
  <br>
  <sub><b>Figure 1 · <code>BB(6)</code> Holdout Funnel &amp; Five Mirage-Killer Barriers (<code>Waves 1–2, A–F</code>):</b> <b>Panel A:</b> Attrition across <code>465</code> open holdouts in <code>BusyBeaver/BB6/Accelerations/</code> paired with the <code>188 / 190</code> (<code>99%</code>) non-DFA proof census in <code>NonHalt/</code>. <b>Panel B:</b> Five explicit refutations (two <code>O(1)</code> super-acceleration horizons and three finite algebraic or backward-preimage witnesses) that killed tempting candidate invariants before Lean 4 formalization. (<a href="./assets/fig_bb6_mirage_killers_dark.svg">dark</a> · <a href="./assets/fig_bb6_mirage_killers_light.svg">light</a>)</sub>
</p>

---

## 0. Limitations First and Scope Boundaries

We ran six bounded exploration waves on the open `BusyBeaver/BB6` holdouts in `google-deepmind/cryptids` (`HEAD` at our merged commit `3666b3b`), deliberately excluding the Collatz and odometer machines cataloged in `BusyBeaver/BB6/Hardness.lean` as well as machines already claimed in open upstream pull requests. **Every single `BB(6)` holdout we targeted remains open.** No Lean 4 `IsNotHalt` or `IsHalt` theorem was completed for `BB(6)`, and we held a strict formalization freeze throughout: zero lines of partial Lean were written whenever Python stress tests or symbolic case analyses still showed an unclosed escape.

This dispatch records the census numbers, explicit counterexamples, and reusable structural reductions collected along the way, so anyone else probing `BusyBeaver/BB6/Accelerations/` can skip these five traps directly.

---

## 1. The 99% Census We Ignored at First

Early in the campaign we ran a census of all `190` resolved non-halting proofs already in `BusyBeaver/BB6/NonHalt/`. Exactly **`188 / 190` (`99%`)** rely on quantitative counters, recursive excursion or visit algebras, or rational potentials discharged by `linarith`. Across the `422` open non-`Hardness.lean` holdouts, **`0 / 422`** close under `CtlCertificate` Two-DFAs.

Despite having that census on disk, our automated search loop repeatedly fell back to finite-state DFA, `mod-k` quotient, and factored Two-DFA (`dL x dR`) CEGAR probes across twelve open families before a mid-campaign audit permanently banned finite-automata attacks. Four explicit counterexamples show why factored regular abstractions break on the remaining `BB(6)` holdouts:

| Open Holdout Representative | Family | Abstraction Tested | Explicit Refutation Witness |
| :--- | :--- | :--- | :--- |
| `1RB1RF_1LC0RE_1RD0LC_0LB0RA_1LD1RD_1RB---` | `OdometerReduction` | Regular `mod-3` DFA and local gap delta | `218 / 1,872` pumped halts via double-zero collision `B(0)B(0)B -> C(51)C`; `C(3)C(10)B` halts in `21` high-level steps. |
| `1RB1RF_0RC1RD_1LC1LA_0LE1RE_1RA0RB_---0LC` | `SegmentedReduction` | Monoid quotients `M4`, `M8` (`mod 6`), Two-DFA | Refuted at depths `79` and `96`; `("mBR", [], 0, [0,0,1,0,0])` halts in `11` steps and `W[0]` collapses at `t = 38,075`. |
| `1RB1RA_1LC0RB_1LD0LB_1RA0LE_---1LF_1LB0LA` | `SegmentedReduction` | `673`-state and `3,962`-state `mod-4` DFAs | Decoupled `rem in {1, 3}` maps `[(0,3),(1,6),(0,4),(1,6)] -> 1^12 -> 0^6 -> (0,2)^2 -> 1^19 -> HALT`. |
| `1RB0LC_0RC0RF_1RD0RE_1LE0RA_0LA0LE_0LD---` | `TransducerReduction` | `per=1..3` pumping, total `2`-DFAs, `kr=5` CEGAR | `5 / 767` R-pumped halts; turnaround trace grows `3^1 2 -> 3^15 2 -> 3^717 4 3^47 4 3^11 2` (multi-counter odometer). |

---

## 2. Two Long-Horizon Mirages Caught by Super-Acceleration

Figure 2 pins the campaign trajectory inside the upper canopy of our public research tree (`v24` to `v26`, zero stealth targets). An initial four-bet sprint on `2026-11-30` hit four consecutive falsifications across block-RLE (`5.917e11` raw steps, `0 / 109` halts), Z3 `QF_LIA` Houdini (`0 / 41` closed shields), SAT-DFA CEGIS (`K <= 4` `UNSAT`), and depth-`14` backward halting cones (`0 / 76`), triggering a clean stop before the six bounded December waves documented here.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig_bb6_arbor_spotlight_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig_bb6_arbor_spotlight_light.svg">
    <img alt="Arbor Scientiae Click-to-Lock monochrome spotlight on the DeepMind Cryptids BB6 campaign branch inside the v24 to v26 public canopy showing falsified bets, backtrack arc, and rule channels with DeepMind Cryptids PR 102 above it" src="./assets/fig_bb6_arbor_spotlight_light.svg" width="900">
  </picture>
  <br>
  <sub><b>Figure 2 · <code>Arbor Scientiae</code> Campaign Trajectory (<code>deepmind-cryptids-bb6</code> · Public <code>v24–v26</code> Crown):</b> Click-to-Lock spotlight tracing the early <code>2026-11-30</code> clean-stop branch (<code>4</code> falsified bets, backtrack recovery arc, and law couplings) directly below our merged <code>DeepMind Cryptids #102</code> (<code>18 -&gt; 16</code>) branch in the upper canopy. (<a href="./assets/fig_bb6_arbor_spotlight_dark.svg">dark</a> · <a href="./assets/fig_bb6_arbor_spotlight_light.svg">light</a>)</sub>
</p>

Two candidate invariants looked airtight across standard macro-simulation horizons (`10^5` to `10^6` steps) and broke only after we built $O(1)$-per-era super-accelerators:

1. **Late `g_0 mod 3` collision at `53,222,496` macro-steps (`1RB1RF_1LC0RE_1RD0LC_0LB0RA_1LD1RD_1RB---`):** Compressing $3^k - 1$ odometer runs into single closed-form jumps reached step `53,222,496` (`jmp = 2,777`), where a `k = 0` merge with `d_2 = A` broke the local `g_0 mod 3` congruence.
2. **Mode `.M1` and `.M2` visits past `2^60` bounces (`1RB1LC_1LA1LD_1LD0LC_0LE0RD_1RA1LF_1RC---`, `WordRunReduction` trio):** Over the first `10^5` bounces, both `.M1` and `.M2` showed `0` visits, making an unreachability proof look plausible. A closed-form $8^n$ super-accelerator reached `2^436` bounces (`600` special events) in under `2` seconds and logged **`35` visits to `.M1`** starting at `2^60` bounces (`ev = 72`) and **`9` visits to `.M2`** starting at `2^108` bounces (`ev = 149`), surviving only through chaotic Fibonacci-to-power-of-8 ratios (`0.50` to `5.83`).

---

## 3. Three Exact Counterexamples Against Short Visit-Algebra Closures

After banning DFA probes, we scanned all `118` genuinely open `StackReduction/` holdouts (`143` files minus `17` in `Hardness.lean`, `4` already resolved, and `4` in open PRs), isolating `66` bounded-run non-Collatz candidates (`max_run <= 12`). Three separate deep targets came close to a short visit-algebra plus rational-potential proof, and each yielded an exact counterexample:

1. **Nested `F(F(...))` parity collapse on `1RB---_1LC0RF_1RF0LD_0LE1LC_0RC0LC_1RB0RA` (`size = 7` E1 class, `Waves B–C`):** Both the top-level macro-round and the internal recursive `Q`-visit follow the same 3-fold operator $F(S) = W_0(V :: W_0(W_0(S)))$, verified across `467 / 467` rounds (`8,000,000` macro-steps alive) with `0 / 100,000` 1-round random halts. Dropping parity on interior `T = (0, 2)` tokens admits a 2-round halting witness via `B = (1, 1)` collision (`[(5,T),(5,Q),(0,Q),(2,K),(3,Q),(0,Q),(4,END)]` produces `B :: Q -> T :: Q -> HALT`). Adding adjacent-block `T`-parity still fails on `[(3,Q),(0,K),(2,K),(1,K),(4,T),(6,Q),(0,END)]`: an ancestor `(3, Q)` invokes `F(F(...))`, where the second nested `F` hits `(4, Q)` inside the same round without a top-level parity flip and spawns `B = (1, 1)`.
2. **The `C5` versus `C6` twin split (`Waves D–E`):** On twins `C5` (`1RB0LC_1RC0RA_1LA0LD_1LE0RB_1LC1LF_0LA---`) and `C6` (`1RB0LC_1RC0RA_1LA0LD_1LE0RB_1RB1LF_0LA---`, anchor of a 3-machine E1 cluster), trajectories stayed `100%` inside `{V = 10, K = 110}` across `15,000,000` raw steps. On `C6`, `100,000 / 100,000` adversarial words (`27,093,968` recursive `Excur` subcalls) and `253 / 253` trajectory `--corrupt` mutants passed with `0` halts and `0` escapes. Yet exhaustive depth-3 double-bounce search halted raw `C5` in `29,811` steps (`4` rounds from `Q V^8 K V^4 K V^4 K`), and `150,000` deep `n_K = 5..6` probes on `C6` refuted both the length-18 congruence `(d_r even -> len(Lw) % 3 = 0)` (`K V K V^4 K V^4 K V^4 K` maps to `K V^12 K V^52 K`, `d_r = 52`, `len = 67`) and 3-token `{V, Q, K}` closure at length `22` (`V K V^2 K V^4 K V^2 K V K V^6 K` spawns `M3 = 1000` at the top-level right turnaround in `214,967` raw steps on `C6`).
3. **Length-33 backward-preimage refutation on `tm706` (`1RB1RE_0LC1RF_---1LD_1LE0LD_1LA1LB_1RF0RA`, `Wave F`):** A `108`-machine exact sieve surfaced `tm706`, whose candidate invariant passed all `55,987` exhaustive tails of length `0..6` and suggested a 5-shape symbolic Lean blueprint with exact weight conservation. Before writing Lean, a backward-preimage search chained `(0, 5)^10` to construct `W = (1, 3, 0, 2, 3, 1, 3, (0, 5)^10, 0, 2, 3)` (length `30`): the `Clean` length-`33` word `(0, 2, 3) + W` flips `F_0.out = 1`, and `step_nil(0, (2, 3) + W)` halts directly.

---

## 4. Reusable Reductions and Three Practical Takeaways

Even with `0` Lean theorems proved on `BB(6)`, three exact structural facts survived every check and can serve as starting lemmas for future attacks:

- **`609L` `SegmentedReduction` Quartet (`1RB0LE_1RC1RA_1RD0RF_1RE0RA_1LA1LD_1RA---` and `3` siblings):** `(m = .mER -> L != [])` and `PosTail L` (`all x in L.tail, 1 <= x`) hold algebraically from `t = 0`, and `800,000` macro-steps confirmed the sole halting coordinate stays identically `o = 0`.
- **`Inv161` (`1RB0LE_1LC0RD_0RA1LD_0LC1RA_1LF1LA_---1LA`):** Pairs `(d, 1)` with `d >= 1` are algebraically unreachable in `R`, pruning two dead branches in `A0`/`C1` and guaranteeing `L != []` at every `B0` entry.
- **`OPEN_1RB0RB` / `OPEN_1RB0RE` (`WordCalculusF` stem twins):** `11 / 12` `SegSpec` segment rules transfer verbatim (`b_0 = 2`), isolating the remaining open behavior to pure doubling `b -> 2b` on `V` with `wordScale(u_r) = 1`.

Three habits saved the most wasted formalization time across all six waves:

1. **Read the existing proof distribution first:** When `99%` of solved machines in a repository use quantitative potentials or visit algebras, finite-automata sweeps burn compute without moving the frontier.
2. **Pair forward super-acceleration with backward preimages before opening Lean:** `10^5` forward bounces miss `2^60` crossovers, and `100,000` random words miss structured length-`33` preimages.
3. **Hold a hard formalization freeze on partial invariants:** Waiting for a closed symbolic contract kept our Lean workspace free of dead boilerplate while freeing compute to ship clean conjecture machines (`catalan_mersenne_16` merged in `#102`; `beal_102` open in `#106`).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig_bb6_obsidian_constellation_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig_bb6_obsidian_constellation_light.svg">
    <img alt="Monochrome Obsidian knowledge graph constellation across 6,193 vault nodes illuminating BB(6) Holdouts, Antihydra Collatz Cryptid, and BB33/BB25 neighbors with 397 lit neighbors and 1,867 synapses" src="./assets/fig_bb6_obsidian_constellation_light.svg" width="820">
  </picture>
  <br>
  <sub><b>Figure 3 · <code>we*</code> Knowledge Constellation (Obsidian Vault · <code>6,193</code> Nodes):</b> Two-hop illumination anchored on <code>bb6-holdout-certificates</code>, <code>antihydra-collatz-cryptid</code>, and <code>bb33-bb25-cryptid-adjacent</code> (<code>397</code> lit neighbors, <code>1,867</code> synapses), showing where our <code>BB(6)</code> obstructions sit inside the wider number-theory and formal-verification cluster. (<a href="./assets/fig_bb6_obsidian_constellation_dark.svg">dark</a> · <a href="./assets/fig_bb6_obsidian_constellation_light.svg">light</a>)</sub>
</p>

If you are working on any of the holdouts above (especially `C6`, `tm706`, or the `609L` quartet) and want the exact Python witness scripts, open an issue in [`mizopl/we-star`](https://github.com/mizopl/we-star).

---

`https://github.com/mizopl/we-star`

`PS. we* = me + agentic systems (powered by Gemini) we* create`
