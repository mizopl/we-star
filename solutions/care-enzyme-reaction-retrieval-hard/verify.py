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


def main() -> int:
    ap = argparse.ArgumentParser(description="Check archived CARE Task 2 retrieval files.")
    ap.add_argument("--data-root", type=pathlib.Path, default=None, help="Optional CARE_datasets path for Zenodo scoring.")
    args = ap.parse_args()

    pkg_root = pathlib.Path(__file__).resolve().parent.parent
    if not (pkg_root / "object").is_dir():
        pkg_root = pathlib.Path(__file__).resolve().parent

    try:
        pub = json.loads((pkg_root / "object" / "pub_stats_summary.json").read_text(encoding="utf-8"))
        hard_m = pub["hard"]["ablation"]["v5_full_M1_plus_GPU"]
        med_m = pub["medium"]["ablation"]["v5_full_M1_plus_GPU"]
        if (hard_m["L4"], hard_m["L3"], hard_m["L2"], hard_m["L1"]) != (10.0, 32.0, 42.4, 80.4):
            raise ValueError(f"hard metric mismatch in pub_stats_summary.json: {hard_m}")
        if (med_m["L4"], med_m["L3"], med_m["L2"], med_m["L1"]) != (11.5, 55.7, 77.4, 89.8):
            raise ValueError(f"medium metric mismatch in pub_stats_summary.json: {med_m}")

        for split, pred_rel, prov_rel, exp_rows in SPLITS:
            prov = json.loads((pkg_root / prov_rel).read_text(encoding="utf-8"))
            if not isinstance(prov, dict):
                raise ValueError(f"malformed provenance JSON: {prov_rel}")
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
