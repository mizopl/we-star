"""optimizer.py - Persistent Single-Process Multi-Phase Stellarator Optimizer (`ENGINE v2`).

Fixes verified R14 forensic bottlenecks:
  - Fixed Trust-Region Calibration (`1.35x` ONLY on `alpha == 1.0`, hold on `0.5`,
    `0.65x` on `0.25`, `0.45x` on `<= 0.125` or reject)
  - Full-box `should_skip_f14` (`rf13`, `A13`, `L13`, `L13/A13`, `fc13`, `mir13`, `well13`)
  - Auto `Mirror-Guard` (`mir > 0.235` -> `scale_exp=1.45, hi_curv_cap=0.78, buf_mir=0.2440` + `g70`)
  - Drift-adaptive cold re-anchor (`every in [5, 16]`, refreshes `phiedge`, drops stale milestones)
  - Coupled `(L_min, L_bulk)` plateau lifting (`bulk_lift`: `beta_bulk` on `+1` scalar row)
  - Minimax-Feasibility HiGHS LP `feas_recover` (`P1_TARGETS=[0.2515,-3.555,0.2485,0.893,0.0011]`)
  - Persistent single-process phase chaining (`sawtooth`, `run_phases`) + atomic `.ckpt` + `top_bank`
"""
from __future__ import annotations

import gc
import json
import math
import os
import sys
import time
from dataclasses import dataclass, field
from typing import Any

import numpy as np

from . import step_solvers as SS
from . import vmec_adjoint as VA

# Default R14/R15 buffered MHD targets (climb/down_a/bulk_lift)
DEFAULT_BUF_MHD = (0.2512, -3.5350, 0.2465, 0.8850, 0.00110)
# Relaxed P1 targets for A < 7.0 Minimax-Feasibility rescue (ENGINE_V2_HANDOFF §1)
P1_RELAXED_MHD_TARGETS = (0.2515, -3.5550, 0.2485, 0.8930, 0.00110)
# Default S2B buffered targets
DEFAULT_BUF_S2B = (0.2480, -3.9638, 0.20183, 5.045)

GRID_MULT_LOCKED = 1  # Phantom sub-Nyquist valleys permanently banned


def load_seed_boundary(seed_json: str, seed_tag: str = "") -> tuple[str, str]:
    raw = json.load(open(seed_json))
    if isinstance(raw, dict):
        if seed_tag and seed_tag in raw and isinstance(raw[seed_tag], str):
            return raw[seed_tag], f"{os.path.basename(seed_json)}[{seed_tag}]"
        if "winners" in raw:
            it = next(w for w in raw["winners"] if w.get("tag") == seed_tag) if seed_tag else raw["winners"][-1]
            return it["boundary_json"], f"{os.path.basename(seed_json)}[{it.get('tag')}]"
        if "banked" in raw and seed_tag:
            it = next(w for w in raw["banked"] if w.get("tag") == seed_tag)
            return it["boundary_json"], f"{os.path.basename(seed_json)}[{seed_tag}]"
        if "best_boundary_json" in raw and isinstance(raw["best_boundary_json"], str):
            return raw["best_boundary_json"], os.path.basename(seed_json)
        if "best_L_boundary_json" in raw and isinstance(raw["best_L_boundary_json"], str):
            return raw["best_L_boundary_json"], os.path.basename(seed_json)
        if "boundary_json" in raw and isinstance(raw["boundary_json"], str):
            return raw["boundary_json"], os.path.basename(seed_json)
        if "r_cos" in raw:
            return json.dumps(raw), os.path.basename(seed_json)
    raise ValueError(f"Could not extract boundary_json from {seed_json} (tag={seed_tag})")


def update_trust_fixed(trust: float, alpha: float | None, trust_min: float, trust_max: float) -> float:
    """Fixed trust-region calibration (kills R14's 69.4% post-`alpha=0.5` collapse!)."""
    if alpha is None:
        return max(trust_min, trust * 0.45)
    if alpha >= 0.99:
        return min(trust_max, trust * 1.35)
    if alpha >= 0.49:
        return trust  # hold on 0.5!
    if alpha >= 0.24:
        return max(trust_min, trust * 0.65)
    return max(trust_min, trust * 0.45)


def is_safe_box(problem: str, sc: dict[str, float], rf: float, cfg: EngineV2Config) -> bool:
    if problem == "mhd_stable":
        return (
            rf <= cfg.safe_feas_max
            and sc["well"] >= cfg.safe_well_min
            and sc["flux_comp_exact"] <= cfg.safe_fc_max
            and sc["mirror_exact"] <= cfg.safe_mir_max
        )
    return rf <= cfg.safe_feas_max and sc["mirror_exact"] <= cfg.safe_mir_max


def buf_viol_norm(problem: str, sc: dict[str, float], tgt_np: np.ndarray) -> float:
    c = VA.raw_cons(problem, sc, tgt_np)
    return float(np.linalg.norm(np.maximum(c[1:], 0.0)))


def needs_forced_recenter(problem: str, sc: dict[str, float], cfg: EngineV2Config) -> bool:
    if problem == "mhd_stable":
        return (sc["log10_qi"] > cfg.recenter_qi) or (sc["flux_comp_exact"] > cfg.recenter_fc)
    return sc["log10_qi"] > cfg.recenter_qi


def should_skip_f14(
    *,
    problem: str,
    mode: str,
    cur_safe: bool,
    rf_cur: float,
    A_cur: float,
    L_cur: float,
    cur_A_max: float,
    sc13: dict[str, float],
    rf13: float,
    cfg: EngineV2Config,
    force_rec: bool = False,
) -> tuple[bool, str]:
    """Full-box `f13` early-reject filter (`rf13, A13, L13, L13/A13, fc13, mir13, well13`)."""
    A13 = float(sc13["aspect"])
    L13 = float(sc13["l_grad_b_hard"])
    if not (math.isfinite(A13) and math.isfinite(L13) and math.isfinite(rf13)):
        return True, "f13_nan"
    if not cur_safe:
        if mode == "feas_recover" and rf13 > rf_cur + 0.0008:
            return True, f"f13_rf={rf13:.4f}>cur"
        if rf13 > max(0.030, rf_cur + 0.015):
            return True, f"f13_rf={rf13:.4f}"
        return False, ""

    if rf13 > cfg.safe_feas_max + 0.0020:
        return True, f"f13_rf={rf13:.4f}"
    if A13 < cfg.A_min - 0.005:
        return True, f"f13_A={A13:.4f}<Amin"
    if mode in ("climb", "bulk_lift") and A13 > cur_A_max + 0.005:
        return True, f"f13_A={A13:.4f}>Amax"
    if mode == "down_a" and (not force_rec) and A13 > A_cur - 0.002:
        return True, f"f13_A={A13:.4f}>Acur"
    if not force_rec:
        if mode == "climb" and L13 < L_cur - 0.010:
            return True, f"f13_L={L13:.4f}<Lcur"
        if mode == "down_a":
            la_floor = max(cfg.min_la, (L_cur / max(A_cur, 1e-12)) - 0.015) - 0.003
            if (L13 / max(A13, 1e-12)) < la_floor:
                return True, f"f13_LA={L13/A13:.4f}<{la_floor:.4f}"
        if problem == "mhd_stable":
            if float(sc13["flux_comp_exact"]) > cfg.safe_fc_max + 0.0015:
                return True, f"f13_fc={sc13['flux_comp_exact']:.4f}"
            if float(sc13["well"]) < cfg.safe_well_min - 0.0002:
                return True, f"f13_w={sc13['well']:.5f}"
        if float(sc13["mirror_exact"]) > cfg.safe_mir_max + 0.0010:
            return True, f"f13_mir={sc13['mirror_exact']:.4f}"
    return False, ""


def apply_mirror_guard(sc: dict[str, float], cfg: EngineV2Config) -> tuple[bool, float, float, float]:
    """Auto Mirror-Guard: tighten mirror buffer without amplifying `|n|=11..14` ripple modes
    (disabled in `feas_recover` so `buf_mir` does not starve the binding `qi` violation)."""
    if cfg.mode != "feas_recover" and sc["mirror_exact"] > 0.235 and cfg.auto_mirror_guard:
        return True, max(1.85, min(float(cfg.scale_exp), 2.0)), min(float(cfg.hi_curv_cap), 0.60), min(float(cfg.buf_mir), float(cfg.mg_buf_mir))
    return False, cfg.scale_exp, cfg.hi_curv_cap, cfg.buf_mir


def prefer_cushion_pick(
    rft: float,
    t_bnorm: float,
    Lt: float,
    best_rf: float,
    best_bnorm: float,
    best_L: float,
) -> bool:
    """Two-tier cushion-first comparator for `feas_recover` winner selection:
      1. Prefer `rf <= 1e-6` (`rf == 0`) over any `rf > 1e-6`.
      2. When both `rf > 1e-6`: strictly lower `rf`, ties by lower `t_bnorm`, then higher `Lt`.
      3. When both `rf <= 1e-6`: strictly lower `t_bnorm` (deepest `qi`/`mir` Linux cushion),
         breaking ties within `1e-5` by higher `Lt`.
    """
    t_zero = rft <= 1e-6
    b_zero = best_rf <= 1e-6
    if t_zero != b_zero:
        return t_zero
    if not t_zero:
        if rft < best_rf - 1e-6:
            return True
        if rft > best_rf + 1e-6:
            return False
        if t_bnorm < best_bnorm - 1e-5:
            return True
        if t_bnorm > best_bnorm + 1e-5:
            return False
        return Lt > best_L + 1e-4
    if t_bnorm < best_bnorm - 1e-5:
        return True
    if t_bnorm > best_bnorm + 1e-5:
        return False
    return Lt > best_L + 1e-4


def evaluate_acceptance(
    *,
    mode: str,
    A_cur: float,
    L_cur: float,
    Lmed_cur: float,
    rf_cur: float,
    cur_safe: bool,
    cur_bnorm: float,
    force_recenter: bool,
    At: float,
    Lt: float,
    Lmed_t: float,
    rft: float,
    t_safe: bool,
    t_bnorm: float,
    A_max: float,
    A_min: float,
    A_goal: float,
    min_la: float = 0.0,
    max_L_drop_bulk: float = 0.20,
    bulk_min_la_gain: float = 1e-4,
    feas_max_viol_cur: float = 0.0,
    feas_max_viol_t: float = 0.0,
    feas_cap_recover: float = 0.0085,
) -> tuple[bool, str]:
    """Pure decision logic across all modes (directly unit-testable)."""
    if mode == "feas_recover":
        # Strictly drive real feasibility down without letting `rf` worsen or `A` drift above `A_max`
        if At < A_min:
            return False, "below_A_min"
        if At > A_max:
            return False, "above_A_max"
        if rft < rf_cur - 1e-5:
            return True, "feas_rf"
        if feas_max_viol_t < feas_max_viol_cur - 2e-5 and rft <= rf_cur + 1e-5:
            return True, "feas_mmx"
        if t_bnorm < cur_bnorm - 2e-5 and rft <= rf_cur + 1e-5:
            return True, "feas_bnorm"
        return False, "reject_feas"

    if At < A_min:
        return False, "below_A_min"

    if mode == "bulk_lift":
        if At > A_max:
            return False, "above_A_max"
        cur_lma = Lmed_cur / max(A_cur, 1e-12)
        t_lma = Lmed_t / max(At, 1e-12)
        if t_safe and Lt >= L_cur - max_L_drop_bulk and t_lma > cur_lma + bulk_min_la_gain:
            return True, "bulk_lift"
        if t_safe and Lt > L_cur + 0.015 and t_lma >= cur_lma - 2e-4:
            return True, "bulk_min_gain"
        if (not cur_safe) and (t_safe or rft < rf_cur - 1e-5 or t_bnorm < cur_bnorm - 1e-4):
            return True, "bulk_lock"
        return False, "reject_bulk"

    if mode == "down_a":
        a_gate_ok = True if A_cur > A_goal else (At <= A_max)
        if not a_gate_ok:
            return False, "above_A_max"
        la_floor = max(float(min_la), (L_cur / max(A_cur, 1e-12)) - 0.015)
        if t_safe and At < A_cur - 0.005 and (Lt / max(At, 1e-12)) >= la_floor:
            return True, "down_a"
        if force_recenter and t_safe and t_bnorm < cur_bnorm * 0.90 and At <= A_cur + 0.05 and (Lt / max(At, 1e-12)) >= la_floor:
            return True, "epi_recenter"
        if cur_bnorm > 1.2e-3 and t_safe and t_bnorm < cur_bnorm * 0.70 and At <= A_cur + 0.03 and (Lt / max(At, 1e-12)) >= la_floor:
            return True, "epi_recenter"
        if (not cur_safe) and (t_safe or t_bnorm < cur_bnorm - 1e-4 or rft < rf_cur - 1e-5):
            return True, "epi_lock"
        return False, "reject_down_a"

    # climb / el_tunnel
    if At > A_max:
        return False, "above_A_max"
    if force_recenter and t_safe and t_bnorm < cur_bnorm * 0.90 and Lt >= L_cur - 0.12:
        if Lt > L_cur + 0.002 and t_bnorm < cur_bnorm * 0.75:
            return True, "epi_climb_recenter"
        return True, "epi_recenter"
    if t_safe and Lt > L_cur + 0.002:
        return True, "epi_climb"
    if cur_bnorm > 1.2e-3 and t_safe and t_bnorm < cur_bnorm * 0.70 and Lt >= L_cur - 0.03:
        return True, "epi_recenter"
    if (not cur_safe) and (t_safe or t_bnorm < cur_bnorm - 1e-4 or rft < rf_cur - 1e-5):
        return True, "epi_lock"
    return False, "reject_climb"


@dataclass
class EngineV2Config:
    name: str = "ev2_job"
    problem: str = "mhd_stable"  # mhd_stable | simple_to_build
    mode: str = "climb"  # climb | down_a | sawtooth | bulk_lift | feas_recover | el_tunnel
    seed_json: str = ""
    seed_tag: str = ""
    out: str = ""
    ntor: int = 14
    mpol: int = 10
    grid_mult: int = 1
    ns_array: tuple[int, ...] = (25, 51, 99)
    threads: int = 3
    K: int = 64
    post_chunk: int = 1
    include_bulk_row: bool = True
    beta_bulk: float = 0.0
    max_L_drop_bulk: float = 0.20
    solver: str = "highs"  # highs | qp
    lp_trust_scale: float = 0.40
    scale_exp: float = 2.0
    hi_curv_cap: float = 0.55
    quad_reg: float = 0.020
    slack_pen: float = 4500.0
    max_dL_trust: float = 0.80
    c_margin: float = 0.0
    trust_init: float = 2.5e-3
    trust_min: float = 5.0e-5
    trust_max: float = 0.020
    A_max: float = 19.35
    A_max_stages: str = ""
    A_min: float = 9.50
    A_goal: float = 10.50
    dA_step: float = 0.16
    min_la: float = 0.0
    milestones: tuple[float, ...] = (13.5, 13.0, 12.5, 12.0, 11.5, 11.0, 10.5)
    max_iters: int = 40
    max_wall_sec: float = 900.0
    cold_reanchor_every: int = 8
    cold_reanchor_dA: float = 0.30
    exit_cold_reanchor: bool = True
    adaptive_cold_reanchor: bool = True
    f13_only: bool = False
    auto_mirror_guard: bool = True
    mg_buf_mir: float = 0.2440
    use_geom_gate: bool = True
    el_max: float = 8.5
    el_target: float | None = None
    rss_limit_mib: float = 5600.0
    qi_bias_dex: float = 0.0
    # Buffers (MHD default)
    buf_iota_min: float = DEFAULT_BUF_MHD[0]
    buf_qi: float = DEFAULT_BUF_MHD[1]
    buf_mir: float = DEFAULT_BUF_MHD[2]
    buf_fc: float = DEFAULT_BUF_MHD[3]
    buf_well: float = DEFAULT_BUF_MHD[4]
    buf_el_max: float = DEFAULT_BUF_S2B[3]
    safe_feas_max: float = 0.0050
    safe_fc_max: float = 0.8955
    safe_mir_max: float = 0.2490
    safe_well_min: float = 0.0010
    recenter_qi: float = -3.4920
    recenter_fc: float = 0.8935
    top_bank_size: int = 12
    # Feasibility-recover specifics
    feas_solver: str = "mmx_lp"  # mmx_lp | l2_mmx
    feas_recover_a_slack: float = 0.20
    feas_recover_sum_weight: float = 0.02
    feas_cap_recover: float = 0.0085
    feas_recover_prescreen: bool = False
    # Sawtooth specifics
    sawtooth_teeth: int = 3
    sawtooth_dip_iters: int = 12
    sawtooth_pol_iters: int = 6
    sawtooth_pol_da: float = 0.08
    # Bench / diagnostics
    skip_cold_k0: bool = False
    reanchor_at_end_if_k: int | None = None
    extra_tags: dict[str, Any] = field(default_factory=dict)

    def resolve_defaults(self) -> None:
        if int(self.grid_mult) != GRID_MULT_LOCKED:
            raise ValueError(f"grid_mult={self.grid_mult} is BANNED (must be {GRID_MULT_LOCKED})")
        if self.problem not in ("mhd_stable", "simple_to_build"):
            raise ValueError(f"Invalid problem={self.problem}")
        if self.mode == "feas_recover":
            # Exact 0.2.6 targets ONLY when ALL 5 buffers are still untouched DEFAULT_BUF_MHD
            # (prevents silently overwriting explicit uniform-cushion flags matching any single default!)
            if self.A_min == 9.50:
                self.A_min = 4.0
            if (self.buf_iota_min, self.buf_qi, self.buf_mir, self.buf_fc, self.buf_well) == DEFAULT_BUF_MHD:
                self.buf_iota_min = 0.2500
                self.buf_qi = -3.5000
                self.buf_mir = 0.2500
                self.buf_fc = 0.9000
                self.buf_well = 0.0000
            if self.trust_init == 2.5e-3:
                self.trust_init = 4.0e-3
            if self.hi_curv_cap == 0.55:
                self.hi_curv_cap = 0.25
            if self.scale_exp == 2.0:
                self.scale_exp = 4.0
            if self.lp_trust_scale == 0.40:
                self.lp_trust_scale = 0.35
        elif self.mode == "bulk_lift":
            if self.beta_bulk <= 0.0:
                self.beta_bulk = 0.70
            if self.scale_exp == 2.0:
                self.scale_exp = 2.50
        elif self.mode == "down_a":
            if self.min_la <= 0.0:
                self.min_la = 1.32


def parse_a_max_stages(spec: str, default_a_max: float, default_wall: float) -> list[tuple[float, float]]:
    if not spec.strip():
        return [(float(default_a_max), float(default_wall))]
    out: list[tuple[float, float]] = []
    for tok in spec.split(","):
        tok = tok.strip()
        if not tok:
            continue
        if ":" in tok:
            a_s, w_s = tok.split(":", 1)
            out.append((float(a_s), float(w_s)))
        else:
            out.append((float(tok), float(default_wall)))
    return out


class EngineV2Session:
    """Persistent compiled JAX + VMEC++ session reusable across multi-phase runs (0s JIT churn)."""

    def __init__(self, cfg: EngineV2Config, stk: dict[str, Any], init_surf: Any) -> None:
        self.cfg = cfg
        self.stk = stk
        jax = stk["jax"]
        np_ = stk["np"]
        E = stk["E"]
        self.nfp = int(init_surf.n_field_periods)
        self.mp_v = int(cfg.mpol)
        self.nt_v = int(cfg.ntor)
        self.ns_arr = tuple(int(x) for x in cfg.ns_array)
        self.ns_fin = int(self.ns_arr[-1])
        self.problem = cfg.problem

        if self.ns_fin <= 25:
            self.ftol_screen, self.ftol_true, self.ftol_adj = 1e-11, 1e-12, 1e-11
            self.niter_adj = (1500, 8000) if len(self.ns_arr) == 2 else (8000,)
            self.niter_true = (1500, 12000) if len(self.ns_arr) == 2 else (12000,)
            self.qi_cfg = (31, 201, 101, 401)
        else:
            self.ftol_screen, self.ftol_true, self.ftol_adj = 1e-13, 1e-14, 1e-13
            self.niter_adj = (2000, 2000, 20000)
            self.niter_true = (2000, 2000, 35000)
            self.qi_cfg = (45, 301, 161, 601)

        tpl_cold = E.build_vmec_template(
            init_surf, mpol=self.mp_v, ntor=self.nt_v,
            ns_array=self.ns_arr, ftol=self.ftol_screen, niter_array=self.niter_adj, delt=0.50,
        )
        tpl_cold.always_fix_m1_gauge = True
        self.modes = VA.safe_get_static_modes(tpl_cold, self.nfp, self.mp_v, self.nt_v, e_mod=E)
        tpl_warm_g = tpl_cold.model_copy(update={
            "ns_array": np_.array([self.ns_fin]),
            "ftol_array": np_.array([self.ftol_screen]),
            "niter_array": np_.array([int(self.niter_adj[-1])]),
            "always_fix_m1_gauge": True,
        })
        tpl_warm_f13 = tpl_cold.model_copy(update={
            "ns_array": np_.array([self.ns_fin]),
            "ftol_array": np_.array([self.ftol_screen]),
            "niter_array": np_.array([int(self.niter_adj[-1])]),
            "always_fix_m1_gauge": False,
        })
        tpl_warm_f14 = tpl_cold.model_copy(update={
            "ns_array": np_.array([self.ns_fin]),
            "ftol_array": np_.array([self.ftol_true]),
            "niter_array": np_.array([int(self.niter_true[-1])]),
            "always_fix_m1_gauge": False,
        })
        tpl_adj = tpl_cold.model_copy(update={
            "ns_array": np_.array([self.ns_fin]),
            "ftol_array": np_.array([self.ftol_adj]),
            "niter_array": np_.array([int(self.niter_adj[-1])]),
            "always_fix_m1_gauge": True,
        })
        self.streams = VA.DualStreamHotState(
            tpl_cold=tpl_cold,
            tpl_warm_g=tpl_warm_g,
            tpl_warm_f13=tpl_warm_f13,
            tpl_warm_f14=tpl_warm_f14,
            tpl_adj=tpl_adj,
            niter_true=self.niter_true,
            ftol_true=self.ftol_true,
            n_threads=cfg.threads,
            _vmecpp_mod=stk["_vmecpp"],
            imp026_mod=stk["imp026"],
            ns_fin=self.ns_fin,
        )

        # Build exact 0.2.6 kernels (shared across phases)
        VA.ensure_sys_paths()
        import epigraph_sqp as ES

        l_field_fn, (self.nt_grid, self.np_grid) = ES.make_l_grad_b_spatial_fn(
            self.modes["xm"], self.modes["xn"], self.modes["xm_nyq"], self.modes["xn_nyq"],
            self.nfp, self.mp_v, self.nt_v, grid_mult=GRID_MULT_LOCKED,
        )
        mirror_fn = E._make_mirror_fn(self.modes["xm_nyq"], self.modes["xn_nyq"], self.nfp, self.mp_v, self.nt_v)
        qi_fn, qi_plan = VA.make_qi_1surf_dynamic_fn(self.modes, self.nfp, self.ns_fin, self.mp_v, self.nt_v, *self.qi_cfg, stk=stk)
        self.qi_plan = qi_plan
        self.evals: dict[str, Any] = {
            "l_grid": jax.jit(l_field_fn),
            "mir": jax.jit(lambda b: mirror_fn(b, temperature=0.0)),
            "qi": jax.jit(qi_fn),
            "qi_plan": qi_plan,
        }
        fc_smooth_fn = None
        el_fn = None
        if self.problem == "mhd_stable":
            fc_smooth_fn = VA.make_flux_compression_chunked_fn(
                self.modes["xm"], self.modes["xn"], self.modes["xm_nyq"], self.modes["xn_nyq"],
                self.nfp, n_lines=65, n_points=48, sigmoid_frac=0.016, batch_size=128, stk=stk,
            )
            fc_exact_fn = VA.make_flux_compression_chunked_fn(
                self.modes["xm"], self.modes["xn"], self.modes["xm_nyq"], self.modes["xn_nyq"],
                self.nfp, n_lines=101, n_points=64, sigmoid_frac=0.0, batch_size=256, stk=stk,
            )
            self.evals["fc_exact"] = jax.jit(fc_exact_fn)
            self.evals["well"] = jax.jit(E.vacuum_well_jax)
        else:
            el_fn = E._make_max_elongation_fn(self.modes["xm"], self.modes["xn"], self.nfp, self.mp_v, self.nt_v)
            self.evals["el_exact"] = jax.jit(lambda w: el_fn(w, smooth_temp=0.0))

        self.decomp_post_vjp = VA.make_decomposed_post_vjp(
            problem=self.problem,
            template=tpl_adj,
            modes=self.modes,
            nfp=self.nfp,
            mp_v=self.mp_v,
            nt_v=self.nt_v,
            ns_orig=self.ns_fin,
            qi_fn=qi_fn,
            mirror_fn=mirror_fn,
            fc_fn=fc_smooth_fn,
            el_fn=el_fn,
            mirror_temp=0.0,
            grid_mult=GRID_MULT_LOCKED,
            chunk_size=int(cfg.post_chunk),
            include_bulk_row=bool(cfg.include_bulk_row),
            qi_takes_plan=True,
            stk=stk,
        )
        self.adj_ctx = VA.CachedAdjointContext(n_threads=cfg.threads, reuse_blocks=False, chunk_modes=120)
        _, self.mask_idx, self.mn_w, self.hi_mask = SS.build_mode_arrays(self.mp_v, self.nt_v)
        self.gate = None
        if cfg.use_geom_gate:
            try:
                import geom_gate as GG

                bundle_p = VA.PROXIMA_ROOT / "runs" / "r8_linux_gate" / "linux_gate_bundle.json"
                res_p = VA.PROXIMA_ROOT / "runs" / "r8_linux_gate" / "linux_gate_results.json"
                if not (bundle_p.exists() and res_p.exists()):
                    bundle_p = VA.PROXIMA_ROOT / "linux_gate_bundle.json"
                    res_p = VA.PROXIMA_ROOT / "linux_gate_results.json"
                if bundle_p.exists() and res_p.exists():
                    self.gate = GG.Neon5LinuxGate(str(bundle_p), str(res_p))
            except Exception:
                self.gate = None

    def check_geom(self, surf_json: str) -> tuple[bool, float, str]:
        if self.gate is None:
            return True, 0.0, "no_gate"
        g = self.gate.score(surf_json, p_min=0.0)
        e_max = float(g.get("E_max", 0.0))
        if not g.get("non_pinch", False):
            return False, e_max, "pinch"
        if int(g.get("n_cross", 1)) != 0:
            return False, e_max, f"cross={g.get('n_cross')}"
        if e_max > self.cfg.el_max:
            return False, e_max, f"el={e_max:.2f}>{self.cfg.el_max:.2f}"
        return True, e_max, "ok"

    def run_phase(self, cfg: EngineV2Config, bc_init: np.ndarray, *, seed_src: str = "", init_state: dict[str, Any] | None = None) -> dict[str, Any]:
        """Run one optimization phase reusing this compiled session."""
        cfg.resolve_defaults()
        assert bool(cfg.include_bulk_row) == bool(self.cfg.include_bulk_row), (
            f"Session compiled with include_bulk_row={self.cfg.include_bulk_row} "
            f"cannot run phase with include_bulk_row={cfg.include_bulk_row}"
        )
        t0 = time.perf_counter()
        jax, jnp, np_ = self.stk["jax"], self.stk["jnp"], self.stk["np"]
        AD, _vmecpp = self.stk["AD"], self.stk["_vmecpp"]
        E = self.stk["E"]
        nfp, mp_v, nt_v = self.nfp, self.mp_v, self.nt_v
        n_cons = 6 if self.problem == "mhd_stable" else 5
        has_bulk = bool(cfg.include_bulk_row)

        surf_0, bc = VA.ensure_trap12_validated(bc_init, nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])
        ok0, emax0, rsn0 = self.check_geom(surf_0.model_dump_json())
        if not ok0:
            raise RuntimeError(f"k=0 geom guard failed: {rsn0}")
        feas_g70_floor: float | None = None
        if cfg.mode == "feas_recover" and cfg.feas_recover_prescreen:
            pre0 = VA.prescreen_ns17_d70(surf_0.model_dump_json(), include_d50=False, g70_floor=0.05)
            if not pre0["ns17_d70_ok"]:
                raise RuntimeError(f"k=0 feas_recover ns=17 d70 prescreen failed: {pre0}")
            g70_k0 = float(pre0["g_ratio_d70"])
            feas_g70_floor = max(0.05, min(0.30, 0.85 * g70_k0))
            print(f"[{cfg.name}] FEAS_PRESCREEN k=0 g70={g70_k0:.4f} -> floor={feas_g70_floor:.4f}", flush=True)
        self.streams.refresh_phiedge(surf_0)

        a0 = max(0.025, 0.5 * (abs(float(bc[0, 1, nt_v])) + abs(float(bc[1, 1, nt_v]))))
        stages = parse_a_max_stages(cfg.A_max_stages, cfg.A_max, cfg.max_wall_sec) if cfg.mode == "climb" else [(float(cfg.A_max), float(cfg.max_wall_sec))]

        # k=0 equilibrium
        tk0 = time.perf_counter()
        if init_state is not None:
            self.streams.out_f = init_state["out_f"]
            self.streams.out_g = init_state["out_g"]
            self.streams.g_stale = bool(init_state.get("g_stale", False))
            sc_cur, lg_cur = dict(init_state["sc"]), init_state["lg"].copy()
            rf_cur = float(init_state["rf"])
        else:
            out_f0 = self.streams.run_cold_f(bc)
            self.streams.out_f = out_f0
            self.streams.out_g = self.streams.run_warm_g(bc, out_f0.wout)
            self.streams.g_stale = False
            sc_cur, lg_cur = VA.extract_metrics_from_wout(self.problem, out_f0.wout, nfp, self.evals, self.stk, qi_bias_dex=cfg.qi_bias_dex)
            rf_cur = float(E.raw_feas_026(self.problem, sc_cur))

        st0 = SS.surface_L_stats(lg_cur, self.nt_grid, self.np_grid)
        A_s0, L_s0, Lmed_s0 = float(sc_cur["aspect"]), float(sc_cur["l_grad_b_hard"]), float(st0["L_med"])
        safe0 = is_safe_box(self.problem, sc_cur, rf_cur, cfg)
        milestones = VA.filter_fresh_milestones(list(cfg.milestones), A_s0, tol=0.05)

        print(
            f"[{cfg.name}] START mode={cfg.mode} prob={self.problem} seed={seed_src} nfp={nfp} nt={nt_v} ns={self.ns_fin} "
            f"K={cfg.K} bulk={has_bulk}(b={cfg.beta_bulk}) solver={cfg.solver}/{cfg.feas_solver} qi_bias={cfg.qi_bias_dex:+.4f} T={cfg.threads} VECLIB={os.environ.get('VECLIB_MAXIMUM_THREADS')} "
            f"A={A_s0:.4f} L={L_s0:.4f} (L/A={L_s0/A_s0:.4f}) Lm={Lmed_s0:.4f} (m/m={st0['L_min_over_med']:.3f}) "
            f"rf={rf_cur:.5f} safe={safe0} ms={milestones} rss={VA.max_rss_mib():.0f}MiB dt0={time.perf_counter()-tk0:.2f}s",
            flush=True,
        )

        # Target helper
        def _make_tgt(a_tgt: float, buf_mir_eff: float) -> np.ndarray:
            if self.problem == "mhd_stable":
                return np_.array([a_tgt, cfg.buf_iota_min, cfg.buf_qi, buf_mir_eff, cfg.buf_fc, cfg.buf_well], dtype=np_.float64)
            return np_.array([a_tgt, cfg.buf_iota_min, cfg.buf_qi, buf_mir_eff, cfg.buf_el_max], dtype=np_.float64)

        def _make_top_entry(tag: str, k_i: int, b_arr: np.ndarray, sc_d: dict[str, float], st_d: dict[str, float], rf_v: float, safe_v: bool, emax_v: float, ms_v: str | None = None, cra: bool = False, bnorm_v: float = 0.0) -> dict[str, Any]:
            return {
                "tag": tag, "k": int(k_i), "bnd": b_arr.copy(),
                "metrics": {kk: float(vv) for kk, vv in sc_d.items()},
                "L_stats": dict(st_d), "raw_feas": float(rf_v),
                "bnorm": float(bnorm_v),
                "safe_box": bool(safe_v), "E_max": float(emax_v),
                "milestone": ms_v, "cold_reanchored": bool(cra),
                "cold_dL": None, "cold_drf": None,
            }

        cur_A_max_init = float(stages[0][0])
        a_tgt0 = min(cur_A_max_init, A_s0 + float(cfg.feas_recover_a_slack)) if cfg.mode == "feas_recover" else cur_A_max_init
        bnorm0 = buf_viol_norm(self.problem, sc_cur, _make_tgt(a_tgt0, cfg.buf_mir))
        banked: list[dict[str, Any]] = [_make_top_entry(f"{cfg.name}_k0_A{A_s0:.2f}".replace(".", "p"), 0, bc, sc_cur, st0, rf_cur, safe0, emax0, cra=True, bnorm_v=bnorm0)]
        top_bank: list[dict[str, Any]] = list(banked)
        milestones_hit: dict[str, dict[str, Any]] = {}
        history: list[dict[str, Any]] = []
        cold_reanchor_log: list[dict[str, Any]] = []
        cold_bytes: set[bytes] = {bc.tobytes()}

        best_L_bnd, best_L_sc, best_L_st, best_L_safe, best_L_rf = bc.copy(), dict(sc_cur), dict(st0), safe0, rf_cur
        best_bulk_bnd, best_bulk_sc, best_bulk_st, best_bulk_safe, best_bulk_rf = bc.copy(), dict(sc_cur), dict(st0), safe0, rf_cur
        best_rf_bnd, best_rf_sc, best_rf_st, best_rf_rf, best_rf_bnorm = bc.copy(), dict(sc_cur), dict(st0), rf_cur, bnorm0

        cur_every = int(cfg.cold_reanchor_every)
        acc_since_cold = 0
        A_last_cold = A_s0
        trust = float(cfg.trust_init)
        trust_min, trust_max = float(cfg.trust_min), float(cfg.trust_max)
        stall = 0
        jac_cache = None
        prev_sel_idx: np.ndarray | None = None
        f13_early_skips = 0
        rss_tripped = False
        stage_idx = 0
        stage_t0 = time.perf_counter()
        cur_A_max = float(stages[0][0])
        cur_stage_wall = float(stages[0][1])

        def _update_top_bank(entry: dict[str, Any]) -> None:
            top_bank.append(entry)
            if cfg.mode == "feas_recover":
                top_bank.sort(key=lambda x: (x["raw_feas"] > 1e-6, x["raw_feas"], x.get("bnorm", 0.0), -x["metrics"]["l_grad_b_hard"]))
            elif cfg.mode == "bulk_lift":
                top_bank.sort(key=lambda x: (not x["safe_box"], -(x["L_stats"]["L_med"] / max(x["metrics"]["aspect"], 1e-12))))
            elif cfg.mode == "down_a":
                top_bank.sort(key=lambda x: (not x["safe_box"], x["metrics"]["aspect"]))
            else:
                top_bank.sort(key=lambda x: (not x["safe_box"], -x["metrics"]["l_grad_b_hard"]))
            del top_bank[cfg.top_bank_size :]

        def _cold_reanchor(bc_ra: np.ndarray, reason: str, old_sc: dict[str, float], old_rf: float, k_lbl: str):
            t_ra = time.perf_counter()
            surf_ra, bc_v = VA.ensure_trap12_validated(bc_ra, nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])
            new_phi = self.streams.refresh_phiedge(surf_ra)
            out_fc = self.streams.run_cold_f(bc_v, ftol_c=self.ftol_true)
            sc_c, lg_c = VA.extract_metrics_from_wout(self.problem, out_fc.wout, nfp, self.evals, self.stk, qi_bias_dex=cfg.qi_bias_dex)
            rf_c = float(E.raw_feas_026(self.problem, sc_c))
            st_c = SS.surface_L_stats(lg_c, self.nt_grid, self.np_grid)
            safe_c = is_safe_box(self.problem, sc_c, rf_c, cfg)
            cold_dL = float(sc_c["l_grad_b_hard"]) - float(old_sc["l_grad_b_hard"])
            cold_drf = rf_c - float(old_rf)
            dt_ra = round(time.perf_counter() - t_ra, 2)
            rec_ra = {
                "k": k_lbl, "reason": reason, "dt_s": dt_ra, "phiedge": round(new_phi, 6),
                "A_old": round(float(old_sc["aspect"]), 5), "A_cold": round(float(sc_c["aspect"]), 5),
                "L_old": round(float(old_sc["l_grad_b_hard"]), 5), "L_cold": round(float(sc_c["l_grad_b_hard"]), 5),
                "L_med_cold": round(float(st_c["L_med"]), 5),
                "cold_dL": round(cold_dL, 5), "rf_old": round(float(old_rf), 5), "rf_cold": round(rf_c, 5),
                "cold_drf": round(cold_drf, 5), "safe_cold": bool(safe_c), "rss_mib": round(VA.max_rss_mib(), 1),
            }
            print(
                f"[{cfg.name}] [COLD-RA:{k_lbl}] rsn={reason} L:{rec_ra['L_old']:.4f}->{rec_ra['L_cold']:.4f}(dL={cold_dL:+.4f}) "
                f"Lm={rec_ra['L_med_cold']:.4f} rf:{rec_ra['rf_old']:.5f}->{rf_c:.5f} safe={safe_c} dt={dt_ra}s rss={rec_ra['rss_mib']:.0f}MiB",
                flush=True,
            )
            return out_fc, sc_c, lg_c, rf_c, st_c, safe_c, rec_ra

        def _sync_after_ra(bc_bytes: bytes, k_match: int | None, sc_c: dict[str, float], st_c: dict[str, float], rf_c: float, safe_c: bool, cold_dL: float, cold_drf: float) -> None:
            nonlocal best_L_sc, best_L_st, best_L_safe, best_L_rf
            nonlocal best_bulk_sc, best_bulk_st, best_bulk_safe, best_bulk_rf
            nonlocal best_rf_sc, best_rf_st, best_rf_rf, best_rf_bnorm
            a_tgt_c = min(cur_A_max, float(sc_c["aspect"]) + float(cfg.feas_recover_a_slack)) if cfg.mode == "feas_recover" else cur_A_max
            bnorm_c = buf_viol_norm(self.problem, sc_c, _make_tgt(a_tgt_c, cfg.buf_mir))
            for b in banked:
                if b["bnd"].tobytes() == bc_bytes or (k_match is not None and b["k"] == k_match):
                    b["metrics"] = {kk: float(vv) for kk, vv in sc_c.items()}
                    b["L_stats"] = dict(st_c)
                    b["raw_feas"] = float(rf_c)
                    b["bnorm"] = float(bnorm_c)
                    b["safe_box"] = bool(safe_c)
                    b["cold_reanchored"] = True
                    b["cold_dL"] = round(cold_dL, 5)
                    b["cold_drf"] = round(cold_drf, 5)
            if best_L_bnd.tobytes() == bc_bytes:
                best_L_sc, best_L_st, best_L_safe, best_L_rf = dict(sc_c), dict(st_c), bool(safe_c), float(rf_c)
            if best_bulk_bnd.tobytes() == bc_bytes:
                best_bulk_sc, best_bulk_st, best_bulk_safe, best_bulk_rf = dict(sc_c), dict(st_c), bool(safe_c), float(rf_c)
            if best_rf_bnd.tobytes() == bc_bytes:
                best_rf_sc, best_rf_st, best_rf_rf, best_rf_bnorm = dict(sc_c), dict(st_c), float(rf_c), float(bnorm_c)
            cold_bytes.add(bc_bytes)

        for k in range(int(cfg.max_iters)):
            now = time.perf_counter()
            if now - t0 >= float(cfg.max_wall_sec):
                print(f"[{cfg.name}] WALL_CAP at k={k+1}", flush=True)
                break
            if VA.max_rss_mib() > cfg.rss_limit_mib:
                print(f"[{cfg.name}] RSS_GUARD {VA.max_rss_mib():.0f} > {cfg.rss_limit_mib:.0f}", flush=True)
                rss_tripped = True
                break

            A_cur, L_cur = float(sc_cur["aspect"]), float(sc_cur["l_grad_b_hard"])
            st_cur = SS.surface_L_stats(lg_cur, self.nt_grid, self.np_grid)
            Lmed_cur = float(st_cur["L_med"])

            if cfg.mode == "climb" and stage_idx + 1 < len(stages):
                if (now - stage_t0 >= cur_stage_wall) or (A_cur >= cur_A_max - 0.04 and stall >= 2):
                    stage_idx += 1
                    stage_t0 = now
                    cur_A_max, cur_stage_wall = float(stages[stage_idx][0]), float(stages[stage_idx][1])
                    trust = max(trust, float(cfg.trust_init) * 0.8)
                    stall = 0
                    print(f"[{cfg.name}] STAGE -> {stage_idx+1}/{len(stages)} A_max={cur_A_max:.2f}", flush=True)

            if cfg.mode == "down_a" and A_cur <= float(cfg.A_goal) + 0.005:
                print(f"[{cfg.name}] DOWN_A GOAL REACHED: A={A_cur:.4f}", flush=True)
                break
            if cfg.mode == "feas_recover" and rf_cur <= 0.0005 and buf_viol_norm(self.problem, sc_cur, _make_tgt(min(cur_A_max, A_cur + cfg.feas_recover_a_slack), cfg.buf_mir)) <= 5e-4:
                print(f"[{cfg.name}] FEAS_RECOVER EARLY EXIT: rf={rf_cur:.5f}", flush=True)
                break

            mg_on, eff_scale_exp, eff_hi_cap, buf_mir_eff = apply_mirror_guard(sc_cur, cfg)
            base_scale = a0 / (self.mn_w ** (0.5 * eff_scale_exp))

            t_it = time.perf_counter()
            sel_idx = SS.select_active_nonms_valleys(lg_cur, self.nt_grid, self.np_grid, cfg.K, prev_sel_idx=prev_sel_idx)
            bulk_idx = SS.select_bulk_indices(lg_cur, self.nt_grid, self.np_grid) if has_bulk else np.array([0], dtype=np.int32)
            prev_sel_idx = sel_idx
            b_key, s_key, bk_key = bc.tobytes(), sel_idx.tobytes(), bulk_idx.tobytes()

            if cfg.mode == "down_a":
                A_tgt = max(float(cfg.A_goal), float(cfg.A_min), A_cur - float(cfg.dA_step))
            elif cfg.mode == "feas_recover":
                A_tgt = min(cur_A_max, A_cur + float(cfg.feas_recover_a_slack))
            else:
                A_tgt = cur_A_max
            tgt_np = _make_tgt(A_tgt, buf_mir_eff)
            tgt_j = jnp.asarray(tgt_np, dtype=jnp.float64)

            t_gsv = t_sol = t_ht = 0.0
            if jac_cache is not None and jac_cache[0] == b_key and jac_cache[1] == s_key and jac_cache[2] == bk_key:
                J_c, g_bulk, J_L = jac_cache[3], jac_cache[4], jac_cache[5]
                t_post = t_fac = t_bwd = 0.0
            else:
                self.streams.ensure_g_synced(bc)
                ind_adj = self.streams.tpl_adj.model_copy(update={"rbc": bc[0], "zbs": bc[1]})._to_cpp_vmecindata()
                m_adj = _vmecpp.VmecModel.create(ind_adj, self.ns_fin, _vmecpp.HotRestartState(self.streams.out_g.wout, ind_adj))
                m_adj.evaluate(2, 2, True)
                if max(m_adj.fsqr, m_adj.fsqz, m_adj.fsql) > max(self.ftol_adj * 5.0, 1e-12):
                    m_adj.solve()
                    m_adj.evaluate(2, 2, True)
                state_adj = np_.ascontiguousarray(np_.asarray(m_adj.get_state(), dtype=np_.float64))
                flat = AD._cpp_geometry_flat(m_adj.get_geometry(), self.ns_fin, mp_v, nt_v)
                geom_adj = VA.geom_from_flat(flat, self.ns_fin, mp_v, nt_v, nfp, AD, self.stk["VG"], jnp)

                t_p0 = time.perf_counter()
                gb_tree = self.decomp_post_vjp(geom_adj, jnp.asarray(sel_idx, dtype=jnp.int32), tgt_j, jnp.asarray(bulk_idx, dtype=jnp.int32), self.qi_plan)
                jax.block_until_ready(gb_tree)
                M = n_cons + (1 if has_bulk else 0) + int(sel_idx.size)
                geom_bars_flat = VA.pack_geom_bars_leaf_by_leaf(gb_tree, M, AD)
                del gb_tree, geom_adj, flat
                gc.collect()
                t_post = time.perf_counter() - t_p0

                m_adj.set_state(state_adj)
                m_adj.evaluate(2, 2, True)
                fac = self.adj_ctx.factorize(m_adj, ind_adj, state_adj, AD, _vmecpp)
                t_fac = self.adj_ctx.t_factor_last

                t_b0 = time.perf_counter()
                bnd_bars_np, _, bwd_t = VA.implicit_vjps_batched(m_adj, geom_bars_flat, fac, AD)
                t_bwd = time.perf_counter() - t_b0
                t_gsv, t_sol, t_ht = bwd_t["t_gsv"], bwd_t["t_sol"], bwd_t["t_ht"]
                del fac, m_adj, geom_bars_flat, ind_adj, state_adj
                self.adj_ctx.release_buffer()
                gc.collect()

                if not np_.all(np_.isfinite(bnd_bars_np)):
                    print(f"[{cfg.name}] [k={k+1}] NON-FINITE Jacobian", flush=True)
                    break
                J_all = np_.asarray([bb[self.mask_idx] for bb in bnd_bars_np], dtype=np_.float64)
                J_c = J_all[:n_cons]
                if has_bulk:
                    g_bulk = J_all[n_cons]
                    J_L = J_all[n_cons + 1 :]
                else:
                    g_bulk = None
                    J_L = J_all[n_cons:]
                jac_cache = (b_key, s_key, bk_key, J_c, g_bulk, J_L)

            c_buf = VA.raw_cons(self.problem, sc_cur, tgt_np)
            cur_safe = is_safe_box(self.problem, sc_cur, rf_cur, cfg)
            cur_bnorm = buf_viol_norm(self.problem, sc_cur, tgt_np)
            force_rec = needs_forced_recenter(self.problem, sc_cur, cfg) if cfg.mode != "feas_recover" else False
            feas_mv_cur = float(np_.max(np_.maximum(0.0, c_buf[1:])))

            t_qp0 = time.perf_counter()
            if cfg.mode == "feas_recover":
                c_w = np_.array([10.0] + [1.0] * (n_cons - 1), dtype=np_.float64)
                if cfg.feas_solver == "l2_mmx":
                    dx, gamma_p, c_pred, qp_tag, hi_frac, hi_damp = SS.solve_l2_minimax_feas_step(
                        c_buf, J_c, base_scale, self.mn_w, self.hi_mask, trust,
                        hi_curv_cap=eff_hi_cap, c_weights=c_w,
                    )
                else:
                    dx, gamma_p, c_pred, qp_tag, hi_frac, hi_damp = SS.solve_minimax_feas_lp(
                        c_buf, J_c, base_scale, self.mn_w, self.hi_mask, trust,
                        sum_weight=cfg.feas_recover_sum_weight, hi_curv_cap=eff_hi_cap,
                        c_weights=c_w, lp_trust_scale=cfg.lp_trust_scale,
                    )
                t_pred = L_cur
            else:
                eff_slack = max(float(cfg.slack_pen), 12000.0) if (force_rec or cfg.mode == "down_a") else float(cfg.slack_pen)
                eff_max_dL = min(float(cfg.max_dL_trust), 0.25) if force_rec else float(cfg.max_dL_trust)
                eff_beta = float(cfg.beta_bulk) if (cfg.mode == "bulk_lift" or cfg.beta_bulk > 0.0) else 0.0
                min_tp = (L_cur - float(cfg.max_L_drop_bulk)) if (cfg.mode == "bulk_lift" and cur_safe) else None
                dx, t_pred, c_pred, qp_tag, hi_frac, hi_damp = SS.solve_sobolev_epigraph_step(
                    c_buf, J_c, lg_cur[sel_idx], J_L, base_scale, self.mn_w, self.hi_mask, trust,
                    solver=cfg.solver, quad_reg=cfg.quad_reg, slack_pen=eff_slack,
                    max_dL_trust=eff_max_dL, hi_curv_cap=eff_hi_cap,
                    g_bulk=g_bulk if eff_beta > 0.0 else None, beta_bulk=eff_beta,
                    min_t_pred=min_tp, c_margin=cfg.c_margin, lp_trust_scale=cfg.lp_trust_scale,
                )
            t_qp = time.perf_counter() - t_qp0
            pred_dL = float(t_pred - L_cur)
            pred_dA = float((J_c[0] * 10.0) @ dx)

            t_ls0 = time.perf_counter()
            accepted = False
            acc_tag = ""
            t_cra = 0.0
            rej_diag: list[str] = []
            alphas = (1.0, 0.5, 0.30, 0.15, 0.075, 0.03) if cfg.mode == "feas_recover" else (1.0, 0.5, 0.25, 0.125, 0.0625, 0.03125)
            for alpha in alphas:
                bt = bc.copy()
                bt[self.mask_idx] += alpha * dx
                if nt_v > 10 and max(abs(bt[0, :, -1]).max(), abs(bt[1, :, -1]).max()) <= 1e-15:
                    bt[0, 1, -1] = 1.0e-12
                try:
                    surf_t, bt = VA.ensure_trap12_validated(bt, nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])
                    ok_gt, emax_t, rsn_g = self.check_geom(surf_t.model_dump_json())
                except Exception:
                    rej_diag.append(f"a={alpha}:surf_err")
                    continue
                if not ok_gt:
                    rej_diag.append(f"a={alpha}:geom({rsn_g})")
                    continue
                if mg_on and self.ns_fin >= 99:
                    pre = VA.prescreen_ns17_d70(surf_t.model_dump_json(), include_d50=False, g70_floor=0.35)
                    if not pre["prescreen_pass"]:
                        rej_diag.append(f"a={alpha}:mg_g70({pre['g_ratio_d70']:.3f})")
                        continue
                elif feas_g70_floor is not None:
                    pre = VA.prescreen_ns17_d70(surf_t.model_dump_json(), include_d50=False, g70_floor=feas_g70_floor)
                    if not pre["prescreen_pass"]:
                        rej_diag.append(f"a={alpha}:feas_g70({pre['g_ratio_d70']:.3f}<{feas_g70_floor:.3f})")
                        continue
                try:
                    out_f13 = self.streams.run_warm_f13(bt, self.streams.out_f.wout)
                except Exception:
                    rej_diag.append(f"a={alpha}:f13_err")
                    continue
                sc13, lg13 = VA.extract_metrics_from_wout(self.problem, out_f13.wout, nfp, self.evals, self.stk, qi_bias_dex=cfg.qi_bias_dex)
                rf13 = float(E.raw_feas_026(self.problem, sc13))

                if cfg.f13_only or self.ns_fin <= 25:
                    out_ft, sct, lgt, rft = out_f13, sc13, lg13, rf13
                else:
                    skip_f14, skip_rsn = should_skip_f14(
                        problem=self.problem, mode=cfg.mode, cur_safe=cur_safe,
                        rf_cur=rf_cur, A_cur=A_cur, L_cur=L_cur, cur_A_max=cur_A_max,
                        sc13=sc13, rf13=rf13, cfg=cfg, force_rec=force_rec,
                    )
                    if skip_f14:
                        f13_early_skips += 1
                        del out_f13, lg13
                        rej_diag.append(f"a={alpha}:{skip_rsn}")
                        continue
                    try:
                        out_ft = self.streams.run_warm_f14(bt, out_f13.wout)
                    except Exception:
                        del out_f13, lg13
                        rej_diag.append(f"a={alpha}:f14_err")
                        continue
                    del out_f13, lg13
                    sct, lgt = VA.extract_metrics_from_wout(self.problem, out_ft.wout, nfp, self.evals, self.stk, qi_bias_dex=cfg.qi_bias_dex)
                    rft = float(E.raw_feas_026(self.problem, sct))

                At, Lt = float(sct["aspect"]), float(sct["l_grad_b_hard"])
                stt = SS.surface_L_stats(lgt, self.nt_grid, self.np_grid)
                Lmed_t = float(stt["L_med"])
                t_safe = is_safe_box(self.problem, sct, rft, cfg)
                t_bnorm = buf_viol_norm(self.problem, sct, tgt_np)
                ct_buf = VA.raw_cons(self.problem, sct, tgt_np)
                feas_mv_t = float(np_.max(np_.maximum(0.0, ct_buf[1:])))

                ok, acc_tag = evaluate_acceptance(
                    mode=cfg.mode, A_cur=A_cur, L_cur=L_cur, Lmed_cur=Lmed_cur, rf_cur=rf_cur,
                    cur_safe=cur_safe, cur_bnorm=cur_bnorm, force_recenter=force_rec,
                    At=At, Lt=Lt, Lmed_t=Lmed_t, rft=rft, t_safe=t_safe, t_bnorm=t_bnorm,
                    A_max=cur_A_max, A_min=float(cfg.A_min), A_goal=float(cfg.A_goal),
                    min_la=float(cfg.min_la), max_L_drop_bulk=float(cfg.max_L_drop_bulk),
                    feas_max_viol_cur=feas_mv_cur, feas_max_viol_t=feas_mv_t,
                    feas_cap_recover=float(cfg.feas_cap_recover),
                )
                if ok:
                    accepted = True
                    acc_since_cold += 1
                    dA_act, dL_act = At - A_cur, Lt - L_cur
                    dLmed_act = Lmed_t - Lmed_cur
                    bc, self.streams.out_f, sc_cur, lg_cur, rf_cur = bt, out_ft, sct, lgt, rft
                    self.streams.g_stale = True
                    ms_hit = None
                    if t_safe or cfg.mode == "feas_recover":
                        if t_safe and ((not best_L_safe) or Lt > float(best_L_sc["l_grad_b_hard"]) + 0.001):
                            best_L_bnd, best_L_sc, best_L_st, best_L_safe, best_L_rf = bt.copy(), dict(sct), dict(stt), True, rft
                        if t_safe and ((not best_bulk_safe) or (Lmed_t / At) > (float(best_bulk_st["L_med"]) / float(best_bulk_sc["aspect"])) + 1e-5):
                            best_bulk_bnd, best_bulk_sc, best_bulk_st, best_bulk_safe, best_bulk_rf = bt.copy(), dict(sct), dict(stt), True, rft
                        if prefer_cushion_pick(rft, t_bnorm, Lt, best_rf_rf, best_rf_bnorm, float(best_rf_sc["l_grad_b_hard"])):
                            best_rf_bnd, best_rf_sc, best_rf_st, best_rf_rf, best_rf_bnorm = bt.copy(), dict(sct), dict(stt), rft, float(t_bnorm)
                        if t_safe and cfg.mode == "down_a":
                            for ms in milestones:
                                mk = f"{ms:.2f}"
                                if mk not in milestones_hit and At <= ms:
                                    ms_hit = mk
                                    milestones_hit[mk] = {
                                        "tag": f"{cfg.name}_ms{mk.replace('.', 'p')}_k{k+1}",
                                        "k": k + 1, "A": At, "L": Lt, "L_over_A": Lt / At,
                                        "rf": rft, "cold_reanchored": False,
                                        "boundary_json": surf_t.model_dump_json(),
                                    }
                        ent = _make_top_entry(f"{cfg.name}_k{k+1}_A{At:.2f}".replace(".", "p"), k + 1, bt, sct, stt, rft, t_safe, emax_t, ms_hit, bnorm_v=t_bnorm)
                        banked.append(ent)
                        _update_top_bank(ent)

                    do_ra, ra_rsn = VA.should_cold_reanchor(acc_since_cold, At, A_last_cold, cur_every, float(cfg.cold_reanchor_dA))
                    if (not do_ra) and cfg.mode == "down_a" and ms_hit is not None and cur_every > 0:
                        do_ra, ra_rsn = True, f"milestone_{ms_hit}"
                    ra_rec_opt = None
                    if do_ra and self.ns_fin >= 99:
                        old_sc_ra, old_rf_ra = dict(sc_cur), float(rf_cur)
                        out_fc, sc_c, lg_c, rf_c, st_c, safe_c, ra_rec = _cold_reanchor(bc, ra_rsn, old_sc_ra, old_rf_ra, f"k{k+1}")
                        cold_reanchor_log.append(ra_rec)
                        ra_rec_opt = ra_rec
                        t_cra = float(ra_rec["dt_s"])
                        self.streams.out_f, sc_cur, lg_cur, rf_cur = out_fc, sc_c, lg_c, rf_c
                        stt = st_c
                        At, Lt, Lmed_t, rft = float(sc_c["aspect"]), float(sc_c["l_grad_b_hard"]), float(st_c["L_med"]), float(rf_c)
                        sct = sc_c
                        self.streams.out_g = self.streams.run_warm_g(bc, out_fc.wout)
                        self.streams.g_stale = False
                        jac_cache = None
                        acc_since_cold = 0
                        A_last_cold = At
                        _sync_after_ra(bc.tobytes(), k + 1, sc_c, st_c, rf_c, safe_c, ra_rec["cold_dL"], ra_rec["cold_drf"])
                        if cfg.adaptive_cold_reanchor:
                            cur_every = VA.adapt_cold_reanchor_interval(cur_every, ra_rec["cold_dL"])

                    trust = update_trust_fixed(trust, alpha, trust_min, trust_max)
                    prog = (dA_act < -0.005) if cfg.mode == "down_a" else ((acc_tag in ("feas_rf", "feas_mmx", "feas_bnorm")) if cfg.mode == "feas_recover" else (dL_act > 0.002 or dLmed_act > 0.005))
                    stall = 0 if prog else stall + 1
                    t_ls = time.perf_counter() - t_ls0
                    rec = {
                        "k": k + 1, "dt": round(time.perf_counter() - t0, 1), "t_step": round(time.perf_counter() - t_it, 2),
                        "acc": True, "acc_tag": acc_tag, "alpha": alpha, "trust": round(trust, 6), "qp": qp_tag,
                        "mg": mg_on, "A": round(At, 4), "dA": round(dA_act, 4), "L": round(Lt, 4), "dL": round(dL_act, 4),
                        "L_over_A": round(Lt / max(At, 1e-12), 4), "L_med": round(Lmed_t, 4), "L_med_over_A": round(Lmed_t / max(At, 1e-12), 5),
                        "min_over_med": round(stt["L_min_over_med"], 4), "rf": round(rft, 5),
                        "iota": round(sct["iota_nfp"], 4), "qi": round(sct["log10_qi"], 4), "mir": round(sct["mirror_exact"], 5),
                        "fc": round(sct["flux_comp_exact"], 5) if self.problem == "mhd_stable" else None,
                        "well": round(sct["well"], 5) if self.problem == "mhd_stable" else None,
                        "el": round(sct["elong_exact"], 3) if self.problem != "mhd_stable" else None,
                        "hi_c": round(hi_frac, 3), "hi_d": round(hi_damp, 2),
                        "cold_ra": bool(ra_rec_opt is not None), "cold_dL": ra_rec_opt["cold_dL"] if ra_rec_opt else None,
                        "cr_every": cur_every,
                        "t_post": round(t_post, 2), "t_fac": round(t_fac, 2), "t_asm": round(self.adj_ctx.t_asm_last, 2),
                        "t_lu": round(self.adj_ctx.t_lu_last, 2), "t_bwd": round(t_bwd, 2),
                        "t_gsv": round(t_gsv, 2), "t_sol": round(t_sol, 2), "t_ht": round(t_ht, 2),
                        "t_qp": round(t_qp, 3), "t_ls": round(t_ls, 2), "t_cra": round(t_cra, 2),
                        "rss_mib": round(VA.max_rss_mib(), 1),
                    }
                    history.append(rec)
                    print(f"[{cfg.name}] [k={k+1:2d}] ACC {rec}", flush=True)
                    break
                else:
                    del out_ft, lgt
                    rej_diag.append(f"a={alpha}:{acc_tag}|rf={rft:.4f}|A={At:.3f}|L={Lt:.3f}")

            if not accepted:
                trust = update_trust_fixed(trust, None, trust_min, trust_max)
                stall += 1
                rec = {
                    "k": k + 1, "dt": round(time.perf_counter() - t0, 1), "t_step": round(time.perf_counter() - t_it, 2),
                    "acc": False, "trust": round(trust, 6), "qp": qp_tag, "mg": mg_on,
                    "pred_dA": round(pred_dA, 4), "pred_dL": round(pred_dL, 4),
                    "A": round(A_cur, 4), "L": round(L_cur, 4), "L_med": round(Lmed_cur, 4),
                    "rf": round(rf_cur, 5), "qi": round(sc_cur["log10_qi"], 4), "mir": round(sc_cur["mirror_exact"], 5),
                    "fc": round(sc_cur["flux_comp_exact"], 5) if self.problem == "mhd_stable" else None,
                    "well": round(sc_cur["well"], 5) if self.problem == "mhd_stable" else None,
                    "rej_diag": rej_diag, "t_post": round(t_post, 2), "t_fac": round(t_fac, 2),
                    "t_bwd": round(t_bwd, 2), "t_qp": round(t_qp, 3), "t_ls": round(time.perf_counter() - t_ls0, 2),
                    "rss_mib": round(VA.max_rss_mib(), 1),
                }
                history.append(rec)
                print(f"[{cfg.name}] [k={k+1:2d}] REJ tr={trust:.6f} diag={rej_diag[:4]}", flush=True)

            if cfg.out:
                os.makedirs(os.path.dirname(os.path.abspath(cfg.out)), exist_ok=True)
                low_safe_ck = min([b for b in banked if b["safe_box"]], key=lambda b: b["metrics"]["aspect"], default=None)
                if cfg.mode == "feas_recover":
                    pick_ck, pick_sc = best_rf_bnd, best_rf_sc
                elif cfg.mode == "bulk_lift":
                    pick_ck, pick_sc = best_bulk_bnd, best_bulk_sc
                elif cfg.mode == "down_a" and low_safe_ck is not None:
                    pick_ck, pick_sc = low_safe_ck["bnd"], low_safe_ck["metrics"]
                else:
                    pick_ck, pick_sc = best_L_bnd, best_L_sc
                surf_ck, _ = VA.ensure_trap12_validated(pick_ck, nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])
                low_ck_bj = (
                    VA.ensure_trap12_validated(low_safe_ck["bnd"], nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])[0].model_dump_json()
                    if low_safe_ck is not None else None
                )
                ckpt = {
                    "name": cfg.name, "mode": cfg.mode, "k": k + 1, "elapsed_s": round(time.perf_counter() - t0, 2),
                    "peak_rss_gib": round(VA.max_rss_mib() / 1024.0, 3),
                    "best_L": float(pick_sc["l_grad_b_hard"]), "best_A": float(pick_sc["aspect"]),
                    "best_rf": float(best_rf_rf), "f13_early_skips": f13_early_skips,
                    "best_boundary_json": surf_ck.model_dump_json(),
                    "lowest_A_safe_A": float(low_safe_ck["metrics"]["aspect"]) if low_safe_ck is not None else None,
                    "lowest_A_safe_L": float(low_safe_ck["metrics"]["l_grad_b_hard"]) if low_safe_ck is not None else None,
                    "lowest_A_safe_boundary_json": low_ck_bj,
                    "history": history,
                }
                with open(cfg.out + ".ckpt.tmp", "w") as f:
                    json.dump(ckpt, f, indent=2)
                os.replace(cfg.out + ".ckpt.tmp", cfg.out + ".ckpt")

            if trust <= trust_min * 1.05 and stall >= 4:
                if cfg.mode == "climb" and stage_idx + 1 < len(stages):
                    stage_idx += 1
                    stage_t0 = time.perf_counter()
                    cur_A_max, cur_stage_wall = float(stages[stage_idx][0]), float(stages[stage_idx][1])
                    trust = max(trust, float(cfg.trust_init) * 0.8)
                    stall = 0
                else:
                    print(f"[{cfg.name}] STOP: trust collapsed ({trust:.6f})", flush=True)
                    break

        # Exit cold re-anchor on chosen winner (skip on ns<=25 if already exact cold or disabled)
        low_safe = min([b for b in banked if b["safe_box"]], key=lambda b: b["metrics"]["aspect"], default=None)
        if cfg.exit_cold_reanchor and self.ns_fin >= 99:
            if cfg.mode == "feas_recover":
                pick_b, pick_s, pick_r = best_rf_bnd, best_rf_sc, best_rf_rf
            elif cfg.mode == "bulk_lift":
                pick_b, pick_s, pick_r = best_bulk_bnd, best_bulk_sc, best_bulk_rf
            elif cfg.mode == "down_a" and low_safe is not None:
                pick_b, pick_s, pick_r = low_safe["bnd"], low_safe["metrics"], low_safe["raw_feas"]
            else:
                pick_b, pick_s, pick_r = best_L_bnd, best_L_sc, best_L_rf
            if pick_b.tobytes() not in cold_bytes:
                _, sc_c, _, rf_c, st_c, safe_c, ra_rec = _cold_reanchor(pick_b, "exit_best", pick_s, pick_r, "exit_best")
                cold_reanchor_log.append(ra_rec)
                _sync_after_ra(pick_b.tobytes(), None, sc_c, st_c, rf_c, safe_c, ra_rec["cold_dL"], ra_rec["cold_drf"])
            low_safe = min([b for b in banked if b["safe_box"]], key=lambda b: b["metrics"]["aspect"], default=None)

        if cfg.mode == "feas_recover":
            out_bnd, out_sc, out_st, out_rf, out_safe = best_rf_bnd, best_rf_sc, best_rf_st, best_rf_rf, is_safe_box(self.problem, best_rf_sc, best_rf_rf, cfg)
        elif cfg.mode == "bulk_lift":
            out_bnd, out_sc, out_st, out_rf, out_safe = best_bulk_bnd, best_bulk_sc, best_bulk_st, best_bulk_rf, best_bulk_safe
        elif cfg.mode == "down_a" and low_safe is not None:
            out_bnd, out_sc, out_st, out_rf, out_safe = low_safe["bnd"], low_safe["metrics"], low_safe["L_stats"], low_safe["raw_feas"], low_safe["safe_box"]
        else:
            out_bnd, out_sc, out_st, out_rf, out_safe = best_L_bnd, best_L_sc, best_L_st, best_L_rf, best_L_safe

        surf_out, _ = VA.ensure_trap12_validated(out_bnd, nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])
        surf_cur, _ = VA.ensure_trap12_validated(bc, nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])

        serialized_banked: list[dict[str, Any]] = []
        for b in banked:
            if not b["safe_box"] and cfg.mode != "feas_recover":
                continue
            sb_surf, _ = VA.ensure_trap12_validated(b["bnd"], nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])
            serialized_banked.append({
                "tag": b["tag"], "k": b["k"],
                "A": float(b["metrics"]["aspect"]), "L": float(b["metrics"]["l_grad_b_hard"]),
                "L_med": float(b["L_stats"]["L_med"]), "raw_feas": float(b["raw_feas"]),
                "bnorm": float(b.get("bnorm", 0.0)), "safe_box": bool(b["safe_box"]),
                "E_max": float(b["E_max"]), "milestone": b["milestone"],
                "cold_reanchored": bool(b["cold_reanchored"]),
                "cold_dL": b["cold_dL"], "cold_drf": b["cold_drf"],
                "metrics": dict(b["metrics"]), "L_stats": dict(b["L_stats"]),
                "boundary_json": sb_surf.model_dump_json(),
            })

        out: dict[str, Any] = {
            "name": cfg.name,
            "engine": "proxima_engine_v2",
            "problem": self.problem,
            "mode": cfg.mode,
            "seed_src": seed_src,
            "nfp": nfp,
            "mpol_vmec": mp_v,
            "ntor_vmec": nt_v,
            "ns_final": self.ns_fin,
            "K": cfg.K,
            "include_bulk_row": has_bulk,
            "beta_bulk": cfg.beta_bulk,
            "solver": cfg.solver,
            "threads": cfg.threads,
            "veclib_threads": os.environ.get("VECLIB_MAXIMUM_THREADS"),
            "elapsed_s": round(time.perf_counter() - t0, 2),
            "peak_rss_gib": round(VA.max_rss_mib() / 1024.0, 3),
            "rss_tripped": rss_tripped,
            "f13_early_skips": f13_early_skips,
            "n_steps": len(history),
            "n_acc": sum(1 for h in history if h["acc"]),
            "seed_A": A_s0,
            "seed_L": L_s0,
            "seed_L_med": Lmed_s0,
            "seed_L_med_over_A": Lmed_s0 / max(A_s0, 1e-12),
            "seed_rf": rf_cur if len(history) == 0 else float(banked[0]["raw_feas"]),
            "best_safe": bool(out_safe),
            "best_A": float(out_sc["aspect"]),
            "best_L": float(out_sc["l_grad_b_hard"]),
            "best_L_med": float(out_st["L_med"]),
            "best_L_med_over_A": float(out_st["L_med"]) / max(float(out_sc["aspect"]), 1e-12),
            "best_rf": float(out_rf),
            "best_metrics": {kk: float(vv) for kk, vv in out_sc.items()},
            "best_L_stats": dict(out_st),
            "best_boundary_json": surf_out.model_dump_json(),
            "last_boundary_json": surf_cur.model_dump_json(),
            "lowest_A_safe_A": float(low_safe["metrics"]["aspect"]) if low_safe else None,
            "lowest_A_safe_L": float(low_safe["metrics"]["l_grad_b_hard"]) if low_safe else None,
            "lowest_A_safe_boundary_json": VA.ensure_trap12_validated(low_safe["bnd"], nfp, nt_v, e_mod=E, surf_mod=self.stk["surface_rz_fourier"])[0].model_dump_json() if low_safe else None,
            "cold_reanchor_log": cold_reanchor_log,
            "milestones_hit": milestones_hit,
            "banked": serialized_banked,
            "top_bank": [
                {
                    "tag": b["tag"], "k": b["k"], "raw_feas": b["raw_feas"], "safe_box": b["safe_box"],
                    "A": b["metrics"]["aspect"], "L": b["metrics"]["l_grad_b_hard"], "L_med": b["L_stats"]["L_med"],
                    "cold_reanchored": b["cold_reanchored"],
                }
                for b in top_bank
            ],
            "history": history,
            "_end_state": {"bc": bc, "out_f": self.streams.out_f, "out_g": self.streams.out_g, "g_stale": self.streams.g_stale, "sc": sc_cur, "lg": lg_cur, "rf": rf_cur},
        }
        if cfg.out:
            os.makedirs(os.path.dirname(os.path.abspath(cfg.out)), exist_ok=True)
            pub = {kk: vv for kk, vv in out.items() if kk != "_end_state"}
            with open(cfg.out + ".tmp", "w") as f:
                json.dump(pub, f, indent=2)
            os.replace(cfg.out + ".tmp", cfg.out)
        print(
            f"[{cfg.name}] DONE dt={out['elapsed_s']}s rss={out['peak_rss_gib']}GiB "
            f"A:{A_s0:.4f}->{out['best_A']:.4f} L:{L_s0:.4f}->{out['best_L']:.4f} "
            f"Lm/A:{out['seed_L_med_over_A']:.5f}->{out['best_L_med_over_A']:.5f} "
            f"rf:{out['seed_rf']:.5f}->{out['best_rf']:.5f} acc={out['n_acc']}/{out['n_steps']}",
            flush=True,
        )
        return out


def run_engine_v2(cfg: EngineV2Config, *, phases: list[EngineV2Config] | None = None, exit_clean: bool = True) -> dict[str, Any]:
    """Single-process entry point supporting single phase, `sawtooth`, or arbitrary `phases` list."""
    cfg.resolve_defaults()
    VA.configure_runtime_env(threads=cfg.threads)
    stk = VA.import_science_stack(threads=cfg.threads)
    E = stk["E"]

    bjson, seed_src = load_seed_boundary(cfg.seed_json, cfg.seed_tag)
    init_surf = stk["surface_rz_fourier"].SurfaceRZFourier.model_validate_json(bjson)
    bc0 = E.surface_to_bnd(init_surf, cfg.mpol, cfg.ntor)
    init_surf, bc0 = VA.ensure_trap12_validated(bc0, int(init_surf.n_field_periods), cfg.ntor, e_mod=E, surf_mod=stk["surface_rz_fourier"])

    if cfg.mode == "sawtooth" and phases is None:
        # Build persistent single-process sawtooth phases (0s inter-phase JIT churn + global wall cap + per-tooth saves!)
        sess = EngineV2Session(cfg, stk, init_surf)
        t_saw0 = time.perf_counter()
        cur_bc = bc0
        cur_state = None
        tooth_results: list[dict[str, Any]] = []
        for t_idx in range(1, cfg.sawtooth_teeth + 1):
            rem_dip = float(cfg.max_wall_sec) - (time.perf_counter() - t_saw0)
            if rem_dip < 60.0:
                print(f"[{cfg.name}] SAWTOOTH GLOBAL WALL_CAP before tooth {t_idx}", flush=True)
                break
            dip_cfg = EngineV2Config(**{
                **{k: v for k, v in cfg.__dict__.items() if k != "extra_tags"},
                "name": f"{cfg.name}_t{t_idx}_dn", "mode": "down_a", "max_iters": cfg.sawtooth_dip_iters,
                "max_wall_sec": min(float(cfg.max_wall_sec), rem_dip),
                "buf_iota_min": min(float(cfg.buf_iota_min), 0.2508),
                "quad_reg": max(float(cfg.quad_reg), 0.035),
                "trust_max": min(float(cfg.trust_max), 0.014),
                "min_la": max(1.32, cfg.min_la), "out": "",
            })
            r_dn = sess.run_phase(dip_cfg, cur_bc, seed_src=f"{seed_src}#t{t_idx}", init_state=cur_state)
            low_bj = r_dn.get("lowest_A_safe_boundary_json") or r_dn["best_boundary_json"]
            low_s = stk["surface_rz_fourier"].SurfaceRZFourier.model_validate_json(low_bj)
            dip_bc = E.surface_to_bnd(low_s, cfg.mpol, cfg.ntor)
            a_dip = float(r_dn["lowest_A_safe_A"] or r_dn["best_A"])
            rem_pol = float(cfg.max_wall_sec) - (time.perf_counter() - t_saw0)
            r_pol = None
            if rem_pol >= 45.0:
                pol_cfg = EngineV2Config(**{
                    **{k: v for k, v in cfg.__dict__.items() if k != "extra_tags"},
                    "name": f"{cfg.name}_t{t_idx}_pol", "mode": "climb", "A_max": a_dip + cfg.sawtooth_pol_da,
                    "max_iters": cfg.sawtooth_pol_iters, "max_wall_sec": min(float(cfg.max_wall_sec), rem_pol),
                    "buf_iota_min": max(float(cfg.buf_iota_min), 0.2512),
                    "quad_reg": min(float(cfg.quad_reg), 0.020),
                    "trust_max": max(float(cfg.trust_max), 0.016),
                    "out": "",
                })
                r_pol = sess.run_phase(pol_cfg, dip_bc, seed_src=f"{dip_cfg.name}#lowA", init_state=None)
                cur_state = r_pol.pop("_end_state", None)
                cur_bc = cur_state["bc"] if cur_state is not None else E.surface_to_bnd(stk["surface_rz_fourier"].SurfaceRZFourier.model_validate_json(r_pol["best_boundary_json"]), cfg.mpol, cfg.ntor)
            else:
                cur_state = None
                cur_bc = dip_bc
            r_dn.pop("_end_state", None)
            tooth_results.append({"tooth": t_idx, "dip": r_dn, "polish": r_pol})
            res = {"name": cfg.name, "mode": "sawtooth", "engine": "proxima_engine_v2", "elapsed_s": round(time.perf_counter() - t_saw0, 2), "teeth": tooth_results, "peak_rss_gib": round(VA.max_rss_mib() / 1024.0, 3)}
            if cfg.out:
                os.makedirs(os.path.dirname(os.path.abspath(cfg.out)), exist_ok=True)
                with open(cfg.out + ".tmp", "w") as f:
                    json.dump(res, f, indent=2)
                os.replace(cfg.out + ".tmp", cfg.out)
        res = {"name": cfg.name, "mode": "sawtooth", "engine": "proxima_engine_v2", "elapsed_s": round(time.perf_counter() - t_saw0, 2), "teeth": tooth_results, "peak_rss_gib": round(VA.max_rss_mib() / 1024.0, 3)}
        if cfg.out:
            os.makedirs(os.path.dirname(os.path.abspath(cfg.out)), exist_ok=True)
            with open(cfg.out + ".tmp", "w") as f:
                json.dump(res, f, indent=2)
            os.replace(cfg.out + ".tmp", cfg.out)
    elif phases is not None:
        # Multi-phase runner reusing session whenever ns_array and include_bulk_row match!
        phase_outs: list[dict[str, Any]] = []
        sess: EngineV2Session | None = None
        last_ns: tuple[int, ...] | None = None
        last_bulk: bool | None = None
        cur_bc = bc0
        cur_state = None
        for p_cfg in phases:
            if sess is None or last_ns != tuple(p_cfg.ns_array) or last_bulk != bool(p_cfg.include_bulk_row):
                p_surf, cur_bc = VA.ensure_trap12_validated(cur_bc, int(init_surf.n_field_periods), p_cfg.ntor, e_mod=E, surf_mod=stk["surface_rz_fourier"])
                sess = EngineV2Session(p_cfg, stk, p_surf)
                last_ns = tuple(p_cfg.ns_array)
                last_bulk = bool(p_cfg.include_bulk_row)
                cur_state = None
            r = sess.run_phase(p_cfg, cur_bc, seed_src=seed_src, init_state=cur_state)
            cur_state = r.pop("_end_state", None)
            cur_bc = cur_state["bc"] if cur_state is not None else E.surface_to_bnd(stk["surface_rz_fourier"].SurfaceRZFourier.model_validate_json(r["best_boundary_json"]), p_cfg.mpol, p_cfg.ntor)
            phase_outs.append(r)
        res = {"name": cfg.name, "mode": "multi_phase", "engine": "proxima_engine_v2", "phases": phase_outs, "peak_rss_gib": round(VA.max_rss_mib() / 1024.0, 3)}
        if cfg.out:
            os.makedirs(os.path.dirname(os.path.abspath(cfg.out)), exist_ok=True)
            with open(cfg.out + ".tmp", "w") as f:
                json.dump(res, f, indent=2)
            os.replace(cfg.out + ".tmp", cfg.out)
    else:
        sess = EngineV2Session(cfg, stk, init_surf)
        res = sess.run_phase(cfg, bc0, seed_src=seed_src)
        res.pop("_end_state", None)

    if exit_clean:
        sys.stdout.flush()
        sys.stderr.flush()
        os._exit(0)
    return res
