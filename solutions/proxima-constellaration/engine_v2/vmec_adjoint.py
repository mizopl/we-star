"""vmec_adjoint.py - Cross-platform VMEC++ adjoint, Fortran-order Block-Thomas LU,
zero-NaN decomposed `post_vjp` (with optional `+1` `L_bulk` row), and drift-adaptive
dual-stream `HotRestartState` helpers.

Step-0 GIL finding (M5 Max, `vmecpp==0.9.5`):
  `geometry_state_vjp` (`0.98x` at 3T) and `exact_hessian_vector_product_transpose`
  (`1.01x` at 3T) hold the Python GIL; only `assemble_block_tridiagonal` and
  `vmecpp.run` release OpenMP threads. Accordingly, `implicit_vjps_batched` runs a
  lean single-threaded loop (skipping redundant `set_state` verified `0.00e+00` diff)
  while pairing with `K_active` active-set reduction and multi-model OpenMP assembly.
"""
from __future__ import annotations

import os
import resource
import sys
import time
import warnings
from pathlib import Path
from typing import Any

# Cross-platform package root discovery (ZERO hardcoded home-dir paths)
ENGINE_DIR = Path(__file__).resolve().parent
PROXIMA_ROOT = ENGINE_DIR.parent


def configure_runtime_env(threads: int = 3, veclib_threads: int | None = None) -> int:
    """Lock thread env vars BEFORE importing numpy/scipy/jax/vmecpp."""
    t = max(1, int(threads))
    os.environ["OMP_NUM_THREADS"] = str(t)
    os.environ["OPENBLAS_NUM_THREADS"] = "1"
    os.environ["MKL_NUM_THREADS"] = "1"
    if veclib_threads is None:
        # On macOS Apple Accelerate, VECLIB=2 gave 1.32x faster LU at ns_p=24, W=900
        # than VECLIB=1 with zero OpenMP contention (LU runs strictly after assembly).
        veclib_threads = 2 if sys.platform == "darwin" else 1
    os.environ["VECLIB_MAXIMUM_THREADS"] = str(max(1, int(veclib_threads)))
    os.environ["JAX_PLATFORMS"] = "cpu"
    os.environ["XLA_FLAGS"] = "--xla_cpu_multi_thread_eigen=false intra_op_parallelism_threads=1"
    warnings.filterwarnings("ignore")
    return t


def max_rss_mib() -> float:
    """Cross-platform peak RSS in MiB (macOS ru_maxrss=bytes, Linux=KiB)."""
    ru = float(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss)
    if sys.platform == "darwin":
        return ru / (1024.0 * 1024.0)
    return ru / 1024.0


def ensure_sys_paths() -> None:
    """Ensure PROXIMA_ROOT (for `engine_026`, `geom_gate`) is importable."""
    p_root = str(PROXIMA_ROOT)
    p_r8 = str(PROXIMA_ROOT / "r8")
    p_cdg = str(PROXIMA_ROOT / "colab_desc_gpu_wing")
    for p in (p_root, p_r8, p_cdg):
        if os.path.isdir(p) and p not in sys.path:
            sys.path.insert(0, p)


def import_science_stack(threads: int = 3) -> dict[str, Any]:
    """Import JAX/NumPy/SciPy/VMEC++/constellaration cleanly after env lock."""
    ensure_sys_paths()
    import jax

    jax.config.update("jax_enable_x64", True)
    import jax.numpy as jnp
    import numpy as np
    import scipy.linalg
    import vmecpp
    from vmecpp import autodiff as AD
    from vmecpp import autodiff_wout
    from vmecpp import geometry as VG
    from vmecpp.cpp import _vmecpp

    if not hasattr(vmecpp.VmecInput, "default"):
        vmecpp.VmecInput.default = classmethod(lambda cls: cls())  # type: ignore[attr-defined]

    from constellaration.geometry import surface_rz_fourier, surface_utils
    from constellaration.mhd import ideal_mhd_parameters as imp026

    import engine_026 as E

    # Re-lock thread env against any module-level setdefault drift
    os.environ["OMP_NUM_THREADS"] = str(max(1, int(threads)))
    os.environ["OPENBLAS_NUM_THREADS"] = "1"
    os.environ["MKL_NUM_THREADS"] = "1"

    return {
        "jax": jax,
        "jnp": jnp,
        "np": np,
        "scipy_linalg": scipy.linalg,
        "vmecpp": vmecpp,
        "AD": AD,
        "autodiff_wout": autodiff_wout,
        "VG": VG,
        "_vmecpp": _vmecpp,
        "surface_rz_fourier": surface_rz_fourier,
        "surface_utils": surface_utils,
        "imp026": imp026,
        "E": E,
    }


def ensure_trap12_validated(
    bnd: Any,
    nfp: int,
    nt_v: int,
    *,
    e_mod: Any | None = None,
    surf_mod: Any | None = None,
) -> tuple[Any, Any]:
    """Enforce Trap #1 (`mpol <= 10`) & Trap #2 (`|+nt_v| >= 1e-12` when `nt_v > 10`)
    with explicit copy-back returning `(SurfaceRZFourier, validated_bnd)`."""
    import numpy as np

    if e_mod is None:
        ensure_sys_paths()
        import engine_026 as e_mod  # type: ignore[no-redef]
    if surf_mod is None:
        from constellaration.geometry import surface_rz_fourier as surf_mod  # type: ignore[no-redef]

    arr = np.asarray(bnd, dtype=np.float64)
    assert arr.ndim == 3 and arr.shape[0] == 2, f"Bad bnd ndim/axis0: {arr.shape}"
    mp_v = int(arr.shape[1])
    assert mp_v <= 10, f"Trap #1 violation: mpol={mp_v} > 10"
    assert arr.shape[2] == 2 * nt_v + 1, f"Bad bnd ntor dim: {arr.shape} vs nt_v={nt_v}"

    out = arr.copy()
    if nt_v > 10:
        pos_edge = max(float(np.max(np.abs(out[0, :, -1]))), float(np.max(np.abs(out[1, :, -1]))))
        if pos_edge <= 1.0e-14:
            out[0, 1, -1] = 1.0e-12

    surf = e_mod.bnd_to_surface(out, int(nfp))
    rc_np = np.asarray(surf.r_cos)
    zs_np = np.asarray(surf.z_sin)
    assert rc_np.shape[0] <= 10, f"Trap #1 shape drift: {rc_np.shape}"
    if nt_v > 10:
        edge_pos = max(float(np.max(np.abs(rc_np[:, -1]))), float(np.max(np.abs(zs_np[:, -1]))))
        assert edge_pos > 1.0e-15, f"Trap #2 edge vanished: {edge_pos}"
        mm, mn = surf_mod.get_largest_non_zero_modes(surf)
        assert int(mm) <= 9, f"Trap #1 max_m={mm} > 9"
        assert int(mn) == nt_v, f"Trap #2 max_n={mn} != {nt_v}"
    return surf, out


def safe_get_static_modes(tpl: Any, nfp: int, mp_v: int, nt_v: int, *, e_mod: Any | None = None) -> dict[str, Any]:
    """Read `(xm, xn, xm_nyq, xn_nyq)` safely at `ns=17`, falling back to a circular torus."""
    import numpy as np

    if e_mod is None:
        ensure_sys_paths()
        import engine_026 as e_mod  # type: ignore[no-redef]
    try:
        t_fast = tpl.model_copy(update={
            "ns_array": np.array([17]),
            "ftol_array": np.array([1e-9]),
            "niter_array": np.array([12000]),
        })
        return e_mod.get_static_modes(t_fast)
    except Exception:
        rbc = np.zeros((mp_v, 2 * nt_v + 1), dtype=np.float64)
        zbs = np.zeros((mp_v, 2 * nt_v + 1), dtype=np.float64)
        rbc[0, nt_v] = 1.0
        rbc[1, nt_v] = 0.15
        zbs[1, nt_v] = 0.15
        if nt_v > 10:
            rbc[1, -1] = 1.0e-12
        t_circ = tpl.model_copy(update={
            "rbc": rbc,
            "zbs": zbs,
            "ns_array": np.array([17]),
            "ftol_array": np.array([1e-10]),
            "niter_array": np.array([4000]),
        })
        return e_mod.get_static_modes(t_circ)


def gsqrt_min_med_ratio(wout: Any, nfp: int, n_theta: int = 24, n_zeta: int = 16) -> float:
    """Compute signed-normalized `min(g_sqrt) / median(|g_sqrt|)` on `(s>=1, theta, zeta)`."""
    import numpy as np

    gmnc = np.asarray(wout.gmnc, dtype=np.float64)
    xm = np.asarray(wout.xm_nyq, dtype=np.float64)
    xn = np.asarray(wout.xn_nyq, dtype=np.float64)
    if gmnc.shape[0] != xm.shape[0] and gmnc.shape[1] == xm.shape[0]:
        gmnc = gmnc.T
    gm = gmnc[:, 1:] if gmnc.shape[1] > 1 else gmnc
    th = np.linspace(0.0, 2.0 * np.pi, n_theta, endpoint=False)
    ze = np.linspace(0.0, 2.0 * np.pi / max(1, int(nfp)), n_zeta, endpoint=False)
    TH, ZE = np.meshgrid(th, ze, indexing="ij")
    C = np.cos(xm[:, None] * TH.ravel()[None, :] - xn[:, None] * ZE.ravel()[None, :])
    g_vals = gm.T @ C
    med = float(np.median(np.abs(g_vals)))
    if med <= 1e-30:
        return 0.0
    sgn = 1.0 if float(np.median(g_vals)) >= 0.0 else -1.0
    return float(np.min(sgn * g_vals) / med)


def prescreen_ns17_d70(boundary_json: str, *, include_d50: bool = True, g70_floor: float = 0.35) -> dict[str, Any]:
    """Fast `~0.5-1s` `ns=17 delt=0.70` (and optional `delt=0.50`) Jacobian pre-screen."""
    import numpy as np
    import vmecpp
    from vmecpp.cpp import _vmecpp

    ensure_sys_paths()
    if not hasattr(vmecpp.VmecInput, "default"):
        vmecpp.VmecInput.default = classmethod(lambda cls: cls())  # type: ignore[attr-defined]
    from constellaration.geometry import surface_rz_fourier
    import engine_026 as E

    t0 = time.perf_counter()
    surf = surface_rz_fourier.SurfaceRZFourier.model_validate_json(boundary_json)
    nfp = int(surf.n_field_periods)
    rc = np.asarray(surf.r_cos)
    mp_v = int(rc.shape[0])
    nt_v = int((rc.shape[1] - 1) // 2)
    res: dict[str, Any] = {
        "ns17_d50_ok": False,
        "ns17_d70_ok": False,
        "g_ratio_d50": -1.0,
        "g_ratio_d70": -1.0,
    }
    checks = ((0.50, "d50"), (0.70, "d70")) if include_d50 else ((0.70, "d70"),)
    for delt, key in checks:
        try:
            tpl = E.build_vmec_template(surf, mpol=mp_v, ntor=nt_v, ns_array=(17,), ftol=1e-10, niter_array=(5000,), delt=delt)
            tpl.always_fix_m1_gauge = False
            out = _vmecpp.run(tpl._to_cpp_vmecindata(), max_threads=1, verbose=_vmecpp.OutputMode.SILENT)
            ratio = gsqrt_min_med_ratio(out.wout, nfp)
            res[f"ns17_{key}_ok"] = True
            res[f"g_ratio_{key}"] = round(ratio, 5)
        except Exception as exc:
            res[f"ns17_{key}_err"] = f"{type(exc).__name__}: {str(exc)[:100]}"
    base_ok = (res["ns17_d50_ok"] if include_d50 else True) and res["ns17_d70_ok"]
    res["prescreen_pass"] = bool(base_ok and res["g_ratio_d70"] >= g70_floor)
    res["dt_prescreen_s"] = round(time.perf_counter() - t0, 3)
    return res


def filter_fresh_milestones(milestones: list[float], a_seed: float, tol: float = 0.05) -> list[float]:
    """Drop stale milestones `m >= a_seed - tol` so `down_a` doesn't waste k=1 cold RAs."""
    return sorted([float(m) for m in milestones if float(m) < float(a_seed) - float(tol)], reverse=True)


def adapt_cold_reanchor_interval(
    cur_every: int,
    abs_cold_dL: float,
    *,
    min_every: int = 5,
    max_every: int = 16,
) -> int:
    """Drift-adaptive cold re-anchor interval in `[min_every, max_every]`."""
    if cur_every <= 0:
        return 0
    d = abs(float(abs_cold_dL))
    if d <= 0.015:
        return min(max_every, cur_every + 4)
    if d <= 0.030:
        return min(max_every, cur_every + 2)
    if d >= 0.060:
        return max(min_every, max(min_every, cur_every // 2))
    if d >= 0.040:
        return max(min_every, cur_every - 2)
    return max(min_every, min(max_every, cur_every))


def should_cold_reanchor(
    acc_since_cold: int,
    A_cur: float,
    A_last_cold: float,
    every: int,
    dA_thresh: float = 0.30,
) -> tuple[bool, str]:
    """Trigger cold Stream-F re-anchor on step count or aspect shift."""
    if every <= 0:
        return False, ""
    if acc_since_cold >= every:
        return True, f"every_{every}"
    if abs(A_cur - A_last_cold) >= dA_thresh:
        return True, f"dA_{abs(A_cur - A_last_cold):.3f}"
    return False, ""


class DualStreamHotState:
    """Isolated `f->f` (`gauge=False`) and `g->g` (`gauge=True`) `HotRestartState` manager."""

    def __init__(
        self,
        *,
        tpl_cold: Any,
        tpl_warm_g: Any,
        tpl_warm_f13: Any,
        tpl_warm_f14: Any,
        tpl_adj: Any,
        niter_true: tuple[int, ...],
        ftol_true: float,
        n_threads: int,
        _vmecpp_mod: Any,
        imp026_mod: Any,
        ns_fin: int,
    ) -> None:
        self.tpl_cold = tpl_cold
        self.tpl_warm_g = tpl_warm_g
        self.tpl_warm_f13 = tpl_warm_f13
        self.tpl_warm_f14 = tpl_warm_f14
        self.tpl_adj = tpl_adj
        self.niter_true = tuple(int(x) for x in niter_true)
        self.ftol_true = float(ftol_true)
        self.n_threads = max(1, int(n_threads))
        self._vmecpp = _vmecpp_mod
        self.imp026 = imp026_mod
        self.ns_fin = int(ns_fin)
        self.out_f: Any = None
        self.out_g: Any = None
        self.g_stale: bool = True

    def refresh_phiedge(self, surf: Any) -> float:
        new_phi = float(self.imp026.boundary_to_ideal_mhd_parameters(surf).boundary_toroidal_flux)
        self.tpl_cold = self.tpl_cold.model_copy(update={"phiedge": new_phi})
        self.tpl_warm_g = self.tpl_warm_g.model_copy(update={"phiedge": new_phi})
        self.tpl_warm_f13 = self.tpl_warm_f13.model_copy(update={"phiedge": new_phi})
        self.tpl_warm_f14 = self.tpl_warm_f14.model_copy(update={"phiedge": new_phi})
        self.tpl_adj = self.tpl_adj.model_copy(update={"phiedge": new_phi})
        return new_phi

    def run_cold_f(self, b: Any, ftol_c: float | None = None) -> Any:
        import numpy as np

        ft = self.ftol_true if ftol_c is None else float(ftol_c)
        n_s = len(self.tpl_cold.ns_array)
        if self.ns_fin >= 99 and n_s == 3:
            fa = np.array([1e-17, 1e-17, ft], dtype=np.float64)
        else:
            fa = np.full(n_s, ft, dtype=np.float64)
        tpl_cf = self.tpl_cold.model_copy(update={
            "rbc": b[0],
            "zbs": b[1],
            "ftol_array": fa,
            "niter_array": np.asarray(self.niter_true, dtype=int),
            "always_fix_m1_gauge": False,
        })
        return self._vmecpp.run(
            tpl_cf._to_cpp_vmecindata(),
            max_threads=self.n_threads,
            verbose=self._vmecpp.OutputMode.SILENT,
        )

    def run_warm_g(self, b: Any, wprev: Any) -> Any:
        ind = self.tpl_warm_g.model_copy(update={"rbc": b[0], "zbs": b[1]})._to_cpp_vmecindata()
        return self._vmecpp.run(
            ind,
            initial_state=self._vmecpp.HotRestartState(wprev, ind),
            max_threads=self.n_threads,
            verbose=self._vmecpp.OutputMode.SILENT,
        )

    def run_cold_g(self, b: Any) -> Any:
        import numpy as np

        n_s = len(self.tpl_cold.ns_array)
        tpl_cg = self.tpl_cold.model_copy(update={
            "rbc": b[0],
            "zbs": b[1],
            "ftol_array": np.full(n_s, float(self.tpl_warm_g.ftol_array[-1]), dtype=np.float64),
            "niter_array": np.asarray(self.tpl_cold.niter_array, dtype=int),
            "always_fix_m1_gauge": True,
        })
        return self._vmecpp.run(
            tpl_cg._to_cpp_vmecindata(),
            max_threads=self.n_threads,
            verbose=self._vmecpp.OutputMode.SILENT,
        )

    def run_warm_f13(self, b: Any, wprev: Any | None = None) -> Any:
        wp = self.out_f.wout if wprev is None else wprev
        ind = self.tpl_warm_f13.model_copy(update={"rbc": b[0], "zbs": b[1]})._to_cpp_vmecindata()
        return self._vmecpp.run(
            ind,
            initial_state=self._vmecpp.HotRestartState(wp, ind),
            max_threads=self.n_threads,
            verbose=self._vmecpp.OutputMode.SILENT,
        )

    def run_warm_f14(self, b: Any, wprev: Any) -> Any:
        ind = self.tpl_warm_f14.model_copy(update={"rbc": b[0], "zbs": b[1]})._to_cpp_vmecindata()
        return self._vmecpp.run(
            ind,
            initial_state=self._vmecpp.HotRestartState(wprev, ind),
            max_threads=self.n_threads,
            verbose=self._vmecpp.OutputMode.SILENT,
        )

    def ensure_g_synced(self, b: Any) -> None:
        if not self.g_stale and self.out_g is not None:
            return
        try:
            seed_w = self.out_g.wout if self.out_g is not None else self.out_f.wout
            self.out_g = self.run_warm_g(b, seed_w)
        except Exception:
            self.out_g = self.run_cold_g(b)
        self.g_stale = False


class _LeanFactorizedMatrix:
    """Zero-copy in-place Fortran-order Block-Thomas LU using LAPACK/BLAS directly.

    `blocks` has shape `(3, ns_p, width, width)` in C-order where C++ wrote each block
    transposed (`start_f + loc`, so row=`local_index` has stride 1 and col=`loc` has
    stride `width`), meaning every full `(width, width)` block IS Fortran-contiguous!
    For any surface with `mj < width` (typically only `s=0`), a tiny contiguous slice
    copy keeps `dgetrf`/`dgetrs`/`dgemm` strictly copy-free across all remaining surfaces.
    """

    def __init__(self, blocks: Any, members: list[Any]) -> None:
        import numpy as np
        import scipy.linalg.blas as blas
        import scipy.linalg.lapack as lap

        self._dgetrf = lap.dgetrf
        self._dgetrs = lap.dgetrs
        self._dgemm = blas.dgemm
        self.blocks = blocks
        self.members = members
        self.ns = len(members)
        width = int(blocks.shape[2])

        self.pivs: list[Any] = []
        self._lu_slices: list[Any] = []
        self._lo_slices: list[Any | None] = [None]
        self._up_slices: list[Any | None] = []

        lower_arr, diag_arr, upper_arr = blocks[0], blocks[1], blocks[2]

        def _f_view(mat_2d: Any, r: int, c: int) -> Any:
            if r == width and c == width:
                # Zero-copy Fortran view of the C-order transposed tile!
                return mat_2d.T
            return np.asfortranarray(mat_2d.T[:r, :c])

        for j in range(self.ns):
            mj = int(members[j].size)
            diag = _f_view(diag_arr[j], mj, mj)
            if j > 0:
                mjm1 = int(members[j - 1].size)
                lo = _f_view(lower_arr[j], mj, mjm1)
                up_prev = _f_view(upper_arr[j - 1], mjm1, mj)
                _, info_s = self._dgetrs(self._lu_slices[j - 1], self.pivs[j - 1], up_prev, trans=0, overwrite_b=1)
                if info_s != 0:
                    raise RuntimeError(f"Block-Thomas dgetrs failed at j={j}: info={info_s}")
                self._dgemm(alpha=-1.0, a=lo, b=up_prev, beta=1.0, c=diag, overwrite_c=1)
                self._lo_slices.append(lo)
                self._up_slices.append(up_prev)
            lu, piv, info_f = self._dgetrf(diag, overwrite_a=1)
            if info_f != 0:
                raise RuntimeError(f"Block-Thomas dgetrf failed at j={j}: info={info_f}")
            if lu.base is not diag.base:
                diag[...] = lu
            self._lu_slices.append(diag)
            self.pivs.append(piv)
        self._up_slices.append(None)

    def solve(self, rhs: Any) -> Any:
        import numpy as np

        rhs2 = np.asarray(rhs if rhs.ndim == 2 else rhs[:, None], dtype=np.float64)
        solved: list[Any] = []
        for j, mem in enumerate(self.members):
            fwd = np.asfortranarray(rhs2[mem])
            if j > 0:
                self._dgemm(alpha=-1.0, a=self._lo_slices[j], b=solved[j - 1], beta=1.0, c=fwd, overwrite_c=1)
            x_f, info = self._dgetrs(self._lu_slices[j], self.pivs[j], fwd, trans=0, overwrite_b=1)
            if info != 0:
                raise RuntimeError(f"Block-Thomas solve dgetrs failed at j={j}: info={info}")
            solved.append(x_f if x_f.flags.f_contiguous else np.asfortranarray(x_f))
        result = np.zeros_like(rhs2, dtype=np.float64)
        for j in range(self.ns - 1, -1, -1):
            x_j = solved[j]
            if j + 1 < self.ns:
                self._dgemm(alpha=-1.0, a=self._up_slices[j], b=solved[j + 1], beta=1.0, c=x_j, overwrite_c=1)
            result[self.members[j]] = x_j
        return result if rhs.ndim == 2 else result[:, 0]


class CachedAdjointContext:
    """Persistent Fortran-order `blocks` buffer + streaming 1-color Hessian assembly
    + zero-copy in-place Block-Thomas LU (`_LeanFactorizedMatrix`)."""

    def __init__(self, n_threads: int, *, reuse_blocks: bool = True, chunk_modes: int = 180) -> None:
        self.n_threads = max(1, int(n_threads))
        self.reuse_blocks = bool(reuse_blocks)
        self.chunk_modes = int(chunk_modes)
        self.interior: Any = None
        self.prescribed: Any = None
        self.gauge: Any = None
        self.members: list[Any] | None = None
        self._state_size: int = 0
        self._ns_p: int = 0
        self._width: int = 0
        self._color_groups: list[list[tuple[int, Any]]] | None = None
        self._entry: Any = None
        self._probed: list[Any] | None = None
        self._start_f: list[Any] | None = None
        self._local_index: Any = None
        self._interior_i32: Any = None
        self._blocks_buf: Any = None
        self.t_factor_last: float = 0.0
        self.t_clone_last: float = 0.0
        self.t_asm_last: float = 0.0
        self.t_lu_last: float = 0.0

    def release_buffer(self) -> None:
        self._blocks_buf = None

    def ensure_plan(self, model: Any, ad_mod: Any) -> None:
        import numpy as np

        if self.interior is not None:
            return
        interior, boundary = ad_mod._interior_and_boundary(model)
        gauge = ad_mod._gauge_entries(model)
        interior = np.setdiff1d(interior, gauge)
        prescribed = np.concatenate([boundary, gauge])
        interior = ad_mod._structural_nullfree_interior(model, interior)

        state_size = int(np.asarray(model.get_state()).size)
        modes_per_surface = model.mpol * (model.ntor + 1)
        surface = np.zeros(state_size, dtype=np.int64)
        mode = np.zeros(state_size, dtype=np.int64)
        for index, span in enumerate(ad_mod._span_slices(model).values()):
            local = np.arange(span.stop - span.start)
            surface[span] = local // modes_per_surface
            mode[span] = index * modes_per_surface + local % modes_per_surface
        solved_surface = surface[interior]
        ns_p = int(solved_surface.max()) + 1
        members = [np.nonzero(solved_surface == j)[0] for j in range(ns_p)]
        local_index = np.zeros(interior.size, dtype=np.int64)
        for gm in members:
            local_index[gm] = np.arange(gm.size)

        width = max(gm.size for gm in members)
        n_modes = int(mode.max()) + 1
        group_key = (solved_surface % 3) * n_modes + mode[interior]
        order = np.argsort(group_key, kind="stable")
        boundaries = np.flatnonzero(np.diff(group_key[order])) + 1
        entry = np.full((ns_p + 2, n_modes), -1, dtype=np.int32)
        entry[solved_surface + 1, mode[interior]] = np.arange(interior.size, dtype=np.int32)

        probed, start_f = [], []
        for color in range(3):
            col_s = solved_surface - ((solved_surface - color + 1) % 3 - 1)
            band = col_s - solved_surface + 1
            # Transposed target offset: row=`local_index` gets stride `width`, col=`loc` gets stride `1`
            # -> `.T` of each C-order `(width, width)` slice is Fortran-contiguous!
            start_f.append((((2 - band) * ns_p + col_s) * (width ** 2) + width * local_index).astype(np.int32))
            probed.append((col_s + 1).astype(np.int32))

        color_groups: list[list[tuple[int, Any]]] = [[], [], []]
        for grp in np.split(order, boundaries):
            color, probed_mode = divmod(int(group_key[grp[0]]), n_modes)
            g_idx = interior[grp].astype(np.int32)
            color_groups[color].append((probed_mode, g_idx))

        self.interior = interior
        self.prescribed = prescribed
        self.gauge = gauge
        self.members = members
        self._state_size = state_size
        self._ns_p = ns_p
        self._width = width
        self._entry = entry
        self._probed = probed
        self._start_f = start_f
        self._local_index = local_index.astype(np.int32)
        self._interior_i32 = interior.astype(np.int32)
        self._color_groups = color_groups

    def _assemble_color_chunk(self, models: list[Any], blocks_flat: Any, color: int, ad_mod: Any, _vmecpp_mod: Any) -> None:
        import numpy as np

        assert self._color_groups is not None and self._entry is not None
        assert self._probed is not None and self._start_f is not None and self._local_index is not None
        groups = self._color_groups[color]
        entry = self._entry
        probed_c = self._probed[color]
        start_c = self._start_f[color]
        loc = self._local_index
        interior_i32 = self._interior_i32
        for s in range(0, len(groups), self.chunk_modes):
            sub = groups[s : s + self.chunk_modes]
            g_parts, r_g_parts, r_t_parts = [], [], []
            for probed_mode, g_idx in sub:
                col = entry[probed_c, probed_mode]
                rows = np.flatnonzero(col >= 0)
                g_parts.append(g_idx)
                r_g_parts.append(interior_i32[rows])
                # Transposed write: `col` is stride-1, `row` is stride-`width`
                r_t_parts.append(start_c[rows] + loc[col[rows]])
            g_off = np.cumsum([0, *(p.size for p in g_parts)], dtype=np.int32)
            r_off = np.cumsum([0, *(p.size for p in r_g_parts)], dtype=np.int32)
            _vmecpp_mod.assemble_block_tridiagonal(
                models,
                self._state_size,
                g_off,
                np.concatenate(g_parts),
                r_off,
                np.concatenate(r_g_parts),
                np.concatenate(r_t_parts),
                blocks_flat,
                True,
                ad_mod._DIFFERENCE_STEP,
            )

    def factorize(self, model: Any, ind_w: Any, state: Any, ad_mod: Any, _vmecpp_mod: Any) -> Any:
        import numpy as np

        t0 = time.perf_counter()
        self.ensure_plan(model, ad_mod)
        assert self.interior is not None and self.prescribed is not None and self.gauge is not None and self.members is not None

        t_c0 = time.perf_counter()
        extra_models = []
        if self.n_threads > 1:
            for _ in range(self.n_threads - 1):
                em = _vmecpp_mod.VmecModel.create(ind_w, model.ns)
                em.set_state(state)
                em.evaluate(2, 2, True)
                extra_models.append(em)
        self.t_clone_last = time.perf_counter() - t_c0

        need_shape = (3, self._ns_p, self._width, self._width)
        if self.reuse_blocks and self._blocks_buf is not None and self._blocks_buf.shape == need_shape:
            blocks = self._blocks_buf
            blocks.fill(0.0)
        else:
            blocks = np.zeros(need_shape, dtype=np.float64)
            if self.reuse_blocks:
                self._blocks_buf = blocks

        blocks_flat = blocks.reshape(-1)
        models = [model, *extra_models]
        t_a0 = time.perf_counter()
        for color in range(3):
            self._assemble_color_chunk(models, blocks_flat, color, ad_mod, _vmecpp_mod)
        self.t_asm_last = time.perf_counter() - t_a0
        del models, extra_models

        t_l0 = time.perf_counter()
        lean_mat = _LeanFactorizedMatrix(blocks, self.members)
        self.t_lu_last = time.perf_counter() - t_l0
        self.t_factor_last = time.perf_counter() - t0
        return ad_mod._Factorization(self.interior, self.prescribed, self.gauge, lean_mat)


def geom_from_flat(flat: Any, ns: int, mpol: int, ntor: int, nfp: int, ad_mod: Any, vg_mod: Any, jnp_mod: Any) -> Any:
    modes = ns * mpol * (ntor + 1)
    arrays = [jnp_mod.asarray(flat[:ns], dtype=jnp_mod.float64), jnp_mod.asarray(flat[ns : 2 * ns], dtype=jnp_mod.float64)]
    offset = 2 * ns
    for _ in ad_mod._GEOMETRY_COEFFICIENTS:
        arrays.append(jnp_mod.asarray(flat[offset : offset + modes].reshape(ns, mpol, ntor + 1), dtype=jnp_mod.float64))
        offset += modes
    return vg_mod.Geometry(*arrays, nfp=nfp)


def pack_geom_bars_leaf_by_leaf(geom_bars_tree: Any, M: int, ad_mod: Any) -> Any:
    """Pre-allocate `geom_bars_flat` and copy leaf-by-leaf (saves ~240 MiB/proc peak)."""
    import numpy as np

    f0 = np.asarray(geom_bars_tree.toroidal_flux, dtype=np.float64).reshape(M, -1)
    ns_cols = f0.shape[1]
    c0 = np.asarray(getattr(geom_bars_tree, ad_mod._GEOMETRY_COEFFICIENTS[0]), dtype=np.float64).reshape(M, -1)
    mode_cols = c0.shape[1]
    total_cols = 2 * ns_cols + len(ad_mod._GEOMETRY_COEFFICIENTS) * mode_cols

    out = np.empty((M, total_cols), dtype=np.float64)
    out[:, :ns_cols] = f0
    del f0
    f1 = np.asarray(geom_bars_tree.poloidal_flux, dtype=np.float64).reshape(M, -1)
    out[:, ns_cols : 2 * ns_cols] = f1
    del f1
    off = 2 * ns_cols
    out[:, off : off + mode_cols] = c0
    del c0
    off += mode_cols
    for cname in ad_mod._GEOMETRY_COEFFICIENTS[1:]:
        leaf = np.asarray(getattr(geom_bars_tree, cname), dtype=np.float64).reshape(M, -1)
        out[:, off : off + mode_cols] = leaf
        off += mode_cols
        del leaf
    assert off == total_cols
    return out


def implicit_vjps_batched(
    model: Any,
    geometry_bars: Any,
    factorization: Any,
    ad_mod: Any,
    *,
    with_profiles: bool = False,
) -> tuple[Any, Any, dict[str, float]]:
    """Exact single-threaded batched BLAS-3 implicit VJP (skips redundant `set_state` in `gsv`,
    verified `0.00e+00` diff on M5 Max; checks exact `H^T v` residual `<= 1e-6`)."""
    import numpy as np

    if not getattr(model, "has_exact_force_jacobian", False):
        raise RuntimeError("VMEC++ build lacks exact force Jacobian")
    if not model.always_fix_m1_gauge:
        raise RuntimeError("Model requires always_fix_m1_gauge=True")
    gb = np.asarray(geometry_bars, dtype=np.float64).reshape(-1, np.shape(geometry_bars)[-1])
    M = int(gb.shape[0])
    ns = int(model.ns)
    n_state = int(np.asarray(model.get_state()).size)

    t0 = time.perf_counter()
    S_bar = np.empty((n_state, M), dtype=np.float64, order="F")
    for j in range(M):
        S_bar[:, j] = np.asarray(
            model.geometry_state_vjp(gb[j, 2 * ns :], gb[j, ns : 2 * ns]),
            dtype=np.float64,
        )
    t_gsv = time.perf_counter() - t0

    interior = factorization.interior
    prescribed = factorization.prescribed

    t1 = time.perf_counter()
    X_int = factorization.matrix.solve(S_bar[interior, :])
    t_sol = time.perf_counter() - t1

    t2 = time.perf_counter()
    boundary_bars = []
    profile_bars = []
    embedded = np.zeros(n_state, dtype=np.float64)
    full_state_bar = np.zeros(n_state, dtype=np.float64)
    for j in range(M):
        embedded.fill(0.0)
        embedded[interior] = X_int[:, j]
        transposed = np.asarray(
            model.exact_hessian_vector_product_transpose(embedded),
            dtype=np.float64,
        )
        res_num = float(np.linalg.norm(transposed[interior] - S_bar[interior, j]))
        res_den = max(float(np.linalg.norm(S_bar[interior, j])), 1.0e-300)
        if res_num > 1.0e-6 * res_den:
            raise RuntimeError(f"Implicit adjoint residual failed row {j}: rel_res={res_num / res_den:.3e}")
        full_state_bar.fill(0.0)
        full_state_bar[prescribed] = S_bar[prescribed, j] - transposed[prescribed]
        pulled = ad_mod._pull_gauge_back_to_boundary(model, full_state_bar, factorization.gauge)
        boundary_bars.append(ad_mod._boundary_from_state_vjp(model, pulled))
        if with_profiles:
            pol_bar = gb[j, ns : 2 * ns]
            pb = np.stack(model.profile_vjp(-embedded, pol_bar))
            pb[1] *= -1.0 if model.have_to_flip_theta else 1.0
            profile_bars.append(pb)
        else:
            profile_bars.append(np.zeros((3, ns - 1), dtype=np.float64))
    t_ht = time.perf_counter() - t2
    return np.stack(boundary_bars), np.stack(profile_bars), {
        "t_gsv": t_gsv,
        "t_sol": t_sol,
        "t_ht": t_ht,
    }


def make_l_grad_b_edge_at_idx_fn(
    xm: Any,
    xn: Any,
    xm_nyq: Any,
    xn_nyq: Any,
    nfp: int,
    mpol: int,
    ntor: int,
    ns_orig: int,
    grid_mult: int = 1,
    *,
    stk: dict[str, Any],
):
    """Exact `constellaration==0.2.6` 4-surface `L_grad_B` evaluated strictly at `sel_idx`."""
    jnp = stk["jnp"]
    np = stk["np"]
    surface_utils = stk["surface_utils"]

    nt0, np0 = surface_utils.n_poloidal_toroidal_points_to_satisfy_nyquist_criterion(mpol, ntor)
    nt = nt0 if grid_mult == 1 else grid_mult * (nt0 - 1) + 1
    np_ = np0 if grid_mult == 1 else grid_mult * (np0 - 1) + 1
    theta = np.linspace(0.0, 2.0 * np.pi, nt)
    phi = np.linspace(0.0, np.pi / nfp, np_)
    T, P = np.meshgrid(theta, phi, indexing="ij")
    t_flat = T.reshape(-1)
    p_flat = P.reshape(-1)

    ang = xm[:, None] * t_flat[None, :] - xn[:, None] * p_flat[None, :]
    cos_a_all = jnp.asarray(np.cos(ang))
    sin_a_all = jnp.asarray(np.sin(ang))
    xm_j = jnp.asarray(xm, dtype=jnp.float64)
    xn_j = jnp.asarray(xn, dtype=jnp.float64)

    ang_n = xm_nyq[:, None] * t_flat[None, :] - xn_nyq[:, None] * p_flat[None, :]
    cos_n_all = jnp.asarray(np.cos(ang_n))
    sin_n_all = jnp.asarray(np.sin(ang_n))
    xmn_j = jnp.asarray(xm_nyq, dtype=jnp.float64)
    xnn_j = jnp.asarray(xn_nyq, dtype=jnp.float64)

    cos_phi_all = jnp.asarray(np.cos(p_flat))
    sin_phi_all = jnp.asarray(np.sin(p_flat))
    w_full_d = jnp.asarray([-1.0 / 3.0, 1.5, -3.0, 11.0 / 6.0])
    w_half_v = jnp.asarray([0.25, -1.0, 7.0 / 4.0])
    w_half_d = jnp.asarray([-1.0 / 8.0, 11.0 / 8.0, -27.0 / 8.0, 17.0 / 8.0])
    ds = 1.0 / float(ns_orig - 1)

    def l_edge_at_idx(sub, sel_idx):
        rm_l, zm_l, gm_l, bm_l, bu_l, bv_l, am = sub
        cos_a = cos_a_all[:, sel_idx]
        sin_a = sin_a_all[:, sel_idx]
        cos_n = cos_n_all[:, sel_idx]
        sin_n = sin_n_all[:, sel_idx]
        cos_phi = cos_phi_all[sel_idx]
        sin_phi = sin_phi_all[sel_idx]

        rm = rm_l[:, -1]
        zm = zm_l[:, -1]
        drm = (rm_l @ w_full_d) / ds
        dzm = (zm_l @ w_full_d) / ds
        gm = gm_l[:, -3:] @ w_half_v
        bm = bm_l[:, -3:] @ w_half_v
        bu = bu_l[:, -3:] @ w_half_v
        bv = bv_l[:, -3:] @ w_half_v
        dbu = (bu_l @ w_half_d) / ds
        dbv = (bv_l @ w_half_d) / ds

        R = rm @ cos_a
        dR_t = -(rm * xm_j) @ sin_a
        dR_p = (rm * xn_j) @ sin_a
        d2R_tt = -(rm * xm_j ** 2) @ cos_a
        d2R_tp = (rm * xm_j * xn_j) @ cos_a
        d2R_pp = -(rm * xn_j ** 2) @ cos_a
        dZ_t = (zm * xm_j) @ cos_a
        dZ_p = -(zm * xn_j) @ cos_a
        d2Z_tt = -(zm * xm_j ** 2) @ sin_a
        d2Z_tp = (zm * xm_j * xn_j) @ sin_a
        d2Z_pp = -(zm * xn_j ** 2) @ sin_a
        dR_s = drm @ cos_a
        dZ_s = dzm @ sin_a
        d2R_st = -(drm * xm_j) @ sin_a
        d2R_sp = (drm * xn_j) @ sin_a
        d2Z_st = (dzm * xm_j) @ cos_a
        d2Z_sp = -(dzm * xn_j) @ cos_a
        B = bm @ cos_n
        sg = gm @ cos_n
        Bt = bu @ cos_n
        Bp = bv @ cos_n
        dBt_t = -(bu * xmn_j) @ sin_n
        dBp_t = -(bv * xmn_j) @ sin_n
        dBt_p = (bu * xnn_j) @ sin_n
        dBp_p = (bv * xnn_j) @ sin_n
        dBt_s = dbu @ cos_n
        dBp_s = dbv @ cos_n

        gs_R = -dZ_t * R / sg
        gs_phi = (dR_p * dZ_t - dR_t * dZ_p) / sg
        gs_Z = dR_t * R / sg
        gs_X = gs_R * cos_phi - gs_phi * sin_phi
        gs_Y = gs_R * sin_phi + gs_phi * cos_phi
        gt_R = dZ_s * R / sg
        gt_phi = (dR_s * dZ_p - dR_p * dZ_s) / sg
        gt_Z = -dR_s * R / sg
        gt_X = gt_R * cos_phi - gt_phi * sin_phi
        gt_Y = gt_R * sin_phi + gt_phi * cos_phi
        gp_X = -sin_phi / R
        gp_Y = cos_phi / R

        dBX_s = dBt_s * dR_t * cos_phi + Bt * d2R_st * cos_phi + dBp_s * dR_p * cos_phi + Bp * d2R_sp * cos_phi - dBp_s * R * sin_phi - Bp * dR_s * sin_phi
        dBX_t = dBt_t * dR_t * cos_phi + Bt * d2R_tt * cos_phi + dBp_t * dR_p * cos_phi + Bp * d2R_tp * cos_phi - dBp_t * R * sin_phi - Bp * dR_t * sin_phi
        dBX_p = dBt_p * dR_t * cos_phi + Bt * d2R_tp * cos_phi - Bt * dR_t * sin_phi + dBp_p * dR_p * cos_phi + Bp * d2R_pp * cos_phi - Bp * dR_p * sin_phi - dBp_p * R * sin_phi - Bp * dR_p * sin_phi - Bp * R * cos_phi
        dBY_s = dBt_s * dR_t * sin_phi + Bt * d2R_st * sin_phi + dBp_s * dR_p * sin_phi + Bp * d2R_sp * sin_phi + dBp_s * R * cos_phi + Bp * dR_s * cos_phi
        dBY_t = dBt_t * dR_t * sin_phi + Bt * d2R_tt * sin_phi + dBp_t * dR_p * sin_phi + Bp * d2R_tp * sin_phi + dBp_t * R * cos_phi + Bp * dR_t * cos_phi
        dBY_p = dBt_p * dR_t * sin_phi + Bt * d2R_tp * sin_phi + Bt * dR_t * cos_phi + dBp_p * dR_p * sin_phi + Bp * d2R_pp * sin_phi + Bp * dR_p * cos_phi + dBp_p * R * cos_phi + Bp * dR_p * cos_phi - Bp * R * sin_phi
        dBZ_s = dBt_s * dZ_t + Bt * d2Z_st + dBp_s * dZ_p + Bp * d2Z_sp
        dBZ_t = dBt_t * dZ_t + Bt * d2Z_tt + dBp_t * dZ_p + Bp * d2Z_tp
        dBZ_p = dBt_p * dZ_t + Bt * d2Z_tp + dBp_p * dZ_p + Bp * d2Z_pp

        gB_XX = dBX_s * gs_X + dBX_t * gt_X + dBX_p * gp_X
        gB_XY = dBX_s * gs_Y + dBX_t * gt_Y + dBX_p * gp_Y
        gB_XZ = dBX_s * gs_Z + dBX_t * gt_Z
        gB_YX = dBY_s * gs_X + dBY_t * gt_X + dBY_p * gp_X
        gB_YY = dBY_s * gs_Y + dBY_t * gt_Y + dBY_p * gp_Y
        gB_YZ = dBY_s * gs_Z + dBY_t * gt_Z
        gB_ZX = dBZ_s * gs_X + dBZ_t * gt_X + dBZ_p * gp_X
        gB_ZY = dBZ_s * gs_Y + dBZ_t * gt_Y + dBZ_p * gp_Y
        gB_ZZ = dBZ_s * gs_Z + dBZ_t * gt_Z
        norm2 = (
            gB_XX ** 2 + gB_XY ** 2 + gB_XZ ** 2
            + gB_YX ** 2 + gB_YY ** 2 + gB_YZ ** 2
            + gB_ZX ** 2 + gB_ZY ** 2 + gB_ZZ ** 2
        )
        return (B * jnp.sqrt(2.0 / norm2) / am) * nfp

    return l_edge_at_idx, (nt, np_)


def make_qi_1surf_dynamic_fn(
    modes: dict[str, Any],
    nfp: int,
    ns: int,
    mpol: int,
    ntor: int,
    n_field_lines: int = 45,
    n_toroidal_points: int = 301,
    n_field_contours: int = 161,
    n_output_toroidal_points: int = 601,
    *,
    stk: dict[str, Any],
):
    """Bit-exact (`2.22e-16`) 1-surface dynamic-`plan` QI kernel (`-1.85 GiB` RSS vs closed-over 98-surf plan!).

    Returns `(qi_fn_dyn, plan)` where `qi_fn_dyn(wout, plan)` accepts `plan` as an explicit
    JAX pytree argument so XLA NEVER duplicates `booz_xform_jax` trig tables inside JIT constants.
    """
    jnp = stk["jnp"]
    np = stk["np"]
    from booz_xform_jax.jax_api import BoozerConfig, booz_xform_jax_impl, prepare_booz_xform_plan

    mboz = max(6 * mpol, 2)
    nboz = max(2 * ntor - 1, 0)
    plan = prepare_booz_xform_plan(
        nfp=nfp,
        asym=False,
        xm=modes["xm"].tolist(),
        xn=modes["xn"].tolist(),
        xm_nyq=modes["xm_nyq"].tolist(),
        xn_nyq=modes["xn_nyq"].tolist(),
        config=BoozerConfig(mboz=mboz, nboz=nboz, trig_f32=False),
    )
    mode_arrays = {k: jnp.asarray(v) for k, v in modes.items()}
    s_full = np.linspace(0.0, 1.0, ns)
    s_half = (s_full[1:] + s_full[:-1]) / 2.0
    rho_last2 = jnp.asarray(np.sqrt(s_full[-2:]))
    rh_last = jnp.asarray(np.sqrt(s_half[-1:]))
    odd = mode_arrays["xm"] % 2 != 0
    sel_zero = jnp.asarray([0], dtype=jnp.int32)

    x = jnp.linspace(0.0, 1.0, n_toroidal_points)
    levels = jnp.linspace(0.0, 1.0, n_field_contours)
    output_x = jnp.linspace(0.0, 1.0, n_output_toroidal_points)
    alpha = jnp.linspace(0.0, 2.0 * np.pi, n_field_lines)
    phi = x * (2.0 * np.pi / nfp)
    dx = x[1] - x[0]
    midpoints = (x[:-1] + x[1:]) / 2.0
    index = jnp.arange(n_toroidal_points)
    shuffled_field = jnp.concatenate((levels[::-1], levels[1:]))
    jax = stk["jax"]

    def _half_last(coeff):
        c2 = coeff[:, -2:].T
        reg = c2 / rho_last2[:, None]
        return jnp.where(odd, 0.5 * (reg[0] + reg[1]) * rh_last[0], 0.5 * (c2[0] + c2[1]))[None, :]

    def _well_residual(field):
        f_min = jnp.min(field)
        field = (field - f_min) / jnp.maximum(jnp.max(field) - f_min, 1e-12)
        bottom = jnp.min(field, axis=-1, keepdims=True)
        minimum_weights = jax.nn.softmax(-(field - bottom) / 0.001, axis=-1)
        centers = minimum_weights @ x

        def squash(line, low, center):
            left_side = x <= center
            absent = jnp.full_like(line, -jnp.inf)
            left_max = jnp.argmax(jax.lax.select(left_side, line, absent))
            right_max = jnp.argmax(jax.lax.select(left_side, absent, line))
            left_peak, right_peak = line[left_max], line[right_max]
            left = jax.lax.associative_scan(jnp.minimum, jnp.where(index < left_max, left_peak, line))
            right = jax.lax.associative_scan(jnp.minimum, jnp.where(index > right_max, right_peak, line), reverse=True)
            left = (left - low) / jnp.maximum(left_peak - low, 1e-6)
            right = (right - low) / jnp.maximum(right_peak - low, 1e-6)
            return jnp.where(left_side, left, right)

        stretched = jax.vmap(squash)(field, bottom[:, 0], centers)
        sq = (field - stretched) ** 2
        change = (sq[:, :-1] + sq[:, 1:]).mean(axis=-1) / 2.0
        weights = 1.0 / (change + 1e-6)
        weights = weights / jnp.sum(weights)

        split = jax.nn.sigmoid((centers[:, None] - midpoints) / (0.5 * dx))
        mid_field = (stretched[:, :-1] + stretched[:, 1:]) / 2.0

        def bounces(level):
            above = jax.nn.sigmoid((mid_field - level) / 0.002)
            left = dx * jnp.sum(above * split, axis=-1)
            right = 1.0 - dx * jnp.sum(above * (1.0 - split), axis=-1)
            return left, right

        left, right = jax.lax.map(bounces, levels, batch_size=16)
        left = left.at[0].set(centers).at[-1].set(0.0)
        right = right.at[0].set(centers).at[-1].set(1.0)
        half_width = ((right - left) @ weights) / 2.0
        half_width = (1.0 - 1e-6) * half_width + 0.5e-6 * levels
        midpoint = (right + left) / 2.0
        limits = (1.0 - 1e-6) * jnp.diff(half_width)[:, None]

        def keep_nested(outer, pair):
            center, limit = pair
            inner = jnp.clip(center, outer - limit, outer + limit)
            return inner, inner

        _, inner = jax.lax.scan(keep_nested, midpoint[-1], (midpoint[:-1], limits), reverse=True)
        midpoint = jnp.concatenate((inner, midpoint[-1:]))
        left = midpoint - half_width[:, None]
        right = midpoint + half_width[:, None]
        shuffled_x = jnp.concatenate((left[::-1], right[1:]), axis=0).T
        target = jax.vmap(lambda g: jnp.interp(output_x, g, shuffled_field))(shuffled_x)
        original = jax.vmap(lambda ln: jnp.interp(output_x, x, ln))(field)
        return jnp.mean((target - original) ** 2)

    def qi_fn_dyn(wout: dict[str, Any], dyn_plan: Any):
        out = booz_xform_jax_impl(
            rmnc=_half_last(wout["rmnc"]),
            zmns=_half_last(wout["zmns"]),
            lmns=wout["lmns"].T[-1:],
            bmnc=wout["bmnc"].T[-1:],
            bsubumnc=wout["bsubumnc"].T[-1:],
            bsubvmnc=wout["bsubvmnc"].T[-1:],
            iota=wout["iotas"][-1:],
            xm=mode_arrays["xm"],
            xn=mode_arrays["xn"],
            xm_nyq=mode_arrays["xm_nyq"],
            xn_nyq=mode_arrays["xn_nyq"],
            constants=dyn_plan.constants,
            grids=dyn_plan.grids,
            surface_indices=sel_zero,
            plan=dyn_plan,
            magnetic_only=True,
        )
        xm_b = out["ixm_b"]
        xn_b = out["ixn_b"]
        bmnc_b = out["bmnc_b"][0]
        iota_b = out["iota_b"][0]
        axis_harm = wout["bmnc"][1, 1] if ntor > 0 else 0.0
        start = jnp.where(axis_harm < 0.0, jnp.pi / nfp, 0.0)
        poloidal = alpha[:, None] * xm_b
        cos_p, sin_p = jnp.cos(poloidal), jnp.sin(poloidal)
        toroidal = phi[:, None] * (iota_b * xm_b - xn_b) - start * xn_b
        field = (cos_p * bmnc_b) @ jnp.cos(toroidal).T - (sin_p * bmnc_b) @ jnp.sin(toroidal).T
        return _well_residual(field)

    return qi_fn_dyn, plan


def make_flux_compression_chunked_fn(
    xm: Any,
    xn: Any,
    xm_nyq: Any,
    xn_nyq: Any,
    nfp: int,
    n_lines: int = 101,
    n_points: int = 64,
    s_val: float = 0.49,
    sigmoid_frac: float = 0.016,
    batch_size: int = 128,
    *,
    stk: dict[str, Any],
):
    """Bit-exact chunked `constellaration==0.2.6` `flux_compression` (cuts `jax.grad` peak RAM `~10-20x`)."""
    jax = stk["jax"]
    jnp = stk["jnp"]
    E = stk["E"]
    _interp = E._vmec_interp

    m = jnp.asarray(xm, dtype=jnp.float64)
    n = jnp.asarray(xn, dtype=jnp.float64)
    mn = jnp.asarray(xm_nyq, dtype=jnp.float64)
    nn = jnp.asarray(xn_nyq, dtype=jnp.float64)
    alpha = jnp.linspace(-jnp.pi / nfp, jnp.pi / nfp, n_lines, endpoint=False)
    pest = jnp.linspace(-jnp.pi, jnp.pi, n_points, endpoint=False)
    s = jnp.asarray(s_val, dtype=jnp.float64)

    def flux_compression(wout: dict[str, Any]):
        iota_s = _interp(wout["iotas"], s, half=True)
        lm_s = _interp(wout["lmns"], s, half=True)
        gm_s = _interp(wout["gmnc"], s, half=True)
        bm_s = _interp(wout["bmnc"], s, half=True)
        bs_s = _interp(wout["bsubsmns"], s, half=False)
        bu_s = _interp(wout["bsubumnc"], s, half=True)
        bv_s = _interp(wout["bsubvmnc"], s, half=True)
        dp_ds = jax.grad(lambda x: _interp(wout["pres"], x, half=True))(s)
        phi_edge = wout["phi"][-1]
        flux_sign = jnp.sign(wout["phipf"][-1])

        def iota(x):
            return _interp(wout["iotas"], x, half=True)

        def position(q):
            sq, th, ph = q
            phase = m * th - n * ph
            r = _interp(wout["rmnc"], sq, half=False) @ jnp.cos(phase)
            z = _interp(wout["zmns"], sq, half=False) @ jnp.sin(phase)
            return jnp.array([r * jnp.cos(ph), r * jnp.sin(ph), z])

        def straight_theta(q):
            sq, th, ph = q
            return th + _interp(wout["lmns"], sq, half=True) @ jnp.sin(m * th - n * ph)

        def strength(q):
            sq, th, ph = q
            return _interp(wout["bmnc"], sq, half=True) @ jnp.cos(mn * th - nn * ph)

        def fieldline_label(q):
            return straight_theta(q) - q[2] * iota(q[0])

        @jax.checkpoint
        def point(pair):
            target_pt, phi_pt = pair

            def lm_th(th):
                return th + lm_s @ jnp.sin(m * th - n * phi_pt)

            def dlm_th(th):
                return 1.0 + (lm_s * m) @ jnp.cos(m * th - n * phi_pt)

            def step(_, th):
                return th - (lm_th(th) - target_pt) / dlm_th(th)

            theta_v = jax.lax.fori_loop(0, 10, step, target_pt)
            q = jnp.array([s, theta_v, phi_pt])
            e_theta, e_phi = jax.jacfwd(position)(q).T[1:]
            phase_n = mn * theta_v - nn * phi_pt
            cs, sn = jnp.cos(phase_n), jnp.sin(phase_n)
            jac = gm_s @ cs
            grad_s = jnp.cross(e_theta, e_phi) / jac
            b_cov = jnp.array([bs_s @ sn, bu_s @ cs, bv_s @ cs])
            triple = jnp.cross(b_cov, jax.grad(strength)(q)) @ jax.grad(fieldline_label)(q)
            B = bm_s @ cs
            curvature = (triple / (jac * B) - 8e-7 * jnp.pi ** 2 * dp_ds / phi_edge) * flux_sign
            compression = (wout["Aminor_p"] ** 2 / (4.0 * s)) * (grad_s @ grad_s)
            weight = jnp.abs(jac)
            return compression, curvature, weight

        phi = (pest[None, :] - alpha[:, None]) / iota_s
        target = jnp.broadcast_to(pest, phi.shape)
        compression, curvature, weight = jax.lax.map(point, (target.reshape(-1), phi.reshape(-1)), batch_size=batch_size)
        if sigmoid_frac <= 0.0:
            bad = jnp.heaviside(curvature, 0.0)
        else:
            width = sigmoid_frac * jnp.sqrt(jnp.mean(curvature ** 2) + 1e-30)
            bad = jax.nn.sigmoid(curvature / width)
        return jnp.sum(weight * compression * bad) / jnp.sum(weight)

    return flux_compression


def make_decomposed_post_vjp(
    *,
    problem: str,
    template: Any,
    modes: dict[str, Any],
    nfp: int,
    mp_v: int,
    nt_v: int,
    ns_orig: int,
    qi_fn: Any,
    mirror_fn: Any,
    fc_fn: Any | None = None,
    el_fn: Any | None = None,
    mirror_temp: float = 0.0,
    elong_smooth_temp: float = 0.010,
    grid_mult: int = 1,
    chunk_size: int = 1,
    include_bulk_row: bool = True,
    qi_takes_plan: bool = False,
    stk: dict[str, Any],
):
    """Unified zero-NaN decomposed `post_vjp` for `mhd_stable` and `simple_to_build`.

    Row layout:
      - `mhd_stable`:
          rows 0..5: `[aspect, iota_nfp, log10_qi, mirror, flux_comp, vacuum_well]`
          optional row 6 (if `include_bulk_row`): `L_bulk = mean(L[bulk_idx])`
          last `K` rows: `L[sel_idx]`
      - `simple_to_build`:
          rows 0..4: `[aspect, iota_nfp, log10_qi, mirror, max_elongation]`
          optional row 5 (if `include_bulk_row`): `L_bulk = mean(L[bulk_idx])`
          last `K` rows: `L[sel_idx]`
    """
    jax = stk["jax"]
    jnp = stk["jnp"]
    autodiff_wout = stk["autodiff_wout"]
    E = stk["E"]

    assert problem in ("mhd_stable", "simple_to_build"), f"Unknown problem={problem}"
    l_edge_fn, _ = make_l_grad_b_edge_at_idx_fn(
        modes["xm"], modes["xn"], modes["xm_nyq"], modes["xn_nyq"],
        nfp, mp_v, nt_v, ns_orig, grid_mult=grid_mult, stk=stk,
    )

    if problem == "mhd_stable":
        assert fc_fn is not None, "mhd_stable requires fc_fn"

        def _extract_used_mhd(gg: Any):
            w = autodiff_wout.wout_quantities(gg, template)
            return (
                w["aspect"],             # 0
                w["iotaf"][-1],          # 1
                w["bmnc"],               # 2
                w["bsubumnc"],           # 3
                w["bsubvmnc"],           # 4
                w["iotas"],              # 5
                w["lmns"],               # 6
                w["rmnc"],               # 7
                w["zmns"],               # 8
                w["gmnc"],               # 9
                w["bsubsmns"],           # 10
                w["pres"],               # 11
                w["phi"][-1],            # 12
                w["phipf"][-1],          # 13
                w["Aminor_p"],           # 14
                w["bsupumnc"][:, -4:],   # 15
                w["bsupvmnc"][:, -4:],   # 16
            )

        def _pack_l_bar_mhd(zero_u, rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b):
            return (
                zero_u[0],
                zero_u[1],
                zero_u[2].at[:, -4:].set(bm_b),
                zero_u[3],
                zero_u[4],
                zero_u[5],
                zero_u[6],
                zero_u[7].at[:, -4:].set(rm_b),
                zero_u[8].at[:, -4:].set(zm_b),
                zero_u[9].at[:, -4:].set(gm_b),
                zero_u[10],
                zero_u[11],
                zero_u[12],
                zero_u[13],
                am_b,
                bu_b,
                bv_b,
            )

        @jax.jit
        def _decomp_mhd(geom: Any, sel_idx: Any, targets: Any, bulk_idx: Any, dyn_plan: Any = None):
            u, u_vjp = jax.vjp(_extract_used_mhd, geom)
            (
                _asp, iota_end, bmnc, bsubu, bsubv, iotas, lmns, rmnc, zmns,
                gmnc, bsubs, pres, phi_end, phipf_end, amin, bu_4, bv_4,
            ) = u
            zero_u = jax.tree.map(jnp.zeros_like, u)

            g0 = (jnp.asarray(1.0 / 10.0, dtype=jnp.float64),) + zero_u[1:]
            d_iota = jax.grad(lambda ie: (targets[1] - jnp.abs(ie / nfp)) / 0.25)(iota_end)
            g1 = zero_u[:1] + (d_iota,) + zero_u[2:]

            @jax.checkpoint
            def _qi_used(bm, bsu, bsv, iot, lmn, rm, zm):
                wd = {
                    "bmnc": bm, "bsubumnc": bsu, "bsubvmnc": bsv,
                    "iotas": iot, "lmns": lmn, "rmnc": rm, "zmns": zm,
                }
                q = qi_fn(wd, dyn_plan) if qi_takes_plan else qi_fn(wd)
                return (jnp.log10(jnp.maximum(q, 1e-18)) - targets[2]) / 3.5

            dq = jax.grad(_qi_used, argnums=(0, 1, 2, 3, 4, 5, 6))(bmnc, bsubu, bsubv, iotas, lmns, rmnc, zmns)
            g2 = (zero_u[0], zero_u[1]) + dq + zero_u[9:]

            d_mir = jax.grad(lambda bm: (mirror_fn(bm, temperature=mirror_temp) - targets[3]) / 0.25)(bmnc)
            g3 = zero_u[:2] + (d_mir,) + zero_u[3:]

            @jax.checkpoint
            def _fc_used(bm, bsu, bsv, iot, lmn, rm, zm, gm, bss, pr, phi_e, phipf_e, am):
                f = fc_fn({
                    "bmnc": bm, "bsubumnc": bsu, "bsubvmnc": bsv,
                    "iotas": iot, "lmns": lmn, "rmnc": rm, "zmns": zm,
                    "gmnc": gm, "bsubsmns": bss, "pres": pr,
                    "phi": jnp.atleast_1d(phi_e),
                    "phipf": jnp.atleast_1d(phipf_e),
                    "Aminor_p": am,
                })
                return (f - targets[4]) / 0.9

            df = jax.grad(_fc_used, argnums=tuple(range(13)))(
                bmnc, bsubu, bsubv, iotas, lmns, rmnc, zmns,
                gmnc, bsubs, pres, phi_end, phipf_end, amin,
            )
            g4 = (zero_u[0], zero_u[1]) + df + (zero_u[15], zero_u[16])

            d_well = jax.grad(lambda gm: (targets[5] - E.vacuum_well_jax(gm)) / 0.1)(gmnc)
            g5 = zero_u[:9] + (d_well,) + zero_u[10:]

            scalar_gs = [g0, g1, g2, g3, g4, g5]
            w_sub = (rmnc[:, -4:], zmns[:, -4:], gmnc[:, -4:], bmnc[:, -4:], bu_4, bv_4, amin)

            if include_bulk_row:
                rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b = jax.grad(
                    lambda sub: jnp.mean(l_edge_fn(sub, bulk_idx))
                )(w_sub)
                scalar_gs.append(_pack_l_bar_mhd(zero_u, rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b))

            cons_bars = [u_vjp(g)[0] for g in scalar_gs]
            cons_geom = jax.tree.map(lambda *xs: jnp.stack(xs, axis=0), *cons_bars)

            _, l_vjp = jax.vjp(lambda sub: l_edge_fn(sub, sel_idx), w_sub)
            eye_K = jnp.eye(sel_idx.shape[0], dtype=jnp.float64)

            def _one_l(e_row):
                (rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b), = l_vjp(e_row)
                return u_vjp(_pack_l_bar_mhd(zero_u, rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b))[0]

            l_geom = jax.lax.map(_one_l, eye_K, batch_size=chunk_size)
            return jax.tree.map(lambda a, b: jnp.concatenate([a, b], axis=0), cons_geom, l_geom)

        return _decomp_mhd

    # simple_to_build
    assert el_fn is not None, "simple_to_build requires el_fn"

    def _extract_used_s2b(gg: Any):
        w = autodiff_wout.wout_quantities(gg, template)
        return (
            w["aspect"],             # 0
            w["iotaf"][-1],          # 1
            w["bmnc"],               # 2
            w["bsubumnc"],           # 3
            w["bsubvmnc"],           # 4
            w["iotas"],              # 5
            w["lmns"],               # 6
            w["rmnc"],               # 7
            w["zmns"],               # 8
            w["raxis_cc"],           # 9
            w["zaxis_cs"],           # 10
            w["gmnc"][:, -4:],       # 11
            w["bsupumnc"][:, -4:],   # 12
            w["bsupvmnc"][:, -4:],   # 13
            w["Aminor_p"],           # 14
        )

    def _pack_l_bar_s2b(zero_u, rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b):
        return (
            zero_u[0],
            zero_u[1],
            zero_u[2].at[:, -4:].set(bm_b),
            zero_u[3],
            zero_u[4],
            zero_u[5],
            zero_u[6],
            zero_u[7].at[:, -4:].set(rm_b),
            zero_u[8].at[:, -4:].set(zm_b),
            zero_u[9],
            zero_u[10],
            gm_b,
            bu_b,
            bv_b,
            am_b,
        )

    @jax.jit
    def _decomp_s2b(geom: Any, sel_idx: Any, targets: Any, bulk_idx: Any, dyn_plan: Any = None):
        u, u_vjp = jax.vjp(_extract_used_s2b, geom)
        (
            _asp, iota_end, bmnc, bsubu, bsubv, iotas, lmns,
            rmnc, zmns, rax_cc, zax_cs, gm_4, bu_4, bv_4, amin,
        ) = u
        zero_u = jax.tree.map(jnp.zeros_like, u)

        g0 = (jnp.asarray(1.0 / 10.0, dtype=jnp.float64),) + zero_u[1:]
        d_iota = jax.grad(lambda ie: (targets[1] - jnp.abs(ie / nfp)) / 0.25)(iota_end)
        g1 = zero_u[:1] + (d_iota,) + zero_u[2:]

        def _qi_used(bm, bsu, bsv, iot, lmn, rm, zm):
            wd = {
                "bmnc": bm, "bsubumnc": bsu, "bsubvmnc": bsv,
                "iotas": iot, "lmns": lmn, "rmnc": rm, "zmns": zm,
            }
            q = qi_fn(wd, dyn_plan) if qi_takes_plan else qi_fn(wd)
            return (jnp.log10(jnp.maximum(q, 1e-18)) - targets[2]) / 4.0

        dq = jax.grad(_qi_used, argnums=(0, 1, 2, 3, 4, 5, 6))(bmnc, bsubu, bsubv, iotas, lmns, rmnc, zmns)
        g2 = (zero_u[0], zero_u[1]) + dq + zero_u[9:]

        d_mir = jax.grad(lambda bm: (mirror_fn(bm, temperature=mirror_temp) - targets[3]) / 0.2)(bmnc)
        g3 = zero_u[:2] + (d_mir,) + zero_u[3:]

        def _el_used(rm, zm, rx, zx):
            return (el_fn({"rmnc": rm, "zmns": zm, "raxis_cc": rx, "zaxis_cs": zx}, smooth_temp=elong_smooth_temp) - targets[4]) / 5.0

        del_r = jax.grad(_el_used, argnums=(0, 1, 2, 3))(rmnc, zmns, rax_cc, zax_cs)
        g4 = zero_u[:7] + del_r + zero_u[11:]

        scalar_gs = [g0, g1, g2, g3, g4]
        w_sub = (rmnc[:, -4:], zmns[:, -4:], gm_4, bmnc[:, -4:], bu_4, bv_4, amin)

        if include_bulk_row:
            rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b = jax.grad(
                lambda sub: jnp.mean(l_edge_fn(sub, bulk_idx))
            )(w_sub)
            scalar_gs.append(_pack_l_bar_s2b(zero_u, rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b))

        cons_bars = [u_vjp(g)[0] for g in scalar_gs]
        cons_geom = jax.tree.map(lambda *xs: jnp.stack(xs, axis=0), *cons_bars)

        _, l_vjp = jax.vjp(lambda sub: l_edge_fn(sub, sel_idx), w_sub)
        eye_K = jnp.eye(sel_idx.shape[0], dtype=jnp.float64)

        def _one_l(e_row):
            (rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b), = l_vjp(e_row)
            return u_vjp(_pack_l_bar_s2b(zero_u, rm_b, zm_b, gm_b, bm_b, bu_b, bv_b, am_b))[0]

        l_geom = jax.lax.map(_one_l, eye_K, batch_size=chunk_size)
        return jax.tree.map(lambda a, b: jnp.concatenate([a, b], axis=0), cons_geom, l_geom)

    return _decomp_s2b


def raw_cons(problem: str, sc: dict[str, float], tgt: Any) -> Any:
    import numpy as np

    if problem == "mhd_stable":
        return np.array([
            (sc["aspect"] - tgt[0]) / 10.0,
            (tgt[1] - sc["iota_nfp"]) / 0.25,
            (sc["log10_qi"] - tgt[2]) / 3.5,
            (sc["mirror_exact"] - tgt[3]) / 0.25,
            (sc["flux_comp_exact"] - tgt[4]) / 0.9,
            (tgt[5] - sc["well"]) / 0.1,
        ], dtype=np.float64)
    return np.array([
        (sc["aspect"] - tgt[0]) / 10.0,
        (tgt[1] - sc["iota_nfp"]) / 0.25,
        (sc["log10_qi"] - tgt[2]) / 4.0,
        (sc["mirror_exact"] - tgt[3]) / 0.2,
        (sc["elong_exact"] - tgt[4]) / 5.0,
    ], dtype=np.float64)


def extract_metrics_from_wout(
    problem: str,
    wout: Any,
    nfp: int,
    evals: dict[str, Any],
    stk: dict[str, Any],
    *,
    qi_bias_dex: float = 0.0,
) -> tuple[dict[str, float], Any]:
    jnp = stk["jnp"]
    np = stk["np"]
    E = stk["E"]
    wq = {k: jnp.asarray(getattr(wout, k), dtype=jnp.float64) for k in E._WOUT_FIELDS}
    lg = np.asarray(evals["l_grid"](wq), dtype=np.float64)
    mir = float(evals["mir"](wq["bmnc"]))
    qi_v = float(evals["qi"](wq, evals["qi_plan"])) if "qi_plan" in evals else float(evals["qi"](wq))
    raw_lqi = float(np.log10(max(qi_v, 1e-18)))
    sc: dict[str, float] = {
        "aspect": float(wout.aspect),
        "iota_nfp": float(abs(wout.iotaf[-1]) / nfp),
        "mirror_exact": mir,
        "mirror": mir,
        "qi": qi_v,
        "log10_qi_raw": raw_lqi,
        "log10_qi": raw_lqi + float(qi_bias_dex),
        "l_grad_b_hard": float(np.min(lg)),
    }
    if problem == "mhd_stable":
        fc_v = float(evals["fc_exact"](wq))
        sc["flux_comp_exact"] = fc_v
        sc["flux_comp"] = fc_v
        sc["well"] = float(evals["well"](wq["gmnc"]))
    else:
        el_v = float(evals["el_exact"](wq))
        sc["elong_exact"] = el_v
        sc["elong"] = el_v
    return sc, lg
