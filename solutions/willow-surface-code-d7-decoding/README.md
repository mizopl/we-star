# Willow `d=7` Surface-Code Decoding: Non-Stationary Hypergraph EBP & Correlated-Matching Fusion (`we*`, v2.0)

<sub><b>we*</b> = one independent researcher (<a href="https://github.com/mizopl">@mizopl</a>) + AI coding agents (powered by Gemini) + verification scripts · <a href="https://doi.org/10.5281/zenodo.25295273">DOI: 10.5281/zenodo.25295273 (prior matching-only archive)</a></sub>

Offline decoding pipeline for Google Quantum AI's Willow `d=7` dataset ([Zenodo 13273331](https://doi.org/10.5281/zenodo.13273331), `1.3M` shots, `26` runs, `r=10..250`). Pairing `10k`-block covariance Detector Error Models (`DEM`; Spitz et al. 2018, `arXiv:1712.02360`) with temperature-scaled (`beta < 1`) Sum-Product Extrinsic Belief Propagation (`EBP`, complementary-gap MWPM readout; `arXiv:2612.29412`, `arXiv:2612.20553`) and a `36`-matcher correlated-MWPM ensemble under `2`-fold interleaved Even/Odd `CV` (global EBP scalars picked on `10%` Even slice `idx % 10 == 8`; untouched Fold 0 Odd `650k` & `1.17M` non-val listed alongside full `1.3M`):

- **Unsupervised-DEM `EBP` (`0` labels per fold):** single-pass `EBP` (`beta_X/Z` + timelike weight) reaches **`1.6841e-3`** (`-2,174` errs vs. Google's shipped `100`-matcher `Libra` `1.7113e-3`; Fold 0 Odd `1.6845e-3`); `5`-config `EBP` `tanh`-margin average reaches **`1.6675e-3 +/- 0.0105e-3`** (`-3,575` vs. `Libra`, `95% CI [-0.0534, -0.0341]e-3`; Odd `1.6686e-3`, `1.17M` non-val `1.6670e-3`).
- **Pure `EBP` Calibrated (CV, no MWPM):** **`1.6598e-3 +/- 0.0105e-3`** (`214,351` errs; Odd `1.6577e-3`), edging below our `36`-matcher neural MWPM post-processor (`1.6640e-3`).
- **Orthogonal `EBP + MWPM` Fusion (CV, 3 seeds `{101, 202, 303}`):**
  - **Log-odds fusion (`5`-config `EBP` + `36`-matcher MWPM):** **`1.6012e-3 +/- 0.0102e-3`** (`208,549` errs; **`-10,085`** vs. `Libra`, `95% CI [-0.1193, -0.1007]e-3`; `-5,885` vs. `36`-MWPM; Odd `1.5986e-3`, `1.17M` non-val `1.5998e-3`).
  - **Threshold fallback (`3`-config `EBP` -> `36`-matcher MWPM):** **`1.5988e-3 +/- 0.0102e-3`** (`208,225` errs; **`-10,409`** vs. `Libra`, `-6,209` vs. `36`-MWPM; Odd `1.5983e-3`, `1.17M` non-val `1.5973e-3`), closing `39.2-40.0%` of `Libra -> AlphaQubit 1` (`37.8-38.6%` toward `AlphaQubit 2`).

## Limitations First

- **Offline, non-causal CV (`d7_at_q6_7` only):** Interleaved Even/Odd CV and `10k`-block DEM fits share instantaneous hardware TLS/drift state across train and test inside each block. This measures **offline post-hoc decoding** (`~0.56 ms/shot` EBP + `36` MWPM passes, not causal `< 1 us/cycle` FPGA) on one `d=7` patch (`d=3, 5` untested). We did not run standard posterior belief-matching as a standalone same-DEM control.
- **Gap to `AlphaQubit 1/2` remains open (`~1.600e-3` floor):** `EBP + MWPM` fusion (`1.5988..1.6012e-3`) sits **`+0.169..0.171e-3`** above `AlphaQubit 1` (`1.43 +/- 0.03e-3`, Nature 2025) and **`+0.179..0.181e-3`** above `AlphaQubit 2` (`~1.42e-3`, `arXiv:2512.07737`). `5`-config log-odds (`1.6012e-3`) is flat vs. `3`-config (`1.6017e-3`, `p=0.33`), and `5`-config fallback (`1.6008e-3`) sits `+0.0019e-3` above `3`-config (`1.5988e-3`).
- **Hyperparameter selection & dynamic `|2>` disclosure:** Per-fold DEMs and BP messages use `0` labels; global inverse-temperature, timelike-weight, consensus, and handoff scalars ([`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md)) were picked on a `10%` Even slice (`idx % 10 == 8`; untouched Odd `650k` and `1.17M` non-val reported above). Standalone per-shot `|2>` reweighting in BP added `+497` errs over static `10k`-block EBP (`1.6990` vs. `1.6956e-3`), helping only via diversity (`-1,326`).
- **Uncertainty & raw-Transformer compute wall:** Inverse-variance weighted least-squares (`WLS`) `+/- 0.0102e-3` bands reflect shot noise only (`chi2/ndof = 23-55` from inter-run drift; paired bootstrap cancels drift). A raw-syndrome Transformer (`512k` `Stim` shots + `3` hw epochs, single T4 GPU) scored only `21.97e-3` on Fold 0 `X` (`r=10..90`).

## In Plain Language

Standard matching (`PyMatching`, `Libra`) assumes a static `2`-detector noise graph. Real Willow shots drift `1.3x-1.5x` above Google's shipped static DEM (`RL_OPT`) across `10k`-shot blocks, while `Y` errors, `CZ` hooks, and `|2>` leakage excite `3`- and `4`-body hyperedges.

**What is reused vs. what is new:** We reuse covariance DEM estimation (Spitz et al. 2018), `PyMatching` correlated MWPM, complementary-gap readout (`arXiv:2312.04522`), and Sum-Product EBP (`arXiv:2612.29412`). We compose a `4`-part offline hardware pipeline, test matched-DEM ablations on `1.3M` shots, and log five failed extensions ([`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md)):
1. **`10k`-Block Covariance DEM (`0` labels):** Re-estimates fault rates per `10k`-shot window (`-6,114` errs vs. static `RL_OPT` correlated MWPM).
2. **`36`-Matcher Free-Energy Ensemble + Neural Post-Processor:** Combines `36` graph decompositions via Boltzmann free energy + multi-round ancilla `|2>` streaks (`1.7093e-3`, `0` labels), refined by a `3`-seed CNN + residual parity-belief combiner (`1.6640e-3`).
3. **Full-Hypergraph `EBP` (Complementary-Gap MWPM Readout):** Damped Sum-Product EBP on undecomposed `3/4`-body hyperedges converts extrinsic beliefs into matching weights for complementary-gap readout; averaging `5` configs (static `RL_OPT`, static `10k`-block, leakage-reweighted, temp.+timelike, annealed low-margin) reaches `1.6675e-3` (unsupervised DEM) and `1.6598e-3` (calibrated), beating same-DEM CorrMWPM (`2.1389e-3`) and `36`-matcher Boltzmann matching (`1.7093e-3`).
4. **Orthogonal `EBP + MWPM` Fusion:** EBP resolves local hyperedge clusters while MWPM resolves long chains where loopy BP oscillates; combining calibrated EBP log-odds with the `36`-matcher vote (`1.6012e-3`) or deferring low-margin EBP shots (`1.5988e-3`) cuts `-5,885..-6,209` more errs.

---

## Visual Overview

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig1_willow_ablation_ladder_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig1_willow_ablation_ladder_light.svg">
    <img alt="Willow d=7 ablation ladder from static MWPM to EBP + MWPM fusion" src="./assets/fig1_willow_ablation_ladder_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 1: 2-Fold CV Ablation Ladder</b> (<a href="./assets/fig1_willow_ablation_ladder_dark.svg">Dark</a> · <a href="./assets/fig1_willow_ablation_ladder_light.svg">Light</a> · <a href="./assets/fig1_willow_ablation_ladder.png">PNG</a>). WLS <code>eps_7</code> (<code>95% CI</code>, <code>1.3M</code> shots).</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig2_willow_per_round_and_error_anatomy_light.svg">
    <img alt="Per-round drift gains and 36-matcher error anatomy" src="./assets/fig2_willow_per_round_and_error_anatomy_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 2: Per-Round Gains, Stability &amp; Error Anatomy</b> (<a href="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">Dark</a> · <a href="./assets/fig2_willow_per_round_and_error_anatomy_light.svg">Light</a> · <a href="./assets/fig2_willow_per_round_and_error_anatomy.png">PNG</a>). Fusion beats Libra on <code>25/26</code> runs (<code>Z/r210: -1,004</code>); <code>85.19%</code> of errors non-unanimous.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig3_willow_negative_controls_and_falsifications_light.svg">
    <img alt="EBP vs MWPM orthogonality and five controlled falsifications" src="./assets/fig3_willow_negative_controls_and_falsifications_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 3: EBP vs. MWPM &amp; Five Falsifications</b> (<a href="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">Dark</a> · <a href="./assets/fig3_willow_negative_controls_and_falsifications_light.svg">Light</a> · <a href="./assets/fig3_willow_negative_controls_and_falsifications.png">PNG</a>). Left: fusion cuts <code>-5,885..-6,209</code> errs then plateaus at <code>~1.600e-3</code>. Right: five rejected models.</em>
</p>

---

## 1. Full Ablation Table (`1,300,000` Scored Shots)

Shot-noise `95% CI` (`1.96 * SE`) and unrounded point deltas (`eps_a - eps_Libra`; paired bootstrap `95% CIs` in parens) from `results/*.json`. `Unsup.*` = unsupervised per-fold DEMs with global scalars on `10%` Even slice:

| Decoder Family / Configuration | Labels | `eps_7` (`x 10^-3`, 95% CI) | `X` | `Z` | Total Errors | Exact Delta vs. `Libra` (Boot. `95% CI`) |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| `Static CorrMWPM (RL_OPT DEM)` | `0` | `2.2113 +/- 0.0132` | `2.3290` | `2.0937` | `262,697` | `+0.5000` (`[+0.4875, +0.5123]`) |
| `+ 10k-Block Spitz Covariance DEM` | `0` | `2.1389 +/- 0.0129` | `2.2949` | `1.9830` | `256,583` | `+0.4276` (`-6,114` vs. static) |
| `Tesseract A* Decoder (36.2k sub.)` | `0` | `1.7964 +/- 0.0690` | `1.9304` | `1.6625` | `3,574/36.2k` | 36-MWPM neural: `-0.1347` (`p=0.0005`) |
| *Ref: `Nishimori Cascade` (`2612.20553`)* | *`0` (static)* | *`1.79 +/- 0.01`* | *N/A* | *N/A* | *N/A* | *Static RL prior; 1.8-2.4x faster* |
| *Ref: `Diting` (`2612.28191`, 1-sig SE)* | *`0` (static)* | *`1.732 +/- 0.096`* | *N/A* | *N/A* | *N/A* | *Static RL prior; diff. fit protocol* |
| **`Shipped Libra 100x` (Google Anchor)** | **`0`** | **`1.7113 +/- 0.0107`** | **`1.8592`** | **`1.5635`** | **`218,634`** | **Anchor (`0.0000`)** |
| `36-Matcher Free-Energy + Ancilla |2>` | `0` | `1.7093 +/- 0.0107` | `1.8538` | `1.5648` | `218,698` | `-0.0021` (`[-0.0115, +0.0074]`) |
| `EBP Single-Pass (Static 10k-DEM)` | `Unsup.*` | `1.6956 +/- 0.0107` | `1.8487` | `1.5424` | `217,648` | `-0.0158` (`[-0.0259, -0.0057]`) |
| `EBP Single-Pass (Temp. + Timelike)` | `Unsup.*` | `1.6841 +/- 0.0106` | `1.8420` | `1.5262` | `216,460` | `-0.0273` (`[-0.0372, -0.0170]`) |
| **`EBP 5-Config tanh-Margin Average`** | **`Unsup.*`** | **`1.6675 +/- 0.0105`** | **`1.8159`** | **`1.5191`** | **`215,059`** | **`-0.0439` (`[-0.0534, -0.0341]`)** |
| `36-Matcher Neural+EM Post-Processor` | CV | `1.6640 +/- 0.0105` | `1.8217` | `1.5064` | `214,434` | `-0.0473` (`-4,200` errs vs. Libra) |
| **`Pure EBP Calibrated (No MWPM)`** | **CV** | **`1.6598 +/- 0.0105`** | **`1.8128`** | **`1.5067`** | **`214,351`** | **`-0.0516` (`[-0.0612, -0.0424]`)** |
| `Log-Odds Fusion (3-Cfg EBP + MWPM)` | CV | `1.6017 +/- 0.0102` | `1.7571` | `1.4464` | `208,706` | `-0.1096` (`[-0.1187, -0.1001]`) |
| **`Log-Odds Fusion (5-Cfg EBP + MWPM)`** | **CV** | **`1.6012 +/- 0.0102`** | **`1.7571`** | **`1.4452`** | **`208,549`** | **`-0.1102` (`[-0.1193, -0.1007]`)** |
| `Threshold Fallback (5-Cfg EBP -> MWPM)` | CV | `1.6008 +/- 0.0102` | `1.7566` | `1.4449` | `208,258` | `-0.1106` (`[-0.1198, -0.1011]`) |
| **`Threshold Fallback (3-Cfg EBP -> MWPM)`** | **CV** | **`1.5988 +/- 0.0102`** | **`1.7534`** | **`1.4443`** | **`208,225`** | **`-0.1125` (`[-0.1216, -0.1035]`)** |
| *Ref: `AlphaQubit 1` (Nature 2025)* | *TPU+HW FT* | *`1.43 +/- 0.03`* | *N/A* | *N/A* | *N/A* | *`+0.169e-3` ahead of fallback* |
| *Ref: `AlphaQubit 2` (`2512.07737`)* | *TPU+HW FT* | *`~1.42`* | *N/A* | *N/A* | *N/A* | *`+0.179e-3` ahead of fallback* |

**Seed Stability:** `5`-cfg log-odds `{101,202,303}` = `1.6021 / 1.6012 / 1.6014e-3`; `3`-cfg = `1.6025 / 1.6015 / 1.6028e-3`; row-shuffled leakage control = `-13 / 16,000` shots (null).

---

## 2. Verification & Reproduction

[`audit_purity.py`](./audit_purity.py) checks across `13` scripts & `36` `.npz` archives in [`predictions/`](./predictions/): (1) clean AST, zero `sweep_bits.b8` (Pauli frame), `measurements.b8` confined to ancilla helpers, (2) AST label-blindness across `7` workers, (3) evaluator sanity checks + live **`XOR 0xFF` inversion of all 49 final data-qubit bits (`0/50k` diffs across matching & EBP extractors, and downstream neural post-processors by inheritance)**, and (4) fold-disjointness across `36/36` archives. *(Audits readout isolation & split disjointness only.)*

```bash
python3 -m pip install -r requirements.txt  # add -r requirements-macos-mlx.txt on Apple Silicon
export WILLOW_D7_ROOT=/path/to/zenodo_13273331/d7_at_q6_7
python3 audit_purity.py
python3 eval_willow_d7.py --pred-npz predictions/cv_stage8_ebp_dyn_3seed.npz --compare-npz predictions/cv_full_transmon_seam_3seed.npz --crash-test
python3 eval_willow_d7.py --pred-npz predictions/cv_stage7_zero_param_handoff.npz --compare-npz predictions/cv_full_transmon_seam_3seed.npz --crash-test
```

## 3. Five Documented Falsifications (`HISTORY_ABLATION.tsv`)

1. **Raw-Syndrome Transformer (single T4 GPU):** `512k` `Stim` shots with per-round synthetic readout ("fake-ending") labels + `3` hw epochs scored `23.42e-3 -> 21.97e-3` on Fold 0 `X` (`r=10..90`; `49.2%` at `r=90`).
2. **Matching-Free (End-to-End) 3D Neural Decoder (`1.98M` params):** Local stabilizer BCE converged (`0.73 -> 0.175`), but parity `logit_std` decayed as `0.632^(r/5)` (`eps_7 = 10.41e-3`).
3. **1st-Order Matching-Weight Perturbation Features:** Tuning gain reversed on `130k` blind val (`1.6942` vs. `1.6900` base & `1.6922` shuffled, `95% CI [-0.0062, +0.0149]`).
4. **Auxiliary Binary Next-Round Stabilizer Head:** Added `+66` errs on Fold `0` (`1.7042` vs. `1.7033e-3`).
5. **Multigrid Spacetime Coarsening:** Degraded `X`-basis runs to `1.7181e-3` by blurring `1`-round `CZ` hooks.

**Files:** [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md), [`eval_willow_d7.py`](./eval_willow_d7.py), [`audit_purity.py`](./audit_purity.py), [`ebp_lib.py`](./ebp_lib.py), [`stage7_ebp_cv.py`](./stage7_ebp_cv.py), [`stage7_assemble_cv.py`](./stage7_assemble_cv.py), [`stage8_cuda_ebp.py`](./stage8_cuda_ebp.py), [`stage8_run_cv.py`](./stage8_run_cv.py), [`aq2fe_pretrain.py`](./aq2fe_pretrain.py), [`predictions/`](./predictions/), [`results/`](./results/).

---

<sub>MIT License · inside <a href="../../README.md"><code>mizopl/we-star</code></a> · engineered and verified by <b>we*</b> (agentic systems powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
