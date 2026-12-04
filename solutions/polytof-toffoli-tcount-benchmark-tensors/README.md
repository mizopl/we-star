# `polytof-toffoli-tcount-benchmark-tensors`: Full Audit of `ZIB-IOL/polytof` `data/paper/` & 4 Repaired Waring Schemes

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Repository file constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

Independent re-verification audit of all `185` decomposition files in [`ZIB-IOL/polytof`](https://github.com/ZIB-IOL/polytof) `data/paper/` at pinned commit `0dcac107d15adc34dc646242d222f21ae7d32699` (committed `2026-10-12`; `docs/tensors.md` fetched `2026-10-25T18:37:15Z`, `8,777` bytes, `sha256: f83839d0589888d75fb0ac357f8e251bc3f743d5c1749757cb51beec26676dc3`), together with `4` repaired Waring decompositions matching `docs/tensors.md`. All counts are indexed in [`object/p3_audit_certificate.json`](./object/p3_audit_certificate.json) (`sha256: 7162c3e8cd13709302daf1b50be19ecb1f1bf75e1aa78c6b5050e188e1a42757`).

## Limitations

- **Audit and repair only:** This package claims only the full re-verification audit of `data/paper/` and `4` repaired Waring schemes matching the ranks already reported in `docs/tensors.md`.
- **No new CP / Toffoli rank records:** No lower CP / Toffoli rank, new literature T-count record, or single-row optimality proof is claimed here.

## Check It Yourself (`~4.5s` After Checkout)

```sh
sh verify-it-yourself/run_checks.sh
```

The script clones `https://github.com/ZIB-IOL/polytof.git` at commit `0dcac107d15adc34dc646242d222f21ae7d32699` (unless `POLYTOF_DIR` is set), verifies the commit SHA and `docs/tensors.md` digest, audits all `185` files (`13,528` `cpd/topp` schemes across `74` single-row and `14` pool files, `9` `cpd/base` bilinear schemes, and `88` `waring` schemes under the full linear + quadratic + cubic phase-polynomial signature in both BCO and original bases), checks all `4` repaired `.npy` schemes in `object/waring/` and `object/p3_audit_certificate.json`, and prints `PASS`.

## Audit Summary (`ZIB-IOL/polytof` Commit `0dcac107`)

Because `docs/tensors.md` lists one `Waring`, `CP`, `n`, and `nnz` value per circuit row shared across its `08xx` and `01xx` variants (or `07xx` and `01xx` for multipliers), discrepancies are counted per listed variant file in `data/paper/`.

| `data/paper/` Subset | Files Audited | Total Stored Schemes | Valid Reconstruction | Matches `docs/tensors.md` | Discrepancies Found |
| :--- | ---: | ---: | ---: | ---: | :--- |
| `data/paper/transform/*.npy` | `88` | `88` basis matrices | `88 / 88` invertible over $\mathbb{F}_2$ | `86 / 88` match `n` | `2` dimension discrepancies (`0108` $n=42$ vs $46$; `0114` $n=11$ vs $12$) |
| `data/paper/cpd/topp/*.npy` (single-row) | `74` | `74` CP schemes | `74 / 74` (`100%`) | `74 / 74` | `0` |
| `data/paper/cpd/topp/*.npy` (multi-row pools) | `14` | `13,454` CP schemes (`13 x 1,000 + 454`) | `13,454 / 13,454` (`100%`) | `14 / 14` | `0` |
| `data/paper/cpd/base/*.npy` (`0525..0533`) | `9` | `9` bilinear CP schemes | `9 / 9` (`100%`) | `9 / 9` | `0` |
| `data/paper/waring/*.npy` (full signature) | `88` | `88` Waring schemes | `88 / 88` (`100%` lin, quad, cubic) | `83 / 88` | `5` Waring rank discrepancies (`0105`, `0108`, `0115`, `0728`, `0817`) |
| **Total `data/paper/` Decompositions** | **`185`** | **`13,537` CP + `88` Waring** | **`100%` valid** | **`97/97` CP, `83/88` Waring** | **`5` Waring rank + `2` dimension discrepancies** |

### Five Posted Waring Rank Discrepancies & Four Repaired Schemes (`object/waring/`)

| Tensor ID | Benchmark Circuit | Actual `n` (Table) | Orig / `BCO nnz` (Table) | Table `CP` | Table Waring | Posted `data/paper/waring/` (Rank) | Excess | Repaired File (Rank) | SHA-256 Digest |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- | ---: | :--- | :--- |
| `0105` | `CSLA MUX_3` (`01xx`) | `21` (`21`) | `61` / `8` (`38`) | `8` | `39` | `0105-00041.npy` (`41`) | `+2` | `object/waring/0105-00039.npy` (`39`) | `b0009293a2f77a19d23a1b913d2339c06dd65608657917b35f85f8840b7dcba5` |
| `0108` | `Ham15 (low)` (`01xx`) | `42` (`46`) | `891` / `17` (`1008`) | `17` | `73` | `0108-00077.npy` (`77`) | `+4` | `object/waring/0108-00073.npy` (`73`) | `5418608b809f3d09e636e33eebc48b3a2ad92bf7b0f88ecc0a54415f2df0ced8` |
| `0115` | `Mod Red_21` (`01xx`) | `28` (`28`) | `365` / `11` (`74`) | `11` | `51` | `0115-00055.npy` (`55`) | `+4` | `object/waring/0115-00051.npy` (`51`) | `86ca689e0bac48faa178cfef58e239e23db46f0c7521b25445d788d1987ba298` |
| `0817` | `QCLA Com_7` (`08xx`) | `42` (`42`) | `75` / `12` (`75`) | `12` | `59` | `0817-00063.npy` (`63`) | `+4` | `object/waring/0817-00059.npy` (`59`) | `a328bc20a19c46c7de77aa462348ab96f0678c136b249881959c08820dd9eeaa` |
| `0728` | $\mathrm{GF}(2^5)$ Mult (`07xx`) | `15` (`15`) | `36` / `36` (`36`) | `13` | `59` | `0728-00061.npy` (`61`) | `+2` | Posted `0128-00059.npy` reaches `59` via BCO | - |

`Orig nnz` counts nonzero cubic monomials ($i < j < k$) in `data/tensors/*.npy`; `BCO nnz` counts nonzero cubic monomials after applying `data/paper/transform/*.npy`, matching the reconstructed cubic part; `Table nnz` is the shared row value in `docs/tensors.md`. On each discrepant circuit, the counterpart variant file in `data/paper/waring/` (`0805-00039.npy`, `0808-00073.npy`, `0815-00051.npy`, `0117-00059.npy`, `0128-00059.npy`) already matched the table rank.

### Two Qubit-Dimension Discrepancies vs. `docs/tensors.md`

| Tensor ID | Benchmark Circuit | `docs/tensors.md` `n` | Actual `data/tensors/` `n` | Counterpart (`08xx`) `n` |
| :--- | :--- | ---: | ---: | ---: |
| `0108` | `Ham15 (low)` | `46` | `42` | `0808` has `n = 46` |
| `0114` | `Mod Mult_55` | `12` | `11` | `0814` has `n = 12` |

## Literature & Credits

- **Primary benchmark:** Kirill Khoruzhii, Patrick Gelss, and Sebastian Pokutta, [`ZIB-IOL/polytof`](https://github.com/ZIB-IOL/polytof) ([`arXiv:2602.15285`](https://arxiv.org/abs/2602.15285)).
- **Related literature:** Francisco J. R. Ruiz et al., AlphaTensor-Quantum ([`arXiv:2402.14396`](https://arxiv.org/abs/2402.14396)); Vivien Vandaele et al. (`arXiv:2405.00083`); Mazumder (`arXiv:2610.01024`).
- **Independent cross-check:** `@DmitrL-dev` (cross-verified all `185` files, `13,528` `cpd/topp` schemes, `9` `cpd/base` schemes, and the `4` repaired Waring matrices).
- **Package authors:** `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
