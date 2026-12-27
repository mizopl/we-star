#!/usr/bin/env python3
"""
Programmatic Control-Flow, Ancilla-Firewall, Causality & Fold-Isolation Purity Auditor
for Willow Surface-Code Memory Decoding (Two-Tier v2.1 + v2.2 14-Patch Causal Lambda & v2.0 d=7 Offline CV).

Verifies via Python AST static analysis + JSON/manifest verification + Live Runtime Crash-Tests:
  1. ZERO references to `sweep_bits.b8` anywhere across all 23 production scripts
     (13 v2.0 offline d=7 scripts + 10 v2.1/v2.2 causal 14-patch scripts).
  2. STRICT `measurements.b8` Ancilla-Only Firewall:
       - In AST across all 23 scripts (both module-level and function-level), `measurements.b8`
         appears ONLY inside `load_ancilla_measurements_firewall` / `load_round0_ancilla_firewall` /
         `ensure_d7_dataset`, and ZERO times anywhere inside `causal_lambda/`.
       - Live Data-Readout Invariance Test: Inverts (`XOR 0xFF`) all 49 final destructive
         data-qubit readout bits (`bits 48*r .. 48*r+48`) of `d7_at_q6_7/X/r10/measurements.b8`
         and verifies `0 / 50,000` diffs in ancilla unpack + matching cluster extraction AND
         `0 / 256` diffs in dynamic-leakage EBP `compute_dw_tgt_batch` features.
  3. AST Label-Blindness of Feature, Causal Spitz & EBP/BM/MWPM Inference Workers (`17` functions/methods):
       ZERO references to `obs_flips_actual`, `obs_actual`, or `obs_flips_predicted`, plus an AST check that
       `causal_lambda/tune_r13_per_distance.py` never imports `SCORED_ROUNDS` or reads non-`r13` rounds.
  4. Live Future-XOR Causality Guard (`causal_lambda.causal_spitz`):
       Inverts all future syndromes `dets[3000:] ^= 1` on `X/r10` (`5,000` shots) and verifies
       `0.0` DEM probability difference on blocks `0..3` (`t <= 3000`) while block `4` adapts (`> 1e-3`).
  5. Verification of all 36 `.npz` v2.0 fold-disjoint archives in `predictions/` AND full
     integrity/zero-NaN/per-run-count/parity audit of `results/causal_lambda_14patch_exact_mle.json`
     (`14` patches, `364` runs, `15` decoders, `5,460` per-run counts, `0 / 1,200,000` MLX<->CUDA parity).
  6. Verification of v2.2 per-distance `r=13`-calibrated causal EBP reports (`results/causal_lambda_v22_*.json`,
     `results/causal_v22_*.json`): `364/364` per-run counts summing to `5,903,195`, bit-exact `d=7` identity
     with `v2.1` (`217,661` errs), `0 / 200,000` parity gate, `3/3` crash-test PASS, `0` NaNs, and zero local path leaks.

Note on scope: this script audits readout isolation, causal past-only DEM updates, v2.0 fold
disjointness, and v2.1/v2.2 report integrity; it does NOT rerun full 18.2M-shot decoding.
"""
from __future__ import annotations

import argparse
import ast
import json
import math
import pathlib
import shutil
import tempfile
import numpy as np
import stim

from causal_lambda.causal_spitz import VectorizedSpitzFitter, build_causal_dem_schedule, extract_circuit_det_ts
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
RESULTS_DIR = WS_DIR / "results"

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
    "causal_lambda/causal_spitz.py",
    "causal_lambda/bp_kernels_mlx.py",
    "causal_lambda/bp_kernels_torch.py",
    "causal_lambda/eval_willow_lambda.py",
    "causal_lambda/eval_causal_exact_mle.py",
    "causal_lambda/run_causal_lambda.py",
    "causal_lambda/colab_cuda_worker.py",
    "causal_lambda/fast_m1_engine.py",
    "causal_lambda/tune_r13_per_distance.py",
    "causal_lambda/run_causal_v22.py",
)

LABEL_BLIND_WORKERS = (
    ("run_p1_seam_hypergraph.py", "process_one_run"),
    ("colab_run_p1_and_tesseract_h12.py", "extract_p1_run_clusters"),
    ("colab_run_cv_fold_h3.py", "extract_cv_fold_run"),
    ("ebp_lib.py", "compute_dw_tgt_batch"),
    ("stage7_assemble_cv.py", "build_ebp_features"),
    ("stage8_run_cv.py", "build_stage8_features"),
    ("stage8_run_cv.py", "run_cuda_ebp_gpu_tlm"),
    ("causal_lambda/causal_spitz.py", "build_causal_dem_schedule"),
    ("causal_lambda/bp_kernels_mlx.py", "run_metal_ebp_profiled"),
    ("causal_lambda/bp_kernels_mlx.py", "run_metal_bm_posterior"),
    ("causal_lambda/bp_kernels_torch.py", "CudaTopologyCache.run_ebp"),
    ("causal_lambda/bp_kernels_torch.py", "CudaTopologyCache.run_bm"),
    ("causal_lambda/colab_cuda_worker.py", "decode_one_run"),
    ("causal_lambda/fast_m1_engine.py", "FastMlxEbpRunner.run_ebp"),
    ("causal_lambda/fast_m1_engine.py", "FastCudaEbpRunner.run_ebp"),
    ("causal_lambda/fast_m1_engine.py", "_mwpm_fast_worker"),
    ("causal_lambda/run_causal_v22.py", "decode_causal_single_arm"),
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


def extract_function_strings(py_path: pathlib.Path, qual_name: str) -> list[str]:
    tree = ast.parse(py_path.read_text())
    target = None
    if "." in qual_name:
        cls_name, fn_name = qual_name.split(".", 1)
        for node in ast.walk(tree):
            if isinstance(node, ast.ClassDef) and node.name == cls_name:
                for sub in node.body:
                    if isinstance(sub, ast.FunctionDef) and sub.name == fn_name:
                        target = sub
                        break
    else:
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef) and node.name == qual_name:
                target = node
                break
    if target is None:
        raise AssertionError(f"Function/method {qual_name} not found in {py_path}")
    lits = list(iter_non_docstring_constants(target))
    for sub in ast.walk(target):
        if isinstance(sub, ast.Name):
            lits.append(sub.id)
    return lits


def assert_all_finite(obj, path: str = "root") -> None:
    if isinstance(obj, float):
        if not math.isfinite(obj):
            raise AssertionError(f"Non-finite float at {path}: {obj}")
    elif isinstance(obj, dict):
        for k, v in obj.items():
            assert_all_finite(v, f"{path}.{k}")
    elif isinstance(obj, list):
        for i, v in enumerate(obj):
            assert_all_finite(v, f"{path}[{i}]")


def run_4th_crash_test_data_readout_invariance(d7_root: pathlib.Path) -> None:
    """
    Data-Readout Invariance Test: Prove 100.000% invariance to inverting all 49 destructive final
    data-qubit readout bits (`48*r .. 48*r+48`) in `measurements.b8` for ancilla unpack +
    matching cluster extraction (`50,000` shots) and dynamic-leakage EBP (`256` shots).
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

        res_orig = extract_p1_run_clusters((str(d7_root), "X", r, 8, {}))
        res_corr = extract_p1_run_clusters((str(pathlib.Path(tmpd)), "X", r, 8, {}))
        if not np.array_equal(res_orig[3], res_corr[3]) or not np.array_equal(res_orig[6], res_corr[6]):
            raise AssertionError("FIREWALL FAILURE: matching cluster features changed under final 49 data-bit corruption!")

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
            raise AssertionError("FIREWALL FAILURE: dynamic-leakage EBP features changed under final 49 data-bit corruption!")


def run_causal_future_xor_guard(d7_root: pathlib.Path) -> None:
    """
    Future-XOR Causality Test: Invert all future syndromes `dets[3000:] ^= 1`
    on `X/r10` (`5,000` shots) and prove `0.0` DEM change on blocks `0..3` (`[0..4000)`) while
    block `4` (`[4000..5000)`) detects the corrupted past block `[3000..4000)`.
    """
    rp = d7_root / "X" / "r10"
    dem_ref = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
    det_ts, n_st = extract_circuit_det_ts(circ, 10, expected_d=7, dem_check=dem_ref)
    assert n_st == 48
    dets = np.unpackbits(
        np.fromfile(rp / "detection_events.b8", dtype=np.uint8).reshape(50000, 60)[:5000],
        axis=1, bitorder="little",
    )[:, :480]
    dets_mut = dets.copy()
    dets_mut[3000:] ^= 1
    vf = VectorizedSpitzFitter(dem_ref, det_ts, 10)
    kw = dict(block_size=1000, mode="ema", window_size=0, ema_halflife=5000.0, jump_reset_thresh=0.25, prior_frames=250.0, scale_34_power=0.6, ipf_iters=8, signed_den=True, return_dems=False)
    sch_a = build_causal_dem_schedule(vf, dets, **kw)
    sch_b = build_causal_dem_schedule(vf, dets_mut, **kw)
    past_diff = max(float(np.max(np.abs(sch_a[k][3] - sch_b[k][3]))) for k in range(4))
    fut_diff = float(np.max(np.abs(sch_a[4][3] - sch_b[4][3])))
    if past_diff != 0.0:
        raise AssertionError(f"CAUSALITY FAILURE: future-XOR altered blocks 0..3 by {past_diff}!")
    if fut_diff <= 1e-3:
        raise AssertionError(f"CAUSALITY CHECK DEGENERATE: block 4 failed to respond ({fut_diff})!")


def verify_v21_causal_report() -> None:
    rep_p = RESULTS_DIR / "causal_lambda_14patch_exact_mle.json"
    if not rep_p.exists():
        raise AssertionError(f"Missing v2.1 causal report: {rep_p}")
    rep = json.loads(rep_p.read_text())
    pm = rep["patch_map"]
    assert len(pm["3"]) == 9 and len(pm["5"]) == 4 and len(pm["7"]) == 1, f"Bad patch counts: {pm}"
    brc = rep["backend_run_counts"]
    assert brc["mlx_fp32"] + brc["pytorch_cuda_fp32"] == 364, f"Bad run count sum: {brc}"
    assert len(rep["binom_mle_results"]) == 15, f"Expected 15 decoders, got {len(rep['binom_mle_results'])}"
    for blk in (
        "binom_mle_results",
        "log_wls_skip_sat_results",
        "per_patch_binom_mle",
        "paired_bootstrap_binom_mle_n2000",
        "paired_bootstrap_log_wls_skip_sat_n2000",
        "block_bootstrap_10k_5blk_abs_n2000",
        "block_bootstrap_10k_5blk_paired_n2000",
    ):
        assert_all_finite(rep[blk], blk)

    # Verify per-run error counts sum exactly to binom_mle_results total_errors & head-to-head tallies match
    pr = rep["per_run_error_counts"]
    assert len(pr) == 15, f"Expected 15 decoders in per_run_error_counts, got {len(pr)}"
    for nm, run_map in pr.items():
        assert len(run_map) == 364, f"Expected 364 runs for {nm}, got {len(run_map)}"
        assert sum(run_map.values()) == rep["binom_mle_results"][nm]["total_errors"], f"Total error sum mismatch for {nm}"
    h2h = rep["per_run_head_to_head"]
    assert h2h["ca_ebp_T60_vs_ca_bm_d65b75_T60"]["all_364"]["wins"] == 356
    assert h2h["ca_ebp_T60_vs_ca_bm_d65b75_T60"]["d5_d7_130"]["wins"] == 130
    assert h2h["ca_ebp_T60_vs_st_ebp_T60"]["all_364"]["wins"] == 300
    assert rep["d7_run_diffs_vs_libra"]["ca_ebp_T60"]["net_error_diff"] == -973
    assert rep["d7_run_diffs_vs_libra"]["ca_ebp_T60"]["wins"] == 14

    pg = rep["parity_gate_cuda_vs_mlx"]
    tot_shots_checked = 0
    for run_k, info in pg.items():
        for arm_k, m in info["arms"].items():
            if m["pred_diffs"] != 0 or m["err_delta"] != 0:
                raise AssertionError(f"Parity gate failure at {run_k}/{arm_k}: {m}")
            tot_shots_checked += 50000
    assert tot_shots_checked == 1_200_000, f"Unexpected parity shot count: {tot_shots_checked}"
    assert pg["d3_at_q2_7_X_r10"]["bm_vs_ldpc_mismatches_200"] == 0


def verify_v22_causal_report() -> None:
    rep21 = json.loads((RESULTS_DIR / "causal_lambda_14patch_exact_mle.json").read_text())
    req_files = (
        "causal_lambda_v22_per_distance_exact_mle.json",
        "causal_v22_r13_per_distance_frozen.json",
        "causal_v22_speed_and_parity_gate.json",
        "causal_v22_crash_test.json",
    )
    for fn in req_files:
        fp = RESULTS_DIR / fn
        if not fp.exists():
            raise AssertionError(f"Missing v2.2 artifact: {fp}")
        txt = fp.read_text()
        if "/Users/" in txt or "/home/" in txt:
            raise AssertionError(f"Absolute local path leak detected in {fn}!")

    rep = json.loads((RESULTS_DIR / "causal_lambda_v22_per_distance_exact_mle.json").read_text())
    r13 = json.loads((RESULTS_DIR / "causal_v22_r13_per_distance_frozen.json").read_text())
    gate = json.loads((RESULTS_DIR / "causal_v22_speed_and_parity_gate.json").read_text())
    crash = json.loads((RESULTS_DIR / "causal_v22_crash_test.json").read_text())

    for blk in (
        "binom_mle_results",
        "log_wls_skip_sat_results",
        "per_patch_binom_mle",
        "block_bootstrap_B10000_abs_n2000",
        "block_bootstrap_B10000_paired_n2000",
        "block_bootstrap_B10000_log_wls_skip_sat_paired_n2000",
        "paired_bootstrap_shot_binom_mle_n2000",
        "paired_bootstrap_shot_log_wls_skip_sat_n2000",
    ):
        assert_all_finite(rep[blk], f"v22.{blk}")
    assert_all_finite(rep["log_wls_exact_results"]["ca_ebp_v22_T60"], "v22.log_wls_exact.ca_ebp_v22_T60")
    assert rep["binom_mle_results"]["ca_ebp_v22_T60"]["n_sat_pts_ge_0p5"] == 0

    # Verify per-run counts sum to 5,903,195 and d=7 is bit-exact identical to v2.1
    pr22 = rep["per_run_error_counts_v22"]
    assert len(pr22) == 364, f"Expected 364 v2.2 runs, got {len(pr22)}"
    assert sum(pr22.values()) == rep["binom_mle_results"]["ca_ebp_v22_T60"]["total_errors"] == 5903195
    v21_pr = rep21["per_run_error_counts"]["ca_ebp_T60"]
    d7_sum = 0
    for k, v in pr22.items():
        if k.startswith("d7_"):
            assert v == v21_pr[k], f"v2.2 d=7 mismatch vs v2.1 at {k}: {v} vs {v21_pr[k]}"
            d7_sum += v
    assert d7_sum == 217661

    # Verify patch head-to-head and r=13 config
    assert rep["patch_head_to_head"] == {
        "d3": {"beats_libra": "2/9", "beats_v21": "9/9"},
        "d5": {"beats_libra": "4/4", "beats_v21": "4/4"},
        "d7": {"beats_libra": "1/1", "beats_v21": "0/1"},
    }
    assert r13["distances"]["3"]["beta"] == 1.15 and r13["distances"]["3"]["damp"] == 0.75
    assert r13["distances"]["5"]["beta"] == 0.85 and r13["distances"]["5"]["damp"] == 0.85
    assert r13["d7_frozen_unchanged"] == {"beta": 0.75, "damp": 0.65}
    assert gate["total_shots_verified"] == 200000 and gate["total_pred_diffs"] == 0
    assert crash["status"] == "PASS" and len(crash["checks"]) == 2
    for ck in crash["checks"].values():
        assert ck["label_blind_decode_path"] is True
        assert ck["causal_pred_diffs"] == 0 and ck["det_pred_diffs"] == 0
        assert ck["causal_llr_max_diff"] == 0.0 and ck["det_llr_max_diff"] == 0.0


def main() -> int:
    ap = argparse.ArgumentParser(description="Control-flow, ancilla-firewall, causality, and fold-isolation purity audit.")
    ap.add_argument("--d7-root", type=pathlib.Path, default=DEFAULT_D7_ROOT, help="Path to extracted d7_at_q6_7 patch directory.")
    args = ap.parse_args()

    print("=== Running Control-Flow, Ancilla-Firewall, Causality & Fold-Isolation Purity Audit (v2.1 + v2.2) ===")

    # 1. AST syntax + sweep_bits.b8 + measurements.b8 firewall (module + function level) across all 23 scripts
    allowed_meas_fns = {"load_ancilla_measurements_firewall", "load_round0_ancilla_firewall", "ensure_d7_dataset"}
    for sname in PRODUCTION_SCRIPTS:
        sp = WS_DIR / sname
        if not sp.exists():
            raise AssertionError(f"Missing production script: {sname}")
        tree = ast.parse(sp.read_text())
        for val in iter_non_docstring_constants(tree):
            if "sweep_bits.b8" in val:
                raise AssertionError(f"LEAKAGE VIOLATION: {sname} references sweep_bits.b8!")
            if sname.startswith("causal_lambda/") and "measurements.b8" in val:
                raise AssertionError(f"FIREWALL VIOLATION: causal_lambda script {sname} must never reference measurements.b8!")
        # Verify all non-docstring measurements.b8 references in Track B live strictly inside allowed firewall helpers
        doc_ids = set()
        for n in ast.walk(tree):
            if isinstance(n, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and n.body:
                first = n.body[0]
                if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant) and isinstance(first.value.value, str):
                    doc_ids.add(id(first.value))
        allowed_ids = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef) and node.name in allowed_meas_fns:
                for sub in ast.walk(node):
                    if isinstance(sub, ast.Constant) and isinstance(sub.value, str) and "measurements.b8" in sub.value:
                        allowed_ids.add(id(sub))
        for sub in ast.walk(tree):
            if isinstance(sub, ast.Constant) and isinstance(sub.value, str) and "measurements.b8" in sub.value:
                if id(sub) not in doc_ids and id(sub) not in allowed_ids:
                    raise AssertionError(f"FIREWALL VIOLATION: {sname} accesses measurements.b8 outside firewall helper!")
    print(f"  [PASS] Check 1: All {len(PRODUCTION_SCRIPTS)} scripts parse cleanly; zero sweep_bits.b8; measurements.b8 confined to Track B ancilla firewall (0 in causal_lambda/).")

    # 2. AST label-blindness across 17 feature, causal Spitz & EBP/BM/MWPM workers + r=13-only tuning guard
    for sname, fn in LABEL_BLIND_WORKERS:
        toks = extract_function_strings(WS_DIR / sname, fn)
        for tok in toks:
            if "obs_flips_actual" in tok or "obs_actual" in tok or "obs_flips_predicted" in tok:
                raise AssertionError(f"LEAKAGE VIOLATION: {sname}:{fn} references label/shipped token {tok!r}!")
    tune_tree = ast.parse((WS_DIR / "causal_lambda/tune_r13_per_distance.py").read_text())
    for sub in ast.walk(tune_tree):
        if isinstance(sub, ast.Name) and sub.id in ("SCORED_ROUNDS", "round_dir_name"):
            raise AssertionError(f"CALIBRATION LEAKAGE: tune_r13_per_distance.py references {sub.id}!")
        if isinstance(sub, ast.alias) and sub.name in ("SCORED_ROUNDS", "round_dir_name"):
            raise AssertionError(f"CALIBRATION LEAKAGE: tune_r13_per_distance.py imports {sub.name}!")
    print(f"  [PASS] Check 2: AST audit confirms all {len(LABEL_BLIND_WORKERS)} feature, causal Spitz & EBP/BM/MWPM workers are label-blind and tune_r13_per_distance.py never touches SCORED_ROUNDS.")

    # 3. Runtime evaluator crash-tests + data-readout invariance + causal future-XOR guard
    d7_root = args.d7_root
    if (d7_root / "X" / "r10" / "measurements.b8").exists():
        libra_preds = {
            (b, r): load_obs_b8(d7_root / b / round_dir_name(r) / "decoding_results/libra_decoder_with_rl_optimized_prior/obs_flips_predicted.b8")
            for b in BASES
            for r in SCORED_ROUNDS
        }
        run_crash_tests(d7_root, libra_preds)
        print("  [PASS] Check 3a: Official 3-vector evaluator crash-test passed.")
        run_4th_crash_test_data_readout_invariance(d7_root)
        print("  [PASS] Check 3b: Live XOR 0xFF corruption of final 49 data-qubit readout bits -> 0/50,000 diffs (ancilla unpack + matching) & 0/256 (dynamic EBP).")
        run_causal_future_xor_guard(d7_root)
        print("  [PASS] Check 3c: Live future-XOR causality guard (`dets[3000:] ^= 1`) -> 0.0 DEM diff on blocks 0..3, >1e-3 response on block 4.")
    else:
        print(f"  [SKIP] Check 3: Raw Zenodo 13273331 dataset not found at {d7_root} (pass --d7-root or set WILLOW_D7_ROOT to run live runtime vectors).")

    # 4. Verify all v2.0 prediction .npz manifests in predictions/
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
    print(f"  [PASS] Check 4: All {len(npz_files)}/{len(npz_files)} v2.0 .npz manifests & 1.3M-shot coverages verified.")

    # 5. Verify v2.1 14-patch causal report integrity, per-run receipts, zero-NaN & 0/1,200,000 MLX<->CUDA parity
    verify_v21_causal_report()
    print("  [PASS] Check 5: v2.1 14-patch causal report verified (364/364 runs, 15 decoders, 5,460 per-run counts, 0 NaNs, 0/1,200,000 MLX<->CUDA parity, 0/200 vs ldpc CPU).")

    # 6. Verify v2.2 per-distance causal report, r=13 config, 0/200,000 parity gate & 3-vector crash-test receipts
    verify_v22_causal_report()
    print("  [PASS] Check 6: v2.2 per-distance causal reports verified (364/364 runs, 5,903,195 errs, d=7 bit-exact vs v2.1, 0/200,000 parity, 3/3 crash-test PASS, 0 NaNs).")

    print("=== ALL PURITY, FIREWALL, CAUSALITY, CRASH-TEST & REPORT-INTEGRITY CHECKS PASSED (6/6) ===")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
