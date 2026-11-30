# CARE Task 2 Enzyme Reaction Retrieval: Conservation Stoichiometry and Multi-View Note

## Scope and Limitations

- **Status:** [`elder-plinius/V3R1T4S#1271`](https://github.com/elder-plinius/V3R1T4S/pull/1271) is **closed/withdrawn**.
- **Computational benchmark only (zero wet-lab work):** Retrospective evaluation on CARE NeurIPS 2024 Task 2 (Yang et al., `arXiv:2406.15669v3`, Zenodo `14004425`). An earlier README mislabeled a computational PDF as a "Wet-Lab Technical Note"; that link was removed. Hard/Medium baselines (`Similarity`, `CLIPZyme`, `CREEP`) come from the 2024 CARE paper. Task 1 (`<30%` sequence split) is not evaluated.
- **Archived GPU runs are irreproducible and hurt Hard accuracy:** Archived `v5_hard` (`10.0 / 32.0 / 42.4 / 80.4%`) was worse by `-5.0 pp` L3, `-5.0 pp` L2, and `-4.4 pp` L1 than our `0`-GPU CPU ablation `v5_M1_only_0GPU` (`9.8 / 37.0 / 47.4 / 84.8%`), gaining only `1/460` (`+0.2 pp`) on L4. The `.npz` GPU checkpoints are absent from this repo and the published Colab scripts already fix a `dtype=str` bug (`1.10/1.20/2.10/3.10` coerced to float64), so `v5_hard` and `v5_medium` cannot be reproduced bit-for-bit from published training code. Note also that `v5_M1_only_0GPU` is reported from local CPU ablation runs only: no `v5_M1_only_0GPU` prediction CSV is bundled in `object/` or checked by `verify.py`.
- **Pretrained reaction corpus (`ReactionT5v2` / ORD) vs legacy verifier flag:** Archived `v5_medium` uses `sagawa/ReactionT5v2-forward` (pretrained on ORD/USPTO) and is **not** free of external reaction databases. The legacy `object/v5_medium_provenance.json` and `verify.py` still assert the original `strict_zero_external_db=True` field recorded before this erratum; treat that field as superseded for `v5_medium`. `v5_M1_only_0GPU` and `v5_auto_easy` use zero `ReactionT5v2`/ORD pretraining (RDKit features, tabular/MLP models, `BGE`/`SciBERT`).
- **Missing multi-seed variance and `Easy` duplicates:** Models were not repeated across random seeds (`mean +/- std` is absent; Hard `+/-` reflects tie-breaking across `183/460` cross-EC3 ties: `10.1 +/- 0.4%` L4, `32.4 +/- 0.7%` L3). On `Easy` (`74.0%`), `103/393 (26.2%)` test reactions share an exact 2D-canonical (`isomericSmiles=False`, `[H+]`-stripped) form with training rows, with no duplicate-stratified ablation or Morgan-kNN baseline.
- **Split branching, outer-loop count, and hand-coded rules:** `engine_v5.py` branches on `if split != "hard":` at 6 sites (cross-branching drops Hard L3 `32.0% -> 9.3%`, Medium L3 `55.7% -> 31.3%`); `engine_v5_auto_regime.py` maps CARE's split coverages (`78.4%`, `95.7%`, `100.0%`). Test accuracy was evaluated `5` times on Hard, `6` on Medium, and `1` on Easy. Hand-coded IUBMB stoichiometry rules (`Sr_v4`, `0` ML) alone reach `1.1 / 29.3 / 34.6 / 69.8%` on Hard.
- **Offline `verify.py` scope:** `verify.py` checks only the three archived CSV bundles in `object/` (`v5_hard_top50.csv.gz`, `v5_medium_top50.csv.gz`, `v5_auto_easy_top50.csv.gz`); it does **not** verify `v5_M1_only_0GPU` or `Sr_v4`. Without `--data-root`, it checks CSV formatting (`50` unique valid EC strings/row) and compares stored JSON summaries against hardcoded constants (including the superseded `strict_zero_external_db=True` flag on `v5_medium`); it does **not** recompute metrics offline, retrain models, or audit corpus overlap. Pass `--data-root /path/to/CARE_datasets` to rescore those three archived CSV bundles against Zenodo `14004425`.

## Results Summary

### Task 2 Hard Split (`n = 460`, `0/460` Seen EC3/EC4)

| Model | Input | `k=1 L4` | `k=1 L3` | `k=1 L2` | `k=1 L1` | `k=50 L4` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| `Similarity` / `CLIPZyme` | SMILES | `0.0%` / `1.1%` | `0.0%` / `4.1%` | `13.5%` / `13.5%` | `42.0%` / `46.7%` | n/a |
| `CREEP` / `CREEP (w/ Text)` | Rxn / +gold EC | `1.3%` / `1.3%` | `4.8%` / `9.8%` | `18.7%` / `22.2%` | `57.6%` / `57.2%` | n/a |
| `Sr_v4` rules (`0` ML, unbundled ablation) | SMILES | `1.1%` | `29.3%` | `34.6%` | `69.8%` | n/a |
| `v5_M1_only_0GPU` (`0` GPU, `0` ORD, unbundled ablation) | SMILES | `9.8%` | `37.0%` | `47.4%` | `84.8%` | n/a |
| `v5_hard` *(archived GPU CSV in `object/`, irreproducible)* | SMILES | `10.0%` | `32.0%` | `42.4%` | `80.4%` | `41.7%` |

### Task 2 Medium Split (`n = 393`, `0/393` Seen EC4, `20/393` Unseen EC3)

| Model | Input | `k=1 L4` | `k=1 L3` | `k=1 L2` | `k=1 L1` | `k=50 L4` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| `Similarity` / `CLIPZyme` | SMILES | `0.0%` / `2.0%` | `40.2%` / `26.0%` | `55.7%` / `46.6%` | `73.3%` / `69.0%` | n/a |
| `CREEP` / `CREEP (w/ Text)` | Rxn / +gold EC | `4.1%` / `7.4%` | `44.3%` / `59.5%` | `63.1%` / `75.6%` | `86.5%` / `92.1%` | n/a |
| `Sr_v4` rules (`0` ML, unbundled ablation) | SMILES | `0.8%` | `15.3%` | `30.0%` | `69.0%` | n/a |
| `v5_M1_only_0GPU` (`0` GPU, `0` ORD, unbundled ablation) | SMILES | `11.5%` | `53.4%` | `76.6%` | `90.1%` | n/a |
| `v5_medium` *(archived GPU + `ReactionT5v2`/ORD CSV in `object/`, irreproducible)* | SMILES | `11.5%` | `55.7%` | `77.4%` | `89.8%` | `65.4%` |

Under EC3 cluster resampling, Medium `L1 vs CREEP` (`[-1.29, +8.07]`) and `L4 vs CREEP_text` (`[-1.26, +9.57]`) cross zero, and `v5_medium` trails `CREEP (w/ Text)` on `L3` (`55.7%` vs `59.5%`) and `L1` (`89.8%` vs `92.1%`). On one-shot `Easy` (`n = 393`, `0` GPU, `34.8 min` CPU, `0` ORD), `v5_auto_easy` scores `74.0 / 88.3 / 95.2 / 98.0%` (`k=50 L4 = 98.7%`) vs `CREEP 39.4%`, `BioCG 67.93%`, and `VenusRXN-RE 71.5%`, subject to the `103/393` duplicate overlap above.

## Rescoring Saved Predictions

```sh
python3 verify.py --data-root /path/to/CARE_datasets
```

## Credits

Yang, Mora, Liu, Wittmann, Anandkumar, Arnold, and Yue for CARE (NeurIPS 2024, `arXiv:2406.15669v3`, Zenodo `14004425`, [jsunn-y/CARE](https://github.com/jsunn-y/CARE)).
