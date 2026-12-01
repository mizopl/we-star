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

public import QuantumComputationDiscoveries.Primitives.THCFactorization.Solution.Fermions
public import QuantumComputationDiscoveries.Primitives.THCFactorization.Solution.QROAM

/-!
# Catalytic Phase-Gradient Givens Rotations & Self-Inverse THC `SELECT` (`Select.lean`)

Clean-room formalization of the catalytic `SELECT` layer for `THCFactorization`:

1. **`CatEquiv` Catalytic Equivalence Algebra:** Compositional relation `CatEquiv rCat U_full U_eff`
   bridging clean-ancilla circuits acting on a `b_cat`-qubit phase-gradient catalyst `|φ_{b_cat}⟩`
   directly to `RealizesCatalyticSubroutine`, with `CatEquiv.addShiftTop` for exact phase kickback
   into the top `b ≤ b_cat` qubits of `rCat`.
2. **Signed Phase Kickback (`signedPhaseKickback`):** `4 * (b - 1)` `T` gates (`0` `TOFF`) via
   2's-complement `CNOT` + `gidneyAddAux`, realizing `diagPhaseUnitary (exp(±i θ))` catalytically
   with `0` approximation error.
3. **Phase-Gradient Givens Gate (`givensGateDyn`) & Sweep (`givensSweepDyn`):** Exact `8 * (b - 1)`
   `T` gates (`0` `TOFF`) per Givens rotation via `givens2QUnitary_eq_phaseDecomp`, and ordered
   `N`-orbital sweep realizing `givensSweepUnitary`.
4. **Controlled Orbital-Reflection `D` & Self-Inverse `SELECT = D · M_sw · D`:** `Angle QROM` via
   `qromBracket`, `0`-`T` `fswapDeinterleave`, spin-block `cswapReg`, and `4`-`T` pure-circuit
   self-inverse `M_sw = |0⟩⟨0|_ok ⊗ ((-1)^{sgn} X_sw) + |1⟩⟨1|_ok ⊗ Z_sw` giving `0` synthesis
   error on the amplitude-amplification residual subspace `wOk = 1`.
-/

@[expose] public section

open Operator Matrix QProg HermitianMat
open scoped Matrix ComplexOrder MatrixOrder Circuit.Notation Real

namespace QuantumComputation.Specs.THC

open Real

/-! ## Section 1: Catalytic Equivalence Algebra (`CatEquiv`) -/

section CatEquivSection

variable {Var : Type} {n : ℕ}

/-- Catalytic equivalence predicate: `U_full` acting on `|ψ⟩ ⊗ |φ_{b_cat}⟩` (prepared by any
unitary `V` on `rCat` with first column `phaseGradVec b_cat`) acts identically to `U_eff`
(which commutes with `P₀(rCat)`), restoring `|φ_{b_cat}⟩` cleanly. -/
def CatEquiv {b_cat : ℕ} (rCat : QRegister b_cat n)
    (U_full U_eff : Unitary (2 ^ n)) : Prop :=
  U_eff.1 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 * U_eff.1 ∧
  ∀ (V : Unitary (2 ^ b_cat)),
    (∀ i : Fin (2 ^ b_cat), V.1 i 0 =
      (√(2 ^ b_cat) : ℂ)⁻¹ * Complex.exp (-(2 * π * Complex.I * i.val) / 2 ^ b_cat)) →
    U_full.1 * (rCat.embedUnitary V).1 * rCat.basisOutcomeProjector 0 =
      (rCat.embedUnitary V).1 * U_eff.1 * rCat.basisOutcomeProjector 0

theorem CatEquiv.refl_of_comm_embed {b_cat : ℕ} (rCat : QRegister b_cat n)
    (U : Unitary (2 ^ n))
    (hcommP : U.1 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 * U.1)
    (hcommV : ∀ V : Unitary (2 ^ b_cat),
      U.1 * (rCat.embedUnitary V).1 = (rCat.embedUnitary V).1 * U.1) :
    CatEquiv rCat U U :=
  ⟨hcommP, fun V _ ↦ by rw [hcommV V]⟩

theorem CatEquiv.one {b_cat : ℕ} (rCat : QRegister b_cat n) :
    CatEquiv rCat 1 1 :=
  CatEquiv.refl_of_comm_embed rCat 1 (by simp) (fun _ ↦ by simp)

theorem CatEquiv.mul {b_cat : ℕ} {rCat : QRegister b_cat n}
    {U₁ E₁ U₂ E₂ : Unitary (2 ^ n)}
    (h₁ : CatEquiv rCat U₁ E₁) (h₂ : CatEquiv rCat U₂ E₂) :
    CatEquiv rCat (U₂ * U₁) (E₂ * E₁) := by
  refine ⟨?_, fun V hV ↦ ?_⟩
  · simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [h₁.1, ← Matrix.mul_assoc E₂.1, h₂.1, Matrix.mul_assoc]
  · have hP2 : rCat.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0 =
        rCat.basisOutcomeProjector 0 := by
      apply matrix_ext_ket; intro β
      simp only [← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases h : ∀ i, β (rCat i) = 0
      · simp [h, ket_reg_projector_zero]
      · simp [h]
    simp only [Submonoid.coe_mul]
    calc U₂.1 * U₁.1 * (rCat.embedUnitary V).1 * rCat.basisOutcomeProjector 0
        = U₂.1 * (U₁.1 * (rCat.embedUnitary V).1 * rCat.basisOutcomeProjector 0) := by
            simp only [Matrix.mul_assoc]
      _ = U₂.1 * ((rCat.embedUnitary V).1 * E₁.1 * rCat.basisOutcomeProjector 0) := by
            rw [h₁.2 V hV]
      _ = U₂.1 * ((rCat.embedUnitary V).1 * (rCat.basisOutcomeProjector 0 * E₁.1 *
            rCat.basisOutcomeProjector 0)) := by
            rw [Matrix.mul_assoc (rCat.embedUnitary V).1, ← h₁.1, Matrix.mul_assoc E₁.1, hP2]
      _ = (U₂.1 * (rCat.embedUnitary V).1 * rCat.basisOutcomeProjector 0) * E₁.1 *
            rCat.basisOutcomeProjector 0 := by simp only [Matrix.mul_assoc]
      _ = ((rCat.embedUnitary V).1 * E₂.1 * rCat.basisOutcomeProjector 0) * E₁.1 *
            rCat.basisOutcomeProjector 0 := by rw [h₂.2 V hV]
      _ = (rCat.embedUnitary V).1 * E₂.1 * (E₁.1 * rCat.basisOutcomeProjector 0 *
            rCat.basisOutcomeProjector 0) := by
            simp only [Matrix.mul_assoc]
            rw [← Matrix.mul_assoc (rCat.basisOutcomeProjector 0),
              ← h₁.1]; simp only [Matrix.mul_assoc]
      _ = (rCat.embedUnitary V).1 * (E₂.1 * E₁.1) * rCat.basisOutcomeProjector 0 := by
            rw [Matrix.mul_assoc E₁.1, hP2]; simp only [Matrix.mul_assoc]

/-- Any `permEquivUnitary` that fixes `rCat` and commutes with `writeReg · rCat` is `CatEquiv` to
itself. -/
theorem CatEquiv.of_perm_disjoint {b_cat : ℕ} (rCat : QRegister b_cat n)
    (e : Equiv.Perm (BitAssignment n))
    (hfix : ∀ β (i : Fin b_cat), e β (rCat i) = β (rCat i))
    (hwr : ∀ β (bits : Fin b_cat → ZMod 2), e (writeReg β rCat bits) = writeReg (e β) rCat bits) :
    CatEquiv rCat (permEquivUnitary e) (permEquivUnitary e) := by
  have hloc : ∀ β, localIdx rCat (e β) = localIdx rCat β := fun β ↦ by
    unfold localIdx; congr 1; funext i; exact hfix β i
  refine CatEquiv.refl_of_comm_embed rCat (permEquivUnitary e) ?_ ?_
  · apply comm_projector_of_ket; intro β
    rw [permEquivUnitary_mulVec_ket, ket_reg_projector_zero]
    simp [hfix]
  · intro V
    apply matrix_ext_ket; intro β
    simp only [← Matrix.mulVec_mulVec, QRegister.embedUnitary_val,
      embedMatrix_mulVec_ket, permEquivUnitary_mulVec_ket, Matrix.mulVec_sum, Matrix.mulVec_smul,
      hloc, hwr]

/-- Any `diagPhaseUnitary` whose phase does not depend on `rCat` is `CatEquiv` to itself. -/
theorem CatEquiv.of_diag_disjoint {b_cat : ℕ} (rCat : QRegister b_cat n)
    (φ : BitAssignment n → ℂ) (hφ : ∀ β, star (φ β) * φ β = 1)
    (hind : ∀ β (bits : Fin b_cat → ZMod 2), φ (writeReg β rCat bits) = φ β) :
    CatEquiv rCat (diagPhaseUnitary φ hφ) (diagPhaseUnitary φ hφ) := by
  refine CatEquiv.refl_of_comm_embed rCat (diagPhaseUnitary φ hφ) ?_ ?_
  · apply comm_projector_of_ket; intro β
    rw [diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, ket_reg_projector_zero]
    split_ifs <;> simp
  · intro V
    apply matrix_ext_ket; intro β
    simp only [← Matrix.mulVec_mulVec, QRegister.embedUnitary_val,
      embedMatrix_mulVec_ket, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_sum, Matrix.mulVec_smul,
      hind, smul_smul, Finset.smul_sum]
    refine Finset.sum_congr rfl fun y _ ↦ by rw [mul_comm]

/-- Any `Circuit n` whose support is disjoint from `rCat` commutes with all `rCat`-embedded
operators,
hence is `CatEquiv` to itself. -/
theorem circuit_comm_embedMatrix {b_cat : ℕ} (rCat : QRegister b_cat n)
    (C : Circuit n) (hdisj : ∀ q ∈ C.support, q ∉ rCat.image)
    (A : Matrix (Fin (2 ^ b_cat)) (Fin (2 ^ b_cat)) ℂ) :
    C.eval.1 * rCat.embedMatrix A = rCat.embedMatrix A * C.eval.1 := by
  induction C with
  | identity => simp
  | seq C₁ C₂ ih₁ ih₂ =>
      simp only [Circuit.eval_seq, Submonoid.coe_mul]
      have h1 : ∀ q ∈ C₁.support, q ∉ rCat.image := fun q hq ↦
        hdisj q (by simp [Circuit.support, hq])
      have h2 : ∀ q ∈ C₂.support, q ∉ rCat.image := fun q hq ↦
        hdisj q (by simp [Circuit.support, hq])
      rw [Matrix.mul_assoc, ih₁ h1, ← Matrix.mul_assoc, ih₂ h2, Matrix.mul_assoc]
  | gate g wires =>
      rw [Circuit.eval_gate, QRegister.embedUnitary_val]
      have hdw : wires.DisjointWires rCat := by
        rw [QRegister.disjoint_iff]; intro i j heq
        have hmem : wires i ∈ (Circuit.gate g wires).support := by
          simp [Circuit.support, QRegister.mem_image]
        exact hdisj (wires i) hmem ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩)
      exact wires.embedMatrix_comm_of_disjoint rCat hdw g.eval.1 A

theorem CatEquiv.of_circuit_disjoint {b_cat : ℕ} (rCat : QRegister b_cat n)
    (C : Circuit n) (hdisj : ∀ q ∈ C.support, q ∉ rCat.image) :
    CatEquiv rCat C.eval C.eval :=
  CatEquiv.refl_of_comm_embed rCat C.eval
    (by
      simpa [QRegister.basisOutcomeProjector] using circuit_comm_embedMatrix rCat C hdisj
        (compProj 0))
    (fun V ↦ by simpa [QRegister.embedUnitary_val] using circuit_comm_embedMatrix rCat C hdisj V.1)

/-- Bridge from `CleanSim` + `CatEquiv` to `RealizesCatalyticSubroutine` via `AncillaUtils`. -/
theorem CatEquiv.toRealizesCatalyticSubroutine [DecidableEq Var] {k m b_cat : ℕ} (v : Var)
    (rTarget : QRegister k n) (rScratch : QRegister m n) (rCat : QRegister b_cat n)
    (hsc : rScratch.DisjointWires rCat)
    (hdisj : rTarget.DisjointWires (rScratch.concat rCat hsc))
    (U_target : Unitary (2 ^ k)) (U_full : Unitary (2 ^ n))
    (P : DynamicCircuit Var n)
    (hsim : CleanSim v rScratch U_full P)
    (hcat : CatEquiv rCat U_full (rTarget.embedUnitary U_target)) :
    ∀ (V : Unitary (2 ^ b_cat)),
      (∀ i, V.1 i 0 =
        (√(2 ^ b_cat) : ℂ)⁻¹ * Complex.exp (-(2 * π * Complex.I * i.val) / 2 ^ b_cat)) →
      RealizesCleanSubroutine rTarget (rScratch.concat rCat hsc) hdisj U_target
        (.qSeq (.qAssign (rCat.embedUnitary V))
          (.qSeq P.compile (.qAssign (rCat.embedUnitary V⁻¹)))) := by
  apply CleanSim.toRealizesCatalyticSubroutine v rTarget rScratch rCat hsc hdisj U_target U_full P
    hsim
  intro V hV
  let P_all := (rScratch.concat rCat hsc).basisOutcomeProjector 0
  have hP_all : P_all = rScratch.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0 :=
    basisOutcomeProjector_concat rScratch rCat hsc
  have hW_comm_scr : (rCat.embedUnitary V).1 * rScratch.basisOutcomeProjector 0 =
      rScratch.basisOutcomeProjector 0 * (rCat.embedUnitary V).1 := by
    simpa [QRegister.embedUnitary_val, QRegister.basisOutcomeProjector] using
      rCat.embedMatrix_comm_of_disjoint rScratch (QRegister.disjoint_comm.mp hsc) V.1 (compProj 0)
  have hWinv_W : (rCat.embedUnitary V⁻¹).1 * (rCat.embedUnitary V).1 = 1 := by
    have h1 : rCat.embedUnitary V⁻¹ * rCat.embedUnitary V = 1 := by
      rw [rCat.embedUnitary_inv, inv_mul_cancel]
    exact congrArg Subtype.val h1
  have hU_cat := hcat.2 V hV
  have hcomm_ut : (rTarget.embedUnitary U_target).1 * rScratch.basisOutcomeProjector 0 =
      rScratch.basisOutcomeProjector 0 * (rTarget.embedUnitary U_target).1 := by
    have hd : rTarget.DisjointWires rScratch := by
      rw [QRegister.disjoint_iff]; intro i j
      have := hdisj.ne i (Fin.castAdd b_cat j)
      simpa [QRegister.concat_apply_left] using this
    simpa [QRegister.embedUnitary_val, QRegister.basisOutcomeProjector] using
      rTarget.embedMatrix_comm_of_disjoint rScratch hd U_target.1 (compProj 0)
  calc (rCat.embedUnitary V⁻¹).1 * U_full.1 * (rCat.embedUnitary V).1 * P_all
      = (rCat.embedUnitary V⁻¹).1 * (U_full.1 * (rCat.embedUnitary V).1 *
          rCat.basisOutcomeProjector 0) * rScratch.basisOutcomeProjector 0 := by
          rw [hP_all, basisOutcomeProjector_comm rScratch rCat]; simp only [Matrix.mul_assoc]
    _ = (rCat.embedUnitary V⁻¹).1 * ((rCat.embedUnitary V).1 * (rTarget.embedUnitary U_target).1 *
          rCat.basisOutcomeProjector 0) * rScratch.basisOutcomeProjector 0 := by rw [hU_cat]
    _ = ((rCat.embedUnitary V⁻¹).1 * (rCat.embedUnitary V).1) * (rTarget.embedUnitary U_target).1 *
          (rCat.basisOutcomeProjector 0 * rScratch.basisOutcomeProjector 0) := by
          simp only [Matrix.mul_assoc]
    _ = (rTarget.embedUnitary U_target).1 * P_all := by
          rw [hWinv_W, Matrix.one_mul, basisOutcomeProjector_comm rCat rScratch, ← hP_all]

/-- Modular register addition by an arbitrary external shift `shift : BitAssignment n → ℕ`
independent of `rDest`. -/
noncomputable def shiftAddPerm {b : ℕ} (rDest : QRegister b n)
    (shift : BitAssignment n → ℕ)
    (hshift : ∀ β₁ β₂, (∀ q, q ∉ rDest.image → β₁ q = β₂ q) → shift β₁ = shift β₂) :
    Equiv.Perm (BitAssignment n) where
  toFun β := setRegNat β rDest (regNat rDest β + shift β)
  invFun β := setRegNat β rDest (regNat rDest β + 2 ^ b - shift β % 2 ^ b)
  left_inv β := by
    have hs : shift (setRegNat β rDest (regNat rDest β + shift β)) = shift β :=
      hshift _ _ (fun q hq ↦ setRegNat_apply_outside β rDest _ q hq)
    have hr := regNat_setRegNat β rDest (regNat rDest β + shift β)
    dsimp only; rw [hs, hr]
    funext q
    by_cases hm : q ∈ rDest.image
    · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
      rw [setRegNat_apply_reg]
      have hlt : regNat rDest β < 2 ^ b := regNat_lt rDest β
      have hmod : ((regNat rDest β + shift β) % 2 ^ b + 2 ^ b - shift β % 2 ^ b) % 2 ^ b =
          regNat rDest β := by
        have hs' : shift β % 2 ^ b < 2 ^ b := Nat.mod_lt _ (Nat.two_pow_pos b)
        have h1 : (regNat rDest β + shift β) % 2 ^ b = (regNat rDest β + shift β % 2 ^ b) % 2 ^ b :=
          by
          rw [Nat.add_mod, Nat.mod_eq_of_lt hlt]
        rw [h1]
        by_cases hsum : regNat rDest β + shift β % 2 ^ b < 2 ^ b
        · rw [Nat.mod_eq_of_lt hsum]
          have :
            regNat rDest β + shift β % 2 ^ b + 2 ^ b - shift β % 2 ^ b = regNat rDest β + 2 ^ b :=
            by omega
          rw [this, Nat.add_mod_right, Nat.mod_eq_of_lt hlt]
        · have hsub : regNat rDest β + shift β % 2 ^ b - 2 ^ b < 2 ^ b := by omega
          have hm' :
            (regNat rDest β + shift β % 2 ^ b) % 2 ^ b = regNat rDest β + shift β % 2 ^ b - 2 ^ b :=
            by
            rw [Nat.mod_eq_sub_mod (by omega), Nat.mod_eq_of_lt hsub]
          rw [hm']
          have :
            regNat rDest β + shift β % 2 ^ b - 2 ^ b + 2 ^ b - shift β % 2 ^ b = regNat rDest β :=
            by omega
          rw [this, Nat.mod_eq_of_lt hlt]
      have htb_mod :
        (((regNat rDest β + shift β) % 2 ^ b + 2 ^ b - shift β % 2 ^ b) % 2 ^ b).testBit i.val =
          ((regNat rDest β + shift β) % 2 ^ b + 2 ^ b - shift β % 2 ^ b).testBit i.val := by
        rw [Nat.testBit_mod_two_pow]; simp [i.isLt]
      rw [← htb_mod, hmod]
      have htb := regNat_testBit rDest β i
      rcases bit_cases (β (rDest i)) with hb | hb <;> simp [hb] at htb ⊢ <;> simp [htb]
    · rw [setRegNat_apply_outside _ _ _ _ hm, setRegNat_apply_outside _ _ _ _ hm]
  right_inv β := by
    have hs : shift (setRegNat β rDest (regNat rDest β + 2 ^ b - shift β % 2 ^ b)) = shift β :=
      hshift _ _ (fun q hq ↦ setRegNat_apply_outside β rDest _ q hq)
    have hr := regNat_setRegNat β rDest (regNat rDest β + 2 ^ b - shift β % 2 ^ b)
    dsimp only; rw [hs, hr]
    funext q
    by_cases hm : q ∈ rDest.image
    · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
      rw [setRegNat_apply_reg]
      have hlt : regNat rDest β < 2 ^ b := regNat_lt rDest β
      have hs' : shift β % 2 ^ b < 2 ^ b := Nat.mod_lt _ (Nat.two_pow_pos b)
      have hmod : ((regNat rDest β + 2 ^ b - shift β % 2 ^ b) % 2 ^ b + shift β) % 2 ^ b =
          regNat rDest β := by
        have h1 : ((regNat rDest β + 2 ^ b - shift β % 2 ^ b) % 2 ^ b + shift β) % 2 ^ b =
            ((regNat rDest β + 2 ^ b - shift β % 2 ^ b) + shift β % 2 ^ b) % 2 ^ b := by
          rw [Nat.add_mod, Nat.mod_mod, Nat.add_mod (regNat rDest β + 2 ^ b - shift β % 2 ^ b),
            Nat.mod_mod]
        rw [h1]
        have :
          regNat rDest β + 2 ^ b - shift β % 2 ^ b + shift β % 2 ^ b = regNat rDest β + 2 ^ b :=
          by omega
        rw [this, Nat.add_mod_right, Nat.mod_eq_of_lt hlt]
      have htb_mod :
        (((regNat rDest β + 2 ^ b - shift β % 2 ^ b) % 2 ^ b + shift β) % 2 ^ b).testBit i.val =
          ((regNat rDest β + 2 ^ b - shift β % 2 ^ b) % 2 ^ b + shift β).testBit i.val := by
        rw [Nat.testBit_mod_two_pow]; simp [i.isLt]
      rw [← htb_mod, hmod]
      have htb := regNat_testBit rDest β i
      rcases bit_cases (β (rDest i)) with hb | hb <;> simp [hb] at htb ⊢ <;> simp [htb]
    · rw [setRegNat_apply_outside _ _ _ _ hm, setRegNat_apply_outside _ _ _ _ hm]

/-- In-place register shift-addition permutation unitary. -/
noncomputable def shiftAddPermUnitary {b : ℕ} (rDest : QRegister b n)
    (shift : BitAssignment n → ℕ)
    (hshift : ∀ β₁ β₂, (∀ q, q ∉ rDest.image → β₁ q = β₂ q) → shift β₁ = shift β₂) :
    Unitary (2 ^ n) :=
  permEquivUnitary (shiftAddPerm rDest shift hshift)

theorem shiftAddPermUnitary_mulVec_ket {b : ℕ} (rDest : QRegister b n)
    (shift : BitAssignment n → ℕ)
    (hshift : ∀ β₁ β₂, (∀ q, q ∉ rDest.image → β₁ q = β₂ q) → shift β₁ = shift β₂)
    (β : BitAssignment n) :
    (shiftAddPermUnitary rDest shift hshift).1 *ᵥ ket β =
      ket (setRegNat β rDest (regNat rDest β + shift β)) :=
  permEquivUnitary_mulVec_ket _ β

/-- **Universal Catalytic Phase-Gradient Kickback Theorem (`CatEquiv.addShiftTop`):**
Adding `shift β` modulo `2^b` into the top `b` qubits of `rCat : QRegister b_cat n` (`b ≤ b_cat`)
catalytically realizes the exact diagonal phase `exp(2π i * shift β / 2^b)` with `0` error! -/
theorem CatEquiv.addShiftTop {b b_cat : ℕ} (hb : b ≤ b_cat)
    (rCat : QRegister b_cat n)
    (shift : BitAssignment n → ℕ)
    (hshift_cat : ∀ β₁ β₂, (∀ q, q ∉ rCat.image → β₁ q = β₂ q) → shift β₁ = shift β₂) :
    let rCatC := castReg rCat (show b_cat = (b_cat - b) + b by omega)
    let rCatTop : QRegister b n := regDrop rCatC
    have hshift_top : ∀ β₁ β₂, (∀ q, q ∉ rCatTop.image → β₁ q = β₂ q) → shift β₁ = shift β₂ := by
      intro β₁ β₂ heq
      apply hshift_cat; intro q hq
      apply heq; intro hm
      rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
      exact hq ((QRegister.mem_image _ _).mpr ⟨Fin.cast (by omega) (Fin.natAdd (b_cat - b) i), rfl⟩)
    CatEquiv rCat (shiftAddPermUnitary rCatTop shift hshift_top)
      (diagPhaseUnitary (fun β ↦ Complex.exp (2 * π * Complex.I * (shift β : ℂ) / 2 ^ b))
        (fun β ↦ by
          have hr : star (Complex.exp (2 * π * Complex.I * (shift β : ℂ) / 2 ^ b)) =
              Complex.exp (-(2 * π * Complex.I * (shift β : ℂ) / 2 ^ b)) := by
            rw [Complex.star_def, ← Complex.exp_conj]; congr 1
            simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]
            ring
          rw [hr, ← Complex.exp_add]; simp)) := by
  intro rCatC rCatTop hshift_top
  refine ⟨?_, fun V hV ↦ ?_⟩
  · apply comm_projector_of_ket; intro β
    rw [diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, ket_reg_projector_zero]
    split_ifs <;> simp
  · apply matrix_ext_ket; intro β
    simp only [← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases hcat0 : ∀ i : Fin b_cat, β (rCat i) = 0
    · rw [ite_eq_left hcat0]
      have hloc0 : localIdx rCat β = 0 := by
        apply (basisBits b_cat).injective
        rw [localIdx, Equiv.apply_symm_apply]
        funext i; rw [hcat0 i]; simp [basisBits_eq_testBit]
      have hcolV : ∀ y : Fin (2 ^ b_cat), V.1 y 0 = phaseGradVec b_cat y := fun y ↦ by
        rw [hV y]; rfl
      rw [QRegister.embedUnitary_val, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul,
        embedMatrix_mulVec_ket, hloc0, Matrix.mulVec_sum, Finset.smul_sum]
      simp only [Matrix.mulVec_smul, hcolV, shiftAddPermUnitary_mulVec_ket]
      -- Express each term after `shiftAddPerm` as a permutation of `y` via `addModPerm`!
      let δ := 2 ^ (b_cat - b) * shift β
      have hwr_shift : ∀ y : Fin (2 ^ b_cat),
          setRegNat (writeReg β rCat (basisBits b_cat y)) rCatTop
            (regNat rCatTop (writeReg β rCat (basisBits b_cat y)) +
              shift (writeReg β rCat (basisBits b_cat y))) =
          writeReg β rCat (basisBits b_cat (addModPerm b_cat δ y)) := by
        intro y
        have hsh : shift (writeReg β rCat (basisBits b_cat y)) = shift β :=
          hshift_cat _ _ (fun q hq ↦ writeReg_apply_of_not_mem β rCat _ q (fun ⟨j, hj⟩ ↦
            hq ((QRegister.mem_image _ _).mpr ⟨j, hj⟩)))
        rw [hsh]
        have hreg_cat : regNat rCat (writeReg β rCat (basisBits b_cat y)) = y.val := by
          unfold regNat localIdx
          have : (fun i : Fin b_cat ↦ writeReg β rCat (basisBits b_cat y) (rCat i)) =
              basisBits b_cat y := funext (fun i ↦ writeReg_apply_reg β rCat _ i)
          rw [this, Equiv.symm_apply_apply]
        have hreg_top : regNat rCatTop (writeReg β rCat (basisBits b_cat y)) =
            y.val / 2 ^ (b_cat - b) := by
          rw [show regNat rCatTop _ = regNat rCatC _ / 2 ^ (b_cat - b) from regNat_drop rCatC _,
            regNat_castReg, hreg_cat]
        rw [hreg_top]
        funext q
        by_cases hm : q ∈ rCat.image
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
          rw [writeReg_apply_reg, basisBits_eq_testBit]
          have hadd_val :
            (addModPerm b_cat δ y).val = (y.val + 2 ^ (b_cat - b) * shift β) % 2 ^ b_cat := rfl
          rw [hadd_val, Nat.testBit_mod_two_pow]
          simp only [i.isLt, decide_true, Bool.true_and]
          by_cases hi : i.val < b_cat - b
          · have hnot_top : rCat i ∉ rCatTop.image := fun hmt ↦ by
              rw [QRegister.mem_image] at hmt; rcases hmt with ⟨j, hj⟩
              have := congrArg Fin.val (rCat.wires.injective hj);
              dsimp [rCatTop, regDrop, rCatC, castReg] at this
              omega
            rw [setRegNat_apply_outside _ _ _ _ hnot_top, writeReg_apply_reg, basisBits_eq_testBit]
            have htb : (y.val + 2 ^ (b_cat - b) * shift β).testBit i.val = y.val.testBit i.val := by
              have hmod_lo : (y.val + 2 ^ (b_cat - b) * shift β) % 2 ^ (b_cat - b) =
                  y.val % 2 ^ (b_cat - b) := by
                rw [Nat.add_mul_mod_self_left]
              have htb1 : ((y.val + 2 ^ (b_cat - b) * shift β) % 2 ^ (b_cat - b)).testBit i.val =
                  (y.val + 2 ^ (b_cat - b) * shift β).testBit i.val := by
                rw [Nat.testBit_mod_two_pow]; simp [hi]
              have htb2 : (y.val % 2 ^ (b_cat - b)).testBit i.val = y.val.testBit i.val := by
                rw [Nat.testBit_mod_two_pow]; simp [hi]
              rw [← htb1, hmod_lo, htb2]
            rw [htb]
          · let j : Fin b := ⟨i.val - (b_cat - b), by have := i.isLt; omega⟩
            have htop_eq : rCat i = rCatTop j := by
              dsimp [rCatTop, regDrop, rCatC, castReg]
              apply congrArg rCat.wires; ext; dsimp [j]; omega
            rw [htop_eq, setRegNat_apply_reg]
            have htb : (y.val + 2 ^ (b_cat - b) * shift β).testBit i.val =
                (y.val / 2 ^ (b_cat - b) + shift β).testBit j.val := by
              have hi_eq : i.val = (b_cat - b) + j.val := by dsimp [j]; omega
              have hdiv : (y.val + 2 ^ (b_cat - b) * shift β) / 2 ^ (b_cat - b) =
                  y.val / 2 ^ (b_cat - b) + shift β :=
                Nat.add_mul_div_left y.val (shift β) (Nat.two_pow_pos (b_cat - b))
              rw [hi_eq, ← Nat.testBit_shiftRight, Nat.shiftRight_eq_div_pow, hdiv]
            rw [htb]
        · have hnot_top : q ∉ rCatTop.image := fun hmt ↦ by
            rw [QRegister.mem_image] at hmt; rcases hmt with ⟨j, rfl⟩
            exact hm ((QRegister.mem_image _ _).mpr ⟨Fin.cast (by omega) (Fin.natAdd (b_cat - b) j),
              rfl⟩)
          have hnot_range : q ∉ Set.range rCat.wires := fun ⟨j, hj⟩ ↦
            hm ((QRegister.mem_image _ _).mpr ⟨j, hj⟩)
          rw [setRegNat_apply_outside _ _ _ _ hnot_top,
            writeReg_apply_of_not_mem _ _ _ _ hnot_range,
            writeReg_apply_of_not_mem _ _ _ _ hnot_range]
      simp_rw [hwr_shift]
      rw [← Equiv.sum_comp (addModPerm b_cat δ).symm]
      refine Finset.sum_congr rfl fun y _ ↦ ?_
      rw [Equiv.apply_symm_apply, smul_smul]
      congr 1
      have hmv := congrFun (addModPerm_mulVec_phaseGradVec b_cat δ) y
      have hmv_lhs :
        ((Operator.permutationUnitary (addModPerm b_cat δ)).1 *ᵥ phaseGradVec b_cat) y =
          phaseGradVec b_cat ((addModPerm b_cat δ).symm y) := by
        simp only [Operator.permutationUnitary, Matrix.mulVec, dotProduct, Equiv.Perm.permMatrix,
          PEquiv.toMatrix_apply, Equiv.toPEquiv_apply, Option.mem_def, Option.some.injEq]
        change ∑ j,
          (if (addModPerm b_cat δ).symm y = j then (1 : ℂ) else 0) * phaseGradVec b_cat j = _
        simp
      rw [hmv_lhs] at hmv
      simp only [Pi.smul_apply, smul_eq_mul] at hmv
      rw [hmv]
      congr 1
      dsimp only [δ]; push_cast
      have hpow : (2 : ℂ) ^ b_cat = (2 : ℂ) ^ (b_cat - b) * (2 : ℂ) ^ b := by
        rw [← pow_add, show b_cat - b + b = b_cat by omega]
      rw [hpow]
      have h2ne : (2 : ℂ) ^ (b_cat - b) ≠ 0 := pow_ne_zero _ (by norm_num)
      have h2bne : (2 : ℂ) ^ b ≠ 0 := pow_ne_zero _ (by norm_num)
      congr 1; field_simp [h2ne, h2bne]
    · rw [ite_eq_right hcat0]; simp only [Matrix.mulVec_zero]

/-- `U` preserves the computational-basis state of every wire outside `W` (commutes with all
single-qubit basis projectors outside `W`). -/
def PreservesOutside (W : Finset (Wire n)) (U : Unitary (2 ^ n)) : Prop :=
  ∀ (q : Wire n), q ∉ W → ∀ (o : Fin 2),
    U.1 * (QRegister.singleton q).basisOutcomeProjector o =
      (QRegister.singleton q).basisOutcomeProjector o * U.1

theorem PreservesOutside.one (W : Finset (Wire n)) : PreservesOutside W (1 : Unitary (2 ^ n)) :=
  fun _ _ _ ↦ by simp

theorem PreservesOutside.mul {W : Finset (Wire n)} {U₁ U₂ : Unitary (2 ^ n)}
    (h₁ : PreservesOutside W U₁) (h₂ : PreservesOutside W U₂) :
    PreservesOutside W (U₂ * U₁) := fun q hq o ↦ by
  simp only [Submonoid.coe_mul, Matrix.mul_assoc]
  rw [h₁ q hq o, ← Matrix.mul_assoc U₂.1, h₂ q hq o, Matrix.mul_assoc]

theorem PreservesOutside.mono {W₁ W₂ : Finset (Wire n)} (hsub : W₁ ⊆ W₂)
    {U : Unitary (2 ^ n)} (h : PreservesOutside W₁ U) : PreservesOutside W₂ U :=
  fun q hq o ↦ h q (fun hm ↦ hq (hsub hm)) o

theorem PreservesOutside.of_circuit (C : Circuit n) : PreservesOutside C.support C.eval :=
  fun q hq o ↦ by
    simpa [QRegister.basisOutcomeProjector] using
      circuit_comm_embedMatrix (QRegister.singleton q) C (fun w hw hm ↦ by
        simp only [QRegister.image_singleton, Finset.mem_singleton] at hm
        rw [hm] at hw; exact hq hw) (compProj o)

theorem PreservesOutside.of_shiftAdd {b : ℕ} (rDest : QRegister b n)
    (shift : BitAssignment n → ℕ)
    (hshift : ∀ β₁ β₂, (∀ q, q ∉ rDest.image → β₁ q = β₂ q) → shift β₁ = shift β₂) :
    PreservesOutside rDest.image (shiftAddPermUnitary rDest shift hshift) := by
  intro q hq o
  apply matrix_ext_ket; intro β
  simp only [← Matrix.mulVec_mulVec, shiftAddPermUnitary_mulVec_ket,
    QRegister.basisOutcomeProjector,
    embedMatrix_mulVec_ket]
  have hbit : setRegNat β rDest (regNat rDest β + shift β) q = β q :=
    setRegNat_apply_outside β rDest _ q hq
  have hloc : localIdx (QRegister.singleton q) (setRegNat β rDest (regNat rDest β + shift β)) =
      localIdx (QRegister.singleton q) β := by
    unfold localIdx; congr 1; funext i; fin_cases i; exact hbit
  rw [hloc, Matrix.mulVec_sum]
  refine Finset.sum_congr rfl fun l _ ↦ ?_
  rw [Matrix.mulVec_smul, shiftAddPermUnitary_mulVec_ket]
  by_cases hl : l = localIdx (QRegister.singleton q) β
  · congr 1
    have hwr_eq : writeReg β (QRegister.singleton q) (basisBits 1 l) = β := by
      funext w; by_cases hw : w = q
      · rw [hw, show writeReg β (QRegister.singleton q) (basisBits 1 l) q = basisBits 1 l 0 from
            writeReg_apply_reg β (QRegister.singleton q) (basisBits 1 l) 0,
          hl, localIdx, Equiv.apply_symm_apply]; rfl
      · exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by fin_cases i; exact hw hi.symm)
    have hwr_eq2 : writeReg (setRegNat β rDest (regNat rDest β + shift β)) (QRegister.singleton q)
        (basisBits 1 l) = setRegNat β rDest (regNat rDest β + shift β) := by
      funext w; by_cases hw : w = q
      · rw [hw,
          show writeReg (setRegNat β rDest (regNat rDest β +
          shift β)) (QRegister.singleton q) (basisBits 1 l) q =
            basisBits 1 l 0 from
            writeReg_apply_reg (setRegNat β rDest (regNat rDest β +
              shift β)) (QRegister.singleton q) (basisBits 1 l) 0,
          hl, ← hloc, localIdx, Equiv.apply_symm_apply]; rfl
      · exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by fin_cases i; exact hw hi.symm)
    rw [hwr_eq, hwr_eq2]
  · have hzero : compProj o l (localIdx (QRegister.singleton q) β) = 0 := by
      simp only [compProj, Matrix.single_apply]
      by_cases h1 : o = l
      · by_cases h2 : o = localIdx (QRegister.singleton q) β
        · exact absurd (h1.symm.trans h2) hl
        · simp [h2]
      · simp [h1]
    simp [hzero]

theorem PreservesOutside.of_diag (φ : BitAssignment n → ℂ) (hφ : ∀ β, star (φ β) * φ β = 1) :
    PreservesOutside ∅ (diagPhaseUnitary φ hφ) := by
  intro q _ o
  apply matrix_ext_ket; intro β
  simp only [← Matrix.mulVec_mulVec, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul,
    QRegister.basisOutcomeProjector, embedMatrix_mulVec_ket, Matrix.mulVec_sum, Finset.smul_sum]
  refine Finset.sum_congr rfl fun l _ ↦ ?_
  rw [smul_smul, smul_smul]
  by_cases h1 : o = l ∧ o = localIdx (QRegister.singleton q) β
  · have hwr_eq : writeReg β (QRegister.singleton q) (basisBits 1 l) = β := by
      funext w; by_cases hw : w = q
      · rw [hw, show writeReg β (QRegister.singleton q) (basisBits 1 l) q = basisBits 1 l 0 from
            writeReg_apply_reg β (QRegister.singleton q) (basisBits 1 l) 0,
          ← h1.1, h1.2, localIdx, Equiv.apply_symm_apply]; rfl
      · exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by fin_cases i; exact hw hi.symm)
    rw [hwr_eq, mul_comm]
  · have hzero : compProj o l (localIdx (QRegister.singleton q) β) = 0 := by
      simp [compProj, h1]
    simp [hzero]

end CatEquivSection

/-! ## Section 2: Signed Phase Kickback (`4 * (b - 1)` `T`) & Phase-Gradient Givens Gate (`8 * (b -
1)` `T`) -/

section GivensCatalytic

variable {Var : Type} {n : ℕ}

theorem regNotFn_apply_mem {w : ℕ} (r : QRegister w n) (β : BitAssignment n) (i : Fin w) :
    regNotFn r β (r i) = β (r i) + 1 := by
  have hm : r i ∈ r.image := (QRegister.mem_image _ _).mpr ⟨i, rfl⟩
  simp [regNotFn, hm]

theorem regNotFn_apply_outside {w : ℕ} (r : QRegister w n) (β : BitAssignment n) (q : Wire n)
    (hq : q ∉ r.image) :
    regNotFn r β q = β q := by
  simp [regNotFn, hq]

/-- Controlled NOT fanout from `ctrl` onto every wire of register `r` (`0` `T`, `0` `TOFF`). -/
def cnotRegCirc (ctrl : Wire n) :
    ∀ {w : ℕ} (r : QRegister w n), ctrl ∉ r.image → Circuit n
  | 0, _, _ => .identity
  | _ + 1, r, hc =>
      Circuit.CNOT ctrl (r 0) (QRegister.ne_apply_of_not_mem_image r ctrl hc 0) ;;ᶜ
        cnotRegCirc ctrl (regTail r) (fun hm ↦ hc (regTail_image_subset r hm))

@[simp] theorem count_cnotRegCirc_t (ctrl : Wire n) :
    ∀ {w : ℕ} (r : QRegister w n) (hc : ctrl ∉ r.image),
      (cnotRegCirc ctrl r hc).count PrimitiveGate.T = 0
  | 0, _, _ => by simp [cnotRegCirc]
  | _ + 1, r, hc => by simp [cnotRegCirc, count_cnotRegCirc_t]

@[simp] theorem count_cnotRegCirc_toff (ctrl : Wire n) :
    ∀ {w : ℕ} (r : QRegister w n) (hc : ctrl ∉ r.image),
      (cnotRegCirc ctrl r hc).count PrimitiveGate.TOFF = 0
  | 0, _, _ => by simp [cnotRegCirc]
  | _ + 1, r, hc => by simp [cnotRegCirc, count_cnotRegCirc_toff]

theorem ket_cnotRegCirc (ctrl : Wire n) :
    ∀ {w : ℕ} (r : QRegister w n) (hc : ctrl ∉ r.image) (β : BitAssignment n),
      (cnotRegCirc ctrl r hc).eval.1 *ᵥ ket β =
        if β ctrl = 1 then ket (regNotFn r β) else ket β
  | 0, r, _, β => by
      simp only [cnotRegCirc, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec]
      split_ifs
      · apply congrArg ket; funext q; unfold regNotFn; simp [QRegister.mem_image]
      · rfl
  | w + 1, r, hc, β => by
      simp only [cnotRegCirc, eval_seq_mulVec, ket_CNOT]
      have hc0 : ctrl ≠ r 0 := QRegister.ne_apply_of_not_mem_image r ctrl hc 0
      have ih := ket_cnotRegCirc ctrl (regTail r) (fun hm ↦ hc (regTail_image_subset r hm))
      by_cases h1 : β ctrl = 1
      · rw [ite_eq_left h1, ih, Function.update_of_ne hc0, ite_eq_left h1]
        apply congrArg ket; funext q
        by_cases hq0 : q = r 0
        · rw [hq0, regNotFn_apply_outside (regTail r) _ _ (head_not_mem_regTail_image r),
            Function.update_self, h1, regNotFn_apply_mem r β 0]
        · by_cases hqt : q ∈ (regTail r).image
          · rw [QRegister.mem_image] at hqt; rcases hqt with ⟨i, rfl⟩
            rw [regNotFn_apply_mem (regTail r), Function.update_of_ne (fun h ↦ hq0 h),
              regTail_apply, regNotFn_apply_mem r β i.succ]
          · have hnot : q ∉ r.image := fun hm ↦ by
              rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
              revert hi
              refine Fin.cases (fun h ↦ hq0 h.symm)
                (fun j hj ↦ hqt ((QRegister.mem_image _ _).mpr ⟨j, hj⟩)) i
            rw [regNotFn_apply_outside _ _ _ hqt, Function.update_of_ne hq0,
              regNotFn_apply_outside _ _ _ hnot]
      · have h0 : β ctrl = 0 := (bit_cases _).resolve_right h1
        have hfix : Function.update β (r 0) (β (r 0) + β ctrl) = β := by
          simp [h0]
        rw [hfix, ite_eq_right h1, ih, ite_eq_right h1]

theorem support_cnotRegCirc_subset (ctrl : Wire n) :
    ∀ {w : ℕ} (r : QRegister w n) (hc : ctrl ∉ r.image) (q : Wire n),
      q ∈ (cnotRegCirc ctrl r hc).support → q = ctrl ∨ q ∈ r.image
  | 0, _, _, _, hq => by simp [cnotRegCirc] at hq
  | _ + 1, r, hc, q, hq => by
      simp only [cnotRegCirc, Circuit.support, Finset.mem_union] at hq
      rcases hq with h1 | h2
      · simp only [QRegister.mem_image] at h1
        have : q = ctrl ∨ q = r 0 := by
          rcases h1 with ⟨i, hi⟩
          fin_cases i
          · left; exact hi.symm
          · right; exact hi.symm
        rcases this with rfl | rfl
        · left; rfl
        · right; exact (QRegister.mem_image _ _).mpr ⟨0, rfl⟩
      · rcases support_cnotRegCirc_subset ctrl (regTail r) _ q h2 with rfl | hm
        · left; rfl
        · right; exact regTail_image_subset r hm

/-- Signed phase kickback circuit (`4 * b'` `T` gates, `0` `TOFF`):
adds `+regNat rAng β` into `rCatTop` when `q0 = 0`, and `-regNat rAng β` (mod `2^(b'+1)`)
when `q0 = 1`, using 2's-complement CNOT fanout + `gidneyAddAux` with clean ancillas `rCarry ++
[wMsb]`. -/
def signedPhaseKickback (v : Var) {b' : ℕ} (q0 : Wire n)
    (rAng : QRegister b' n) (rCatTop : QRegister (b' + 1) n)
    (rCarry : QRegister b' n) (wMsb : Wire n)
    (hqa : q0 ∉ rAng.image) (hqc : q0 ∉ rCatTop.image)
    (hqk : q0 ∉ rCarry.image) (hqm : q0 ≠ wMsb)
    (hac : rAng.DisjointWires rCatTop) (hak : rAng.DisjointWires rCarry) (ham : wMsb ∉ rAng.image)
    (hck : rCatTop.DisjointWires rCarry) (hcm : wMsb ∉ rCatTop.image) (hkm : wMsb ∉ rCarry.image) :
    DynamicCircuit Var n :=
  have ham_reg : rAng.DisjointWires (QRegister.singleton wMsb) := by
    rw [QRegister.disjoint_iff]; intro i j
    exact (QRegister.ne_apply_of_not_mem_image rAng wMsb ham i).symm
  let rY : QRegister (b' + 1) n := rAng.concat (QRegister.singleton wMsb) ham_reg
  have hcy : rCatTop.DisjointWires rY :=
    disjoint_concat_right rCatTop rAng (QRegister.singleton wMsb) ham_reg
      (QRegister.disjoint_comm.mp hac) (by
        rw [QRegister.disjoint_iff]; intro i j
        exact (QRegister.ne_apply_of_not_mem_image rCatTop wMsb hcm i).symm)
  have hyk : rY.DisjointWires rCarry := by
    rw [QRegister.disjoint_iff]; intro i j
    refine Fin.addCases (fun i₁ ↦ ?_) (fun i₂ ↦ ?_) i
    · rw [QRegister.concat_apply_left]; exact hak.ne i₁ j
    · rw [QRegister.concat_apply_right]
      exact QRegister.ne_apply_of_not_mem_image rCarry wMsb hkm j
  have hqy : q0 ∉ rY.image := fun hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
    revert hi
    refine Fin.addCases (fun i₁ hi ↦ ?_) (fun i₂ hi ↦ ?_) i
    · dsimp only [rY] at hi; rw [QRegister.concat_apply_left] at hi;
      exact hqa ((QRegister.mem_image _ _).mpr ⟨i₁, hi⟩)
    · dsimp only [rY] at hi; rw [QRegister.concat_apply_right] at hi; exact hqm hi.symm
  let prep : Circuit n := cnotRegCirc q0 rAng hqa ;;ᶜ Circuit.CNOT q0 wMsb hqm
  .seq (.circuit prep)
    (.seq (gidneyAddAux v q0 rCatTop rY rCarry hcy hck hyk hqc hqy hqk)
      (.circuit (Circuit.CNOT q0 wMsb hqm ;;ᶜ cnotRegCirc q0 rAng hqa)))

@[simp] theorem count_signedPhaseKickback_t (v : Var) {b' : ℕ} (q0 : Wire n)
    (rAng : QRegister b' n) (rCatTop : QRegister (b' + 1) n)
    (rCarry : QRegister b' n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (signedPhaseKickback v q0 rAng rCatTop rCarry wMsb
        h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.T = 4 * b' := by
  simp [signedPhaseKickback]

@[simp] theorem count_signedPhaseKickback_toff (v : Var) {b' : ℕ} (q0 : Wire n)
    (rAng : QRegister b' n) (rCatTop : QRegister (b' + 1) n)
    (rCarry : QRegister b' n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (signedPhaseKickback v q0 rAng rCatTop rCarry wMsb
        h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.TOFF = 0 := by
  simp [signedPhaseKickback]

theorem cleanSim_signedPhaseKickback [DecidableEq Var] (v : Var) {b' : ℕ} (q0 : Wire n)
    (rAng : QRegister b' n) (rCatTop : QRegister (b' + 1) n)
    (rCarry : QRegister b' n) (wMsb : Wire n)
    (hqa : q0 ∉ rAng.image) (hqc : q0 ∉ rCatTop.image)
    (hqk : q0 ∉ rCarry.image) (hqm : q0 ≠ wMsb)
    (hac : rAng.DisjointWires rCatTop) (hak : rAng.DisjointWires rCarry) (ham : wMsb ∉ rAng.image)
    (hck : rCatTop.DisjointWires rCarry) (hcm : wMsb ∉ rCatTop.image) (hkm : wMsb ∉ rCarry.image) :
    have hkm_reg : rCarry.DisjointWires (QRegister.singleton wMsb) := by
      rw [QRegister.disjoint_iff]; intro i _j
      exact (QRegister.ne_apply_of_not_mem_image rCarry wMsb hkm i).symm
    let shift : BitAssignment n → ℕ := fun β ↦
      if β q0 = 0 then regNat rAng β else 2 ^ (b' + 1) - regNat rAng β
    have hshift : ∀ β₁ β₂, (∀ q, q ∉ rCatTop.image → β₁ q = β₂ q) → shift β₁ = shift β₂ := by
      intro β₁ β₂ heq
      have hq : β₁ q0 = β₂ q0 := heq q0 hqc
      have ha : regNat rAng β₁ = regNat rAng β₂ := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits b').symm; funext i
        exact heq (rAng i) (hac.apply_not_mem_right i)
      simp only [shift, hq, ha]
    CleanSim v (rCarry.concat (QRegister.singleton wMsb) hkm_reg)
      (shiftAddPermUnitary rCatTop shift hshift)
      (signedPhaseKickback v q0 rAng rCatTop rCarry wMsb
        hqa hqc hqk hqm hac hak ham hck hcm hkm) := by
  intro hkm_reg shift hshift
  unfold signedPhaseKickback
  let rAnc := rCarry.concat (QRegister.singleton wMsb) hkm_reg
  have ham_reg : rAng.DisjointWires (QRegister.singleton wMsb) := by
    rw [QRegister.disjoint_iff]; intro i j
    exact (QRegister.ne_apply_of_not_mem_image rAng wMsb ham i).symm
  let rY : QRegister (b' + 1) n := rAng.concat (QRegister.singleton wMsb) ham_reg
  have hcy : rCatTop.DisjointWires rY :=
    disjoint_concat_right rCatTop rAng (QRegister.singleton wMsb) ham_reg
      (QRegister.disjoint_comm.mp hac) (by
        rw [QRegister.disjoint_iff]; intro i j
        exact (QRegister.ne_apply_of_not_mem_image rCatTop wMsb hcm i).symm)
  have hyk : rY.DisjointWires rCarry := by
    rw [QRegister.disjoint_iff]; intro i j
    refine Fin.addCases (fun i₁ ↦ ?_) (fun i₂ ↦ ?_) i
    · rw [QRegister.concat_apply_left]; exact hak.ne i₁ j
    · rw [QRegister.concat_apply_right]
      exact QRegister.ne_apply_of_not_mem_image rCarry wMsb hkm j
  have hqy : q0 ∉ rY.image := fun hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
    revert hi
    refine Fin.addCases (fun i₁ hi ↦ ?_) (fun i₂ hi ↦ ?_) i
    · dsimp only [rY] at hi; rw [QRegister.concat_apply_left] at hi;
      exact hqa ((QRegister.mem_image _ _).mpr ⟨i₁, hi⟩)
    · dsimp only [rY] at hi; rw [QRegister.concat_apply_right] at hi; exact hqm hi.symm
  have hgid_k := cleanSim_gidneyAddAux v q0 rCatTop rY rCarry hcy hck hyk hqc hqy hqk
  have hprep_k : CleanSim v rCarry (cnotRegCirc q0 rAng hqa ;;ᶜ Circuit.CNOT q0 wMsb hqm).eval
      (.circuit (cnotRegCirc q0 rAng hqa ;;ᶜ Circuit.CNOT q0 wMsb hqm)) :=
    CleanSim.of_circuit_disjoint v _ _ (Finset.disjoint_left.mpr fun q hq hm ↦ by
      simp only [Circuit.support, Finset.mem_union] at hq
      rcases hq with h1 | h2
      · rcases support_cnotRegCirc_subset q0 rAng hqa q h1 with rfl | hma
        · exact hqk hm
        · rw [QRegister.mem_image] at hma hm; rcases hma with ⟨i, rfl⟩; rcases hm with ⟨j, hj⟩
          exact hak.ne i j hj.symm
      · simp only [QRegister.mem_image] at h2
        rcases h2 with ⟨i, hi⟩
        fin_cases i
        · rw [← hi] at hm; exact hqk hm
        · rw [← hi] at hm; exact hkm hm)
  have hpost_k : CleanSim v rCarry (Circuit.CNOT q0 wMsb hqm ;;ᶜ cnotRegCirc q0 rAng hqa).eval
      (.circuit (Circuit.CNOT q0 wMsb hqm ;;ᶜ cnotRegCirc q0 rAng hqa)) :=
    CleanSim.of_circuit_disjoint v _ _ (Finset.disjoint_left.mpr fun q hq hm ↦ by
      simp only [Circuit.support, Finset.mem_union] at hq
      rcases hq with h2 | h1
      · simp only [QRegister.mem_image] at h2
        rcases h2 with ⟨i, hi⟩
        fin_cases i
        · rw [← hi] at hm; exact hqk hm
        · rw [← hi] at hm; exact hkm hm
      · rcases support_cnotRegCirc_subset q0 rAng hqa q h1 with rfl | hma
        · exact hqk hm
        · rw [QRegister.mem_image] at hma hm; rcases hma with ⟨i, rfl⟩; rcases hm with ⟨j, hj⟩
          exact hak.ne i j hj.symm)
  have hseq_k := hprep_k.seq (hgid_k.seq hpost_k)
  have hcomm_target : (shiftAddPermUnitary rCatTop shift hshift).1 * rAnc.basisOutcomeProjector 0 =
      rAnc.basisOutcomeProjector 0 * (shiftAddPermUnitary rCatTop shift hshift).1 := by
    apply comm_projector_of_ket; intro β
    rw [shiftAddPermUnitary_mulVec_ket, ket_reg_projector_zero]
    have hbit : ∀ i, setRegNat β rCatTop (regNat rCatTop β + shift β) (rAnc i) = β (rAnc i) := by
      intro i; apply setRegNat_apply_outside; intro hm
      revert hm
      refine Fin.addCases (fun j hm ↦ ?_) (fun j hm ↦ ?_) i
      · dsimp only [rAnc] at hm; rw [QRegister.concat_apply_left] at hm;
        exact hck.apply_not_mem_left j hm
      · dsimp only [rAnc] at hm; rw [QRegister.concat_apply_right] at hm; exact hcm hm
    simp [hbit]
  let U_big : Unitary (2 ^ n) :=
    ((Circuit.CNOT q0 wMsb hqm ;;ᶜ cnotRegCirc q0 rAng hqa).eval *
      addRegUnitary q0 rCatTop rY hcy hqc) *
      (cnotRegCirc q0 rAng hqa ;;ᶜ Circuit.CNOT q0 wMsb hqm).eval
  have hagree : U_big.1 * rAnc.basisOutcomeProjector 0 =
      (shiftAddPermUnitary rCatTop shift hshift).1 * rAnc.basisOutcomeProjector 0 := by
    apply matrix_ext_ket; intro β
    dsimp only [U_big]
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases hanc0 : ∀ i, β (rAnc i) = 0
    · rw [ite_eq_left hanc0]
      have hmsb0 : β wMsb = 0 := by
        simpa [rAnc, QRegister.concat_apply_right] using hanc0 (Fin.natAdd b' 0)
      have hry_split : ∀ β' : BitAssignment n,
        regNat rY β' = regNat rAng β' + 2 ^ b' * (β' wMsb).val := by
        intro β'
        have hsp := regNat_init rY β'
        have hinit : regNat (regInit rY) β' = regNat rAng β' := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits b').symm; funext i
          exact congrArg β' (QRegister.concat_apply_left rAng (QRegister.singleton wMsb) ham_reg i)
        have hlast_idx : (Fin.last b' : Fin (b' + 1)) = Fin.natAdd b' 0 := by ext; simp
        have hlast : rY (Fin.last b') = wMsb := by
          rw [hlast_idx];
          exact QRegister.concat_apply_right rAng (QRegister.singleton wMsb) ham_reg 0
        rw [hsp, hinit, hlast, mul_comm]
      rw [eval_seq_mulVec, eval_seq_mulVec, shiftAddPermUnitary_mulVec_ket, ket_cnotRegCirc]
      rcases bit_cases (β q0) with hq0 | hq0
      · have hne1 : β q0 ≠ 1 := by simp [hq0]
        have hupd : Function.update β wMsb (β wMsb + β q0) = β := by simp [hq0]
        rw [ite_eq_right hne1, ket_CNOT, hupd, addRegUnitary, permBitsUnitary_mulVec_ket,
          addRegPerm, Equiv.coe_fn_mk, ket_CNOT]
        have hq_post : setRegNat β rCatTop (regNat rCatTop β + regNat rY β + (β q0).val) q0 = 0 :=
          by
          rw [setRegNat_apply_outside _ _ _ _ hqc, hq0]
        have hupd2 :
          Function.update (setRegNat β rCatTop (regNat rCatTop β + regNat rY β + (β q0).val))
            wMsb (setRegNat β rCatTop (regNat rCatTop β + regNat rY β + (β q0).val) wMsb +
              setRegNat β rCatTop (regNat rCatTop β + regNat rY β + (β q0).val) q0) =
            setRegNat β rCatTop (regNat rCatTop β + regNat rY β + (β q0).val) := by
          simp [hq_post]
        rw [hupd2, ket_cnotRegCirc, ite_eq_right (by simp [hq_post])]
        have hry : regNat rY β = regNat rAng β := by rw [hry_split β, hmsb0]; simp
        simp [shift, hq0, hry]
      · rw [ite_eq_left hq0, ket_CNOT]
        set β1 := Function.update (regNotFn rAng β) wMsb (regNotFn rAng β wMsb + regNotFn rAng β q0)
        have hβ1_q0 : β1 q0 = 1 := by
          dsimp only [β1]
          rw [Function.update_of_ne hqm, regNotFn_apply_outside _ _ _ hqa, hq0]
        have hβ1_msb : β1 wMsb = 1 := by
          dsimp only [β1]
          rw [Function.update_self, regNotFn_apply_outside _ _ _ ham,
            regNotFn_apply_outside _ _ _ hqa, hmsb0, hq0, zero_add]
        have hβ1_cat : regNat rCatTop β1 = regNat rCatTop β := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits (b' + 1)).symm; funext i
          dsimp only [β1]
          rw [Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rCatTop wMsb hcm i).symm,
            regNotFn_apply_outside _ _ _ (hac.apply_not_mem_left i)]
        have hβ1_y : regNat rY β1 = 2 ^ b' - 1 - regNat rAng β + 2 ^ b' := by
          have hrang : regNat rAng β1 = 2 ^ b' - 1 - regNat rAng β := by
            have h1 : regNat rAng β1 = regNat rAng (regNotFn rAng β) := by
              unfold regNat localIdx; congr 1; apply congrArg (basisBits b').symm; funext i
              dsimp only [β1]
              exact Function.update_of_ne
                (QRegister.ne_apply_of_not_mem_image rAng wMsb ham i).symm _ _
            have h2 := regNat_regNotFn rAng β
            omega
          rw [hry_split β1, hrang, hβ1_msb, ZMod.val_one, mul_one]
        have hq_post :
          setRegNat β1 rCatTop (regNat rCatTop β1 + regNat rY β1 + (β1 q0).val) q0 = 1 := by
          rw [setRegNat_apply_outside _ _ _ _ hqc, hβ1_q0]
        rw [addRegUnitary, permBitsUnitary_mulVec_ket, addRegPerm, Equiv.coe_fn_mk,
          ket_CNOT, ket_cnotRegCirc, ite_eq_left (by rw [Function.update_of_ne hqm, hq_post])]
        have hval_eq : regNat rCatTop β1 + regNat rY β1 + (β1 q0).val =
            regNat rCatTop β + (2 ^ (b' + 1) - regNat rAng β) := by
          rw [hβ1_cat, hβ1_y, hβ1_q0, ZMod.val_one]
          have hlt := regNat_lt rAng β
          have hpow : 2 ^ (b' + 1) = 2 ^ b' + 2 ^ b' := by rw [pow_succ]; omega
          omega
        rw [hval_eq]
        apply congrArg ket; funext q
        by_cases hqc' : q ∈ rCatTop.image
        · rw [QRegister.mem_image] at hqc'; rcases hqc' with ⟨i, rfl⟩
          rw [regNotFn_apply_outside _ _ _ (hac.apply_not_mem_left i),
            Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rCatTop wMsb hcm i).symm,
            setRegNat_apply_reg, setRegNat_apply_reg]
          simp [shift, hq0]
        · by_cases hqa' : q ∈ rAng.image
          · rw [QRegister.mem_image] at hqa'; rcases hqa' with ⟨i, rfl⟩
            rw [regNotFn_apply_mem,
              Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rAng wMsb ham i).symm,
              setRegNat_apply_outside _ _ _ _ hqc']
            dsimp only [β1]
            rw [Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rAng wMsb ham i).symm,
              regNotFn_apply_mem, add_assoc, one_add_one_zmod2, add_zero,
              setRegNat_apply_outside _ _ _ _ hqc']
          · by_cases hqm' : q = wMsb
            · rw [hqm', regNotFn_apply_outside _ _ _ ham, Function.update_self,
                setRegNat_apply_outside _ _ _ _ hcm, setRegNat_apply_outside _ _ _ _ hqc,
                hβ1_q0, hβ1_msb, one_add_one_zmod2,
                setRegNat_apply_outside _ _ _ _ hcm, hmsb0]
            · rw [regNotFn_apply_outside _ _ _ hqa', Function.update_of_ne hqm',
                setRegNat_apply_outside _ _ _ _ hqc']
              dsimp only [β1]
              rw [Function.update_of_ne hqm',
                regNotFn_apply_outside _ _ _ hqa', setRegNat_apply_outside _ _ _ _ hqc']
    · rw [ite_eq_right hanc0]; simp only [Matrix.mulVec_zero]
  have hcomm_big : U_big.1 * rAnc.basisOutcomeProjector 0 =
      rAnc.basisOutcomeProjector 0 * U_big.1 :=
    unitary_comm_proj_of_mul_eq _ _ (rAnc.basisOutcomeProjector 0)
      (QRegister.basisOutcomeProjector_conjTranspose _ 0) hcomm_target hagree
  have hseq_anc : CleanSim v rAnc U_big _ := hseq_k.expand_anc (fun q hm ↦ by
    rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
    exact ⟨Fin.castAdd 1 i, by simp [rAnc, QRegister.concat_apply_left]⟩) hcomm_big
  exact hseq_anc.congr hcomm_target hagree

/-- Controlled Givens rotation `givensGateDyn` (`8 * b'` `T` gates, `0` `TOFF`):
implements `givens2QUnitary q0 q1 h01 ((if sgn then -1 else 1) * 2 * (2π * regNat rAng / 2^(b'+1)))`
catalytically using `rCatTop` (`b' + 1` top bits of `rCat`) and `b' + 1` clean ancillas `rCarry ++
[wMsb]`. -/
def givensGateDyn (v : Var) {b' : ℕ} (sgn : Bool)
    (q0 q1 : Wire n) (h01 : q0 ≠ q1)
    (rAng : QRegister b' n) (rCatTop : QRegister (b' + 1) n)
    (rCarry : QRegister b' n) (wMsb : Wire n)
    (h0a : q0 ∉ rAng.image) (h0c : q0 ∉ rCatTop.image) (h0k : q0 ∉ rCarry.image) (h0m : q0 ≠ wMsb)
    (_h1a : q1 ∉ rAng.image) (_h1c : q1 ∉ rCatTop.image) (_h1k : q1 ∉ rCarry.image) (_h1m : q1 ≠
      wMsb)
    (hac : rAng.DisjointWires rCatTop) (hak : rAng.DisjointWires rCarry) (ham : wMsb ∉ rAng.image)
    (hck : rCatTop.DisjointWires rCarry) (hcm : wMsb ∉ rCatTop.image) (hkm : wMsb ∉ rCarry.image) :
    DynamicCircuit Var n :=
  let kick := signedPhaseKickback v q0 rAng rCatTop rCarry wMsb
    h0a h0c h0k h0m hac hak ham hck hcm hkm
  let kickNeg := DynamicCircuit.seq (.circuit (Circuit.X q0))
    (.seq kick (.circuit (Circuit.X q0)))
  let firstKick := if sgn then kickNeg else kick
  let secondKick := if sgn then kick else kickNeg
  let pre : Circuit n := Circuit.CNOT q0 q1 h01 ;;ᶜ (Circuit.S q0).inverse ;;ᶜ Circuit.H q0
  let post : Circuit n := Circuit.H q0 ;;ᶜ Circuit.S q0 ;;ᶜ Circuit.CNOT q0 q1 h01
  .seq (.circuit pre)
    (.seq firstKick
      (.seq (.circuit (Circuit.CNOT q1 q0 h01.symm))
        (.seq secondKick
          (.seq (.circuit (Circuit.CNOT q1 q0 h01.symm))
            (.circuit post)))))

theorem count_givensGateDyn_t (v : Var) {b' : ℕ} (sgn : Bool)
    (q0 q1 : Wire n) (h01 : q0 ≠ q1)
    (rAng : QRegister b' n) (rCatTop : QRegister (b' + 1) n)
    (rCarry : QRegister b' n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14) :
    (givensGateDyn v sgn q0 q1 h01 rAng rCatTop rCarry wMsb
        h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14).count PrimitiveGate.T = 8 * b' := by
  unfold givensGateDyn
  cases sgn <;> simp [DynamicCircuit.count, Circuit.count, Circuit.inverse, Circuit.inverseGate,
    Circuit.sequence] <;> omega

theorem count_givensGateDyn_toff (v : Var) {b' : ℕ} (sgn : Bool)
    (q0 q1 : Wire n) (h01 : q0 ≠ q1)
    (rAng : QRegister b' n) (rCatTop : QRegister (b' + 1) n)
    (rCarry : QRegister b' n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14) :
    (givensGateDyn v sgn q0 q1 h01 rAng rCatTop rCarry wMsb
        h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14).count PrimitiveGate.TOFF = 0 := by
  unfold givensGateDyn
  cases sgn <;> simp [DynamicCircuit.count, Circuit.count, Circuit.inverse, Circuit.inverseGate,
    Circuit.sequence]

/-- Controlled Givens unitary: applies `givens2QUnitary q0 q1 h01` with angle
`± 2 * (2π * regNat rAng β / 2^(b'+1))` read from `rAng`. -/
noncomputable def ctrlGivensUnitary {b' : ℕ} (sgn : Bool)
    (q0 q1 : Wire n) (h01 : q0 ≠ q1) (rAng : QRegister b' n)
    (_h0a : q0 ∉ rAng.image) (_h1a : q1 ∉ rAng.image) : Unitary (2 ^ n) :=
  let θ (β : BitAssignment n) : ℝ :=
    (if sgn then -1 else 1) * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1))
  let Dp : Unitary (2 ^ n) :=
    diagPhaseUnitary (fun β ↦
      Complex.exp (if β q0 = 0 then Complex.I * θ β else -(Complex.I * θ β)))
      (fun β ↦ by
        by_cases hb : β q0 = 0 <;>
          simp [hb, ← Complex.exp_conj, ← Complex.exp_add])
  let Dm : Unitary (2 ^ n) :=
    diagPhaseUnitary (fun β ↦
      Complex.exp (if β q0 = 0 then -(Complex.I * θ β) else Complex.I * θ β))
      (fun β ↦ by
        by_cases hb : β q0 = 0 <;>
          simp [hb, ← Complex.exp_conj, ← Complex.exp_add])
  let C01 := (Circuit.CNOT q0 q1 h01).eval
  let C10 := (Circuit.CNOT q1 q0 h01.symm).eval
  let H0 := (Circuit.H q0).eval
  let S0 := (Circuit.S q0).eval
  let S0inv := (Circuit.S q0).inverse.eval
  C01 * S0 * H0 * C10 * Dm * C10 * Dp * H0 * S0inv * C01

theorem ctrlGivensUnitary_mulVec_ket {b' : ℕ} (sgn : Bool)
    (q0 q1 : Wire n) (h01 : q0 ≠ q1) (rAng : QRegister b' n)
    (h0a : q0 ∉ rAng.image) (h1a : q1 ∉ rAng.image) (β : BitAssignment n) :
    (ctrlGivensUnitary sgn q0 q1 h01 rAng h0a h1a).1 *ᵥ ket β =
      (givens2QUnitary q0 q1 h01
        ((if sgn then -1 else 1) * 2 * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1)))).1 *ᵥ ket β :=
          by
  let θ0 : ℝ := (if sgn then -1 else 1) * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1))
  have h2θ : (if sgn then -1 else 1) * 2 * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1)) = 2 * θ0 :=
    by
    dsimp only [θ0]; ring
  rw [h2θ, ← givens2QUnitary_eq_phaseDecomp q0 q1 h01 θ0]
  dsimp only [ctrlGivensUnitary]
  let s : ZMod 2 → ZMod 2 → BitAssignment n :=
    fun a b ↦ Function.update (Function.update β q0 a) q1 b
  have hreg_s : ∀ a b, regNat rAng (s a b) = regNat rAng β := fun a b ↦ by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits b').symm; funext i
    dsimp only [s]
    rw [Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rAng q1 h1a i).symm,
      Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rAng q0 h0a i).symm]
  have hβ_eq : β = s (β q0) (β q1) := by
    funext w; by_cases hw1 : w = q1
    · subst hw1; simp [s]
    · by_cases hw0 : w = q0
      · subst hw0; simp [s, hw1]
      · simp [s, hw1, hw0]
  have hs0 : ∀ a b, s a b q0 = a := fun a b ↦ by simp [s, h01]
  have hs1 : ∀ a b, s a b q1 = b := fun a b ↦ by simp [s]
  have hsu0 : ∀ a b c, Function.update (s a b) q0 c = s c b := fun a b c ↦ by
    funext w; by_cases hw1 : w = q1
    · subst hw1; simp [s, h01.symm]
    · by_cases hw0 : w = q0
      · subst hw0; simp [s, hw1]
      · simp [s, hw1, hw0]
  have hsu1 : ∀ a b c, Function.update (s a b) q1 c = s a c := fun a b c ↦ by
    funext w; by_cases hw1 : w = q1
    · subst hw1; simp [s]
    · simp [s, hw1]
  have hSinv_eq : (Circuit.S q0).inverse.eval = (Circuit.S q0 ;;ᶜ Circuit.Z q0).eval := by
    simp [Circuit.inverse, Circuit.inverseGate, Circuit.sequence]
  conv_lhs => rw [hβ_eq]
  conv_rhs => rw [hβ_eq]
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, hSinv_eq, eval_seq_mulVec,
    ket_CNOT, ket_S, ket_Z, ket_H, diagPhaseUnitary_mulVec_ket,
    Matrix.mulVec_add, Matrix.mulVec_smul, hs0, hs1, hsu0, hsu1, hreg_s]
  rfl

/-- Clean-ancilla & catalytic correctness of `givensGateDyn` (`8 * b'` `T`, `0` `TOFF`)! -/
theorem cleanSim_catEquiv_givensGateDyn [DecidableEq Var] (v : Var) {b' b_cat : ℕ}
    (hb : b' + 1 ≤ b_cat) (sgn : Bool)
    (q0 q1 : Wire n) (h01 : q0 ≠ q1)
    (rAng : QRegister b' n) (rCat : QRegister b_cat n)
    (rCarry : QRegister b' n) (wMsb : Wire n)
    (h0a : q0 ∉ rAng.image) (h0cat : q0 ∉ rCat.image) (h0k : q0 ∉ rCarry.image) (h0m : q0 ≠ wMsb)
    (h1a : q1 ∉ rAng.image) (h1cat : q1 ∉ rCat.image) (h1k : q1 ∉ rCarry.image) (h1m : q1 ≠ wMsb)
    (hacat : rAng.DisjointWires rCat) (hak : rAng.DisjointWires rCarry) (ham : wMsb ∉ rAng.image)
    (hcatk : rCat.DisjointWires rCarry) (hcatm : wMsb ∉ rCat.image) (hkm : wMsb ∉ rCarry.image) :
    let rCatTop : QRegister (b' + 1) n :=
      regDrop (castReg rCat (show b_cat = (b_cat - (b' + 1)) + (b' + 1) by omega))
    have htop_sub : ∀ q, q ∈ rCatTop.image → q ∈ rCat.image := fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
      exact ⟨Fin.cast (by omega) (Fin.natAdd (b_cat - (b' + 1)) i), rfl⟩
    have h0c : q0 ∉ rCatTop.image := fun hm ↦ h0cat (htop_sub _ hm)
    have h1c : q1 ∉ rCatTop.image := fun hm ↦ h1cat (htop_sub _ hm)
    have hac : rAng.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hacat.apply_not_mem_right i (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    have hck : rCatTop.DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hcatk.apply_not_mem_left j (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hcm : wMsb ∉ rCatTop.image := fun hm ↦ hcatm (htop_sub _ hm)
    have hkm_reg : rCarry.DisjointWires (QRegister.singleton wMsb) := by
      rw [QRegister.disjoint_iff]; intro i _j
      exact (QRegister.ne_apply_of_not_mem_image rCarry wMsb hkm i).symm
    ∃ U_full : Unitary (2 ^ n),
      CleanSim v (rCarry.concat (QRegister.singleton wMsb) hkm_reg) U_full
        (givensGateDyn v sgn q0 q1 h01 rAng rCatTop rCarry wMsb
          h0a h0c h0k h0m h1a h1c h1k h1m hac hak ham hck hcm hkm) ∧
      CatEquiv rCat U_full (ctrlGivensUnitary sgn q0 q1 h01 rAng h0a h1a) ∧
      PreservesOutside ({q0, q1} ∪ rCat.image) U_full := by
  intro rCatTop htop_sub h0c h1c hac hck hcm hkm_reg
  let rAnc := rCarry.concat (QRegister.singleton wMsb) hkm_reg
  have h0anc : q0 ∉ rAnc.image := fun hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
    revert hi
    refine Fin.addCases (fun j hi ↦ ?_) (fun j hi ↦ ?_) i
    · dsimp only [rAnc] at hi; rw [QRegister.concat_apply_left] at hi;
      exact h0k ((QRegister.mem_image _ _).mpr ⟨j, hi⟩)
    · dsimp only [rAnc] at hi; rw [QRegister.concat_apply_right] at hi; exact h0m hi.symm
  have h1anc : q1 ∉ rAnc.image := fun hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
    revert hi
    refine Fin.addCases (fun j hi ↦ ?_) (fun j hi ↦ ?_) i
    · dsimp only [rAnc] at hi; rw [QRegister.concat_apply_left] at hi;
      exact h1k ((QRegister.mem_image _ _).mpr ⟨j, hi⟩)
    · dsimp only [rAnc] at hi; rw [QRegister.concat_apply_right] at hi; exact h1m hi.symm
  -- Signed kickback CleanSim + CatEquiv
  have hkick_sim := cleanSim_signedPhaseKickback v q0 rAng rCatTop rCarry wMsb
    h0a h0c h0k h0m hac hak ham hck hcm hkm
  let shift : BitAssignment n → ℕ := fun β ↦
    if β q0 = 0 then regNat rAng β else 2 ^ (b' + 1) - regNat rAng β
  have hshift_cat : ∀ β₁ β₂, (∀ q, q ∉ rCat.image → β₁ q = β₂ q) → shift β₁ = shift β₂ := by
    intro β₁ β₂ heq
    have hq : β₁ q0 = β₂ q0 := heq q0 h0cat
    have ha : regNat rAng β₁ = regNat rAng β₂ := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits b').symm; funext i
      exact heq (rAng i) (hacat.apply_not_mem_right i)
    simp only [shift, hq, ha]
  have hkick_cat_raw := CatEquiv.addShiftTop hb rCat shift hshift_cat
  -- Show the resulting phase is `exp(if β q0 = 0 then I * θ else -I * θ)`!
  let θ_pos (β : BitAssignment n) : ℝ := 2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1)
  let Dp_pos : Unitary (2 ^ n) :=
    diagPhaseUnitary (fun β ↦
      Complex.exp (if β q0 = 0 then Complex.I * θ_pos β else -(Complex.I * θ_pos β)))
      (fun β ↦ by by_cases h : β q0 = 0 <;> simp [h, ← Complex.exp_conj, ← Complex.exp_add])
  have hDp_eq : diagPhaseUnitary (fun β ↦
    Complex.exp (2 * π * Complex.I * (shift β : ℂ) / 2 ^ (b' + 1)))
      (fun β ↦ by
        have hr : star (Complex.exp (2 * π * Complex.I * (shift β : ℂ) / 2 ^ (b' + 1))) =
            Complex.exp (-(2 * π * Complex.I * (shift β : ℂ) / 2 ^ (b' + 1))) := by
          rw [Complex.star_def, ← Complex.exp_conj]; congr 1
          simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
        rw [hr, ← Complex.exp_add]; simp) = Dp_pos := by
    apply unitary_ext_ket; intro β
    rw [diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket]
    congr 1
    by_cases h0 : β q0 = 0
    · simp only [shift, h0, ↓reduceIte, θ_pos]; push_cast; congr 1; ring
    · simp only [shift, h0, ↓reduceIte, θ_pos]
      have hle : regNat rAng β ≤ 2 ^ (b' + 1) := by
        have := regNat_lt rAng β; rw [pow_succ]; omega
      have hsub :
        ((2 ^ (b' + 1) - regNat rAng β : ℕ) : ℂ) = (2 : ℂ) ^ (b' + 1) - (regNat rAng β : ℂ) := by
        rw [Nat.cast_sub hle]; push_cast; rfl
      rw [hsub]
      have h2ne : (2 : ℂ) ^ (b' + 1) ≠ 0 := pow_ne_zero _ (by norm_num)
      have harg : 2 * π * Complex.I * ((2 : ℂ) ^ (b' + 1) - (regNat rAng β : ℂ)) / 2 ^ (b' + 1) =
          (2 * π * Complex.I) + -(Complex.I * (2 * π * (regNat rAng β : ℂ) / 2 ^ (b' + 1))) := by
        field_simp [h2ne]; ring
      push_cast; rw [harg, Complex.exp_add, Complex.exp_two_pi_mul_I, one_mul]
  rw [hDp_eq] at hkick_cat_raw
  -- Conjugating by X(q0) negates the phase: gives Dm_pos!
  let Dm_pos : Unitary (2 ^ n) :=
    diagPhaseUnitary (fun β ↦
      Complex.exp (if β q0 = 0 then -(Complex.I * θ_pos β) else Complex.I * θ_pos β))
      (fun β ↦ by by_cases h : β q0 = 0 <;> simp [h, ← Complex.exp_conj, ← Complex.exp_add])
  have hX_sim : CleanSim v rAnc (Circuit.X q0).eval (.circuit (Circuit.X q0)) :=
    CleanSim.of_circuit_disjoint v _ _ (Finset.disjoint_left.mpr fun q hq hm ↦ by
      simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; rw [hq] at hm;
      exact h0anc hm)
  have hX_cat : CatEquiv rCat (Circuit.X q0).eval (Circuit.X q0).eval :=
    CatEquiv.of_circuit_disjoint rCat _ (fun q hq hm ↦ by
      simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; rw [hq] at hm;
      exact h0cat hm)
  have hX_Dm : (Circuit.X q0).eval * Dp_pos * (Circuit.X q0).eval = Dm_pos := by
    apply unitary_ext_ket; intro β
    dsimp only [Dp_pos, Dm_pos]
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_X, diagPhaseUnitary_mulVec_ket,
      Matrix.mulVec_smul, Function.update_self, Function.update_idem]
    have hreg_x : regNat rAng (Function.update β q0 (β q0 + 1)) = regNat rAng β := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits b').symm; funext i
      exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rAng q0 h0a i).symm _ _
    have hback : Function.update β q0 (β q0 + 1 + 1) = β := by
      funext w; by_cases hw : w = q0
      · subst hw; simp [add_assoc, one_add_one_zmod2]
      · simp [hw]
    rw [hback]; dsimp only [θ_pos]; rw [hreg_x]
    rcases bit_cases (β q0) with h0 | h0 <;> simp [h0, one_add_one_zmod2]
  have hkickNeg_sim := hX_sim.seq (hkick_sim.seq hX_sim)
  have hkickNeg_cat := hX_cat.mul (hkick_cat_raw.mul hX_cat)
  rw [hX_Dm] at hkickNeg_cat
  -- Clifford layers CleanSim + CatEquiv
  let pre : Circuit n := Circuit.CNOT q0 q1 h01 ;;ᶜ (Circuit.S q0).inverse ;;ᶜ Circuit.H q0
  let post : Circuit n := Circuit.H q0 ;;ᶜ Circuit.S q0 ;;ᶜ Circuit.CNOT q0 q1 h01
  have hsupp_pre : ∀ q ∈ pre.support, q = q0 ∨ q = q1 := fun q hq ↦ by
    simp only [pre, Circuit.support_seq, Circuit.support_cnot, Circuit.support_inverse,
      Circuit.S, Circuit.H, Circuit.support_single, Finset.mem_union, Finset.mem_insert,
      Finset.mem_singleton] at hq
    tauto
  have hsupp_post : ∀ q ∈ post.support, q = q0 ∨ q = q1 := fun q hq ↦ by
    simp only [post, Circuit.support_seq, Circuit.support_cnot,
      Circuit.S, Circuit.H, Circuit.support_single, Finset.mem_union, Finset.mem_insert,
      Finset.mem_singleton] at hq
    tauto
  have hsupp_c10 : ∀ q ∈ (Circuit.CNOT q1 q0 h01.symm).support, q = q0 ∨ q = q1 := fun q hq ↦ by
    simp only [Circuit.support_cnot, Finset.mem_insert, Finset.mem_singleton] at hq
    tauto
  have hpre_sim : CleanSim v rAnc pre.eval (.circuit pre) :=
    CleanSim.of_circuit_disjoint v _ _ (Finset.disjoint_left.mpr fun q hq hm ↦ by
      exact (hsupp_pre q hq).elim (fun h ↦ h0anc (h ▸ hm)) (fun h ↦ h1anc (h ▸ hm)))
  have hpre_cat : CatEquiv rCat pre.eval pre.eval :=
    CatEquiv.of_circuit_disjoint rCat _ (fun q hq hm ↦ by
      exact (hsupp_pre q hq).elim (fun h ↦ h0cat (h ▸ hm)) (fun h ↦ h1cat (h ▸ hm)))
  have hpost_sim : CleanSim v rAnc post.eval (.circuit post) :=
    CleanSim.of_circuit_disjoint v _ _ (Finset.disjoint_left.mpr fun q hq hm ↦ by
      exact (hsupp_post q hq).elim (fun h ↦ h0anc (h ▸ hm)) (fun h ↦ h1anc (h ▸ hm)))
  have hpost_cat : CatEquiv rCat post.eval post.eval :=
    CatEquiv.of_circuit_disjoint rCat _ (fun q hq hm ↦ by
      exact (hsupp_post q hq).elim (fun h ↦ h0cat (h ▸ hm)) (fun h ↦ h1cat (h ▸ hm)))
  have hc10_sim :
    CleanSim v rAnc (Circuit.CNOT q1 q0 h01.symm).eval (.circuit (Circuit.CNOT q1 q0 h01.symm)) :=
    CleanSim.of_circuit_disjoint v _ _ (Finset.disjoint_left.mpr fun q hq hm ↦ by
      exact (hsupp_c10 q hq).elim (fun h ↦ h0anc (h ▸ hm)) (fun h ↦ h1anc (h ▸ hm)))
  have hc10_cat :
    CatEquiv rCat (Circuit.CNOT q1 q0 h01.symm).eval (Circuit.CNOT q1 q0 h01.symm).eval :=
    CatEquiv.of_circuit_disjoint rCat _ (fun q hq hm ↦ by
      exact (hsupp_c10 q hq).elim (fun h ↦ h0cat (h ▸ hm)) (fun h ↦ h1cat (h ▸ hm)))
  have hshift_top_local : ∀ β₁ β₂, (∀ q, q ∉ rCatTop.image → β₁ q = β₂ q) → shift β₁ = shift β₂ :=
    by
    intro β₁ β₂ heq
    have hq : β₁ q0 = β₂ q0 := heq q0 h0c
    have ha : regNat rAng β₁ = regNat rAng β₂ := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits b').symm; funext i
      exact heq (rAng i) (hac.apply_not_mem_right i)
    simp only [shift, hq, ha]
  have hS_congr : ∀ {r₁ r₂ : QRegister (b' + 1) n} {s₁ s₂ : BitAssignment n → ℕ} {hs₁ hs₂},
      r₁ = r₂ → s₁ = s₂ → shiftAddPermUnitary r₁ s₁ hs₁ = shiftAddPermUnitary r₂ s₂ hs₂ := by
    intro r₁ r₂ s₁ s₂ hs₁ hs₂ hr hs; subst hr; subst hs; rfl
  let U_kick : Unitary (2 ^ n) := shiftAddPermUnitary rCatTop shift hshift_top_local
  have hkick_sim' : CleanSim v rAnc U_kick
      (signedPhaseKickback v q0 rAng rCatTop rCarry wMsb
        h0a h0c h0k h0m hac hak ham hck hcm hkm) := by
    convert hkick_sim using 1
  have hkick_cat : CatEquiv rCat U_kick Dp_pos := by
    convert hkick_cat_raw using 1
  have hkickNeg_sim' := hX_sim.seq (hkick_sim'.seq hX_sim)
  have hkickNeg_cat2 := hX_cat.mul (hkick_cat.mul hX_cat)
  rw [hX_Dm] at hkickNeg_cat2
  have hW_kick : PreservesOutside ({q0, q1} ∪ rCat.image) U_kick :=
    (PreservesOutside.of_shiftAdd rCatTop shift hshift_top_local).mono (fun q hq ↦
      Finset.mem_union_right _ (htop_sub q hq))
  have hW_X : PreservesOutside ({q0, q1} ∪ rCat.image) (Circuit.X q0).eval :=
    (PreservesOutside.of_circuit (Circuit.X q0)).mono (fun q hq ↦ by
      simp [Circuit.X] at hq; simp [hq])
  have hW_kickNeg : PreservesOutside ({q0,
    q1} ∪ rCat.image) ((Circuit.X q0).eval * U_kick * (Circuit.X q0).eval) :=
    hW_X.mul (hW_kick.mul hW_X)
  have hW_pre : PreservesOutside ({q0, q1} ∪ rCat.image) pre.eval :=
    (PreservesOutside.of_circuit pre).mono (fun q hq ↦ by
      rcases hsupp_pre q hq with rfl | rfl <;> simp)
  have hW_post : PreservesOutside ({q0, q1} ∪ rCat.image) post.eval :=
    (PreservesOutside.of_circuit post).mono (fun q hq ↦ by
      rcases hsupp_post q hq with rfl | rfl <;> simp)
  have hW_c10 : PreservesOutside ({q0, q1} ∪ rCat.image) (Circuit.CNOT q1 q0 h01.symm).eval :=
    (PreservesOutside.of_circuit (Circuit.CNOT q1 q0 h01.symm)).mono (fun q hq ↦ by
      rcases hsupp_c10 q hq with rfl | rfl <;> simp)
  cases sgn
  · -- sgn = false: first = kick (Dp_pos), second = kickNeg (Dm_pos)
    refine ⟨_,
      hpre_sim.seq (hkick_sim'.seq (hc10_sim.seq (hkickNeg_sim'.seq (hc10_sim.seq hpost_sim)))), ?_,
      hW_pre.mul (hW_kick.mul (hW_c10.mul (hW_kickNeg.mul (hW_c10.mul hW_post))))⟩
    have hcat_all :=
      hpre_cat.mul (hkick_cat.mul (hc10_cat.mul (hkickNeg_cat2.mul (hc10_cat.mul hpost_cat))))
    have heq : post.eval * (Circuit.CNOT q1 q0 h01.symm).eval * Dm_pos *
        (Circuit.CNOT q1 q0 h01.symm).eval * Dp_pos * pre.eval =
        ctrlGivensUnitary false q0 q1 h01 rAng h0a h1a := by
      dsimp only [pre, post, ctrlGivensUnitary, Dp_pos, Dm_pos, θ_pos]
      simp only [Circuit.eval_seq, Bool.false_eq_true, ↓reduceIte, one_mul, mul_assoc]
    rwa [heq] at hcat_all
  · -- sgn = true: first = kickNeg (Dm_pos), second = kick (Dp_pos)
    refine ⟨_,
      hpre_sim.seq (hkickNeg_sim'.seq (hc10_sim.seq (hkick_sim'.seq (hc10_sim.seq hpost_sim)))), ?_,
      hW_pre.mul (hW_kickNeg.mul (hW_c10.mul (hW_kick.mul (hW_c10.mul hW_post))))⟩
    have hcat_all :=
      hpre_cat.mul (hkickNeg_cat2.mul (hc10_cat.mul (hkick_cat.mul (hc10_cat.mul hpost_cat))))
    have heq : post.eval * (Circuit.CNOT q1 q0 h01.symm).eval * Dp_pos *
        (Circuit.CNOT q1 q0 h01.symm).eval * Dm_pos * pre.eval =
        ctrlGivensUnitary true q0 q1 h01 rAng h0a h1a := by
      have hDp_t : (diagPhaseUnitary (fun β ↦ Complex.exp (if β q0 = 0 then
            Complex.I * ↑((-1 : ℝ) * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1)))
            else -(Complex.I * ↑((-1 : ℝ) * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1))))))
            (fun β ↦ by
              by_cases h : β q0 = 0 <;>
                simp [h, ← Complex.exp_conj, ← Complex.exp_add, map_ofNat])) = Dm_pos := by
        apply unitary_ext_ket; intro β'
        dsimp only [Dm_pos, θ_pos]
        rw [diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket]
        by_cases h : β' q0 = 0 <;> simp [h]
      have hDm_t : (diagPhaseUnitary (fun β ↦ Complex.exp (if β q0 = 0 then
            -(Complex.I * ↑((-1 : ℝ) * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1))))
            else Complex.I * ↑((-1 : ℝ) * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1)))))
            (fun β ↦ by
              by_cases h : β q0 = 0 <;>
                simp [h, ← Complex.exp_conj, ← Complex.exp_add, map_ofNat])) = Dp_pos := by
        apply unitary_ext_ket; intro β'
        dsimp only [Dp_pos, θ_pos]
        rw [diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket]
        by_cases h : β' q0 = 0 <;> simp [h]
      dsimp only [pre, post, ctrlGivensUnitary]
      simp only [Circuit.eval_seq, ↓reduceIte]
      rw [hDp_t, hDm_t]
      simp only [mul_assoc]
    rwa [heq] at hcat_all

end GivensCatalytic

/-! ## Section 3: Ordered Givens Sweep & Controlled Orbital Reflection (`orbReflSelectDyn`) -/

section OrbReflSelect

variable {Var : Type} {n : ℕ}

theorem qreg_ext {k : ℕ} {r₁ r₂ : QRegister k n} (h : ∀ i, r₁ i = r₂ i) : r₁ = r₂ := by
  cases r₁; cases r₂; congr 1; apply Function.Embedding.ext; intro i; exact h i

theorem unitary_conjTranspose_eq_self_of_mul_self (U : Unitary (2 ^ n)) (h : U * U = 1) :
    U.1ᴴ = U.1 := by
  have h1 : U.1 * U.1 = 1 := congrArg Subtype.val h
  have hst : U.1ᴴ * U.1 = 1 := Matrix.mem_unitaryGroup_iff'.mp U.2
  calc U.1ᴴ = U.1ᴴ * 1 := (Matrix.mul_one _).symm
    _ = U.1ᴴ * (U.1 * U.1) := by rw [h1]
    _ = (U.1ᴴ * U.1) * U.1 := (Matrix.mul_assoc _ _ _).symm
    _ = U.1 := by rw [hst, Matrix.one_mul]

/-- Any involutive classical permutation unitary fixing `rCat` and commuting with `writeReg · rCat`
is `CatEquiv` to itself. -/
theorem CatEquiv.of_invol_disjoint {b_cat : ℕ} (rCat : QRegister b_cat n)
    (f : BitAssignment n → BitAssignment n) (hf : ∀ β, f (f β) = β)
    (hfix : ∀ β (i : Fin b_cat), f β (rCat i) = β (rCat i))
    (hwr : ∀ β (bits : Fin b_cat → ZMod 2), f (writeReg β rCat bits) = writeReg (f β) rCat bits) :
    CatEquiv rCat (involUnitary f hf) (involUnitary f hf) := by
  have hloc : ∀ β, localIdx rCat (f β) = localIdx rCat β := fun β ↦ by
    unfold localIdx; congr 1; funext i; exact hfix β i
  refine CatEquiv.refl_of_comm_embed rCat (involUnitary f hf) ?_ ?_
  · apply comm_projector_of_ket; intro β
    rw [involUnitary_mulVec_ket, ket_reg_projector_zero]; simp [hfix]
  · intro V
    apply matrix_ext_ket; intro β
    simp only [← Matrix.mulVec_mulVec, QRegister.embedUnitary_val,
      embedMatrix_mulVec_ket, involUnitary_mulVec_ket, Matrix.mulVec_sum, Matrix.mulVec_smul,
      hloc, hwr]

theorem CatEquiv.of_cswapReg_disjoint {b_cat k : ℕ} (rCat : QRegister b_cat n)
    (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (hc1 : ctrl ∉ r₁.image) (hc2 : ctrl ∉ r₂.image) (h12 : r₁.DisjointWires r₂)
    (hcc : ctrl ∉ rCat.image) (h1c : r₁.DisjointWires rCat) (h2c : r₂.DisjointWires rCat) :
    CatEquiv rCat (cswapRegUnitary ctrl r₁ r₂ hc1 hc2 h12)
      (cswapRegUnitary ctrl r₁ r₂ hc1 hc2 h12) := by
  refine CatEquiv.of_invol_disjoint rCat (cswapRegFn ctrl r₁ r₂)
    (cswapRegFn_invol ctrl r₁ r₂ hc1 hc2 h12) ?_ ?_
  · intro β i
    exact cswapRegFn_apply_outside ctrl r₁ r₂ β (rCat i)
      (h1c.apply_not_mem_left i) (h2c.apply_not_mem_left i)
  · intro β bits
    have hctrl : writeReg β rCat bits ctrl = β ctrl :=
      writeReg_apply_of_not_mem β rCat bits ctrl (fun ⟨j,
        hj⟩ ↦ hcc ((QRegister.mem_image _ _).mpr ⟨j, hj⟩))
    funext w
    by_cases hmc : w ∈ rCat.image
    · rw [QRegister.mem_image] at hmc; rcases hmc with ⟨j, rfl⟩
      rw [cswapRegFn_apply_outside ctrl r₁ r₂ _ (rCat j)
        (h1c.apply_not_mem_left j) (h2c.apply_not_mem_left j),
        writeReg_apply_reg, writeReg_apply_reg]
    · have hnotc : w ∉ Set.range rCat.wires :=
        fun ⟨j, hj⟩ ↦ hmc ((QRegister.mem_image _ _).mpr ⟨j, hj⟩)
      rw [writeReg_apply_of_not_mem _ _ _ _ hnotc]
      by_cases hc : β ctrl = 1
      · by_cases h1 : w ∈ r₁.image
        · rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, rfl⟩
          rw [cswapRegFn_apply_left _ _ _ _ (by rw [hctrl, hc]),
            cswapRegFn_apply_left _ _ _ _ hc,
            writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ h2c.ne i j hj.symm)]
        · by_cases h2 : w ∈ r₂.image
          · rw [QRegister.mem_image] at h2; rcases h2 with ⟨i, rfl⟩
            rw [cswapRegFn_apply_right _ _ _ h12 _ (by rw [hctrl, hc]),
              cswapRegFn_apply_right _ _ _ h12 _ hc,
              writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ h1c.ne i j hj.symm)]
          · rw [cswapRegFn_apply_outside _ _ _ _ _ h1 h2,
              cswapRegFn_apply_outside _ _ _ _ _ h1 h2,
              writeReg_apply_of_not_mem _ _ _ _ hnotc]
      · unfold cswapRegFn; simp [hctrl, hc, writeReg_apply_of_not_mem _ _ _ _ hnotc]

theorem CatEquiv.of_xorLoad_disjoint {b_cat w : ℕ} (rCat : QRegister b_cat n)
    (rOut : QRegister w n) (f : BitAssignment n → Fin w → ZMod 2)
    (hf : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f β₁ = f β₂)
    (hdisj : rOut.DisjointWires rCat)
    (hf_cat : ∀ β (bits : Fin b_cat → ZMod 2), f (writeReg β rCat bits) = f β) :
    CatEquiv rCat (xorLoadUnitary rOut f hf) (xorLoadUnitary rOut f hf) := by
  refine CatEquiv.of_invol_disjoint rCat (xorLoadFn rOut f) (xorLoadFn_invol rOut f hf) ?_ ?_
  · intro β i
    exact xorLoadFn_apply_outside rOut f β (rCat i) (hdisj.apply_not_mem_left i)
  · intro β bits
    funext q
    by_cases hmc : q ∈ rCat.image
    · rw [QRegister.mem_image] at hmc; rcases hmc with ⟨j, rfl⟩
      rw [xorLoadFn_apply_outside rOut f _ (rCat j) (hdisj.apply_not_mem_left j),
        writeReg_apply_reg, writeReg_apply_reg]
    · have hnotc : q ∉ Set.range rCat.wires :=
        fun ⟨j, hj⟩ ↦ hmc ((QRegister.mem_image _ _).mpr ⟨j, hj⟩)
      rw [writeReg_apply_of_not_mem _ _ _ _ hnotc]
      by_cases hmo : q ∈ rOut.image
      · rw [QRegister.mem_image] at hmo; rcases hmo with ⟨i, rfl⟩
        rw [xorLoadFn_apply_reg, xorLoadFn_apply_reg, hf_cat,
          writeReg_apply_of_not_mem _ _ _ _ hnotc]
      · rw [xorLoadFn_apply_outside _ _ _ _ hmo, xorLoadFn_apply_outside _ _ _ _ hmo,
          writeReg_apply_of_not_mem _ _ _ _ hnotc]

theorem givens2QUnitary_zero (q0 q1 : Wire n) (h : q0 ≠ q1) :
    givens2QUnitary q0 q1 h 0 = 1 := by
  apply unitary_ext_ket; intro β
  rw [givens2QUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec]
  split_ifs <;> simp

theorem givens2QUnitary_add_int_mul_two_pi (q0 q1 : Wire n) (h : q0 ≠ q1) (φ : ℝ) (z : ℤ) :
    givens2QUnitary q0 q1 h (φ + z * (2 * π)) = givens2QUnitary q0 q1 h φ := by
  apply unitary_ext_ket; intro β
  rw [givens2QUnitary_mulVec_ket, givens2QUnitary_mulVec_ket,
    Real.cos_add_int_mul_two_pi, Real.sin_add_int_mul_two_pi]

theorem givens2QUnitary_neg_mul_self (q0 q1 : Wire n) (h : q0 ≠ q1) (φ : ℝ) :
    givens2QUnitary q0 q1 h (-φ) * givens2QUnitary q0 q1 h φ = 1 := by
  unfold givens2QUnitary
  rw [← QRegister.embedUnitary_mul, ← QRegister.embedUnitary_one]
  congr 1; apply Subtype.ext
  have hsc1 : Complex.cos (φ : ℂ) * Complex.cos (φ : ℂ) +
      Complex.sin (φ : ℂ) * Complex.sin (φ : ℂ) = 1 := by
    have := Complex.cos_sq_add_sin_sq (φ : ℂ); linear_combination this
  have hsc2 : Complex.sin (φ : ℂ) * Complex.sin (φ : ℂ) +
      Complex.cos (φ : ℂ) * Complex.cos (φ : ℂ) = 1 := by
    linear_combination hsc1
  ext i j
  fin_cases i <;> fin_cases j <;>
    simp [givens2QLocal, givens2QMat, Real.cos_neg, Real.sin_neg, hsc1, hsc2, mul_comm]

theorem givens2QUnitary_neg_eq_inv (q0 q1 : Wire n) (h : q0 ≠ q1) (φ : ℝ) :
    givens2QUnitary q0 q1 h (-φ) = (givens2QUnitary q0 q1 h φ)⁻¹ :=
  eq_inv_of_mul_eq_one_left (givens2QUnitary_neg_mul_self q0 q1 h φ)

theorem embedUnitary_givens2QUnitary {k : ℕ} (r : QRegister k n) (i0 i1 : Fin k) (h : i0 ≠
    i1) (φ : ℝ) :
    r.embedUnitary (givens2QUnitary i0 i1 h φ) =
      givens2QUnitary (r i0) (r i1) (fun heq ↦ h (r.wires.injective heq)) φ := by
  unfold givens2QUnitary
  rw [← QRegister.embedUnitary_compose]
  congr 1; apply qreg_ext; intro j; fin_cases j <;> rfl

/-- Extract the `p`-th `b'`-bit angle slice from packed register `rAngAll : QRegister ((N - 1) * b')
n`. -/
def angleSlice (N b' : ℕ) (rAngAll : QRegister ((N - 1) * b') n) (p : ℕ) (hp : p + 1 < N) :
    QRegister b' n where
  wires :=
    ⟨fun i ↦ rAngAll ⟨p * b' + i.val, by
        have hi := i.isLt
        have h1 : p + 1 ≤ N - 1 := by omega
        calc p * b' + i.val < p * b' + b' := by omega
          _ = (p + 1) * b' := by ring
          _ ≤ (N - 1) * b' := Nat.mul_le_mul_right b' h1⟩,
      fun i₁ i₂ heq ↦ by
        have hv := congrArg Fin.val (rAngAll.wires.injective heq)
        dsimp at hv; exact Fin.ext (by omega)⟩

theorem angleSlice_image_subset (N b' : ℕ) (rAngAll : QRegister ((N - 1) * b') n)
    (p : ℕ) (hp : p + 1 < N) :
    (angleSlice N b' rAngAll p hp).image ⊆ rAngAll.image := by
  intro q hm
  rw [QRegister.mem_image] at hm ⊢
  rcases hm with ⟨i, rfl⟩
  exact ⟨_, rfl⟩

/-- Packed bit vector of `(N - 1)` reduced `(beth - 1)`-bit Givens angles for integer grid `k`. -/
def givensAngleBits (N beth : ℕ) (k : Fin N → ℤ) : Fin ((N - 1) * (beth - 1)) → ZMod 2 :=
  fun pos ↦
    if hb : beth ≤ 1 then 0
    else
      let b' := beth - 1
      have hb' : 0 < b' := by omega
      have hp : pos.val / b' < N - 1 := (Nat.div_lt_iff_lt_mul hb').mpr pos.isLt
      let p : Fin N := ⟨pos.val / b', by omega⟩
      let j : ℕ := pos.val % b'
      let m : ℕ := (k p % ((2 ^ b' : ℕ) : ℤ)).toNat
      if m.testBit j then 1 else 0

theorem regNat_angleSlice_of_givensAngleBits {N beth : ℕ} (hb : 1 ≤ beth)
    (rAngAll : QRegister ((N - 1) * (beth - 1)) n) (k : Fin N → ℤ)
    (β : BitAssignment n)
    (hload : ∀ pos : Fin ((N - 1) * (beth - 1)), β (rAngAll pos) = givensAngleBits N beth k pos)
    (p : ℕ) (hp : p + 1 < N) :
    regNat (angleSlice N (beth - 1) rAngAll p hp) β =
      (k ⟨p, by omega⟩ % ((2 ^ (beth - 1) : ℕ) : ℤ)).toNat := by
  cases beth with
  | zero => omega
  | succ b' =>
      change regNat (angleSlice N b' rAngAll p hp) β =
        (k ⟨p, by omega⟩ % ((2 ^ b' : ℕ) : ℤ)).toNat
      by_cases hb0 : b' = 0
      · subst hb0
        have hlt := regNat_lt (angleSlice N 0 rAngAll p hp) β
        simp only [Nat.pow_zero, Nat.cast_one, Int.emod_one, Int.toNat_zero] at hlt ⊢
        omega
      · have hb' : 0 < b' := Nat.pos_of_ne_zero hb0
        have hnb : ¬ b' + 1 ≤ 1 := by omega
        apply Nat.eq_of_testBit_eq; intro j
        by_cases hj : j < b'
        · let ij : Fin b' := ⟨j, hj⟩
          have htb := regNat_testBit (angleSlice N b' rAngAll p hp) β ij
          let pos : Fin ((N - 1) * b') := ⟨p * b' + j, by
            have h1 : p + 1 ≤ N - 1 := by omega
            calc p * b' + j < p * b' + b' := by omega
              _ = (p + 1) * b' := by ring
              _ ≤ (N - 1) * b' := Nat.mul_le_mul_right b' h1⟩
          have hbit : β (angleSlice N b' rAngAll p hp ij) = givensAngleBits N (b' + 1) k pos :=
            hload pos
          have hdiv : pos.val / b' = p := by
            dsimp only [pos]; rw [mul_comm p b', Nat.mul_add_div hb', Nat.div_eq_of_lt hj, add_zero]
          have hmod : pos.val % b' = j := by
            dsimp only [pos]; rw [mul_comm p b', Nat.mul_add_mod, Nat.mod_eq_of_lt hj]
          simp only [givensAngleBits, dite_eq_right hnb, Nat.add_sub_cancel, hdiv, hmod] at hbit
          rw [hbit] at htb
          cases hval : ((k ⟨p, by omega⟩ % ((2 ^ b' : ℕ) : ℤ)).toNat).testBit j
          · simp only [hval, Bool.false_eq_true, ↓reduceIte, zero_ne_one] at htb
            exact Bool.eq_false_iff.mpr (by simpa [ij] using htb)
          · simp only [hval, ↓reduceIte] at htb
            simpa [ij] using htb
        · have hlt1 : regNat (angleSlice N b' rAngAll p hp) β < 2 ^ j :=
            lt_of_lt_of_le (regNat_lt _ β) (Nat.pow_le_pow_right (by omega) (by omega))
          have hlt2 : (k ⟨p, by omega⟩ % ((2 ^ b' : ℕ) : ℤ)).toNat < 2 ^ j := by
            have hm_lt : (k ⟨p, by omega⟩ % ((2 ^ b' : ℕ) : ℤ)) < ((2 ^ b' : ℕ) : ℤ) :=
              Int.emod_lt_of_pos _ (by positivity)
            have hnat_lt : (k ⟨p, by omega⟩ % ((2 ^ b' : ℕ) : ℤ)).toNat < 2 ^ b' := by omega
            exact lt_of_lt_of_le hnat_lt (Nat.pow_le_pow_right (by omega) (by omega))
          rw [Nat.testBit_lt_two_pow hlt1, Nat.testBit_lt_two_pow hlt2]

theorem givens2QUnitary_mod_eq (q0 q1 : Wire n) (h : q0 ≠ q1) {b' : ℕ} (k : ℤ) (s : ℝ)
    (hs : s = 1 ∨ s = -1) :
    let m : ℕ := (k % ((2 ^ b' : ℕ) : ℤ)).toNat
    givens2QUnitary q0 q1 h (s * 2 * (2 * π * (m : ℝ) / 2 ^ (b' + 1))) =
      givens2QUnitary q0 q1 h (s * 2 * (2 * π * (k : ℝ) / 2 ^ (b' + 1))) := by
  intro m
  have hnn : 0 ≤ k % ((2 ^ b' : ℕ) : ℤ) := Int.emod_nonneg k (by positivity)
  have hm_int : (m : ℤ) = k % ((2 ^ b' : ℕ) : ℤ) := Int.toNat_of_nonneg hnn
  set q : ℤ := k / ((2 ^ b' : ℕ) : ℤ)
  have hk_eq : k = ((2 ^ b' : ℕ) : ℤ) * q + (m : ℤ) := by
    rw [hm_int]; linarith [Int.emod_add_mul_ediv k ((2 ^ b' : ℕ) : ℤ)]
  have hk_real : (k : ℝ) = (2 : ℝ) ^ b' * (q : ℝ) + (m : ℝ) := by
    have := congrArg (fun x : ℤ ↦ (x : ℝ)) hk_eq; push_cast at this; exact this
  have h2ne : (2 : ℝ) ^ b' ≠ 0 := pow_ne_zero _ (by norm_num)
  rcases hs with rfl | rfl
  · have harg : 1 * 2 * (2 * π * (k : ℝ) / 2 ^ (b' + 1)) =
        1 * 2 * (2 * π * (m : ℝ) / 2 ^ (b' + 1)) + (q : ℤ) * (2 * π) := by
      rw [hk_real, pow_succ]; field_simp [h2ne]; ring
    rw [harg, givens2QUnitary_add_int_mul_two_pi]
  · have harg : (-1 : ℝ) * 2 * (2 * π * (k : ℝ) / 2 ^ (b' + 1)) =
        (-1 : ℝ) * 2 * (2 * π * (m : ℝ) / 2 ^ (b' + 1)) + ((-q : ℤ) : ℝ) * (2 * π) := by
      rw [hk_real, pow_succ]; push_cast; field_simp [h2ne]; ring
    rw [harg, givens2QUnitary_add_int_mul_two_pi]

theorem givensSweepUnitary_beth_zero {N : ℕ} (k : Fin N → ℤ) (σ : Fin 2) :
    ∀ (m : ℕ) (hm : m ≤ N), givensSweepUnitary 0 k σ m hm = 1
  | 0, _ => rfl
  | 1, _ => rfl
  | m + 2, hm => by
      simp only [givensSweepUnitary, _root_.pow_zero, div_one]
      have harg : 2 * (2 * π * (k ⟨m, by omega⟩ : ℝ)) = 0 + ((2 * k ⟨m,
        by omega⟩ : ℤ) : ℝ) * (2 * π) := by
        push_cast; ring
      rw [harg, givens2QUnitary_add_int_mul_two_pi, givens2QUnitary_zero, one_mul]
      exact givensSweepUnitary_beth_zero k σ (m + 1) (by omega)

/-- Forward ordered Givens sweep `G_0 ;; G_1 ;; ... ;; G_{m-2}` (`(m - 1) * 8 * b'` `T`, `0`
`TOFF`). -/
def givensSweepFwd (v : Var) {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (rCatTop : QRegister (b' + 1) n) (rCarry : QRegister b' n) (wMsb : Wire n)
    (hba : rBlock0.DisjointWires rAngAll) (hbc : rBlock0.DisjointWires rCatTop)
    (hbk : rBlock0.DisjointWires rCarry) (hbm : wMsb ∉ rBlock0.image)
    (hac : rAngAll.DisjointWires rCatTop) (hak : rAngAll.DisjointWires rCarry)
      (ham : wMsb ∉ rAngAll.image)
    (hck : rCatTop.DisjointWires rCarry) (hcm : wMsb ∉ rCatTop.image) (hkm : wMsb ∉ rCarry.image) :
    (m : ℕ) → (hm : m ≤ N) → DynamicCircuit Var n
  | 0, _ => .identity
  | 1, _ => .identity
  | m + 2, hm =>
      let q0 := rBlock0 ⟨m, by omega⟩
      let q1 := rBlock0 ⟨m + 1, by omega⟩
      let rAng := angleSlice N b' rAngAll m (by omega)
      have hsub := angleSlice_image_subset N b' rAngAll m (by omega)
      .seq
        (givensSweepFwd v rBlock0 rAngAll rCatTop rCarry wMsb
          hba hbc hbk hbm hac hak ham hck hcm hkm (m + 1) (by omega))
        (givensGateDyn v false q0 q1
          (fun heq ↦
            by have := congrArg Fin.val (rBlock0.wires.injective heq); dsimp at this; omega)
          rAng rCatTop rCarry wMsb
          (fun h ↦ hba.apply_not_mem_right ⟨m, by omega⟩ (hsub h))
          (hbc.apply_not_mem_right ⟨m, by omega⟩)
          (hbk.apply_not_mem_right ⟨m, by omega⟩)
          (fun heq ↦ hbm ((QRegister.mem_image _ _).mpr ⟨⟨m, by omega⟩, heq⟩))
          (fun h ↦ hba.apply_not_mem_right ⟨m + 1, by omega⟩ (hsub h))
          (hbc.apply_not_mem_right ⟨m + 1, by omega⟩)
          (hbk.apply_not_mem_right ⟨m + 1, by omega⟩)
          (fun heq ↦ hbm ((QRegister.mem_image _ _).mpr ⟨⟨m + 1, by omega⟩, heq⟩))
          (by
            rw [QRegister.disjoint_iff]
            intro i j heq
            exact hac.apply_not_mem_left j (hsub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
          (by
            rw [QRegister.disjoint_iff]
            intro i j heq
            exact hak.apply_not_mem_left j (hsub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
          (fun h ↦ ham (hsub h)) hck hcm hkm)

/-- Inverse ordered Givens sweep `G_{m-2}† ;; ... ;; G_0†` (`(m - 1) * 8 * b'` `T`, `0` `TOFF`). -/
def givensSweepInv (v : Var) {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (rCatTop : QRegister (b' + 1) n) (rCarry : QRegister b' n) (wMsb : Wire n)
    (hba : rBlock0.DisjointWires rAngAll) (hbc : rBlock0.DisjointWires rCatTop)
    (hbk : rBlock0.DisjointWires rCarry) (hbm : wMsb ∉ rBlock0.image)
    (hac : rAngAll.DisjointWires rCatTop) (hak : rAngAll.DisjointWires rCarry)
      (ham : wMsb ∉ rAngAll.image)
    (hck : rCatTop.DisjointWires rCarry) (hcm : wMsb ∉ rCatTop.image) (hkm : wMsb ∉ rCarry.image) :
    (m : ℕ) → (hm : m ≤ N) → DynamicCircuit Var n
  | 0, _ => .identity
  | 1, _ => .identity
  | m + 2, hm =>
      let q0 := rBlock0 ⟨m, by omega⟩
      let q1 := rBlock0 ⟨m + 1, by omega⟩
      let rAng := angleSlice N b' rAngAll m (by omega)
      have hsub := angleSlice_image_subset N b' rAngAll m (by omega)
      .seq
        (givensGateDyn v true q0 q1
          (fun heq ↦
            by have := congrArg Fin.val (rBlock0.wires.injective heq); dsimp at this; omega)
          rAng rCatTop rCarry wMsb
          (fun h ↦ hba.apply_not_mem_right ⟨m, by omega⟩ (hsub h))
          (hbc.apply_not_mem_right ⟨m, by omega⟩)
          (hbk.apply_not_mem_right ⟨m, by omega⟩)
          (fun heq ↦ hbm ((QRegister.mem_image _ _).mpr ⟨⟨m, by omega⟩, heq⟩))
          (fun h ↦ hba.apply_not_mem_right ⟨m + 1, by omega⟩ (hsub h))
          (hbc.apply_not_mem_right ⟨m + 1, by omega⟩)
          (hbk.apply_not_mem_right ⟨m + 1, by omega⟩)
          (fun heq ↦ hbm ((QRegister.mem_image _ _).mpr ⟨⟨m + 1, by omega⟩, heq⟩))
          (by
            rw [QRegister.disjoint_iff]
            intro i j heq
            exact hac.apply_not_mem_left j (hsub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
          (by
            rw [QRegister.disjoint_iff]
            intro i j heq
            exact hak.apply_not_mem_left j (hsub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
          (fun h ↦ ham (hsub h)) hck hcm hkm)
        (givensSweepInv v rBlock0 rAngAll rCatTop rCarry wMsb
          hba hbc hbk hbm hac hak ham hck hcm hkm (m + 1) (by omega))

theorem count_givensSweepFwd_t (v : Var) {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (rCatTop : QRegister (b' + 1) n) (rCarry : QRegister b' n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    ∀ (m : ℕ) (hm : m ≤ N),
      (givensSweepFwd v rBlock0 rAngAll rCatTop rCarry wMsb
          h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 m hm).count PrimitiveGate.T = (m - 1) * (8 * b')
  | 0, _ => by simp [givensSweepFwd]
  | 1, _ => by simp [givensSweepFwd]
  | m + 2, hm => by
      simp only [givensSweepFwd, DynamicCircuit.count, count_givensGateDyn_t]
      rw [count_givensSweepFwd_t v rBlock0 rAngAll rCatTop rCarry wMsb h1 h2 h3 h4 h5 h6 h7 h8 h9
        h10 (m + 1) (by omega)]
      have : m + 2 - 1 = (m + 1 - 1) + 1 := by omega
      rw [this, add_mul, one_mul]

theorem count_givensSweepFwd_toff (v : Var) {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (rCatTop : QRegister (b' + 1) n) (rCarry : QRegister b' n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    ∀ (m : ℕ) (hm : m ≤ N),
      (givensSweepFwd v rBlock0 rAngAll rCatTop rCarry wMsb
          h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 m hm).count PrimitiveGate.TOFF = 0
  | 0, _ => by simp [givensSweepFwd]
  | 1, _ => by simp [givensSweepFwd]
  | m + 2, hm => by
      simp only [givensSweepFwd, DynamicCircuit.count, count_givensGateDyn_toff, add_zero]
      exact count_givensSweepFwd_toff v rBlock0 rAngAll rCatTop rCarry wMsb h1 h2 h3 h4 h5 h6 h7 h8
        h9 h10 (m + 1) (by omega)

theorem count_givensSweepInv_t (v : Var) {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (rCatTop : QRegister (b' + 1) n) (rCarry : QRegister b' n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    ∀ (m : ℕ) (hm : m ≤ N),
      (givensSweepInv v rBlock0 rAngAll rCatTop rCarry wMsb
          h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 m hm).count PrimitiveGate.T = (m - 1) * (8 * b')
  | 0, _ => by simp [givensSweepInv]
  | 1, _ => by simp [givensSweepInv]
  | m + 2, hm => by
      simp only [givensSweepInv, DynamicCircuit.count, count_givensGateDyn_t]
      rw [count_givensSweepInv_t v rBlock0 rAngAll rCatTop rCarry wMsb h1 h2 h3 h4 h5 h6 h7 h8 h9
        h10 (m + 1) (by omega)]
      have : m + 2 - 1 = (m + 1 - 1) + 1 := by omega
      rw [this, add_mul, one_mul, add_comm]

theorem count_givensSweepInv_toff (v : Var) {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (rCatTop : QRegister (b' + 1) n) (rCarry : QRegister b' n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    ∀ (m : ℕ) (hm : m ≤ N),
      (givensSweepInv v rBlock0 rAngAll rCatTop rCarry wMsb
          h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 m hm).count PrimitiveGate.TOFF = 0
  | 0, _ => by simp [givensSweepInv]
  | 1, _ => by simp [givensSweepInv]
  | m + 2, hm => by
      simp only [givensSweepInv, DynamicCircuit.count, count_givensGateDyn_toff, zero_add]
      exact count_givensSweepInv_toff v rBlock0 rAngAll rCatTop rCarry wMsb h1 h2 h3 h4 h5 h6 h7 h8
        h9 h10 (m + 1) (by omega)

/-- Effective controlled forward Givens sweep unitary `G_{m-2} * ... * G_0` read from `rAngAll`. -/
noncomputable def ctrlGivensSweepFwd {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (hba : rBlock0.DisjointWires rAngAll) :
    (m : ℕ) → (hm : m ≤ N) → Unitary (2 ^ n)
  | 0, _ => 1
  | 1, _ => 1
  | m + 2, hm =>
      let q0 := rBlock0 ⟨m, by omega⟩
      let q1 := rBlock0 ⟨m + 1, by omega⟩
      let rAng := angleSlice N b' rAngAll m (by omega)
      have hsub := angleSlice_image_subset N b' rAngAll m (by omega)
      ctrlGivensUnitary false q0 q1
        (fun heq ↦ by have := congrArg Fin.val (rBlock0.wires.injective heq); dsimp at this; omega)
        rAng
        (fun h ↦ hba.apply_not_mem_right ⟨m, by omega⟩ (hsub h))
        (fun h ↦ hba.apply_not_mem_right ⟨m + 1, by omega⟩ (hsub h)) *
        ctrlGivensSweepFwd rBlock0 rAngAll hba (m + 1) (by omega)

/-- Effective controlled inverse Givens sweep unitary `G_0† * ... * G_{m-2}†` read from `rAngAll`.
-/
noncomputable def ctrlGivensSweepInv {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (hba : rBlock0.DisjointWires rAngAll) :
    (m : ℕ) → (hm : m ≤ N) → Unitary (2 ^ n)
  | 0, _ => 1
  | 1, _ => 1
  | m + 2, hm =>
      let q0 := rBlock0 ⟨m, by omega⟩
      let q1 := rBlock0 ⟨m + 1, by omega⟩
      let rAng := angleSlice N b' rAngAll m (by omega)
      have hsub := angleSlice_image_subset N b' rAngAll m (by omega)
      ctrlGivensSweepInv rBlock0 rAngAll hba (m + 1) (by omega) *
        ctrlGivensUnitary true q0 q1
          (fun heq ↦
            by have := congrArg Fin.val (rBlock0.wires.injective heq); dsimp at this; omega)
          rAng
          (fun h ↦ hba.apply_not_mem_right ⟨m, by omega⟩ (hsub h))
          (fun h ↦ hba.apply_not_mem_right ⟨m + 1, by omega⟩ (hsub h))

theorem ctrlGivensUnitary_true_mul_false {b' : ℕ} (q0 q1 : Wire n) (h01 : q0 ≠ q1)
    (rAng : QRegister b' n) (h0a : q0 ∉ rAng.image) (h1a : q1 ∉ rAng.image) :
    ctrlGivensUnitary true q0 q1 h01 rAng h0a h1a *
      ctrlGivensUnitary false q0 q1 h01 rAng h0a h1a = 1 := by
  apply unitary_ext_ket; intro β
  simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec]
  have hreg_u : ∀ a b : ZMod 2,
    regNat rAng (Function.update (Function.update β q0 a) q1 b) = regNat rAng β := by
    intro a b; unfold regNat localIdx; congr 1; apply congrArg (basisBits b').symm; funext i
    rw [Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rAng q1 h1a i).symm,
      Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rAng q0 h0a i).symm]
  let φ : ℝ := 2 * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1))
  have hφ_f :
    (if false = true then (-1 : ℝ) else 1) * 2 * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1)) = φ :=
    by
    dsimp only [φ]; simp
  have hφ_t :
    (if true = true then (-1 : ℝ) else 1) * 2 * (2 * π * (regNat rAng β : ℝ) / 2 ^ (b' + 1)) = -φ :=
    by
    dsimp only [φ]; simp
  have hneg_ket :
    (givens2QUnitary q0 q1 h01 (-φ)).1 *ᵥ ((givens2QUnitary q0 q1 h01 φ).1 *ᵥ ket β) = ket β := by
    have h1 := congrArg (fun M : Matrix _ _ ℂ ↦ M *ᵥ ket β)
      (congrArg Subtype.val (givens2QUnitary_neg_mul_self q0 q1 h01 φ))
    simpa [Submonoid.coe_mul, ← Matrix.mulVec_mulVec] using h1
  rw [ctrlGivensUnitary_mulVec_ket, hφ_f]
  have hrhs :
    (ctrlGivensUnitary true q0 q1 h01 rAng h0a h1a).1 *ᵥ ((givens2QUnitary q0 q1 h01 φ).1 *ᵥ
    ket β) =
      (givens2QUnitary q0 q1 h01 (-φ)).1 *ᵥ ((givens2QUnitary q0 q1 h01 φ).1 *ᵥ ket β) := by
    rw [givens2QUnitary_mulVec_ket]
    split_ifs
    · rw [ctrlGivensUnitary_mulVec_ket, hφ_t]
    · rw [Matrix.mulVec_add, Matrix.mulVec_add, Matrix.mulVec_smul, Matrix.mulVec_smul,
        Matrix.mulVec_smul, Matrix.mulVec_smul,
        ctrlGivensUnitary_mulVec_ket, ctrlGivensUnitary_mulVec_ket, hreg_u, hφ_t]
    · rw [Matrix.mulVec_add, Matrix.mulVec_add, Matrix.mulVec_smul, Matrix.mulVec_smul,
        Matrix.mulVec_smul, Matrix.mulVec_smul,
        ctrlGivensUnitary_mulVec_ket, ctrlGivensUnitary_mulVec_ket, hreg_u, hφ_t]
  rw [hrhs, hneg_ket]

theorem ctrlGivensUnitary_false_mul_true {b' : ℕ} (q0 q1 : Wire n) (h01 : q0 ≠ q1)
    (rAng : QRegister b' n) (h0a : q0 ∉ rAng.image) (h1a : q1 ∉ rAng.image) :
    ctrlGivensUnitary false q0 q1 h01 rAng h0a h1a *
      ctrlGivensUnitary true q0 q1 h01 rAng h0a h1a = 1 :=
  mul_eq_one_comm.mp (ctrlGivensUnitary_true_mul_false q0 q1 h01 rAng h0a h1a)

theorem ctrlGivensSweepFwd_mul_inv {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (hba : rBlock0.DisjointWires rAngAll) :
    ∀ (m : ℕ) (hm : m ≤ N),
      ctrlGivensSweepFwd rBlock0 rAngAll hba m hm *
        ctrlGivensSweepInv rBlock0 rAngAll hba m hm = 1
  | 0, _ => by simp [ctrlGivensSweepFwd, ctrlGivensSweepInv]
  | 1, _ => by simp [ctrlGivensSweepFwd, ctrlGivensSweepInv]
  | m + 2, hm => by
      simp only [ctrlGivensSweepFwd, ctrlGivensSweepInv]
      have ih := ctrlGivensSweepFwd_mul_inv rBlock0 rAngAll hba (m + 1) (by omega)
      rw [mul_assoc, ← mul_assoc (ctrlGivensSweepFwd rBlock0 rAngAll hba (m + 1) (by omega)),
        ih, one_mul]
      exact ctrlGivensUnitary_false_mul_true _ _ _ _ _ _

theorem ctrlGivensSweepInv_eq_inv {N b' : ℕ}
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (hba : rBlock0.DisjointWires rAngAll) (m : ℕ) (hm : m ≤ N) :
    ctrlGivensSweepInv rBlock0 rAngAll hba m hm =
      (ctrlGivensSweepFwd rBlock0 rAngAll hba m hm)⁻¹ :=
  eq_inv_of_mul_eq_one_right (ctrlGivensSweepFwd_mul_inv rBlock0 rAngAll hba m hm)

/-- Clean-ancilla & catalytic correctness of `givensSweepFwd`. -/
theorem cleanSim_catEquiv_givensSweepFwd [DecidableEq Var] (v : Var) {N b' b_cat : ℕ}
    (hb : b' + 1 ≤ b_cat)
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (rCat : QRegister b_cat n) (rCarry : QRegister b' n) (wMsb : Wire n)
    (hba : rBlock0.DisjointWires rAngAll) (hbcat : rBlock0.DisjointWires rCat)
    (hbk : rBlock0.DisjointWires rCarry) (hbm : wMsb ∉ rBlock0.image)
    (hacat : rAngAll.DisjointWires rCat) (hak : rAngAll.DisjointWires rCarry)
      (ham : wMsb ∉ rAngAll.image)
    (hcatk : rCat.DisjointWires rCarry) (hcatm : wMsb ∉ rCat.image) (hkm : wMsb ∉ rCarry.image) :
    let rCatTop : QRegister (b' + 1) n :=
      regDrop (castReg rCat (show b_cat = (b_cat - (b' + 1)) + (b' + 1) by omega))
    have htop_sub : ∀ q, q ∈ rCatTop.image → q ∈ rCat.image := fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
      exact ⟨Fin.cast (by omega) (Fin.natAdd (b_cat - (b' + 1)) i), rfl⟩
    have hbc : rBlock0.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hbcat.apply_not_mem_right i (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    have hac : rAngAll.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hacat.apply_not_mem_right i (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    have hck : rCatTop.DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hcatk.apply_not_mem_left j (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hcm : wMsb ∉ rCatTop.image := fun hm ↦ hcatm (htop_sub _ hm)
    have hkm_reg : rCarry.DisjointWires (QRegister.singleton wMsb) := by
      rw [QRegister.disjoint_iff]; intro i _j
      exact (QRegister.ne_apply_of_not_mem_image rCarry wMsb hkm i).symm
    ∀ (m : ℕ) (hm : m ≤ N),
      ∃ U_full : Unitary (2 ^ n),
        CleanSim v (rCarry.concat (QRegister.singleton wMsb) hkm_reg) U_full
          (givensSweepFwd v rBlock0 rAngAll rCatTop rCarry wMsb
            hba hbc hbk hbm hac hak ham hck hcm hkm m hm) ∧
        CatEquiv rCat U_full (ctrlGivensSweepFwd rBlock0 rAngAll hba m hm) ∧
        PreservesOutside (rBlock0.image ∪ rCat.image) U_full := by
  intro rCatTop htop_sub hbc hac hck hcm hkm_reg m
  induction m with
  | zero => intro _; exact ⟨1, CleanSim.identity v _, CatEquiv.one rCat, PreservesOutside.one _⟩
  | succ m ih =>
      cases m with
      | zero => intro _; exact ⟨1, CleanSim.identity v _, CatEquiv.one rCat, PreservesOutside.one _⟩
      | succ m =>
          intro hm
          obtain ⟨U_prev, hsim_prev, hcat_prev, hpres_prev⟩ := ih (by omega)
          have hsub := angleSlice_image_subset N b' rAngAll m (by omega)
          obtain ⟨U_gate, hsim_gate, hcat_gate, hpres_gate⟩ :=
            cleanSim_catEquiv_givensGateDyn v hb false
            (rBlock0 ⟨m, by omega⟩) (rBlock0 ⟨m + 1, by omega⟩)
            (fun heq ↦
              by have := congrArg Fin.val (rBlock0.wires.injective heq); dsimp at this; omega)
            (angleSlice N b' rAngAll m (by omega)) rCat rCarry wMsb
            (fun h ↦ hba.apply_not_mem_right ⟨m, by omega⟩ (hsub h))
            (hbcat.apply_not_mem_right ⟨m, by omega⟩)
            (hbk.apply_not_mem_right ⟨m, by omega⟩)
            (fun heq ↦ hbm ((QRegister.mem_image _ _).mpr ⟨⟨m, by omega⟩, heq⟩))
            (fun h ↦ hba.apply_not_mem_right ⟨m + 1, by omega⟩ (hsub h))
            (hbcat.apply_not_mem_right ⟨m + 1, by omega⟩)
            (hbk.apply_not_mem_right ⟨m + 1, by omega⟩)
            (fun heq ↦ hbm ((QRegister.mem_image _ _).mpr ⟨⟨m + 1, by omega⟩, heq⟩))
            (by
              rw [QRegister.disjoint_iff]
              intro i j heq
              exact hacat.apply_not_mem_left j (hsub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
            (by
              rw [QRegister.disjoint_iff]
              intro i j heq
              exact hak.apply_not_mem_left j (hsub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
            (fun h ↦ ham (hsub h)) hcatk hcatm hkm
          refine ⟨U_gate * U_prev, hsim_prev.seq hsim_gate, hcat_prev.mul hcat_gate,
            hpres_prev.mul (hpres_gate.mono (fun q hq ↦ by
              simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq ⊢
              rcases hq with (rfl | rfl) | hc
              · left; exact (QRegister.mem_image _ _).mpr ⟨⟨m, by omega⟩, rfl⟩
              · left; exact (QRegister.mem_image _ _).mpr ⟨⟨m + 1, by omega⟩, rfl⟩
              · right; exact hc))⟩

/-- Clean-ancilla & catalytic correctness of `givensSweepInv`. -/
theorem cleanSim_catEquiv_givensSweepInv [DecidableEq Var] (v : Var) {N b' b_cat : ℕ}
    (hb : b' + 1 ≤ b_cat)
    (rBlock0 : QRegister N n) (rAngAll : QRegister ((N - 1) * b') n)
    (rCat : QRegister b_cat n) (rCarry : QRegister b' n) (wMsb : Wire n)
    (hba : rBlock0.DisjointWires rAngAll) (hbcat : rBlock0.DisjointWires rCat)
    (hbk : rBlock0.DisjointWires rCarry) (hbm : wMsb ∉ rBlock0.image)
    (hacat : rAngAll.DisjointWires rCat) (hak : rAngAll.DisjointWires rCarry)
      (ham : wMsb ∉ rAngAll.image)
    (hcatk : rCat.DisjointWires rCarry) (hcatm : wMsb ∉ rCat.image) (hkm : wMsb ∉ rCarry.image) :
    let rCatTop : QRegister (b' + 1) n :=
      regDrop (castReg rCat (show b_cat = (b_cat - (b' + 1)) + (b' + 1) by omega))
    have htop_sub : ∀ q, q ∈ rCatTop.image → q ∈ rCat.image := fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
      exact ⟨Fin.cast (by omega) (Fin.natAdd (b_cat - (b' + 1)) i), rfl⟩
    have hbc : rBlock0.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hbcat.apply_not_mem_right i (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    have hac : rAngAll.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hacat.apply_not_mem_right i (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    have hck : rCatTop.DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hcatk.apply_not_mem_left j (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hcm : wMsb ∉ rCatTop.image := fun hm ↦ hcatm (htop_sub _ hm)
    have hkm_reg : rCarry.DisjointWires (QRegister.singleton wMsb) := by
      rw [QRegister.disjoint_iff]; intro i _j
      exact (QRegister.ne_apply_of_not_mem_image rCarry wMsb hkm i).symm
    ∀ (m : ℕ) (hm : m ≤ N),
      ∃ U_full : Unitary (2 ^ n),
        CleanSim v (rCarry.concat (QRegister.singleton wMsb) hkm_reg) U_full
          (givensSweepInv v rBlock0 rAngAll rCatTop rCarry wMsb
            hba hbc hbk hbm hac hak ham hck hcm hkm m hm) ∧
        CatEquiv rCat U_full (ctrlGivensSweepInv rBlock0 rAngAll hba m hm) ∧
        PreservesOutside (rBlock0.image ∪ rCat.image) U_full := by
  intro rCatTop htop_sub hbc hac hck hcm hkm_reg m
  induction m with
  | zero => intro _; exact ⟨1, CleanSim.identity v _, CatEquiv.one rCat, PreservesOutside.one _⟩
  | succ m ih =>
      cases m with
      | zero => intro _; exact ⟨1, CleanSim.identity v _, CatEquiv.one rCat, PreservesOutside.one _⟩
      | succ m =>
          intro hm
          obtain ⟨U_prev, hsim_prev, hcat_prev, hpres_prev⟩ := ih (by omega)
          have hsub := angleSlice_image_subset N b' rAngAll m (by omega)
          obtain ⟨U_gate, hsim_gate, hcat_gate, hpres_gate⟩ :=
            cleanSim_catEquiv_givensGateDyn v hb true
            (rBlock0 ⟨m, by omega⟩) (rBlock0 ⟨m + 1, by omega⟩)
            (fun heq ↦
              by have := congrArg Fin.val (rBlock0.wires.injective heq); dsimp at this; omega)
            (angleSlice N b' rAngAll m (by omega)) rCat rCarry wMsb
            (fun h ↦ hba.apply_not_mem_right ⟨m, by omega⟩ (hsub h))
            (hbcat.apply_not_mem_right ⟨m, by omega⟩)
            (hbk.apply_not_mem_right ⟨m, by omega⟩)
            (fun heq ↦ hbm ((QRegister.mem_image _ _).mpr ⟨⟨m, by omega⟩, heq⟩))
            (fun h ↦ hba.apply_not_mem_right ⟨m + 1, by omega⟩ (hsub h))
            (hbcat.apply_not_mem_right ⟨m + 1, by omega⟩)
            (hbk.apply_not_mem_right ⟨m + 1, by omega⟩)
            (fun heq ↦ hbm ((QRegister.mem_image _ _).mpr ⟨⟨m + 1, by omega⟩, heq⟩))
            (by
              rw [QRegister.disjoint_iff]
              intro i j heq
              exact hacat.apply_not_mem_left j (hsub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
            (by
              rw [QRegister.disjoint_iff]
              intro i j heq
              exact hak.apply_not_mem_left j (hsub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
            (fun h ↦ ham (hsub h)) hcatk hcatm hkm
          refine ⟨U_prev * U_gate, hsim_gate.seq hsim_prev, hcat_gate.mul hcat_prev,
            (hpres_gate.mono (fun q hq ↦ by
              simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq ⊢
              rcases hq with (rfl | rfl) | hc
              · left; exact (QRegister.mem_image _ _).mpr ⟨⟨m, by omega⟩, rfl⟩
              · left; exact (QRegister.mem_image _ _).mpr ⟨⟨m + 1, by omega⟩, rfl⟩
              · right; exact hc)).mul hpres_prev⟩

/-- Generalized `cleanSim_qromBracket` allowing `P_mid` to also use a disjoint extra clean scratch
register `rExtra` (e.g. `rCarry ++ [wMsb]` for arbitrary `beth`). -/
theorem cleanSim_qromBracket_extra [DecidableEq Var] (v : Var) {a ru dHi_u w e : ℕ}
    (hsplit : a = (ru + 1) + dHi_u)
    (ctrl : Wire n) (rAddr : QRegister a n) (rOut : QRegister w n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncs : QRegister a n) (rExtra : QRegister e n)
    (hca : ctrl ∉ rAddr.image) (hco : ctrl ∉ rOut.image)
    (hcoh : ctrl ∉ rOh.image) (hcanc : ctrl ∉ rAncs.image) (hce : ctrl ∉ rExtra.image)
    (hao : rAddr.DisjointWires rOut) (haoh : rAddr.DisjointWires rOh)
    (haanc : rAddr.DisjointWires rAncs) (_hae : rAddr.DisjointWires rExtra)
    (hooh : rOut.DisjointWires rOh) (hoanc : rOut.DisjointWires rAncs)
      (hoe : rOut.DisjointWires rExtra)
    (hohanc : rOh.DisjointWires rAncs) (hohe : rOh.DisjointWires rExtra)
      (hance : rAncs.DisjointWires rExtra)
    (K : ℕ) (table : ℕ → Fin w → ZMod 2)
    {P_mid : DynamicCircuit Var n} {U_mid : Unitary (2 ^ n)}
    (hmid : CleanSim v ((rOh.concat rAncs hohanc).concat rExtra
        (by
          rw [QRegister.disjoint_iff]
          intro i j
          refine Fin.addCases (fun i₁ ↦ ?_) (fun i₂ ↦ ?_) i
          · rw [QRegister.concat_apply_left]; exact hohe.ne i₁ j
          · rw [QRegister.concat_apply_right]; exact hance.ne i₂ j)) U_mid P_mid)
    (hcomm_out :
      let f_out : BitAssignment n → Fin w → ZMod 2 := fun β ↦
        if β ctrl = 1 ∧ regNat rAddr β < K then table (regNat rAddr β) else 0
      have hf_out : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f_out β₁ = f_out β₂ := by
        intro β₁ β₂ heq
        have hc : β₁ ctrl = β₂ ctrl := heq ctrl hco
        have hr : regNat rAddr β₁ = regNat rAddr β₂ := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits a).symm; funext i
          exact heq (rAddr i) (hao.apply_not_mem_right i)
        simp only [f_out, hc, hr]
      let U_xOut := xorLoadUnitary rOut f_out hf_out
      (U_xOut * U_mid * U_xOut).1 * rOut.basisOutcomeProjector 0 =
        rOut.basisOutcomeProjector 0 * (U_xOut * U_mid * U_xOut).1) :
    let f_out : BitAssignment n → Fin w → ZMod 2 := fun β ↦
      if β ctrl = 1 ∧ regNat rAddr β < K then table (regNat rAddr β) else 0
    have hf_out : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f_out β₁ = f_out β₂ := by
      intro β₁ β₂ heq
      have hc : β₁ ctrl = β₂ ctrl := heq ctrl hco
      have hr : regNat rAddr β₁ = regNat rAddr β₂ := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits a).symm; funext i
        exact heq (rAddr i) (hao.apply_not_mem_right i)
      simp only [f_out, hc, hr]
    have hre : (rOh.concat rAncs hohanc).DisjointWires rExtra := by
      rw [QRegister.disjoint_iff]; intro i j
      refine Fin.addCases (fun i₁ ↦ ?_) (fun i₂ ↦ ?_) i
      · rw [QRegister.concat_apply_left]; exact hohe.ne i₁ j
      · rw [QRegister.concat_apply_right]; exact hance.ne i₂ j
    let rRest := (rOh.concat rAncs hohanc).concat rExtra hre
    have h_or : rOut.DisjointWires rRest :=
      disjoint_concat_right rOut (rOh.concat rAncs hohanc) rExtra hre
        (disjoint_concat_right rOut rOh rAncs hohanc hooh hoanc) hoe
    let U_xOut := xorLoadUnitary rOut f_out hf_out
    CleanSim v (rOut.concat rRest h_or) (U_xOut * U_mid * U_xOut)
      (qromBracket v hsplit ctrl rAddr rOut rOh rAncs
        hca hco hcoh hcanc hao haoh haanc hooh hoanc hohanc K table P_mid) := by
  intro f_out hf_out hre rRest h_or U_xOut
  unfold qromBracket
  let f_step : ℕ → BitAssignment n → BitAssignment n := fun x β ↦ xorLoadFn rOut (fun _ ↦ table x) β
  have hload_anc := cleanSim_unaryIter_monomial v ctrl rAddr rAncs hca hcanc haanc K 0
    (fun x w_c ↦ if hw : w_c ∉ rOut.image then xorWordCirc w_c rOut hw (table x) else .identity)
    f_step (fun x β ↦ xorLoadFn_invol rOut (fun _ ↦ table x) (fun _ _ _ ↦ rfl) β)
    (fun _ _ ↦ (1 : ℂ)) (fun _ _ ↦ by simp)
    (fun x β ↦ xorLoadFn_apply_outside _ _ _ _ hco)
    (fun x β i ↦ xorLoadFn_apply_outside _ _ _ _ (hao.apply_not_mem_right i))
    (fun x β i ↦ xorLoadFn_apply_outside _ _ _ _ (hoanc.apply_not_mem_left i))
    (fun _ _ ↦ rfl) (fun _ _ _ ↦ rfl) (fun _ _ _ _ ↦ rfl) (fun _ _ _ _ ↦ rfl)
    (fun x β b q hq ↦ by
      by_cases hm : q ∈ rOut.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
        simp only [f_step, xorLoadFn_apply_reg, Function.update_of_ne hq]
      · simp only [f_step, xorLoadFn_apply_outside _ _ _ _ hm, Function.update_of_ne hq])
    (fun x β i b q hq ↦ by
      by_cases hm : q ∈ rOut.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨j, rfl⟩
        simp only [f_step, xorLoadFn_apply_reg, Function.update_of_ne hq]
      · simp only [f_step, xorLoadFn_apply_outside _ _ _ _ hm, Function.update_of_ne hq])
    (fun x β i b q hq ↦ by
      by_cases hm : q ∈ rOut.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨j, rfl⟩
        simp only [f_step, xorLoadFn_apply_reg, Function.update_of_ne hq]
      · simp only [f_step, xorLoadFn_apply_outside _ _ _ _ hm, Function.update_of_ne hq])
    (fun x w_c β hw_mem ↦ by
      have hnot : w_c ∉ rOut.image := by
        rcases hw_mem with rfl | hm
        · exact hco
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩; exact hoanc.apply_not_mem_left i
      simp only [dite_eq_left hnot, ket_xorWordCirc, one_smul, f_step])
  have hload_eq : unaryTableUnitary ctrl rAddr K 0 f_step
      (fun x β ↦ xorLoadFn_invol rOut (fun _ ↦ table x) (fun _ _ _ ↦ rfl) β)
      (fun x β ↦ xorLoadFn_apply_outside _ _ _ _ hco)
      (fun x β i ↦ xorLoadFn_apply_outside _ _ _ _ (hao.apply_not_mem_right i))
      (fun _ _ ↦ 1) (fun _ _ ↦ by simp) = U_xOut := by
    apply unitary_ext_ket; intro β
    dsimp only [U_xOut]
    rw [unaryTableUnitary, monomialUnitary_mulVec_ket, xorLoadUnitary, involUnitary_mulVec_ket]
    have hph : ∀ γ, unaryTablePhase ctrl rAddr K 0 (fun _ _ ↦ (1 : ℂ)) γ = 1 := fun γ ↦ by
      unfold unaryTablePhase; split_ifs <;> rfl
    rw [hph, one_smul]; apply congrArg ket; funext q; unfold unaryTableFn
    by_cases hcond : β ctrl = 1 ∧ regNat rAddr β < K
    · rw [ite_eq_left hcond]; simp only [f_step, zero_add]
      by_cases hm : q ∈ rOut.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
        simp [xorLoadFn_apply_reg, f_out, hcond]
      · simp [xorLoadFn_apply_outside _ _ _ _ hm]
    · rw [ite_eq_right hcond]
      by_cases hm : q ∈ rOut.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
        simp [xorLoadFn_apply_reg, f_out, hcond]
      · simp [xorLoadFn_apply_outside _ _ _ _ hm]
  rw [hload_eq] at hload_anc
  have hUxOut_comm_rest : U_xOut.1 * rRest.basisOutcomeProjector 0 =
      rRest.basisOutcomeProjector 0 * U_xOut.1 := by
    apply comm_projector_of_ket; intro β
    dsimp only [U_xOut, xorLoadUnitary]; rw [involUnitary_mulVec_ket, ket_reg_projector_zero]
    have hbit : ∀ i, xorLoadFn rOut f_out β (rRest i) = β (rRest i) := fun i ↦
      xorLoadFn_apply_outside _ _ _ _ (h_or.apply_not_mem_left i)
    simp [hbit]
  have hload_rest : CleanSim v rRest U_xOut _ :=
    hload_anc.expand_anc (fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
      exact ⟨Fin.castAdd e (Fin.natAdd (2 ^ (ru + 1)) i), by
        simp [rRest, QRegister.concat_apply_left, QRegister.concat_apply_right]⟩)
      hUxOut_comm_rest
  let rAddrU := castReg rAddr hsplit
  have hdu_le : dHi_u ≤ a := by omega
  let rAncU := regTake (castReg rAncs (show a = dHi_u + (a - dHi_u) by omega))
  have hcaU : ctrl ∉ rAddrU.image := by simpa [rAddrU] using hca
  have hcancU : ctrl ∉ rAncU.image := fun hm ↦ hcanc (by
    rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, hi⟩
    exact ⟨Fin.cast (show dHi_u + (a - dHi_u) = a by omega) (Fin.castAdd _ i), hi⟩)
  have haohU : rAddrU.DisjointWires rOh := by
    rw [QRegister.disjoint_iff]; intro i j; exact haoh.ne (Fin.cast hsplit.symm i) j
  have haancU : rAddrU.DisjointWires rAncU := by
    rw [QRegister.disjoint_iff]; intro i j
    exact haanc.ne (Fin.cast hsplit.symm i) (Fin.cast (show dHi_u + (a - dHi_u) =
      a by omega) (Fin.castAdd _ j))
  have hohancU : rOh.DisjointWires rAncU := by
    rw [QRegister.disjoint_iff]; intro i j
    exact hohanc.ne i (Fin.cast (show dHi_u + (a - dHi_u) = a by omega) (Fin.castAdd _ j))
  have hleaf : ∀ mask : Fin w → ZMod 2,
      CleanSim v rRest (maskPhaseUnitary f_out mask)
        (phaseOracleSelectSwap v ctrl rAddrU rOh rAncU
          hcaU hcoh hcancU haohU haancU hohancU K (fun x ↦ ∑ i : Fin w, mask i * table x i)) := by
    intro mask
    have hpo := cleanSim_phaseOracleSelectSwap v ctrl rAddrU rOh rAncU
      hcaU hcoh hcancU haohU haancU hohancU K (fun x ↦ ∑ i : Fin w, mask i * table x i)
    have hph_eq : diagPhaseUnitary (fun β ↦
        if β ctrl = 1 ∧ regNat rAddrU β < K then
          bitSign (∑ i : Fin w, mask i * table (regNat rAddrU β) i) else 1)
        (fun β ↦ by
          split_ifs
          · rcases bit_cases (∑ i : Fin w, mask i * table (regNat rAddrU β) i) with h | h <;>
              simp [h, bitSign]
          · simp) = maskPhaseUnitary f_out mask := by
      apply unitary_ext_ket; intro β
      rw [maskPhaseUnitary, diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket,
        show regNat rAddrU β = regNat rAddr β from regNat_castReg rAddr hsplit β]
      by_cases hcond : β ctrl = 1 ∧ regNat rAddr β < K <;> simp [f_out, hcond, bitSign]
    rw [hph_eq] at hpo
    have hcomm_ph : (maskPhaseUnitary f_out mask).1 * rRest.basisOutcomeProjector 0 =
        rRest.basisOutcomeProjector 0 * (maskPhaseUnitary f_out mask).1 := by
      apply comm_projector_of_ket; intro β
      rw [maskPhaseUnitary, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, ket_reg_projector_zero]
      split_ifs <;> simp
    exact hpo.expand_anc (fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨idx, rfl⟩
      refine Fin.addCases (fun i ↦ ?_) (fun j ↦ ?_) idx
      · exact ⟨Fin.castAdd e (Fin.castAdd a i), by simp [rRest, QRegister.concat_apply_left]⟩
      · exact ⟨Fin.castAdd e (Fin.natAdd (2 ^ (ru + 1))
            (Fin.cast (show dHi_u + (a - dHi_u) = a by omega) (Fin.castAdd _ j))),
          by simp [rRest, rAncU, QRegister.concat_apply_left, QRegister.concat_apply_right, regTake,
            castReg]; rfl⟩)
      hcomm_ph
  exact CleanSim.measureBatch_bracket v rOut rRest h_or f_out hf_out hload_rest hmid hcomm_out _
    hleaf

/-- Spin-`0` block of `rSys : QRegister (2 * N) n` (first `N` wires after `fswapDeinterleave`). -/
def sysBlock0 {N : ℕ} (rSys : QRegister (2 * N) n) : QRegister N n :=
  regTake (castReg rSys (show 2 * N = N + N by omega))

/-- Spin-`1` block of `rSys : QRegister (2 * N) n` (second `N` wires after `fswapDeinterleave`). -/
def sysBlock1 {N : ℕ} (rSys : QRegister (2 * N) n) : QRegister N n :=
  regDrop (castReg rSys (show 2 * N = N + N by omega))

theorem sysBlock_disjoint {N : ℕ} (rSys : QRegister (2 * N) n) :
    (sysBlock0 rSys).DisjointWires (sysBlock1 rSys) := by
  rw [QRegister.disjoint_iff]; intro i j heq
  have hv := congrArg Fin.val (rSys.wires.injective heq)
  dsimp [sysBlock0, sysBlock1, regTake, regDrop, castReg] at hv
  have := i.isLt; omega

theorem sysBlock0_image_subset {N : ℕ} (rSys : QRegister (2 * N) n) :
    (sysBlock0 rSys).image ⊆ rSys.image := by
  intro q hm; rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
  exact ⟨Fin.cast (by omega) (Fin.castAdd N i), rfl⟩

theorem sysBlock1_image_subset {N : ℕ} (rSys : QRegister (2 * N) n) :
    (sysBlock1 rSys).image ⊆ rSys.image := by
  intro q hm; rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
  exact ⟨Fin.cast (by omega) (Fin.natAdd N i), rfl⟩

/-- Controlled orbital reflection `orbReflSelectDyn`: applies `orbReflOp N (givensVec beth (angles
idx)) σ`
on `rSys` when `wEn = 1` (with `idx = regNat rOrb`, `σ = wSpin`) and `1` when `wEn = 0`.
Uses `0` `TOFF`, Angle QROM (`qromBracket`), `0`-`T` `fswapDeinterleave`, spin `cswapReg`, and
catalytic `givensSweepInv ;; CZ ;; givensSweepFwd`. -/
def orbReflSelectDyn (v : Var) {N beth a_orb ru_ang dHi_u : ℕ}
    (hsplit : a_orb = (ru_ang + 1) + dHi_u)
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (rCatTop : QRegister ((beth - 1) + 1) n)
    (rAngAll : QRegister ((N - 1) * (beth - 1)) n)
    (rOh : QRegister (2 ^ (ru_ang + 1)) n) (rAncs : QRegister a_orb n)
    (rCarry : QRegister (beth - 1) n) (wMsb : Wire n)
    -- Disjointness hypotheses
    (_hso : rSys.DisjointWires rOrb) (hss : wSpin ∉ rSys.image) (hse : wEn ∉ rSys.image)
    (hsct : rSys.DisjointWires rCatTop) (hsa : rSys.DisjointWires rAngAll)
    (_hsoh : rSys.DisjointWires rOh) (_hsanc : rSys.DisjointWires rAncs)
    (hsk : rSys.DisjointWires rCarry) (hsm : wMsb ∉ rSys.image)
    (_hos : wSpin ∉ rOrb.image) (hoe : wEn ∉ rOrb.image)
    (_hoct : rOrb.DisjointWires rCatTop) (hoa : rOrb.DisjointWires rAngAll)
    (hooh : rOrb.DisjointWires rOh) (hoanc : rOrb.DisjointWires rAncs)
    (_hok : rOrb.DisjointWires rCarry) (_hom : wMsb ∉ rOrb.image)
    (_hsp_e : wSpin ≠ wEn) (_hsp_ct : wSpin ∉ rCatTop.image) (_hsp_a : wSpin ∉ rAngAll.image)
    (_hsp_oh : wSpin ∉ rOh.image) (_hsp_anc : wSpin ∉ rAncs.image)
    (_hsp_k : wSpin ∉ rCarry.image) (hsp_m : wSpin ≠ wMsb)
    (_he_ct : wEn ∉ rCatTop.image) (he_a : wEn ∉ rAngAll.image)
    (he_oh : wEn ∉ rOh.image) (he_anc : wEn ∉ rAncs.image)
    (_he_k : wEn ∉ rCarry.image) (_he_m : wEn ≠ wMsb)
    (hct_a : rCatTop.DisjointWires rAngAll) (_hct_oh : rCatTop.DisjointWires rOh)
    (_hct_anc : rCatTop.DisjointWires rAncs) (hct_k : rCatTop.DisjointWires rCarry)
      (hct_m : wMsb ∉ rCatTop.image)
    (ha_oh : rAngAll.DisjointWires rOh) (ha_anc : rAngAll.DisjointWires rAncs)
    (ha_k : rAngAll.DisjointWires rCarry) (ha_m : wMsb ∉ rAngAll.image)
    (hoh_anc : rOh.DisjointWires rAncs) (_hoh_k : rOh.DisjointWires rCarry)
      (_hoh_m : wMsb ∉ rOh.image)
    (_hanc_k : rAncs.DisjointWires rCarry) (_hanc_m : wMsb ∉ rAncs.image)
      (hk_m : wMsb ∉ rCarry.image)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) : DynamicCircuit Var n :=
  if hN : N = 0 then .identity
  else
    let rB0 := sysBlock0 rSys
    let rB1 := sysBlock1 rSys
    have h0sub := sysBlock0_image_subset rSys
    have h1sub := sysBlock1_image_subset rSys
    have hb0a : rB0.DisjointWires rAngAll := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsa.apply_not_mem_left j (h0sub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hb0c : rB0.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsct.apply_not_mem_left j (h0sub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hb0k : rB0.DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsk.apply_not_mem_left j (h0sub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hb0m : wMsb ∉ rB0.image := fun h ↦ hsm (h0sub h)
    have hsp_b0 : wSpin ∉ rB0.image := fun h ↦ hss (h0sub h)
    have hsp_b1 : wSpin ∉ rB1.image := fun h ↦ hss (h1sub h)
    have hm_b1 : wMsb ∉ rB1.image := fun h ↦ hsm (h1sub h)
    have h_en_z0 : wEn ≠ rB0 ⟨0, Nat.pos_of_ne_zero hN⟩ := fun heq ↦
      hse (h0sub ((QRegister.mem_image _ _).mpr ⟨⟨0, Nat.pos_of_ne_zero hN⟩, heq.symm⟩))
    let P_fswap : Circuit n := (fswapDeinterleave N).onRegister rSys
    let P_spinSwap : DynamicCircuit Var n :=
      cswapReg v wSpin rB0 rB1 wMsb hsp_b0 hsp_b1 (sysBlock_disjoint rSys) hsp_m hb0m hm_b1
    let P_sweepInv : DynamicCircuit Var n :=
      if beth = 0 then .identity
      else givensSweepInv v rB0 rAngAll rCatTop rCarry wMsb
        hb0a hb0c hb0k hb0m (QRegister.disjoint_comm.mp hct_a) ha_k ha_m hct_k hct_m hk_m N le_rfl
    let P_sweepFwd : DynamicCircuit Var n :=
      if beth = 0 then .identity
      else givensSweepFwd v rB0 rAngAll rCatTop rCarry wMsb
        hb0a hb0c hb0k hb0m (QRegister.disjoint_comm.mp hct_a) ha_k ha_m hct_k hct_m hk_m N le_rfl
    let P_mid : DynamicCircuit Var n :=
      .seq P_sweepInv (.seq (.circuit (circuitCZ wEn (rB0 ⟨0,
        Nat.pos_of_ne_zero hN⟩) h_en_z0)) P_sweepFwd)
    let P_qrom : DynamicCircuit Var n :=
      qromBracket v hsplit wEn rOrb rAngAll rOh rAncs
        hoe he_a he_oh he_anc hoa hooh hoanc ha_oh ha_anc hoh_anc K
        (fun idx ↦ givensAngleBits N beth (angles idx)) P_mid
    .seq (.circuit P_fswap)
      (.seq P_spinSwap
        (.seq P_qrom
          (.seq P_spinSwap (.circuit P_fswap.inverse))))

theorem count_orbReflSelectDyn_t_le (v : Var) {N beth a_orb ru_ang dHi_u : ℕ}
    (hsplit : a_orb = (ru_ang + 1) + dHi_u)
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (rCatTop : QRegister ((beth - 1) + 1) n)
    (rAngAll : QRegister ((N - 1) * (beth - 1)) n)
    (rOh : QRegister (2 ^ (ru_ang + 1)) n) (rAncs : QRegister a_orb n)
    (rCarry : QRegister (beth - 1) n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20
     h21 h22 h23 h24 h25 h26 h27 h28 h29 h30 h31 h32 h33 h34 h35 h36 h37 h38 h39 h40 h41 h42 h43 h44
       h45)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (orbReflSelectDyn v hsplit rSys rOrb wSpin wEn rCatTop rAngAll rOh rAncs rCarry wMsb
        h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20
        h21 h22 h23 h24 h25 h26 h27 h28 h29 h30 h31 h32 h33 h34 h35 h36 h37 h38 h39 h40 h41 h42 h43
          h44 h45
        K angles).count PrimitiveGate.T ≤
      8 * N + 4 * (K - 1 + a_orb) + 16 * (N - 1) * (beth - 1) +
        (4 * (2 ^ (ru_ang + 1) - 2) +
          4 * ((K + 2 ^ (ru_ang + 1) - 1) / 2 ^ (ru_ang + 1) - 1 + dHi_u)) := by
  unfold orbReflSelectDyn
  by_cases hN : N = 0
  · simp [hN]
  · simp only [hN, ↓reduceDIte]
    have hfs : ((fswapDeinterleave N).onRegister rSys).count PrimitiveGate.T = 0 := by
      simp [count_fswapDeinterleave_t]
    have hfsi : ((fswapDeinterleave N).onRegister rSys).inverse.count PrimitiveGate.T = 0 := by
      rw [Circuit.count_inverse_of_ne PrimitiveGate.T (by decide) (by decide)]; exact hfs
    have hcz : ∀ h, (circuitCZ wEn (sysBlock0 rSys ⟨0,
      Nat.pos_of_ne_zero hN⟩) h).count PrimitiveGate.T = 0 :=
      fun _ ↦ by simp [circuitCZ]
    have hq := count_qromBracket_t_le v hsplit wEn rOrb rAngAll rOh rAncs
      h11 h26 h27 h28 h13 h14 h15 h36 h37 h40 K (fun idx ↦ givensAngleBits N beth (angles idx))
    have hsw : ∀ (h1' h2' h3' h4' h5' h6' h7' h8' h9' h10'),
        (if beth = 0 then (DynamicCircuit.identity : DynamicCircuit Var n)
        else givensSweepInv v (sysBlock0 rSys) rAngAll rCatTop rCarry wMsb
          h1' h2' h3' h4' h5' h6' h7' h8' h9' h10' N le_rfl).count PrimitiveGate.T +
        (if beth = 0 then (DynamicCircuit.identity : DynamicCircuit Var n)
        else givensSweepFwd v (sysBlock0 rSys) rAngAll rCatTop rCarry wMsb
          h1' h2' h3' h4' h5' h6' h7' h8' h9' h10' N le_rfl).count PrimitiveGate.T ≤
        16 * (N - 1) * (beth - 1) := by
      intro h1' h2' h3' h4' h5' h6' h7' h8' h9' h10'
      by_cases hb0 : beth = 0
      · simp [hb0]
      · simp only [hb0, ↓reduceIte, count_givensSweepInv_t, count_givensSweepFwd_t]
        have :
          (N - 1) * (8 * (beth - 1)) + (N - 1) * (8 * (beth - 1)) = 16 * (N - 1) * (beth - 1) :=
          by ring
        omega
    simp only [DynamicCircuit.count, hfs, hfsi, count_cswapReg_t]
    have hb0a : (sysBlock0 rSys).DisjointWires rAngAll := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact h5.apply_not_mem_left j (sysBlock0_image_subset rSys ((QRegister.mem_image _ _).mpr ⟨i,
        heq⟩))
    have hb0c : (sysBlock0 rSys).DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact h4.apply_not_mem_left j (sysBlock0_image_subset rSys ((QRegister.mem_image _ _).mpr ⟨i,
        heq⟩))
    have hb0k : (sysBlock0 rSys).DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact h8.apply_not_mem_left j (sysBlock0_image_subset rSys ((QRegister.mem_image _ _).mpr ⟨i,
        heq⟩))
    have hb0m : wMsb ∉ (sysBlock0 rSys).image := fun h ↦ h9 (sysBlock0_image_subset rSys h)
    have h_en_z0 : wEn ≠ sysBlock0 rSys ⟨0, Nat.pos_of_ne_zero hN⟩ := fun heq ↦
      h3 (sysBlock0_image_subset rSys ((QRegister.mem_image _ _).mpr ⟨⟨0, Nat.pos_of_ne_zero hN⟩,
        heq.symm⟩))
    have hq1 :=
      hq (.seq (if beth =
      0 then .identity else givensSweepInv v (sysBlock0 rSys) rAngAll rCatTop rCarry wMsb
      hb0a hb0c hb0k hb0m (QRegister.disjoint_comm.mp h31) h38 h39 h34 h35 h45 N le_rfl)
      (.seq (.circuit (circuitCZ wEn (sysBlock0 rSys ⟨0, Nat.pos_of_ne_zero hN⟩) h_en_z0))
        (if beth =
          0 then .identity else givensSweepFwd v (sysBlock0 rSys) rAngAll rCatTop rCarry wMsb
          hb0a hb0c hb0k hb0m (QRegister.disjoint_comm.mp h31) h38 h39 h34 h35 h45 N le_rfl)))
    simp only [DynamicCircuit.count, hcz] at hq1
    have hsw1 := hsw hb0a hb0c hb0k hb0m (QRegister.disjoint_comm.mp h31) h38 h39 h34 h35 h45
    omega

theorem count_orbReflSelectDyn_toff (v : Var) {N beth a_orb ru_ang dHi_u : ℕ}
    (hsplit : a_orb = (ru_ang + 1) + dHi_u)
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (rCatTop : QRegister ((beth - 1) + 1) n)
    (rAngAll : QRegister ((N - 1) * (beth - 1)) n)
    (rOh : QRegister (2 ^ (ru_ang + 1)) n) (rAncs : QRegister a_orb n)
    (rCarry : QRegister (beth - 1) n) (wMsb : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20
     h21 h22 h23 h24 h25 h26 h27 h28 h29 h30 h31 h32 h33 h34 h35 h36 h37 h38 h39 h40 h41 h42 h43 h44
       h45)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (orbReflSelectDyn v hsplit rSys rOrb wSpin wEn rCatTop rAngAll rOh rAncs rCarry wMsb
        h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20
        h21 h22 h23 h24 h25 h26 h27 h28 h29 h30 h31 h32 h33 h34 h35 h36 h37 h38 h39 h40 h41 h42 h43
          h44 h45
        K angles).count PrimitiveGate.TOFF = 0 := by
  unfold orbReflSelectDyn
  by_cases hN : N = 0
  · simp [hN]
  · simp only [hN, ↓reduceDIte]
    have hfs : ((fswapDeinterleave N).onRegister rSys).count PrimitiveGate.TOFF = 0 := by
      simp [count_fswapDeinterleave_toff]
    have hfsi : ((fswapDeinterleave N).onRegister rSys).inverse.count PrimitiveGate.TOFF = 0 := by
      rw [Circuit.count_inverse_of_ne PrimitiveGate.TOFF (by decide) (by decide)]; exact hfs
    have hcz : ∀ h, (circuitCZ wEn (sysBlock0 rSys ⟨0,
      Nat.pos_of_ne_zero hN⟩) h).count PrimitiveGate.TOFF = 0 :=
      fun _ ↦ by simp [circuitCZ]
    have hmid_toff : ∀ (P_inv P_fwd : DynamicCircuit Var n),
        P_inv.count PrimitiveGate.TOFF = 0 → P_fwd.count PrimitiveGate.TOFF = 0 →
        ∀ h, (DynamicCircuit.seq P_inv
          (.seq (.circuit (circuitCZ wEn (sysBlock0 rSys ⟨0,
            Nat.pos_of_ne_zero hN⟩) h)) P_fwd)).count PrimitiveGate.TOFF = 0 := by
      intro P_inv P_fwd hi hf h; simp [hi, hf, hcz]
    have hq := count_qromBracket_toff v hsplit wEn rOrb rAngAll rOh rAncs
      h11 h26 h27 h28 h13 h14 h15 h36 h37 h40 K (fun idx ↦ givensAngleBits N beth (angles idx))
    simp only [DynamicCircuit.count, hfs, hfsi, count_cswapReg_toff, add_zero, zero_add]
    rw [hq]
    apply hmid_toff
    · by_cases hb0 : beth = 0 <;> simp [hb0, count_givensSweepInv_toff]
    · by_cases hb0 : beth = 0 <;> simp [hb0, count_givensSweepFwd_toff]

/-- Convert a `ZMod 2` bit into `Fin 2`. -/
def bitFin2 (b : ZMod 2) : Fin 2 :=
  ⟨b.val, by rcases bit_cases b with h | h <;> simp [h, ZMod.val_one]⟩

theorem ket_reg_projector {k : ℕ} (r : QRegister k n) (o : Fin (2 ^ k)) (β : BitAssignment n) :
    r.basisOutcomeProjector o *ᵥ ket β = if o = localIdx r β then ket β else 0 := by
  rw [QRegister.basisOutcomeProjector, embedMatrix_mulVec_ket]
  simp only [compProj, Matrix.single_apply]
  by_cases ho : o = localIdx r β
  · rw [ite_eq_left ho, Finset.sum_eq_single o]
    · simp only [ho, and_self, ↓reduceIte, one_smul]
      apply congrArg ket; funext q
      by_cases hm : q ∈ r.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
        rw [writeReg_apply_reg]; simp [localIdx]
      · exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i,
          hi⟩))
    · intro y _ hy; simp [hy.symm]
    · intro h; exact absurd (Finset.mem_univ _) h
  · rw [ite_eq_right ho]
    exact Finset.sum_eq_zero fun y _ ↦ by simp [ho]

theorem localIdx_singleton (w : Wire n) (β : BitAssignment n) :
    localIdx (QRegister.singleton w) β = bitFin2 (β w) := by
  apply (basisBits 1).injective
  rw [localIdx, Equiv.apply_symm_apply]
  funext i; fin_cases i
  simp only [basisBits_eq_testBit, bitFin2, Nat.testBit_zero]
  rcases bit_cases (β w) with h | h <;> simp [h, ZMod.val_one]

theorem orbReflOp_givens_herm_sq {N : ℕ} (hN : 0 < N) (beth : ℕ) (k_vec : Fin N → ℤ) (σ : Fin 2) :
    (orbReflOp N (givensVec beth k_vec) σ)ᴴ = orbReflOp N (givensVec beth k_vec) σ ∧
    orbReflOp N (givensVec beth k_vec) σ * orbReflOp N (givensVec beth k_vec) σ = 1 := by
  have hfg := fswap_givensSweep_conj_Z0 hN beth k_vec σ
  rw [← hfg]
  set Ud := (fswapDeinterleave N).eval.1
  set Ug := (givensSweepUnitary beth k_vec σ N le_rfl).1
  set Z0 := (Circuit.Z (⟨σ.val * N, by simpa using spinBlock_lt σ hN⟩ : Fin (2 * N))).eval.1
  have hZ_sq : Z0 * Z0 = 1 := congrArg Subtype.val (by
    apply unitary_ext_ket; intro γ
    rw [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
      ket_Z, Matrix.mulVec_smul, ket_Z, smul_smul, bitSign_mul_self, one_smul] :
    (Circuit.Z _).eval * (Circuit.Z _).eval = 1)
  have hZ_h : Z0ᴴ = Z0 := unitary_conjTranspose_eq_self_of_mul_self _ (Subtype.ext hZ_sq)
  have hUd1 : Ud * Udᴴ = 1 := Matrix.mem_unitaryGroup_iff.mp (fswapDeinterleave N).eval.2
  have hUd2 : Udᴴ * Ud = 1 := Matrix.mem_unitaryGroup_iff'.mp (fswapDeinterleave N).eval.2
  have hUg1 : Ug * Ugᴴ = 1 :=
    Matrix.mem_unitaryGroup_iff.mp (givensSweepUnitary beth k_vec σ N le_rfl).2
  have hUg2 : Ugᴴ * Ug = 1 :=
    Matrix.mem_unitaryGroup_iff'.mp (givensSweepUnitary beth k_vec σ N le_rfl).2
  refine ⟨?_, ?_⟩
  · simp [conjTranspose_mul, hZ_h, Matrix.mul_assoc]
  · calc Udᴴ * (Ug * Z0 * Ugᴴ) * Ud * (Udᴴ * (Ug * Z0 * Ugᴴ) * Ud)
        = Udᴴ * Ug * Z0 * Ugᴴ * (Ud * Udᴴ) * Ug * Z0 * Ugᴴ * Ud := by simp [Matrix.mul_assoc]
      _ = Udᴴ * Ug * Z0 * (Ugᴴ * Ug) * Z0 * Ugᴴ * Ud :=
        by rw [hUd1, Matrix.mul_one]; simp [Matrix.mul_assoc]
      _ = Udᴴ * Ug * (Z0 * Z0) * Ugᴴ * Ud := by rw [hUg2, Matrix.mul_one]; simp [Matrix.mul_assoc]
      _ = Udᴴ * (Ug * Ugᴴ) * Ud := by rw [hZ_sq, Matrix.mul_one]; simp [Matrix.mul_assoc]
      _ = 1 := by rw [hUg1, Matrix.mul_one, hUd2]

/-- Block-diagonal matrix realized by the orbital reflection SELECT subroutine. -/
noncomputable def orbReflSelectMat {N beth a_orb : ℕ}
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) : Matrix (Fin (2 ^ n)) (Fin (2 ^ n)) ℂ :=
  ∑ idx : Fin (2 ^ a_orb), ∑ σ : Fin 2, ∑ en : Fin 2,
    (rOrb.basisOutcomeProjector idx *
      (QRegister.singleton wSpin).basisOutcomeProjector σ *
      (QRegister.singleton wEn).basisOutcomeProjector en) *
    rSys.embedMatrix (if en.val = 1 then
      orbReflOp N (givensVec beth (if idx.val < K then angles idx.val else 0)) σ else 1)

theorem orbReflSelectMat_mulVec_ket {N beth a_orb : ℕ}
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (hso : rSys.DisjointWires rOrb) (hss : wSpin ∉ rSys.image) (hse : wEn ∉ rSys.image)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) (β : BitAssignment n) :
    orbReflSelectMat (beth := beth) rSys rOrb wSpin wEn K angles *ᵥ ket β =
      rSys.embedMatrix (if (β wEn).val = 1 then
        orbReflOp N (givensVec beth (if regNat rOrb β < K then angles (regNat rOrb β) else 0))
          (bitFin2 (β wSpin))
      else 1) *ᵥ ket β := by
  have hcomm_p (idx : Fin (2 ^ a_orb)) (σ en : Fin 2)
      (A : Matrix (Fin (2 ^ (2 * N))) (Fin (2 ^ (2 * N))) ℂ) :
      rOrb.basisOutcomeProjector idx * (QRegister.singleton wSpin).basisOutcomeProjector σ *
        (QRegister.singleton wEn).basisOutcomeProjector en * rSys.embedMatrix A =
      rSys.embedMatrix A * (rOrb.basisOutcomeProjector idx *
        (QRegister.singleton wSpin).basisOutcomeProjector σ *
        (QRegister.singleton wEn).basisOutcomeProjector en) := by
    have h1' :=
      rOrb.embedMatrix_comm_of_disjoint rSys (QRegister.disjoint_comm.mp hso) (compProj idx) A
    have h2' := (QRegister.singleton wSpin).embedMatrix_comm_of_disjoint rSys
      (by
        rw [QRegister.disjoint_iff]; intro i j
        exact QRegister.ne_apply_of_not_mem_image rSys
          wSpin hss j)
      (compProj σ) A
    have h3' := (QRegister.singleton wEn).embedMatrix_comm_of_disjoint rSys
      (by
        rw [QRegister.disjoint_iff]; intro i j
        exact QRegister.ne_apply_of_not_mem_image rSys wEn
          hse j)
      (compProj en) A
    simp only [QRegister.basisOutcomeProjector, Matrix.mul_assoc] at h1' h2' h3' ⊢
    rw [h3', ← Matrix.mul_assoc ((QRegister.singleton wSpin).embedMatrix (compProj σ)), h2',
      Matrix.mul_assoc (rSys.embedMatrix A), ← Matrix.mul_assoc (rOrb.embedMatrix (compProj idx)),
      h1', Matrix.mul_assoc]
  have hP_ket (idx : Fin (2 ^ a_orb)) (σ en : Fin 2) :
      (rOrb.basisOutcomeProjector idx * (QRegister.singleton wSpin).basisOutcomeProjector σ *
        (QRegister.singleton wEn).basisOutcomeProjector en) *ᵥ ket β =
      if idx = localIdx rOrb β ∧ σ = bitFin2 (β wSpin) ∧ en = bitFin2 (β wEn) then ket β else 0 :=
        by
    rw [← Matrix.mulVec_mulVec, ← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton]
    by_cases h3 : en = bitFin2 (β wEn)
    · rw [ite_eq_left h3, ket_reg_projector, localIdx_singleton]
      by_cases h2 : σ = bitFin2 (β wSpin)
      · rw [ite_eq_left h2, ket_reg_projector]
        by_cases h1 : idx = localIdx rOrb β <;> simp [h1, h2, h3]
      · simp [h2]
    · simp [h3]
  unfold orbReflSelectMat
  simp only [Matrix.sum_mulVec]
  rw [Finset.sum_eq_single (localIdx rOrb β)]
  · rw [Finset.sum_eq_single (bitFin2 (β wSpin))]
    · rw [Finset.sum_eq_single (bitFin2 (β wEn))]
      · have hp1 : (rOrb.basisOutcomeProjector (localIdx rOrb β) *
            (QRegister.singleton wSpin).basisOutcomeProjector (bitFin2 (β wSpin)) *
            (QRegister.singleton wEn).basisOutcomeProjector (bitFin2 (β wEn))) *ᵥ ket β = ket β :=
              by
          rw [hP_ket]; simp
        rw [hcomm_p, ← Matrix.mulVec_mulVec, hp1]; rfl
      · intro en _ hen
        have hp0 : (rOrb.basisOutcomeProjector (localIdx rOrb β) *
            (QRegister.singleton wSpin).basisOutcomeProjector (bitFin2 (β wSpin)) *
            (QRegister.singleton wEn).basisOutcomeProjector en) *ᵥ ket β = 0 := by
          rw [hP_ket]; exact ite_eq_right (fun h ↦ hen h.2.2)
        rw [hcomm_p, ← Matrix.mulVec_mulVec, hp0, Matrix.mulVec_zero]
      · intro h; exact absurd (Finset.mem_univ _) h
    · intro σ _ hσ
      exact Finset.sum_eq_zero fun en _ ↦ by
        have hp0 : (rOrb.basisOutcomeProjector (localIdx rOrb β) *
            (QRegister.singleton wSpin).basisOutcomeProjector σ *
            (QRegister.singleton wEn).basisOutcomeProjector en) *ᵥ ket β = 0 := by
          rw [hP_ket]; exact ite_eq_right (fun h ↦ hσ h.2.1)
        rw [hcomm_p, ← Matrix.mulVec_mulVec, hp0, Matrix.mulVec_zero]
    · intro h; exact absurd (Finset.mem_univ _) h
  · intro idx _ hidx
    exact Finset.sum_eq_zero fun σ _ ↦ Finset.sum_eq_zero fun en _ ↦ by
      have hp0 : (rOrb.basisOutcomeProjector idx *
          (QRegister.singleton wSpin).basisOutcomeProjector σ *
          (QRegister.singleton wEn).basisOutcomeProjector en) *ᵥ ket β = 0 := by
        rw [hP_ket]; exact ite_eq_right (fun h ↦ hidx h.1)
      rw [hcomm_p, ← Matrix.mulVec_mulVec, hp0, Matrix.mulVec_zero]
  · intro h; exact absurd (Finset.mem_univ _) h

/-- Controlled orbital-reflection operator `orbReflSelectUnitary`:
for `β wEn = 1` applies `orbReflOp N (givensVec beth (if regNat rOrb β < K then angles (regNat rOrb
β) else 0)) σ`
on `rSys`, and `1` when `β wEn = 0`. Always Hermitian & self-inverse (`O * O = 1`). -/
noncomputable def orbReflSelectUnitary {N beth a_orb : ℕ}
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (hso : rSys.DisjointWires rOrb) (hss : wSpin ∉ rSys.image) (hse : wEn ∉ rSys.image)
    (hos : wSpin ∉ rOrb.image) (hoe : wEn ∉ rOrb.image) (hsp_e : wSpin ≠ wEn)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) : Unitary (2 ^ n) :=
  if hN : N = 0 then 1
  else
    let M := orbReflSelectMat (beth := beth) rSys rOrb wSpin wEn K angles
    ⟨M, by
      have hcomm_p (idx : Fin (2 ^ a_orb)) (σ en : Fin 2)
          (A : Matrix (Fin (2 ^ (2 * N))) (Fin (2 ^ (2 * N))) ℂ) :
          rOrb.basisOutcomeProjector idx * (QRegister.singleton wSpin).basisOutcomeProjector σ *
            (QRegister.singleton wEn).basisOutcomeProjector en * rSys.embedMatrix A =
          rSys.embedMatrix A * (rOrb.basisOutcomeProjector idx *
            (QRegister.singleton wSpin).basisOutcomeProjector σ *
            (QRegister.singleton wEn).basisOutcomeProjector en) := by
        have h1' :=
          rOrb.embedMatrix_comm_of_disjoint rSys (QRegister.disjoint_comm.mp hso) (compProj idx) A
        have h2' := (QRegister.singleton wSpin).embedMatrix_comm_of_disjoint rSys
          (by
            rw [QRegister.disjoint_iff]; intro i j
            exact QRegister.ne_apply_of_not_mem_image rSys
              wSpin hss j)
          (compProj σ) A
        have h3' := (QRegister.singleton wEn).embedMatrix_comm_of_disjoint rSys
          (by
            rw [QRegister.disjoint_iff]; intro i j
            exact QRegister.ne_apply_of_not_mem_image rSys
              wEn hse j)
          (compProj en) A
        simp only [QRegister.basisOutcomeProjector, Matrix.mul_assoc] at h1' h2' h3' ⊢
        rw [h3', ← Matrix.mul_assoc ((QRegister.singleton wSpin).embedMatrix (compProj σ)), h2',
          Matrix.mul_assoc (rSys.embedMatrix A),
            ← Matrix.mul_assoc (rOrb.embedMatrix (compProj idx)),
          h1', Matrix.mul_assoc]
      have hP_herm (idx : Fin (2 ^ a_orb)) (σ en : Fin 2) :
          (rOrb.basisOutcomeProjector idx * (QRegister.singleton wSpin).basisOutcomeProjector σ *
            (QRegister.singleton wEn).basisOutcomeProjector en)ᴴ =
          rOrb.basisOutcomeProjector idx * (QRegister.singleton wSpin).basisOutcomeProjector σ *
            (QRegister.singleton wEn).basisOutcomeProjector en := by
        have h12 := rOrb.embedMatrix_comm_of_disjoint (QRegister.singleton wSpin)
          (by
            rw [QRegister.disjoint_iff]; intro i j
            exact (QRegister.ne_apply_of_not_mem_image
              rOrb wSpin hos i).symm)
          (compProj idx) (compProj σ)
        have h13 := rOrb.embedMatrix_comm_of_disjoint (QRegister.singleton wEn)
          (by
            rw [QRegister.disjoint_iff]; intro i j
            exact (QRegister.ne_apply_of_not_mem_image
              rOrb wEn hoe i).symm)
          (compProj idx) (compProj en)
        have h23 :=
          (QRegister.singleton wSpin).embedMatrix_comm_of_disjoint (QRegister.singleton wEn)
          (by rw [QRegister.disjoint_iff]; intro i j; exact hsp_e) (compProj σ) (compProj en)
        simp only [conjTranspose_mul, QRegister.basisOutcomeProjector_conjTranspose]
        simp only [QRegister.basisOutcomeProjector] at h12 h13 h23 ⊢
        calc (QRegister.singleton wEn).embedMatrix (compProj en) *
              ((QRegister.singleton wSpin).embedMatrix (compProj σ) *
                rOrb.embedMatrix (compProj idx))
            = (QRegister.singleton wEn).embedMatrix (compProj en) *
                (rOrb.embedMatrix (compProj idx) *
                  (QRegister.singleton wSpin).embedMatrix (compProj σ)) := by
                rw [← h12]
          _ = rOrb.embedMatrix (compProj idx) *
                ((QRegister.singleton wEn).embedMatrix (compProj en) *
                  (QRegister.singleton wSpin).embedMatrix (compProj σ)) := by
                rw [← Matrix.mul_assoc, ← h13, Matrix.mul_assoc]
          _ = rOrb.embedMatrix (compProj idx) *
            (QRegister.singleton wSpin).embedMatrix (compProj σ) *
                (QRegister.singleton wEn).embedMatrix (compProj en) :=
                  by rw [← h23, Matrix.mul_assoc]
      have hM_herm : Mᴴ = M := by
        dsimp only [M, orbReflSelectMat]
        simp only [conjTranspose_sum, conjTranspose_mul, hP_herm,
          ← QRegister.embedMatrix_conjTranspose]
        refine Finset.sum_congr rfl fun idx _ ↦ Finset.sum_congr rfl fun σ _ ↦
          Finset.sum_congr rfl fun en _ ↦ ?_
        rw [← hcomm_p]
        congr 2; by_cases hen : en.val = 1
        · simp only [hen, ↓reduceIte]
          exact (orbReflOp_givens_herm_sq (Nat.pos_of_ne_zero hN) beth _ σ).1
        · simp only [hen, ↓reduceIte, Matrix.conjTranspose_one]
      have hM_sq : M * M = 1 := by
        apply matrix_ext_ket; intro β
        rw [← Matrix.mulVec_mulVec, Matrix.one_mulVec]
        dsimp only [M]
        rw [orbReflSelectMat_mulVec_ket rSys rOrb wSpin wEn hso hss hse K angles β,
          embedMatrix_mulVec_ket, Matrix.mulVec_sum]
        have hM_wr : ∀ l : Fin (2 ^ (2 * N)),
            orbReflSelectMat (beth := beth) rSys rOrb wSpin wEn K angles *ᵥ
              ket (writeReg β rSys (basisBits (2 * N) l)) =
            rSys.embedMatrix (if (β wEn).val = 1 then
              orbReflOp N (givensVec beth (if regNat rOrb β < K then angles (regNat rOrb β) else 0))
                (bitFin2 (β wSpin))
            else 1) *ᵥ ket (writeReg β rSys (basisBits (2 * N) l)) := by
          intro l
          rw [orbReflSelectMat_mulVec_ket rSys rOrb wSpin wEn hso hss hse K angles]
          have h1' : writeReg β rSys (basisBits (2 * N) l) wEn = β wEn :=
            writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hse ((QRegister.mem_image _ _).mpr ⟨i,
              hi⟩))
          have h2' : writeReg β rSys (basisBits (2 * N) l) wSpin = β wSpin :=
            writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hss ((QRegister.mem_image _ _).mpr ⟨i,
              hi⟩))
          have h3' : regNat rOrb (writeReg β rSys (basisBits (2 * N) l)) = regNat rOrb β := by
            unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
            exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hso.ne j i hj)
          simp only [h1', h2', h3']
        simp_rw [Matrix.mulVec_smul, hM_wr, ← Matrix.mulVec_smul]
        rw [← Matrix.mulVec_sum, ← embedMatrix_mulVec_ket, Matrix.mulVec_mulVec,
          ← QRegister.embedMatrix_mul]
        by_cases hen : (β wEn).val = 1
        · simp only [hen, ↓reduceIte]
          rw [(orbReflOp_givens_herm_sq (Nat.pos_of_ne_zero hN) beth _ _).2,
            QRegister.embedMatrix_one, Matrix.one_mulVec]
        · simp only [hen, ↓reduceIte, Matrix.one_mul, QRegister.embedMatrix_one, Matrix.one_mulVec]
      rw [Matrix.mem_unitaryGroup_iff, Matrix.star_eq_conjTranspose, hM_herm, hM_sq]⟩

theorem orbReflSelectUnitary_mulVec_ket {N beth a_orb : ℕ} (hN : 0 < N)
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (hso hss hse hos hoe hsp_e) (K : ℕ) (angles : ℕ → Fin N → ℤ) (β : BitAssignment n) :
    (orbReflSelectUnitary (beth :=
      beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles).1 *ᵥ ket β =
      rSys.embedMatrix (if (β wEn).val = 1 then
        orbReflOp N (givensVec beth (if regNat rOrb β < K then angles (regNat rOrb β) else 0))
          (bitFin2 (β wSpin))
      else 1) *ᵥ ket β := by
  have hN0 : N ≠ 0 := Nat.ne_of_gt hN
  simp only [orbReflSelectUnitary, dite_eq_right hN0]
  exact orbReflSelectMat_mulVec_ket rSys rOrb wSpin wEn hso hss hse K angles β

theorem orbReflSelectUnitary_mul_self {N beth a_orb : ℕ}
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (hso hss hse hos hoe hsp_e) (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    orbReflSelectUnitary (beth := beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles *
      orbReflSelectUnitary (beth := beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles =
        1 := by
  by_cases hN : N = 0
  · simp [orbReflSelectUnitary, hN]
  · apply unitary_ext_ket; intro β
    simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec]
    rw [orbReflSelectUnitary_mulVec_ket (Nat.pos_of_ne_zero hN), embedMatrix_mulVec_ket,
      Matrix.mulVec_sum]
    have hM_wr : ∀ l : Fin (2 ^ (2 * N)),
        (orbReflSelectUnitary (beth :=
          beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles).1 *ᵥ
          ket (writeReg β rSys (basisBits (2 * N) l)) =
        rSys.embedMatrix (if (β wEn).val = 1 then
          orbReflOp N (givensVec beth (if regNat rOrb β < K then angles (regNat rOrb β) else 0))
            (bitFin2 (β wSpin))
        else 1) *ᵥ ket (writeReg β rSys (basisBits (2 * N) l)) := by
      intro l
      rw [orbReflSelectUnitary_mulVec_ket (Nat.pos_of_ne_zero hN)]
      have h1' : writeReg β rSys (basisBits (2 * N) l) wEn = β wEn :=
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hse ((QRegister.mem_image _ _).mpr ⟨i,
          hi⟩))
      have h2' : writeReg β rSys (basisBits (2 * N) l) wSpin = β wSpin :=
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hss ((QRegister.mem_image _ _).mpr ⟨i,
          hi⟩))
      have h3' : regNat rOrb (writeReg β rSys (basisBits (2 * N) l)) = regNat rOrb β := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
        exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hso.ne j i hj)
      simp only [h1', h2', h3']
    simp_rw [Matrix.mulVec_smul, hM_wr, ← Matrix.mulVec_smul]
    rw [← Matrix.mulVec_sum, ← embedMatrix_mulVec_ket, Matrix.mulVec_mulVec,
      ← QRegister.embedMatrix_mul]
    by_cases hen : (β wEn).val = 1
    · simp only [hen, ↓reduceIte]
      rw [(orbReflOp_givens_herm_sq (Nat.pos_of_ne_zero hN) beth _ _).2,
        QRegister.embedMatrix_one, Matrix.one_mulVec]
    · simp only [hen, ↓reduceIte, Matrix.one_mul, QRegister.embedMatrix_one, Matrix.one_mulVec]

theorem orbReflSelectUnitary_herm {N beth a_orb : ℕ}
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (hso hss hse hos hoe hsp_e) (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (orbReflSelectUnitary (beth :=
      beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles).1ᴴ =
      (orbReflSelectUnitary (beth :=
        beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles).1 :=
  unitary_conjTranspose_eq_self_of_mul_self _
    (orbReflSelectUnitary_mul_self rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles)

theorem PreservesOutside.of_invol {f : BitAssignment n → BitAssignment n} (hf : ∀ β, f (f β) = β)
    (W : Finset (Wire n)) (hfix : ∀ β q, q ∉ W → f β q = β q) :
    PreservesOutside W (involUnitary f hf) := by
  intro q hq o
  apply matrix_ext_ket; intro β
  simp only [← Matrix.mulVec_mulVec, involUnitary_mulVec_ket, ket_reg_projector, localIdx_singleton,
    hfix β q hq]
  split_ifs <;> simp [involUnitary_mulVec_ket]

theorem PreservesOutside.of_cswapReg {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (hc1 : ctrl ∉ r₁.image) (hc2 : ctrl ∉ r₂.image) (h12 : r₁.DisjointWires r₂) :
    PreservesOutside (r₁.image ∪ r₂.image) (cswapRegUnitary ctrl r₁ r₂ hc1 hc2 h12) :=
  PreservesOutside.of_invol (cswapRegFn_invol ctrl r₁ r₂ hc1 hc2 h12) _ (fun β q hq ↦ by
    simp only [Finset.mem_union, not_or] at hq
    exact cswapRegFn_apply_outside ctrl r₁ r₂ β q hq.1 hq.2)

theorem PreservesOutside.of_xorLoad {w : ℕ} (rOut : QRegister w n)
    (f : BitAssignment n → Fin w → ZMod 2)
    (hf : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f β₁ = f β₂) :
    PreservesOutside rOut.image (xorLoadUnitary rOut f hf) :=
  PreservesOutside.of_invol (xorLoadFn_invol rOut f hf) _ (fun β q hq ↦
    xorLoadFn_apply_outside rOut f β q hq)

theorem PreservesOutside.comm_reg_projector :
    ∀ {m : ℕ} (r : QRegister m n) {W : Finset (Wire n)} {U : Unitary (2 ^ n)},
      Disjoint r.image W → PreservesOutside W U → ∀ (o : Fin (2 ^ m)),
        U.1 * r.basisOutcomeProjector o = r.basisOutcomeProjector o * U.1
  | 0, r, W, U, _, _, o => by
      have h1 : r.basisOutcomeProjector o = 1 := by
        apply matrix_ext_ket; intro β
        rw [ket_reg_projector, Matrix.one_mulVec]
        have ho : o = localIdx r β := by apply Fin.ext; omega
        simp [ho]
      rw [h1, Matrix.mul_one, Matrix.one_mul]
  | m + 1, r, W, U, hdisj, hpres, o => by
      let b0 : Fin 2 := bitFin2 (basisBits (m + 1) o 0)
      let ot : Fin (2 ^ m) := (basisBits m).symm (fun i ↦ basisBits (m + 1) o i.succ)
      have hsplit : r.basisOutcomeProjector o =
          (QRegister.singleton (r 0)).basisOutcomeProjector b0 *
            (regTail r).basisOutcomeProjector ot := by
        apply matrix_ext_ket; intro β
        rw [← Matrix.mulVec_mulVec, ket_reg_projector, ket_reg_projector]
        have hiff : o = localIdx r β ↔
            b0 = localIdx (QRegister.singleton (r 0)) β ∧ ot = localIdx (regTail r) β := by
          rw [localIdx_singleton]
          constructor
          · intro ho; subst ho
            refine ⟨?_, ?_⟩
            · apply Fin.ext; simp [b0, bitFin2, localIdx]
            · apply (basisBits m).injective; simp [ot, localIdx]
          · rintro ⟨h0, ht⟩
            apply (basisBits (m + 1)).injective; funext i
            refine Fin.cases ?_ ?_ i
            · have hv := congrArg Fin.val h0
              dsimp [b0, bitFin2] at hv
              have hle := ZMod.val_injective 2 hv
              simpa [localIdx] using hle
            · intro j
              have htj := congrFun (congrArg (basisBits m) ht) j
              simpa [ot, localIdx, regTail_apply] using htj
        by_cases ht : ot = localIdx (regTail r) β
        · rw [ite_eq_left ht, ket_reg_projector]
          by_cases h0 : b0 = localIdx (QRegister.singleton (r 0)) β
          · rw [ite_eq_left h0, ite_eq_left (hiff.mpr ⟨h0, ht⟩)]
          · rw [ite_eq_right h0, ite_eq_right (fun h ↦ h0 (hiff.mp h).1)]
        · rw [ite_eq_right ht, Matrix.mulVec_zero, ite_eq_right (fun h ↦ ht (hiff.mp h).2)]
      have h0_not : r 0 ∉ W :=
        Finset.disjoint_left.mp hdisj ((QRegister.mem_image _ _).mpr ⟨0, rfl⟩)
      have ht_disj : Disjoint (regTail r).image W :=
        Finset.disjoint_of_subset_left (regTail_image_subset r) hdisj
      have hcomm0 := hpres (r 0) h0_not b0
      have hcommt := PreservesOutside.comm_reg_projector (regTail r) ht_disj hpres ot
      rw [hsplit, ← Matrix.mul_assoc, hcomm0, Matrix.mul_assoc, hcommt, ← Matrix.mul_assoc]

/-- If `U` preserves `rOut`, `rAddr`, and `ctrl`, then `xorLoad * U * xorLoad` commutes with
`P₀(rOut)`. -/
theorem PreservesOutside.comm_conj_xorLoad {a w : ℕ} {W : Finset (Wire n)} {U : Unitary (2 ^ n)}
    (ctrl : Wire n) (rAddr : QRegister a n) (rOut : QRegister w n)
    (hco : ctrl ∉ rOut.image) (hao : rAddr.DisjointWires rOut)
    (hcW : ctrl ∉ W) (haW : Disjoint rAddr.image W) (hoW : Disjoint rOut.image W)
    (hpres : PreservesOutside W U) (K : ℕ) (table : ℕ → Fin w → ZMod 2) :
    let f_out : BitAssignment n → Fin w → ZMod 2 := fun β ↦
      if β ctrl = 1 ∧ regNat rAddr β < K then table (regNat rAddr β) else 0
    have hf_out : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f_out β₁ = f_out β₂ := by
      intro β₁ β₂ heq
      have hc : β₁ ctrl = β₂ ctrl := heq ctrl hco
      have hr : regNat rAddr β₁ = regNat rAddr β₂ := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits a).symm; funext i
        exact heq (rAddr i) (hao.apply_not_mem_right i)
      simp only [f_out, hc, hr]
    let X := xorLoadUnitary rOut f_out hf_out
    (X * U * X).1 * rOut.basisOutcomeProjector 0 = rOut.basisOutcomeProjector 0 * (X * U * X).1 :=
      by
  intro f_out hf_out X
  apply matrix_ext_ket; intro β
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
  let c : Fin 2 := bitFin2 (β ctrl)
  let idx : Fin (2 ^ a) := localIdx rAddr β
  let β' := xorLoadFn rOut f_out β
  let o' : Fin (2 ^ w) := localIdx rOut β'
  let P_all : Matrix (Fin (2 ^ n)) (Fin (2 ^ n)) ℂ :=
    rOut.basisOutcomeProjector o' * rAddr.basisOutcomeProjector idx *
      (QRegister.singleton ctrl).basisOutcomeProjector c
  have hP_β' : P_all *ᵥ ket β' = ket β' := by
    dsimp only [P_all]
    have hc' : localIdx (QRegister.singleton ctrl) β' = c := by
      rw [localIdx_singleton]; simp [c, β', xorLoadFn_apply_outside _ _ _ _ hco]
    have ha' : localIdx rAddr β' = idx := by
      unfold localIdx; congr 1; funext i;
      exact xorLoadFn_apply_outside _ _ _ _ (hao.apply_not_mem_right i)
    simp only [← Matrix.mulVec_mulVec, ket_reg_projector, hc', ha', o', ↓reduceIte]
  have hU_comm_P : U.1 * P_all = P_all * U.1 := by
    dsimp only [P_all]
    have h1 := hpres.comm_reg_projector rOut hoW o'
    have h2 := hpres.comm_reg_projector rAddr haW idx
    have h3 := hpres ctrl hcW c
    calc U.1 * (rOut.basisOutcomeProjector o' * rAddr.basisOutcomeProjector idx *
          (QRegister.singleton ctrl).basisOutcomeProjector c)
        = (U.1 * rOut.basisOutcomeProjector o') * rAddr.basisOutcomeProjector idx *
          (QRegister.singleton ctrl).basisOutcomeProjector c := by simp only [Matrix.mul_assoc]
      _ = rOut.basisOutcomeProjector o' * (U.1 * rAddr.basisOutcomeProjector idx) *
          (QRegister.singleton ctrl).basisOutcomeProjector c :=
            by rw [h1]; simp only [Matrix.mul_assoc]
      _ = rOut.basisOutcomeProjector o' * rAddr.basisOutcomeProjector idx *
          (U.1 * (QRegister.singleton ctrl).basisOutcomeProjector c) :=
            by rw [h2]; simp only [Matrix.mul_assoc]
      _ = rOut.basisOutcomeProjector o' * rAddr.basisOutcomeProjector idx *
          (QRegister.singleton ctrl).basisOutcomeProjector c * U.1 :=
            by rw [h3]; simp only [Matrix.mul_assoc]
  have hX_P_eq (h0_cond : 0 = localIdx rOut β) :
      rOut.basisOutcomeProjector 0 * X.1 * P_all = X.1 * P_all := by
    apply matrix_ext_ket; intro γ
    simp only [← Matrix.mulVec_mulVec, P_all]
    rw [ket_reg_projector, localIdx_singleton]
    by_cases hcγ : c = bitFin2 (γ ctrl)
    · rw [ite_eq_left hcγ, ket_reg_projector]
      by_cases haγ : idx = localIdx rAddr γ
      · rw [ite_eq_left haγ, ket_reg_projector]
        by_cases hoγ : o' = localIdx rOut γ
        · rw [ite_eq_left hoγ]
          dsimp only [X, xorLoadUnitary]
          rw [involUnitary_mulVec_ket, ket_reg_projector]
          have hf_eq : f_out γ = f_out β := by
            have hce : γ ctrl = β ctrl := ZMod.val_injective 2 (congrArg Fin.val hcγ).symm
            have hae : regNat rAddr γ = regNat rAddr β := congrArg Fin.val haγ.symm
            simp only [f_out, hce, hae]
          have hloc0 : localIdx rOut (xorLoadFn rOut f_out γ) = 0 := by
            apply (basisBits w).injective; rw [localIdx, Equiv.apply_symm_apply]; funext i
            rw [xorLoadFn_apply_reg, hf_eq]
            have hγi : γ (rOut i) = β' (rOut i) := by
              have h := congrFun (congrArg (basisBits w) hoγ) i
              simpa [o', localIdx] using h.symm
            have hβi : β (rOut i) = 0 := by
              have h := congrFun (congrArg (basisBits w) h0_cond) i
              simp only [localIdx, Equiv.apply_symm_apply] at h
              rw [← h, basisBits_eq_testBit]; simp
            rw [hγi,
              show β' (rOut i) = β (rOut i) + f_out β i from xorLoadFn_apply_reg rOut f_out β i,
              hβi, zero_add, CharTwo.add_self_eq_zero]
            simp [basisBits_eq_testBit]
          simp [hloc0]
        · rw [ite_eq_right hoγ, Matrix.mulVec_zero, Matrix.mulVec_zero]
      · rw [ite_eq_right haγ, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero]
    · rw [ite_eq_right hcγ, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero,
        Matrix.mulVec_zero]
  have hX_P_ne (h0_cond : ¬ 0 = localIdx rOut β) :
      rOut.basisOutcomeProjector 0 * X.1 * P_all = 0 := by
    apply matrix_ext_ket; intro γ
    simp only [← Matrix.mulVec_mulVec, Matrix.zero_mulVec, P_all]
    rw [ket_reg_projector, localIdx_singleton]
    by_cases hcγ : c = bitFin2 (γ ctrl)
    · rw [ite_eq_left hcγ, ket_reg_projector]
      by_cases haγ : idx = localIdx rAddr γ
      · rw [ite_eq_left haγ, ket_reg_projector]
        by_cases hoγ : o' = localIdx rOut γ
        · rw [ite_eq_left hoγ]
          dsimp only [X, xorLoadUnitary]
          rw [involUnitary_mulVec_ket, ket_reg_projector]
          have hf_eq : f_out γ = f_out β := by
            have hce : γ ctrl = β ctrl := ZMod.val_injective 2 (congrArg Fin.val hcγ).symm
            have hae : regNat rAddr γ = regNat rAddr β := congrArg Fin.val haγ.symm
            simp only [f_out, hce, hae]
          have hloc_eq : localIdx rOut (xorLoadFn rOut f_out γ) = localIdx rOut β := by
            apply (basisBits w).injective; rw [localIdx, Equiv.apply_symm_apply]; funext i
            rw [xorLoadFn_apply_reg, hf_eq]
            have hγi : γ (rOut i) = β' (rOut i) := by
              have h := congrFun (congrArg (basisBits w) hoγ) i
              simpa [o', localIdx] using h.symm
            rw [hγi,
              show β' (rOut i) = β (rOut i) + f_out β i from xorLoadFn_apply_reg rOut f_out β i,
              add_assoc, CharTwo.add_self_eq_zero, add_zero]
            simp [localIdx]
          rw [hloc_eq, ite_eq_right h0_cond]
        · rw [ite_eq_right hoγ, Matrix.mulVec_zero, Matrix.mulVec_zero]
      · rw [ite_eq_right haγ, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero]
    · rw [ite_eq_right hcγ, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero,
        Matrix.mulVec_zero]
  have hPU : P_all *ᵥ (U.1 *ᵥ ket β') = U.1 *ᵥ ket β' := by
    rw [Matrix.mulVec_mulVec, ← hU_comm_P, ← Matrix.mulVec_mulVec, hP_β']
  rw [ket_reg_projector]
  by_cases h0 : 0 = localIdx rOut β
  · rw [ite_eq_left h0]
    have hXβ : X.1 *ᵥ ket β = ket β' := by
      dsimp only [X, xorLoadUnitary]; rw [involUnitary_mulVec_ket]
    rw [hXβ]
    calc X.1 *ᵥ U.1 *ᵥ ket β'
        = (X.1 * P_all) *ᵥ (U.1 *ᵥ ket β') := by
            rw [← Matrix.mulVec_mulVec, hPU]
      _ = (rOut.basisOutcomeProjector 0 * X.1 * P_all) *ᵥ (U.1 *ᵥ ket β') := by rw [hX_P_eq h0]
      _ = rOut.basisOutcomeProjector 0 *ᵥ X.1 *ᵥ (P_all *ᵥ (U.1 *ᵥ ket β')) := by
            simp only [Matrix.mul_assoc, ← Matrix.mulVec_mulVec]
      _ = rOut.basisOutcomeProjector 0 *ᵥ X.1 *ᵥ U.1 *ᵥ ket β' := by rw [hPU]
  · rw [ite_eq_right h0, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero]
    have hXβ : X.1 *ᵥ ket β = ket β' := by
      dsimp only [X, xorLoadUnitary]; rw [involUnitary_mulVec_ket]
    rw [hXβ]
    symm
    calc rOut.basisOutcomeProjector 0 *ᵥ X.1 *ᵥ U.1 *ᵥ ket β'
        = rOut.basisOutcomeProjector 0 *ᵥ X.1 *ᵥ (P_all *ᵥ (U.1 *ᵥ ket β')) := by rw [hPU]
      _ = (rOut.basisOutcomeProjector 0 * X.1 * P_all) *ᵥ (U.1 *ᵥ ket β') := by
            simp only [Matrix.mul_assoc, ← Matrix.mulVec_mulVec]
      _ = 0 := by rw [hX_P_ne h0, Matrix.zero_mulVec]

/-- Combined Clean-Ancilla + Catalytic + Wire-Preservation Simulation (`CleanCatSim`):
composes multiplicatively, allows congruence on `P₀(rScr)`, expands scratch freely outside `W`,
and bridges directly to `RealizesCatalyticSubroutine`. -/
def CleanCatSim [DecidableEq Var] (v : Var) {m b_cat : ℕ}
    (rScr : QRegister m n) (rCat : QRegister b_cat n) (W : Finset (Wire n))
    (U_eff : Unitary (2 ^ n)) (P : DynamicCircuit Var n) : Prop :=
  U_eff.1 * rScr.basisOutcomeProjector 0 = rScr.basisOutcomeProjector 0 * U_eff.1 ∧
  U_eff.1 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 * U_eff.1 ∧
  ∃ U_full : Unitary (2 ^ n),
    CleanSim v rScr U_full P ∧
    PreservesOutside W U_full ∧
    ∀ (V : Unitary (2 ^ b_cat)),
      (∀ i, V.1 i 0 =
        (√(2 ^ b_cat) : ℂ)⁻¹ * Complex.exp (-(2 * π * Complex.I * i.val) / 2 ^ b_cat)) →
      U_full.1 * (rCat.embedUnitary V).1 * (rScr.basisOutcomeProjector 0 *
        rCat.basisOutcomeProjector 0) =
        (rCat.embedUnitary V).1 * U_eff.1 * (rScr.basisOutcomeProjector 0 *
          rCat.basisOutcomeProjector 0)

theorem CleanCatSim.of_cleanSim_catEquiv [DecidableEq Var] (v : Var) {m b_cat : ℕ}
    (rScr : QRegister m n) (rCat : QRegister b_cat n) (W : Finset (Wire n))
    {U_full U_eff : Unitary (2 ^ n)} {P : DynamicCircuit Var n}
    (hsim : CleanSim v rScr U_full P)
    (hcat : CatEquiv rCat U_full U_eff)
    (hpres : PreservesOutside W U_full)
    (hcomm_scr : U_eff.1 * rScr.basisOutcomeProjector 0 = rScr.basisOutcomeProjector 0 * U_eff.1) :
    CleanCatSim v rScr rCat W U_eff P := by
  refine ⟨hcomm_scr, hcat.1, U_full, hsim, hpres, fun V hV ↦ ?_⟩
  calc U_full.1 * (rCat.embedUnitary V).1 * (rScr.basisOutcomeProjector 0 *
    rCat.basisOutcomeProjector 0)
      = U_full.1 * (rCat.embedUnitary V).1 * (rCat.basisOutcomeProjector 0 *
        rScr.basisOutcomeProjector 0) := by
          rw [basisOutcomeProjector_comm rScr rCat]
    _ = (U_full.1 * (rCat.embedUnitary V).1 * rCat.basisOutcomeProjector 0) *
      rScr.basisOutcomeProjector 0 := by
          rw [← Matrix.mul_assoc]
    _ = ((rCat.embedUnitary V).1 * U_eff.1 * rCat.basisOutcomeProjector 0) *
      rScr.basisOutcomeProjector 0 := by
          rw [hcat.2 V hV]
    _ = (rCat.embedUnitary V).1 * U_eff.1 * (rScr.basisOutcomeProjector 0 *
      rCat.basisOutcomeProjector 0) := by
          rw [Matrix.mul_assoc, basisOutcomeProjector_comm rCat rScr]

theorem CleanCatSim.identity [DecidableEq Var] (v : Var) {m b_cat : ℕ}
    (rScr : QRegister m n) (rCat : QRegister b_cat n) (W : Finset (Wire n)) :
    CleanCatSim v rScr rCat W 1 .identity :=
  CleanCatSim.of_cleanSim_catEquiv v rScr rCat W (CleanSim.identity v rScr) (CatEquiv.one rCat)
    (PreservesOutside.one W) (by simp)

theorem CleanCatSim.of_circuit_disjoint [DecidableEq Var] (v : Var) {m b_cat : ℕ}
    (rScr : QRegister m n) (rCat : QRegister b_cat n) (W : Finset (Wire n))
    (C : Circuit n) (hscr : Disjoint C.support rScr.image)
    (hcat : ∀ q ∈ C.support, q ∉ rCat.image) (hW : C.support ⊆ W) :
    CleanCatSim v rScr rCat W C.eval (.circuit C) :=
  CleanCatSim.of_cleanSim_catEquiv v rScr rCat W
    (CleanSim.of_circuit_disjoint v rScr C hscr)
    (CatEquiv.of_circuit_disjoint rCat C hcat)
    ((PreservesOutside.of_circuit C).mono hW)
    (circuit_comm_projector_of_disjoint C rScr hscr)

theorem CleanCatSim.mono [DecidableEq Var] {v : Var} {m b_cat : ℕ}
    {rScr : QRegister m n} {rCat : QRegister b_cat n} {W₁ W₂ : Finset (Wire n)}
    {U_eff : Unitary (2 ^ n)} {P : DynamicCircuit Var n}
    (hsub : W₁ ⊆ W₂) (h : CleanCatSim v rScr rCat W₁ U_eff P) :
    CleanCatSim v rScr rCat W₂ U_eff P := by
  rcases h with ⟨hc1, hc2, U_full, hsim, hpres, hcat⟩
  exact ⟨hc1, hc2, U_full, hsim, hpres.mono hsub, hcat⟩

theorem CleanCatSim.congr [DecidableEq Var] {v : Var} {m b_cat : ℕ}
    {rScr : QRegister m n} {rCat : QRegister b_cat n} {W : Finset (Wire n)}
    {E₁ E₂ : Unitary (2 ^ n)} {P : DynamicCircuit Var n}
    (h : CleanCatSim v rScr rCat W E₁ P)
    (hc1 : E₂.1 * rScr.basisOutcomeProjector 0 = rScr.basisOutcomeProjector 0 * E₂.1)
    (hc2 : E₂.1 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 * E₂.1)
    (heq : E₁.1 * rScr.basisOutcomeProjector 0 = E₂.1 * rScr.basisOutcomeProjector 0) :
    CleanCatSim v rScr rCat W E₂ P := by
  rcases h with ⟨_, _, U_full, hsim, hpres, hcat⟩
  refine ⟨hc1, hc2, U_full, hsim, hpres, fun V hV ↦ ?_⟩
  rw [hcat V hV]
  calc (rCat.embedUnitary V).1 * E₁.1 * (rScr.basisOutcomeProjector 0 *
    rCat.basisOutcomeProjector 0)
      = (rCat.embedUnitary V).1 * (E₁.1 * rScr.basisOutcomeProjector 0) *
        rCat.basisOutcomeProjector 0 := by
          simp only [Matrix.mul_assoc]
    _ = (rCat.embedUnitary V).1 * (E₂.1 * rScr.basisOutcomeProjector 0) *
      rCat.basisOutcomeProjector 0 := by
          rw [heq]
    _ = (rCat.embedUnitary V).1 * E₂.1 * (rScr.basisOutcomeProjector 0 *
      rCat.basisOutcomeProjector 0) := by
          simp only [Matrix.mul_assoc]

theorem CleanCatSim.seq [DecidableEq Var] {v : Var} {m b_cat : ℕ}
    {rScr : QRegister m n} {rCat : QRegister b_cat n} {W : Finset (Wire n)}
    (_hsc : rScr.DisjointWires rCat)
    {E₁ E₂ : Unitary (2 ^ n)} {P₁ P₂ : DynamicCircuit Var n}
    (h₁ : CleanCatSim v rScr rCat W E₁ P₁) (h₂ : CleanCatSim v rScr rCat W E₂ P₂) :
    CleanCatSim v rScr rCat W (E₂ * E₁) (.seq P₁ P₂) := by
  rcases h₁ with ⟨h1s, h1c, U₁, hsim₁, hpres₁, hcat₁⟩
  rcases h₂ with ⟨h2s, h2c, U₂, hsim₂, hpres₂, hcat₂⟩
  have hP_scr2 :
    rScr.basisOutcomeProjector 0 * rScr.basisOutcomeProjector 0 = rScr.basisOutcomeProjector 0 := by
    apply matrix_ext_ket; intro β; simp only [← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases h : ∀ i, β (rScr i) = 0 <;> simp [h, ket_reg_projector_zero]
  have hP_cat2 :
    rCat.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 := by
    apply matrix_ext_ket; intro β; simp only [← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases h : ∀ i, β (rCat i) = 0 <;> simp [h, ket_reg_projector_zero]
  let P_all := rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0
  have hP_all2 : P_all * P_all = P_all := by
    dsimp only [P_all]
    calc rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0 *
          (rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0)
        = (rScr.basisOutcomeProjector 0 * rScr.basisOutcomeProjector 0) *
          (rCat.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0) := by
            simp only [Matrix.mul_assoc]
            rw [← Matrix.mul_assoc (rCat.basisOutcomeProjector 0),
              basisOutcomeProjector_comm rCat rScr]; simp only [Matrix.mul_assoc]
      _ = P_all := by rw [hP_scr2, hP_cat2]
  have hE1_comm : E₁.1 * P_all = P_all * E₁.1 := by
    dsimp only [P_all]; rw [← Matrix.mul_assoc, h1s, Matrix.mul_assoc, h1c, ← Matrix.mul_assoc]
  refine ⟨?_, ?_, U₂ * U₁, hsim₁.seq hsim₂, hpres₁.mul hpres₂, fun V hV ↦ ?_⟩
  · simp only [Submonoid.coe_mul, Matrix.mul_assoc];
    rw [h1s, ← Matrix.mul_assoc E₂.1, h2s, Matrix.mul_assoc]
  · simp only [Submonoid.coe_mul, Matrix.mul_assoc];
    rw [h1c, ← Matrix.mul_assoc E₂.1, h2c, Matrix.mul_assoc]
  · simp only [Submonoid.coe_mul]
    calc U₂.1 * U₁.1 * (rCat.embedUnitary V).1 * P_all
        = U₂.1 * (U₁.1 * (rCat.embedUnitary V).1 * P_all) := by simp only [Matrix.mul_assoc]
      _ = U₂.1 * ((rCat.embedUnitary V).1 * E₁.1 * P_all) := by rw [hcat₁ V hV]
      _ = (U₂.1 * (rCat.embedUnitary V).1 * P_all) * E₁.1 * P_all := by
            have h1 : E₁.1 * P_all = P_all * E₁.1 * P_all :=
              by rw [← hE1_comm, Matrix.mul_assoc, hP_all2]
            calc U₂.1 * ((rCat.embedUnitary V).1 * E₁.1 * P_all)
                = U₂.1 * ((rCat.embedUnitary V).1 * (P_all * E₁.1 * P_all)) := by
                    rw [Matrix.mul_assoc (rCat.embedUnitary V).1, h1]
              _ = _ := by simp only [Matrix.mul_assoc]
      _ = ((rCat.embedUnitary V).1 * E₂.1 * P_all) * E₁.1 * P_all := by rw [hcat₂ V hV]
      _ = (rCat.embedUnitary V).1 * (E₂.1 * E₁.1) * P_all := by
            calc (rCat.embedUnitary V).1 * E₂.1 * P_all * E₁.1 * P_all
                = (rCat.embedUnitary V).1 * E₂.1 * (P_all * E₁.1) * P_all :=
                  by simp only [Matrix.mul_assoc]
              _ = (rCat.embedUnitary V).1 * E₂.1 * (E₁.1 * P_all) * P_all := by rw [hE1_comm]
              _ = (rCat.embedUnitary V).1 * (E₂.1 * E₁.1) * (P_all * P_all) :=
                by simp only [Matrix.mul_assoc]
              _ = _ := by rw [hP_all2]

/-- Expand clean scratch from `rSub` to any superset `rBig` whose new wires lie outside `W`. -/
theorem CleanCatSim.expand_scr [DecidableEq Var] {v : Var} {k m b_cat : ℕ}
    {rSub : QRegister k n} {rBig : QRegister m n} {rCat : QRegister b_cat n} {W : Finset (Wire n)}
    {U_eff : Unitary (2 ^ n)} {P : DynamicCircuit Var n}
    (hsub : rSub.image ⊆ rBig.image)
    (hnew : ∀ q ∈ rBig.image, q ∉ rSub.image → q ∉ W)
    (hcomm_eff : U_eff.1 * rBig.basisOutcomeProjector 0 = rBig.basisOutcomeProjector 0 * U_eff.1)
    (h : CleanCatSim v rSub rCat W U_eff P) :
    CleanCatSim v rBig rCat W U_eff P := by
  rcases h with ⟨_, hcat_comm, U_full, hsim, hpres, hcat⟩
  have hP_sub_big : rSub.basisOutcomeProjector 0 * rBig.basisOutcomeProjector 0 =
      rBig.basisOutcomeProjector 0 := by
    apply matrix_ext_ket; intro β
    rw [← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases hbig : ∀ i, β (rBig i) = 0
    · rw [ite_eq_left hbig, ket_reg_projector_zero]
      have hsub0 : ∀ j, β (rSub j) = 0 := fun j ↦ by
        have hm : rSub j ∈ rBig.image := hsub ((QRegister.mem_image _ _).mpr ⟨j, rfl⟩)
        rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; rw [← hi]; exact hbig i
      simp [hsub0]
    · rw [ite_eq_right hbig, Matrix.mulVec_zero]
  -- Prove U_full commutes with P₀(rBig) by splitting rBig wires into rSub and (rBig \ rSub)!
  have hcomm_big :
    U_full.1 * rBig.basisOutcomeProjector 0 = rBig.basisOutcomeProjector 0 * U_full.1 := by
    -- Express P₀(rBig) = P₀(rSub) * ∏_{q ∈ rBig \ rSub} P₀(q)
    let S := rBig.image.filter (fun q ↦ q ∉ rSub.image)
    have hprod_comm : ∀ (T : Finset (Wire n)), (∀ q ∈ T, q ∉ W) →
        U_full.1 * (T.toList.map (fun q ↦ (QRegister.singleton q).basisOutcomeProjector 0)).prod =
        (T.toList.map (fun q ↦ (QRegister.singleton q).basisOutcomeProjector 0)).prod * U_full.1 :=
          by
      intro T hT
      have hlist : ∀ (L : List (Wire n)), (∀ q ∈ L, q ∉ W) →
          U_full.1 * (L.map (fun q ↦ (QRegister.singleton q).basisOutcomeProjector 0)).prod =
          (L.map (fun q ↦ (QRegister.singleton q).basisOutcomeProjector 0)).prod * U_full.1 := by
        intro L
        induction L with
        | nil => intro _; simp
        | cons a as ih =>
            intro hL
            simp only [List.map_cons, List.prod_cons]
            rw [← Matrix.mul_assoc, hpres a (hL a (by simp)) 0, Matrix.mul_assoc,
              ih (fun q hq ↦ hL q (by simp [hq])), ← Matrix.mul_assoc]
      exact hlist T.toList (fun q hq ↦ hT q (Finset.mem_toList.mp hq))
    have hP_eq : rBig.basisOutcomeProjector 0 =
        rSub.basisOutcomeProjector 0 *
          (S.toList.map (fun q ↦ (QRegister.singleton q).basisOutcomeProjector 0)).prod := by
      have hL_ket : ∀ (L : List (Wire n)) (β : BitAssignment n),
          (L.map (fun q ↦ (QRegister.singleton q).basisOutcomeProjector 0)).prod *ᵥ ket β =
            if ∀ q ∈ L, β q = 0 then ket β else 0 := by
        intro L; induction L with
        | nil => intro β; simp
        | cons a as ih =>
            intro β
            simp only [List.map_cons, List.prod_cons, ← Matrix.mulVec_mulVec, ih]
            by_cases has : ∀ q ∈ as, β q = 0
            · rw [ite_eq_left has, ket_singleton_projector, Fin.val_zero, Nat.cast_zero]
              by_cases ha : β a = 0
              · rw [ite_eq_left ha,
                  ite_eq_left (fun q hq ↦ (List.mem_cons.mp hq).elim (fun h ↦ h ▸ ha) (has q))]
              · rw [ite_eq_right ha, ite_eq_right (fun h ↦ ha (h a (by simp)))]
            · rw [ite_eq_right has, Matrix.mulVec_zero,
                ite_eq_right (fun h ↦ has (fun q hq ↦ h q (by simp [hq])))]
      apply matrix_ext_ket; intro β
      rw [← Matrix.mulVec_mulVec, ket_reg_projector_zero, hL_ket]
      by_cases hS : ∀ q ∈ S.toList, β q = 0
      · rw [ite_eq_left hS, ket_reg_projector_zero]
        by_cases hsub0 : ∀ j, β (rSub j) = 0
        · rw [ite_eq_left hsub0, ite_eq_left]
          intro i
          by_cases hm : rBig i ∈ rSub.image
          · rw [QRegister.mem_image] at hm; rcases hm with ⟨j, hj⟩; rw [← hj]; exact hsub0 j
          · exact hS (rBig i) (Finset.mem_toList.mpr (Finset.mem_filter.mpr
              ⟨(QRegister.mem_image _ _).mpr ⟨i, rfl⟩, hm⟩))
        · rw [ite_eq_right hsub0, ite_eq_right]
          intro hbig; apply hsub0; intro j
          have hm : rSub j ∈ rBig.image := hsub ((QRegister.mem_image _ _).mpr ⟨j, rfl⟩)
          rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; rw [← hi]; exact hbig i
      · rw [ite_eq_right hS, Matrix.mulVec_zero, ite_eq_right]
        intro hbig; apply hS; intro q hq
        have hf := Finset.mem_filter.mp (Finset.mem_toList.mp hq)
        rw [QRegister.mem_image] at hf; rcases hf.1 with ⟨i, rfl⟩; exact hbig i
    rw [hP_eq, ← Matrix.mul_assoc, hsim.1, Matrix.mul_assoc,
      hprod_comm S (fun q hq ↦ by have hf := Finset.mem_filter.mp hq; exact hnew q hf.1 hf.2),
      ← Matrix.mul_assoc]
  refine ⟨hcomm_eff, hcat_comm, U_full, hsim.expand_anc hsub hcomm_big, hpres, fun V hV ↦ ?_⟩
  calc U_full.1 * (rCat.embedUnitary V).1 * (rBig.basisOutcomeProjector 0 *
    rCat.basisOutcomeProjector 0)
      = U_full.1 * (rCat.embedUnitary V).1 * ((rSub.basisOutcomeProjector 0 *
        rBig.basisOutcomeProjector 0) * rCat.basisOutcomeProjector 0) := by
          rw [hP_sub_big]
    _ = (U_full.1 * (rCat.embedUnitary V).1 * (rSub.basisOutcomeProjector 0 *
      rCat.basisOutcomeProjector 0)) *
          rBig.basisOutcomeProjector 0 := by
          rw [Matrix.mul_assoc (rSub.basisOutcomeProjector 0), basisOutcomeProjector_comm rBig rCat,
            ← Matrix.mul_assoc (rSub.basisOutcomeProjector 0), ← Matrix.mul_assoc]
    _ = ((rCat.embedUnitary V).1 * U_eff.1 * (rSub.basisOutcomeProjector 0 *
      rCat.basisOutcomeProjector 0)) *
          rBig.basisOutcomeProjector 0 := by rw [hcat V hV]
    _ = (rCat.embedUnitary V).1 * U_eff.1 * (rBig.basisOutcomeProjector 0 *
      rCat.basisOutcomeProjector 0) := by
          rw [Matrix.mul_assoc, Matrix.mul_assoc (rSub.basisOutcomeProjector 0),
            basisOutcomeProjector_comm rCat rBig, ← Matrix.mul_assoc (rSub.basisOutcomeProjector 0),
            hP_sub_big, basisOutcomeProjector_comm rBig rCat]

theorem CleanCatSim.toRealizesCatalyticSubroutine [DecidableEq Var] {k m b_cat : ℕ} (v : Var)
    (rTarget : QRegister k n) (rScratch : QRegister m n) (rCat : QRegister b_cat n)
    (W : Finset (Wire n))
    (hsc : rScratch.DisjointWires rCat)
    (hdisj : rTarget.DisjointWires (rScratch.concat rCat hsc))
    (U_target : Unitary (2 ^ k)) (P : DynamicCircuit Var n)
    (h : CleanCatSim v rScratch rCat W (rTarget.embedUnitary U_target) P) :
    ∀ (V : Unitary (2 ^ b_cat)),
      (∀ i, V.1 i 0 =
        (√(2 ^ b_cat) : ℂ)⁻¹ * Complex.exp (-(2 * π * Complex.I * i.val) / 2 ^ b_cat)) →
      RealizesCleanSubroutine rTarget (rScratch.concat rCat hsc) hdisj U_target
        (.qSeq (.qAssign (rCat.embedUnitary V))
          (.qSeq P.compile (.qAssign (rCat.embedUnitary V⁻¹)))) := by
  rcases h with ⟨_, _, U_full, hsim, _, hcat⟩
  apply CleanSim.toRealizesCatalyticSubroutine v rTarget rScratch rCat hsc hdisj U_target U_full P
    hsim
  intro V hV
  have hP_all : (rScratch.concat rCat hsc).basisOutcomeProjector 0 =
      rScratch.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0 :=
    basisOutcomeProjector_concat rScratch rCat hsc
  have hWinv_W : (rCat.embedUnitary V⁻¹).1 * (rCat.embedUnitary V).1 = 1 := by
    have h1 : rCat.embedUnitary V⁻¹ * rCat.embedUnitary V = 1 :=
      by rw [rCat.embedUnitary_inv, inv_mul_cancel]
    exact congrArg Subtype.val h1
  calc (rCat.embedUnitary V⁻¹).1 * U_full.1 * (rCat.embedUnitary V).1 *
        (rScratch.concat rCat hsc).basisOutcomeProjector 0
      = (rCat.embedUnitary V⁻¹).1 *
          (U_full.1 * (rCat.embedUnitary V).1 * (rScratch.basisOutcomeProjector 0 *
            rCat.basisOutcomeProjector 0)) := by
          rw [hP_all]; simp only [Matrix.mul_assoc]
    _ = (rCat.embedUnitary V⁻¹).1 *
          ((rCat.embedUnitary V).1 * (rTarget.embedUnitary U_target).1 *
            (rScratch.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0)) := by rw [hcat V hV]
    _ = (rTarget.embedUnitary U_target).1 * (rScratch.concat rCat hsc).basisOutcomeProjector 0 := by
          rw [hP_all]; simp only [← Matrix.mul_assoc, hWinv_W, Matrix.one_mul]

/-- Action of `ctrlGivensSweepFwd` when `rAngAll` holds `givensAngleBits N beth k`! -/
theorem ctrlGivensSweepFwd_mulVec_ket_of_load {N b' : ℕ}
    (rSys : QRegister (2 * N) n) (rAngAll : QRegister ((N - 1) * b') n)
    (hsa : rSys.DisjointWires rAngAll)
    (k : Fin N → ℤ) (β : BitAssignment n)
    (hload : ∀ pos : Fin ((N - 1) * b'), β (rAngAll pos) = givensAngleBits N (b' + 1) k pos) :
    have hba : (sysBlock0 rSys).DisjointWires rAngAll := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsa.apply_not_mem_left j (sysBlock0_image_subset rSys ((QRegister.mem_image _ _).mpr ⟨i,
        heq⟩))
    ∀ (m : ℕ) (hm : m ≤ N),
      (ctrlGivensSweepFwd (sysBlock0 rSys) rAngAll hba m hm).1 *ᵥ ket β =
        (rSys.embedUnitary (givensSweepUnitary (b' + 1) k 0 m hm)).1 *ᵥ ket β := by
  intro hba m
  induction m generalizing β with
  | zero => intro _; simp [ctrlGivensSweepFwd, givensSweepUnitary]
  | succ m ih =>
      cases m with
      | zero => intro _; simp [ctrlGivensSweepFwd, givensSweepUnitary]
      | succ m =>
          intro hm
          simp only [ctrlGivensSweepFwd, givensSweepUnitary, QRegister.embedUnitary_mul,
            Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
          rw [ih β hload (by omega), QRegister.embedUnitary_val, embedMatrix_mulVec_ket,
            Matrix.mulVec_sum, Matrix.mulVec_sum]
          refine Finset.sum_congr rfl fun l _ ↦ ?_
          rw [Matrix.mulVec_smul, Matrix.mulVec_smul]; congr 1
          set γ := writeReg β rSys (basisBits (2 * N) l)
          have hγ_load : ∀ pos, γ (rAngAll pos) = givensAngleBits N (b' + 1) k pos := fun pos ↦ by
            dsimp only [γ]
            rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hsa.ne j pos hj), hload pos]
          have hreg : regNat (angleSlice N b' rAngAll m (by omega)) γ =
              (k ⟨m, by omega⟩ % ((2 ^ b' : ℕ) : ℤ)).toNat :=
            regNat_angleSlice_of_givensAngleBits (N := N) (beth := b' + 1) (by omega)
              rAngAll k γ hγ_load m (by omega)
          rw [ctrlGivensUnitary_mulVec_ket, hreg]
          simp only [Bool.false_eq_true, ↓reduceIte]
          rw [givens2QUnitary_mod_eq _ _ _ (k ⟨m, by omega⟩) 1 (Or.inl rfl), one_mul]
          have hemb : givens2QUnitary (sysBlock0 rSys ⟨m, by omega⟩) (sysBlock0 rSys ⟨m + 1,
            by omega⟩)
              (by
                intro heq
                have :=
                  congrArg Fin.val ((sysBlock0 rSys).wires.injective heq); dsimp at this; omega)
              (2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ (b' + 1))) =
            rSys.embedUnitary (givens2QUnitary ⟨(0 : Fin 2).val * N + m, spinBlock_lt 0 (by omega)⟩
              ⟨(0 : Fin 2).val * N + (m + 1), spinBlock_lt 0 (by omega)⟩
              (by intro heq; have := congrArg Fin.val heq; dsimp at this; omega)
              (2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ (b' + 1)))) := by
            rw [embedUnitary_givens2QUnitary]
            have h0 : sysBlock0 rSys ⟨m, by omega⟩ = rSys ⟨(0 : Fin 2).val * N + m,
              spinBlock_lt 0 (by omega)⟩ := by
              change rSys ⟨m, by omega⟩ = rSys ⟨(0 : Fin 2).val * N + m, spinBlock_lt 0 (by omega)⟩
              congr 1; ext; simp
            have h1 : sysBlock0 rSys ⟨m + 1, by omega⟩ = rSys ⟨(0 : Fin 2).val * N + (m + 1),
              spinBlock_lt 0 (by omega)⟩ := by
              change rSys ⟨m + 1, by omega⟩ = rSys ⟨(0 : Fin 2).val * N + (m + 1),
                spinBlock_lt 0 (by omega)⟩
              congr 1; ext; simp
            simp only [h0, h1]
          rw [hemb]

/-- Action of `ctrlGivensSweepInv` when `rAngAll` holds `givensAngleBits N beth k`! -/
theorem ctrlGivensSweepInv_mulVec_ket_of_load {N b' : ℕ}
    (rSys : QRegister (2 * N) n) (rAngAll : QRegister ((N - 1) * b') n)
    (hsa : rSys.DisjointWires rAngAll)
    (k : Fin N → ℤ) (β : BitAssignment n)
    (hload : ∀ pos : Fin ((N - 1) * b'), β (rAngAll pos) = givensAngleBits N (b' + 1) k pos) :
    have hba : (sysBlock0 rSys).DisjointWires rAngAll := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsa.apply_not_mem_left j (sysBlock0_image_subset rSys ((QRegister.mem_image _ _).mpr ⟨i,
        heq⟩))
    ∀ (m : ℕ) (hm : m ≤ N),
      (ctrlGivensSweepInv (sysBlock0 rSys) rAngAll hba m hm).1 *ᵥ ket β =
        (rSys.embedUnitary (givensSweepUnitary (b' + 1) k 0 m hm)⁻¹).1 *ᵥ ket β := by
  intro hba m
  induction m generalizing β with
  | zero => intro _; simp [ctrlGivensSweepInv, givensSweepUnitary]
  | succ m ih =>
      cases m with
      | zero => intro _; simp [ctrlGivensSweepInv, givensSweepUnitary]
      | succ m =>
          intro hm
          simp only [ctrlGivensSweepInv, givensSweepUnitary, _root_.mul_inv_rev,
            QRegister.embedUnitary_mul,
            Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
          have hreg : regNat (angleSlice N b' rAngAll m (by omega)) β =
              (k ⟨m, by omega⟩ % ((2 ^ b' : ℕ) : ℤ)).toNat :=
            regNat_angleSlice_of_givensAngleBits (N := N) (beth := b' + 1) (by omega)
              rAngAll k β hload m (by omega)
          rw [ctrlGivensUnitary_mulVec_ket, hreg]
          simp only [↓reduceIte]
          rw [givens2QUnitary_mod_eq _ _ _ (k ⟨m, by omega⟩) (-1) (Or.inr rfl)]
          have hneg_arg : (-1 : ℝ) * 2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ (b' + 1)) =
              -(2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ (b' + 1))) := by ring
          rw [hneg_arg, givens2QUnitary_neg_eq_inv]
          have hemb : (givens2QUnitary (sysBlock0 rSys ⟨m, by omega⟩) (sysBlock0 rSys ⟨m + 1,
            by omega⟩)
              (by
                intro heq
                have :=
                  congrArg Fin.val ((sysBlock0 rSys).wires.injective heq); dsimp at this; omega)
              (2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ (b' + 1))))⁻¹ =
            rSys.embedUnitary (givens2QUnitary ⟨(0 : Fin 2).val * N + m, spinBlock_lt 0 (by omega)⟩
              ⟨(0 : Fin 2).val * N + (m + 1), spinBlock_lt 0 (by omega)⟩
              (by intro heq; have := congrArg Fin.val heq; dsimp at this; omega)
              (2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ (b' + 1))))⁻¹ := by
            rw [QRegister.embedUnitary_inv, embedUnitary_givens2QUnitary]
            have h0 : sysBlock0 rSys ⟨m, by omega⟩ = rSys ⟨(0 : Fin 2).val * N + m,
              spinBlock_lt 0 (by omega)⟩ := by
              change rSys ⟨m, by omega⟩ = rSys ⟨(0 : Fin 2).val * N + m, spinBlock_lt 0 (by omega)⟩
              congr 1; ext; simp
            have h1 : sysBlock0 rSys ⟨m + 1, by omega⟩ = rSys ⟨(0 : Fin 2).val * N + (m + 1),
              spinBlock_lt 0 (by omega)⟩ := by
              change rSys ⟨m + 1, by omega⟩ = rSys ⟨(0 : Fin 2).val * N + (m + 1),
                spinBlock_lt 0 (by omega)⟩
              congr 1; ext; simp
            simp only [h0, h1]
          rw [hemb]
          set G_loc : Unitary (2 ^ (2 * N)) :=
            (givens2QUnitary ⟨(0 : Fin 2).val * N + m, spinBlock_lt 0 (by omega)⟩
              ⟨(0 : Fin 2).val * N + (m + 1), spinBlock_lt 0 (by omega)⟩
              (by intro heq; have := congrArg Fin.val heq; dsimp at this; omega)
              (2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ (b' + 1))))⁻¹
          rw [show (rSys.embedUnitary G_loc).1 *ᵥ ket β =
                ∑ l, G_loc.1 l (localIdx rSys β) • ket (writeReg β rSys (basisBits (2 *
                  N) l)) from by
              rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]]
          rw [Matrix.mulVec_sum, Matrix.mulVec_sum]
          refine Finset.sum_congr rfl fun l _ ↦ ?_
          rw [Matrix.mulVec_smul, Matrix.mulVec_smul]; congr 1
          set γ := writeReg β rSys (basisBits (2 * N) l)
          have hγ_load : ∀ pos, γ (rAngAll pos) = givensAngleBits N (b' + 1) k pos := fun pos ↦ by
            dsimp only [γ]
            rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hsa.ne j pos hj), hload pos]
          exact ih γ hγ_load (by omega)

/-- Spin-block swap conjugates `givensSweepUnitary(σ=0) * Z_0 * givensSweepUnitary(σ=0)†`
to `givensSweepUnitary(σ=1) * Z_N * givensSweepUnitary(σ=1)†` when `β wSpin = 1`! -/
theorem cswap_sysBlocks_conj_givensSweep {N : ℕ} (hN : 0 < N) (beth : ℕ) (k : Fin N → ℤ)
    (rSys : QRegister (2 * N) n) (wSpin : Wire n) (hss : wSpin ∉ rSys.image) :
    let rB0 := sysBlock0 rSys
    let rB1 := sysBlock1 rSys
    let U_sw := cswapRegUnitary wSpin rB0 rB1
      (fun h ↦ hss (sysBlock0_image_subset rSys h))
      (fun h ↦ hss (sysBlock1_image_subset rSys h)) (sysBlock_disjoint rSys)
    let U0 : Unitary (2 ^ (2 * N)) :=
      givensSweepUnitary beth k 0 N le_rfl *
        (Circuit.Z ⟨0, by omega⟩).eval *
        (givensSweepUnitary beth k 0 N le_rfl)⁻¹
    let U1 : Unitary (2 ^ (2 * N)) :=
      givensSweepUnitary beth k 1 N le_rfl *
        (Circuit.Z ⟨N, by omega⟩).eval *
        (givensSweepUnitary beth k 1 N le_rfl)⁻¹
    ∀ β : BitAssignment n,
      (U_sw * rSys.embedUnitary U0 * U_sw).1 *ᵥ ket β =
        (rSys.embedUnitary (if β wSpin = 1 then U1 else U0)).1 *ᵥ ket β := by
  intro rB0 rB1 U_sw U0 U1 β
  -- First show U_sw conjugates every elementary gate G(0*N+p, 0*N+p+1) to G(1*N+p, 1*N+p+1) and Z_0
  -- to Z_N when wSpin = 1!
  have hfix_sw : ∀ (W : Unitary (2 ^ (2 * N))) (γ : BitAssignment n),
      (U_sw.1 *ᵥ ket γ = ket γ) →
      (rSys.embedUnitary W).1 *ᵥ ket γ = ∑ l,
        W.1 l (localIdx rSys γ) • ket (writeReg γ rSys (basisBits (2 * N) l)) := by
    intro W γ _; rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]
  by_cases hsp : β wSpin = 1
  · rw [ite_eq_left hsp]
    -- Show U_sw commutes with rSys-local swap permutation `swapHalf : Fin (2*N) ≃ Fin (2*N)`!
    let swapHalf : Equiv.Perm (BitAssignment (2 * N)) :=
      { toFun := fun α i ↦ α ⟨if i.val < N then i.val + N else i.val - N,
        by have := i.isLt; split_ifs <;> omega⟩
        invFun :=
          fun α i ↦ α ⟨if i.val < N then i.val + N else i.val - N, by have := i.isLt; split_ifs <;>
          omega⟩
        left_inv := fun α ↦ by
          funext i; dsimp only; congr 1; ext; dsimp only; have := i.isLt; split_ifs <;> omega
        right_inv := fun α ↦ by
          funext i; dsimp only; congr 1; ext; dsimp only; have := i.isLt; split_ifs <;> omega }
    let S_loc : Unitary (2 ^ (2 * N)) := permEquivUnitary swapHalf
    have hrB0_eq : ∀ j : Fin N, rB0 j = rSys ⟨j.val, by have := j.isLt; omega⟩ := fun _ ↦ rfl
    have hrB1_eq : ∀ j : Fin N, rB1 j = rSys ⟨N + j.val, by have := j.isLt; omega⟩ := fun _ ↦ rfl
    have hUsw_eq : ∀ γ : BitAssignment n, γ wSpin = 1 →
        U_sw.1 *ᵥ ket γ = (rSys.embedUnitary S_loc).1 *ᵥ ket γ := by
      intro γ hγ
      rw [show U_sw = cswapRegUnitary wSpin rB0 rB1 _ _ _ from rfl, cswapRegUnitary,
        involUnitary_mulVec_ket, QRegister.embedUnitary_val, embedMatrix_mulVec_ket]
      have hS_loc : ∀ l : Fin (2 ^ (2 * N)),
          S_loc.1 l (localIdx rSys γ) =
            if l = (basisBits (2 * N)).symm (swapHalf (basisBits (2 *
              N) (localIdx rSys γ))) then 1 else 0 := by
        intro l
        have hmv :=
          congrFun (permEquivUnitary_mulVec_ket swapHalf (basisBits (2 * N) (localIdx rSys γ))) l
        have hket_l : ket (basisBits (2 * N) (localIdx rSys γ)) =
            Pi.single (localIdx rSys γ) (1 : ℂ) := by
          unfold ket basisState; rw [Equiv.symm_apply_apply]
        have hmul :
          (S_loc.1 *ᵥ Pi.single (localIdx rSys γ) (1 : ℂ)) l = S_loc.1 l (localIdx rSys γ) := by
          simp [Matrix.mulVec, dotProduct, Pi.single_apply]
        rw [hket_l, hmul] at hmv
        simpa [ket, basisState, Pi.single_apply] using hmv
      simp_rw [hS_loc]
      rw [Finset.sum_eq_single ((basisBits (2 * N)).symm (swapHalf (basisBits (2 *
        N) (localIdx rSys γ))))]
      · simp only [↓reduceIte, one_smul]
        apply congrArg ket; funext q
        by_cases hm : q ∈ rSys.image
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
          rw [writeReg_apply_reg, Equiv.apply_symm_apply]
          dsimp only [swapHalf]
          rw [localIdx, Equiv.apply_symm_apply]
          by_cases hi : i.val < N
          · have hq0 : rSys i = rB0 ⟨i.val, hi⟩ := by rw [hrB0_eq]
            rw [hq0, cswapRegFn_apply_left _ _ _ _ hγ, hrB1_eq]
            congr 2; ext; dsimp; rw [ite_eq_left hi]; omega
          · have hq1 : rSys i = rB1 ⟨i.val - N, by have := i.isLt; omega⟩ := by
              rw [hrB1_eq]; congr 1; ext; dsimp; omega
            rw [hq1, cswapRegFn_apply_right _ _ _ (sysBlock_disjoint rSys) _ hγ, hrB0_eq]
            congr 2; ext; dsimp; rw [ite_eq_right hi]
        · have hnot0 : q ∉ rB0.image := fun h ↦ hm (sysBlock0_image_subset rSys h)
          have hnot1 : q ∉ rB1.image := fun h ↦ hm (sysBlock1_image_subset rSys h)
          rw [cswapRegFn_apply_outside _ _ _ _ _ hnot0 hnot1,
            writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i,
              hi⟩))]
      · intro l _ hl; rw [ite_eq_right hl, zero_smul]
      · intro h; exact absurd (Finset.mem_univ _) h
    -- Now check S_loc * U0 * S_loc = U1 on 2*N qubits!
    have hS_sq : S_loc * S_loc = 1 := by
      apply unitary_ext_ket; intro α
      simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
        S_loc, permEquivUnitary_mulVec_ket]
      congr 1; funext i; dsimp [swapHalf]; congr 1; ext; dsimp; have := i.isLt; split_ifs <;> omega
    have hS_Z : S_loc * (Circuit.Z (⟨0, by omega⟩ : Fin (2 * N))).eval * S_loc =
        (Circuit.Z (⟨N, by omega⟩ : Fin (2 * N))).eval := by
      apply unitary_ext_ket; intro α
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, S_loc, permEquivUnitary_mulVec_ket,
        ket_Z, Matrix.mulVec_smul]
      have hback : swapHalf (swapHalf α) = α := by
        funext i; dsimp [swapHalf]; congr 1; ext; dsimp; have := i.isLt; split_ifs <;> omega
      rw [hback]; congr 2; dsimp [swapHalf]; simp [hN]
    have hS_G : ∀ (p : ℕ) (hp : p + 1 < N) (φ : ℝ),
        S_loc * givens2QUnitary ⟨p, by omega⟩ ⟨p + 1, by omega⟩
          (by intro heq; have := congrArg Fin.val heq; dsimp at this; omega) φ * S_loc =
        givens2QUnitary ⟨N + p, by omega⟩ ⟨N + (p + 1), by omega⟩
          (by intro heq; have := congrArg Fin.val heq; dsimp at this; omega) φ := by
      intro p hp φ
      apply unitary_ext_ket; intro α
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, S_loc, permEquivUnitary_mulVec_ket,
        givens2QUnitary_mulVec_ket]
      have hp0 : swapHalf α ⟨p, by omega⟩ = α ⟨N + p, by omega⟩ := by
        dsimp [swapHalf]; congr 1; ext; simp [show p < N by omega, Nat.add_comm]
      have hp1 : swapHalf α ⟨p + 1, by omega⟩ = α ⟨N + (p + 1), by omega⟩ := by
        dsimp [swapHalf]; congr 1; ext; simp [hp, Nat.add_comm]
      have hback : swapHalf (swapHalf α) = α := by
        funext i; dsimp [swapHalf]; congr 1; ext; dsimp; have := i.isLt; split_ifs <;> omega
      have hupd (a b : ZMod 2) :
          swapHalf (Function.update (Function.update (swapHalf α) ⟨p, by omega⟩ a) ⟨p + 1,
            by omega⟩ b) =
          Function.update (Function.update α ⟨N + p, by omega⟩ a) ⟨N + (p + 1), by omega⟩ b := by
        funext i
        by_cases h1 : i = ⟨N + (p + 1), by omega⟩
        · subst h1; dsimp [swapHalf]
          have hnot : ¬ (N + (p + 1) < N) := by omega
          simp only [hnot, ↓reduceIte, show N + (p + 1) - N = p + 1 by omega, Function.update_self]
        · by_cases h0 : i = ⟨N + p, by omega⟩
          · subst h0; dsimp [swapHalf]
            have hnot : ¬ (N + p < N) := by omega
            have hne : (⟨p, by omega⟩ : Fin (2 * N)) ≠ ⟨p + 1, by omega⟩ := by
              intro heq; have := congrArg Fin.val heq; dsimp at this; omega
            simp only [hnot, ↓reduceIte, show N + p - N = p by omega,
              Function.update_of_ne hne, Function.update_self, Function.update_of_ne h1]
          · rw [Function.update_of_ne h1, Function.update_of_ne h0]
            dsimp [swapHalf]
            have hne1 : (⟨if i.val < N then i.val + N else i.val - N,
              by have := i.isLt; split_ifs <;> omega⟩ : Fin (2 * N)) ≠
                ⟨p + 1, by omega⟩ := by
              intro heq; have hv := congrArg Fin.val heq; dsimp at hv
              apply h1; ext; dsimp; split_ifs at hv <;> omega
            have hne0 : (⟨if i.val < N then i.val + N else i.val - N,
              by have := i.isLt; split_ifs <;> omega⟩ : Fin (2 * N)) ≠
                ⟨p, by omega⟩ := by
              intro heq; have hv := congrArg Fin.val heq; dsimp at hv
              apply h0; ext; dsimp; split_ifs at hv <;> omega
            rw [Function.update_of_ne hne1, Function.update_of_ne hne0]
            have := congrFun hback i; exact this
      rw [hp0, hp1]
      split_ifs
      · rw [permEquivUnitary_mulVec_ket, hback]
      · simp only [Matrix.mulVec_add, Matrix.mulVec_smul, permEquivUnitary_mulVec_ket, hback, hupd]
      · simp only [Matrix.mulVec_add, Matrix.mulVec_smul, permEquivUnitary_mulVec_ket, hback, hupd]
    have hS_sweep : ∀ (m : ℕ) (hm : m ≤ N),
        S_loc * givensSweepUnitary beth k 0 m hm * S_loc = givensSweepUnitary beth k 1 m hm := by
      intro m; induction m with
      | zero => intro _; simp [givensSweepUnitary, hS_sq]
      | succ m ih =>
          cases m with
          | zero => intro _; simp [givensSweepUnitary, hS_sq]
          | succ m =>
              intro hm
              simp only [givensSweepUnitary]
              have hG := hS_G m (by omega) (2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ beth))
              have h0_eq : (⟨(0 : Fin 2).val * N + m,
                spinBlock_lt 0 (by omega)⟩ : Fin (2 * N)) = ⟨m, by omega⟩ := by
                ext; simp
              have h0_eq1 : (⟨(0 : Fin 2).val * N + (m + 1),
                spinBlock_lt 0 (by omega)⟩ : Fin (2 * N)) = ⟨m + 1, by omega⟩ := by
                ext; simp
              have h1_eq : (⟨(1 : Fin 2).val * N + m,
                spinBlock_lt 1 (by omega)⟩ : Fin (2 * N)) = ⟨N + m, by omega⟩ := by
                ext; simp
              have h1_eq1 : (⟨(1 : Fin 2).val * N + (m + 1),
                spinBlock_lt 1 (by omega)⟩ : Fin (2 * N)) = ⟨N + (m + 1), by omega⟩ := by
                ext; simp
              calc S_loc * (givens2QUnitary _ _ _ _ * givensSweepUnitary beth k 0 (m +
                1) (by omega)) * S_loc
                  = (S_loc * givens2QUnitary _ _ _ _ * S_loc) *
                      (S_loc * givensSweepUnitary beth k 0 (m + 1) (by omega) * S_loc) := by
                      simp only [mul_assoc]; rw [← mul_assoc S_loc S_loc, hS_sq, one_mul]
                _ = givens2QUnitary _ _ _ _ * givensSweepUnitary beth k 1 (m + 1) (by omega) := by
                      rw [ih (by omega)]; congr 1
                      have hG' := hS_G m (by omega) (2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ beth))
                      simp only [h0_eq, h0_eq1, h1_eq, h1_eq1]
                      rw [show (2 * (2 * (π * (k ⟨m, by omega⟩ : ℝ)) / 2 ^ beth)) =
                            2 * (2 * π * (k ⟨m, by omega⟩ : ℝ) / 2 ^ beth) by ring]
                      exact hG'
    have hS_U0 : S_loc * U0 * S_loc = U1 := by
      dsimp only [U0, U1]
      have hS_inv : S_loc * (givensSweepUnitary beth k 0 N le_rfl)⁻¹ * S_loc =
          (givensSweepUnitary beth k 1 N le_rfl)⁻¹ := by
        apply eq_inv_of_mul_eq_one_left
        calc S_loc * (givensSweepUnitary beth k 0 N le_rfl)⁻¹ * S_loc *
          givensSweepUnitary beth k 1 N le_rfl
            = S_loc * (givensSweepUnitary beth k 0 N le_rfl)⁻¹ * S_loc *
                (S_loc * givensSweepUnitary beth k 0 N le_rfl * S_loc) :=
                  by rw [← hS_sweep N le_rfl]
          _ = S_loc * ((givensSweepUnitary beth k 0 N le_rfl)⁻¹ *
                ((S_loc * S_loc) * givensSweepUnitary beth k 0 N le_rfl)) * S_loc :=
                  by simp only [mul_assoc]
          _ = 1 := by rw [hS_sq, one_mul, inv_mul_cancel, mul_one, hS_sq]
      calc S_loc * (givensSweepUnitary beth k 0 N le_rfl * (Circuit.Z ⟨0, by omega⟩).eval *
            (givensSweepUnitary beth k 0 N le_rfl)⁻¹) * S_loc
          = (S_loc * givensSweepUnitary beth k 0 N le_rfl * S_loc) *
              (S_loc * (Circuit.Z ⟨0, by omega⟩).eval * S_loc) *
              (S_loc * (givensSweepUnitary beth k 0 N le_rfl)⁻¹ * S_loc) := by
              simp only [mul_assoc]
              rw [← mul_assoc S_loc S_loc, hS_sq, one_mul, ← mul_assoc S_loc S_loc, hS_sq, one_mul]
        _ = _ := by rw [hS_sweep N le_rfl, hS_Z, hS_inv]
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
    rw [hUsw_eq β hsp]
    have hsp_wr : ∀ l : Fin (2 ^ (2 * N)), writeReg β rSys (basisBits (2 * N) l) wSpin = 1 :=
      fun l ↦ by
      rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hss ((QRegister.mem_image _ _).mpr ⟨i,
        hi⟩)), hsp]
    have hstep2 : (rSys.embedUnitary U0).1 *ᵥ (rSys.embedUnitary S_loc).1 *ᵥ ket β =
        (rSys.embedUnitary (U0 * S_loc)).1 *ᵥ ket β := by
      rw [Matrix.mulVec_mulVec, ← Submonoid.coe_mul, ← QRegister.embedUnitary_mul]
    rw [hstep2, QRegister.embedUnitary_val, embedMatrix_mulVec_ket, Matrix.mulVec_sum]
    simp_rw [Matrix.mulVec_smul]
    have hUsw_wr : ∀ l : Fin (2 ^ (2 * N)),
        U_sw.1 *ᵥ ket (writeReg β rSys (basisBits (2 * N) l)) =
          (rSys.embedUnitary S_loc).1 *ᵥ ket (writeReg β rSys (basisBits (2 * N) l)) := fun l ↦
      hUsw_eq _ (hsp_wr l)
    simp_rw [hUsw_wr, ← Matrix.mulVec_smul]
    rw [← Matrix.mulVec_sum, ← embedMatrix_mulVec_ket, ← QRegister.embedUnitary_val,
      Matrix.mulVec_mulVec, ← Submonoid.coe_mul, ← QRegister.embedUnitary_mul, ← mul_assoc, hS_U0]
  · rw [ite_eq_right hsp]
    have hUsw_id : ∀ γ : BitAssignment n, γ wSpin ≠ 1 → U_sw.1 *ᵥ ket γ = ket γ := fun γ hγ ↦ by
      rw [show U_sw = cswapRegUnitary wSpin rB0 rB1 _ _ _ from rfl, cswapRegUnitary,
        involUnitary_mulVec_ket]
      congr 1; unfold cswapRegFn; simp [hγ]
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
    rw [hUsw_id β hsp, QRegister.embedUnitary_val, embedMatrix_mulVec_ket, Matrix.mulVec_sum]
    refine Finset.sum_congr rfl fun l _ ↦ ?_
    rw [Matrix.mulVec_smul]; congr 1
    exact hUsw_id _ (by
      rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hss ((QRegister.mem_image _ _).mpr ⟨i,
        hi⟩))]
      exact hsp)

/-- Master Clean-Ancilla + Catalytic Correctness of `orbReflSelectDyn`! -/
theorem cleanCatSim_orbReflSelectDyn [DecidableEq Var] (v : Var)
    {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (hb : beth ≤ b_cat) (hsplit : a_orb = (ru_ang + 1) + dHi_u)
    (rSys : QRegister (2 * N) n) (rOrb : QRegister a_orb n) (wSpin wEn : Wire n)
    (rCat : QRegister b_cat n)
    (rAngAll : QRegister ((N - 1) * (beth - 1)) n)
    (rOh : QRegister (2 ^ (ru_ang + 1)) n) (rAncs : QRegister a_orb n)
    (rCarry : QRegister (beth - 1) n) (wMsb : Wire n)
    (hso : rSys.DisjointWires rOrb) (hss : wSpin ∉ rSys.image) (hse : wEn ∉ rSys.image)
    (hscat : rSys.DisjointWires rCat) (hsa : rSys.DisjointWires rAngAll)
    (hsoh : rSys.DisjointWires rOh) (hsanc : rSys.DisjointWires rAncs)
    (hsk : rSys.DisjointWires rCarry) (hsm : wMsb ∉ rSys.image)
    (hos : wSpin ∉ rOrb.image) (hoe : wEn ∉ rOrb.image)
    (hocat : rOrb.DisjointWires rCat) (hoa : rOrb.DisjointWires rAngAll)
    (hooh : rOrb.DisjointWires rOh) (hoanc : rOrb.DisjointWires rAncs)
    (hok : rOrb.DisjointWires rCarry) (hom : wMsb ∉ rOrb.image)
    (hsp_e : wSpin ≠ wEn) (hsp_cat : wSpin ∉ rCat.image) (hsp_a : wSpin ∉ rAngAll.image)
    (hsp_oh : wSpin ∉ rOh.image) (hsp_anc : wSpin ∉ rAncs.image)
    (hsp_k : wSpin ∉ rCarry.image) (hsp_m : wSpin ≠ wMsb)
    (he_cat : wEn ∉ rCat.image) (he_a : wEn ∉ rAngAll.image)
    (he_oh : wEn ∉ rOh.image) (he_anc : wEn ∉ rAncs.image)
    (he_k : wEn ∉ rCarry.image) (he_m : wEn ≠ wMsb)
    (hcat_a : rCat.DisjointWires rAngAll) (hcat_oh : rCat.DisjointWires rOh)
    (hcat_anc : rCat.DisjointWires rAncs) (hcat_k : rCat.DisjointWires rCarry)
      (hcat_m : wMsb ∉ rCat.image)
    (ha_oh : rAngAll.DisjointWires rOh) (ha_anc : rAngAll.DisjointWires rAncs)
    (ha_k : rAngAll.DisjointWires rCarry) (ha_m : wMsb ∉ rAngAll.image)
    (hoh_anc : rOh.DisjointWires rAncs) (hoh_k : rOh.DisjointWires rCarry)
      (hoh_m : wMsb ∉ rOh.image)
    (hanc_k : rAncs.DisjointWires rCarry) (hanc_m : wMsb ∉ rAncs.image) (hk_m : wMsb ∉ rCarry.image)
    (hb_pos : 1 ≤ b_cat) (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    have htop_le : (beth - 1) + 1 ≤ b_cat := by omega
    let rCatTop : QRegister ((beth - 1) + 1) n :=
      regDrop (castReg rCat (show b_cat = (b_cat - ((beth - 1) + 1)) + ((beth - 1) + 1) by omega))
    have htop_sub : ∀ q, q ∈ rCatTop.image → q ∈ rCat.image := fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
      exact ⟨Fin.cast (by omega) (Fin.natAdd (b_cat - ((beth - 1) + 1)) i), rfl⟩
    have hsct : rSys.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hscat.apply_not_mem_right i (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    have hoct : rOrb.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hocat.apply_not_mem_right i (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    have hsp_ct : wSpin ∉ rCatTop.image := fun h ↦ hsp_cat (htop_sub _ h)
    have he_ct : wEn ∉ rCatTop.image := fun h ↦ he_cat (htop_sub _ h)
    have hct_a : rCatTop.DisjointWires rAngAll := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hcat_a.apply_not_mem_left j (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hct_oh : rCatTop.DisjointWires rOh := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hcat_oh.apply_not_mem_left j (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hct_anc : rCatTop.DisjointWires rAncs := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hcat_anc.apply_not_mem_left j (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hct_k : rCatTop.DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hcat_k.apply_not_mem_left j (htop_sub _ ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hct_m : wMsb ∉ rCatTop.image := fun h ↦ hcat_m (htop_sub _ h)
    have hkm_reg : rCarry.DisjointWires (QRegister.singleton wMsb) := by
      rw [QRegister.disjoint_iff]; intro i _j
      exact (QRegister.ne_apply_of_not_mem_image rCarry wMsb hk_m i).symm
    let rExtra := rCarry.concat (QRegister.singleton wMsb) hkm_reg
    have hre : (rOh.concat rAncs hoh_anc).DisjointWires rExtra := by
      rw [QRegister.disjoint_iff]; intro i j
      refine Fin.addCases (fun i₁ ↦ Fin.addCases (fun j₁ ↦ ?_) (fun j₂ ↦ ?_) j)
        (fun i₂ ↦ Fin.addCases (fun j₁ ↦ ?_) (fun j₂ ↦ ?_) j) i
      · rw [QRegister.concat_apply_left, QRegister.concat_apply_left]; exact hoh_k.ne i₁ j₁
      · rw [QRegister.concat_apply_left, QRegister.concat_apply_right]
        exact (QRegister.ne_apply_of_not_mem_image rOh wMsb hoh_m i₁).symm
      · rw [QRegister.concat_apply_right, QRegister.concat_apply_left]; exact hanc_k.ne i₂ j₁
      · rw [QRegister.concat_apply_right, QRegister.concat_apply_right]
        exact (QRegister.ne_apply_of_not_mem_image rAncs wMsb hanc_m i₂).symm
    let rRest := (rOh.concat rAncs hoh_anc).concat rExtra hre
    have h_or : rAngAll.DisjointWires rRest :=
      disjoint_concat_right rAngAll (rOh.concat rAncs hoh_anc) rExtra hre
        (disjoint_concat_right rAngAll rOh rAncs hoh_anc ha_oh ha_anc)
        (disjoint_concat_right rAngAll rCarry (QRegister.singleton wMsb) hkm_reg ha_k (by
          rw [QRegister.disjoint_iff]; intro i _j;
          exact (QRegister.ne_apply_of_not_mem_image rAngAll wMsb ha_m i).symm))
    let rScr := rAngAll.concat rRest h_or
    CleanCatSim v rScr rCat (rSys.image ∪ rCat.image ∪ rScr.image)
      (orbReflSelectUnitary (beth := beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles)
      (orbReflSelectDyn v hsplit rSys rOrb wSpin wEn rCatTop rAngAll rOh rAncs rCarry wMsb
        hso hss hse hsct hsa hsoh hsanc hsk hsm hos hoe hoct hoa hooh hoanc hok hom
        hsp_e hsp_ct hsp_a hsp_oh hsp_anc hsp_k hsp_m he_ct he_a he_oh he_anc he_k he_m
        hct_a hct_oh hct_anc hct_k hct_m ha_oh ha_anc ha_k ha_m hoh_anc hoh_k hoh_m hanc_k hanc_m
          hk_m
        K angles) := by
  intro htop_le rCatTop htop_sub hsct hoct hsp_ct he_ct hct_a hct_oh hct_anc hct_k hct_m
    hkm_reg rExtra hre rRest h_or rScr
  unfold orbReflSelectDyn
  by_cases hN : N = 0
  · rw [dite_eq_left hN]
    have h1 :
      orbReflSelectUnitary (beth := beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles =
      1 := by
      simp [orbReflSelectUnitary, hN]
    rw [h1]; exact CleanCatSim.identity v rScr rCat _
  · rw [dite_eq_right hN]
    dsimp only
    let rB0 := sysBlock0 rSys
    let rB1 := sysBlock1 rSys
    have h0sub := sysBlock0_image_subset rSys
    have h1sub := sysBlock1_image_subset rSys
    have hb0a : rB0.DisjointWires rAngAll := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsa.apply_not_mem_left j (h0sub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hb0cat : rB0.DisjointWires rCat := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hscat.apply_not_mem_left j (h0sub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hb0k : rB0.DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsk.apply_not_mem_left j (h0sub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hb0m : wMsb ∉ rB0.image := fun h ↦ hsm (h0sub h)
    have hsp_b0 : wSpin ∉ rB0.image := fun h ↦ hss (h0sub h)
    have hsp_b1 : wSpin ∉ rB1.image := fun h ↦ hss (h1sub h)
    have hm_b1 : wMsb ∉ rB1.image := fun h ↦ hsm (h1sub h)
    have h_en_z0 : wEn ≠ rB0 ⟨0, Nat.pos_of_ne_zero hN⟩ := fun heq ↦
      hse (h0sub ((QRegister.mem_image _ _).mpr ⟨⟨0, Nat.pos_of_ne_zero hN⟩, heq.symm⟩))
    have hscr_cat : rScr.DisjointWires rCat := by
      rw [QRegister.disjoint_iff]; intro i j
      refine Fin.addCases (fun i₁ ↦ ?_) (fun i₂ ↦ ?_) i
      · rw [QRegister.concat_apply_left]; exact (QRegister.disjoint_comm.mp hcat_a).ne i₁ j
      · rw [QRegister.concat_apply_right]
        refine Fin.addCases (fun i₂₁ ↦ ?_) (fun i₂₂ ↦ ?_) i₂
        · rw [QRegister.concat_apply_left]
          refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) i₂₁
          · rw [QRegister.concat_apply_left]; exact (QRegister.disjoint_comm.mp hcat_oh).ne a j
          · rw [QRegister.concat_apply_right]; exact (QRegister.disjoint_comm.mp hcat_anc).ne b j
        · rw [QRegister.concat_apply_right]
          refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) i₂₂
          · rw [QRegister.concat_apply_left]; exact (QRegister.disjoint_comm.mp hcat_k).ne a j
          · rw [QRegister.concat_apply_right];
            exact QRegister.ne_apply_of_not_mem_image rCat wMsb hcat_m j
    have hs_scr : rSys.DisjointWires rScr := by
      rw [QRegister.disjoint_iff]; intro i j
      refine Fin.addCases (fun j₁ ↦ ?_) (fun j₂ ↦ ?_) j
      · rw [QRegister.concat_apply_left]; exact hsa.ne i j₁
      · rw [QRegister.concat_apply_right]
        refine Fin.addCases (fun j₂₁ ↦ ?_) (fun j₂₂ ↦ ?_) j₂
        · rw [QRegister.concat_apply_left]
          refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) j₂₁
          · rw [QRegister.concat_apply_left]; exact hsoh.ne i a
          · rw [QRegister.concat_apply_right]; exact hsanc.ne i b
        · rw [QRegister.concat_apply_right]
          refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) j₂₂
          · rw [QRegister.concat_apply_left]; exact hsk.ne i a
          · rw [QRegister.concat_apply_right];
            exact (QRegister.ne_apply_of_not_mem_image rSys wMsb hsm i).symm
    have hW_sub : rB0.image ∪ rCat.image ⊆ rSys.image ∪ rCat.image ∪ rScr.image := fun q hq ↦ by
      exact Finset.mem_union.mpr (Or.inl (Finset.mem_union.mpr ((Finset.mem_union.mp hq).elim
        (fun h ↦ Or.inl (h0sub h)) Or.inr)))
    -- Step 1: P_mid = P_sweepInv ;; CZ ;; P_sweepFwd has CleanSim on rRest, CatEquiv on rCat,
    -- PreservesOutside (rB0 ∪ rCat)!
    let U_cz := (circuitCZ wEn (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩) h_en_z0).eval
    have hcz_pres : PreservesOutside (rB0.image ∪ rCat.image) U_cz := by
      have hdiag : U_cz = diagPhaseUnitary (fun β ↦ if β wEn = 1 ∧ β (rB0 ⟨0,
        Nat.pos_of_ne_zero hN⟩) = 1 then -1 else 1)
          (fun β ↦ by split_ifs <;> simp) := by
        apply unitary_ext_ket; intro β
        rw [show U_cz = (circuitCZ wEn (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩) h_en_z0).eval from rfl,
          ket_circuitCZ, diagPhaseUnitary_mulVec_ket]
        rcases bit_cases (β wEn) with h1 | h1 <;>
          rcases bit_cases (β (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩)) with h2 | h2 <;>
          simp [h1, h2]
      rw [hdiag]; exact (PreservesOutside.of_diag _ _).mono (Finset.empty_subset _)
    have hcz_sim : CleanSim v rExtra U_cz (.circuit (circuitCZ wEn (rB0 ⟨0,
      Nat.pos_of_ne_zero hN⟩) h_en_z0)) :=
      CleanSim.of_circuit_disjoint v rExtra _ (Finset.disjoint_left.mpr fun q hq hm ↦ by
        simp only [circuitCZ, Circuit.support_seq, Circuit.support_cnot, Circuit.H,
          Circuit.support_single,
          Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq
        rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
        revert hi
        refine Fin.addCases (fun i₁ hi ↦ ?_) (fun i₂ hi ↦ ?_) i
        · dsimp only [rExtra] at hi; rw [QRegister.concat_apply_left] at hi; rw [← hi] at hq
          rcases hq with h | (h | h) | h
          · exact hb0k.apply_not_mem_left i₁ (by
              rw [h]; exact (QRegister.mem_image _ _).mpr ⟨_, rfl⟩)
          · exact he_k ((QRegister.mem_image _ _).mpr ⟨i₁, h⟩)
          · exact hb0k.apply_not_mem_left i₁ (by
              rw [h]; exact (QRegister.mem_image _ _).mpr ⟨_, rfl⟩)
          · exact hb0k.apply_not_mem_left i₁ (by
              rw [h]; exact (QRegister.mem_image _ _).mpr ⟨_, rfl⟩)
        · dsimp only [rExtra] at hi; rw [QRegister.concat_apply_right] at hi
          have hs : (QRegister.singleton wMsb).wires i₂ = wMsb := rfl
          rw [hs] at hi; rw [← hi] at hq
          rcases hq with h | (h | h) | h
          · exact hb0m (by rw [h]; exact (QRegister.mem_image _ _).mpr ⟨_, rfl⟩)
          · exact he_m h.symm
          · exact hb0m (by rw [h]; exact (QRegister.mem_image _ _).mpr ⟨_, rfl⟩)
          · exact hb0m (by rw [h]; exact (QRegister.mem_image _ _).mpr ⟨_, rfl⟩))
    have hcz_cat : CatEquiv rCat U_cz U_cz :=
      CatEquiv.of_circuit_disjoint rCat _ (fun q hq hm ↦ by
        simp only [circuitCZ, Circuit.support_seq, Circuit.support_cnot, Circuit.H,
          Circuit.support_single,
          Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq
        rcases hq with rfl | (rfl | rfl) | rfl
        · exact hb0cat.apply_not_mem_right ⟨0, Nat.pos_of_ne_zero hN⟩ hm
        · exact he_cat hm
        · exact hb0cat.apply_not_mem_right ⟨0, Nat.pos_of_ne_zero hN⟩ hm
        · exact hb0cat.apply_not_mem_right ⟨0, Nat.pos_of_ne_zero hN⟩ hm)
    let U_sw_eff : Unitary (2 ^ n) :=
      if beth = 0 then 1 else ctrlGivensSweepFwd rB0 rAngAll hb0a N le_rfl
    have hb0ct : rB0.DisjointWires rCatTop := by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsct.apply_not_mem_left j (h0sub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))
    have hmid_all :
        ∃ U_mid_full : Unitary (2 ^ n),
          CleanSim v rRest U_mid_full
            (.seq (if beth = 0 then .identity else givensSweepInv v rB0 rAngAll rCatTop rCarry wMsb
                hb0a hb0ct hb0k hb0m
                  (QRegister.disjoint_comm.mp hct_a) ha_k ha_m hct_k hct_m hk_m N le_rfl)
              (.seq (.circuit (circuitCZ wEn (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩) h_en_z0))
                (if beth = 0 then .identity else givensSweepFwd v rB0 rAngAll rCatTop rCarry wMsb
                  hb0a hb0ct hb0k hb0m
                    (QRegister.disjoint_comm.mp hct_a) ha_k ha_m hct_k hct_m hk_m N le_rfl))) ∧
          CatEquiv rCat U_mid_full (U_sw_eff * U_cz * U_sw_eff⁻¹) ∧
          PreservesOutside (rB0.image ∪ rCat.image) U_mid_full := by
      by_cases hb0 : beth = 0
      · simp only [hb0, ↓reduceIte, U_sw_eff, inv_one, one_mul, mul_one]
        have h1_sim := CleanSim.identity v rExtra
        have hmid_e := h1_sim.seq (hcz_sim.seq h1_sim)
        have hcomm_rest : (1 * U_cz * 1).1 * rRest.basisOutcomeProjector 0 =
            rRest.basisOutcomeProjector 0 * (1 * U_cz * 1).1 := by
          simp only [one_mul, mul_one]
          have hdisj_rest : Disjoint rRest.image (rB0.image ∪ rCat.image) := by
            rw [Finset.disjoint_left]; intro q hq hm
            simp only [Finset.mem_union] at hm
            have hq_scr : q ∈ rScr.image := by
              rw [QRegister.mem_image] at hq ⊢; rcases hq with ⟨i, rfl⟩
              exact ⟨Fin.natAdd _ i, by simp [rScr, QRegister.concat_apply_right]⟩
            rcases hm with h1 | h2
            · have h1' := h0sub h1; rw [QRegister.mem_image] at h1'; rcases h1' with ⟨j, rfl⟩
              exact hs_scr.apply_not_mem_right j hq_scr
            · rw [QRegister.mem_image] at hq_scr; rcases hq_scr with ⟨j, rfl⟩
              exact hscr_cat.apply_not_mem_right j h2
          exact hcz_pres.comm_reg_projector rRest hdisj_rest 0
        have hmid_r := hmid_e.expand_anc (fun q hm ↦ by
          rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
          exact ⟨Fin.natAdd _ i, by simp [rRest, QRegister.concat_apply_right]⟩) hcomm_rest
        rw [one_mul, mul_one] at hmid_r
        exact ⟨U_cz, hmid_r, hcz_cat, hcz_pres⟩
      · simp only [hb0, ↓reduceIte, U_sw_eff]
        obtain ⟨U_inv, hsim_inv, hcat_inv, hpres_inv⟩ := cleanSim_catEquiv_givensSweepInv v htop_le
          rB0 rAngAll rCat rCarry wMsb hb0a hb0cat hb0k hb0m
            (QRegister.disjoint_comm.mp hcat_a) ha_k ha_m hcat_k hcat_m hk_m N le_rfl
        obtain ⟨U_fwd, hsim_fwd, hcat_fwd, hpres_fwd⟩ := cleanSim_catEquiv_givensSweepFwd v htop_le
          rB0 rAngAll rCat rCarry wMsb hb0a hb0cat hb0k hb0m
            (QRegister.disjoint_comm.mp hcat_a) ha_k ha_m hcat_k hcat_m hk_m N le_rfl
        have hmid_e := hsim_inv.seq (hcz_sim.seq hsim_fwd)
        have hpres_mid := hpres_inv.mul (hcz_pres.mul hpres_fwd)
        have hdisj_rest : Disjoint rRest.image (rB0.image ∪ rCat.image) := by
          rw [Finset.disjoint_left]; intro q hq hm
          simp only [Finset.mem_union] at hm
          have hq_scr : q ∈ rScr.image := by
            rw [QRegister.mem_image] at hq ⊢; rcases hq with ⟨i, rfl⟩
            exact ⟨Fin.natAdd _ i, by simp [rScr, QRegister.concat_apply_right]⟩
          rcases hm with h1 | h2
          · have h1' := h0sub h1; rw [QRegister.mem_image] at h1'; rcases h1' with ⟨j, rfl⟩
            exact hs_scr.apply_not_mem_right j hq_scr
          · rw [QRegister.mem_image] at hq_scr; rcases hq_scr with ⟨j, rfl⟩
            exact hscr_cat.apply_not_mem_right j h2
        have hmid_r := hmid_e.expand_anc (fun q hm ↦ by
          rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
          exact ⟨Fin.natAdd _ i, QRegister.concat_apply_right _ _ _ i⟩)
          (hpres_mid.comm_reg_projector rRest hdisj_rest 0)
        have hcat_mid := hcat_inv.mul (hcz_cat.mul hcat_fwd)
        rw [ctrlGivensSweepInv_eq_inv] at hcat_mid
        exact ⟨U_fwd * U_cz * U_inv, hmid_r, hcat_mid, hpres_mid⟩
    obtain ⟨U_mid_full, hmid_sim, hmid_cat, hmid_pres⟩ := hmid_all
    -- Step 2: qromBracket wraps P_mid cleanly!
    have h_en_not_W : wEn ∉ rB0.image ∪ rCat.image := by
      simp only [Finset.mem_union, not_or]; exact ⟨fun h ↦ hse (h0sub h), he_cat⟩
    have h_orb_disj_W : Disjoint rOrb.image (rB0.image ∪ rCat.image) := by
      rw [Finset.disjoint_left]; intro q hq hm
      simp only [Finset.mem_union] at hm; rcases hm with h1 | h2
      · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
        have h1' := h0sub h1; rw [QRegister.mem_image] at h1'; rcases h1' with ⟨j, hj⟩
        exact hso.ne j i hj
      · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩;
        exact hocat.apply_not_mem_right i h2
    have h_ang_disj_W : Disjoint rAngAll.image (rB0.image ∪ rCat.image) := by
      rw [Finset.disjoint_left]; intro q hq hm
      simp only [Finset.mem_union] at hm; rcases hm with h1 | h2
      · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
        exact hb0a.apply_not_mem_left i h1
      · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
        rw [QRegister.mem_image] at h2; rcases h2 with ⟨j, hj⟩; exact hcat_a.ne j i hj
    have hcomm_out :=
      hmid_pres.comm_conj_xorLoad wEn rOrb rAngAll he_a hoa h_en_not_W h_orb_disj_W h_ang_disj_W
      K (fun idx ↦ givensAngleBits N beth (angles idx))
    have hqrom_sim := cleanSim_qromBracket_extra v hsplit wEn rOrb rAngAll rOh rAncs rExtra
      hoe he_a he_oh he_anc
      (fun hm ↦ by
        rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; revert hi
        refine Fin.addCases (fun i₁ hi ↦ ?_) (fun i₂ hi ↦ ?_) i
        · dsimp only [rExtra] at hi; rw [QRegister.concat_apply_left] at hi;
          exact he_k ((QRegister.mem_image _ _).mpr ⟨i₁, hi⟩)
        · dsimp only [rExtra] at hi; rw [QRegister.concat_apply_right] at hi; exact he_m hi.symm)
      hoa hooh hoanc
      (disjoint_concat_right rOrb rCarry (QRegister.singleton wMsb) hkm_reg hok (by
        rw [QRegister.disjoint_iff]; intro i j;
        exact (QRegister.ne_apply_of_not_mem_image rOrb wMsb hom i).symm))
      ha_oh ha_anc
      (disjoint_concat_right rAngAll rCarry (QRegister.singleton wMsb) hkm_reg ha_k (by
        rw [QRegister.disjoint_iff]; intro i j;
        exact (QRegister.ne_apply_of_not_mem_image rAngAll wMsb ha_m i).symm))
      hoh_anc
      (disjoint_concat_right rOh rCarry (QRegister.singleton wMsb) hkm_reg hoh_k (by
        rw [QRegister.disjoint_iff]; intro i j;
        exact (QRegister.ne_apply_of_not_mem_image rOh wMsb hoh_m i).symm))
      (disjoint_concat_right rAncs rCarry (QRegister.singleton wMsb) hkm_reg hanc_k (by
        rw [QRegister.disjoint_iff]; intro i j;
        exact (QRegister.ne_apply_of_not_mem_image rAncs wMsb hanc_m i).symm))
      K (fun idx ↦ givensAngleBits N beth (angles idx)) hmid_sim hcomm_out
    let f_out : BitAssignment n → Fin ((N - 1) * (beth - 1)) → ZMod 2 := fun β ↦
      if β wEn = 1 ∧ regNat rOrb β < K then givensAngleBits N beth (angles (regNat rOrb β)) else 0
    have hf_out : ∀ β₁ β₂, (∀ q, q ∉ rAngAll.image → β₁ q = β₂ q) → f_out β₁ = f_out β₂ := by
      intro β₁ β₂ heq
      have hc : β₁ wEn = β₂ wEn := heq wEn he_a
      have hr : regNat rOrb β₁ = regNat rOrb β₂ := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
        exact heq (rOrb i) (hoa.apply_not_mem_right i)
      simp only [f_out, hc, hr]
    let U_xOut := xorLoadUnitary rAngAll f_out hf_out
    have hxOut_cat : CatEquiv rCat U_xOut U_xOut :=
      CatEquiv.of_xorLoad_disjoint rCat rAngAll f_out hf_out (QRegister.disjoint_comm.mp hcat_a)
        (fun β bits ↦ by
        have hc : writeReg β rCat bits wEn = β wEn :=
          writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ he_cat ((QRegister.mem_image _ _).mpr ⟨j,
            hj⟩))
        have hr : regNat rOrb (writeReg β rCat bits) = regNat rOrb β := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
          exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hocat.ne i j hj.symm)
        simp only [f_out, hc, hr])
    have hqrom_cat :
      CatEquiv rCat (U_xOut * U_mid_full * U_xOut) (U_xOut * (U_sw_eff * U_cz * U_sw_eff⁻¹) *
      U_xOut) :=
      hxOut_cat.mul (hmid_cat.mul hxOut_cat)
    have hqrom_pres :
      PreservesOutside (rSys.image ∪ rCat.image ∪ rScr.image) (U_xOut * U_mid_full * U_xOut) := by
      have hx_p : PreservesOutside (rSys.image ∪ rCat.image ∪ rScr.image) U_xOut :=
        (PreservesOutside.of_xorLoad rAngAll f_out hf_out).mono (fun q hq ↦
          Finset.mem_union_right _ (by
          rw [QRegister.mem_image] at hq ⊢; rcases hq with ⟨i, rfl⟩
          exact ⟨Fin.castAdd _ i, by simp [rScr, QRegister.concat_apply_left]⟩))
      exact hx_p.mul ((hmid_pres.mono hW_sub).mul hx_p)
    have hcomm_qrom_eff :
      (U_xOut * (U_sw_eff * U_cz * U_sw_eff⁻¹) * U_xOut).1 * rScr.basisOutcomeProjector 0 =
        rScr.basisOutcomeProjector 0 * (U_xOut * (U_sw_eff * U_cz * U_sw_eff⁻¹) * U_xOut).1 := by
      have hsw_pres : PreservesOutside rB0.image (U_sw_eff * U_cz * U_sw_eff⁻¹) := by
        have hcz_p0 : PreservesOutside rB0.image U_cz := by
          have hdiag : U_cz = diagPhaseUnitary (fun β ↦ if β wEn = 1 ∧ β (rB0 ⟨0,
            Nat.pos_of_ne_zero hN⟩) = 1 then -1 else 1)
              (fun β ↦ by split_ifs <;> simp) := by
            apply unitary_ext_ket; intro β
            rw [show U_cz = (circuitCZ wEn (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩) h_en_z0).eval from rfl,
              ket_circuitCZ, diagPhaseUnitary_mulVec_ket]
            rcases bit_cases (β wEn) with h1 | h1 <;>
              rcases bit_cases (β (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩)) with h2 | h2 <;>
              simp [h1, h2]
          rw [hdiag]; exact (PreservesOutside.of_diag _ _).mono (Finset.empty_subset _)
        by_cases hb0 : beth = 0
        · simp only [U_sw_eff, hb0, ↓reduceIte, inv_one, one_mul, mul_one]; exact hcz_p0
        · simp only [U_sw_eff, hb0, ↓reduceIte]
          have hcg : ∀ (sgn : Bool) (q0 q1 : Wire n) (h01 : q0 ≠ q1) (rAng : QRegister (beth - 1) n)
              (h0a : q0 ∉ rAng.image) (h1a : q1 ∉ rAng.image),
              PreservesOutside {q0, q1} (ctrlGivensUnitary sgn q0 q1 h01 rAng h0a h1a) := by
            intro sgn q0 q1 h01 rAng h0a h1a q hq o
            apply matrix_ext_ket; intro β
            have hq0 : q ≠ q0 := by intro h; exact hq (by simp [h])
            have hq1 : q ≠ q1 := by intro h; exact hq (by simp [h])
            simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton]
            by_cases ho : o = bitFin2 (β q)
            · rw [ite_eq_left ho];
              simp only [ctrlGivensUnitary_mulVec_ket, givens2QUnitary_mulVec_ket]
              by_cases h01eq : β q0 = β q1
              · simp only [h01eq, ↓reduceIte, ket_reg_projector, localIdx_singleton, ite_eq_left ho]
              · simp only [h01eq, ↓reduceIte]
                by_cases h0z : β q0 = 1
                · simp only [h0z, ↓reduceIte, Matrix.mulVec_add, Matrix.mulVec_smul,
                    ket_reg_projector,
                    localIdx_singleton, Function.update_of_ne hq1, Function.update_of_ne hq0,
                      ite_eq_left ho]
                · simp only [h0z, ↓reduceIte, Matrix.mulVec_add, Matrix.mulVec_smul,
                    ket_reg_projector,
                    localIdx_singleton, Function.update_of_ne hq1, Function.update_of_ne hq0,
                      ite_eq_left ho]
            · rw [ite_eq_right ho, Matrix.mulVec_zero, ctrlGivensUnitary_mulVec_ket,
                givens2QUnitary_mulVec_ket]
              by_cases h01eq : β q0 = β q1
              · rw [ite_eq_left h01eq, ket_reg_projector, localIdx_singleton, ite_eq_right ho]
              · rw [ite_eq_right h01eq]
                by_cases h0z : β q0 = 1
                · rw [ite_eq_left h0z]
                  simp only [Matrix.mulVec_add, Matrix.mulVec_smul, ket_reg_projector,
                    localIdx_singleton,
                    Function.update_of_ne hq1, Function.update_of_ne hq0, ite_eq_right ho,
                      smul_zero, add_zero]
                · rw [ite_eq_right h0z]
                  simp only [Matrix.mulVec_add, Matrix.mulVec_smul, ket_reg_projector,
                    localIdx_singleton,
                    Function.update_of_ne hq1, Function.update_of_ne hq0, ite_eq_right ho,
                      smul_zero, add_zero]
          have hsf : ∀ (m : ℕ) (hm : m ≤ N),
            PreservesOutside rB0.image (ctrlGivensSweepFwd rB0 rAngAll hb0a m hm) := by
            intro m; induction m with
            | zero => intro _; exact PreservesOutside.one _
            | succ m ih =>
                cases m with
                | zero => intro _; exact PreservesOutside.one _
                | succ m =>
                    intro hm
                    exact (ih (by omega)).mul ((hcg false _ _ _ _ _ _).mono (fun q hq ↦ by
                      simp only [Finset.mem_insert, Finset.mem_singleton] at hq
                      rcases hq with rfl | rfl
                      · exact (QRegister.mem_image _ _).mpr ⟨⟨m, by omega⟩, rfl⟩
                      · exact (QRegister.mem_image _ _).mpr ⟨⟨m + 1, by omega⟩, rfl⟩))
          have hsi : ∀ (m : ℕ) (hm : m ≤ N),
            PreservesOutside rB0.image (ctrlGivensSweepInv rB0 rAngAll hb0a m hm) := by
            intro m; induction m with
            | zero => intro _; exact PreservesOutside.one _
            | succ m ih =>
                cases m with
                | zero => intro _; exact PreservesOutside.one _
                | succ m =>
                    intro hm
                    exact ((hcg true _ _ _ _ _ _).mono (fun q hq ↦ by
                      simp only [Finset.mem_insert, Finset.mem_singleton] at hq
                      rcases hq with rfl | rfl
                      · exact (QRegister.mem_image _ _).mpr ⟨⟨m, by omega⟩, rfl⟩
                      · exact (QRegister.mem_image _ _).mpr ⟨⟨m + 1, by omega⟩,
                          rfl⟩)).mul (ih (by omega))
          rw [← ctrlGivensSweepInv_eq_inv]
          exact (hsi N le_rfl).mul (hcz_p0.mul (hsf N le_rfl))
      have hdisj_img : ∀ {a b : ℕ} {r₁ : QRegister a n} {r₂ : QRegister b n},
          r₁.DisjointWires r₂ → Disjoint r₁.image r₂.image := fun h ↦
        Finset.disjoint_left.mpr fun q h1 h2 ↦ by
          rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, rfl⟩; exact h.apply_not_mem_right i h2
      have hcomm_out_eff := hsw_pres.comm_conj_xorLoad wEn rOrb rAngAll he_a hoa
        (fun h ↦ hse (h0sub h))
        (Finset.disjoint_of_subset_right h0sub (hdisj_img (QRegister.disjoint_comm.mp hso)))
        (hdisj_img (QRegister.disjoint_comm.mp hb0a)) K (fun idx ↦
          givensAngleBits N beth (angles idx))
      have hcomm_rest_eff :
        (U_xOut * (U_sw_eff * U_cz * U_sw_eff⁻¹) * U_xOut).1 * rRest.basisOutcomeProjector 0 =
          rRest.basisOutcomeProjector 0 * (U_xOut * (U_sw_eff * U_cz * U_sw_eff⁻¹) * U_xOut).1 := by
        have hpr_all :
          PreservesOutside (rB0.image ∪ rAngAll.image) (U_xOut * (U_sw_eff * U_cz * U_sw_eff⁻¹) *
          U_xOut) :=
          ((PreservesOutside.of_xorLoad rAngAll f_out hf_out).mono Finset.subset_union_right).mul
            ((hsw_pres.mono Finset.subset_union_left).mul
              ((PreservesOutside.of_xorLoad rAngAll f_out hf_out).mono Finset.subset_union_right))
        exact hpr_all.comm_reg_projector rRest (Finset.disjoint_left.mpr fun q hq hm ↦ by
          simp only [Finset.mem_union] at hm
          rcases hm with h1 | h2
          · have h1' := h0sub h1; rw [QRegister.mem_image] at h1'; rcases h1' with ⟨j, rfl⟩
            exact hs_scr.apply_not_mem_right j (by
              rw [QRegister.mem_image] at hq ⊢; rcases hq with ⟨i, hi⟩
              exact ⟨Fin.natAdd _ i, by rw [← hi]; exact QRegister.concat_apply_right _ _ _ i⟩)
          · rw [QRegister.mem_image] at h2; rcases h2 with ⟨j, rfl⟩;
            exact h_or.apply_not_mem_right j hq) 0
      rw [basisOutcomeProjector_concat rAngAll rRest h_or, ← Matrix.mul_assoc, hcomm_out_eff,
        Matrix.mul_assoc, hcomm_rest_eff, ← Matrix.mul_assoc]
    have hqrom_cc : CleanCatSim v rScr rCat (rSys.image ∪ rCat.image ∪ rScr.image)
        (U_xOut * (U_sw_eff * U_cz * U_sw_eff⁻¹) * U_xOut) _ :=
      CleanCatSim.of_cleanSim_catEquiv v rScr rCat _ hqrom_sim hqrom_cat hqrom_pres hcomm_qrom_eff
    -- Step 3: Wrap with fswapDeinterleave and spin cswapReg!
    have hdisj_img2 : ∀ {a b : ℕ} {r₁ : QRegister a n} {r₂ : QRegister b n},
        r₁.DisjointWires r₂ → Disjoint r₁.image r₂.image := fun h ↦
      Finset.disjoint_left.mpr fun q h1 h2 ↦ by
        rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, rfl⟩; exact h.apply_not_mem_right i h2
    let P_fswap : Circuit n := (fswapDeinterleave N).onRegister rSys
    have hfs_cc :
      CleanCatSim v rScr rCat (rSys.image ∪ rCat.image ∪
      rScr.image) P_fswap.eval (.circuit P_fswap) :=
      CleanCatSim.of_circuit_disjoint v rScr rCat _ P_fswap
        (Finset.disjoint_of_subset_left (Circuit.support_onRegister_subset rSys _)
          (hdisj_img2 hs_scr))
        (fun q hq ↦ by
          have hm := Circuit.support_onRegister_subset rSys _ hq
          rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
          exact hscat.apply_not_mem_right i)
        (Finset.Subset.trans (Circuit.support_onRegister_subset rSys _)
          (Finset.Subset.trans Finset.subset_union_left Finset.subset_union_left))
    have hfsi_cc :
      CleanCatSim v rScr rCat (rSys.image ∪ rCat.image ∪
      rScr.image) P_fswap.inverse.eval (.circuit P_fswap.inverse) :=
      CleanCatSim.of_circuit_disjoint v rScr rCat _ P_fswap.inverse
        (by
          rw [Circuit.support_inverse]
          exact Finset.disjoint_of_subset_left
            (Circuit.support_onRegister_subset rSys _) (hdisj_img2 hs_scr))
        (fun q hq ↦ by
          rw [Circuit.support_inverse] at hq
          have hm := Circuit.support_onRegister_subset rSys _ hq
          rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
          exact hscat.apply_not_mem_right i)
        (by
          rw [Circuit.support_inverse]
          exact Finset.Subset.trans (Circuit.support_onRegister_subset rSys _)
            (Finset.Subset.trans Finset.subset_union_left Finset.subset_union_left))
    let U_spinSw := cswapRegUnitary wSpin rB0 rB1 hsp_b0 hsp_b1 (sysBlock_disjoint rSys)
    have hsw_pres_all : PreservesOutside (rSys.image ∪ rCat.image ∪ rScr.image) U_spinSw :=
      (PreservesOutside.of_cswapReg wSpin rB0 rB1 hsp_b0 hsp_b1 (sysBlock_disjoint rSys)).mono
        (fun q hq ↦ by
        simp only [Finset.mem_union] at hq ⊢
        exact hq.elim (fun h1 ↦ Or.inl (Or.inl (h0sub h1))) (fun h2 ↦ Or.inl (Or.inl (h1sub h2))))
    have hsw_comm_scr :
      U_spinSw.1 * rScr.basisOutcomeProjector 0 = rScr.basisOutcomeProjector 0 * U_spinSw.1 := by
      have hpr : PreservesOutside rSys.image U_spinSw :=
        (PreservesOutside.of_cswapReg wSpin rB0 rB1 hsp_b0 hsp_b1 (sysBlock_disjoint rSys)).mono
          (fun q hq ↦ by
          exact (Finset.mem_union.mp hq).elim (fun h1 ↦ h0sub h1) (fun h2 ↦ h1sub h2))
      exact hpr.comm_reg_projector rScr (hdisj_img2 (QRegister.disjoint_comm.mp hs_scr)) 0
    have hsw_sim : CleanSim v rScr U_spinSw
        (cswapReg v wSpin rB0 rB1 wMsb hsp_b0 hsp_b1 (sysBlock_disjoint rSys) hsp_m hb0m hm_b1) :=
      (cleanSim_cswapReg v wSpin rB0 rB1 wMsb hsp_b0 hsp_b1
        (sysBlock_disjoint rSys) hsp_m hb0m hm_b1).expand_anc
        (fun q hm ↦ by
          simp only [QRegister.image_singleton, Finset.mem_singleton] at hm; subst hm
          rw [QRegister.mem_image]
          exact ⟨Fin.natAdd _ (Fin.natAdd _ (Fin.natAdd _ 0)), by
            simp [rScr, rRest, rExtra, QRegister.concat_apply_right]⟩)
        hsw_comm_scr
    have hsw_cat : CatEquiv rCat U_spinSw U_spinSw :=
      CatEquiv.of_cswapReg_disjoint rCat wSpin rB0 rB1 hsp_b0 hsp_b1
        (sysBlock_disjoint rSys) hsp_cat hb0cat
        (by
          rw [QRegister.disjoint_iff]
          intro i j heq
          exact hscat.apply_not_mem_left j (h1sub ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)))
    have hsw_cc : CleanCatSim v rScr rCat (rSys.image ∪ rCat.image ∪ rScr.image) U_spinSw _ :=
      CleanCatSim.of_cleanSim_catEquiv v rScr rCat _ hsw_sim hsw_cat hsw_pres_all hsw_comm_scr
    have hall_cc :=
      hfs_cc.seq hscr_cat (hsw_cc.seq hscr_cat (hqrom_cc.seq hscr_cat
      (hsw_cc.seq hscr_cat hfsi_cc)))
    -- Step 4: Congruence on P₀(rScr) -> matches orbReflSelectUnitary identically!
    let U_target :=
      orbReflSelectUnitary (beth := beth) rSys rOrb wSpin wEn hso hss hse hos hoe hsp_e K angles
    have hcomm_tgt : ∀ {m : ℕ} (r : QRegister m n),
        rSys.DisjointWires r → rOrb.DisjointWires r → wSpin ∉ r.image → wEn ∉ r.image →
        U_target.1 * r.basisOutcomeProjector 0 = r.basisOutcomeProjector 0 * U_target.1 := by
      intro m r hsr hor hspr her
      apply matrix_ext_ket; intro β
      simp only [← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases hr0 : ∀ i, β (r i) = 0
      · rw [ite_eq_left hr0, orbReflSelectUnitary_mulVec_ket (Nat.pos_of_ne_zero hN),
          embedMatrix_mulVec_ket, Matrix.mulVec_sum]
        refine Finset.sum_congr rfl fun l _ ↦ ?_
        rw [Matrix.mulVec_smul, ket_reg_projector_zero]
        have hwr0 : ∀ i, writeReg β rSys (basisBits (2 * N) l) (r i) = 0 := fun i ↦ by
          rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hsr.ne j i hj), hr0 i]
        simp [hwr0]
      · rw [ite_eq_right hr0, Matrix.mulVec_zero,
          orbReflSelectUnitary_mulVec_ket (Nat.pos_of_ne_zero hN),
          embedMatrix_mulVec_ket, Matrix.mulVec_sum]
        symm; refine Finset.sum_eq_zero fun l _ ↦ ?_
        rw [Matrix.mulVec_smul, ket_reg_projector_zero]
        have hwr0 : ¬ ∀ i, writeReg β rSys (basisBits (2 * N) l) (r i) = 0 :=
          fun hall ↦ hr0 fun i ↦ by
          have := hall i
          rwa [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hsr.ne j i hj)] at this
        simp [hwr0]
    have ho_scr : rOrb.DisjointWires rScr := by
      rw [QRegister.disjoint_iff]; intro i j
      refine Fin.addCases (fun j₁ ↦ ?_) (fun j₂ ↦ ?_) j
      · rw [QRegister.concat_apply_left]; exact hoa.ne i j₁
      · rw [QRegister.concat_apply_right]
        refine Fin.addCases (fun j₂₁ ↦ ?_) (fun j₂₂ ↦ ?_) j₂
        · rw [QRegister.concat_apply_left]
          refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) j₂₁
          · rw [QRegister.concat_apply_left]; exact hooh.ne i a
          · rw [QRegister.concat_apply_right]; exact hoanc.ne i b
        · rw [QRegister.concat_apply_right]
          refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) j₂₂
          · rw [QRegister.concat_apply_left]; exact hok.ne i a
          · rw [QRegister.concat_apply_right];
            exact (QRegister.ne_apply_of_not_mem_image rOrb wMsb hom i).symm
    have hsp_scr : wSpin ∉ rScr.image := fun hm ↦ by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨j, hj⟩; revert hj
      refine Fin.addCases (fun j₁ hj ↦ ?_) (fun j₂ hj ↦ ?_) j
      · dsimp only [rScr] at hj; rw [QRegister.concat_apply_left] at hj;
        exact hsp_a ((QRegister.mem_image _ _).mpr ⟨j₁, hj⟩)
      · dsimp only [rScr] at hj; rw [QRegister.concat_apply_right] at hj; revert hj
        refine Fin.addCases (fun j₂₁ hj ↦ ?_) (fun j₂₂ hj ↦ ?_) j₂
        · dsimp only [rRest] at hj; rw [QRegister.concat_apply_left] at hj; revert hj
          refine Fin.addCases (fun a hj ↦ ?_) (fun b hj ↦ ?_) j₂₁
          · rw [QRegister.concat_apply_left] at hj;
            exact hsp_oh ((QRegister.mem_image _ _).mpr ⟨a, hj⟩)
          · rw [QRegister.concat_apply_right] at hj;
            exact hsp_anc ((QRegister.mem_image _ _).mpr ⟨b, hj⟩)
        · dsimp only [rRest] at hj; rw [QRegister.concat_apply_right] at hj; revert hj
          refine Fin.addCases (fun a hj ↦ ?_) (fun b hj ↦ ?_) j₂₂
          · dsimp only [rExtra] at hj; rw [QRegister.concat_apply_left] at hj;
            exact hsp_k ((QRegister.mem_image _ _).mpr ⟨a, hj⟩)
          · dsimp only [rExtra] at hj; rw [QRegister.concat_apply_right] at hj; exact hsp_m hj.symm
    have he_scr : wEn ∉ rScr.image := fun hm ↦ by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨j, hj⟩; revert hj
      refine Fin.addCases (fun j₁ hj ↦ ?_) (fun j₂ hj ↦ ?_) j
      · dsimp only [rScr] at hj; rw [QRegister.concat_apply_left] at hj;
        exact he_a ((QRegister.mem_image _ _).mpr ⟨j₁, hj⟩)
      · dsimp only [rScr] at hj; rw [QRegister.concat_apply_right] at hj; revert hj
        refine Fin.addCases (fun j₂₁ hj ↦ ?_) (fun j₂₂ hj ↦ ?_) j₂
        · dsimp only [rRest] at hj; rw [QRegister.concat_apply_left] at hj; revert hj
          refine Fin.addCases (fun a hj ↦ ?_) (fun b hj ↦ ?_) j₂₁
          · rw [QRegister.concat_apply_left] at hj;
            exact he_oh ((QRegister.mem_image _ _).mpr ⟨a, hj⟩)
          · rw [QRegister.concat_apply_right] at hj;
            exact he_anc ((QRegister.mem_image _ _).mpr ⟨b, hj⟩)
        · dsimp only [rRest] at hj; rw [QRegister.concat_apply_right] at hj; revert hj
          refine Fin.addCases (fun a hj ↦ ?_) (fun b hj ↦ ?_) j₂₂
          · dsimp only [rExtra] at hj; rw [QRegister.concat_apply_left] at hj;
            exact he_k ((QRegister.mem_image _ _).mpr ⟨a, hj⟩)
          · dsimp only [rExtra] at hj; rw [QRegister.concat_apply_right] at hj; exact he_m hj.symm
    refine hall_cc.congr (hcomm_tgt rScr hs_scr ho_scr hsp_scr he_scr)
      (hcomm_tgt rCat hscat hocat hsp_cat he_cat) ?_
    -- Prove exact ket-by-ket equality on P₀(rScr)!
    apply matrix_ext_ket; intro β
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases hscr0 : ∀ i, β (rScr i) = 0
    · rw [ite_eq_left hscr0]
      have hang0 : ∀ pos, β (rAngAll pos) = 0 := fun pos ↦ by
        simpa [rScr, QRegister.concat_apply_left] using hscr0 (Fin.castAdd _ pos)
      have hP_fswap_eval : P_fswap.eval = rSys.embedUnitary (fswapDeinterleave N).eval :=
        Circuit.eval_onRegister rSys (fswapDeinterleave N)
      have hP_fswapi_eval : P_fswap.inverse.eval = rSys.embedUnitary (fswapDeinterleave N).eval⁻¹ :=
        by
        rw [Circuit.eval_inverse, hP_fswap_eval, QRegister.embedUnitary_inv]
      rw [hP_fswap_eval, hP_fswapi_eval, orbReflSelectUnitary_mulVec_ket (Nat.pos_of_ne_zero hN)]
      -- First prove the inner QROM-conjugated Givens block equals rSys.embedUnitary (U_giv *
      -- Z0^{en} * U_giv†)!
      have hinner : ∀ γ : BitAssignment n, (∀ pos, γ (rAngAll pos) = 0) →
          (U_xOut * (U_sw_eff * U_cz * U_sw_eff⁻¹) * U_xOut).1 *ᵥ ket γ =
            (rSys.embedUnitary (if (γ wEn).val = 1 then
              givensSweepUnitary beth (if regNat rOrb γ <
                K then angles (regNat rOrb γ) else 0) 0 N le_rfl *
                (Circuit.Z (⟨0, by omega⟩ : Fin (2 * N))).eval *
                (givensSweepUnitary beth (if regNat rOrb γ <
                  K then angles (regNat rOrb γ) else 0) 0 N le_rfl)⁻¹
            else 1)).1 *ᵥ ket γ := by
        intro γ hγ_ang0
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
        let k_vec : Fin N → ℤ := if regNat rOrb γ < K then angles (regNat rOrb γ) else 0
        rcases bit_cases (γ wEn) with hen0 | hen1
        · -- wEn = 0: CZ acts as 1, so U_sw_eff * 1 * U_sw_eff⁻¹ = 1, and U_xOut * 1 * U_xOut = 1!
          have hval0 : (γ wEn).val ≠ 1 := by simp [hen0]
          rw [ite_eq_right hval0, QRegister.embedUnitary_one, Submonoid.coe_one, Matrix.one_mulVec]
          have hγ' : U_xOut.1 *ᵥ ket γ = ket γ := by
            dsimp only [U_xOut, xorLoadUnitary]; rw [involUnitary_mulVec_ket]
            congr 1; funext q
            by_cases hm : q ∈ rAngAll.image
            · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
              rw [xorLoadFn_apply_reg]; simp [f_out, hen0]
            · exact xorLoadFn_apply_outside _ _ _ _ hm
          have hcz_id : ∀ δ : BitAssignment n, δ wEn = 0 → U_cz.1 *ᵥ ket δ = ket δ := fun δ hδ ↦ by
            rw [show U_cz = (circuitCZ wEn (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩) h_en_z0).eval from rfl,
              ket_circuitCZ]; simp [hδ]
          have hsw_inv_en : ∀ δ : BitAssignment n, δ wEn = 0 →
              U_cz.1 *ᵥ ((U_sw_eff⁻¹).1 *ᵥ ket δ) = (U_sw_eff⁻¹).1 *ᵥ ket δ := by
            intro δ hδ
            have hP0 : (QRegister.singleton wEn).basisOutcomeProjector 0 *ᵥ ket δ = ket δ := by
              rw [ket_singleton_projector]; simp [hδ]
            have hcz_P : U_cz.1 * (QRegister.singleton wEn).basisOutcomeProjector 0 =
                (QRegister.singleton wEn).basisOutcomeProjector 0 := by
              apply matrix_ext_ket; intro α
              simp only [← Matrix.mulVec_mulVec, ket_singleton_projector, Fin.val_zero,
                Nat.cast_zero]
              by_cases h0 : α wEn = 0
              · rw [ite_eq_left h0, hcz_id α h0]
              · rw [ite_eq_right h0, Matrix.mulVec_zero]
            have hsw_comm_en : (U_sw_eff⁻¹).1 * (QRegister.singleton wEn).basisOutcomeProjector 0 =
                (QRegister.singleton wEn).basisOutcomeProjector 0 * (U_sw_eff⁻¹).1 := by
              by_cases hb0 : beth = 0
              · simp [U_sw_eff, hb0]
              · simp only [U_sw_eff, hb0, ↓reduceIte, ← ctrlGivensSweepInv_eq_inv]
                have hcg : ∀ (q0 q1 : Wire n) (h01 : q0 ≠ q1) (rAng : QRegister (beth - 1) n)
                    (h0a : q0 ∉ rAng.image) (h1a : q1 ∉ rAng.image),
                    wEn ≠ q0 → wEn ≠ q1 →
                    (ctrlGivensUnitary true q0 q1 h01 rAng h0a h1a).1 *
                      (QRegister.singleton wEn).basisOutcomeProjector 0 =
                      (QRegister.singleton wEn).basisOutcomeProjector 0 *
                        (ctrlGivensUnitary true q0 q1 h01 rAng h0a h1a).1 := by
                  intro q0 q1 h01 rAng h0a h1a hne0 hne1
                  apply matrix_ext_ket; intro α
                  simp only [← Matrix.mulVec_mulVec, ket_singleton_projector, Fin.val_zero,
                    Nat.cast_zero]
                  by_cases h0 : α wEn = 0
                  · rw [ite_eq_left h0, ctrlGivensUnitary_mulVec_ket, givens2QUnitary_mulVec_ket]
                    by_cases h01eq : α q0 = α q1
                    · rw [ite_eq_left h01eq, ket_singleton_projector]; simp [h0]
                    · rw [ite_eq_right h01eq]
                      by_cases h0z : α q0 = 1
                      · rw [ite_eq_left h0z]
                        simp only [Matrix.mulVec_add, Matrix.mulVec_smul, ket_singleton_projector,
                          Fin.val_zero, Nat.cast_zero, Function.update_of_ne hne1,
                            Function.update_of_ne hne0, h0, ↓reduceIte]
                      · rw [ite_eq_right h0z]
                        simp only [Matrix.mulVec_add, Matrix.mulVec_smul, ket_singleton_projector,
                          Fin.val_zero, Nat.cast_zero, Function.update_of_ne hne1,
                            Function.update_of_ne hne0, h0, ↓reduceIte]
                  · rw [ite_eq_right h0, Matrix.mulVec_zero, ctrlGivensUnitary_mulVec_ket,
                      givens2QUnitary_mulVec_ket]
                    by_cases h01eq : α q0 = α q1
                    · rw [ite_eq_left h01eq, ket_singleton_projector]; simp [h0]
                    · rw [ite_eq_right h01eq]
                      by_cases h0z : α q0 = 1
                      · rw [ite_eq_left h0z]
                        simp only [Matrix.mulVec_add, Matrix.mulVec_smul, ket_singleton_projector,
                          Fin.val_zero, Nat.cast_zero, Function.update_of_ne hne1,
                            Function.update_of_ne hne0, h0, ↓reduceIte,
                          smul_zero, add_zero]
                      · rw [ite_eq_right h0z]
                        simp only [Matrix.mulVec_add, Matrix.mulVec_smul, ket_singleton_projector,
                          Fin.val_zero, Nat.cast_zero, Function.update_of_ne hne1,
                            Function.update_of_ne hne0, h0, ↓reduceIte,
                          smul_zero, add_zero]
                have hsi : ∀ (m : ℕ) (hm : m ≤ N),
                    (ctrlGivensSweepInv rB0 rAngAll hb0a m hm).1 *
                      (QRegister.singleton wEn).basisOutcomeProjector 0 =
                      (QRegister.singleton wEn).basisOutcomeProjector 0 *
                        (ctrlGivensSweepInv rB0 rAngAll hb0a m hm).1 := by
                  intro m; induction m with
                  | zero => intro _; simp [ctrlGivensSweepInv]
                  | succ m ih =>
                      cases m with
                      | zero => intro _; simp [ctrlGivensSweepInv]
                      | succ m =>
                          intro hm;
                          simp only [ctrlGivensSweepInv, Submonoid.coe_mul, Matrix.mul_assoc]
                          rw [hcg _ _ _ _ _ _ (fun h ↦ hse (h0sub ((QRegister.mem_image _ _).mpr ⟨_,
                            h.symm⟩)))
                            (fun h ↦ hse (h0sub ((QRegister.mem_image _ _).mpr ⟨_, h.symm⟩))),
                            ← Matrix.mul_assoc, ih (by omega), Matrix.mul_assoc]
                exact hsi N le_rfl
            set P_en := (QRegister.singleton wEn).basisOutcomeProjector 0
            calc U_cz.1 *ᵥ ((U_sw_eff⁻¹).1 *ᵥ ket δ)
                = U_cz.1 *ᵥ ((U_sw_eff⁻¹).1 *ᵥ (P_en *ᵥ ket δ)) := by rw [hP0]
              _ = U_cz.1 *ᵥ (P_en *ᵥ ((U_sw_eff⁻¹).1 *ᵥ ket δ)) := by
                    congr 1; rw [Matrix.mulVec_mulVec, hsw_comm_en, ← Matrix.mulVec_mulVec]
              _ = (U_cz.1 * P_en) *ᵥ ((U_sw_eff⁻¹).1 *ᵥ ket δ) := by rw [Matrix.mulVec_mulVec]
              _ = P_en *ᵥ ((U_sw_eff⁻¹).1 *ᵥ ket δ) := by rw [hcz_P]
              _ = (U_sw_eff⁻¹).1 *ᵥ ket δ := by
                    rw [Matrix.mulVec_mulVec, ← hsw_comm_en, ← Matrix.mulVec_mulVec, hP0]
          rw [hγ', hsw_inv_en γ hen0]
          have hcancel : U_sw_eff.1 *ᵥ (U_sw_eff⁻¹).1 *ᵥ ket γ = ket γ := by
            rw [Matrix.mulVec_mulVec, ← Submonoid.coe_mul, mul_inv_cancel, Submonoid.coe_one,
              Matrix.one_mulVec]
          rw [hcancel, hγ']
        · -- wEn = 1: U_xOut loads givensAngleBits(k_vec), sweeps match givensSweepUnitary!
          have hval1 : (γ wEn).val = 1 := by simp [hen1, ZMod.val_one]
          rw [ite_eq_left hval1]
          set γ1 := xorLoadFn rAngAll f_out γ
          have hXγ : U_xOut.1 *ᵥ ket γ = ket γ1 := by
            dsimp only [U_xOut, xorLoadUnitary]; rw [involUnitary_mulVec_ket]
          have hγ1_load : ∀ pos, γ1 (rAngAll pos) = givensAngleBits N beth k_vec pos := fun pos ↦ by
            dsimp only [γ1, f_out, k_vec]
            rw [xorLoadFn_apply_reg, hγ_ang0 pos, zero_add]
            by_cases hK : regNat rOrb γ < K
            · simp [hen1, hK]
            · simp only [hen1, hK, and_false, ↓reduceIte]
              unfold givensAngleBits; split_ifs <;> simp
          have hγ1_en : γ1 wEn = 1 :=
            by rw [show γ1 wEn = γ wEn from xorLoadFn_apply_outside _ _ _ _ he_a, hen1]
          have hγ1_orb : regNat rOrb γ1 = regNat rOrb γ := by
            unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
            exact xorLoadFn_apply_outside _ _ _ _ (hoa.apply_not_mem_right i)
          have hγ1_sys : ∀ l, writeReg γ1 rSys (basisBits (2 * N) l) =
              xorLoadFn rAngAll f_out (writeReg γ rSys (basisBits (2 * N) l)) := fun l ↦ by
            funext q
            have hf_wr : f_out (writeReg γ rSys (basisBits (2 * N) l)) = f_out γ := by
              have h1 : writeReg γ rSys (basisBits (2 * N) l) wEn = γ wEn :=
                writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                  hi⟩ ↦ hse ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))
              have h2 : regNat rOrb (writeReg γ rSys (basisBits (2 * N) l)) = regNat rOrb γ := by
                unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
                exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hso.ne j i hj)
              simp only [f_out, h1, h2]
            by_cases hms : q ∈ rSys.image
            · rw [QRegister.mem_image] at hms; rcases hms with ⟨i, rfl⟩
              rw [writeReg_apply_reg, xorLoadFn_apply_outside _ _ _ _ (hsa.apply_not_mem_right i),
                writeReg_apply_reg]
            · have hnots : q ∉ Set.range rSys.wires :=
                fun ⟨i, hi⟩ ↦ hms ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
              rw [writeReg_apply_of_not_mem _ _ _ _ hnots]
              by_cases hma : q ∈ rAngAll.image
              · rw [QRegister.mem_image] at hma; rcases hma with ⟨i, rfl⟩
                dsimp only [γ1]
                rw [xorLoadFn_apply_reg, xorLoadFn_apply_reg, hf_wr,
                  writeReg_apply_of_not_mem _ _ _ _ hnots]
              · dsimp only [γ1]
                rw [xorLoadFn_apply_outside _ _ _ _ hma, xorLoadFn_apply_outside _ _ _ _ hma,
                  writeReg_apply_of_not_mem _ _ _ _ hnots]
          have hcz_eq : ∀ δ : BitAssignment n, δ wEn = 1 →
              U_cz.1 *ᵥ ket δ = (rSys.embedUnitary (Circuit.Z (⟨0,
                by omega⟩ : Fin (2 * N))).eval).1 *ᵥ ket δ := by
            intro δ hδ
            rw [show U_cz = (circuitCZ wEn (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩) h_en_z0).eval from rfl,
              ket_circuitCZ, ← Circuit.eval_onRegister]
            have hZ_on : ((Circuit.Z (⟨0, by omega⟩ : Fin (2 * N))).onRegister rSys) =
                Circuit.Z (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩) := by
              simp only [Circuit.Z, Circuit.single, Circuit.onRegister_relocates_gate]; congr 1
            rw [hZ_on, ket_Z]
            rcases bit_cases (δ (rB0 ⟨0, Nat.pos_of_ne_zero hN⟩)) with hb2 | hb2 <;>
              simp [hδ, hb2, bitSign]
          have hmid_on_γ1 : (U_sw_eff * U_cz * U_sw_eff⁻¹).1 *ᵥ ket γ1 =
              (rSys.embedUnitary (givensSweepUnitary beth k_vec 0 N le_rfl *
                (Circuit.Z (⟨0, by omega⟩ : Fin (2 * N))).eval *
                (givensSweepUnitary beth k_vec 0 N le_rfl)⁻¹)).1 *ᵥ ket γ1 := by
            cases beth with
            | zero =>
                simp only [U_sw_eff, ↓reduceIte, inv_one, one_mul, mul_one]
                have hgs0 : givensSweepUnitary 0 k_vec 0 N le_rfl = 1 :=
                  givensSweepUnitary_beth_zero k_vec 0 N le_rfl
                rw [hgs0, inv_one, one_mul, mul_one]
                exact hcz_eq γ1 hγ1_en
            | succ b' =>
                simp only [U_sw_eff, Nat.succ_ne_zero, ↓reduceIte, ← ctrlGivensSweepInv_eq_inv,
                  Submonoid.coe_mul, QRegister.embedUnitary_mul, ← Matrix.mulVec_mulVec]
                rw [ctrlGivensSweepInv_mulVec_ket_of_load rSys rAngAll hsa k_vec γ1 hγ1_load N
                  le_rfl]
                simp only [Nat.add_sub_cancel]
                set Ginv : Unitary (2 ^ (2 * N)) := (givensSweepUnitary (b' + 1) k_vec 0 N le_rfl)⁻¹
                rw [show (rSys.embedUnitary Ginv).1 *ᵥ ket γ1 =
                      ∑ l, Ginv.1 l (localIdx rSys γ1) • ket (writeReg γ1 rSys (basisBits (2 *
                        N) l)) from by
                    rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]]
                simp only [Matrix.mulVec_sum, Matrix.mulVec_smul]
                refine Finset.sum_congr rfl fun l _ ↦ ?_
                congr 1
                set δ := writeReg γ1 rSys (basisBits (2 * N) l)
                have hδ_en : δ wEn = 1 := by
                  dsimp only [δ]
                  rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                    hi⟩ ↦ hse ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)), hγ1_en]
                rw [hcz_eq δ hδ_en]
                set Zloc : Unitary (2 ^ (2 * N)) := (Circuit.Z (⟨0, by omega⟩ : Fin (2 * N))).eval
                rw [show (rSys.embedUnitary Zloc).1 *ᵥ ket δ =
                      ∑ l', Zloc.1 l' (localIdx rSys δ) • ket (writeReg δ rSys (basisBits (2 *
                        N) l')) from by
                    rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]]
                simp only [Matrix.mulVec_sum, Matrix.mulVec_smul]
                refine Finset.sum_congr rfl fun l' _ ↦ ?_
                congr 1
                set δ' := writeReg δ rSys (basisBits (2 * N) l')
                have hδ'_load : ∀ pos, δ' (rAngAll pos) = givensAngleBits N (b' + 1) k_vec pos :=
                  fun pos ↦ by
                  dsimp only [δ', δ]
                  rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hsa.ne i pos hi),
                    writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hsa.ne i pos hi), hγ1_load pos]
                have hfwd :=
                  ctrlGivensSweepFwd_mulVec_ket_of_load rSys rAngAll hsa k_vec δ' hδ'_load N le_rfl
                simp only [Nat.add_sub_cancel] at hfwd
                exact hfwd
          simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec] at hmid_on_γ1
          rw [hXγ, hmid_on_γ1]
          set Mloc : Unitary (2 ^ (2 * N)) :=
            givensSweepUnitary beth k_vec 0 N le_rfl *
              (Circuit.Z (⟨0, by omega⟩ : Fin (2 * N))).eval *
              (givensSweepUnitary beth k_vec 0 N le_rfl)⁻¹
          rw [show (rSys.embedUnitary Mloc).1 *ᵥ ket γ1 =
                ∑ l, Mloc.1 l (localIdx rSys γ1) • ket (writeReg γ1 rSys (basisBits (2 *
                  N) l)) from by
              rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]]
          rw [show (rSys.embedUnitary Mloc).1 *ᵥ ket γ =
                ∑ l, Mloc.1 l (localIdx rSys γ) • ket (writeReg γ rSys (basisBits (2 *
                  N) l)) from by
              rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]]
          rw [Matrix.mulVec_sum]
          have hloc_γ1 : localIdx rSys γ1 = localIdx rSys γ := by
            unfold localIdx; congr 1; funext i;
            exact xorLoadFn_apply_outside _ _ _ _ (hsa.apply_not_mem_right i)
          rw [hloc_γ1]
          refine Finset.sum_congr rfl fun l _ ↦ ?_
          rw [Matrix.mulVec_smul]; congr 1
          rw [hγ1_sys l]
          dsimp only [U_xOut, xorLoadUnitary]
          rw [involUnitary_mulVec_ket, xorLoadFn_invol rAngAll f_out hf_out]
      -- Now apply `hinner` after `fswap` and `U_spinSw`, and finish with
      -- `cswap_sysBlocks_conj_givensSweep` + `fswap_givensSweep_conj_Z0`!
      set U_fs : Unitary (2 ^ (2 * N)) := (fswapDeinterleave N).eval
      have h_pres_outside : ∀ γ : BitAssignment n,
          (∀ pos, γ (rAngAll pos) = 0) →
          ∀ l : Fin (2 ^ (2 * N)),
            (∀ pos, writeReg γ rSys (basisBits (2 * N) l) (rAngAll pos) = 0) ∧
            writeReg γ rSys (basisBits (2 * N) l) wEn = γ wEn ∧
            writeReg γ rSys (basisBits (2 * N) l) wSpin = γ wSpin ∧
            regNat rOrb (writeReg γ rSys (basisBits (2 * N) l)) = regNat rOrb γ := by
        intro γ hγ l
        refine ⟨fun pos ↦ by
          rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hsa.ne i pos hi), hγ pos],
          writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hse ((QRegister.mem_image _ _).mpr ⟨i,
            hi⟩)),
          writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hss ((QRegister.mem_image _ _).mpr ⟨i,
            hi⟩)),
          by unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
             exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hso.ne j i hj)⟩
      -- Evaluate `U_fswap` on `ket β` -> linear combo of `ket γ` with same `wEn, wSpin, rOrb,
      -- rAngAll = 0`!
      rw [show (rSys.embedUnitary U_fs).1 *ᵥ ket β =
            ∑ l, U_fs.1 l (localIdx rSys β) • ket (writeReg β rSys (basisBits (2 * N) l)) from by
          rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]]
      simp only [Matrix.mulVec_sum, Matrix.mulVec_smul]
      have hstep : ∀ l : Fin (2 ^ (2 * N)),
          (rSys.embedUnitary U_fs⁻¹).1 *ᵥ U_spinSw.1 *ᵥ
            (U_xOut.1 *ᵥ (U_sw_eff.1 *ᵥ (U_cz.1 *ᵥ ((U_sw_eff⁻¹).1 *ᵥ
              (U_xOut.1 *ᵥ (U_spinSw.1 *ᵥ ket (writeReg β rSys (basisBits (2 * N) l)))))))) =
          (rSys.embedUnitary (U_fs⁻¹ *
            (if (β wEn).val = 1 then
              givensSweepUnitary beth (if regNat rOrb β <
                K then angles (regNat rOrb β) else 0) (bitFin2 (β wSpin)) N le_rfl *
                (Circuit.Z ⟨(bitFin2 (β wSpin)).val * N,
                  by simpa using spinBlock_lt (bitFin2 (β wSpin)) (Nat.pos_of_ne_zero hN)⟩).eval *
                (givensSweepUnitary beth (if regNat rOrb β <
                  K then angles (regNat rOrb β) else 0) (bitFin2 (β wSpin)) N le_rfl)⁻¹
            else 1))).1 *ᵥ ket (writeReg β rSys (basisBits (2 * N) l)) := by
        intro l
        set γ := writeReg β rSys (basisBits (2 * N) l)
        obtain ⟨hγ_ang, hγ_en, hγ_sp, hγ_orb⟩ := h_pres_outside β hang0 l
        set γ_sw := cswapRegFn wSpin rB0 rB1 γ
        have hsw_γ : U_spinSw.1 *ᵥ ket γ = ket γ_sw := by
          dsimp only [U_spinSw, cswapRegUnitary]; rw [involUnitary_mulVec_ket]
        have hγsw_ang : ∀ pos, γ_sw (rAngAll pos) = 0 := fun pos ↦ by
          dsimp only [γ_sw, γ]
          rw [cswapRegFn_apply_outside _ _ _ _ _ (hb0a.apply_not_mem_left pos)
            (fun h ↦ hsa.apply_not_mem_left pos (h1sub h)), hγ_ang pos]
        have hγsw_en : γ_sw wEn = β wEn := by
          dsimp only [γ_sw, γ]
          rw [cswapRegFn_apply_outside _ _ _ _ _ (fun h ↦ hse (h0sub h)) (fun h ↦ hse (h1sub h)),
            hγ_en]
        have hγsw_orb : regNat rOrb γ_sw = regNat rOrb β := by
          rw [← hγ_orb]; unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm;
          funext i
          dsimp only [γ_sw]
          exact cswapRegFn_apply_outside _ _ _ _ _
            (fun h ↦ by
              have h' := h0sub h; rw [QRegister.mem_image] at h'
              rcases h' with ⟨j,
                hj⟩; exact hso.ne j i hj)
            (fun h ↦ by
              have h' := h1sub h; rw [QRegister.mem_image] at h'
              rcases h' with ⟨j,
                hj⟩; exact hso.ne j i hj)
        have hinner_sw := hinner γ_sw hγsw_ang
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec] at hinner_sw
        rw [hsw_γ, hinner_sw, hγsw_en, hγsw_orb, ← hsw_γ]
        -- Combine U_spinSw * embedUnitary(...) * U_spinSw via cswap_sysBlocks_conj_givensSweep!
        by_cases hen : (β wEn).val = 1
        · simp only [hen, ↓reduceIte]
          have hconj := cswap_sysBlocks_conj_givensSweep (Nat.pos_of_ne_zero hN) beth
            (if regNat rOrb β < K then angles (regNat rOrb β) else 0) rSys wSpin hss γ
          simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec] at hconj
          rw [hconj]; dsimp only [γ]; simp only [hγ_sp]
          rw [QRegister.embedUnitary_mul, Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
          congr 2
          rcases bit_cases (β wSpin) with hsp0 | hsp1
          · have hne1 : β wSpin ≠ 1 := by simp [hsp0]
            have hbf : bitFin2 (β wSpin) = 0 := by apply Fin.ext; simp [bitFin2, hsp0]
            have hz0 : (⟨0, by omega⟩ : Fin (2 * N)) =
                ⟨(0 : Fin 2).val * N, by simpa using spinBlock_lt 0 (Nat.pos_of_ne_zero hN)⟩ := by
              ext; simp
            simp only [hne1, ↓reduceIte, hbf, hz0]
          · have hbf1 : bitFin2 1 = 1 := by apply Fin.ext; simp [bitFin2, ZMod.val_one]
            have hz1 : (⟨N, by omega⟩ : Fin (2 * N)) =
                ⟨(1 : Fin 2).val * N, by simpa using spinBlock_lt 1 (Nat.pos_of_ne_zero hN)⟩ := by
              ext; simp
            simp only [hsp1, ↓reduceIte, hbf1, hz1]
        · simp only [hen, ↓reduceIte, QRegister.embedUnitary_one, Submonoid.coe_one,
            Matrix.one_mulVec,
            mul_one]
          have hsw2 : U_spinSw.1 *ᵥ U_spinSw.1 *ᵥ ket γ = ket γ := by
            rw [Matrix.mulVec_mulVec, ← Submonoid.coe_mul,
              show U_spinSw * U_spinSw = 1 from involUnitary_mul_self _ _,
              Submonoid.coe_one, Matrix.one_mulVec]
          rw [hsw2]
      have hrewrite : ∀ l : Fin (2 ^ (2 * N)),
          (rSys.embedUnitary U_fs⁻¹).1 *ᵥ U_spinSw.1 *ᵥ U_xOut.1 *ᵥ U_sw_eff.1 *ᵥ U_cz.1 *ᵥ
            (U_sw_eff⁻¹).1 *ᵥ U_xOut.1 *ᵥ U_spinSw.1 *ᵥ ket (writeReg β rSys (basisBits (2 *
              N) l)) =
          (rSys.embedUnitary (U_fs⁻¹ *
            (if (β wEn).val = 1 then
              givensSweepUnitary beth (if regNat rOrb β <
                K then angles (regNat rOrb β) else 0) (bitFin2 (β wSpin)) N le_rfl *
                (Circuit.Z ⟨(bitFin2 (β wSpin)).val * N,
                  by simpa using spinBlock_lt (bitFin2 (β wSpin)) (Nat.pos_of_ne_zero hN)⟩).eval *
                (givensSweepUnitary beth (if regNat rOrb β <
                  K then angles (regNat rOrb β) else 0) (bitFin2 (β wSpin)) N le_rfl)⁻¹
            else 1))).1 *ᵥ ket (writeReg β rSys (basisBits (2 * N) l)) := hstep
      simp_rw [hrewrite, ← Matrix.mulVec_smul]
      rw [← Matrix.mulVec_sum, ← embedMatrix_mulVec_ket, Matrix.mulVec_mulVec,
        QRegister.embedUnitary_val, ← QRegister.embedMatrix_mul]
      congr 2
      by_cases hen : (β wEn).val = 1
      · simp only [hen, ↓reduceIte]
        have hfg := fswap_givensSweep_conj_Z0 (Nat.pos_of_ne_zero hN) beth
          (if regNat rOrb β < K then angles (regNat rOrb β) else 0) (bitFin2 (β wSpin))
        rw [← hfg]
        have hinv : ∀ U : Unitary (2 ^ (2 * N)), (U⁻¹ : Unitary (2 ^ (2 * N))).1 = U.1ᴴ :=
          fun U ↦ by
          rw [← Unitary.star_eq_inv]; rfl
        simp only [Submonoid.coe_mul, hinv, U_fs, Matrix.mul_assoc]
      · simp only [hen, ↓reduceIte, mul_one, ← Submonoid.coe_mul, inv_mul_cancel, Submonoid.coe_one]
    · rw [ite_eq_right hscr0, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero,
        Matrix.mulVec_zero,
        Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero,
          Matrix.mulVec_zero,
        Matrix.mulVec_zero]

end OrbReflSelect

/-!
## Section 4: `mSwCirc` (`4` `T`), `CleanCatSim.tempAnd_bracket`, Full `thcSelectDyn = D ;; M_sw ;;
D` & Hadamard Action
-/

section THCSelectFull

variable {Var : Type} {n : ℕ}

/-- `TOFF c₁ c₂ a` preserves every wire outside `{a}` (it is a classical involution only flipping
`a`). -/
theorem PreservesOutside.of_toff (c₁ c₂ a : Wire n) (h₁₂ : c₁ ≠ c₂) (h₁a : c₁ ≠ a) (h₂a : c₂ ≠ a) :
    PreservesOutside ({a} : Finset (Wire n)) (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval := by
  let f : BitAssignment n → BitAssignment n := fun β ↦ Function.update β a (β a + β c₁ * β c₂)
  have hf : ∀ β, f (f β) = β := fun β ↦ by
    dsimp only [f]
    rw [Function.update_self, Function.update_of_ne h₁a, Function.update_of_ne h₂a,
      Function.update_idem,
      add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]
  have heq : (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval = involUnitary f hf := by
    apply unitary_ext_ket; intro β
    rw [ket_TOFF, involUnitary_mulVec_ket]
  rw [heq]
  exact PreservesOutside.of_invol hf {a} (fun β q hq ↦ by
    have hqa : q ≠ a := fun h ↦ hq (by simp [h])
    exact Function.update_of_ne hqa _ _)

/-- If `U` preserves `c₁, c₂, a`, then `TOFF(c₁, c₂, a) * U * TOFF(c₁, c₂, a)` commutes with
`P₀(a)`. -/
theorem PreservesOutside.comm_conj_toff {W : Finset (Wire n)} {U : Unitary (2 ^ n)}
    (c₁ c₂ a : Wire n) (h₁₂ : c₁ ≠ c₂) (h₁a : c₁ ≠ a) (h₂a : c₂ ≠ a)
    (hc₁W : c₁ ∉ W) (hc₂W : c₂ ∉ W) (haW : a ∉ W)
    (hpres : PreservesOutside W U) :
    let T_a := (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval
    (T_a * U * T_a).1 * (QRegister.singleton a).basisOutcomeProjector 0 =
      (QRegister.singleton a).basisOutcomeProjector 0 * (T_a * U * T_a).1 := by
  intro T_a
  apply matrix_ext_ket; intro β
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
  let b1 : Fin 2 := bitFin2 (β c₁)
  let b2 : Fin 2 := bitFin2 (β c₂)
  let β' : BitAssignment n := Function.update β a (β a + β c₁ * β c₂)
  let ba : Fin 2 := bitFin2 (β' a)
  let P_all : Matrix (Fin (2 ^ n)) (Fin (2 ^ n)) ℂ :=
    (QRegister.singleton a).basisOutcomeProjector ba *
      (QRegister.singleton c₂).basisOutcomeProjector b2 *
      (QRegister.singleton c₁).basisOutcomeProjector b1
  have hP_β' : P_all *ᵥ ket β' = ket β' := by
    dsimp only [P_all]
    have h1' : localIdx (QRegister.singleton c₁) β' = b1 := by
      rw [localIdx_singleton]; simp [b1, β', Function.update_of_ne h₁a]
    have h2' : localIdx (QRegister.singleton c₂) β' = b2 := by
      rw [localIdx_singleton]; simp [b2, β', Function.update_of_ne h₂a]
    have ha' : localIdx (QRegister.singleton a) β' = ba := by
      rw [localIdx_singleton]
    simp only [← Matrix.mulVec_mulVec, ket_reg_projector, h1', h2', ha', ↓reduceIte]
  have hU_comm_P : U.1 * P_all = P_all * U.1 := by
    dsimp only [P_all]
    have h1 := hpres a haW ba
    have h2 := hpres c₂ hc₂W b2
    have h3 := hpres c₁ hc₁W b1
    calc U.1 * ((QRegister.singleton a).basisOutcomeProjector ba *
          (QRegister.singleton c₂).basisOutcomeProjector b2 *
          (QRegister.singleton c₁).basisOutcomeProjector b1)
        = (U.1 * (QRegister.singleton a).basisOutcomeProjector ba) *
          (QRegister.singleton c₂).basisOutcomeProjector b2 *
          (QRegister.singleton c₁).basisOutcomeProjector b1 := by simp only [Matrix.mul_assoc]
      _ = (QRegister.singleton a).basisOutcomeProjector ba *
          (U.1 * (QRegister.singleton c₂).basisOutcomeProjector b2) *
          (QRegister.singleton c₁).basisOutcomeProjector b1 :=
            by rw [h1]; simp only [Matrix.mul_assoc]
      _ = (QRegister.singleton a).basisOutcomeProjector ba *
          (QRegister.singleton c₂).basisOutcomeProjector b2 *
          (U.1 * (QRegister.singleton c₁).basisOutcomeProjector b1) :=
            by rw [h2]; simp only [Matrix.mul_assoc]
      _ = (QRegister.singleton a).basisOutcomeProjector ba *
          (QRegister.singleton c₂).basisOutcomeProjector b2 *
          (QRegister.singleton c₁).basisOutcomeProjector b1 * U.1 :=
            by rw [h3]; simp only [Matrix.mul_assoc]
  have hPU : P_all *ᵥ (U.1 *ᵥ ket β') = U.1 *ᵥ ket β' := by
    rw [Matrix.mulVec_mulVec, ← hU_comm_P, ← Matrix.mulVec_mulVec, hP_β']
  have hT_P : ∀ γ : BitAssignment n,
      ((QRegister.singleton a).basisOutcomeProjector 0 * T_a.1 * P_all) *ᵥ ket γ =
        if β a = 0 then (T_a.1 * P_all) *ᵥ ket γ else 0 := by
    intro γ
    simp only [← Matrix.mulVec_mulVec, P_all]
    rw [ket_reg_projector, localIdx_singleton]
    by_cases h1 : b1 = bitFin2 (γ c₁)
    · rw [ite_eq_left h1, ket_reg_projector, localIdx_singleton]
      by_cases h2 : b2 = bitFin2 (γ c₂)
      · rw [ite_eq_left h2, ket_reg_projector, localIdx_singleton]
        by_cases ha : ba = bitFin2 (γ a)
        · rw [ite_eq_left ha]
          dsimp only [T_a]
          rw [ket_TOFF, ket_singleton_projector, Fin.val_zero, Nat.cast_zero, Function.update_self]
          have h1e : γ c₁ = β c₁ := ZMod.val_injective 2 (congrArg Fin.val h1).symm
          have h2e : γ c₂ = β c₂ := ZMod.val_injective 2 (congrArg Fin.val h2).symm
          have hae : γ a = β a + β c₁ * β c₂ := by
            have h := congrArg Fin.val ha
            dsimp only [ba, bitFin2, β'] at h
            rw [Function.update_self] at h
            exact (ZMod.val_injective 2 h).symm
          rw [hae, h1e, h2e, add_assoc, CharTwo.add_self_eq_zero, add_zero]
        · rw [ite_eq_right ha, Matrix.mulVec_zero, Matrix.mulVec_zero]; split_ifs <;> rfl
      · rw [ite_eq_right h2, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero];
        split_ifs <;> rfl
    · rw [ite_eq_right h1, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero,
        Matrix.mulVec_zero]
      split_ifs <;> rfl
  have hT_P_mat : (QRegister.singleton a).basisOutcomeProjector 0 * T_a.1 * P_all =
      if β a = 0 then T_a.1 * P_all else 0 := by
    apply matrix_ext_ket; intro γ; rw [hT_P γ]; split_ifs <;> simp
  rw [ket_singleton_projector, Fin.val_zero, Nat.cast_zero]
  have hTβ : T_a.1 *ᵥ ket β = ket β' := ket_TOFF c₁ c₂ a h₁₂ h₁a h₂a β
  by_cases ha0 : β a = 0
  · rw [ite_eq_left ha0, hTβ]
    calc T_a.1 *ᵥ U.1 *ᵥ ket β'
        = (T_a.1 * P_all) *ᵥ (U.1 *ᵥ ket β') := by rw [← Matrix.mulVec_mulVec, hPU]
      _ = ((QRegister.singleton a).basisOutcomeProjector 0 * T_a.1 * P_all) *ᵥ (U.1 *ᵥ ket β') := by
            rw [hT_P_mat, ite_eq_left ha0]
      _ = (QRegister.singleton a).basisOutcomeProjector 0 *ᵥ T_a.1 *ᵥ (P_all *ᵥ (U.1 *ᵥ ket β')) :=
        by
            simp only [Matrix.mul_assoc, ← Matrix.mulVec_mulVec]
      _ = (QRegister.singleton a).basisOutcomeProjector 0 *ᵥ T_a.1 *ᵥ U.1 *ᵥ ket β' := by rw [hPU]
  · rw [ite_eq_right ha0, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero, hTβ]
    symm
    calc (QRegister.singleton a).basisOutcomeProjector 0 *ᵥ T_a.1 *ᵥ U.1 *ᵥ ket β'
        = (QRegister.singleton a).basisOutcomeProjector 0 *ᵥ T_a.1 *ᵥ (P_all *ᵥ (U.1 *ᵥ ket β')) :=
          by rw [hPU]
      _ = ((QRegister.singleton a).basisOutcomeProjector 0 * T_a.1 * P_all) *ᵥ (U.1 *ᵥ ket β') := by
            simp only [Matrix.mul_assoc, ← Matrix.mulVec_mulVec]
      _ = 0 := by rw [hT_P_mat, ite_eq_right ha0, Matrix.zero_mulVec]

/-- Temporary-AND bracketing lifted to `CleanCatSim`! -/
theorem CleanCatSim.tempAnd_bracket [DecidableEq Var] (v : Var) {m b_cat : ℕ}
    (c₁ c₂ a : Wire n) (rRest : QRegister m n) (rCat : QRegister b_cat n) (W : Finset (Wire n))
    (h₁₂ : c₁ ≠ c₂) (h₁a : c₁ ≠ a) (h₂a : c₂ ≠ a)
    (hdisj : (QRegister.singleton a).DisjointWires rRest)
    (hc₁ : c₁ ∉ rRest.image) (hc₂ : c₂ ∉ rRest.image)
    (hc₁_cat : c₁ ∉ rCat.image) (hc₂_cat : c₂ ∉ rCat.image) (ha_cat : a ∉ rCat.image)
    (hc₁W : c₁ ∉ W) (hc₂W : c₂ ∉ W) (haW : a ∉ W)
    {U_mid : Unitary (2 ^ n)} {P_mid : DynamicCircuit Var n}
    (hmid : CleanCatSim v rRest rCat W U_mid P_mid)
    (hcomm_eff_a :
      let T_a := (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval
      (T_a * U_mid * T_a).1 * (QRegister.singleton a).basisOutcomeProjector 0 =
        (QRegister.singleton a).basisOutcomeProjector 0 * (T_a * U_mid * T_a).1) :
    let T_a := (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a).eval
    CleanCatSim v ((QRegister.singleton a).concat rRest hdisj) rCat (W ∪ {a}) (T_a * U_mid * T_a)
      (.seq (DynamicCircuit.andCompute c₁ c₂ a h₁a h₂a)
        (.seq P_mid (DynamicCircuit.andUncompute v c₁ c₂ a h₁₂))) := by
  intro T_a
  rcases hmid with ⟨hcomm_eff_rest, hcomm_eff_cat, U_full, hsim, hpres, hcat⟩
  have hTa_comm_rest :
    T_a.1 * rRest.basisOutcomeProjector 0 = rRest.basisOutcomeProjector 0 * T_a.1 := by
    apply circuit_comm_projector_of_disjoint
    rw [Circuit.support_toffoli, Finset.disjoint_left]; intro q hq hm
    simp only [Finset.mem_insert, Finset.mem_singleton] at hq
    rcases hq with rfl | rfl | rfl
    · exact hc₁ hm
    · exact hc₂ hm
    · exact (hdisj.apply_not_mem_right 0) (by simpa using hm)
  have hTa_comm_cat : T_a.1 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 * T_a.1 :=
    by
    apply circuit_comm_projector_of_disjoint
    rw [Circuit.support_toffoli, Finset.disjoint_left]; intro q hq hm
    simp only [Finset.mem_insert, Finset.mem_singleton] at hq
    rcases hq with rfl | rfl | rfl
    · exact hc₁_cat hm
    · exact hc₂_cat hm
    · exact ha_cat hm
  have hTa_cat : CatEquiv rCat T_a T_a :=
    CatEquiv.of_circuit_disjoint rCat (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a) (fun q hq ↦ by
      rw [Circuit.support_toffoli] at hq
      simp only [Finset.mem_insert, Finset.mem_singleton] at hq
      rcases hq with rfl | rfl | rfl <;> assumption)
  have hcomm_full_a := hpres.comm_conj_toff c₁ c₂ a h₁₂ h₁a h₂a hc₁W hc₂W haW
  have hsim_all := hsim.tempAnd_bracket v c₁ c₂ a rRest h₁₂ h₁a h₂a hdisj hc₁ hc₂ hcomm_full_a
  have hpres_all : PreservesOutside (W ∪ {a}) (T_a * U_full * T_a) :=
    ((PreservesOutside.of_toff c₁ c₂ a h₁₂ h₁a h₂a).mono Finset.subset_union_right).mul
      ((hpres.mono Finset.subset_union_left).mul
        ((PreservesOutside.of_toff c₁ c₂ a h₁₂ h₁a h₂a).mono Finset.subset_union_right))
  have hcomm_eff_all :
    (T_a * U_mid * T_a).1 * ((QRegister.singleton a).concat rRest hdisj).basisOutcomeProjector 0 =
      ((QRegister.singleton a).concat rRest hdisj).basisOutcomeProjector 0 * (T_a * U_mid *
        T_a).1 := by
    have hrest : (T_a * U_mid * T_a).1 * rRest.basisOutcomeProjector 0 =
        rRest.basisOutcomeProjector 0 * (T_a * U_mid * T_a).1 := by
      simp only [Submonoid.coe_mul]
      rw [Matrix.mul_assoc, Matrix.mul_assoc, hTa_comm_rest, ← Matrix.mul_assoc U_mid.1,
        hcomm_eff_rest, Matrix.mul_assoc (rRest.basisOutcomeProjector 0), ← Matrix.mul_assoc T_a.1,
        hTa_comm_rest, Matrix.mul_assoc, Matrix.mul_assoc]
    rw [basisOutcomeProjector_concat, ← Matrix.mul_assoc, hcomm_eff_a, Matrix.mul_assoc, hrest,
      ← Matrix.mul_assoc]
  have hcomm_eff_cat' : (T_a * U_mid * T_a).1 * rCat.basisOutcomeProjector 0 =
      rCat.basisOutcomeProjector 0 * (T_a * U_mid * T_a).1 := by
    simp only [Submonoid.coe_mul]
    rw [Matrix.mul_assoc, Matrix.mul_assoc, hTa_comm_cat, ← Matrix.mul_assoc U_mid.1,
      hcomm_eff_cat, Matrix.mul_assoc (rCat.basisOutcomeProjector 0), ← Matrix.mul_assoc T_a.1,
      hTa_comm_cat, Matrix.mul_assoc, Matrix.mul_assoc]
  refine ⟨hcomm_eff_all, hcomm_eff_cat', T_a * U_full * T_a, hsim_all, hpres_all, fun V hV ↦ ?_⟩
  have hTa_comm_V : T_a.1 * (rCat.embedUnitary V).1 = (rCat.embedUnitary V).1 * T_a.1 := by
    rw [QRegister.embedUnitary_val]
    exact circuit_comm_embedMatrix rCat (Circuit.TOFF c₁ c₂ a h₁₂ h₁a h₂a)
      (fun q hq ↦ by
        rw [Circuit.support_toffoli] at hq
        simp only [Finset.mem_insert, Finset.mem_singleton] at hq
        rcases hq with rfl | rfl | rfl <;> assumption) V.1
  have hP_rc : T_a.1 * (rRest.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0) =
      (rRest.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0) * T_a.1 := by
    rw [← Matrix.mul_assoc, hTa_comm_rest, Matrix.mul_assoc, hTa_comm_cat, ← Matrix.mul_assoc]
  set Pa := (QRegister.singleton a).basisOutcomeProjector 0
  set Prc := rRest.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0
  have hP_split :
    ((QRegister.singleton a).concat rRest hdisj).basisOutcomeProjector 0 *
    rCat.basisOutcomeProjector 0 =
      Prc * Pa := by
    rw [basisOutcomeProjector_concat, basisOutcomeProjector_comm (QRegister.singleton a) rRest,
      Matrix.mul_assoc, basisOutcomeProjector_comm (QRegister.singleton a) rCat, ← Matrix.mul_assoc]
  rw [hP_split]
  calc (T_a * U_full * T_a).1 * (rCat.embedUnitary V).1 * (Prc * Pa)
      = T_a.1 * U_full.1 * (T_a.1 * (rCat.embedUnitary V).1) * Prc * Pa := by
          simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    _ = T_a.1 * U_full.1 * (rCat.embedUnitary V).1 * (T_a.1 * Prc) * Pa := by
          rw [hTa_comm_V]; simp only [Matrix.mul_assoc]
    _ = T_a.1 * (U_full.1 * (rCat.embedUnitary V).1 * Prc) * T_a.1 * Pa := by
          rw [hP_rc]; simp only [Matrix.mul_assoc]
    _ = T_a.1 * ((rCat.embedUnitary V).1 * U_mid.1 * Prc) * T_a.1 * Pa := by rw [hcat V hV]
    _ = (T_a.1 * (rCat.embedUnitary V).1) * U_mid.1 * (Prc * T_a.1) * Pa :=
      by simp only [Matrix.mul_assoc]
    _ = (rCat.embedUnitary V).1 * (T_a * U_mid * T_a).1 * (Prc * Pa) := by
          rw [hTa_comm_V, ← hP_rc]; simp only [Submonoid.coe_mul, Matrix.mul_assoc]

/-! ### Exact `2`-`T` Controlled-Hadamard & `4`-`T` Self-Inverse `mSwCirc` (`0` `TOFF`, `0`
Ancillas) -/

theorem ket_S_inv (q : Wire n) (β : BitAssignment n) :
    (Circuit.S q).inverse.eval.1 *ᵥ ket β = (bitPhaseI (β q) * bitSign (β q)) • ket β := by
  change (Circuit.S q ;;ᶜ (Circuit.Z q ;;ᶜ .identity)).eval.1 *ᵥ ket β = _
  simp only [eval_seq_mulVec, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec,
    ket_S, ket_Z, Matrix.mulVec_smul, smul_smul]

/-- Exact `+1`-global-phase controlled-Hadamard `S · H · T · CNOT(c,t) · T† · H · S†` (`2` `T`, `0`
`TOFF`, `0` ancillas). -/
def ctrlHCirc (c t : Wire n) (hct : c ≠ t) : Circuit n :=
  (Circuit.S t).inverse ;;ᶜ Circuit.H t ;;ᶜ (Circuit.T t).inverse ;;ᶜ
    Circuit.CNOT c t hct ;;ᶜ Circuit.T t ;;ᶜ Circuit.H t ;;ᶜ Circuit.S t

theorem count_ctrlHCirc_t (c t : Wire n) (hct : c ≠ t) :
    (ctrlHCirc c t hct).count PrimitiveGate.T = 2 := by
  unfold ctrlHCirc
  simp only [Circuit.count_seq, Circuit.count_inverse_of_ne PrimitiveGate.T (by decide) (by decide),
    Circuit.S, Circuit.H, Circuit.T, Circuit.CNOT, Circuit.single, Circuit.count_gate]
  decide

theorem count_ctrlHCirc_toff (c t : Wire n) (hct : c ≠ t) :
    (ctrlHCirc c t hct).count PrimitiveGate.TOFF = 0 := by
  unfold ctrlHCirc
  simp only [Circuit.count_seq,
    Circuit.count_inverse_of_ne PrimitiveGate.TOFF (by decide) (by decide),
    Circuit.S, Circuit.H, Circuit.T, Circuit.CNOT, Circuit.single, Circuit.count_gate]
  decide

theorem support_ctrlHCirc (c t : Wire n) (hct : c ≠ t) :
    (ctrlHCirc c t hct).support ⊆ ({c, t} : Finset (Wire n)) := by
  intro q hq
  unfold ctrlHCirc at hq
  simp only [Circuit.support_seq, Circuit.support_inverse, Circuit.S, Circuit.H, Circuit.T,
    Circuit.support_single, Circuit.support_cnot, Finset.mem_union, Finset.mem_insert,
    Finset.mem_singleton] at hq ⊢
  tauto

theorem ket_ctrlHCirc (c t : Wire n) (hct : c ≠ t) (β : BitAssignment n) :
    (ctrlHCirc c t hct).eval.1 *ᵥ ket β =
      if β c = 1 then (Circuit.H t).eval.1 *ᵥ ket β else ket β := by
  unfold ctrlHCirc
  have hsqrt2 : (√2 : ℂ) * sqrtHalf = 1 := by
    dsimp [sqrtHalf]
    rw [← Complex.ofReal_mul, ← Real.sqrt_mul (by norm_num)]
    norm_num
  have hsqrt2_ne : (√2 : ℂ) ≠ 0 :=
    by exact_mod_cast (Real.sqrt_pos.mpr (by norm_num : (0 : ℝ) < 2)).ne'
  have h_1mI_om : (1 - Complex.I) * omega8 * (1 / 2) = sqrtHalf := by
    dsimp [omega8]
    rw [show (1 - Complex.I) * ((1 + Complex.I) / (√2 : ℂ)) * (1 / 2) =
        ((1 - Complex.I) * (1 + Complex.I)) / (2 * (√2 : ℂ)) by ring]
    rw [show (1 - Complex.I) * (1 + Complex.I) = 2 by linear_combination -Complex.I_mul_I]
    rw [show (2 : ℂ) / (2 * (√2 : ℂ)) = 1 / (√2 : ℂ) by field_simp [hsqrt2_ne]]
    rw [div_eq_iff hsqrt2_ne, mul_comm]; exact hsqrt2.symm
  have h_1pI_om : (1 + Complex.I) * omega8 * (1 / 2) = Complex.I * sqrtHalf := by
    dsimp [omega8]
    rw [show (1 + Complex.I) * ((1 + Complex.I) / (√2 : ℂ)) * (1 / 2) =
        ((1 + Complex.I) * (1 + Complex.I)) / (2 * (√2 : ℂ)) by ring]
    rw [show (1 + Complex.I) * (1 + Complex.I) = 2 *
      Complex.I by linear_combination Complex.I_mul_I]
    rw [show (2 * Complex.I) / (2 * (√2 : ℂ)) = Complex.I / (√2 : ℂ) by field_simp [hsqrt2_ne]]
    rw [div_eq_iff hsqrt2_ne]
    calc Complex.I = Complex.I * ((√2 : ℂ) * sqrtHalf) := by rw [hsqrt2, mul_one]
      _ = Complex.I * sqrtHalf * (√2 : ℂ) := by ring
  have h_om_mul : omega8 * (-Complex.I * omega8) = 1 := by
    linear_combination -Complex.I * omega8_mul_omega8 - Complex.I_mul_I
  have hcomb : ∀ (a b c1 d : ℂ) (v w : Fin (2 ^ n) → ℂ),
      (a • v + b • w) + (c1 • v + d • w) = (a + c1) • v + (b + d) • w := fun _ _ _ _ _ _ ↦ by module
  have hgoal0 : ∀ (a b : ℂ) (v w : Fin (2 ^ n) → ℂ), a = 1 → b = 0 → a • v + b • w = v := by
    rintro _ _ v w rfl rfl; simp
  have hgoal1 : ∀ (a b : ℂ) (v w : Fin (2 ^ n) → ℂ), a = 0 → b = 1 → a • v + b • w = w := by
    rintro _ _ v w rfl rfl; simp
  have hgoalH : ∀ (a b c1 : ℂ) (v w : Fin (2 ^ n) → ℂ),
    a = c1 → b = c1 → a • v + b • w = c1 • v + c1 • w := by
    rintro _ _ c1 v w rfl rfl; rfl
  have hgoalH' : ∀ (a b c1 : ℂ) (v w : Fin (2 ^ n) → ℂ),
    a = c1 → b = c1 * -1 → a • v + b • w = c1 • v + (c1 * -1) • w := by
    rintro _ _ c1 v w rfl rfl; rfl
  have h1p1 : (1 : ZMod 2) + 1 = 0 := CharTwo.add_self_eq_zero 1
  rcases bit_cases (β c) with hc | hc
  · simp only [hc, zero_ne_one, ↓reduceIte]
    rcases bit_cases (β t) with ht | ht
    · have hself : Function.update β t 0 = β := by rw [← ht]; exact Function.update_eq_self t β
      simp only [eval_seq_mulVec, ket_S_inv, ket_H, ket_T_inv, ket_CNOT, ket_T, ket_S,
        Matrix.mulVec_smul, Matrix.mulVec_add, ht, hc, Function.update_of_ne hct,
          Function.update_self,
        Function.update_idem, add_zero, bitPhaseI, bitSign, bitPhaseT, bitPhaseTInv,
        ↓reduceIte, one_ne_zero, mul_one, one_smul, smul_add, smul_smul, hself]
      rw [hcomb]; apply hgoal0
      · linear_combination (1 + omega8 * (-Complex.I * omega8)) * sqrtHalf_mul_sqrtHalf + (1 / 2) *
          h_om_mul
      · linear_combination (Complex.I * (1 - omega8 * (-Complex.I * omega8))) *
          sqrtHalf_mul_sqrtHalf -
          (Complex.I / 2) * h_om_mul
    · have hself : Function.update β t 1 = β := by rw [← ht]; exact Function.update_eq_self t β
      simp only [eval_seq_mulVec, ket_S_inv, ket_H, ket_T_inv, ket_CNOT, ket_T, ket_S,
        Matrix.mulVec_smul, Matrix.mulVec_add, ht, hc, Function.update_of_ne hct,
          Function.update_self,
        Function.update_idem, add_zero, bitPhaseI, bitSign, bitPhaseT, bitPhaseTInv,
        ↓reduceIte, one_ne_zero, mul_one, one_smul, smul_add, smul_smul, hself]
      rw [hcomb]; apply hgoal1
      · linear_combination (-Complex.I * (1 - omega8 * (-Complex.I * omega8))) *
          sqrtHalf_mul_sqrtHalf +
          (Complex.I / 2) * h_om_mul
      · linear_combination (-Complex.I * Complex.I * (1 + omega8 * (-Complex.I * omega8))) *
          sqrtHalf_mul_sqrtHalf -
          (Complex.I * Complex.I / 2) * h_om_mul - Complex.I_mul_I
  · simp only [hc, ↓reduceIte, ket_H]
    rcases bit_cases (β t) with ht | ht
    · have hself : Function.update β t 0 = β := by rw [← ht]; exact Function.update_eq_self t β
      simp only [eval_seq_mulVec, ket_S_inv, ket_H, ket_T_inv, ket_CNOT, ket_T, ket_S,
        Matrix.mulVec_smul, Matrix.mulVec_add, ht, hc, Function.update_of_ne hct,
          Function.update_self,
        Function.update_idem, zero_add, h1p1, bitPhaseI, bitSign, bitPhaseT, bitPhaseTInv,
        ↓reduceIte, one_ne_zero, mul_one, one_smul, smul_add, smul_smul, hself]
      rw [hcomb]; apply hgoalH
      · linear_combination ((1 - Complex.I) * omega8) * sqrtHalf_mul_sqrtHalf + h_1mI_om
      · linear_combination ((1 - Complex.I) * omega8) * sqrtHalf_mul_sqrtHalf -
          (sqrtHalf * sqrtHalf * omega8) * Complex.I_mul_I + h_1mI_om
    · have hself : Function.update β t 1 = β := by rw [← ht]; exact Function.update_eq_self t β
      simp only [eval_seq_mulVec, ket_S_inv, ket_H, ket_T_inv, ket_CNOT, ket_T, ket_S,
        Matrix.mulVec_smul, Matrix.mulVec_add, ht, hc, Function.update_of_ne hct,
          Function.update_self,
        Function.update_idem, zero_add, h1p1, bitPhaseI, bitSign, bitPhaseT, bitPhaseTInv,
        ↓reduceIte, one_ne_zero, mul_one, one_smul, smul_add, smul_smul, hself]
      rw [hcomb]; apply hgoalH'
      · linear_combination (-Complex.I * (1 + Complex.I) * omega8) * sqrtHalf_mul_sqrtHalf -
          Complex.I * h_1pI_om - sqrtHalf * Complex.I_mul_I
      · linear_combination (-(1 - Complex.I) * omega8) * sqrtHalf_mul_sqrtHalf +
          (sqrtHalf * sqrtHalf * omega8 * (1 - Complex.I)) * Complex.I_mul_I - h_1mI_om

/-- Exact `4`-`T`, `0`-`TOFF`, `0`-ancilla self-inverse `mSwCirc`:
on `wGood = 1` applies `(-1)^{wSgn} X_sw`; on `wGood = 0` applies `Z_sw` (so `⟨+|_sw M_sw |+⟩_sw =
0`!). -/
def mSwCirc (wGood wSgn wSw : Wire n) (hgs : wGood ≠ wSgn) (hgw : wGood ≠ wSw) : Circuit n :=
  circuitCZ wGood wSgn hgs ;;ᶜ ctrlHCirc wGood wSw hgw ;;ᶜ Circuit.Z wSw ;;ᶜ ctrlHCirc wGood wSw hgw

theorem count_mSwCirc_t (wGood wSgn wSw : Wire n) (hgs : wGood ≠ wSgn) (hgw : wGood ≠ wSw) :
    (mSwCirc wGood wSgn wSw hgs hgw).count PrimitiveGate.T = 4 := by
  unfold mSwCirc
  simp [count_circuitCZ_t, count_ctrlHCirc_t, Circuit.Z, Circuit.single, Circuit.count_gate]

theorem count_mSwCirc_toff (wGood wSgn wSw : Wire n) (hgs : wGood ≠ wSgn) (hgw : wGood ≠ wSw) :
    (mSwCirc wGood wSgn wSw hgs hgw).count PrimitiveGate.TOFF = 0 := by
  unfold mSwCirc
  simp [count_circuitCZ_toff, count_ctrlHCirc_toff, Circuit.Z, Circuit.single, Circuit.count_gate]

theorem support_mSwCirc (wGood wSgn wSw : Wire n) (hgs : wGood ≠ wSgn) (hgw : wGood ≠ wSw) :
    (mSwCirc wGood wSgn wSw hgs hgw).support ⊆ ({wGood, wSgn, wSw} : Finset (Wire n)) := by
  intro q hq
  unfold mSwCirc at hq
  simp only [Circuit.support_seq, Finset.mem_union] at hq
  rcases hq with h1 | h2 | h3 | h4
  · rw [support_circuitCZ wGood wSgn hgs] at h1
    simp only [Finset.mem_insert, Finset.mem_singleton] at h1 ⊢; tauto
  · have hm := support_ctrlHCirc wGood wSw hgw h2
    simp only [Finset.mem_insert, Finset.mem_singleton] at hm ⊢; tauto
  · simp only [Circuit.Z, Circuit.support_single, Finset.mem_singleton] at h3
    simp [h3]
  · have hm := support_ctrlHCirc wGood wSw hgw h4
    simp only [Finset.mem_insert, Finset.mem_singleton] at hm ⊢; tauto

theorem ket_mSwCirc (wGood wSgn wSw : Wire n) (hgs : wGood ≠ wSgn) (hgw : wGood ≠
    wSw) (β : BitAssignment n) :
    (mSwCirc wGood wSgn wSw hgs hgw).eval.1 *ᵥ ket β =
      if β wGood = 1 then bitSign (β wSgn) • ket (Function.update β wSw (β wSw + 1))
      else bitSign (β wSw) • ket β := by
  unfold mSwCirc
  have hcomb : ∀ (a b c1 d : ℂ) (v w : Fin (2 ^ n) → ℂ),
      (a • v + b • w) + (c1 • v + d • w) = (a + c1) • v + (b + d) • w := fun _ _ _ _ _ _ ↦ by module
  have hgoal0s : ∀ (a b s : ℂ) (v w : Fin (2 ^ n) → ℂ), a = s → b = 0 → a • v + b • w = s • v := by
    rintro _ _ s v w rfl rfl; simp
  have hgoal1s : ∀ (a b s : ℂ) (v w : Fin (2 ^ n) → ℂ), a = 0 → b = s → a • v + b • w = s • w := by
    rintro _ _ s v w rfl rfl; simp
  simp only [eval_seq_mulVec, ket_circuitCZ, Matrix.mulVec_smul]
  rcases bit_cases (β wGood) with hg | hg
  · rcases bit_cases (β wSw) with hsw | hsw
    · simp only [hg, hsw, zero_ne_one, ↓reduceIte, zero_mul, bitSign, one_smul, ket_ctrlHCirc,
        ket_Z]
    · simp only [hg, hsw, zero_ne_one, one_ne_zero, ↓reduceIte, zero_mul, bitSign, one_smul,
        ket_ctrlHCirc, ket_Z, Matrix.mulVec_smul]
  · simp only [hg, ↓reduceIte, one_mul, ket_ctrlHCirc, ket_H, Matrix.mulVec_smul, Matrix.mulVec_add,
      ket_Z, Function.update_self, Function.update_of_ne hgw, Function.update_idem]
    rcases bit_cases (β wSw) with hsw | hsw
    · simp only [hsw, ↓reduceIte, one_ne_zero, zero_add, bitSign, one_smul, smul_add, smul_smul]
      rw [hcomb]; apply hgoal1s
      · ring
      · linear_combination (2 * (if β wSgn = 0 then (1 : ℂ) else -1)) * sqrtHalf_mul_sqrtHalf
    · have h1p1 : (1 : ZMod 2) + 1 = 0 := CharTwo.add_self_eq_zero 1
      simp only [hsw, ↓reduceIte, one_ne_zero, h1p1, bitSign, one_smul, smul_add, smul_smul]
      rw [hcomb]; apply hgoal0s
      · linear_combination (2 * (if β wSgn = 0 then (1 : ℂ) else -1)) * sqrtHalf_mul_sqrtHalf
      · ring

theorem mSwCirc_mul_self (wGood wSgn wSw : Wire n) (hgs : wGood ≠ wSgn) (hgw : wGood ≠
    wSw) (hsw : wSgn ≠ wSw) :
    (mSwCirc wGood wSgn wSw hgs hgw).eval * (mSwCirc wGood wSgn wSw hgs hgw).eval = 1 := by
  apply unitary_ext_ket; intro β
  simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
    ket_mSwCirc]
  by_cases hg : β wGood = 1
  · simp only [hg, ↓reduceIte, Matrix.mulVec_smul, ket_mSwCirc, Function.update_of_ne hgw,
      Function.update_of_ne hsw, Function.update_self, Function.update_idem, smul_smul,
      bitSign_mul_self, one_smul, add_assoc, CharTwo.add_self_eq_zero, add_zero,
        Function.update_eq_self]
  · simp only [hg, ↓reduceIte, Matrix.mulVec_smul, ket_mSwCirc, smul_smul, bitSign_mul_self,
      one_smul]

theorem mSwCirc_preservesOutside (wGood wSgn wSw : Wire n) (hgs : wGood ≠ wSgn) (hgw : wGood ≠
    wSw) :
    PreservesOutside ({wSw} : Finset (Wire n)) (mSwCirc wGood wSgn wSw hgs hgw).eval := by
  intro q hq o
  have hqw : q ≠ wSw := fun h ↦ hq (by simp [h])
  apply matrix_ext_ket; intro β
  simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton]
  by_cases ho : o = bitFin2 (β q)
  · rw [ite_eq_left ho, ket_mSwCirc]
    by_cases hg : β wGood = 1
    · simp only [hg, ↓reduceIte, Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton,
        Function.update_of_ne hqw, ite_eq_left ho]
    · simp only [hg, ↓reduceIte, Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton,
        ite_eq_left ho]
  · rw [ite_eq_right ho, Matrix.mulVec_zero, ket_mSwCirc]
    by_cases hg : β wGood = 1
    · simp only [hg, ↓reduceIte, Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton,
        Function.update_of_ne hqw, ite_eq_right ho, smul_zero]
    · simp only [hg, ↓reduceIte, Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton,
        ite_eq_right ho, smul_zero]

/-! ### Bundled Register Coloring (`THCSelectRegs`) & Full `thcSelectDyn = D ;; mSwCirc ;; D` -/

/-- Bundled disjoint register layout for `thcSelectDyn`, witnessed by a 17-color map `tag : Wire n →
ℕ`
so all 136 pairwise disjointness proofs discharge in one line! -/
structure THCSelectRegs (N beth b_cat a_orb ru_ang dHi_u n : ℕ) where
  hb : beth ≤ b_cat
  hb_pos : 1 ≤ b_cat
  hsplit : a_orb = (ru_ang + 1) + dHi_u
  /-- System register of `2 * N` Jordan–Wigner spin-orbital wires. -/
  rSys : QRegister (2 * N) n
  /-- First THC orbital index register `μ`. -/
  rMu : QRegister a_orb n
  /-- Second THC orbital index register `ν`. -/
  rNu : QRegister a_orb n
  /-- First spin selector wire `σ`. -/
  wSigma : Wire n
  /-- Second spin selector wire `τ`. -/
  wTau : Wire n
  /-- Branch swap wire selecting `μ/σ` vs `ν/τ`. -/
  wSw : Wire n
  /-- Flag wire indicating a one-body term. -/
  wIs1b : Wire n
  /-- Flag wire indicating a valid prepared state index. -/
  wGood : Wire n
  /-- Sign wire carrying the LCU coefficient sign bit. -/
  wSgn : Wire n
  /-- Phase-gradient catalyst register. -/
  rCat : QRegister b_cat n
  /-- Temporary clean scratch wire. -/
  wTmp : Wire n
  /-- Enable wire gating orbital reflections. -/
  wEn : Wire n
  /-- Loaded Givens rotation angles scratch register. -/
  rAngAll : QRegister ((N - 1) * (beth - 1)) n
  /-- One-hot workspace slice of `rPool` for QROAM uncomputation. -/
  rOh : QRegister (2 ^ (ru_ang + 1)) n
  /-- Unary-iteration ancilla register for angle QROM. -/
  rAncs : QRegister a_orb n
  /-- Carry workspace register for phase-gradient Givens additions. -/
  rCarry : QRegister (beth - 1) n
  /-- Most-significant-bit scratch wire for controlled swaps and rotations. -/
  wMsb : Wire n
  /-- Disjointness partition tag assigning each wire to a distinct register slot. -/
  tag : Wire n → ℕ
  ht_sys : ∀ i, tag (rSys i) = 0
  ht_mu : ∀ i, tag (rMu i) = 1
  ht_nu : ∀ i, tag (rNu i) = 2
  ht_sigma : tag wSigma = 3
  ht_tau : tag wTau = 4
  ht_sw : tag wSw = 5
  ht_is1b : tag wIs1b = 6
  ht_good : tag wGood = 7
  ht_sgn : tag wSgn = 8
  ht_cat : ∀ i, tag (rCat i) = 9
  ht_tmp : tag wTmp = 10
  ht_en : tag wEn = 11
  ht_ang : ∀ i, tag (rAngAll i) = 12
  ht_oh : ∀ i, tag (rOh i) = 13
  ht_ancs : ∀ i, tag (rAncs i) = 14
  ht_carry : ∀ i, tag (rCarry i) = 15
  ht_msb : tag wMsb = 16

namespace THCSelectRegs

variable {N beth b_cat a_orb ru_ang dHi_u n : ℕ}

theorem disj_of_tag {a b : ℕ} (tag : Wire n → ℕ) (r₁ : QRegister a n) (r₂ : QRegister b n)
    {c₁ c₂ : ℕ} (h1 : ∀ i, tag (r₁ i) = c₁) (h2 : ∀ j, tag (r₂ j) = c₂) (hne : c₁ ≠ c₂) :
    r₁.DisjointWires r₂ := by
  rw [QRegister.disjoint_iff]; intro i j heq
  have := congrArg tag heq; rw [h1 i, h2 j] at this; exact hne this

theorem not_mem_of_tag {a : ℕ} (tag : Wire n → ℕ) (w : Wire n) (r : QRegister a n)
    {c₁ c₂ : ℕ} (h1 : tag w = c₁) (h2 : ∀ i, tag (r i) = c₂) (hne : c₁ ≠ c₂) :
    w ∉ r.image := by
  intro hm; rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
  have := congrArg tag hi; rw [h2 i, h1] at this; exact hne this.symm

theorem ne_of_tag (tag : Wire n → ℕ) (w₁ w₂ : Wire n) {c₁ c₂ : ℕ}
    (h1 : tag w₁ = c₁) (h2 : tag w₂ = c₂) (hne : c₁ ≠ c₂) : w₁ ≠ w₂ := fun heq ↦ by
  have := congrArg tag heq; rw [h1, h2] at this; exact hne this

theorem htop_le (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) : (beth - 1) + 1 ≤ b_cat := by
  have := R.hb; have := R.hb_pos; omega

/-- Top `beth` bits of the phase-gradient catalyst register. -/
def rCatTop (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) : QRegister ((beth - 1) + 1) n :=
  regDrop (castReg R.rCat (show b_cat = (b_cat - ((beth - 1) + 1)) + ((beth - 1) + 1) by
    have := R.htop_le; omega))

theorem ht_catTop (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (i : Fin ((beth - 1) + 1)) :
    R.tag (R.rCatTop i) = 9 := R.ht_cat _

theorem hkm_reg (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    R.rCarry.DisjointWires (QRegister.singleton R.wMsb) :=
  disj_of_tag R.tag _ _ R.ht_carry (fun _ ↦ R.ht_msb) (by decide)

/-- Remaining clean scratch slice of `rPool` beyond `rPoolQroam`. -/
def rExtra (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) : QRegister ((beth - 1) + 1) n :=
  R.rCarry.concat (QRegister.singleton R.wMsb) R.hkm_reg

theorem hoh_anc (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    R.rOh.DisjointWires R.rAncs :=
  disj_of_tag R.tag _ _ R.ht_oh R.ht_ancs (by decide)

theorem hre (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    (R.rOh.concat R.rAncs R.hoh_anc).DisjointWires R.rExtra :=
  disjoint_concat_right _ R.rCarry (QRegister.singleton R.wMsb) R.hkm_reg
    (QRegister.disjoint_comm.mp (disjoint_concat_right R.rCarry R.rOh R.rAncs R.hoh_anc
      (disj_of_tag R.tag _ _ R.ht_carry R.ht_oh (by decide))
      (disj_of_tag R.tag _ _ R.ht_carry R.ht_ancs (by decide))))
    (QRegister.disjoint_comm.mp (disjoint_concat_right
      (QRegister.singleton R.wMsb) R.rOh R.rAncs R.hoh_anc
      (disj_of_tag R.tag _ _ (fun _ ↦ R.ht_msb) R.ht_oh (by decide))
      (disj_of_tag R.tag _ _ (fun _ ↦ R.ht_msb) R.ht_ancs (by decide))))

/-- Clean scratch tail passed to the orbital reflection subroutine. -/
def rRestOrb (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    QRegister (2 ^ (ru_ang + 1) + a_orb + ((beth - 1) + 1)) n :=
  (R.rOh.concat R.rAncs R.hoh_anc).concat R.rExtra R.hre

theorem h_or (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    R.rAngAll.DisjointWires R.rRestOrb :=
  disjoint_concat_right _ (R.rOh.concat R.rAncs R.hoh_anc) R.rExtra R.hre
    (disjoint_concat_right _ R.rOh R.rAncs R.hoh_anc
      (disj_of_tag R.tag _ _ R.ht_ang R.ht_oh (by decide))
      (disj_of_tag R.tag _ _ R.ht_ang R.ht_ancs (by decide)))
    (disjoint_concat_right _ R.rCarry (QRegister.singleton R.wMsb) R.hkm_reg
      (disj_of_tag R.tag _ _ R.ht_ang R.ht_carry (by decide))
      (disj_of_tag R.tag _ _ R.ht_ang (fun _ ↦ R.ht_msb) (by decide)))

/-- Scratch register used by `orbReflSelectDyn`. -/
def rScrOrb (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    QRegister ((N - 1) * (beth - 1) + (2 ^ (ru_ang + 1) + a_orb + ((beth - 1) + 1))) n :=
  R.rAngAll.concat R.rRestOrb R.h_or

theorem ht_scrOrb_ge (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (i) :
    12 ≤ R.tag (R.rScrOrb i) := by
  refine Fin.addCases (fun j ↦ ?_) (fun j ↦ ?_) i
  · simp [rScrOrb, QRegister.concat_apply_left, R.ht_ang]
  · simp only [rScrOrb, QRegister.concat_apply_right]
    refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) j
    · simp only [rRestOrb, QRegister.concat_apply_left]
      refine Fin.addCases (fun x ↦ ?_) (fun y ↦ ?_) a
      · simp [QRegister.concat_apply_left, R.ht_oh]
      · simp [QRegister.concat_apply_right, R.ht_ancs]
    · simp only [rRestOrb, QRegister.concat_apply_right]
      refine Fin.addCases (fun x ↦ ?_) (fun y ↦ ?_) b
      · simp [rExtra, QRegister.concat_apply_left, R.ht_carry]
      · simp [rExtra, QRegister.concat_apply_right, R.ht_msb]

theorem hen_orb (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    (QRegister.singleton R.wEn).DisjointWires R.rScrOrb := by
  rw [QRegister.disjoint_iff]; intro i j heq
  have h := congrArg R.tag heq; have hge := R.ht_scrOrb_ge j
  have h11 : R.tag (QRegister.singleton R.wEn i) = 11 := R.ht_en
  omega

/-- Clean scratch register combining `wEn` and `rScrOrb`. -/
def rScrEn (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    QRegister (1 + ((N - 1) * (beth - 1) + (2 ^ (ru_ang + 1) + a_orb + ((beth - 1) + 1)))) n :=
  (QRegister.singleton R.wEn).concat R.rScrOrb R.hen_orb

theorem ht_scrEn_ge (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (i) :
    11 ≤ R.tag (R.rScrEn i) := by
  refine Fin.addCases (fun j ↦ ?_) (fun j ↦ ?_) i
  · simp only [rScrEn, QRegister.concat_apply_left]
    rw [show QRegister.singleton R.wEn j = R.wEn from rfl, R.ht_en]
  · simp only [rScrEn, QRegister.concat_apply_right]; have := R.ht_scrOrb_ge j; omega

theorem htmp_en (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    (QRegister.singleton R.wTmp).DisjointWires R.rScrEn := by
  rw [QRegister.disjoint_iff]; intro i j heq
  have h := congrArg R.tag heq; have hge := R.ht_scrEn_ge j
  have h10 : R.tag (QRegister.singleton R.wTmp i) = 10 := R.ht_tmp
  omega

/-- Full clean scratch register used by `thcSelectDyn`: `[wTmp, wEn] ++ rScrOrb`. -/
def rScrFull (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    QRegister (1 + (1 + ((N - 1) * (beth - 1) + (2 ^ (ru_ang + 1) + a_orb + ((beth - 1) +
      1))))) n :=
  (QRegister.singleton R.wTmp).concat R.rScrEn R.htmp_en

theorem ht_scrFull_ge (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (i) :
    10 ≤ R.tag (R.rScrFull i) := by
  refine Fin.addCases (fun j ↦ ?_) (fun j ↦ ?_) i
  · simp only [rScrFull, QRegister.concat_apply_left]
    rw [show QRegister.singleton R.wTmp j = R.wTmp from rfl, R.ht_tmp]
  · simp only [rScrFull, QRegister.concat_apply_right]; have := R.ht_scrEn_ge j; omega

theorem not_mem_scrFull_of_lt (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (w : Wire n) (hlt : R.tag w < 10) : w ∉ R.rScrFull.image := by
  intro hm; rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
  have h := congrArg R.tag hi; have := R.ht_scrFull_ge i; omega

theorem disj_scrFull_of_lt {k : ℕ} (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (r : QRegister k n) (hlt : ∀ i, R.tag (r i) < 10) : r.DisjointWires R.rScrFull := by
  rw [QRegister.disjoint_iff]; intro i j heq
  have h := congrArg R.tag heq; have := hlt i; have := R.ht_scrFull_ge j; omega

/-- Full modified wire footprint `wSel` of `thcSelectDyn`:
ONLY `rSys ∪ {wSw} ∪ rCat ∪ rScrFull` — completely preserves `rMu`, `rNu`, `wSigma`, `wTau`,
`wGood`, `wIs1b`, `wSgn`, and all external QROAM/PREPARE registers! -/
def wSel (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) : Finset (Wire n) :=
  R.rSys.image ∪ {R.wSw} ∪ R.rCat.image ∪ R.rScrFull.image

end THCSelectRegs

/-- Helper: `bitFin2` is injective on `ZMod 2`. -/
theorem bitFin2_injective {a b : ZMod 2} (h : bitFin2 a = bitFin2 b) : a = b := by
  rcases bit_cases a with rfl | rfl <;> rcases bit_cases b with rfl | rfl <;>
    simp [bitFin2] at h ⊢

/-- Conjugating a unitary preserving outside `W` by `cswap(ctrl, t₁, t₂)` (with `ctrl, t₁, t₂ ∉ W`)
still preserves outside `W`! -/
theorem PreservesOutside.conj_cswap {W : Finset (Wire n)} {U : Unitary (2 ^ n)}
    (hU : PreservesOutside W U) (ctrl t₁ t₂ : Wire n)
    (hc1 : ctrl ≠ t₁) (hc2 : ctrl ≠ t₂) (h12 : t₁ ≠ t₂)
    (hc : ctrl ∉ W) (h1 : t₁ ∉ W) (h2 : t₂ ∉ W) :
    let C := involUnitary (cswapFn ctrl t₁ t₂) (cswapFn_invol ctrl t₁ t₂ hc1 hc2 h12)
    PreservesOutside W (C * U * C) := by
  intro C q hq o
  have hUP : ∀ (A B : Operator (2 ^ n)) (v : Fin (2 ^ n) → ℂ),
      A * B = B * A → A *ᵥ B *ᵥ v = B *ᵥ A *ᵥ v := fun A B v h ↦ by
    rw [Matrix.mulVec_mulVec, h, ← Matrix.mulVec_mulVec]
  by_cases hqt : q = t₁ ∨ q = t₂
  · apply matrix_ext_ket; intro β
    set c := bitFin2 (β ctrl)
    set b := bitFin2 (β q)
    let q' : Wire n := if β ctrl = 1 then (if q = t₁ then t₂ else t₁) else q
    have hq'_not : q' ∉ W := by dsimp only [q']; split_ifs <;> assumption
    have hPC_swap : ∀ γ : BitAssignment n,
        (cswapFn ctrl t₁ t₂ γ) ctrl = γ ctrl ∧
        (γ ctrl = β ctrl → (cswapFn ctrl t₁ t₂ γ) q = γ q' ∧ (cswapFn ctrl t₁ t₂ γ) q' = γ q) := by
      intro γ
      refine ⟨?_, fun hgc ↦ ?_⟩
      · unfold cswapFn; split_ifs <;> simp [Function.update_of_ne hc1, Function.update_of_ne hc2]
      · unfold cswapFn; dsimp only [q']
        by_cases hbc : β ctrl = 1
        · rw [hgc, ite_eq_left hbc, ite_eq_left hbc]
          rcases hqt with rfl | rfl
          · simp [h12]
          · simp [h12, h12.symm]
        · rw [hgc, ite_eq_right hbc, ite_eq_right hbc]; exact ⟨rfl, rfl⟩
    have hmat_proj :
        (QRegister.singleton q).basisOutcomeProjector o * C.1 *
          (QRegister.singleton ctrl).basisOutcomeProjector c *
          (QRegister.singleton q').basisOutcomeProjector b =
        if o = b then
          C.1 * (QRegister.singleton ctrl).basisOutcomeProjector c *
            (QRegister.singleton q').basisOutcomeProjector b
        else 0 := by
      apply matrix_ext_ket; intro γ
      simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton]
      by_cases hgb : b = bitFin2 (γ q')
      · rw [ite_eq_left hgb, ket_reg_projector, localIdx_singleton]
        by_cases hgc : c = bitFin2 (γ ctrl)
        · rw [ite_eq_left hgc]
          have hγc : γ ctrl = β ctrl := (bitFin2_injective hgc).symm
          have hγq' : γ q' = β q := (bitFin2_injective hgb).symm
          have hcq : cswapFn ctrl t₁ t₂ γ q = β q := by rw [(hPC_swap γ).2 hγc |>.1, hγq']
          dsimp only [C]; rw [involUnitary_mulVec_ket, ket_reg_projector, localIdx_singleton, hcq]
          split_ifs with hob
          · simp [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, hgb, hgc,
              involUnitary_mulVec_ket]
          · simp
        · rw [ite_eq_right hgc, Matrix.mulVec_zero, Matrix.mulVec_zero]
          split_ifs
          · simp [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, hgb, hgc]
          · simp
      · rw [ite_eq_right hgb, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero]
        split_ifs
        · simp [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, hgb]
        · simp
    have hP_ctrl_β :
      (QRegister.singleton ctrl).basisOutcomeProjector c *ᵥ ket (cswapFn ctrl t₁ t₂ β) =
        ket (cswapFn ctrl t₁ t₂ β) := by
      rw [ket_reg_projector, localIdx_singleton, (hPC_swap β).1, ite_eq_left rfl]
    have hP_q'_β : (QRegister.singleton q').basisOutcomeProjector b *ᵥ ket (cswapFn ctrl t₁ t₂ β) =
        ket (cswapFn ctrl t₁ t₂ β) := by
      rw [ket_reg_projector, localIdx_singleton, ((hPC_swap β).2 rfl).2, ite_eq_left rfl]
    have hU_c := hU ctrl hc c
    have hU_q' := hU q' hq'_not b
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
    rw [ket_reg_projector, localIdx_singleton]
    have hCβ : C.1 *ᵥ ket β = ket (cswapFn ctrl t₁ t₂ β) := involUnitary_mulVec_ket _ _ β
    have hstep :
        (QRegister.singleton q).basisOutcomeProjector o *ᵥ C.1 *ᵥ U.1 *ᵥ C.1 *ᵥ ket β =
          if o = b then C.1 *ᵥ U.1 *ᵥ C.1 *ᵥ ket β else 0 := by
      calc (QRegister.singleton q).basisOutcomeProjector o *ᵥ C.1 *ᵥ U.1 *ᵥ C.1 *ᵥ ket β
          = (QRegister.singleton q).basisOutcomeProjector o *ᵥ C.1 *ᵥ U.1 *ᵥ
              ((QRegister.singleton ctrl).basisOutcomeProjector c *ᵥ
                ((QRegister.singleton q').basisOutcomeProjector b *ᵥ ket (cswapFn ctrl t₁ t₂ β))) :=
                  by
              rw [hCβ, hP_q'_β, hP_ctrl_β]
        _ = ((QRegister.singleton q).basisOutcomeProjector o * C.1 *
              (QRegister.singleton ctrl).basisOutcomeProjector c *
              (QRegister.singleton q').basisOutcomeProjector b) *ᵥ
              (U.1 *ᵥ ket (cswapFn ctrl t₁ t₂ β)) := by
              rw [hUP U.1 _ _ hU_c, hUP U.1 _ _ hU_q']
              simp only [← Matrix.mulVec_mulVec]
        _ = (if o = b then
              C.1 * (QRegister.singleton ctrl).basisOutcomeProjector c *
                (QRegister.singleton q').basisOutcomeProjector b
            else 0) *ᵥ (U.1 *ᵥ ket (cswapFn ctrl t₁ t₂ β)) := by rw [hmat_proj]
        _ = if o = b then C.1 *ᵥ U.1 *ᵥ C.1 *ᵥ ket β else 0 := by
              split_ifs
              · simp only [← Matrix.mulVec_mulVec]
                rw [hUP _ U.1 _ hU_q'.symm, hUP _ U.1 _ hU_c.symm, hP_q'_β, hP_ctrl_β, ← hCβ]
              · simp
    rw [hstep]
    split_ifs <;> simp
  · have hC_q : C.1 * (QRegister.singleton q).basisOutcomeProjector o =
        (QRegister.singleton q).basisOutcomeProjector o * C.1 :=
      (PreservesOutside.of_invol (cswapFn_invol ctrl t₁ t₂ hc1 hc2 h12) {t₁, t₂} (fun β w hw ↦ by
        have h1' : w ≠ t₁ := fun h ↦ hw (by simp [h])
        have h2' : w ≠ t₂ := fun h ↦ hw (by simp [h])
        unfold cswapFn; split_ifs <;> simp [Function.update_of_ne h1', Function.update_of_ne h2']))
        q (by simp only [Finset.mem_insert, Finset.mem_singleton, not_or]; tauto) o
    have hUq := hU q hq o
    simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hC_q, ← Matrix.mul_assoc U.1, hUq, Matrix.mul_assoc, ← Matrix.mul_assoc C.1, hC_q,
      Matrix.mul_assoc]

/-- Conjugating a unitary preserving outside `W` by `cswapReg(ctrl, r₁, r₂)` (disjoint from `W`)
still preserves outside `W`! -/
theorem PreservesOutside.conj_cswapReg {k : ℕ} {W : Finset (Wire n)} {U : Unitary (2 ^ n)}
    (hU : PreservesOutside W U) (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (hc1 : ctrl ∉ r₁.image) (hc2 : ctrl ∉ r₂.image) (h12 : r₁.DisjointWires r₂)
    (hc : ctrl ∉ W) (h1 : Disjoint r₁.image W) (h2 : Disjoint r₂.image W) :
    let C := cswapRegUnitary ctrl r₁ r₂ hc1 hc2 h12
    PreservesOutside W (C * U * C) := by
  intro C q hq o
  have hUP : ∀ (A B : Operator (2 ^ n)) (v : Fin (2 ^ n) → ℂ),
      A * B = B * A → A *ᵥ B *ᵥ v = B *ᵥ A *ᵥ v := fun A B v h ↦ by
    rw [Matrix.mulVec_mulVec, h, ← Matrix.mulVec_mulVec]
  by_cases hqm : q ∈ r₁.image ∨ q ∈ r₂.image
  · apply matrix_ext_ket; intro β
    set c := bitFin2 (β ctrl)
    set b := bitFin2 (β q)
    have hex : ∃ (i : Fin k), (q = r₁ i ∨ q = r₂ i) := by
      rcases hqm with h | h <;>
        (rw [QRegister.mem_image] at h; rcases h with ⟨i, rfl⟩; exact ⟨i, by tauto⟩)
    rcases hex with ⟨i, hqi⟩
    let q' : Wire n := if β ctrl = 1 then (if q = r₁ i then r₂ i else r₁ i) else q
    have hq'_not : q' ∉ W := by
      dsimp only [q']
      split_ifs
      · exact Finset.disjoint_left.mp h2 ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      · exact Finset.disjoint_left.mp h1 ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      · exact hq
    have hPC_swap : ∀ γ : BitAssignment n,
        (cswapRegFn ctrl r₁ r₂ γ) ctrl = γ ctrl ∧
        (γ ctrl = β ctrl → (cswapRegFn ctrl r₁ r₂ γ) q = γ q' ∧ (cswapRegFn ctrl r₁ r₂ γ) q' =
          γ q) := by
      intro γ
      refine ⟨cswapRegFn_apply_outside ctrl r₁ r₂ γ ctrl hc1 hc2, fun hgc ↦ ?_⟩
      dsimp only [q']
      by_cases hbc : β ctrl = 1
      · rw [ite_eq_left hbc]
        have hgc1 : γ ctrl = 1 := hgc.trans hbc
        rcases hqi with rfl | rfl
        · rw [ite_eq_left rfl]
          exact ⟨cswapRegFn_apply_left ctrl r₁ r₂ γ hgc1 i,
            cswapRegFn_apply_right ctrl r₁ r₂ h12 γ hgc1 i⟩
        · have hne : r₂ i ≠ r₁ i := (h12.ne i i).symm
          rw [ite_eq_right hne]
          exact ⟨cswapRegFn_apply_right ctrl r₁ r₂ h12 γ hgc1 i,
            cswapRegFn_apply_left ctrl r₁ r₂ γ hgc1 i⟩
      · rw [ite_eq_right hbc]
        have hgc0 : γ ctrl ≠ 1 := by rwa [hgc]
        have heq_id : cswapRegFn ctrl r₁ r₂ γ = γ := by unfold cswapRegFn; rw [ite_eq_right hgc0]
        rw [heq_id]; exact ⟨rfl, rfl⟩
    have hmat_proj :
        (QRegister.singleton q).basisOutcomeProjector o * C.1 *
          (QRegister.singleton ctrl).basisOutcomeProjector c *
          (QRegister.singleton q').basisOutcomeProjector b =
        if o = b then
          C.1 * (QRegister.singleton ctrl).basisOutcomeProjector c *
            (QRegister.singleton q').basisOutcomeProjector b
        else 0 := by
      apply matrix_ext_ket; intro γ
      simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton]
      by_cases hgb : b = bitFin2 (γ q')
      · rw [ite_eq_left hgb, ket_reg_projector, localIdx_singleton]
        by_cases hgc : c = bitFin2 (γ ctrl)
        · rw [ite_eq_left hgc]
          have hγc : γ ctrl = β ctrl := (bitFin2_injective hgc).symm
          have hγq' : γ q' = β q := (bitFin2_injective hgb).symm
          have hcq : cswapRegFn ctrl r₁ r₂ γ q = β q := by rw [(hPC_swap γ).2 hγc |>.1, hγq']
          dsimp only [C, cswapRegUnitary];
          rw [involUnitary_mulVec_ket, ket_reg_projector, localIdx_singleton, hcq]
          split_ifs with hob
          · simp [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, hgb, hgc,
              involUnitary_mulVec_ket]
          · simp
        · rw [ite_eq_right hgc, Matrix.mulVec_zero, Matrix.mulVec_zero]
          split_ifs
          · simp [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, hgb, hgc]
          · simp
      · rw [ite_eq_right hgb, Matrix.mulVec_zero, Matrix.mulVec_zero, Matrix.mulVec_zero]
        split_ifs
        · simp [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, hgb]
        · simp
    have hP_ctrl_β :
      (QRegister.singleton ctrl).basisOutcomeProjector c *ᵥ ket (cswapRegFn ctrl r₁ r₂ β) =
        ket (cswapRegFn ctrl r₁ r₂ β) := by
      rw [ket_reg_projector, localIdx_singleton, (hPC_swap β).1, ite_eq_left rfl]
    have hP_q'_β :
      (QRegister.singleton q').basisOutcomeProjector b *ᵥ ket (cswapRegFn ctrl r₁ r₂ β) =
        ket (cswapRegFn ctrl r₁ r₂ β) := by
      rw [ket_reg_projector, localIdx_singleton, ((hPC_swap β).2 rfl).2, ite_eq_left rfl]
    have hU_c := hU ctrl hc c
    have hU_q' := hU q' hq'_not b
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
    rw [ket_reg_projector, localIdx_singleton]
    have hCβ : C.1 *ᵥ ket β = ket (cswapRegFn ctrl r₁ r₂ β) := involUnitary_mulVec_ket _ _ β
    have hstep :
        (QRegister.singleton q).basisOutcomeProjector o *ᵥ C.1 *ᵥ U.1 *ᵥ C.1 *ᵥ ket β =
          if o = b then C.1 *ᵥ U.1 *ᵥ C.1 *ᵥ ket β else 0 := by
      calc (QRegister.singleton q).basisOutcomeProjector o *ᵥ C.1 *ᵥ U.1 *ᵥ C.1 *ᵥ ket β
          = (QRegister.singleton q).basisOutcomeProjector o *ᵥ C.1 *ᵥ U.1 *ᵥ
              ((QRegister.singleton ctrl).basisOutcomeProjector c *ᵥ
                ((QRegister.singleton q').basisOutcomeProjector b *ᵥ
                  ket (cswapRegFn ctrl r₁ r₂ β))) := by
              rw [hCβ, hP_q'_β, hP_ctrl_β]
        _ = ((QRegister.singleton q).basisOutcomeProjector o * C.1 *
              (QRegister.singleton ctrl).basisOutcomeProjector c *
              (QRegister.singleton q').basisOutcomeProjector b) *ᵥ
              (U.1 *ᵥ ket (cswapRegFn ctrl r₁ r₂ β)) := by
              rw [hUP U.1 _ _ hU_c, hUP U.1 _ _ hU_q']
              simp only [← Matrix.mulVec_mulVec]
        _ = (if o = b then
              C.1 * (QRegister.singleton ctrl).basisOutcomeProjector c *
                (QRegister.singleton q').basisOutcomeProjector b
            else 0) *ᵥ (U.1 *ᵥ ket (cswapRegFn ctrl r₁ r₂ β)) := by rw [hmat_proj]
        _ = if o = b then C.1 *ᵥ U.1 *ᵥ C.1 *ᵥ ket β else 0 := by
              split_ifs
              · simp only [← Matrix.mulVec_mulVec]
                rw [hUP _ U.1 _ hU_q'.symm, hUP _ U.1 _ hU_c.symm, hP_q'_β, hP_ctrl_β, ← hCβ]
              · simp
    rw [hstep]
    split_ifs <;> simp
  · have hC_q : C.1 * (QRegister.singleton q).basisOutcomeProjector o =
        (QRegister.singleton q).basisOutcomeProjector o * C.1 :=
      (PreservesOutside.of_cswapReg ctrl r₁ r₂ hc1 hc2 h12) q
        (by simp only [Finset.mem_union, not_or]; tauto) o
    have hUq := hU q hq o
    simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hC_q, ← Matrix.mul_assoc U.1, hUq, Matrix.mul_assoc, ← Matrix.mul_assoc C.1, hC_q,
      Matrix.mul_assoc]

/-- `CleanCatSim` conjugation by `cswap(ctrl, t₁, t₂, anc)` preserving footprint `W` unchanged! -/
theorem CleanCatSim.conj_cswap [DecidableEq Var] (v : Var) {m b : ℕ}
    {rScr : QRegister m n} {rCat : QRegister b n} {W : Finset (Wire n)}
    {U_mid : Unitary (2 ^ n)} {P_mid : DynamicCircuit Var n}
    (hmid : CleanCatSim v rScr rCat W U_mid P_mid)
    (ctrl t₁ t₂ anc : Wire n)
    (hc1 : ctrl ≠ t₁) (hc2 : ctrl ≠ t₂) (h12 : t₁ ≠ t₂)
    (hca : ctrl ≠ anc) (h1a : t₁ ≠ anc) (h2a : t₂ ≠ anc)
    (hanc_in : (QRegister.singleton anc).image ⊆ rScr.image)
    (ht1_scr : t₁ ∉ rScr.image) (ht2_scr : t₂ ∉ rScr.image)
    (hc_cat : ctrl ∉ rCat.image) (ht1_cat : t₁ ∉ rCat.image) (ht2_cat : t₂ ∉ rCat.image)
    (hc_W : ctrl ∉ W) (ht1_W : t₁ ∉ W) (ht2_W : t₂ ∉ W) :
    let C := involUnitary (cswapFn ctrl t₁ t₂) (cswapFn_invol ctrl t₁ t₂ hc1 hc2 h12)
    let Pc := cswap v ctrl t₁ t₂ anc hc1 hc2 h12 hca h1a h2a
    CleanCatSim v rScr rCat W (C * U_mid * C) (.seq Pc (.seq P_mid Pc)) := by
  intro C Pc
  rcases hmid with ⟨hm1, hm2, U_full, hsim, hpres, hcat⟩
  have hC_pres : PreservesOutside {t₁, t₂} C :=
    PreservesOutside.of_invol (cswapFn_invol ctrl t₁ t₂ hc1 hc2 h12) {t₁, t₂} (fun β w hw ↦ by
      have h1' : w ≠ t₁ := fun h ↦ hw (by simp [h])
      have h2' : w ≠ t₂ := fun h ↦ hw (by simp [h])
      unfold cswapFn; split_ifs <;> simp [Function.update_of_ne h1', Function.update_of_ne h2'])
  have hC_comm_scr : C.1 * rScr.basisOutcomeProjector 0 = rScr.basisOutcomeProjector 0 * C.1 :=
    hC_pres.comm_reg_projector rScr (Finset.disjoint_left.mpr fun q hq hm ↦ by
      simp only [Finset.mem_insert, Finset.mem_singleton] at hm
      rcases hm with rfl | rfl <;> contradiction) 0
  have hC_comm_cat : C.1 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 * C.1 :=
    hC_pres.comm_reg_projector rCat (Finset.disjoint_left.mpr fun q hq hm ↦ by
      simp only [Finset.mem_insert, Finset.mem_singleton] at hm
      rcases hm with rfl | rfl <;> contradiction) 0
  have hC_comm_V : ∀ V : Unitary (2 ^ b),
    C.1 * (rCat.embedUnitary V).1 = (rCat.embedUnitary V).1 * C.1 := fun V ↦ by
    apply matrix_ext_ket; intro β
    have hnot_c : ctrl ∉ Set.range rCat.wires :=
      fun ⟨i, hi⟩ ↦ hc_cat ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
    have hnot_1 : t₁ ∉ Set.range rCat.wires :=
      fun ⟨i, hi⟩ ↦ ht1_cat ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
    have hnot_2 : t₂ ∉ Set.range rCat.wires :=
      fun ⟨i, hi⟩ ↦ ht2_cat ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
    have hloc : localIdx rCat (cswapFn ctrl t₁ t₂ β) = localIdx rCat β := by
      unfold localIdx; congr 1; funext i
      have h1' : rCat i ≠ t₁ := fun h ↦ ht1_cat ((QRegister.mem_image _ _).mpr ⟨i, h⟩)
      have h2' : rCat i ≠ t₂ := fun h ↦ ht2_cat ((QRegister.mem_image _ _).mpr ⟨i, h⟩)
      unfold cswapFn; split_ifs <;> simp [Function.update_of_ne h1', Function.update_of_ne h2']
    simp only [← Matrix.mulVec_mulVec, QRegister.embedUnitary_val, embedMatrix_mulVec_ket,
      Matrix.mulVec_sum, Matrix.mulVec_smul, C, involUnitary_mulVec_ket, hloc]
    refine Finset.sum_congr rfl fun l _ ↦ ?_
    congr 1; apply congrArg ket; funext q
    by_cases hq : q ∈ rCat.image
    · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      have h1' : rCat i ≠ t₁ := fun h ↦ ht1_cat ((QRegister.mem_image _ _).mpr ⟨i, h⟩)
      have h2' : rCat i ≠ t₂ := fun h ↦ ht2_cat ((QRegister.mem_image _ _).mpr ⟨i, h⟩)
      rw [writeReg_apply_reg]
      unfold cswapFn;
      split_ifs <;> simp [Function.update_of_ne h1', Function.update_of_ne h2', writeReg_apply_reg]
    · have hnot : q ∉ Set.range rCat.wires :=
        fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
      rw [writeReg_apply_of_not_mem _ _ _ _ hnot]
      unfold cswapFn
      rw [writeReg_apply_of_not_mem _ _ _ _ hnot_c, writeReg_apply_of_not_mem _ _ _ _ hnot_1,
        writeReg_apply_of_not_mem _ _ _ _ hnot_2]
      split_ifs
      · by_cases hq2 : q = t₂
        · subst hq2; simp
        · by_cases hq1 : q = t₁
          · subst hq1; simp [Function.update_of_ne hq2]
          · simp [Function.update_of_ne hq2, Function.update_of_ne hq1,
              writeReg_apply_of_not_mem _ _ _ _ hnot]
      · exact writeReg_apply_of_not_mem _ _ _ _ hnot
  have hsim_c : CleanSim v rScr C Pc :=
    (cleanSim_cswap v ctrl t₁ t₂ anc hc1 hc2 h12 hca h1a h2a).expand_anc hanc_in hC_comm_scr
  have hsim_all : CleanSim v rScr (C * U_full * C) (.seq Pc (.seq P_mid Pc)) :=
    hsim_c.seq (hsim.seq hsim_c)
  have hC_comm_Prc : C.1 * (rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0) =
      (rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0) * C.1 := by
    rw [← Matrix.mul_assoc, hC_comm_scr, Matrix.mul_assoc, hC_comm_cat, ← Matrix.mul_assoc]
  refine ⟨?_, ?_, C * U_full * C, hsim_all,
    hpres.conj_cswap ctrl t₁ t₂ hc1 hc2 h12 hc_W ht1_W ht2_W, fun V hV ↦ ?_⟩
  · simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hC_comm_scr, ← Matrix.mul_assoc U_mid.1, hm1, Matrix.mul_assoc, ← Matrix.mul_assoc C.1,
      hC_comm_scr, Matrix.mul_assoc]
  · simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hC_comm_cat, ← Matrix.mul_assoc U_mid.1, hm2, Matrix.mul_assoc, ← Matrix.mul_assoc C.1,
      hC_comm_cat, Matrix.mul_assoc]
  · set Prc := rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0
    calc (C * U_full * C).1 * (rCat.embedUnitary V).1 * Prc
        = C.1 * U_full.1 * (C.1 * (rCat.embedUnitary V).1) * Prc := by
            simp only [Submonoid.coe_mul, Matrix.mul_assoc]
      _ = C.1 * U_full.1 * (rCat.embedUnitary V).1 * (C.1 * Prc) := by
            rw [hC_comm_V]; simp only [Matrix.mul_assoc]
      _ = C.1 * (U_full.1 * (rCat.embedUnitary V).1 * Prc) * C.1 := by
            rw [hC_comm_Prc]; simp only [Matrix.mul_assoc]
      _ = C.1 * ((rCat.embedUnitary V).1 * U_mid.1 * Prc) * C.1 := by
            dsimp only [Prc]; rw [hcat V hV]
      _ = (rCat.embedUnitary V).1 * (C * U_mid * C).1 * Prc := by
            simp only [Submonoid.coe_mul, Matrix.mul_assoc]
            rw [← Matrix.mul_assoc C.1 (rCat.embedUnitary V).1, hC_comm_V]
            simp only [Matrix.mul_assoc, ← hC_comm_Prc]

/-- `CleanCatSim` conjugation by `cswapReg(ctrl, r₁, r₂, anc)` preserving footprint `W` unchanged!
-/
theorem CleanCatSim.conj_cswapReg [DecidableEq Var] (v : Var) {k m b : ℕ}
    {rScr : QRegister m n} {rCat : QRegister b n} {W : Finset (Wire n)}
    {U_mid : Unitary (2 ^ n)} {P_mid : DynamicCircuit Var n}
    (hmid : CleanCatSim v rScr rCat W U_mid P_mid)
    (ctrl : Wire n) (r₁ r₂ : QRegister k n) (anc : Wire n)
    (hc1 : ctrl ∉ r₁.image) (hc2 : ctrl ∉ r₂.image) (h12 : r₁.DisjointWires r₂)
    (hca : ctrl ≠ anc) (ha1 : anc ∉ r₁.image) (ha2 : anc ∉ r₂.image)
    (hanc_in : (QRegister.singleton anc).image ⊆ rScr.image)
    (h1_scr : r₁.DisjointWires rScr) (h2_scr : r₂.DisjointWires rScr)
    (hc_cat : ctrl ∉ rCat.image) (h1_cat : r₁.DisjointWires rCat) (h2_cat : r₂.DisjointWires rCat)
    (hc_W : ctrl ∉ W) (h1_W : Disjoint r₁.image W) (h2_W : Disjoint r₂.image W) :
    let C := cswapRegUnitary ctrl r₁ r₂ hc1 hc2 h12
    let Pc := cswapReg v ctrl r₁ r₂ anc hc1 hc2 h12 hca ha1 ha2
    CleanCatSim v rScr rCat W (C * U_mid * C) (.seq Pc (.seq P_mid Pc)) := by
  intro C Pc
  rcases hmid with ⟨hm1, hm2, U_full, hsim, hpres, hcat⟩
  have hC_pres : PreservesOutside (r₁.image ∪ r₂.image) C :=
    PreservesOutside.of_cswapReg ctrl r₁ r₂ hc1 hc2 h12
  have hC_comm_scr : C.1 * rScr.basisOutcomeProjector 0 = rScr.basisOutcomeProjector 0 * C.1 :=
    hC_pres.comm_reg_projector rScr (Finset.disjoint_left.mpr fun q hq hm ↦ by
      rw [QRegister.mem_image] at hq; rcases hq with ⟨j, rfl⟩
      rcases Finset.mem_union.mp hm with h1 | h2
      · rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, hi⟩; exact h1_scr.ne i j hi
      · rw [QRegister.mem_image] at h2; rcases h2 with ⟨i, hi⟩; exact h2_scr.ne i j hi) 0
  have hC_comm_cat : C.1 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 * C.1 :=
    hC_pres.comm_reg_projector rCat (Finset.disjoint_left.mpr fun q hq hm ↦ by
      rw [QRegister.mem_image] at hq; rcases hq with ⟨j, rfl⟩
      rcases Finset.mem_union.mp hm with h1 | h2
      · rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, hi⟩; exact h1_cat.ne i j hi
      · rw [QRegister.mem_image] at h2; rcases h2 with ⟨i, hi⟩; exact h2_cat.ne i j hi) 0
  have hC_comm_V : ∀ V : Unitary (2 ^ b),
    C.1 * (rCat.embedUnitary V).1 = (rCat.embedUnitary V).1 * C.1 := fun V ↦ by
    apply matrix_ext_ket; intro β
    have hloc : localIdx rCat (cswapRegFn ctrl r₁ r₂ β) = localIdx rCat β := by
      unfold localIdx; congr 1; funext i
      exact cswapRegFn_apply_outside ctrl r₁ r₂ β (rCat i)
        (h1_cat.apply_not_mem_left i) (h2_cat.apply_not_mem_left i)
    simp only [← Matrix.mulVec_mulVec, QRegister.embedUnitary_val, embedMatrix_mulVec_ket,
      Matrix.mulVec_sum, Matrix.mulVec_smul, C, cswapRegUnitary, involUnitary_mulVec_ket, hloc]
    refine Finset.sum_congr rfl fun l _ ↦ ?_
    congr 1; apply congrArg ket; funext q
    by_cases hq : q ∈ rCat.image
    · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      rw [writeReg_apply_reg, cswapRegFn_apply_outside ctrl r₁ r₂ _ (rCat i)
        (h1_cat.apply_not_mem_left i) (h2_cat.apply_not_mem_left i), writeReg_apply_reg]
    · have hnot : q ∉ Set.range rCat.wires :=
        fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
      rw [writeReg_apply_of_not_mem _ _ _ _ hnot]
      have hcw : writeReg β rCat (basisBits b l) ctrl = β ctrl :=
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hc_cat ((QRegister.mem_image _ _).mpr ⟨i,
          hi⟩))
      by_cases hbc : β ctrl = 1
      · have hcw1 : writeReg β rCat (basisBits b l) ctrl = 1 := hcw.trans hbc
        by_cases hq1 : q ∈ r₁.image
        · rw [QRegister.mem_image] at hq1; rcases hq1 with ⟨j, rfl⟩
          rw [cswapRegFn_apply_left ctrl r₁ r₂ _ hcw1 j, cswapRegFn_apply_left ctrl r₁ r₂ _ hbc j]
          exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ h2_cat.ne j i hi.symm)
        · by_cases hq2 : q ∈ r₂.image
          · rw [QRegister.mem_image] at hq2; rcases hq2 with ⟨j, rfl⟩
            rw [cswapRegFn_apply_right ctrl r₁ r₂ h12 _ hcw1 j,
              cswapRegFn_apply_right ctrl r₁ r₂ h12 _ hbc j]
            exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ h1_cat.ne j i hi.symm)
          · rw [cswapRegFn_apply_outside ctrl r₁ r₂ _ q hq1 hq2,
              cswapRegFn_apply_outside ctrl r₁ r₂ _ q hq1 hq2,
              writeReg_apply_of_not_mem _ _ _ _ hnot]
      · have hcw0 : writeReg β rCat (basisBits b l) ctrl ≠ 1 := by rwa [hcw]
        unfold cswapRegFn;
        rw [ite_eq_right hcw0, ite_eq_right hbc, writeReg_apply_of_not_mem _ _ _ _ hnot]
  have hsim_c : CleanSim v rScr C Pc :=
    (cleanSim_cswapReg v ctrl r₁ r₂ anc hc1 hc2 h12 hca ha1 ha2).expand_anc hanc_in hC_comm_scr
  have hsim_all : CleanSim v rScr (C * U_full * C) (.seq Pc (.seq P_mid Pc)) :=
    hsim_c.seq (hsim.seq hsim_c)
  have hC_comm_Prc : C.1 * (rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0) =
      (rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0) * C.1 := by
    rw [← Matrix.mul_assoc, hC_comm_scr, Matrix.mul_assoc, hC_comm_cat, ← Matrix.mul_assoc]
  refine ⟨?_, ?_, C * U_full * C, hsim_all,
    hpres.conj_cswapReg ctrl r₁ r₂ hc1 hc2 h12 hc_W h1_W h2_W, fun V hV ↦ ?_⟩
  · simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hC_comm_scr, ← Matrix.mul_assoc U_mid.1, hm1, Matrix.mul_assoc, ← Matrix.mul_assoc C.1,
      hC_comm_scr, Matrix.mul_assoc]
  · simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hC_comm_cat, ← Matrix.mul_assoc U_mid.1, hm2, Matrix.mul_assoc, ← Matrix.mul_assoc C.1,
      hC_comm_cat, Matrix.mul_assoc]
  · set Prc := rScr.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0
    calc (C * U_full * C).1 * (rCat.embedUnitary V).1 * Prc
        = C.1 * U_full.1 * (C.1 * (rCat.embedUnitary V).1) * Prc := by
            simp only [Submonoid.coe_mul, Matrix.mul_assoc]
      _ = C.1 * U_full.1 * (rCat.embedUnitary V).1 * (C.1 * Prc) := by
            rw [hC_comm_V]; simp only [Matrix.mul_assoc]
      _ = C.1 * (U_full.1 * (rCat.embedUnitary V).1 * Prc) * C.1 := by
            rw [hC_comm_Prc]; simp only [Matrix.mul_assoc]
      _ = C.1 * ((rCat.embedUnitary V).1 * U_mid.1 * Prc) * C.1 := by
            dsimp only [Prc]; rw [hcat V hV]
      _ = (rCat.embedUnitary V).1 * (C * U_mid * C).1 * Prc := by
            simp only [Submonoid.coe_mul, Matrix.mul_assoc]
            rw [← Matrix.mul_assoc C.1 (rCat.embedUnitary V).1, hC_comm_V]
            simp only [Matrix.mul_assoc, ← hC_comm_Prc]

open THCSelectRegs in
/-- Half-step `D` of `thcSelectDyn = D ;; mSwCirc ;; D`:
swaps `(rMu, wSigma) ↔ (rNu, wTau)` when `wSw = 1`, computes `wEn = wGood ∧ ¬(wSw ∧ wIs1b)` via
`wTmp`,
applies `orbReflSelectDyn`, and cleanly uncomputes everything. -/
def thcSelectStepD (v : Var) {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) : DynamicCircuit Var n :=
  let P_cswMu := cswapReg v R.wSw R.rMu R.rNu R.wMsb
    (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_nu (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_nu (by decide))
    (ne_of_tag R.tag _ _ R.ht_sw R.ht_msb (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_nu (by decide))
  let P_cswSp := cswap v R.wSw R.wSigma R.wTau R.wMsb
    (ne_of_tag R.tag _ _ R.ht_sw R.ht_sigma (by decide))
    (ne_of_tag R.tag _ _ R.ht_sw R.ht_tau (by decide))
    (ne_of_tag R.tag _ _ R.ht_sigma R.ht_tau (by decide))
    (ne_of_tag R.tag _ _ R.ht_sw R.ht_msb (by decide))
    (ne_of_tag R.tag _ _ R.ht_sigma R.ht_msb (by decide))
    (ne_of_tag R.tag _ _ R.ht_tau R.ht_msb (by decide))
  let P_orb := orbReflSelectDyn v R.hsplit R.rSys R.rMu R.wSigma R.wEn R.rCatTop
    R.rAngAll R.rOh R.rAncs R.rCarry R.wMsb
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_sys (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_sys (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_catTop (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_ang (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_ancs (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_sys (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_mu (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_catTop (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_ang (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_ancs (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_mu (by decide))
    (ne_of_tag R.tag _ _ R.ht_sigma R.ht_en (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_catTop (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_ang (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_oh (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_ancs (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_carry (by decide))
    (ne_of_tag R.tag _ _ R.ht_sigma R.ht_msb (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_catTop (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_ang (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_oh (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_ancs (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_carry (by decide))
    (ne_of_tag R.tag _ _ R.ht_en R.ht_msb (by decide))
    (disj_of_tag R.tag _ _ R.ht_catTop R.ht_ang (by decide))
    (disj_of_tag R.tag _ _ R.ht_catTop R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_catTop R.ht_ancs (by decide))
    (disj_of_tag R.tag _ _ R.ht_catTop R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_catTop (by decide))
    (disj_of_tag R.tag _ _ R.ht_ang R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_ang R.ht_ancs (by decide))
    (disj_of_tag R.tag _ _ R.ht_ang R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_ang (by decide))
    R.hoh_anc
    (disj_of_tag R.tag _ _ R.ht_oh R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_ancs R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_ancs (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_carry (by decide))
    K angles
  .seq P_cswMu
    (.seq
      (.seq P_cswSp
        (.seq
          (.seq (DynamicCircuit.andCompute R.wSw R.wIs1b R.wTmp
              (ne_of_tag R.tag _ _ R.ht_sw R.ht_tmp (by decide))
              (ne_of_tag R.tag _ _ R.ht_is1b R.ht_tmp (by decide)))
            (.seq
              (.seq (.circuit (Circuit.X R.wTmp))
                (.seq (.seq (DynamicCircuit.andCompute R.wGood R.wTmp R.wEn
                      (ne_of_tag R.tag _ _ R.ht_good R.ht_en (by decide))
                      (ne_of_tag R.tag _ _ R.ht_tmp R.ht_en (by decide)))
                    (.seq P_orb
                      (DynamicCircuit.andUncompute v R.wGood R.wTmp R.wEn
                        (ne_of_tag R.tag _ _ R.ht_good R.ht_tmp (by decide)))))
                  (.circuit (Circuit.X R.wTmp))))
              (DynamicCircuit.andUncompute v R.wSw R.wIs1b R.wTmp
                (ne_of_tag R.tag _ _ R.ht_sw R.ht_is1b (by decide)))))
          P_cswSp))
      P_cswMu)

open THCSelectRegs in
/-- Full self-inverse THC SELECT circuit `D ;; mSwCirc ;; D` (`0` `TOFF`, catalytic Givens). -/
def thcSelectDyn (v : Var) {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) : DynamicCircuit Var n :=
  let D := thcSelectStepD v R K angles
  let M := mSwCirc R.wGood R.wSgn R.wSw
    (ne_of_tag R.tag _ _ R.ht_good R.ht_sgn (by decide))
    (ne_of_tag R.tag _ _ R.ht_good R.ht_sw (by decide))
  .seq D (.seq (.circuit M) D)

theorem count_thcSelectStepD_t_le (v : Var) {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (thcSelectStepD v R K angles).count PrimitiveGate.T ≤
      8 * a_orb + 16 +
        (8 * N + 4 * (K - 1 + a_orb) + 16 * (N - 1) * (beth - 1) +
          (4 * (2 ^ (ru_ang + 1) - 2) +
            4 * ((K + 2 ^ (ru_ang + 1) - 1) / 2 ^ (ru_ang + 1) - 1 + dHi_u))) := by
  unfold thcSelectStepD
  dsimp only
  simp only [DynamicCircuit.count, count_cswapReg_t, count_cswap_t,
    DynamicCircuit.count_andCompute_t, DynamicCircuit.count_andUncompute_t,
    Circuit.X, Circuit.single, Circuit.count_gate]
  have hle : ∀ (orb B : ℕ), orb ≤ B →
      4 * a_orb + (4 + (4 + (0 + (4 + (orb + 0) + 0) + 0) + 4) + 4 * a_orb) ≤ 8 * a_orb + 16 + B :=
        by omega
  exact hle _ _ (count_orbReflSelectDyn_t_le v R.hsplit R.rSys R.rMu R.wSigma R.wEn R.rCatTop
    R.rAngAll R.rOh R.rAncs R.rCarry R.wMsb
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ K
      angles)

theorem count_thcSelectStepD_toff (v : Var) {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (thcSelectStepD v R K angles).count PrimitiveGate.TOFF = 0 := by
  unfold thcSelectStepD
  simp [count_cswapReg_toff, count_cswap_toff, count_orbReflSelectDyn_toff,
    DynamicCircuit.count_andCompute_toff, DynamicCircuit.count_andUncompute_toff,
    Circuit.X, Circuit.single, Circuit.count_gate]

theorem count_thcSelectDyn_t_le (v : Var) {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (thcSelectDyn v R K angles).count PrimitiveGate.T ≤
      2 * (8 * a_orb + 16 +
        (8 * N + 4 * (K - 1 + a_orb) + 16 * (N - 1) * (beth - 1) +
          (4 * (2 ^ (ru_ang + 1) - 2) +
            4 * ((K + 2 ^ (ru_ang + 1) - 1) / 2 ^ (ru_ang + 1) - 1 + dHi_u)))) + 4 := by
  unfold thcSelectDyn
  have hD := count_thcSelectStepD_t_le v R K angles
  simp only [DynamicCircuit.count, count_mSwCirc_t]
  omega

theorem count_thcSelectDyn_toff (v : Var) {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (thcSelectDyn v R K angles).count PrimitiveGate.TOFF = 0 := by
  unfold thcSelectDyn
  simp [count_thcSelectStepD_toff, count_mSwCirc_toff]

open THCSelectRegs in
/-- Classical pre-permutation `V_pre` for `thcSelectStepD` (self-inverse elementary involutions). -/
noncomputable def thcPreUnitary {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) : Unitary (2 ^ n) :=
  let U_cswMu := cswapRegUnitary R.wSw R.rMu R.rNu
    (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_nu (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_nu (by decide))
  let U_cswSp := involUnitary (cswapFn R.wSw R.wSigma R.wTau)
    (cswapFn_invol R.wSw R.wSigma R.wTau
      (ne_of_tag R.tag _ _ R.ht_sw R.ht_sigma (by decide))
      (ne_of_tag R.tag _ _ R.ht_sw R.ht_tau (by decide))
      (ne_of_tag R.tag _ _ R.ht_sigma R.ht_tau (by decide)))
  let U_t1 := (Circuit.TOFF R.wSw R.wIs1b R.wTmp
    (ne_of_tag R.tag _ _ R.ht_sw R.ht_is1b (by decide))
    (ne_of_tag R.tag _ _ R.ht_sw R.ht_tmp (by decide))
    (ne_of_tag R.tag _ _ R.ht_is1b R.ht_tmp (by decide))).eval
  let U_x := (Circuit.X R.wTmp).eval
  let U_t2 := (Circuit.TOFF R.wGood R.wTmp R.wEn
    (ne_of_tag R.tag _ _ R.ht_good R.ht_tmp (by decide))
    (ne_of_tag R.tag _ _ R.ht_good R.ht_en (by decide))
    (ne_of_tag R.tag _ _ R.ht_tmp R.ht_en (by decide))).eval
  U_t2 * U_x * U_t1 * U_cswSp * U_cswMu

open THCSelectRegs in
/-- Effective unitary of `thcSelectStepD`: `V_pre⁻¹ * orbReflSelectUnitary * V_pre` (automatically
self-inverse & Hermitian!). -/
noncomputable def thcStepDUnitary {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) : Unitary (2 ^ n) :=
  let U_orb := orbReflSelectUnitary (beth := beth) R.rSys R.rMu R.wSigma R.wEn
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_sys (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_sys (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_mu (by decide))
    (ne_of_tag R.tag _ _ R.ht_sigma R.ht_en (by decide))
    K angles
  (thcPreUnitary R)⁻¹ * U_orb * thcPreUnitary R

open THCSelectRegs in
/-- Full effective unitary of `thcSelectDyn`: `D * mSwCirc.eval * D` (self-inverse & Hermitian!). -/
noncomputable def thcSelectUnitary {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) : Unitary (2 ^ n) :=
  let D := thcStepDUnitary R K angles
  let M := (mSwCirc R.wGood R.wSgn R.wSw
    (ne_of_tag R.tag _ _ R.ht_good R.ht_sgn (by decide))
    (ne_of_tag R.tag _ _ R.ht_good R.ht_sw (by decide))).eval
  D * M * D

theorem thcStepDUnitary_mul_self {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    thcStepDUnitary R K angles * thcStepDUnitary R K angles = 1 := by
  unfold thcStepDUnitary
  set V := thcPreUnitary R
  set U := orbReflSelectUnitary (beth := beth) R.rSys R.rMu R.wSigma R.wEn _ _ _ _ _ _ K angles
  have hU : U * U = 1 := orbReflSelectUnitary_mul_self _ _ _ _ _ _ _ _ _ _ K angles
  calc V⁻¹ * U * V * (V⁻¹ * U * V)
      = V⁻¹ * U * (V * V⁻¹) * U * V := by simp only [mul_assoc]
    _ = V⁻¹ * (U * U) * V := by rw [mul_inv_cancel, mul_one]; simp only [mul_assoc]
    _ = 1 := by rw [hU, mul_one, inv_mul_cancel]

theorem thcStepDUnitary_herm {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (thcStepDUnitary R K angles).1ᴴ = (thcStepDUnitary R K angles).1 :=
  unitary_conjTranspose_eq_self_of_mul_self _ (thcStepDUnitary_mul_self R K angles)

open THCSelectRegs in
theorem thcSelectUnitary_mul_self {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    thcSelectUnitary R K angles * thcSelectUnitary R K angles = 1 := by
  unfold thcSelectUnitary
  set D := thcStepDUnitary R K angles
  set M := (mSwCirc R.wGood R.wSgn R.wSw _ _).eval
  have hD : D * D = 1 := thcStepDUnitary_mul_self R K angles
  have hM : M * M = 1 := mSwCirc_mul_self R.wGood R.wSgn R.wSw _ _
    (ne_of_tag R.tag _ _ R.ht_sgn R.ht_sw (by decide))
  calc D * M * D * (D * M * D)
      = D * M * (D * D) * M * D := by simp only [mul_assoc]
    _ = D * (M * M) * D := by rw [hD, mul_one]; simp only [mul_assoc]
    _ = 1 := by rw [hM, mul_one, hD]

theorem thcSelectUnitary_herm {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    (thcSelectUnitary R K angles).1ᴴ = (thcSelectUnitary R K angles).1 :=
  unitary_conjTranspose_eq_self_of_mul_self _ (thcSelectUnitary_mul_self R K angles)

/-- Classical bit-map of `thcPreUnitary R` (pure classical involution product; leaves `rSys`
untouched!). -/
noncomputable def thcPreFn {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (β : BitAssignment n) : BitAssignment n :=
  let β1 := cswapRegFn R.wSw R.rMu R.rNu β
  let β2 := cswapFn R.wSw R.wSigma R.wTau β1
  let β3 := Function.update β2 R.wTmp (β2 R.wTmp + β2 R.wSw * β2 R.wIs1b)
  let β4 := Function.update β3 R.wTmp (β3 R.wTmp + 1)
  Function.update β4 R.wEn (β4 R.wEn + β4 R.wGood * β4 R.wTmp)

/-- Inverse bit-map of `thcPreUnitary R`. -/
noncomputable def thcPreInvFn {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (β : BitAssignment n) : BitAssignment n :=
  let β1 := Function.update β R.wEn (β R.wEn + β R.wGood * β R.wTmp)
  let β2 := Function.update β1 R.wTmp (β1 R.wTmp + 1)
  let β3 := Function.update β2 R.wTmp (β2 R.wTmp + β2 R.wSw * β2 R.wIs1b)
  let β4 := cswapFn R.wSw R.wSigma R.wTau β3
  cswapRegFn R.wSw R.rMu R.rNu β4

open THCSelectRegs in
theorem thcPreUnitary_mulVec_ket {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (β : BitAssignment n) :
    (thcPreUnitary R).1 *ᵥ ket β = ket (thcPreFn R β) := by
  unfold thcPreUnitary thcPreFn
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, cswapRegUnitary, involUnitary_mulVec_ket,
    ket_TOFF, ket_X]

open THCSelectRegs in
theorem thcPreUnitary_inv_eq {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) :
    let U_cswMu := cswapRegUnitary R.wSw R.rMu R.rNu
      (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_mu (by decide))
      (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_nu (by decide))
      (disj_of_tag R.tag _ _ R.ht_mu R.ht_nu (by decide))
    let U_cswSp := involUnitary (cswapFn R.wSw R.wSigma R.wTau)
      (cswapFn_invol R.wSw R.wSigma R.wTau
        (ne_of_tag R.tag _ _ R.ht_sw R.ht_sigma (by decide))
        (ne_of_tag R.tag _ _ R.ht_sw R.ht_tau (by decide))
        (ne_of_tag R.tag _ _ R.ht_sigma R.ht_tau (by decide)))
    let U_t1 := (Circuit.TOFF R.wSw R.wIs1b R.wTmp
      (ne_of_tag R.tag _ _ R.ht_sw R.ht_is1b (by decide))
      (ne_of_tag R.tag _ _ R.ht_sw R.ht_tmp (by decide))
      (ne_of_tag R.tag _ _ R.ht_is1b R.ht_tmp (by decide))).eval
    let U_x := (Circuit.X R.wTmp).eval
    let U_t2 := (Circuit.TOFF R.wGood R.wTmp R.wEn
      (ne_of_tag R.tag _ _ R.ht_good R.ht_tmp (by decide))
      (ne_of_tag R.tag _ _ R.ht_good R.ht_en (by decide))
      (ne_of_tag R.tag _ _ R.ht_tmp R.ht_en (by decide))).eval
    (thcPreUnitary R)⁻¹ = U_cswMu * U_cswSp * U_t1 * U_x * U_t2 := by
  intro U_cswMu U_cswSp U_t1 U_x U_t2
  have hMu : U_cswMu * U_cswMu = 1 := involUnitary_mul_self _ _
  have hSp : U_cswSp * U_cswSp = 1 := involUnitary_mul_self _ _
  have hT1 : U_t1 * U_t1 = 1 := by
    apply unitary_ext_ket; intro γ
    simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
      U_t1, ket_TOFF, Function.update_self,
      Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_sw R.ht_tmp (by decide)),
      Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_is1b R.ht_tmp (by decide)),
      Function.update_idem, add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]
  have hX : U_x * U_x = 1 := by
    apply unitary_ext_ket; intro γ
    simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
      U_x, ket_X, Function.update_self, Function.update_idem,
      add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]
  have hT2 : U_t2 * U_t2 = 1 := by
    apply unitary_ext_ket; intro γ
    simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
      U_t2, ket_TOFF, Function.update_self,
      Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_good R.ht_en (by decide)),
      Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_tmp R.ht_en (by decide)),
      Function.update_idem, add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]
  symm; apply eq_inv_of_mul_eq_one_left
  unfold thcPreUnitary
  change U_cswMu * U_cswSp * U_t1 * U_x * U_t2 * (U_t2 * U_x * U_t1 * U_cswSp * U_cswMu) = 1
  calc U_cswMu * U_cswSp * U_t1 * U_x * U_t2 * (U_t2 * U_x * U_t1 * U_cswSp * U_cswMu)
      = U_cswMu * U_cswSp * U_t1 * U_x * (U_t2 * U_t2) * U_x * U_t1 * U_cswSp * U_cswMu :=
        by simp only [mul_assoc]
    _ = U_cswMu * U_cswSp * U_t1 * (U_x * U_x) * U_t1 * U_cswSp * U_cswMu :=
      by rw [hT2, mul_one]; simp only [mul_assoc]
    _ = U_cswMu * U_cswSp * (U_t1 * U_t1) * U_cswSp * U_cswMu :=
      by rw [hX, mul_one]; simp only [mul_assoc]
    _ = U_cswMu * (U_cswSp * U_cswSp) * U_cswMu := by rw [hT1, mul_one]; simp only [mul_assoc]
    _ = 1 := by rw [hSp, mul_one, hMu]

open THCSelectRegs in
theorem thcPreUnitary_inv_mulVec_ket {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (β : BitAssignment n) :
    (thcPreUnitary R)⁻¹.1 *ᵥ ket β = ket (thcPreInvFn R β) := by
  rw [thcPreUnitary_inv_eq]
  unfold thcPreInvFn
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, cswapRegUnitary, involUnitary_mulVec_ket,
    ket_TOFF, ket_X]

theorem thcPreInvFn_thcPreFn {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (β : BitAssignment n) :
    thcPreInvFn R (thcPreFn R β) = β := by
  have h : ket (thcPreInvFn R (thcPreFn R β)) = ket β := by
    rw [← thcPreUnitary_inv_mulVec_ket, ← thcPreUnitary_mulVec_ket, Matrix.mulVec_mulVec,
      ← Submonoid.coe_mul, inv_mul_cancel, Submonoid.coe_one, Matrix.one_mulVec]
  have h1 := congrFun h ((basisBits n).symm β)
  simp only [ket, basisState, Pi.single_apply, ↓reduceIte] at h1
  by_contra hne
  have hne' : (basisBits n).symm (thcPreInvFn R (thcPreFn R β)) ≠ (basisBits n).symm β :=
    fun heq ↦ hne ((basisBits n).symm.injective heq)
  rw [ite_eq_right hne'.symm] at h1
  exact zero_ne_one h1

open THCSelectRegs in
theorem thcPreFn_writeReg_sys {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (β : BitAssignment n)
      (bits : BitAssignment (2 * N)) :
    thcPreFn R (writeReg β R.rSys bits) = writeReg (thcPreFn R β) R.rSys bits := by
  -- Every wire touched by thcPreFn has tag ≠ 0 (disjoint from rSys)!
  have hsys_not : ∀ q ∈ R.rSys.image, R.tag q = 0 := fun q hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩; exact R.ht_sys i
  have h1 : ∀ γ (b : BitAssignment (2 * N)),
      cswapRegFn R.wSw R.rMu R.rNu (writeReg γ R.rSys b) =
        writeReg (cswapRegFn R.wSw R.rMu R.rNu γ) R.rSys b := by
    intro γ b; funext q
    have hsw : writeReg γ R.rSys b R.wSw = γ R.wSw :=
      writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by
        have := congrArg R.tag hi; rw [R.ht_sys, R.ht_sw] at this; omega)
    by_cases hq : q ∈ R.rSys.image
    · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      rw [cswapRegFn_apply_outside _ _ _ _ _
            (not_mem_of_tag R.tag _ _ (R.ht_sys i) R.ht_mu (by decide))
            (not_mem_of_tag R.tag _ _ (R.ht_sys i) R.ht_nu (by decide)),
          writeReg_apply_reg, writeReg_apply_reg]
    · have hnot : q ∉ Set.range R.rSys.wires :=
        fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
      rw [writeReg_apply_of_not_mem _ _ _ _ hnot]
      by_cases hmu : q ∈ R.rMu.image
      · rw [QRegister.mem_image] at hmu; rcases hmu with ⟨j, rfl⟩
        by_cases hs : γ R.wSw = 1
        · rw [cswapRegFn_apply_left _ _ _ _ (hsw.trans hs), cswapRegFn_apply_left _ _ _ _ hs,
            writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
              hi⟩ ↦ by have := congrArg R.tag hi; rw [R.ht_sys, R.ht_nu] at this; omega)]
        · unfold cswapRegFn; simp [hsw, hs, writeReg_apply_of_not_mem _ _ _ _ hnot]
      · by_cases hnu : q ∈ R.rNu.image
        · rw [QRegister.mem_image] at hnu; rcases hnu with ⟨j, rfl⟩
          by_cases hs : γ R.wSw = 1
          · rw [cswapRegFn_apply_right _ _ _ (disj_of_tag R.tag _ _ R.ht_mu R.ht_nu (by decide)) _
              (hsw.trans hs),
              cswapRegFn_apply_right _ _ _ (disj_of_tag R.tag _ _ R.ht_mu R.ht_nu (by decide)) _ hs,
              writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                hi⟩ ↦ by have := congrArg R.tag hi; rw [R.ht_sys, R.ht_mu] at this; omega)]
          · unfold cswapRegFn; simp [hsw, hs, writeReg_apply_of_not_mem _ _ _ _ hnot]
        · rw [cswapRegFn_apply_outside _ _ _ _ _ hmu hnu,
            cswapRegFn_apply_outside _ _ _ _ _ hmu hnu,
            writeReg_apply_of_not_mem _ _ _ _ hnot]
  have h2 : ∀ γ (b : BitAssignment (2 * N)),
      cswapFn R.wSw R.wSigma R.wTau (writeReg γ R.rSys b) =
        writeReg (cswapFn R.wSw R.wSigma R.wTau γ) R.rSys b := by
    intro γ b; funext q
    have hsw : writeReg γ R.rSys b R.wSw = γ R.wSw :=
      writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by
        have := congrArg R.tag hi; rw [R.ht_sys, R.ht_sw] at this; omega)
    have hsg : writeReg γ R.rSys b R.wSigma = γ R.wSigma :=
      writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by
        have := congrArg R.tag hi; rw [R.ht_sys, R.ht_sigma] at this; omega)
    have hta : writeReg γ R.rSys b R.wTau = γ R.wTau :=
      writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by
        have := congrArg R.tag hi; rw [R.ht_sys, R.ht_tau] at this; omega)
    by_cases hq : q ∈ R.rSys.image
    · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      have hne1 : R.rSys i ≠ R.wSigma := ne_of_tag R.tag _ _ (R.ht_sys i) R.ht_sigma (by decide)
      have hne2 : R.rSys i ≠ R.wTau := ne_of_tag R.tag _ _ (R.ht_sys i) R.ht_tau (by decide)
      unfold cswapFn;
      split_ifs <;>
        simp [Function.update_of_ne hne1, Function.update_of_ne hne2, writeReg_apply_reg]
    · have hnot : q ∉ Set.range R.rSys.wires :=
        fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
      rw [writeReg_apply_of_not_mem _ _ _ _ hnot]
      unfold cswapFn; simp only [hsw, hsg, hta]
      split_ifs
      · by_cases hqt : q = R.wTau
        · subst hqt; simp
        · by_cases hqs : q = R.wSigma
          · subst hqs; simp [Function.update_of_ne hqt]
          · simp [Function.update_of_ne hqt, Function.update_of_ne hqs,
              writeReg_apply_of_not_mem _ _ _ _ hnot]
      · exact writeReg_apply_of_not_mem _ _ _ _ hnot
  have hupd_comm : ∀ (γ : BitAssignment n) (b : BitAssignment (2 * N)) (w : Wire n) (val : ZMod 2),
      w ∉ R.rSys.image →
      Function.update (writeReg γ R.rSys b) w val = writeReg (Function.update γ w val) R.rSys b :=
        by
    intro γ b w val hw; funext q
    by_cases hqw : q = w
    · subst hqw
      rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
        hi⟩ ↦ hw ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)),
        Function.update_self]
    · rw [Function.update_of_ne hqw]
      by_cases hq : q ∈ R.rSys.image
      · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩;
        rw [writeReg_apply_reg, writeReg_apply_reg]
      · have hnot : q ∉ Set.range R.rSys.wires :=
          fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
        rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot,
          Function.update_of_ne hqw]
  unfold thcPreFn; dsimp only
  rw [h1, h2]
  have hw_eq : ∀ (γ : BitAssignment n) (w : Wire n),
    w ∉ R.rSys.image → writeReg γ R.rSys bits w = γ w :=
    fun γ w hw ↦ writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
      hi⟩ ↦ hw ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))
  have hntmp : R.wTmp ∉ R.rSys.image := not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_sys (by decide)
  have hnen : R.wEn ∉ R.rSys.image := not_mem_of_tag R.tag _ _ R.ht_en R.ht_sys (by decide)
  have hnsw : R.wSw ∉ R.rSys.image := not_mem_of_tag R.tag _ _ R.ht_sw R.ht_sys (by decide)
  have hnis : R.wIs1b ∉ R.rSys.image := not_mem_of_tag R.tag _ _ R.ht_is1b R.ht_sys (by decide)
  have hngd : R.wGood ∉ R.rSys.image := not_mem_of_tag R.tag _ _ R.ht_good R.ht_sys (by decide)
  rw [hw_eq _ R.wTmp hntmp, hw_eq _ R.wSw hnsw, hw_eq _ R.wIs1b hnis, hupd_comm _ _ _ _ hntmp,
    hw_eq _ R.wTmp hntmp, hupd_comm _ _ _ _ hntmp,
    hw_eq _ R.wEn hnen, hw_eq _ R.wGood hngd, hw_eq _ R.wTmp hntmp, hupd_comm _ _ _ _ hnen]

theorem thcPreInvFn_writeReg_sys {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n) (β : BitAssignment n)
      (bits : BitAssignment (2 * N)) :
    thcPreInvFn R (writeReg (thcPreFn R β) R.rSys bits) = writeReg β R.rSys bits := by
  rw [← thcPreFn_writeReg_sys, thcPreInvFn_thcPreFn]

/-- Exact ket-level action of `thcStepDUnitary` for ANY `β` with `β wTmp = 0, β wEn = 0`! -/
theorem thcStepDUnitary_mulVec_ket {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (hN : 0 < N) (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) (β : BitAssignment n)
    (htmp0 : β R.wTmp = 0) (hen0 : β R.wEn = 0) :
    let idx := if β R.wSw = 1 then regNat R.rNu β else regNat R.rMu β
    let σ := bitFin2 (if β R.wSw = 1 then β R.wTau else β R.wSigma)
    (thcStepDUnitary R K angles).1 *ᵥ ket β =
      R.rSys.embedMatrix (if β R.wGood = 1 ∧ ¬(β R.wSw = 1 ∧ β R.wIs1b = 1) then
        orbReflOp N (givensVec beth (if idx < K then angles idx else 0)) σ else 1) *ᵥ ket β := by
  intro idx σ
  unfold thcStepDUnitary
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, thcPreUnitary_mulVec_ket,
    orbReflSelectUnitary_mulVec_ket hN, embedMatrix_mulVec_ket, Matrix.mulVec_sum]
  have hloc : localIdx R.rSys (thcPreFn R β) = localIdx R.rSys β := by
    have h0 : ∀ i, thcPreFn R β (R.rSys i) = β (R.rSys i) := fun i ↦ by
      have h := congrFun (thcPreFn_writeReg_sys R β (fun j ↦ β (R.rSys j))) (R.rSys i)
      have hself : writeReg β R.rSys (fun j ↦ β (R.rSys j)) = β := by
        funext q
        by_cases hm : q ∈ R.rSys.image
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨j, rfl⟩; rw [writeReg_apply_reg]
        · exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j,
            hj⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨j, hj⟩))
      rw [hself, writeReg_apply_reg] at h; exact h
    unfold localIdx; congr 1; funext i; exact h0 i
  -- Compute thcPreFn R β on wEn, wSigma, rMu!
  have h_pre_en : (thcPreFn R β R.wEn).val = 1 ↔ β R.wGood = 1 ∧ ¬(β R.wSw = 1 ∧ β R.wIs1b = 1) :=
    by
    unfold thcPreFn
    have hsw_c1 : cswapRegFn R.wSw R.rMu R.rNu β R.wSw = β R.wSw :=
      cswapRegFn_apply_outside _ _ _ _ _
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_sw R.ht_mu (by decide))
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_sw R.ht_nu (by decide))
    have htmp_c1 : cswapRegFn R.wSw R.rMu R.rNu β R.wTmp = 0 := by
      rw [cswapRegFn_apply_outside _ _ _ _ _
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_mu (by decide))
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_nu (by decide)), htmp0]
    have his_c1 : cswapRegFn R.wSw R.rMu R.rNu β R.wIs1b = β R.wIs1b :=
      cswapRegFn_apply_outside _ _ _ _ _
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_is1b R.ht_mu (by decide))
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_is1b R.ht_nu (by decide))
    have hgd_c1 : cswapRegFn R.wSw R.rMu R.rNu β R.wGood = β R.wGood :=
      cswapRegFn_apply_outside _ _ _ _ _
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_good R.ht_mu (by decide))
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_good R.ht_nu (by decide))
    have hen_c1 : cswapRegFn R.wSw R.rMu R.rNu β R.wEn = 0 := by
      rw [cswapRegFn_apply_outside _ _ _ _ _
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_en R.ht_mu (by decide))
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_en R.ht_nu (by decide)), hen0]
    have hcs_ne : ∀ w (γ : BitAssignment n),
      w ≠ R.wSigma → w ≠ R.wTau → cswapFn R.wSw R.wSigma R.wTau γ w = γ w := by
      intro w γ h1 h2; unfold cswapFn;
      split_ifs <;> simp [Function.update_of_ne h1, Function.update_of_ne h2]
    have hsw2 : cswapFn R.wSw R.wSigma R.wTau (cswapRegFn R.wSw R.rMu R.rNu β) R.wSw = β R.wSw := by
      rw [hcs_ne _ _ (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_sw R.ht_sigma (by decide))
        (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_sw R.ht_tau (by decide)), hsw_c1]
    have htmp2 : cswapFn R.wSw R.wSigma R.wTau (cswapRegFn R.wSw R.rMu R.rNu β) R.wTmp = 0 := by
      rw [hcs_ne _ _ (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_tmp R.ht_sigma (by decide))
        (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_tmp R.ht_tau (by decide)), htmp_c1]
    have his2 :
      cswapFn R.wSw R.wSigma R.wTau (cswapRegFn R.wSw R.rMu R.rNu β) R.wIs1b = β R.wIs1b := by
      rw [hcs_ne _ _ (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_is1b R.ht_sigma (by decide))
        (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_is1b R.ht_tau (by decide)), his_c1]
    have hgd2 :
      cswapFn R.wSw R.wSigma R.wTau (cswapRegFn R.wSw R.rMu R.rNu β) R.wGood = β R.wGood := by
      rw [hcs_ne _ _ (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_good R.ht_sigma (by decide))
        (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_good R.ht_tau (by decide)), hgd_c1]
    have hen2 : cswapFn R.wSw R.wSigma R.wTau (cswapRegFn R.wSw R.rMu R.rNu β) R.wEn = 0 := by
      rw [hcs_ne _ _ (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_en R.ht_sigma (by decide))
        (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_en R.ht_tau (by decide)), hen_c1]
    simp only [Function.update_self,
      Function.update_of_ne (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_en R.ht_tmp (by decide)),
      Function.update_of_ne (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_good R.ht_tmp (by decide)),
      hsw2, htmp2, his2, hgd2, hen2, zero_add]
    rcases bit_cases (β R.wGood) with hg | hg <;> rcases bit_cases (β R.wSw) with hs | hs <;>
      rcases bit_cases (β R.wIs1b) with hi | hi <;>
        simp [hg, hs, hi, ZMod.val_one, CharTwo.add_self_eq_zero]
  have h_pre_mu : regNat R.rMu (thcPreFn R β) = idx := by
    by_cases hsw : β R.wSw = 1
    · simp only [idx, hsw, ↓reduceIte]
      unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
      unfold thcPreFn
      have hne_en : R.rMu i ≠ R.wEn :=
        THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_en (by decide)
      have hne_tmp : R.rMu i ≠ R.wTmp :=
        THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_tmp (by decide)
      have hne_sg : R.rMu i ≠ R.wSigma :=
        THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_sigma (by decide)
      have hne_ta : R.rMu i ≠ R.wTau :=
        THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_tau (by decide)
      rw [Function.update_of_ne hne_en, Function.update_of_ne hne_tmp,
        Function.update_of_ne hne_tmp]
      have hcs : ∀ γ, cswapFn R.wSw R.wSigma R.wTau γ (R.rMu i) = γ (R.rMu i) := fun γ ↦ by
        unfold cswapFn;
        split_ifs <;> simp [Function.update_of_ne hne_sg, Function.update_of_ne hne_ta]
      rw [hcs, cswapRegFn_apply_left _ _ _ _ hsw]
    · simp only [idx, hsw, ↓reduceIte]
      unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
      unfold thcPreFn
      have hne_en : R.rMu i ≠ R.wEn :=
        THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_en (by decide)
      have hne_tmp : R.rMu i ≠ R.wTmp :=
        THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_tmp (by decide)
      have hne_sg : R.rMu i ≠ R.wSigma :=
        THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_sigma (by decide)
      have hne_ta : R.rMu i ≠ R.wTau :=
        THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_tau (by decide)
      rw [Function.update_of_ne hne_en, Function.update_of_ne hne_tmp,
        Function.update_of_ne hne_tmp]
      have hcs : ∀ γ, cswapFn R.wSw R.wSigma R.wTau γ (R.rMu i) = γ (R.rMu i) := fun γ ↦ by
        unfold cswapFn;
        split_ifs <;> simp [Function.update_of_ne hne_sg, Function.update_of_ne hne_ta]
      rw [hcs]; unfold cswapRegFn; simp [hsw]
  have h_pre_sp : bitFin2 (thcPreFn R β R.wSigma) = σ := by
    congr 1; unfold thcPreFn
    have hne_en : R.wSigma ≠ R.wEn :=
      THCSelectRegs.ne_of_tag R.tag _ _ R.ht_sigma R.ht_en (by decide)
    have hne_tmp : R.wSigma ≠ R.wTmp :=
      THCSelectRegs.ne_of_tag R.tag _ _ R.ht_sigma R.ht_tmp (by decide)
    rw [Function.update_of_ne hne_en, Function.update_of_ne hne_tmp, Function.update_of_ne hne_tmp]
    have hsw1 : cswapRegFn R.wSw R.rMu R.rNu β R.wSw = β R.wSw :=
      cswapRegFn_apply_outside _ _ _ _ _
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_sw R.ht_mu (by decide))
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_sw R.ht_nu (by decide))
    have hsg1 : cswapRegFn R.wSw R.rMu R.rNu β R.wSigma = β R.wSigma :=
      cswapRegFn_apply_outside _ _ _ _ _
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_mu (by decide))
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_nu (by decide))
    have hta1 : cswapRegFn R.wSw R.rMu R.rNu β R.wTau = β R.wTau :=
      cswapRegFn_apply_outside _ _ _ _ _
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_tau R.ht_mu (by decide))
        (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_tau R.ht_nu (by decide))
    unfold cswapFn
    by_cases hsw : β R.wSw = 1
    · simp [hsw1, hsw,
        Function.update_of_ne (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_sigma R.ht_tau (by decide)),
        hta1]
    · simp [hsw1, hsw, hsg1]
  rw [hloc, h_pre_mu, h_pre_sp]
  have hcond : (if (thcPreFn R β R.wEn).val = 1 then
        orbReflOp N (givensVec beth (if idx < K then angles idx else 0)) σ else 1) =
      (if β R.wGood = 1 ∧ ¬(β R.wSw = 1 ∧ β R.wIs1b = 1) then
        orbReflOp N (givensVec beth (if idx < K then angles idx else 0)) σ else 1) := by
    by_cases hc : β R.wGood = 1 ∧ ¬(β R.wSw = 1 ∧ β R.wIs1b = 1)
    · rw [ite_eq_left (h_pre_en.mpr hc), ite_eq_left hc]
    · rw [ite_eq_right (fun h ↦ hc (h_pre_en.mp h)), ite_eq_right hc]
  rw [hcond]
  refine Finset.sum_congr rfl fun l _ ↦ ?_
  rw [Matrix.mulVec_smul, thcPreUnitary_inv_mulVec_ket, thcPreInvFn_writeReg_sys]

/-- `thcStepDUnitary` preserves EVERY wire outside `R.rSys.image` (including all controls, `wTmp`,
`wEn`, `rScr`, `rCat`)! -/
theorem thcStepDUnitary_preservesOutside {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    PreservesOutside R.rSys.image (thcStepDUnitary R K angles) := by
  by_cases hN : N = 0
  · subst hN
    have heq : thcStepDUnitary R K angles = 1 := by
      unfold thcStepDUnitary
      have horb1 : orbReflSelectUnitary (beth := beth) R.rSys R.rMu R.wSigma R.wEn
          (THCSelectRegs.disj_of_tag R.tag _ _ R.ht_sys R.ht_mu (by decide))
          (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_sys (by decide))
          (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_en R.ht_sys (by decide))
          (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_mu (by decide))
          (THCSelectRegs.not_mem_of_tag R.tag _ _ R.ht_en R.ht_mu (by decide))
          (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_sigma R.ht_en (by decide)) K angles = 1 := by
        apply unitary_ext_ket; intro β
        simp only [Submonoid.coe_one, Matrix.one_mulVec]
        unfold orbReflSelectUnitary; simp
      dsimp only
      rw [horb1, mul_one, inv_mul_cancel]
    rw [heq]; exact PreservesOutside.one _
  · intro q hq o
    apply matrix_ext_ket; intro β
    have hnot_s : q ∉ Set.range R.rSys.wires :=
      fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
    have hD_act : ∀ γ : BitAssignment n,
        (thcStepDUnitary R K angles).1 *ᵥ ket γ =
          ∑ l : Fin (2 ^ (2 * N)),
            (if (thcPreFn R γ R.wEn).val = 1 then
              orbReflOp N (givensVec beth (if regNat R.rMu (thcPreFn R γ) <
                K then angles (regNat R.rMu (thcPreFn R γ)) else 0))
                (bitFin2 (thcPreFn R γ R.wSigma))
            else 1) l (localIdx R.rSys (thcPreFn R γ)) • ket (writeReg γ R.rSys (basisBits (2 *
              N) l)) := fun γ ↦ by
      unfold thcStepDUnitary
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, thcPreUnitary_mulVec_ket,
        orbReflSelectUnitary_mulVec_ket (Nat.pos_of_ne_zero hN), embedMatrix_mulVec_ket,
          Matrix.mulVec_sum]
      refine Finset.sum_congr rfl fun l _ ↦ ?_
      rw [Matrix.mulVec_smul, thcPreUnitary_inv_mulVec_ket, thcPreInvFn_writeReg_sys]
    simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton]
    by_cases ho : o = bitFin2 (β q)
    · rw [ite_eq_left ho, hD_act β, Matrix.mulVec_sum]
      refine Finset.sum_congr rfl fun l _ ↦ ?_
      rw [Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton,
        writeReg_apply_of_not_mem _ _ _ _ hnot_s, ite_eq_left ho]
    · rw [ite_eq_right ho, Matrix.mulVec_zero, hD_act β, Matrix.mulVec_sum]
      symm; refine Finset.sum_eq_zero fun l _ ↦ ?_
      rw [Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton,
        writeReg_apply_of_not_mem _ _ _ _ hnot_s, ite_eq_right ho, smul_zero]

theorem thcSelectUnitary_preservesOutside {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    PreservesOutside (R.rSys.image ∪ {R.wSw}) (thcSelectUnitary R K angles) := by
  unfold thcSelectUnitary
  exact ((thcStepDUnitary_preservesOutside R K angles).mono Finset.subset_union_left).mul
    (((mSwCirc_preservesOutside R.wGood R.wSgn R.wSw _ _).mono Finset.subset_union_right).mul
      ((thcStepDUnitary_preservesOutside R K angles).mono Finset.subset_union_left))

set_option maxHeartbeats 800000 in
-- Large 5-stage CleanCatSim composition and register-disjointness unfolding.
open THCSelectRegs in
/-- Clean catalytic simulation of `thcSelectStepD`. -/
theorem cleanCatSim_thcSelectStepD [DecidableEq Var] (v : Var) {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    CleanCatSim v R.rScrFull R.rCat R.wSel (thcStepDUnitary R K angles)
      (thcSelectStepD v R K angles) := by
  -- Step 1: orbReflSelectDyn on rScrOrb
  have horb_cc := cleanCatSim_orbReflSelectDyn v R.hb R.hsplit R.rSys R.rMu R.wSigma R.wEn R.rCat
    R.rAngAll R.rOh R.rAncs R.rCarry R.wMsb
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_sys (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_sys (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_cat (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_ang (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_ancs (by decide))
    (disj_of_tag R.tag _ _ R.ht_sys R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_sys (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_mu (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_mu (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_cat (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_ang (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_ancs (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_mu (by decide))
    (ne_of_tag R.tag _ _ R.ht_sigma R.ht_en (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_cat (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_ang (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_oh (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_ancs (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_carry (by decide))
    (ne_of_tag R.tag _ _ R.ht_sigma R.ht_msb (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_cat (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_ang (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_oh (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_ancs (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_carry (by decide))
    (ne_of_tag R.tag _ _ R.ht_en R.ht_msb (by decide))
    (disj_of_tag R.tag _ _ R.ht_cat R.ht_ang (by decide))
    (disj_of_tag R.tag _ _ R.ht_cat R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_cat R.ht_ancs (by decide))
    (disj_of_tag R.tag _ _ R.ht_cat R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_cat (by decide))
    (disj_of_tag R.tag _ _ R.ht_ang R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_ang R.ht_ancs (by decide))
    (disj_of_tag R.tag _ _ R.ht_ang R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_ang (by decide))
    R.hoh_anc
    (disj_of_tag R.tag _ _ R.ht_oh R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_oh (by decide))
    (disj_of_tag R.tag _ _ R.ht_ancs R.ht_carry (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_ancs (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_carry (by decide))
    R.hb_pos K angles
  set U_orb := orbReflSelectUnitary (beth := beth) R.rSys R.rMu R.wSigma R.wEn _ _ _ _ _ _ K angles
  have horb_pres : PreservesOutside R.rSys.image U_orb := by
    by_cases hN : N = 0
    · subst hN
      have h1 : U_orb = 1 :=
        by apply unitary_ext_ket; intro β; unfold U_orb orbReflSelectUnitary; simp
      rw [h1]; exact PreservesOutside.one _
    · intro q hq o; apply matrix_ext_ket; intro β
      have hnot : q ∉ Set.range R.rSys.wires :=
        fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
      simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton]
      by_cases ho : o = bitFin2 (β q)
      · rw [ite_eq_left ho, orbReflSelectUnitary_mulVec_ket (Nat.pos_of_ne_zero hN),
          embedMatrix_mulVec_ket, Matrix.mulVec_sum]
        refine Finset.sum_congr rfl fun l _ ↦ ?_
        rw [Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton,
          writeReg_apply_of_not_mem _ _ _ _ hnot, ite_eq_left ho]
      · rw [ite_eq_right ho, Matrix.mulVec_zero,
          orbReflSelectUnitary_mulVec_ket (Nat.pos_of_ne_zero hN),
          embedMatrix_mulVec_ket, Matrix.mulVec_sum]
        symm; refine Finset.sum_eq_zero fun l _ ↦ ?_
        rw [Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton,
          writeReg_apply_of_not_mem _ _ _ _ hnot, ite_eq_right ho, smul_zero]
  -- Helper: wires with tag ≠ 0, 9, < 12 are outside W_orb = rSys ∪ rCat ∪ rScrOrb!
  have hnot_Worb : ∀ w : Wire n, R.tag w ≠ 0 → R.tag w ≠ 9 → R.tag w < 12 →
      w ∉ R.rSys.image ∪ R.rCat.image ∪ R.rScrOrb.image := by
    intro w h0 h9 h12 hm
    simp only [Finset.mem_union] at hm
    rcases hm with (h | h) | h
    · rw [QRegister.mem_image] at h; rcases h with ⟨i, hi⟩; have := congrArg R.tag hi;
      rw [R.ht_sys] at this; exact h0 this.symm
    · rw [QRegister.mem_image] at h; rcases h with ⟨i, hi⟩; have := congrArg R.tag hi;
      rw [R.ht_cat] at this; exact h9 this.symm
    · rw [QRegister.mem_image] at h; rcases h with ⟨i, hi⟩; have := congrArg R.tag hi;
      have := R.ht_scrOrb_ge i; omega
  have hnot_scrOrb : ∀ w : Wire n, R.tag w < 12 → w ∉ R.rScrOrb.image := fun w h12 hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; have := congrArg R.tag hi;
    have := R.ht_scrOrb_ge i; omega
  -- Step 2: tempAnd_bracket on wEn = wGood ∧ wTmp
  have hen_cc := horb_cc.tempAnd_bracket v R.wGood R.wTmp R.wEn R.rScrOrb R.rCat _
    (ne_of_tag R.tag _ _ R.ht_good R.ht_tmp (by decide))
    (ne_of_tag R.tag _ _ R.ht_good R.ht_en (by decide))
    (ne_of_tag R.tag _ _ R.ht_tmp R.ht_en (by decide))
    R.hen_orb
    (hnot_scrOrb R.wGood (by rw [R.ht_good]; omega))
    (hnot_scrOrb R.wTmp (by rw [R.ht_tmp]; omega))
    (not_mem_of_tag R.tag _ _ R.ht_good R.ht_cat (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_cat (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_en R.ht_cat (by decide))
    (hnot_Worb R.wGood (by rw [R.ht_good]; decide) (by rw [R.ht_good]; decide)
      (by rw [R.ht_good]; omega))
    (hnot_Worb R.wTmp (by rw [R.ht_tmp]; decide) (by rw [R.ht_tmp]; decide)
      (by rw [R.ht_tmp]; omega))
    (hnot_Worb R.wEn (by rw [R.ht_en]; decide) (by rw [R.ht_en]; decide) (by rw [R.ht_en]; omega))
    (horb_pres.comm_conj_toff R.wGood R.wTmp R.wEn _ _ _
      (not_mem_of_tag R.tag _ _ R.ht_good R.ht_sys (by decide))
      (not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_sys (by decide))
      (not_mem_of_tag R.tag _ _ R.ht_en R.ht_sys (by decide)))
  -- Step 3: X wTmp around Step 2 on rScrEn
  have hgt : R.wGood ≠ R.wTmp := ne_of_tag R.tag _ _ R.ht_good R.ht_tmp (by decide)
  have hge : R.wGood ≠ R.wEn := ne_of_tag R.tag _ _ R.ht_good R.ht_en (by decide)
  have hte : R.wTmp ≠ R.wEn := ne_of_tag R.tag _ _ R.ht_tmp R.ht_en (by decide)
  have hsi : R.wSw ≠ R.wIs1b := ne_of_tag R.tag _ _ R.ht_sw R.ht_is1b (by decide)
  have hst : R.wSw ≠ R.wTmp := ne_of_tag R.tag _ _ R.ht_sw R.ht_tmp (by decide)
  have hit : R.wIs1b ≠ R.wTmp := ne_of_tag R.tag _ _ R.ht_is1b R.ht_tmp (by decide)
  have hssg : R.wSw ≠ R.wSigma := ne_of_tag R.tag _ _ R.ht_sw R.ht_sigma (by decide)
  have hsta : R.wSw ≠ R.wTau := ne_of_tag R.tag _ _ R.ht_sw R.ht_tau (by decide)
  have hsgta : R.wSigma ≠ R.wTau := ne_of_tag R.tag _ _ R.ht_sigma R.ht_tau (by decide)
  have hswm : R.wSw ≠ R.wMsb := ne_of_tag R.tag _ _ R.ht_sw R.ht_msb (by decide)
  have hsgm : R.wSigma ≠ R.wMsb := ne_of_tag R.tag _ _ R.ht_sigma R.ht_msb (by decide)
  have htam : R.wTau ≠ R.wMsb := ne_of_tag R.tag _ _ R.ht_tau R.ht_msb (by decide)
  have hswmu : R.wSw ∉ R.rMu.image := not_mem_of_tag R.tag _ _ R.ht_sw R.ht_mu (by decide)
  have hswnu : R.wSw ∉ R.rNu.image := not_mem_of_tag R.tag _ _ R.ht_sw R.ht_nu (by decide)
  have hmunu : R.rMu.DisjointWires R.rNu := disj_of_tag R.tag _ _ R.ht_mu R.ht_nu (by decide)
  have hmsmu : R.wMsb ∉ R.rMu.image := not_mem_of_tag R.tag _ _ R.ht_msb R.ht_mu (by decide)
  have hmsnu : R.wMsb ∉ R.rNu.image := not_mem_of_tag R.tag _ _ R.ht_msb R.ht_nu (by decide)
  let U_t2 := (Circuit.TOFF R.wGood R.wTmp R.wEn hgt hge hte).eval
  let U_t1 := (Circuit.TOFF R.wSw R.wIs1b R.wTmp hsi hst hit).eval
  have hx_cc :
    CleanCatSim v R.rScrEn R.rCat (R.rSys.image ∪ R.rCat.image ∪ R.rScrOrb.image ∪ {R.wEn} ∪
    {R.wTmp})
      (Circuit.X R.wTmp).eval (.circuit (Circuit.X R.wTmp)) :=
    CleanCatSim.of_circuit_disjoint v R.rScrEn R.rCat _ (Circuit.X R.wTmp)
      (Finset.disjoint_left.mpr fun q hq hm ↦ by
        simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
        rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
        have h1 := congrArg R.tag hi; have h2 := R.ht_scrEn_ge i; rw [R.ht_tmp] at h1; omega)
      (fun q hq ↦ by
        simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
        exact not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_cat (by decide))
      (by simp only [Circuit.X, Circuit.support_single]; exact Finset.subset_union_right)
  have hscrEn_cat : R.rScrEn.DisjointWires R.rCat := by
    rw [QRegister.disjoint_iff]; intro i j heq
    have h1 := congrArg R.tag heq; have h2 := R.ht_scrEn_ge i; rw [R.ht_cat] at h1; omega
  have hmid_x := hx_cc.seq hscrEn_cat ((hen_cc.mono Finset.subset_union_left).seq hscrEn_cat hx_cc)
  -- Step 4: tempAnd_bracket on wTmp = wSw ∧ wIs1b -> rScrFull!
  have hnot_scrEn : ∀ w : Wire n, R.tag w < 11 → w ∉ R.rScrEn.image := fun w h11 hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; have h1 := congrArg R.tag hi;
    have h2 := R.ht_scrEn_ge i; omega
  have hmid_x_clean :
      CleanCatSim v R.rScrEn R.rCat (R.rSys.image ∪ R.rCat.image ∪ R.rScrOrb.image ∪ {R.wEn})
        ((Circuit.X R.wTmp).eval * (U_t2 * U_orb * U_t2) * (Circuit.X R.wTmp).eval)
        (.seq (.circuit (Circuit.X R.wTmp))
          (.seq (.seq (DynamicCircuit.andCompute R.wGood R.wTmp R.wEn hge hte)
              (.seq (orbReflSelectDyn v R.hsplit R.rSys R.rMu R.wSigma R.wEn R.rCatTop
                R.rAngAll R.rOh R.rAncs R.rCarry R.wMsb
                (disj_of_tag R.tag _ _ R.ht_sys R.ht_mu (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_sys (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_en R.ht_sys (by decide))
                (disj_of_tag R.tag _ _ R.ht_sys R.ht_catTop (by decide))
                (disj_of_tag R.tag _ _ R.ht_sys R.ht_ang (by decide))
                (disj_of_tag R.tag _ _ R.ht_sys R.ht_oh (by decide))
                (disj_of_tag R.tag _ _ R.ht_sys R.ht_ancs (by decide))
                (disj_of_tag R.tag _ _ R.ht_sys R.ht_carry (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_sys (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_mu (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_en R.ht_mu (by decide))
                (disj_of_tag R.tag _ _ R.ht_mu R.ht_catTop (by decide))
                (disj_of_tag R.tag _ _ R.ht_mu R.ht_ang (by decide))
                (disj_of_tag R.tag _ _ R.ht_mu R.ht_oh (by decide))
                (disj_of_tag R.tag _ _ R.ht_mu R.ht_ancs (by decide))
                (disj_of_tag R.tag _ _ R.ht_mu R.ht_carry (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_mu (by decide))
                (ne_of_tag R.tag _ _ R.ht_sigma R.ht_en (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_catTop (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_ang (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_oh (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_ancs (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_carry (by decide))
                (ne_of_tag R.tag _ _ R.ht_sigma R.ht_msb (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_en R.ht_catTop (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_en R.ht_ang (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_en R.ht_oh (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_en R.ht_ancs (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_en R.ht_carry (by decide))
                (ne_of_tag R.tag _ _ R.ht_en R.ht_msb (by decide))
                (disj_of_tag R.tag _ _ R.ht_catTop R.ht_ang (by decide))
                (disj_of_tag R.tag _ _ R.ht_catTop R.ht_oh (by decide))
                (disj_of_tag R.tag _ _ R.ht_catTop R.ht_ancs (by decide))
                (disj_of_tag R.tag _ _ R.ht_catTop R.ht_carry (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_catTop (by decide))
                (disj_of_tag R.tag _ _ R.ht_ang R.ht_oh (by decide))
                (disj_of_tag R.tag _ _ R.ht_ang R.ht_ancs (by decide))
                (disj_of_tag R.tag _ _ R.ht_ang R.ht_carry (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_ang (by decide))
                R.hoh_anc
                (disj_of_tag R.tag _ _ R.ht_oh R.ht_carry (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_oh (by decide))
                (disj_of_tag R.tag _ _ R.ht_ancs R.ht_carry (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_ancs (by decide))
                (not_mem_of_tag R.tag _ _ R.ht_msb R.ht_carry (by decide))
                K angles)
                (DynamicCircuit.andUncompute v R.wGood R.wTmp R.wEn hgt)))
            (.circuit (Circuit.X R.wTmp)))) := by
    rcases hmid_x with ⟨hc1, hc2, U_fx, hsim_fx, hpres_fx, hcat_fx⟩
    rcases hen_cc with ⟨_, _, U_fe, hsim_fe, hpres_fe, hcat_fe⟩
    have hX_pres : PreservesOutside (R.rSys.image ∪ R.rCat.image ∪ R.rScrOrb.image ∪ {R.wEn})
        ((Circuit.X R.wTmp).eval * U_fe * (Circuit.X R.wTmp).eval) := by
      intro q hq o
      by_cases hqt : q = R.wTmp
      · subst hqt
        have hfe_t := hpres_fe R.wTmp (fun hm ↦ by
          rcases Finset.mem_union.mp hm with h1 | h2
          · exact hnot_Worb R.wTmp (by rw [R.ht_tmp]; decide) (by rw [R.ht_tmp]; decide)
              (by rw [R.ht_tmp]; omega) h1
          · exact hte (Finset.mem_singleton.mp h2))
        let o' : Fin 2 := ⟨1 - o.val, by omega⟩
        have hX_P :
          (Circuit.X R.wTmp).eval.1 * (QRegister.singleton R.wTmp).basisOutcomeProjector o =
            (QRegister.singleton R.wTmp).basisOutcomeProjector o' * (Circuit.X R.wTmp).eval.1 := by
          apply matrix_ext_ket; intro β
          rcases bit_cases (β R.wTmp) with h0 | h0 <;> fin_cases o <;>
            simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, h0, o',
              bitFin2, ZMod.val_zero, ZMod.val_one, Fin.zero_eta, Fin.mk_one, Nat.sub_zero,
                Nat.sub_self, ↓reduceIte, zero_ne_one, one_ne_zero,
              Matrix.mulVec_zero, ket_X, Function.update_self, zero_add, CharTwo.add_self_eq_zero]
        have hX_P' :
          (Circuit.X R.wTmp).eval.1 * (QRegister.singleton R.wTmp).basisOutcomeProjector o' =
            (QRegister.singleton R.wTmp).basisOutcomeProjector o * (Circuit.X R.wTmp).eval.1 := by
          apply matrix_ext_ket; intro β
          rcases bit_cases (β R.wTmp) with h0 | h0 <;> fin_cases o <;>
            simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, h0, o',
              bitFin2, ZMod.val_zero, ZMod.val_one, Fin.zero_eta, Fin.mk_one, Nat.sub_zero,
                Nat.sub_self, ↓reduceIte, zero_ne_one, one_ne_zero,
              Matrix.mulVec_zero, ket_X, Function.update_self, zero_add, CharTwo.add_self_eq_zero]
        simp only [Submonoid.coe_mul, Matrix.mul_assoc]
        rw [hX_P, ← Matrix.mul_assoc U_fe.1, hfe_t o', Matrix.mul_assoc,
          ← Matrix.mul_assoc (Circuit.X R.wTmp).eval.1,
          hX_P', Matrix.mul_assoc]
      · have hX_q := (PreservesOutside.of_circuit (Circuit.X R.wTmp)) q (by simp [Circuit.X, hqt]) o
        have hfe_q := hpres_fe q hq o
        simp only [Submonoid.coe_mul, Matrix.mul_assoc]
        rw [hX_q, ← Matrix.mul_assoc U_fe.1, hfe_q, Matrix.mul_assoc,
          ← Matrix.mul_assoc (Circuit.X R.wTmp).eval.1,
          hX_q, Matrix.mul_assoc]
    have hx_sim : CleanSim v R.rScrEn (Circuit.X R.wTmp).eval (.circuit (Circuit.X R.wTmp)) :=
      CleanSim.of_circuit_disjoint v R.rScrEn (Circuit.X R.wTmp)
        (Finset.disjoint_left.mpr fun q hq hm ↦ by
          simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
          exact hnot_scrEn R.wTmp (by rw [R.ht_tmp]; omega) hm)
    have hsim_xfe := hx_sim.seq (hsim_fe.seq hx_sim)
    have hX_comm_V : ∀ V : Unitary (2 ^ b_cat),
        (Circuit.X R.wTmp).eval.1 * (R.rCat.embedUnitary V).1 = (R.rCat.embedUnitary V).1 *
          (Circuit.X R.wTmp).eval.1 := fun V ↦ by
      rw [QRegister.embedUnitary_val]
      exact circuit_comm_embedMatrix R.rCat (Circuit.X R.wTmp)
        (fun q hq ↦ by
          simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
          exact not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_cat (by decide)) V.1
    have hX_comm_Prc :
      (Circuit.X R.wTmp).eval.1 * (R.rScrEn.basisOutcomeProjector 0 *
      R.rCat.basisOutcomeProjector 0) =
        (R.rScrEn.basisOutcomeProjector 0 * R.rCat.basisOutcomeProjector 0) *
          (Circuit.X R.wTmp).eval.1 := by
      have h1 : (Circuit.X R.wTmp).eval.1 * R.rScrEn.basisOutcomeProjector 0 =
          R.rScrEn.basisOutcomeProjector 0 * (Circuit.X R.wTmp).eval.1 :=
        circuit_comm_projector_of_disjoint _ R.rScrEn (Finset.disjoint_left.mpr fun q hq hm ↦ by
          simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
          exact hnot_scrEn R.wTmp (by rw [R.ht_tmp]; omega) hm)
      have h2 : (Circuit.X R.wTmp).eval.1 * R.rCat.basisOutcomeProjector 0 =
          R.rCat.basisOutcomeProjector 0 * (Circuit.X R.wTmp).eval.1 :=
        circuit_comm_projector_of_disjoint _ R.rCat (Finset.disjoint_left.mpr fun q hq hm ↦ by
          simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
          exact not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_cat (by decide) hm)
      rw [← Matrix.mul_assoc, h1, Matrix.mul_assoc, h2, ← Matrix.mul_assoc]
    refine ⟨hc1, hc2, (Circuit.X R.wTmp).eval * U_fe * (Circuit.X R.wTmp).eval, ?_, hX_pres,
      fun V hV ↦ ?_⟩
    · simpa [mul_assoc, THCSelectRegs.rCatTop] using hsim_xfe
    · set Prc := R.rScrEn.basisOutcomeProjector 0 * R.rCat.basisOutcomeProjector 0
      calc ((Circuit.X R.wTmp).eval * U_fe * (Circuit.X R.wTmp).eval).1 *
        (R.rCat.embedUnitary V).1 * Prc
          = (Circuit.X R.wTmp).eval.1 * U_fe.1 * ((Circuit.X R.wTmp).eval.1 *
            (R.rCat.embedUnitary V).1) * Prc := by
              simp only [Submonoid.coe_mul, Matrix.mul_assoc]
        _ = (Circuit.X R.wTmp).eval.1 * U_fe.1 * (R.rCat.embedUnitary V).1 *
          ((Circuit.X R.wTmp).eval.1 * Prc) := by
              rw [hX_comm_V]; simp only [Matrix.mul_assoc]
        _ = (Circuit.X R.wTmp).eval.1 * (U_fe.1 * (R.rCat.embedUnitary V).1 * Prc) *
          (Circuit.X R.wTmp).eval.1 := by
              rw [hX_comm_Prc]; simp only [Matrix.mul_assoc]
        _ = (Circuit.X R.wTmp).eval.1 * ((R.rCat.embedUnitary V).1 * (U_t2 * U_orb * U_t2).1 *
          Prc) *
              (Circuit.X R.wTmp).eval.1 := by
              dsimp only [Prc, THCSelectRegs.rScrEn]
              rw [hcat_fe V hV]
        _ = (R.rCat.embedUnitary V).1 * ((Circuit.X R.wTmp).eval * (U_t2 * U_orb * U_t2) *
              (Circuit.X R.wTmp).eval).1 * Prc := by
              simp only [Submonoid.coe_mul, Matrix.mul_assoc]
              rw [← Matrix.mul_assoc (Circuit.X R.wTmp).eval.1 (R.rCat.embedUnitary V).1, hX_comm_V]
              simp only [Matrix.mul_assoc, ← hX_comm_Prc]
  -- Now apply tempAnd_bracket on wTmp = wSw ∧ wIs1b!
  have hU_x_pres : PreservesOutside (R.rSys.image ∪ {R.wEn})
      ((Circuit.X R.wTmp).eval * (U_t2 * U_orb * U_t2) * (Circuit.X R.wTmp).eval) := by
    intro q hq o
    have hq_sys : q ∉ R.rSys.image := fun h ↦ hq (Finset.mem_union_left _ h)
    have hq_en : q ≠ R.wEn := fun h ↦ hq (Finset.mem_union_right _ (by simp [h]))
    have hfe_q : ∀ o', (U_t2 * U_orb * U_t2).1 * (QRegister.singleton q).basisOutcomeProjector o' =
        (QRegister.singleton q).basisOutcomeProjector o' * (U_t2 * U_orb * U_t2).1 := fun o' ↦ by
      have hT := (PreservesOutside.of_toff R.wGood R.wTmp R.wEn hgt hge hte) q (by simp [hq_en]) o'
      have hO := horb_pres q hq_sys o'
      simp only [Submonoid.coe_mul, Matrix.mul_assoc, U_t2]
      rw [hT, ← Matrix.mul_assoc U_orb.1, hO, Matrix.mul_assoc,
        ← Matrix.mul_assoc (Circuit.TOFF _ _ _ _ _ _).eval.1,
        hT, Matrix.mul_assoc]
    by_cases hqt : q = R.wTmp
    · subst hqt
      let o' : Fin 2 := ⟨1 - o.val, by omega⟩
      have hX_P : (Circuit.X R.wTmp).eval.1 * (QRegister.singleton R.wTmp).basisOutcomeProjector o =
          (QRegister.singleton R.wTmp).basisOutcomeProjector o' * (Circuit.X R.wTmp).eval.1 := by
        apply matrix_ext_ket; intro β
        rcases bit_cases (β R.wTmp) with h0 | h0 <;> fin_cases o <;>
          simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, h0, o',
            bitFin2, ZMod.val_zero, ZMod.val_one, Fin.zero_eta, Fin.mk_one, Nat.sub_zero,
              Nat.sub_self, ↓reduceIte, zero_ne_one, one_ne_zero,
            Matrix.mulVec_zero, ket_X, Function.update_self, zero_add, CharTwo.add_self_eq_zero]
      have hX_P' :
        (Circuit.X R.wTmp).eval.1 * (QRegister.singleton R.wTmp).basisOutcomeProjector o' =
          (QRegister.singleton R.wTmp).basisOutcomeProjector o * (Circuit.X R.wTmp).eval.1 := by
        apply matrix_ext_ket; intro β
        rcases bit_cases (β R.wTmp) with h0 | h0 <;> fin_cases o <;>
          simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, h0, o',
            bitFin2, ZMod.val_zero, ZMod.val_one, Fin.zero_eta, Fin.mk_one, Nat.sub_zero,
              Nat.sub_self, ↓reduceIte, zero_ne_one, one_ne_zero,
            Matrix.mulVec_zero, ket_X, Function.update_self, zero_add, CharTwo.add_self_eq_zero]
      set Xm := (Circuit.X R.wTmp).eval.1
      set Mm := (U_t2 * U_orb * U_t2).1
      set Po := (QRegister.singleton R.wTmp).basisOutcomeProjector o
      set Po' := (QRegister.singleton R.wTmp).basisOutcomeProjector o'
      calc (Xm * Mm * Xm) * Po = Xm * Mm * (Xm * Po) := by simp only [Matrix.mul_assoc]
        _ = Xm * (Mm * Po') * Xm := by rw [hX_P]; simp only [Matrix.mul_assoc]
        _ = (Xm * Po') * Mm * Xm := by rw [hfe_q o']; simp only [Matrix.mul_assoc, Po']
        _ = Po * (Xm * Mm * Xm) := by rw [hX_P']; simp only [Matrix.mul_assoc]
    · have hX_q := (PreservesOutside.of_circuit (Circuit.X R.wTmp)) q (by simp [Circuit.X, hqt]) o
      set Xm := (Circuit.X R.wTmp).eval.1
      set Mm := (U_t2 * U_orb * U_t2).1
      set Po := (QRegister.singleton q).basisOutcomeProjector o
      calc (Xm * Mm * Xm) * Po = Xm * Mm * (Xm * Po) := by simp only [Matrix.mul_assoc]
        _ = Xm * (Mm * Po) * Xm := by rw [hX_q]; simp only [Matrix.mul_assoc]
        _ = (Xm * Po) * Mm * Xm := by rw [hfe_q o]; simp only [Matrix.mul_assoc, Po]
        _ = Po * (Xm * Mm * Xm) := by rw [hX_q]; simp only [Matrix.mul_assoc]
  have htmp_cc := hmid_x_clean.tempAnd_bracket v R.wSw R.wIs1b R.wTmp R.rScrEn R.rCat _
    hsi hst hit R.htmp_en
    (hnot_scrEn R.wSw (by rw [R.ht_sw]; omega))
    (hnot_scrEn R.wIs1b (by rw [R.ht_is1b]; omega))
    (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_cat (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_is1b R.ht_cat (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_cat (by decide))
    (fun hm ↦ by
      rcases Finset.mem_union.mp hm with h1 | h2
      · exact hnot_Worb R.wSw (by rw [R.ht_sw]; decide) (by rw [R.ht_sw]; decide)
          (by rw [R.ht_sw]; omega) h1
      · exact ne_of_tag R.tag _ _ R.ht_sw R.ht_en (by decide)
          (Finset.mem_singleton.mp h2))
    (fun hm ↦ by
      rcases Finset.mem_union.mp hm with h1 | h2
      · exact hnot_Worb R.wIs1b (by rw [R.ht_is1b]; decide) (by rw [R.ht_is1b]; decide)
          (by rw [R.ht_is1b]; omega) h1
      · exact ne_of_tag R.tag _ _ R.ht_is1b R.ht_en (by decide)
          (Finset.mem_singleton.mp h2))
    (fun hm ↦ by
      rcases Finset.mem_union.mp hm with h1 | h2
      · exact hnot_Worb R.wTmp (by rw [R.ht_tmp]; decide) (by rw [R.ht_tmp]; decide)
          (by rw [R.ht_tmp]; omega) h1
      · exact hte (Finset.mem_singleton.mp h2))
    (hU_x_pres.comm_conj_toff R.wSw R.wIs1b R.wTmp hsi hst hit
      (fun hm ↦ by
        rcases Finset.mem_union.mp hm with h1 | h2
        · exact not_mem_of_tag R.tag _ _ R.ht_sw R.ht_sys (by decide) h1
        · exact ne_of_tag R.tag _ _ R.ht_sw R.ht_en (by decide)
            (Finset.mem_singleton.mp h2))
      (fun hm ↦ by
        rcases Finset.mem_union.mp hm with h1 | h2
        · exact not_mem_of_tag R.tag _ _ R.ht_is1b R.ht_sys (by decide) h1
        · exact ne_of_tag R.tag _ _ R.ht_is1b R.ht_en (by decide)
            (Finset.mem_singleton.mp h2))
      (fun hm ↦ by
        rcases Finset.mem_union.mp hm with h1 | h2
        · exact not_mem_of_tag R.tag _ _ R.ht_tmp R.ht_sys (by decide) h1
        · exact hte (Finset.mem_singleton.mp h2)))
  -- Step 5: conjugate `htmp_cc` by `cswap (wSw, wSigma, wTau)` and `cswapReg (wSw, rMu, rNu)`
  -- preserving `W_step`!
  let W_step : Finset (Wire n) := R.rSys.image ∪ R.rCat.image ∪ R.rScrFull.image
  have hnot_Wstep : ∀ w : Wire n, R.tag w ≠ 0 → R.tag w ≠ 9 → R.tag w < 10 → w ∉ W_step :=
    fun w h0 h9 h10 hm ↦ by
    simp only [W_step, Finset.mem_union] at hm
    rcases hm with (hm | hm) | hm
    · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
      have := congrArg R.tag hi; rw [R.ht_sys] at this; exact h0 this.symm
    · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
      have := congrArg R.tag hi; rw [R.ht_cat] at this; exact h9 this.symm
    · exact R.not_mem_scrFull_of_lt w h10 hm
  have hW_sub : R.rSys.image ∪ R.rCat.image ∪ R.rScrOrb.image ∪ {R.wEn} ∪ {R.wTmp} ⊆ W_step :=
    fun q hq ↦ by
    simp only [Finset.mem_union, Finset.mem_singleton] at hq
    simp only [W_step, Finset.mem_union]
    rcases hq with (((h | h) | h) | rfl) | rfl
    · exact Or.inl (Or.inl h)
    · exact Or.inl (Or.inr h)
    · exact Or.inr (by
        rw [QRegister.mem_image] at h ⊢; rcases h with ⟨i, rfl⟩
        exact ⟨Fin.natAdd _ (Fin.natAdd _ i), by simp [rScrFull, rScrEn,
          QRegister.concat_apply_right]⟩)
    · exact Or.inr (by
        rw [QRegister.mem_image]
        exact ⟨Fin.natAdd _ (Fin.castAdd _ 0), by simp [rScrFull, rScrEn,
          QRegister.concat_apply_right, QRegister.concat_apply_left]⟩)
    · exact Or.inr (by
        rw [QRegister.mem_image]
        exact ⟨Fin.castAdd _ 0, by simp [rScrFull, QRegister.concat_apply_left]⟩)
  have hmsb_in_scr : (QRegister.singleton R.wMsb).image ⊆ R.rScrFull.image := fun q hm ↦ by
    simp only [QRegister.image_singleton, Finset.mem_singleton] at hm; subst hm
    rw [QRegister.mem_image]
    exact ⟨Fin.natAdd _ (Fin.natAdd _ (Fin.natAdd _ (Fin.natAdd _ (Fin.natAdd _ 0)))), by
      simp [rScrFull, rScrEn, rScrOrb, rRestOrb, rExtra, QRegister.concat_apply_right]⟩
  have hsp_cc := (htmp_cc.mono hW_sub).conj_cswap v R.wSw R.wSigma R.wTau R.wMsb
    hssg hsta hsgta hswm hsgm htam hmsb_in_scr
    (R.not_mem_scrFull_of_lt R.wSigma (by rw [R.ht_sigma]; omega))
    (R.not_mem_scrFull_of_lt R.wTau (by rw [R.ht_tau]; omega))
    (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_cat (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_sigma R.ht_cat (by decide))
    (not_mem_of_tag R.tag _ _ R.ht_tau R.ht_cat (by decide))
    (hnot_Wstep R.wSw (by rw [R.ht_sw]; decide) (by rw [R.ht_sw]; decide) (by rw [R.ht_sw]; omega))
    (hnot_Wstep R.wSigma (by rw [R.ht_sigma]; decide) (by rw [R.ht_sigma]; decide)
      (by rw [R.ht_sigma]; omega))
    (hnot_Wstep R.wTau (by rw [R.ht_tau]; decide) (by rw [R.ht_tau]; decide)
      (by rw [R.ht_tau]; omega))
  have hD_step := hsp_cc.conj_cswapReg v R.wSw R.rMu R.rNu R.wMsb
    hswmu hswnu hmunu hswm hmsmu hmsnu hmsb_in_scr
    (R.disj_scrFull_of_lt R.rMu (fun i ↦ by rw [R.ht_mu]; omega))
    (R.disj_scrFull_of_lt R.rNu (fun i ↦ by rw [R.ht_nu]; omega))
    (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_cat (by decide))
    (disj_of_tag R.tag _ _ R.ht_mu R.ht_cat (by decide))
    (disj_of_tag R.tag _ _ R.ht_nu R.ht_cat (by decide))
    (hnot_Wstep R.wSw (by rw [R.ht_sw]; decide) (by rw [R.ht_sw]; decide) (by rw [R.ht_sw]; omega))
    (Finset.disjoint_left.mpr fun q hq hm ↦ by
      rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      exact hnot_Wstep (R.rMu i) (by rw [R.ht_mu]; decide) (by rw [R.ht_mu]; decide)
        (by rw [R.ht_mu]; omega) hm)
    (Finset.disjoint_left.mpr fun q hq hm ↦ by
      rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      exact hnot_Wstep (R.rNu i) (by rw [R.ht_nu]; decide) (by rw [R.ht_nu]; decide)
        (by rw [R.ht_nu]; omega) hm)
  have hD_cc : CleanCatSim v R.rScrFull R.rCat R.wSel _ _ :=
    hD_step.mono (W₂ := R.wSel) (fun q hq ↦ by
      simp only [W_step, wSel, Finset.mem_union] at hq ⊢; tauto)
  -- Match unitary & program syntactically with `thcStepDUnitary` & `thcSelectStepD`!
  have hU_eq : thcStepDUnitary R K angles =
      cswapRegUnitary R.wSw R.rMu R.rNu hswmu hswnu hmunu *
        (involUnitary (cswapFn R.wSw R.wSigma R.wTau)
            (cswapFn_invol R.wSw R.wSigma R.wTau hssg hsta hsgta) *
          (U_t1 * ((Circuit.X R.wTmp).eval * (U_t2 * U_orb * U_t2) * (Circuit.X R.wTmp).eval) *
            U_t1) *
          involUnitary (cswapFn R.wSw R.wSigma R.wTau)
            (cswapFn_invol R.wSw R.wSigma R.wTau hssg hsta hsgta)) *
        cswapRegUnitary R.wSw R.rMu R.rNu hswmu hswnu hmunu := by
    unfold thcStepDUnitary
    rw [thcPreUnitary_inv_eq]
    unfold thcPreUnitary
    simp only [U_t1, U_t2, U_orb, mul_assoc]
  rw [hU_eq]
  unfold thcSelectStepD
  dsimp only [THCSelectRegs.rCatTop]
  exact hD_cc

open THCSelectRegs in
/-- Clean catalytic simulation of full `thcSelectDyn = D ;; mSwCirc ;; D`! -/
theorem cleanCatSim_thcSelectDyn [DecidableEq Var] (v : Var) {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) :
    CleanCatSim v R.rScrFull R.rCat R.wSel (thcSelectUnitary R K angles)
      (thcSelectDyn v R K angles) := by
  have hD := cleanCatSim_thcSelectStepD v R K angles
  have hscr_cat : R.rScrFull.DisjointWires R.rCat :=
    QRegister.disjoint_comm.mp (R.disj_scrFull_of_lt R.rCat (fun i ↦ by rw [R.ht_cat]; omega))
  have hgs : R.wGood ≠ R.wSgn := ne_of_tag R.tag _ _ R.ht_good R.ht_sgn (by decide)
  have hgw : R.wGood ≠ R.wSw := ne_of_tag R.tag _ _ R.ht_good R.ht_sw (by decide)
  let M := mSwCirc R.wGood R.wSgn R.wSw hgs hgw
  have hM_cc : CleanCatSim v R.rScrFull R.rCat R.wSel M.eval (.circuit M) :=
    CleanCatSim.of_cleanSim_catEquiv v R.rScrFull R.rCat R.wSel
      (CleanSim.of_circuit_disjoint v R.rScrFull M (Finset.disjoint_left.mpr fun q hq hm ↦ by
        have hsub := support_mSwCirc R.wGood R.wSgn R.wSw hgs hgw hq
        simp only [Finset.mem_insert, Finset.mem_singleton] at hsub
        rcases hsub with rfl | rfl | rfl
        · exact R.not_mem_scrFull_of_lt R.wGood (by rw [R.ht_good]; omega) hm
        · exact R.not_mem_scrFull_of_lt R.wSgn (by rw [R.ht_sgn]; omega) hm
        · exact R.not_mem_scrFull_of_lt R.wSw (by rw [R.ht_sw]; omega) hm))
      (CatEquiv.of_circuit_disjoint R.rCat M (fun q hq ↦ by
        have hsub := support_mSwCirc R.wGood R.wSgn R.wSw hgs hgw hq
        simp only [Finset.mem_insert, Finset.mem_singleton] at hsub
        rcases hsub with rfl | rfl | rfl
        · exact not_mem_of_tag R.tag _ _ R.ht_good R.ht_cat (by decide)
        · exact not_mem_of_tag R.tag _ _ R.ht_sgn R.ht_cat (by decide)
        · exact not_mem_of_tag R.tag _ _ R.ht_sw R.ht_cat (by decide)))
      ((mSwCirc_preservesOutside R.wGood R.wSgn R.wSw hgs hgw).mono (fun q hq ↦ by
        simp only [Finset.mem_singleton] at hq; subst hq
        simp only [wSel, Finset.mem_union, Finset.mem_singleton]; tauto))
      ((mSwCirc_preservesOutside R.wGood R.wSgn R.wSw hgs hgw).comm_reg_projector R.rScrFull
        (Finset.disjoint_left.mpr fun q hq hm ↦ by
          simp only [Finset.mem_singleton] at hm; subst hm
          exact R.not_mem_scrFull_of_lt R.wSw (by rw [R.ht_sw]; omega) hq) 0)
  exact hD.seq hscr_cat (hM_cc.seq hscr_cat hD)

/-! ### Exact Hadamard-Projected `⟨+|_sw (D · M_sw · D) |+⟩_sw` Action Theorems -/

open THCSelectRegs in
/-- Helper: `thcSelectUnitary` action on `ket β` when `β wTmp = 0, β wEn = 0, β wGood = 1`. -/
theorem thcSelectUnitary_mulVec_good {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (hN : 0 < N) (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) (β : BitAssignment n)
    (htmp0 : β R.wTmp = 0) (hen0 : β R.wEn = 0) (hgood1 : β R.wGood = 1) :
    let R_op : BitAssignment n → Operator (2 ^ (2 * N)) := fun γ ↦
      if ¬(γ R.wSw = 1 ∧ γ R.wIs1b = 1) then
        orbReflOp N (givensVec beth (if (if γ R.wSw = 1 then regNat R.rNu γ else regNat R.rMu γ) < K
          then angles (if γ R.wSw = 1 then regNat R.rNu γ else regNat R.rMu γ) else 0))
          (bitFin2 (if γ R.wSw = 1 then γ R.wTau else γ R.wSigma))
      else 1
    let β' := Function.update β R.wSw (β R.wSw + 1)
    (thcSelectUnitary R K angles).1 *ᵥ ket β =
      bitSign (β R.wSgn) • R.rSys.embedMatrix (R_op β' * R_op β) *ᵥ ket β' := by
  intro R_op β'
  unfold thcSelectUnitary
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
  rw [thcStepDUnitary_mulVec_ket hN R K angles β htmp0 hen0]
  have h1_op : (if β R.wGood = 1 ∧ ¬(β R.wSw = 1 ∧ β R.wIs1b = 1) then
        orbReflOp N (givensVec beth (if (if β R.wSw = 1 then regNat R.rNu β else regNat R.rMu β) < K
          then angles (if β R.wSw = 1 then regNat R.rNu β else regNat R.rMu β) else 0))
          (bitFin2 (if β R.wSw = 1 then β R.wTau else β R.wSigma))
      else 1) = R_op β := by
    simp only [R_op, hgood1, true_and]
  rw [h1_op, embedMatrix_mulVec_ket, Matrix.mulVec_sum, Matrix.mulVec_sum]
  have hwr_not : ∀ (l : Fin (2 ^ (2 * N))) (w : Wire n), w ∉ R.rSys.image →
      writeReg β R.rSys (basisBits (2 * N) l) w = β w := fun l w hw ↦
    writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hw ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))
  have hgs : R.wGood ≠ R.wSgn := ne_of_tag R.tag _ _ R.ht_good R.ht_sgn (by decide)
  have hgw : R.wGood ≠ R.wSw := ne_of_tag R.tag _ _ R.ht_good R.ht_sw (by decide)
  have hstep : ∀ l : Fin (2 ^ (2 * N)),
      (thcStepDUnitary R K angles).1 *ᵥ
        ((mSwCirc R.wGood R.wSgn R.wSw hgs hgw).eval.1 *ᵥ ket (writeReg β R.rSys (basisBits (2 *
          N) l))) =
      bitSign (β R.wSgn) • (R.rSys.embedMatrix (R_op β') *ᵥ ket (writeReg β' R.rSys (basisBits (2 *
        N) l))) := by
    intro l
    rw [ket_mSwCirc, hwr_not l R.wGood (not_mem_of_tag R.tag _ _ R.ht_good R.ht_sys (by decide)),
      hwr_not l R.wSgn (not_mem_of_tag R.tag _ _ R.ht_sgn R.ht_sys (by decide)),
      hwr_not l R.wSw (not_mem_of_tag R.tag _ _ R.ht_sw R.ht_sys (by decide)),
      ite_eq_left hgood1, Matrix.mulVec_smul]
    congr 1
    have hupd_wr : Function.update (writeReg β R.rSys (basisBits (2 * N) l)) R.wSw (β R.wSw + 1) =
        writeReg β' R.rSys (basisBits (2 * N) l) := by
      funext q
      by_cases hqw : q = R.wSw
      · subst hqw
        rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _
          (fun ⟨i, hi⟩ ↦ by have := congrArg R.tag hi; rw [R.ht_sys, R.ht_sw] at this; omega)]
        simp [β']
      · rw [Function.update_of_ne hqw]
        by_cases hm : q ∈ R.rSys.image
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
          rw [writeReg_apply_reg, writeReg_apply_reg]
        · have hnot : q ∉ Set.range R.rSys.wires :=
            fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
          rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot]
          simp [β', Function.update_of_ne hqw]
    rw [hupd_wr]
    have htmp' : writeReg β' R.rSys (basisBits (2 * N) l) R.wTmp = 0 := by
      rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
        hi⟩ ↦ by have := congrArg R.tag hi; rw [R.ht_sys, R.ht_tmp] at this; omega)]
      simp [β', Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_tmp R.ht_sw (by decide)), htmp0]
    have hen' : writeReg β' R.rSys (basisBits (2 * N) l) R.wEn = 0 := by
      rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
        hi⟩ ↦ by have := congrArg R.tag hi; rw [R.ht_sys, R.ht_en] at this; omega)]
      simp [β', Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_en R.ht_sw (by decide)), hen0]
    rw [thcStepDUnitary_mulVec_ket hN R K angles _ htmp' hen']
    congr 2
    have hgd' : writeReg β' R.rSys (basisBits (2 * N) l) R.wGood = 1 := by
      rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
        hi⟩ ↦ by have := congrArg R.tag hi; rw [R.ht_sys, R.ht_good] at this; omega)]
      simp [β', Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_good R.ht_sw (by decide)), hgood1]
    have hsw' : writeReg β' R.rSys (basisBits (2 * N) l) R.wSw = β' R.wSw :=
      writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by
        have := congrArg R.tag hi; rw [R.ht_sys, R.ht_sw] at this; omega)
    have his' : writeReg β' R.rSys (basisBits (2 * N) l) R.wIs1b = β' R.wIs1b :=
      writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by
        have := congrArg R.tag hi; rw [R.ht_sys, R.ht_is1b] at this; omega)
    have hsg' : writeReg β' R.rSys (basisBits (2 * N) l) R.wSigma = β' R.wSigma :=
      writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by
        have := congrArg R.tag hi; rw [R.ht_sys, R.ht_sigma] at this; omega)
    have hta' : writeReg β' R.rSys (basisBits (2 * N) l) R.wTau = β' R.wTau :=
      writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ by
        have := congrArg R.tag hi; rw [R.ht_sys, R.ht_tau] at this; omega)
    have hmu' : regNat R.rMu (writeReg β' R.rSys (basisBits (2 * N) l)) = regNat R.rMu β' := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
      exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j,
        hj⟩ ↦ by have := congrArg R.tag hj; rw [R.ht_sys, R.ht_mu] at this; omega)
    have hnu' : regNat R.rNu (writeReg β' R.rSys (basisBits (2 * N) l)) = regNat R.rNu β' := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
      exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j,
        hj⟩ ↦ by have := congrArg R.tag hj; rw [R.ht_sys, R.ht_nu] at this; omega)
    simp only [hgd', true_and, hsw', his', hsg', hta', hmu', hnu', R_op]
  simp only [Matrix.mulVec_smul, hstep]
  have hloc' : localIdx R.rSys β' = localIdx R.rSys β := by
    unfold localIdx; congr 1; funext i
    exact Function.update_of_ne (ne_of_tag R.tag _ _ (R.ht_sys i) R.ht_sw (by decide)) _ _
  rw [QRegister.embedMatrix_mul, ← Matrix.mulVec_mulVec, embedMatrix_mulVec_ket, hloc',
    Matrix.mulVec_sum, Finset.smul_sum]
  refine Finset.sum_congr rfl fun l _ ↦ ?_
  rw [Matrix.mulVec_smul, smul_comm]

open THCSelectRegs in
/-- Hadamard-projected `⟨+|_sw thcSelectUnitary |+⟩_sw` on **1-body good** states (`wGood = 1, wIs1b
= 1`):
equals `(-1)^{wSgn} R_{rMu, wSigma}`! -/
theorem thcSelectUnitary_hadamard_good_1b {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (hN : 0 < N) (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) (β : BitAssignment n)
    (htmp0 : β R.wTmp = 0) (hen0 : β R.wEn = 0) (hsw0 : β R.wSw = 0)
    (hgood1 : β R.wGood = 1) (his1b1 : β R.wIs1b = 1) :
    let P_sw := (QRegister.singleton R.wSw).basisOutcomeProjector 0
    let H_sw := (Circuit.H R.wSw).eval
    P_sw *ᵥ H_sw.1 *ᵥ (thcSelectUnitary R K angles).1 *ᵥ H_sw.1 *ᵥ ket β =
      bitSign (β R.wSgn) • R.rSys.embedMatrix
        (orbReflOp N (givensVec beth (if regNat R.rMu β < K then angles (regNat R.rMu β) else 0))
          (bitFin2 (β R.wSigma))) *ᵥ ket β := by
  intro P_sw H_sw
  let β1 := Function.update β R.wSw 1
  have hβ0 : Function.update β R.wSw 0 = β := by rw [← hsw0]; exact Function.update_eq_self R.wSw β
  have hβ1_upd : Function.update β1 R.wSw (β1 R.wSw + 1) = β := by
    simp only [β1, Function.update_self, Function.update_idem, CharTwo.add_self_eq_zero, hβ0]
  have hβ0_upd : Function.update β R.wSw (β R.wSw + 1) = β1 := by simp [β1, hsw0]
  have hH_β : H_sw.1 *ᵥ ket β = sqrtHalf • (ket β + ket β1) := by
    dsimp only [H_sw]; rw [ket_H, hsw0, hβ0]; simp [bitSign, β1]
  have htmp1 : β1 R.wTmp = 0 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_tmp R.ht_sw (by decide)), htmp0]
  have hen1 : β1 R.wEn = 0 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_en R.ht_sw (by decide)), hen0]
  have hgd1 : β1 R.wGood = 1 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_good R.ht_sw (by decide)), hgood1]
  have hsgn1 : β1 R.wSgn = β R.wSgn :=
    Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_sgn R.ht_sw (by decide)) _ _
  have his1 : β1 R.wIs1b = 1 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_is1b R.ht_sw (by decide)), his1b1]
  have hsg1 : β1 R.wSigma = β R.wSigma :=
    Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_sigma R.ht_sw (by decide)) _ _
  have hmu1 : regNat R.rMu β1 = regNat R.rMu β := by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
    exact Function.update_of_ne (ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_sw (by decide)) _ _
  have hA0 := thcSelectUnitary_mulVec_good hN R K angles β htmp0 hen0 hgood1
  have hA1 := thcSelectUnitary_mulVec_good hN R K angles β1 htmp1 hen1 hgd1
  set Rμ :=
    orbReflOp N (givensVec beth (if regNat R.rMu β <
    K then angles (regNat R.rMu β) else 0)) (bitFin2 (β R.wSigma))
  have hA0' :
    (thcSelectUnitary R K angles).1 *ᵥ ket β = bitSign (β R.wSgn) • R.rSys.embedMatrix Rμ *ᵥ
    ket β1 := by
    rw [hA0]; dsimp only
    rw [hβ0_upd, hsw0]
    simp only [zero_ne_one, false_and, not_false_eq_true, ↓reduceIte, β1, Function.update_self,
      his1b1, his1, and_self, not_true_eq_false, one_mul, Rμ]
  have hA1' :
    (thcSelectUnitary R K angles).1 *ᵥ ket β1 = bitSign (β R.wSgn) • R.rSys.embedMatrix Rμ *ᵥ
    ket β := by
    rw [hA1]; dsimp only
    rw [hβ1_upd, hsgn1, hsw0]
    simp only [zero_ne_one, false_and, not_false_eq_true, ↓reduceIte, β1, Function.update_self,
      his1b1, his1, and_self, not_true_eq_false, mul_one, Rμ]
  have hPH : ∀ γ : BitAssignment n, (γ R.wSw = 0 ∨ γ R.wSw = 1) →
      P_sw *ᵥ H_sw.1 *ᵥ ket γ = sqrtHalf • ket (Function.update γ R.wSw 0) := fun γ _ ↦ by
    dsimp only [P_sw, H_sw]
    rw [ket_H, Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul,
      ket_singleton_projector, ket_singleton_projector, Function.update_self, Function.update_self]
    simp
  have hPH_emb : ∀ (M : Operator (2 ^ (2 * N))) (γ : BitAssignment n),
      P_sw *ᵥ H_sw.1 *ᵥ (R.rSys.embedMatrix M *ᵥ ket γ) =
        sqrtHalf • (R.rSys.embedMatrix M *ᵥ ket (Function.update γ R.wSw 0)) := fun M γ ↦ by
    rw [embedMatrix_mulVec_ket, Matrix.mulVec_sum, Matrix.mulVec_sum, embedMatrix_mulVec_ket,
      Finset.smul_sum]
    have hloc : localIdx R.rSys (Function.update γ R.wSw 0) = localIdx R.rSys γ := by
      unfold localIdx; congr 1; funext i
      exact Function.update_of_ne (ne_of_tag R.tag _ _ (R.ht_sys i) R.ht_sw (by decide)) _ _
    rw [hloc]
    refine Finset.sum_congr rfl fun l _ ↦ ?_
    rw [Matrix.mulVec_smul, Matrix.mulVec_smul, hPH _ (bit_cases _), smul_comm]
    congr 1; congr 1; apply congrArg ket; funext q
    by_cases hqw : q = R.wSw
    · subst hqw
      rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _
        (fun ⟨i, hi⟩ ↦ by
          have := congrArg R.tag hi; rw [R.ht_sys, R.ht_sw] at this; omega), Function.update_self]
    · rw [Function.update_of_ne hqw]
      by_cases hm : q ∈ R.rSys.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
        rw [writeReg_apply_reg, writeReg_apply_reg]
      · have hnot : q ∉ Set.range R.rSys.wires :=
          fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
        rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot,
          Function.update_of_ne hqw]
  rw [hH_β, Matrix.mulVec_smul, Matrix.mulVec_add, hA0', hA1',
    Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul, Matrix.mulVec_smul,
    Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul, Matrix.mulVec_smul,
    hPH_emb, hPH_emb, show Function.update β1 R.wSw 0 = β by simp [β1, Function.update_idem, hβ0],
      hβ0]
  rw [show sqrtHalf • (bitSign (β R.wSgn) • sqrtHalf • (R.rSys.embedMatrix Rμ *ᵥ ket β) +
      bitSign (β R.wSgn) • sqrtHalf • (R.rSys.embedMatrix Rμ *ᵥ ket β)) =
      (2 * (sqrtHalf * sqrtHalf) * bitSign (β R.wSgn)) • (R.rSys.embedMatrix Rμ *ᵥ ket β) by module]
  rw [sqrtHalf_mul_sqrtHalf]; norm_num

open THCSelectRegs in
/-- Hadamard-projected `⟨+|_sw thcSelectUnitary |+⟩_sw` on **2-body good** states (`wGood = 1, wIs1b
= 0`):
equals `(1/2) (-1)^{wSgn} (R_{rNu, wTau} * R_{rMu, wSigma} + R_{rMu, wSigma} * R_{rNu, wTau})`! -/
theorem thcSelectUnitary_hadamard_good_2b {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (hN : 0 < N) (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) (β : BitAssignment n)
    (htmp0 : β R.wTmp = 0) (hen0 : β R.wEn = 0) (hsw0 : β R.wSw = 0)
    (hgood1 : β R.wGood = 1) (his1b0 : β R.wIs1b = 0) :
    let P_sw := (QRegister.singleton R.wSw).basisOutcomeProjector 0
    let H_sw := (Circuit.H R.wSw).eval
    let Rμ :=
      orbReflOp N (givensVec beth (if regNat R.rMu β <
      K then angles (regNat R.rMu β) else 0)) (bitFin2 (β R.wSigma))
    let Rν :=
      orbReflOp N (givensVec beth (if regNat R.rNu β <
      K then angles (regNat R.rNu β) else 0)) (bitFin2 (β R.wTau))
    P_sw *ᵥ H_sw.1 *ᵥ (thcSelectUnitary R K angles).1 *ᵥ H_sw.1 *ᵥ ket β =
      ((2 : ℂ)⁻¹ * bitSign (β R.wSgn)) • R.rSys.embedMatrix (Rν * Rμ + Rμ * Rν) *ᵥ ket β := by
  intro P_sw H_sw Rμ Rν
  let β1 := Function.update β R.wSw 1
  have hβ0 : Function.update β R.wSw 0 = β := by rw [← hsw0]; exact Function.update_eq_self R.wSw β
  have hβ1_upd : Function.update β1 R.wSw (β1 R.wSw + 1) = β := by
    simp only [β1, Function.update_self, Function.update_idem, CharTwo.add_self_eq_zero, hβ0]
  have hβ0_upd : Function.update β R.wSw (β R.wSw + 1) = β1 := by simp [β1, hsw0]
  have hH_β : H_sw.1 *ᵥ ket β = sqrtHalf • (ket β + ket β1) := by
    dsimp only [H_sw]; rw [ket_H, hsw0, hβ0]; simp [bitSign, β1]
  have htmp1 : β1 R.wTmp = 0 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_tmp R.ht_sw (by decide)), htmp0]
  have hen1 : β1 R.wEn = 0 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_en R.ht_sw (by decide)), hen0]
  have hgd1 : β1 R.wGood = 1 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_good R.ht_sw (by decide)), hgood1]
  have hsgn1 : β1 R.wSgn = β R.wSgn :=
    Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_sgn R.ht_sw (by decide)) _ _
  have his1 : β1 R.wIs1b = 0 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_is1b R.ht_sw (by decide)), his1b0]
  have hta1 : β1 R.wTau = β R.wTau :=
    Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_tau R.ht_sw (by decide)) _ _
  have hnu1 : regNat R.rNu β1 = regNat R.rNu β := by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits a_orb).symm; funext i
    exact Function.update_of_ne (ne_of_tag R.tag _ _ (R.ht_nu i) R.ht_sw (by decide)) _ _
  have hA0 := thcSelectUnitary_mulVec_good hN R K angles β htmp0 hen0 hgood1
  have hA1 := thcSelectUnitary_mulVec_good hN R K angles β1 htmp1 hen1 hgd1
  have hA0' : (thcSelectUnitary R K angles).1 *ᵥ ket β =
      bitSign (β R.wSgn) • R.rSys.embedMatrix (Rν * Rμ) *ᵥ ket β1 := by
    rw [hA0]; dsimp only
    rw [hβ0_upd, hsw0]
    simp only [zero_ne_one, not_false_eq_true, ↓reduceIte, β1, Function.update_self,
      his1b0, his1, and_false, hta1, hnu1, Rμ, Rν]
  have hA1' : (thcSelectUnitary R K angles).1 *ᵥ ket β1 =
      bitSign (β R.wSgn) • R.rSys.embedMatrix (Rμ * Rν) *ᵥ ket β := by
    rw [hA1]; dsimp only
    rw [hβ1_upd, hsgn1, hsw0]
    simp only [zero_ne_one, not_false_eq_true, ↓reduceIte, β1, Function.update_self,
      his1b0, his1, and_false, hta1, hnu1, Rμ, Rν]
  have hPH : ∀ γ : BitAssignment n,
      P_sw *ᵥ H_sw.1 *ᵥ ket γ = sqrtHalf • ket (Function.update γ R.wSw 0) := fun γ ↦ by
    dsimp only [P_sw, H_sw]
    rw [ket_H, Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul,
      ket_singleton_projector, ket_singleton_projector, Function.update_self, Function.update_self]
    simp
  have hPH_emb : ∀ (M : Operator (2 ^ (2 * N))) (γ : BitAssignment n),
      P_sw *ᵥ H_sw.1 *ᵥ (R.rSys.embedMatrix M *ᵥ ket γ) =
        sqrtHalf • (R.rSys.embedMatrix M *ᵥ ket (Function.update γ R.wSw 0)) := fun M γ ↦ by
    rw [embedMatrix_mulVec_ket, Matrix.mulVec_sum, Matrix.mulVec_sum, embedMatrix_mulVec_ket,
      Finset.smul_sum]
    have hloc : localIdx R.rSys (Function.update γ R.wSw 0) = localIdx R.rSys γ := by
      unfold localIdx; congr 1; funext i
      exact Function.update_of_ne (ne_of_tag R.tag _ _ (R.ht_sys i) R.ht_sw (by decide)) _ _
    rw [hloc]
    refine Finset.sum_congr rfl fun l _ ↦ ?_
    rw [Matrix.mulVec_smul, Matrix.mulVec_smul, hPH, smul_comm]
    congr 1; congr 1; apply congrArg ket; funext q
    by_cases hqw : q = R.wSw
    · subst hqw
      rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _
        (fun ⟨i, hi⟩ ↦ by
          have := congrArg R.tag hi; rw [R.ht_sys, R.ht_sw] at this; omega), Function.update_self]
    · rw [Function.update_of_ne hqw]
      by_cases hm : q ∈ R.rSys.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
        rw [writeReg_apply_reg, writeReg_apply_reg]
      · have hnot : q ∉ Set.range R.rSys.wires :=
          fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
        rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot,
          Function.update_of_ne hqw]
  rw [hH_β, Matrix.mulVec_smul, Matrix.mulVec_add, hA0', hA1',
    Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul, Matrix.mulVec_smul,
    Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul, Matrix.mulVec_smul,
    hPH_emb, hPH_emb, show Function.update β1 R.wSw 0 = β by simp [β1, Function.update_idem, hβ0],
      hβ0]
  rw [QRegister.embedMatrix_add, Matrix.add_mulVec]
  rw [show sqrtHalf • (bitSign (β R.wSgn) • sqrtHalf • (R.rSys.embedMatrix (Rν * Rμ) *ᵥ ket β) +
      bitSign (β R.wSgn) • sqrtHalf • (R.rSys.embedMatrix (Rμ * Rν) *ᵥ ket β)) =
      ((sqrtHalf * sqrtHalf) * bitSign (β R.wSgn)) •
        (R.rSys.embedMatrix (Rν * Rμ) *ᵥ ket β + R.rSys.embedMatrix (Rμ * Rν) *ᵥ ket β) by module]
  rw [sqrtHalf_mul_sqrtHalf]; norm_num

open THCSelectRegs in
/-- Hadamard-projected `⟨+|_sw thcSelectUnitary |+⟩_sw` on **bad** states (`wGood = 0`):
EXACTLY ZERO (`⟨+|_sw Z_sw |+⟩_sw = 0`), killing 1-step AA residual with zero synthesis error! -/
theorem thcSelectUnitary_hadamard_bad {N beth b_cat a_orb ru_ang dHi_u : ℕ}
    (hN : 0 < N) (R : THCSelectRegs N beth b_cat a_orb ru_ang dHi_u n)
    (K : ℕ) (angles : ℕ → Fin N → ℤ) (β : BitAssignment n)
    (htmp0 : β R.wTmp = 0) (hen0 : β R.wEn = 0) (hsw0 : β R.wSw = 0)
    (hgood0 : β R.wGood = 0) :
    let P_sw := (QRegister.singleton R.wSw).basisOutcomeProjector 0
    let H_sw := (Circuit.H R.wSw).eval
    P_sw *ᵥ H_sw.1 *ᵥ (thcSelectUnitary R K angles).1 *ᵥ H_sw.1 *ᵥ ket β = 0 := by
  intro P_sw H_sw
  let β1 := Function.update β R.wSw 1
  have hβ0 : Function.update β R.wSw 0 = β := by rw [← hsw0]; exact Function.update_eq_self R.wSw β
  have hH_β : H_sw.1 *ᵥ ket β = sqrtHalf • (ket β + ket β1) := by
    dsimp only [H_sw]; rw [ket_H, hsw0, hβ0]; simp [bitSign, β1]
  have htmp1 : β1 R.wTmp = 0 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_tmp R.ht_sw (by decide)), htmp0]
  have hen1 : β1 R.wEn = 0 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_en R.ht_sw (by decide)), hen0]
  have hgd1 : β1 R.wGood = 0 :=
    by simp [β1, Function.update_of_ne (ne_of_tag R.tag _ _ R.ht_good R.ht_sw (by decide)), hgood0]
  have hD_id : ∀ γ : BitAssignment n, γ R.wTmp = 0 → γ R.wEn = 0 → γ R.wGood = 0 →
      (thcStepDUnitary R K angles).1 *ᵥ ket γ = ket γ := fun γ ht he hg ↦ by
    rw [thcStepDUnitary_mulVec_ket hN R K angles γ ht he]
    simp [hg, QRegister.embedMatrix_one, Matrix.one_mulVec]
  have hU_bad : ∀ γ : BitAssignment n, γ R.wTmp = 0 → γ R.wEn = 0 → γ R.wGood = 0 →
      (thcSelectUnitary R K angles).1 *ᵥ ket γ = bitSign (γ R.wSw) • ket γ := fun γ ht he hg ↦ by
    unfold thcSelectUnitary
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, hD_id γ ht he hg, ket_mSwCirc, hg,
      zero_ne_one, ↓reduceIte, Matrix.mulVec_smul]
  rw [hH_β, Matrix.mulVec_smul, Matrix.mulVec_add, hU_bad β htmp0 hen0 hgood0,
    hU_bad β1 htmp1 hen1 hgd1]
  simp only [hsw0, β1, Function.update_self, bitSign, ↓reduceIte, one_ne_zero, one_smul]
  have hPH : ∀ γ : BitAssignment n,
      P_sw *ᵥ H_sw.1 *ᵥ ket γ = sqrtHalf • ket (Function.update γ R.wSw 0) := fun γ ↦ by
    dsimp only [P_sw, H_sw]
    rw [ket_H, Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul,
      ket_singleton_projector, ket_singleton_projector, Function.update_self, Function.update_self]
    simp
  rw [Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul,
    Matrix.mulVec_smul, Matrix.mulVec_add, Matrix.mulVec_smul,
    hPH, hPH, hβ0, show Function.update β1 R.wSw 0 = β by simp [β1, Function.update_idem, hβ0]]
  module

end THCSelectFull

end QuantumComputation.Specs.THC
