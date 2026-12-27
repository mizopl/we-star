#!/usr/bin/env python3
"""
Willow v2.1 Causal Full-Lambda Benchmark: PyTorch CUDA C++ Port of `bp_kernels_mlx.py`.

Exact algorithmic mirror of the verified Apple M5 Max MLX Metal GPU kernels:
  1. Single-Pass Extrinsic Belief Propagation (EBP, arXiv:2612.29412) with race-free double-buffered c2x,
     FP32 tanh/atanh clipping (`14.0f` / `0.99999833f`), and multi-T snapshot extraction.
  2. Exact Standard Posterior Belief-Matching (`beliefmatching` / `ldpc` parallel product_sum BP)
     with optional damping (`damp > 0`) & tempering (`prior_scale`) for the matched damped-BM control,
     double-buffered `c2v` & `v2c`, per-shot syndrome convergence tracking, and `H2E @ sigmoid(-post_llr)`.
  3. Fast observable-component PyMatching MWPM pool (`vbn=False`, int32 CSC, fast u/v XOR).

Readout isolation: Zero access to observable labels, `measurements.b8`, or `sweep_bits.b8`.
"""
from __future__ import annotations

import os
from collections import defaultdict
from concurrent.futures import ProcessPoolExecutor
from typing import Dict, Optional, Sequence, Tuple

for _k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_k] = "1"

import beliefmatching
import numpy as np
import pymatching
from scipy.sparse import csc_matrix
import stim
import torch
from torch.utils.cpp_extension import load_inline

CUDA_SRC = r"""
#include <torch/extension.h>
#include <cuda.h>
#include <cuda_runtime.h>
#include <cmath>

__device__ __forceinline__ float clip_tanh_f(float x) {
    if (x > 14.0f) return 0.99999833f;
    if (x < -14.0f) return -0.99999833f;
    return tanhf(0.5f * x);
}

__device__ __forceinline__ float safe_atanh2_f(float t) {
    if (t > 0.9999983f) return 14.0f;
    if (t < -0.9999983f) return -14.0f;
    return 2.0f * atanhf(t);
}

// ---------- EBP Kernels (exact mirror of bp_kernels_mlx.py) ----------

__global__ void ebp_init_z2g_k(
    int B, int n_src, int n_sg, float pscale,
    const float* __restrict__ src_llr,
    const int* __restrict__ s2g_ptr,
    float* __restrict__ z2g
) {
    int h = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (h >= n_src || b >= B) return;
    int a = s2g_ptr[h];
    int bb = s2g_ptr[h + 1];
    float ll = src_llr[h] * pscale;
    size_t base = (size_t)b * (size_t)n_sg;
    for (int idx = a; idx < bb; ++idx) {
        z2g[base + (size_t)idx] = ll;
    }
}

__global__ void ebp_map_check_k(
    int B, int n_tgt, int n_sg, int it, float damp,
    const float* __restrict__ z2g,
    const float* __restrict__ x2g,
    const int* __restrict__ g2s_ptr,
    const int* __restrict__ gs_to_sg,
    float* __restrict__ g2x,
    float* __restrict__ g2z
) {
    int e = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (e >= n_tgt || b >= B) return;

    int a = g2s_ptr[e];
    int bb = g2s_ptr[e + 1];
    int deg = bb - a;
    if (deg <= 0) return;
    if (deg > 64) deg = 64;

    float pref[65];
    float tz[64];
    pref[0] = 1.0f;
    size_t zb = (size_t)b * (size_t)n_sg;
    for (int k = 0; k < deg; ++k) {
        float tv = clip_tanh_f(z2g[zb + (size_t)gs_to_sg[a + k]]);
        tz[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    size_t ie = (size_t)b * (size_t)n_tgt + (size_t)e;
    float new_g2x = safe_atanh2_f(pref[deg]);
    g2x[ie] = (it == 0) ? new_g2x : (damp * g2x[ie] + (1.0f - damp) * new_g2x);

    float suf = clip_tanh_f(x2g[ie]);
    for (int k = deg - 1; k >= 0; --k) {
        int idx = a + k;
        float new_gz = safe_atanh2_f(pref[k] * suf);
        size_t zi = zb + (size_t)idx;
        g2z[zi] = (it == 0) ? new_gz : (damp * g2z[zi] + (1.0f - damp) * new_gz);
        suf *= tz[k];
    }
}

__global__ void ebp_det_check_k(
    int B, int V, int n_tgt, int n_dx, int it, float damp,
    const unsigned char* __restrict__ syn,
    const float* __restrict__ g2x,
    const float* __restrict__ c2x_in,
    const int* __restrict__ d2x_ptr,
    const int* __restrict__ d2x_idx,
    const int* __restrict__ x_dslot0,
    const int* __restrict__ x_dslot1,
    float* __restrict__ c2x_out
) {
    int d = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (d >= V || b >= B) return;

    int a = d2x_ptr[d];
    int bb = d2x_ptr[d + 1];
    int deg = bb - a;
    if (deg <= 0) return;
    if (deg > 48) deg = 48;

    float sgn = (syn[(size_t)b * (size_t)V + (size_t)d] != 0) ? -1.0f : 1.0f;
    float pref[49];
    float tbuf[48];
    pref[0] = 1.0f;
    size_t gb = (size_t)b * (size_t)n_tgt;
    size_t cb = (size_t)b * (size_t)n_dx;
    for (int k = 0; k < deg; ++k) {
        int idx = a + k;
        int e = d2x_idx[idx];
        int s0 = x_dslot0[e];
        int s1 = x_dslot1[e];
        float other = 0.0f;
        if (s1 >= 0) {
            other = (idx == s0) ? c2x_in[cb + (size_t)s1] : c2x_in[cb + (size_t)s0];
        }
        float tv = clip_tanh_f(g2x[gb + (size_t)e] + other);
        tbuf[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    float suf = 1.0f;
    for (int k = deg - 1; k >= 0; --k) {
        int idx = a + k;
        float new_cx = safe_atanh2_f(sgn * pref[k] * suf);
        size_t ci = cb + (size_t)idx;
        c2x_out[ci] = (it == 0) ? new_cx : (damp * c2x_in[ci] + (1.0f - damp) * new_cx);
        suf *= tbuf[k];
    }
}

__global__ void ebp_x2g_k(
    int B, int n_tgt, int n_dx,
    const float* __restrict__ c2x,
    const int* __restrict__ x_dslot0,
    const int* __restrict__ x_dslot1,
    float* __restrict__ x2g
) {
    int e = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (e >= n_tgt || b >= B) return;
    size_t cb = (size_t)b * (size_t)n_dx;
    int s0 = x_dslot0[e];
    int s1 = x_dslot1[e];
    float v = c2x[cb + (size_t)s0];
    if (s1 >= 0) v += c2x[cb + (size_t)s1];
    x2g[(size_t)b * (size_t)n_tgt + (size_t)e] = v;
}

__global__ void ebp_z2g_k(
    int B, int n_src, int n_sg, float pscale,
    const float* __restrict__ src_llr,
    const int* __restrict__ s2g_ptr,
    const int* __restrict__ sg_to_gs,
    const float* __restrict__ g2z,
    float* __restrict__ z2g
) {
    int h = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (h >= n_src || b >= B) return;
    int a = s2g_ptr[h];
    int bb = s2g_ptr[h + 1];
    size_t zb = (size_t)b * (size_t)n_sg;
    double tot = (double)src_llr[h] * (double)pscale;
    for (int idx = a; idx < bb; ++idx) {
        tot += (double)g2z[zb + (size_t)sg_to_gs[idx]];
    }
    for (int idx = a; idx < bb; ++idx) {
        z2g[zb + (size_t)idx] = (float)(tot - (double)g2z[zb + (size_t)sg_to_gs[idx]]);
    }
}

__global__ void gather_f16_k(
    int B, int n_tgt, int n_obs_e,
    const float* __restrict__ src,
    const int* __restrict__ obs_eids,
    at::Half* __restrict__ dst
) {
    int j = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (j >= n_obs_e || b >= B) return;
    dst[(size_t)b * (size_t)n_obs_e + (size_t)j] = __float2half(src[(size_t)b * (size_t)n_tgt + (size_t)obs_eids[j]]);
}

// ---------- BM Kernels (exact mirror of bp_kernels_mlx.py) ----------

__global__ void bm_init_v2c_k(
    int B, int n_hyp, int nnz,
    const float* __restrict__ h_llr,
    const int* __restrict__ h2d_ptr,
    float* __restrict__ v2c
) {
    int h = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (h >= n_hyp || b >= B) return;
    int a = h2d_ptr[h];
    int bb = h2d_ptr[h + 1];
    float ll = h_llr[h];
    size_t base = (size_t)b * (size_t)nnz;
    for (int idx = a; idx < bb; ++idx) {
        v2c[base + (size_t)idx] = ll;
    }
}

__global__ void bm_check_k(
    int B, int V, int nnz, int it, float damp,
    const unsigned char* __restrict__ syn,
    const float* __restrict__ v2c,
    const float* __restrict__ c2v_in,
    const int* __restrict__ d2h_ptr,
    const int* __restrict__ dh_to_hd,
    float* __restrict__ c2v_out
) {
    int d = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (d >= V || b >= B) return;
    int a = d2h_ptr[d];
    int bb = d2h_ptr[d + 1];
    int deg = bb - a;
    if (deg <= 0) return;
    if (deg > 96) deg = 96;

    float sgn = (syn[(size_t)b * (size_t)V + (size_t)d] != 0) ? -1.0f : 1.0f;
    float pref[97];
    float tbuf[96];
    pref[0] = 1.0f;
    size_t base = (size_t)b * (size_t)nnz;
    for (int k = 0; k < deg; ++k) {
        float tv = clip_tanh_f(v2c[base + (size_t)dh_to_hd[a + k]]);
        tbuf[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    float suf = 1.0f;
    for (int k = deg - 1; k >= 0; --k) {
        size_t ci = base + (size_t)(a + k);
        float new_c = safe_atanh2_f(sgn * pref[k] * suf);
        c2v_out[ci] = (it == 0 || damp == 0.0f) ? new_c : (damp * c2v_in[ci] + (1.0f - damp) * new_c);
        suf *= tbuf[k];
    }
}

__global__ void bm_var_k(
    int B, int n_hyp, int nnz, int it, float damp,
    const float* __restrict__ h_llr,
    const int* __restrict__ h2d_ptr,
    const int* __restrict__ hd_to_dh,
    const float* __restrict__ c2v,
    const float* __restrict__ v2c_in,
    float* __restrict__ v2c_out,
    float* __restrict__ post_llr
) {
    int h = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (h >= n_hyp || b >= B) return;
    int a = h2d_ptr[h];
    int bb = h2d_ptr[h + 1];
    size_t base = (size_t)b * (size_t)nnz;
    float tot = h_llr[h];
    for (int idx = a; idx < bb; ++idx) {
        tot += c2v[base + (size_t)hd_to_dh[idx]];
    }
    post_llr[(size_t)b * (size_t)n_hyp + (size_t)h] = tot;
    for (int idx = a; idx < bb; ++idx) {
        size_t vi = base + (size_t)idx;
        float new_v = tot - c2v[base + (size_t)hd_to_dh[idx]];
        v2c_out[vi] = (it == 0 || damp == 0.0f) ? new_v : (damp * v2c_in[vi] + (1.0f - damp) * new_v);
    }
}

__global__ void bm_syn_check_k(
    int B, int V, int n_hyp,
    const unsigned char* __restrict__ syn,
    const float* __restrict__ post_llr,
    const int* __restrict__ d2h_ptr,
    const int* __restrict__ d2h_idx,
    int* __restrict__ err_cnt
) {
    int d = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (d >= V || b >= B) return;
    int a = d2h_ptr[d];
    int bb = d2h_ptr[d + 1];
    int par = (int)(syn[(size_t)b * (size_t)V + (size_t)d] & 1);
    size_t hb = (size_t)b * (size_t)n_hyp;
    for (int idx = a; idx < bb; ++idx) {
        if (post_llr[hb + (size_t)d2h_idx[idx]] < 0.0f) par ^= 1;
    }
    if (par != 0) atomicAdd(&err_cnt[b], 1);
}

__global__ void bm_obs_parity_k(
    int B, int n_hyp, int n_obs_h,
    const float* __restrict__ post_llr,
    const int* __restrict__ O_row,
    unsigned char* __restrict__ obs_pred
) {
    int b = blockIdx.x * blockDim.x + threadIdx.x;
    if (b >= B) return;
    size_t hb = (size_t)b * (size_t)n_hyp;
    int par = 0;
    for (int j = 0; j < n_obs_h; ++j) {
        if (post_llr[hb + (size_t)O_row[j]] < 0.0f) par ^= 1;
    }
    obs_pred[b] = (unsigned char)par;
}

__global__ void bm_h2e_w_k(
    int B, int n_obs_e, int n_hyp,
    const float* __restrict__ post_llr,
    const int* __restrict__ e2h_ptr,
    const int* __restrict__ e2h_idx,
    float* __restrict__ edge_w
) {
    int ei = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (ei >= n_obs_e || b >= B) return;
    int a = e2h_ptr[ei];
    int bb = e2h_ptr[ei + 1];
    size_t hb = (size_t)b * (size_t)n_hyp;
    float psum = 0.0f;
    for (int idx = a; idx < bb; ++idx) {
        float ll = post_llr[hb + (size_t)e2h_idx[idx]];
        float ph;
        if (ll > 35.0f) ph = 0.0f;
        else if (ll < -35.0f) ph = 1.0f;
        else ph = 1.0f / (1.0f + expf(ll));
        psum += ph;
    }
    if (psum < 1e-14f) psum = 1e-14f;
    if (psum > 1.0f - 1e-14f) psum = 1.0f - 1e-14f;
    edge_w[(size_t)b * (size_t)n_obs_e + (size_t)ei] = -logf(psum);
}

std::vector<torch::Tensor> ebp_cuda_snaps(
    torch::Tensor syn,
    torch::Tensor src_llr,
    torch::Tensor s2g_ptr,
    torch::Tensor g2s_ptr,
    torch::Tensor sg_to_gs,
    torch::Tensor gs_to_sg,
    torch::Tensor d2x_ptr,
    torch::Tensor d2x_idx,
    torch::Tensor x_dslot0,
    torch::Tensor x_dslot1,
    torch::Tensor obs_eids,
    std::vector<int64_t> snap_iters,
    double damp,
    double prior_scale
) {
    int B = syn.size(0);
    int V = syn.size(1);
    int n_src = src_llr.size(0);
    int n_tgt = x_dslot0.size(0);
    int n_sg = sg_to_gs.size(0);
    int n_dx = d2x_idx.size(0);
    int n_obs_e = obs_eids.size(0);
    int max_it = (int)snap_iters.back();

    auto fopts = torch::TensorOptions().dtype(torch::kFloat32).device(syn.device());
    auto hopts = torch::TensorOptions().dtype(torch::kFloat16).device(syn.device());
    auto z2g = torch::empty({B, n_sg}, fopts);
    auto g2z = torch::zeros({B, n_sg}, fopts);
    auto x2g = torch::zeros({B, n_tgt}, fopts);
    auto g2x = torch::zeros({B, n_tgt}, fopts);
    auto c2x_a = torch::zeros({B, n_dx}, fopts);
    auto c2x_b = torch::zeros({B, n_dx}, fopts);

    int th = 256;
    dim3 gr_src((n_src + th - 1) / th, B);
    dim3 gr_tgt((n_tgt + th - 1) / th, B);
    dim3 gr_det((V + th - 1) / th, B);
    dim3 gr_obe((n_obs_e + th - 1) / th, B);

    ebp_init_z2g_k<<<gr_src, th>>>(B, n_src, n_sg, (float)prior_scale, src_llr.data_ptr<float>(), s2g_ptr.data_ptr<int>(), z2g.data_ptr<float>());

    std::vector<torch::Tensor> outs;
    size_t sp = 0;
    float* cin = c2x_a.data_ptr<float>();
    float* cout = c2x_b.data_ptr<float>();
    for (int it = 0; it < max_it; ++it) {
        ebp_map_check_k<<<gr_tgt, th>>>(B, n_tgt, n_sg, it, (float)damp, z2g.data_ptr<float>(), x2g.data_ptr<float>(), g2s_ptr.data_ptr<int>(), gs_to_sg.data_ptr<int>(), g2x.data_ptr<float>(), g2z.data_ptr<float>());
        ebp_det_check_k<<<gr_det, th>>>(B, V, n_tgt, n_dx, it, (float)damp, syn.data_ptr<unsigned char>(), g2x.data_ptr<float>(), cin, d2x_ptr.data_ptr<int>(), d2x_idx.data_ptr<int>(), x_dslot0.data_ptr<int>(), x_dslot1.data_ptr<int>(), cout);
        float* tmp = cin; cin = cout; cout = tmp;
        ebp_x2g_k<<<gr_tgt, th>>>(B, n_tgt, n_dx, cin, x_dslot0.data_ptr<int>(), x_dslot1.data_ptr<int>(), x2g.data_ptr<float>());
        ebp_z2g_k<<<gr_src, th>>>(B, n_src, n_sg, (float)prior_scale, src_llr.data_ptr<float>(), s2g_ptr.data_ptr<int>(), sg_to_gs.data_ptr<int>(), g2z.data_ptr<float>(), z2g.data_ptr<float>());
        if (sp < snap_iters.size() && (it + 1) == (int)snap_iters[sp]) {
            auto sel = torch::empty({B, n_obs_e}, hopts);
            gather_f16_k<<<gr_obe, th>>>(B, n_tgt, n_obs_e, g2x.data_ptr<float>(), obs_eids.data_ptr<int>(), sel.data_ptr<at::Half>());
            outs.push_back(sel);
            sp++;
        }
    }
    return outs;
}

std::vector<torch::Tensor> bm_cuda_snaps(
    torch::Tensor syn,
    torch::Tensor h_llr,
    torch::Tensor h2d_ptr,
    torch::Tensor d2h_ptr,
    torch::Tensor d2h_idx,
    torch::Tensor dh_to_hd,
    torch::Tensor hd_to_dh,
    torch::Tensor e2h_ptr,
    torch::Tensor e2h_idx,
    torch::Tensor O_row,
    std::vector<int64_t> snap_iters,
    double damp
) {
    int B = syn.size(0);
    int V = syn.size(1);
    int n_hyp = h_llr.size(0);
    int nnz = dh_to_hd.size(0);
    int n_obs_e = e2h_ptr.size(0) - 1;
    int n_obs_h = O_row.size(0);
    int max_it = (int)snap_iters.back();

    auto fopts = torch::TensorOptions().dtype(torch::kFloat32).device(syn.device());
    auto iopts = torch::TensorOptions().dtype(torch::kInt32).device(syn.device());
    auto uopts = torch::TensorOptions().dtype(torch::kUInt8).device(syn.device());

    auto v2c_a = torch::empty({B, nnz}, fopts);
    auto v2c_b = torch::empty({B, nnz}, fopts);
    auto c2v_a = torch::zeros({B, nnz}, fopts);
    auto c2v_b = torch::zeros({B, nnz}, fopts);
    auto post_llr = torch::empty({B, n_hyp}, fopts);
    auto err_cnt = torch::empty({B}, iopts);
    auto obs_now = torch::empty({B}, uopts);
    auto c_iter = torch::zeros({B}, iopts);
    auto c_pred = torch::zeros({B}, uopts);

    int th = 256;
    dim3 gr_hyp((n_hyp + th - 1) / th, B);
    dim3 gr_det((V + th - 1) / th, B);
    dim3 gr_obe((n_obs_e + th - 1) / th, B);
    int gr_b = (B + th - 1) / th;

    bm_init_v2c_k<<<gr_hyp, th>>>(B, n_hyp, nnz, h_llr.data_ptr<float>(), h2d_ptr.data_ptr<int>(), v2c_a.data_ptr<float>());

    float* vin = v2c_a.data_ptr<float>();
    float* vout = v2c_b.data_ptr<float>();
    float* cin = c2v_a.data_ptr<float>();
    float* cout = c2v_b.data_ptr<float>();

    std::vector<torch::Tensor> outs;
    size_t sp = 0;
    for (int it = 0; it < max_it; ++it) {
        bm_check_k<<<gr_det, th>>>(B, V, nnz, it, (float)damp, syn.data_ptr<unsigned char>(), vin, cin, d2h_ptr.data_ptr<int>(), dh_to_hd.data_ptr<int>(), cout);
        float* tc = cin; cin = cout; cout = tc;
        bm_var_k<<<gr_hyp, th>>>(B, n_hyp, nnz, it, (float)damp, h_llr.data_ptr<float>(), h2d_ptr.data_ptr<int>(), hd_to_dh.data_ptr<int>(), cin, vin, vout, post_llr.data_ptr<float>());
        float* tv = vin; vin = vout; vout = tv;

        err_cnt.zero_();
        bm_syn_check_k<<<gr_det, th>>>(B, V, n_hyp, syn.data_ptr<unsigned char>(), post_llr.data_ptr<float>(), d2h_ptr.data_ptr<int>(), d2h_idx.data_ptr<int>(), err_cnt.data_ptr<int>());
        bm_obs_parity_k<<<gr_b, th>>>(B, n_hyp, n_obs_h, post_llr.data_ptr<float>(), O_row.data_ptr<int>(), obs_now.data_ptr<unsigned char>());

        auto newly = (err_cnt == 0) & (c_iter == 0);
        c_iter = torch::where(newly, torch::full_like(c_iter, it + 1), c_iter);
        c_pred = torch::where(newly, obs_now, c_pred);

        if (sp < snap_iters.size() && (it + 1) == (int)snap_iters[sp]) {
            auto ew = torch::empty({B, n_obs_e}, fopts);
            bm_h2e_w_k<<<gr_obe, th>>>(B, n_obs_e, n_hyp, post_llr.data_ptr<float>(), e2h_ptr.data_ptr<int>(), e2h_idx.data_ptr<int>(), ew.data_ptr<float>());
            outs.push_back(ew);
            outs.push_back(c_iter.clone().to(torch::kInt16));
            outs.push_back(c_pred.clone());
            sp++;
        }
    }
    return outs;
}
"""

CPP_SRC = r"""
std::vector<torch::Tensor> ebp_cuda_snaps(
    torch::Tensor syn, torch::Tensor src_llr, torch::Tensor s2g_ptr, torch::Tensor g2s_ptr,
    torch::Tensor sg_to_gs, torch::Tensor gs_to_sg, torch::Tensor d2x_ptr, torch::Tensor d2x_idx,
    torch::Tensor x_dslot0, torch::Tensor x_dslot1, torch::Tensor obs_eids,
    std::vector<int64_t> snap_iters, double damp, double prior_scale
);
std::vector<torch::Tensor> bm_cuda_snaps(
    torch::Tensor syn, torch::Tensor h_llr, torch::Tensor h2d_ptr, torch::Tensor d2h_ptr,
    torch::Tensor d2h_idx, torch::Tensor dh_to_hd, torch::Tensor hd_to_dh,
    torch::Tensor e2h_ptr, torch::Tensor e2h_idx, torch::Tensor O_row,
    std::vector<int64_t> snap_iters, double damp
);
"""

_EXT = None


def get_cuda_ext():
    global _EXT
    if _EXT is None:
        _EXT = load_inline(
            name="willow_causal_bp_cuda_ext",
            cpp_sources=CPP_SRC,
            cuda_sources=CUDA_SRC,
            functions=["ebp_cuda_snaps", "bm_cuda_snaps"],
            extra_cuda_cflags=["-O3"],
            verbose=False,
        )
    return _EXT


def parse_dem_obs_graph(dem: stim.DetectorErrorModel) -> dict:
    """Identical topology & XOR combining to `ebp_lib.parse_dem_obs_graph`."""
    flat = dem.flattened()
    V = dem.num_detectors
    edge_to_id, edge_uv, edge_obs = {}, [], []

    def get_edge(dets, obs):
        uv = (dets[0], -1) if len(dets) == 1 else ((dets[0], dets[1]) if dets[0] < dets[1] else (dets[1], dets[0]))
        eid = edge_to_id.get(uv)
        if eid is None:
            eid = len(edge_uv)
            edge_to_id[uv] = eid
            edge_uv.append(uv)
            edge_obs.append(obs)
        return eid

    hyp_p = {}
    for inst in flat:
        if inst.type != "error":
            continue
        p = float(inst.args_copy()[0])
        if p <= 0.0:
            continue
        p = min(0.499999, p)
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
        for ds, lb in comps:
            cnt = defaultdict(int)
            for d in ds:
                cnt[d] ^= 1
            dr = sorted(d for d, c in cnt.items() if c == 1)
            if not dr:
                continue
            if len(dr) > 2:
                valid = False
                break
            eids.append(get_edge(dr, lb))
        if not valid or not eids:
            continue
        ecnt = defaultdict(int)
        for eid in eids:
            ecnt[eid] ^= 1
        t = tuple(sorted(eid for eid, c in ecnt.items() if c == 1))
        if not t:
            continue
        prev = hyp_p.get(t, 0.0)
        hyp_p[t] = prev * (1.0 - p) + p * (1.0 - prev)

    src_p_m, src_es_m = [], []
    for t, p in hyp_p.items():
        if p <= 1e-12:
            continue
        src_p_m.append(min(0.499999, p))
        src_es_m.append(t)

    n_src, n_tgt = len(src_p_m), len(edge_uv)
    s2g_ptr = np.zeros(n_src + 1, dtype=np.int32)
    s2g_idx, g2s_lists = [], [[] for _ in range(n_tgt)]
    for h, t in enumerate(src_es_m):
        for e in t:
            s2g_idx.append(e)
            g2s_lists[e].append(h)
        s2g_ptr[h + 1] = len(s2g_idx)
    g2s_ptr = np.zeros(n_tgt + 1, dtype=np.int32)
    g2s_idx = []
    for e in range(n_tgt):
        g2s_idx.extend(g2s_lists[e])
        g2s_ptr[e + 1] = len(g2s_idx)
    s2g_idx = np.asarray(s2g_idx, dtype=np.int32)
    g2s_idx = np.asarray(g2s_idx, dtype=np.int32)
    assert int(np.diff(g2s_ptr).max()) <= 64

    sg_to_gs = np.empty(len(s2g_idx), dtype=np.int32)
    gs_to_sg = np.empty(len(s2g_idx), dtype=np.int32)
    pmap = {(g2s_idx[idx], e): idx for e in range(n_tgt) for idx in range(g2s_ptr[e], g2s_ptr[e + 1])}
    for h in range(n_src):
        for idx in range(s2g_ptr[h], s2g_ptr[h + 1]):
            ri = pmap[(h, s2g_idx[idx])]
            sg_to_gs[idx] = ri
            gs_to_sg[ri] = idx

    d2x_lists = [[] for _ in range(V)]
    x_u = np.empty(n_tgt, dtype=np.int32)
    x_v = np.empty(n_tgt, dtype=np.int32)
    x_obs = np.asarray(edge_obs, dtype=np.uint8)
    for e, (u, v) in enumerate(edge_uv):
        x_u[e], x_v[e] = u, v
        d2x_lists[u].append(e)
        if v >= 0:
            d2x_lists[v].append(e)
    d2x_ptr = np.zeros(V + 1, dtype=np.int32)
    d2x_idx = []
    for d in range(V):
        d2x_idx.extend(d2x_lists[d])
        d2x_ptr[d + 1] = len(d2x_idx)
    d2x_idx = np.asarray(d2x_idx, dtype=np.int32)
    assert int(np.diff(d2x_ptr).max()) <= 48

    x_dslot0 = np.full(n_tgt, -1, dtype=np.int32)
    x_dslot1 = np.full(n_tgt, -1, dtype=np.int32)
    for d in range(V):
        for idx in range(d2x_ptr[d], d2x_ptr[d + 1]):
            e = d2x_idx[idx]
            if x_dslot0[e] < 0:
                x_dslot0[e] = idx
            else:
                x_dslot1[e] = idx

    par = list(range(V))
    def find(a):
        while par[a] != a:
            par[a] = par[par[a]]
            a = par[a]
        return a
    for e in range(n_tgt):
        u, v = int(x_u[e]), int(x_v[e])
        if v >= 0:
            ra, rb = find(u), find(v)
            if ra != rb:
                par[ra] = rb
    obs_roots = {find(int(x_u[e])) for e in range(n_tgt) if x_obs[e] == 1}
    obs_eids = np.flatnonzero([find(int(x_u[e])) in obs_roots for e in range(n_tgt)]).astype(np.int32)
    obs_dets = np.flatnonzero([find(d) in obs_roots for d in range(V)]).astype(np.int32)
    g2l_obs = np.full(V, -1, dtype=np.int32)
    g2l_obs[obs_dets] = np.arange(len(obs_dets), dtype=np.int32)
    V_obs = len(obs_dets)

    rows_o, cols_o, fcols = [], [], []
    for ci, e in enumerate(obs_eids):
        u = int(g2l_obs[x_u[e]])
        v = int(x_v[e])
        rows_o.append(u); cols_o.append(ci)
        if v >= 0:
            rows_o.append(int(g2l_obs[v])); cols_o.append(ci)
        if x_obs[e] == 1:
            fcols.append(ci)
    H_oo = csc_matrix((np.ones(len(rows_o), dtype=np.uint8), (rows_o, cols_o)), shape=(V_obs, len(obs_eids)))
    H_oo.indices = H_oo.indices.astype(np.int32)
    H_oo.indptr = H_oo.indptr.astype(np.int32)
    F_oa = csc_matrix((np.ones(len(fcols), dtype=np.uint8), (np.zeros(len(fcols), dtype=np.int32), fcols)), shape=(1, len(obs_eids)))

    src_p_arr = np.asarray(src_p_m, dtype=np.float64)
    src_llr = np.log((1.0 - src_p_arr) / src_p_arr).astype(np.float32)

    return {
        "V": V, "n_src": n_src, "n_tgt": n_tgt, "n_sg": len(s2g_idx), "n_dx": len(d2x_idx),
        "src_llr": src_llr, "s2g_ptr": s2g_ptr, "s2g_idx": s2g_idx,
        "g2s_ptr": g2s_ptr, "g2s_idx": g2s_idx, "sg_to_gs": sg_to_gs, "gs_to_sg": gs_to_sg,
        "d2x_ptr": d2x_ptr, "d2x_idx": d2x_idx, "x_dslot0": x_dslot0, "x_dslot1": x_dslot1,
        "x_u": x_u, "x_v": x_v, "x_obs": x_obs,
        "obs_eids": obs_eids, "obs_dets": obs_dets, "V_obs": V_obs,
        "H_oo": H_oo, "F_oa": F_oa,
        "obs_u_loc": g2l_obs[x_u[obs_eids]],
        "obs_v_loc": np.where(x_v[obs_eids] >= 0, g2l_obs[np.maximum(0, x_v[obs_eids])], -1),
        "obs_is_L": x_obs[obs_eids].astype(np.uint8),
    }


def parse_bm_graph(dem: stim.DetectorErrorModel) -> dict:
    """Identical topology & priors to `bp_kernels_mlx.parse_bm_graph`."""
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

    dh_to_hd = np.empty(nnz, dtype=np.int32)
    hd_to_dh = np.empty(nnz, dtype=np.int32)
    pos_hd = {(int(h2d_idx[idx]), h): idx for h in range(n_hyp) for idx in range(h2d_ptr[h], h2d_ptr[h + 1])}
    for d in range(V):
        for idx in range(d2h_ptr[d], d2h_ptr[d + 1]):
            ri = pos_hd[(d, int(d2h_idx[idx]))]
            dh_to_hd[idx] = ri
            hd_to_dh[ri] = idx

    p = np.clip(mats.priors.astype(np.float64), 1e-12, 0.499999)
    h_llr = np.log((1.0 - p) / p).astype(np.float32)
    O_row = mats.observables_matrix.tocsr()[0].indices.astype(np.int32)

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
        ds = E_csc.indices[E_csc.indptr[e] : E_csc.indptr[e + 1]]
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
        rows_o.append(int(g2l[e_u[e]])); cols_o.append(ci)
        if e_v[e] >= 0:
            rows_o.append(int(g2l[e_v[e]])); cols_o.append(ci)
        if e_obs[e] == 1:
            fcols.append(ci)
    H_oo = csc_matrix((np.ones(len(rows_o), dtype=np.uint8), (rows_o, cols_o)), shape=(V_obs, len(obs_eids)))
    H_oo.indices = H_oo.indices.astype(np.int32)
    H_oo.indptr = H_oo.indptr.astype(np.int32)
    F_oo = csc_matrix((np.ones(len(fcols), dtype=np.uint8), (np.zeros(len(fcols), dtype=np.int32), fcols)), shape=(1, len(obs_eids)))

    H2E_csr = mats.hyperedge_to_edge_matrix.tocsr()[obs_eids]
    return {
        "V": V, "n_hyp": n_hyp, "nnz": nnz,
        "d2h_ptr": d2h_ptr, "d2h_idx": d2h_idx,
        "h2d_ptr": h2d_ptr, "h2d_idx": h2d_idx,
        "dh_to_hd": dh_to_hd, "hd_to_dh": hd_to_dh,
        "h_llr": h_llr, "O_row": O_row,
        "obs_eids": obs_eids, "obs_dets": obs_dets, "V_obs": V_obs,
        "H_oo": H_oo, "F_oo": F_oo,
        "e2h_ptr": H2E_csr.indptr.astype(np.int32),
        "e2h_idx": H2E_csr.indices.astype(np.int32),
        "det_deg_max": det_deg_max,
    }


class CudaTopologyCache:
    """Uploads static CSR graph topology to CUDA VRAM once per `(patch, basis, r)` and updates only LLRs per causal block!"""

    def __init__(self, dem_ref: stim.DetectorErrorModel):
        self.g_base = parse_dem_obs_graph(dem_ref)
        self.bm_base = parse_bm_graph(dem_ref)
        self.dev = torch.device("cuda")

        # EBP instruction -> src_h mapping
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
        assert h_idx == self.g_base["n_src"]
        e_l, h_l = [], []
        for ei, t in enumerate(ebp_err_to_t):
            if t is not None and t in ebp_t_to_src:
                e_l.append(ei); h_l.append(ebp_t_to_src[t])
        self.ebp_eids = np.asarray(e_l, dtype=np.int32)
        self.ebp_hids = np.asarray(h_l, dtype=np.int32)

        # BM instruction -> hyp_h mapping
        H_csc = beliefmatching.detector_error_model_to_check_matrices(dem_ref, allow_undecomposed_hyperedges=True).check_matrix.tocsc()
        bm_dets_to_h = {
            frozenset(int(x) for x in H_csc.indices[H_csc.indptr[h] : H_csc.indptr[h + 1]]): h
            for h in range(H_csc.shape[1])
        }
        be_l, bh_l = [], []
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
                be_l.append(ei); bh_l.append(bm_dets_to_h[fs])
            ei += 1
        self.bm_eids = np.asarray(be_l, dtype=np.int32)
        self.bm_hids = np.asarray(bh_l, dtype=np.int32)

        # GPU static CSR tensors
        def ti(arr):
            return torch.from_numpy(np.ascontiguousarray(arr, dtype=np.int32)).to(self.dev)
        g, bm = self.g_base, self.bm_base
        self.ebp_t = {
            "s2g_ptr": ti(g["s2g_ptr"]), "g2s_ptr": ti(g["g2s_ptr"]),
            "sg_to_gs": ti(g["sg_to_gs"]), "gs_to_sg": ti(g["gs_to_sg"]),
            "d2x_ptr": ti(g["d2x_ptr"]), "d2x_idx": ti(g["d2x_idx"]),
            "x_dslot0": ti(g["x_dslot0"]), "x_dslot1": ti(g["x_dslot1"]),
            "obs_eids": ti(g["obs_eids"]),
        }
        self.bm_t = {
            "h2d_ptr": ti(bm["h2d_ptr"]), "d2h_ptr": ti(bm["d2h_ptr"]),
            "d2h_idx": ti(bm["d2h_idx"]), "dh_to_hd": ti(bm["dh_to_hd"]),
            "hd_to_dh": ti(bm["hd_to_dh"]), "e2h_ptr": ti(bm["e2h_ptr"]),
            "e2h_idx": ti(bm["e2h_idx"]), "O_row": ti(bm["O_row"]),
        }

    @staticmethod
    def _xor_combine(probs: np.ndarray, eids: np.ndarray, hids: np.ndarray, n_out: int) -> np.ndarray:
        pc = np.clip(probs[eids].astype(np.float64), 1e-12, 0.499999)
        log_sum = np.bincount(hids, weights=np.log(1.0 - 2.0 * pc), minlength=n_out)
        p_out = np.clip(0.5 * (1.0 - np.exp(log_sum)), 1e-12, 0.499999)
        return np.log((1.0 - p_out) / p_out).astype(np.float32)

    def ebp_llr(self, err_probs: Optional[np.ndarray] = None) -> np.ndarray:
        if err_probs is None:
            return self.g_base["src_llr"]
        return self._xor_combine(err_probs, self.ebp_eids, self.ebp_hids, self.g_base["n_src"])

    def bm_llr(self, err_probs: Optional[np.ndarray] = None) -> np.ndarray:
        if err_probs is None:
            return self.bm_base["h_llr"]
        return self._xor_combine(err_probs, self.bm_eids, self.bm_hids, self.bm_base["n_hyp"])

    def run_ebp(self, dets_u8: np.ndarray, src_llr: np.ndarray, snap_iters: Sequence[int], damp: float, prior_scale: float, vram_gb: float = 12.0) -> Dict[int, np.ndarray]:
        ext = get_cuda_ext()
        g = self.g_base
        n_shots = dets_u8.shape[0]
        n_obs_e = len(g["obs_eids"])
        snaps_l = sorted(set(int(x) for x in snap_iters))
        bps = (2 * g["n_sg"] + 2 * g["n_dx"] + 3 * g["n_tgt"] + g["V"]) * 4
        B_max = max(32, min(4096, n_shots, int((vram_gb * 1e9) // max(1, bps))))
        llr_t = torch.from_numpy(np.ascontiguousarray(src_llr, dtype=np.float32)).to(self.dev)
        out = {t: np.empty((n_shots, n_obs_e), dtype=np.float16) for t in snaps_l}
        et = self.ebp_t
        for s0 in range(0, n_shots, B_max):
            s1 = min(n_shots, s0 + B_max)
            syn_t = torch.from_numpy(np.ascontiguousarray(dets_u8[s0:s1], dtype=np.uint8)).to(self.dev)
            res = ext.ebp_cuda_snaps(
                syn_t, llr_t, et["s2g_ptr"], et["g2s_ptr"], et["sg_to_gs"], et["gs_to_sg"],
                et["d2x_ptr"], et["d2x_idx"], et["x_dslot0"], et["x_dslot1"], et["obs_eids"],
                snaps_l, float(damp), float(prior_scale),
            )
            for idx, t in enumerate(snaps_l):
                out[t][s0:s1] = res[idx].cpu().numpy()
        return out

    def run_bm(self, dets_u8: np.ndarray, h_llr: np.ndarray, snap_iters: Sequence[int], damp: float = 0.0, prior_scale: float = 1.0, vram_gb: float = 12.0) -> Dict[int, Tuple[np.ndarray, np.ndarray, np.ndarray]]:
        ext = get_cuda_ext()
        bm = self.bm_base
        n_shots = dets_u8.shape[0]
        n_obs_e = len(bm["obs_eids"])
        snaps_l = sorted(set(int(x) for x in snap_iters))
        bps = (4 * bm["nnz"] + 2 * bm["n_hyp"] + n_obs_e + bm["V"]) * 4
        B_max = max(32, min(2048, n_shots, int((vram_gb * 1e9) // max(1, bps))))
        llr_t = torch.from_numpy(np.ascontiguousarray(h_llr * prior_scale, dtype=np.float32)).to(self.dev)
        out = {
            t: (
                np.empty((n_shots, n_obs_e), dtype=np.float32),
                np.zeros(n_shots, dtype=np.int16),
                np.zeros(n_shots, dtype=np.uint8),
            )
            for t in snaps_l
        }
        bt = self.bm_t
        for s0 in range(0, n_shots, B_max):
            s1 = min(n_shots, s0 + B_max)
            syn_t = torch.from_numpy(np.ascontiguousarray(dets_u8[s0:s1], dtype=np.uint8)).to(self.dev)
            res = ext.bm_cuda_snaps(
                syn_t, llr_t, bt["h2d_ptr"], bt["d2h_ptr"], bt["d2h_idx"],
                bt["dh_to_hd"], bt["hd_to_dh"], bt["e2h_ptr"], bt["e2h_idx"], bt["O_row"],
                snaps_l, float(damp),
            )
            for idx, t in enumerate(snaps_l):
                out[t][0][s0:s1] = res[3 * idx].cpu().numpy()
                out[t][1][s0:s1] = res[3 * idx + 1].cpu().numpy()
                out[t][2][s0:s1] = res[3 * idx + 2].cpu().numpy()
        return out


# ---------- Fast Observable-Component PyMatching Pool ----------

def _mwpm_signed_worker(args):
    syn_obs, W_obs, H_oo, F_oo, obs_is_L, u_loc, v_loc = args
    n = syn_obs.shape[0]
    preds = np.zeros(n, dtype=np.uint8)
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
        pm = pymatching.Matching.from_check_matrix(H_oo, weights=w_abs, faults_matrix=F_oo, use_virtual_boundary_node=False)
        preds[i] = (int(pm.decode(sy_eff)[0]) & 1) ^ bo
    return preds


def _bm_fallback_worker(args):
    syn_obs, edge_w, H_oo, F_oo = args
    n = syn_obs.shape[0]
    preds = np.zeros(n, dtype=np.uint8)
    for i in range(n):
        sy = syn_obs[i]
        if not np.any(sy):
            preds[i] = 0
            continue
        pm = pymatching.Matching.from_check_matrix(H_oo, weights=edge_w[i].astype(np.float64), faults_matrix=F_oo, use_virtual_boundary_node=False)
        preds[i] = int(pm.decode(sy)[0]) & 1
    return preds


def decode_ebp_mwpm_pool(ex: ProcessPoolExecutor, workers: int, syn_obs: np.ndarray, W_obs: np.ndarray, g: dict) -> np.ndarray:
    n = syn_obs.shape[0]
    if n == 0:
        return np.zeros(0, dtype=np.uint8)
    if workers <= 1 or n < 32:
        return _mwpm_signed_worker((syn_obs, W_obs, g["H_oo"], g["F_oa"], g["obs_is_L"], g["obs_u_loc"], g["obs_v_loc"]))
    ch = max(32, (n + workers * 3 - 1) // (workers * 3))
    tasks = [(syn_obs[s0 : s0 + ch], W_obs[s0 : s0 + ch], g["H_oo"], g["F_oa"], g["obs_is_L"], g["obs_u_loc"], g["obs_v_loc"]) for s0 in range(0, n, ch)]
    return np.concatenate(list(ex.map(_mwpm_signed_worker, tasks)))


def decode_bm_mwpm_pool(ex: ProcessPoolExecutor, workers: int, syn_obs: np.ndarray, edge_w: np.ndarray, conv_iter: np.ndarray, conv_pred: np.ndarray, bm_g: dict) -> np.ndarray:
    preds = conv_pred.copy()
    unconv = np.flatnonzero(conv_iter == 0)
    if len(unconv) == 0:
        return preds
    su, wu = syn_obs[unconv], edge_w[unconv]
    if workers <= 1 or len(unconv) < 32:
        preds[unconv] = _bm_fallback_worker((su, wu, bm_g["H_oo"], bm_g["F_oo"]))
        return preds
    ch = max(32, (len(unconv) + workers * 3 - 1) // (workers * 3))
    tasks = [(su[s0 : s0 + ch], wu[s0 : s0 + ch], bm_g["H_oo"], bm_g["F_oo"]) for s0 in range(0, len(unconv), ch)]
    preds[unconv] = np.concatenate(list(ex.map(_bm_fallback_worker, tasks)))
    return preds
