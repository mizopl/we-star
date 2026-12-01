/-
Copyright 2026 Contributors to formal-quantum-computation

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
-/
module

public import QuantumComputationDiscoveries.Primitives.THCFactorization.Solution.Arithmetic

/-!
# Jordan–Wigner Fermionic Algebra, `0`-`T` `FSWAP` Bridge, Phase-Gradient Givens, & THC Centering

Clean-room algebraic and circuit-level verification of the fermionic SELECT layer:

1. Jordan–Wigner annihilation operator `jwOp` (definitionally identical to `jwAnnihilate`),
   exact ket action, CARs, and `1 - 2 a_j† a_j = Z_j`.
2. `0`-`T` Clifford `circuitFSWAP` (`SWAP ;;ᶜ CZ`), adjacent `FSWAP` conjugation of `jwOp`,
   and the `fswapDeinterleave` network mapping interleaved spin-orbital wires `2 * p + σ`
   onto contiguous spin blocks `σ * N + p`.
3. Exact 2-qubit Givens rotation `givens2QUnitary`, adjacent `jwOp` transformation,
   `N`-orbital Givens sweep conjugating `Z_{σN}` to `1 - 2 n_{givensLeaf, σ}`, and its
   phase-gradient `DynamicCircuit` realization using `2 * (b - 1)` Gidney additions (`0` `TOFF`).
4. Exact THC centering identity expanding `H_THC - offset • 1` into `c_{u_ℓ, σ}` and
   `c_{μ, σ} * c_{ν, τ}`, plus electron-sector conservation `[H_eff, P_η] = 0`.
-/

@[expose] public section

open Operator Matrix QProg HermitianMat
open scoped Matrix ComplexOrder MatrixOrder Circuit.Notation Real

namespace QuantumComputation.Specs.THC

/-! ## Section 1: Jordan–Wigner Operators & Canonical Anticommutation Relations -/

section JordanWigner

/-- Jordan–Wigner annihilation operator (definitionally equal to `Specs.jwAnnihilate`). -/
noncomputable def jwOp (k : ℕ) (j : Fin k) : Operator (2 ^ k) :=
  Matrix.diagonal (fun i ↦ (-1 : ℂ) ^ ∑ q ∈ Finset.univ.filter (· < j), (basisBits k i q).val) *
    (QRegister.singleton j).embedMatrix (Matrix.single (0 : Fin 2) (1 : Fin 2) 1)

/-- Spin-orbital wire `2 * p + σ` (definitionally equal to `Specs.spinOrbital`). -/
def spinWire (N : ℕ) (p : Fin N) (σ : Fin 2) : Fin (2 * N) :=
  ⟨2 * p.val + σ.val, by omega⟩

/-- Orbital number operator (definitionally equal to `Specs.orbitalNumberOp`). -/
noncomputable def orbNumOp (N : ℕ) (χ : Fin N → ℝ) (σ : Fin 2) : Operator (2 ^ (2 * N)) :=
  let b := ∑ p : Fin N, (χ p : ℂ) • jwOp (2 * N) (spinWire N p σ)
  bᴴ * b

/-- Reflection operator `c_{χ, σ} = 1 - 2 • n_{χ, σ}`. -/
noncomputable def orbReflOp (N : ℕ) (χ : Fin N → ℝ) (σ : Fin 2) : Operator (2 ^ (2 * N)) :=
  1 - (2 : ℂ) • orbNumOp N χ σ

/-- Givens leaf vector (definitionally equal to `Specs.givensLeaf`). -/
noncomputable def givensVec {N : ℕ} (b : ℕ) (k : Fin N → ℤ) : Fin N → ℝ :=
  let θ := fun p ↦ 2 * π * k p / 2 ^ b
  fun p ↦ (∏ q ∈ Finset.univ.filter (· < p), Real.sin (2 * θ q)) *
    if p.val + 1 = N then 1 else Real.cos (2 * θ p)

/-- JW parity sign `(-1)^(∑_{q < j} β q)` on bit assignment `β`. -/
def jwParity {k : ℕ} (j : Fin k) (β : BitAssignment k) : ℂ :=
  (-1 : ℂ) ^ ∑ q ∈ Finset.univ.filter (· < j), (β q).val

theorem jwParity_mul_self {k : ℕ} (j : Fin k) (β : BitAssignment k) :
    jwParity j β * jwParity j β = 1 := by
  unfold jwParity
  rw [← pow_add, ← two_mul, pow_mul]
  norm_num

theorem jwParity_update_of_ge {k : ℕ} {j p : Fin k} (hge : j ≤ p) (β : BitAssignment k)
    (b : ZMod 2) :
    jwParity j (Function.update β p b) = jwParity j β := by
  unfold jwParity
  congr 1
  apply Finset.sum_congr rfl
  intro q hq
  simp only [Finset.mem_filter, Finset.mem_univ, true_and] at hq
  have hne : q ≠ p := ne_of_lt (lt_of_lt_of_le hq hge)
  rw [Function.update_of_ne hne]

theorem jwParity_update_of_lt {k : ℕ} {j p : Fin k} (hlt : p < j) (β : BitAssignment k)
    (b : ZMod 2) :
    jwParity j (Function.update β p b) =
      bitSign (β p + b) * jwParity j β := by
  unfold jwParity
  have hp : p ∈ Finset.univ.filter (· < j) := by simp [hlt]
  rw [← Finset.add_sum_erase _ _ hp, ← Finset.add_sum_erase _ _ hp]
  have hrest : ∑ q ∈ (Finset.univ.filter (· < j)).erase p, (Function.update β p b q).val =
      ∑ q ∈ (Finset.univ.filter (· < j)).erase p, (β q).val := by
    apply Finset.sum_congr rfl
    intro q hq
    rw [Function.update_of_ne (Finset.ne_of_mem_erase hq)]
  rw [hrest, Function.update_self, pow_add, pow_add]
  have hbit : ((-1 : ℂ) ^ b.val) = bitSign (β p + b) * ((-1 : ℂ) ^ (β p).val) := by
    rcases bit_cases (β p) with h1 | h1 <;> rcases bit_cases b with h2 | h2 <;>
      simp [h1, h2, bitSign, ZMod.val_one]
  rw [hbit, mul_assoc]

theorem jwOp_mulVec_ket (k : ℕ) (j : Fin k) (β : BitAssignment k) :
    jwOp k j *ᵥ ket β =
      if β j = 1 then jwParity j β • ket (Function.update β j 0) else 0 := by
  unfold jwOp
  rw [← Matrix.mulVec_mulVec, singleton_embedMatrix_mulVec_ket]
  rcases bit_cases (β j) with hb | hb
  · simp [hb]
  · simp only [hb, one_ne_zero, ↓reduceIte, Matrix.single_apply, Fin.zero_ne_one, zero_smul,
      add_zero, one_smul, and_self, false_and]
    funext i
    rw [ket, basisState, Matrix.mulVec_diagonal]
    simp only [Pi.smul_apply, smul_eq_mul, Pi.single_apply]
    by_cases hi : i = (basisBits k).symm (Function.update β j 0)
    · subst hi
      simp only [Equiv.apply_symm_apply, ↓reduceIte, mul_one]
      exact jwParity_update_of_ge le_rfl β 0
    · simp [hi]

theorem jwOp_dag_mulVec_ket (k : ℕ) (j : Fin k) (β : BitAssignment k) :
    (jwOp k j)ᴴ *ᵥ ket β =
      if β j = 0 then jwParity j β • ket (Function.update β j 1) else 0 := by
  have hdag : (jwOp k j)ᴴ =
      (QRegister.singleton j).embedMatrix (Matrix.single (1 : Fin 2) (0 : Fin 2) 1) *
        Matrix.diagonal (fun i ↦ (-1 : ℂ) ^ ∑ q ∈ Finset.univ.filter (· < j),
          (basisBits k i q).val) := by
    unfold jwOp
    rw [conjTranspose_mul, ← QRegister.embedMatrix_conjTranspose, Matrix.diagonal_conjTranspose]
    congr 1
    · ext a b; simp [Matrix.single_apply]
    · ext a b; simp [Matrix.diagonal_apply]
  rw [hdag, ← Matrix.mulVec_mulVec]
  have hdiag : Matrix.diagonal (fun i ↦ (-1 : ℂ) ^ ∑ q ∈ Finset.univ.filter (· < j),
    (basisBits k i q).val)
      *ᵥ ket β = jwParity j β • ket β := by
    funext i
    rw [ket, basisState, Matrix.mulVec_diagonal]
    simp only [Pi.smul_apply, smul_eq_mul, Pi.single_apply]
    by_cases hi : i = (basisBits k).symm β
    · subst hi; simp [jwParity]
    · simp [hi]
  rw [hdiag, Matrix.mulVec_smul, singleton_embedMatrix_mulVec_ket]
  rcases bit_cases (β j) with hb | hb
  · simp [hb]
  · simp [hb]

theorem jwOp_dag_mul_self (k : ℕ) (j : Fin k) :
    (1 : Operator (2 ^ k)) - (2 : ℂ) • ((jwOp k j)ᴴ * jwOp k j) = (Circuit.Z j).eval.1 := by
  apply matrix_ext_ket
  intro β
  simp only [Matrix.sub_mulVec, Matrix.one_mulVec, Matrix.smul_mulVec, ← Matrix.mulVec_mulVec,
    jwOp_mulVec_ket, ket_Z]
  rcases bit_cases (β j) with hb | hb
  · simp [hb, bitSign]
  · simp only [hb, ↓reduceIte, Matrix.mulVec_smul, jwOp_dag_mulVec_ket, Function.update_self,
      Function.update_idem, jwParity_update_of_ge le_rfl, smul_smul, jwParity_mul_self, one_smul]
    have e : Function.update β j 1 = β := by
      have := Function.update_eq_self j β; rwa [hb] at this
    rw [e]
    simp only [bitSign, one_ne_zero, ↓reduceIte]
    funext i; simp; ring

theorem jwOp_anticomm (k : ℕ) (j l : Fin k) :
    jwOp k j * jwOp k l + jwOp k l * jwOp k j = 0 := by
  apply matrix_ext_ket
  intro β
  simp only [Matrix.add_mulVec, ← Matrix.mulVec_mulVec, Matrix.zero_mulVec, jwOp_mulVec_ket]
  rcases lt_trichotomy j l with hjl | rfl | hlj
  · have hne : j ≠ l := ne_of_lt hjl
    rcases bit_cases (β j) with hj | hj <;> rcases bit_cases (β l) with hl | hl
    · simp [hj, hl]
    · simp [hj, hl, hne, jwOp_mulVec_ket, Matrix.mulVec_smul, Function.update_of_ne]
    · simp [hj, hl, hne.symm, jwOp_mulVec_ket, Matrix.mulVec_smul, Function.update_of_ne]
    · simp only [hj, hl, Function.update_of_ne hne, Function.update_of_ne hne.symm,
        ↓reduceIte, jwOp_mulVec_ket, Matrix.mulVec_smul]
      rw [jwParity_update_of_ge (le_of_lt hjl), jwParity_update_of_lt hjl,
        Function.update_comm hne, hj, add_zero]
      simp only [bitSign, one_ne_zero, ↓reduceIte, smul_smul]
      funext i; simp; ring
  · rcases bit_cases (β j) with hj | hj <;> simp [hj, jwOp_mulVec_ket, Matrix.mulVec_smul]
  · have hne : l ≠ j := ne_of_lt hlj
    rcases bit_cases (β j) with hj | hj <;> rcases bit_cases (β l) with hl | hl
    · simp [hj, hl]
    · simp [hj, hl, hne.symm, jwOp_mulVec_ket, Matrix.mulVec_smul, Function.update_of_ne]
    · simp [hj, hl, hne, jwOp_mulVec_ket, Matrix.mulVec_smul, Function.update_of_ne]
    · simp only [hj, hl, Function.update_of_ne hne, Function.update_of_ne hne.symm,
        ↓reduceIte, jwOp_mulVec_ket, Matrix.mulVec_smul]
      rw [jwParity_update_of_ge (le_of_lt hlj), jwParity_update_of_lt hlj,
        Function.update_comm hne, hl, add_zero]
      simp only [bitSign, one_ne_zero, ↓reduceIte, smul_smul]
      funext i; simp; ring

theorem jwOp_dag_anticomm (k : ℕ) (j l : Fin k) :
    (jwOp k j)ᴴ * jwOp k l + jwOp k l * (jwOp k j)ᴴ = if j = l then 1 else 0 := by
  apply matrix_ext_ket
  intro β
  simp only [Matrix.add_mulVec, ← Matrix.mulVec_mulVec, jwOp_mulVec_ket, jwOp_dag_mulVec_ket]
  rcases lt_trichotomy j l with hjl | rfl | hlj
  · have hne : j ≠ l := ne_of_lt hjl
    simp only [hne, ↓reduceIte, Matrix.zero_mulVec]
    rcases bit_cases (β j) with hj | hj <;> rcases bit_cases (β l) with hl | hl
    · simp [hj, hl, hne.symm, jwOp_mulVec_ket, Matrix.mulVec_smul, Function.update_of_ne]
    · simp only [hj, hl, Function.update_of_ne hne, Function.update_of_ne hne.symm,
        ↓reduceIte, jwOp_mulVec_ket, jwOp_dag_mulVec_ket, Matrix.mulVec_smul]
      rw [jwParity_update_of_ge (le_of_lt hjl), jwParity_update_of_lt hjl,
        Function.update_comm hne, hj, zero_add]
      simp only [bitSign, one_ne_zero, ↓reduceIte, smul_smul]
      funext i; simp; ring
    · simp [hj, hl]
    · simp [hj, hl, hne, jwOp_dag_mulVec_ket, Matrix.mulVec_smul, Function.update_of_ne]
  · simp only [↓reduceIte, Matrix.one_mulVec]
    rcases bit_cases (β j) with hj | hj
    · simp only [hj, zero_ne_one, ↓reduceIte, Matrix.mulVec_zero, zero_add, Matrix.mulVec_smul,
        jwOp_mulVec_ket, Function.update_self, Function.update_idem, jwParity_update_of_ge le_rfl,
        smul_smul, jwParity_mul_self, one_smul]
      have e : Function.update β j 0 = β := by have := Function.update_eq_self j β; rwa [hj] at this
      rw [e]
    · simp only [hj, one_ne_zero, ↓reduceIte, Matrix.mulVec_zero, add_zero, Matrix.mulVec_smul,
        jwOp_dag_mulVec_ket, Function.update_self, Function.update_idem,
        jwParity_update_of_ge le_rfl, smul_smul, jwParity_mul_self, one_smul]
      have e : Function.update β j 1 = β := by have := Function.update_eq_self j β; rwa [hj] at this
      rw [e]
  · have hne : j ≠ l := ne_of_gt hlj
    simp only [hne, ↓reduceIte, Matrix.zero_mulVec]
    rcases bit_cases (β j) with hj | hj <;> rcases bit_cases (β l) with hl | hl
    · simp [hj, hl, hne.symm, jwOp_mulVec_ket, Matrix.mulVec_smul, Function.update_of_ne]
    · simp only [hj, hl, Function.update_of_ne hne, Function.update_of_ne hne.symm,
        ↓reduceIte, jwOp_mulVec_ket, jwOp_dag_mulVec_ket, Matrix.mulVec_smul]
      rw [jwParity_update_of_ge (le_of_lt hlj), jwParity_update_of_lt hlj,
        Function.update_comm hne, hl, add_zero]
      simp only [bitSign, one_ne_zero, ↓reduceIte, smul_smul]
      funext i; simp; ring
    · simp [hj, hl]
    · simp [hj, hl, hne, jwOp_dag_mulVec_ket, Matrix.mulVec_smul, Function.update_of_ne]

/-- Any quadratic fermionic operator `a_j† * a_l` preserves total Hamming weight `η`. -/
theorem jwOp_dag_mul_comm_sector (k η : ℕ) (j l : Fin k) :
    let P := Matrix.diagonal (fun i : Fin (2 ^ k) ↦
      if ∑ q : Fin k, (basisBits k i q).val = η then (1 : ℂ) else 0)
    ((jwOp k j)ᴴ * jwOp k l) * P = P * ((jwOp k j)ᴴ * jwOp k l) := by
  intro P
  have hP_ket (β : BitAssignment k) :
      P *ᵥ ket β = if ∑ q : Fin k, (β q).val = η then ket β else 0 := by
    funext i
    unfold P ket basisState
    rw [Matrix.mulVec_diagonal]
    simp only [Pi.single_apply]
    by_cases hi : i = (basisBits k).symm β
    · subst hi
      simp only [Equiv.apply_symm_apply, ↓reduceIte, mul_one]
      by_cases h : ∑ q : Fin k, (β q).val = η <;> simp [h]
    · by_cases h : ∑ q : Fin k, (β q).val = η <;> simp [hi, h]
  apply matrix_ext_ket
  intro β
  simp only [← Matrix.mulVec_mulVec, hP_ket, jwOp_mulVec_ket]
  by_cases hη : ∑ q : Fin k, (β q).val = η
  · simp only [hη, ↓reduceIte]
    rcases bit_cases (β l) with hl | hl
    · simp [hl, jwOp_mulVec_ket, Matrix.mulVec_zero]
    · simp only [hl, ↓reduceIte, Matrix.mulVec_smul, jwOp_dag_mulVec_ket]
      by_cases hj : Function.update β l 0 j = 0
      · simp only [hj, ↓reduceIte, Matrix.mulVec_smul, hP_ket]
        have hsum : ∑ q : Fin k, (Function.update (Function.update β l 0) j 1 q).val = η := by
          by_cases hjl : j = l
          · subst hjl
            have e : Function.update (Function.update β j 0) j 1 = β := by
              rw [Function.update_idem]
              have := Function.update_eq_self j β; rwa [hl] at this
            rw [e, hη]
          · have hbj : β j = 0 := by rwa [Function.update_of_ne hjl] at hj
            have h1 : ∑ q : Fin k, (Function.update (Function.update β l 0) j 1 q).val + (β j).val =
                ∑ q : Fin k, (Function.update β l 0 q).val + (1 : ZMod 2).val := by
              rw [← Finset.add_sum_erase _ _ (Finset.mem_univ j),
                ← Finset.add_sum_erase _ _ (Finset.mem_univ j), Function.update_self]
              have hr : ∑ q ∈ Finset.univ.erase j,
                  (Function.update (Function.update β l 0) j 1 q).val =
                  ∑ q ∈ Finset.univ.erase j, (Function.update β l 0 q).val :=
                Finset.sum_congr rfl fun q hq ↦
                  by rw [Function.update_of_ne (Finset.ne_of_mem_erase hq)]
              rw [hr, Function.update_of_ne hjl]; ring
            have h2 : ∑ q : Fin k, (Function.update β l 0 q).val + (β l).val =
                ∑ q : Fin k, (β q).val + (0 : ZMod 2).val := by
              rw [← Finset.add_sum_erase _ _ (Finset.mem_univ l),
                ← Finset.add_sum_erase _ _ (Finset.mem_univ l), Function.update_self]
              have hr : ∑ q ∈ Finset.univ.erase l, (Function.update β l 0 q).val =
                  ∑ q ∈ Finset.univ.erase l, (β q).val :=
                Finset.sum_congr rfl fun q hq ↦
                  by rw [Function.update_of_ne (Finset.ne_of_mem_erase hq)]
              rw [hr]; ring
            rw [hbj] at h1; rw [hl] at h2
            simp only [ZMod.val_zero, ZMod.val_one] at h1 h2
            omega
        simp [hsum, jwOp_mulVec_ket, jwOp_dag_mulVec_ket,
          hl, hj, Matrix.mulVec_smul]
      · simp [hj, jwOp_mulVec_ket, jwOp_dag_mulVec_ket,
          hl, Matrix.mulVec_smul, Matrix.mulVec_zero, smul_zero]
  · simp only [hη, ↓reduceIte, Matrix.mulVec_zero]
    rcases bit_cases (β l) with hl | hl
    · simp [hl, Matrix.mulVec_zero]
    · simp only [hl, ↓reduceIte, Matrix.mulVec_smul, jwOp_dag_mulVec_ket]
      by_cases hj : Function.update β l 0 j = 0
      · simp only [hj, ↓reduceIte, Matrix.mulVec_smul, hP_ket]
        have hne : ∑ q : Fin k, (Function.update (Function.update β l 0) j 1 q).val ≠ η := by
          intro heq
          apply hη
          by_cases hjl : j = l
          · subst hjl
            have e : Function.update (Function.update β j 0) j 1 = β := by
              rw [Function.update_idem]
              have := Function.update_eq_self j β; rwa [hl] at this
            rwa [e] at heq
          · have hbj : β j = 0 := by rwa [Function.update_of_ne hjl] at hj
            have h1 : ∑ q : Fin k, (Function.update (Function.update β l 0) j 1 q).val + (β j).val =
                ∑ q : Fin k, (Function.update β l 0 q).val + (1 : ZMod 2).val := by
              rw [← Finset.add_sum_erase _ _ (Finset.mem_univ j),
                ← Finset.add_sum_erase _ _ (Finset.mem_univ j), Function.update_self]
              have hr : ∑ q ∈ Finset.univ.erase j,
                  (Function.update (Function.update β l 0) j 1 q).val =
                  ∑ q ∈ Finset.univ.erase j, (Function.update β l 0 q).val :=
                Finset.sum_congr rfl fun q hq ↦
                  by rw [Function.update_of_ne (Finset.ne_of_mem_erase hq)]
              rw [hr, Function.update_of_ne hjl]; ring
            have h2 : ∑ q : Fin k, (Function.update β l 0 q).val + (β l).val =
                ∑ q : Fin k, (β q).val + (0 : ZMod 2).val := by
              rw [← Finset.add_sum_erase _ _ (Finset.mem_univ l),
                ← Finset.add_sum_erase _ _ (Finset.mem_univ l), Function.update_self]
              have hr : ∑ q ∈ Finset.univ.erase l, (Function.update β l 0 q).val =
                  ∑ q ∈ Finset.univ.erase l, (β q).val :=
                Finset.sum_congr rfl fun q hq ↦
                  by rw [Function.update_of_ne (Finset.ne_of_mem_erase hq)]
              rw [hr]; ring
            rw [hbj] at h1; rw [hl] at h2
            simp only [ZMod.val_zero, ZMod.val_one] at h1 h2
            omega
        simp [hne, smul_zero]
      · simp [hj, Matrix.mulVec_zero, smul_zero]

end JordanWigner

/-! ## Section 2: `0`-`T` Clifford `FSWAP` Gate and Spin De-Interleaving Network -/

section FSwapBridge

/-- Fermionic SWAP gate `SWAP ;;ᶜ CZ` (`0` `T` gates, `0` `TOFF` gates, pure Clifford!). -/
def circuitFSWAP {n : ℕ} (a b : Wire n) (h : a ≠ b) : Circuit n :=
  Circuit.SWAP a b h ;;ᶜ circuitCZ a b h

@[simp]
theorem count_circuitFSWAP_t {n : ℕ} (a b : Wire n) (h : a ≠ b) :
    (circuitFSWAP a b h).count PrimitiveGate.T = 0 := by
  simp [circuitFSWAP]

@[simp]
theorem count_circuitFSWAP_toff {n : ℕ} (a b : Wire n) (h : a ≠ b) :
    (circuitFSWAP a b h).count PrimitiveGate.TOFF = 0 := by
  simp [circuitFSWAP]

theorem ket_circuitFSWAP {n : ℕ} (a b : Wire n) (h : a ≠ b) (β : BitAssignment n) :
    (circuitFSWAP a b h).eval.1 *ᵥ ket β =
      bitSign (β a * β b) • ket (Function.update (Function.update β a (β b)) b (β a)) := by
  rw [circuitFSWAP, eval_seq_mulVec, ket_SWAP, ket_circuitCZ]
  simp [h, mul_comm]

theorem circuitFSWAP_mul_self {n : ℕ} (a b : Wire n) (h : a ≠ b) :
    (circuitFSWAP a b h).eval * (circuitFSWAP a b h).eval = 1 := by
  apply unitary_ext_ket
  intro β
  simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
    ket_circuitFSWAP, Matrix.mulVec_smul, smul_smul, Function.update_self,
    Function.update_of_ne h, mul_comm (β b) (β a),
    bitSign_mul_self, one_smul]
  congr 1; funext w
  by_cases hwb : w = b
  · subst hwb; simp
  · by_cases hwa : w = a
    · subst hwa; simp [h]
    · simp [hwa, hwb]

theorem circuitFSWAP_conjTranspose {n : ℕ} (a b : Wire n) (h : a ≠ b) :
    (circuitFSWAP a b h).eval.1ᴴ = (circuitFSWAP a b h).eval.1 := by
  let U := (circuitFSWAP a b h).eval
  have hsq : U.1 * U.1 = 1 := congrArg Subtype.val (circuitFSWAP_mul_self a b h)
  have hunit : U.1ᴴ * U.1 = 1 := congrArg Subtype.val (Unitary.star_mul_self U)
  calc U.1ᴴ = U.1ᴴ * (U.1 * U.1) := by rw [hsq, Matrix.mul_one]
    _ = (U.1ᴴ * U.1) * U.1 := by rw [← Matrix.mul_assoc]
    _ = U.1 := by rw [hunit, Matrix.one_mul]

/-- Adjacent `FSWAP(j, j+1)` conjugates `jwOp k l` by swapping `j ↔ j+1` and fixing all other `l`.
-/
theorem fswap_conj_jwOp {k : ℕ} (j : Fin k) (hj : j.val + 1 < k) (l : Fin k) :
    let j1 : Fin k := ⟨j.val + 1, hj⟩
    have hne : j ≠ j1 := by intro h; have := congrArg Fin.val h; dsimp [j1] at this; omega
    let F := (circuitFSWAP j j1 hne).eval.1
    F * jwOp k l * F = jwOp k (Equiv.swap j j1 l) := by
  intro j1 hne F
  apply matrix_ext_ket
  intro β
  simp only [← Matrix.mulVec_mulVec, F, ket_circuitFSWAP, Matrix.mulVec_smul]
  let β' := Function.update (Function.update β j (β j1)) j1 (β j)
  have hβ'j : β' j = β j1 := by simp [β', hne]
  have hβ'j1 : β' j1 = β j := by simp [β']
  have hβ'o : ∀ q, q ≠ j → q ≠ j1 → β' q = β q := fun q h1 h2 ↦ by simp [β', h1, h2]
  change bitSign (β j * β j1) • ((circuitFSWAP j j1 hne).eval.1 *ᵥ (jwOp k l *ᵥ ket β')) = _
  by_cases hlj : l = j
  · rw [hlj]
    simp only [Equiv.swap_apply_left, jwOp_mulVec_ket, hβ'j]
    rcases bit_cases (β j1) with hb1 | hb1
    · simp [hb1]
    · simp only [hb1, ↓reduceIte, Matrix.mulVec_smul, ket_circuitFSWAP, smul_smul,
        Function.update_self, Function.update_of_ne hne.symm, hβ'j1, zero_mul, bitSign,
        ↓reduceIte, mul_one]
      have hp_eq : jwParity j β' = jwParity j β := by
        unfold jwParity
        congr 1; apply Finset.sum_congr rfl
        intro q hq
        simp only [Finset.mem_filter, Finset.mem_univ, true_and] at hq
        exact congrArg ZMod.val (hβ'o q (ne_of_lt hq)
          (ne_of_lt (lt_trans hq (show j < j1 by exact Nat.lt_succ_self _))))
      have hp1 : jwParity j1 β = bitSign (β j) * jwParity j β := by
        unfold jwParity
        have hflt : Finset.univ.filter (· < j1) = insert j (Finset.univ.filter (· < j)) := by
          ext q
          simp only [Finset.mem_filter, Finset.mem_univ, true_and, Finset.mem_insert,
            Fin.lt_def, Fin.ext_iff, j1]; omega
        rw [hflt, Finset.sum_insert (by simp), pow_add]
        congr 1
        rcases bit_cases (β j) with h | h <;> simp [h, bitSign, ZMod.val_one]
      rw [hp_eq, hp1]
      congr 1; apply congrArg ket; funext q
      by_cases hq1 : q = j1
      · rw [hq1]; simp
      · by_cases hqj : q = j
        · rw [hqj]; simp [hne]
        · simp [hq1, hqj, hβ'o q hqj hq1]
  · by_cases hlj1 : l = j1
    · rw [hlj1]
      simp only [Equiv.swap_apply_right, jwOp_mulVec_ket, hβ'j1]
      rcases bit_cases (β j) with hb0 | hb0
      · simp [hb0]
      · simp only [hb0, ↓reduceIte, Matrix.mulVec_smul, ket_circuitFSWAP, smul_smul,
          Function.update_self, Function.update_of_ne hne, hβ'j, mul_zero, bitSign,
          ↓reduceIte, one_mul, mul_one]
        have hp_eq : jwParity j1 β' = bitSign (β j1) * jwParity j β := by
          unfold jwParity
          have hflt : Finset.univ.filter (· < j1) = insert j (Finset.univ.filter (· < j)) := by
            ext q
            simp only [Finset.mem_filter, Finset.mem_univ, true_and, Finset.mem_insert,
              Fin.lt_def, Fin.ext_iff, j1]; omega
          rw [hflt, Finset.sum_insert (by simp), pow_add, hβ'j]
          have hr : ∑ q ∈ Finset.univ.filter (· < j), (β' q).val =
              ∑ q ∈ Finset.univ.filter (· < j), (β q).val :=
            Finset.sum_congr rfl fun q hq ↦ by
              simp only [Finset.mem_filter, Finset.mem_univ, true_and] at hq
              rw [hβ'o q (ne_of_lt hq) (ne_of_lt (lt_trans hq (show j <
                j1 by exact Nat.lt_succ_self _)))]
          rw [hr]
          congr 1
          rcases bit_cases (β j1) with h | h <;> simp [h, bitSign, ZMod.val_one]
        rw [hp_eq]
        congr 1
        · rcases bit_cases (β j1) with h | h <;> simp [h, bitSign]
        · apply congrArg ket; funext q
          by_cases hq1 : q = j1
          · rw [hq1]; simp [hne.symm]
          · by_cases hqj : q = j
            · rw [hqj]; simp [hne]
            · simp [hq1, hqj, hβ'o q hqj hq1]
    · simp only [Equiv.swap_apply_of_ne_of_ne hlj hlj1, jwOp_mulVec_ket, hβ'o l hlj hlj1]
      rcases bit_cases (β l) with hbl | hbl
      · simp [hbl]
      · simp only [hbl, ↓reduceIte, Matrix.mulVec_smul, ket_circuitFSWAP, smul_smul,
          Function.update_of_ne (Ne.symm hlj), Function.update_of_ne (Ne.symm hlj1), hβ'j, hβ'j1,
          mul_comm (β j1) (β j)]
        have hp_eq : jwParity l β' = jwParity l β := by
          unfold jwParity
          by_cases hlt : l < j
          · congr 1; apply Finset.sum_congr rfl
            intro q hq
            simp only [Finset.mem_filter, Finset.mem_univ, true_and] at hq
            exact congrArg ZMod.val (hβ'o q (ne_of_lt (lt_trans hq hlt))
              (ne_of_lt (lt_trans (lt_trans hq hlt) (show j < j1 by exact Nat.lt_succ_self _))))
          · have hj1l : j1 < l := by
              have h1 : j.val < l.val :=
                lt_of_le_of_ne (not_lt.mp hlt) (fun h ↦ hlj (Fin.ext h.symm))
              have h2 : j1.val ≠ l.val := fun h ↦ hlj1 (Fin.ext h.symm)
              have hj1v : j1.val = j.val + 1 := rfl
              change j.val + 1 < l.val; omega
            have hj_mem : j ∈ Finset.univ.filter (· < l) := by
              simp [lt_trans (show j < j1 by exact Nat.lt_succ_self _) hj1l]
            have hj1_mem : j1 ∈ (Finset.univ.filter (· < l)).erase j :=
              Finset.mem_erase.mpr ⟨hne.symm, by simp [hj1l]⟩
            congr 1
            rw [← Finset.add_sum_erase _ _ hj_mem, ← Finset.add_sum_erase _ _ hj1_mem,
              ← Finset.add_sum_erase _ _ hj_mem, ← Finset.add_sum_erase _ _ hj1_mem,
              hβ'j, hβ'j1]
            have hr : ∑ q ∈ ((Finset.univ.filter (· < l)).erase j).erase j1, (β' q).val =
                ∑ q ∈ ((Finset.univ.filter (· < l)).erase j).erase j1, (β q).val :=
              Finset.sum_congr rfl fun q hq ↦ by
                rw [hβ'o q (Finset.ne_of_mem_erase (Finset.mem_of_mem_erase hq))
                  (Finset.ne_of_mem_erase hq)]
            rw [hr, ← add_assoc, add_comm (β j1).val (β j).val, add_assoc]
        rw [hp_eq]
        congr 1
        · calc bitSign (β j * β j1) * (jwParity l β * bitSign (β j * β j1))
              = (bitSign (β j * β j1) * bitSign (β j * β j1)) * jwParity l β := by ring
            _ = jwParity l β := by rw [bitSign_mul_self, one_mul]
        · congr 1; funext q
          by_cases hql : q = l
          · subst hql; simp [hlj, hlj1]
          · by_cases hq1 : q = j1
            · subst hq1; simp [Ne.symm hlj1]
            · by_cases hqj : q = j
              · subst hqj; simp [hne, Ne.symm hlj]
              · simp [hql, hq1, hqj, hβ'o q hqj hq1]

/-- Adjacent bubble-swap pass moving wire `idx` left to wire `dst` (`dst ≤ idx < k`) using
pure `0`-`T` Clifford `FSWAP` gates. -/
def fswapBubbleLeft {k : ℕ} (dst : ℕ) : (idx : ℕ) → (h : idx < k) → Circuit k
  | 0, _ => .identity
  | m + 1, h =>
      if dst < m + 1 then
        circuitFSWAP ⟨m, by omega⟩ ⟨m + 1, h⟩
          (fun heq ↦ by have := congrArg Fin.val heq; simp at this) ;;ᶜ
          fswapBubbleLeft dst m (by omega)
      else .identity

@[simp]
theorem count_fswapBubbleLeft_t {k : ℕ} (dst idx : ℕ) (h : idx < k) :
    (fswapBubbleLeft dst idx h).count PrimitiveGate.T = 0 := by
  induction idx with
  | zero => simp [fswapBubbleLeft]
  | succ m ih =>
      unfold fswapBubbleLeft
      split_ifs
      · simp [ih]
      · simp

@[simp]
theorem count_fswapBubbleLeft_toff {k : ℕ} (dst idx : ℕ) (h : idx < k) :
    (fswapBubbleLeft dst idx h).count PrimitiveGate.TOFF = 0 := by
  induction idx with
  | zero => simp [fswapBubbleLeft]
  | succ m ih =>
      unfold fswapBubbleLeft
      split_ifs
      · simp [ih]
      · simp

/-- De-interleave `2 * N` Jordan–Wigner wires from interleaved `(2*p + σ)` to contiguous spin
blocks `(σ * N + p)` using `N*(N-1)/2` pure Clifford `FSWAP` gates (`0` `T`, `0` `TOFF`). -/
def fswapDeinterleaveAux (N : ℕ) : (m : ℕ) → (hm : m ≤ N) → Circuit (2 * N)
  | 0, _ => .identity
  | m + 1, hm =>
      fswapDeinterleaveAux N m (by omega) ;;ᶜ
        fswapBubbleLeft m (2 * m) (by omega)

/-- Clifford FSWAP network de-interleaving spin orbitals into contiguous spin blocks. -/
def fswapDeinterleave (N : ℕ) : Circuit (2 * N) :=
  fswapDeinterleaveAux N N le_rfl

@[simp]
theorem count_fswapDeinterleave_t (N : ℕ) :
    (fswapDeinterleave N).count PrimitiveGate.T = 0 := by
  have haux : ∀ m (hm : m ≤ N), (fswapDeinterleaveAux N m hm).count PrimitiveGate.T = 0 := by
    intro m
    induction m with
    | zero => intro _; rfl
    | succ m ih => intro hm; simp [fswapDeinterleaveAux, ih (by omega)]
  exact haux N le_rfl

@[simp]
theorem count_fswapDeinterleave_toff (N : ℕ) :
    (fswapDeinterleave N).count PrimitiveGate.TOFF = 0 := by
  have haux : ∀ m (hm : m ≤ N), (fswapDeinterleaveAux N m hm).count PrimitiveGate.TOFF = 0 := by
    intro m
    induction m with
    | zero => intro _; rfl
    | succ m ih => intro hm; simp [fswapDeinterleaveAux, ih (by omega)]
  exact haux N le_rfl

/-- Permutation induced on wire indices by `fswapBubbleLeft dst idx`: moves `idx` to `dst` and
shifts `[dst, idx)` right by `1`. -/
def bubbleLeftPerm {k : ℕ} (dst : ℕ) : (idx : ℕ) → (h : idx < k) → Equiv.Perm (Fin k)
  | 0, _ => Equiv.refl _
  | m + 1, h =>
      if dst < m + 1 then
        (Equiv.swap (⟨m, by omega⟩ : Fin k) ⟨m + 1, h⟩).trans
          (bubbleLeftPerm dst m (by omega))
      else Equiv.refl _

theorem fswapBubbleLeft_conj_jwOp {k : ℕ} (dst idx : ℕ) (h : idx < k) (l : Fin k) :
    (fswapBubbleLeft dst idx h).eval.1 * jwOp k l * (fswapBubbleLeft dst idx h).eval.1ᴴ =
      jwOp k (bubbleLeftPerm dst idx h l) := by
  induction idx generalizing l with
  | zero =>
      simp [fswapBubbleLeft, bubbleLeftPerm]
  | succ m ih =>
      unfold fswapBubbleLeft bubbleLeftPerm
      by_cases hlt : dst < m + 1
      · simp only [hlt, ↓reduceIte, Circuit.eval_seq, Submonoid.coe_mul, conjTranspose_mul,
          Equiv.trans_apply]
        have hne : (⟨m, by omega⟩ : Fin k) ≠ ⟨m + 1, h⟩ :=
          fun heq ↦ by have := congrArg Fin.val heq; simp at this
        have hstep :
            (circuitFSWAP ⟨m, by omega⟩ ⟨m + 1, h⟩ hne).eval.1 *
              jwOp k l *
            (circuitFSWAP ⟨m, by omega⟩ ⟨m + 1, h⟩ hne).eval.1ᴴ =
            jwOp k (Equiv.swap ⟨m, by omega⟩ ⟨m + 1, h⟩ l) := by
          rw [circuitFSWAP_conjTranspose]
          exact fswap_conj_jwOp ⟨m, by omega⟩ h l
        calc (fswapBubbleLeft dst m (by omega)).eval.1 *
              (circuitFSWAP ⟨m, by omega⟩ ⟨m + 1, h⟩ hne).eval.1 * jwOp k l *
              ((circuitFSWAP ⟨m, by omega⟩ ⟨m + 1, h⟩ hne).eval.1ᴴ *
                (fswapBubbleLeft dst m (by omega)).eval.1ᴴ)
            = (fswapBubbleLeft dst m (by omega)).eval.1 *
                ((circuitFSWAP ⟨m, by omega⟩ ⟨m + 1, h⟩ hne).eval.1 * jwOp k l *
                  (circuitFSWAP ⟨m, by omega⟩ ⟨m + 1, h⟩ hne).eval.1ᴴ) *
                (fswapBubbleLeft dst m (by omega)).eval.1ᴴ := by simp [Matrix.mul_assoc]
          _ = (fswapBubbleLeft dst m (by omega)).eval.1 *
                jwOp k (Equiv.swap ⟨m, by omega⟩ ⟨m + 1, h⟩ l) *
                (fswapBubbleLeft dst m (by omega)).eval.1ᴴ := by rw [hstep]
          _ = jwOp k (bubbleLeftPerm dst m (by omega)
                (Equiv.swap ⟨m, by omega⟩ ⟨m + 1, h⟩ l)) := ih (by omega) _
      · simp [hlt]

theorem bubbleLeftPerm_apply {k : ℕ} (dst idx : ℕ) (h : idx < k) (hd : dst ≤ idx) (l : Fin k) :
    (bubbleLeftPerm dst idx h l).val =
      if l.val = idx then dst
      else if dst ≤ l.val ∧ l.val < idx then l.val + 1
      else l.val := by
  induction idx generalizing l with
  | zero =>
      simp only [bubbleLeftPerm, Equiv.refl_apply]
      split_ifs <;> omega
  | succ m ih =>
      unfold bubbleLeftPerm
      by_cases hlt : dst < m + 1
      · simp only [hlt, ↓reduceIte, Equiv.trans_apply]
        rw [ih (by omega) (by omega)]
        by_cases h1 : l.val = m + 1
        · have heq : l = ⟨m + 1, h⟩ := Fin.ext h1
          rw [heq]
          simp only [Equiv.swap_apply_right, ↓reduceIte]
        · by_cases h2 : l.val = m
          · have heq : l = ⟨m, by omega⟩ := Fin.ext h2
            rw [heq]
            simp only [Equiv.swap_apply_left]
            split_ifs <;> omega
          · have hne1 : l ≠ ⟨m, by omega⟩ := fun heq ↦ h2 (congrArg Fin.val heq)
            have hne2 : l ≠ ⟨m + 1, h⟩ := fun heq ↦ h1 (congrArg Fin.val heq)
            rw [Equiv.swap_apply_of_ne_of_ne hne1 hne2]
            split_ifs <;> omega
      · simp only [hlt, ↓reduceIte, Equiv.refl_apply]
        split_ifs <;> omega

/-- Master de-interleave theorem: `fswapDeinterleave N` conjugates `jwOp (2*N) (2*p + σ)` to
`jwOp (2*N) (σ * N + p)` with `0` `T` gates! -/
theorem fswapDeinterleave_conj_jwOp (N : ℕ) (p : Fin N) (σ : Fin 2) :
    let U := (fswapDeinterleave N).eval.1
    U * jwOp (2 * N) (spinWire N p σ) * Uᴴ =
      jwOp (2 * N) ⟨σ.val * N + p.val, by have := p.isLt; fin_cases σ <;> simp <;> omega⟩ := by
  have haux : ∀ (m : ℕ) (hm : m ≤ N) (l : Fin (2 * N)),
      ∃ l' : Fin (2 * N),
        (fswapDeinterleaveAux N m hm).eval.1 * jwOp (2 * N) l *
          (fswapDeinterleaveAux N m hm).eval.1ᴴ = jwOp (2 * N) l' ∧
        l'.val =
          if l.val < 2 * m then
            if l.val % 2 = 0 then l.val / 2 else m + l.val / 2
          else l.val := by
    intro m
    induction m with
    | zero =>
        intro hm l
        refine ⟨l, ?_, by simp⟩
        simp [fswapDeinterleaveAux]
    | succ m ih =>
        intro hm l
        obtain ⟨l1, hconj1, hval1⟩ := ih (by omega) l
        refine ⟨bubbleLeftPerm m (2 * m) (by omega) l1, ?_, ?_⟩
        · simp only [fswapDeinterleaveAux, Circuit.eval_seq, Submonoid.coe_mul, conjTranspose_mul]
          calc (fswapBubbleLeft m (2 * m) (by omega)).eval.1 *
                (fswapDeinterleaveAux N m (by omega)).eval.1 * jwOp (2 * N) l *
                ((fswapDeinterleaveAux N m (by omega)).eval.1ᴴ *
                  (fswapBubbleLeft m (2 * m) (by omega)).eval.1ᴴ)
              = (fswapBubbleLeft m (2 * m) (by omega)).eval.1 *
                  ((fswapDeinterleaveAux N m (by omega)).eval.1 * jwOp (2 * N) l *
                    (fswapDeinterleaveAux N m (by omega)).eval.1ᴴ) *
                  (fswapBubbleLeft m (2 * m) (by omega)).eval.1ᴴ := by simp [Matrix.mul_assoc]
            _ = (fswapBubbleLeft m (2 * m) (by omega)).eval.1 * jwOp (2 * N) l1 *
                  (fswapBubbleLeft m (2 * m) (by omega)).eval.1ᴴ := by rw [hconj1]
            _ = jwOp (2 * N) (bubbleLeftPerm m (2 * m) (by omega) l1) :=
                fswapBubbleLeft_conj_jwOp m (2 * m) (by omega) l1
        · rw [bubbleLeftPerm_apply m (2 * m) (by omega) (by omega), hval1]
          split_ifs <;> omega
  obtain ⟨l', hconj, hval⟩ := haux N le_rfl (spinWire N p σ)
  have hl' : l' = ⟨σ.val * N + p.val, by have := p.isLt; fin_cases σ <;> simp <;> omega⟩ := by
    apply Fin.ext
    dsimp only
    rw [hval]
    change (if 2 * p.val + σ.val < 2 * N then
      if (2 * p.val + σ.val) % 2 = 0 then (2 * p.val + σ.val) / 2
      else N + (2 * p.val + σ.val) / 2 else 2 * p.val + σ.val) = σ.val * N + p.val
    have hp : p.val < N := p.isLt
    fin_cases σ
    · dsimp; split_ifs <;> omega
    · dsimp; split_ifs <;> omega
  simpa [fswapDeinterleave, hl'] using hconj

end FSwapBridge

/-! ## Section 3: Exact THC Centering Identity -/

section THCCentering

/-- Exact algebraic expansion of a shifted THC Hamiltonian into centered reflections
`c_{χ, σ} = 1 - 2 n_{χ, σ}` (Lee et al. 2021, Eqs. 11–18):
$$H_1(h') + \frac{1}{2} \sum_{\sigma,\tau,\mu,\nu} \zeta_{\mu\nu} n_{\mu,\sigma} n_{\nu,\tau}
  - \left(\sum_\ell t_\ell - \frac{1}{2}\sum_{\mu,\nu} \zeta_{\mu\nu}\right) I
  = -\frac{1}{2} \sum_{\ell,\sigma} t_\ell c_{u_\ell,\sigma}
    + \frac{1}{8} \sum_{\sigma,\tau,\mu,\nu} \zeta_{\mu\nu} c_{\mu,\sigma} c_{\nu,\tau}.$$ -/
theorem thc_centering_identity {N M : ℕ}
    (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ)
    (zeta : Matrix (Fin M) (Fin M) ℝ) (hzeta : zeta.IsSymm)
    (t : Fin N → ℝ) (u : Fin N → Fin N → ℝ)
    (hTp : (fun p q ↦ h1eMod p q + ∑ μ : Fin M, ∑ ν : Fin M, zeta μ ν * chi μ p * chi μ q) =
      ∑ ℓ : Fin N, t ℓ • vecMulVec (u ℓ) (u ℓ)) :
    let H1 : Operator (2 ^ (2 * N)) :=
      ∑ σ : Fin 2, ∑ p : Fin N, ∑ q : Fin N, (h1eMod p q : ℂ) •
        ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ))
    let H2 : Operator (2 ^ (2 * N)) :=
      (2 : ℂ)⁻¹ • ∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
        (zeta μ ν : ℂ) • (orbNumOp N (chi μ) σ * orbNumOp N (chi ν) τ)
    let offset : ℝ := (∑ ℓ : Fin N, t ℓ) - (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, zeta μ ν
    (H1 + H2) - (offset : ℂ) • (1 : Operator (2 ^ (2 * N))) =
      (-(2 : ℂ)⁻¹) • (∑ ℓ : Fin N, ∑ σ : Fin 2, (t ℓ : ℂ) • orbReflOp N (u ℓ) σ) +
      (8 : ℂ)⁻¹ • (∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
        (zeta μ ν : ℂ) • (orbReflOp N (chi μ) σ * orbReflOp N (chi ν) τ)) := by
  intro H1 H2 offset
  -- Step 1: orbNumOp N χ σ expands to ∑ p q, (χ p * χ q) • a†_p a_q
  have horb (χ : Fin N → ℝ) (σ : Fin 2) :
      orbNumOp N χ σ = ∑ p : Fin N, ∑ q : Fin N, ((χ p * χ q : ℝ) : ℂ) •
        ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ)) := by
    unfold orbNumOp
    simp only [conjTranspose_sum, conjTranspose_smul, Complex.star_def, Complex.conj_ofReal,
      Finset.sum_mul, Finset.mul_sum, Matrix.smul_mul, Matrix.mul_smul, smul_smul,
      Complex.ofReal_mul]
    rw [Finset.sum_comm]
    refine Finset.sum_congr rfl fun p _ ↦ Finset.sum_congr rfl fun q _ ↦ ?_
    rw [mul_comm (χ q : ℂ)]
  -- Step 2: ∑ ℓ, t ℓ • orbNumOp N (u ℓ) σ equals shifted one-body on spin σ
  have h1b_shift (σ : Fin 2) :
      ∑ ℓ : Fin N, (t ℓ : ℂ) • orbNumOp N (u ℓ) σ =
        (∑ p : Fin N, ∑ q : Fin N, (h1eMod p q : ℂ) •
          ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ))) +
        ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) • orbNumOp N (chi μ) σ := by
    have hpt (p q : Fin N) :
        h1eMod p q + ∑ μ : Fin M, ∑ ν : Fin M, zeta μ ν * chi μ p * chi μ q =
          ∑ ℓ : Fin N, t ℓ * (u ℓ p * u ℓ q) := by
      have := congrFun (congrFun hTp p) q
      simpa [Matrix.sum_apply, Matrix.smul_apply, vecMulVec_apply, smul_eq_mul] using this
    simp_rw [horb, Finset.smul_sum, smul_smul]
    rw [Finset.sum_comm]
    have hswap1 : ∑ x : Fin N, ∑ ℓ : Fin N, ∑ q : Fin N,
        ((t ℓ : ℂ) * ((u ℓ x * u ℓ q : ℝ) : ℂ)) •
          ((jwOp (2 * N) (spinWire N x σ))ᴴ * jwOp (2 * N) (spinWire N q σ)) =
        ∑ p : Fin N, ∑ q : Fin N, (∑ ℓ : Fin N, (t ℓ : ℂ) * ((u ℓ p * u ℓ q : ℝ) : ℂ)) •
          ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ)) := by
      refine Finset.sum_congr rfl fun p _ ↦ ?_
      rw [Finset.sum_comm]
      refine Finset.sum_congr rfl fun q _ ↦ ?_
      rw [Finset.sum_smul]
    rw [hswap1]
    have hrhs : ∑ μ : Fin M, ∑ ν : Fin M, ∑ p : Fin N, ∑ q : Fin N,
        ((zeta μ ν : ℂ) * ((chi μ p * chi μ q : ℝ) : ℂ)) •
          ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ)) =
        ∑ p : Fin N, ∑ q : Fin N,
          (∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) * ((chi μ p * chi μ q : ℝ) : ℂ)) •
            ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ)) := by
      let F : Fin M → Fin M → Fin N → Fin N → Operator (2 ^ (2 * N)) := fun μ ν p q ↦
        ((zeta μ ν : ℂ) * ((chi μ p * chi μ q : ℝ) : ℂ)) •
          ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ))
      change ∑ μ, ∑ ν, ∑ p, ∑ q, F μ ν p q = _
      calc ∑ μ, ∑ ν, ∑ p, ∑ q, F μ ν p q
          = ∑ μ, ∑ p, ∑ ν, ∑ q, F μ ν p q :=
              Finset.sum_congr rfl fun _ _ ↦ Finset.sum_comm
        _ = ∑ p, ∑ μ, ∑ ν, ∑ q, F μ ν p q := Finset.sum_comm
        _ = ∑ p, ∑ μ, ∑ q, ∑ ν, F μ ν p q :=
              Finset.sum_congr rfl fun _ _ ↦ Finset.sum_congr rfl fun _ _ ↦ Finset.sum_comm
        _ = ∑ p, ∑ q, ∑ μ, ∑ ν, F μ ν p q :=
              Finset.sum_congr rfl fun _ _ ↦ Finset.sum_comm
        _ = _ := by
              refine Finset.sum_congr rfl fun p _ ↦ Finset.sum_congr rfl fun q _ ↦ ?_
              simp only [F, Finset.sum_smul]
    rw [hrhs, ← Finset.sum_add_distrib]
    refine Finset.sum_congr rfl fun p _ ↦ ?_
    rw [← Finset.sum_add_distrib]
    refine Finset.sum_congr rfl fun q _ ↦ ?_
    rw [← add_smul]
    congr 1
    have hptC : ((h1eMod p q : ℂ) +
        ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) * ((chi μ p * chi μ q : ℝ) : ℂ)) =
        ∑ ℓ : Fin N, (t ℓ : ℂ) * ((u ℓ p * u ℓ q : ℝ) : ℂ) := by
      have := congrArg (fun x : ℝ ↦ (x : ℂ)) (hpt p q)
      push_cast at this
      simpa [mul_assoc] using this
    exact hptC.symm
  -- Step 3: Expand RHS reflections c = 1 - 2 n
  have hsymm_sum (σ : Fin 2) :
      ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) • orbNumOp N (chi ν) σ =
        ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) • orbNumOp N (chi μ) σ := by
    rw [Finset.sum_comm]
    refine Finset.sum_congr rfl fun μ _ ↦ Finset.sum_congr rfl fun ν _ ↦ ?_
    have hμν : zeta ν μ = zeta μ ν := by
      have := congrFun (congrFun hzeta.eq μ) ν
      simpa using this
    rw [hμν]
  have hrhs1 :
      (-(2 : ℂ)⁻¹) • (∑ ℓ : Fin N, ∑ σ : Fin 2, (t ℓ : ℂ) • orbReflOp N (u ℓ) σ) =
        (-(∑ ℓ : Fin N, (t ℓ : ℂ))) • (1 : Operator (2 ^ (2 * N))) +
          ∑ σ : Fin 2, ∑ ℓ : Fin N, (t ℓ : ℂ) • orbNumOp N (u ℓ) σ := by
    rw [Finset.sum_comm (f := fun ℓ σ ↦ (t ℓ : ℂ) • orbReflOp N (u ℓ) σ)]
    unfold orbReflOp
    ext i j
    simp only [Matrix.smul_apply, Matrix.sub_apply, Matrix.add_apply, Matrix.sum_apply,
      Fin.sum_univ_two, smul_eq_mul, mul_sub, Finset.sum_sub_distrib]
    have hmul2 : ∀ (f : Fin N → ℂ), ∑ ℓ : Fin N, (t ℓ : ℂ) * (2 * f ℓ) =
        2 * ∑ ℓ : Fin N, (t ℓ : ℂ) * f ℓ := fun f ↦ by
      rw [Finset.mul_sum]; refine Finset.sum_congr rfl fun ℓ _ ↦ by ring
    have hmul1 : ∑ ℓ : Fin N, (t ℓ : ℂ) * (1 : Operator (2 ^ (2 * N))) i j =
        (∑ ℓ : Fin N, (t ℓ : ℂ)) * (1 : Operator (2 ^ (2 * N))) i j :=
      (Finset.sum_mul ..).symm
    rw [hmul2, hmul2, hmul1]
    ring
  have hrhs2 :
      (8 : ℂ)⁻¹ • (∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
        (zeta μ ν : ℂ) • (orbReflOp N (chi μ) σ * orbReflOp N (chi ν) τ)) =
      ((2 : ℂ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ)) • (1 : Operator (2 ^ (2 * N))) -
        (∑ σ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) • orbNumOp N (chi μ) σ) + H2 := by
    have hexp (σ τ : Fin 2) (μ ν : Fin M) :
        orbReflOp N (chi μ) σ * orbReflOp N (chi ν) τ =
          1 - (2 : ℂ) • orbNumOp N (chi μ) σ - (2 : ℂ) • orbNumOp N (chi ν) τ +
            (4 : ℂ) • (orbNumOp N (chi μ) σ * orbNumOp N (chi ν) τ) := by
      unfold orbReflOp
      simp only [sub_mul, mul_sub, one_mul, mul_one, Matrix.smul_mul, Matrix.mul_smul, smul_smul]
      ext i j; simp; ring
    simp_rw [hexp, smul_add, smul_sub, Finset.sum_add_distrib, Finset.sum_sub_distrib]
    have hconst : ∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
        (zeta μ ν : ℂ) • (1 : Operator (2 ^ (2 * N))) =
        (4 : ℂ) • ((∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ)) • (1 : Operator (2 ^ (2 * N)))) := by
      ext i j
      simp only [Matrix.sum_apply, Matrix.add_apply, Matrix.smul_apply, Fin.sum_univ_two,
        smul_eq_mul]
      have h1 : ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) * (1 : Operator (2 ^ (2 * N))) i j =
          (∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ)) * (1 : Operator (2 ^ (2 * N))) i j := by
        simp_rw [← Finset.sum_mul]
      rw [h1]; ring
    have hlin1 : ∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
        (zeta μ ν : ℂ) • ((2 : ℂ) • orbNumOp N (chi μ) σ) =
        (4 : ℂ) • (∑ σ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
          (zeta μ ν : ℂ) • orbNumOp N (chi μ) σ) := by
      ext i j
      simp only [Matrix.sum_apply, Matrix.add_apply, Matrix.smul_apply, Fin.sum_univ_two,
        smul_eq_mul]
      have hpull2 : ∀ σ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
          (zeta μ ν : ℂ) * (2 * orbNumOp N (chi μ) σ i j) =
          2 * ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) * orbNumOp N (chi μ) σ i j := fun σ ↦ by
        rw [Finset.mul_sum]; refine Finset.sum_congr rfl fun μ _ ↦ ?_
        rw [Finset.mul_sum]; refine Finset.sum_congr rfl fun ν _ ↦ by ring
      rw [hpull2 0, hpull2 1]
      ring
    have hlin2 : ∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
        (zeta μ ν : ℂ) • ((2 : ℂ) • orbNumOp N (chi ν) τ) =
        (4 : ℂ) • (∑ σ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
          (zeta μ ν : ℂ) • orbNumOp N (chi μ) σ) := by
      simp_rw [smul_smul]
      have hpull : ∀ τ : Fin 2,
          ∑ μ : Fin M, ∑ ν : Fin M, ((zeta μ ν : ℂ) * 2) • orbNumOp N (chi ν) τ =
            (2 : ℂ) • ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) • orbNumOp N (chi μ) τ := by
        intro τ
        rw [← hsymm_sum τ, Finset.smul_sum]
        refine Finset.sum_congr rfl fun μ _ ↦ ?_
        rw [Finset.smul_sum]
        refine Finset.sum_congr rfl fun ν _ ↦ ?_
        rw [smul_smul]; congr 1; ring
      simp_rw [hpull]
      ext i j
      simp only [Matrix.sum_apply, Matrix.add_apply, Matrix.smul_apply, Fin.sum_univ_two,
        smul_eq_mul]
      ring
    have hquad : ∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
        (zeta μ ν : ℂ) • ((4 : ℂ) • (orbNumOp N (chi μ) σ * orbNumOp N (chi ν) τ)) =
        (4 : ℂ) • ∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
          (zeta μ ν : ℂ) • (orbNumOp N (chi μ) σ * orbNumOp N (chi ν) τ) := by
      simp_rw [Finset.smul_sum, smul_smul, mul_comm (4 : ℂ)]
    rw [hconst, hlin1, hlin2, hquad]
    dsimp only [H2]
    ext i j
    simp only [Matrix.smul_apply, Matrix.add_apply, Matrix.sub_apply, smul_eq_mul]
    ring
  rw [hrhs1, hrhs2]
  have h1b_sum : ∑ σ : Fin 2, ∑ ℓ : Fin N, (t ℓ : ℂ) • orbNumOp N (u ℓ) σ =
      H1 + ∑ σ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M, (zeta μ ν : ℂ) • orbNumOp N (chi μ) σ := by
    simp_rw [h1b_shift, Finset.sum_add_distrib]; rfl
  rw [h1b_sum]
  dsimp only [offset]
  push_cast
  ext i j
  simp only [Matrix.add_apply, Matrix.sub_apply, Matrix.smul_apply, smul_eq_mul]
  ring

end THCCentering

/-! ## Section 4: 2-Qubit Givens Rotations & `N`-Orbital Givens Sweep -/

section GivensSweep

/-- Exact 2-qubit Givens unitary `G(φ)` on distinct wires `(q0, q1)`:
fixes `|00⟩, |11⟩`, maps `|1, 0⟩ ↦ cos φ |1, 0⟩ + sin φ |0, 1⟩` and
`|0, 1⟩ ↦ -sin φ |1, 0⟩ + cos φ |0, 1⟩`. -/
noncomputable def givens2QMat (φ : ℝ) : Matrix (Fin 4) (Fin 4) ℂ :=
  !![1, 0, 0, 0;
     0, (Real.cos φ : ℂ), (-(Real.sin φ : ℂ)), 0;
     0, (Real.sin φ : ℂ), (Real.cos φ : ℂ), 0;
     0, 0, 0, 1]

/-- Two-qubit Givens rotation unitary on adjacent spin orbitals. -/
noncomputable def givens2QLocal (φ : ℝ) : Unitary (2 ^ 2) :=
  ⟨givens2QMat φ, by
    rw [Matrix.mem_unitaryGroup_iff, Matrix.star_eq_conjTranspose]
    have hcc : (starRingEnd ℂ) (Complex.cos (φ : ℂ)) = Complex.cos (φ : ℂ) := by
      rw [← Complex.ofReal_cos, Complex.conj_ofReal]
    have hcs : (starRingEnd ℂ) (Complex.sin (φ : ℂ)) = Complex.sin (φ : ℂ) := by
      rw [← Complex.ofReal_sin, Complex.conj_ofReal]
    have hsc1 : Complex.cos (φ : ℂ) * Complex.cos (φ : ℂ) +
        Complex.sin (φ : ℂ) * Complex.sin (φ : ℂ) = 1 := by
      have := Complex.cos_sq_add_sin_sq (φ : ℂ); linear_combination this
    have hsc2 : Complex.sin (φ : ℂ) * Complex.sin (φ : ℂ) +
        Complex.cos (φ : ℂ) * Complex.cos (φ : ℂ) = 1 := by
      linear_combination hsc1
    ext i j
    fin_cases i <;> fin_cases j <;>
      simp [givens2QMat, Matrix.mul_apply, Fin.sum_univ_four,
        hcc, hcs, hsc1, hsc2, mul_comm]⟩

/-- Embedded two-qubit Givens rotation unitary on wires `(q0, q1)`. -/
noncomputable def givens2QUnitary {n : ℕ} (q0 q1 : Wire n) (h : q0 ≠ q1) (φ : ℝ) :
    Unitary (2 ^ n) :=
  (QRegister.pair q0 q1 h).embedUnitary (givens2QLocal φ)

theorem givens2QUnitary_mulVec_ket {n : ℕ} (q0 q1 : Wire n) (h : q0 ≠ q1) (φ : ℝ)
    (β : BitAssignment n) :
    (givens2QUnitary q0 q1 h φ).1 *ᵥ ket β =
      if β q0 = β q1 then ket β
      else if β q0 = 1 then
        (Real.cos φ : ℂ) • ket β +
          (Real.sin φ : ℂ) • ket (Function.update (Function.update β q0 0) q1 1)
      else
        (-(Real.sin φ : ℂ)) • ket (Function.update (Function.update β q0 1) q1 0) +
          (Real.cos φ : ℂ) • ket β := by
  unfold givens2QUnitary
  rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]
  have hloc (a b : ZMod 2) :
      ((basisBits 2).symm ![a, b] : Fin 4) =
        if a = 0 then (if b = 0 then 0 else 2) else (if b = 0 then 1 else 3) := by
    fin_cases a <;> fin_cases b <;> decide
  have hwrite (l : Fin 4) (a b : ZMod 2) (hl : basisBits 2 l = ![a, b]) :
      writeReg β (QRegister.pair q0 q1 h) (basisBits 2 l) =
        Function.update (Function.update β q0 a) q1 b := by
    funext w
    by_cases hw : w ∈ Set.range (QRegister.pair q0 q1 h).wires
    · obtain ⟨i, rfl⟩ := hw
      rw [writeReg_apply_reg, hl]
      fin_cases i
      · simp [h]
      · simp
    · rw [writeReg_apply_of_not_mem _ _ _ _ hw]
      have h0 : w ≠ q0 := fun heq ↦ hw ⟨0, heq.symm⟩
      have h1 : w ≠ q1 := fun heq ↦ hw ⟨1, heq.symm⟩
      simp [h0, h1]
  have hfun : (fun i : Fin 2 ↦ β (QRegister.pair q0 q1 h i)) = ![β q0, β q1] := by
    funext i; fin_cases i <;> rfl
  rw [localIdx, hfun, hloc]
  change ∑ l : Fin 4, _ = _
  rw [Fin.sum_univ_four,
    hwrite 0 0 0 (by decide), hwrite 1 1 0 (by decide),
    hwrite 2 0 1 (by decide), hwrite 3 1 1 (by decide)]
  rcases bit_cases (β q0) with h0 | h0 <;> rcases bit_cases (β q1) with h1 | h1
  · have e0 : Function.update (Function.update β q0 0) q1 0 = β := by
      funext w
      by_cases hw1 : w = q1
      · subst hw1; simp [h1]
      · by_cases hw0 : w = q0
        · subst hw0; simp [hw1, h0]
        · simp [hw1, hw0]
    simp [h0, h1, givens2QLocal, givens2QMat, e0]
  · have e01 : Function.update (Function.update β q0 0) q1 1 = β := by
      funext w
      by_cases hw1 : w = q1
      · subst hw1; simp [h1]
      · by_cases hw0 : w = q0
        · subst hw0; simp [hw1, h0]
        · simp [hw1, hw0]
    simp [h0, h1, givens2QLocal, givens2QMat, e01]
  · have e10 : Function.update (Function.update β q0 1) q1 0 = β := by
      funext w
      by_cases hw1 : w = q1
      · subst hw1; simp [h1]
      · by_cases hw0 : w = q0
        · subst hw0; simp [hw1, h0]
        · simp [hw1, hw0]
    simp [h0, h1, givens2QLocal, givens2QMat, e10]
  · have e11 : Function.update (Function.update β q0 1) q1 1 = β := by
      funext w
      by_cases hw1 : w = q1
      · subst hw1; simp [h1]
      · by_cases hw0 : w = q0
        · subst hw0; simp [hw1, h0]
        · simp [hw1, hw0]
    simp [h0, h1, givens2QLocal, givens2QMat, e11]

/-- Exact Clifford + diagonal-phase decomposition of `givens2QUnitary q0 q1 (2 * θ)`:
`CNOT(q0, q1) ;; S†(q0) ;; H(q0) ;; D_+(q0) ;; CNOT(q1, q0) ;; D_-(q0) ;; CNOT(q1, q0) ;; H(q0) ;;
S(q0) ;; CNOT(q0, q1)`. -/
theorem givens2QUnitary_eq_phaseDecomp {n : ℕ} (q0 q1 : Wire n) (h : q0 ≠ q1) (θ : ℝ) :
    let Dp : Unitary (2 ^ n) :=
      diagPhaseUnitary (fun β ↦ Complex.exp (if β q0 = 0 then Complex.I * θ else -(Complex.I * θ)))
        (fun β ↦ by
          by_cases hb : β q0 = 0 <;>
            simp [hb, ← Complex.exp_conj, ← Complex.exp_add])
    let Dm : Unitary (2 ^ n) :=
      diagPhaseUnitary (fun β ↦ Complex.exp (if β q0 = 0 then -(Complex.I * θ) else Complex.I * θ))
        (fun β ↦ by
          by_cases hb : β q0 = 0 <;>
            simp [hb, ← Complex.exp_conj, ← Complex.exp_add])
    let C01 := (Circuit.CNOT q0 q1 h).eval
    let C10 := (Circuit.CNOT q1 q0 h.symm).eval
    let H0 := (Circuit.H q0).eval
    let S0 := (Circuit.S q0).eval
    let S0inv := (Circuit.S q0).inverse.eval
    C01 * S0 * H0 * C10 * Dm * C10 * Dp * H0 * S0inv * C01 =
      givens2QUnitary q0 q1 h (2 * θ) := by
  intro Dp Dm C01 C10 H0 S0 S0inv
  have ket_Sinv (β : BitAssignment n) :
      S0inv.1 *ᵥ ket β = (if β q0 = 0 then (1 : ℂ) else -Complex.I) • ket β := by
    have hSinv : S0inv = (Circuit.S q0 ;;ᶜ Circuit.Z q0).eval := by
      dsimp only [S0inv]; simp [Circuit.inverse, Circuit.inverseGate, Circuit.sequence]
    rw [hSinv, eval_seq_mulVec, ket_S, Matrix.mulVec_smul, ket_Z, smul_smul]
    rcases bit_cases (β q0) with hb | hb <;> simp [hb, bitPhaseI, bitSign]
  have hcos : (Real.cos (2 * θ) : ℂ) =
      (Complex.exp (Complex.I * (2 * θ)) + Complex.exp (-(Complex.I * (2 * θ)))) / 2 := by
    rw [Complex.ofReal_cos, Complex.cos]; push_cast; ring_nf
  have hsin : (Real.sin (2 * θ) : ℂ) =
      (Complex.exp (Complex.I * (2 * θ)) - Complex.exp (-(Complex.I * (2 * θ)))) / (2 *
        Complex.I) := by
    rw [Complex.ofReal_sin, Complex.sin]; push_cast
    field_simp [Complex.I_ne_zero]
    ring_nf; simp only [Complex.I_sq]; ring
  have hexp2p : Complex.exp (Complex.I * θ) * Complex.exp (Complex.I * θ) =
      Complex.exp (Complex.I * (2 * θ)) := by
    rw [← Complex.exp_add]; congr 1; ring
  have hexp2m : Complex.exp (-(Complex.I * θ)) * Complex.exp (-(Complex.I * θ)) =
      Complex.exp (-(Complex.I * (2 * θ))) := by
    rw [← Complex.exp_add]; congr 1; ring
  have hexp0 : Complex.exp (Complex.I * θ) * Complex.exp (-(Complex.I * θ)) = 1 := by
    rw [← Complex.exp_add]; simp
  have hexp0' : Complex.exp (-(Complex.I * θ)) * Complex.exp (Complex.I * θ) = 1 := by
    rw [mul_comm]; exact hexp0
  apply unitary_ext_ket
  intro β
  let s : ZMod 2 → ZMod 2 → BitAssignment n := fun a b ↦
    Function.update (Function.update β q0 a) q1 b
  have hs0 : ∀ a b, s a b q0 = a := fun a b ↦ by simp [s, h]
  have hs1 : ∀ a b, s a b q1 = b := fun a b ↦ by simp [s]
  have hsu0 : ∀ a b c, Function.update (s a b) q0 c = s c b := fun a b c ↦ by
    funext w; by_cases hw1 : w = q1
    · subst hw1; simp [s, h.symm]
    · by_cases hw0 : w = q0
      · subst hw0; simp [s, hw1]
      · simp [s, hw1, hw0]
  have hsu1 : ∀ a b c, Function.update (s a b) q1 c = s a c := fun a b c ↦ by
    funext w; by_cases hw1 : w = q1
    · subst hw1; simp [s]
    · simp [s, hw1]
  have hβ_eq : β = s (β q0) (β q1) := by
    funext w; by_cases hw1 : w = q1
    · subst hw1; simp [s]
    · by_cases hw0 : w = q0
      · subst hw0; simp [s, hw1]
      · simp [s, hw1, hw0]
  rw [hβ_eq]
  have h11 : (1 : ZMod 2) + 1 = 0 := rfl
  have hexp0_mul : ∀ a : ℂ,
      a * Complex.exp (Complex.I * θ) * Complex.exp (-(Complex.I * θ)) = a := fun a ↦ by
    rw [mul_assoc, hexp0, mul_one]
  have hexp2p_sq : Complex.exp (Complex.I * θ) ^ 2 = Complex.exp (Complex.I * θ * 2) := by
    rw [sq, ← Complex.exp_add]; congr 1; ring
  have hexp2m_sq : Complex.exp (-(Complex.I * θ)) ^ 2 = Complex.exp (-(Complex.I * θ * 2)) := by
    rw [sq, ← Complex.exp_add]; congr 1; ring
  rcases bit_cases (β q0) with h0 | h0 <;> rcases bit_cases (β q1) with h1 | h1
  · rw [h0, h1]
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, C01, C10, H0, S0, Dp, Dm,
      ket_CNOT, ket_Sinv, ket_H, ket_S, diagPhaseUnitary_mulVec_ket,
      givens2QUnitary_mulVec_ket, Matrix.mulVec_smul, Matrix.mulVec_add,
      hs0, hs1, hsu0, hsu1, add_zero, zero_add, one_ne_zero, ↓reduceIte,
      bitSign, bitPhaseI, smul_add, smul_smul, one_smul]
    match_scalars <;> first | (ring; done) |
      (ring_nf; simp only [sqrtHalf_sq, hexp0_mul]; ring)
  · rw [h0, h1]
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, C01, C10, H0, S0, Dp, Dm,
      ket_CNOT, ket_Sinv, ket_H, ket_S, diagPhaseUnitary_mulVec_ket,
      givens2QUnitary_mulVec_ket, Matrix.mulVec_smul, Matrix.mulVec_add,
      hs0, hs1, hsu0, hsu1, add_zero, zero_add, h11, zero_ne_one, one_ne_zero, ↓reduceIte,
      bitSign, bitPhaseI, smul_add, smul_smul, one_smul, hcos, hsin]
    match_scalars <;> first | (ring; done) |
      (ring_nf; simp only [sqrtHalf_sq, Complex.inv_I, hexp2p_sq, hexp2m_sq]; ring)
  · rw [h0, h1]
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, C01, C10, H0, S0, Dp, Dm,
      ket_CNOT, ket_Sinv, ket_H, ket_S, diagPhaseUnitary_mulVec_ket,
      givens2QUnitary_mulVec_ket, Matrix.mulVec_smul, Matrix.mulVec_add,
      hs0, hs1, hsu0, hsu1, add_zero, zero_add, h11, one_ne_zero, ↓reduceIte,
      bitSign, bitPhaseI, smul_add, smul_smul, one_smul, hcos, hsin]
    match_scalars <;> first | (ring; done) |
      (ring_nf; simp only [sqrtHalf_sq, Complex.I_sq, Complex.inv_I, hexp2p_sq, hexp2m_sq]; ring)
  · rw [h0, h1]
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, C01, C10, H0, S0, Dp, Dm,
      ket_CNOT, ket_Sinv, ket_H, ket_S, diagPhaseUnitary_mulVec_ket,
      givens2QUnitary_mulVec_ket, Matrix.mulVec_smul, Matrix.mulVec_add,
      hs0, hs1, hsu0, hsu1, add_zero, zero_add, h11, one_ne_zero, ↓reduceIte,
      bitSign, bitPhaseI, smul_add, smul_smul, one_smul]
    match_scalars <;> first | (ring; done) |
      (ring_nf; simp only [sqrtHalf_sq, Complex.I_sq, hexp0_mul]; ring)

/-- Adjacent Givens rotation `G(φ)` on `(j, j+1)` conjugates `jwOp k j` to
`cos φ • jwOp k j + sin φ • jwOp k (j + 1)`, and leaves `jwOp k l` fixed for `l ∉ {j, j+1}`. -/
theorem givens2Q_conj_jwOp {k : ℕ} (j : Fin k) (hj : j.val + 1 < k) (φ : ℝ) :
    let j1 : Fin k := ⟨j.val + 1, hj⟩
    have hne : j ≠ j1 := by intro h; have := congrArg Fin.val h; dsimp [j1] at this; omega
    let G := (givens2QUnitary j j1 hne φ).1
    G * jwOp k j * Gᴴ = (Real.cos φ : ℂ) • jwOp k j + (Real.sin φ : ℂ) • jwOp k j1 ∧
    ∀ l : Fin k, l ≠ j → l ≠ j1 → G * jwOp k l * Gᴴ = jwOp k l := by
  intro j1 hne G
  have hGadj : Gᴴ = (givens2QUnitary j j1 hne (-φ)).1 := by
    have hmul : givens2QUnitary j j1 hne (-φ) * givens2QUnitary j j1 hne φ = 1 := by
      apply unitary_ext_ket; intro β
      let s : ZMod 2 → ZMod 2 → BitAssignment k := fun a b ↦
        Function.update (Function.update β j a) j1 b
      have hs0 : ∀ a b, s a b j = a := fun a b ↦ by simp [s, hne]
      have hs1 : ∀ a b, s a b j1 = b := fun a b ↦ by simp [s]
      have hsu0 : ∀ a b c, Function.update (s a b) j c = s c b := fun a b c ↦ by
        funext w; by_cases hw1 : w = j1
        · subst hw1; simp [s, hne.symm]
        · by_cases hw0 : w = j
          · subst hw0; simp [s, hw1]
          · simp [s, hw1, hw0]
      have hsu1 : ∀ a b c, Function.update (s a b) j1 c = s a c := fun a b c ↦ by
        funext w; by_cases hw1 : w = j1
        · subst hw1; simp [s]
        · simp [s, hw1]
      have hβ_eq : β = s (β j) (β j1) := by
        funext w; by_cases hw1 : w = j1
        · subst hw1; simp [s]
        · by_cases hw0 : w = j
          · subst hw0; simp [s, hw1]
          · simp [s, hw1, hw0]
      rw [hβ_eq]
      have hsc : Complex.cos (φ : ℂ) ^ 2 + Complex.sin (φ : ℂ) ^ 2 = 1 :=
        Complex.cos_sq_add_sin_sq (φ : ℂ)
      have hscR : (Real.cos φ : ℂ) ^ 2 + (Real.sin φ : ℂ) ^ 2 = 1 := by
        exact_mod_cast Real.cos_sq_add_sin_sq φ
      rcases bit_cases (β j) with h0 | h0 <;> rcases bit_cases (β j1) with h1 | h1
      · rw [h0, h1]
        simp [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, givens2QUnitary_mulVec_ket, hs0, hs1]
      · rw [h0, h1]
        simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
          givens2QUnitary_mulVec_ket, Matrix.mulVec_add, Matrix.mulVec_smul, Real.cos_neg,
          Real.sin_neg, Complex.ofReal_neg, hs0, hs1, hsu0, hsu1, zero_ne_one, one_ne_zero,
          ↓reduceIte, smul_add, smul_smul]
        match_scalars <;> first | (ring; done) | linear_combination hsc
      · rw [h0, h1]
        simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
          givens2QUnitary_mulVec_ket, Matrix.mulVec_add, Matrix.mulVec_smul, Real.cos_neg,
          Real.sin_neg, Complex.ofReal_neg, hs0, hs1, hsu0, hsu1, zero_ne_one, one_ne_zero,
          ↓reduceIte, smul_add, smul_smul]
        match_scalars <;> first | (ring; done) | linear_combination hsc
      · rw [h0, h1]
        simp [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, givens2QUnitary_mulVec_ket, hs0, hs1]
    have hunit : Gᴴ * G = 1 :=
      congrArg Subtype.val (Unitary.star_mul_self (givens2QUnitary j j1 hne φ))
    calc Gᴴ = Gᴴ * 1 := (Matrix.mul_one _).symm
      _ = Gᴴ * (G * (givens2QUnitary j j1 hne (-φ)).1) := by
          have : G * (givens2QUnitary j j1 hne (-φ)).1 = 1 := by
            have := eq_inv_of_mul_eq_one_left hmul
            rw [this]; exact congrArg Subtype.val (mul_inv_cancel (givens2QUnitary j j1 hne φ))
          rw [this]
      _ = (Gᴴ * G) * (givens2QUnitary j j1 hne (-φ)).1 := by rw [← Matrix.mul_assoc]
      _ = (givens2QUnitary j j1 hne (-φ)).1 := by rw [hunit, Matrix.one_mul]
  have hp1 (β : BitAssignment k) : jwParity j1 β = bitSign (β j) * jwParity j β := by
    unfold jwParity
    have hflt : Finset.univ.filter (· < j1) = insert j (Finset.univ.filter (· < j)) := by
      ext q
      simp only [Finset.mem_filter, Finset.mem_univ, true_and, Finset.mem_insert,
        Fin.lt_def, Fin.ext_iff, j1]; omega
    rw [hflt, Finset.sum_insert (by simp), pow_add]
    congr 1; rcases bit_cases (β j) with h | h <;> simp [h, bitSign, ZMod.val_one]
  constructor
  · apply matrix_ext_ket
    intro β
    rw [hGadj]
    let s : ZMod 2 → ZMod 2 → BitAssignment k := fun a b ↦
      Function.update (Function.update β j a) j1 b
    have hs0 : ∀ a b, s a b j = a := fun a b ↦ by simp [s, hne]
    have hs1 : ∀ a b, s a b j1 = b := fun a b ↦ by simp [s]
    have hsu0 : ∀ a b c, Function.update (s a b) j c = s c b := fun a b c ↦ by
      funext w; by_cases hw1 : w = j1
      · subst hw1; simp [s, hne.symm]
      · by_cases hw0 : w = j
        · subst hw0; simp [s, hw1]
        · simp [s, hw1, hw0]
    have hsu1 : ∀ a b c, Function.update (s a b) j1 c = s a c := fun a b c ↦ by
      funext w; by_cases hw1 : w = j1
      · subst hw1; simp [s]
      · simp [s, hw1]
    have hpar0 : ∀ a b, jwParity j (s a b) = jwParity j β := fun a b ↦ by
      rw [jwParity_update_of_ge (le_of_lt (show j < j1 by exact Nat.lt_succ_self _)),
        jwParity_update_of_ge le_rfl]
    have hβ_eq : β = s (β j) (β j1) := by
      funext w; by_cases hw1 : w = j1
      · subst hw1; simp [s]
      · by_cases hw0 : w = j
        · subst hw0; simp [s, hw1]
        · simp [s, hw1, hw0]
    rw [hβ_eq]
    rcases bit_cases (β j) with h0 | h0 <;> rcases bit_cases (β j1) with h1 | h1
    · rw [h0, h1]
      simp [G, Matrix.add_mulVec, Matrix.smul_mulVec, ← Matrix.mulVec_mulVec,
        givens2QUnitary_mulVec_ket, jwOp_mulVec_ket, hs0, hs1]
    · rw [h0, h1]
      simp only [G, Matrix.add_mulVec, Matrix.smul_mulVec, ← Matrix.mulVec_mulVec,
        givens2QUnitary_mulVec_ket, Real.cos_neg, Real.sin_neg, Matrix.mulVec_add,
        Matrix.mulVec_smul, jwOp_mulVec_ket, hp1, hs0, hs1, hsu0, hsu1, hpar0,
        zero_ne_one, ↓reduceIte, Matrix.mulVec_zero, smul_zero, zero_add, add_zero,
        bitSign, one_mul, smul_smul]
      match_scalars; ring
    · rw [h0, h1]
      simp only [G, Matrix.add_mulVec, Matrix.smul_mulVec, ← Matrix.mulVec_mulVec,
        givens2QUnitary_mulVec_ket, Real.cos_neg, Real.sin_neg, Matrix.mulVec_add,
        Matrix.mulVec_smul, jwOp_mulVec_ket, hs0, hs1, hsu0, hsu1, hpar0,
        zero_ne_one, one_ne_zero, ↓reduceIte, Matrix.mulVec_zero, smul_zero, add_zero, smul_smul]
    · rw [h0, h1]
      simp only [G, Matrix.add_mulVec, Matrix.smul_mulVec, ← Matrix.mulVec_mulVec,
        givens2QUnitary_mulVec_ket,
        Matrix.mulVec_smul, jwOp_mulVec_ket, hp1, hs0, hs1, hsu0, hsu1, hpar0,
        zero_ne_one, one_ne_zero, ↓reduceIte, bitSign, smul_add, smul_smul]
      match_scalars <;> ring
  · intro l hlj hlj1
    apply matrix_ext_ket
    intro β
    rw [hGadj]
    have hpar_swap (a b : ZMod 2) (hab : (a.val : ℕ) + b.val = (β j).val + (β j1).val) :
        jwParity l (Function.update (Function.update β j a) j1 b) = jwParity l β := by
      unfold jwParity
      by_cases hlt : l < j
      · congr 1; apply Finset.sum_congr rfl
        intro q hq; simp only [Finset.mem_filter, Finset.mem_univ, true_and] at hq
        rw [Function.update_of_ne (ne_of_lt (lt_trans (lt_trans hq hlt) (show j <
          j1 by exact Nat.lt_succ_self _))),
          Function.update_of_ne (ne_of_lt (lt_trans hq hlt))]
      · have hj1l : j1 < l := by
          have h1 : j.val < l.val := lt_of_le_of_ne (not_lt.mp hlt) (fun h ↦ hlj (Fin.ext h.symm))
          have h2 : j1.val ≠ l.val := fun h ↦ hlj1 (Fin.ext h.symm)
          have hj1v : j1.val = j.val + 1 := rfl
          change j.val + 1 < l.val; omega
        have hj_mem : j ∈ Finset.univ.filter (· < l) := by
          simp [lt_trans (show j < j1 by exact Nat.lt_succ_self _) hj1l]
        have hj1_mem : j1 ∈ (Finset.univ.filter (· < l)).erase j :=
          Finset.mem_erase.mpr ⟨hne.symm, by simp [hj1l]⟩
        congr 1
        rw [← Finset.add_sum_erase _ _ hj_mem, ← Finset.add_sum_erase _ _ hj1_mem,
          ← Finset.add_sum_erase _ _ hj_mem, ← Finset.add_sum_erase _ _ hj1_mem,
          Function.update_self, Function.update_of_ne hne, Function.update_self]
        have hr : ∑ q ∈ ((Finset.univ.filter (· < l)).erase j).erase j1,
            (Function.update (Function.update β j a) j1 b q).val =
            ∑ q ∈ ((Finset.univ.filter (· < l)).erase j).erase j1, (β q).val :=
          Finset.sum_congr rfl fun q hq ↦ by
            rw [Function.update_of_ne (Finset.ne_of_mem_erase hq),
              Function.update_of_ne (Finset.ne_of_mem_erase (Finset.mem_of_mem_erase hq))]
        rw [hr]; omega
    have hsc : Complex.cos (φ : ℂ) ^ 2 + Complex.sin (φ : ℂ) ^ 2 = 1 :=
      Complex.cos_sq_add_sin_sq (φ : ℂ)
    have hscR : (Real.cos φ : ℂ) ^ 2 + (Real.sin φ : ℂ) ^ 2 = 1 := by
      exact_mod_cast Real.cos_sq_add_sin_sq φ
    rcases bit_cases (β l) with hl | hl
    · rcases bit_cases (β j) with h0 | h0 <;> rcases bit_cases (β j1) with h1 | h1 <;>
        simp [G, ← Matrix.mulVec_mulVec, givens2QUnitary_mulVec_ket, Matrix.mulVec_add,
          Matrix.mulVec_smul, Matrix.mulVec_neg, jwOp_mulVec_ket, hl, h0, h1,
          Function.update_of_ne hlj, Function.update_of_ne hlj1]
    · rcases bit_cases (β j) with h0 | h0 <;> rcases bit_cases (β j1) with h1 | h1
      · simp [G, ← Matrix.mulVec_mulVec, givens2QUnitary_mulVec_ket, Matrix.mulVec_smul,
          jwOp_mulVec_ket, hl, h0, h1, Function.update_of_ne hlj.symm,
            Function.update_of_ne hlj1.symm]
      · have hcomm_l : Function.update (Function.update (Function.update β j 1) j1 0) l 0 =
            Function.update (Function.update (Function.update β l 0) j 1) j1 0 := by
          rw [Function.update_comm hlj1.symm, Function.update_comm hlj.symm]
        have hback : Function.update (Function.update (Function.update (Function.update
            (Function.update β l 0) j 1) j1 0) j 0) j1 1 = Function.update β l 0 := by
          funext w
          by_cases hw1 : w = j1
          · subst hw1; simp [hlj1.symm, h1]
          · by_cases hw0 : w = j
            · subst hw0; simp [hw1, hlj.symm, h0]
            · simp [hw1, hw0]
        simp only [G, ← Matrix.mulVec_mulVec, givens2QUnitary_mulVec_ket, Real.cos_neg,
          Real.sin_neg, Complex.ofReal_neg, Matrix.mulVec_add, Matrix.mulVec_smul, jwOp_mulVec_ket,
          hl, h0, h1, zero_ne_one, one_ne_zero, ↓reduceIte,
          Function.update_of_ne hlj, Function.update_of_ne hlj1,
          Function.update_of_ne hlj.symm, Function.update_of_ne hlj1.symm,
          Function.update_self, Function.update_of_ne hne, hpar_swap 1 0 (by simp [h0, h1]),
            hcomm_l, hback,
          smul_add, smul_smul]
        match_scalars <;> first | (ring; done) | linear_combination jwParity l β * hsc
      · have hcomm_l : Function.update (Function.update (Function.update β j 0) j1 1) l 0 =
            Function.update (Function.update (Function.update β l 0) j 0) j1 1 := by
          rw [Function.update_comm hlj1.symm, Function.update_comm hlj.symm]
        have hback : Function.update (Function.update (Function.update (Function.update
            (Function.update β l 0) j 0) j1 1) j 1) j1 0 = Function.update β l 0 := by
          funext w
          by_cases hw1 : w = j1
          · subst hw1; simp [hlj1.symm, h1]
          · by_cases hw0 : w = j
            · subst hw0; simp [hw1, hlj.symm, h0]
            · simp [hw1, hw0]
        simp only [G, ← Matrix.mulVec_mulVec, givens2QUnitary_mulVec_ket, Real.cos_neg,
          Real.sin_neg, Complex.ofReal_neg, Matrix.mulVec_add, Matrix.mulVec_smul, jwOp_mulVec_ket,
          hl, h0, h1, zero_ne_one, one_ne_zero, ↓reduceIte,
          Function.update_of_ne hlj, Function.update_of_ne hlj1,
          Function.update_of_ne hlj.symm, Function.update_of_ne hlj1.symm,
          Function.update_self, Function.update_of_ne hne, hpar_swap 0 1 (by simp [h0, h1]),
            hcomm_l, hback,
          smul_add, smul_smul]
        match_scalars <;> first | (ring; done) | linear_combination jwParity l β * hsc
      · simp [G, ← Matrix.mulVec_mulVec, givens2QUnitary_mulVec_ket, Matrix.mulVec_smul,
          jwOp_mulVec_ket, hl, h0, h1, Function.update_of_ne hlj.symm,
            Function.update_of_ne hlj1.symm]

theorem spinBlock_lt {N : ℕ} (σ : Fin 2) {p : ℕ} (hp : p < N) :
    σ.val * N + p < 2 * N := by
  fin_cases σ <;> simp <;> omega

/-- Ordered `N`-orbital Givens sweep `G_{N-2} * ... * G_1 * G_0` on contiguous spin block `σ`. -/
noncomputable def givensSweepUnitary {N : ℕ} (b : ℕ) (k : Fin N → ℤ) (σ : Fin 2) :
    (m : ℕ) → (hm : m ≤ N) → Unitary (2 ^ (2 * N))
  | 0, _ => 1
  | 1, _ => 1
  | m + 2, hm =>
      let q0 : Fin (2 * N) := ⟨σ.val * N + m, spinBlock_lt σ (by omega)⟩
      let q1 : Fin (2 * N) := ⟨σ.val * N + (m + 1), spinBlock_lt σ (by omega)⟩
      let θ : ℝ := 2 * π * k ⟨m, by omega⟩ / 2 ^ b
      givens2QUnitary q0 q1 (by
        intro heq; have := congrArg Fin.val heq; dsimp [q0, q1] at this; omega) (2 * θ) *
        givensSweepUnitary b k σ (m + 1) (by omega)

/-- Master Givens-sweep theorem: for `N ≥ 1`, `U_Giv * Z_{σN} * U_Givᴴ` conjugated back by
`fswapDeinterleave` equals `orbReflOp N (givensVec b k) σ = 1 - 2 • orbNumOp N (givensVec b k) σ`!
-/
theorem fswap_givensSweep_conj_Z0 {N : ℕ} (hN : 0 < N) (b : ℕ) (k : Fin N → ℤ) (σ : Fin 2) :
    let U_deint := (fswapDeinterleave N).eval.1
    let U_giv := (givensSweepUnitary b k σ N le_rfl).1
    let Z0 := (Circuit.Z (⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩ : Fin (2 * N))).eval.1
    U_deintᴴ * (U_giv * Z0 * U_givᴴ) * U_deint = orbReflOp N (givensVec b k) σ := by
  intro U_deint U_giv Z0
  -- First show U_giv * a_{σN} * U_givᴴ = ∑ p : Fin N, givensVec b k p • a_{σN + p}
  have hprefix : ∀ (m : ℕ) (hm : 0 < m) (hmn : m ≤ N),
      (givensSweepUnitary b k σ m hmn).1 * jwOp (2 * N) ⟨σ.val * N,
        by simpa using spinBlock_lt σ hN⟩ *
        (givensSweepUnitary b k σ m hmn).1ᴴ =
      ∑ p : Fin m,
        (((∏ q ∈ Finset.univ.filter (· < p),
            Real.sin (2 * (2 * π * k ⟨q.val, by omega⟩ / 2 ^ b))) *
          if p.val + 1 = m then 1
          else Real.cos (2 * (2 * π * k ⟨p.val, by omega⟩ / 2 ^ b)) : ℝ) : ℂ) •
        jwOp (2 * N) ⟨σ.val * N + p.val, spinBlock_lt σ (by omega)⟩ := by
    intro m
    induction m with
    | zero => intro hm; omega
    | succ m ih =>
        cases m with
        | zero =>
            intro _ hmn
            simp [givensSweepUnitary]
        | succ m =>
            intro _ hmn
            have hprev := ih (by omega) (by omega)
            let q0 : Fin (2 * N) := ⟨σ.val * N + m, spinBlock_lt σ (by omega)⟩
            let q1 : Fin (2 * N) := ⟨σ.val * N + (m + 1), spinBlock_lt σ (by omega)⟩
            have hne : q0 ≠ q1 := by
              intro heq; have := congrArg Fin.val heq; dsimp [q0, q1] at this; omega
            let φ : ℝ := 2 * (2 * π * k ⟨m, by omega⟩ / 2 ^ b)
            let G := (givens2QUnitary q0 q1 hne φ).1
            have hG := givens2Q_conj_jwOp q0 (show q0.val + 1 < 2 * N by
              have := spinBlock_lt σ (show m + 1 < N by omega); dsimp [q0]; omega) φ
            have hconj : (givensSweepUnitary b k σ (m + 2) hmn).1 *
                jwOp (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩ *
                (givensSweepUnitary b k σ (m + 2) hmn).1ᴴ =
                G * ((givensSweepUnitary b k σ (m + 1) (by omega)).1 *
                  jwOp (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩ *
                  (givensSweepUnitary b k σ (m + 1) (by omega)).1ᴴ) * Gᴴ := by
              simp only [givensSweepUnitary, Submonoid.coe_mul, conjTranspose_mul, G, q0, q1, φ]
              simp [Matrix.mul_assoc]
            rw [hconj, hprev, Matrix.mul_sum, Matrix.sum_mul, Fin.sum_univ_castSucc,
              Fin.sum_univ_castSucc, Fin.sum_univ_castSucc]
            -- Split the old sum into p < m (fixed by G!) and p = m (rotated by G into m and m+1!)
            simp only [Matrix.mul_smul, Matrix.smul_mul]
            have hfix : ∀ p : Fin m,
                G * jwOp (2 * N) ⟨σ.val * N + p.val, spinBlock_lt σ (by omega)⟩ * Gᴴ =
                  jwOp (2 * N) ⟨σ.val * N + p.val, spinBlock_lt σ (by omega)⟩ := fun p ↦
              hG.2 ⟨σ.val * N + p.val, spinBlock_lt σ (by omega)⟩
                (by
                  intro heq; have := congrArg Fin.val heq; dsimp [q0] at this
                  have :=
                    p.isLt; omega)
                (by
                  intro heq; have := congrArg Fin.val heq; dsimp [q0] at this
                  have :=
                    p.isLt; omega)
            have hrot : G * jwOp (2 * N) q0 * Gᴴ =
                (Real.cos φ : ℂ) • jwOp (2 * N) q0 + (Real.sin φ : ℂ) • jwOp (2 * N) q1 := by
              have hq1_eq : (⟨q0.val + 1, by
                  have := spinBlock_lt σ (show m + 1 < N by omega); dsimp [q0];
                  omega⟩ : Fin (2 * N)) = q1 := by
                apply Fin.ext; dsimp [q0, q1]; omega
              simpa [hq1_eq] using hG.1
            have hsum_eq :
                (∑ x : Fin m,
                  (((∏ q ∈ Finset.univ.filter (· < x.castSucc),
                      Real.sin (2 * (2 * π * k ⟨q.val, by omega⟩ / 2 ^ b))) *
                    if x.castSucc.val + 1 = m + 1 then 1
                    else Real.cos (2 * (2 * π * k ⟨x.castSucc.val, by omega⟩ / 2 ^ b)) : ℝ) : ℂ) •
                  (G * jwOp (2 * N) ⟨σ.val * N + x.castSucc.val, spinBlock_lt σ (by omega)⟩ * Gᴴ)) =
                ∑ x : Fin m,
                  (((∏ q ∈ Finset.univ.filter (· < x.castSucc.castSucc),
                      Real.sin (2 * (2 * π * k ⟨q.val, by omega⟩ / 2 ^ b))) *
                    if x.castSucc.castSucc.val + 1 = m + 2 then 1
                    else Real.cos (2 * (2 * π * k ⟨x.castSucc.castSucc.val,
                      by omega⟩ / 2 ^ b)) : ℝ) : ℂ) •
                  jwOp (2 * N) ⟨σ.val * N + x.castSucc.castSucc.val, spinBlock_lt σ (by omega)⟩ :=
                    by
              refine Finset.sum_congr rfl fun x _ ↦ ?_
              have hfx : G * jwOp (2 * N) ⟨σ.val * N + x.castSucc.val,
                spinBlock_lt σ (by omega)⟩ * Gᴴ =
                  jwOp (2 * N) ⟨σ.val * N + x.castSucc.castSucc.val, spinBlock_lt σ (by omega)⟩ :=
                hfix x
              rw [hfx]
              have hne1 : x.castSucc.val + 1 ≠ m + 1 := by simp only [Fin.val_castSucc]; omega
              have hne2 : x.castSucc.castSucc.val + 1 ≠ m + 2 :=
                by simp only [Fin.val_castSucc]; omega
              simp only [hne1, hne2, ↓reduceIte]
              congr 3
              apply Finset.prod_bij (fun q _ ↦ Fin.castSucc q)
              · intro q hq
                simp only [Finset.mem_filter, Finset.mem_univ, true_and, Fin.lt_def,
                  Fin.val_castSucc] at hq ⊢
                omega
              · intro q₁ _ q₂ _ heq; exact Fin.castSucc_injective _ heq
              · intro q hq
                simp only [Finset.mem_filter, Finset.mem_univ, true_and, Fin.lt_def,
                  Fin.val_castSucc] at hq
                have hx := x.isLt
                exact ⟨⟨q.val, by omega⟩, by simp [Fin.lt_def, Fin.val_castSucc]; omega,
                  by ext; rfl⟩
              · intro _ _; rfl
            rw [hsum_eq]
            have hrot' : G * jwOp (2 * N) ⟨σ.val * N + (Fin.last m).val,
              spinBlock_lt σ (by omega)⟩ * Gᴴ =
                (Real.cos φ : ℂ) • jwOp (2 * N) q0 + (Real.sin φ : ℂ) • jwOp (2 * N) q1 := hrot
            rw [hrot']
            have hprod_last1 :
                (∏ q ∈ Finset.univ.filter (· < Fin.last m),
                  Real.sin (2 * (2 * π * k ⟨q.val, by omega⟩ / 2 ^ b))) =
                (∏ q ∈ Finset.univ.filter (· < (Fin.last m).castSucc),
                  Real.sin (2 * (2 * π * k ⟨q.val, by omega⟩ / 2 ^ b))) := by
              apply Finset.prod_bij (fun q _ ↦ Fin.castSucc q)
              · intro q hq
                simp only [Finset.mem_filter, Finset.mem_univ, true_and, Fin.lt_def,
                  Fin.val_castSucc, Fin.val_last] at hq ⊢
                omega
              · intro q₁ _ q₂ _ heq; exact Fin.castSucc_injective _ heq
              · intro q hq
                simp only [Finset.mem_filter, Finset.mem_univ, true_and, Fin.lt_def,
                  Fin.val_castSucc, Fin.val_last] at hq
                exact ⟨⟨q.val, by omega⟩, by simp [Fin.lt_def, Fin.val_last]; omega, by ext; rfl⟩
              · intro _ _; rfl
            have hprod_last2 :
                (∏ q ∈ Finset.univ.filter (· < Fin.last (m + 1)),
                  Real.sin (2 * (2 * π * k ⟨q.val, by omega⟩ / 2 ^ b))) =
                (∏ q ∈ Finset.univ.filter (· < Fin.last m),
                  Real.sin (2 * (2 * π * k ⟨q.val, by omega⟩ / 2 ^ b))) * Real.sin φ := by
              have hflt : Finset.univ.filter (· < Fin.last (m + 1)) =
                  insert (Fin.last m).castSucc (Finset.univ.filter (· < (Fin.last m).castSucc)) :=
                    by
                ext q
                simp only [Finset.mem_filter, Finset.mem_univ, true_and, Finset.mem_insert,
                  Fin.lt_def, Fin.val_last, Fin.val_castSucc, Fin.ext_iff]; omega
              rw [hflt, Finset.prod_insert (by simp [Fin.lt_def]), ← hprod_last1, mul_comm]
              rfl
            have hne_m : m + 1 ≠ m + 2 := by omega
            simp only [↓reduceIte, mul_one, hne_m, smul_add, smul_smul, hprod_last2, ← hprod_last1,
              Complex.ofReal_mul, q0, q1, φ, Fin.val_last, Fin.val_castSucc]
            exact (add_assoc _ _ _).symm
  have ha_sweep : U_giv * jwOp (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩ * U_givᴴ =
      ∑ p : Fin N, (givensVec b k p : ℂ) • jwOp (2 * N) ⟨σ.val * N + p.val,
        spinBlock_lt σ p.isLt⟩ := by
    simpa [U_giv, givensVec] using hprefix N hN le_rfl
  -- Now conjugate back by U_deintᴴ ... U_deint!
  have hUd_mul : U_deintᴴ * U_deint = 1 :=
    congrArg Subtype.val (Unitary.star_mul_self (fswapDeinterleave N).eval)
  have hUd_mul' : U_deint * U_deintᴴ = 1 :=
    congrArg Subtype.val (Unitary.mul_star_self (fswapDeinterleave N).eval)
  have hUg_mul' : U_giv * U_givᴴ = 1 :=
    congrArg Subtype.val (Unitary.mul_star_self (givensSweepUnitary b k σ N le_rfl))
  have hb_eq :
      U_deintᴴ * (U_giv * jwOp (2 * N) ⟨σ.val * N,
        by simpa using spinBlock_lt σ hN⟩ * U_givᴴ) * U_deint =
        ∑ p : Fin N, (givensVec b k p : ℂ) • jwOp (2 * N) (spinWire N p σ) := by
    rw [ha_sweep, Matrix.mul_sum, Matrix.sum_mul]
    refine Finset.sum_congr rfl fun p _ ↦ ?_
    rw [Matrix.mul_smul, Matrix.smul_mul]
    congr 1
    have hf := fswapDeinterleave_conj_jwOp N p σ
    dsimp only [U_deint]
    calc (fswapDeinterleave N).eval.1ᴴ * jwOp (2 * N) ⟨σ.val * N + p.val, spinBlock_lt σ p.isLt⟩ *
          (fswapDeinterleave N).eval.1
        = (fswapDeinterleave N).eval.1ᴴ *
            ((fswapDeinterleave N).eval.1 * jwOp (2 * N) (spinWire N p σ) *
              (fswapDeinterleave N).eval.1ᴴ) * (fswapDeinterleave N).eval.1 := by rw [hf]
      _ = ((fswapDeinterleave N).eval.1ᴴ * (fswapDeinterleave N).eval.1) *
            jwOp (2 * N) (spinWire N p σ) *
            ((fswapDeinterleave N).eval.1ᴴ * (fswapDeinterleave N).eval.1) :=
              by simp [Matrix.mul_assoc]
      _ = jwOp (2 * N) (spinWire N p σ) := by rw [hUd_mul, Matrix.one_mul, Matrix.mul_one]
  -- Finally, Z0 = 1 - 2 a_{σN}† a_{σN}
  have hZ0 : Z0 = 1 - (2 : ℂ) • ((jwOp (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩)ᴴ *
      jwOp (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩) :=
    (jwOp_dag_mul_self (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩).symm
  let bOp := ∑ p : Fin N, (givensVec b k p : ℂ) • jwOp (2 * N) (spinWire N p σ)
  have hbdag : bOpᴴ = U_deintᴴ * (U_giv * (jwOp (2 * N) ⟨σ.val * N,
    by simpa using spinBlock_lt σ hN⟩)ᴴ * U_givᴴ) * U_deint := by
    dsimp only [bOp]; rw [← hb_eq]
    simp [conjTranspose_mul, Matrix.mul_assoc]
  have hprod : bOpᴴ * bOp =
      U_deintᴴ * (U_giv * ((jwOp (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩)ᴴ *
        jwOp (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩) * U_givᴴ) * U_deint := by
    rw [hbdag]; dsimp only [bOp]; rw [← hb_eq]
    calc U_deintᴴ * (U_giv * (jwOp (2 * N) ⟨σ.val * N,
      by simpa using spinBlock_lt σ hN⟩)ᴴ * U_givᴴ) * U_deint *
          (U_deintᴴ * (U_giv * jwOp (2 * N) ⟨σ.val * N,
            by simpa using spinBlock_lt σ hN⟩ * U_givᴴ) * U_deint)
        = U_deintᴴ * (U_giv * (jwOp (2 * N) ⟨σ.val * N,
          by simpa using spinBlock_lt σ hN⟩)ᴴ * U_givᴴ) *
            (U_deint * U_deintᴴ) * (U_giv * jwOp (2 * N) ⟨σ.val * N,
              by simpa using spinBlock_lt σ hN⟩ * U_givᴴ) *
            U_deint := by simp [Matrix.mul_assoc]
      _ = U_deintᴴ * (U_giv * (jwOp (2 * N) ⟨σ.val * N,
        by simpa using spinBlock_lt σ hN⟩)ᴴ * (U_givᴴ * U_giv) *
            jwOp (2 * N) ⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩ * U_givᴴ) * U_deint := by
            rw [hUd_mul', Matrix.mul_one]; simp [Matrix.mul_assoc]
      _ = _ := by
            have hUg_mul : U_givᴴ * U_giv = 1 :=
              congrArg Subtype.val (Unitary.star_mul_self (givensSweepUnitary b k σ N le_rfl))
            rw [hUg_mul, Matrix.mul_one]
            simp [Matrix.mul_assoc]
  rw [hZ0, Matrix.mul_sub, Matrix.sub_mul, Matrix.mul_sub, Matrix.sub_mul,
    Matrix.mul_one, hUg_mul', Matrix.mul_one, hUd_mul,
    Matrix.mul_smul, Matrix.smul_mul, Matrix.mul_smul, Matrix.smul_mul, ← hprod]
  rfl

end GivensSweep

end QuantumComputation.Specs.THC
