# Willow `d=7` Surface-Code Decoding: Transmon-Physics Correlated Ensemble (`we*`)

<sub><b>we*</b> = one independent researcher (<a href="https://github.com/mizopl">@mizopl</a>) + AI coding agents (Claude and Gemini) + empirical verification scripts · <a href="https://doi.org/10.5281/zenodo.25295273">DOI: 10.5281/zenodo.25295273</a></sub>

Reproducible, leakage-audited decoding pipeline for Google Quantum AI's public Willow `d=7` surface-code memory dataset ([Zenodo 13273331](https://doi.org/10.5281/zenodo.13273331), `1,300,000` scored experimental shots across `26` runs, `X`/`Z` bases, `r = 10..250`). Under strict 2-fold Even/Odd shot cross-validation across `3` seeds (`{101, 202, 303}`), Stage 6 reaches **`eps_7 = 1.6640e-3 +/- 0.0105e-3`** (`95% CI`; `214,434` errors), cutting **`4,200` logical errors** (`-0.0473e-3`) vs. Google's shipped `100`-matcher `Libra` baseline (`1.7113e-3 +/- 0.0107e-3`, `95% CI`, `218,634` errors; paired `95% CI = [-0.0564, -0.0376]e-3`, `~10 sigma`, `0/2000` bootstrap flips). On a `36,200`-shot `26`-run subset against unmodified C++ `quantumlib/tesseract-decoder` (`short-beam-sparsify-surface-code-like` preset, `RL_OPT` prior; `1.7964e-3`, `3,574` errors), Stage 6 achieves `1.6617e-3` (`3,387` errors, delta **`-0.1347e-3`**, paired `95% CI = [-0.2127, -0.0512]e-3`, `1/2000` flips, one-sided `p = 0.0005`).

## Limitations First

- **Gap to `AlphaQubit 1/2` remains open:** Stage 6 (`1.6640e-3`) sits **`+0.234e-3`** above TPU-pretrained `AlphaQubit 1` (`1.43e-3 +/- 0.03e-3`, Nature 2025) and **`+0.244e-3`** above `AlphaQubit 2` (`~1.42e-3`, 95% CI `[1.38, 1.46]e-3`, `arXiv:2512.07737`). On a `200,000`-shot Even diagnostic OOF subset (`r = 10, 50, 90, 210`, `23,538` errors), `85.19%` (`20,052/23,538`) are non-unanimous shots where both `L0=0` and `L0=1` appear among our `M=36` matchers (bottlenecked by 1-bit shot supervision without large-scale simulated pretraining); `14.81%` (`3,486/23,538`) are unanimous `M=36` blind spots (`28%` at `r=10`, `9.8%` at `r=210`).
- **Supervised CV vs. zero-label scope:** Stages `1..4` use **zero** logical labels (`Stage 4 = 1.7093e-3`, matching `100x` `Libra 1.7113e-3` unsupervised; vs. `Tesseract` on the `36.2k` subset, Stage 4 is `1.7222e-3`, delta `-0.0742e-3`, 95% CI `[-0.1518, +0.0065]e-3`). Our prior-only 3-seed model trained strictly on `r=13` calibration runs (`0` scored-shot labels) reaches `1.7233e-3 +/- 0.0107e-3` (`X = 1.8498e-3 < Libra X 1.8592e-3`). Replicating Stage 6 (`1.6640e-3`) requires strict `650k/650k` Even/Odd supervised CV across the `26` scored runs.
- **Offline throughput and fixed patch:** Runs offline on CPU/GPU (not a sub-microsecond real-time FPGA decoder) and evaluates only `d7_at_q6_7` (the `d=3` and `d=5` patches in Zenodo `13273331` are not tested here).
- **Documented falsifications:** Four candidate upgrades failed controlled validation and were explicitly rejected (Section 3 & Figure 3).

## In Plain Language

Standard matching decoders (`PyMatching` / `Libra`) assume a static noise graph calibrated once across an entire `50,000`-shot run. On real Willow hardware, two effects break that assumption: (1) bulk stabilizer firing rates drift `1.3x-1.5x` above the static `RL_OPT` prior alongside `10k`-shot acquisition-window shifts (largest gains at `Z/r90: -580` and `Z/r210: -633` across all five `10k` blocks), and (2) `Y`-errors, `CZ` hooks, and transmon `|2>` leakage excite `3`- and `4`-body hyperedges.

Our 6-stage pipeline addresses both (full technical walkthrough in [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md)):
1. **Unsupervised Non-Stationary DEM (`Acq5 + Stationary Spitz`, `0` labels):** Re-estimates pairwise covariance noise per `10k`-shot window (`-6,114` errors vs. static `RL_OPT` MWPM).
2. **`M=36` ExactHyper Free Energy (`0` labels):** Evaluates `36` correlated-matching decompositions (one matcher in RAM at a time for L3 cache locality) via Boltzmann log-partition free energy, matching `100x` `Libra` (`1.7107e-3`).
3. **Non-Concurrent `CZ |2>` Cylinders & Ancilla Leakage (`0` labels):** Adds ancilla-only leakage cylinder indicators (`1.7093e-3`).
4. **`SeamConvGraphParityNet` + `Gallager-EM` (3-seed Even/Odd CV):** Combines `M=36` margins with differentiable `GF(2)` parity refinement to reach **`1.6640e-3`** (`-4,200` errors vs. `Libra`).

**Central Files:** [`eval_willow_d7.py`](./eval_willow_d7.py) (WLS evaluator + 3-vector crash test), [`audit_purity.py`](./audit_purity.py) (5-check purity & ancilla-firewall auditor), [`assemble_and_eval_cv_h3.py`](./assemble_and_eval_cv_h3.py) (CV assembler).

---

## Visual Overview

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig1_willow_ablation_ladder_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig1_willow_ablation_ladder_light.svg">
    <img alt="Willow d=7 6-stage ablation ladder" src="./assets/fig1_willow_ablation_ladder_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 1: 6-Stage Strict Even/Odd CV Ablation Ladder</b> (<a href="./assets/fig1_willow_ablation_ladder_dark.svg">Dark</a> · <a href="./assets/fig1_willow_ablation_ladder_light.svg">Light</a> · <a href="./assets/fig1_willow_ablation_ladder.png">PNG</a>). Weighted WLS <code>eps_7</code> (<code>95% CI</code>) across <code>1,300,000</code> shots: unsupervised Stages 3-4 match <code>Libra</code> (<code>1.7113e-3</code>); Stage 6 reaches <code>1.6640e-3</code> (<code>-4,200</code> errors, <code>~10 sigma</code>), remaining <code>+0.234e-3</code> above <code>AlphaQubit 1</code> (<code>1.43 +/- 0.03e-3</code>).</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig2_willow_per_round_and_error_anatomy_light.svg">
    <img alt="Per-round Stage 6 minus Libra error reduction and M=36 error anatomy" src="./assets/fig2_willow_per_round_and_error_anatomy_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 2: Per-Round Drift Gains, Stability, and Error Anatomy</b> (<a href="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">Dark</a> · <a href="./assets/fig2_willow_per_round_and_error_anatomy_light.svg">Light</a> · <a href="./assets/fig2_willow_per_round_and_error_anatomy.png">PNG</a>). Largest error drops occur at <code>Z/r90 (-580)</code> and <code>Z/r210 (-633)</code> across all five 10k-shot blocks where bulk stabilizer rates drift above static <code>RL_OPT</code>; 3-seed SD is <code>0.0023e-3</code>; <code>85.19%</code> of errors on the <code>200k</code> Even OOF subset are non-unanimous.</em>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig3_willow_negative_controls_and_falsifications_light.svg">
    <img alt="Documented falsifications and blinded Even-Val validation gate" src="./assets/fig3_willow_negative_controls_and_falsifications_light.svg" width="880">
  </picture>
  <br>
  <em><b>Figure 3: Documented Falsifications and Blinded Validation Gates</b> (<a href="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">Dark</a> · <a href="./assets/fig3_willow_negative_controls_and_falsifications_light.svg">Light</a> · <a href="./assets/fig3_willow_negative_controls_and_falsifications.png">PNG</a>). Panel A: proposal-free 3D parity <code>logit_std</code> collapse (<code>0.755 -> 0.0006</code>, <code>eps_7 = 10.41e-3</code>). Panel B: blind <code>130k Even-Val</code> gate catching and blocking the <code>1-Jet</code> mirage (<code>1.6942</code> vs. <code>Arm 0 1.6900</code> and <code>Shuffled 1.6922</code>).</em>
</p>

---

## 1. 6-Stage Ablation Ladder (`1,300,000` Scored Shots)

All uncertainties below are `95% CI` half-widths (`1.96 * SE`) from `results/cv_h3_full_ablation_report.json`, `results/stage0_shipped_baselines.json`, and `results/p1_h12_summary.json`:

| Decoder / Stage | Labels | `eps_7` (`x 10^-3`, 95% CI) | `X` | `Z` | Total Errors | Delta vs. Anchor |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| `PyMatching CorrMWPM (SI1000)` | `0` | `2.3348 +/- 0.0138` | `2.4434` | `2.2261` | `272,679` | `+54,045` vs. `Libra` |
| `Stage 1: PyMatching CorrMWPM (RL_OPT)` | `0` | `2.2113 +/- 0.0132` | `2.3290` | `2.0937` | `262,697` | `+44,063` vs. `Libra` |
| `Stage 2: + Acq5 & Stationary Spitz DEM` | `0` | `2.1389 +/- 0.0129` | `2.2949` | `1.9830` | `256,583` | `-6,114` vs. Stage 1 |
| `Unmodified C++ Tesseract (36.2k sub.)` | `0` | `1.7964 +/- 0.0690` | `1.9704` | `1.6225` | `3,574/36.2k` | Stage 6: `-0.1347e-3` (`p=0.0005`) |
| `Prior-Only 3-Seed (r=13 fit only)` | `r=13` | `1.7233 +/- 0.0107` | **`1.8498`** | `1.5969` | `220,222` | beats `Libra` on `X` |
| **`Shipped Libra 100x` (Google Anchor)** | **`0`** | **`1.7113 +/- 0.0107`** | **`1.8592`** | **`1.5635`** | **`218,634`** | **Anchor (`0`)** |
| `Stage 3: + M=36 ExactHyper Free Energy` | `0` | `1.7107 +/- 0.0107` | `1.8560` | `1.5654` | `219,032` | matches `Libra` (`0` labels) |
| `Stage 4: + Non-Concurrent CZ |2> & Ancilla` | `0` | `1.7093 +/- 0.0107` | `1.8538` | `1.5648` | `218,698` | `-0.0020e-3` (`0` labels) |
| `Stage 5: + 3-Seed SeamConv & Gallager-EM` | CV | `1.6643 +/- 0.0105` | `1.8179` | `1.5106` | `214,614` | `-4,020` vs. `Libra` (no ancilla) |
| **`Stage 6: Full 3-Seed Ensemble (CV)`** | **CV** | **`1.6640 +/- 0.0105`** | **`1.8217`** | **`1.5064`** | **`214,434`** | **`-4,200` (`[-0.0564, -0.0376]e-3`)** |
| *Reference: `AlphaQubit 1` (Nature 2025)* | *TPU+FT* | *`1.43 +/- 0.03`* | *N/A* | *N/A* | *N/A* | *`+0.234e-3` ahead of Stage 6* |
| *Reference: `AlphaQubit 2` (`2512.07737`)* | *TPU+FT* | *`~1.42`* | *N/A* | *N/A* | *N/A* | *`+0.244e-3` ahead of Stage 6* |

**Seed and Fold Stability (`Stage 6`):** Seeds `{101, 202, 303}` yield `1.6680`, `1.6638`, `1.6674` (`1.6664 +/- 0.0023e-3` SD; ensemble `1.6640e-3`). Strict disjoint folds yield `Fold 0 (650k Odd) = 1.6630e-3` and `Fold 1 (650k Even) = 1.6647e-3`.

---

## 2. Cold Verification and Leakage Firewall

[`audit_purity.py`](./audit_purity.py) enforces five automated checks: (1) zero formal-proof crypto-theater files, (2) zero `sweep_bits.b8` references and strict confinement of `measurements.b8` reads to `load_ancilla_measurements_firewall`, (3) AST static verification that all cluster/feature workers are blind to `obs_flips_actual` and `obs_flips_predicted`, (4) a live 4th-vector **`XOR 0xFF` corruption test on the final 49 data-qubit readout bits in `measurements.b8` (`0 / 50,000` prediction diffs)**, and (5) manifest validation across all `20` `.npz` archives in [`predictions/`](./predictions/).

```bash
python3 -m pip install -r requirements.txt
export WILLOW_D7_ROOT=/path/to/zenodo_13273331/d7_at_q6_7

# 1. Run 5-check purity, AST firewall, manifest, and XOR 0xFF invariance audit
python3 audit_purity.py

# 2. Evaluate Stage-6 3-seed ensemble + 3-vector evaluator crash test
python3 eval_willow_d7.py --pred-npz predictions/cv_full_transmon_seam_3seed.npz --crash-test

# 3. Re-aggregate full 6-stage ablation report from predictions/*.npz
python3 assemble_and_eval_cv_h3.py
```

Without `WILLOW_D7_ROOT`, `audit_purity.py` runs Checks `1`, `2`, `3`, and `5` offline and cleanly skips Check `4`.

---

## 3. Documented Falsifications (`HISTORY_ABLATION.tsv`)

1. **Proposal-Free 3D `WillowBiAQ2PredPost` (`1.98M` params):** Local `Pred/Post` BCE converged (`0.73 -> 0.175`), but global parity `logit_std` collapsed across rounds (`0.755 -> 0.120 -> 0.017 -> 0.0006`, `eps_7 = 10.41e-3`).
2. **Phase-3 Binary `PredPost` Head:** Added `+66` errors on Fold `0` (`1.7042e-3` vs. `1.7033e-3`). Rejected.
3. **Dyadic 4D V-Cycle Coarsening:** Degraded `X`-basis runs to `1.7181e-3`. Rejected.
4. **`1-Jet` Dual Derivative & `U0` Escape Gate:** Improved `65k` `Even-Tune` (`1.6046 -> 1.5991`), but reversed on blind `130k Even-Val` (`Arm 1 = 1.6942e-3` vs. `Arm 0 = 1.6900e-3` and `Arm 3 Shuffled = 1.6922e-3`, delta `+0.0042e-3`, `95% CI [-0.0062, +0.0149]`). Blocked from promotion.

---

## Package Contents

- [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md): Technical walkthrough of bulk/10k-block drift, `M=36` ExactHyper free energy, `CZ |2>` cylinders, `GF(2)` parity refinement, and falsifications.
- [`eval_willow_d7.py`](./eval_willow_d7.py), [`audit_purity.py`](./audit_purity.py): Official-equivalence WLS evaluator, 3-vector crash test, and 5-check purity auditor.
- [`extract_d7_stream.py`](./extract_d7_stream.py), [`run_stage0_baselines.py`](./run_stage0_baselines.py), [`run_p1_seam_hypergraph.py`](./run_p1_seam_hypergraph.py), [`colab_run_p1_and_tesseract_h12.py`](./colab_run_p1_and_tesseract_h12.py), [`colab_run_cv_fold_h3.py`](./colab_run_cv_fold_h3.py), [`assemble_and_eval_cv_h3.py`](./assemble_and_eval_cv_h3.py): Full Stage 0..6 extraction, training, `Tesseract` replay, and aggregation code.
- [`predictions/`](./predictions/) (`20` `.npz` archives), [`results/`](./results/) (JSON reports + `Tesseract` subset), [`HISTORY_ABLATION.tsv`](./HISTORY_ABLATION.tsv), [`assets/`](./assets/) (`fig1` to `fig3` Dark/Light SVGs & PNGs).

---

## Part of the `we-star` Research Graph

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Willow d=7 illuminated inside the we-star Obsidian vault graph" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
  <br>
  <sub>Campaign <code>#51</code> inside the <a href="../../README.md"><code>mizopl/we-star</code></a> open-science vault (6,252 nodes, <a href="../../docs/CAMPAIGN_INDEX.md">51 archived campaigns</a>).</sub>
</p>
