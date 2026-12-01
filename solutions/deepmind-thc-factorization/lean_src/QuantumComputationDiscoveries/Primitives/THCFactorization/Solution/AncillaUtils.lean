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

public import QuantumComputation.Circuits.Toffoli
public import QuantumComputation.Circuits.ResourceCounting
public import QuantumComputation.QuantumHoareLogic.CleanAncilla
public import QuantumComputation.QuantumHoareLogic.WP
public import QuantumComputation.Registers.Assertions

/-!
# Clean-Ancilla Simulation, Single-Var Measurement Uncomputation, and Catalytic Bridges

This module provides the compositional verification layer for clean-room `DynamicCircuit`
constructions over a single classical measurement variable `v : Var`:

* Computational-basis ket calculus (`ket`, `ket_X`, `ket_Z`, `ket_S`, `ket_H`, `ket_T`,
  `ket_T_inv`, `ket_CNOT`, `ket_SWAP`, `circuitCZ`, `ket_circuitCZ`, `ket_TOFF`,
  `andCompute_eval_mul_projector_zero`, `ket_reg_projector_zero`).
* `CleanSim v rAnc U P`: compositional clean-ancilla weakest-precondition simulation predicate
  supporting sequential composition (`CleanSim.seq`), ancilla expansion (`CleanSim.expand_anc`),
  Cody Jones' 4-`T` Toffoli (`CleanSim.of_jonesToffoli`), arbitrary temporary-AND bracketing
  (`CleanSim.tempAnd_bracket`), and **Single-Var recursive `X`-basis measurement uncomputation**
  (`measureBatchUncompute` + `CleanSim.measureBatch_bracket`).
* Bridges to `RealizesCleanSubroutine`, catalytic phase-gradient subroutines, and self-inverse
  block encodings `PREPARE† · SELECT · PREPARE`.
-/

@[expose] public section

open Operator Matrix QProg HermitianMat
open scoped Matrix ComplexOrder MatrixOrder Circuit.Notation Real
open CQAssertion (restrictToZeroAncilla restrictToZeroAncilla_coe)

namespace QuantumComputation.Specs.THC

/-! ## Section 1: Computational-Basis Ket Calculus -/

section KetCalculus

variable {n : ℕ}

/-- Computational-basis ket indexed by a bit assignment `β : BitAssignment n`. -/
noncomputable def ket (β : BitAssignment n) : Fin (2 ^ n) → ℂ :=
  basisState ((basisBits n).symm β)

@[simp]
theorem one_add_one_zmod2 : (1 : ZMod 2) + 1 = 0 := rfl

theorem single_eq_ket (g : Fin (2 ^ n)) :
    (Pi.single g 1 : Fin (2 ^ n) → ℂ) = ket (basisBits n g) := by
  simp [ket, basisState]

theorem matrix_ext_ket {A B : Matrix (Fin (2 ^ n)) (Fin (2 ^ n)) ℂ}
    (h : ∀ β, A *ᵥ ket β = B *ᵥ ket β) : A = B := by
  ext i j
  have := congrFun (h (basisBits n j)) i
  simpa [← single_eq_ket, Matrix.mulVec_single_one] using this

theorem unitary_ext_ket {U V : Unitary (2 ^ n)}
    (h : ∀ β, U.1 *ᵥ ket β = V.1 *ᵥ ket β) : U = V :=
  Subtype.ext (matrix_ext_ket h)

/-- Helper: replace the bits of `β` on register `r` with `γ`. -/
noncomputable def writeReg {k : ℕ} (β : BitAssignment n) (r : QRegister k n)
    (γ : BitAssignment k) : BitAssignment n :=
  basisBits n (r.replaceIndex ((basisBits n).symm β) ((basisBits k).symm γ))

@[simp]
theorem writeReg_apply_reg {k : ℕ} (β : BitAssignment n) (r : QRegister k n)
    (γ : BitAssignment k) (i : Fin k) : writeReg β r γ (r i) = γ i := by
  simp [writeReg, QRegister.basisBits_replaceIndex_apply]

theorem writeReg_apply_of_not_mem {k : ℕ} (β : BitAssignment n) (r : QRegister k n)
    (γ : BitAssignment k) (w : Wire n) (hw : w ∉ Set.range r.wires) :
    writeReg β r γ w = β w := by
  simp [writeReg, QRegister.basisBits_replaceIndex_of_not_mem _ _ _ _ hw]

theorem writeReg_eq_update {k : ℕ} (β : BitAssignment n) (r : QRegister k n)
    (γ : BitAssignment k) (i₀ : Fin k) (hγ : ∀ i, i ≠ i₀ → γ i = β (r i)) :
    writeReg β r γ = Function.update β (r i₀) (γ i₀) := by
  funext w
  by_cases hw : w ∈ Set.range r.wires
  · obtain ⟨i, rfl⟩ := hw
    rw [writeReg_apply_reg]
    by_cases hi : i = i₀
    · subst hi; simp
    · rw [Function.update_of_ne (fun h ↦ hi (r.wires.injective h)), hγ i hi]
  · rw [writeReg_apply_of_not_mem _ _ _ _ hw, Function.update_of_ne]
    exact fun h ↦ hw ⟨i₀, h.symm⟩

/-- Local basis index read through register `r` on bit assignment `β`. -/
noncomputable abbrev localIdx {k : ℕ} (r : QRegister k n) (β : BitAssignment n) :
    Fin (2 ^ k) :=
  (basisBits k).symm (fun i ↦ β (r i))

theorem extractIndex_symm_eq_localIdx {k : ℕ} (r : QRegister k n) (β : BitAssignment n) :
    r.extractIndex ((basisBits n).symm β) = localIdx r β := by
  simp [QRegister.extractIndex]

theorem embedMatrix_mulVec_ket {k : ℕ} (r : QRegister k n)
    (A : Matrix (Fin (2 ^ k)) (Fin (2 ^ k)) ℂ) (β : BitAssignment n) :
    r.embedMatrix A *ᵥ ket β =
      ∑ l : Fin (2 ^ k), A l (localIdx r β) • ket (writeReg β r (basisBits k l)) := by
  have hext : r.extractIndex ((basisBits n).symm β) = localIdx r β :=
    extractIndex_symm_eq_localIdx r β
  have hcol (j : Fin (2 ^ k)) :
      A *ᵥ Pi.single j 1 = ∑ l : Fin (2 ^ k), A l j • Pi.single l 1 := by
    funext x
    simp [Matrix.mulVec, dotProduct, Pi.single_apply]
  rw [ket, basisState, r.embedMatrix_mulVec_single_factors, hext, hcol,
    QRegister.tensorState_sum_left]
  refine Finset.sum_congr rfl fun l _ ↦ ?_
  rw [QRegister.tensorState_smul_left, QRegister.tensorState_single_replaceIndex]
  simp [writeReg, ket, basisState]

theorem embedMatrix_permMatrix_mulVec_ket {k : ℕ} (r : QRegister k n)
    (σ : Equiv.Perm (Fin (2 ^ k))) (β : BitAssignment n) :
    r.embedMatrix (σ.permMatrix ℂ) *ᵥ ket β =
      ket (writeReg β r (basisBits k (σ.symm (localIdx r β)))) := by
  rw [embedMatrix_mulVec_ket, Finset.sum_eq_single (σ.symm (localIdx r β))]
  · simp [Equiv.Perm.permMatrix, PEquiv.toMatrix_apply]
  · intro l _ hl
    have : σ l ≠ localIdx r β := fun h ↦ hl (by rw [← h, Equiv.symm_apply_apply])
    simp [Equiv.Perm.permMatrix, PEquiv.toMatrix_apply, this]
  · simp

theorem singleton_embedMatrix_mulVec_ket (q : Wire n) (A : Matrix (Fin 2) (Fin 2) ℂ)
    (β : BitAssignment n) :
    (QRegister.singleton q).embedMatrix A *ᵥ ket β =
      A 0 (if β q = 0 then 0 else 1) • ket (Function.update β q 0) +
        A 1 (if β q = 0 then 0 else 1) • ket (Function.update β q 1) := by
  have hloc : localIdx (QRegister.singleton q) β = if β q = 0 then 0 else 1 := by
    have h : ∀ b : ZMod 2,
        ((basisBits 1).symm (fun _ ↦ b) : Fin 2) = if b = 0 then 0 else 1 := by decide
    exact h (β q)
  have hw (l : Fin 2) (b : ZMod 2) (hb : basisBits 1 l = fun _ ↦ b) :
      writeReg β (QRegister.singleton q) (basisBits 1 l) = Function.update β q b := by
    rw [writeReg_eq_update _ _ _ 0 (fun i hi ↦ absurd (Subsingleton.elim i 0) hi), hb]
    rfl
  rw [embedMatrix_mulVec_ket, hloc]
  change ∑ l : Fin 2, _ = _
  rw [Fin.sum_univ_two, hw 0 0 (by decide), hw 1 1 (by decide)]

/-- Sign `(-1)^b` for `b : ZMod 2`. -/
abbrev bitSign (b : ZMod 2) : ℂ := if b = 0 then 1 else -1

/-- Phase `i^b` for `b : ZMod 2`. -/
abbrev bitPhaseI (b : ZMod 2) : ℂ := if b = 0 then 1 else Complex.I

/-- Primitive eighth root of unity `(1 + i) / √2`. -/
noncomputable def omega8 : ℂ := (1 + Complex.I) / (√2 : ℂ)

/-- Phase of `T` gate on bit `b`. -/
noncomputable abbrev bitPhaseT (b : ZMod 2) : ℂ := if b = 0 then 1 else omega8

/-- Phase of `T†` gate on bit `b`. -/
noncomputable abbrev bitPhaseTInv (b : ZMod 2) : ℂ :=
  bitSign b * bitPhaseI b * bitPhaseT b

/-- Scalar `1 / √2` in `ℂ`. -/
noncomputable def sqrtHalf : ℂ := √(1 / 2)

theorem sqrtHalf_mul_sqrtHalf : sqrtHalf * sqrtHalf = 1 / 2 := by
  dsimp [sqrtHalf]
  rw [← Complex.ofReal_mul, Real.mul_self_sqrt (by norm_num)]
  push_cast
  ring

theorem sqrtHalf_sq : sqrtHalf ^ 2 = 1 / 2 := by
  linear_combination sqrtHalf_mul_sqrtHalf

theorem star_sqrtHalf : star sqrtHalf = sqrtHalf := by
  dsimp [sqrtHalf]
  exact Complex.conj_ofReal _

theorem omega8_mul_omega8 : omega8 * omega8 = Complex.I := by
  dsimp [omega8]
  have h2 : (√2 : ℂ) * (√2 : ℂ) = 2 := by
    exact_mod_cast Real.mul_self_sqrt (by norm_num)
  calc ((1 + Complex.I) / (√2 : ℂ)) * ((1 + Complex.I) / (√2 : ℂ))
      = (1 + 2 * Complex.I + Complex.I * Complex.I) /
          ((√2 : ℂ) * (√2 : ℂ)) := by ring
    _ = Complex.I := by rw [Complex.I_mul_I, h2]; ring

theorem omega8_sq : omega8 ^ 2 = Complex.I := by
  linear_combination omega8_mul_omega8

theorem omega8_pow_four : omega8 ^ 4 = -1 := by
  linear_combination (omega8 ^ 2 + Complex.I) * omega8_mul_omega8 + Complex.I_mul_I

theorem bit_cases (b : ZMod 2) : b = 0 ∨ b = 1 := by
  fin_cases b
  · exact Or.inl rfl
  · exact Or.inr rfl

theorem bitSign_add (a b : ZMod 2) : bitSign (a + b) = bitSign a * bitSign b := by
  rcases bit_cases a with rfl | rfl <;> rcases bit_cases b with rfl | rfl <;>
    simp [bitSign]

theorem bitSign_mul_self (a : ZMod 2) : bitSign a * bitSign a = 1 := by
  rcases bit_cases a with rfl | rfl <;> simp [bitSign]

theorem star_bitSign (a : ZMod 2) : star (bitSign a) = bitSign a := by
  rcases bit_cases a with rfl | rfl <;> simp [bitSign]

theorem eval_seq_mulVec (c₁ c₂ : Circuit n) (ψ : Fin (2 ^ n) → ℂ) :
    (Circuit.seq c₁ c₂).eval.1 *ᵥ ψ = c₂.eval.1 *ᵥ c₁.eval.1 *ᵥ ψ := by
  rw [Circuit.eval_seq, Matrix.mulVec_mulVec]
  rfl

theorem ket_X (q : Wire n) (β : BitAssignment n) :
    (Circuit.X q).eval.1 *ᵥ ket β = ket (Function.update β q (β q + 1)) := by
  rw [Circuit.eval_single, QRegister.embedUnitary_val, PrimitiveGate.eval]
  change (QRegister.singleton q).embedMatrix !![0, 1; 1, 0] *ᵥ _ = _
  rw [singleton_embedMatrix_mulVec_ket]
  rcases bit_cases (β q) with hb | hb <;> simp [hb]

theorem ket_Z (q : Wire n) (β : BitAssignment n) :
    (Circuit.Z q).eval.1 *ᵥ ket β = bitSign (β q) • ket β := by
  rw [Circuit.eval_single, QRegister.embedUnitary_val, PrimitiveGate.eval]
  change (QRegister.singleton q).embedMatrix !![1, 0; 0, -1] *ᵥ _ = _
  rw [singleton_embedMatrix_mulVec_ket]
  have e := Function.update_eq_self q β
  rcases bit_cases (β q) with hb | hb <;> rw [hb] at e <;> simp [hb, e]

theorem ket_S (q : Wire n) (β : BitAssignment n) :
    (Circuit.S q).eval.1 *ᵥ ket β = bitPhaseI (β q) • ket β := by
  rw [Circuit.eval_single, QRegister.embedUnitary_val, PrimitiveGate.eval]
  change (QRegister.singleton q).embedMatrix !![1, 0; 0, Complex.I] *ᵥ _ = _
  rw [singleton_embedMatrix_mulVec_ket]
  have e := Function.update_eq_self q β
  rcases bit_cases (β q) with hb | hb <;> rw [hb] at e <;> simp [hb, e]

theorem ket_T (q : Wire n) (β : BitAssignment n) :
    (Circuit.T q).eval.1 *ᵥ ket β = bitPhaseT (β q) • ket β := by
  rw [Circuit.eval_single, QRegister.embedUnitary_val, PrimitiveGate.eval]
  change (QRegister.singleton q).embedMatrix !![1, 0; 0, omega8] *ᵥ _ = _
  rw [singleton_embedMatrix_mulVec_ket]
  have e := Function.update_eq_self q β
  rcases bit_cases (β q) with hb | hb <;> rw [hb] at e <;> simp [hb, e]

theorem ket_T_inv (q : Wire n) (β : BitAssignment n) :
    (Circuit.T q).inverse.eval.1 *ᵥ ket β = bitPhaseTInv (β q) • ket β := by
  change (Circuit.T q ;;ᶜ (Circuit.S q ;;ᶜ (Circuit.Z q ;;ᶜ .identity))).eval.1 *ᵥ ket β = _
  simp only [eval_seq_mulVec, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec,
    ket_T, ket_S, ket_Z, Matrix.mulVec_smul, smul_smul, bitPhaseTInv]
  congr 1
  ring

theorem ket_H (q : Wire n) (β : BitAssignment n) :
    (Circuit.H q).eval.1 *ᵥ ket β =
      sqrtHalf • (ket (Function.update β q 0) +
        bitSign (β q) • ket (Function.update β q 1)) := by
  rw [Circuit.eval_single, QRegister.embedUnitary_val, PrimitiveGate.eval]
  change (QRegister.singleton q).embedMatrix
    (√(1 / 2) • !![(1 : ℂ), 1; 1, -1]) *ᵥ _ = _
  rw [singleton_embedMatrix_mulVec_ket]
  rcases bit_cases (β q) with hb | hb <;> simp [hb, sqrtHalf, smul_add, Complex.real_smul]

theorem ket_CNOT (c t : Wire n) (h : c ≠ t) (β : BitAssignment n) :
    (Circuit.CNOT c t h).eval.1 *ᵥ ket β = ket (Function.update β t (β t + β c)) := by
  rw [Circuit.eval_gate, QRegister.embedUnitary_val, PrimitiveGate.eval_cnot_val,
    embedMatrix_permMatrix_mulVec_ket]
  have hloc : ∀ γ : BitAssignment 2,
      basisBits 2 ((Equiv.swap (1 : Fin 4) 3).symm ((basisBits 2).symm γ)) =
        Function.update γ 1 (γ 1 + γ 0) := by decide
  rw [localIdx, hloc, writeReg_eq_update _ _ _ 1]
  · simp
  · intro i hi
    fin_cases i
    · simp
    · exact absurd rfl hi

theorem ket_SWAP (a b : Wire n) (h : a ≠ b) (β : BitAssignment n) :
    (Circuit.SWAP a b h).eval.1 *ᵥ ket β =
      ket (Function.update (Function.update β a (β b)) b (β a)) := by
  rw [Circuit.eval_gate, QRegister.embedUnitary_val, PrimitiveGate.eval_swap_val,
    embedMatrix_permMatrix_mulVec_ket]
  have hloc : ∀ γ : BitAssignment 2,
      basisBits 2 ((Equiv.swap (1 : Fin 4) 2).symm ((basisBits 2).symm γ)) =
        ![γ 1, γ 0] := by decide
  rw [localIdx, hloc]
  congr 1
  funext w
  by_cases hw : w ∈ Set.range (QRegister.pair a b h).wires
  · obtain ⟨i, rfl⟩ := hw
    rw [writeReg_apply_reg]
    fin_cases i
    · simp [h]
    · simp
  · rw [writeReg_apply_of_not_mem _ _ _ _ hw]
    have hwa : w ≠ a := fun heq ↦ hw ⟨0, heq.symm⟩
    have hwb : w ≠ b := fun heq ↦ hw ⟨1, heq.symm⟩
    simp [hwa, hwb]

theorem ket_TOFF (c₁ c₂ t : Wire n) (h₁₂ : c₁ ≠ c₂) (h₁t : c₁ ≠ t) (h₂t : c₂ ≠ t)
    (β : BitAssignment n) :
    (Circuit.TOFF c₁ c₂ t h₁₂ h₁t h₂t).eval.1 *ᵥ ket β =
      ket (Function.update β t (β t + β c₁ * β c₂)) := by
  rw [Circuit.eval_gate, QRegister.embedUnitary_val, PrimitiveGate.eval_toffoli_val,
    embedMatrix_permMatrix_mulVec_ket]
  have hloc : ∀ γ : BitAssignment 3,
      basisBits 3 ((Equiv.swap (3 : Fin 8) 7).symm ((basisBits 3).symm γ)) =
        Function.update γ 2 (γ 2 + γ 0 * γ 1) := by decide
  rw [localIdx, hloc, writeReg_eq_update _ _ _ 2]
  · simp
  · intro i hi
    fin_cases i
    · simp
    · simp
    · exact absurd rfl hi

/-- Controlled-`Z` gate implemented with `0` `T` gates (`H · CNOT · H`). -/
def circuitCZ (c t : Wire n) (h : c ≠ t) : Circuit n :=
  Circuit.H t ;;ᶜ Circuit.CNOT c t h ;;ᶜ Circuit.H t

@[simp]
theorem count_circuitCZ_t (c t : Wire n) (h : c ≠ t) :
    (circuitCZ c t h).count PrimitiveGate.T = 0 := by
  simp [circuitCZ]

@[simp]
theorem count_circuitCZ_toff (c t : Wire n) (h : c ≠ t) :
    (circuitCZ c t h).count PrimitiveGate.TOFF = 0 := by
  simp [circuitCZ]

@[simp]
theorem support_circuitCZ (c t : Wire n) (h : c ≠ t) :
    (circuitCZ c t h).support = {c, t} := by
  ext q
  simp only [circuitCZ, Circuit.support_seq, Circuit.support_single, Circuit.support_cnot,
    Finset.mem_union, Finset.mem_insert, Finset.mem_singleton]
  tauto

theorem ket_circuitCZ (c t : Wire n) (h : c ≠ t) (β : BitAssignment n) :
    (circuitCZ c t h).eval.1 *ᵥ ket β = bitSign (β c * β t) • ket β := by
  have hcz_comb (b₁ b₂ : ZMod 2) (ψ₀ ψ₁ : Fin (2 ^ n) → ℂ) :
      sqrtHalf •
          (sqrtHalf • (ψ₀ + bitSign b₁ • ψ₁) +
            bitSign b₂ • (sqrtHalf • (ψ₀ + bitSign (1 + b₁) • ψ₁))) =
        bitSign (b₁ * b₂) • (if b₂ = 0 then ψ₀ else ψ₁) := by
    rcases bit_cases b₁ with rfl | rfl <;> rcases bit_cases b₂ with rfl | rfl <;>
      simp only [bitSign, one_add_one_zmod2, add_zero, mul_zero, mul_one,
        one_ne_zero, ↓reduceIte, smul_add, smul_smul] <;>
      match_scalars <;> first | ring1 | (ring_nf; simp only [sqrtHalf_sq]; ring1)
  rw [circuitCZ, eval_seq_mulVec, eval_seq_mulVec, ket_H, Matrix.mulVec_smul, Matrix.mulVec_add,
    Matrix.mulVec_smul, Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul,
    ket_CNOT, ket_CNOT]
  simp only [Function.update_self, Function.update_of_ne h, Function.update_idem, zero_add]
  rw [ket_H, ket_H]
  simp only [Function.update_self, Function.update_idem]
  rw [hcz_comb (β c) (β t)]
  have e := Function.update_eq_self t β
  rcases bit_cases (β t) with ht | ht <;> (rw [ht] at e; simp [ht, e])

theorem ket_reg_projector_zero {k : ℕ} (r : QRegister k n) (β : BitAssignment n) :
    r.basisOutcomeProjector 0 *ᵥ ket β =
      if (∀ i : Fin k, β (r i) = 0) then ket β else 0 := by
  rw [ket, basisState, QRegister.basisOutcomeProjector_mulVec_single,
    extractIndex_symm_eq_localIdx]
  have hiff : localIdx r β = 0 ↔ ∀ i : Fin k, β (r i) = 0 := by
    constructor
    · intro h i
      have hi := congrFun (congrArg (basisBits k) h) i
      simpa [localIdx] using hi
    · intro h
      apply (basisBits k).injective
      funext i
      simp [localIdx, h i]
  by_cases h : ∀ i : Fin k, β (r i) = 0
  · simp [h, hiff.mpr h]
  · have hne : localIdx r β ≠ 0 := fun heq ↦ h (hiff.mp heq)
    simp [h, hne]

theorem ket_singleton_projector (q : Wire n) (o : Fin 2) (β : BitAssignment n) :
    (QRegister.singleton q).basisOutcomeProjector o *ᵥ ket β =
      if β q = (o.val : ZMod 2) then ket β else 0 := by
  rw [ket, basisState, QRegister.basisOutcomeProjector_mulVec_single,
    extractIndex_symm_eq_localIdx]
  have h : ∀ (b : ZMod 2) (o : Fin 2),
      (((basisBits 1).symm (fun _ ↦ b) : Fin 2) = o ↔ b = (o.val : ZMod 2)) := by decide
  have hloc : localIdx (QRegister.singleton q) β = (basisBits 1).symm (fun _ ↦ β q) := rfl
  rw [hloc]
  split_ifs with h1 h2 h2 <;>
    first | rfl | exact absurd ((h _ _).1 h1) h2 | exact absurd ((h _ _).2 h2) h1

/-- On a clean `|0⟩` ancilla `a`, `Circuit.andCompute c₁ c₂ a` agrees exactly with
`Circuit.TOFF c₁ c₂ a`. -/
theorem andCompute_eval_mul_projector_zero
    (c₁ c₂ a : Wire n) (h₁₂ : c₁ ≠ c₂) (h₁a : c₁ ≠ a) (h₂a : c₂ ≠ a) :
    let P₀ := (QRegister.singleton a).basisOutcomeProjector 0
    (Circuit.andCompute c₁ c₂ a h₁a h₂a).eval.1 * P₀ =
      (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval.1 * P₀ := by
  intro P₀
  let p4 (x y z : ZMod 2) : ℂ :=
    bitPhaseT (z + y + x) * bitPhaseTInv (z + y) * bitPhaseT z * bitPhaseTInv (z + x)
  have hadd1 (x y : ZMod 2) : x + y + y = x := by
    rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
  have hadd2 (x y z : ZMod 2) : x + y + z + y = x + z := by
    calc x + y + z + y = x + z + (y + y) := by ring
      _ = x + z := by rw [CharTwo.add_self_eq_zero, add_zero]
  have hp4_step (rest : Circuit n) (β : BitAssignment n) :
      (Circuit.T a ;;ᶜ Circuit.CNOT c₂ a h₂a ;;ᶜ (Circuit.T a).inverse ;;ᶜ
        Circuit.CNOT c₁ a h₁a ;;ᶜ Circuit.T a ;;ᶜ Circuit.CNOT c₂ a h₂a ;;ᶜ
        (Circuit.T a).inverse ;;ᶜ Circuit.CNOT c₁ a h₁a ;;ᶜ rest).eval.1 *ᵥ ket β =
        p4 (β c₁) (β c₂) (β a) • (rest.eval.1 *ᵥ ket β) := by
    simp only [eval_seq_mulVec, ket_T, ket_T_inv, ket_CNOT, Matrix.mulVec_smul,
      Function.update_self, Function.update_of_ne h₁a, Function.update_of_ne h₂a,
      Function.update_idem, hadd2, hadd1, Function.update_eq_self, smul_smul]
    congr 1; dsimp only [p4]; ring
  have hp4_eq (x y z : ZMod 2) :
      p4 x y z = if x * y = 0 then 1 else if z = 0 then -Complex.I else Complex.I := by
    rcases bit_cases x with rfl | rfl <;>
      rcases bit_cases y with rfl | rfl <;>
      rcases bit_cases z with rfl | rfl <;>
      simp only [p4, bitPhaseT, bitPhaseTInv, bitSign, bitPhaseI, one_add_one_zmod2,
        add_zero, zero_add, mul_zero, mul_one, one_ne_zero, ↓reduceIte] <;>
      (ring_nf
       try simp only [omega8_sq, omega8_pow_four, Complex.I_sq, Complex.I_mul_I]
       try ring1)
  have hcomb (x y : ZMod 2) (ψ₀ ψ₁ : Fin (2 ^ n) → ℂ) :
      sqrtHalf • (p4 x y 0 • (sqrtHalf • (ψ₀ + bitPhaseI 1 • ψ₁)) +
        p4 x y 1 • (sqrtHalf • (ψ₀ + bitSign 1 • bitPhaseI 1 • ψ₁))) =
        if x * y = 0 then ψ₀ else ψ₁ := by
    rw [hp4_eq x y 0, hp4_eq x y 1]
    rcases bit_cases (x * y) with h | h <;>
      simp only [h, bitPhaseI, bitSign, one_ne_zero, ↓reduceIte, smul_add, smul_smul] <;>
      match_scalars <;>
      first | ring1 | (ring_nf; simp only [sqrtHalf_sq, Complex.I_sq]; ring1)
  apply matrix_ext_ket
  intro β
  simp only [P₀, ← Matrix.mulVec_mulVec, ket_singleton_projector, Fin.val_zero, Nat.cast_zero]
  by_cases ha : β a = 0
  · have hs : bitSign (β a) = 1 := by simp [ha, bitSign]
    simp only [ha, ↓reduceIte, ket_TOFF, zero_add]
    rw [Circuit.andCompute, eval_seq_mulVec, ket_H, hs, one_smul]
    simp only [Matrix.mulVec_smul, Matrix.mulVec_add, hp4_step, Function.update_self,
      Function.update_of_ne h₁a, Function.update_of_ne h₂a]
    simp only [eval_seq_mulVec, ket_H, Function.update_self, Function.update_idem,
      Matrix.mulVec_smul, Matrix.mulVec_add, ket_S]
    have h0 : bitPhaseI 0 = 1 := rfl
    have hs0 : bitSign 0 = 1 := rfl
    rw [h0, hs0, one_smul, one_smul, hcomb (β c₁) (β c₂)]
    rcases bit_cases (β c₁ * β c₂) with h | h <;> simp [h]
  · simp [ha]

theorem projector_zero_mul_toffoli_mul_andCompute
    (c₁ c₂ a : Wire n) (h₁₂ : c₁ ≠ c₂) (h₁a : c₁ ≠ a) (h₂a : c₂ ≠ a) :
    let P₀ := (QRegister.singleton a).basisOutcomeProjector 0
    P₀ * (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval.1 *
      (Circuit.andCompute c₁ c₂ a h₁a h₂a).eval.1 = P₀ := by
  intro P₀
  let C_and := (Circuit.andCompute c₁ c₂ a h₁a h₂a).eval
  let T_anc := (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval
  have hP₀_herm : P₀ᴴ = P₀ := QRegister.basisOutcomeProjector_conjTranspose _ 0
  have hT_sq : T_anc * T_anc = 1 := by
    apply unitary_ext_ket
    intro β
    simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
      T_anc, ket_TOFF, Function.update_self, Function.update_of_ne h₁a, Function.update_of_ne h₂a,
      Function.update_idem]
    have hadd : β a + β c₁ * β c₂ + β c₁ * β c₂ = β a := by
      rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
    rw [hadd, Function.update_eq_self]
  have hT_herm : T_anc.1ᴴ = T_anc.1 := by
    have hsq : T_anc.1 * T_anc.1 = 1 := congrArg Subtype.val hT_sq
    have hunit : T_anc.1ᴴ * T_anc.1 = 1 := congrArg Subtype.val (Unitary.star_mul_self T_anc)
    calc T_anc.1ᴴ = T_anc.1ᴴ * (T_anc.1 * T_anc.1) := by rw [hsq, Matrix.mul_one]
      _ = (T_anc.1ᴴ * T_anc.1) * T_anc.1 := by rw [← Matrix.mul_assoc]
      _ = T_anc.1 := by rw [hunit, Matrix.one_mul]
  have hadj : P₀ * T_anc.1 = P₀ * C_and.1ᴴ := by
    have h := congrArg conjTranspose (andCompute_eval_mul_projector_zero c₁ c₂ a h₁₂ h₁a h₂a)
    rw [conjTranspose_mul, conjTranspose_mul, hP₀_herm, hT_herm] at h
    exact h.symm
  have hunit : C_and.1ᴴ * C_and.1 = 1 := congrArg Subtype.val (Unitary.star_mul_self C_and)
  calc P₀ * T_anc.1 * C_and.1 = (P₀ * C_and.1ᴴ) * C_and.1 := by rw [hadj]
    _ = P₀ * (C_and.1ᴴ * C_and.1) := by rw [Matrix.mul_assoc]
    _ = P₀ := by rw [hunit, Matrix.mul_one]

/-- Two register zero projectors always commute (both are diagonal). -/
theorem basisOutcomeProjector_comm {k m : ℕ} (r₁ : QRegister k n) (r₂ : QRegister m n) :
    r₁.basisOutcomeProjector 0 * r₂.basisOutcomeProjector 0 =
      r₂.basisOutcomeProjector 0 * r₁.basisOutcomeProjector 0 := by
  apply matrix_ext_ket
  intro β
  by_cases h1 : ∀ i, β (r₁ i) = 0 <;> by_cases h2 : ∀ j, β (r₂ j) = 0 <;>
    simp [← Matrix.mulVec_mulVec, ket_reg_projector_zero, h1, h2]

/-- Zero projector of a concatenated register equals the product of zero projectors. -/
theorem basisOutcomeProjector_concat {k m : ℕ} (r₁ : QRegister k n) (r₂ : QRegister m n)
    (h : r₁.DisjointWires r₂) :
    (r₁.concat r₂ h).basisOutcomeProjector 0 =
      r₁.basisOutcomeProjector 0 * r₂.basisOutcomeProjector 0 := by
  apply matrix_ext_ket
  intro β
  have hiff : (∀ i : Fin (k + m), β ((r₁.concat r₂ h) i) = 0) ↔
      (∀ i : Fin k, β (r₁ i) = 0) ∧ (∀ j : Fin m, β (r₂ j) = 0) := by
    constructor
    · intro hall
      exact ⟨fun i ↦ by simpa using hall (Fin.castAdd m i),
        fun j ↦ by simpa using hall (Fin.natAdd k j)⟩
    · rintro ⟨h1, h2⟩ i
      refine Fin.addCases ?_ ?_ i
      · intro i'; simpa using h1 i'
      · intro j'; simpa using h2 j'
  by_cases h1 : ∀ i, β (r₁ i) = 0 <;> by_cases h2 : ∀ j, β (r₂ j) = 0
  · simp [← Matrix.mulVec_mulVec, ket_reg_projector_zero, h1, h2, hiff.mpr ⟨h1, h2⟩]
  · have : ¬ ∀ i, β ((r₁.concat r₂ h) i) = 0 := fun ha ↦ h2 (hiff.mp ha).2
    simp [← Matrix.mulVec_mulVec, ket_reg_projector_zero, h2, this]
  · have : ¬ ∀ i, β ((r₁.concat r₂ h) i) = 0 := fun ha ↦ h1 (hiff.mp ha).1
    simp [← Matrix.mulVec_mulVec, ket_reg_projector_zero, h1, h2, this]
  · have : ¬ ∀ i, β ((r₁.concat r₂ h) i) = 0 := fun ha ↦ h1 (hiff.mp ha).1
    simp [← Matrix.mulVec_mulVec, ket_reg_projector_zero, h2, this]

/-- If `rSub.image ⊆ rAnc.image`, then `P₀(rSub) * P₀(rAnc) = P₀(rAnc)`. -/
theorem basisOutcomeProjector_mul_of_subset {k m : ℕ}
    (rSub : QRegister k n) (rAnc : QRegister m n)
    (hsub : rSub.image ⊆ rAnc.image) :
    rSub.basisOutcomeProjector 0 * rAnc.basisOutcomeProjector 0 =
      rAnc.basisOutcomeProjector 0 := by
  apply matrix_ext_ket
  intro β
  by_cases hanc : ∀ j, β (rAnc j) = 0
  · have hsub0 : ∀ i, β (rSub i) = 0 := by
      intro i
      have hmem : rSub i ∈ rAnc.image := hsub (by rw [QRegister.mem_image]; exact ⟨i, rfl⟩)
      rw [QRegister.mem_image] at hmem
      obtain ⟨j, hj⟩ := hmem
      rw [← hj]
      exact hanc j
    simp [← Matrix.mulVec_mulVec, ket_reg_projector_zero, hanc, hsub0]
  · simp [← Matrix.mulVec_mulVec, ket_reg_projector_zero, hanc]

theorem restrictToZeroAncilla_concat {State : Type*} {k m : ℕ}
    (Θ : CQAssertion State (2 ^ n)) (r₁ : QRegister k n) (r₂ : QRegister m n)
    (h : r₁.DisjointWires r₂) :
    Θ.restrictToZeroAncilla (r₁.concat r₂ h) =
      (Θ.restrictToZeroAncilla r₁).restrictToZeroAncilla r₂ := by
  funext σ
  apply Subtype.ext
  simp only [restrictToZeroAncilla_coe, conj_conj, basisOutcomeProjector_concat,
    basisOutcomeProjector_comm r₁ r₂]

theorem restrictToZeroAncilla_comm {State : Type*} {k m : ℕ}
    (Θ : CQAssertion State (2 ^ n)) (r₁ : QRegister k n) (r₂ : QRegister m n) :
    (Θ.restrictToZeroAncilla r₁).restrictToZeroAncilla r₂ =
      (Θ.restrictToZeroAncilla r₂).restrictToZeroAncilla r₁ := by
  funext σ
  apply Subtype.ext
  simp only [restrictToZeroAncilla_coe, conj_conj, basisOutcomeProjector_comm]

theorem restrictToZeroAncilla_idem {State : Type*} {k : ℕ}
    (Θ : CQAssertion State (2 ^ n)) (r : QRegister k n) :
    (Θ.restrictToZeroAncilla r).restrictToZeroAncilla r = Θ.restrictToZeroAncilla r := by
  funext σ
  apply Subtype.ext
  simp only [restrictToZeroAncilla_coe, conj_conj, QRegister.basisOutcomeProjector_mul_self]

theorem restrictToZeroAncilla_of_subset {State : Type*} {k m : ℕ}
    (Θ : CQAssertion State (2 ^ n)) (rSub : QRegister k n) (rAnc : QRegister m n)
    (hsub : rSub.image ⊆ rAnc.image) :
    (Θ.restrictToZeroAncilla rSub).restrictToZeroAncilla rAnc =
      Θ.restrictToZeroAncilla rAnc := by
  funext σ
  apply Subtype.ext
  simp only [restrictToZeroAncilla_coe, conj_conj]
  rw [basisOutcomeProjector_comm, basisOutcomeProjector_mul_of_subset rSub rAnc hsub]

theorem restrictToZeroAncilla_of_subset_right {State : Type*} {k m : ℕ}
    (Θ : CQAssertion State (2 ^ n)) (rSub : QRegister k n) (rAnc : QRegister m n)
    (hsub : rSub.image ⊆ rAnc.image) :
    (Θ.restrictToZeroAncilla rAnc).restrictToZeroAncilla rSub =
      Θ.restrictToZeroAncilla rAnc := by
  rw [restrictToZeroAncilla_comm, restrictToZeroAncilla_of_subset Θ rSub rAnc hsub]

theorem restrictToZeroAncilla_mono {State : Type*} {k : ℕ}
    {Θ₁ Θ₂ : CQAssertion State (2 ^ n)} (h : Θ₁ ≤ Θ₂) (r : QRegister k n) :
    Θ₁.restrictToZeroAncilla r ≤ Θ₂.restrictToZeroAncilla r :=
  CQAssertion.conj_mono h

/-- If a unitary `U` commutes with `P₀(rAnc)`, then `qAssign U` commutes with
`restrictToZeroAncilla rAnc`. -/
theorem qAssign_restrictToZeroAncilla_of_comm {State : Type*} {m : ℕ}
    (rAnc : QRegister m n) (U : Unitary (2 ^ n))
    (hcomm : U.1 * rAnc.basisOutcomeProjector 0 = rAnc.basisOutcomeProjector 0 * U.1)
    (Θ : CQAssertion State (2 ^ n)) :
    (Θ.restrictToZeroAncilla rAnc).qAssign U =
      (Θ.qAssign U).restrictToZeroAncilla rAnc := by
  funext σ
  apply Subtype.ext
  let P₀ := rAnc.basisOutcomeProjector 0
  have hP₀_herm : P₀ᴴ = P₀ := QRegister.basisOutcomeProjector_conjTranspose _ 0
  have hadj : U.1ᴴ * P₀ = P₀ * U.1ᴴ := by
    have h := congrArg conjTranspose hcomm
    simpa [P₀, conjTranspose_mul, hP₀_herm] using h.symm
  simp only [restrictToZeroAncilla_coe, CQAssertion.qAssign_apply,
    Observable.conj_coe, Unitary.coe_star, Matrix.star_eq_conjTranspose, conj_conj]
  rw [hadj]

/-- A circuit whose wire support is disjoint from `rAnc.image` commutes with `P₀(rAnc)`. -/
theorem circuit_comm_projector_of_disjoint {m : ℕ} (c : Circuit n) (rAnc : QRegister m n)
    (hdisj : Disjoint c.support rAnc.image) :
    c.eval.1 * rAnc.basisOutcomeProjector 0 = rAnc.basisOutcomeProjector 0 * c.eval.1 := by
  induction c with
  | identity => simp
  | gate g r =>
      have hreg : r.DisjointWires rAnc := by
        rw [QRegister.disjoint_iff]
        intro i j heq
        have hi : r i ∈ (Circuit.gate g r).support := by
          simp [Circuit.support, QRegister.mem_image]
        have hj : rAnc j ∈ rAnc.image := by
          simp [QRegister.mem_image]
        rw [← heq] at hj
        exact Finset.disjoint_left.mp hdisj hi hj
      simpa only [Circuit.eval_gate, QRegister.embedUnitary_val,
        QRegister.basisOutcomeProjector] using
        r.embedMatrix_comm_of_disjoint rAnc hreg g.eval.1 (compProj 0)
  | seq c₁ c₂ ih₁ ih₂ =>
      simp only [Circuit.support_seq, Finset.disjoint_union_left] at hdisj
      simp only [Circuit.eval_seq, Submonoid.coe_mul]
      calc c₂.eval.1 * c₁.eval.1 * rAnc.basisOutcomeProjector 0
          = c₂.eval.1 * (c₁.eval.1 * rAnc.basisOutcomeProjector 0) := by rw [Matrix.mul_assoc]
        _ = c₂.eval.1 * (rAnc.basisOutcomeProjector 0 * c₁.eval.1) := by rw [ih₁ hdisj.1]
        _ = (c₂.eval.1 * rAnc.basisOutcomeProjector 0) * c₁.eval.1 := by rw [← Matrix.mul_assoc]
        _ = (rAnc.basisOutcomeProjector 0 * c₂.eval.1) * c₁.eval.1 := by rw [ih₂ hdisj.2]
        _ = rAnc.basisOutcomeProjector 0 * (c₂.eval.1 * c₁.eval.1) := by rw [Matrix.mul_assoc]

/-- Helper: check `U * P₀ = P₀ * U` from the action of `U` on computational-basis kets. -/
theorem comm_projector_of_ket {m : ℕ} (rAnc : QRegister m n) (U : Unitary (2 ^ n))
    (hket : ∀ β,
      rAnc.basisOutcomeProjector 0 *ᵥ (U.1 *ᵥ ket β) =
        if (∀ i, β (rAnc i) = 0) then U.1 *ᵥ ket β else 0) :
    U.1 * rAnc.basisOutcomeProjector 0 = rAnc.basisOutcomeProjector 0 * U.1 := by
  apply matrix_ext_ket
  intro β
  simp only [← Matrix.mulVec_mulVec, ket_reg_projector_zero, hket β]
  by_cases h0 : ∀ i, β (rAnc i) = 0
  · simp [h0]
  · simp [h0]

/-- Unitary permutation matrix induced by an arbitrary equivalence on `BitAssignment n`,
mapping `ket β ↦ ket (e β)`. -/
noncomputable def permBitsUnitary (e : Equiv.Perm (BitAssignment n)) : Unitary (2 ^ n) :=
  Operator.permutationUnitary ((basisBits n).trans (e.trans (basisBits n).symm))

theorem permBitsUnitary_mulVec_ket (e : Equiv.Perm (BitAssignment n)) (β : BitAssignment n) :
    (permBitsUnitary e).1 *ᵥ ket β = ket (e β) := by
  let σ : Equiv.Perm (Fin (2 ^ n)) := (basisBits n).trans (e.trans (basisBits n).symm)
  have h1 := embedMatrix_permMatrix_mulVec_ket (QRegister.whole n) σ⁻¹ β
  rw [QRegister.whole_embedMatrix] at h1
  change (σ⁻¹.permMatrix ℂ) *ᵥ ket β = ket (e β)
  rw [h1]
  congr 1
  funext w
  rw [show w = QRegister.whole n w from rfl, writeReg_apply_reg]
  have hsymm : σ⁻¹.symm = σ := rfl
  rw [hsymm]
  have hloc : localIdx (QRegister.whole n) β = (basisBits n).symm β := rfl
  rw [hloc]
  simp [σ]

/-- Unitary permutation matrix induced by an involution `f : BitAssignment n → BitAssignment n`. -/
noncomputable def involUnitary (f : BitAssignment n → BitAssignment n)
    (hf : ∀ β, f (f β) = β) : Unitary (2 ^ n) :=
  permBitsUnitary (Function.Involutive.toPerm f hf)

theorem involUnitary_mulVec_ket (f : BitAssignment n → BitAssignment n)
    (hf : ∀ β, f (f β) = β) (β : BitAssignment n) :
    (involUnitary f hf).1 *ᵥ ket β = ket (f β) :=
  permBitsUnitary_mulVec_ket (Function.Involutive.toPerm f hf) β

theorem involUnitary_mul_self (f : BitAssignment n → BitAssignment n)
    (hf : ∀ β, f (f β) = β) :
    involUnitary f hf * involUnitary f hf = 1 := by
  apply unitary_ext_ket
  intro β
  rw [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, involUnitary_mulVec_ket, involUnitary_mulVec_ket,
    hf, Submonoid.coe_one, Matrix.one_mulVec]

theorem involUnitary_conjTranspose (f : BitAssignment n → BitAssignment n)
    (hf : ∀ β, f (f β) = β) :
    (involUnitary f hf).1ᴴ = (involUnitary f hf).1 := by
  let U := involUnitary f hf
  have hsq : U.1 * U.1 = 1 := congrArg Subtype.val (involUnitary_mul_self f hf)
  have hunit : U.1ᴴ * U.1 = 1 := congrArg Subtype.val (Unitary.star_mul_self U)
  calc U.1ᴴ = U.1ᴴ * (U.1 * U.1) := by rw [hsq, Matrix.mul_one]
    _ = (U.1ᴴ * U.1) * U.1 := by rw [← Matrix.mul_assoc]
    _ = U.1 := by rw [hunit, Matrix.one_mul]

/-- Unitary diagonal phase matrix applying `phase β` (`star (phase β) * phase β = 1`) on `|β⟩`. -/
noncomputable def diagPhaseUnitary (phase : BitAssignment n → ℂ)
    (hnorm : ∀ β, star (phase β) * phase β = 1) : Unitary (2 ^ n) :=
  ⟨Matrix.diagonal (fun g ↦ phase (basisBits n g)), by
    rw [Matrix.mem_unitaryGroup_iff, Matrix.star_eq_conjTranspose, Matrix.diagonal_conjTranspose,
      Matrix.diagonal_mul_diagonal]
    ext i j
    simp only [Matrix.diagonal_apply, Matrix.one_apply]
    by_cases hij : i = j
    · subst hij
      simpa [mul_comm] using hnorm (basisBits n i)
    · simp [hij]⟩

theorem diagPhaseUnitary_mulVec_ket (phase : BitAssignment n → ℂ)
    (hnorm : ∀ β, star (phase β) * phase β = 1) (β : BitAssignment n) :
    (diagPhaseUnitary phase hnorm).1 *ᵥ ket β = phase β • ket β := by
  unfold diagPhaseUnitary ket basisState
  funext i
  change (Matrix.diagonal (fun g ↦ phase (basisBits n g)) *ᵥ Pi.single ((basisBits n).symm β) 1) i =
    (phase β • Pi.single ((basisBits n).symm β) 1) i
  rw [Matrix.mulVec_diagonal]
  simp only [Pi.smul_apply, smul_eq_mul, Pi.single_apply]
  by_cases hi : i = (basisBits n).symm β
  · subst hi; simp
  · simp [hi]

theorem diagPhaseUnitary_comm_projector {m : ℕ} (rAnc : QRegister m n)
    (phase : BitAssignment n → ℂ) (hnorm : ∀ β, star (phase β) * phase β = 1) :
    (diagPhaseUnitary phase hnorm).1 * rAnc.basisOutcomeProjector 0 =
      rAnc.basisOutcomeProjector 0 * (diagPhaseUnitary phase hnorm).1 := by
  apply comm_projector_of_ket
  intro β
  rw [diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, ket_reg_projector_zero]
  by_cases h0 : ∀ i, β (rAnc i) = 0 <;> simp [h0]

/-- Parallelogram identity for Hermitian conjugation used in Kraus uncomputation lower bounds. -/
theorem conj_add_conj_eq (A : HermitianMat (Fin (2 ^ n)) ℂ)
    (B₀ B₁ : Matrix (Fin (2 ^ n)) (Fin (2 ^ n)) ℂ) :
    A.conj B₀ᴴ + A.conj B₁ᴴ =
      A.conj (sqrtHalf • (B₀ + B₁))ᴴ + A.conj (sqrtHalf • (B₀ - B₁))ᴴ := by
  ext1
  simp only [HermitianMat.mat_add, conj_apply_mat, conjTranspose_conjTranspose,
    conjTranspose_smul, star_sqrtHalf, Matrix.smul_mul, Matrix.mul_smul, conjTranspose_add,
    conjTranspose_sub, Matrix.add_mul, Matrix.mul_add, Matrix.sub_mul, Matrix.mul_sub]
  match_scalars <;> first | ring1 | linear_combination (-2 : ℂ) * sqrtHalf_mul_sqrtHalf

end KetCalculus

/-! ## Section 2: `DynamicCircuit` List Sequencing -/

section DynamicSeq

variable {Var : Type} {n a : ℕ}

/-- Sequential composition of a list of dynamic circuits (left-to-right). -/
def dynSeq : List (DynamicCircuit Var n) → DynamicCircuit Var n
  | [] => .identity
  | p :: ps => .seq p (dynSeq ps)

@[simp]
theorem dynSeq_nil : dynSeq ([] : List (DynamicCircuit Var n)) = .identity := rfl

@[simp]
theorem dynSeq_cons (p : DynamicCircuit Var n) (ps : List (DynamicCircuit Var n)) :
    dynSeq (p :: ps) = .seq p (dynSeq ps) := rfl

@[simp]
theorem count_dynSeq (g : PrimitiveGate a) (ps : List (DynamicCircuit Var n)) :
    (dynSeq ps).count g = (ps.map (DynamicCircuit.count g)).sum := by
  induction ps with
  | nil => rfl
  | cons p ps ih => simp [ih]

end DynamicSeq

/-! ## Section 3: Compositional Clean-Ancilla Simulation (`CleanSim`) -/

section CleanSimSection

variable {Var : Type} [DecidableEq Var] {n : ℕ}

/-- `Θ` does not depend on the classical variable `v`. -/
def StoreIndep (v : Var) (Θ : CQAssertion (Store Var) (2 ^ n)) : Prop :=
  ∀ (σ : Store Var) (val : ℤ), Θ (Function.update σ v val) = Θ σ

theorem storeIndep_const (v : Var) (M : Observable (Fin (2 ^ n))) :
    StoreIndep v (fun _ : Store Var ↦ M) :=
  fun _ _ ↦ rfl

theorem storeIndep_restrict {m : ℕ} (v : Var) {Θ : CQAssertion (Store Var) (2 ^ n)}
    (hΘ : StoreIndep v Θ) (r : QRegister m n) :
    StoreIndep v (Θ.restrictToZeroAncilla r) := by
  intro σ val
  apply Subtype.ext
  simp [restrictToZeroAncilla_coe, hΘ σ val]

theorem storeIndep_qAssign (v : Var) {Θ : CQAssertion (Store Var) (2 ^ n)}
    (hΘ : StoreIndep v Θ) (U : Unitary (2 ^ n)) :
    StoreIndep v (Θ.qAssign U) := by
  intro σ val
  simp [CQAssertion.qAssign_apply, hΘ σ val]

/-- `P` cleanly simulates unitary `U` with clean ancillas `rAnc` and scratch classical
variable `v`. -/
def CleanSim (v : Var) {m : ℕ} (rAnc : QRegister m n)
    (U : Unitary (2 ^ n)) (P : DynamicCircuit Var n) : Prop :=
  (U.1 * rAnc.basisOutcomeProjector 0 = rAnc.basisOutcomeProjector 0 * U.1) ∧
  (∀ Ψ, StoreIndep v Ψ → StoreIndep v (wp P.compile Ψ)) ∧
  ∀ (Θ : CQAssertion (Store Var) (2 ^ n)), StoreIndep v Θ →
    ((Θ.restrictToZeroAncilla rAnc).qAssign U).restrictToZeroAncilla rAnc ≤
      wp P.compile (Θ.restrictToZeroAncilla rAnc)

theorem CleanSim.identity {m : ℕ} (v : Var) (rAnc : QRegister m n) :
    CleanSim v rAnc 1 .identity := by
  refine ⟨by simp, fun Ψ hΨ ↦ by simpa [DynamicCircuit.compile_identity] using hΨ,
    fun Θ _ ↦ ?_⟩
  simp [restrictToZeroAncilla_idem]

theorem CleanSim.of_circuit {m : ℕ} (v : Var) (rAnc : QRegister m n) (c : Circuit n)
    (hcomm : c.eval.1 * rAnc.basisOutcomeProjector 0 = rAnc.basisOutcomeProjector 0 * c.eval.1) :
    CleanSim v rAnc c.eval (.circuit c) := by
  refine ⟨hcomm, fun Ψ hΨ ↦ ?_, fun Θ _ ↦ ?_⟩
  · rw [DynamicCircuit.compile_circuit, DynamicCircuit.wp_circuit_compile]
    exact storeIndep_qAssign v hΨ c.eval
  · rw [DynamicCircuit.compile_circuit, DynamicCircuit.wp_circuit_compile,
      qAssign_restrictToZeroAncilla_of_comm rAnc c.eval hcomm, restrictToZeroAncilla_idem]

theorem CleanSim.of_circuit_disjoint {m : ℕ} (v : Var) (rAnc : QRegister m n) (c : Circuit n)
    (hdisj : Disjoint c.support rAnc.image) :
    CleanSim v rAnc c.eval (.circuit c) :=
  CleanSim.of_circuit v rAnc c (circuit_comm_projector_of_disjoint c rAnc hdisj)

theorem CleanSim.congr {m : ℕ} {v : Var} {rAnc : QRegister m n}
    {U₁ U₂ : Unitary (2 ^ n)} {P : DynamicCircuit Var n}
    (hsim : CleanSim v rAnc U₁ P)
    (hcomm₂ : U₂.1 * rAnc.basisOutcomeProjector 0 = rAnc.basisOutcomeProjector 0 * U₂.1)
    (heq : U₁.1 * rAnc.basisOutcomeProjector 0 = U₂.1 * rAnc.basisOutcomeProjector 0) :
    CleanSim v rAnc U₂ P := by
  refine ⟨hcomm₂, hsim.2.1, fun Θ hΘ ↦ ?_⟩
  have hle := hsim.2.2 Θ hΘ
  have hq : ((Θ.restrictToZeroAncilla rAnc).qAssign U₂).restrictToZeroAncilla rAnc =
      ((Θ.restrictToZeroAncilla rAnc).qAssign U₁).restrictToZeroAncilla rAnc := by
    funext σ
    apply Subtype.ext
    let P₀ := rAnc.basisOutcomeProjector 0
    have hP₀_herm : P₀ᴴ = P₀ := QRegister.basisOutcomeProjector_conjTranspose _ 0
    have hadj : P₀ * U₁.1ᴴ = P₀ * U₂.1ᴴ := by
      have h := congrArg conjTranspose heq
      simpa [P₀, conjTranspose_mul, hP₀_herm] using h
    simp only [restrictToZeroAncilla_coe, CQAssertion.qAssign_apply,
      Observable.conj_coe, Unitary.coe_star, Matrix.star_eq_conjTranspose, conj_conj]
    rw [← Matrix.mul_assoc P₀, ← Matrix.mul_assoc P₀, hadj]
  rw [hq]
  exact hle

theorem CleanSim.seq {m : ℕ} {v : Var} {rAnc : QRegister m n}
    {U₁ U₂ : Unitary (2 ^ n)} {P₁ P₂ : DynamicCircuit Var n}
    (h₁ : CleanSim v rAnc U₁ P₁) (h₂ : CleanSim v rAnc U₂ P₂) :
    CleanSim v rAnc (U₂ * U₁) (.seq P₁ P₂) := by
  have hcomm : (U₂ * U₁).1 * rAnc.basisOutcomeProjector 0 =
      rAnc.basisOutcomeProjector 0 * (U₂ * U₁).1 := by
    simp only [Submonoid.coe_mul]
    rw [Matrix.mul_assoc, h₁.1, ← Matrix.mul_assoc, h₂.1, Matrix.mul_assoc]
  refine ⟨hcomm, fun Ψ hΨ ↦ ?_, fun Θ hΘ ↦ ?_⟩
  · simp only [DynamicCircuit.compile_seq, wp_qSeq]
    exact h₁.2.1 _ (h₂.2.1 _ hΨ)
  · simp only [DynamicCircuit.compile_seq, wp_qSeq]
    have hstep₂ := h₂.2.2 Θ hΘ
    have hmono : wp P₁.compile
        (((Θ.restrictToZeroAncilla rAnc).qAssign U₂).restrictToZeroAncilla rAnc) ≤
        wp P₁.compile (wp P₂.compile (Θ.restrictToZeroAncilla rAnc)) :=
      wp_mono P₁.compile hstep₂
    have hΘ' : StoreIndep v ((Θ.restrictToZeroAncilla rAnc).qAssign U₂) :=
      storeIndep_qAssign v (storeIndep_restrict v hΘ rAnc) U₂
    have hstep₁ := h₁.2.2 ((Θ.restrictToZeroAncilla rAnc).qAssign U₂) hΘ'
    refine le_trans ?_ (le_trans hstep₁ hmono)
    rw [qAssign_restrictToZeroAncilla_of_comm rAnc U₂ h₂.1, restrictToZeroAncilla_idem,
      ← qAssign_restrictToZeroAncilla_of_comm rAnc U₂ h₂.1, CQAssertion.qAssign_qAssign]

/-- Expand clean ancillas from a subregister `rSub` to any superset register `rAnc`
whenever `U` commutes with `P₀(rAnc)`. -/
theorem CleanSim.expand_anc {k m : ℕ} {v : Var}
    {rSub : QRegister k n} {rAnc : QRegister m n}
    {U : Unitary (2 ^ n)} {P : DynamicCircuit Var n}
    (hsub : rSub.image ⊆ rAnc.image)
    (hsim : CleanSim v rSub U P)
    (hcomm : U.1 * rAnc.basisOutcomeProjector 0 = rAnc.basisOutcomeProjector 0 * U.1) :
    CleanSim v rAnc U P := by
  refine ⟨hcomm, hsim.2.1, fun Θ hΘ ↦ ?_⟩
  have hle := hsim.2.2 (Θ.restrictToZeroAncilla rAnc) (storeIndep_restrict v hΘ rAnc)
  rw [restrictToZeroAncilla_of_subset_right Θ rSub rAnc hsub] at hle
  have hlhs : ((Θ.restrictToZeroAncilla rAnc).qAssign U).restrictToZeroAncilla rSub =
      ((Θ.restrictToZeroAncilla rAnc).qAssign U).restrictToZeroAncilla rAnc := by
    rw [qAssign_restrictToZeroAncilla_of_comm rAnc U hcomm,
      restrictToZeroAncilla_of_subset_right _ rSub rAnc hsub,
      restrictToZeroAncilla_idem]
  rw [hlhs] at hle
  exact hle

/-- Cody Jones' 4-`T` measurement-assisted Toffoli satisfies `CleanSim` on its single ancilla. -/
theorem CleanSim.of_jonesToffoli (v : Var)
    (c₁ c₂ t anc : Wire n)
    (h₁₂ : c₁ ≠ c₂) (h₁t : c₁ ≠ t) (h₂t : c₂ ≠ t)
    (h₁a : c₁ ≠ anc) (h₂a : c₂ ≠ anc) (hta : t ≠ anc) :
    CleanSim v (QRegister.singleton anc) (Circuit.TOFF c₁ c₂ t h₁₂ h₁t h₂t).eval
      (DynamicCircuit.jonesToffoli v c₁ c₂ t anc h₁₂ h₁a h₂a hta) := by
  have hcomm : (Circuit.TOFF c₁ c₂ t h₁₂ h₁t h₂t).eval.1 *
      (QRegister.singleton anc).basisOutcomeProjector 0 =
      (QRegister.singleton anc).basisOutcomeProjector 0 *
        (Circuit.TOFF c₁ c₂ t h₁₂ h₁t h₂t).eval.1 := by
    apply circuit_comm_projector_of_disjoint
    rw [Circuit.support_toffoli, QRegister.image_singleton, Finset.disjoint_singleton_right]
    simp [h₁a.symm, h₂a.symm, hta.symm]
  refine ⟨hcomm, fun Ψ _ σ val ↦ DynamicCircuit.wp_jonesToffoli_update_self
      v c₁ c₂ t anc h₁₂ h₁a h₂a hta Ψ σ val, fun Θ hΘ ↦ ?_⟩
  have h1 := DynamicCircuit.restrictToZeroAncilla_le_wp_jonesToffoli_of_update_eq
    v c₁ c₂ t anc h₁₂ h₁t h₂t h₁a h₂a hta
    (Θ.restrictToZeroAncilla (QRegister.singleton anc))
    (storeIndep_restrict v hΘ (QRegister.singleton anc))
  exact h1

/-- Temporary-AND bracketing theorem:
`andCompute c₁ c₂ a ;; P_mid ;; andUncompute v c₁ c₂ a`
cleanly simulates `T_a * U_mid * T_a` on `singleton a ++ rRest` whenever `P_mid` cleanly
simulates `U_mid` on `rRest` and `T_a * U_mid * T_a` commutes with `P₀(a)`. -/
theorem CleanSim.tempAnd_bracket {m : ℕ} (v : Var)
    (c₁ c₂ a : Wire n) (rRest : QRegister m n)
    (h₁₂ : c₁ ≠ c₂) (h₁a : c₁ ≠ a) (h₂a : c₂ ≠ a)
    (hdisj : (QRegister.singleton a).DisjointWires rRest)
    (hc₁ : c₁ ∉ rRest.image) (hc₂ : c₂ ∉ rRest.image)
    {U_mid : Unitary (2 ^ n)} {P_mid : DynamicCircuit Var n}
    (hmid : CleanSim v rRest U_mid P_mid)
    (hcomm_a :
      let T_a := (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval
      (T_a * U_mid * T_a).1 * (QRegister.singleton a).basisOutcomeProjector 0 =
        (QRegister.singleton a).basisOutcomeProjector 0 * (T_a * U_mid * T_a).1) :
    let T_a := (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval
    CleanSim v ((QRegister.singleton a).concat rRest hdisj) (T_a * U_mid * T_a)
      (.seq (DynamicCircuit.andCompute c₁ c₂ a h₁a h₂a)
        (.seq P_mid (DynamicCircuit.andUncompute v c₁ c₂ a h₁₂))) := by
  intro T_a
  have hTa_comm_rest : T_a.1 * rRest.basisOutcomeProjector 0 =
      rRest.basisOutcomeProjector 0 * T_a.1 := by
    apply circuit_comm_projector_of_disjoint
    rw [Circuit.support_toffoli, Finset.disjoint_left]
    intro w hw hmem
    simp only [Finset.mem_insert, Finset.mem_singleton] at hw
    rcases hw with rfl | rfl | rfl
    · exact hc₁ hmem
    · exact hc₂ hmem
    · exact (hdisj.apply_not_mem_right 0) (by simpa using hmem)
  have hTa_sq : T_a * T_a = 1 := by
    apply unitary_ext_ket
    intro β
    simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
      T_a, ket_TOFF, Function.update_self, Function.update_of_ne h₁a, Function.update_of_ne h₂a,
      Function.update_idem]
    have hadd : β a + β c₁ * β c₂ + β c₁ * β c₂ = β a := by
      rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
    rw [hadd, Function.update_eq_self]
  let V : Unitary (2 ^ n) := T_a * U_mid * T_a
  have hV_comm_rest : V.1 * rRest.basisOutcomeProjector 0 =
      rRest.basisOutcomeProjector 0 * V.1 := by
    dsimp only [V]
    simp only [Submonoid.coe_mul]
    rw [Matrix.mul_assoc, Matrix.mul_assoc, hTa_comm_rest, ← Matrix.mul_assoc U_mid.1,
      hmid.1, Matrix.mul_assoc (rRest.basisOutcomeProjector 0), ← Matrix.mul_assoc T_a.1,
      hTa_comm_rest, Matrix.mul_assoc, Matrix.mul_assoc]
  have hV_comm : V.1 * ((QRegister.singleton a).concat rRest hdisj).basisOutcomeProjector 0 =
      ((QRegister.singleton a).concat rRest hdisj).basisOutcomeProjector 0 * V.1 := by
    rw [basisOutcomeProjector_concat, ← Matrix.mul_assoc, hcomm_a, Matrix.mul_assoc,
      hV_comm_rest, ← Matrix.mul_assoc]
  refine ⟨hV_comm, fun Ψ _ ↦ ?_, fun Θ hΘ ↦ ?_⟩
  · simp only [DynamicCircuit.compile_seq, DynamicCircuit.andCompute,
      DynamicCircuit.compile_circuit, wp_qSeq, DynamicCircuit.wp_circuit_compile]
    apply storeIndep_qAssign
    apply hmid.2.1
    intro σ val
    exact DynamicCircuit.wp_andUncompute_update_self v c₁ c₂ a h₁₂ Ψ σ val
  · let rAll := (QRegister.singleton a).concat rRest hdisj
    let Θ₀ := Θ.restrictToZeroAncilla rAll
    let P₀a := (QRegister.singleton a).basisOutcomeProjector 0
    let C_and := (Circuit.andCompute c₁ c₂ a h₁a h₂a).eval
    have hΘ₀_indep : StoreIndep v Θ₀ := storeIndep_restrict v hΘ rAll
    have huncomp :
        (Θ₀.restrictToZeroAncilla (QRegister.singleton a)).qAssign T_a ≤
          wp (DynamicCircuit.andUncompute v c₁ c₂ a h₁₂).compile Θ₀ :=
      DynamicCircuit.qAssign_toffoli_clean_post_le_wp_andUncompute_of_update_eq
        v c₁ c₂ a h₁₂ h₁a h₂a Θ₀ hΘ₀_indep
    have hΘ₀_eq : Θ₀.restrictToZeroAncilla (QRegister.singleton a) = Θ₀ := by
      dsimp only [Θ₀, rAll]
      rw [restrictToZeroAncilla_concat, restrictToZeroAncilla_comm, restrictToZeroAncilla_idem,
        restrictToZeroAncilla_comm]
    rw [hΘ₀_eq] at huncomp
    have hTa_Θ₀_rest : (Θ₀.qAssign T_a).restrictToZeroAncilla rRest = Θ₀.qAssign T_a := by
      dsimp only [Θ₀, rAll]
      rw [restrictToZeroAncilla_concat,
        ← qAssign_restrictToZeroAncilla_of_comm rRest T_a hTa_comm_rest,
        restrictToZeroAncilla_idem]
    have hmid_step := hmid.2.2 (Θ₀.qAssign T_a) (storeIndep_qAssign v hΘ₀_indep T_a)
    rw [hTa_Θ₀_rest] at hmid_step
    have hstep2 : (((Θ₀.qAssign T_a).qAssign U_mid).restrictToZeroAncilla rRest) ≤
        wp (.qSeq P_mid.compile (DynamicCircuit.andUncompute v c₁ c₂ a h₁₂).compile) Θ₀ := by
      rw [wp_qSeq]
      exact le_trans hmid_step (wp_mono P_mid.compile huncomp)
    have hmid_lhs : ((Θ₀.qAssign T_a).qAssign U_mid).restrictToZeroAncilla rRest =
        Θ₀.qAssign (T_a * U_mid) := by
      rw [← qAssign_restrictToZeroAncilla_of_comm rRest U_mid hmid.1, hTa_Θ₀_rest,
        CQAssertion.qAssign_qAssign]
    rw [hmid_lhs] at hstep2
    have hstep3 : (Θ₀.qAssign (T_a * U_mid)).qAssign C_and ≤
        wp (DynamicCircuit.seq (DynamicCircuit.andCompute c₁ c₂ a h₁a h₂a)
          (DynamicCircuit.seq P_mid (DynamicCircuit.andUncompute v c₁ c₂ a h₁₂))).compile Θ₀ := by
      simp only [DynamicCircuit.compile_seq, DynamicCircuit.andCompute,
        DynamicCircuit.compile_circuit, wp_qSeq, DynamicCircuit.wp_circuit_compile]
      exact CQAssertion.qAssign_mono C_and hstep2
    have hP₀a_eq : P₀a * (T_a * U_mid * C_and).1 = P₀a * V.1 := by
      have hTa_sq_val : T_a.1 * T_a.1 = 1 := congrArg Subtype.val hTa_sq
      have hkey : P₀a * T_a.1 * C_and.1 = P₀a :=
        projector_zero_mul_toffoli_mul_andCompute c₁ c₂ a h₁₂ h₁a h₂a
      calc P₀a * (T_a * U_mid * C_and).1
          = P₀a * (T_a.1 * U_mid.1) * C_and.1 := by simp [Matrix.mul_assoc]
        _ = P₀a * (T_a.1 * U_mid.1 * (T_a.1 * T_a.1)) * C_and.1 := by
            rw [hTa_sq_val, Matrix.mul_one]
        _ = (P₀a * V.1) * (T_a.1 * C_and.1) := by
            dsimp only [V]; simp [Matrix.mul_assoc]
        _ = (V.1 * P₀a) * (T_a.1 * C_and.1) := by rw [← hcomm_a]
        _ = V.1 * (P₀a * T_a.1 * C_and.1) := by simp [Matrix.mul_assoc]
        _ = V.1 * P₀a := by rw [hkey]
        _ = P₀a * V.1 := hcomm_a
    have heq_lhs : (Θ₀.qAssign V).restrictToZeroAncilla rAll =
        (Θ₀.qAssign (T_a * U_mid)).qAssign C_and := by
      have hV_id : (Θ₀.qAssign V).restrictToZeroAncilla rAll = Θ₀.qAssign V := by
        rw [← qAssign_restrictToZeroAncilla_of_comm rAll V hV_comm]
        dsimp only [Θ₀]; rw [restrictToZeroAncilla_idem]
      rw [hV_id, CQAssertion.qAssign_qAssign]
      funext σ
      apply Subtype.ext
      have hP₀a_herm : P₀aᴴ = P₀a := QRegister.basisOutcomeProjector_conjTranspose _ 0
      have hadj : (T_a * U_mid * C_and).1ᴴ * P₀a = V.1ᴴ * P₀a := by
        have h := congrArg conjTranspose hP₀a_eq
        simpa [conjTranspose_mul, hP₀a_herm] using h
      have hΘ₀_mat : (Θ₀ σ).1 = (Θ₀ σ).1.conj P₀a := by
        have := congrArg (fun x ↦ (x σ).1) hΘ₀_eq
        simpa [restrictToZeroAncilla_coe] using this.symm
      simp only [CQAssertion.qAssign_apply, Observable.conj_coe, Unitary.coe_star,
        Matrix.star_eq_conjTranspose]
      rw [hΘ₀_mat, conj_conj, conj_conj, hadj]
    rw [heq_lhs]
    exact hstep3

/-! ## Section 4: Single-Var Recursive `X`-Basis Uncomputation (`measureBatchUncompute`) -/

/-- Recursive `X`-basis measurement + classical-control-flow branching over a single variable `v`.
Measures each wire `wires 0, ..., wires (w-1)` in the `X` basis, resets measured `1`s to `|0⟩`
via `X`, and invokes `leaf mask` on the collected measurement mask `mask : Fin w → ZMod 2`.
Uses `0` `T` gates and `0` `TOFF` gates outside `leaf`. -/
def measureBatchUncompute (v : Var) :
    ∀ (w : ℕ), (Fin w → Wire n) →
      ((Fin w → ZMod 2) → DynamicCircuit Var n) → DynamicCircuit Var n
  | 0, _, leaf => leaf Fin.elim0
  | w + 1, wires, leaf =>
      .seq (.circuit (Circuit.H (wires 0)))
        (.seq (.measure v (QRegister.singleton (wires 0)))
          (.qIf (fun σ ↦ σ v = 1)
            (.seq (.circuit (Circuit.X (wires 0)))
              (measureBatchUncompute v w (fun i ↦ wires i.succ)
                (fun m ↦ leaf (Fin.cons 1 m))))
            (measureBatchUncompute v w (fun i ↦ wires i.succ)
              (fun m ↦ leaf (Fin.cons 0 m)))))

omit [DecidableEq Var] in
/-- Gate-count bound for `measureBatchUncompute`: for any gate other than `H` and `X`
(in particular `T` and `TOFF`), the worst-case count is bounded by the leaf bound `B`. -/
theorem count_measureBatchUncompute_le {a : ℕ} (v : Var) (g : PrimitiveGate a)
    (hH : (⟨1, PrimitiveGate.H⟩ : Σ b, PrimitiveGate b) ≠ ⟨a, g⟩)
    (hX : (⟨1, PrimitiveGate.X⟩ : Σ b, PrimitiveGate b) ≠ ⟨a, g⟩)
    (w : ℕ) (wires : Fin w → Wire n)
    (leaf : (Fin w → ZMod 2) → DynamicCircuit Var n) (B : ℕ)
    (hleaf : ∀ m, (leaf m).count g ≤ B) :
    (measureBatchUncompute v w wires leaf).count g ≤ B := by
  induction w with
  | zero => exact hleaf Fin.elim0
  | succ w ih =>
      simp only [measureBatchUncompute, DynamicCircuit.count, Circuit.count_gate,
        ite_eq_right hH, ite_eq_right hX, zero_add]
      exact max_le (ih _ _ (fun m ↦ hleaf (Fin.cons 1 m)))
        (ih _ _ (fun m ↦ hleaf (Fin.cons 0 m)))

omit [DecidableEq Var] in
theorem count_measureBatchUncompute_t_le (v : Var) (w : ℕ) (wires : Fin w → Wire n)
    (leaf : (Fin w → ZMod 2) → DynamicCircuit Var n) (B : ℕ)
    (hleaf : ∀ m, (leaf m).count PrimitiveGate.T ≤ B) :
    (measureBatchUncompute v w wires leaf).count PrimitiveGate.T ≤ B :=
  count_measureBatchUncompute_le v PrimitiveGate.T (by decide) (by decide) w wires leaf B hleaf

omit [DecidableEq Var] in
theorem count_measureBatchUncompute_toff_zero (v : Var) (w : ℕ) (wires : Fin w → Wire n)
    (leaf : (Fin w → ZMod 2) → DynamicCircuit Var n)
    (hleaf : ∀ m, (leaf m).count PrimitiveGate.TOFF = 0) :
    (measureBatchUncompute v w wires leaf).count PrimitiveGate.TOFF = 0 :=
  Nat.eq_zero_of_le_zero <|
    count_measureBatchUncompute_le v PrimitiveGate.TOFF (by decide) (by decide) w wires leaf 0
      (fun m ↦ (hleaf m).le)

theorem storeIndep_wp_measureBatchUncompute (v : Var) (w : ℕ) (wires : Fin w → Wire n)
    (leaf : (Fin w → ZMod 2) → DynamicCircuit Var n)
    (hleaf : ∀ m Ψ, StoreIndep v Ψ → StoreIndep v (wp (leaf m).compile Ψ))
    (Ψ : CQAssertion (Store Var) (2 ^ n)) (hΨ : StoreIndep v Ψ) :
    StoreIndep v (wp (measureBatchUncompute v w wires leaf).compile Ψ) := by
  cases w with
  | zero => exact hleaf Fin.elim0 Ψ hΨ
  | succ w =>
      intro σ val
      simp only [measureBatchUncompute, DynamicCircuit.compile_seq, DynamicCircuit.compile_circuit,
        DynamicCircuit.compile_measure, DynamicCircuit.compile_qIf, wp_qSeq,
        DynamicCircuit.wp_circuit_compile, wp_qMeasure, QProg.measureRegister]
      apply Subtype.ext
      have hsubst (o : Fin 2) :
          Store.subst (Function.update σ v val) v (↑o.1) = Store.subst σ v (↑o.1) := by
        funext y
        by_cases hy : y = v
        · subst hy; simp [Store.subst]
        · simp [Store.subst, hy]
      simp only [CQAssertion.qAssign_apply, Observable.conj_coe, CQAssertion.qMeasure_coe]
      congr 1
      apply Finset.sum_congr rfl
      intro o _
      rw [hsubst o]

/-- Bit-vector XOR involution `|β⟩ ↦ |β with rData[j] ^= f(β)[j]⟩` when `f` does not depend on
wires in `rData.image`. -/
noncomputable def xorLoadFn {w : ℕ} (rData : QRegister w n)
    (f : BitAssignment n → Fin w → ZMod 2) (β : BitAssignment n) : BitAssignment n :=
  fun q ↦ if h : ∃ i : Fin w, rData i = q then β q + f β (Classical.choose h) else β q

theorem xorLoadFn_apply_reg {w : ℕ} (rData : QRegister w n)
    (f : BitAssignment n → Fin w → ZMod 2) (β : BitAssignment n) (i : Fin w) :
    xorLoadFn rData f β (rData i) = β (rData i) + f β i := by
  unfold xorLoadFn
  split_ifs with h
  · rw [rData.wires.injective (Classical.choose_spec h)]
  · exact absurd ⟨i, rfl⟩ h

theorem xorLoadFn_apply_outside {w : ℕ} (rData : QRegister w n)
    (f : BitAssignment n → Fin w → ZMod 2) (β : BitAssignment n) (q : Wire n)
    (hq : q ∉ rData.image) :
    xorLoadFn rData f β q = β q := by
  have hnex : ¬ ∃ i : Fin w, rData i = q := by
    intro ⟨i, hi⟩
    exact hq (by rw [QRegister.mem_image]; exact ⟨i, hi⟩)
  simp [xorLoadFn, hnex]

theorem xorLoadFn_invol {w : ℕ} (rData : QRegister w n)
    (f : BitAssignment n → Fin w → ZMod 2)
    (hf : ∀ β₁ β₂, (∀ q, q ∉ rData.image → β₁ q = β₂ q) → f β₁ = f β₂)
    (β : BitAssignment n) :
    xorLoadFn rData f (xorLoadFn rData f β) = β := by
  have hfeq : f (xorLoadFn rData f β) = f β :=
    hf _ _ (fun q hq ↦ xorLoadFn_apply_outside rData f β q hq)
  funext q
  by_cases hq : q ∈ rData.image
  · rw [QRegister.mem_image] at hq
    obtain ⟨i, rfl⟩ := hq
    rw [xorLoadFn_apply_reg, xorLoadFn_apply_reg, hfeq, add_assoc, CharTwo.add_self_eq_zero,
      add_zero]
  · rw [xorLoadFn_apply_outside _ _ _ _ hq, xorLoadFn_apply_outside _ _ _ _ hq]

/-- Self-inverse unitary XOR-loading `f(β)` into `rData`. -/
noncomputable def xorLoadUnitary {w : ℕ} (rData : QRegister w n)
    (f : BitAssignment n → Fin w → ZMod 2)
    (hf : ∀ β₁ β₂, (∀ q, q ∉ rData.image → β₁ q = β₂ q) → f β₁ = f β₂) : Unitary (2 ^ n) :=
  involUnitary (xorLoadFn rData f) (xorLoadFn_invol rData f hf)

/-- Diagonal phase unitary `|β⟩ ↦ (-1)^{∑ j, mask j * f β j} |β⟩`. -/
noncomputable def maskPhaseUnitary {w : ℕ} (f : BitAssignment n → Fin w → ZMod 2)
    (mask : Fin w → ZMod 2) : Unitary (2 ^ n) :=
  diagPhaseUnitary (fun β ↦ bitSign (∑ j : Fin w, mask j * f β j))
    (fun β ↦ by rw [star_bitSign, bitSign_mul_self])

private theorem singleBit_kraus_sum (q : Wire n) (f₀ : BitAssignment n → ZMod 2)
    (hf₀ : ∀ β₁ β₂, (∀ p, p ≠ q → β₁ p = β₂ p) → f₀ β₁ = f₀ β₂) :
    let P₀ := (QRegister.singleton q).basisOutcomeProjector 0
    let P₁ := (QRegister.singleton q).basisOutcomeProjector 1
    let Z₀ := diagPhaseUnitary (fun β ↦ bitSign (f₀ β))
      (fun β ↦ by rw [star_bitSign, bitSign_mul_self])
    let L₀ := P₀ * (Circuit.H q).eval.1
    let L₁ := Z₀.1 * (Circuit.X q).eval.1 * P₁ * (Circuit.H q).eval.1
    let U₀ := involUnitary (fun β ↦ Function.update β q (β q + f₀ β)) (fun β ↦ by
      have hf' : f₀ (Function.update β q (β q + f₀ β)) = f₀ β :=
        hf₀ _ _ (fun p hp ↦ Function.update_of_ne hp _ _)
      rw [hf', Function.update_self, Function.update_idem, add_assoc,
        CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self])
    sqrtHalf • (L₀ + L₁) = P₀ * U₀.1 := by
  dsimp only
  apply matrix_ext_ket
  intro β
  have hf_upd (b : ZMod 2) : f₀ (Function.update β q b) = f₀ β :=
    hf₀ _ _ (fun p hp ↦ Function.update_of_ne hp _ _)
  simp only [Matrix.smul_mulVec, Matrix.add_mulVec, ← Matrix.mulVec_mulVec,
    ket_H, ket_X, diagPhaseUnitary_mulVec_ket, involUnitary_mulVec_ket,
    Matrix.mulVec_smul, Matrix.mulVec_add, ket_singleton_projector,
    Fin.val_zero, Fin.val_one, Nat.cast_zero, Nat.cast_one,
    Function.update_self, Function.update_idem, one_ne_zero, zero_ne_one, ↓reduceIte,
    Matrix.mulVec_zero, smul_zero, add_zero, zero_add, hf_upd]
  have h11 : (1 : ZMod 2) + 1 = 0 := rfl
  rcases bit_cases (β q) with hq | hq <;> rcases bit_cases (f₀ β) with hf | hf <;>
    simp only [hq, hf, h11, bitSign, add_zero, zero_add, one_ne_zero, ↓reduceIte,
      smul_add, smul_smul, one_smul]
  · match_scalars; linear_combination 2 * sqrtHalf_mul_sqrtHalf
  · match_scalars; ring
  · match_scalars; ring
  · match_scalars; linear_combination 2 * sqrtHalf_mul_sqrtHalf

/-- Core inductive theorem for Single-Var `measureBatchUncompute`:
if for every mask `m`, `leaf m` cleanly simulates `Z_extra * maskPhaseUnitary f m` on `rRest`
(where `Z_extra` is diagonal and independent of `rData`), then `measureBatchUncompute`
uncomputes `rData` holding `f(β)` to `|0⟩` and applies `Z_extra`. -/
theorem measureBatchUncompute_le_wp_aux {m : ℕ} (v : Var) :
    ∀ (w : ℕ) (rData : QRegister w n) (rRest : QRegister m n)
      (hdisj : rData.DisjointWires rRest)
      (f : BitAssignment n → Fin w → ZMod 2)
      (hf : ∀ β₁ β₂, (∀ q, q ∉ rData.image → β₁ q = β₂ q) → f β₁ = f β₂)
      (zPhase : BitAssignment n → ℂ)
      (hzNorm : ∀ β, star (zPhase β) * zPhase β = 1)
      (_hzIndep : ∀ β₁ β₂, (∀ q, q ∉ rData.image → β₁ q = β₂ q) → zPhase β₁ = zPhase β₂)
      (leaf : (Fin w → ZMod 2) → DynamicCircuit Var n)
      (_hleaf : ∀ mask, CleanSim v rRest
        (diagPhaseUnitary zPhase hzNorm * maskPhaseUnitary f mask) (leaf mask))
      (Θ : CQAssertion (Store Var) (2 ^ n)) (_hΘ : StoreIndep v Θ),
      ((Θ.restrictToZeroAncilla (rData.concat rRest hdisj)).qAssign
          (diagPhaseUnitary zPhase hzNorm)).qAssign (xorLoadUnitary rData f hf) ≤
        wp (measureBatchUncompute v w rData leaf).compile
          (Θ.restrictToZeroAncilla (rData.concat rRest hdisj))
  | 0, rData, rRest, hdisj, f, hf, zPhase, hzNorm, hzIndep, leaf, hleaf, Θ, hΘ => by
      let rAll := rData.concat rRest hdisj
      let Θ₀ := Θ.restrictToZeroAncilla rAll
      have hmask0 : maskPhaseUnitary f Fin.elim0 = 1 := by
        apply unitary_ext_ket
        intro β
        rw [maskPhaseUnitary, diagPhaseUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec]
        simp [bitSign]
      have hxor0 : xorLoadUnitary rData f hf = 1 := by
        apply unitary_ext_ket
        intro β
        rw [xorLoadUnitary, involUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec]
        apply congrArg ket
        funext q
        have hnot : q ∉ rData.image := by simp [QRegister.image]
        exact xorLoadFn_apply_outside rData f β q hnot
      have hsub_rest : rRest.image ⊆ rAll.image := by
        intro q hq
        rw [QRegister.mem_image] at hq ⊢
        obtain ⟨j, rfl⟩ := hq
        exact ⟨Fin.natAdd 0 j, QRegister.concat_apply_right rData rRest hdisj j⟩
      have hΘ₀_rest : Θ₀.restrictToZeroAncilla rRest = Θ₀ :=
        restrictToZeroAncilla_of_subset_right Θ rRest rAll hsub_rest
      have hsim0 := (hleaf Fin.elim0).2.2 Θ₀ (storeIndep_restrict v hΘ rAll)
      rw [hmask0, mul_one, hΘ₀_rest] at hsim0
      have hcomm_z : (Θ₀.qAssign (diagPhaseUnitary zPhase hzNorm)).restrictToZeroAncilla rRest =
          Θ₀.qAssign (diagPhaseUnitary zPhase hzNorm) := by
        rw [← qAssign_restrictToZeroAncilla_of_comm rRest _
          (diagPhaseUnitary_comm_projector rRest zPhase hzNorm), hΘ₀_rest]
      rw [hcomm_z] at hsim0
      simpa only [measureBatchUncompute, hxor0, CQAssertion.qAssign_one] using hsim0
  | w + 1, rData, rRest, hdisj, f, hf, zPhase, hzNorm, hzIndep, leaf, hleaf, Θ, hΘ => by
      let q₀ : Wire n := rData 0
      let rTail : QRegister w n := ⟨⟨fun i ↦ rData i.succ,
        fun i j hij ↦ Fin.succ_injective _ (rData.wires.injective hij)⟩⟩
      have hq₀_not_tail : q₀ ∉ rTail.image := by
        intro hmem
        rw [QRegister.mem_image] at hmem
        obtain ⟨i, hi⟩ := hmem
        exact (Fin.succ_ne_zero i) (rData.wires.injective hi)
      have hdisj_tail : rTail.DisjointWires rRest :=
        hdisj.compose_left ⟨⟨Fin.succ, Fin.succ_injective _⟩⟩
      have htail_sub : rTail.image ⊆ rData.image := by
        intro q hq
        rw [QRegister.mem_image] at hq ⊢
        obtain ⟨i, rfl⟩ := hq
        exact ⟨i.succ, rfl⟩
      have hq₀_sub : (QRegister.singleton q₀).image ⊆ rData.image := by
        intro q hq
        simp only [QRegister.image_singleton, Finset.mem_singleton] at hq
        subst hq
        rw [QRegister.mem_image]
        exact ⟨0, rfl⟩
      let rAll := rData.concat rRest hdisj
      let rAllTail := rTail.concat rRest hdisj_tail
      let Θ₀ := Θ.restrictToZeroAncilla rAll
      have hΘ₀_indep : StoreIndep v Θ₀ := storeIndep_restrict v hΘ rAll
      have hΘ₀_tail : Θ₀.restrictToZeroAncilla rAllTail = Θ₀ := by
        apply restrictToZeroAncilla_of_subset_right
        intro q hq
        rw [QRegister.mem_image] at hq ⊢
        obtain ⟨i, rfl⟩ := hq
        refine Fin.addCases ?_ ?_ i
        · intro i'
          refine ⟨Fin.castAdd m i'.succ, ?_⟩
          simp only [rAll, rAllTail, QRegister.concat_apply_left]; rfl
        · intro j
          refine ⟨Fin.natAdd (w + 1) j, ?_⟩
          simp only [rAll, rAllTail, QRegister.concat_apply_right]
      have hΘ₀_q₀ : Θ₀.restrictToZeroAncilla (QRegister.singleton q₀) = Θ₀ := by
        apply restrictToZeroAncilla_of_subset_right
        intro q hq
        simp only [QRegister.image_singleton, Finset.mem_singleton] at hq
        subst hq
        rw [QRegister.mem_image]
        exact ⟨Fin.castAdd m 0, by simp [rAll, q₀]⟩
      let fTail : BitAssignment n → Fin w → ZMod 2 := fun β i ↦ f β i.succ
      let f₀ : BitAssignment n → ZMod 2 := fun β ↦ f β 0
      -- `f` ignores `rData.image` and `rTail.image ⊆ rData.image`, so `fTail` ignores `rTail`.
      have hfTail : ∀ β₁ β₂, (∀ q, q ∉ rTail.image → β₁ q = β₂ q) → fTail β₁ = fTail β₂ := by
        intro β₁ β₂ hβ
        funext i
        have h := hf β₁ β₂ (fun q hq ↦ hβ q (fun ht ↦ hq (htail_sub ht)))
        exact congrFun h i.succ
      have hf₀_indep : ∀ β₁ β₂, (∀ q, q ∉ rData.image → β₁ q = β₂ q) → f₀ β₁ = f₀ β₂ := by
        intro β₁ β₂ hβ
        exact congrFun (hf β₁ β₂ hβ) 0
      have hf₀_q₀ : ∀ β₁ β₂, (∀ p, p ≠ q₀ → β₁ p = β₂ p) → f₀ β₁ = f₀ β₂ := by
        intro β₁ β₂ hβ
        exact hf₀_indep β₁ β₂ (fun q hq ↦ hβ q (fun heq ↦ hq (hq₀_sub (by simp [heq]))))
      have hzIndep_tail : ∀ β₁ β₂, (∀ q, q ∉ rTail.image → β₁ q = β₂ q) →
          zPhase β₁ = zPhase β₂ :=
        fun β₁ β₂ hβ ↦ hzIndep β₁ β₂ (fun q hq ↦ hβ q (fun ht ↦ hq (htail_sub ht)))
      let zPhase1 : BitAssignment n → ℂ := fun β ↦ zPhase β * bitSign (f₀ β)
      have hzNorm1 : ∀ β, star (zPhase1 β) * zPhase1 β = 1 := by
        intro β
        dsimp only [zPhase1]
        rw [star_mul, star_bitSign]
        calc bitSign (f₀ β) * star (zPhase β) * (zPhase β * bitSign (f₀ β))
            = (star (zPhase β) * zPhase β) * (bitSign (f₀ β) * bitSign (f₀ β)) := by ring
          _ = 1 := by rw [hzNorm β, bitSign_mul_self, mul_one]
      have hzIndep1_tail : ∀ β₁ β₂, (∀ q, q ∉ rTail.image → β₁ q = β₂ q) →
          zPhase1 β₁ = zPhase1 β₂ := by
        intro β₁ β₂ hβ
        dsimp only [zPhase1]
        rw [hzIndep_tail β₁ β₂ hβ,
          hf₀_indep β₁ β₂ (fun q hq ↦ hβ q (fun ht ↦ hq (htail_sub ht)))]
      have hleaf0 : ∀ mask, CleanSim v rRest
          (diagPhaseUnitary zPhase hzNorm * maskPhaseUnitary fTail mask)
          (leaf (Fin.cons 0 mask)) := by
        intro mask
        have heq : maskPhaseUnitary f (Fin.cons 0 mask) = maskPhaseUnitary fTail mask := by
          apply unitary_ext_ket
          intro β
          simp [maskPhaseUnitary, diagPhaseUnitary_mulVec_ket, Fin.sum_univ_succ, fTail]
        rw [← heq]
        exact hleaf (Fin.cons 0 mask)
      have hleaf1 : ∀ mask, CleanSim v rRest
          (diagPhaseUnitary zPhase1 hzNorm1 * maskPhaseUnitary fTail mask)
          (leaf (Fin.cons 1 mask)) := by
        intro mask
        have heq : diagPhaseUnitary zPhase hzNorm * maskPhaseUnitary f (Fin.cons 1 mask) =
            diagPhaseUnitary zPhase1 hzNorm1 * maskPhaseUnitary fTail mask := by
          apply unitary_ext_ket
          intro β
          simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, maskPhaseUnitary,
            diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, smul_smul, Fin.sum_univ_succ,
            Fin.cons_zero, Fin.cons_succ, one_mul, bitSign_add, zPhase1, f₀, fTail]
          congr 1; ring
        rw [← heq]
        exact hleaf (Fin.cons 1 mask)
      -- Apply IH to branch 0 and branch 1 with postcondition Θ₀
      have hbr0 := measureBatchUncompute_le_wp_aux v w rTail rRest hdisj_tail fTail hfTail
        zPhase hzNorm hzIndep_tail (fun m ↦ leaf (Fin.cons 0 m)) hleaf0 Θ₀ hΘ₀_indep
      have hbr1 := measureBatchUncompute_le_wp_aux v w rTail rRest hdisj_tail fTail hfTail
        zPhase1 hzNorm1 hzIndep1_tail (fun m ↦ leaf (Fin.cons 1 m)) hleaf1 Θ₀ hΘ₀_indep
      rw [hΘ₀_tail] at hbr0 hbr1
      -- Let Z_extra = diagPhaseUnitary zPhase, Z₀ = diagPhaseUnitary (bitSign ∘ f₀),
      -- U_tail = xorLoadUnitary rTail fTail, U₀ = single-wire XOR on q₀
      let Z_e := diagPhaseUnitary zPhase hzNorm
      let Z₀ := diagPhaseUnitary (fun β ↦ bitSign (f₀ β))
        (fun β ↦ by rw [star_bitSign, bitSign_mul_self])
      let U_tail := xorLoadUnitary rTail fTail hfTail
      let U₀ := involUnitary (fun β ↦ Function.update β q₀ (β q₀ + f₀ β)) (fun β ↦ by
        have hf' : f₀ (Function.update β q₀ (β q₀ + f₀ β)) = f₀ β :=
          hf₀_q₀ _ _ (fun p hp ↦ Function.update_of_ne hp _ _)
        rw [hf', Function.update_self, Function.update_idem, add_assoc,
          CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self])
      have hZ1_eq : diagPhaseUnitary zPhase1 hzNorm1 = Z_e * Z₀ := by
        apply unitary_ext_ket
        intro β
        rw [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, diagPhaseUnitary_mulVec_ket,
          diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, diagPhaseUnitary_mulVec_ket, smul_smul]
        dsimp only [zPhase1]; rw [mul_comm]
      have hZ₀_comm_tail : Z₀ * U_tail = U_tail * Z₀ := by
        apply unitary_ext_ket
        intro β
        have hf' : f₀ (xorLoadFn rTail fTail β) = f₀ β :=
          hf₀_indep _ _ (fun q hq ↦ xorLoadFn_apply_outside rTail fTail β q
            (fun ht ↦ hq (htail_sub ht)))
        dsimp only [Z₀, U_tail]
        rw [Submonoid.coe_mul, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ← Matrix.mulVec_mulVec,
          xorLoadUnitary, involUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket,
          diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, involUnitary_mulVec_ket, hf']
      have hU_load_eq : xorLoadUnitary rData f hf = U_tail * U₀ := by
        apply unitary_ext_ket
        intro β
        have hq₀_mem : q₀ ∈ rData.image := by rw [QRegister.mem_image]; exact ⟨0, rfl⟩
        have hf' : fTail (Function.update β q₀ (β q₀ + f₀ β)) = fTail β := by
          funext i
          refine congrFun (hf _ _ (fun q hq ↦ ?_)) i.succ
          have hne : q ≠ q₀ := fun heq ↦ hq (heq ▸ hq₀_mem)
          exact Function.update_of_ne hne _ _
        rw [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
        dsimp only [U_tail, U₀]
        simp only [xorLoadUnitary, involUnitary_mulVec_ket]
        congr 1
        funext q
        by_cases hq : q ∈ rData.image
        · rw [QRegister.mem_image] at hq
          obtain ⟨i, rfl⟩ := hq
          refine Fin.cases ?_ ?_ i
          · rw [xorLoadFn_apply_reg, show rData 0 = q₀ from rfl,
              xorLoadFn_apply_outside _ _ _ _ hq₀_not_tail, Function.update_self]
          · intro j
            have hne : rTail j ≠ q₀ := fun heq ↦ hq₀_not_tail
              (by rw [← heq, QRegister.mem_image]; exact ⟨j, rfl⟩)
            rw [xorLoadFn_apply_reg, show rData j.succ = rTail j from rfl,
              xorLoadFn_apply_reg, Function.update_of_ne hne, congrFun hf' j]
        · have hnot_tail : q ∉ rTail.image := fun ht ↦ hq (htail_sub ht)
          have hne : q ≠ q₀ := fun heq ↦ hq (heq.symm ▸ hq₀_mem)
          rw [xorLoadFn_apply_outside _ _ _ _ hq, xorLoadFn_apply_outside _ _ _ _ hnot_tail,
            Function.update_of_ne hne]
      -- Compute wp of the full step H(q₀) ;; measure v q₀ ;; qIf ...
      let Ψ_base := (Θ₀.qAssign Z_e).qAssign U_tail
      have hΨ_base_q₀ : Ψ_base.restrictToZeroAncilla (QRegister.singleton q₀) = Ψ_base := by
        have hZ_e_q₀ : Z_e.1 * (QRegister.singleton q₀).basisOutcomeProjector 0 =
            (QRegister.singleton q₀).basisOutcomeProjector 0 * Z_e.1 :=
          diagPhaseUnitary_comm_projector _ _ _
        have hUt_q₀ : U_tail.1 * (QRegister.singleton q₀).basisOutcomeProjector 0 =
            (QRegister.singleton q₀).basisOutcomeProjector 0 * U_tail.1 := by
          apply comm_projector_of_ket
          intro β
          dsimp only [U_tail]
          rw [xorLoadUnitary, involUnitary_mulVec_ket, ket_reg_projector_zero]
          have hbit : xorLoadFn rTail fTail β q₀ = β q₀ :=
            xorLoadFn_apply_outside rTail fTail β q₀ hq₀_not_tail
          simp [hbit]
        dsimp only [Ψ_base]
        rw [← qAssign_restrictToZeroAncilla_of_comm (QRegister.singleton q₀) U_tail hUt_q₀,
          ← qAssign_restrictToZeroAncilla_of_comm (QRegister.singleton q₀) Z_e hZ_e_q₀, hΘ₀_q₀]
      have hbr1' : (Ψ_base.qAssign Z₀).qAssign (Circuit.X q₀).eval ≤
          wp (.qSeq (Circuit.X q₀).compile
            (measureBatchUncompute v w rTail (fun m ↦ leaf (Fin.cons 1 m))).compile) Θ₀ := by
        rw [wp_qSeq, DynamicCircuit.wp_circuit_compile]
        refine le_trans ?_ (CQAssertion.qAssign_mono (Circuit.X q₀).eval hbr1)
        dsimp only [Ψ_base]
        rw [hZ1_eq]
        rw [show xorLoadUnitary rTail fTail hfTail = U_tail from rfl]
        simp only [CQAssertion.qAssign_qAssign, mul_assoc]
        have heq_u : Z_e * (U_tail * (Z₀ * (Circuit.X q₀).eval)) =
            Z_e * (Z₀ * (U_tail * (Circuit.X q₀).eval)) := by
          rw [← mul_assoc U_tail Z₀, ← hZ₀_comm_tail, mul_assoc Z₀ U_tail]
        rw [heq_u]
      have hPsi_indep : StoreIndep v Ψ_base :=
        storeIndep_qAssign v (storeIndep_qAssign v hΘ₀_indep Z_e) U_tail
      -- Pointwise matrix inequality at every store σ
      intro σ
      apply Subtype.coe_le_coe.mp
      let P₀ := (QRegister.singleton q₀).basisOutcomeProjector 0
      let P₁ := (QRegister.singleton q₀).basisOutcomeProjector 1
      let H₀ := (Circuit.H q₀).eval.1
      let X₀ := (Circuit.X q₀).eval.1
      let L₀ := P₀ * H₀
      let L₁ := Z₀.1 * X₀ * P₁ * H₀
      have hwp_ge :
          (Ψ_base σ).1.conj L₀ᴴ + (Ψ_base σ).1.conj L₁ᴴ ≤
            (wp (measureBatchUncompute v (w + 1) rData leaf).compile Θ₀ σ).1 := by
        have hsubst0 : σ.subst v 0 = Function.update σ v 0 := by
          funext y; simp [Store.subst, Function.update]
        have hsubst1 : σ.subst v 1 = Function.update σ v 1 := by
          funext y; simp [Store.subst, Function.update]
        let Pbr0 := (measureBatchUncompute v w rTail (fun m ↦ leaf (Fin.cons 0 m))).compile
        let Pbr1 := QProg.qSeq (Circuit.X q₀).compile
          (measureBatchUncompute v w rTail (fun m ↦ leaf (Fin.cons 1 m))).compile
        have hmeas_eq :
            (wp (.qSeq (QProg.measureRegister v (QRegister.singleton q₀))
                (.qIf (fun σ' ↦ σ' v = 1) Pbr1 Pbr0)) Θ₀ σ).1 =
              (wp Pbr0 Θ₀ (Function.update σ v 0)).1.conj P₀ᴴ +
                (wp Pbr1 Θ₀ (Function.update σ v 1)).1.conj P₁ᴴ := by
          simp only [wp, QProg.measureRegister, CQAssertion.qMeasure_coe]
          change ∑ o : Fin 2, _ = _
          rw [Fin.sum_univ_two]
          simp [hsubst0, hsubst1,
            QRegister.computationalBasisMeasurement_apply, P₀, P₁]
        have hfull_eq :
            (wp (measureBatchUncompute v (w + 1) rData leaf).compile Θ₀ σ).1 =
              ((wp Pbr0 Θ₀ (Function.update σ v 0)).1).conj (H₀ᴴ * P₀ᴴ) +
                ((wp Pbr1 Θ₀ (Function.update σ v 1)).1).conj (H₀ᴴ * P₁ᴴ) := by
          change (wp (Circuit.H q₀).compile
            (wp (.qSeq (QProg.measureRegister v (QRegister.singleton q₀))
              (.qIf (fun σ' ↦ σ' v = 1) Pbr1 Pbr0)) Θ₀) σ).1 = _
          rw [DynamicCircuit.wp_circuit_compile]
          simp only [CQAssertion.qAssign_apply, Observable.conj_coe, Unitary.coe_star,
            Matrix.star_eq_conjTranspose]
          rw [hmeas_eq, map_add, conj_conj, conj_conj]
        rw [hfull_eq]
        have h0_le : (Ψ_base (Function.update σ v 0)).1 ≤
            (wp Pbr0 Θ₀ (Function.update σ v 0)).1 := hbr0 (Function.update σ v 0)
        have h1_le : (((Ψ_base.qAssign Z₀).qAssign (Circuit.X q₀).eval)
              (Function.update σ v 1)).1 ≤
            (wp Pbr1 Θ₀ (Function.update σ v 1)).1 := hbr1' (Function.update σ v 1)
        have h0_conj : (Ψ_base σ).1.conj L₀ᴴ ≤
            ((wp Pbr0 Θ₀ (Function.update σ v 0)).1).conj (H₀ᴴ * P₀ᴴ) := by
          rw [← hPsi_indep σ 0]
          have : L₀ᴴ = H₀ᴴ * P₀ᴴ := by simp [L₀, conjTranspose_mul]
          rw [this]
          exact HermitianMat.conj_mono' h0_le
        have h1_conj : (Ψ_base σ).1.conj L₁ᴴ ≤
            ((wp Pbr1 Θ₀ (Function.update σ v 1)).1).conj (H₀ᴴ * P₁ᴴ) := by
          have hl1_eq : (Ψ_base σ).1.conj L₁ᴴ =
              (((Ψ_base.qAssign Z₀).qAssign (Circuit.X q₀).eval) (Function.update σ v 1)).1.conj
                (H₀ᴴ * P₁ᴴ) := by
            rw [← hPsi_indep σ 1]
            simp only [CQAssertion.qAssign_apply, Observable.conj_coe, Unitary.coe_star,
              Matrix.star_eq_conjTranspose, conj_conj, L₁, conjTranspose_mul, Matrix.mul_assoc]
            rfl
          rw [hl1_eq]
          exact HermitianMat.conj_mono' h1_le
        exact add_le_add h0_conj h1_conj
      refine le_trans ?_ hwp_ge
      rw [conj_add_conj_eq, singleBit_kraus_sum q₀ f₀ hf₀_q₀]
      have hlhs_eq :
          (((Θ₀.qAssign Z_e).qAssign (xorLoadUnitary rData f hf)) σ).1 =
            (Ψ_base σ).1.conj (P₀ * U₀.1)ᴴ := by
        have hP₀_herm : P₀ᴴ = P₀ := QRegister.basisOutcomeProjector_conjTranspose _ 0
        have hPsi_mat : (Ψ_base σ).1 = (Ψ_base σ).1.conj P₀ := by
          have := congrArg (fun x ↦ (x σ).1) hΨ_base_q₀
          simpa [restrictToZeroAncilla_coe] using this.symm
        rw [hU_load_eq, ← CQAssertion.qAssign_qAssign U₀ U_tail]
        change ((Ψ_base.qAssign U₀) σ).1 = _
        simp only [CQAssertion.qAssign_apply, Observable.conj_coe, Unitary.coe_star,
          Matrix.star_eq_conjTranspose]
        rw [hPsi_mat, conj_conj, conjTranspose_mul, hP₀_herm, ← hPsi_mat]
      rw [hlhs_eq]
      exact le_add_of_nonneg_right (conj_nonneg _ (Ψ_base σ).2.1)

/-- Clean-ancilla `measureBatchUncompute` bracketing theorem:
`P_load ;; P_mid ;; measureBatchUncompute` cleanly simulates `U_load * U_mid * U_load`
on `rData ++ rRest`, where `P_load` XOR-loads `f(β)` into `rData` (`CleanSim` on `rRest`),
`P_mid` acts cleanly on `rRest` without altering `f(β)` (so `U_load * U_mid * U_load` commutes
with `P₀(rData)`), and `leaf m` implements the `1`-bit phase fixup `maskPhaseUnitary f m`! -/
theorem CleanSim.measureBatch_bracket {w m : ℕ} (v : Var)
    (rData : QRegister w n) (rRest : QRegister m n)
    (hdisj : rData.DisjointWires rRest)
    (f : BitAssignment n → Fin w → ZMod 2)
    (hf : ∀ β₁ β₂, (∀ q, q ∉ rData.image → β₁ q = β₂ q) → f β₁ = f β₂)
    {P_load P_mid : DynamicCircuit Var n}
    {U_mid : Unitary (2 ^ n)}
    (hload : CleanSim v rRest (xorLoadUnitary rData f hf) P_load)
    (hmid : CleanSim v rRest U_mid P_mid)
    (hcomm_data :
      let U_load := xorLoadUnitary rData f hf
      (U_load * U_mid * U_load).1 * rData.basisOutcomeProjector 0 =
        rData.basisOutcomeProjector 0 * (U_load * U_mid * U_load).1)
    (leaf : (Fin w → ZMod 2) → DynamicCircuit Var n)
    (hleaf : ∀ mask, CleanSim v rRest (maskPhaseUnitary f mask) (leaf mask)) :
    let U_load := xorLoadUnitary rData f hf
    CleanSim v (rData.concat rRest hdisj) (U_load * U_mid * U_load)
      (.seq P_load (.seq P_mid (measureBatchUncompute v w rData leaf))) := by
  intro U_load
  let rAll := rData.concat rRest hdisj
  let V := U_load * U_mid * U_load
  have hV_comm_rest : V.1 * rRest.basisOutcomeProjector 0 =
      rRest.basisOutcomeProjector 0 * V.1 := by
    dsimp only [V]
    simp only [Submonoid.coe_mul]
    rw [Matrix.mul_assoc, Matrix.mul_assoc, hload.1, ← Matrix.mul_assoc U_mid.1,
      hmid.1, Matrix.mul_assoc (rRest.basisOutcomeProjector 0), ← Matrix.mul_assoc U_load.1,
      hload.1, Matrix.mul_assoc, Matrix.mul_assoc]
  have hV_comm : V.1 * rAll.basisOutcomeProjector 0 = rAll.basisOutcomeProjector 0 * V.1 := by
    dsimp only [rAll]
    rw [basisOutcomeProjector_concat, ← Matrix.mul_assoc, hcomm_data, Matrix.mul_assoc,
      hV_comm_rest, ← Matrix.mul_assoc]
  refine ⟨hV_comm, fun Ψ hΨ ↦ ?_, fun Θ hΘ ↦ ?_⟩
  · simp only [DynamicCircuit.compile_seq, wp_qSeq]
    exact hload.2.1 _ (hmid.2.1 _ (storeIndep_wp_measureBatchUncompute v w rData leaf
      (fun mask Ψ' hΨ' ↦ (hleaf mask).2.1 Ψ' hΨ') Ψ hΨ))
  · let Θ₀ := Θ.restrictToZeroAncilla rAll
    have hΘ₀_indep : StoreIndep v Θ₀ := storeIndep_restrict v hΘ rAll
    have hΘ₀_rest : Θ₀.restrictToZeroAncilla rRest = Θ₀ := by
      dsimp only [Θ₀, rAll]
      rw [restrictToZeroAncilla_concat, restrictToZeroAncilla_idem]
    have hleaf1 : ∀ mask, CleanSim v rRest
        (diagPhaseUnitary (fun _ ↦ (1 : ℂ)) (fun _ ↦ by simp) * maskPhaseUnitary f mask)
        (leaf mask) := by
      intro mask
      have h1 : diagPhaseUnitary (fun _ : BitAssignment n ↦ (1 : ℂ)) (fun _ ↦ by simp) = 1 := by
        apply unitary_ext_ket
        intro β
        rw [diagPhaseUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec, one_smul]
      rw [h1, one_mul]
      exact hleaf mask
    have hmb := measureBatchUncompute_le_wp_aux v w rData rRest hdisj f hf
      (fun _ ↦ (1 : ℂ)) (fun _ ↦ by simp) (fun _ _ _ ↦ rfl) leaf hleaf1 Θ hΘ
    have h1 : diagPhaseUnitary (fun _ : BitAssignment n ↦ (1 : ℂ)) (fun _ ↦ by simp) = 1 := by
      apply unitary_ext_ket
      intro β
      rw [diagPhaseUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec, one_smul]
    rw [h1, CQAssertion.qAssign_one] at hmb
    -- Push backward through P_mid
    have hstep_mid := hmid.2.2 (Θ₀.qAssign U_load) (storeIndep_qAssign v hΘ₀_indep U_load)
    have hUload_rest : (Θ₀.qAssign U_load).restrictToZeroAncilla rRest = Θ₀.qAssign U_load := by
      rw [← qAssign_restrictToZeroAncilla_of_comm rRest U_load hload.1, hΘ₀_rest]
    rw [hUload_rest, ← qAssign_restrictToZeroAncilla_of_comm rRest U_mid hmid.1,
      hUload_rest] at hstep_mid
    have hafter_mid : (Θ₀.qAssign (U_load * U_mid)) ≤
        wp (.qSeq P_mid.compile (measureBatchUncompute v w rData leaf).compile) Θ₀ := by
      rw [wp_qSeq, ← CQAssertion.qAssign_qAssign]
      exact le_trans hstep_mid (wp_mono P_mid.compile hmb)
    -- Push backward through P_load
    have hstep_load := hload.2.2 (Θ₀.qAssign (U_load * U_mid))
      (storeIndep_qAssign v hΘ₀_indep (U_load * U_mid))
    have hLU_rest : (Θ₀.qAssign (U_load * U_mid)).restrictToZeroAncilla rRest =
        Θ₀.qAssign (U_load * U_mid) := by
      rw [← CQAssertion.qAssign_qAssign,
        ← qAssign_restrictToZeroAncilla_of_comm rRest U_mid hmid.1, hUload_rest,
        CQAssertion.qAssign_qAssign]
    rw [hLU_rest, ← qAssign_restrictToZeroAncilla_of_comm rRest U_load hload.1,
      hLU_rest] at hstep_load
    simp only [DynamicCircuit.compile_seq, wp_qSeq]
    refine le_trans ?_ (le_trans hstep_load (wp_mono P_load.compile hafter_mid))
    have hV_id : (Θ₀.qAssign V).restrictToZeroAncilla rAll = Θ₀.qAssign V := by
      rw [← qAssign_restrictToZeroAncilla_of_comm rAll V hV_comm]
      dsimp only [Θ₀]; rw [restrictToZeroAncilla_idem]
    rw [hV_id, CQAssertion.qAssign_qAssign]

/-! ## Section 5: Bridges to `RealizesCleanSubroutine`, Catalytic Subroutines, & Block Encodings -/

/-- Any `CleanSim` realizing an embedded target unitary satisfies `RealizesCleanSubroutine`. -/
theorem CleanSim.toRealizesCleanSubroutine {k m : ℕ} (v : Var)
    (rTarget : QRegister k n) (rAnc : QRegister m n)
    (hdisj : rTarget.DisjointWires rAnc) (U : Unitary (2 ^ k))
    (P : DynamicCircuit Var n)
    (hsim : CleanSim v rAnc (rTarget.embedUnitary U) P) :
    RealizesCleanSubroutine rTarget rAnc hdisj U P.compile := by
  intro M
  apply Triple.of_le_wp
  exact (hsim.2.2 (fun _ ↦ M) (storeIndep_const v M))

/-- Bridge from `CleanSim` with explicit catalyst action on `rCat` to `RealizesCatalyticSubroutine`:
if `P` cleanly simulates `U_full` on `rScratch`, and conjugating `U_full` by any catalyst
preparer `V` (`V |0⟩ = |φ_b⟩`) agrees with `rTarget.embedUnitary U_target` on the zero subspace
of `rScratch ++ rCat`, then `P.compile` realizes `U_target` catalytically! -/
theorem CleanSim.toRealizesCatalyticSubroutine {k m b : ℕ} (v : Var)
    (rTarget : QRegister k n) (rScratch : QRegister m n) (rCat : QRegister b n)
    (hsc : rScratch.DisjointWires rCat)
    (hdisj : rTarget.DisjointWires (rScratch.concat rCat hsc))
    (U_target : Unitary (2 ^ k)) (U_full : Unitary (2 ^ n))
    (P : DynamicCircuit Var n)
    (hsim : CleanSim v rScratch U_full P)
    (hcat : ∀ (V : Unitary (2 ^ b)),
      (∀ i, V.1 i 0 =
        (√(2 ^ b) : ℂ)⁻¹ * Complex.exp (-(2 * π * Complex.I * i.val) / 2 ^ b)) →
      let P_all := (rScratch.concat rCat hsc).basisOutcomeProjector 0
      (rCat.embedUnitary V⁻¹).1 * U_full.1 * (rCat.embedUnitary V).1 * P_all =
        (rTarget.embedUnitary U_target).1 * P_all) :
    ∀ (V : Unitary (2 ^ b)),
      (∀ i, V.1 i 0 =
        (√(2 ^ b) : ℂ)⁻¹ * Complex.exp (-(2 * π * Complex.I * i.val) / 2 ^ b)) →
      RealizesCleanSubroutine rTarget (rScratch.concat rCat hsc) hdisj U_target
        (.qSeq (.qAssign (rCat.embedUnitary V))
          (.qSeq P.compile (.qAssign (rCat.embedUnitary V⁻¹)))) := by
  intro V hV M
  apply Triple.of_le_wp
  let rAll := rScratch.concat rCat hsc
  let P_all := rAll.basisOutcomeProjector 0
  let W : Unitary (2 ^ n) := rCat.embedUnitary V
  let Winv : Unitary (2 ^ n) := rCat.embedUnitary V⁻¹
  have hWinv_eq : Winv = W⁻¹ := rCat.embedUnitary_inv V
  have hW_comm_scr : W.1 * rScratch.basisOutcomeProjector 0 =
      rScratch.basisOutcomeProjector 0 * W.1 := by
    simpa only [W, QRegister.embedUnitary_val, QRegister.basisOutcomeProjector] using
      rCat.embedMatrix_comm_of_disjoint rScratch (QRegister.disjoint_comm.mp hsc) V.1 (compProj 0)
  have hWinv_comm_scr : Winv.1 * rScratch.basisOutcomeProjector 0 =
      rScratch.basisOutcomeProjector 0 * Winv.1 := by
    simpa only [Winv, QRegister.embedUnitary_val, QRegister.basisOutcomeProjector] using
      rCat.embedMatrix_comm_of_disjoint rScratch (QRegister.disjoint_comm.mp hsc) V⁻¹.1 (compProj 0)
  let post : CQAssertion (Store Var) (2 ^ n) :=
    CQAssertion.restrictToZeroAncilla (fun _ ↦ M) rAll
  have hpost_indep : StoreIndep v post := storeIndep_restrict v (storeIndep_const v M) rAll
  have hpost_scr : post.restrictToZeroAncilla rScratch = post := by
    change (CQAssertion.restrictToZeroAncilla (fun _ ↦ M)
      (rScratch.concat rCat hsc)).restrictToZeroAncilla rScratch =
      CQAssertion.restrictToZeroAncilla (fun _ ↦ M) (rScratch.concat rCat hsc)
    rw [restrictToZeroAncilla_concat, restrictToZeroAncilla_comm, restrictToZeroAncilla_idem,
      restrictToZeroAncilla_comm]
  have hWinv_post_scr : (post.qAssign Winv).restrictToZeroAncilla rScratch = post.qAssign Winv := by
    rw [← qAssign_restrictToZeroAncilla_of_comm rScratch Winv hWinv_comm_scr, hpost_scr]
  have hstepP := hsim.2.2 (post.qAssign Winv) (storeIndep_qAssign v hpost_indep Winv)
  rw [hWinv_post_scr] at hstepP
  simp only [wp_qSeq, wp_qAssign]
  have hmono := CQAssertion.qAssign_mono W hstepP
  refine le_trans ?_ hmono
  have hmid_eq : (((post.qAssign Winv).qAssign U_full).restrictToZeroAncilla rScratch).qAssign W =
      post.qAssign (Winv * U_full * W) := by
    rw [← qAssign_restrictToZeroAncilla_of_comm rScratch U_full hsim.1, hWinv_post_scr,
      CQAssertion.qAssign_qAssign, CQAssertion.qAssign_qAssign, mul_assoc]
  rw [hmid_eq]
  have hUt_comm_all : (rTarget.embedUnitary U_target).1 * P_all =
      P_all * (rTarget.embedUnitary U_target).1 := by
    simpa only [P_all, QRegister.embedUnitary_val, QRegister.basisOutcomeProjector] using
      rTarget.embedMatrix_comm_of_disjoint rAll hdisj U_target.1 (compProj 0)
  have hU_eq := hcat V hV
  have hUt_adj_all : P_all * (rTarget.embedUnitary U_target).1ᴴ =
      (rTarget.embedUnitary U_target).1ᴴ * P_all := by
    have hP_herm : P_allᴴ = P_all := QRegister.basisOutcomeProjector_conjTranspose _ 0
    have h := congrArg conjTranspose hUt_comm_all
    simpa [conjTranspose_mul, hP_herm] using h
  have hUt_comm_conj : P_all * (Winv * U_full * W).1 =
      P_all * (rTarget.embedUnitary U_target).1 := by
    let M_op : Unitary (2 ^ n) := Winv * U_full * W
    let Ut : Unitary (2 ^ n) := rTarget.embedUnitary U_target
    have hP_herm : P_allᴴ = P_all := QRegister.basisOutcomeProjector_conjTranspose _ 0
    have hM_star : M_op.1ᴴ * M_op.1 = 1 := Matrix.mem_unitaryGroup_iff'.mp M_op.2
    have hUt_star : Ut.1 * Ut.1ᴴ = 1 := Matrix.mem_unitaryGroup_iff.mp Ut.2
    have hM_P : M_op.1 * P_all = Ut.1 * P_all := by
      simpa only [M_op, Ut, Submonoid.coe_mul, Matrix.mul_assoc] using hU_eq
    have hP_M_eq : P_all * M_op.1 = Ut.1 * P_all := by
      have h1 : (M_op.1 * P_all)ᴴ * M_op.1 = P_all := by
        rw [conjTranspose_mul, hP_herm, Matrix.mul_assoc, hM_star, Matrix.mul_one]
      have h2 : (Ut.1 * P_all)ᴴ * M_op.1 = P_all := by rw [← hM_P]; exact h1
      rw [conjTranspose_mul, hP_herm] at h2
      rw [hUt_adj_all, Matrix.mul_assoc] at h2
      calc P_all * M_op.1 = (Ut.1 * Ut.1ᴴ) * (P_all * M_op.1) := by
            rw [hUt_star, Matrix.one_mul]
        _ = Ut.1 * (Ut.1ᴴ * (P_all * M_op.1)) := by rw [Matrix.mul_assoc]
        _ = Ut.1 * P_all := by rw [h2]
    exact hP_M_eq.trans hUt_comm_all
  have hfinal : (post.qAssign (rTarget.embedUnitary U_target)).restrictToZeroAncilla rAll =
      post.qAssign (Winv * U_full * W) := by
    rw [qAssign_restrictToZeroAncilla_of_comm rAll _ hUt_comm_all, restrictToZeroAncilla_idem]
    funext σ
    apply Subtype.ext
    have hP_herm : P_allᴴ = P_all := QRegister.basisOutcomeProjector_conjTranspose _ 0
    have hadj : (Winv * U_full * W).1ᴴ * P_all = (rTarget.embedUnitary U_target).1ᴴ * P_all := by
      have h := congrArg conjTranspose hUt_comm_conj
      simpa [conjTranspose_mul, hP_herm] using h
    simp only [post, restrictToZeroAncilla_coe, CQAssertion.qAssign_apply,
      Observable.conj_coe, Unitary.coe_star, Matrix.star_eq_conjTranspose, conj_conj]
    rw [hadj, ← hUt_adj_all]
  rw [hfinal]

end CleanSimSection

end QuantumComputation.Specs.THC
