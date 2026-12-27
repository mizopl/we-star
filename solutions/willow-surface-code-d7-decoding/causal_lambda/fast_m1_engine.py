#!/usr/bin/env python3
"""
Willow v2.2 Fast Single-Arm (`M=1`) Causal Sum-Product EBP Engine (Apple Silicon MLX & NVIDIA CUDA).

Bit-exact single-arm production engine (`ca_ebp_T60` only) relative to `causal_lambda/run_causal_lambda.py`:
  1. Evaluates a single causal EBP arm (`M=1`) instead of the 12-arm comparator sweep.
  2. Uploads static CSR Tanner graph topology to GPU ONCE per `(patch, basis, r)` and updates
     only `src_llr` per `1,000`-shot causal block (`50` blocks/run).
  3. Pipelines `eval_every=6` BP iterations per `mx.eval()` sync on Metal GPU (fixed `T=60`, no early-exit stalls).
  4. Uses direct C++ `pymatching._cpp_pymatching.sparse_column_check_matrix_to_matching_graph` with
     pre-cleaned `int32` CSC `H_oo`, pre-converted `F_oa`, reused `Matching` wrapper, and a bit-exact
     empty-syndrome shortcut (`if not np.any(sy_eff): preds[i] = bo; continue`).

Note on throughput framing: on 4 benchmark runs (`200,000` shots), this single-arm `M=1` pipeline with
`8` CPU MWPM workers reduces end-to-end wall time by `13.98x` (`110.0s` vs. `1,537.6s`) relative to the
`v2.1` `12`-arm comparator sweep (`4` workers; note `v2.1`'s two `d=3` reference runs used Colab CUDA while
`v2.2` ran on local M5 Max MLX; the same-hardware M5 Max `d=5` ratio is `10.86x`, `91.39s` vs. `992.8s`).
This is a pipeline wall-time reduction, NOT an algorithmic EBP speedup.
Zero scored-shot labels, zero future shots, zero `measurements.b8` / `sweep_bits.b8`.
"""
from __future__ import annotations

import os
import pathlib
import sys
from concurrent.futures import ProcessPoolExecutor
from typing import Optional

for _k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_k] = "1"

import numpy as np
import pymatching
import stim

try:
    import pymatching._cpp_pymatching as _cpp_pm
except Exception:
    _cpp_pm = None

PKG_DIR = pathlib.Path(__file__).resolve().parents[1]
if str(PKG_DIR) not in sys.path:
    sys.path.insert(0, str(PKG_DIR))


def get_macos_thermal_state() -> int:
    """Return macOS NSProcessInfo.thermalState (0=Nominal..3=Critical), or -1 on non-macOS hosts."""
    if sys.platform != "darwin":
        return -1
    try:
        import ctypes
        import ctypes.util

        objc = ctypes.cdll.LoadLibrary(ctypes.util.find_library("objc"))
        ctypes.cdll.LoadLibrary("/System/Library/Frameworks/Foundation.framework/Foundation")
        objc.objc_getClass.restype = ctypes.c_void_p
        objc.objc_getClass.argtypes = [ctypes.c_char_p]
        objc.sel_registerName.restype = ctypes.c_void_p
        objc.sel_registerName.argtypes = [ctypes.c_char_p]
        mo = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
        mi = ctypes.CFUNCTYPE(ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
        return int(
            mi(
                mo(objc.objc_getClass(b"NSProcessInfo"), objc.sel_registerName(b"processInfo")),
                objc.sel_registerName(b"thermalState"),
            )
        )
    except Exception:
        return -1


def _prep_fast_mwpm_matrices(g: dict):
    H_oo = g["H_oo"].copy()
    H_oo.indices = H_oo.indices.astype(np.int32)
    H_oo.indptr = H_oo.indptr.astype(np.int32)
    H_oo.eliminate_zeros()
    F_oa = g["F_oa"].tocsc()
    F_oa.eliminate_zeros()
    return H_oo, F_oa


def _mwpm_fast_worker(args):
    syn_obs, W_obs, H_oo, F_oa, obs_is_L, u_loc, v_loc = args
    n = syn_obs.shape[0]
    preds = np.zeros(n, dtype=np.uint8)
    neg1 = np.full(H_oo.shape[1], -1.0, dtype=np.float64)
    use_cpp = _cpp_pm is not None and hasattr(_cpp_pm, "sparse_column_check_matrix_to_matching_graph")
    pm = pymatching.Matching.__new__(pymatching.Matching) if use_cpp else None
    for i in range(n):
        w = W_obs[i].astype(np.float64)
        sy = syn_obs[i]
        neg = w < 0.0
        w_abs = np.maximum(1e-7, np.abs(w))
        if np.any(neg):
            nc = np.flatnonzero(neg)
            xv = np.zeros(sy.shape[0], dtype=np.uint8)
            np.bitwise_xor.at(xv, u_loc[nc], 1)
            vnc = v_loc[nc]
            vnc = vnc[vnc >= 0]
            if len(vnc) > 0:
                np.bitwise_xor.at(xv, vnc, 1)
            sy_eff = sy ^ xv
            bo = int(np.sum(obs_is_L[nc])) & 1
        else:
            sy_eff = sy
            bo = 0
        if not np.any(sy_eff):
            preds[i] = bo
            continue
        if use_cpp:
            try:
                pm._matching_graph = _cpp_pm.sparse_column_check_matrix_to_matching_graph(
                    H_oo, w_abs, neg1, "smallest-weight", False, 1, None, None, F_oa
                )
                preds[i] = (int(pm.decode(sy_eff)[0]) & 1) ^ bo
                continue
            except (TypeError, AttributeError):
                use_cpp = False
        pm_pub = pymatching.Matching.from_check_matrix(
            H_oo, weights=w_abs, faults_matrix=F_oa, merge_strategy="smallest-weight"
        )
        preds[i] = (int(pm_pub.decode(sy_eff)[0]) & 1) ^ bo
    return preds


class _BaseFastEbpRunner:
    backend_name: str = "unknown"

    def decode_mwpm_pool(self, ex: Optional[ProcessPoolExecutor], workers: int, syn_obs: np.ndarray, W_obs: np.ndarray) -> np.ndarray:
        n = syn_obs.shape[0]
        if n == 0:
            return np.zeros(0, dtype=np.uint8)
        if ex is None or workers <= 1 or n < 32:
            return _mwpm_fast_worker((syn_obs, W_obs, self.H_oo, self.F_oa, self.obs_is_L, self.obs_u_loc, self.obs_v_loc))
        ch = max(32, (n + workers * 3 - 1) // (workers * 3))
        tasks = [
            (syn_obs[s0 : s0 + ch], W_obs[s0 : s0 + ch], self.H_oo, self.F_oa, self.obs_is_L, self.obs_u_loc, self.obs_v_loc)
            for s0 in range(0, n, ch)
        ]
        return np.concatenate(list(ex.map(_mwpm_fast_worker, tasks)))


class FastMlxEbpRunner(_BaseFastEbpRunner):
    """Apple Silicon Metal/MLX single-arm `T=60` EBP runner with static GPU topology upload."""

    backend_name = "mlx_fp32_fast_m1"

    def __init__(self, dem_ref: stim.DetectorErrorModel, n_iters: int = 60, eval_every: int = 6):
        import mlx.core as mx
        from ebp_lib import parse_dem_obs_graph
        from causal_lambda.bp_kernels_mlx import (
            K_EBP_DET_CHECK,
            K_EBP_INIT_Z2G,
            K_EBP_MAP_CHECK,
            K_EBP_X2G,
            K_EBP_Z2G,
            _ceil256,
            _f2u,
            parse_bm_graph,
        )
        from causal_lambda.run_causal_lambda import FastDemGraphUpdater

        mx.set_cache_limit(2 * 1024**3)
        self._mx = mx
        self._f2u = _f2u
        self._kernels = (K_EBP_INIT_Z2G, K_EBP_MAP_CHECK, K_EBP_DET_CHECK, K_EBP_X2G, K_EBP_Z2G)

        self.upd = FastDemGraphUpdater(dem_ref, parse_dem_obs_graph, parse_bm_graph)
        g = self.upd.g_base
        self.g = g
        self.n_iters = int(n_iters)
        self.eval_every = int(eval_every)

        self.V = g["V"]
        self.n_src = g["n_src"]
        self.n_tgt = g["n_tgt"]
        self.n_sg = g["n_sg"]
        self.n_dx = g["n_dx"]
        self.n_obs_e = len(g["obs_eids"])
        self.g_src = _ceil256(self.n_src)
        self.g_tgt = _ceil256(self.n_tgt)
        self.g_det = _ceil256(self.V)

        assert int(np.diff(g["g2s_ptr"]).max()) <= 64
        assert int(np.diff(g["d2x_ptr"]).max()) <= 48

        self.s2g_ptr_mx = mx.array(g["s2g_ptr"], dtype=mx.int32)
        self.g2s_ptr_mx = mx.array(g["g2s_ptr"], dtype=mx.int32)
        self.sg_to_gs_mx = mx.array(g["sg_to_gs"], dtype=mx.int32)
        self.gs_to_sg_mx = mx.array(g["gs_to_sg"], dtype=mx.int32)
        self.d2x_ptr_mx = mx.array(g["d2x_ptr"], dtype=mx.int32)
        self.d2x_idx_mx = mx.array(g["d2x_idx"], dtype=mx.int32)
        self.x_dslot0_mx = mx.array(g["x_dslot0"], dtype=mx.int32)
        self.x_dslot1_mx = mx.array(g["x_dslot1"], dtype=mx.int32)
        self.obs_eids_mx = mx.array(g["obs_eids"], dtype=mx.int32)
        self.meta_x2g = mx.array([self.n_tgt, self.n_dx], dtype=mx.int32)

        self.H_oo, self.F_oa = _prep_fast_mwpm_matrices(g)
        self.obs_is_L = g["obs_is_L"]
        self.obs_u_loc = g["obs_u_loc"]
        self.obs_v_loc = g["obs_v_loc"]
        self.obs_dets = g["obs_dets"]
        self._meta_cache = {}

    def _get_metas(self, damp: float, prior_scale: float):
        mx = self._mx
        key = (float(damp), float(prior_scale))
        m = self._meta_cache.get(key)
        if m is None:
            ps_u = self._f2u(prior_scale)
            dm_u = self._f2u(damp)
            m = (
                mx.array([self.n_src, self.n_sg, ps_u], dtype=mx.int32),
                mx.array([self.n_src, self.n_sg, ps_u], dtype=mx.int32),
                [mx.array([self.n_tgt, self.n_sg, it, dm_u], dtype=mx.int32) for it in range(self.n_iters)],
                [mx.array([self.V, self.n_tgt, self.n_dx, it, dm_u], dtype=mx.int32) for it in range(self.n_iters)],
            )
            self._meta_cache[key] = m
        return m

    def ebp_llr(self, probs_k: Optional[np.ndarray] = None) -> np.ndarray:
        if probs_k is None:
            return self.g["src_llr"]
        return self.upd.make_ebp_graph(probs_k)["src_llr"]

    def run_ebp(
        self,
        dets_u8: np.ndarray,
        src_llr: np.ndarray,
        damp: float,
        prior_scale: float,
        vram_gb: float = 3.0,
    ) -> np.ndarray:
        mx = self._mx
        K_INIT, K_MAP, K_DET, K_X2G, K_Z2G = self._kernels
        n_shots = dets_u8.shape[0]
        bps = (2 * self.n_sg + 2 * self.n_dx + 3 * self.n_tgt + self.V) * 4
        B_max = max(16, min(1024, n_shots, int((vram_gb * 1e9) // max(1, bps))))
        if B_max >= 32:
            B_max = (B_max // 32) * 32

        src_llr_mx = mx.array(np.ascontiguousarray(src_llr, dtype=np.float32), dtype=mx.float32)
        meta_init, meta_z2g, meta_maps, meta_dets = self._get_metas(damp, prior_scale)
        out = np.empty((n_shots, self.n_obs_e), dtype=np.float16)

        for s0 in range(0, n_shots, B_max):
            s1 = min(n_shots, s0 + B_max)
            bs = s1 - s0
            syn = mx.array(np.ascontiguousarray(dets_u8[s0:s1], dtype=np.uint8), dtype=mx.uint8)
            z2g = K_INIT(
                inputs=[src_llr_mx, self.s2g_ptr_mx, meta_init],
                grid=(self.g_src, bs, 1), threadgroup=(256, 1, 1),
                output_shapes=[(bs, self.n_sg)], output_dtypes=[mx.float32],
            )[0]
            g2z = mx.zeros((bs, self.n_sg), dtype=mx.float32)
            x2g = mx.zeros((bs, self.n_tgt), dtype=mx.float32)
            g2x = mx.zeros((bs, self.n_tgt), dtype=mx.float32)
            c2x = mx.zeros((bs, self.n_dx), dtype=mx.float32)
            mx.eval(z2g, g2z, x2g, g2x, c2x)
            for it in range(self.n_iters):
                g2x, g2z = K_MAP(
                    inputs=[z2g, x2g, g2x, g2z, self.g2s_ptr_mx, self.gs_to_sg_mx, meta_maps[it]],
                    grid=(self.g_tgt, bs, 1), threadgroup=(256, 1, 1),
                    output_shapes=[(bs, self.n_tgt), (bs, self.n_sg)], output_dtypes=[mx.float32, mx.float32],
                )
                c2x = K_DET(
                    inputs=[syn, g2x, c2x, self.d2x_ptr_mx, self.d2x_idx_mx, self.x_dslot0_mx, self.x_dslot1_mx, meta_dets[it]],
                    grid=(self.g_det, bs, 1), threadgroup=(256, 1, 1),
                    output_shapes=[(bs, self.n_dx)], output_dtypes=[mx.float32],
                )[0]
                x2g = K_X2G(
                    inputs=[c2x, self.x_dslot0_mx, self.x_dslot1_mx, self.meta_x2g],
                    grid=(self.g_tgt, bs, 1), threadgroup=(256, 1, 1),
                    output_shapes=[(bs, self.n_tgt)], output_dtypes=[mx.float32],
                )[0]
                z2g = K_Z2G(
                    inputs=[src_llr_mx, self.s2g_ptr_mx, self.sg_to_gs_mx, g2z, meta_z2g],
                    grid=(self.g_src, bs, 1), threadgroup=(256, 1, 1),
                    output_shapes=[(bs, self.n_sg)], output_dtypes=[mx.float32],
                )[0]
                if ((it + 1) % self.eval_every) == 0 or it == self.n_iters - 1:
                    mx.eval(g2x, g2z, c2x, x2g, z2g)
            sel = mx.take(g2x, self.obs_eids_mx, axis=1).astype(mx.float16)
            mx.eval(sel)
            out[s0:s1] = np.array(sel, copy=False)
            del z2g, g2z, x2g, g2x, c2x, syn, sel
        del src_llr_mx
        return out

    def clear_cache(self) -> None:
        self._mx.clear_cache()


class FastCudaEbpRunner(_BaseFastEbpRunner):
    """NVIDIA CUDA single-arm `T=60` EBP runner backed by `causal_lambda.bp_kernels_torch.CudaTopologyCache`."""

    backend_name = "pytorch_cuda_fp32_fast_m1"

    def __init__(self, dem_ref: stim.DetectorErrorModel, n_iters: int = 60, eval_every: int = 6):
        import torch
        from causal_lambda.bp_kernels_torch import CudaTopologyCache, get_cuda_ext

        get_cuda_ext()
        self._torch = torch
        self._cache = CudaTopologyCache(dem_ref)
        self.g = self._cache.g_base
        self.n_iters = int(n_iters)
        self.H_oo, self.F_oa = _prep_fast_mwpm_matrices(self.g)
        self.obs_is_L = self.g["obs_is_L"]
        self.obs_u_loc = self.g["obs_u_loc"]
        self.obs_v_loc = self.g["obs_v_loc"]
        self.obs_dets = self.g["obs_dets"]

    def ebp_llr(self, probs_k: Optional[np.ndarray] = None) -> np.ndarray:
        return self._cache.ebp_llr() if probs_k is None else self._cache.ebp_llr(probs_k)

    def run_ebp(
        self,
        dets_u8: np.ndarray,
        src_llr: np.ndarray,
        damp: float,
        prior_scale: float,
        vram_gb: float = 3.0,
    ) -> np.ndarray:
        return self._cache.run_ebp(
            dets_u8, src_llr, snap_iters=(self.n_iters,), damp=damp, prior_scale=prior_scale, vram_gb=vram_gb
        )[self.n_iters]

    def clear_cache(self) -> None:
        self._torch.cuda.empty_cache()


def create_fast_ebp_runner(
    dem_ref: stim.DetectorErrorModel, backend: str = "auto", n_iters: int = 60, eval_every: int = 6
) -> _BaseFastEbpRunner:
    if backend == "auto":
        try:
            import mlx.core as _mx
            if getattr(getattr(_mx, "metal", None), "is_available", lambda: False)():
                backend = "mlx"
        except Exception:
            pass
    if backend == "auto":
        try:
            import torch as _torch
            if _torch.cuda.is_available():
                backend = "cuda"
        except Exception:
            pass
    if backend == "auto":
        raise RuntimeError("Neither Apple Silicon Metal (`mlx`) nor NVIDIA CUDA (`torch.cuda`) is available.")
    if backend == "mlx":
        return FastMlxEbpRunner(dem_ref, n_iters=n_iters, eval_every=eval_every)
    if backend == "cuda":
        return FastCudaEbpRunner(dem_ref, n_iters=n_iters, eval_every=eval_every)
    raise ValueError(f"Unsupported backend: {backend!r}")
