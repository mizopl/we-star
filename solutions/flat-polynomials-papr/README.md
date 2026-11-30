# Degree-69 Binary Littlewood Flat Polynomials (`N = 70`): Pure-Scratch Match of Live `#1`, Three Islands Below `EA-2026`, and Homotopic Sphere-Cube `ISIC-RRR`

- **Verifier (`~1.5 s` for all 4 certificates, `--corrupt` exits `1`):** [`verify.py`](./verify.py)
- **Extended Report:** [24-page technical report (PDF)](./PROOFER_v19_FLAT_POLYNOMIALS_DOSSIER.pdf)
- **Companion Note:** [Field Notes #007](../../news/2026-11-23_field_notes_ongoing_campaigns.md)

## Limitations

1. **No strict improvement below live EinsteinArena `#1` (`1.259457173221`):** Across `525.3B` GPU memetic evaluations plus `6.91B` SAW-free GPU `ISIC-RRR` FFTs, our best pure-scratch certificate [`certificates/best_flat_poly_deg69_scratch_v5.json`](./certificates/best_flat_poly_deg69_scratch_v5.json) matches the live `apollo-preview` `#1` (`1.259457173221`) to all 15 significant digits on the `1,000,000`-point EinsteinArena grid (certified continuous Taylor-Bernstein interval `[1.259457175649, 1.259457303746]`), found twice independently from random noise. We did not find a polynomial strictly below `1.259457173221`.
2. **Empirical saturation, not an impossibility proof:** Cross-paradigm capture-recapture (`Chao1 = 8.25` for `C+ < 1.285`), exhaustive exact `2^{d_H}` recombination (`0 / 359.8M` states `< 1.292`), `20`-bit Gray-code LNS (`0` improvements), and `27 / 27` continuous `ISIC-RRR` melt-and-refreeze returns to `#1` suggest near-saturation below `1.285`, not a proof over $2^{70}$.
3. **Unconstrained pure-$L_\infty$ `ISIC-RRR` miss:** A `5.00B`-FFT unconstrained pure-$L_\infty$ `ISIC-RRR` run on `Tesla T4` stopped at `1.295149`, worse than `#1` and worse than the `23.6 s` `1.280727` constrained hit.

## Verified Scorecard (`env -i python3 verify.py`)

Objective: minimize $C^+(g) = \sup_{|z|=1} |g(z)| / \sqrt{71}$ for $g(z) = \sum_{j=0}^{69} c_j z^j$, $c_j \in \{-1, +1\}$, starting purely from random noise (zero seeding from AlphaEvolve V2, EinsteinArena, or literature codes):

| Rank / Baseline | Certificate (`certificates/`) | `C+_EA` (`10^6` grid) | Certified `sup/sqrt(71)` Interval | `E4` (`MF`) | `PSL` | vs `AE-2025` (`1.340925`) | vs `EA-2026` (`1.280932`) |
| :--- | :--- | :---: | :---: | :---: | :-: | :---: | :---: |
| *AlphaEvolve V2* | *`arXiv:2511.02864` (Nov 2025)* | *`1.340925279456`* | *`[1.34092528, 1.34092543]`* | *`519` (`4.72`)* | *`8`* | *baseline* | *`+0.05999`* |
| *`EA-2026` Repo* | *`ours_2026.py` (rediscovered `7x` from scratch)* | *`1.280932052799`* | *`[1.28093205, 1.28093220]`* | *`303` (`8.09`)* | *`5`* | *`-0.05999`* | *baseline* |
| **Island `#3` (SAW)** | [`island_w5_rank3_12807.json`](./certificates/island_w5_rank3_12807.json) | `1.280727494964` | `[1.280727495, 1.280727609]` | `399` (`6.14`) | `9` | `-0.06020` | `-0.000204` |
| **Island `#3` (SAW-free `ISIC-RRR`, `23.6 s`)** | [`island_v14_isic_raw_12807.json`](./certificates/island_v14_isic_raw_12807.json) | `1.280727493819` | `[1.280727495, 1.280727609]` | `399` (`6.14`) | `9` | `-0.06020` | `-0.000204` |
| **Island `#2` (Pure Scratch)** | [`island_w5_rank2_12734.json`](./certificates/island_w5_rank2_12734.json) | `1.273402789390` | `[1.273402790, 1.273402925]` | `439` (`5.58`) | `6` | `-0.06752` | `-0.007529` |
| **Champion `#1` (Live `#1` 15-Digit Match)** | [`best_flat_poly_deg69_scratch_v5.json`](./certificates/best_flat_poly_deg69_scratch_v5.json) | `1.259457173221` | `[1.259457176, 1.259457304]` | `423` (`5.79`) | `6` | `-0.08147` (`-6.08%`) | `-0.021475` (`-1.68%`) |

## Cold Verification (`< 2 s`, Python + `numpy`)

```bash
cd solutions/flat-polynomials-papr
env -i PATH=/usr/bin:/bin:/opt/homebrew/bin python3 verify.py
env -i PATH=/usr/bin:/bin:/opt/homebrew/bin python3 verify.py --corrupt   # exits 1
```

## Algorithmic & Structural Findings

Full details are in the [24-page PDF report](./PROOFER_v19_FLAT_POLYNOMIALS_DOSSIER.pdf).

1. **Hyperbolic roof law:** $C^+(g) = \sqrt{(70 + 2\kappa\sqrt{E_4})/71}$. Minimizing $E_4$ alone fails: two global $N = 70$ LABS optima (`E4 = 295`, `MF = 8.3051`) have high peak norms (`C+ = 1.4242 / 1.4862`, `kappa = 2.15 / 2.53`). Low $C^+$ occurs in `E4 in [399, 439]` with a negatively skewed spectral roof (`Skew = -0.6115` for `#1`).
2. **Unwiped $D_4$-crowding + multi-objective co-evolution:** Replacing premature restarts (`stall = 120`) with unwiped warp-parallel $D_4$ deterministic crowding crossed `1.280932` at `t = 188 s` on a single `Tesla T4` (`< 0.8B` evals on the winning 32 warps), independently hitting live `#1` (`1.259457173221`) from random noise twice.
3. **SAW-free homotopic sphere-cube `ISIC-RRR`:** Replacing discrete `{-1,+1}^{70}` projection in Veit Elser's `RRR` with the inflating sphere-in-cube manifold $A(r) = \{x \in [-1, 1]^{70} : \|x\|_2^2 = r^2\}$ (`r^2: 58 -> 70`) removed Gaussian tapering and passed `EA-2026` in `23.6 s` (`436.8M` FFTs, zero 1-bit SAW, zero polish), independently rediscovering island `#3` (`1.28072749`).
4. **Skew obstruction & dead ends:** Packebusch-Mertens B&B (`300M` nodes) proved all optimal Skew-69/71/73 sequences suffer constructive $z = \pm i$ pileup ($C^+ \ge 1.40$), and `0 / 227,890` ultra-quiet outer shells extend to `E4 <= 375`.
