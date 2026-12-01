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

public import QuantumComputationDiscoveries.Primitives.THCFactorization.Solution.Prepare

@[expose] public section

namespace QuantumComputation.Specs.THC

open Operator Matrix Circuit
open scoped Matrix Real

/-! ## Section 3C: Full Clean-Room Circuit Assembly, Unitary Matching & End-to-End Proofs -/

section FullAssembly

variable {Var : Type} {n : ℕ}

/-! ### Part 1: Cast, Bit-Unpacking, `ltReg0Dyn` Conjugation & Degenerate-Case Helpers -/

theorem CleanCatSim.cast_cat [DecidableEq Var] {v : Var} {m b₁ b₂ : ℕ}
    {rScr : QRegister m n} {rCat : QRegister b₁ n} (h : b₁ = b₂)
    {W : Finset (Wire n)} {U : Unitary (2 ^ n)} {P : DynamicCircuit Var n}
    (hc : CleanCatSim v rScr (castReg rCat h) W U P) :
    CleanCatSim v rScr rCat W U P := by
  cases h; exact hc

/-- Recover `regNat r β = m` from bit-by-bit agreement `β (r i) = (m.testBit i)` and `m < 2 ^ w`. -/
theorem regNat_eq_of_testBit {w : ℕ} (r : QRegister w n) (β : BitAssignment n) (m : ℕ)
    (hm : m < 2 ^ w) (hbits : ∀ i : Fin w, β (r i) = if m.testBit i.val then 1 else 0) :
    regNat r β = m := by
  apply Nat.eq_of_testBit_eq
  intro k
  by_cases hk : k < w
  · have ht := regNat_testBit r β ⟨k, hk⟩
    have hb := hbits ⟨k, hk⟩
    dsimp only at ht hb
    cases hmk : m.testBit k <;> simp_all
  · have hge : w ≤ k := Nat.le_of_not_lt hk
    have hpow : 2 ^ w ≤ 2 ^ k := Nat.pow_le_pow_right (by omega) hge
    rw [Nat.testBit_lt_two_pow (lt_of_lt_of_le (regNat_lt r β) hpow),
      Nat.testBit_lt_two_pow (lt_of_lt_of_le hm hpow)]

theorem regNat_eq_zero_of_all_zero {w : ℕ} (r : QRegister w n) (β : BitAssignment n)
    (h0 : ∀ i : Fin w, β (r i) = 0) : regNat r β = 0 :=
  regNat_eq_of_testBit r β 0 (Nat.two_pow_pos w) (fun i ↦ by simp [h0 i])

/-- `ltRegUnitary out rA rB` is literally `xorLoadUnitary (singleton out)` of the 1-bit predicate
`rA < rB`! -/
theorem ltRegUnitary_eq_xorLoad {w : ℕ} (out : Wire n) (rA rB : QRegister w n)
    (hoa : out ∉ rA.image) (hob : out ∉ rB.image) :
    let f : BitAssignment n → Fin 1 → ZMod 2 := fun β _ ↦ if regNat rA β < regNat rB β then 1 else 0
    have hf : ∀ β₁ β₂, (∀ q, q ∉ (QRegister.singleton out).image → β₁ q = β₂ q) → f β₁ = f β₂ := by
      intro β₁ β₂ heq
      have hA : regNat rA β₁ = regNat rA β₂ := by
        unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits w).symm; funext i
        exact heq (rA i) (by
          simp only [QRegister.image_singleton, Finset.mem_singleton]
          exact (QRegister.ne_apply_of_not_mem_image rA out hoa i).symm)
      have hB : regNat rB β₁ = regNat rB β₂ := by
        unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits w).symm; funext i
        exact heq (rB i) (by
          simp only [QRegister.image_singleton, Finset.mem_singleton]
          exact (QRegister.ne_apply_of_not_mem_image rB out hob i).symm)
      funext _; simp only [f, hA, hB]
    ltRegUnitary out rA rB hoa hob = xorLoadUnitary (QRegister.singleton out) f hf := by
  intro f hf
  apply unitary_ext_ket; intro β
  rw [ltRegUnitary, xorLoadUnitary, involUnitary_mulVec_ket, involUnitary_mulVec_ket]
  apply congrArg ket; funext q
  by_cases hq : q = out
  · subst hq
    have h1 : xorLoadFn (QRegister.singleton q) f β (QRegister.singleton q 0) = β q + f β 0 :=
      xorLoadFn_apply_reg (QRegister.singleton q) f β 0
    simpa only [QRegister.singleton_apply, ltRegFn, Function.update_self, f] using h1.symm
  · rw [xorLoadFn_apply_outside (QRegister.singleton out) f β q
      (by simp only [QRegister.image_singleton, Finset.mem_singleton]; exact hq)]
    unfold ltRegFn; rw [Function.update_of_ne hq]

/-- Conjugate a `CleanCatSim` on `rPoolTail` by `ltReg0Dyn` targeting `wFlip`, promoting `wFlip`
into clean scratch! -/
theorem CleanCatSim.conj_ltReg0Dyn [DecidableEq Var] (v : Var) {w m b_cat : ℕ}
    {rTail : QRegister m n} {rCat : QRegister b_cat n} {W_tail : Finset (Wire n)}
    {U_in : Unitary (2 ^ n)} {P_in : DynamicCircuit Var n}
    (h_in : CleanCatSim v rTail rCat W_tail U_in P_in)
    (cIn wFlip : Wire n) (rA rB rCarry : QRegister w n)
    (hab : rA.DisjointWires rB) (hac : rA.DisjointWires rCarry) (hbc : rB.DisjointWires rCarry)
    (hca : cIn ∉ rA.image) (hcb : cIn ∉ rB.image) (hcc : cIn ∉ rCarry.image)
    (hoa : wFlip ∉ rA.image) (hob : wFlip ∉ rB.image) (hoc : wFlip ∉ rCarry.image)
    (hco : cIn ≠ wFlip)
    (hcin_tail : cIn ∈ rTail.image) (hcarry_tail : rCarry.image ⊆ rTail.image)
    (hflip_tail : wFlip ∉ rTail.image) (hflip_cat : wFlip ∉ rCat.image)
    (hA_cat : rA.DisjointWires rCat) (hB_cat : rB.DisjointWires rCat)
    (hflip_W : wFlip ∉ W_tail) (hA_W : Disjoint rA.image W_tail) (hB_W : Disjoint rB.image W_tail)
    (hpres_in : PreservesOutside W_tail U_in) :
    let hft : (QRegister.singleton wFlip).DisjointWires rTail := by
      rw [QRegister.disjoint_iff]; intro _ j
      exact QRegister.ne_apply_of_not_mem_image rTail wFlip hflip_tail j
    let U_lt := ltRegUnitary wFlip rA rB hoa hob
    let P_lt := ltReg0Dyn v cIn wFlip rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco
    CleanCatSim v ((QRegister.singleton wFlip).concat rTail hft) rCat W_tail
      (U_lt * U_in * U_lt) (.seq P_lt (.seq P_in P_lt)) := by
  intro hft U_lt P_lt
  rcases h_in with ⟨h_in_s, h_in_c, U_full, hsim_in, hpres_full, hcat_in⟩
  let f : BitAssignment n → Fin 1 → ZMod 2 := fun β _ ↦ if regNat rA β < regNat rB β then 1 else 0
  have hf : ∀ β₁ β₂, (∀ q, q ∉ (QRegister.singleton wFlip).image → β₁ q = β₂ q) → f β₁ = f β₂ := by
    intro β₁ β₂ heq
    have hA : regNat rA β₁ = regNat rA β₂ := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits w).symm; funext i
      exact heq (rA i) (by
        simp only [QRegister.image_singleton, Finset.mem_singleton]
        exact (QRegister.ne_apply_of_not_mem_image rA wFlip hoa i).symm)
    have hB : regNat rB β₁ = regNat rB β₂ := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits w).symm; funext i
      exact heq (rB i) (by
        simp only [QRegister.image_singleton, Finset.mem_singleton]
        exact (QRegister.ne_apply_of_not_mem_image rB wFlip hob i).symm)
    funext _; simp only [f, hA, hB]
  have hf_W : ∀ β₁ β₂, (∀ q, q ∉ W_tail → β₁ q = β₂ q) → f β₁ = f β₂ := by
    intro β₁ β₂ heq
    have hA : regNat rA β₁ = regNat rA β₂ := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits w).symm; funext i
      exact heq (rA i) (Finset.disjoint_left.mp hA_W ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
    have hB : regNat rB β₁ = regNat rB β₂ := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits w).symm; funext i
      exact heq (rB i) (Finset.disjoint_left.mp hB_W ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
    funext _; simp only [f, hA, hB]
  have hUlt_eq : U_lt = xorLoadUnitary (QRegister.singleton wFlip) f hf :=
    ltRegUnitary_eq_xorLoad wFlip rA rB hoa hob
  have hdisj_flip_W : Disjoint (QRegister.singleton wFlip).image W_tail := by
    rw [QRegister.image_singleton]; exact Finset.disjoint_singleton_left.mpr hflip_W
  have hpres_full_conj : PreservesOutside W_tail (U_lt * U_full * U_lt) := by
    rw [hUlt_eq]; exact hpres_full.conj_xorLoad (QRegister.singleton wFlip) f hf hf_W hdisj_flip_W
  have hpres_eff_conj : PreservesOutside W_tail (U_lt * U_in * U_lt) := by
    rw [hUlt_eq]; exact hpres_in.conj_xorLoad (QRegister.singleton wFlip) f hf hf_W hdisj_flip_W
  have hUlt_pres : PreservesOutside {wFlip} U_lt :=
    preservesOutside_invol_bitFlip wFlip (ltRegFn wFlip rA rB) (ltRegFn_invol wFlip rA rB hoa hob)
      (fun β q hq ↦ Function.update_of_ne hq _ _)
  have hUlt_comm_tail :
    U_lt.1 * rTail.basisOutcomeProjector 0 = rTail.basisOutcomeProjector 0 * U_lt.1 :=
    hUlt_pres.comm_reg_projector rTail (Finset.disjoint_singleton_right.mpr hflip_tail) 0
  have hUlt_comm_cat :
    U_lt.1 * rCat.basisOutcomeProjector 0 = rCat.basisOutcomeProjector 0 * U_lt.1 :=
    hUlt_pres.comm_reg_projector rCat (Finset.disjoint_singleton_right.mpr hflip_cat) 0
  have hUlt_comm_V : ∀ V : Unitary (2 ^ b_cat),
    U_lt.1 * (rCat.embedUnitary V).1 = (rCat.embedUnitary V).1 * U_lt.1 := fun V ↦ by
    apply matrix_ext_ket; intro β
    have hloc : localIdx rCat (ltRegFn wFlip rA rB β) = localIdx rCat β := by
      unfold localIdx; apply congrArg (basisBits b_cat).symm; funext i
      exact Function.update_of_ne
        (QRegister.ne_apply_of_not_mem_image rCat wFlip hflip_cat i).symm _ _
    simp only [← Matrix.mulVec_mulVec, QRegister.embedUnitary_val, embedMatrix_mulVec_ket,
      Matrix.mulVec_sum, Matrix.mulVec_smul, U_lt, ltRegUnitary, involUnitary_mulVec_ket, hloc]
    refine Finset.sum_congr rfl fun l _ ↦ ?_
    congr 1; apply congrArg ket
    have hA_wr : regNat rA (writeReg β rCat (basisBits b_cat l)) = regNat rA β := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits w).symm; funext i
      exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hA_cat.ne i j hj.symm)
    have hB_wr : regNat rB (writeReg β rCat (basisBits b_cat l)) = regNat rB β := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits w).symm; funext i
      exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦ hB_cat.ne i j hj.symm)
    have hf_not : wFlip ∉ Set.range rCat.wires :=
      fun ⟨j, hj⟩ ↦ hflip_cat ((QRegister.mem_image _ _).mpr ⟨j, hj⟩)
    funext q; unfold ltRegFn
    by_cases hq : q = wFlip
    · subst hq
      rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _ hf_not,
        writeReg_apply_of_not_mem _ _ _ _ hf_not, Function.update_self, hA_wr, hB_wr]
    · rw [Function.update_of_ne hq]
      by_cases hm : q ∈ rCat.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
        rw [writeReg_apply_reg, writeReg_apply_reg]
      · have hnot : q ∉ Set.range rCat.wires :=
          fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
        rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot,
          Function.update_of_ne hq]
  have hsim_lt0 :=
    cleanSim_ltReg0Dyn v cIn wFlip rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco
  have hsim_lt : CleanSim v rTail U_lt P_lt :=
    hsim_lt0.expand_anc (fun q hm ↦ by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
      refine Fin.addCases (fun _ ↦ ?_) (fun j ↦ ?_) i
      · simpa only [QRegister.concat_apply_left, QRegister.singleton_apply] using hcin_tail
      · exact hcarry_tail ((QRegister.mem_image _ _).mpr ⟨j,
          by simp [QRegister.concat_apply_right]⟩))
      hUlt_comm_tail
  have hsim_tail : CleanSim v rTail (U_lt * U_full * U_lt) (.seq P_lt (.seq P_in P_lt)) :=
    hsim_lt.seq (hsim_in.seq hsim_lt)
  have hP_split : ((QRegister.singleton wFlip).concat rTail hft).basisOutcomeProjector 0 =
      (QRegister.singleton wFlip).basisOutcomeProjector 0 * rTail.basisOutcomeProjector 0 :=
    basisOutcomeProjector_concat (QRegister.singleton wFlip) rTail hft
  have hcomm_flip_full :
    (U_lt * U_full * U_lt).1 * (QRegister.singleton wFlip).basisOutcomeProjector 0 =
      (QRegister.singleton wFlip).basisOutcomeProjector 0 * (U_lt * U_full * U_lt).1 :=
    hpres_full_conj.comm_reg_projector (QRegister.singleton wFlip) hdisj_flip_W 0
  have hcomm_pool_full :
    (U_lt * U_full * U_lt).1 *
    ((QRegister.singleton wFlip).concat rTail hft).basisOutcomeProjector 0 =
      ((QRegister.singleton wFlip).concat rTail hft).basisOutcomeProjector 0 * (U_lt * U_full *
        U_lt).1 := by
    rw [hP_split, ← Matrix.mul_assoc, hcomm_flip_full, Matrix.mul_assoc, hsim_tail.1,
      ← Matrix.mul_assoc]
  have hsim_pool : CleanSim v ((QRegister.singleton wFlip).concat rTail hft) (U_lt * U_full * U_lt)
      (.seq P_lt (.seq P_in P_lt)) :=
    hsim_tail.expand_anc (fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨j, rfl⟩
      exact ⟨Fin.natAdd 1 j, by simp [QRegister.concat_apply_right]⟩) hcomm_pool_full
  have hcomm_tail_eff : (U_lt * U_in * U_lt).1 * rTail.basisOutcomeProjector 0 =
      rTail.basisOutcomeProjector 0 * (U_lt * U_in * U_lt).1 := by
    simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hUlt_comm_tail, ← Matrix.mul_assoc U_in.1, h_in_s, Matrix.mul_assoc,
      ← Matrix.mul_assoc U_lt.1,
      hUlt_comm_tail, Matrix.mul_assoc]
  have hcomm_pool_eff :
    (U_lt * U_in * U_lt).1 *
    ((QRegister.singleton wFlip).concat rTail hft).basisOutcomeProjector 0 =
      ((QRegister.singleton wFlip).concat rTail hft).basisOutcomeProjector 0 * (U_lt * U_in *
        U_lt).1 := by
    rw [hP_split, ← Matrix.mul_assoc, hpres_eff_conj.comm_reg_projector _ hdisj_flip_W 0,
      Matrix.mul_assoc,
      hcomm_tail_eff, ← Matrix.mul_assoc]
  have hcomm_cat_eff : (U_lt * U_in * U_lt).1 * rCat.basisOutcomeProjector 0 =
      rCat.basisOutcomeProjector 0 * (U_lt * U_in * U_lt).1 := by
    simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hUlt_comm_cat, ← Matrix.mul_assoc U_in.1, h_in_c, Matrix.mul_assoc,
      ← Matrix.mul_assoc U_lt.1,
      hUlt_comm_cat, Matrix.mul_assoc]
  refine ⟨hcomm_pool_eff, hcomm_cat_eff, U_lt * U_full * U_lt, hsim_pool, hpres_full_conj,
    fun V hV ↦ ?_⟩
  rw [hP_split]
  set Pf := (QRegister.singleton wFlip).basisOutcomeProjector 0
  set Pt := rTail.basisOutcomeProjector 0
  set Pc := rCat.basisOutcomeProjector 0
  set Wv := (rCat.embedUnitary V).1
  have hUltW : U_lt.1 * Wv = Wv * U_lt.1 := hUlt_comm_V V
  have hP_ft : Pf * Pt = Pt * Pf := basisOutcomeProjector_comm _ _
  have hP_fc : Pf * Pc = Pc * Pf := basisOutcomeProjector_comm _ _
  have hUlt_Ptc : U_lt.1 * (Pt * Pc) = (Pt * Pc) * U_lt.1 := by
    rw [← Matrix.mul_assoc, hUlt_comm_tail, Matrix.mul_assoc, hUlt_comm_cat, ← Matrix.mul_assoc]
  have hPf_W : Pf * Wv = Wv * Pf :=
    ((QRegister.singleton wFlip).embedMatrix_comm_of_disjoint rCat
      (by
        rw [QRegister.disjoint_iff]; intro _ j
        exact QRegister.ne_apply_of_not_mem_image rCat
          wFlip hflip_cat j)
      (compProj 0) V.1)
  have hPf_in : U_in.1 * Pf = Pf * U_in.1 := hpres_in.comm_reg_projector _ hdisj_flip_W 0
  have hcat' : U_full.1 * Wv * (Pt * Pc) = Wv * U_in.1 * (Pt * Pc) := hcat_in V hV
  have h1 : (U_lt.1 * Pf) * (Pt * Pc) = (Pt * Pc) * (U_lt.1 * Pf) := by
    calc (U_lt.1 * Pf) * (Pt * Pc) = U_lt.1 * (Pf * Pt) * Pc := by
          simp only [Matrix.mul_assoc]
      _ = (U_lt.1 * Pt) * (Pf * Pc) := by rw [hP_ft]; simp only [Matrix.mul_assoc]
      _ = Pt * (U_lt.1 * Pc) * Pf := by rw [hUlt_comm_tail, hP_fc]; simp only [Matrix.mul_assoc]
      _ = (Pt * Pc) * (U_lt.1 * Pf) := by rw [hUlt_comm_cat]; simp only [Matrix.mul_assoc]
  have h2 : (Pt * Pc) * (U_lt.1 * Pf) = U_lt.1 * (Pf * Pt * Pc) := by
    rw [← h1]; simp only [Matrix.mul_assoc]
  calc (U_lt * U_full * U_lt).1 * Wv * (Pf * Pt * Pc)
      = U_lt.1 * U_full.1 * (U_lt.1 * Wv) * (Pf * Pt * Pc) :=
        by simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    _ = U_lt.1 * U_full.1 * Wv * ((U_lt.1 * Pf) * (Pt * Pc)) :=
      by rw [hUltW]; simp only [Matrix.mul_assoc]
    _ = U_lt.1 * (U_full.1 * Wv * (Pt * Pc)) * (U_lt.1 * Pf) :=
      by rw [h1]; simp only [Matrix.mul_assoc]
    _ = U_lt.1 * (Wv * U_in.1 * (Pt * Pc)) * (U_lt.1 * Pf) := by rw [hcat']
    _ = Wv * (U_lt.1 * U_in.1 * ((Pt * Pc) * (U_lt.1 * Pf))) := by
          calc U_lt.1 * (Wv * U_in.1 * (Pt * Pc)) * (U_lt.1 * Pf)
              = (U_lt.1 * Wv) * U_in.1 * (Pt * Pc) * (U_lt.1 * Pf) :=
                by simp only [Matrix.mul_assoc]
            _ = (Wv * U_lt.1) * U_in.1 * (Pt * Pc) * (U_lt.1 * Pf) := by rw [hUltW]
            _ = _ := by simp only [Matrix.mul_assoc]
    _ = Wv * (U_lt * U_in * U_lt).1 * (Pf * Pt * Pc) := by
          rw [h2]; simp only [Submonoid.coe_mul, Matrix.mul_assoc]

/-- Degenerate `N = 0` Hamiltonian is identically `0`. -/
theorem thcHamRaw_eq_zero_of_N_zero {M : ℕ}
    (h1eMod : Matrix (Fin 0) (Fin 0) ℝ) (chi : Fin M → Fin 0 →
      ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ) :
    thcHamRaw h1eMod chi zeta = 0 := by
  unfold thcHamRaw orbNumOp
  simp

/-- Degenerate `lamRep = 0` rounded Hamiltonian is identically `0`. -/
theorem thcHamRaw_eq_zero_of_lamRep_zero {N M beth : ℕ}
    (h1eMod : Matrix (Fin N) (Fin N) ℝ) (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ)
    (t : Fin N → ℝ) (kU : Fin N → Fin N → ℤ)
    (hTp : thcShiftedOneBodyRaw h1eMod chi zeta =
      ∑ ℓ : Fin N, t ℓ • vecMulVec (givensVec beth (kU ℓ)) (givensVec beth (kU ℓ)))
    (hlam0 : ∑ ℓ : Fin N, |t ℓ| + (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν| ≤ 0) :
    thcHamRaw h1eMod chi zeta = 0 := by
  have ht_nn : 0 ≤ ∑ ℓ : Fin N, |t ℓ| := Finset.sum_nonneg fun _ _ ↦ abs_nonneg _
  have hz_nn : 0 ≤ ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν| :=
    Finset.sum_nonneg fun _ _ ↦ Finset.sum_nonneg fun _ _ ↦ abs_nonneg _
  have ht_sum0 : ∑ ℓ : Fin N, |t ℓ| = 0 := by linarith
  have hz_sum0 : ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν| = 0 := by linarith
  have ht0 : ∀ ℓ, t ℓ = 0 := fun ℓ ↦ abs_eq_zero.mp
    ((Finset.sum_eq_zero_iff_of_nonneg (fun _ _ ↦ abs_nonneg _)).mp ht_sum0 ℓ (Finset.mem_univ _))
  have hz0 : ∀ μ ν, zeta μ ν = 0 := fun μ ν ↦ by
    have hμ := (Finset.sum_eq_zero_iff_of_nonneg
      (fun _ _ ↦ Finset.sum_nonneg fun _ _ ↦ abs_nonneg _)).mp hz_sum0 μ (Finset.mem_univ _)
    exact abs_eq_zero.mp ((Finset.sum_eq_zero_iff_of_nonneg (fun _ _ ↦
      abs_nonneg _)).mp hμ ν (Finset.mem_univ _))
  have hh0 : ∀ p q, h1eMod p q = 0 := fun p q ↦ by
    have h1 := congrFun (congrFun hTp p) q
    simp only [thcShiftedOneBodyRaw, hz0, zero_mul, Finset.sum_const_zero, add_zero,
      Matrix.sum_apply, ht0, zero_smul, Matrix.zero_apply] at h1
    exact h1
  unfold thcHamRaw
  simp [hh0, hz0]

/-- `rParent.embedUnitary (Circuit.X w).eval = (Circuit.X (rParent w)).eval`. -/
theorem embedUnitary_X {k : ℕ} (rParent : QRegister k n) (w : Wire k) :
    rParent.embedUnitary (Circuit.X w).eval = (Circuit.X (rParent w)).eval := by
  have h1 : (Circuit.X w).eval = involUnitary (fun α : BitAssignment k ↦
    Function.update α w (α w + 1))
      (fun α ↦ by
        funext q; by_cases h : q = w <;> simp [h, add_assoc, CharTwo.add_self_eq_zero]) := by
    apply unitary_ext_ket; intro α; rw [ket_X, involUnitary_mulVec_ket]
  have h2 : (Circuit.X (rParent w)).eval = involUnitary
      (fun β : BitAssignment n ↦ Function.update β (rParent w) (β (rParent w) + 1))
      (fun β ↦ by
        funext q
        by_cases h : q = rParent w <;>
          simp [h, add_assoc, CharTwo.add_self_eq_zero]) := by
    apply unitary_ext_ket; intro β; rw [ket_X, involUnitary_mulVec_ket]
  rw [h1, h2]
  exact embedUnitary_invol_bitFlip rParent w (fun _ ↦ True) (fun _ _ ↦ Iff.rfl)
    _ (fun _ ↦ by simp) _ _ (fun _ ↦ by simp) _

/-- Degenerate `X`-flip on active block-ancilla wire `0` is a self-inverse `(1, mBlock)`-block
encoding of `0`! -/
theorem degX_isQubitizedBlockEncoding {N M aleph : ℕ} :
    let w0 : Wire (2 * N + thcBlockAncillasRaw N M aleph) :=
      ⟨2 * N, by unfold thcBlockAncillasRaw; have := thcNFlat_pos N M; omega⟩
    let U : Unitary (2 ^ (2 * N + thcBlockAncillasRaw N M aleph)) := (Circuit.X w0).eval
    let P_blk := (activeBlockReg N M aleph).basisOutcomeProjector 0
    0 < (1 : ℝ) ∧ U.1ᴴ = U.1 ∧ P_blk * U.1 * P_blk =
      ((1 : ℝ) : ℂ)⁻¹ • (P_blk * (activeSysReg N M aleph).embedMatrix (0 : Operator (2 ^ (2 * N))) *
        P_blk) := by
  intro w0 U P_blk
  refine ⟨by norm_num, ?_, ?_⟩
  · have h2 : U * U = 1 := by
      apply unitary_ext_ket; intro β
      simp only [U, Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
        ket_X, Function.update_self, Function.update_idem, add_assoc, CharTwo.add_self_eq_zero,
        add_zero, Function.update_eq_self]
    exact unitary_conjTranspose_eq_self_of_mul_self U h2
  · rw [QRegister.embedMatrix_zero, Matrix.mul_zero, Matrix.zero_mul, smul_zero]
    apply matrix_ext_ket; intro β
    rw [Matrix.zero_mulVec, ← Matrix.mulVec_mulVec, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases h0 : ∀ i, β (activeBlockReg N M aleph i) = 0
    · rw [ite_eq_left h0, show U = (Circuit.X w0).eval from rfl, ket_X, ket_reg_projector_zero]
      have hne : ¬ ∀ i, Function.update β w0 (β w0 + 1) (activeBlockReg N M aleph i) = 0 := by
        intro hall
        have hi0 : activeBlockReg N M aleph ⟨0,
          by unfold thcBlockAncillasRaw; have := thcNFlat_pos N M; omega⟩ = w0 := by
          apply Fin.ext; simp [activeBlockReg, w0]
        have h1 := hall ⟨0, by unfold thcBlockAncillasRaw; have := thcNFlat_pos N M; omega⟩
        have hb0 : β w0 = 0 := by rw [← hi0]; exact h0 _
        rw [hi0, Function.update_self, hb0, zero_add] at h1
        exact one_ne_zero h1
      rw [ite_eq_right hne]
    · rw [ite_eq_right h0, Matrix.mulVec_zero, Matrix.mulVec_zero]

/-- Monotonicity of `Nat.ceil ((π * α) / (2 * εQPE))` for ALL `εQPE : ℝ` (including `εQPE ≤ 0`!). -/
theorem qpeWalkSteps_mono_raw {α₁ α₂ εQPE : ℝ} (h0 : 0 ≤ α₁) (hle : α₁ ≤ α₂) :
    Nat.ceil ((π * α₁) / (2 * εQPE)) ≤ Nat.ceil ((π * α₂) / (2 * εQPE)) := by
  by_cases hε : 0 < εQPE
  · apply Nat.ceil_mono
    exact div_le_div_of_nonneg_right (mul_le_mul_of_nonneg_left hle Real.pi_pos.le) (by linarith)
  · have hnonpos : (π * α₁) / (2 * εQPE) ≤ 0 := by
      have hnum : 0 ≤ π * α₁ := mul_nonneg Real.pi_pos.le h0
      have hden : 2 * εQPE ≤ 0 := by linarith
      exact div_nonpos_of_nonneg_of_nonpos hnum hden
    rw [Nat.ceil_eq_zero.mpr hnonpos]
    exact Nat.zero_le _

/-! ### Part 2: Full Bundled Register Layout & Non-Degenerate Circuit Assembly -/

/-- Bundled disjoint register layout mapping `(rActive, rScratch, rCat)` to all PREPARE, QROAM,
alias, and SELECT slices. -/
structure THCFullLayout (N M aleph beth n : ℕ) where
  /-- Active register containing system wires and block-encoding ancillas. -/
  rActive : QRegister (2 * N + thcBlockAncillasRaw N M aleph) n
  /-- Clean scratch ancilla register restored to `|0⟩`. -/
  rScratch : QRegister (thcScratchAncillasRaw N M aleph beth) n
  /-- Phase-gradient catalyst register. -/
  rCat : QRegister (thcCatalystQubitsRaw beth) n
  hsc : rScratch.DisjointWires rCat
  hdisj : rActive.DisjointWires (rScratch.concat rCat hsc)

namespace THCFullLayout

variable {N M aleph beth n : ℕ} (L : THCFullLayout N M aleph beth n)

theorem has : L.rActive.DisjointWires L.rScratch := by
  rw [QRegister.disjoint_iff]; intro i j
  have h := L.hdisj.ne i (Fin.castAdd (thcCatalystQubitsRaw beth) j)
  simpa only [QRegister.concat_apply_left] using h

theorem hac : L.rActive.DisjointWires L.rCat := by
  rw [QRegister.disjoint_iff]; intro i j
  have h := L.hdisj.ne i (Fin.natAdd (thcScratchAncillasRaw N M aleph beth) j)
  simpa only [QRegister.concat_apply_right] using h

omit L in
theorem hnFlat_eq (_ : THCFullLayout N M aleph beth n) :
    (thcNFlat N M - 1) + 1 = thcNFlat N M := by
  have := thcNFlat_pos N M; omega

omit L in
theorem hflat_split (_ : THCFullLayout N M aleph beth n) :
    thcRFlat N M + thcDHiFlat N M = (thcRuFlat N M + 1) + thcDHiUFlat N M := by
  simp only [thcRFlat, thcDHiFlat, thcRuFlat, thcDHiUFlat, min_def]
  have := thcNFlat_pos N M; split_ifs <;> omega

omit L in
theorem hflat_du_le (_ : THCFullLayout N M aleph beth n) :
    thcDHiUFlat N M ≤ thcDHiFlat N M := by
  simp only [thcRFlat, thcDHiFlat, thcRuFlat, thcDHiUFlat, min_def]
  have := thcNFlat_pos N M; split_ifs <;> omega

omit L in
theorem hnFlat_eq_rd (_ : THCFullLayout N M aleph beth n) :
    (thcNFlat N M - 1) + 1 = thcRFlat N M + thcDHiFlat N M := by
  simp only [thcRFlat, thcDHiFlat, min_def]
  have := thcNFlat_pos N M; split_ifs <;> omega

omit L in
theorem hang_split (_ : THCFullLayout N M aleph beth n) :
    thcAOrb N M = (thcRuAng N M + 1) + thcDHiUAng N M := by
  simp only [thcRuAng, thcDHiUAng, min_def]
  have := thcAOrb_pos N M; split_ifs <;> omega

omit L in
theorem hbCat_eq (_ : THCFullLayout N M aleph beth n) :
    thcCatalystQubitsRaw beth = (thcBCat beth - 1) + 1 := by
  unfold thcCatalystQubitsRaw; have := thcBCat_ge beth; omega

omit L in
theorem hpool_ge_qroam (_ : THCFullLayout N M aleph beth n) :
    thcPoolQroam N M aleph ≤ thcPoolMid N M aleph beth := le_max_left _ _

omit L in
theorem hpool_ge_mid (_ : THCFullLayout N M aleph beth n) :
    1 + max (aleph + 1) (thcScrSel N M beth) ≤ thcPoolMid N M aleph beth := le_max_right _ _

theorem hpoolTail_ge_lt (L : THCFullLayout N M aleph beth n) :
    aleph + 1 ≤ thcPoolMid N M aleph beth - 1 := by
  have h1 := L.hpool_ge_mid; have h2 := le_max_left (aleph + 1) (thcScrSel N M beth); omega

theorem hpoolTail_ge_sel (L : THCFullLayout N M aleph beth n) :
    thcScrSel N M beth ≤ thcPoolMid N M aleph beth - 1 := by
  have h1 := L.hpool_ge_mid; have h2 := le_max_right (aleph + 1) (thcScrSel N M beth); omega

omit L in
theorem hscr_ge_aa (_ : THCFullLayout N M aleph beth n) :
    thcNeedAA N M beth ≤ thcScratchAncillasRaw N M aleph beth := le_max_left _ _

omit L in
theorem hscr_ge_wp (_ : THCFullLayout N M aleph beth n) :
    thcWQroam N M aleph + thcPoolMid N M aleph beth ≤ thcScratchAncillasRaw N M aleph beth :=
  le_max_right _ _

/-- Mapped PREPARE active ancilla bundle `P = (activePrepRegs).map rActive`. -/
noncomputable def prep : PrepRegs (thcNFlat N M - 1) aleph n :=
  (activePrepRegs N M aleph).map L.rActive

/-- Mapped `2 * N` system register `rActive[0 .. 2*N)`. -/
def rSys : QRegister (2 * N) n := regMap L.rActive (activeSysReg N M aleph)

/-- Flat address register `rAddr` (`rFlat + dHiFlat = nFlat`), cast from `L.prep.rIdx`. -/
noncomputable def rAddr : QRegister (thcRFlat N M + thcDHiFlat N M) n :=
  castReg L.prep.rIdx L.hnFlat_eq_rd

/-- QROAM output register `rOut = rScratch[0 .. wQroam)`. -/
def rOut : QRegister (thcWQroam N M aleph) n :=
  regSlice L.rScratch 0 (thcWQroam N M aleph) (by have := L.hscr_ge_wp; omega)

/-- Primary alias payload slice `(μ, ν, is1b, sgn)` of `rOut`. -/
def rSelf : QRegister (2 * thcAOrb N M + 2) n :=
  regSlice L.rOut 0 (2 * thcAOrb N M + 2) (by unfold thcWQroam; omega)
/-- Alternate alias payload slice of `rOut`. -/
def rAlt : QRegister (2 * thcAOrb N M + 2) n :=
  regSlice L.rOut (2 * thcAOrb N M + 2) (2 * thcAOrb N M + 2) (by unfold thcWQroam; omega)
/-- Primary orbital index `μ` slice of `rOut`. -/
def rSelfMu : QRegister (thcAOrb N M) n :=
  regSlice L.rOut 0 (thcAOrb N M) (by unfold thcWQroam; omega)
/-- Primary orbital index `ν` slice of `rOut`. -/
def rSelfNu : QRegister (thcAOrb N M) n :=
  regSlice L.rOut (thcAOrb N M) (thcAOrb N M) (by unfold thcWQroam; omega)
/-- Primary one-body flag wire in `rOut`. -/
def wSelf1b : Wire n := wireAt L.rOut (2 * thcAOrb N M) (by unfold thcWQroam; omega)
/-- Primary sign wire in `rOut`. -/
def wSelfSgn : Wire n := wireAt L.rOut (2 * thcAOrb N M + 1) (by unfold thcWQroam; omega)
/-- Keep-threshold slice of `rOut`. -/
def rKeep : QRegister aleph n :=
  regSlice L.rOut (4 * thcAOrb N M + 4) aleph (by unfold thcWQroam; omega)

/-- Recycled pool `rPool = rScratch[wQroam .. wQroam + poolMid)`. -/
def rPool : QRegister (thcPoolMid N M aleph beth) n :=
  regSlice L.rScratch (thcWQroam N M aleph) (thcPoolMid N M aleph beth) (by
    have := L.hscr_ge_wp; omega)

-- View 1 of `rPool`: QROAM trash/oh/ancHi/anc/extra
/-- SelectSwap QROAM trash slice of `rPool`. -/
def rTrash : QRegister ((2 ^ thcRFlat N M - 1) * thcWQroam N M aleph) n :=
  regSlice L.rPool 0 ((2 ^ thcRFlat N M - 1) * thcWQroam N M aleph)
    (by
      rw [zero_add]
      exact le_trans (Nat.le_add_right _ _)
        (le_trans (Nat.le_add_right _ _) (le_trans (Nat.le_add_right _ _) L.hpool_ge_qroam)))
/-- One-hot workspace slice of `rPool` for QROAM uncomputation. -/
def rOh : QRegister (2 ^ (thcRuFlat N M + 1)) n :=
  regSlice L.rPool ((2 ^ thcRFlat N M - 1) * thcWQroam N M aleph) (2 ^ (thcRuFlat N M + 1))
    (by
      exact le_trans (Nat.le_add_right _ _) (le_trans (Nat.le_add_right _ _) L.hpool_ge_qroam))
/-- Unary-iteration high-address ancilla slice of `rPool`. -/
def rAncHi : QRegister (thcDHiFlat N M) n :=
  regSlice L.rPool ((2 ^ thcRFlat N M - 1) * thcWQroam N M aleph + 2 ^ (thcRuFlat N M +
    1)) (thcDHiFlat N M)
    (by exact le_trans (Nat.le_add_right _ _) L.hpool_ge_qroam)
/-- Single clean ancilla wire for QROAM SelectSwap. -/
def ancQ : Wire n :=
  wireAt L.rPool ((2 ^ thcRFlat N M - 1) * thcWQroam N M aleph + 2 ^ (thcRuFlat N M + 1) +
    thcDHiFlat N M)
    (by have := L.hpool_ge_qroam; unfold thcPoolQroam at this; omega)
/-- Remaining clean scratch slice of `rPool` beyond `rPoolQroam`. -/
def rExtra : QRegister (thcPoolMid N M aleph beth - thcPoolQroam N M aleph) n :=
  regSlice L.rPool (thcPoolQroam N M aleph) (thcPoolMid N M aleph beth - thcPoolQroam N M aleph)
    (by have := L.hpool_ge_qroam; omega)

-- View 2 of `rPool`: `wFlip = rPool[0]` + `rPoolTail = rPool[1 .. poolMid)`
/-- Alias-comparison output flip wire at `rPool[0]`. -/
def wFlip : Wire n := wireAt L.rPool 0 (by have := L.hpool_ge_mid; omega)
/-- Clean scratch tail `rPool[1 .. poolMid)` reused across stages. -/
def rPoolTail : QRegister (thcPoolMid N M aleph beth - 1) n :=
  regSlice L.rPool 1 (thcPoolMid N M aleph beth - 1) (by have := L.hpool_ge_mid; omega)
/-- Carry-in wire for the alias comparator. -/
def cInLt : Wire n := wireAt L.rPoolTail 0 (by have := L.hpoolTail_ge_lt; omega)
/-- Carry workspace register for the alias comparator. -/
def rLtCarry : QRegister aleph n :=
    regSlice L.rPoolTail 1 aleph (by have := L.hpoolTail_ge_lt; omega)

-- View 2b inside `rPoolTail`: `THCSelectRegs` scratch wires!
/-- Temporary scratch wire allocated to SELECT. -/
def wTmpSel : Wire n := wireAt L.rPoolTail 0 (by
  have h := L.hpoolTail_ge_sel; unfold thcScrSel at h
  linarith [Nat.zero_le ((N - 1) * (beth - 1)), Nat.zero_le (2 ^ (thcRuAng N M + 1)),
    Nat.zero_le (thcAOrb N M), Nat.zero_le (beth - 1)])
/-- Enable scratch wire allocated to SELECT. -/
def wEnSel : Wire n := wireAt L.rPoolTail 1 (by
  have h := L.hpoolTail_ge_sel; unfold thcScrSel at h
  linarith [Nat.zero_le ((N - 1) * (beth - 1)), Nat.zero_le (2 ^ (thcRuAng N M + 1)),
    Nat.zero_le (thcAOrb N M), Nat.zero_le (beth - 1)])
/-- Loaded Givens angles register allocated to SELECT. -/
def rAngAllSel : QRegister ((N - 1) * (beth - 1)) n :=
  regSlice L.rPoolTail 2 ((N - 1) * (beth - 1)) (by
    have h := L.hpoolTail_ge_sel; unfold thcScrSel at h
    linarith [Nat.zero_le ((N - 1) * (beth - 1)), Nat.zero_le (2 ^ (thcRuAng N M + 1)),
      Nat.zero_le (thcAOrb N M), Nat.zero_le (beth - 1)])
/-- One-hot register allocated to SELECT angle QROM. -/
def rOhSel : QRegister (2 ^ (thcRuAng N M + 1)) n :=
  regSlice L.rPoolTail (2 + (N - 1) * (beth - 1)) (2 ^ (thcRuAng N M + 1))
    (by have h := L.hpoolTail_ge_sel; unfold thcScrSel at h; linarith)
/-- Unary-iteration ancilla register allocated to SELECT angle QROM. -/
def rAncsSel : QRegister (thcAOrb N M) n :=
  regSlice L.rPoolTail (2 + (N - 1) * (beth - 1) + 2 ^ (thcRuAng N M + 1)) (thcAOrb N M)
    (by have h := L.hpoolTail_ge_sel; unfold thcScrSel at h; linarith)
/-- Carry register allocated to SELECT Givens rotations. -/
def rCarrySel : QRegister (beth - 1) n :=
  regSlice L.rPoolTail (2 + (N - 1) * (beth - 1) + 2 ^ (thcRuAng N M + 1) + thcAOrb N M) (beth - 1)
    (by have h := L.hpoolTail_ge_sel; unfold thcScrSel at h; linarith)
/-- MSB scratch wire allocated to SELECT. -/
def wMsbSel : Wire n :=
  wireAt L.rPoolTail (2 + (N - 1) * (beth - 1) + 2 ^ (thcRuAng N M + 1) + thcAOrb N M + (beth - 1))
    (by have h := L.hpoolTail_ge_sel; unfold thcScrSel at h; linarith)

/-- Exact scratch-index formula for every sub-wire inside `rScratch`. -/
theorem rOut_eq (i : Fin (thcWQroam N M aleph)) : L.rOut i = L.rScratch ⟨i.val,
    by have := L.hscr_ge_wp; omega⟩ := by
  simp [rOut, regSlice_apply]

theorem rPool_eq (i : Fin (thcPoolMid N M aleph beth)) :
    L.rPool i = L.rScratch ⟨thcWQroam N M aleph + i.val, by have := L.hscr_ge_wp; omega⟩ := by
  simp [rPool, regSlice_apply]

theorem rPoolTail_eq (i : Fin (thcPoolMid N M aleph beth - 1)) :
    L.rPoolTail i = L.rScratch ⟨thcWQroam N M aleph + 1 + i.val,
      by have := L.hscr_ge_wp; have := L.hpool_ge_mid; omega⟩ := by
  simp only [rPoolTail, regSlice_apply, rPool_eq]; congr 1; apply Fin.ext; dsimp; omega

theorem rActive_not_mem_rScratch (i : Fin (2 * N + thcBlockAncillasRaw N M aleph)) :
    L.rActive i ∉ L.rScratch.image := fun hm ↦ by
  rw [QRegister.mem_image] at hm; rcases hm with ⟨j, hj⟩; exact L.has.ne i j hj.symm

theorem rActive_not_mem_rCat (i : Fin (2 * N + thcBlockAncillasRaw N M aleph)) :
    L.rActive i ∉ L.rCat.image := fun hm ↦ by
  rw [QRegister.mem_image] at hm; rcases hm with ⟨j, hj⟩; exact L.hac.ne i j hj.symm

theorem rScratch_not_mem_rCat (i : Fin (thcScratchAncillasRaw N M aleph beth)) :
    L.rScratch i ∉ L.rCat.image := fun hm ↦ by
  rw [QRegister.mem_image] at hm; rcases hm with ⟨j, hj⟩; exact L.hsc.ne i j hj.symm

/-- Canonical `THCSelectRegs` instance wired inside `L`! -/
noncomputable def selRegs :
    THCSelectRegs N beth (thcCatalystQubitsRaw beth) (thcAOrb N M) (thcRuAng N M)
      (thcDHiUAng N M) n :=
  let nFlat := thcNFlat N M
  let aOrb := thcAOrb N M
  let wQ := thcWQroam N M aleph
  let sAng := (N - 1) * (beth - 1)
  let sOh := 2 ^ (thcRuAng N M + 1)
  let tagFn : Wire n → ℕ := fun q ↦
    if h1 : ∃ i, L.rActive i = q then
      let k := (Classical.choose h1).val
      if k < 2 * N then 0
      else if k = 2 * N + nFlat then 7
      else if k = 2 * N + nFlat + 1 + aleph then 3
      else if k = 2 * N + nFlat + 1 + aleph + 1 then 4
      else if k = 2 * N + nFlat + 1 + aleph + 2 then 5
      else 100
    else if h2 : ∃ i, L.rScratch i = q then
      let k := (Classical.choose h2).val
      if k < aOrb then 1
      else if k < 2 * aOrb then 2
      else if k = 2 * aOrb then 6
      else if k = 2 * aOrb + 1 then 8
      else if k = wQ + 1 then 10
      else if k = wQ + 2 then 11
      else if wQ + 3 ≤ k ∧ k < wQ + 3 + sAng then 12
      else if wQ + 3 + sAng ≤ k ∧ k < wQ + 3 + sAng + sOh then 13
      else if wQ + 3 + sAng + sOh ≤ k ∧ k < wQ + 3 + sAng + sOh + aOrb then 14
      else if wQ + 3 + sAng + sOh + aOrb ≤ k ∧ k < wQ + 3 + sAng + sOh + aOrb + (beth - 1) then 15
      else if k = wQ + 3 + sAng + sOh + aOrb + (beth - 1) then 16
      else 100
    else if ∃ i, L.rCat i = q then 9
    else 100
  have htag_act : ∀ i : Fin (2 * N + thcBlockAncillasRaw N M aleph),
      tagFn (L.rActive i) =
        if i.val < 2 * N then 0
        else if i.val = 2 * N + nFlat then 7
        else if i.val = 2 * N + nFlat + 1 + aleph then 3
        else if i.val = 2 * N + nFlat + 1 + aleph + 1 then 4
        else if i.val = 2 * N + nFlat + 1 + aleph + 2 then 5
        else 100 := fun i ↦ by
    dsimp only [tagFn]
    have h1 : ∃ j, L.rActive j = L.rActive i := ⟨i, rfl⟩
    rw [dite_eq_left h1, L.rActive.wires.injective (Classical.choose_spec h1)]
  have htag_scr : ∀ i : Fin (thcScratchAncillasRaw N M aleph beth),
      tagFn (L.rScratch i) =
        if i.val < aOrb then 1
        else if i.val < 2 * aOrb then 2
        else if i.val = 2 * aOrb then 6
        else if i.val = 2 * aOrb + 1 then 8
        else if i.val = wQ + 1 then 10
        else if i.val = wQ + 2 then 11
        else if wQ + 3 ≤ i.val ∧ i.val < wQ + 3 + sAng then 12
        else if wQ + 3 + sAng ≤ i.val ∧ i.val < wQ + 3 + sAng + sOh then 13
        else if wQ + 3 + sAng + sOh ≤ i.val ∧ i.val < wQ + 3 + sAng + sOh + aOrb then 14
        else if wQ + 3 + sAng + sOh + aOrb ≤ i.val ∧ i.val < wQ + 3 + sAng + sOh + aOrb +
          (beth - 1) then 15
        else if i.val = wQ + 3 + sAng + sOh + aOrb + (beth - 1) then 16
        else 100 := fun i ↦ by
    dsimp only [tagFn]
    have h1 : ¬ ∃ j, L.rActive j = L.rScratch i := fun ⟨j, hj⟩ ↦ L.has.ne j i hj
    have h2 : ∃ j, L.rScratch j = L.rScratch i := ⟨i, rfl⟩
    rw [dite_eq_right h1, dite_eq_left h2, L.rScratch.wires.injective (Classical.choose_spec h2)]
  have htag_cat : ∀ i : Fin (thcCatalystQubitsRaw beth), tagFn (L.rCat i) = 9 := fun i ↦ by
    dsimp only [tagFn]
    have h1 : ¬ ∃ j, L.rActive j = L.rCat i := fun ⟨j, hj⟩ ↦ L.hac.ne j i hj
    have h2 : ¬ ∃ j, L.rScratch j = L.rCat i := fun ⟨j, hj⟩ ↦ L.hsc.ne j i hj
    have h3 : ∃ j, L.rCat j = L.rCat i := ⟨i, rfl⟩
    rw [dite_eq_right h1, dite_eq_right h2, ite_eq_left h3]
  have haOrb_pos : 1 ≤ aOrb := thcAOrb_pos N M
  have hwQ_eq : wQ = 4 * aOrb + aleph + 4 := rfl
  have hwQ_id : thcWQroam N M aleph = wQ := rfl
  have haOrb_id : thcAOrb N M = aOrb := rfl
  have hsAng_id : (N - 1) * (beth - 1) = sAng := rfl
  have hsOh_id : 2 ^ (thcRuAng N M + 1) = sOh := rfl
  have hsAng_nn : 0 ≤ sAng := Nat.zero_le _
  have hsOh_nn : 0 ≤ sOh := Nat.zero_le _
  have hbm_nn : 0 ≤ beth - 1 := Nat.zero_le _
  have hal_nn : 0 ≤ aleph := Nat.zero_le _
  { hb := thcBCat_ge_beth beth
    hb_pos := by unfold thcCatalystQubitsRaw; have := thcBCat_ge beth; omega
    hsplit := L.hang_split
    rSys := L.rSys
    rMu := L.rSelfMu
    rNu := L.rSelfNu
    wSigma := L.prep.wSigma
    wTau := L.prep.wTau
    wSw := L.prep.wSw
    wIs1b := L.wSelf1b
    wGood := L.prep.wOk
    wSgn := L.wSelfSgn
    rCat := L.rCat
    wTmp := L.wTmpSel
    wEn := L.wEnSel
    rAngAll := L.rAngAllSel
    rOh := L.rOhSel
    rAncs := L.rAncsSel
    rCarry := L.rCarrySel
    wMsb := L.wMsbSel
    tag := tagFn
    ht_sys := fun i ↦ by
      dsimp only [rSys]; rw [regMap_apply, htag_act]
      have hv : (activeSysReg N M aleph i).val = i.val := by simp [activeSysReg]
      rw [hv, ite_eq_left i.isLt]
    ht_mu := fun i ↦ by
      dsimp only [rSelfMu]; rw [regSlice_apply, L.rOut_eq, htag_scr]
      dsimp only; rw [ite_eq_left (by have := i.isLt; omega)]
    ht_nu := fun i ↦ by
      dsimp only [rSelfNu]; rw [regSlice_apply, L.rOut_eq, htag_scr]
      dsimp only; have := i.isLt; rw [ite_eq_right (by omega), ite_eq_left (by omega)]
    ht_sigma := by
      dsimp only [prep, PrepRegs.map]; rw [htag_act]
      have hv : ((activePrepRegs N M aleph).wSigma).val = 2 * N + nFlat + 1 + aleph := by
        simp [activePrepRegs, wireAt, nFlat]
      rw [hv, ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_left rfl]
    ht_tau := by
      dsimp only [prep, PrepRegs.map]; rw [htag_act]
      have hv : ((activePrepRegs N M aleph).wTau).val = 2 * N + nFlat + 1 + aleph + 1 := by
        simp [activePrepRegs, wireAt, nFlat]
      rw [hv, ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
        ite_eq_left rfl]
    ht_sw := by
      dsimp only [prep, PrepRegs.map]; rw [htag_act]
      have hv : ((activePrepRegs N M aleph).wSw).val = 2 * N + nFlat + 1 + aleph + 2 := by
        simp [activePrepRegs, wireAt, nFlat]
      rw [hv, ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
        ite_eq_right (by omega), ite_eq_left rfl]
    ht_is1b := by
      dsimp only [wSelf1b]; rw [wireAt, L.rOut_eq, htag_scr]; dsimp only
      rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_left rfl]
    ht_good := by
      dsimp only [prep, PrepRegs.map]; rw [htag_act]
      have hv : ((activePrepRegs N M aleph).wOk).val = 2 * N + nFlat := by
        simp [activePrepRegs, wireAt, nFlat]
      rw [hv, ite_eq_right (by omega), ite_eq_left rfl]
    ht_sgn := by
      dsimp only [wSelfSgn]; rw [wireAt, L.rOut_eq, htag_scr]; dsimp only
      rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
        ite_eq_left rfl]
    ht_cat := htag_cat
    ht_tmp := by
      dsimp only [wTmpSel]; rw [wireAt, L.rPoolTail_eq, htag_scr]; dsimp only
      simp only [hwQ_id]
      rw [ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by linarith),
        ite_eq_right (by linarith),
        ite_eq_left trivial]
    ht_en := by
      dsimp only [wEnSel]; rw [wireAt, L.rPoolTail_eq, htag_scr]; dsimp only
      simp only [hwQ_id]
      rw [ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by linarith),
        ite_eq_right (by linarith),
        ite_eq_right (by linarith), ite_eq_left trivial]
    ht_ang := fun i ↦ by
      dsimp only [rAngAllSel]; rw [regSlice_apply, L.rPoolTail_eq, htag_scr]
      dsimp only; have hi := i.isLt; have hi0 := Nat.zero_le i.val
      simp only [hwQ_id, hsAng_id] at hi ⊢
      rw [ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by linarith),
        ite_eq_right (by linarith),
        ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_left ⟨by linarith,
          by linarith⟩]
    ht_oh := fun i ↦ by
      dsimp only [rOhSel]; rw [regSlice_apply, L.rPoolTail_eq, htag_scr]
      dsimp only; have hi := i.isLt; have hi0 := Nat.zero_le i.val
      simp only [hwQ_id, hsAng_id, hsOh_id] at hi ⊢
      rw [ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by linarith),
        ite_eq_right (by linarith),
        ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by intro h; linarith),
        ite_eq_left ⟨by linarith, by linarith⟩]
    ht_ancs := fun i ↦ by
      dsimp only [rAncsSel]; rw [regSlice_apply, L.rPoolTail_eq, htag_scr]
      dsimp only; have hi := i.isLt; have hi0 := Nat.zero_le i.val
      simp only [hwQ_id, haOrb_id, hsAng_id, hsOh_id] at hi ⊢
      rw [ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by linarith),
        ite_eq_right (by linarith),
        ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by intro h; linarith),
        ite_eq_right (by intro h; linarith), ite_eq_left ⟨by linarith, by linarith⟩]
    ht_carry := fun i ↦ by
      dsimp only [rCarrySel]; rw [regSlice_apply, L.rPoolTail_eq, htag_scr]
      dsimp only; have hi := i.isLt; have hi0 := Nat.zero_le i.val
      simp only [hwQ_id, haOrb_id, hsAng_id, hsOh_id] at hi ⊢
      rw [ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by linarith),
        ite_eq_right (by linarith),
        ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by intro h; linarith),
        ite_eq_right (by intro h; linarith), ite_eq_right (by intro h; linarith),
        ite_eq_left ⟨by linarith, by linarith⟩]
    ht_msb := by
      dsimp only [wMsbSel]; rw [wireAt, L.rPoolTail_eq, htag_scr]; dsimp only
      simp only [hwQ_id, haOrb_id, hsAng_id, hsOh_id]
      rw [ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by linarith),
        ite_eq_right (by linarith),
        ite_eq_right (by linarith), ite_eq_right (by linarith), ite_eq_right (by intro h; linarith),
        ite_eq_right (by intro h; linarith), ite_eq_right (by intro h; linarith),
        ite_eq_right (by intro h; linarith), ite_eq_left (by ring)] }

/-- Clean disjointness helpers between `L.prep`, `L.rOut`, `L.rPool`, `L.rScratch`, `L.rCat`. -/
theorem prep_W_disjoint_rScratch : Disjoint L.prep.wPrep L.rScratch.image :=
  Finset.disjoint_left.mpr fun q hq hm ↦ by
    have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive hq
    rw [QRegister.mem_image] at ha hm; rcases ha with ⟨i, rfl⟩; rcases hm with ⟨j, hj⟩
    exact L.has.ne i j hj.symm

theorem prep_W_disjoint_rCat : Disjoint L.prep.wPrep L.rCat.image :=
  Finset.disjoint_left.mpr fun q hq hm ↦ by
    have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive hq
    rw [QRegister.mem_image] at ha hm; rcases ha with ⟨i, rfl⟩; rcases hm with ⟨j, hj⟩
    exact L.hac.ne i j hj.symm

theorem active_disjoint_slice {off len : ℕ} (hle : off + len ≤ thcScratchAncillasRaw N M aleph beth)
    {k : ℕ} (rA : QRegister k n) (hsub : rA.image ⊆ L.rActive.image) :
    rA.DisjointWires (regSlice L.rScratch off len hle) := by
  rw [QRegister.disjoint_iff]; intro i j heq
  have ha := hsub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
  rw [QRegister.mem_image] at ha; rcases ha with ⟨ia, hia⟩
  rw [regSlice_apply] at heq
  exact L.has.ne ia ⟨off + j.val, by omega⟩ (hia.trans heq)

theorem rSelf_disjoint_rAlt : L.rSelf.DisjointWires L.rAlt :=
  regSlice_disjoint L.rOut 0 (2 * thcAOrb N M + 2) (2 * thcAOrb N M + 2) (2 * thcAOrb N M + 2)
    (by unfold thcWQroam; omega) (by unfold thcWQroam; omega) (Or.inl (by omega))

theorem rOut_disjoint_rPool : L.rOut.DisjointWires L.rPool :=
  regSlice_disjoint L.rScratch 0 (thcWQroam N M aleph) (thcWQroam N M aleph)
    (thcPoolMid N M aleph beth)
    (by have := L.hscr_ge_wp; omega) (by have := L.hscr_ge_wp; omega) (Or.inl (by omega))

theorem rOut_sub_rScratch : L.rOut.image ⊆ L.rScratch.image :=
  regSlice_image_subset L.rScratch 0 (thcWQroam N M aleph) _

theorem rPool_sub_rScratch : L.rPool.image ⊆ L.rScratch.image :=
  regSlice_image_subset L.rScratch (thcWQroam N M aleph) (thcPoolMid N M aleph beth) _

theorem rPoolTail_sub_rPool : L.rPoolTail.image ⊆ L.rPool.image :=
  regSlice_image_subset L.rPool 1 (thcPoolMid N M aleph beth - 1) _

theorem rSelf_sub_rOut : L.rSelf.image ⊆ L.rOut.image :=
  regSlice_image_subset L.rOut 0 (2 * thcAOrb N M + 2) _

theorem rAlt_sub_rOut : L.rAlt.image ⊆ L.rOut.image :=
  regSlice_image_subset L.rOut (2 * thcAOrb N M + 2) (2 * thcAOrb N M + 2) _

theorem rKeep_sub_rOut : L.rKeep.image ⊆ L.rOut.image :=
  regSlice_image_subset L.rOut (4 * thcAOrb N M + 4) aleph _

theorem rSelf_eq (i : Fin (2 * thcAOrb N M + 2)) :
    L.rSelf i = L.rOut ⟨i.val, by unfold thcWQroam; omega⟩ := by
  simp [rSelf, regSlice_apply]

theorem rAlt_eq (i : Fin (2 * thcAOrb N M + 2)) :
    L.rAlt i = L.rOut ⟨2 * thcAOrb N M + 2 + i.val, by unfold thcWQroam; omega⟩ := by
  simp [rAlt, regSlice_apply]

theorem rKeep_eq (i : Fin aleph) :
    L.rKeep i = L.rOut ⟨4 * thcAOrb N M + 4 + i.val, by unfold thcWQroam; omega⟩ := by
  simp [rKeep, regSlice_apply]

theorem rTrash_sub_rPool : L.rTrash.image ⊆ L.rPool.image := regSlice_image_subset L.rPool 0 _ _
theorem rOh_sub_rPool : L.rOh.image ⊆ L.rPool.image := regSlice_image_subset L.rPool _ _ _
theorem rAncHi_sub_rPool : L.rAncHi.image ⊆ L.rPool.image := regSlice_image_subset L.rPool _ _ _
theorem ancQ_mem_rPool : L.ancQ ∈ L.rPool.image := wireAt_mem_image L.rPool _ _
theorem rExtra_sub_rPool : L.rExtra.image ⊆ L.rPool.image := regSlice_image_subset L.rPool _ _ _

theorem rTrash_disjoint_rOh : L.rTrash.DisjointWires L.rOh :=
  regSlice_disjoint L.rPool 0 _ _ _ _ _ (Or.inl (Nat.zero_add _).le)

theorem rTrash_disjoint_rAncHi : L.rTrash.DisjointWires L.rAncHi :=
  regSlice_disjoint L.rPool 0 _ _ _ _ _ (Or.inl (by rw [zero_add]; exact Nat.le_add_right _ _))

theorem ancQ_not_mem_rTrash : L.ancQ ∉ L.rTrash.image :=
  wireAt_not_mem_regSlice L.rPool _ 0 _ _ _
    (Or.inr (by rw [zero_add]; exact le_trans (Nat.le_add_right _ _) (Nat.le_add_right _ _)))

theorem rTrash_disjoint_rExtra : L.rTrash.DisjointWires L.rExtra :=
  regSlice_disjoint L.rPool 0 _ _ _ _ _
    (Or.inl (by
      rw [zero_add]; unfold thcPoolQroam
      exact le_trans (Nat.le_add_right _ _) (le_trans
        (Nat.le_add_right _ _) (Nat.le_add_right _ _))))

theorem rOh_disjoint_rAncHi : L.rOh.DisjointWires L.rAncHi :=
  regSlice_disjoint L.rPool _ _ _ _ _ _ (Or.inl le_rfl)

theorem ancQ_not_mem_rOh : L.ancQ ∉ L.rOh.image :=
  wireAt_not_mem_regSlice L.rPool _ _ _ _ _ (Or.inr (Nat.le_add_right _ _))

theorem rOh_disjoint_rExtra : L.rOh.DisjointWires L.rExtra :=
  regSlice_disjoint L.rPool _ _ _ _ _ _
    (Or.inl (by unfold thcPoolQroam; exact le_trans (Nat.le_add_right _ _) (Nat.le_add_right _ _)))

theorem ancQ_not_mem_rAncHi : L.ancQ ∉ L.rAncHi.image :=
  wireAt_not_mem_regSlice L.rPool _ _ _ _ _ (Or.inr le_rfl)

theorem rAncHi_disjoint_rExtra : L.rAncHi.DisjointWires L.rExtra :=
  regSlice_disjoint L.rPool _ _ _ _ _ _
    (Or.inl (by unfold thcPoolQroam; exact Nat.le_add_right _ _))

theorem ancQ_not_mem_rExtra : L.ancQ ∉ L.rExtra.image :=
  wireAt_not_mem_regSlice L.rPool _ _ _ _ _ (Or.inl
    (by unfold thcPoolQroam; exact Nat.lt_succ_self _))

/-- Helper: `rScrFull` of `L.selRegs` is contained inside `L.rPoolTail.image`! -/
theorem selRegs_rScrFull_sub_rPoolTail : L.selRegs.rScrFull.image ⊆ L.rPoolTail.image :=
    fun q hm ↦ by
  rw [QRegister.mem_image] at hm; rcases hm with ⟨idx, rfl⟩
  refine Fin.addCases (fun _ ↦ ?_) (fun idx1 ↦ ?_) idx
  · simp only [THCSelectRegs.rScrFull, QRegister.concat_apply_left, QRegister.singleton_apply]
    exact wireAt_mem_image L.rPoolTail 0 _
  · simp only [THCSelectRegs.rScrFull, QRegister.concat_apply_right]
    refine Fin.addCases (fun _ ↦ ?_) (fun idx2 ↦ ?_) idx1
    · simp only [THCSelectRegs.rScrEn, QRegister.concat_apply_left, QRegister.singleton_apply]
      exact wireAt_mem_image L.rPoolTail 1 _
    · simp only [THCSelectRegs.rScrEn, QRegister.concat_apply_right]
      refine Fin.addCases (fun i ↦ ?_) (fun idx3 ↦ ?_) idx2
      · simp only [THCSelectRegs.rScrOrb, QRegister.concat_apply_left]
        exact regSlice_image_subset L.rPoolTail 2 ((N - 1) * (beth - 1)) _
          ((QRegister.mem_image L.rAngAllSel _).mpr ⟨i, rfl⟩)
      · simp only [THCSelectRegs.rScrOrb, QRegister.concat_apply_right]
        refine Fin.addCases (fun idx4 ↦ ?_) (fun idx5 ↦ ?_) idx3
        · simp only [THCSelectRegs.rRestOrb, QRegister.concat_apply_left]
          refine Fin.addCases (fun i ↦ ?_) (fun i ↦ ?_) idx4
          · simp only [QRegister.concat_apply_left]
            exact regSlice_image_subset L.rPoolTail _ _ _ ((QRegister.mem_image L.rOhSel _).mpr ⟨i,
              rfl⟩)
          · simp only [QRegister.concat_apply_right]
            exact regSlice_image_subset L.rPoolTail _ _ _ ((QRegister.mem_image L.rAncsSel _).mpr
              ⟨i, rfl⟩)
        · simp only [THCSelectRegs.rRestOrb, QRegister.concat_apply_right]
          refine Fin.addCases (fun i ↦ ?_) (fun _ ↦ ?_) idx5
          · simp only [THCSelectRegs.rExtra, QRegister.concat_apply_left]
            exact regSlice_image_subset L.rPoolTail _ _ _ ((QRegister.mem_image L.rCarrySel _).mpr
              ⟨i, rfl⟩)
          · simp only [THCSelectRegs.rExtra, QRegister.concat_apply_right,
              QRegister.singleton_apply]
            exact wireAt_mem_image L.rPoolTail _ _

theorem cInLt_mem_rPoolTail : L.cInLt ∈ L.rPoolTail.image := wireAt_mem_image L.rPoolTail 0 _
theorem wFlip_mem_rPool : L.wFlip ∈ L.rPool.image := wireAt_mem_image L.rPool 0 _
theorem rLtCarry_sub_rPoolTail : L.rLtCarry.image ⊆ L.rPoolTail.image :=
    regSlice_image_subset L.rPoolTail 1 aleph _
theorem wMsbSel_mem_rPoolTail : L.wMsbSel ∈ L.rPoolTail.image := wireAt_mem_image L.rPoolTail _ _
theorem wFlip_not_mem_rPoolTail : L.wFlip ∉ L.rPoolTail.image :=
  wireAt_not_mem_regSlice L.rPool 0 1 (thcPoolMid N M aleph beth - 1) _ _ (Or.inl (by omega))

theorem rCoin_sub_rActive : L.prep.rCoin.image ⊆ L.rActive.image :=
  fun q hq ↦ PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive (by
    rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩; exact L.prep.coin_mem_W i)

/-- Middle alias-compare + alias-swap + SELECT circuit `P_mid`! -/
noncomputable def midDyn (v : Var)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) : DynamicCircuit Var n :=
  let P_lt := ltReg0Dyn v L.cInLt L.wFlip L.prep.rCoin L.rKeep L.rLtCarry
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have h1 := L.rCoin_sub_rActive ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      have h2 :=
        L.rOut_sub_rScratch (L.rKeep_sub_rOut ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨ia, ha⟩; rcases h2 with ⟨is, hs⟩
      exact L.has.ne ia is (ha.trans hs.symm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have h1 := L.rCoin_sub_rActive ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      have h2 := L.rPool_sub_rScratch (L.rPoolTail_sub_rPool
        (L.rLtCarry_sub_rPoolTail ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩)))
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨ia, ha⟩; rcases h2 with ⟨is, hs⟩
      exact L.has.ne ia is (ha.trans hs.symm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have h1 := L.rKeep_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      have h2 := L.rPoolTail_sub_rPool
        (L.rLtCarry_sub_rPoolTail ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (fun hm ↦ by
      have h1 := L.rCoin_sub_rActive hm
      have h2 := L.rPool_sub_rScratch (L.rPoolTail_sub_rPool L.cInLt_mem_rPoolTail)
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨ia, ha⟩; rcases h2 with ⟨is, hs⟩
      exact L.has.ne ia is (ha.trans hs.symm))
    (fun hm ↦ by
      have h1 := L.rKeep_sub_rOut hm
      have h2 := L.rPoolTail_sub_rPool L.cInLt_mem_rPoolTail
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (wireAt_not_mem_regSlice L.rPoolTail 0 1 aleph _ _ (Or.inl (by omega)))
    (fun hm ↦ by
      have h1 := L.rCoin_sub_rActive hm
      have h2 := L.rPool_sub_rScratch L.wFlip_mem_rPool
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨ia, ha⟩; rcases h2 with ⟨is, hs⟩
      exact L.has.ne ia is (ha.trans hs.symm))
    (fun hm ↦ by
      have h1 := L.rKeep_sub_rOut hm
      have h2 := L.wFlip_mem_rPool
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (fun hm ↦ L.wFlip_not_mem_rPoolTail (L.rLtCarry_sub_rPoolTail hm))
    (fun heq ↦ L.wFlip_not_mem_rPoolTail (heq ▸ L.cInLt_mem_rPoolTail))
  let P_csw := cswapReg v L.wFlip L.rSelf L.rAlt L.wMsbSel
    (fun hm ↦ by
      have h1 := L.rSelf_sub_rOut hm; have h2 := L.wFlip_mem_rPool
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (fun hm ↦ by
      have h1 := L.rAlt_sub_rOut hm; have h2 := L.wFlip_mem_rPool
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    L.rSelf_disjoint_rAlt
    (fun heq ↦ L.wFlip_not_mem_rPoolTail (heq.symm ▸ L.wMsbSel_mem_rPoolTail))
    (fun hm ↦ by
      have h1 := L.rSelf_sub_rOut hm; have h2 := L.rPoolTail_sub_rPool L.wMsbSel_mem_rPoolTail
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (fun hm ↦ by
      have h1 := L.rAlt_sub_rOut hm; have h2 := L.rPoolTail_sub_rPool L.wMsbSel_mem_rPoolTail
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
  let P_sel := thcSelectDyn v L.selRegs (N + M) D.anglesTable
  .seq P_lt (.seq (.seq P_csw (.seq P_sel P_csw)) P_lt)

/-- QROAM-wrapped middle circuit `qroamSelectSwap ... (midDyn v D)`! -/
noncomputable def qroamMidDyn (v : Var)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) : DynamicCircuit Var n :=
  have haddr_sub : L.rAddr.image ⊆ L.rActive.image := fun q hq ↦ by
    rw [rAddr, castReg_image] at hq
    rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
    exact PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive (L.prep.idx_mem_W i)
  have hok_act : L.prep.wOk ∈ L.rActive.image :=
    PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.ok_mem_W
  have hnot_act_pool : ∀ w ∈ L.rPool.image, w ∉ L.rActive.image := fun w hw ha ↦ by
    have hs := L.rPool_sub_rScratch hw
    rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
    exact L.has.ne ia is (hia.trans his.symm)
  have hdisj_act_pool : ∀ {k₁ k₂ : ℕ} (r₁ : QRegister k₁ n) (r₂ : QRegister k₂ n),
      r₁.image ⊆ L.rActive.image → r₂.image ⊆ L.rPool.image → r₁.DisjointWires r₂ :=
        fun r₁ r₂ h1 h2 ↦ by
    rw [QRegister.disjoint_iff]; intro i j heq
    exact hnot_act_pool (r₂ j) (h2 ((QRegister.mem_image _ _).mpr ⟨j, rfl⟩))
      (heq ▸ h1 ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
  have hdisj_out_pool : ∀ {k₂ : ℕ} (r₂ : QRegister k₂ n),
    r₂.image ⊆ L.rPool.image → L.rOut.DisjointWires r₂ :=
    fun r₂ h2 ↦ by
      rw [QRegister.disjoint_iff]; intro i j heq
      have hp := h2 ((QRegister.mem_image _ _).mpr ⟨j, rfl⟩)
      rw [QRegister.mem_image] at hp; rcases hp with ⟨ip, hip⟩
      exact L.rOut_disjoint_rPool.ne i ip (heq.trans hip.symm)
  qroamSelectSwap v L.hflat_split L.hflat_du_le
    L.prep.wOk L.rAddr L.rOut L.rTrash L.rOh L.rAncHi L.ancQ
    (by rw [rAddr, castReg_image]; exact L.prep.ok_not_mem_idx)
    (fun hm ↦ by
      have hs := L.rOut_sub_rScratch hm
      rw [QRegister.mem_image] at hok_act hs; rcases hok_act with ⟨ia, ha⟩; rcases hs with ⟨is, hs⟩
      exact L.has.ne ia is (ha.trans hs.symm))
    (fun hm ↦ hnot_act_pool L.prep.wOk (regSlice_image_subset L.rPool 0 _ _ hm) hok_act)
    (fun hm ↦ hnot_act_pool L.prep.wOk (regSlice_image_subset L.rPool _ _ _ hm) hok_act)
    (fun hm ↦ hnot_act_pool L.prep.wOk (regSlice_image_subset L.rPool _ _ _ hm) hok_act)
    (fun heq ↦ hnot_act_pool L.prep.wOk (heq ▸ wireAt_mem_image L.rPool _ _) hok_act)
    (L.active_disjoint_slice _ L.rAddr haddr_sub)
    (hdisj_act_pool L.rAddr L.rTrash haddr_sub (regSlice_image_subset L.rPool 0 _ _))
    (hdisj_act_pool L.rAddr L.rOh haddr_sub (regSlice_image_subset L.rPool _ _ _))
    (hdisj_act_pool L.rAddr L.rAncHi haddr_sub (regSlice_image_subset L.rPool _ _ _))
    (fun hm ↦ hnot_act_pool L.ancQ (wireAt_mem_image L.rPool _ _) (haddr_sub hm))
    (hdisj_out_pool L.rTrash (regSlice_image_subset L.rPool 0 _ _))
    (hdisj_out_pool L.rOh (regSlice_image_subset L.rPool _ _ _))
    (hdisj_out_pool L.rAncHi (regSlice_image_subset L.rPool _ _ _))
    (fun hm ↦ by
      have hp : L.ancQ ∈ L.rPool.image := wireAt_mem_image L.rPool _ _
      rw [QRegister.mem_image] at hm hp; rcases hm with ⟨io, ho⟩; rcases hp with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (regSlice_disjoint L.rPool 0 _ _ _ _ _ (Or.inl (Nat.zero_add _).le))
    (regSlice_disjoint L.rPool 0 _ _ _ _ _ (Or.inl (by rw [zero_add]; exact Nat.le_add_right _ _)))
    (wireAt_not_mem_regSlice L.rPool _ 0 _ _ _ (Or.inr (by
      rw [zero_add]; exact le_trans (Nat.le_add_right _ _) (Nat.le_add_right _ _))))
    (regSlice_disjoint L.rPool _ _ _ _ _ _ (Or.inl le_rfl))
    (wireAt_not_mem_regSlice L.rPool _ _ _ _ _ (Or.inr (Nat.le_add_right _ _)))
    (wireAt_not_mem_regSlice L.rPool _ _ _ _ _ (Or.inr le_rfl))
    (thcD N M) D.qroamTable (L.midDyn v D)

/-- Phase-gradient catalyst register cast to width `(bCat - 1) + 1`. -/
def rCat1 : QRegister ((thcBCat beth - 1) + 1) n := castReg L.rCat L.hbCat_eq

theorem hsc1 : L.rScratch.DisjointWires L.rCat1 := by
  rw [QRegister.disjoint_iff]; intro i j heq
  have hm : L.rCat1 j ∈ L.rCat.image := by
    rw [rCat1, ← castReg_image L.rCat L.hbCat_eq]; exact (QRegister.mem_image _ _).mpr ⟨j, rfl⟩
  rw [QRegister.mem_image] at hm; rcases hm with ⟨jc, hjc⟩
  exact L.hsc.ne i jc (heq.trans hjc.symm)

theorem hP_cat1 : Disjoint L.prep.wPrep L.rCat1.image := by
  rw [rCat1, castReg_image]; exact L.prep_W_disjoint_rCat

section Arith2
include L

theorem hscr_lt : 2 * ((thcNFlat N M - 1) + 1) + 1 ≤ thcScratchAncillasRaw N M aleph beth := by
  have := L.hscr_ge_aa; unfold thcNeedAA at this; have := L.hnFlat_eq; omega

theorem hscr_add : 2 * ((thcBCat beth - 1) + 1) ≤ thcScratchAncillasRaw N M aleph beth := by
  have := L.hscr_ge_aa; unfold thcNeedAA at this; have := thcBCat_ge beth; omega

end Arith2

/-- Full non-degenerate THC block-encoding circuit `prepFlatAA ;; qroamMidDyn ;; prepFlatAAInv`! -/
noncomputable def mainDyn (v : Var)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) : DynamicCircuit Var n :=
  let m_aa := aaAngleInt (thcD N M) (thcNFlat N M) (thcBCat beth)
  let P_prep := prepFlatAA v L.prep L.rScratch L.rCat1 L.hscr_lt L.hscr_add
    L.prep_W_disjoint_rScratch L.hP_cat1 L.hsc1 (thcD N M) m_aa
  let P_prepInv := prepFlatAAInv v L.prep L.rScratch L.rCat1 L.hscr_lt L.hscr_add
    L.prep_W_disjoint_rScratch L.hP_cat1 L.hsc1 (thcD N M) m_aa
  .seq P_prep (.seq (L.qroamMidDyn v D) P_prepInv)

/-! ### Part 3: Exact `TOFF = 0` & `T ≤ thcStepTCostRaw` Gate Counts -/

theorem count_mainDyn_toff (v : Var)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    (L.mainDyn v D).count PrimitiveGate.TOFF = 0 := by
  have hq :
    (L.qroamMidDyn v D).count PrimitiveGate.TOFF = (L.midDyn v D).count PrimitiveGate.TOFF := by
    unfold qroamMidDyn
    exact count_qroamSelectSwap_toff v L.hflat_split L.hflat_du_le L.prep.wOk L.rAddr L.rOut
      L.rTrash L.rOh L.rAncHi L.ancQ
      _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ (thcD N M) D.qroamTable (L.midDyn v D)
  unfold mainDyn
  simp only [DynamicCircuit.count, count_prepFlatAA_toff, count_prepFlatAAInv_toff, hq, add_zero,
    zero_add]
  unfold midDyn
  simp only [DynamicCircuit.count, count_cswapReg_toff, count_thcSelectDyn_toff, add_zero, zero_add]
  rw [Nat.add_eq_zero_iff]
  exact ⟨count_ltReg0Dyn_toff v L.cInLt L.wFlip L.prep.rCoin L.rKeep L.rLtCarry _ _ _ _ _ _ _ _ _ _,
         count_ltReg0Dyn_toff v L.cInLt L.wFlip L.prep.rCoin L.rKeep L.rLtCarry _ _ _ _ _ _ _ _ _ _⟩

theorem count_mainDyn_t_le (v : Var)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    (L.mainDyn v D).count PrimitiveGate.T ≤ thcStepTCostRaw N M aleph beth := by
  have hprep1 := count_prepFlatAA_t_le v L.prep L.rScratch L.rCat1
    L.hscr_lt L.hscr_add L.prep_W_disjoint_rScratch L.hP_cat1 L.hsc1
    (thcD N M) (aaAngleInt (thcD N M) (thcNFlat N M) (thcBCat beth))
  have hprep2 := count_prepFlatAAInv_t_le v L.prep L.rScratch L.rCat1
    L.hscr_lt L.hscr_add L.prep_W_disjoint_rScratch L.hP_cat1 L.hsc1
    (thcD N M) (aaAngleInt (thcD N M) (thcNFlat N M) (thcBCat beth))
  have hmid_le : (L.midDyn v D).count PrimitiveGate.T ≤
      (2 * (4 * aleph) + 2 * (4 * (2 * thcAOrb N M + 2))) +
      (2 * (8 * thcAOrb N M + 16 +
        (8 * N + 4 * (N + M - 1 + thcAOrb N M) + 16 * (N - 1) * (beth - 1) +
          (4 * (2 ^ (thcRuAng N M + 1) - 2) +
            4 * ((N + M + 2 ^ (thcRuAng N M + 1) - 1) / 2 ^ (thcRuAng N M + 1) - 1 +
              thcDHiUAng N M)))) + 4) := by
    unfold midDyn
    have hsel := count_thcSelectDyn_t_le v L.selRegs (N + M) D.anglesTable
    simp only [DynamicCircuit.count, count_cswapReg_t]
    refine le_trans (Nat.add_le_add
      (le_of_eq
        (count_ltReg0Dyn_t v L.cInLt L.wFlip L.prep.rCoin L.rKeep L.rLtCarry _ _ _ _ _ _ _ _ _ _))
      (Nat.add_le_add (Nat.add_le_add le_rfl (Nat.add_le_add hsel le_rfl))
        (le_of_eq
          (count_ltReg0Dyn_t v L.cInLt L.wFlip L.prep.rCoin L.rKeep L.rLtCarry _ _ _ _ _ _ _ _ _
          _)))) ?_
    omega
  have hqroam_le : (L.qroamMidDyn v D).count PrimitiveGate.T ≤
      4 * ((thcD N M + 2 ^ thcRFlat N M - 1) / 2 ^ thcRFlat N M - 1 + thcDHiFlat N M) +
      4 * (2 ^ thcRFlat N M - 1) * thcWQroam N M aleph +
      (4 * (2 ^ (thcRuFlat N M + 1) - 2) +
        4 * (((thcD N M + 2 ^ thcRFlat N M - 1) / 2 ^ thcRFlat N M * 2 ^ thcRFlat N M +
          2 ^ (thcRuFlat N M + 1) - 1) / 2 ^ (thcRuFlat N M + 1) - 1 + thcDHiUFlat N M)) +
      (L.midDyn v D).count PrimitiveGate.T +
      (4 * (2 ^ (thcRuFlat N M + 1) - 2) +
        4 * ((thcD N M + 2 ^ (thcRuFlat N M + 1) - 1) / 2 ^ (thcRuFlat N M + 1) - 1 +
          thcDHiUFlat N M)) := by
    unfold qroamMidDyn
    exact count_qroamSelectSwap_t_le v L.hflat_split L.hflat_du_le L.prep.wOk L.rAddr L.rOut
      L.rTrash L.rOh L.rAncHi L.ancQ
      _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ (thcD N M) D.qroamTable (L.midDyn v D)
  have hn_eq : (thcNFlat N M - 1) + 1 = thcNFlat N M := L.hnFlat_eq
  unfold mainDyn thcStepTCostRaw
  simp only [DynamicCircuit.count]
  omega

/-! ### Part 4: Catalytic Simulation & Exact Unitary Match to `rActive.embedUnitary
(thcActiveUnitary hN D)` -/

set_option maxHeartbeats 1600000 in
-- Full QROAM + alias-swap + SELECT CleanCatSim and register-index unification.
/-- `qroamMidDyn` cleanly and catalytically realizes `rActive.embedUnitary (selActiveUnitary hN D)`!
-/
theorem cleanCatSim_qroamMidDyn [DecidableEq Var] (v : Var) (hN : 0 < N)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    CleanCatSim v L.rScratch L.rCat (L.rActive.image ∪ L.rCat.image ∪ L.rScratch.image)
      (L.rActive.embedUnitary (selActiveUnitary hN D)) (L.qroamMidDyn v D) := by
  -- Step 1: `thcSelectDyn` CleanCatSim + conjugate by `cswapReg(wFlip, rSelf, rAlt, wMsbSel)`
  let R := L.selRegs
  let U_sel := thcSelectUnitary R (N + M) D.anglesTable
  have hsel_cc := cleanCatSim_thcSelectDyn v R (N + M) D.anglesTable
  have hsel_pres : PreservesOutside (L.rSys.image ∪ {L.prep.wSw}) U_sel :=
    thcSelectUnitary_preservesOutside R (N + M) D.anglesTable
  -- Disjointness of `wFlip, rSelf, rAlt` from `R.wSel = rSys ∪ {wSw} ∪ rCat ∪ R.rScrFull`
  have hW_tail_not_flip :
    L.wFlip ∉ L.rSys.image ∪ {L.prep.wSw} ∪ L.rCat.image ∪ L.rPoolTail.image := fun hm ↦ by
    simp only [Finset.mem_union, Finset.mem_singleton] at hm
    rcases hm with ((h | heq) | h) | h
    · have ha := regMap_image_subset L.rActive (activeSysReg N M aleph) h
      have hs := L.rPool_sub_rScratch L.wFlip_mem_rPool
      rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
      exact L.has.ne ia is (hia.trans his.symm)
    · have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W
      have hs := L.rPool_sub_rScratch L.wFlip_mem_rPool
      rw [heq] at hs
      rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
      exact L.has.ne ia is (hia.trans his.symm)
    · have hs := L.rPool_sub_rScratch L.wFlip_mem_rPool
      rw [QRegister.mem_image] at h hs; rcases h with ⟨ic, hic⟩; rcases hs with ⟨is, his⟩
      exact L.hsc.ne is ic (his.trans hic.symm)
    · exact L.wFlip_not_mem_rPoolTail h
  have hW_tail_disj_out :
    Disjoint L.rOut.image (L.rSys.image ∪ {L.prep.wSw} ∪ L.rCat.image ∪ L.rPoolTail.image) :=
    Finset.disjoint_left.mpr fun q hq hm ↦ by
      simp only [Finset.mem_union, Finset.mem_singleton] at hm
      have hs := L.rOut_sub_rScratch hq
      rcases hm with ((h | rfl) | h) | h
      · have ha := regMap_image_subset L.rActive (activeSysReg N M aleph) h
        rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm)
      · have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W
        rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm)
      · rw [QRegister.mem_image] at h hs; rcases h with ⟨ic, hic⟩; rcases hs with ⟨is, his⟩
        exact L.hsc.ne is ic (his.trans hic.symm)
      · have hp := L.rPoolTail_sub_rPool h
        rw [QRegister.mem_image] at hq hp; rcases hq with ⟨io, hio⟩; rcases hp with ⟨ip, hip⟩
        exact L.rOut_disjoint_rPool.ne io ip (hio.trans hip.symm)
  have hWsel_sub : R.wSel ⊆ L.rSys.image ∪ {L.prep.wSw} ∪ L.rCat.image ∪ L.rPoolTail.image :=
    fun q hq ↦ by
    simp only [THCSelectRegs.wSel, Finset.mem_union] at hq ⊢
    rcases hq with ((h | h) | h) | h
    · exact Or.inl (Or.inl (Or.inl h))
    · exact Or.inl (Or.inl (Or.inr h))
    · exact Or.inl (Or.inr h)
    · exact Or.inr (L.selRegs_rScrFull_sub_rPoolTail h)
  have hflip_self : L.wFlip ∉ L.rSelf.image := fun hm ↦ by
    have h1 := L.rSelf_sub_rOut hm; have h2 := L.wFlip_mem_rPool
    rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
    exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm)
  have hflip_alt : L.wFlip ∉ L.rAlt.image := fun hm ↦ by
    have h1 := L.rAlt_sub_rOut hm; have h2 := L.wFlip_mem_rPool
    rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
    exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm)
  have hflip_msb : L.wFlip ≠ L.wMsbSel := fun heq ↦
    L.wFlip_not_mem_rPoolTail (heq ▸ L.wMsbSel_mem_rPoolTail)
  have hmsb_self : L.wMsbSel ∉ L.rSelf.image := fun hm ↦ by
    have h1 := L.rSelf_sub_rOut hm; have h2 := L.rPoolTail_sub_rPool L.wMsbSel_mem_rPoolTail
    rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
    exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm)
  have hmsb_alt : L.wMsbSel ∉ L.rAlt.image := fun hm ↦ by
    have h1 := L.rAlt_sub_rOut hm; have h2 := L.rPoolTail_sub_rPool L.wMsbSel_mem_rPoolTail
    rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
    exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm)
  have hmsb_in_scr : (QRegister.singleton L.wMsbSel).image ⊆ R.rScrFull.image := fun q hm ↦ by
    simp only [QRegister.image_singleton, Finset.mem_singleton] at hm; subst hm
    rw [QRegister.mem_image]
    exact ⟨Fin.natAdd _ (Fin.natAdd _ (Fin.natAdd _ (Fin.natAdd _ (Fin.natAdd _ 0)))), by
      simp [THCSelectRegs.rScrFull, THCSelectRegs.rScrEn, THCSelectRegs.rScrOrb,
        THCSelectRegs.rRestOrb, THCSelectRegs.rExtra, QRegister.concat_apply_right, R, selRegs]⟩
  have hself_scr : L.rSelf.DisjointWires R.rScrFull := by
    rw [QRegister.disjoint_iff]; intro i j heq
    have h1 := L.rSelf_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
    have h2 :=
      L.rPoolTail_sub_rPool (L.selRegs_rScrFull_sub_rPoolTail ((QRegister.mem_image _ _).mpr ⟨j,
      heq.symm⟩))
    rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
    exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm)
  have halt_scr : L.rAlt.DisjointWires R.rScrFull := by
    rw [QRegister.disjoint_iff]; intro i j heq
    have h1 := L.rAlt_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
    have h2 :=
      L.rPoolTail_sub_rPool (L.selRegs_rScrFull_sub_rPoolTail ((QRegister.mem_image _ _).mpr ⟨j,
      heq.symm⟩))
    rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
    exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm)
  have hflip_cat : L.wFlip ∉ L.rCat.image := fun hm ↦ by
    have hs := L.rPool_sub_rScratch L.wFlip_mem_rPool
    rw [QRegister.mem_image] at hm hs; rcases hm with ⟨ic, hc⟩; rcases hs with ⟨is, hs⟩
    exact L.hsc.ne is ic (hs.trans hc.symm)
  have hself_cat : L.rSelf.DisjointWires L.rCat := by
    rw [QRegister.disjoint_iff]; intro i j heq
    have hs := L.rOut_sub_rScratch (L.rSelf_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
    rw [QRegister.mem_image] at hs; rcases hs with ⟨is, hs⟩
    exact L.hsc.ne is j (hs.trans heq)
  have halt_cat : L.rAlt.DisjointWires L.rCat := by
    rw [QRegister.disjoint_iff]; intro i j heq
    have hs := L.rOut_sub_rScratch (L.rAlt_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
    rw [QRegister.mem_image] at hs; rcases hs with ⟨is, hs⟩
    exact L.hsc.ne is j (hs.trans heq)
  have hcsw_cc := hsel_cc.conj_cswapReg v L.wFlip L.rSelf L.rAlt L.wMsbSel
    hflip_self hflip_alt L.rSelf_disjoint_rAlt hflip_msb hmsb_self hmsb_alt
    hmsb_in_scr hself_scr halt_scr hflip_cat hself_cat halt_cat
    (fun hm ↦ hW_tail_not_flip (hWsel_sub hm))
    (Finset.disjoint_left.mpr fun q hq hm ↦
      Finset.disjoint_left.mp hW_tail_disj_out (L.rSelf_sub_rOut hq) (hWsel_sub hm))
    (Finset.disjoint_left.mpr fun q hq hm ↦
      Finset.disjoint_left.mp hW_tail_disj_out (L.rAlt_sub_rOut hq) (hWsel_sub hm))
  let C_sw := cswapRegUnitary L.wFlip L.rSelf L.rAlt hflip_self hflip_alt L.rSelf_disjoint_rAlt
  have hcsw_pres : PreservesOutside (L.rSys.image ∪ {L.prep.wSw}) (C_sw * U_sel * C_sw) :=
    hsel_pres.conj_cswapReg L.wFlip L.rSelf L.rAlt hflip_self hflip_alt L.rSelf_disjoint_rAlt
      (fun hm ↦ hW_tail_not_flip (Finset.mem_union_left _ (Finset.mem_union_left _ hm)))
      (Finset.disjoint_left.mpr fun q hq hm ↦
        Finset.disjoint_left.mp hW_tail_disj_out (L.rSelf_sub_rOut hq)
        (Finset.mem_union_left _ (Finset.mem_union_left _ hm)))
      (Finset.disjoint_left.mpr fun q hq hm ↦
        Finset.disjoint_left.mp hW_tail_disj_out (L.rAlt_sub_rOut hq)
        (Finset.mem_union_left _ (Finset.mem_union_left _ hm)))
  -- Step 2: Expand `hcsw_cc` scratch from `R.rScrFull` to `L.rPoolTail`!
  let W_tail : Finset (Wire n) := L.rSys.image ∪ {L.prep.wSw} ∪ L.rCat.image ∪ L.rPoolTail.image
  have hcsw_tail := (hcsw_cc.expand_scr L.selRegs_rScrFull_sub_rPoolTail
    (fun q hq hnot hm ↦ by
      simp only [THCSelectRegs.wSel, Finset.mem_union, Finset.mem_singleton] at hm
      have hs := L.rPool_sub_rScratch (L.rPoolTail_sub_rPool hq)
      rcases hm with ((h | rfl) | h) | h
      · have ha := regMap_image_subset L.rActive (activeSysReg N M aleph) h
        rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm)
      · have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W
        rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm)
      · rw [QRegister.mem_image] at h hs; rcases h with ⟨ic, hic⟩; rcases hs with ⟨is, his⟩
        exact L.hsc.ne is ic (his.trans hic.symm)
      · exact hnot h)
    (hcsw_pres.comm_reg_projector L.rPoolTail (Finset.disjoint_left.mpr fun q hq hm ↦ by
      have hs := L.rPool_sub_rScratch (L.rPoolTail_sub_rPool hq)
      rcases Finset.mem_union.mp hm with h | h
      · have ha := regMap_image_subset L.rActive (activeSysReg N M aleph) h
        rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm)
      · rw [Finset.mem_singleton] at h; subst h
        have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W
        rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm)) 0)).mono hWsel_sub
  -- Step 3: Conjugate `hcsw_tail` by `ltReg0Dyn` (`rCoin < rKeep → wFlip`), promoting `wFlip` into
  -- clean scratch!
  have hcoin_sub : L.prep.rCoin.image ⊆ L.rActive.image :=
    fun q hq ↦ PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive (by
      rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩; exact L.prep.coin_mem_W i)
  have hcoin_W : Disjoint L.prep.rCoin.image W_tail := Finset.disjoint_left.mpr fun q hq hm ↦ by
    rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
    simp only [W_tail, Finset.mem_union, Finset.mem_singleton] at hm
    rcases hm with ((h | h) | h) | h
    · rw [QRegister.mem_image] at h; rcases h with ⟨j, hj⟩
      have ha : (activePrepRegs N M aleph).rCoin i = activeSysReg N M aleph j :=
        L.rActive.wires.injective (by simpa [prep, PrepRegs.map, rSys, regMap] using hj.symm)
      exact activeSysReg_disjoint_prep N M aleph _ ((activePrepRegs N M aleph).coin_mem_W i)
        ((QRegister.mem_image _ _).mpr ⟨j, ha.symm⟩)
    · exact THCSelectRegs.ne_of_tag L.prep.tag _ _ (L.prep.ht_coin i) L.prep.ht_sw (by decide) h
    · exact Finset.disjoint_left.mp L.prep_W_disjoint_rCat (L.prep.coin_mem_W i) h
    · exact Finset.disjoint_left.mp L.prep_W_disjoint_rScratch (L.prep.coin_mem_W i)
        (L.rPool_sub_rScratch (L.rPoolTail_sub_rPool h))
  have hkeep_W : Disjoint L.rKeep.image W_tail :=
    Finset.disjoint_left.mpr fun q hq hm ↦
      Finset.disjoint_left.mp hW_tail_disj_out (L.rKeep_sub_rOut hq) hm
  have hflip_coin : L.wFlip ∉ L.prep.rCoin.image := fun hm ↦ by
    have h1 := hcoin_sub hm; have h2 := L.rPool_sub_rScratch L.wFlip_mem_rPool
    rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨ia, ha⟩; rcases h2 with ⟨is, hs⟩
    exact L.has.ne ia is (ha.trans hs.symm)
  have hflip_keep : L.wFlip ∉ L.rKeep.image := fun hm ↦ by
    have h1 := L.rKeep_sub_rOut hm; have h2 := L.wFlip_mem_rPool
    rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
    exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm)
  have hmid_pool := hcsw_tail.conj_ltReg0Dyn v L.cInLt L.wFlip L.prep.rCoin L.rKeep L.rLtCarry
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have h1 := hcoin_sub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      have h2 :=
        L.rOut_sub_rScratch (L.rKeep_sub_rOut ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨ia, ha⟩; rcases h2 with ⟨is, hs⟩
      exact L.has.ne ia is (ha.trans hs.symm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have h1 := hcoin_sub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      have h2 := L.rPool_sub_rScratch (L.rPoolTail_sub_rPool
        (regSlice_image_subset L.rPoolTail 1 aleph _ ((QRegister.mem_image _ _).mpr ⟨j,
          heq.symm⟩)))
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨ia, ha⟩; rcases h2 with ⟨is, hs⟩
      exact L.has.ne ia is (ha.trans hs.symm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have h1 := L.rKeep_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      have h2 := L.rPoolTail_sub_rPool
        (regSlice_image_subset L.rPoolTail 1 aleph _ ((QRegister.mem_image _ _).mpr ⟨j,
          heq.symm⟩))
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (fun hm ↦ by
      have h1 := hcoin_sub hm
      have h2 := L.rPool_sub_rScratch (L.rPoolTail_sub_rPool L.cInLt_mem_rPoolTail)
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨ia, ha⟩; rcases h2 with ⟨is, hs⟩
      exact L.has.ne ia is (ha.trans hs.symm))
    (fun hm ↦ by
      have h1 := L.rKeep_sub_rOut hm; have h2 := L.rPoolTail_sub_rPool L.cInLt_mem_rPoolTail
      rw [QRegister.mem_image] at h1 h2; rcases h1 with ⟨io, ho⟩; rcases h2 with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (wireAt_not_mem_regSlice L.rPoolTail 0 1 aleph _ _ (Or.inl (by omega)))
    hflip_coin hflip_keep
    (fun hm ↦ L.wFlip_not_mem_rPoolTail (L.rLtCarry_sub_rPoolTail hm))
    (fun heq ↦ L.wFlip_not_mem_rPoolTail (heq ▸ L.cInLt_mem_rPoolTail))
    L.cInLt_mem_rPoolTail
    L.rLtCarry_sub_rPoolTail
    L.wFlip_not_mem_rPoolTail
    hflip_cat
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact Finset.disjoint_left.mp L.prep_W_disjoint_rCat (L.prep.coin_mem_W i)
        ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have hs := L.rOut_sub_rScratch (L.rKeep_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
      rw [QRegister.mem_image] at hs; rcases hs with ⟨is, hs⟩
      exact L.hsc.ne is j (hs.trans heq))
    hW_tail_not_flip hcoin_W hkeep_W
    (hcsw_pres.mono (fun q hq ↦ Finset.mem_union_left _ (Finset.mem_union_left _ hq)))
  -- Step 4: Expand `hmid_pool` from `[wFlip] ++ rPoolTail` to QROAM's `rTR` (both have identical
  -- image = `rPool.image`)!
  let U_lt := ltRegUnitary L.wFlip L.prep.rCoin L.rKeep hflip_coin hflip_keep
  let U_mid_eff := U_lt * (C_sw * U_sel * C_sw) * U_lt
  have hUmid_pres_sys : PreservesOutside (L.rSys.image ∪ {L.prep.wSw}) U_mid_eff := by
    have hUlt_eq := ltRegUnitary_eq_xorLoad L.wFlip L.prep.rCoin L.rKeep hflip_coin hflip_keep
    dsimp only [U_mid_eff, U_lt]
    rw [hUlt_eq]
    refine hcsw_pres.conj_xorLoad (QRegister.singleton L.wFlip) _ _ (fun β₁ β₂ heq ↦ ?_)
      (by
        rw [QRegister.image_singleton]
        exact Finset.disjoint_singleton_left.mpr (fun hm ↦
          hW_tail_not_flip (Finset.mem_union_left _ (Finset.mem_union_left _ hm))))
    have hA : regNat L.prep.rCoin β₁ = regNat L.prep.rCoin β₂ := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits aleph).symm;
      funext i
      exact heq (L.prep.rCoin i) (fun hm ↦
        Finset.disjoint_left.mp hcoin_W ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
        (Finset.mem_union_left _ (Finset.mem_union_left _ hm)))
    have hB : regNat L.rKeep β₁ = regNat L.rKeep β₂ := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits aleph).symm;
      funext i
      exact heq (L.rKeep i) (fun hm ↦
        Finset.disjoint_left.mp hkeep_W ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
        (Finset.mem_union_left _ (Finset.mem_union_left _ hm)))
    funext _; simp only [hA, hB]
  -- Check that EVERY wire of `rPool` lies in `rTR` (partition of `0 .. poolMid - 1`)!
  have hpool_eq_tr : ∀ q ∈ L.rPool.image,
      q ∈ L.rTrash.image ∨ q ∈ L.rOh.image ∨ q ∈ L.rAncHi.image ∨ q = L.ancQ ∨ q ∈ L.rExtra.image :=
        fun q hq ↦ by
    rw [QRegister.mem_image] at hq; rcases hq with ⟨idx, rfl⟩
    set k := idx.val
    set s1 := (2 ^ thcRFlat N M - 1) * thcWQroam N M aleph
    set s2 := 2 ^ (thcRuFlat N M + 1)
    set s3 := thcDHiFlat N M
    have hq_def : thcPoolQroam N M aleph = s1 + s2 + s3 + 1 := rfl
    by_cases h1 : k < s1
    · exact Or.inl ((QRegister.mem_image _ _).mpr ⟨⟨k, h1⟩, by simp [rTrash, regSlice_apply, k]⟩)
    · by_cases h2 : k < s1 + s2
      · exact Or.inr (Or.inl ((QRegister.mem_image _ _).mpr ⟨⟨k - s1, by omega⟩, by
          simp only [rOh, regSlice_apply]; congr 1; apply Fin.ext; dsimp [k]; omega⟩))
      · by_cases h3 : k < s1 + s2 + s3
        · exact Or.inr (Or.inr (Or.inl ((QRegister.mem_image _ _).mpr ⟨⟨k - (s1 + s2), by omega⟩, by
            simp only [rAncHi, regSlice_apply]; congr 1; apply Fin.ext; dsimp [k]; omega⟩)))
        · by_cases h4 : k = s1 + s2 + s3
          · exact Or.inr (Or.inr (Or.inr (Or.inl (by
              simp only [ancQ, wireAt]; congr 1; apply Fin.ext; dsimp [k]; omega))))
          · have h5 :
              k - thcPoolQroam N M aleph < thcPoolMid N M aleph beth - thcPoolQroam N M aleph := by
              have := idx.isLt; omega
            exact Or.inr (Or.inr (Or.inr (Or.inr ((QRegister.mem_image _ _).mpr
              ⟨⟨k - thcPoolQroam N M aleph, h5⟩, by
              simp only [rExtra, regSlice_apply]; congr 1; apply Fin.ext; dsimp [k]; omega⟩))))
  have hft : (QRegister.singleton L.wFlip).DisjointWires L.rPoolTail := by
    rw [QRegister.disjoint_iff]; intro _ j heq
    exact L.wFlip_not_mem_rPoolTail ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩)
  have ha_anc : L.rAncHi.DisjointWires (QRegister.singleton L.ancQ) := by
    rw [QRegister.disjoint_iff]; intro i _ heq
    exact L.ancQ_not_mem_rAncHi ((QRegister.mem_image _ _).mpr ⟨i, heq⟩)
  have ho_anc : L.rOh.DisjointWires (L.rAncHi.concat (QRegister.singleton L.ancQ) ha_anc) := by
    rw [QRegister.disjoint_iff]; intro i j
    refine Fin.addCases (fun a ↦ ?_) (fun _ ↦ ?_) j
    · intro heq;
      exact L.rOh_disjoint_rAncHi.ne i a (by simpa [QRegister.concat_apply_left] using heq)
    · intro heq;
      exact L.ancQ_not_mem_rOh ((QRegister.mem_image _ _).mpr ⟨i,
        by simpa [QRegister.concat_apply_right] using heq⟩)
  have hoa_ext :
    (L.rOh.concat (L.rAncHi.concat
    (QRegister.singleton L.ancQ) ha_anc) ho_anc).DisjointWires L.rExtra := by
    rw [QRegister.disjoint_iff]; intro i j
    refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) i
    · intro heq;
      exact L.rOh_disjoint_rExtra.ne a j (by simpa [QRegister.concat_apply_left] using heq)
    · refine Fin.addCases (fun c ↦ ?_) (fun _ ↦ ?_) b
      · intro heq
        exact L.rAncHi_disjoint_rExtra.ne c j
          (by simpa [QRegister.concat_apply_right, QRegister.concat_apply_left] using heq)
      · intro heq
        exact L.ancQ_not_mem_rExtra
          ((QRegister.mem_image _ _).mpr ⟨j,
            by simpa [QRegister.concat_apply_right] using heq.symm⟩)
  have ht_rest : L.rTrash.DisjointWires
      ((L.rOh.concat (L.rAncHi.concat
        (QRegister.singleton L.ancQ) ha_anc) ho_anc).concat L.rExtra hoa_ext) := by
    rw [QRegister.disjoint_iff]; intro i j
    refine Fin.addCases (fun j1 ↦ ?_) (fun j1 ↦ ?_) j
    · refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) j1
      · intro heq;
        exact L.rTrash_disjoint_rOh.ne i a (by simpa [QRegister.concat_apply_left] using heq)
      · refine Fin.addCases (fun c ↦ ?_) (fun _ ↦ ?_) b
        · intro heq
          exact L.rTrash_disjoint_rAncHi.ne i c
            (by simpa [QRegister.concat_apply_left, QRegister.concat_apply_right] using heq)
        · intro heq
          exact L.ancQ_not_mem_rTrash
            ((QRegister.mem_image _ _).mpr ⟨i, by simpa [QRegister.concat_apply_left,
              QRegister.concat_apply_right] using heq⟩)
    · intro heq;
      exact L.rTrash_disjoint_rExtra.ne i j1 (by simpa [QRegister.concat_apply_right] using heq)
  let rTR :=
    L.rTrash.concat ((L.rOh.concat (L.rAncHi.concat
    (QRegister.singleton L.ancQ) ha_anc) ho_anc).concat L.rExtra hoa_ext) ht_rest
  have hpool_sub_tr : ((QRegister.singleton L.wFlip).concat L.rPoolTail hft).image ⊆ rTR.image := by
    intro q hm
    have hqp : q ∈ L.rPool.image := by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
      refine Fin.addCases (fun _ ↦ ?_) (fun j ↦ ?_) i
      · simpa only [QRegister.concat_apply_left, QRegister.singleton_apply] using L.wFlip_mem_rPool
      · exact L.rPoolTail_sub_rPool ((QRegister.mem_image _ _).mpr ⟨j,
          by simp [QRegister.concat_apply_right]⟩)
    rcases hpool_eq_tr q hqp with h | h | h | rfl | h
    · rw [QRegister.mem_image] at h ⊢; rcases h with ⟨i, rfl⟩
      exact ⟨Fin.castAdd _ i, by simp [rTR, QRegister.concat_apply_left]⟩
    · rw [QRegister.mem_image] at h ⊢; rcases h with ⟨i, rfl⟩
      exact ⟨Fin.natAdd _ (Fin.castAdd _ (Fin.castAdd _ i)), by simp [rTR,
        QRegister.concat_apply_right, QRegister.concat_apply_left]⟩
    · rw [QRegister.mem_image] at h ⊢; rcases h with ⟨i, rfl⟩
      exact ⟨Fin.natAdd _ (Fin.castAdd _ (Fin.natAdd _ (Fin.castAdd _ i))), by
        simp [rTR, QRegister.concat_apply_right, QRegister.concat_apply_left]⟩
    · rw [QRegister.mem_image]
      exact ⟨Fin.natAdd _ (Fin.castAdd _ (Fin.natAdd _ (Fin.natAdd _ 0))), by
        simp [rTR, QRegister.concat_apply_right, QRegister.concat_apply_left]⟩
    · rw [QRegister.mem_image] at h ⊢; rcases h with ⟨i, rfl⟩
      exact ⟨Fin.natAdd _ (Fin.natAdd _ i), by simp [rTR, QRegister.concat_apply_right]⟩
  have htr_sub_pool : rTR.image ⊆ L.rPool.image := fun q hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
    refine Fin.addCases (fun j ↦ ?_) (fun j ↦ ?_) i
    · exact L.rTrash_sub_rPool ((QRegister.mem_image L.rTrash _).mpr ⟨j, by simp [rTR,
        QRegister.concat_apply_left]⟩)
    · simp only [rTR, QRegister.concat_apply_right]
      refine Fin.addCases (fun j1 ↦ ?_) (fun j1 ↦ ?_) j
      · simp only [QRegister.concat_apply_left]
        refine Fin.addCases (fun a ↦ ?_) (fun b ↦ ?_) j1
        · exact L.rOh_sub_rPool ((QRegister.mem_image L.rOh _).mpr ⟨a,
            by simp [QRegister.concat_apply_left]⟩)
        · simp only [QRegister.concat_apply_right]
          refine Fin.addCases (fun a ↦ ?_) (fun _ ↦ ?_) b
          · exact L.rAncHi_sub_rPool ((QRegister.mem_image L.rAncHi _).mpr ⟨a,
              by simp [QRegister.concat_apply_left]⟩)
          · simpa only [QRegister.concat_apply_right,
              QRegister.singleton_apply] using L.ancQ_mem_rPool
      · exact L.rExtra_sub_rPool ((QRegister.mem_image L.rExtra _).mpr ⟨j1,
          by simp [QRegister.concat_apply_right]⟩)
  have hmid_tr : CleanCatSim v rTR L.rCat W_tail U_mid_eff (L.midDyn v D) :=
    hmid_pool.expand_scr hpool_sub_tr
      (fun q hq hnot hm ↦ by
        have hp := htr_sub_pool hq
        rw [QRegister.mem_image] at hp; rcases hp with ⟨idx, rfl⟩
        by_cases h0 : idx.val = 0
        · apply hnot; rw [QRegister.mem_image]
          exact ⟨Fin.castAdd _ 0, by
            simp only [QRegister.concat_apply_left, QRegister.singleton_apply, wFlip, wireAt]
            congr 1; apply Fin.ext; dsimp; omega⟩
        · apply hnot; rw [QRegister.mem_image]
          exact ⟨Fin.natAdd 1 ⟨idx.val - 1, by have := idx.isLt; omega⟩, by
            simp only [QRegister.concat_apply_right, rPoolTail, regSlice_apply]
            congr 1; apply Fin.ext; dsimp; omega⟩)
      (hUmid_pres_sys.comm_reg_projector _ (Finset.disjoint_left.mpr fun q hq hm ↦ by
        have hs := L.rPool_sub_rScratch (htr_sub_pool hq)
        rcases Finset.mem_union.mp hm with h | h
        · have ha := regMap_image_subset L.rActive (activeSysReg N M aleph) h
          rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
          exact L.has.ne ia is (hia.trans his.symm)
        · rw [Finset.mem_singleton] at h; subst h
          have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W
          rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
          exact L.has.ne ia is (hia.trans his.symm)) 0)
  -- Step 5: Lift through `cleanCatSim_qroamSelectSwap_extra`!
  have haddr_sub : L.rAddr.image ⊆ L.rActive.image := fun q hq ↦ by
    rw [rAddr, castReg_image] at hq
    rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
    exact PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive (L.prep.idx_mem_W i)
  have hok_not_W : L.prep.wOk ∉ W_tail := fun hm ↦ by
    simp only [W_tail, Finset.mem_union, Finset.mem_singleton] at hm
    rcases hm with ((h | h) | h) | h
    · rw [QRegister.mem_image] at h; rcases h with ⟨j, hj⟩
      have ha : (activePrepRegs N M aleph).wOk = activeSysReg N M aleph j :=
        L.rActive.wires.injective (by simpa [prep, PrepRegs.map, rSys, regMap] using hj.symm)
      exact activeSysReg_disjoint_prep N M aleph _ (activePrepRegs N M aleph).ok_mem_W
        ((QRegister.mem_image _ _).mpr ⟨j, ha.symm⟩)
    · exact THCSelectRegs.ne_of_tag L.prep.tag _ _ L.prep.ht_ok L.prep.ht_sw (by decide) h
    · exact Finset.disjoint_left.mp L.prep_W_disjoint_rCat L.prep.ok_mem_W h
    · exact Finset.disjoint_left.mp L.prep_W_disjoint_rScratch L.prep.ok_mem_W
        (L.rPool_sub_rScratch (L.rPoolTail_sub_rPool h))
  have haddr_not_W : Disjoint L.rAddr.image W_tail := Finset.disjoint_left.mpr fun q hq hm ↦ by
    rw [rAddr, castReg_image, QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
    simp only [W_tail, Finset.mem_union, Finset.mem_singleton] at hm
    rcases hm with ((h | h) | h) | h
    · rw [QRegister.mem_image] at h; rcases h with ⟨j, hj⟩
      have ha : (activePrepRegs N M aleph).rIdx i = activeSysReg N M aleph j :=
        L.rActive.wires.injective (by simpa [prep, PrepRegs.map, rSys, regMap] using hj.symm)
      exact activeSysReg_disjoint_prep N M aleph _ ((activePrepRegs N M aleph).idx_mem_W i)
        ((QRegister.mem_image _ _).mpr ⟨j, ha.symm⟩)
    · exact THCSelectRegs.ne_of_tag L.prep.tag _ _ (L.prep.ht_idx i) L.prep.ht_sw (by decide) h
    · exact Finset.disjoint_left.mp L.prep_W_disjoint_rCat (L.prep.idx_mem_W i) h
    · exact Finset.disjoint_left.mp L.prep_W_disjoint_rScratch (L.prep.idx_mem_W i)
        (L.rPool_sub_rScratch (L.rPoolTail_sub_rPool h))
  have hnot_act_pool : ∀ w ∈ L.rPool.image, w ∉ L.rActive.image := fun w hw ha ↦ by
    have hs := L.rPool_sub_rScratch hw
    rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
    exact L.has.ne ia is (hia.trans his.symm)
  have hnot_cat_pool : ∀ w ∈ L.rPool.image, w ∉ L.rCat.image := fun w hw hc ↦ by
    have hs := L.rPool_sub_rScratch hw
    rw [QRegister.mem_image] at hc hs; rcases hc with ⟨ic, hic⟩; rcases hs with ⟨is, his⟩
    exact L.hsc.ne is ic (his.trans hic.symm)
  have hqroam_cc := cleanCatSim_qroamSelectSwap_extra v L.hflat_split L.hflat_du_le
    L.prep.wOk L.rAddr L.rOut L.rTrash L.rOh L.rAncHi L.ancQ L.rExtra L.rCat
    (by rw [rAddr, castReg_image]; exact L.prep.ok_not_mem_idx)
    (fun hm ↦
      Finset.disjoint_left.mp L.prep_W_disjoint_rScratch L.prep.ok_mem_W (L.rOut_sub_rScratch hm))
    (fun hm ↦
      Finset.disjoint_left.mp L.prep_W_disjoint_rScratch L.prep.ok_mem_W (L.rPool_sub_rScratch
      (L.rTrash_sub_rPool hm)))
    (fun hm ↦
      Finset.disjoint_left.mp L.prep_W_disjoint_rScratch L.prep.ok_mem_W (L.rPool_sub_rScratch
      (L.rOh_sub_rPool hm)))
    (fun hm ↦
      Finset.disjoint_left.mp L.prep_W_disjoint_rScratch L.prep.ok_mem_W (L.rPool_sub_rScratch
      (L.rAncHi_sub_rPool hm)))
    (fun heq ↦
      Finset.disjoint_left.mp L.prep_W_disjoint_rScratch L.prep.ok_mem_W (L.rPool_sub_rScratch
      (heq ▸ L.ancQ_mem_rPool)))
    (fun hm ↦
      Finset.disjoint_left.mp L.prep_W_disjoint_rScratch L.prep.ok_mem_W (L.rPool_sub_rScratch
      (L.rExtra_sub_rPool hm)))
    (fun hm ↦ Finset.disjoint_left.mp L.prep_W_disjoint_rCat L.prep.ok_mem_W hm)
    (L.active_disjoint_slice _ L.rAddr haddr_sub)
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact hnot_act_pool _ (L.rTrash_sub_rPool ((QRegister.mem_image L.rTrash _).mpr ⟨j, rfl⟩))
        (heq ▸ haddr_sub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact hnot_act_pool _ (L.rOh_sub_rPool ((QRegister.mem_image L.rOh _).mpr ⟨j, rfl⟩))
        (heq ▸ haddr_sub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact hnot_act_pool _ (L.rAncHi_sub_rPool ((QRegister.mem_image L.rAncHi _).mpr ⟨j, rfl⟩))
        (heq ▸ haddr_sub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))
    (fun hm ↦ hnot_act_pool L.ancQ L.ancQ_mem_rPool (haddr_sub hm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact hnot_act_pool _ (L.rExtra_sub_rPool ((QRegister.mem_image L.rExtra _).mpr ⟨j, rfl⟩))
        (heq ▸ haddr_sub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have ha := haddr_sub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      rw [QRegister.mem_image] at ha; rcases ha with ⟨ia, hia⟩
      exact L.hac.ne ia j (hia.trans heq))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have hp := L.rTrash_sub_rPool ((QRegister.mem_image L.rTrash _).mpr ⟨j, rfl⟩)
      rw [QRegister.mem_image] at hp; rcases hp with ⟨ip, hip⟩
      exact L.rOut_disjoint_rPool.ne i ip (heq.trans hip.symm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have hp := L.rOh_sub_rPool ((QRegister.mem_image L.rOh _).mpr ⟨j, rfl⟩)
      rw [QRegister.mem_image] at hp; rcases hp with ⟨ip, hip⟩
      exact L.rOut_disjoint_rPool.ne i ip (heq.trans hip.symm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have hp := L.rAncHi_sub_rPool ((QRegister.mem_image L.rAncHi _).mpr ⟨j, rfl⟩)
      rw [QRegister.mem_image] at hp; rcases hp with ⟨ip, hip⟩
      exact L.rOut_disjoint_rPool.ne i ip (heq.trans hip.symm))
    (fun hm ↦ by
      have hp := L.ancQ_mem_rPool
      rw [QRegister.mem_image] at hm hp; rcases hm with ⟨io, ho⟩; rcases hp with ⟨ip, hp⟩
      exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have hp := L.rExtra_sub_rPool ((QRegister.mem_image L.rExtra _).mpr ⟨j, rfl⟩)
      rw [QRegister.mem_image] at hp; rcases hp with ⟨ip, hip⟩
      exact L.rOut_disjoint_rPool.ne i ip (heq.trans hip.symm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      have hs := L.rOut_sub_rScratch ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
      rw [QRegister.mem_image] at hs; rcases hs with ⟨is, his⟩
      exact L.hsc.ne is j (his.trans heq))
    L.rTrash_disjoint_rOh
    L.rTrash_disjoint_rAncHi
    L.ancQ_not_mem_rTrash
    L.rTrash_disjoint_rExtra
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact hnot_cat_pool _ (L.rTrash_sub_rPool ((QRegister.mem_image L.rTrash _).mpr ⟨i, rfl⟩))
        ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    L.rOh_disjoint_rAncHi
    L.ancQ_not_mem_rOh
    L.rOh_disjoint_rExtra
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact hnot_cat_pool _ (L.rOh_sub_rPool ((QRegister.mem_image L.rOh _).mpr ⟨i, rfl⟩))
        ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    L.ancQ_not_mem_rAncHi
    L.rAncHi_disjoint_rExtra
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact hnot_cat_pool _ (L.rAncHi_sub_rPool ((QRegister.mem_image L.rAncHi _).mpr ⟨i, rfl⟩))
        ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    L.ancQ_not_mem_rExtra
    (hnot_cat_pool L.ancQ L.ancQ_mem_rPool)
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact hnot_cat_pool _ (L.rExtra_sub_rPool ((QRegister.mem_image L.rExtra _).mpr ⟨i, rfl⟩))
        ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩))
    (thcD N M) D.qroamTable W_tail U_mid_eff (L.midDyn v D)
    hok_not_W haddr_not_W hW_tail_disj_out
    (hUmid_pres_sys.mono (fun q hq ↦ Finset.mem_union_left _ (Finset.mem_union_left _ hq)))
    hmid_tr
  -- Step 6: Expand scratch from `rOut ++ rTR` to full `L.rScratch`!
  let f_out : BitAssignment n → Fin (thcWQroam N M aleph) → ZMod 2 := fun β ↦
    if β L.prep.wOk = 1 ∧ regNat L.rAddr β < thcD N M then D.qroamTable (regNat L.rAddr β) else 0
  have hf_out : ∀ β₁ β₂, (∀ q, q ∉ L.rOut.image → β₁ q = β₂ q) → f_out β₁ = f_out β₂ := by
    intro β₁ β₂ heq
    have hc : β₁ L.prep.wOk = β₂ L.prep.wOk :=
      heq L.prep.wOk (fun hm ↦
        Finset.disjoint_left.mp L.prep_W_disjoint_rScratch L.prep.ok_mem_W (L.rOut_sub_rScratch hm))
    have hr : regNat L.rAddr β₁ = regNat L.rAddr β₂ := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits _).symm; funext i
      exact heq (L.rAddr i) (fun hm ↦ by
        have ha := haddr_sub ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
        have hs := L.rOut_sub_rScratch hm
        rw [QRegister.mem_image] at ha hs; rcases ha with ⟨ia, hia⟩; rcases hs with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm))
    simp only [f_out, hc, hr]
  let U_xOut := xorLoadUnitary L.rOut f_out hf_out
  let U_qroam_eff := U_xOut * U_mid_eff * U_xOut
  have hUq_pres_sys : PreservesOutside (L.rSys.image ∪ {L.prep.wSw}) U_qroam_eff := by
    refine hUmid_pres_sys.conj_xorLoad L.rOut f_out hf_out (fun β₁ β₂ heq ↦ ?_)
      (Finset.disjoint_left.mpr fun q hq hm ↦ Finset.disjoint_left.mp hW_tail_disj_out hq
        (Finset.mem_union_left _ (Finset.mem_union_left _ hm)))
    have hc : β₁ L.prep.wOk = β₂ L.prep.wOk :=
      heq L.prep.wOk (fun hm ↦ hok_not_W (Finset.mem_union_left _ (Finset.mem_union_left _ hm)))
    have hr : regNat L.rAddr β₁ = regNat L.rAddr β₂ := by
      unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits _).symm; funext i
      exact heq (L.rAddr i) (fun hm ↦
        Finset.disjoint_left.mp haddr_not_W ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
        (Finset.mem_union_left _ (Finset.mem_union_left _ hm)))
    simp only [f_out, hc, hr]
  have hqroam_scr :
    CleanCatSim v L.rScratch L.rCat (L.rActive.image ∪ L.rCat.image ∪ L.rScratch.image)
      U_qroam_eff (L.qroamMidDyn v D) := by
    have hout_tr : L.rOut.DisjointWires rTR := by
      rw [QRegister.disjoint_iff]; intro i j heq
      have hp := htr_sub_pool ((QRegister.mem_image rTR _).mpr ⟨j, rfl⟩)
      rw [QRegister.mem_image] at hp; rcases hp with ⟨ip, hip⟩
      exact L.rOut_disjoint_rPool.ne i ip (heq.trans hip.symm)
    have hsub_scr : (L.rOut.concat rTR hout_tr).image ⊆ L.rScratch.image := fun q hm ↦ by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨idx, rfl⟩
      refine Fin.addCases (fun i ↦ ?_) (fun j ↦ ?_) idx
      · exact L.rOut_sub_rScratch ((QRegister.mem_image L.rOut _).mpr ⟨i,
          by simp [QRegister.concat_apply_left]⟩)
      · exact L.rPool_sub_rScratch (htr_sub_pool ((QRegister.mem_image rTR _).mpr ⟨j,
          by simp [QRegister.concat_apply_right]⟩))
    have hnew : ∀ q ∈ L.rScratch.image, q ∉ (L.rOut.concat rTR hout_tr).image → q ∉ W_tail :=
      fun q hq hnot hm ↦ by
      simp only [W_tail, Finset.mem_union, Finset.mem_singleton] at hm
      rcases hm with ((h | rfl) | h) | h
      · have ha := regMap_image_subset L.rActive (activeSysReg N M aleph) h
        rw [QRegister.mem_image] at ha hq; rcases ha with ⟨ia, hia⟩; rcases hq with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm)
      · have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W
        rw [QRegister.mem_image] at ha hq; rcases ha with ⟨ia, hia⟩; rcases hq with ⟨is, his⟩
        exact L.has.ne ia is (hia.trans his.symm)
      · rw [QRegister.mem_image] at h hq; rcases h with ⟨ic, hic⟩; rcases hq with ⟨is, his⟩
        exact L.hsc.ne is ic (his.trans hic.symm)
      · have hp := hpool_sub_tr ((QRegister.mem_image _ _).mpr ⟨Fin.natAdd 1 (by
            have hm' := (QRegister.mem_image _ _).mp h; exact Classical.choose hm'), by
            have hm' := (QRegister.mem_image _ _).mp h
            simpa only [QRegister.concat_apply_right] using Classical.choose_spec hm'⟩)
        apply hnot
        rw [QRegister.mem_image] at hp ⊢; rcases hp with ⟨j, rfl⟩
        exact ⟨Fin.natAdd _ j, by simp [QRegister.concat_apply_right]⟩
    have hcomm_scr : U_qroam_eff.1 * L.rScratch.basisOutcomeProjector 0 =
        L.rScratch.basisOutcomeProjector 0 * U_qroam_eff.1 :=
      hUq_pres_sys.comm_reg_projector L.rScratch (Finset.disjoint_left.mpr fun q hq hm ↦ by
        rcases Finset.mem_union.mp hm with h | h
        · have ha := regMap_image_subset L.rActive (activeSysReg N M aleph) h
          rw [QRegister.mem_image] at ha hq; rcases ha with ⟨ia, hia⟩; rcases hq with ⟨is, his⟩
          exact L.has.ne ia is (hia.trans his.symm)
        · rw [Finset.mem_singleton] at h; subst h
          have ha := PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W
          rw [QRegister.mem_image] at ha hq; rcases ha with ⟨ia, hia⟩; rcases hq with ⟨is, his⟩
          exact L.has.ne ia is (hia.trans his.symm)) 0
    have hW_sub_all : W_tail ⊆ L.rActive.image ∪ L.rCat.image ∪ L.rScratch.image := fun q hm ↦ by
      simp only [W_tail, Finset.mem_union, Finset.mem_singleton] at hm
      simp only [Finset.mem_union]
      rcases hm with ((h | rfl) | h) | h
      · exact Or.inl (Or.inl (regMap_image_subset L.rActive (activeSysReg N M aleph) h))
      · exact Or.inl (Or.inl (PrepRegs.map_W_subset
          (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W))
      · exact Or.inl (Or.inr h)
      · exact Or.inr (L.rPool_sub_rScratch (L.rPoolTail_sub_rPool h))
    exact (hqroam_cc.expand_scr hsub_scr hnew hcomm_scr).mono hW_sub_all
  -- Step 7: Match `U_qroam_eff` to `rActive.embedUnitary (selActiveUnitary hN D)` on `rScratch = 0`
  -- via `CleanCatSim.congr`!
  have hemb_comm_scr :
    (L.rActive.embedUnitary (selActiveUnitary hN D)).1 * L.rScratch.basisOutcomeProjector 0 =
      L.rScratch.basisOutcomeProjector 0 * (L.rActive.embedUnitary (selActiveUnitary hN D)).1 := by
    rw [QRegister.embedUnitary_val]
    exact L.rActive.embedMatrix_comm_of_disjoint L.rScratch L.has _ (compProj 0)
  have hemb_comm_cat :
    (L.rActive.embedUnitary (selActiveUnitary hN D)).1 * L.rCat.basisOutcomeProjector 0 =
      L.rCat.basisOutcomeProjector 0 * (L.rActive.embedUnitary (selActiveUnitary hN D)).1 := by
    rw [QRegister.embedUnitary_val]
    exact L.rActive.embedMatrix_comm_of_disjoint L.rCat L.hac _ (compProj 0)
  refine hqroam_scr.congr hemb_comm_scr hemb_comm_cat ?_
  apply matrix_ext_ket; intro β
  rw [← Matrix.mulVec_mulVec, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
  by_cases hscr0 : ∀ i, β (L.rScratch i) = 0
  · rw [ite_eq_left hscr0]
    -- Helper: `β w = 0` for any `w ∈ L.rScratch.image`
    have hβ_scr : ∀ w ∈ L.rScratch.image, β w = 0 := fun w hw ↦ by
      rw [QRegister.mem_image] at hw; rcases hw with ⟨i, rfl⟩; exact hscr0 i
    -- Evaluate RHS `(rActive.embedUnitary (selActiveUnitary hN D)).1 *ᵥ ket β`
    let α_act : BitAssignment (2 * N + thcBlockAncillasRaw N M aleph) := fun i ↦ β (L.rActive i)
    have hloc_act :
      basisBits (2 * N + thcBlockAncillasRaw N M aleph) (localIdx L.rActive β) = α_act := by
      unfold localIdx; rw [Equiv.apply_symm_apply]
    have hα_idx : regNat (activePrepRegs N M aleph).rIdx α_act = regNat L.prep.rIdx β := by
      rw [← hloc_act, ← regNat_regMap L.rActive (activePrepRegs N M aleph).rIdx β]; rfl
    have hα_coin : regNat (activePrepRegs N M aleph).rCoin α_act = regNat L.prep.rCoin β := by
      rw [← hloc_act, ← regNat_regMap L.rActive (activePrepRegs N M aleph).rCoin β]; rfl
    have hα_sys : localIdx (activeSysReg N M aleph) α_act = localIdx L.rSys β := rfl
    have hwr_sys_act : ∀ (bits : BitAssignment (2 * N)) (sw_new : ZMod 2),
        writeReg β L.rActive
          (writeReg (Function.update α_act (activePrepRegs N M aleph).wSw sw_new)
            (activeSysReg N M aleph) bits) =
        writeReg (Function.update β L.prep.wSw sw_new) L.rSys bits := fun bits sw_new ↦ by
      funext q
      by_cases ha : q ∈ L.rActive.image
      · rw [QRegister.mem_image] at ha; rcases ha with ⟨ia, rfl⟩
        rw [writeReg_apply_reg]
        by_cases hsys : ia ∈ (activeSysReg N M aleph).image
        · rw [QRegister.mem_image] at hsys; rcases hsys with ⟨j, rfl⟩
          rw [writeReg_apply_reg]
          change bits j = writeReg (Function.update β L.prep.wSw sw_new) L.rSys bits (L.rSys j)
          rw [writeReg_apply_reg]
        · have hnot_a : ia ∉ Set.range (activeSysReg N M aleph).wires :=
            fun ⟨j, hj⟩ ↦ hsys ((QRegister.mem_image _ _).mpr ⟨j, hj⟩)
          have hnot_n : L.rActive ia ∉ Set.range L.rSys.wires :=
            fun ⟨j, hj⟩ ↦ hnot_a ⟨j, L.rActive.wires.injective hj⟩
          rw [writeReg_apply_of_not_mem _ _ _ _ hnot_a, writeReg_apply_of_not_mem _ _ _ _ hnot_n]
          by_cases hsw : ia = (activePrepRegs N M aleph).wSw
          · subst hsw; simp [prep, PrepRegs.map]
          · have hsw_n : L.rActive ia ≠ L.prep.wSw := fun h ↦ hsw (L.rActive.wires.injective h)
            rw [Function.update_of_ne hsw, Function.update_of_ne hsw_n]
      · have hnot_act : q ∉ Set.range L.rActive.wires :=
          fun ⟨i, hi⟩ ↦ ha ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
        have hnot_sys : q ∉ Set.range L.rSys.wires :=
          fun ⟨j, hj⟩ ↦ hnot_act ⟨activeSysReg N M aleph j, hj⟩
        have hne_sw : q ≠ L.prep.wSw := fun h ↦ hnot_act ⟨(activePrepRegs N M aleph).wSw, h.symm⟩
        rw [writeReg_apply_of_not_mem _ _ _ _ hnot_act, writeReg_apply_of_not_mem _ _ _ _ hnot_sys,
          Function.update_of_ne hne_sw]
    -- Now split on `β L.prep.wOk = 0` vs `β L.prep.wOk = 1`!
    rcases bit_cases (β L.prep.wOk) with hok0 | hok1
    · -- Case 1: `β L.prep.wOk = 0`
      have hα_ok : α_act (activePrepRegs N M aleph).wOk = 0 := hok0
      have hrhs :
        (L.rActive.embedUnitary (selActiveUnitary hN D)).1 *ᵥ ket β = bitSign (β L.prep.wSw) •
        ket β := by
        rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]
        have hcol : ∀ l, (selActiveUnitary hN D).1 l (localIdx L.rActive β) =
            bitSign (β L.prep.wSw) * ket α_act l := fun l ↦ by
          change selActiveKet D (basisBits _ (localIdx L.rActive β)) l = _
          rw [hloc_act]; unfold selActiveKet; dsimp only; rw [ite_eq_left hα_ok]; rfl
        simp_rw [hcol]
        rw [Finset.sum_eq_single (localIdx L.rActive β)]
        · simp only [ket, basisState, Pi.single_apply,
            show localIdx L.rActive β = (basisBits _).symm α_act by
            rw [← hloc_act, Equiv.symm_apply_apply], ↓reduceIte, mul_one]
          congr 1; apply congrArg ket; funext q
          by_cases hm : q ∈ L.rActive.image
          · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
            rw [writeReg_apply_reg, hloc_act]
          · exact writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
              hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))
        · intro l _ hl
          have hne : l ≠ (basisBits _).symm α_act := by
            rwa [show (basisBits _).symm α_act = localIdx L.rActive β by rw [← hloc_act,
              Equiv.symm_apply_apply]]
          simp [ket, basisState, hne]
        · simp
      rw [hrhs]
      -- Evaluate LHS `U_qroam_eff *ᵥ ket β`: `f_out β = 0`, `rKeep = 0`, `wFlip = 0`, `U_sel *ᵥ ket
      -- β = bitSign (β wSw) • ket β`!
      have hx_id : xorLoadFn L.rOut f_out β = β := by
        funext q
        by_cases hm : q ∈ L.rOut.image
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
          rw [xorLoadFn_apply_reg]; simp [f_out, hok0]
        · exact xorLoadFn_apply_outside L.rOut f_out β q hm
      have hlt_id : ltRegFn L.wFlip L.prep.rCoin L.rKeep β = β := by
        have hk0 : regNat L.rKeep β = 0 := regNat_eq_zero_of_all_zero L.rKeep β
          (fun i ↦
            hβ_scr _ (L.rOut_sub_rScratch (L.rKeep_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i,
            rfl⟩))))
        unfold ltRegFn; simp [hk0, Function.update_eq_self]
      have hcsw_id : cswapRegFn L.wFlip L.rSelf L.rAlt β = β := by
        have hf0 : β L.wFlip = 0 := hβ_scr _ (L.rPool_sub_rScratch L.wFlip_mem_rPool)
        unfold cswapRegFn; simp [hf0]
      have htmp0 : β R.wTmp = 0 :=
        hβ_scr _ (L.rPool_sub_rScratch (L.rPoolTail_sub_rPool (wireAt_mem_image L.rPoolTail 0 _)))
      have hen0 : β R.wEn = 0 :=
        hβ_scr _ (L.rPool_sub_rScratch (L.rPoolTail_sub_rPool (wireAt_mem_image L.rPoolTail 1 _)))
      have hD_id : (thcStepDUnitary R (N + M) D.anglesTable).1 *ᵥ ket β = ket β := by
        rw [thcStepDUnitary_mulVec_ket hN R (N + M) D.anglesTable β htmp0 hen0]
        change R.rSys.embedMatrix (if β L.prep.wOk = 1 ∧ _ then _ else 1) *ᵥ ket β = ket β
        simp [hok0, QRegister.embedMatrix_one, Matrix.one_mulVec]
      have hUsel_β : U_sel.1 *ᵥ ket β = bitSign (β L.prep.wSw) • ket β := by
        dsimp only [U_sel]; unfold thcSelectUnitary
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, hD_id, ket_mSwCirc]
        change (thcStepDUnitary R (N + M) D.anglesTable).1 *ᵥ
          (if β L.prep.wOk = 1 then _ else bitSign (β L.prep.wSw) • ket β) = _
        rw [ite_eq_right (by rw [hok0]; exact zero_ne_one), Matrix.mulVec_smul, hD_id]
      dsimp only [U_qroam_eff, U_mid_eff, U_xOut, U_lt, C_sw]
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, xorLoadUnitary, ltRegUnitary,
        cswapRegUnitary,
        involUnitary_mulVec_ket, hx_id, hlt_id, hcsw_id, hUsel_β, Matrix.mulVec_smul]
    · -- Case 2: `β L.prep.wOk = 1`
      have hα_ok : α_act (activePrepRegs N M aleph).wOk ≠ 0 := by
        change β L.prep.wOk ≠ 0; rw [hok1]; exact one_ne_zero
      let x := regNat L.prep.rIdx β
      let j := regNat L.prep.rCoin β
      let R0 :=
        orbReflOp N (givensVec beth (D.anglesTable (D.effMu x j))) (bitFin2 (β L.prep.wSigma))
      let R1 := if D.eff1b x j = 1 then 1
                else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x j))) (bitFin2
                  (β L.prep.wTau))
      let Mop : Operator (2 ^ (2 * N)) := if β L.prep.wSw = 0 then R1 * R0 else R0 * R1
      have hrhs : (L.rActive.embedUnitary (selActiveUnitary hN D)).1 *ᵥ ket β =
          bitSign (D.effSgn x j) • (L.rSys.embedMatrix Mop *ᵥ
            ket (Function.update β L.prep.wSw (β L.prep.wSw + 1))) := by
        rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket]
        have hcol : ∀ l, (selActiveUnitary hN D).1 l (localIdx L.rActive β) =
            bitSign (D.effSgn x j) *
              (∑ m : Fin (2 ^ (2 * N)), Mop m (localIdx L.rSys β) *
                ket (writeReg (Function.update α_act (activePrepRegs N M aleph).wSw (β L.prep.wSw +
                  1))
                  (activeSysReg N M aleph) (basisBits (2 * N) m)) l) := fun l ↦ by
          change selActiveKet D (basisBits _ (localIdx L.rActive β)) l = _
          rw [hloc_act]; unfold selActiveKet; dsimp only
          rw [ite_eq_right hα_ok, hα_idx, hα_coin]
          simp only [Pi.smul_apply, smul_eq_mul, embedMatrix_mulVec_ket, Finset.sum_apply]
          have hloc_upd : localIdx (activeSysReg N M aleph)
              (Function.update α_act (activePrepRegs N M aleph).wSw (α_act
                (activePrepRegs N M aleph).wSw + 1)) =
              localIdx L.rSys β := by
            rw [← hα_sys]; unfold localIdx; congr 1; funext i
            exact Function.update_of_ne (fun h ↦ activeSysReg_disjoint_prep N M aleph _
              (activePrepRegs N M aleph).sw_mem_W ((QRegister.mem_image _ _).mpr ⟨i, h⟩)) _ _
          rw [hloc_upd]; rfl
        simp_rw [hcol, mul_smul, ← Finset.smul_sum, Finset.sum_smul]
        congr 1
        rw [Finset.sum_comm, embedMatrix_mulVec_ket]
        have hloc_b :
          localIdx L.rSys (Function.update β L.prep.wSw (β L.prep.wSw + 1)) = localIdx L.rSys β :=
          by
          unfold localIdx; congr 1; funext i
          exact Function.update_of_ne (fun h ↦ by
            have h1 :=
              L.rActive.wires.injective (show L.rActive (activeSysReg N M aleph i) =
              L.rActive (activePrepRegs N M aleph).wSw from h)
            exact activeSysReg_disjoint_prep N M aleph _ (activePrepRegs N M aleph).sw_mem_W
              ((QRegister.mem_image _ _).mpr ⟨i, h1⟩)) _ _
        rw [hloc_b]
        refine Finset.sum_congr rfl fun m _ ↦ ?_
        let γm := writeReg (Function.update α_act (activePrepRegs N M aleph).wSw (β L.prep.wSw + 1))
          (activeSysReg N M aleph) (basisBits (2 * N) m)
        rw [Finset.sum_eq_single ((basisBits _).symm γm)]
        · simp only [ket, basisState, Pi.single_apply, γm, ↓reduceIte, mul_one,
            Equiv.apply_symm_apply]
          rw [hwr_sys_act (basisBits (2 * N) m) (β L.prep.wSw + 1)]
        · intro l _ hl; simp [ket, basisState, γm, hl]
        · simp
      rw [hrhs]
      -- Trace LHS `U_xOut * U_lt * C_sw * U_sel * C_sw * U_lt * U_xOut *ᵥ ket β`!
      let β1 := xorLoadFn L.rOut f_out β
      let β2 := ltRegFn L.wFlip L.prep.rCoin L.rKeep β1
      let β3 := cswapRegFn L.wFlip L.rSelf L.rAlt β2
      -- Track unchanged wires through `β → β1 → β2 → β3`!
      have hβ1_out : ∀ q, q ∉ L.rOut.image → β1 q = β q :=
        fun q hq ↦ xorLoadFn_apply_outside L.rOut f_out β q hq
      have hβ2_out : ∀ q, q ≠ L.wFlip → β2 q = β1 q := fun q hq ↦ Function.update_of_ne hq _ _
      have hβ3_out : ∀ q, q ∉ L.rSelf.image → q ∉ L.rAlt.image → β3 q = β2 q := fun q h1 h2 ↦
        cswapRegFn_apply_outside L.wFlip L.rSelf L.rAlt β2 q h1 h2
      have hβ3_not_out_flip : ∀ q, q ∉ L.rOut.image → q ≠ L.wFlip → β3 q = β q := fun q h1 h2 ↦ by
        rw [hβ3_out q (fun hm ↦ h1 (L.rSelf_sub_rOut hm)) (fun hm ↦ h1 (L.rAlt_sub_rOut hm)),
          hβ2_out q h2, hβ1_out q h1]
      have hact_not_out_flip : ∀ w ∈ L.rActive.image, w ∉ L.rOut.image ∧ w ≠ L.wFlip := fun w hw ↦
        ⟨fun hm ↦ by
            have hs := L.rOut_sub_rScratch hm
            rw [QRegister.mem_image] at hw hs; rcases hw with ⟨ia, ha⟩; rcases hs with ⟨is, hs⟩
            exact L.has.ne ia is (ha.trans hs.symm),
         fun heq ↦ by
            have hs := L.rPool_sub_rScratch (heq ▸ L.wFlip_mem_rPool)
            rw [QRegister.mem_image] at hw hs; rcases hw with ⟨ia, ha⟩; rcases hs with ⟨is, hs⟩
            exact L.has.ne ia is (ha.trans hs.symm)⟩
      have hβ3_act : ∀ w ∈ L.rActive.image, β3 w = β w := fun w hw ↦
        hβ3_not_out_flip w (hact_not_out_flip w hw).1 (hact_not_out_flip w hw).2
      have hβ3_tmp : β3 R.wTmp = 0 := by
        have h1 : R.wTmp ∈ L.rPoolTail.image := wireAt_mem_image L.rPoolTail 0 _
        rw [hβ3_not_out_flip R.wTmp
          (fun hm ↦ by
            have hp := L.rPoolTail_sub_rPool h1
            rw [QRegister.mem_image] at hm hp; rcases hm with ⟨io, ho⟩; rcases hp with ⟨ip, hp⟩
            exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
          (fun heq ↦ L.wFlip_not_mem_rPoolTail (heq ▸ h1))]
        exact hβ_scr _ (L.rPool_sub_rScratch (L.rPoolTail_sub_rPool h1))
      have hβ3_en : β3 R.wEn = 0 := by
        have h1 : R.wEn ∈ L.rPoolTail.image := wireAt_mem_image L.rPoolTail 1 _
        rw [hβ3_not_out_flip R.wEn
          (fun hm ↦ by
            have hp := L.rPoolTail_sub_rPool h1
            rw [QRegister.mem_image] at hm hp; rcases hm with ⟨io, ho⟩; rcases hp with ⟨ip, hp⟩
            exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm))
          (fun heq ↦ L.wFlip_not_mem_rPoolTail (heq ▸ h1))]
        exact hβ_scr _ (L.rPool_sub_rScratch (L.rPoolTail_sub_rPool h1))
      have hβ3_good : β3 R.wGood = 1 := by
        change β3 L.prep.wOk = 1
        rw [hβ3_act _ (PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.ok_mem_W),
          hok1]
      have hβ3_sw : β3 R.wSw = β L.prep.wSw :=
        hβ3_act _ (PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W)
      have hβ3_sg : β3 R.wSigma = β L.prep.wSigma :=
        hβ3_act _ (PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.sigma_mem_W)
      have hβ3_ta : β3 R.wTau = β L.prep.wTau :=
        hβ3_act _ (PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive L.prep.tau_mem_W)
      -- Unpack `R.rMu, R.rNu, R.wIs1b, R.wSgn` on `β3`!
      have hβ1_rOut : ∀ i : Fin (thcWQroam N M aleph),
          β1 (L.rOut i) = if x < thcD N M then D.qroamTable x i else 0 := fun i ↦ by
        dsimp only [β1]
        rw [xorLoadFn_apply_reg, hβ_scr _ (L.rOut_sub_rScratch ((QRegister.mem_image _ _).mpr ⟨i,
          rfl⟩)), zero_add]
        dsimp only [f_out]
        have hx_addr : regNat L.rAddr β = x := regNat_castReg L.prep.rIdx L.hnFlat_eq_rd β
        simp only [hok1, true_and, hx_addr]
        by_cases hx : x < thcD N M <;> simp [hx]
      have hβ3_fields : regNat R.rMu β3 = D.effMu x j ∧ regNat R.rNu β3 = D.effNu x j ∧
          β3 R.wIs1b = D.eff1b x j ∧ β3 R.wSgn = D.effSgn x j := by
        have hβ2_flip : β2 L.wFlip = if regNat L.prep.rCoin β1 < regNat L.rKeep β1 then 1 else 0 :=
          by
          unfold β2 ltRegFn
          rw [Function.update_self, hβ1_out L.wFlip (fun hm ↦ by
            have hp := L.wFlip_mem_rPool
            rw [QRegister.mem_image] at hm hp; rcases hm with ⟨io, ho⟩; rcases hp with ⟨ip, hp⟩
            exact L.rOut_disjoint_rPool.ne io ip (ho.trans hp.symm)),
            hβ_scr _ (L.rPool_sub_rScratch L.wFlip_mem_rPool), zero_add]
        have hβ1_coin : regNat L.prep.rCoin β1 = j := by
          unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits aleph).symm;
          funext i
          exact hβ1_out (L.prep.rCoin i) (hact_not_out_flip _ (hcoin_sub
            ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))).1
        have hβ2_rOut : ∀ i : Fin (thcWQroam N M aleph), β2 (L.rOut i) = β1 (L.rOut i) := fun i ↦
          hβ2_out (L.rOut i) (fun heq ↦ by
            have hp := L.wFlip_mem_rPool
            rw [QRegister.mem_image] at hp; rcases hp with ⟨ip, hp⟩
            exact L.rOut_disjoint_rPool.ne i ip (heq.trans hp.symm))
        by_cases hx : x < thcD N M
        · have hβ1_keep : regNat L.rKeep β1 = D.keep ⟨x, hx⟩ := by
            apply regNat_eq_of_testBit L.rKeep β1 (D.keep ⟨x, hx⟩) (D.hkeep ⟨x, hx⟩)
            intro i
            rw [L.rKeep_eq, hβ1_rOut, ite_eq_left hx]; unfold THCPreparedData.qroamTable
            rw [dite_eq_left hx]; dsimp only
            have hi := i.isLt
            rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
              ite_eq_right (by omega),
              ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
                ite_eq_right (by omega),
              Nat.add_sub_cancel_left]
          have hβ2_fl : β2 L.wFlip = if j < D.keep ⟨x, hx⟩ then 1 else 0 := by
            rw [hβ2_flip, hβ1_coin, hβ1_keep]
          have hβ3_self : ∀ i : Fin (2 * thcAOrb N M + 2),
              β3 (L.rSelf i) = if j < D.keep ⟨x, hx⟩ then β1 (L.rAlt i) else β1 (L.rSelf i) :=
                fun i ↦ by
            by_cases hj : j < D.keep ⟨x, hx⟩
            · have hf1 : β2 L.wFlip = 1 := by rw [hβ2_fl, ite_eq_left hj]
              rw [ite_eq_left hj]; dsimp only [β3]
              rw [cswapRegFn_apply_left L.wFlip L.rSelf L.rAlt β2 hf1 i, L.rAlt_eq]
              exact hβ2_rOut _
            · have hf0 : β2 L.wFlip ≠ 1 := by rw [hβ2_fl, ite_eq_right hj]; exact zero_ne_one
              rw [ite_eq_right hj]; dsimp only [β3]; unfold cswapRegFn;
              rw [ite_eq_right hf0, L.rSelf_eq]
              exact hβ2_rOut _
          have hmu_lt : ∀ idx : Fin (thcD N M), THCPreparedData.orbMu idx < 2 ^ thcAOrb N M :=
            fun idx ↦ lt_of_lt_of_le (THCPreparedData.orbMu_lt idx) (thcOrb_le_two_pow_aOrb N M)
          have hnu_lt : ∀ idx : Fin (thcD N M), THCPreparedData.orbNu idx < 2 ^ thcAOrb N M :=
            fun idx ↦ lt_of_lt_of_le (THCPreparedData.orbNu_lt hN idx) (thcOrb_le_two_pow_aOrb N M)
          have hunpack_mu : ∀ (idx : Fin (thcD N M)) (i : Fin (thcAOrb N M)),
              (if j < D.keep ⟨x, hx⟩ then β1 (L.rAlt ⟨i.val, by omega⟩) else β1 (L.rSelf ⟨i.val,
                by omega⟩)) =
              if (THCPreparedData.orbMu (D.effIdx x j hx)).testBit i.val then 1 else 0 :=
                fun _ i ↦ by
            have hi := i.isLt
            by_cases hj : j < D.keep ⟨x, hx⟩
            · rw [ite_eq_left hj]; unfold THCPreparedData.effIdx;
              rw [ite_eq_left hj, L.rAlt_eq, hβ1_rOut, ite_eq_left hx]
              unfold THCPreparedData.qroamTable; rw [dite_eq_left hx]; dsimp only
              rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
                ite_eq_right (by omega),
                ite_eq_left (by omega), Nat.add_sub_cancel_left]
            · rw [ite_eq_right hj]; unfold THCPreparedData.effIdx;
              rw [ite_eq_right hj, L.rSelf_eq, hβ1_rOut, ite_eq_left hx]
              unfold THCPreparedData.qroamTable; rw [dite_eq_left hx]; dsimp only
              rw [ite_eq_left hi]
          have hunpack_nu : ∀ (i : Fin (thcAOrb N M)),
              (if j < D.keep ⟨x, hx⟩ then β1 (L.rAlt ⟨thcAOrb N M + i.val,
                by omega⟩) else β1 (L.rSelf ⟨thcAOrb N M + i.val, by omega⟩)) =
              if (THCPreparedData.orbNu (D.effIdx x j hx)).testBit i.val then 1 else 0 := fun i ↦ by
            have hi := i.isLt
            by_cases hj : j < D.keep ⟨x, hx⟩
            · rw [ite_eq_left hj]; unfold THCPreparedData.effIdx;
              rw [ite_eq_left hj, L.rAlt_eq, hβ1_rOut, ite_eq_left hx]
              unfold THCPreparedData.qroamTable; rw [dite_eq_left hx]; dsimp only
              rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
                ite_eq_right (by omega),
                ite_eq_right (by omega), ite_eq_left (by omega),
                show 2 * thcAOrb N M + 2 + (thcAOrb N M + i.val) - (3 * thcAOrb N M + 2) =
                  i.val by omega]
            · rw [ite_eq_right hj]; unfold THCPreparedData.effIdx;
              rw [ite_eq_right hj, L.rSelf_eq, hβ1_rOut, ite_eq_left hx]
              unfold THCPreparedData.qroamTable; rw [dite_eq_left hx]; dsimp only
              rw [ite_eq_right (by omega), ite_eq_left (by omega), Nat.add_sub_cancel_left]
          refine ⟨?_, ?_, ?_, ?_⟩
          · rw [THCPreparedData.effMu, dite_eq_left hx]
            apply regNat_eq_of_testBit R.rMu β3 _ (hmu_lt _)
            intro i
            have h := hβ3_self ⟨i.val, by omega⟩
            have hreq : L.rSelf ⟨i.val, by omega⟩ = R.rMu i := by
              rw [L.rSelf_eq]; simp [R, selRegs, rSelfMu, regSlice_apply]
            rw [← hreq, h]; exact hunpack_mu (D.effIdx x j hx) i
          · rw [THCPreparedData.effNu, dite_eq_left hx]
            apply regNat_eq_of_testBit R.rNu β3 _ (hnu_lt _)
            intro i
            have h := hβ3_self ⟨thcAOrb N M + i.val, by omega⟩
            have hreq : L.rSelf ⟨thcAOrb N M + i.val, by omega⟩ = R.rNu i := by
              rw [L.rSelf_eq]; simp [R, selRegs, rSelfNu, regSlice_apply]
            rw [← hreq, h]; exact hunpack_nu i
          · rw [THCPreparedData.eff1b, dite_eq_left hx]
            have h := hβ3_self ⟨2 * thcAOrb N M, by omega⟩
            have hreq : L.rSelf ⟨2 * thcAOrb N M, by omega⟩ = R.wIs1b := by
              rw [L.rSelf_eq]; simp [R, selRegs, wSelf1b, wireAt]
            rw [← hreq, h]
            by_cases hj : j < D.keep ⟨x, hx⟩
            · rw [ite_eq_left hj]; unfold THCPreparedData.effIdx;
              rw [ite_eq_left hj, L.rAlt_eq, hβ1_rOut, ite_eq_left hx]
              unfold THCPreparedData.qroamTable; rw [dite_eq_left hx]; dsimp only
              rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
                ite_eq_right (by omega),
                ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_left (by omega)]
            · rw [ite_eq_right hj]; unfold THCPreparedData.effIdx;
              rw [ite_eq_right hj, L.rSelf_eq, hβ1_rOut, ite_eq_left hx]
              unfold THCPreparedData.qroamTable; rw [dite_eq_left hx]; dsimp only
              rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_left rfl]
          · rw [THCPreparedData.effSgn, dite_eq_left hx]
            have h := hβ3_self ⟨2 * thcAOrb N M + 1, by omega⟩
            have hreq : L.rSelf ⟨2 * thcAOrb N M + 1, by omega⟩ = R.wSgn := by
              rw [L.rSelf_eq]; simp [R, selRegs, wSelfSgn, wireAt]
            rw [← hreq, h]
            by_cases hj : j < D.keep ⟨x, hx⟩
            · rw [ite_eq_left hj]; unfold THCPreparedData.effIdx;
              rw [ite_eq_left hj, L.rAlt_eq, hβ1_rOut, ite_eq_left hx]
              unfold THCPreparedData.qroamTable; rw [dite_eq_left hx]; dsimp only
              rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
                ite_eq_right (by omega),
                ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
                  ite_eq_left (by omega)]
            · rw [ite_eq_right hj]; unfold THCPreparedData.effIdx;
              rw [ite_eq_right hj, L.rSelf_eq, hβ1_rOut, ite_eq_left hx]
              unfold THCPreparedData.qroamTable; rw [dite_eq_left hx]; dsimp only
              rw [ite_eq_right (by omega), ite_eq_right (by omega), ite_eq_right (by omega),
                ite_eq_left rfl]
          -- Subcase `x ≥ d` (with `wOk = 1`): `rOut` stays `0`, `rKeep = 0`, `wFlip = 0`, `eff* =
          -- 0`!
        · have hβ1_zero : ∀ i, β1 (L.rOut i) = 0 := fun i ↦ by rw [hβ1_rOut, ite_eq_right hx]
          have hβ1_keep0 : regNat L.rKeep β1 = 0 :=
            regNat_eq_zero_of_all_zero L.rKeep β1 (fun i ↦ hβ1_zero _)
          have hβ2_fl0 : β2 L.wFlip = 0 := by rw [hβ2_flip, hβ1_keep0]; simp
          have hβ3_rOut0 : ∀ i, β3 (L.rOut i) = 0 := fun i ↦ by
            have hne1 : β2 L.wFlip ≠ 1 := by rw [hβ2_fl0]; exact zero_ne_one
            dsimp only [β3]; unfold cswapRegFn; rw [ite_eq_right hne1, hβ2_rOut i, hβ1_zero i]
          rw [THCPreparedData.effMu, dite_eq_right hx, THCPreparedData.effNu, dite_eq_right hx,
            THCPreparedData.eff1b, dite_eq_right hx, THCPreparedData.effSgn, dite_eq_right hx]
          exact ⟨regNat_eq_zero_of_all_zero R.rMu β3 (fun i ↦ hβ3_rOut0 _),
            regNat_eq_zero_of_all_zero R.rNu β3 (fun i ↦ hβ3_rOut0 _),
            hβ3_rOut0 _, hβ3_rOut0 _⟩
      -- Apply `thcSelectUnitary_mulVec_good` on `β3`!
      have hUsel_β3 : U_sel.1 *ᵥ ket β3 =
          bitSign (D.effSgn x j) •
            (L.rSys.embedMatrix Mop *ᵥ ket (Function.update β3 L.prep.wSw (β L.prep.wSw + 1))) := by
        have hgood :=
          thcSelectUnitary_mulVec_good hN R (N + M) D.anglesTable β3 hβ3_tmp hβ3_en hβ3_good
        rw [show U_sel = thcSelectUnitary R (N + M) D.anglesTable from rfl, hgood]
        dsimp only
        have hmu_lt : D.effMu x j < N + M := by
          unfold THCPreparedData.effMu; split_ifs with hx
          · exact THCPreparedData.orbMu_lt _
          · omega
        have hnu_lt : D.effNu x j < N + M := by
          unfold THCPreparedData.effNu; split_ifs with hx
          · exact THCPreparedData.orbNu_lt hN _
          · omega
        have hupd_eq :
          Function.update β3 R.wSw (β3 R.wSw + 1) = Function.update β3 L.prep.wSw (β L.prep.wSw +
          1) := by
          rw [hβ3_sw]; rfl
        have hμ' : regNat R.rMu (Function.update β3 R.wSw (β3 R.wSw + 1)) = D.effMu x j := by
          rw [← hβ3_fields.1]; unfold regNat localIdx; apply congrArg Fin.val;
          apply congrArg (basisBits _).symm; funext i
          exact Function.update_of_ne (THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_mu i) R.ht_sw
            (by decide)) _ _
        have hν' : regNat R.rNu (Function.update β3 R.wSw (β3 R.wSw + 1)) = D.effNu x j := by
          rw [← hβ3_fields.2.1]; unfold regNat localIdx; apply congrArg Fin.val;
          apply congrArg (basisBits _).symm; funext i
          exact Function.update_of_ne (THCSelectRegs.ne_of_tag R.tag _ _ (R.ht_nu i) R.ht_sw
            (by decide)) _ _
        have his' : Function.update β3 R.wSw (β3 R.wSw + 1) R.wIs1b = D.eff1b x j := by
          rw [Function.update_of_ne (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_is1b R.ht_sw
            (by decide)), hβ3_fields.2.2.1]
        have hsg' : Function.update β3 R.wSw (β3 R.wSw + 1) R.wSigma = β L.prep.wSigma := by
          rw [Function.update_of_ne (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_sigma R.ht_sw
            (by decide)), hβ3_sg]
        have hta' : Function.update β3 R.wSw (β3 R.wSw + 1) R.wTau = β L.prep.wTau := by
          rw [Function.update_of_ne (THCSelectRegs.ne_of_tag R.tag _ _ R.ht_tau R.ht_sw
            (by decide)), hβ3_ta]
        rw [hupd_eq] at hμ' hν' his' hsg' hta'
        rw [hβ3_fields.2.2.2, hupd_eq]; congr 1; congr 1
        dsimp only [Mop, R0, R1]
        rcases bit_cases (β L.prep.wSw) with hs | hs
        · have hs' : Function.update β3 L.prep.wSw (β L.prep.wSw + 1) R.wSw = 1 := by
            change Function.update β3 L.prep.wSw (β L.prep.wSw + 1) L.prep.wSw = 1; simp [hs]
          rw [hs', hμ', hν', his', hsg', hta']
          simp only [hβ3_sw, hs, hβ3_fields.1, hβ3_fields.2.2.1, hβ3_sg,
            hmu_lt, hnu_lt, zero_ne_one, false_and, not_false_eq_true, ↓reduceIte]
          congr 1; rcases bit_cases (D.eff1b x j) with h1b | h1b <;> simp [h1b]
        · have hs' : Function.update β3 L.prep.wSw (β L.prep.wSw + 1) R.wSw = 0 := by
            change Function.update β3 L.prep.wSw (β L.prep.wSw + 1) L.prep.wSw = 0
            simp [hs, CharTwo.add_self_eq_zero]
          rw [hs', hμ', hν', his', hsg', hta']
          simp only [hβ3_sw, hs, hβ3_fields.2.1, hβ3_fields.2.2.1, hβ3_ta,
            hmu_lt, hnu_lt, zero_ne_one, one_ne_zero, false_and, not_false_eq_true, ↓reduceIte]
          congr 1; rcases bit_cases (D.eff1b x j) with h1b | h1b <;> simp [h1b]
      -- Uncompute `C_sw`, `U_lt`, `U_xOut` on every `l`-branch (commutes past `rSys` and `wSw`)!
      have huncomp : ∀ (l : Fin (2 ^ (2 * N))),
          xorLoadFn L.rOut f_out (ltRegFn L.wFlip L.prep.rCoin L.rKeep
            (cswapRegFn L.wFlip L.rSelf L.rAlt
              (writeReg (Function.update β3 L.prep.wSw (β L.prep.wSw + 1)) L.rSys (basisBits (2 *
                N) l)))) =
          writeReg (Function.update β L.prep.wSw (β L.prep.wSw + 1)) L.rSys (basisBits (2 * N) l) :=
            fun l ↦ by
        let δ :=
          writeReg (Function.update β3 L.prep.wSw (β L.prep.wSw + 1)) L.rSys (basisBits (2 * N) l)
        have hδ_eq : ∀ q, q ∉ L.rSys.image → q ≠ L.prep.wSw → δ q = β3 q := fun q hqs hqw ↦ by
          dsimp only [δ]
          rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
            hi⟩ ↦ hqs ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)),
            Function.update_of_ne hqw]
        have hfl_eq : δ L.wFlip = β2 L.wFlip := by
          rw [hδ_eq L.wFlip (fun hm ↦
            (hact_not_out_flip _ (regMap_image_subset L.rActive _ hm)).2 rfl)
            (fun heq ↦
              (hact_not_out_flip _ (PrepRegs.map_W_subset
              (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W)).2 heq.symm)]
          dsimp only [β3]
          exact cswapRegFn_apply_outside L.wFlip L.rSelf L.rAlt β2 L.wFlip hflip_self hflip_alt
        have hstep1 : cswapRegFn L.wFlip L.rSelf L.rAlt δ =
            writeReg (Function.update β2 L.prep.wSw (β L.prep.wSw + 1)) L.rSys (basisBits (2 *
              N) l) := by
          funext q
          by_cases h1 : q ∈ L.rSelf.image
          · rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, rfl⟩
            have hns : L.rSelf i ∉ Set.range L.rSys.wires := fun ⟨k, hk⟩ ↦
              (hact_not_out_flip _ (regMap_image_subset L.rActive _ ((QRegister.mem_image _ _).mpr
                ⟨k, hk⟩))).1
                (L.rSelf_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
            have hnw : L.rSelf i ≠ L.prep.wSw := fun heq ↦
              (hact_not_out_flip _ (PrepRegs.map_W_subset
                (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W)).1
                (heq ▸ L.rSelf_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
            rw [writeReg_apply_of_not_mem _ _ _ _ hns, Function.update_of_ne hnw]
            by_cases hf : β2 L.wFlip = 1
            · rw [cswapRegFn_apply_left L.wFlip L.rSelf L.rAlt δ (hfl_eq.trans hf) i,
                hδ_eq (L.rAlt i) (fun hm ↦
                  (hact_not_out_flip _ (regMap_image_subset L.rActive _ hm)).1
                  (L.rAlt_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))
                  (fun heq ↦
                    (hact_not_out_flip _ (PrepRegs.map_W_subset
                    (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W)).1
                    (heq ▸ L.rAlt_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))]
              dsimp only [β3]
              exact cswapRegFn_apply_right L.wFlip L.rSelf L.rAlt L.rSelf_disjoint_rAlt β2 hf i
            · unfold cswapRegFn
              rw [ite_eq_right (by rwa [hfl_eq]),
                hδ_eq (L.rSelf i) (fun hm ↦ hns ((QRegister.mem_image _ _).mp hm)) hnw]
              dsimp only [β3]; unfold cswapRegFn; rw [ite_eq_right hf]
          · by_cases h2 : q ∈ L.rAlt.image
            · rw [QRegister.mem_image] at h2; rcases h2 with ⟨i, rfl⟩
              have hns : L.rAlt i ∉ Set.range L.rSys.wires := fun ⟨k, hk⟩ ↦
                (hact_not_out_flip _ (regMap_image_subset L.rActive _ ((QRegister.mem_image _ _).mpr
                  ⟨k, hk⟩))).1
                  (L.rAlt_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
              have hnw : L.rAlt i ≠ L.prep.wSw := fun heq ↦
                (hact_not_out_flip _ (PrepRegs.map_W_subset
                  (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W)).1
                  (heq ▸ L.rAlt_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
              rw [writeReg_apply_of_not_mem _ _ _ _ hns, Function.update_of_ne hnw]
              by_cases hf : β2 L.wFlip = 1
              · rw [cswapRegFn_apply_right L.wFlip L.rSelf L.rAlt L.rSelf_disjoint_rAlt δ
                  (hfl_eq.trans hf) i,
                  hδ_eq (L.rSelf i) (fun hm ↦
                    (hact_not_out_flip _ (regMap_image_subset L.rActive _ hm)).1
                    (L.rSelf_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))
                    (fun heq ↦
                      (hact_not_out_flip _ (PrepRegs.map_W_subset
                      (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W)).1
                      (heq ▸ L.rSelf_sub_rOut ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))]
                dsimp only [β3]
                exact cswapRegFn_apply_left L.wFlip L.rSelf L.rAlt β2 hf i
              · unfold cswapRegFn
                rw [ite_eq_right (by rwa [hfl_eq]),
                  hδ_eq (L.rAlt i) (fun hm ↦ hns ((QRegister.mem_image _ _).mp hm)) hnw]
                dsimp only [β3]; unfold cswapRegFn; rw [ite_eq_right hf]
            · rw [cswapRegFn_apply_outside L.wFlip L.rSelf L.rAlt δ q h1 h2]
              by_cases hqs : q ∈ L.rSys.image
              · rw [QRegister.mem_image] at hqs; rcases hqs with ⟨i, rfl⟩
                dsimp only [δ]; rw [writeReg_apply_reg, writeReg_apply_reg]
              · have hnot : q ∉ Set.range L.rSys.wires :=
                  fun ⟨i, hi⟩ ↦ hqs ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
                dsimp only [δ];
                rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot]
                by_cases hqw : q = L.prep.wSw
                · subst hqw; simp
                · rw [Function.update_of_ne hqw, Function.update_of_ne hqw, hβ3_out q h1 h2]
        rw [hstep1]
        have hstep2 : ltRegFn L.wFlip L.prep.rCoin L.rKeep
            (writeReg (Function.update β2 L.prep.wSw (β L.prep.wSw + 1)) L.rSys (basisBits (2 *
              N) l)) =
            writeReg (Function.update β1 L.prep.wSw (β L.prep.wSw + 1)) L.rSys (basisBits (2 *
              N) l) := by
          have hc_eq :
            regNat L.prep.rCoin (writeReg (Function.update β2 L.prep.wSw (β L.prep.wSw +
            1)) L.rSys (basisBits (2 * N) l)) =
              regNat L.prep.rCoin β1 := by
            unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits aleph).symm;
            funext i
            rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨k, hk⟩ ↦ Finset.disjoint_left.mp hcoin_W
                ((QRegister.mem_image _ _).mpr ⟨i,
                  rfl⟩) (Finset.mem_union_left _ (Finset.mem_union_left _
                  (Finset.mem_union_left _ ((QRegister.mem_image _ _).mpr ⟨k, hk⟩))))),
              Function.update_of_ne (THCSelectRegs.ne_of_tag L.prep.tag _ _
                (L.prep.ht_coin i) L.prep.ht_sw (by decide)),
              hβ2_out _ (fun heq ↦ hflip_coin ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))]
          have hk_eq :
            regNat L.rKeep (writeReg (Function.update β2 L.prep.wSw (β L.prep.wSw +
            1)) L.rSys (basisBits (2 * N) l)) =
              regNat L.rKeep β1 := by
            unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits aleph).symm;
            funext i
            rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨k, hk⟩ ↦ Finset.disjoint_left.mp hkeep_W
                ((QRegister.mem_image _ _).mpr ⟨i,
                  rfl⟩) (Finset.mem_union_left _ (Finset.mem_union_left _
                  (Finset.mem_union_left _ ((QRegister.mem_image _ _).mpr ⟨k, hk⟩))))),
              Function.update_of_ne (fun heq ↦ Finset.disjoint_left.mp hkeep_W
                ((QRegister.mem_image _ _).mpr ⟨i,
                  rfl⟩) (Finset.mem_union_left _ (Finset.mem_union_left _
                  (Finset.mem_union_right _ (Finset.mem_singleton.mpr heq))))),
              hβ2_out _ (fun heq ↦ hflip_keep ((QRegister.mem_image _ _).mpr ⟨i, heq⟩))]
          funext q; unfold ltRegFn
          by_cases hqf : q = L.wFlip
          · subst hqf
            have hns : L.wFlip ∉ Set.range L.rSys.wires := fun ⟨k, hk⟩ ↦
              (hact_not_out_flip _ (regMap_image_subset L.rActive _ ((QRegister.mem_image _ _).mpr
                ⟨k, hk⟩))).2 rfl
            have hnw : L.wFlip ≠ L.prep.wSw := fun heq ↦
              (hact_not_out_flip _ (PrepRegs.map_W_subset
                (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W)).2 heq.symm
            rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _ hns,
              writeReg_apply_of_not_mem _ _ _ _ hns,
              Function.update_of_ne hnw, Function.update_of_ne hnw, hc_eq, hk_eq]
            dsimp only [β2]; unfold ltRegFn
            rw [Function.update_self, add_assoc, CharTwo.add_self_eq_zero, add_zero]
          · rw [Function.update_of_ne hqf]
            by_cases hqs : q ∈ L.rSys.image
            · rw [QRegister.mem_image] at hqs; rcases hqs with ⟨i, rfl⟩;
              rw [writeReg_apply_reg, writeReg_apply_reg]
            · have hnot : q ∉ Set.range L.rSys.wires :=
                fun ⟨i, hi⟩ ↦ hqs ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
              rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot]
              by_cases hqw : q = L.prep.wSw
              · subst hqw; simp
              · rw [Function.update_of_ne hqw, Function.update_of_ne hqw, hβ2_out q hqf]
        rw [hstep2]
        have hf_eq :
          f_out (writeReg (Function.update β1 L.prep.wSw (β L.prep.wSw + 1)) L.rSys (basisBits (2 *
          N) l)) = f_out β := by
          have hok_e :
            writeReg (Function.update β1 L.prep.wSw (β L.prep.wSw + 1)) L.rSys (basisBits (2 *
            N) l) L.prep.wOk = β L.prep.wOk := by
            rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨k, hk⟩ ↦ hok_not_W (Finset.mem_union_left _
                  (Finset.mem_union_left _ (Finset.mem_union_left _ ((QRegister.mem_image _ _).mpr
                    ⟨k, hk⟩))))),
              Function.update_of_ne
                (THCSelectRegs.ne_of_tag L.prep.tag _ _ L.prep.ht_ok L.prep.ht_sw (by decide)),
              hβ1_out _ (hact_not_out_flip _ (PrepRegs.map_W_subset
                (activePrepRegs N M aleph) L.rActive L.prep.ok_mem_W)).1]
          have ha_e :
            regNat L.rAddr (writeReg (Function.update β1 L.prep.wSw (β L.prep.wSw +
            1)) L.rSys (basisBits (2 * N) l)) =
              regNat L.rAddr β := by
            unfold regNat localIdx; apply congrArg Fin.val; apply congrArg (basisBits _).symm;
            funext i
            rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨k, hk⟩ ↦ Finset.disjoint_left.mp haddr_not_W
                  ((QRegister.mem_image _ _).mpr ⟨i,
                    rfl⟩) (Finset.mem_union_left _ (Finset.mem_union_left _
                    (Finset.mem_union_left _ ((QRegister.mem_image _ _).mpr ⟨k, hk⟩))))),
              Function.update_of_ne (fun heq ↦ Finset.disjoint_left.mp haddr_not_W
                  ((QRegister.mem_image _ _).mpr ⟨i,
                    rfl⟩) (Finset.mem_union_left _ (Finset.mem_union_left _
                    (Finset.mem_union_right _ (Finset.mem_singleton.mpr heq))))),
              hβ1_out _ (hact_not_out_flip _ (haddr_sub ((QRegister.mem_image _ _).mpr ⟨i,
                rfl⟩))).1]
          simp only [f_out, hok_e, ha_e]
        funext q
        by_cases hqo : q ∈ L.rOut.image
        · rw [QRegister.mem_image] at hqo; rcases hqo with ⟨i, rfl⟩
          have hns : L.rOut i ∉ Set.range L.rSys.wires := fun ⟨k, hk⟩ ↦
            (hact_not_out_flip _ (regMap_image_subset L.rActive _ ((QRegister.mem_image _ _).mpr ⟨k,
              hk⟩))).1
              ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
          have hnw : L.rOut i ≠ L.prep.wSw := fun heq ↦
            (hact_not_out_flip _ (PrepRegs.map_W_subset
              (activePrepRegs N M aleph) L.rActive L.prep.sw_mem_W)).1
              (heq ▸ (QRegister.mem_image _ _).mpr ⟨i, rfl⟩)
          rw [xorLoadFn_apply_reg, writeReg_apply_of_not_mem _ _ _ _ hns,
            writeReg_apply_of_not_mem _ _ _ _ hns,
            Function.update_of_ne hnw, Function.update_of_ne hnw, hf_eq]
          dsimp only [β1]; rw [xorLoadFn_apply_reg, add_assoc, CharTwo.add_self_eq_zero, add_zero]
        · rw [xorLoadFn_apply_outside L.rOut f_out _ q hqo]
          by_cases hqs : q ∈ L.rSys.image
          · rw [QRegister.mem_image] at hqs; rcases hqs with ⟨i, rfl⟩;
            rw [writeReg_apply_reg, writeReg_apply_reg]
          · have hnot : q ∉ Set.range L.rSys.wires :=
              fun ⟨i, hi⟩ ↦ hqs ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
            rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot]
            by_cases hqw : q = L.prep.wSw
            · subst hqw; simp
            · rw [Function.update_of_ne hqw, Function.update_of_ne hqw, hβ1_out q hqo]
      -- Finish LHS = RHS!
      have hloc_β3 : localIdx L.rSys (Function.update β3 L.prep.wSw (β L.prep.wSw + 1)) =
          localIdx L.rSys (Function.update β L.prep.wSw (β L.prep.wSw + 1)) := by
        unfold localIdx; congr 1; funext i
        by_cases h : L.rSys i = L.prep.wSw
        · simp [h]
        · rw [Function.update_of_ne h, Function.update_of_ne h]
          exact hβ3_act _ (regMap_image_subset L.rActive (activeSysReg N M aleph)
            ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
      dsimp only [U_qroam_eff, U_mid_eff, U_xOut, U_lt, C_sw]
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, xorLoadUnitary, ltRegUnitary,
        cswapRegUnitary,
        involUnitary_mulVec_ket]
      change (involUnitary (xorLoadFn L.rOut f_out) _).1 *ᵥ
        ((involUnitary (ltRegFn L.wFlip L.prep.rCoin L.rKeep) _).1 *ᵥ
          ((involUnitary (cswapRegFn L.wFlip L.rSelf L.rAlt) _).1 *ᵥ
            (U_sel.1 *ᵥ ket β3))) = _
      rw [hUsel_β3, Matrix.mulVec_smul, Matrix.mulVec_smul, Matrix.mulVec_smul]
      congr 1
      rw [embedMatrix_mulVec_ket, embedMatrix_mulVec_ket, hloc_β3,
        Matrix.mulVec_sum, Matrix.mulVec_sum, Matrix.mulVec_sum]
      refine Finset.sum_congr rfl fun l _ ↦ ?_
      rw [Matrix.mulVec_smul, Matrix.mulVec_smul, Matrix.mulVec_smul,
        involUnitary_mulVec_ket, involUnitary_mulVec_ket, involUnitary_mulVec_ket, huncomp l]
  · rw [ite_eq_right hscr0, Matrix.mulVec_zero, Matrix.mulVec_zero]

set_option maxHeartbeats 400000 in
-- End-to-end AA + QROAM + SELECT + AA† catalytic composition.
/-- **MASTER CIRCUIT SIMULATION THEOREM:**
`L.mainDyn v D` realizes `thcActiveUnitary hN D` on `L.rActive` with clean scratch `L.rScratch`
and restored phase-gradient catalyst `L.rCat`! -/
theorem realizesCatalyticSubroutine_mainDyn [DecidableEq Var] (v : Var) (hN : 0 < N)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    ∀ (V : Unitary (2 ^ thcCatalystQubitsRaw beth)),
      (∀ i, V.1 i 0 =
        (√(2 ^ thcCatalystQubitsRaw beth) : ℂ)⁻¹ *
          Complex.exp (-(2 * π * Complex.I * i.val) / 2 ^ thcCatalystQubitsRaw beth)) →
      RealizesCleanSubroutine L.rActive (L.rScratch.concat L.rCat L.hsc) L.hdisj
        (thcActiveUnitary hN D)
        (.qSeq (.qAssign (L.rCat.embedUnitary V))
          (.qSeq (L.mainDyn v D).compile (.qAssign (L.rCat.embedUnitary V⁻¹)))) := by
  let m_aa := aaAngleInt (thcD N M) (thcNFlat N M) (thcBCat beth)
  have ⟨hprep_fwd, hprep_inv⟩ := cleanCatSim_prepFlatAA_and_inv v L.prep L.rScratch L.rCat1
    L.hscr_lt L.hscr_add L.prep_W_disjoint_rScratch L.hP_cat1 L.hsc1 (thcD N M) m_aa
  have hW_sub : L.prep.wPrep ∪ L.rCat1.image ∪ L.rScratch.image ⊆
      L.rActive.image ∪ L.rCat.image ∪ L.rScratch.image := fun q hm ↦ by
    rw [rCat1, castReg_image] at hm
    simp only [Finset.mem_union] at hm ⊢
    rcases hm with (h | h) | h
    · exact Or.inl (Or.inl (PrepRegs.map_W_subset (activePrepRegs N M aleph) L.rActive h))
    · exact Or.inl (Or.inr h)
    · exact Or.inr h
  have hf_cc := (hprep_fwd.mono hW_sub).cast_cat L.hbCat_eq
  have hi_cc := (hprep_inv.mono hW_sub).cast_cat L.hbCat_eq
  have hq_cc := L.cleanCatSim_qroamMidDyn v hN D
  have hfull_cc := hf_cc.seq L.hsc (hq_cc.seq L.hsc hi_cc)
  have hU_eq :
      prepFlatAAInvUnitary L.prep (thcD N M) m_aa ((thcBCat beth - 1) + 1) *
        L.rActive.embedUnitary (selActiveUnitary hN D) *
        prepFlatAAUnitary L.prep (thcD N M) m_aa ((thcBCat beth - 1) + 1) =
      L.rActive.embedUnitary (thcActiveUnitary hN D) := by
    have hb : (thcBCat beth - 1) + 1 = thcBCat beth := by have := thcBCat_ge beth; omega
    dsimp only [prep]
    rw [hb, prepFlatAAInvUnitary_eq_inv,
      ← embedUnitary_prepFlatAAUnitary L.rActive (activePrepRegs N M aleph) (thcD N M) m_aa
        (thcBCat beth),
      ← L.rActive.embedUnitary_inv, ← L.rActive.embedUnitary_mul, ← L.rActive.embedUnitary_mul]
    rfl
  rw [hU_eq] at hfull_cc
  exact CleanCatSim.toRealizesCatalyticSubroutine v L.rActive L.rScratch L.rCat _ L.hsc L.hdisj
    (thcActiveUnitary hN D) (L.mainDyn v D) hfull_cc

end THCFullLayout

/-! ### Part 5: Canonical Raw End-to-End Wrapper (Handles Non-Degenerate & Degenerate Cases) -/

/-- Existence of a positive-norm, positive-orbital rounded witness within `lamMax` (decided via
`Classical.dec`). -/
def thcHasGoodWitness {N M : ℕ} (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ) (aleph beth : ℕ) (lamMax : ℝ) :
      Prop :=
  zeta.IsSymm ∧ 0 < N ∧
    ∃ (kChi : Fin M → Fin N → ℤ) (t : Fin N → ℝ) (kU : Fin N → Fin N → ℤ),
      (∀ μ, chi μ = givensVec beth (kChi μ)) ∧
      thcShiftedOneBodyRaw h1eMod chi zeta =
        ∑ ℓ : Fin N, t ℓ • vecMulVec (givensVec beth (kU ℓ)) (givensVec beth (kU ℓ)) ∧
      (∀ ℓ, ∃ j : ℕ, |t ℓ| = j * ((∑ ℓ', |t ℓ'| + (2 : ℝ)⁻¹ * ∑ μ, ∑ ν, |zeta μ ν|) /
        (((thcD N M : ℕ) : ℝ) * 2 ^ aleph))) ∧
      (∀ μ ν, μ < ν → ∃ j : ℕ, |zeta μ ν| = j * ((∑ ℓ', |t ℓ'| + (2 : ℝ)⁻¹ * ∑ μ, ∑ ν, |zeta μ ν|) /
        (((thcD N M : ℕ) : ℝ) * 2 ^ aleph))) ∧
      (∀ μ, ∃ j : ℕ, |zeta μ μ| = 2 * j * ((∑ ℓ', |t ℓ'| + (2 : ℝ)⁻¹ * ∑ μ, ∑ ν, |zeta μ ν|) /
        (((thcD N M : ℕ) : ℝ) * 2 ^ aleph))) ∧
      0 < ∑ ℓ : Fin N, |t ℓ| + (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν| ∧
      ∑ ℓ : Fin N, |t ℓ| + (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν| ≤ lamMax

/-- Canonical extracted `THCPreparedData` from `thcHasGoodWitness`. -/
noncomputable def thcExtractGood {N M : ℕ} {h1eMod : Matrix (Fin N) (Fin N) ℝ}
    {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ} {aleph beth : ℕ} {lamMax : ℝ}
    (h : thcHasGoodWitness h1eMod chi zeta aleph beth lamMax) :
    THCPreparedData h1eMod chi zeta aleph beth :=
  let kChi := Classical.choose h.2.2
  let h1 := Classical.choose_spec h.2.2
  let t := Classical.choose h1
  let h2 := Classical.choose_spec h1
  let kU := Classical.choose h2
  let h3 := Classical.choose_spec h2
  extractTHCData h.1 h.2.1 kChi h3.1 t kU h3.2.1 h3.2.2.1 h3.2.2.2.1 h3.2.2.2.2.1 h3.2.2.2.2.2.1

theorem thcExtractGood_lamRep_le {N M : ℕ} {h1eMod : Matrix (Fin N) (Fin N) ℝ}
    {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ} {aleph beth : ℕ} {lamMax : ℝ}
    (h : thcHasGoodWitness h1eMod chi zeta aleph beth lamMax) :
    (thcExtractGood h).lamRep ≤ lamMax :=
  (Classical.choose_spec (Classical.choose_spec (Classical.choose_spec h.2.2))).2.2.2.2.2.2

open Classical in
/-- Claimed subnormalization `α` (`lamRep / p_ok` if non-degenerate, `1` if degenerate). -/
noncomputable def thcCandidateAlphaRaw {N M : ℕ} (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ) (aleph beth : ℕ) (lamMax : ℝ) : ℝ :=
  if h : thcHasGoodWitness h1eMod chi zeta aleph beth lamMax then
    (thcExtractGood h).lamRep / aaSuccessProb (thcD N M) (thcNFlat N M) (thcBCat beth)
  else 1

open Classical in
/-- Claimed energy offset `c` (`D.offset` if non-degenerate, `0` if degenerate). -/
noncomputable def thcCandidateOffsetRaw {N M : ℕ} (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ) (aleph beth : ℕ) (lamMax : ℝ) : ℝ :=
  if h : thcHasGoodWitness h1eMod chi zeta aleph beth lamMax then
    (thcExtractGood h).offset
  else 0

/-- Claimed total QPE `T` count `qpeWalkSteps (lamMax / p_ok) εQPE * thcStepTCostRaw`. -/
noncomputable def thcTCostRaw (N M aleph beth : ℕ) (lamMax εQPE : ℝ) : ℕ :=
  Nat.ceil ((π * (lamMax / aaSuccessProb (thcD N M) (thcNFlat N M) (thcBCat beth))) / (2 * εQPE)) *
    thcStepTCostRaw N M aleph beth

open Classical in
/-- Canonical `0`-`TOFF` candidate program for `THCFactorization.lean`. -/
noncomputable def thcCandidateProgramRaw (v : Var) {N M n : ℕ}
    (h1eMod : Matrix (Fin N) (Fin N) ℝ) (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ)
    (aleph beth : ℕ) (lamMax : ℝ)
    (rActive : QRegister (2 * N + thcBlockAncillasRaw N M aleph) n)
    (rScratch : QRegister (thcScratchAncillasRaw N M aleph beth) n)
    (rCat : QRegister (thcCatalystQubitsRaw beth) n) : DynamicCircuit Var n :=
  if h : thcHasGoodWitness h1eMod chi zeta aleph beth lamMax ∧
      ∃ hsc : rScratch.DisjointWires rCat, rActive.DisjointWires (rScratch.concat rCat hsc) then
    let hsc := Classical.choose h.2
    let hdisj := Classical.choose_spec h.2
    let L : THCFullLayout N M aleph beth n := ⟨rActive, rScratch, rCat, hsc, hdisj⟩
    L.mainDyn v (thcExtractGood h.1)
  else
    .circuit (Circuit.X (rActive ⟨2 * N,
      by unfold thcBlockAncillasRaw; have := thcNFlat_pos N M; omega⟩))

/-- **END-TO-END RAW CORRECTNESS:** exact qubitized block encoding + catalytic realization for ALL
rounded THC inputs! -/
theorem thc_correctness_raw [DecidableEq Var] (v : Var) {N M : ℕ}
    (h1eMod : Matrix (Fin N) (Fin N) ℝ) (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ)
    (hzeta : zeta.IsSymm) (aleph beth : ℕ) (lamMax : ℝ)
    (hround : IsRoundedRaw h1eMod chi zeta aleph beth lamMax) :
    ∃ (U : Unitary (2 ^ (2 * N + thcBlockAncillasRaw N M aleph))),
      let α := thcCandidateAlphaRaw h1eMod chi zeta aleph beth lamMax
      let c := thcCandidateOffsetRaw h1eMod chi zeta aleph beth lamMax
      let P_blk := (activeBlockReg N M aleph).basisOutcomeProjector 0
      let sysH := (activeSysReg N M aleph).embedMatrix
        (thcHamRaw h1eMod chi zeta - (c : ℂ) • (1 : Operator (2 ^ (2 * N))))
      (0 < α ∧ U.1ᴴ = U.1 ∧ P_blk * U.1 * P_blk = (α : ℂ)⁻¹ • (P_blk * sysH * P_blk)) ∧
      ∀ {n : ℕ}
        (rActive : QRegister (2 * N + thcBlockAncillasRaw N M aleph) n)
        (rScratch : QRegister (thcScratchAncillasRaw N M aleph beth) n)
        (rCat : QRegister (thcCatalystQubitsRaw beth) n)
        (hsc : rScratch.DisjointWires rCat)
        (hdisj : rActive.DisjointWires (rScratch.concat rCat hsc))
        (V : Unitary (2 ^ thcCatalystQubitsRaw beth)),
        (∀ i, V.1 i 0 =
          (√(2 ^ thcCatalystQubitsRaw beth) : ℂ)⁻¹ *
            Complex.exp (-(2 * π * Complex.I * i.val) / 2 ^ thcCatalystQubitsRaw beth)) →
        RealizesCleanSubroutine rActive (rScratch.concat rCat hsc) hdisj U
          (.qSeq (.qAssign (rCat.embedUnitary V))
            (.qSeq
              (thcCandidateProgramRaw v h1eMod chi zeta aleph beth lamMax rActive rScratch
              rCat).compile
              (.qAssign (rCat.embedUnitary V⁻¹)))) := by
  classical
  by_cases hgood : thcHasGoodWitness h1eMod chi zeta aleph beth lamMax
  · let D := thcExtractGood hgood
    refine ⟨thcActiveUnitary hgood.2.1 D, ?_, ?_⟩
    · simp only [thcCandidateAlphaRaw, thcCandidateOffsetRaw, dite_eq_left hgood]
      exact isQubitizedBlockEncoding_thcActiveUnitary hzeta hgood.2.1 D
    · intro n rActive rScratch rCat hsc hdisj V hV
      have hex : ∃ hsc' : rScratch.DisjointWires rCat,
        rActive.DisjointWires (rScratch.concat rCat hsc') := ⟨hsc, hdisj⟩
      have hcond : thcHasGoodWitness h1eMod chi zeta aleph beth lamMax ∧
          ∃ hsc' : rScratch.DisjointWires rCat, rActive.DisjointWires (rScratch.concat rCat hsc') :=
            ⟨hgood, hex⟩
      unfold thcCandidateProgramRaw
      rw [dite_eq_left hcond]
      let L : THCFullLayout N M aleph beth n := ⟨rActive, rScratch, rCat, hsc, hdisj⟩
      exact L.realizesCatalyticSubroutine_mainDyn v hgood.2.1 D V hV
  · -- Degenerate case (`N = 0` or `lamRep = 0` under `hround`): `thcHamRaw = 0`, `U = X_{2N}`!
    have hH0 : thcHamRaw h1eMod chi zeta = 0 := by
      by_cases hN0 : N = 0
      · subst hN0; exact thcHamRaw_eq_zero_of_N_zero h1eMod chi zeta
      · have hNpos : 0 < N := Nat.pos_of_ne_zero hN0
        rcases hround with ⟨hchi_ex, t, kU, hTp, hlam_le, h1b, h2b_lt, h2b_d⟩
        let kChi : Fin M → Fin N → ℤ := fun μ ↦ Classical.choose (hchi_ex μ)
        have hk_chi : ∀ μ, chi μ = givensVec beth (kChi μ) :=
          fun μ ↦ Classical.choose_spec (hchi_ex μ)
        have hlam_le0 : ∑ ℓ : Fin N, |t ℓ| + (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν| ≤ 0 :=
          by
          by_contra hpos; push Not at hpos
          exact hgood ⟨hzeta, hNpos, kChi, t, kU, hk_chi, hTp, h1b, h2b_lt, h2b_d, hpos, hlam_le⟩
        exact thcHamRaw_eq_zero_of_lamRep_zero h1eMod chi zeta t kU hTp hlam_le0
    let w0 : Wire (2 * N + thcBlockAncillasRaw N M aleph) :=
      ⟨2 * N, by unfold thcBlockAncillasRaw; have := thcNFlat_pos N M; omega⟩
    refine ⟨(Circuit.X w0).eval, ?_, ?_⟩
    · simp only [thcCandidateAlphaRaw, thcCandidateOffsetRaw, dite_eq_right hgood,
        Complex.ofReal_zero, zero_smul, sub_zero, hH0]
      exact degX_isQubitizedBlockEncoding
    · intro n rActive rScratch rCat hsc hdisj V hV
      have hcond : ¬ (thcHasGoodWitness h1eMod chi zeta aleph beth lamMax ∧
          ∃ hsc' : rScratch.DisjointWires rCat,
            rActive.DisjointWires (rScratch.concat rCat hsc')) :=
        fun h ↦ hgood h.1
      unfold thcCandidateProgramRaw
      rw [dite_eq_right hcond]
      have hX_cc : CleanCatSim v rScratch rCat (rActive.image ∪ rCat.image ∪ rScratch.image)
          (rActive.embedUnitary (Circuit.X w0).eval) (.circuit (Circuit.X (rActive w0))) := by
        rw [embedUnitary_X]
        exact CleanCatSim.of_circuit_disjoint v rScratch rCat _ (Circuit.X (rActive w0))
          (Finset.disjoint_left.mpr fun q hq hm ↦ by
            simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
            rw [QRegister.mem_image] at hm; rcases hm with ⟨is, his⟩
            have h := hdisj.ne w0 (Fin.castAdd _ is)
            simp only [QRegister.concat_apply_left] at h; exact h his.symm)
          (fun q hq hm ↦ by
            simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
            rw [QRegister.mem_image] at hm; rcases hm with ⟨ic, hic⟩
            have h := hdisj.ne w0 (Fin.natAdd _ ic)
            simp only [QRegister.concat_apply_right] at h; exact h hic.symm)
          (fun q hq ↦ by
            simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
            exact Finset.mem_union_left _ (Finset.mem_union_left _ ((QRegister.mem_image _ _).mpr
              ⟨w0, rfl⟩)))
      exact CleanCatSim.toRealizesCatalyticSubroutine v rActive rScratch rCat _ hsc hdisj
        (Circuit.X w0).eval (.circuit (Circuit.X (rActive w0))) hX_cc V hV

/-- **END-TO-END RAW T-COST & `TOFF = 0` THEOREM**! -/
theorem thc_t_cost_raw (v : Var) {N M n : ℕ}
    (h1eMod : Matrix (Fin N) (Fin N) ℝ) (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ)
    (aleph beth : ℕ) (lamMax εQPE : ℝ)
    (rActive : QRegister (2 * N + thcBlockAncillasRaw N M aleph) n)
    (rScratch : QRegister (thcScratchAncillasRaw N M aleph beth) n)
    (rCat : QRegister (thcCatalystQubitsRaw beth) n) :
    let P := thcCandidateProgramRaw v h1eMod chi zeta aleph beth lamMax rActive rScratch rCat
    let α := thcCandidateAlphaRaw h1eMod chi zeta aleph beth lamMax
    P.count PrimitiveGate.TOFF = 0 ∧
    Nat.ceil ((π * α) / (2 * εQPE)) * P.count PrimitiveGate.T ≤
      thcTCostRaw N M aleph beth lamMax εQPE := by
  classical
  dsimp only
  unfold thcCandidateProgramRaw
  split_ifs with h
  · let hsc := Classical.choose h.2
    let hdisj := Classical.choose_spec h.2
    let L : THCFullLayout N M aleph beth n := ⟨rActive, rScratch, rCat, hsc, hdisj⟩
    refine ⟨L.count_mainDyn_toff v (thcExtractGood h.1), ?_⟩
    unfold thcCandidateAlphaRaw thcTCostRaw
    rw [dite_eq_left h.1]
    have hp_pos : 0 < aaSuccessProb (thcD N M) (thcNFlat N M) (thcBCat beth) :=
      aaSuccessProb_pos (thcD N M) (thcNFlat N M) (thcBCat beth)
        (by unfold thcD; have := h.1.2.1; omega)
        (thcD_le_two_pow_nFlat N M)
        (two_pow_nFlat_le_two_mul_thcD h.1.2.1)
        (thcBCat_ge beth)
    have hα_nn :
      0 ≤ (thcExtractGood h.1).lamRep / aaSuccessProb (thcD N M) (thcNFlat N M) (thcBCat beth) :=
      div_nonneg (thcExtractGood h.1).hlam_pos.le hp_pos.le
    have hα_le :
      (thcExtractGood h.1).lamRep / aaSuccessProb (thcD N M) (thcNFlat N M) (thcBCat beth) ≤
        lamMax / aaSuccessProb (thcD N M) (thcNFlat N M) (thcBCat beth) :=
      div_le_div_of_nonneg_right (thcExtractGood_lamRep_le h.1) hp_pos.le
    exact Nat.mul_le_mul (qpeWalkSteps_mono_raw hα_nn hα_le) (L.count_mainDyn_t_le v
      (thcExtractGood h.1))
  · simp [DynamicCircuit.count, Circuit.count]

end FullAssembly

end QuantumComputation.Specs.THC
