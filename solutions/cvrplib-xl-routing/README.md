# CVRPLIB Large-Scale Fleet Routing Solver and 11 Certified BKS Improvements (`we*`)

<sub><b>we*</b> = one independent researcher (<a href="https://github.com/mizopl">@mizopl</a>) + AI coding agents (PROOFER v26) + deterministic exact verifiers</sub>

This package contains a clean-room, open-source C++17 / Python + HiGHS solver (`we_star_cvrp_from_scratch.py`, `clss_kernel.cpp`, `laguerre_tomography.py`) for the Capacitated Vehicle Routing Problem (CVRP) on large-scale CVRPLIB `XL` (`n = 1,000..10,000`) and `Arnold` (`n = 3,000..30,000`) benchmarks, together with 11 independently verified Best-Known Solution (BKS) improvements over live PUC-Rio CVRPLIB records as of `2026-12-15`.

## Limitations First (Strict Provenance Separation)

- **Track B vs. Track A separation:** All 11 new live PUC-Rio BKS records listed in Section 2 (`Flanders1 -477`, `Flanders2 -260`, `Antwerp2 -7`, `Ghent2 -3`, `Brussels1 -2`, `Brussels2 -2`, `Antwerp1 -1`, `Ghent1 -1`, `XL-n3334-k934 -1`, `XL-n7353-k1471 -1`, `XL-n8575-k1297 -1`) are strictly **Track B warm-start seam refinements** starting from published CVRPLIB BKS `.sol` files. They were not produced from scratch.
- **Cold-start Track A gap to world BKS remains open:** In **Track A** (`100%` cold-start from `.vrp` coordinates, demands, and capacity `Q` only, `0` `.sol` reads, `0` `pyvrp` imports), our solver reaches `+0.08%` to `+1.51%` above world BKS across the five tested `XL` instances. It has not yet reached `<= 0.00%` from scratch. On `XL-n1094-k157`, our `3-Customer lm-SRC + RCC` cuts close `+60.3` points (`15.2%`) of the `398`-point root LP integrality gap; full Branch-Cut-and-Price tree branching remains open.
- **Long-route matched-time loss at 120s and 300s:** In single-thread head-to-head runs against `PyVRP 0.14.1` (`HGS-CVRP C++20`), `PyVRP` leads on the long-route instance `XL-n3287-k30` (`avg = 110` customers/route) at `120s` (`40,862` vs. `40,945`) and `300s` (`40,799` vs. `40,830`). Our solver overtakes at `346s` (`40,797 < 40,799`) via `Op-7C` Algebraic Multigrid V-Cycles.
- **Distance metric scope:** All results use the official TSPLIB/CVRPLIB `EUC_2D` integer half-up rounding rule `int(math.hypot(dx, dy) + 0.5)` (`banker_diff = 0` on all verified witnesses). Real-world road networks, time windows (`VRPTW`), and dynamic arrivals are outside this release.

## In Plain Language

Suppose you run a delivery fleet of hundreds of trucks serving `1,000` to `30,000` addresses from a central depot, where each truck has a strict load limit `Q`. Most industrial routing heuristics improve routes by moving one or two customers at a time between neighboring trucks. After years of tuning, individual routes are already nearly optimal in isolation (an exact TSP audit showed `0` single-route slack across hundreds of routes in the published BKS files), so remaining waste hides inside **multi-route seams** where 6 to 20 neighboring delivery zones press against each other.

Our solver attacks those seams in four stages, explained in plain language in [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md):
1. **Laguerre Pressure Tomography (`laguerre_tomography.py`):** Fits semi-discrete optimal transport potentials `(c_r, psi_r)` in `0.32s` to `0.44s` even at `n = 30,000`, locating where neighboring delivery territories build capacity pressure.
2. **Polytope Lift and Conflict-Sphere Shadow (`Op-7A`):** Runs exact `2C-ng` dynamic programming with `3-Customer lm-SRC` and `RCC` cuts plus low-rank Burer-Monteiro conflict-sphere projections to tighten the LP relaxation and guide set partitioning.
3. **Void-Wall Elimination and Dual Boundary Tunnels (`Op-7B`):** Instead of greedily locking primal routes, forbids `96.4%` to `98.2%` of zero-flow edges (`x_e* = 0`) and flips customer exchanges along planar dual corridors `G*`.
4. **Swendsen-Wang Algebraic Multigrid V-Cycle (`Op-7C`):** Contracts stable route segments probabilistically so dense `Q = 111` routes shrink to roughly `300` oriented super-nodes, allowing exact `HiGHS` Set-Partitioning MILP to re-stitch the seam in `~0.12s`.

**Central File:** [`we_star_cvrp_from_scratch.py`](./we_star_cvrp_from_scratch.py) orchestrates the cold-start pipeline on top of the compiled C++17 kernel [`clss_kernel.cpp`](./clss_kernel.cpp) and exact verifier [`tools/cvrp_verify.py`](./tools/cvrp_verify.py).

## One-Command Verification

Verify any `.sol` witness (including built-in `--corrupt` negative controls that inject missing customers, duplicates, capacity overflow, and wrong cost) in milliseconds using only the Python standard library:

```bash
python3 tools/cvrp_verify.py --vrp <path/to/instance.vrp> --sol <path/to/solution.sol> --corrupt
```

To compile the C++17 kernel locally (`macOS` or `Linux`, zero third-party C++ dependencies):

```bash
# macOS (arm64 / x86_64)
clang++ -std=c++17 -O3 -shared -fPIC clss_kernel.cpp -o libclss.dylib

# Linux
g++ -std=c++17 -O3 -shared -fPIC clss_kernel.cpp -o libclss.so
```

---

## Visual Overview

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig1_laguerre_dual_tunnels_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig1_laguerre_dual_tunnels_light.svg">
    <img alt="Laguerre power geometry and dual boundary tunnels on XL-n1094-k157" src="./assets/fig1_laguerre_dual_tunnels_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 1: Laguerre Power Geometry and Dual Boundary Tunnels on XL-n1094-k157</b> (adaptive: <a href="./assets/fig1_laguerre_dual_tunnels_dark.svg">Dark</a> · <a href="./assets/fig1_laguerre_dual_tunnels_light.svg">Light</a> · <a href="./assets/fig1_laguerre_dual_tunnels.png">300 DPI PNG</a>). Real geometry from our certified Track A cold-start witness (<code>1,093</code> customers, <code>157</code> routes, cost <code>112,523</code>) illustrating an active 10-route seam wedge, Laguerre cell walls, <code>98.2%</code> pruned zero-flow void edges, and dual tunnel corridors <code>G*</code>.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig2_head_to_head_vs_pyvrp_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig2_head_to_head_vs_pyvrp_light.svg">
    <img alt="Track A cold-start head-to-head comparison against PyVRP 0.14.1" src="./assets/fig2_head_to_head_vs_pyvrp_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 2: Track A Cold-Start Head-to-Head vs. PyVRP 0.14.1</b> (adaptive: <a href="./assets/fig2_head_to_head_vs_pyvrp_dark.svg">Dark</a> · <a href="./assets/fig2_head_to_head_vs_pyvrp_light.svg">Light</a> · <a href="./assets/fig2_head_to_head_vs_pyvrp.png">300 DPI PNG</a>). Same-hardware single-thread runs (<code>seed = 42</code>, <code>0</code> <code>.sol</code> reads) showing <code>4/5</code> matched-time wins at <code>120s</code> and <code>300s</code> (including unseen OOD <code>XL-n3408-k524</code>) and <code>5/5</code> ahead within <code>&lt;= 346s</code>.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig3_ablation_and_bks_records_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig3_ablation_and_bks_records_light.svg">
    <img alt="Controlled 4-arm ablation and 11 certified Track B PUC-Rio BKS records" src="./assets/fig3_ablation_and_bks_records_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 3: Controlled 4-Arm Ablation (Track A) and 11 Certified PUC-Rio BKS Gains (Track B)</b> (adaptive: <a href="./assets/fig3_ablation_and_bks_records_dark.svg">Dark</a> · <a href="./assets/fig3_ablation_and_bks_records_light.svg">Light</a> · <a href="./assets/fig3_ablation_and_bks_records.png">300 DPI PNG</a>). Panel A isolates marginal contributions of Operators <code>7A</code>, <code>7B</code>, and <code>7C</code> from bit-identical Stage-1 starts (<code>48s</code>/arm). Panel B lists all 11 warm-start Track B records verified against live PUC-Rio BKS (<code>banker_diff = 0</code>).</em>
</p>

---

## 1. Track A: 100% Cold-Start Head-to-Head vs. `PyVRP 0.14.1`

All runs executed on identical consumer hardware (`1` CPU thread per solver, `seed = 42`, official TSPLIB `nint`, verified by `tools/cvrp_verify.py` and `4/4 --corrupt`). Source data: [`benchmarks/wave7_head_to_head_results.json`](./benchmarks/wave7_head_to_head_results.json) and [`benchmarks/wave7_market_benchmark.json`](./benchmarks/wave7_market_benchmark.json).

| Instance (`XL`) | `n` | `Q` | Live BKS | `PyVRP` `120s` | `we*` `120s` | `PyVRP` `300s` | `we*` `300s` | `we*` `<=480s` | `300s` Delta (`we*` vs. `PyVRP`) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `XL-n1094-k157` | `1,093` | `7` | `112,431` | `112,747` | **`112,601`** | `112,732` | **`112,578`** | `112,570` *(best: `112,523`)* | **`-154`** (`+0.13%` vs. `+0.27%`) |
| `XL-n1561-k75` | `1,560` | `21` | `101,540` | `102,601` | **`101,947`** | `102,601` | **`101,834`** | `101,808` *(best: `101,702`)* | **`-767`** (`+0.29%` vs. `+1.04%`) |
| `XL-n1048-k237` | `1,047` | `128` | `380,090` | `386,504` | **`382,434`** | `385,750` | **`381,574`** | `381,020` *(best: `380,419`)* | **`-4,176`** (`+0.39%` vs. `+1.49%`) |
| `XL-n3408-k524` *(unseen OOD)* | `3,407` | `353` | `678,002` | `688,666` | **`684,892`** | `684,780` | **`684,763`** | **`684,743`** | **`-17`** (`-3,774` at `120s`) |
| `XL-n3287-k30` *(long `avg=110`)* | `3,286` | `111` | `40,190` | **`40,862`** | `40,945` | **`40,799`** | `40,830` | **`40,797`** *(at `346s`)* | `+31` (`PyVRP` leads at `300s`; `we*` overtakes at `346s`) |

All five certified Track A `.sol` witnesses live in [`examples/certified_track_a_witnesses/`](./examples/certified_track_a_witnesses/).

---

## 2. Track B: 11 Certified Live PUC-Rio BKS Improvements (`[SEAM-REFINE FROM PUBLIC BKS]`)

Starting from public CVRPLIB BKS solutions, Laguerre-guided seam wedges + C++17 `Swap*(2,1)` / `CROSS(p,q)` / negative-cycle ejection + global `HiGHS` Set-Partitioning MILP produced 11 strictly feasible improvements (`8/10` of `Arnold` = `100%` of `n >= 6,000`, plus `3` open `XL` instances). Every file passed `cvrp_verify.py --beat-bks`, `4/4 --corrupt`, an independent 20-line verifier (`0` delta, `banker_diff = 0`), and live PUC-Rio BKS verification (`2026-12-15`):

| Instance | Set | `n` | `Q` | Routes `k` | Prior BKS | Live CVRPLib BKS (`2026-12-15`) | Improvement | SHA-256 Prefix |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| [`Flanders1`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/262) | `Arnold` | `20,000` | `50` | `684` | `7,238,108` | **`7,237,631`** | **`-477`** | `2e6f7611196b3740` |
| [`Flanders2`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/263) | `Arnold` | `30,000` | `200` | `256` | `4,363,372` | **`4,363,112`** | **`-260`** | `2cf8fe196dbb72c8` |
| [`Antwerp2`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/259) | `Arnold` | `7,000` | `100` | `120` | `291,213` | **`291,206`** | **`-7`** | `aff85847dc3a60bb` |
| [`Ghent2`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/265) | `Arnold` | `11,000` | `170` | `110` | `257,565` | **`257,562`** | **`-3`** | `26bcb85a7dcb6ee1` |
| [`Brussels1`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/260) | `Arnold` | `15,000` | `50` | `512` | `501,409` | **`501,407`** | **`-2`** | `f08fde075af66e81` |
| [`Brussels2`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/261) | `Arnold` | `16,000` | `150` | `182` | `344,736` | **`344,734`** | **`-2`** | `7e8d5953e8fa9a9c` |
| [`Antwerp1`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/258) | `Arnold` | `6,000` | `30` | `343` | `477,254` | **`477,253`** | **`-1`** | `8ed01f8d02df2b34` |
| [`Ghent1`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/264) | `Arnold` | `10,000` | `35` | `485` | `469,453` | **`469,452`** | **`-1`** | `5ce52e76ee657813` |
| [`XL-n3334-k934`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/329) | `XL` | `3,333` | `20` | `934` | `1,452,315` | **`1,452,314`** | **`-1`** | `f6631781e0e47334` |
| [`XL-n7353-k1471`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/365) | `XL` | `7,352` | `5` | `1,471` | `1,537,696` | **`1,537,695`** | **`-1`** | `2f7ec8348bd58c8b` |
| [`XL-n8575-k1297`](https://galgos.inf.puc-rio.br/cvrplib/index.php/en/bounds/372) | `XL` | `8,574` | `36` | `1,297` | `1,088,340` | **`1,088,339`** | **`-1`** | `eec2aa19fa74655d` |

Full cold-audit verification manifest and SHA-256 checksums live in [`certificates/COLD_AUDIT_VERIFICATION.json`](./certificates/COLD_AUDIT_VERIFICATION.json) and [`certificates/SHA256SUMS.txt`](./certificates/SHA256SUMS.txt).

---

## Repository Map

- [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md): Plain-language and mathematical guide to all four constructions (`Laguerre Pressure Tomography`, `Op-7A`, `Op-7B`, `Op-7C`) and ablation lessons.
- [`we_star_cvrp_from_scratch.py`](./we_star_cvrp_from_scratch.py): Clean-room Track A driver (`0` `.sol` reads, `0` `pyvrp` imports).
- [`clss_kernel.cpp`](./clss_kernel.cpp): Native C++17 search, `2C-ng` DP pricing, `Swap*(2,1)`, `CROSS(p,q)`, and AMG contraction kernel.
- [`laguerre_tomography.py`](./laguerre_tomography.py): Semi-discrete optimal transport power-diagram solver (`< 0.5s` at `n = 30,000`).
- [`tools/cvrp_verify.py`](./tools/cvrp_verify.py): Standalone exact TSPLIB `EUC_2D` verifier with 4-vector `--corrupt` self-test.
- [`benchmarks/`](./benchmarks/): Complete reproducible JSON logs for the `PyVRP 0.14.1` head-to-head and 4-arm ablation.
- [`examples/certified_track_a_witnesses/`](./examples/certified_track_a_witnesses/): Certified cold-start `.sol` solutions for all 5 tested `XL` instances.

---

## Part of the `we-star` Research Graph

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="CVRPLib XL & Arnold illuminated inside the we-star Obsidian vault graph" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
  <br>
  <sub>Campaign <code>#50</code> inside the <a href="../../README.md"><code>mizopl/we-star</code></a> open-science vault (6,254 nodes, <a href="../../docs/CAMPAIGN_INDEX.md">51 archived campaigns</a>).</sub>
</p>

---

<sub>MIT License · engineered and verified by <b>we*</b> (PROOFER v26 powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>) · <a href="https://github.com/mizopl/we-star">github.com/mizopl/we-star</a></sub>
