# ConStellaration Cold-Start Differentiable Stellarator Optimization (`we*`)

<sub><b>we*</b> = one independent researcher (<a href="https://github.com/mizopl">@mizopl</a>) + AI coding agents (PROOFER v26 powered by Gemini) + cold PDE equilibrium verifiers</sub>

Clean-room, cold-start differentiable optimization pipeline (`engine_v2/`, `mhd_epigraph_lp_v72.py`, `verify_constellaration_oracle.py`) for Proxima Fusion's [ConStellaration](https://huggingface.co/spaces/proxima-fusion/constellaration-bench) quasi-isodynamic (QI) stellarator benchmark (`arXiv:2506.19583`, NeurIPS 2025; frozen `constellaration==0.2.6`, `vmecpp==0.4.11`, `booz-xform==0.0.9`).

Starting strictly from analytical/official seeds (`0` competitor `boundary_json` files accessed), one implicit-adjoint `VMEC++` + pure-JAX Boozer + 8-bin Sobolev-stiffened (`p = 1`) Epigraph QP/LP + 1-step Fletcher Second-Order Correction (SOC) architecture reaches:
- **`simple_to_build`:** **`score = 0.7238196773`** (`L_grad_B = 14.476394`, `feas = 0.0099980`, live `#1 / 143` on Hugging Face as of `2026-12-22`; `+0.0001132` above `#2 jindongdong = 0.7237065`; 3 Branch-B finalists span `0.723725..0.723820`, `SD = 0.000048`, cross-platform `|dL_lin_mac|` `SD = 1.19e-6`, `max = 2.96e-6`).
- **`mhd_stable`:** **`HV_2d = 291.272030`** across a certified `244`-pt 3-species (`NFP in {2, 3, 4}`) Pareto front on Linux `x86_64` `vmecpp==0.4.11` (`max_feas = 0.008999 <= 0.0092`, `max_fsq = 9.9999e-16`; `+5.7713 HV` vs. live `#1 sl8rv = 285.5007`, `729` pts; submitted `2026-12-23T00:28:31Z` to `constellaration-bench-submissions` under `mizopl`, queued; all-`15` `NFP = 2` `IQR = [0.00775, 0.00829]`, `SD = 0.00052`). Exact DP `K = 30` scores **`286.2729 HV`** (`24x` fewer pts). Parquet mirror: [Mizopl/constellaration-coldstart-pareto](https://huggingface.co/datasets/Mizopl/constellaration-coldstart-pareto).

## Limitations First

- **Vacuum ideal-MHD scope only (`0` finite-beta, `0` coilsets):** Evaluates fixed-boundary vacuum `VMEC++` equilibria (`pressure = 0`) using magnetic-well (`W >= 0`) and flux-compression proxies, not resistive/ballooning stability, neoclassical transport, or 3D superconducting coil synthesis (`CoilStellaration`, `arXiv:2611.12689`, and finite-beta tracks are outside scope).
- **Tight feasibility cushion on `simple_to_build`:** Winner `c3_p1_lam0.8` (`0.7238196773`) sits at `feas = 0.009998005` (`1.995e-6` below `0.01`) and trades `-0.00859` on dense-grid `L_52` (`14.03491`) vs. control (`14.04349`).
- **Discrete Riemann staircase & `NFP = 2` ablation on `mhd_stable`:** At `n = 244` (`HV_2d = 291.2720`), the smooth trapezoid envelope is `292.5961 HV` (`1.3241 HV` grid-discretization gap); restricting to `feas <= 0.0085` gives `290.5053 HV` (`225` pts across all certified candidates; `290.4449` on the released subset). Excluding newly certified `NFP = 2` points above `A = 5.30` yields `290.5633 HV` (`+5.0626` vs. `sl8rv`), while restricting strictly to `NFP in {3, 4}` yields **`282.6733 HV`** (`-2.8273` vs. `sl8rv`, confirming the compact `NFP = 2` branch drives the margin over `285.50`).
- **Cross-version `vmecpp` divergence on compact `NFP = 2`:** Compact `NFP = 2` equilibria (`A >= 5.88`) can fail under `vmecpp==0.4.11` unless reparameterized via pure-poloidal `l = 0` ($\theta_{\mathrm{old}} = \theta_{\mathrm{new}} + 0.12\sin\theta_{\mathrm{new}}$), and even after `l = 0`, `vmecpp 0.4.11` shifts `L_grad_B` by `-0.15..-0.51` below `0.9.5`. All `15` `NFP = 2` entries (and all `244` front entries) were therefore certified directly on unmodified Linux `vmecpp==0.4.11`.
- **Documented falsifications:** `50 / 59` logged formal trials missed their strict atomic targets, including `3` falsified `simple_to_build` macro-escapes (`NFP = 4` `10.92`, `neon4` `13.284`, `S1e` dual-lift `14.29`), `0/14` non-`l=0` `NFP = 2` convergences, and dead-end HPC probes (`ns = 51` adjoint `cos = 0.56`, sparse LU `99%` dense). Full post-mortem in [`HOW_WE_BUILT_IT.md`](./HOW_WE_BUILT_IT.md).

## In Plain Language

Stellarators confine fusion plasma using twisted 3D external coils, trading tokamak current disruptions for a hard 3D shape-optimization problem: maximize coil-to-plasma clearance (**`L_grad_B`**) inside a **compact torus (low aspect ratio `A`)** while confining trapped particles (**quasi-isodynamicity `log10_qi`**, bounded **mirror ratio**) and keeping an MHD-stabilizing **vacuum magnetic well (`W >= 0`)**.

Instead of black-box search over `130..550` Fourier harmonics, our pipeline differentiates implicitly through `VMEC++` and solves regularized local subproblems (complete algorithmic spec in [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md); candid failure log & agentic guidelines in [`HOW_WE_BUILT_IT.md`](./HOW_WE_BUILT_IT.md)):
1. **Implicit Adjoint `VMEC++` + Pure-JAX Boozer (`engine_v2/vmec_adjoint.py`):** Batched transpose LU solves (`mmap.close()` RAM reclamation) with drift-adaptive cold re-anchoring (`|dLw| > 0.025`).
2. **8-Bin Secant PWL Sobolev-QP + 1-Step Fletcher SOC (`mhd_epigraph_lp_v72.py`):** Scales Fourier steps by `a0 / min(1+m^2+n^2, 5.0)` for core modes (`m, |n| <= 3`), solving a `0.2s` HiGHS epigraph LP and bending nonlinear `log10_qi`/`well` curvature back onto the feasible manifold at `0` extra adjoints (`50%` SOC rescue rate).
3. **3-Species Phase Geometry (`NFP = 2, 3, 4`):** Pure-poloidal `l = 0` reparameterization unlocks compact `NFP = 2` (`A = 4.91..6.28`, below the `A = 5.708` public floor); co-helical `(R22+d, Z22-d)` shaping and zero-step `m >= 1` radial-shrink deepen `vacuum_well` across `141/141` `NFP = 3/4` shifts.
4. **Upstream Diagnostics & Exact `K`-Subset DP (`tools/select_optimal_k_pareto.py`):** Documents `constellaration==0.2.6` silent `m == mpol` row truncation, `vmecpp 0.4.11`-compat flags (`lambda_precondition_checkerboard_terms = -1.0`, `backup_evaluated_state = False`), and an exact $O(K N^2)$ DP for `constellaration-bench-v2` (`MAX_DESIGNS = 20`, recovering `+2.18 HV` over `PR #228` uniform-`A` subsampling).

**Central Files:** [`engine_v2/vmec_adjoint.py`](./engine_v2/vmec_adjoint.py) (implicit PDE adjoint), [`mhd_epigraph_lp_v72.py`](./mhd_epigraph_lp_v72.py) (Sobolev-QP + SOC), [`verify_constellaration_oracle.py`](./verify_constellaration_oracle.py) (cold verifier + 3-vector crash test), and [`tools/select_optimal_k_pareto.py`](./tools/select_optimal_k_pareto.py) (exact `K`-subset DP).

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
    <img alt="Certified 3-species mhd_stable Pareto phase diagram across NFP = 2, 3, and 4" src="./assets/fig1_phase_diagram_nfp234_light.svg" width="840">
  </picture>
  <br>
  <em><b>Figure 1: Certified 3-Species mhd_stable Pareto Phase Diagram</b> (<a href="./assets/fig1_phase_diagram_nfp234_dark.svg">Dark</a> · <a href="./assets/fig1_phase_diagram_nfp234_light.svg">Light</a>). Linux <code>vmecpp==0.4.11</code> front (<code>n = 244</code>, <code>HV_2d = 291.2720</code>, <code>max_feas = 0.008999</code>) spanning compact <code>NFP = 2</code> below <code>A = 5.708</code>, <code>NFP = 3</code> bridge, and <code>NFP = 4</code> up to <code>L = 32.73</code>.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig2_progression_and_dp20_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig2_progression_and_dp20_light.svg">
    <img alt="Cold-start benchmark progression and exact O(K N^2) DP vs uniform-A subsampling" src="./assets/fig2_progression_and_dp20_light.svg" width="840">
  </picture>
  <br>
  <em><b>Figure 2: Cold-Start Progression and Exact K-Subset DP</b> (<a href="./assets/fig2_progression_and_dp20_dark.svg">Dark</a> · <a href="./assets/fig2_progression_and_dp20_light.svg">Light</a>). Panel A compares <code>mhd_stable</code> and <code>simple_to_build</code> against public baselines; Panel B shows exact <code>O(K N^2)</code> DP recovering <code>+2.18 HV</code> at <code>K = 20</code> over <code>PR #228</code> uniform-<code>A</code> subsampling.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig3_diagnostics_and_falsifications_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig3_diagnostics_and_falsifications_light.svg">
    <img alt="Upstream simulator diagnostics and falsified simple_to_build escape basins" src="./assets/fig3_diagnostics_and_falsifications_light.svg" width="840">
  </picture>
  <br>
  <em><b>Figure 3: Upstream Diagnostics and Controlled Falsifications</b> (<a href="./assets/fig3_diagnostics_and_falsifications_dark.svg">Dark</a> · <a href="./assets/fig3_diagnostics_and_falsifications_light.svg">Light</a>). Panel A: silent <code>m == mpol</code> truncation and <code>19/19</code> <code>l = 0</code> <code>NFP = 2</code> Linux convergence. Panel B: three falsified <code>simple_to_build</code> escape basins vs. Branch-B optimum (<code>14.4764</code>).</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig4_campaign_bet_tree_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig4_campaign_bet_tree_light.svg">
    <img alt="Arbor Scientiae research tree spotlighting the proxima-constellaration crown branch, compute halos, dead ends, and rule loops" src="./assets/fig4_campaign_bet_tree_light.svg" width="840">
  </picture>
  <br>
  <em><b>Figure 4: Arbor Scientiae Crown Spotlight (<code>proxima-constellaration</code>)</b> (<a href="./assets/fig4_campaign_bet_tree_dark.svg">Dark</a> · <a href="./assets/fig4_campaign_bet_tree_light.svg">Light</a>). Exported via <code>arbor_scientiae</code>: stepped living path, compute halos (local + Colab), recoils, dead ends (<code>x</code>), and sibling <code>proxima-s2b-world1</code> &amp; <code>proxima-stack-turbo</code> branches.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
    <img alt="Monochrome Obsidian vault constellation illuminating the Proxima ConStellaration anchor node" src="./assets/we_star_constellation_light.svg" width="520">
  </picture>
  <br>
  <em><b>Figure 5: we* Knowledge Constellation &amp; Central-File Reticle</b> (<a href="./assets/we_star_constellation_dark.svg">Dark</a> · <a href="./assets/we_star_constellation_light.svg">Light</a>). Position of the ConStellaration campaign and central file <code>engine_v2/vmec_adjoint.py</code> inside the wider <code>we*</code> vault graph.</em>
</p>

---

## 1. Certified Results (`Linux x86_64`, `constellaration==0.2.6`, `vmecpp==0.4.11`)

| Track / Entry | Provenance | Boundaries | Metric (`0.4.11`) | Delta vs. Ref `#1` | Notes / Dispersion |
| :--- | :--- | ---: | ---: | ---: | :--- |
| `simple_to_build`: `scadena-pf` | NeurIPS-25 baseline | `1` | `0.430720` | `-0.292986` | Nevergrad ALM |
| `simple_to_build`: `jindongdong` (`#2`) | Public HF (`12-20`) | `1` | `0.723706` | `0.000000` | `L_26 = 14.4741` (prior `#1`) |
| **`simple_to_build`: `we*` (`mizopl` `#1/143`)** | **Track-A Cold-Start** | **`1`** | **`0.723820`** | **`+0.000113`** | `L_26=14.4764`, `feas=0.009998`, 3-fin `SD=4.8e-5` |
| `mhd_stable`: `scadena-pf` | NeurIPS-25 baseline | multi | `129.7960` | `-155.7047` | `NFP in {3, 4}` |
| `mhd_stable`: `SII-LWY` (`#2`) | Public HF (`11-11`) | multi | `285.2709` | `-0.2298` | `0` pts `< 5.708` |
| `mhd_stable`: `sl8rv` (live `#1`) | Public HF (`12-17`) | `729` | `285.5007` | `0.0000` | `0` pts `< 5.71` (current live `#1`) |
| `mhd_stable`: `we*` `NFP in {3, 4}` only | Track-A Cold-Start | `229` | `282.6733` | `-2.8273` | Honest ablation excluding `NFP = 2` |
| `mhd_stable`: `we*` Exact DP `K = 20` | Track-A Cold-Start | `20` | `282.8716` | `-2.6291` | `+2.1751 HV` vs. `PR #228` uniform-`A` |
| `mhd_stable`: `we*` Exact DP `K = 30` | Track-A Cold-Start | `30` | **`286.2729`** | **`+0.7723`** | `24x` fewer boundaries than `sl8rv` |
| **`mhd_stable`: `we*` Full Front** | **Track-A Cold-Start** | **`244`** | **`291.2720`** | **`+5.7713`** | Trap `292.5961`; `<=0.0085`: `290.5053` all (`290.4449` sub) |

**3-Species Phase Breakdown (`mhd_stable`, `n = 244`):** `NFP = 2`: `15` pts (`A = 4.91..6.28`, `L = 3.32..6.05`) · `NFP = 3`: `102` pts (`A = 6.41..12.15`, `L = 7.13..17.40`) · `NFP = 4`: `127` pts (`A = 11.87..20.00`, `L = 16.79..32.73`).

---

## 2. Package Contents

| Path | Role |
| :--- | :--- |
| [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md) | Complete algorithmic specification (equations, signs, 8-bin PWL-QP, Fletcher SOC, `l = 0`, DP) |
| [`HOW_WE_BUILT_IT.md`](./HOW_WE_BUILT_IT.md) | Honest failure log (7 simulator/optimizer traps, dead ends, stopping rule) + 6 agentic workflow lessons |
| [`engine_v2/`](./engine_v2/) & [`mhd_epigraph_lp_v72.py`](./mhd_epigraph_lp_v72.py) | Reference solver modules (Enzyme `vmecpp>=0.9.5` + local shims; full clean-room spec in `HOW_IT_WORKS.md`) |
| [`verify_constellaration_oracle.py`](./verify_constellaration_oracle.py) | Standalone turnkey `constellaration==0.2.6` verifier, `0.4.11`-compat bridge, HF `list[str]` check, `--crash-test` |
| [`tools/select_optimal_k_pareto.py`](./tools/select_optimal_k_pareto.py) | Standalone turnkey exact $O(K N^2)$ `K`-subset DP selector + `PR #228` comparison |
| [`results/`](./results/) & [`assets/`](./assets/) | Certified JSONs (`dp20_v2.json` is `v1` `list[str]`; wrap `{"boundary": ...}` for `v2`), 10 SVGs; Parquet mirror on [HF Dataset](https://huggingface.co/datasets/Mizopl/constellaration-coldstart-pareto) |

---

<sub>MIT License · engineered and verified by <b>we*</b> (PROOFER v26 powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
