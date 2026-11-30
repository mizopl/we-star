# Exact $L_\infty$ Minima of Binary Littlewood Polynomials (`N = 10..59`, Degrees `9..58`)

- **Status:** `50/50` contiguous exact optimal value brackets (`N = 10..59`, `+6` degrees beyond Odlyzko 2018 `n <= 52`), cross-checked with dual-grid (`G = 256` & `G = 128`) CUDA MITM runs, 60-digit Newton-polished continuous peaks, and `22/22` independent Clang `C11` Stage-1 `SHA-256` bit-matches (`N = 53..59`).
- **Key files:** [`verify.py`](./verify.py) (`~2 s` for all 50 certs + `SHA256SUMS`, `--corrupt` exits `1`), [`TABLE_N10_N59.md`](./TABLE_N10_N59.md) / [`TABLE_N10_N59.json`](./TABLE_N10_N59.json), [`COMPLETENESS_PROOF.md`](./COMPLETENESS_PROOF.md), and [Field Notes #008](../../news/2026-11-24_field_notes_littlewood_exact_frontier.md).

## Limitations

1. **Finite-$N$ brackets only:** Certifying $M_n = \min_{c \in \{\pm 1\}^N} \sup_{|z|=1} |P_c(z)| / \sqrt{N}$ (and $C^+ = \sup |P_c| / \sqrt{N+1}$) for $N = 10\dots 59$ ($n = 9\dots 58$) does not decide $n \to \infty$ asymptotics (Balister-Bollobas-Morris-Sahasrabudhe-Tiba 2020; Tamas Erdelyi `arXiv:2608.00744`, Aug 2026; OpenAI + el Abdalaoui `arXiv:2610.30797`, Oct 2026).
2. **External exhaustive baseline:** Andrew Odlyzko (2018, *Connections in Discrete Mathematics*, CUP, pp. 39-55, DOI `10.1017/9781316650295.004`) searched unrestricted $\pm 1$ polynomials up to $n \le 52$ ($N \le 53$, ~30 CPU-years, noting network errors prevented a 100% guarantee and without publishing the raw table). This package publishes all `50/50` certificates for `N = 10..59`.
3. **No orbit uniqueness claim:** Each certificate pins the exact global minimum within squared-norm width $10^{-4}$ (bracket width $\le 5 \times 10^{-6}$ in $M_n$), without claiming witness orbit uniqueness inside that window.
4. **IEEE-754 & Stage-2 trust boundary (`N = 60` budget stop):** Exhaustive Stage-2 GPU proofs (`N = 27..59`) assume IEEE-754 `binary64` (compiled without `--use_fast_math`) and ECC GPU memory, mitigated by dual-grid (`G = 256, 128`) cross-checks on `N = 53..59`, bit-for-bit `v5.1/v5.0/v4.2` parity on `N = 54..56`, and `22/22` CPU `C11` Stage-1 `SHA-256` replays (`verify_stage1_c.c`). A Stage-1 probe at `N = 60` (`|S_e| = 86.9M`, est. `~101 min`) exceeded our `40 min` cap. Independent third-party GPU Stage-2 replays are pending.

## Frontier Summary (`N = 52..59`, Degrees `51..58`)

Full `50/50` table (`N = 10..59`) in [`TABLE_N10_N59.md`](./TABLE_N10_N59.md).

| `N` | Deg `n` | Status | $M_n = \sup\|P\|/\sqrt{N}$ | $C^+ = \sup\|P\|/\sqrt{N+1}$ | $E_4$ | Cert (`G=256` / `G=128`) | C11 `SHA-256` | Witness (`+/-`) |
| ---: | ---: | :---: | :---: | :---: | ---: | :---: | :---: | :--- |
| 52 | 51 | Within Odlyzko | `[1.284749, 1.284750]` | `[1.272571, 1.272571]` | 294 | A100 `24.3 s` | - | `+++++++-+--+-++-+---+++++-+-+-+++--+++---++--+--++--` |
| 53 | 52 | Odlyzko frontier | `[1.265359, 1.265360]` | `[1.253588, 1.253589]` | 274 | A100 `27.3 s` / `29.7 s` | `4/4 MATCH` | `++-----++++++++++--++++--++--++-+--++-+-+-+-+--+-+--+` |
| 54 | 53 | +1 beyond | `[1.286949, 1.286950]` | `[1.275196, 1.275196]` | 271 | A100 `95.2 s` / `104.2 s` | `2/2 MATCH` | `+++----+++--+++-++++-+-+-+-+-----+-++-+--+--+--++--+--` |
| 55 | 54 | +2 beyond | `[1.276025, 1.276026]` | `[1.264580, 1.264581]` | 227 | A100 `150.2 s` / `166.8 s` | `4/4 MATCH` | `+++++++--+--++-+++-+++-+-++-++----+-+-+--+-+--+++---+++` |
| 56 | 55 | +3 beyond | `[1.277670, 1.277671]` | `[1.266413, 1.266413]` | 232 | A100 `232.7 s` / `260.9 s` | `2/2 MATCH` | `++++++++-+-+----+++---++----+-+++---+--+++--+--++-++--+-` |
| 57 | 56 | +4 beyond | `[1.249561, 1.249561]` | `[1.238742, 1.238742]` | 188 | L4 `248.2 s` / `280.4 s` | `4/4 MATCH` | `+++---++---++------+++-+-+-++-------+--+-+-++--+--++-++-+` |
| 58 | 57 | +5 beyond | `[1.278025, 1.278025]` | `[1.267148, 1.267148]` | 213 | L4 `927.3 s` / `1036.6 s` | `2/2 MATCH` | `++++++---++++++--+++---++---+--+--+++-++-+--+--+--+-+-+-+-` |
| 59 | 58 | +6 beyond | `[1.257992, 1.257993]` | `[1.247465, 1.247466]` | 237 | A100 `713.4 s` / `823.7 s` | `4/4 MATCH` | `+--+-+--+-++-++++++-+++--+-+++-++++--+---+-+-+++----+++++--` |

## Verification Commands (`env -i`, Python `>= 3.10` + NumPy)

- **Default (`~0.12 s`):** Checks `SHA256SUMS`, all `50/50` binary witnesses, exact `E4`, continuous Taylor-Bernstein `M_n` and `C+` brackets (`gap < 5e-6`), `coarse_hit` refutations, Mod-4 / Golay-skew laws, and `N = 53..59` dual-grid metadata.
- **`--full-numpy` (`~0.5 s`):** Replays full Stage-1 + Stage-2 lower bounds (plus `--corrupt`) in pure NumPy for `N = 10..26` (`17` dimensions).
- **`--c11-dims 53,54,55,56,57,58,59`:** Compiles `verify_stage1_c.c` and replays all `22/22` Stage-1 `SHA-256` survivor sets (`G = 256` and `G = 128`). Stage-2 bounds for `N = 27..59` are GPU-attested from `engine5_v51_cuda_mitm.cu` (`v4.2`/`v5.0`) rather than replayed by `verify.py`.

```bash
cd solutions/littlewood-exact-minima
env -i PATH=/opt/homebrew/bin:/usr/bin:/bin python3 verify.py
env -i PATH=/opt/homebrew/bin:/usr/bin:/bin python3 verify.py --corrupt       # MUST exit 1

# Optional deeper checks:
env -i PATH=/opt/homebrew/bin:/usr/bin:/bin python3 verify.py --full-numpy
env -i PATH=/opt/homebrew/bin:/usr/bin:/bin python3 verify.py --c11-dims 53   # 4/22 checks (G=256+128, E+O)
```

## Structural & Algebraic Findings (`0/50` Violations)

1. **Golay skew-symmetry & Mod-4 lattice law:** True Golay skew-symmetry ($c_{m+j} = (-1)^j c_{m-j}$, i.e., $r_{\text{odd}} \equiv 0$) holds on `19/25` (`76.0%`) of odd optima `N = 11..59` (`11/13 = 84.6%` for $N \equiv 3 \pmod 4$, `7/7 = 100%` for primes $\equiv 3 \pmod 4$). Here $r_{2k} \equiv N \pmod 4$, favoring $N \equiv 3 \pmod 4$ (`-1` allowed vs `-3` forced on $N \equiv 1 \pmod 4$); the orthogonal split $|P(e^{i\theta})|^2 = R(b_{\text{even}})^2 + I(b_{\text{odd}})^2$ exhausts all $2^{28}$ skew polynomials at `N = 59` in `0.015 s` on 1 CPU core.
2. **Exact integer peaks (`N = 40, 57`):** `N = 57` (`deg 56`) attains $|P_{56}(i)|^2 = 89$ at $\theta^* = \pi/2$ ($M_{56} = \sqrt{89/57} < 1.25$); `N = 40` ($d = 4$ quaternion symmetry) attains $\sup|P| = 8 = P(1)$.
3. **Even-$N$ symmetry breaking (`N = 44..58`):** Below `N = 44`, sporadic optima show $d = 2$ (`N = 16, 42`: $P(z) = E(z^2) + z E(-z^2)$), $d = 4$ (`N = 40`), or 3-bit defect (`N = 38`) symmetries; all `8/8` even optima in `N = 44..58` match random null on coordinate and Fejer-Riesz shadow symmetries.
4. **Elementary Mod-4 / Turyn-Storer $E_4$ bound:** From $r_\ell + r_{N-\ell} \equiv N \pmod 4$, every binary polynomial with $N \equiv 2 \pmod 4$ satisfies $E_4 \ge (3N-4)/2$, yielding $M_N \ge (1+(3N-4)/N^2)^{1/4}$ (`N = 58: M >= 1.012401`, `N = 70: M >= 1.010348`, `13.4x-14.2x` above Erdelyi's constant for `N < 185,190`; `5.0x-5.7x` via Turyn-Storer for `N < 6,881` in other residue classes).

## Package Manifest (`SHA256SUMS`)

- `certs/cert_d2_exact_N10.json` .. `certs/cert_d2_exact_N59.json` (`50` contiguous exact certificates)
- `TABLE_N10_N59.md` & `TABLE_N10_N59.json` (dual-normalization table + `22/22` C11 Stage-1 `SHA-256` manifest)
- `COMPLETENESS_PROOF.md` (symmetry quotient, parallelogram sieve, and IEEE-754 error bounds)
- `verify.py`, `verify_dual_lb.py`, `verify_stage1_c.c`, `engine5_v51_cuda_mitm.cu`, `SHA256SUMS`
