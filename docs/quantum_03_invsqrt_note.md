# Quantum Fixed-Point Inverse Square Root Circuit (`03_invsqrt`)

Summary extracted from the October 2026 historical campaign log ([`docs/01_OUR_JOURNEY_AND_RESULTS.md`](./01_OUR_JOURNEY_AND_RESULTS.md)) for reference from [`CAMPAIGN_INDEX.md`](./CAMPAIGN_INDEX.md).

## Scope and Limitations

- **Target:** Fault-tolerant quantum circuit compilation of fixed-point inverse square root (`03_invsqrt`), optimizing the qubit-by-Toffoli product $Q \times T$ subject to worst-case output fidelity $> 0.80$ across all `3,133,452` valid fixed-point inputs $x$.
- **Archival note:** This note records the circuit resource counts from the October 2026 compilation rounds; no standalone verification package is bundled in `solutions/` for this early target.

## Progression Summary

| Round | Key Structural Change | Qubits (`Q`) | Toffolis (`T`) | Relative vs. Baseline (`235 Q`, `8,842 T`) |
| :--- | :--- | ---: | ---: | :--- |
| Baseline | Reference implementation | `235` | `8,842` | `1.00x` |
| Round `v12` | In-place aliasing of polynomial coefficients `A2\|A3` inside dead `A0 = y1[:29]` bits + transition QROM + shared ancilla pool for `y1[29:39]` | `114` | `4,006` | `-51.5% Q`, `-54.7% T` |
| Round `v13` | Per-interval discrete minimax table coordinate descent (`B=7, W=[27,22,17,10], DK=[15,13,8], kp=2`), worst-case fidelity `0.8256 > 0.80` | `111` | `3,944` | `-52.8% Q`, `-55.4% T` |
| Round `v14` | Smallest-row-first commutative subtraction reordering (`A2 -> A1 -> A0`) paired with exact per-row borrow-horizon truncation measured exhaustively over all `3,133,452` inputs | **`103`** | **`3,396`** | **`-56.2% Q`, `-61.6% T`** (`5.940x` raw $Q \times T$ ratio vs. baseline; `2,077,870 -> 349,788`) |
