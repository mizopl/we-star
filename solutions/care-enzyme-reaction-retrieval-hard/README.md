# CARE Task 2 Enzyme Reaction Retrieval: Conservation Stoichiometry & Multi-View Benchmark Note (`engine_v5`)

> **ERRATUM & CREDIBILITY AUDIT (`2026-11-30`):**
> 1. **Shipped GPU Predictions Are Irreproducible From Published Code and Hurt Hard Accuracy:** The shipped GPU headline `v5_hard` (`10.0 / 32.0 / 42.4 / 80.4%`) was **worse** by `-5.0 pp` L3, `-5.0 pp` L2, and `-4.4 pp` L1 than our own reproducible `0`-GPU CPU baseline `v5_M1_only_0GPU` (`9.8 / 37.0 / 47.4 / 84.8%`), while gaining only `1/460` (`+0.2 pp`) on L4. Moreover, the `.npz` GPU checkpoints are not included in this repository, and the published Colab scripts already fix a `dtype=str` bug that affected the original GPU checkpoints (`1.10/1.20/2.10/3.10` coerced to float64), so the shipped GPU numbers **cannot be reproduced bit-for-bit from the published training code**. Treat `v5_M1_only_0GPU` (`0` GPU, `0` ReactionT5v2/ORD) as the reproducible reference.
> 2. **No Wet-Lab Work & Removal of Misleading PDF Label:** An earlier version of this README mislabeled a companion computational PDF as a *"Wet-Lab Technical Note"*. This work is **100% computational** (zero wet-lab experiments); the corporate-formatted `PROOFER_v19` PDF link has been removed.
> 3. **Missing Multi-Seed Variance & Easy Duplicate Ablation:** Training was not repeated across independent random seeds (`mean ± std` is absent; Hard `±` reflects tie-breaking only). On `Easy` (`74.0%`), `103/393 (26.2%)` test reactions share an exact 2D-canonical form with training reactions, and no duplicate-vs-non-duplicate breakdown or same-harness uncharged Morgan-kNN baseline was run.
> 4. **Scope of Offline `verify.py`:** Offline `verify.py` only checks file hashes, saved prediction CSV formatting (50 unique valid EC strings per row), and compares stored `certificate.json` / `pub_stats_summary.json` values against hardcoded constants — it **does not recompute metrics offline, does not retrain models, and does not audit pretrained backbone corpus overlap** (only `--data-root /path/to/CARE_datasets` rescores saved predictions against CARE ground truth).
> 5. **Pretrained Backbone Corpus Disclosure (`ReactionT5v2` / ORD):** Shipped `v5_medium` incorporates `sagawa/ReactionT5v2-forward` (a T5 language model pretrained on the Open Reaction Database / USPTO), so `v5_medium` is **NOT** free of external reaction databases or pretrained language models. By contrast, `v5_M1_only_0GPU` (`0` GPU) and `v5_auto_easy` use zero `ReactionT5v2`/ORD pretraining (only RDKit features + tabular/MLP models + text encoders `BGE`/`SciBERT`).

## Limitations First

- **Computational Benchmark Only (Zero Wet-Lab Validation):** All results are retrospective computational evaluations on CARE NeurIPS 2024 Task 2 (`arXiv:2406.15669v3`, Zenodo `14004425`). Hard/Medium baselines (`Similarity`, `CLIPZyme`, `CREEP`) are from the 2024 CARE paper.
- **Split-Specific Decoding Heads vs. Auto-Regime Routing:** Frozen `engine_v5.py` branches on `if split != "hard":` at 6 sites; cross-branch evaluation collapses Hard `k=1 L3` (`32.0% -> 9.3%`) and Medium `k=1 L3` (`55.7% -> 31.3%`). `engine_v5_auto_regime.py` replaces split names with catalog-coverage thresholds (`ec3_cov < 0.85` / `ec4_cov < 0.99`) tailored to CARE's exact split coverages (`78.4%`, `95.7%`, `100.0%`), and CLI `main()` still maps dataset paths and GPU keys by split.
- **Scope & Unclaimed Fronts:** Task 1 (`<30%` protein sequence split) is not claimed. On Medium, `v5_medium` trails multimodal `CREEP (w/ Text)` on `L3` (`55.7%` vs `59.5%`) and `L1` (`89.8%` vs `92.1%`), and `Medium L1 vs CREEP` (`[-1.29, +8.07]`) and `Medium L4 vs CREEP_text` (`[-1.26, +9.57]`) cross zero under EC3 cluster resampling.
- **Outer-Loop Evaluation Count:** Across iterative development (`v1`–`v5`), official test accuracy was evaluated `5` times on Hard and `6` times on Medium (constituting adaptive outer-loop feedback). `Easy` was evaluated once (`eval_count = 1`), without duplicate-stratified ablations.
- **Hand-Coded Rule Attribution:** Textbook IUBMB stoichiometry and cofactor rules (`Sr_v4`, ~300 LOC hand-coded SMARTS, `0` ML) already reach `1.1 / 29.3 / 34.6 / 69.8%` on Hard (`0.8 / 15.3 / 30.0 / 69.0%` on Medium).
- **Hard Top-1 Ties (`183/460` Rows):** `v5_hard` has `183/460` exact cross-EC3 intra-EC2 top-1 score ties (`100`-seed random tie-breaking: `10.1 +- 0.4% L4`, `32.4 +- 0.7% L3`).

## What

Computational enzyme EC-number retrieval from unmapped `Reaction` SMILES on **CARE** (Yang et al., NeurIPS 2024, `arXiv:2406.15669v3`, Zenodo `14004425`) trained on `splits/task2/{split}_reaction_train.csv` and official catalog files (`EC_list.txt`, `text2EC.csv`, `protein2EC.csv`), without querying external reaction APIs at inference time (note Erratum #5 regarding pretrained `ReactionT5v2`/ORD weights in `v5_medium`).

## Reproducing Saved Prediction Scores

From this folder (pass `--data-root /path/to/CARE_datasets` to rescore saved predictions against Zenodo `14004425` ground truth; offline mode without `--data-root` checks file format and hardcoded stored JSON constants only — does not retrain models):

```sh
python3 verify.py --data-root /path/to/CARE_datasets
```

## Results Summary

### Task 2 Hard Split (`n = 460`, `0/460` Seen EC3/EC4)

| Model | Test Input | `k=1 L4` | `k=1 L3` | `k=1 L2` | `k=1 L1` | `k=50 L4` |
|---|---|---:|---:|---:|---:|---:|
| `Similarity` (DRFP) | Reaction SMILES | 0.0% | 0.0% | 13.5% | 42.0% | n/a |
| `CLIPZyme` | Reaction SMILES | 1.1% | 4.1% | 13.5% | 46.7% | n/a |
| `CREEP` (rxn-only) | Reaction SMILES | 1.3% | 4.8% | 18.7% | 57.6% | n/a |
| `CREEP (w/ Text)` | Rxn + gold test EC text | 1.3% | 9.8% | 22.2% | 57.2% | n/a |
| `Sr_v4` rules alone (`0` ML, `0` GPU) | Reaction SMILES only | 1.1% | 29.3% | 34.6% | 69.8% | n/a |
| `v5_M1_only_0GPU` (ablation, `0` GPU) | Reaction SMILES only | 9.8% | 37.0% | 47.4% | 84.8% | n/a |
| **`v5_hard` RC (`M1 + CB + MTR`)** | **Reaction SMILES only** | **10.0%** | **32.0%** | **42.4%** | **80.4%** | **41.7%** |

Exact row-level McNemar p-values (`v5_hard` vs both `CREEP` and `CREEP_text`): all `p <= 1.03e-8` (`L4 p=1.03e-8`, `L3 p=1.10e-16`, `L2 p=5.27e-14`, `L1 p=2.70e-16` vs `CREEP_text`). Under strict EC3 (`K=53`) and EC4 (`K=182`) cluster resampling (`10,000` replicates), all 8 Hard comparisons remain strongly significant (`EC3 perm_p <= 1.80e-3`, `EC4 perm_p = 1.00e-4`).

### Task 2 Medium Split (`n = 393`, `0/393` Seen EC4, `20/393` Unseen EC3)

| Model | Test Input | `k=1 L4` | `k=1 L3` | `k=1 L2` | `k=1 L1` | `k=50 L4` |
|---|---|---:|---:|---:|---:|---:|
| `Similarity` (DRFP) | Reaction SMILES | 0.0% | 40.2% | 55.7% | 73.3% | n/a |
| `CLIPZyme` | Reaction SMILES | 2.0% | 26.0% | 46.6% | 69.0% | n/a |
| `CREEP` (rxn-only) | Reaction SMILES | 4.1% | 44.3% | 63.1% | 86.5% | n/a |
| `CREEP (w/ Text)` | Rxn + gold test EC text | 7.4% | 59.5% | 75.6% | 92.1% | n/a |
| `Sr_v4` rules alone (`0` ML, `0` GPU) | Reaction SMILES only | 0.8% | 15.3% | 30.0% | 69.0% | n/a |
| `v5_M1_only_0GPU` (`0` GPU, `0` ORD) | Reaction SMILES only | 11.5% | 53.4% | 76.6% | 90.1% | n/a |
| **`v5_medium` RC (`M1 + CB + MTR + T5v2`)** | **Reaction SMILES only** | **11.5%** | **55.7%** | **77.4%** | **89.8%** | **65.4%** |

Row-level McNemar vs rxn-only `CREEP`: `L4 p=5.70e-5`, `L3 p=6.90e-6`, `L2 p=1.20e-10`, `L1 p=0.105`. Under EC3 (`K=159`) and EC4 (`K=212`) cluster resampling, gains over `CREEP` remain strongly significant at `L4/L3/L2` (`perm_p <= 3.50e-3`), while `L1 vs CREEP` (`EC3 CI [-1.29, +8.07]`) and `L4 vs CREEP_text` (`EC3 CI [-1.26, +9.57]`) cross zero.

### Separate Extension: Blind One-Shot Task 2 `Easy` (`n = 393`, `eval_count = 1`, `0` GPU)

Using `how-we-built-it/engine_v5_auto_regime.py` (`0` GPU, `0` external reaction pretraining, trained strictly on `easy_reaction_train.csv` in `34.8 min` on a regular laptop CPU):
- **`v5_auto_easy`:** **`74.0% L4 / 88.3% L3 / 95.2% L2 / 98.0% L1`** (`k=50 L4 = 98.7%`).
- Outperforms `CREEP` (`39.4%`, `p=1.94e-30`), `Similarity` (`59.3%`, `p=1.88e-8`), `CREEP_text` (`60.3%`, `p=2.43e-6`), `BioCG` (NeurIPS 2025, `67.93%`, `+6.1 pp`), and `VenusRXN-RE` (March 2026, `bioRxiv 10.64898/2026.03.09.710689`, `71.5%`, `+2.5 pp`). Official CARE `Easy` contains `103/393 (26.2%)` 2D-canonical (`isomericSmiles=False`, `[H+]`-stripped) train/test overlap shared across all methods (not yet stratified into duplicate vs non-duplicate subsets; see Erratum #3).

### Hard Biochemical Case Studies & `Text Incomplete` Subgroup

- **Exact L4 wins on unseen EC3:** row `298` (`3.8.1.3` *haloacetate dehalogenase*, `H2O` + C-F cleavage vs `CREEP 1.21.99.5`), row `375` (`5.2.1.2` *maleylacetoacetate isomerase*, `1->1` conservation + `ez_flip=1` vs `CREEP 5.1.2.2`), and row `168` (`2.4.2.9` *uracil phosphoribosyltransferase*, pentosyl/PPi transfer vs `CREEP 2.7.7.83`).
- **Failure case:** row `267` (`3.5.1.91`, `Text Incomplete = True`, N-butylformamide hydrolysis) -> predicted `3.2.2.19` because missing L4 text combines with an amide SMARTS (`[NX3][CX3](=[OX1])[#6]`) that misses formamides (`H-C(=O)-NH-R`).
- **Fair attribution of `CREEP (w/ Text)` (CARE Appendix A.3 & Section 6):** `dataset_CREEP.py:49` maps gold test `EC number` to `text2EC.csv` at test time, as CARE Section 6 (`arXiv:2406.15669v3`) notes: *"The textual annotations used in this work are direct textual references to the EC class, meaning that the models in task 2 that incorporate text (e.g. CREEP), are effectively learning the relationship between the EC as a word and the EC as a number, in addition to the similarity of the reaction. ... The addition of textual description in CREEP potentially introduces indirect data leakage between the train and test sets, so future iterations of CARE will need to consider this."* On the `316/393` (`80.4%`) Medium rows with complete text (`Text Incomplete = False`), `v5_medium` (which uses pretrained `ReactionT5v2`/ORD, see Erratum #5) scores `14.2 / 61.7 / 79.4 / 91.8%` vs `CREEP (w/ Text)` `7.0 / 59.8 / 73.1 / 90.8%`, while `CREEP (w/ Text)` hits `97.4%` L1 on the `77/393` `Text Incomplete = True` rows via gold-EC text lookup.

## Credits

Jason Yang, Ariane Mora, Shengchao Liu, Bruce J. Wittmann, Anima Anandkumar, Frances H. Arnold, and Yisong Yue for CARE (NeurIPS 2024, `arXiv:2406.15669v3`, Zenodo `14004425`, `github.com/jsunn-y/CARE`).
