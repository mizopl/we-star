"""PROXIMA ENGINE v2 (`STACK-TURBO v2`) - Unified Differentiable Stellarator Engine.

Cross-platform (`macOS` arm64 + `Linux` x86_64 Colab) 4-module package consolidating
the verified numerical kernels from `r8..r14`, `s2b_turbo`, and `cdg6/cdg7` with:
  - Zero-copy Fortran-order persistent Block-Thomas LU (`lapack.dgetrf`/`dgetrs` + `blas.dgemm`)
  - Unified zero-NaN decomposed `post_vjp` for `mhd_stable` & `simple_to_build` (+1 `L_bulk` row)
  - Adaptive active-set `noNMS` valley selector + HiGHS Epigraph LP & Minimax-Feasibility LP
  - Single-process multi-phase optimizer with fixed trust calibration, full-box `f13` screen,
    drift-adaptive cold re-anchor, and auto Mirror-Guard
  - Unified Stage-2 SHA-256 dedup packer & parallel `s2b + mhd` Linux `0.4.11` gate

Zero hardcoded home-dir paths; zero edits to frozen `proxima_stack_turbo/` or `r8..r14/`.
"""
from __future__ import annotations

__version__ = "2.0.0"

__all__ = [
    "__version__",
    "vmec_adjoint",
    "step_solvers",
    "optimizer",
    "cert_and_cli",
]
