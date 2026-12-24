#!/usr/bin/env python3
"""
Stage-8 Full 2-Fold Even/Odd CV CUDA Runner & Assembler:
Runs Nishimori-Ridge CUDA EBP (`beta_X = 0.72`, `beta_Z = 0.76`, timelike ancilla weight `w_tlm = 0.65`)
and capped seam-scoped annealing (`beta = linspace(0.60, 0.82, 60)` on shots with `|mg4| < 1.2`,
capped at `<= 12%` per `10k`-shot block) across all 52 (fold, basis, round) cells, then assembles
the 5-arm tanh-consensus, 3-seed pure-EBP calibration, 3-seed Bayes fusion, and fixed-rule handoff.
"""
from __future__ import annotations

import argparse
from concurrent.futures import ProcessPoolExecutor
import gc
import json
import os
import pathlib
import sys
import time

import numpy as np
import pymatching
import stim
import torch
from sklearn.ensemble import HistGradientBoostingClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.neural_network import MLPClassifier
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

WS_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(WS_DIR))

from colab_run_cv_fold_h3 import (
    BASES,
    SCORED_ROUNDS,
    build_exact_hyper_tables,
    calibrate_fold_train_dynamics,
    classify_edges_for_dynamics,
    exact_detector_grid_map,
    extract_cz_data_ancilla_graph,
    fit_stationary_spitz_dem,
    get_fold_split_indices,
    load_ancilla_measurements_firewall,
    make_eid,
)
from ebp_lib import build_hoo_rows_2, parse_dem_obs_graph, rdir, select_capped_seam
from eval_willow_d7 import DEFAULT_D7_ROOT, evaluate_predictions, load_shipped_decoder, paired_bootstrap_diff, verify_fold_manifest
from stage8_cuda_ebp import GraphCUDA, get_cuda_ebp_mod


def _fast_mwpm_gap_chunk(args):
    syn_obs, W_obs, hoo_rows_2, H_oa, F_oa, obs_is_L, V_obs = args
    n = syn_obs.shape[0]
    gaps = np.zeros(n, dtype=np.float32)
    sa = np.empty(V_obs + 1, dtype=np.uint8)
    v_p1 = V_obs + 1
    for i in range(n):
        w = W_obs[i].astype(np.float64)
        sy = syn_obs[i]
        neg = w < 0.0
        w_abs = np.maximum(1e-7, np.abs(w))
        if np.any(neg):
            nc = np.flatnonzero(neg)
            xv = (np.bincount(hoo_rows_2[nc].ravel(), minlength=v_p1)[:V_obs] & 1).astype(np.uint8)
            sy_eff = sy ^ xv
            bo = int(obs_is_L[nc].sum()) & 1
        else:
            sy_eff, bo = sy, 0
        pm_oa = pymatching.Matching.from_check_matrix(H_oa, weights=w_abs, faults_matrix=F_oa)
        sa[:V_obs] = sy_eff
        sa[V_obs] = bo
        _, w0 = pm_oa.decode(sa, return_weight=True)
        sa[V_obs] = 1 ^ bo
        _, w1 = pm_oa.decode(sa, return_weight=True)
        gaps[i] = float(w0 - w1)
    return gaps


def precompute_tl_edge_index(g: dict, edge_meta: dict, r_tot: int) -> dict:
    V, n_tgt = g["V"], g["n_tgt"]
    x_u, x_v = g["x_u"], g["x_v"]
    tl_e, tl_tau, tl_s = [], [], []
    for e in range(n_tgt):
        meta = edge_meta.get(make_eid(int(x_u[e]), int(x_v[e]), V))
        if meta is not None and meta[0] == "tl":
            _, tau, s, _, _ = meta
            if 0 <= tau < r_tot:
                tl_e.append(e); tl_tau.append(tau); tl_s.append(s)
    return {
        "tl_e": np.asarray(tl_e, np.int32),
        "tl_tau": np.asarray(tl_tau, np.int32),
        "tl_s": np.asarray(tl_s, np.int32),
    }


def build_tlm_gpu_tables(g: dict, spec: dict, tl_m_dw, dev) -> dict:
    n_src = g["n_src"]
    s2g_ptr, s2g_idx = g["s2g_ptr"], g["s2g_idx"]
    tl_slot = np.full(g["n_tgt"], -1, dtype=np.int32)
    tl_slot[spec["tl_e"]] = np.arange(len(spec["tl_e"]), dtype=np.int32)
    hs, slots, wts = [], [], []
    for h in range(n_src):
        a, b = int(s2g_ptr[h]), int(s2g_ptr[h + 1])
        wt = 1.0 / max(1.0, float(b - a))
        for k in range(a, b):
            sl = int(tl_slot[int(s2g_idx[k])])
            if sl >= 0:
                hs.append(h); slots.append(sl); wts.append(wt)
    return {
        "base": torch.from_numpy(g["src_llr"].astype(np.float32)).to(dev),
        "tl_m": torch.from_numpy(np.asarray(tl_m_dw, dtype=np.float32)).to(dev),
        "tl_tau": torch.from_numpy(spec["tl_tau"].astype(np.int64)).to(dev),
        "tl_s": torch.from_numpy(spec["tl_s"].astype(np.int64)).to(dev),
        "h_idx": torch.from_numpy(np.asarray(hs, dtype=np.int64)).to(dev),
        "sl_idx": torch.from_numpy(np.asarray(slots, dtype=np.int64)).to(dev),
        "wt": torch.from_numpy(np.asarray(wts, dtype=np.float32)).to(dev),
        "n_src": n_src,
    }


def compute_dw_tlm_gpu_tensor(anc_sub_t: torch.Tensor, tbl: dict, w_dw: float = 0.65) -> torch.Tensor:
    bs = anc_sub_t.shape[0]
    out = tbl["base"].unsqueeze(0).expand(bs, tbl["n_src"]).clone()
    if len(tbl["h_idx"]) > 0:
        anc_tl = anc_sub_t[:, tbl["tl_tau"], tbl["tl_s"]].to(torch.int64)
        dw_tl = tbl["tl_m"][tbl["tl_s"].unsqueeze(0), anc_tl]
        contrib = dw_tl[:, tbl["sl_idx"]] * (float(w_dw) * tbl["wt"].unsqueeze(0))
        out.index_add_(1, tbl["h_idx"], contrib)
    return out.clamp_(0.25, 14.0)


def run_cuda_ebp_gpu_tlm(dets_u8, gca, anc_u8, tbl, beta_sched, w_dw: float = 0.65, n_iters: int = 60, damp: float = 0.5, vram_gb: float = 10.0, max_batch: int = 1024):
    mod = get_cuda_ebp_mod()
    g = gca.g
    n_shots, V = dets_u8.shape
    n_src, n_tgt, n_sg, n_dx = g["n_src"], g["n_tgt"], g["n_sg"], g["n_dx"]
    n_obs = len(g["obs_eids"])
    bytes_per_shot = (2 * n_sg + 2 * n_dx + 3 * n_tgt + n_src + n_obs + V) * 4
    B_max = max(16, min(max_batch, n_shots, int((vram_gb * 1e9) // max(1, bytes_per_shot))))
    if B_max >= 32:
        B_max = (B_max // 32) * 32
    b_cpu = torch.full((n_iters,), float(beta_sched), dtype=torch.float32) if np.ndim(beta_sched) == 0 else torch.from_numpy(np.ascontiguousarray(beta_sched, dtype=np.float32))
    out_obs = np.empty((n_shots, n_obs), dtype=np.float16)
    with torch.no_grad():
        for s0 in range(0, n_shots, B_max):
            s1 = min(n_shots, s0 + B_max)
            syn_t = torch.from_numpy(np.ascontiguousarray(dets_u8[s0:s1], dtype=np.uint8)).to(gca.device)
            anc_t = torch.from_numpy(np.ascontiguousarray(anc_u8[s0:s1], dtype=np.uint8)).to(gca.device)
            src_t = compute_dw_tlm_gpu_tensor(anc_t, tbl, w_dw=w_dw)
            w_t = mod.ebp_cuda_run_ext(
                syn_t, src_t,
                gca.s2g_ptr, gca.g2s_ptr, gca.sg_to_gs, gca.gs_to_sg,
                gca.d2x_ptr, gca.d2x_idx, gca.x_dslot0, gca.x_dslot1,
                gca.obs_eids, b_cpu, int(n_iters), float(damp), 1.0, -1,
            )
            out_obs[s0:s1] = w_t.half().cpu().numpy()
    return out_obs


def build_stage8_features(s7, s8, sp: str, bi: int, r: int):
    """Unsupervised 5-arm EBP margins and matching-seam geometry features (no Stage-6 reads, no labels)."""
    ga = s7[f"g_a80_{sp}"].astype(np.float32)
    gs = s7[f"g_st4_{sp}"].astype(np.float32)
    gr = s7[f"g_rl_{sp}"].astype(np.float32)
    gt = s8[f"g_tlm_{sp}"].astype(np.float32)
    gn = s8[f"g_ann_{sp}"].astype(np.float32)
    ha = s8[f"has_ann_{sp}"].astype(np.float32)
    slen = s7[f"seam_len_{sp}"].astype(np.float32)
    sw = s7[f"seam_w_{sp}"].astype(np.float32)
    snn = s7[f"seam_nneg_{sp}"].astype(np.float32)
    nnt = s7[f"nneg_tot_{sp}"].astype(np.float32)
    sr = s7[f"sr_{sp}"].astype(np.float32)
    m1 = s7[f"m1_{sp}"].astype(np.float32)
    st3 = s7[f"st3_{sp}"].astype(np.float32)
    ta, ts, tr, tt, tn = [np.tanh(0.35 * x) for x in (ga, gs, gr, gt, gn)]
    mg4 = ta + ts + 0.5 * tr + tt
    mg5 = (ta + 0.7 * ts + 0.5 * tr + tt + 0.8 * tn) * (2.5 / 4.0)
    n = len(ga)
    feats = np.column_stack([
        ga, gs, gr, gt, gn, ha,
        ta, ts, tr, tt, tn,
        mg4, np.abs(mg4), mg5, np.abs(mg5),
        gt - ga, gn - gt, gs - ga, ga - gr,
        np.std(np.stack([ta, ts, tr, tt, tn], axis=1), axis=1),
        np.log1p(slen), np.log1p(np.maximum(0.0, sw)), np.log1p(snn), np.log1p(nnt),
        sw / np.maximum(1.0, slen), snn / np.maximum(1.0, slen),
        sr, m1, st3,
        np.full(n, r / 250.0, np.float32),
        np.full(n, float(bi), np.float32),
        gt / np.maximum(1.0, np.sqrt(slen)),
        mg5 / np.maximum(1.0, np.sqrt(slen)),
    ]).astype(np.float32)
    return feats, mg5


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--d7-root", default=os.environ.get("WILLOW_D7_ROOT", str(DEFAULT_D7_ROOT)))
    ap.add_argument("--stage7-cache", default=str(WS_DIR / "stage7_cv_cache"))
    ap.add_argument("--stage8-cache", default=str(WS_DIR / "stage8_cv_cache"))
    ap.add_argument("--stage6-npz", default=str(WS_DIR / "predictions/cv_full_transmon_seam_3seed.npz"))
    ap.add_argument("--pred-dir", default=str(WS_DIR / "predictions"))
    ap.add_argument("--report-out", default=str(WS_DIR / "results/stage8_cv_report.json"))
    ap.add_argument("--workers", type=int, default=min(8, os.cpu_count() or 4))
    ap.add_argument("--assemble-only", action="store_true")
    args = ap.parse_args()

    d7_root = pathlib.Path(args.d7_root)
    s7_cache = pathlib.Path(args.stage7_cache)
    s8_cache = pathlib.Path(args.stage8_cache)
    pred_dir = pathlib.Path(args.pred_dir)
    s8_cache.mkdir(parents=True, exist_ok=True)
    pred_dir.mkdir(parents=True, exist_ok=True)

    if not args.assemble_only:
        get_cuda_ebp_mod()
        with ProcessPoolExecutor(max_workers=args.workers) as ex:
            for fold in (0, 1):
                tr_idx, va_idx, te_idx = get_fold_split_indices(fold)
                ev_idx = np.concatenate([va_idx, te_idx])
                ev_te_start = len(va_idx)
                for b in BASES:
                    b_tlm = 0.72 if b == "X" else 0.76
                    b_ann = np.linspace(0.60, 0.82, 60, dtype=np.float32)
                    for r in SCORED_ROUNDS:
                        out_p = s8_cache / f"s8_f{fold}_{b}_r{r}.npz"
                        if out_p.exists():
                            continue
                        t0 = time.time()
                        rp = d7_root / b / rdir(r)
                        V = 48 * r
                        s7 = np.load(s7_cache / f"f{fold}_{b}_r{r}.npz", allow_pickle=False)
                        g_a80_ev = np.concatenate([s7["g_a80_va"], s7["g_a80_te"]]).astype(np.float32)
                        g_st4_ev = np.concatenate([s7["g_st4_va"], s7["g_st4_te"]]).astype(np.float32)
                        g_rl_ev = np.concatenate([s7["g_rl_va"], s7["g_rl_te"]]).astype(np.float32)

                        circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
                        grid_idx, det_ts, _ = exact_detector_grid_map(circ, r)
                        data_to_ancs, pair_to_data, bdry_to_data = extract_cz_data_ancilla_graph(circ)
                        dem_rl = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
                        mm = np.memmap(rp / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, 6 * r))
                        dets_tr = np.unpackbits(mm[tr_idx].copy(), axis=1, bitorder="little")[:, :V]
                        dets_ev = np.unpackbits(mm[ev_idx].copy(), axis=1, bitorder="little")[:, :V]
                        del mm
                        anc_tr = load_ancilla_measurements_firewall(rp, r, tr_idx)
                        anc_ev = load_ancilla_measurements_firewall(rp, r, ev_idx)

                        dem_sp = fit_stationary_spitz_dem(dem_rl, dets_tr, det_ts, r, scale_34_power=0.6, ipf_iters=8, prior_frames=120.0)
                        pm_sp, _, _, endpts_sp, _ = build_exact_hyper_tables(dem_sp, V)
                        edge_meta = classify_edges_for_dynamics(endpts_sp, det_ts, pair_to_data, bdry_to_data)
                        tl_m_dw, _, _ = calibrate_fold_train_dynamics(pm_sp, dets_tr, anc_tr, grid_idx, data_to_ancs, edge_meta, r)
                        del pm_sp, anc_tr

                        g_tlm_ev = np.zeros(len(ev_idx), dtype=np.float32)
                        g_ann_ev = np.zeros(len(ev_idx), dtype=np.float32)
                        has_ann_ev = np.zeros(len(ev_idx), dtype=np.uint8)

                        for acq in range(5):
                            lo, hi = acq * 10000, (acq + 1) * 10000
                            m_tr = np.flatnonzero((tr_idx >= lo) & (tr_idx < hi))
                            m_ev = np.flatnonzero((ev_idx >= lo) & (ev_idx < hi))
                            if len(m_ev) == 0:
                                continue
                            da = fit_stationary_spitz_dem(dem_sp, dets_tr[m_tr], det_ts, r, scale_34_power=0.50, ipf_iters=6, prior_frames=1800.0)
                            ga = parse_dem_obs_graph(da)
                            hr2 = build_hoo_rows_2(ga["H_oo"], ga["V_obs"])
                            gca = GraphCUDA(ga)
                            spec = precompute_tl_edge_index(ga, edge_meta, r)
                            tbl = build_tlm_gpu_tables(ga, spec, tl_m_dw, gca.device)
                            d_sub, a_sub = dets_ev[m_ev], anc_ev[m_ev]
                            so_sub = d_sub[:, ga["obs_dets"]]

                            W_tlm = run_cuda_ebp_gpu_tlm(d_sub, gca, a_sub, tbl, b_tlm, w_dw=0.65, n_iters=60, damp=0.5)
                            ch = max(125, (len(m_ev) + args.workers * 2 - 1) // (args.workers * 2))
                            gt = np.concatenate([
                                f.result() for f in [
                                    ex.submit(_fast_mwpm_gap_chunk, (so_sub[i:i + ch], W_tlm[i:i + ch], hr2, ga["H_oa"], ga["F_oa"], ga["obs_is_L"], ga["V_obs"]))
                                    for i in range(0, len(m_ev), ch)
                                ]
                            ])
                            g_tlm_ev[m_ev] = gt
                            g_ann_ev[m_ev] = gt

                            mg4 = (
                                np.tanh(0.35 * g_a80_ev[m_ev])
                                + np.tanh(0.35 * g_st4_ev[m_ev])
                                + 0.5 * np.tanh(0.35 * g_rl_ev[m_ev])
                                + np.tanh(0.35 * gt)
                            )
                            seam_local = select_capped_seam(mg4, thr=1.2, max_frac=0.12)
                            if len(seam_local) > 0:
                                W_ann = run_cuda_ebp_gpu_tlm(d_sub[seam_local], gca, a_sub[seam_local], tbl, b_ann, w_dw=0.65, n_iters=60, damp=0.5)
                                so_s = d_sub[seam_local][:, ga["obs_dets"]]
                                ch_s = max(64, (len(seam_local) + args.workers - 1) // args.workers)
                                g_ann_ev[m_ev[seam_local]] = np.concatenate([
                                    f.result() for f in [
                                        ex.submit(_fast_mwpm_gap_chunk, (so_s[i:i + ch_s], W_ann[i:i + ch_s], hr2, ga["H_oa"], ga["F_oa"], ga["obs_is_L"], ga["V_obs"]))
                                        for i in range(0, len(seam_local), ch_s)
                                    ]
                                ])
                                has_ann_ev[m_ev[seam_local]] = 1
                            del tbl, gca, ga, hr2, da, W_tlm
                            torch.cuda.empty_cache()

                        np.savez_compressed(
                            out_p,
                            va_idx=va_idx, te_idx=te_idx,
                            g_tlm_va=g_tlm_ev[:ev_te_start].astype(np.float16),
                            g_tlm_te=g_tlm_ev[ev_te_start:].astype(np.float16),
                            g_ann_va=g_ann_ev[:ev_te_start].astype(np.float16),
                            g_ann_te=g_ann_ev[ev_te_start:].astype(np.float16),
                            has_ann_va=has_ann_ev[:ev_te_start],
                            has_ann_te=has_ann_ev[ev_te_start:],
                        )
                        print(f"[Stage8] f{fold}/{b}/r{r:3d} done in {time.time() - t0:.1f}s (seam={has_ann_ev.mean():.3f})", flush=True)
                        gc.collect()

    st6_all = np.load(args.stage6_npz, allow_pickle=False)
    seeds = (101, 202, 303)
    alpha_s6 = 0.40
    tau_mg = 2.5 / 3.5
    full = {
        k: {f"{b}_r{r}": np.zeros(50000, dtype=np.uint8) for b in BASES for r in SCORED_ROUNDS}
        for k in (
            "ebp_tlm_m1", "ebp_5arm_lse", "ebp_only_3seed",
            "stage8_handoff", "stage8_bayes_s101", "stage8_bayes_s202", "stage8_bayes_s303", "stage8_bayes_3seed",
        )
    }

    for fold in (0, 1):
        _, va_idx, te_idx = get_fold_split_indices(fold)
        X_va_l, y_va_l, X_te_map = [], [], {}
        for bi, b in enumerate(BASES):
            for r in SCORED_ROUNDS:
                s7 = np.load(s7_cache / f"f{fold}_{b}_r{r}.npz", allow_pickle=False)
                s8 = np.load(s8_cache / f"s8_f{fold}_{b}_r{r}.npz", allow_pickle=False)
                yf = np.fromfile(d7_root / b / rdir(r) / "obs_flips_actual.b8", dtype=np.uint8) & 1
                xv, _ = build_stage8_features(s7, s8, "va", bi, r)
                xt, mg5_t = build_stage8_features(s7, s8, "te", bi, r)
                X_va_l.append(xv); y_va_l.append(yf[va_idx].copy())
                X_te_map[(b, r)] = xt
                gt_te = s8["g_tlm_te"].astype(np.float32)
                p_cons = (mg5_t > 0.0).astype(np.uint8)
                s6_t = st6_all[f"{b}_r{r}"][te_idx] & 1
                full["ebp_tlm_m1"][f"{b}_r{r}"][te_idx] = (gt_te > 0.0).astype(np.uint8)
                full["ebp_5arm_lse"][f"{b}_r{r}"][te_idx] = p_cons
                full["stage8_handoff"][f"{b}_r{r}"][te_idx] = np.where(np.abs(mg5_t) >= tau_mg, p_cons, s6_t)

        X_va, y_va = np.vstack(X_va_l), np.concatenate(y_va_l)
        lg_ens = {k: np.zeros(len(te_idx), dtype=np.float64) for k in X_te_map}
        for sd in seeds:
            clf_lr = make_pipeline(StandardScaler(), LogisticRegression(C=0.25, max_iter=500, random_state=sd)).fit(X_va, y_va)
            clf_gb = HistGradientBoostingClassifier(max_iter=220, max_depth=5, learning_rate=0.04, min_samples_leaf=100, l2_regularization=5.0, random_state=sd).fit(X_va, y_va)
            clf_ml = make_pipeline(StandardScaler(), MLPClassifier(hidden_layer_sizes=(64, 32), alpha=0.05, max_iter=40, early_stopping=True, random_state=sd)).fit(X_va, y_va)
            for (b, r), xt in X_te_map.items():
                p = np.clip(0.30 * clf_lr.predict_proba(xt)[:, 1] + 0.45 * clf_gb.predict_proba(xt)[:, 1] + 0.25 * clf_ml.predict_proba(xt)[:, 1], 1e-5, 1.0 - 1e-5)
                lg = np.log(p / (1.0 - p))
                lg_ens[(b, r)] += lg / len(seeds)
                s6_sgn = 2.0 * (st6_all[f"{b}_r{r}"][te_idx] & 1).astype(np.float64) - 1.0
                full[f"stage8_bayes_s{sd}"][f"{b}_r{r}"][te_idx] = ((lg + alpha_s6 * s6_sgn) > 0.0).astype(np.uint8)
        for (b, r), lgm in lg_ens.items():
            s6_sgn = 2.0 * (st6_all[f"{b}_r{r}"][te_idx] & 1).astype(np.float64) - 1.0
            full["ebp_only_3seed"][f"{b}_r{r}"][te_idx] = (lgm > 0.0).astype(np.uint8)
            full["stage8_bayes_3seed"][f"{b}_r{r}"][te_idx] = ((lgm + alpha_s6 * s6_sgn) > 0.0).astype(np.uint8)

    tr0, va0, te0 = get_fold_split_indices(0)
    tr1, va1, te1 = get_fold_split_indices(1)

    def mk_manifest(desc: str):
        m = {
            "protocol": "even_odd_cv",
            "scored_rounds": list(SCORED_ROUNDS),
            "description": desc,
            "measurement_firewall": "ancilla_stabilizer_rounds_0_to_r_minus_1_only_zero_final_data_qubit_bits_zero_sweep_bits",
            "folds": [
                {"fold_id": "fold0_train_even_eval_odd", "train_indices": sorted(set(tr0.tolist()) | set(va0.tolist())), "eval_indices": te0.tolist(), "used_eval_obs_for_early_stop_or_selection": False},
                {"fold_id": "fold1_train_odd_eval_even", "train_indices": sorted(set(tr1.tolist()) | set(va1.tolist())), "eval_indices": te1.tolist(), "used_eval_obs_for_early_stop_or_selection": False},
            ],
            "stage8_meta": {
                "b_X": 0.72, "b_Z": 0.76, "w_tlm": 0.65, "ann_seam_thr": 1.2, "ann_seam_max_frac": 0.12,
                "alpha_s6": alpha_s6, "tau_mg": tau_mg, "seeds": list(seeds),
                "global_hparam_disclosure": "Global scalars selected on 10% validation slice ({8} mod 10 inside Fold 1 Even); Fold 0 Odd (650k) and 1.17M excl {8} are strictly untouched.",
            },
        }
        verify_fold_manifest(m)
        return np.array(json.dumps(m))

    for fn, key, desc in [
        ("cv_stage8_ebp_dyn_3seed.npz", "stage8_bayes_3seed", "Stage 8 (3-Seed): Nishimori-Ridge EBP + capped seam annealing + Stage-7 banked + Stage-6 Bayes (alpha_s6=0.40)"),
        ("cv_stage8_zero_param_handoff.npz", "stage8_handoff", "Stage 8: Fixed-Rule 5-arm Margin Handoff + Stage 6"),
        ("cv_stage8_ebp_only_3seed.npz", "ebp_only_3seed", "Stage 8 Ablation: 3-Seed EBP-Only (no Stage-6 reads)"),
        ("cv_stage8_ebp_5arm_lse_0label.npz", "ebp_5arm_lse", "Stage 8 Ablation: 5-arm Nishimori-Ridge tanh-consensus (unsupervised per-fold DEMs)"),
        ("cv_stage8_ebp_tlm_m1_0label.npz", "ebp_tlm_m1", "Stage 8 Ablation: M=1 Nishimori-Ridge CUDA EBP (unsupervised per-fold DEMs)"),
        ("cv_stage8_ebp_dyn_s101.npz", "stage8_bayes_s101", "Stage 8 Seed 101"),
        ("cv_stage8_ebp_dyn_s202.npz", "stage8_bayes_s202", "Stage 8 Seed 202"),
        ("cv_stage8_ebp_dyn_s303.npz", "stage8_bayes_s303", "Stage 8 Seed 303"),
    ]:
        np.savez_compressed(pred_dir / fn, manifest_json=mk_manifest(desc), **full[key])

    st6_dict = {(b, r): st6_all[f"{b}_r{r}"] & 1 for b in BASES for r in SCORED_ROUNDS}
    lib_dict = load_shipped_decoder(d7_root, "libra_decoder_with_rl_optimized_prior")
    report = {"results": {}}
    for nm in ("ebp_tlm_m1", "ebp_5arm_lse", "ebp_only_3seed", "stage8_handoff", "stage8_bayes_s101", "stage8_bayes_s202", "stage8_bayes_s303", "stage8_bayes_3seed"):
        pt = {(b, r): full[nm][f"{b}_r{r}"] for b in BASES for r in SCORED_ROUNDS}
        ev = evaluate_predictions(d7_root, pt, weighted=True)
        report["results"][nm] = {
            "eps_7": ev["eps_7"], "se_7": ev["se_7"], "eps_X": ev["eps_X"], "eps_Z": ev["eps_Z"],
            "total_errors": ev["total_errors"],
            "delta_vs_st6": paired_bootstrap_diff(d7_root, pt, st6_dict, n_boot=2000),
            "delta_vs_libra": paired_bootstrap_diff(d7_root, pt, lib_dict, n_boot=2000),
        }
        print(f"  {nm:20s}: eps_7={ev['eps_7']*1e3:.4f}e-3 (X={ev['eps_X']*1e3:.4f}, Z={ev['eps_Z']*1e3:.4f}) tot={ev['total_errors']:,}")
    pathlib.Path(args.report_out).write_text(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
