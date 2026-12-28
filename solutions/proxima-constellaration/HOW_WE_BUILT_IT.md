# How We Built It: Failures, Simulator Traps, Dead Ends, and Practical Lessons for Agentic Scientific Workflows

Most benchmark writeups publish only the final table and hide the 80% of runs that crashed, hallucinated gains, or chased local mirages. This note records what actually broke during our ConStellaration campaign (`59` logged binary experimental trials across `5` workstreams plus `32` Linux `0.4.11` verification batches from `2026-12-18` to `2026-12-23`) and distills **concrete engineering lessons for human + AI agentic teams** attacking stiff PDE / physics benchmarks.

---

## 1. Seven Real Failures & Traps We Hit (and How We Diagnosed Them)

### Trap 1: Blaming "Overfitting" When the Evaluator Was Silently Deleting Our Variables (`m == mpol`)
- **What happened (early poloidal-resolution lift):** When we lifted poloidal resolution from `m <= 9` to `m <= 11` on `simple_to_build`, internal optimization reached `L_grad_B = 14.079`, but cold evaluation collapsed by **`-1.50 L`** to `12.575` (`feas = 0.01099`, FAIL). Our first hypothesis blamed radial-grid (`ns = 51`) overfitting.
- **Root cause:** Reading the evaluator's actual source lines revealed that `constellaration==0.2.6` sets `mpol = max(10, largest_m)` and calls `resize_2d_coeff(..., mpol, ntor)` with shape `(mpol, 2 * ntor + 1)`, silently chopping row `m == mpol` whenever `largest_m >= 10`.
- **Lesson for agentic systems:** *Never hypothesize physics when a discrepancy exceeds `1e-2` before reading the exact lines of the evaluator's input parser.* Fixing `m <= 9, n <= 12` immediately unlocked `0.6965 -> 0.7094` in a single pass.

### Trap 2: 11/11 Local "Successes" That Crashed 100% on the Official Judge (`vmecpp 0.9.5` vs. `0.4.11`)
- **What happened (initial macOS `NFP = 2` batch):** Developing on macOS Apple Silicon (`vmecpp==0.9.5` wheel) produced `11` compact `NFP = 2` boundaries (`A = 5.77..6.13`) that passed locally at `feas = 0.0038..0.0091` (~`265.1 HV` latent). When sent to unmodified Linux `x86_64` `vmecpp==0.4.11` (the exact Hugging Face judge), **`11 / 11` failed** (`6/11` `FIRST_ITER` in `0.12s`, `5/11` `JACOBIAN_75_TIMES_BAD` in `24s`).
- **Root cause:** Two separate effects: (a) `vmecpp >= 0.9.x` silently changed two solver defaults (`lambda_precondition_checkerboard_terms = 0.001` and `backup_evaluated_state = True`, absent in `0.4.11`), and (b) compact `NFP = 2` surfaces with multi-mode or helical ($l = 1$) angle gauges tripped `0.4.11`'s Hirshman-Meier spectral preconditioner.
- **Fix:** Enforcing `lambda_precondition_checkerboard_terms = -1.0` and `backup_evaluated_state = False` restored `~1e-7 L` and `~1e-15 feas` cross-platform parity on `simple_to_build` and `NFP in {3, 4}`; switching compact `NFP = 2` to pure-poloidal `l = 0` reparameterization ($\theta_{\mathrm{old}} = \theta_{\mathrm{new}} + 0.12\sin\theta_{\mathrm{new}}$) went from `0/14` to **`19/19` consecutive Linux `0.4.11` convergences**. Because `vmecpp 0.4.11` still shifts compact `NFP = 2` `L_grad_B` lower by `-0.15..-0.51` relative to `0.9.5` even after `l = 0`, all `15` `NFP = 2` entries in our release were certified directly on unmodified Linux `vmecpp==0.4.11`.
- **Lesson for agentic systems:** *Gate every milestone against the exact pinned judge binary and OS architecture early.* Local proxy success on a different solver build is an unverified hypothesis, not a result.

### Trap 3: Warm-Start Drift & Stateful Line-Search Mirages (`dLw` and `prev_sel_idx`)
- **What happened (line-search & warm-start stalls):** Two subtle optimizer bugs silently stalled runs for hours:
  1. In `L-BFGS-B`, keeping a stateful `prev_sel_idx` valley set inside the objective function made `L_soft(x)` path-dependent during backtracking, causing `L-BFGS-B` to exit with `status = 2 (ZERO_MOVE)` despite real gradient headroom (`9` minutes lost on one worker before diagnosis).
  2. In epigraph climbs, warm-started `VMEC++` equilibria (`ftol = 1e-13`) drifted slightly optimistic relative to cold solves (`+0.03..+0.10 L`), causing the acceptance gate to reject genuine cold improvements because `cold_L(x_new) < inflated_warm_L(x_cur)`.
- **Fix:** Stateless valley selection inside L-BFGS-B, strict separation of `best_cold_sc` from `warm13`, and drift-adaptive cold re-anchoring whenever `|dLw| > 0.025`.
- **Lesson for agentic systems:** *Always log the exact warm-vs-cold residual (`dLw`) and rejection reason on every step.* Silent rejections look identical to a physical optimum unless the diagnostic separates "bad physics" from "stale baseline".

### Trap 4: Python `del` + `gc.collect()` Freed Literally `0 MiB` on macOS
- **What happened (HPC memory audit):** Running `3` to `5` parallel `ns = 99` implicit-adjoint workers ballooned RSS past `18+ GiB` even when LU factorizations were explicitly deleted after each step.
- **Root cause:** macOS `malloc` retains large anonymous heap arenas after `del` + `gc.collect()`, and `198x` C-to-Fortran contiguous copies inside SciPy LAPACK duplicated a `1.90 GiB` block array on every iteration.
- **Fix:** Persistent Fortran-ordered buffers (`_LeanFactorizedMatrix`) + `mmap`-backed factorizations explicitly released via `mmap.close()` reclaimed **`99.998%`** of LU RAM, cutting steady-state `ns = 99` step time from `37.3s` to `<= 22.5s` and keeping per-slot RSS under `5.0 GiB`.
- **Lesson for agentic systems:** *Measure real OS tree RSS (`ps` / `vm_stat`) under multi-worker load, not Python `tracemalloc`.* Always pair parallel PDE workers with a hard per-process RSS cap (`--rss-hard-mib`) and `OMP_NUM_THREADS=1` to avoid thread-oversubscription thrashing.

### Trap 5: Two Dead-End Speedup Hypotheses & Three Falsified Topological Escapes
We explicitly log what did **not** work so others do not repeat it:
1. **`ns = 51` adjoint proxy for `ns = 99` QI gradients:** Cosine similarity against exact `ns = 99` QI gradients dropped to **`0.56`** (unusable for tight constraint tangents). Abandoned.
2. **Sparse LU factorization of the VMEC force Jacobian:** Measured fill-in was **`99%` dense** within blocks. Sparse solvers were slower than dense Fortran Block-Thomas LAPACK. Abandoned.
3. **`simple_to_build` macro-escape basins (all `3/3` falsified):**
   - `NFP = 4` homotopy peaked at `L = 10.92` (`-3.56 L` below our `NFP = 3` optimum `14.4764`).
   - Mid-band `m = 0`-pinned topology peaked at `L = 13.284` (`-1.19 L`).
   - Two-stage dual-lift topology stalled at `L = 14.29` (`-0.19 L`).
   - We therefore parked `simple_to_build` at `0.723820` (`#1 / 143` on `2026-12-21`) rather than burning days polishing a `1.995e-6` feasibility cushion.

### Trap 6: Hosting Schema Mismatch Caught Only by Reading Live Space Code (`list[str]` vs. `list[dict]`)
- **What happened (pre-upload audit):** Our local verifier gracefully accepted either JSON strings or dicts inside the `mhd_stable` array (`x if isinstance(x, str) else json.dumps(x)`). Reading the live Hugging Face Space `evaluation.py` before upload revealed that `load_boundaries` calls Pydantic v2 `SurfaceRZFourier.model_validate_json(b)` directly on each element, which **rejects raw dicts (`list[dict]`)** and strictly requires `list[str]`.
- **Lesson for agentic systems:** *Never make a local verifier more permissive than the upstream judge.* If your local checker auto-coerces input types, it hides fatal submission bugs.

### Trap 7: Recognizing the Staircase Polishing Cliff (`When to Stop`)
- **What happened (late Pareto waves):** Between the early baseline (`266.75 HV`) and the multi-`NFP` breakthrough (`285.79 HV`), structural physics discoveries (`l = 0` `NFP = 2`, Sobolev-QP + SOC, co-helical lever, radial-shrink vacuum well with `141/141` feasible zero-PDE shifts) added `+15.8 HV/day`. Once we crossed **`291.27 HV`** (`244`-pt local pool; `243` official HF boundaries at `291.2694 HV`, `+5.77 HV` above the `2026-12-17` `285.50` baseline using `3.0x` fewer boundaries than `sl8rv`'s `729`, with `143/145` strict `<= 0.0092` pass rate across the final `8` waves), marginal gains dropped to **`+0.014..+0.15 HV/hour`** (`< 0.05%`) from filling tiny `Delta A = 0.01..0.08` gaps in the discrete 2D Riemann staircase (where `1.32 HV` remains pure grid discretization vs. the smooth `292.60 HV` trapezoid envelope).
- **Decision:** We explicitly froze further `mhd_stable` search after the final in-flight waves (`23/23` and `15/15`), excluded uncertified local macOS runs, and pivoted to distilling the clean method, reproducible code, upstream bug reports, and exact `K = 20` DP selector.

---

## 2. Six Concrete Guidelines for Agentic Systems on Physics & Optimization Problems

1. **Separate fast exploration from strict judge verification:** Let agents prototype boldly on small toy grids (`ns = 17..25`), but allow **zero** candidate into the headline table until it passes an isolated subprocess on the exact upstream evaluator environment.
2. **Instrument `rho = actual / predicted` and `dLw` before tuning hyperparameters:** Most agentic "optimization stalls" are actually silent linearization bugs, sign flips, or warm-start drift. Print `pred_dL`, `act_dL`, `rho`, and `dLw` on every single outer step.
3. **Prefer 1-step Fletcher SOC over shrinking trust regions:** On curved nonlinear manifolds (`log10_qi`, `vacuum_well`), shrinking `trust` collapses progress by `10x`, whereas reusing the existing Jacobian for a single `0.2s` SOC correction rescued `50%` of curvature-rejected steps at zero extra adjoint cost.
4. **Decouple exploration from certification compute:** Run heavy parallel adjoint search locally (with strict RSS watchdogs) and offload clean, deterministic certification batches to isolated Linux judge workers (`1` JSON handoff artifact per wave).
5. **Enforce an explicit marginal-gain stopping rule:** Without a human-visible stopping criterion (`< 0.1%` marginal gain driven by discretization rather than new physics), autonomous loops happily burn days polishing decimal places instead of publishing reusable methods.
6. **Audit your own writeup with a fresh independent agent:** Never assume your `HOW_IT_WORKS.md` is reproducible because you wrote the code. Hand *only* the Markdown specification (zero access to source files) to a fresh independent agent and ask it to reconstruct a working prototype; every ambiguity it hits is a real documentation defect.

---

## 3. Running This With Your Own Coding Agent (Antigravity, Claude Code, Codex)

- **Single run or clean-room rebuild (no harness needed):** Point **Antigravity**, **Claude Code**, or **Codex** directly at [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md) and [`verify_constellaration_oracle.py`](./verify_constellaration_oracle.py). A fresh agent with zero source-code access can reconstruct a working solver prototype from `HOW_IT_WORKS.md` alone.
- **Multi-day campaign (lightweight 4-piece harness required):** A plain open-ended chat loop will eventually drift after context compaction, repeat dead ends, mix local solver proxies with the official judge, or OOM parallel workers. You do **not** need a heavy orchestration framework; give your agent the prompt below so it scaffolds four small local files first.

### Starter Prompt (Paste Into Your Coding Agent)

```text
Read HOW_IT_WORKS.md and verify_constellaration_oracle.py first.
Before running any optimization, scaffold a 4-piece lightweight harness:
1) AGENTS.md (or CLAUDE.md) with the hard constraints below,
2) judge.sh wrapping unmodified Linux x86_64 constellaration==0.2.6 / vmecpp==0.4.11,
3) an append-only trials.tsv log so you never repeat falsified directions,
4) a fresh zero-context verification pass before promoting any milestone.
Never count a local macOS / newer-vmecpp run as verified until judge.sh passes.
```

### Minimal 4-Piece Harness Blueprint

1. **Proto `AGENTS.md` (or `CLAUDE.md`):**
   ```markdown
   # Optimization Guardrails
   - Never promote a candidate until isolated `judge.sh` (Linux `vmecpp==0.4.11`) passes with strict schema (`list[str]` for `mhd_stable`, `feas <= 0.0092` margin).
   - Log `pred_dL`, `act_dL`, `rho`, and `dLw` on every outer step; cold re-anchor if `|dLw| > 0.025`.
   - Cap every parallel PDE worker (`OMP_NUM_THREADS=1`, explicit `mmap.close()`, hard RSS watchdog `<= 5 GiB`).
   - Record every trial (pass or fail) in `trials.tsv` before launching the next wave.
   - Stop and ask the human when marginal hypervolume gain drops below `0.1%` / wave due to grid discretization.
   ```
2. **Isolated Subprocess Judge (`judge.sh`):** Run unmodified `constellaration==0.2.6` + `vmecpp==0.4.11` + `booz-xform==0.0.9` in Docker or a remote Linux worker (`input: wave.json -> output: verified.json`). Keep it strictly non-coercive: call `SurfaceRZFourier.model_validate_json` directly and run `verify_constellaration_oracle.py --crash-test` so schema bugs fail loudly.
3. **Append-Only Trial Log (`trials.tsv`):** One row per experiment so context compaction never erases negative results:
   ```tsv
   trial_id	date_utc	hypothesis	metric_before	metric_after	pass_0411	artifact_path	notes_or_dead_end
   T01	2026-12-23	NFP=2 pure-poloidal c=0.12 reparam	0/14	19/19	1	results/nfp2_wave.json	0.4.11 shift -0.15..-0.51 vs 0.9.5
   ```
4. **Independent Zero-Context Verifier:** Before locking any new front or writeup, launch a fresh agent session with **zero prior conversation history**, passing *only* the candidate JSON, `verify_constellaration_oracle.py`, and the claims table. Treat every discrepancy or schema failure it finds as a blocker.

### Questions & Reproduction Notes

Questions about the physics, clean-room implementation, or setting up this 4-piece agentic harness in Antigravity, Claude Code, or Codex are very welcome via [GitHub Issues](https://github.com/mizopl/we-star/issues).

---

<sub>MIT License · engineered and verified by <b>we*</b> (agentic systems powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
