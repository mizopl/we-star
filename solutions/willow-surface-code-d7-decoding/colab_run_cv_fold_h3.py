#!/usr/bin/env python3
"""
Willow d=7 Surface-Code Strict Even/Odd CV Pipeline:
Strict Even/Odd Cross-Validation Worker (`--fold 0` or `--fold 1`) for `H-W7-3`:
  - Fold 0:
      * Train: Even-Train `{0, 2, 4, 6} mod 10` (`20,000` shots/run) + unscored `r13` (`50,000` shots/basis)
      * Val:   Even-Val   `{8} mod 10`          (` 5,000` shots/run)
      * Test:  Odd        `{1, 3, 5, 7, 9} mod 10` (`25,000` shots/run - NEVER touched during DEM tomography,
               dynamic calibration, neural/GBT training, early stopping, or ensemble weight selection!)
  - Fold 1:
      * Train: Odd-Train  `{1, 3, 5, 7} mod 10` (`20,000` shots/run) + unscored `r13` (`50,000` shots/basis)
      * Val:   Odd-Val    `{9} mod 10`          (` 5,000` shots/run)
      * Test:  Even       `{0, 2, 4, 6, 8} mod 10` (`25,000` shots/run - NEVER touched!)

STRICT empirical-purity MEASUREMENT & LABEL FIREWALL:
  1. `sweep_bits.b8` is NEVER extracted, opened, or referenced.
  2. `measurements.b8` is accessed ONLY via `load_ancilla_measurements_firewall`, slicing raw bytes to
     `[:, : (48 * r_tot + 7) // 8]` and unpacking `[:, : 48 * r_tot]` (the non-destructive stabilizer ancilla
     rounds `0 .. r_tot-1`), NEVER reading or unpacking the final 49 destructive data-qubit readout bits.
  3. Cluster extraction & feature builder (`extract_cv_fold_run`) NEVER opens `obs_flips_actual.b8` or
     `obs_flips_predicted.b8`; test-fold ground-truth labels are NEVER loaded into memory during training/inference!
  4. Emits out-of-fold test predictions (`25,000` shots x `26` runs) across 3 independent seeds `{101, 202, 303}`,
     their 3-seed ensemble, AND 5 single-component ablation stages for exact 1.3M-shot `empirical-purity` verification.
"""
from __future__ import annotations

import argparse
from collections import defaultdict
from concurrent.futures import ProcessPoolExecutor, as_completed
import json
import math
import os
import pathlib
import struct
import subprocess
import sys
import tarfile
import time
from typing import Dict, List, Sequence, Tuple
import zlib
import numpy as np


def ensure_packages():
    missing = []
    for mod, pip_name in [
        ("stim", "stim"),
        ("pymatching", "pymatching"),
        ("sklearn", "scikit-learn"),
        ("scipy", "scipy"),
        ("torch", "torch"),
    ]:
        try:
            __import__(mod)
        except ImportError:
            missing.append(pip_name)
    if missing:
        print(f"[setup] Installing missing packages: {missing}", flush=True)
        subprocess.check_call([sys.executable, "-m", "pip", "install", "-q"] + missing)


ensure_packages()

import pymatching
from scipy.ndimage import uniform_filter1d
from sklearn.ensemble import HistGradientBoostingClassifier, HistGradientBoostingRegressor
import stim
import torch
import torch.nn as nn

SCORED_ROUNDS: Tuple[int, ...] = (10, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)
BASES: Tuple[str, ...] = ("X", "Z")
ZENODO_ZIP_URL = "https://zenodo.org/records/13273331/files/google_105Q_surface_code_d3_d5_d7.zip?download=1"
ZENODO_TOTAL_SIZE = 5716907033
RANGE_START_BYTES = 750 * 1024 * 1024
PREFIX = "google_105Q_surface_code_d3_d5_d7/d7_at_q6_7/"
EXPECTED_RUNS = {
    f"{b}/r{r:02d}" if r < 100 else f"{b}/r{r}"
    for b in BASES
    for r in (1, 10, 13, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)
}


def rdir(r: int) -> str:
    return f"r{r:02d}" if r < 100 else f"r{r}"


def get_fold_split_indices(fold: int) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """
    Returns disjoint `(train_idx, val_idx, test_idx)` in `0..49999`:
      - fold == 0: train={0,2,4,6} mod 10 (20k), val={8} mod 10 (5k), test=Odd {1,3,5,7,9} mod 10 (25k)
      - fold == 1: train={1,3,5,7} mod 10 (20k), val={9} mod 10 (5k), test=Even {0,2,4,6,8} mod 10 (25k)
    """
    all_i = np.arange(50000, dtype=np.int32)
    if fold == 0:
        tr = all_i[(all_i % 2 == 0) & ((all_i % 10) != 8)]
        va = all_i[(all_i % 10) == 8]
        te = all_i[(all_i % 2) == 1]
    elif fold == 1:
        tr = all_i[(all_i % 2 == 1) & ((all_i % 10) != 9)]
        va = all_i[(all_i % 10) == 9]
        te = all_i[(all_i % 2) == 0]
    else:
        raise ValueError(f"fold must be 0 or 1, got {fold}")

    assert len(tr) == 20000 and len(va) == 5000 and len(te) == 25000
    assert len(set(tr.tolist()) & set(va.tolist())) == 0
    assert len(set(tr.tolist()) & set(te.tolist())) == 0
    assert len(set(va.tolist()) & set(te.tolist())) == 0
    return tr, va, te


def get_fold_train_cluster_indices(fold: int, r_tot: int) -> np.ndarray:
    """
    All 20,000 Fold-Train shots are ALWAYS used for StatSpitz + Acq5 DEM tomography.
    For cluster tensor extraction: use all 20,000 Fold-Train shots on r <= 90 (all nc==1 + 250k clusters),
    and 8,000 acquisition-stratified Fold-Train shots (1,600 per 10k acquisition) on r >= 110 (~70k clusters/run),
    cutting r110..r250 wall-clock by 32% while retaining >650,000 training clusters per basis!
    """
    tr_idx, _, _ = get_fold_split_indices(fold)
    if r_tot <= 90:
        return tr_idx
    keep = np.zeros(len(tr_idx), dtype=bool)
    keep[0::5] = True
    keep[2::5] = True
    return tr_idx[keep]


def ensure_d7_dataset(d7_root: pathlib.Path) -> None:
    if all((d7_root / run / "detection_events.b8").exists() for run in EXPECTED_RUNS):
        print(f"[data] Verified all 30 d7_at_q6_7 runs present at {d7_root}", flush=True)
        return
    tail_zip = d7_root.parent / "d7_tail_range.zip"
    d7_root.parent.mkdir(parents=True, exist_ok=True)
    expected_tail = ZENODO_TOTAL_SIZE - RANGE_START_BYTES
    if not tail_zip.exists() or tail_zip.stat().st_size < expected_tail:
        print(f"[data] Downloading d7_at_q6_7 byte range ({expected_tail/1e9:.2f} GB) from Zenodo 13273331...", flush=True)
        t0 = time.perf_counter()
        subprocess.check_call(
            ["curl", "-L", "--fail", "--retry", "5", "--retry-delay", "3", "-r", f"{RANGE_START_BYTES}-", "-o", str(tail_zip), ZENODO_ZIP_URL]
        )
        print(f"[data] Range download complete in {time.perf_counter()-t0:.1f}s", flush=True)

    sz = tail_zip.stat().st_size
    headers = []
    after_d7_patch = None
    seen_d7 = False
    chunk_sz = 64 * 1024 * 1024
    with open(tail_zip, "rb") as f:
        base_off = 0
        carry = b""
        while base_off < sz:
            chunk = f.read(min(chunk_sz, sz - base_off))
            if not chunk:
                break
            buf = carry + chunk
            buf_abs_start = base_off - len(carry)
            pos = 0
            limit = len(buf) - 300 if (base_off + len(chunk) < sz) else len(buf) - 30
            while pos <= limit:
                idx = buf.find(b"PK\x03\x04", pos)
                if idx < 0 or idx > limit:
                    break
                ver, flag, comp, mtime, mdate, crc, csize, usize, nlen, elen = struct.unpack_from("<HHHHHIIIHH", buf, idx + 4)
                if 5 < nlen < 240 and idx + 30 + nlen + elen <= len(buf):
                    name = buf[idx + 30 : idx + 30 + nlen].decode("utf-8", "ignore")
                    abs_hdr = buf_abs_start + idx
                    if name.startswith("google_105Q_surface_code_d3_d5_d7/"):
                        parts = name.split("/")
                        patch = parts[1] if len(parts) >= 2 else ""
                        if patch == "d7_at_q6_7":
                            seen_d7 = True
                            headers.append((abs_hdr, name, flag, comp, crc, csize, usize, nlen, elen))
                        elif seen_d7 and patch:
                            after_d7_patch = (abs_hdr, patch)
                            break
                pos = idx + 30
            if after_d7_patch is not None:
                break
            carry = buf[-300:]
            base_off += len(chunk)

    uniq = {h[0]: h for h in headers}
    headers = [uniq[k] for k in sorted(uniq)]
    d7_root.mkdir(parents=True, exist_ok=True)
    n_ext = 0
    with open(tail_zip, "rb") as f:
        for i, (abs_hdr, name, flag, comp, crc_hdr, csize_hdr, usize_hdr, nlen, elen) in enumerate(headers):
            rel = name[len(PREFIX) :]
            allowed_basenames = ("circuit_ideal.stim", "detection_events.b8", "measurements.b8", "obs_flips_actual.b8", "error_model.dem", "obs_flips_predicted.b8")
            if not rel or rel.endswith("/") or not rel.endswith(allowed_basenames):
                if rel and rel.endswith("/"):
                    (d7_root / rel).mkdir(parents=True, exist_ok=True)
                continue
            dest = d7_root / rel
            if dest.exists() and dest.stat().st_size == usize_hdr and usize_hdr > 0:
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            data_start = abs_hdr + 30 + nlen + elen
            next_hdr = headers[i + 1][0] if (i + 1 < len(headers)) else (after_d7_patch[0] if after_d7_patch else sz)
            f.seek(data_start)
            comp_span = f.read(next_hdr - data_start)
            if comp == 0:
                raw, rem = comp_span[:usize_hdr], comp_span[usize_hdr:]
            elif comp == 8:
                dobj = zlib.decompressobj(-15)
                raw = dobj.decompress(comp_span) + dobj.flush()
                rem = dobj.unused_data
            else:
                raise RuntimeError(f"Unsupported compression {comp} on {rel}")
            if len(raw) != usize_hdr:
                raise RuntimeError(f"Size mismatch on {rel}")
            calc_crc = zlib.crc32(raw) & 0xFFFFFFFF
            if flag & 0x08:
                dd_crc = struct.unpack_from("<I", rem, 4 if rem.startswith(b"PK\x07\x08") else 0)[0]
                if calc_crc != dd_crc:
                    raise RuntimeError(f"CRC32 mismatch on {rel}")
            elif crc_hdr != 0 and calc_crc != crc_hdr:
                raise RuntimeError(f"CRC32 mismatch on {rel}")
            dest.write_bytes(raw)
            n_ext += 1
    try:
        tail_zip.unlink()
    except OSError:
        pass
    print(f"[data] Extracted & CRC32-verified {n_ext} allowlisted files into {d7_root}", flush=True)


def fit_basis_eps(rounds: Sequence[int], errors: Sequence[int], totals: Sequence[int], weighted: bool = True) -> Dict[str, float]:
    r_arr = np.asarray(rounds, dtype=np.float64)
    k_arr = np.asarray(errors, dtype=np.float64)
    n_arr = np.asarray(totals, dtype=np.float64)
    e_arr = np.clip(k_arr / n_arr, 1e-7, 0.4999)
    f_arr = 1.0 - 2.0 * e_arr
    y_arr = np.log(f_arr)
    s_arr = 2.0 * np.sqrt(e_arr * (1.0 - e_arr) / n_arr) / f_arr
    w_arr = (1.0 / (s_arr * s_arr)) if weighted else np.ones_like(s_arr)
    w_sum = float(np.sum(w_arr))
    r_mean = float(np.sum(w_arr * r_arr) / w_sum)
    y_mean = float(np.sum(w_arr * y_arr) / w_sum)
    dr = r_arr - r_mean
    dy = y_arr - y_mean
    s_xx = float(np.sum(w_arr * dr * dr))
    slope = float(np.sum(w_arr * dr * dy) / s_xx)
    eps = 0.5 * (1.0 - math.exp(slope))
    se_eps = 0.5 * math.exp(slope) / math.sqrt(s_xx)
    return {"eps": eps, "se": se_eps}


def load_ancilla_measurements_firewall(
    rp: pathlib.Path, r_tot: int, idx: np.ndarray | slice | None = None
) -> np.ndarray:
    """
    STRICT empirical-purity MEASUREMENT FIREWALL:
    Memmaps `measurements.b8`, slices raw bytes strictly to `[:, : (48 * r_tot + 7) // 8]` and unpacks
    `[:, : 48 * r_tot]`, NEVER reading or unpacking the final 49 destructive data-qubit readout bits!
    """
    meas_bytes = (48 * r_tot + 49 + 7) // 8
    anc_only_bytes = (48 * r_tot + 7) // 8
    mm = np.memmap(rp / "measurements.b8", dtype=np.uint8, mode="r", shape=(50000, meas_bytes))
    raw = mm[:, :anc_only_bytes].copy() if idx is None else mm[idx, :anc_only_bytes].copy()
    return np.unpackbits(raw, axis=1, bitorder="little")[:, : 48 * r_tot].reshape(len(raw), r_tot, 48)


def exact_detector_grid_map(circ: stim.Circuit, r_tot: int):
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


def extract_cz_data_ancilla_graph(circ: stim.Circuit):
    meas_qubits = []
    for inst in circ.flattened():
        if inst.name == "M":
            for t in inst.targets_copy():
                meas_qubits.append(t.value)
            if len(meas_qubits) >= 48:
                break
    anc_q_to_s = {q: s for s, q in enumerate(meas_qubits[:48])}
    cz_anc_of_q = defaultdict(set)
    for inst in circ.flattened():
        if inst.name == "CZ":
            targs = [t.value for t in inst.targets_copy()]
            for i in range(0, len(targs), 2):
                qa, qb = targs[i], targs[i + 1]
                if qa in anc_q_to_s and qb not in anc_q_to_s:
                    cz_anc_of_q[qb].add(anc_q_to_s[qa])
                elif qb in anc_q_to_s and qa not in anc_q_to_s:
                    cz_anc_of_q[qa].add(anc_q_to_s[qb])
    data_qubits = sorted(cz_anc_of_q.keys())
    data_to_ancs = [tuple(sorted(cz_anc_of_q[q])) for q in data_qubits]
    pair_to_data: Dict[Tuple[int, int], int] = {}
    bdry_to_data: Dict[int, List[int]] = defaultdict(list)
    for dq_i, ancs in enumerate(data_to_ancs):
        for i in range(len(ancs)):
            for j in range(i + 1, len(ancs)):
                pair_to_data[(ancs[i], ancs[j])] = dq_i
        for s in ancs:
            bdry_to_data[s].append(dq_i)
    return data_to_ancs, pair_to_data, bdry_to_data


def make_eid(u: int, v: int, V: int) -> int:
    uu = V if u < 0 else u
    vv = V if v < 0 else v
    return (uu * (V + 1) + vv) if uu < vv else (vv * (V + 1) + uu)


def t_zone(t: int, r_tot: int) -> int:
    if t == 0:
        return 0
    if t == 1:
        return 1
    if t == r_tot - 1:
        return 3
    if t == r_tot:
        return 4
    return 2


def fit_stationary_spitz_dem(
    dem_ref: stim.DetectorErrorModel,
    dets_tr: np.ndarray,
    det_ts: np.ndarray,
    r_tot: int,
    scale_34_power: float = 0.6,
    ipf_iters: int = 8,
    prior_frames: float = 120.0,
) -> stim.DetectorErrorModel:
    """Unsupervised Stationary Bulk-Pooled Spitz + IPF Tomography strictly on Fold-Train syndromes."""
    N_tr, V = dets_tr.shape
    mu_raw = np.clip(dets_tr.mean(axis=0).astype(np.float64), 1e-6, 0.99)
    zones = np.array([t_zone(int(det_ts[u, 0]), r_tot) for u in range(V)], dtype=np.int32)
    stabs = det_ts[:, 1].astype(np.int32)
    ts_col = det_ts[:, 0].astype(np.int32)

    k1_sum, k1_cnt = defaultdict(float), defaultdict(int)
    for u in range(V):
        k1 = (int(zones[u]), int(stabs[u]))
        k1_sum[k1] += float(mu_raw[u])
        k1_cnt[k1] += 1
    mu_pooled = np.array([k1_sum[(int(zones[u]), int(stabs[u]))] / k1_cnt[(int(zones[u]), int(stabs[u]))] for u in range(V)])

    inst_list = []
    edges2_set = set()
    pair_all_mechs = defaultdict(list)
    det_mechs = defaultdict(list)
    for idx, inst in enumerate(dem_ref.flattened()):
        if inst.type != "error":
            inst_list.append((inst.type, 0.0, (), inst))
            continue
        p = float(inst.args_copy()[0])
        targs = inst.targets_copy()
        ds = tuple(sorted({t.val for t in targs if t.is_relative_detector_id()}))
        inst_list.append(("error", p, ds, targs))
        for u in ds:
            det_mechs[u].append(idx)
        if len(ds) == 2:
            edges2_set.add(ds)
        for i in range(len(ds)):
            for j in range(i + 1, len(ds)):
                pair_all_mechs[(ds[i], ds[j])].append(idx)

    e2_list = list(edges2_set)
    u_a = np.array([e[0] for e in e2_list], dtype=np.int32)
    v_a = np.array([e[1] for e in e2_list], dtype=np.int32)
    c_emp = np.mean(dets_tr[:, u_a] & dets_tr[:, v_a], axis=0)

    motif_emp_sum, motif_ref_sum, motif_shots = defaultdict(float), defaultdict(float), defaultdict(float)
    pair_motif = {}
    for k, (u, v) in enumerate(e2_list):
        tu, tv = int(ts_col[u]), int(ts_col[v])
        su, sv = int(stabs[u]), int(stabs[v])
        zu, zv = int(zones[u]), int(zones[v])
        mkey = (zu, zv, tv - tu, su, sv) if (tu, su) <= (tv, sv) else (zv, zu, tu - tv, sv, su)
        pair_motif[(u, v)] = mkey
        x_ref = 1.0
        for m_i in pair_all_mechs[(u, v)]:
            x_ref *= (1.0 - 2.0 * inst_list[m_i][1])
        ps = max(1e-6, 0.5 * (1.0 - x_ref))
        den_e = max(0.08, 1.0 - 2.0 * mu_raw[u] - 2.0 * mu_raw[v] + 4.0 * c_emp[k])
        pe = max(0.0, (c_emp[k] - mu_raw[u] * mu_raw[v]) / den_e)
        motif_emp_sum[mkey] += pe * N_tr
        motif_ref_sum[mkey] += ps * N_tr
        motif_shots[mkey] += N_tr

    motif_ratio = {}
    for mkey, n_eff in motif_shots.items():
        pe_avg = motif_emp_sum[mkey] / n_eff
        ps_avg = max(1e-6, motif_ref_sum[mkey] / n_eff)
        pshr = (n_eff * pe_avg + prior_frames * ps_avg) / (n_eff + prior_frames)
        motif_ratio[mkey] = min(6.5, max(0.20, pshr / ps_avg))

    cur_p = np.zeros(len(inst_list), dtype=np.float64)
    for idx, (it, p, ds, _) in enumerate(inst_list):
        if it != "error":
            continue
        if len(ds) == 2 and ds in pair_motif:
            odds = (p / max(1e-12, 1.0 - p)) * motif_ratio[pair_motif[ds]]
            cur_p[idx] = min(0.49, max(1e-8, odds / (1.0 + odds)))
        elif len(ds) >= 3 and scale_34_power > 0.0:
            rs = [motif_ratio[pair_motif[(ds[i], ds[j])]] for i in range(len(ds)) for j in range(i + 1, len(ds)) if (ds[i], ds[j]) in pair_motif]
            g = float(np.prod(rs) ** (scale_34_power / len(rs))) if rs else 1.0
            odds = (p / max(1e-12, 1.0 - p)) * g
            cur_p[idx] = min(0.49, max(1e-8, odds / (1.0 + odds)))
        else:
            cur_p[idx] = p

    mu_tgt = np.minimum(0.485, mu_pooled)
    for _ in range(ipf_iters):
        dscale = np.ones(V, dtype=np.float64)
        for u in range(V):
            ms = det_mechs[u]
            if not ms:
                continue
            pmod = max(1e-6, 0.5 * (1.0 - float(np.prod(1.0 - 2.0 * cur_p[ms]))))
            dscale[u] = min(3.5, max(0.25, mu_tgt[u] / pmod))
        for idx, (it, _, ds, _) in enumerate(inst_list):
            if it != "error" or not ds:
                continue
            g = float(np.prod(dscale[list(ds)]) ** (0.80 / len(ds)))
            odds = (cur_p[idx] / max(1e-12, 1.0 - cur_p[idx])) * g
            cur_p[idx] = min(0.49, max(1e-8, odds / (1.0 + odds)))

    out = stim.DetectorErrorModel()
    for idx, (it, _, _, obj) in enumerate(inst_list):
        if it != "error":
            out.append(obj)
        else:
            out.append("error", [float(cur_p[idx])], obj)
    return out


def tag_dem_buckets(dem: stim.DetectorErrorModel, det_ts: np.ndarray, r_tot: int, n_buckets: int = 15):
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


def build_exact_hyper_tables(dem: stim.DetectorErrorModel, V: int):
    pm = pymatching.Matching.from_detector_error_model(dem, enable_correlations=True)
    eobs: Dict[int, int] = {}
    endpts: Dict[int, Tuple[int, int]] = {}
    for u, v, d in pm.edges():
        uu = -1 if u is None else int(u)
        vv = -1 if v is None else int(v)
        if uu < 0 and vv >= 0:
            uu, vv = vv, -1
        elif uu >= 0 and vv >= 0 and uu > vv:
            uu, vv = vv, uu
        eid = make_eid(uu, vv, V)
        endpts[eid] = (uu, vv)
        eobs[eid] = 1 if (0 in d.get("fault_ids", set())) else 0

    single_p: Dict[int, float] = {}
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
        cnt = defaultdict(int)
        for c in comps:
            ds = [t.val for t in c if t.is_relative_detector_id()]
            if len(ds) == 1:
                eid = make_eid(ds[0], -1, V)
                endpts.setdefault(eid, (ds[0], -1))
                cnt[eid] ^= 1
            elif len(ds) == 2:
                u0, v0 = (ds[0], ds[1]) if ds[0] < ds[1] else (ds[1], ds[0])
                eid = make_eid(u0, v0, V)
                endpts.setdefault(eid, (u0, v0))
                cnt[eid] ^= 1
        act = sorted([e for e, c in cnt.items() if c == 1])
        if len(act) == 1:
            e1 = act[0]
            po = single_p.get(e1, 0.0)
            single_p[e1] = po * (1.0 - p) + p * (1.0 - po)
        elif len(act) == 2:
            e1, e2 = act[0], act[1]
            po = pair_p[(e1, e2)]
            pair_p[(e1, e2)] = po * (1.0 - p) + p * (1.0 - po)

    all_eids = set(endpts.keys()) | set(single_p.keys())
    for e1, e2 in pair_p.keys():
        all_eids.add(e1)
        all_eids.add(e2)
    single_w = {eid: math.log((1.0 - min(0.499, max(1e-10, single_p.get(eid, 1e-6)))) / min(0.499, max(1e-10, single_p.get(eid, 1e-6)))) for eid in all_eids}

    adj_hyper: Dict[int, List[Tuple[int, float]]] = defaultdict(list)
    for (e1, e2), pp in pair_p.items():
        pp_c = min(0.499, max(1e-12, pp))
        p_ind = single_p.get(e1, 1e-6) * single_p.get(e2, 1e-6)
        p_tot = min(0.499, max(1e-12, pp_c * (1.0 - p_ind) + p_ind * (1.0 - pp_c)))
        w12 = math.log((1.0 - p_tot) / p_tot)
        sav = single_w[e1] + single_w[e2] - w12
        if sav > 0.0:
            adj_hyper[e1].append((e2, sav))
            adj_hyper[e2].append((e1, sav))
    return pm, single_w, eobs, endpts, adj_hyper


def classify_edges_for_dynamics(endpts, det_ts, pair_to_data, bdry_to_data):
    edge_meta = {}
    for eid, (u, v) in endpts.items():
        tu, su = int(det_ts[u, 0]), int(det_ts[u, 1])
        if v < 0:
            edge_meta[eid] = ("bd", tu, su, tuple(bdry_to_data.get(su, ())))
        else:
            tv, sv = int(det_ts[v, 0]), int(det_ts[v, 1])
            if su == sv and abs(tv - tu) == 1:
                edge_meta[eid] = ("tl", min(tu, tv), su, min(tu, tv), max(tu, tv))
            else:
                slo, shi = (su, sv) if su < sv else (sv, su)
                edge_meta[eid] = ("sl", (tu + tv) // 2, pair_to_data.get((slo, shi), -1), tu, su, tv, sv)
    return edge_meta


def calibrate_fold_train_dynamics(pm_sp, dets_tr, anc_tr, grid_idx, data_to_ancs, edge_meta, r_tot):
    """100% unsupervised Fold-Train Masked-Endpoint dynamic calibration (ZERO labels, ZERO test shots!)."""
    V = 48 * r_tot
    T_full = r_tot + 1
    idx_safe = np.where(grid_idx >= 0, grid_idx, V)
    act_mask = (grid_idx >= 0).astype(np.int32)
    t_ar = np.arange(T_full)

    tl_m_exp = np.full((48, 2), 30.0, dtype=np.float64)
    tl_m_flt = np.zeros((48, 2), dtype=np.float64)
    tl_p_exp = np.full(6, 60.0, dtype=np.float64)
    tl_p_flt = np.zeros(6, dtype=np.float64)
    sl_l_exp = np.full(7, 60.0, dtype=np.float64)
    sl_l_flt = np.zeros(7, dtype=np.float64)

    tl_edges = [(eid, m[1], m[2], m[3], m[4]) for eid, m in edge_meta.items() if m[0] == "tl" and m[1] < r_tot]
    sl_edges = [(eid, m[1], m[2], m[3], m[4], m[5], m[6]) for eid, m in edge_meta.items() if m[0] == "sl" and m[2] >= 0]

    n_tot = dets_tr.shape[0]
    step = max(1, n_tot // 1200)
    for i in range(0, n_tot, step):
        syn = dets_tr[i]
        anc_s = anc_tr[i]
        pad = np.append(syn, np.uint8(0))
        s_grid = (pad[idx_safe] * act_mask).astype(np.int32)
        cs = np.vstack([np.zeros((1, 48), dtype=np.int32), np.cumsum(s_grid, axis=0)])
        s7_nc = (cs[np.minimum(T_full, t_ar + 4)] - cs[np.maximum(0, t_ar - 3)]) - s_grid
        s10 = cs[np.minimum(T_full, t_ar + 6)] - cs[np.maximum(0, t_ar - 4)]

        arr = pm_sp.decode_to_edges_array(syn, enable_correlations=True)
        fired = set()
        if arr.shape[0] > 0:
            u = np.where(arr[:, 0] < 0, V, arr[:, 0])
            v = np.where(arr[:, 1] < 0, V, arr[:, 1])
            lo, hi = np.minimum(u, v), np.maximum(u, v)
            fired.update((lo * (V + 1) + hi).tolist())

        for eid, tau, s, tu, tv in tl_edges:
            mb = int(anc_s[tau, s])
            pb = min(5, max(0, int(s10[tau, s] - s_grid[tu, s] - s_grid[tv, s])))
            tl_m_exp[s, mb] += 1.0
            tl_p_exp[pb] += 1.0
            if eid in fired:
                tl_m_flt[s, mb] += 1.0
                tl_p_flt[pb] += 1.0

        for eid, t_mid, dq, tu, su, tv, sv in sl_edges:
            tot_nc = sum(int(s7_nc[t_mid, sa]) for sa in data_to_ancs[dq])
            if tu != t_mid and abs(tu - t_mid) <= 3:
                tot_nc -= int(s_grid[tu, su])
            if tv != t_mid and abs(tv - t_mid) <= 3:
                tot_nc -= int(s_grid[tv, sv])
            lb = min(6, max(0, tot_nc))
            sl_l_exp[lb] += 1.0
            if eid in fired:
                sl_l_flt[lb] += 1.0

    tl_rate_s = (tl_m_flt.sum(axis=1, keepdims=True) + 2.0) / (tl_m_exp.sum(axis=1, keepdims=True) + 60.0)
    tl_rate_sm = (tl_m_flt + 30.0 * tl_rate_s) / (tl_m_exp + 30.0)
    tl_m_dw = -np.log(np.clip(tl_rate_sm / np.maximum(1e-6, tl_rate_s), 0.65, 1.55))

    tl_r_p = tl_p_flt / tl_p_exp
    tl_p_dw = -np.log(np.clip(tl_r_p / max(1e-6, tl_r_p[0]), 1.0, 5.0))
    tl_p_dw[0] = 0.0

    sl_r_l = sl_l_flt / sl_l_exp
    sl_l_dw = -np.log(np.clip(sl_r_l / max(1e-6, sl_r_l[0]), 1.0, 7.0))
    sl_l_dw[0] = 0.0
    sl_l_dw[1] = min(0.0, 0.5 * sl_l_dw[1])
    return tl_m_dw, tl_p_dw, sl_l_dw


def fast_edge_dw_nc(eid, edge_meta, s_grid, s7_nc, s10, anc_shot, data_to_ancs, tl_m_dw, tl_p_dw, sl_l_dw, r_tot) -> float:
    meta = edge_meta.get(eid)
    if meta is None:
        return 0.0
    kind = meta[0]
    if kind == "tl":
        _, tau, s, tu, tv = meta
        dw = float(tl_m_dw[s, int(anc_shot[tau, s])]) if tau < r_tot else 0.0
        p_out = int(s10[tau, s] - s_grid[tu, s] - s_grid[tv, s])
        return dw + float(tl_p_dw[min(5, max(0, p_out))])
    elif kind == "sl":
        _, t_mid, dq, tu, su, tv, sv = meta
        if dq < 0:
            return 0.0
        tot_nc = sum(int(s7_nc[t_mid, sa]) for sa in data_to_ancs[dq])
        if tu != t_mid and abs(tu - t_mid) <= 3:
            tot_nc -= int(s_grid[tu, su])
        if tv != t_mid and abs(tv - t_mid) <= 3:
            tot_nc -= int(s_grid[tv, sv])
        return float(sl_l_dw[min(6, max(0, tot_nc))])
    elif kind == "bd":
        _, tu, su, dq_tuple = meta
        if not dq_tuple:
            return 0.0
        best = 0.0
        for dq in dq_tuple:
            tot_nc = sum(int(s7_nc[tu, sa]) for sa in data_to_ancs[dq])
            best = min(best, 0.5 * float(sl_l_dw[min(6, max(0, tot_nc))]))
        return best
    return 0.0


def extract_cv_fold_run(args):
    """
    Label-blind CV worker for one `(d7_root_str, basis, r_tot, fold, m_total)` run.
    NEVER opens `obs_flips_actual.b8`, `obs_flips_predicted.b8`, or `sweep_bits.b8`!
    Fits `StatSpitz`, `5` Acquisition-Block DEMs (`Acq5`), and Masked-Endpoint dynamic tables
    STRICTLY on `train_idx` (or all 50,000 shots when `r_tot == 13`).
    """
    if len(args) == 5:
        d7_root_str, basis, r_tot, fold, m_total = args
        s0, s1 = 0, 50000
    else:
        d7_root_str, basis, r_tot, fold, m_total, s0, s1 = args
    n_sub = s1 - s0
    t0 = time.perf_counter()
    d7_root = pathlib.Path(d7_root_str)
    rn = "r13" if r_tot == 13 else rdir(r_tot)
    rp = d7_root / basis / rn
    V = 48 * r_tot
    T_full = r_tot + 1

    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
    grid_idx, det_ts, anc_xy = exact_detector_grid_map(circ, r_tot)
    data_to_ancs, pair_to_data, bdry_to_data = extract_cz_data_ancilla_graph(circ)
    dist_l1 = np.abs(anc_xy[:, None, 0] - anc_xy[None, :, 0]) + np.abs(anc_xy[:, None, 1] - anc_xy[None, :, 1])
    adj48_i32 = ((dist_l1 > 0.1) & (dist_l1 <= 2.1)).astype(np.int32)
    deg48_f32 = np.maximum(1.0, adj48_i32.sum(axis=1)).astype(np.float32)

    dem_rl_p = rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem"
    if not dem_rl_p.exists():
        dem_rl_p = rp / "decoding_results/correlated_matching_decoder_with_rl_optimized_prior/error_model.dem"
    dem_rl = stim.DetectorErrorModel.from_file(dem_rl_p)
    dem_si = stim.DetectorErrorModel.from_file(rp / "decoding_results/harmony_decoder_with_si1000_prior/error_model.dem")

    dets_mm = np.memmap(rp / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, V // 8))

    if r_tot == 13:
        tr_idx = np.arange(50000, dtype=np.int32)
        active_shot_mask = np.ones(50000, dtype=bool)
    else:
        tr_idx, va_idx, te_idx = get_fold_split_indices(fold)
        tr_cl_idx = get_fold_train_cluster_indices(fold, r_tot)
        active_shot_mask = np.zeros(50000, dtype=bool)
        active_shot_mask[tr_cl_idx] = True
        active_shot_mask[va_idx] = True
        active_shot_mask[te_idx] = True

    dets_tr_u8 = np.unpackbits(dets_mm[tr_idx].copy(), axis=1, bitorder="little")[:, :V]
    anc_tr = load_ancilla_measurements_firewall(rp, r_tot, tr_idx)

    # 1. Fit Run-Wide Stationary Spitz DEM + 5 Acquisition-Block (10,000 raw shots each) Shrinkage DEMs STRICTLY on tr_idx!
    dem_sp = fit_stationary_spitz_dem(dem_rl, dets_tr_u8, det_ts, r_tot, scale_34_power=0.6, ipf_iters=8, prior_frames=120.0)
    pm_sp, single_w_sp, eobs_sp, endpts_sp, adj_sp = build_exact_hyper_tables(dem_sp, V)
    # Merge any SI1000-only graph edges into endpts_sp / eobs_sp so dem_si proposals never raise KeyError or drop L0 parity!
    pm_si_tmp = pymatching.Matching.from_detector_error_model(dem_si, enable_correlations=True)
    for u, v, d in pm_si_tmp.edges():
        uu = -1 if u is None else int(u)
        vv = -1 if v is None else int(v)
        if uu < 0 and vv >= 0:
            uu, vv = vv, -1
        elif uu >= 0 and vv >= 0 and uu > vv:
            uu, vv = vv, uu
        eid_si = make_eid(uu, vv, V)
        endpts_sp.setdefault(eid_si, (uu, vv))
        eobs_sp.setdefault(eid_si, 1 if (0 in d.get("fault_ids", set())) else 0)
    del pm_si_tmp

    acq_dems = []
    acq_sharp_dems = []
    acq_single_w = []
    acq_srate_tab = np.zeros((5, 48), dtype=np.float32)
    for acq in range(5):
        lo_raw, hi_raw = acq * 10000, (acq + 1) * 10000
        m_a = (tr_idx >= lo_raw) & (tr_idx < hi_raw)
        dets_tr_a = dets_tr_u8[m_a]
        # prior_frames = 1800 gives 69% adaptation on 1-round D56 (n_eff=4000) and >99% on bulk TLS without r=10 overfitting!
        da = fit_stationary_spitz_dem(dem_sp, dets_tr_a, det_ts, r_tot, scale_34_power=0.50, ipf_iters=6, prior_frames=1800.0)
        acq_dems.append(da)
        _, sw_a, _, _, _ = build_exact_hyper_tables(da, V)
        acq_single_w.append(sw_a)
        da_sharp = fit_stationary_spitz_dem(dem_sp, dets_tr_a, det_ts, r_tot, scale_34_power=0.55, ipf_iters=8, prior_frames=400.0)
        acq_sharp_dems.append(da_sharp)
        acq_srate_tab[acq] = dets_tr_a[:, grid_idx[1:r_tot, :]].mean(axis=(0, 1)).astype(np.float32)

    edge_meta = classify_edges_for_dynamics(endpts_sp, det_ts, pair_to_data, bdry_to_data)
    tl_m_dw, tl_p_dw, sl_l_dw = calibrate_fold_train_dynamics(pm_sp, dets_tr_u8, anc_tr, grid_idx, data_to_ancs, edge_meta, r_tot)
    del dets_tr_u8, anc_tr, pm_sp

    # Stage 1 & Stage 2 single-matcher baselines across shard [s0:s1] (evaluated later ONLY on test_idx!)
    dets_sub_b8 = dets_mm[s0:s1].copy()
    del dets_mm
    active_sub_mask = active_shot_mask[s0:s1]
    pm_rl_1 = pymatching.Matching.from_detector_error_model(dem_rl, enable_correlations=True)
    pred_stage1_rl_mwpm = (pm_rl_1.decode_batch(dets_sub_b8, bit_packed_shots=True, enable_correlations=True)[:, 0] & 1).astype(np.uint8)
    del pm_rl_1
    pred_stage2_acq_mwpm = np.zeros(n_sub, dtype=np.uint8)
    for acq in range(5):
        lo_g, hi_g = max(s0, acq * 10000), min(s1, (acq + 1) * 10000)
        if hi_g > lo_g:
            pm_a = pymatching.Matching.from_detector_error_model(acq_dems[acq], enable_correlations=True)
            sl_loc = slice(lo_g - s0, hi_g - s0)
            pred_stage2_acq_mwpm[sl_loc] = pm_a.decode_batch(dets_sub_b8[sl_loc], bit_packed_shots=True, enable_correlations=True)[:, 0] & 1
            del pm_a

    # 2. Single-Matcher-in-RAM Proposal Pool (dem_sp + 5 acq_dems + dem_rl + dem_si + 5 acq_sharp_dems + perturbations)
    nb = max(1, min(15, (r_tot + 19) // 20))
    tag_sp = tag_dem_buckets(dem_sp, det_ts, r_tot, nb)
    tag_fixed = [tag_sp] + [
        tag_dem_buckets(ed, det_ts, r_tot, nb) for ed in (acq_dems + [dem_rl, dem_si] + acq_sharp_dems)
    ]
    lines = str(tag_sp).splitlines()
    err_li, p_vals, sufs = [], [], []
    for li, ln in enumerate(lines):
        if ln.startswith("error("):
            rp_i = ln.find(")")
            p_vals.append(float(ln[6:rp_i]))
            err_li.append(li)
            sufs.append(ln[rp_i:])
    p_arr = np.asarray(p_vals, dtype=np.float64)
    odds_b = p_arr / np.maximum(1e-12, 1.0 - p_arr)
    sigs = (0.30, 0.46, 0.62)
    seed_base = 4048100 + fold * 900000 + (0 if basis == "X" else 50000) + r_tot * 131
    n_m = max(len(tag_fixed), m_total)

    def compile_one_matcher(mi: int) -> pymatching.Matching:
        if mi < len(tag_fixed):
            return pymatching.Matching.from_detector_error_model(tag_fixed[mi], enable_correlations=True)
        rng = np.random.default_rng(seed_base + mi * 1009)
        mults = np.exp(rng.normal(0.0, sigs[mi % 3], size=len(p_arr)))
        p_new = np.minimum(0.49, (odds_b * mults) / (1.0 + odds_b * mults))
        nl = lines.copy()
        for ki, li in enumerate(err_li):
            nl[li] = f"error({p_new[ki]:.6g}{sufs[ki]}"
        return pymatching.Matching.from_detector_error_model(stim.DetectorErrorModel("\n".join(nl)), enable_correlations=True)

    # Cache-Local Pass 1: Decode ONLY active_sub_idx with 1 C++ PyMatching graph in RAM at a time!
    active_sub_idx = np.flatnonzero(active_sub_mask)
    dets_act_b8 = dets_sub_b8[active_sub_idx]
    bpreds = []
    for mi in range(n_m):
        pm_m = compile_one_matcher(mi)
        bpreds.append(pm_m.decode_batch(dets_act_b8, bit_packed_shots=True, bit_packed_predictions=True, enable_correlations=True))
        del pm_m
    bstack = np.stack(bpreds, axis=0)
    del bpreds, dets_act_b8
    dis_indices = active_sub_idx[np.flatnonzero(np.any(bstack != bstack[0:1], axis=(0, 2)))]
    del bstack

    dets_dis_u8 = np.unpackbits(dets_sub_b8[dis_indices], axis=1, bitorder="little")[:, :V]
    del dets_sub_b8
    anc_dis = (
        load_ancilla_measurements_firewall(rp, r_tot, s0 + dis_indices)
        if len(dis_indices) > 0
        else np.zeros((0, r_tot, 48), dtype=np.uint8)
    )

    # Cache-Local Pass 2: Keep 1 PyMatching graph hot in CPU L2/SLC cache across all dis_indices!
    n_dis = len(dis_indices)
    all_member_eids: List[List[np.ndarray]] = [[np.empty(0, dtype=np.int64)] * n_m for _ in range(n_dis)]
    if n_dis > 0:
        for mi in range(n_m):
            pm_m = compile_one_matcher(mi)
            for pos in range(n_dis):
                arr = pm_m.decode_to_edges_array(dets_dis_u8[pos], enable_correlations=True)
                if arr.shape[0] > 0:
                    u = np.where(arr[:, 0] < 0, V, arr[:, 0])
                    v = np.where(arr[:, 1] < 0, V, arr[:, 1])
                    all_member_eids[pos][mi] = (np.minimum(u, v) * (V + 1) + np.maximum(u, v)).astype(np.int64)
            del pm_m

    bulk_dis = dets_dis_u8[:, grid_idx[1:r_tot, :]]
    srate_dis_u8 = np.clip(np.rint(bulk_dis.mean(axis=1) * 510.0), 0, 255).astype(np.uint8)

    l0_stabs = np.zeros(48, dtype=np.float32)
    for eid, ob in eobs_sp.items():
        if ob == 1:
            uu, vv = endpts_sp[eid]
            if vv < 0:
                l0_stabs[det_ts[uu, 1]] = 1.0
    in_basis = (grid_idx[0] >= 0).astype(np.float32)

    unambig_flip = pred_stage2_acq_mwpm.copy()
    pred_stage3_spitz_hyper = pred_stage2_acq_mwpm.copy()
    pred_stage4_dyn_hyper = pred_stage2_acq_mwpm.copy()
    shot_ptr = np.zeros(n_sub + 1, dtype=np.int32)
    scalars_list = []
    w16_packed_list = []

    pad_idx_safe = np.where(grid_idx >= 0, grid_idx, V)
    act_mask_full = (grid_idx >= 0).astype(np.uint8)
    anc_valid_full = np.zeros((T_full, 48), dtype=np.uint8)
    anc_valid_full[:r_tot, :] = 1
    t_arange = np.arange(T_full)

    cur_c = 0
    last_s = 0

    for pos, shot_i in enumerate(dis_indices):
        shot_ptr[last_s + 1 : shot_i + 1] = cur_c
        last_s = shot_i
        acq_id = int((s0 + shot_i) // 10000)
        sw_acq = acq_single_w[acq_id]
        ra_vec = acq_srate_tab[acq_id]
        ra_exc = ra_vec - float(ra_vec.mean())

        syn_u8 = dets_dis_u8[pos]
        anc_s = anc_dis[pos]
        sr_vec = srate_dis_u8[pos].astype(np.float32) / 510.0
        sr_exc = sr_vec - float(sr_vec.mean())

        syn_pad = np.append(syn_u8, np.uint8(0))
        s_grid = (syn_pad[pad_idx_safe] * act_mask_full).astype(np.uint8)
        s_toggle = (np.cumsum(s_grid, axis=0) & 1).astype(np.uint8) * act_mask_full
        s_tl = np.zeros_like(s_grid)
        s_tl[1:] = s_grid[1:] & s_grid[:-1]

        cs = np.vstack([np.zeros((1, 48), dtype=np.int32), np.cumsum(s_grid.astype(np.int32), axis=0)])
        s7_nc = (cs[np.minimum(T_full, t_arange + 4)] - cs[np.maximum(0, t_arange - 3)]) - s_grid.astype(np.int32)
        s10 = cs[np.minimum(T_full, t_arange + 6)] - cs[np.maximum(0, t_arange - 4)]
        surr_pers = (cs[np.minimum(T_full, t_arange + 6)] - cs[np.maximum(0, t_arange - 5)] - s_grid.astype(np.int32)).astype(np.float32)

        anc_m1_u8 = np.zeros((T_full, 48), dtype=np.uint8)
        anc_m1_u8[:r_tot] = anc_s
        stuck3_u8 = np.zeros((T_full, 48), dtype=np.uint8)
        if r_tot >= 3:
            stuck3_u8[2:r_tot] = ((anc_s[: r_tot - 2] == 1) & (anc_s[1 : r_tot - 1] == 1) & (anc_s[2:r_tot] == 1)).astype(np.uint8)
        sp_nbr = (s_grid.astype(np.int32) @ adj48_i32.T).astype(np.float32) / deg48_f32[None, :]
        scar_u8 = (uniform_filter1d(sp_nbr, size=5, axis=0, mode="nearest") > 0.22).astype(np.uint8)
        shot_burst = float(syn_u8.mean())

        member_eids = [arr_m.tolist() for arr_m in all_member_eids[pos]]
        all_set = set()
        for el in member_eids:
            all_set.update(el)

        if not all_set:
            unambig_flip[shot_i] = 0
            pred_stage3_spitz_hyper[shot_i] = 0
            pred_stage4_dyn_hyper[shot_i] = 0
            shot_ptr[shot_i + 1] = cur_c
            continue

        elist = list(all_set)
        e2i = {e: i for i, e in enumerate(elist)}
        par = list(range(len(elist)))

        def find(x):
            while par[x] != x:
                par[x] = par[par[x]]
                x = par[x]
            return x

        down = {}
        for i, eid in enumerate(elist):
            uu, vv = endpts_sp.get(eid, (-1, -1))
            for d in (uu, vv):
                if d >= 0:
                    if d in down:
                        ra, rb = find(i), find(down[d])
                        if ra != rb:
                            par[ra] = rb
                    else:
                        down[d] = i
            if eid in adj_sp:
                for eid2, _ in adj_sp[eid]:
                    j = e2i.get(eid2)
                    if j is not None:
                        ra, rb = find(i), find(j)
                        if ra != rb:
                            par[ra] = rb

        cm = defaultdict(lambda: [[] for _ in range(n_m)])
        for m, el in enumerate(member_eids):
            for eid in el:
                cm[find(e2i[eid])][m].append(eid)

        dw_map = {
            eid: fast_edge_dw_nc(eid, edge_meta, s_grid, s7_nc, s10, anc_s, data_to_ancs, tl_m_dw, tl_p_dw, sl_l_dw, r_tot)
            for eid in elist
        }

        u_flip, st_flip, dy_flip = 0, 0, 0
        for _, mlists in cm.items():
            uniq = {}
            mvotes = np.zeros(n_m, dtype=np.uint8)
            for mi, el in enumerate(mlists):
                t = tuple(sorted(el))
                ob = uniq.get(t)
                if ob is None:
                    ob = 0
                    for eid in t:
                        ob ^= eobs_sp.get(eid, 0)
                    uniq[t] = ob
                mvotes[mi] = ob
            if len(set(uniq.values())) == 1:
                ob_u = int(mvotes[0])
                u_flip ^= ob_u
                st_flip ^= ob_u
                dy_flip ^= ob_u
                continue

            cand_stats = []
            best0, best1 = None, None
            u0_cnt, u1_cnt = 0, 0
            for t, ob in uniq.items():
                e2g_sp = 0.0
                e2g_acq = 0.0
                dws = 0.0
                s_leak = 0.0
                for eid in t:
                    e2g_sp += single_w_sp.get(eid, 11.5)
                    e2g_acq += sw_acq.get(eid, single_w_sp.get(eid, 11.5))
                    dws += dw_map.get(eid, 0.0)
                    uu, vv = endpts_sp[eid]
                    pu = float(surr_pers[det_ts[uu, 0], det_ts[uu, 1]])
                    ploc = 0.5 * (pu + float(surr_pers[det_ts[vv, 0], det_ts[vv, 1]])) if vv >= 0 else pu
                    if ploc > 1.5:
                        s_leak += ploc - 1.5
                eset = set(t)
                cy = []
                for e1 in t:
                    if e1 in adj_sp:
                        for e2, sav in adj_sp[e1]:
                            if e1 < e2 and e2 in eset:
                                cy.append((sav, e1, e2))
                sy = 0.0
                yu = set()
                if cy:
                    cy.sort(reverse=True)
                    for sav, e1, e2 in cy:
                        if e1 not in yu and e2 not in yu:
                            yu.add(e1)
                            yu.add(e2)
                            sy += sav
                eh_sp = e2g_sp - sy
                eh_acq = e2g_acq - sy
                cand_stats.append((ob, eh_sp, eh_acq, dws, s_leak))
                rec = (eh_acq, t, e2g_sp, sy, dws, s_leak, yu)
                if ob == 0:
                    u0_cnt += 1
                    if best0 is None or eh_acq < best0[0]:
                        best0 = rec
                else:
                    u1_cnt += 1
                    if best1 is None or eh_acq < best1[0]:
                        best1 = rec

            def calc_ll_mode(bv: float, use_acq: bool = False, w_dw: float = 0.0, w_lk: float = 0.0) -> float:
                ens = [bv * ((eha if use_acq else ehs) + w_dw * dws - w_lk * slk) for _, ehs, eha, dws, slk in cand_stats]
                emin = min(ens)
                z0 = sum(math.exp(-(en - emin)) for en, (ob, _, _, _, _) in zip(ens, cand_stats) if ob == 0)
                z1 = sum(math.exp(-(en - emin)) for en, (ob, _, _, _, _) in zip(ens, cand_stats) if ob == 1)
                return math.log(max(1e-15, z1) / max(1e-15, z0))

            ll_sp05 = calc_ll_mode(0.50, False)
            ll_sp065 = calc_ll_mode(0.65, False)
            ll_sp10 = calc_ll_mode(1.00, False)
            ll_acq065 = calc_ll_mode(0.65, True)
            ll_dyn065 = calc_ll_mode(0.65, True, w_dw=0.65)
            ll_leak = calc_ll_mode(0.60, True, w_dw=0.50, w_lk=0.25)

            if ll_acq065 > 0.0:
                st_flip ^= 1
            if ll_dyn065 > 0.0:
                dy_flip ^= 1

            # Build 16-channel (16, 48) space-time seam + transmon tensor AND 48 contrastive physics scalars!
            cdets = set()
            for t in uniq.keys():
                for eid in t:
                    uu, vv = endpts_sp[eid]
                    cdets.add(uu)
                    if vv >= 0:
                        cdets.add(vv)
            cd_arr = np.fromiter(cdets, dtype=np.int32)
            ts_c, ss_c = det_ts[cd_arr, 0], det_ts[cd_arr, 1]
            tmin, tmax = int(ts_c.min()), int(ts_c.max())
            t_center = (tmin + tmax) // 2
            t0_w = max(0, min(T_full - 16, t_center - 7)) if T_full >= 16 else 0
            w_len = min(16, T_full - t0_w)

            ch = np.zeros((16, 16, 48), dtype=np.uint8)
            ch[0, :w_len] = s_grid[t0_w : t0_w + w_len]
            ch[1, :w_len] = act_mask_full[t0_w : t0_w + w_len]
            ch[2, :w_len] = s_toggle[t0_w : t0_w + w_len]
            ch[3, :w_len] = s_tl[t0_w : t0_w + w_len]
            in_w = (ts_c >= t0_w) & (ts_c < t0_w + 16)
            ch[4, ts_c[in_w] - t0_w, ss_c[in_w]] = 1

            for base_ch, cand_t, y_set in ((5, best0[1], best0[6]), (8, best1[1], best1[6])):
                for eid in cand_t:
                    uu, vv = endpts_sp[eid]
                    tu, su = int(det_ts[uu, 0]) - t0_w, int(det_ts[uu, 1])
                    isy = eid in y_set
                    if vv < 0:
                        if 0 <= tu < 16:
                            ch[base_ch, tu, su] = 1
                            if isy:
                                ch[base_ch + 2, tu, su] = 1
                    else:
                        tv, sv = int(det_ts[vv, 0]) - t0_w, int(det_ts[vv, 1])
                        if 0 <= tu < 16:
                            ch[base_ch + 1, tu, su] = 1
                            if isy:
                                ch[base_ch + 2, tu, su] = 1
                        if 0 <= tv < 16:
                            ch[base_ch + 1, tv, sv] = 1
                            if isy:
                                ch[base_ch + 2, tv, sv] = 1

            for eid in set(best0[1]) ^ set(best1[1]):
                uu, vv = endpts_sp[eid]
                tu, su = int(det_ts[uu, 0]) - t0_w, int(det_ts[uu, 1])
                if 0 <= tu < 16:
                    ch[11, tu, su] = 1
                if vv >= 0:
                    tv, sv = int(det_ts[vv, 0]) - t0_w, int(det_ts[vv, 1])
                    if 0 <= tv < 16:
                        ch[11, tv, sv] = 1

            ch[12, :w_len] = anc_m1_u8[t0_w : t0_w + w_len]
            ch[13, :w_len] = anc_valid_full[t0_w : t0_w + w_len]
            ch[14, :w_len] = stuck3_u8[t0_w : t0_w + w_len]
            ch[15, :w_len] = scar_u8[t0_w : t0_w + w_len]
            w16_packed_list.append(np.packbits(ch.reshape(16, 768), axis=1, bitorder="little"))

            ch_f = ch.astype(np.float32)
            m0_tot = ch_f[5] + ch_f[6]
            m1_tot = ch_f[8] + ch_f[9]
            dm = m1_tot - m0_tot
            dm_s, m0_s, m1_s = dm.sum(axis=0), m0_tot.sum(axis=0), m1_tot.sum(axis=0)
            w_am1 = ch_f[12] * ch_f[13]
            w_av = ch_f[13]
            w_st3 = ch_f[14]
            w_scr = ch_f[15]

            sc = np.array(
                [
                    # Indices 0..39: Syndrome / DEM / Contrastive TLS & Scar features (0 ancilla readout channels!)
                    ll_sp05,
                    ll_sp065,
                    ll_sp10,
                    ll_acq065,
                    best0[0] - best1[0],
                    best0[2] - best1[2],
                    best1[5] - best0[5],
                    float(mvotes.mean()),
                    float(mvotes[0]),
                    float(mvotes[6] if n_m > 6 else mvotes[0]),
                    float(mvotes[1 + acq_id] if n_m > 1 + acq_id else mvotes[0]),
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
                    float((dm_s * sr_vec).sum()),
                    float((dm_s * sr_exc).sum()),
                    float((m1_s * sr_exc).max() - (m0_s * sr_exc).max()),
                    float((dm_s * ra_vec).sum()),
                    float((dm_s * ra_exc).sum()),
                    float((m1_s * ra_exc).max() - (m0_s * ra_exc).max()),
                    float(((sr_vec - ra_vec) * dm_s).sum()),
                    float((dm * w_scr).sum()),
                    float((m1_tot * w_scr).sum()),
                    float((m0_tot * w_scr).sum()),
                    float((dm * ch_f[3]).sum()),
                    float(((ch_f[10] - ch_f[7]) * w_scr).sum()),
                    float(((ch_f[8] - ch_f[5]) * l0_stabs[None, :]).sum()),
                    float((dm_s * in_basis).sum()),
                    float((dm_s * (1.0 - in_basis)).sum()),
                    float((ch_f[11] * w_scr).sum()),
                    ll_sp05 - ll_sp10,
                    # Indices 40..47: Non-destructive ancilla m_{t,s} / m=111 stuck-`|2>` / dynamic ancilla features!
                    ll_dyn065,
                    ll_leak,
                    best0[4] - best1[4],  # d_dw_nc (positive => Cand1 has more negative dynamic discount!)
                    float((dm * w_st3).sum()),
                    float((dm * w_am1).sum()),
                    float((dm * (w_av - w_am1)).sum()),
                    float((ch_f[11] * w_st3).sum()),
                    ll_dyn065 - ll_acq065,
                ],
                dtype=np.float32,
            )
            scalars_list.append(np.clip(np.nan_to_num(sc, nan=0.0, posinf=30.0, neginf=-30.0), -50.0, 50.0))
            cur_c += 1

        unambig_flip[shot_i] = u_flip
        pred_stage3_spitz_hyper[shot_i] = st_flip
        pred_stage4_dyn_hyper[shot_i] = dy_flip
        shot_ptr[shot_i + 1] = cur_c

    shot_ptr[last_s + 1 : n_sub + 1] = cur_c
    X_sc = np.stack(scalars_list, axis=0) if cur_c > 0 else np.zeros((0, 48), dtype=np.float32)
    W_pk = np.stack(w16_packed_list, axis=0) if cur_c > 0 else np.zeros((0, 16, 96), dtype=np.uint8)
    dt = time.perf_counter() - t0
    if n_sub == 50000:
        print(f"  [CV-fold{fold}] {basis}/{rn:4s} done in {dt:5.1f}s | dis={len(dis_indices):5d}/50000 | clusters={cur_c:6d}", flush=True)
        return basis, r_tot, pred_stage1_rl_mwpm, pred_stage2_acq_mwpm, pred_stage3_spitz_hyper, pred_stage4_dyn_hyper, unambig_flip, shot_ptr, X_sc, W_pk
    print(f"  [CV-fold{fold}-shard] {basis}/{rn:4s} [{s0:5d}:{s1:5d}] done in {dt:5.1f}s | dis={len(dis_indices):4d}/{n_sub} | clusters={cur_c:5d}", flush=True)
    return basis, r_tot, s0, s1, pred_stage1_rl_mwpm, pred_stage2_acq_mwpm, pred_stage3_spitz_hyper, pred_stage4_dyn_hyper, unambig_flip, shot_ptr, X_sc, W_pk


class SeamConvGraphParityNet(nn.Module):
    """
    2D Spatial-Graph + Temporal ConvResNet + Contrastive Scalar Gate on L4 GPU,
    trained end-to-end with Exact Differentiable GF(2) Shot-Parity Loss!
    """
    def __init__(self, adj48: np.ndarray, geom3: np.ndarray, n_ch: int, n_sc: int, width: int = 48):
        super().__init__()
        self.register_buffer("adj", torch.from_numpy(adj48.astype(np.float32)))  # (48, 48)
        self.register_buffer("geom", torch.from_numpy(geom3.astype(np.float32)))  # (3, 48)
        self.in_proj = nn.Conv1d((n_ch + 3) * 2, width, kernel_size=1)
        # Temporal 1D convolutions across the 16 rounds per stabilizer + spatial graph mixing!
        self.tconv1 = nn.Conv2d(width, width, kernel_size=(3, 1), padding=(1, 0))
        self.tconv2 = nn.Conv2d(width, width, kernel_size=(3, 1), padding=(1, 0))
        self.gproj1 = nn.Conv2d(width * 2, width, kernel_size=1)
        self.gproj2 = nn.Conv2d(width * 2, width, kernel_size=1)
        self.norm1 = nn.GroupNorm(8, width)
        self.norm2 = nn.GroupNorm(8, width)

        self.sc_lin = nn.Linear(n_sc, 1)
        nn.init.zeros_(self.sc_lin.weight)
        nn.init.zeros_(self.sc_lin.bias)
        self.head = nn.Sequential(
            nn.Linear(width * 2 + n_sc, 96),
            nn.SiLU(),
            nn.Dropout(0.18),
            nn.Linear(96, 48),
            nn.SiLU(),
            nn.Linear(48, 1),
        )
        nn.init.zeros_(self.head[-1].weight)
        nn.init.zeros_(self.head[-1].bias)

    def forward(self, ch_tensor: torch.Tensor, x_sc: torch.Tensor, base_ll: torch.Tensor) -> torch.Tensor:
        # ch_tensor: (B, C, 16, 48) float32/bfloat16
        B, C, T, S = ch_tensor.shape
        g_exp = self.geom.unsqueeze(0).unsqueeze(2).expand(B, 3, T, S)
        x = torch.cat([ch_tensor, g_exp], dim=1)  # (B, C+3, 16, 48)
        x_nbr = torch.einsum("bcts,sr->bctr", x, self.adj)
        x_bt = torch.cat([x, x_nbr], dim=1).permute(0, 2, 1, 3).reshape(B * T, (C + 3) * 2, S)
        h = nn.functional.silu(self.in_proj(x_bt)).reshape(B, T, -1, S).permute(0, 2, 1, 3)  # (B, W, 16, 48)

        # Residual Spatial-Graph + Temporal Block 1
        ht = nn.functional.silu(self.tconv1(h))
        hg = torch.einsum("bwts,sr->bwtr", ht, self.adj)
        h = self.norm1(h + self.gproj1(torch.cat([ht, hg], dim=1)))

        # Residual Spatial-Graph + Temporal Block 2
        ht2 = nn.functional.silu(self.tconv2(h))
        hg2 = torch.einsum("bwts,sr->bwtr", ht2, self.adj)
        h = self.norm2(h + self.gproj2(torch.cat([ht2, hg2], dim=1)))

        # Pool strictly weighted by symmetric-difference / cluster mask + global max pool!
        sym_mask = ch_tensor[:, 11:12] + 0.15 * ch_tensor[:, 4:5]  # (B, 1, 16, 48)
        w_sum = sym_mask.sum(dim=(2, 3)).clamp(min=1.0)
        p_att = (h * sym_mask).sum(dim=(2, 3)) / w_sum
        p_max = h.amax(dim=(2, 3))
        z_cat = torch.cat([p_att, p_max, x_sc], dim=1)
        return base_ll + self.sc_lin(x_sc).squeeze(-1) + 0.5 * self.head(z_cat).squeeze(-1)


def subset_ptr_and_clusters(ptr_full: np.ndarray, shot_idx: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    """Extract contiguous local shot_ptr and flat cluster index array strictly for `shot_idx`."""
    new_ptr = np.zeros(len(shot_idx) + 1, dtype=np.int32)
    c_list = []
    for loc_i, si in enumerate(shot_idx):
        c0, c1 = int(ptr_full[si]), int(ptr_full[si + 1])
        if c1 > c0:
            c_list.extend(range(c0, c1))
        new_ptr[loc_i + 1] = len(c_list)
    return new_ptr, np.asarray(c_list, dtype=np.int32)


def unpack_w16_slice(w16_pk: np.ndarray, use_ancilla: bool) -> np.ndarray:
    if len(w16_pk) == 0:
        return np.zeros((0, 16 if use_ancilla else 12, 16, 48), dtype=np.uint8)
    n_ch = 16 if use_ancilla else 12
    return np.unpackbits(w16_pk[:, :n_ch, :], axis=2, bitorder="little")[:, :, :768].reshape(len(w16_pk), n_ch, 16, 48)


def train_and_predict_basis_models(
    basis: str,
    fold: int,
    d7_root: pathlib.Path,
    run_data: Dict[int, tuple],
    device: torch.device,
    use_ancilla: bool,
    seeds: Sequence[int] = (101, 202, 303),
):
    """
    Strictly trains on `Fold-Train + r13`, selects blend & temperature on `Fold-Val`,
    and predicts `Fold-Test` ONCE (`ZERO` test-fold labels ever loaded!).
    """
    tr_idx, va_idx, te_idx = get_fold_split_indices(fold)
    sc_cols = list(range(48)) if use_ancilla else list(range(40))
    base_ll_col = 40 if use_ancilla else 3  # ll_dyn065 vs ll_acq065
    n_ch = 16 if use_ancilla else 12

    # Geometry tensors for SeamConvGraphParityNet
    circ10 = stim.Circuit.from_file(d7_root / basis / "r10" / "circuit_ideal.stim")
    g10, dt10, anc_xy = exact_detector_grid_map(circ10, 10)
    dist_l1 = np.abs(anc_xy[:, None, 0] - anc_xy[None, :, 0]) + np.abs(anc_xy[:, None, 1] - anc_xy[None, :, 1])
    adj48_i32 = ((dist_l1 > 0.1) & (dist_l1 <= 2.1)).astype(np.int32)
    deg48_f32 = np.maximum(1.0, adj48_i32.sum(axis=1)).astype(np.float32)
    adj48 = adj48_i32.astype(np.float32) / deg48_f32[:, None]
    xy_norm = (anc_xy - anc_xy.mean(axis=0, keepdims=True)) / np.maximum(1.0, anc_xy.std(axis=0, keepdims=True))
    geom3 = np.vstack([xy_norm[:, 0], xy_norm[:, 1], (g10[0] >= 0).astype(np.float32)])  # (3, 48)

    # Assemble Fold-Train (+ r13) and Fold-Val blocks; load labels ONLY for r13, tr_idx, and va_idx!
    tr_blocks = []  # (X_sub, W_pk_sub, base_ll, uf_sub, y_sub, ptr_loc, r_val)
    va_blocks = {}  # r -> (X_sub, W_pk_sub, base_ll, uf_sub, y_sub, ptr_loc)
    te_blocks = {}  # r -> (X_sub, W_pk_sub, base_ll, uf_sub, ptr_loc)  <-- NO y_sub!

    # Unscored r13 (all 50,000 shots allowed in both folds)
    _, _, _, _, _, _, uf13, pt13, X13_all, W13_all = run_data[13]
    y13 = np.fromfile(d7_root / basis / "r13" / "obs_flips_actual.b8", dtype=np.uint8) & 1
    tr_blocks.append((X13_all[:, sc_cols], W13_all, X13_all[:, base_ll_col], uf13, y13, pt13, 13))

    for r in SCORED_ROUNDS:
        _, _, _, _, _, _, uf_r, pt_r, X_r, W_r = run_data[r]
        tr_cl_r = get_fold_train_cluster_indices(fold, r)
        y_full_file = np.fromfile(d7_root / basis / rdir(r) / "obs_flips_actual.b8", dtype=np.uint8) & 1
        # Immediately slice ONLY tr_cl_r and va_idx; discard y_full_file so test labels are never stored!
        y_tr = y_full_file[tr_cl_r].copy()
        y_va = y_full_file[va_idx].copy()
        del y_full_file

        pt_tr, c_tr = subset_ptr_and_clusters(pt_r, tr_cl_r)
        pt_va, c_va = subset_ptr_and_clusters(pt_r, va_idx)
        pt_te, c_te = subset_ptr_and_clusters(pt_r, te_idx)

        tr_blocks.append((X_r[c_tr][:, sc_cols], W_r[c_tr], X_r[c_tr, base_ll_col], uf_r[tr_cl_r], y_tr, pt_tr, r))
        va_blocks[r] = (X_r[c_va][:, sc_cols], W_r[c_va], X_r[c_va, base_ll_col], uf_r[va_idx], y_va, pt_va)
        te_blocks[r] = (X_r[c_te][:, sc_cols], W_r[c_te], X_r[c_te, base_ll_col], uf_r[te_idx], pt_te)

    # Concatenate all Fold-Train clusters for fast GPU parity training & Gallager-EM HistGBT!
    X_tr_all = np.concatenate([b[0] for b in tr_blocks if len(b[0])], axis=0)
    W_tr_pk = np.concatenate([b[1] for b in tr_blocks if len(b[1])], axis=0)
    ll_tr_all = np.concatenate([b[2] for b in tr_blocks if len(b[2])], axis=0)
    mu_sc = X_tr_all.mean(axis=0, keepdims=True)
    sd_sc = np.maximum(1e-4, X_tr_all.std(axis=0, keepdims=True))
    Xn_tr_all = (X_tr_all - mu_sc) / sd_sc

    # Build shot-level parity index matrix (N_active_shots, max_nc=24) + nc==1 subset
    max_nc = 24
    slots_list, deltas_list, gspins_list = [], [], []
    nc1_c_idxs, nc1_y = [], []
    c_off = 0
    for Xb, _, _, ufb, yb, ptb, rv in tr_blocks:
        if len(Xb) == 0:
            continue
        ncs = np.diff(ptb)
        s0 = np.flatnonzero(ncs == 0)
        gam = min(0.44, max(1e-4, float(np.mean(ufb[s0] ^ yb[s0])) if len(s0) > 40 else 0.005 * (rv / 10.0)))
        gs = 1.0 - 2.0 * gam

        s1 = np.flatnonzero(ncs == 1)
        if len(s1):
            nc1_c_idxs.append(ptb[s1] + c_off)
            nc1_y.append((ufb[s1] ^ yb[s1]).astype(np.int32))

        act_s = np.flatnonzero((ncs >= 1) & (ncs <= max_nc))
        sl = np.full((len(act_s), max_nc), -1, dtype=np.int64)
        for i, si in enumerate(act_s):
            c0, c1 = int(ptb[si]), int(ptb[si + 1])
            sl[i, : c1 - c0] = np.arange(c0 + c_off, c1 + c_off)
        slots_list.append(sl)
        deltas_list.append((ufb[act_s] ^ yb[act_s]).astype(np.float32))
        gspins_list.append(np.full(len(act_s), gs, dtype=np.float32))
        c_off += len(Xb)

    slots_all = np.concatenate(slots_list, axis=0)
    deltas_all = np.concatenate(deltas_list, axis=0)
    gspins_all = np.concatenate(gspins_list, axis=0)
    nc1_c = np.concatenate(nc1_c_idxs, axis=0)
    nc1_y_arr = np.concatenate(nc1_y, axis=0)

    def eval_conv_logits(net: nn.Module, X_raw: np.ndarray, W_pk: np.ndarray, b_ll: np.ndarray) -> np.ndarray:
        if len(X_raw) == 0:
            return np.zeros(0, dtype=np.float32)
        net.eval()
        out_lg = np.zeros(len(X_raw), dtype=np.float32)
        xn = (X_raw - mu_sc) / sd_sc
        with torch.no_grad():
            for s0 in range(0, len(X_raw), 4096):
                s1 = min(len(X_raw), s0 + 4096)
                ch_b = torch.from_numpy(unpack_w16_slice(W_pk[s0:s1], use_ancilla)).to(device=device, dtype=torch.float32)
                xs_b = torch.from_numpy(xn[s0:s1]).to(device=device, dtype=torch.float32)
                ll_b = torch.from_numpy(b_ll[s0:s1]).to(device=device, dtype=torch.float32)
                with torch.amp.autocast(device_type=device.type, enabled=(device.type == "cuda"), dtype=torch.bfloat16):
                    lg = net(ch_b, xs_b, ll_b)
                out_lg[s0:s1] = lg.float().cpu().numpy()
        return out_lg

    def score_val_eps(logits_by_r: Dict[int, np.ndarray]) -> float:
        errs = []
        for r in SCORED_ROUNDS:
            _, _, _, ufv, yv, ptv = va_blocks[r]
            out = ufv.copy()
            fl = (logits_by_r[r] > 0.0).astype(np.uint8)
            for si in range(len(ufv)):
                c0, c1 = int(ptv[si]), int(ptv[si + 1])
                if c1 > c0 and (int(fl[c0:c1].sum()) & 1):
                    out[si] ^= 1
            errs.append(int(np.sum(out != yv)))
        return fit_basis_eps(SCORED_ROUNDS, errs, [5000] * 13, weighted=True)["eps"]

    seed_te_preds = {}
    va_ens_logits = {r: np.zeros(len(va_blocks[r][0]), dtype=np.float64) for r in SCORED_ROUNDS}
    te_ens_logits = {r: np.zeros(len(te_blocks[r][0]), dtype=np.float64) for r in SCORED_ROUNDS}

    slt_cpu = torch.from_numpy(slots_all)
    yt_t = torch.from_numpy(deltas_all).to(device)
    gst_t = torch.from_numpy(gspins_all).to(device)
    W_tr_u8 = unpack_w16_slice(W_tr_pk, use_ancilla)  # Pre-unpacked once (~0.7 GB uint8 in RAM -> 8x faster epochs!)

    for sd in seeds:
        t_sd = time.perf_counter()
        torch.manual_seed(sd)
        np.random.seed(sd)

        # --- Family A: 2D Spatial-Graph + Temporal SeamConvGraphParityNet on GPU ---
        net = SeamConvGraphParityNet(adj48, geom3, n_ch=n_ch, n_sc=len(sc_cols), width=48).to(device)
        opt = torch.optim.AdamW(net.parameters(), lr=2.5e-3, weight_decay=3e-2)
        sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=16)

        best_va_eps = 1.0
        best_state = None
        N_shots_tr = len(deltas_all)
        bs = 2048
        for ep in range(16):
            net.train()
            perm_cpu = torch.randperm(N_shots_tr)
            perm_dev = perm_cpu.to(device)
            for i0 in range(0, N_shots_tr, bs):
                idx_cpu = perm_cpu[i0 : i0 + bs]
                idx_dev = perm_dev[i0 : i0 + bs]
                b_sl_cpu = slt_cpu[idx_cpu]
                valid_cpu = b_sl_cpu >= 0
                u_c, inv_cpu = torch.unique(b_sl_cpu.clamp(min=0)[valid_cpu], return_inverse=True)
                u_np = u_c.numpy()
                ch_u = torch.from_numpy(W_tr_u8[u_np]).to(device=device, dtype=torch.float32)
                xs_u = torch.from_numpy(Xn_tr_all[u_np]).to(device=device, dtype=torch.float32)
                ll_u = torch.from_numpy(ll_tr_all[u_np]).to(device=device, dtype=torch.float32)

                with torch.amp.autocast(device_type=device.type, enabled=(device.type == "cuda"), dtype=torch.bfloat16):
                    lg_u = net(ch_u, xs_u, ll_u).float()
                m_u = -torch.tanh(0.5 * lg_u)
                m_mat = torch.ones((len(idx_cpu), max_nc), device=device, dtype=torch.float32)
                m_mat[valid_cpu.to(device)] = m_u[inv_cpu.to(device)]
                p1_s = torch.clamp(0.5 * (1.0 - gst_t[idx_dev] * torch.prod(m_mat, dim=1)), 1e-6, 1.0 - 1e-6)
                loss = nn.functional.binary_cross_entropy(p1_s, yt_t[idx_dev])
                opt.zero_grad()
                loss.backward()
                torch.nn.utils.clip_grad_norm_(net.parameters(), 2.0)
                opt.step()
            sched.step()

            if ep in (7, 11, 15):
                va_lg_ep = {r: eval_conv_logits(net, va_blocks[r][0], va_blocks[r][1], va_blocks[r][2]) for r in SCORED_ROUNDS}
                ve = score_val_eps(va_lg_ep)
                if ve < best_va_eps:
                    best_va_eps = ve
                    best_state = {k: v.detach().cpu().clone() for k, v in net.state_dict().items()}

        if best_state is not None:
            net.load_state_dict(best_state)

        # --- Family B: Gallager Exact Parity-Check EM HistGBT (Round 1 nc==1 -> Round 2 & 3 EM across all clusters) ---
        gbt1 = HistGradientBoostingClassifier(
            max_iter=260, max_depth=6, learning_rate=0.04, min_samples_leaf=70, l2_regularization=5.0, random_state=sd
        ).fit(X_tr_all[nc1_c], nc1_y_arr)

        # Initialize EM prior from 50/50 blend of SeamConvNet + gbt1!
        lg_tr_conv = eval_conv_logits(net, X_tr_all, W_tr_pk, ll_tr_all)
        p_conv_tr = 1.0 / (1.0 + np.exp(-np.clip(lg_tr_conv, -25.0, 25.0)))
        p_cur = np.clip(0.55 * p_conv_tr + 0.45 * gbt1.predict_proba(X_tr_all)[:, 1], 1e-4, 1.0 - 1e-4)

        reg_em = None
        for em_i in range(2):
            m_c = 1.0 - 2.0 * p_cur
            q_all = np.zeros_like(p_cur)
            w_all = np.zeros_like(p_cur)
            c_off2 = 0
            for Xb, _, _, ufb, yb, ptb, rv in tr_blocks:
                if len(Xb) == 0:
                    continue
                ncs = np.diff(ptb)
                s0 = np.flatnonzero(ncs == 0)
                gam = min(0.44, max(1e-4, float(np.mean(ufb[s0] ^ yb[s0])) if len(s0) > 40 else 0.005 * (rv / 10.0)))
                gs = 1.0 - 2.0 * gam
                for si in np.flatnonzero(ncs >= 1):
                    c0, c1 = int(ptb[si]) + c_off2, int(ptb[si + 1]) + c_off2
                    sgn = -1.0 if int(ufb[si] ^ yb[si]) == 1 else 1.0
                    ms, ps = m_c[c0:c1], p_cur[c0:c1]
                    mall = float(np.prod(ms))
                    den = max(1e-6, 1.0 + sgn * gs * mall)
                    for j in range(c1 - c0):
                        mex = float(np.prod(np.delete(ms, j))) if (c1 - c0) > 1 else 1.0
                        q_all[c0 + j] = min(1.0, max(0.0, ps[j] * (1.0 - sgn * gs * mex) / den))
                        w_all[c0 + j] = 1.0 if (c1 - c0) == 1 else max(0.12, abs(gs * mex))
                c_off2 += len(Xb)
            reg_em = HistGradientBoostingRegressor(
                max_iter=280, max_depth=6, learning_rate=0.04, min_samples_leaf=80, l2_regularization=5.0, random_state=sd + 500 + em_i
            ).fit(X_tr_all, q_all, sample_weight=w_all)
            p_cur = np.clip(0.45 * p_cur + 0.55 * reg_em.predict(X_tr_all), 1e-4, 1.0 - 1e-4)

        # Select optimal convex blend weight w_conv in {0.35, 0.50, 0.65, 0.80} STRICTLY on Fold-Val!
        va_conv = {r: eval_conv_logits(net, va_blocks[r][0], va_blocks[r][1], va_blocks[r][2]) for r in SCORED_ROUNDS}
        va_gbt_lg = {}
        for r in SCORED_ROUNDS:
            Xv = va_blocks[r][0]
            if len(Xv):
                pg = np.clip(0.4 * gbt1.predict_proba(Xv)[:, 1] + 0.6 * np.clip(reg_em.predict(Xv), 0.0, 1.0), 1e-5, 1.0 - 1e-5)
                va_gbt_lg[r] = np.log(pg / (1.0 - pg))
            else:
                va_gbt_lg[r] = np.zeros(0, dtype=np.float32)

        best_w, best_blend_ve = 0.60, 1.0
        for wc in (0.0, 0.35, 0.50, 0.65, 0.80, 1.0):
            cand = {r: wc * va_conv[r] + (1.0 - wc) * va_gbt_lg[r] for r in SCORED_ROUNDS}
            ve = score_val_eps(cand)
            if ve < best_blend_ve:
                best_blend_ve = ve
                best_w = wc

        print(
            f"  [train-fold{fold}] basis={basis} anc={use_ancilla} seed={sd} ({time.perf_counter()-t_sd:.1f}s) | "
            f"val_conv={best_va_eps*1e3:.4f}e-3 -> val_blend(w={best_w:.2f})={best_blend_ve*1e3:.4f}e-3",
            flush=True,
        )

        # Decode Fold-Test ONCE for this seed!
        seed_te_preds[sd] = {}
        for r in SCORED_ROUNDS:
            va_ens_logits[r] += best_w * va_conv[r] + (1.0 - best_w) * va_gbt_lg[r]
            Xte, Wte, llte, ufte, ptte = te_blocks[r]
            lg_te_c = eval_conv_logits(net, Xte, Wte, llte)
            if len(Xte):
                pg_te = np.clip(0.4 * gbt1.predict_proba(Xte)[:, 1] + 0.6 * np.clip(reg_em.predict(Xte), 0.0, 1.0), 1e-5, 1.0 - 1e-5)
                lg_te_g = np.log(pg_te / (1.0 - pg_te))
            else:
                lg_te_g = np.zeros(0, dtype=np.float32)
            lg_te = best_w * lg_te_c + (1.0 - best_w) * lg_te_g
            te_ens_logits[r] += lg_te

            out_sd = ufte.copy()
            fl_sd = (lg_te > 0.0).astype(np.uint8)
            for si in range(len(ufte)):
                c0, c1 = int(ptte[si]), int(ptte[si + 1])
                if c1 > c0 and (int(fl_sd[c0:c1].sum()) & 1):
                    out_sd[si] ^= 1
            seed_te_preds[sd][r] = out_sd

    va_ens_eps = score_val_eps({r: va_ens_logits[r] / len(seeds) for r in SCORED_ROUNDS})
    print(f"  [train-fold{fold}] basis={basis} anc={use_ancilla} 3-SEED VAL ENSEMBLE eps_{basis} = {va_ens_eps*1e3:.4f}e-3", flush=True)

    ens_te_preds = {}
    for r in SCORED_ROUNDS:
        _, _, _, ufte, ptte = te_blocks[r]
        out_e = ufte.copy()
        fl_e = ((te_ens_logits[r] / len(seeds)) > 0.0).astype(np.uint8)
        for si in range(len(ufte)):
            c0, c1 = int(ptte[si]), int(ptte[si + 1])
            if c1 > c0 and (int(fl_e[c0:c1].sum()) & 1):
                out_e[si] ^= 1
        ens_te_preds[r] = out_e

    return seed_te_preds, ens_te_preds, float(va_ens_eps)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fold", type=int, required=True, choices=[0, 1])
    ap.add_argument("--d7-root", type=pathlib.Path, default=pathlib.Path("/content/d7_at_q6_7"))
    ap.add_argument("--out-tar", type=pathlib.Path, default=None)
    ap.add_argument("--m-pool", type=int, default=36)
    ap.add_argument("--workers", type=int, default=min(12, os.cpu_count() or 8))
    args = ap.parse_args()
    if sys.platform == "darwin":
        thermal_cap = int(os.environ.get("WILLOW_LOCAL_MAX_WORKERS", "6"))
        args.workers = min(args.workers, thermal_cap)
        os.environ.setdefault("OMP_NUM_THREADS", str(thermal_cap))

    out_tar = args.out_tar or pathlib.Path(f"/content/cv_fold{args.fold}_h3_results.tar.gz")
    t_start = time.perf_counter()
    if torch.cuda.is_available():
        device = torch.device("cuda")
    elif hasattr(torch.backends, "mps") and torch.backends.mps.is_available():
        device = torch.device("mps")
    else:
        device = torch.device("cpu")
    print(f"=== Willow d=7 Strict CV Fold {args.fold} | device={device} | workers={args.workers} | M={args.m_pool} ===", flush=True)

    ensure_d7_dataset(args.d7_root)
    tr_idx, va_idx, te_idx = get_fold_split_indices(args.fold)

    # 1. Extract label-blind Fold-Train Spitz+Acq5+Dynamic clusters across 42 interleaved low-RAM low-RAM shards!
    all_r_desc = sorted((13,) + SCORED_ROUNDS, reverse=True)
    hi_r, lo_r = all_r_desc[:7], all_r_desc[7:]  # [250..130] interleaved with [110..10]
    interleaved_r = []
    for rh, rl in zip(hi_r, lo_r):
        interleaved_r.extend([rh, rl])
    tasks = []
    for r in interleaved_r:
        sh_sz = 25000 if r >= 130 else 50000
        for b in BASES:
            for s0 in range(0, 50000, sh_sz):
                tasks.append((str(args.d7_root), b, r, args.fold, args.m_pool, s0, s0 + sh_sz))
    print(
        f"[step 1] Running single-matcher low-RAM M={args.m_pool} CV Fold {args.fold} extraction across {len(tasks)} shards...",
        flush=True,
    )
    shards_by_run: Dict[Tuple[str, int], List[tuple]] = defaultdict(list)
    with ProcessPoolExecutor(max_workers=args.workers) as ex:
        futs = [ex.submit(extract_cv_fold_run, t) for t in tasks]
        for fut in as_completed(futs):
            res = fut.result()
            if len(res) == 10:
                shards_by_run[(res[0], res[1])].append((0, 50000) + res[2:])
            else:
                shards_by_run[(res[0], res[1])].append(res[2:])

    by_basis: Dict[str, Dict[int, tuple]] = {"X": {}, "Z": {}}
    for (b, r), slist in shards_by_run.items():
        slist.sort(key=lambda x: x[0])
        s1_cat = np.concatenate([x[2] for x in slist], axis=0)
        s2_cat = np.concatenate([x[3] for x in slist], axis=0)
        s3_cat = np.concatenate([x[4] for x in slist], axis=0)
        s4_cat = np.concatenate([x[5] for x in slist], axis=0)
        uf_cat = np.concatenate([x[6] for x in slist], axis=0)
        X_cat = np.concatenate([x[8] for x in slist if len(x[8]) > 0], axis=0) if any(len(x[8]) > 0 for x in slist) else np.zeros((0, 48), dtype=np.float32)
        W_cat = np.concatenate([x[9] for x in slist if len(x[9]) > 0], axis=0) if any(len(x[9]) > 0 for x in slist) else np.zeros((0, 16, 96), dtype=np.uint8)
        pt_parts = [np.zeros(1, dtype=np.int32)]
        off = 0
        for x in slist:
            pt_loc = x[7]
            pt_parts.append(pt_loc[1:] + off)
            off += int(pt_loc[-1])
        pt_cat = np.concatenate(pt_parts, axis=0)
        assert len(s1_cat) == 50000 and len(pt_cat) == 50001 and int(pt_cat[-1]) == len(X_cat)
        by_basis[b][r] = (b, r, s1_cat, s2_cat, s3_cat, s4_cat, uf_cat, pt_cat, X_cat, W_cat)

    # 2. Train 3-seed ({101, 202, 303}) SeamConvGraphParityNet + Gallager-EM HistGBT (both WITHOUT and WITH anc_meas!)
    out_dir = out_tar.resolve().parent / f"cv_fold{args.fold}_staging"
    out_dir.mkdir(parents=True, exist_ok=True)

    fold_payload = {"fold": np.array(args.fold, dtype=np.int32), "test_idx": te_idx}
    val_metrics = {}

    for b in BASES:
        for r in SCORED_ROUNDS:
            _, _, s1_rl, s2_acq, s3_hyp, s4_dyn, _, _, _, _ = by_basis[b][r]
            fold_payload[f"stage1_rl_mwpm_{b}_r{r}"] = s1_rl[te_idx]
            fold_payload[f"stage2_acq_spitz_mwpm_{b}_r{r}"] = s2_acq[te_idx]
            fold_payload[f"stage3_acq_spitz_hyper_{b}_r{r}"] = s3_hyp[te_idx]
            fold_payload[f"stage4_dyn_cz_anc_hyper_{b}_r{r}"] = s4_dyn[te_idx]

        # Stage 5 ablation: Supervised 3-seed SeamConv + Gallager-EM WITHOUT ancilla m_{t,s} channels!
        _, ens_no_anc, ve_no_anc = train_and_predict_basis_models(b, args.fold, args.d7_root, by_basis[b], device, use_ancilla=False)
        val_metrics[f"val_eps_{b}_stage5_no_anc"] = ve_no_anc
        for r in SCORED_ROUNDS:
            fold_payload[f"stage5_sup_no_anc_{b}_r{r}"] = ens_no_anc[r]

        # Stage 6 full model: Supervised 3-seed SeamConv + Gallager-EM WITH non-destructive ancilla m_{t,s} & stuck-`|2>`!
        sd_preds, ens_full, ve_full = train_and_predict_basis_models(b, args.fold, args.d7_root, by_basis[b], device, use_ancilla=True)
        val_metrics[f"val_eps_{b}_stage6_full"] = ve_full
        for r in SCORED_ROUNDS:
            fold_payload[f"stage6_full_ens_{b}_r{r}"] = ens_full[r]
            for sd in (101, 202, 303):
                fold_payload[f"stage6_seed{sd}_{b}_r{r}"] = sd_preds[sd][r]

    # Post-hoc out-of-fold evaluation summary on this fold's 650,000 test shots
    stage_names = [
        "stage1_rl_mwpm",
        "stage2_acq_spitz_mwpm",
        "stage3_acq_spitz_hyper",
        "stage4_dyn_cz_anc_hyper",
        "stage5_sup_no_anc",
        "stage6_seed101",
        "stage6_seed202",
        "stage6_seed303",
        "stage6_full_ens",
    ]
    fold_summary = {"fold": args.fold, "wall_sec": round(time.perf_counter() - t_start, 1), "val_metrics": val_metrics, "test_fold_650k": {}}
    print(f"\n================ FOLD {args.fold} OUT-OF-FOLD TEST SUMMARY (650,000 SHOTS) ================", flush=True)
    for st in stage_names:
        bx = []
        bz = []
        for r in SCORED_ROUNDS:
            yx = (np.fromfile(args.d7_root / "X" / rdir(r) / "obs_flips_actual.b8", dtype=np.uint8) & 1)[te_idx]
            yz = (np.fromfile(args.d7_root / "Z" / rdir(r) / "obs_flips_actual.b8", dtype=np.uint8) & 1)[te_idx]
            bx.append(int(np.sum(fold_payload[f"{st}_X_r{r}"] != yx)))
            bz.append(int(np.sum(fold_payload[f"{st}_Z_r{r}"] != yz)))
        fx = fit_basis_eps(SCORED_ROUNDS, bx, [25000] * 13, weighted=True)
        fz = fit_basis_eps(SCORED_ROUNDS, bz, [25000] * 13, weighted=True)
        e7 = 0.5 * (fx["eps"] + fz["eps"])
        s7 = 0.5 * math.hypot(fx["se"], fz["se"])
        fold_summary["test_fold_650k"][st] = {
            "eps_7": e7,
            "se_7": s7,
            "eps_X": fx["eps"],
            "eps_Z": fz["eps"],
            "total_errors": sum(bx) + sum(bz),
            "errors_X": bx,
            "errors_Z": bz,
        }
        print(f"  {st:26s}: eps_7 = {e7*1e3:.4f}e-3 (X={fx['eps']*1e3:.4f}e-3, Z={fz['eps']*1e3:.4f}e-3, errs={sum(bx)+sum(bz)})", flush=True)

    np.savez_compressed(out_dir / f"cv_fold{args.fold}_predictions.npz", **fold_payload)
    (out_dir / f"cv_fold{args.fold}_summary.json").write_text(json.dumps(fold_summary, indent=2))
    with tarfile.open(out_tar, "w:gz") as tf:
        for fp in sorted(out_dir.iterdir()):
            tf.add(fp, arcname=fp.name)
    print(f"[done] Wrote {out_tar} ({out_tar.stat().st_size / 1e6:.2f} MB) in {time.perf_counter()-t_start:.1f}s", flush=True)


if __name__ == "__main__":
    main()
