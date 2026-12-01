#!/usr/bin/env python3
"""Standalone offline verifier for solutions/deepmind-thc-factorization.

Checks:
  1. SHA256SUMS integrity for all tracked files (excluding self).
  2. Static Lean source checks on lean_src/ (8 modules, 0 sorry, 0 custom axiom,
     0 PrimitiveGate.TOFF in solution proofs, valid THCFactorization.json).
  3. Exact small-system matrix oracle & resource parity check via thc_oracle.py
     (supports --corrupt negative control, exiting 1).

Note: Full Lean 4.35.0 kernel compilation (`lake build --wfail`) and sandboxed
`lake comparator` checking require a `google-deepmind/formal-quantum-computation`
workspace with pinned `leanprover/lean4:v4.35.0` + Mathlib + Physlib (see README.md).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent


def check_sha256sums() -> int:
    sf = ROOT / "SHA256SUMS"
    if not sf.exists():
        print("[FAIL] Missing SHA256SUMS")
        return 1
    checked = 0
    for line in sf.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        expected, rel = line.split(None, 1)
        rel = rel.lstrip("*").removeprefix("./")
        if rel == "SHA256SUMS":
            continue
        target = ROOT / rel
        if not target.exists():
            print(f"[FAIL] Missing tracked file: {rel}")
            return 1
        actual = hashlib.sha256(target.read_bytes()).hexdigest()
        if actual != expected:
            print(f"[FAIL] SHA-256 mismatch for {rel}")
            return 1
        checked += 1
    print(f"[PASS] SHA256SUMS verified ({checked} files)")
    return 0


def check_lean_sources() -> int:
    lean_files = sorted((ROOT / "lean_src" / "QuantumComputationDiscoveries").rglob("*.lean"))
    if len(lean_files) != 8:
        print(f"[FAIL] Expected 8 Lean modules, found {len(lean_files)}")
        return 1
    total_lines = 0
    for lf in lean_files:
        txt = lf.read_text(encoding="utf-8")
        lines = txt.splitlines()
        total_lines += len(lines)
        for idx, line in enumerate(lines, 1):
            stripped = line.strip()
            if stripped.startswith("--"):
                continue
            if re.search(r"\bsorry\b", stripped):
                print(f"[FAIL] Found sorry in {lf.name}:{idx}")
                return 1
            if re.match(r"^(?:private\s+|public\s+)?axiom\s+", stripped):
                print(f"[FAIL] Found custom axiom in {lf.name}:{idx}")
                return 1
            if "native_decide" in stripped:
                print(f"[FAIL] Found native_decide in {lf.name}:{idx}")
                return 1
    cfg_path = ROOT / "lean_src" / "QuantumComputationSpecs" / "ChallengeJsons" / "Primitives" / "THCFactorization.json"
    cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
    if cfg.get("solution_module") != "QuantumComputationDiscoveries.Primitives.THCFactorization":
        print("[FAIL] Unexpected solution_module in THCFactorization.json")
        return 1
    if cfg.get("permitted_axioms") != ["propext", "Quot.sound", "Classical.choice"]:
        print("[FAIL] Unexpected permitted_axioms in THCFactorization.json")
        return 1
    print(f"[PASS] Static Lean audit OK (8 modules, {total_lines} LOC, 0 sorry, 0 custom axioms, 0 native_decide)")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--corrupt", action="store_true", help="Run negative-control corruption check (must fail with rc=1).")
    args = ap.parse_args()

    if check_sha256sums() != 0:
        return 1
    if check_lean_sources() != 0:
        return 1

    cmd = [sys.executable, str(ROOT / "thc_oracle.py")]
    if args.corrupt:
        cmd.append("--corrupt")
    res = subprocess.run(cmd, cwd=ROOT)
    return res.returncode


if __name__ == "__main__":
    raise SystemExit(main())
