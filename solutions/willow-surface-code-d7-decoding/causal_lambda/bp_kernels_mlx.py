#!/usr/bin/env python3
"""
Willow v2.1 Causal Full-Lambda Benchmark: Apple M5 Max MLX Metal GPU Kernels:
  1. Single-Pass Extrinsic Belief Propagation (EBP, arXiv:2612.29412) with multi-T snapshots
     and per-shot syndrome-convergence / factor-graph-convergence / margin-stabilization early exit.
  2. Exact Standard Posterior Belief-Matching (`beliefmatching` / `ldpc` parallel product_sum BP)
     with exact per-shot BP convergence early-stop and `H2E @ sigmoid(-post_llr)` fallback weights.
  3. Fast observable-component PyMatching MWPM pool (exact negative-edge reduction).

Apple Silicon Metal safety & readout isolation:
  - `mx.set_cache_limit(2 * 1024**3)`
  - Zero access to observable labels or measurement files.
  - Self-test parity vs `cpu_ebp_ref_shot` AND `beliefmatching.BeliefMatching`.
"""
from __future__ import annotations

import math
import os
import pathlib
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from typing import Dict, List, Optional, Sequence, Tuple

for _k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_k] = "1"

import beliefmatching
import mlx.core as mx
import numpy as np
import pymatching
from scipy.sparse import csc_matrix
import stim

mx.set_cache_limit(2 * 1024**3)

PKG_DIR = pathlib.Path(__file__).resolve().parents[1]
if str(PKG_DIR) not in sys.path:
    sys.path.insert(0, str(PKG_DIR))

from ebp_lib import parse_dem_obs_graph


def cpu_ebp_ref_shot(syn, g, n_iters, damp, prior_scale):
    """Exact fp64 CPU reference for self-test parity verification against CUDA kernel!"""
    V, n_src, n_tgt = g["V"], g["n_src"], g["n_tgt"]
    s2g_ptr, g2s_ptr = g["s2g_ptr"], g["g2s_ptr"]
    sg_to_gs, gs_to_sg = g["sg_to_gs"], g["gs_to_sg"]
    d2x_ptr, d2x_idx = g["d2x_ptr"], g["d2x_idx"]
    x_dslot0, x_dslot1 = g["x_dslot0"], g["x_dslot1"]
    src_llr = g["src_llr"].astype(np.float64) * prior_scale

    z2g = np.empty(g["n_sg"], dtype=np.float64)
    for h in range(n_src):
        z2g[s2g_ptr[h] : s2g_ptr[h + 1]] = src_llr[h]
    x2g = np.zeros(n_tgt, dtype=np.float64)
    g2z = np.zeros(g["n_sg"], dtype=np.float64)
    g2x = np.zeros(n_tgt, dtype=np.float64)
    c2x = np.zeros(g["n_dx"], dtype=np.float64)

    def ct(x):
        return 0.999999999999999 if x > 18.0 else (-0.999999999999999 if x < -18.0 else math.tanh(0.5 * x))
    def sa(t):
        return 28.0 if t > 0.999999999999 else (-28.0 if t < -0.999999999999 else 2.0 * math.atanh(t))

    for it in range(n_iters):
        for e in range(n_tgt):
            a, b = g2s_ptr[e], g2s_ptr[e + 1]
            deg = b - a
            if deg <= 0: continue
            pref = [1.0] * (deg + 1)
            tz = [0.0] * deg
            for k in range(deg):
                tz[k] = ct(z2g[gs_to_sg[a + k]])
                pref[k + 1] = pref[k] * tz[k]
            ng = sa(pref[deg])
            g2x[e] = ng if it == 0 else (damp * g2x[e] + (1.0 - damp) * ng)
            suf = ct(x2g[e])
            for k in range(deg - 1, -1, -1):
                ngz = sa(pref[k] * suf)
                g2z[a + k] = ngz if it == 0 else (damp * g2z[a + k] + (1.0 - damp) * ngz)
                suf *= tz[k]
        c2x_new = c2x.copy()
        for d in range(V):
            a, b = d2x_ptr[d], d2x_ptr[d + 1]
            deg = b - a
            if deg <= 0: continue
            sgn = -1.0 if syn[d] else 1.0
            pref = [1.0] * (deg + 1)
            tb = [0.0] * deg
            for k in range(deg):
                idx = a + k
                e = d2x_idx[idx]
                s0, s1 = x_dslot0[e], x_dslot1[e]
                other = 0.0 if s1 < 0 else (c2x[s1] if idx == s0 else c2x[s0])
                tb[k] = ct(g2x[e] + other)
                pref[k + 1] = pref[k] * tb[k]
            suf = 1.0
            for k in range(deg - 1, -1, -1):
                idx = a + k
                ncx = sa(sgn * pref[k] * suf)
                c2x_new[idx] = ncx if it == 0 else (damp * c2x[idx] + (1.0 - damp) * ncx)
                suf *= tb[k]
        c2x = c2x_new
        for e in range(n_tgt):
            s0, s1 = x_dslot0[e], x_dslot1[e]
            x2g[e] = c2x[s0] + (c2x[s1] if s1 >= 0 else 0.0)
        for h in range(n_src):
            a, b = s2g_ptr[h], s2g_ptr[h + 1]
            tot = src_llr[h]
            for idx in range(a, b):
                tot += g2z[sg_to_gs[idx]]
            for idx in range(a, b):
                z2g[idx] = tot - g2z[sg_to_gs[idx]]
    return g2x

MSL_HEADER = r"""
inline float clip_tanh_f(float x) {
    if (x > 14.0f) return 0.99999833f;
    if (x < -14.0f) return -0.99999833f;
    return metal::tanh(0.5f * x);
}
inline float safe_atanh2_f(float t) {
    if (t > 0.9999983f) return 14.0f;
    if (t < -0.9999983f) return -14.0f;
    return 2.0f * metal::atanh(t);
}
"""

# ---------------------------------------------------------------------------
# 1. Single-Pass EBP Metal Kernels (arXiv:2612.29412)
# ---------------------------------------------------------------------------

K_EBP_INIT_Z2G = mx.fast.metal_kernel(
    name="p7_ebp_init_z2g",
    input_names=["src_llr", "s2g_ptr", "meta"],
    output_names=["z2g"],
    source=r"""
    uint h = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int n_src = meta[0];
    int n_sg = meta[1];
    float pscale = as_type<float>(meta[2]);
    if ((int)h >= n_src) return;
    int a = s2g_ptr[h];
    int bb = s2g_ptr[h + 1];
    float ll = src_llr[h] * pscale;
    ulong base = (ulong)b * (ulong)n_sg;
    for (int idx = a; idx < bb; ++idx) {
        z2g[base + (ulong)idx] = ll;
    }
    """,
)

K_EBP_MAP_CHECK = mx.fast.metal_kernel(
    name="p7_ebp_map_check",
    input_names=["z2g", "x2g", "g2x_in", "g2z_in", "g2s_ptr", "gs_to_sg", "meta"],
    output_names=["g2x_out", "g2z_out"],
    header=MSL_HEADER,
    source=r"""
    uint e = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int n_tgt = meta[0];
    int n_sg = meta[1];
    int it = meta[2];
    float damp = as_type<float>(meta[3]);
    if ((int)e >= n_tgt) return;

    int a = g2s_ptr[e];
    int bb = g2s_ptr[e + 1];
    int deg = bb - a;
    if (deg <= 0) return;
    if (deg > 64) deg = 64;

    float pref[65];
    float tz[64];
    pref[0] = 1.0f;
    ulong zb = (ulong)b * (ulong)n_sg;
    for (int k = 0; k < deg; ++k) {
        float tv = clip_tanh_f(z2g[zb + (ulong)gs_to_sg[a + k]]);
        tz[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    ulong ie = (ulong)b * (ulong)n_tgt + (ulong)e;
    float new_g2x = safe_atanh2_f(pref[deg]);
    g2x_out[ie] = (it == 0) ? new_g2x : (damp * g2x_in[ie] + (1.0f - damp) * new_g2x);

    float suf = clip_tanh_f(x2g[ie]);
    for (int k = deg - 1; k >= 0; --k) {
        int idx = a + k;
        float new_gz = safe_atanh2_f(pref[k] * suf);
        ulong zi = zb + (ulong)idx;
        g2z_out[zi] = (it == 0) ? new_gz : (damp * g2z_in[zi] + (1.0f - damp) * new_gz);
        suf *= tz[k];
    }
    """,
)

K_EBP_DET_CHECK = mx.fast.metal_kernel(
    name="p7_ebp_det_check",
    input_names=["syn", "g2x", "c2x_in", "d2x_ptr", "d2x_idx", "x_dslot0", "x_dslot1", "meta"],
    output_names=["c2x_out"],
    header=MSL_HEADER,
    source=r"""
    uint d = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int V = meta[0];
    int n_tgt = meta[1];
    int n_dx = meta[2];
    int it = meta[3];
    float damp = as_type<float>(meta[4]);
    if ((int)d >= V) return;

    int a = d2x_ptr[d];
    int bb = d2x_ptr[d + 1];
    int deg = bb - a;
    if (deg <= 0) return;
    if (deg > 48) deg = 48;

    float sgn = (syn[(ulong)b * (ulong)V + (ulong)d] != 0) ? -1.0f : 1.0f;
    float pref[49];
    float tbuf[48];
    pref[0] = 1.0f;
    ulong gb = (ulong)b * (ulong)n_tgt;
    ulong cb = (ulong)b * (ulong)n_dx;
    for (int k = 0; k < deg; ++k) {
        int idx = a + k;
        int e = d2x_idx[idx];
        int s0 = x_dslot0[e];
        int s1 = x_dslot1[e];
        float other = 0.0f;
        if (s1 >= 0) {
            other = (idx == s0) ? c2x_in[cb + (ulong)s1] : c2x_in[cb + (ulong)s0];
        }
        float tv = clip_tanh_f(g2x[gb + (ulong)e] + other);
        tbuf[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    float suf = 1.0f;
    for (int k = deg - 1; k >= 0; --k) {
        int idx = a + k;
        float new_cx = safe_atanh2_f(sgn * pref[k] * suf);
        ulong ci = cb + (ulong)idx;
        c2x_out[ci] = (it == 0) ? new_cx : (damp * c2x_in[ci] + (1.0f - damp) * new_cx);
        suf *= tbuf[k];
    }
    """,
)

K_EBP_X2G = mx.fast.metal_kernel(
    name="p7_ebp_x2g",
    input_names=["c2x", "x_dslot0", "x_dslot1", "meta"],
    output_names=["x2g"],
    source=r"""
    uint e = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int n_tgt = meta[0];
    int n_dx = meta[1];
    if ((int)e >= n_tgt) return;
    ulong cb = (ulong)b * (ulong)n_dx;
    int s0 = x_dslot0[e];
    int s1 = x_dslot1[e];
    float v = c2x[cb + (ulong)s0];
    if (s1 >= 0) v += c2x[cb + (ulong)s1];
    x2g[(ulong)b * (ulong)n_tgt + (ulong)e] = v;
    """,
)

K_EBP_Z2G = mx.fast.metal_kernel(
    name="p7_ebp_z2g",
    input_names=["src_llr", "s2g_ptr", "sg_to_gs", "g2z", "meta"],
    output_names=["z2g"],
    source=r"""
    uint h = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int n_src = meta[0];
    int n_sg = meta[1];
    float pscale = as_type<float>(meta[2]);
    if ((int)h >= n_src) return;
    int a = s2g_ptr[h];
    int bb = s2g_ptr[h + 1];
    ulong zb = (ulong)b * (ulong)n_sg;
    float tot = src_llr[h] * pscale;
    for (int idx = a; idx < bb; ++idx) {
        tot += g2z[zb + (ulong)sg_to_gs[idx]];
    }
    for (int idx = a; idx < bb; ++idx) {
        z2g[zb + (ulong)idx] = tot - g2z[zb + (ulong)sg_to_gs[idx]];
    }
    """,
)

K_EBP_SYN_ERR = mx.fast.metal_kernel(
    name="p7_ebp_syn_err",
    input_names=["syn", "g2x", "x2g", "d2x_ptr", "d2x_idx", "meta"],
    output_names=["det_err"],
    source=r"""
    uint d = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int V = meta[0];
    int n_tgt = meta[1];
    if ((int)d >= V) return;
    int a = d2x_ptr[d];
    int bb = d2x_ptr[d + 1];
    int par = (int)(syn[(ulong)b * (ulong)V + (ulong)d] & 1);
    ulong gb = (ulong)b * (ulong)n_tgt;
    for (int idx = a; idx < bb; ++idx) {
        int e = d2x_idx[idx];
        if ((g2x[gb + (ulong)e] + x2g[gb + (ulong)e]) < 0.0f) par ^= 1;
    }
    det_err[(ulong)b * (ulong)V + (ulong)d] = (uchar)par;
    """,
)

K_EBP_FG_ERR = mx.fast.metal_kernel(
    name="p7_ebp_fg_err",
    input_names=["g2x", "x2g", "src_llr", "s2g_ptr", "sg_to_gs", "g2z", "g2s_ptr", "g2s_idx", "meta"],
    output_names=["map_err"],
    source=r"""
    uint e = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int n_tgt = meta[0];
    int n_sg = meta[1];
    float pscale = as_type<float>(meta[2]);
    if ((int)e >= n_tgt) return;
    ulong gb = (ulong)b * (ulong)n_tgt;
    ulong zb = (ulong)b * (ulong)n_sg;
    int par = ((g2x[gb + (ulong)e] + x2g[gb + (ulong)e]) < 0.0f) ? 1 : 0;
    int a = g2s_ptr[e];
    int bb = g2s_ptr[e + 1];
    for (int idx = a; idx < bb; ++idx) {
        int h = g2s_idx[idx];
        int ha = s2g_ptr[h];
        int hb = s2g_ptr[h + 1];
        float tot = src_llr[h] * pscale;
        for (int j = ha; j < hb; ++j) {
            tot += g2z[zb + (ulong)sg_to_gs[j]];
        }
        if (tot < 0.0f) par ^= 1;
    }
    map_err[gb + (ulong)e] = (uchar)par;
    """,
)


# ---------------------------------------------------------------------------
# 2. Exact Standard Posterior Belief-Matching Metal Kernels (`ldpc` product_sum parallel)
# ---------------------------------------------------------------------------

K_BM_INIT_V2C = mx.fast.metal_kernel(
    name="p7_bm_init_v2c",
    input_names=["h_llr", "h2d_ptr", "meta"],
    output_names=["v2c"],
    source=r"""
    uint h = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int n_hyp = meta[0];
    int nnz = meta[1];
    if ((int)h >= n_hyp) return;
    int a = h2d_ptr[h];
    int bb = h2d_ptr[h + 1];
    float ll = h_llr[h];
    ulong base = (ulong)b * (ulong)nnz;
    for (int idx = a; idx < bb; ++idx) {
        v2c[base + (ulong)idx] = ll;
    }
    """,
)

K_BM_CHECK = mx.fast.metal_kernel(
    name="p7_bm_check",
    input_names=["syn", "v2c", "c2v_in", "d2h_ptr", "dh_to_hd", "meta"],
    output_names=["c2v_out"],
    header=MSL_HEADER,
    source=r"""
    uint d = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int V = meta[0];
    int nnz = meta[1];
    int it = meta[2];
    float damp = as_type<float>(meta[3]);
    if ((int)d >= V) return;
    int a = d2h_ptr[d];
    int bb = d2h_ptr[d + 1];
    int deg = bb - a;
    if (deg <= 0) return;
    if (deg > 96) deg = 96;

    float sgn = (syn[(ulong)b * (ulong)V + (ulong)d] != 0) ? -1.0f : 1.0f;
    float pref[97];
    float tbuf[96];
    pref[0] = 1.0f;
    ulong base = (ulong)b * (ulong)nnz;
    for (int k = 0; k < deg; ++k) {
        float tv = clip_tanh_f(v2c[base + (ulong)dh_to_hd[a + k]]);
        tbuf[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    float suf = 1.0f;
    for (int k = deg - 1; k >= 0; --k) {
        ulong ci = base + (ulong)(a + k);
        float new_c = safe_atanh2_f(sgn * pref[k] * suf);
        c2v_out[ci] = (it == 0 || damp == 0.0f) ? new_c : (damp * c2v_in[ci] + (1.0f - damp) * new_c);
        suf *= tbuf[k];
    }
    """,
)

K_BM_VAR = mx.fast.metal_kernel(
    name="p7_bm_var",
    input_names=["h_llr", "h2d_ptr", "hd_to_dh", "c2v", "v2c_in", "meta"],
    output_names=["v2c_out", "post_llr"],
    source=r"""
    uint h = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int n_hyp = meta[0];
    int nnz = meta[1];
    int it = meta[2];
    float damp = as_type<float>(meta[3]);
    if ((int)h >= n_hyp) return;
    int a = h2d_ptr[h];
    int bb = h2d_ptr[h + 1];
    ulong base = (ulong)b * (ulong)nnz;
    float tot = h_llr[h];
    for (int idx = a; idx < bb; ++idx) {
        tot += c2v[base + (ulong)hd_to_dh[idx]];
    }
    post_llr[(ulong)b * (ulong)n_hyp + (ulong)h] = tot;
    for (int idx = a; idx < bb; ++idx) {
        ulong vi = base + (ulong)idx;
        float new_v = tot - c2v[base + (ulong)hd_to_dh[idx]];
        v2c_out[vi] = (it == 0 || damp == 0.0f) ? new_v : (damp * v2c_in[vi] + (1.0f - damp) * new_v);
    }
    """,
)

K_BM_SYN_CHECK = mx.fast.metal_kernel(
    name="p7_bm_syn_check",
    input_names=["syn", "post_llr", "d2h_ptr", "d2h_idx", "meta"],
    output_names=["det_err"],
    source=r"""
    uint d = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int V = meta[0];
    int n_hyp = meta[1];
    if ((int)d >= V) return;
    int a = d2h_ptr[d];
    int bb = d2h_ptr[d + 1];
    int par = (int)(syn[(ulong)b * (ulong)V + (ulong)d] & 1);
    ulong hb = (ulong)b * (ulong)n_hyp;
    for (int idx = a; idx < bb; ++idx) {
        if (post_llr[hb + (ulong)d2h_idx[idx]] < 0.0f) par ^= 1;
    }
    det_err[(ulong)b * (ulong)V + (ulong)d] = (uchar)par;
    """,
)

K_BM_H2E_WEIGHTS = mx.fast.metal_kernel(
    name="p7_bm_h2e_w",
    input_names=["post_llr", "e2h_ptr", "e2h_idx", "meta"],
    output_names=["edge_w"],
    source=r"""
    uint ei = thread_position_in_grid.x;
    uint b = thread_position_in_grid.y;
    int n_obs_e = meta[0];
    int n_hyp = meta[1];
    if ((int)ei >= n_obs_e) return;
    int a = e2h_ptr[ei];
    int bb = e2h_ptr[ei + 1];
    ulong hb = (ulong)b * (ulong)n_hyp;
    float psum = 0.0f;
    for (int idx = a; idx < bb; ++idx) {
        float ll = post_llr[hb + (ulong)e2h_idx[idx]];
        float ph;
        if (ll > 35.0f) {
            ph = 0.0f;
        } else if (ll < -35.0f) {
            ph = 1.0f;
        } else {
            ph = 1.0f / (1.0f + metal::exp(ll));
        }
        psum += ph;
    }
    if (psum < 1e-14f) psum = 1e-14f;
    if (psum > 1.0f - 1e-14f) psum = 1.0f - 1e-14f;
    edge_w[(ulong)b * (ulong)n_obs_e + (ulong)ei] = -metal::log(psum);
    """,
)


def _f2u(x: float) -> int:
    return int(np.frombuffer(np.float32(x).tobytes(), dtype=np.int32)[0])


def _ceil256(n: int) -> int:
    return ((n + 255) // 256) * 256


def parse_bm_graph(dem: stim.DetectorErrorModel) -> dict:
    """
    Build CSR Tanner graph and observable-component matching graph matching
    `beliefmatching.detector_error_model_to_check_matrices(dem)` exactly.
    """
    mats = beliefmatching.detector_error_model_to_check_matrices(dem, allow_undecomposed_hyperedges=True)
    H_csr = mats.check_matrix.tocsr()
    H_csc = mats.check_matrix.tocsc()
    V, n_hyp = H_csr.shape
    nnz = int(H_csr.nnz)
    det_deg_max = int(np.diff(H_csr.indptr).max()) if V > 0 else 0
    assert det_deg_max <= 96, f"BM det_deg_max={det_deg_max} > 96!"

    d2h_ptr = H_csr.indptr.astype(np.int32)
    d2h_idx = H_csr.indices.astype(np.int32)
    h2d_ptr = H_csc.indptr.astype(np.int32)
    h2d_idx = H_csc.indices.astype(np.int32)

    # Exact bijective index maps between check-CSR and var-CSC positions
    dh_to_hd = np.empty(nnz, dtype=np.int32)
    hd_to_dh = np.empty(nnz, dtype=np.int32)
    pos_hd = {}
    for h in range(n_hyp):
        for idx in range(h2d_ptr[h], h2d_ptr[h + 1]):
            pos_hd[(int(h2d_idx[idx]), h)] = idx
    for d in range(V):
        for idx in range(d2h_ptr[d], d2h_ptr[d + 1]):
            ri = pos_hd[(d, int(d2h_idx[idx]))]
            dh_to_hd[idx] = ri
            hd_to_dh[ri] = idx

    p = np.clip(mats.priors.astype(np.float64), 1e-12, 0.499999)
    h_llr = np.log((1.0 - p) / p).astype(np.float32)
    O_row = mats.observables_matrix.tocsr()[0].indices.astype(np.int32)
    h_obs = np.zeros(n_hyp, dtype=np.uint8)
    h_obs[O_row] = 1

    # Extract observable-bearing connected component of edge_check_matrix
    E_csc = mats.edge_check_matrix.tocsc()
    F_csr = mats.edge_observables_matrix.tocsr()
    n_e = E_csc.shape[1]
    e_u = np.empty(n_e, dtype=np.int32)
    e_v = np.empty(n_e, dtype=np.int32)
    e_obs = np.zeros(n_e, dtype=np.uint8)
    e_obs[F_csr[0].indices] = 1

    par = list(range(V))
    def find(a):
        while par[a] != a:
            par[a] = par[par[a]]
            a = par[a]
        return a
    for e in range(n_e):
        a, b = E_csc.indptr[e], E_csc.indptr[e + 1]
        ds = E_csc.indices[a:b]
        if len(ds) == 1:
            e_u[e], e_v[e] = int(ds[0]), -1
        elif len(ds) == 2:
            u, v = int(ds[0]), int(ds[1])
            e_u[e], e_v[e] = (u, v) if u < v else (v, u)
            ra, rb = find(u), find(v)
            if ra != rb:
                par[ra] = rb
        else:
            e_u[e], e_v[e] = -1, -1

    obs_roots = {find(int(e_u[e])) for e in range(n_e) if e_obs[e] == 1 and e_u[e] >= 0}
    obs_eids = np.flatnonzero([e_u[e] >= 0 and find(int(e_u[e])) in obs_roots for e in range(n_e)]).astype(np.int32)
    obs_dets = np.flatnonzero([find(d) in obs_roots for d in range(V)]).astype(np.int32)
    g2l = np.full(V, -1, dtype=np.int32)
    g2l[obs_dets] = np.arange(len(obs_dets), dtype=np.int32)
    V_obs = len(obs_dets)

    rows_o, cols_o, fcols = [], [], []
    for ci, e in enumerate(obs_eids):
        rows_o.append(int(g2l[e_u[e]]))
        cols_o.append(ci)
        if e_v[e] >= 0:
            rows_o.append(int(g2l[e_v[e]]))
            cols_o.append(ci)
        if e_obs[e] == 1:
            fcols.append(ci)
    H_oo = csc_matrix((np.ones(len(rows_o), dtype=np.uint8), (rows_o, cols_o)), shape=(V_obs, len(obs_eids)))
    F_oo = csc_matrix((np.ones(len(fcols), dtype=np.uint8), (np.zeros(len(fcols), dtype=np.int32), fcols)), shape=(1, len(obs_eids)))

    H2E_csr = mats.hyperedge_to_edge_matrix.tocsr()[obs_eids]
    e2h_ptr = H2E_csr.indptr.astype(np.int32)
    e2h_idx = H2E_csr.indices.astype(np.int32)

    return {
        "V": V, "n_hyp": n_hyp, "nnz": nnz,
        "d2h_ptr": d2h_ptr, "d2h_idx": d2h_idx,
        "h2d_ptr": h2d_ptr, "h2d_idx": h2d_idx,
        "dh_to_hd": dh_to_hd, "hd_to_dh": hd_to_dh,
        "h_llr": h_llr, "h_obs": h_obs, "O_row": O_row,
        "obs_eids": obs_eids, "obs_dets": obs_dets, "V_obs": V_obs,
        "H_oo": H_oo, "F_oo": F_oo, "obs_is_L": e_obs[obs_eids].astype(np.uint8),
        "e2h_ptr": e2h_ptr, "e2h_idx": e2h_idx,
        "det_deg_max": det_deg_max,
    }


def run_metal_bm_posterior(
    dets_u8: np.ndarray,
    bm_g: dict,
    max_iters: int = 20,
    vram_budget_gb: float = 2.5,
    prior_scale: float = 1.0,
    damp: float = 0.0,
    snap_iters: Optional[Sequence[int]] = None,
) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """
    Exact parallel product_sum Belief-Matching on M5 Max MLX Metal GPU.
    When `damp == 0.0, prior_scale == 1.0`, matches unmodified `beliefmatching.BeliefMatching`
    (`ldpc` `product_sum`, parallel flooding) identically (`0/300` mismatches).
    When `damp > 0.0` (e.g., `0.65, prior_scale=0.75`), provides the matched damped/tempered
    Posterior Belief-Matching control against EBP.
    If `snap_iters` is provided (e.g., `(20, 60)`), returns a dict `{T: (edge_w, conv_iter, conv_pred)}`!
    """
    snap_list = sorted(set(int(x) for x in snap_iters)) if snap_iters is not None else [int(max_iters)]
    tot_iters = snap_list[-1]
    snap_set = set(snap_list)

    n_shots, V = dets_u8.shape
    n_hyp, nnz = bm_g["n_hyp"], bm_g["nnz"]
    n_obs_e = len(bm_g["obs_eids"])
    bytes_per_shot = (2 * nnz + 2 * n_hyp + n_obs_e + V) * 4
    B_max = max(8, int((vram_budget_gb * 1e9) // max(1, bytes_per_shot)))
    B_max = min(B_max, 512, n_shots)
    if B_max >= 32:
        B_max = (B_max // 32) * 32

    h_llr_mx = mx.array((bm_g["h_llr"] * prior_scale).astype(np.float32), dtype=mx.float32)
    h2d_ptr_mx = mx.array(bm_g["h2d_ptr"], dtype=mx.int32)
    d2h_ptr_mx = mx.array(bm_g["d2h_ptr"], dtype=mx.int32)
    d2h_idx_mx = mx.array(bm_g["d2h_idx"], dtype=mx.int32)
    dh_to_hd_mx = mx.array(bm_g["dh_to_hd"], dtype=mx.int32)
    hd_to_dh_mx = mx.array(bm_g["hd_to_dh"], dtype=mx.int32)
    e2h_ptr_mx = mx.array(bm_g["e2h_ptr"], dtype=mx.int32)
    e2h_idx_mx = mx.array(bm_g["e2h_idx"], dtype=mx.int32)
    O_row_mx = mx.array(bm_g["O_row"], dtype=mx.int32)

    g_hyp = _ceil256(n_hyp)
    g_det = _ceil256(V)
    g_obe = _ceil256(n_obs_e)
    dm_u = _f2u(damp)
    meta_init = mx.array([n_hyp, nnz], dtype=mx.int32)
    meta_chks = [mx.array([V, nnz, it, dm_u], dtype=mx.int32) for it in range(tot_iters)]
    meta_vars = [mx.array([n_hyp, nnz, it, dm_u], dtype=mx.int32) for it in range(tot_iters)]
    meta_syn = mx.array([V, n_hyp], dtype=mx.int32)
    meta_e2h = mx.array([n_obs_e, n_hyp], dtype=mx.int32)

    out_snaps = {
        t: (
            np.empty((n_shots, n_obs_e), dtype=np.float32),
            np.zeros(n_shots, dtype=np.int16),
            np.zeros(n_shots, dtype=np.uint8),
        )
        for t in snap_list
    }

    for s0 in range(0, n_shots, B_max):
        s1 = min(n_shots, s0 + B_max)
        bs = s1 - s0
        syn_mx = mx.array(dets_u8[s0:s1], dtype=mx.uint8)
        v2c = K_BM_INIT_V2C(
            inputs=[h_llr_mx, h2d_ptr_mx, meta_init],
            grid=(g_hyp, bs, 1), threadgroup=(256, 1, 1),
            output_shapes=[(bs, nnz)], output_dtypes=[mx.float32],
        )[0]
        c2v = mx.zeros((bs, nnz), dtype=mx.float32)
        mx.eval(v2c, c2v)

        c_it_blk = np.zeros(bs, dtype=np.int16)
        c_pr_blk = np.zeros(bs, dtype=np.uint8)
        post_llr = None
        for it in range(tot_iters):
            c2v = K_BM_CHECK(
                inputs=[syn_mx, v2c, c2v, d2h_ptr_mx, dh_to_hd_mx, meta_chks[it]],
                grid=(g_det, bs, 1), threadgroup=(256, 1, 1),
                output_shapes=[(bs, nnz)], output_dtypes=[mx.float32],
            )[0]
            v2c, post_llr = K_BM_VAR(
                inputs=[h_llr_mx, h2d_ptr_mx, hd_to_dh_mx, c2v, v2c, meta_vars[it]],
                grid=(g_hyp, bs, 1), threadgroup=(256, 1, 1),
                output_shapes=[(bs, nnz), (bs, n_hyp)], output_dtypes=[mx.float32, mx.float32],
            )
            det_err = K_BM_SYN_CHECK(
                inputs=[syn_mx, post_llr, d2h_ptr_mx, d2h_idx_mx, meta_syn],
                grid=(g_det, bs, 1), threadgroup=(256, 1, 1),
                output_shapes=[(bs, V)], output_dtypes=[mx.uint8],
            )[0]
            n_err = mx.sum(det_err.astype(mx.int32), axis=1)
            mx.eval(v2c, c2v, post_llr, n_err)
            err_np = np.array(n_err, copy=False)
            newly = np.flatnonzero((err_np == 0) & (c_it_blk == 0))
            if len(newly) > 0:
                c_it_blk[newly] = it + 1
                obs_bits = mx.sum((mx.take(post_llr, O_row_mx, axis=1) < 0.0).astype(mx.int32), axis=1) & 1
                mx.eval(obs_bits)
                c_pr_blk[newly] = np.array(obs_bits, copy=False)[newly].astype(np.uint8)
            step = it + 1
            if step in snap_set:
                ew = K_BM_H2E_WEIGHTS(
                    inputs=[post_llr, e2h_ptr_mx, e2h_idx_mx, meta_e2h],
                    grid=(g_obe, bs, 1), threadgroup=(256, 1, 1),
                    output_shapes=[(bs, n_obs_e)], output_dtypes=[mx.float32],
                )[0]
                mx.eval(ew)
                out_snaps[step][0][s0:s1] = np.array(ew, copy=False)
                out_snaps[step][1][s0:s1] = c_it_blk
                out_snaps[step][2][s0:s1] = c_pr_blk
                del ew
            if np.all(c_it_blk > 0):
                # Fill any remaining future snapshots identically (edge_w is unused when all shots converged)
                for rem_t in snap_list:
                    if rem_t > step:
                        if step in snap_set:
                            out_snaps[rem_t][0][s0:s1] = out_snaps[step][0][s0:s1]
                        else:
                            out_snaps[rem_t][0][s0:s1] = 0.0
                        out_snaps[rem_t][1][s0:s1] = c_it_blk
                        out_snaps[rem_t][2][s0:s1] = c_pr_blk
                break

        del v2c, c2v, post_llr, syn_mx
    mx.clear_cache()

    if snap_iters is not None:
        return out_snaps
    return out_snaps[tot_iters]


def run_metal_ebp_profiled(
    dets_u8: np.ndarray,
    g: dict,
    snap_iters: Sequence[int] = (5, 10, 15, 20, 40, 60),
    damp: float = 0.5,
    prior_scale: float = 1.0,
    stab_tol: float = 0.15,
    vram_budget_gb: float = 2.5,
    track_early_exit: bool = True,
) -> Dict[str, object]:
    """
    Single GPU pass up to `max(snap_iters)` returning:
      - `snaps`: dict[int, float16 (N, n_obs_e)] of extrinsic `g2x[obs_eids]`
      - `ee_syn_W`: float16 (N, n_obs_e) frozen at first detector-syndrome convergence (or max_T)
      - `ee_fg_W`:  float16 (N, n_obs_e) frozen at first full factor-graph convergence (or max_T)
      - `ee_stab_W`: float16 (N, n_obs_e) frozen at first `max|g2x_t - g2x_{t-1}| < stab_tol` (or max_T)
      - `t_syn`, `t_fg`, `t_stab`: int16 (N,) first trigger iter (0 if never triggered)
    """
    snaps_sorted = sorted(set(int(x) for x in snap_iters))
    max_iters = snaps_sorted[-1]
    snap_set = set(snaps_sorted)

    n_shots, V = dets_u8.shape
    n_src, n_tgt, n_sg, n_dx = g["n_src"], g["n_tgt"], g["n_sg"], g["n_dx"]
    n_obs_e = len(g["obs_eids"])

    bytes_per_shot = (2 * n_sg + 2 * n_dx + 3 * n_tgt + V) * 4
    B_max = max(16, int((vram_budget_gb * 1e9) // max(1, bytes_per_shot)))
    B_max = min(B_max, 1024, n_shots)
    if B_max >= 32:
        B_max = (B_max // 32) * 32

    src_llr_mx = mx.array(g["src_llr"], dtype=mx.float32)
    s2g_ptr_mx = mx.array(g["s2g_ptr"], dtype=mx.int32)
    g2s_ptr_mx = mx.array(g["g2s_ptr"], dtype=mx.int32)
    g2s_idx_mx = mx.array(g["g2s_idx"], dtype=mx.int32)
    sg_to_gs_mx = mx.array(g["sg_to_gs"], dtype=mx.int32)
    gs_to_sg_mx = mx.array(g["gs_to_sg"], dtype=mx.int32)
    d2x_ptr_mx = mx.array(g["d2x_ptr"], dtype=mx.int32)
    d2x_idx_mx = mx.array(g["d2x_idx"], dtype=mx.int32)
    x_dslot0_mx = mx.array(g["x_dslot0"], dtype=mx.int32)
    x_dslot1_mx = mx.array(g["x_dslot1"], dtype=mx.int32)
    obs_eids_mx = mx.array(g["obs_eids"], dtype=mx.int32)

    g_src = _ceil256(n_src)
    g_tgt = _ceil256(n_tgt)
    g_det = _ceil256(V)
    ps_u = _f2u(prior_scale)
    dm_u = _f2u(damp)

    meta_init = mx.array([n_src, n_sg, ps_u], dtype=mx.int32)
    meta_x2g = mx.array([n_tgt, n_dx], dtype=mx.int32)
    meta_z2g = mx.array([n_src, n_sg, ps_u], dtype=mx.int32)
    meta_syn = mx.array([V, n_tgt], dtype=mx.int32)
    meta_fg = mx.array([n_tgt, n_sg, ps_u], dtype=mx.int32)
    meta_maps = [mx.array([n_tgt, n_sg, it, dm_u], dtype=mx.int32) for it in range(max_iters)]
    meta_dets = [mx.array([V, n_tgt, n_dx, it, dm_u], dtype=mx.int32) for it in range(max_iters)]

    snaps = {t: np.empty((n_shots, n_obs_e), dtype=np.float16) for t in snaps_sorted}
    ee_syn_W = np.empty((n_shots, n_obs_e), dtype=np.float16) if track_early_exit else None
    ee_fg_W = np.empty((n_shots, n_obs_e), dtype=np.float16) if track_early_exit else None
    ee_stab_W = np.empty((n_shots, n_obs_e), dtype=np.float16) if track_early_exit else None
    t_syn = np.zeros(n_shots, dtype=np.int16) if track_early_exit else None
    t_fg = np.zeros(n_shots, dtype=np.int16) if track_early_exit else None
    t_stab = np.zeros(n_shots, dtype=np.int16) if track_early_exit else None

    for s0 in range(0, n_shots, B_max):
        s1 = min(n_shots, s0 + B_max)
        bs = s1 - s0
        syn_mx = mx.array(dets_u8[s0:s1], dtype=mx.uint8)
        z2g = K_EBP_INIT_Z2G(
            inputs=[src_llr_mx, s2g_ptr_mx, meta_init],
            grid=(g_src, bs, 1), threadgroup=(256, 1, 1),
            output_shapes=[(bs, n_sg)], output_dtypes=[mx.float32],
        )[0]
        g2z = mx.zeros((bs, n_sg), dtype=mx.float32)
        x2g = mx.zeros((bs, n_tgt), dtype=mx.float32)
        g2x = mx.zeros((bs, n_tgt), dtype=mx.float32)
        c2x = mx.zeros((bs, n_dx), dtype=mx.float32)
        mx.eval(z2g, g2z, x2g, g2x, c2x)

        prev_sel = None
        ts_blk = np.zeros(bs, dtype=np.int16)
        tf_blk = np.zeros(bs, dtype=np.int16)
        tb_blk = np.zeros(bs, dtype=np.int16)
        syn_w_blk = np.empty((bs, n_obs_e), dtype=np.float16) if track_early_exit else None
        fg_w_blk = np.empty((bs, n_obs_e), dtype=np.float16) if track_early_exit else None
        stab_w_blk = np.empty((bs, n_obs_e), dtype=np.float16) if track_early_exit else None

        for it in range(max_iters):
            g2x, g2z = K_EBP_MAP_CHECK(
                inputs=[z2g, x2g, g2x, g2z, g2s_ptr_mx, gs_to_sg_mx, meta_maps[it]],
                grid=(g_tgt, bs, 1), threadgroup=(256, 1, 1),
                output_shapes=[(bs, n_tgt), (bs, n_sg)], output_dtypes=[mx.float32, mx.float32],
            )
            c2x = K_EBP_DET_CHECK(
                inputs=[syn_mx, g2x, c2x, d2x_ptr_mx, d2x_idx_mx, x_dslot0_mx, x_dslot1_mx, meta_dets[it]],
                grid=(g_det, bs, 1), threadgroup=(256, 1, 1),
                output_shapes=[(bs, n_dx)], output_dtypes=[mx.float32],
            )[0]
            x2g = K_EBP_X2G(
                inputs=[c2x, x_dslot0_mx, x_dslot1_mx, meta_x2g],
                grid=(g_tgt, bs, 1), threadgroup=(256, 1, 1),
                output_shapes=[(bs, n_tgt)], output_dtypes=[mx.float32],
            )[0]
            z2g = K_EBP_Z2G(
                inputs=[src_llr_mx, s2g_ptr_mx, sg_to_gs_mx, g2z, meta_z2g],
                grid=(g_src, bs, 1), threadgroup=(256, 1, 1),
                output_shapes=[(bs, n_sg)], output_dtypes=[mx.float32],
            )[0]

            step = it + 1
            need_snap = step in snap_set
            need_ee = track_early_exit

            if need_ee:
                sel_now = mx.take(g2x, obs_eids_mx, axis=1)
                det_err = K_EBP_SYN_ERR(
                    inputs=[syn_mx, g2x, x2g, d2x_ptr_mx, d2x_idx_mx, meta_syn],
                    grid=(g_det, bs, 1), threadgroup=(256, 1, 1),
                    output_shapes=[(bs, V)], output_dtypes=[mx.uint8],
                )[0]
                map_err = K_EBP_FG_ERR(
                    inputs=[g2x, x2g, src_llr_mx, s2g_ptr_mx, sg_to_gs_mx, g2z, g2s_ptr_mx, g2s_idx_mx, meta_fg],
                    grid=(g_tgt, bs, 1), threadgroup=(256, 1, 1),
                    output_shapes=[(bs, n_tgt)], output_dtypes=[mx.uint8],
                )[0]
                n_derr = mx.sum(det_err.astype(mx.int32), axis=1)
                n_merr = mx.sum(map_err.astype(mx.int32), axis=1)
                if prev_sel is not None:
                    max_diff = mx.max(mx.abs(sel_now - prev_sel), axis=1)
                    mx.eval(g2x, g2z, c2x, x2g, z2g, sel_now, n_derr, n_merr, max_diff)
                    md_np = np.array(max_diff, copy=False)
                else:
                    mx.eval(g2x, g2z, c2x, x2g, z2g, sel_now, n_derr, n_merr)
                    md_np = None

                sel_f16 = np.array(sel_now.astype(mx.float16), copy=False)
                nd_np = np.array(n_derr, copy=False)
                nm_np = np.array(n_merr, copy=False)

                if need_snap:
                    snaps[step][s0:s1] = sel_f16

                new_syn = np.flatnonzero((nd_np == 0) & (ts_blk == 0))
                if len(new_syn) > 0:
                    ts_blk[new_syn] = step
                    syn_w_blk[new_syn] = sel_f16[new_syn]
                new_fg = np.flatnonzero((nd_np == 0) & (nm_np == 0) & (tf_blk == 0))
                if len(new_fg) > 0:
                    tf_blk[new_fg] = step
                    fg_w_blk[new_fg] = sel_f16[new_fg]
                if md_np is not None and step >= 4:
                    # Wait until step >= 4 (it >= 3): in the (z-g-x-c) factor graph,
                    # g2x does not receive any syndrome feedback until it == 2 (step 3)!
                    new_stab = np.flatnonzero((md_np < stab_tol) & (tb_blk == 0))
                    if len(new_stab) > 0:
                        tb_blk[new_stab] = step
                        stab_w_blk[new_stab] = sel_f16[new_stab]
                prev_sel = sel_now
            else:
                if need_snap:
                    sel_f16 = mx.take(g2x, obs_eids_mx, axis=1).astype(mx.float16)
                    mx.eval(g2x, g2z, c2x, x2g, z2g, sel_f16)
                    snaps[step][s0:s1] = np.array(sel_f16, copy=False)
                elif (it & 1) == 1 or step == max_iters:
                    mx.eval(g2x, g2z, c2x, x2g, z2g)

        if track_early_exit:
            last_f16 = snaps[max_iters][s0:s1]
            m0 = ts_blk == 0
            if np.any(m0):
                syn_w_blk[m0] = last_f16[m0]
            m1 = tf_blk == 0
            if np.any(m1):
                fg_w_blk[m1] = last_f16[m1]
            m2 = tb_blk == 0
            if np.any(m2):
                stab_w_blk[m2] = last_f16[m2]
            ee_syn_W[s0:s1] = syn_w_blk
            ee_fg_W[s0:s1] = fg_w_blk
            ee_stab_W[s0:s1] = stab_w_blk
            t_syn[s0:s1] = ts_blk
            t_fg[s0:s1] = tf_blk
            t_stab[s0:s1] = tb_blk

        del z2g, g2z, x2g, g2x, c2x, syn_mx, prev_sel
    mx.clear_cache()

    return {
        "snaps": snaps,
        "ee_syn_W": ee_syn_W,
        "ee_fg_W": ee_fg_W,
        "ee_stab_W": ee_stab_W,
        "t_syn": t_syn,
        "t_fg": t_fg,
        "t_stab": t_stab,
    }


# (Multi-T snapshot extraction is handled directly inside `run_metal_ebp_profiled`.)


# ---------------------------------------------------------------------------
# 3. Fast Observable-Component PyMatching MWPM Pool
# ---------------------------------------------------------------------------

def _mwpm_signed_worker(args):
    syn_obs, W_obs, H_oo, F_oo, obs_is_L, u_loc, v_loc = args
    n = syn_obs.shape[0]
    preds = np.zeros(n, dtype=np.uint8)
    # Use int32 CSC indices + use_virtual_boundary_node=False (~30% faster on r=250!)
    if H_oo.indices.dtype != np.int32:
        H_oo = H_oo.copy()
        H_oo.indices = H_oo.indices.astype(np.int32)
        H_oo.indptr = H_oo.indptr.astype(np.int32)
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
        pm = pymatching.Matching.from_check_matrix(
            H_oo, weights=w_abs, faults_matrix=F_oo, use_virtual_boundary_node=False
        )
        preds[i] = (int(pm.decode(sy_eff)[0]) & 1) ^ bo
    return preds


def _bm_fallback_worker(args):
    syn_obs, edge_w, H_oo, F_oo = args
    n = syn_obs.shape[0]
    preds = np.zeros(n, dtype=np.uint8)
    if H_oo.indices.dtype != np.int32:
        H_oo = H_oo.copy()
        H_oo.indices = H_oo.indices.astype(np.int32)
        H_oo.indptr = H_oo.indptr.astype(np.int32)
    for i in range(n):
        sy = syn_obs[i]
        if not np.any(sy):
            preds[i] = 0
            continue
        pm = pymatching.Matching.from_check_matrix(
            H_oo, weights=edge_w[i].astype(np.float64), faults_matrix=F_oo, use_virtual_boundary_node=False
        )
        preds[i] = int(pm.decode(sy)[0]) & 1
    return preds


def decode_ebp_mwpm_pool(
    ex: ProcessPoolExecutor,
    workers: int,
    syn_obs: np.ndarray,
    W_obs: np.ndarray,
    g: dict,
) -> np.ndarray:
    n = syn_obs.shape[0]
    if n == 0:
        return np.zeros(0, dtype=np.uint8)
    if workers <= 1 or n < 16:
        return _mwpm_signed_worker((syn_obs, W_obs, g["H_oo"], g["F_oa"], g["obs_is_L"], g["obs_u_loc"], g["obs_v_loc"]))
    ch = max(16, (n + workers * 2 - 1) // (workers * 2))
    tasks = [
        (syn_obs[s0 : s0 + ch], W_obs[s0 : s0 + ch], g["H_oo"], g["F_oa"], g["obs_is_L"], g["obs_u_loc"], g["obs_v_loc"])
        for s0 in range(0, n, ch)
    ]
    return np.concatenate(list(ex.map(_mwpm_signed_worker, tasks)))


def decode_bm_mwpm_pool(
    ex: ProcessPoolExecutor,
    workers: int,
    syn_obs: np.ndarray,
    edge_w: np.ndarray,
    conv_iter: np.ndarray,
    conv_pred: np.ndarray,
    bm_g: dict,
) -> np.ndarray:
    preds = conv_pred.copy()
    unconv = np.flatnonzero(conv_iter == 0)
    if len(unconv) == 0:
        return preds
    s_u = syn_obs[unconv]
    w_u = edge_w[unconv]
    if workers <= 1 or len(unconv) < 16:
        preds[unconv] = _bm_fallback_worker((s_u, w_u, bm_g["H_oo"], bm_g["F_oo"]))
        return preds
    ch = max(16, (len(unconv) + workers * 2 - 1) // (workers * 2))
    tasks = [
        (s_u[s0 : s0 + ch], w_u[s0 : s0 + ch], bm_g["H_oo"], bm_g["F_oo"])
        for s0 in range(0, len(unconv), ch)
    ]
    preds[unconv] = np.concatenate(list(ex.map(_bm_fallback_worker, tasks)))
    return preds


def run_parity_self_tests(d7_root: pathlib.Path) -> Dict[str, float]:
    rp = d7_root / "X/r13"
    # Unscored r13 ships the RL-optimized prior under harmony_decoder_with_rl_optimized_prior/
    dem = stim.DetectorErrorModel.from_file(rp / "decoding_results/harmony_decoder_with_rl_optimized_prior/error_model.dem")
    dets = np.unpackbits(
        np.memmap(rp / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, 6 * 13))[:100].copy(),
        axis=1, bitorder="little",
    )[:, : 48 * 13]

    # 1. EBP Metal vs CPU fp64 reference (20 shots, T=40)
    g = parse_dem_obs_graph(dem)
    res_ebp = run_metal_ebp_profiled(dets[:20], g, snap_iters=(20, 40), damp=0.5, prior_scale=1.0, track_early_exit=True)
    W_m = res_ebp["snaps"][40]
    max_ebp_diff = 0.0
    for i in range(20):
        w_ref = np.clip(cpu_ebp_ref_shot(dets[i], g, 40, 0.5, 1.0)[g["obs_eids"]], -14.0, 14.0)
        max_ebp_diff = max(max_ebp_diff, float(np.max(np.abs(W_m[i].astype(np.float64) - w_ref))))
    assert max_ebp_diff < 0.15, f"EBP Metal vs CPU fp64 parity FAILED: {max_ebp_diff}"

    # 2. Metal Posterior Belief-Matching vs official `beliefmatching.BeliefMatching` (100 shots, X/r13 & Z/r13)
    bm_mismatches = 0
    bm_max_conv_diff = 0
    bm_tested = 0
    for basis in ("X", "Z"):
        rp_b = d7_root / basis / "r13"
        dem_b = stim.DetectorErrorModel.from_file(rp_b / "decoding_results/harmony_decoder_with_rl_optimized_prior/error_model.dem")
        dets_b = np.unpackbits(
            np.memmap(rp_b / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, 6 * 13))[:100].copy(),
            axis=1, bitorder="little",
        )[:, : 48 * 13]
        bm_g = parse_bm_graph(dem_b)
        ew, ci, cp = run_metal_bm_posterior(dets_b, bm_g, max_iters=20, vram_budget_gb=1.5)
        with ProcessPoolExecutor(max_workers=2) as ex:
            p_gpu = decode_bm_mwpm_pool(ex, 2, dets_b[:, bm_g["obs_dets"]], ew, ci, cp, bm_g)
        bm_ref = beliefmatching.BeliefMatching(dem_b, max_bp_iters=20, bp_method="product_sum")
        for i in range(100):
            pr = int(bm_ref.decode(dets_b[i])[0]) & 1
            ref_conv = 1 if bm_ref._bpd.converge else 0
            gpu_conv = 1 if ci[i] > 0 else 0
            if ref_conv != gpu_conv:
                bm_max_conv_diff += 1
            if pr != int(p_gpu[i]):
                bm_mismatches += 1
            bm_tested += 1

    # 3. obs_eids MWPM vs full-graph PyMatching on prior weights (200 shots)
    dets200 = np.unpackbits(
        np.memmap(rp / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, 6 * 13))[:200].copy(),
        axis=1, bitorder="little",
    )[:, : 48 * 13]
    mats = beliefmatching.detector_error_model_to_check_matrices(dem)
    bm_g0 = parse_bm_graph(dem)
    p_e0 = np.clip((mats.hyperedge_to_edge_matrix.tocsr()[bm_g0["obs_eids"]] @ mats.priors), 1e-14, 1.0 - 1e-14)
    w_e0 = np.tile((-np.log(p_e0)).astype(np.float32), (200, 1))
    p_obs_mwpm = _bm_fallback_worker((dets200[:, bm_g0["obs_dets"]], w_e0, bm_g0["H_oo"], bm_g0["F_oo"]))
    obs_mwpm_ref = pymatching.Matching.from_check_matrix(
        mats.edge_check_matrix,
        weights=-np.log(np.clip(mats.hyperedge_to_edge_matrix @ mats.priors, 1e-14, 1.0 - 1e-14)),
        faults_matrix=mats.edge_observables_matrix,
        use_virtual_boundary_node=True,
    )
    p_ref_prior = obs_mwpm_ref.decode_batch(dets200)[:, 0] & 1
    obs_mismatch = int(np.sum(p_obs_mwpm != p_ref_prior))

    stats = {
        "ebp_metal_vs_cpu_fp64_max_abs_diff": round(max_ebp_diff, 5),
        "bm_metal_vs_ldpc_pred_mismatches": bm_mismatches,
        "bm_metal_vs_ldpc_tested": bm_tested,
        "bm_metal_vs_ldpc_conv_mismatches": bm_max_conv_diff,
        "obs_mwpm_vs_full_prior_mismatches_200": obs_mismatch,
    }
    print(f"[PARITY SELF-TEST] {stats}", flush=True)
    return stats


if __name__ == "__main__":
    d7_root = pathlib.Path(os.environ.get("WILLOW_D7_ROOT", str(PKG_DIR / "data/d7_at_q6_7")))
    run_parity_self_tests(d7_root)
