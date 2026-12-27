#!/usr/bin/env python3
"""
Willow v2.1 Zero-Label Strictly Causal 14-Patch Lambda Runner (Apple Silicon Metal/MLX & NVIDIA CUDA).

Evaluates all 12 static + causal online Spitz decoder arms across all 14 public Willow
surface-code patches (9x d=3, 4x d=5, 1x d=7; 364 runs x 50,000 shots = 18.2M scored shots)
using zero logical labels, zero future shots, and zero raw readout files.
Supports `--backend {auto,mlx,cuda}` and works seamlessly on already-extracted Zenodo directories.
"""
from __future__ import annotations

import argparse
import gc
import json
import os
import pathlib
import sys
import time
import zipfile
from collections import defaultdict
from concurrent.futures import ProcessPoolExecutor
from typing import Dict, List, Tuple

for _k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_k] = "1"

import numpy as np
import beliefmatching
import pymatching
import stim

PKG_DIR = pathlib.Path(__file__).resolve().parents[1]
if str(PKG_DIR) not in sys.path:
    sys.path.insert(0, str(PKG_DIR))

DATA_ROOT = pathlib.Path(os.environ.get("WILLOW_DATA_ROOT", str(PKG_DIR / "data")))
ZIP_PATH = DATA_ROOT / "google_105Q_surface_code_d3_d5_d7.zip"
OUT_DIR = PKG_DIR / "causal_lambda_out"

from eval_willow_d7 import BASES, SCORED_ROUNDS, load_obs_b8, round_dir_name
from causal_lambda.causal_spitz import (
    VectorizedSpitzFitter,
    build_causal_dem_schedule,
    count_causal_jump_resets,
    extract_circuit_det_ts,
)
from causal_lambda.eval_willow_lambda import (
    paired_bootstrap_lambda_diff,
    summarize_full_14_patch_lambda,
    verify_v21_manifest,
)


def _select_backend(choice: str):
    """Lazy-load Apple Silicon MLX or PyTorch CUDA backend without forcing either dependency."""
    if choice == "auto":
        try:
            import mlx.core as _mx  # noqa: F401
            choice = "mlx"
        except ImportError:
            import torch as _torch
            if _torch.cuda.is_available():
                choice = "cuda"
            else:
                raise RuntimeError("Neither Apple Silicon MLX (`mlx`) nor NVIDIA CUDA (`torch.cuda`) is available.")
    if choice == "mlx":
        import mlx.core as mx
        mx.set_cache_limit(2 * 1024**3)
        from ebp_lib import parse_dem_obs_graph
        from causal_lambda.bp_kernels_mlx import (
            decode_bm_mwpm_pool,
            decode_ebp_mwpm_pool,
            parse_bm_graph,
            run_metal_bm_posterior,
            run_metal_ebp_profiled,
        )

        class _MlxAdapter:
            name = "mlx_fp32"

            def __init__(self, dem_rl: stim.DetectorErrorModel):
                self._upd = FastDemGraphUpdater(dem_rl, parse_dem_obs_graph, parse_bm_graph)
                self.g_base = self._upd.g_base
                self.bm_base = self._upd.bm_base

            def run_ebp(self, dets, probs, snap_iters, damp, beta, vram_gb):
                g = self.g_base if probs is None else self._upd.make_ebp_graph(probs)
                return run_metal_ebp_profiled(
                    dets, g, snap_iters=snap_iters, damp=damp, prior_scale=beta,
                    vram_budget_gb=vram_gb, track_early_exit=False,
                )["snaps"]

            def run_bm(self, dets, probs, snap_iters, damp, beta, vram_gb):
                bmg = self.bm_base if probs is None else self._upd.make_bm_graph(probs)
                if snap_iters == (20,) and damp == 0.0 and beta == 1.0:
                    ew, ci, cp = run_metal_bm_posterior(dets, bmg, max_iters=20, vram_budget_gb=vram_gb)
                    return {20: (ew, ci, cp)}
                return run_metal_bm_posterior(
                    dets, bmg, vram_budget_gb=vram_gb, prior_scale=beta, damp=damp, snap_iters=snap_iters,
                )

            def decode_ebp(self, ex, workers, syn_obs, w_obs):
                return decode_ebp_mwpm_pool(ex, workers, syn_obs, w_obs, self.g_base)

            def decode_bm(self, ex, workers, syn_obs, ew, ci, cp):
                return decode_bm_mwpm_pool(ex, workers, syn_obs, ew, ci, cp, self.bm_base)

            @staticmethod
            def clear_cache():
                mx.clear_cache()

        return _MlxAdapter

    if choice == "cuda":
        import torch
        from causal_lambda.bp_kernels_torch import (
            CudaTopologyCache,
            decode_bm_mwpm_pool,
            decode_ebp_mwpm_pool,
            get_cuda_ext,
        )
        get_cuda_ext()

        class _CudaAdapter:
            name = "pytorch_cuda_fp32"

            def __init__(self, dem_rl: stim.DetectorErrorModel):
                self._cache = CudaTopologyCache(dem_rl)
                self.g_base = self._cache.g_base
                self.bm_base = self._cache.bm_base

            def run_ebp(self, dets, probs, snap_iters, damp, beta, vram_gb):
                llr = self._cache.ebp_llr() if probs is None else self._cache.ebp_llr(probs)
                return self._cache.run_ebp(dets, llr, snap_iters=snap_iters, damp=damp, prior_scale=beta, vram_gb=vram_gb)

            def run_bm(self, dets, probs, snap_iters, damp, beta, vram_gb):
                llr = self._cache.bm_llr() if probs is None else self._cache.bm_llr(probs)
                return self._cache.run_bm(dets, llr, snap_iters=snap_iters, damp=damp, prior_scale=beta, vram_gb=vram_gb)

            def decode_ebp(self, ex, workers, syn_obs, w_obs):
                return decode_ebp_mwpm_pool(ex, workers, syn_obs, w_obs, self.g_base)

            def decode_bm(self, ex, workers, syn_obs, ew, ci, cp):
                return decode_bm_mwpm_pool(ex, workers, syn_obs, ew, ci, cp, self.bm_base)

            @staticmethod
            def clear_cache():
                torch.cuda.empty_cache()

        return _CudaAdapter

    raise ValueError(f"Unsupported backend: {choice!r}")


class FastDemGraphUpdater:
    """Precomputes exact error-instruction -> (EBP src_h, BM hyp_h) index tables for <2ms causal block updates."""

    def __init__(self, dem_ref: stim.DetectorErrorModel, parse_ebp_fn, parse_bm_fn):
        self.g_base = parse_ebp_fn(dem_ref)
        self.bm_base = parse_bm_fn(dem_ref)

        edge_to_id = {(int(u), int(v)): eid for eid, (u, v) in enumerate(zip(self.g_base["x_u"].tolist(), self.g_base["x_v"].tolist()))}
        ebp_err_to_t = []
        ebp_tup_p = {}
        for inst in dem_ref.flattened():
            if inst.type != "error":
                continue
            p = float(inst.args_copy()[0])
            comps, cd, cl = [], [], 0
            for tg in inst.targets_copy():
                if tg.is_separator():
                    if cd or cl:
                        comps.append((tuple(sorted(cd)), cl & 1))
                    cd, cl = [], 0
                elif tg.is_relative_detector_id():
                    cd.append(tg.val)
                elif tg.is_logical_observable_id() and tg.val == 0:
                    cl ^= 1
            if cd or cl:
                comps.append((tuple(sorted(cd)), cl & 1))
            eids, valid = [], True
            for ds, _ in comps:
                cnt = defaultdict(int)
                for d in ds:
                    cnt[d] ^= 1
                dr = sorted(d for d, c in cnt.items() if c == 1)
                if not dr:
                    continue
                if len(dr) > 2:
                    valid = False
                    break
                uv = (dr[0], -1) if len(dr) == 1 else ((dr[0], dr[1]) if dr[0] < dr[1] else (dr[1], dr[0]))
                eids.append(edge_to_id[uv])
            if not valid or not eids:
                ebp_err_to_t.append(None)
                continue
            ecnt = defaultdict(int)
            for eid in eids:
                ecnt[eid] ^= 1
            t = tuple(sorted(eid for eid, c in ecnt.items() if c == 1))
            if not t:
                ebp_err_to_t.append(None)
                continue
            ebp_err_to_t.append(t)
            prev = ebp_tup_p.get(t, 0.0)
            p_c = min(0.499999, max(0.0, p))
            if p_c > 0.0:
                ebp_tup_p[t] = prev * (1.0 - p_c) + p_c * (1.0 - prev)

        ebp_t_to_src = {}
        h_idx = 0
        for t, pv in ebp_tup_p.items():
            if pv <= 1e-12:
                continue
            ebp_t_to_src[t] = h_idx
            h_idx += 1
        assert h_idx == self.g_base["n_src"], f"EBP src count mismatch: {h_idx} vs {self.g_base['n_src']}"

        e_list, h_list = [], []
        for ei, t in enumerate(ebp_err_to_t):
            if t is not None and t in ebp_t_to_src:
                e_list.append(ei)
                h_list.append(ebp_t_to_src[t])
        self.ebp_src_eids_arr = np.asarray(e_list, dtype=np.int32)
        self.ebp_src_hids_arr = np.asarray(h_list, dtype=np.int32)

        H_csc = beliefmatching.detector_error_model_to_check_matrices(dem_ref, allow_undecomposed_hyperedges=True).check_matrix.tocsc()
        bm_dets_to_h = {
            frozenset(int(x) for x in H_csc.indices[H_csc.indptr[h] : H_csc.indptr[h + 1]]): h
            for h in range(H_csc.shape[1])
        }
        be_list, bh_list = [], []
        ei = 0
        for inst in dem_ref.flattened():
            if inst.type != "error":
                continue
            cnt = defaultdict(int)
            for tg in inst.targets_copy():
                if tg.is_relative_detector_id():
                    cnt[tg.val] ^= 1
            fs = frozenset(d for d, c in cnt.items() if c == 1)
            if fs in bm_dets_to_h:
                be_list.append(ei)
                bh_list.append(bm_dets_to_h[fs])
            ei += 1
        self.bm_hyp_eids_arr = np.asarray(be_list, dtype=np.int32)
        self.bm_hyp_hids_arr = np.asarray(bh_list, dtype=np.int32)

    @staticmethod
    def _xor_combine(probs: np.ndarray, eids: np.ndarray, hids: np.ndarray, n_out: int) -> np.ndarray:
        pc = np.clip(probs[eids].astype(np.float64), 1e-12, 0.499999)
        log_sum = np.bincount(hids, weights=np.log(1.0 - 2.0 * pc), minlength=n_out)
        p_out = np.clip(0.5 * (1.0 - np.exp(log_sum)), 1e-12, 0.499999)
        return np.log((1.0 - p_out) / p_out).astype(np.float32)

    def make_ebp_graph(self, err_probs: np.ndarray) -> dict:
        g = dict(self.g_base)
        g["src_llr"] = self._xor_combine(err_probs, self.ebp_src_eids_arr, self.ebp_src_hids_arr, self.g_base["n_src"])
        return g

    def make_bm_graph(self, err_probs: np.ndarray) -> dict:
        bm_g = dict(self.bm_base)
        bm_g["h_llr"] = self._xor_combine(err_probs, self.bm_hyp_eids_arr, self.bm_hyp_hids_arr, self.bm_base["n_hyp"])
        return bm_g


ALLOWED_DATASET_FILES = frozenset({
    "circuit_ideal.stim",
    "circuit_noisy_si1000.stim",
    "detection_events.b8",
    "error_model.dem",
    "metadata.json",
    "obs_flips_actual.b8",
    "obs_flips_predicted.b8",
})


def extract_missing_patches(zip_path: pathlib.Path, data_root: pathlib.Path) -> Dict[int, List[str]]:
    """Extract required syndrome/circuit/DEM files for all `d=3` and `d=5` patches from Zenodo 13273331 zip."""
    assert zip_path.exists(), f"Missing zip archive: {zip_path}"
    with zipfile.ZipFile(zip_path, "r") as zf:
        names = zf.namelist()
        patches = sorted({n.split("/")[1] for n in names if n.startswith("google_105Q_surface_code_d3_d5_d7/") and len(n.split("/")) >= 3 and n.split("/")[1]})
        print(f"[EXTRACT] Found {len(patches)} patches in zip: {patches}", flush=True)
        extracted = 0
        skipped = 0
        for info in zf.infolist():
            if info.is_dir():
                continue
            parts = info.filename.split("/")
            if len(parts) < 3 or parts[0] != "google_105Q_surface_code_d3_d5_d7":
                continue
            patch = parts[1]
            rel = pathlib.Path(*parts[1:])
            if rel.name not in ALLOWED_DATASET_FILES:
                continue
            dest = data_root / rel
            if patch == "d7_at_q6_7" and dest.exists():
                skipped += 1
                continue
            if dest.exists() and dest.stat().st_size == info.file_size:
                skipped += 1
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            tmp = dest.with_suffix(dest.suffix + ".tmp")
            with zf.open(info, "r") as src, open(tmp, "wb") as dst:
                while True:
                    chunk = src.read(4 * 1024 * 1024)
                    if not chunk:
                        break
                    dst.write(chunk)
            assert tmp.stat().st_size == info.file_size, f"Size mismatch on {rel}"
            tmp.replace(dest)
            extracted += 1
        print(f"[EXTRACT] Extracted={extracted}, Skipped={skipped} (allowlisted syndrome/DEM/circuit files only)", flush=True)

    patch_map: Dict[int, List[str]] = {3: [], 5: [], 7: []}
    for pn in patches:
        if pn.startswith("d3_"):
            patch_map[3].append(pn)
        elif pn.startswith("d5_"):
            patch_map[5].append(pn)
        elif pn.startswith("d7_"):
            patch_map[7].append(pn)
    assert len(patch_map[3]) == 9 and len(patch_map[5]) == 4 and len(patch_map[7]) == 1, f"Unexpected patch counts: { {k: len(v) for k, v in patch_map.items()} }"
    return patch_map


def run_causal_leakage_check_d3_d5(patch_map: Dict[int, List[str]], prereg: dict, workers: int, backend_cls) -> Dict[str, object]:
    """Run future-XOR causal-leakage check on 1 d=3 patch and 1 d=5 patch (X/r10, t_k=3000)."""
    sp = prereg["frozen_r13_hyperparameters"]["causal_spitz"]
    ebp_cfg = prereg["frozen_r13_hyperparameters"]["ebp"]
    res = {}
    with ProcessPoolExecutor(max_workers=workers) as ex:
        for d in (3, 5):
            if not patch_map.get(d):
                continue
            pn = patch_map[d][0]
            rp = DATA_ROOT / pn / "X/r10"
            n_stabs_exp = d * d - 1
            n_bytes = (n_stabs_exp * 10 + 7) // 8
            dem_ref = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
            circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
            det_ts, n_st = extract_circuit_det_ts(circ, 10, expected_d=d, dem_check=dem_ref)
            assert n_st == n_stabs_exp
            dets = np.unpackbits(
                np.memmap(rp / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, n_bytes))[:5000].copy(),
                axis=1, bitorder="little",
            )[:, : n_stabs_exp * 10]
            bs = int(sp["block_size"])
            t_k = bs * 3
            dets_mut = dets.copy()
            dets_mut[t_k:] ^= 1
            vf = VectorizedSpitzFitter(dem_ref, det_ts, 10)
            upd = backend_cls(dem_ref)
            sch_a = build_causal_dem_schedule(
                vf, dets, block_size=bs, mode=sp["mode"], window_size=int(sp["window_size"]),
                ema_halflife=float(sp["ema_halflife"]), jump_reset_thresh=float(sp["jump_reset_thresh"]),
                prior_frames=float(sp["prior_frames"]), scale_34_power=float(sp["scale_34_power"]),
                ipf_iters=int(sp["ipf_iters"]), signed_den=bool(sp["signed_den"]), return_dems=True,
            )
            sch_b = build_causal_dem_schedule(
                vf, dets_mut, block_size=bs, mode=sp["mode"], window_size=int(sp["window_size"]),
                ema_halflife=float(sp["ema_halflife"]), jump_reset_thresh=float(sp["jump_reset_thresh"]),
                prior_frames=float(sp["prior_frames"]), scale_34_power=float(sp["scale_34_power"]),
                ipf_iters=int(sp["ipf_iters"]), signed_den=bool(sp["signed_den"]), return_dems=True,
            )
            past_dem_diff = max(float(np.max(np.abs(sch_a[k][3] - sch_b[k][3]))) for k in range(4))
            fut_dem_diff = float(np.max(np.abs(sch_a[4][3] - sch_b[4][3])))
            assert past_dem_diff == 0.0 and fut_dem_diff > 1e-3
            pd = 0
            for k in range(3):
                s0, s1, _, pa = sch_a[k]
                _, _, _, pb = sch_b[k]
                ra = upd.run_ebp(dets[s0:s1], pa, snap_iters=(20,), damp=ebp_cfg["damp"], beta=ebp_cfg["beta"], vram_gb=1.5)
                rb = upd.run_ebp(dets_mut[s0:s1], pb, snap_iters=(20,), damp=ebp_cfg["damp"], beta=ebp_cfg["beta"], vram_gb=1.5)
                pea = upd.decode_ebp(ex, workers, dets[s0:s1, upd.g_base["obs_dets"]], ra[20])
                peb = upd.decode_ebp(ex, workers, dets_mut[s0:s1, upd.g_base["obs_dets"]], rb[20])
                pd += int(np.sum(pea != peb))
            assert pd == 0
            res[f"d{d}_{pn}"] = {
                "n_stabs": n_st,
                "g2s_max": int(np.diff(upd.g_base["g2s_ptr"]).max()),
                "d2x_max": int(np.diff(upd.g_base["d2x_ptr"]).max()),
                "d2h_max": int(upd.bm_base["det_deg_max"]),
                "past_dem_diff": past_dem_diff,
                "future_blk4_dem_diff": round(fut_dem_diff, 5),
                "past_ebp20_pred_diffs": pd,
            }
    print(f"[CAUSAL d=3,5 GUARD PASS] {res}", flush=True)
    return res


def assert_graph_bounds(upd, label: str) -> Dict[str, int]:
    g2s_m = int(np.diff(upd.g_base["g2s_ptr"]).max())
    d2x_m = int(np.diff(upd.g_base["d2x_ptr"]).max())
    d2h_m = int(upd.bm_base["det_deg_max"])
    assert g2s_m <= 64, f"{label}: g2s max {g2s_m} > 64"
    assert d2x_m <= 48, f"{label}: d2x max {d2x_m} > 48"
    assert d2h_m <= 96, f"{label}: d2h max {d2h_m} > 96"
    return {"g2s_max": g2s_m, "d2x_max": d2x_m, "d2h_max": d2h_m}


def get_macos_thermal_state() -> int:
    """Return macOS NSProcessInfo.thermalState (0=Nominal, 1=Fair, 2=Serious, 3=Critical), or -1 if unavailable."""
    try:
        import ctypes, ctypes.util
        objc = ctypes.cdll.LoadLibrary(ctypes.util.find_library("objc"))
        ctypes.cdll.LoadLibrary("/System/Library/Frameworks/Foundation.framework/Foundation")
        objc.objc_getClass.restype = ctypes.c_void_p
        objc.objc_getClass.argtypes = [ctypes.c_char_p]
        objc.sel_registerName.restype = ctypes.c_void_p
        objc.sel_registerName.argtypes = [ctypes.c_char_p]
        msg_obj = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
        msg_int = ctypes.CFUNCTYPE(ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
        cls = objc.objc_getClass(b"NSProcessInfo")
        pi = msg_obj(cls, objc.sel_registerName(b"processInfo"))
        return int(msg_int(pi, objc.sel_registerName(b"thermalState")))
    except Exception:
        return -1


def thermal_throttle_pause() -> int:
    """Self-throttle based on live macOS thermalState: Nominal->2s, Fair->12s, >=Serious->pause 90s until <=Fair."""
    ts = get_macos_thermal_state()
    if ts >= 2:
        while ts >= 2:
            print(f"[THERMAL GUARD] thermalState={ts} (>=Serious) — pausing 90s to cool down...", flush=True)
            time.sleep(90.0)
            ts = get_macos_thermal_state()
        print(f"[THERMAL GUARD] Resuming at thermalState={ts}", flush=True)
    elif ts == 1:
        time.sleep(12.0)
    elif ts == 0:
        time.sleep(2.0)
    return ts


def main():
    global DATA_ROOT, ZIP_PATH, OUT_DIR
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", type=pathlib.Path, default=PKG_DIR / "results" / "causal_lambda_config.json")
    ap.add_argument("--data-root", type=pathlib.Path, default=DATA_ROOT)
    ap.add_argument("--out-dir", type=pathlib.Path, default=OUT_DIR)
    ap.add_argument("--backend", choices=("auto", "mlx", "cuda"), default="auto", help="GPU backend: Apple Silicon MLX or NVIDIA CUDA (auto-detected by default)")
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--vram-gb", type=float, default=2.5)
    ap.add_argument("--extract-only", action="store_true")
    ap.add_argument("--only-d7", action="store_true", help="Compute only d=7 missing arms using existing data/d7_at_q6_7 (safe while d=3,5 zip downloads)")
    ap.add_argument("--patches", type=str, default="", help="Comma-separated exact patch list in execution order (disjoint sharding; skips assembly unless all 14x26 ckpts exist)")
    ap.add_argument("--no-assemble", action="store_true", help="Skip manifest/report assembly after computing checkpoints (default unless --legacy-wls-assemble is set)")
    ap.add_argument("--legacy-wls-assemble", action="store_true", help="Also run legacy log-WLS assembly (use eval_causal_exact_mle.py for NaN-free Binomial MLE)")
    ap.add_argument("--skip-causal-guard", action="store_true", help="Skip startup causal-leakage re-check (already verified on d3/d5)")
    ap.add_argument("--thermal-guard", action="store_true", help="Enable live macOS NSProcessInfo thermalState throttling (0->2s, 1->12s, >=2->sleep 90s)")
    ap.add_argument("--cooldown-s", type=float, default=0.0, help="Thermal cooldown sleep (seconds) after each completed run; also inserts 0.25s GPU breathing pause between causal blocks when >0")
    args = ap.parse_args()

    DATA_ROOT = args.data_root
    nested_root = DATA_ROOT / "google_105Q_surface_code_d3_d5_d7"
    if nested_root.is_dir() and not (DATA_ROOT / "d7_at_q6_7").is_dir():
        DATA_ROOT = nested_root
    ZIP_PATH = args.data_root / "google_105Q_surface_code_d3_d5_d7.zip"
    if not ZIP_PATH.exists():
        ZIP_PATH = DATA_ROOT / "google_105Q_surface_code_d3_d5_d7.zip"
    OUT_DIR = args.out_dir
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    prereg = json.loads(args.config.read_text())
    ebp_cfg = prereg["frozen_r13_hyperparameters"]["ebp"]
    beta = float(ebp_cfg["beta"])
    damp = float(ebp_cfg["damp"])
    sp = prereg["frozen_r13_hyperparameters"]["causal_spitz"]
    bs = int(sp["block_size"])

    custom_order: List[Tuple[int, str]] = []
    if args.only_d7:
        patch_map = {3: [], 5: [], 7: ["d7_at_q6_7"]}
    elif args.patches.strip():
        p_list = [x.strip() for x in args.patches.split(",") if x.strip()]
        patch_map = {3: [], 5: [], 7: []}
        for pn in p_list:
            d_p = 3 if pn.startswith("d3_") else (5 if pn.startswith("d5_") else 7)
            assert (DATA_ROOT / pn).is_dir(), f"Missing patch dir: {DATA_ROOT / pn}"
            patch_map[d_p].append(pn)
            custom_order.append((d_p, pn))
    else:
        existing = (
            sorted(p.name for p in DATA_ROOT.iterdir() if p.is_dir() and p.name.startswith(("d3_", "d5_", "d7_")))
            if DATA_ROOT.exists()
            else []
        )
        if len(existing) == 14 and not args.extract_only:
            patch_map = {
                3: [p for p in existing if p.startswith("d3_")],
                5: [p for p in existing if p.startswith("d5_")],
                7: [p for p in existing if p.startswith("d7_")],
            }
            assert len(patch_map[3]) == 9 and len(patch_map[5]) == 4 and len(patch_map[7]) == 1
        else:
            patch_map = extract_missing_patches(ZIP_PATH, DATA_ROOT)
    if args.extract_only:
        print(f"[EXTRACT ONLY DONE] {patch_map}")
        return

    backend_cls = _select_backend(args.backend)
    print(
        f"=== WILLOW v2.1 FULL 14-PATCH CAUSAL LAMBDA (0 labels, 0 future shots, backend={backend_cls.name}) ===\n"
        f"  Patches: {len(patch_map[3])}x d=3, {len(patch_map[5])}x d=5, {len(patch_map[7])}x d=7 | workers={args.workers}, vram={args.vram_gb} GB\n"
        f"  Frozen EBP: beta={beta}, damp={damp}, T={{20, 60}} | Matched damped BM: beta={beta}, damp={damp}, T={{20, 60}}\n"
        f"  Causal Spitz: {sp}\n"
        f"  Thermal guard: {args.thermal_guard} (initial thermalState={get_macos_thermal_state()})",
        flush=True,
    )

    guard_res = {} if (args.only_d7 or args.skip_causal_guard) else run_causal_leakage_check_d3_d5(patch_map, prereg, workers=args.workers, backend_cls=backend_cls)

    ckpt_dir = OUT_DIR / "ckpt"
    preds_dir = OUT_DIR / "preds"
    reuse_d7_ckpt = OUT_DIR / "d7_base_ckpt"
    ckpt_dir.mkdir(parents=True, exist_ok=True)
    preds_dir.mkdir(parents=True, exist_ok=True)

    # All 12 decoded arms per (patch, basis, r)
    ARM_KEYS = (
        "st_corr", "st_bm20", "st_bm_d65b75_T20", "st_bm_d65b75_T60", "st_ebp_T20", "st_ebp_T60",
        "ca_corr", "ca_bm20", "ca_bm_d65b75_T20", "ca_bm_d65b75_T60", "ca_ebp_T20", "ca_ebp_T60",
    )

    t_start = time.perf_counter()
    all_meta = []
    run_order = custom_order if custom_order else [(d, pn) for d in (3, 5, 7) for pn in patch_map[d]]
    with ProcessPoolExecutor(max_workers=args.workers) as ex:
        for d, pn in run_order:
            n_stabs_exp = d * d - 1
            t_p0 = time.perf_counter()
            p_resets = {"X": 0, "Z": 0}
            for b in BASES:
                for r in SCORED_ROUNDS:
                    rn = round_dir_name(r)
                    ck_p = ckpt_dir / f"{pn}_{b}_r{r}.npz"
                    if ck_p.exists():
                        with np.load(ck_p, allow_pickle=False) as _cd:
                            md = json.loads(str(_cd["meta_json"].item()))
                        all_meta.append(md)
                        p_resets[b] += int(md["jump_resets"])
                        continue

                    ts_now = thermal_throttle_pause() if args.thermal_guard else get_macos_thermal_state()
                    t0 = time.perf_counter()
                    rp = DATA_ROOT / pn / b / rn
                    V = n_stabs_exp * r
                    row_bytes = (V + 7) // 8
                    dem_rl = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
                    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
                    det_ts, n_st = extract_circuit_det_ts(circ, r, expected_d=d, dem_check=dem_rl)
                    assert n_st == n_stabs_exp

                    # Check actual detection_events.b8 file size for exact shot count (expect 50,000)
                    det_path = rp / "detection_events.b8"
                    n_shots = det_path.stat().st_size // row_bytes
                    assert n_shots * row_bytes == det_path.stat().st_size, f"Bad b8 size {pn}/{b}/{rn}"
                    dets = np.unpackbits(
                        np.memmap(det_path, dtype=np.uint8, mode="r", shape=(n_shots, row_bytes)).copy(),
                        axis=1, bitorder="little",
                    )[:, :V]

                    upd = backend_cls(dem_rl)
                    deg_info = assert_graph_bounds(upd, f"{pn}/{b}/{rn}")
                    g_rl = upd.g_base
                    bm_rl = upd.bm_base
                    so_rl = dets[:, g_rl["obs_dets"]]
                    so_bm = dets[:, bm_rl["obs_dets"]]

                    reuse_sa = (d == 7) and (reuse_d7_ckpt / f"{b}_r{r}.npz").exists()
                    sa = np.load(reuse_d7_ckpt / f"{b}_r{r}.npz", allow_pickle=False) if reuse_sa else None

                    # --- STATIC RL_OPT ---
                    if reuse_sa:
                        p_st_corr = sa["st_corr"].astype(np.uint8)
                        p_st_bm20 = sa["st_bm20"].astype(np.uint8)
                        ci_st_bm20 = sa["st_bm20_ci"].astype(np.int16)
                        p_st_ebp20 = sa["st_ebp_T20"].astype(np.uint8)
                        st_ebp_sn = upd.run_ebp(dets, None, snap_iters=(60,), damp=damp, beta=beta, vram_gb=args.vram_gb)
                        p_st_ebp60 = upd.decode_ebp(ex, args.workers, so_rl, st_ebp_sn[60])
                        del st_ebp_sn
                    else:
                        pm_co = pymatching.Matching.from_detector_error_model(dem_rl, enable_correlations=True)
                        p_st_corr = pm_co.decode_batch(dets, enable_correlations=True)[:, 0].astype(np.uint8) & 1

                        st_bm_d = upd.run_bm(dets, None, snap_iters=(20,), damp=0.0, beta=1.0, vram_gb=args.vram_gb)
                        ew_st, ci_st_bm20, cp_st = st_bm_d[20]
                        p_st_bm20 = upd.decode_bm(ex, args.workers, so_bm, ew_st, ci_st_bm20, cp_st)
                        del st_bm_d, ew_st

                        st_ebp_sn = upd.run_ebp(dets, None, snap_iters=(20, 60), damp=damp, beta=beta, vram_gb=args.vram_gb)
                        p_st_ebp20 = upd.decode_ebp(ex, args.workers, so_rl, st_ebp_sn[20])
                        p_st_ebp60 = upd.decode_ebp(ex, args.workers, so_rl, st_ebp_sn[60])
                        del st_ebp_sn

                    # Matched damped/tempered BM control (`damp=0.65, beta=0.75`, T=20 & T=60)
                    st_bmd = upd.run_bm(dets, None, snap_iters=(20, 60), damp=damp, beta=beta, vram_gb=args.vram_gb)
                    p_st_bmd20 = upd.decode_bm(ex, args.workers, so_bm, st_bmd[20][0], st_bmd[20][1], st_bmd[20][2])
                    p_st_bmd60 = upd.decode_bm(ex, args.workers, so_bm, st_bmd[60][0], st_bmd[60][1], st_bmd[60][2])
                    ci_st_bmd20 = st_bmd[20][1]
                    ci_st_bmd60 = st_bmd[60][1]
                    del st_bmd

                    # --- CAUSAL ONLINE SPITZ (exact same DEM schedule across all decoders!) ---
                    vf = VectorizedSpitzFitter(dem_rl, det_ts, r)
                    sched = build_causal_dem_schedule(
                        vf, dets, block_size=bs, mode=sp["mode"], window_size=int(sp["window_size"]),
                        ema_halflife=float(sp["ema_halflife"]), jump_reset_thresh=float(sp["jump_reset_thresh"]),
                        prior_frames=float(sp["prior_frames"]), scale_34_power=float(sp["scale_34_power"]),
                        ipf_iters=int(sp["ipf_iters"]), signed_den=bool(sp["signed_den"]), return_dems=not reuse_sa,
                    )
                    n_resets = count_causal_jump_resets(dets, bs, float(sp["ema_halflife"]), float(sp["jump_reset_thresh"]))
                    p_resets[b] += n_resets

                    if reuse_sa:
                        p_ca_corr = sa["ca_corr"].astype(np.uint8)
                        p_ca_bm20 = sa["ca_bm20"].astype(np.uint8)
                        ci_ca_bm20 = sa["ca_bm20_ci"].astype(np.int16)
                        p_ca_ebp20 = sa["ca_ebp_T20"].astype(np.uint8)
                    else:
                        p_ca_corr = np.zeros(n_shots, dtype=np.uint8)
                        p_ca_bm20 = np.zeros(n_shots, dtype=np.uint8)
                        ci_ca_bm20 = np.zeros(n_shots, dtype=np.int16)
                        p_ca_ebp20 = np.zeros(n_shots, dtype=np.uint8)

                    p_ca_bmd20 = np.zeros(n_shots, dtype=np.uint8)
                    p_ca_bmd60 = np.zeros(n_shots, dtype=np.uint8)
                    ci_ca_bmd20 = np.zeros(n_shots, dtype=np.int16)
                    ci_ca_bmd60 = np.zeros(n_shots, dtype=np.int16)
                    p_ca_ebp60 = np.zeros(n_shots, dtype=np.uint8)

                    for s0, s1, dem_k, probs_k in sched:
                        if s0 == 0:
                            if not reuse_sa:
                                p_ca_corr[s0:s1] = p_st_corr[s0:s1]
                                p_ca_bm20[s0:s1] = p_st_bm20[s0:s1]
                                ci_ca_bm20[s0:s1] = ci_st_bm20[s0:s1]
                                p_ca_ebp20[s0:s1] = p_st_ebp20[s0:s1]
                            p_ca_bmd20[s0:s1] = p_st_bmd20[s0:s1]
                            p_ca_bmd60[s0:s1] = p_st_bmd60[s0:s1]
                            ci_ca_bmd20[s0:s1] = ci_st_bmd20[s0:s1]
                            ci_ca_bmd60[s0:s1] = ci_st_bmd60[s0:s1]
                            p_ca_ebp60[s0:s1] = p_st_ebp60[s0:s1]
                            continue

                        d_blk = dets[s0:s1]
                        so_blk = so_rl[s0:s1]
                        sob_blk = so_bm[s0:s1]

                        if not reuse_sa:
                            pm_k = pymatching.Matching.from_detector_error_model(dem_k, enable_correlations=True)
                            p_ca_corr[s0:s1] = pm_k.decode_batch(d_blk, enable_correlations=True)[:, 0].astype(np.uint8) & 1

                            cbm = upd.run_bm(d_blk, probs_k, snap_iters=(20,), damp=0.0, beta=1.0, vram_gb=args.vram_gb)
                            ewk, cik, cpk = cbm[20]
                            p_ca_bm20[s0:s1] = upd.decode_bm(ex, args.workers, sob_blk, ewk, cik, cpk)
                            ci_ca_bm20[s0:s1] = cik
                            del cbm, ewk

                            ek_sn = upd.run_ebp(d_blk, probs_k, snap_iters=(20, 60), damp=damp, beta=beta, vram_gb=args.vram_gb)
                            p_ca_ebp20[s0:s1] = upd.decode_ebp(ex, args.workers, so_blk, ek_sn[20])
                            p_ca_ebp60[s0:s1] = upd.decode_ebp(ex, args.workers, so_blk, ek_sn[60])
                            del ek_sn
                        else:
                            ek_sn = upd.run_ebp(d_blk, probs_k, snap_iters=(60,), damp=damp, beta=beta, vram_gb=args.vram_gb)
                            p_ca_ebp60[s0:s1] = upd.decode_ebp(ex, args.workers, so_blk, ek_sn[60])
                            del ek_sn

                        ca_bmd = upd.run_bm(d_blk, probs_k, snap_iters=(20, 60), damp=damp, beta=beta, vram_gb=args.vram_gb)
                        p_ca_bmd20[s0:s1] = upd.decode_bm(ex, args.workers, sob_blk, ca_bmd[20][0], ca_bmd[20][1], ca_bmd[20][2])
                        p_ca_bmd60[s0:s1] = upd.decode_bm(ex, args.workers, sob_blk, ca_bmd[60][0], ca_bmd[60][1], ca_bmd[60][2])
                        ci_ca_bmd20[s0:s1] = ca_bmd[20][1]
                        ci_ca_bmd60[s0:s1] = ca_bmd[60][1]
                        del ca_bmd
                        if args.cooldown_s > 0.0:
                            time.sleep(0.25)

                    meta = {
                        "patch": pn, "d": d, "basis": b, "r": r, "n_shots": n_shots,
                        "wall_s": round(time.perf_counter() - t0, 1),
                        "thermal_state": ts_now,
                        "backend": backend_cls.name,
                        "jump_resets": n_resets, "reused_d7_base": reuse_sa, **deg_info,
                        "st_bm20_conv_pct": round(100.0 * float((ci_st_bm20 > 0).mean()), 2),
                        "st_bmd60_conv_pct": round(100.0 * float((ci_st_bmd60 > 0).mean()), 2),
                        "ca_bm20_conv_pct": round(100.0 * float((ci_ca_bm20 > 0).mean()), 2),
                        "ca_bmd60_conv_pct": round(100.0 * float((ci_ca_bmd60 > 0).mean()), 2),
                    }
                    ck_tmp = ckpt_dir / f"{pn}_{b}_r{r}.tmp.npz"
                    np.savez_compressed(
                        ck_tmp,
                        st_corr=p_st_corr, st_bm20=p_st_bm20,
                        st_bm_d65b75_T20=p_st_bmd20, st_bm_d65b75_T60=p_st_bmd60,
                        st_ebp_T20=p_st_ebp20, st_ebp_T60=p_st_ebp60,
                        ca_corr=p_ca_corr, ca_bm20=p_ca_bm20,
                        ca_bm_d65b75_T20=p_ca_bmd20, ca_bm_d65b75_T60=p_ca_bmd60,
                        ca_ebp_T20=p_ca_ebp20, ca_ebp_T60=p_ca_ebp60,
                        meta_json=np.array(json.dumps(meta)),
                    )
                    ck_tmp.replace(ck_p)
                    all_meta.append(meta)
                    del dets, upd, vf, sched
                    if sa is not None:
                        sa.close()
                    backend_cls.clear_cache()
                    gc.collect()
                    if args.cooldown_s > 0.0:
                        time.sleep(args.cooldown_s)
                    if r in (10, 90, 250) or d == 5:
                        y = load_obs_b8(rp / "obs_flips_actual.b8")
                        lib = load_obs_b8(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/obs_flips_predicted.b8")
                        print(
                            f"  [{pn} {b}/{rn:4s}] {meta['wall_s']:5.1f}s ts={ts_now} rst={n_resets} | "
                            f"CA(corr={int((p_ca_corr!=y).sum()):5d}, bm={int((p_ca_bm20!=y).sum()):5d}, "
                            f"bmd60={int((p_ca_bmd60!=y).sum()):5d}, ebp20={int((p_ca_ebp20!=y).sum()):5d}, ebp60={int((p_ca_ebp60!=y).sum()):5d}) | "
                            f"libra={int((lib!=y).sum()):5d}",
                            flush=True,
                        )
            print(f"[PATCH DONE {pn} (d={d})] wall={time.perf_counter()-t_p0:.1f}s | jump_resets={p_resets}", flush=True)

    n_expected_ckpts = 14 * len(BASES) * len(SCORED_ROUNDS)
    n_present_ckpts = len(list(ckpt_dir.glob("*.npz")))
    if args.only_d7 or args.no_assemble or (not args.legacy_wls_assemble) or n_present_ckpts < n_expected_ckpts:
        print(
            f"[DONE] Saved checkpoints in {ckpt_dir} (ckpts={n_present_ckpts}/{n_expected_ckpts}, wall={time.perf_counter()-t_start:.1f}s). "
            f"Run `python3 causal_lambda/eval_causal_exact_mle.py --data-root {DATA_ROOT} --ckpt-dir {ckpt_dir}` for NaN-free Binomial MLE + 3-way sensitivity.",
            flush=True,
        )
        return

    # Assemble all 14 patches + shipped reference decoders
    all_arms: Dict[str, Dict[Tuple[str, str, int], np.ndarray]] = {ak: {} for ak in ARM_KEYS}
    for d in (3, 5, 7):
        for pn in patch_map[d]:
            for b in BASES:
                for r in SCORED_ROUNDS:
                    with np.load(ckpt_dir / f"{pn}_{b}_r{r}.npz", allow_pickle=False) as cd:
                        for ak in ARM_KEYS:
                            all_arms[ak][(pn, b, r)] = cd[ak].astype(np.uint8)

    for ship_key, ship_dir in (
        ("shipped_libra", "libra_decoder_with_rl_optimized_prior"),
        ("shipped_harmony", "harmony_decoder_with_rl_optimized_prior"),
        ("shipped_corr", "correlated_matching_decoder_with_rl_optimized_prior"),
    ):
        d_map = {}
        for d in (3, 5, 7):
            for pn in patch_map[d]:
                for b in BASES:
                    for r in SCORED_ROUNDS:
                        p = DATA_ROOT / pn / b / round_dir_name(r) / "decoding_results" / ship_dir / "obs_flips_predicted.b8"
                        if p.exists():
                            d_map[(pn, b, r)] = load_obs_b8(p)
        if len(d_map) == 14 * 26:
            all_arms[ship_key] = d_map
        else:
            print(f"[NOTE] Shipped decoder `{ship_dir}` present on {len(d_map)}/{14*26} runs (omitted from 14-patch Lambda).", flush=True)

    # Save honest manifests for all 12 decoded arms
    for ak in ARM_KEYS:
        is_ca = ak.startswith("ca_")
        man = (
            {
                "protocol": "causal_online_syndrome_only",
                "scored_rounds": list(SCORED_ROUNDS),
                "uses_scored_shots_for_fitting": True,
                "uses_labels": False,
                "strictly_causal_past_only": True,
                "block_size": bs,
                "prior_sources": ["r13", "released_dem"],
            }
            if is_ca
            else {
                "protocol": "p1_prior_only",
                "scored_rounds": list(SCORED_ROUNDS),
                "uses_scored_shots_for_fitting": False,
                "uses_labels": False,
                "prior_sources": ["r13", "released_dem"],
            }
        )
        verify_v21_manifest(man)
        out_d = {f"{pn}__{b}_r{r}": v for (pn, b, r), v in all_arms[ak].items()}
        out_d["manifest_json"] = np.array(json.dumps(man))
        np.savez_compressed(preds_dir / f"{ak}.npz", **out_d)

    # Official Nature 2025 WLS eps_3, eps_5, eps_7 & Lambda_{3/5}, Lambda_{5/7}, Lambda_fit
    lambda_results = {}
    for nm, pm in all_arms.items():
        lambda_results[nm] = summarize_full_14_patch_lambda(DATA_ROOT, patch_map, pm)

    # Paired bootstrap 95% CIs across all 14 patches!
    pairs = [
        ("st_ebp_T20", "st_corr"), ("st_ebp_T20", "st_bm20"), ("st_ebp_T20", "st_bm_d65b75_T20"),
        ("st_ebp_T60", "st_bm_d65b75_T60"), ("st_ebp_T60", "st_ebp_T20"), ("st_ebp_T20", "shipped_libra"),
        ("ca_ebp_T20", "ca_corr"), ("ca_ebp_T20", "ca_bm20"), ("ca_ebp_T20", "ca_bm_d65b75_T20"), ("ca_ebp_T20", "shipped_libra"),
        ("ca_ebp_T60", "ca_corr"), ("ca_ebp_T60", "ca_bm_d65b75_T60"), ("ca_ebp_T60", "ca_ebp_T20"), ("ca_ebp_T60", "shipped_libra"),
        ("ca_ebp_T20", "st_ebp_T20"), ("ca_ebp_T60", "st_ebp_T60"),
        ("st_bm_d65b75_T20", "st_bm20"), ("ca_bm_d65b75_T20", "ca_bm20"),
    ]
    boot_comps = {}
    for a, bn in pairs:
        if a in all_arms and bn in all_arms:
            boot_comps[f"{a}_vs_{bn}"] = paired_bootstrap_lambda_diff(DATA_ROOT, patch_map, all_arms[a], all_arms[bn], n_boot=1000, seed=20261224)

    resets_by_patch = {}
    for d in (3, 5, 7):
        for pn in patch_map[d]:
            resets_by_patch[pn] = {
                "X": int(sum(m["jump_resets"] for m in all_meta if m["patch"] == pn and m["basis"] == "X")),
                "Z": int(sum(m["jump_resets"] for m in all_meta if m["patch"] == pn and m["basis"] == "Z")),
            }

    report = {
        "benchmark": "Willow Full 14-Patch Zero-Label Causal Lambda (9x d=3, 4x d=5, 1x d=7)",
        "caveat": "Zero labels, zero future shots, zero 36-MWPM+CNN stacking. d=7 T=60 is exploratory-informed from a 130k-shot d=7 diagnostic subset; d=3 & d=5 T=60 are blind out-of-distance confirmations. GPU batch latency != FPGA < 1 us/cycle.",
        "patch_map": patch_map,
        "structural_and_causal_guards_d3_d5": guard_res,
        "prereg_used": prereg,
        "jump_resets_by_patch": resets_by_patch,
        "lambda_results": lambda_results,
        "paired_bootstrap_14_patches": boot_comps,
        "total_wall_s": round(time.perf_counter() - t_start, 1),
    }
    rep_p = OUT_DIR / "causal_lambda_wls_report.json"
    rep_p.write_text(json.dumps(report, indent=2))

    print(f"\n=== FULL 14-PATCH CAUSAL LAMBDA SUMMARY (wall={report['total_wall_s']}s, 18.2M shots!) ===")
    for nm, res in lambda_results.items():
        lw = res["lambda_wls"]
        print(
            f"  {nm:18s}: e3={lw['eps_3']*1e3:.4f} e5={lw['eps_5']*1e3:.4f} e7={lw['eps_7']*1e3:.4f} (x1e-3) | "
            f"L35={lw['lambda_3_5']:.4f} L57={lw['lambda_5_7']:.4f} Lfit={lw['lambda_fit']:.4f} | errs={res['total_errors']}"
        )
    print("\n=== PAIRED BOOTSTRAP 95% CIs (14 PATCHES) ===")
    for k, v in boot_comps.items():
        print(
            f"  {k:34s}: d_e7={v['delta_eps_7']['mean']*1e3:+.4f}e-3 [{v['delta_eps_7']['ci95'][0]*1e3:+.4f},{v['delta_eps_7']['ci95'][1]*1e3:+.4f}] | "
            f"d_Lfit={v['delta_lambda_fit']['mean']:+.4f} [{v['delta_lambda_fit']['ci95'][0]:+.4f},{v['delta_lambda_fit']['ci95'][1]:+.4f}]"
        )
    print(f"\n[SAVED] {rep_p}")


if __name__ == "__main__":
    main()
