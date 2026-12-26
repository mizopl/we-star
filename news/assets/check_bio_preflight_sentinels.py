#!/usr/bin/env python3
"""Zero-dependency verifier for the 2026-12-26 bio pre-flight sentinel fixture and manifests.

Usage:
  python3 check_bio_preflight_sentinels.py          # offline schema + manifest checks
  python3 check_bio_preflight_sentinels.py --live   # also verify live RCSB 9ZMO + FinnGen R12 sentinels
"""

import argparse
import csv
import json
import pathlib
import sys
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent
SENTINEL_JSON = HERE / "2026-12-26_bio_preflight_sentinels.json"
USER_AGENT = "we-star-sentinel-verifier/1.1 (+https://github.com/mizopl/we-star)"


def check(cond: bool, msg: str) -> None:
    """Explicit runtime check (never stripped under python3 -O)."""
    if not cond:
        print(f"FAIL: {msg}", file=sys.stderr)
        raise SystemExit(1)


def check_offline() -> dict:
    data = json.loads(SENTINEL_JSON.read_text(encoding="utf-8"))
    gates = data["automated_harness_gates"]
    manuals = data["manual_scoping_checks"]
    check(len(gates) == 6, f"Expected 6 automated gates, got {len(gates)}")
    check(len(manuals) == 2, f"Expected 2 manual checks, got {len(manuals)}")

    required_gate_keys = {
        "id", "name", "failure_codes", "public_target",
        "sentinels", "observed_failure", "assertions", "manifest_file",
    }
    by_id = {}
    for g in gates:
        by_id[g["id"]] = g
        check(set(g.keys()) == required_gate_keys, f"Schema drift in {g.get('id')}")
        check(isinstance(g["failure_codes"], list) and bool(g["failure_codes"]), f"Empty failure_codes in {g['id']}")
        used_codes = set()
        for a in g["assertions"]:
            for k in ("metric", "op", "threshold", "on_fail_code", "severity", "scope"):
                check(k in a, f"Missing {k} in assertion of {g['id']}")
            check(a["on_fail_code"] in g["failure_codes"], f"Undeclared code {a['on_fail_code']} in {g['id']}")
            used_codes.add(a["on_fail_code"])
        check(used_codes == set(g["failure_codes"]), f"Unused failure_codes in {g['id']}: {set(g['failure_codes']) - used_codes}")

    for m in manuals:
        by_id[m["id"]] = m
        for k in ("id", "name", "manifest_file"):
            check(k in m, f"Missing {k} in manual check {m.get('id')}")

    src_note = HERE / data["source_note"]
    if (HERE.parent / "README.md").exists():
        check(src_note.exists(), f"Missing source_note: {data['source_note']}")

    manifests = [g["manifest_file"] for g in gates if g["manifest_file"]] + [
        m["manifest_file"] for m in manuals if m["manifest_file"]
    ]
    check(len(manifests) == 4, f"Expected 4 linked manifests, got {len(manifests)}")
    for rel in manifests:
        p = HERE / rel
        check(p.exists(), f"Missing manifest {rel}")
        check(b"\r\n" not in p.read_bytes(), f"CRLF detected in {rel}")

    # 1. ClinVar 354 variants (driven by trap_4 JSON counts)
    t4 = by_id["trap_4_healthy_only_ood_blind_spot"]
    exp_cv = t4["sentinels"]["constitutive_benchmark_counts"]
    with open(HERE / t4["manifest_file"], encoding="utf-8") as f:
        cv = list(csv.DictReader(f, delimiter="\t"))
    check(len(cv) == sum(exp_cv.values()), f"ClinVar row mismatch: {len(cv)}")
    check(sum(r["role"] == "PLP" for r in cv) == exp_cv["pathogenic_likely_pathogenic"], "ClinVar PLP count mismatch")
    check(sum(r["role"] == "BLB" for r in cv) == exp_cv["benign_likely_benign"], "ClinVar BLB count mismatch")
    check(sum(r["role"] == "VUS" for r in cv) == exp_cv["uncertain_significance"], "ClinVar VUS count mismatch")
    check(sum(r["is_hard_noncanonical"] == "true" and r["role"] == "PLP" for r in cv) == 7, "Hard non-canonical PLP != 7")
    check(sum(r["is_hard_noncanonical"] == "true" and r["role"] == "BLB" for r in cv) == 126, "Hard non-canonical BLB != 126")

    # 2. TDP-43 130-gene frozen panel (28 PUFA/ferro, 9 NVU, 60 matched, 33 ref/pos/ext/hk + CE hit counts)
    m2 = by_id["M2_mechanism_specificity_comparator"]
    with open(HERE / m2["manifest_file"], encoding="utf-8") as f:
        tp = list(csv.DictReader(f, delimiter="\t"))
    check(len(tp) == 130, f"TDP-43 row count {len(tp)} != 130")
    check(sum(r["group"] == "PRIMARY_PUFA_FERRO" for r in tp) == 28, "PRIMARY_PUFA_FERRO != 28")
    check(sum(r["group"] == "PRIMARY_NVU" for r in tp) == 9, "PRIMARY_NVU != 9")
    check(sum(r["group"] == "MATCHED_NEG60" for r in tp) == 60, "MATCHED_NEG60 != 60")
    check(sum(r["group"] in ("POS_CONTROL", "EXTENDED_CONTEXT", "HOUSEKEEPING") for r in tp) == 33, "Reference/control groups != 33")
    check(all(r["base_mn_tpm"] != "" for r in tp), "Empty base_mn_tpm in TDP-43 panel")
    check(sum(r["group"] == "PRIMARY_PUFA_FERRO" and int(r["ce_n_datasets"]) >= 1 for r in tp) == 4, "PUFA >=1 KD != 4")
    check(sum(r["group"] == "PRIMARY_NVU" and int(r["ce_n_datasets"]) >= 1 for r in tp) == 0, "NVU >=1 KD != 0")
    check(sum(r["group"] == "MATCHED_NEG60" and int(r["ce_n_datasets"]) >= 1 for r in tp) == 11, "Matched ctrl >=1 KD != 11")

    # 3. ALS MR JSON (11 clumped GRCh38 credible sets with rsids, native JSON numeric types)
    t2 = by_id["trap_2_api_survivorship_truncation"]
    mr = json.loads((HERE / t2["manifest_file"]).read_text(encoding="utf-8"))
    check(len(mr["als_clumped_grch38_credible_sets"]) == 11, "Expected 11 ALS credible sets")
    check(all(r["rsid"] for r in mr["als_clumped_grch38_credible_sets"]), "Missing rsid in ALS credible sets")
    check(len(mr["finngen_r12_unbiased_binomial_audit"]) == 11, "Expected 11 FinnGen audit traits")
    check(len(mr["forward_2smr_summary"]) == 30, "Expected 30 forward 2SMR rows")
    for row in mr["forward_2smr_summary"]:
        check(isinstance(row["n_snps"], int) and isinstance(row["ivw_OR"], float), f"Non-native JSON types in {row['label']}")

    # 4. SARM1 7NAL 35 unique ligands (driven by trap_5 JSON counts & ranks)
    t5 = by_id["trap_5_uncalibrated_fast_scorer"]
    exp_n = t5["sentinels"]["unique_ligands_in_manifest"]
    with open(HERE / t5["manifest_file"], encoding="utf-8") as f:
        sarm = list(csv.DictReader(f, delimiter="\t"))
    check(len(sarm) == exp_n, f"SARM1 row count {len(sarm)} != {exp_n}")
    check(len({r["inchikey"] for r in sarm}) == exp_n, "Duplicate InChIKeys in SARM1 manifest")
    by_vina = [r["id"] for r in sorted(sarm, key=lambda r: float(r["vina_top1"]))]
    by_gbsa = [r["id"] for r in sorted(sarm, key=lambda r: float(r["E_bind_GBSA"]))]
    check(by_vina.index("pityriacitrin") + 1 == t5["observed_failure"]["pityriacitrin_vina_rank_of_35"], "pityriacitrin Vina rank drift")
    check(by_vina.index("nmn") + 1 == t5["observed_failure"]["nmn_vina_rank_of_35"], "NMN Vina rank drift")
    check(by_gbsa.index("pityriacitrin") + 1 == t5["observed_failure"]["pityriacitrin_gbsa_rank_of_35"], "pityriacitrin GBSA rank drift")

    print("OFFLINE_OK: uniform sentinel schema + 4/4 manifests verified (354 ClinVar, 130 TDP-43, 11+30 MR, 35 unique SARM1).")
    return by_id


def check_live(by_id: dict) -> None:
    t1 = by_id["trap_1_surrogate_structure"]["public_target"]
    req1 = urllib.request.Request(t1["live_check_url"], headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req1, timeout=15) as r:
        d = json.loads(r.read())
    uids = d["rcsb_polymer_entity_container_identifiers"].get("uniprot_ids", [])
    check(uids == [t1["actual_uniprot_id"]] and t1["intended_uniprot_id"] not in uids, f"Unexpected 9ZMO UniProt IDs: {uids}")

    t2 = by_id["trap_2_api_survivorship_truncation"]["public_target"]
    req2 = urllib.request.Request(t2["live_check_url"], headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req2, timeout=15) as r:
        res = json.loads(r.read()).get("results", [])
    nn = [x["pval"] for x in res if x.get("pval") is not None]
    null_rate = (len(res) - len(nn)) / max(len(res), 1)
    check(len(res) >= 20 and null_rate >= 0.10 and max(nn) <= 0.05, f"Expected truncation signature, got n={len(res)}, null_rate={null_rate:.3f}, max_p={max(nn):.4f}")
    print(f"LIVE_OK: 9ZMO={uids} (not {t1['intended_uniprot_id']}); FinnGen R12={len(nn)}/{len(res)} non-null, max_p={max(nn):.4f}.")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--live", action="store_true", help="Also run live HTTP sentinel checks (RCSB 9ZMO + FinnGen R12)")
    args = ap.parse_args()
    by_id = check_offline()
    if args.live:
        check_live(by_id)
    return 0


if __name__ == "__main__":
    sys.exit(main())
