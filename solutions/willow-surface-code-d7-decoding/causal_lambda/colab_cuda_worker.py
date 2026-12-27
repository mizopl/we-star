#!/usr/bin/env python3
"""
Willow v2.1 Causal Full-Lambda Benchmark: CUDA GPU Worker (IEEE-754 FP32 + double-precision accumulator).

Executes strictly:
  1. Installs `stim==1.16.0`, `pymatching==2.4.0`, `beliefmatching==0.2.0`, `ldpc==2.4.1`, `ninja`.
  2. Unpacks bundle (`/content/willow_causal_bundle.tar.gz`) containing:
       - `causal_spitz.py`, `bp_kernels_torch.py`, `causal_lambda_config.json`, `done_ckpts.json`
       - 2 local MLX reference checkpoints for the HARD PARITY GATE:
         `d3_at_q2_7_X_r10.npz` and `d3_at_q10_7_Z_r130.npz`
  3. Streams `google_105Q_surface_code_d3_d5_d7.zip` directly from Zenodo `13273331` onto `/content/`
     and extracts ONLY `d=3` and `d=5` (skipping `measurements.b8` and `sweep_bits.b8`).
  4. HARD PARITY GATE BEFORE PRODUCTION:
       - Compares PyTorch CUDA C++ vs MLX saved predictions across ALL 12 arms on BOTH
         `d3_at_q2_7/X/r10` and `d3_at_q10_7/Z/r130` (100,000 shots!) + `0/200` check vs `ldpc` CPU!
       - Aborts immediately if mismatch rate > 0.0005 (>25/50k) or |err_diff| > 3 on any arm!
  5. Computes ONLY the missing `d=3` and `d=5` runs (skipping every filename in `done_ckpts.json`!).
  6. Atomically refreshes `/content/causal_cuda_ckpt.tar.gz` after EVERY completed patch
     (plus `/content/causal_cuda_progress.json`!), so `--checkpoint-pull` stays current!
  7. Writes final `/content/causal_cuda_all.tar.gz` containing all newly computed `.npz` files
     and `/content/causal_cuda_report.json`.
"""
from __future__ import annotations

import gc
import json
import os
import pathlib
import subprocess
import sys
import tarfile
import time
import zipfile
from concurrent.futures import ProcessPoolExecutor
from typing import Dict, List

for _k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_k] = "1"


def ensure_deps():
    pkgs = [
        ("stim", "stim==1.16.0"),
        ("pymatching", "pymatching==2.4.0"),
        ("beliefmatching", "beliefmatching==0.2.0"),
        ("ldpc", "ldpc==2.4.1"),
        ("ninja", "ninja"),
    ]
    for mod, spec in pkgs:
        try:
            __import__(mod)
        except ImportError:
            print(f"[setup] Installing {spec}...", flush=True)
            subprocess.check_call([sys.executable, "-m", "pip", "install", "-q", spec])


import numpy as np
import pymatching
import stim
import torch

CONTENT = pathlib.Path("/content")
BUNDLE_TAR = CONTENT / "willow_causal_bundle.tar.gz"
WORK = CONTENT / "willow_causal_work"
DATA_ROOT = CONTENT / "willow_data"
ZIP_PATH = CONTENT / "google_105Q_surface_code_d3_d5_d7.zip"
CKPT_DIR = CONTENT / "causal_cuda_ckpt"
PROG_JSON = CONTENT / "causal_cuda_progress.json"
CKPT_TAR = CONTENT / "causal_cuda_ckpt.tar.gz"
FINAL_TAR = CONTENT / "causal_cuda_all.tar.gz"
REPORT_JSON = CONTENT / "causal_cuda_report.json"

BASES = ("X", "Z")
SCORED_ROUNDS = (10, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)
ARM_KEYS = (
    "st_corr", "st_bm20", "st_bm_d65b75_T20", "st_bm_d65b75_T60", "st_ebp_T20", "st_ebp_T60",
    "ca_corr", "ca_bm20", "ca_bm_d65b75_T20", "ca_bm_d65b75_T60", "ca_ebp_T20", "ca_ebp_T60",
)


def rdir(r: int) -> str:
    return f"r{r:02d}" if r < 100 else f"r{r}"


def load_obs(p: pathlib.Path) -> np.ndarray:
    return (np.fromfile(p, dtype=np.uint8) & 1).astype(np.uint8)


def pack_tar_atomic(tar_path: pathlib.Path, extra_files: List[pathlib.Path]):
    tmp = tar_path.with_suffix(".tar.gz.tmp")
    with tarfile.open(tmp, "w:gz") as tf:
        for p in sorted(CKPT_DIR.glob("*.npz")):
            if p.name.endswith(".tmp.npz"):
                continue
            tf.add(p, arcname=f"ckpt/{p.name}")
        for ef in extra_files:
            if ef.exists():
                tf.add(ef, arcname=ef.name)
    tmp.replace(tar_path)


ALLOWED_DATASET_FILES = frozenset({
    "circuit_ideal.stim",
    "circuit_noisy_si1000.stim",
    "detection_events.b8",
    "error_model.dem",
    "metadata.json",
    "obs_flips_actual.b8",
    "obs_flips_predicted.b8",
})


def download_and_extract_d3_d5():
    if not ZIP_PATH.exists() or ZIP_PATH.stat().st_size < 5_700_000_000:
        url = "https://zenodo.org/api/records/13273331/files/google_105Q_surface_code_d3_d5_d7.zip/content"
        print(f"[download] Fetching {url} -> {ZIP_PATH}...", flush=True)
        t0 = time.perf_counter()
        subprocess.check_call(["curl", "-sSL", "--retry", "5", "--retry-delay", "5", "-C", "-", "-o", str(ZIP_PATH), url])
        print(f"[download] Done in {time.perf_counter()-t0:.1f}s ({ZIP_PATH.stat().st_size/1e9:.3f} GB)", flush=True)

    DATA_ROOT.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(ZIP_PATH, "r") as zf:
        patches = sorted({
            n.split("/")[1] for n in zf.namelist()
            if n.startswith("google_105Q_surface_code_d3_d5_d7/") and len(n.split("/")) >= 3 and n.split("/")[1].startswith(("d3_", "d5_"))
        })
        ext = 0
        for info in zf.infolist():
            if info.is_dir():
                continue
            parts = info.filename.split("/")
            if len(parts) < 3 or parts[0] != "google_105Q_surface_code_d3_d5_d7":
                continue
            pn = parts[1]
            if not pn.startswith(("d3_", "d5_")):
                continue
            rel = pathlib.Path(*parts[1:])
            if rel.name not in ALLOWED_DATASET_FILES:
                continue
            dest = DATA_ROOT / rel
            if dest.exists() and dest.stat().st_size == info.file_size:
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src, open(dest, "wb") as dst:
                while True:
                    ch = src.read(4 * 1024 * 1024)
                    if not ch:
                        break
                    dst.write(ch)
            ext += 1
    print(f"[extract] {len(patches)} d=3,5 patches ready ({ext} allowlisted syndrome/DEM/circuit files extracted)", flush=True)
    patch_map = {3: [p for p in patches if p.startswith("d3_")], 5: [p for p in patches if p.startswith("d5_")]}
    assert len(patch_map[3]) == 9 and len(patch_map[5]) == 4
    return patch_map


def decode_one_run(ex, workers: int, pn: str, d: int, b: str, r: int, prereg: dict, vram_gb: float, save_ckpt: bool = True):
    from bp_kernels_torch import CudaTopologyCache, decode_bm_mwpm_pool, decode_ebp_mwpm_pool
    from causal_spitz import VectorizedSpitzFitter, build_causal_dem_schedule, count_causal_jump_resets, extract_circuit_det_ts

    ebp_cfg = prereg["frozen_r13_hyperparameters"]["ebp"]
    beta, damp = float(ebp_cfg["beta"]), float(ebp_cfg["damp"])
    sp = prereg["frozen_r13_hyperparameters"]["causal_spitz"]
    bs = int(sp["block_size"])

    t0 = time.perf_counter()
    rn = rdir(r)
    rp = DATA_ROOT / pn / b / rn
    n_stabs_exp = d * d - 1
    V = n_stabs_exp * r
    row_bytes = (V + 7) // 8
    dem_rl = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
    det_ts, n_st = extract_circuit_det_ts(circ, r, expected_d=d, dem_check=dem_rl)
    assert n_st == n_stabs_exp

    det_p = rp / "detection_events.b8"
    n_shots = det_p.stat().st_size // row_bytes
    assert n_shots * row_bytes == det_p.stat().st_size
    dets = np.unpackbits(
        np.memmap(det_p, dtype=np.uint8, mode="r", shape=(n_shots, row_bytes)).copy(),
        axis=1, bitorder="little",
    )[:, :V]

    cache = CudaTopologyCache(dem_rl)
    g_rl, bm_rl = cache.g_base, cache.bm_base
    g2s_m = int(np.diff(g_rl["g2s_ptr"]).max())
    d2x_m = int(np.diff(g_rl["d2x_ptr"]).max())
    d2h_m = int(bm_rl["det_deg_max"])
    assert g2s_m <= 64 and d2x_m <= 48 and d2h_m <= 96
    so_rl = dets[:, g_rl["obs_dets"]]
    so_bm = dets[:, bm_rl["obs_dets"]]

    # --- Static RL_OPT ---
    pm_co = pymatching.Matching.from_detector_error_model(dem_rl, enable_correlations=True)
    p_st_corr = pm_co.decode_batch(dets, enable_correlations=True)[:, 0].astype(np.uint8) & 1

    st_bm_def = cache.run_bm(dets, cache.bm_llr(), snap_iters=(20,), damp=0.0, prior_scale=1.0, vram_gb=vram_gb)
    ci_st_bm20 = st_bm_def[20][1]
    p_st_bm20 = decode_bm_mwpm_pool(ex, workers, so_bm, st_bm_def[20][0], ci_st_bm20, st_bm_def[20][2], bm_rl)
    del st_bm_def

    st_bmd = cache.run_bm(dets, cache.bm_llr(), snap_iters=(20, 60), damp=damp, prior_scale=beta, vram_gb=vram_gb)
    ci_st_bmd60 = st_bmd[60][1]
    p_st_bmd20 = decode_bm_mwpm_pool(ex, workers, so_bm, st_bmd[20][0], st_bmd[20][1], st_bmd[20][2], bm_rl)
    p_st_bmd60 = decode_bm_mwpm_pool(ex, workers, so_bm, st_bmd[60][0], ci_st_bmd60, st_bmd[60][2], bm_rl)
    del st_bmd

    st_ebp = cache.run_ebp(dets, cache.ebp_llr(), snap_iters=(20, 60), damp=damp, prior_scale=beta, vram_gb=vram_gb)
    p_st_ebp20 = decode_ebp_mwpm_pool(ex, workers, so_rl, st_ebp[20], g_rl)
    p_st_ebp60 = decode_ebp_mwpm_pool(ex, workers, so_rl, st_ebp[60], g_rl)
    del st_ebp

    # --- Causal Online Spitz ---
    vf = VectorizedSpitzFitter(dem_rl, det_ts, r)
    sched = build_causal_dem_schedule(
        vf, dets, block_size=bs, mode=sp["mode"], window_size=int(sp["window_size"]),
        ema_halflife=float(sp["ema_halflife"]), jump_reset_thresh=float(sp["jump_reset_thresh"]),
        prior_frames=float(sp["prior_frames"]), scale_34_power=float(sp["scale_34_power"]),
        ipf_iters=int(sp["ipf_iters"]), signed_den=bool(sp["signed_den"]), return_dems=True,
    )
    n_resets = count_causal_jump_resets(dets, bs, float(sp["ema_halflife"]), float(sp["jump_reset_thresh"]))

    p_ca_corr = np.zeros(n_shots, dtype=np.uint8)
    p_ca_bm20 = np.zeros(n_shots, dtype=np.uint8)
    ci_ca_bm20 = np.zeros(n_shots, dtype=np.int16)
    p_ca_bmd20 = np.zeros(n_shots, dtype=np.uint8)
    p_ca_bmd60 = np.zeros(n_shots, dtype=np.uint8)
    ci_ca_bmd60 = np.zeros(n_shots, dtype=np.int16)
    p_ca_ebp20 = np.zeros(n_shots, dtype=np.uint8)
    p_ca_ebp60 = np.zeros(n_shots, dtype=np.uint8)

    for s0, s1, dem_k, probs_k in sched:
        if s0 == 0:
            p_ca_corr[s0:s1] = p_st_corr[s0:s1]
            p_ca_bm20[s0:s1] = p_st_bm20[s0:s1]
            ci_ca_bm20[s0:s1] = ci_st_bm20[s0:s1]
            p_ca_bmd20[s0:s1] = p_st_bmd20[s0:s1]
            p_ca_bmd60[s0:s1] = p_st_bmd60[s0:s1]
            ci_ca_bmd60[s0:s1] = ci_st_bmd60[s0:s1]
            p_ca_ebp20[s0:s1] = p_st_ebp20[s0:s1]
            p_ca_ebp60[s0:s1] = p_st_ebp60[s0:s1]
            continue

        d_blk = dets[s0:s1]
        so_blk = so_rl[s0:s1]
        sob_blk = so_bm[s0:s1]

        pm_k = pymatching.Matching.from_detector_error_model(dem_k, enable_correlations=True)
        p_ca_corr[s0:s1] = pm_k.decode_batch(d_blk, enable_correlations=True)[:, 0].astype(np.uint8) & 1

        bm_llr_k = cache.bm_llr(probs_k)
        ebp_llr_k = cache.ebp_llr(probs_k)

        cbm = cache.run_bm(d_blk, bm_llr_k, snap_iters=(20,), damp=0.0, prior_scale=1.0, vram_gb=vram_gb)
        ci_ca_bm20[s0:s1] = cbm[20][1]
        p_ca_bm20[s0:s1] = decode_bm_mwpm_pool(ex, workers, sob_blk, cbm[20][0], cbm[20][1], cbm[20][2], bm_rl)
        del cbm

        cbmd = cache.run_bm(d_blk, bm_llr_k, snap_iters=(20, 60), damp=damp, prior_scale=beta, vram_gb=vram_gb)
        ci_ca_bmd60[s0:s1] = cbmd[60][1]
        p_ca_bmd20[s0:s1] = decode_bm_mwpm_pool(ex, workers, sob_blk, cbmd[20][0], cbmd[20][1], cbmd[20][2], bm_rl)
        p_ca_bmd60[s0:s1] = decode_bm_mwpm_pool(ex, workers, sob_blk, cbmd[60][0], cbmd[60][1], cbmd[60][2], bm_rl)
        del cbmd

        cebp = cache.run_ebp(d_blk, ebp_llr_k, snap_iters=(20, 60), damp=damp, prior_scale=beta, vram_gb=vram_gb)
        p_ca_ebp20[s0:s1] = decode_ebp_mwpm_pool(ex, workers, so_blk, cebp[20], g_rl)
        p_ca_ebp60[s0:s1] = decode_ebp_mwpm_pool(ex, workers, so_blk, cebp[60], g_rl)
        del cebp

    meta = {
        "patch": pn, "d": d, "basis": b, "r": r, "n_shots": n_shots,
        "wall_s": round(time.perf_counter() - t0, 1),
        "jump_resets": n_resets, "reused_d7_base": False,
        "g2s_max": g2s_m, "d2x_max": d2x_m, "d2h_max": d2h_m,
        "st_bm20_conv_pct": round(100.0 * float((ci_st_bm20 > 0).mean()), 2),
        "st_bmd60_conv_pct": round(100.0 * float((ci_st_bmd60 > 0).mean()), 2),
        "ca_bm20_conv_pct": round(100.0 * float((ci_ca_bm20 > 0).mean()), 2),
        "ca_bmd60_conv_pct": round(100.0 * float((ci_ca_bmd60 > 0).mean()), 2),
        "backend": "pytorch_cuda_fp32",
    }
    out_d = {
        "st_corr": p_st_corr, "st_bm20": p_st_bm20,
        "st_bm_d65b75_T20": p_st_bmd20, "st_bm_d65b75_T60": p_st_bmd60,
        "st_ebp_T20": p_st_ebp20, "st_ebp_T60": p_st_ebp60,
        "ca_corr": p_ca_corr, "ca_bm20": p_ca_bm20,
        "ca_bm_d65b75_T20": p_ca_bmd20, "ca_bm_d65b75_T60": p_ca_bmd60,
        "ca_ebp_T20": p_ca_ebp20, "ca_ebp_T60": p_ca_ebp60,
        "meta_json": np.array(json.dumps(meta)),
    }
    if save_ckpt:
        tmp = CKPT_DIR / f"{pn}_{b}_r{r}.tmp.npz"
        dst = CKPT_DIR / f"{pn}_{b}_r{r}.npz"
        np.savez_compressed(tmp, **out_d)
        tmp.replace(dst)
    del dets, cache, vf, sched
    torch.cuda.empty_cache()
    gc.collect()
    return out_d, meta


def main():
    ensure_deps()
    import argparse
    import beliefmatching
    ap = argparse.ArgumentParser()
    ap.add_argument("--only-d3", action="store_true")
    args, _ = ap.parse_known_args()
    t_all = time.perf_counter()
    print(f"[INIT] GPU={torch.cuda.get_device_name(0)}, VRAM={torch.cuda.get_device_properties(0).total_memory/1e9:.1f} GB, CPUs={os.cpu_count()}", flush=True)
    WORK.mkdir(parents=True, exist_ok=True)
    CKPT_DIR.mkdir(parents=True, exist_ok=True)
    with tarfile.open(BUNDLE_TAR, "r:gz") as tf:
        tf.extractall(WORK)
    sys.path.insert(0, str(WORK))

    prereg = json.loads((WORK / "causal_lambda_config.json").read_text())
    done_set = set(json.loads((WORK / "done_ckpts.json").read_text()))
    print(f"[INIT] Loaded prereg + {len(done_set)} already-completed local checkpoints to skip.", flush=True)

    # Compile CUDA extension once up-front
    from bp_kernels_torch import CudaTopologyCache, decode_bm_mwpm_pool, get_cuda_ext
    t_c = time.perf_counter()
    get_cuda_ext()
    print(f"[CUDA] Extension compiled cleanly in {time.perf_counter()-t_c:.1f}s", flush=True)

    patch_map = download_and_extract_d3_d5()
    workers = max(2, min(11, (os.cpu_count() or 4) - 1))
    vram_gb = min(20.0, 0.55 * torch.cuda.get_device_properties(0).total_memory / 1e9)
    print(f"[CONFIG] workers={workers}, vram_gb={vram_gb:.1f}", flush=True)

    # --- HARD PARITY GATE: PyTorch CUDA vs Local MLX Checkpoints (2 runs x 50k x 12 arms!) ---
    parity_gate = {}
    with ProcessPoolExecutor(max_workers=workers) as ex:
        for pn, d, b, r in [("d3_at_q2_7", 3, "X", 10), ("d3_at_q10_7", 3, "Z", 130)]:
            ref_p = WORK / "ref_mlx" / f"{pn}_{b}_r{r}.npz"
            ref = np.load(ref_p, allow_pickle=False)
            out_d, meta = decode_one_run(ex, workers, pn, d, b, r, prereg, vram_gb=vram_gb, save_ckpt=False)
            y = load_obs(DATA_ROOT / pn / b / rdir(r) / "obs_flips_actual.b8")
            arm_cmp = {}
            fails = []
            for ak in ARM_KEYS:
                diff = int(np.sum(out_d[ak] != ref[ak].astype(np.uint8)))
                e_cu = int(np.sum(out_d[ak] != y))
                e_mx = int(np.sum(ref[ak].astype(np.uint8) != y))
                arm_cmp[ak] = {"pred_diffs": diff, "cuda_errs": e_cu, "mlx_errs": e_mx, "err_delta": e_cu - e_mx}
                if diff > 25 or abs(e_cu - e_mx) > 3:
                    fails.append((ak, diff, e_cu - e_mx))
            print(f"[PARITY TABLE {pn}/{b}/r{r}] wall={meta['wall_s']}s {json.dumps(arm_cmp)}", flush=True)
            if fails:
                raise AssertionError(f"PARITY GATE FAIL on {pn}/{b}/r{r}: {fails}")
            # Also verify 0/200 vs official `beliefmatching.BeliefMatching` (ldpc CPU) on d3_at_q2_7 X/r10!
            # Set to None when r != 10 (skipped) so nobody misreads 0 as 0/400.
            ldpc_mm = None
            if r == 10:
                ldpc_mm = 0
                rp = DATA_ROOT / pn / b / rdir(r)
                dem = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
                n_det_r = (d * d - 1) * r
                row_b = (n_det_r + 7) // 8
                dets200 = np.unpackbits(np.memmap(rp / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, row_b))[:200].copy(), axis=1, bitorder="little")[:, :n_det_r]
                c0 = CudaTopologyCache(dem)
                sn = c0.run_bm(dets200, c0.bm_llr(), snap_iters=(20,), damp=0.0, prior_scale=1.0, vram_gb=2.0)
                p_cu = decode_bm_mwpm_pool(ex, 2, dets200[:, c0.bm_base["obs_dets"]], sn[20][0], sn[20][1], sn[20][2], c0.bm_base)
                bm_ref = beliefmatching.BeliefMatching(dem, max_bp_iters=20, bp_method="product_sum")
                for i in range(200):
                    if (int(bm_ref.decode(dets200[i])[0]) & 1) != int(p_cu[i]):
                        ldpc_mm += 1
                assert ldpc_mm == 0, f"BM CUDA vs ldpc CPU mismatch: {ldpc_mm}/200!"
            parity_gate[f"{pn}_{b}_r{r}"] = {"wall_s": meta["wall_s"], "bm_vs_ldpc_mismatches_200": ldpc_mm, "arms": arm_cmp}
            ldpc_str = f"{ldpc_mm}/200" if ldpc_mm is not None else "SKIPPED(r!=10)"
            print(f"[PARITY GATE PASS {pn}/{b}/r{r}] wall={meta['wall_s']}s ldpc_mm={ldpc_str} | max_pred_diff={max(v['pred_diffs'] for v in arm_cmp.values())}/50k | max_err_delta={max(abs(v['err_delta']) for v in arm_cmp.values())}", flush=True)

    target_ds = (3,) if args.only_d3 else (3, 5)
    n_todo = sum(1 for d in target_ds for pn in patch_map[d] for b in BASES for r in SCORED_ROUNDS if f"{pn}_{b}_r{r}.npz" not in done_set)
    print(f"[PRODUCTION] Computing {n_todo} missing runs for d in {target_ds} (refresh_every=5)...", flush=True)
    n_done = 0
    all_meta = []
    t_prod = time.perf_counter()
    with ProcessPoolExecutor(max_workers=workers) as ex:
        for d in target_ds:
            for pn in patch_map[d]:
                t_p0 = time.perf_counter()
                p_added = 0
                for b in BASES:
                    for r in SCORED_ROUNDS:
                        fn = f"{pn}_{b}_r{r}.npz"
                        if fn in done_set:
                            continue
                        _, meta = decode_one_run(ex, workers, pn, d, b, r, prereg, vram_gb=vram_gb, save_ckpt=True)
                        all_meta.append(meta)
                        n_done += 1
                        p_added += 1
                        prod_el = time.perf_counter() - t_prod
                        eta_s = prod_el * (n_todo - n_done) / max(1, n_done)
                        print(f"  [{n_done:3d}/{n_todo}] {pn} (d={d}) {b}/r{r:<3d} {meta['wall_s']:6.1f}s rst={meta['jump_resets']} | prod_ETA={eta_s/3600:.2f}h", flush=True)
                        if (n_done % 5) == 0 or n_done == n_todo:
                            prog = {
                                "done": n_done, "total": n_todo,
                                "last_run": f"{pn}_{b}_r{r}",
                                "elapsed_s": round(time.perf_counter() - t_all, 1),
                                "prod_elapsed_s": round(prod_el, 1),
                                "eta_s": round(eta_s, 1),
                            }
                            PROG_JSON.write_text(json.dumps(prog, indent=2))
                            pack_tar_atomic(CKPT_TAR, [PROG_JSON])
                            print(f"  [CKPT REFRESH] {n_done}/{n_todo} -> {CKPT_TAR.name} ({CKPT_TAR.stat().st_size} B)", flush=True)
                if p_added > 0:
                    print(f"[PATCH DONE {pn} (d={d})] +{p_added} runs in {time.perf_counter()-t_p0:.1f}s | {n_done}/{n_todo}", flush=True)

    report = {
        "gpu": torch.cuda.get_device_name(0),
        "workers": workers,
        "parity_gate_cuda_vs_mlx": parity_gate,
        "n_new_runs": n_done,
        "total_wall_s": round(time.perf_counter() - t_all, 1),
        "runs_meta": all_meta,
    }
    REPORT_JSON.write_text(json.dumps(report, indent=2))
    pack_tar_atomic(FINAL_TAR, [REPORT_JSON, PROG_JSON])
    print(f"[ALL DONE] {n_done}/{n_todo} new runs saved in {FINAL_TAR} (wall={report['total_wall_s']/60:.1f} min)", flush=True)


if __name__ == "__main__":
    main()
