#!/usr/bin/env python3
"""
Willow v2.1 Causal Full-Lambda Benchmark: Vectorized 100% Causal Streaming Online Spitz DEM.

Design invariants (ZERO leakage, ZERO hardcoded acquisition boundaries, ZERO labels):
  1. Uses ONLY `detection_events.b8` (syndromes) from strictly past shots `t < t_block`.
  2. Block 0 (`[0, B)`) uses the unmodified static reference DEM (`RL_OPT`).
  3. Block `k >= 1` (`[k*B, min((k+1)*B, N))`) fits a Spitz + IPF DEM using ONLY shots `< k*B`
     under either:
       - `mode="window"`: sliding window `[max(0, k*B - W), k*B)`
       - `mode="ema"`: causal exponential moving average with half-life `H` (shots) and optional
         purely causal jump-reset (`jump_thresh > 0`: resets a detector's/global buffer if the latest
         block's mean shifts by `> jump_thresh`, e.g. D56 bistable TLS 0.18 -> 0.80!).
  4. Vectorized with NumPy (`np.bincount` / matrix-free gather) — matches `fit_stationary_spitz_dem`
     reference to `< 1e-6` when `signed_den=False`, and also supports exact algebraic `signed_den=True`
     (`abs(den) >= 0.08`, preserving exact positive Spitz edge probability even when `mu_u > 0.5`!).
  5. Works generically on ANY surface-code distance `d in {3, 5, 7}` (extracts `n_stabs` directly from
     the Stim circuit, never hardcoding `48`).
"""
from __future__ import annotations

from collections import defaultdict
from typing import Dict, List, Optional, Tuple

import numpy as np
import stim


def extract_circuit_det_ts(
    circ: stim.Circuit,
    r_tot: int,
    expected_d: Optional[int] = None,
    dem_check: Optional[stim.DetectorErrorModel] = None,
) -> Tuple[np.ndarray, int]:
    """
    Extract `(t_idx, stab_idx)` for every detector in a Stim surface-code memory circuit,
    working generically for `d = 3, 5, 7` (guards M/MR/MX/MZ; returns `(det_ts[V, 2], n_stabs)`).
    Optionally asserts `n_stabs == d*d - 1` and exact `t` alignment against `dem_check.get_detector_coordinates()`.
    """
    meas_qubits: List[int] = []
    det_to_ts: List[Tuple[int, int]] = []
    n_stabs = 0
    for inst in circ.flattened():
        if inst.name in ("M", "MR", "MX", "MZ", "MRX", "MRZ"):
            for t in inst.targets_copy():
                if t.is_qubit_target:
                    meas_qubits.append(t.value)
        elif inst.name == "DETECTOR":
            cur_m = len(meas_qubits)
            recs = [cur_m + t.value for t in inst.targets_copy() if t.is_measurement_record_target]
            if n_stabs == 0:
                n_stabs = cur_m
            anc_limit = n_stabs * r_tot
            anc_recs = [m for m in recs if m < anc_limit]
            data_recs = [m for m in recs if m >= anc_limit]
            if len(anc_recs) == 1 and len(data_recs) == 0:
                t_idx, s_idx = 0, anc_recs[0] % n_stabs
            elif len(anc_recs) == 2 and len(data_recs) == 0:
                m_hi = max(anc_recs)
                t_idx, s_idx = m_hi // n_stabs, m_hi % n_stabs
            else:
                t_idx, s_idx = r_tot, anc_recs[0] % n_stabs
            det_to_ts.append((t_idx, s_idx))
    det_ts = np.asarray(det_to_ts, dtype=np.int32)
    if expected_d is not None:
        exp_stabs = expected_d * expected_d - 1
        assert n_stabs == exp_stabs, f"n_stabs mismatch for d={expected_d}: got {n_stabs} != {exp_stabs}"
    if dem_check is not None:
        assert det_ts.shape[0] == dem_check.num_detectors, f"det_ts rows {det_ts.shape[0]} != DEM {dem_check.num_detectors}"
        dcoords = dem_check.get_detector_coordinates()
        t_diffs = [abs(int(det_ts[u, 0]) - int(round(dcoords[u][2]))) for u in range(det_ts.shape[0])]
        max_td = max(t_diffs) if t_diffs else 0
        assert max_td == 0, f"t_mm != 0 vs DEM detector coordinates: max_diff={max_td}"
    return det_ts, n_stabs


def _t_zone(t: int, r_tot: int) -> int:
    if t == 0:
        return 0
    if t == 1:
        return 1
    if t == r_tot - 1:
        return 3
    if t == r_tot:
        return 4
    return 2


class VectorizedSpitzFitter:
    """Precompiles static DEM topology so each online causal block update runs in milliseconds."""

    def __init__(self, dem_ref: stim.DetectorErrorModel, det_ts: np.ndarray, r_tot: int):
        self.dem_ref = dem_ref
        self.det_ts = det_ts
        self.r_tot = r_tot
        self.V = dem_ref.num_detectors
        assert det_ts.shape[0] == self.V, f"det_ts rows {det_ts.shape[0]} != DEM V {self.V}"

        zones = np.array([_t_zone(int(det_ts[u, 0]), r_tot) for u in range(self.V)], dtype=np.int32)
        stabs = det_ts[:, 1].astype(np.int32)
        ts_col = det_ts[:, 0].astype(np.int32)

        # Compact detector pool group IDs for vectorized mu_pooled
        k1_map: Dict[Tuple[int, int], int] = {}
        det_grp = np.empty(self.V, dtype=np.int32)
        for u in range(self.V):
            k1 = (int(zones[u]), int(stabs[u]))
            gid = k1_map.get(k1)
            if gid is None:
                gid = len(k1_map)
                k1_map[k1] = gid
            det_grp[u] = gid
        self.det_grp = det_grp
        self.n_grp = len(k1_map)
        self.grp_cnt = np.bincount(det_grp, minlength=self.n_grp).astype(np.float64)

        # Parse flattened DEM instructions once
        self.inst_is_err = []
        self.inst_targets = []
        self.inst_non_err = []
        err_p = []
        err_ds: List[Tuple[int, ...]] = []
        edges2_set = set()
        pair_all_mechs: Dict[Tuple[int, int], List[int]] = defaultdict(list)

        det_m_d, det_m_i = [], []
        eid = 0
        for inst in dem_ref.flattened():
            if inst.type != "error":
                self.inst_is_err.append(False)
                self.inst_non_err.append(inst)
                self.inst_targets.append(None)
                continue
            p = float(inst.args_copy()[0])
            targs = inst.targets_copy()
            ds = tuple(sorted({t.val for t in targs if t.is_relative_detector_id()}))
            self.inst_is_err.append(True)
            self.inst_non_err.append(None)
            self.inst_targets.append(targs)
            err_p.append(p)
            err_ds.append(ds)
            for u in ds:
                det_m_d.append(u)
                det_m_i.append(eid)
            if len(ds) == 2:
                edges2_set.add(ds)
            for i in range(len(ds)):
                for j in range(i + 1, len(ds)):
                    pair_all_mechs[(ds[i], ds[j])].append(eid)
            eid += 1

        self.n_err = eid
        self.base_p = np.asarray(err_p, dtype=np.float64)
        self.det_m_d = np.asarray(det_m_d, dtype=np.int32)
        self.det_m_i = np.asarray(det_m_i, dtype=np.int32)
        self.err_deg = np.array([len(ds) for ds in err_ds], dtype=np.int32)

        # Pair motif tables
        e2_list = sorted(edges2_set)
        self.u_a = np.array([e[0] for e in e2_list], dtype=np.int32)
        self.v_a = np.array([e[1] for e in e2_list], dtype=np.int32)
        self.n_e2 = len(e2_list)

        pair_to_idx = {e: k for k, e in enumerate(e2_list)}
        mkey_map: Dict[Tuple[int, int, int, int, int], int] = {}
        e2_motif = np.empty(self.n_e2, dtype=np.int32)
        e2_ps_ref = np.empty(self.n_e2, dtype=np.float64)
        for k, (u, v) in enumerate(e2_list):
            tu, tv = int(ts_col[u]), int(ts_col[v])
            su, sv = int(stabs[u]), int(stabs[v])
            zu, zv = int(zones[u]), int(zones[v])
            mkey = (zu, zv, tv - tu, su, sv) if (tu, su) <= (tv, sv) else (zv, zu, tu - tv, sv, su)
            mid = mkey_map.get(mkey)
            if mid is None:
                mid = len(mkey_map)
                mkey_map[mkey] = mid
            e2_motif[k] = mid
            x_ref = 1.0
            for mi in pair_all_mechs[(u, v)]:
                x_ref *= (1.0 - 2.0 * self.base_p[mi])
            e2_ps_ref[k] = max(1e-6, 0.5 * (1.0 - x_ref))
        self.e2_motif = e2_motif
        self.n_motifs = len(mkey_map)
        self.e2_ps_ref = e2_ps_ref
        self.motif_ref_sum = np.bincount(e2_motif, weights=e2_ps_ref, minlength=self.n_motifs)
        self.motif_cnt = np.bincount(e2_motif, minlength=self.n_motifs).astype(np.float64)
        self.motif_ps_avg = np.maximum(1e-6, self.motif_ref_sum / np.maximum(1.0, self.motif_cnt))

        # Precompile 2-body and >=3-body mechanism motif links
        e2_mech_idx, e2_mech_mid = [], []
        h_mech_idx, h_mech_mid = [], []
        for i, ds in enumerate(err_ds):
            if len(ds) == 2:
                k = pair_to_idx.get(ds)
                if k is not None:
                    e2_mech_idx.append(i)
                    e2_mech_mid.append(int(e2_motif[k]))
            elif len(ds) >= 3:
                for a in range(len(ds)):
                    for b in range(a + 1, len(ds)):
                        k = pair_to_idx.get((ds[a], ds[b]))
                        if k is not None:
                            h_mech_idx.append(i)
                            h_mech_mid.append(int(e2_motif[k]))
        self.e2_mech_idx = np.asarray(e2_mech_idx, dtype=np.int32)
        self.e2_mech_mid = np.asarray(e2_mech_mid, dtype=np.int32)
        self.h_mech_idx = np.asarray(h_mech_idx, dtype=np.int32)
        self.h_mech_mid = np.asarray(h_mech_mid, dtype=np.int32)
        self.h_mech_cnt = np.bincount(self.h_mech_idx, minlength=self.n_err).astype(np.float64)

        # Pre-flatten `err_idx` -> detector links for fast IPF
        self.err_has_det = self.err_deg > 0

        # Precompute exact `stim` text template lines for blazing-fast DEM reconstruction!
        self._err_suffixes = []
        self._all_err_positions = []
        self._prefix_lines = []
        for flag, non_err, targs in zip(self.inst_is_err, self.inst_non_err, self.inst_targets):
            if not flag:
                self._prefix_lines.append((len(self._all_err_positions), str(non_err)))
            else:
                parts = []
                for t in targs:
                    if t.is_separator():
                        parts.append("^")
                    elif t.is_relative_detector_id():
                        parts.append(f"D{t.val}")
                    elif t.is_logical_observable_id():
                        parts.append(f"L{t.val}")
                self._all_err_positions.append(len(self._err_suffixes))
                self._err_suffixes.append(" ".join(parts))

    def fit_probs_from_means(
        self,
        mu_raw_in: np.ndarray,
        c_emp: np.ndarray,
        n_eff: float,
        scale_34_power: float = 0.6,
        ipf_iters: int = 8,
        prior_frames: float = 120.0,
        signed_den: bool = False,
        mu_clamp: float = 0.485,
        ratio_lo: float = 0.20,
        ratio_hi: float = 6.5,
    ) -> np.ndarray:
        mu_raw = np.clip(mu_raw_in.astype(np.float64), 1e-6, 0.99)
        grp_sum = np.bincount(self.det_grp, weights=mu_raw, minlength=self.n_grp)
        mu_pooled = (grp_sum / self.grp_cnt)[self.det_grp]

        den_raw = 1.0 - 2.0 * mu_raw[self.u_a] - 2.0 * mu_raw[self.v_a] + 4.0 * c_emp
        cov = c_emp - mu_raw[self.u_a] * mu_raw[self.v_a]
        if signed_den:
            # Exact algebraic Spitz identity holds even when mu_u > 0.5 (e.g., D56=0.80);
            # guard only near the singularity |den| < 0.08!
            safe_mask = np.abs(den_raw) >= 0.08
            pe = np.where(safe_mask, np.maximum(0.0, cov / np.where(safe_mask, den_raw, 1.0)), self.e2_ps_ref)
            pe = np.minimum(0.45, pe)
        else:
            den_e = np.maximum(0.08, den_raw)
            pe = np.maximum(0.0, cov / den_e)

        pe_sum = np.bincount(self.e2_motif, weights=pe, minlength=self.n_motifs)
        pe_avg = pe_sum / np.maximum(1.0, self.motif_cnt)
        # Match motif pooling: each motif pools `motif_cnt[m]` edges x `n_eff` shots!
        n_eff_m = n_eff * np.maximum(1.0, self.motif_cnt)
        pshr = (n_eff_m * pe_avg + prior_frames * self.motif_ps_avg) / (n_eff_m + prior_frames)
        motif_ratio = np.clip(pshr / self.motif_ps_avg, ratio_lo, ratio_hi)

        cur_p = self.base_p.copy()
        if len(self.e2_mech_idx) > 0:
            p2 = self.base_p[self.e2_mech_idx]
            odds2 = (p2 / np.maximum(1e-12, 1.0 - p2)) * motif_ratio[self.e2_mech_mid]
            cur_p[self.e2_mech_idx] = np.clip(odds2 / (1.0 + odds2), 1e-8, 0.49)
        if len(self.h_mech_idx) > 0 and scale_34_power > 0.0:
            log_sum = np.bincount(self.h_mech_idx, weights=np.log(motif_ratio[self.h_mech_mid]), minlength=self.n_err)
            hm = self.h_mech_cnt > 0
            g_h = np.exp((scale_34_power / np.maximum(1.0, self.h_mech_cnt[hm])) * log_sum[hm])
            ph = self.base_p[hm]
            oddsh = (ph / np.maximum(1e-12, 1.0 - ph)) * g_h
            cur_p[hm] = np.clip(oddsh / (1.0 + oddsh), 1e-8, 0.49)

        mu_tgt = np.minimum(mu_clamp, mu_pooled)
        for _ in range(ipf_iters):
            log_prod = np.bincount(
                self.det_m_d,
                weights=np.log(np.maximum(1e-12, 1.0 - 2.0 * cur_p[self.det_m_i])),
                minlength=self.V,
            )
            pmod = np.maximum(1e-6, 0.5 * (1.0 - np.exp(log_prod)))
            dscale = np.clip(mu_tgt / pmod, 0.25, 3.5)
            log_ds_sum = np.bincount(
                self.det_m_i,
                weights=np.log(dscale[self.det_m_d]),
                minlength=self.n_err,
            )
            m = self.err_has_det
            g_ipf = np.exp((0.80 / np.maximum(1.0, self.err_deg[m])) * log_ds_sum[m])
            odds = (cur_p[m] / np.maximum(1e-12, 1.0 - cur_p[m])) * g_ipf
            cur_p[m] = np.clip(odds / (1.0 + odds), 1e-8, 0.49)

        return cur_p

    def probs_to_dem(self, cur_p: np.ndarray) -> stim.DetectorErrorModel:
        # Build flat DEM string once — ~10x faster than Python `out.append(...)` loop on r=250!
        lines: List[str] = []
        p_idx = 0
        for pos, txt in self._prefix_lines:
            while p_idx < pos:
                lines.append(f"error({float(cur_p[p_idx]):.9g}) {self._err_suffixes[p_idx]}")
                p_idx += 1
            lines.append(txt)
        while p_idx < self.n_err:
            lines.append(f"error({float(cur_p[p_idx]):.9g}) {self._err_suffixes[p_idx]}")
            p_idx += 1
        return stim.DetectorErrorModel("\n".join(lines))

    def fit_dem_from_shots(self, dets_past: np.ndarray, **kwargs) -> Tuple[stim.DetectorErrorModel, np.ndarray]:
        mu_raw = dets_past.mean(axis=0, dtype=np.float64)
        c_emp = np.mean(dets_past[:, self.u_a] & dets_past[:, self.v_a], axis=0, dtype=np.float64)
        probs = self.fit_probs_from_means(mu_raw, c_emp, float(dets_past.shape[0]), **kwargs)
        return self.probs_to_dem(probs), probs


def build_causal_dem_schedule(
    fitter: VectorizedSpitzFitter,
    dets_u8: np.ndarray,
    block_size: int = 1000,
    mode: str = "window",
    window_size: int = 5000,
    ema_halflife: float = 2000.0,
    jump_reset_thresh: float = 0.0,
    prior_frames: float = 120.0,
    scale_34_power: float = 0.6,
    ipf_iters: int = 8,
    signed_den: bool = True,
    return_dems: bool = True,
) -> List[Tuple[int, int, Optional[stim.DetectorErrorModel], Optional[np.ndarray]]]:
    """
    Strictly causal streaming online Spitz DEM schedule.
    - Block 0 `[0, block_size)`: uses unmodified static `dem_ref` (`probs=None`).
    - Block `k >= 1` `[s0, s1)`: updated ONLY from `dets_u8[:s0]`.
      Never reads `dets_u8[s0:]` under ANY branch!
    """
    N = dets_u8.shape[0]
    out = []
    mu_state: Optional[np.ndarray] = None
    c_state: Optional[np.ndarray] = None
    n_eff = 0.0
    decay_base = 0.5 ** (block_size / max(1.0, ema_halflife)) if mode == "ema" else 0.0

    for s0 in range(0, N, block_size):
        s1 = min(N, s0 + block_size)
        if s0 == 0:
            out.append((s0, s1, fitter.dem_ref if return_dems else None, fitter.base_p.copy()))
            continue

        prev_lo = max(0, s0 - block_size)
        prev_blk = dets_u8[prev_lo:s0]
        nb = float(prev_blk.shape[0])

        if mode == "window":
            w_lo = max(0, s0 - window_size)
            past_win = dets_u8[w_lo:s0]
            mu_use = past_win.mean(axis=0, dtype=np.float64)
            c_use = (past_win[:, fitter.u_a] & past_win[:, fitter.v_a]).mean(axis=0, dtype=np.float64)
            n_use = float(past_win.shape[0])
        elif mode == "ema":
            mu_b = prev_blk.mean(axis=0, dtype=np.float64)
            c_b = (prev_blk[:, fitter.u_a] & prev_blk[:, fitter.v_a]).mean(axis=0, dtype=np.float64)
            if mu_state is None:
                mu_state = mu_b.copy()
                c_state = c_b.copy()
                n_eff = nb
            else:
                if jump_reset_thresh > 0.0 and float(np.max(np.abs(mu_b - mu_state))) > jump_reset_thresh:
                    # Purely causal step-change detector (e.g. D56 TLS flip 0.18 -> 0.80)
                    mu_state = mu_b.copy()
                    c_state = c_b.copy()
                    n_eff = nb
                else:
                    dec = decay_base if nb == block_size else (0.5 ** (nb / max(1.0, ema_halflife)))
                    mu_state = dec * mu_state + (1.0 - dec) * mu_b
                    c_state = dec * c_state + (1.0 - dec) * c_b
                    n_eff = dec * n_eff + nb
            mu_use, c_use, n_use = mu_state, c_state, n_eff
        else:
            raise ValueError(f"Unknown mode: {mode}")

        probs = fitter.fit_probs_from_means(
            mu_use, c_use, n_use,
            scale_34_power=scale_34_power,
            ipf_iters=ipf_iters,
            prior_frames=prior_frames,
            signed_den=signed_den,
        )
        dem_k = fitter.probs_to_dem(probs) if return_dems else None
        out.append((s0, s1, dem_k, probs))
    return out


def count_causal_jump_resets(dets_u8: np.ndarray, block_size: int, ema_halflife: float, jump_reset_thresh: float) -> int:
    """Counts exact number of causal jump-reset triggers matching `build_causal_dem_schedule` (diagnostic only)."""
    if jump_reset_thresh <= 0.0:
        return 0
    N = dets_u8.shape[0]
    mu_state = None
    resets = 0
    dec = 0.5 ** (block_size / max(1.0, ema_halflife))
    for s0 in range(block_size, N, block_size):
        prev = dets_u8[max(0, s0 - block_size) : s0]
        mu_b = prev.mean(axis=0, dtype=np.float64)
        if mu_state is None:
            mu_state = mu_b.copy()
        elif float(np.max(np.abs(mu_b - mu_state))) > jump_reset_thresh:
            mu_state = mu_b.copy()
            resets += 1
        else:
            d = dec if prev.shape[0] == block_size else (0.5 ** (prev.shape[0] / max(1.0, ema_halflife)))
            mu_state = d * mu_state + (1.0 - d) * mu_b
    return resets
