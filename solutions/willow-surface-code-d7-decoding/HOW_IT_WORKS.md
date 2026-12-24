# How It Works: Non-Stationary Hypergraph EBP & Correlated-Matching Fusion on Willow `d=7` (v2.0)

This note walks through the physical noise bottlenecks observed on Google Quantum AI's public Willow `d=7` surface-code memory dataset ([Zenodo 13273331](https://doi.org/10.5281/zenodo.13273331)), the four-part offline decoding architecture that cuts `10,085` (log-odds fusion) to `10,409` (threshold fallback) logical errors relative to Google's shipped `100`-matcher `Libra` baseline (`1.7113e-3 -> 1.5988..1.6012e-3`), and five plausible neural or matching extensions that failed controlled validation.

---

## 1. Why Static Matching Leaves `4,200+` Errors on the Table

In a rotated `d=7` surface code (`49` data qubits, `48` ancilla qubits), each memory shot runs for `r in {10, 30, ..., 250}` syndrome extraction rounds. Standard Minimum-Weight Perfect Matching (`PyMatching`) maps the Detector Error Model (`DEM`) onto a static weighted graph where every physical fault flips at most two detectors.

Inspecting raw Willow experimental shots reveals three mismatches between that static graph picture and real superconducting transmon hardware:

1. **Bulk Stabilizer Rate Drift & `10k`-Shot Acquisition Shifts:**
   Across long `Z` runs such as `Z/r90` and `Z/r210`, bulk stabilizer firing rates drift `1.3x-1.5x` above Google's shipped static `RL_OPT` DEM (e.g., stabilizer coordinates `(6, 6)` at `1.49x` in `Z/r90` and `(8, 2)` at `1.44x` in `Z/r210`), alongside `10k`-shot acquisition-window rate shifts (e.g., stabilizer `(10, 8)` rising to `0.155` in `Z/r90` block 2). Our `36`-matcher neural post-processor's `-580` (`Z/r90`) and `-633` (`Z/r210`) gains over `Libra` spread consistently across all five `10k`-shot blocks (`[-55, -119, -169, -91, -146]` and `[-118, -129, -150, -114, -122]`). A static DEM calibrated once across the full run under-weights these drifting edges.
2. **Hyperedge Correlations (`Y`-Errors and `CZ` Hooks):**
   A `Y` error triggers both `X`- and `Z`-type detectors simultaneously (`4`-body hyperedge); correlated `CZ` gate faults trigger `3`- or `4`-detector sets across neighboring cycles. Decomposing those hyperedges into independent `2`-detector graph edges discards the conditional correlation between `X` and `Z` syndromes.
3. **Transmon `|2>` Leakage Streaks:**
   When a transmon escapes out of the computational `{|0>, |1>}` subspace into `|2>`, it stops participating cleanly in subsequent `CZ` gates until reset or decay, leaving a temporally extended multi-round streak of anomalous ancilla detection events across adjacent cycles.

---

## 2. The Four-Part Offline Decoding Architecture

Every decoder family is evaluated on the exact same `1,300,000` scored shots (`eval_willow_d7.py`). Note on causality: our `2`-fold interleaved Even/Odd shot split and per-`10k`-shot block DEM re-estimation measure **offline post-hoc decoding** (train and test shots share the instantaneous hardware TLS/drift state inside each `10k`-shot block), not causal online drift tracking.

### Part 1: Unsupervised Non-Stationary `10k`-Block Covariance DEM (`0` Labels)
- **Problem:** Static `RL_OPT` correlated PyMatching (`2.2113e-3`) ignores shot-time drift.
- **Mechanism:** We partition each `50,000`-shot run into `5` consecutive `10,000`-shot acquisition blocks and re-estimate pairwise and boundary error probabilities directly from detector-detector covariance following Spitz et al. (2018, `arXiv:1712.02360`), regularized toward the stationary run prior using zero logical labels.
- **Result (`0` labels):** Drops `eps_7` from `2.2113e-3` to `2.1389e-3` (`-6,114` logical errors), with gains concentrated inside TLS-active `Z` runs.

### Part 2: `36`-Matcher Boltzmann Free-Energy Ensemble, Ancilla `|2>` Leakage, and Neural Post-Processor
- **Part 2a (`36`-Matcher Boltzmann Free-Energy Ensemble, `0` labels):** A single correlated matching graph commits to one fixed hyperedge decomposition and outputs only the minimum-weight path (zero-temperature limit). We construct `36` graph decompositions varying `X/Z` correlation weights, temporal edge scaling, and `10k`-block drift profiles (evaluating one matcher at a time across all shots to keep L3 cache warm). For each matcher `m in {1..36}`, we compute the minimum matching weight conditioned on logical flip `0` ($W_m^{(0)}$) and logical flip `1` ($W_m^{(1)}$) via complementary-gap matching (`arXiv:2312.04522`), combining them into an ensemble Boltzmann log-partition free energy with inverse temperature $\beta$ and uniform prior weights $w_m$:
  $$F(\text{shot}) = -\frac{1}{\beta}\log \sum_{m=1}^{36} w_m \exp(-\beta W_m^{(1)}) + \frac{1}{\beta}\log \sum_{m=1}^{36} w_m \exp(-\beta W_m^{(0)})$$
  This reaches **`1.7107e-3`**, matching Google's `100`-matcher `Libra` (`1.7113e-3`) with `0` supervised labels and `2.8x` fewer matchers.
- **Part 2b (Multi-Round Ancilla `|2>` Leakage Streaks, `0` labels):** Using **strictly ancilla measurements** (never final data-qubit readout bytes), we count temporally extended detection streaks across non-simultaneous `CZ` rounds around each edge (excluding simultaneous endpoints so normal Pauli flips do not self-trigger) and add empirical delta-LLR weights onto spacelike, timelike, and boundary edges, edging down to **`1.7093e-3`** (`218,698` errors).
- **Ancilla Firewall Verification:** `audit_purity.py` checks across all `13` production scripts that `sweep_bits.b8` (ground-truth Pauli frame) is never referenced, `measurements.b8` reads are confined to ancilla-only helpers, AST inspection confirms all `7` feature/EBP workers are blind to `obs_flips_actual` and `obs_flips_predicted`, and a live `50,000`-shot replay after inverting (`XOR 0xFF`) all 49 final data-qubit readout bits confirms `0 / 50,000` diffs across both matching and EBP feature extractors (and downstream neural post-processors by inheritance).
- **Part 2c (Neural + Parity-Belief Post-Processor, `2`-Fold Even/Odd CV, `3` Seeds):** To capture nonlinear interactions across the `36` matcher margins and ancilla leakage features, we train a `3`-seed ensemble (`seeds = {101, 202, 303}`) combining a compact spatiotemporal convolutional network over the `36` matcher margins (`colab_run_cv_fold_h3.py`) with an iterative expectation-maximization / soft-belief reliability weighting over the `36` matcher votes. Without ancilla leakage features this reaches `1.6643e-3`; with them it reaches **`1.6640e-3 +/- 0.0105e-3`** (`214,434` errors, `-4,200` vs. `Libra`, paired `95% CI = [-0.0564, -0.0376]e-3`).

### Part 3: Full-Hypergraph Extrinsic Belief Propagation (`EBP`) with Complementary-Gap MWPM Readout
- **Problem:** Even `36` graph decompositions remain limited to `2`-detector edges, leaving multi-body `Y`-error and `CZ`-hook clusters under-resolved.
- **Mechanism (building on Tobias & Placke `arXiv:2612.29412`, Chen et al. `arXiv:2612.20553`, Yi et al. `arXiv:2612.28191`, and Müller et al. `arXiv:2506.01779`):**
  1. **Sum-Product EBP -> Complementary-Gap MWPM Readout (`ebp_lib.py`, `stage7_ebp_cv.py`, `stage8_cuda_ebp.py`, `stage8_run_cv.py`):** Runs damped (`damp = 0.5`, `T = 60` iterations) Sum-Product EBP directly on the undecomposed `3`- and `4`-body Tanner hypergraph. Unlike Higgott et al.'s standard posterior belief-matching (which reweights a matching graph using full BP marginals), EBP passes **extrinsic** target-edge beliefs `g2x` from the hypergraph mapping checks into a virtual-detector complementary-gap MWPM decoder (`g = W_0 - W_1`), flipping negative-weight edges into effective syndrome offsets before solving `L=0` vs. `L=1` matchings.
  2. **Five EBP Configurations:**
     - `g_rl`: unmodified shipped `RL_OPT` DEM at `beta = 0.80`;
     - `g_acq5`: static per-`10k`-block Spitz covariance DEM at `beta = 0.80`;
     - `g_dyn`: per-`10k`-block DEM + per-shot dynamic `|2>`/`T1` edge weights (`w_dw = 0.85`, `beta = 0.80`);
     - `g_tlm`: CUDA C++ per-`10k`-block DEM with empirical inverse-temperature scaling (`beta_X = 0.72, beta_Z = 0.76`) and timelike measurement-edge weight (`w_tlm = 0.65`);
     - `g_ann`: low-confidence-gated annealed pass (`beta` linearly ramped `0.60 -> 0.82` over `60` iterations, run only on ambiguous shots where `|m_4| < 1.2`, capped at `<= 12%` smallest `|m_4|` per `10k`-shot block, with $m_4 = \tanh(0.35 g_{\text{acq5}}) + \tanh(0.35 g_{\text{dyn}}) + 0.5\tanh(0.35 g_{\text{rl}}) + \tanh(0.35 g_{\text{tlm}})$).

### Part 4: Consensus, Threshold Fallback, and Log-Odds Fusion (`stage7_assemble_cv.py`, `stage8_run_cv.py`)
- **`3`-config `tanh`-margin average:**
  $$m_3 = \tanh(0.35\,g_{\text{acq5}}) + \tanh(0.35\,g_{\text{dyn}}) + 0.5\,\tanh(0.35\,g_{\text{rl}})$$
- **`5`-config `tanh`-margin average:**
  $$m_5 = \frac{2.5}{4.0}\Bigl(\tanh(0.35\,g_{\text{acq5}}) + 0.7\,\tanh(0.35\,g_{\text{dyn}}) + 0.5\,\tanh(0.35\,g_{\text{rl}}) + \tanh(0.35\,g_{\text{tlm}}) + 0.8\,\tanh(0.35\,g_{\text{ann}})\Bigr)$$
- **Confidence-Threshold Fallback (`EBP -> MWPM`):** predicts `(m > 0)` whenever `|m| >= tau` (`tau = 2.5 / 3.5 = 0.7143`), otherwise defers to the fold-matched `36`-matcher neural MWPM prediction.
- **Log-Odds Fusion (`alpha_mwpm = 0.40`):** calibrates a `3`-seed `(LogReg + HistGBT + MLP)` probability `p_EBP` strictly on each fold's disjoint validation slice (`idx % 10 == 8` for Fold 0, `idx % 10 == 9` for Fold 1; zero `36`-matcher inputs) and predicts `logit(p_EBP) + 0.40 * (2 * y_MWPM - 1) > 0`.

**Hyperparameter Selection Disclosure & Clean Holdout Parity:** Per-fold DEMs and EBP messages use zero logical labels, while global scalars (`beta_X = 0.72`, `beta_Z = 0.76`, `w_tlm = 0.65`, `c_tanh = 0.35`, `w_rl = 0.5`, `tau = 2.5/3.5`) were selected on the `10%` Even-fold validation slice (`idx % 10 == 8`). Strictly untouched **`Fold 0 Odd (650k)`** and **`1.17M` non-validation shots** confirm the gains hold outside the selection slice:
- `EBP Single-Pass (Temp. + Timelike)`: `1.6841e-3` full (`-2,174` errs vs. `Libra`) | `1.6845e-3` Fold 0 Odd | `1.6821e-3` `1.17M` non-val.
- `EBP 5-Config tanh-Margin Average`: `1.6675e-3` full (`-3,575` errs vs. `Libra`) | `1.6686e-3` Fold 0 Odd | `1.6670e-3` `1.17M` non-val.
- `Pure EBP Calibrated (No MWPM)`: `1.6598e-3` full (`-4,283` errs vs. `Libra`) | `1.6577e-3` Fold 0 Odd | `1.6596e-3` `1.17M` non-val.
- `Log-Odds Fusion (5-Config EBP + MWPM)`: `1.6012e-3` full (`-5,885` vs. `36`-matcher MWPM, `-10,085` vs. `Libra`) | `1.5986e-3` Fold 0 Odd | `1.5998e-3` `1.17M` non-val.
- `Log-Odds Fusion (3-Config EBP + MWPM)`: `1.6017e-3` full (`-5,728` vs. `36`-matcher MWPM, `-9,928` vs. `Libra`) | `1.6011e-3` Fold 0 Odd | `1.6002e-3` `1.17M` non-val.
- `Threshold Fallback (3-Config EBP -> MWPM)`: `1.5988e-3` full (`-6,209` vs. `36`-matcher MWPM, `-10,409` vs. `Libra`) | `1.5983e-3` Fold 0 Odd | `1.5973e-3` `1.17M` non-val.
- `Threshold Fallback (5-Config EBP -> MWPM)`: `1.6008e-3` full (`-10,376` vs. `Libra`) | `1.6012e-3` Fold 0 Odd | `1.5995e-3` `1.17M` non-val.

**Saturation & Dynamic-`|2>` Disclosure:** `5`-config log-odds fusion (`1.6012e-3`) sits within `-0.0006e-3` (`CI [-0.0030, +0.0021]e-3`, `p = 0.33`) of `3`-config (`1.6017e-3`), and `5`-config fallback (`1.6008e-3`) sits `+0.0019e-3` above `3`-config fallback (`1.5988e-3`), documenting saturation near `1.600e-3`. Standalone per-shot dynamic `|2>` reweighting inside BP (`w_dw = 0.85`) landed `+497` errors above static `10k`-block EBP (`1.6990e-3` vs. `1.6956e-3`), helping only via `3`-config ensemble diversity (`-1,326` errors).

---

## 3. Why `1.5988..1.6012e-3` Still Leaves `+0.169..0.171e-3` to `AlphaQubit 1/2`

Our best `EBP + MWPM` fusion (`1.5988..1.6012e-3`) closes `39.2%` (log-odds fusion) to `40.0%` (threshold fallback) of the gap from `Libra` (`1.7113e-3`) to `AlphaQubit 1` (`1.43 +/- 0.03e-3`, Nature 2025; `37.8-38.6%` toward `AlphaQubit 2`'s `~1.42e-3`, `arXiv:2512.07737`), leaving **`+0.169..0.171e-3`** to `AlphaQubit 1` and **`+0.179..0.181e-3`** to `AlphaQubit 2`. *(WLS `+/- 0.0102e-3` bands are binomial shot-sampling `95% CIs` only; run-to-run hardware drift gives `chi2/ndof = 28.1` on `X` and `54.6` on `Z` for Libra, and `23-40` for `EBP + MWPM` fusion, whereas paired shot-level bootstrap deltas cancel inter-run drift.)*

Earlier error anatomy on `23,538` out-of-fold errors from the `36`-matcher neural MWPM post-processor across a `200,000`-shot Even diagnostic subset (`r = 10, 50, 90, 210`, X/Z) showed why non-neural graph fusion plateaus:

- **`85.19%` (`20,052 / 23,538`) were non-unanimous across the `36` matchers:** at least one matcher proposed the right logical class while others disagreed. Choosing accurately on rare deep-round ambiguities with only `1` logical label bit per experimental shot (`650k` training shots/fold) hits a sample-efficiency ceiling well before a Transformer pretrained on `~2 x 10^9` simulated TPU shots (`AlphaQubit 1`).
- **`14.81%` (`3,486 / 23,538`) were unanimous blind spots:** all `36` matchers voted for the wrong class (`28%` of errors at `r=10`, shrinking to `9.8%` at `r=210`), representing high-weight correlated or boundary faults outside the `36`-matcher candidate basin.

---

## 4. What Failed (and Why We Kept the Receipts)

Five plausible ideas failed controlled validation and were excluded from the promoted pipeline:

1. **Matching-Free (End-to-End) 3D Neural Decoder (`1.98M` params):**
   Removing the matching backbone allowed local next-round stabilizer prediction to converge smoothly (`BCE 0.73 -> 0.175`), proving the network learned local noise statistics. Yet global logical parity `logit_std` decayed exponentially with circuit depth (`0.755` at `r=10` -> `0.120` at `r=90` -> `0.017` at `r=170` -> `0.0006` at `r=250`, giving `eps_7 = 10.41e-3`).
2. **Auxiliary Binary Next-Round Stabilizer Head:**
   Adding binary stabilizer next-step prediction as an auxiliary loss on top of the matching-backed network degraded Fold `0` (`1.7042e-3` vs. `1.7033e-3`, `+66` errors) by pulling shared capacity away from the rare decision boundary.
3. **Multigrid Spacetime Coarsening (`X`-Basis):**
   Coarsening detector syndromes across dyadic time-space blocks blurred fine boundary hook signatures on `X`-basis runs (`1.7181e-3`).
4. **1st-Order Matching-Weight Perturbation Features (Caught by Blind `130k` Validation Gate):**
   Adding first-order sensitivity features around the `36` matching weights lowered `eps_7` on a `65k` tuning split (`1.6046e-3 -> 1.5991e-3`). On `130,000` held-out validation shots with a matched-capacity row-shuffled negative control, the gain reversed (`1.6942e-3` vs. `1.6900e-3` base and `1.6922e-3` shuffled control, delta `+0.0042e-3`, `95% CI [-0.0062, +0.0149]`), exposing tuning-split overfitting.
5. **Raw-Syndrome Recurrent-Spatial Transformer From Scratch (`aq2fe_pretrain.py`):**
   Using per-round cumulative observable supervision (`AlphaQubit 2` "fake endings"), we trained a `dim=192`, `4`-layer, `6`-head recurrent-spatial Transformer on `512k` synthetic `Stim` shots sampled from our Fold-Train Spitz DEM followed by `3` hardware fine-tuning epochs on a single NVIDIA T4 GPU (`Fold 0 X`, `r = 10..90`). Zero-shot transfer reached `23.42e-3` and hardware fine-tuning reached `21.97e-3` (`49.2%` error at `r=90`), empirically confirming that learning surface-code parity from raw syndromes without a graph backbone hits a steep pretraining compute wall (`>= 10^8` shots on H100/TPU).

---

<sub>MIT License · engineered and verified by <b>we*</b> (agentic systems powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
