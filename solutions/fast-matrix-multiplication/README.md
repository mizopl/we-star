# Fast Matrix Multiplication (`ZT` / `Z` Rank Schemes & Addition-Reduced SLPs)

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Obsidian vault constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

Machine-verified Fast Matrix Multiplication (`FMM`) schemes and addition-reduced straight-line programs (`SLPs`). Ternary rank upgrades were **merged upstream in [`solven-eu/matmulcatalog#21`](https://github.com/solven-eu/matmulcatalog/pull/21)** (with earlier formats in `dronperminov/FastMatrixMultiplication` commit `b4f756b`).

## Limitations

- **Upper bounds only:** All rank and addition counts are constructive upper bounds for specific small matrix shapes $\langle m, n, p \rangle$; no rank or additive optimality and no asymptotic exponent $\omega$ improvement are claimed.
- **No bundled Python verifier in this folder:** This directory ships JSON factorizations (`zt_rank_schemes/*.json`), reduced SLP JSONs (`slp_addition_reduced/*_ZT_reduced.json`), metadata (`status.json`, `*/CERTIFICATE.json`), and the C++17 reducer source.

## 1. Eleven (`10` Ternary `ZT` + `1` Integer `Z`) Rank Schemes (`zt_rank_schemes/`)

Ternary (`ZT`) schemes use coefficients in $\{-1, 0, +1\}$. Machine-readable index: [`status.json`](./status.json).

| Shape $\langle m, n, p \rangle$ | Ring | New | Prior `ZT` | $\Delta$ | File (`zt_rank_schemes/`) |
| :--- | :---: | :---: | :---: | :---: | :--- |
| $\langle 6, 12, 14 \rangle$ | `ZT` | `654` | `666` | `-12` | [`6x12x14_m654_ZT.json`](zt_rank_schemes/6x12x14_m654_ZT.json) |
| $\langle 9, 10, 13 \rangle$ | `ZT` | `763` | `771` | `-8` | [`9x10x13_m763_ZT.json`](zt_rank_schemes/9x10x13_m763_ZT.json) |
| $\langle 9, 10, 16 \rangle$ | `ZT` | `920` | `924` | `-4` | [`9x10x16_m920_ZT.json`](zt_rank_schemes/9x10x16_m920_ZT.json) |
| $\langle 9, 12, 14 \rangle$ | `ZT` | `954` | `960` | `-6` | [`9x12x14_m954_ZT.json`](zt_rank_schemes/9x12x14_m954_ZT.json) |
| $\langle 10, 15, 15 \rangle$ | `ZT` | `1389` | `1395` | `-6` | [`10x15x15_m1389_ZT.json`](zt_rank_schemes/10x15x15_m1389_ZT.json) |
| $\langle 10, 15, 16 \rangle$ | `ZT` | `1484` | `1488` | `-4` | [`10x15x16_m1484_ZT.json`](zt_rank_schemes/10x15x16_m1484_ZT.json) |
| $\langle 11, 15, 16 \rangle$ | `ZT` | `1629` | `1641` | `-12` | [`11x15x16_m1629_ZT.json`](zt_rank_schemes/11x15x16_m1629_ZT.json) |
| $\langle 12, 13, 16 \rangle$ | `ZT` | `1546` | `1548` | `-2` | [`12x13x16_m1546_ZT.json`](zt_rank_schemes/12x13x16_m1546_ZT.json) |
| $\langle 12, 15, 15 \rangle$ | `ZT` | `1640` | `1650` | `-10` | [`12x15x15_m1640_ZT.json`](zt_rank_schemes/12x15x15_m1640_ZT.json) |
| $\langle 14, 15, 15 \rangle$ | `ZT` | `1894` | `1905` | `-11` | [`14x15x15_m1894_ZT.json`](zt_rank_schemes/14x15x15_m1894_ZT.json) |
| $\langle 12, 13, 16 \rangle$ | `Z` | `1541` | `1544` (`serend.`) | `-3` | [`12x13x16_m1541_Z.json`](zt_rank_schemes/12x13x16_m1541_Z.json) |

## 2. Addition-Reduced SLPs (`slp_addition_reduced/`)

`48` reduced ternary SLPs (`*_ZT_reduced.json`), [`CERTIFICATE.json`](slp_addition_reduced/CERTIFICATE.json), and the C++17 primal-dual Tellegen ($W^T$) reducer [`clss_cl1_tellegen_reducer.cpp`](slp_addition_reduced/clss_cl1_tellegen_reducer.cpp):
- `3x3x7_m49_cr167_cn404_ZT_reduced.json` (rank `49`, reduced `167`, naive `404`)
- `3x5x6_m68_cr245_cn494_ZT_reduced.json` (rank `68`, reduced `245`, naive `494`; first `ZT` at rank `68`)
- `3x5x7_m79_cr294_cn520_ZT_reduced.json` (rank `79`, reduced `294`, naive `520`)
- `5x6x6_m130_cr492_cn1697_ZT_reduced.json` (rank `130`, reduced `492`, naive `1697`)

## Inspecting Schemes & Building the Reducer

- `status.json` indexes shapes, ranks, and exponents; `zt_rank_schemes/*.json` store $(U, V, W)$ factors; `slp_addition_reduced/*_ZT_reduced.json` store `n`, `m`, `ring`, `complexity` (`naive`/`reduced`), and gate lists (`u_fresh`, `v_fresh`, `w_fresh`).
- Build and run the C++17 reducer on plain-text `(n1 n2 n3 rank U V W)` files (`EXPORT_GATES_DIR` writes `<stem>.gates.json`):
  ```sh
  g++ -O3 -std=c++17 -pthread slp_addition_reduced/clss_cl1_tellegen_reducer.cpp -o tellegen_reducer
  ./tellegen_reducer 240 path/to/scheme.txt
  ```
