# Tensor Hypercontraction (`THCFactorization`) Verified Lean 4 Solution

## Scope and Limitations

- **Status:** Open upstream pull requests on [`google-deepmind/formal-quantum-computation`](https://github.com/google-deepmind/formal-quantum-computation):
  - Solution PR (`base = discoveries`): [`#11`](https://github.com/google-deepmind/formal-quantum-computation/pull/11) (`cla/google: SUCCESS`).
  - Standalone 2-line spec workaround PR (`base = main`): [`#10`](https://github.com/google-deepmind/formal-quantum-computation/pull/10) (`cla/google: SUCCESS`).
  - Upstream Lean 4 comparator bug report: [`leanprover/lean4#16909`](https://github.com/leanprover/lean4/issues/16909).
- **`T`-count vs. Lee et al. (2021) Table III:** At Lee et al.'s FeMoco ranks (`M = 350` Reiher, `M = 450` Li), this exact zero-synthesis-error circuit uses **`50,100 T/step` (`1.137x` Lee `44,063`)** and **`79,792 T/step` (`1.177x` Lee `67,821`)**. It does **not** beat `1.00x` Lee in raw `T` count. Part of that gap (`+1,696 T` Reiher, `+2,400 T` Li) comes from the exact unshifted `2 * pi * k / 2^beth` grid required by `givensLeaf` under universal `forall epsSynth > 0`, rather than Lee et al.'s half-LSB-shifted `beth - 2` approximation.
- **Qubit convention:** `thcTotalLogicalQubits` excludes the QPE control register (~16-20 qubits), as defined in `QuantumComputationSpecs/Primitives/THCFactorization.lean`. Adding `+20` QPE control qubits gives `1,914 Q` (Reiher) and `2,092 Q` (Li), still `-228 Q` and `-104 Q` below Lee et al. (`2,142 Q` and `2,196 Q`).
- **Prior independent solution (`#6`):** Marlon Moenius (`@doubleMcyber`) previously reported an independent Comparator-accepted `THCFactorization` solution in [`#6`](https://github.com/google-deepmind/formal-quantum-computation/issues/6) with `2^g` alias padding: initially `57,708` / `95,308 T/step`, `6,107` / `11,473` logical qubits (`1.40x` / `1.81x` Lee total `T`), and updated in `#6` comment #2 to `42,684` / `66,728 T/step`, `9,287` / `14,753` logical qubits (`1.03x` / `1.27x` Lee total `T`). Our solution occupies a different spacetime point: eliminating `2^g` alias padding via flat-index 1-step phase-gradient amplitude amplification (`Prepare.lean`) yields **`1,894` / `2,072` logical qubits** and `50,100` / `79,792 T/step` (`Q * T = 1.005x` / `1.110x` Lee).
- **Offline `verify.py` scope vs. full Lean 4 kernel check:** Local `python3 verify.py` checks `SHA256SUMS`, static Lean source hygiene (`8` modules, `25,304` LOC, `0 sorry`, `0` custom axioms, `0 native_decide`), and runs `thc_oracle.py` (exact matrix checks on `N = 2, M = 3` and `N = 4, M = 6` + resource parity + `--corrupt` negative control). Full Lean `v4.35.0` kernel compilation (`0 TOFF` proved in `thc_t_cost`) and native Linux `bwrap` `lake comparator` verification require a `formal-quantum-computation` Mathlib/Physlib workspace and are recorded in the public Ubuntu CI runs below.

## FeMoco Resource Numbers (Lean `#eval`, `epsQPE = 1e-3` Ha)

| Benchmark (`THCFactorization.lean` worked example) | Logical Qubits (`thcTotalLogicalQubits`) | Lee et al. (2021) Qubits (incl. QPE ctrl) | `T` / Walk Step | Lee et al. `T` / Step | `Q * T` Ratio vs. Lee (`+20 Q` QPE) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| Reiher FeMoco (`N=54, eta=54, M=350, aleph=10, beth=16, lamMax=306.3`) | **`1,894`** (`-248`) | `2,142` | `50,100` (`1.137x`) | `44,063` | `1.005x` (`1.016x`) |
| Li FeMoco (`N=76, eta=113, M=450, aleph=10, beth=20, lamMax=1201.5`) | **`2,072`** (`-124`) | `2,196` | `79,792` (`1.177x`) | `67,821` | `1.110x` (`1.121x`) |

## Native Linux `bwrap` Verification (Standard Ubuntu GitHub Actions)

- **Run A (unmodified upstream `discoveries` spec export, same-module overlay, native `bwrap`, no `--inadvisably-no-sandbox`):** [`actions/runs/46548145791`](https://github.com/mizopl/formal-quantum-computation/actions/runs/46548145791)
  - Cold `lake build --wfail`: `rc = 0` (`4m 23s`, peak RSS `2.35 GB`, `0` warnings).
  - `scripts/check_all_imported.sh`, `lake test`, and `lake exe runLinter` (`8/8` modules): `rc = 0`.
  - Native `bwrap` `lake comparator`: `rc = 0` (`3m 23s`, peak RSS `3.37 GB`, `Your solution is okay!`).
- **Run B (bare cross-module `lake comparator`, native `bwrap`, with `#10`'s two `by omega` fixes applied):** [`actions/runs/46550708649`](https://github.com/mizopl/formal-quantum-computation/actions/runs/46550708649)
  - Bare `lake comparator --config=QuantumComputationSpecs/ChallengeJsons/Primitives/THCFactorization.json`: `rc = 0` (`2m 47s`, `Lean default kernel accepts the solution. Your solution is okay!`).
- `#print axioms` on `thc_correctness` and `thc_t_cost`: strictly `[propext, Classical.choice, Quot.sound]`.

## Quick Local Check

```sh
python3 verify.py            # SHA256SUMS + static Lean audit + exact small-system oracle (< 1 s)
python3 verify.py --corrupt  # negative control (must exit 1)
```

## Module Layout (`lean_src/`, `25,304` LOC, Apache 2.0)

- `QuantumComputationDiscoveries/Primitives/THCFactorization.lean` (`358` LOC)
- `Solution/AncillaUtils.lean` (`1,754` LOC), `Arithmetic.lean` (`2,121` LOC), `Fermions.lean` (`1,588` LOC), `QROAM.lean` (`4,278` LOC), `Select.lean` (`7,262` LOC), `Prepare.lean` (`5,147` LOC), `Assembly.lean` (`2,796` LOC)
- `QuantumComputationSpecs/ChallengeJsons/Primitives/THCFactorization.json`

## Credits

Specification by Google DeepMind ([`google-deepmind/formal-quantum-computation`](https://github.com/google-deepmind/formal-quantum-computation)). Quantum chemistry references: Lee et al. (*PRX Quantum* 2, 030305, 2021), von Burg et al. (*Phys. Rev. Res.* 3, 033055, 2021), Berry et al. (*Quantum* 3, 208, 2019), Gidney (*Quantum* 2, 74, 2018), and Jones (*Phys. Rev. A* 87, 022328, 2013).
