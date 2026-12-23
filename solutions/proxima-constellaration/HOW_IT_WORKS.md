# How It Works: Complete Algorithmic Specification for Cold-Start Differentiable QI Stellarator Optimization

This document is a **complete, self-contained algorithmic specification** for our ConStellaration solver (`engine_v2/`, `mhd_epigraph_lp_v72.py`, and `tools/select_optimal_k_pareto.py`). Every array layout, DOF count, normalization denominator, sign convention, LP/QP variable block, update rule, and convergence flag needed to re-implement a working solver from scratch without reading our source code is given below.

### Architecture & Compute Loop Topology

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig6_algorithm_loop_topology_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig6_algorithm_loop_topology_light.svg">
    <img alt="Dual-loop optimization and verification architecture with measured timings" src="./assets/fig6_algorithm_loop_topology_light.svg" width="840">
  </picture>
  <br>
  <em><b>Algorithm Architecture &amp; Compute Topology</b> (<a href="./assets/fig6_algorithm_loop_topology_dark.svg">Dark</a> · <a href="./assets/fig6_algorithm_loop_topology_light.svg">Light</a>). Each local outer step takes ~25–35 s (warm equilibrium ~4.3 s, Enzyme implicit adjoint + Fortran mmap Block-LU ~18–22 s, 8-segment Sobolev LP ~0.2 s, line search + 1-step Fletcher SOC ~4–12 s; 30–40 steps ~15–25 min/wave across 3–5 parallel slots). Banked waves are certified independently on Linux x86_64 <code>vmecpp==0.4.11</code> (~8–15 min/wave) and fed back through geometric operators to fill aspect-ratio gaps.</em>
</p>

---

## 1. Decision Vector, Array Layout, Safe Mode Truncation, and Spectral Scaling

A stellarator-symmetric `SurfaceRZFourier` plasma boundary with $N_{\mathrm{fp}}$ field periods is represented by two 2D coefficient arrays `r_cos` ($R_{m,n}^c$) and `z_sin` ($Z_{m,n}^s$) of shape `(mpol, 2 * ntor + 1)`, with row index $m \in \{0, \dots, M - 1\}$ and column index $j_n = n + N$ for $n \in \{-N, \dots, +N\}$ (ordered ascending from $-N$ to $+N$):

$$R(\theta, \phi) = \sum_{m=0}^{M-1} \sum_{n=-N}^{N} R_{m,n}^c \cos(m\theta - N_{\mathrm{fp}} n \phi), \qquad Z(\theta, \phi) = \sum_{m=0}^{M-1} \sum_{n=-N}^{N} Z_{m,n}^s \sin(m\theta - N_{\mathrm{fp}} n \phi)$$

1. **Truncation-safe dimensions (`constellaration==0.2.6` trap):** Always enforce $M \le 10$ (poloidal indices $m \in \{0, 1, \dots, 9\}$). In `constellaration==0.2.6`, `mpol = max(10, largest_m)` is passed to `resize_2d_coeff(..., mpol, ntor)`, which allocates `mpol` rows (`0..mpol-1`) and silently zeroes row $m = \mathrm{mpol}$ whenever `largest_m >= 10`. Toroidal harmonics can safely be lifted to $N = 12$ (`simple_to_build`) or $N = 14$ (`mhd_stable`).
2. **Active DOF mask & flat packing order:** Stack `[r_cos, z_sin]` into shape `(2, M, 2N + 1)` and exclude $(m = 0, n \le 0)$ in both components, fixing major radius $R_{0,0}^c = 1.0$ and $Z_{0,0}^s = 0.0$. Pack active DOFs in C-order (`np.nonzero(mask)`), yielding `[R^c_active..., Z^s_active...]`. Total free parameters:
   $$n_{\mathrm{dof}} = 2 \cdot \big(N + (M - 1)(2N + 1)\big)$$
   For $M = 10, N = 14$: $n_{\mathrm{dof}} = 2 \cdot (14 + 9 \cdot 29) = \mathbf{550}$. For $M = 10, N = 12$: $n_{\mathrm{dof}} = 2 \cdot (12 + 9 \cdot 25) = \mathbf{474}$.
3. **Minor-radius-aware Sobolev spectral scaling:**
   - Raw spectral weight: $w_{m,n} = 1 + m^2 + n^2$.
   - Core low-mode cap (`sob_low_cap = 5.0`) so shaping modes ($m \le 3$ and $|n| \le 3$) are not over-damped relative to $(1, 0)$:
     $$\tilde{w}_{m,n} = \begin{cases} \min(1 + m^2 + n^2,\; 5.0), & \text{if } m \le 3 \text{ and } |n| \le 3 \\ 1 + m^2 + n^2, & \text{otherwise} \end{cases}$$
   - Minor-radius scale $a_0 = \max\!\big(0.025,\; \tfrac{1}{2}(|R_{1,0}^c| + |Z_{1,0}^s|)\big)$ (where $(1, 0)$ sits at array index `[1, N]`) and per-mode base scale (`base_scale`):
     $$\sigma_{\mathrm{base},j} = \frac{a_0}{\tilde{w}_j}$$
   - High-mode diagnostic mask (`hi_mask`): $\mathcal{I}_{\mathrm{hi}} = \{j : (m \ge 4) \lor (|n| \ge 5)\}$; high-mode curvature energy fraction (`hi_frac`): $f_{\mathrm{hi}} = \frac{\sum_{j \in \mathcal{I}_{\mathrm{hi}}} (w_j \Delta x_j)^2}{\sum_j (w_j \Delta x_j)^2}$. In Sobolev-QP mode, `hi_frac` is a logged telemetry diagnostic; in L1-LP fallback / `REC` mode, if `hi_frac > 0.70` (`0.72` in `REC`), `eff_scale[hi_mask]` is damped iteratively (`hi_damp *= 0.5` up to `5` retries) until `hi_frac <= cap`.

---

## 2. Exact `vmecpp` Compatibility Flags and Implicit Adjoint Differentiation

### 2.1 Cross-Version `vmecpp==0.4.11` Parity Bridge
Official `constellaration==0.2.6` grades on Linux `x86_64` with `vmecpp==0.4.11` and `booz-xform==0.0.9`. On newer `vmecpp >= 0.9.x` wheels (such as macOS `arm64` `vmecpp==0.9.5`), two changed defaults shift feasibility by `~3e-5` near active boundaries. Apply both flags to every `VmecInput` (`always_fix_m1_gauge = False`, `ns_array = (25, 51, 99)`, `ftol_array = (1e-17, 1e-17, 1e-15)`, `niter_array = (2000, 2000, 35000)`, `delt = 0.50`):
- `lambda_precondition_checkerboard_terms = -1.0` (overrides `0.9.x` default `0.001`),
- `backup_evaluated_state = False` (overrides `0.9.x` default `True`).

With these two settings and pure-JAX `booz_xform_jax` (`trig_f32 = False`, `jax_enable_x64 = True`), local evaluations match unmodified Linux `vmecpp==0.4.11` to `~1e-7` in `L_grad_B` and `~1e-15` in `feasibility` on `simple_to_build` and `NFP in {3, 4}`.

### 2.2 Implicit Adjoint PDE Solve via Enzyme-Enabled `vmecpp`
At a converged `ns = 99` `VMEC++` equilibrium $\mathbf{F}(\mathbf{x}^*(\mathbf{p}), \mathbf{p}) = \mathbf{0}$, `vmecpp >= 0.9.5` exposes exact Enzyme-differentiated C++ bindings on `vmecpp.VmecModel`: `exact_force_jacobian` (block-tridiagonal $\partial\mathbf{F}/\partial\mathbf{x}$), `exact_hessian_vector_product_transpose`, and `geometry_state_vjp` (mapping adjoint state $\boldsymbol{\lambda}$ to boundary harmonic sensitivities $\partial\mathbf{F}/\partial\mathbf{p}$). We factorize $\partial\mathbf{F}/\partial\mathbf{x}$ once in Fortran-contiguous FP64 Block-Thomas LU (`mmap`-backed buffers explicitly released via `mmap.close()` between runs on macOS), and solve one batched transpose system for all scalar functionals $g_k(\mathbf{x}^*, \mathbf{p})$:

$$\left(\frac{\partial \mathbf{F}}{\partial \mathbf{x}}\right)^\top \boldsymbol{\lambda}_k = \left(\frac{\partial g_k}{\partial \mathbf{x}}\right)^\top, \qquad \frac{\mathrm{d} g_k}{\mathrm{d} \mathbf{p}} = \frac{\partial g_k}{\partial \mathbf{p}} - \boldsymbol{\lambda}_k^\top \frac{\partial \mathbf{F}}{\partial \mathbf{p}}$$

**Dual-Stream Warm Screens & Drift-Adaptive Cold Re-Anchoring:** Maintain two isolated `HotRestartState` streams (`f -> f` for feasibility/line-search screens at `ns = (99,)`, `ftol = 1e-13`, `niter = 15000`, and `g -> g` for adjoint evaluation) while tracking exact cold equilibria (`ns = (25, 51, 99)`, `ftol = 1e-15`, `fsq <= 1e-14`) separately. Initialize `phiedge` from `constellaration.mhd.ideal_mhd_parameters.boundary_to_ideal_mhd_parameters(surf)` and refresh it on every cold re-anchor. Run an exact cold confirm every `cold_every = 6` steps (or whenever a candidate beats the current incumbent); if warm-minus-cold drift `dLw = L_warm - L_cold` satisfies `|dLw| > 0.025`, immediately re-anchor the step baseline to the cold equilibrium.

---

## 3. Active-Set Selection, Constraint Normalization, and Exact Epigraph Linearization

### 3.1 Adaptive Active-Set `noNMS` Valley Selector (`K = 120` on `mhd_stable`, `180..400` on `simple_to_build`)
The objective is $\min_{(\theta_i, \phi_j)} L_{\nabla B}(\theta_i, \phi_j)$ over the `26 x 26` grid (unique rows `i in 0..24` dropping duplicate $\theta = 2\pi$, columns `j in 0..25` spanning one half-period in $\phi$). Select active valley indices $\mathcal{A}_k$ in four strict tiers:
1. **Tier 1:** Exact global minimum index on the unique `25 x 26` grid (`L_min`).
2. **Tier 2:** Retained indices from step $k - 1$ (not already picked in Tier 1) satisfying $L_i \le L_{\min} + 1.5$, sorted **ascending by current $L_i$**, capped at `keep_cap = max(1, (2 * K) // 3)` additional indices (Tier 1 does not count against `keep_cap`). Set `prev_sel_idx = None` inside stateless L-BFGS-B line searches.
3. **Tier 3:** All `nms_radius = 0` strict 8-neighbor local minima, **periodic in $\theta$ (`(i + di) % 25`) and non-periodic clamped in $\phi$ (`0 <= j + dj < 26`)**, sorted ascending by $L$.
4. **Tier 4:** Remaining lowest unique grid points sorted ascending by $L$ until $|\mathcal{A}_k| = K$.

Line search always evaluates the **exact full-grid minimum** over all `25 x 26` unique points. In optional `bulk_lift` mode, add a scalar bulk plateau row $L_{\mathrm{bulk}} = \mathrm{mean}(L_{p15..p60})$ directly to the LP objective as `-t - beta_bulk * (J_bulk @ dx)` ($\beta_{\mathrm{bulk}} \in [0.6, 0.8]$).

### 3.2 Exact Constraint Normalizations (`mhd_stable` and `simple_to_build`)
- **`mhd_stable` (6 inequalities $\mathbf{c}(\mathbf{x}) \le \mathbf{0}$, official $\mathrm{feas} = \max(0, \max_r c_r) \le 0.01$):**
  Given target vector $\mathbf{t} = (t_0, \dots, t_5)$:
  $$c_0 = \frac{A - t_0}{10.0}, \quad c_1 = \frac{t_1 - \iota_{\mathrm{edge}}/N_{\mathrm{fp}}}{0.25}, \quad c_2 = \frac{\log_{10}\mathrm{QI} - t_2}{3.50},$$
  $$c_3 = \frac{M_{\mathrm{mir}} - t_3}{0.25}, \quad c_4 = \frac{\mathrm{fc} - t_4}{0.90}, \quad c_5 = \frac{t_5 - W_{\mathrm{well}}}{0.10}$$
  - **Official / `snap_feas` targets:** $\mathbf{t} = (A_{\mathrm{cap}},\, 0.25,\, -3.50,\, 0.25,\, 0.90,\, 0.0)$, `cm_vec = [0, 0, 0, 0, 0, 0]`.
  - **`climb_L` targets (optimizing up to `feas_cap`, denoted $f_{\mathrm{cap}} = 0.0085$):** `feas_cap` is absorbed directly into $\mathbf{t}$:
    $$\mathbf{t}_{\mathrm{climb}} = \big(A_{\mathrm{cap}},\; 0.25(1 - f_{\mathrm{cap}}),\; -3.50(1 - f_{\mathrm{cap}}),\; 0.25(1 + f_{\mathrm{cap}}),\; 0.90(1 + f_{\mathrm{cap}}),\; -0.10\,f_{\mathrm{cap}}\big)$$
    so `c_r <= 0` already enforces `feas <= feas_cap`. The nonnegative inward safety buffer vector `cm_vec` is `[2e-5/10.0, 0.0, buf_lqi/3.50, buf_mir/0.25, buf_fc/0.90, buf_well/0.10]` (default buffers `0.0`, optional tiny inward padding `~1e-4..1e-3`).
- **`simple_to_build` (5 inequalities, official $\mathrm{feas} = \max(0, \max_r c_r) \le 0.01$):**
  $$c_0 = \frac{A - 10.0}{10.0}, \quad c_1 = \frac{0.25 - \iota_{\mathrm{edge}}/N_{\mathrm{fp}}}{0.25}, \quad c_2 = \frac{\log_{10}\mathrm{QI} + 4.0}{4.0}, \quad c_3 = \frac{M_{\mathrm{mir}} - 0.20}{0.20}, \quad c_4 = \frac{\mathrm{el} - 5.0}{5.0}$$
  with official score `score = L_grad_B / 20.0` if `feas <= 0.01`, else `0.0`.

### 3.3 Exact Mirror ($|B|$) and QI Auxiliary Epigraph Rows
*(Denominators `0.25` and `3.50` below are for `mhd_stable`; on `simple_to_build`, replace them with `0.20` and `4.0` respectively.)*
1. **Mirror ratio ($r = 3$, replaces raw linearized row $r = 3$):** On the Boozer plasma edge flux surface (`s = 1` / last half-grid surface), extract the top $K_{\mathrm{hi}} = 16$ (`bv_hi`, vector $\mathbf{B}_{\mathrm{hi}}$, Jacobian `J_Bhi`) and bottom $K_{\mathrm{lo}} = 48$ (`bv_lo`, vector $\mathbf{B}_{\mathrm{lo}}$, Jacobian `J_Blo`) unique $|B|$ extrema, with $b_{\mathrm{hi},0} = \max(\mathbf{B}_{\mathrm{hi}})$, $b_{\mathrm{lo},0} = \min(\mathbf{B}_{\mathrm{lo}})$, $a_{\mathrm{hi}} = \frac{2 b_{\mathrm{lo},0}}{(b_{\mathrm{hi},0} + b_{\mathrm{lo},0})^2 \cdot 0.25} > 0$, $a_{\mathrm{lo}} = \frac{-2 b_{\mathrm{hi},0}}{(b_{\mathrm{hi},0} + b_{\mathrm{lo},0})^2 \cdot 0.25} < 0$. Introduce **absolute** scalar variables $b_{\mathrm{hi}} \in [b_{\mathrm{hi},0} - 0.15, b_{\mathrm{hi},0} + 0.15]$ and $b_{\mathrm{lo}} \in [b_{\mathrm{lo},0} - 0.15, b_{\mathrm{lo},0} + 0.15]$ with exact LP rows:
   $$a_{\mathrm{hi}} b_{\mathrm{hi}} + a_{\mathrm{lo}} b_{\mathrm{lo}} - s_3 \le c_{\mathrm{rhs},3} + a_{\mathrm{hi}} b_{\mathrm{hi},0} + a_{\mathrm{lo}} b_{\mathrm{lo},0}$$
   $$\mathbf{J}_{B,\mathrm{hi},i}\Delta\mathbf{x} - b_{\mathrm{hi}} \le -B_{\mathrm{hi},i} \quad (i = 1 \dots 16), \qquad -\mathbf{J}_{B,\mathrm{lo},i}\Delta\mathbf{x} + b_{\mathrm{lo}} \le B_{\mathrm{lo},i} \quad (i = 1 \dots 48)$$
2. **QI field-strength extrema ($r = 2$, augments smooth Jacobian $\mathbf{J}_{c,2}^{\mathrm{smooth}}$):** In `constellaration.omnigeneity.qi`, $\log_{10}\mathrm{QI}$ depends smoothly on Boozer $|B|(\alpha, \varphi)$ on the `45 x 301` field-line grid *except* through its global extrema $f_{\max,0} = \max |B|$ and $f_{\min,0} = \min |B|$ used to normalize the QI well depth. Split the total derivative via reverse-mode AD into the unmutated smooth part $\mathbf{J}_{c,2}^{\mathrm{smooth}}$ (holding $f_{\max}, f_{\min}$ fixed) plus scalar chain-rule sensitivities $c_{\max,s} = \frac{1}{3.50}\frac{\partial \log_{10}\mathrm{QI}}{\partial f_{\max}}$ and $c_{\min,s} = \frac{1}{3.50}\frac{\partial \log_{10}\mathrm{QI}}{\partial f_{\min}}$. Extract the top $K_{q,\mathrm{hi}} = 10$ (`qv_hi`, sorted descending so $Q_{\mathrm{hi},0} = f_{\max,0}$, Jacobian `J_Qhi`) and bottom $K_{q,\mathrm{lo}} = 8$ (`qv_lo`, sorted ascending so $Q_{\mathrm{lo},0} = f_{\min,0}$, Jacobian `J_Qlo`) extrema and apply sign-generalized conservative guards (zero Goodharting for any sign):
   - **Upper extremum (`q_hi`):** Activate the epigraph variable $q_{\mathrm{hi}} \in [f_{\max,0} - 0.15, f_{\max,0} + 0.15]$ **only when $c_{\max,s} > 0$**, setting the LP row Jacobian $\mathbf{J}_{c,2}^{\mathrm{LP}} = \mathbf{J}_{c,2}^{\mathrm{smooth}}$, adding $+c_{\max,s} q_{\mathrm{hi}}$ to the LHS and $+c_{\max,s} f_{\max,0}$ to the RHS of row $r = 2$ along with $\mathbf{J}_{Q,\mathrm{hi},i}\Delta\mathbf{x} - q_{\mathrm{hi}} \le -Q_{\mathrm{hi},i}$ ($i = 1 \dots 10$). If $c_{\max,s} \le 0$, omit $q_{\mathrm{hi}}$ and build a separate folded LP row Jacobian $\mathbf{J}_{c,2}^{\mathrm{LP}} = \mathbf{J}_{c,2}^{\mathrm{smooth}} + c_{\max,s}\mathbf{J}_{Q,\mathrm{hi},0}$ (never mutating $\mathbf{J}_{c,2}^{\mathrm{smooth}}$).
   - **Lower extremum (`q_lo`):** Introduce $q_{\mathrm{lo}} \in [\min(f_{\min,0}, \min Q_{\mathrm{lo}}) - 0.15,\; \max(f_{\min,0}, \max Q_{\mathrm{lo}}) + 0.15]$ with $+c_{\min,s} q_{\mathrm{lo}}$ on LHS and $+c_{\min,s} f_{\min,0}$ on RHS of row $r = 2$. If $c_{\min,s} > 0$, enforce the upper-epigraph guard $\mathbf{J}_{Q,\mathrm{lo},i}\Delta\mathbf{x} - q_{\mathrm{lo}} \le -Q_{\mathrm{lo},i}$; if $c_{\min,s} < 0$, enforce the lower-epigraph guard $-\mathbf{J}_{Q,\mathrm{lo},i}\Delta\mathbf{x} + q_{\mathrm{lo}} \le Q_{\mathrm{lo},i}$ ($i = 1 \dots 8$).
   - **Combined row $r = 2$ (when both epigraphs are active):**
     $$\mathbf{J}_{c,2}^{\mathrm{LP}}\Delta\mathbf{x} + c_{\max,s} q_{\mathrm{hi}} + c_{\min,s} q_{\mathrm{lo}} - s_2 \le c_{\mathrm{rhs},2} + c_{\max,s} f_{\max,0} + c_{\min,s} f_{\min,0}$$

---

## 4. 8-Bin Secant PWL Sobolev-QP, 1-Step Fletcher SOC, Cliff Cuts, and `REC` Mode

### 4.1 8-Bin Strictly-Convex Secant PWL Sobolev-QP (`climb_L`, `~0.2s` in HiGHS)
Step size in Sobolev-QP mode is governed strictly by `u_box = 2.5e-2` and penalty weight `lam_cur` (the separate `trust in [5e-5, 8e-3]` variable is used **only** in the L1-LP fallback and `REC` mode, never mixed into `u_box`). Define $u_j = \Delta x_j / \sigma_{\mathrm{base},j}$, $v_j = u_j / u_{\mathrm{box}} \in [-1, 1]$, and effective scale (`eff_scale`) $\sigma_{\mathrm{eff},j} = u_{\mathrm{box}} \cdot \sigma_{\mathrm{base},j}$ so $\Delta x_j = \sigma_{\mathrm{eff},j} \cdot v_j$. Using $K_{\mathrm{bin}} = 8$ knots $\boldsymbol{\tau} = (0.0, 0.005, 0.02, 0.05, 0.12, 0.25, 0.45, 0.70, 1.0)$ with widths $\Delta\tau_k = \tau_{k+1} - \tau_k$ and secant slopes $s_k = \tau_k + \tau_{k+1}$, decompose $v_j = \sum_{k=0}^{7} (d^+_{k,j} - d^-_{k,j})$ ($0 \le d^\pm_{k,j} \le \Delta\tau_k$) and solve:

$$\min_{\mathbf{v},\, \mathbf{d}^\pm,\, t,\, \mathbf{s} \ge 0} \; -t + 4500 \sum_{r=0}^{5} s_r + 50000 \sum_{c} s_{\mathrm{cut}, c} + \frac{1}{2} \lambda_{\mathrm{sob}} u_{\mathrm{box}}^2 \sum_{j=1}^{n_{\mathrm{dof}}} \tilde{w}_j^{\,p} \sum_{k=0}^{7} (\tau_k + \tau_{k+1})\big(d^+_{k,j} + d^-_{k,j}\big)$$

subject to:
- $L_{\mathrm{eff}, i} + \mathbf{J}_{L, i} (\boldsymbol{\sigma}_{\mathrm{eff}} \odot \mathbf{v}) \ge t$ for all $i \in \mathcal{A}_k$, with $t \in [\min L_{\mathrm{eff}} - 5.0,\, \min L_{\mathrm{eff}} + 1.50]$,
- Linearized constraints `r in {0, 1, 4, 5}`: $\mathbf{J}_{c,r}(\boldsymbol{\sigma}_{\mathrm{eff}} \odot \mathbf{v}) - s_r \le c_{\mathrm{rhs},r}$ where $c_{\mathrm{rhs},r} = -(c_r + c_{\mathrm{margin},r} + r_{c,r})$,
- Mirror (`r = 3`) and QI (`r = 2`) epigraph rows from Section 3.3,
- **Persistent half-space `cliff_cuts` (FIFO last `16` cuts):** Triggered one-sided whenever `dLw = L_warm - L_cold > 0.15` on a failed step from $\mathbf{x}_{\mathrm{anchor}}$ to $\mathbf{x}_{\mathrm{fail}}$. With Euclidean unit vector $\hat{\mathbf{v}} = (\mathbf{x}_{\mathrm{fail}} - \mathbf{x}_{\mathrm{anchor}}) / \|\mathbf{x}_{\mathrm{fail}} - \mathbf{x}_{\mathrm{anchor}}\|_2$ and backoff fraction `frac = 0.25`:
  $$\frac{(\hat{\mathbf{v}} \odot \boldsymbol{\sigma}_{\mathrm{eff}})^\top \mathbf{v}}{\gamma} - s_{\mathrm{cut}} \le \frac{\mathrm{frac}\|\mathbf{x}_{\mathrm{fail}} - \mathbf{x}_{\mathrm{anchor}}\|_2 - \hat{\mathbf{v}}^\top (\mathbf{x}_{\mathrm{cur}} - \mathbf{x}_{\mathrm{anchor}})}{\gamma}, \qquad \gamma = \max_j |\hat{v}_j \sigma_{\mathrm{eff},j}|$$

### 4.2 1-Step Fletcher Second-Order Correction (SOC, Zero Extra Adjoints)
- **Trigger inside the backtracking loop:** During `climb_L`, first run the direct backtracking loop over $\alpha \in [1.0, 0.55, 0.25, 0.125]$, caching warm trial states `(L26_grid, sc)` for `alpha in (1.0, 0.55)` whenever `fsq_max < 1e-12`. Early-break immediately at $\alpha = 1.0$ if `feas <= feas_cap - 0.0005`, `A <= A_cap + tol` (`tol = 1e-4`), and `L_new > L_cur + 0.05`. If $\alpha = 1.0$ does **not** early-break, run SOC sequentially for `a_soc in (1.0, 0.55)` over cached states satisfying `feas <= 0.08` and `|L_new - L_cur| <= 3.0` (skipping `a_soc = 0.55` if `a_soc = 1.0` already yielded a feasible SOC win beating the best direct feasible step, or if direct `0.55` already passed cleanly with `feas <= feas_cap - 0.0002` and `dL > 0.04`).
- **Exact second-order residuals (`0` extra adjoints):** For actual displacement $\mathbf{s}_1 = \alpha_{\mathrm{soc}} \Delta\mathbf{x}_1$ reaching $\mathbf{x}_1 = \mathbf{x}_0 + \mathbf{s}_1$:

$$\mathbf{r}_{L} = \mathbf{L}(\mathbf{x}_1) - \big(\mathbf{L}(\mathbf{x}_0) + \mathbf{J}_L \mathbf{s}_1\big), \qquad \mathbf{r}_{c} = \big(\mathbf{c}(\mathbf{x}_1) - \mathbf{c}(\mathbf{x}_0)\big) - \hat{\Delta\mathbf{c}}(\mathbf{s}_1)$$

where $\hat{\Delta\mathbf{c}}(\mathbf{s}_1)$ matches the LP model identically: $\mathbf{J}_{c,r}\mathbf{s}_1$ for $r \in \{0, 1, 4, 5\}$, $a_{\mathrm{hi}}(\max(\mathbf{B}_{\mathrm{hi}} + \mathbf{J}_{B,\mathrm{hi}}\mathbf{s}_1) - b_{\mathrm{hi},0}) + a_{\mathrm{lo}}(\min(\mathbf{B}_{\mathrm{lo}} + \mathbf{J}_{B,\mathrm{lo}}\mathbf{s}_1) - b_{\mathrm{lo},0})$ for $r = 3$, and for $r = 2$ (using the **unfolded** $\mathbf{J}_{c,2}^{\mathrm{smooth}}$ and QI extrema vectors $\mathbf{Q}_{\mathrm{hi}}, \mathbf{Q}_{\mathrm{lo}}$):
$$\hat{\Delta c}_2(\mathbf{s}_1) = \mathbf{J}_{c,2}^{\mathrm{smooth}}\mathbf{s}_1 + \begin{cases} c_{\max,s}\big(\max(\mathbf{Q}_{\mathrm{hi}} + \mathbf{J}_{Q,\mathrm{hi}}\mathbf{s}_1) - f_{\max,0}\big), & c_{\max,s} > 0 \\ c_{\max,s}\,\mathbf{J}_{Q,\mathrm{hi},0}\mathbf{s}_1, & c_{\max,s} \le 0 \end{cases} + c_{\min,s}\big(\mathrm{ext}(\mathbf{Q}_{\mathrm{lo}} + \mathbf{J}_{Q,\mathrm{lo}}\mathbf{s}_1) - f_{\min,0}\big)$$
with $\mathrm{ext}(\mathbf{z}) \equiv \max(\mathbf{z})$ if $c_{\min,s} > 0$ else $\min(\mathbf{z})$.
- **SOC QP re-solve scaling & trial displacement:**
  - In Sobolev-QP mode (`lam_cur > 0`), re-solve Section 4.1's PWL-QP with **unscaled** `u_box = 2.5e-2` and `eff_scale`, shifted $c_{\mathrm{rhs},r} \leftarrow -(c_r + c_{\mathrm{margin},r} + r_{c,r})$ and $\mathbf{L}_{\mathrm{eff}} = \mathbf{L}(\mathbf{x}_0) + \mathbf{r}_L$, and **rescaled quadratic penalty** $\lambda_{\mathrm{soc}} = \lambda_{\mathrm{cur}} / \alpha_{\mathrm{soc}}^2$ (when $\alpha_{\mathrm{soc}} < 0.99$, else $\lambda_{\mathrm{cur}}$), so the resulting $\Delta\mathbf{x}_{\mathrm{soc}}$ naturally lives at the $\alpha_{\mathrm{soc}}$ step scale.
  - In L1-LP fallback (`lam_cur == 0`), re-solve the L1-LP with `trust_soc = trust * a_soc` and the same shifted `cm_vec + r_c` and `L26_val + r_L`.
  - Evaluate trial points $\mathbf{x}_{\mathrm{trial}} = \mathbf{x}_0 + a_s \Delta\mathbf{x}_{\mathrm{soc}}$ for `a_s in [1.0, 0.70]` (recording `eff_a = a_s * a_soc` strictly as the effective step size logged for the $\lambda$-adaptation rule in Section 4.3).

### 4.3 Step Acceptance, `snap_feas` LP, $\lambda_{\mathrm{sob}}$ / `trust` Adaptation, and `REC` Minimax LP
- **Step acceptance & $\rho$ ratio:**
  - In **`climb_L`**, accept the highest-$L$ warm/cold step satisfying `feas <= feas_cap + 0.0005` (`feas_cap = 0.0085`, preferring `feas <= feas_cap + 0.0001`), `A <= A_cap + tol` (`tol = 1e-4`), and `L_new > L_cur + 1e-4`. Compute $\rho = \Delta L_{\mathrm{actual}} / \max(\alpha_{\mathrm{acc}} \cdot \Delta L_{\mathrm{pred}},\; 10^{-6})$, where $\Delta L_{\mathrm{pred}} = \min_{i \in \mathcal{A}_k}(L_{\mathrm{eff},i} + \mathbf{J}_{L,i}\Delta\mathbf{x}) - L_{\mathrm{cur}}$ and $\alpha_{\mathrm{acc}}$ is `best_a` (direct win) or `a_s` against `pred_L26_soc - L_cur` (SOC win).
  - In **`snap_feas`** (used whenever initial `feas > feas_cap`), solve the **L1-LP** (`|u_j| <= tr`, $\sum_j |u_j| \le b_{1,\mathrm{mult}} \cdot \mathrm{tr}$, `eff_scale = base_scale` damped until `hi_frac <= 0.70`) with official targets $\mathbf{t} = (A_{\mathrm{cap}}, 0.25, -3.50, 0.25, 0.90, 0.0)$, minimizing $s_{\mathrm{feas}} + 200 s_0 + 0.35 \sum_{r=1}^{5} s_r + \mathrm{pen}_L s_L + 10^{-4}\sum_j |u_j| + 50000 \sum_c s_{\mathrm{cut},c}$ (default `pen_L = 600.0`) subject to $s_r \le s_{\mathrm{feas}}$ ($r = 1 \dots 5$), $s_{\mathrm{feas}} \ge 0$, $s_r \ge 0$, $s_L \ge 0$, and soft $L_{26}$ floor $L_i + \mathbf{J}_{L,i}\Delta\mathbf{x} + s_L \ge L_{\mathrm{floor}}$ (user-set floor near seed $L$, default `L_floor = 8.70` or `L_seed - 0.50`). Define `A_cap_sr = max(A_cap + tol, A_cur - 1e-5)` if `A_cur > A_cap + tol` else `A_cap + tol`. Accept the lowest-`feas` step with `feas_new < feas_cur - 1e-5`, `A <= A_cap_sr`, and `L_new >= L_floor - 0.15`; compute $\rho = \Delta\mathrm{feas}_{\mathrm{actual}} / \min(\alpha_{\mathrm{best}}\cdot \Delta\mathrm{feas}_{\mathrm{pred}}, -10^{-6})$ and update `tr` via the `trust` schedule below (`lam_sob` is inactive during `snap_feas`). Auto-switch to `climb_L` once exact cold `feas <= 0.0068`.
- **Sobolev $\lambda_{\mathrm{sob}}$ update (`climb_L`, $p = 1$, initial `12.0`, min `8.0`, max `400.0`):** Define `lam_floor` ($\lambda_{\mathrm{floor}} = 4.0$) when `open_interior` (`fc < 0.85`, `well > 0.002`, and `rho >= 0.70`), else $\lambda_{\mathrm{floor}} = 8.0$:
  - `best_a >= 0.70 and rho >= 0.35` $\implies \lambda \leftarrow \max(\lambda_{\mathrm{floor}},\, 0.70\lambda)$
  - `best_a >= 0.50 and rho >= 0.20` $\implies \lambda \leftarrow \max(\lambda_{\mathrm{floor}},\, 0.85\lambda)$
  - `best_a >= 0.25` $\implies \lambda \leftarrow \mathrm{clip}(\lambda \cdot (0.95 \text{ if } \rho \ge 0.35 \text{ else } 1.15),\, \lambda_{\mathrm{floor}},\, 400.0)$
  - `best_a < 0.25` (accepted) $\implies \lambda \leftarrow \min(400.0,\, 1.40\lambda)$; on step rejection (without cold re-anchor): $\lambda \leftarrow \min(400.0,\, 1.85\lambda)$.
- **Trust-region update (L1-LP `climb_L` fallback / `snap_feas`, `tr_init = 3.5e-3`, `tr_rec_init = 2.5e-3`, `tr_cli_after_rec = 3.0e-3`, bounds `[5e-5, 8e-3]`):** L1-LP `climb_L` (`lam_cur == 0`) uses the same box `|u_j| <= tr` and L1 cap $\sum_j |u_j| \le b_{1,\mathrm{mult}} \cdot \mathrm{tr}$ (`b1_mult = 65..85`) with objective $-t + 4500 \sum_r s_r + 10^{-4}\sum_j |u_j| + 50000 \sum_c s_{\mathrm{cut},c}$. After each step:
  - `best_a >= 0.55 and rho >= 0.35` $\implies \mathrm{tr} \leftarrow \min(\mathrm{tr}_{\max},\, 1.30\,\mathrm{tr})$ (`b1_mult *= 1.15`, capped at `b1_init`)
  - `best_a >= 0.25 and rho >= 0.15` $\implies \mathrm{tr} \leftarrow \min(\mathrm{tr}_{\max},\, 1.05\,\mathrm{tr})$
  - Other accepted steps $\implies \mathrm{tr} \leftarrow \max(\mathrm{tr}_{\min},\, 0.80\,\mathrm{tr})$; rejected steps $\implies \mathrm{tr} \leftarrow \max(\mathrm{tr}_{\min},\, 0.55\,\mathrm{tr})$ (`b1_mult = max(12.0, 0.65 * b1_mult)`).
- **Interior Recenter (`REC`) Minimax LP (`solve_recenter_lp_mhd_qi_epi`):**
  - **Trigger from `climb_L`:** Enter `REC` if either (a) wall-hit (`feas >= 0.0080` or `log10_qi >= -3.472` or `fc >= 0.903` or `2` consecutive `best_a <= 0.125`) while `need_rec_room` (`feas >= 0.0045` or `fc >= 0.896` or `log10_qi >= -3.488`) and (`cli_since_rec >= 2` or `feas >= 0.0080` or `fc >= 0.903`), OR (b) immediately after a rejected `climb_L` step when `feas >= 0.0060` or `fc >= 0.895` or `log10_qi >= -3.485`.
  - **Exact LP formulation:** Adaptive drop cap (`max_dL_drop`) $\Delta L_{\max} = \min(0.25,\; \max(0.06,\; 0.01 \cdot L_{\mathrm{cur}}))$ and $L_{\mathrm{floor}} = \min_{i \in \mathcal{A}_k} L_i - \Delta L_{\max}$. With `eff_scale = base_scale` (`hi_curv_cap = 0.72`), box `|u_j| <= tr_rec`, L1 cap $\sum_j |u_j| \le b_{1,\mathrm{rec}}\,\mathrm{tr}_{\mathrm{rec}}$ (`b1_rec = min(80.0, max(30.0, 1.2 * b1_mult))`), and interior targets $\mathbf{t}^{\mathrm{int}} = (A_{\mathrm{cap}},\, 0.252,\, -3.494,\, 0.248,\, 0.875,\, +0.0002)$, solve:
    $$\min_{\mathbf{u},\, g \ge 0,\, \mathbf{s} \ge 0,\, s_L \ge 0,\, \mathbf{s}_{\mathrm{cut}} \ge 0}\; g + 10^{-4}\sum_j |u_j| + 2200(s_0 + s_1) + 2000 s_3 + 0.45(s_2 + s_4 + s_5) + 650 s_L + 50000\sum_c s_{\mathrm{cut},c}$$
    subject to: (1) normalized interior constraint rows $c_r^{\mathrm{int}}(\mathbf{x}_0 + \Delta\mathbf{x}) - s_r \le 0$ for $r \in \{0 \dots 5\}$ (using Section 3.3's mirror epigraph for $r = 3$ and QI epigraph for $r = 2$), (2) minimax rows $s_r - g \le 0$ for $r \in \{2, 3, 4, 5\}$, and (3) bounded $L_{26}$ floor $L_i + \mathbf{J}_{L,i}\Delta\mathbf{x} + s_L \ge L_{\mathrm{floor}}$ for all $i \in \mathcal{A}_k$.
  - **`REC` acceptance, `tr_rec` update, and exit:** Define `rec_score` as $S_{\mathrm{rec}} = \max\!\big(\frac{\log_{10}\mathrm{QI} - t^{\mathrm{int}}_2}{3.50},\, \frac{\mathrm{fc} - t^{\mathrm{int}}_4}{0.90},\, \frac{t^{\mathrm{int}}_5 - W}{0.10},\, \frac{M_{\mathrm{mir}} - t^{\mathrm{int}}_3}{0.25}\big)$. Accept a trial if `(rec_score_new < rec_score_cur - 5e-5` or `(rec_score_cur <= 0 and feas_new < feas_cur - 2e-4))` AND `feas_new <= max(feas_cur, feas_cap) + 0.0003` AND `mir <= t_3^int + 0.0008` AND `A <= A_cap_sr` AND `L_new >= L_cur - max_dL_drop - 0.02`. Scale `tr_rec` by `1.25x` (`best_a >= 0.55`), `1.05x` (`>= 0.25`), `0.85x` (`< 0.25`), or `0.55x` (rejected). Exit back to `climb_L` once (`rec_score <= 0` and `feas <= 0.0040`), or early-done (`lqi <= -3.492`, `fc <= 0.885`, `well >= 0.0002`), or after `3` REC steps, or after `2` consecutive REC rejections.

---

## 5. Geometric Operators Unlocking the 3-Species Phase Diagram (`NFP = 2, 3, 4`)

1. **Pure-Poloidal (`l = 0`) Reparameterization for Compact `NFP = 2` (`A = 4.91..6.28`):**
   - Evaluate the converged 3D boundary on an oversampled uniform grid `(n_th = 64, n_ze = 64)` ($\theta_{\mathrm{new}}, \zeta \in [0, 2\pi)$ where $\zeta = N_{\mathrm{fp}}\phi$) under the pure-poloidal map $\theta_{\mathrm{old}} = \theta_{\mathrm{new}} + c \sin(\theta_{\mathrm{new}})$ ($c = +0.12$, strictly $l = 0$, zero toroidal coupling).
   - Project back via 2D FFT (`F_R = fft2(R_grid) / (n_th * n_ze)`, `F_Z = fft2(Z_grid) / (n_th * n_ze)`): for each active $(m, n)$, $R^{\mathrm{new}}_{m,n} = 2\,\mathrm{Re}(F_R[m, (-n)\bmod n_\zeta])$ and $Z^{\mathrm{new}}_{m,n} = -2\,\mathrm{Im}(F_Z[m, (-n)\bmod n_\zeta])$, with $R^{\mathrm{new}}_{0,0} = \mathrm{Re}(F_R[0,0])$. Finally rescale the entire surface $(R^{\mathrm{new}}, Z^{\mathrm{new}}) \leftarrow (R^{\mathrm{new}}, Z^{\mathrm{new}}) / R^{\mathrm{new}}_{0,0}$ to restore exact $R_{0,0}^c = 1.0$ (compensating the $-J_1(c) R_{1,0}^c$ leak). This lifts Linux `0.4.11` convergence from `0/14` to **`19/19` (`100%`, `fsq <= 9.99e-16`)**.
2. **Co-Helical `(R22 + delta, Z22 - delta)` Shaping:** Jointly shifting $(R_{2,2}^c, Z_{2,2}^s) \mapsto (R_{2,2}^c + \delta, Z_{2,2}^s - \delta)$ with $\delta \in [0.005, 0.025]$ lifts $L_{\nabla B}/A$ up to `1.636` on `NFP = 4` (`A = 20.0, L = 32.73`) and seeds the `W1022` `NFP = 3` mid-aspect bridge.
3. **Zero-Step Radial-Shrink (`m >= 1`) Vacuum-Well Deepening:** Uniformly scaling all minor-radius harmonics by $s < 1$:
   $$(R_{m,n}^c, Z_{m,n}^s) \mapsto s \cdot (R_{m,n}^c, Z_{m,n}^s) \quad \forall m \ge 1$$
   shifts aspect ratio rightward ($A \mapsto A / s$) while monotonically deepening the vacuum magnetic well ($W$ increases) at zero PDE optimization steps (`141/141` feasible right-shifts across `micro_d0_w2..w17` on Linux `0.4.11`).

---

## 6. Exact $O(K N^2)$ Dynamic Programming for Fixed-Budget Pareto Subsets (`tools/select_optimal_k_pareto.py`)

For `constellaration-bench-v2` (`MAX_NUMBER_OF_MULTI_DESIGN_DESIGNS = 20`, `PRs #224/#228`), given sorted non-dominated points $(A_0 < \dots < A_{N-1} \le A_{\mathrm{ref}} = 20.0)$ and $L_0 < \dots < L_{N-1}$ with $L_{\mathrm{ref}} = -1.0$, compute the exact maximum 2D staircase hypervolume of any $K$-point subset in $O(K N^2)$ (`< 5 ms` for $N = 244, K = 20$):

$$V(1, i) = (A_{\mathrm{ref}} - A_i)(L_i - L_{\mathrm{ref}}), \qquad V(k, i) = \max_{i < j \le N - k + 1} \Big[ (A_j - A_i)(L_i - L_{\mathrm{ref}}) + V(k - 1, j) \Big]$$

Backtracking from $\arg\max_i V(K, i)$ yields the exact globally optimal `K`-point front (`282.8716 HV` at `K = 20` on the `244`-point frozen front). Note on serialization schema: `results/mhd_stable_dp20_v2.json` stores these `20` boundaries in the live `v1` `list[str]` format (`SurfaceRZFourier.model_dump_json()` strings, passing `evaluation.py:load_boundaries()`); for a future `constellaration-bench-v2` endpoint expecting `list[dict]` of `problems.Design`, wrap each parsed boundary as `{"boundary": json.loads(s)}`.

---

<sub>MIT License · engineered and verified by <b>we*</b> (agentic systems powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
