#!/usr/bin/env python3
"""
Willow v2.2 Per-Distance r=13-Calibrated Causal Single-Pass EBP Runner (`d=3, 5, 7`; 18.2M Shots).

Reproduces:
  1. `--crash-test`  : 3-vector verification (static AST Label-Blind-Decode check, runtime Causal-Leakage
                       future-syndrome bit-flip invariance on past blocks, and runtime Determinism).
  2. `--parity-gate` : 4-run (`200,000`-shot) bit-exact prediction parity check (`0 / 200,000` diffs)
                       between the fast `M=1` engine and `v2.1` checkpoints at `(beta=0.75, damp=0.65)`.
  3. Default run     : Full `338`-run (`d=3, 5`) single-arm causal `EBP (T=60)` production using the
                       frozen `r=13` per-distance `(beta_d, damp_d)` configuration (`d=3: 1.15/0.75`,
                       `d=5: 0.85/0.85`), reusing `d=7` (`0.75/0.65`) read-only from `v2.1` (or decoding
                       locally if `--v21-ckpt-dir` is absent), exporting a manifest-verified `364/364`
                       archive, and computing exact Binomial MLE + Nature-2025 `log-WLS` + `B=10,000`
                       5-block and shot-level paired bootstrap reports matching the canonical JSON schema.

Strict boundaries: zero scored-shot labels, zero future shots, zero `measurements.b8` or `sweep_bits.b8`,
zero neural stacking; `v2.1` (`0.75, 0.65` global) remains required for matched EBP-vs-BM head-to-head.
"""
from __future__ import annotations

import argparse
import ast
import gc
import json
import math
import os
import pathlib
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from typing import Dict, Tuple

for _k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_k] = "1"

import numpy as np
import stim

PKG_DIR = pathlib.Path(__file__).resolve().parents[1]
if str(PKG_DIR) not in sys.path:
    sys.path.insert(0, str(PKG_DIR))

from eval_willow_d7 import BASES, SCORED_ROUNDS, fit_basis_eps, load_obs_b8, round_dir_name
from causal_lambda.causal_spitz import VectorizedSpitzFitter, build_causal_dem_schedule, extract_circuit_det_ts
from causal_lambda.eval_causal_exact_mle import (
    compute_lambda_batch,
    fit_binom_mle_batch,
    fit_log_wls_skip_sat,
    fit_log_wls_skip_sat_batch,
)
from causal_lambda.eval_willow_lambda import compute_lambda_fit, verify_v21_manifest
from causal_lambda.fast_m1_engine import create_fast_ebp_runner, get_macos_thermal_state


def _thermal_pause() -> int:
    ts = get_macos_thermal_state()
    if ts >= 2:
        while ts >= 2:
            print(f"[THERMAL GUARD] thermalState={ts} (>=Serious) — pausing 90s...", flush=True)
            time.sleep(90.0)
            ts = get_macos_thermal_state()
        print(f"[THERMAL GUARD] Resumed at thermalState={ts}", flush=True)
    elif ts == 1:
        time.sleep(1.5)
    elif ts == 0:
        time.sleep(0.2)
    return ts


def decode_causal_single_arm(
    ex: ProcessPoolExecutor,
    workers: int,
    data_root: pathlib.Path,
    pn: str,
    d: int,
    b: str,
    r: int,
    beta: float,
    damp: float,
    sp: dict,
    backend: str = "auto",
    vram_gb: float = 3.0,
) -> Tuple[np.ndarray, float, str]:
    """Strictly label-blind, causal past-only single-arm EBP decoder for one `(patch, basis, r)` run."""
    t0 = time.perf_counter()
    rp = data_root / pn / b / round_dir_name(r)
    V = (d * d - 1) * r
    rb = (V + 7) // 8
    dem_rl = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
    det_ts, n_st = extract_circuit_det_ts(circ, r, expected_d=d, dem_check=dem_rl)
    assert n_st == d * d - 1
    det_p = rp / "detection_events.b8"
    n_shots = det_p.stat().st_size // rb
    assert n_shots * rb == det_p.stat().st_size
    dets = np.unpackbits(
        np.memmap(det_p, dtype=np.uint8, mode="r", shape=(n_shots, rb)).copy(),
        axis=1, bitorder="little",
    )[:, :V]

    runner = create_fast_ebp_runner(dem_rl, backend=backend, n_iters=60, eval_every=6)
    so = dets[:, runner.obs_dets]
    vf = VectorizedSpitzFitter(dem_rl, det_ts, r)
    sched = build_causal_dem_schedule(
        vf, dets,
        block_size=int(sp["block_size"]), mode=sp["mode"], window_size=int(sp["window_size"]),
        ema_halflife=float(sp["ema_halflife"]), jump_reset_thresh=float(sp["jump_reset_thresh"]),
        prior_frames=float(sp["prior_frames"]), scale_34_power=float(sp["scale_34_power"]),
        ipf_iters=int(sp["ipf_iters"]), signed_den=bool(sp["signed_den"]), return_dems=False,
    )
    preds = np.zeros(n_shots, dtype=np.uint8)
    for s0, s1, _, probs_k in sched:
        llr_k = runner.ebp_llr(None if s0 == 0 else probs_k)
        W_k = runner.run_ebp(dets[s0:s1], llr_k, damp=damp, prior_scale=beta, vram_gb=vram_gb)
        preds[s0:s1] = runner.decode_mwpm_pool(ex, workers, so[s0:s1], W_k)
    bname = runner.backend_name
    runner.clear_cache()
    del dets, runner, vf, sched
    gc.collect()
    return preds, time.perf_counter() - t0, bname


def run_v22_crash_test(data_root: pathlib.Path, sp: dict, cfg_by_d: dict, backend: str, out_path: pathlib.Path) -> dict:
    """3-vector check: static AST Label-Blind-Decode, runtime Causal-Leakage future mutation, and Determinism."""
    # Vector 1 (static AST): positive allow-list verification of decode_causal_single_arm input files & names
    src = pathlib.Path(__file__).read_text()
    tree = ast.parse(src)
    fn_node = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == "decode_causal_single_arm")
    allowed_data_exts = ("detection_events.b8", "circuit_ideal.stim", "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
    for sub in ast.walk(fn_node):
        if isinstance(sub, ast.Constant) and isinstance(sub.value, str):
            val = sub.value
            if any(ext in val for ext in (".b8", ".stim", ".dem")) and val not in allowed_data_exts:
                raise AssertionError(f"Label-Blind-Decode FAIL: decode_causal_single_arm references non-whitelisted data file {val!r}")
            if "obs_flips" in val or "obs_actual" in val:
                raise AssertionError(f"Label-Blind-Decode FAIL: decode_causal_single_arm references label token {val!r}")
        elif isinstance(sub, ast.Name) and ("obs_flips" in sub.id or "obs_actual" in sub.id):
            raise AssertionError(f"Label-Blind-Decode FAIL: decode_causal_single_arm references label variable {sub.id!r}")

    def _slice(runner, ex, workers, dets, vf, beta, damp, stop_at_shot: int):
        sched = build_causal_dem_schedule(
            vf, dets,
            block_size=int(sp["block_size"]), mode=sp["mode"], window_size=int(sp["window_size"]),
            ema_halflife=float(sp["ema_halflife"]), jump_reset_thresh=float(sp["jump_reset_thresh"]),
            prior_frames=float(sp["prior_frames"]), scale_34_power=float(sp["scale_34_power"]),
            ipf_iters=int(sp["ipf_iters"]), signed_den=bool(sp["signed_den"]), return_dems=False,
        )
        so = dets[:, runner.obs_dets]
        llrs, ws, ps = [], [], []
        for s0, s1, _, probs_k in sched:
            if s0 >= stop_at_shot:
                break
            e1 = min(s1, stop_at_shot)
            llr_k = runner.ebp_llr(None if s0 == 0 else probs_k)
            W_k = runner.run_ebp(dets[s0:e1], llr_k, damp=damp, prior_scale=beta, vram_gb=2.0)
            p_k = runner.decode_mwpm_pool(ex, workers, so[s0:e1], W_k)
            llrs.append(np.array(llr_k, copy=True))
            ws.append(W_k)
            ps.append(p_k)
        return llrs, ws, ps

    t_cut, n_test, workers = 2000, 4000, 4
    checks = {}
    with ProcessPoolExecutor(max_workers=workers) as ex:
        for pn, d, b, r in (("d3_at_q8_9", 3, "X", 30), ("d5_at_q8_7", 5, "Z", 30)):
            beta, damp = cfg_by_d[d]
            rp = data_root / pn / b / round_dir_name(r)
            V = (d * d - 1) * r
            rb = (V + 7) // 8
            dem_rl = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
            circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
            det_ts, _ = extract_circuit_det_ts(circ, r, expected_d=d, dem_check=dem_rl)
            det_p = rp / "detection_events.b8"
            n_tot_sh = det_p.stat().st_size // rb
            assert n_tot_sh * rb == det_p.stat().st_size and n_test <= n_tot_sh
            dets_orig = np.unpackbits(
                np.memmap(det_p, dtype=np.uint8, mode="r", shape=(n_tot_sh, rb))[:n_test].copy(),
                axis=1, bitorder="little",
            )[:, :V]
            dets_mut = dets_orig.copy()
            rng = np.random.default_rng(1337 + d)
            dets_mut[t_cut:] ^= rng.integers(0, 2, size=dets_mut[t_cut:].shape, dtype=np.uint8)
            runner = create_fast_ebp_runner(dem_rl, backend=backend, n_iters=60, eval_every=6)
            vf = VectorizedSpitzFitter(dem_rl, det_ts, r)

            la, wa, pa = _slice(runner, ex, workers, dets_orig, vf, beta, damp, t_cut)
            lb, wb, pb = _slice(runner, ex, workers, dets_mut, vf, beta, damp, t_cut)
            lc, wc, pc = _slice(runner, ex, workers, dets_orig, vf, beta, damp, t_cut)

            d_llr_mut = max(float(np.max(np.abs(x - y))) for x, y in zip(la, lb))
            d_w_mut = max(float(np.max(np.abs(x.astype(np.float32) - y.astype(np.float32)))) for x, y in zip(wa, wb))
            d_p_mut = sum(int((x != y).sum()) for x, y in zip(pa, pb))
            assert d_llr_mut == 0.0 and d_w_mut == 0.0 and d_p_mut == 0, f"CAUSAL LEAKAGE on {pn}!"

            d_llr_det = max(float(np.max(np.abs(x - y))) for x, y in zip(la, lc))
            d_w_det = max(float(np.max(np.abs(x.astype(np.float32) - y.astype(np.float32)))) for x, y in zip(wa, wc))
            d_p_det = sum(int((x != y).sum()) for x, y in zip(pa, pc))
            assert d_llr_det == 0.0 and d_w_det == 0.0 and d_p_det == 0, f"NON-DETERMINISM on {pn}!"

            blk_shift = float(np.max(np.abs(la[1] - la[0])))
            assert blk_shift > 0.0
            lm_full, _, _ = _slice(runner, ex, workers, dets_mut, vf, beta, damp, 4000)
            lo_full, _, _ = _slice(runner, ex, workers, dets_orig, vf, beta, damp, 4000)
            fut_shift = float(np.max(np.abs(lo_full[3] - lm_full[3])))
            assert fut_shift > 0.0
            runner.clear_cache()

            checks[f"{pn}_{b}_r{r}"] = {
                "beta": beta, "damp": damp, "t_cut": t_cut,
                "label_blind_decode_path": True,
                "causal_llr_max_diff": d_llr_mut, "causal_W_max_diff": d_w_mut, "causal_pred_diffs": d_p_mut,
                "det_llr_max_diff": d_llr_det, "det_W_max_diff": d_w_det, "det_pred_diffs": d_p_det,
                "non_trivial_block0_to_block1_llr_shift": round(blk_shift, 6),
                "future_block3_llr_shift_under_mutation": round(fut_shift, 6),
            }
            print(f"[CRASH-TEST PASS] {pn} {b}/r{r}: Label-Blind-AST=OK | Causal=0 | Det=0 | b0->b1={blk_shift:.4f} | mut_b3={fut_shift:.4f}", flush=True)

    doc = {
        "schema": "willow.v2.2.crash_test.1",
        "note": "3-vector verification: static AST Label-Blind-Decode check, runtime Causal-Leakage future mutation, and Determinism.",
        "status": "PASS",
        "vectors": ["Label-Blind-Decode-AST", "Causal-Leakage", "Determinism"],
        "checks": checks,
    }
    out_path.write_text(json.dumps(doc, indent=2) + "\n")
    return doc


def run_v22_parity_gate(
    data_root: pathlib.Path, v21_ckpt_dir: pathlib.Path, sp: dict, backend: str, workers: int, out_path: pathlib.Path
) -> dict:
    """Bit-exact 200,000-shot parity check against v2.1 checkpoints at (beta=0.75, damp=0.65)."""
    gate_runs = [("d3_at_q8_9", 3, "X", 30), ("d3_at_q8_9", 3, "Z", 210), ("d5_at_q8_7", 5, "X", 30), ("d5_at_q8_7", 5, "Z", 210)]
    runs_out = {}
    tot_shots = tot_diffs = 0
    tot_fast = tot_ref = 0.0
    with ProcessPoolExecutor(max_workers=workers) as ex:
        for pn, d, b, r in gate_runs:
            pr, wall_fast, _ = decode_causal_single_arm(ex, workers, data_root, pn, d, b, r, 0.75, 0.65, sp, backend=backend)
            with np.load(v21_ckpt_dir / f"{pn}_{b}_r{r}.npz", allow_pickle=False) as ref_z:
                ref_p = ref_z["ca_ebp_T60"].astype(np.uint8) & 1
                ref_meta = json.loads(str(ref_z["meta_json"].item()))
            diff = int((pr != ref_p).sum())
            ref_wall = float(ref_meta["wall_s"])
            assert diff == 0, f"PARITY GATE FAIL on {pn}/{b}/r{r}: diffs={diff}"
            runs_out[f"{pn}_{b}_r{r}"] = {
                "n_shots": int(pr.size), "pred_diffs": diff,
                "fast_wall_s": round(wall_fast, 2), "v21_ref_wall_s": ref_wall,
                "v21_ref_backend": ref_meta.get("backend", "mlx_fp32"),
                "speedup_x": round(ref_wall / max(1e-6, wall_fast), 2),
            }
            tot_shots += int(pr.size); tot_diffs += diff
            tot_fast += wall_fast; tot_ref += ref_wall
            print(f"[PARITY PASS] {pn} {b}/r{r}: 0/{pr.size} diffs | fast={wall_fast:.1f}s vs v2.1={ref_wall:.1f}s", flush=True)

    d5_fast = runs_out["d5_at_q8_7_X_r30"]["fast_wall_s"] + runs_out["d5_at_q8_7_Z_r210"]["fast_wall_s"]
    d5_ref = runs_out["d5_at_q8_7_X_r30"]["v21_ref_wall_s"] + runs_out["d5_at_q8_7_Z_r210"]["v21_ref_wall_s"]
    doc = {
        "schema": "willow.v2.2.speed_and_parity_gate.1",
        "note": "Bit-exact parity gate (0/200,000 prediction diffs vs v2.1 checkpoints) and end-to-end pipeline wall-time comparison (M=1 single-arm vs v2.1 12-arm sweep; not an algorithmic EBP speedup).",
        "total_shots_verified": tot_shots, "total_pred_diffs": tot_diffs,
        "total_fast_wall_s": round(tot_fast, 2), "total_v21_ref_wall_s": round(tot_ref, 2),
        "aggregate_speedup_x": round(tot_ref / max(1e-6, tot_fast), 2),
        ("same_hardware_d5_mlx_ratio_x" if backend == "mlx" else "d5_wall_ratio_x"): round(d5_ref / max(1e-6, d5_fast), 2),
        "workers": workers, "eval_every": 6, "runs": runs_out,
    }
    out_path.write_text(json.dumps(doc, indent=2) + "\n")
    return doc


def evaluate_v22_suite(
    data_root: pathlib.Path,
    v21_ckpt_dir: pathlib.Path,
    preds_v22: Dict[Tuple[str, str, int], np.ndarray],
    patch_map: Dict[int, list[str]],
    cfg_by_d: dict,
    manifest: dict,
    total_wall_s: float,
    out_path: pathlib.Path,
) -> dict:
    """Compute Binomial MLE, exact Nature-2025 log-WLS, and B=10,000 5-block & shot-level paired bootstrap."""
    has_v21 = all(
        (v21_ckpt_dir / f"{pn}_{b}_r{r}.npz").exists()
        for d in (3, 5, 7) for pn in patch_map[d] for b in BASES for r in SCORED_ROUNDS
    )
    v21_arm_map = {
        "v21_ca_ebp_T60": "ca_ebp_T60", "v21_st_ebp_T60": "st_ebp_T60",
        "v21_ca_bm_d65b75_T60": "ca_bm_d65b75_T60", "v21_ca_bm20": "ca_bm20", "v21_ca_corr": "ca_corr",
    }
    names = ["ca_ebp_v22_T60"] + (list(v21_arm_map.keys()) if has_v21 else []) + ["shipped_libra", "shipped_harmony", "shipped_corr"]
    y_map, preds, k_counts = {}, {nm: {} for nm in names}, {nm: {} for nm in names}
    n_tot = np.full(len(SCORED_ROUNDS), 50000.0, dtype=np.float64)
    for d in (3, 5, 7):
        for pn in patch_map[d]:
            for b in BASES:
                for r in SCORED_ROUNDS:
                    rp = data_root / pn / b / round_dir_name(r)
                    y = load_obs_b8(rp / "obs_flips_actual.b8")
                    y_map[(pn, b, r)] = y
                    preds["ca_ebp_v22_T60"][(pn, b, r)] = preds_v22[(pn, b, r)]
                    k_counts["ca_ebp_v22_T60"][(pn, b, r)] = int((preds_v22[(pn, b, r)] != y).sum())
                    if has_v21:
                        with np.load(v21_ckpt_dir / f"{pn}_{b}_r{r}.npz", allow_pickle=False) as cd:
                            for nk, ok in v21_arm_map.items():
                                arr = cd[ok].astype(np.uint8) & 1
                                preds[nk][(pn, b, r)] = arr
                                k_counts[nk][(pn, b, r)] = int((arr != y).sum())
                    for sk, sdir in (
                        ("shipped_libra", "libra_decoder_with_rl_optimized_prior"),
                        ("shipped_harmony", "harmony_decoder_with_rl_optimized_prior"),
                        ("shipped_corr", "correlated_matching_decoder_with_rl_optimized_prior"),
                    ):
                        arr = load_obs_b8(rp / "decoding_results" / sdir / "obs_flips_predicted.b8")
                        preds[sk][(pn, b, r)] = arr
                        k_counts[sk][(pn, b, r)] = int((arr != y).sum())

    mle_res, exact_wls_res, skip_sat_res, per_patch_mle = {}, {}, {}, {}
    for nm in names:
        e_d_m, s_d_m, e_d_s, s_d_s, e_d_x, s_d_x = {}, {}, {}, {}, {}, {}
        bx_d, sx_d, bz_d, sz_d = {}, {}, {}, {}
        sat_pts, any_inv, pp_m = 0, False, {}
        for d, pnames in sorted(patch_map.items()):
            pe_m, ps_m, pe_s, ps_s, pe_x, ps_x, px_l, sx_l, pz_l, sz_l = ([] for _ in range(10))
            for pn in pnames:
                fbm, fbs, fbx = {}, {}, {}
                tot_e = 0
                for b in BASES:
                    ks = np.array([k_counts[nm][(pn, b, r)] for r in SCORED_ROUNDS], dtype=np.float64)
                    tot_e += int(ks.sum())
                    em, sm, _ = fit_binom_mle_batch(ks, n_tot)
                    fbm[b] = (float(em[0]), float(sm[0]))
                    es, ss, nd = fit_log_wls_skip_sat(ks, n_tot)
                    fbs[b] = (es, ss)
                    sat_pts += nd
                    fx = fit_basis_eps(SCORED_ROUNDS, ks.tolist(), n_tot.tolist(), weighted=True)
                    fbx[b] = (fx["eps"], fx["se"])
                    if fx["valid"] == 0.0:
                        any_inv = True
                ex_m, sx_m = fbm["X"]; ez_m, sz_m = fbm["Z"]
                ep_m = 0.5 * (ex_m + ez_m); sp_m = 0.5 * math.hypot(sx_m, sz_m)
                pp_m[pn] = {"d": d, "eps": ep_m, "se": sp_m, "eps_X": ex_m, "eps_Z": ez_m, "total_errors": tot_e}
                pe_m.append(ep_m); ps_m.append(sp_m)
                px_l.append(ex_m); sx_l.append(sx_m); pz_l.append(ez_m); sz_l.append(sz_m)
                pe_s.append(0.5 * (fbs["X"][0] + fbs["Z"][0])); ps_s.append(0.5 * math.hypot(fbs["X"][1], fbs["Z"][1]))
                pe_x.append(0.5 * (fbx["X"][0] + fbx["Z"][0])); ps_x.append(0.5 * math.hypot(fbx["X"][1], fbx["Z"][1]))
            e_d_m[d] = float(np.mean(pe_m)); s_d_m[d] = float(math.sqrt(sum(s * s for s in ps_m)) / len(ps_m))
            e_d_s[d] = float(np.mean(pe_s)); s_d_s[d] = float(math.sqrt(sum(s * s for s in ps_s)) / len(ps_s))
            e_d_x[d] = float(np.mean(pe_x)); s_d_x[d] = float(math.sqrt(sum(s * s for s in ps_x)) / len(ps_x))
            bx_d[d] = float(np.mean(px_l)); sx_d[d] = float(math.sqrt(sum(s * s for s in sx_l)) / len(sx_l))
            bz_d[d] = float(np.mean(pz_l)); sz_d[d] = float(math.sqrt(sum(s * s for s in sz_l)) / len(sz_l))
        mle_res[nm] = {
            **compute_lambda_fit(e_d_m, s_d_m),
            "se_3": s_d_m[3], "se_5": s_d_m[5], "se_7": s_d_m[7],
            "lambda_unweighted_loglin": compute_lambda_fit(e_d_m, None)["lambda_fit"],
            "basis_X": compute_lambda_fit(bx_d, sx_d),
            "basis_Z": compute_lambda_fit(bz_d, sz_d),
            "n_sat_pts_ge_0p5": sat_pts,
            "total_errors": int(sum(v["total_errors"] for v in pp_m.values())),
        }
        skip_sat_res[nm] = {**compute_lambda_fit(e_d_s, s_d_s), "n_sat_pts_dropped": sat_pts}
        exact_wls_res[nm] = None if any_inv else compute_lambda_fit(e_d_x, s_d_x)
        per_patch_mle[nm] = pp_m

    # B=10,000 5-block paired & absolute bootstrap (n_boot=2000)
    n_boot, B_BLK, N_BLK = 2000, 10000, 5
    rng_blk = np.random.default_rng(20261288)
    draw_idx = {(pn, b, ri): rng_blk.integers(0, N_BLK, size=(n_boot, N_BLK)) for d in (3, 5, 7) for pn in patch_map[d] for b in BASES for ri in range(len(SCORED_ROUNDS))}
    blk_ed, blk_l35, blk_l57, blk_lfit, blk_sk_ed, blk_sk_l57, blk_sk_lfit = {}, {}, {}, {}, {}, {}, {}
    for nm in names:
        ed, sd, ed_s, sd_s = {}, {}, {}, {}
        for d, pnames in sorted(patch_map.items()):
            pl, psl, pls, psls = [], [], [], []
            for pn in pnames:
                eb = np.zeros(n_boot); vb = np.zeros(n_boot); ebs = np.zeros(n_boot); vbs = np.zeros(n_boot)
                for b in BASES:
                    mat = np.empty((N_BLK, len(SCORED_ROUNDS)), dtype=np.float64)
                    for ri, r in enumerate(SCORED_ROUNDS):
                        mat[:, ri] = (preds[nm][(pn, b, r)] != y_map[(pn, b, r)]).reshape(N_BLK, B_BLK).sum(axis=1)
                    ks = np.empty((n_boot, len(SCORED_ROUNDS)), dtype=np.float64)
                    for ri in range(len(SCORED_ROUNDS)):
                        ks[:, ri] = mat[draw_idx[(pn, b, ri)], ri].sum(axis=1)
                    er, sr, _ = fit_binom_mle_batch(ks, n_tot, n_iter=8)
                    eb += 0.5 * er; vb += 0.25 * sr * sr
                    ers, srs = fit_log_wls_skip_sat_batch(ks, n_tot)
                    ebs += 0.5 * ers; vbs += 0.25 * srs * srs
                pl.append(eb); psl.append(vb); pls.append(ebs); psls.append(vbs)
            ed[d] = np.mean(pl, axis=0); sd[d] = np.sqrt(np.sum(psl, axis=0)) / len(pnames)
            ed_s[d] = np.mean(pls, axis=0); sd_s[d] = np.sqrt(np.sum(psls, axis=0)) / len(pnames)
        blk_ed[nm] = ed; blk_sk_ed[nm] = ed_s
        blk_l35[nm], blk_l57[nm], blk_lfit[nm] = compute_lambda_batch(ed[3], ed[5], ed[7], sd[3], sd[5], sd[7])
        _, blk_sk_l57[nm], blk_sk_lfit[nm] = compute_lambda_batch(ed_s[3], ed_s[5], ed_s[7], sd_s[3], sd_s[5], sd_s[7])

    def _ci(arr):
        return [float(np.percentile(arr, 2.5)), float(np.percentile(arr, 97.5))]

    def _stat_e(arr):
        return {"mean": float(arr.mean()), "ci95": _ci(arr), "p_a_worse": float(np.mean(arr >= 0))}

    def _stat_l(arr):
        return {"mean": float(arr.mean()), "ci95": _ci(arr), "p_a_lower": float(np.mean(arr <= 0))}

    blk_abs = {
        nm: {
            "eps_3_ci95": _ci(blk_ed[nm][3]), "eps_5_ci95": _ci(blk_ed[nm][5]), "eps_7_ci95": _ci(blk_ed[nm][7]),
            "lambda_3_5_ci95": _ci(blk_l35[nm]), "lambda_5_7_ci95": _ci(blk_l57[nm]), "lambda_fit_ci95": _ci(blk_lfit[nm]),
        }
        for nm in names
    }
    blk_pairs, skip_pairs = {}, {}
    for bn in [nm for nm in names if nm != "ca_ebp_v22_T60"]:
        a = "ca_ebp_v22_T60"
        blk_pairs[f"{a}_vs_{bn}"] = {
            "delta_eps_3": _stat_e(blk_ed[a][3] - blk_ed[bn][3]),
            "delta_eps_5": _stat_e(blk_ed[a][5] - blk_ed[bn][5]),
            "delta_eps_7": _stat_e(blk_ed[a][7] - blk_ed[bn][7]),
            "delta_lambda_3_5": _stat_l(blk_l35[a] - blk_l35[bn]),
            "delta_lambda_5_7": _stat_l(blk_l57[a] - blk_l57[bn]),
            "delta_lambda_fit": _stat_l(blk_lfit[a] - blk_lfit[bn]),
        }
        skip_pairs[f"{a}_vs_{bn}"] = {
            "delta_eps_3": _stat_e(blk_sk_ed[a][3] - blk_sk_ed[bn][3]),
            "delta_eps_5": _stat_e(blk_sk_ed[a][5] - blk_sk_ed[bn][5]),
            "delta_eps_7": _stat_e(blk_sk_ed[a][7] - blk_sk_ed[bn][7]),
            "delta_lambda_5_7": _stat_l(blk_sk_l57[a] - blk_sk_l57[bn]),
            "delta_lambda_fit": _stat_l(blk_sk_lfit[a] - blk_sk_lfit[bn]),
        }

    # Exact 4-cell multinomial shot-level paired bootstrap (n_boot=2000)
    rng_shot = np.random.default_rng(20261289)
    shot_targets = [nm for nm in ("v21_ca_ebp_T60", "shipped_libra", "v21_st_ebp_T60", "v21_ca_bm_d65b75_T60") if nm in names]
    shot_mle_pairs, shot_wls_pairs = {}, {}
    for bn in shot_targets:
        a = "ca_ebp_v22_T60"
        ed_am, sd_am, ed_bm, sd_bm, ed_aw, sd_aw, ed_bw, sd_bw = ({} for _ in range(8))
        for d, pnames in sorted(patch_map.items()):
            pam, vam, pbm, vbm, paw, vaw, pbw, vbw = ([] for _ in range(8))
            for pn in pnames:
                eam = np.zeros(n_boot); eav = np.zeros(n_boot); ebm = np.zeros(n_boot); ebv = np.zeros(n_boot)
                eaw = np.zeros(n_boot); eawv = np.zeros(n_boot); ebw = np.zeros(n_boot); ebwv = np.zeros(n_boot)
                for b in BASES:
                    ka = np.empty((n_boot, len(SCORED_ROUNDS)), dtype=np.float64)
                    kb = np.empty((n_boot, len(SCORED_ROUNDS)), dtype=np.float64)
                    for ri, r in enumerate(SCORED_ROUNDS):
                        y = y_map[(pn, b, r)]
                        ea = preds[a][(pn, b, r)] != y; eb = preds[bn][(pn, b, r)] != y
                        probs = np.array([np.sum((~ea) & (~eb)), np.sum(ea & (~eb)), np.sum((~ea) & eb), np.sum(ea & eb)], dtype=np.float64) / float(y.size)
                        dr = rng_shot.multinomial(y.size, probs, size=n_boot)
                        ka[:, ri] = dr[:, 1] + dr[:, 3]; kb[:, ri] = dr[:, 2] + dr[:, 3]
                    ra, sa, _ = fit_binom_mle_batch(ka, n_tot, n_iter=8); rb_, sb, _ = fit_binom_mle_batch(kb, n_tot, n_iter=8)
                    eam += 0.5 * ra; eav += 0.25 * sa * sa; ebm += 0.5 * rb_; ebv += 0.25 * sb * sb
                    raw, saw = fit_log_wls_skip_sat_batch(ka, n_tot); rbw, sbw = fit_log_wls_skip_sat_batch(kb, n_tot)
                    eaw += 0.5 * raw; eawv += 0.25 * saw * saw; ebw += 0.5 * rbw; ebwv += 0.25 * sbw * sbw
                pam.append(eam); vam.append(eav); pbm.append(ebm); vbm.append(ebv)
                paw.append(eaw); vaw.append(eawv); pbw.append(ebw); vbw.append(ebwv)
            ed_am[d] = np.mean(pam, axis=0); sd_am[d] = np.sqrt(np.sum(vam, axis=0)) / len(pnames)
            ed_bm[d] = np.mean(pbm, axis=0); sd_bm[d] = np.sqrt(np.sum(vbm, axis=0)) / len(pnames)
            ed_aw[d] = np.mean(paw, axis=0); sd_aw[d] = np.sqrt(np.sum(vaw, axis=0)) / len(pnames)
            ed_bw[d] = np.mean(pbw, axis=0); sd_bw[d] = np.sqrt(np.sum(vbw, axis=0)) / len(pnames)
        la35, la57, laf = compute_lambda_batch(ed_am[3], ed_am[5], ed_am[7], sd_am[3], sd_am[5], sd_am[7])
        lb35, lb57, lbf = compute_lambda_batch(ed_bm[3], ed_bm[5], ed_bm[7], sd_bm[3], sd_bm[5], sd_bm[7])
        wa35, wa57, waf = compute_lambda_batch(ed_aw[3], ed_aw[5], ed_aw[7], sd_aw[3], sd_aw[5], sd_aw[7])
        wb35, wb57, wbf = compute_lambda_batch(ed_bw[3], ed_bw[5], ed_bw[7], sd_bw[3], sd_bw[5], sd_bw[7])
        shot_mle_pairs[f"{a}_vs_{bn}"] = {
            "delta_eps_3": _stat_e(ed_am[3] - ed_bm[3]), "delta_eps_5": _stat_e(ed_am[5] - ed_bm[5]), "delta_eps_7": _stat_e(ed_am[7] - ed_bm[7]),
            "delta_lambda_3_5": _stat_l(la35 - lb35), "delta_lambda_5_7": _stat_l(la57 - lb57), "delta_lambda_fit": _stat_l(laf - lbf),
        }
        shot_wls_pairs[f"{a}_vs_{bn}"] = {
            "delta_eps_3": _stat_e(ed_aw[3] - ed_bw[3]), "delta_eps_5": _stat_e(ed_aw[5] - ed_bw[5]), "delta_eps_7": _stat_e(ed_aw[7] - ed_bw[7]),
            "delta_lambda_3_5": _stat_l(wa35 - wb35), "delta_lambda_5_7": _stat_l(wa57 - wb57), "delta_lambda_fit": _stat_l(waf - wbf),
        }

    h2h, per_dist_err = {}, {}
    for d in (3, 5, 7):
        pns = patch_map[d]
        w_lib = sum(1 for pn in pns if per_patch_mle["ca_ebp_v22_T60"][pn]["eps"] < per_patch_mle["shipped_libra"][pn]["eps"])
        entry = {"beats_libra": f"{w_lib}/{len(pns)}"}
        d_v22 = sum(k_counts["ca_ebp_v22_T60"][(pn, b, r)] for pn in pns for b in BASES for r in SCORED_ROUNDS)
        d_lib = sum(k_counts["shipped_libra"][(pn, b, r)] for pn in pns for b in BASES for r in SCORED_ROUNDS)
        d_err = {
            "v22_errors": d_v22, "delta_vs_libra": d_v22 - d_lib,
            "runs_won_vs_libra": sum(1 for pn in pns for b in BASES for r in SCORED_ROUNDS if k_counts["ca_ebp_v22_T60"][(pn, b, r)] < k_counts["shipped_libra"][(pn, b, r)]),
            "total_runs": len(pns) * len(BASES) * len(SCORED_ROUNDS),
        }
        if has_v21:
            w_v21 = sum(1 for pn in pns if per_patch_mle["ca_ebp_v22_T60"][pn]["eps"] < per_patch_mle["v21_ca_ebp_T60"][pn]["eps"])
            entry["beats_v21"] = f"{w_v21}/{len(pns)}"
            d_v21 = sum(k_counts["v21_ca_ebp_T60"][(pn, b, r)] for pn in pns for b in BASES for r in SCORED_ROUNDS)
            d_err["delta_vs_v21"] = d_v22 - d_v21
            d_err["runs_won_vs_v21"] = sum(1 for pn in pns for b in BASES for r in SCORED_ROUNDS if k_counts["ca_ebp_v22_T60"][(pn, b, r)] < k_counts["v21_ca_ebp_T60"][(pn, b, r)])
        h2h[f"d{d}"] = entry
        per_dist_err[f"d{d}"] = d_err

    d5_diffs = sorted((k_counts["ca_ebp_v22_T60"][(pn, b, r)] - k_counts["shipped_libra"][(pn, b, r)], f"{pn}/{b}/r{r}") for pn in patch_map[5] for b in BASES for r in SCORED_ROUNDS)
    rep = {
        "schema": "willow.v2.2.causal_lambda_per_distance.exact_mle.1",
        "per_distance_config": {str(d): {"beta": cfg_by_d[d][0], "damp": cfg_by_d[d][1]} for d in (3, 5, 7)},
        "manifest": manifest,
        "patch_head_to_head": h2h,
        "per_distance_error_summary": per_dist_err,
        "d5_run_diffs_vs_libra_extremes": {
            "top_6_gains": [{"run": rk, "delta_errors": int(dv)} for dv, rk in d5_diffs[:6]],
            "worst_5_losses": [{"run": rk, "delta_errors": int(dv)} for dv, rk in d5_diffs[-5:]],
        },
        "binom_mle_results": mle_res,
        "log_wls_exact_results": exact_wls_res,
        "log_wls_skip_sat_results": skip_sat_res,
        "per_patch_binom_mle": per_patch_mle,
        "per_run_error_counts_v22": {f"{pn}/{b}/r{r}": k_counts["ca_ebp_v22_T60"][(pn, b, r)] for d in (3, 5, 7) for pn in patch_map[d] for b in BASES for r in SCORED_ROUNDS},
        "block_bootstrap_B10000_abs_n2000": blk_abs,
        "block_bootstrap_B10000_paired_n2000": blk_pairs,
        "block_bootstrap_B10000_log_wls_skip_sat_paired_n2000": skip_pairs,
        "paired_bootstrap_shot_binom_mle_n2000": shot_mle_pairs,
        "paired_bootstrap_shot_log_wls_skip_sat_n2000": shot_wls_pairs,
        "total_wall_s_production": round(total_wall_s, 1),
    }
    if has_v21:
        e3_22, e3_21, e3_lb = mle_res["ca_ebp_v22_T60"]["eps_3"], mle_res["v21_ca_ebp_T60"]["eps_3"], mle_res["shipped_libra"]["eps_3"]
        rep["d3_gap_vs_libra_closed_pct_binom_mle"] = round(100.0 * (e3_21 - e3_22) / max(1e-12, e3_21 - e3_lb), 2)
        def_21 = mle_res["v21_ca_ebp_T60"]["total_errors"] - mle_res["shipped_libra"]["total_errors"]
        def_22 = mle_res["ca_ebp_v22_T60"]["total_errors"] - mle_res["shipped_libra"]["total_errors"]
        rep["total_error_deficit_vs_libra_closed_pct"] = round(100.0 * (def_21 - def_22) / max(1, def_21), 2)
    out_path.write_text(json.dumps(rep, indent=2) + "\n")
    return rep


def main() -> int:
    ap = argparse.ArgumentParser(description="Willow v2.2 per-distance r=13-calibrated causal single-pass EBP runner.")
    ap.add_argument("--data-root", type=pathlib.Path, default=pathlib.Path(os.environ.get("WILLOW_DATA_ROOT", str(PKG_DIR / "data"))))
    ap.add_argument("--v21-ckpt-dir", type=pathlib.Path, default=PKG_DIR / "causal_lambda_out/ckpt")
    ap.add_argument("--config", type=pathlib.Path, default=PKG_DIR / "results/causal_lambda_config.json")
    ap.add_argument("--r13-config", type=pathlib.Path, default=PKG_DIR / "results/causal_v22_r13_per_distance_frozen.json")
    ap.add_argument("--out-dir", type=pathlib.Path, default=PKG_DIR / "causal_v22_out")
    ap.add_argument("--backend", choices=("auto", "mlx", "cuda"), default="auto")
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--crash-test", action="store_true", help="Run 3-vector Label-Blind-Decode-AST / Causal-Leakage / Determinism check only.")
    ap.add_argument("--parity-gate", action="store_true", help="Run 200,000-shot bit-exact parity gate vs v2.1 checkpoints only.")
    ap.add_argument("--skip-eval", action="store_true", help="Decode d=3,5 runs without assembling the full 364/364 evaluation report.")
    args = ap.parse_args()

    t_all = time.perf_counter()
    args.out_dir.mkdir(parents=True, exist_ok=True)
    cfg = json.loads(args.config.read_text())
    sp = cfg["frozen_r13_hyperparameters"]["causal_spitz"]
    tuned = json.loads(args.r13_config.read_text())
    cfg_by_d = {
        3: (float(tuned["distances"]["3"]["beta"]), float(tuned["distances"]["3"]["damp"])),
        5: (float(tuned["distances"]["5"]["beta"]), float(tuned["distances"]["5"]["damp"])),
        7: (float(tuned["d7_frozen_unchanged"]["beta"]), float(tuned["d7_frozen_unchanged"]["damp"])),
    }

    if args.crash_test:
        run_v22_crash_test(args.data_root, sp, cfg_by_d, args.backend, args.out_dir / "causal_v22_crash_test.json")
        return 0
    if args.parity_gate:
        run_v22_parity_gate(args.data_root, args.v21_ckpt_dir, sp, args.backend, args.workers, args.out_dir / "causal_v22_speed_and_parity_gate.json")
        return 0

    ckpt_dir = args.out_dir / "ckpt"
    preds_dir = args.out_dir / "preds"
    ckpt_dir.mkdir(parents=True, exist_ok=True)
    preds_dir.mkdir(parents=True, exist_ok=True)
    patch_map = {
        d: sorted(p.name for p in args.data_root.iterdir() if p.is_dir() and p.name.startswith(f"d{d}_"))
        for d in (3, 5, 7)
    }
    assert len(patch_map[3]) == 9 and len(patch_map[5]) == 4 and len(patch_map[7]) == 1

    with ProcessPoolExecutor(max_workers=args.workers) as ex:
        for d in (3, 5, 7):
            beta, damp = cfg_by_d[d]
            for pn in patch_map[d]:
                for b in BASES:
                    for r in SCORED_ROUNDS:
                        if d == 7 and (args.v21_ckpt_dir / f"{pn}_{b}_r{r}.npz").exists():
                            continue
                        ck_p = ckpt_dir / f"{pn}_{b}_r{r}.npz"
                        if ck_p.exists():
                            continue
                        ts_now = _thermal_pause()
                        pr, wall_s, bname = decode_causal_single_arm(
                            ex, args.workers, args.data_root, pn, d, b, r, beta, damp, sp, backend=args.backend
                        )
                        meta = {"patch": pn, "d": d, "basis": b, "r": r, "n_shots": int(pr.size), "beta": beta, "damp": damp, "T": 60, "wall_s": round(wall_s, 2), "thermal_state": ts_now, "backend": bname}
                        tmp_p = ckpt_dir / f"{pn}_{b}_r{r}.tmp.npz"
                        np.savez_compressed(tmp_p, ca_ebp_T60=pr, meta_json=np.array(json.dumps(meta)))
                        tmp_p.replace(ck_p)

    if args.skip_eval:
        return 0

    preds_v22 = {}
    for d in (3, 5, 7):
        for pn in patch_map[d]:
            for b in BASES:
                for r in SCORED_ROUNDS:
                    v21_p = args.v21_ckpt_dir / f"{pn}_{b}_r{r}.npz"
                    src_p = v21_p if (d == 7 and v21_p.exists()) else (ckpt_dir / f"{pn}_{b}_r{r}.npz")
                    with np.load(src_p, allow_pickle=False) as cd:
                        preds_v22[(pn, b, r)] = cd["ca_ebp_T60"].astype(np.uint8) & 1
    man = {
        "protocol": "causal_online_syndrome_only",
        "scored_rounds": list(SCORED_ROUNDS),
        "uses_scored_shots_for_fitting": True,
        "uses_labels": False,
        "strictly_causal_past_only": True,
        "block_size": int(sp["block_size"]),
        "prior_sources": ["r13", "released_dem"],
        "per_distance_r13_hyperparameters": {str(d): {"beta": cfg_by_d[d][0], "damp": cfg_by_d[d][1]} for d in (3, 5, 7)},
    }
    verify_v21_manifest(man)
    out_npz = {f"{pn}__{b}_r{r}": v for (pn, b, r), v in preds_v22.items()}
    out_npz["manifest_json"] = np.array(json.dumps(man))
    np.savez_compressed(preds_dir / "ca_ebp_v22_T60.npz", **out_npz)
    evaluate_v22_suite(
        args.data_root, args.v21_ckpt_dir, preds_v22, patch_map, cfg_by_d, man, time.perf_counter() - t_all,
        args.out_dir / "causal_lambda_v22_per_distance_exact_mle.json",
    )
    print(f"[DONE] Saved 364/364 v2.2 archive + report under {args.out_dir}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
