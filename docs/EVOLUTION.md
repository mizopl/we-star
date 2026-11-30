# How `we-star` Evolved (`v1` to `v25`)

This note bridges the frozen October 2026 archive in [`Evolved_Agent_Wiki/`](../Evolved_Agent_Wiki/) (`v9` to `v17`) with how `we-star` works today (`v25`). Each major change came from a specific failure we hit in real runs, not from theory.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../assets/arbor_v25_canopy_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="../assets/arbor_v25_canopy_light.svg">
    <img alt="we-star evolution tree from v1 to v25" src="../assets/arbor_v25_canopy_light.svg" width="800">
  </picture>
</p>

## 1. Foundations (`v1` to `v12`, Jul to Oct 2026)

- **What broke:** Early agent runs forgot dead ends across sessions, edited raw input files, and burned hours tweaking scripts without a reproducible baseline.
- **What changed:** Immutable raw data directories, plain-text run logs and reasoning graphs, independent verification scripts that must fail on corrupted inputs, and short two-sided written debates before expensive pivots.

## 2. Exact Oracles and Seam Decomposition (`v13` to `v19`, Oct to Nov 2026)

- **What broke:** Blind stochastic search stalled on hard combinatorial and quantum problems (`AME` states, Hadamard determinants, ternary matrix multiplication, Conway's 99-graph, and `teorth/optimizationproblems`).
- **What changed:** Built fast standalone exact verifiers (`<5s` in C/Python or Lean 4) before searching, dissected one baseline witness in raw coordinates, removed unnecessary human symmetry assumptions, and aimed exact solvers (`kissat`, `CP-SAT`, `Z3`, `HiGHS`) at small boundary seams instead of full instances.
- **Public snapshots from this era:** [`Evolved_Agent_Wiki/`](../Evolved_Agent_Wiki/) (`v9` to `v17`), [`StartFresh_v19/`](../StartFresh_v19/), and [`CONSTITUTION_v19.md`](../CONSTITUTION_v19.md).

## 3. Pre-Flight Reality Checks and Zero-Hype Gates (`v20` to `v21`, Nov 2026)

- **What broke:** Several bio/ML benchmark runs looked strong against stale baselines, or repeated test-set evaluations quietly inflated scores (`TraitGym`, `PLMFit`, `Phenopacket`, `CARE`). Promotional prose also crept into draft summaries.
- **What changed:**
  - Mandatory pre-flight check before starting a new target: inspect the specification and live 2026 state of the art first, and run the simplest unmodified baseline in the same harness.
  - Pre-commit cold-read verification: every edited package README is checked by an isolated cold reader against the actual verifier code to catch any mismatch between prose and what the code proves.
  - Public retractions and errata whenever an earlier claim did not hold up.

## 4. Subtraction, Two-Room Separation, and the Epistemic Wall (`v22` to `v25`, late Nov 2026)

- **What broke:** Three different problems surfaced as the project grew:
  1. **Rule bloat:** The instruction shell grew too large and started interrupting workers mid-run with bookkeeping instead of letting them run small experiments.
  2. **Over-broad formal rituals on bio/ML work:** Putting SHA-256 manifests and `--corrupt` flags on empirical biology scripts created a false impression of mathematical certainty where the real questions were data leakage, seed variance, and baseline fairness.
  3. **Verbose documentation:** READMEs accumulated tens of kilobytes of internal terminology that wasted readers' time.
- **What changed:**
  - **Two rooms separated by an airlock:** Free, fast exploration (`<=50`-line toy checks in minutes) during ideation; strict plain-language verification and limitations-first writing at publication time.
  - **Hard epistemic wall:** Lean 4 zero-axiom proofs, SAT/LRAT certificates, and hash manifests are reserved for formal mathematics. Empirical bio/ML notes require pinned environments, multi-seed checks, leakage audits, and explicit limitations instead of hash theater.
  - **Shrinkage and plain language:** Trimmed the working rule shell down under 26 KB, replaced rigid timers with progress-based checks, and rewrote all 35 public READMEs across 10 repositories (reducing total README volume by ~66%) under one guiding principle: **give more than we take**.
