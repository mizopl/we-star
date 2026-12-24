# Willow `d=7` Surface-Code Decoding: Non-Stationary EBP & Transmon-Physics Fusion (`we*`, v2.0)

<sub><b>we*</b> = one independent researcher (<a href="https://github.com/mizopl">@mizopl</a>) + AI coding agents (powered by Gemini) + empirical verification scripts · <a href="https://doi.org/10.5281/zenodo.25295273">DOI: 10.5281/zenodo.25295273 (v1.0.1 archive)</a></sub>

Reproducible, leakage-audited decoding pipeline for Google Quantum AI's public Willow `d=7` surface-code dataset ([Zenodo 13273331](https://doi.org/10.5281/zenodo.13273331), `1,300,000` scored shots across `26` runs, `X`/`Z` bases, `r = 10..250`). Pairing non-stationary DEM estimation (`Acq5 + Spitz`) with Nishimori-tempered Extrinsic Belief Propagation (`EBP`, `arXiv:2612.29412`, `arXiv:2612.20553`) and `M=36` correlated matching (`Stage 6`) gives:

- **Zero-label (`0` labels, `0` Stage 6):** `5`-arm `EBP` log-sum-exp (`cv_stage8_ebp_5arm_lse_0label.npz`) reaches **`eps_7 = 1.6675e-3 +/- 0.0105e-3`** (`215,059` errors; **`-3,575`** vs. Google's shipped `100`-matcher `Libra` `1.7113e-3`, `95% CI [-0.0534, -0.0341]e-3`, `0/2000` flips); single-arm `M=1` `EBP` (`1.6841e-3`) beats `100x Libra` by `-2,174` errors.
- **Pure `EBP-only` (2-fold CV, `0` Stage 6):** `cv_stage8_ebp_only_3seed.npz` reaches **`1.6598e-3 +/- 0.0105e-3`** (`214,351` errors), beating our earlier `Stage 6` (`1.6640e-3`) with no Blossom ensemble.
- **Orthogonal `EBP + MWPM` Fusion (2-fold CV, 3 seeds `{101, 202, 303}`):**
  - Primary `Stage 8` Bayes (`cv_stage8_ebp_dyn_3seed.npz`): **`1.6012e-3 +/- 0.0102e-3`** (`208,549` errors; **`-10,085`** vs. `Libra`, `95% CI [-0.1193, -0.1007]e-3`; `-5,885` vs. `Stage 6`; `Stage 7` `1.6017e-3`).
  - Fixed-rule co-result (`cv_stage7_zero_param_handoff.npz`): **`1.5988e-3 +/- 0.0102e-3`** (`208,225` errors; `X = 1.7534e-3`, `Z = 1.4443e-3`; **`-10,409`** vs. `Libra`, closing `~40%` of the `Libra -> AlphaQubit 1` gap without TPU pretraining).

## Limitations First

- **Gap to `AlphaQubit 1/2` remains open (`~1.600e-3` saturation floor):** `Stage 7/8` (`1.5988..1.6012e-3`) sits **`+0.169..0.171e-3`** above TPU-pretrained `AlphaQubit 1` (`1.43 +/- 0.03e-3`, Nature 2025) and **`+0.179..0.181e-3`** above `AlphaQubit 2` (`~1.42e-3`, `[1.38, 1.46]e-3`, `arXiv:2512.07737`). `Stage 8` (`1.6012e-3`) moved only `-0.0006e-3` past `Stage 7` (`1.6017e-3`, CI `[-0.0030, +0.0021]e-3`), showing hard saturation at `~1.600e-3`.
- **Raw-syndrome Transformer falsified at `1xT4` scale:** Training `WillowAQ2FE` (`dim=192`, `4` layers, `Fake-Endings` supervision) from scratch on `512k` `Stim` DEM shots + `3` hardware epochs scored `21.97e-3` on `Fold 0 X` (`r=10..90`; `49.2%` at `r=90`). Breaking `< 1.59e-3` likely requires differentiable BP or `>= 10^8`-shot H100/TPU pretraining.
- **Disclosures on `stage7_handoff` and dynamic `|2>` in BP:** `stage7_handoff` (`1.5988e-3`) fixes `3` constants (`c_tanh=0.35`, `w_rl=0.5`, `tau_mg=2.5/3.5`) picked on `{8} mod 10` (`1.17M` excl. `{8}` scores `1.5973e-3`; untouched `Fold 0 Odd 650k` scores `1.5983e-3`). Standalone `|2>` inside BP (`ebp_st4`, `w_dw=0.85`) added `+497` errors over static `ebp_acq5` (`1.6990e-3` vs. `1.6956e-3`), helping only via `3`-arm LSE diversity (`-1,326`).
- **Offline and single patch:** Offline CPU/GPU (`~0.56 ms/shot` Metal EBP, not `< 1 us/cycle` FPGA) on `d7_at_q6_7` only (`d=3, 5` untested). Five falsifications are in Section 3 and Figure 3.

## In Plain Language

Standard matching decoders (`PyMatching` / `Libra`) assume a static 2-detector noise graph. Real Willow hardware breaks both assumptions: (1) bulk stabilizer rates drift `1.3x-1.5x` above `RL_OPT` across `10k`-shot acquisition blocks (`D56` bistable TLS switching `0.18 <-> 0.82`), and (2) `Y` errors, `CZ` hooks, and transmon `|2>` leakage excite `3`- and `4`-body hyperedges.

Our 8-stage pipeline addresses both (equations and literature citations in [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md)):
1. **Non-Stationary Hardware DEM (`Stage 2`, `0` labels):** Per-`10k`-shot `Acq5` + stationary bulk-pooled `Spitz` covariance DEM (`-6,114` errors vs. static `RL_OPT`).
2. **Matching Free Energy + `CZ |2>` Cylinders (`Stages 3-6`):** `M=36` `ExactHyper` Boltzmann free energy (`1.7093e-3`, `0` labels) refined by 3-seed `SeamConvGraphParityNet` + `Gallager-EM` (`1.6640e-3`, `-4,200` vs. `Libra`).
3. **Full-Hypergraph Extrinsic Belief Propagation (`Stages 7-8`, `0` labels):** Sum-Product `EBP` (`arXiv:2612.29412`) at Nishimori temperature (`beta in [0.72, 0.80]`, `arXiv:2612.20553`) directly over undecomposed `3/4`-body hyperedges beats `100x Libra` with zero labels (`M=1: 1.6841e-3`; `5-arm LSE: 1.6675e-3`, `-3,575` errors) and beats `Stage 6` solo when calibrated (`1.6598e-3`).
4. **Orthogonal `EBP + MWPM` Fusion (`Stages 7-8`):** `EBP` resolves local hyperedge clusters while `MWPM` resolves long global chains where loopy BP oscillates; combining both cuts another `-6,209` errors down to **`1.5988..1.6012e-3`** (`-10,409` vs. `Libra`).

**Central Files:** [`eval_willow_d7.py`](./eval_willow_d7.py) (WLS evaluator + 3-vector crash test), [`audit_purity.py`](./audit_purity.py) (5-check AST & `XOR 0xFF` firewall across all `9` scripts and `36` `.npz` archives), [`stage7_ebp_cv.py`](./stage7_ebp_cv.py), [`stage8_cuda_ebp.py`](./stage8_cuda_ebp.py).

---

## Visual Overview

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig1_willow_ablation_ladder_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig1_willow_ablation_ladder_light.svg">
    <img alt="Willow d=7 8-stage ablation ladder from CorrMWPM to EBP + MWPM fusion" src="./assets/fig1_willow_ablation_ladder_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 1: 8-Stage Strict 2-Fold CV Ablation Ladder</b> (<a href="./assets/fig1_willow_ablation_ladder_dark.svg">Dark</a> · <a href="./assets/fig1_willow_ablation_ladder_light.svg">Light</a> · <a href="./assets/fig1_willow_ablation_ladder.png">PNG</a>). Weighted <code>eps_7</code> (<code>95% CI</code>) across <code>1.3M</code> shots: 0-label <code>EBP 5-arm</code> reaches <code>1.6675e-3</code>; <code>Stage 7/8</code> fusion reaches <code>1.5988..1.6012e-3</code> (<code>-10,409</code> vs. <code>Libra</code>).</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig2_willow_per_round_and_error_anatomy_light.svg">
    <img alt="Per-round drift gains and M=36 error anatomy" src="./assets/fig2_willow_per_round_and_error_anatomy_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 2: Per-Round Drift Gains and Error Anatomy</b> (<a href="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">Dark</a> · <a href="./assets/fig2_willow_per_round_and_error_anatomy_light.svg">Light</a> · <a href="./assets/fig2_willow_per_round_and_error_anatomy.png">PNG</a>). Largest gains appear at <code>Z/r90</code> and <code>Z/r210</code> where rates drift above static <code>RL_OPT</code>; <code>85.19%</code> of Stage-6 errors on the <code>200k</code> Even OOF subset are non-unanimous.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig3_willow_negative_controls_and_falsifications_light.svg">
    <img alt="EBP vs MWPM orthogonality and five controlled falsifications" src="./assets/fig3_willow_negative_controls_and_falsifications_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 3: EBP vs. MWPM Orthogonality and Five Falsifications</b> (<a href="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">Dark</a> · <a href="./assets/fig3_willow_negative_controls_and_falsifications_light.svg">Light</a> · <a href="./assets/fig3_willow_negative_controls_and_falsifications.png">PNG</a>). Panel A: orthogonal <code>EBP</code> + <code>MWPM</code> fusion cuts <code>-0.065e-3</code> before saturating at <code>~1.600e-3</code>. Panel B: five rejected architectures including <code>WillowAQ2FE</code> (<code>21.97e-3</code>).</em>
</p>

---

## 1. Full 8-Stage Ablation Table (`1,300,000` Scored Shots)

Uncertainties are `95% CI` half-widths (`1.96 * SE`) from `results/{stage0_shipped_baselines,cv_h3_full_ablation_report,stage7_cv_report,stage8_cv_report}.json`:

| Decoder / Stage | Labels | `eps_7` (`x 10^-3`, 95% CI) | `X` | `Z` | Total Errors | Paired Delta vs. `Libra` (`95% CI`) |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| `Stage 1: PyMatching CorrMWPM (RL_OPT)` | `0` | `2.2113 +/- 0.0132` | `2.3290` | `2.0937` | `262,697` | `+0.5000` (`[+0.4875, +0.5123]`) |
| `Stage 2: + Acq5 & Stationary Spitz DEM` | `0` | `2.1389 +/- 0.0129` | `2.2949` | `1.9830` | `256,583` | `+0.4276` (`-6,114` vs. Stage 1) |
| `Unmodified C++ Tesseract (36.2k sub.)` | `0` | `1.7964 +/- 0.0690` | `1.9304` | `1.6625` | `3,574/36.2k` | Stage 6: `-0.1347` (`p = 0.0005`) |
| `Prior-Only 3-Seed (r=13 fit only)` | `r=13` | `1.7233 +/- 0.0107` | `1.8498` | `1.5969` | `220,222` | `+0.0120` (beats `Libra` on `X`) |
| **`Shipped Libra 100x` (Google Anchor)** | **`0`** | **`1.7113 +/- 0.0107`** | **`1.8592`** | **`1.5635`** | **`218,634`** | **Anchor (`0.0000`)** |
| `Stage 4: M=36 ExactHyper + CZ |2>` | `0` | `1.7093 +/- 0.0107` | `1.8538` | `1.5648` | `218,698` | `-0.0021` (`[-0.0115, +0.0074]`) |
| `Stage 7: EBP_Acq5 (M=1, b=0.80)` | `0` | `1.6956 +/- 0.0106` | `1.8487` | `1.5424` | `217,648` | `-0.0158` (`-986` errs, `p=0.0005`) |
| `Stage 8: EBP Nishimori-Ridge (M=1)` | `0` | `1.6841 +/- 0.0106` | `1.8420` | `1.5262` | `216,460` | `-0.0272` (`-2,174` errs, `0` lbls) |
| **`Stage 8: EBP 5-Arm LSE (0 labels)`** | **`0`** | **`1.6675 +/- 0.0105`** | **`1.8159`** | **`1.5191`** | **`215,059`** | **`-0.0437` (`[-0.0534, -0.0341]`)** |
| `Stage 6: M=36 SeamConv + Gallager-EM` | CV | `1.6640 +/- 0.0105` | `1.8217` | `1.5064` | `214,434` | `-0.0473` (`-4,200` errs, v1.0.1) |
| **`Stage 8: Pure EBP-Only (0 St6)`** | **CV** | **`1.6598 +/- 0.0105`** | **`1.8128`** | **`1.5067`** | **`214,351`** | **`-0.0518` (beats St6 solo)** |
| `Stage 7: Bayes Fusion (3-seed)` | CV | `1.6017 +/- 0.0102` | `1.7571` | `1.4464` | `208,706` | `-0.1095` (`-9,928` errs) |
| **`Stage 8: Bayes Fusion (3-seed)`** | **CV** | **`1.6012 +/- 0.0102`** | **`1.7571`** | **`1.4452`** | **`208,549`** | **`-0.1102` (`[-0.1193, -0.1007]`)** |
| **`Stage 7: Fixed-Rule Handoff`** | **CV** | **`1.5988 +/- 0.0102`** | **`1.7534`** | **`1.4443`** | **`208,225`** | **`-0.1126` (`-10,409` errs)** |
| *Ref: `AlphaQubit 1` (Nature 2025)* | *TPU+FT* | *`1.43 +/- 0.03`* | *N/A* | *N/A* | *N/A* | *`+0.169e-3` ahead of Stage 7* |
| *Ref: `AlphaQubit 2` (`2512.07737`)* | *TPU+FT* | *`~1.42`* | *N/A* | *N/A* | *N/A* | *`+0.179e-3` ahead of Stage 7* |

**Seed & Fold Stability:** `Stage 8` Bayes seeds `{101, 202, 303}` score `1.6021 / 1.6012 / 1.6014e-3`; `Stage 7` Bayes scores `1.6025 / 1.6015 / 1.6028e-3` (`Fold 0 Odd 1.6011e-3`, `Fold 1 Even 1.6017e-3`); `te_idx` shuffled-leakage separator delta = `-13 / 16,000` shots.

---

## 2. Cold Verification and Leakage Firewall

[`audit_purity.py`](./audit_purity.py) enforces five automated checks across all `9` production scripts and `36` `.npz` archives in [`predictions/`](./predictions/): (1) zero formal-proof crypto-theater files, (2) zero `sweep_bits.b8` references and strict confinement of `measurements.b8` reads to ancilla firewall helpers, (3) AST label-blindness of feature workers, (4) live **`XOR 0xFF` corruption test on all 49 final data-qubit readout bits (`0 / 50,000` diffs)**, and (5) strict fold-disjointness manifest checks across all `36` archives.

```bash
python3 -m pip install -r requirements.txt
export WILLOW_D7_ROOT=/path/to/zenodo_13273331/d7_at_q6_7
python3 audit_purity.py
python3 eval_willow_d7.py --pred-npz predictions/cv_stage8_ebp_dyn_3seed.npz --compare-npz predictions/cv_full_transmon_seam_3seed.npz --crash-test
python3 eval_willow_d7.py --pred-npz predictions/cv_stage7_zero_param_handoff.npz --compare-npz predictions/cv_full_transmon_seam_3seed.npz --crash-test
```

---

## 3. Five Documented Falsifications (`HISTORY_ABLATION.tsv`)

1. **`WillowAQ2FE` Recurrent-Spatial Transformer (`1xT4`):** `512k` simulated `Stim` DEM shots (`Fake-Endings` per-round labels) + `3` hardware epochs scored `23.42e-3 -> 21.97e-3` on `Fold 0 X` (`r=10..90`; `49.2%` at `r=90`). Confirms raw-syndrome pretraining from scratch hits a compute wall without `>= 10^8`-shot H100/TPU scale.
2. **Proposal-Free 3D `WillowBiAQ2PredPost` (`1.98M` params):** Local `Pred/Post` BCE converged (`0.73 -> 0.175`), but parity `logit_std` decayed as `0.632^(r/5)` (`eps_7 = 10.41e-3`).
3. **`1-Jet` Dual Derivative & `U0` Escape Gate:** `Even-Tune` gain reversed on blind `130k Even-Val` (`1.6942` vs. `Arm 0 1.6900` and `Shuffled 1.6922`, `95% CI [-0.0062, +0.0149]`).
4. **Phase-3 Binary `PredPost` Head:** Added `+66` errors on Fold `0` (`1.7042e-3` vs. `1.7033e-3`).
5. **Dyadic 4D V-Cycle Coarsening:** Degraded `X`-basis runs to `1.7181e-3` by blurring 1-round `CZ` hooks.

---

## Package Contents

- [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md): Technical walkthrough (`Stages 1-8`, Nishimori `EBP`, `EBP + MWPM` fusion, falsifications).
- [`eval_willow_d7.py`](./eval_willow_d7.py), [`audit_purity.py`](./audit_purity.py): Official-equivalence WLS evaluator, 3-vector crash test, and 5-check purity auditor.
- [`stage7_ebp_cv.py`](./stage7_ebp_cv.py), [`stage8_cuda_ebp.py`](./stage8_cuda_ebp.py), [`aq2fe_pretrain.py`](./aq2fe_pretrain.py), plus `Stages 0-6` scripts (`extract_d7_stream.py`, `run_stage0_baselines.py`, `run_p1_seam_hypergraph.py`, `colab_run_p1_and_tesseract_h12.py`, `colab_run_cv_fold_h3.py`, `assemble_and_eval_cv_h3.py`).
- [`predictions/`](./predictions/) (`36` `.npz`), [`results/`](./results/), [`HISTORY_ABLATION.tsv`](./HISTORY_ABLATION.tsv), [`assets/`](./assets/).

---

<sub>MIT License · Campaign <code>#51</code> inside <a href="../../README.md"><code>mizopl/we-star</code></a> · engineered and verified by <b>we*</b> (agentic systems powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
