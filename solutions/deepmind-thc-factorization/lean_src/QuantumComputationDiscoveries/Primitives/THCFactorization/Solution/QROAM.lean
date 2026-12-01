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
# Comparators (`ltReg`, `ltConst`), Monomial Unary `QROM`, `0`-`T` One-Hot, & `SelectSwap` `QROAM`

Clean-room `0`-`TOFF` data-loading and comparison primitives built on `THC.Arithmetic` and
`THC.AncillaUtils.measureBatchUncompute`:

1. `ltReg` & `ltConst`: unsigned `<` carry-out comparators (`4 * (w + 1)` `T`, `0` `TOFF`).
2. `cleanSim_unaryIter_monomial`: generic `CleanSim` theorem for `unaryIter` over any monomial
   `0`-`T` leaf family (`xorQrom` for multi-bit XOR lookup, `czQrom` for `CZ` phase lookup).
3. `oneHotBracket` & `phaseOracleSelectSwap`: `0`-`T`-uncompute binary one-hot decoder +
   `~2√K`-Toffoli `1`-bit `SelectSwap` phase oracle for `measureBatchUncompute`.
4. `cswapSelectTree` & `qroamSelectSwap`: `SelectSwap` XOR-`QROAM` with immediate
   `measureBatchUncompute` trash release (`early = true`), leaving only `rSlots 0` live.
-/

@[expose] public section

open Operator Matrix QProg HermitianMat
open scoped Matrix ComplexOrder MatrixOrder Circuit.Notation Real

namespace QuantumComputation.Specs.THC

/-! ## Section 1: Pure-Circuit Register Utilities, `ltReg`, & `ltConst` -/

section Comparators

variable {Var : Type} {n : ℕ}

/-- Bitwise NOT (`X` on every wire of `r`), `0` `T` gates, `0` `TOFF`. -/
def regNot : ∀ {w : ℕ}, QRegister w n → Circuit n
  | 0, _ => .identity
  | _ + 1, r => Circuit.X (r 0) ;;ᶜ regNot (regTail r)

@[simp] theorem count_regNot_t : ∀ {w : ℕ} (r : QRegister w n),
    (regNot r).count PrimitiveGate.T = 0
  | 0, _ => by simp [regNot]
  | _ + 1, r => by simp [regNot, count_regNot_t (regTail r)]

@[simp] theorem count_regNot_toff : ∀ {w : ℕ} (r : QRegister w n),
    (regNot r).count PrimitiveGate.TOFF = 0
  | 0, _ => by simp [regNot]
  | _ + 1, r => by simp [regNot, count_regNot_toff (regTail r)]

theorem support_regNot_subset : ∀ {w : ℕ} (r : QRegister w n), (regNot r).support ⊆ r.image
  | 0, _ => by simp [regNot]
  | _ + 1, r => by
      intro q hq
      simp only [regNot, Circuit.support_seq, Circuit.support_single, Finset.mem_union,
        Finset.mem_singleton] at hq
      rcases hq with rfl | htail
      · rw [QRegister.mem_image]; exact ⟨0, rfl⟩
      · exact regTail_image_subset r (support_regNot_subset (regTail r) htail)

/-- Bitwise complement assignment on register `r`. -/
def regNotFn {w : ℕ} (r : QRegister w n) (β : BitAssignment n) : BitAssignment n :=
  fun q ↦ if q ∈ r.image then β q + 1 else β q

theorem regNotFn_invol {w : ℕ} (r : QRegister w n) (β : BitAssignment n) :
    regNotFn r (regNotFn r β) = β := by
  funext q
  unfold regNotFn
  split_ifs
  · rw [add_assoc, one_add_one_zmod2, add_zero]
  · rfl

theorem ket_regNot : ∀ {w : ℕ} (r : QRegister w n) (β : BitAssignment n),
    (regNot r).eval.1 *ᵥ ket β = ket (regNotFn r β)
  | 0, r, β => by
      simp only [regNot, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec]
      apply congrArg ket; funext q
      simp [regNotFn, QRegister.image]
  | _ + 1, r, β => by
      rw [regNot, eval_seq_mulVec, ket_X, ket_regNot (regTail r)]
      apply congrArg ket; funext q
      unfold regNotFn
      by_cases hq0 : q = r 0
      · rw [hq0]
        have hnot : r 0 ∉ (regTail r).image := head_not_mem_regTail_image r
        have hmem : r 0 ∈ r.image := by rw [QRegister.mem_image]; exact ⟨0, rfl⟩
        simp [hnot, hmem]
      · have hiff : q ∈ (regTail r).image ↔ q ∈ r.image := by
          constructor
          · exact fun hm ↦ regTail_image_subset r hm
          · intro hm
            rw [QRegister.mem_image] at hm ⊢
            obtain ⟨i, rfl⟩ := hm
            revert hq0
            refine Fin.cases ?_ (fun j _ ↦ ⟨j, rfl⟩) i
            intro hq0; exact absurd rfl hq0
        rw [Function.update_of_ne hq0]
        by_cases hm : q ∈ r.image
        · simp [hm, hiff.mpr hm]
        · simp [hm, mt hiff.mp hm]

theorem regNat_regNotFn : ∀ {w : ℕ} (r : QRegister w n) (β : BitAssignment n),
    regNat r (regNotFn r β) + regNat r β = 2 ^ w - 1
  | 0, r, β => by simp [regNat_zero_width]
  | w + 1, r, β => by
      rw [regNat_succ r (regNotFn r β), regNat_succ r β]
      have h0 : r 0 ∈ r.image := by rw [QRegister.mem_image]; exact ⟨0, rfl⟩
      have hbit0 : (regNotFn r β (r 0)).val + (β (r 0)).val = 1 := by
        simp only [regNotFn, h0, ↓reduceIte]
        rcases bit_cases (β (r 0)) with h | h <;> simp [h, one_add_one_zmod2, ZMod.val_one]
      have htail_eq : regNat (regTail r) (regNotFn r β) =
          regNat (regTail r) (regNotFn (regTail r) β) := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits w).symm; funext i
        have hm1 : regTail r i ∈ r.image := by
          rw [QRegister.mem_image]; exact ⟨i.succ, rfl⟩
        have hm2 : regTail r i ∈ (regTail r).image := by
          rw [QRegister.mem_image]; exact ⟨i, rfl⟩
        simp [regNotFn]
      rw [htail_eq]
      have ih := regNat_regNotFn (regTail r) β
      have hpos := Nat.two_pow_pos w
      rw [pow_succ]
      omega

/-- XOR constant natural number `K` (its low `w` bits) into register `r`, `0` `T`, `0` `TOFF`. -/
def loadConstCirc : ∀ {w : ℕ}, QRegister w n → ℕ → Circuit n
  | 0, _, _ => .identity
  | _ + 1, r, K =>
      (if K.testBit 0 then Circuit.X (r 0) else .identity) ;;ᶜ loadConstCirc (regTail r) (K / 2)

@[simp] theorem count_loadConstCirc_t : ∀ {w : ℕ} (r : QRegister w n) (K : ℕ),
    (loadConstCirc r K).count PrimitiveGate.T = 0
  | 0, _, _ => by simp [loadConstCirc]
  | _ + 1, r, K => by
      unfold loadConstCirc
      split_ifs <;> simp [count_loadConstCirc_t (regTail r)]

@[simp] theorem count_loadConstCirc_toff : ∀ {w : ℕ} (r : QRegister w n) (K : ℕ),
    (loadConstCirc r K).count PrimitiveGate.TOFF = 0
  | 0, _, _ => by simp [loadConstCirc]
  | _ + 1, r, K => by
      unfold loadConstCirc
      split_ifs <;> simp [count_loadConstCirc_toff (regTail r)]

theorem support_loadConstCirc_subset :
    ∀ {w : ℕ} (r : QRegister w n) (K : ℕ), (loadConstCirc r K).support ⊆ r.image
  | 0, _, _ => by simp [loadConstCirc]
  | _ + 1, r, K => by
      intro q hq
      unfold loadConstCirc at hq
      simp only [Circuit.support_seq, Finset.mem_union] at hq
      rcases hq with h0 | htail
      · split_ifs at h0
        · simp only [Circuit.support_single, Finset.mem_singleton] at h0
          rw [h0, QRegister.mem_image]; exact ⟨0, rfl⟩
        · simp at h0
      · exact regTail_image_subset r (support_loadConstCirc_subset (regTail r) (K / 2) htail)

/-- Classical bit assignment after XORing low `w` bits of `K` into register `r`. -/
noncomputable def loadConstFn {w : ℕ} (r : QRegister w n) (K : ℕ)
    (β : BitAssignment n) : BitAssignment n :=
  xorLoadFn r (fun _ i ↦ if K.testBit i.val then 1 else 0) β

theorem ket_loadConstCirc : ∀ {w : ℕ} (r : QRegister w n) (K : ℕ) (β : BitAssignment n),
    (loadConstCirc r K).eval.1 *ᵥ ket β = ket (loadConstFn r K β)
  | 0, r, K, β => by
      simp only [loadConstCirc, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec]
      apply congrArg ket; funext q
      exact (xorLoadFn_apply_outside r _ β q (by simp [QRegister.image])).symm
  | w + 1, r, K, β => by
      rw [loadConstCirc, eval_seq_mulVec]
      have hhead : (if K.testBit 0 = true then Circuit.X (r 0) else Circuit.identity).eval.1 *ᵥ
          ket β = ket (Function.update β (r 0) (β (r 0) + if K.testBit 0 then 1 else 0)) := by
        split_ifs with hb
        · rw [ket_X]
        · simp [Function.update_eq_self]
      rw [hhead, ket_loadConstCirc (regTail r) (K / 2)]
      apply congrArg ket; funext q
      by_cases hq : q ∈ r.image
      · rw [QRegister.mem_image] at hq
        obtain ⟨i, rfl⟩ := hq
        refine Fin.cases ?_ ?_ i
        · have hnot : r 0 ∉ (regTail r).image := head_not_mem_regTail_image r
          rw [loadConstFn, loadConstFn, xorLoadFn_apply_outside _ _ _ _ hnot,
            xorLoadFn_apply_reg, Function.update_self, Fin.val_zero]
        · intro j
          have hne : r j.succ ≠ r 0 := fun h ↦ Fin.succ_ne_zero j (r.wires.injective h)
          rw [loadConstFn, loadConstFn, show r j.succ = regTail r j from rfl,
            xorLoadFn_apply_reg, show regTail r j = r j.succ from rfl,
            xorLoadFn_apply_reg, Function.update_of_ne hne, Fin.val_succ, Nat.testBit_div_two]
      · have hnot_t : q ∉ (regTail r).image := fun hm ↦ hq (regTail_image_subset r hm)
        have hne : q ≠ r 0 := fun heq ↦ hq (by rw [heq, QRegister.mem_image]; exact ⟨0, rfl⟩)
        rw [loadConstFn, loadConstFn, xorLoadFn_apply_outside _ _ _ _ hnot_t,
          xorLoadFn_apply_outside _ _ _ _ hq, Function.update_of_ne hne]

theorem regNat_loadConstFn_of_zero {w : ℕ} (r : QRegister w n) (K : ℕ) (β : BitAssignment n)
    (hz : ∀ i : Fin w, β (r i) = 0) :
    regNat r (loadConstFn r K β) = K % 2 ^ w := by
  apply Nat.eq_of_testBit_eq
  intro k
  by_cases hk : k < w
  · let ik : Fin w := ⟨k, hk⟩
    have h1 := regNat_testBit r (loadConstFn r K β) ik
    have hbit : loadConstFn r K β (r ik) = if K.testBit k then 1 else 0 := by
      rw [loadConstFn, xorLoadFn_apply_reg, hz ik, zero_add]
    rw [hbit] at h1
    rw [Nat.testBit_mod_two_pow]
    simp only [hk, decide_true, Bool.true_and]
    cases htb : K.testBit k
    · simp only [htb, Bool.false_eq_true, ↓reduceIte, zero_ne_one] at h1
      simpa [ik] using h1
    · simp only [htb, ↓reduceIte] at h1
      simpa [ik] using h1
  · have hlt : regNat r (loadConstFn r K β) < 2 ^ k :=
      lt_of_lt_of_le (regNat_lt r _) (Nat.pow_le_pow_right (by omega) (by omega))
    rw [Nat.testBit_lt_two_pow hlt, Nat.testBit_mod_two_pow]
    simp [hk]

/-- Unsigned comparator `rA < rB` flipping `out`, using `4 * (w + 1)` `T` gates (`0` `TOFF`)
and clean ancillas `singleton cIn ++ rCarry`. Uses identity `a < b ↔ (2^(w+1) - 1 - a) + b ≥
2^(w+1)`. -/
def ltReg (v : Var) {w : ℕ} (cIn out : Wire n) (rA rB rCarry : QRegister (w + 1) n)
    (hab : rA.DisjointWires rB) (hac : rA.DisjointWires rCarry) (hbc : rB.DisjointWires rCarry)
    (hca : cIn ∉ rA.image) (hcb : cIn ∉ rB.image) (hcc : cIn ∉ rCarry.image)
    (hoa : out ∉ rA.image) (hob : out ∉ rB.image) (hoc : out ∉ rCarry.image)
    (hco : cIn ≠ out) : DynamicCircuit Var n :=
  .seq (.circuit (regNot rA))
    (.seq (carryOutAux v cIn out rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco)
      (.circuit (regNot rA)))

@[simp] theorem count_ltReg_t (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rB rCarry : QRegister (w + 1) n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (ltReg v cIn out rA rB rCarry h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.T =
      4 * (w + 1) := by
  simp [ltReg]

@[simp] theorem count_ltReg_toff (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rB rCarry : QRegister (w + 1) n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (ltReg v cIn out rA rB rCarry h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.TOFF = 0 := by
  simp [ltReg]

/-- Classical involution flipping `out` iff `regNat rA β < regNat rB β`. -/
noncomputable def ltRegFn {w : ℕ} (out : Wire n) (rA rB : QRegister w n)
    (β : BitAssignment n) : BitAssignment n :=
  Function.update β out (β out + if regNat rA β < regNat rB β then 1 else 0)

theorem ltRegFn_invol {w : ℕ} (out : Wire n) (rA rB : QRegister w n)
    (hoa : out ∉ rA.image) (hob : out ∉ rB.image) (β : BitAssignment n) :
    ltRegFn out rA rB (ltRegFn out rA rB β) = β := by
  unfold ltRegFn
  let val : ZMod 2 := β out + if regNat rA β < regNat rB β then 1 else 0
  have ha : regNat rA (Function.update β out val) = regNat rA β := by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits w).symm; funext i
    exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rA out hoa i).symm val β
  have hb : regNat rB (Function.update β out val) = regNat rB β := by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits w).symm; funext i
    exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rB out hob i).symm val β
  change Function.update (Function.update β out val) out
    (Function.update β out val out +
      if regNat rA (Function.update β out val) <
        regNat rB (Function.update β out val) then 1 else 0) = β
  simp only [ha, hb, Function.update_self, Function.update_idem, val]
  rw [add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]

/-- Unsigned comparator unitary flipping `out` iff `regNat rA < regNat rB`. -/
noncomputable def ltRegUnitary {w : ℕ} (out : Wire n) (rA rB : QRegister w n)
    (hoa : out ∉ rA.image) (hob : out ∉ rB.image) : Unitary (2 ^ n) :=
  involUnitary (ltRegFn out rA rB) (ltRegFn_invol out rA rB hoa hob)

theorem cleanSim_ltReg [DecidableEq Var] (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rB rCarry : QRegister (w + 1) n)
    (hab : rA.DisjointWires rB) (hac : rA.DisjointWires rCarry) (hbc : rB.DisjointWires rCarry)
    (hca : cIn ∉ rA.image) (hcb : cIn ∉ rB.image) (hcc : cIn ∉ rCarry.image)
    (hoa : out ∉ rA.image) (hob : out ∉ rB.image) (hoc : out ∉ rCarry.image)
    (hco : cIn ≠ out) :
    let hdisj_anc : (QRegister.singleton cIn).DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro _ j;
      exact QRegister.ne_apply_of_not_mem_image rCarry cIn hcc j
    CleanSim v ((QRegister.singleton cIn).concat rCarry hdisj_anc)
      (ltRegUnitary out rA rB hoa hob)
      (ltReg v cIn out rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco) := by
  intro hdisj_anc
  let rAnc := (QRegister.singleton cIn).concat rCarry hdisj_anc
  have hdisj_not : Disjoint (regNot rA).support rAnc.image := by
    rw [Finset.disjoint_left]
    intro q hq hmem
    have hqA := support_regNot_subset rA hq
    rw [QRegister.mem_image] at hmem
    obtain ⟨i, rfl⟩ := hmem
    revert hqA
    refine Fin.addCases ?_ ?_ i
    · intro i0 hqA; have : i0 = 0 := Fin.ext (by omega); rw [this] at hqA
      exact hca (by simpa [rAnc] using hqA)
    · intro j hqA
      rw [QRegister.mem_image] at hqA; obtain ⟨ia, hia⟩ := hqA
      exact hac.ne ia j (by simpa [rAnc] using hia)
  have hnot := CleanSim.of_circuit_disjoint v rAnc (regNot rA) hdisj_not
  have hcarry0 :=
    cleanSim_carryOutAux v cIn out rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco
  have hsub_carry : rCarry.image ⊆ rAnc.image := by
    intro q hq; rw [QRegister.mem_image] at hq ⊢; obtain ⟨j, rfl⟩ := hq
    exact ⟨Fin.natAdd 1 j, QRegister.concat_apply_right _ _ hdisj_anc j⟩
  have hcomm_carry : (carryOutUnitary cIn out rA rB hoa hob hco).1 * rAnc.basisOutcomeProjector 0 =
      rAnc.basisOutcomeProjector 0 * (carryOutUnitary cIn out rA rB hoa hob hco).1 := by
    apply comm_projector_of_ket; intro β
    rw [carryOutUnitary, involUnitary_mulVec_ket, ket_reg_projector_zero]
    have hfix : ∀ i : Fin (1 + (w + 1)), carryOutFn cIn out rA rB β (rAnc i) = β (rAnc i) := by
      intro i; unfold carryOutFn
      refine Fin.addCases ?_ ?_ i
      · intro i0; have : i0 = 0 := Fin.ext (by omega)
        rw [this, QRegister.concat_apply_left]; exact Function.update_of_ne hco _ _
      · intro j; rw [QRegister.concat_apply_right]
        exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rCarry out hoc j).symm _ _
    simp [hfix]
  have hcarry := hcarry0.expand_anc hsub_carry hcomm_carry
  have hseq := hnot.seq (hcarry.seq hnot)
  have hcomm_lt : (ltRegUnitary out rA rB hoa hob).1 * rAnc.basisOutcomeProjector 0 =
      rAnc.basisOutcomeProjector 0 * (ltRegUnitary out rA rB hoa hob).1 := by
    apply comm_projector_of_ket; intro β
    rw [ltRegUnitary, involUnitary_mulVec_ket, ket_reg_projector_zero]
    have hfix : ∀ i : Fin (1 + (w + 1)), ltRegFn out rA rB β (rAnc i) = β (rAnc i) := by
      intro i; unfold ltRegFn
      refine Fin.addCases ?_ ?_ i
      · intro i0; have : i0 = 0 := Fin.ext (by omega)
        rw [this, QRegister.concat_apply_left]; exact Function.update_of_ne hco _ _
      · intro j; rw [QRegister.concat_apply_right]
        exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rCarry out hoc j).symm _ _
    simp [hfix]
  apply hseq.congr hcomm_lt
  apply matrix_ext_ket; intro β
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
  by_cases hanc : ∀ i : Fin (1 + (w + 1)), β (rAnc i) = 0
  · rw [ite_eq_left hanc]
    have hcIn0 : β cIn = 0 := by
      have := hanc (Fin.castAdd (w + 1) 0)
      simpa [rAnc] using this
    rw [ket_regNot, carryOutUnitary, involUnitary_mulVec_ket, ket_regNot,
      ltRegUnitary, involUnitary_mulVec_ket]
    apply congrArg ket; funext q
    have hrb : regNat rB (regNotFn rA β) = regNat rB β := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits (w + 1)).symm; funext i
      simp [regNotFn, hab.apply_not_mem_left i]
    have hcIn_not : regNotFn rA β cIn = 0 := by simp [regNotFn, hca, hcIn0]
    have hra := regNat_regNotFn rA β
    have hra_lt := regNat_lt rA β
    have hrb_lt := regNat_lt rB β
    have hiff : (2 ^ (w + 1) ≤ regNat rA (regNotFn rA β) + regNat rB β + 0) ↔
        regNat rA β < regNat rB β := by
      have hpos := Nat.two_pow_pos (w + 1)
      omega
    by_cases hqo : q = out
    · rw [hqo, regNotFn, ite_eq_right hoa, carryOutFn, Function.update_self,
        ltRegFn, Function.update_self, hrb, hcIn_not, ZMod.val_zero,
        regNotFn, ite_eq_right hoa]
      simp only [hiff]
    · simp only [carryOutFn, ltRegFn, Function.update_of_ne hqo]
      by_cases hqA : q ∈ rA.image
      · simp only [regNotFn, hqA, ↓reduceIte, Function.update_of_ne hqo]
        rw [add_assoc, one_add_one_zmod2, add_zero]
      · simp [regNotFn, hqA, Function.update_of_ne hqo]
  · simp [hanc]

/-- Constant comparator `rA < K` (`K < 2^(w+1)`) flipping `out`, `4 * (w + 1)` `T`, `0` `TOFF`. -/
def ltConst (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rTmp rCarry : QRegister (w + 1) n) (K : ℕ)
    (hat : rA.DisjointWires rTmp) (hac : rA.DisjointWires rCarry) (htc : rTmp.DisjointWires rCarry)
    (hca : cIn ∉ rA.image) (hct : cIn ∉ rTmp.image) (hcc : cIn ∉ rCarry.image)
    (hoa : out ∉ rA.image) (hot : out ∉ rTmp.image) (hoc : out ∉ rCarry.image)
    (hco : cIn ≠ out) : DynamicCircuit Var n :=
  .seq (.circuit (loadConstCirc rTmp K))
    (.seq (ltReg v cIn out rA rTmp rCarry hat hac htc hca hct hcc hoa hot hoc hco)
      (.circuit (loadConstCirc rTmp K)))

@[simp] theorem count_ltConst_t (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rTmp rCarry : QRegister (w + 1) n) (K : ℕ)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (ltConst v cIn out rA rTmp rCarry K h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.T =
      4 * (w + 1) := by
  simp [ltConst]

@[simp] theorem count_ltConst_toff (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rTmp rCarry : QRegister (w + 1) n) (K : ℕ)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (ltConst v cIn out rA rTmp rCarry K h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.TOFF =
      0 := by
  simp [ltConst]

/-- Bit-assignment involution flipping `out` iff `regNat rA < K`. -/
noncomputable def ltConstFn {w : ℕ} (out : Wire n) (rA : QRegister w n) (K : ℕ)
    (β : BitAssignment n) : BitAssignment n :=
  Function.update β out (β out + if regNat rA β < K then 1 else 0)

theorem ltConstFn_invol {w : ℕ} (out : Wire n) (rA : QRegister w n) (K : ℕ)
    (hoa : out ∉ rA.image) (β : BitAssignment n) :
    ltConstFn out rA K (ltConstFn out rA K β) = β := by
  unfold ltConstFn
  let val : ZMod 2 := β out + if regNat rA β < K then 1 else 0
  have ha : regNat rA (Function.update β out val) = regNat rA β := by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits w).symm; funext i
    exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rA out hoa i).symm val β
  change Function.update (Function.update β out val) out
    (Function.update β out val out + if regNat rA (Function.update β out val) < K then 1 else 0) = β
  simp only [ha, Function.update_self, Function.update_idem, val]
  rw [add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]

/-- Constant-threshold comparator unitary flipping `out` iff `regNat rA < K`. -/
noncomputable def ltConstUnitary {w : ℕ} (out : Wire n) (rA : QRegister w n) (K : ℕ)
    (hoa : out ∉ rA.image) : Unitary (2 ^ n) :=
  involUnitary (ltConstFn out rA K) (ltConstFn_invol out rA K hoa)

theorem cleanSim_ltConst [DecidableEq Var] (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rTmp rCarry : QRegister (w + 1) n) (K : ℕ) (hK : K < 2 ^ (w + 1))
    (hat : rA.DisjointWires rTmp) (hac : rA.DisjointWires rCarry) (htc : rTmp.DisjointWires rCarry)
    (hca : cIn ∉ rA.image) (hct : cIn ∉ rTmp.image) (hcc : cIn ∉ rCarry.image)
    (hoa : out ∉ rA.image) (hot : out ∉ rTmp.image) (hoc : out ∉ rCarry.image)
    (hco : cIn ≠ out) :
    let hdisj_cc : (QRegister.singleton cIn).DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro _ j;
      exact QRegister.ne_apply_of_not_mem_image rCarry cIn hcc j
    let hdisj_all : rTmp.DisjointWires ((QRegister.singleton cIn).concat rCarry hdisj_cc) := by
      rw [QRegister.disjoint_iff]; intro i j
      refine Fin.addCases ?_ ?_ j
      · intro i0; have : i0 = 0 := Fin.ext (by omega)
        rw [this, QRegister.concat_apply_left];
        exact (QRegister.ne_apply_of_not_mem_image rTmp cIn hct i).symm
      · intro jc; rw [QRegister.concat_apply_right]; exact htc.ne i jc
    CleanSim v (rTmp.concat ((QRegister.singleton cIn).concat rCarry hdisj_cc) hdisj_all)
      (ltConstUnitary out rA K hoa)
      (ltConst v cIn out rA rTmp rCarry K hat hac htc hca hct hcc hoa hot hoc hco) := by
  intro hdisj_cc hdisj_all
  let rCC := (QRegister.singleton cIn).concat rCarry hdisj_cc
  let rAll := rTmp.concat rCC hdisj_all
  have hload_comm : (loadConstCirc rTmp K).eval.1 * rCC.basisOutcomeProjector 0 =
      rCC.basisOutcomeProjector 0 * (loadConstCirc rTmp K).eval.1 := by
    apply circuit_comm_projector_of_disjoint
    rw [Finset.disjoint_left]
    intro q hq hmem
    have hqt := support_loadConstCirc_subset rTmp K hq
    rw [QRegister.mem_image] at hqt hmem
    obtain ⟨it, rfl⟩ := hqt; obtain ⟨jc, hjc⟩ := hmem
    exact hdisj_all.ne it jc hjc.symm
  have hload_sim : CleanSim v rCC (loadConstCirc rTmp K).eval (.circuit (loadConstCirc rTmp K)) :=
    CleanSim.of_circuit v rCC _ hload_comm
  have hlt := cleanSim_ltReg v cIn out rA rTmp rCarry hat hac htc hca hct hcc hoa hot hoc hco
  have hseq_cc := hload_sim.seq (hlt.seq hload_sim)
  -- Expand clean ancillas from rCC to rAll = rTmp ++ rCC
  have hsub_cc : rCC.image ⊆ rAll.image := by
    intro q hq; rw [QRegister.mem_image] at hq ⊢; obtain ⟨j, rfl⟩ := hq
    exact ⟨Fin.natAdd (w + 1) j, QRegister.concat_apply_right rTmp rCC hdisj_all j⟩
  have hseq_comm_all :
      (((loadConstCirc rTmp K).eval * ltRegUnitary out rA rTmp hoa hot) *
        (loadConstCirc rTmp K).eval).1 * rAll.basisOutcomeProjector 0 =
      rAll.basisOutcomeProjector 0 *
        (((loadConstCirc rTmp K).eval * ltRegUnitary out rA rTmp hoa hot) *
          (loadConstCirc rTmp K).eval).1 := by
    apply comm_projector_of_ket; intro β
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_loadConstCirc, ltRegUnitary,
      involUnitary_mulVec_ket, ket_reg_projector_zero]
    have hfix : ∀ i : Fin (w + 1 + (1 + (w + 1))),
        loadConstFn rTmp K (ltRegFn out rA rTmp (loadConstFn rTmp K β)) (rAll i) = β (rAll i) := by
      intro i
      refine Fin.addCases ?_ ?_ i
      · intro it
        rw [QRegister.concat_apply_left, loadConstFn, xorLoadFn_apply_reg, ltRegFn,
          Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rTmp out hot it).symm,
          loadConstFn, xorLoadFn_apply_reg, add_assoc, CharTwo.add_self_eq_zero, add_zero]
      · intro jc
        have hnot : rCC jc ∉ rTmp.image := hdisj_all.apply_not_mem_left jc
        have hne_o : rCC jc ≠ out := by
          refine Fin.addCases ?_ ?_ jc
          · intro i0; have : i0 = 0 := Fin.ext (by omega)
            rw [this, QRegister.concat_apply_left]; exact hco
          · intro jr; rw [QRegister.concat_apply_right]
            exact (QRegister.ne_apply_of_not_mem_image rCarry out hoc jr).symm
        rw [QRegister.concat_apply_right, loadConstFn, xorLoadFn_apply_outside _ _ _ _ hnot,
          ltRegFn, Function.update_of_ne hne_o, loadConstFn, xorLoadFn_apply_outside _ _ _ _ hnot]
    simp [hfix]
  have hseq_all := hseq_cc.expand_anc hsub_cc hseq_comm_all
  have hcomm_target : (ltConstUnitary out rA K hoa).1 * rAll.basisOutcomeProjector 0 =
      rAll.basisOutcomeProjector 0 * (ltConstUnitary out rA K hoa).1 := by
    apply comm_projector_of_ket; intro β
    rw [ltConstUnitary, involUnitary_mulVec_ket, ket_reg_projector_zero]
    have hfix : ∀ i : Fin (w + 1 + (1 + (w + 1))), ltConstFn out rA K β (rAll i) = β (rAll i) := by
      intro i; unfold ltConstFn
      refine Fin.addCases ?_ ?_ i
      · intro it; rw [QRegister.concat_apply_left]
        exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rTmp out hot it).symm _ _
      · intro jc; rw [QRegister.concat_apply_right]
        refine Fin.addCases ?_ ?_ jc
        · intro i0; have : i0 = 0 := Fin.ext (by omega)
          rw [this, QRegister.concat_apply_left]; exact Function.update_of_ne hco _ _
        · intro jr; rw [QRegister.concat_apply_right]
          exact Function.update_of_ne
            (QRegister.ne_apply_of_not_mem_image rCarry out hoc jr).symm _ _
    simp [hfix]
  apply hseq_all.congr hcomm_target
  apply matrix_ext_ket; intro β
  simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
  by_cases hall : ∀ i : Fin (w + 1 + (1 + (w + 1))), β (rAll i) = 0
  · rw [ite_eq_left hall]
    rw [ket_loadConstCirc, ltRegUnitary, involUnitary_mulVec_ket, ket_loadConstCirc,
      ltConstUnitary, involUnitary_mulVec_ket]
    have htmp0 : ∀ i : Fin (w + 1), β (rTmp i) = 0 := fun i ↦ by
      simpa [rAll] using hall (Fin.castAdd (1 + (w + 1)) i)
    have hra : regNat rA (loadConstFn rTmp K β) = regNat rA β := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits (w + 1)).symm; funext i
      exact xorLoadFn_apply_outside rTmp _ β (rA i) (hat.apply_not_mem_right i)
    have hrt : regNat rTmp (loadConstFn rTmp K β) = K := by
      rw [regNat_loadConstFn_of_zero rTmp K β htmp0, Nat.mod_eq_of_lt hK]
    apply congrArg ket; funext q
    by_cases hqo : q = out
    · rw [hqo]
      simp only [ltRegFn, ltConstFn, Function.update_self, hra, hrt]
      rw [loadConstFn, xorLoadFn_apply_outside _ _ _ _ hot, Function.update_self,
        loadConstFn, xorLoadFn_apply_outside _ _ _ _ hot]
    · rw [ltConstFn, Function.update_of_ne hqo]
      by_cases hqt : q ∈ rTmp.image
      · rw [QRegister.mem_image] at hqt; obtain ⟨it, rfl⟩ := hqt
        rw [loadConstFn, xorLoadFn_apply_reg, ltRegFn, Function.update_of_ne hqo,
          loadConstFn, xorLoadFn_apply_reg, add_assoc, CharTwo.add_self_eq_zero, add_zero]
      · rw [loadConstFn, xorLoadFn_apply_outside _ _ _ _ hqt, ltRegFn, Function.update_of_ne hqo,
          loadConstFn, xorLoadFn_apply_outside _ _ _ _ hqt]
  · simp [hall]

end Comparators

/-! ## Section 2: Monomial Unary-Iteration `QROM` (`xorQrom`, `czQrom`) -/

section MonomialQROM

variable {Var : Type} {n : ℕ}

/-- Monomial unitary `|β⟩ ↦ φ(β) • |f(β)⟩` where `f` is an involution and `|φ(β)| = 1`. -/
noncomputable def monomialUnitary (f : BitAssignment n → BitAssignment n) (hf : ∀ β, f (f β) = β)
    (φ : BitAssignment n → ℂ) (hφ : ∀ β, star (φ β) * φ β = 1) : Unitary (2 ^ n) :=
  diagPhaseUnitary φ hφ * involUnitary f hf

theorem monomialUnitary_mulVec_ket (f : BitAssignment n → BitAssignment n) (hf : ∀ β, f (f β) = β)
    (φ : BitAssignment n → ℂ) (hφ : ∀ β, star (φ β) * φ β = 1) (β : BitAssignment n) :
    (monomialUnitary f hf φ hφ).1 *ᵥ ket β = φ (f β) • ket (f β) := by
  rw [monomialUnitary, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, involUnitary_mulVec_ket,
    diagPhaseUnitary_mulVec_ket]

/-- Controlled monomial table unitary: when `β ctrl = 1` and `regNat rAddr β < bound`, applies
`φ (offset + regNat rAddr β) β • ket (f (offset + regNat rAddr β) β)`; otherwise identity. -/
noncomputable def unaryTableFn {d : ℕ} (ctrl : Wire n) (rAddr : QRegister d n)
    (bound offset : ℕ) (f : ℕ → BitAssignment n → BitAssignment n)
    (β : BitAssignment n) : BitAssignment n :=
  if β ctrl = 1 ∧ regNat rAddr β < bound then f (offset + regNat rAddr β) β else β

theorem unaryTableFn_invol {d : ℕ} (ctrl : Wire n) (rAddr : QRegister d n)
    (bound offset : ℕ) (f : ℕ → BitAssignment n → BitAssignment n)
    (hfinv : ∀ x β, f x (f x β) = β)
    (hf_ctrl : ∀ x β, f x β ctrl = β ctrl)
    (hf_addr : ∀ x β i, f x β (rAddr i) = β (rAddr i)) (β : BitAssignment n) :
    unaryTableFn ctrl rAddr bound offset f (unaryTableFn ctrl rAddr bound offset f β) = β := by
  by_cases h : β ctrl = 1 ∧ regNat rAddr β < bound
  · have h1 : unaryTableFn ctrl rAddr bound offset f β = f (offset + regNat rAddr β) β := by
      unfold unaryTableFn; exact ite_eq_left h
    have hreg : regNat rAddr (f (offset + regNat rAddr β) β) = regNat rAddr β := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits d).symm; funext i
      exact hf_addr _ β i
    have h' : f (offset + regNat rAddr β) β ctrl = 1 ∧
        regNat rAddr (f (offset + regNat rAddr β) β) < bound := by
      rw [hf_ctrl, hreg]; exact h
    rw [h1]; unfold unaryTableFn; rw [ite_eq_left h', hreg, hfinv]
  · have h1 : unaryTableFn ctrl rAddr bound offset f β = β := by
      unfold unaryTableFn; exact ite_eq_right h
    rw [h1, h1]

/-- Diagonal phase factor applied by the unary-iteration table. -/
noncomputable def unaryTablePhase {d : ℕ} (ctrl : Wire n) (rAddr : QRegister d n)
    (bound offset : ℕ) (φ : ℕ → BitAssignment n → ℂ) (β : BitAssignment n) : ℂ :=
  if β ctrl = 1 ∧ regNat rAddr β < bound then φ (offset + regNat rAddr β) β else 1

theorem unaryTablePhase_norm {d : ℕ} (ctrl : Wire n) (rAddr : QRegister d n)
    (bound offset : ℕ) (φ : ℕ → BitAssignment n → ℂ)
    (hφ : ∀ x β, star (φ x β) * φ x β = 1) (β : BitAssignment n) :
    star (unaryTablePhase ctrl rAddr bound offset φ β) *
      unaryTablePhase ctrl rAddr bound offset φ β = 1 := by
  unfold unaryTablePhase
  split_ifs
  · exact hφ _ β
  · simp

/-- Controlled table-lookup unitary implemented by unary iteration. -/
noncomputable def unaryTableUnitary {d : ℕ} (ctrl : Wire n) (rAddr : QRegister d n)
    (bound offset : ℕ) (f : ℕ → BitAssignment n → BitAssignment n)
    (hfinv : ∀ x β, f x (f x β) = β)
    (hf_ctrl : ∀ x β, f x β ctrl = β ctrl)
    (hf_addr : ∀ x β i, f x β (rAddr i) = β (rAddr i))
    (φ : ℕ → BitAssignment n → ℂ) (hφ : ∀ x β, star (φ x β) * φ x β = 1) : Unitary (2 ^ n) :=
  monomialUnitary
    (unaryTableFn ctrl rAddr bound offset f)
    (unaryTableFn_invol ctrl rAddr bound offset f hfinv hf_ctrl hf_addr)
    (unaryTablePhase ctrl rAddr bound offset φ)
    (unaryTablePhase_norm ctrl rAddr bound offset φ hφ)

/-- Generic `CleanSim` correctness theorem for `unaryIter` over any `0`-`T` monomial leaf family
(covers BOTH multi-bit XOR-`QROM` and `CZ` diagonal phase-`QROM`!). -/
theorem cleanSim_unaryIter_monomial [DecidableEq Var] (v : Var) :
    ∀ {d : ℕ} (ctrl : Wire n) (rAddr rAncs : QRegister d n)
      (hca : ctrl ∉ rAddr.image) (hcc : ctrl ∉ rAncs.image) (hac : rAddr.DisjointWires rAncs)
      (bound offset : ℕ)
      (leafCirc : ℕ → Wire n → Circuit n)
      (f : ℕ → BitAssignment n → BitAssignment n) (hfinv : ∀ x β, f x (f x β) = β)
      (φ : ℕ → BitAssignment n → ℂ) (hφ : ∀ x β, star (φ x β) * φ x β = 1)
      (hf_ctrl : ∀ x β, f x β ctrl = β ctrl)
      (hf_addr : ∀ x β i, f x β (rAddr i) = β (rAddr i))
      (_hf_anc : ∀ x β i, f x β (rAncs i) = β (rAncs i))
      (_hφ_f : ∀ x β, φ x (f x β) = φ x β)
      (_hφ_upd_ctrl : ∀ x β b, φ x (Function.update β ctrl b) = φ x β)
      (_hφ_upd_addr : ∀ x β i b, φ x (Function.update β (rAddr i) b) = φ x β)
      (_hφ_upd_anc : ∀ x β i b, φ x (Function.update β (rAncs i) b) = φ x β)
      (_hf_upd_ctrl : ∀ x β b q, q ≠ ctrl → f x (Function.update β ctrl b) q = f x β q)
      (_hf_upd_addr : ∀ x β i b q, q ≠ rAddr i → f x (Function.update β (rAddr i) b) q = f x β q)
      (_hf_upd_anc : ∀ x β i b q, q ≠ rAncs i → f x (Function.update β (rAncs i) b) q = f x β q)
      (_hleaf_act : ∀ x w β, w = ctrl ∨ w ∈ rAncs.image →
        (leafCirc x w).eval.1 *ᵥ ket β =
          if β w = 1 then φ x β • ket (f x β) else ket β),
      CleanSim v rAncs
        (unaryTableUnitary ctrl rAddr bound offset f hfinv hf_ctrl hf_addr φ hφ)
        (unaryIter v ctrl rAddr rAncs hca hcc hac bound offset (fun x w ↦ .circuit (leafCirc x w)))
  | 0, ctrl, rAddr, rAncs, hca, hcc, hac, bound, offset, leafCirc,
      f, hfinv, φ, hφ, hf_ctrl, hf_addr, hf_anc, hφ_f, _, _, _, _, _, _, hleaf_act => by
      unfold unaryIter
      by_cases hb0 : bound = 0
      · subst hb0; rw [ite_eq_left rfl]
        have h1 : unaryTableUnitary ctrl rAddr 0 offset f hfinv hf_ctrl hf_addr φ hφ = 1 := by
          apply unitary_ext_ket; intro β
          rw [unaryTableUnitary, monomialUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec]
          simp [unaryTableFn, unaryTablePhase]
        rw [h1]
        exact CleanSim.identity v rAncs
      · rw [ite_eq_right hb0]
        have hcomm : (leafCirc offset ctrl).eval.1 * rAncs.basisOutcomeProjector 0 =
            rAncs.basisOutcomeProjector 0 * (leafCirc offset ctrl).eval.1 := by
          apply comm_projector_of_ket; intro β
          rw [hleaf_act offset ctrl β (Or.inl rfl)]
          by_cases hc : β ctrl = 1
          · rw [ite_eq_left hc, Matrix.mulVec_smul, ket_reg_projector_zero]
            simp
          · rw [ite_eq_right hc, ket_reg_projector_zero]
        have hsim := CleanSim.of_circuit v rAncs (leafCirc offset ctrl) hcomm
        have hUeq : (leafCirc offset ctrl).eval =
            unaryTableUnitary ctrl rAddr bound offset f hfinv hf_ctrl hf_addr φ hφ := by
          apply unitary_ext_ket; intro β
          rw [hleaf_act offset ctrl β (Or.inl rfl), unaryTableUnitary, monomialUnitary_mulVec_ket]
          have h0 : regNat rAddr β = 0 := regNat_zero_width rAddr β
          have hlt : 0 < bound := Nat.pos_of_ne_zero hb0
          by_cases hc : β ctrl = 1
          · have hcond : β ctrl = 1 ∧ regNat rAddr β < bound := ⟨hc, by omega⟩
            rw [ite_eq_left hc, unaryTableFn, ite_eq_left hcond, unaryTablePhase]
            have hcond' : f (offset + regNat rAddr β) β ctrl = 1 ∧
                regNat rAddr (f (offset + regNat rAddr β) β) < bound := by
              rw [hf_ctrl, regNat_zero_width]; exact ⟨hc, hlt⟩
            rw [ite_eq_left hcond', h0, add_zero, regNat_zero_width, add_zero, hφ_f]
          · have hcond : ¬ (β ctrl = 1 ∧ regNat rAddr β < bound) := fun h ↦ hc h.1
            rw [ite_eq_right hc, unaryTableFn, ite_eq_right hcond, unaryTablePhase,
              ite_eq_right hcond, one_smul]
        rwa [hUeq] at hsim
  | d + 1, ctrl, rAddr, rAncs, hca, hcc, hac, bound, offset, leafCirc,
      f, hfinv, φ, hφ, hf_ctrl, hf_addr, hf_anc, hφ_f,
      hφ_upd_ctrl, hφ_upd_addr, hφ_upd_anc, hf_upd_ctrl, hf_upd_addr, hf_upd_anc, hleaf_act => by
      unfold unaryIter
      by_cases hb0 : bound = 0
      · subst hb0; rw [ite_eq_left rfl]
        have h1 : unaryTableUnitary ctrl rAddr 0 offset f hfinv hf_ctrl hf_addr φ hφ = 1 := by
          apply unitary_ext_ket; intro β
          rw [unaryTableUnitary, monomialUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec]
          simp [unaryTableFn, unaryTablePhase]
        rw [h1]
        exact CleanSim.identity v rAncs
      · rw [ite_eq_right hb0]
        let half := 2 ^ d
        let top := rAddr (Fin.last d)
        let aTop := rAncs (Fin.last d)
        have hctop : ctrl ≠ top := QRegister.ne_apply_of_not_mem_image rAddr ctrl hca (Fin.last d)
        have hcaTop : ctrl ≠ aTop := QRegister.ne_apply_of_not_mem_image rAncs ctrl hcc (Fin.last d)
        have htopA : top ≠ aTop := hac.ne (Fin.last d) (Fin.last d)
        have hsubA : aTop ∉ (regInit rAddr).image := fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm
          exact hac.ne i.castSucc (Fin.last d) hi
        have hsubC : aTop ∉ (regInit rAncs).image := last_not_mem_regInit_image rAncs
        have hsubD : (regInit rAddr).DisjointWires (regInit rAncs) := by
          rw [QRegister.disjoint_iff]; intro i j; exact hac.ne i.castSucc j.castSucc
        have hdisj_a : (QRegister.singleton aTop).DisjointWires (regInit rAncs) := by
          rw [QRegister.disjoint_iff]; intro _ j
          exact QRegister.ne_apply_of_not_mem_image (regInit rAncs) aTop hsubC j
        have hctrl_not_init : ctrl ∉ (regInit rAncs).image :=
          fun hm ↦ hcc (regInit_image_subset rAncs hm)
        have htop_not_init : top ∉ (regInit rAncs).image := fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm
          exact hac.ne (Fin.last d) i.castSucc hi.symm
        have himg_eq : ((QRegister.singleton aTop).concat (regInit rAncs) hdisj_a).image =
            rAncs.image := by
          ext q; simp only [QRegister.mem_image]; constructor
          · rintro ⟨i, rfl⟩; refine Fin.addCases ?_ ?_ i
            · intro i0; have : i0 = 0 := Fin.ext (by omega)
              rw [this, QRegister.concat_apply_left]; exact ⟨Fin.last d, rfl⟩
            · intro j; rw [QRegister.concat_apply_right]; exact ⟨j.castSucc, rfl⟩
          · rintro ⟨i, rfl⟩
            refine Fin.lastCases ?_ ?_ i
            · exact ⟨Fin.castAdd d 0, by simp [aTop]⟩
            · intro j; exact ⟨Fin.natAdd 1 j, by simp⟩
        have hP_eq :
          ((QRegister.singleton aTop).concat (regInit rAncs) hdisj_a).basisOutcomeProjector 0 =
            rAncs.basisOutcomeProjector 0 := by
          apply matrix_ext_ket; intro β
          rw [ket_reg_projector_zero, ket_reg_projector_zero]
          have hiff : (∀ i : Fin (1 + d),
            β (((QRegister.singleton aTop).concat (regInit rAncs) hdisj_a) i) = 0) ↔
              ∀ j : Fin (d + 1), β (rAncs j) = 0 := by
            constructor
            · intro hall j; refine Fin.lastCases ?_ ?_ j
              · simpa [aTop] using hall (Fin.castAdd d 0)
              · intro i'; simpa using hall (Fin.natAdd 1 i')
            · intro hall i; refine Fin.addCases ?_ ?_ i
              · intro i0; have : i0 = 0 := Fin.ext (by omega)
                rw [this, QRegister.concat_apply_left]; exact hall (Fin.last d)
              · intro j; rw [QRegister.concat_apply_right]; exact hall j.castSucc
          by_cases h : ∀ j : Fin (d + 1), β (rAncs j) = 0
          · simp [h, hiff.mpr h]
          · have : ¬ ∀ i : Fin (1 + d),
              β (((QRegister.singleton aTop).concat (regInit rAncs) hdisj_a) i) = 0 :=
              fun ha ↦ h (hiff.mp ha)
            simp [h, this]
        have hleaf_sub : ∀ x w β, w = aTop ∨ w ∈ (regInit rAncs).image →
            (leafCirc x w).eval.1 *ᵥ ket β = if β w = 1 then φ x β • ket (f x β) else ket β := by
          intro x w β hw
          apply hleaf_act x w β
          rcases hw with rfl | hm
          · exact Or.inr (by rw [QRegister.mem_image]; exact ⟨Fin.last d, rfl⟩)
          · exact Or.inr (regInit_image_subset rAncs hm)
        have hcomm_target :
          (unaryTableUnitary ctrl rAddr bound offset f hfinv hf_ctrl hf_addr φ hφ).1 *
            rAncs.basisOutcomeProjector 0 =
            rAncs.basisOutcomeProjector 0 *
              (unaryTableUnitary ctrl rAddr bound offset f hfinv hf_ctrl hf_addr φ hφ).1 := by
          apply comm_projector_of_ket; intro β
          rw [unaryTableUnitary, monomialUnitary_mulVec_ket, Matrix.mulVec_smul,
            ket_reg_projector_zero]
          have hfix : ∀ i : Fin (d + 1),
            unaryTableFn ctrl rAddr bound offset f β (rAncs i) = β (rAncs i) := by
            intro i; unfold unaryTableFn; split_ifs
            · exact hf_anc _ β i
            · rfl
          by_cases h0 : ∀ i : Fin (d + 1), β (rAncs i) = 0 <;> simp [h0, hfix]
        let T_top := (Circuit.TOFF ctrl top aTop hctop hcaTop htopA).eval
        have hX_disj : Disjoint (Circuit.X top).support rAncs.image := by
          rw [Circuit.support_single, Finset.disjoint_singleton_left]
          exact hac.apply_not_mem_right (Fin.last d)
        have hX_sim := CleanSim.of_circuit_disjoint v rAncs (Circuit.X top) hX_disj
        by_cases hle : bound ≤ half
        · rw [ite_eq_left hle]
          have hrec := cleanSim_unaryIter_monomial v aTop (regInit rAddr) (regInit rAncs)
            hsubA hsubC hsubD bound offset leafCirc f hfinv φ hφ
            (fun x β ↦ hf_anc x β (Fin.last d))
            (fun x β i ↦ hf_addr x β i.castSucc)
            (fun x β i ↦ hf_anc x β i.castSucc)
            hφ_f
            (fun x β b ↦ hφ_upd_anc x β (Fin.last d) b)
            (fun x β i b ↦ hφ_upd_addr x β i.castSucc b)
            (fun x β i b ↦ hφ_upd_anc x β i.castSucc b)
            (fun x β b q hq ↦ hf_upd_anc x β (Fin.last d) b q hq)
            (fun x β i b q hq ↦ hf_upd_addr x β i.castSucc b q hq)
            (fun x β i b q hq ↦ hf_upd_anc x β i.castSucc b q hq)
            hleaf_sub
          let U_rec := unaryTableUnitary aTop (regInit rAddr) bound offset f hfinv
            (fun x β ↦ hf_anc x β (Fin.last d)) (fun x β i ↦ hf_addr x β i.castSucc) φ hφ
          have hcomm_aTop : (T_top * U_rec * T_top).1 *
              (QRegister.singleton aTop).basisOutcomeProjector 0 =
              (QRegister.singleton aTop).basisOutcomeProjector 0 * (T_top * U_rec * T_top).1 := by
            apply comm_projector_of_ket; intro β
            simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, T_top, U_rec, ket_TOFF,
              unaryTableUnitary, monomialUnitary_mulVec_ket, Matrix.mulVec_smul]
            have hbit :
                Function.update
                  (unaryTableFn aTop (regInit rAddr) bound offset f
                    (Function.update β aTop (β aTop + β ctrl * β top)))
                  aTop
                  (unaryTableFn aTop (regInit rAddr) bound offset f
                      (Function.update β aTop (β aTop + β ctrl * β top)) aTop +
                    unaryTableFn aTop (regInit rAddr) bound offset f
                      (Function.update β aTop (β aTop + β ctrl * β top)) ctrl *
                    unaryTableFn aTop (regInit rAddr) bound offset f
                      (Function.update β aTop (β aTop + β ctrl * β top)) top) aTop = β aTop := by
              have hf1 : unaryTableFn aTop (regInit rAddr) bound offset f
                  (Function.update β aTop (β aTop + β ctrl * β top)) aTop =
                  β aTop + β ctrl * β top := by
                unfold unaryTableFn; split_ifs
                · rw [hf_anc _ _ (Fin.last d), Function.update_self]
                · rw [Function.update_self]
              have hf2 : unaryTableFn aTop (regInit rAddr) bound offset f
                  (Function.update β aTop (β aTop + β ctrl * β top)) ctrl = β ctrl := by
                unfold unaryTableFn; split_ifs
                · rw [hf_ctrl, Function.update_of_ne hcaTop]
                · rw [Function.update_of_ne hcaTop]
              have hf3 : unaryTableFn aTop (regInit rAddr) bound offset f
                  (Function.update β aTop (β aTop + β ctrl * β top)) top = β top := by
                unfold unaryTableFn; split_ifs
                · rw [hf_addr _ _ (Fin.last d), Function.update_of_ne htopA]
                · rw [Function.update_of_ne htopA]
              rw [Function.update_self, hf1, hf2, hf3, add_assoc, CharTwo.add_self_eq_zero,
                add_zero]
            rw [ket_reg_projector_zero]
            simp only [QRegister.singleton_apply, hbit]
            by_cases h0 : ∀ _ : Fin 1, β aTop = 0 <;> simp
          have hbr := CleanSim.tempAnd_bracket v ctrl top aTop (regInit rAncs)
            hctop hcaTop htopA hdisj_a hctrl_not_init htop_not_init hrec hcomm_aTop
          have hbr_anc : CleanSim v rAncs (T_top * U_rec * T_top) _ :=
            hbr.expand_anc (by rw [himg_eq]) (by rw [← hP_eq]; exact hbr.1)
          have hfull := hX_sim.seq (hbr_anc.seq hX_sim)
          apply hfull.congr hcomm_target
          apply matrix_ext_ket; intro β
          simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
          by_cases hanc0 : ∀ i : Fin (d + 1), β (rAncs i) = 0
          · rw [ite_eq_left hanc0]
            have haTop0 : β aTop = 0 := hanc0 (Fin.last d)
            simp only [T_top, U_rec, ket_X, ket_TOFF, unaryTableUnitary, monomialUnitary_mulVec_ket,
              Matrix.mulVec_smul]
            have hreg_init_eq : ∀ b1 b2, regNat (regInit rAddr)
                (Function.update (Function.update β top b1) aTop b2) = regNat (regInit rAddr) β :=
                  by
              intro b1 b2; unfold regNat localIdx; congr 1
              apply congrArg (basisBits d).symm; funext i
              rw [regInit_apply, Function.update_of_ne (hac.ne i.castSucc (Fin.last d)),
                Function.update_of_ne (fun h ↦ Fin.castSucc_ne_last i (rAddr.wires.injective h))]
            have htop_val : (β top + 1) = 1 ↔ β top = 0 := by
              rcases bit_cases (β top) with ht | ht <;> simp [ht, one_add_one_zmod2]
            have hreg_split := regNat_init rAddr β
            have hinit_lt := regNat_lt (regInit rAddr) β
            by_cases hcond : β ctrl = 1 ∧ regNat rAddr β < bound
            · have htop0 : β top = 0 := by
                rcases bit_cases (β top) with ht | ht
                · exact ht
                · exfalso; rw [ht] at hreg_split
                  have : (1 : ZMod 2).val = 1 := rfl
                  rw [this, one_mul] at hreg_split; omega
              have hreg_eq : regNat rAddr β = regNat (regInit rAddr) β := by
                rw [htop0] at hreg_split; simpa using hreg_split
              have hlt_init : regNat (regInit rAddr) β < bound := by
                rw [← hreg_eq]; exact hcond.2
              have hcond_inner :
                  Function.update (Function.update β top (β top + 1)) aTop
                    (Function.update β top (β top + 1) aTop +
                      Function.update β top (β top + 1) ctrl *
                        Function.update β top (β top + 1) top) aTop = 1 ∧
                  regNat (regInit rAddr) (Function.update (Function.update β top (β top + 1)) aTop
                    (Function.update β top (β top + 1) aTop +
                      Function.update β top (β top + 1) ctrl *
                        Function.update β top (β top + 1) top)) < bound := by
                refine ⟨?_, by rw [hreg_init_eq]; exact hlt_init⟩
                simp [Function.update_of_ne htopA.symm, Function.update_of_ne hctop, haTop0,
                  hcond.1, htop0]
              simp only [unaryTableFn, unaryTablePhase, hcond_inner, hcond, and_self, ↓reduceIte]
              have hcond_out : f (offset + regNat rAddr β) β ctrl = 1 ∧
                  regNat rAddr (f (offset + regNat rAddr β) β) < bound := by
                have hr : regNat rAddr (f (offset + regNat rAddr β) β) = regNat rAddr β := by
                  unfold regNat localIdx; congr 1; apply congrArg (basisBits (d + 1)).symm; funext i
                  exact hf_addr _ β i
                rw [hf_ctrl, hr]; exact hcond
              rw [ite_eq_left hcond_out, hreg_init_eq, ← hreg_eq]
              have hcond_in2 :
                  f (offset + regNat rAddr β) (Function.update (Function.update β top (β top +
                    1)) aTop
                    (Function.update β top (β top + 1) aTop +
                      Function.update β top (β top + 1) ctrl *
                        Function.update β top (β top + 1) top)) aTop = 1 ∧
                  regNat (regInit rAddr) (f (offset + regNat rAddr β)
                    (Function.update (Function.update β top (β top + 1)) aTop
                      (Function.update β top (β top + 1) aTop +
                        Function.update β top (β top + 1) ctrl *
                          Function.update β top (β top + 1) top))) < bound := by
                refine ⟨?_, ?_⟩
                · rw [hf_anc _ _ (Fin.last d)]
                  simp [aTop, Function.update_of_ne htopA.symm, Function.update_of_ne hctop, haTop0,
                    hcond.1, htop0]
                · have hr : regNat (regInit rAddr) (f (offset + regNat rAddr β)
                      (Function.update (Function.update β top (β top + 1)) aTop
                        (Function.update β top (β top + 1) aTop +
                          Function.update β top (β top + 1) ctrl *
                            Function.update β top (β top + 1) top))) = regNat (regInit rAddr) β :=
                              by
                    unfold regNat localIdx; congr 1; apply congrArg (basisBits d).symm; funext i
                    rw [regInit_apply, hf_addr _ _ i.castSucc,
                      Function.update_of_ne (hac.ne i.castSucc (Fin.last d)),
                      Function.update_of_ne (fun h ↦
                        Fin.castSucc_ne_last i (rAddr.wires.injective h))]
                  rw [hr]; exact hlt_init
              rw [ite_eq_left hcond_in2]
              have hr_in : regNat (regInit rAddr) (f (offset + regNat rAddr β)
                  (Function.update (Function.update β top (β top + 1)) aTop
                    (Function.update β top (β top + 1) aTop +
                      Function.update β top (β top + 1) ctrl *
                        Function.update β top (β top + 1) top))) = regNat rAddr β := by
                rw [hreg_eq]
                unfold regNat localIdx; congr 1; apply congrArg (basisBits d).symm; funext i
                rw [regInit_apply, hf_addr _ _ i.castSucc,
                  Function.update_of_ne (hac.ne i.castSucc (Fin.last d)),
                  Function.update_of_ne (fun h ↦ Fin.castSucc_ne_last i (rAddr.wires.injective h))]
              have hr_out : regNat rAddr (f (offset + regNat rAddr β) β) = regNat rAddr β := by
                unfold regNat localIdx; congr 1; apply congrArg (basisBits (d + 1)).symm; funext i
                exact hf_addr _ β i
              rw [hr_in, hr_out, hφ_f, hφ_f, hφ_upd_anc _ _ (Fin.last d),
                hφ_upd_addr _ _ (Fin.last d)]
              congr 1; apply congrArg ket; funext q
              by_cases hqt : q = top
              · rw [hqt, Function.update_self, Function.update_of_ne htopA,
                  hf_addr _ _ (Fin.last d), Function.update_of_ne htopA, Function.update_self,
                  add_assoc, one_add_one_zmod2, add_zero, hf_addr _ _ (Fin.last d)]
              · rw [Function.update_of_ne hqt]
                by_cases hqa : q = aTop
                · rw [hqa, Function.update_self, hf_anc _ _ (Fin.last d), hf_ctrl,
                    hf_addr _ _ (Fin.last d), Function.update_self, Function.update_of_ne hcaTop,
                    Function.update_of_ne htopA, Function.update_of_ne htopA.symm,
                    Function.update_of_ne hctop, Function.update_self, haTop0, hcond.1, htop0,
                    hf_anc _ _ (Fin.last d), haTop0]
                  simp [one_add_one_zmod2]
                · rw [Function.update_of_ne hqa, hf_upd_anc _ _ (Fin.last d) _ q hqa,
                    hf_upd_addr _ _ (Fin.last d) _ q hqt]
            · -- Outside active region: identity on both sides!
              have hcond_inner : ¬ (
                  Function.update (Function.update β top (β top + 1)) aTop
                    (Function.update β top (β top + 1) aTop +
                      Function.update β top (β top + 1) ctrl *
                        Function.update β top (β top + 1) top) aTop = 1 ∧
                  regNat (regInit rAddr) (Function.update (Function.update β top (β top + 1)) aTop
                    (Function.update β top (β top + 1) aTop +
                      Function.update β top (β top + 1) ctrl *
                        Function.update β top (β top + 1) top)) < bound) := by
                rintro ⟨ha1, hlt⟩
                rw [hreg_init_eq] at hlt
                simp only [Function.update_self, Function.update_of_ne htopA.symm,
                  Function.update_of_ne hctop, haTop0, zero_add] at ha1
                have hc1 : β ctrl = 1 := by
                  rcases bit_cases (β ctrl) with h | h <;> simp [h] at ha1 ⊢
                have ht0 : β top = 0 := by
                  rcases bit_cases (β top) with h | h <;> simp [h, one_add_one_zmod2] at ha1 ⊢
                apply hcond; refine ⟨hc1, ?_⟩
                rw [hreg_split, ht0]; simpa using hlt
              simp only [unaryTableFn, unaryTablePhase, hcond_inner, hcond, ↓reduceIte, one_smul]
              apply congrArg ket; funext q
              by_cases hqt : q = top
              · rw [hqt, Function.update_self, Function.update_of_ne htopA,
                  Function.update_of_ne htopA, Function.update_self,
                  add_assoc, one_add_one_zmod2, add_zero]
              · rw [Function.update_of_ne hqt]
                by_cases hqa : q = aTop
                · rw [hqa, Function.update_self, Function.update_self,
                    Function.update_of_ne hcaTop, Function.update_of_ne htopA,
                    Function.update_of_ne htopA.symm, Function.update_of_ne hctop,
                    Function.update_self, add_assoc, CharTwo.add_self_eq_zero, add_zero]
                · rw [Function.update_of_ne hqa, Function.update_of_ne hqa,
                    Function.update_of_ne hqt]
          · simp [hanc0]
        · -- Split case `bound > 2^d`: Babbush CNOT flip trick!
          rw [ite_eq_right hle]
          have hrecL := cleanSim_unaryIter_monomial v aTop (regInit rAddr) (regInit rAncs)
            hsubA hsubC hsubD half offset leafCirc f hfinv φ hφ
            (fun x β ↦ hf_anc x β (Fin.last d))
            (fun x β i ↦ hf_addr x β i.castSucc)
            (fun x β i ↦ hf_anc x β i.castSucc)
            hφ_f
            (fun x β b ↦ hφ_upd_anc x β (Fin.last d) b)
            (fun x β i b ↦ hφ_upd_addr x β i.castSucc b)
            (fun x β i b ↦ hφ_upd_anc x β i.castSucc b)
            (fun x β b q hq ↦ hf_upd_anc x β (Fin.last d) b q hq)
            (fun x β i b q hq ↦ hf_upd_addr x β i.castSucc b q hq)
            (fun x β i b q hq ↦ hf_upd_anc x β i.castSucc b q hq)
            hleaf_sub
          have hrecR := cleanSim_unaryIter_monomial v aTop (regInit rAddr) (regInit rAncs)
            hsubA hsubC hsubD (bound - half) (offset + half) leafCirc f hfinv φ hφ
            (fun x β ↦ hf_anc x β (Fin.last d))
            (fun x β i ↦ hf_addr x β i.castSucc)
            (fun x β i ↦ hf_anc x β i.castSucc)
            hφ_f
            (fun x β b ↦ hφ_upd_anc x β (Fin.last d) b)
            (fun x β i b ↦ hφ_upd_addr x β i.castSucc b)
            (fun x β i b ↦ hφ_upd_anc x β i.castSucc b)
            (fun x β b q hq ↦ hf_upd_anc x β (Fin.last d) b q hq)
            (fun x β i b q hq ↦ hf_upd_addr x β i.castSucc b q hq)
            (fun x β i b q hq ↦ hf_upd_anc x β i.castSucc b q hq)
            hleaf_sub
          have hflip_disj : Disjoint (Circuit.CNOT ctrl aTop hcaTop ;;ᶜ Circuit.X top).support
              (regInit rAncs).image := by
            rw [Circuit.support_seq, Circuit.support_cnot, Circuit.support_single,
              Finset.disjoint_left]
            intro q hq hm
            simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq
            rcases hq with (rfl | rfl) | rfl
            · exact hctrl_not_init hm
            · exact hsubC hm
            · exact htop_not_init hm
          have hflip := CleanSim.of_circuit_disjoint v (regInit rAncs)
            (Circuit.CNOT ctrl aTop hcaTop ;;ᶜ Circuit.X top) hflip_disj
          have hmid := hrecL.seq (hflip.seq hrecR)
          let UL := unaryTableUnitary aTop (regInit rAddr) half offset f hfinv
            (fun x β ↦ hf_anc x β (Fin.last d)) (fun x β i ↦ hf_addr x β i.castSucc) φ hφ
          let UR := unaryTableUnitary aTop (regInit rAddr) (bound - half) (offset + half) f hfinv
            (fun x β ↦ hf_anc x β (Fin.last d)) (fun x β i ↦ hf_addr x β i.castSucc) φ hφ
          let F_mid := (Circuit.CNOT ctrl aTop hcaTop ;;ᶜ Circuit.X top).eval
          let U_mid := (UR * F_mid) * UL
          have hX_init_disj : Disjoint (Circuit.X top).support rAncs.image := hX_disj
          have hcomm_aTop : (T_top * U_mid * T_top).1 *
              (QRegister.singleton aTop).basisOutcomeProjector 0 =
              (QRegister.singleton aTop).basisOutcomeProjector 0 * (T_top * U_mid * T_top).1 := by
            apply comm_projector_of_ket; intro β
            simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, T_top, U_mid, UL, UR, F_mid,
              eval_seq_mulVec, ket_TOFF, ket_CNOT, ket_X, unaryTableUnitary,
              monomialUnitary_mulVec_ket, Matrix.mulVec_smul, smul_smul,
              Function.update_of_ne htopA]
            have hbit :
                Function.update
                  (unaryTableFn aTop (regInit rAddr) (bound - half) (offset + half) f
                    (Function.update
                      (Function.update
                        (unaryTableFn aTop (regInit rAddr) half offset f
                          (Function.update β aTop (β aTop + β ctrl * β top)))
                        aTop
                        (unaryTableFn aTop (regInit rAddr) half offset f
                            (Function.update β aTop (β aTop + β ctrl * β top)) aTop +
                          unaryTableFn aTop (regInit rAddr) half offset f
                            (Function.update β aTop (β aTop + β ctrl * β top)) ctrl))
                      top
                      (unaryTableFn aTop (regInit rAddr) half offset f
                        (Function.update β aTop (β aTop + β ctrl * β top)) top + 1)))
                  aTop
                  (unaryTableFn aTop (regInit rAddr) (bound - half) (offset + half) f
                      (Function.update
                        (Function.update
                          (unaryTableFn aTop (regInit rAddr) half offset f
                            (Function.update β aTop (β aTop + β ctrl * β top)))
                          aTop
                          (unaryTableFn aTop (regInit rAddr) half offset f
                              (Function.update β aTop (β aTop + β ctrl * β top)) aTop +
                            unaryTableFn aTop (regInit rAddr) half offset f
                              (Function.update β aTop (β aTop + β ctrl * β top)) ctrl))
                        top
                        (unaryTableFn aTop (regInit rAddr) half offset f
                          (Function.update β aTop (β aTop + β ctrl * β top)) top + 1)) aTop +
                    unaryTableFn aTop (regInit rAddr) (bound - half) (offset + half) f
                      (Function.update
                        (Function.update
                          (unaryTableFn aTop (regInit rAddr) half offset f
                            (Function.update β aTop (β aTop + β ctrl * β top)))
                          aTop
                          (unaryTableFn aTop (regInit rAddr) half offset f
                              (Function.update β aTop (β aTop + β ctrl * β top)) aTop +
                            unaryTableFn aTop (regInit rAddr) half offset f
                              (Function.update β aTop (β aTop + β ctrl * β top)) ctrl))
                        top
                        (unaryTableFn aTop (regInit rAddr) half offset f
                          (Function.update β aTop (β aTop + β ctrl * β top)) top + 1)) ctrl *
                    unaryTableFn aTop (regInit rAddr) (bound - half) (offset + half) f
                      (Function.update
                        (Function.update
                          (unaryTableFn aTop (regInit rAddr) half offset f
                            (Function.update β aTop (β aTop + β ctrl * β top)))
                          aTop
                          (unaryTableFn aTop (regInit rAddr) half offset f
                              (Function.update β aTop (β aTop + β ctrl * β top)) aTop +
                            unaryTableFn aTop (regInit rAddr) half offset f
                              (Function.update β aTop (β aTop + β ctrl * β top)) ctrl))
                        top
                        (unaryTableFn aTop (regInit rAddr) half offset f
                          (Function.update β aTop (β aTop + β ctrl * β top)) top + 1)) top) aTop =
                            β aTop := by
              have h2a : ∀ γ : BitAssignment n,
                  unaryTableFn aTop (regInit rAddr) half offset f γ aTop = γ aTop := fun γ ↦ by
                unfold unaryTableFn; split_ifs
                · exact hf_anc _ γ (Fin.last d)
                · rfl
              have h2c : ∀ γ : BitAssignment n,
                  unaryTableFn aTop (regInit rAddr) half offset f γ ctrl = γ ctrl := fun γ ↦ by
                unfold unaryTableFn; split_ifs
                · exact hf_ctrl _ γ
                · rfl
              have h2t : ∀ γ : BitAssignment n,
                  unaryTableFn aTop (regInit rAddr) half offset f γ top = γ top := fun γ ↦ by
                unfold unaryTableFn; split_ifs
                · exact hf_addr _ γ (Fin.last d)
                · rfl
              have h4a : ∀ γ : BitAssignment n,
                  unaryTableFn aTop (regInit rAddr) (bound - half) (offset + half) f γ aTop =
                    γ aTop := fun γ ↦ by
                unfold unaryTableFn; split_ifs
                · exact hf_anc _ γ (Fin.last d)
                · rfl
              have h4c : ∀ γ : BitAssignment n,
                  unaryTableFn aTop (regInit rAddr) (bound - half) (offset + half) f γ ctrl =
                    γ ctrl := fun γ ↦ by
                unfold unaryTableFn; split_ifs
                · exact hf_ctrl _ γ
                · rfl
              have h4t : ∀ γ : BitAssignment n,
                  unaryTableFn aTop (regInit rAddr) (bound - half) (offset + half) f γ top =
                    γ top := fun γ ↦ by
                unfold unaryTableFn; split_ifs
                · exact hf_addr _ γ (Fin.last d)
                · rfl
              rw [Function.update_self, h4a, h4c, h4t, Function.update_of_ne htopA.symm,
                Function.update_self, Function.update_of_ne hctop, Function.update_of_ne hcaTop,
                Function.update_self, h2a, h2c, h2t, Function.update_self,
                Function.update_of_ne hcaTop, Function.update_of_ne htopA]
              calc β aTop + β ctrl * β top + β ctrl + β ctrl * (β top + 1)
                  = β aTop + (β ctrl * β top + β ctrl * β top) + (β ctrl + β ctrl) := by ring
                _ = β aTop := by simp [CharTwo.add_self_eq_zero]
            rw [ket_reg_projector_zero]
            simp only [QRegister.singleton_apply, hbit]
            by_cases h0 : ∀ _ : Fin 1, β aTop = 0 <;> simp
          -- Wait: notice in the split branch, X(top) is BEFORE andCompute, and X(top) is INSIDE
          -- (before the right child) instead of after andUncompute!
          -- So the outer sequence is: X(top) ;; tempAnd_bracket(ctrl, top, aTop, mid_with_flip)!
          -- Wait: tempAnd_bracket has andCompute(ctrl, top, aTop) ;; mid ;; andUncompute(ctrl, top,
          -- aTop),
          -- whose unitary is T_top * U_mid * T_top — check on β with β aTop = 0:
          -- X(top) flips top to top+1; T_top sets aTop = ctrl*(top+1); UL runs if aTop=1 (i.e.
          -- top=0);
          -- F_mid flips aTop ^= ctrl (so aTop = ctrl*top!) and flips top back to top!;
          -- UR runs if aTop=1 (i.e. top=1); final T_top uncomputes aTop ^= ctrl*top = 0!
          -- Note: T_top is the SAME Toffoli (ctrl, top, aTop), and since F_mid ALREADY flipped top
          -- back, the final `T_top` uncomputes `aTop` cleanly WITHOUT needing a second `X(top)`!
          have hbr := CleanSim.tempAnd_bracket v ctrl top aTop (regInit rAncs)
            hctop hcaTop htopA hdisj_a hctrl_not_init htop_not_init hmid hcomm_aTop
          have hbr_anc : CleanSim v rAncs (T_top * U_mid * T_top) _ :=
            hbr.expand_anc (by rw [himg_eq]) (by rw [← hP_eq]; exact hbr.1)
          have hfull := hX_sim.seq hbr_anc
          apply hfull.congr hcomm_target
          apply matrix_ext_ket; intro β
          simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
          by_cases hanc0 : ∀ i : Fin (d + 1), β (rAncs i) = 0
          · rw [ite_eq_left hanc0]
            have haTop0 : β aTop = 0 := hanc0 (Fin.last d)
            simp only [T_top, U_mid, UL, UR, F_mid, Submonoid.coe_mul, ← Matrix.mulVec_mulVec,
              eval_seq_mulVec, ket_X, ket_TOFF, ket_CNOT,
              unaryTableUnitary, monomialUnitary_mulVec_ket, Matrix.mulVec_smul, smul_smul]
            have hreg_split := regNat_init rAddr β
            have hinit_lt : regNat (regInit rAddr) β < half := regNat_lt (regInit rAddr) β
            have hreg_upd : ∀ γ : BitAssignment n, ∀ b1 b2,
                regNat (regInit rAddr) (Function.update (Function.update γ top b1) aTop b2) =
                  regNat (regInit rAddr) γ := fun γ b1 b2 ↦ by
              unfold regNat localIdx; congr 1; apply congrArg (basisBits d).symm; funext i
              rw [regInit_apply, Function.update_of_ne (hac.ne i.castSucc (Fin.last d)),
                Function.update_of_ne (fun h ↦ Fin.castSucc_ne_last i (rAddr.wires.injective h))]
            have hreg_upd2 : ∀ γ : BitAssignment n, ∀ b1 b2,
                regNat (regInit rAddr) (Function.update (Function.update γ aTop b1) top b2) =
                  regNat (regInit rAddr) γ := fun γ b1 b2 ↦ by
              unfold regNat localIdx; congr 1; apply congrArg (basisBits d).symm; funext i
              rw [regInit_apply,
                Function.update_of_ne (fun h ↦ Fin.castSucc_ne_last i (rAddr.wires.injective h)),
                Function.update_of_ne (hac.ne i.castSucc (Fin.last d))]
            rcases bit_cases (β ctrl) with hc | hc
            · -- ctrl = 0: neither branch fires
              have hcond : ¬ (β ctrl = 1 ∧ regNat rAddr β < bound) := by simp [hc]
              have h1a : Function.update (Function.update β top (β top + 1)) aTop
                  (Function.update β top (β top + 1) aTop +
                    Function.update β top (β top + 1) ctrl *
                      Function.update β top (β top + 1) top) aTop = 0 := by
                simp [Function.update_of_ne htopA.symm, Function.update_of_ne hctop, haTop0, hc]
              simp only [unaryTableFn, unaryTablePhase,
                Function.update_of_ne htopA, Function.update_of_ne htopA.symm,
                Function.update_of_ne hctop, Function.update_of_ne hcaTop,
                Function.update_self, haTop0, hc, add_zero, zero_mul,
                zero_ne_one, false_and, ↓reduceIte, one_smul, one_mul]
              apply congrArg ket; funext q
              by_cases hqt : q = top
              · rw [hqt]
                simp [Function.update_of_ne htopA, add_assoc, one_add_one_zmod2]
              · by_cases hqa : q = aTop
                · rw [hqa]
                  simp [haTop0]
                · simp [Function.update_of_ne hqt, Function.update_of_ne hqa]
            · -- ctrl = 1: split on top bit `β top`
              rcases bit_cases (β top) with ht | ht
                -- top = 0: LEFT child fires (regNat rAddr = regNat regInit < half < bound), RIGHT
                -- does not!
              · have hreg_eq : regNat rAddr β = regNat (regInit rAddr) β := by
                  rw [hreg_split, ht]; simp
                have hlt_b : regNat rAddr β < bound := by omega
                have hcond : β ctrl = 1 ∧ regNat rAddr β < bound := ⟨hc, hlt_b⟩
                have hr_f_eq : regNat rAddr (f (offset + regNat rAddr β) β) = regNat rAddr β := by
                  unfold regNat localIdx; congr 1; apply congrArg (basisBits (d + 1)).symm; funext i
                  exact hf_addr _ β i
                have hcond_out : f (offset + regNat rAddr β) β ctrl = 1 ∧
                    regNat rAddr (f (offset + regNat rAddr β) β) < bound := by
                  rw [hf_ctrl, hr_f_eq]; exact hcond
                have hβ2 : Function.update (Function.update β top (β top + 1)) aTop
                    (Function.update β top (β top + 1) aTop +
                      Function.update β top (β top + 1) ctrl *
                        Function.update β top (β top + 1) top) =
                    Function.update (Function.update β top 1) aTop 1 := by
                  simp [Function.update_of_ne htopA.symm, Function.update_of_ne hctop, haTop0, hc,
                    ht]
                rw [hβ2]
                set β2 : BitAssignment n := Function.update (Function.update β top 1) aTop 1
                have hβ2_a : β2 aTop = 1 := Function.update_self ..
                have hβ2_reg : regNat (regInit rAddr) β2 = regNat rAddr β := by
                  rw [hreg_eq]; exact hreg_upd β 1 1
                have hβ2_lt : regNat (regInit rAddr) β2 < half := by
                  rw [hβ2_reg, hreg_eq]; exact hinit_lt
                have h1 : β2 aTop = 1 ∧ regNat (regInit rAddr) β2 < half := ⟨hβ2_a, hβ2_lt⟩
                have hβ3_a : f (offset + regNat rAddr β) β2 aTop = 1 := by
                  rw [hf_anc _ _ (Fin.last d)]; simp [β2, aTop]
                have hβ3_c : f (offset + regNat rAddr β) β2 ctrl = 1 := by
                  rw [hf_ctrl];
                  simp [β2, Function.update_of_ne hcaTop, Function.update_of_ne hctop, hc]
                have hβ3_t : f (offset + regNat rAddr β) β2 top = 1 := by
                  rw [hf_addr _ _ (Fin.last d)]; simp [β2, top, Function.update_of_ne htopA]
                have hβ3_reg :
                  regNat (regInit rAddr) (f (offset + regNat rAddr β) β2) = regNat rAddr β := by
                  rw [hreg_eq]
                  unfold regNat localIdx; congr 1; apply congrArg (basisBits d).symm; funext i
                  rw [regInit_apply, hf_addr _ _ i.castSucc]
                  simp [β2, aTop, top, Function.update_of_ne (hac.ne i.castSucc (Fin.last d))]
                have hreg_lt_half : regNat rAddr β < half := by rw [hreg_eq]; exact hinit_lt
                have h1_post : f (offset + regNat rAddr β) β2 aTop = 1 ∧
                    regNat (regInit rAddr) (f (offset + regNat rAddr β) β2) < half :=
                  ⟨hβ3_a, by rw [hβ3_reg]; exact hreg_lt_half⟩
                simp only [unaryTableFn, unaryTablePhase, hcond, hcond_out, hr_f_eq,
                  h1, hβ2_reg, hreg_lt_half, h1_post, hβ3_reg, hβ3_c,
                  one_add_one_zmod2, Function.update_self, Function.update_of_ne htopA.symm,
                  zero_ne_one, false_and, and_self, ↓reduceIte, mul_one]
                have hφ_eq : φ (offset + regNat rAddr β) (f (offset + regNat rAddr β) β2) =
                    φ (offset + regNat rAddr β) (f (offset + regNat rAddr β) β) := by
                  rw [hφ_f, hφ_f, hφ_upd_anc _ _ (Fin.last d), hφ_upd_addr _ _ (Fin.last d)]
                rw [hφ_eq]
                congr 1; apply congrArg ket; funext q
                by_cases hqa : q = aTop
                · rw [hqa]
                  simp [Function.update_of_ne htopA, hβ3_t, one_add_one_zmod2, aTop,
                    hf_anc _ _ (Fin.last d), haTop0]
                · by_cases hqt : q = top
                  · rw [hqt]
                    simp [Function.update_of_ne htopA, hβ3_t, one_add_one_zmod2, top,
                      hf_addr _ _ (Fin.last d), ht]
                  · rw [Function.update_of_ne hqa, Function.update_of_ne hqt,
                      Function.update_of_ne hqa, hf_upd_anc _ _ (Fin.last d) _ q hqa,
                      hf_upd_addr _ _ (Fin.last d) _ q hqt]
                -- top = 1: LEFT child does NOT fire (aTop = 0), RIGHT fires iff regInit < bound -
                -- half!
              · have hreg_eq : regNat rAddr β = regNat (regInit rAddr) β + half := by
                  rw [hreg_split, ht]
                  have : (1 : ZMod 2).val = 1 := rfl
                  rw [this, one_mul]
                have hβ2 : Function.update (Function.update β top (β top + 1)) aTop
                    (Function.update β top (β top + 1) aTop +
                      Function.update β top (β top + 1) ctrl *
                        Function.update β top (β top + 1) top) =
                    Function.update (Function.update β top 0) aTop 0 := by
                  simp [Function.update_of_ne htopA.symm, Function.update_of_ne hctop,
                    haTop0, hc, ht, one_add_one_zmod2]
                rw [hβ2]
                have hβ2_a : Function.update (Function.update β top 0) aTop 0 aTop = 0 :=
                  Function.update_self ..
                simp only [unaryTableFn, unaryTablePhase, hβ2_a, zero_ne_one, false_and,
                  ↓reduceIte]
                have hβ5 : Function.update
                    (Function.update (Function.update (Function.update β top 0) aTop 0) aTop
                      (0 + Function.update (Function.update β top 0) aTop 0 ctrl))
                    top (Function.update (Function.update (Function.update β top 0) aTop 0) aTop
                      (0 + Function.update (Function.update β top 0) aTop 0 ctrl) top + 1) =
                    Function.update β aTop 1 := by
                  funext q
                  by_cases hqt : q = top
                  · rw [hqt]; simp [Function.update_of_ne htopA, ht]
                  · by_cases hqa : q = aTop
                    · rw [hqa]
                      simp [Function.update_of_ne htopA.symm, Function.update_of_ne hcaTop,
                        Function.update_of_ne hctop, hc]
                    · simp [Function.update_of_ne hqt, Function.update_of_ne hqa]
                rw [hβ5]
                set β5 : BitAssignment n := Function.update β aTop 1
                have hβ5_a : β5 aTop = 1 := Function.update_self ..
                have hβ5_reg : regNat (regInit rAddr) β5 = regNat (regInit rAddr) β := by
                  unfold regNat localIdx; congr 1; apply congrArg (basisBits d).symm; funext i
                  rw [regInit_apply]
                  simp [β5, aTop, Function.update_of_ne (hac.ne i.castSucc (Fin.last d))]
                by_cases hlt_r : regNat (regInit rAddr) β < bound - half
                · have hcond : β ctrl = 1 ∧ regNat rAddr β < bound := ⟨hc, by omega⟩
                  have hr_f_eq : regNat rAddr (f (offset + regNat rAddr β) β) = regNat rAddr β := by
                    unfold regNat localIdx; congr 1; apply congrArg (basisBits (d + 1)).symm;
                    funext i
                    exact hf_addr _ β i
                  have hcond_out : f (offset + regNat rAddr β) β ctrl = 1 ∧
                      regNat rAddr (f (offset + regNat rAddr β) β) < bound := by
                    rw [hf_ctrl, hr_f_eq]; exact hcond
                  have hidx_eq :
                    offset + half + regNat (regInit rAddr) β = offset + regNat rAddr β := by
                    omega
                  have h2_in : β5 aTop = 1 ∧ regNat (regInit rAddr) β5 < bound - half :=
                    ⟨hβ5_a, by rw [hβ5_reg]; exact hlt_r⟩
                  have hr2 : regNat (regInit rAddr) (f (offset + regNat rAddr β) β5) =
                      regNat (regInit rAddr) β := by
                    unfold regNat localIdx; congr 1; apply congrArg (basisBits d).symm; funext i
                    rw [regInit_apply, hf_addr _ _ i.castSucc]
                    simp [β5, aTop, Function.update_of_ne (hac.ne i.castSucc (Fin.last d))]
                  have h2_post : f (offset + regNat rAddr β) β5 aTop = 1 ∧
                      regNat (regInit rAddr) (f (offset + regNat rAddr β) β5) < bound - half :=
                    ⟨by rw [hf_anc _ _ (Fin.last d)]; simp [β5, aTop], by rw [hr2]; exact hlt_r⟩
                  simp only [hcond, hcond_out, hr_f_eq, h2_in, h2_post, hβ5_reg, hr2,
                    hidx_eq, hlt_r, and_self, ↓reduceIte, one_mul]
                  have hφ_eq : φ (offset + regNat rAddr β) (f (offset + regNat rAddr β) β5) =
                      φ (offset + regNat rAddr β) (f (offset + regNat rAddr β) β) := by
                    rw [hφ_f, hφ_f, hφ_upd_anc _ _ (Fin.last d)]
                  rw [hφ_eq]
                  congr 1; apply congrArg ket; funext q
                  by_cases hqa : q = aTop
                  · rw [hqa]
                    simp [β5, aTop, top, Function.update_of_ne hcaTop, Function.update_of_ne htopA,
                      hf_anc _ _ (Fin.last d), hf_ctrl, hf_addr _ _ (Fin.last d),
                      haTop0, hc, ht, one_add_one_zmod2]
                  · rw [Function.update_of_ne hqa, hf_upd_anc _ _ (Fin.last d) _ q hqa]
                · have hcond : ¬ (β ctrl = 1 ∧ regNat rAddr β < bound) := by omega
                  simp only [hcond, hβ5_reg, hlt_r, and_false, ↓reduceIte, one_mul, one_smul]
                  apply congrArg ket; funext q
                  by_cases hqa : q = aTop
                  · rw [hqa]
                    simp [β5, Function.update_of_ne hcaTop, Function.update_of_ne htopA,
                      haTop0, hc, ht, one_add_one_zmod2]
                  · simp [β5, Function.update_of_ne hqa]
          · simp [hanc0]

/-! ### Specializations: `xorQrom` and `czQrom` -/

/-- Controlled XOR of classical bit-vector `word : Fin w → ZMod 2` into `rData` controlled by `a`.
-/
def xorWordCirc {w : ℕ} (a : Wire n) (rData : QRegister w n)
    (ha : a ∉ rData.image) (word : Fin w → ZMod 2) : Circuit n :=
  let rec
    /-- Recursive auxiliary helper. -/
    go : ∀ {k : ℕ} (r : QRegister k n), a ∉ r.image → (Fin k → ZMod 2) → Circuit n
    | 0, _, _, _ => .identity
    | _ + 1, r, h, wd =>
        (if wd 0 = 1 then Circuit.CNOT a (r 0) (QRegister.ne_apply_of_not_mem_image r a h 0)
         else .identity) ;;ᶜ
          go (regTail r) (fun hm ↦ h (regTail_image_subset r hm)) (fun i ↦ wd i.succ)
  go rData ha word

@[simp] theorem count_xorWordCirc_t {w : ℕ} (a : Wire n) (rData : QRegister w n)
    (ha : a ∉ rData.image) (word : Fin w → ZMod 2) :
    (xorWordCirc a rData ha word).count PrimitiveGate.T = 0 := by
  unfold xorWordCirc
  induction w with
  | zero => simp [xorWordCirc.go]
  | succ k ih =>
      unfold xorWordCirc.go
      split_ifs <;> simp [ih]

@[simp] theorem count_xorWordCirc_toff {w : ℕ} (a : Wire n) (rData : QRegister w n)
    (ha : a ∉ rData.image) (word : Fin w → ZMod 2) :
    (xorWordCirc a rData ha word).count PrimitiveGate.TOFF = 0 := by
  unfold xorWordCirc
  induction w with
  | zero => simp [xorWordCirc.go]
  | succ k ih =>
      unfold xorWordCirc.go
      split_ifs <;> simp [ih]

theorem ket_xorWordCirc {w : ℕ} (a : Wire n) (rData : QRegister w n)
    (ha : a ∉ rData.image) (word : Fin w → ZMod 2) (β : BitAssignment n) :
    (xorWordCirc a rData ha word).eval.1 *ᵥ ket β =
      if β a = 1 then ket (xorLoadFn rData (fun _ ↦ word) β) else ket β := by
  unfold xorWordCirc
  induction w generalizing β with
  | zero =>
      simp only [xorWordCirc.go, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec]
      split_ifs
      · apply congrArg ket; funext q
        exact (xorLoadFn_apply_outside rData _ β q (by simp [QRegister.image])).symm
      · rfl
  | succ k ih =>
      rw [xorWordCirc.go, eval_seq_mulVec]
      have hhead : (if word 0 = 1 then Circuit.CNOT a (rData 0)
            (QRegister.ne_apply_of_not_mem_image rData a ha 0) else Circuit.identity).eval.1 *ᵥ
            ket β = ket (if β a = 1 then Function.update β (rData 0) (β (rData 0) +
              word 0) else β) := by
        split_ifs with hw hba
        · rw [ket_CNOT, hba, hw]
        · rw [ket_CNOT]
          have hba0 : β a = 0 := (bit_cases (β a)).resolve_right hba
          simp [hba0, Function.update_eq_self]
        · simp only [Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec]
          have hw0 : word 0 = 0 := (bit_cases (word 0)).resolve_right hw
          simp [hw0, Function.update_eq_self]
        · simp
      rw [hhead,
        ih (regTail rData) (fun hm ↦ ha (regTail_image_subset rData hm)) (fun i ↦ word i.succ)]
      by_cases hba : β a = 1
      · have hba' : Function.update β (rData 0) (β (rData 0) + word 0) a = 1 := by
          rw [Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rData a ha 0), hba]
        rw [ite_eq_left hba, ite_eq_left hba', ite_eq_left hba]
        apply congrArg ket; funext q
        by_cases hq : q ∈ rData.image
        · rw [QRegister.mem_image] at hq; obtain ⟨i, rfl⟩ := hq
          refine Fin.cases ?_ ?_ i
          · rw [xorLoadFn_apply_outside _ _ _ _ (head_not_mem_regTail_image rData),
              Function.update_self, xorLoadFn_apply_reg]
          · intro j
            have hne : rData j.succ ≠ rData 0 :=
              fun h ↦ Fin.succ_ne_zero j (rData.wires.injective h)
            rw [show rData j.succ = regTail rData j from rfl, xorLoadFn_apply_reg,
              show regTail rData j = rData j.succ from rfl, xorLoadFn_apply_reg,
              Function.update_of_ne hne]
        · have hnot : q ∉ (regTail rData).image := fun hm ↦ hq (regTail_image_subset rData hm)
          have hne : q ≠ rData 0 := fun heq ↦ hq (by rw [heq, QRegister.mem_image]; exact ⟨0, rfl⟩)
          rw [xorLoadFn_apply_outside _ _ _ _ hnot, xorLoadFn_apply_outside _ _ _ _ hq,
            Function.update_of_ne hne]
      · simp [hba]

/-- Controlled multi-`CZ` phase gadget: applies `(-1)^(β a * ∑ j, bits j * β (rOh j))`, `0` `T`, `0`
`TOFF`. -/
def czWordCirc {ku : ℕ} (a : Wire n) (rOh : QRegister ku n)
    (ha : a ∉ rOh.image) (bits : Fin ku → ZMod 2) : Circuit n :=
  let rec
    /-- Recursive auxiliary helper. -/
    go : ∀ {k : ℕ} (r : QRegister k n), a ∉ r.image → (Fin k → ZMod 2) → Circuit n
    | 0, _, _, _ => .identity
    | _ + 1, r, h, bs =>
        (if bs 0 = 1 then circuitCZ a (r 0) (QRegister.ne_apply_of_not_mem_image r a h 0)
         else .identity) ;;ᶜ
          go (regTail r) (fun hm ↦ h (regTail_image_subset r hm)) (fun i ↦ bs i.succ)
  go rOh ha bits

@[simp] theorem count_czWordCirc_t {ku : ℕ} (a : Wire n) (rOh : QRegister ku n)
    (ha : a ∉ rOh.image) (bits : Fin ku → ZMod 2) :
    (czWordCirc a rOh ha bits).count PrimitiveGate.T = 0 := by
  unfold czWordCirc
  induction ku with
  | zero => simp [czWordCirc.go]
  | succ k ih => unfold czWordCirc.go; split_ifs <;> simp [ih]

@[simp] theorem count_czWordCirc_toff {ku : ℕ} (a : Wire n) (rOh : QRegister ku n)
    (ha : a ∉ rOh.image) (bits : Fin ku → ZMod 2) :
    (czWordCirc a rOh ha bits).count PrimitiveGate.TOFF = 0 := by
  unfold czWordCirc
  induction ku with
  | zero => simp [czWordCirc.go]
  | succ k ih => unfold czWordCirc.go; split_ifs <;> simp [ih]

theorem ket_czWordCirc {ku : ℕ} (a : Wire n) (rOh : QRegister ku n)
    (ha : a ∉ rOh.image) (bits : Fin ku → ZMod 2) (β : BitAssignment n) :
    (czWordCirc a rOh ha bits).eval.1 *ᵥ ket β =
      if β a = 1 then bitSign (∑ j : Fin ku, bits j * β (rOh j)) • ket β else ket β := by
  unfold czWordCirc
  induction ku with
  | zero =>
      simp only [czWordCirc.go, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec,
        Finset.univ_eq_empty, Finset.sum_empty]
      split_ifs <;> simp [bitSign]
  | succ k ih =>
      rw [czWordCirc.go, eval_seq_mulVec]
      have hhead : (if bits 0 = 1 then circuitCZ a (rOh 0)
            (QRegister.ne_apply_of_not_mem_image rOh a ha 0) else Circuit.identity).eval.1 *ᵥ
            ket β = (if β a = 1 then bitSign (bits 0 * β (rOh 0)) else 1) • ket β := by
        split_ifs with hb hba
        · rw [ket_circuitCZ, hba, hb, one_mul]
        · rw [ket_circuitCZ]
          have hba0 : β a = 0 := (bit_cases (β a)).resolve_right hba
          simp [hba0, bitSign]
        · have hb0 : bits 0 = 0 := (bit_cases (bits 0)).resolve_right hb
          simp [hb0, bitSign]
        · simp
      rw [hhead, Matrix.mulVec_smul,
        ih (regTail rOh) (fun hm ↦ ha (regTail_image_subset rOh hm)) (fun i ↦ bits i.succ)]
      by_cases hba : β a = 1
      · rw [ite_eq_left hba, ite_eq_left hba, ite_eq_left hba, smul_smul, Fin.sum_univ_succ,
          bitSign_add]
        rfl
      · simp [hba]

end MonomialQROM

/-! ## Section 3: `0`-`T`-Uncompute Binary One-Hot Decoder & `SelectSwap` `1`-Bit Phase Oracle -/

section OneHotAndPhaseOracle

variable {Var : Type} {n : ℕ}

/-- Take first `k` wires of a `(k + m)`-wire register. -/
def regTake {k m : ℕ} (r : QRegister (k + m) n) : QRegister k n where
  wires :=
    ⟨fun i ↦ r (Fin.castAdd m i), fun _ _ h ↦ Fin.castAdd_injective k m (r.wires.injective h)⟩

/-- Drop first `k` wires of a `(k + m)`-wire register. -/
def regDrop {k m : ℕ} (r : QRegister (k + m) n) : QRegister m n where
  wires := ⟨fun j ↦ r (Fin.natAdd k j), fun _ _ h ↦ Fin.natAdd_injective m k (r.wires.injective h)⟩

@[simp] theorem regTake_apply {k m : ℕ} (r : QRegister (k + m) n) (i : Fin k) :
    regTake r i = r (Fin.castAdd m i) := rfl

@[simp] theorem regDrop_apply {k m : ℕ} (r : QRegister (k + m) n) (j : Fin m) :
    regDrop r j = r (Fin.natAdd k j) := rfl

theorem regTake_disjoint_regDrop {k m : ℕ} (r : QRegister (k + m) n) :
    (regTake r).DisjointWires (regDrop r) := by
  rw [QRegister.disjoint_iff]
  intro i j heq
  have h := r.wires.injective heq
  have := congrArg Fin.val h
  simp only [Fin.val_castAdd, Fin.val_natAdd] at this
  omega

theorem regNat_take {k m : ℕ} (r : QRegister (k + m) n) (β : BitAssignment n) :
    regNat (regTake r) β = regNat r β % 2 ^ k := by
  apply Nat.eq_of_testBit_eq
  intro b
  rw [Nat.testBit_mod_two_pow]
  by_cases hb : b < k
  · let ib : Fin k := ⟨b, hb⟩
    have h1 := regNat_testBit (regTake r) β ib
    have h2 := regNat_testBit r β (Fin.castAdd m ib)
    simp only [hb, decide_true, Bool.true_and]
    exact Bool.eq_iff_iff.mpr (iff_of_eq (by simpa [ib] using h1.trans h2.symm))
  · have hlt : regNat (regTake r) β < 2 ^ b :=
      lt_of_lt_of_le (regNat_lt (regTake r) β) (Nat.pow_le_pow_right (by omega) (by omega))
    simp [Nat.testBit_lt_two_pow hlt, hb]

theorem regNat_drop {k m : ℕ} (r : QRegister (k + m) n) (β : BitAssignment n) :
    regNat (regDrop r) β = regNat r β / 2 ^ k := by
  apply Nat.eq_of_testBit_eq
  intro b
  rw [Nat.testBit_div_two_pow]
  by_cases hb : b < m
  · let ib : Fin m := ⟨b, hb⟩
    have h1 := regNat_testBit (regDrop r) β ib
    have h2 := regNat_testBit r β (Fin.natAdd k ib)
    exact Bool.eq_iff_iff.mpr (iff_of_eq (by
      simpa [ib, add_comm] using h1.trans h2.symm))
  · have hlt1 : regNat (regDrop r) β < 2 ^ b :=
      lt_of_lt_of_le (regNat_lt (regDrop r) β) (Nat.pow_le_pow_right (by omega) (by omega))
    have hlt2 : regNat r β < 2 ^ (b + k) :=
      lt_of_lt_of_le (regNat_lt r β) (Nat.pow_le_pow_right (by omega) (by omega))
    rw [Nat.testBit_lt_two_pow hlt1, Nat.testBit_lt_two_pow hlt2]

theorem regNat_split {k m : ℕ} (r : QRegister (k + m) n) (β : BitAssignment n) :
    regNat r β = regNat (regTake r) β + 2 ^ k * regNat (regDrop r) β := by
  rw [regNat_take, regNat_drop]
  exact (Nat.mod_add_div (regNat r β) (2 ^ k)).symm

/-- Reindex a register along a width equality `a = b`. -/
def regCast {a b : ℕ} (h : a = b) (r : QRegister a n) : QRegister b n where
  wires := ⟨fun i ↦ r (Fin.cast h.symm i), fun _ _ heq ↦
    Fin.cast_injective h.symm (r.wires.injective heq)⟩

@[simp] theorem regCast_apply {a b : ℕ} (h : a = b) (r : QRegister a n) (i : Fin b) :
    regCast h r i = r (Fin.cast h.symm i) := rfl

@[simp] theorem regCast_image {a b : ℕ} (h : a = b) (r : QRegister a n) :
    (regCast h r).image = r.image := by
  ext q; simp only [QRegister.mem_image]; constructor
  · rintro ⟨i, rfl⟩; exact ⟨Fin.cast h.symm i, rfl⟩
  · rintro ⟨i, rfl⟩; exact ⟨Fin.cast h i, by simp⟩

/-- Classical one-hot state on `rOh : QRegister (2^r) n` for `rLo : QRegister r n`:
flips `rOh[regNat rLo β]` (so starting from `|0⟩`, only wire `regNat rLo β` is `1`). -/
noncomputable def oneHotBit (idx : ℕ) (j : ℕ) : ZMod 2 :=
  if j = idx then 1 else 0

/-- `CleanSim` for `oneHotLayer` wrapping any diagonal phase unitary `U_body = diagPhaseUnitary φ`!
When `rHi` starts in `|0⟩`, `oneHotLayer v xBit rLo rHi ... body` maps:
  `|β⟩ ↦ φ (split_xBit β) • |β⟩`
where `split_xBit β` moves any `1` bits from `rLo[j]` to `rHi[j]` iff `β xBit = 1`,
and cleanly restores `rHi` back to `|0⟩` with `0` uncompute `T` gates! -/
noncomputable def oneHotSplitFn {k : ℕ} (xBit : Wire n) (rLo rHi : QRegister k n)
    (β : BitAssignment n) : BitAssignment n :=
  fun q ↦
    if h1 : ∃ i : Fin k, rLo i = q then
      if β xBit = 1 then β q + β (rLo (Classical.choose h1)) else β q
    else if h2 : ∃ i : Fin k, rHi i = q then
      β q + β (rLo (Classical.choose h2)) * β xBit
    else β q

theorem oneHotSplitFn_apply_lo {k : ℕ} (xBit : Wire n) (rLo rHi : QRegister k n)
    (β : BitAssignment n) (i : Fin k) :
    oneHotSplitFn xBit rLo rHi β (rLo i) = if β xBit = 1 then 0 else β (rLo i) := by
  have h1 : ∃ j : Fin k, rLo j = rLo i := ⟨i, rfl⟩
  simp only [oneHotSplitFn, dite_eq_left h1]
  rw [rLo.wires.injective (Classical.choose_spec h1)]
  split_ifs
  · exact CharTwo.add_self_eq_zero _
  · rfl

theorem oneHotSplitFn_apply_hi {k : ℕ} (xBit : Wire n) (rLo rHi : QRegister k n)
    (hlh : rLo.DisjointWires rHi) (β : BitAssignment n) (i : Fin k) :
    oneHotSplitFn xBit rLo rHi β (rHi i) = β (rHi i) + β (rLo i) * β xBit := by
  have h1 : ¬ ∃ j : Fin k, rLo j = rHi i := by rintro ⟨j, hj⟩; exact hlh.ne j i hj
  have h2 : ∃ j : Fin k, rHi j = rHi i := ⟨i, rfl⟩
  simp only [oneHotSplitFn, dite_eq_right h1, dite_eq_left h2]
  rw [rHi.wires.injective (Classical.choose_spec h2)]

theorem oneHotSplitFn_apply_outside {k : ℕ} (xBit : Wire n) (rLo rHi : QRegister k n)
    (β : BitAssignment n) (q : Wire n) (h1 : q ∉ rLo.image) (h2 : q ∉ rHi.image) :
    oneHotSplitFn xBit rLo rHi β q = β q := by
  have hn1 : ¬ ∃ j : Fin k, rLo j = q := fun h ↦ h1 (by rw [QRegister.mem_image]; exact h)
  have hn2 : ¬ ∃ j : Fin k, rHi j = q := fun h ↦ h2 (by rw [QRegister.mem_image]; exact h)
  simp only [oneHotSplitFn, dite_eq_right hn1, dite_eq_right hn2]

theorem cleanSim_oneHotLayer_diag [DecidableEq Var] (v : Var) :
    ∀ {k m : ℕ} (xBit : Wire n) (rLo rHi : QRegister k n) (rRest : QRegister m n)
      (hxlo : xBit ∉ rLo.image) (hxhi : xBit ∉ rHi.image) (hlh : rLo.DisjointWires rHi)
      (hdisj_hi : rHi.DisjointWires rRest)
      (_hxrest : xBit ∉ rRest.image) (_hlorest : rLo.DisjointWires rRest)
      (φ : BitAssignment n → ℂ) (hφ : ∀ β, star (φ β) * φ β = 1)
      (body : DynamicCircuit Var n)
      (_hbody : CleanSim v rRest (diagPhaseUnitary φ hφ) body),
      CleanSim v (rHi.concat rRest hdisj_hi)
        (diagPhaseUnitary (fun β ↦ φ (oneHotSplitFn xBit rLo rHi β)) (fun _β ↦ hφ _))
        (oneHotLayer v xBit rLo rHi hxlo hxhi hlh body)
  | 0, m, xBit, rLo, rHi, rRest, _, _, _, hdisj_hi, _, _, φ, hφ, body, hbody => by
      have hsub : rRest.image ⊆ (rHi.concat rRest hdisj_hi).image := by
        intro q hq; rw [QRegister.mem_image] at hq ⊢; obtain ⟨j, rfl⟩ := hq
        exact ⟨Fin.natAdd 0 j, QRegister.concat_apply_right rHi rRest hdisj_hi j⟩
      have heq_U : diagPhaseUnitary (fun β ↦ φ (oneHotSplitFn xBit rLo rHi β)) (fun β ↦ hφ _) =
          diagPhaseUnitary φ hφ := by
        apply unitary_ext_ket; intro β
        rw [diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket]
        have hf : oneHotSplitFn xBit rLo rHi β = β := by
          funext q
          exact oneHotSplitFn_apply_outside xBit rLo rHi β q
            (by simp [QRegister.image]) (by simp [QRegister.image])
        rw [hf]
      rw [oneHotLayer, heq_U]
      exact hbody.expand_anc hsub (diagPhaseUnitary_comm_projector _ _ _)
  | k + 1, m, xBit, rLo, rHi, rRest, hxlo, hxhi, hlh, hdisj_hi, hxrest, hlorest, φ, hφ, body,
    hbody => by
      let lo0 := rLo 0; let hi0 := rHi 0
      have hlo_hi0 : lo0 ≠ hi0 := hlh.ne 0 0
      have hlo_x : lo0 ≠ xBit := (QRegister.ne_apply_of_not_mem_image rLo xBit hxlo 0).symm
      have hx_hi0 : xBit ≠ hi0 := QRegister.ne_apply_of_not_mem_image rHi xBit hxhi 0
      have hdisj_tail : (regTail rHi).DisjointWires rRest := by
        rw [QRegister.disjoint_iff]; intro i j; exact hdisj_hi.ne i.succ j
      have hih := cleanSim_oneHotLayer_diag v xBit (regTail rLo) (regTail rHi) rRest
        (fun hm ↦ hxlo (regTail_image_subset rLo hm))
        (fun hm ↦ hxhi (regTail_image_subset rHi hm))
        (by rw [QRegister.disjoint_iff]; intro i j; exact hlh.ne i.succ j.succ)
        hdisj_tail hxrest
        (by rw [QRegister.disjoint_iff]; intro i j; exact hlorest.ne i.succ j)
        φ hφ body hbody
      let rMidAnc := (regTail rHi).concat rRest hdisj_tail
      have hcnot_disj : Disjoint (Circuit.CNOT hi0 lo0 hlo_hi0.symm).support rMidAnc.image := by
        rw [Circuit.support_cnot, Finset.disjoint_left]
        intro q hq hm
        simp only [Finset.mem_insert, Finset.mem_singleton] at hq
        rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm
        rcases hq with rfl | rfl
        · revert hi; refine Fin.addCases ?_ ?_ i
          · intro j hi;
            exact Fin.succ_ne_zero j (rHi.wires.injective (by simp [rMidAnc, hi0] at hi))
          · intro j hi; exact hdisj_hi.ne 0 j (by simpa [rMidAnc, hi0] using hi.symm)
        · revert hi; refine Fin.addCases ?_ ?_ i
          · intro j hi; exact hlh.ne 0 j.succ (by simpa [rMidAnc, lo0] using hi.symm)
          · intro j hi; exact hlorest.ne 0 j (by simpa [rMidAnc, lo0] using hi.symm)
      have hcnot :=
        CleanSim.of_circuit_disjoint v rMidAnc (Circuit.CNOT hi0 lo0 hlo_hi0.symm) hcnot_disj
      have hmid := hcnot.seq (hih.seq hcnot)
      let T0 := (Circuit.TOFF lo0 xBit hi0 hlo_x hlo_hi0 hx_hi0).eval
      let U_mid := ((Circuit.CNOT hi0 lo0 hlo_hi0.symm).eval *
        diagPhaseUnitary (fun β ↦ φ (oneHotSplitFn xBit (regTail rLo) (regTail rHi) β)) (fun β ↦
          hφ _)) *
        (Circuit.CNOT hi0 lo0 hlo_hi0.symm).eval
      have hdisj_hi0 : (QRegister.singleton hi0).DisjointWires rMidAnc := by
        rw [QRegister.disjoint_iff]; intro _ j
        refine Fin.addCases ?_ ?_ j
        · intro j'; rw [QRegister.concat_apply_left];
          exact fun h ↦ Fin.succ_ne_zero j' (rHi.wires.injective h.symm)
        · intro j'; rw [QRegister.concat_apply_right]; exact hdisj_hi.ne 0 j'
      have hlo0_not_mid : lo0 ∉ rMidAnc.image := by
        intro hm; rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
        revert hj; refine Fin.addCases ?_ ?_ j
        · intro j' hj; exact hlh.ne 0 j'.succ (by simpa [rMidAnc, lo0] using hj.symm)
        · intro j' hj; exact hlorest.ne 0 j' (by simpa [rMidAnc, lo0] using hj.symm)
      have hx_not_mid : xBit ∉ rMidAnc.image := by
        intro hm; rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
        revert hj; refine Fin.addCases ?_ ?_ j
        · intro j' hj;
          exact hxhi (by rw [← hj, QRegister.mem_image]; exact ⟨j'.succ, by simp [rMidAnc]⟩)
        · intro j' hj;
          exact hxrest (by rw [← hj, QRegister.mem_image]; exact ⟨j', by simp [rMidAnc]⟩)
      have hcomm_hi0 : (T0 * U_mid * T0).1 * (QRegister.singleton hi0).basisOutcomeProjector 0 =
          (QRegister.singleton hi0).basisOutcomeProjector 0 * (T0 * U_mid * T0).1 := by
        apply comm_projector_of_ket; intro β
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, T0, U_mid, ket_TOFF, ket_CNOT,
          diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul]
        have hbit :
            Function.update
              (Function.update
                (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                  (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                    Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0))
                lo0
                (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                    (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                      Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) lo0 +
                  Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                    (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                      Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) hi0))
              hi0
              (Function.update
                  (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                    (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                      Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0))
                  lo0
                  (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                      (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                        Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) lo0 +
                    Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                      (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                        Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) hi0) hi0 +
                Function.update
                  (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                    (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                      Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0))
                  lo0
                  (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                      (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                        Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) lo0 +
                    Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                      (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                        Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) hi0) lo0 *
                Function.update
                  (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                    (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                      Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0))
                  lo0
                  (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                      (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                        Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) lo0 +
                    Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                      (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                        Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) hi0) xBit) hi0 =
                          β hi0 := by
          simp only [Function.update_self, Function.update_of_ne hlo_hi0,
            Function.update_of_ne hlo_hi0.symm, Function.update_of_ne hlo_x.symm,
            Function.update_of_ne hx_hi0, add_assoc, CharTwo.add_self_eq_zero, add_zero]
        rw [ket_reg_projector_zero]
        simp only [QRegister.singleton_apply, hbit]
        by_cases h0 : ∀ _ : Fin 1, β hi0 = 0 <;> simp
      have hbr := CleanSim.tempAnd_bracket v lo0 xBit hi0 rMidAnc hlo_x hlo_hi0 hx_hi0
        hdisj_hi0 hlo0_not_mid hx_not_mid hmid hcomm_hi0
      have himg_eq : ((QRegister.singleton hi0).concat rMidAnc hdisj_hi0).image =
          (rHi.concat rRest hdisj_hi).image := by
        ext q; simp only [QRegister.mem_image]; constructor
        · rintro ⟨i, rfl⟩; refine Fin.addCases ?_ ?_ i
          · intro i0; have : i0 = 0 := Fin.ext (by omega)
            rw [this, QRegister.concat_apply_left]; exact ⟨Fin.castAdd m 0, by simp [hi0]⟩
          · intro j; rw [QRegister.concat_apply_right]; refine Fin.addCases ?_ ?_ j
            · intro j'; exact ⟨Fin.castAdd m j'.succ, by simp [rMidAnc]⟩
            · intro j'; exact ⟨Fin.natAdd (k + 1) j', by simp [rMidAnc]⟩
        · rintro ⟨i, rfl⟩; refine Fin.addCases ?_ ?_ i
          · intro j; refine Fin.cases ?_ (fun j' ↦ ?_) j
            · exact ⟨Fin.castAdd (k + m) 0, by simp [hi0]⟩
            · exact ⟨Fin.natAdd 1 (Fin.castAdd m j'), by simp [rMidAnc]⟩
          · intro j; exact ⟨Fin.natAdd 1 (Fin.natAdd k j), by simp [rMidAnc]⟩
      have hP_eq : ((QRegister.singleton hi0).concat rMidAnc hdisj_hi0).basisOutcomeProjector 0 =
          (rHi.concat rRest hdisj_hi).basisOutcomeProjector 0 := by
        apply matrix_ext_ket; intro β; rw [ket_reg_projector_zero, ket_reg_projector_zero]
        have hiff : (∀ i, β (((QRegister.singleton hi0).concat rMidAnc hdisj_hi0) i) = 0) ↔
            ∀ j, β ((rHi.concat rRest hdisj_hi) j) = 0 := by
          constructor
          · intro hall j; refine Fin.addCases ?_ ?_ j
            · intro j'; refine Fin.cases ?_ (fun j'' ↦ ?_) j'
              · simpa [hi0] using hall (Fin.castAdd (k + m) 0)
              · simpa [rMidAnc] using hall (Fin.natAdd 1 (Fin.castAdd m j''))
            · intro j'; simpa [rMidAnc] using hall (Fin.natAdd 1 (Fin.natAdd k j'))
          · intro hall i; refine Fin.addCases ?_ ?_ i
            · intro i0; have : i0 = 0 := Fin.ext (by omega)
              rw [this, QRegister.concat_apply_left]; simpa [hi0] using hall (Fin.castAdd m 0)
            · intro j; rw [QRegister.concat_apply_right]; refine Fin.addCases ?_ ?_ j
              · intro j'; simpa [rMidAnc] using hall (Fin.castAdd m j'.succ)
              · intro j'; simpa [rMidAnc] using hall (Fin.natAdd (k + 1) j')
        by_cases h : ∀ j, β ((rHi.concat rRest hdisj_hi) j) = 0
        · simp [h, hiff.mpr h]
        · have : ¬ ∀ i, β (((QRegister.singleton hi0).concat rMidAnc hdisj_hi0) i) = 0 :=
            fun ha ↦ h (hiff.mp ha)
          simp [h, this]
      have hbr_anc : CleanSim v (rHi.concat rRest hdisj_hi) (T0 * U_mid * T0) _ :=
        hbr.expand_anc (by rw [himg_eq]) (by rw [← hP_eq]; exact hbr.1)
      apply hbr_anc.congr (diagPhaseUnitary_comm_projector _ _ _)
      apply matrix_ext_ket; intro β
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases hall : ∀ j, β ((rHi.concat rRest hdisj_hi) j) = 0
      · rw [ite_eq_left hall]
        have hhi0_0 : β hi0 = 0 := by simpa [hi0] using hall (Fin.castAdd m 0)
        simp only [T0, U_mid, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_TOFF, ket_CNOT,
          diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul]
        have hsplit_eq :
            oneHotSplitFn xBit (regTail rLo) (regTail rHi)
              (Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
                (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                  Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0)) =
            oneHotSplitFn xBit rLo rHi β := by
          funext q
          have hx_eq : Function.update (Function.update β hi0 (β hi0 + β lo0 * β xBit)) lo0
              (Function.update β hi0 (β hi0 + β lo0 * β xBit) lo0 +
                Function.update β hi0 (β hi0 + β lo0 * β xBit) hi0) xBit = β xBit := by
            rw [Function.update_of_ne hlo_x.symm, Function.update_of_ne hx_hi0]
          by_cases hq_lo : q ∈ rLo.image
          · rw [QRegister.mem_image] at hq_lo; obtain ⟨i, rfl⟩ := hq_lo
            rw [oneHotSplitFn_apply_lo]
            refine Fin.cases ?_ ?_ i
            · have hn1 : lo0 ∉ (regTail rLo).image := head_not_mem_regTail_image rLo
              have hn2 : lo0 ∉ (regTail rHi).image := fun hm ↦ by
                rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm; exact hlh.ne 0 j.succ hj.symm
              rw [show rLo 0 = lo0 from rfl, oneHotSplitFn_apply_outside _ _ _ _ _ hn1 hn2,
                Function.update_self, Function.update_of_ne hlo_hi0, Function.update_self,
                hhi0_0, zero_add]
              rcases bit_cases (β xBit) with hx | hx <;> simp [hx, CharTwo.add_self_eq_zero]
            · intro j
              have hne1 : rLo j.succ ≠ lo0 := fun h ↦ Fin.succ_ne_zero j (rLo.wires.injective h)
              have hne2 : rLo j.succ ≠ hi0 := hlh.ne j.succ 0
              rw [show rLo j.succ = regTail rLo j from rfl, oneHotSplitFn_apply_lo, hx_eq,
                regTail_apply, Function.update_of_ne hne1, Function.update_of_ne hne2]
          · by_cases hq_hi : q ∈ rHi.image
            · rw [QRegister.mem_image] at hq_hi; obtain ⟨i, rfl⟩ := hq_hi
              rw [oneHotSplitFn_apply_hi _ _ _ hlh]
              refine Fin.cases ?_ ?_ i
              · have hn1 : hi0 ∉ (regTail rLo).image := fun hm ↦ by
                  rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm; exact hlh.ne j.succ 0 hj
                have hn2 : hi0 ∉ (regTail rHi).image := head_not_mem_regTail_image rHi
                rw [show rHi 0 = hi0 from rfl, oneHotSplitFn_apply_outside _ _ _ _ _ hn1 hn2,
                  Function.update_of_ne hlo_hi0.symm, Function.update_self]
              · intro j
                have hne1 : rHi j.succ ≠ lo0 := (hlh.ne 0 j.succ).symm
                have hne2 : rHi j.succ ≠ hi0 := fun h ↦ Fin.succ_ne_zero j (rHi.wires.injective h)
                have hne3 : rLo j.succ ≠ lo0 := fun h ↦ Fin.succ_ne_zero j (rLo.wires.injective h)
                have hne4 : rLo j.succ ≠ hi0 := hlh.ne j.succ 0
                rw [show rHi j.succ = regTail rHi j from rfl,
                  oneHotSplitFn_apply_hi _ _ _
                    (by rw [QRegister.disjoint_iff]; intro a b; exact hlh.ne a.succ b.succ),
                  hx_eq, regTail_apply, regTail_apply, Function.update_of_ne hne1,
                  Function.update_of_ne hne2, Function.update_of_ne hne3,
                    Function.update_of_ne hne4]
            · have hn1 : q ∉ (regTail rLo).image := fun hm ↦ hq_lo (regTail_image_subset rLo hm)
              have hn2 : q ∉ (regTail rHi).image := fun hm ↦ hq_hi (regTail_image_subset rHi hm)
              have hne1 : q ≠ lo0 := fun h ↦ hq_lo (by rw [h, QRegister.mem_image]; exact ⟨0, rfl⟩)
              have hne2 : q ≠ hi0 := fun h ↦ hq_hi (by rw [h, QRegister.mem_image]; exact ⟨0, rfl⟩)
              rw [oneHotSplitFn_apply_outside _ _ _ _ _ hn1 hn2,
                oneHotSplitFn_apply_outside _ _ _ _ _ hq_lo hq_hi,
                Function.update_of_ne hne1, Function.update_of_ne hne2]
        rw [hsplit_eq]
        congr 1; apply congrArg ket; funext q
        by_cases hql : q = lo0
        · rw [hql]
          simp only [Function.update_of_ne hlo_hi0, Function.update_of_ne hlo_hi0.symm,
            Function.update_self, add_assoc, CharTwo.add_self_eq_zero, add_zero]
        · by_cases hqh : q = hi0
          · rw [hqh]
            simp only [Function.update_self, Function.update_of_ne hlo_hi0,
              Function.update_of_ne hlo_hi0.symm, Function.update_of_ne hlo_x.symm,
              Function.update_of_ne hx_hi0, add_assoc, CharTwo.add_self_eq_zero, add_zero]
          · simp [Function.update_of_ne hql, Function.update_of_ne hqh]
      · simp [hall, Matrix.mulVec_zero]

/-- Recursive `0`-`T`-uncompute binary one-hot decoder bracket on `rLo : QRegister (r + 1) n`
and `rOh : QRegister (2 ^ (r + 1)) n`, wrapping `body`.
Total `T` gates: `4 * (2^(r+1) - 2) + body.count T`, `0` `TOFF` gates! -/
def oneHotBracket (v : Var) :
    ∀ {r : ℕ} (rLo : QRegister (r + 1) n) (rOh : QRegister (2 ^ (r + 1)) n)
      (_hdisj : rLo.DisjointWires rOh) (_body : DynamicCircuit Var n), DynamicCircuit Var n
  | 0, rLo, rOh, hdisj, body =>
      let prep : Circuit n :=
        Circuit.X (rOh 0) ;;ᶜ
        Circuit.CNOT (rLo 0) (rOh 1) (hdisj.ne 0 1) ;;ᶜ
        Circuit.CNOT (rOh 1) (rOh 0) (fun h ↦
          absurd (congrArg Fin.val (rOh.wires.injective h)) (by decide))
      let unprep : Circuit n :=
        Circuit.CNOT (rOh 1) (rOh 0) (fun h ↦
          absurd (congrArg Fin.val (rOh.wires.injective h)) (by decide)) ;;ᶜ
        Circuit.CNOT (rLo 0) (rOh 1) (hdisj.ne 0 1) ;;ᶜ
        Circuit.X (rOh 0)
      .seq (.circuit prep) (.seq body (.circuit unprep))
  | r + 1, rLo, rOh, hdisj, body =>
      have hpow : 2 ^ (r + 2) = 2 ^ (r + 1) + 2 ^ (r + 1) := by rw [pow_succ, mul_two]
      let rOh2 := regCast hpow rOh
      let rOhLo := regTake rOh2
      let rOhHi := regDrop rOh2
      have hdisj_init : (regInit rLo).DisjointWires rOhLo := by
        rw [QRegister.disjoint_iff]; intro i j
        exact hdisj.ne i.castSucc (Fin.cast hpow.symm (Fin.castAdd (2 ^ (r + 1)) j))
      have hxlo : rLo (Fin.last (r + 1)) ∉ rOhLo.image := fun hm ↦ by
        rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
        exact hdisj.ne (Fin.last (r + 1)) (Fin.cast hpow.symm (Fin.castAdd (2 ^ (r + 1)) j)) hj.symm
      have hxhi : rLo (Fin.last (r + 1)) ∉ rOhHi.image := fun hm ↦ by
        rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
        exact hdisj.ne (Fin.last (r + 1)) (Fin.cast hpow.symm (Fin.natAdd (2 ^ (r + 1)) j)) hj.symm
      have hlh : rOhLo.DisjointWires rOhHi := regTake_disjoint_regDrop rOh2
      oneHotBracket v (regInit rLo) rOhLo hdisj_init
        (oneHotLayer v (rLo (Fin.last (r + 1))) rOhLo rOhHi hxlo hxhi hlh body)

@[simp] theorem count_oneHotBracket_t (v : Var) :
    ∀ {r : ℕ} (rLo : QRegister (r + 1) n) (rOh : QRegister (2 ^ (r + 1)) n)
      (hdisj : rLo.DisjointWires rOh) (body : DynamicCircuit Var n),
      (oneHotBracket v rLo rOh hdisj body).count PrimitiveGate.T =
        4 * (2 ^ (r + 1) - 2) + body.count PrimitiveGate.T
  | 0, rLo, rOh, hdisj, body => by simp [oneHotBracket]
  | r + 1, rLo, rOh, hdisj, body => by
      simp only [oneHotBracket, count_oneHotBracket_t, count_oneHotLayer_t]
      have hpos : 2 ≤ 2 ^ (r + 1) := by
        have := Nat.two_pow_pos r; rw [pow_succ]; omega
      rw [pow_succ]
      omega

@[simp] theorem count_oneHotBracket_toff (v : Var) :
    ∀ {r : ℕ} (rLo : QRegister (r + 1) n) (rOh : QRegister (2 ^ (r + 1)) n)
      (hdisj : rLo.DisjointWires rOh) (body : DynamicCircuit Var n),
      (oneHotBracket v rLo rOh hdisj body).count PrimitiveGate.TOFF =
        body.count PrimitiveGate.TOFF
  | 0, rLo, rOh, hdisj, body => by simp [oneHotBracket]
  | r + 1, rLo, rOh, hdisj, body => by
      simp only [oneHotBracket, count_oneHotBracket_toff, count_oneHotLayer_toff]

/-- Bit assignment with register `rOh` loaded with one-hot indicator of `regNat rLo β`. -/
noncomputable def oneHotAssign {r : ℕ} (rLo : QRegister r n) (rOh : QRegister (2 ^ r) n)
    (β : BitAssignment n) : BitAssignment n :=
  fun q ↦
    if h : ∃ j : Fin (2 ^ r), rOh j = q then
      if (Classical.choose h).val = regNat rLo β then 1 else 0
    else β q

theorem oneHotAssign_apply_oh {r : ℕ} (rLo : QRegister r n) (rOh : QRegister (2 ^ r) n)
    (β : BitAssignment n) (j : Fin (2 ^ r)) :
    oneHotAssign rLo rOh β (rOh j) = if j.val = regNat rLo β then 1 else 0 := by
  have h : ∃ i : Fin (2 ^ r), rOh i = rOh j := ⟨j, rfl⟩
  simp only [oneHotAssign, dite_eq_left h]
  rw [rOh.wires.injective (Classical.choose_spec h)]

theorem oneHotAssign_apply_outside {r : ℕ} (rLo : QRegister r n) (rOh : QRegister (2 ^ r) n)
    (β : BitAssignment n) (q : Wire n) (hq : q ∉ rOh.image) :
    oneHotAssign rLo rOh β q = β q := by
  have hn : ¬ ∃ i : Fin (2 ^ r), rOh i = q := fun h ↦ hq (by rw [QRegister.mem_image]; exact h)
  simp only [oneHotAssign, dite_eq_right hn]

theorem cleanSim_oneHotBracket_diag [DecidableEq Var] (v : Var) :
    ∀ {r m : ℕ} (rLo : QRegister (r + 1) n) (rOh : QRegister (2 ^ (r + 1)) n)
      (rRest : QRegister m n)
      (hdisj : rLo.DisjointWires rOh) (hoh_rest : rOh.DisjointWires rRest)
      (_hlo_rest : rLo.DisjointWires rRest)
      (φ : BitAssignment n → ℂ) (hφ : ∀ β, star (φ β) * φ β = 1)
      (body : DynamicCircuit Var n)
      (_hbody : CleanSim v rRest (diagPhaseUnitary φ hφ) body),
      CleanSim v (rOh.concat rRest hoh_rest)
        (diagPhaseUnitary (fun β ↦ φ (oneHotAssign rLo rOh β)) (fun _β ↦ hφ _))
        (oneHotBracket v rLo rOh hdisj body)
  | 0, m, rLo, rOh, rRest, hdisj, hoh_rest, hlo_rest, φ, hφ, body, hbody => by
      unfold oneHotBracket
      have hne01 : rOh 1 ≠ rOh 0 :=
        fun h ↦ absurd (congrArg Fin.val (rOh.wires.injective h)) (by decide)
      let prep : Circuit n :=
        Circuit.X (rOh 0) ;;ᶜ Circuit.CNOT (rLo 0) (rOh 1) (hdisj.ne 0 1) ;;ᶜ
        Circuit.CNOT (rOh 1) (rOh 0) hne01
      let unprep : Circuit n :=
        Circuit.CNOT (rOh 1) (rOh 0) hne01 ;;ᶜ Circuit.CNOT (rLo 0) (rOh 1) (hdisj.ne 0 1) ;;ᶜ
        Circuit.X (rOh 0)
      have hprep_disj : Disjoint prep.support rRest.image := by
        rw [Finset.disjoint_left]; intro q hq hm
        simp only [prep, Circuit.support_seq, Circuit.support_single, Circuit.support_cnot,
          Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq
        rcases hq with rfl | (rfl | rfl) | (rfl | rfl)
        · exact hoh_rest.apply_not_mem_right 0 hm
        · exact hlo_rest.apply_not_mem_right 0 hm
        · exact hoh_rest.apply_not_mem_right 1 hm
        · exact hoh_rest.apply_not_mem_right 1 hm
        · exact hoh_rest.apply_not_mem_right 0 hm
      have hunprep_disj : Disjoint unprep.support rRest.image := by
        rw [Finset.disjoint_left]; intro q hq hm
        simp only [unprep, Circuit.support_seq, Circuit.support_single, Circuit.support_cnot,
          Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq
        rcases hq with (rfl | rfl) | (rfl | rfl) | rfl
        · exact hoh_rest.apply_not_mem_right 1 hm
        · exact hoh_rest.apply_not_mem_right 0 hm
        · exact hlo_rest.apply_not_mem_right 0 hm
        · exact hoh_rest.apply_not_mem_right 1 hm
        · exact hoh_rest.apply_not_mem_right 0 hm
      have hp := CleanSim.of_circuit_disjoint v rRest prep hprep_disj
      have hu := CleanSim.of_circuit_disjoint v rRest unprep hunprep_disj
      have hseq := hp.seq (hbody.seq hu)
      have hsub : rRest.image ⊆ (rOh.concat rRest hoh_rest).image := by
        intro q hq; rw [QRegister.mem_image] at hq ⊢; obtain ⟨j, rfl⟩ := hq
        exact ⟨Fin.natAdd 2 j, QRegister.concat_apply_right rOh rRest hoh_rest j⟩
      have hU_comm : ((unprep.eval * diagPhaseUnitary φ hφ) * prep.eval).1 *
          (rOh.concat rRest hoh_rest).basisOutcomeProjector 0 =
          (rOh.concat rRest hoh_rest).basisOutcomeProjector 0 *
            ((unprep.eval * diagPhaseUnitary φ hφ) * prep.eval).1 := by
        apply comm_projector_of_ket; intro β
        have hact : ((unprep.eval * diagPhaseUnitary φ hφ) * prep.eval).1 *ᵥ ket β =
            φ (Function.update (Function.update (Function.update β (rOh 0) (β (rOh 0) + 1)) (rOh 1)
                (β (rOh 1) + β (rLo 0))) (rOh 0) (β (rOh 0) + 1 + (β (rOh 1) + β (rLo 0)))) •
              ket β := by
          simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, prep, unprep, eval_seq_mulVec,
            ket_X, ket_CNOT, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul,
            Function.update_self, Function.update_of_ne hne01, Function.update_of_ne hne01.symm,
            Function.update_of_ne (hdisj.ne 0 0), Function.update_of_ne (hdisj.ne 0 1)]
          congr 1; apply congrArg ket; funext q
          by_cases h0 : q = rOh 0
          · rw [h0]; simp only [Function.update_self]
            calc β (rOh 0) + 1 + (β (rOh 1) + β (rLo 0)) + (β (rOh 1) + β (rLo 0)) + 1
                = β (rOh 0) + (1 + 1) + ((β (rOh 1) + β (rLo 0)) + (β (rOh 1) + β (rLo 0))) :=
                  by ring
              _ = β (rOh 0) := by simp [CharTwo.add_self_eq_zero]
          · by_cases h1 : q = rOh 1
            · rw [h1]
              simp only [Function.update_of_ne hne01, Function.update_self,
                add_assoc, CharTwo.add_self_eq_zero, add_zero]
            · simp [Function.update_of_ne h0, Function.update_of_ne h1]
        rw [hact, Matrix.mulVec_smul, ket_reg_projector_zero]
        by_cases h0 : ∀ i, β ((rOh.concat rRest hoh_rest) i) = 0 <;> simp [h0]
      have hseq_all := hseq.expand_anc hsub hU_comm
      apply hseq_all.congr (diagPhaseUnitary_comm_projector _ _ _)
      apply matrix_ext_ket; intro β
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases hall : ∀ i, β ((rOh.concat rRest hoh_rest) i) = 0
      · rw [ite_eq_left hall]
        have ho0 : β (rOh 0) = 0 := by simpa using hall (Fin.castAdd m 0)
        have ho1 : β (rOh 1) = 0 := by simpa using hall (Fin.castAdd m 1)
        simp only [prep, unprep, eval_seq_mulVec, ket_X, ket_CNOT, diagPhaseUnitary_mulVec_ket,
          Matrix.mulVec_smul, Function.update_self, Function.update_of_ne hne01,
          Function.update_of_ne hne01.symm, Function.update_of_ne (hdisj.ne 0 0),
          Function.update_of_ne (hdisj.ne 0 1), ho0, ho1, zero_add]
        have hassign : Function.update (Function.update (Function.update β (rOh 0) 1) (rOh 1)
            (β (rLo 0))) (rOh 0) (1 + β (rLo 0)) = oneHotAssign rLo rOh β := by
          funext q
          have hreg : regNat rLo β = (β (rLo 0)).val := by
            rw [regNat_succ, regNat_zero_width]; simp
          by_cases h0 : q = rOh 0
          · rw [h0, Function.update_self, oneHotAssign_apply_oh, hreg]
            rcases bit_cases (β (rLo 0)) with hb | hb <;> simp [hb, one_add_one_zmod2, ZMod.val_one]
          · by_cases h1 : q = rOh 1
            · rw [h1, Function.update_of_ne hne01, Function.update_self, oneHotAssign_apply_oh,
                hreg]
              rcases bit_cases (β (rLo 0)) with hb | hb <;> simp [hb, ZMod.val_one]
            · have hnot : q ∉ rOh.image := by
                rw [QRegister.mem_image]; rintro ⟨j, rfl⟩; fin_cases j
                · exact h0 rfl
                · exact h1 rfl
              rw [Function.update_of_ne h0, Function.update_of_ne h1, Function.update_of_ne h0,
                oneHotAssign_apply_outside _ _ _ _ hnot]
        congr 1
        · exact congrArg φ hassign
        · apply congrArg ket; funext q
          by_cases h0 : q = rOh 0
          · rw [h0]; simp only [Function.update_self, ho0]
            calc 1 + β (rLo 0) + β (rLo 0) + 1 = (1 + 1) + (β (rLo 0) + β (rLo 0)) := by ring
              _ = 0 := by simp [CharTwo.add_self_eq_zero]
          · by_cases h1 : q = rOh 1
            · rw [h1]
              simp only [Function.update_of_ne hne01, Function.update_self, ho1,
                CharTwo.add_self_eq_zero]
            · simp [Function.update_of_ne h0, Function.update_of_ne h1]
      · rw [ite_eq_right hall]; simp [Matrix.mulVec_zero]
  | r + 1, m, rLo, rOh, rRest, hdisj, hoh_rest, hlo_rest, φ, hφ, body, hbody => by
      unfold oneHotBracket
      have hpow : 2 ^ (r + 2) = 2 ^ (r + 1) + 2 ^ (r + 1) := by rw [pow_succ, mul_two]
      let rOh2 := regCast hpow rOh
      let rOhLo := regTake rOh2
      let rOhHi := regDrop rOh2
      have hdisj_init : (regInit rLo).DisjointWires rOhLo := by
        rw [QRegister.disjoint_iff]; intro i j
        exact hdisj.ne i.castSucc (Fin.cast hpow.symm (Fin.castAdd (2 ^ (r + 1)) j))
      have hxlo : rLo (Fin.last (r + 1)) ∉ rOhLo.image := fun hm ↦ by
        rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
        exact hdisj.ne (Fin.last (r + 1)) (Fin.cast hpow.symm (Fin.castAdd (2 ^ (r + 1)) j)) hj.symm
      have hxhi : rLo (Fin.last (r + 1)) ∉ rOhHi.image := fun hm ↦ by
        rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
        exact hdisj.ne (Fin.last (r + 1)) (Fin.cast hpow.symm (Fin.natAdd (2 ^ (r + 1)) j)) hj.symm
      have hlh : rOhLo.DisjointWires rOhHi := regTake_disjoint_regDrop rOh2
      have hhi_rest : rOhHi.DisjointWires rRest := by
        rw [QRegister.disjoint_iff]; intro i j
        exact hoh_rest.ne (Fin.cast hpow.symm (Fin.natAdd (2 ^ (r + 1)) i)) j
      have hlo_rest_sub : rOhLo.DisjointWires rRest := by
        rw [QRegister.disjoint_iff]; intro i j
        exact hoh_rest.ne (Fin.cast hpow.symm (Fin.castAdd (2 ^ (r + 1)) i)) j
      have hx_rest : rLo (Fin.last (r + 1)) ∉ rRest.image :=
        hlo_rest.apply_not_mem_right (Fin.last (r + 1))
      have hlayer := cleanSim_oneHotLayer_diag v (rLo (Fin.last (r + 1))) rOhLo rOhHi rRest
        hxlo hxhi hlh hhi_rest hx_rest hlo_rest_sub φ hφ body hbody
      have hohlo_disj_mid : rOhLo.DisjointWires (rOhHi.concat rRest hhi_rest) := by
        rw [QRegister.disjoint_iff]; intro i j; refine Fin.addCases ?_ ?_ j
        · intro j'; rw [QRegister.concat_apply_left]; exact hlh.ne i j'
        · intro j'; rw [QRegister.concat_apply_right]; exact hlo_rest_sub.ne i j'
      have hinit_disj_mid : (regInit rLo).DisjointWires (rOhHi.concat rRest hhi_rest) := by
        rw [QRegister.disjoint_iff]; intro i j; refine Fin.addCases ?_ ?_ j
        · intro j'; rw [QRegister.concat_apply_left]
          exact hdisj.ne i.castSucc (Fin.cast hpow.symm (Fin.natAdd (2 ^ (r + 1)) j'))
        · intro j'; rw [QRegister.concat_apply_right]; exact hlo_rest.ne i.castSucc j'
      have hrec := cleanSim_oneHotBracket_diag v (regInit rLo) rOhLo (rOhHi.concat rRest hhi_rest)
        hdisj_init hohlo_disj_mid hinit_disj_mid
        (fun β ↦ φ (oneHotSplitFn (rLo (Fin.last (r + 1))) rOhLo rOhHi β))
        (fun β ↦ hφ _) _ hlayer
      have himg_eq : (rOhLo.concat (rOhHi.concat rRest hhi_rest) hohlo_disj_mid).image =
          (rOh.concat rRest hoh_rest).image := by
        ext q; simp only [QRegister.mem_image]; constructor
        · rintro ⟨i, rfl⟩; refine Fin.addCases ?_ ?_ i
          · intro j;
            exact ⟨Fin.castAdd m (Fin.cast hpow.symm (Fin.castAdd _ j)), by simp [rOhLo, rOh2]⟩
          · intro j; refine Fin.addCases ?_ ?_ j
            · intro j';
              exact ⟨Fin.castAdd m (Fin.cast hpow.symm (Fin.natAdd _ j')), by simp [rOhHi, rOh2]⟩
            · intro j'; exact ⟨Fin.natAdd (2 ^ (r + 2)) j', by simp⟩
        · rintro ⟨i, rfl⟩; refine Fin.addCases ?_ ?_ i
          · intro j
            by_cases hlt : j.val < 2 ^ (r + 1)
            · refine ⟨Fin.castAdd _ ⟨j.val, hlt⟩, ?_⟩
              simp only [QRegister.concat_apply_left, rOhLo, regTake_apply, rOh2, regCast_apply]
              congr 1
            · refine ⟨Fin.natAdd _ (Fin.castAdd m ⟨j.val - 2 ^ (r + 1), by have := j.isLt; omega⟩),
                ?_⟩
              simp only [QRegister.concat_apply_right, QRegister.concat_apply_left,
                rOhHi, regDrop_apply, rOh2, regCast_apply]
              congr 1; apply Fin.ext; simp only [Fin.val_cast, Fin.val_natAdd]; omega
          · intro j; exact ⟨Fin.natAdd _ (Fin.natAdd _ j), by simp⟩
      have hrec_anc : CleanSim v (rOh.concat rRest hoh_rest) _ _ :=
        hrec.expand_anc (by rw [himg_eq]) (diagPhaseUnitary_comm_projector _ _ _)
      apply hrec_anc.congr (diagPhaseUnitary_comm_projector _ _ _)
      apply matrix_ext_ket; intro β
      rw [← Matrix.mulVec_mulVec, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases hall : ∀ i, β ((rOh.concat rRest hoh_rest) i) = 0
      · rw [ite_eq_left hall, diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket]
        congr 2; funext q
        have hhi_zero : ∀ j : Fin (2 ^ (r + 1)), β (rOhHi j) = 0 := fun j ↦ by
          simpa [rOhHi, rOh2] using hall (Fin.castAdd m (Fin.cast hpow.symm (Fin.natAdd _ j)))
        have hx_eq : oneHotAssign (regInit rLo) rOhLo β (rLo (Fin.last (r + 1))) =
            β (rLo (Fin.last (r + 1))) :=
          oneHotAssign_apply_outside _ _ _ _ hxlo
        have hreg := regNat_init rLo β
        have hinit_lt := regNat_lt (regInit rLo) β
        by_cases hq_oh : q ∈ rOh.image
        · rw [QRegister.mem_image] at hq_oh; obtain ⟨j, rfl⟩ := hq_oh
          rw [oneHotAssign_apply_oh]
          by_cases hlt : j.val < 2 ^ (r + 1)
          · let j' : Fin (2 ^ (r + 1)) := ⟨j.val, hlt⟩
            have hj_eq : rOh j = rOhLo j' := by
              change rOh j = rOh (Fin.cast hpow.symm (Fin.castAdd (2 ^ (r + 1)) j'))
              congr 1
            rw [hj_eq, oneHotSplitFn_apply_lo, hx_eq, oneHotAssign_apply_oh]
            rcases bit_cases (β (rLo (Fin.last (r + 1)))) with hx | hx
            · rw [hx] at hreg ⊢
              simp only [ZMod.val_zero, zero_mul, add_zero] at hreg
              simp [hreg, j']
            · rw [hx] at hreg ⊢
              simp only [ZMod.val_one, one_mul] at hreg
              have hne : j.val ≠ regNat rLo β := by omega
              simp [hne]
          · let j' : Fin (2 ^ (r + 1)) := ⟨j.val - 2 ^ (r + 1), by have := j.isLt; omega⟩
            have hj_eq : rOh j = rOhHi j' := by
              change rOh j = rOh (Fin.cast hpow.symm (Fin.natAdd (2 ^ (r + 1)) j'))
              congr 1; apply Fin.ext; simp only [Fin.val_cast, Fin.val_natAdd, j']; omega
            have hhi_not_lo : rOhHi j' ∉ rOhLo.image := hlh.apply_not_mem_left j'
            rw [hj_eq, oneHotSplitFn_apply_hi _ _ _ hlh, hx_eq,
              oneHotAssign_apply_outside _ _ _ _ hhi_not_lo, hhi_zero j', zero_add,
              oneHotAssign_apply_oh]
            rcases bit_cases (β (rLo (Fin.last (r + 1)))) with hx | hx
            · rw [hx] at hreg ⊢
              simp only [ZMod.val_zero, zero_mul, add_zero] at hreg
              have hne : j.val ≠ regNat rLo β := by omega
              simp [hne]
            · rw [hx] at hreg ⊢
              simp only [ZMod.val_one, one_mul] at hreg
              have hiff : j.val - 2 ^ (r + 1) = regNat (regInit rLo) β ↔ j.val = regNat rLo β := by
                omega
              simp [j', hiff]
        · have hn1 : q ∉ rOhLo.image := fun hm ↦ by
            rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
            exact hq_oh (by
              rw [← hj, QRegister.mem_image]; exact ⟨Fin.cast hpow.symm (Fin.castAdd _ j), rfl⟩)
          have hn2 : q ∉ rOhHi.image := fun hm ↦ by
            rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
            exact hq_oh (by
              rw [← hj, QRegister.mem_image]; exact ⟨Fin.cast hpow.symm (Fin.natAdd _ j), rfl⟩)
          rw [oneHotSplitFn_apply_outside _ _ _ _ _ hn1 hn2,
            oneHotAssign_apply_outside _ _ _ _ hn1,
            oneHotAssign_apply_outside _ _ _ _ hq_oh]
      · simp [hall, Matrix.mulVec_zero]

/-- `1`-bit `SelectSwap` phase oracle (`phaseOracleSelectSwap`):
Applies diagonal phase `(-1)^(if regNat rAddr β < K then phaseBit (regNat rAddr β) else 0)`
by decoding `rLo = regTake rAddr` (`r + 1` bits) into one-hot `rOh` (`2^(r+1)` qubits, `0`-`T`
uncompute)
and running `unaryIter` (`czWordCirc` leaves) over `rHi = regDrop rAddr` (`dHi` bits, `bound =
K_hi`).
Total `T` count: `≤ 4 * (2^(r+1) - 2) + 4 * (K_hi - 1 + dHi)`, `0` `TOFF` gates! -/
def phaseOracleSelectSwap (v : Var) {r dHi : ℕ}
    (ctrl : Wire n) (rAddr : QRegister ((r + 1) + dHi) n)
    (rOh : QRegister (2 ^ (r + 1)) n) (rAncs : QRegister dHi n)
    (hca : ctrl ∉ rAddr.image) (_hcoh : ctrl ∉ rOh.image) (hcanc : ctrl ∉ rAncs.image)
    (haoh : rAddr.DisjointWires rOh) (haanc : rAddr.DisjointWires rAncs)
    (_hohanc : rOh.DisjointWires rAncs)
    (K : ℕ) (phaseBit : ℕ → ZMod 2) : DynamicCircuit Var n :=
  let rLo := regTake rAddr
  let rHi := regDrop rAddr
  let ku := 2 ^ (r + 1)
  let K_hi := (K + ku - 1) / ku
  have hlo_oh : rLo.DisjointWires rOh := by
    rw [QRegister.disjoint_iff]; intro i j; exact haoh.ne (Fin.castAdd dHi i) j
  have hc_hi : ctrl ∉ rHi.image := fun hm ↦ by
    rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
    exact hca (by rw [← hj, QRegister.mem_image]; exact ⟨Fin.natAdd (r + 1) j, rfl⟩)
  have hhi_anc : rHi.DisjointWires rAncs := by
    rw [QRegister.disjoint_iff]; intro i j; exact haanc.ne (Fin.natAdd (r + 1) i) j
  let leafCirc : ℕ → Wire n → Circuit n := fun hi w ↦
    if hw : w ∉ rOh.image then
      czWordCirc w rOh hw (fun j ↦
        if hi * ku + j.val < K then phaseBit (hi * ku + j.val) else 0)
    else .identity
  oneHotBracket v rLo rOh hlo_oh
    (unaryIter v ctrl rHi rAncs hc_hi hcanc hhi_anc K_hi 0 (fun hi w ↦ .circuit (leafCirc hi w)))

theorem count_phaseOracleSelectSwap_t_le (v : Var) {r dHi : ℕ}
    (ctrl : Wire n) (rAddr : QRegister ((r + 1) + dHi) n)
    (rOh : QRegister (2 ^ (r + 1)) n) (rAncs : QRegister dHi n)
    (h1 h2 h3 h4 h5 h6) (K : ℕ) (phaseBit : ℕ → ZMod 2) :
    (phaseOracleSelectSwap v ctrl rAddr rOh rAncs h1 h2 h3 h4 h5 h6 K phaseBit).count
      PrimitiveGate.T ≤
      4 * (2 ^ (r + 1) - 2) + 4 * ((K + 2 ^ (r + 1) - 1) / 2 ^ (r + 1) - 1 + dHi) := by
  unfold phaseOracleSelectSwap
  rw [count_oneHotBracket_t]
  have hc_hi : ctrl ∉ (regDrop rAddr).image := fun hm ↦ by
    rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
    exact h1 (by rw [← hj, QRegister.mem_image]; exact ⟨Fin.natAdd (r + 1) j, rfl⟩)
  have hhi_anc : (regDrop rAddr).DisjointWires rAncs := by
    rw [QRegister.disjoint_iff]; intro i j; exact h5.ne (Fin.natAdd (r + 1) i) j
  have hu := count_unaryIter_t_le v ctrl (regDrop rAddr) rAncs hc_hi h3 hhi_anc
    ((K + 2 ^ (r + 1) - 1) / 2 ^ (r + 1)) 0
    (fun hi w ↦ .circuit (if hw : w ∉ rOh.image then
      czWordCirc w rOh hw (fun j ↦
        if hi * 2 ^ (r + 1) + j.val < K then phaseBit (hi * 2 ^ (r + 1) + j.val) else 0)
      else .identity))
    (fun x w ↦ by dsimp only [DynamicCircuit.count]; split_ifs <;> simp)
  exact Nat.add_le_add_left hu _

theorem count_phaseOracleSelectSwap_toff (v : Var) {r dHi : ℕ}
    (ctrl : Wire n) (rAddr : QRegister ((r + 1) + dHi) n)
    (rOh : QRegister (2 ^ (r + 1)) n) (rAncs : QRegister dHi n)
    (h1 h2 h3 h4 h5 h6) (K : ℕ) (phaseBit : ℕ → ZMod 2) :
    (phaseOracleSelectSwap v ctrl rAddr rOh rAncs h1 h2 h3 h4 h5 h6 K phaseBit).count
        PrimitiveGate.TOFF = 0 := by
  unfold phaseOracleSelectSwap
  rw [count_oneHotBracket_toff]
  have hc_hi : ctrl ∉ (regDrop rAddr).image := fun hm ↦ by
    rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
    exact h1 (by rw [← hj, QRegister.mem_image]; exact ⟨Fin.natAdd (r + 1) j, rfl⟩)
  have hhi_anc : (regDrop rAddr).DisjointWires rAncs := by
    rw [QRegister.disjoint_iff]; intro i j; exact h5.ne (Fin.natAdd (r + 1) i) j
  exact count_unaryIter_toff v ctrl (regDrop rAddr) rAncs hc_hi h3 hhi_anc
    ((K + 2 ^ (r + 1) - 1) / 2 ^ (r + 1)) 0
    (fun hi w ↦ .circuit (if hw : w ∉ rOh.image then
      czWordCirc w rOh hw (fun j ↦
        if hi * 2 ^ (r + 1) + j.val < K then phaseBit (hi * 2 ^ (r + 1) + j.val) else 0)
      else .identity))
    (fun x w ↦ by dsimp only [DynamicCircuit.count]; split_ifs <;> simp)

theorem cleanSim_phaseOracleSelectSwap [DecidableEq Var] (v : Var) {r dHi : ℕ}
    (ctrl : Wire n) (rAddr : QRegister ((r + 1) + dHi) n)
    (rOh : QRegister (2 ^ (r + 1)) n) (rAncs : QRegister dHi n)
    (hca : ctrl ∉ rAddr.image) (hcoh : ctrl ∉ rOh.image) (hcanc : ctrl ∉ rAncs.image)
    (haoh : rAddr.DisjointWires rOh) (haanc : rAddr.DisjointWires rAncs)
    (hohanc : rOh.DisjointWires rAncs)
    (K : ℕ) (phaseBit : ℕ → ZMod 2) :
    CleanSim v (rOh.concat rAncs hohanc)
      (diagPhaseUnitary
        (fun β ↦ if β ctrl = 1 ∧ regNat rAddr β < K then bitSign (phaseBit (regNat rAddr β)) else 1)
        (fun β ↦ by
          split_ifs
          · rcases bit_cases (phaseBit (regNat rAddr β)) with h | h <;> simp [h, bitSign]
          · simp))
      (phaseOracleSelectSwap v ctrl rAddr rOh rAncs hca hcoh hcanc haoh haanc hohanc K phaseBit) :=
        by
  unfold phaseOracleSelectSwap
  dsimp only
  let rLo := regTake rAddr
  let rHi := regDrop rAddr
  let ku := 2 ^ (r + 1)
  let K_hi := (K + ku - 1) / ku
  have hlo_oh : rLo.DisjointWires rOh := by
    rw [QRegister.disjoint_iff]; intro i j; exact haoh.ne (Fin.castAdd dHi i) j
  have hlo_anc : rLo.DisjointWires rAncs := by
    rw [QRegister.disjoint_iff]; intro i j; exact haanc.ne (Fin.castAdd dHi i) j
  have hc_hi : ctrl ∉ rHi.image := fun hm ↦ by
    rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm
    exact hca (by rw [← hj, QRegister.mem_image]; exact ⟨Fin.natAdd (r + 1) j, rfl⟩)
  have hhi_anc : rHi.DisjointWires rAncs := by
    rw [QRegister.disjoint_iff]; intro i j; exact haanc.ne (Fin.natAdd (r + 1) i) j
  let leafCirc : ℕ → Wire n → Circuit n := fun hi w ↦
    if hw : w ∉ rOh.image then
      czWordCirc w rOh hw (fun j ↦ if hi * ku + j.val < K then phaseBit (hi * ku + j.val) else 0)
    else .identity
  let φ_leaf : ℕ → BitAssignment n → ℂ := fun hi β ↦
    bitSign (∑ j : Fin ku,
      (if hi * ku + j.val < K then phaseBit (hi * ku + j.val) else 0) * β (rOh j))
  have hφ_norm : ∀ hi β, star (φ_leaf hi β) * φ_leaf hi β = 1 := fun hi β ↦ by
    dsimp only [φ_leaf]
    rcases bit_cases (∑ j : Fin ku,
      (if hi * ku + j.val < K then phaseBit (hi * ku + j.val) else 0) * β (rOh j)) with h | h
    · rw [h]; simp [bitSign]
    · rw [h]; simp [bitSign]
  have hunary := cleanSim_unaryIter_monomial v ctrl rHi rAncs hc_hi hcanc hhi_anc K_hi 0 leafCirc
    (fun _ β ↦ β) (fun _ _ ↦ rfl) φ_leaf hφ_norm
    (fun _ _ ↦ rfl) (fun _ _ _ ↦ rfl) (fun _ _ _ ↦ rfl) (fun _ _ ↦ rfl)
    (fun hi β b ↦ by
      dsimp only [φ_leaf]; congr 2; funext j
      rw [Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rOh ctrl hcoh j).symm])
    (fun hi β i b ↦ by
      dsimp only [φ_leaf]; congr 2; funext j
      rw [show rHi i = rAddr (Fin.natAdd (r + 1) i) from rfl,
        Function.update_of_ne (haoh.ne (Fin.natAdd (r + 1) i) j).symm])
    (fun hi β i b ↦ by
      dsimp only [φ_leaf]; congr 2; funext j
      rw [Function.update_of_ne (hohanc.ne j i)])
    (fun _ _ _ _ hq ↦ Function.update_of_ne hq _ _)
    (fun _ _ _ _ _ hq ↦ Function.update_of_ne hq _ _)
    (fun _ _ _ _ _ hq ↦ Function.update_of_ne hq _ _)
    (fun hi w β hw ↦ by
      have hw_not : w ∉ rOh.image := by
        rcases hw with rfl | hm
        · exact hcoh
        · rw [QRegister.mem_image] at hm; obtain ⟨i, rfl⟩ := hm
          exact hohanc.apply_not_mem_left i
      dsimp only [leafCirc, φ_leaf]
      rw [dite_eq_left hw_not, ket_czWordCirc])
  have hunary_diag : unaryTableUnitary ctrl rHi K_hi 0 (fun _ β ↦ β)
      (fun _ _ ↦ rfl) (fun _ _ ↦ rfl) (fun _ _ _ ↦ rfl) φ_leaf hφ_norm =
      diagPhaseUnitary (unaryTablePhase ctrl rHi K_hi 0 φ_leaf)
        (unaryTablePhase_norm ctrl rHi K_hi 0 φ_leaf hφ_norm) := by
    apply unitary_ext_ket; intro β
    rw [unaryTableUnitary, monomialUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket]
    have hid : unaryTableFn ctrl rHi K_hi 0 (fun _ γ ↦ γ) β = β := by
      unfold unaryTableFn; split_ifs <;> rfl
    rw [hid]
  rw [hunary_diag] at hunary
  have hbr := cleanSim_oneHotBracket_diag v rLo rOh rAncs hlo_oh hohanc hlo_anc
    (unaryTablePhase ctrl rHi K_hi 0 φ_leaf) (unaryTablePhase_norm ctrl rHi K_hi 0 φ_leaf hφ_norm)
    _ hunary
  apply hbr.congr (diagPhaseUnitary_comm_projector _ _ _)
  apply matrix_ext_ket; intro β
  rw [← Matrix.mulVec_mulVec, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
  by_cases hall : ∀ i, β ((rOh.concat rAncs hohanc) i) = 0
  · rw [ite_eq_left hall, diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket]
    congr 1
    have hsplit : regNat rAddr β = regNat rLo β + ku * regNat rHi β := regNat_split rAddr β
    have hlo_lt : regNat rLo β < ku := regNat_lt rLo β
    have hctrl_eq : oneHotAssign rLo rOh β ctrl = β ctrl :=
      oneHotAssign_apply_outside rLo rOh β ctrl hcoh
    have hhi_eq : regNat rHi (oneHotAssign rLo rOh β) = regNat rHi β := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits dHi).symm; funext i
      exact oneHotAssign_apply_outside rLo rOh β (rHi i) (haoh.apply_not_mem_right (Fin.natAdd (r +
        1) i))
    unfold unaryTablePhase
    rw [hctrl_eq, hhi_eq]
    by_cases hc : β ctrl = 1
    · by_cases hK : regNat rAddr β < K
      · have hhi_lt : regNat rHi β < K_hi := by
          have hpos : 0 < ku := Nat.two_pow_pos (r + 1)
          have h1 : regNat rHi β * ku < K := by nlinarith
          have h2 : (regNat rHi β + 1) * ku ≤ K + ku - 1 := by rw [add_mul, one_mul]; omega
          have h3 : regNat rHi β + 1 ≤ (K + ku - 1) / ku :=
            (Nat.le_div_iff_mul_le hpos).mpr h2
          omega
        rw [ite_eq_left ⟨hc, hhi_lt⟩, ite_eq_left ⟨hc, hK⟩]
        dsimp only [φ_leaf]
        have hsum : (∑ j : Fin ku, (if (0 + regNat rHi β) * ku + j.val < K then
              phaseBit ((0 + regNat rHi β) * ku + j.val) else 0) *
              oneHotAssign rLo rOh β (rOh j)) = phaseBit (regNat rAddr β) := by
          let j0 : Fin ku := ⟨regNat rLo β, hlo_lt⟩
          rw [Finset.sum_eq_single j0]
          · rw [oneHotAssign_apply_oh, ite_eq_left rfl, mul_one, zero_add]
            have hidx : regNat rHi β * ku + j0.val = regNat rAddr β := by
              simp only [j0]; linarith
            rw [hidx, ite_eq_left hK]
          · intro j _ hne
            have hnv : j.val ≠ regNat rLo β := fun heq ↦ hne (Fin.ext heq)
            rw [oneHotAssign_apply_oh, ite_eq_right hnv, mul_zero]
          · intro hmem; exact absurd (Finset.mem_univ j0) hmem
        rw [hsum]
      · by_cases hhi_lt : regNat rHi β < K_hi
        · rw [ite_eq_left ⟨hc, hhi_lt⟩, ite_eq_right (fun h ↦ hK h.2)]
          dsimp only [φ_leaf]
          have hsum : (∑ j : Fin ku, (if (0 + regNat rHi β) * ku + j.val < K then
                phaseBit ((0 + regNat rHi β) * ku + j.val) else 0) *
                oneHotAssign rLo rOh β (rOh j)) = 0 := by
            let j0 : Fin ku := ⟨regNat rLo β, hlo_lt⟩
            rw [Finset.sum_eq_single j0]
            · rw [oneHotAssign_apply_oh, ite_eq_left rfl, mul_one, zero_add]
              have hidx : regNat rHi β * ku + j0.val = regNat rAddr β := by
                simp only [j0]; linarith
              rw [hidx, ite_eq_right hK]
            · intro j _ hne
              have hnv : j.val ≠ regNat rLo β := fun heq ↦ hne (Fin.ext heq)
              rw [oneHotAssign_apply_oh, ite_eq_right hnv, mul_zero]
            · intro hmem; exact absurd (Finset.mem_univ j0) hmem
          rw [hsum]; rfl
        · rw [ite_eq_right (fun h ↦ hhi_lt h.2), ite_eq_right (fun h ↦ hK h.2)]
    · rw [ite_eq_right (fun h ↦ hc h.1), ite_eq_right (fun h ↦ hc h.1)]
  · simp [hall]

end OneHotAndPhaseOracle

/-! ## Section 4: `SelectSwap` `CSWAP` Tree (`cswapSelectTree`) -/

section SelectSwapTree

variable {Var : Type} {n : ℕ}

/-- Recursive `CSWAP` selection tree over `2^r` registers of width `w`:
given `rLo : QRegister r n`, `slots : Fin (2^r) → QRegister w n` (pairwise disjoint, disjoint
from `rLo` and `anc`), swaps slot `regNat rLo β` into `slots 0` using `4 * (2^r - 1) * w` `T` gates
and `0` `TOFF` gates! -/
def cswapSelectTree (v : Var) {w : ℕ} :
    ∀ {r : ℕ} (rLo : QRegister r n) (slots : Fin (2 ^ r) → QRegister w n) (anc : Wire n)
      (_hlo_anc : anc ∉ rLo.image)
      (_hlo_s : ∀ j, rLo.DisjointWires (slots j))
      (_hs_anc : ∀ j, anc ∉ (slots j).image)
      (_hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂)),
      DynamicCircuit Var n
  | 0, _, _, _, _, _, _, _ => .identity
  | r + 1, rLo, slots, anc, hlo_anc, hlo_s, hs_anc, hs_disj =>
      let slotsEven : Fin (2 ^ r) → QRegister w n := fun j ↦
        slots ⟨2 * j.val, by have := j.isLt; rw [pow_succ]; omega⟩
      let slotsOdd : Fin (2 ^ r) → QRegister w n := fun j ↦
        slots ⟨2 * j.val + 1, by have := j.isLt; rw [pow_succ]; omega⟩
      let rec
        /-- Recursive auxiliary helper. -/
        swapLayer : ∀ (k : ℕ) (_hk : k ≤ 2 ^ r), DynamicCircuit Var n
        | 0, _ => .identity
        | k + 1, hk =>
            let jk : Fin (2 ^ r) := ⟨k, by omega⟩
            .seq
              (cswapReg v (rLo 0) (slotsEven jk) (slotsOdd jk) anc
                ((hlo_s _).apply_not_mem_right 0)
                ((hlo_s _).apply_not_mem_right 0)
                (hs_disj _ _ (by intro h; have := congrArg Fin.val h; dsimp at this; omega))
                (QRegister.ne_apply_of_not_mem_image rLo anc hlo_anc 0).symm
                (hs_anc _) (hs_anc _))
              (swapLayer k (by omega))
      .seq (swapLayer (2 ^ r) le_rfl)
        (cswapSelectTree v (regTail rLo) slotsEven anc
          (fun hm ↦ hlo_anc (regTail_image_subset rLo hm))
          (fun j ↦ by
            rw [QRegister.disjoint_iff]; intro i q
            exact (hlo_s _).ne i.succ q)
          (fun j ↦ hs_anc _)
          (fun j₁ j₂ hne ↦ hs_disj _ _ (by
            intro h; apply hne; apply Fin.ext
            have := congrArg Fin.val h; dsimp at this; omega)))

theorem count_cswapSelectTree_t (v : Var) {w : ℕ} :
    ∀ {r : ℕ} (rLo : QRegister r n) (slots : Fin (2 ^ r) → QRegister w n) (anc : Wire n)
      (h1 h2 h3 h4),
      (cswapSelectTree v rLo slots anc h1 h2 h3 h4).count PrimitiveGate.T =
        4 * (2 ^ r - 1) * w
  | 0, _, _, _, _, _, _, _ => by simp [cswapSelectTree]
  | r + 1, rLo, slots, anc, h1, h2, h3, h4 => by
      unfold cswapSelectTree
      have hlayer : ∀ (k : ℕ) (hk : k ≤ 2 ^ r),
          (cswapSelectTree.swapLayer v r rLo slots anc h1 h2 h3 h4 k hk).count PrimitiveGate.T =
            4 * k * w := by
        intro k hk
        induction k with
        | zero => simp [cswapSelectTree.swapLayer]
        | succ k ih =>
            simp only [cswapSelectTree.swapLayer, DynamicCircuit.count, count_cswapReg_t, ih]
            ring
      simp only [DynamicCircuit.count, hlayer (2 ^ r) le_rfl, count_cswapSelectTree_t]
      have hpos := Nat.two_pow_pos r
      rw [pow_succ]
      zify [hpos, show 1 ≤ 2 ^ r * 2 by omega]
      ring

theorem count_cswapSelectTree_toff (v : Var) {w : ℕ} :
    ∀ {r : ℕ} (rLo : QRegister r n) (slots : Fin (2 ^ r) → QRegister w n) (anc : Wire n)
      (h1 h2 h3 h4),
      (cswapSelectTree v rLo slots anc h1 h2 h3 h4).count PrimitiveGate.TOFF = 0
  | 0, _, _, _, _, _, _, _ => by simp [cswapSelectTree]
  | r + 1, rLo, slots, anc, h1, h2, h3, h4 => by
      unfold cswapSelectTree
      have hlayer : ∀ (k : ℕ) (hk : k ≤ 2 ^ r),
          (cswapSelectTree.swapLayer v r rLo slots anc h1 h2 h3 h4 k hk).count PrimitiveGate.TOFF =
            0 := by
        intro k hk
        induction k with
        | zero => simp [cswapSelectTree.swapLayer]
        | succ k ih => simp [cswapSelectTree.swapLayer, ih]
      simp [hlayer (2 ^ r) le_rfl, count_cswapSelectTree_toff]

/-- Parity swap `(2j) ↔ (2j + 1)` on `Fin (2^(r+1))`. -/
def swapParity (r : ℕ) : Equiv.Perm (Fin (2 ^ (r + 1))) where
  toFun j := ⟨if j.val % 2 = 0 then j.val + 1 else j.val - 1, by
    have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
    have hj := j.isLt
    split_ifs <;> omega⟩
  invFun j := ⟨if j.val % 2 = 0 then j.val + 1 else j.val - 1, by
    have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
    have hj := j.isLt
    split_ifs <;> omega⟩
  left_inv j := by ext; dsimp; split_ifs <;> omega
  right_inv j := by ext; dsimp; split_ifs <;> omega

/-- Lift a permutation on `Fin (2^r)` to the even indices `2j` of `Fin (2^(r+1))`. -/
def liftEven {r : ℕ} (p : Equiv.Perm (Fin (2 ^ r))) : Equiv.Perm (Fin (2 ^ (r + 1))) where
  toFun j :=
    if h : j.val % 2 = 0 then
      ⟨2 * (p ⟨j.val / 2, by
        have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
        have hj := j.isLt; omega⟩).val, by
        have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
        have hj := j.isLt
        have hp := (p ⟨j.val / 2, by omega⟩).isLt; omega⟩
    else j
  invFun j :=
    if h : j.val % 2 = 0 then
      ⟨2 * (p.symm ⟨j.val / 2, by
        have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
        have hj := j.isLt; omega⟩).val, by
        have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
        have hj := j.isLt
        have hp := (p.symm ⟨j.val / 2, by omega⟩).isLt; omega⟩
    else j
  left_inv j := by
    ext; dsimp only
    by_cases h : j.val % 2 = 0
    · have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
      have hj := j.isLt
      simp only [h, ↓reduceDIte]
      have hev : (2 * (p ⟨j.val / 2, by omega⟩).val) % 2 = 0 := by omega
      simp only [hev, ↓reduceDIte]
      have hdiv : (⟨2 * (p ⟨j.val / 2, by omega⟩).val / 2,
          by have := (p ⟨j.val / 2, by omega⟩).isLt; omega⟩ : Fin (2 ^ r)) =
          p ⟨j.val / 2, by omega⟩ := by
        ext; dsimp; omega
      simp only [hdiv, Equiv.symm_apply_apply]; omega
    · simp only [h, ↓reduceDIte]
  right_inv j := by
    ext; dsimp only
    by_cases h : j.val % 2 = 0
    · have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
      have hj := j.isLt
      simp only [h, ↓reduceDIte]
      have hev : (2 * (p.symm ⟨j.val / 2, by omega⟩).val) % 2 = 0 := by omega
      simp only [hev, ↓reduceDIte]
      have hdiv : (⟨2 * (p.symm ⟨j.val / 2, by omega⟩).val / 2,
          by have := (p.symm ⟨j.val / 2, by omega⟩).isLt; omega⟩ : Fin (2 ^ r)) =
          p.symm ⟨j.val / 2, by omega⟩ := by
        ext; dsimp; omega
      simp only [hdiv, Equiv.apply_symm_apply]; omega
    · simp only [h, ↓reduceDIte]

/-- Slot permutation induced by `cswapSelectTree` for selector value `lo`:
slot `j` receives the initial content of slot `treePerm r lo j`. -/
def treePerm : ∀ {r : ℕ}, ℕ → Equiv.Perm (Fin (2 ^ r))
  | 0, _ => Equiv.refl _
  | r + 1, lo =>
      (liftEven (treePerm (r := r) (lo / 2))).trans
        (if lo % 2 = 1 then swapParity r else Equiv.refl _)

theorem treePerm_zero : ∀ {r : ℕ} (lo : ℕ),
    (treePerm (r := r) lo ⟨0, Nat.two_pow_pos r⟩).val = lo % 2 ^ r
  | 0, lo => by simp [treePerm, Nat.mod_one]
  | r + 1, lo => by
      have ih := treePerm_zero (r := r) (lo / 2)
      have hdiv : lo % (2 ^ r * 2) = 2 * ((lo / 2) % 2 ^ r) + lo % 2 := by
        set m := 2 ^ r
        have h1 : 2 * (lo / 2) + lo % 2 = lo := Nat.div_add_mod lo 2
        have h2 : m * (lo / 2 / m) + (lo / 2) % m = lo / 2 := Nat.div_add_mod (lo / 2) m
        have hq : lo / (m * 2) = (lo / 2) / m := by rw [mul_comm, Nat.div_div_eq_div_mul]
        have h3 : m * 2 * (lo / 2 / m) + lo % (m * 2) = lo := by
          rw [← hq]; exact Nat.div_add_mod lo (m * 2)
        have h4 : m * 2 * (lo / 2 / m) + (2 * ((lo / 2) % m) + lo % 2) = lo := by
          calc m * 2 * (lo / 2 / m) + (2 * ((lo / 2) % m) + lo % 2)
              = 2 * (m * (lo / 2 / m) + (lo / 2) % m) + lo % 2 := by ring
            _ = 2 * (lo / 2) + lo % 2 := by rw [h2]
            _ = lo := h1
        omega
      dsimp only [treePerm, Equiv.trans_apply]
      have h0 : liftEven (treePerm (r := r) (lo / 2)) ⟨0, Nat.two_pow_pos (r + 1)⟩ =
          ⟨2 * (treePerm (r := r) (lo / 2) ⟨0, Nat.two_pow_pos r⟩).val,
            by have := (treePerm (r := r) (lo / 2) ⟨0, Nat.two_pow_pos r⟩).isLt
               rw [pow_succ]; omega⟩ := by
        ext; simp [liftEven]
      rw [h0]
      split_ifs with hmod
      · simp only [swapParity, Equiv.coe_fn_mk, Nat.mul_mod_right, ↓reduceIte, ih, pow_succ,
          hdiv, hmod]
      · dsimp only [Equiv.refl_apply]
        have hm0 : lo % 2 = 0 := by omega
        rw [ih, pow_succ, hdiv, hm0, add_zero]

/-- Bit assignment obtained by moving slot `p j`'s bits into slot `j`. -/
noncomputable def slotPermFn {w r : ℕ} (slots : Fin (2 ^ r) → QRegister w n)
    (p : Equiv.Perm (Fin (2 ^ r))) (β : BitAssignment n) (q : Wire n) : ZMod 2 :=
  if h : ∃ j : Fin (2 ^ r), ∃ i : Fin w, slots j i = q then
    let j := Classical.choose h
    let i := Classical.choose (Classical.choose_spec h)
    β (slots (p j) i)
  else β q

theorem slotPermFn_apply_slot {w r : ℕ} (slots : Fin (2 ^ r) → QRegister w n)
    (hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂))
    (p : Equiv.Perm (Fin (2 ^ r))) (β : BitAssignment n) (j : Fin (2 ^ r)) (i : Fin w) :
    slotPermFn slots p β (slots j i) = β (slots (p j) i) := by
  unfold slotPermFn
  have hex : ∃ j' : Fin (2 ^ r), ∃ i' : Fin w, slots j' i' = slots j i := ⟨j, i, rfl⟩
  rw [dite_eq_left hex]
  have hspec := Classical.choose_spec (Classical.choose_spec hex)
  set j' := Classical.choose hex
  set i' := Classical.choose (Classical.choose_spec hex)
  have hj : j' = j := by
    by_contra hne
    exact (hs_disj j' j hne).ne i' i hspec
  change β (slots (p j') i') = β (slots (p j) i)
  have hi : i' = i := (slots j').wires.injective (by rw [hspec, hj])
  rw [hj, hi]

theorem slotPermFn_apply_other {w r : ℕ} (slots : Fin (2 ^ r) → QRegister w n)
    (p : Equiv.Perm (Fin (2 ^ r))) (β : BitAssignment n) (q : Wire n)
    (hq : ∀ j, q ∉ (slots j).image) :
    slotPermFn slots p β q = β q := by
  unfold slotPermFn
  rw [dite_eq_right]
  rintro ⟨j, i, rfl⟩
  exact hq j ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)

theorem slotPermFn_refl {w r : ℕ} (slots : Fin (2 ^ r) → QRegister w n)
    (hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂))
    (β : BitAssignment n) :
    slotPermFn slots (Equiv.refl _) β = β := by
  funext q
  by_cases h : ∃ j : Fin (2 ^ r), ∃ i : Fin w, slots j i = q
  · rcases h with ⟨j, i, rfl⟩
    rw [slotPermFn_apply_slot slots hs_disj]; rfl
  · exact slotPermFn_apply_other slots _ β q (fun j hm ↦ by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; exact h ⟨j, i, hi⟩)

theorem slotPermFn_comp {w r : ℕ} (slots : Fin (2 ^ r) → QRegister w n)
    (hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂))
    (p1 p2 : Equiv.Perm (Fin (2 ^ r))) (β : BitAssignment n) :
    slotPermFn slots p2 (slotPermFn slots p1 β) = slotPermFn slots (p2.trans p1) β := by
  funext q
  by_cases h : ∃ j : Fin (2 ^ r), ∃ i : Fin w, slots j i = q
  · rcases h with ⟨j, i, rfl⟩
    rw [slotPermFn_apply_slot slots hs_disj, slotPermFn_apply_slot slots hs_disj,
      slotPermFn_apply_slot slots hs_disj]; rfl
  · have hq : ∀ j, q ∉ (slots j).image := fun j hm ↦ by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; exact h ⟨j, i, hi⟩
    rw [slotPermFn_apply_other slots _ _ q hq, slotPermFn_apply_other slots _ _ q hq,
      slotPermFn_apply_other slots _ _ q hq]

/-- General permutation unitary from a bijection `e : Equiv.Perm (BitAssignment n)`. -/
noncomputable def permEquivUnitary (e : Equiv.Perm (BitAssignment n)) : Unitary (2 ^ n) :=
  ⟨Matrix.of fun i j ↦ if basisBits n i = e (basisBits n j) then 1 else 0, by
    rw [Matrix.mem_unitaryGroup_iff]
    ext i j
    simp only [Matrix.mul_apply, Matrix.of_apply, Matrix.one_apply]
    let k : Fin (2 ^ n) := (basisBits n).symm (e.symm (basisBits n i))
    rw [Finset.sum_eq_single k]
    · have hk : e (basisBits n k) = basisBits n i := by simp [k]
      simp only [hk.symm, ↓reduceIte, one_mul]
      by_cases hij : i = j
      · subst hij; simp [hk]
      · have hne : basisBits n j ≠ basisBits n i := fun h ↦ hij ((basisBits n).injective h.symm)
        simp [hk, hne, hij]
    · intro x _ hxk
      have hne : basisBits n i ≠ e (basisBits n x) := fun heq ↦ by
        apply hxk
        have : basisBits n x = e.symm (basisBits n i) := by rw [heq, Equiv.symm_apply_apply]
        exact (basisBits n).injective (by simp [k, this])
      simp [hne]
    · intro hm; exact absurd (Finset.mem_univ k) hm⟩

theorem permEquivUnitary_mulVec_ket (e : Equiv.Perm (BitAssignment n)) (β : BitAssignment n) :
    (permEquivUnitary e).1 *ᵥ ket β = ket (e β) := by
  ext i
  simp only [permEquivUnitary, Matrix.mulVec, dotProduct, ket, Matrix.of_apply, Pi.single_apply]
  rw [Finset.sum_eq_single ((basisBits n).symm β)]
  · simp only [Equiv.apply_symm_apply, ↓reduceIte, mul_one]
    by_cases h : i = (basisBits n).symm (e β)
    · subst h; simp
    · have hne : basisBits n i ≠ e β := fun heq ↦ h ((basisBits n).injective (by simp [heq]))
      simp [h, hne]
  · intro x _ hx; simp [hx]
  · intro hm; exact absurd (Finset.mem_univ _) hm

/-- Exact unitary realized by `cswapSelectTree`: moves slot `treePerm r (regNat rLo β) j`
into slot `j` for every `j : Fin (2^r)`. -/
noncomputable def cswapSelectTreeUnitary {w r : ℕ}
    (rLo : QRegister r n) (slots : Fin (2 ^ r) → QRegister w n)
    (hlo_s : ∀ j, rLo.DisjointWires (slots j))
    (hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂)) : Unitary (2 ^ n) :=
  permEquivUnitary
    { toFun := fun β ↦ slotPermFn slots (treePerm (regNat rLo β)) β
      invFun := fun β ↦ slotPermFn slots (treePerm (regNat rLo β)).symm β
      left_inv := fun β ↦ by
        dsimp only
        have hreg : regNat rLo (slotPermFn slots (treePerm (regNat rLo β)) β) = regNat rLo β := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits r).symm; funext i
          exact slotPermFn_apply_other slots _ β (rLo i) (fun j ↦ (hlo_s j).apply_not_mem_right i)
        rw [hreg, slotPermFn_comp slots hs_disj, Equiv.symm_trans_self,
          slotPermFn_refl slots hs_disj]
      right_inv := fun β ↦ by
        dsimp only
        have hreg : regNat rLo (slotPermFn slots (treePerm (regNat rLo β)).symm β) = regNat rLo β :=
          by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits r).symm; funext i
          exact slotPermFn_apply_other slots _ β (rLo i) (fun j ↦ (hlo_s j).apply_not_mem_right i)
        rw [hreg, slotPermFn_comp slots hs_disj, Equiv.self_trans_symm,
          slotPermFn_refl slots hs_disj] }

theorem cswapSelectTreeUnitary_mulVec_ket {w r : ℕ}
    (rLo : QRegister r n) (slots : Fin (2 ^ r) → QRegister w n)
    (hlo_s : ∀ j, rLo.DisjointWires (slots j))
    (hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂))
    (β : BitAssignment n) :
    (cswapSelectTreeUnitary rLo slots hlo_s hs_disj).1 *ᵥ ket β =
      ket (slotPermFn slots (treePerm (regNat rLo β)) β) := by
  exact permEquivUnitary_mulVec_ket _ β

/-- `cswapSelectTree` cleanly simulates `cswapSelectTreeUnitary` using the single clean ancilla
`anc`. -/
theorem cleanSim_cswapSelectTree [DecidableEq Var] (v : Var) {w : ℕ} :
    ∀ {r : ℕ} (rLo : QRegister r n) (slots : Fin (2 ^ r) → QRegister w n) (anc : Wire n)
      (hlo_anc : anc ∉ rLo.image)
      (hlo_s : ∀ j, rLo.DisjointWires (slots j))
      (hs_anc : ∀ j, anc ∉ (slots j).image)
      (hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂)),
      CleanSim v (QRegister.singleton anc)
        (cswapSelectTreeUnitary rLo slots hlo_s hs_disj)
        (cswapSelectTree v rLo slots anc hlo_anc hlo_s hs_anc hs_disj)
  | 0, rLo, slots, anc, hlo_anc, hlo_s, hs_anc, hs_disj => by
      unfold cswapSelectTree
      have heq : cswapSelectTreeUnitary rLo slots hlo_s hs_disj = 1 := by
        apply unitary_ext_ket; intro β
        rw [cswapSelectTreeUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec]
        simp only [treePerm, slotPermFn_refl slots hs_disj]
      rw [heq]
      exact CleanSim.identity v _
  | r + 1, rLo, slots, anc, hlo_anc, hlo_s, hs_anc, hs_disj => by
      unfold cswapSelectTree
      let slotsEven : Fin (2 ^ r) → QRegister w n := fun j ↦
        slots ⟨2 * j.val, by have := j.isLt; rw [pow_succ]; omega⟩
      let slotsOdd : Fin (2 ^ r) → QRegister w n := fun j ↦
        slots ⟨2 * j.val + 1, by have := j.isLt; rw [pow_succ]; omega⟩
      -- Helper permutation swapping only the first `k` pairs `(2j, 2j+1)`
      have hswapPrefix_invol : ∀ (k : ℕ) (hk : k ≤ 2 ^ r) (j : Fin (2 ^ (r + 1))),
          (let f : Fin (2 ^ (r + 1)) → Fin (2 ^ (r + 1)) := fun j ↦
            if h : j.val < 2 * k then
              ⟨if j.val % 2 = 0 then j.val + 1 else j.val - 1, by
                have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
                have hj := j.isLt; split_ifs <;> omega⟩
            else j
          f (f j)) = j := fun k hk j ↦ by
        ext; dsimp only
        by_cases h1 : j.val < 2 * k
        · simp only [h1, ↓reduceDIte]
          by_cases h2 : j.val % 2 = 0
          · simp only [h2, ↓reduceIte]
            have h1' : j.val + 1 < 2 * k := by omega
            have h2' : ¬ (j.val + 1) % 2 = 0 := by omega
            simp only [h1', ↓reduceDIte, h2', ↓reduceIte]; omega
          · simp only [h2, ↓reduceIte]
            have h1' : j.val - 1 < 2 * k := by omega
            have h2' : (j.val - 1) % 2 = 0 := by omega
            simp only [h1', ↓reduceDIte, h2', ↓reduceIte]; omega
        · simp only [h1, ↓reduceDIte]
      let swapPrefix (k : ℕ) (hk : k ≤ 2 ^ r) : Equiv.Perm (Fin (2 ^ (r + 1))) :=
        { toFun := fun j ↦
            if h : j.val < 2 * k then
              ⟨if j.val % 2 = 0 then j.val + 1 else j.val - 1, by
                have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
                have hj := j.isLt; split_ifs <;> omega⟩
            else j
          invFun := fun j ↦
            if h : j.val < 2 * k then
              ⟨if j.val % 2 = 0 then j.val + 1 else j.val - 1, by
                have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
                have hj := j.isLt; split_ifs <;> omega⟩
            else j
          left_inv := fun j ↦ hswapPrefix_invol k hk j
          right_inv := fun j ↦ hswapPrefix_invol k hk j }
      let U_layer (k : ℕ) (hk : k ≤ 2 ^ r) : Unitary (2 ^ n) :=
        permEquivUnitary
          { toFun := fun β ↦ if β (rLo 0) = 1 then slotPermFn slots (swapPrefix k hk) β else β
            invFun := fun β ↦ if β (rLo 0) = 1 then slotPermFn slots (swapPrefix k hk) β else β
            left_inv := fun β ↦ by
              by_cases hc : β (rLo 0) = 1
              · have hc' : slotPermFn slots (swapPrefix k hk) β (rLo 0) = 1 := by
                  rw [slotPermFn_apply_other slots _ β (rLo 0) (fun j ↦
                    (hlo_s j).apply_not_mem_right 0), hc]
                simp only [hc, hc', ↓reduceIte, slotPermFn_comp slots hs_disj]
                have hinv : (swapPrefix k hk).trans (swapPrefix k hk) = Equiv.refl _ := by
                  ext j; exact congrArg Fin.val (hswapPrefix_invol k hk j)
                rw [hinv, slotPermFn_refl slots hs_disj]
              · simp [hc]
            right_inv := fun β ↦ by
              by_cases hc : β (rLo 0) = 1
              · have hc' : slotPermFn slots (swapPrefix k hk) β (rLo 0) = 1 := by
                  rw [slotPermFn_apply_other slots _ β (rLo 0) (fun j ↦
                    (hlo_s j).apply_not_mem_right 0), hc]
                simp only [hc, hc', ↓reduceIte, slotPermFn_comp slots hs_disj]
                have hinv : (swapPrefix k hk).trans (swapPrefix k hk) = Equiv.refl _ := by
                  ext j; exact congrArg Fin.val (hswapPrefix_invol k hk j)
                rw [hinv, slotPermFn_refl slots hs_disj]
              · simp [hc] }
      have hlayer : ∀ (k : ℕ) (hk : k ≤ 2 ^ r),
          CleanSim v (QRegister.singleton anc) (U_layer k hk)
            (cswapSelectTree.swapLayer v r rLo slots anc hlo_anc hlo_s hs_anc hs_disj k hk) := by
        intro k hk
        induction k with
        | zero =>
            unfold cswapSelectTree.swapLayer
            have h1 : U_layer 0 hk = 1 := by
              apply unitary_ext_ket; intro β
              rw [permEquivUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec]
              simp only [Equiv.coe_fn_mk]
              split_ifs
              · have hrfl : swapPrefix 0 hk = Equiv.refl _ := by ext j; simp [swapPrefix]
                rw [hrfl, slotPermFn_refl slots hs_disj]
              · rfl
            rw [h1]; exact CleanSim.identity v _
        | succ k ih =>
            unfold cswapSelectTree.swapLayer
            let jk : Fin (2 ^ r) := ⟨k, by omega⟩
            have hstep := cleanSim_cswapReg v (rLo 0) (slotsEven jk) (slotsOdd jk) anc
              ((hlo_s _).apply_not_mem_right 0) ((hlo_s _).apply_not_mem_right 0)
              (hs_disj _ _ (by intro h; have := congrArg Fin.val h; dsimp at this; omega))
              (QRegister.ne_apply_of_not_mem_image rLo anc hlo_anc 0).symm
              (hs_anc _) (hs_anc _)
            have hseq := hstep.seq (ih (by omega))
            have heq : U_layer k (by omega) * cswapRegUnitary (rLo 0) (slotsEven jk) (slotsOdd jk)
                ((hlo_s _).apply_not_mem_right 0) ((hlo_s _).apply_not_mem_right 0)
                (hs_disj _ _ (by intro h; have := congrArg Fin.val h; dsimp at this; omega)) =
                U_layer (k + 1) hk := by
              apply unitary_ext_ket; intro β
              simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, cswapRegUnitary,
                involUnitary_mulVec_ket, U_layer, permEquivUnitary_mulVec_ket, Equiv.coe_fn_mk]
              by_cases hc : β (rLo 0) = 1
              · have hc' : cswapRegFn (rLo 0) (slotsEven jk) (slotsOdd jk) β (rLo 0) = 1 := by
                  rw [cswapRegFn_apply_outside _ _ _ _ _ ((hlo_s _).apply_not_mem_right 0)
                    ((hlo_s _).apply_not_mem_right 0), hc]
                rw [ite_eq_left hc', ite_eq_left hc]
                apply congrArg ket; funext q
                by_cases hq : ∃ j : Fin (2 ^ (r + 1)), ∃ i : Fin w, slots j i = q
                · rcases hq with ⟨j, i, rfl⟩
                  rw [slotPermFn_apply_slot slots hs_disj, slotPermFn_apply_slot slots hs_disj]
                  by_cases hjk : j.val < 2 * k
                  · have hlt2 : j.val < 2 * (k + 1) := by omega
                    have hsp_eq : swapPrefix k (by omega) j = swapPrefix (k + 1) hk j := by
                      ext; simp [swapPrefix, hjk, hlt2]
                    rw [hsp_eq]
                    have hne_ev : (swapPrefix (k + 1) hk j) ≠ ⟨2 * k, by rw [pow_succ]; omega⟩ := by
                      intro h; have := congrArg Fin.val h
                      simp only [swapPrefix, Equiv.coe_fn_mk, hlt2, ↓reduceDIte] at this
                      split_ifs at this <;> omega
                    have hne_od : (swapPrefix (k + 1) hk j) ≠ ⟨2 * k + 1,
                      by rw [pow_succ]; omega⟩ := by
                      intro h; have := congrArg Fin.val h
                      simp only [swapPrefix, Equiv.coe_fn_mk, hlt2, ↓reduceDIte] at this
                      split_ifs at this <;> omega
                    exact cswapRegFn_apply_outside _ _ _ _ _
                      (fun hm ↦ by
                        rw [QRegister.mem_image] at hm
                        rcases hm with ⟨i',
                          hi'⟩; exact (hs_disj _ _ hne_ev).ne i i' hi'.symm)
                      (fun hm ↦ by
                        rw [QRegister.mem_image] at hm
                        rcases hm with ⟨i',
                          hi'⟩; exact (hs_disj _ _ hne_od).ne i i' hi'.symm)
                  · have hfix : swapPrefix k (by omega) j = j := by ext; simp [swapPrefix, hjk]
                    rw [hfix]
                    by_cases hj2k : j.val = 2 * k
                    · have hjeq : j = ⟨2 * k, by rw [pow_succ]; omega⟩ := Fin.ext hj2k
                      have hsp1 : swapPrefix (k + 1) hk j = ⟨2 * k + 1, by rw [pow_succ]; omega⟩ :=
                        by
                        ext
                        simp only [swapPrefix, Equiv.coe_fn_mk,
                          show j.val < 2 * (k + 1) by omega, ↓reduceDIte,
                          show j.val % 2 = 0 by omega, ↓reduceIte]; omega
                      rw [hsp1, hjeq]
                      exact cswapRegFn_apply_left (rLo 0) (slotsEven jk) (slotsOdd jk) β hc i
                    · by_cases hj2k1 : j.val = 2 * k + 1
                      · have hjeq : j = ⟨2 * k + 1, by rw [pow_succ]; omega⟩ := Fin.ext hj2k1
                        have hsp1 : swapPrefix (k + 1) hk j = ⟨2 * k, by rw [pow_succ]; omega⟩ := by
                          ext
                          simp only [swapPrefix, Equiv.coe_fn_mk,
                            show j.val < 2 * (k + 1) by omega, ↓reduceDIte,
                            show ¬ j.val % 2 = 0 by omega, ↓reduceIte]; omega
                        rw [hsp1, hjeq]
                        exact cswapRegFn_apply_right (rLo 0) (slotsEven jk) (slotsOdd jk)
                          (hs_disj _ _ (by
                            intro h; have := congrArg Fin.val h; dsimp at this; omega)) β hc i
                      · have hfix2 : swapPrefix (k + 1) hk j = j := by
                          ext; simp only [swapPrefix, Equiv.coe_fn_mk];
                          rw [dite_eq_right (by omega)]
                        rw [hfix2]
                        have hne_ev : j ≠ ⟨2 * k, by rw [pow_succ]; omega⟩ :=
                          fun h ↦ hj2k (congrArg Fin.val h)
                        have hne_od : j ≠ ⟨2 * k + 1, by rw [pow_succ]; omega⟩ :=
                          fun h ↦ hj2k1 (congrArg Fin.val h)
                        exact cswapRegFn_apply_outside _ _ _ _ _
                          (fun hm ↦ by
                            rw [QRegister.mem_image] at hm
                            rcases hm with ⟨i',
                              hi'⟩; exact (hs_disj _ _ hne_ev).ne i i' hi'.symm)
                          (fun hm ↦ by
                            rw [QRegister.mem_image] at hm
                            rcases hm with ⟨i',
                              hi'⟩; exact (hs_disj _ _ hne_od).ne i i' hi'.symm)
                · have hnot : ∀ j, q ∉ (slots j).image := fun j hm ↦ by
                    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; exact hq ⟨j, i, hi⟩
                  rw [slotPermFn_apply_other slots _ _ q hnot,
                    slotPermFn_apply_other slots _ _ q hnot]
                  exact cswapRegFn_apply_outside _ _ _ _ _ (hnot _) (hnot _)
              · have hcfix : cswapRegFn (rLo 0) (slotsEven jk) (slotsOdd jk) β = β := by
                  funext q; unfold cswapRegFn; simp [hc]
                rw [hcfix, ite_eq_right hc, ite_eq_right hc]
            rw [← heq]; exact hseq
      have hlo_s_ev : ∀ j, (regTail rLo).DisjointWires (slotsEven j) := fun j ↦ by
        rw [QRegister.disjoint_iff]; intro i q; exact (hlo_s _).ne i.succ q
      have hs_disj_ev : ∀ j₁ j₂, j₁ ≠ j₂ → (slotsEven j₁).DisjointWires (slotsEven j₂) :=
        fun j₁ j₂ hne ↦ hs_disj _ _ (by
          intro h; apply hne; apply Fin.ext; have := congrArg Fin.val h; dsimp at this; omega)
      have hrec := cleanSim_cswapSelectTree v (regTail rLo) slotsEven anc
        (fun hm ↦ hlo_anc (regTail_image_subset rLo hm)) hlo_s_ev (fun j ↦ hs_anc _) hs_disj_ev
      have hcomp := (hlayer (2 ^ r) le_rfl).seq hrec
      have heq_total : cswapSelectTreeUnitary (regTail rLo) slotsEven hlo_s_ev hs_disj_ev *
          U_layer (2 ^ r) le_rfl = cswapSelectTreeUnitary rLo slots hlo_s hs_disj := by
        apply unitary_ext_ket; intro β
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, cswapSelectTreeUnitary_mulVec_ket,
          U_layer, permEquivUnitary_mulVec_ket, Equiv.coe_fn_mk]
        have hsp_full : swapPrefix (2 ^ r) le_rfl = swapParity r := by
          ext j
          have hpow : 2 ^ (r + 1) = 2 ^ r * 2 := pow_succ 2 r
          have hj := j.isLt
          simp only [swapPrefix, swapParity, Equiv.coe_fn_mk, show j.val < 2 * 2 ^ r by omega,
            ↓reduceDIte]
        have hreg_s := regNat_succ rLo β
        have hmod : (regNat rLo β) % 2 = 1 ↔ β (rLo 0) = 1 := by
          rw [hreg_s]
          rcases bit_cases (β (rLo 0)) with h0 | h0 <;> simp [h0, ZMod.val_one]
        have hdiv : regNat rLo β / 2 = regNat (regTail rLo) β := by
          rw [hreg_s]
          rcases bit_cases (β (rLo 0)) with h0 | h0
          · simp [h0]
          · simp [h0, ZMod.val_one]; omega
        have htail_inv : ∀ γ, (∀ i, γ (regTail rLo i) = β (regTail rLo i)) →
            regNat (regTail rLo) γ = regNat (regTail rLo) β := fun γ hγ ↦ by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits r).symm; funext i; exact hγ i
        have hlift : ∀ p γ, slotPermFn slotsEven p γ = slotPermFn slots (liftEven p) γ :=
          fun p γ ↦ by
          funext q
          by_cases hq : ∃ j : Fin (2 ^ (r + 1)), ∃ i : Fin w, slots j i = q
          · rcases hq with ⟨j, i, rfl⟩
            rw [slotPermFn_apply_slot slots hs_disj]
            by_cases hev : j.val % 2 = 0
            · let j' : Fin (2 ^ r) := ⟨j.val / 2, by
                have hj : j.val < 2 ^ r * 2 := by simpa [pow_succ] using j.isLt
                omega⟩
              have hj_eq : slots j = slotsEven j' := by
                congr 1; ext; dsimp [j']; omega
              rw [hj_eq, slotPermFn_apply_slot slotsEven
                (fun a b hab ↦
                  hs_disj _ _ (by
                    intro h; apply hab; ext; have := congrArg Fin.val h; dsimp at this; omega))]
              have hl : liftEven p j = ⟨2 * (p j').val,
                by have := (p j').isLt; rw [pow_succ]; omega⟩ := by
                ext; simp only [liftEven, Equiv.coe_fn_mk, hev, ↓reduceDIte]; rfl
              rw [hl]
            · have hnot_ev : ∀ j', slots j i ∉ (slotsEven j').image := fun j' hm ↦ by
                rw [QRegister.mem_image] at hm; rcases hm with ⟨i', hi'⟩
                have hne : j ≠ ⟨2 * j'.val, by have := j'.isLt; rw [pow_succ]; omega⟩ := by
                  intro h; have := congrArg Fin.val h; dsimp at this; omega
                exact (hs_disj _ _ hne).ne i i' hi'.symm
              rw [slotPermFn_apply_other slotsEven _ _ _ hnot_ev]
              have hl : liftEven p j = j := by ext; dsimp [liftEven]; rw [dite_eq_right hev]
              rw [hl]
          · have hnot : ∀ j, q ∉ (slots j).image := fun j hm ↦ by
              rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; exact hq ⟨j, i, hi⟩
            rw [slotPermFn_apply_other slots _ _ q hnot,
              slotPermFn_apply_other slotsEven _ _ q (fun j' ↦ hnot _)]
        by_cases hc : β (rLo 0) = 1
        · rw [ite_eq_left hc, hsp_full]
          have htail :
            regNat (regTail rLo) (slotPermFn slots (swapParity r) β) = regNat rLo β / 2 := by
            rw [htail_inv _ (fun i ↦ slotPermFn_apply_other slots _ β _ (fun j ↦
              (hlo_s j).apply_not_mem_right i.succ)), ← hdiv]
          rw [htail, hlift, slotPermFn_comp slots hs_disj]
          congr 1; dsimp only [treePerm]; rw [ite_eq_left (hmod.mpr hc)]
        · rw [ite_eq_right hc, ← hdiv, hlift]
          congr 1; dsimp only [treePerm]; rw [ite_eq_right (mt hmod.mp hc), Equiv.trans_refl]
      rw [← heq_total]; exact hcomp

end SelectSwapTree

/-! ## Section 5: Early-Release `SelectSwap` QROAM (`qroamSelectSwap`) -/

section QROAMSelectSwap

variable {Var : Type} {n : ℕ}

/-- Unitary-projection commutation helper: if unitaries `W, V` satisfy `W * P = V * P`
and `V` commutes with Hermitian `P`, then `W` also commutes with `P`. -/
theorem unitary_comm_proj_of_mul_eq {d : ℕ} (W V : Unitary d) (P : Operator d)
    (hPh : Pᴴ = P) (hVP : V.1 * P = P * V.1) (hWP : W.1 * P = V.1 * P) :
    W.1 * P = P * W.1 := by
  have hPW' : P * W.1ᴴ = V.1ᴴ * P := by
    have h1 := congrArg Matrix.conjTranspose hWP
    have h2 : (V.1 * P)ᴴ = V.1ᴴ * P := by rw [hVP, Matrix.conjTranspose_mul, hPh]
    simpa only [Matrix.conjTranspose_mul, hPh, h2] using h1
  have hWhW : W.1ᴴ * W.1 = 1 := by
    simpa [Matrix.star_eq_conjTranspose] using Unitary.star_mul_self_of_mem W.2
  have hVVh : V.1 * V.1ᴴ = 1 := by
    simpa [Matrix.star_eq_conjTranspose] using Unitary.mul_star_self_of_mem V.2
  calc W.1 * P = V.1 * P := hWP
    _ = V.1 * P * (W.1ᴴ * W.1) := by rw [hWhW, Matrix.mul_one]
    _ = V.1 * (P * W.1ᴴ) * W.1 := by simp only [Matrix.mul_assoc]
    _ = V.1 * (V.1ᴴ * P) * W.1 := by rw [hPW']
    _ = (V.1 * V.1ᴴ) * P * W.1 := by simp only [Matrix.mul_assoc]
    _ = P * W.1 := by rw [hVVh, Matrix.one_mul]

/-- `xorLoadUnitary` is self-inverse (`U * U = 1`). -/
theorem xorLoadUnitary_mul_self {w : ℕ} (rData : QRegister w n)
    (f : BitAssignment n → Fin w → ZMod 2)
    (hf : ∀ β₁ β₂, (∀ q, q ∉ rData.image → β₁ q = β₂ q) → f β₁ = f β₂) :
    xorLoadUnitary rData f hf * xorLoadUnitary rData f hf = 1 :=
  involUnitary_mul_self _ _

/-- Disjointness of `rOut` from `rTrash.concat rRest h_tr`. -/
theorem disjoint_concat_right {w t m : ℕ}
    (rOut : QRegister w n) (rTrash : QRegister t n) (rRest : QRegister m n)
    (h_tr : rTrash.DisjointWires rRest)
    (h_ot : rOut.DisjointWires rTrash) (h_or : rOut.DisjointWires rRest) :
    rOut.DisjointWires (rTrash.concat rRest h_tr) := by
  rw [QRegister.disjoint_iff]; intro i j
  refine Fin.addCases (fun j₁ ↦ ?_) (fun j₂ ↦ ?_) j
  · rw [QRegister.concat_apply_left]; exact h_ot.ne i j₁
  · rw [QRegister.concat_apply_right]; exact h_or.ne i j₂

/-- Early-release `SelectSwap` measurement-uncompute bracketing theorem:
`P_load` populates both `rOut` and `rTrash` (agreeing with `U_xTrash * U_xOut` on `|0⟩_{rAll}`);
`measureBatchUncompute rTrash leaf_trash` immediately frees ALL qubits of `rTrash` to `|0⟩` so
`P_mid` and `leaf_out` reuse the entire combined `rTrash ++ rRest` register as clean scratch! -/
theorem CleanSim.measureBatch_earlyRelease_bracket [DecidableEq Var] {w t m : ℕ} (v : Var)
    (rOut : QRegister w n) (rTrash : QRegister t n) (rRest : QRegister m n)
    (h_tr : rTrash.DisjointWires rRest)
    (h_ot : rOut.DisjointWires rTrash)
    (h_or : rOut.DisjointWires rRest)
    (f_out : BitAssignment n → Fin w → ZMod 2)
    (hf_out : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f_out β₁ = f_out β₂)
    (f_trash : BitAssignment n → Fin t → ZMod 2)
    (hf_trash : ∀ β₁ β₂, (∀ q, q ∉ rTrash.image → β₁ q = β₂ q) → f_trash β₁ = f_trash β₂)
    {P_load P_mid : DynamicCircuit Var n}
    {U_load U_mid : Unitary (2 ^ n)}
    (hload : CleanSim v rRest U_load P_load)
    (hmid : CleanSim v (rTrash.concat rRest h_tr) U_mid P_mid)
    (hload_eq :
      let rTR := rTrash.concat rRest h_tr
      let rAll := rOut.concat rTR (disjoint_concat_right rOut rTrash rRest h_tr h_ot h_or)
      U_load.1 * rAll.basisOutcomeProjector 0 =
        (xorLoadUnitary rTrash f_trash hf_trash * xorLoadUnitary rOut f_out hf_out).1 *
          rAll.basisOutcomeProjector 0)
    (hcomm_out :
      let U_xOut := xorLoadUnitary rOut f_out hf_out
      (U_xOut * U_mid * U_xOut).1 * rOut.basisOutcomeProjector 0 =
        rOut.basisOutcomeProjector 0 * (U_xOut * U_mid * U_xOut).1)
    (leaf_trash : (Fin t → ZMod 2) → DynamicCircuit Var n)
    (hleaf_trash : ∀ mask, CleanSim v rRest (maskPhaseUnitary f_trash mask) (leaf_trash mask))
    (leaf_out : (Fin w → ZMod 2) → DynamicCircuit Var n)
    (hleaf_out : ∀ mask, CleanSim v (rTrash.concat rRest h_tr)
      (maskPhaseUnitary f_out mask) (leaf_out mask)) :
    let rTR := rTrash.concat rRest h_tr
    let h_o_tr := disjoint_concat_right rOut rTrash rRest h_tr h_ot h_or
    let U_xOut := xorLoadUnitary rOut f_out hf_out
    CleanSim v (rOut.concat rTR h_o_tr) (U_xOut * U_mid * U_xOut)
      (.seq P_load (.seq (measureBatchUncompute v t rTrash leaf_trash)
        (.seq P_mid (measureBatchUncompute v w rOut leaf_out)))) := by
  intro rTR h_o_tr U_xOut
  let rAll := rOut.concat rTR h_o_tr
  let U_xTrash := xorLoadUnitary rTrash f_trash hf_trash
  let V := U_xOut * U_mid * U_xOut
  have hUxOut_comm_tr : U_xOut.1 * rTR.basisOutcomeProjector 0 =
      rTR.basisOutcomeProjector 0 * U_xOut.1 := by
    apply matrix_ext_ket; intro β
    dsimp only [U_xOut, xorLoadUnitary]
    simp only [← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases h0 : ∀ i, β (rTR i) = 0
    · have h0' : ∀ i, xorLoadFn rOut f_out β (rTR i) = 0 := fun i ↦ by
        rw [xorLoadFn_apply_outside _ _ _ _ (h_o_tr.apply_not_mem_left i), h0 i]
      rw [ite_eq_left h0, involUnitary_mulVec_ket, ket_reg_projector_zero, ite_eq_left h0']
    · have h0' : ¬ ∀ i, xorLoadFn rOut f_out β (rTR i) = 0 := fun hall ↦ h0 fun i ↦ by
        have := hall i
        rwa [xorLoadFn_apply_outside _ _ _ _ (h_o_tr.apply_not_mem_left i)] at this
      rw [ite_eq_right h0, Matrix.mulVec_zero, involUnitary_mulVec_ket, ket_reg_projector_zero,
        ite_eq_right h0']
  have hV_comm_tr : V.1 * rTR.basisOutcomeProjector 0 = rTR.basisOutcomeProjector 0 * V.1 := by
    dsimp only [V]; simp only [Submonoid.coe_mul]
    rw [Matrix.mul_assoc, Matrix.mul_assoc, hUxOut_comm_tr, ← Matrix.mul_assoc U_mid.1,
      hmid.1, Matrix.mul_assoc (rTR.basisOutcomeProjector 0), ← Matrix.mul_assoc U_xOut.1,
      hUxOut_comm_tr, Matrix.mul_assoc, Matrix.mul_assoc]
  have hV_comm : V.1 * rAll.basisOutcomeProjector 0 = rAll.basisOutcomeProjector 0 * V.1 := by
    dsimp only [rAll]
    rw [basisOutcomeProjector_concat, ← Matrix.mul_assoc, hcomm_out, Matrix.mul_assoc,
      hV_comm_tr, ← Matrix.mul_assoc]
  refine ⟨hV_comm, fun Ψ hΨ ↦ ?_, fun Θ hΘ ↦ ?_⟩
  · simp only [DynamicCircuit.compile_seq, wp_qSeq]
    exact hload.2.1 _ (storeIndep_wp_measureBatchUncompute v t rTrash leaf_trash
      (fun mask Ψ' hΨ' ↦ (hleaf_trash mask).2.1 Ψ' hΨ') _
      (hmid.2.1 _ (storeIndep_wp_measureBatchUncompute v w rOut leaf_out
        (fun mask Ψ' hΨ' ↦ (hleaf_out mask).2.1 Ψ' hΨ') Ψ hΨ)))
  · let Θ₀ := Θ.restrictToZeroAncilla rAll
    have hΘ₀_indep : StoreIndep v Θ₀ := storeIndep_restrict v hΘ rAll
    have hΘ₀_tr : Θ₀.restrictToZeroAncilla rTR = Θ₀ := by
      dsimp only [Θ₀, rAll]
      rw [restrictToZeroAncilla_concat Θ rOut rTR h_o_tr, restrictToZeroAncilla_idem]
    have h1_unit : diagPhaseUnitary (fun _ : BitAssignment n ↦ (1 : ℂ)) (fun _ ↦ by
      simp) = 1 := by
      apply unitary_ext_ket; intro β
      rw [diagPhaseUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec, one_smul]
    have hmb_out := measureBatchUncompute_le_wp_aux v w rOut rTR h_o_tr f_out hf_out
      (fun _ ↦ (1 : ℂ)) (fun _ ↦ by simp) (fun _ _ _ ↦ rfl) leaf_out
      (fun mask ↦ by rw [h1_unit, one_mul]; exact hleaf_out mask) Θ hΘ
    rw [h1_unit, CQAssertion.qAssign_one] at hmb_out
    have hstep_mid := hmid.2.2 (Θ₀.qAssign U_xOut) (storeIndep_qAssign v hΘ₀_indep U_xOut)
    have hUout_tr : (Θ₀.qAssign U_xOut).restrictToZeroAncilla rTR = Θ₀.qAssign U_xOut := by
      rw [← qAssign_restrictToZeroAncilla_of_comm rTR U_xOut hUxOut_comm_tr, hΘ₀_tr]
    rw [hUout_tr, ← qAssign_restrictToZeroAncilla_of_comm rTR U_mid hmid.1, hUout_tr] at hstep_mid
    have hafter_mid : Θ₀.qAssign (U_xOut * U_mid) ≤
        wp (.qSeq P_mid.compile (measureBatchUncompute v w rOut leaf_out).compile) Θ₀ := by
      rw [wp_qSeq, ← CQAssertion.qAssign_qAssign]
      exact le_trans hstep_mid (wp_mono P_mid.compile hmb_out)
    let Ψ₁ := Θ₀.qAssign (U_xOut * U_mid)
    have hΨ₁_indep : StoreIndep v Ψ₁ := storeIndep_qAssign v hΘ₀_indep (U_xOut * U_mid)
    have hΨ₁_tr : Ψ₁.restrictToZeroAncilla rTR = Ψ₁ := by
      dsimp only [Ψ₁]
      rw [← CQAssertion.qAssign_qAssign, ← qAssign_restrictToZeroAncilla_of_comm rTR U_mid hmid.1,
        hUout_tr, CQAssertion.qAssign_qAssign]
    have hmb_trash := measureBatchUncompute_le_wp_aux v t rTrash rRest h_tr f_trash hf_trash
      (fun _ ↦ (1 : ℂ)) (fun _ ↦ by simp) (fun _ _ _ ↦ rfl) leaf_trash
      (fun mask ↦ by rw [h1_unit, one_mul]; exact hleaf_trash mask) Ψ₁ hΨ₁_indep
    rw [h1_unit, CQAssertion.qAssign_one, hΨ₁_tr] at hmb_trash
    have hafter_trash : Ψ₁.qAssign U_xTrash ≤
        wp (.qSeq (measureBatchUncompute v t rTrash leaf_trash).compile
          (.qSeq P_mid.compile (measureBatchUncompute v w rOut leaf_out).compile)) Θ₀ := by
      rw [wp_qSeq]
      exact le_trans hmb_trash (wp_mono _ hafter_mid)
    let W := U_xOut * U_mid * U_xTrash * U_load
    have hWP : W.1 * rAll.basisOutcomeProjector 0 = V.1 * rAll.basisOutcomeProjector 0 := by
      dsimp only [W, V]; simp only [Submonoid.coe_mul]
      rw [Matrix.mul_assoc (U_xOut.1 * U_mid.1 * U_xTrash.1), hload_eq]
      have hsq : U_xTrash.1 * U_xTrash.1 = 1 :=
        congrArg Subtype.val (xorLoadUnitary_mul_self rTrash f_trash hf_trash)
      calc (U_xOut.1 * U_mid.1 * U_xTrash.1) * ((U_xTrash.1 * U_xOut.1) *
        rAll.basisOutcomeProjector 0)
          = U_xOut.1 * U_mid.1 * (U_xTrash.1 * U_xTrash.1) * U_xOut.1 *
            rAll.basisOutcomeProjector 0 := by
              simp only [Matrix.mul_assoc]
        _ = U_xOut.1 * U_mid.1 * U_xOut.1 * rAll.basisOutcomeProjector 0 :=
          by rw [hsq, Matrix.mul_one]
    have hW_comm : W.1 * rAll.basisOutcomeProjector 0 = rAll.basisOutcomeProjector 0 * W.1 :=
      unitary_comm_proj_of_mul_eq W V (rAll.basisOutcomeProjector 0)
        (QRegister.basisOutcomeProjector_conjTranspose _ 0) hV_comm hWP
    have hW_eq_V : (Θ₀.qAssign W) = (Θ₀.qAssign V) := by
      funext σ; apply Subtype.ext
      have h1 := congrArg (fun x ↦ (x σ).1)
        (qAssign_restrictToZeroAncilla_of_comm rAll W hW_comm Θ)
      have h2 := congrArg (fun x ↦ (x σ).1)
        (qAssign_restrictToZeroAncilla_of_comm rAll V hV_comm Θ)
      dsimp only [Θ₀]
      rw [h1, h2]
      simp only [CQAssertion.restrictToZeroAncilla, CQAssertion.conj, CQAssertion.qAssign_apply,
        Observable.conj_coe, Unitary.coe_star, Matrix.star_eq_conjTranspose, conj_conj]
      have hP_h : (rAll.basisOutcomeProjector 0)ᴴ = rAll.basisOutcomeProjector 0 :=
        QRegister.basisOutcomeProjector_conjTranspose _ 0
      have hconj : rAll.basisOutcomeProjector 0 * W.1ᴴ = rAll.basisOutcomeProjector 0 * V.1ᴴ := by
        simpa only [Matrix.conjTranspose_mul, hP_h] using congrArg Matrix.conjTranspose hWP
      rw [hconj]
    have hUxTrash_comm_rest : U_xTrash.1 * rRest.basisOutcomeProjector 0 =
        rRest.basisOutcomeProjector 0 * U_xTrash.1 := by
      apply matrix_ext_ket; intro β
      dsimp only [U_xTrash, xorLoadUnitary]
      simp only [← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases h0 : ∀ i, β (rRest i) = 0
      · have h0' : ∀ i, xorLoadFn rTrash f_trash β (rRest i) = 0 := fun i ↦ by
          rw [xorLoadFn_apply_outside _ _ _ _ (h_tr.apply_not_mem_left i), h0 i]
        rw [ite_eq_left h0, involUnitary_mulVec_ket, ket_reg_projector_zero, ite_eq_left h0']
      · have h0' : ¬ ∀ i, xorLoadFn rTrash f_trash β (rRest i) = 0 := fun hall ↦ h0 fun i ↦ by
          have := hall i
          rwa [xorLoadFn_apply_outside _ _ _ _ (h_tr.apply_not_mem_left i)] at this
        rw [ite_eq_right h0, Matrix.mulVec_zero, involUnitary_mulVec_ket, ket_reg_projector_zero,
          ite_eq_right h0']
    have hΨ₁_rest : Ψ₁.restrictToZeroAncilla rRest = Ψ₁ := by
      rw [← hΨ₁_tr]; dsimp only [rTR]
      rw [restrictToZeroAncilla_concat Ψ₁ rTrash rRest h_tr, restrictToZeroAncilla_idem]
    have hΨx_rest : (Ψ₁.qAssign U_xTrash).restrictToZeroAncilla rRest = Ψ₁.qAssign U_xTrash := by
      rw [← qAssign_restrictToZeroAncilla_of_comm rRest U_xTrash hUxTrash_comm_rest, hΨ₁_rest]
    have hstep_load := hload.2.2 (Ψ₁.qAssign U_xTrash)
      (storeIndep_qAssign v hΨ₁_indep U_xTrash)
    rw [hΨx_rest] at hstep_load
    have hload_lhs : ((Ψ₁.qAssign U_xTrash).qAssign U_load) = Θ₀.qAssign V := by
      rw [← hW_eq_V]; dsimp only [Ψ₁, W]
      simp only [CQAssertion.qAssign_qAssign, mul_assoc]
    have hV_id : (Θ₀.qAssign V).restrictToZeroAncilla rAll = Θ₀.qAssign V := by
      rw [← qAssign_restrictToZeroAncilla_of_comm rAll V hV_comm]
      dsimp only [Θ₀]; rw [restrictToZeroAncilla_idem]
    have hV_rest : (Θ₀.qAssign V).restrictToZeroAncilla rRest = Θ₀.qAssign V := by
      rw [← hV_id]
      dsimp only [rAll]
      rw [restrictToZeroAncilla_concat (Θ₀.qAssign V) rOut rTR h_o_tr]
      dsimp only [rTR]
      rw [restrictToZeroAncilla_concat _ rTrash rRest h_tr, restrictToZeroAncilla_idem]
    rw [hload_lhs, hV_rest] at hstep_load
    simp only [DynamicCircuit.compile_seq, wp_qSeq]
    change (Θ₀.qAssign V).restrictToZeroAncilla rAll ≤ _
    rw [hV_id]
    exact le_trans hstep_load (wp_mono P_load.compile hafter_trash)

/-- Cast a register along a provable width equality. -/
def castReg {a b : ℕ} (r : QRegister a n) (h : a = b) : QRegister b n where
  wires := ⟨fun i ↦ r.wires (Fin.cast h.symm i), fun i j hij ↦ by
    have := r.wires.injective hij
    exact Fin.ext (by simpa using congrArg Fin.val this)⟩

@[simp] theorem castReg_image {a b : ℕ} (r : QRegister a n) (h : a = b) :
    (castReg r h).image = r.image := by
  subst h; rfl

theorem regNat_castReg {a b : ℕ} (r : QRegister a n) (h : a = b) (β : BitAssignment n) :
    regNat (castReg r h) β = regNat r β := by
  subst h; rfl

/-- Controlled XOR of `m` parallel words into `m` disjoint `w`-bit slots (`0` `T`, `0` `TOFF`). -/
def xorSlotsCirc {w : ℕ} (a : Wire n) :
    ∀ {m : ℕ} (slots : Fin m → QRegister w n), (∀ j, a ∉ (slots j).image) →
      (Fin m → Fin w → ZMod 2) → Circuit n
  | 0, _, _, _ => .identity
  | _ + 1, slots, ha, words =>
      xorWordCirc a (slots 0) (ha 0) (words 0) ;;ᶜ
        xorSlotsCirc a (fun j ↦ slots j.succ) (fun j ↦ ha j.succ) (fun j ↦ words j.succ)

@[simp] theorem count_xorSlotsCirc_t {w : ℕ} (a : Wire n) :
    ∀ {m : ℕ} (slots : Fin m → QRegister w n) (ha) (words),
      (xorSlotsCirc a slots ha words).count PrimitiveGate.T = 0
  | 0, _, _, _ => by simp [xorSlotsCirc]
  | _ + 1, slots, ha, words => by
      simp [xorSlotsCirc, count_xorSlotsCirc_t]

@[simp] theorem count_xorSlotsCirc_toff {w : ℕ} (a : Wire n) :
    ∀ {m : ℕ} (slots : Fin m → QRegister w n) (ha) (words),
      (xorSlotsCirc a slots ha words).count PrimitiveGate.TOFF = 0
  | 0, _, _, _ => by simp [xorSlotsCirc]
  | _ + 1, slots, ha, words => by
      simp [xorSlotsCirc, count_xorSlotsCirc_toff]

/-- Slot `j` of a `SelectSwap` bank formed by `rOut` (`j = 0`) and `rTrash` (`j = 1 .. 2^r - 1`). -/
def qroamSlot {w r : ℕ} (rOut : QRegister w n) (rTrash : QRegister ((2 ^ r - 1) * w) n)
    (j : Fin (2 ^ r)) : QRegister w n :=
  if h0 : j.val = 0 then rOut
  else
    { wires := ⟨fun i : Fin w ↦ rTrash ⟨(j.val - 1) * w + i.val, by
        have hj := j.isLt; have hi := i.isLt
        have h1 : j.val - 1 + 1 ≤ 2 ^ r - 1 := by omega
        calc (j.val - 1) * w + i.val < (j.val - 1) * w + w := by omega
          _ = (j.val - 1 + 1) * w := by ring
          _ ≤ (2 ^ r - 1) * w := Nat.mul_le_mul_right w h1⟩,
      fun i₁ i₂ hij ↦ by
        have hv := congrArg Fin.val (rTrash.wires.injective hij); dsimp at hv
        exact Fin.ext (by omega)⟩ }

theorem qroamSlot_zero {w r : ℕ} (rOut : QRegister w n) (rTrash : QRegister ((2 ^ r - 1) * w) n) :
    qroamSlot rOut rTrash ⟨0, Nat.two_pow_pos r⟩ = rOut := by
  simp [qroamSlot]

theorem qroamSlot_disjoint {w r : ℕ} (rOut : QRegister w n) (rTrash : QRegister ((2 ^ r - 1) * w) n)
    (h_ot : rOut.DisjointWires rTrash) :
    ∀ j₁ j₂ : Fin (2 ^ r), j₁ ≠ j₂ →
      (qroamSlot rOut rTrash j₁).DisjointWires (qroamSlot rOut rTrash j₂) := by
  intro j₁ j₂ hne
  rw [QRegister.disjoint_iff]; intro i₁ i₂
  by_cases h1 : j₁.val = 0 <;> by_cases h2 : j₂.val = 0
  · exact absurd (Fin.ext (by omega)) hne
  · simp only [qroamSlot, dite_eq_left h1, dite_eq_right h2]; exact h_ot.ne i₁ _
  · simp only [qroamSlot, dite_eq_right h1, dite_eq_left h2]; exact (h_ot.ne i₂ _).symm
  · simp only [qroamSlot, dite_eq_right h1, dite_eq_right h2]
    intro heq
    have hv := congrArg Fin.val (rTrash.wires.injective heq); dsimp at hv
    have hi1 := i₁.isLt; have hi2 := i₂.isLt
    have hw : 0 < w := by omega
    have hq1 : ((j₁.val - 1) * w + i₁.val) / w = j₁.val - 1 := by
      rw [mul_comm _ w, Nat.mul_add_div hw, Nat.div_eq_of_lt hi1, add_zero]
    have hq2 : ((j₂.val - 1) * w + i₂.val) / w = j₂.val - 1 := by
      rw [mul_comm _ w, Nat.mul_add_div hw, Nat.div_eq_of_lt hi2, add_zero]
    have hjeq : j₁.val - 1 = j₂.val - 1 := by rw [← hq1, hv, hq2]
    exact hne (Fin.ext (by omega))

/-- Parallel XOR of `m` words into `m` disjoint `w`-bit slots. -/
noncomputable def xorSlotsFn {w m : ℕ} (slots : Fin m → QRegister w n)
    (words : Fin m → Fin w → ZMod 2) (β : BitAssignment n) (q : Wire n) : ZMod 2 :=
  if h : ∃ j : Fin m, ∃ i : Fin w, slots j i = q then
    β q + words (Classical.choose h) (Classical.choose (Classical.choose_spec h))
  else β q

theorem xorSlotsFn_apply_slot {w m : ℕ} (slots : Fin m → QRegister w n)
    (hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂))
    (words : Fin m → Fin w → ZMod 2) (β : BitAssignment n) (j : Fin m) (i : Fin w) :
    xorSlotsFn slots words β (slots j i) = β (slots j i) + words j i := by
  unfold xorSlotsFn
  have hex : ∃ j' : Fin m, ∃ i' : Fin w, slots j' i' = slots j i := ⟨j, i, rfl⟩
  rw [dite_eq_left hex]
  have hspec := Classical.choose_spec (Classical.choose_spec hex)
  set j' := Classical.choose hex
  set i' := Classical.choose (Classical.choose_spec hex)
  have hj : j' = j := by
    by_contra hne
    exact (hs_disj j' j hne).ne i' i hspec
  change β (slots j i) + words j' i' = β (slots j i) + words j i
  have hi : i' = i := (slots j').wires.injective (by rw [hspec, hj])
  rw [hj, hi]

theorem xorSlotsFn_apply_other {w m : ℕ} (slots : Fin m → QRegister w n)
    (words : Fin m → Fin w → ZMod 2) (β : BitAssignment n) (q : Wire n)
    (hq : ∀ j, q ∉ (slots j).image) :
    xorSlotsFn slots words β q = β q := by
  unfold xorSlotsFn
  rw [dite_eq_right]
  rintro ⟨j, i, rfl⟩
  exact hq j ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)

theorem xorSlotsFn_invol {w m : ℕ} (slots : Fin m → QRegister w n)
    (hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂))
    (words : Fin m → Fin w → ZMod 2) (β : BitAssignment n) :
    xorSlotsFn slots words (xorSlotsFn slots words β) = β := by
  funext q
  by_cases h : ∃ j : Fin m, ∃ i : Fin w, slots j i = q
  · rcases h with ⟨j, i, rfl⟩
    rw [xorSlotsFn_apply_slot slots hs_disj, xorSlotsFn_apply_slot slots hs_disj,
      add_assoc, CharTwo.add_self_eq_zero, add_zero]
  · have hq : ∀ j, q ∉ (slots j).image := fun j hm ↦ by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; exact h ⟨j, i, hi⟩
    rw [xorSlotsFn_apply_other slots _ _ q hq, xorSlotsFn_apply_other slots _ _ q hq]

theorem ket_xorSlotsCirc {w : ℕ} (a : Wire n) :
    ∀ {m : ℕ} (slots : Fin m → QRegister w n)
      (ha : ∀ j, a ∉ (slots j).image)
      (_hs_disj : ∀ j₁ j₂, j₁ ≠ j₂ → (slots j₁).DisjointWires (slots j₂))
      (words : Fin m → Fin w → ZMod 2) (β : BitAssignment n),
      (xorSlotsCirc a slots ha words).eval.1 *ᵥ ket β =
        if β a = 1 then ket (xorSlotsFn slots words β) else ket β
  | 0, slots, ha, hs_disj, words, β => by
      simp only [xorSlotsCirc, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec]
      split_ifs
      · apply congrArg ket; funext q
        exact (xorSlotsFn_apply_other slots words β q (fun j ↦ j.elim0)).symm
      · rfl
  | m + 1, slots, ha, hs_disj, words, β => by
      simp only [xorSlotsCirc, eval_seq_mulVec, ket_xorWordCirc]
      have ih := ket_xorSlotsCirc a (fun j : Fin m ↦ slots j.succ) (fun j ↦ ha j.succ)
        (fun j₁ j₂ hne ↦ hs_disj j₁.succ j₂.succ (fun h ↦ hne (Fin.succ_injective _ h)))
        (fun j ↦ words j.succ)
      by_cases hba : β a = 1
      · rw [ite_eq_left hba, ite_eq_left hba, ih]
        have hba' : xorLoadFn (slots 0) (fun _ ↦ words 0) β a = 1 := by
          rw [xorLoadFn_apply_outside _ _ _ _ (ha 0), hba]
        rw [ite_eq_left hba']
        apply congrArg ket; funext q
        by_cases hq0 : q ∈ (slots 0).image
        · rw [QRegister.mem_image] at hq0; rcases hq0 with ⟨i, rfl⟩
          have hnot_tail : ∀ j : Fin m, slots 0 i ∉ (slots j.succ).image := fun j hm ↦ by
            rw [QRegister.mem_image] at hm; rcases hm with ⟨i', hi'⟩
            exact (hs_disj 0 j.succ (Fin.succ_ne_zero j).symm).ne i i' hi'.symm
          rw [xorSlotsFn_apply_other _ _ _ _ hnot_tail, xorLoadFn_apply_reg,
            xorSlotsFn_apply_slot slots hs_disj]
        · by_cases hqt : ∃ j : Fin m, ∃ i : Fin w, slots j.succ i = q
          · rcases hqt with ⟨j, i, rfl⟩
            rw [xorSlotsFn_apply_slot (fun j' : Fin m ↦ slots j'.succ)
              (fun j₁ j₂ hne ↦ hs_disj j₁.succ j₂.succ (fun h ↦ hne (Fin.succ_injective _ h))),
              xorLoadFn_apply_outside _ _ _ _ hq0, xorSlotsFn_apply_slot slots hs_disj]
          · have hnot_tail : ∀ j : Fin m, q ∉ (slots j.succ).image := fun j hm ↦ by
              rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; exact hqt ⟨j, i, hi⟩
            have hnot_all : ∀ j : Fin (m + 1), q ∉ (slots j).image :=
              Fin.cases hq0 hnot_tail
            rw [xorSlotsFn_apply_other _ _ _ _ hnot_tail, xorLoadFn_apply_outside _ _ _ _ hq0,
              xorSlotsFn_apply_other slots _ _ _ hnot_all]
      · rw [ite_eq_right hba, ite_eq_right hba, ih, ite_eq_right hba]

/-- Pure `κ = 1` QROM bracket with `SelectSwap` measurement-based phase-oracle uncomputation
(`qromBracket`): loads `table (regNat rAddr β)` into `rOut` via `unaryIter(xorWordCirc)`,
executes `P_mid` using `rRest = rOh ++ rAncs` as clean scratch, and uncomputes `rOut` via
`measureBatchUncompute` + `phaseOracleSelectSwap`. Used by `Select.lean` for `Angle QROM`. -/
def qromBracket (v : Var) {a ru dHi_u w : ℕ}
    (hsplit : a = (ru + 1) + dHi_u)
    (ctrl : Wire n) (rAddr : QRegister a n)
    (rOut : QRegister w n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncs : QRegister a n)
    (hca : ctrl ∉ rAddr.image) (_hco : ctrl ∉ rOut.image)
    (hcoh : ctrl ∉ rOh.image) (hcanc : ctrl ∉ rAncs.image)
    (_hao : rAddr.DisjointWires rOut) (haoh : rAddr.DisjointWires rOh)
    (haanc : rAddr.DisjointWires rAncs)
    (_hooh : rOut.DisjointWires rOh) (_hoanc : rOut.DisjointWires rAncs)
    (hohanc : rOh.DisjointWires rAncs)
    (K : ℕ) (table : ℕ → Fin w → ZMod 2)
    (P_mid : DynamicCircuit Var n) : DynamicCircuit Var n :=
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
  let P_load := unaryIter v ctrl rAddr rAncs hca hcanc haanc K 0 (fun x w_c ↦
    .circuit (if hw : w_c ∉ rOut.image then xorWordCirc w_c rOut hw (table x) else .identity))
  let leaf : (Fin w → ZMod 2) → DynamicCircuit Var n := fun mask ↦
    phaseOracleSelectSwap v ctrl rAddrU rOh rAncU hcaU hcoh hcancU haohU haancU hohancU K
      (fun x ↦ ∑ i : Fin w, mask i * table x i)
  .seq P_load (.seq P_mid (measureBatchUncompute v w rOut leaf))

theorem count_qromBracket_t_le (v : Var) {a ru dHi_u w : ℕ}
    (hsplit : a = (ru + 1) + dHi_u)
    (ctrl : Wire n) (rAddr : QRegister a n) (rOut : QRegister w n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncs : QRegister a n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) (K : ℕ) (table : ℕ → Fin w → ZMod 2)
    (P_mid : DynamicCircuit Var n) :
    (qromBracket v hsplit ctrl rAddr rOut rOh rAncs h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 K table
      P_mid).count
        PrimitiveGate.T ≤
      4 * (K - 1 + a) + P_mid.count PrimitiveGate.T +
        (4 * (2 ^ (ru + 1) - 2) + 4 * ((K + 2 ^ (ru + 1) - 1) / 2 ^ (ru + 1) - 1 + dHi_u)) := by
  unfold qromBracket
  simp only [DynamicCircuit.count]
  have hre : ∀ x1 x2 x3 y1 y3 : ℕ, x1 ≤ y1 → x3 ≤ y3 → x1 + (x2 + x3) ≤ y1 + x2 + y3 := by omega
  apply hre
  · exact count_unaryIter_t_le v ctrl rAddr rAncs h1 h4 h7 K 0 _
      (fun x w_c ↦ by dsimp only [DynamicCircuit.count]; split_ifs <;> simp)
  · exact count_measureBatchUncompute_t_le v w rOut _ _
      (fun mask ↦ count_phaseOracleSelectSwap_t_le v ctrl _ rOh _ _ _ _ _ _ _ K _)

theorem count_qromBracket_toff (v : Var) {a ru dHi_u w : ℕ}
    (hsplit : a = (ru + 1) + dHi_u)
    (ctrl : Wire n) (rAddr : QRegister a n) (rOut : QRegister w n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncs : QRegister a n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) (K : ℕ) (table : ℕ → Fin w → ZMod 2)
    (P_mid : DynamicCircuit Var n) :
    (qromBracket v hsplit ctrl rAddr rOut rOh rAncs h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 K table
      P_mid).count
        PrimitiveGate.TOFF = P_mid.count PrimitiveGate.TOFF := by
  unfold qromBracket
  simp only [DynamicCircuit.count]
  have hzero : ∀ x1 x2 x3 : ℕ, x1 = 0 → x3 = 0 → x1 + (x2 + x3) = x2 := by omega
  apply hzero
  · exact count_unaryIter_toff v ctrl rAddr rAncs h1 h4 h7 K 0 _
      (fun x w_c ↦ by dsimp only [DynamicCircuit.count]; split_ifs <;> simp)
  · exact count_measureBatchUncompute_toff_zero v w rOut _
      (fun mask ↦ count_phaseOracleSelectSwap_toff v ctrl _ rOh _ _ _ _ _ _ _ K _)

/-- Early-release `SelectSwap` QROAM bracket (`qroamSelectSwap`):
loads `table (regNat rAddr β)` into `rOut` via `unaryIter(xorSlotsCirc) ;; cswapSelectTree`,
immediately frees all `(2^r - 1) * w` qubits of `rTrash` via `measureBatchUncompute +
phaseOracleSelectSwap`
so `P_mid` can reuse `rTrash ++ rRest` as clean scratch, then uncomputes `rOut` cleanly! -/
def qroamSelectSwap (v : Var) {r dHi ru dHi_u w : ℕ}
    (hsplit : r + dHi = (ru + 1) + dHi_u) (hdu_le : dHi_u ≤ dHi)
    (ctrl : Wire n) (rAddr : QRegister (r + dHi) n)
    (rOut : QRegister w n) (rTrash : QRegister ((2 ^ r - 1) * w) n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncHi : QRegister dHi n) (anc : Wire n)
    (hca : ctrl ∉ rAddr.image) (_hco : ctrl ∉ rOut.image) (_hct : ctrl ∉ rTrash.image)
    (hcoh : ctrl ∉ rOh.image) (hcah : ctrl ∉ rAncHi.image) (_hcanc : ctrl ≠ anc)
    (hao : rAddr.DisjointWires rOut) (hat : rAddr.DisjointWires rTrash)
    (haoh : rAddr.DisjointWires rOh) (haah : rAddr.DisjointWires rAncHi) (haanc : anc ∉ rAddr.image)
    (hot : rOut.DisjointWires rTrash) (_hooh : rOut.DisjointWires rOh)
    (_hoah : rOut.DisjointWires rAncHi) (hoanc : anc ∉ rOut.image)
    (_htoh : rTrash.DisjointWires rOh) (_htah : rTrash.DisjointWires rAncHi)
      (htanc : anc ∉ rTrash.image)
    (hohah : rOh.DisjointWires rAncHi) (_hohanc : anc ∉ rOh.image) (_hahanc : anc ∉ rAncHi.image)
    (K : ℕ) (table : ℕ → Fin w → ZMod 2)
    (P_mid : DynamicCircuit Var n) : DynamicCircuit Var n :=
  let slots := qroamSlot rOut rTrash
  let rLo := regTake rAddr
  let rHi := regDrop rAddr
  let κ := 2 ^ r
  let K_hi := (K + κ - 1) / κ
  let K_pad := K_hi * κ
  let rAddrU := castReg rAddr hsplit
  let rAncU := regTake (castReg rAncHi (show dHi = dHi_u + (dHi - dHi_u) by omega))
  have hc_hi : ctrl ∉ rHi.image := fun hm ↦ hca (by
    rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, hi⟩; exact ⟨Fin.natAdd r i, hi⟩)
  have hhi_ah : rHi.DisjointWires rAncHi := by
    rw [QRegister.disjoint_iff]; intro i j; exact haah.ne (Fin.natAdd r i) j
  have hlo_anc : anc ∉ rLo.image := fun hm ↦ haanc (by
    rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, hi⟩; exact ⟨Fin.castAdd dHi i, hi⟩)
  have hlo_s : ∀ j, rLo.DisjointWires (slots j) := fun j ↦ by
    rw [QRegister.disjoint_iff]; intro i q
    by_cases h0 : j.val = 0
    · simp only [slots, qroamSlot, dite_eq_left h0]; exact hao.ne (Fin.castAdd dHi i) q
    · simp only [slots, qroamSlot, dite_eq_right h0]; exact hat.ne (Fin.castAdd dHi i) _
  have hs_anc : ∀ j, anc ∉ (slots j).image := fun j hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
    by_cases h0 : j.val = 0
    · simp only [slots, qroamSlot, dite_eq_left h0] at hi
      exact hoanc ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
    · simp only [slots, qroamSlot, dite_eq_right h0] at hi
      exact htanc ((QRegister.mem_image _ _).mpr ⟨_, hi⟩)
  have hs_disj := qroamSlot_disjoint rOut rTrash hot
  have hcaU : ctrl ∉ rAddrU.image := by simpa [rAddrU] using hca
  have hcancU : ctrl ∉ rAncU.image := fun hm ↦ hcah (by
    rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, hi⟩
    exact ⟨Fin.cast (show dHi_u + (dHi - dHi_u) = dHi by omega) (Fin.castAdd _ i), hi⟩)
  have haohU : rAddrU.DisjointWires rOh := by
    rw [QRegister.disjoint_iff]; intro i j; exact haoh.ne (Fin.cast hsplit.symm i) j
  have haancU : rAddrU.DisjointWires rAncU := by
    rw [QRegister.disjoint_iff]; intro i j
    exact haah.ne (Fin.cast hsplit.symm i) (Fin.cast (show dHi_u + (dHi - dHi_u) =
      dHi by omega) (Fin.castAdd _ j))
  have hohancU : rOh.DisjointWires rAncU := by
    rw [QRegister.disjoint_iff]; intro i j
    exact hohah.ne i (Fin.cast (show dHi_u + (dHi - dHi_u) = dHi by omega) (Fin.castAdd _ j))
  let P_unary := unaryIter v ctrl rHi rAncHi hc_hi hcah hhi_ah K_hi 0 (fun hi w_c ↦
    .circuit (if hw : ∀ j, w_c ∉ (slots j).image then
      xorSlotsCirc w_c slots hw (fun j ↦ if hi * κ + j.val < K then table (hi * κ + j.val) else 0)
    else .identity))
  let P_tree := cswapSelectTree v rLo slots anc hlo_anc hlo_s hs_anc hs_disj
  let leaf_trash : (Fin ((2 ^ r - 1) * w) → ZMod 2) → DynamicCircuit Var n := fun mask ↦
    phaseOracleSelectSwap v ctrl rAddrU rOh rAncU hcaU hcoh hcancU haohU haancU hohancU K_pad
      (fun idx ↦
        if hw : w = 0 then 0
        else
          let hi := idx / κ
          let lo := idx % κ
          ∑ t_idx : Fin ((2 ^ r - 1) * w),
            let j : Fin κ := ⟨t_idx.val / w + 1, by
              have h1 := t_idx.isLt
              have hpos : 0 < w := by omega
              have hq : t_idx.val / w < 2 ^ r - 1 := (Nat.div_lt_iff_lt_mul hpos).mpr h1
              have hp := Nat.two_pow_pos r; omega⟩
            let i : Fin w := ⟨t_idx.val % w, Nat.mod_lt _ (by omega)⟩
            let entry := hi * κ + (treePerm (r := r) lo j).val
            mask t_idx * (if entry < K then table entry i else 0))
  let leaf_out : (Fin w → ZMod 2) → DynamicCircuit Var n := fun mask ↦
    phaseOracleSelectSwap v ctrl rAddrU rOh rAncU hcaU hcoh hcancU haohU haancU hohancU K
      (fun x ↦ ∑ i : Fin w, mask i * table x i)
  .seq (.seq P_unary P_tree)
    (.seq (measureBatchUncompute v ((2 ^ r - 1) * w) rTrash leaf_trash)
      (.seq P_mid (measureBatchUncompute v w rOut leaf_out)))

theorem count_qroamSelectSwap_t_le (v : Var) {r dHi ru dHi_u w : ℕ}
    (hsplit : r + dHi = (ru + 1) + dHi_u) (hdu_le : dHi_u ≤ dHi)
    (ctrl : Wire n) (rAddr : QRegister (r + dHi) n)
    (rOut : QRegister w n) (rTrash : QRegister ((2 ^ r - 1) * w) n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncHi : QRegister dHi n) (anc : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20 h21)
    (K : ℕ) (table : ℕ → Fin w → ZMod 2) (P_mid : DynamicCircuit Var n) :
    let κ := 2 ^ r
    let K_hi := (K + κ - 1) / κ
    let K_pad := K_hi * κ
    let ku := 2 ^ (ru + 1)
    (qroamSelectSwap v hsplit hdu_le ctrl rAddr rOut rTrash rOh rAncHi anc
        h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20 h21
        K table P_mid).count PrimitiveGate.T ≤
      4 * (K_hi - 1 + dHi) + 4 * (κ - 1) * w +
        (4 * (ku - 2) + 4 * ((K_pad + ku - 1) / ku - 1 + dHi_u)) +
        P_mid.count PrimitiveGate.T +
        (4 * (ku - 2) + 4 * ((K + ku - 1) / ku - 1 + dHi_u)) := by
  intro κ K_hi K_pad ku
  unfold qroamSelectSwap
  simp only [DynamicCircuit.count]
  have hgoal_re : ∀ a1 a2 a3 a4 a5 b1 b2 b3 b4 b5 : ℕ,
      a1 ≤ b1 → a2 ≤ b2 → a3 ≤ b3 → a4 ≤ b4 → a5 ≤ b5 →
      a1 + a2 + (a3 + (a4 + a5)) ≤ b1 + b2 + b3 + b4 + b5 := by omega
  apply hgoal_re
  · exact count_unaryIter_t_le v ctrl (regDrop rAddr) rAncHi _ h5 _ K_hi 0 _
      (fun hi w_c ↦ by dsimp only [DynamicCircuit.count]; split_ifs <;> simp)
  · exact le_of_eq (count_cswapSelectTree_t v (regTake rAddr) (qroamSlot rOut rTrash) anc _ _ _ _)
  · exact count_measureBatchUncompute_t_le v ((2 ^ r - 1) * w) rTrash _ _
      (fun mask ↦ count_phaseOracleSelectSwap_t_le v ctrl _ rOh _ _ _ _ _ _ _ K_pad _)
  · exact le_rfl
  · exact count_measureBatchUncompute_t_le v w rOut _ _
      (fun mask ↦ count_phaseOracleSelectSwap_t_le v ctrl _ rOh _ _ _ _ _ _ _ K _)

theorem count_qroamSelectSwap_toff (v : Var) {r dHi ru dHi_u w : ℕ}
    (hsplit : r + dHi = (ru + 1) + dHi_u) (hdu_le : dHi_u ≤ dHi)
    (ctrl : Wire n) (rAddr : QRegister (r + dHi) n)
    (rOut : QRegister w n) (rTrash : QRegister ((2 ^ r - 1) * w) n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncHi : QRegister dHi n) (anc : Wire n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20 h21)
    (K : ℕ) (table : ℕ → Fin w → ZMod 2) (P_mid : DynamicCircuit Var n) :
    (qroamSelectSwap v hsplit hdu_le ctrl rAddr rOut rTrash rOh rAncHi anc
        h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20 h21
        K table P_mid).count PrimitiveGate.TOFF = P_mid.count PrimitiveGate.TOFF := by
  unfold qroamSelectSwap
  simp only [DynamicCircuit.count]
  have hzero : ∀ a1 a2 a3 a4 a5 : ℕ,
      a1 = 0 → a2 = 0 → a3 = 0 → a5 = 0 → a1 + a2 + (a3 + (a4 + a5)) = a4 := by omega
  apply hzero
  · exact count_unaryIter_toff v ctrl (regDrop rAddr) rAncHi _ h5 _ _ 0 _
      (fun hi w_c ↦ by dsimp only [DynamicCircuit.count]; split_ifs <;> simp)
  · exact count_cswapSelectTree_toff v (regTake rAddr) (qroamSlot rOut rTrash) anc _ _ _ _
  · exact count_measureBatchUncompute_toff_zero v ((2 ^ r - 1) * w) rTrash _
      (fun mask ↦ count_phaseOracleSelectSwap_toff v ctrl _ rOh _ _ _ _ _ _ _ _ _)
  · exact count_measureBatchUncompute_toff_zero v w rOut _
      (fun mask ↦ count_phaseOracleSelectSwap_toff v ctrl _ rOh _ _ _ _ _ _ _ _ _)

/-- Clean-ancilla correctness of `qromBracket`. -/
theorem cleanSim_qromBracket [DecidableEq Var] (v : Var) {a ru dHi_u w : ℕ}
    (hsplit : a = (ru + 1) + dHi_u)
    (ctrl : Wire n) (rAddr : QRegister a n) (rOut : QRegister w n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncs : QRegister a n)
    (hca : ctrl ∉ rAddr.image) (hco : ctrl ∉ rOut.image)
    (hcoh : ctrl ∉ rOh.image) (hcanc : ctrl ∉ rAncs.image)
    (hao : rAddr.DisjointWires rOut) (haoh : rAddr.DisjointWires rOh)
    (haanc : rAddr.DisjointWires rAncs)
    (hooh : rOut.DisjointWires rOh) (hoanc : rOut.DisjointWires rAncs)
    (hohanc : rOh.DisjointWires rAncs)
    (K : ℕ) (table : ℕ → Fin w → ZMod 2)
    {P_mid : DynamicCircuit Var n} {U_mid : Unitary (2 ^ n)}
    (hmid : CleanSim v (rOh.concat rAncs hohanc) U_mid P_mid)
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
    let rRest := rOh.concat rAncs hohanc
    let h_or := disjoint_concat_right rOut rOh rAncs hohanc hooh hoanc
    let U_xOut := xorLoadUnitary rOut f_out hf_out
    CleanSim v (rOut.concat rRest h_or) (U_xOut * U_mid * U_xOut)
      (qromBracket v hsplit ctrl rAddr rOut rOh rAncs
        hca hco hcoh hcanc hao haoh haanc hooh hoanc hohanc K table P_mid) := by
  intro f_out hf_out rRest h_or U_xOut
  unfold qromBracket
  -- 1. Forward load CleanSim on rAncs -> rRest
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
    rw [hph, one_smul]
    apply congrArg ket; funext q
    unfold unaryTableFn
    by_cases hcond : β ctrl = 1 ∧ regNat rAddr β < K
    · rw [ite_eq_left hcond]; simp only [f_step, zero_add]
      by_cases hm : q ∈ rOut.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
        simp [xorLoadFn_apply_reg, f_out, hcond]
      · simp [xorLoadFn_apply_outside _ _ _ _ hm]
    · rw [ite_eq_right hcond]
      by_cases hm : q ∈ rOut.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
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
      exact ⟨Fin.natAdd (2 ^ (ru + 1)) i, QRegister.concat_apply_right rOh rAncs hohanc i⟩)
      hUxOut_comm_rest
  -- 2. Phase-oracle uncompute leaf CleanSim on rRest
  let rAddrU := castReg rAddr hsplit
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
  have hleaf : ∀ mask : Fin w → ZMod 2, CleanSim v rRest (maskPhaseUnitary f_out mask)
      (phaseOracleSelectSwap v ctrl rAddrU rOh rAncU hcaU hcoh hcancU haohU haancU hohancU K
        (fun x ↦ ∑ i : Fin w, mask i * table x i)) := by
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
          · simp) =
        maskPhaseUnitary f_out mask := by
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
      · exact ⟨Fin.castAdd a i, by simp [rRest, QRegister.concat_apply_left]⟩
      · exact ⟨Fin.natAdd (2 ^ (ru + 1)) (Fin.cast (show dHi_u + (a - dHi_u) =
          a by omega) (Fin.castAdd _ j)),
          by simp [rRest, rAncU, QRegister.concat_apply_right, regTake, castReg]; rfl⟩)
      hcomm_ph
  exact CleanSim.measureBatch_bracket v rOut rRest h_or f_out hf_out
    hload_rest hmid hcomm_out _ hleaf


/-- Clean-ancilla correctness of early-release `qroamSelectSwap` with an optional extra clean
register `rExtra` untouched by QROAM and handed to `P_mid` as part of its clean scratch pool! -/
theorem cleanSim_qroamSelectSwap_extra [DecidableEq Var] (v : Var) {r dHi ru dHi_u w extra : ℕ}
    (hsplit : r + dHi = (ru + 1) + dHi_u) (hdu_le : dHi_u ≤ dHi)
    (ctrl : Wire n) (rAddr : QRegister (r + dHi) n)
    (rOut : QRegister w n) (rTrash : QRegister ((2 ^ r - 1) * w) n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncHi : QRegister dHi n) (anc : Wire n)
    (rExtra : QRegister extra n)
    (hca : ctrl ∉ rAddr.image) (hco : ctrl ∉ rOut.image) (hct : ctrl ∉ rTrash.image)
    (hcoh : ctrl ∉ rOh.image) (hcah : ctrl ∉ rAncHi.image) (hcanc : ctrl ≠
      anc) (hcex : ctrl ∉ rExtra.image)
    (hao : rAddr.DisjointWires rOut) (hat : rAddr.DisjointWires rTrash)
    (haoh : rAddr.DisjointWires rOh) (haah : rAddr.DisjointWires rAncHi) (haanc : anc ∉ rAddr.image)
    (_haex : rAddr.DisjointWires rExtra)
    (hot : rOut.DisjointWires rTrash) (hooh : rOut.DisjointWires rOh)
    (hoah : rOut.DisjointWires rAncHi) (hoanc : anc ∉ rOut.image) (hoex : rOut.DisjointWires rExtra)
    (htoh : rTrash.DisjointWires rOh) (htah : rTrash.DisjointWires rAncHi)
      (htanc : anc ∉ rTrash.image)
    (htex : rTrash.DisjointWires rExtra)
    (hohah : rOh.DisjointWires rAncHi) (hohanc : anc ∉ rOh.image) (hohex : rOh.DisjointWires rExtra)
    (hahanc : anc ∉ rAncHi.image) (hahex : rAncHi.DisjointWires rExtra)
      (hancex : anc ∉ rExtra.image)
    (K : ℕ) (table : ℕ → Fin w → ZMod 2)
    {P_mid : DynamicCircuit Var n} {U_mid : Unitary (2 ^ n)}
    (hmid :
      let h_ah_s : rAncHi.DisjointWires (QRegister.singleton anc) := by
        rw [QRegister.disjoint_iff]; intro i j
        have hj : QRegister.singleton anc j = anc := rfl
        rw [hj]; exact (QRegister.ne_apply_of_not_mem_image rAncHi anc hahanc i).symm
      let rAA := rAncHi.concat (QRegister.singleton anc) h_ah_s
      let h_oh_aa : rOh.DisjointWires rAA :=
        disjoint_concat_right rOh rAncHi (QRegister.singleton anc) h_ah_s hohah (by
          rw [QRegister.disjoint_iff]; intro i _j
          exact (QRegister.ne_apply_of_not_mem_image rOh anc hohanc i).symm)
      let rRest0 := rOh.concat rAA h_oh_aa
      let h_r0_ex : rRest0.DisjointWires rExtra :=
        QRegister.disjoint_comm.mp (disjoint_concat_right rExtra rOh rAA h_oh_aa
          (QRegister.disjoint_comm.mp hohex)
          (disjoint_concat_right rExtra rAncHi (QRegister.singleton anc) h_ah_s
            (QRegister.disjoint_comm.mp hahex) (by
            rw [QRegister.disjoint_iff]; intro i _j
            exact (QRegister.ne_apply_of_not_mem_image rExtra anc hancex i).symm)))
      let rRest := rRest0.concat rExtra h_r0_ex
      let h_tr : rTrash.DisjointWires rRest :=
        disjoint_concat_right rTrash rRest0 rExtra h_r0_ex
          (disjoint_concat_right rTrash rOh rAA h_oh_aa htoh
            (disjoint_concat_right rTrash rAncHi (QRegister.singleton anc) h_ah_s htah (by
              rw [QRegister.disjoint_iff]; intro i _j
              exact (QRegister.ne_apply_of_not_mem_image rTrash anc htanc i).symm)))
          htex
      CleanSim v (rTrash.concat rRest h_tr) U_mid P_mid)
    (hcomm_out :
      let f_out : BitAssignment n → Fin w → ZMod 2 := fun β ↦
        if β ctrl = 1 ∧ regNat rAddr β < K then table (regNat rAddr β) else 0
      have hf_out : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f_out β₁ = f_out β₂ := by
        intro β₁ β₂ heq
        have hc : β₁ ctrl = β₂ ctrl := heq ctrl hco
        have hr : regNat rAddr β₁ = regNat rAddr β₂ := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits (r + dHi)).symm; funext i
          exact heq (rAddr i) (hao.apply_not_mem_right i)
        simp only [f_out, hc, hr]
      let U_xOut := xorLoadUnitary rOut f_out hf_out
      (U_xOut * U_mid * U_xOut).1 * rOut.basisOutcomeProjector 0 =
        rOut.basisOutcomeProjector 0 * (U_xOut * U_mid * U_xOut).1) :
    let h_ah_s : rAncHi.DisjointWires (QRegister.singleton anc) := by
      rw [QRegister.disjoint_iff]; intro i _j
      exact (QRegister.ne_apply_of_not_mem_image rAncHi anc hahanc i).symm
    let rAA := rAncHi.concat (QRegister.singleton anc) h_ah_s
    let h_oh_aa : rOh.DisjointWires rAA :=
      disjoint_concat_right rOh rAncHi (QRegister.singleton anc) h_ah_s hohah (by
        rw [QRegister.disjoint_iff]; intro i _j
        exact (QRegister.ne_apply_of_not_mem_image rOh anc hohanc i).symm)
    let rRest0 := rOh.concat rAA h_oh_aa
    let h_r0_ex : rRest0.DisjointWires rExtra :=
      QRegister.disjoint_comm.mp (disjoint_concat_right rExtra rOh rAA h_oh_aa
        (QRegister.disjoint_comm.mp hohex)
        (disjoint_concat_right rExtra rAncHi (QRegister.singleton anc) h_ah_s
          (QRegister.disjoint_comm.mp hahex) (by
          rw [QRegister.disjoint_iff]; intro i _j
          exact (QRegister.ne_apply_of_not_mem_image rExtra anc hancex i).symm)))
    let rRest := rRest0.concat rExtra h_r0_ex
    let h_tr : rTrash.DisjointWires rRest :=
      disjoint_concat_right rTrash rRest0 rExtra h_r0_ex
        (disjoint_concat_right rTrash rOh rAA h_oh_aa htoh
          (disjoint_concat_right rTrash rAncHi (QRegister.singleton anc) h_ah_s htah (by
            rw [QRegister.disjoint_iff]; intro i _j
            exact (QRegister.ne_apply_of_not_mem_image rTrash anc htanc i).symm)))
        htex
    let rTR := rTrash.concat rRest h_tr
    let h_or : rOut.DisjointWires rRest :=
      disjoint_concat_right rOut rRest0 rExtra h_r0_ex
        (disjoint_concat_right rOut rOh rAA h_oh_aa hooh
          (disjoint_concat_right rOut rAncHi (QRegister.singleton anc) h_ah_s hoah (by
            rw [QRegister.disjoint_iff]; intro i _j
            exact (QRegister.ne_apply_of_not_mem_image rOut anc hoanc i).symm)))
        hoex
    let h_o_tr := disjoint_concat_right rOut rTrash rRest h_tr hot h_or
    let f_out : BitAssignment n → Fin w → ZMod 2 := fun β ↦
      if β ctrl = 1 ∧ regNat rAddr β < K then table (regNat rAddr β) else 0
    have hf_out : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f_out β₁ = f_out β₂ := by
      intro β₁ β₂ heq
      have hc : β₁ ctrl = β₂ ctrl := heq ctrl hco
      have hr : regNat rAddr β₁ = regNat rAddr β₂ := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits (r + dHi)).symm; funext i
        exact heq (rAddr i) (hao.apply_not_mem_right i)
      simp only [f_out, hc, hr]
    let U_xOut := xorLoadUnitary rOut f_out hf_out
    CleanSim v (rOut.concat rTR h_o_tr) (U_xOut * U_mid * U_xOut)
      (qroamSelectSwap v hsplit hdu_le ctrl rAddr rOut rTrash rOh rAncHi anc
        hca hco hct hcoh hcah hcanc hao hat haoh haah haanc hot hooh hoah hoanc
        htoh htah htanc hohah hohanc hahanc K table P_mid) := by
  intro h_ah_s rAA h_oh_aa rRest0 h_r0_ex rRest h_tr rTR h_or h_o_tr f_out hf_out U_xOut
  unfold qroamSelectSwap
  let slots := qroamSlot rOut rTrash
  let hs_disj := qroamSlot_disjoint rOut rTrash hot
  let rLo := regTake rAddr
  let rHi := regDrop rAddr
  let κ := 2 ^ r
  let K_hi := (K + κ - 1) / κ
  let K_pad := K_hi * κ
  let f_trash : BitAssignment n → Fin ((2 ^ r - 1) * w) → ZMod 2 := fun β t_idx ↦
    if hw : w = 0 then 0
    else
      let hi := regNat rAddr β / κ
      let lo := regNat rAddr β % κ
      let j : Fin κ := ⟨t_idx.val / w + 1, by
        have h1 := t_idx.isLt
        have hpos : 0 < w := by omega
        have hq : t_idx.val / w < 2 ^ r - 1 := (Nat.div_lt_iff_lt_mul hpos).mpr h1
        have hp := Nat.two_pow_pos r; omega⟩
      let i : Fin w := ⟨t_idx.val % w, Nat.mod_lt _ (by omega)⟩
      let entry := hi * κ + (treePerm (r := r) lo j).val
      if β ctrl = 1 ∧ hi < K_hi ∧ entry < K then table entry i else 0
  have hf_trash : ∀ β₁ β₂, (∀ q, q ∉ rTrash.image → β₁ q = β₂ q) → f_trash β₁ = f_trash β₂ := by
    intro β₁ β₂ heq
    have hc : β₁ ctrl = β₂ ctrl := heq ctrl hct
    have hr : regNat rAddr β₁ = regNat rAddr β₂ := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits (r + dHi)).symm; funext i
      exact heq (rAddr i) (hat.apply_not_mem_right i)
    funext t_idx; simp only [f_trash, hc, hr]
  have hs_not_mem : ∀ (q : Wire n), q ∉ rOut.image → q ∉ rTrash.image →
      ∀ j : Fin κ, q ∉ (slots j).image := fun q hqo hqt j hm ↦ by
    rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
    by_cases h0 : j.val = 0
    · simp only [slots, qroamSlot, dite_eq_left h0] at hi
      exact hqo ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
    · simp only [slots, qroamSlot, dite_eq_right h0] at hi
      exact hqt ((QRegister.mem_image _ _).mpr ⟨_, hi⟩)
  -- 1. Forward P_unary CleanSim on rAncHi -> rRest
  let f_step : ℕ → BitAssignment n → BitAssignment n := fun hi β ↦
    xorSlotsFn slots (fun j ↦ if hi * κ + j.val < K then table (hi * κ + j.val) else 0) β
  have h_unary_anc := cleanSim_unaryIter_monomial v ctrl rHi rAncHi
    (fun hm ↦ hca (by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, hi⟩; exact ⟨Fin.natAdd r i, hi⟩))
    hcah
    (by rw [QRegister.disjoint_iff]; intro i j; exact haah.ne (Fin.natAdd r i) j)
    K_hi 0
    (fun hi w_c ↦ if hw : ∀ j, w_c ∉ (slots j).image then
      xorSlotsCirc w_c slots hw (fun j ↦ if hi * κ + j.val < K then table (hi * κ + j.val) else 0)
    else .identity)
    f_step (fun hi β ↦ xorSlotsFn_invol slots hs_disj _ β)
    (fun _ _ ↦ (1 : ℂ)) (fun _ _ ↦ by simp)
    (fun hi β ↦ xorSlotsFn_apply_other slots _ _ _ (hs_not_mem ctrl hco hct))
    (fun hi β i ↦ xorSlotsFn_apply_other slots _ _ _
      (hs_not_mem (rHi i) (hao.apply_not_mem_right (Fin.natAdd r i)) (hat.apply_not_mem_right
        (Fin.natAdd r i))))
    (fun hi β i ↦ xorSlotsFn_apply_other slots _ _ _
      (hs_not_mem (rAncHi i) (hoah.apply_not_mem_left i) (htah.apply_not_mem_left i)))
    (fun _ _ ↦ rfl) (fun _ _ _ ↦ rfl) (fun _ _ _ _ ↦ rfl) (fun _ _ _ _ ↦ rfl)
    (fun hi β b q hq ↦ by
      by_cases hm : ∃ j : Fin κ, ∃ i : Fin w, slots j i = q
      · rcases hm with ⟨j, i, rfl⟩
        simp only [f_step, xorSlotsFn_apply_slot slots hs_disj, Function.update_of_ne hq]
      · have hnot : ∀ j, q ∉ (slots j).image := fun j hmem ↦ by
          rw [QRegister.mem_image] at hmem; rcases hmem with ⟨i, hi'⟩; exact hm ⟨j, i, hi'⟩
        simp only [f_step, xorSlotsFn_apply_other slots _ _ _ hnot, Function.update_of_ne hq])
    (fun hi β i b q hq ↦ by
      by_cases hm : ∃ j : Fin κ, ∃ i' : Fin w, slots j i' = q
      · rcases hm with ⟨j, i', rfl⟩
        simp only [f_step, xorSlotsFn_apply_slot slots hs_disj, Function.update_of_ne hq]
      · have hnot : ∀ j, q ∉ (slots j).image := fun j hmem ↦ by
          rw [QRegister.mem_image] at hmem; rcases hmem with ⟨i', hi'⟩; exact hm ⟨j, i', hi'⟩
        simp only [f_step, xorSlotsFn_apply_other slots _ _ _ hnot, Function.update_of_ne hq])
    (fun hi β i b q hq ↦ by
      by_cases hm : ∃ j : Fin κ, ∃ i' : Fin w, slots j i' = q
      · rcases hm with ⟨j, i', rfl⟩
        simp only [f_step, xorSlotsFn_apply_slot slots hs_disj, Function.update_of_ne hq]
      · have hnot : ∀ j, q ∉ (slots j).image := fun j hmem ↦ by
          rw [QRegister.mem_image] at hmem; rcases hmem with ⟨i', hi'⟩; exact hm ⟨j, i', hi'⟩
        simp only [f_step, xorSlotsFn_apply_other slots _ _ _ hnot, Function.update_of_ne hq])
    (fun hi w_c β hw_mem ↦ by
      have hnot : ∀ j, w_c ∉ (slots j).image := by
        rcases hw_mem with rfl | hm
        · exact hs_not_mem w_c hco hct
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
          exact hs_not_mem (rAncHi i) (hoah.apply_not_mem_left i) (htah.apply_not_mem_left i)
      simp only [dite_eq_left hnot, ket_xorSlotsCirc w_c slots hnot hs_disj, one_smul, f_step])
  let U_unary := unaryTableUnitary ctrl rHi K_hi 0 f_step
    (fun hi β ↦ xorSlotsFn_invol slots hs_disj _ β)
    (fun hi β ↦ xorSlotsFn_apply_other slots _ _ _ (hs_not_mem ctrl hco hct))
    (fun hi β i ↦ xorSlotsFn_apply_other slots _ _ _
      (hs_not_mem (rHi i) (hao.apply_not_mem_right (Fin.natAdd r i)) (hat.apply_not_mem_right
        (Fin.natAdd r i))))
    (fun _ _ ↦ 1) (fun _ _ ↦ by simp)
  have hU_unary_comm_rest : U_unary.1 * rRest.basisOutcomeProjector 0 =
      rRest.basisOutcomeProjector 0 * U_unary.1 := by
    apply comm_projector_of_ket; intro β
    dsimp only [U_unary, unaryTableUnitary]
    rw [monomialUnitary_mulVec_ket]
    have hph : ∀ γ, unaryTablePhase ctrl rHi K_hi 0 (fun _ _ ↦ (1 : ℂ)) γ = 1 := fun γ ↦ by
      unfold unaryTablePhase; split_ifs <;> rfl
    rw [hph, one_smul, ket_reg_projector_zero]
    have hbit : ∀ i, unaryTableFn ctrl rHi K_hi 0 f_step β (rRest i) = β (rRest i) := fun i ↦ by
      unfold unaryTableFn; split_ifs
      · exact xorSlotsFn_apply_other slots _ _ _
          (hs_not_mem (rRest i) (h_or.apply_not_mem_left i) (h_tr.apply_not_mem_left i))
      · rfl
    simp [hbit]
  have h_unary_rest : CleanSim v rRest U_unary _ :=
    h_unary_anc.expand_anc (fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
      refine ⟨Fin.castAdd extra (Fin.natAdd (2 ^ (ru + 1)) (Fin.castAdd 1 i)), ?_⟩
      simp [rRest, rRest0, rAA, QRegister.concat_apply_right, QRegister.concat_apply_left])
      hU_unary_comm_rest
  -- 2. Forward P_tree CleanSim on singleton anc -> rRest
  have h_tree_s := cleanSim_cswapSelectTree v rLo slots anc
    (fun hm ↦ haanc (by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, hi⟩; exact ⟨Fin.castAdd dHi i, hi⟩))
    (fun j ↦ by
      rw [QRegister.disjoint_iff]; intro i q
      by_cases h0 : j.val = 0
      · simp only [slots, qroamSlot, dite_eq_left h0]; exact hao.ne (Fin.castAdd dHi i) q
      · simp only [slots, qroamSlot, dite_eq_right h0]; exact hat.ne (Fin.castAdd dHi i) _)
    (fun j ↦ hs_not_mem anc hoanc htanc j) hs_disj
  let U_tree := cswapSelectTreeUnitary rLo slots
    (fun j ↦ by
      rw [QRegister.disjoint_iff]; intro i q
      by_cases h0 : j.val = 0
      · simp only [slots, qroamSlot, dite_eq_left h0]; exact hao.ne (Fin.castAdd dHi i) q
      · simp only [slots, qroamSlot, dite_eq_right h0]; exact hat.ne (Fin.castAdd dHi i) _)
    hs_disj
  have hU_tree_comm_rest : U_tree.1 * rRest.basisOutcomeProjector 0 =
      rRest.basisOutcomeProjector 0 * U_tree.1 := by
    apply comm_projector_of_ket; intro β
    rw [cswapSelectTreeUnitary_mulVec_ket, ket_reg_projector_zero]
    have hbit : ∀ i, slotPermFn slots (treePerm (regNat rLo β)) β (rRest i) = β (rRest i) := fun i ↦
      slotPermFn_apply_other slots _ _ _
        (hs_not_mem (rRest i) (h_or.apply_not_mem_left i) (h_tr.apply_not_mem_left i))
    simp [hbit]
  have h_tree_rest : CleanSim v rRest U_tree _ :=
    h_tree_s.expand_anc (fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
      refine ⟨Fin.castAdd extra (Fin.natAdd (2 ^ (ru + 1)) (Fin.natAdd dHi i)), ?_⟩
      simp [rRest, rRest0, rAA, QRegister.concat_apply_right, QRegister.concat_apply_left])
      hU_tree_comm_rest
  have hload_rest := h_unary_rest.seq h_tree_rest
  -- 3. Agreement of (U_tree * U_unary) with (U_xTrash * U_xOut) on |0⟩_{rAll}
  let rAll := rOut.concat rTR h_o_tr
  have hload_eq : (U_tree * U_unary).1 * rAll.basisOutcomeProjector 0 =
      (xorLoadUnitary rTrash f_trash hf_trash * U_xOut).1 * rAll.basisOutcomeProjector 0 := by
    apply matrix_ext_ket; intro β
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases hall : ∀ i, β (rAll i) = 0
    · rw [ite_eq_left hall]
      have hout0 : ∀ i : Fin w, β (rOut i) = 0 := fun i ↦ by
        simpa [rAll, QRegister.concat_apply_left] using hall (Fin.castAdd _ i)
      have htrash0 : ∀ i : Fin ((2 ^ r - 1) * w), β (rTrash i) = 0 := fun i ↦ by
        have := hall (Fin.natAdd w (Fin.castAdd _ i))
        simpa [rAll, rTR, QRegister.concat_apply_right, QRegister.concat_apply_left] using this
      have hslot0 : ∀ (j : Fin κ) (i : Fin w), β (slots j i) = 0 := fun j i ↦ by
        by_cases h0 : j.val = 0
        · simp only [slots, qroamSlot, dite_eq_left h0]; exact hout0 i
        · simp only [slots, qroamSlot, dite_eq_right h0]; exact htrash0 _
      dsimp only [U_unary, unaryTableUnitary, U_xOut, xorLoadUnitary]
      rw [monomialUnitary_mulVec_ket]
      have hph : ∀ γ, unaryTablePhase ctrl rHi K_hi 0 (fun _ _ ↦ (1 : ℂ)) γ = 1 := fun γ ↦ by
        unfold unaryTablePhase; split_ifs <;> rfl
      rw [hph, one_smul, cswapSelectTreeUnitary_mulVec_ket, involUnitary_mulVec_ket,
        involUnitary_mulVec_ket]
      have hlo_eq : regNat rLo β = regNat rAddr β % κ := regNat_take rAddr β
      have hhi_eq : regNat rHi β = regNat rAddr β / κ := regNat_drop rAddr β
      have hlo_post : regNat rLo (unaryTableFn ctrl rHi K_hi 0 f_step β) = regNat rLo β := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits r).symm; funext i
        unfold unaryTableFn; split_ifs
        · exact xorSlotsFn_apply_other slots _ _ _
            (hs_not_mem (rLo i) (hao.apply_not_mem_right (Fin.castAdd dHi i))
              (hat.apply_not_mem_right (Fin.castAdd dHi i)))
        · rfl
      rw [hlo_post]
      have hf_trash_eq : f_trash (xorLoadFn rOut f_out β) = f_trash β := by
        funext t_idx
        have hc : xorLoadFn rOut f_out β ctrl = β ctrl := xorLoadFn_apply_outside _ _ _ _ hco
        have hr : regNat rAddr (xorLoadFn rOut f_out β) = regNat rAddr β := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits (r + dHi)).symm; funext i
          exact xorLoadFn_apply_outside _ _ _ _ (hao.apply_not_mem_right i)
        simp only [f_trash, hc, hr]
      apply congrArg ket; funext q
      by_cases hqo : q ∈ rOut.image
      · rw [QRegister.mem_image] at hqo; rcases hqo with ⟨i, rfl⟩
        have hq0 : rOut i = slots ⟨0, Nat.two_pow_pos r⟩ i := by simp [slots, qroamSlot]
        rw [hq0, slotPermFn_apply_slot slots hs_disj, ← hq0]
        rw [xorLoadFn_apply_outside rTrash f_trash _ _ (hot.apply_not_mem_right i),
          xorLoadFn_apply_reg, hout0 i, zero_add]
        have htp0 : (treePerm (r := r) (regNat rLo β) ⟨0, Nat.two_pow_pos r⟩).val = regNat rLo β :=
          by
          rw [treePerm_zero, Nat.mod_eq_of_lt (regNat_lt rLo β)]
        have hentry : regNat rHi β * κ + (treePerm (r := r) (regNat rLo β) ⟨0,
          Nat.two_pow_pos r⟩).val =
            regNat rAddr β := by
          rw [htp0, hhi_eq, hlo_eq]; dsimp only [κ]; rw [mul_comm]; exact Nat.div_add_mod _ _
        unfold unaryTableFn
        by_cases hc : β ctrl = 1
        · by_cases hlt : regNat rAddr β < K
          · have hhi_lt : regNat rHi β < K_hi := by
              have hpos : 0 < κ := Nat.two_pow_pos r
              have hdiv := Nat.div_add_mod (regNat rAddr β) κ
              rw [mul_comm κ] at hdiv
              have h1 : (regNat rHi β + 1) * κ ≤ K + κ - 1 := by
                rw [add_mul, one_mul, hhi_eq]; omega
              have h2 : regNat rHi β + 1 ≤ (K + κ - 1) / κ := (Nat.le_div_iff_mul_le hpos).mpr h1
              omega
            rw [ite_eq_left ⟨hc, hhi_lt⟩]; simp only [f_step, zero_add]
            rw [xorSlotsFn_apply_slot slots hs_disj, hslot0, zero_add, hentry, ite_eq_left hlt]
            simp [f_out, hc, hlt]
          · by_cases hhi_lt : regNat rHi β < K_hi
            · rw [ite_eq_left ⟨hc, hhi_lt⟩]; simp only [f_step, zero_add]
              rw [xorSlotsFn_apply_slot slots hs_disj, hslot0, zero_add, hentry, ite_eq_right hlt]
              simp [f_out, hc, hlt]
            · rw [ite_eq_right (fun h ↦ hhi_lt h.2), hslot0]; simp [f_out, hc, hlt]
        · rw [ite_eq_right (fun h ↦ hc h.1), hslot0]; simp [f_out, hc]
      · by_cases hqt : q ∈ rTrash.image
        · rw [QRegister.mem_image] at hqt; rcases hqt with ⟨t_idx, rfl⟩
          have hw : w ≠ 0 := by intro h0; have := t_idx.isLt; subst h0; simp at this
          have hpos : 0 < w := Nat.pos_of_ne_zero hw
          let j : Fin κ := ⟨t_idx.val / w + 1, by
            have hq : t_idx.val / w < 2 ^ r - 1 := (Nat.div_lt_iff_lt_mul hpos).mpr t_idx.isLt
            have hp := Nat.two_pow_pos r; change t_idx.val / w + 1 < 2 ^ r; omega⟩
          let i : Fin w := ⟨t_idx.val % w, Nat.mod_lt _ hpos⟩
          have hq_slot : rTrash t_idx = slots j i := by
            have hne0 : j.val ≠ 0 := Nat.succ_ne_zero _
            simp only [slots, qroamSlot, dite_eq_right hne0]
            apply congrArg rTrash.wires; apply Fin.ext
            have hdiv := Nat.div_add_mod t_idx.val w
            rw [mul_comm w] at hdiv
            simpa [j, i] using hdiv.symm
          rw [hq_slot, slotPermFn_apply_slot slots hs_disj, ← hq_slot]
          rw [xorLoadFn_apply_reg, xorLoadFn_apply_outside rOut f_out _ _ hqo,
            htrash0 t_idx, zero_add, hf_trash_eq]
          simp only [f_trash, dite_eq_right hw, ← hhi_eq, ← hlo_eq]
          unfold unaryTableFn
          by_cases hcond : β ctrl = 1 ∧ regNat rHi β < K_hi
          · rw [ite_eq_left hcond]; simp only [f_step, zero_add]
            rw [xorSlotsFn_apply_slot slots hs_disj, hslot0, zero_add]
            by_cases he : regNat rHi β * κ + (treePerm (r := r) (regNat rLo β) j).val < K
            · simp [hcond.1, hcond.2, he, j, i]
            · simp [hcond.1, hcond.2, he, j, i]
          · rw [ite_eq_right hcond, hslot0]
            have hnot_all : ¬ (β ctrl = 1 ∧ regNat rHi β < K_hi ∧
                regNat rHi β * κ + (treePerm (r := r) (regNat rLo β) j).val < K) :=
              fun h ↦ hcond ⟨h.1, h.2.1⟩
            simp [hnot_all, j]
        · have hnot_s := hs_not_mem q hqo hqt
          rw [slotPermFn_apply_other slots _ _ _ hnot_s,
            xorLoadFn_apply_outside rTrash _ _ _ hqt,
            xorLoadFn_apply_outside rOut _ _ _ hqo]
          unfold unaryTableFn; split_ifs
          · exact xorSlotsFn_apply_other slots _ _ _ hnot_s
          · rfl
    · rw [ite_eq_right hall]; simp only [Matrix.mulVec_zero]
  -- 4. leaf_trash CleanSim on rRest & leaf_out CleanSim on rTR
  let rAddrU := castReg rAddr hsplit
  let rAncU := regTake (castReg rAncHi (show dHi = dHi_u + (dHi - dHi_u) by omega))
  have hcaU : ctrl ∉ rAddrU.image := by simpa [rAddrU] using hca
  have hcancU : ctrl ∉ rAncU.image := fun hm ↦ hcah (by
    rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, hi⟩
    exact ⟨Fin.cast (show dHi_u + (dHi - dHi_u) = dHi by omega) (Fin.castAdd _ i), hi⟩)
  have haohU : rAddrU.DisjointWires rOh := by
    rw [QRegister.disjoint_iff]; intro i j; exact haoh.ne (Fin.cast hsplit.symm i) j
  have haancU : rAddrU.DisjointWires rAncU := by
    rw [QRegister.disjoint_iff]; intro i j
    exact haah.ne (Fin.cast hsplit.symm i) (Fin.cast (show dHi_u + (dHi - dHi_u) =
      dHi by omega) (Fin.castAdd _ j))
  have hohancU : rOh.DisjointWires rAncU := by
    rw [QRegister.disjoint_iff]; intro i j
    exact hohah.ne i (Fin.cast (show dHi_u + (dHi - dHi_u) = dHi by omega) (Fin.castAdd _ j))
  let phaseTrash : (Fin ((2 ^ r - 1) * w) → ZMod 2) → ℕ → ZMod 2 := fun mask idx ↦
    if hw : w = 0 then 0
    else
      let hi := idx / κ
      let lo := idx % κ
      ∑ t_idx : Fin ((2 ^ r - 1) * w),
        let j : Fin κ := ⟨t_idx.val / w + 1, by
          have h1 := t_idx.isLt
          have hpos : 0 < w := by omega
          have hq : t_idx.val / w < 2 ^ r - 1 := (Nat.div_lt_iff_lt_mul hpos).mpr h1
          have hp := Nat.two_pow_pos r; omega⟩
        let i : Fin w := ⟨t_idx.val % w, Nat.mod_lt _ (by omega)⟩
        let entry := hi * κ + (treePerm (r := r) lo j).val
        mask t_idx * (if entry < K then table entry i else 0)
  have hleaf_trash : ∀ mask : Fin ((2 ^ r - 1) * w) → ZMod 2,
      CleanSim v rRest (maskPhaseUnitary f_trash mask)
        (phaseOracleSelectSwap v ctrl rAddrU rOh rAncU
          hcaU hcoh hcancU haohU haancU hohancU K_pad (phaseTrash mask)) := by
    intro mask
    have hpo := cleanSim_phaseOracleSelectSwap v ctrl rAddrU rOh rAncU
      hcaU hcoh hcancU haohU haancU hohancU K_pad (phaseTrash mask)
    have hph_eq : diagPhaseUnitary (fun β ↦
        if β ctrl = 1 ∧ regNat rAddrU β <
          K_pad then bitSign (phaseTrash mask (regNat rAddrU β)) else 1)
        (fun β ↦ by
          split_ifs
          · rcases bit_cases (phaseTrash mask (regNat rAddrU β)) with h | h <;> simp [h, bitSign]
          · simp) =
        maskPhaseUnitary f_trash mask := by
      apply unitary_ext_ket; intro β
      rw [maskPhaseUnitary, diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket,
        show regNat rAddrU β = regNat rAddr β from regNat_castReg rAddr hsplit β]
      have hiff_pad : regNat rAddr β < K_pad ↔ regNat rAddr β / κ < K_hi := by
        dsimp only [K_pad]
        exact (Nat.div_lt_iff_lt_mul (Nat.two_pow_pos r)).symm
      by_cases hw : w = 0
      · simp [f_trash, phaseTrash, hw, bitSign]
      · by_cases hc : β ctrl = 1
        · by_cases hhi : regNat rAddr β / κ < K_hi
          · rw [ite_eq_left ⟨hc, hiff_pad.mpr hhi⟩]; congr 2;
            simp only [phaseTrash, dite_eq_right hw]
            refine Finset.sum_congr rfl fun t_idx _ ↦ ?_
            simp [f_trash, dite_eq_right hw, hc, hhi]
          · rw [ite_eq_right (fun h ↦ hhi (hiff_pad.mp h.2))]
            have h0 : ∑ t_idx, mask t_idx * f_trash β t_idx = 0 :=
              Finset.sum_eq_zero fun t_idx _ ↦ by simp [f_trash, dite_eq_right hw, hc, hhi]
            rw [h0]; simp [bitSign]
        · rw [ite_eq_right (fun h ↦ hc h.1)]
          have h0 : ∑ t_idx, mask t_idx * f_trash β t_idx = 0 :=
            Finset.sum_eq_zero fun t_idx _ ↦ by simp [f_trash, dite_eq_right hw, hc]
          rw [h0]; simp [bitSign]
    rw [hph_eq] at hpo
    have hcomm_ph : (maskPhaseUnitary f_trash mask).1 * rRest.basisOutcomeProjector 0 =
        rRest.basisOutcomeProjector 0 * (maskPhaseUnitary f_trash mask).1 := by
      apply comm_projector_of_ket; intro β
      rw [maskPhaseUnitary, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, ket_reg_projector_zero]
      split_ifs <;> simp
    exact hpo.expand_anc (fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨idx, rfl⟩
      refine Fin.addCases (fun i ↦ ?_) (fun j ↦ ?_) idx
      · exact ⟨Fin.castAdd extra (Fin.castAdd _ i), by simp [rRest, rRest0,
          QRegister.concat_apply_left]⟩
      · exact ⟨Fin.castAdd extra (Fin.natAdd (2 ^ (ru + 1)) (Fin.castAdd 1
            (Fin.cast (show dHi_u + (dHi - dHi_u) = dHi by omega) (Fin.castAdd _ j)))),
          by simp [rRest, rRest0, rAA, rAncU, QRegister.concat_apply_right,
            QRegister.concat_apply_left, regTake, castReg]; rfl⟩)
      hcomm_ph
  have hleaf_out : ∀ mask : Fin w → ZMod 2,
      CleanSim v rTR (maskPhaseUnitary f_out mask)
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
          · simp) =
        maskPhaseUnitary f_out mask := by
      apply unitary_ext_ket; intro β
      rw [maskPhaseUnitary, diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket,
        show regNat rAddrU β = regNat rAddr β from regNat_castReg rAddr hsplit β]
      by_cases hcond : β ctrl = 1 ∧ regNat rAddr β < K <;> simp [f_out, hcond, bitSign]
    rw [hph_eq] at hpo
    have hcomm_ph : (maskPhaseUnitary f_out mask).1 * rTR.basisOutcomeProjector 0 =
        rTR.basisOutcomeProjector 0 * (maskPhaseUnitary f_out mask).1 := by
      apply comm_projector_of_ket; intro β
      rw [maskPhaseUnitary, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, ket_reg_projector_zero]
      split_ifs <;> simp
    exact hpo.expand_anc (fun q hm ↦ by
      rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨idx, rfl⟩
      refine Fin.addCases (fun i ↦ ?_) (fun j ↦ ?_) idx
      · exact ⟨Fin.natAdd ((2 ^ r - 1) * w) (Fin.castAdd extra (Fin.castAdd _ i)),
          by simp [rTR, rRest, rRest0, QRegister.concat_apply_right, QRegister.concat_apply_left]⟩
      · exact ⟨Fin.natAdd ((2 ^ r - 1) * w) (Fin.castAdd extra (Fin.natAdd (2 ^ (ru +
          1)) (Fin.castAdd 1
            (Fin.cast (show dHi_u + (dHi - dHi_u) = dHi by omega) (Fin.castAdd _ j))))),
          by simp [rTR, rRest, rRest0, rAA, rAncU, QRegister.concat_apply_right,
            QRegister.concat_apply_left, regTake, castReg]; rfl⟩)
      hcomm_ph
  exact CleanSim.measureBatch_earlyRelease_bracket v rOut rTrash rRest h_tr hot h_or
    f_out hf_out f_trash hf_trash hload_rest hmid hload_eq hcomm_out _ hleaf_trash _ hleaf_out

end QROAMSelectSwap

end QuantumComputation.Specs.THC
