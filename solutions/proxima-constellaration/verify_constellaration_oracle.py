#!/usr/bin/env python3
"""Standalone Cold Evaluator and Hugging Face Schema Verifier for Proxima Fusion ConStellaration.

Evaluates `geometrical`, `simple_to_build`, and `mhd_stable` plasma boundary JSON files against
frozen `constellaration==0.2.6` (with `vmecpp>=0.4.11` compatibility bridge and pure-JAX `booz_xform_jax`
adapter), enforces the hosted Hugging Face Space `list[str]` schema for `mhd_stable`, and provides
a 3-vector `--crash-test` negative-control suite.
"""

from __future__ import annotations

import argparse
import json
import time
from pathlib import Path
from typing import Any

import jax
import jax.numpy as jnp
import numpy as np
import vmecpp
from booz_xform_jax.jax_api import BoozerConfig, booz_xform_jax_impl, prepare_booz_xform_plan
from constellaration import problems
from constellaration.boozer import boozer as boozer_mod
from constellaration.geometry import surface_rz_fourier
from constellaration.mhd import vmec_utils

jax.config.update("jax_enable_x64", True)

# 1. Compatibility bridge for newer vmecpp wheels (>=0.9.5) with frozen constellaration==0.2.6 API
if not hasattr(vmecpp.VmecInput, "default"):
    vmecpp.VmecInput.default = classmethod(lambda cls: cls())  # type: ignore[attr-defined]


def _compat_vmecppwout_from_wout(wout: vmecpp.VmecWOut) -> vmec_utils.VmecppWOut:
    d = {k: getattr(wout, k) for k in vmec_utils.VmecppWOut.model_fields if hasattr(wout, k)}
    if "restart_reasons" in d and isinstance(d["restart_reasons"], np.ndarray):
        d["restart_reasons"] = d["restart_reasons"].reshape(-1)
    return vmec_utils.VmecppWOut.model_validate(d)


vmec_utils.vmecppwout_from_wout = _compat_vmecppwout_from_wout

# Restore frozen vmecpp==0.4.11 solver defaults when running on newer vmecpp>=0.9.x wheels (e.g. macOS arm64)
_orig_build_vmecpp_indata = vmec_utils.build_vmecpp_indata


def _compat_0411_build_vmecpp_indata(*args: Any, **kwargs: Any) -> Any:
    ind = _orig_build_vmecpp_indata(*args, **kwargs)
    updates: dict[str, Any] = {}
    if hasattr(ind, "lambda_precondition_checkerboard_terms"):
        updates["lambda_precondition_checkerboard_terms"] = -1.0
    if hasattr(ind, "backup_evaluated_state"):
        updates["backup_evaluated_state"] = False
    if updates and hasattr(ind, "model_copy"):
        ind = ind.model_copy(update=updates)
    else:
        for k, v in updates.items():
            setattr(ind, k, v)
    return ind


vmec_utils.build_vmecpp_indata = _compat_0411_build_vmecpp_indata

# 2. Pure-JAX Boozer transform adapter (1e-12 parity with C++ booz_xform; portable across Linux x86_64 and macOS arm64)
_MODE_FIELDS = ("xm", "xn", "xm_nyq", "xn_nyq")
_SYM_GEOM = ("rmnc", "zmns")
_ASYM_GEOM = ("rmns", "zmnc")
_SYM_HALF = ("lmns", "bmnc", "bsubumnc", "bsubvmnc")
_ASYM_HALF = ("lmnc", "bmns", "bsubumns", "bsubvmns")


def _jax_run_boozer(equilibrium: vmec_utils.VmecppWOut, settings: boozer_mod.BoozerSettings) -> boozer_mod.BoozerOutput:
    w = equilibrium
    modes = {name: np.asarray(getattr(w, name)) for name in _MODE_FIELDS}
    mode_arrays = {name: jnp.asarray(modes[name]) for name in _MODE_FIELDS}
    plan = prepare_booz_xform_plan(
        nfp=w.nfp,
        asym=w.lasym,
        xm=modes["xm"].tolist(),
        xn=modes["xn"].tolist(),
        xm_nyq=modes["xm_nyq"].tolist(),
        xn_nyq=modes["xn_nyq"].tolist(),
        config=BoozerConfig(mboz=settings.n_poloidal_modes, nboz=settings.max_toroidal_mode, trig_f32=False),
    )
    s_full = np.linspace(0, 1, w.ns)
    s_half = (s_full[1:] + s_full[:-1]) / 2
    surfaces = settings.normalized_toroidal_flux
    selected = np.arange(w.ns - 1) if surfaces is None else np.unique([np.argmin(np.abs(s_half - s)) for s in surfaces])
    s_sel = s_half[selected]
    rho = jnp.asarray(np.sqrt(s_full)).at[0].set(1.0)
    rho_half = jnp.asarray(np.sqrt(s_half))
    odd = mode_arrays["xm"] % 2 != 0

    def half_geometry(coeff: Any) -> jnp.ndarray:
        c = jnp.asarray(coeff, dtype=jnp.float64).T
        regular = c / rho[:, None]
        mean = (c[:-1] + c[1:]) / 2
        odd_mean = (regular[:-1] + regular[1:]) * (rho_half[:, None] / 2)
        half = jnp.where(odd, odd_mean, mean)
        first = rho_half[0] * (1.5 * regular[1] - 0.5 * regular[2])
        return half.at[0].set(jnp.where(mode_arrays["xm"] == 1, first, half[0]))

    geom_names = _SYM_GEOM + (_ASYM_GEOM if w.lasym else ())
    half_names = _SYM_HALF + (_ASYM_HALF if w.lasym else ())
    fields = {name: half_geometry(getattr(w, name)) for name in geom_names}
    fields.update({name: jnp.asarray(getattr(w, name), dtype=jnp.float64).T[1:] for name in half_names})

    out = booz_xform_jax_impl(
        **fields,
        iota=jnp.asarray(w.iotas, dtype=jnp.float64)[1:],
        xm=mode_arrays["xm"],
        xn=mode_arrays["xn"],
        xm_nyq=mode_arrays["xm_nyq"],
        xn_nyq=mode_arrays["xn_nyq"],
        constants=plan.constants,
        grids=plan.grids,
        surface_indices=jnp.asarray(selected),
        plan=plan,
        magnetic_only=False,
    )
    output = {**out, **fields}
    empty = np.empty((0, 0))
    symmetric = ("bmnc_b", "gmnc_b", "rmnc_b", "zmns_b", "numns_b")
    asymmetric = ("bmns_b", "gmns_b", "rmns_b", "zmnc_b", "numnc_b")
    input_names = _SYM_GEOM + _SYM_HALF
    asym_names = _ASYM_GEOM + _ASYM_HALF
    return boozer_mod.BoozerOutput(
        is_stellarator_symmetric=not w.lasym,
        n_field_periods=w.nfp,
        xm_b=np.asarray(out["ixm_b"]),
        xn_b=np.asarray(out["ixn_b"]),
        boozer_normalized_toroidal_flux=np.asarray(s_sel),
        normalized_toroidal_flux=w.normalized_toroidal_flux_half_grid_mesh[1:],
        boozer_flux_surface_indices=(np.asarray(output["jlist"]) - 2).tolist(),
        aspect=float(w.aspect),
        n_boozer_poloidal_modes=settings.n_poloidal_modes,
        max_boozer_toroidal_mode=settings.max_toroidal_mode,
        n_poloidal_modes=w.mpol,
        max_toroidal_mode=w.ntor,
        n_nyquist_poloidal_modes=int(modes["xm_nyq"].max()),
        max_nyquist_toroidal_mode=int(modes["xn_nyq"].max() // w.nfp),
        toroidal_flux=float(w.phi[-1]),
        **modes,
        phi=np.asarray(w.phi),
        phip=np.asarray(w.phipf),
        G=np.asarray(output["bvco_b"]),
        I=np.asarray(output["buco_b"]),
        G_all_flux_surfaces=np.asarray(w.bsubvmnc[0, 1:]),
        I_all_flux_surfaces=np.asarray(w.bsubumnc[0, 1:]),
        iota=np.asarray(w.iotas[1:]),
        **{name: np.asarray(output[name]).T for name in symmetric},
        **{name: np.asarray(output[name]).T if w.lasym else empty for name in asymmetric},
        **{name: np.asarray(output[name]).T for name in input_names},
        **{name: np.asarray(output[name]).T if w.lasym else empty for name in asym_names},
    )


boozer_mod.run_boozer = _jax_run_boozer


def load_hf_mhd_boundaries(raw_json_str: str, strict_hf_schema: bool = True) -> list[surface_rz_fourier.SurfaceRZFourier]:
    """Mirrors `evaluation.load_boundaries` in `proxima-fusion/constellaration-bench`."""
    arr = json.loads(raw_json_str)
    if not isinstance(arr, list) or not arr:
        raise ValueError("mhd_stable expects a non-empty JSON list of serialized SurfaceRZFourier strings.")
    boundaries = []
    for idx, elem in enumerate(arr):
        if strict_hf_schema and not isinstance(elem, str):
            raise TypeError(
                f"HF Space schema violation at index {idx}: expected JSON-serialized str for "
                f"SurfaceRZFourier.model_validate_json, got {type(elem).__name__}."
            )
        payload = elem if isinstance(elem, str) else json.dumps(elem)
        boundaries.append(surface_rz_fourier.SurfaceRZFourier.model_validate_json(payload))
    return boundaries


def evaluate_file(problem_type: str, json_path: str | Path, strict_hf_schema: bool = True) -> dict[str, Any]:
    t0 = time.perf_counter()
    text = Path(json_path).read_text(encoding="utf-8")
    raw = json.loads(text)
    b_raw = (
        raw["boundary_json"]
        if isinstance(raw, dict) and "boundary_json" in raw
        else (json.dumps(raw["boundary"]) if isinstance(raw, dict) and "boundary" in raw else text)
    )
    if isinstance(b_raw, dict):
        b_raw = json.dumps(b_raw)

    if problem_type == "geometrical":
        b = surface_rz_fourier.SurfaceRZFourier.model_validate_json(b_raw)
        res = problems.GeometricalProblem().evaluate(b)
        out: dict[str, Any] = {"score": float(res.score), "objective": float(res.objective), "feasibility": float(res.feasibility)}
    elif problem_type == "simple_to_build":
        b = surface_rz_fourier.SurfaceRZFourier.model_validate_json(b_raw)
        res = problems.SimpleToBuildQIStellarator().evaluate(b)
        out = {"score": float(res.score), "objective": float(res.objective), "feasibility": float(res.feasibility)}
    elif problem_type == "mhd_stable":
        bs = load_hf_mhd_boundaries(b_raw, strict_hf_schema=strict_hf_schema)
        res = problems.MHDStableQIStellarator().evaluate(bs)
        out = {
            "score": float(res.score),
            "n_boundaries": len(bs),
            "n_feasible": int(sum(1 for f in res.feasibility if f <= 0.01)),
            "max_feasibility": float(max(res.feasibility)) if res.feasibility else 0.0,
        }
    else:
        raise ValueError(f"Unknown problem_type: {problem_type}")
    out["elapsed_sec"] = round(time.perf_counter() - t0, 3)
    return out


def run_crash_test(s2b_path: Path) -> int:
    """Runs 3-vector positive + negative-control validation without SHA-256 theater."""
    print("[1/3] Positive control: evaluating certified simple_to_build boundary...", flush=True)
    pos = evaluate_file("simple_to_build", s2b_path)
    print(f"      score={pos['score']:.9f} | L_grad_B={pos['objective']:.6f} | feas={pos['feasibility']:.9f} ({pos['elapsed_sec']}s)")
    assert pos["score"] > 0.7237 and pos["feasibility"] <= 0.01001, f"Positive control failed: {pos}"

    print("[2/3] Negative control A: aspect-ratio violation (15% minor-radius shrink -> A > 10.1)...", flush=True)
    raw = json.loads(s2b_path.read_text(encoding="utf-8"))
    b_dict = json.loads(raw["boundary_json"]) if isinstance(raw, dict) and "boundary_json" in raw else raw
    rc = np.array(b_dict["r_cos"], dtype=float)
    zs = np.array(b_dict["z_sin"], dtype=float)
    rc[1:, :] *= 0.85
    zs[1:, :] *= 0.85
    bad_dict = dict(b_dict, r_cos=rc.tolist(), z_sin=zs.tolist())
    b_bad = surface_rz_fourier.SurfaceRZFourier.model_validate(bad_dict)
    res_bad = problems.SimpleToBuildQIStellarator().evaluate(b_bad)
    print(f"      perturbed score={float(res_bad.score):.6f} | feas={float(res_bad.feasibility):.6f}")
    assert float(res_bad.score) == 0.0 and float(res_bad.feasibility) > 0.05, "Negative control A failed to reject infeasible boundary!"

    print("[3/3] Negative control B: HF Space list[dict] schema violation check on mhd_stable...", flush=True)
    caught = False
    try:
        load_hf_mhd_boundaries(json.dumps([b_dict]), strict_hf_schema=True)
    except TypeError:
        caught = True
    assert caught, "Negative control B failed to reject raw dict inside mhd_stable JSON array!"
    good_list = load_hf_mhd_boundaries(json.dumps([json.dumps(b_dict)]), strict_hf_schema=True)
    assert len(good_list) == 1
    print("3-VECTOR EVALUATOR & HF-SCHEMA CRASH-TEST: PASS", flush=True)
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--problem", choices=["geometrical", "simple_to_build", "mhd_stable"], default="simple_to_build")
    ap.add_argument("--input", type=Path, default=None, help="Path to boundary JSON file.")
    ap.add_argument("--allow-dict-elements", action="store_true", help="Allow dict elements in mhd_stable list (off by default to match live HF Space).")
    ap.add_argument("--crash-test", action="store_true", help="Run 3-vector positive + negative-control crash test.")
    args = ap.parse_args()

    if args.crash_test:
        default_s2b = Path(__file__).resolve().parent / "results" / "simple_to_build_world1_0p723820.json"
        target = args.input or default_s2b
        return run_crash_test(target)
    if not args.input:
        ap.error("Pass --input <json> or --crash-test")
    res = evaluate_file(args.problem, args.input, strict_hf_schema=not args.allow_dict_elements)
    print(json.dumps(res, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
