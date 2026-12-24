# Willow `d=7` Surface-Code Decoding: Non-Stationary EBP & Transmon-Physics Fusion (`we*`, v2.0)

<sub><b>we*</b> = one independent researcher (<a href="https://github.com/mizopl">@mizopl</a>) + AI coding agents (powered by Gemini) + empirical verification scripts · <a href="https://doi.org/10.5281/zenodo.25295273">DOI: 10.5281/zenodo.25295273 (v1.0.1 archive)</a></sub>

Reproducible, offline decoding pipeline for Google Quantum AI's public Willow `d=7` surface-code dataset ([Zenodo 13273331](https://doi.org/10.5281/zenodo.13273331), `1,300,000` scored shots across `26` runs, `X`/`Z` bases, `r = 10..250`). Pairing per-`10k`-shot covariance DEM re-estimation (Spitz et al. 2018, `arXiv:1712.02360`) with Nishimori-tempered Extrinsic Belief Propagation (`EBP`, `arXiv:2612.29412`, `arXiv:2612.20553`) and `M=36` correlated matching (`Stage 6`) yields:

- **Unsupervised-DEM `EBP` (per-fold DEMs use `0` labels; global scalars chosen on `10%` `{8} mod 10`):** single-arm `M=1` Nishimori-Ridge `EBP` reaches **`1.6841e-3`** (`-2,174` errs vs. Google's `100`-matcher `Libra` `1.7113e-3`; untouched `Fold 0 Odd = 1.6845e-3`); `5`-arm `tanh`-consensus reaches **`1.6675e-3 +/- 0.0105e-3`** (`-3,575` errs vs. `Libra`, `95% CI [-0.0534, -0.0341]e-3`; `Fold 0 Odd = 1.6686e-3`, `1.17M excl {8} = 1.6670e-3`).
- **Pure `EBP-only` (2-fold CV, no matching):** `cv_stage8_ebp_only_3seed.npz` reaches **`1.6598e-3 +/- 0.0105e-3`** (`214,351` errs; `Fold 0 Odd = 1.6577e-3`), edging below `Stage 6` (`1.6640e-3`).
- **Orthogonal `EBP + MWPM` Fusion (2-fold CV, seeds `{101, 202, 303}`):**
  - Primary `Stage 8` Bayes (`cv_stage8_ebp_dyn_3seed.npz`): **`1.6012e-3 +/- 0.0102e-3`** (`208,549` errs; **`-10,085`** vs. `Libra`, `95% CI [-0.1193, -0.1007]e-3`; `-5,885` vs. `Stage 6`; `Fold 0 Odd = 1.5986e-3`, `1.17M excl {8} = 1.5998e-3`).
  - `Stage 7` handoff (`cv_stage7_zero_param_handoff.npz`): **`1.5988e-3 +/- 0.0102e-3`** (`208,225` errs; **`-10,409`** vs. `Libra`, `-6,209` vs. `Stage 6`; `Fold 0 Odd = 1.5983e-3`, `1.17M excl {8} = 1.5973e-3`), closing `39.2-40.0%` of `Libra -> AlphaQubit 1` (`37.8-38.6%` toward `AlphaQubit 2`).

## Limitations First

- **Offline, non-causal CV (`d7_at_q6_7` only):** Interleaved Even/Odd CV and per-`10k`-shot block DEM fits share instantaneous hardware TLS/drift state across train and test inside each block. This measures **offline post-hoc decoding** (`~0.56 ms/shot` EBP + `36` MWPM passes, not causal `< 1 us/cycle` FPGA) on one `d=7` patch (`d=3, 5` untested).
- **Gap to `AlphaQubit 1/2` remains open (`~1.600e-3` floor):** `Stage 7/8` (`1.5988..1.6012e-3`) sits **`+0.169..0.171e-3`** above `AlphaQubit 1` (`1.43 +/- 0.03e-3`, Nature 2025) and **`+0.179..0.181e-3`** above `AlphaQubit 2` (`~1.42e-3`, `arXiv:2512.07737`). `Stage 8` Bayes (`1.6012e-3`) is flat vs. `Stage 7` (`1.6017e-3`, `p=0.33`), and `Stage 8` Handoff (`1.6008e-3`) sits `+0.0019e-3` above `Stage 7` Handoff (`1.5988e-3`).
- **Hyperparameter selection & dynamic `|2>` disclosure:** Per-fold DEMs and BP messages use zero labels, but global scalars (`beta_X=0.72, beta_Z=0.76`, `w_tlm=0.65`, `c_tanh=0.35`, `w_rl=0.5`, `tau=2.5/3.5`) were picked on `{8} mod 10` (inside Fold 1); untouched `Fold 0 Odd (650k)` and `1.17M excl {8}` are reported above. Standalone dynamic `|2>` in BP (`w_dw=0.85`) added `+497` errs over static EBP (`1.6990` vs. `1.6956e-3`), helping only via `3`-arm diversity (`-1,326`).
- **Uncertainty & raw-Transformer compute wall:** WLS `+/- 0.0102e-3` intervals are shot noise only (`chi2/ndof = 28-55` from inter-run drift; paired bootstrap cancels drift). Raw-syndrome `WillowAQ2FE` (`512k` Stim shots + `3` hw epochs, `1xT4`) scored only `21.97e-3` on `Fold 0 X` (`r=10..90`).

## In Plain Language

Standard matching decoders (`PyMatching`, `Libra`) assume a static 2-detector noise graph. Real Willow shots violate both assumptions: bulk stabilizer rates drift `1.3x-1.5x` above `RL_OPT` across `10k`-shot blocks, and `Y` errors, `CZ` hooks, and transmon `|2>` leakage excite `3`- and `4`-body hyperedges.

Our 8-stage offline pipeline tackles both (exact equations and citations in [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md)):
1. **Non-Stationary Covariance DEM (`Stage 2`, `0` labels):** Per-`10k`-shot block + stationary covariance DEM (Spitz et al. 2018) cuts `-6,114` errs vs. static `RL_OPT` correlated matching.
2. **Matching Free Energy + `CZ |2>` Cylinders (`Stages 3-6`):** `M=36` Boltzmann-weighted correlated matchers (`1.7093e-3`, `0` labels) refined by a 3-seed spatiotemporal graph-parity network + `Gallager-EM` (`1.6640e-3`).
3. **Full-Hypergraph Extrinsic Belief Propagation (`Stages 7-8`):** Damped Sum-Product `EBP` (`arXiv:2612.29412`) at Nishimori temperature (`beta in [0.72, 0.80]`, `arXiv:2612.20553`) over undecomposed `3/4`-body hyperedges outperforms same-DEM correlated matching (`2.1389e-3`), same-DEM `M=36` Boltzmann matching (`1.7093e-3`), and `100x Libra` (`1.7113e-3`), reaching `1.6675e-3` (`5`-arm `tanh`-consensus) and `1.6598e-3` (calibrated pure `EBP`).
4. **Orthogonal `EBP + MWPM` Fusion (`Stages 7-8`):** `EBP` resolves local hyperedge clusters while `MWPM` resolves long global chains where loopy BP oscillates; fusing both reaches **`1.6012e-3`** (`Stage 8 Bayes`, `-5,885` vs. Stage 6) and **`1.5988e-3`** (`Stage 7 Handoff`, `-6,209` vs. Stage 6).

---

## Visual Overview

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig1_willow_ablation_ladder_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig1_willow_ablation_ladder_light.svg">
    <img alt="Willow d=7 8-stage ablation ladder from CorrMWPM to EBP + MWPM fusion" src="./assets/fig1_willow_ablation_ladder_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 1: 8-Stage 2-Fold CV Ablation Ladder</b> (<a href="./assets/fig1_willow_ablation_ladder_dark.svg">Dark</a> · <a href="./assets/fig1_willow_ablation_ladder_light.svg">Light</a> · <a href="./assets/fig1_willow_ablation_ladder.png">PNG</a>). Weighted WLS <code>eps_7</code> (shot-noise <code>95% CI</code>) across <code>1.3M</code> shots: unsupervised-DEM <code>EBP 5-arm</code> reaches <code>1.6675e-3</code>; <code>Stage 7/8</code> fusion reaches <code>1.5988..1.6012e-3</code>.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig2_willow_per_round_and_error_anatomy_light.svg">
    <img alt="Per-round drift gains and M=36 error anatomy" src="./assets/fig2_willow_per_round_and_error_anatomy_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 2: Per-Round Drift Gains and Stage-6 Error Anatomy</b> (<a href="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">Dark</a> · <a href="./assets/fig2_willow_per_round_and_error_anatomy_light.svg">Light</a> · <a href="./assets/fig2_willow_per_round_and_error_anatomy.png">PNG</a>). Largest gains appear at <code>Z/r90</code> and <code>Z/r210</code>; <code>85.19%</code> of Stage-6 errors on a <code>200k</code> subset are non-unanimous across <code>M=36</code> matchers.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig3_willow_negative_controls_and_falsifications_light.svg">
    <img alt="EBP vs MWPM orthogonality and five controlled falsifications" src="./assets/fig3_willow_negative_controls_and_falsifications_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 3: EBP vs. MWPM Orthogonality and Five Falsifications</b> (<a href="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">Dark</a> · <a href="./assets/fig3_willow_negative_controls_and_falsifications_light.svg">Light</a> · <a href="./assets/fig3_willow_negative_controls_and_falsifications.png">PNG</a>). Left: <code>EBP + MWPM</code> fusion cuts <code>-5,885..-6,209</code> errs vs. Stage 6 then saturates near <code>1.600e-3</code>. Right: five rejected models including <code>WillowAQ2FE</code>.</em>
</p>

---

## 1. Full 8-Stage Ablation Table (`1,300,000` Scored Shots)

Shot-noise `95% CI` half-widths (`1.96 * SE`) and unrounded point deltas (`eps_a - eps_Libra`; bootstrap `95% CIs` in parens) from `results/*.json`. `Unsup.*` = unsupervised per-fold DEMs with global scalars on `{8} mod 10`:

| Decoder / Stage | Labels | `eps_7` (`x 10^-3`, 95% CI) | `X` | `Z` | Total Errors | Exact Delta vs. `Libra` (Boot. `95% CI`) |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| `Stage 1: PyMatching CorrMWPM (RL_OPT)` | `0` | `2.2113 +/- 0.0132` | `2.3290` | `2.0937` | `262,697` | `+0.5000` (`[+0.4875, +0.5123]`) |
| `Stage 2: + 10k-Block Spitz DEM` | `0` | `2.1389 +/- 0.0129` | `2.2949` | `1.9830` | `256,583` | `+0.4276` (`-6,114` vs. Stage 1) |
| `Unmodified C++ Tesseract (36.2k sub.)` | `0` | `1.7964 +/- 0.0690` | `1.9304` | `1.6625` | `3,574/36.2k` | Stage 6: `-0.1347` (`p = 0.0005`) |
| *Ref: `Nishimori Cascade` (`2612.20553`)* | *`0` (RL)* | *`1.79 +/- 0.01`* | *N/A* | *N/A* | *N/A* | *Static RL prior; 1.8-2.4x faster* |
| *Ref: `Diting` (`2612.28191`, 1-sig SE)* | *`0` (RL)* | *`1.732 +/- 0.096`* | *N/A* | *N/A* | *N/A* | *Static RL prior; diff. fit protocol* |
| **`Shipped Libra 100x` (Google Anchor)** | **`0`** | **`1.7113 +/- 0.0107`** | **`1.8592`** | **`1.5635`** | **`218,634`** | **Anchor (`0.0000`)** |
| `Stage 4: M=36 ExactHyper + CZ |2>` | `0` | `1.7093 +/- 0.0107` | `1.8538` | `1.5648` | `218,698` | `-0.0021` (`[-0.0115, +0.0074]`) |
| `Stage 7: EBP Static 10k-DEM (M=1)` | `Unsup.*` | `1.6956 +/- 0.0107` | `1.8487` | `1.5424` | `217,648` | `-0.0158` (`[-0.0259, -0.0057]`) |
| `Stage 8: EBP Nishimori-Ridge (M=1)` | `Unsup.*` | `1.6841 +/- 0.0106` | `1.8420` | `1.5262` | `216,460` | `-0.0273` (`[-0.0372, -0.0170]`) |
| **`Stage 8: EBP 5-Arm tanh-Cons.`** | **`Unsup.*`** | **`1.6675 +/- 0.0105`** | **`1.8159`** | **`1.5191`** | **`215,059`** | **`-0.0439` (`[-0.0534, -0.0341]`)** |
| `Stage 6: M=36 SeamConv + Gallager-EM` | CV | `1.6640 +/- 0.0105` | `1.8217` | `1.5064` | `214,434` | `-0.0473` (`-4,200` errs, v1.0.1) |
| **`Stage 8: Pure EBP-Only (0 St6)`** | **CV** | **`1.6598 +/- 0.0105`** | **`1.8128`** | **`1.5067`** | **`214,351`** | **`-0.0516` (`[-0.0612, -0.0424]`)** |
| `Stage 7: Bayes Fusion (3-seed)` | CV | `1.6017 +/- 0.0102` | `1.7571` | `1.4464` | `208,706` | `-0.1096` (`[-0.1187, -0.1001]`) |
| **`Stage 8: Bayes Fusion (3-seed)`** | **CV** | **`1.6012 +/- 0.0102`** | **`1.7571`** | **`1.4452`** | **`208,549`** | **`-0.1102` (`[-0.1193, -0.1007]`)** |
| `Stage 8: Fixed-Rule Handoff` | CV | `1.6008 +/- 0.0102` | `1.7566` | `1.4449` | `208,258` | `-0.1106` (`[-0.1198, -0.1011]`) |
| **`Stage 7: Fixed-Rule Handoff`** | **CV** | **`1.5988 +/- 0.0102`** | **`1.7534`** | **`1.4443`** | **`208,225`** | **`-0.1125` (`[-0.1216, -0.1035]`)** |
| *Ref: `AlphaQubit 1` (Nature 2025)* | *TPU+FT* | *`1.43 +/- 0.03`* | *N/A* | *N/A* | *N/A* | *`+0.169e-3` ahead of Stage 7* |
| *Ref: `AlphaQubit 2` (`2512.07737`)* | *TPU+FT* | *`~1.42`* | *N/A* | *N/A* | *N/A* | *`+0.179e-3` ahead of Stage 7* |

**Seed Stability:** `Stage 8` Bayes seeds `{101, 202, 303}` = `1.6021 / 1.6012 / 1.6014e-3`; `Stage 7` Bayes = `1.6025 / 1.6015 / 1.6028e-3`; held-out row-shuffled dynamic-leakage control delta = `-13 / 16,000` shots.

---

## 2. Verification, Data-Readout Audit, and Reproduction

[`audit_purity.py`](./audit_purity.py) verifies four checks across `13` scripts and `36` `.npz` archives in [`predictions/`](./predictions/): (1) clean AST, zero `sweep_bits.b8`, `measurements.b8` confined to ancilla helpers, (2) AST label-blindness across `7` Stage 1-8 workers, (3) 3-vector evaluator crash test + live **`XOR 0xFF` inversion of all 49 final data-qubit bits (`0 / 50,000` diffs across Stages 1-4 & 7-8)**, and (4) fold-disjointness across all `36` archives. *(Audits readout isolation and split disjointness only; non-causality and `{8} mod 10` scalar selection are disclosed above.)*

```bash
python3 -m pip install -r requirements.txt  # add -r requirements-macos-mlx.txt on Apple Silicon for stage7_ebp_cv.py
export WILLOW_D7_ROOT=/path/to/zenodo_13273331/d7_at_q6_7
python3 audit_purity.py
python3 eval_willow_d7.py --pred-npz predictions/cv_stage8_ebp_dyn_3seed.npz --compare-npz predictions/cv_full_transmon_seam_3seed.npz --crash-test
python3 eval_willow_d7.py --pred-npz predictions/cv_stage7_zero_param_handoff.npz --compare-npz predictions/cv_full_transmon_seam_3seed.npz --crash-test
```

## 3. Five Documented Falsifications (`HISTORY_ABLATION.tsv`)

1. **`WillowAQ2FE` Raw-Syndrome Transformer (`1xT4`):** `512k` simulated `Stim` shots (`Fake-Endings` labels) + `3` hardware epochs scored `23.42e-3 -> 21.97e-3` on `Fold 0 X` (`r=10..90`; `49.2%` at `r=90`).
2. **Proposal-Free 3D Neural Decoder (`1.98M` params):** Local stabilizer prediction converged (`BCE 0.73 -> 0.175`), but parity `logit_std` decayed as `0.632^(r/5)` (`eps_7 = 10.41e-3`).
3. **First-Order Matching-Weight Sensitivity Features:** Tuning-split gain reversed on `130k` blind validation (`1.6942e-3` vs. `1.6900e-3` base and `1.6922e-3` shuffled control, `95% CI [-0.0062, +0.0149]`).
4. **Binary Next-Round Stabilizer Auxiliary Head:** Added `+66` errs on Fold `0` (`1.7042e-3` vs. `1.7033e-3`).
5. **Dyadic 4D V-Cycle Coarsening:** Degraded `X`-basis runs to `1.7181e-3` by blurring 1-round `CZ` hooks.

**Files:** [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md), [`eval_willow_d7.py`](./eval_willow_d7.py), [`audit_purity.py`](./audit_purity.py), [`ebp_lib.py`](./ebp_lib.py), [`stage7_ebp_cv.py`](./stage7_ebp_cv.py), [`stage7_assemble_cv.py`](./stage7_assemble_cv.py), [`stage8_cuda_ebp.py`](./stage8_cuda_ebp.py), [`stage8_run_cv.py`](./stage8_run_cv.py), [`aq2fe_pretrain.py`](./aq2fe_pretrain.py), [`predictions/`](./predictions/), [`results/`](./results/), [`HISTORY_ABLATION.tsv`](./HISTORY_ABLATION.tsv).

---

<sub>MIT License · Campaign <code>#51</code> inside <a href="../../README.md"><code>mizopl/we-star</code></a> · engineered and verified by <b>we*</b> (agentic systems powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
