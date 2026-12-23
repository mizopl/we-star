"""cert_and_cli.py - Unified Engine v2 CLI, `--self-test`, `--parity-test`,
Stage-2 SHA-256 Deduplicating Packer, and Parallel `s2b + mhd` Linux `0.4.11` Gate.

Cross-platform (`macOS` + `Linux` Colab), zero hardcoded home-dir paths.
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

# Allow running both as `python -m engine_v2.cert_and_cli` and directly as a script
if __package__ is None or __package__ == "":
    _THIS_DIR = Path(__file__).resolve().parent
    if str(_THIS_DIR.parent) not in sys.path:
        sys.path.insert(0, str(_THIS_DIR.parent))
    from engine_v2 import optimizer as OPT  # type: ignore[no-redef]
    from engine_v2 import step_solvers as SS  # type: ignore[no-redef]
    from engine_v2 import vmec_adjoint as VA  # type: ignore[no-redef]
else:
    from . import optimizer as OPT
    from . import step_solvers as SS
    from . import vmec_adjoint as VA


# ---------------------------------------------------------------------------
# Stage-2 Unified Packer (SHA-256 dedup + clause anchors + greedy HV)
# ---------------------------------------------------------------------------
def canonical_boundary_sha256(boundary_json: str, ndigits: int = 12) -> str:
    """Canonical rounded SHA-256 hash of a `SurfaceRZFourier` JSON boundary."""
    d = json.loads(boundary_json) if isinstance(boundary_json, str) else boundary_json

    def _round_obj(obj: Any) -> Any:
        if isinstance(obj, float):
            return round(obj, ndigits)
        if isinstance(obj, list):
            return [_round_obj(x) for x in obj]
        if isinstance(obj, dict):
            return {k: _round_obj(v) for k, v in sorted(obj.items())}
        return obj

    canon = json.dumps(_round_obj(d), sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canon.encode("utf-8")).hexdigest()


def dedup_candidates_by_sha256(candidates: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Deduplicate candidate dicts by canonical boundary SHA-256, keeping `cold_reanchored` / lower `feas`."""
    best: dict[str, dict[str, Any]] = {}
    for c in candidates:
        h = c.get("sha256") or canonical_boundary_sha256(c["boundary_json"])
        row = {**c, "sha256": h}
        prev = best.get(h)
        if prev is None:
            best[h] = row
        else:
            rank_new = (bool(row.get("cold_reanchored")), -float(row.get("mac_feas", row.get("warm_rf", 1.0))))
            rank_old = (bool(prev.get("cold_reanchored")), -float(prev.get("mac_feas", prev.get("warm_rf", 1.0))))
            if rank_new > rank_old:
                best[h] = row
    return list(best.values())


def hv_2d(pts: list[tuple[float, float]], ref_L: float = -1.0, ref_A: float = 20.0) -> tuple[float, list[tuple[float, float]]]:
    valid = [(float(L), float(A)) for (L, A) in pts if L > ref_L and A < ref_A]
    if not valid:
        return 0.0, []
    valid.sort(key=lambda x: (x[1], -x[0]))
    pareto: list[tuple[float, float]] = []
    best_L = ref_L
    for L, A in valid:
        if L > best_L:
            pareto.append((L, A))
            best_L = L
    hv = 0.0
    for i, (L, A) in enumerate(pareto):
        next_A = pareto[i + 1][1] if i + 1 < len(pareto) else ref_A
        hv += (next_A - A) * (L - ref_L)
    return float(hv), pareto


def pack_stage2_candidates(
    candidates: list[dict[str, Any]],
    ref_pts: list[tuple[float, float]],
    *,
    limit: int = 24,
    anchors: list[tuple[str, Any, int]] | None = None,
) -> list[dict[str, Any]]:
    """SHA-256 deduplicate, reserve clause anchor slots, then fill greedily by marginal 2D HV."""
    remaining = dedup_candidates_by_sha256(candidates)
    picked: list[dict[str, Any]] = []
    used_sha: set[str] = set()

    def _take(item: dict[str, Any], slot_tag: str, extra: dict[str, Any] | None = None) -> None:
        if item["sha256"] not in used_sha and len(picked) < limit:
            used_sha.add(item["sha256"])
            remaining.remove(item)
            rec = {**item, "pack_slot": slot_tag}
            if extra:
                rec.update(extra)
            picked.append(rec)

    if anchors is None:
        anchors = [
            ("c2a_lowA", lambda x: x["mac_A"] <= 12.00 and (x["mac_L"] / max(x["mac_A"], 1e-9)) >= 1.38, 2),
            ("c2b_highL", lambda x: x["mac_L"] >= 28.00 and x["mac_A"] < 19.45, 2),
            ("c2b_sag", lambda x: 17.20 <= x["mac_A"] <= 18.00 and (x["mac_L"] / max(x["mac_A"], 1e-9)) >= 1.46, 2),
        ]
    for slot_name, pred, quota in anchors:
        hits = sorted(
            [x for x in remaining if pred(x)],
            key=lambda x: (-(x["mac_L"] / max(x["mac_A"], 1e-9)), x.get("mac_feas", 1.0)),
        )
        for h in hits[:quota]:
            _take(h, slot_name)

    cur_pts = list(ref_pts) + [(float(p["mac_L"]), float(p["mac_A"])) for p in picked]
    cur_hv, _ = hv_2d(cur_pts)
    while remaining and len(picked) < limit:
        best_i, best_g = -1, -1.0
        for i, c in enumerate(remaining):
            g = hv_2d(cur_pts + [(float(c["mac_L"]), float(c["mac_A"]))])[0] - cur_hv
            if g > best_g:
                best_g, best_i = g, i
        if best_i < 0:
            break
        item = remaining[best_i]
        _take(item, "greedy_hv", {"proj_step_dHV": round(max(0.0, best_g), 6)})
        cur_pts.append((float(item["mac_L"]), float(item["mac_A"])))
        cur_hv += max(0.0, best_g)
    return picked


def certify_cold_026_subprocess(problem: str, boundary_json: str, *, timeout_s: int = 240) -> dict[str, Any]:
    """Isolated `OMP_NUM_THREADS=1` cold `constellaration==0.2.6` high-fidelity certifier."""
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as tf:
        tf.write(boundary_json)
        bpath = tf.name
    code = (
        "import json, os, time, warnings\n"
        "os.environ['OMP_NUM_THREADS']='1'; os.environ['OPENBLAS_NUM_THREADS']='1';"
        "os.environ['MKL_NUM_THREADS']='1'; os.environ['VECLIB_MAXIMUM_THREADS']='1';"
        "os.environ['JAX_PLATFORMS']='cpu';"
        "os.environ['XLA_FLAGS']='--xla_cpu_multi_thread_eigen=false intra_op_parallelism_threads=1'\n"
        "warnings.filterwarnings('ignore')\n"
        "import numpy as np, sys\n"
        f"sys.path.insert(0, {str(VA.PROXIMA_ROOT)!r})\n"
        "import verify_constellaration_oracle  # noqa: F401\n"
        "from constellaration.forward_model import ConstellarationSettings, forward_model\n"
        "from constellaration.geometry import surface_rz_fourier\n"
        "from constellaration.problems import MHDStableQIStellarator, SimpleToBuildQIStellarator\n"
        f"surf = surface_rz_fourier.SurfaceRZFourier.model_validate_json(open({bpath!r}).read())\n"
        "s = ConstellarationSettings.default_high_fidelity()\n"
        "s.vmec_preset_settings.multithreaded = False; s.vmec_preset_settings.verbose = False\n"
        "t0 = time.perf_counter(); m, _ = forward_model(surf, settings=s); dt = time.perf_counter() - t0\n"
        f"prob = MHDStableQIStellarator() if {problem!r} == 'mhd_stable' else SimpleToBuildQIStellarator()\n"
        "nv = [float(x) for x in prob._normalized_constraint_violations(m)]\n"
        "feas = float(max(max(nv), 0.0))\n"
        "out = {'ok': True, 'dt_cold_s': round(dt, 3), 'mac_A': float(m.aspect_ratio), "
        "'mac_L': float(m.minimum_normalized_magnetic_gradient_scale_length), 'mac_feas': feas, "
        "'mac_iota': float(m.edge_rotational_transform_over_n_field_periods), "
        "'mac_qi': float(m.qi), 'mac_log10_qi': float(np.log10(max(float(m.qi), 1e-30))), "
        "'mac_mir': float(m.edge_magnetic_mirror_ratio), 'mac_el': float(m.max_elongation), "
        "'mac_fc': float(m.flux_compression_in_regions_of_bad_curvature), 'mac_well': float(m.vacuum_well), "
        "'violations': nv}\n"
        "print('__CERT2__' + json.dumps(out), flush=True)\n"
    )
    env = dict(os.environ)
    env["OMP_NUM_THREADS"] = "1"
    env["OPENBLAS_NUM_THREADS"] = "1"
    env["MKL_NUM_THREADS"] = "1"
    env["VECLIB_MAXIMUM_THREADS"] = "1"
    try:
        pr = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, env=env, timeout=timeout_s, check=False)
        if pr.returncode == 0:
            for ln in reversed(pr.stdout.splitlines()):
                if ln.startswith("__CERT2__"):
                    return json.loads(ln[9:])
        return {"ok": False, "err": f"rc={pr.returncode}: {(pr.stderr or pr.stdout)[-240:]}"}
    finally:
        if os.path.exists(bpath):
            os.unlink(bpath)


def parallel_cold_audit(items: list[dict[str, Any]], *, problem: str = "mhd_stable", max_workers: int = 4) -> list[dict[str, Any]]:
    """Run parallel `OMP=1` cold `0.2.6` audits across deduplicated candidates."""
    deduped = dedup_candidates_by_sha256(items)
    results: list[dict[str, Any]] = []
    with cf.ThreadPoolExecutor(max_workers=max(1, int(max_workers))) as ex:
        futs = {ex.submit(certify_cold_026_subprocess, problem, it["boundary_json"]): it for it in deduped}
        for fut in cf.as_completed(futs):
            it = futs[fut]
            cert = fut.result()
            results.append({**it, **cert})
    return results


# ---------------------------------------------------------------------------
# Unified Parallel `s2b + mhd` Linux `0.4.11` Gate Scheduler
# ---------------------------------------------------------------------------
def choose_linux_gate_workers(*, phys_cores: int, has_l4_gpu: bool = False, requested: int | None = None) -> int:
    """Auto-scale Linux `0.4.11` gate workers: `w=4` CPU / `w=5` L4 capped safely by host cores."""
    target = 5 if has_l4_gpu else 4
    if requested is not None and requested > 0:
        target = int(requested)
    return max(1, min(int(phys_cores), target))


def build_stage2_dispatch_queue(
    bundle: dict[str, Any],
    *,
    done_s2b: set[str] | None = None,
    done_mhd: set[str] | None = None,
) -> list[tuple[str, dict[str, Any]]]:
    """Build ONE unified parallel queue containing BOTH `s2b` and `mhd` items (tag-resumable, SHA-256 dedup)."""
    ds = done_s2b or set()
    dm = done_mhd or set()
    queue: list[tuple[str, dict[str, Any]]] = []
    seen_s2b: set[str] = set()
    seen_mhd: set[str] = set()
    for it in bundle.get("s2b_items", []):
        if it["tag"] in ds:
            continue
        h = canonical_boundary_sha256(it["boundary_json"])
        if h not in seen_s2b:
            seen_s2b.add(h)
            queue.append(("s2b", {**it, "sha256": h}))
    for it in bundle.get("mhd_items", []):
        if it["tag"] in dm:
            continue
        h = canonical_boundary_sha256(it["boundary_json"])
        if h not in seen_mhd:
            seen_mhd.add(h)
            queue.append(("mhd", {**it, "sha256": h}))
    return queue


def _detect_linux_hw() -> tuple[int, bool]:
    phys = max(1, (os.cpu_count() or 2) // 2)
    try:
        out = subprocess.check_output(["lscpu"], text=True, stderr=subprocess.DEVNULL)
        cps = re.search(r"Core\(s\) per socket:\s*(\d+)", out)
        soc = re.search(r"Socket\(s\):\s*(\d+)", out)
        if cps and soc:
            phys = max(1, int(cps.group(1)) * int(soc.group(1)))
    except Exception:
        pass
    has_l4 = False
    if shutil.which("nvidia-smi"):
        try:
            g = subprocess.check_output(["nvidia-smi", "--query-gpu=name", "--format=csv,noheader"], text=True, stderr=subprocess.DEVNULL)
            has_l4 = "L4" in g.upper() or "A100" in g.upper() or "H100" in g.upper()
        except Exception:
            pass
    return phys, has_l4


def run_linux_gate_parallel(bundle_path: str, out_path: str, *, max_workers: int | None = None, timeout_s: int = 900, dry_run: bool = False) -> dict[str, Any]:
    """Run unified parallel `s2b + mhd` Linux `0.4.11` gate (`timeout=900s` default, tag-resumable)."""
    bundle = json.load(open(bundle_path))
    phys, has_l4 = _detect_linux_hw()
    n_workers = choose_linux_gate_workers(phys_cores=phys, has_l4_gpu=has_l4, requested=max_workers)
    s2b_res: list[dict[str, Any]] = []
    mhd_res: list[dict[str, Any]] = []
    done_s2b: set[str] = set()
    done_mhd: set[str] = set()
    if os.path.exists(out_path):
        prev = json.load(open(out_path))
        s2b_res = list(prev.get("s2b_results", []))
        mhd_res = list(prev.get("mhd_results", []))
        done_s2b = {r["tag"] for r in s2b_res if "tag" in r}
        done_mhd = {r["tag"] for r in mhd_res if "tag" in r}
    queue = build_stage2_dispatch_queue(bundle, done_s2b=done_s2b, done_mhd=done_mhd)
    if dry_run:
        return {"dry_run": True, "phys_cores": phys, "has_l4": has_l4, "n_workers": n_workers, "timeout_s": timeout_s, "queued_total": len(queue), "queued_s2b": sum(1 for k, _ in queue if k == "s2b"), "queued_mhd": sum(1 for k, _ in queue if k == "mhd")}

    # Reuse the verified Linux judge venv setup & worker script contract from Colab
    venv_py = "/tmp/judge_py310/bin/python"
    assert os.path.exists(venv_py), f"Linux judge venv missing at {venv_py}"
    wpath = "/tmp/judge_one_worker_v2.py"
    with open(wpath, "w") as f:
        f.write(
            "import json, os, sys, time\n"
            "os.environ['OMP_NUM_THREADS']='1'; os.environ['OPENBLAS_NUM_THREADS']='1';"
            "os.environ['MKL_NUM_THREADS']='1'; os.environ['JAX_PLATFORMS']='cpu'\n"
            "import numpy as np\n"
            "from constellaration import forward_model, problems\n"
            "from constellaration.geometry import surface_rz_fourier\n"
            "job = json.loads(sys.stdin.read()); kind = job['kind']; t0 = time.perf_counter()\n"
            "try:\n"
            "    b = surface_rz_fourier.SurfaceRZFourier.model_validate_json(job['boundary_json'])\n"
            "    m, _ = forward_model.forward_model(boundary=b, settings=forward_model.ConstellarationSettings.default_high_fidelity())\n"
            "    md = m.model_dump() if hasattr(m, 'model_dump') else {}\n"
            "    qi_v = md.get('qi')\n"
            "    diag = {\n"
            "        'mir': float(md['edge_magnetic_mirror_ratio']) if md.get('edge_magnetic_mirror_ratio') is not None else None,\n"
            "        'fc': float(md['flux_compression_in_regions_of_bad_curvature']) if md.get('flux_compression_in_regions_of_bad_curvature') is not None else None,\n"
            "        'well': float(md['vacuum_well']) if md.get('vacuum_well') is not None else None,\n"
            "        'el': float(md['max_elongation']) if md.get('max_elongation') is not None else None,\n"
            "        'qi': float(np.log10(max(float(qi_v), 1e-18))) if qi_v is not None else None,\n"
            "        'qi_raw': float(qi_v) if qi_v is not None else None,\n"
            "        'iota': float(md['edge_rotational_transform_over_n_field_periods']) if md.get('edge_rotational_transform_over_n_field_periods') is not None else None,\n"
            "    }\n"
            "    if kind == 's2b':\n"
            "        p = problems.SimpleToBuildQIStellarator(); o, _ = p.get_objective(m)\n"
            "        out = {'ok': True, 'score': float(p._score(m)) if p.is_feasible(m) else 0.0, 'L': float(o), 'feas': float(p.compute_feasibility(m)), **diag}\n"
            "    else:\n"
            "        p = problems.MHDStableQIStellarator(); os_ = p.get_objectives(m)\n"
            "        out = {'ok': True, 'L': float(os_[0][0]), 'A': float(os_[1][0]), 'feas': float(p.compute_feasibility(m)), **diag}\n"
            "    out['dt_sec'] = round(time.perf_counter() - t0, 2)\n"
            "except Exception as exc:\n"
            "    out = {'ok': False, 'err': f'{type(exc).__name__}: {str(exc)[:220]}', 'dt_sec': round(time.perf_counter() - t0, 2)}\n"
            "print('__JSON__' + json.dumps(out), flush=True)\n"
        )

    def _exec_one(kind: str, item: dict[str, Any]) -> tuple[str, dict[str, Any]]:
        payload = json.dumps({"kind": kind, "boundary_json": item["boundary_json"]})
        t0 = time.perf_counter()
        proc = subprocess.Popen([venv_py, wpath], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
        try:
            stdout, stderr = proc.communicate(input=payload, timeout=timeout_s)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, 9)
            except Exception:
                proc.kill()
            proc.wait()
            return kind, {**{k: v for k, v in item.items() if k != "boundary_json"}, "ok": False, "err": f"SIGKILL_{timeout_s}s", "dt_sec": round(time.perf_counter() - t0, 2)}
        for ln in reversed(stdout.splitlines()):
            if ln.startswith("__JSON__"):
                return kind, {**{k: v for k, v in item.items() if k != "boundary_json"}, **json.loads(ln[8:])}
        return kind, {**{k: v for k, v in item.items() if k != "boundary_json"}, "ok": False, "err": (stderr or stdout)[-200:], "dt_sec": round(time.perf_counter() - t0, 2)}

    t_start = time.perf_counter()
    with cf.ThreadPoolExecutor(max_workers=n_workers) as ex:
        futs = [ex.submit(_exec_one, kind, item) for kind, item in queue]
        for fut in cf.as_completed(futs):
            kind, r = fut.result()
            (s2b_res if kind == "s2b" else mhd_res).append(r)
            out = {"done": False, "elapsed_sec": round(time.perf_counter() - t_start, 2), "n_workers": n_workers, "s2b_results": s2b_res, "mhd_results": mhd_res}
            with open(out_path + ".tmp", "w") as f:
                json.dump(out, f, indent=2)
            os.replace(out_path + ".tmp", out_path)
    out = {"done": True, "elapsed_sec": round(time.perf_counter() - t_start, 2), "n_workers": n_workers, "s2b_results": s2b_res, "mhd_results": mhd_res}
    with open(out_path + ".tmp", "w") as f:
        json.dump(out, f, indent=2)
    os.replace(out_path + ".tmp", out_path)
    return out


# ---------------------------------------------------------------------------
# Self-Test (zero full VMEC solves) + `ns=25` Parity Test
# ---------------------------------------------------------------------------
def run_self_test() -> int:
    print("[SELF-TEST] Checking Engine v2 cross-platform hygiene, solvers, guards & Stage-2 gate...", flush=True)
    # 0. Zero hardcoded home-prefix paths across engine_v2/*.py
    _bad_prefix = "/User" + "s/"
    for pyf in sorted(VA.ENGINE_DIR.glob("*.py")):
        txt = pyf.read_text()
        assert _bad_prefix not in txt, f"Hardcoded {_bad_prefix} path in {pyf.name}!"
    assert VA.max_rss_mib() > 1.0
    print(f"  PASS 0: 0 hardcoded home-dir paths, max_rss_mib()={VA.max_rss_mib():.1f} MiB", flush=True)

    # 1. Fixed trust calibration
    assert abs(OPT.update_trust_fixed(0.01, 1.0, 1e-4, 0.05) - 0.0135) < 1e-12
    assert abs(OPT.update_trust_fixed(0.01, 0.5, 1e-4, 0.05) - 0.0100) < 1e-12
    assert abs(OPT.update_trust_fixed(0.01, 0.25, 1e-4, 0.05) - 0.0065) < 1e-12
    assert abs(OPT.update_trust_fixed(0.01, 0.125, 1e-4, 0.05) - 0.0045) < 1e-12
    assert abs(OPT.update_trust_fixed(0.01, None, 1e-4, 0.05) - 0.0045) < 1e-12
    print("  PASS 1: fixed trust calibration (1.35 / hold / 0.65 / 0.45)", flush=True)

    # 2. Drift-adaptive cold re-anchor & stale milestone filter
    assert VA.adapt_cold_reanchor_interval(8, 0.005) == 12
    assert VA.adapt_cold_reanchor_interval(12, 0.010) == 16
    assert VA.adapt_cold_reanchor_interval(12, 0.080) == 6
    assert VA.adapt_cold_reanchor_interval(8, 0.080) == 5
    assert VA.filter_fresh_milestones([13.5, 13.0, 12.5, 12.0], 12.52) == [12.0]
    print("  PASS 2: drift-adaptive cold re-anchor [5,16] + stale milestone filter", flush=True)

    # 3. Full-box should_skip_f14 & auto Mirror-Guard
    cfg = OPT.EngineV2Config(mode="climb", A_max=18.6, A_min=9.50)
    cfg.resolve_defaults()
    sc_ok = {"aspect": 17.5, "l_grad_b_hard": 25.5, "flux_comp_exact": 0.885, "mirror_exact": 0.16, "well": 0.0012}
    assert not OPT.should_skip_f14(problem="mhd_stable", mode="climb", cur_safe=True, rf_cur=0.0, A_cur=17.4, L_cur=25.4, cur_A_max=18.6, sc13=sc_ok, rf13=0.001, cfg=cfg)[0]
    assert OPT.should_skip_f14(problem="mhd_stable", mode="climb", cur_safe=True, rf_cur=0.0, A_cur=17.4, L_cur=25.4, cur_A_max=18.6, sc13={**sc_ok, "l_grad_b_hard": 25.38}, rf13=0.001, cfg=cfg)[0]
    assert OPT.should_skip_f14(problem="mhd_stable", mode="climb", cur_safe=True, rf_cur=0.0, A_cur=17.4, L_cur=25.4, cur_A_max=18.6, sc13={**sc_ok, "flux_comp_exact": 0.898}, rf13=0.001, cfg=cfg)[0]
    assert OPT.should_skip_f14(problem="mhd_stable", mode="climb", cur_safe=True, rf_cur=0.0, A_cur=17.4, L_cur=25.4, cur_A_max=18.6, sc13={**sc_ok, "mirror_exact": 0.251}, rf13=0.001, cfg=cfg)[0]
    assert OPT.should_skip_f14(problem="mhd_stable", mode="climb", cur_safe=True, rf_cur=0.0, A_cur=17.4, L_cur=25.4, cur_A_max=18.6, sc13={**sc_ok, "well": 0.0005}, rf13=0.001, cfg=cfg)[0]
    mg, se, hc, bm = OPT.apply_mirror_guard({"mirror_exact": 0.241}, cfg)
    assert mg and abs(se - 2.0) < 1e-12 and abs(hc - 0.55) < 1e-12 and abs(bm - 0.2440) < 1e-12
    cfg_lo = OPT.EngineV2Config(mode="down_a", scale_exp=1.5, hi_curv_cap=0.80, buf_mir=0.2465)
    mg2, se2, hc2, bm2 = OPT.apply_mirror_guard({"mirror_exact": 0.241}, cfg_lo)
    assert mg2 and abs(se2 - 1.85) < 1e-12 and abs(hc2 - 0.60) < 1e-12 and abs(bm2 - 0.2440) < 1e-12
    print("  PASS 3: full-box should_skip_f14 + patched auto Mirror-Guard (scale_exp>=1.85, hi_curv<=0.60)", flush=True)

    # 4. Active-set noNMS valleys & bulk selector
    import numpy as np
    nt_g, np_g = 26, 32
    lg_syn = np.linspace(20.0, 40.0, nt_g * np_g, dtype=np.float64).reshape(nt_g, np_g)
    lg_syn[5, 10] = 10.0; lg_syn[5, 11] = 10.1; lg_syn[5, 12] = 10.2
    sel1 = SS.select_active_nonms_valleys(lg_syn.ravel(), nt_g, np_g, 64)
    sel2 = SS.select_active_nonms_valleys(lg_syn.ravel(), nt_g, np_g, 64, prev_sel_idx=sel1)
    assert sel1.size == 64 and sel2.size == 64 and len(set(sel1.tolist())) == 64
    assert (5 * np_g + 10) in sel1.tolist() and (5 * np_g + 11) in sel1.tolist() and (5 * np_g + 12) in sel1.tolist()
    bidx = SS.select_bulk_indices(lg_syn.ravel(), nt_g, np_g, p_lo=15.0, p_hi=60.0)
    assert 300 <= bidx.size <= 400
    print(f"  PASS 4: active-set noNMS K=64 + bulk_idx size={bidx.size}", flush=True)

    # 5. HiGHS Epigraph LP (climb + bulk_lift + down_a) & Minimax-Feasibility LP
    rng = np.random.default_rng(7)
    n_dof = 24
    _, _, mn_w, hi_mask = SS.build_mode_arrays(10, 14)
    mn_s, hi_s = mn_w[:n_dof], hi_mask[:n_dof]
    J_c = np.zeros((6, n_dof), dtype=np.float64)
    J_c[0, 0] = 0.1
    J_c[1:, 1:6] = 0.2 * np.eye(5)
    J_L = rng.normal(scale=0.1, size=(12, n_dof))
    g_bulk = np.zeros(n_dof); g_bulk[6] = 2.0
    dx_b, tp_b, _, tag_b, _, _ = SS.solve_sobolev_epigraph_step(
        np.array([-0.1, -0.02, -0.02, -0.02, -0.02, -0.02]),
        J_c, np.full(12, 20.0), J_L, np.ones(n_dof), mn_s, hi_s, 0.05,
        g_bulk=g_bulk, beta_bulk=0.8, min_t_pred=19.8,
    )
    assert dx_b[6] > 0.0 and tag_b.startswith("highs_lp")
    # Minimax-Feasibility LP must strictly reduce max violation across multiple violated rows
    c_bad = np.array([-0.01, 0.02, 0.03, 0.015, -0.005, -0.01])
    dx_m, gp_m, mv_m, tag_m, _, _ = SS.solve_minimax_feas_lp(c_bad, J_c, np.ones(n_dof), mn_s, hi_s, 0.20)
    assert mv_m < float(np.max(np.maximum(0.0, c_bad))) - 0.01 and tag_m.startswith("mmx_lp")
    print(f"  PASS 5: HiGHS Epigraph LP ({tag_b}) + Minimax-Feas LP ({tag_m}: 0.030->{mv_m:.4f})", flush=True)

    # 6. Fortran-order _LeanFactorizedMatrix parity vs scipy.linalg.solve
    ns_p, W = 5, 16
    b_t = np.zeros((3, ns_p, W, W), dtype=np.float64)
    A_dense = np.zeros((ns_p * W, ns_p * W), dtype=np.float64)
    for j in range(ns_p):
        D = 5.0 * np.eye(W) + 0.1 * rng.normal(size=(W, W))
        b_t[1, j] = D.T
        A_dense[j * W : (j + 1) * W, j * W : (j + 1) * W] = D
        if j > 0:
            L = 0.05 * rng.normal(size=(W, W))
            b_t[0, j] = L.T
            A_dense[j * W : (j + 1) * W, (j - 1) * W : j * W] = L
        if j + 1 < ns_p:
            U = 0.05 * rng.normal(size=(W, W))
            b_t[2, j] = U.T
            A_dense[j * W : (j + 1) * W, (j + 1) * W : (j + 2) * W] = U
    mems = [np.arange(j * W, (j + 1) * W) for j in range(ns_p)]
    lm = VA._LeanFactorizedMatrix(b_t, mems)
    rhs = rng.normal(size=(ns_p * W, 4))
    got = lm.solve(rhs)
    ref = np.linalg.solve(A_dense, rhs)
    rel_lu = float(np.max(np.abs(got - ref)) / np.max(np.abs(ref)))
    assert rel_lu < 1e-13, f"LU parity fail: {rel_lu}"
    print(f"  PASS 6: Fortran-order _LeanFactorizedMatrix multi-RHS parity rel_err={rel_lu:.2e}", flush=True)

    # 7. Stage-2 SHA-256 dedup + parallel s2b/mhd gate scheduler
    b1 = json.dumps({"r_cos": [[1.0, 0.1234567890123]], "z_sin": [[0.0, 0.1]], "n_field_periods": 4})
    b1_dup = json.dumps({"n_field_periods": 4, "z_sin": [[0.0, 0.1]], "r_cos": [[1.0, 0.1234567890124]]})
    b2 = json.dumps({"r_cos": [[1.0, 0.25]], "z_sin": [[0.0, 0.1]], "n_field_periods": 4})
    assert canonical_boundary_sha256(b1) == canonical_boundary_sha256(b1_dup)
    assert canonical_boundary_sha256(b1) != canonical_boundary_sha256(b2)
    packed = pack_stage2_candidates([
        {"tag": "a", "boundary_json": b1, "mac_A": 17.5, "mac_L": 25.8, "mac_feas": 0.002, "cold_reanchored": False},
        {"tag": "a_dup", "boundary_json": b1_dup, "mac_A": 17.5, "mac_L": 25.8, "mac_feas": 0.001, "cold_reanchored": True},
        {"tag": "b", "boundary_json": b2, "mac_A": 11.5, "mac_L": 16.5, "mac_feas": 0.002, "cold_reanchored": True},
    ], ref_pts=[(24.0, 17.0)], limit=10)
    assert len(packed) == 2 and {p["tag"] for p in packed} == {"a_dup", "b"}
    assert choose_linux_gate_workers(phys_cores=8, has_l4_gpu=False) == 4
    assert choose_linux_gate_workers(phys_cores=8, has_l4_gpu=True) == 5
    assert choose_linux_gate_workers(phys_cores=2, has_l4_gpu=True) == 2
    q = build_stage2_dispatch_queue({
        "s2b_items": [{"tag": "s1", "boundary_json": b1}, {"tag": "s1d", "boundary_json": b1_dup}],
        "mhd_items": [{"tag": "m1", "boundary_json": b1}, {"tag": "m2", "boundary_json": b2}, {"tag": "m_done", "boundary_json": b2}],
    }, done_mhd={"m_done"})
    assert [k for k, _ in q] == ["s2b", "mhd", "mhd"]
    assert [it["tag"] for _, it in q] == ["s1", "m1", "m2"]
    print("  PASS 7: Stage-2 SHA-256 dedup + anchor packing + parallel s2b/mhd gate (w=4 CPU / w=5 L4)", flush=True)

    # 8. Check seed loaders (grid_mult=2 banned!) + P1-P4 guards
    bad = False
    try:
        OPT.EngineV2Config(grid_mult=2).resolve_defaults()
    except ValueError:
        bad = True
    assert bad, "grid_mult=2 must be rejected!"
    # P3: feas_recover A_max rejection + cushion-first winner comparator
    ok_over, rsn_over = OPT.evaluate_acceptance(
        mode="feas_recover", A_cur=6.814, L_cur=6.09, Lmed_cur=7.0, rf_cur=0.010,
        cur_safe=False, cur_bnorm=0.02, force_recenter=False,
        At=6.840, Lt=6.10, Lmed_t=7.0, rft=0.005, t_safe=False, t_bnorm=0.01,
        A_max=6.835, A_min=4.0, A_goal=4.0,
    )
    assert (not ok_over) and rsn_over == "above_A_max", (ok_over, rsn_over)
    assert OPT.prefer_cushion_pick(0.0, 0.005, 5.95, 0.0, 0.020, 6.10), "deeper cushion at rf==0 must beat higher L!"
    assert not OPT.prefer_cushion_pick(0.0, 0.020, 6.20, 0.0, 0.005, 5.95), "shallower cushion at rf==0 must not overwrite!"
    assert OPT.prefer_cushion_pick(0.0, 0.030, 5.80, 0.002, 0.001, 6.50), "rf==0 must beat rf>0!"
    # P4: --gate-timeout-s default 900 + R16 review patches
    ap_chk = make_arg_parser()
    ns_def = ap_chk.parse_args([])
    assert ns_def.gate_timeout_s == 900 and abs(ns_def.feas_sum_weight - 0.02) < 1e-12 and not ns_def.feas_prescreen
    # R16 Patch 1: resolve_defaults must NOT overwrite explicit uniform-cushion flags matching single defaults
    cfg_u = OPT.EngineV2Config(mode="feas_recover", buf_iota_min=0.2520, buf_qi=-3.5350, buf_mir=0.2465, buf_fc=0.8928, buf_well=0.0008)
    cfg_u.resolve_defaults()
    assert abs(cfg_u.buf_qi - (-3.5350)) < 1e-12 and abs(cfg_u.buf_mir - 0.2465) < 1e-12
    # R16 Patch 4: 2e-5 cushion acceptance threshold
    ok_mmx, rsn_mmx = OPT.evaluate_acceptance(
        mode="feas_recover", A_cur=6.81, L_cur=6.13, Lmed_cur=7.0, rf_cur=0.0,
        cur_safe=True, cur_bnorm=0.0050, force_recenter=False,
        At=6.81, Lt=6.12, Lmed_t=7.0, rft=0.0, t_safe=True, t_bnorm=0.00495,
        A_max=6.845, A_min=4.0, A_goal=4.0, feas_max_viol_cur=0.0050, feas_max_viol_t=0.00496,
    )
    assert ok_mmx and rsn_mmx == "feas_mmx", (ok_mmx, rsn_mmx)
    # R16 Patch 5: f13 early-skip in feas_recover
    sk_f, _ = OPT.should_skip_f14(
        problem="mhd_stable", mode="feas_recover", cur_safe=False, rf_cur=0.010, A_cur=6.81, L_cur=6.13,
        cur_A_max=6.845, sc13={"aspect": 6.81, "l_grad_b_hard": 6.13}, rf13=0.0115, cfg=cfg_u,
    )
    assert sk_f
    # R16 Patch 6: pack_stage2_candidates greedy_hv must not throw ValueError on dict copy
    b3 = json.dumps({"r_cos": [[1.0, 0.35]], "z_sin": [[0.0, 0.1]], "n_field_periods": 4})
    packed_g = pack_stage2_candidates([
        {"tag": "g1", "boundary_json": b1, "mac_A": 15.0, "mac_L": 22.0, "mac_feas": 0.0},
        {"tag": "g2", "boundary_json": b2, "mac_A": 14.0, "mac_L": 20.5, "mac_feas": 0.0},
        {"tag": "g3", "boundary_json": b3, "mac_A": 13.0, "mac_L": 19.0, "mac_feas": 0.0},
    ], ref_pts=[(24.0, 17.0)], limit=3, anchors=[])
    assert len(packed_g) == 3 and all(p["pack_slot"] == "greedy_hv" for p in packed_g)
    # R17 review Patches A-D unit checks:
    # Patch A: --qi-bias-dex CLI & config
    assert abs(ap_chk.parse_args(["--qi-bias-dex", "0.016"]).qi_bias_dex - 0.016) < 1e-12
    # Patch B: solve_l2_minimax_feas_step Regime 1 (pure -g_j1) & Regime 2 (balanced dual L2-QP)
    c_r1 = np.array([-0.02, -0.01, 0.0101, 0.0055, -0.02, -0.01])
    dx_r1, g_r1, _, tag_r1, _, _ = SS.solve_l2_minimax_feas_step(c_r1, J_c, np.ones(n_dof), mn_s, hi_s, 0.10)
    assert tag_r1.startswith("l2_gd") and g_r1 < 0.0101 and float(J_c[2] @ dx_r1) < -1e-4, (tag_r1, g_r1)
    c_r2 = np.array([-0.01, -0.01, 0.0080, 0.0078, -0.02, -0.01])
    dx_r2, g_r2, _, tag_r2, _, _ = SS.solve_l2_minimax_feas_step(c_r2, J_c, np.ones(n_dof), mn_s, hi_s, 0.10)
    assert tag_r2.startswith("l2_qp") and g_r2 < 0.0080, (tag_r2, g_r2)
    # Patch C: prescreen_ns17_d70 niter=5000, ftol=1e-10
    import inspect as _insp
    ps_src = _insp.getsource(VA.prescreen_ns17_d70)
    assert "ftol=1e-10" in ps_src and "niter_array=(5000,)" in ps_src
    # Patch D: configurable mg_buf_mir
    cfg_mg = OPT.EngineV2Config(mode="down_a", buf_mir=0.2470, mg_buf_mir=0.2470)
    mg_ok, _, _, bm_mg = OPT.apply_mirror_guard({"mirror_exact": 0.2442}, cfg_mg)
    assert mg_ok and abs(bm_mg - 0.2470) < 1e-12
    print("[SELF-TEST] ALL 11 ENGINE v2 UNIT CHECKS (INCL. P1-P4 + R16 + R17 A-D) PASSED!", flush=True)
    return 0


def run_parity_test(seed_json: str, *, threads: int = 3) -> int:
    """`ns=25` parity oracle:
      1. Compare `engine_v2` decomposed `post_vjp` + Fortran-order `_LeanFactorizedMatrix`
         + `implicit_vjps_batched` against reference `vmecpp.autodiff._factorize` + `_implicit_vjps`.
      2. Verify 0 NaNs across all leaves.
      3. Verify `dL / dMir / dA / dIot <= 1e-11` vs `constellaration==0.2.6` forward_model (`ns=25` VMEC).
    """
    VA.configure_runtime_env(threads=threads)
    stk = VA.import_science_stack(threads=threads)
    jax, jnp, np = stk["jax"], stk["jnp"], stk["np"]
    AD, _vmecpp, E = stk["AD"], stk["_vmecpp"], stk["E"]
    VA.ensure_sys_paths()
    import epigraph_sqp as ES

    bjson, seed_src = OPT.load_seed_boundary(seed_json)
    surf = stk["surface_rz_fourier"].SurfaceRZFourier.model_validate_json(bjson)
    nfp = int(surf.n_field_periods)
    mp_v, nt_v = 10, 14
    bc = E.surface_to_bnd(surf, mp_v, nt_v)
    surf, bc = VA.ensure_trap12_validated(bc, nfp, nt_v, e_mod=E, surf_mod=stk["surface_rz_fourier"])

    tpl_adj = E.build_vmec_template(surf, mpol=mp_v, ntor=nt_v, ns_array=(25,), ftol=1e-12, niter_array=(8000,), delt=0.50)
    tpl_adj.always_fix_m1_gauge = True
    modes = VA.safe_get_static_modes(tpl_adj, nfp, mp_v, nt_v, e_mod=E)
    l_field_fn, (nt_grid, np_grid) = ES.make_l_grad_b_spatial_fn(
        modes["xm"], modes["xn"], modes["xm_nyq"], modes["xn_nyq"], nfp, mp_v, nt_v, grid_mult=1,
    )
    mirror_fn = E._make_mirror_fn(modes["xm_nyq"], modes["xn_nyq"], nfp, mp_v, nt_v)
    qi_fn_dyn, qi_plan = VA.make_qi_1surf_dynamic_fn(modes, nfp, 25, mp_v, nt_v, 31, 201, 101, 401, stk=stk)
    qi_fn = lambda w: qi_fn_dyn(w, qi_plan)
    fc_smooth_fn = E._make_flux_compression_026_fn(modes["xm"], modes["xn"], modes["xm_nyq"], modes["xn_nyq"], nfp, n_lines=65, n_points=48, sigmoid_frac=0.016)
    fc_exact_fn = E._make_flux_compression_026_fn(modes["xm"], modes["xn"], modes["xm_nyq"], modes["xn_nyq"], nfp, n_lines=101, n_points=64, sigmoid_frac=0.0)
    evals = {
        "l_grid": jax.jit(l_field_fn),
        "mir": jax.jit(lambda b: mirror_fn(b, temperature=0.0)),
        "qi": jax.jit(qi_fn_dyn),
        "qi_plan": qi_plan,
        "fc_exact": jax.jit(fc_exact_fn),
        "well": jax.jit(E.vacuum_well_jax),
    }

    ind = tpl_adj.model_copy(update={"rbc": bc[0], "zbs": bc[1]})._to_cpp_vmecindata()
    out_g = _vmecpp.run(ind, max_threads=threads, verbose=_vmecpp.OutputMode.SILENT)
    m_adj = _vmecpp.VmecModel.create(ind, 25, _vmecpp.HotRestartState(out_g.wout, ind))
    m_adj.evaluate(2, 2, True)
    if max(m_adj.fsqr, m_adj.fsqz, m_adj.fsql) > 5e-12:
        m_adj.solve()
        m_adj.evaluate(2, 2, True)
    state = np.ascontiguousarray(np.asarray(m_adj.get_state(), dtype=np.float64))
    flat = AD._cpp_geometry_flat(m_adj.get_geometry(), 25, mp_v, nt_v)
    geom = VA.geom_from_flat(flat, 25, mp_v, nt_v, nfp, AD, stk["VG"], jnp)
    sc_g, lg_g = VA.extract_metrics_from_wout("mhd_stable", out_g.wout, nfp, evals, stk)

    sel_idx = SS.select_active_nonms_valleys(lg_g, nt_grid, np_grid, 16)
    bulk_idx = SS.select_bulk_indices(lg_g, nt_grid, np_grid)
    tgt_np = np.array([17.5, 0.2512, -3.535, 0.2465, 0.885, 0.0011], dtype=np.float64)
    tgt_j = jnp.asarray(tgt_np, dtype=jnp.float64)
    sel_j = jnp.asarray(sel_idx, dtype=jnp.int32)
    blk_j = jnp.asarray(bulk_idx, dtype=jnp.int32)

    # 1. Compare decomposed post_vjp vs direct jax.vmap over full wout_quantities
    decomp_fn = VA.make_decomposed_post_vjp(
        problem="mhd_stable", template=tpl_adj, modes=modes, nfp=nfp, mp_v=mp_v, nt_v=nt_v,
        ns_orig=25, qi_fn=qi_fn_dyn, mirror_fn=mirror_fn, fc_fn=fc_smooth_fn,
        mirror_temp=0.0, grid_mult=1, chunk_size=1, include_bulk_row=True, qi_takes_plan=True, stk=stk,
    )
    gb_tree = decomp_fn(geom, sel_j, tgt_j, blk_j, qi_plan)
    jax.block_until_ready(gb_tree)
    M = 6 + 1 + sel_idx.size
    gb_flat = VA.pack_geom_bars_leaf_by_leaf(gb_tree, M, AD)
    assert np.all(np.isfinite(gb_flat)), "NaN/Inf in decomposed geom_bars!"

    # Also test reference simple_to_build zero-NaN
    el_fn = E._make_max_elongation_fn(modes["xm"], modes["xn"], nfp, mp_v, nt_v)
    decomp_s2b = VA.make_decomposed_post_vjp(
        problem="simple_to_build", template=tpl_adj, modes=modes, nfp=nfp, mp_v=mp_v, nt_v=nt_v,
        ns_orig=25, qi_fn=qi_fn_dyn, mirror_fn=mirror_fn, el_fn=el_fn,
        mirror_temp=0.0, grid_mult=1, chunk_size=1, include_bulk_row=True, qi_takes_plan=True, stk=stk,
    )
    gb_s2b = decomp_s2b(geom, sel_j, tgt_j[:5], blk_j, qi_plan)
    jax.block_until_ready(gb_s2b)
    gb_s2b_flat = VA.pack_geom_bars_leaf_by_leaf(gb_s2b, 5 + 1 + sel_idx.size, AD)
    assert np.all(np.isfinite(gb_s2b_flat)), "NaN/Inf in s2b decomposed geom_bars!"

    # Compare all 6 + 1 + 16 rows against reference AD._factorize + AD._implicit_vjps
    m_adj.set_state(state)
    m_adj.evaluate(2, 2, True)
    ctx = VA.CachedAdjointContext(n_threads=threads, reuse_blocks=True, chunk_modes=180)
    fac_v2 = ctx.factorize(m_adj, ind, state, AD, _vmecpp)
    bb_v2, _, _ = VA.implicit_vjps_batched(m_adj, gb_flat, fac_v2, AD)
    assert np.all(np.isfinite(bb_v2)), "NaN/Inf in bb_v2!"

    m_adj.set_state(state)
    m_adj.evaluate(2, 2, True)
    fac_ref = AD._factorize(m_adj)
    bb_ref, _, _ = AD._implicit_vjps(m_adj, gb_flat, factorization=fac_ref)
    rel_dJ = float(np.max(np.abs(bb_v2 - bb_ref)) / max(float(np.max(np.abs(bb_ref))), 1e-30))
    row_rels = [
        float(np.max(np.abs(bb_v2[i] - bb_ref[i])) / max(float(np.max(np.abs(bb_ref[i]))), 1e-30))
        for i in range(M)
    ]
    max_row_rel = max(row_rels)

    # Also test post_vjp scalar derivative parity against central FD on geometry for L_bulk & aspect & mirror & L[0]!
    def _ref_vals(gg):
        wq = stk["autodiff_wout"].wout_quantities(gg, tpl_adj)
        lv = l_field_fn(wq)
        return jnp.concatenate([
            jnp.array([
                (wq["aspect"] - tgt_j[0]) / 10.0,
                (tgt_j[1] - jnp.abs(wq["iotaf"][-1] / nfp)) / 0.25,
                (jnp.log10(jnp.maximum(qi_fn(wq), 1e-18)) - tgt_j[2]) / 3.5,
                (mirror_fn(wq["bmnc"], temperature=0.0) - tgt_j[3]) / 0.25,
                (fc_smooth_fn(wq) - tgt_j[4]) / 0.9,
                (tgt_j[5] - E.vacuum_well_jax(wq["gmnc"])) / 0.1,
                jnp.mean(lv[blk_j]),
            ]),
            lv[sel_j],
        ])
    _, ref_vjp = jax.vjp(_ref_vals, geom)
    (ref_gb_tree,) = jax.vmap(ref_vjp)(jnp.eye(M, dtype=jnp.float64))
    jax.block_until_ready(ref_gb_tree)
    ref_gb_flat = VA.pack_geom_bars_leaf_by_leaf(ref_gb_tree, M, AD)
    # Check finite entries of ref (exclude known s=0,m>=1 NaNs from unused wout fields)
    finite_mask = np.isfinite(ref_gb_flat)
    gb_rel = float(np.max(np.abs(gb_flat[finite_mask] - ref_gb_flat[finite_mask])) / max(float(np.max(np.abs(ref_gb_flat[finite_mask]))), 1e-30))

    # 3. Direct parity vs constellaration==0.2.6 metric functions on the exact same wout!
    import verify_constellaration_oracle  # noqa: F401
    from constellaration.mhd import magnetics_utils as _mag, vmec_utils as _vu
    from constellaration.geometry import radial_profile as _rp, surface_utils as _su
    w_026 = _vu.vmecppwout_from_wout(out_g.wout)
    _nt0, _np0 = _su.n_poloidal_toroidal_points_to_satisfy_nyquist_criterion(mp_v, nt_v)
    _th = np.linspace(0.0, 2.0 * np.pi, _nt0)
    _ph = np.linspace(0.0, np.pi / nfp, _np0)
    _TH, _PH = np.meshgrid(_th, _ph, indexing="ij")
    _tp = np.stack([_TH, _PH], axis=-1)
    _L_026 = float(np.min(_mag.normalized_magnetic_gradient_scale_length(w_026, _tp))) * nfp
    _Mir_026 = float(_rp.evaluate_at_normalized_effective_radius(_mag.magnetic_mirror_ratio(w_026), np.array([1.0])))
    dL = abs(sc_g["l_grad_b_hard"] - _L_026)
    dMir = abs(sc_g["mirror_exact"] - _Mir_026)
    dA = abs(sc_g["aspect"] - float(w_026.aspect))
    dIot = abs(sc_g["iota_nfp"] - float(abs(w_026.iotaf[-1]) / nfp))

    print(f"[PARITY ns=25 seed={seed_src}]", flush=True)
    print(f"  post_vjp gb_rel={gb_rel:.3e} (0 NaNs in engine_v2 mhd+s2b; ref had {int((~finite_mask).sum())} unused-field NaNs)", flush=True)
    print(f"  implicit_vjp max_rel_dJ={rel_dJ:.3e} max_row_rel={max_row_rel:.3e}", flush=True)
    print(f"  vs constellaration==0.2.6 wout: dL={dL:.3e} dMir={dMir:.3e} dA={dA:.3e} dIot={dIot:.3e}", flush=True)
    assert rel_dJ <= 2e-11 and gb_rel <= 2e-11, f"Jacobian parity fail: rel_dJ={rel_dJ:.3e} gb={gb_rel:.3e}"
    assert max(dL, dMir, dA, dIot) <= 1e-11, f"Metric parity fail: dL={dL:.3e} dMir={dMir:.3e} dA={dA:.3e} dIot={dIot:.3e}"
    print("[PARITY] ALL CHECKS PASSED!", flush=True)
    return 0


def make_arg_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(description="PROXIMA ENGINE v2 (STACK-TURBO v2)")
    ap.add_argument("--problem", choices=["mhd_stable", "simple_to_build"], default="mhd_stable")
    ap.add_argument("--mode", choices=["climb", "down_a", "sawtooth", "bulk_lift", "feas_recover", "el_tunnel"], default="climb")
    ap.add_argument("--name", default="ev2_job")
    ap.add_argument("--seed-json", default="")
    ap.add_argument("--seed-tag", default="")
    ap.add_argument("--out", default="")
    ap.add_argument("--ntor", type=int, default=14)
    ap.add_argument("--mpol", type=int, default=10)
    ap.add_argument("--grid-mult", type=int, default=1)
    ap.add_argument("--ns", default="25,51,99", help="Comma-separated ns_array (e.g. 15,25 or 25,51,99)")
    ap.add_argument("--threads", type=int, default=3)
    ap.add_argument("--K", type=int, default=64)
    ap.add_argument("--post-chunk", type=int, default=1)
    ap.add_argument("--no-bulk-row", action="store_true")
    ap.add_argument("--beta-bulk", type=float, default=0.0)
    ap.add_argument("--max-L-drop-bulk", type=float, default=0.20)
    ap.add_argument("--solver", choices=["highs", "qp"], default="highs")
    ap.add_argument("--lp-trust-scale", type=float, default=0.40)
    ap.add_argument("--scale-exp", type=float, default=2.0)
    ap.add_argument("--hi-curv-cap", type=float, default=0.55)
    ap.add_argument("--quad-reg", type=float, default=0.020)
    ap.add_argument("--slack-pen", type=float, default=4500.0)
    ap.add_argument("--max-dL-trust", type=float, default=0.80)
    ap.add_argument("--c-margin", type=float, default=0.0)
    ap.add_argument("--trust-init", type=float, default=2.5e-3)
    ap.add_argument("--trust-min", type=float, default=5.0e-5)
    ap.add_argument("--trust-max", type=float, default=0.020)
    ap.add_argument("--A-max", dest="A_max", type=float, default=19.35)
    ap.add_argument("--A-max-stages", dest="A_max_stages", default="")
    ap.add_argument("--A-min", dest="A_min", type=float, default=9.50)
    ap.add_argument("--A-goal", dest="A_goal", type=float, default=10.50)
    ap.add_argument("--dA-step", dest="dA_step", type=float, default=0.16)
    ap.add_argument("--min-la", dest="min_la", type=float, default=0.0)
    ap.add_argument("--max-iters", type=int, default=40)
    ap.add_argument("--max-wall-sec", type=float, default=900.0)
    ap.add_argument("--cold-reanchor-every", type=int, default=8)
    ap.add_argument("--cold-reanchor-dA", type=float, default=0.30)
    ap.add_argument("--no-exit-cold-ra", action="store_true")
    ap.add_argument("--no-adaptive-ra", action="store_true")
    ap.add_argument("--f13-only", action="store_true")
    ap.add_argument("--no-auto-mirror-guard", action="store_true")
    ap.add_argument("--mg-buf-mir", type=float, default=0.2440)
    ap.add_argument("--no-geom-gate", action="store_true")
    ap.add_argument("--el-max", type=float, default=8.5)
    ap.add_argument("--el-target", type=float, default=None)
    ap.add_argument("--rss-limit-mib", type=float, default=5600.0)
    ap.add_argument("--qi-bias-dex", type=float, default=0.0)
    ap.add_argument("--buf-iota-min", type=float, default=OPT.DEFAULT_BUF_MHD[0])
    ap.add_argument("--buf-qi", type=float, default=OPT.DEFAULT_BUF_MHD[1])
    ap.add_argument("--buf-mir", type=float, default=OPT.DEFAULT_BUF_MHD[2])
    ap.add_argument("--buf-fc", type=float, default=OPT.DEFAULT_BUF_MHD[3])
    ap.add_argument("--buf-well", type=float, default=OPT.DEFAULT_BUF_MHD[4])
    ap.add_argument("--safe-feas-max", type=float, default=0.0050)
    ap.add_argument("--safe-fc-max", type=float, default=0.8955)
    ap.add_argument("--safe-mir-max", type=float, default=0.2490)
    ap.add_argument("--safe-well-min", type=float, default=0.0010)
    ap.add_argument("--feas-solver", choices=["mmx_lp", "l2_mmx"], default="mmx_lp")
    ap.add_argument("--feas-recover-a-slack", type=float, default=0.20)
    ap.add_argument("--feas-sum-weight", type=float, default=0.02)
    ap.add_argument("--feas-cap-recover", type=float, default=0.0085)
    ap.add_argument("--feas-prescreen", action="store_true")
    ap.add_argument("--sawtooth-teeth", type=int, default=3)
    ap.add_argument("--sawtooth-dip-iters", type=int, default=12)
    ap.add_argument("--sawtooth-pol-iters", type=int, default=6)
    # Actions
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--parity-test", action="store_true")
    ap.add_argument("--test-stage2", action="store_true")
    ap.add_argument("--run-linux-gate", action="store_true")
    ap.add_argument("--bundle", default="")
    ap.add_argument("--gate-out", default="")
    ap.add_argument("--gate-workers", type=int, default=0)
    ap.add_argument("--gate-timeout-s", type=int, default=900)
    ap.add_argument("--gate-dry-run", action="store_true")
    return ap


def main(argv: list[str] | None = None) -> int:
    ap = make_arg_parser()
    args = ap.parse_args(argv)
    if args.self_test:
        return run_self_test()
    if args.test_stage2:
        # Isolated Stage-2 dry-run unit test
        with tempfile.TemporaryDirectory() as td:
            b1 = json.dumps({"r_cos": [[1.0, 0.1]], "z_sin": [[0.0, 0.1]], "n_field_periods": 4})
            b2 = json.dumps({"r_cos": [[1.0, 0.2]], "z_sin": [[0.0, 0.1]], "n_field_periods": 4})
            bp = os.path.join(td, "bundle.json")
            op = os.path.join(td, "out.json")
            json.dump({"s2b_items": [{"tag": "s1", "boundary_json": b1}], "mhd_items": [{"tag": "m1", "boundary_json": b1}, {"tag": "m2", "boundary_json": b2}, {"tag": "m2_dup", "boundary_json": b2}]}, open(bp, "w"))
            dr = run_linux_gate_parallel(bp, op, max_workers=4, dry_run=True)
            assert dr["queued_s2b"] == 1 and dr["queued_mhd"] == 2 and dr["queued_total"] == 3, dr
            print(f"[STAGE2-TEST] PASS {dr}", flush=True)
        return 0
    if args.run_linux_gate:
        assert args.bundle and args.gate_out, "--bundle and --gate-out required"
        res = run_linux_gate_parallel(args.bundle, args.gate_out, max_workers=(args.gate_workers or None), timeout_s=args.gate_timeout_s, dry_run=args.gate_dry_run)
        print(json.dumps(res, indent=2), flush=True)
        return 0
    if args.parity_test:
        seed = args.seed_json or str(VA.PROXIMA_ROOT / "runs" / "r13" / "slotA" / "r13_a2_sag_17p20.json")
        return run_parity_test(seed, threads=args.threads)

    assert args.seed_json and args.out, "--seed-json and --out required"
    ns_arr = tuple(int(x.strip()) for x in args.ns.split(",") if x.strip())
    cfg = OPT.EngineV2Config(
        name=args.name,
        problem=args.problem,
        mode=args.mode,
        seed_json=args.seed_json,
        seed_tag=args.seed_tag,
        out=args.out,
        ntor=args.ntor,
        mpol=args.mpol,
        grid_mult=args.grid_mult,
        ns_array=ns_arr,
        threads=args.threads,
        K=args.K,
        post_chunk=args.post_chunk,
        include_bulk_row=not args.no_bulk_row,
        beta_bulk=args.beta_bulk,
        max_L_drop_bulk=args.max_L_drop_bulk,
        solver=args.solver,
        lp_trust_scale=args.lp_trust_scale,
        scale_exp=args.scale_exp,
        hi_curv_cap=args.hi_curv_cap,
        quad_reg=args.quad_reg,
        slack_pen=args.slack_pen,
        max_dL_trust=args.max_dL_trust,
        c_margin=args.c_margin,
        trust_init=args.trust_init,
        trust_min=args.trust_min,
        trust_max=args.trust_max,
        A_max=args.A_max,
        A_max_stages=args.A_max_stages,
        A_min=args.A_min,
        A_goal=args.A_goal,
        dA_step=args.dA_step,
        min_la=args.min_la,
        max_iters=args.max_iters,
        max_wall_sec=args.max_wall_sec,
        cold_reanchor_every=args.cold_reanchor_every,
        cold_reanchor_dA=args.cold_reanchor_dA,
        exit_cold_reanchor=not args.no_exit_cold_ra,
        adaptive_cold_reanchor=not args.no_adaptive_ra,
        f13_only=args.f13_only,
        auto_mirror_guard=not args.no_auto_mirror_guard,
        mg_buf_mir=args.mg_buf_mir,
        use_geom_gate=not args.no_geom_gate,
        el_max=args.el_max,
        el_target=args.el_target,
        rss_limit_mib=args.rss_limit_mib,
        qi_bias_dex=args.qi_bias_dex,
        buf_iota_min=args.buf_iota_min,
        buf_qi=args.buf_qi,
        buf_mir=args.buf_mir,
        buf_fc=args.buf_fc,
        buf_well=args.buf_well,
        safe_feas_max=args.safe_feas_max,
        safe_fc_max=args.safe_fc_max,
        safe_mir_max=args.safe_mir_max,
        safe_well_min=args.safe_well_min,
        feas_solver=args.feas_solver,
        feas_recover_a_slack=args.feas_recover_a_slack,
        feas_recover_sum_weight=args.feas_sum_weight,
        feas_cap_recover=args.feas_cap_recover,
        feas_recover_prescreen=args.feas_prescreen,
        sawtooth_teeth=args.sawtooth_teeth,
        sawtooth_dip_iters=args.sawtooth_dip_iters,
        sawtooth_pol_iters=args.sawtooth_pol_iters,
    )
    OPT.run_engine_v2(cfg, exit_clean=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
