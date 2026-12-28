# Willow Surface-Code Decoding: Two-Tier Causal 14-Patch EBP (`v2.1` + `v2.2`) & Offline `d=7` Fusion

<sub><b>we*</b> = one independent researcher (<a href="https://github.com/mizopl">@mizopl</a>) + AI coding agents (powered by Gemini) + verification scripts · <a href="https://doi.org/10.5281/zenodo.25295273">DOI: 10.5281/zenodo.25295273 (prior archive)</a></sub>

Two separated benchmarks on Google Quantum AI's Willow dataset ([Zenodo 13273331](https://doi.org/10.5281/zenodo.13273331)):

1. **Track A (`v2.1` + `v2.2`, Causal 14-Patch Benchmark; 18.2M scored shots, `9x d=3, 4x d=5, 1x d=7`, 364 runs; zero scored-round labels):** Single-pass damped Sum-Product Extrinsic Belief Propagation (`EBP`) + streaming causal Spitz (2018) covariance DEM (1k-shot blocks, 5k-shot EMA, jump reset `>0.25`, past syndromes only; 0 scored-round labels, 0 raw readouts, 0 neural stacking):
   - **`v2.1` (Global `0.75/0.65` from held-out `d=7 r=13`; Matched-Control & Zero-Shot Anchor):** Only `v2.1` supports matched-DEM EBP-vs-BM (`T=60`, post hoc `d=7`, blind `d=3,5`: **356/364 runs, 130/130 `d=5,7`**, `dLambda_fit=+0.0415`, `-126,877` errs; primary `T=20` wins 356/364) and causal Spitz (**300/364**, `+0.0141`, `-48,109` errs). Vs. static `Libra 100x`, `v2.1 T=60` loses `d=3` (`0/9`, `+29,410` errs), ties `d=5` (`2/4`), lowers `d=7` (`-973` errs).
   - **`v2.2` (Per-Distance `r=13`: `d=3: 1.15/0.75`, `d=5: 0.85/0.85`, `d=7: 0.75/0.65` reused from `v2.1`):** Improves **all `9/9 d=3` + `4/4 d=5` patches** vs. `v2.1` (**`-24,086` errs**, `p_worse=0.0000`), erases **`81.9%`** of `v2.1`'s deficit vs. `Libra` (`+29,410 -> +5,324`, `+0.090%` rel. to Libra's 5.90M errs across 18.2M shots), lowers error below static `Libra` on **`4/4 d=5` (`-4,340` errs)** and **`1/1 d=7` (`-973` errs)**, with a less `d=3`-inflated `Lambda_fit` (`2.0863` MLE / `2.0641` exact `log-WLS`).
2. **Track B (`v2.0`, Offline Non-Causal `d=7` 2-Fold CV; 1.3M shots, `d7_at_q6_7`):** `EBP + 36-MWPM` fusion reaches **`1.5988..1.6012e-3`** (`-10,085..-10,409` errs vs. `Libra`, closing `39.2-40.0%` of `Libra -> AlphaQubit 1`).

## Limitations First

- **Retain `v2.1` for Matched EBP-vs-BM (Control Asymmetries):** Never cite `v2.2` vs. `v2.1` damped BM as matched (adds per-distance `r=13` tuning on EBP only). Even in `v2.1`, `(0.75, 0.65)` was tuned on EBP only (no separate BM grid), damped BM damps both check-to-variable (`c2v`) and variable-to-check (`v2c`) messages (vs. EBP check outputs only), and keeps `beliefmatching`'s `-log(sum p)` weights + convergence exit (vs. EBP signed LLRs + unconditional MWPM).
- **Scored-Round Purity vs. `r=13` Calibration (`6` vs. `2` Scalars):** Decoding/DEM updates across 18.2M scored shots (`r=10..250`) use **0 labels**; EBP scalars use labels on held-out unscored `r=13` runs (shipped RL-optimized static DEM `RL_OPT`: 360k `d=3`, 160k `d=5`, 100k `d=7`). `d=5`'s `(0.85, 0.85)` sits on the **lower-`beta`/upper-`damp` corner** of the `[0.85..1.10]x[0.50..0.85]` grid in a flat valley (`b0.90_d0.75=6,296` vs. `6,291`); `d=3` tested `beta=1.15` at `damp=0.75` only; `d=7 T=60` is post hoc on 130k shots. `d=3,5` are **out-of-round confirmations**, not zero-shot transfers; `beta*(d): 1.15->0.85->0.75` is an empirical 3-distance trend, not an asymptotic law.
- **`Lambda` Paradox, Estimators & Drift:** Always read `eps_d` with `Lambda_fit` (`st_ebp_T60` loses `Libra` at all 3 distances, `+77,519` errs, yet scores higher `Lambda_fit` from worse `d=3`; `v2.1` primary `T=20` does not beat `Libra`). `v2.2` still trails `Libra` on `7/9 d=3` (`+10,637` errs, `+5,324` total). On `d=5` vs. `Libra` (`-4,340` errs, `4/4` patches, `57W/1T/46L`, sign test `p=0.324`): `-0.0203e-3` (shot `[-0.0306,-0.0102]`, `p_worse=0.0000`) MLE vs. **`-0.0100e-3`** (5-blk `[-0.0197,-0.0006]`, `p_worse=0.0185`; shot `[-0.0203,+0.0005]` grazing `0`) exact `log-WLS` (0 sat). `Delta Lambda_57` spans `0` in MLE (`+0.0098`, 5-blk `[-0.0011,+0.0204]`, `p_lower=0.0430`) vs. `+0.0133` `log-WLS` (5-blk `[+0.0020,+0.0235]`, shot `[-0.0009,+0.0263]`). Beating static `Libra` at `d=5,7` (`d=7`: `14W/12L`, `p=0.845`) is jointly **EBP + causal Spitz drift tracking** (bursts `r=90,210`), not static EBP alone; closed-source `Libra+causal DEM` cannot be run. *(`p_worse`/`p_lower` = one-sided 2,000-resample bootstrap `P(eps_A>=eps_B)`/`P(Lambda_A<=Lambda_B)`; `5-blk` = `5x10k` blocks.)*
- **Throughput, Latency & Backends:** `13.98x` wall-time reduction (`110.0s` vs. `1,537.6s`, 4 runs, `0/200k` parity) compares `M=1` local M5 Max (8 workers) vs. `v2.1`'s 12-arm sweep (4 workers; `v2.1 d=3` used Colab CUDA; same-hardware `d=5` ratio `10.86x`), **not** an algorithmic speedup. Batched M5 Max (`11.57s/50k` `d=3`, `56.93s/50k` `d=5`) `!=` `<1 us/cycle` FPGA latency. CIs condition on 14 fixed patches (`25-61x` overdispersion; 5-blk `(5-1)/5` paired shrinkage). `v2.1`: MLX (181) + CUDA (183 `d=3`, `0/1.2M` parity, `0/200` vs. `ldpc` CPU); `v2.2`: M5 Max (`FastCudaEbpRunner` inherits `v2.1` CUDA parity, no `v2.2` CUDA receipt).
- **Track B (`v2.0`) Offline CV & `AlphaQubit`:** Interleaved Even/Odd CV shares 10k-block drift on `d7_at_q6_7` only (`1.5988..1.6012e-3`, `+0.169..0.181e-3` above `AlphaQubit 1/2`; holdouts & 5 falsifications in [`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md)).

**Standard vs. New:** Reuses Spitz (2018), `PyMatching`, `beliefmatching`, complementary gap ([arXiv:2312.04522](https://arxiv.org/abs/2312.04522)), Sum-Product EBP ([arXiv:2612.29412](https://arxiv.org/abs/2612.29412)). **Track A** adds streaming causal Spitz + 18.2M-shot two-tier (`v2.1` + `v2.2`) EBP evaluation; **Track B** adds offline `d=7` `EBP+36-MWPM` fusion + 5 falsifications. *(Legacy script filenames `stage7_*` / `stage8_*` in `Track B` correspond directly to the threshold-fallback and log-odds fusion decoders below.)*

## 1. Track A (`v2.1` + `v2.2`): Causal 14-Patch `Lambda` Benchmark (18.2M Shots)

Exact Binomial MLE (`eps_d` in `10^-3`; 5-blk 95% CI) & exact/skip-saturated (`E<0.5`) `log-WLS` (`L_wls`) from [`results/causal_lambda_14patch_exact_mle.json`](./results/causal_lambda_14patch_exact_mle.json) (`v2.1`) & [`results/causal_lambda_v22_per_distance_exact_mle.json`](./results/causal_lambda_v22_per_distance_exact_mle.json) (`v2.2`):

| Decoder (`JSON key`) | `eps_3` | `eps_5` | `eps_7` | `L_35` | `L_57` | `Lambda_fit` (5-blk CI) | `L_wls` | Errors | `sat` |
| :--- | ---: | ---: | ---: | ---: | ---: | :--- | ---: | ---: | ---: |
| Static Corr (`st_corr`) | 8.2776 | 4.2794 | 2.2285 | 1.9343 | 1.9203 | 1.9293 [1.9212,1.9376] | 1.9092 | 6,252,810 | 1 |
| Causal Corr (`ca_corr`) | 8.1299 | 4.1632 | 2.1586 | 1.9528 | 1.9287 | 1.9443 [1.9362,1.9528] | 1.9243 | 6,204,561 | 2 |
| Shipped Corr (`shipped_corr`) | 7.7831 | 4.0688 | 2.1105 | 1.9129 | 1.9278 | 1.9180 [1.9102,1.9262] | 1.8969 | 6,122,641 | 0 |
| Shipped Harmony (`shipped_harmony`) | 7.4756 | 3.8997 | 2.0749 | 1.9170 | 1.8795 | 1.9038 [1.8966,1.9116] | 1.8826 | 6,027,241 | 0 |
| Causal Default BM (`ca_bm20`) | 7.7769 | 3.9912 | 2.1390 | 1.9485 | 1.8659 | 1.9195 [1.9119,1.9278] | 1.9016 | 6,114,548 | 0 |
| Causal Damped BM T20 (`ca_bm_d65b75_T20`) | 7.8631 | 3.7886 | 1.8681 | 2.0755 | 2.0280 | 2.0593 [2.0511,2.0682] | 2.0398 | 6,063,092 | 2 |
| Causal Damped BM T60 (`ca_bm_d65b75_T60`) | 7.8385 | 3.7648 | 1.8637 | 2.0821 | 2.0200 | 2.0609 [2.0531,2.0697] | 2.0405 | 6,054,158 | 2 |
| Static EBP T60 (`st_ebp_T60`)* | 7.6183 | 3.6182 | 1.7616 | 2.1055 | 2.0540 | 2.0883 [2.0794,2.0975] | 2.0635 | 5,975,390 | 0 |
| **v2.1 Causal EBP T20 (`ca_ebp_T20`, prim.)** | **7.5006** | **3.5508** | **1.7184** | **2.1123** | **2.0663** | **2.0971 [2.0889,2.1057]** | **2.0756** | **5,936,175** | **0** |
| **v2.1 Causal EBP T60 (`ca_ebp_T60`, global)** | **7.4802** | **3.5301** | **1.7064** | **2.1190** | **2.0687** | **2.1024 [2.0939,2.1111]** | **2.0807** | **5,927,281** | **0** |
| **v2.2 Causal EBP T60 (`ca_ebp_v22_T60`, per-d)** | **7.3725** | **3.5090** | **1.7064** | **2.1010** | **2.0563** | **2.0863 [2.0779,2.0953]** | **2.0641** | **5,903,195** | **0** |
| **Shipped Libra 100x (`shipped_libra`)** | **7.3101** | **3.5293** | **1.7246** | **2.0712** | **2.0465** | **2.0631 [2.0549,2.0719]** | **2.0383** | **5,897,871** | **0** |

<sup>*`st_ebp_T60` shows the `Lambda` Paradox (+77,519 errs vs. Libra); all 15 `v2.1` arms are in `HISTORY_ABLATION.tsv`. Exact `log-WLS` `eps_3/5/7` (`x10^-3`, 0 sat pts): `7.2070/3.4842/1.6954` (`v2.2`), `7.3150/3.5042/1.6954` (`v2.1 T60`), `7.1162/3.4943/1.7113` (`shipped_libra`).</sup>

### Paired Attribution (2,000 Resamples, Exact Point Deltas, Shot 95% CI)

| Comparison (`A`/`B`, MLE unless noted) | `d_eps_3` | `d_eps_5` (CI) | `d_eps_7` (CI) | `dL_57` (CI) | `dLambda_fit` (CI) | Wins |
| :--- | ---: | :--- | :--- | :--- | :--- | ---: |
| **v2.1 Matched EBP/BM T60** | **-0.3583** | **-0.2347** | **-0.1573** [-0.1673,-0.1479] | **+0.0487** [+0.0366,+0.0619] | **+0.0415** [+0.0363,+0.0468] | **356/364** |
| **v2.1 Matched EBP/BM T20** | **-0.3625** | **-0.2378** | **-0.1497** [-0.1591,-0.1401] | **+0.0383** [+0.0264,+0.0500] | **+0.0378** [+0.0326,+0.0429] | **356/364** |
| **v2.1 Causal Spitz (`ca`/`st` EBP)** | **-0.1380** | **-0.0882** | **-0.0551** [-0.0613,-0.0481] | **+0.0147** [+0.0054,+0.0232] | **+0.0141** [+0.0099,+0.0181] | **300/364** |
| **v2.2 vs. v2.1 (`per-d`/`global`)** | **-0.1077** | **-0.0211** [-0.0267,-0.0151] | **0.0000** (reused) | **-0.0124** [-0.0157,-0.0088] | **-0.0160** [-0.0190,-0.0129] | **13/13 d3,5** |
| **v2.2 vs. Libra (MLE, prior-asym.)** | +0.0624 | **-0.0203** [-0.0306,-0.0102] | **-0.0181** [-0.0279,-0.0080] | +0.0098 [-0.0037,+0.0227] | +0.0232* [+0.0175,+0.0294] | **5/5 d5,7** |
| **v2.2 vs. Libra (exact `log-WLS`)** | +0.0907 | **-0.0100** [-0.0203,+0.0005]† | **-0.0160** [-0.0257,-0.0058] | +0.0133 [-0.0009,+0.0263]† | +0.0258* [+0.0196,+0.0316] | **5/5 d5,7** |
| v2.1 `ca_ebp_T60`/Libra (MLE) | +0.1701 | +0.0007 [-0.0096,+0.0109] | -0.0181 [-0.0279,-0.0081] | +0.0222 [+0.0090,+0.0353] | +0.0393* [+0.0333,+0.0454] | d7:14/26 |
| v2.1 `st_ebp_T60`/Libra (Paradox) | +0.3081 | +0.0889 | +0.0370 [+0.0276,+0.0461] | +0.0075 [-0.0047,+0.0206] | +0.0252* [+0.0196,+0.0308] | 23/364 |

<sup>*Includes `d=3` numerator gap. †5-blk `log-WLS` vs. Libra: `d_eps_5` `[-0.0197,-0.0006]` (`p_worse=0.0185`), `dL_57` `[+0.0020,+0.0235]` (`p_lower=0.0110`), `d_eps_7` `[-0.0232,-0.0081]` (shot `p_worse=0.0005`). Unmatched `v2.2`/BM stats are in JSON only.</sup>

## 2. Track B (`v2.0`): Offline `d=7` CV & `EBP + 36-MWPM` Fusion (1.3M Shots)

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="./assets/fig1_willow_ablation_ladder_dark.svg"><source media="(prefers-color-scheme: light)" srcset="./assets/fig1_willow_ablation_ladder_light.svg"><img alt="Willow d=7 offline ablation ladder" src="./assets/fig1_willow_ablation_ladder_light.svg" width="800"></picture><br><em><b>Fig. 1: Track B CV Ladder</b> (<a href="./assets/fig1_willow_ablation_ladder_dark.svg">Dark</a>/<a href="./assets/fig1_willow_ablation_ladder_light.svg">Light</a>) · <b>Fig. 2:</b> <a href="./assets/fig2_willow_per_round_and_error_anatomy_dark.svg">Per-Round</a> · <b>Fig. 3:</b> <a href="./assets/fig3_willow_negative_controls_and_falsifications_dark.svg">Falsifications</a>.</em></p>

| Track B Decoder (`d7_at_q6_7`, Offline `log-WLS`) | Labels | `eps_7` (`x10^-3`) | `X / Z` | Errors | Delta vs. Libra (95% CI) |
| :--- | :--- | ---: | ---: | ---: | :--- |
| Static Corr -> +10k-Block Spitz DEM | 0 | 2.2113 -> 2.1389 | 2.2949/1.9830 | 256,583 | +0.4276 (-6,114 vs. static) |
| **Shipped Libra 100x** (Google anchor) | **0** | **1.7113 +/- 0.0107** | **1.8592/1.5635** | **218,634** | **Anchor (0.0000)** |
| 36-Matcher Free-Energy + Ancilla `|2>` | 0 | 1.7093 +/- 0.0107 | 1.8538/1.5648 | 218,698 | -0.0021 [-0.0115,+0.0074] |
| EBP 5-Config tanh-Margin Average | Unsup.* | 1.6675 +/- 0.0105 | 1.8159/1.5191 | 215,059 | -0.0439 [-0.0534,-0.0341] |
| 36-Matcher Neural+EM Post-Processor | CV | 1.6640 +/- 0.0105 | 1.8217/1.5064 | 214,434 | -0.0473 [-0.0564,-0.0376] |
| Pure EBP Calibrated (No MWPM) | CV | 1.6598 +/- 0.0105 | 1.8128/1.5067 | 214,351 | -0.0516 [-0.0612,-0.0424] |
| **Log-Odds Fusion (5-Cfg EBP + MWPM)** | **CV** | **1.6012 +/- 0.0102** | **1.7571/1.4452** | **208,549** | **-0.1102 [-0.1193,-0.1007]** |
| **Threshold Fallback (3-Cfg EBP -> MWPM)** | **CV** | **1.5988 +/- 0.0102** | **1.7534/1.4443** | **208,225** | **-0.1125 [-0.1216,-0.1035]** |
| *Ref: AlphaQubit 1 / 2* | *TPU+FT* | *1.43+/-0.03 / ~1.42* | *N/A* | *N/A* | *-0.281 / ~-0.291 (0.169..0.181e-3 ahead)* |

<sup>*0 per-shot labels for DEM/EBP; global scalars on 10% Even val. Seeds {101,202,303}: `1.6021/1.6012/1.6014e-3`. Full 58-row log: [`HISTORY_ABLATION.tsv`](./HISTORY_ABLATION.tsv).</sup>

## 3. Verification, Reproduction & Five Falsifications

[`audit_purity.py`](./audit_purity.py) checks 23 scripts, 36 `.npz`, and `v2.1`+`v2.2` JSONs: AST syntax, 0 `sweep_bits.b8`, ancilla firewall (0 `measurements.b8` in `causal_lambda/`), 17 label-blind workers, `r=13`-only calibration guard, live `XOR 0xFF` & future-XOR guards, 5,460 `v2.1` + 364 `v2.2` run counts, `0/1.2M` & `0/200k` parity, and `3/3` `v2.2` receipts.

```bash
pip install -r requirements.txt  # + requirements-macos-mlx.txt on Apple Silicon
export WILLOW_DATA_ROOT=/path/to/zenodo_13273331
python3 audit_purity.py --d7-root "$WILLOW_DATA_ROOT/d7_at_q6_7"
python3 causal_lambda/run_causal_lambda.py --data-root "$WILLOW_DATA_ROOT" --config results/causal_lambda_config.json --backend auto
python3 causal_lambda/tune_r13_per_distance.py --data-root "$WILLOW_DATA_ROOT" --mode full --backend auto
python3 causal_lambda/run_causal_v22.py --data-root "$WILLOW_DATA_ROOT" --crash-test --backend auto
python3 causal_lambda/run_causal_v22.py --data-root "$WILLOW_DATA_ROOT" --parity-gate --backend auto
python3 causal_lambda/run_causal_v22.py --data-root "$WILLOW_DATA_ROOT" --r13-config causal_v22_out/r13_per_distance_frozen.json --backend auto
```

**Five Falsifications ([`HOW_IT_WORKS.md`](./HOW_IT_WORKS.md)):** (1) Raw Transformer (`21.97e-3`, T4); (2) Matching-free 3D neural (`10.41e-3`); (3) 1st-order sensitivity (`1.6942` vs. `1.6900` on 130k val); (4) Aux. stabilizer head (`+66` errs); (5) Multigrid coarsening (`1.7181e-3`, X).

<sup>MIT License · <a href="../../README.md"><code>mizopl/we-star</code></a> · <b>we*</b> (Gemini agents + <a href="https://github.com/mizopl">@mizopl</a>)</sup>
