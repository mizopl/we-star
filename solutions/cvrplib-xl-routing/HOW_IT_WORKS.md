# How It Works: Geometry, Polytopes, Dual Tunnels, and Multigrid Routing

This guide explains the four mathematical constructions inside our CVRP solver (`we_star_cvrp_from_scratch.py`, `laguerre_tomography.py`, and `clss_kernel.cpp`) in plain language first, followed by the exact equations and controlled ablation evidence.

## Why Single-Route Heuristics Hit a Wall

Before writing any search code, we ran an exact DFJ-MILP Travelling Salesman audit across six official CVRPLIB Best-Known Solutions (`XL` and `Arnold`). Across `524/524` routes of `XL-n3408-k524`, `343/343` routes of `Antwerp1`, and almost every long route of `XL-n3287-k30`, the single-route optimality gap was literally **`0`**.

That measurement changes how you design a solver. When every truck already drives the shortest possible tour through its assigned stops, local 1-swap or 2-opt moves stall because the remaining inefficiency lives on **multi-route boundaries**: `6` to `20` neighboring trucks whose delivery regions interlock across capacity limits `Q`. Fixing that requires two capabilities: (1) finding *where* global capacity pressure accumulates across `20,000` to `30,000` customers in under half a second, and (2) solving the exposed seam wedge with exact combinatorics instead of myopic single-customer moves.

---

## 1. Laguerre Pressure Tomography (`laguerre_tomography.py`)

### Plain-Language Intuition
Imagine inflating soap bubbles centered on each truck's delivery zone until every bubble holds exactly the demand carried by that truck (`<= Q`). Where two bubbles push hard against each other, one region is overloaded and steals customers from its neighbor's natural territory. Measuring that "pressure cliff" tells the solver immediately which small cluster of `8` to `16` neighboring routes holds real savings, without wasting compute on calm interior zones.

### Mathematical Formulation
Given current route centroids $c_r \in \mathbb{R}^2$ and route loads $L_r$, we solve the concave Kantorovich dual of semi-discrete capacitated optimal transport over a sparse KD-tree candidate graph:

$$r^*(i) = \arg\min_{r} \big( \Phi_\gamma(x_i, c_r) - \psi_r \big)$$

using two-stage entropic-homotopy L-BFGS-B with analytical gradients. Even on `Flanders1` (`n = 20,000`) and `Flanders2` (`n = 30,000`), fitting the dual potentials $\psi_r$ takes `0.32s` to `0.44s`. From $\psi_r$ we read four diagnostics per route boundary: Laguerre Power Violation (customers sitting inside a foreign power cell), Hydrostatic Pressure Cliff ($|\psi_r - \psi_{r'}|$ across touching cells), Radial Stem Stress, and multi-route junction density. In controlled A/B runs, Laguerre-ranked wedge selection beat uniform geometric sweeps `2/2` (`Flanders1` and `Flanders2`).

---

## 2. Operator 7A: Higher-Dimensional Polytope Lift and Conflict-Sphere Shadow

### Plain-Language Intuition
When you relax a routing problem to a linear program (allowing fractional trucks like "half of route A and half of route B"), the LP cheats by blending overlapping tours into cheap fractional mixtures that no real fleet can execute. Adding small "triple-conflict" inequalities (`3-Customer lm-SRC`) and rounded capacity cuts (`RCC`) slices off those fractional illusions. To convert the sharpened LP back into real integer routes without running a full exponential branch-and-bound tree, we embed the pairwise route conflicts onto a low-dimensional sphere and slice the sphere with random hyperplanes to propose fresh, mutually compatible route packs for HiGHS Set-Partitioning.

### Mathematical Formulation
Inside the native C++17 `2C-ng` dynamic programming pricing engine (`clss_kernel.cpp`), each column $p$ carries exact reduced cost against duals $\pi_i$, limited-memory Subset-Row Cuts (`lm-SRC` on 3-customer sets $S$ with multiplier $1/2$):

$$\sum_{p : |p \cap S| \ge 2} \left\lfloor \frac{|p \cap S|}{2} \right\rfloor \lambda_p \le 1$$

and Rounded Capacity Cuts (`RCC`) on high-pressure clusters. On `XL-n1094-k157`, `Op-7A` raises the root LP bound by `+52.94` points in the 48-second ablation (`+60.3` points in the full run, closing `15.2%` of the `398`-point root integrality gap to BKS), and on `XL-n1048-k237` closes `64.95%` of the root LP-to-BKS gap (`+26.56` points). A low-rank Burer-Monteiro conflict-sphere projection (`SphereShadow`) then extracts diverse feasible integer packings from the fractional LP support.

---

## 3. Operator 7B: Void-Wall Elimination and Planar Dual Tunnels

### Plain-Language Intuition
A standard matheuristic trick is to freeze the "good" edges (`x_e* ~ 1`) from the LP solution and hope the rest falls into place. That often locks in the wrong global topology. `Op-7B` flips the logic upside down: instead of locking edges *in*, it **forbids the `96%` to `98%` of edges that carry literally zero flow (`x_e* = 0`) in the LP relaxation**. Removing that dead sea of impossible cross-city connections exposes a thin planar dual network `G*` of active seam corridors, across which boundary-tunnel exchanges can reconfigure multiple routes at once.

### Quantitative Effect
In the matched-start ablation (`benchmarks/wave7_ablation_results.json`), `Op-7B` eliminates **`98.21%`** of candidate edges as zero-flow void walls on `XL-n1094-k157` and **`96.38%`** on `XL-n1048-k237`. On the long-route regime `XL-n3287-k30` (`avg = 110` customers/route), adding `Op-7B` delivered the top single-arm gain in the 48-second controlled test (`-927` points vs. Stage-1 start, beating both Wave 6 control `-892` and `+7A` alone `-881`).

---

## 4. Operator 7C: Swendsen-Wang Algebraic Multigrid (AMG) V-Cycle

### Plain-Language Intuition
When a single truck visits `110` customers (`XL-n3287-k30`) or `238` dense short routes interlock (`XL-n1048-k237`), exact column generation on raw customers slows down because there are too many fine-grained states. Inspired by Swendsen-Wang cluster updates in statistical physics and Algebraic Multigrid V-cycles, `Op-7C` probabilistically contracts strongly coupled consecutive stops along a route into oriented "super-nodes" (preserving exact endpoint entry/exit geometry and combined load). A `3,286`-customer map shrinks to `~300` super-nodes, where exact `2C-ng` pricing plus `HiGHS` Set-Partitioning completes in `~0.12s`, after which the winning macro-rearrangement is prolonged back to raw customers and polished by C++17 `Swap*(2,1)` and `CROSS(p,q)`.

### Quantitative Effect
In the 48-second controlled ablation, `Op-7C` drove a **`-1,064`-point marginal drop** on dense `XL-n1048-k237` (total gain `-1,920` points vs. Wave 6 control `-1,344`). In the full head-to-head run on long-route `XL-n3287-k30`, `Op-7C` V-Cycles enabled our cold-start solver to overtake `PyVRP 0.14.1` at `346s` (`40,797 < 40,799`).

---

## Honest Ablation Lesson: Regime Specialization

The controlled 4-arm ablation (`48s` post-seed budget per arm, identical Stage-1 start, `seed = 42`) revealed an important trade-off that we keep visible in Figure 3 rather than hiding:

| Regime | Best Arm in `48s` Budget | Gain vs. Stage-1 | Why |
| :--- | :--- | :---: | :--- |
| Short discrete `Q = 7` (`XL-n1094-k157`) | **`+7A` (Polytope Lift + SphereShadow)** | `-214` pts *(vs. `-84` W6)* | Small routes make exact `2C-ng` + `lm-SRC` pricing fast; extra `7C` overhead hurts inside a tight 48s cap (`-80` pts). |
| Dense short-medium `Q = 128` (`XL-n1048-k237`) | **`+7A+7B+7C` (Full AMG V-Cycle)** | `-1,920` pts *(vs. `-1,344` W6)* | High route count (`238`) benefits massively from AMG coarsening (`-1,064` pts marginal from `7C`). |
| Long routes `avg = 110` (`XL-n3287-k30`) | **`+7A+7B` (Dual Tunnels)** | `-927` pts *(vs. `-892` W6)* | Dual boundary corridors unlock cross-route exchanges before `7C` V-Cycles take over at longer budgets (`> 300s`). |

This regime split directly motivates adaptive operator scheduling in future work rather than turning every heavy operator on uniformly under short wall-clock budgets.

---

<sub>MIT License · engineered and verified by <b>we*</b> (PROOFER v26 powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
