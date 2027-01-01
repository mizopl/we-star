#!/usr/bin/env python3
"""Deterministic repository health, link, metadata, and formal-verifier smoke suite for mizopl/we-star."""

from __future__ import annotations

import json
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
EXPECTED_ORCID = "0009-0006-0288-4294"

FORMAL_SMOKE_VERIFIERS = [
    ("nist-aes-circuit-records", "solutions/nist-aes-circuit-records/verify.py", True),
    ("binary-multiple-deletion-codes", "solutions/binary-multiple-deletion-codes/verify.py", True),
    ("q8-c4-extremal-forcing", "solutions/q8-c4-extremal-forcing/verify.py", True),
    ("littlewood-exact-minima", "solutions/littlewood-exact-minima/verify.py", True),
    ("flat-polynomials-papr", "solutions/flat-polynomials-papr/verify.py", True),
    ("deepmind-thc-factorization", "solutions/deepmind-thc-factorization/verify.py", True),
]


def check_markdown_links() -> tuple[int, list[str]]:
    md_files = [ROOT / "README.md"]
    md_files += sorted((ROOT / "docs").glob("*.md"))
    md_files += sorted((ROOT / "news").glob("*.md"))
    md_files += sorted((ROOT / "solutions").glob("*/README.md"))
    md_files += sorted((ROOT / "solutions").glob("*/HOW_WE_FOUND_IT.md"))

    broken: list[str] = []
    checked = 0
    for mf in md_files:
        if not mf.is_file():
            continue
        text = mf.read_text(encoding="utf-8", errors="replace")
        text_clean = re.sub(r"```.*?```", "", text, flags=re.S)
        links = re.findall(r"\]\((?!https?://|mailto:|#|javascript:)([^)\s]+)\)", text_clean)
        imgs = re.findall(r'src="(?!https?://)([^"]+)"', text_clean)
        for raw in links + imgs:
            target = raw.split("#", 1)[0].split("?", 1)[0]
            if not target:
                continue
            checked += 1
            cand = (ROOT / target.lstrip("/")) if target.startswith("/") else (mf.parent / target)
            if not cand.exists():
                broken.append(f"{mf.relative_to(ROOT)} -> {raw}")
    return checked, broken


def check_metadata() -> list[str]:
    errors: list[str] = []

    zen_path = ROOT / ".zenodo.json"
    if not zen_path.is_file():
        errors.append(".zenodo.json missing")
    else:
        raw = zen_path.read_bytes()
        if b"\r" in raw:
            errors.append(".zenodo.json contains CR/CRLF bytes")
        try:
            zen = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            errors.append(f".zenodo.json invalid JSON: {exc}")
        else:
            creators = zen.get("creators") or []
            if not any(c.get("orcid") == EXPECTED_ORCID for c in creators if isinstance(c, dict)):
                errors.append(f".zenodo.json missing ORCID {EXPECTED_ORCID}")
            if not zen.get("title") or not zen.get("license"):
                errors.append(".zenodo.json missing title or license")

    cff_path = ROOT / "CITATION.cff"
    if not cff_path.is_file():
        errors.append("CITATION.cff missing")
    else:
        raw = cff_path.read_bytes()
        if b"\r" in raw:
            errors.append("CITATION.cff contains CR/CRLF bytes")
        text = raw.decode("utf-8")
        for req in ("cff-version:", "title:", "version:", "date-released:", EXPECTED_ORCID):
            if req not in text:
                errors.append(f"CITATION.cff missing required token: {req}")

    return errors


def check_tracked_junk() -> list[str]:
    res = subprocess.run(["git", "ls-files"], cwd=ROOT, capture_output=True, text=True)
    if res.returncode != 0:
        return []
    junk = []
    for path in res.stdout.splitlines():
        if "__pycache__" in path or path.endswith(".pyc") or path.endswith(".DS_Store"):
            junk.append(path)
    return junk


def check_formal_verifiers() -> list[str]:
    errors: list[str] = []
    for label, rel, test_corrupt in FORMAL_SMOKE_VERIFIERS:
        script = ROOT / rel
        if not script.is_file():
            errors.append(f"{label}: missing {rel}")
            continue
        t0 = time.time()
        res = subprocess.run(
            [sys.executable, "-B", str(script)],
            cwd=script.parent,
            capture_output=True,
            text=True,
            timeout=60,
        )
        dt = time.time() - t0
        if res.returncode != 0:
            errors.append(f"{label}: verifier exited {res.returncode} ({dt:.2f}s)")
            continue
        print(f"  [PASS] {label:32s} ({dt:.2f}s)")

        if test_corrupt:
            t1 = time.time()
            res_c = subprocess.run(
                [sys.executable, "-B", str(script), "--corrupt"],
                cwd=script.parent,
                capture_output=True,
                text=True,
                timeout=60,
            )
            dtc = time.time() - t1
            if res_c.returncode == 0:
                errors.append(f"{label}: --corrupt unexpectedly passed (rc=0)")
            else:
                print(f"  [PASS] {label:32s} --corrupt rejected rc={res_c.returncode} ({dtc:.2f}s)")
    return errors


def main() -> int:
    print("== 1. Checking local Markdown links & image assets ==")
    checked, broken = check_markdown_links()
    print(f"  Checked {checked} local links/assets; broken={len(broken)}")
    for item in broken:
        print(f"  [FAIL] Broken link: {item}")

    print("== 2. Checking CITATION.cff & .zenodo.json metadata ==")
    meta_errs = check_metadata()
    if not meta_errs:
        print("  [PASS] CITATION.cff & .zenodo.json valid (LF endings, ORCID verified)")
    for err in meta_errs:
        print(f"  [FAIL] {err}")

    print("== 3. Checking tracked repository hygiene ==")
    junk = check_tracked_junk()
    if not junk:
        print("  [PASS] Zero tracked __pycache__ / .pyc / .DS_Store artifacts")
    for item in junk:
        print(f"  [FAIL] Tracked junk: {item}")

    print("== 4. Running fast deterministic formal verifiers + --corrupt gates ==")
    ver_errs = check_formal_verifiers()
    for err in ver_errs:
        print(f"  [FAIL] {err}")

    total_errs = len(broken) + len(meta_errs) + len(junk) + len(ver_errs)
    if total_errs:
        print(f"\nFAIL ({total_errs} issue(s))")
        return 1
    print("\nALL CHECKS PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
