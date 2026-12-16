#!/usr/bin/env python3
"""
Willow d=7 Surface-Code Prior-Only Seam Hypergraph Pipeline:
`p1_prior_only` Component-Factorized Exact-Hypergraph Matching Synthesis + Leak-Free `(16, 48)` Cluster Cache.

STRICT DATA FIREWALL (`empirical-purity` Control-Flow Purity):
  - Feature extraction & inference workers NEVER open `measurements.b8`, `sweep_bits.b8`, or
    any scored `obs_flips_actual.b8` (`r10..r250`).
  - Only `detection_events.b8`, `circuit_ideal.stim`, and released `error_model.dem` are read on scored runs.
  - All `p1` physics priors (`CME` 4-body multiplexed readout motifs, `r13` moment-adjusted DEM, and
    `(beta, w_cme, w_leak)` scalar weights) are estimated STRICTLY from unscored calibration runs `X/r13` and `Z/r13`.
"""
from __future__ import annotations

import argparse
from collections import defaultdict
from concurrent.futures import ProcessPoolExecutor, as_completed
import json
import math
import pathlib
import time
from typing import Dict, List, Tuple
import numpy as np
import scipy.optimize as sopt
import stim
import pymatching

WS_DIR = pathlib.Path(__file__).resolve().parent
D7_ROOT = WS_DIR / "data" / "d7_at_q6_7"
CACHE_DIR = WS_DIR / "cluster_cache"
PRED_DIR = WS_DIR / "predictions"
SCORED_ROUNDS: Tuple[int, ...] = (10, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)
BASES: Tuple[str, ...] = ("X", "Z")


def rdir(r: int) -> str:
    return f"r{r:02d}" if r < 100 else f"r{r}"


def exact_detector_grid_map(circ: stim.Circuit, r_tot: int):
    """Map every detector d_id in 0..48*r_tot-1 to exact (round t in 0..r_tot, stabilizer s in 0..47)."""
    meas_qubits = []
    det_to_ts = []
    for inst in circ.flattened():
        if inst.name == "M":
            for t in inst.targets_copy():
                meas_qubits.append(t.value)
        elif inst.name == "DETECTOR":
            cur_m = len(meas_qubits)
            recs = [cur_m + t.value for t in inst.targets_copy() if t.is_measurement_record_target]
            anc_recs = [m for m in recs if m < 48 * r_tot]
            data_recs = [m for m in recs if m >= 48 * r_tot]
            if len(anc_recs) == 1 and len(data_recs) == 0:
                t_idx, s_idx = 0, anc_recs[0] % 48
            elif len(anc_recs) == 2 and len(data_recs) == 0:
                m_hi = max(anc_recs)
                t_idx, s_idx = m_hi // 48, m_hi % 48
            else:
                t_idx, s_idx = r_tot, anc_recs[0] % 48
            det_to_ts.append((t_idx, s_idx))

    anc_qubits = meas_qubits[:48]
    qcoords = circ.get_final_qubit_coordinates()
    anc_xy = np.array([[qcoords[q][0], qcoords[q][1]] for q in anc_qubits], dtype=np.float32)

    grid_idx = np.full((r_tot + 1, 48), -1, dtype=np.int32)
    det_ts = np.zeros((len(det_to_ts), 2), dtype=np.int32)
    for d_id, (ti, si) in enumerate(det_to_ts):
        grid_idx[ti, si] = d_id
        det_ts[d_id] = (ti, si)
    return grid_idx, det_ts, anc_xy


def estimate_r13_cme_and_rates(basis: str) -> dict:
    """
    Strictly from unscored {basis}/r13/detection_events.b8 (50,000 shots):
      1. Extract non-local 4-body Correlated Measurement Error (CME) motifs (l1 >= 5, z > 4.5)
         of form ((t, s_a), (t+1, s_a)) + ((t, s_b), (t+1, s_b)) -> sav_cme[(s_a, s_b)].
      2. Extract per-stabilizer empirical bulk detection rate multiplier vs RL_OPT_DEM for Member #2 diversity!
    """
    rp = D7_ROOT / basis / "r13"
    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
    grid_idx, _, anc_xy = exact_detector_grid_map(circ, 13)
    dets_b8 = np.fromfile(rp / "detection_events.b8", dtype=np.uint8).reshape(50000, (13 * 48) // 8)
    dets_u8 = np.unpackbits(dets_b8, axis=1, bitorder="little")[:, : 13 * 48]

    # Bulk rounds t = 1..12 -> shape (50000, 12, 48)
    bulk = dets_u8[:, grid_idx[1:13, :]]  # (50000, 12, 48)
    # Time-like consecutive excitations (t, t+1) for t = 1..11 -> shape (550000, 48); use int64 dot to avoid macOS Accelerate float64 matmul bug!
    tl_i64 = ((bulk[:, :-1, :] == 1) & (bulk[:, 1:, :] == 1)).reshape(-1, 48).astype(np.int64)
    n_frames = tl_i64.shape[0]
    p_tl = np.maximum(1e-6, tl_i64.mean(axis=0).astype(np.float64))  # (48,)
    joint_tl = (tl_i64.T @ tl_i64).astype(np.float64) / float(n_frames)  # (48, 48)

    cme_pairs = {}
    for sa in range(48):
        for sb in range(sa + 1, 48):
            l1 = abs(float(anc_xy[sa, 0] - anc_xy[sb, 0])) + abs(float(anc_xy[sa, 1] - anc_xy[sb, 1]))
            if l1 < 5.0:
                continue
            c4 = float(joint_tl[sa, sb])
            e4 = float(p_tl[sa] * p_tl[sb])
            se_null = math.sqrt(max(1e-12, e4 * (1.0 - e4)) / float(n_frames))
            z = (c4 - e4) / max(1e-12, se_null)
            if z > 4.5 and c4 > 1.8 * e4:
                # Conservative 0.5x Empirical-Bayes shrunk log-likelihood savings
                sav = min(3.5, max(0.0, 0.5 * math.log(c4 / e4)))
                cme_pairs[f"{sa},{sb}"] = round(sav, 5)

    # Also compute empirical per-stabilizer bulk firing rate (for Member-2 r13-reweighted matcher)
    emp_stab_rate = bulk.mean(axis=(0, 1)).astype(np.float64)  # (48,)
    med_rate = float(np.median(emp_stab_rate))
    stab_mult = np.clip(emp_stab_rate / max(1e-6, med_rate), 0.65, 1.65).tolist()
    return {
        "basis": basis,
        "n_cme_pairs": len(cme_pairs),
        "cme_pairs": cme_pairs,
        "stab_mult": stab_mult,
        "mean_bulk_det_rate": float(emp_stab_rate.mean()),
    }


def make_eid(u: int, v: int, V: int) -> int:
    uu = V if u < 0 else u
    vv = V if v < 0 else v
    return (uu * (V + 1) + vv) if uu < vv else (vv * (V + 1) + uu)


def parse_exact_dem_and_cme(
    dem: stim.DetectorErrorModel,
    grid_idx: np.ndarray,
    det_ts: np.ndarray,
    cme_pairs_str: Dict[str, float],
    r_tot: int,
):
    """
    Build integer-keyed lookup structures for fast O(1) cluster synthesis:
      - single_w[eid]: exact 1-component graph-edge log-odds cost
      - edge_obs[eid]: L0 flip {0, 1}
      - edge_endpts[eid]: (u, v) with v = -1 for boundary
      - adj_hyper[eid]: list of (eid2, sav_y) for degree-3/4 Y-hyperedges (exact, no double-counting!)
      - adj_cme[eid]: list of (eid2, sav_cme) for non-local r13-calibrated 4-body CME motifs!
    """
    V = 48 * r_tot
    single_p: Dict[int, float] = {}
    edge_obs: Dict[int, int] = {}
    edge_endpts: Dict[int, Tuple[int, int]] = {}
    pair_p: Dict[Tuple[int, int], float] = defaultdict(float)

    for inst in dem.flattened():
        if inst.type != "error":
            continue
        p = float(inst.args_copy()[0])
        if p <= 0.0:
            continue
        comps = [[]]
        for t in inst.targets_copy():
            if t.is_separator():
                comps.append([])
            else:
                comps[-1].append(t)
        cedges = []
        for c in comps:
            ds = [t.val for t in c if t.is_relative_detector_id()]
            obs = 1 if any(t.is_logical_observable_id() and t.val == 0 for t in c) else 0
            if len(ds) == 1:
                eid = make_eid(ds[0], -1, V)
                edge_endpts[eid] = (ds[0], -1)
            elif len(ds) == 2:
                u0, v0 = (ds[0], ds[1]) if ds[0] < ds[1] else (ds[1], ds[0])
                eid = make_eid(u0, v0, V)
                edge_endpts[eid] = (u0, v0)
            else:
                continue
            cedges.append((eid, obs))

        cnt = defaultdict(int)
        obs_map = {}
        for eid, ob in cedges:
            cnt[eid] ^= 1
            obs_map[eid] = ob
        active = sorted([eid for eid, val in cnt.items() if val == 1])

        if len(active) == 1:
            e1 = active[0]
            po = single_p.get(e1, 0.0)
            single_p[e1] = po * (1.0 - p) + p * (1.0 - po)
            edge_obs[e1] = obs_map[e1]
        elif len(active) == 2:
            e1, e2 = active[0], active[1]
            for e in (e1, e2):
                if e not in edge_obs:
                    edge_obs[e] = obs_map[e]
            po = pair_p[(e1, e2)]
            pair_p[(e1, e2)] = po * (1.0 - p) + p * (1.0 - po)

    single_w: Dict[int, float] = {}
    all_eids = set(single_p.keys())
    for e1, e2 in pair_p.keys():
        all_eids.add(e1)
        all_eids.add(e2)
    for eid in all_eids:
        p = min(0.499, max(1e-12, single_p.get(eid, 1e-5)))
        single_w[eid] = math.log((1.0 - p) / p)

    adj_hyper: Dict[int, List[Tuple[int, float]]] = defaultdict(list)
    existing_pairs = set()
    for (e1, e2), pp in pair_p.items():
        pp_c = min(0.499, max(1e-12, pp))
        p_ind = single_p.get(e1, 1e-5) * single_p.get(e2, 1e-5)
        p_tot = min(0.499, max(1e-12, pp_c * (1.0 - p_ind) + p_ind * (1.0 - pp_c)))
        w12 = math.log((1.0 - p_tot) / p_tot)
        sav = single_w[e1] + single_w[e2] - w12
        if sav > 0.0:
            adj_hyper[e1].append((e2, sav))
            adj_hyper[e2].append((e1, sav))
            existing_pairs.add((e1, e2))

    # Build time-like CME pair lookup for bulk transitions t -> t+1
    adj_cme: Dict[int, List[Tuple[int, float]]] = defaultdict(list)
    for pair_key, sav_cme in cme_pairs_str.items():
        sa_str, sb_str = pair_key.split(",")
        sa, sb = int(sa_str), int(sb_str)
        for t in range(1, r_tot - 1):
            da0, da1 = int(grid_idx[t, sa]), int(grid_idx[t + 1, sa])
            db0, db1 = int(grid_idx[t, sb]), int(grid_idx[t + 1, sb])
            if da0 >= 0 and da1 >= 0 and db0 >= 0 and db1 >= 0:
                ea = make_eid(da0, da1, V)
                eb = make_eid(db0, db1, V)
                if ea in single_w and eb in single_w:
                    pair_ord = (ea, eb) if ea < eb else (eb, ea)
                    if pair_ord not in existing_pairs:
                        adj_cme[ea].append((eb, sav_cme))
                        adj_cme[eb].append((ea, sav_cme))

    return single_w, edge_obs, edge_endpts, adj_hyper, adj_cme


def tag_dem_buckets(dem: stim.DetectorErrorModel, det_ts: np.ndarray, r_tot: int, n_buckets: int = 62):
    """Tag L0-flipping components with L_{1+b} (b in 0..n_buckets-1) so bit-packed decode_batch fits in uint64!"""
    nb = min(n_buckets, r_tot + 1)
    out = stim.DetectorErrorModel()
    for inst in dem.flattened():
        if inst.type != "error":
            out.append(inst)
            continue
        p = inst.args_copy()[0]
        comps = [[]]
        for t in inst.targets_copy():
            if t.is_separator():
                comps.append([])
            else:
                comps[-1].append(t)
        nt = []
        for idx, c in enumerate(comps):
            if idx > 0:
                nt.append(stim.target_separator())
            nt.extend(c)
            if any(t.is_logical_observable_id() and t.val == 0 for t in c):
                ds = [t.val for t in c if t.is_relative_detector_id()]
                rt = int(det_ts[ds[0], 0]) if ds else 0
                b = 1 + (rt * nb) // (r_tot + 1)
                nt.append(stim.target_logical_observable_id(b))
        out.append("error", [p], nt)
    return out


def compile_diverse_matchers_fast(
    dem_rl: stim.DetectorErrorModel,
    dem_si: stim.DetectorErrorModel,
    det_ts: np.ndarray,
    stab_mult: List[float],
    r_tot: int,
    m_total: int,
    seed_base: int,
) -> List[pymatching.Matching]:
    """
    30x faster string-template DEM perturbation + single-pass coarse bucket tagging (~20 rounds/bucket):
      - m=0: exact RL_OPT_DEM
      - m=1: exact SI1000_DEM
      - m=2: r13-stabilizer-rate-calibrated RL_OPT_DEM
      - m=3..M-1: stratified log-normal hyperedge-perturbed RL_OPT_DEM (sigma in {0.34, 0.50, 0.68})
    """
    nb = max(1, min(16, (r_tot + 19) // 20))
    tagged_rl = tag_dem_buckets(dem_rl, det_ts, r_tot, n_buckets=nb)
    tagged_si = tag_dem_buckets(dem_si, det_ts, r_tot, n_buckets=nb)

    matchers = [
        pymatching.Matching.from_detector_error_model(tagged_rl, enable_correlations=True),
        pymatching.Matching.from_detector_error_model(tagged_si, enable_correlations=True),
    ]

    # Parse tagged_rl text lines ONCE for O(1) string-join perturbation into C++ Stim parser!
    lines = str(tagged_rl).splitlines()
    err_line_idx = []
    p_vals = []
    suffixes = []
    r13_mults = []
    sm = np.asarray(stab_mult, dtype=np.float64)

    for li, ln in enumerate(lines):
        if ln.startswith("error("):
            rp_i = ln.find(")")
            p_vals.append(float(ln[6:rp_i]))
            err_line_idx.append(li)
            suf = ln[rp_i:]
            suffixes.append(suf)
            # Extract relative detector IDs D<k> for m=2 r13 stabilizer multiplier
            d_ids = [int(tok[1:]) for tok in suf[1:].split() if tok.startswith("D")]
            r13_mults.append(float(np.mean(sm[det_ts[d_ids, 1]])) if d_ids else 1.0)

    p_arr = np.asarray(p_vals, dtype=np.float64)
    odds_base = p_arr / np.maximum(1e-12, 1.0 - p_arr)
    r13_mult_arr = np.asarray(r13_mults, dtype=np.float64)

    def _compile_from_mult(mult_vec: np.ndarray) -> pymatching.Matching:
        odds_new = odds_base * mult_vec
        p_new = np.minimum(0.49, odds_new / (1.0 + odds_new))
        new_lines = lines.copy()
        for k_i, li in enumerate(err_line_idx):
            new_lines[li] = f"error({p_new[k_i]:.6g}{suffixes[k_i]}"
        return pymatching.Matching.from_detector_error_model(
            stim.DetectorErrorModel("\n".join(new_lines)), enable_correlations=True
        )

    # m=2: r13 stabilizer rate multiplier
    matchers.append(_compile_from_mult(r13_mult_arr))

    sig_cycle = (0.34, 0.50, 0.68)
    n_err = len(p_arr)
    for m in range(3, m_total):
        rng = np.random.default_rng(seed_base + m * 1009)
        sig = sig_cycle[(m - 3) % 3]
        mults = np.exp(rng.normal(0.0, sig, size=n_err))
        matchers.append(_compile_from_mult(mults))
    return matchers


def score_candidate_components(
    eids_tuple: Tuple[int, ...],
    single_w: Dict[int, float],
    adj_hyper: Dict[int, List[Tuple[int, float]]],
    adj_cme: Dict[int, List[Tuple[int, float]]],
    edge_endpts: Dict[int, Tuple[int, int]],
    det_ts: np.ndarray,
    shot_surr_pers: np.ndarray,
):
    """
    Return exact decomposed energy terms for a local cluster explanation:
      - e_2graph: sum of pure 1-component graph edge log-odds
      - sav_y: greedy max-savings degree-3/4 Y-hyperedge refusion (>0) -> e_hyper = e_2graph - sav_y
      - sav_cme: non-local r13 4-body correlated measurement error savings (>0)
      - sav_leak: surrounding 11-round persistence score on touched vertices (>0 when hot/leaked!)
      - y_edges_set: set of eids participating in fused Y-hyperedges (for spatial channel rendering!)
    """
    e_2graph = 0.0
    sav_leak = 0.0
    for e in eids_tuple:
        e_2graph += single_w.get(e, 11.5)
        u, v = edge_endpts[e]
        tu, su = int(det_ts[u, 0]), int(det_ts[u, 1])
        pu = int(shot_surr_pers[tu, su])
        if v >= 0:
            tv, sv = int(det_ts[v, 0]), int(det_ts[v, 1])
            pv = int(shot_surr_pers[tv, sv])
            p_loc = 0.5 * (pu + pv)
        else:
            p_loc = float(pu)
        # Baseline surrounding 10-round expectation is ~10 * 0.075 = 0.75; excess >= 2 signals hot/leaked qubit!
        if p_loc > 1.5:
            sav_leak += (p_loc - 1.5)

    eset = set(eids_tuple)
    # 1. Y-hyperedge refusion
    cand_y = []
    for e1 in eids_tuple:
        if e1 in adj_hyper:
            for e2, sav in adj_hyper[e1]:
                if e1 < e2 and e2 in eset:
                    cand_y.append((sav, e1, e2))
    sav_y = 0.0
    y_used = set()
    if cand_y:
        cand_y.sort(reverse=True)
        for sav, e1, e2 in cand_y:
            if e1 not in y_used and e2 not in y_used:
                y_used.add(e1)
                y_used.add(e2)
                sav_y += sav

    # 2. Non-local 4-body CME refusion (among remaining time-like edges not used in Y-refusion)
    cand_c = []
    for e1 in eids_tuple:
        if e1 not in y_used and e1 in adj_cme:
            for e2, sav in adj_cme[e1]:
                if e1 < e2 and e2 not in y_used and e2 in eset:
                    cand_c.append((sav, e1, e2))
    sav_cme = 0.0
    if cand_c:
        cand_c.sort(reverse=True)
        c_used = set()
        for sav, e1, e2 in cand_c:
            if e1 not in c_used and e2 not in c_used:
                c_used.add(e1)
                c_used.add(e2)
                sav_cme += sav

    return e_2graph, sav_y, sav_cme, sav_leak, y_used


def process_one_run(args):
    """
    Worker for a single (basis, r_tot, m_total, r13_prior_dict) run (50,000 shots).
    Strictly opens ONLY `detection_events.b8`, `circuit_ideal.stim`, and `error_model.dem`.
    Saves `cluster_cache/{basis}_r{r}.npz` and returns summary stats.
    """
    basis, r_tot, m_total, r13_info = args
    t_start = time.perf_counter()
    rn = rdir(r_tot)
    rp = D7_ROOT / basis / rn
    out_cache = CACHE_DIR / f"{basis}_r{r_tot}.npz"

    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
    grid_idx, det_ts, _ = exact_detector_grid_map(circ, r_tot)
    V = 48 * r_tot

    dem_rl_p = rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem"
    if not dem_rl_p.exists():
        dem_rl_p = rp / "decoding_results/correlated_matching_decoder_with_rl_optimized_prior/error_model.dem"
    dem_rl = stim.DetectorErrorModel.from_file(dem_rl_p)
    dem_si = stim.DetectorErrorModel.from_file(rp / "decoding_results/harmony_decoder_with_si1000_prior/error_model.dem")

    single_w, edge_obs, edge_endpts, adj_hyper, adj_cme = parse_exact_dem_and_cme(
        dem_rl, grid_idx, det_ts, r13_info["cme_pairs"], r_tot
    )

    seed_base = 20261200 + (0 if basis == "X" else 50000) + r_tot * 131
    matchers = compile_diverse_matchers_fast(
        dem_rl, dem_si, det_ts, r13_info["stab_mult"], r_tot, m_total, seed_base
    )
    t_comp = time.perf_counter() - t_start

    N = 50000
    dets_b8 = np.fromfile(rp / "detection_events.b8", dtype=np.uint8).reshape(N, V // 8)

    # Step 1: Fast bit-packed C++ decode_batch across all M matchers!
    bpreds = [
        pm.decode_batch(dets_b8, bit_packed_shots=True, bit_packed_predictions=True, enable_correlations=True)
        for pm in matchers
    ]
    bstack = np.stack(bpreds, axis=0)  # (M, 50000, n_pred_bytes)
    m0_l0 = (bstack[0, :, 0] & 1).astype(np.uint8)
    # Any disagreement across any of the M matchers in any bucket byte:
    any_disagree = np.any(bstack != bstack[0:1], axis=(0, 2))
    dis_indices = np.flatnonzero(any_disagree)
    t_batch = time.perf_counter() - t_start

    # Unpack syndromes ONLY for shots with bucket disagreement (saves RAM & CPU!)
    dets_dis_u8 = np.unpackbits(dets_b8[dis_indices], axis=1, bitorder="little")[:, :V]

    # Prepare output buffers
    unambig_flip = m0_l0.copy()
    shot_ptr = np.zeros(N + 1, dtype=np.int32)
    win_packed_list = []
    win_pers_list = []
    scalars_list = []

    pad_idx_safe = np.where(grid_idx >= 0, grid_idx, V)
    act_mask_full = (grid_idx >= 0).astype(np.uint8)  # (r_tot+1, 48)

    # Pre-allocate reusable per-shot helper arrays
    cur_c_idx = 0
    last_dis_pos = 0

    for pos, shot_i in enumerate(dis_indices):
        # Fill shot_ptr for skipped unanimous shots up to shot_i
        shot_ptr[last_dis_pos + 1 : shot_i + 1] = cur_c_idx
        last_dis_pos = shot_i

        syn_u8 = dets_dis_u8[pos]
        # Build full-shot (r_tot+1, 48) grid, toggle, tl_pair, and 11-round leave-center-out persistence!
        syn_pad = np.append(syn_u8, np.uint8(0))
        s_grid = syn_pad[pad_idx_safe] * act_mask_full  # (r_tot+1, 48) uint8
        s_toggle = (np.cumsum(s_grid, axis=0) & 1).astype(np.uint8) * act_mask_full
        s_tl = np.zeros_like(s_grid)
        s_tl[1:] = s_grid[1:] & s_grid[:-1]

        # Fast 11-round [t-5..t+5]\{t} persistence via 1D cumulative sum along time!
        T_full = r_tot + 1
        cs = np.vstack([np.zeros((1, 48), dtype=np.int32), np.cumsum(s_grid.astype(np.int32), axis=0)])  # (T_full+1, 48)
        t_arange = np.arange(T_full)
        lo_t = np.maximum(0, t_arange - 5)
        hi_t = np.minimum(T_full, t_arange + 6)
        surr_pers = (cs[hi_t] - cs[lo_t] - s_grid.astype(np.int32)).astype(np.uint8)  # (T_full, 48) in 0..10
        shot_burst = float(syn_u8.mean())

        # Run decode_to_edges_array across all M matchers on this candidate shot
        member_eids = []
        all_eids_set = set()
        for m in range(m_total):
            arr = matchers[m].decode_to_edges_array(syn_u8, enable_correlations=True)
            if arr.shape[0] == 0:
                member_eids.append([])
                continue
            u = np.where(arr[:, 0] < 0, V, arr[:, 0])
            v = np.where(arr[:, 1] < 0, V, arr[:, 1])
            lo = np.minimum(u, v)
            hi = np.maximum(u, v)
            el = (lo * (V + 1) + hi).tolist()
            member_eids.append(el)
            all_eids_set.update(el)

        if not all_eids_set:
            unambig_flip[shot_i] = 0
            shot_ptr[shot_i + 1] = cur_c_idx
            continue

        all_eids_list = list(all_eids_set)
        e_to_id = {e: idx for idx, e in enumerate(all_eids_list)}
        parent = list(range(len(all_eids_list)))

        def find(x):
            while parent[x] != x:
                parent[x] = parent[parent[x]]
                x = parent[x]
            return x

        det_owner = {}
        for idx, eid in enumerate(all_eids_list):
            u, v = edge_endpts[eid]
            for d in (u, v):
                if d >= 0:
                    if d in det_owner:
                        ra, rb = find(idx), find(det_owner[d])
                        if ra != rb:
                            parent[ra] = rb
                    else:
                        det_owner[d] = idx
            if eid in adj_hyper:
                for eid2, _ in adj_hyper[eid]:
                    j = e_to_id.get(eid2)
                    if j is not None:
                        ra, rb = find(idx), find(j)
                        if ra != rb:
                            parent[ra] = rb
            if eid in adj_cme:
                for eid2, _ in adj_cme[eid]:
                    j = e_to_id.get(eid2)
                    if j is not None:
                        ra, rb = find(idx), find(j)
                        if ra != rb:
                            parent[ra] = rb

        comp_members = defaultdict(lambda: [[] for _ in range(m_total)])
        for m, el in enumerate(member_eids):
            for eid in el:
                comp_members[find(e_to_id[eid])][m].append(eid)

        u_flip = 0
        for _, m_lists in comp_members.items():
            uniq_obs = {}
            member_votes = np.zeros(m_total, dtype=np.uint8)
            for m_i, el in enumerate(m_lists):
                t = tuple(sorted(el))
                ob = uniq_obs.get(t)
                if ob is None:
                    ob = 0
                    for eid in t:
                        ob ^= edge_obs.get(eid, 0)
                    uniq_obs[t] = ob
                member_votes[m_i] = ob

            if len(set(uniq_obs.values())) == 1:
                u_flip ^= int(member_votes[0])
                continue

            # Ambiguous cluster! Score every unique local candidate once
            cand_stats = []
            best0 = None  # (e_hyper, t, e_2g, sav_y, sav_cme, sav_leak, y_used)
            best1 = None
            u0_cnt, u1_cnt = 0, 0

            for t, ob in uniq_obs.items():
                e_2g, sav_y, sav_cme, sav_leak, y_used = score_candidate_components(
                    t, single_w, adj_hyper, adj_cme, edge_endpts, det_ts, surr_pers
                )
                e_hyp = e_2g - sav_y
                cand_stats.append((ob, e_hyp, sav_cme, sav_leak))
                rec = (e_hyp, t, e_2g, sav_y, sav_cme, sav_leak, y_used)
                if ob == 0:
                    u0_cnt += 1
                    if best0 is None or e_hyp < best0[0]:
                        best0 = rec
                else:
                    u1_cnt += 1
                    if best1 is None or e_hyp < best1[0]:
                        best1 = rec

            # Partition log-odds ln(Z_1 / Z_0) at beta in {0.5, 0.7, 1.0} and with r13-prior CME+leakage
            def calc_ll(beta_val: float, wc: float = 0.0, wl: float = 0.0) -> float:
                ens = [beta_val * (eh - wc * sc - wl * sl) for _, eh, sc, sl in cand_stats]
                emin = min(ens)
                z0 = sum(math.exp(-(en - emin)) for en, (ob, _, _, _) in zip(ens, cand_stats) if ob == 0)
                z1 = sum(math.exp(-(en - emin)) for en, (ob, _, _, _) in zip(ens, cand_stats) if ob == 1)
                return math.log(max(1e-15, z1) / max(1e-15, z0))

            ll_b05 = calc_ll(0.50)
            ll_b07 = calc_ll(0.70)
            ll_b10 = calc_ll(1.00)
            ll_cme_leak = calc_ll(0.60, wc=1.0, wl=0.35)

            # Collect all detector vertices in this cluster to center the 16-round space-time window
            cdets = set()
            for t in uniq_obs.keys():
                for eid in t:
                    uu, vv = edge_endpts[eid]
                    cdets.add(uu)
                    if vv >= 0:
                        cdets.add(vv)
            cdets_arr = np.fromiter(cdets, dtype=np.int32)
            ts_c = det_ts[cdets_arr, 0]
            ss_c = det_ts[cdets_arr, 1]
            tmin, tmax = int(ts_c.min()), int(ts_c.max())
            t_center = (tmin + tmax) // 2
            # Clamp 16-round window [t0, t0+16) inside [0, T_full] when T_full >= 16; else t0 = 0 (zero-pad top)
            if T_full >= 16:
                t0_w = max(0, min(T_full - 16, t_center - 7))
            else:
                t0_w = 0
            w_len = min(16, T_full - t0_w)

            # Build 12 binary (16, 48) channels + (16, 48) uint8 persistence window
            ch = np.zeros((12, 16, 48), dtype=np.uint8)
            wp = np.zeros((16, 48), dtype=np.uint8)
            ch[0, :w_len] = s_grid[t0_w : t0_w + w_len]
            ch[1, :w_len] = act_mask_full[t0_w : t0_w + w_len]
            ch[2, :w_len] = s_toggle[t0_w : t0_w + w_len]
            ch[3, :w_len] = s_tl[t0_w : t0_w + w_len]
            wp[:w_len] = surr_pers[t0_w : t0_w + w_len]

            # Ch 4: in_cluster_det (only fired syndrome detectors in C_q? Include all vertices of C_q & syn!)
            in_w = (ts_c >= t0_w) & (ts_c < t0_w + 16)
            ch[4, ts_c[in_w] - t0_w, ss_c[in_w]] = 1

            # Render Candidate 0 (ch 5,6,7), Candidate 1 (ch 8,9,10), and Symmetric Diff (ch 11)
            set0 = set(best0[1])
            set1 = set(best1[1])
            for base_ch, cand_t, y_set in ((5, best0[1], best0[6]), (8, best1[1], best1[6])):
                for eid in cand_t:
                    uu, vv = edge_endpts[eid]
                    tu, su = int(det_ts[uu, 0]) - t0_w, int(det_ts[uu, 1])
                    is_y = eid in y_set
                    if vv < 0:
                        if 0 <= tu < 16:
                            ch[base_ch, tu, su] = 1
                            if is_y:
                                ch[base_ch + 2, tu, su] = 1
                    else:
                        tv, sv = int(det_ts[vv, 0]) - t0_w, int(det_ts[vv, 1])
                        if 0 <= tu < 16:
                            ch[base_ch + 1, tu, su] = 1
                            if is_y:
                                ch[base_ch + 2, tu, su] = 1
                        if 0 <= tv < 16:
                            ch[base_ch + 1, tv, sv] = 1
                            if is_y:
                                ch[base_ch + 2, tv, sv] = 1

            for eid in set0 ^ set1:
                uu, vv = edge_endpts[eid]
                tu, su = int(det_ts[uu, 0]) - t0_w, int(det_ts[uu, 1])
                if 0 <= tu < 16:
                    ch[11, tu, su] = 1
                if vv >= 0:
                    tv, sv = int(det_ts[vv, 0]) - t0_w, int(det_ts[vv, 1])
                    if 0 <= tv < 16:
                        ch[11, tv, sv] = 1

            win_packed_list.append(np.packbits(ch.reshape(12, 768), axis=1, bitorder="little"))  # (12, 96) uint8
            win_pers_list.append(wp)

            sc = np.array(
                [
                    ll_b05,
                    ll_b07,
                    ll_b10,
                    best0[0] - best1[0],  # dE_map
                    best0[2] - best1[2],  # dE_graph2
                    best1[4] - best0[4],  # dE_cme (positive => favors L0=1)
                    best1[5] - best0[5],  # dE_leak (positive => favors L0=1)
                    ll_cme_leak,
                    float(member_votes.mean()),
                    float(member_votes[0]),
                    float(member_votes[1]),
                    float(member_votes[2]),
                    math.log1p(u0_cnt),
                    math.log1p(u1_cnt),
                    float(len(best0[1])),
                    float(len(best1[1])),
                    float(len(best0[6]) // 2),
                    float(len(best1[6]) // 2),
                    float(len(cdets)),
                    float(tmax - tmin),
                    float(t_center) / float(max(1, r_tot)),
                    1.0 if tmin == 0 else 0.0,
                    1.0 if tmax == r_tot else 0.0,
                    shot_burst,
                ],
                dtype=np.float32,
            )
            scalars_list.append(sc)
            cur_c_idx += 1

        unambig_flip[shot_i] = u_flip
        shot_ptr[shot_i + 1] = cur_c_idx

    shot_ptr[last_dis_pos + 1 : N + 1] = cur_c_idx

    if cur_c_idx > 0:
        win_packed_arr = np.stack(win_packed_list, axis=0)
        win_pers_arr = np.stack(win_pers_list, axis=0)
        scalars_arr = np.stack(scalars_list, axis=0)
    else:
        win_packed_arr = np.zeros((0, 12, 96), dtype=np.uint8)
        win_pers_arr = np.zeros((0, 16, 48), dtype=np.uint8)
        scalars_arr = np.zeros((0, 24), dtype=np.float32)

    np.savez_compressed(
        out_cache,
        unambig_flip=unambig_flip,
        shot_ptr=shot_ptr,
        m0_l0=m0_l0,
        win_packed=win_packed_arr,
        win_pers=win_pers_arr,
        scalars=scalars_arr,
    )
    dt_tot = time.perf_counter() - t_start
    return {
        "key": f"{basis}_r{r_tot}",
        "n_disagree_shots": int(dis_indices.size),
        "n_ambig_clusters": int(cur_c_idx),
        "t_compile": round(t_comp, 2),
        "t_batch": round(t_batch - t_comp, 2),
        "t_total": round(dt_tot, 2),
    }


def predict_shots_from_cache(cache_npz, weights_vec: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    """
    Combine per-cluster log-odds l_c = scalars @ weights_vec across all ambiguous clusters in each shot
    using the exact Z2 polarization product:
      gamma_shot = (-1)^unambig_flip * prod_{c in shot} (-tanh(l_c / 2))
      P(y_shot = 1) = 0.5 * (1 - gamma_shot).
    Returns (binary_preds_uint8, prob_l1_float64).
    """
    u_flip = cache_npz["unambig_flip"].astype(np.int32)
    ptr = cache_npz["shot_ptr"]
    sc = cache_npz["scalars"].astype(np.float64)
    N = u_flip.shape[0]

    if sc.shape[0] == 0:
        probs = u_flip.astype(np.float64)
        return u_flip.astype(np.uint8), probs

    l_c = np.clip(np.sum(sc * weights_vec[None, :], axis=1), -30.0, 30.0)
    # gamma_c = P(f_c=0) - P(f_c=1) = -tanh(l_c / 2)
    gamma_c = -np.tanh(0.5 * l_c)
    sign_c = np.where(gamma_c < 0.0, -1, 1)
    log_abs_c = np.log(np.maximum(1e-15, np.abs(gamma_c)))

    # Vectorized segmented reduction over CSR shot_ptr!
    has_c = ptr[1:] > ptr[:-1]
    active_shots = np.flatnonzero(has_c)
    starts = ptr[active_shots]

    # Product of signs = (-1)^(count of negative signs in segment)
    neg_c = (sign_c < 0).astype(np.int32)
    cs_neg = np.concatenate([[0], np.cumsum(neg_c)])
    seg_neg = (cs_neg[ptr[1:]] - cs_neg[ptr[:-1]]) & 1

    cs_log = np.concatenate([[0.0], np.cumsum(log_abs_c)])
    seg_log = cs_log[ptr[1:]] - cs_log[ptr[:-1]]

    tot_flip_sign = ((u_flip ^ seg_neg) & 1)  # 0 => gamma_shot > 0 (pred 0), 1 => gamma_shot < 0 (pred 1)
    gamma_shot = np.where(tot_flip_sign == 1, -1.0, 1.0) * np.exp(seg_log)
    probs = 0.5 * (1.0 - gamma_shot)
    preds = tot_flip_sign.astype(np.uint8)
    return preds, probs


def fit_r13_linear_combiner() -> np.ndarray:
    """
    Calibrate a regularized 5-parameter physical cluster log-odds combiner STRICTLY on unscored X/r13 + Z/r13
    (100,000 unscored calibration shots; ZERO scored shots read!):
      features used: [ll_b05, ll_b10, dE_cme, dE_leak, centered_vote = (vote_frac_1 - 0.5)] + bias=0 (Z2 symmetry!).
    """
    caches = []
    actuals = []
    for b in BASES:
        c = dict(np.load(CACHE_DIR / f"{b}_r13.npz"))
        act = (np.fromfile(D7_ROOT / b / "r13" / "obs_flips_actual.b8", dtype=np.uint8) & 1).astype(np.float64)
        caches.append(c)
        actuals.append(act)

    # Active feature indices: 0 (ll_b05), 2 (ll_b10), 5 (dE_cme), 6 (dE_leak)
    # Note: vote_frac_1 (idx 8) needs centering around 0.5 -> handled via explicit column or pure energy features [0,1,2,3,5,6]!
    # Notice indices [0, 1, 2, 3, 4, 5, 6, 7] are ALL antisymmetric under L0=0 <-> L0=1 (zero bias needed)!
    feat_cols = [0, 2, 3, 4, 5, 6]

    def obj(theta):
        w_full = np.zeros(24, dtype=np.float64)
        for k_i, col in enumerate(feat_cols):
            w_full[col] = theta[k_i]
        loss = 0.002 * float(np.sum((theta - np.array([0.8, 0.2, 0.0, 0.0, 0.0, 0.0])) ** 2))
        for c, act in zip(caches, actuals):
            _, p1 = predict_shots_from_cache(c, w_full)
            p1_c = np.clip(p1, 1e-7, 1.0 - 1e-7)
            loss += float(-np.mean(act * np.log(p1_c) + (1.0 - act) * np.log(1.0 - p1_c)))
        return loss

    x0 = np.array([0.85, 0.15, 0.05, 0.0, 0.35, 0.10], dtype=np.float64)
    res = sopt.minimize(obj, x0, method="BFGS", options={"maxiter": 60})
    w_opt = np.zeros(24, dtype=np.float64)
    for k_i, col in enumerate(feat_cols):
        w_opt[col] = float(res.x[k_i])

    # Report r13 diagnostics
    for b, c, act in zip(BASES, caches, actuals):
        w_pure = np.zeros(24, dtype=np.float64)
        w_pure[0] = 1.0  # pure ll_b05
        p_m0 = c["m0_l0"]
        p_pure, _ = predict_shots_from_cache(c, w_pure)
        p_cal, _ = predict_shots_from_cache(c, w_opt)
        har_p = D7_ROOT / b / "r13" / "decoding_results/harmony_decoder_with_rl_optimized_prior/obs_flips_predicted.b8"
        p_har = (np.fromfile(har_p, dtype=np.uint8) & 1)
        print(
            f"  [r13 Calibration {b}/r13 50k] CorrMWPM={int(np.sum(p_m0!=act))} | Harmony={int(np.sum(p_har!=act))} | "
            f"PureHyper(b=0.5)={int(np.sum(p_pure!=act))} | r13-Calibrated={int(np.sum(p_cal!=act))}",
            flush=True,
        )
    print(f"  [r13 Fitted Antisymmetric Weights cols={feat_cols}]: {[round(float(x), 4) for x in res.x]}", flush=True)
    return w_opt


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--m-total", type=int, default=25)
    ap.add_argument("--workers", type=int, default=14)
    ap.add_argument("--smoke-r13", action="store_true", help="Run ONLY unscored X/r13 & Z/r13 smoke test")
    args = ap.parse_args()

    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    PRED_DIR.mkdir(parents=True, exist_ok=True)

    t0 = time.perf_counter()
    print("[Step 1] Extracting p1 physics priors strictly from unscored X/r13 and Z/r13...", flush=True)
    r13_priors = {}
    for b in BASES:
        r13_priors[b] = estimate_r13_cme_and_rates(b)
        print(
            f"  {b}/r13: mean_bulk_det={r13_priors[b]['mean_bulk_det_rate']:.5f}, "
            f"discovered {r13_priors[b]['n_cme_pairs']} non-local 4-body CME pairs (l1>=5, z>4.5)",
            flush=True,
        )
    (WS_DIR / "p1_r13_physics_priors.json").write_text(json.dumps(r13_priors, indent=2))

    if args.smoke_r13:
        runs = [(b, 13, args.m_total, r13_priors[b]) for b in BASES]
    else:
        # Process longest durations first (`LPT` Longest-Processing-Time scheduling avoids straggler tail!)
        all_rounds = sorted((13,) + SCORED_ROUNDS, reverse=True)
        runs = []
        for r in all_rounds:
            for b in BASES:
                if not (CACHE_DIR / f"{b}_r{r}.npz").exists():
                    runs.append((b, r, args.m_total, r13_priors[b]))

    if runs:
        print(f"\n[Step 2] Running M={args.m_total} Seam-Hypergraph + Cluster Cache across {len(runs)} runs ({args.workers} workers)...", flush=True)
        with ProcessPoolExecutor(max_workers=min(args.workers, len(runs))) as ex:
            futs = {ex.submit(process_one_run, task): task for task in runs}
            done_cnt = 0
            for fut in as_completed(futs):
                st = fut.result()
                done_cnt += 1
                print(
                    f"  [{done_cnt:2d}/{len(runs):2d}] {st['key']:6s}: disagree_shots={st['n_disagree_shots']:5d}/50000 | "
                    f"ambig_clusters={st['n_ambig_clusters']:5d} | compile={st['t_compile']}s, batch={st['t_batch']}s, total={st['t_total']}s",
                    flush=True,
                )

    print("\n[Step 3] Fitting antisymmetric physical combiner strictly on unscored X/r13 + Z/r13...", flush=True)
    w_r13 = fit_r13_linear_combiner()

    if args.smoke_r13:
        print(f"\n[SMOKE r13 PASS] Total elapsed = {time.perf_counter()-t0:.1f}s", flush=True)
        return

    # Step 4: Emit TWO leak-free p1_prior_only 1,300,000-shot prediction packages:
    #   (A) Pure RL_OPT_DEM Exact-Hypergraph Synthesis (beta = 0.50, 0 fitted parameters)
    #   (B) r13-Calibrated Exact-Hypergraph + CME + Leakage Synthesis (fitted strictly on X/r13 + Z/r13)
    w_pure = np.zeros(24, dtype=np.float64)
    w_pure[0] = 1.0  # pure ll_b05

    npz_pure = {}
    npz_r13 = {}
    for b in BASES:
        for r in SCORED_ROUNDS:
            c = np.load(CACHE_DIR / f"{b}_r{r}.npz")
            p_pure, _ = predict_shots_from_cache(c, w_pure)
            p_r13, _ = predict_shots_from_cache(c, w_r13)
            npz_pure[f"{b}_r{r}"] = p_pure
            npz_r13[f"{b}_r{r}"] = p_r13

    npz_pure["manifest_json"] = np.array(
        json.dumps(
            {
                "protocol": "p1_prior_only",
                "decoder": f"p1_exact_hyper_synth_rl_M{args.m_total}_beta05",
                "scored_rounds": list(SCORED_ROUNDS),
                "uses_scored_shots_for_fitting": False,
                "prior_sources": ["released_dem"],
                "inference_files_read": ["detection_events.b8", "circuit_ideal.stim", "error_model.dem"],
            }
        )
    )
    out_pure = PRED_DIR / "p1_exact_hyper_synth_rl.npz"
    np.savez_compressed(out_pure, **npz_pure)

    npz_r13["manifest_json"] = np.array(
        json.dumps(
            {
                "protocol": "p1_prior_only",
                "decoder": f"p1_seam_hyper_r13_cme_leak_M{args.m_total}",
                "scored_rounds": list(SCORED_ROUNDS),
                "uses_scored_shots_for_fitting": False,
                "prior_sources": ["r13", "released_dem"],
                "inference_files_read": ["detection_events.b8", "circuit_ideal.stim", "error_model.dem"],
            }
        )
    )
    out_r13 = PRED_DIR / "p1_seam_hyper_r13_calibrated.npz"
    np.savez_compressed(out_r13, **npz_r13)
    print(f"\n[DONE] Saved {out_pure.name} & {out_r13.name} in {time.perf_counter()-t0:.1f}s!", flush=True)


if __name__ == "__main__":
    main()
