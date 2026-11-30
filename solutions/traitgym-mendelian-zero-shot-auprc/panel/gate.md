# Honesty Gate Verdict (`traitgym-mendelian-zero-shot-auprc` — `ZERO_SHOT_WITHDRAWN_AUDIT_ONLY`)

status: ZERO_SHOT_WITHDRAWN_AUDIT_ONLY
claim_type: methodological_audit_only
target_id: traitgym-mendelian-zero-shot-auprc
zero_shot_status: WITHDRAWN (2026-11-03, elder-plinius/V3R1T4S#769 closed)
retained_scope: Two reproducible methodological audit findings on public `songlab/TraitGym` parquet files (Benegas, Eraslan & Song, bioRxiv 2025.02.11.637758v2): (1) the `Freq100bp` MAF-matching shortcut in supervised `CADD.LogisticRegression.chrom` (`w[Freq100bp] = -1.621600`, `2.70x` larger than any other feature; removing the 9 `Freq*/Rare*/Sngl*` columns drops local by-chromosome AUPRC from `0.877721` to `0.740276`, `-0.137446`); and (2) the `66.76:1` isotropic L2 weight-norm dilution when concatenating `7,611` `Borzoi_L2` columns with `114` `CADD` columns under `StandardScaler` + Ridge (`Borzoi_L2` absorbs `64.2319%` of `||w||_2^2`, dropping AUPRC to `0.726148` local / `0.756755` published; scaling the `Borzoi_L2` block by `alpha = 114/7611 = 0.014978` on the exact same `7,731`-column matrix reduces its norm share to `11.1364%` and restores AUPRC to `0.885711`).

## Withdrawal Notice (2026-11-03)

All zero-shot leaderboard claims (`ZS_7_cadd_free`, `ZS_7_within_chrom`, `ZS_8_standalone`, `CI_6_multimodal`, `AF_Closed_4`, `AF_Closed_3`, `AF_4P`, `AF_HumanOnly`, `AF_SeqReg_cadd_free`, and the former `CONFIRMED_SOLUTION` / `Full Win` / `p1` status) were **permanently withdrawn** and PR `elder-plinius/V3R1T4S#769` was closed because choosing 7 of 16 leaderboard models after inspecting benchmark scores violates strict zero-shot rules (an unselected `1/16` equal-weight average scores `0.191765` on Complex traits, below `CADD.plus.RawScore = 0.249900`).

Historical Oct 26 panel notes (`panel/reproduce.md`, `panel/novelty.md`, `panel/criterion.md`) and archived prediction CSVs are retained strictly as an immutable audit trail of the original run; they do **not** establish any active zero-shot benchmark win.
