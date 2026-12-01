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

public import QuantumComputationDiscoveries.Primitives.THCFactorization.Solution.AncillaUtils

/-!
# Clean-Room `0`-`TOFF` Arithmetic, Phase-Gradient Kickback, Unary QROM, and SelectSwap QROAM

Every primitive in this module uses `0` `PrimitiveGate.TOFF` gates (via `DynamicCircuit.andCompute`
/ `andUncompute` / `jonesToffoli`) and is verified via `CleanSim`:

1. `cswap` & `cswapReg`: controlled swap (`4` `T` per bit, `1` reused clean ancilla).
2. `mcxAcc`, `mcxLadder`, `mczLadder`: multi-controlled `X`/`Z` (`4 * (k - 1)` `T`).
3. `regNat`, `gidneyAdd`, `phaseGradient_add_eigenstate`: Gidney (2018) ripple-carry adder
   mod `2^b` (`4 * (b - 1)` `T`) and exact phase-gradient kickback.
4. `ltReg` & `ltConst`: carry-out comparators (`≤ 4 * w` `T`).
5. `unaryIter`: total unary-iteration QROM (`≤ 4 * (bound - 1 + d)` `T`, `0` `TOFF`).
6. `oneHotBracket`: `0`-`T`-uncompute binary one-hot decoder (`4 * (2^r - 2)` `T`).
-/

@[expose] public section

open Operator Matrix QProg HermitianMat
open scoped Matrix ComplexOrder MatrixOrder Circuit.Notation Real

namespace QuantumComputation.Specs.THC

section GateCountHelpers

variable {n : ℕ}

theorem count_cnot_t (c t : Wire n) (h : c ≠ t) :
    (Circuit.CNOT c t h).count PrimitiveGate.T = 0 := by
  simp [Circuit.CNOT, Circuit.count_gate]

theorem count_x_t (w : Wire n) :
    (Circuit.X w).count PrimitiveGate.T = 0 := by
  simp [Circuit.X, Circuit.count_gate]

theorem count_h_t (w : Wire n) :
    (Circuit.H w).count PrimitiveGate.T = 0 := by
  simp [Circuit.H, Circuit.count_gate]

theorem count_z_t (w : Wire n) :
    (Circuit.Z w).count PrimitiveGate.T = 0 := by
  simp [Circuit.Z, Circuit.count_gate]

theorem count_cnot_toff (c t : Wire n) (h : c ≠ t) :
    (Circuit.CNOT c t h).count PrimitiveGate.TOFF = 0 := by
  simp [Circuit.CNOT, Circuit.count_gate]

theorem count_x_toff (w : Wire n) :
    (Circuit.X w).count PrimitiveGate.TOFF = 0 := by
  simp [Circuit.X, Circuit.count_gate]

theorem count_h_toff (w : Wire n) :
    (Circuit.H w).count PrimitiveGate.TOFF = 0 := by
  simp [Circuit.H, Circuit.count_gate]

theorem count_z_toff (w : Wire n) :
    (Circuit.Z w).count PrimitiveGate.TOFF = 0 := by
  simp [Circuit.Z, Circuit.count_gate]

theorem comm_singleton_projector_of_ket_perm (U : Unitary (2 ^ n)) (q : Wire n)
    (f : BitAssignment n → BitAssignment n)
    (hact : ∀ β, U.1 *ᵥ ket β = ket (f β))
    (hfix : ∀ β, f β q = β q) :
    U.1 * (QRegister.singleton q).basisOutcomeProjector 0 =
      (QRegister.singleton q).basisOutcomeProjector 0 * U.1 := by
  apply comm_projector_of_ket
  intro β
  rw [hact β, ket_reg_projector_zero]
  simp only [QRegister.singleton_apply, hfix β]
  rfl

end GateCountHelpers

/-! ## Section 1: Controlled-SWAP (`cswap`, `cswapReg`) -/

section CSwap

variable {Var : Type} {n : ℕ}

/-- Controlled swap of `t₁` and `t₂` controlled by `ctrl`, using `1` clean ancilla `anc`
(`4` `T` gates, `0` `TOFF`). -/
def cswap (v : Var) (ctrl t₁ t₂ anc : Wire n)
    (hc1 : ctrl ≠ t₁) (_hc2 : ctrl ≠ t₂) (h12 : t₁ ≠ t₂)
    (hca : ctrl ≠ anc) (h1a : t₁ ≠ anc) (h2a : t₂ ≠ anc) : DynamicCircuit Var n :=
  .seq (.circuit (Circuit.CNOT t₂ t₁ h12.symm))
    (.seq (DynamicCircuit.jonesToffoli v ctrl t₁ t₂ anc hc1 hca h1a h2a)
      (.circuit (Circuit.CNOT t₂ t₁ h12.symm)))

@[simp]
theorem count_cswap_t (v : Var) (ctrl t₁ t₂ anc : Wire n)
    (hc1 hc2 h12 hca h1a h2a) :
    (cswap v ctrl t₁ t₂ anc hc1 hc2 h12 hca h1a h2a).count PrimitiveGate.T = 4 := by
  simp [cswap]

@[simp]
theorem count_cswap_toff (v : Var) (ctrl t₁ t₂ anc : Wire n)
    (hc1 hc2 h12 hca h1a h2a) :
    (cswap v ctrl t₁ t₂ anc hc1 hc2 h12 hca h1a h2a).count PrimitiveGate.TOFF = 0 := by
  simp [cswap]

/-- Classical bit-assignment involution swapping wires `t₁` and `t₂` when `β ctrl = 1`. -/
def cswapFn (ctrl t₁ t₂ : Wire n) (β : BitAssignment n) : BitAssignment n :=
  if β ctrl = 1 then Function.update (Function.update β t₁ (β t₂)) t₂ (β t₁) else β

theorem cswapFn_invol (ctrl t₁ t₂ : Wire n) (hc1 : ctrl ≠ t₁) (hc2 : ctrl ≠ t₂)
    (h12 : t₁ ≠ t₂) (β : BitAssignment n) :
    cswapFn ctrl t₁ t₂ (cswapFn ctrl t₁ t₂ β) = β := by
  unfold cswapFn
  by_cases hc : β ctrl = 1
  · have hc' : Function.update (Function.update β t₁ (β t₂)) t₂ (β t₁) ctrl = 1 := by
      simp [hc2, hc1, hc]
    simp only [hc, ↓reduceIte, hc']
    funext w
    by_cases hw2 : w = t₂
    · subst hw2; simp [h12]
    · by_cases hw1 : w = t₁
      · subst hw1; simp [h12]
      · simp [hw1, hw2]
  · simp [hc]

/-- Exact unitary of controlled-SWAP on `(ctrl, t₁, t₂)`. -/
noncomputable def cswapUnitary (ctrl t₁ t₂ : Wire n) (hc1 : ctrl ≠ t₁) (hc2 : ctrl ≠ t₂)
    (h12 : t₁ ≠ t₂) : Unitary (2 ^ n) :=
  involUnitary (cswapFn ctrl t₁ t₂) (cswapFn_invol ctrl t₁ t₂ hc1 hc2 h12)

theorem cleanSim_cswap [DecidableEq Var] (v : Var) (ctrl t₁ t₂ anc : Wire n)
    (hc1 : ctrl ≠ t₁) (hc2 : ctrl ≠ t₂) (h12 : t₁ ≠ t₂)
    (hca : ctrl ≠ anc) (h1a : t₁ ≠ anc) (h2a : t₂ ≠ anc) :
    CleanSim v (QRegister.singleton anc) (cswapUnitary ctrl t₁ t₂ hc1 hc2 h12)
      (cswap v ctrl t₁ t₂ anc hc1 hc2 h12 hca h1a h2a) := by
  have hdisj_cnot : Disjoint (Circuit.CNOT t₂ t₁ h12.symm).support
      (QRegister.singleton anc).image := by
    simp [h2a.symm, h1a.symm]
  have h1 := CleanSim.of_circuit_disjoint v (QRegister.singleton anc)
    (Circuit.CNOT t₂ t₁ h12.symm) hdisj_cnot
  have h2 := CleanSim.of_jonesToffoli v ctrl t₁ t₂ anc hc1 hc2 h12 hca h1a h2a
  have hseq := h1.seq (h2.seq h1)
  have heq_U :
      ((Circuit.CNOT t₂ t₁ h12.symm).eval *
        (Circuit.TOFF ctrl t₁ t₂ hc1 hc2 h12).eval) *
        (Circuit.CNOT t₂ t₁ h12.symm).eval =
      cswapUnitary ctrl t₁ t₂ hc1 hc2 h12 := by
    apply unitary_ext_ket
    intro β
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_CNOT, ket_TOFF,
      cswapUnitary, involUnitary_mulVec_ket, cswapFn]
    congr 1
    funext w
    rcases bit_cases (β ctrl) with hc | hc
    · simp only [hc, zero_ne_one, ↓reduceIte, Function.update_of_ne hc1,
        Function.update_of_ne h12.symm, Function.update_self, zero_mul, add_zero]
      by_cases hw1 : w = t₁
      · rw [hw1]
        simp only [Function.update_self, Function.update_of_ne h12]
        rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
      · by_cases hw2 : w = t₂
        · rw [hw2]; simp [h12.symm]
        · simp [hw1, hw2]
    · simp only [hc, ↓reduceIte, Function.update_of_ne hc1,
        Function.update_of_ne h12.symm, Function.update_self, one_mul]
      by_cases hw2 : w = t₂
      · rw [hw2]
        simp only [Function.update_of_ne h12.symm, Function.update_self]
        calc β t₂ + (β t₁ + β t₂) = β t₁ + (β t₂ + β t₂) := by ring
          _ = β t₁ := by rw [CharTwo.add_self_eq_zero, add_zero]
      · by_cases hw1 : w = t₁
        · rw [hw1]
          simp only [Function.update_self, Function.update_of_ne h12]
          calc β t₁ + β t₂ + (β t₂ + (β t₁ + β t₂))
              = β t₂ + (β t₁ + β t₁) + (β t₂ + β t₂) := by ring
            _ = β t₂ := by simp [CharTwo.add_self_eq_zero]
        · simp [hw1, hw2]
  rwa [heq_U] at hseq

/-- Tail of a `(k + 1)`-wire register (wires `1, ..., k`). -/
def regTail {k : ℕ} (r : QRegister (k + 1) n) : QRegister k n where
  wires := ⟨fun i ↦ r i.succ, fun _ _ h ↦ Fin.succ_injective _ (r.wires.injective h)⟩

@[simp]
theorem regTail_apply {k : ℕ} (r : QRegister (k + 1) n) (i : Fin k) :
    regTail r i = r i.succ := rfl

theorem regTail_image_subset {k : ℕ} (r : QRegister (k + 1) n) :
    (regTail r).image ⊆ r.image := by
  intro q hq
  rw [QRegister.mem_image] at hq ⊢
  obtain ⟨i, rfl⟩ := hq
  exact ⟨i.succ, rfl⟩

theorem head_not_mem_regTail_image {k : ℕ} (r : QRegister (k + 1) n) :
    r 0 ∉ (regTail r).image := by
  intro hmem
  rw [QRegister.mem_image] at hmem
  obtain ⟨i, hi⟩ := hmem
  exact Fin.succ_ne_zero i (r.wires.injective hi)

/-- Controlled swap of two disjoint `k`-qubit registers `r₁`, `r₂` controlled by `ctrl`,
reusing a single clean ancilla `anc` (`4 * k` `T` gates, `0` `TOFF`). -/
def cswapReg (v : Var) :
    ∀ {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n) (anc : Wire n)
      (_hc1 : ctrl ∉ r₁.image) (_hc2 : ctrl ∉ r₂.image) (_h12 : r₁.DisjointWires r₂)
      (_hca : ctrl ≠ anc) (_ha1 : anc ∉ r₁.image) (_ha2 : anc ∉ r₂.image), DynamicCircuit Var n
  | 0, _, _, _, _, _, _, _, _, _, _ => .identity
  | k + 1, ctrl, r₁, r₂, anc, hc1, hc2, h12, hca, ha1, ha2 =>
      .seq
        (cswap v ctrl (r₁ 0) (r₂ 0) anc
          (QRegister.ne_apply_of_not_mem_image r₁ ctrl hc1 0)
          (QRegister.ne_apply_of_not_mem_image r₂ ctrl hc2 0)
          (h12.ne 0 0) hca
          (QRegister.ne_apply_of_not_mem_image r₁ anc ha1 0).symm
          (QRegister.ne_apply_of_not_mem_image r₂ anc ha2 0).symm)
        (cswapReg v ctrl (regTail r₁) (regTail r₂) anc
          (fun hm ↦ hc1 (regTail_image_subset r₁ hm))
          (fun hm ↦ hc2 (regTail_image_subset r₂ hm))
          (by rw [QRegister.disjoint_iff]; intro i j; exact h12.ne i.succ j.succ)
          hca
          (fun hm ↦ ha1 (regTail_image_subset r₁ hm))
          (fun hm ↦ ha2 (regTail_image_subset r₂ hm)))

@[simp]
theorem count_cswapReg_t (v : Var) {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n) (anc : Wire n)
    (hc1 hc2 h12 hca ha1 ha2) :
    (cswapReg v ctrl r₁ r₂ anc hc1 hc2 h12 hca ha1 ha2).count PrimitiveGate.T = 4 * k := by
  induction k with
  | zero => rfl
  | succ k ih =>
      simp only [cswapReg, DynamicCircuit.count, count_cswap_t, ih]
      omega

@[simp]
theorem count_cswapReg_toff (v : Var) {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n) (anc : Wire n)
    (hc1 hc2 h12 hca ha1 ha2) :
    (cswapReg v ctrl r₁ r₂ anc hc1 hc2 h12 hca ha1 ha2).count PrimitiveGate.TOFF = 0 := by
  induction k with
  | zero => rfl
  | succ k ih => simp [cswapReg, ih]

/-- Classical involution swapping registers `r₁` and `r₂` when `β ctrl = 1`. -/
noncomputable def cswapRegFn {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (β : BitAssignment n) : BitAssignment n :=
  if β ctrl = 1 then
    fun w ↦
      if h1 : ∃ i : Fin k, r₁ i = w then β (r₂ (Classical.choose h1))
      else if h2 : ∃ i : Fin k, r₂ i = w then β (r₁ (Classical.choose h2))
      else β w
  else β

theorem cswapRegFn_invol {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (hc1 : ctrl ∉ r₁.image) (hc2 : ctrl ∉ r₂.image) (h12 : r₁.DisjointWires r₂)
    (β : BitAssignment n) :
    cswapRegFn ctrl r₁ r₂ (cswapRegFn ctrl r₁ r₂ β) = β := by
  unfold cswapRegFn
  by_cases hc : β ctrl = 1
  · have hnc1 : ¬ ∃ i : Fin k, r₁ i = ctrl := fun ⟨i, hi⟩ ↦
      hc1 (by rw [QRegister.mem_image]; exact ⟨i, hi⟩)
    have hnc2 : ¬ ∃ i : Fin k, r₂ i = ctrl := fun ⟨i, hi⟩ ↦
      hc2 (by rw [QRegister.mem_image]; exact ⟨i, hi⟩)
    simp only [hc, ↓reduceIte, hnc1, hnc2]
    funext w
    by_cases h1 : ∃ i : Fin k, r₁ i = w
    · obtain ⟨i, rfl⟩ := h1
      have hex1 : ∃ j : Fin k, r₁ j = r₁ i := ⟨i, rfl⟩
      have hch1 : Classical.choose hex1 = i := r₁.wires.injective (Classical.choose_spec hex1)
      have hnr1 : ¬ ∃ j : Fin k, r₁ j = r₂ i := fun ⟨j, hj⟩ ↦ h12.ne j i hj
      have hex2 : ∃ j : Fin k, r₂ j = r₂ i := ⟨i, rfl⟩
      have hch2 : Classical.choose hex2 = i := r₂.wires.injective (Classical.choose_spec hex2)
      simp [hnr1]
    · by_cases h2 : ∃ i : Fin k, r₂ i = w
      · obtain ⟨i, rfl⟩ := h2
        have hex2 : ∃ j : Fin k, r₂ j = r₂ i := ⟨i, rfl⟩
        have hch2 : Classical.choose hex2 = i := r₂.wires.injective (Classical.choose_spec hex2)
        have hnr1 : ¬ ∃ j : Fin k, r₁ j = r₂ i := fun ⟨j, hj⟩ ↦ h12.ne j i hj
        have hex1 : ∃ j : Fin k, r₁ j = r₁ i := ⟨i, rfl⟩
        have hch1 : Classical.choose hex1 = i := r₁.wires.injective (Classical.choose_spec hex1)
        simp [hnr1]
      · simp [h1, h2]
  · simp [hc]

theorem cswapRegFn_apply_left {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (β : BitAssignment n) (hc : β ctrl = 1) (i : Fin k) :
    cswapRegFn ctrl r₁ r₂ β (r₁ i) = β (r₂ i) := by
  unfold cswapRegFn
  simp only [hc, ↓reduceIte]
  split_ifs with h
  · rw [r₁.wires.injective (Classical.choose_spec h)]
  · exact absurd ⟨i, rfl⟩ h
  · exact absurd ⟨i, rfl⟩ h

theorem cswapRegFn_apply_right {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (h12 : r₁.DisjointWires r₂) (β : BitAssignment n) (hc : β ctrl = 1) (i : Fin k) :
    cswapRegFn ctrl r₁ r₂ β (r₂ i) = β (r₁ i) := by
  unfold cswapRegFn
  simp only [hc, ↓reduceIte]
  split_ifs with h1 h2
  · exact absurd (Classical.choose_spec h1) (h12.ne _ i)
  · rw [r₂.wires.injective (Classical.choose_spec h2)]
  · exact absurd ⟨i, rfl⟩ h2

theorem cswapRegFn_apply_outside {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (β : BitAssignment n) (w : Wire n)
    (h1 : w ∉ r₁.image) (h2 : w ∉ r₂.image) :
    cswapRegFn ctrl r₁ r₂ β w = β w := by
  unfold cswapRegFn
  by_cases hc : β ctrl = 1
  · simp only [hc, ↓reduceIte]
    split_ifs with h1' h2'
    · exact absurd (by rw [QRegister.mem_image]; exact h1') h1
    · exact absurd (by rw [QRegister.mem_image]; exact h2') h2
    · rfl
  · simp only [hc, ↓reduceIte]

/-- Controlled-SWAP unitary between two equal-width registers. -/
noncomputable def cswapRegUnitary {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n)
    (hc1 : ctrl ∉ r₁.image) (hc2 : ctrl ∉ r₂.image) (h12 : r₁.DisjointWires r₂) :
    Unitary (2 ^ n) :=
  involUnitary (cswapRegFn ctrl r₁ r₂) (cswapRegFn_invol ctrl r₁ r₂ hc1 hc2 h12)

theorem cleanSim_cswapReg [DecidableEq Var] (v : Var) :
    ∀ {k : ℕ} (ctrl : Wire n) (r₁ r₂ : QRegister k n) (anc : Wire n)
      (hc1 : ctrl ∉ r₁.image) (hc2 : ctrl ∉ r₂.image) (h12 : r₁.DisjointWires r₂)
      (hca : ctrl ≠ anc) (ha1 : anc ∉ r₁.image) (ha2 : anc ∉ r₂.image),
      CleanSim v (QRegister.singleton anc) (cswapRegUnitary ctrl r₁ r₂ hc1 hc2 h12)
        (cswapReg v ctrl r₁ r₂ anc hc1 hc2 h12 hca ha1 ha2)
  | 0, ctrl, r₁, r₂, anc, hc1, hc2, h12, hca, ha1, ha2 => by
      have h1 : cswapRegUnitary ctrl r₁ r₂ hc1 hc2 h12 = 1 := by
        apply unitary_ext_ket
        intro β
        rw [cswapRegUnitary, involUnitary_mulVec_ket, Submonoid.coe_one, Matrix.one_mulVec]
        congr 1; funext w
        unfold cswapRegFn
        split_ifs with h <;> simp
      rw [h1]
      exact CleanSim.identity v (QRegister.singleton anc)
  | k + 1, ctrl, r₁, r₂, anc, hc1, hc2, h12, hca, ha1, ha2 => by
      have hhead := cleanSim_cswap v ctrl (r₁ 0) (r₂ 0) anc
        (QRegister.ne_apply_of_not_mem_image r₁ ctrl hc1 0)
        (QRegister.ne_apply_of_not_mem_image r₂ ctrl hc2 0)
        (h12.ne 0 0) hca
        (QRegister.ne_apply_of_not_mem_image r₁ anc ha1 0).symm
        (QRegister.ne_apply_of_not_mem_image r₂ anc ha2 0).symm
      have htail := cleanSim_cswapReg v ctrl (regTail r₁) (regTail r₂) anc
        (fun hm ↦ hc1 (regTail_image_subset r₁ hm))
        (fun hm ↦ hc2 (regTail_image_subset r₂ hm))
        (by rw [QRegister.disjoint_iff]; intro i j; exact h12.ne i.succ j.succ)
        hca
        (fun hm ↦ ha1 (regTail_image_subset r₁ hm))
        (fun hm ↦ ha2 (regTail_image_subset r₂ hm))
      have hseq := hhead.seq htail
      have hUeq :
          cswapRegUnitary ctrl (regTail r₁) (regTail r₂)
            (fun hm ↦ hc1 (regTail_image_subset r₁ hm))
            (fun hm ↦ hc2 (regTail_image_subset r₂ hm))
            (by rw [QRegister.disjoint_iff]; intro i j; exact h12.ne i.succ j.succ) *
          cswapUnitary ctrl (r₁ 0) (r₂ 0)
            (QRegister.ne_apply_of_not_mem_image r₁ ctrl hc1 0)
            (QRegister.ne_apply_of_not_mem_image r₂ ctrl hc2 0)
            (h12.ne 0 0) =
          cswapRegUnitary ctrl r₁ r₂ hc1 hc2 h12 := by
        apply unitary_ext_ket
        intro β
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, cswapRegUnitary, cswapUnitary,
          involUnitary_mulVec_ket]
        congr 1
        by_cases hc : β ctrl = 1
        · let β' := cswapFn ctrl (r₁ 0) (r₂ 0) β
          have hβ' : β' = Function.update (Function.update β (r₁ 0) (β (r₂ 0))) (r₂ 0) (β (r₁ 0)) :=
            by
            simp [β', cswapFn, hc]
          have hc' : β' ctrl = 1 := by
            rw [hβ']
            simp [QRegister.ne_apply_of_not_mem_image r₂ ctrl hc2 0,
              QRegister.ne_apply_of_not_mem_image r₁ ctrl hc1 0, hc]
          have hdisj_tail : (regTail r₁).DisjointWires (regTail r₂) := by
            rw [QRegister.disjoint_iff]; intro i j; exact h12.ne i.succ j.succ
          funext w
          change cswapRegFn ctrl (regTail r₁) (regTail r₂) β' w = cswapRegFn ctrl r₁ r₂ β w
          by_cases h1 : w ∈ r₁.image
          · rw [QRegister.mem_image] at h1; obtain ⟨i, rfl⟩ := h1
            rw [cswapRegFn_apply_left ctrl r₁ r₂ β hc i]
            refine Fin.cases ?_ ?_ i
            · have hn1 : r₁ 0 ∉ (regTail r₁).image := head_not_mem_regTail_image r₁
              have hn2 : r₁ 0 ∉ (regTail r₂).image := fun hm ↦ by
                rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm; exact h12.ne 0 j.succ hj.symm
              rw [cswapRegFn_apply_outside _ _ _ _ _ hn1 hn2, hβ']
              simp [h12.ne 0 0]
            · intro j
              rw [show r₁ j.succ = regTail r₁ j from rfl,
                cswapRegFn_apply_left ctrl (regTail r₁) (regTail r₂) β' hc' j, hβ']
              have hne1 : r₂ j.succ ≠ r₂ 0 := fun h ↦ Fin.succ_ne_zero j (r₂.wires.injective h)
              have hne2 : r₂ j.succ ≠ r₁ 0 := fun h ↦ h12.ne 0 j.succ h.symm
              simp [hne1, hne2]
          · by_cases h2 : w ∈ r₂.image
            · rw [QRegister.mem_image] at h2; obtain ⟨i, rfl⟩ := h2
              rw [cswapRegFn_apply_right ctrl r₁ r₂ h12 β hc i]
              refine Fin.cases ?_ ?_ i
              · have hn1 : r₂ 0 ∉ (regTail r₁).image := fun hm ↦ by
                  rw [QRegister.mem_image] at hm; obtain ⟨j, hj⟩ := hm; exact h12.ne j.succ 0 hj
                have hn2 : r₂ 0 ∉ (regTail r₂).image := head_not_mem_regTail_image r₂
                rw [cswapRegFn_apply_outside _ _ _ _ _ hn1 hn2, hβ']
                simp
              · intro j
                rw [show r₂ j.succ = regTail r₂ j from rfl,
                  cswapRegFn_apply_right ctrl (regTail r₁) (regTail r₂) hdisj_tail β' hc' j, hβ']
                have hne1 : r₁ j.succ ≠ r₂ 0 := fun h ↦ h12.ne j.succ 0 h
                have hne2 : r₁ j.succ ≠ r₁ 0 := fun h ↦ Fin.succ_ne_zero j (r₁.wires.injective h)
                simp [hne1, hne2]
            · have hn1 : w ∉ (regTail r₁).image := fun hm ↦ h1 (regTail_image_subset r₁ hm)
              have hn2 : w ∉ (regTail r₂).image := fun hm ↦ h2 (regTail_image_subset r₂ hm)
              have hnw1 : w ≠ r₁ 0 :=
                fun heq ↦ h1 (by rw [heq, QRegister.mem_image]; exact ⟨0, rfl⟩)
              have hnw2 : w ≠ r₂ 0 :=
                fun heq ↦ h2 (by rw [heq, QRegister.mem_image]; exact ⟨0, rfl⟩)
              rw [cswapRegFn_apply_outside _ _ _ _ _ hn1 hn2,
                cswapRegFn_apply_outside _ _ _ _ _ h1 h2, hβ']
              simp [hnw1, hnw2]
        · simp [cswapRegFn, cswapFn, hc]
      rwa [hUeq] at hseq

end CSwap

/-! ## Section 2: Multi-Controlled `X` and `Z` (`mcxAcc`, `mcxLadder`, `mczLadder`) -/

section MultiControlled

variable {Var : Type} {n : ℕ}

/-- Recursive temporary-AND ladder targeting `target` via `CNOT` at the top:
flips `target` iff `acc = 1` and all `rCtrls i = 1`, using `4 * k` `T` gates and `0` `TOFF`. -/
def mcxAcc (v : Var) :
    ∀ {k : ℕ} (acc target : Wire n) (rCtrls rAncs : QRegister k n)
      (_hacc_t : acc ≠ target)
      (_hacc_c : acc ∉ rCtrls.image) (_hacc_a : acc ∉ rAncs.image)
      (_ht_c : target ∉ rCtrls.image) (_ht_a : target ∉ rAncs.image)
      (_hca : rCtrls.DisjointWires rAncs), DynamicCircuit Var n
  | 0, acc, target, _, _, hacc_t, _, _, _, _, _ =>
      .circuit (Circuit.CNOT acc target hacc_t)
  | k + 1, acc, target, rCtrls, rAncs, _, hacc_c, hacc_a, ht_c, ht_a, hca =>
      .seq
        (DynamicCircuit.andCompute acc (rCtrls 0) (rAncs 0)
          (QRegister.ne_apply_of_not_mem_image rAncs acc hacc_a 0)
          (hca.ne 0 0))
        (.seq
          (mcxAcc v (rAncs 0) target (regTail rCtrls) (regTail rAncs)
            (QRegister.ne_apply_of_not_mem_image rAncs target ht_a 0).symm
            (fun hm ↦ by
              rw [QRegister.mem_image] at hm
              obtain ⟨i, hi⟩ := hm
              exact hca.ne i.succ 0 hi)
            (head_not_mem_regTail_image rAncs)
            (fun hm ↦ ht_c (regTail_image_subset rCtrls hm))
            (fun hm ↦ ht_a (regTail_image_subset rAncs hm))
            (by rw [QRegister.disjoint_iff]; intro i j; exact hca.ne i.succ j.succ))
          (DynamicCircuit.andUncompute v acc (rCtrls 0) (rAncs 0)
            (QRegister.ne_apply_of_not_mem_image rCtrls acc hacc_c 0)))

@[simp]
theorem count_mcxAcc_t (v : Var) {k : ℕ} (acc target : Wire n) (rCtrls rAncs : QRegister k n)
    (h1 h2 h3 h4 h5 h6) :
    (mcxAcc v acc target rCtrls rAncs h1 h2 h3 h4 h5 h6).count PrimitiveGate.T = 4 * k := by
  induction k generalizing acc with
  | zero => simp [mcxAcc]
  | succ k ih =>
      simp only [mcxAcc, DynamicCircuit.count, DynamicCircuit.count_andCompute_t,
        DynamicCircuit.count_andUncompute_t, Nat.add_zero, ih]
      omega

@[simp]
theorem count_mcxAcc_toff (v : Var) {k : ℕ} (acc target : Wire n) (rCtrls rAncs : QRegister k n)
    (h1 h2 h3 h4 h5 h6) :
    (mcxAcc v acc target rCtrls rAncs h1 h2 h3 h4 h5 h6).count PrimitiveGate.TOFF = 0 := by
  induction k generalizing acc with
  | zero => simp [mcxAcc]
  | succ k ih => simp [mcxAcc, ih]

/-- Classical involution flipping `target` iff `acc = 1` and all `rCtrls i = 1`. -/
def mcxAccFn {k : ℕ} (acc target : Wire n) (rCtrls : QRegister k n)
    (β : BitAssignment n) : BitAssignment n :=
  Function.update β target (β target + β acc * ∏ i : Fin k, β (rCtrls i))

theorem mcxAccFn_invol {k : ℕ} (acc target : Wire n) (rCtrls : QRegister k n)
    (hacc_t : acc ≠ target) (ht_c : target ∉ rCtrls.image) (β : BitAssignment n) :
    mcxAccFn acc target rCtrls (mcxAccFn acc target rCtrls β) = β := by
  unfold mcxAccFn
  let val : ZMod 2 := β target + β acc * ∏ i : Fin k, β (rCtrls i)
  have ha : Function.update β target val acc = β acc := Function.update_of_ne hacc_t val β
  have hc : ∀ i : Fin k, Function.update β target val (rCtrls i) = β (rCtrls i) := fun i ↦
    Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rCtrls target ht_c i).symm val β
  change Function.update (Function.update β target val) target
    (Function.update β target val target + Function.update β target val acc *
      ∏ i : Fin k, Function.update β target val (rCtrls i)) = β
  simp only [ha, hc, Function.update_self, Function.update_idem, val]
  rw [add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]

/-- Multi-controlled X unitary gated on `acc` and `rCtrls`. -/
noncomputable def mcxAccUnitary {k : ℕ} (acc target : Wire n) (rCtrls : QRegister k n)
    (hacc_t : acc ≠ target) (ht_c : target ∉ rCtrls.image) : Unitary (2 ^ n) :=
  involUnitary (mcxAccFn acc target rCtrls) (mcxAccFn_invol acc target rCtrls hacc_t ht_c)

/-- Split register `(QRegister.singleton (r 0)).concat (regTail r)` has identical wire image to `r`.
-/
theorem image_singleton_concat_regTail {k : ℕ} (r : QRegister (k + 1) n)
    (hdisj : (QRegister.singleton (r 0)).DisjointWires (regTail r)) :
    ((QRegister.singleton (r 0)).concat (regTail r) hdisj).image = r.image := by
  ext q
  simp only [QRegister.mem_image]
  constructor
  · rintro ⟨i, rfl⟩
    refine Fin.addCases ?_ ?_ i
    · intro j; fin_cases j; exact ⟨0, by simp⟩
    · intro j; exact ⟨j.succ, by simp⟩
  · rintro ⟨i, rfl⟩
    refine Fin.cases ?_ ?_ i
    · exact ⟨Fin.castAdd k 0, by simp⟩
    · intro j; exact ⟨Fin.natAdd 1 j, by simp⟩

theorem cleanSim_mcxAcc [DecidableEq Var] (v : Var) :
    ∀ {k : ℕ} (acc target : Wire n) (rCtrls rAncs : QRegister k n)
      (hacc_t : acc ≠ target)
      (hacc_c : acc ∉ rCtrls.image) (hacc_a : acc ∉ rAncs.image)
      (ht_c : target ∉ rCtrls.image) (ht_a : target ∉ rAncs.image)
      (hca : rCtrls.DisjointWires rAncs),
      CleanSim v rAncs (mcxAccUnitary acc target rCtrls hacc_t ht_c)
        (mcxAcc v acc target rCtrls rAncs hacc_t hacc_c hacc_a ht_c ht_a hca)
  | 0, acc, target, rCtrls, rAncs, hacc_t, _, _, ht_c, _, _ => by
      have heq : (Circuit.CNOT acc target hacc_t).eval =
          mcxAccUnitary acc target rCtrls hacc_t ht_c := by
        apply unitary_ext_ket
        intro β
        rw [ket_CNOT, mcxAccUnitary, involUnitary_mulVec_ket, mcxAccFn]
        simp [add_comm]
      rw [← heq]
      apply CleanSim.of_circuit_disjoint
      simp [QRegister.image]
  | k + 1, acc, target, rCtrls, rAncs, hacc_t, hacc_c, hacc_a, ht_c, ht_a, hca => by
      have hdisj_a : (QRegister.singleton (rAncs 0)).DisjointWires (regTail rAncs) := by
        rw [QRegister.disjoint_iff]
        intro i j heq
        exact Fin.succ_ne_zero j (rAncs.wires.injective heq.symm)
      have hmid := cleanSim_mcxAcc v (rAncs 0) target (regTail rCtrls) (regTail rAncs)
        (QRegister.ne_apply_of_not_mem_image rAncs target ht_a 0).symm
        (fun hm ↦ by
          rw [QRegister.mem_image] at hm
          obtain ⟨i, hi⟩ := hm
          exact hca.ne i.succ 0 hi)
        (head_not_mem_regTail_image rAncs)
        (fun hm ↦ ht_c (regTail_image_subset rCtrls hm))
        (fun hm ↦ ht_a (regTail_image_subset rAncs hm))
        (by rw [QRegister.disjoint_iff]; intro i j; exact hca.ne i.succ j.succ)
      have hc1_not : acc ∉ (regTail rAncs).image :=
        fun hm ↦ hacc_a (regTail_image_subset rAncs hm)
      have hc2_not : rCtrls 0 ∉ (regTail rAncs).image := fun hm ↦ by
        rw [QRegister.mem_image] at hm
        obtain ⟨i, hi⟩ := hm
        exact hca.ne 0 i.succ hi.symm
      let T_a := (Circuit.TOFF acc (rCtrls 0) (rAncs 0)
        (QRegister.ne_apply_of_not_mem_image rCtrls acc hacc_c 0)
        (QRegister.ne_apply_of_not_mem_image rAncs acc hacc_a 0)
        (hca.ne 0 0)).eval
      let U_mid := mcxAccUnitary (rAncs 0) target (regTail rCtrls)
        (QRegister.ne_apply_of_not_mem_image rAncs target ht_a 0).symm
        (fun hm ↦ ht_c (regTail_image_subset rCtrls hm))
      have hconj_eq : (T_a * U_mid * T_a).1 *
          (QRegister.singleton (rAncs 0)).basisOutcomeProjector 0 =
          (mcxAccUnitary acc target rCtrls hacc_t ht_c).1 *
            (QRegister.singleton (rAncs 0)).basisOutcomeProjector 0 := by
        apply matrix_ext_ket
        intro β
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_singleton_projector,
          Fin.val_zero, Nat.cast_zero]
        by_cases ha0 : β (rAncs 0) = 0
        · simp only [ha0, ↓reduceIte, T_a, U_mid, ket_TOFF, mcxAccUnitary, involUnitary_mulVec_ket,
            mcxAccFn, zero_add]
          have hne_ta : rAncs 0 ≠ target :=
            (QRegister.ne_apply_of_not_mem_image rAncs target ht_a 0).symm
          have hne_ac : acc ≠ rAncs 0 := QRegister.ne_apply_of_not_mem_image rAncs acc hacc_a 0
          have hne_c0a : rCtrls 0 ≠ rAncs 0 := hca.ne 0 0
          have hne_c0t : rCtrls 0 ≠ target :=
            (QRegister.ne_apply_of_not_mem_image rCtrls target ht_c 0).symm
          have hrc_ne_a : ∀ i : Fin k, regTail rCtrls i ≠ rAncs 0 := fun i ↦ hca.ne i.succ 0
          have hrc_ne_t : ∀ i : Fin k, regTail rCtrls i ≠ target := fun i ↦
            (QRegister.ne_apply_of_not_mem_image rCtrls target ht_c i.succ).symm
          have hprod_upd1 : ∀ v₁,
              (∏ i : Fin k, Function.update β (rAncs 0) v₁ (regTail rCtrls i)) =
                ∏ i : Fin k, β (rCtrls i.succ) := fun v₁ ↦
            Finset.prod_congr rfl fun i _ ↦ by
              rw [Function.update_of_ne (hrc_ne_a i), regTail_apply]
          apply congrArg ket
          funext w
          simp only [Function.update_self, Function.update_of_ne hne_ta.symm,
            Function.update_of_ne hne_ta, Function.update_of_ne hne_ac,
            Function.update_of_ne hne_c0a, Function.update_of_ne hacc_t,
            Function.update_of_ne hne_c0t, hprod_upd1, Fin.prod_univ_succ]
          by_cases hwa : w = rAncs 0
          · rw [hwa]
            simp only [Function.update_self, Function.update_of_ne hne_ta]
            rw [CharTwo.add_self_eq_zero, ha0]
          · by_cases hwt : w = target
            · rw [hwt]
              simp only [Function.update_of_ne hne_ta.symm, Function.update_self]
              ring
            · simp [hwa, hwt]
        · simp [ha0]
      have hcomm_a : (T_a * U_mid * T_a).1 *
          (QRegister.singleton (rAncs 0)).basisOutcomeProjector 0 =
          (QRegister.singleton (rAncs 0)).basisOutcomeProjector 0 * (T_a * U_mid * T_a).1 := by
        have hne_ta : rAncs 0 ≠ target :=
          (QRegister.ne_apply_of_not_mem_image rAncs target ht_a 0).symm
        have hne_ac : acc ≠ rAncs 0 := QRegister.ne_apply_of_not_mem_image rAncs acc hacc_a 0
        have hne_c0a : rCtrls 0 ≠ rAncs 0 := hca.ne 0 0
        have hne_c0t : rCtrls 0 ≠ target :=
          (QRegister.ne_apply_of_not_mem_image rCtrls target ht_c 0).symm
        let f : BitAssignment n → BitAssignment n := fun β ↦
          let β1 := Function.update β (rAncs 0) (β (rAncs 0) + β acc * β (rCtrls 0))
          let β2 := mcxAccFn (rAncs 0) target (regTail rCtrls) β1
          Function.update β2 (rAncs 0) (β2 (rAncs 0) + β2 acc * β2 (rCtrls 0))
        refine comm_singleton_projector_of_ket_perm (T_a * U_mid * T_a) (rAncs 0) f (fun β ↦ ?_)
          (fun β ↦ ?_)
        · simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, T_a, U_mid, ket_TOFF,
            mcxAccUnitary, involUnitary_mulVec_ket, f]
        · dsimp only [f, mcxAccFn]
          simp only [Function.update_self, Function.update_of_ne hne_ta,
            Function.update_of_ne hne_ac, Function.update_of_ne hne_c0a,
            Function.update_of_ne hacc_t, Function.update_of_ne hne_c0t]
          rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
      have hbr := CleanSim.tempAnd_bracket v acc (rCtrls 0) (rAncs 0) (regTail rAncs)
        (QRegister.ne_apply_of_not_mem_image rCtrls acc hacc_c 0)
        (QRegister.ne_apply_of_not_mem_image rAncs acc hacc_a 0)
        (hca.ne 0 0) hdisj_a hc1_not hc2_not hmid hcomm_a
      have hcomm_mcx : (mcxAccUnitary acc target rCtrls hacc_t ht_c).1 *
          rAncs.basisOutcomeProjector 0 =
          rAncs.basisOutcomeProjector 0 * (mcxAccUnitary acc target rCtrls hacc_t ht_c).1 := by
        apply comm_projector_of_ket
        intro β
        rw [mcxAccUnitary, involUnitary_mulVec_ket, ket_reg_projector_zero]
        have hbit : ∀ i : Fin (k + 1), mcxAccFn acc target rCtrls β (rAncs i) = β (rAncs i) :=
          fun i ↦ Function.update_of_ne
            (QRegister.ne_apply_of_not_mem_image rAncs target ht_a i).symm _ _
        simp [hbit]
      have hsub_eq : ((QRegister.singleton (rAncs 0)).concat (regTail rAncs) hdisj_a).image =
          rAncs.image := image_singleton_concat_regTail rAncs hdisj_a
      have hP_eq :
        ((QRegister.singleton (rAncs 0)).concat (regTail rAncs) hdisj_a).basisOutcomeProjector 0 =
          rAncs.basisOutcomeProjector 0 := by
        apply matrix_ext_ket; intro β
        rw [ket_reg_projector_zero, ket_reg_projector_zero]
        have hiff : (∀ i : Fin (1 + k),
          β (((QRegister.singleton (rAncs 0)).concat (regTail rAncs) hdisj_a) i) = 0) ↔
            ∀ j : Fin (k + 1), β (rAncs j) = 0 := by
          constructor
          · intro hall j
            refine Fin.cases ?_ ?_ j
            · simpa using hall (Fin.castAdd k 0)
            · intro i'; simpa using hall (Fin.natAdd 1 i')
          · intro hall i
            refine Fin.addCases ?_ ?_ i
            · intro i0; fin_cases i0; simpa using hall 0
            · intro j; simpa using hall j.succ
        by_cases h : ∀ j, β (rAncs j) = 0
        · simp [h, hiff.mpr h]
        · have : ¬ ∀ i,
            β (((QRegister.singleton (rAncs 0)).concat (regTail rAncs) hdisj_a) i) = 0 :=
            fun ha ↦ h (hiff.mp ha)
          simp [h, this]
      have hcomm_target_all : (mcxAccUnitary acc target rCtrls hacc_t ht_c).1 *
          ((QRegister.singleton (rAncs 0)).concat (regTail rAncs) hdisj_a).basisOutcomeProjector 0 =
          ((QRegister.singleton (rAncs 0)).concat (regTail rAncs) hdisj_a).basisOutcomeProjector 0 *
            (mcxAccUnitary acc target rCtrls hacc_t ht_c).1 := by
        rw [hP_eq]; exact hcomm_mcx
      have hcongr := hbr.congr hcomm_target_all (by
        rw [basisOutcomeProjector_concat, ← Matrix.mul_assoc, hconj_eq, Matrix.mul_assoc])
      exact hcongr.expand_anc (by rw [hsub_eq]) hcomm_mcx


end MultiControlled

/-! ## Section 3: Register Integer Values, Gidney Ripple-Carry Adder, & Phase Gradient -/

section GidneyAdder

variable {Var : Type} {n : ℕ}

/-- Little-endian natural-number value encoded in register `r` on bit assignment `β`. -/
noncomputable def regNat {b : ℕ} (r : QRegister b n) (β : BitAssignment n) : ℕ :=
  (localIdx r β).val

theorem regNat_lt {b : ℕ} (r : QRegister b n) (β : BitAssignment n) :
    regNat r β < 2 ^ b :=
  (localIdx r β).isLt

theorem regNat_testBit {b : ℕ} (r : QRegister b n) (β : BitAssignment n) (i : Fin b) :
    (regNat r β).testBit i.val = (β (r i) = 1) := by
  have h := basisBits_eq_testBit b (localIdx r β) i
  simp only [localIdx, Equiv.apply_symm_apply] at h
  unfold regNat localIdx
  rw [h]
  cases ((basisBits b).symm fun i ↦ β (r.wires i)).val.testBit i.val <;> simp

theorem regNat_zero_width (r : QRegister 0 n) (β : BitAssignment n) : regNat r β = 0 := by
  have hlt := regNat_lt r β
  omega

/-- Little-endian recurrence: `regNat r β = (β (r 0)).val + 2 * regNat (regTail r) β`. -/
theorem regNat_succ {b : ℕ} (r : QRegister (b + 1) n) (β : BitAssignment n) :
    regNat r β = (β (r 0)).val + 2 * regNat (regTail r) β := by
  have hdiv : regNat (regTail r) β = regNat r β / 2 := by
    apply Nat.eq_of_testBit_eq
    intro k
    by_cases hk : k < b
    · let ik : Fin b := ⟨k, hk⟩
      have h1 := regNat_testBit (regTail r) β ik
      have h2 := regNat_testBit r β ik.succ
      rw [Nat.testBit_div_two]
      exact Bool.eq_iff_iff.mpr (iff_of_eq (by
        simpa only [ik, regTail_apply, Fin.val_succ] using h1.trans h2.symm))
    · have h1 : regNat (regTail r) β < 2 ^ k :=
        lt_of_lt_of_le (regNat_lt (regTail r) β) (Nat.pow_le_pow_right (by omega) (by omega))
      have h2 : regNat r β / 2 < 2 ^ k := by
        have hlt := regNat_lt r β
        have : 2 ^ (b + 1) = 2 * 2 ^ b := by rw [pow_succ, mul_comm]
        have hdiv_lt : regNat r β / 2 < 2 ^ b := by omega
        exact lt_of_lt_of_le hdiv_lt (Nat.pow_le_pow_right (by omega) (by omega))
      rw [Nat.testBit_lt_two_pow h1, Nat.testBit_lt_two_pow h2]
  have hmod : (β (r 0)).val = regNat r β % 2 := by
    have h0 := regNat_testBit r β 0
    rw [Fin.val_zero, Nat.testBit_zero] at h0
    rcases bit_cases (β (r 0)) with hb | hb
    · rw [hb] at h0 ⊢
      have hm : regNat r β % 2 ≠ 1 := by simpa using h0
      have : regNat r β % 2 < 2 := Nat.mod_lt _ (by omega)
      change 0 = regNat r β % 2
      omega
    · rw [hb] at h0 ⊢
      have hm : regNat r β % 2 = 1 := by simpa using h0
      change 1 = regNat r β % 2
      omega
  rw [hdiv, hmod]
  omega

/-- Replace the bits of register `r` with the little-endian bits of `val % 2^b`. -/
noncomputable def setRegNat {b : ℕ} (β : BitAssignment n) (r : QRegister b n) (val : ℕ) :
    BitAssignment n :=
  writeReg β r (basisBits b ⟨val % 2 ^ b, Nat.mod_lt val (Nat.two_pow_pos b)⟩)

theorem regNat_setRegNat {b : ℕ} (β : BitAssignment n) (r : QRegister b n) (val : ℕ) :
    regNat r (setRegNat β r val) = val % 2 ^ b := by
  unfold regNat setRegNat localIdx
  have : (fun i : Fin b ↦ writeReg β r
      (basisBits b ⟨val % 2 ^ b, Nat.mod_lt val (Nat.two_pow_pos b)⟩) (r i)) =
      basisBits b ⟨val % 2 ^ b, Nat.mod_lt val (Nat.two_pow_pos b)⟩ := by
    funext i; exact writeReg_apply_reg β r _ i
  rw [this, Equiv.symm_apply_apply]

theorem setRegNat_apply_outside {b : ℕ} (β : BitAssignment n) (r : QRegister b n) (val : ℕ)
    (q : Wire n) (hq : q ∉ r.image) :
    setRegNat β r val q = β q := by
  apply writeReg_apply_of_not_mem
  intro hmem
  exact hq (by rw [QRegister.mem_image]; exact hmem)

theorem setRegNat_apply_reg {b : ℕ} (β : BitAssignment n) (r : QRegister b n) (val : ℕ)
    (i : Fin b) :
    setRegNat β r val (r i) = if val.testBit i.val then 1 else 0 := by
  unfold setRegNat
  rw [writeReg_apply_reg, basisBits_eq_testBit]
  simp [Nat.testBit_mod_two_pow, i.isLt]

/-- Gidney (2018) ripple-carry adder modulo `2^(b + 1)` with carry-in wire `cIn`:
maps `|x, y, cIn⟩ ↦ |(x + y + cIn) mod 2^(b+1), y, cIn⟩` using `4 * b` `T` gates (`0` `TOFF`)
and `b` clean carry ancillas `rCarry`. -/
def gidneyAddAux (v : Var) :
    ∀ {b : ℕ} (cIn : Wire n) (rX rY : QRegister (b + 1) n) (rCarry : QRegister b n)
      (_hxy : rX.DisjointWires rY)
      (_hxc : rX.DisjointWires rCarry) (_hyc : rY.DisjointWires rCarry)
      (_hcx : cIn ∉ rX.image) (_hcy : cIn ∉ rY.image) (_hcc : cIn ∉ rCarry.image),
      DynamicCircuit Var n
  | 0, cIn, rX, rY, _, hxy, _, _, hcx, _, _ =>
      .seq (.circuit (Circuit.CNOT cIn (rX 0)
          (QRegister.ne_apply_of_not_mem_image rX cIn hcx 0)))
        (.circuit (Circuit.CNOT (rY 0) (rX 0) (hxy.ne 0 0).symm))
  | b + 1, cIn, rX, rY, rCarry, hxy, hxc, hyc, hcx, hcy, hcc =>
      let x0 := rX 0
      let y0 := rY 0
      let c0 := rCarry 0
      have hcx0 : cIn ≠ x0 := QRegister.ne_apply_of_not_mem_image rX cIn hcx 0
      have hcy0 : cIn ≠ y0 := QRegister.ne_apply_of_not_mem_image rY cIn hcy 0
      have hcc0 : cIn ≠ c0 := QRegister.ne_apply_of_not_mem_image rCarry cIn hcc 0
      have hxy0 : x0 ≠ y0 := hxy.ne 0 0
      have hxc0 : x0 ≠ c0 := hxc.ne 0 0
      have hyc0 : y0 ≠ c0 := hyc.ne 0 0
      .seq (.circuit (Circuit.CNOT cIn x0 hcx0 ;;ᶜ Circuit.CNOT cIn y0 hcy0))
        (.seq
          (.seq (DynamicCircuit.andCompute x0 y0 c0 hxc0 hyc0)
            (.seq
              (.seq (.circuit (Circuit.CNOT cIn c0 hcc0))
                (.seq
                  (gidneyAddAux v c0 (regTail rX) (regTail rY) (regTail rCarry)
                    (by rw [QRegister.disjoint_iff]; intro i j; exact hxy.ne i.succ j.succ)
                    (by rw [QRegister.disjoint_iff]; intro i j; exact hxc.ne i.succ j.succ)
                    (by rw [QRegister.disjoint_iff]; intro i j; exact hyc.ne i.succ j.succ)
                    (fun hm ↦ by
                      rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm
                      exact hxc.ne i.succ 0 hi)
                    (fun hm ↦ by
                      rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm
                      exact hyc.ne i.succ 0 hi)
                    (head_not_mem_regTail_image rCarry))
                  (.circuit (Circuit.CNOT cIn c0 hcc0))))
              (DynamicCircuit.andUncompute v x0 y0 c0 hxy0)))
          (.circuit (Circuit.CNOT cIn y0 hcy0 ;;ᶜ Circuit.CNOT y0 x0 hxy0.symm)))

@[simp]
theorem count_gidneyAddAux_t (v : Var) {b : ℕ} (cIn : Wire n)
    (rX rY : QRegister (b + 1) n) (rCarry : QRegister b n)
    (h1 h2 h3 h4 h5 h6) :
    (gidneyAddAux v cIn rX rY rCarry h1 h2 h3 h4 h5 h6).count PrimitiveGate.T = 4 * b := by
  induction b generalizing cIn with
  | zero => simp [gidneyAddAux]
  | succ b ih =>
      simp only [gidneyAddAux, DynamicCircuit.count, Circuit.count_seq, count_cnot_t,
        DynamicCircuit.count_andCompute_t, DynamicCircuit.count_andUncompute_t, ih]
      omega

@[simp]
theorem count_gidneyAddAux_toff (v : Var) {b : ℕ} (cIn : Wire n)
    (rX rY : QRegister (b + 1) n) (rCarry : QRegister b n)
    (h1 h2 h3 h4 h5 h6) :
    (gidneyAddAux v cIn rX rY rCarry h1 h2 h3 h4 h5 h6).count PrimitiveGate.TOFF = 0 := by
  induction b generalizing cIn with
  | zero => simp [gidneyAddAux]
  | succ b ih => simp [gidneyAddAux, ih]

/-- Modular addition permutation on `BitAssignment n`: adds `regNat rY β + (β cIn).val` into `rX`
modulo `2 ^ b`, leaving all wires outside `rX` unchanged. -/
noncomputable def addRegPerm {b : ℕ} (cIn : Wire n) (rX rY : QRegister b n)
    (hxy : rX.DisjointWires rY) (hcx : cIn ∉ rX.image) : Equiv.Perm (BitAssignment n) where
  toFun β := setRegNat β rX (regNat rX β + regNat rY β + (β cIn).val)
  invFun β := setRegNat β rX (regNat rX β + 2 ^ b - (regNat rY β + (β cIn).val) % 2 ^ b)
  left_inv β := by
    have hy : regNat rY (setRegNat β rX (regNat rX β + regNat rY β + (β cIn).val)) = regNat rY β :=
      by
      unfold regNat localIdx
      congr 1; apply congrArg (basisBits b).symm; funext i
      exact setRegNat_apply_outside _ _ _ _ (hxy.apply_not_mem_left i)
    have hc : setRegNat β rX (regNat rX β + regNat rY β + (β cIn).val) cIn = β cIn :=
      setRegNat_apply_outside _ _ _ _ hcx
    have hx := regNat_setRegNat β rX (regNat rX β + regNat rY β + (β cIn).val)
    dsimp only
    rw [hy, hc, hx]
    have hlt := regNat_lt rX β
    have hmod : ((regNat rX β + regNat rY β + (β cIn).val) % 2 ^ b + 2 ^ b -
        (regNat rY β + (β cIn).val) % 2 ^ b) % 2 ^ b = regNat rX β := by
      have hpos : 0 < 2 ^ b := Nat.two_pow_pos b
      have h1 : (regNat rY β + (β cIn).val) % 2 ^ b < 2 ^ b := Nat.mod_lt _ hpos
      have h2 : (regNat rX β + regNat rY β + (β cIn).val) % 2 ^ b =
          (regNat rX β + (regNat rY β + (β cIn).val) % 2 ^ b) % 2 ^ b := by
        rw [Nat.add_assoc, Nat.add_mod, Nat.add_mod (regNat rX β), Nat.mod_mod]
      rw [h2]
      by_cases hsum : regNat rX β + (regNat rY β + (β cIn).val) % 2 ^ b < 2 ^ b
      · rw [Nat.mod_eq_of_lt hsum]
        have : regNat rX β + (regNat rY β + (β cIn).val) % 2 ^ b + 2 ^ b -
            (regNat rY β + (β cIn).val) % 2 ^ b = regNat rX β + 2 ^ b := by omega
        rw [this, Nat.add_mod_right, Nat.mod_eq_of_lt hlt]
      · have hlt2 : regNat rX β + (regNat rY β + (β cIn).val) % 2 ^ b - 2 ^ b < 2 ^ b := by omega
        have hm : (regNat rX β + (regNat rY β + (β cIn).val) % 2 ^ b) % 2 ^ b =
            regNat rX β + (regNat rY β + (β cIn).val) % 2 ^ b - 2 ^ b := by
          have :=
            Nat.mod_eq_sub_mod (show 2 ^ b ≤ regNat rX β + (regNat rY β +
            (β cIn).val) % 2 ^ b by omega)
          rw [this, Nat.mod_eq_of_lt hlt2]
        rw [hm]
        have : regNat rX β + (regNat rY β + (β cIn).val) % 2 ^ b - 2 ^ b + 2 ^ b -
            (regNat rY β + (β cIn).val) % 2 ^ b = regNat rX β := by omega
        rw [this, Nat.mod_eq_of_lt hlt]
    funext q
    by_cases hq : q ∈ rX.image
    · rw [QRegister.mem_image] at hq
      obtain ⟨i, rfl⟩ := hq
      rw [setRegNat_apply_reg]
      have htb := regNat_testBit rX β i
      have htb_mod : ∀ x : ℕ, x.testBit i.val = (x % 2 ^ b).testBit i.val := fun x ↦ by
        rw [Nat.testBit_mod_two_pow]; simp [i.isLt]
      rw [htb_mod, hmod]
      simp only [htb]
      rcases bit_cases (β (rX i)) with hb | hb <;> simp [hb]
    · rw [setRegNat_apply_outside _ _ _ _ hq, setRegNat_apply_outside _ _ _ _ hq]
  right_inv β := by
    let s := (regNat rY β + (β cIn).val) % 2 ^ b
    have hy : regNat rY (setRegNat β rX (regNat rX β + 2 ^ b - s)) = regNat rY β := by
      unfold regNat localIdx
      congr 1; apply congrArg (basisBits b).symm; funext i
      exact setRegNat_apply_outside _ _ _ _ (hxy.apply_not_mem_left i)
    have hc : setRegNat β rX (regNat rX β + 2 ^ b - s) cIn = β cIn :=
      setRegNat_apply_outside _ _ _ _ hcx
    have hx := regNat_setRegNat β rX (regNat rX β + 2 ^ b - s)
    dsimp only
    rw [hy, hc, hx]
    have hlt := regNat_lt rX β
    have hs : s < 2 ^ b := Nat.mod_lt _ (Nat.two_pow_pos b)
    have hmod : ((regNat rX β + 2 ^ b - s) % 2 ^ b + regNat rY β + (β cIn).val) % 2 ^ b =
        regNat rX β := by
      have hm1 : ((regNat rX β + 2 ^ b - s) % 2 ^ b + regNat rY β + (β cIn).val) % 2 ^ b =
          ((regNat rX β + 2 ^ b - s) + s) % 2 ^ b := by
        rw [Nat.add_assoc, Nat.add_mod, Nat.mod_mod, Nat.add_mod (regNat rX β + 2 ^ b - s),
          Nat.mod_mod]
      rw [hm1]
      have : regNat rX β + 2 ^ b - s + s = regNat rX β + 2 ^ b := by omega
      rw [this, Nat.add_mod_right, Nat.mod_eq_of_lt hlt]
    funext q
    by_cases hq : q ∈ rX.image
    · rw [QRegister.mem_image] at hq
      obtain ⟨i, rfl⟩ := hq
      rw [setRegNat_apply_reg]
      have htb := regNat_testBit rX β i
      have htb_mod : ∀ x : ℕ, x.testBit i.val = (x % 2 ^ b).testBit i.val := fun x ↦ by
        rw [Nat.testBit_mod_two_pow]; simp [i.isLt]
      rw [htb_mod, hmod]
      simp only [htb]
      rcases bit_cases (β (rX i)) with hb | hb <;> simp [hb]
    · rw [setRegNat_apply_outside _ _ _ _ hq, setRegNat_apply_outside _ _ _ _ hq]

/-- Ripple-carry modular addition unitary `|x, y⟩ ↦ |x, (x + y) mod 2^b⟩`. -/
noncomputable def addRegUnitary {b : ℕ} (cIn : Wire n) (rX rY : QRegister b n)
    (hxy : rX.DisjointWires rY) (hcx : cIn ∉ rX.image) : Unitary (2 ^ n) :=
  permBitsUnitary (addRegPerm cIn rX rY hxy hcx)

/-- Majority carry bit identity in `ZMod 2`: `c + (x + c) * (y + c) = (x.val + y.val + c.val) / 2`.
-/
theorem zmod2_maj_val (x y c : ZMod 2) :
    (c + (x + c) * (y + c)).val = (x.val + y.val + c.val) / 2 := by
  fin_cases x <;> fin_cases y <;> fin_cases c <;> decide

/-- Sum bit identity in `ZMod 2`: `(x + y + c).val = (x.val + y.val + c.val) % 2`. -/
theorem zmod2_sum3_val (x y c : ZMod 2) :
    (x + y + c).val = (x.val + y.val + c.val) % 2 := by
  fin_cases x <;> fin_cases y <;> fin_cases c <;> decide

theorem cleanSim_gidneyAddAux [DecidableEq Var] (v : Var) :
    ∀ {b : ℕ} (cIn : Wire n) (rX rY : QRegister (b + 1) n) (rCarry : QRegister b n)
      (hxy : rX.DisjointWires rY)
      (hxc : rX.DisjointWires rCarry) (hyc : rY.DisjointWires rCarry)
      (hcx : cIn ∉ rX.image) (hcy : cIn ∉ rY.image) (hcc : cIn ∉ rCarry.image),
      CleanSim v rCarry (addRegUnitary cIn rX rY hxy hcx)
        (gidneyAddAux v cIn rX rY rCarry hxy hxc hyc hcx hcy hcc)
  | 0, cIn, rX, rY, rCarry, hxy, _, _, hcx, _, _ => by
      have h1 := CleanSim.of_circuit_disjoint v rCarry
        (Circuit.CNOT cIn (rX 0) (QRegister.ne_apply_of_not_mem_image rX cIn hcx 0))
        (by simp [QRegister.image])
      have h2 := CleanSim.of_circuit_disjoint v rCarry
        (Circuit.CNOT (rY 0) (rX 0) (hxy.ne 0 0).symm)
        (by simp [QRegister.image])
      have hseq := h1.seq h2
      have hUeq :
          (Circuit.CNOT (rY 0) (rX 0) (hxy.ne 0 0).symm).eval *
            (Circuit.CNOT cIn (rX 0) (QRegister.ne_apply_of_not_mem_image rX cIn hcx 0)).eval =
          addRegUnitary cIn rX rY hxy hcx := by
        apply unitary_ext_ket
        intro β
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_CNOT, addRegUnitary,
          permBitsUnitary_mulVec_ket, addRegPerm, Equiv.coe_fn_mk]
        congr 1
        funext q
        by_cases hq : q = rX 0
        · subst hq
          have hne_yx : rY 0 ≠ rX 0 := (hxy.ne 0 0).symm
          rw [Function.update_self, Function.update_of_ne hne_yx, Function.update_self,
            setRegNat_apply_reg, regNat_succ, regNat_succ, regNat_zero_width, regNat_zero_width]
          simp only [mul_zero, add_zero, Fin.val_zero, Nat.testBit_zero]
          have hsum := zmod2_sum3_val (β (rX 0)) (β (rY 0)) (β cIn)
          have hr : β (rX 0) + β cIn + β (rY 0) = β (rX 0) + β (rY 0) + β cIn := by ring
          rw [hr]
          rcases bit_cases (β (rX 0) + β (rY 0) + β cIn) with hs | hs
          · rw [hs] at hsum ⊢
            have hm : ((β (rX 0)).val + (β (rY 0)).val + (β cIn).val) % 2 = 0 := hsum.symm
            simp [hm]
          · rw [hs] at hsum ⊢
            have hm : ((β (rX 0)).val + (β (rY 0)).val + (β cIn).val) % 2 = 1 := hsum.symm
            simp [hm]
        · have hnot : q ∉ rX.image := by
            rw [QRegister.mem_image]; rintro ⟨i, rfl⟩; fin_cases i; exact hq rfl
          rw [Function.update_of_ne hq, Function.update_of_ne hq,
            setRegNat_apply_outside _ _ _ _ hnot]
      rwa [hUeq] at hseq
  | b + 1, cIn, rX, rY, rCarry, hxy, hxc, hyc, hcx, hcy, hcc => by
      let x0 := rX 0
      let y0 := rY 0
      let c0 := rCarry 0
      have hcx0 : cIn ≠ x0 := QRegister.ne_apply_of_not_mem_image rX cIn hcx 0
      have hcy0 : cIn ≠ y0 := QRegister.ne_apply_of_not_mem_image rY cIn hcy 0
      have hcc0 : cIn ≠ c0 := QRegister.ne_apply_of_not_mem_image rCarry cIn hcc 0
      have hxy0 : x0 ≠ y0 := hxy.ne 0 0
      have hxc0 : x0 ≠ c0 := hxc.ne 0 0
      have hyc0 : y0 ≠ c0 := hyc.ne 0 0
      have hdisj_c : (QRegister.singleton c0).DisjointWires (regTail rCarry) := by
        rw [QRegister.disjoint_iff]
        intro i j heq; exact Fin.succ_ne_zero j (rCarry.wires.injective heq.symm)
      have hih := cleanSim_gidneyAddAux v c0 (regTail rX) (regTail rY) (regTail rCarry)
        (by rw [QRegister.disjoint_iff]; intro i j; exact hxy.ne i.succ j.succ)
        (by rw [QRegister.disjoint_iff]; intro i j; exact hxc.ne i.succ j.succ)
        (by rw [QRegister.disjoint_iff]; intro i j; exact hyc.ne i.succ j.succ)
        (fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hxc.ne i.succ 0 hi)
        (fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hyc.ne i.succ 0 hi)
        (head_not_mem_regTail_image rCarry)
      have hcnot_c0_disj : Disjoint (Circuit.CNOT cIn c0 hcc0).support (regTail rCarry).image := by
        rw [Circuit.support_cnot, Finset.disjoint_left]
        intro w hw hmem
        simp only [Finset.mem_insert, Finset.mem_singleton] at hw
        rcases hw with rfl | rfl
        · exact hcc (regTail_image_subset rCarry hmem)
        · exact head_not_mem_regTail_image rCarry hmem
      have hcnot_c0 := CleanSim.of_circuit_disjoint v (regTail rCarry)
        (Circuit.CNOT cIn c0 hcc0) hcnot_c0_disj
      have hmid := hcnot_c0.seq (hih.seq hcnot_c0)
      let T0 := (Circuit.TOFF x0 y0 c0 hxy0 hxc0 hyc0).eval
      let U_mid := ((Circuit.CNOT cIn c0 hcc0).eval *
        addRegUnitary c0 (regTail rX) (regTail rY)
          (by rw [QRegister.disjoint_iff]; intro i j; exact hxy.ne i.succ j.succ)
          (fun hm ↦ by
            rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hxc.ne i.succ 0 hi)) *
        (Circuit.CNOT cIn c0 hcc0).eval
      have hcomm_c0 : (T0 * U_mid * T0).1 * (QRegister.singleton c0).basisOutcomeProjector 0 =
          (QRegister.singleton c0).basisOutcomeProjector 0 * (T0 * U_mid * T0).1 := by
        have hc0_not_rx : c0 ∉ (regTail rX).image := fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hxc.ne i.succ 0 hi
        have hx0_not_rx : x0 ∉ (regTail rX).image := head_not_mem_regTail_image rX
        have hy0_not_rx : y0 ∉ (regTail rX).image := fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hxy.ne i.succ 0 hi
        have hcIn_not_rx : cIn ∉ (regTail rX).image :=
          fun hm ↦ hcx (regTail_image_subset rX hm)
        let f : BitAssignment n → BitAssignment n := fun β ↦
          let β1 := Function.update β c0 (β c0 + β x0 * β y0)
          let β2 := Function.update β1 c0 (β1 c0 + β1 cIn)
          let β3 :=
            setRegNat β2 (regTail rX) (regNat (regTail rX) β2 + regNat (regTail rY) β2 +
            (β2 c0).val)
          let β4 := Function.update β3 c0 (β3 c0 + β3 cIn)
          Function.update β4 c0 (β4 c0 + β4 x0 * β4 y0)
        refine comm_singleton_projector_of_ket_perm (T0 * U_mid * T0) c0 f (fun β ↦ ?_)
          (fun β ↦ ?_)
        · simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, T0, U_mid, ket_TOFF, ket_CNOT,
            addRegUnitary, permBitsUnitary_mulVec_ket, addRegPerm, Equiv.coe_fn_mk, f]
        · dsimp only [f]
          simp only [Function.update_self, setRegNat_apply_outside _ _ _ _ hc0_not_rx,
            setRegNat_apply_outside _ _ _ _ hx0_not_rx,
            setRegNat_apply_outside _ _ _ _ hy0_not_rx,
            setRegNat_apply_outside _ _ _ _ hcIn_not_rx,
            Function.update_of_ne hcc0, Function.update_of_ne hxc0, Function.update_of_ne hyc0]
          calc β c0 + β x0 * β y0 + β cIn + β cIn + β x0 * β y0
              = β c0 + (β cIn + β cIn) + (β x0 * β y0 + β x0 * β y0) := by ring
            _ = β c0 := by simp [CharTwo.add_self_eq_zero]
      have hx0_not_tail : x0 ∉ (regTail rCarry).image := fun hm ↦ by
        rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hxc.ne 0 i.succ hi.symm
      have hy0_not_tail : y0 ∉ (regTail rCarry).image := fun hm ↦ by
        rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hyc.ne 0 i.succ hi.symm
      have hbr := CleanSim.tempAnd_bracket v x0 y0 c0 (regTail rCarry) hxy0 hxc0 hyc0
        hdisj_c hx0_not_tail hy0_not_tail hmid hcomm_c0
      have hsub_eq : ((QRegister.singleton c0).concat (regTail rCarry) hdisj_c).image =
          rCarry.image := image_singleton_concat_regTail rCarry hdisj_c
      have hbr_carry : CleanSim v rCarry (T0 * U_mid * T0) _ :=
        hbr.expand_anc (by rw [hsub_eq]) (by
          have hP :
            ((QRegister.singleton c0).concat (regTail rCarry) hdisj_c).basisOutcomeProjector 0 =
              rCarry.basisOutcomeProjector 0 := by
            apply matrix_ext_ket; intro β
            rw [ket_reg_projector_zero, ket_reg_projector_zero]
            have hiff : (∀ i : Fin (1 + b),
              β (((QRegister.singleton c0).concat (regTail rCarry) hdisj_c) i) = 0) ↔
                ∀ j : Fin (b + 1), β (rCarry j) = 0 := by
              constructor
              · intro hall j
                refine Fin.cases ?_ ?_ j
                · simpa [c0] using hall (Fin.castAdd b 0)
                · intro i'; simpa using hall (Fin.natAdd 1 i')
              · intro hall i
                refine Fin.addCases ?_ ?_ i
                · intro i0; fin_cases i0; simpa [c0] using hall 0
                · intro j; simpa using hall j.succ
            by_cases h : ∀ j : Fin (b + 1), β (rCarry j) = 0
            · simp [h, hiff.mpr h]
            · have : ¬ ∀ i : Fin (1 + b),
                β (((QRegister.singleton c0).concat (regTail rCarry) hdisj_c) i) = 0 :=
                fun ha ↦ h (hiff.mp ha)
              simp [h, this]
          rw [← hP]; exact hbr.1)
      have hpre := CleanSim.of_circuit_disjoint v rCarry
        (Circuit.CNOT cIn x0 hcx0 ;;ᶜ Circuit.CNOT cIn y0 hcy0) (by
          rw [Circuit.support_seq, Circuit.support_cnot, Circuit.support_cnot, Finset.disjoint_left]
          intro w hw hmem
          simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hw
          rcases hw with (rfl | rfl) | (rfl | rfl)
          · exact hcc hmem
          · exact hxc.apply_not_mem_right 0 hmem
          · exact hcc hmem
          · exact hyc.apply_not_mem_right 0 hmem)
      have hpost := CleanSim.of_circuit_disjoint v rCarry
        (Circuit.CNOT cIn y0 hcy0 ;;ᶜ Circuit.CNOT y0 x0 hxy0.symm) (by
          rw [Circuit.support_seq, Circuit.support_cnot, Circuit.support_cnot, Finset.disjoint_left]
          intro w hw hmem
          simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hw
          rcases hw with (rfl | rfl) | (rfl | rfl)
          · exact hcc hmem
          · exact hyc.apply_not_mem_right 0 hmem
          · exact hyc.apply_not_mem_right 0 hmem
          · exact hxc.apply_not_mem_right 0 hmem)
      have hfull := hpre.seq (hbr_carry.seq hpost)
      have hcomm_target : (addRegUnitary cIn rX rY hxy hcx).1 * rCarry.basisOutcomeProjector 0 =
          rCarry.basisOutcomeProjector 0 * (addRegUnitary cIn rX rY hxy hcx).1 := by
        apply comm_projector_of_ket
        intro β
        rw [addRegUnitary, permBitsUnitary_mulVec_ket, addRegPerm, Equiv.coe_fn_mk,
          ket_reg_projector_zero]
        have hbit : ∀ i : Fin (b + 1),
            setRegNat β rX (regNat rX β + regNat rY β + (β cIn).val) (rCarry i) = β (rCarry i) :=
          fun i ↦ setRegNat_apply_outside _ _ _ _ (hxc.apply_not_mem_left i)
        simp [hbit]
      apply hfull.congr hcomm_target
      apply matrix_ext_ket
      intro β
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases hrc0 : ∀ i : Fin (b + 1), β (rCarry i) = 0
      · rw [ite_eq_left hrc0]
        simp only [T0, U_mid, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, eval_seq_mulVec,
          ket_CNOT, ket_TOFF, addRegUnitary, permBitsUnitary_mulVec_ket, addRegPerm,
          Equiv.coe_fn_mk]
        have hc0_val : β c0 = 0 := hrc0 0
        have hc0_not_rx : c0 ∉ (regTail rX).image := fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hxc.ne i.succ 0 hi
        have hx0_not_rx : x0 ∉ (regTail rX).image := head_not_mem_regTail_image rX
        have hy0_not_rx : y0 ∉ (regTail rX).image := fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hxy.ne i.succ 0 hi
        have hcIn_not_rx : cIn ∉ (regTail rX).image := fun hm ↦ hcx (regTail_image_subset rX hm)
        have h_rx_tail : ∀ vy v1 v2 : ZMod 2,
            regNat (regTail rX) (Function.update (Function.update (Function.update
              (Function.update β x0 (β x0 + β cIn)) y0 vy) c0 v1) c0 v2) =
            regNat (regTail rX) β := fun vy v1 v2 ↦ by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits (b + 1)).symm; funext i
          simp only [regTail_apply]
          dsimp only [x0, y0, c0]
          rw [Function.update_of_ne (hxc.ne i.succ 0), Function.update_of_ne (hxc.ne i.succ 0),
            Function.update_of_ne (hxy.ne i.succ 0),
            Function.update_of_ne (fun h ↦ Fin.succ_ne_zero i (rX.wires.injective h))]
        have h_ry_tail : ∀ vy v1 v2 : ZMod 2,
            regNat (regTail rY) (Function.update (Function.update (Function.update
              (Function.update β x0 (β x0 + β cIn)) y0 vy) c0 v1) c0 v2) =
            regNat (regTail rY) β := fun vy v1 v2 ↦ by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits (b + 1)).symm; funext i
          simp only [regTail_apply]
          dsimp only [x0, y0, c0]
          rw [Function.update_of_ne (hyc.ne i.succ 0), Function.update_of_ne (hyc.ne i.succ 0),
            Function.update_of_ne (fun h ↦ Fin.succ_ne_zero i (rY.wires.injective h)),
            Function.update_of_ne (hxy.ne 0 i.succ).symm]
        have h_c0_val :
            (let β1 := Function.update (Function.update β x0 (β x0 + β cIn)) y0
               (Function.update β x0 (β x0 + β cIn) y0 + Function.update β x0 (β x0 + β cIn) cIn)
             let β2 := Function.update β1 c0 (β1 c0 + β1 x0 * β1 y0)
             let β3 := Function.update β2 c0 (β2 c0 + β2 cIn)
             β3 c0) =
            β cIn + (β x0 + β cIn) * (β y0 + β cIn) := by
          simp only [Function.update_self, Function.update_of_ne hyc0.symm,
            Function.update_of_ne hxc0.symm, Function.update_of_ne hxy0,
            Function.update_of_ne hxy0.symm, Function.update_of_ne hcc0,
            Function.update_of_ne hcy0, Function.update_of_ne hcx0,
            hc0_val, zero_add]
          ring
        apply congrArg ket
        funext q
        by_cases hq_rx : q ∈ rX.image
        · rw [QRegister.mem_image] at hq_rx
          obtain ⟨i, rfl⟩ := hq_rx
          rw [setRegNat_apply_reg, regNat_succ rX β, regNat_succ rY β]
          refine Fin.cases ?_ ?_ i
          · -- Bit 0 of rX: sum bit
            rw [show rX 0 = x0 from rfl]
            change _ = if ((β x0).val + 2 * regNat (regTail rX) β +
                ((β y0).val + 2 * regNat (regTail rY) β) + (β cIn).val).testBit 0 then 1 else 0
            simp only [Function.update_self, Function.update_of_ne hxy0,
              Function.update_of_ne hxy0.symm, Function.update_of_ne hxc0,
              Function.update_of_ne hxc0.symm, Function.update_of_ne hyc0,
              Function.update_of_ne hyc0.symm, Function.update_of_ne hcy0,
              Function.update_of_ne hcx0, Function.update_of_ne hcc0,
              setRegNat_apply_outside _ _ _ _ hx0_not_rx,
              setRegNat_apply_outside _ _ _ _ hy0_not_rx,
              setRegNat_apply_outside _ _ _ _ hcIn_not_rx,
              Nat.testBit_zero]
            have hbit0 : β x0 + β cIn + (β y0 + β cIn + β cIn) = β x0 + β y0 + β cIn := by
              calc β x0 + β cIn + (β y0 + β cIn + β cIn)
                  = β x0 + β y0 + β cIn + (β cIn + β cIn) := by ring
                _ = β x0 + β y0 + β cIn := by rw [CharTwo.add_self_eq_zero, add_zero]
            rw [hbit0]
            have hsum := zmod2_sum3_val (β x0) (β y0) (β cIn)
            have hmod2 : ((β x0).val + 2 * regNat (regTail rX) β +
                ((β y0).val + 2 * regNat (regTail rY) β) + (β cIn).val) % 2 =
                ((β x0).val + (β y0).val + (β cIn).val) % 2 := by omega
            rw [hmod2, ← hsum]
            rcases bit_cases (β x0 + β y0 + β cIn) with hs | hs <;> simp [hs, ZMod.val_one]
          · -- Bit i.succ of rX: comes from recursive add on regTail rX with carry-in maj
            intro j
            have hne_x0 : rX j.succ ≠ x0 := fun h ↦ Fin.succ_ne_zero j (rX.wires.injective h)
            have hne_y0 : rX j.succ ≠ y0 := hxy.ne j.succ 0
            have hne_c0 : rX j.succ ≠ c0 := hxc.ne j.succ 0
            rw [Function.update_of_ne hne_x0, Function.update_of_ne hne_y0,
              Function.update_of_ne hne_c0, Function.update_of_ne hne_c0,
              show rX j.succ = regTail rX j from rfl, setRegNat_apply_reg,
              h_rx_tail, h_ry_tail]
            simp only [Function.update_self, Function.update_of_ne hyc0.symm,
              Function.update_of_ne hxc0.symm, Function.update_of_ne hxy0,
              Function.update_of_ne hxy0.symm, Function.update_of_ne hcc0,
              Function.update_of_ne hcy0, Function.update_of_ne hcx0,
              hc0_val, zero_add]
            rw [show (β x0 + β cIn) * (β y0 + β cIn) + β cIn =
                β cIn + (β x0 + β cIn) * (β y0 + β cIn) by ring,
              zmod2_maj_val, Fin.val_succ, Nat.testBit_succ]
            have hdiv2 : ((β x0).val + 2 * regNat (regTail rX) β +
                ((β y0).val + 2 * regNat (regTail rY) β) + (β cIn).val) / 2 =
                regNat (regTail rX) β + regNat (regTail rY) β +
                  ((β x0).val + (β y0).val + (β cIn).val) / 2 := by omega
            rw [hdiv2]
        · rw [setRegNat_apply_outside _ _ _ _ hq_rx]
          have hq_not_rx_tail : q ∉ (regTail rX).image :=
            fun hm ↦ hq_rx (regTail_image_subset rX hm)
          have hq_ne_x0 : q ≠ x0 :=
            fun heq ↦ hq_rx (by rw [heq, QRegister.mem_image]; exact ⟨0, rfl⟩)
          by_cases hq_y0 : q = y0
          · rw [hq_y0]
            simp only [Function.update_of_ne hxy0.symm, Function.update_of_ne hxy0,
              Function.update_self, Function.update_of_ne hyc0, Function.update_of_ne hyc0.symm,
              setRegNat_apply_outside _ _ _ _ hy0_not_rx,
              setRegNat_apply_outside _ _ _ _ hcIn_not_rx, Function.update_of_ne hcc0,
              Function.update_of_ne hcy0, Function.update_of_ne hcx0]
            rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
          · by_cases hq_c0 : q = c0
            · rw [hq_c0]
              simp only [Function.update_of_ne hxc0.symm, Function.update_of_ne hxc0,
                Function.update_of_ne hyc0.symm, Function.update_of_ne hyc0,
                Function.update_of_ne hxy0, Function.update_of_ne hxy0.symm,
                Function.update_self, setRegNat_apply_outside _ _ _ _ hc0_not_rx,
                setRegNat_apply_outside _ _ _ _ hx0_not_rx,
                setRegNat_apply_outside _ _ _ _ hy0_not_rx,
                setRegNat_apply_outside _ _ _ _ hcIn_not_rx,
                Function.update_of_ne hcc0, Function.update_of_ne hcy0, Function.update_of_ne hcx0,
                hc0_val, zero_add]
              calc (β x0 + β cIn) * (β y0 + β cIn) + β cIn + β cIn +
                    (β x0 + β cIn) * (β y0 + β cIn)
                  = ((β x0 + β cIn) * (β y0 + β cIn) + (β x0 + β cIn) * (β y0 + β cIn)) +
                      (β cIn + β cIn) := by ring
                _ = 0 := by simp [CharTwo.add_self_eq_zero]
            · simp only [Function.update_of_ne hq_ne_x0, Function.update_of_ne hq_y0,
                Function.update_of_ne hq_c0, setRegNat_apply_outside _ _ _ _ hq_not_rx_tail]
      · simp [hrc0]

/-- Phase-gradient vector on `b` qubits, definitionally identical to `phaseGradientState b`. -/
noncomputable def phaseGradVec (b : ℕ) : Fin (2 ^ b) → ℂ :=
  fun k ↦ (√(2 ^ b) : ℂ)⁻¹ * Complex.exp (-(2 * π * Complex.I * k.val) / 2 ^ b)

/-- Modular shift permutation `k ↦ (k + y) % 2^b` on `Fin (2^b)`. -/
def addModPerm (b : ℕ) (y : ℕ) : Equiv.Perm (Fin (2 ^ b)) where
  toFun k := ⟨(k.val + y) % 2 ^ b, Nat.mod_lt _ (Nat.two_pow_pos b)⟩
  invFun k := ⟨(k.val + 2 ^ b - y % 2 ^ b) % 2 ^ b, Nat.mod_lt _ (Nat.two_pow_pos b)⟩
  left_inv k := by
    ext
    have hlt := k.isLt
    have hy : y % 2 ^ b < 2 ^ b := Nat.mod_lt _ (Nat.two_pow_pos b)
    have h1 : (k.val + y) % 2 ^ b = (k.val + y % 2 ^ b) % 2 ^ b := by
      rw [Nat.add_mod, Nat.add_mod k.val (y % 2 ^ b), Nat.mod_mod]
    dsimp only
    rw [h1]
    by_cases hsum : k.val + y % 2 ^ b < 2 ^ b
    · rw [Nat.mod_eq_of_lt hsum]
      have : k.val + y % 2 ^ b + 2 ^ b - y % 2 ^ b = k.val + 2 ^ b := by omega
      rw [this, Nat.add_mod_right, Nat.mod_eq_of_lt hlt]
    · have hlt2 : k.val + y % 2 ^ b - 2 ^ b < 2 ^ b := by omega
      have hm : (k.val + y % 2 ^ b) % 2 ^ b = k.val + y % 2 ^ b - 2 ^ b := by
        rw [Nat.mod_eq_sub_mod (by omega), Nat.mod_eq_of_lt hlt2]
      rw [hm]
      have : k.val + y % 2 ^ b - 2 ^ b + 2 ^ b - y % 2 ^ b = k.val := by omega
      rw [this, Nat.mod_eq_of_lt hlt]
  right_inv k := by
    ext
    have hlt := k.isLt
    have hy : y % 2 ^ b < 2 ^ b := Nat.mod_lt _ (Nat.two_pow_pos b)
    dsimp only
    have hmod1 : ((k.val + 2 ^ b - y % 2 ^ b) % 2 ^ b + y) % 2 ^ b =
        ((k.val + 2 ^ b - y % 2 ^ b) + y % 2 ^ b) % 2 ^ b := by
      rw [Nat.add_mod, Nat.mod_mod, Nat.add_mod (k.val + 2 ^ b - y % 2 ^ b), Nat.mod_mod]
    rw [hmod1]
    have h2 : k.val + 2 ^ b - y % 2 ^ b + y % 2 ^ b = k.val + 2 ^ b := by omega
    rw [h2, Nat.add_mod_right, Nat.mod_eq_of_lt hlt]

/-- Exact phase-gradient kickback identity: adding `y` mod `2^b` into `phaseGradVec b`
multiplies the state by `exp(2π i y / 2^b)` and leaves `phaseGradVec b` intact. -/
theorem addModPerm_mulVec_phaseGradVec (b y : ℕ) :
    (Operator.permutationUnitary (addModPerm b y)).1 *ᵥ phaseGradVec b =
      Complex.exp (2 * π * Complex.I * y / 2 ^ b) • phaseGradVec b := by
  funext k
  have hmv : ((Operator.permutationUnitary (addModPerm b y)).1 *ᵥ phaseGradVec b) k =
      phaseGradVec b ((addModPerm b y).symm k) := by
    simp only [Operator.permutationUnitary, Matrix.mulVec, dotProduct, Equiv.Perm.permMatrix,
      PEquiv.toMatrix_apply, Equiv.toPEquiv_apply, Option.mem_def, Option.some.injEq]
    change ∑ j, (if (addModPerm b y).symm k = j then (1 : ℂ) else 0) * phaseGradVec b j = _
    simp
  rw [hmv]
  simp only [Pi.smul_apply, smul_eq_mul, phaseGradVec]
  have h2b : ((2 : ℂ) ^ b) ≠ 0 := pow_ne_zero b (by norm_num)
  have hcast : ((addModPerm b y).symm k).val + y ≡ k.val [MOD 2 ^ b] := by
    change (((addModPerm b y).symm k).val + y) % 2 ^ b = k.val % 2 ^ b
    have h := congrArg Fin.val ((addModPerm b y).apply_symm_apply k)
    simpa [addModPerm, Nat.mod_eq_of_lt k.isLt] using h
  obtain ⟨q, hq⟩ : ∃ q : ℤ, ((((addModPerm b y).symm k).val : ℤ) + y) - k.val = q * (2 ^ b : ℤ) :=
    by
    have hdvd : (2 ^ b : ℤ) ∣ ((((addModPerm b y).symm k).val : ℤ) + y) - k.val := by
      rw [← Int.modEq_iff_dvd]
      exact Int.natCast_modEq_iff.mpr hcast.symm
    obtain ⟨q, hq⟩ := hdvd
    exact ⟨q, by linarith⟩
  have hqC : ((((addModPerm b y).symm k).val : ℂ) + (y : ℂ)) - (k.val : ℂ) =
      (q : ℂ) * ((2 : ℂ) ^ b) := by
    exact_mod_cast hq
  have hexp_eq :
      -(2 * π * Complex.I * (((addModPerm b y).symm k).val : ℂ)) / 2 ^ b =
        (2 * π * Complex.I * (y : ℂ)) / 2 ^ b +
          (-(2 * π * Complex.I * (k.val : ℂ)) / 2 ^ b) + (-(q : ℂ)) * (2 * π * Complex.I) := by
    have hmul : -(2 * π * Complex.I * (((addModPerm b y).symm k).val : ℂ)) =
        2 * π * Complex.I * (y : ℂ) + -(2 * π * Complex.I * (k.val : ℂ)) +
          -(q : ℂ) * (2 * π * Complex.I) * (2 : ℂ) ^ b := by
      have h1 := congrArg (fun z : ℂ ↦ -(2 * π * Complex.I) * z) hqC
      linear_combination h1
    rw [hmul]
    field_simp [h2b]
  rw [hexp_eq, Complex.exp_add, Complex.exp_add]
  have hper : Complex.exp (-(q : ℂ) * (2 * π * Complex.I)) = 1 := by
    have := Complex.exp_int_mul_two_pi_mul_I (-q)
    simpa [Int.cast_neg] using this
  rw [hper, mul_one]
  ring

end GidneyAdder

/-! ## Section 4: Carry-Out Unsigned Comparator (`ltReg`, `4 * w` `T`, `0` `TOFF`) -/

section Comparator

variable {Var : Type} {n : ℕ}

/-- Recursive Gidney carry chain computing `carry_out(rA + rB + cIn ≥ 2^(w+1))` into `out`
without modifying `rA`, `rB`, or `cIn`, using `4 * (w + 1)` `T` gates (`0` `TOFF`). -/
def carryOutAux (v : Var) :
    ∀ {w : ℕ} (cIn out : Wire n) (rA rB rCarry : QRegister (w + 1) n)
      (_hab : rA.DisjointWires rB) (_hac : rA.DisjointWires rCarry) (_hbc : rB.DisjointWires rCarry)
      (_hca : cIn ∉ rA.image) (_hcb : cIn ∉ rB.image) (_hcc : cIn ∉ rCarry.image)
      (_hoa : out ∉ rA.image) (_hob : out ∉ rB.image) (_hoc : out ∉ rCarry.image)
      (_hco : cIn ≠ out), DynamicCircuit Var n
  | 0, cIn, out, rA, rB, rCarry, hab, hac, hbc, hca, hcb, hcc, _, _, hoc, _ =>
      let a0 := rA 0; let b0 := rB 0; let c0 := rCarry 0
      have hca0 := QRegister.ne_apply_of_not_mem_image rA cIn hca 0
      have hcb0 := QRegister.ne_apply_of_not_mem_image rB cIn hcb 0
      have hcc0 := QRegister.ne_apply_of_not_mem_image rCarry cIn hcc 0
      have hoc0 := (QRegister.ne_apply_of_not_mem_image rCarry out hoc 0).symm
      .seq (.circuit (Circuit.CNOT cIn a0 hca0 ;;ᶜ Circuit.CNOT cIn b0 hcb0))
        (.seq
          (.seq (DynamicCircuit.andCompute a0 b0 c0 (hac.ne 0 0) (hbc.ne 0 0))
            (.seq
              (.circuit (Circuit.CNOT cIn c0 hcc0 ;;ᶜ Circuit.CNOT c0 out hoc0 ;;ᶜ
                Circuit.CNOT cIn c0 hcc0))
              (DynamicCircuit.andUncompute v a0 b0 c0 (hab.ne 0 0))))
          (.circuit (Circuit.CNOT cIn b0 hcb0 ;;ᶜ Circuit.CNOT cIn a0 hca0)))
  | w + 1, cIn, out, rA, rB, rCarry, hab, hac, hbc, hca, hcb, hcc, hoa, hob, hoc, _ =>
      let a0 := rA 0; let b0 := rB 0; let c0 := rCarry 0
      have hca0 := QRegister.ne_apply_of_not_mem_image rA cIn hca 0
      have hcb0 := QRegister.ne_apply_of_not_mem_image rB cIn hcb 0
      have hcc0 := QRegister.ne_apply_of_not_mem_image rCarry cIn hcc 0
      .seq (.circuit (Circuit.CNOT cIn a0 hca0 ;;ᶜ Circuit.CNOT cIn b0 hcb0))
        (.seq
          (.seq (DynamicCircuit.andCompute a0 b0 c0 (hac.ne 0 0) (hbc.ne 0 0))
            (.seq
              (.seq (.circuit (Circuit.CNOT cIn c0 hcc0))
                (.seq
                  (carryOutAux v c0 out (regTail rA) (regTail rB) (regTail rCarry)
                    (by rw [QRegister.disjoint_iff]; intro i j; exact hab.ne i.succ j.succ)
                    (by rw [QRegister.disjoint_iff]; intro i j; exact hac.ne i.succ j.succ)
                    (by rw [QRegister.disjoint_iff]; intro i j; exact hbc.ne i.succ j.succ)
                    (fun hm ↦ by
                      rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm;
                      exact hac.ne i.succ 0 hi)
                    (fun hm ↦ by
                      rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm;
                      exact hbc.ne i.succ 0 hi)
                    (head_not_mem_regTail_image rCarry)
                    (fun hm ↦ hoa (regTail_image_subset rA hm))
                    (fun hm ↦ hob (regTail_image_subset rB hm))
                    (fun hm ↦ hoc (regTail_image_subset rCarry hm))
                    (QRegister.ne_apply_of_not_mem_image rCarry out hoc 0).symm)
                  (.circuit (Circuit.CNOT cIn c0 hcc0))))
              (DynamicCircuit.andUncompute v a0 b0 c0 (hab.ne 0 0))))
          (.circuit (Circuit.CNOT cIn b0 hcb0 ;;ᶜ Circuit.CNOT cIn a0 hca0)))

@[simp]
theorem count_carryOutAux_t (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rB rCarry : QRegister (w + 1) n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (carryOutAux v cIn out rA rB rCarry h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.T =
      4 * (w + 1) := by
  induction w generalizing cIn with
  | zero => simp [carryOutAux]
  | succ w ih =>
      simp only [carryOutAux, DynamicCircuit.count, Circuit.count_seq, count_cnot_t,
        DynamicCircuit.count_andCompute_t, DynamicCircuit.count_andUncompute_t, ih]
      omega

@[simp]
theorem count_carryOutAux_toff (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rB rCarry : QRegister (w + 1) n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (carryOutAux v cIn out rA rB rCarry h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.TOFF =
      0 := by
  induction w generalizing cIn with
  | zero => simp [carryOutAux]
  | succ w ih => simp [carryOutAux, ih]

/-- Classical involution flipping `out` iff `regNat rA β + regNat rB β + (β cIn).val ≥ 2^w`. -/
noncomputable def carryOutFn {w : ℕ} (cIn out : Wire n) (rA rB : QRegister w n)
    (β : BitAssignment n) : BitAssignment n :=
  Function.update β out (β out + if 2 ^ w ≤ regNat rA β + regNat rB β + (β cIn).val then 1 else 0)

theorem carryOutFn_invol {w : ℕ} (cIn out : Wire n) (rA rB : QRegister w n)
    (hoa : out ∉ rA.image) (hob : out ∉ rB.image) (hco : cIn ≠ out) (β : BitAssignment n) :
    carryOutFn cIn out rA rB (carryOutFn cIn out rA rB β) = β := by
  unfold carryOutFn
  let val : ZMod 2 := β out + if 2 ^ w ≤ regNat rA β + regNat rB β + (β cIn).val then 1 else 0
  have ha : regNat rA (Function.update β out val) = regNat rA β := by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits w).symm; funext i
    exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rA out hoa i).symm val β
  have hb : regNat rB (Function.update β out val) = regNat rB β := by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits w).symm; funext i
    exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rB out hob i).symm val β
  have hc : Function.update β out val cIn = β cIn := Function.update_of_ne hco val β
  change Function.update (Function.update β out val) out
    (Function.update β out val out +
      if 2 ^ w ≤ regNat rA (Function.update β out val) + regNat rB (Function.update β out val) +
        (Function.update β out val cIn).val then 1 else 0) = β
  simp only [ha, hb, hc, Function.update_self, Function.update_idem, val]
  rw [add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]

/-- Carry-out comparison unitary flipping `out` iff `rA + rB + cIn ≥ 2^w`. -/
noncomputable def carryOutUnitary {w : ℕ} (cIn out : Wire n) (rA rB : QRegister w n)
    (hoa : out ∉ rA.image) (hob : out ∉ rB.image) (hco : cIn ≠ out) : Unitary (2 ^ n) :=
  involUnitary (carryOutFn cIn out rA rB) (carryOutFn_invol cIn out rA rB hoa hob hco)

theorem cleanSim_carryOutAux [DecidableEq Var] (v : Var) :
    ∀ {w : ℕ} (cIn out : Wire n) (rA rB rCarry : QRegister (w + 1) n)
      (hab : rA.DisjointWires rB) (hac : rA.DisjointWires rCarry) (hbc : rB.DisjointWires rCarry)
      (hca : cIn ∉ rA.image) (hcb : cIn ∉ rB.image) (hcc : cIn ∉ rCarry.image)
      (hoa : out ∉ rA.image) (hob : out ∉ rB.image) (hoc : out ∉ rCarry.image)
      (hco : cIn ≠ out),
      CleanSim v rCarry (carryOutUnitary cIn out rA rB hoa hob hco)
        (carryOutAux v cIn out rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco)
  | 0, cIn, out, rA, rB, rCarry, hab, hac, hbc, hca, hcb, hcc, hoa, hob, hoc, hco => by
      let a0 := rA 0; let b0 := rB 0; let c0 := rCarry 0
      have hca0 : cIn ≠ a0 := QRegister.ne_apply_of_not_mem_image rA cIn hca 0
      have hcb0 : cIn ≠ b0 := QRegister.ne_apply_of_not_mem_image rB cIn hcb 0
      have hcc0 : cIn ≠ c0 := QRegister.ne_apply_of_not_mem_image rCarry cIn hcc 0
      have hoc0 : c0 ≠ out := (QRegister.ne_apply_of_not_mem_image rCarry out hoc 0).symm
      have hoa0 : a0 ≠ out := (QRegister.ne_apply_of_not_mem_image rA out hoa 0).symm
      have hob0 : b0 ≠ out := (QRegister.ne_apply_of_not_mem_image rB out hob 0).symm
      have hab0 : a0 ≠ b0 := hab.ne 0 0
      have hac0 : a0 ≠ c0 := hac.ne 0 0
      have hbc0 : b0 ≠ c0 := hbc.ne 0 0
      let rEmpty : QRegister 0 n := ⟨⟨Fin.elim0, fun i ↦ i.elim0⟩⟩
      have hdisj0 : (QRegister.singleton c0).DisjointWires rEmpty := by
        rw [QRegister.disjoint_iff]; intro _ j; exact j.elim0
      let cMid := Circuit.CNOT cIn c0 hcc0 ;;ᶜ Circuit.CNOT c0 out hoc0 ;;ᶜ Circuit.CNOT cIn c0 hcc0
      have hmid := CleanSim.of_circuit_disjoint v rEmpty cMid (by simp [QRegister.image])
      let T0 := (Circuit.TOFF a0 b0 c0 hab0 hac0 hbc0).eval
      have hcomm_c0 : (T0 * cMid.eval * T0).1 * (QRegister.singleton c0).basisOutcomeProjector 0 =
          (QRegister.singleton c0).basisOutcomeProjector 0 * (T0 * cMid.eval * T0).1 := by
        let f : BitAssignment n → BitAssignment n := fun β ↦
          let β1 := Function.update β c0 (β c0 + β a0 * β b0)
          let β2 := Function.update β1 c0 (β1 c0 + β1 cIn)
          let β3 := Function.update β2 out (β2 out + β2 c0)
          let β4 := Function.update β3 c0 (β3 c0 + β3 cIn)
          Function.update β4 c0 (β4 c0 + β4 a0 * β4 b0)
        refine comm_singleton_projector_of_ket_perm (T0 * cMid.eval * T0) c0 f (fun β ↦ ?_)
          (fun β ↦ ?_)
        · simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, T0, cMid, eval_seq_mulVec,
            ket_TOFF, ket_CNOT, f]
        · dsimp only [f]
          simp only [Function.update_self, Function.update_of_ne hoc0,
            Function.update_of_ne hcc0, Function.update_of_ne hac0,
            Function.update_of_ne hbc0, Function.update_of_ne hoa0,
            Function.update_of_ne hob0, Function.update_of_ne hco]
          calc β c0 + β a0 * β b0 + β cIn + β cIn + β a0 * β b0
              = β c0 + (β cIn + β cIn) + (β a0 * β b0 + β a0 * β b0) := by ring
            _ = β c0 := by simp [CharTwo.add_self_eq_zero]
      have hbr := CleanSim.tempAnd_bracket v a0 b0 c0 rEmpty hab0 hac0 hbc0
        hdisj0 (by simp [QRegister.image]) (by simp [QRegister.image]) hmid hcomm_c0
      have hP_c0 : ((QRegister.singleton c0).concat rEmpty hdisj0).basisOutcomeProjector 0 =
          rCarry.basisOutcomeProjector 0 := by
        apply matrix_ext_ket; intro β
        rw [ket_reg_projector_zero, ket_reg_projector_zero]
        have hiff : (∀ i : Fin (1 + 0), β (((QRegister.singleton c0).concat rEmpty hdisj0) i) = 0) ↔
            ∀ j : Fin (0 + 1), β (rCarry j) = 0 := by
          have hw0 : ((QRegister.singleton c0).concat rEmpty hdisj0) (Fin.castAdd 0 0) = rCarry 0 :=
            QRegister.concat_apply_left (QRegister.singleton c0) rEmpty hdisj0 0
          constructor
          · intro h j
            have hj : j = 0 := Fin.ext (by omega)
            rw [hj, ← hw0]
            exact h (Fin.castAdd 0 0)
          · intro h i
            refine Fin.addCases ?_ ?_ i
            · intro i0
              have hi0 : i0 = 0 := Fin.ext (by omega)
              rw [hi0, hw0]
              exact h 0
            · intro j; exact j.elim0
        by_cases h : ∀ j : Fin (0 + 1), β (rCarry j) = 0
        · simp [h, hiff.mpr h]
        · have : ¬ ∀ i : Fin (1 + 0), β (((QRegister.singleton c0).concat rEmpty hdisj0) i) = 0 :=
            fun ha ↦ h (hiff.mp ha)
          simp [h, this]
      have hbr_carry : CleanSim v rCarry (T0 * cMid.eval * T0) _ :=
        hbr.expand_anc (by
          intro q hq; rw [QRegister.mem_image] at hq ⊢
          obtain ⟨i, rfl⟩ := hq; fin_cases i; exact ⟨0, rfl⟩)
          (by rw [← hP_c0]; exact hbr.1)
      have hpre := CleanSim.of_circuit_disjoint v rCarry
        (Circuit.CNOT cIn a0 hca0 ;;ᶜ Circuit.CNOT cIn b0 hcb0) (by
          rw [Circuit.support_seq, Circuit.support_cnot, Circuit.support_cnot, Finset.disjoint_left]
          intro w hw hmem
          simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hw
          rcases hw with (rfl | rfl) | (rfl | rfl)
          · exact hcc hmem
          · exact hac.apply_not_mem_right 0 hmem
          · exact hcc hmem
          · exact hbc.apply_not_mem_right 0 hmem)
      have hpost := CleanSim.of_circuit_disjoint v rCarry
        (Circuit.CNOT cIn b0 hcb0 ;;ᶜ Circuit.CNOT cIn a0 hca0) (by
          rw [Circuit.support_seq, Circuit.support_cnot, Circuit.support_cnot, Finset.disjoint_left]
          intro w hw hmem
          simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hw
          rcases hw with (rfl | rfl) | (rfl | rfl)
          · exact hcc hmem
          · exact hbc.apply_not_mem_right 0 hmem
          · exact hcc hmem
          · exact hac.apply_not_mem_right 0 hmem)
      have hfull := hpre.seq (hbr_carry.seq hpost)
      have hcomm_target : (carryOutUnitary cIn out rA rB hoa hob hco).1 *
          rCarry.basisOutcomeProjector 0 =
          rCarry.basisOutcomeProjector 0 * (carryOutUnitary cIn out rA rB hoa hob hco).1 := by
        apply comm_projector_of_ket
        intro β
        rw [carryOutUnitary, involUnitary_mulVec_ket, ket_reg_projector_zero]
        have hbit : ∀ i : Fin 1, carryOutFn cIn out rA rB β (rCarry i) = β (rCarry i) := fun i ↦
          Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rCarry out hoc i).symm _ _
        simp [hbit]
      apply hfull.congr hcomm_target
      apply matrix_ext_ket
      intro β
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases hrc0 : ∀ i : Fin (0 + 1), β (rCarry i) = 0
      · have hc0_val : β c0 = 0 := hrc0 0
        rw [ite_eq_left hrc0]
        simp only [T0, cMid, eval_seq_mulVec, ket_CNOT, ket_TOFF,
          carryOutUnitary, involUnitary_mulVec_ket, carryOutFn]
        apply congrArg ket; funext q
        by_cases hqo : q = out
        · rw [hqo]
          simp only [Function.update_of_ne hoa0, Function.update_of_ne hoa0.symm,
            Function.update_of_ne hob0, Function.update_of_ne hob0.symm,
            Function.update_of_ne hoc0, Function.update_of_ne hoc0.symm,
            Function.update_self, Function.update_of_ne hcc0,
            Function.update_of_ne hcb0,
            Function.update_of_ne hca0,
            Function.update_of_ne hab0, Function.update_of_ne hab0.symm,
            Function.update_of_ne hac0, Function.update_of_ne hac0.symm,
            Function.update_of_ne hbc0, Function.update_of_ne hbc0.symm,
            Function.update_of_ne hco,
            hc0_val, zero_add, regNat_succ, regNat_zero_width, mul_zero, add_zero]
          have hge : (2 ≤ (β a0).val + (β b0).val + (β cIn).val) ↔
              (β cIn + (β a0 + β cIn) * (β b0 + β cIn) = 1) := by
            rcases bit_cases (β a0) with h1 | h1 <;>
              rcases bit_cases (β b0) with h2 | h2 <;>
              rcases bit_cases (β cIn) with h3 | h3 <;>
              simp [h1, h2, h3, one_add_one_zmod2, ZMod.val_zero, ZMod.val_one]
          have hcomm_add : (β a0 + β cIn) * (β b0 + β cIn) + β cIn =
              β cIn + (β a0 + β cIn) * (β b0 + β cIn) := by ring
          rw [hcomm_add]
          change β out + (β cIn + (β a0 + β cIn) * (β b0 + β cIn)) =
            β out + if 2 ^ 1 ≤ (β a0).val + (β b0).val + (β cIn).val then 1 else 0
          by_cases h2 : 2 ^ 1 ≤ (β a0).val + (β b0).val + (β cIn).val
          · have h2' : 2 ≤ (β a0).val + (β b0).val + (β cIn).val := by omega
            rw [ite_eq_left h2, hge.mp h2']
          · have h2' : ¬ 2 ≤ (β a0).val + (β b0).val + (β cIn).val := by omega
            have hz : β cIn + (β a0 + β cIn) * (β b0 + β cIn) = 0 := by
              rcases bit_cases (β cIn + (β a0 + β cIn) * (β b0 + β cIn)) with h | h
              · exact h
              · exact absurd (hge.mpr h) h2'
            rw [ite_eq_right h2, hz]
        · rw [Function.update_of_ne hqo]
          by_cases hqa : q = a0
          · rw [hqa]
            simp only [Function.update_self, Function.update_of_ne hab0,
              Function.update_of_ne hab0.symm,
              Function.update_of_ne hac0, Function.update_of_ne hac0.symm,
              Function.update_of_ne hbc0, Function.update_of_ne hbc0.symm,
              Function.update_of_ne hoa0,
              Function.update_of_ne hca0,
              Function.update_of_ne hcb0,
              Function.update_of_ne hcc0,
              Function.update_of_ne hco]
            rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
          · by_cases hqb : q = b0
            · rw [hqb]
              simp only [Function.update_self, Function.update_of_ne hab0,
                Function.update_of_ne hab0.symm,
                Function.update_of_ne hac0, Function.update_of_ne hac0.symm,
                Function.update_of_ne hbc0, Function.update_of_ne hbc0.symm,
                Function.update_of_ne hob0,
                Function.update_of_ne hca0,
                Function.update_of_ne hcb0,
                Function.update_of_ne hcc0,
                Function.update_of_ne hco]
              rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
            · by_cases hqc : q = c0
              · rw [hqc]
                simp only [Function.update_self, Function.update_of_ne hab0,
                  Function.update_of_ne hab0.symm,
                  Function.update_of_ne hac0, Function.update_of_ne hac0.symm,
                  Function.update_of_ne hbc0, Function.update_of_ne hbc0.symm,
                  Function.update_of_ne hoc0, Function.update_of_ne hoc0.symm,
                  Function.update_of_ne hca0,
                  Function.update_of_ne hcb0,
                  Function.update_of_ne hcc0,
                  Function.update_of_ne hoa0, Function.update_of_ne hoa0.symm,
                  Function.update_of_ne hob0, Function.update_of_ne hob0.symm,
                  Function.update_of_ne hco, hc0_val, zero_add]
                calc (β a0 + β cIn) * (β b0 + β cIn) + β cIn + β cIn +
                      (β a0 + β cIn) * (β b0 + β cIn)
                    = ((β a0 + β cIn) * (β b0 + β cIn) + (β a0 + β cIn) * (β b0 + β cIn)) +
                        (β cIn + β cIn) := by ring
                  _ = 0 := by simp [CharTwo.add_self_eq_zero]
              · simp [hqa, hqb, hqc, hqo]
      · simp [hrc0]
  | w + 1, cIn, out, rA, rB, rCarry, hab, hac, hbc, hca, hcb, hcc, hoa, hob, hoc, hco => by
      let a0 := rA 0; let b0 := rB 0; let c0 := rCarry 0
      have hca0 : cIn ≠ a0 := QRegister.ne_apply_of_not_mem_image rA cIn hca 0
      have hcb0 : cIn ≠ b0 := QRegister.ne_apply_of_not_mem_image rB cIn hcb 0
      have hcc0 : cIn ≠ c0 := QRegister.ne_apply_of_not_mem_image rCarry cIn hcc 0
      have hoc0 : c0 ≠ out := (QRegister.ne_apply_of_not_mem_image rCarry out hoc 0).symm
      have hoa0 : a0 ≠ out := (QRegister.ne_apply_of_not_mem_image rA out hoa 0).symm
      have hob0 : b0 ≠ out := (QRegister.ne_apply_of_not_mem_image rB out hob 0).symm
      have hab0 : a0 ≠ b0 := hab.ne 0 0
      have hac0 : a0 ≠ c0 := hac.ne 0 0
      have hbc0 : b0 ≠ c0 := hbc.ne 0 0
      have hdisj_c : (QRegister.singleton c0).DisjointWires (regTail rCarry) := by
        rw [QRegister.disjoint_iff]
        intro i j heq; exact Fin.succ_ne_zero j (rCarry.wires.injective heq.symm)
      have hih := cleanSim_carryOutAux v c0 out (regTail rA) (regTail rB) (regTail rCarry)
        (by rw [QRegister.disjoint_iff]; intro i j; exact hab.ne i.succ j.succ)
        (by rw [QRegister.disjoint_iff]; intro i j; exact hac.ne i.succ j.succ)
        (by rw [QRegister.disjoint_iff]; intro i j; exact hbc.ne i.succ j.succ)
        (fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hac.ne i.succ 0 hi)
        (fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hbc.ne i.succ 0 hi)
        (head_not_mem_regTail_image rCarry)
        (fun hm ↦ hoa (regTail_image_subset rA hm))
        (fun hm ↦ hob (regTail_image_subset rB hm))
        (fun hm ↦ hoc (regTail_image_subset rCarry hm))
        hoc0
      have hcnot_c0 := CleanSim.of_circuit_disjoint v (regTail rCarry)
        (Circuit.CNOT cIn c0 hcc0) (by
          rw [Circuit.support_cnot, Finset.disjoint_left]
          intro q hq hmem
          simp only [Finset.mem_insert, Finset.mem_singleton] at hq
          rcases hq with rfl | rfl
          · exact hcc (regTail_image_subset rCarry hmem)
          · exact head_not_mem_regTail_image rCarry hmem)
      have hmid := hcnot_c0.seq (hih.seq hcnot_c0)
      let T0 := (Circuit.TOFF a0 b0 c0 (hab.ne 0 0) (hac.ne 0 0) (hbc.ne 0 0)).eval
      let U_mid := ((Circuit.CNOT cIn c0 hcc0).eval *
        carryOutUnitary c0 out (regTail rA) (regTail rB)
          (fun hm ↦ hoa (regTail_image_subset rA hm))
          (fun hm ↦ hob (regTail_image_subset rB hm)) hoc0) *
        (Circuit.CNOT cIn c0 hcc0).eval
      have hcomm_c0 : (T0 * U_mid * T0).1 * (QRegister.singleton c0).basisOutcomeProjector 0 =
          (QRegister.singleton c0).basisOutcomeProjector 0 * (T0 * U_mid * T0).1 := by
        let f : BitAssignment n → BitAssignment n := fun β ↦
          let β1 := Function.update β c0 (β c0 + β a0 * β b0)
          let β2 := Function.update β1 c0 (β1 c0 + β1 cIn)
          let β3 := carryOutFn c0 out (regTail rA) (regTail rB) β2
          let β4 := Function.update β3 c0 (β3 c0 + β3 cIn)
          Function.update β4 c0 (β4 c0 + β4 a0 * β4 b0)
        refine comm_singleton_projector_of_ket_perm (T0 * U_mid * T0) c0 f (fun β ↦ ?_)
          (fun β ↦ ?_)
        · simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, T0, U_mid, ket_TOFF, ket_CNOT,
            carryOutUnitary, involUnitary_mulVec_ket, f]
        · dsimp only [f, carryOutFn]
          simp only [Function.update_self, Function.update_of_ne hoc0,
            Function.update_of_ne hcc0, Function.update_of_ne hac0,
            Function.update_of_ne hbc0, Function.update_of_ne hoa0,
            Function.update_of_ne hob0, Function.update_of_ne hco]
          calc β c0 + β a0 * β b0 + β cIn + β cIn + β a0 * β b0
              = β c0 + (β cIn + β cIn) + (β a0 * β b0 + β a0 * β b0) := by ring
            _ = β c0 := by simp [CharTwo.add_self_eq_zero]
      have ha0_not_tail : a0 ∉ (regTail rCarry).image := fun hm ↦ by
        rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hac.ne 0 i.succ hi.symm
      have hb0_not_tail : b0 ∉ (regTail rCarry).image := fun hm ↦ by
        rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm; exact hbc.ne 0 i.succ hi.symm
      have hbr := CleanSim.tempAnd_bracket v a0 b0 c0 (regTail rCarry)
        (hab.ne 0 0) (hac.ne 0 0) (hbc.ne 0 0) hdisj_c ha0_not_tail hb0_not_tail hmid hcomm_c0
      have hP_c :
        ((QRegister.singleton c0).concat (regTail rCarry) hdisj_c).basisOutcomeProjector 0 =
          rCarry.basisOutcomeProjector 0 := by
        apply matrix_ext_ket; intro β
        rw [ket_reg_projector_zero, ket_reg_projector_zero]
        have hiff : (∀ i : Fin (1 + (w + 1)),
          β (((QRegister.singleton c0).concat (regTail rCarry) hdisj_c) i) = 0) ↔
            ∀ j : Fin (w + 1 + 1), β (rCarry j) = 0 := by
          constructor
          · intro hall j; refine Fin.cases ?_ ?_ j
            · simpa [c0] using hall (Fin.castAdd (w + 1) 0)
            · intro i'; simpa using hall (Fin.natAdd 1 i')
          · intro hall i; refine Fin.addCases ?_ ?_ i
            · intro i0; fin_cases i0; simpa [c0] using hall 0
            · intro j; simpa using hall j.succ
        by_cases h : ∀ j, β (rCarry j) = 0
        · simp [h, hiff.mpr h]
        · have : ¬ ∀ i, β (((QRegister.singleton c0).concat (regTail rCarry) hdisj_c) i) = 0 :=
            fun ha ↦ h (hiff.mp ha)
          simp [h, this]
      have hbr_carry : CleanSim v rCarry (T0 * U_mid * T0) _ :=
        hbr.expand_anc (by rw [image_singleton_concat_regTail rCarry hdisj_c])
          (by rw [← hP_c]; exact hbr.1)
      have hpre := CleanSim.of_circuit_disjoint v rCarry
        (Circuit.CNOT cIn a0 hca0 ;;ᶜ Circuit.CNOT cIn b0 hcb0) (by
          rw [Circuit.support_seq, Circuit.support_cnot, Circuit.support_cnot, Finset.disjoint_left]
          intro q hq hmem
          simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq
          rcases hq with (rfl | rfl) | (rfl | rfl)
          · exact hcc hmem
          · exact hac.apply_not_mem_right 0 hmem
          · exact hcc hmem
          · exact hbc.apply_not_mem_right 0 hmem)
      have hpost := CleanSim.of_circuit_disjoint v rCarry
        (Circuit.CNOT cIn b0 hcb0 ;;ᶜ Circuit.CNOT cIn a0 hca0) (by
          rw [Circuit.support_seq, Circuit.support_cnot, Circuit.support_cnot, Finset.disjoint_left]
          intro q hq hmem
          simp only [Finset.mem_union, Finset.mem_insert, Finset.mem_singleton] at hq
          rcases hq with (rfl | rfl) | (rfl | rfl)
          · exact hcc hmem
          · exact hbc.apply_not_mem_right 0 hmem
          · exact hcc hmem
          · exact hac.apply_not_mem_right 0 hmem)
      have hfull := hpre.seq (hbr_carry.seq hpost)
      have hcomm_target : (carryOutUnitary cIn out rA rB hoa hob hco).1 *
          rCarry.basisOutcomeProjector 0 =
          rCarry.basisOutcomeProjector 0 * (carryOutUnitary cIn out rA rB hoa hob hco).1 := by
        apply comm_projector_of_ket
        intro β
        rw [carryOutUnitary, involUnitary_mulVec_ket, ket_reg_projector_zero]
        have hbit : ∀ i : Fin (w + 1 + 1), carryOutFn cIn out rA rB β (rCarry i) = β (rCarry i) :=
          fun i ↦
            Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rCarry out hoc i).symm _ _
        simp [hbit]
      apply hfull.congr hcomm_target
      apply matrix_ext_ket
      intro β
      simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
      by_cases hrc0 : ∀ i : Fin (w + 1 + 1), β (rCarry i) = 0
      · have hc0_val : β c0 = 0 := hrc0 0
        rw [ite_eq_left hrc0]
        simp only [T0, U_mid, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, eval_seq_mulVec,
          ket_CNOT, ket_TOFF, carryOutUnitary, involUnitary_mulVec_ket, carryOutFn]
        have h_ra_tail : ∀ vb v1 v2 : ZMod 2,
            regNat (regTail rA) (Function.update (Function.update (Function.update
              (Function.update β a0 (β a0 + β cIn)) b0 vb) c0 v1) c0 v2) =
            regNat (regTail rA) β := fun vb v1 v2 ↦ by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits (w + 1)).symm; funext i
          simp only [regTail_apply]
          dsimp only [a0, b0, c0]
          rw [Function.update_of_ne (hac.ne i.succ 0), Function.update_of_ne (hac.ne i.succ 0),
            Function.update_of_ne (hab.ne i.succ 0),
            Function.update_of_ne (fun h ↦ Fin.succ_ne_zero i (rA.wires.injective h))]
        have h_rb_tail : ∀ vb v1 v2 : ZMod 2,
            regNat (regTail rB) (Function.update (Function.update (Function.update
              (Function.update β a0 (β a0 + β cIn)) b0 vb) c0 v1) c0 v2) =
            regNat (regTail rB) β := fun vb v1 v2 ↦ by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits (w + 1)).symm; funext i
          simp only [regTail_apply]
          dsimp only [a0, b0, c0]
          rw [Function.update_of_ne (hbc.ne i.succ 0), Function.update_of_ne (hbc.ne i.succ 0),
            Function.update_of_ne (fun h ↦ Fin.succ_ne_zero i (rB.wires.injective h)),
            Function.update_of_ne (hab.ne 0 i.succ).symm]
        have h_c0_val :
            (let β1 := Function.update (Function.update β a0 (β a0 + β cIn)) b0
               (Function.update β a0 (β a0 + β cIn) b0 + Function.update β a0 (β a0 + β cIn) cIn)
             let β2 := Function.update β1 c0 (β1 c0 + β1 a0 * β1 b0)
             let β3 := Function.update β2 c0 (β2 c0 + β2 cIn)
             β3 c0) =
            β cIn + (β a0 + β cIn) * (β b0 + β cIn) := by
          simp only [Function.update_self, Function.update_of_ne hbc0.symm,
            Function.update_of_ne hac0.symm, Function.update_of_ne hab0,
            Function.update_of_ne hab0.symm, Function.update_of_ne hcc0,
            Function.update_of_ne hcb0, Function.update_of_ne hca0,
            hc0_val, zero_add]
          ring
        apply congrArg ket; funext q
        by_cases hqo : q = out
        · rw [hqo]
          simp only [Function.update_of_ne hoa0, Function.update_of_ne hoa0.symm,
            Function.update_of_ne hob0, Function.update_of_ne hob0.symm,
            Function.update_of_ne hoc0, Function.update_of_ne hoc0.symm,
            Function.update_of_ne hab0, Function.update_of_ne hab0.symm,
            Function.update_of_ne hac0, Function.update_of_ne hac0.symm,
            Function.update_of_ne hbc0, Function.update_of_ne hbc0.symm,
            Function.update_of_ne hca0, Function.update_of_ne hcb0, Function.update_of_ne hcc0,
            Function.update_self, h_ra_tail, h_rb_tail, hc0_val, zero_add,
            regNat_succ rA β, regNat_succ rB β]
          rw [show (β a0 + β cIn) * (β b0 + β cIn) + β cIn =
              β cIn + (β a0 + β cIn) * (β b0 + β cIn) by ring,
            zmod2_maj_val]
          have hiff_ge :
              (2 ^ (w + 1) ≤ regNat (regTail rA) β + regNat (regTail rB) β +
                ((β a0).val + (β b0).val + (β cIn).val) / 2) ↔
              (2 ^ (w + 1 + 1) ≤ (β a0).val + 2 * regNat (regTail rA) β +
                ((β b0).val + 2 * regNat (regTail rB) β) + (β cIn).val) := by
            have : 2 ^ (w + 1 + 1) = 2 * 2 ^ (w + 1) := by rw [pow_succ, mul_comm]
            omega
          simp [hiff_ge]
          rfl
        · rw [Function.update_of_ne hqo]
          by_cases hqa : q = a0
          · rw [hqa]
            simp only [Function.update_self, Function.update_of_ne hab0,
              Function.update_of_ne hab0.symm,
              Function.update_of_ne hac0, Function.update_of_ne hac0.symm,
              Function.update_of_ne hbc0, Function.update_of_ne hbc0.symm,
              Function.update_of_ne hoa0,
              Function.update_of_ne hca0,
              Function.update_of_ne hcb0, Function.update_of_ne hcc0, Function.update_of_ne hco]
            rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
          · by_cases hqb : q = b0
            · rw [hqb]
              simp only [Function.update_self, Function.update_of_ne hab0,
                Function.update_of_ne hab0.symm,
                Function.update_of_ne hac0, Function.update_of_ne hac0.symm,
                Function.update_of_ne hbc0, Function.update_of_ne hbc0.symm,
                Function.update_of_ne hob0,
                Function.update_of_ne hca0, Function.update_of_ne hcb0, Function.update_of_ne hcc0,
                Function.update_of_ne hco]
              rw [add_assoc, CharTwo.add_self_eq_zero, add_zero]
            · by_cases hqc : q = c0
              · rw [hqc]
                simp only [Function.update_self, Function.update_of_ne hab0,
                  Function.update_of_ne hab0.symm,
                  Function.update_of_ne hac0, Function.update_of_ne hac0.symm,
                  Function.update_of_ne hbc0, Function.update_of_ne hbc0.symm,
                  Function.update_of_ne hoc0, Function.update_of_ne hoc0.symm,
                  Function.update_of_ne hca0, Function.update_of_ne hcb0,
                    Function.update_of_ne hcc0,
                  Function.update_of_ne hoa0, Function.update_of_ne hob0,
                  Function.update_of_ne hco, hc0_val, zero_add]
                calc (β a0 + β cIn) * (β b0 + β cIn) + β cIn + β cIn +
                      (β a0 + β cIn) * (β b0 + β cIn)
                    = ((β a0 + β cIn) * (β b0 + β cIn) + (β a0 + β cIn) * (β b0 + β cIn)) +
                        (β cIn + β cIn) := by ring
                  _ = 0 := by simp [CharTwo.add_self_eq_zero]
              · simp [hqa, hqb, hqc, hqo]
      · simp [hrc0]

end Comparator

/-! ## Section 5: Unary-Iteration `QROM` (`unaryIter`) & `0`-`T`-Uncompute Binary One-Hot Decoder -/

section UnaryAndOneHot

variable {Var : Type} {n : ℕ}

/-- Prefix of a `(d + 1)`-wire register (wires `0, ..., d - 1`). -/
def regInit {d : ℕ} (r : QRegister (d + 1) n) : QRegister d n where
  wires := ⟨fun i ↦ r i.castSucc, fun _ _ h ↦ Fin.castSucc_injective _ (r.wires.injective h)⟩

@[simp]
theorem regInit_apply {d : ℕ} (r : QRegister (d + 1) n) (i : Fin d) :
    regInit r i = r i.castSucc := rfl

theorem regInit_image_subset {d : ℕ} (r : QRegister (d + 1) n) :
    (regInit r).image ⊆ r.image := by
  intro q hq
  rw [QRegister.mem_image] at hq ⊢
  obtain ⟨i, rfl⟩ := hq
  exact ⟨i.castSucc, rfl⟩

theorem last_not_mem_regInit_image {d : ℕ} (r : QRegister (d + 1) n) :
    r (Fin.last d) ∉ (regInit r).image := by
  intro hmem
  rw [QRegister.mem_image] at hmem
  obtain ⟨i, hi⟩ := hmem
  exact (Fin.castSucc_ne_last i) (r.wires.injective hi)

theorem regNat_init {d : ℕ} (r : QRegister (d + 1) n) (β : BitAssignment n) :
    regNat r β = regNat (regInit r) β + (β (r (Fin.last d))).val * 2 ^ d := by
  have hmod : regNat (regInit r) β = regNat r β % 2 ^ d := by
    apply Nat.eq_of_testBit_eq
    intro k
    by_cases hk : k < d
    · let ik : Fin d := ⟨k, hk⟩
      have h1 := regNat_testBit (regInit r) β ik
      have h2 := regNat_testBit r β ik.castSucc
      rw [Nat.testBit_mod_two_pow]
      simpa [ik, hk] using h1.trans h2.symm
    · have h1 : regNat (regInit r) β < 2 ^ k :=
        lt_of_lt_of_le (regNat_lt (regInit r) β) (Nat.pow_le_pow_right (by omega) (by omega))
      rw [Nat.testBit_lt_two_pow h1, Nat.testBit_mod_two_pow]
      simp [hk]
  have hdiv : (β (r (Fin.last d))).val = regNat r β / 2 ^ d := by
    have hlt := regNat_lt r β
    have hlt2 : regNat r β / 2 ^ d < 2 := by
      rw [Nat.div_lt_iff_lt_mul (Nat.two_pow_pos d)]
      simpa [pow_succ, mul_comm] using hlt
    have htb := regNat_testBit r β (Fin.last d)
    simp only [Fin.val_last, Nat.testBit_eq_decide_div_mod_eq] at htb
    rcases bit_cases (β (r (Fin.last d))) with hb | hb
    · rw [hb] at htb ⊢
      have hm : (regNat r β / 2 ^ d) % 2 ≠ 1 := by simpa using htb
      generalize hq_eq : regNat r β / 2 ^ d = q at hlt2 hm ⊢
      change 0 = q
      omega
    · rw [hb] at htb ⊢
      have hm : (regNat r β / 2 ^ d) % 2 = 1 := by simpa using htb
      generalize hq_eq : regNat r β / 2 ^ d = q at hlt2 hm ⊢
      change 1 = q
      omega
  rw [hmod, hdiv, mul_comm]
  exact (Nat.mod_add_div (regNat r β) (2 ^ d)).symm

/-- Total unary-iteration QROM over addresses `offset .. offset + bound - 1` (`bound ≤ 2^d`),
controlled by an active wire `ctrl`, using `d` clean path ancillas `rAncs` and `0` `TOFF` gates.
Uses the Babbush `CNOT` flip trick so each split node uses `4` `T` gates (`0` `T` to uncompute). -/
def unaryIter (v : Var) :
    ∀ {d : ℕ} (ctrl : Wire n) (rAddr rAncs : QRegister d n)
      (_hca : ctrl ∉ rAddr.image) (_hcc : ctrl ∉ rAncs.image) (_hac : rAddr.DisjointWires rAncs)
      (_bound _offset : ℕ) (_leaf : ℕ → Wire n → DynamicCircuit Var n), DynamicCircuit Var n
  | 0, ctrl, _, _, _, _, _, bound, offset, leaf =>
      if bound = 0 then .identity else leaf offset ctrl
  | d + 1, ctrl, rAddr, rAncs, hca, hcc, hac, bound, offset, leaf =>
      if bound = 0 then .identity
      else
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
        if bound ≤ half then
          .seq (.circuit (Circuit.X top))
            (.seq
              (.seq (DynamicCircuit.andCompute ctrl top aTop hcaTop htopA)
                (.seq (unaryIter v aTop (regInit rAddr) (regInit rAncs) hsubA hsubC hsubD
                    bound offset leaf)
                  (DynamicCircuit.andUncompute v ctrl top aTop hctop)))
              (.circuit (Circuit.X top)))
        else
          .seq (.circuit (Circuit.X top))
            (.seq (DynamicCircuit.andCompute ctrl top aTop hcaTop htopA)
              (.seq (unaryIter v aTop (regInit rAddr) (regInit rAncs) hsubA hsubC hsubD
                  half offset leaf)
                (.seq (.circuit (Circuit.CNOT ctrl aTop hcaTop ;;ᶜ Circuit.X top))
                  (.seq (unaryIter v aTop (regInit rAddr) (regInit rAncs) hsubA hsubC hsubD
                      (bound - half) (offset + half) leaf)
                    (DynamicCircuit.andUncompute v ctrl top aTop hctop)))))

/-- Exact `T`-count of `unaryIter` on a full power-of-2 subtree (`bound = 2^d`): `4 * (2^d - 1)`. -/
theorem count_unaryIter_full_t (v : Var) {d : ℕ} (ctrl : Wire n)
    (rAddr rAncs : QRegister d n) (hca hcc hac) (offset : ℕ)
    (leaf : ℕ → Wire n → DynamicCircuit Var n)
    (hleaf : ∀ x w, (leaf x w).count PrimitiveGate.T = 0) :
    (unaryIter v ctrl rAddr rAncs hca hcc hac (2 ^ d) offset leaf).count PrimitiveGate.T =
      4 * (2 ^ d - 1) := by
  induction d generalizing ctrl offset with
  | zero => simp [unaryIter, hleaf]
  | succ d ih =>
      have hne : 2 ^ (d + 1) ≠ 0 := Nat.ne_of_gt (Nat.two_pow_pos (d + 1))
      have hgt : ¬ (2 ^ (d + 1) ≤ 2 ^ d) := by
        have := Nat.two_pow_pos d
        rw [pow_succ]; omega
      have hsub : 2 ^ (d + 1) - 2 ^ d = 2 ^ d := by rw [pow_succ]; omega
      simp only [unaryIter, hne, hgt, ↓reduceIte, DynamicCircuit.count, Circuit.count_seq,
        count_x_t, count_cnot_t, DynamicCircuit.count_andCompute_t,
        DynamicCircuit.count_andUncompute_t, hsub, ih]
      have := Nat.two_pow_pos d
      rw [pow_succ]
      omega

/-- Tight `T`-count upper bound for general `unaryIter` (`1 ≤ bound ≤ 2^d`): `≤ 4 * (bound - 1 +
d)`. -/
theorem count_unaryIter_t_le (v : Var) {d : ℕ} (ctrl : Wire n)
    (rAddr rAncs : QRegister d n) (hca hcc hac) (bound offset : ℕ)
    (leaf : ℕ → Wire n → DynamicCircuit Var n)
    (hleaf : ∀ x w, (leaf x w).count PrimitiveGate.T = 0) :
    (unaryIter v ctrl rAddr rAncs hca hcc hac bound offset leaf).count PrimitiveGate.T ≤
      4 * (bound - 1 + d) := by
  induction d generalizing ctrl bound offset with
  | zero =>
      unfold unaryIter
      split_ifs <;> simp [hleaf]
  | succ d ih =>
      unfold unaryIter
      by_cases hb0 : bound = 0
      · simp [hb0]
      · simp only [hb0, ↓reduceIte]
        have hsubA : rAncs (Fin.last d) ∉ (regInit rAddr).image := fun hm ↦ by
          rw [QRegister.mem_image] at hm; obtain ⟨i, hi⟩ := hm
          exact hac.ne i.castSucc (Fin.last d) hi
        have hsubC : rAncs (Fin.last d) ∉ (regInit rAncs).image := last_not_mem_regInit_image rAncs
        have hsubD : (regInit rAddr).DisjointWires (regInit rAncs) := by
          rw [QRegister.disjoint_iff]; intro i j; exact hac.ne i.castSucc j.castSucc
        by_cases hle : bound ≤ 2 ^ d
        · simp only [hle, ↓reduceIte, DynamicCircuit.count, count_x_t,
            DynamicCircuit.count_andCompute_t, DynamicCircuit.count_andUncompute_t]
          have hrec := ih (rAncs (Fin.last d)) (regInit rAddr) (regInit rAncs)
            hsubA hsubC hsubD bound offset
          omega
        · simp only [hle, ↓reduceIte, DynamicCircuit.count, Circuit.count_seq, count_x_t,
            count_cnot_t, DynamicCircuit.count_andCompute_t, DynamicCircuit.count_andUncompute_t]
          have hleft := count_unaryIter_full_t v (rAncs (Fin.last d)) (regInit rAddr)
            (regInit rAncs) hsubA hsubC hsubD offset leaf hleaf
          have hright := ih (rAncs (Fin.last d)) (regInit rAddr) (regInit rAncs)
            hsubA hsubC hsubD (bound - 2 ^ d) (offset + 2 ^ d)
          have hpos := Nat.two_pow_pos d
          omega

theorem count_unaryIter_toff (v : Var) {d : ℕ} (ctrl : Wire n)
    (rAddr rAncs : QRegister d n) (hca hcc hac) (bound offset : ℕ)
    (leaf : ℕ → Wire n → DynamicCircuit Var n)
    (hleaf : ∀ x w, (leaf x w).count PrimitiveGate.TOFF = 0) :
    (unaryIter v ctrl rAddr rAncs hca hcc hac bound offset leaf).count PrimitiveGate.TOFF = 0 := by
  induction d generalizing ctrl bound offset with
  | zero => unfold unaryIter; split_ifs <;> simp [hleaf]
  | succ d ih =>
      unfold unaryIter
      by_cases hb0 : bound = 0
      · simp [hb0]
      · simp only [hb0, ↓reduceIte]
        by_cases hle : bound ≤ 2 ^ d
        · simp [hle, ih]
        · simp [hle, ih]

/-- `0`-`T`-uncompute binary one-hot decoder bracket (`oneHotBracket`):
Given an `(r + 1)`-bit address `rLo` and `2^(r+1)` clean ancillas `rOh`, sets `rOh[regNat rLo] = 1`
(and all other wires `0`), executes `body`, and uncomputes `rOh` back to `|0⟩` using `0` `T` gates.
Total `T` gates: `4 * (2^(r+1) - 2) + body.count T`, `0` `TOFF` gates! -/
def oneHotLayer (v : Var) :
    ∀ {k : ℕ} (xBit : Wire n) (rLo rHi : QRegister k n)
      (_hxlo : xBit ∉ rLo.image) (_hxhi : xBit ∉ rHi.image) (_hlh : rLo.DisjointWires rHi)
      (_body : DynamicCircuit Var n), DynamicCircuit Var n
  | 0, _, _, _, _, _, _, body => body
  | k + 1, xBit, rLo, rHi, hxlo, hxhi, hlh, body =>
      let lo0 := rLo 0; let hi0 := rHi 0
      .seq (DynamicCircuit.andCompute lo0 xBit hi0 (hlh.ne 0 0)
          (QRegister.ne_apply_of_not_mem_image rHi xBit hxhi 0))
        (.seq (.circuit (Circuit.CNOT hi0 lo0 (hlh.ne 0 0).symm))
          (.seq
            (oneHotLayer v xBit (regTail rLo) (regTail rHi)
              (fun hm ↦ hxlo (regTail_image_subset rLo hm))
              (fun hm ↦ hxhi (regTail_image_subset rHi hm))
              (by rw [QRegister.disjoint_iff]; intro i j; exact hlh.ne i.succ j.succ)
              body)
            (.seq (.circuit (Circuit.CNOT hi0 lo0 (hlh.ne 0 0).symm))
              (DynamicCircuit.andUncompute v lo0 xBit hi0
                (QRegister.ne_apply_of_not_mem_image rLo xBit hxlo 0).symm))))

@[simp]
theorem count_oneHotLayer_t (v : Var) {k : ℕ} (xBit : Wire n) (rLo rHi : QRegister k n)
    (h1 h2 h3) (body : DynamicCircuit Var n) :
    (oneHotLayer v xBit rLo rHi h1 h2 h3 body).count PrimitiveGate.T =
      4 * k + body.count PrimitiveGate.T := by
  induction k with
  | zero => simp [oneHotLayer]
  | succ k ih =>
      simp only [oneHotLayer, DynamicCircuit.count, count_cnot_t,
        DynamicCircuit.count_andCompute_t, DynamicCircuit.count_andUncompute_t, ih]
      omega

@[simp]
theorem count_oneHotLayer_toff (v : Var) {k : ℕ} (xBit : Wire n) (rLo rHi : QRegister k n)
    (h1 h2 h3) (body : DynamicCircuit Var n) :
    (oneHotLayer v xBit rLo rHi h1 h2 h3 body).count PrimitiveGate.TOFF =
      body.count PrimitiveGate.TOFF := by
  induction k with
  | zero => simp [oneHotLayer]
  | succ k ih => simp [oneHotLayer, ih]

end UnaryAndOneHot

end QuantumComputation.Specs.THC
