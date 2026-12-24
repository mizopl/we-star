#!/usr/bin/env python3
"""
Self-contained Extrinsic Belief Propagation (EBP) & dynamic leakage helper library
for Willow d=7 surface-code memory decoding (Stages 7-8).

Provides:
  - `parse_dem_obs_graph(dem)`: converts a Stim DetectorErrorModel into CSR/CSC hypergraph
    and observable-component PyMatching tables (`H_oo`, `H_oa`, `F_oa`, `uv_oa`).
  - `precompute_edge_dyn_index`, `compute_dw_tgt_batch`, `aggregate_dw_to_src_llr`,
    `verify_dw_parity_once`: vectorized per-shot non-concurrent `CZ |2>` leakage & ancilla
    delta-LLR injection onto undecomposed hyperedges.
  - `build_hoo_rows_2`, `_fast_mwpm_gap_self`, `select_capped_seam`: exact virtual-detector
    complementary MWPM gap readout and capped seam selection.
  - `run_metal_ebp`, `run_metal_ebp_dyn_chunked`: optional Apple Silicon MLX Metal GPU
    batched Sum-Product EBP backend (requires `mlx`; CUDA backend lives in `stage8_cuda_ebp.py`).
"""
from __future__ import annotations

from collections import defaultdict
import gc
import numpy as np
import pymatching
from scipy.sparse import csc_matrix
import stim

from colab_run_cv_fold_h3 import fast_edge_dw_nc, make_eid

try:
    import mlx.core as mx  # type: ignore
except ImportError:
    mx = None


def rdir(r: int) -> str:
    return f"r{r:02d}" if r < 100 else f"r{r}"


def parse_dem_obs_graph(dem: stim.DetectorErrorModel) -> dict:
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
        eids = []
        valid = True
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
    assert int(np.diff(g2s_ptr).max()) <= 64, f"g2s max deg > 64: {np.diff(g2s_ptr).max()}"

    sg_to_gs = np.empty(len(s2g_idx), dtype=np.int32)
    gs_to_sg = np.empty(len(s2g_idx), dtype=np.int32)
    pmap = {}
    for e in range(n_tgt):
        for idx in range(g2s_ptr[e], g2s_ptr[e + 1]):
            pmap[(g2s_idx[idx], e)] = idx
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
    assert int(np.diff(d2x_ptr).max()) <= 48, f"d2x max deg > 48: {np.diff(d2x_ptr).max()}"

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

    rows_o, cols_o, rows_a, cols_a, fcols = [], [], [], [], []
    uv_oa = {}
    for ci, e in enumerate(obs_eids):
        u = int(g2l_obs[x_u[e]])
        v = int(x_v[e])
        rows_o.append(u); cols_o.append(ci)
        rows_a.append(u); cols_a.append(ci)
        if v >= 0:
            vl = int(g2l_obs[v])
            rows_o.append(vl); cols_o.append(ci)
            rows_a.append(vl); cols_a.append(ci)
            uv_oa[(u, vl) if u < vl else (vl, u)] = ci
        elif x_obs[e] == 1:
            rows_a.append(V_obs); cols_a.append(ci)
            uv_oa[(u, V_obs)] = ci
        else:
            uv_oa[(u, -1)] = ci
        if x_obs[e] == 1:
            fcols.append(ci)
    H_oo = csc_matrix((np.ones(len(rows_o), dtype=np.uint8), (rows_o, cols_o)), shape=(V_obs, len(obs_eids)))
    H_oa = csc_matrix((np.ones(len(rows_a), dtype=np.uint8), (rows_a, cols_a)), shape=(V_obs + 1, len(obs_eids)))
    F_oa = csc_matrix((np.ones(len(fcols), dtype=np.uint8), (np.zeros(len(fcols), dtype=np.int32), fcols)), shape=(1, len(obs_eids)))

    dcoords = dem.get_detector_coordinates()
    obs_det_t = np.array([int(round(dcoords[int(d)][2])) for d in obs_dets], dtype=np.int32)
    r_max_t = int(obs_det_t.max()) if len(obs_det_t) else 0

    src_p_arr = np.asarray(src_p_m, dtype=np.float64)
    src_llr = np.log((1.0 - src_p_arr) / src_p_arr).astype(np.float32)

    return {
        "V": V, "n_src": n_src, "n_tgt": n_tgt, "n_sg": len(s2g_idx), "n_dx": len(d2x_idx),
        "src_llr": src_llr, "s2g_ptr": s2g_ptr, "s2g_idx": s2g_idx,
        "g2s_ptr": g2s_ptr, "g2s_idx": g2s_idx, "sg_to_gs": sg_to_gs, "gs_to_sg": gs_to_sg,
        "d2x_ptr": d2x_ptr, "d2x_idx": d2x_idx, "x_dslot0": x_dslot0, "x_dslot1": x_dslot1,
        "x_u": x_u, "x_v": x_v, "x_obs": x_obs,
        "obs_eids": obs_eids, "obs_dets": obs_dets, "g2l_obs": g2l_obs, "V_obs": V_obs,
        "obs_det_t": obs_det_t, "r_max_t": r_max_t,
        "H_oo": H_oo, "H_oa": H_oa, "F_oa": F_oa, "uv_oa": uv_oa,
        "obs_u_loc": g2l_obs[x_u[obs_eids]],
        "obs_v_loc": np.where(x_v[obs_eids] >= 0, g2l_obs[np.maximum(0, x_v[obs_eids])], -1),
        "obs_is_L": x_obs[obs_eids].astype(np.uint8),
        "edge_t_approx": np.arange(len(obs_eids), dtype=np.int32),
    }


def precompute_edge_dyn_index(g: dict, edge_meta: dict, data_to_ancs, r_tot: int) -> dict:
    """Precompute vectorized gather indices matching `fast_edge_dw_nc` tags ('tl','sl','bd')."""
    V = g["V"]
    n_tgt = g["n_tgt"]
    x_u, x_v = g["x_u"], g["x_v"]

    tl_e, tl_tau, tl_s, tl_tu, tl_tv = [], [], [], [], []
    sl_e, sl_tm, sl_ancs, sl_tu, sl_su, sl_tv, sl_sv = [], [], [], [], [], [], []
    bd_e, bd_tu, bd_dqs = [], [], []

    for e in range(n_tgt):
        eid = make_eid(int(x_u[e]), int(x_v[e]), V)
        meta = edge_meta.get(eid)
        if meta is None:
            continue
        kind = meta[0]
        if kind == "tl":
            _, tau, s, tu, tv = meta
            if 0 <= tau < r_tot:
                tl_e.append(e); tl_tau.append(tau); tl_s.append(s); tl_tu.append(tu); tl_tv.append(tv)
        elif kind == "sl":
            _, t_mid, dq, tu, su, tv, sv = meta
            if dq >= 0 and len(data_to_ancs[dq]) > 0:
                sl_e.append(e); sl_tm.append(t_mid); sl_ancs.append(data_to_ancs[dq])
                sl_tu.append(tu); sl_su.append(su); sl_tv.append(tv); sl_sv.append(sv)
        elif kind == "bd":
            _, tu, _, dq_tuple = meta
            if dq_tuple:
                bd_e.append(e); bd_tu.append(tu)
                bd_dqs.append([data_to_ancs[dq] for dq in dq_tuple if len(data_to_ancs[dq]) > 0])

    max_sa = max((len(a) for a in sl_ancs), default=1)
    sl_amat = np.zeros((len(sl_e), max_sa), dtype=np.int32)
    sl_amask = np.zeros((len(sl_e), max_sa), dtype=np.int16)
    for i, ancs in enumerate(sl_ancs):
        sl_amat[i, : len(ancs)] = ancs
        sl_amask[i, : len(ancs)] = 1

    bd_flat_idx, bd_flat_tu, bd_flat_ancs = [], [], []
    for i, (tu, dq_anc_lists) in enumerate(zip(bd_tu, bd_dqs)):
        for ancs in dq_anc_lists:
            bd_flat_idx.append(i); bd_flat_tu.append(tu); bd_flat_ancs.append(ancs)
    max_ba = max((len(a) for a in bd_flat_ancs), default=1)
    bd_amat = np.zeros((len(bd_flat_idx), max_ba), dtype=np.int32)
    bd_amask = np.zeros((len(bd_flat_idx), max_ba), dtype=np.int16)
    for i, ancs in enumerate(bd_flat_ancs):
        bd_amat[i, : len(ancs)] = ancs
        bd_amask[i, : len(ancs)] = 1

    return {
        "tl_e": np.asarray(tl_e, dtype=np.int32),
        "tl_tau": np.asarray(tl_tau, dtype=np.int32),
        "tl_s": np.asarray(tl_s, dtype=np.int32),
        "tl_tu": np.asarray(tl_tu, dtype=np.int32),
        "tl_tv": np.asarray(tl_tv, dtype=np.int32),
        "sl_e": np.asarray(sl_e, dtype=np.int32),
        "sl_tm": np.asarray(sl_tm, dtype=np.int32),
        "sl_tu": np.asarray(sl_tu, dtype=np.int32),
        "sl_su": np.asarray(sl_su, dtype=np.int32),
        "sl_tv": np.asarray(sl_tv, dtype=np.int32),
        "sl_sv": np.asarray(sl_sv, dtype=np.int32),
        "sl_amat": sl_amat,
        "sl_amask": sl_amask,
        "sl_sub_u": np.asarray([(tu != tm and abs(tu - tm) <= 3) for tu, tm in zip(sl_tu, sl_tm)], dtype=np.int16),
        "sl_sub_v": np.asarray([(tv != tm and abs(tv - tm) <= 3) for tv, tm in zip(sl_tv, sl_tm)], dtype=np.int16),
        "bd_e": np.asarray(bd_e, dtype=np.int32),
        "bd_flat_idx": np.asarray(bd_flat_idx, dtype=np.int32),
        "bd_flat_tu": np.asarray(bd_flat_tu, dtype=np.int32),
        "bd_amat": bd_amat,
        "bd_amask": bd_amask,
    }


def compute_dw_tgt_batch(dets_u8, anc_u8, g, spec, grid_idx, tl_m_dw, tl_p_dw, sl_l_dw, r_tot: int) -> np.ndarray:
    """Exact vectorized equivalent of `fast_edge_dw_nc` over all target edges and shots."""
    V = g["V"]
    n_s = dets_u8.shape[0]
    n_tgt = g["n_tgt"]
    T_full = r_tot + 1

    pad_idx = np.where(grid_idx >= 0, grid_idx, V)
    act_m = (grid_idx >= 0).astype(np.int16)
    syn_pad = np.pad(dets_u8.astype(np.int16), ((0, 0), (0, 1)), constant_values=0)
    s_grid = syn_pad[:, pad_idx] * act_m[None, :, :]
    cs = np.concatenate([np.zeros((n_s, 1, 48), dtype=np.int16), np.cumsum(s_grid, axis=1)], axis=1)
    t_ar = np.arange(T_full)
    s7_nc = (cs[:, np.minimum(T_full, t_ar + 4), :] - cs[:, np.maximum(0, t_ar - 3), :]) - s_grid
    s10 = cs[:, np.minimum(T_full, t_ar + 6), :] - cs[:, np.maximum(0, t_ar - 4), :]

    dw_tgt = np.zeros((n_s, n_tgt), dtype=np.float32)
    tl_m_f = np.asarray(tl_m_dw, dtype=np.float32)
    tl_p_f = np.asarray(tl_p_dw, dtype=np.float32)
    sl_l_f = np.asarray(sl_l_dw, dtype=np.float32)

    if len(spec["tl_e"]) > 0:
        tau, s = spec["tl_tau"], spec["tl_s"]
        anc_tl = anc_u8[:, tau, s].astype(np.int32)
        p_out = s10[:, tau, s] - s_grid[:, spec["tl_tu"], s] - s_grid[:, spec["tl_tv"], s]
        p_bin = np.clip(p_out, 0, len(tl_p_f) - 1)
        dw_tgt[:, spec["tl_e"]] = tl_m_f[s[None, :], anc_tl] + tl_p_f[p_bin]

    if len(spec["sl_e"]) > 0:
        tm = spec["sl_tm"]
        tot_nc = np.zeros((n_s, len(spec["sl_e"])), dtype=np.int16)
        for k in range(spec["sl_amat"].shape[1]):
            tot_nc += s7_nc[:, tm, spec["sl_amat"][:, k]] * spec["sl_amask"][None, :, k]
        tot_nc -= s_grid[:, spec["sl_tu"], spec["sl_su"]] * spec["sl_sub_u"][None, :]
        tot_nc -= s_grid[:, spec["sl_tv"], spec["sl_sv"]] * spec["sl_sub_v"][None, :]
        dw_tgt[:, spec["sl_e"]] = sl_l_f[np.clip(tot_nc, 0, len(sl_l_f) - 1)]

    if len(spec["bd_flat_idx"]) > 0:
        tu_f = spec["bd_flat_tu"]
        tot_nc_b = np.zeros((n_s, len(spec["bd_flat_idx"])), dtype=np.int16)
        for k in range(spec["bd_amat"].shape[1]):
            tot_nc_b += s7_nc[:, tu_f, spec["bd_amat"][:, k]] * spec["bd_amask"][None, :, k]
        vals_b = 0.5 * sl_l_f[np.clip(tot_nc_b, 0, len(sl_l_f) - 1)]
        bd_best = np.zeros((n_s, len(spec["bd_e"])), dtype=np.float32)
        np.minimum.at(bd_best.T, spec["bd_flat_idx"], vals_b.T)
        dw_tgt[:, spec["bd_e"]] = bd_best

    return dw_tgt


def aggregate_dw_to_src_llr(dw_tgt: np.ndarray, g: dict, w_dw: float = 0.85, agg: str = "mean"):
    n_s = dw_tgt.shape[0]
    n_src = g["n_src"]
    s2g_ptr = g["s2g_ptr"]
    s2g_idx = g["s2g_idx"]
    degs = np.diff(s2g_ptr)
    max_d = int(degs.max()) if len(degs) else 0

    dw_src = np.zeros((n_s, n_src), dtype=np.float32)
    for k in range(max_d):
        hk = np.flatnonzero(degs > k)
        dw_src[:, hk] += dw_tgt[:, s2g_idx[s2g_ptr[hk] + k]]
    if agg == "mean":
        dw_src /= np.maximum(1, degs).astype(np.float32)[None, :]
    elif agg != "sum":
        raise ValueError(f"Unknown agg={agg}")

    return np.clip(g["src_llr"][None, :] + w_dw * dw_src, 0.25, 14.0).astype(np.float32), dw_src


def verify_dw_parity_once(dets_u8, anc_u8, g, spec, edge_meta, grid_idx, data_to_ancs, tl_m_dw, tl_p_dw, sl_l_dw, r_tot: int):
    n_chk = min(3, dets_u8.shape[0])
    V = g["V"]
    T_full = r_tot + 1
    dw_vec = compute_dw_tgt_batch(dets_u8[:n_chk], anc_u8[:n_chk], g, spec, grid_idx, tl_m_dw, tl_p_dw, sl_l_dw, r_tot)
    pad_idx = np.where(grid_idx >= 0, grid_idx, V)
    act_m = (grid_idx >= 0).astype(np.int32)
    t_ar = np.arange(T_full)
    max_err = 0.0
    for i in range(n_chk):
        pad = np.append(dets_u8[i], np.uint8(0))
        sg = (pad[pad_idx] * act_m).astype(np.int32)
        cs = np.vstack([np.zeros((1, 48), dtype=np.int32), np.cumsum(sg, axis=0)])
        s7_nc = (cs[np.minimum(T_full, t_ar + 4)] - cs[np.maximum(0, t_ar - 3)]) - sg
        s10 = cs[np.minimum(T_full, t_ar + 6)] - cs[np.maximum(0, t_ar - 4)]
        anc_s = anc_u8[i]
        for e in range(g["n_tgt"]):
            eid = make_eid(int(g["x_u"][e]), int(g["x_v"][e]), V)
            ref = fast_edge_dw_nc(eid, edge_meta, sg, s7_nc, s10, anc_s, data_to_ancs, tl_m_dw, tl_p_dw, sl_l_dw, r_tot)
            max_err = max(max_err, abs(float(dw_vec[i, e]) - ref))
    assert max_err < 1e-5, f"dynamic src_llr parity FAILED: {max_err}"


def build_hoo_rows_2(H_oo, V_obs: int) -> np.ndarray:
    csc = H_oo.tocsc()
    n_obs = csc.shape[1]
    out = np.full((n_obs, 2), V_obs, dtype=np.int32)
    indptr, indices = csc.indptr, csc.indices
    for c in range(n_obs):
        a, b = int(indptr[c]), int(indptr[c + 1])
        if b - a >= 1:
            out[c, 0] = int(indices[a])
        if b - a >= 2:
            out[c, 1] = int(indices[a + 1])
        if b - a > 2:
            raise AssertionError(f"H_oo column {c} has degree {b-a} > 2")
    return out


def select_capped_seam(mg4: np.ndarray, thr: float = 1.2, max_frac: float = 0.12) -> np.ndarray:
    """Select shots with |mg4| < thr, capped at the `max_frac` smallest |mg4| values in the block."""
    amg = np.abs(mg4)
    cand = np.flatnonzero(amg < thr)
    cap = max(1, int(round(max_frac * len(mg4))))
    if len(cand) > cap:
        keep_ord = np.argpartition(amg[cand], cap - 1)[:cap]
        cand = np.sort(cand[keep_ord])
    return cand


def _fast_mwpm_gap_self(args):
    syn_obs, W_obs, H_oo, H_oa, F_oa, obs_is_L, V_obs = args
    n = syn_obs.shape[0]
    preds = np.zeros(n, dtype=np.uint8)
    gaps = np.zeros(n, dtype=np.float32)
    sa = np.empty(V_obs + 1, dtype=np.uint8)
    for i in range(n):
        w = W_obs[i].astype(np.float64)
        sy = syn_obs[i]
        neg = w < 0.0
        w_abs = np.maximum(1e-7, np.abs(w))
        if np.any(neg):
            nc = np.flatnonzero(neg)
            xv = np.asarray(H_oo[:, nc].sum(axis=1)).ravel().astype(np.uint8) & 1
            sy_eff = sy ^ xv
            bo = int(np.sum(obs_is_L[nc])) & 1
        else:
            sy_eff, bo = sy, 0
        pm_oa = pymatching.Matching.from_check_matrix(H_oa, weights=w_abs, faults_matrix=F_oa)
        sa[:V_obs] = sy_eff
        sa[V_obs] = bo
        _, w0 = pm_oa.decode(sa, return_weight=True)
        sa[V_obs] = 1 ^ bo
        _, w1 = pm_oa.decode(sa, return_weight=True)
        g = w0 - w1
        gaps[i] = float(g)
        preds[i] = 1 if g > 0.0 else 0
    return preds, gaps


# --- Optional Apple Silicon MLX Metal GPU Backend (used by stage7_ebp_cv.py) ---

def _f2u(x: float) -> int:
    return int(np.frombuffer(np.float32(x).tobytes(), dtype=np.int32)[0])


def _ceil256(n: int) -> int:
    return ((n + 255) // 256) * 256


_METAL_KERNELS = None


def _get_metal_kernels():
    global _METAL_KERNELS
    if _METAL_KERNELS is not None:
        return _METAL_KERNELS
    if mx is None:
        raise ImportError("Apple Silicon MLX (`mlx`) is required for Metal EBP; install requirements-macos-mlx.txt or use stage8_cuda_ebp.py on CUDA.")

    msl_header = r"""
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
    _METAL_KERNELS = {
        "init_z2g": mx.fast.metal_kernel(
            name="ebp_init_z2g", input_names=["src_llr", "s2g_ptr", "meta"], output_names=["z2g"],
            source=r"""
            uint h = thread_position_in_grid.x; uint b = thread_position_in_grid.y;
            int n_src = meta[0]; int n_sg = meta[1]; float pscale = as_type<float>(meta[2]);
            if ((int)h >= n_src) return;
            int a = s2g_ptr[h]; int bb = s2g_ptr[h + 1]; float ll = src_llr[h] * pscale;
            ulong base = (ulong)b * (ulong)n_sg;
            for (int idx = a; idx < bb; ++idx) z2g[base + (ulong)idx] = ll;
            """,
        ),
        "init_z2g_dyn": mx.fast.metal_kernel(
            name="ebp_init_z2g_dyn", input_names=["src_llr_dyn", "s2g_ptr", "meta"], output_names=["z2g"],
            source=r"""
            uint h = thread_position_in_grid.x; uint b = thread_position_in_grid.y;
            int n_src = meta[0]; int n_sg = meta[1]; float pscale = as_type<float>(meta[2]);
            if ((int)h >= n_src) return;
            int a = s2g_ptr[h]; int bb = s2g_ptr[h + 1];
            float ll = src_llr_dyn[(ulong)b * (ulong)n_src + (ulong)h] * pscale;
            ulong base = (ulong)b * (ulong)n_sg;
            for (int idx = a; idx < bb; ++idx) z2g[base + (ulong)idx] = ll;
            """,
        ),
        "map_check": mx.fast.metal_kernel(
            name="ebp_map_check",
            input_names=["z2g", "x2g", "g2x_in", "g2z_in", "g2s_ptr", "gs_to_sg", "meta"],
            output_names=["g2x_out", "g2z_out"], header=msl_header,
            source=r"""
            uint e = thread_position_in_grid.x; uint b = thread_position_in_grid.y;
            int n_tgt = meta[0]; int n_sg = meta[1]; int it = meta[2]; float damp = as_type<float>(meta[3]);
            if ((int)e >= n_tgt) return;
            int a = g2s_ptr[e]; int bb = g2s_ptr[e + 1]; int deg = bb - a;
            if (deg <= 0) return; if (deg > 64) deg = 64;
            float pref[65]; float tz[64]; pref[0] = 1.0f;
            ulong zb = (ulong)b * (ulong)n_sg;
            for (int k = 0; k < deg; ++k) {
                float tv = clip_tanh_f(z2g[zb + (ulong)gs_to_sg[a + k]]);
                tz[k] = tv; pref[k + 1] = pref[k] * tv;
            }
            ulong ie = (ulong)b * (ulong)n_tgt + (ulong)e;
            float new_g2x = safe_atanh2_f(pref[deg]);
            g2x_out[ie] = (it == 0) ? new_g2x : (damp * g2x_in[ie] + (1.0f - damp) * new_g2x);
            float suf = clip_tanh_f(x2g[ie]);
            for (int k = deg - 1; k >= 0; --k) {
                int idx = a + k; float new_gz = safe_atanh2_f(pref[k] * suf);
                ulong zi = zb + (ulong)idx;
                g2z_out[zi] = (it == 0) ? new_gz : (damp * g2z_in[zi] + (1.0f - damp) * new_gz);
                suf *= tz[k];
            }
            """,
        ),
        "det_check": mx.fast.metal_kernel(
            name="ebp_det_check",
            input_names=["syn", "g2x", "c2x_in", "d2x_ptr", "d2x_idx", "x_dslot0", "x_dslot1", "meta"],
            output_names=["c2x_out"], header=msl_header,
            source=r"""
            uint d = thread_position_in_grid.x; uint b = thread_position_in_grid.y;
            int V = meta[0]; int n_tgt = meta[1]; int n_dx = meta[2]; int it = meta[3]; float damp = as_type<float>(meta[4]);
            if ((int)d >= V) return;
            int a = d2x_ptr[d]; int bb = d2x_ptr[d + 1]; int deg = bb - a;
            if (deg <= 0) return; if (deg > 48) deg = 48;
            float sgn = (syn[(ulong)b * (ulong)V + (ulong)d] != 0) ? -1.0f : 1.0f;
            float pref[49]; float tbuf[48]; pref[0] = 1.0f;
            ulong gb = (ulong)b * (ulong)n_tgt; ulong cb = (ulong)b * (ulong)n_dx;
            for (int k = 0; k < deg; ++k) {
                int idx = a + k; int e = d2x_idx[idx]; int s0 = x_dslot0[e]; int s1 = x_dslot1[e];
                float other = (s1 >= 0) ? ((idx == s0) ? c2x_in[cb + (ulong)s1] : c2x_in[cb + (ulong)s0]) : 0.0f;
                float tv = clip_tanh_f(g2x[gb + (ulong)e] + other);
                tbuf[k] = tv; pref[k + 1] = pref[k] * tv;
            }
            float suf = 1.0f;
            for (int k = deg - 1; k >= 0; --k) {
                int idx = a + k; float new_cx = safe_atanh2_f(sgn * pref[k] * suf);
                ulong ci = cb + (ulong)idx;
                c2x_out[ci] = (it == 0) ? new_cx : (damp * c2x_in[ci] + (1.0f - damp) * new_cx);
                suf *= tbuf[k];
            }
            """,
        ),
        "x2g": mx.fast.metal_kernel(
            name="ebp_x2g", input_names=["c2x", "x_dslot0", "x_dslot1", "meta"], output_names=["x2g"],
            source=r"""
            uint e = thread_position_in_grid.x; uint b = thread_position_in_grid.y;
            int n_tgt = meta[0]; int n_dx = meta[1];
            if ((int)e >= n_tgt) return;
            ulong cb = (ulong)b * (ulong)n_dx;
            int s0 = x_dslot0[e]; int s1 = x_dslot1[e];
            float v = c2x[cb + (ulong)s0];
            if (s1 >= 0) v += c2x[cb + (ulong)s1];
            x2g[(ulong)b * (ulong)n_tgt + (ulong)e] = v;
            """,
        ),
        "z2g": mx.fast.metal_kernel(
            name="ebp_z2g", input_names=["src_llr", "s2g_ptr", "sg_to_gs", "g2z", "meta"], output_names=["z2g"],
            source=r"""
            uint h = thread_position_in_grid.x; uint b = thread_position_in_grid.y;
            int n_src = meta[0]; int n_sg = meta[1]; float pscale = as_type<float>(meta[2]);
            if ((int)h >= n_src) return;
            int a = s2g_ptr[h]; int bb = s2g_ptr[h + 1]; ulong zb = (ulong)b * (ulong)n_sg;
            float tot = src_llr[h] * pscale;
            for (int idx = a; idx < bb; ++idx) tot += g2z[zb + (ulong)sg_to_gs[idx]];
            for (int idx = a; idx < bb; ++idx) z2g[zb + (ulong)idx] = tot - g2z[zb + (ulong)sg_to_gs[idx]];
            """,
        ),
        "z2g_dyn": mx.fast.metal_kernel(
            name="ebp_z2g_dyn", input_names=["src_llr_dyn", "s2g_ptr", "sg_to_gs", "g2z", "meta"], output_names=["z2g"],
            source=r"""
            uint h = thread_position_in_grid.x; uint b = thread_position_in_grid.y;
            int n_src = meta[0]; int n_sg = meta[1]; float pscale = as_type<float>(meta[2]);
            if ((int)h >= n_src) return;
            int a = s2g_ptr[h]; int bb = s2g_ptr[h + 1]; ulong zb = (ulong)b * (ulong)n_sg;
            float tot = src_llr_dyn[(ulong)b * (ulong)n_src + (ulong)h] * pscale;
            for (int idx = a; idx < bb; ++idx) tot += g2z[zb + (ulong)sg_to_gs[idx]];
            for (int idx = a; idx < bb; ++idx) z2g[zb + (ulong)idx] = tot - g2z[zb + (ulong)sg_to_gs[idx]];
            """,
        ),
    }
    return _METAL_KERNELS


def run_metal_ebp(dets_u8: np.ndarray, g: dict, n_iters: int, damp: float, prior_scale: float, vram_budget_gb: float = 4.0, save_t20: bool = False):
    K = _get_metal_kernels()
    n_shots, V = dets_u8.shape
    n_src, n_tgt, n_sg, n_dx = g["n_src"], g["n_tgt"], g["n_sg"], g["n_dx"]
    bytes_per_shot = (2 * n_sg + 2 * n_dx + 3 * n_tgt + V) * 4
    B_max = max(16, min(1024, n_shots, int((vram_budget_gb * 1e9) // max(1, bytes_per_shot))))
    if B_max >= 32:
        B_max = (B_max // 32) * 32

    src_llr_mx = mx.array(g["src_llr"], dtype=mx.float32)
    s2g_ptr_mx = mx.array(g["s2g_ptr"], dtype=mx.int32)
    g2s_ptr_mx = mx.array(g["g2s_ptr"], dtype=mx.int32)
    sg_to_gs_mx = mx.array(g["sg_to_gs"], dtype=mx.int32)
    gs_to_sg_mx = mx.array(g["gs_to_sg"], dtype=mx.int32)
    d2x_ptr_mx = mx.array(g["d2x_ptr"], dtype=mx.int32)
    d2x_idx_mx = mx.array(g["d2x_idx"], dtype=mx.int32)
    x_dslot0_mx = mx.array(g["x_dslot0"], dtype=mx.int32)
    x_dslot1_mx = mx.array(g["x_dslot1"], dtype=mx.int32)
    obs_eids_mx = mx.array(g["obs_eids"], dtype=mx.int32)

    g_src, g_tgt, g_det = _ceil256(n_src), _ceil256(n_tgt), _ceil256(V)
    ps_u, dm_u = _f2u(prior_scale), _f2u(damp)
    meta_init = mx.array([n_src, n_sg, ps_u], dtype=mx.int32)
    meta_x2g = mx.array([n_tgt, n_dx], dtype=mx.int32)
    meta_z2g = mx.array([n_src, n_sg, ps_u], dtype=mx.int32)
    meta_maps = [mx.array([n_tgt, n_sg, it, dm_u], dtype=mx.int32) for it in range(n_iters)]
    meta_dets = [mx.array([V, n_tgt, n_dx, it, dm_u], dtype=mx.int32) for it in range(n_iters)]

    n_obs_e = len(g["obs_eids"])
    out_obs = np.empty((n_shots, n_obs_e), dtype=np.float16)
    out_t20 = np.empty((n_shots, n_obs_e), dtype=np.float16) if save_t20 else None

    for s0 in range(0, n_shots, B_max):
        s1 = min(n_shots, s0 + B_max)
        bs = s1 - s0
        syn_mx = mx.array(dets_u8[s0:s1], dtype=mx.uint8)
        z2g = K["init_z2g"](inputs=[src_llr_mx, s2g_ptr_mx, meta_init], grid=(g_src, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_sg)], output_dtypes=[mx.float32])[0]
        g2z = mx.zeros((bs, n_sg), dtype=mx.float32)
        x2g = mx.zeros((bs, n_tgt), dtype=mx.float32)
        g2x = mx.zeros((bs, n_tgt), dtype=mx.float32)
        c2x = mx.zeros((bs, n_dx), dtype=mx.float32)
        mx.eval(z2g, g2z, x2g, g2x, c2x)
        for it in range(n_iters):
            g2x, g2z = K["map_check"](inputs=[z2g, x2g, g2x, g2z, g2s_ptr_mx, gs_to_sg_mx, meta_maps[it]], grid=(g_tgt, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_tgt), (bs, n_sg)], output_dtypes=[mx.float32, mx.float32])
            c2x = K["det_check"](inputs=[syn_mx, g2x, c2x, d2x_ptr_mx, d2x_idx_mx, x_dslot0_mx, x_dslot1_mx, meta_dets[it]], grid=(g_det, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_dx)], output_dtypes=[mx.float32])[0]
            x2g = K["x2g"](inputs=[c2x, x_dslot0_mx, x_dslot1_mx, meta_x2g], grid=(g_tgt, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_tgt)], output_dtypes=[mx.float32])[0]
            z2g = K["z2g"](inputs=[src_llr_mx, s2g_ptr_mx, sg_to_gs_mx, g2z, meta_z2g], grid=(g_src, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_sg)], output_dtypes=[mx.float32])[0]
            if save_t20 and it == 19:
                sel20 = mx.take(g2x, obs_eids_mx, axis=1).astype(mx.float16)
                mx.eval(sel20)
                out_t20[s0:s1] = np.array(sel20, copy=False)
            if (it & 1) == 1 or it == n_iters - 1 or (save_t20 and it == 19):
                mx.eval(g2x, g2z, c2x, x2g, z2g)
        sel_f = mx.take(g2x, obs_eids_mx, axis=1).astype(mx.float16)
        mx.eval(sel_f)
        out_obs[s0:s1] = np.array(sel_f, copy=False)
    return out_obs, out_t20


def run_metal_ebp_dyn_chunked(
    dets_u8: np.ndarray,
    src_llr_fn,
    g: dict,
    n_iters: int = 60,
    damp: float = 0.5,
    prior_scale: float = 0.80,
    vram_budget_gb: float = 3.0,
    max_batch: int = 512,
):
    K = _get_metal_kernels()
    n_shots, V = dets_u8.shape
    n_src, n_tgt, n_sg, n_dx = g["n_src"], g["n_tgt"], g["n_sg"], g["n_dx"]
    bytes_per_shot = (2 * n_sg + 2 * n_dx + 3 * n_tgt + n_src + V) * 4
    B_max = max(16, min(max_batch, n_shots, int((vram_budget_gb * 1e9) // max(1, bytes_per_shot))))
    if B_max >= 32:
        B_max = (B_max // 32) * 32

    s2g_ptr_mx = mx.array(g["s2g_ptr"], dtype=mx.int32)
    g2s_ptr_mx = mx.array(g["g2s_ptr"], dtype=mx.int32)
    sg_to_gs_mx = mx.array(g["sg_to_gs"], dtype=mx.int32)
    gs_to_sg_mx = mx.array(g["gs_to_sg"], dtype=mx.int32)
    d2x_ptr_mx = mx.array(g["d2x_ptr"], dtype=mx.int32)
    d2x_idx_mx = mx.array(g["d2x_idx"], dtype=mx.int32)
    x_dslot0_mx = mx.array(g["x_dslot0"], dtype=mx.int32)
    x_dslot1_mx = mx.array(g["x_dslot1"], dtype=mx.int32)
    obs_eids_mx = mx.array(g["obs_eids"], dtype=mx.int32)

    g_src, g_tgt, g_det = _ceil256(n_src), _ceil256(n_tgt), _ceil256(V)
    ps_u, dm_u = _f2u(prior_scale), _f2u(damp)
    meta_init = mx.array([n_src, n_sg, ps_u], dtype=mx.int32)
    meta_x2g = mx.array([n_tgt, n_dx], dtype=mx.int32)
    meta_z2g = mx.array([n_src, n_sg, ps_u], dtype=mx.int32)
    meta_maps = [mx.array([n_tgt, n_sg, it, dm_u], dtype=mx.int32) for it in range(n_iters)]
    meta_dets = [mx.array([V, n_tgt, n_dx, it, dm_u], dtype=mx.int32) for it in range(n_iters)]

    out_obs = np.empty((n_shots, len(g["obs_eids"])), dtype=np.float16)
    for s0 in range(0, n_shots, B_max):
        s1 = min(n_shots, s0 + B_max)
        bs = s1 - s0
        syn_mx = mx.array(dets_u8[s0:s1], dtype=mx.uint8)
        sd_mx = mx.array(src_llr_fn(s0, s1), dtype=mx.float32)
        z2g = K["init_z2g_dyn"](inputs=[sd_mx, s2g_ptr_mx, meta_init], grid=(g_src, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_sg)], output_dtypes=[mx.float32])[0]
        g2z = mx.zeros((bs, n_sg), dtype=mx.float32)
        x2g = mx.zeros((bs, n_tgt), dtype=mx.float32)
        g2x = mx.zeros((bs, n_tgt), dtype=mx.float32)
        c2x = mx.zeros((bs, n_dx), dtype=mx.float32)
        mx.eval(z2g, g2z, x2g, g2x, c2x)
        for it in range(n_iters):
            g2x, g2z = K["map_check"](inputs=[z2g, x2g, g2x, g2z, g2s_ptr_mx, gs_to_sg_mx, meta_maps[it]], grid=(g_tgt, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_tgt), (bs, n_sg)], output_dtypes=[mx.float32, mx.float32])
            c2x = K["det_check"](inputs=[syn_mx, g2x, c2x, d2x_ptr_mx, d2x_idx_mx, x_dslot0_mx, x_dslot1_mx, meta_dets[it]], grid=(g_det, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_dx)], output_dtypes=[mx.float32])[0]
            x2g = K["x2g"](inputs=[c2x, x_dslot0_mx, x_dslot1_mx, meta_x2g], grid=(g_tgt, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_tgt)], output_dtypes=[mx.float32])[0]
            z2g = K["z2g_dyn"](inputs=[sd_mx, s2g_ptr_mx, sg_to_gs_mx, g2z, meta_z2g], grid=(g_src, bs, 1), threadgroup=(256, 1, 1), output_shapes=[(bs, n_sg)], output_dtypes=[mx.float32])[0]
            if (it & 1) == 1 or it == n_iters - 1:
                mx.eval(g2x, g2z, c2x, x2g, z2g)
        sel = mx.take(g2x, obs_eids_mx, axis=1).astype(mx.float16)
        mx.eval(sel)
        out_obs[s0:s1] = np.array(sel, copy=False)
        del syn_mx, sd_mx, z2g, g2z, x2g, g2x, c2x, sel
        mx.clear_cache()

    gc.collect()
    return out_obs
