#!/usr/bin/env python3
"""
Parallel Stage-0 Same-Harness Baselines & Tesseract Runtime Profiler:
  1. Runs PyMatching (MWPM & 2-pass Correlated MWPM) across all 26 (basis, duration) configs
     in parallel across 12 M1 cores (~20s per 1.3M-shot full benchmark).
  2. Profiles official unmodified Tesseract presets across all 13 scored durations (r10..r250)
     to measure exact total core-minutes required for the 1,300,000-shot Tesseract control.
"""
from concurrent.futures import ProcessPoolExecutor
import json
import os
import pathlib
import time
import numpy as np
import stim
import pymatching
import tesseract_decoder
from tesseract_decoder import tesseract, common, utils

D7_ROOT = pathlib.Path(os.environ.get("WILLOW_D7_ROOT", str(pathlib.Path(__file__).resolve().parent / "data" / "d7_at_q6_7")))
OUT_DIR = pathlib.Path(__file__).resolve().parent / "predictions"
OUT_DIR.mkdir(parents=True, exist_ok=True)
SCORED_ROUNDS = (10, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)


def rdir(r: int) -> str:
    return f"r{r:02d}" if r < 100 else f"r{r}"


def _run_one_pm(args):
    b, r, dem_sub, corr_flag = args
    run_path = D7_ROOT / b / rdir(r)
    dem = stim.DetectorErrorModel.from_file(run_path / "decoding_results" / dem_sub)
    pm = pymatching.Matching.from_detector_error_model(dem, enable_correlations=corr_flag)
    num_dets = r * 48
    dets_b8 = np.fromfile(run_path / "detection_events.b8", dtype=np.uint8).reshape(50000, num_dets // 8)
    preds = pm.decode_batch(dets_b8, bit_packed_shots=True, enable_correlations=corr_flag)[:, 0].astype(np.uint8)
    return f"{b}_r{r}", preds


def _profile_one_tesseract(args):
    r, preset_name, n_shots = args
    run_path = D7_ROOT / "X" / rdir(r)
    dem = stim.DetectorErrorModel.from_file(
        run_path / "decoding_results/libra_decoder_with_rl_optimized_prior/error_model.dem"
    )
    num_dets = r * 48
    dets_b8 = np.fromfile(run_path / "detection_events.b8", dtype=np.uint8).reshape(50000, num_dets // 8)[:n_shots]
    obs_act = (np.fromfile(run_path / "obs_flips_actual.b8", dtype=np.uint8) & 1)[:n_shots]
    obs_lib = (
        np.fromfile(
            run_path / "decoding_results/libra_decoder_with_rl_optimized_prior/obs_flips_predicted.b8", dtype=np.uint8
        )
        & 1
    )[:n_shots]

    presets = tesseract_decoder.make_tesseract_sinter_decoders_dict()
    t_c0 = time.perf_counter()
    cdec = presets[preset_name].compile_decoder_for_dem(dem=dem)
    t_c = time.perf_counter() - t_c0

    t_d0 = time.perf_counter()
    preds = (cdec.decode_shots_bit_packed(bit_packed_detection_event_data=dets_b8)[:, 0] & 1).astype(np.uint8)
    t_d = time.perf_counter() - t_d0
    return r, t_c, t_d / n_shots, float(np.mean(preds != obs_act)), float(np.mean(obs_lib != obs_act))


def main():
    for prior_tag, dem_sub in [
        ("rl_prior", "libra_decoder_with_rl_optimized_prior/error_model.dem"),
        ("si1000_prior", "harmony_decoder_with_si1000_prior/error_model.dem"),
    ]:
        for corr_flag, mode_tag in [(False, "mwpm"), (True, "corrmwpm")]:
            out_path = OUT_DIR / f"baseline_pymatching_{mode_tag}_{prior_tag}.npz"
            if out_path.exists():
                print(f"[SKIP] {out_path.name} already exists", flush=True)
                continue
            t0 = time.perf_counter()
            tasks = [(b, r, dem_sub, corr_flag) for b in ("X", "Z") for r in SCORED_ROUNDS]
            npz_dict = {}
            with ProcessPoolExecutor(max_workers=12) as ex:
                for key, preds in ex.map(_run_one_pm, tasks):
                    npz_dict[key] = preds
            manifest = {
                "protocol": "p1_prior_only",
                "decoder": f"pymatching_{mode_tag}_{prior_tag}",
                "scored_rounds": list(SCORED_ROUNDS),
                "uses_scored_shots_for_fitting": False,
                "prior_sources": ["released_dem"],
            }
            npz_dict["manifest_json"] = np.array(json.dumps(manifest))
            np.savez_compressed(out_path, **npz_dict)
            print(f"[DONE] Saved {out_path.name} (1,300,000 shots, 12 workers) in {time.perf_counter()-t0:.2f}s", flush=True)

    preset = "tesseract-short-beam-sparsify-surface-code-like"
    print(f"\n=== Parallel Profile of Official {preset} across all 13 durations (10 shots/r) ===", flush=True)
    tasks = [(r, preset, 10) for r in SCORED_ROUNDS]
    total_core_sec_for_100k = 0.0
    with ProcessPoolExecutor(max_workers=13) as ex:
        for r, tc, sec_per_shot, err_t, err_l in ex.map(_profile_one_tesseract, tasks):
            # 2 bases * 50,000 shots = 100,000 shots at this duration r
            core_hr_r = (100000.0 * sec_per_shot) / 3600.0
            total_core_sec_for_100k += 100000.0 * sec_per_shot
            print(
                f"  r={r:3d}: compile={tc:5.2f}s | {sec_per_shot*1000:7.1f} ms/shot | "
                f"est_100k={core_hr_r:5.2f} core-hr | Tess_err={err_t:.2f} vs Libra_err={err_l:.2f}",
                flush=True,
            )
    print(
        f"Total estimated compute for 1.3M shots ({preset}): {total_core_sec_for_100k/3600.0:.2f} core-hours "
        f"({total_core_sec_for_100k/(3600.0*14):.2f} wall-hours on 14 M1 cores)",
        flush=True,
    )


if __name__ == "__main__":
    main()
