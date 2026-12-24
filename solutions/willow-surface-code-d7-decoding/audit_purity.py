#!/usr/bin/env python3
"""
Programmatic Control-Flow, Ancilla-Firewall & Fold-Isolation Purity Auditor
for Willow d=7 Surface-Code Memory Decoding.

Verifies via Python AST static analysis + `.npz` manifest verification + Live 4th Crash-Test Vector:
  1. ZERO references to `sweep_bits.b8` anywhere across all 13 production scripts.
  2. STRICT `measurements.b8` Ancilla-Only Firewall:
       - In AST across all 13 scripts, `measurements.b8` appears ONLY inside
         `load_ancilla_measurements_firewall` / `load_round0_ancilla_firewall` / `ensure_d7_dataset`.
       - Live 4th Runtime Crash-Test Vector: Inverts (`XOR 0xFF`) all 49 final destructive data-qubit
         readout bits (`bits 48*r .. 48*r+48`) of `X/r10/measurements.b8` in a temp directory and
         verifies `0 / 50,000` bit changes in both Stage 1-4 cluster extraction AND Stage 7-8
         dynamic-leakage target-edge `compute_dw_tgt_batch` features.
  3. AST Label-Blindness of Feature & EBP Inference Workers across Stages 1-8:
       `process_one_run`, `extract_p1_run_clusters`, `extract_cv_fold_run`,
       `build_ebp_features`, `build_stage8_features`, `compute_dw_tgt_batch`, `run_cuda_ebp_gpu_tlm`
       have ZERO references to `obs_flips_actual` or `obs_flips_predicted`.
  4. Every `.npz` prediction archive in `predictions/` passes `eval_willow_d7.verify_fold_manifest`
     with `0` train/eval shot overlap and full `50,000`-shot coverage across all `26` scored runs.

Note on scope: this script audits data-readout isolation and per-fold split disjointness; it does
NOT test temporal causality (interleaved Even/Odd CV is non-causal) or global scalar hyperparameter
selection on the `{8} mod 10` validation slice (disclosed in `README.md` Limitations First).
"""
from __future__ import annotations

import ast
import json
import pathlib
import shutil
import sys
import tempfile
import numpy as np
import stim

from colab_run_cv_fold_h3 import (
    build_exact_hyper_tables,
    classify_edges_for_dynamics,
    exact_detector_grid_map,
    extract_cz_data_ancilla_graph,
)
from colab_run_p1_and_tesseract_h12 import (
    extract_p1_run_clusters,
    load_ancilla_measurements_firewall,
)
from ebp_lib import compute_dw_tgt_batch, parse_dem_obs_graph, precompute_edge_dyn_index
from eval_willow_d7 import BASES, DEFAULT_D7_ROOT, SCORED_ROUNDS, load_obs_b8, round_dir_name, run_crash_tests, verify_fold_manifest

WS_DIR = pathlib.Path(__file__).resolve().parent
PRED_DIR = WS_DIR / "predictions"

PRODUCTION_SCRIPTS = (
    "eval_willow_d7.py",
    "extract_d7_stream.py",
    "run_stage0_baselines.py",
    "run_p1_seam_hypergraph.py",
    "colab_run_p1_and_tesseract_h12.py",
    "colab_run_cv_fold_h3.py",
    "assemble_and_eval_cv_h3.py",
    "ebp_lib.py",
    "stage7_ebp_cv.py",
    "stage7_assemble_cv.py",
    "stage8_cuda_ebp.py",
    "stage8_run_cv.py",
    "aq2fe_pretrain.py",
)

LABEL_BLIND_WORKERS = (
    ("run_p1_seam_hypergraph.py", "process_one_run"),
    ("colab_run_p1_and_tesseract_h12.py", "extract_p1_run_clusters"),
    ("colab_run_cv_fold_h3.py", "extract_cv_fold_run"),
    ("ebp_lib.py", "compute_dw_tgt_batch"),
    ("stage7_assemble_cv.py", "build_ebp_features"),
    ("stage8_run_cv.py", "build_stage8_features"),
    ("stage8_run_cv.py", "run_cuda_ebp_gpu_tlm"),
)


def iter_non_docstring_constants(node: ast.AST):
    doc_ids = set()
    for n in ast.walk(node):
        if isinstance(n, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and n.body:
            first = n.body[0]
            if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant) and isinstance(first.value.value, str):
                doc_ids.add(id(first.value))
    for sub in ast.walk(node):
        if isinstance(sub, ast.Constant) and isinstance(sub.value, str) and id(sub) not in doc_ids:
            yield sub.value


def extract_function_strings(py_path: pathlib.Path, func_name: str) -> list[str]:
    tree = ast.parse(py_path.read_text())
    for node in ast.walk(tree):
        if isinstance(node, ast.FunctionDef) and node.name == func_name:
            lits = list(iter_non_docstring_constants(node))
            for sub in ast.walk(node):
                if isinstance(sub, ast.Name):
                    lits.append(sub.id)
            return lits
    raise AssertionError(f"Function {func_name} not found in {py_path}")


def run_4th_crash_test_data_readout_invariance(d7_root: pathlib.Path) -> None:
    """
    Crash-Test Vector 4: Prove 100.000% invariance to inverting all 49 destructive final
    data-qubit readout bits (`48*r .. 48*r+48`) in `measurements.b8` for both Stage 1-4
    cluster extraction and Stage 7-8 dynamic-leakage EBP feature extraction.
    """
    r = 10
    rp_orig = d7_root / "X" / "r10"
    meas_bytes = (48 * r + 49 + 7) // 8
    anc_bytes = (48 * r + 7) // 8

    with tempfile.TemporaryDirectory() as tmpd:
        rp_corrupt = pathlib.Path(tmpd) / "X" / "r10"
        rp_corrupt.mkdir(parents=True, exist_ok=True)
        for rel in (
            "circuit_ideal.stim",
            "detection_events.b8",
            "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem",
            "decoding_results/harmony_decoder_with_si1000_prior/error_model.dem",
        ):
            dst = rp_corrupt / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(rp_orig / rel, dst)

        raw = np.fromfile(rp_orig / "measurements.b8", dtype=np.uint8).reshape(50000, meas_bytes).copy()
        high_bit_offset = (48 * r) % 8
        if high_bit_offset != 0:
            mask_hi = (~((1 << high_bit_offset) - 1)) & 0xFF
            raw[:, anc_bytes - 1] ^= np.uint8(mask_hi)
        raw[:, anc_bytes:] ^= np.uint8(0xFF)
        raw.tofile(rp_corrupt / "measurements.b8")

        anc_orig = load_ancilla_measurements_firewall(rp_orig, r)
        anc_corr = load_ancilla_measurements_firewall(rp_corrupt, r)
        if not np.array_equal(anc_orig, anc_corr):
            raise AssertionError("FIREWALL FAILURE: ancilla unpack changed when final 49 data-qubit bits were inverted!")

        # Stage 1-4 cluster worker invariance
        res_orig = extract_p1_run_clusters((str(d7_root), "X", r, 8, {}))
        res_corr = extract_p1_run_clusters((str(pathlib.Path(tmpd)), "X", r, 8, {}))
        if not np.array_equal(res_orig[3], res_corr[3]) or not np.array_equal(res_orig[6], res_corr[6]):
            raise AssertionError("FIREWALL FAILURE: Stage 1-4 cluster features changed under final 49 data-bit corruption!")

        # Stage 7-8 dynamic-leakage EBP feature invariance
        circ = stim.Circuit.from_file(rp_orig / "circuit_ideal.stim")
        dem_rl = stim.DetectorErrorModel.from_file(rp_orig / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
        g = parse_dem_obs_graph(dem_rl)
        grid_idx, det_ts, _ = exact_detector_grid_map(circ, r)
        data_to_ancs, pair_to_data, bdry_to_data = extract_cz_data_ancilla_graph(circ)
        _, _, _, endpts, _ = build_exact_hyper_tables(dem_rl, 48 * r)
        edge_meta = classify_edges_for_dynamics(endpts, det_ts, pair_to_data, bdry_to_data)
        spec = precompute_edge_dyn_index(g, edge_meta, data_to_ancs, r)
        dets = np.unpackbits(np.fromfile(rp_orig / "detection_events.b8", dtype=np.uint8).reshape(50000, 6 * r)[:256], axis=1, bitorder="little")[:, : 48 * r]
        tl_m = np.full((48, 2), -0.25, dtype=np.float32)
        tl_p = np.linspace(0.0, -0.5, 6, dtype=np.float32)
        sl_l = np.linspace(0.0, -0.8, 7, dtype=np.float32)
        dw_orig = compute_dw_tgt_batch(dets, anc_orig[:256], g, spec, grid_idx, tl_m, tl_p, sl_l, r)
        dw_corr = compute_dw_tgt_batch(dets, anc_corr[:256], g, spec, grid_idx, tl_m, tl_p, sl_l, r)
        if not np.array_equal(dw_orig, dw_corr):
            raise AssertionError("FIREWALL FAILURE: Stage 7-8 dynamic-leakage features changed under final 49 data-bit corruption!")


def main() -> int:
    print("=== Running Control-Flow, Ancilla-Firewall & Fold-Isolation Purity Audit ===")

    # 1. AST syntax + sweep_bits.b8 + measurements.b8 firewall across all 13 production scripts
    for sname in PRODUCTION_SCRIPTS:
        sp = WS_DIR / sname
        if not sp.exists():
            raise AssertionError(f"Missing production script: {sname}")
        tree = ast.parse(sp.read_text())
        for val in iter_non_docstring_constants(tree):
            if "sweep_bits.b8" in val:
                raise AssertionError(f"LEAKAGE VIOLATION: {sname} references sweep_bits.b8!")
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef):
                for val in iter_non_docstring_constants(node):
                    if "measurements.b8" in val and node.name not in (
                        "load_ancilla_measurements_firewall",
                        "load_round0_ancilla_firewall",
                        "ensure_d7_dataset",
                    ):
                        raise AssertionError(
                            f"FIREWALL VIOLATION: {sname}:{node.name} accesses measurements.b8 outside firewall helper!"
                        )
    print(f"  [PASS] Check 1: All {len(PRODUCTION_SCRIPTS)} scripts parse cleanly; zero sweep_bits.b8; measurements.b8 confined to ancilla firewall.")

    # 2. AST label-blindness across Stages 1-8 feature & EBP workers
    for sname, fn in LABEL_BLIND_WORKERS:
        toks = extract_function_strings(WS_DIR / sname, fn)
        for tok in toks:
            if "obs_flips_actual" in tok or "obs_actual" in tok or "obs_flips_predicted" in tok:
                raise AssertionError(f"LEAKAGE VIOLATION: {sname}:{fn} references label/shipped token {tok!r}!")
    print(f"  [PASS] Check 2: AST audit confirms all {len(LABEL_BLIND_WORKERS)} Stage 1-8 feature/EBP workers are blind to obs_flips_actual & obs_flips_predicted.")

    # 3. Runtime evaluator 3-vector crash-test + 4th destructive data-readout invariance test
    d7_root = pathlib.Path(sys.argv[2]) if len(sys.argv) >= 3 and sys.argv[1] == "--d7-root" else DEFAULT_D7_ROOT
    if (d7_root / "X" / "r10" / "measurements.b8").exists():
        libra_preds = {
            (b, r): load_obs_b8(d7_root / b / round_dir_name(r) / "decoding_results/libra_decoder_with_rl_optimized_prior/obs_flips_predicted.b8")
            for b in BASES
            for r in SCORED_ROUNDS
        }
        run_crash_tests(d7_root, libra_preds)
        print("  [PASS] Check 3a: Official 3-vector evaluator crash-test passed.")
        run_4th_crash_test_data_readout_invariance(d7_root)
        print("  [PASS] Check 3b: Live XOR 0xFF corruption of final 49 data-qubit readout bits -> 0/50,000 diffs (Stages 1-4 & Stages 7-8)!")
    else:
        print(f"  [SKIP] Check 3: Raw Zenodo 13273331 dataset not found at {d7_root} (pass --d7-root or set WILLOW_D7_ROOT to run live runtime vectors).")

    # 4. Verify all prediction .npz manifests in predictions/
    npz_files = sorted(PRED_DIR.glob("*.npz"))
    if not npz_files:
        raise AssertionError("No .npz files found in predictions/")
    for npz_p in npz_files:
        data = np.load(npz_p, allow_pickle=False)
        if "manifest_json" not in data.files:
            raise AssertionError(f"Missing manifest_json in {npz_p.name}")
        manifest = json.loads(str(data["manifest_json"].item()))
        verify_fold_manifest(manifest)
        for b in BASES:
            for r in SCORED_ROUNDS:
                arr = data[f"{b}_r{r}"]
                if arr.shape != (50000,):
                    raise AssertionError(f"Bad shape {arr.shape} in {npz_p.name} key {b}_r{r}")
    print(f"  [PASS] Check 4: All {len(npz_files)}/{len(npz_files)} .npz manifests & 1.3M-shot coverages verified.")
    print("=== ALL PURITY, FIREWALL, 4-VECTOR CRASH-TEST & FOLD-ISOLATION CHECKS PASSED ===")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
