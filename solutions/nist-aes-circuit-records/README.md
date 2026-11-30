# NIST AES Straight-Line Circuits (`nist-aes-circuit-records`)

<table>
  <tr>
    <td align="center" width="38%">
      <a href="./assets/we_star_constellation_dark.svg">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
          <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
          <img alt="Repository file constellation for this package" src="./assets/we_star_constellation_light.svg" width="200">
        </picture>
      </a>
    </td>
    <td align="center" width="62%">
      <a href="./assets/we_star_tree_teaser_dark.svg">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_tree_teaser_dark.svg">
          <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_tree_teaser_light.svg">
          <img alt="Reasoning-tree branch excerpt for this package" src="./assets/we_star_tree_teaser_light.svg" width="380">
        </picture>
      </a>
    </td>
  </tr>
</table>

Thirteen `%NCFF-0.1-2026` 2-input Boolean circuits (`{XOR}` for `InvMixColumns`; `{AND, XOR, XNOR}`, `#NOT = 0`, no constants, no self-inputs, no dead gates for `[Inv]S-box`), with exact sub-block optimality and barrier certificates. Submitted in [`usnistgov/Circuits#2`](https://github.com/usnistgov/Circuits/pull/2) and [`elder-plinius/V3R1T4S#1161`](https://github.com/elder-plinius/V3R1T4S/pull/1161).

## Limitations

1. **0/6 NIST CSRC wish-list targets solved:** `InvS-box` `33/4/111/14` stops `+1` gate above `(c)` (`<=110@14`). `MixColumns` `GD=3` held at `97@3` (`Root LP = 92.00`) vs `(e)` (`<=93@3`), `InvMixColumns` `GD<=5` held at `118@5` vs `(f)` (`<=105@5`), and `(a)` `A<=27`, `(b)` `G<=100`, `(d)` `MixColumns<=86` remain open. Total-gate bars (`S-box 103@29`, `InvS-box 105@27`), `A=28` (`124@27`/`126@27`), `AD=3, A<=34` (`A=35`), and `InvMixColumns` `GD=5..9, >=12` were not improved.
2. **`NOT`-gate model boundary:** `InvMixColumns` `92@10` uses pure `{XOR}`. `33/4/111/14` and `35/4/129/13` improve both zero-`NOT` and `NOT`-permitted bars (`123@14`/`121@14`, `131@13`/`130@13`). At `GD=10`, `usnistgov/Circuits` lists `148@10` (`2` `NOT`s) and `159@10` (`3` `NOT`s), and `Joe-b-20` lists `141@11` (`2` `NOT`s): under `#NOT=0`, `152@10` and `155@10` lower minimum `InvS-box` depth from `GD=11` (`PR #1` `143@11`) to `GD=10`, while with unary `NOT`s `148@10` uses `4` fewer gates.
3. **`TIMEOUT_UNKNOWN` / `ITERATION_LIMIT` vs `UNSAT`:** Full-`Zone_Bot` `18..21`-helper `kissat 4.0.4` runs (`90..120s`), unconstrained Depth-12 cancellations outside 2-sum pools on `33/4/111/14`, `3/11` unconstrained 5-layer `34/4/111/14` `K=28` classes, and `29,180`-var `MixColumns` `GD=3` `CP-SAT` `G<=93` slices timed out and are not claimed `UNSAT`.

## Verify Locally (`< 0.3s`, Python 3 Standard Library)

```sh
python3 verify.py
python3 verify.py --corrupt   # mutates 1 gate in memory, prints FAIL, exits 1
```

[`verify.py`](./verify.py) (`sha256: 8cd6e40c4333ee55034766b67030374b33d0a3fd6d69a1be7f00c1eb3eea62c8`) derives FIPS 197 `SBox()`, `InvSBox()`, and `InvMixColumns` from $\mathbb{F}_2[x]/(x^8+x^4+x^3+x+1)$, verifies all `13` circuits in `results/`, and checks `T1..T6`. Full barrier logs live in [`results/00_nist_aes_gd10_and_barriers_certificate.json`](./results/00_nist_aes_gd10_and_barriers_certificate.json) (`sha256: 717e3701dc2a42b9966c099120b68c41b1633773141617d0cf8f97674554305d`).

## 13 Verified Circuits (`results/`, vs `2026-11-17` Baseline)

Compared against `457` repository files plus `18,938` forward and `14,324` inverse `kste` `88`-XOR circuits (full digests in [`SHA256SUMS`](./SHA256SUMS)):

| Circuit (`results/`, `sha256` prefix) | Map | `(A,AD,G,GD)` | `XOR/XNOR` | Delta vs `2026-11-17` Baseline |
| :--- | :---: | :---: | :---: | :--- |
| `aes-invmixcols-xor92-depth10.circ.txt` (`4e19fc9a8d57`) | `invmix` | `(0,0,92,10)` | `92/0` | `-1` XOR vs `93@10`; dominates `92@11` |
| `aes-invmixcols-xor92-depth10-alt.circ.txt` (`b3bc80eef371`) | `invmix` | `(0,0,92,10)` | `92/0` | Non-isomorphic companion (`symdiff=40`) |
| `aes-invsbox-a57-ad4-g152-gd10-xx95-25.circ.txt` (`3cea2983de35`) | `invsbox` | `(57,4,152,10)` | `70/25` | `-1` depth zero-`NOT` (`11->10`; prior `143@11`) |
| `aes-invsbox-a56-ad4-g155-gd10-xx99-26.circ.txt` (`c83ba275b29d`) | `invsbox` | `(56,4,155,10)` | `73/26` | `GD=10` companion (`-1` AND vs `152@10`) |
| `aes-invsbox-a33-ad4-g111-gd14-xx78-39.circ.txt` (`aa18325ecb46`) | `invsbox` | `(33,4,111,14)` | `39/39` | `-12g` vs `33/4/123/14` (`-10g` vs `121@14`) |
| `aes-invsbox-a34-ad4-g111-gd14-xx77-41.circ.txt` (`7dad433aafaf`) | `invsbox` | `(34,4,111,14)` | `36/41` | `7`-AND-middle companion (for `T5..T8`) |
| `aes-invsbox-a33-ad4-g109-gd15-xx76-36.circ.txt` (`71c604e3f0f3`) | `invsbox` | `(33,4,109,15)` | `40/36` | `-4g` vs `113@15`; `-2` depth vs `109@17` |
| `aes-invsbox-a35-ad4-g129-gd13-xx94-42.circ.txt` (`0a0d9bcc0073`) | `invsbox` | `(35,4,129,13)` | `52/42` | `-2g` vs `131@13` (`-1g` vs `130@13`) |
| `aes-sbox-a37-ad4-g119-gd14-xx82-33.circ.txt` (`3380e6da4f6a`) | `sbox` | `(37,4,119,14)` | `49/33` | `-2g` vs `Joe-b-20` & NIST `121@14` |
| `aes-invsbox-a32-ad5-g116-gd16-xx84-46.circ.txt` (`92b64b24cef6`) | `invsbox` | `(32,5,116,16)` | `38/46` | `-6g` at `A<=32, GD<=16` (`122->116`) |
| `aes-invsbox-a32-ad5-g114-gd19-xx82-17.circ.txt` (`7cb05a3d5132`) | `invsbox` | `(32,5,114,19)` | `65/17` | `-4g` at `A<=32, GD<=19` (`118->114`) |
| `aes-invsbox-a28-ad4-g143-gd16-xx115-59.circ.txt` (`44eb1bf275f5`) | `invsbox` | `(28,4,143,16)` | `56/59` | `-7g` at `A=28, AD=4, GD<=16` (`-1` `NOT`) |
| `aes-invsbox-a28-ad4-g134-gd19-xx106-46.circ.txt` (`e9faba1333a2`) | `invsbox` | `(28,4,134,19)` | `60/46` | `-1g` at `A=28, AD=4, GD<=19` (`-1` `NOT`) |

Headline full `SHA-256` digests: `92@10` `4e19fc9a8d5760e80e94a6c33b1576e00d18eac15ef1f2865cd982e019138e44`; `92@10-alt` `b3bc80eef37100bd092e9b3e01df7f53ddaadb8a476944bd4f4d5bd638ce8ae0`; `152@10` `3cea2983de3590acc3d5755055f28e8f74306d1101ab9b18a598c451aad0fed6`; `155@10` `c83ba275b29dddeb4b435b3a3c6a1e41fd51d93ab3023a62fe70e699de0629b6`; `33/4/111/14` `aa18325ecb4675691d77c177623191086acf36ba935d78541ce14afff788633e`; `33/4/109/15` `71c604e3f0f3b4c4bfb2c0d11dcc18ba14f1cececb193febb29c1cbf1e1217ab`; `35/4/129/13` `0a0d9bcc0073d04c4a6369e44db22360a5583502cf02f364b94b3046621107a1`; `37/4/119/14` `3380e6da4f6a7dc3886d6cdecd51b996d0552b28911e8d718e91a32875d61df3`.

## Sub-Block Bounds (`T1..T11`) & Linear Barriers (`B1..B5`)

Full machine-readable certificates live in [`results/00_nist_aes_gd10_and_barriers_certificate.json`](./results/00_nist_aes_gd10_and_barriers_certificate.json):

- **`T1..T4`, `T6`:** Depth-free minima are `18` (`invsbox-105`), `18` (`invsbox-126`), `19` (`sbox-124`), and `27` (`152@10` feeder, rank `37/37`); `0/2,040` `GF(2^8)` conjugates hit `Zone_Top<=17` (`T6`). Enumerating `16,208,265` `D<=3` zero-`NOT` functions shows `S-box` hits `2/15` $z^{17}$ norm masks (`rank 2<4`) vs `8/15` (`rank 4/4`) for `InvS-box`.
- **`T5a..T5c`, `T7..T11`:** On `34/4/111/14`, `GD=5..10`/`4..10` middle minima are `20`/`26` (`T5a/b`), `t58@GD<=9` is `UNSAT` (`T5c`), and `0/72` `GL(4,2)` stabilizers pass at `K<=22` (`T8-GL4`). `HiGHS` proves `Top-2` & 2-sum cuts optimal on `34/4/111/14` (`T7`), `A=33` `112@14` (`T9`), and both canonical `33/4/111/14` `Zone_Bot` classes (`T10`, `Zone_Top>=19`). `0` zero-net-cost unary-`NOT` rewrites keep `GD<=14` (`y5` depth `15`, `T11`); `MixColumns` `GD=3` root LP is `92.00` (`T11`).
- **`B1..B5`:** Byte-rotational symmetry floors at `143@5`/`106@3` (`B1`); $M\oplus M^{-1}$ pays `+32g` (`156@5`, `B2`); `HiGHS` proves all `10` frontier Top-2 prefixes optimal (`B3`); all `14,324` `kste` `88`-XOR circuits have `GD>=16` (`B4`); `186.75M` `MixColumns` ILS steps and `51.12M` `InvMixColumns` proposals held outside `92@10` (`B5`).

## Credits

Luis Brandao & Rene Peralta ([`usnistgov/Circuits`](https://github.com/usnistgov/Circuits) `3d807741`/`21f076fa`, [NIST CSRC](https://csrc.nist.gov/Projects/circuit-complexity/list-of-circuits)); Renaud Dubois / ZKNoxHQ (`PR #1`), `Joe-b-20`, Milad Nasr, Joan Boyar & Rene Peralta, `Swapnil-jain`, Stefan Kolbl (`kste`), Jeremy Jean (`ePrint 2026/1481`), `chengxuandi`, `umizame`, `NicolasMasselot`. Package by `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
