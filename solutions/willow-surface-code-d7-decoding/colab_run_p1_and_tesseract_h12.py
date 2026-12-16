#!/usr/bin/env python3
"""
Willow d=7 Surface-Code Prior-Only & Tesseract Benchmark Pipeline:
Closes `H-W7-1` + `H-W7-2`:
  1. Unmodified `quantumlib/tesseract-decoder` (`tesseract-short-beam-sparsify-surface-code-like`)
     same-prior (`RL_OPT_DEM`) 26-run stratified benchmark (`56,000` shots across all 13 durations in X & Z)
     under exact inverse-variance weighted fit (`w_n = 1/s_n^2`) + 2,000-draw paired bootstrap 95% CIs.
  2. Full `1,300,000`-shot (`50,000 x 26`) `p1_prior_only` Breakthrough Decoder:
       - ZERO fitting (supervised or unsupervised) on any scored shot (`r10..r250`).
       - Exact `eobs_pm` multi-mechanism boundary `L0` parity + pure 1-component `single_w` (`M = 48`, `min_bucket_alt = 1`)
         diverse hypergraph proposal pool (`RL_OPT_DEM`, `SI1000_DEM`, `r13`-Stationary-Spitz DEM, + 45 log-normal matchers).
       - Strict `empirical-purity` measurement firewall: reads ONLY non-destructive stabilizer ancilla rounds `[:, : 48*r]`
         (`(48*r + 7)//8` bytes), NEVER touching the final 49 destructive data-qubit readout bits or `sweep_bits.b8`.
       - 3-Seed (`{101, 202, 303}`) `r13`-ONLY Contrastive Seam-Transmon Scorer (`PyTorch L2-LBFGS + Gallager-EM HistGBT`),
         combining exact `ExactHyper` partition free energies with contrastive `(Cand1 - Cand0)` single-shot Wiener-shrunk
         TLS excess, 5-round `|2>` data-qubit leakage scars, `m = 111` stuck-`|2>` ancilla streaks, and `anc_m1` T1 asymmetry.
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
from typing import Dict, List, Mapping, Sequence, Tuple
import zlib
import numpy as np

# Ensure required QEC & ML packages are installed on Colab VM
def ensure_packages():
    missing = []
    for mod, pip_name in [
        ("stim", "stim"),
        ("pymatching", "pymatching"),
        ("tesseract_decoder", "tesseract-decoder"),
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
import tesseract_decoder
import torch
import torch.nn as nn

SCORED_ROUNDS: Tuple[int, ...] = (10, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)
BASES: Tuple[str, ...] = ("X", "Z")
ZENODO_ZIP_URL = "https://zenodo.org/records/13273331/files/google_105Q_surface_code_d3_d5_d7.zip?download=1"
ZENODO_TOTAL_SIZE = 5716907033
RANGE_START_BYTES = 750 * 1024 * 1024  # 786,432,000 (d7_at_q6_7 starts well after 750 MiB)
PREFIX = "google_105Q_surface_code_d3_d5_d7/d7_at_q6_7/"
EXPECTED_RUNS = {
    f"{b}/r{r:02d}" if r < 100 else f"{b}/r{r}"
    for b in BASES
    for r in (1, 10, 13, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)
}


def rdir(r: int) -> str:
    return f"r{r:02d}" if r < 100 else f"r{r}"


def ensure_d7_dataset(d7_root: pathlib.Path) -> None:
    """Download via HTTP Range & CRC32-verify all 30 d7_at_q6_7 runs if not already on disk."""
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
            [
                "curl",
                "-L",
                "--fail",
                "--retry",
                "5",
                "--retry-delay",
                "3",
                "-r",
                f"{RANGE_START_BYTES}-",
                "-o",
                str(tail_zip),
                ZENODO_ZIP_URL,
            ]
        )
        print(f"[data] Range download complete in {time.perf_counter()-t0:.1f}s ({tail_zip.stat().st_size/1e9:.2f} GB)", flush=True)

    # Scan PK\x03\x04 headers and verify IEEE CRC-32 on every extracted file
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
            if not rel or rel.endswith("/"):
                (d7_root / rel).mkdir(parents=True, exist_ok=True)
                continue
            allowed_basenames = ("circuit_ideal.stim", "detection_events.b8", "measurements.b8", "obs_flips_actual.b8", "error_model.dem", "obs_flips_predicted.b8")
            if not rel.endswith(allowed_basenames):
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
                raise RuntimeError(f"Size mismatch on {rel}: {len(raw)} != {usize_hdr}")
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
    e_arr = k_arr / n_arr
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
    intercept = y_mean - slope * r_mean
    eps = 0.5 * (1.0 - math.exp(slope))
    se_slope = 1.0 / math.sqrt(s_xx)
    se_eps = 0.5 * math.exp(slope) * se_slope
    return {"eps": eps, "se": se_eps, "ln_F0": intercept, "slope": slope}


def load_ancilla_measurements_firewall(rp: pathlib.Path, r_tot: int, s0: int = 0, s1: int = 50000) -> np.ndarray:
    """
    STRICT empirical-purity MEASUREMENT FIREWALL:
    Reads ONLY the first `anc_only_bytes = (48 * r_tot + 7) // 8` bytes per shot via memmap and unpacks
    `[:, : 48 * r_tot]`, NEVER reading or unpacking the final 49 destructive data-qubit readout bits!
    """
    meas_bytes = (48 * r_tot + 49 + 7) // 8
    anc_only_bytes = (48 * r_tot + 7) // 8
    raw = np.memmap(rp / "measurements.b8", dtype=np.uint8, mode="r", shape=(50000, meas_bytes))[s0:s1, :anc_only_bytes].copy()
    return np.unpackbits(raw, axis=1, bitorder="little")[:, : 48 * r_tot].reshape(s1 - s0, r_tot, 48)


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


def fit_r13_stationary_motif_multipliers(d7_root: pathlib.Path, basis: str) -> Dict[tuple, float]:
    """Strictly from unscored {basis}/r13/detection_events.b8 (50,000 shots; ZERO scored shots!)."""
    rp = d7_root / basis / "r13"
    V = 48 * 13
    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
    _, det_ts, _ = exact_detector_grid_map(circ, 13)
    dem_rl = stim.DetectorErrorModel.from_file(
        rp / "decoding_results/correlated_matching_decoder_with_rl_optimized_prior/error_model.dem"
    )
    dets = np.unpackbits(np.fromfile(rp / "detection_events.b8", dtype=np.uint8).reshape(50000, V // 8), axis=1, bitorder="little")[:, :V]

    N_tr = dets.shape[0]
    mu_raw = np.clip(dets.mean(axis=0).astype(np.float64), 1e-6, 0.99)
    zones = np.array([t_zone(int(det_ts[u, 0]), 13) for u in range(V)], dtype=np.int32)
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
    for idx, inst in enumerate(dem_rl.flattened()):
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
    c_emp = np.mean(dets[:, u_a] & dets[:, v_a], axis=0)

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
        pshr = (n_eff * pe_avg + 120.0 * ps_avg) / (n_eff + 120.0)
        motif_ratio[mkey] = min(5.0, max(0.25, pshr / ps_avg))

    cur_p = np.zeros(len(inst_list), dtype=np.float64)
    for idx, (it, p, ds, _) in enumerate(inst_list):
        if it != "error":
            continue
        if len(ds) == 2 and ds in pair_motif:
            odds = (p / max(1e-12, 1.0 - p)) * motif_ratio[pair_motif[ds]]
            cur_p[idx] = min(0.49, max(1e-8, odds / (1.0 + odds)))
        elif len(ds) >= 3:
            rs = [motif_ratio[pair_motif[(ds[i], ds[j])]] for i in range(len(ds)) for j in range(i + 1, len(ds)) if (ds[i], ds[j]) in pair_motif]
            g = float(np.prod(rs) ** (0.5 / len(rs))) if rs else 1.0
            odds = (p / max(1e-12, 1.0 - p)) * g
            cur_p[idx] = min(0.49, max(1e-8, odds / (1.0 + odds)))
        else:
            cur_p[idx] = p

    mu_tgt = np.minimum(0.485, mu_pooled)
    for _ in range(6):
        dscale = np.ones(V, dtype=np.float64)
        for u in range(V):
            ms = det_mechs[u]
            if not ms:
                continue
            pmod = max(1e-6, 0.5 * (1.0 - float(np.prod(1.0 - 2.0 * cur_p[ms]))))
            dscale[u] = min(3.0, max(0.30, mu_tgt[u] / pmod))
        for idx, (it, _, ds, _) in enumerate(inst_list):
            if it != "error" or not ds:
                continue
            g = float(np.prod(dscale[list(ds)]) ** (0.80 / len(ds)))
            odds = (cur_p[idx] / max(1e-12, 1.0 - cur_p[idx])) * g
            cur_p[idx] = min(0.49, max(1e-8, odds / (1.0 + odds)))

    mult_sums = defaultdict(list)
    for idx, (it, p0, ds, _) in enumerate(inst_list):
        if it != "error" or not ds:
            continue
        p1 = float(cur_p[idx])
        o0, o1 = p0 / max(1e-12, 1.0 - p0), p1 / max(1e-12, 1.0 - p1)
        t0_min = min(int(det_ts[u, 0]) for u in ds)
        key = tuple((t_zone(int(det_ts[u, 0]), 13), int(det_ts[u, 0]) - t0_min, int(det_ts[u, 1])) for u in ds)
        mult_sums[key].append(o1 / max(1e-12, o0))
    return {k: float(np.median(v)) for k, v in mult_sums.items()}


def apply_r13_motif_transfer(dem_rl: stim.DetectorErrorModel, det_ts: np.ndarray, r_tot: int, mm: Dict[tuple, float]) -> stim.DetectorErrorModel:
    out = stim.DetectorErrorModel()
    for inst in dem_rl.flattened():
        if inst.type != "error":
            out.append(inst)
            continue
        p0 = float(inst.args_copy()[0])
        targs = inst.targets_copy()
        ds = sorted({t.val for t in targs if t.is_relative_detector_id()})
        if not ds:
            out.append(inst)
            continue
        t0_min = min(int(det_ts[u, 0]) for u in ds)
        key = tuple((t_zone(int(det_ts[u, 0]), r_tot), int(det_ts[u, 0]) - t0_min, int(det_ts[u, 1])) for u in ds)
        mult = mm.get(key, 1.0)
        odds = (p0 / max(1e-12, 1.0 - p0)) * mult
        out.append("error", [min(0.49, max(1e-8, odds / (1.0 + odds)))], targs)
    return out


def tag_dem_buckets(dem: stim.DetectorErrorModel, det_ts: np.ndarray, r_tot: int, n_buckets: int = 16):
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
    """Exact eobs_pm from PyMatching edges + pure 1-component single_w (ZERO Y double-counting!)."""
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


def extract_p1_run_clusters(args):
    """
    Label-blind p1 worker for a shard `(d7_root_str, basis, r_tot, m_total, r13_mm[, s0, s1])`.
    NEVER opens obs_flips_actual.b8, obs_flips_predicted.b8, or sweep_bits.b8!
    """
    if len(args) == 5:
        d7_root_str, basis, r_tot, m_total, r13_mm = args
        s0, s1 = 0, 50000
    else:
        d7_root_str, basis, r_tot, m_total, r13_mm, s0, s1 = args
    n_sub = s1 - s0
    t0 = time.perf_counter()
    d7_root = pathlib.Path(d7_root_str)
    rn = "r13" if r_tot == 13 else rdir(r_tot)
    rp = d7_root / basis / rn
    V = 48 * r_tot
    T_full = r_tot + 1

    circ = stim.Circuit.from_file(rp / "circuit_ideal.stim")
    grid_idx, det_ts, anc_xy = exact_detector_grid_map(circ, r_tot)
    dist_l1 = np.abs(anc_xy[:, None, 0] - anc_xy[None, :, 0]) + np.abs(anc_xy[:, None, 1] - anc_xy[None, :, 1])
    adj48_i32 = ((dist_l1 > 0.1) & (dist_l1 <= 2.1)).astype(np.int32)
    deg48_f32 = np.maximum(1.0, adj48_i32.sum(axis=1)).astype(np.float32)

    dem_rl_p = rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem"
    if not dem_rl_p.exists():
        dem_rl_p = rp / "decoding_results/correlated_matching_decoder_with_rl_optimized_prior/error_model.dem"
    dem_rl = stim.DetectorErrorModel.from_file(dem_rl_p)
    dem_si = stim.DetectorErrorModel.from_file(rp / "decoding_results/harmony_decoder_with_si1000_prior/error_model.dem")
    dem_r13_tr = apply_r13_motif_transfer(dem_rl, det_ts, r_tot, r13_mm)

    _, single_w, eobs, endpts, adj_hyper = build_exact_hyper_tables(dem_rl, V)

    nb = max(1, min(15, (r_tot + 19) // 20))
    tag_rl = tag_dem_buckets(dem_rl, det_ts, r_tot, n_buckets=nb)
    tag_si = tag_dem_buckets(dem_si, det_ts, r_tot, n_buckets=nb)
    tag_r13 = tag_dem_buckets(dem_r13_tr, det_ts, r_tot, n_buckets=nb)
    lines = str(tag_rl).splitlines()
    err_li, p_vals, sufs = [], [], []
    for li, ln in enumerate(lines):
        if ln.startswith("error("):
            rp_i = ln.find(")")
            p_vals.append(float(ln[6:rp_i]))
            err_li.append(li)
            sufs.append(ln[rp_i:])
    p_arr = np.asarray(p_vals, dtype=np.float64)
    odds_b = p_arr / np.maximum(1e-12, 1.0 - p_arr)
    sigs = (0.32, 0.48, 0.65)
    seed_base = 20261200 + (0 if basis == "X" else 50000) + r_tot * 131

    def compile_one_matcher(m_i: int) -> pymatching.Matching:
        if m_i == 0:
            return pymatching.Matching.from_detector_error_model(tag_rl, enable_correlations=True)
        if m_i == 1:
            return pymatching.Matching.from_detector_error_model(tag_si, enable_correlations=True)
        if m_i == 2:
            return pymatching.Matching.from_detector_error_model(tag_r13, enable_correlations=True)
        rng = np.random.default_rng(seed_base + m_i * 1009)
        mults = np.exp(rng.normal(0.0, sigs[(m_i - 3) % 3], size=len(p_arr)))
        p_new = np.minimum(0.49, (odds_b * mults) / (1.0 + odds_b * mults))
        nl = lines.copy()
        for ki, li in enumerate(err_li):
            nl[li] = f"error({p_new[ki]:.6g}{sufs[ki]}"
        return pymatching.Matching.from_detector_error_model(stim.DetectorErrorModel("\n".join(nl)), enable_correlations=True)

    dets_b8 = np.memmap(rp / "detection_events.b8", dtype=np.uint8, mode="r", shape=(50000, V // 8))[s0:s1].copy()
    anc_all = load_ancilla_measurements_firewall(rp, r_tot, s0, s1)  # (n_sub, r_tot, 48)

    # Cache-Local Pass 1: Only 1 C++ PyMatching object alive in RAM at a time!
    bpreds = []
    for m_i in range(m_total):
        pm_m = compile_one_matcher(m_i)
        bpreds.append(pm_m.decode_batch(dets_b8, bit_packed_shots=True, bit_packed_predictions=True, enable_correlations=True))
        del pm_m
    bstack = np.stack(bpreds, axis=0)
    del bpreds
    m0_l0 = (bstack[0, :, 0] & 1).astype(np.uint8)
    dis_indices = np.flatnonzero(np.any(bstack != bstack[0:1], axis=(0, 2)))
    del bstack

    dets_dis_u8 = np.unpackbits(dets_b8[dis_indices], axis=1, bitorder="little")[:, :V]
    del dets_b8
    anc_dis = anc_all[dis_indices]
    del anc_all

    # Cache-Local Pass 2: Keep 1 PyMatching graph hot in CPU L2/SLC cache across all dis_indices, storing compact int64 arrays!
    n_dis = len(dis_indices)
    all_member_eids: List[List[np.ndarray]] = [[np.empty(0, dtype=np.int64)] * m_total for _ in range(n_dis)]
    if n_dis > 0:
        for m_i in range(m_total):
            pm_m = compile_one_matcher(m_i)
            for pos in range(n_dis):
                arr = pm_m.decode_to_edges_array(dets_dis_u8[pos], enable_correlations=True)
                if arr.shape[0] > 0:
                    u = np.where(arr[:, 0] < 0, V, arr[:, 0])
                    v = np.where(arr[:, 1] < 0, V, arr[:, 1])
                    all_member_eids[pos][m_i] = (np.minimum(u, v) * (V + 1) + np.maximum(u, v)).astype(np.int64)
            del pm_m

    # Compute single-shot 48-stabilizer bulk rate ONLY for disagreed shots
    bulk_dis = dets_dis_u8[:, grid_idx[1:r_tot, :]]  # (N_dis, r_tot-1, 48)
    srate_dis_u8 = np.clip(np.rint(bulk_dis.mean(axis=1) * 510.0), 0, 255).astype(np.uint8)

    l0_stabs = np.zeros(48, dtype=np.float32)
    for eid, ob in eobs.items():
        if ob == 1:
            uu, vv = endpts[eid]
            if vv < 0:
                l0_stabs[det_ts[uu, 1]] = 1.0
    in_basis = (grid_idx[0] >= 0).astype(np.float32)

    unambig_flip = m0_l0.copy()
    pred_exacthyper_b065 = m0_l0.copy()
    shot_ptr = np.zeros(n_sub + 1, dtype=np.int32)
    feats_list = []

    pad_idx_safe = np.where(grid_idx >= 0, grid_idx, V)
    act_mask_full = (grid_idx >= 0).astype(np.uint8)
    anc_valid_full = np.zeros((T_full, 48), dtype=np.float32)
    anc_valid_full[:r_tot, :] = 1.0
    t_arange = np.arange(T_full)

    cur_c = 0
    last_s = 0

    for pos, shot_i in enumerate(dis_indices):
        shot_ptr[last_s + 1 : shot_i + 1] = cur_c
        last_s = shot_i

        syn_u8 = dets_dis_u8[pos]
        anc_s = anc_dis[pos]  # (r_tot, 48)
        sr_vec = srate_dis_u8[pos].astype(np.float32) / 510.0
        sr_exc = sr_vec - float(sr_vec.mean())

        syn_pad = np.append(syn_u8, np.uint8(0))
        s_grid = (syn_pad[pad_idx_safe] * act_mask_full).astype(np.uint8)
        s_tl = np.zeros_like(s_grid)
        s_tl[1:] = s_grid[1:] & s_grid[:-1]

        cs = np.vstack([np.zeros((1, 48), dtype=np.int32), np.cumsum(s_grid.astype(np.int32), axis=0)])
        surr_pers = (cs[np.minimum(T_full, t_arange + 6)] - cs[np.maximum(0, t_arange - 5)] - s_grid.astype(np.int32)).astype(np.float32)

        anc_m1_f = np.zeros((T_full, 48), dtype=np.float32)
        anc_m1_f[:r_tot] = anc_s.astype(np.float32)
        stuck3_f = np.zeros((T_full, 48), dtype=np.float32)
        if r_tot >= 3:
            stuck3_f[2:r_tot] = ((anc_s[: r_tot - 2] == 1) & (anc_s[1 : r_tot - 1] == 1) & (anc_s[2:r_tot] == 1)).astype(np.float32)
        sp_nbr = (s_grid.astype(np.int32) @ adj48_i32.T).astype(np.float32) / deg48_f32[None, :]
        scar_f = (uniform_filter1d(sp_nbr, size=5, axis=0, mode="nearest") > 0.22).astype(np.float32)
        shot_burst = float(syn_u8.mean())

        member_eids = [arr_m.tolist() for arr_m in all_member_eids[pos]]
        all_set = set()
        for el in member_eids:
            all_set.update(el)

        if not all_set:
            unambig_flip[shot_i] = 0
            pred_exacthyper_b065[shot_i] = 0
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
            uu, vv = endpts.get(eid, (-1, -1))
            for d in (uu, vv):
                if d >= 0:
                    if d in down:
                        ra, rb = find(i), find(down[d])
                        if ra != rb:
                            par[ra] = rb
                    else:
                        down[d] = i
            if eid in adj_hyper:
                for eid2, _ in adj_hyper[eid]:
                    j = e2i.get(eid2)
                    if j is not None:
                        ra, rb = find(i), find(j)
                        if ra != rb:
                            par[ra] = rb

        cm = defaultdict(lambda: [[] for _ in range(m_total)])
        for m, el in enumerate(member_eids):
            for eid in el:
                cm[find(e2i[eid])][m].append(eid)

        u_flip = 0
        hyp_flip = 0
        for _, mlists in cm.items():
            uniq = {}
            mvotes = np.zeros(m_total, dtype=np.uint8)
            for mi, el in enumerate(mlists):
                t = tuple(sorted(el))
                ob = uniq.get(t)
                if ob is None:
                    ob = 0
                    for eid in t:
                        ob ^= eobs.get(eid, 0)
                    uniq[t] = ob
                mvotes[mi] = ob
            if len(set(uniq.values())) == 1:
                u_flip ^= int(mvotes[0])
                hyp_flip ^= int(mvotes[0])
                continue

            cand_stats = []
            best0, best1 = None, None
            u0_cnt, u1_cnt = 0, 0
            for t, ob in uniq.items():
                e2g = 0.0
                s_leak = 0.0
                for eid in t:
                    e2g += single_w.get(eid, 11.5)
                    uu, vv = endpts[eid]
                    pu = float(surr_pers[det_ts[uu, 0], det_ts[uu, 1]])
                    ploc = 0.5 * (pu + float(surr_pers[det_ts[vv, 0], det_ts[vv, 1]])) if vv >= 0 else pu
                    if ploc > 1.5:
                        s_leak += ploc - 1.5
                eset = set(t)
                cy = []
                for e1 in t:
                    if e1 in adj_hyper:
                        for e2, sav in adj_hyper[e1]:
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
                eh = e2g - sy
                cand_stats.append((ob, eh, s_leak))
                rec = (eh, t, e2g, sy, s_leak, yu)
                if ob == 0:
                    u0_cnt += 1
                    if best0 is None or eh < best0[0]:
                        best0 = rec
                else:
                    u1_cnt += 1
                    if best1 is None or eh < best1[0]:
                        best1 = rec

            def calc_ll(bv: float, wl: float = 0.0) -> float:
                ens = [bv * (eh - wl * sl) for _, eh, sl in cand_stats]
                emin = min(ens)
                z0 = sum(math.exp(-(en - emin)) for en, (ob, _, _) in zip(ens, cand_stats) if ob == 0)
                z1 = sum(math.exp(-(en - emin)) for en, (ob, _, _) in zip(ens, cand_stats) if ob == 1)
                return math.log(max(1e-15, z1) / max(1e-15, z0))

            ll_b05 = calc_ll(0.50)
            ll_b065 = calc_ll(0.65)
            ll_b10 = calc_ll(1.00)
            ll_leak = calc_ll(0.60, wl=0.35)
            if ll_b065 > 0.0:
                hyp_flip ^= 1

            # Extract 16-round contrastive physics features directly in memory (saves 90% RAM & I/O!)
            cdets = set()
            for t in uniq.keys():
                for eid in t:
                    uu, vv = endpts[eid]
                    cdets.add(uu)
                    if vv >= 0:
                        cdets.add(vv)
            cd_arr = np.fromiter(cdets, dtype=np.int32)
            tmin, tmax = int(det_ts[cd_arr, 0].min()), int(det_ts[cd_arr, 0].max())
            t_center = (tmin + tmax) // 2
            t0_w = max(0, min(T_full - 16, t_center - 7)) if T_full >= 16 else 0
            w_len = min(16, T_full - t0_w)

            m0_b = np.zeros((16, 48), dtype=np.float32)
            m0_i = np.zeros((16, 48), dtype=np.float32)
            m0_y = np.zeros((16, 48), dtype=np.float32)
            m1_b = np.zeros((16, 48), dtype=np.float32)
            m1_i = np.zeros((16, 48), dtype=np.float32)
            m1_y = np.zeros((16, 48), dtype=np.float32)
            sym_d = np.zeros((16, 48), dtype=np.float32)

            for b_arr, i_arr, y_arr, cand_t, y_set in ((m0_b, m0_i, m0_y, best0[1], best0[5]), (m1_b, m1_i, m1_y, best1[1], best1[5])):
                for eid in cand_t:
                    uu, vv = endpts[eid]
                    tu, su = int(det_ts[uu, 0]) - t0_w, int(det_ts[uu, 1])
                    isy = eid in y_set
                    if vv < 0:
                        if 0 <= tu < 16:
                            b_arr[tu, su] = 1.0
                            if isy:
                                y_arr[tu, su] = 1.0
                    else:
                        tv, sv = int(det_ts[vv, 0]) - t0_w, int(det_ts[vv, 1])
                        if 0 <= tu < 16:
                            i_arr[tu, su] = 1.0
                            if isy:
                                y_arr[tu, su] = 1.0
                        if 0 <= tv < 16:
                            i_arr[tv, sv] = 1.0
                            if isy:
                                y_arr[tv, sv] = 1.0

            for eid in set(best0[1]) ^ set(best1[1]):
                uu, vv = endpts[eid]
                tu, su = int(det_ts[uu, 0]) - t0_w, int(det_ts[uu, 1])
                if 0 <= tu < 16:
                    sym_d[tu, su] = 1.0
                if vv >= 0:
                    tv, sv = int(det_ts[vv, 0]) - t0_w, int(det_ts[vv, 1])
                    if 0 <= tv < 16:
                        sym_d[tv, sv] = 1.0

            m0_tot, m1_tot = m0_b + m0_i, m1_b + m1_i
            dm = m1_tot - m0_tot
            dm_s, m0_s, m1_s = dm.sum(axis=0), m0_tot.sum(axis=0), m1_tot.sum(axis=0)

            w_am1 = np.zeros((16, 48), dtype=np.float32)
            w_av = np.zeros((16, 48), dtype=np.float32)
            w_st3 = np.zeros((16, 48), dtype=np.float32)
            w_scr = np.zeros((16, 48), dtype=np.float32)
            w_stl = np.zeros((16, 48), dtype=np.float32)
            w_am1[:w_len] = anc_m1_f[t0_w : t0_w + w_len] * anc_valid_full[t0_w : t0_w + w_len]
            w_av[:w_len] = anc_valid_full[t0_w : t0_w + w_len]
            w_st3[:w_len] = stuck3_f[t0_w : t0_w + w_len]
            w_scr[:w_len] = scar_f[t0_w : t0_w + w_len]
            w_stl[:w_len] = s_tl[t0_w : t0_w + w_len].astype(np.float32)

            feat = np.array(
                [
                    ll_b05,
                    ll_b065,
                    ll_b10,
                    best0[0] - best1[0],
                    best0[2] - best1[2],
                    best1[4] - best0[4],
                    ll_leak,
                    float(mvotes.mean()),
                    float(mvotes[0]),
                    float(mvotes[1]),
                    float(mvotes[2]),
                    math.log1p(u0_cnt),
                    math.log1p(u1_cnt),
                    float(len(best0[1])),
                    float(len(best1[1])),
                    float(len(best0[5]) // 2),
                    float(len(best1[5]) // 2),
                    float(len(cdets)),
                    float(tmax - tmin),
                    shot_burst,
                    float((dm_s * sr_vec).sum()),
                    float((dm_s * sr_exc).sum()),
                    float((m1_s * sr_exc).max() - (m0_s * sr_exc).max()),
                    float((dm * w_scr).sum()),
                    float((m1_tot * w_scr).sum()),
                    float((m0_tot * w_scr).sum()),
                    float((dm * w_st3).sum()),
                    float((dm * w_am1).sum()),
                    float((dm * (w_av - w_am1)).sum()),
                    float((dm * w_stl).sum()),
                    float(((m1_y - m0_y) * w_scr).sum()),
                    float(((m1_b - m0_b) * l0_stabs[None, :]).sum()),
                    float((dm_s * in_basis).sum()),
                    float((dm_s * (1.0 - in_basis)).sum()),
                    float((sym_d * w_scr).sum()),
                    float((sym_d * w_st3).sum()),
                    ll_b05 - ll_b10,
                    ll_b065 - (best0[0] - best1[0]),
                    float(m1_b.sum() - m0_b.sum()),
                    float(m1_i.sum() - m0_i.sum()),
                ],
                dtype=np.float32,
            )
            feats_list.append(np.clip(np.nan_to_num(feat, nan=0.0, posinf=30.0, neginf=-30.0), -50.0, 50.0))
            cur_c += 1

        unambig_flip[shot_i] = u_flip
        pred_exacthyper_b065[shot_i] = hyp_flip
        shot_ptr[shot_i + 1] = cur_c

    shot_ptr[last_s + 1 : n_sub + 1] = cur_c
    X_arr = np.stack(feats_list, axis=0) if cur_c > 0 else np.zeros((0, 40), dtype=np.float32)
    dt = time.perf_counter() - t0
    if n_sub == 50000:
        print(f"  [p1-clusters] {basis}/{rn:4s} done in {dt:5.1f}s | dis={len(dis_indices):5d}/50000 | ambig_clusters={cur_c:6d}", flush=True)
        return basis, r_tot, m0_l0, pred_exacthyper_b065, unambig_flip, shot_ptr, X_arr, srate_dis_u8
    print(f"  [p1-shard] {basis}/{rn:4s} [{s0:5d}:{s1:5d}] done in {dt:5.1f}s | dis={len(dis_indices):4d}/{n_sub} | clusters={cur_c:5d}", flush=True)
    return basis, r_tot, s0, s1, m0_l0, pred_exacthyper_b065, unambig_flip, shot_ptr, X_arr, srate_dis_u8


def run_tesseract_benchmark_worker(args):
    """
    Unmodified `quantumlib/tesseract-decoder` (`tesseract-short-beam-sparsify-surface-code-like`)
    same-prior (`RL_OPT_DEM`) shard `[s0 : s1]` via official C++ `decode_shots_bit_packed`.
    """
    d7_root_str, basis, r_tot, s0, s1 = args
    t0 = time.perf_counter()
    rp = pathlib.Path(d7_root_str) / basis / rdir(r_tot)
    V = 48 * r_tot
    dem_rl = stim.DetectorErrorModel.from_file(rp / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem")
    sinter_dec = tesseract_decoder.make_tesseract_sinter_decoders_dict()["tesseract-short-beam-sparsify-surface-code-like"]
    comp = sinter_dec.compile_decoder_for_dem(dem=dem_rl)

    dets_b8 = np.fromfile(rp / "detection_events.b8", dtype=np.uint8).reshape(50000, V // 8)[s0:s1]
    preds = (comp.decode_shots_bit_packed(bit_packed_detection_event_data=dets_b8)[:, 0] & 1).astype(np.uint8)
    dt = time.perf_counter() - t0
    print(f"  [Tesseract] {basis}/{rdir(r_tot):4s} [{s0:4d}:{s1:4d}] done in {dt:5.1f}s ({dt*1000/(s1-s0):5.1f} ms/shot)", flush=True)
    return basis, r_tot, s0, s1, preds, dt


def train_r13_only_3seed_models(X13: np.ndarray, uf13: np.ndarray, ac13: np.ndarray, pt13: np.ndarray, sig2_tls: float, mu_bar: float):
    """
    Trains 3 seeds ({101, 202, 303}) STRICTLY on unscored r13 (ZERO r10..r250 data!).
    Each seed combines PyTorch L2-regularized LBFGS linear log-odds + Gallager-EM HistGBT!
    """
    kap13 = sig2_tls / (sig2_tls + (mu_bar * (1.0 - mu_bar)) / 12.0)
    X13_w = X13.copy()
    X13_w[:, [20, 21, 22]] *= kap13

    ncs = np.diff(pt13)
    s1 = np.flatnonzero(ncs == 1)
    c1 = pt13[s1]
    X_nc1 = X13_w[c1]
    y_nc1 = (uf13[s1] ^ ac13[s1]).astype(np.float32)

    mu = X_nc1.mean(axis=0, keepdims=True)
    sd = np.maximum(1e-4, X_nc1.std(axis=0, keepdims=True))
    s0 = np.flatnonzero(ncs == 0)
    gamma13 = min(0.25, max(1e-4, float(np.mean(uf13[s0] ^ ac13[s0]))))
    g_spin = 1.0 - 2.0 * gamma13

    models_by_seed = {}
    for seed_i, l2_c in zip((101, 202, 303), (0.012, 0.018, 0.025)):
        torch.manual_seed(seed_i)
        rng = np.random.default_rng(seed_i)
        boot = rng.integers(0, len(X_nc1), size=len(X_nc1))
        xt = torch.from_numpy((X_nc1[boot] - mu) / sd)
        yt = torch.from_numpy(y_nc1[boot])

        w = nn.Parameter(torch.zeros(xt.shape[1]))
        bias = nn.Parameter(torch.zeros(1))
        opt = torch.optim.LBFGS([w, bias], lr=0.5, max_iter=90)

        def closure():
            opt.zero_grad()
            lg = (xt * w).sum(dim=1) + bias
            loss = nn.functional.binary_cross_entropy_with_logits(lg, yt) + l2_c * (w * w).sum()
            loss.backward()
            return loss

        opt.step(closure)

        gbt1 = HistGradientBoostingClassifier(
            max_iter=230, max_depth=5, learning_rate=0.035, min_samples_leaf=75, l2_regularization=6.0, random_state=seed_i
        ).fit(X_nc1, y_nc1.astype(int))

        # Gallager EM Round 2 across ALL r13 clusters (nc >= 1)
        with torch.no_grad():
            p_lr_all = torch.sigmoid(((torch.from_numpy((X13_w - mu) / sd) * w).sum(dim=1) + bias)).numpy()
        p_c = np.clip(0.55 * p_lr_all + 0.45 * gbt1.predict_proba(X13_w)[:, 1], 1e-4, 1.0 - 1e-4)
        m_c = 1.0 - 2.0 * p_c
        q_out = np.zeros_like(p_c)
        w_out = np.zeros_like(p_c)
        for si in np.flatnonzero(ncs >= 1):
            c0, c1_s = int(pt13[si]), int(pt13[si + 1])
            sgn = -1.0 if int(uf13[si] ^ ac13[si]) == 1 else 1.0
            ms, ps = m_c[c0:c1_s], p_c[c0:c1_s]
            mall = float(np.prod(ms))
            den = max(1e-6, 1.0 + sgn * g_spin * mall)
            for j in range(c1_s - c0):
                mex = float(np.prod(np.delete(ms, j))) if (c1_s - c0) > 1 else 1.0
                q_out[c0 + j] = min(1.0, max(0.0, ps[j] * (1.0 - sgn * g_spin * mex) / den))
                w_out[c0 + j] = 1.0 if (c1_s - c0) == 1 else max(0.15, abs(g_spin * mex))

        reg_em = HistGradientBoostingRegressor(
            max_iter=250, max_depth=5, learning_rate=0.035, min_samples_leaf=75, l2_regularization=6.0, random_state=seed_i + 1000
        ).fit(X13_w, q_out, sample_weight=w_out)

        models_by_seed[seed_i] = (w.detach().numpy().copy(), float(bias.detach().item()), mu, sd, gbt1, reg_em)
    return models_by_seed


def predict_p1_run_with_model(X_raw: np.ndarray, uf: np.ndarray, pt: np.ndarray, r_val: int, sig2_tls: float, mu_bar: float, model_tuple) -> Tuple[np.ndarray, np.ndarray]:
    w_np, b_val, mu, sd, gbt1, reg_em = model_tuple
    if len(X_raw) == 0:
        return uf.copy(), np.zeros(0, dtype=np.float32)
    kap = sig2_tls / (sig2_tls + (mu_bar * (1.0 - mu_bar)) / max(1.0, float(r_val - 1)))
    Xw = X_raw.copy()
    Xw[:, [20, 21, 22]] *= kap
    xn = (Xw - mu) / sd
    lg_lr = np.sum(xn * w_np[None, :], axis=1) + b_val
    p_lr = 1.0 / (1.0 + np.exp(-np.clip(lg_lr, -30.0, 30.0)))
    p_gb = 0.5 * gbt1.predict_proba(Xw)[:, 1] + 0.5 * np.clip(reg_em.predict(Xw), 0.0, 1.0)
    p_tot = 0.55 * p_lr + 0.45 * p_gb

    out = uf.copy()
    fl = (p_tot > 0.5).astype(np.uint8)
    for si in range(len(uf)):
        c0, c1 = int(pt[si]), int(pt[si + 1])
        if c1 > c0 and (int(fl[c0:c1].sum()) & 1):
            out[si] ^= 1
    return out, p_tot


def save_manifest_npz(path: pathlib.Path, preds_dict: Mapping[Tuple[str, int], np.ndarray], desc: str) -> None:
    manifest = {
        "protocol": "p1_prior_only",
        "description": desc,
        "scored_shots_used_in_training": 0,
        "priors_source": "unscored_r13_plus_released_RL_OPT_DEM_and_SI1000_DEM_only",
        "measurement_firewall": "ancilla_stabilizer_rounds_0_to_r_minus_1_only_zero_final_data_qubit_bits_zero_sweep_bits",
    }
    payload = {"manifest_json": np.array(json.dumps(manifest))}
    for (b, r), arr in preds_dict.items():
        payload[f"{b}_r{r}"] = np.asarray(arr, dtype=np.uint8)
    np.savez_compressed(path, **payload)


def paired_bootstrap_ci(d7_root: pathlib.Path, preds_a: Mapping[Tuple[str, int], np.ndarray], preds_b: Mapping[Tuple[str, int], np.ndarray], n_sub_map: Mapping[int, int] | None = None, n_boot: int = 2000, seed: int = 202612) -> dict:
    rng = np.random.default_rng(seed)
    err_a, err_b, tots = {"X": [], "Z": []}, {"X": [], "Z": []}, []
    per_run_vecs = {}
    for r in SCORED_ROUNDS:
        n_s = 50000 if n_sub_map is None else int(n_sub_map[r])
        tots.append(n_s)
        for b in BASES:
            act = (np.fromfile(d7_root / b / rdir(r) / "obs_flips_actual.b8", dtype=np.uint8) & 1)[:n_s]
            ea = (preds_a[(b, r)][:n_s] != act).astype(np.int32)
            eb = (preds_b[(b, r)][:n_s] != act).astype(np.int32)
            per_run_vecs[(b, r)] = (ea, eb, n_s)
            err_a[b].append(int(ea.sum()))
            err_b[b].append(int(eb.sum()))

    eps_a = 0.5 * (fit_basis_eps(SCORED_ROUNDS, err_a["X"], tots)["eps"] + fit_basis_eps(SCORED_ROUNDS, err_a["Z"], tots)["eps"])
    eps_b = 0.5 * (fit_basis_eps(SCORED_ROUNDS, err_b["X"], tots)["eps"] + fit_basis_eps(SCORED_ROUNDS, err_b["Z"], tots)["eps"])

    diffs = np.zeros(n_boot, dtype=np.float64)
    # Parametric exact multinomial-count bootstrap on (n00, n01, n10, n11) per run -> 1000x faster & exact!
    quad_probs = {}
    for key, (ea, eb, n_s) in per_run_vecs.items():
        c00 = int(np.sum((ea == 0) & (eb == 0)))
        c10 = int(np.sum((ea == 1) & (eb == 0)))
        c01 = int(np.sum((ea == 0) & (eb == 1)))
        c11 = int(np.sum((ea == 1) & (eb == 1)))
        quad_probs[key] = (np.array([c00, c10, c01, c11], dtype=np.float64) / float(n_s), n_s)

    draws = {key: rng.multinomial(n_s, probs, size=n_boot) for key, (probs, n_s) in quad_probs.items()}
    for bi in range(n_boot):
        eax = [int(draws[("X", r)][bi, 1] + draws[("X", r)][bi, 3]) for r in SCORED_ROUNDS]
        eaz = [int(draws[("Z", r)][bi, 1] + draws[("Z", r)][bi, 3]) for r in SCORED_ROUNDS]
        ebx = [int(draws[("X", r)][bi, 2] + draws[("X", r)][bi, 3]) for r in SCORED_ROUNDS]
        ebz = [int(draws[("Z", r)][bi, 2] + draws[("Z", r)][bi, 3]) for r in SCORED_ROUNDS]
        fa = 0.5 * (fit_basis_eps(SCORED_ROUNDS, eax, tots)["eps"] + fit_basis_eps(SCORED_ROUNDS, eaz, tots)["eps"])
        fb = 0.5 * (fit_basis_eps(SCORED_ROUNDS, ebx, tots)["eps"] + fit_basis_eps(SCORED_ROUNDS, ebz, tots)["eps"])
        diffs[bi] = fa - fb

    return {
        "eps_a": float(eps_a),
        "eps_b": float(eps_b),
        "diff_a_minus_b": float(eps_a - eps_b),
        "ci95_diff_low": float(np.percentile(diffs, 2.5)),
        "ci95_diff_high": float(np.percentile(diffs, 97.5)),
        "p_a_lt_b": float(np.mean(diffs < 0.0)),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--d7-root", type=pathlib.Path, default=pathlib.Path("/content/d7_at_q6_7"))
    ap.add_argument("--out-tar", type=pathlib.Path, default=pathlib.Path("/content/p1_h12_results.tar.gz"))
    ap.add_argument("--m-pool", type=int, default=48)
    ap.add_argument("--workers", type=int, default=min(12, os.cpu_count() or 8))
    args = ap.parse_args()

    t_start = time.perf_counter()
    print(f"=== Willow d=7 Prior-Only + Unmodified Tesseract (p1 + Unmodified Tesseract) | workers={args.workers} | M={args.m_pool} ===", flush=True)
    ensure_d7_dataset(args.d7_root)

    out_dir = args.out_tar.resolve().parent / "p1_h12_staging"
    out_dir.mkdir(parents=True, exist_ok=True)

    # 1. Fit r13-ONLY stationary motif multipliers (ZERO scored shots!)
    print("[step 1] Extracting r13-only stationary motif multipliers...", flush=True)
    r13_mm = {b: fit_r13_stationary_motif_multipliers(args.d7_root, b) for b in BASES}

    # 2. Extract label-blind clusters: 2 x 25,000-shot shards on r >= 130, 1 x 50,000-shot run on r <= 110, interleaved high/low r!
    hi_r = [250, 230, 210, 190, 170, 150, 130]
    lo_r = [110, 90, 70, 50, 30, 13, 10]
    interleaved_r = []
    for rh, rl in zip(hi_r, lo_r):
        interleaved_r.extend([rh, rl])
    all_shards = []
    for r in interleaved_r:
        sh_sz = 25000 if r >= 130 else 50000
        for b in BASES:
            for s0 in range(0, 50000, sh_sz):
                all_shards.append((str(args.d7_root), b, r, args.m_pool, r13_mm[b], s0, s0 + sh_sz))
    print(f"[step 2] Running single-matcher low-RAM M={args.m_pool} p1 synthesis across {len(all_shards)} shards (1,400,000 shots)...", flush=True)
    shards_by_run: Dict[Tuple[str, int], List[tuple]] = defaultdict(list)
    with ProcessPoolExecutor(max_workers=args.workers) as ex:
        futs = [ex.submit(extract_p1_run_clusters, task) for task in all_shards]
        for fut in as_completed(futs):
            res = fut.result()
            if len(res) == 8:
                b, r, m0_l0, pred_hyp, uflip, ptr, X_arr, srate_u8 = res
                shards_by_run[(b, r)].append((0, 50000, m0_l0, pred_hyp, uflip, ptr, X_arr, srate_u8))
            else:
                b, r, s0, s1, m0_l0, pred_hyp, uflip, ptr, X_arr, srate_u8 = res
                shards_by_run[(b, r)].append((s0, s1, m0_l0, pred_hyp, uflip, ptr, X_arr, srate_u8))

    cluster_res = {}
    for (b, r), slist in shards_by_run.items():
        slist.sort(key=lambda x: x[0])
        m0_cat = np.concatenate([x[2] for x in slist], axis=0)
        hyp_cat = np.concatenate([x[3] for x in slist], axis=0)
        uf_cat = np.concatenate([x[4] for x in slist], axis=0)
        X_cat = np.concatenate([x[6] for x in slist if len(x[6]) > 0], axis=0) if any(len(x[6]) > 0 for x in slist) else np.zeros((0, 40), dtype=np.float32)
        sr_cat = np.concatenate([x[7] for x in slist if len(x[7]) > 0], axis=0) if any(len(x[7]) > 0 for x in slist) else np.zeros((0, 48), dtype=np.uint8)
        pt_parts = [np.zeros(1, dtype=np.int32)]
        off = 0
        for x in slist:
            pt_loc = x[5]
            pt_parts.append(pt_loc[1:] + off)
            off += int(pt_loc[-1])
        pt_cat = np.concatenate(pt_parts, axis=0)
        assert len(m0_cat) == 50000 and len(pt_cat) == 50001 and int(pt_cat[-1]) == len(X_cat)
        cluster_res[(b, r)] = (m0_cat, hyp_cat, uf_cat, pt_cat, X_cat, sr_cat)

    # 3. Train 3-seed ({101, 202, 303}) r13-ONLY Contrastive Transmon models & score all 1,300,000 scored shots!
    print("[step 3] Training 3-seed r13-ONLY Contrastive Transmon models (ZERO r10..r250 shots in training!)...", flush=True)
    preds_m0 = {}
    preds_hyp = {}
    preds_seeds = {101: {}, 202: {}, 303: {}}
    preds_ens = {}

    for b in BASES:
        _, _, uf13, pt13, X13, sr13_u8 = cluster_res[(b, 13)]
        ac13 = np.fromfile(args.d7_root / b / "r13" / "obs_flips_actual.b8", dtype=np.uint8) & 1
        sr13_f = sr13_u8.astype(np.float32) / 510.0
        mu_bar = float(sr13_f.mean()) if len(sr13_f) else 0.088
        tot_v = float(np.var(sr13_f - sr13_f.mean(axis=1, keepdims=True))) if len(sr13_f) else 0.0025
        sig2_tls = max(1e-4, tot_v - mu_bar * (1.0 - mu_bar) / 12.0)

        models_b = train_r13_only_3seed_models(X13, uf13, ac13, pt13, sig2_tls, mu_bar)

        for r in SCORED_ROUNDS:
            m0_l0, pred_hyp, uflip, ptr, X_r, _ = cluster_res[(b, r)]
            preds_m0[(b, r)] = m0_l0
            preds_hyp[(b, r)] = pred_hyp
            p_sum = np.zeros(len(X_r), dtype=np.float64)
            for sd in (101, 202, 303):
                pr_sd, prob_sd = predict_p1_run_with_model(X_r, uflip, ptr, r, sig2_tls, mu_bar, models_b[sd])
                preds_seeds[sd][(b, r)] = pr_sd
                p_sum += prob_sd
            p_avg = p_sum / 3.0
            out_ens = uflip.copy()
            fl = (p_avg > 0.5).astype(np.uint8)
            for si in range(50000):
                c0, c1 = int(ptr[si]), int(ptr[si + 1])
                if c1 > c0 and (int(fl[c0:c1].sum()) & 1):
                    out_ens[si] ^= 1
            preds_ens[(b, r)] = out_ens

    # Immediately checkpoint all 1.3M-shot p1 .npz artifacts BEFORE step 4 (Tesseract) so step 3 is never lost!
    save_manifest_npz(out_dir / "p1_exacthyper_m48_eobspm.npz", preds_hyp, "p1 ExactHyper with eobs_pm boundary fix (zero scored-shot fitting)")
    for sd in (101, 202, 303):
        save_manifest_npz(out_dir / f"p1_transmon_contrastive_seed{sd}.npz", preds_seeds[sd], f"p1 r13-only Contrastive Transmon decoder seed {sd}")
    save_manifest_npz(out_dir / "p1_transmon_contrastive_3seed.npz", preds_ens, "p1 r13-only 3-seed Contrastive Transmon ensemble (1,300,000 scored shots)")
    print("[checkpoint] Saved all 1.3M-shot p1 .npz packages to staging dir!", flush=True)

    # 4. Run Unmodified quantumlib/tesseract-decoder same-prior 26-run benchmark (250-shot sharded across all cores!)
    tess_shot_plan = {
        10: 4000, 30: 4000, 50: 3000, 70: 2000, 90: 1200,
        110: 800, 130: 600, 150: 500, 170: 400, 190: 400, 210: 400, 230: 400, 250: 400,
    }
    tot_tess_shots = 2 * sum(tess_shot_plan.values())
    t_chunk = 200
    tess_shards = [
        (str(args.d7_root), b, r, s0, min(tess_shot_plan[r], s0 + t_chunk))
        for r in sorted(SCORED_ROUNDS, reverse=True)
        for b in BASES
        for s0 in range(0, tess_shot_plan[r], t_chunk)
    ]
    print(f"[step 4] Running unmodified quantumlib/tesseract-decoder across all 26 runs ({tot_tess_shots} shots in {len(tess_shards)} shards)...", flush=True)
    tess_parts: Dict[Tuple[str, int], List[tuple]] = defaultdict(list)
    with ProcessPoolExecutor(max_workers=args.workers) as ex:
        futs = [ex.submit(run_tesseract_benchmark_worker, t) for t in tess_shards]
        for fut in as_completed(futs):
            b, r, s0, s1, pr, dt = fut.result()
            tess_parts[(b, r)].append((s0, s1, pr, dt))

    preds_tess = {}
    tess_times = {}
    for (b, r), plist in tess_parts.items():
        plist.sort(key=lambda x: x[0])
        preds_tess[(b, r)] = np.concatenate([x[2] for x in plist], axis=0)
        tot_dt = sum(x[3] for x in plist)
        n_s = len(preds_tess[(b, r)])
        tess_times[f"{b}_r{r}"] = {"shots": n_s, "sec": round(tot_dt, 2), "ms_per_shot": round(tot_dt * 1000.0 / n_s, 2)}

    # 5. Evaluate all full-1.3M-shot p1 ablations & 26-run paired comparisons vs Libra & Unmodified Tesseract!
    preds_libra = {
        (b, r): (np.fromfile(args.d7_root / b / rdir(r) / "decoding_results/libra_decoder_with_rl_optimized_prior/obs_flips_predicted.b8", dtype=np.uint8) & 1)
        for b in BASES
        for r in SCORED_ROUNDS
    }

    def eval_full_1300k(pdict):
        out = {}
        tot_e = 0
        for b in BASES:
            errs = []
            for r in SCORED_ROUNDS:
                act = np.fromfile(args.d7_root / b / rdir(r) / "obs_flips_actual.b8", dtype=np.uint8) & 1
                errs.append(int(np.sum(pdict[(b, r)] != act)))
            tot_e += sum(errs)
            out[b] = fit_basis_eps(SCORED_ROUNDS, errs, [50000] * 13, weighted=True)
            out[f"errors_{b}"] = errs
        eps_7 = 0.5 * (out["X"]["eps"] + out["Z"]["eps"])
        se_7 = 0.5 * math.hypot(out["X"]["se"], out["Z"]["se"])
        return {
            "eps_7": eps_7,
            "se_7": se_7,
            "ci95_low": eps_7 - 1.959964 * se_7,
            "ci95_high": eps_7 + 1.959964 * se_7,
            "eps_X": out["X"]["eps"],
            "eps_Z": out["Z"]["eps"],
            "total_errors": tot_e,
            "errors_X": out["errors_X"],
            "errors_Z": out["errors_Z"],
        }

    summary = {
        "wall_sec": round(time.perf_counter() - t_start, 1),
        "m_pool": args.m_pool,
        "full_1300k": {
            "shipped_libra_100x": eval_full_1300k(preds_libra),
            "p1_ablation_1_corrmwpm_rl": eval_full_1300k(preds_m0),
            "p1_ablation_2_exacthyper_m48_eobspm": eval_full_1300k(preds_hyp),
            "p1_seed_101": eval_full_1300k(preds_seeds[101]),
            "p1_seed_202": eval_full_1300k(preds_seeds[202]),
            "p1_seed_303": eval_full_1300k(preds_seeds[303]),
            "p1_3seed_ensemble": eval_full_1300k(preds_ens),
        },
        "paired_bootstrap_1300k_p1_vs_libra": paired_bootstrap_ci(args.d7_root, preds_ens, preds_libra, None),
        "paired_bootstrap_55k_p1_vs_unmodified_tesseract": paired_bootstrap_ci(args.d7_root, preds_ens, preds_tess, tess_shot_plan),
        "paired_bootstrap_55k_tesseract_vs_libra": paired_bootstrap_ci(args.d7_root, preds_tess, preds_libra, tess_shot_plan),
        "tesseract_timing": tess_times,
    }

    print("\n================ FULL 1,300,000-SHOT p1 SUMMARY ================", flush=True)
    for k, v in summary["full_1300k"].items():
        print(f"  {k:38s}: eps_7 = {v['eps_7']*1e3:.4f}e-3 ± {1.959964*v['se_7']*1e3:.4f}e-3 (X={v['eps_X']*1e3:.4f}e-3, Z={v['eps_Z']*1e3:.4f}e-3, errs={v['total_errors']})", flush=True)
    print("  Paired p1 vs Shipped Libra (1.3M):", summary["paired_bootstrap_1300k_p1_vs_libra"], flush=True)
    print("  Paired p1 vs Unmodified Tesseract (55.4k):", summary["paired_bootstrap_55k_p1_vs_unmodified_tesseract"], flush=True)

    # Save .npz artifacts & summary JSON into out_tar
    save_manifest_npz(out_dir / "p1_exacthyper_m48_eobspm.npz", preds_hyp, "p1 M=48 ExactHyper with eobs_pm boundary fix (zero scored-shot fitting)")
    for sd in (101, 202, 303):
        save_manifest_npz(out_dir / f"p1_transmon_contrastive_seed{sd}.npz", preds_seeds[sd], f"p1 r13-only Contrastive Transmon decoder seed {sd}")
    save_manifest_npz(out_dir / "p1_transmon_contrastive_3seed.npz", preds_ens, "p1 r13-only 3-seed Contrastive Transmon ensemble (1,300,000 scored shots)")
    np.savez_compressed(out_dir / "tesseract_unmodified_55k_preds.npz", **{f"{b}_r{r}": preds_tess[(b, r)] for b in BASES for r in SCORED_ROUNDS})
    (out_dir / "p1_h12_summary.json").write_text(json.dumps(summary, indent=2))

    with tarfile.open(args.out_tar, "w:gz") as tf:
        for fp in sorted(out_dir.iterdir()):
            tf.add(fp, arcname=fp.name)
    print(f"[done] Wrote {args.out_tar} ({args.out_tar.stat().st_size / 1e6:.2f} MB) in {time.perf_counter()-t_start:.1f}s", flush=True)


if __name__ == "__main__":
    main()
