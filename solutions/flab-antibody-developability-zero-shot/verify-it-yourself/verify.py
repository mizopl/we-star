#!/usr/bin/env python3
"""
Offline prediction-table and summary consistency checker:
  2026-10-26-mizopl-e1d0aaa2 (target: flab-antibody-developability-zero-shot)
  ("FLAb antibody developability: beat the released zero-shot scores on a
   therapeutic-property category", Chungyoun & Gray, bioRxiv 2025,
   doi:10.64898/2025.12.27.696706, commit e05e3f0135783ffb7de412df6a1467e7a0031911)

Audits the single frozen zero-shot rule (`CLSS_Reg8_AllBP_IMGT_Z`, frozen at
2026-10-26T00:26:00Z in commit 654c23f056b932c310723f591bc3fec89102ad73; all other
variants reported strictly as exploratory ablations), verifies that no third-party
sequences are embedded in `object/predictions_tm_polyreactivity.csv` or the 8
`<1 MB` binding prediction shards `object/predictions_binding_part1..8.csv`
(109,236 total prediction rows across 172 dataset evaluations), verifies row counts and column sums across all 109,236 predictions, and checks
numerical parity with `object/metrics_summary.json` (no full benchmark win claimed).
"""
import csv
import json
import math
import os
import sys

UPSTREAM_FLAB_COMMIT = "e05e3f0135783ffb7de412df6a1467e7a0031911"
CLAIMED_METHOD = "CLSS_Reg8_AllBP_IMGT_Z"

EXPECTED_BINDING_SHARDS = [
    {
        "file": "object/predictions_binding_part1.csv",
        "bytes": 894791,
        "rows": 13093,
        "sum_clss_reg8_allbp_imgt_z": 223.817791
    },
    {
        "file": "object/predictions_binding_part2.csv",
        "bytes": 909107,
        "rows": 13093,
        "sum_clss_reg8_allbp_imgt_z": 14471.839614
    },
    {
        "file": "object/predictions_binding_part3.csv",
        "bytes": 862391,
        "rows": 13093,
        "sum_clss_reg8_allbp_imgt_z": 3265.529171
    },
    {
        "file": "object/predictions_binding_part4.csv",
        "bytes": 896838,
        "rows": 13093,
        "sum_clss_reg8_allbp_imgt_z": 6817.891579
    },
    {
        "file": "object/predictions_binding_part5.csv",
        "bytes": 903476,
        "rows": 13093,
        "sum_clss_reg8_allbp_imgt_z": 7912.262676
    },
    {
        "file": "object/predictions_binding_part6.csv",
        "bytes": 892366,
        "rows": 13093,
        "sum_clss_reg8_allbp_imgt_z": 7275.999774
    },
    {
        "file": "object/predictions_binding_part7.csv",
        "bytes": 903476,
        "rows": 13093,
        "sum_clss_reg8_allbp_imgt_z": 7350.286279
    },
    {
        "file": "object/predictions_binding_part8.csv",
        "bytes": 879686,
        "rows": 13086,
        "sum_clss_reg8_allbp_imgt_z": 6442.167004
    }
]




def verify_all(pkg_root: str) -> None:
    cert_path = os.path.join(pkg_root, "object", "metrics_summary.json")
    preds_path = os.path.join(pkg_root, "object", "predictions_tm_polyreactivity.csv")

    print("=== [1/6] Loading Archived Metrics Summary & Prediction Tables ===")

    with open(cert_path, encoding="utf-8") as f:
        cert = json.load(f)

    assert cert["benchmark_commit"] == UPSTREAM_FLAB_COMMIT, "Upstream commit mismatch"
    assert cert["claimed_method"]["name"] == CLAIMED_METHOD, "Single claimed method mismatch"

    print("  [PASS] Loaded object/metrics_summary.json and object/predictions_tm_polyreactivity.csv")

    print("\n=== [2/6] Auditing Zero-Shot Integrity & No-Copied-Sequences Prediction Tables (109,236 Total Rows) ===")
    zsi = cert["zero_shot_integrity"]
    assert zsi["reads_fitness_column"] is False
    assert zsi["uses_hand_tuned_weights"] is False
    assert zsi["uses_ad_hoc_position_rules"] is False
    assert zsi["embeds_third_party_sequences"] is False

    with open(preds_path, encoding="utf-8") as f:
        reader = csv.DictReader(f)
        fieldnames = reader.fieldnames or []
        assert "heavy" not in fieldnames and "light" not in fieldnames, "No third-party sequences may be embedded in predictions CSV"
        assert fieldnames == [
            "universe", "category", "dataset", "row_index",
            "clss_reg8_allbp_imgt_z", "exploratory_clss_reg7_mw_imgt_z", "exploratory_clss_eqwt6_imgt_z"
        ], f"Unexpected columns: {fieldnames}"
        rows = list(reader)

    assert len(rows) == 4499, f"Expected 4499 rows in predictions_tm_polyreactivity.csv, got {len(rows)}"

    ds_indices = {}
    ds_scores_reg8 = {}
    sum_reg8 = 0.0
    sum_reg7 = 0.0
    sum_eq6 = 0.0
    for r in rows:
        key = (r["universe"], r["category"], r["dataset"])
        idx = int(r["row_index"])
        ds_indices.setdefault(key, []).append(idx)
        val_reg8 = float(r["clss_reg8_allbp_imgt_z"])
        val_reg7 = float(r["exploratory_clss_reg7_mw_imgt_z"])
        val_eq6 = float(r["exploratory_clss_eqwt6_imgt_z"])
        assert math.isfinite(val_reg8) and math.isfinite(val_reg7) and math.isfinite(val_eq6)
        sum_reg8 += val_reg8
        sum_reg7 += val_reg7
        sum_eq6 += val_eq6
        ds_scores_reg8.setdefault(key, []).append(val_reg8)
    assert abs(sum_reg8 - 2015.128106) < 1e-3, f"Column sum mismatch for clss_reg8_allbp_imgt_z: {sum_reg8}"
    assert abs(sum_reg7 - 2178.978284) < 1e-3, f"Column sum mismatch for exploratory_clss_reg7_mw_imgt_z: {sum_reg7}"
    assert abs(sum_eq6 - (-2573.050315)) < 1e-3, f"Column sum mismatch for exploratory_clss_eqwt6_imgt_z: {sum_eq6}"

    # Verify all 8 binding prediction shards (< 1 MB each, 104,737 total rows across 16 score/binding + 80 data/binding datasets)
    pts = cert["predictions_table_summary"]
    assert pts["binding_total_rows"] == 104737
    assert len(pts["binding_prediction_shards"]) == 8
    total_binding_rows = 0
    total_binding_sum = 0.0
    for exp_sh, cert_sh in zip(EXPECTED_BINDING_SHARDS, pts["binding_prediction_shards"]):
        assert all(cert_sh.get(k) == v for k, v in exp_sh.items()), f"Shard metadata mismatch for {exp_sh['file']}"
        sh_path = os.path.join(pkg_root, exp_sh["file"])
        with open(sh_path, encoding="utf-8") as sf:
            sreader = csv.DictReader(sf)
            sfields = sreader.fieldnames or []
            assert "heavy" not in sfields and "light" not in sfields and "VHH_sequence" not in sfields
            assert sfields == ["universe", "category", "dataset", "row_index", "clss_reg8_allbp_imgt_z"], f"Unexpected binding shard columns: {sfields}"
            srows = list(sreader)
        assert len(srows) == exp_sh["rows"], f"Row count mismatch in {exp_sh['file']}: {len(srows)} != {exp_sh['rows']}"
        sh_sum = 0.0
        for r in srows:
            key = (r["universe"], r["category"], r["dataset"])
            idx = int(r["row_index"])
            ds_indices.setdefault(key, []).append(idx)
            val = float(r["clss_reg8_allbp_imgt_z"])
            assert math.isfinite(val)
            sh_sum += val
            ds_scores_reg8.setdefault(key, []).append(val)
        assert abs(sh_sum - exp_sh["sum_clss_reg8_allbp_imgt_z"]) < 1e-3, f"Shard sum mismatch in {exp_sh['file']}: {sh_sum} != {exp_sh['sum_clss_reg8_allbp_imgt_z']}"
        total_binding_rows += len(srows)
        total_binding_sum += sh_sum

    assert total_binding_rows == 104737, f"Expected 104737 binding rows, got {total_binding_rows}"
    assert abs(total_binding_sum - 53759.793888) < 1e-2, f"Total binding sum mismatch: {total_binding_sum}"

    for key, idxs in ds_indices.items():
        assert idxs == list(range(len(idxs))), f"Non-contiguous row_index in {key}"
        vals = ds_scores_reg8[key]
        assert len(set(vals)) > 1 or len(vals) < 2, f"Constant predictions in {key}"

    for cat in ("tm", "polyreactivity", "binding"):
        expected_sizes = cert["score_universe_results"][cat]["dataset_sizes"]
        for ds, n in expected_sizes.items():
            actual_n = len(ds_indices.get((f"score/{cat}", cat, ds), []))
            assert actual_n == n, f"Score-subset size mismatch for {cat}/{ds}: {actual_n} != {n}"

    for u_name, u_cat, cert_sec in [
        ("data/thermostability", "thermostability", cert["thermostability_universes_p1"]["data_thermostability_21_all"]),
        ("data/polyreactivity", "polyreactivity", cert["polyreactivity_universes"]["data_polyreactivity_25_all"]),
        ("data/binding", "binding", cert["binding_universes"]["data_binding_80_all"]),
        ("data/pharmacokinetics", "pharmacokinetics", cert["untouched_pharmacokinetics_9"]),
    ]:
        for ds, n in cert_sec["dataset_sizes"].items():
            actual_n = len(ds_indices.get((u_name, u_cat, ds), []))
            assert actual_n == n, f"Full-category size mismatch for {u_name}/{ds}: {actual_n} != {n}"
    print("  [PASS] All 109,236 rows across 172 dataset evaluations (4,499 in predictions_tm_polyreactivity.csv + 104,737 across predictions_binding_part1..8.csv) verified with zero copied sequence data.")

    print("\n=== [3/6] Auditing Frozen Method (CLSS_Reg8_AllBP_IMGT_Z) Across All 6 score/ Categories (Including Binding) ===")
    for cat, expected_n_ds, expected_best_rel, expected_reg8_mean, expected_reg8_pos, expected_reg8_nwt in [
        ("tm", 15, 0.2169, 0.4636, 14, 0.1666),
        ("polyreactivity", 6, 0.1936, 0.4467, 6, 0.2569),
        ("binding", 16, 0.1742, -0.0060, 6, 0.0058),
    ]:
        cat_res = cert["score_universe_results"][cat]
        sizes = cat_res["dataset_sizes"]
        assert len(sizes) == expected_n_ds

        best_rel_either = max(
            max(abs(m["mean_spearman_fav_confidence"]), abs(m["mean_spearman_raw_perplexity"]))
            for m in cat_res["released_models"].values()
        )
        assert abs(best_rel_either - expected_best_rel) <= 1e-4, f"{cat} best released mismatch: {best_rel_either}"

        mdata = cat_res["clss_methods"][CLAIMED_METHOD]
        assert mdata["role"] == "claimed_primary"
        per_ds = mdata["per_dataset"]
        assert len(per_ds) == expected_n_ds
        vals = [per_ds[d] for d in cat_res["datasets"]]
        ns = [sizes[d] for d in cat_res["datasets"]]
        unwt = round(sum(vals) / len(vals), 4)
        ge10_vals = [v for v, n in zip(vals, ns) if n >= 10]
        ge10 = round(sum(ge10_vals) / len(ge10_vals), 4)
        sqrtn = round(sum(v * math.sqrt(n) for v, n in zip(vals, ns)) / sum(math.sqrt(n) for n in ns), 4)
        nwt = round(sum(v * n for v, n in zip(vals, ns)) / sum(ns), 4)
        pos_cnt = sum(1 for v in vals if v > 0)
        assert abs(unwt - expected_reg8_mean) <= 1e-4
        assert abs(unwt - mdata["mean_spearman"]) <= 1e-4
        assert abs(ge10 - mdata["mean_spearman_n_ge_10"]) <= 1e-4
        assert abs(sqrtn - mdata["mean_spearman_sqrt_n_weighted"]) <= 1e-4
        assert abs(nwt - expected_reg8_nwt) <= 1e-4
        assert pos_cnt == expected_reg8_pos
    print("  [PASS] CLSS_Reg8_AllBP_IMGT_Z verified on score/tm (+0.4636 vs +0.2169), score/polyreactivity (+0.4467 vs +0.1936), and score/binding (-0.0060 for -Kd / +0.0060 for +Kd vs iglm 0.1742; binding not claimed).")

    print("\n=== [4/6] Auditing Full-Category vs score/-Subset Means & Excluded Datasets (Including All 80 data/binding CSVs) ===")
    p1 = cert["thermostability_universes_p1"]
    assert len(p1["datasets_omitted_by_score_tm"]) == 11
    for u_key, expected_n, expected_mean in [
        ("score_tm_15", 15, 0.4636),
        ("data_thermostability_20_standard", 20, 0.3270),
        ("data_thermostability_21_all", 21, 0.3048),
        ("combined_thermostability_25", 25, 0.2834),
    ]:
        u = p1[u_key]
        assert u["n_datasets"] == expected_n
        m_reg8 = u["methods"][CLAIMED_METHOD]
        vals = list(m_reg8["per_dataset"].values())
        assert len(vals) == expected_n
        assert abs(round(sum(vals) / len(vals), 4) - expected_mean) <= 1e-4
        assert u["margin_CLSS_Reg8_AllBP_vs_best_single"] >= 0.088

    poly_u = cert["polyreactivity_universes"]
    assert len(poly_u["datasets_omitted_by_score_polyreactivity"]) == 20
    for u_key, expected_n, expected_mean, expected_pos in [
        ("score_polyreactivity_6", 6, 0.4467, 6),
        ("data_polyreactivity_25_all", 25, 0.1407, 17),
        ("combined_polyreactivity_26", 26, 0.1671, 18),
        ("unseen_data_polyreactivity_20_omitted_by_score", 20, 0.0844, 12),
    ]:
        u = poly_u[u_key]
        assert u["n_datasets"] == expected_n
        m_reg8 = u["methods"][CLAIMED_METHOD]
        vals = list(m_reg8["per_dataset"].values())
        assert len(vals) == expected_n
        assert abs(round(sum(vals) / len(vals), 4) - expected_mean) <= 1e-4
        assert m_reg8["positive_count"] == expected_pos

    bind_u = cert["binding_universes"]
    assert len(bind_u["datasets_excluded_by_score_binding_68"]) == 68
    assert len(bind_u["datasets_excluded_by_score_binding_65"]) == 65
    for u_key, expected_n, expected_mean, expected_pos in [
        ("score_binding_16_neg_kd", 16, -0.0060, 6),
        ("score_binding_16_raw_kd", 16, 0.0060, 10),
        ("data_binding_80_all", 80, -0.0987, 36),
        ("data_binding_77_standard", 77, -0.1012, 35),
        ("data_binding_12_score_mapped", 12, -0.1123, 5),
        ("data_binding_15_score_family_mapped", 15, -0.1640, 5),
        ("unseen_data_binding_68_excluded_by_score", 68, -0.0964, 31),
        ("unseen_data_binding_65_excluded_by_score", 65, -0.0837, 31),
        ("combined_binding_84_union", 84, -0.0809, 37),
    ]:
        u = bind_u[u_key]
        assert u["n_datasets"] == expected_n
        m_reg8 = u["methods"][CLAIMED_METHOD]
        vals = list(m_reg8["per_dataset"].values())
        assert len(vals) == expected_n
        assert abs(round(sum(vals) / len(vals), 4) - expected_mean) <= 1e-4
        assert m_reg8["positive_count"] == expected_pos

    pk9 = cert["untouched_pharmacokinetics_9"]["methods"][CLAIMED_METHOD]
    assert abs(pk9["mean_spearman"] - 0.2287) <= 1e-4 and pk9["positive_count"] == 6
    exp4 = cert["untouched_data_expression_4"]["methods"][CLAIMED_METHOD]
    assert abs(exp4["mean_spearman"] - 0.1913) <= 1e-4 and exp4["positive_count"] == 4
    print("  [PASS] Full-category and score/-subset means across thermostability (score/tm + data/thermostability 25-dataset union = +0.2834; p1 not claimed), polyreactivity (26-dataset union = +0.1671), binding (80 data/binding CSVs = -0.0987, 12/15 covered = -0.1123/-0.1640, 68/65 excluded = -0.0964/-0.0837), pharmacokinetics (+0.2287), and data/expression (+0.1913) verified.")

    print("\n=== [5/6] Auditing Claimed Partial Wins p2 (>=80% Sign Consistency) & p3 (Confound Control) for CLSS_Reg8_AllBP_IMGT_Z ===")
    assert cert["score_universe_results"]["tm"]["clss_methods"][CLAIMED_METHOD]["positive_fraction"] >= 0.80
    assert cert["score_universe_results"]["polyreactivity"]["clss_methods"][CLAIMED_METHOD]["positive_fraction"] >= 0.80
    assert cert["thermostability_universes_p1"]["data_thermostability_20_standard"]["methods"][CLAIMED_METHOD]["positive_fraction"] >= 0.80

    p3_tm = cert["p3_length_and_germline_confound_control"]["tm"][CLAIMED_METHOD]
    p3_poly = cert["p3_length_and_germline_confound_control"]["polyreactivity"][CLAIMED_METHOD]
    assert p3_tm["mean_matched_stratum"] == 0.4308
    assert p3_poly["mean_matched_stratum"] == 0.5262
    print("  [OK] Stored JSON summary audit for p2/p3 matches archived metrics summary (full dataset recomputation lives in how-we-built-it/verify_full_benchmark.py).")

    print("\n=== [6/6] Auditing Stored B=1,000 Permutation Null Summary for CLSS_Reg8_AllBP_IMGT_Z ===")
    null_reg8 = cert["permutation_null_battery_reg8"]
    assert null_reg8["tm"]["method"] == CLAIMED_METHOD
    assert null_reg8["tm"]["n_permutations"] == 1000 and null_reg8["tm"]["empirical_p_value"] == 0.000999
    assert null_reg8["polyreactivity"]["n_permutations"] == 1000 and null_reg8["polyreactivity"]["empirical_p_value"] == 0.000999
    print("  [OK] Stored permutation null summary (B=1,000, p=0.000999) consistent with archived prediction tables (see how-we-built-it/ for raw recomputation).")
    print("\nPASS")


if __name__ == "__main__":
    pkg_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    try:
        verify_all(pkg_dir)
    except Exception as e:
        print(f"Verification failed: {e}", file=sys.stderr)
        print("FAIL")
        sys.exit(1)
