#!/usr/bin/env python3
"""Offline archival consistency check for CARE Task 2 retrieval outputs (PR #1271 withdrawn 2026-11-30).

Checks:
  1. object/pub_stats_summary.json structure and recorded ablation metrics.
  2. Provenance JSON manifests (hard, medium, easy) for structural integrity.
  3. Compact top-50 gzipped prediction CSVs (exact row counts 460/393/393, 50 unique
     syntactically valid EC numbers per row, zero intra-row duplicates).

Note: Archived GPU prediction bundles are preserved strictly as an erratum record (see README.md).
For full ground-truth rescoring on Zenodo 14004425, pass --data-root /path/to/CARE_datasets.
"""
from __future__ import annotations

import argparse
import csv
import gzip
import json
import pathlib
import re
import subprocess
import sys

EC_RE = re.compile(r"^[1-7]\.\d+\.\d+\.(?:n?\d+|-)$")
SPLITS = (
    ("hard", "object/v5_hard_top50.csv.gz", "object/v5_hard_provenance.json", 460),
    ("medium", "object/v5_medium_top50.csv.gz", "object/v5_medium_provenance.json", 393),
    ("easy", "object/v5_auto_easy_top50.csv.gz", "object/v5_auto_easy_provenance.json", 393),
)


def validate_top50_gz(path: pathlib.Path, expected_rows: int) -> None:
    with gzip.open(path, "rt", encoding="utf-8", newline="") as fh:
        rows = list(csv.reader(fh))
    if not rows or rows[0][:2] != ['row_idx', '0'] or len(rows[0]) != 51:
        raise ValueError(f"{path.name}: unexpected header")
    data = rows[1:]
    if len(data) != expected_rows:
        raise ValueError(f"{path.name}: expected {expected_rows} rows, got {len(data)}")
    for idx, row in enumerate(data):
        if len(row) != 51:
            raise ValueError(f"{path.name}: row {idx} malformed")
        ecs = row[1:]
        if len(set(ecs)) != 50:
            raise ValueError(f"{path.name}: duplicate EC in row {idx}")
        for j, ec in enumerate(ecs):
            if not EC_RE.match(ec):
                raise ValueError(f"{path.name}: invalid EC string {ec!r} at row {idx} col {j}")


EXPECTED_PROVENANCE = {
    "hard": {
        "model": "we_star_CARE_engine_v5_3seed_cb+mtr",
        "split": "hard",
        "train_files": ["splits/task2/hard_reaction_train.csv"],
        "gpu_models": ["cb", "mtr"],
    },
    "medium": {
        "model": "we_star_CARE_engine_v5_3seed_cb+mtr+t5",
        "split": "medium",
        "train_files": ["splits/task2/medium_reaction_train.csv"],
        "gpu_models": ["cb", "mtr", "t5"],
    },
    "easy": {
        "model": "we_star_CARE_engine_v5_auto_regime_full_catalog_seen_ec4_3seed_M1only",
        "auto_detected_regime": "full_catalog_seen_ec4",
        "train_ec3_coverage": 1.0,
        "train_ec4_coverage": 1.0,
        "train_files": ["splits/task2/easy_reaction_train.csv"],
        "gpu_models": [],
    },
}
EXPECTED_OPTIONAL_FILES = [
    "processed_data/text2EC.csv",
    "processed_data/protein2EC.csv",
    "processed_data/EC_list.txt",
]


def validate_pub_stats(pub: dict) -> None:
    expected_n = {"hard": 460, "medium": 393, "easy_blind_one_shot_extension": 393}
    for key, n_exp in expected_n.items():
        blk = pub.get(key)
        if not isinstance(blk, dict) or blk.get("n_test") != n_exp:
            raise ValueError(f"pub_stats_summary.json: {key}.n_test mismatch (expected {n_exp})")
        ref_model_pct = {}
        for cmp_k, cmp_v in blk.items():
            if not cmp_k.startswith("vs_") or not isinstance(cmp_v, dict):
                continue
            for lvl in ("L4", "L3", "L2", "L1"):
                m = cmp_v.get(lvl)
                if not isinstance(m, dict):
                    raise ValueError(f"{key}.{cmp_k}: missing {lvl}")
                mp, bp, dp = float(m["model_pct"]), float(m["base_pct"]), float(m["delta_pp"])
                if not (0.0 <= mp <= 100.0 and 0.0 <= bp <= 100.0):
                    raise ValueError(f"{key}.{cmp_k}.{lvl}: percentage out of [0,100]")
                if abs((mp - bp) - dp) > 0.025:
                    raise ValueError(f"{key}.{cmp_k}.{lvl}: model_pct - base_pct != delta_pp")
                mci = m.get("model_ci95", [])
                dci = m.get("delta_ci95", [])
                if len(mci) != 2 or not (0.0 <= mci[0] <= mp <= mci[1] <= 100.0):
                    raise ValueError(f"{key}.{cmp_k}.{lvl}: invalid model_ci95 {mci}")
                if len(dci) != 2 or not (dci[0] <= dp <= dci[1]):
                    raise ValueError(f"{key}.{cmp_k}.{lvl}: invalid delta_ci95 {dci}")
                if "n10" in m and "n01" in m:
                    paired_dp = 100.0 * (int(m["n10"]) - int(m["n01"])) / n_exp
                    if abs(paired_dp - dp) > 0.03:
                        raise ValueError(f"{key}.{cmp_k}.{lvl}: paired (n10-n01)/n_test != delta_pp")
                for pk in ("mcnemar_p", "cluster_sign_p", "cluster_perm_p"):
                    if pk in m and not (0.0 <= float(m[pk]) <= 1.0):
                        raise ValueError(f"{key}.{cmp_k}.{lvl}: invalid {pk}={m[pk]}")
                if lvl in ref_model_pct and abs(ref_model_pct[lvl] - mp) > 1e-6:
                    raise ValueError(f"{key}.{cmp_k}.{lvl}: model_pct inconsistent across comparisons")
                ref_model_pct[lvl] = mp
        if "subgroups" in blk:
            sg = blk["subgroups"]
            if sg["Text_Incomplete_True"]["n_rows"] + sg["Text_Incomplete_False"]["n_rows"] != n_exp:
                raise ValueError(f"{key}: Text_Incomplete subgroup row counts do not sum to {n_exp}")
        if "tie_break_100seed" in blk and blk["tie_break_100seed"].get("n_rows") != n_exp:
            raise ValueError(f"{key}: tie_break_100seed.n_rows != {n_exp}")

    hard_m = pub["hard"]["ablation"]["v5_full_M1_plus_GPU"]
    med_m = pub["medium"]["ablation"]["v5_full_M1_plus_GPU"]
    if (hard_m["L4"], hard_m["L3"], hard_m["L2"], hard_m["L1"]) != (10.0, 32.0, 42.4, 80.4):
        raise ValueError(f"hard metric mismatch in pub_stats_summary.json: {hard_m}")
    if (med_m["L4"], med_m["L3"], med_m["L2"], med_m["L1"]) != (11.5, 55.7, 77.4, 89.8):
        raise ValueError(f"medium metric mismatch in pub_stats_summary.json: {med_m}")


def validate_provenance(split: str, prov: dict) -> None:
    if not isinstance(prov, dict):
        raise ValueError(f"{split}: provenance must be a JSON object")
    for k, expected_v in EXPECTED_PROVENANCE[split].items():
        if prov.get(k) != expected_v:
            raise ValueError(f"{split}: provenance field '{k}' mismatch ({prov.get(k)!r} != {expected_v!r})")
    if prov.get("strict_zero_external_db") is not True:
        raise ValueError(f"{split}: strict_zero_external_db must be True")
    if prov.get("test_input_columns") != ["Reaction"]:
        raise ValueError(f"{split}: test_input_columns must be ['Reaction']")
    if prov.get("optional_files") != EXPECTED_OPTIONAL_FILES:
        raise ValueError(f"{split}: optional_files mismatch")
    if "mtime=0" not in str(prov.get("archive_format", "")):
        raise ValueError(f"{split}: archive_format missing deterministic gzip mtime=0 marker")
    if "no rhea" not in str(prov.get("notes", "")).lower():
        raise ValueError(f"{split}: notes missing zero-external-db declaration")


def main() -> int:
    ap = argparse.ArgumentParser(description="Check archived CARE Task 2 retrieval files.")
    ap.add_argument("--data-root", type=pathlib.Path, default=None, help="Optional CARE_datasets path for Zenodo scoring.")
    args = ap.parse_args()

    pkg_root = pathlib.Path(__file__).resolve().parent.parent
    if not (pkg_root / "object").is_dir():
        pkg_root = pathlib.Path(__file__).resolve().parent

    try:
        pub = json.loads((pkg_root / "object" / "pub_stats_summary.json").read_text(encoding="utf-8"))
        validate_pub_stats(pub)

        for split, pred_rel, prov_rel, exp_rows in SPLITS:
            prov = json.loads((pkg_root / prov_rel).read_text(encoding="utf-8"))
            validate_provenance(split, prov)
            pred_path = pkg_root / pred_rel
            validate_top50_gz(pred_path, exp_rows)
            print(f"[OK] {split:6s} | n={exp_rows} | top-50 syntactically valid & unique")

        if args.data_root is not None:
            full_v = pkg_root / "how-we-built-it" / "verify.py"
            for split, pred_rel, prov_rel, _ in SPLITS:
                cmd = [
                    sys.executable, str(full_v),
                    "--data-root", str(args.data_root),
                    "--pred", str(pkg_root / pred_rel),
                    "--task", "task2", "--split", split,
                    "--manifest", str(pkg_root / prov_rel),
                ]
                rc = subprocess.call(cmd)
                if rc != 0:
                    raise ValueError(f"full Zenodo scoring failed for {split} (rc={rc})")

        print("PASS (erratum archive consistency check; PR #1271 withdrawn 2026-11-30)")
        return 0
    except Exception as exc:
        print(f"[ERROR] {exc}")
        print("FAIL")
        return 1


if __name__ == "__main__":
    sys.exit(main())
