#!/usr/bin/env python3
"""
Standalone Zero-Dependency Offline Audit Checker for:
  - traitgym-mendelian-zero-shot-auprc (ZERO_SHOT_WITHDRAWN_AUDIT_ONLY)

Requires ONLY the Python 3.8+ standard library.
NOTE (2026-11-03): All zero-shot leaderboard claims (Track A / Track B, V3R1T4S#769)
were permanently withdrawn due to post-hoc model subset selection.
This offline checker verifies:
  1. SHA-256 integrity of ../object/certificate.json and the archived prediction CSVs,
  2. That ../object/certificate.json records verdict == "ZERO_SHOT_WITHDRAWN_AUDIT_ONLY",
  3. Internal numerical consistency between archived CSVs and archived Track A/B replay entries
     (strictly audit-trail consistency — NO Full Win / p1 / zero-shot thresholds asserted),
  4. The retained Track C methodological audit findings (Freq100bp MAF shortcut drop
     and 66.76:1 CADD+Borzoi isotropic L2 weight-norm dilution + block-scaling fix).
For full end-to-end recomputation from public songlab/TraitGym parquets, run:
  python3 how-we-built-it/verify_full_benchmark.py
"""

import csv
import hashlib
import json
import math
import sys
from collections import defaultdict
from pathlib import Path

EXPECTED_CERT_SHA256 = "7e831f791afb5d30fc4d498286fa4cde1674af10fe5b3f7e1743c0be69b49516"
EXPECTED_MEND_CSV_SHA256 = "752f62afe4ddd02c1804f8ae3e57b72e8dc344814e57489f4afacfc261ddd5dc"
EXPECTED_COMP_CSV_SHA256 = "2b020659c4bd74ba7d90ad611043147fcd0e4a4df2bb460cc3797fbbc57da119"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def average_precision_exact(labels, scores) -> float:
    n = len(labels)
    total_pos = sum(labels)
    if n == 0 or total_pos == 0:
        return 0.0
    by_score = defaultdict(lambda: [0, 0])
    for y, s in zip(labels, scores):
        entry = by_score[s]
        if y == 1:
            entry[0] += 1
        entry[1] += 1
    tp = 0
    fp = 0
    prev_recall = 0.0
    ap = 0.0
    for s in sorted(by_score.keys(), reverse=True):
        pos_c, tot_c = by_score[s]
        tp += pos_c
        fp += (tot_c - pos_c)
        recall = tp / total_pos
        precision = tp / (tp + fp)
        ap += (recall - prev_recall) * precision
        prev_recall = recall
    return ap


def load_predictions_csv(path: Path, score_cols):
    rows_by_chrom = defaultdict(lambda: {"labels": [], "scores": {c: [] for c in score_cols}})
    n_total = 0
    n_pos = 0
    with open(path, "r", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            n_total += 1
            raw_lbl = str(row["label"]).strip().lower()
            y = 1 if raw_lbl in ("true", "1", "1.0") else 0
            n_pos += y
            chrom = str(row["chrom"])
            rows_by_chrom[chrom]["labels"].append(y)
            for c in score_cols:
                val = float(row[c])
                assert math.isfinite(val), f"Non-finite score in {path.name} col {c}"
                rows_by_chrom[chrom]["scores"][c].append(val)
    return n_total, n_pos, rows_by_chrom


def compute_weighted_auprc(rows_by_chrom, col: str):
    total_n = 0
    weighted_sum = 0.0
    per_chrom = {}
    for chrom, data in rows_by_chrom.items():
        n_c = len(data["labels"])
        ap_c = average_precision_exact(data["labels"], data["scores"][col])
        per_chrom[chrom] = (n_c, ap_c)
        total_n += n_c
        weighted_sum += n_c * ap_c
    return weighted_sum / total_n, per_chrom


def _verify() -> int:
    here = Path(__file__).resolve().parent
    pkg_root = here.parent
    cert_path = pkg_root / "object" / "certificate.json"
    mend_csv = pkg_root / "object" / "mendelian_zero_shot_predictions.csv"
    comp_csv = pkg_root / "object" / "complex_zero_shot_predictions.csv"

    for p in (cert_path, mend_csv, comp_csv):
        assert p.exists(), f"Missing required file: {p}"

    cert_sha = sha256_file(cert_path)
    mend_sha = sha256_file(mend_csv)
    comp_sha = sha256_file(comp_csv)

    assert cert_sha == EXPECTED_CERT_SHA256, f"certificate.json SHA-256 mismatch: {cert_sha}"
    assert mend_sha == EXPECTED_MEND_CSV_SHA256, f"mendelian CSV SHA-256 mismatch: {mend_sha}"
    assert comp_sha == EXPECTED_COMP_CSV_SHA256, f"complex CSV SHA-256 mismatch: {comp_sha}"

    with open(cert_path, "r", encoding="utf-8") as f:
        cert = json.load(f)

    assert cert["verdict"] == "ZERO_SHOT_WITHDRAWN_AUDIT_ONLY", (
        f"Unexpected verdict: {cert.get('verdict')}"
    )
    assert cert["zero_shot_status"] == "WITHDRAWN_2026_11_03_V3R1T4S_769"
    print(f"[INFO] Loaded object/certificate.json (SHA-256: {cert_sha[:16]}...)")
    print("[INFO] Zero-shot claims WITHDRAWN (V3R1T4S#769); checking CSV archive consistency + Track C audit metrics.")

    mend_score_cols = [
        "ZS_7_cadd_free",
        "ZS_7_within_chrom",
        "ZS_8_standalone",
        "CI_6_multimodal",
        "AF_Closed_4",
        "AF_Closed_3",
        "AF_4P",
        "AF_HumanOnly",
        "AF_SeqReg_cadd_free",
    ]
    comp_score_cols = [
        "ZS_7_cadd_free",
        "ZS_7_within_chrom",
        "ZS_8_standalone",
        "CI_6_multimodal",
        "AF_Closed_4",
        "AF_Closed_3",
        "AF_4P",
        "AF_HumanOnly",
    ]

    # Audit-trail consistency replay of archived CSVs against archived JSON entries (NO win thresholds asserted)
    m_n, m_pos, m_chroms = load_predictions_csv(mend_csv, mend_score_cols)
    assert m_n == 3380 and m_pos == 338 and len(m_chroms) == 19
    c_n, c_pos, c_chroms = load_predictions_csv(comp_csv, comp_score_cols)
    assert c_n == 11400 and c_pos == 1140 and len(c_chroms) == 22

    rb = cert["reproduced_baselines"]
    assert rb["mendelian_traits_matched_9"]["n_variants"] == 3380
    assert rb["mendelian_traits_matched_9"]["n_positives"] == 338
    assert rb["mendelian_traits_matched_9"]["n_chromosomes"] == 19
    assert abs(rb["mendelian_traits_matched_9"]["CADD.plus.RawScore"]["reproduced"] - 0.712185) < 1e-5
    assert rb["complex_traits_matched_9"]["n_variants"] == 11400
    assert rb["complex_traits_matched_9"]["n_positives"] == 1140
    assert rb["complex_traits_matched_9"]["n_chromosomes"] == 22
    assert abs(rb["complex_traits_matched_9"]["CADD.plus.RawScore"]["reproduced"] - 0.249900) < 1e-5

    for section_key, m_cols, c_cols in (
        ("track_a_full_win_zero_shot", mend_score_cols[:4], comp_score_cols[:4]),
        ("track_b_p1_alignment_free_zero_shot", mend_score_cols[4:], comp_score_cols[4:]),
    ):
        sec = cert[section_key]
        for col in m_cols:
            auprc, per_c = compute_weighted_auprc(m_chroms, col)
            entry = sec["mendelian_traits_matched_9"][col]
            assert abs(auprc - entry["auprc"]) < 1e-5, f"Archive mismatch Mend {col}"
            if "ci95" in entry:
                assert entry["ci95"][0] <= entry["auprc"] <= entry["ci95"][1], f"CI mismatch Mend {col}"
            if "delta_ci95" in entry:
                assert entry["delta_ci95"][0] <= entry["delta_auprc"] <= entry["delta_ci95"][1], f"dCI mismatch Mend {col}"
            if "delta_se" in entry:
                assert 0.0 <= entry["delta_se"] <= 0.5, f"delta_se out of range Mend {col}"
            if "chrom_total" in entry:
                assert entry["chrom_total"] == len(per_c), f"chrom_total mismatch Mend {col}"
                wins = sum(1 for v in entry["per_chrom"].values() if v["delta"] > 1e-12)
                ties = sum(1 for v in entry["per_chrom"].values() if abs(v["delta"]) <= 1e-12)
                assert entry["chrom_wins"] == wins and entry["chrom_ties"] == ties, f"win/tie mismatch Mend {col}"
            for chrom, c_entry in entry["per_chrom"].items():
                n_c, ap_c = per_c[chrom]
                assert n_c == c_entry["n"] and abs(ap_c - c_entry["auprc"]) < 1e-5
                if "ref_auprc" in c_entry and "delta" in c_entry:
                    assert abs((c_entry["auprc"] - c_entry["ref_auprc"]) - c_entry["delta"]) < 1e-4
        for col in c_cols:
            auprc, per_c = compute_weighted_auprc(c_chroms, col)
            entry = sec["complex_traits_matched_9"][col]
            assert abs(auprc - entry["auprc"]) < 1e-5, f"Archive mismatch Comp {col}"
            if "ci95" in entry:
                assert 0.0 <= entry["ci95"][0] <= entry["auprc"] <= entry["ci95"][1] <= 1.0, f"CI mismatch Comp {col}"
            if "delta_ci95" in entry:
                assert -1.0 <= entry["delta_ci95"][0] <= entry["delta_auprc"] <= entry["delta_ci95"][1] <= 1.0, f"dCI mismatch Comp {col}"
            if "ref_auprc" in entry and "delta_auprc" in entry:
                assert abs((entry["auprc"] - entry["ref_auprc"]) - entry["delta_auprc"]) < 1e-4, f"Delta mismatch Comp {col}"
            for chrom, c_entry in entry["per_chrom"].items():
                n_c, ap_c = per_c[chrom]
                assert n_c == c_entry["n"] and abs(ap_c - c_entry["auprc"]) < 1e-5
                if "ref_auprc" in c_entry and "delta" in c_entry:
                    assert abs((c_entry["auprc"] - c_entry["ref_auprc"]) - c_entry["delta"]) < 1e-4
        if "AF_SeqReg_cadd_free" in sec["complex_traits_matched_9"]:
            for chrom, c_entry in sec["complex_traits_matched_9"]["AF_SeqReg_cadd_free"]["per_chrom"].items():
                assert abs((c_entry["auprc"] - c_entry["ref_auprc"]) - c_entry["delta"]) < 1e-4

    # Verify per-consequence delta consistency & empirical permutation null p-values (< 0.01)
    for grp in cert.get("per_consequence_breakdowns", {}).values():
        for c_entry in grp.values():
            if "auprc" in c_entry and "ref_auprc" in c_entry and "delta" in c_entry:
                assert abs((c_entry["auprc"] - c_entry["ref_auprc"]) - c_entry["delta"]) < 1e-4
    for ds_null in cert.get("permutation_null_tests_1000", {}).values():
        for m_entry in ds_null.values():
            assert 0.0 < float(m_entry["empirical_p"]) < 0.01

    # Verify retained Track C methodological audit findings (full recomputation in how-we-built-it/verify_full_benchmark.py)
    tc = cert["track_c_p2_p3_supervised_by_chrom"]
    unscaled = tc["CADD_plus_Borzoi_7731cols_unscaled"]
    scaled = tc["CADD_plus_Borzoi_7731cols_block_scaled_114_over_7611"]
    assert unscaled["borzoi_w_l2_norm_share"] > 0.60, "Expected unscaled Borzoi L2 norm share > 0.60"
    assert scaled["borzoi_w_l2_norm_share"] < 0.15, "Expected block-scaled Borzoi L2 norm share < 0.15"
    assert scaled["auprc"] > 0.884000 > 0.874660, "Expected block-scaled CADD+Borzoi AUPRC > 0.884"
    assert scaled["ci95"][0] <= scaled["auprc"] <= scaled["ci95"][1], "Block-scaled CI must bracket AUPRC"
    assert scaled["delta_ci95"][0] <= scaled["delta_vs_CADD_LR"] <= scaled["delta_ci95"][1], "Block-scaled dCI must bracket delta"

    cadd_lr = tc["CADD_LogisticRegression_chrom_local"]["auprc"]
    cadd_nopop = tc["CADD_noPopFreq_LogisticRegression_chrom_105cols"]["auprc"]
    cadd_nopop_delta = tc["CADD_noPopFreq_LogisticRegression_chrom_105cols"]["delta_vs_CADD_LR"]
    assert (cadd_lr - cadd_nopop) > 0.13, "Expected >0.13 AUPRC drop when 9 Freq/Rare/Sngl cols removed"

    print(
        f"[OK] Archived CSV consistency & Track C audit summary verified: "
        f"CADD_LR={cadd_lr:.6f} -> CADD_noPopFreq_105cols={cadd_nopop:.6f} (delta {cadd_nopop_delta:.6f}); "
        f"Borzoi norm share {unscaled['borzoi_w_l2_norm_share']:.4f} -> {scaled['borzoi_w_l2_norm_share']:.4f}, "
        f"Block-Scaled (7,731 cols) AUPRC={scaled['auprc']:.6f}"
    )

    print("PASS")
    return 0


def main() -> int:
    try:
        return _verify()
    except Exception as exc:
        print(f"[ERROR] {exc}", file=sys.stderr)
        print("FAIL")
        return 1


if __name__ == "__main__":
    sys.exit(main())
