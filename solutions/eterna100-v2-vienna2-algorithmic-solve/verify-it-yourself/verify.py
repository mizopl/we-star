#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Offline Consistency Checker for `eterna100-v2-vienna2-algorithmic-solve`
========================================================================
Checks:
1. Structural, combinatorial, and thermodynamic invariants of all 100 Eterna100-V2 de novo designs in
   `object/ckpt_best.json` against `object/metrics_summary.json` (95/100 exact MFE solves d_bp = 0
   and 96/100 exact MFE ground states de_mfe = 0.00 kcal/mol).
2. Live Turner 2004 MFE folding (`RNA.fold` and `RNA.eval_structure_simple` at T = 37.0 C) across all 100
   sequences whenever ViennaRNA (`import RNA`) is installed.

NOTE: The p3 undesignability claim was WITHDRAWN on 2026-11-12 (see CORRECTION.md).
"""
import json
import os
import sys
from pathlib import Path

try:
    import RNA
    HAS_VIENNA = True
except ImportError:
    HAS_VIENNA = False

PKG_ROOT = Path(__file__).resolve().parent.parent
OBJ_DIR = PKG_ROOT / "object"
VALID_PAIRS = {"GC", "CG", "AU", "UA", "GU", "UG"}
VALID_BASES = {"A", "C", "G", "U"}


def fail(msg: str) -> None:
    print(f"[FAIL] {msg}")
    print("FAIL")
    sys.exit(1)




def parse_structure_pairs(struct: str) -> set:
    stack = []
    pairs = set()
    for i, ch in enumerate(struct):
        if ch == "(":
            stack.append(i)
        elif ch == ")":
            if not stack:
                fail(f"Unbalanced ')' at index {i}")
            j = stack.pop()
            pairs.add((j, i))
        elif ch != ".":
            fail(f"Invalid dot-bracket character '{ch}' at index {i}")
    if stack:
        fail(f"Unclosed '(' in dot-bracket structure (remaining={len(stack)})")
    return pairs



def verify_ckpt_and_summary(ckpt: dict, cert: dict) -> None:
    if cert.get("target_id") != "eterna100-v2-vienna2-algorithmic-solve":
        fail("Invalid target_id in metrics_summary.json")
    if cert.get("vienna_rna_versions_verified") != ["2.6.4", "2.8.0"]:
        fail("Invalid vienna_rna_versions_verified in metrics_summary.json")

    p2 = cert.get("p2_full_benchmark_evaluation", {})
    if p2.get("total_puzzles") != 100 or p2.get("solved_d_bp_zero") != 95 or p2.get("solved_de_mfe_zero") != 96:
        fail("Invalid p2_full_benchmark_evaluation summary counts in metrics_summary.json")
    if p2.get("previous_best_solved_d_bp_zero") != 92 or p2.get("margin_over_desirna_puzzles") != 3:
        fail("Invalid DesiRNA baseline comparison in metrics_summary.json")

    pids = [str(i) for i in range(1, 101)]
    if len(ckpt) != 100 or any(k not in ckpt for k in pids):
        fail("ckpt_best.json does not contain all 100 puzzle IDs 1..100")

    d_bp_vec = []
    de_mfe_vec = []
    mfe_e_vec = []
    tgt_e_vec = []
    dg_ens_vec = []
    ned_vec = []
    seed_vec = []

    for k in pids:
        rec = ckpt[k]
        if int(rec.get("puzzle_id", -1)) != int(k):
            fail(f"Puzzle #{k}: puzzle_id mismatch ({rec.get('puzzle_id')})")
        seq = rec.get("sequence", "")
        tgt = rec.get("target_structure", "")
        fld = rec.get("folded_structure", "")
        length = int(rec.get("length", -1))
        if len(seq) != length or len(tgt) != length or len(fld) != length or length <= 0:
            fail(f"Puzzle #{k}: length mismatch (len(seq)={len(seq)}, length={length})")
        if any(ch not in VALID_BASES for ch in seq):
            fail(f"Puzzle #{k}: invalid nucleotide in sequence")

        pairs_tgt = parse_structure_pairs(tgt)
        pairs_fld = parse_structure_pairs(fld)
        for i, j in pairs_fld:
            bp = seq[i] + seq[j]
            if bp not in VALID_PAIRS:
                fail(f"Puzzle #{k}: invalid folded base pair {bp} at ({i}, {j})")

        computed_d_bp = len(pairs_tgt.symmetric_difference(pairs_fld))
        if computed_d_bp != int(rec.get("d_bp", -1)):
            fail(f"Puzzle #{k}: d_bp mismatch (computed {computed_d_bp} != recorded {rec.get('d_bp')})")
        if bool(rec.get("solved")) != (computed_d_bp == 0 and fld == tgt):
            fail(f"Puzzle #{k}: solved flag inconsistent with d_bp")

        mfe_e = round(float(rec.get("mfe_energy", -9999.0)), 2)
        tgt_e = round(float(rec.get("target_energy", -9999.0)), 2)
        de_mfe = round(float(rec.get("de_mfe", -9999.0)), 4)
        if abs(round(tgt_e - mfe_e, 2) - round(de_mfe, 2)) > 1e-2:
            fail(f"Puzzle #{k}: de_mfe ({de_mfe}) != target_energy ({tgt_e}) - mfe_energy ({mfe_e})")

        if HAS_VIENNA:
            live_fld, live_mfe = RNA.fold(seq)
            live_te = float(RNA.eval_structure_simple(seq, tgt))
            if live_fld != fld:
                fail(f"Puzzle #{k}: live ViennaRNA fold != recorded folded_structure")
            if abs(round(float(live_mfe), 2) - mfe_e) > 1e-2:
                fail(f"Puzzle #{k}: live mfe_energy {live_mfe:.2f} != recorded {mfe_e:.2f}")
            if abs(round(live_te, 2) - tgt_e) > 1e-2:
                fail(f"Puzzle #{k}: live target_energy {live_te:.2f} != recorded {tgt_e:.2f}")

        d_bp_vec.append(computed_d_bp)
        de_mfe_vec.append(de_mfe)
        mfe_e_vec.append(mfe_e)
        tgt_e_vec.append(tgt_e)
        dg_ens_vec.append(round(float(rec.get("dg_ens", -9999.0)), 4))
        ned_vec.append(round(float(rec.get("ned", -9999.0)), 6))
        seed_vec.append(int(rec.get("seed", -1)))

    if sum(1 for x in d_bp_vec if x == 0) != 95:
        fail("Count of d_bp == 0 across 100 puzzles is not 95")
    if sum(1 for x in de_mfe_vec if abs(x) <= 1e-4) != 96:
        fail("Count of de_mfe == 0.00 across 100 puzzles is not 96")

    # Cross-check all 100-element vectors in metrics_summary.json against ckpt_best.json
    vec_checks = [
        ("d_bp_vector_100", "d_bp_vector_100_sum", d_bp_vec, 1e-6),
        ("de_mfe_vector_100", "de_mfe_vector_100_sum", de_mfe_vec, 1e-3),
        ("mfe_energy_vector_100", "mfe_energy_vector_100_sum", mfe_e_vec, 1e-2),
        ("target_energy_vector_100", "target_energy_vector_100_sum", tgt_e_vec, 1e-2),
        ("dg_ens_vector_100", "dg_ens_vector_100_sum", dg_ens_vec, 1e-2),
        ("ned_vector_100", "ned_vector_100_sum", ned_vec, 1e-4),
        ("seed_vector_100", "seed_vector_100_sum", seed_vec, 1e-6),
    ]
    for v_key, s_key, actual_vec, tol in vec_checks:
        cert_vec = p2.get(v_key)
        if not isinstance(cert_vec, list) or len(cert_vec) != 100:
            fail(f"metrics_summary.json {v_key} missing or wrong length")
        for idx, (a, b) in enumerate(zip(cert_vec, actual_vec)):
            if abs(float(a) - float(b)) > tol:
                fail(f"metrics_summary.json {v_key}[{idx}] mismatch ({a} != {b})")
        if abs(float(p2.get(s_key, -999999.0)) - sum(actual_vec)) > tol * 10:
            fail(f"metrics_summary.json {s_key} mismatch")

    # Verify headline Full Win / p1 designs (#79, #71, #68)
    cw = cert.get("claimed_full_win_and_p1_designs", {})
    for pid, exp_dbp, exp_de, exp_e in [
        ("79", 0, 0.0, -18.80),
        ("71", 0, 0.0, -6.50),
        ("68", 13, 0.0, -100.60),
    ]:
        c_rec = cw.get(pid, {})
        k_rec = ckpt[pid]
        if c_rec.get("sequence") != k_rec["sequence"] or c_rec.get("target_structure") != k_rec["target_structure"]:
            fail(f"Headline design #{pid} mismatch between metrics_summary.json and ckpt_best.json")
        if int(k_rec["d_bp"]) != exp_dbp or abs(float(k_rec["de_mfe"]) - exp_de) > 1e-4 or abs(float(k_rec["mfe_energy"]) - exp_e) > 1e-2:
            fail(f"Headline design #{pid} metrics mismatch")



def main() -> None:
    print("========================================================================")
    print("Consistency Check — eterna100-v2-vienna2-algorithmic-solve (95/100 MFE)")
    print("NOTE: p3 undesignability claim was WITHDRAWN on 2026-11-12 (see CORRECTION.md).")
    print("========================================================================")

    try:
        summary = json.loads((OBJ_DIR / "metrics_summary.json").read_text(encoding="utf-8"))
        ckpt = json.loads((OBJ_DIR / "ckpt_best.json").read_text(encoding="utf-8"))
    except Exception as e:
        fail(f"Failed loading JSON artifacts: {e}")

    verify_ckpt_and_summary(ckpt, summary)
    vienna_tag = f"live ViennaRNA {RNA.__version__}" if HAS_VIENNA else "structural & energy vector check"
    print(
        f"[OK] 100-puzzle designs checked ({vienna_tag}): 95/100 exact MFE (d_bp=0, vs DesiRNA 92/100) and "
        "96/100 MFE ground state (de_mfe=0.00 kcal/mol), including #79 Shapes and Energy (d_bp=0, E=-18.80), "
        "#71 Variation of a crop circle (d_bp=0, E=-6.50), and #68 Taraxacum officinale (de_mfe=0.00, E=-100.60)."
    )
    print("PASS")


if __name__ == "__main__":
    main()
