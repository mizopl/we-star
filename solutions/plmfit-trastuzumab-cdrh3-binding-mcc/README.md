# Trastuzumab CDR-H3 Variant Binding (`herH3`): Frozen `ESM2-8M` and Empirical-Bayes Loop Potential

## Status, Scope, and Limitations

- **Submission status:** [`elder-plinius/V3R1T4S#1019`](https://github.com/elder-plinius/V3R1T4S/pull/1019) is **closed/withdrawn**.
- **Outer-loop evaluation caveat (reason for withdrawal):** Across iterative development, `11` sequential model variants were evaluated on the single `herH3` held-out test split (`36,386` multi-mutant variants of one antibody, Trastuzumab CDR-H3, wild-type `WGGDGFYAMD`, positions `99..108`), trained from `174` single-mutant rows (`173` train + `1` validation in `LSSI-ETH/plmfit`'s `one_vs_rest` split). Although no fitting routine or decision threshold read held-out test labels or test sequences inside the final scripts, 11 outer-loop test evaluations on a single deep mutational scan constitute adaptive model selection. All 11 session test evaluations are logged in `object/` for inspection.
- **Single-antibody scope:** Predictions apply strictly to binary HER2 binding (`binary_score`) in the Mason et al. (2021) / PLMFit `herH3` library. Generalization to other antibodies, clinical pharmacokinetics, immunogenicity, thermostability, or wet-lab affinity is not claimed.

## Method Summary

Both released models combine a frozen `7.51M`-parameter protein language model (`facebook/esm2_t6_8M_UR50D`, total `7,513,338` parameters) evaluated on the `VH-CDRH3` context window `[78:122]` with an Empirical-Bayes 1-body site posterior and a closed-form 2-body pairwise loop-potential term (`C_pair`), choosing the binary decision threshold (`tau_CV`) via 10-fold stratified cross-validation on the `174` single-mutant training rows:

- **`Track A` (equal-weight variant):** Fixes uniform `1/5` weights across the 5 site estimators and equal `0.5 / 0.5` potential weights (`S(x) = 0.5 * (mu_l(x) + m_{-1}(x)) - C_pair(x)`), giving 3-seed test `MCC = 0.4084 +/- 0.0004` (`AUROC = 0.7856`, `AP = 0.6229`).
- **`Track B` (CV-stacked variant):** Fits estimator stacking weights (`w* = [0.20, 0.30, 0.20, 0.15, 0.15]`) and potential weights (`alpha* ~ [0.73, 0.27, 0.0]`) inside 10-fold stratified CV on the `174` training rows, giving 3-seed test `MCC = 0.4210 +/- 0.0017` (`AUROC = 0.7895`, `AP = 0.6242`).

## Benchmark Comparison (`herH3` `one_vs_rest`, Seeds `42, 43, 44`)

Upstream dataset and scoreboard fetched 2026-11-08 from [`LSSI-ETH/plmfit`](https://github.com/LSSI-ETH/plmfit) (`data/herH3/herH3_data_full.csv`). Per-seed metrics and all 11 historical exploratory runs are stored in `object/`.

| Model / Variant | Parameters | Test MCC (mean +/- SD) | 95% Bootstrap CI | Test AUROC | Test AP | 1-Body MCC | 2-Body Gain | Inductive / Oracle MCC |
| :--- | ---: | ---: | :--- | ---: | ---: | ---: | ---: | :--- |
| **`Track B` (CV-stacked `ESM2-8M` + EB)** | `7,513,338` | **`0.4210 +/- 0.0017`** | `[0.4121, 0.4302]` | `0.7895` | `0.6242` | `0.4104` | `+0.0106` | `0.4210 / 0.4228` (gap `0.0018`) |
| **`Track A` (equal-weight `ESM2-8M` + EB)** | `7,513,338` | **`0.4084 +/- 0.0004`** | `[0.3989, 0.4180]` | `0.7856` | `0.6229` | `0.4019` | `+0.0065` | `0.4084 / 0.4098` (gap `0.0014`) |
| Zero-PLM CPU Baseline (`BLOSUM62` PSSM) | `200` | `0.3006 +/- 0.0065` | n/a | `0.7368` | `0.5504` | `0.3006` | `0.0000` | `0.3006 / 0.3360` (gap `0.0354`) |
| `LSSI-ETH/plmfit` (`ProGen2-XL + LoRA-`) | `~6.4B` | `0.3898` | n/a | n/a | n/a | n/a | n/a | n/a |

Per-seed 2-body test `MCC` across seeds `42, 43, 44`: `Track B` = `0.4223, 0.4186, 0.4222` (`tau_CV = 1.3442 +/- 0.0371`); `Track A` = `0.4088, 0.4078, 0.4085` (`tau_CV = 1.2308 +/- 0.0429`).

## Reproduction

Verify saved 3-seed test predictions and recompute `MCC`, `AUROC`, `AP`, and 1-body vs 2-body ablations (`< 1 s`, Python 3 + NumPy):

```sh
sh verify-it-yourself/run_checks.sh
```

## Credits

- **Benchmark and dataset:** Thomas Bikias, Evangelos Stamkopoulos, and Sai T. Reddy (`LSSI-ETH/plmfit`, *Briefings in Bioinformatics* 26(4):bbaf381, 2025); Derek M. Mason, Simon Friedensohn, Cedric R. Weber et al. (*Nature Biomedical Engineering* 5:600-612, 2021).
- **Contributors:** `@mizopl` (`we*`).
