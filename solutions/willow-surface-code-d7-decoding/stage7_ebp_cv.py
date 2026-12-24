#!/usr/bin/env python3
"""
Stage-7 Production CV Worker (Strict 2-Fold Even/Odd CV, strict leakage-firewall):
  - Fold 0: DEMs & Stage-4 |2> dynamics fit strictly on `Even-Train {0,2,4,6} mod 10` (20k shots/run).
            Decodes `Even-Val {8} mod 10` (5k shots/run, for Fold-0 EBP calibration) and
            `Odd-Test {1,3,5,7,9} mod 10` (25k shots/run, BLIND!).
  - Fold 1: DEMs & Stage-4 |2> dynamics fit strictly on `Odd-Train {1,3,5,7} mod 10` (20k shots/run).
            Decodes `Odd-Val {9} mod 10` (5k shots/run, for Fold-1 EBP calibration) and
            `Even-Test {0,2,4,6,8} mod 10` (25k shots/run, BLIND!).

3 Orthogonal Metal GPU EBP Arms (T=60, damp=0.5, Nishimori beta=0.80, 0 labels, 0 CU):
  1. `g_a80`: `Acq5 + StatSpitz` static full-hypergraph EBP
  2. `g_st4`: `Acq5 + StatSpitz` + exact Stage-4 non-concurrent `|2>`/`T1` `dw` (`w_dw=0.85, agg='mean'`)
              injected straight into Tanner-graph BP + exact logical-seam features `(seam_len, seam_w_sum,
              seam_n_neg, n_neg_tot)` extracted from `e0 ^ e1`!
  3. `g_rl`:  unmodified shipped `RL_OPT_DEM` EBP (cross-prior diversity!)

STRICT LEAKAGE FIREWALL:
  - NEVER opens `sweep_bits.b8`, `obs_flips_actual.b8`, or `obs_flips_predicted.b8`!
  - `measurements.b8` accessed ONLY via `load_ancilla_measurements_firewall` (`[:, :(48*r+7)//8]`,
    ZERO access to the final 49 destructive data-qubit readout bits!).
  - Mandatory runtime `DW-PARITY` (< 1e-5 vs scalar `fast_edge_dw_nc`) and `M4-PARITY` (< 1e-5 vs
    `pm.decode(return_weight=True)`) assertions + matched `ShufSep` Negative Separator on r10 & r90!
  - M5 Max hygiene: `mx.set_cache_limit(2 GiB)`, `mx.clear_cache(); gc.collect()`, streamed `src_llr_dyn`
    in <=512-shot slices, persistent worker pool, per-(fold, basis, r) `.npz` checkpointing.
"""
from __future__ import annotations

import argparse
import gc
import json
import os
import pathlib
import sys
import time
from concurrent.futures import ProcessPoolExecutor

for _k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_k] = "1"

import mlx.core as mx
import numpy as np
import pymatching
import stim

mx.set_cache_limit(2 * 1024**3)

WS_DIR = pathlib.Path(__file__).resolve().parent
D7_ROOT = WS_DIR / "data/d7_at_q6_7"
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
)
from phase5_ebp_diting.airlock_5e_ebp_acq5_dyn_leakage import (
    aggregate_dw_to_src_llr,
    compute_dw_tgt_batch,
    precompute_edge_dyn_index,
    verify_dw_parity_once,
)
from phase5_ebp_diting.airlock_5f_hmm_em_ebp import run_metal_ebp_dyn_chunked
from phase5_ebp_diting.airlock_5g_fast_val_and_bench import _fast_mwpm_gap_self
from phase5_ebp_diting.colab_p1_ebp_seam_h2 import parse_dem_obs_graph, rdir
from phase5_ebp_diting.local_m5max_metal_ebp_h2 import run_metal_ebp


def _mwpm_gap_and_seam_chunk(args):
    """Exact M4 gap + true unflipped logical-seam geometry (`e0 ^ e1`) + frustration counts."""
    syn_obs, W_obs, H_oo, H_oa, F_oa, uv_oa, obs_is_L, V_obs = args
    n = syn_obs.shape[0]
    gaps = np.zeros(n, dtype=np.float32)
    seam_len = np.zeros(n, dtype=np.uint16)
    seam_w = np.zeros(n, dtype=np.float32)
    seam_nneg = np.zeros(n, dtype=np.uint16)
    n_neg_tot = np.zeros(n, dtype=np.uint16)
    sa = np.empty(V_obs + 1, dtype=np.uint8)
    for i in range(n):
        w = W_obs[i].astype(np.float64)
        sy = syn_obs[i]
        neg = w < 0.0
        n_neg_tot[i] = min(65535, int(np.sum(neg)))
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
        e0 = pm_oa.decode_to_edges_array(sa)
        sa[V_obs] = 1 ^ bo
        e1 = pm_oa.decode_to_edges_array(sa)

        s0 = set()
        c0 = 0.0
        for a, b in e0:
            ia, ib = int(a), int(b)
            eid = uv_oa[(ia, -1) if ib < 0 else ((ib, -1) if ia < 0 else ((ia, ib) if ia < ib else (ib, ia)))]
            c0 += w_abs[eid]
            s0.add(eid)
        s1 = set()
        c1 = 0.0
        for a, b in e1:
            ia, ib = int(a), int(b)
            eid = uv_oa[(ia, -1) if ib < 0 else ((ib, -1) if ia < 0 else ((ia, ib) if ia < ib else (ib, ia)))]
            c1 += w_abs[eid]
            s1.add(eid)

        gaps[i] = float(c0 - c1)
        sym = s0 ^ s1
        seam_len[i] = min(65535, len(sym))
        sw_acc = 0.0
        sn_acc = 0
        for eid in sym:
            sw_acc += w_abs[eid]
            if w[eid] < 0.0:
                sn_acc += 1
        seam_w[i] = float(sw_acc)
        seam_nneg[i] = min(65535, sn_acc)
    return gaps, seam_len, seam_w, seam_nneg, n_neg_tot


def eval_gap_pool(ex: ProcessPoolExecutor, workers: int, syn_obs, W_obs, g):
    n = syn_obs.shape[0]
    ch = max(125, (n + workers * 3 - 1) // (workers * 3))
    tasks = [(syn_obs[s0 : s0 + ch], W_obs[s0 : s0 + ch], g["H_oo"], g["H_oa"], g["F_oa"], g["obs_is_L"], g["V_obs"]) for s0 in range(0, n, ch)]
    res = list(ex.map(_fast_mwpm_gap_self, tasks))
    return np.concatenate([x[1] for x in res])


def eval_gap_seam_pool(ex: ProcessPoolExecutor, workers: int, syn_obs, W_obs, g):
    n = syn_obs.shape[0]
    ch = max(125, (n + workers * 3 - 1) // (workers * 3))
    tasks = [(syn_obs[s0 : s0 + ch], W_obs[s0 : s0 + ch], g["H_oo"], g["H_oa"], g["F_oa"], g["uv_oa"], g["obs_is_L"], g["V_obs"]) for s0 in range(0, n, ch)]
    res = list(ex.map(_mwpm_gap_and_seam_chunk, tasks))
    return (
        np.concatenate([x[0] for x in res]),
        np.concatenate([x[1] for x in res]),
        np.concatenate([x[2] for x in res]),
        np.concatenate([x[3] for x in res]),
        np.concatenate([x[4] for x in res]),
    )


def run_metal_ebp_streamed(dets_u8, g, n_iters=60, damp=0.5, prior_scale=0.80, vram_budget_gb=3.0, max_chunk=2048):
    n = dets_u8.shape[0]
    out = np.empty((n, len(g["obs_eids"])), dtype=np.float16)
    for s0 in range(0, n, max_chunk):
        s1 = min(n, s0 + max_chunk)
        W_c, _ = run_metal_ebp(dets_u8[s0:s1], g, n_iters=n_iters, damp=damp, prior_scale=prior_scale, vram_budget_gb=vram_budget_gb, save_t20=False)
        out[s0:s1] = W_c
        del W_c
        mx.clear_cache()
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fold", type=int, required=True, choices=[0, 1])
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--vram-gb", type=float, default=3.5)
    ap.add_argument("--w-dw", type=float, default=0.85)
    ap.add_argument("--n-iters", type=int, default=60)
    ap.add_argument("--beta", type=float, default=0.80)
    ap.add_argument("--out-dir", default=str(WS_DIR / "phase5_ebp_diting/stage7_cv_cache"))
    ap.add_argument("--rounds", default="")
    ap.add_argument("--bases", default="X,Z")
    args = ap.parse_args()

    out_dir = pathlib.Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    rounds = tuple(int(x) for x in args.rounds.split(",")) if args.rounds else SCORED_ROUNDS
    bases = tuple(x.strip() for x in args.bases.split(","))

    tr_idx, va_idx, te_idx = get_fold_split_indices(args.fold)
    eval_idx = np.concatenate([va_idx, te_idx])  # 5k Val + 25k Test = 30k shots/run (ZERO labels ever opened!)
    n_va = len(va_idx)
    n_ev = len(eval_idx)
    assert len(set(tr_idx.tolist()) & set(eval_idx.tolist())) == 0

    t_start = time.perf_counter()
    parity_dw_done = False
    parity_m4_done = False

    print(
        f"=== STAGE-7 CV FOLD {args.fold} (strict leakage-firewall, 0 labels read!) | "
        f"workers={args.workers} vram={args.vram_gb}GB T={args.n_iters} beta={args.beta} w_dw={args.w_dw} cache_cap=2GB ===",
        flush=True,
    )

    with ProcessPoolExecutor(max_workers=args.workers) as ex:
        for b in bases:
            for r in rounds:
                rn = rdir(r)
                ckpt_p = out_dir / f"f{args.fold}_{b}_r{r}.npz"
                if ckpt_p.exists():
                    print(f"  [SKIP-CKPT f{args.fold}] {b}/{rn}", flush=True)
                    continue

                t0 = time.perf_counter()
                rp = D7_ROOT / b / rn
                V = 48 * r
                circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
                grid_idx, det_ts, _ = exact_detector_grid_map(circ, r)
                data_to_ancs, pair_to_data, bdry_to_data = extract_cz_data_ancilla_graph(circ)
                dem_rl = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")

                # STRICT LEAKAGE: ONLY detection_events.b8 and ancilla-only slice of measurements.b8!
                dets_mm = np.memmap(rp / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, 6 * r))
                dets_tr = np.unpackbits(dets_mm[tr_idx].copy(), axis=1, bitorder="little")[:, :V]
                dets_ev = np.unpackbits(dets_mm[eval_idx].copy(), axis=1, bitorder="little")[:, :V]
                del dets_mm
                anc_tr = load_ancilla_measurements_firewall(rp, r, tr_idx)
                anc_ev = load_ancilla_measurements_firewall(rp, r, eval_idx)

                # Unsupervised shot metadata (0 labels, 0 final-49 data bits!)
                sr_ev = dets_ev.mean(axis=1).astype(np.float32)
                m1_ev = anc_ev.mean(axis=(1, 2)).astype(np.float32)
                st3_ev = ((anc_ev[:, :-2] == 1) & (anc_ev[:, 1:-1] == 1) & (anc_ev[:, 2:] == 1)).mean(axis=(1, 2)).astype(np.float32) if r >= 3 else np.zeros(n_ev, dtype=np.float32)

                # Unsupervised DEM + Stage-4 |2> calibration strictly on tr_idx!
                dem_sp = fit_stationary_spitz_dem(dem_rl, dets_tr, det_ts, r, scale_34_power=0.6, ipf_iters=8, prior_frames=120.0)
                pm_sp, _, _, endpts_sp, _ = build_exact_hyper_tables(dem_sp, V)
                edge_meta = classify_edges_for_dynamics(endpts_sp, det_ts, pair_to_data, bdry_to_data)
                tl_m_dw, tl_p_dw, sl_l_dw = calibrate_fold_train_dynamics(pm_sp, dets_tr, anc_tr, grid_idx, data_to_ancs, edge_meta, r)
                del pm_sp, anc_tr

                # Arm 3: RL_OPT_DEM (0 fitting)
                g_rl = parse_dem_obs_graph(dem_rl)
                tg = time.perf_counter()
                W_rl = run_metal_ebp_streamed(dets_ev, g_rl, n_iters=args.n_iters, damp=0.5, prior_scale=args.beta, vram_budget_gb=args.vram_gb)
                dt_gpu = time.perf_counter() - tg

                if not parity_m4_done:
                    g_ref = eval_gap_pool(ex, args.workers, dets_ev[:40, g_rl["obs_dets"]], W_rl[:40], g_rl)
                    g_sm, _, _, _, _ = _mwpm_gap_and_seam_chunk((dets_ev[:40, g_rl["obs_dets"]], W_rl[:40], g_rl["H_oo"], g_rl["H_oa"], g_rl["F_oa"], g_rl["uv_oa"], g_rl["obs_is_L"], g_rl["V_obs"]))
                    md = float(np.max(np.abs(g_ref - g_sm)))
                    print(f"  [M4-SEAM-PARITY] max_abs_diff = {md:.3e}", flush=True)
                    assert md < 1e-5, f"M4 seam parity failed: {md}"
                    parity_m4_done = True

                tc = time.perf_counter()
                g_rl_out = eval_gap_pool(ex, args.workers, dets_ev[:, g_rl["obs_dets"]], W_rl, g_rl)
                dt_cpu = time.perf_counter() - tc
                del W_rl, g_rl
                mx.clear_cache()
                gc.collect()

                # Arms 1 & 2: Acq5 + StatSpitz static (`g_a80`) & dynamic `|2>`/`T1` (`g_st4` + seam features!)
                g_a80_out = np.zeros(n_ev, dtype=np.float32)
                g_st4_out = np.zeros(n_ev, dtype=np.float32)
                seam_len_out = np.zeros(n_ev, dtype=np.uint16)
                seam_w_out = np.zeros(n_ev, dtype=np.float32)
                seam_nneg_out = np.zeros(n_ev, dtype=np.uint16)
                nneg_tot_out = np.zeros(n_ev, dtype=np.uint16)
                # Matched Negative Separator strictly on r in (10, 90) first 1,000 test shots (0 label reads here!)
                g_sep_sub = np.zeros(0, dtype=np.float32)
                sep_ev_pos = np.zeros(0, dtype=np.int32)

                for acq in range(5):
                    lo, hi = acq * 10000, (acq + 1) * 10000
                    m_tr = (tr_idx >= lo) & (tr_idx < hi)
                    m_ev = np.flatnonzero((eval_idx >= lo) & (eval_idx < hi))
                    if len(m_ev) == 0:
                        continue
                    da = fit_stationary_spitz_dem(dem_sp, dets_tr[m_tr], det_ts, r, scale_34_power=0.50, ipf_iters=6, prior_frames=1800.0)
                    ga = parse_dem_obs_graph(da)
                    d_sub = dets_ev[m_ev]
                    a_sub = anc_ev[m_ev]
                    so_a = d_sub[:, ga["obs_dets"]]
                    spec = precompute_edge_dyn_index(ga, edge_meta, data_to_ancs, r)
                    if not parity_dw_done:
                        verify_dw_parity_once(d_sub, a_sub, ga, spec, edge_meta, grid_idx, data_to_ancs, tl_m_dw, tl_p_dw, sl_l_dw, r)
                        parity_dw_done = True

                    tg = time.perf_counter()
                    Wa = run_metal_ebp_streamed(d_sub, ga, n_iters=args.n_iters, damp=0.5, prior_scale=args.beta, vram_budget_gb=args.vram_gb)

                    def fn_st4(s0, s1):
                        dwt = compute_dw_tgt_batch(d_sub[s0:s1], a_sub[s0:s1], ga, spec, grid_idx, tl_m_dw, tl_p_dw, sl_l_dw, r)
                        return aggregate_dw_to_src_llr(dwt, ga, w_dw=args.w_dw, agg="mean")[0]

                    Wst = run_metal_ebp_dyn_chunked(d_sub, fn_st4, ga, n_iters=args.n_iters, damp=0.5, prior_scale=args.beta, vram_budget_gb=args.vram_gb, max_batch=512)
                    dt_gpu += time.perf_counter() - tg

                    tc = time.perf_counter()
                    g_a80_out[m_ev] = eval_gap_pool(ex, args.workers, so_a, Wa, ga)
                    gs, sln, sws, snn, nnt = eval_gap_seam_pool(ex, args.workers, so_a, Wst, ga)
                    g_st4_out[m_ev] = gs
                    seam_len_out[m_ev] = sln
                    seam_w_out[m_ev] = sws
                    seam_nneg_out[m_ev] = snn
                    nneg_tot_out[m_ev] = nnt
                    dt_cpu += time.perf_counter() - tc

                    if r in (10, 90) and acq == 0:
                        # Strictly sample te_idx shots (m_ev >= n_va), NEVER va_idx!
                        te_local = np.flatnonzero(m_ev >= n_va)[:1000]
                        k_s = len(te_local)
                        if k_s >= 4:
                            a_sep = np.roll(a_sub[te_local], shift=k_s // 2 + 1, axis=0)
                            d_sep_roll = np.roll(d_sub[te_local], shift=k_s // 2 + 1, axis=0)
                            def fn_sep(s0, s1):
                                dwt = compute_dw_tgt_batch(d_sep_roll[s0:s1], a_sep[s0:s1], ga, spec, grid_idx, tl_m_dw, tl_p_dw, sl_l_dw, r)
                                return aggregate_dw_to_src_llr(dwt, ga, w_dw=args.w_dw, agg="mean")[0]
                            Wsep = run_metal_ebp_dyn_chunked(d_sub[te_local], fn_sep, ga, n_iters=args.n_iters, damp=0.5, prior_scale=args.beta, vram_budget_gb=args.vram_gb, max_batch=512)
                            g_sep_sub = eval_gap_pool(ex, args.workers, so_a[te_local], Wsep, ga).astype(np.float16)
                            sep_ev_pos = m_ev[te_local].astype(np.int32)
                            del Wsep, a_sep, d_sep_roll

                    del Wa, Wst, ga, da, d_sub, a_sub, so_a
                    mx.clear_cache()
                    gc.collect()

                # Save compact checkpoint (split cleanly into va [0:5k] and te [5k:30k]!)
                meta = {
                    "fold": args.fold, "basis": b, "r": r,
                    "wall_s": round(time.perf_counter() - t0, 1),
                    "gpu_s": round(dt_gpu, 1), "cpu_s": round(dt_cpu, 1),
                    "mean_seam_len_te": round(float(seam_len_out[n_va:].mean()), 2),
                    "mean_nneg_te": round(float(nneg_tot_out[n_va:].mean()), 2),
                }
                np.savez_compressed(
                    ckpt_p,
                    va_idx=va_idx, te_idx=te_idx,
                    g_a80_va=g_a80_out[:n_va].astype(np.float16), g_a80_te=g_a80_out[n_va:].astype(np.float16),
                    g_st4_va=g_st4_out[:n_va].astype(np.float16), g_st4_te=g_st4_out[n_va:].astype(np.float16),
                    g_rl_va=g_rl_out[:n_va].astype(np.float16), g_rl_te=g_rl_out[n_va:].astype(np.float16),
                    seam_len_va=seam_len_out[:n_va], seam_len_te=seam_len_out[n_va:],
                    seam_w_va=seam_w_out[:n_va].astype(np.float16), seam_w_te=seam_w_out[n_va:].astype(np.float16),
                    seam_nneg_va=seam_nneg_out[:n_va], seam_nneg_te=seam_nneg_out[n_va:],
                    nneg_tot_va=nneg_tot_out[:n_va], nneg_tot_te=nneg_tot_out[n_va:],
                    sr_va=sr_ev[:n_va].astype(np.float16), sr_te=sr_ev[n_va:].astype(np.float16),
                    m1_va=m1_ev[:n_va].astype(np.float16), m1_te=m1_ev[n_va:].astype(np.float16),
                    st3_va=st3_ev[:n_va].astype(np.float16), st3_te=st3_ev[n_va:].astype(np.float16),
                    g_sep_sub=g_sep_sub, sep_ev_pos=sep_ev_pos,
                    meta_json=np.array(json.dumps(meta)),
                )
                print(
                    f"  [f{args.fold} {b}/{rn:4s}] tot={meta['wall_s']:5.1f}s (gpu={meta['gpu_s']:5.1f}s cpu={meta['cpu_s']:5.1f}s) | "
                    f"mean_seam={meta['mean_seam_len_te']:.1f} mean_nneg={meta['mean_nneg_te']:.1f}",
                    flush=True,
                )
                del dets_tr, dets_ev, anc_ev
                mx.clear_cache()
                gc.collect()

    print(f"[DONE f{args.fold}] total_wall={time.perf_counter()-t_start:.1f}s | saved checkpoints in {out_dir}", flush=True)


if __name__ == "__main__":
    main()
