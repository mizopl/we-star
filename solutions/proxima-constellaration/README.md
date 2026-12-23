# ConStellaration Cold-Start Differentiable Stellarator Optimization (`we*`)

<sub><b>we*</b> = one independent researcher (<a href="https://github.com/mizopl">@mizopl</a>) + AI coding agents (powered by Gemini) + independent PDE verifiers</sub>

From-scratch, cold-start differentiable optimization pipeline (`engine_v2/`, `mhd_epigraph_lp_v72.py`, `verify_constellaration_oracle.py`) for Proxima Fusion's [ConStellaration](https://huggingface.co/spaces/proxima-fusion/constellaration-bench) quasi-isodynamic (QI) stellarator benchmark (`arXiv:2506.19583`, NeurIPS 2025; `constellaration==0.2.6`, `vmecpp==0.4.11`, `booz-xform==0.0.9`).

Starting strictly from analytical/official seeds (`0` competitor boundaries used), one implicit-adjoint `VMEC++` + pure-JAX Boozer + Sobolev-preconditioned ($H^1$, 8-segment piecewise-linear) epigraph LP + 1-step Fletcher Second-Order Correction (SOC) architecture reaches:
- **`simple_to_build`:** **`score = 0.7238196773`** (`L_grad_B = 14.476394`, `feasibility = 0.0099980`, live `#1 / 143` on HF `2026-12-21`; `+0.0001132` vs. `#2 jindongdong = 0.7237065`; top 3 cold-start seeds `0.723725..0.723820`, `SD = 4.8e-5`; Linux-vs-macOS `|dL_grad_B|` `SD = 1.19e-6`, `max = 2.96e-6`).
- **`mhd_stable`:** **hypervolume `HV_2d = 291.272030`** across a Linux `x86_64 vmecpp==0.4.11`-verified `244`-pt multi-`NFP` (`NFP in {2, 3, 4}`) Pareto front (`max feasibility = 0.008999`, self-imposed `<= 0.0092` margin vs. `0.01`; `max fsq = 9.9999e-16`; `+5.7713 HV` vs. live `#1 sl8rv = 285.5007`, `729` pts; queued `2026-12-23T00:28:31Z` in `constellaration-bench-submissions` under `mizopl`). Exact dynamic-programming (DP) `K = 30` scores **`286.2729 HV`** (`24x` fewer pts). Parquet dataset (`364` `mhd_stable` + `90` `simple_to_build`): [Mizopl/constellaration-coldstart-pareto](https://huggingface.co/datasets/Mizopl/constellaration-coldstart-pareto).

## Limitations First

- **Vacuum ideal-MHD only (`pressure = 0`, `0` coils):** Fixed-boundary vacuum `VMEC++` equilibria using magnetic-well (`W >= 0`) and flux-compression proxies; finite-beta stability, transport, and 3D coils (`CoilStellaration`, `arXiv:2611.12689`) are out of scope.
- **Tight feasibility cushion on `simple_to_build`:** Our `#1` boundary (`0.7238196773`) sits at `feasibility = 0.009998005` (`1.995e-6` below `0.01`) and trades `-0.00859` on a `52 x 52` `L_grad_B` grid (`14.03491` vs. `14.04349` for our higher-margin control).
- **Discretization & `NFP = 2` ablation (`mhd_stable`):** At `n = 244` (`HV_2d = 291.2720`), the smooth trapezoid envelope is `292.5961` (`1.3241` gap); `feas <= 0.0085` gives `290.5053` (`225` pool pts; `290.4449` on front). Capping `NFP = 2` at `A <= 5.30` yields `290.5633` (`+5.0626` vs. `sl8rv`), while `NFP in {3, 4}` alone yields **`282.6733`** (`-2.8273`, confirming compact `NFP = 2` drives the margin over `285.50`).
- **Cross-version `vmecpp` shift on `NFP = 2`:** Compact `NFP = 2` (`A >= 5.88`) fails on `vmecpp==0.4.11` without pure-poloidal reparameterization ($\theta_{\mathrm{old}} = \theta_{\mathrm{new}} + 0.12\sin\theta_{\mathrm{new}}$, zero toroidal coupling); even after reparameterization, `0.4.11` shifts `L_grad_B` by `-0.15..-0.51` vs. `0.9.5`. All `15` `NFP = 2` (and all `244` front) entries were verified directly on Linux `vmecpp==0.4.11`.
- **Documented dead ends:** `50 / 59` pre-registered experiments missed strict targets, including `3` alternative `simple_to_build` basins (`NFP = 4` `10.92`, axis-pinned `NFP = 3` `13.284`, two-stage `NFP = 3` `14.29`), `0/14` toroidally-coupled `NFP = 2` convergences, `ns = 51` adjoint cosine `0.56` vs. `ns = 99` QI, and `99%`-dense sparse LU. Details in [`HOW_WE_BUILT_IT.md`](./HOW_WE_BUILT_IT.md).

## In Plain Language

Stellarators confine fusion plasma with 3D external coils, trading tokamak disruptions for a hard 3D shape-optimization problem: maximize coil-to-plasma clearance (**`L_grad_B`**) inside a **compact torus (low aspect ratio `A`)** while confining trapped particles (**quasi-isodynamicity `log10_qi`**, bounded **mirror ratio**) and preserving an MHD-stabilizing **vacuum magnetic well (`W >= 0`)**.

Instead of black-box search over `130..550` Fourier harmonics, our pipeline differentiates implicitly through `VMEC++` (full spec in [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md); failure log & agentic lessons in [`HOW_WE_BUILT_IT.md`](./HOW_WE_BUILT_IT.md)):
1. **Implicit Adjoint `VMEC++` + Pure-JAX Boozer (`engine_v2/vmec_adjoint.py`):** Batched transpose LU solves through the force Jacobian, with cold re-anchoring whenever warm-vs-cold drift exceeds `0.025` in `L_grad_B`.
2. **Sobolev Epigraph LP + 1-Step Fletcher SOC (`mhd_epigraph_lp_v72.py`):** Scales harmonics by `a_0 / min(1 + m^2 + n^2, 5.0)` for core modes (`m, |n| <= 3`), solves an 8-segment $H^1$ secant LP in `0.2s` (HiGHS), and bends curved `log10_qi`/`well` boundaries back with one SOC at `0` extra adjoints (`50%` rescue).
3. **Multi-`NFP` Geometry (`NFP = 2, 3, 4`):** Pure-poloidal reparameterization unlocks compact `NFP = 2` (`A = 4.91..6.28`, below the `A = 5.708` public floor); co-helical $(R_{2,2}+\delta, Z_{2,2}-\delta)$ and uniform $m \ge 1$ scaling deepen `vacuum_well` across `141/141` `NFP = 3, 4` shifts at zero PDE steps.
4. **Diagnostics & Exact `K`-Subset DP (`tools/select_optimal_k_pareto.py`):** Documents `constellaration==0.2.6` silent `m == mpol` truncation, `vmecpp >= 0.9.5` parity flags (`lambda_precondition_checkerboard_terms = -1.0`, `backup_evaluated_state = False`), and exact $O(K N^2)$ DP for `PR #228` (`K = 20`, `+2.18 HV` vs. uniform-in-`A`).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig6_algorithm_loop_topology_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig6_algorithm_loop_topology_light.svg">
    <img alt="Dual-loop optimization and verification architecture" src="./assets/fig6_algorithm_loop_topology_light.svg" width="840">
  </picture>
  <br>
  <em><b>Algorithm &amp; Compute Topology</b> (<a href="./assets/fig6_algorithm_loop_topology_dark.svg">Dark</a> · <a href="./assets/fig6_algorithm_loop_topology_light.svg">Light</a>). Inner local step ~25-35 s (~15-25 min/wave, 3-5 slots); outer Linux <code>0.4.11</code> judge ~8-15 min/wave feeding verified seeds back into geometric gap-fillers.</em>
</p>

## One-Command Verification

```bash
python3 -m pip install -r requirements.txt
python3 verify_constellaration_oracle.py --crash-test
python3 tools/select_optimal_k_pareto.py --crash-test
python3 tools/select_optimal_k_pareto.py --input results/mhd_stable_pareto_summary.json --k 20
```

---

## Visual Overview

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig1_phase_diagram_nfp234_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig1_phase_diagram_nfp234_light.svg">
    <img alt="Multi-NFP mhd_stable Pareto phase diagram" src="./assets/fig1_phase_diagram_nfp234_light.svg" width="840">
  </picture>
  <br>
  <em><b>Figure 1: Verified Multi-NFP mhd_stable Front</b> (<a href="./assets/fig1_phase_diagram_nfp234_dark.svg">Dark</a> · <a href="./assets/fig1_phase_diagram_nfp234_light.svg">Light</a>). Linux <code>0.4.11</code> front (<code>n=244</code>, <code>HV_2d=291.2720</code>, <code>max_feas=0.008999</code>) across <code>NFP=2</code> (&lt; <code>A=5.708</code>), <code>NFP=3</code>, and <code>NFP=4</code> (<code>L_grad_B</code> up to <code>32.73</code>).</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig2_progression_and_dp20_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig2_progression_and_dp20_light.svg">
    <img alt="Cold-start progression and exact K-subset DP" src="./assets/fig2_progression_and_dp20_light.svg" width="840">
  </picture>
  <br>
  <em><b>Figure 2: Progression &amp; Exact K-Subset DP</b> (<a href="./assets/fig2_progression_and_dp20_dark.svg">Dark</a> · <a href="./assets/fig2_progression_and_dp20_light.svg">Light</a>). Panel A: both tracks vs. baselines; Panel B: exact <code>O(K N^2)</code> DP (<code>+2.18 HV</code> at <code>K=20</code> vs. <code>PR #228</code> uniform-<code>A</code>).</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig3_diagnostics_and_falsifications_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig3_diagnostics_and_falsifications_light.svg">
    <img alt="Evaluator diagnostics and falsified simple_to_build escape basins" src="./assets/fig3_diagnostics_and_falsifications_light.svg" width="840">
  </picture>
  <br>
  <em><b>Figure 3: Diagnostics &amp; Falsified Escape Basins</b> (<a href="./assets/fig3_diagnostics_and_falsifications_dark.svg">Dark</a> · <a href="./assets/fig3_diagnostics_and_falsifications_light.svg">Light</a>). Panel A: silent <code>m == mpol</code> truncation and <code>19/19</code> pure-poloidal <code>NFP = 2</code> convergences. Panel B: three alternative <code>simple_to_build</code> basins stalling below <code>L_grad_B = 14.4764</code>.</em>
</p>

---

## 1. Verified Results (`Linux x86_64`, `constellaration==0.2.6`, `vmecpp==0.4.11`)

| Track / Entry | Provenance | Boundaries | Metric (`0.4.11`) | Delta vs. Ref `#1` | Notes / Dispersion |
| :--- | :--- | ---: | ---: | ---: | :--- |
| `simple_to_build`: `scadena-pf` | NeurIPS-25 baseline | `1` | `0.430720` | `-0.292986` | Nevergrad ALM |
| `simple_to_build`: `jindongdong` (`#2`) | Public HF (`2026-12-20`) | `1` | `0.723706` | `0.000000` | `L_grad_B = 14.4741` (prior `#1`) |
| **`simple_to_build`: `we*` (`mizopl` `#1/143`)** | **Cold-start (analytical)** | **`1`** | **`0.723820`** | **`+0.000113`** | `L_grad_B=14.4764`, `feas=0.009998`, 3 seeds `SD=4.8e-5` |
| `mhd_stable`: `scadena-pf` | NeurIPS-25 baseline | multi | `129.7960` | `-155.7047` | `NFP in {3, 4}` |
| `mhd_stable`: `SII-LWY` (`#2`) | Public HF (`2026-11-11`) | multi | `285.2709` | `-0.2298` | `0` pts `< 5.708` |
| `mhd_stable`: `sl8rv` (live `#1`) | Public HF (`2026-12-17`) | `729` | `285.5007` | `0.0000` | `0` pts `< 5.71` (current live `#1`) |
| `mhd_stable`: `we*` `NFP in {3, 4}` only | Cold-start (analytical) | `229` | `282.6733` | `-2.8273` | Honest ablation excluding `NFP = 2` |
| `mhd_stable`: `we*` Exact DP `K = 20` | Cold-start (analytical) | `20` | `282.8716` | `-2.6291` | `+2.1751 HV` vs. `PR #228` uniform-`A` |
| `mhd_stable`: `we*` Exact DP `K = 30` | Cold-start (analytical) | `30` | **`286.2729`** | **`+0.7723`** | `24x` fewer boundaries than `sl8rv` |
| **`mhd_stable`: `we*` Full Front** | **Cold-start (analytical)** | **`244`** | **`291.2720`** | **`+5.7713`** | Smooth trapezoid `292.5961`; `feas<=0.0085`: `290.5053` pool (`290.4449` front) |

**Breakdown by Field Period (`mhd_stable`, `n = 244`):** `NFP = 2`: `15` pts (`A = 4.91..6.28`, `L_grad_B = 3.32..6.05`, feasibility `IQR = [0.00775, 0.00829]`, `SD = 0.00052`) · `NFP = 3`: `102` pts (`A = 6.41..12.15`, `L_grad_B = 7.13..17.40`) · `NFP = 4`: `127` pts (`A = 11.87..20.00`, `L_grad_B = 16.79..32.73`).

---

## 2. Package Contents

| Path | Role |
| :--- | :--- |
| [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md) | Clean-room spec (equations, signs, Sobolev LP, Fletcher SOC, poloidal reparam, DP) |
| [`HOW_WE_BUILT_IT.md`](./HOW_WE_BUILT_IT.md) | Failure log (7 traps, dead ends) + starter agent harness (Antigravity / Claude Code / Codex) |
| [`engine_v2/`](./engine_v2/) & [`mhd_epigraph_lp_v72.py`](./mhd_epigraph_lp_v72.py) | Reference solver modules (requires Enzyme-AD `vmecpp>=0.9.5` build; standalone equations in `HOW_IT_WORKS.md`) |
| [`verify_constellaration_oracle.py`](./verify_constellaration_oracle.py) | Standalone `constellaration==0.2.6` verifier, `0.4.11`-compat bridge, HF JSON schema check, `--crash-test` |
| [`tools/select_optimal_k_pareto.py`](./tools/select_optimal_k_pareto.py) | Standalone exact $O(K N^2)$ `K`-subset DP selector + `PR #228` comparison |
| [`results/`](./results/) & [`assets/`](./assets/) | Verified JSONs (`dp20_v2.json` is `v1` `list[str]`; wrap `{"boundary": ...}` for `v2`), 12 SVGs; [HF Parquet Dataset](https://huggingface.co/datasets/Mizopl/constellaration-coldstart-pareto) |

<details>
<summary><b>Campaign Search Tree &amp; Workbench Topic Map (Figures 4 &amp; 5)</b></summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig4_campaign_bet_tree_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig4_campaign_bet_tree_light.svg">
    <img alt="Campaign search tree showing parallel optimization branches, compute halos, and dead ends" src="./assets/fig4_campaign_bet_tree_light.svg" width="840">
  </picture>
  <br>
  <em><b>Figure 4: Campaign Search Tree &amp; Compute Halos</b> (<a href="./assets/fig4_campaign_bet_tree_dark.svg">Dark</a> · <a href="./assets/fig4_campaign_bet_tree_light.svg">Light</a>). Parallel branches, local + Colab compute halos, stepped milestones, and <code>x</code> falsified dead ends.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
    <img alt="Workbench topic map locating the stellarator campaign inside mizopl/we-star" src="./assets/we_star_constellation_light.svg" width="520">
  </picture>
  <br>
  <em><b>Figure 5: Workbench Topic Map</b> (<a href="./assets/we_star_constellation_dark.svg">Dark</a> · <a href="./assets/we_star_constellation_light.svg">Light</a>). Campaign position inside <code>mizopl/we-star</code>.</em>
</p>

</details>

**Running with a coding agent & questions:** Give [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md) to Antigravity, Claude Code, or Codex with the 4-piece starter harness (`AGENTS.md`, Linux `0.4.11` judge, `trials.tsv`, fresh verifier) in [`HOW_WE_BUILT_IT.md`](./HOW_WE_BUILT_IT.md#3-running-this-with-your-own-coding-agent-antigravity-claude-code-codex). Questions welcome via [GitHub Issues](https://github.com/mizopl/we-star/issues).

---

<sub>MIT License · engineered and verified by <b>we*</b> (agentic systems powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
