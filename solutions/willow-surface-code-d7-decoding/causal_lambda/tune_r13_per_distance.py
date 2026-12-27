#!/usr/bin/env python3
"""
Willow v2.2 Unscored `r=13` Per-Distance `(beta_d, damp_d)` Calibration Reproducer.

Reproduces the strictly unscored `r=13` calibration (`harmony_decoder_with_rl_optimized_prior/error_model.dem`,
`20,000` shots/patch/basis = `360,000` unscored `d=3` shots + `160,000` unscored `d=5` shots; zero scored-round
access `r10..r250`, zero `measurements.b8`/`sweep_bits.b8`):
  - `--mode full`      : runs the high-statistics `d=3, 5` ridge sweep + `d=3` `beta <= 3.00` U-curve extension,
                         resolving `d=3: (1.15, 0.75)` (`29,226` errors vs. `29,741` at `0.75/0.65`) and
                         `d=5: (0.85, 0.85)` (`6,291` errors vs. `6,374` at `0.75/0.65`, inside flat `0.85-0.90` valley),
                         keeping `d=7` frozen unchanged at `(0.75, 0.65)` from `v2.1`.
  - `--mode extension` : runs ONLY the `16`-point `d=3` `beta <= 3.00` U-curve extension.
  - `--mode coarse`    : runs the initial coarse `4k/5k`-shot `r=13` grid (`beta <= 1.10, damp <= 0.75`).
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import sys
import time
from concurrent.futures import ProcessPoolExecutor

for _k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_k] = "1"

import numpy as np
import stim

PKG_DIR = pathlib.Path(__file__).resolve().parents[1]
if str(PKG_DIR) not in sys.path:
    sys.path.insert(0, str(PKG_DIR))

from eval_willow_d7 import BASES, load_obs_b8
from causal_lambda.fast_m1_engine import create_fast_ebp_runner

D3_BETA_EXTENSION_POINTS = (
    (1.10, 0.75), (1.15, 0.75), (1.20, 0.75), (1.30, 0.75),
    (1.40, 0.75), (1.50, 0.75), (1.65, 0.75), (1.80, 0.75),
    (2.00, 0.75), (2.50, 0.75), (3.00, 0.75),
    (1.20, 0.50), (1.20, 0.65), (1.30, 0.65), (1.40, 0.65), (1.50, 0.65),
)


def _load_r13_items(data_root: pathlib.Path, d: int, n_sh: int, backend: str):
    pnames = sorted(p.name for p in data_root.iterdir() if p.is_dir() and p.name.startswith(f"d{d}_"))
    n_st = d * d - 1
    V = n_st * 13
    rb = (V + 7) // 8
    items = []
    for pn in pnames:
        for b in BASES:
            rp = data_root / pn / b / "r13"
            det_p = rp / "detection_events.b8"
            n_tot_sh = det_p.stat().st_size // rb
            assert n_tot_sh * rb == det_p.stat().st_size and n_sh <= n_tot_sh
            dets = np.unpackbits(
                np.memmap(det_p, dtype=np.uint8, mode="r", shape=(n_tot_sh, rb))[:n_sh].copy(),
                axis=1, bitorder="little",
            )[:, :V]
            y = load_obs_b8(rp / "obs_flips_actual.b8")[:n_sh]
            dem = stim.DetectorErrorModel.from_file(
                rp / "decoding_results/harmony_decoder_with_rl_optimized_prior/error_model.dem"
            )
            items.append((pn, b, dets, y, create_fast_ebp_runner(dem, backend=backend, n_iters=60, eval_every=6)))
    return pnames, items


def _eval_grid(ex: ProcessPoolExecutor, workers: int, items: list, pts: list[tuple[float, float]], vram_gb: float = 3.0) -> dict[str, int]:
    grid: dict[str, int] = {}
    for bt, dm in pts:
        key = f"b{bt:.2f}_d{dm:.2f}"
        if key in grid:
            continue
        t1 = time.perf_counter()
        tot_e = 0
        for _, _, dets, y, runner in items:
            W = runner.run_ebp(dets, runner.ebp_llr(None), damp=dm, prior_scale=bt, vram_gb=vram_gb)
            pr = runner.decode_mwpm_pool(ex, workers, dets[:, runner.obs_dets], W)
            tot_e += int((pr != y).sum())
        grid[key] = tot_e
        print(f"  {key}: {tot_e} ({time.perf_counter()-t1:.1f}s)", flush=True)
        if items:
            items[0][4].clear_cache()
    return grid


def main() -> int:
    ap = argparse.ArgumentParser(description="Reproduce Willow v2.2 unscored r=13 per-distance (beta_d, damp_d) calibration.")
    ap.add_argument("--data-root", type=pathlib.Path, default=pathlib.Path(os.environ.get("WILLOW_DATA_ROOT", str(PKG_DIR / "data"))))
    ap.add_argument("--out-dir", type=pathlib.Path, default=PKG_DIR / "causal_v22_out")
    ap.add_argument("--mode", choices=("full", "extension", "coarse"), default="full")
    ap.add_argument("--backend", choices=("auto", "mlx", "cuda"), default="auto")
    ap.add_argument("--workers", type=int, default=8)
    args = ap.parse_args()

    t0 = time.perf_counter()
    args.out_dir.mkdir(parents=True, exist_ok=True)

    with ProcessPoolExecutor(max_workers=args.workers) as ex:
        if args.mode == "extension":
            _, items = _load_r13_items(args.data_root, d=3, n_sh=20000, backend=args.backend)
            grid = _eval_grid(ex, args.workers, items, list(D3_BETA_EXTENSION_POINTS))
            best = min(grid.items(), key=lambda kv: kv[1])
            out_p = args.out_dir / "r13_d3_beta_extension.json"
            out_p.write_text(json.dumps({"n_sh": 20000, "total_shots": len(items) * 20000, "grid": grid, "best": list(best)}, indent=2) + "\n")
            print(f"[SAVED] {out_p} | best={best}", flush=True)
            return 0

        if args.mode == "coarse":
            specs = {
                3: {"n_sh": 4000, "pts": [(bt, dm) for bt in (0.65, 0.75, 0.85, 0.90, 0.95, 1.00, 1.05, 1.10) for dm in (0.35, 0.50, 0.65, 0.75)]},
                5: {"n_sh": 5000, "pts": [(bt, dm) for bt in (0.65, 0.75, 0.85, 0.90, 0.95, 1.00, 1.05, 1.10) for dm in (0.35, 0.50, 0.65, 0.75)]},
            }
            out_name = "r13_coarse_4k5k.json"
        else:
            d3_pts = [(0.75, 0.65)] + [(bt, dm) for bt in (0.90, 0.95, 1.00, 1.05, 1.10) for dm in (0.50, 0.65, 0.75, 0.85)] + list(D3_BETA_EXTENSION_POINTS)
            d5_pts = [(0.75, 0.65)] + [(bt, dm) for bt in (0.85, 0.90, 0.95, 1.00, 1.05, 1.10) for dm in (0.50, 0.65, 0.75, 0.85)]
            specs = {3: {"n_sh": 20000, "pts": d3_pts}, 5: {"n_sh": 20000, "pts": d5_pts}}
            out_name = "r13_per_distance_frozen.json"

        doc = {
            "schema": "willow.v2.2.r13_per_distance_calibration.1",
            "mode": args.mode,
            "d7_frozen_unchanged": {"beta": 0.75, "damp": 0.65},
            "distances": {},
        }
        for d in (3, 5):
            sp = specs[d]
            pnames, items = _load_r13_items(args.data_root, d=d, n_sh=sp["n_sh"], backend=args.backend)
            print(f"\n=== UNSCORED r=13 CALIBRATION d={d} ({len(items)} runs x {sp['n_sh']} = {len(items)*sp['n_sh']} shots) ===", flush=True)
            grid = _eval_grid(ex, args.workers, items, sp["pts"])
            best_k, best_e = min(grid.items(), key=lambda kv: kv[1])
            best_b = float(best_k.split("_")[0][1:])
            best_d = float(best_k.split("_")[1][1:])
            base_e = grid["b0.75_d0.65"]
            doc["distances"][str(d)] = {
                "n_patches": len(pnames),
                "shots_per_patch_basis": sp["n_sh"],
                "total_r13_shots": len(items) * sp["n_sh"],
                "beta": best_b,
                "damp": best_d,
                "r13_base_075_065_errs": base_e,
                "r13_best_errs": best_e,
                "r13_delta_errs": best_e - base_e,
                "grid": grid,
            }
            del items

        doc["wall_s"] = round(time.perf_counter() - t0, 1)
        out_p = args.out_dir / out_name
        out_p.write_text(json.dumps(doc, indent=2) + "\n")
        print(f"\n[SAVED] {out_p} (wall={doc['wall_s']}s)", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
