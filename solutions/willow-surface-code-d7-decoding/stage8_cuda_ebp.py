#!/usr/bin/env python3
"""
Stage-8 Unified CUDA C++ Extrinsic Belief Propagation Kernel (`load_inline`).
Full FP32 ALU speed on NVIDIA T4 (sm_75), L4 (sm_89), A100 (sm_80), H100 (sm_90).

Extends the verified double-buffered EBP hypergraph schema (`ebp_lib.py`) to a CUDA C++ kernel supporting:
  1. Static OR per-shot dynamic `src_llr_dyn[B, n_src]` (Stage-4 `|2>` / `tl_m_65` / `EB-TLS` / `Hyb`).
  2. Per-iteration annealing schedule `beta_sched[n_iters]` (`b72`, `b76`, `b80`, `ann_up 0.60->0.82`, `ann_dn`).
  3. Check-node LLR scaling `rho` (default `1.0`) + Polyak averaging over `[avg_start, n_iters)`.
  4. Batched `K`-leg disordered-memory `Relay-EBP` (`damp_mat[K, n_tgt]`, `betas[K]`, optional per-shot dynamic!).
  5. Optional return of ONLY `obs_eids` slice `(B, n_obs)` fp16 directly from GPU to save VRAM & PCIe bandwidth.
"""
from __future__ import annotations

import os
import sys
import numpy as np
import torch

_CUDA_MOD = None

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

__global__ void init_z2g_ext_kernel(
    int B, int n_src, int n_sg, int use_dyn, float beta0,
    const float* __restrict__ src_llr,
    const int* __restrict__ s2g_ptr,
    float* __restrict__ z2g
) {
    int h = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (h >= n_src || b >= B) return;
    int a = s2g_ptr[h];
    int bb = s2g_ptr[h + 1];
    float base = use_dyn ? src_llr[(size_t)b * n_src + h] : src_llr[h];
    float ll = base * beta0;
    float* z2g_b = z2g + (size_t)b * n_sg;
    for (int idx = a; idx < bb; ++idx) z2g_b[idx] = ll;
}

__global__ void map_check_ext_kernel(
    int B, int n_tgt, int n_sg, int it, float damp,
    const int* __restrict__ g2s_ptr,
    const int* __restrict__ gs_to_sg,
    const float* __restrict__ z2g,
    const float* __restrict__ x2g,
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
    const float* z2g_b = z2g + (size_t)b * n_sg;
    for (int k = 0; k < deg; ++k) {
        float tv = clip_tanh_f(z2g_b[gs_to_sg[a + k]]);
        tz[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    size_t idx_e = (size_t)b * n_tgt + e;
    float new_g2x = safe_atanh2_f(pref[deg]);
    g2x[idx_e] = (it == 0) ? new_g2x : (damp * g2x[idx_e] + (1.0f - damp) * new_g2x);

    float suf = clip_tanh_f(x2g[idx_e]);
    float* g2z_b = g2z + (size_t)b * n_sg;
    for (int k = deg - 1; k >= 0; --k) {
        int idx = a + k;
        float new_gz = safe_atanh2_f(pref[k] * suf);
        g2z_b[idx] = (it == 0) ? new_gz : (damp * g2z_b[idx] + (1.0f - damp) * new_gz);
        suf *= tz[k];
    }
}

__global__ void det_check_ext_kernel(
    int B, int V, int n_tgt, int n_dx, int it, float damp, float rho,
    const unsigned char* __restrict__ syn,
    const int* __restrict__ d2x_ptr,
    const int* __restrict__ d2x_idx,
    const int* __restrict__ x_dslot0,
    const int* __restrict__ x_dslot1,
    const float* __restrict__ g2x,
    const float* __restrict__ c2x_in,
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

    float sgn = (syn[(size_t)b * V + d] != 0) ? -1.0f : 1.0f;
    float pref[49];
    float tbuf[48];
    pref[0] = 1.0f;
    const float* g2x_b = g2x + (size_t)b * n_tgt;
    const float* cin_b = c2x_in + (size_t)b * n_dx;
    for (int k = 0; k < deg; ++k) {
        int idx = a + k;
        int e = d2x_idx[idx];
        int s0 = x_dslot0[e];
        int s1 = x_dslot1[e];
        float other = (s1 >= 0) ? ((idx == s0) ? cin_b[s1] : cin_b[s0]) : 0.0f;
        float tv = clip_tanh_f(g2x_b[e] + other);
        tbuf[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    float suf = 1.0f;
    float* cout_b = c2x_out + (size_t)b * n_dx;
    for (int k = deg - 1; k >= 0; --k) {
        int idx = a + k;
        float new_cx = rho * safe_atanh2_f(sgn * pref[k] * suf);
        cout_b[idx] = (it == 0) ? new_cx : (damp * cin_b[idx] + (1.0f - damp) * new_cx);
        suf *= tbuf[k];
    }
}

__global__ void x2g_ext_kernel(
    int B, int n_tgt, int n_dx,
    const int* __restrict__ x_dslot0,
    const int* __restrict__ x_dslot1,
    const float* __restrict__ c2x,
    float* __restrict__ x2g
) {
    int e = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (e >= n_tgt || b >= B) return;
    const float* c2x_b = c2x + (size_t)b * n_dx;
    int s0 = x_dslot0[e];
    int s1 = x_dslot1[e];
    float val = c2x_b[s0];
    if (s1 >= 0) val += c2x_b[s1];
    x2g[(size_t)b * n_tgt + e] = val;
}

__global__ void z2g_ext_kernel(
    int B, int n_src, int n_sg, int use_dyn, float beta_it,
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
    const float* g2z_b = g2z + (size_t)b * n_sg;
    float* z2g_b = z2g + (size_t)b * n_sg;
    float base = use_dyn ? src_llr[(size_t)b * n_src + h] : src_llr[h];
    float tot = base * beta_it;
    for (int idx = a; idx < bb; ++idx) tot += g2z_b[sg_to_gs[idx]];
    for (int idx = a; idx < bb; ++idx) z2g_b[idx] = tot - g2z_b[sg_to_gs[idx]];
}

__global__ void acc_obs_kernel(
    int B, int n_tgt, int n_obs, float scale,
    const int* __restrict__ obs_eids,
    const float* __restrict__ g2x,
    float* __restrict__ acc
) {
    int oi = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (oi >= n_obs || b >= B) return;
    acc[(size_t)b * n_obs + oi] += scale * g2x[(size_t)b * n_tgt + obs_eids[oi]];
}

// --- RELAY-EBP (K legs per shot, disordered edge damping damp_mat[K, n_tgt], per-leg betas[K]) ---
__global__ void init_z2g_rel_kernel(
    int B, int K, int n_src, int n_sg, int use_dyn,
    const float* __restrict__ betas,
    const float* __restrict__ src_llr,
    const int* __restrict__ s2g_ptr,
    float* __restrict__ z2g
) {
    int h = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (h >= n_src || b >= B) return;
    int r_id = b % K;
    int s_id = b / K;
    float base = use_dyn ? src_llr[(size_t)s_id * n_src + h] : src_llr[h];
    float ll = base * betas[r_id];
    int a = s2g_ptr[h];
    int bb = s2g_ptr[h + 1];
    float* z2g_b = z2g + (size_t)b * n_sg;
    for (int idx = a; idx < bb; ++idx) z2g_b[idx] = ll;
}

__global__ void map_check_rel_kernel(
    int B, int K, int n_tgt, int n_sg, int it,
    const int* __restrict__ g2s_ptr,
    const int* __restrict__ gs_to_sg,
    const float* __restrict__ damp_mat,
    const float* __restrict__ z2g,
    const float* __restrict__ x2g,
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
    int r_id = b % K;
    float dm = damp_mat[(size_t)r_id * n_tgt + e];

    float pref[65];
    float tz[64];
    pref[0] = 1.0f;
    const float* z2g_b = z2g + (size_t)b * n_sg;
    for (int k = 0; k < deg; ++k) {
        float tv = clip_tanh_f(z2g_b[gs_to_sg[a + k]]);
        tz[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    size_t idx_e = (size_t)b * n_tgt + e;
    float new_g2x = safe_atanh2_f(pref[deg]);
    g2x[idx_e] = (it == 0) ? new_g2x : (dm * g2x[idx_e] + (1.0f - dm) * new_g2x);

    float suf = clip_tanh_f(x2g[idx_e]);
    float* g2z_b = g2z + (size_t)b * n_sg;
    for (int k = deg - 1; k >= 0; --k) {
        int idx = a + k;
        float new_gz = safe_atanh2_f(pref[k] * suf);
        g2z_b[idx] = (it == 0) ? new_gz : (dm * g2z_b[idx] + (1.0f - dm) * new_gz);
        suf *= tz[k];
    }
}

__global__ void det_check_rel_kernel(
    int B, int K, int V, int n_tgt, int n_dx, int it,
    const unsigned char* __restrict__ syn,
    const int* __restrict__ d2x_ptr,
    const int* __restrict__ d2x_idx,
    const int* __restrict__ x_dslot0,
    const int* __restrict__ x_dslot1,
    const float* __restrict__ damp_mat,
    const float* __restrict__ g2x,
    const float* __restrict__ c2x_in,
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
    int r_id = b % K;
    int s_id = b / K;

    float sgn = (syn[(size_t)s_id * V + d] != 0) ? -1.0f : 1.0f;
    float pref[49];
    float tbuf[48];
    pref[0] = 1.0f;
    const float* g2x_b = g2x + (size_t)b * n_tgt;
    const float* cin_b = c2x_in + (size_t)b * n_dx;
    for (int k = 0; k < deg; ++k) {
        int idx = a + k;
        int e = d2x_idx[idx];
        int s0 = x_dslot0[e];
        int s1 = x_dslot1[e];
        float other = (s1 >= 0) ? ((idx == s0) ? cin_b[s1] : cin_b[s0]) : 0.0f;
        float tv = clip_tanh_f(g2x_b[e] + other);
        tbuf[k] = tv;
        pref[k + 1] = pref[k] * tv;
    }
    float suf = 1.0f;
    float* cout_b = c2x_out + (size_t)b * n_dx;
    for (int k = deg - 1; k >= 0; --k) {
        int idx = a + k;
        int e = d2x_idx[idx];
        float dm = damp_mat[(size_t)r_id * n_tgt + e];
        float new_cx = safe_atanh2_f(sgn * pref[k] * suf);
        cout_b[idx] = (it == 0) ? new_cx : (dm * cin_b[idx] + (1.0f - dm) * new_cx);
        suf *= tbuf[k];
    }
}

__global__ void z2g_rel_kernel(
    int B, int K, int n_src, int n_sg, int use_dyn,
    const float* __restrict__ betas,
    const float* __restrict__ src_llr,
    const int* __restrict__ s2g_ptr,
    const int* __restrict__ sg_to_gs,
    const float* __restrict__ g2z,
    float* __restrict__ z2g
) {
    int h = blockIdx.x * blockDim.x + threadIdx.x;
    int b = blockIdx.y;
    if (h >= n_src || b >= B) return;
    int r_id = b % K;
    int s_id = b / K;
    int a = s2g_ptr[h];
    int bb = s2g_ptr[h + 1];
    const float* g2z_b = g2z + (size_t)b * n_sg;
    float* z2g_b = z2g + (size_t)b * n_sg;
    float base = use_dyn ? src_llr[(size_t)s_id * n_src + h] : src_llr[h];
    float tot = base * betas[r_id];
    for (int idx = a; idx < bb; ++idx) tot += g2z_b[sg_to_gs[idx]];
    for (int idx = a; idx < bb; ++idx) z2g_b[idx] = tot - g2z_b[sg_to_gs[idx]];
}

torch::Tensor ebp_cuda_run_ext(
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
    torch::Tensor beta_sched_cpu,
    int n_iters,
    double damp,
    double rho,
    int avg_start
) {
    int B = syn.size(0);
    int V = syn.size(1);
    int use_dyn = (src_llr.dim() == 2) ? 1 : 0;
    int n_src = use_dyn ? src_llr.size(1) : src_llr.size(0);
    int n_tgt = x_dslot0.size(0);
    int n_sg = sg_to_gs.size(0);
    int n_dx = d2x_idx.size(0);
    int n_obs = obs_eids.size(0);
    const float* bp = beta_sched_cpu.data_ptr<float>();

    auto opts = torch::TensorOptions().dtype(torch::kFloat32).device(syn.device());
    auto z2g = torch::empty({B, n_sg}, opts);
    auto g2z = torch::zeros({B, n_sg}, opts);
    auto x2g = torch::zeros({B, n_tgt}, opts);
    auto g2x = torch::zeros({B, n_tgt}, opts);
    auto c2x_a = torch::zeros({B, n_dx}, opts);
    auto c2x_b = torch::zeros({B, n_dx}, opts);
    bool do_avg = (avg_start >= 0 && avg_start < n_iters - 1);
    auto acc = do_avg ? torch::zeros({B, n_obs}, opts) : torch::empty({1}, opts);
    int n_acc = do_avg ? (n_iters - avg_start) : 1;

    int th = 256;
    dim3 gr_src((n_src + th - 1) / th, B);
    dim3 gr_tgt((n_tgt + th - 1) / th, B);
    dim3 gr_det((V + th - 1) / th, B);
    dim3 gr_obs((n_obs + th - 1) / th, B);

    init_z2g_ext_kernel<<<gr_src, th>>>(B, n_src, n_sg, use_dyn, bp[0], src_llr.data_ptr<float>(), s2g_ptr.data_ptr<int>(), z2g.data_ptr<float>());
    float* cin = c2x_a.data_ptr<float>();
    float* cout = c2x_b.data_ptr<float>();
    for (int it = 0; it < n_iters; ++it) {
        map_check_ext_kernel<<<gr_tgt, th>>>(
            B, n_tgt, n_sg, it, (float)damp,
            g2s_ptr.data_ptr<int>(), gs_to_sg.data_ptr<int>(),
            z2g.data_ptr<float>(), x2g.data_ptr<float>(),
            g2x.data_ptr<float>(), g2z.data_ptr<float>()
        );
        det_check_ext_kernel<<<gr_det, th>>>(
            B, V, n_tgt, n_dx, it, (float)damp, (float)rho,
            syn.data_ptr<unsigned char>(),
            d2x_ptr.data_ptr<int>(), d2x_idx.data_ptr<int>(),
            x_dslot0.data_ptr<int>(), x_dslot1.data_ptr<int>(),
            g2x.data_ptr<float>(), cin, cout
        );
        float* tmp = cin; cin = cout; cout = tmp;
        x2g_ext_kernel<<<gr_tgt, th>>>(B, n_tgt, n_dx, x_dslot0.data_ptr<int>(), x_dslot1.data_ptr<int>(), cin, x2g.data_ptr<float>());
        z2g_ext_kernel<<<gr_src, th>>>(B, n_src, n_sg, use_dyn, bp[it], src_llr.data_ptr<float>(), s2g_ptr.data_ptr<int>(), sg_to_gs.data_ptr<int>(), g2z.data_ptr<float>(), z2g.data_ptr<float>());
        if (do_avg && it >= avg_start) {
            acc_obs_kernel<<<gr_obs, th>>>(B, n_tgt, n_obs, 1.0f / (float)n_acc, obs_eids.data_ptr<int>(), g2x.data_ptr<float>(), acc.data_ptr<float>());
        }
    }
    if (do_avg) return acc;
    return g2x.index_select(1, obs_eids.to(torch::kLong));
}

torch::Tensor ebp_cuda_relay_run(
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
    torch::Tensor damp_mat,
    torch::Tensor betas_gpu,
    int n_iters,
    int avg_start
) {
    int S = syn.size(0);
    int V = syn.size(1);
    int K = betas_gpu.size(0);
    int B = S * K;
    int use_dyn = (src_llr.dim() == 2) ? 1 : 0;
    int n_src = use_dyn ? src_llr.size(1) : src_llr.size(0);
    int n_tgt = x_dslot0.size(0);
    int n_sg = sg_to_gs.size(0);
    int n_dx = d2x_idx.size(0);
    int n_obs = obs_eids.size(0);

    auto opts = torch::TensorOptions().dtype(torch::kFloat32).device(syn.device());
    auto z2g = torch::empty({B, n_sg}, opts);
    auto g2z = torch::zeros({B, n_sg}, opts);
    auto x2g = torch::zeros({B, n_tgt}, opts);
    auto g2x = torch::zeros({B, n_tgt}, opts);
    auto c2x_a = torch::zeros({B, n_dx}, opts);
    auto c2x_b = torch::zeros({B, n_dx}, opts);
    int eff_avg = (avg_start >= 0 && avg_start < n_iters) ? avg_start : (n_iters - 1);
    int n_acc = n_iters - eff_avg;
    auto acc = torch::zeros({B, n_obs}, opts);

    int th = 256;
    dim3 gr_src((n_src + th - 1) / th, B);
    dim3 gr_tgt((n_tgt + th - 1) / th, B);
    dim3 gr_det((V + th - 1) / th, B);
    dim3 gr_obs((n_obs + th - 1) / th, B);

    init_z2g_rel_kernel<<<gr_src, th>>>(B, K, n_src, n_sg, use_dyn, betas_gpu.data_ptr<float>(), src_llr.data_ptr<float>(), s2g_ptr.data_ptr<int>(), z2g.data_ptr<float>());
    float* cin = c2x_a.data_ptr<float>();
    float* cout = c2x_b.data_ptr<float>();
    for (int it = 0; it < n_iters; ++it) {
        map_check_rel_kernel<<<gr_tgt, th>>>(
            B, K, n_tgt, n_sg, it,
            g2s_ptr.data_ptr<int>(), gs_to_sg.data_ptr<int>(), damp_mat.data_ptr<float>(),
            z2g.data_ptr<float>(), x2g.data_ptr<float>(),
            g2x.data_ptr<float>(), g2z.data_ptr<float>()
        );
        det_check_rel_kernel<<<gr_det, th>>>(
            B, K, V, n_tgt, n_dx, it,
            syn.data_ptr<unsigned char>(),
            d2x_ptr.data_ptr<int>(), d2x_idx.data_ptr<int>(),
            x_dslot0.data_ptr<int>(), x_dslot1.data_ptr<int>(), damp_mat.data_ptr<float>(),
            g2x.data_ptr<float>(), cin, cout
        );
        float* tmp = cin; cin = cout; cout = tmp;
        x2g_ext_kernel<<<gr_tgt, th>>>(B, n_tgt, n_dx, x_dslot0.data_ptr<int>(), x_dslot1.data_ptr<int>(), cin, x2g.data_ptr<float>());
        z2g_rel_kernel<<<gr_src, th>>>(B, K, n_src, n_sg, use_dyn, betas_gpu.data_ptr<float>(), src_llr.data_ptr<float>(), s2g_ptr.data_ptr<int>(), sg_to_gs.data_ptr<int>(), g2z.data_ptr<float>(), z2g.data_ptr<float>());
        if (it >= eff_avg) {
            acc_obs_kernel<<<gr_obs, th>>>(B, n_tgt, n_obs, 1.0f / (float)n_acc, obs_eids.data_ptr<int>(), g2x.data_ptr<float>(), acc.data_ptr<float>());
        }
    }
    return acc.view({S, K, n_obs}).mean(1);
}
"""

CPP_SRC = r"""
torch::Tensor ebp_cuda_run_ext(
    torch::Tensor syn, torch::Tensor src_llr,
    torch::Tensor s2g_ptr, torch::Tensor g2s_ptr,
    torch::Tensor sg_to_gs, torch::Tensor gs_to_sg,
    torch::Tensor d2x_ptr, torch::Tensor d2x_idx,
    torch::Tensor x_dslot0, torch::Tensor x_dslot1,
    torch::Tensor obs_eids, torch::Tensor beta_sched_cpu,
    int n_iters, double damp, double rho, int avg_start);

torch::Tensor ebp_cuda_relay_run(
    torch::Tensor syn, torch::Tensor src_llr,
    torch::Tensor s2g_ptr, torch::Tensor g2s_ptr,
    torch::Tensor sg_to_gs, torch::Tensor gs_to_sg,
    torch::Tensor d2x_ptr, torch::Tensor d2x_idx,
    torch::Tensor x_dslot0, torch::Tensor x_dslot1,
    torch::Tensor obs_eids, torch::Tensor damp_mat,
    torch::Tensor betas_gpu, int n_iters, int avg_start);
"""


def get_cuda_ebp_mod():
    global _CUDA_MOD
    if _CUDA_MOD is not None:
        return _CUDA_MOD
    import shutil, subprocess
    if shutil.which("ninja") is None:
        subprocess.check_call([sys.executable, "-m", "pip", "install", "-q", "ninja"])
    from torch.utils.cpp_extension import load_inline
    _CUDA_MOD = load_inline(
        name="stage8_ebp_cuda_ext_v1",
        cpp_sources=CPP_SRC,
        cuda_sources=CUDA_SRC,
        functions=["ebp_cuda_run_ext", "ebp_cuda_relay_run"],
        extra_cuda_cflags=["-O3", "--use_fast_math"],
        verbose=False,
    )
    return _CUDA_MOD


class GraphCUDA:
    """Uploads a `parse_dem_obs_graph` dict once to CUDA device."""
    def __init__(self, g: dict, device: str = "cuda"):
        dev = torch.device(device)
        self.g = g
        self.device = dev
        self.src_llr = torch.from_numpy(np.ascontiguousarray(g["src_llr"], dtype=np.float32)).to(dev)
        self.s2g_ptr = torch.from_numpy(np.ascontiguousarray(g["s2g_ptr"], dtype=np.int32)).to(dev)
        self.g2s_ptr = torch.from_numpy(np.ascontiguousarray(g["g2s_ptr"], dtype=np.int32)).to(dev)
        self.sg_to_gs = torch.from_numpy(np.ascontiguousarray(g["sg_to_gs"], dtype=np.int32)).to(dev)
        self.gs_to_sg = torch.from_numpy(np.ascontiguousarray(g["gs_to_sg"], dtype=np.int32)).to(dev)
        self.d2x_ptr = torch.from_numpy(np.ascontiguousarray(g["d2x_ptr"], dtype=np.int32)).to(dev)
        self.d2x_idx = torch.from_numpy(np.ascontiguousarray(g["d2x_idx"], dtype=np.int32)).to(dev)
        self.x_dslot0 = torch.from_numpy(np.ascontiguousarray(g["x_dslot0"], dtype=np.int32)).to(dev)
        self.x_dslot1 = torch.from_numpy(np.ascontiguousarray(g["x_dslot1"], dtype=np.int32)).to(dev)
        self.obs_eids = torch.from_numpy(np.ascontiguousarray(g["obs_eids"], dtype=np.int32)).to(dev)


def run_cuda_ebp(
    dets_u8: np.ndarray,
    gc_obj: GraphCUDA,
    n_iters: int = 60,
    damp: float = 0.5,
    beta_sched: float | np.ndarray = 0.80,
    rho: float = 1.0,
    avg_start: int = -1,
    vram_gb: float = 8.0,
    max_batch: int = 1024,
    src_llr_fn=None,
) -> np.ndarray:
    mod = get_cuda_ebp_mod()
    g = gc_obj.g
    n_shots, V = dets_u8.shape
    n_src, n_tgt, n_sg, n_dx = g["n_src"], g["n_tgt"], g["n_sg"], g["n_dx"]
    n_obs = len(g["obs_eids"])
    bytes_per_shot = (2 * n_sg + 2 * n_dx + 3 * n_tgt + n_src + n_obs + V) * 4
    B_max = max(16, min(max_batch, n_shots, int((vram_gb * 1e9) // max(1, bytes_per_shot))))
    if B_max >= 32:
        B_max = (B_max // 32) * 32

    if np.ndim(beta_sched) == 0:
        b_cpu = torch.full((n_iters,), float(beta_sched), dtype=torch.float32)
    else:
        b_arr = np.ascontiguousarray(beta_sched, dtype=np.float32)
        assert b_arr.shape == (n_iters,)
        b_cpu = torch.from_numpy(b_arr)

    out_obs = np.empty((n_shots, n_obs), dtype=np.float16)
    with torch.no_grad():
        for s0 in range(0, n_shots, B_max):
            s1 = min(n_shots, s0 + B_max)
            syn_t = torch.from_numpy(np.ascontiguousarray(dets_u8[s0:s1], dtype=np.uint8)).to(gc_obj.device)
            src_t = gc_obj.src_llr if src_llr_fn is None else torch.from_numpy(np.ascontiguousarray(src_llr_fn(s0, s1), dtype=np.float32)).to(gc_obj.device)
            w_t = mod.ebp_cuda_run_ext(
                syn_t, src_t,
                gc_obj.s2g_ptr, gc_obj.g2s_ptr, gc_obj.sg_to_gs, gc_obj.gs_to_sg,
                gc_obj.d2x_ptr, gc_obj.d2x_idx, gc_obj.x_dslot0, gc_obj.x_dslot1,
                gc_obj.obs_eids, b_cpu, int(n_iters), float(damp), float(rho), int(avg_start),
            )
            out_obs[s0:s1] = w_t.half().cpu().numpy()
    return out_obs


def run_cuda_relay_ebp(
    dets_u8: np.ndarray,
    gc_obj: GraphCUDA,
    damp_mat: np.ndarray,
    betas: np.ndarray | list[float],
    n_iters: int = 60,
    avg_start: int = 30,
    vram_gb: float = 8.0,
    max_shots_batch: int = 128,
    src_llr_fn=None,
) -> np.ndarray:
    mod = get_cuda_ebp_mod()
    g = gc_obj.g
    betas_arr = np.ascontiguousarray(betas, dtype=np.float32)
    K = len(betas_arr)
    assert damp_mat.shape == (K, g["n_tgt"])
    n_shots, V = dets_u8.shape
    n_src, n_tgt, n_sg, n_dx = g["n_src"], g["n_tgt"], g["n_sg"], g["n_dx"]
    n_obs = len(g["obs_eids"])
    bytes_per_leg = (2 * n_sg + 2 * n_dx + 3 * n_tgt + n_obs + V) * 4
    S_max = max(4, min(max_shots_batch, n_shots, int((vram_gb * 1e9) // max(1, K * bytes_per_leg))))
    if S_max >= 8:
        S_max = (S_max // 4) * 4

    dm_t = torch.from_numpy(np.ascontiguousarray(damp_mat, dtype=np.float32)).to(gc_obj.device)
    bt_t = torch.from_numpy(betas_arr).to(gc_obj.device)
    out_obs = np.empty((n_shots, n_obs), dtype=np.float16)
    with torch.no_grad():
        for s0 in range(0, n_shots, S_max):
            s1 = min(n_shots, s0 + S_max)
            syn_t = torch.from_numpy(np.ascontiguousarray(dets_u8[s0:s1], dtype=np.uint8)).to(gc_obj.device)
            src_t = gc_obj.src_llr if src_llr_fn is None else torch.from_numpy(np.ascontiguousarray(src_llr_fn(s0, s1), dtype=np.float32)).to(gc_obj.device)
            w_t = mod.ebp_cuda_relay_run(
                syn_t, src_t,
                gc_obj.s2g_ptr, gc_obj.g2s_ptr, gc_obj.sg_to_gs, gc_obj.gs_to_sg,
                gc_obj.d2x_ptr, gc_obj.d2x_idx, gc_obj.x_dslot0, gc_obj.x_dslot1,
                gc_obj.obs_eids, dm_t, bt_t, int(n_iters), int(avg_start),
            )
            out_obs[s0:s1] = w_t.half().cpu().numpy()
    return out_obs
