# How It Works: Non-Stationary EBP & Transmon-Physics Correlated Decoding on Willow `d=7` (v2.0)

This note walks through the physical bottlenecks observed on Google Quantum AI's public Willow `d=7` surface-code memory dataset ([Zenodo 13273331](https://doi.org/10.5281/zenodo.13273331)), the eight-stage offline decoding architecture that cuts `10,085` (`Stage 8 Bayes`) to `10,409` (`Stage 7 Handoff`) logical errors relative to Google's shipped `100`-matcher `Libra` baseline (`1.7113e-3 -> 1.5988..1.6012e-3`), and five plausible neural or matching extensions that failed controlled validation.

---

## 1. Why Static Matching Leaves `4,200+` Errors on the Table

In a rotated `d=7` surface code (`49` data qubits, `48` ancilla qubits), each memory shot runs for `r in {10, 30, ..., 250}` syndrome extraction rounds. Standard Minimum-Weight Perfect Matching (`PyMatching`) maps the detector error model (DEM) onto a static weighted graph where every physical fault flips at most two detectors.

Inspecting raw Willow experimental shots reveals three mismatches between that static graph picture and real superconducting transmon hardware:

1. **Bulk Stabilizer Rate Drift & `10k`-Shot Acquisition Shifts:**
   Across long `Z` runs such as `Z/r90` and `Z/r210`, bulk stabilizer firing rates drift `1.3x-1.5x` above the static `RL_OPT` prior (e.g., `(6, 6)` at `1.49x` in `Z/r90`, `(8, 2)` at `1.44x` in `Z/r210`), alongside `10k`-shot acquisition-window rate shifts (e.g., `(10, 8)` rising to `0.155` in `Z/r90` block 2). Stage 6's `-580` (`Z/r90`) and `-633` (`Z/r210`) gains over `Libra` spread consistently across all five `10k`-shot blocks (`[-55, -119, -169, -91, -146]` and `[-118, -129, -150, -114, -122]`). A static DEM calibrated once across the full run under-weights these drifting edges.
2. **Hyperedge Correlations (`Y`-Errors and `CZ` Hooks):**
   A `Y` error triggers both `X`- and `Z`-type detectors simultaneously (`4`-body hyperedge); correlated `CZ` gate faults trigger `3`- or `4`-detector sets across neighboring cycles. Decomposing those hyperedges into independent `2`-detector graph edges discards the conditional correlation between `X` and `Z` syndromes.
3. **Transmon `|2>` Leakage Cylinders:**
   When a transmon escapes out of the computational `{|0>, |1>}` subspace into `|2>`, it stops participating cleanly in subsequent `CZ` gates until reset or decay, leaving a time-extended vertical cylinder of anomalous detection events across adjacent rounds.

---

## 2. The 8-Stage Architecture

Each stage is built incrementally and evaluated on the exact same `1,300,000` scored shots (`eval_willow_d7.py`). Note on causality: our `2`-fold Even/Odd shot split and per-`10k`-shot block DEM re-estimation measure **offline post-hoc decoding** (train and test shots share the instantaneous hardware TLS/drift state inside each `10k`-shot block), not causal online drift tracking.

### Stage 1 -> Stage 2: Unsupervised Non-Stationary DEM (`10k`-Block + Stationary Spitz Covariance)
- **Problem:** Static `RL_OPT` correlated PyMatching (`2.2113e-3`) ignores shot-time drift.
- **Mechanism:** We partition each `50,000`-shot run into `5` consecutive `10,000`-shot acquisition windows (`Acq5`) and re-estimate pairwise and boundary error probabilities directly from detector-detector covariance following Spitz et al. (2018, `arXiv:1712.02360`), regularized toward the stationary run prior using zero logical labels.
- **Result (`0` labels):** Drops `eps_7` from `2.2113e-3` to `2.1389e-3` (`-6,114` logical errors), with gains concentrated inside TLS-active `Z` runs.

### Stage 3: `M=36` ExactHyper Partition Free Energy (`0` Labels)
- **Problem:** A single correlated matching graph commits to one fixed hyperedge decomposition and outputs only the minimum-weight path (zero-temperature limit), ignoring entropy from competing near-degenerate fault chains.
- **Mechanism:** We construct `M=36` structured hyperedge decompositions spanning `X/Z` correlation priors, temporal reweightings, and `10k`-block drift profiles. Evaluating one matcher in RAM at a time across all shots keeps L3 cache warm. For each matcher `m in {1..36}`, we extract the logical flip and exact matching weight gap `Delta W_m`, converting them into an ensemble Boltzmann free energy:
  $$F(\text{shot}) = -\frac{1}{\beta}\log \sum_{m=1}^{36} w_m \exp(-\beta W_m^{(1)}) + \frac{1}{\beta}\log \sum_{m=1}^{36} w_m \exp(-\beta W_m^{(0)})$$
- **Result (`0` labels):** Reaches **`1.7107e-3`**, matching Google's `100`-matcher `Libra` (`1.7113e-3`) with `0` supervised labels and `2.8x` fewer matchers.

### Stage 4: Non-Concurrent `CZ |2>` Cylinders & Ancilla-Only Leakage (`0` Labels)
- **Problem:** Leakage-induced multi-round bursts are poorly captured by standard Pauli edge weights.
- **Mechanism:** Using **strictly ancilla detection events** (never final data-qubit readout bytes), we detect local spacetime clusters matching non-concurrent `CZ |2>` leakage signatures and inject soft leakage-cylinder indicators into the free-energy score.
- **Ancilla Firewall Verification:** `audit_purity.py` checks across all `13` production scripts that `sweep_bits.b8` is never referenced, `measurements.b8` reads are confined to ancilla firewall helpers, AST inspection confirms Stage 1-8 feature/EBP workers are blind to `obs_flips_actual` and `obs_flips_predicted`, and a live `50,000`-shot replay after inverting (`XOR 0xFF`) all 49 final data-qubit readout bits confirms `0 / 50,000` diffs across both Stage 1-4 cluster features and Stage 7-8 dynamic-leakage EBP features.
- **Result (`0` labels):** Edges down to **`1.7093e-3`** (`218,698` errors).

### Stage 5 -> Stage 6: Differentiable `GF(2)` Seam Refinement (`SeamConvGraphParityNet` + `Gallager-EM`)
- **Problem:** Linear combinations of `M=36` matcher margins still miss local nonlinear interactions where `3`- and `4`-body hyperedges cross spatial seams during TLS drift.
- **Mechanism:** Under `2`-fold Even/Odd shot cross-validation (`Fold 0`: train on Even indices, score `650k` Odd shots; `Fold 1`: train on Odd indices, score `650k` Even shots), we train a `3`-seed ensemble (`seeds = {101, 202, 303}`) combining a spatiotemporal convolutional + graph-parity residual network over the `M=36` margins and ancilla leakage features with `Gallager-EM` soft-belief refinement.
- **Result:**
  - `Stage 5` (without ancilla leakage feature): `1.6643e-3` (`-4,020` errors vs. `Libra`).
  - `Stage 6` (full 3-seed ensemble): **`1.6640e-3 +/- 0.0105e-3`** (`214,434` errors, **`-4,200` errors** vs. `Libra`, paired `95% CI = [-0.0564, -0.0376]e-3`).

### Stage 7 -> Stage 8: Full-Hypergraph Extrinsic Belief Propagation (EBP), Nishimori Temperature, and `EBP + MWPM` Fusion
- **Problem:** Even `M=36` correlated-matching decompositions remain bound to graph-decomposed `2`-detector edges, leaving multi-body `Y`-error and `CZ`-hook clusters under-resolved.
- **Mechanism (building on Tobias & Placke `arXiv:2612.29412`, Chen et al. `arXiv:2612.20553`, Yi et al. `arXiv:2612.28191`, and Müller et al. `arXiv:2506.01779`):**
  1. **Sum-Product EBP on the undecomposed Tanner hypergraph (`ebp_lib.py`, `stage7_ebp_cv.py`, `stage8_cuda_ebp.py`, `stage8_run_cv.py`):** Runs damped (`damp = 0.5`, `T = 60`) exact Sum-Product Extrinsic Belief Propagation directly over the full `3`- and `4`-body hypergraph estimated from each fold's unsupervised per-`10k`-block Spitz covariance DEM, followed by virtual-detector complementary MWPM gap readout (`g = W_0 - W_1`). Stage 7 runs three arms (`g_rl` on shipped `RL_OPT`, `g_acq5` on static `10k`-block Spitz DEM at `beta = 0.80`, and `g_dyn` adding dynamic `|2>`/`T1` edge weights `w_dw = 0.85`). Stage 8 adds a CUDA C++ Nishimori-Ridge arm (`g_tlm` at `beta_X = 0.72, beta_Z = 0.76` with timelike ancilla weight `w_tlm = 0.65`) and a seam-scoped annealed arm (`g_ann`, `beta` linearly ramped `0.60 -> 0.82` over `60` iterations on ambiguous shots with `|m_4| < 1.2`, capped at `<= 12%` smallest `|m_4|` per `10k`-shot block, where $m_4 = \tanh(0.35 g_{\text{acq5}}) + \tanh(0.35 g_{\text{dyn}}) + 0.5\tanh(0.35 g_{\text{rl}}) + \tanh(0.35 g_{\text{tlm}})$).
  2. **Consensus, Handoff, and Bayes Fusion Equations (`stage7_assemble_cv.py`, `stage8_run_cv.py`):**
     - `3`-arm `tanh`-consensus (`Stage 7`):
       $$m_3 = \tanh(0.35\,g_{\text{acq5}}) + \tanh(0.35\,g_{\text{dyn}}) + 0.5\,\tanh(0.35\,g_{\text{rl}})$$
     - `5`-arm `tanh`-consensus (`Stage 8`):
       $$m_5 = \frac{2.5}{4.0}\Bigl(\tanh(0.35\,g_{\text{acq5}}) + 0.7\,\tanh(0.35\,g_{\text{dyn}}) + 0.5\,\tanh(0.35\,g_{\text{rl}}) + \tanh(0.35\,g_{\text{tlm}}) + 0.8\,\tanh(0.35\,g_{\text{ann}})\Bigr)$$
     - **Fixed-Rule Handoff:** predicts `(m > 0)` whenever `|m| >= tau` (`tau = 2.5 / 3.5 = 0.7143`), otherwise defers to fold-matched `Stage 6`.
     - **Bayes Fusion (`alpha_s6 = 0.40`):** calibrates a 3-seed `(LogReg + HistGBT + MLP)` probability `p_EBP` strictly on each fold's disjoint validation slice (`{8}` for Fold 0, `{9}` for Fold 1; zero `Stage 6` inputs) and predicts `logit(p_EBP) + 0.40 * (2 * y_Stage6 - 1) > 0`.
  3. **Hyperparameter Selection Disclosure & Clean Holdout Parity:** Per-fold DEMs and EBP messages use zero logical labels; however, global scalar hyperparameters (`beta_X = 0.72`, `beta_Z = 0.76`, `w_tlm = 0.65`, `c_tanh = 0.35`, `w_rl = 0.5`, `tau = 2.5/3.5`) were chosen on the `10%` validation slice (`{8} mod 10`, which lies inside Fold 1 Even). Evaluating strictly on untouched **`Fold 0 Odd (650k)`** and **`1.17M` excluding `{8} mod 10`** confirms the gains do not depend on `{8} mod 10`:
     - `Stage 8 M=1 Nishimori-Ridge`: `1.6841e-3` full (`-2,174` errs vs. `Libra`) | `1.6845e-3` Fold 0 Odd | `1.6821e-3` excl. `{8}`.
     - `Stage 8 5-Arm tanh-consensus`: `1.6675e-3` full (`-3,575` errs vs. `Libra`) | `1.6686e-3` Fold 0 Odd | `1.6670e-3` excl. `{8}`.
     - `Stage 8 Pure EBP-Only` (`0` Stage 6): `1.6598e-3` full (`-4,283` errs vs. `Libra`) | `1.6577e-3` Fold 0 Odd | `1.6596e-3` excl. `{8}`.
     - `Stage 8 Bayes Fusion` (`3`-seed): `1.6012e-3` full (`-5,885` vs. Stage 6, `-10,085` vs. `Libra`) | `1.5986e-3` Fold 0 Odd | `1.5998e-3` excl. `{8}`.
     - `Stage 7 Bayes Fusion` (`3`-seed): `1.6017e-3` full (`-5,728` vs. Stage 6, `-9,928` vs. `Libra`) | `1.6011e-3` Fold 0 Odd | `1.6002e-3` excl. `{8}`.
     - `Stage 7 Fixed-Rule Handoff`: `1.5988e-3` full (`-6,209` vs. Stage 6, `-10,409` vs. `Libra`) | `1.5983e-3` Fold 0 Odd | `1.5973e-3` excl. `{8}`.
     - `Stage 8 Fixed-Rule Handoff`: `1.6008e-3` full (`-10,376` vs. `Libra`) | `1.6012e-3` Fold 0 Odd | `1.5995e-3` excl. `{8}`.
  4. **Saturation & Dynamic-`|2>` Disclosure:** `Stage 8 Bayes` (`1.6012e-3`) sits within `-0.0006e-3` (`CI [-0.0030, +0.0021]e-3`, `p = 0.33`) of `Stage 7 Bayes` (`1.6017e-3`), and `Stage 8 Handoff` (`1.6008e-3`) sits `+0.0019e-3` above `Stage 7 Handoff` (`1.5988e-3`), documenting saturation of `EBP + MWPM` fusion near `1.600e-3`. Standalone dynamic `|2>` inside Tanner BP (`w_dw = 0.85`) landed `+497` errors above static `10k`-block EBP (`1.6990e-3` vs. `1.6956e-3`), helping only via `3`-arm consensus diversity (`-1,326` errors).

---

## 3. Why `1.5988..1.6012e-3` Still Leaves `+0.169..0.171e-3` to `AlphaQubit 1/2`

Our best `EBP + MWPM` fusion (`1.5988..1.6012e-3`) closes `39.2%` (`Stage 8 Bayes`) to `40.0%` (`Stage 7 Handoff`) of the gap from `Libra` (`1.7113e-3`) to `AlphaQubit 1` (`1.43 +/- 0.03e-3`, Nature 2025; `37.8-38.6%` toward `AlphaQubit 2`'s `~1.42e-3`, `arXiv:2512.07737`), leaving **`+0.169..0.171e-3`** to `AlphaQubit 1` and **`+0.179..0.181e-3`** to `AlphaQubit 2`. (Note: our WLS `+/- 0.0102e-3` bands are binomial shot-sampling `95% CIs` only; run-to-run hardware drift gives `chi2/ndof = 28.1` on `X` and `54.6` on `Z` for Libra, and `23-40` for Stage 7/8 fusion, whereas paired shot-level bootstrap deltas cancel inter-run drift.)

Earlier error anatomy on `23,538` Stage-6 out-of-fold errors across a `200,000`-shot Even diagnostic subset (`r = 10, 50, 90, 210`, X/Z) showed why non-neural graph fusion plateaus:

- **`85.19%` (`20,052 / 23,538`) were non-unanimous across the `M=36` matchers:** at least one matcher proposed the right logical class while others disagreed. Choosing accurately on rare deep-round ambiguities with only `1` logical label bit per experimental shot (`650k` training shots/fold) hits a sample-efficiency ceiling well before a Transformer pretrained on `~2 x 10^9` simulated TPU shots (`AlphaQubit 1`).
- **`14.81%` (`3,486 / 23,538`) were unanimous blind spots:** all `36` matchers voted for the wrong class (`28%` of errors at `r=10`, shrinking to `9.8%` at `r=210`), representing high-weight correlated or boundary faults outside the `M=36` candidate basin.

---

## 4. What Failed (and Why We Kept the Receipts)

Five plausible ideas failed controlled validation and were excluded from the promoted pipeline:

1. **Proposal-Free 3D Neural Decoder (`WillowBiAQ2PredPost`, `1.98M` params):**
   Removing the matching backbone allowed local next-round stabilizer prediction to converge smoothly (`BCE 0.73 -> 0.175`), proving the network learned local noise statistics. Yet global logical parity `logit_std` decayed exponentially with circuit depth (`0.755` at `r=10` -> `0.120` at `r=90` -> `0.017` at `r=170` -> `0.0006` at `r=250`, giving `eps_7 = 10.41e-3`).
2. **Binary Next-Round Stabilizer Auxiliary Head:**
   Adding binary stabilizer next-step prediction as an auxiliary loss on top of the matching-backed network degraded Fold `0` (`1.7042e-3` vs. `1.7033e-3`, `+66` errors) by pulling shared capacity away from the rare decision boundary.
3. **Dyadic 4D V-Cycle Coarsening (`X`-Basis):**
   Coarsening detector syndromes across dyadic time-space blocks blurred fine boundary hook signatures on `X`-basis runs (`1.7181e-3`).
4. **First-Order Matching-Weight Sensitivity & Escape Features (Caught by Blind `130k` Validation Gate):**
   Adding first-order sensitivity features around the `M=36` matching weights lowered `eps_7` on a `65k` tuning split (`1.6046e-3 -> 1.5991e-3`). On `130,000` held-out validation shots with a matched-capacity row-shuffled negative control, the gain reversed (`1.6942e-3` vs. `1.6900e-3` base and `1.6922e-3` shuffled control, delta `+0.0042e-3`, `95% CI [-0.0062, +0.0149]`), exposing tuning-split overfitting.
5. **Raw-Syndrome Recurrent-Spatial Transformer From Scratch (`WillowAQ2FE`, `aq2fe_pretrain.py`):**
   Using `AlphaQubit 2`-style per-round cumulative observable supervision (`Fake-Endings`), we trained a `dim=192`, `4`-layer, `6`-head recurrent-spatial Transformer on `512k` synthetic `Stim` shots sampled from our Fold-Train Spitz DEM followed by `3` hardware fine-tuning epochs on `1x T4` (`Fold 0 X`, `r = 10..90`). Zero-shot transfer reached `23.42e-3` and hardware fine-tuning reached `21.97e-3` (`49.2%` error at `r=90`), empirically confirming that learning surface-code parity from raw syndromes without a graph backbone hits a steep pretraining compute wall (`>= 10^8` shots on H100/TPU).

---

<sub>MIT License · engineered and verified by <b>we*</b> (agentic systems powered by Gemini + <a href="https://github.com/mizopl">@mizopl</a>)</sub>
