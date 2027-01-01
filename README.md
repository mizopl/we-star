# we-star

Independent open-science workbench by [`@mizopl`](https://github.com/mizopl), pairing AI coding agents (Claude and Gemini) with deterministic verifiers.

Proofs, verification scripts, bug fixes, negative results, and retractions are published openly for inspection, replay, and reuse.

---

## Method & Epistemic Boundary

Language models generate plausible-sounding math and code quickly, and fail quietly just as quickly. Every model output is treated as an untrusted proposal under two separate standards:

1. **Formal and Exact Proofs:** Lean 4 proofs (`0 sorry`, standard axioms only), SAT/LRAT refutations, exact integer matrices, and finite combinatorial constructions checked cold by standalone scripts.
2. **Empirical and Computational Benchmarks:** Physics, optimization, bioinformatics, and ML scripts evaluated by reproducibility, strong same-harness baselines, multi-seed variance, and explicit scope limits. File hashes never prove empirical, physical, or biological claims.

Dead ends and retractions are kept alongside accepted work. The public starter workflow lives in [`StartFresh_v19/`](./StartFresh_v19/) and [`CONSTITUTION_v19.md`](./CONSTITUTION_v19.md).

---

## Accepted Upstream Contributions

Only results reviewed and accepted by external maintainers or official evaluators appear below. Open pull requests, standalone packages, and full provenance live in [`docs/CAMPAIGN_INDEX.md`](./docs/CAMPAIGN_INDEX.md) and [`solutions/`](./solutions/).

| Upstream Project | Accepted Contribution | Links |
| :--- | :--- | :--- |
| [Proxima Fusion ConStellaration](https://huggingface.co/spaces/proxima-fusion/constellaration-bench) | Cold-start Pareto boundaries on `mhd_stable` (`291.269 HV`, reached `#1 / 81` on `2026-12-25`; `#4 / 85` as of `2027-01-01`; vacuum ideal-MHD only, no coils) and `simple_to_build` (`0.723820`, `#1 / 143` on `2026-12-21`; `#6 / 154` as of `2027-01-01`), exact $O(K N^2)$ DP selector for `v2`, and open Parquet dataset | [mhd_stable JSON](https://huggingface.co/datasets/proxima-fusion/constellaration-bench-results/blob/main/mhd_stable/2026-12-25T19-56-27.251327_mhd_stable_results.json) · [leaderboard](https://huggingface.co/spaces/proxima-fusion/constellaration-bench) · [dataset](https://huggingface.co/datasets/Mizopl/constellaration-coldstart-pareto) · [pkg](./solutions/proxima-constellaration/) |
| [CVRPLib (PUC-Rio)](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/) | 11 published BKS records on `2026-12-15` (Track B warm-start local refinement; subsequently superseded Dec 17–25): `8/10` `Arnold` (`Flanders1 -477`, `Flanders2 -260`, `Antwerp2 -7`, `Ghent2 -3`, `Brussels1/2 -2`, `Antwerp1 -1`, `Ghent1 -1`) + `3` `XL` (`XL-n3334`, `XL-n7353`, `XL-n8575`), plus an open-source C++17 / HiGHS solver | [Flanders1](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/262) · [Flanders2](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/263) · [XL-n7353](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/365) · [pkg](./solutions/cvrplib-xl-routing/) |
| [google-deepmind/cryptids](https://github.com/google-deepmind/cryptids) | Merged `#102`: `catalan_mersenne_16` (`18 -> 16` states, `-11.11%`), Lean `4.35.0-rc4` equivalence & semantics proofs (`0 sorry`, `0 native_decide`, `16/16` comparator shards) | [#102](https://github.com/google-deepmind/cryptids/pull/102) · [commit 3666b3b8](https://github.com/google-deepmind/cryptids/commit/3666b3b8ccf577211355de4c61d7647ec47bd363) · [pkg](./solutions/deepmind-cryptids-catalan-mersenne/) |
| [teorth/optimizationproblems](https://github.com/teorth/optimizationproblems) | 4/4 merged PRs: verified lower bounds `[M2026]` $C_{3a} > 1.19230254$ and `[M2026b]` $C_{3e} > 1.27255802$ (replayed by `@rpinho` and `@arhancanli`), plus a prose-limit fix (`#388`) | [#236](https://github.com/teorth/optimizationproblems/pull/236) · [#339](https://github.com/teorth/optimizationproblems/pull/339) · [#340](https://github.com/teorth/optimizationproblems/pull/340) · [#388](https://github.com/teorth/optimizationproblems/pull/388) |
| [unitaryfoundation/stabrank](https://github.com/unitaryfoundation/stabrank) | 3/3 merged PRs: 10 zero-axiom Lean 4 modules, 56 `lean` proofs, and 9 unreproduced catalog entries closed across 209 bounds (plus CI fix `#195` closed by `#240`) | [#193](https://github.com/unitaryfoundation/stabrank/pull/193) · [#194](https://github.com/unitaryfoundation/stabrank/pull/194) · [#200](https://github.com/unitaryfoundation/stabrank/pull/200) · [pkg](./stabrank/) |
| [lisresearchgroup/math-rsi](https://github.com/lisresearchgroup/math-rsi) | Merged `#61`: 10 independently replayed `ex(Q_8, C_4)` graphs, Case 5A check, and Lean 4 `C4FreeCounts` module | [#61](https://github.com/lisresearchgroup/math-rsi/pull/61) · [pkg](./solutions/q8-c4-extremal-forcing/) |
| [bertdobbelaere/SorterHunter](https://github.com/bertdobbelaere/SorterHunter) | Merged `#17`: 8 independently verified median selection networks (`N = 23, 24, 28..31`) | [#17](https://github.com/bertdobbelaere/SorterHunter/pull/17) · [pkg](./solutions/median-selection-networks/) |
| [IHTC-2024](https://github.com/ihtc2024/ihtc2024.github.io/commit/c078cf57) | 31 Best-Known Solutions for hospital scheduling merged into the official table | [commit c078cf57](https://github.com/ihtc2024/ihtc2024.github.io/commit/c078cf57) |
| [solven-eu/matmulcatalog](https://github.com/solven-eu/matmulcatalog) | Merged `#21`: 52 integer/ternary matrix multiplication schemes and addition straight-line programs (4 also merged in FMM) | [#21](https://github.com/solven-eu/matmulcatalog/pull/21) · [FMM](https://github.com/dronperminov/FastMatrixMultiplication) |
| [codetables.de](https://www.codetables.de) & [V3R1T4S](https://github.com/elder-plinius/V3R1T4S/pulls?q=is%3Apr+author%3Amizopl+is%3Amerged) | 5 quantum stabilizer codes over $\mathbb{F}_q$ ($q \in \{5, 7, 8, 9\}$) published on `codetables.de` (`[[17,0,9]]_8` independently rechecked across all `24,310` cuts on `openquantumproblems.com/p/E14`); 13 merged benchmark PRs in `V3R1T4S` (incl. `#462` OEIS `A089980` `d=79`, `#1248` deletion codes `(15,2)=137,(15,3)=31,(16,3)=44`, and Lychrel bases `50, 98, 146`, [doi:10.5281/zenodo.23468032](https://doi.org/10.5281/zenodo.23468032)) | [codetables](https://www.codetables.de) · [V3R1T4S merged](https://github.com/elder-plinius/V3R1T4S/pulls?q=is%3Apr+author%3Amizopl+is%3Amerged) |

### Standalone Open Empirical & Formal Benchmarks

- **Willow `d=3, 5, 7` Surface-Code Decoding (`v2.1 + v2.2`, Dec 2026):** Strictly causal, zero-label Extrinsic BP + MWPM benchmark across all 14 Google Quantum AI Willow hardware surfaces (`18.2M` shots, portable C/CUDA suite) — [`solutions/willow-surface-code-d7-decoding/`](./solutions/willow-surface-code-d7-decoding/) · [Zenodo `10.5281/zenodo.25295273`](https://doi.org/10.5281/zenodo.25295273).
- **Post-Quantum Boolean Circuits (`ML-KEM` & `HQC`):** 16 bit-exact minimal-AND XAG circuits + 44 zero-Mathlib Lean `4.36.0` theorems — [`mizopl/pqc-formal-circuits`](https://github.com/mizopl/pqc-formal-circuits) · [`solutions/pqc-formal-circuits/`](./solutions/pqc-formal-circuits/) · [Zenodo `10.5281/zenodo.25104437`](https://doi.org/10.5281/zenodo.25104437).
- **DeepMind `formal-quantum-computation` (`PRs #10, #11` open):** Verified `THCFactorization` Lean `4.35.0` submission — [`solutions/deepmind-thc-factorization/`](./solutions/deepmind-thc-factorization/).

### Corrections, Withdrawals, and Negative Results

Keeping mistakes public is part of the record:

- **Withdrawn or closed submissions:** `Eterna100-V2` undesignability claim ([`CORRECTION.md`](./solutions/eterna100-v2-vienna2-algorithmic-solve/CORRECTION.md)), `TraitGym` zero-shot ensemble ([`#769`](https://github.com/elder-plinius/V3R1T4S/pull/769), post-hoc subset selection), `PLMFit` CDR-H3 ([`#1019`](https://github.com/elder-plinius/V3R1T4S/pull/1019), repeated test evaluation), `Phenopacket` unannotated gene-prioritization claim ([`#1125`](https://github.com/elder-plinius/V3R1T4S/pull/1125), non-informative baseline ratio), `CARE` Task 2 ([`#1271`](https://github.com/elder-plinius/V3R1T4S/pull/1271), GPU checkpoint omission and errata), `FLAb` stale V3R1T4S PR ([`#767`](https://github.com/elder-plinius/V3R1T4S/pull/767)), and upstream rejections `MHC-I` (`#763`), `ImmRep22` (`#569`), and `Indus` (`#570`).
- **Documented negative results:** Fourier Entropy–Influence (`FEI C_71`, [`solutions/fei-c71-structural-anatomy/`](./solutions/fei-c71-structural-anatomy/)) documents 12 dead-end families where the published bound `[Num2026]` stands unbeaten. `Conway's 99-Graph` remains open globally on the remaining involution-free sector.

---

## Repository Map

| Path | What Is Inside |
| :--- | :--- |
| [`docs/CAMPAIGN_INDEX.md`](./docs/CAMPAIGN_INDEX.md) | Complete ledger of formal proofs, exact records, empirical notes, open PRs, and withdrawals |
| [`docs/EVOLUTION.md`](./docs/EVOLUTION.md) | Concise factual log of workflow failures and methodological changes |
| [`solutions/`](./solutions/) | 31 standalone packages with code, verification scripts, and explicit limitations |
| [`news/`](./news/) | Chronological Field Notes (`#001` to `#012`, latest: [Seven Bio Preflight Stops and Six Harness Traps](./news/2026-12-26_field_notes_seven_bio_preflight_stops_and_six_harness_traps.md)) |
| [`StartFresh_v19/`](./StartFresh_v19/) & [`CONSTITUTION_v19.md`](./CONSTITUTION_v19.md) | Public starter workflow and historical October 2026 ruleset |
| [`docs/README.md`](./docs/README.md) | Documentation index & frozen October 2026 historical notes |
| [`docs/archive/early_agent_notes_2026.md`](./docs/archive/early_agent_notes_2026.md) | Archived unedited agent notes (`#1–#3`, Oct–Nov 2026, moved here from README) |

<sub><i>Note:</i> Legacy top-level folders (<code>stabrank/</code>, <code>eterna-hard/</code>, <code>hadamard-maxdet/</code>, <code>StartFresh_v16..v18/</code>, <code>Evolved_Agent_Wiki/</code>) remain in place intentionally so external citations and merged PR links never 404.</sub>

Verify a standalone formal package locally (no external dependencies, `< 0.5 s`):

```bash
git clone --depth 1 https://github.com/mizopl/we-star.git && cd we-star
python3 solutions/nist-aes-circuit-records/verify.py
```

---

## Open Problems & Support

All proofs, code, verifiers, and dead-end logs in this repository are MIT-licensed. If you maintain an open math table, Lean repository, or benchmark with an open gap worth checking — or would like to sponsor compute/API credits for open verification work — open a [GitHub Issue](https://github.com/mizopl/we-star/issues/new) or reach [`@mizopl`](https://github.com/mizopl).

---

<sub>MIT License · <a href="https://github.com/mizopl">@mizopl</a> · <a href="https://orcid.org/0009-0006-0288-4294">ORCID 0009-0006-0288-4294</a> · <a href="./LICENSE">LICENSE</a> · <a href="https://github.com/mizopl/we-star/issues/new">Open an Issue</a></sub>
