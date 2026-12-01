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

public import Mathlib.Analysis.Real.Pi.Bounds
public import QuantumComputationDiscoveries.Primitives.THCFactorization.Solution.Select

/-!
# Clean-Room THC `PREPARE` (Flat-`s` 1-Step Phase-Gradient AA + Zero-Weight-Safe Vose Alias +
Early-Release QROAM) and Full Qubitized THC Block-Encoding

1. **Section 1 (Classical Data & Zero-Weight-Safe Vose Alias):**
   - `card_upper_tri`, `triEquiv`, `sum_upper_tri_eq`.
   - `vose_alias_exists`: exact discrete alias decomposition for arbitrary `d ≥ 1, A ≥ 1`
     (including `w s = 0` and `aleph = 0`) with strictly bounded thresholds `∀ s, keep s < A`.
   - `thcHamRaw`, `thcShiftedOneBodyRaw`, `IsRoundedRaw`, `thcHamRaw_comm_sector`.
2. **Section 2 (`0`-`TOFF` PREPARE Primitives & 1-Step Phase-Gradient AA Analysis):**
   - `regHCirc` (`ket_regHCirc_zero`, `ket_proj_regHCirc`), `ltReg0Dyn` (`0` or `w+1` wrapper on
     `QROAM.ltReg`), `ltConstAnyDyn` (wrapper on `QROAM.ltConst`), `eqZeroDyn`, `ctrlAddConstDyn`.
   - Exact 1-step Phase-Gradient AA amplitudes `aaAngleInt`, `aaPhase`, `aaGoodAmp`, `aaBadAmp`,
     `aaSuccessProb`, and `aaSuccessProb_ge` / `aaSuccessProb_pos`.
3. **Section 3 (Full Walk Unitary `U_thc_active`, Register Slicing, & End-to-End Theorems).**
-/

@[expose] public section

open Operator Matrix QProg HermitianMat
open scoped Matrix ComplexOrder MatrixOrder Circuit.Notation Real

namespace QuantumComputation.Specs.THC

/-! ## Section 1: Upper-Triangular Indexing, Zero-Weight-Safe Vose Alias, & Raw THC Data -/

section ClassicalData

/-- Number of upper-triangular pairs `(μ, ν)` with `μ ≤ ν` in `Fin M × Fin M`. -/
theorem card_upper_tri (M : ℕ) :
    Fintype.card {p : Fin M × Fin M // p.1 ≤ p.2} = M * (M + 1) / 2 := by
  induction M with
  | zero =>
      simp only [Nat.zero_mul, Nat.zero_div]
      exact Fintype.card_eq_zero_iff.mpr ⟨fun ⟨⟨a, _⟩, _⟩ ↦ a.elim0⟩
  | succ M ih =>
      let e : {p : Fin (M + 1) × Fin (M + 1) // p.1 ≤ p.2} ≃
          {p : Fin M × Fin M // p.1 ≤ p.2} ⊕ Fin (M + 1) :=
        { toFun := fun ⟨⟨a, b⟩, hab⟩ ↦
            if hb : b.val < M then
              Sum.inl ⟨⟨⟨a.val, lt_of_le_of_lt hab hb⟩, ⟨b.val, hb⟩⟩, hab⟩
            else
              Sum.inr a
          invFun := fun
            | Sum.inl ⟨⟨a, b⟩, hab⟩ => ⟨⟨a.castSucc, b.castSucc⟩, hab⟩
            | Sum.inr a => ⟨⟨a, Fin.last M⟩, Fin.le_last a⟩
          left_inv := fun ⟨⟨a, b⟩, hab⟩ ↦ by
            by_cases hb : b.val < M
            · simp [hb]
            · have hbe : b = Fin.last M :=
                Fin.ext (by have := b.isLt; simp only [Fin.val_last]; omega)
              simp [hbe]
          right_inv := fun x ↦ by
            cases x with
            | inl p => rcases p with ⟨⟨a, b⟩, hab⟩; simp [b.isLt]
            | inr a => simp }
      rw [Fintype.card_congr e, Fintype.card_sum, ih, Fintype.card_fin]
      rcases Nat.even_mul_succ_self M with ⟨k, hk⟩
      have hk2 : M * (M + 1) = 2 * k := by omega
      have h1 : M * (M + 1) / 2 = k := by rw [hk2, Nat.mul_div_cancel_left _ (by omega)]
      have h2 : (M + 1) * (M + 1 + 1) = 2 * (k + (M + 1)) := by
        have h3 : (M + 1) * (M + 1 + 1) = M * (M + 1) + 2 * (M + 1) := by ring
        rw [h3, hk2]; ring
      rw [h1, h2, Nat.mul_div_cancel_left _ (by omega)]

/-- Classical bijection between `Fin (M * (M + 1) / 2)` and upper-triangular pairs `μ ≤ ν`. -/
noncomputable def triEquiv (M : ℕ) :
    Fin (M * (M + 1) / 2) ≃ {p : Fin M × Fin M // p.1 ≤ p.2} :=
  (Fintype.equivFinOfCardEq (card_upper_tri M)).symm

/-- Summing diagonal terms once and off-diagonal pairs `(f μ ν + f ν μ)` over `triEquiv M`
equals the full double sum `∑ μ, ∑ ν, f μ ν`. -/
theorem sum_upper_tri_eq {M : ℕ} {E : Type*} [AddCommMonoid E]
    (f : Fin M → Fin M → E) :
    ∑ p : Fin (M * (M + 1) / 2),
      (if (triEquiv M p).1.1 = (triEquiv M p).1.2 then
        f (triEquiv M p).1.1 (triEquiv M p).1.2
      else
        f (triEquiv M p).1.1 (triEquiv M p).1.2 + f (triEquiv M p).1.2 (triEquiv M p).1.1) =
    ∑ μ : Fin M, ∑ ν : Fin M, f μ ν := by
  rw [Equiv.sum_comp (triEquiv M) (fun x : {p : Fin M × Fin M // p.1 ≤ p.2} ↦
    if x.1.1 = x.1.2 then f x.1.1 x.1.2 else f x.1.1 x.1.2 + f x.1.2 x.1.1)]
  rw [← Finset.sum_subtype (Finset.univ.filter (fun p : Fin M × Fin M ↦ p.1 ≤ p.2))
    (fun p ↦ by
      simp) (fun p : Fin M × Fin M ↦ if p.1 = p.2 then f p.1 p.2 else f p.1 p.2 + f p.2 p.1)]
  let S_eq := Finset.univ.filter (fun p : Fin M × Fin M ↦ p.1 = p.2)
  let S_lt := Finset.univ.filter (fun p : Fin M × Fin M ↦ p.1 < p.2)
  let S_gt := Finset.univ.filter (fun p : Fin M × Fin M ↦ p.2 < p.1)
  have hle_union : Finset.univ.filter (fun p : Fin M × Fin M ↦ p.1 ≤ p.2) = S_eq ∪ S_lt := by
    ext p; simp only [S_eq, S_lt, Finset.mem_filter, Finset.mem_union, Finset.mem_univ, true_and]
    exact le_iff_eq_or_lt
  have hdisj_el : Disjoint S_eq S_lt := Finset.disjoint_left.mpr fun p h1 h2 ↦ by
    simp only [S_eq, S_lt, Finset.mem_filter, Finset.mem_univ, true_and] at h1 h2
    exact (ne_of_lt h2) h1
  rw [hle_union, Finset.sum_union hdisj_el]
  have hsum_eq : ∑ p ∈ S_eq, (if p.1 = p.2 then f p.1 p.2 else f p.1 p.2 + f p.2 p.1) =
      ∑ p ∈ S_eq, f p.1 p.2 :=
    Finset.sum_congr rfl fun p hp ↦ by
      simp only [S_eq, Finset.mem_filter, Finset.mem_univ, true_and] at hp
      simp [hp]
  have hsum_lt : ∑ p ∈ S_lt, (if p.1 = p.2 then f p.1 p.2 else f p.1 p.2 + f p.2 p.1) =
      ∑ p ∈ S_lt, f p.1 p.2 + ∑ p ∈ S_gt, f p.1 p.2 := by
    have h1 : ∑ p ∈ S_lt, (if p.1 = p.2 then f p.1 p.2 else f p.1 p.2 + f p.2 p.1) =
        ∑ p ∈ S_lt, (f p.1 p.2 + f p.2 p.1) :=
      Finset.sum_congr rfl fun p hp ↦ by
        simp only [S_lt, Finset.mem_filter, Finset.mem_univ, true_and] at hp
        simp [ne_of_lt hp]
    rw [h1, Finset.sum_add_distrib]
    congr 1
    apply Finset.sum_bij (fun p _ ↦ Prod.swap p)
    · intro p hp
      simp only [S_lt, S_gt, Finset.mem_filter, Finset.mem_univ, true_and, Prod.swap] at hp ⊢
      exact hp
    · intro p₁ _ p₂ _ h; exact Prod.swap_injective h
    · intro p hp
      simp only [S_gt, Finset.mem_filter, Finset.mem_univ, true_and] at hp
      exact ⟨Prod.swap p, by simp [S_lt, hp], Prod.swap_swap p⟩
    · intro _ _; rfl
  rw [hsum_eq, hsum_lt, ← add_assoc]
  have hdisj_eg : Disjoint (S_eq ∪ S_lt) S_gt := Finset.disjoint_left.mpr fun p h1 h2 ↦ by
    simp only [S_eq, S_lt, S_gt, Finset.mem_union, Finset.mem_filter, Finset.mem_univ,
      true_and] at h1 h2
    rcases h1 with h | h
    · exact (ne_of_lt h2) h.symm
    · exact lt_asymm h h2
  have hall : (S_eq ∪ S_lt) ∪ S_gt = (Finset.univ : Finset (Fin M × Fin M)) := by
    ext p;
    simp only [S_eq, S_lt, S_gt, Finset.mem_union, Finset.mem_filter, Finset.mem_univ, true_and]
    rcases lt_trichotomy p.1 p.2 with h | h | h <;> tauto
  rw [← Finset.sum_union hdisj_el, ← Finset.sum_union hdisj_eg, hall, Fintype.sum_prod_type]

/-- General finite-set Zero-Weight-Safe Vose Alias theorem:
for any finite set `S` and weights `w : α → ℕ` with `∑ s ∈ S, w s = S.card * A` (`A > 0`),
there exist `selfIdx, altIdx : α → α` and `keep : α → ℕ` with **`∀ s ∈ S, keep s < A`** strictly
(even when some `w s = 0` or `A = 1`!) such that every `t ∈ S` receives exact total weight `w t`. -/
theorem vose_alias_finset {α : Type*} [DecidableEq α] {A : ℕ} (hA : 0 < A) :
    ∀ (k : ℕ) (S : Finset α) (_hcard : S.card = k) (w : α → ℕ)
      (_hsum : ∑ s ∈ S, w s = k * A),
      ∃ (selfIdx altIdx : α → α) (keep : α → ℕ),
        (∀ s ∈ S, keep s < A ∧ selfIdx s ∈ S ∧ altIdx s ∈ S) ∧
        ∀ t ∈ S,
          (∑ s ∈ S, if selfIdx s = t then A - keep s else 0) +
          (∑ s ∈ S, if altIdx s = t then keep s else 0) = w t := by
  intro k
  induction k with
  | zero =>
      intro S hcard w _
      have hSe : S = ∅ := Finset.card_eq_zero.mp hcard
      subst hSe
      exact ⟨id, id, fun _ ↦ 0, fun _ h ↦ False.elim (Finset.notMem_empty _ h),
        fun _ h ↦ False.elim (Finset.notMem_empty _ h)⟩
  | succ k ih =>
      intro S hcard w hsum
      have hne : S.Nonempty := Finset.card_pos.mp (by omega)
      obtain ⟨i_min, hi_min, hmin_le⟩ := Finset.exists_min_image S w hne
      obtain ⟨i_max, hi_max, hmax_ge⟩ := Finset.exists_max_image S w hne
      by_cases hall_ge : A ≤ w i_min
      · have hw_eq : ∀ s ∈ S, w s = A := by
          intro s hs
          have hge : ∀ x ∈ S, A ≤ w x := fun x hx ↦ le_trans hall_ge (hmin_le x hx)
          by_contra hne_s
          have hgt : A < w s := lt_of_le_of_ne (hge s hs) (Ne.symm hne_s)
          have hsum_gt : ∑ x ∈ S, A < ∑ x ∈ S, w x :=
            Finset.sum_lt_sum hge ⟨s, hs, hgt⟩
          simp only [Finset.sum_const, smul_eq_mul, hcard] at hsum_gt
          omega
        refine ⟨id, id, fun _ ↦ 0, fun s hs ↦ ⟨hA, hs, hs⟩, fun t ht ↦ ?_⟩
        simp only [id_eq, Nat.sub_zero, Finset.sum_ite_eq', ite_eq_left ht, ite_self,
          Finset.sum_const_zero,
          add_zero, hw_eq t ht]
      · have hlt_A : w i_min < A := not_le.mp hall_ge
        have hmax_gt : A < w i_max := by
          by_contra hle
          have hall_le : ∀ x ∈ S, w x ≤ A := fun x hx ↦ le_trans (hmax_ge x hx) (not_lt.mp hle)
          have hsum_lt : ∑ x ∈ S, w x < ∑ x ∈ S, A :=
            Finset.sum_lt_sum hall_le ⟨i_min, hi_min, hlt_A⟩
          simp only [Finset.sum_const, smul_eq_mul, hcard] at hsum_lt
          omega
        have hne_mm : i_min ≠ i_max := fun heq ↦ by rw [heq] at hlt_A; omega
        let S' := S.erase i_min
        have hcard' : S'.card = k := by
          rw [Finset.card_erase_of_mem hi_min, hcard]; omega
        have hi_max' : i_max ∈ S' := Finset.mem_erase.mpr ⟨hne_mm.symm, hi_max⟩
        let w' : α → ℕ := Function.update w i_max (w i_max - (A - w i_min))
        have hsum' : ∑ s ∈ S', w' s = k * A := by
          have hsplit := Finset.add_sum_erase S w hi_min
          have hsplit' := Finset.add_sum_erase S' w' hi_max'
          have hsplit_old := Finset.add_sum_erase S' w hi_max'
          have hrest : ∑ x ∈ S'.erase i_max, w' x = ∑ x ∈ S'.erase i_max, w x :=
            Finset.sum_congr rfl fun x hx ↦ Function.update_of_ne (Finset.ne_of_mem_erase hx) _ _
          have hwm : w' i_max = w i_max - (A - w i_min) := Function.update_self _ _ _
          have htot : w i_min + (w i_max + ∑ x ∈ S'.erase i_max, w x) = (k + 1) * A := by
            rw [hsplit_old, hsplit, hsum]
          have htot' : w' i_max + ∑ x ∈ S'.erase i_max, w' x = ∑ s ∈ S', w' s := hsplit'
          rw [hrest, hwm] at htot'
          have hmul : (k + 1) * A = k * A + A := by ring
          omega
        obtain ⟨self', alt', keep', hok', hwt'⟩ := ih S' hcard' w' hsum'
        let selfIdx : α → α :=
          Function.update self' i_min (if w i_min = 0 then i_max else i_min)
        let altIdx : α → α := Function.update alt' i_min i_max
        let keep : α → ℕ :=
          Function.update keep' i_min (if w i_min = 0 then 0 else A - w i_min)
        refine ⟨selfIdx, altIdx, keep, fun s hs ↦ ?_, fun t ht ↦ ?_⟩
        · by_cases hsm : s = i_min
          · rw [hsm]
            simp only [selfIdx, altIdx, keep, Function.update_self]
            split_ifs with hz
            · exact ⟨hA, hi_max, hi_max⟩
            · exact ⟨by omega, hi_min, hi_max⟩
          · have hs' : s ∈ S' := Finset.mem_erase.mpr ⟨hsm, hs⟩
            simp only [selfIdx, altIdx, keep, Function.update_of_ne hsm]
            obtain ⟨hk, h1, h2⟩ := hok' s hs'
            exact ⟨hk, Finset.mem_of_mem_erase h1, Finset.mem_of_mem_erase h2⟩
        · rw [← Finset.add_sum_erase S _ hi_min, ← Finset.add_sum_erase S _ hi_min]
          have h1_rest : (∑ s ∈ S', if selfIdx s = t then A - keep s else 0) =
              ∑ s ∈ S', if self' s = t then A - keep' s else 0 :=
            Finset.sum_congr rfl fun s hs ↦ by
              have hne_s := Finset.ne_of_mem_erase hs
              simp only [selfIdx, keep, Function.update_of_ne hne_s]
          have h2_rest : (∑ s ∈ S', if altIdx s = t then keep s else 0) =
              ∑ s ∈ S', if alt' s = t then keep' s else 0 :=
            Finset.sum_congr rfl fun s hs ↦ by
              have hne_s := Finset.ne_of_mem_erase hs
              simp only [altIdx, keep, Function.update_of_ne hne_s]
          rw [h1_rest, h2_rest]
          simp only [selfIdx, altIdx, keep, Function.update_self]
          by_cases htm : t = i_min
          · rw [htm]
            have hnot1 : ∑ s ∈ S', (if self' s = i_min then A - keep' s else 0) = 0 :=
              Finset.sum_eq_zero fun s hs ↦ by
                have hne_s : self' s ≠ i_min := Finset.ne_of_mem_erase (hok' s hs).2.1
                simp [hne_s]
            have hnot2 : ∑ s ∈ S', (if alt' s = i_min then keep' s else 0) = 0 :=
              Finset.sum_eq_zero fun s hs ↦ by
                have hne_s : alt' s ≠ i_min := Finset.ne_of_mem_erase (hok' s hs).2.2
                simp [hne_s]
            rw [hnot1, hnot2]
            by_cases hz : w i_min = 0
            · simp only [hz, ↓reduceIte, hne_mm.symm, add_zero]
            · simp only [hz, ↓reduceIte, hne_mm.symm, add_zero]; omega
          · have ht' : t ∈ S' := Finset.mem_erase.mpr ⟨htm, ht⟩
            have hrec := hwt' t ht'
            have hre : ∀ a b c d : ℕ, (a + b) + (c + d) = (a + c) + (b + d) := by omega
            rw [hre, hrec]
            by_cases htx : t = i_max
            · rw [htx]
              have hwm : w' i_max = w i_max - (A - w i_min) := Function.update_self _ _ _
              rw [hwm]
              by_cases hz : w i_min = 0
              · simp only [hz, ↓reduceIte, Nat.sub_zero, add_zero]; omega
              · simp only [hz, ↓reduceIte, hne_mm, zero_add]; omega
            · have hwo : w' t = w t := Function.update_of_ne htx _ _
              rw [hwo]
              have hne1 : i_max ≠ t := Ne.symm htx
              have hne2 : i_min ≠ t := Ne.symm htm
              by_cases hz : w i_min = 0 <;> simp [hz, hne1, hne2]

/-- Specialized Zero-Weight-Safe Vose Alias on `Fin d` (`A = 2^aleph > 0`). -/
theorem vose_alias_exists {d A : ℕ} (hA : 0 < A) (w : Fin d → ℕ)
    (hsum : ∑ s : Fin d, w s = d * A) :
    ∃ (selfIdx altIdx : Fin d → Fin d) (keep : Fin d → ℕ),
      (∀ s, keep s < A) ∧
      ∀ t : Fin d,
        (∑ s : Fin d, if selfIdx s = t then A - keep s else 0) +
        (∑ s : Fin d, if altIdx s = t then keep s else 0) = w t := by
  obtain ⟨sI, aI, kp, hok, hwt⟩ :=
    vose_alias_finset hA d (Finset.univ : Finset (Fin d)) (by simp) w hsum
  exact ⟨sI, aI, kp, fun s ↦ (hok s (Finset.mem_univ s)).1, fun t ↦ hwt t (Finset.mem_univ t)⟩

/-- Exact cardinality of `{j : Fin A | j.val < k}` (`= k` when `k ≤ A`). -/
theorem card_fin_lt (A k : ℕ) (hk : k ≤ A) :
    ((Finset.univ : Finset (Fin A)).filter (fun j : Fin A ↦ j.val < k)).card = k := by
  have hbij : ((Finset.univ : Finset (Fin A)).filter (fun j : Fin A ↦ j.val < k)).card =
      (Finset.univ : Finset (Fin k)).card := by
    apply Finset.card_bij (fun j hj ↦ (⟨j.val, (Finset.mem_filter.mp hj).2⟩ : Fin k))
    · intro _ _; exact Finset.mem_univ _
    · intro a _ b _ h; exact Fin.ext (congrArg (Fin.val (n := k)) h)
    · intro j _
      exact ⟨⟨j.val, lt_of_lt_of_le j.isLt hk⟩, by simp [j.isLt], by ext; rfl⟩
  simpa using hbij

/-- Exact cardinality of `{j : Fin A | ¬(j.val < k)}` (`= A - k` when `k ≤ A`). -/
theorem card_fin_not_lt (A k : ℕ) (hk : k ≤ A) :
    ((Finset.univ : Finset (Fin A)).filter (fun j : Fin A ↦ ¬ j.val < k)).card = A - k := by
  have hdisj : Disjoint ((Finset.univ : Finset (Fin A)).filter (fun j : Fin A ↦ j.val < k))
      ((Finset.univ : Finset (Fin A)).filter (fun j : Fin A ↦ ¬ j.val < k)) :=
    Finset.disjoint_left.mpr fun j h1 h2 ↦ (Finset.mem_filter.mp h2).2 (Finset.mem_filter.mp h1).2
  have hunion : (Finset.univ : Finset (Fin A)).filter (fun j : Fin A ↦ j.val < k) ∪
      (Finset.univ : Finset (Fin A)).filter (fun j : Fin A ↦ ¬ j.val < k) = Finset.univ := by
    ext j; simp only [Finset.mem_union, Finset.mem_filter, Finset.mem_univ, true_and, iff_true];
    exact em _
  have hcard := Finset.card_union_of_disjoint hdisj
  rw [hunion, card_fin_lt A k hk, Finset.card_univ, Fintype.card_fin] at hcard
  omega

/-- Raw THC Hamiltonian (definitionally identical to `Specs.thcHamiltonian`). -/
noncomputable def thcHamRaw {N M : ℕ} (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ) : Operator (2 ^ (2 * N)) :=
  (∑ σ : Fin 2, ∑ p : Fin N, ∑ q : Fin N, (h1eMod p q : ℂ) •
      ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ))) +
    (2 : ℂ)⁻¹ • ∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
      (zeta μ ν : ℂ) • (orbNumOp N (chi μ) σ * orbNumOp N (chi ν) τ)

/-- Raw shifted one-body matrix (definitionally identical to `Specs.thcShiftedOneBody`). -/
noncomputable def thcShiftedOneBodyRaw {N M : ℕ} (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ) : Matrix (Fin N) (Fin N) ℝ :=
  fun p q ↦ h1eMod p q + ∑ μ : Fin M, ∑ ν : Fin M, zeta μ ν * chi μ p * chi μ q

/-- Raw roundedness predicate (definitionally identical to `THCFactorization.IsRounded`). -/
def IsRoundedRaw {N M : ℕ} (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ)
    (aleph beth : ℕ) (lam : ℝ) : Prop :=
  (∀ μ, ∃ k, chi μ = givensVec beth k) ∧
  ∃ (t : Fin N → ℝ) (k : Fin N → Fin N → ℤ),
    let u := fun ℓ ↦ givensVec beth (k ℓ)
    let lamRep := ∑ ℓ, |t ℓ| + 2⁻¹ * ∑ μ, ∑ ν, |zeta μ ν|
    let q := lamRep / (((N + M * (M + 1) / 2 : ℕ) : ℝ) * 2 ^ aleph)
    thcShiftedOneBodyRaw h1eMod chi zeta = ∑ ℓ, t ℓ • vecMulVec (u ℓ) (u ℓ) ∧ lamRep ≤ lam ∧
      (∀ ℓ, ∃ j : ℕ, |t ℓ| = j * q) ∧ (∀ μ ν, μ < ν → ∃ j : ℕ, |zeta μ ν| = j * q) ∧
      ∀ μ, ∃ j : ℕ, |zeta μ μ| = 2 * j * q

/-- `thcHamRaw` preserves the `η`-electron sector (commutes with Hamming-weight projector). -/
theorem thcHamRaw_comm_sector {N M : ℕ} (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ) (η : ℕ) :
    let P := Matrix.diagonal (fun i : Fin (2 ^ (2 * N)) ↦
      if ∑ q : Fin (2 * N), (basisBits (2 * N) i q).val = η then (1 : ℂ) else 0)
    thcHamRaw h1eMod chi zeta * P = P * thcHamRaw h1eMod chi zeta := by
  intro P
  have horb_comm : ∀ (v : Fin N → ℝ) (σ : Fin 2), orbNumOp N v σ * P = P * orbNumOp N v σ := by
    intro v σ
    have horb : orbNumOp N v σ =
        ∑ p : Fin N, ∑ q : Fin N, ((v p * v q : ℝ) : ℂ) •
          ((jwOp (2 * N) (spinWire N p σ))ᴴ * jwOp (2 * N) (spinWire N q σ)) := by
      unfold orbNumOp
      simp only [conjTranspose_sum, conjTranspose_smul, Complex.star_def, Complex.conj_ofReal,
        Finset.sum_mul, Finset.mul_sum, Matrix.smul_mul, Matrix.mul_smul, smul_smul,
        Complex.ofReal_mul]
      rw [Finset.sum_comm]
      refine Finset.sum_congr rfl fun p _ ↦ Finset.sum_congr rfl fun q _ ↦ ?_
      rw [mul_comm (v q : ℂ)]
    rw [horb]
    simp only [Finset.sum_mul, Finset.mul_sum, Matrix.smul_mul, Matrix.mul_smul]
    refine Finset.sum_congr rfl fun p _ ↦ Finset.sum_congr rfl fun q _ ↦ ?_
    exact congrArg (((v p * v q : ℝ) : ℂ) • ·)
      (jwOp_dag_mul_comm_sector (2 * N) η (spinWire N p σ) (spinWire N q σ))
  unfold thcHamRaw
  rw [Matrix.add_mul, Matrix.mul_add]
  congr 1
  · simp only [Finset.sum_mul, Finset.mul_sum, Matrix.smul_mul, Matrix.mul_smul]
    refine Finset.sum_congr rfl fun σ _ ↦ Finset.sum_congr rfl fun p _ ↦
      Finset.sum_congr rfl fun q _ ↦ ?_
    exact congrArg ((h1eMod p q : ℂ) • ·)
      (jwOp_dag_mul_comm_sector (2 * N) η (spinWire N p σ) (spinWire N q σ))
  · simp only [Matrix.smul_mul, Matrix.mul_smul, Finset.sum_mul, Finset.mul_sum]
    congr 1
    refine Finset.sum_congr rfl fun σ _ ↦ Finset.sum_congr rfl fun τ _ ↦
      Finset.sum_congr rfl fun μ _ ↦ Finset.sum_congr rfl fun ν _ ↦ ?_
    congr 1
    rw [Matrix.mul_assoc, horb_comm (chi ν) τ, ← Matrix.mul_assoc, horb_comm (chi μ) σ,
      Matrix.mul_assoc]

end ClassicalData

/-! ## Section 2: `0`-`TOFF` PREPARE Primitives & 1-Step Phase-Gradient AA Analysis -/

section PreparePrimitives

variable {Var : Type} {n : ℕ}

/-- Support of `xorWordCirc a rData ha word` lies in `{a} ∪ rData.image`. -/
theorem support_xorWordCirc {w : ℕ} (a : Wire n) (rData : QRegister w n)
    (ha : a ∉ rData.image) (word : Fin w → ZMod 2) :
    (xorWordCirc a rData ha word).support ⊆ insert a rData.image := by
  unfold xorWordCirc
  induction w with
  | zero => simp [xorWordCirc.go]
  | succ k ih =>
      intro q hq
      unfold xorWordCirc.go at hq
      simp only [Circuit.support_seq, Finset.mem_union] at hq
      rcases hq with h1 | h2
      · split_ifs at h1
        · rw [Circuit.support_cnot] at h1
          simp only [Finset.mem_insert, Finset.mem_singleton] at h1 ⊢
          rcases h1 with rfl | rfl
          · exact Or.inl rfl
          · exact Or.inr ((QRegister.mem_image _ _).mpr ⟨0, rfl⟩)
        · simp at h1
      · have hsub :=
          ih (regTail rData) (fun hm ↦ ha (regTail_image_subset rData hm)) (fun i ↦ word i.succ) h2
        rcases Finset.mem_insert.mp hsub with rfl | hm
        · exact Finset.mem_insert_self _ _
        · exact Finset.mem_insert_of_mem (regTail_image_subset rData hm)

/-- Parallel Hadamard on every wire of a register (`0` `T`, `0` `TOFF`). -/
def regHCirc : ∀ {w : ℕ} (_r : QRegister w n), Circuit n
  | 0, _ => .identity
  | _ + 1, r => Circuit.H (r 0) ;;ᶜ regHCirc (regTail r)

@[simp]
theorem count_regHCirc_t : ∀ {w : ℕ} (r : QRegister w n), (regHCirc r).count PrimitiveGate.T = 0
  | 0, _ => rfl
  | _ + 1, r => by simp [regHCirc, count_regHCirc_t]

@[simp]
theorem count_regHCirc_toff : ∀ {w : ℕ} (r : QRegister w n),
    (regHCirc r).count PrimitiveGate.TOFF = 0
  | 0, _ => rfl
  | _ + 1, r => by simp [regHCirc, count_regHCirc_toff]

theorem support_regHCirc : ∀ {w : ℕ} (r : QRegister w n), (regHCirc r).support ⊆ r.image
  | 0, _ => by simp [regHCirc]
  | _ + 1, r => fun q hq ↦ by
      simp only [regHCirc, Circuit.support_seq, Finset.mem_union, Circuit.H,
        Circuit.support_single, Finset.mem_singleton] at hq
      rcases hq with rfl | h
      · exact (QRegister.mem_image _ _).mpr ⟨0, rfl⟩
      · exact regTail_image_subset r (support_regHCirc (regTail r) h)

theorem regHCirc_mul_self : ∀ {w : ℕ} (r : QRegister w n),
    (regHCirc r).eval * (regHCirc r).eval = 1
  | 0, _ => by simp [regHCirc]
  | _ + 1, r => by
      have hcomm : (Circuit.H (r 0)).eval * (regHCirc (regTail r)).eval =
          (regHCirc (regTail r)).eval * (Circuit.H (r 0)).eval := by
        apply Subtype.ext
        simp only [Submonoid.coe_mul]
        have hdisj : Disjoint (Circuit.H (r 0)).support (regHCirc (regTail r)).support :=
          Finset.disjoint_left.mpr fun q h1 h2 ↦ by
            simp only [Circuit.H, Circuit.support_single, Finset.mem_singleton] at h1
            subst h1; exact head_not_mem_regTail_image r (support_regHCirc (regTail r) h2)
        have h1 :
          (Circuit.H (r 0)).eval.1 =
          (QRegister.singleton (r 0)).embedMatrix PrimitiveGate.H.eval.1 := by
          simp [Circuit.eval]
        rw [h1]
        exact (circuit_comm_embedMatrix (QRegister.singleton (r 0)) (regHCirc (regTail r))
          (fun q hq hm ↦ Finset.disjoint_left.mp hdisj
            (by
              simp only [QRegister.image_singleton, Finset.mem_singleton] at hm
              simp [Circuit.H,
                hm]) hq)
          PrimitiveGate.H.eval.1).symm
      have hH2 : (Circuit.H (r 0)).eval * (Circuit.H (r 0)).eval = 1 := by
        apply unitary_ext_ket; intro β
        simp only [Submonoid.coe_mul, Submonoid.coe_one, ← Matrix.mulVec_mulVec, Matrix.one_mulVec,
          ket_H, Matrix.mulVec_smul, Matrix.mulVec_add, Function.update_self, Function.update_idem,
          smul_add, smul_smul]
        rcases bit_cases (β (r 0)) with hb | hb
        · have hs : Function.update β (r 0) 0 = β :=
            by rw [← hb]; exact Function.update_eq_self (r 0) β
          simp only [hb, one_ne_zero, ↓reduceIte, bitSign, mul_one, hs]
          rw [show (sqrtHalf * sqrtHalf) • ket β + (sqrtHalf * sqrtHalf) •
            ket (Function.update β (r 0) 1) +
              ((sqrtHalf * sqrtHalf) • ket β + (sqrtHalf * (sqrtHalf * -1)) •
                ket (Function.update β (r 0) 1)) =
              (2 * (sqrtHalf * sqrtHalf)) • ket β by module, sqrtHalf_mul_sqrtHalf]
          norm_num
        · have hs : Function.update β (r 0) 1 = β :=
            by rw [← hb]; exact Function.update_eq_self (r 0) β
          simp only [hb, one_ne_zero, ↓reduceIte, bitSign, mul_one, hs]
          rw [show (sqrtHalf * sqrtHalf) • ket (Function.update β (r 0) 0) + (sqrtHalf * sqrtHalf) •
            ket β +
              ((sqrtHalf * -1 * sqrtHalf) • ket (Function.update β (r 0) 0) +
                (sqrtHalf * -1 * (sqrtHalf * -1)) • ket β) =
              (2 * (sqrtHalf * sqrtHalf)) • ket β by module, sqrtHalf_mul_sqrtHalf]
          norm_num
      simp only [regHCirc, Circuit.eval_seq]
      calc (regHCirc (regTail r)).eval * (Circuit.H (r 0)).eval *
            ((regHCirc (regTail r)).eval * (Circuit.H (r 0)).eval)
          = (regHCirc (regTail r)).eval * ((Circuit.H (r 0)).eval * (regHCirc (regTail r)).eval) *
              (Circuit.H (r 0)).eval := by simp [mul_assoc]
        _ = (regHCirc (regTail r)).eval * (regHCirc (regTail r)).eval *
              ((Circuit.H (r 0)).eval * (Circuit.H (r 0)).eval) := by rw [hcomm]; simp [mul_assoc]
        _ = 1 := by rw [regHCirc_mul_self (regTail r), hH2, mul_one]

/-- `regHCirc` applied to a state with `β (r i) = 0 ∀ i` produces the uniform superposition over
`r`. -/
theorem ket_regHCirc_zero : ∀ {w : ℕ} (r : QRegister w n) (β : BitAssignment n)
    (_h0 : ∀ i : Fin w, β (r i) = 0),
    (regHCirc r).eval.1 *ᵥ ket β =
      (sqrtHalf ^ w) • ∑ x : Fin (2 ^ w), ket (writeReg β r (basisBits w x))
  | 0, r, β, _ => by
      have h1 : (∑ x : Fin (2 ^ 0), ket (writeReg β r (basisBits 0 x))) =
          ket (writeReg β r (basisBits 0 ⟨0, by norm_num⟩)) := by
        rw [Finset.sum_eq_single ⟨0, by norm_num⟩]
        · intro x _ hx; exact absurd (Fin.ext (by omega)) hx
        · simp
      simp only [regHCirc, Circuit.eval_identity, Submonoid.coe_one, Matrix.one_mulVec,
        _root_.pow_zero, one_smul, h1]
      apply congrArg ket; funext q
      exact (writeReg_apply_of_not_mem β r _ q (fun ⟨i, _⟩ ↦ i.elim0)).symm
  | w + 1, r, β, h0 => by
      simp only [regHCirc, eval_seq_mulVec, ket_H, h0 0, bitSign, ↓reduceIte, one_smul,
        Matrix.mulVec_smul, Matrix.mulVec_add]
      have hself : Function.update β (r 0) 0 = β :=
        by rw [← h0 0]; exact Function.update_eq_self (r 0) β
      rw [hself]
      have h0t : ∀ i : Fin w, β (regTail r i) = 0 := fun i ↦ h0 i.succ
      have h1t : ∀ i : Fin w, Function.update β (r 0) 1 (regTail r i) = 0 := fun i ↦ by
        rw [regTail_apply, Function.update_of_ne (fun h ↦ Fin.succ_ne_zero i (r.wires.injective h))]
        exact h0 i.succ
      rw [ket_regHCirc_zero (regTail r) β h0t, ket_regHCirc_zero (regTail r) _ h1t,
        ← smul_add, smul_smul, ← pow_succ']
      congr 1
      let e : Fin (2 ^ w) ⊕ Fin (2 ^ w) ≃ Fin (2 ^ (w + 1)) :=
        { toFun := fun
            | Sum.inl x => ⟨2 * x.val, by have hx := x.isLt; rw [pow_succ]; omega⟩
            | Sum.inr x => ⟨2 * x.val + 1, by have hx := x.isLt; rw [pow_succ]; omega⟩
          invFun := fun y ↦
            have hy : y.val < 2 * 2 ^ w := by simpa [pow_succ, mul_comm] using y.isLt
            if y.val % 2 = 0 then Sum.inl ⟨y.val / 2, by omega⟩
            else Sum.inr ⟨y.val / 2, by omega⟩
          left_inv := fun s ↦ by
            cases s with
            | inl x =>
                have h0' : (2 * x.val) % 2 = 0 := by omega
                simp only [h0', ↓reduceIte]; congr 1; apply Fin.ext; dsimp; omega
            | inr x =>
                have h1' : (2 * x.val + 1) % 2 ≠ 0 := by omega
                simp only [h1', ↓reduceIte]; congr 1; apply Fin.ext; dsimp; omega
          right_inv := fun y ↦ by
            by_cases hm : y.val % 2 = 0
            · simp only [hm, ↓reduceIte]; apply Fin.ext; dsimp; omega
            · simp only [hm, ↓reduceIte]; apply Fin.ext; dsimp; omega }
      rw [← Equiv.sum_comp e, Fintype.sum_sum_type]
      congr 1
      · refine Finset.sum_congr rfl fun x _ ↦ ?_
        apply congrArg ket; funext q
        by_cases hq : q ∈ r.image
        · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
          rw [writeReg_apply_reg, basisBits_eq_testBit]
          refine Fin.cases ?_ ?_ i
          · rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j,
              hj⟩ ↦ Fin.succ_ne_zero j (r.wires.injective hj)),
              h0 0]; simp [e, Nat.testBit_zero]
          · intro j
            rw [show r j.succ = regTail r j from rfl, writeReg_apply_reg, basisBits_eq_testBit]
            have htb : (2 * x.val).testBit (j.val + 1) = x.val.testBit j.val := by
              rw [Nat.testBit_succ, Nat.mul_div_cancel_left _ (by omega)]
            simp [e, Fin.val_succ, htb]
        · have hnot : q ∉ Set.range r.wires :=
            fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
          have hnot_t : q ∉ Set.range (regTail r).wires := fun ⟨i, hi⟩ ↦ hnot ⟨i.succ, hi⟩
          rw [writeReg_apply_of_not_mem _ _ _ _ hnot_t, writeReg_apply_of_not_mem _ _ _ _ hnot]
      · refine Finset.sum_congr rfl fun x _ ↦ ?_
        apply congrArg ket; funext q
        by_cases hq : q ∈ r.image
        · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
          rw [writeReg_apply_reg, basisBits_eq_testBit]
          refine Fin.cases ?_ ?_ i
          · rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j,
              hj⟩ ↦ Fin.succ_ne_zero j (r.wires.injective hj)),
              Function.update_self]; simp [e, Nat.testBit_zero]
          · intro j
            rw [show r j.succ = regTail r j from rfl, writeReg_apply_reg, basisBits_eq_testBit]
            have htb : (2 * x.val + 1).testBit (j.val + 1) = x.val.testBit j.val := by
              rw [Nat.testBit_succ]; congr 1; omega
            simp [e, Fin.val_succ, htb]
        · have hnot : q ∉ Set.range r.wires :=
            fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
          have hnot_t : q ∉ Set.range (regTail r).wires := fun ⟨i, hi⟩ ↦ hnot ⟨i.succ, hi⟩
          have hne0 : q ≠ r 0 := fun h ↦ hnot ⟨0, h.symm⟩
          rw [writeReg_apply_of_not_mem _ _ _ _ hnot_t, writeReg_apply_of_not_mem _ _ _ _ hnot,
            Function.update_of_ne hne0]

/-- `⟨0^w|_r H^w |x⟩_r = sqrtHalf ^ w` projected onto `|0^w⟩_r`. -/
theorem ket_proj_regHCirc (w : ℕ) (r : QRegister w n) (β : BitAssignment n) :
    r.basisOutcomeProjector 0 *ᵥ (regHCirc r).eval.1 *ᵥ ket β =
      (sqrtHalf ^ w) • ket (writeReg β r (fun _ ↦ 0)) := by
  have hH_symm : (regHCirc r).eval.1ᴴ = (regHCirc r).eval.1 := by
    have h2 := congrArg Subtype.val (regHCirc_mul_self r)
    have hu := congrArg Subtype.val (Unitary.star_mul_self (regHCirc r).eval)
    simp only [Submonoid.coe_mul, Submonoid.coe_one, Unitary.coe_star,
      Matrix.star_eq_conjTranspose] at h2 hu
    calc (regHCirc r).eval.1ᴴ = (regHCirc r).eval.1ᴴ * ((regHCirc r).eval.1 *
      (regHCirc r).eval.1) := by
            rw [h2, Matrix.mul_one]
      _ = ((regHCirc r).eval.1ᴴ * (regHCirc r).eval.1) * (regHCirc r).eval.1 :=
        by rw [← Matrix.mul_assoc]
      _ = (regHCirc r).eval.1 := by rw [hu, Matrix.one_mul]
  let β0 := writeReg β r (fun _ ↦ 0)
  have hβ0_zero : ∀ i : Fin w, β0 (r i) = 0 := fun i ↦ writeReg_apply_reg β r _ i
  have hzero_wr : ∀ γ : BitAssignment n, (∀ i : Fin w, γ (r i) = 0) →
      (∀ q, q ∉ r.image → γ q = β q) → γ = β0 := fun γ hγ0 hγo ↦ by
    funext q
    by_cases hm : q ∈ r.image
    · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩; rw [hγ0 i, hβ0_zero i]
    · rw [hγo q hm];
      exact (writeReg_apply_of_not_mem β r _ q (fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i,
        hi⟩))).symm
  funext a
  let α := basisBits n a
  have hinner : (r.basisOutcomeProjector 0 *ᵥ (regHCirc r).eval.1 *ᵥ ket β) a =
      if ∀ i : Fin w, α (r i) = 0 then ((regHCirc r).eval.1 *ᵥ ket β) a else 0 := by
    change ∑ b : Fin (2 ^ n), r.basisOutcomeProjector 0 a b * ((regHCirc r).eval.1 *ᵥ ket β) b = _
    have hdiag : ∀ b : Fin (2 ^ n), r.basisOutcomeProjector 0 a b =
        if b = a ∧ ∀ i : Fin w, α (r i) = 0 then 1 else 0 := fun b ↦ by
      have hk := congrFun (ket_reg_projector_zero r (basisBits n b)) a
      rw [← single_eq_ket, Matrix.mulVec_single_one, Matrix.col_apply] at hk
      rw [hk]
      by_cases h0 : ∀ i : Fin w, basisBits n b (r i) = 0
      · rw [ite_eq_left h0]
        simp only [Pi.single_apply]
        by_cases hba : a = b
        · subst hba; simp [α, h0]
        · have hne : b ≠ a := Ne.symm hba; simp [hba, hne]
      · rw [ite_eq_right h0]; simp only [Pi.zero_apply]
        by_cases hba : b = a
        · subst hba; simp [α, h0]
        · simp [hba]
    simp_rw [hdiag]
    by_cases hα0 : ∀ i : Fin w, α (r i) = 0 <;> simp [hα0]
  rw [hinner]
  have hmat_entry : ((regHCirc r).eval.1 *ᵥ ket β) a =
      star (((regHCirc r).eval.1 *ᵥ ket α) ((basisBits n).symm β)) := by
    have h1 : ((regHCirc r).eval.1 *ᵥ ket β) a = (regHCirc r).eval.1 a ((basisBits n).symm β) := by
      rw [ket, basisState, Matrix.mulVec_single_one, Matrix.col_apply]
    have h2 : ((regHCirc r).eval.1 *ᵥ ket α) ((basisBits n).symm β) =
        (regHCirc r).eval.1 ((basisBits n).symm β) a := by
      simp [ket, basisState, α, Matrix.col_apply]
    rw [h1, h2]
    have hs := congrFun (congrFun hH_symm a) ((basisBits n).symm β)
    simpa [Matrix.conjTranspose_apply] using hs.symm
  by_cases hα0 : ∀ i : Fin w, α (r i) = 0
  · rw [ite_eq_left hα0, hmat_entry, ket_regHCirc_zero r α hα0]
    simp only [Pi.smul_apply, smul_eq_mul, Finset.sum_apply, ket, basisState, Pi.single_apply,
      star_mul, star_pow, star_sum]
    have hsh_star : star sqrtHalf = sqrtHalf := by dsimp [sqrtHalf]; simp
    rw [hsh_star]
    by_cases hsame : ∀ q, q ∉ r.image → α q = β q
    · have hα_eq : α = β0 := hzero_wr α hα0 hsame
      have hwr_eq : writeReg α r (basisBits w (localIdx r β)) = β := by
        funext q
        by_cases hm : q ∈ r.image
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
          rw [writeReg_apply_reg]; simp [localIdx]
        · rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i,
            hi⟩)),
            hsame q hm]
      have hsum1 : (∑ x : Fin (2 ^ w),
          star (if (basisBits n).symm β =
            (basisBits n).symm (writeReg α r (basisBits w x)) then (1 : ℂ) else 0)) = 1 := by
        rw [Finset.sum_eq_single (localIdx r β)]
        · rw [hwr_eq]; simp
        · intro x _ hx
          have hne : (basisBits n).symm β ≠ (basisBits n).symm (writeReg α r (basisBits w x)) := by
            intro heq
            have h1 := (basisBits n).symm.injective heq
            apply hx; apply (basisBits w).injective
            funext i; rw [localIdx, Equiv.apply_symm_apply]
            have := congrFun h1 (r i); rw [writeReg_apply_reg] at this; exact this.symm
          simp [hne]
        · simp
      rw [hsum1, one_mul]
      have ha_eq : a = (basisBits n).symm β0 := by rw [← hα_eq]; simp [α]
      dsimp only [β0] at ha_eq; simp [ha_eq]
    · have hne_a : a ≠ (basisBits n).symm β0 := by
        intro heq; apply hsame; intro q hq
        have h1 : α = β0 := by dsimp [α]; rw [heq]; simp
        rw [h1]
        exact writeReg_apply_of_not_mem β r _ q (fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i,
          hi⟩))
      have hsum0 : (∑ x : Fin (2 ^ w),
          star (if (basisBits n).symm β =
            (basisBits n).symm (writeReg α r (basisBits w x)) then (1 : ℂ) else 0)) = 0 :=
        Finset.sum_eq_zero fun x _ ↦ by
          have hne : (basisBits n).symm β ≠ (basisBits n).symm (writeReg α r (basisBits w x)) := by
            intro heq; apply hsame; intro q hq
            have h1 := congrFun ((basisBits n).symm.injective heq) q
            rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
              hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))] at h1
            exact h1.symm
          simp [hne]
      rw [hsum0, zero_mul]
      dsimp only [β0] at hne_a; simp [hne_a]
  · rw [ite_eq_right hα0]
    have hne_a : a ≠ (basisBits n).symm β0 := by
      intro heq; apply hα0; intro i
      have h1 : α = β0 := by dsimp [α]; rw [heq]; simp
      rw [h1]; exact hβ0_zero i
    dsimp only [β0] at hne_a
    simp [ket, basisState, hne_a]

/-- General width `w : ℕ` (including `w = 0`!) wrapper around `QROAM.ltReg` (`4 * w` `T`, `0`
`TOFF`). -/
def ltReg0Dyn (v : Var) :
    ∀ {w : ℕ} (cIn out : Wire n) (rA rB rCarry : QRegister w n)
      (_hab : rA.DisjointWires rB) (_hac : rA.DisjointWires rCarry) (_hbc : rB.DisjointWires rCarry)
      (_hca : cIn ∉ rA.image) (_hcb : cIn ∉ rB.image) (_hcc : cIn ∉ rCarry.image)
      (_hoa : out ∉ rA.image) (_hob : out ∉ rB.image) (_hoc : out ∉ rCarry.image)
      (_hco : cIn ≠ out), DynamicCircuit Var n
  | 0, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _ => .identity
  | _ + 1, cIn, out, rA, rB, rCarry, hab, hac, hbc, hca, hcb, hcc, hoa, hob, hoc, hco =>
      ltReg v cIn out rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco

@[simp]
theorem count_ltReg0Dyn_t (v : Var) {w : ℕ} (cIn out : Wire n) (rA rB rCarry : QRegister w n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (ltReg0Dyn v cIn out rA rB rCarry h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.T = 4 *
      w := by
  cases w <;> simp [ltReg0Dyn]

@[simp]
theorem count_ltReg0Dyn_toff (v : Var) {w : ℕ} (cIn out : Wire n) (rA rB rCarry : QRegister w n)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (ltReg0Dyn v cIn out rA rB rCarry h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.TOFF =
      0 := by
  cases w <;> simp [ltReg0Dyn]

theorem cleanSim_ltReg0Dyn [DecidableEq Var] (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rB rCarry : QRegister w n)
    (hab : rA.DisjointWires rB) (hac : rA.DisjointWires rCarry) (hbc : rB.DisjointWires rCarry)
    (hca : cIn ∉ rA.image) (hcb : cIn ∉ rB.image) (hcc : cIn ∉ rCarry.image)
    (hoa : out ∉ rA.image) (hob : out ∉ rB.image) (hoc : out ∉ rCarry.image)
    (hco : cIn ≠ out) :
    let hcr : (QRegister.singleton cIn).DisjointWires rCarry := by
      rw [QRegister.disjoint_iff]; intro _ j;
      exact QRegister.ne_apply_of_not_mem_image rCarry cIn hcc j
    CleanSim v ((QRegister.singleton cIn).concat rCarry hcr) (ltRegUnitary out rA rB hoa hob)
      (ltReg0Dyn v cIn out rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco) := by
  intro hcr
  cases w with
  | zero =>
      have h1 : ltRegUnitary out rA rB hoa hob = 1 := by
        apply unitary_ext_ket; intro β
        simp [ltRegUnitary, involUnitary_mulVec_ket, ltRegFn, regNat_zero_width,
          Function.update_eq_self]
      rw [h1]; exact CleanSim.of_circuit_disjoint v _ .identity (by simp)
  | succ w =>
      exact cleanSim_ltReg v cIn out rA rB rCarry hab hac hbc hca hcb hcc hoa hob hoc hco

/-- Arbitrary-constant wrapper around `QROAM.ltConst` handling `K ≥ 2^(w+1)` (`≤ 4 * (w + 1)` `T`,
`0` `TOFF`). -/
def ltConstAnyDyn (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rTmp rCarry : QRegister (w + 1) n) (K : ℕ)
    (hat : rA.DisjointWires rTmp) (hac : rA.DisjointWires rCarry) (htc : rTmp.DisjointWires rCarry)
    (hca : cIn ∉ rA.image) (hct : cIn ∉ rTmp.image) (hcc : cIn ∉ rCarry.image)
    (hoa : out ∉ rA.image) (hot : out ∉ rTmp.image) (hoc : out ∉ rCarry.image)
    (hco : cIn ≠ out) : DynamicCircuit Var n :=
  if 2 ^ (w + 1) ≤ K then .circuit (Circuit.X out)
  else ltConst v cIn out rA rTmp rCarry K hat hac htc hca hct hcc hoa hot hoc hco

theorem count_ltConstAnyDyn_t_le (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rTmp rCarry : QRegister (w + 1) n) (K : ℕ)
    {h1 h2 h3 h4 h5 h6 h7 h8 h9 h10} :
    (ltConstAnyDyn v cIn out rA rTmp rCarry K h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count PrimitiveGate.T
      ≤
      4 * (w + 1) := by
  unfold ltConstAnyDyn; split_ifs <;> simp

theorem count_ltConstAnyDyn_toff (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rTmp rCarry : QRegister (w + 1) n) (K : ℕ)
    (h1 h2 h3 h4 h5 h6 h7 h8 h9 h10) :
    (ltConstAnyDyn v cIn out rA rTmp rCarry K h1 h2 h3 h4 h5 h6 h7 h8 h9 h10).count
      PrimitiveGate.TOFF = 0 := by
  unfold ltConstAnyDyn; split_ifs <;> simp

theorem cleanSim_ltConstAnyDyn [DecidableEq Var] (v : Var) {w : ℕ} (cIn out : Wire n)
    (rA rTmp rCarry : QRegister (w + 1) n) (K : ℕ)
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
      (ltConstAnyDyn v cIn out rA rTmp rCarry K hat hac htc hca hct hcc hoa hot hoc hco) := by
  intro hdisj_cc hdisj_all
  unfold ltConstAnyDyn
  by_cases hge : 2 ^ (w + 1) ≤ K
  · rw [ite_eq_left hge]
    have hU : ltConstUnitary out rA K hoa = (Circuit.X out).eval := by
      apply unitary_ext_ket; intro β
      have hlt : regNat rA β < K := lt_of_lt_of_le (regNat_lt rA β) hge
      rw [ket_X]
      simp only [ltConstUnitary, involUnitary_mulVec_ket, ltConstFn, hlt, ↓reduceIte]
    rw [hU]
    exact CleanSim.of_circuit_disjoint v _ (Circuit.X out) (Finset.disjoint_left.mpr fun q hq hm ↦
      by
      simp only [Circuit.X, Circuit.support_single, Finset.mem_singleton] at hq; subst hq
      rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
      revert hi
      refine Fin.addCases (fun it hi ↦ ?_) (fun jc hi ↦ ?_) i
      · exact hot ((QRegister.mem_image _ _).mpr ⟨it,
          by simpa [QRegister.concat_apply_left] using hi⟩)
      · revert hi
        refine Fin.addCases (fun _ hi ↦ ?_) (fun jr hi ↦ ?_) jc
        · exact hco (by simpa [QRegister.concat_apply_right, QRegister.concat_apply_left] using hi)
        · exact hoc ((QRegister.mem_image _ _).mpr ⟨jr,
            by simpa [QRegister.concat_apply_right] using hi⟩))
  · rw [ite_eq_right hge]
    exact cleanSim_ltConst v cIn out rA rTmp rCarry K (not_le.mp hge)
      hat hac htc hca hct hcc hoa hot hoc hco

/-- `0`-`TOFF` all-zero test `eqZeroDyn`: flips `out` iff `regNat rA β = 0` (`4 * w` `T`, `0`
`TOFF`). -/
def eqZeroDyn (v : Var) {w : ℕ}
    (rA : QRegister (w + 1) n) (out : Wire n) (rAncs : QRegister w n)
    (hoa : out ∉ rA.image) (hoanc : out ∉ rAncs.image) (haanc : rA.DisjointWires rAncs) :
    DynamicCircuit Var n :=
  .seq (.circuit (regNot rA))
    (.seq (mcxAcc v (rA 0) out (regTail rA) rAncs
        (QRegister.ne_apply_of_not_mem_image rA out hoa 0).symm
        (head_not_mem_regTail_image rA)
        (haanc.apply_not_mem_right 0)
        (fun hm ↦ hoa (regTail_image_subset rA hm))
        hoanc
        (by rw [QRegister.disjoint_iff]; intro i j; exact haanc.ne i.succ j))
      (.circuit (regNot rA)))

@[simp]
theorem count_eqZeroDyn_t (v : Var) {w : ℕ} (rA : QRegister (w + 1) n) (out : Wire n)
    (rAncs : QRegister w n) (h1 h2 h3) :
    (eqZeroDyn v rA out rAncs h1 h2 h3).count PrimitiveGate.T = 4 * w := by
  simp [eqZeroDyn]

@[simp]
theorem count_eqZeroDyn_toff (v : Var) {w : ℕ} (rA : QRegister (w + 1) n) (out : Wire n)
    (rAncs : QRegister w n) (h1 h2 h3) :
    (eqZeroDyn v rA out rAncs h1 h2 h3).count PrimitiveGate.TOFF = 0 := by
  simp [eqZeroDyn]

/-- Bit-assignment involution flipping `out` iff all bits of `rA` are zero. -/
noncomputable def eqZeroFn {w : ℕ} (rA : QRegister w n) (out : Wire n)
    (β : BitAssignment n) : BitAssignment n :=
  Function.update β out (β out + if regNat rA β = 0 then 1 else 0)

theorem eqZeroFn_invol {w : ℕ} (rA : QRegister w n) (out : Wire n)
    (hoa : out ∉ rA.image) (β : BitAssignment n) :
    eqZeroFn rA out (eqZeroFn rA out β) = β := by
  unfold eqZeroFn
  have ha : ∀ b, regNat rA (Function.update β out b) = regNat rA β := fun b ↦ by
    unfold regNat localIdx; congr 1; apply congrArg (basisBits w).symm; funext i
    exact Function.update_of_ne (QRegister.ne_apply_of_not_mem_image rA out hoa i).symm b β
  simp only [ha, Function.update_self, Function.update_idem]
  rw [add_assoc, CharTwo.add_self_eq_zero, add_zero, Function.update_eq_self]

/-- All-zero test unitary flipping `out` iff `regNat rA = 0`. -/
noncomputable def eqZeroUnitary {w : ℕ} (rA : QRegister w n) (out : Wire n)
    (hoa : out ∉ rA.image) : Unitary (2 ^ n) :=
  involUnitary (eqZeroFn rA out) (eqZeroFn_invol rA out hoa)

theorem cleanSim_eqZeroDyn [DecidableEq Var] (v : Var) {w : ℕ}
    (rA : QRegister (w + 1) n) (out : Wire n) (rAncs : QRegister w n)
    (hoa : out ∉ rA.image) (hoanc : out ∉ rAncs.image) (haanc : rA.DisjointWires rAncs) :
    CleanSim v rAncs (eqZeroUnitary rA out hoa) (eqZeroDyn v rA out rAncs hoa hoanc haanc) := by
  have hnot := CleanSim.of_circuit_disjoint v rAncs (regNot rA)
    (Finset.disjoint_left.mpr fun q hq hm ↦ by
      have ha := support_regNot_subset rA hq
      rw [QRegister.mem_image] at ha hm
      rcases ha with ⟨i, hi⟩; rcases hm with ⟨j, hj⟩
      exact haanc.ne i j (hi.trans hj.symm))
  have ha0o : rA 0 ≠ out := (QRegister.ne_apply_of_not_mem_image rA out hoa 0).symm
  have hotail : out ∉ (regTail rA).image := fun hm ↦ hoa (regTail_image_subset rA hm)
  have hmcx := cleanSim_mcxAcc v (rA 0) out (regTail rA) rAncs
    ha0o (head_not_mem_regTail_image rA) (haanc.apply_not_mem_right 0) hotail hoanc
    (by rw [QRegister.disjoint_iff]; intro i j; exact haanc.ne i.succ j)
  have hfull := hnot.seq (hmcx.seq hnot)
  have hUeq :
    ((regNot rA).eval * mcxAccUnitary (rA 0) out (regTail rA) ha0o hotail) * (regNot rA).eval =
      eqZeroUnitary rA out hoa := by
    apply unitary_ext_ket; intro β
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_regNot, mcxAccUnitary,
      involUnitary_mulVec_ket, mcxAccFn, eqZeroUnitary, eqZeroFn]
    have hprod_iff : (regNotFn rA β (rA 0) * ∏ i : Fin w, regNotFn rA β (regTail rA i)) =
        if regNat rA β = 0 then 1 else 0 := by
      have hall_iff : regNat rA β = 0 ↔ ∀ i : Fin (w + 1), β (rA i) = 0 := by
        constructor
        · intro h0 i
          have htb := regNat_testBit rA β i
          rw [h0] at htb; rcases bit_cases (β (rA i)) with h | h
          · exact h
          · simp [h] at htb
        · intro hall
          apply Nat.eq_of_testBit_eq; intro k
          by_cases hk : k < w + 1
          · have htb := regNat_testBit rA β ⟨k, hk⟩
            rw [hall ⟨k, hk⟩] at htb; simpa using htb
          · have hlt : regNat rA β < 2 ^ k :=
              lt_of_lt_of_le (regNat_lt rA β) (Nat.pow_le_pow_right (by omega) (by omega))
            simp [Nat.testBit_lt_two_pow hlt]
      by_cases hz : regNat rA β = 0
      · rw [ite_eq_left hz]
        have hall := hall_iff.mp hz
        have h0 : regNotFn rA β (rA 0) = 1 := by rw [regNotFn_apply_mem rA β 0, hall 0, zero_add]
        have ht : ∀ i : Fin w, regNotFn rA β (rA i.succ) = 1 := fun i ↦ by
          rw [regNotFn_apply_mem rA β i.succ, hall i.succ, zero_add]
        simp only [regTail_apply]
        rw [h0]; simp [ht]
      · rw [ite_eq_right hz]
        have hex : ∃ i : Fin (w + 1), β (rA i) = 1 := by
          by_contra hnone; push Not at hnone
          exact hz (hall_iff.mpr fun i ↦ (bit_cases (β (rA i))).elim id (fun h ↦
            absurd h (hnone i)))
        rcases hex with ⟨i, hi⟩
        refine Fin.cases ?_ ?_ i hi
        · intro h0
          have : regNotFn rA β (rA 0) = 0 :=
            by rw [regNotFn_apply_mem rA β 0, h0, CharTwo.add_self_eq_zero]
          rw [this, zero_mul]
        · intro j hj
          have : regNotFn rA β (regTail rA j) = 0 := by
            rw [regTail_apply, regNotFn_apply_mem rA β j.succ, hj, CharTwo.add_self_eq_zero]
          rw [Finset.prod_eq_zero (Finset.mem_univ j) this, mul_zero]
    apply congrArg ket; funext q
    by_cases hqo : q = out
    · subst hqo
      rw [regNotFn_apply_outside rA _ _ hoa, Function.update_self,
        regNotFn_apply_outside rA _ _ hoa, hprod_iff, Function.update_self]
    · rw [Function.update_of_ne hqo]
      by_cases hqm : q ∈ rA.image
      · rw [QRegister.mem_image] at hqm; rcases hqm with ⟨i, rfl⟩
        rw [regNotFn_apply_mem rA _ i, Function.update_of_ne hqo, regNotFn_apply_mem rA _ i,
          add_assoc, CharTwo.add_self_eq_zero, add_zero]
      · rw [regNotFn_apply_outside rA _ _ hqm, Function.update_of_ne hqo,
          regNotFn_apply_outside rA _ _ hqm]
  rwa [hUeq] at hfull

/-- `0`-`TOFF` catalytic controlled phase `exp(2π i m / 2^(b+1))` via Gidney addition into `rCat`:
uses `4 * b` `T` gates (`0` `TOFF`) and `2 * b + 2` clean scratch (`cIn ++ rY ++ rCarry`). -/
def ctrlAddConstDyn (v : Var) {b : ℕ}
    (ctrl : Wire n) (rCat : QRegister (b + 1) n)
    (cIn : Wire n) (rY : QRegister (b + 1) n) (rCarry : QRegister b n)
    (hc_y : ctrl ∉ rY.image)
    (hxy : rCat.DisjointWires rY) (hxc : rCat.DisjointWires rCarry) (hyc : rY.DisjointWires rCarry)
    (hcx : cIn ∉ rCat.image) (hcy : cIn ∉ rY.image) (hcc : cIn ∉ rCarry.image)
    (m : ℕ) : DynamicCircuit Var n :=
  let word : Fin (b + 1) → ZMod 2 := fun i ↦ if m.testBit i.val then 1 else 0
  .seq (.circuit (xorWordCirc ctrl rY hc_y word))
    (.seq (gidneyAddAux v cIn rCat rY rCarry hxy hxc hyc hcx hcy hcc)
      (.circuit (xorWordCirc ctrl rY hc_y word)))

@[simp]
theorem count_ctrlAddConstDyn_t (v : Var) {b : ℕ}
    (ctrl : Wire n) (rCat : QRegister (b + 1) n) (cIn : Wire n)
    (rY : QRegister (b + 1) n) (rCarry : QRegister b n)
    (h1 h2 h3 h4 h5 h6 h7) (m : ℕ) :
    (ctrlAddConstDyn v ctrl rCat cIn rY rCarry h1 h2 h3 h4 h5 h6 h7 m).count PrimitiveGate.T = 4 *
      b := by
  simp [ctrlAddConstDyn]

@[simp]
theorem count_ctrlAddConstDyn_toff (v : Var) {b : ℕ}
    (ctrl : Wire n) (rCat : QRegister (b + 1) n) (cIn : Wire n)
    (rY : QRegister (b + 1) n) (rCarry : QRegister b n)
    (h1 h2 h3 h4 h5 h6 h7) (m : ℕ) :
    (ctrlAddConstDyn v ctrl rCat cIn rY rCarry h1 h2 h3 h4 h5 h6 h7 m).count PrimitiveGate.TOFF =
      0 := by
  simp [ctrlAddConstDyn]

/-- Exact catalytic simulation of `ctrlAddConstDyn`: applies diagonal phase
`if β ctrl = 1 then exp(2π i * m / 2^(b+1)) else 1` while leaving `rCat` in `|φ_{b+1}⟩`! -/
theorem cleanCatSim_ctrlAddConstDyn [DecidableEq Var] (v : Var) {b : ℕ}
    (ctrl : Wire n) (rCat : QRegister (b + 1) n)
    (cIn : Wire n) (rY : QRegister (b + 1) n) (rCarry : QRegister b n)
    (hc_cat : ctrl ∉ rCat.image) (hc_cin : ctrl ≠
      cIn) (hc_y : ctrl ∉ rY.image) (hc_k : ctrl ∉ rCarry.image)
    (hxy : rCat.DisjointWires rY) (hxc : rCat.DisjointWires rCarry) (hyc : rY.DisjointWires rCarry)
    (hcx : cIn ∉ rCat.image) (hcy : cIn ∉ rY.image) (hcc : cIn ∉ rCarry.image)
    (m : ℕ) :
    let h1 : (QRegister.singleton cIn).DisjointWires rY := by
      rw [QRegister.disjoint_iff]; intro _ j; exact QRegister.ne_apply_of_not_mem_image rY cIn hcy j
    let h2 : ((QRegister.singleton cIn).concat rY h1).DisjointWires rCarry :=
      QRegister.disjoint_comm.mp (disjoint_concat_right rCarry (QRegister.singleton cIn) rY h1
        (by
          rw [QRegister.disjoint_iff]; intro i _
          exact (QRegister.ne_apply_of_not_mem_image
            rCarry cIn hcc i).symm)
        (QRegister.disjoint_comm.mp hyc))
    let rScr := ((QRegister.singleton cIn).concat rY h1).concat rCarry h2
    CleanCatSim v rScr rCat (rCat.image ∪ rScr.image)
      (diagPhaseUnitary (fun β ↦
        if β ctrl = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1)) else 1)
        (fun β ↦ by
          split_ifs
          · have hr : star (Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1))) =
                Complex.exp (-(2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1))) := by
              rw [Complex.star_def, ← Complex.exp_conj]; congr 1
              simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
            rw [hr, ← Complex.exp_add]; simp
          · simp))
      (ctrlAddConstDyn v ctrl rCat cIn rY rCarry hc_y hxy hxc hyc hcx hcy hcc m) := by
  intro h1 h2 rScr
  let word : Fin (b + 1) → ZMod 2 := fun i ↦ if m.testBit i.val then 1 else 0
  have hadd := cleanSim_gidneyAddAux v cIn rCat rY rCarry hxy hxc hyc hcx hcy hcc
  have hxor_disj : Disjoint (xorWordCirc ctrl rY hc_y word).support rCarry.image :=
    Finset.disjoint_left.mpr fun q hq hm ↦ by
      have hsub := support_xorWordCirc ctrl rY hc_y word hq
      rcases Finset.mem_insert.mp hsub with rfl | h2'
      · exact hc_k hm
      · rw [QRegister.mem_image] at h2' hm
        rcases h2' with ⟨i, hi⟩; rcases hm with ⟨j, hj⟩
        exact hyc.ne i j (hi.trans hj.symm)
  have hxor := CleanSim.of_circuit_disjoint v rCarry (xorWordCirc ctrl rY hc_y word) hxor_disj
  have hfull_k := hxor.seq (hadd.seq hxor)
  let shift : BitAssignment n → ℕ := fun β ↦ if β ctrl = 1 then m % 2 ^ (b + 1) else 0
  have hshift_cat : ∀ β₁ β₂, (∀ q, q ∉ rCat.image → β₁ q = β₂ q) → shift β₁ = shift β₂ :=
    fun β₁ β₂ heq ↦ by
    simp only [shift, heq ctrl hc_cat]
  let U_sh := shiftAddPermUnitary rCat shift hshift_cat
  have hU_sh_comm_scr :
    U_sh.1 * rScr.basisOutcomeProjector 0 = rScr.basisOutcomeProjector 0 * U_sh.1 :=
    (PreservesOutside.of_shiftAdd rCat shift hshift_cat).comm_reg_projector rScr
      (Finset.disjoint_left.mpr fun q hq hm ↦ by
        rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
        revert hm
        refine Fin.addCases (fun a hm ↦ ?_) (fun j hm ↦ ?_) i
        · revert hm
          refine Fin.addCases (fun _ hm ↦ ?_) (fun j hm ↦ ?_) a
          · exact hcx (by simpa [rScr, QRegister.concat_apply_left] using hm)
          · exact hxy.apply_not_mem_left j (by
              simpa [rScr, QRegister.concat_apply_left, QRegister.concat_apply_right] using hm)
        · exact hxc.apply_not_mem_left j (by simpa [rScr, QRegister.concat_apply_right] using hm)) 0
  have hsim_scr :
    CleanSim v rScr U_sh
    (ctrlAddConstDyn v ctrl rCat cIn rY rCarry hc_y hxy hxc hyc hcx hcy hcc m) := by
    have hfull_exp := hfull_k.expand_anc
      (fun q hm ↦ by
        rw [QRegister.mem_image] at hm; rcases hm with ⟨j, rfl⟩; rw [QRegister.mem_image]
        exact ⟨Fin.natAdd _ j, QRegister.concat_apply_right _ _ h2 j⟩)
      (by
        apply comm_projector_of_ket; intro β
        simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_xorWordCirc, addRegUnitary,
          addRegPerm]
        by_cases hc : β ctrl = 1
        · rw [ite_eq_left hc]
          simp only [permBitsUnitary_mulVec_ket, Equiv.coe_fn_mk, ket_xorWordCirc]
          have hc1 : ∀ val : ℕ, setRegNat (xorLoadFn rY (fun _ ↦ word) β) rCat val ctrl = 1 :=
            fun val ↦ by
            rw [setRegNat_apply_outside _ _ _ _ hc_cat, xorLoadFn_apply_outside _ _ _ _ hc_y, hc]
          rw [ite_eq_left (hc1 _)]
          have hbit : ∀ (val : ℕ) (i : Fin _), xorLoadFn rY (fun _ ↦ word)
              (setRegNat (xorLoadFn rY (fun _ ↦ word) β) rCat val) (rScr i) = β (rScr i) :=
                fun val i ↦ by
            refine Fin.addCases (fun a ↦ ?_) (fun j ↦ ?_) i
            · refine Fin.addCases (fun _ ↦ ?_) (fun j ↦ ?_) a
              · simp only [rScr, QRegister.concat_apply_left, QRegister.singleton_apply]
                rw [xorLoadFn_apply_outside _ _ _ _ hcy, setRegNat_apply_outside _ _ _ _ hcx,
                  xorLoadFn_apply_outside _ _ _ _ hcy]
              · simp only [rScr, QRegister.concat_apply_left, QRegister.concat_apply_right]
                rw [xorLoadFn_apply_reg, setRegNat_apply_outside _ _ _ _ (hxy.apply_not_mem_left j),
                  xorLoadFn_apply_reg, add_assoc, CharTwo.add_self_eq_zero, add_zero]
            · simp only [rScr, QRegister.concat_apply_right]
              rw [xorLoadFn_apply_outside _ _ _ _ (hyc.apply_not_mem_left j),
                setRegNat_apply_outside _ _ _ _ (hxc.apply_not_mem_left j),
                xorLoadFn_apply_outside _ _ _ _ (hyc.apply_not_mem_left j)]
          dsimp only [rScr] at hbit
          rw [ket_reg_projector_zero]; simp only [hbit]
        · rw [ite_eq_right hc]
          simp only [permBitsUnitary_mulVec_ket, Equiv.coe_fn_mk, ket_xorWordCirc]
          have hc0 : ∀ val : ℕ, setRegNat β rCat val ctrl ≠ 1 := fun val ↦ by
            rw [setRegNat_apply_outside _ _ _ _ hc_cat]; exact hc
          rw [ite_eq_right (hc0 _)]
          have hbit : ∀ (val : ℕ) (i : Fin _), setRegNat β rCat val (rScr i) = β (rScr i) :=
            fun val i ↦ by
            refine Fin.addCases (fun a ↦ ?_) (fun j ↦ ?_) i
            · refine Fin.addCases (fun _ ↦ ?_) (fun j ↦ ?_) a
              · simp only [rScr, QRegister.concat_apply_left, QRegister.singleton_apply]
                exact setRegNat_apply_outside _ _ _ _ hcx
              · simp only [rScr, QRegister.concat_apply_left, QRegister.concat_apply_right]
                exact setRegNat_apply_outside _ _ _ _ (hxy.apply_not_mem_left j)
            · simp only [rScr, QRegister.concat_apply_right]
              exact setRegNat_apply_outside _ _ _ _ (hxc.apply_not_mem_left j)
          dsimp only [rScr] at hbit
          rw [ket_reg_projector_zero]; simp only [hbit])
    apply hfull_exp.congr hU_sh_comm_scr
    apply matrix_ext_ket; intro β
    simp only [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_reg_projector_zero]
    by_cases hall : ∀ i, β (rScr i) = 0
    · rw [ite_eq_left hall]
      have hcin0 : β cIn = 0 :=
        by simpa [rScr, QRegister.concat_apply_left] using hall (Fin.castAdd _ (Fin.castAdd _ 0))
      have hry0 : ∀ j : Fin (b + 1), β (rY j) = 0 := fun j ↦ by
        simpa [rScr, QRegister.concat_apply_left, QRegister.concat_apply_right] using
          hall (Fin.castAdd _ (Fin.natAdd 1 j))
      simp only [ket_xorWordCirc, addRegUnitary, addRegPerm, U_sh, shiftAddPermUnitary_mulVec_ket,
        shift]
      by_cases hc : β ctrl = 1
      · rw [ite_eq_left hc, ite_eq_left hc]
        simp only [permBitsUnitary_mulVec_ket, Equiv.coe_fn_mk, ket_xorWordCirc]
        have hcat_eq : regNat rCat (xorLoadFn rY (fun _ ↦ word) β) = regNat rCat β := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits (b + 1)).symm; funext i
          exact xorLoadFn_apply_outside _ _ _ _ (hxy.apply_not_mem_right i)
        have hY_eq : regNat rY (xorLoadFn rY (fun _ ↦ word) β) = m % 2 ^ (b + 1) := by
          apply Nat.eq_of_testBit_eq; intro k
          by_cases hk : k < b + 1
          · let ik : Fin (b + 1) := ⟨k, hk⟩
            have htb := regNat_testBit rY (xorLoadFn rY (fun _ ↦ word) β) ik
            rw [xorLoadFn_apply_reg, hry0 ik, zero_add] at htb
            rw [Nat.testBit_mod_two_pow]
            have : (if m.testBit k then (1 : ZMod 2) else 0) = 1 ↔ m.testBit k = true := by
              cases m.testBit k <;> simp
            simpa [ik, hk, word, this] using htb
          · have h1 : regNat rY (xorLoadFn rY (fun _ ↦ word) β) < 2 ^ k :=
              lt_of_lt_of_le (regNat_lt rY _) (Nat.pow_le_pow_right (by omega) (by omega))
            have h2 : m % 2 ^ (b + 1) < 2 ^ k :=
              lt_of_lt_of_le (Nat.mod_lt m (Nat.two_pow_pos (b +
                1))) (Nat.pow_le_pow_right (by omega) (by omega))
            rw [Nat.testBit_lt_two_pow h1, Nat.testBit_lt_two_pow h2]
        have hc_val : (xorLoadFn rY (fun _ ↦ word) β cIn).val = 0 := by
          rw [xorLoadFn_apply_outside _ _ _ _ hcy, hcin0]; rfl
        have hc1 : ∀ val : ℕ, setRegNat (xorLoadFn rY (fun _ ↦ word) β) rCat val ctrl = 1 :=
          fun val ↦ by
          rw [setRegNat_apply_outside _ _ _ _ hc_cat, xorLoadFn_apply_outside _ _ _ _ hc_y, hc]
        rw [ite_eq_left (hc1 _), hcat_eq, hY_eq, hc_val, add_zero]
        apply congrArg ket; funext q
        by_cases hqm : q ∈ rCat.image
        · rw [QRegister.mem_image] at hqm; rcases hqm with ⟨i, rfl⟩
          rw [xorLoadFn_apply_outside _ _ _ _ (hxy.apply_not_mem_right i),
            setRegNat_apply_reg, setRegNat_apply_reg]
        · by_cases hqy : q ∈ rY.image
          · rw [QRegister.mem_image] at hqy; rcases hqy with ⟨i, rfl⟩
            rw [xorLoadFn_apply_reg, setRegNat_apply_outside _ _ _ _ (hxy.apply_not_mem_left i),
              xorLoadFn_apply_reg, setRegNat_apply_outside _ _ _ _ (hxy.apply_not_mem_left i),
              add_assoc, CharTwo.add_self_eq_zero, add_zero]
          · rw [xorLoadFn_apply_outside _ _ _ _ hqy, setRegNat_apply_outside _ _ _ _ hqm,
              xorLoadFn_apply_outside _ _ _ _ hqy, setRegNat_apply_outside _ _ _ _ hqm]
      · rw [ite_eq_right hc, ite_eq_right hc]
        simp only [permBitsUnitary_mulVec_ket, Equiv.coe_fn_mk, ket_xorWordCirc]
        have hc0 : ∀ val : ℕ, setRegNat β rCat val ctrl ≠ 1 := fun val ↦ by
          rw [setRegNat_apply_outside _ _ _ _ hc_cat]; exact hc
        rw [ite_eq_right (hc0 _)]
        have hY0 : regNat rY β = 0 := by
          apply Nat.eq_of_testBit_eq; intro k
          by_cases hk : k < b + 1
          · have htb := regNat_testBit rY β ⟨k, hk⟩; rw [hry0 ⟨k, hk⟩] at htb; simpa using htb
          · have h1 : regNat rY β < 2 ^ k :=
              lt_of_lt_of_le (regNat_lt rY β) (Nat.pow_le_pow_right (by omega) (by omega))
            simp [Nat.testBit_lt_two_pow h1]
        rw [hY0, hcin0]; simp
    · rw [ite_eq_right hall]; simp
  -- Lift via CatEquiv.addShiftTop (with b_cat = b + 1)!
  have hcat_raw := CatEquiv.addShiftTop (b := b + 1) (b_cat := b + 1) le_rfl rCat shift hshift_cat
  dsimp only at hcat_raw
  have hrTop_eq :
    regDrop (castReg rCat (show b + 1 = (b + 1 - (b + 1)) + (b + 1) by omega)) = rCat := by
    apply congrArg QRegister.mk; apply Function.Embedding.ext; intro i
    change rCat.wires (Fin.cast _ (Fin.natAdd (b + 1 - (b + 1)) i)) = rCat.wires i
    congr 1; apply Fin.ext; simp
  have hUsh_eq : shiftAddPermUnitary
      (regDrop (castReg rCat (show b + 1 = (b + 1 - (b + 1)) + (b + 1) by omega))) shift
      (fun β₁ β₂ heq ↦ hshift_cat β₁ β₂ (by rwa [hrTop_eq] at heq)) = U_sh := by
    apply unitary_ext_ket; intro β
    rw [shiftAddPermUnitary_mulVec_ket, shiftAddPermUnitary_mulVec_ket, hrTop_eq]
  have hdiag_eq : diagPhaseUnitary (fun β ↦
    Complex.exp (2 * π * Complex.I * (shift β : ℂ) / 2 ^ (b + 1)))
      (fun β ↦ by
        have hr : star (Complex.exp (2 * π * Complex.I * (shift β : ℂ) / 2 ^ (b + 1))) =
            Complex.exp (-(2 * π * Complex.I * (shift β : ℂ) / 2 ^ (b + 1))) := by
          rw [Complex.star_def, ← Complex.exp_conj]; congr 1
          simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
        rw [hr, ← Complex.exp_add]; simp) =
      diagPhaseUnitary (fun β ↦
        if β ctrl = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1)) else 1)
      (fun β ↦ by
        split_ifs
        · have hr : star (Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1))) =
              Complex.exp (-(2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1))) := by
            rw [Complex.star_def, ← Complex.exp_conj]; congr 1
            simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
          rw [hr, ← Complex.exp_add]; simp
        · simp) := by
    apply unitary_ext_ket; intro β
    rw [diagPhaseUnitary_mulVec_ket, diagPhaseUnitary_mulVec_ket]
    congr 1; dsimp only [shift]
    by_cases hc : β ctrl = 1
    · rw [ite_eq_left hc, ite_eq_left hc]
      have hmod :
        (m : ℂ) = ((m % 2 ^ (b + 1) : ℕ) : ℂ) + ((m / 2 ^ (b + 1) : ℕ) : ℂ) * (2 : ℂ) ^ (b + 1) :=
        by
        have h := Nat.div_add_mod m (2 ^ (b + 1))
        have h' : m = m % 2 ^ (b + 1) + (m / 2 ^ (b + 1)) * 2 ^ (b + 1) :=
          by rw [mul_comm] at h; omega
        exact_mod_cast h'
      have h2ne : (2 : ℂ) ^ (b + 1) ≠ 0 := pow_ne_zero _ (by norm_num)
      have hexp : 2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1) =
          2 * π * Complex.I * ((m % 2 ^ (b + 1) : ℕ) : ℂ) / 2 ^ (b + 1) +
            ((m / 2 ^ (b + 1) : ℕ) : ℂ) * (2 * π * Complex.I) := by
        rw [hmod]; field_simp [h2ne]
      rw [hexp, Complex.exp_add, Complex.exp_nat_mul_two_pi_mul_I, mul_one]
    · rw [ite_eq_right hc, ite_eq_right hc]; simp
  rw [hUsh_eq, hdiag_eq] at hcat_raw
  have hdiag_comm_scr :
      (diagPhaseUnitary (fun β ↦
        if β ctrl = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1)) else 1)
        (fun β ↦ by
          split_ifs
          · have hr : star (Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1))) =
                Complex.exp (-(2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1))) := by
              rw [Complex.star_def, ← Complex.exp_conj]; congr 1
              simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
            rw [hr, ← Complex.exp_add]; simp
          · simp)).1 * rScr.basisOutcomeProjector 0 =
      rScr.basisOutcomeProjector 0 *
        (diagPhaseUnitary (fun β ↦
          if β ctrl = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1)) else 1)
          (fun β ↦ by
            split_ifs
            · have hr : star (Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1))) =
                  Complex.exp (-(2 * π * Complex.I * (m : ℂ) / 2 ^ (b + 1))) := by
                rw [Complex.star_def, ← Complex.exp_conj]; congr 1
                simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
              rw [hr, ← Complex.exp_add]; simp
            · simp)).1 := by
    apply comm_projector_of_ket; intro β
    rw [diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, ket_reg_projector_zero]
    split_ifs <;> simp
  exact CleanCatSim.of_cleanSim_catEquiv v rScr rCat (rCat.image ∪ rScr.image) hsim_scr hcat_raw
    ((PreservesOutside.of_shiftAdd rCat shift hshift_cat).mono Finset.subset_union_left)
    hdiag_comm_scr

/-- Optimal 1-step Phase-Gradient AA integer angle `m_aa` for `d` valid items in `2 ^ nFlat` slots
on a `bCat`-bit phase-gradient register (`1 ≤ d ≤ 2 ^ nFlat ≤ 2 * d`). -/
noncomputable def aaAngleInt (d nFlat bCat : ℕ) : ℕ :=
  let p0 : ℝ := (d : ℝ) / 2 ^ nFlat
  let phiStar : ℝ := Real.arccos (1 - 1 / (2 * p0))
  Nat.floor (phiStar * 2 ^ bCat / (2 * π) + 1 / 2) % 2 ^ bCat

/-- Exact 1-step AA phase `φ = 2π * aaAngleInt / 2 ^ bCat`. -/
noncomputable def aaPhase (d nFlat bCat : ℕ) : ℝ :=
  2 * π * (aaAngleInt d nFlat bCat : ℝ) / 2 ^ bCat

/-- Exact 1-step AA good-state complex amplitude `c_good` (times `2^(-nFlat/2)` on each `s < d`). -/
noncomputable def aaGoodAmp (d nFlat bCat : ℕ) : ℂ :=
  let p0 : ℂ := ((d : ℝ) / 2 ^ nFlat : ℝ)
  let z : ℂ := Complex.exp (Complex.I * (aaPhase d nFlat bCat : ℂ))
  (2 * z - 1) + p0 * (z - 1) ^ 2

/-- Exact 1-step AA bad-state complex amplitude `c_bad` (times `2^(-nFlat/2)` on each `s ≥ d`). -/
noncomputable def aaBadAmp (d nFlat bCat : ℕ) : ℂ :=
  let p0 : ℂ := ((d : ℝ) / 2 ^ nFlat : ℝ)
  let z : ℂ := Complex.exp (Complex.I * (aaPhase d nFlat bCat : ℂ))
  z + p0 * (z - 1) ^ 2

/-- Exact 1-step AA success probability `p_ok = p0 * ‖c_good‖^2` (depends ONLY on `d, nFlat,
bCat`!). -/
noncomputable def aaSuccessProb (d nFlat bCat : ℕ) : ℝ :=
  ((d : ℝ) / 2 ^ nFlat) * ‖aaGoodAmp d nFlat bCat‖ ^ 2

/-- Fundamental 1-step AA norm bound: `aaSuccessProb d nFlat bCat ≥ 1 - (2π / 2^bCat)^2 > 0`! -/
theorem aaSuccessProb_ge (d nFlat bCat : ℕ) (_hd_pos : 0 < d) (hd_le : d ≤ 2 ^ nFlat)
    (hd_half : 2 ^ nFlat ≤ 2 * d) (hb : 16 ≤ bCat) :
    1 - (2 * π / 2 ^ bCat) ^ 2 ≤ aaSuccessProb d nFlat bCat := by
  let p0 : ℝ := (d : ℝ) / 2 ^ nFlat
  have h2n_pos : (0 : ℝ) < 2 ^ nFlat := by positivity
  have hp0_ge : (1 : ℝ) / 2 ≤ p0 := by
    dsimp only [p0]; rw [div_le_div_iff₀ (by norm_num) h2n_pos]
    have : ((2 ^ nFlat : ℕ) : ℝ) ≤ (2 * d : ℕ) := by exact_mod_cast hd_half
    push_cast at this; linarith
  have hp0_le : p0 ≤ 1 := by
    dsimp only [p0]; rw [div_le_one h2n_pos]; exact_mod_cast hd_le
  let φ := aaPhase d nFlat bCat
  let z : ℂ := Complex.exp (Complex.I * (φ : ℂ))
  have hz_norm : ‖z‖ = 1 := by simp [z]
  have hz_mul_conj : z * (starRingEnd ℂ) z = 1 := by
    rw [Complex.mul_conj, Complex.normSq_eq_norm_sq, hz_norm]; norm_num
  have hz_add_conj : z + (starRingEnd ℂ) z = (2 * Real.cos φ : ℝ) := by
    dsimp only [z]
    rw [mul_comm Complex.I (φ : ℂ), Complex.exp_mul_I, map_add, map_mul,
      Complex.conj_I, ← Complex.ofReal_cos, ← Complex.ofReal_sin, Complex.conj_ofReal,
      Complex.conj_ofReal]
    push_cast; ring
  have hunit : p0 * ‖aaGoodAmp d nFlat bCat‖ ^ 2 + (1 - p0) * ‖aaBadAmp d nFlat bCat‖ ^ 2 = 1 := by
    have hnorm_sq : ∀ w : ℂ, (‖w‖ ^ 2 : ℂ) = w * (starRingEnd ℂ) w := fun w ↦ by
      rw [Complex.mul_conj, Complex.normSq_eq_norm_sq]; push_cast; rfl
    apply Complex.ofReal_injective
    push_cast
    rw [hnorm_sq, hnorm_sq]
    change (p0 : ℂ) * (((2 * z - 1) + (p0 : ℂ) * (z - 1) ^ 2) *
        (starRingEnd ℂ) ((2 * z - 1) + (p0 : ℂ) * (z - 1) ^ 2)) +
      (1 - (p0 : ℂ)) * ((z + (p0 : ℂ) * (z - 1) ^ 2) *
        (starRingEnd ℂ) (z + (p0 : ℂ) * (z - 1) ^ 2)) = 1
    simp only [map_add, map_sub, map_mul, map_pow, map_ofNat, map_one, Complex.conj_ofReal]
    linear_combination
      ((p0 : ℂ) ^ 2 * (z - 1) * ((starRingEnd ℂ) z - 1) + (p0 : ℂ) * (z + (starRingEnd ℂ) z - 1) +
        1) * hz_mul_conj
  have hbad_eq : aaBadAmp d nFlat bCat = z * ((1 - 2 * p0 * (1 - Real.cos φ) : ℝ) : ℂ) := by
    change z + (p0 : ℂ) * (z - 1) ^ 2 = z * ((1 - 2 * p0 * (1 - Real.cos φ) : ℝ) : ℂ)
    have h2cos : (2 : ℂ) * (Real.cos φ : ℂ) = z + (starRingEnd ℂ) z := by
      have h := hz_add_conj.symm
      rw [Complex.ofReal_mul, Complex.ofReal_ofNat] at h
      exact h
    rw [Complex.ofReal_sub, Complex.ofReal_one, Complex.ofReal_mul, Complex.ofReal_mul,
      Complex.ofReal_ofNat, Complex.ofReal_sub, Complex.ofReal_one]
    linear_combination -(p0 : ℂ) * z * h2cos - (p0 : ℂ) * hz_mul_conj
  have hbad_norm : ‖aaBadAmp d nFlat bCat‖ = |1 - 2 * p0 * (1 - Real.cos φ)| := by
    rw [hbad_eq, norm_mul, hz_norm, one_mul, Complex.norm_real, Real.norm_eq_abs]
  let x : ℝ := 1 - 1 / (2 * p0)
  have hx_ge : 0 ≤ x := by
    dsimp only [x]; have : 1 / (2 * p0) ≤ 1 := by rw [div_le_one (by linarith)]; linarith
    linarith
  have hx_le : x ≤ 1 / 2 := by
    dsimp only [x]
    have : (1 : ℝ) / 2 ≤ 1 / (2 * p0) := by
      rw [div_le_div_iff₀ (by norm_num) (by linarith)]; linarith
    linarith
  let φstar : ℝ := Real.arccos x
  have hcos_star : Real.cos φstar = x := Real.cos_arccos (by linarith) (by linarith)
  have hφstar_nonneg : 0 ≤ φstar := Real.arccos_nonneg x
  have hφstar_le_pi : φstar ≤ π := Real.arccos_le_pi x
  have h2b_pos : (0 : ℝ) < 2 ^ bCat := by positivity
  have hpi_pos : (0 : ℝ) < π := Real.pi_pos
  let t : ℝ := φstar * 2 ^ bCat / (2 * π)
  have ht_nonneg : 0 ≤ t := by positivity
  have ht_le : t ≤ 2 ^ bCat / 2 := by
    dsimp only [t]
    rw [div_le_div_iff₀ (by positivity) (by norm_num)]
    nlinarith [hφstar_le_pi]
  have hm_lt : Nat.floor (t + 1 / 2) < 2 ^ bCat := by
    rw [Nat.floor_lt (by linarith)]
    have h2b_ge : (4 : ℝ) ≤ 2 ^ bCat := by
      have : 2 ^ 2 ≤ 2 ^ bCat := Nat.pow_le_pow_right (by omega) (by omega)
      exact_mod_cast this
    push_cast; linarith
  have hm_eq : aaAngleInt d nFlat bCat = Nat.floor (t + 1 / 2) := by
    unfold aaAngleInt
    exact Nat.mod_eq_of_lt hm_lt
  have hdiff_t : |(Nat.floor (t + 1 / 2) : ℝ) - t| ≤ 1 / 2 := by
    have h1 := Nat.floor_le (show 0 ≤ t + 1 / 2 by linarith)
    have h2 := Nat.lt_floor_add_one (t + 1 / 2)
    rw [abs_le]; constructor <;> linarith
  have hdiff_φ : |φ - φstar| ≤ π / 2 ^ bCat := by
    have hφ_eq : φ = (Nat.floor (t + 1 / 2) : ℝ) * (2 * π / 2 ^ bCat) := by
      dsimp only [φ, aaPhase]; rw [hm_eq]; ring
    have hφs_eq : φstar = t * (2 * π / 2 ^ bCat) := by
      dsimp only [t]; field_simp [hpi_pos.ne', h2b_pos.ne']
    rw [hφ_eq, hφs_eq, ← sub_mul, abs_mul, abs_of_pos (by positivity : 0 < 2 * π / 2 ^ bCat)]
    calc |(Nat.floor (t + 1 / 2) : ℝ) - t| * (2 * π / 2 ^ bCat)
        ≤ (1 / 2) * (2 * π / 2 ^ bCat) := by gcongr
      _ = π / 2 ^ bCat := by ring
  have hcos_diff : |Real.cos φ - Real.cos φstar| ≤ |φ - φstar| := by
    rw [Real.cos_sub_cos, abs_mul, abs_mul, abs_neg, abs_two]
    have h1 : |Real.sin ((φ + φstar) / 2)| ≤ 1 := Real.abs_sin_le_one _
    have h2 : |Real.sin ((φ - φstar) / 2)| ≤ |(φ - φstar) / 2| := Real.abs_sin_le_abs
    have h3 : |(φ - φstar) / 2| = |φ - φstar| / 2 := by rw [abs_div, abs_two]
    rw [h3] at h2
    nlinarith [abs_nonneg (Real.sin ((φ + φstar) / 2)), abs_nonneg (Real.sin ((φ - φstar) / 2))]
  have h1m_eq : 1 - 2 * p0 * (1 - Real.cos φ) = 2 * p0 * (Real.cos φ - Real.cos φstar) := by
    rw [hcos_star]; dsimp only [x]; field_simp [show p0 ≠ 0 by linarith]; ring
  have hbad_le : ‖aaBadAmp d nFlat bCat‖ ≤ 2 * π / 2 ^ bCat := by
    rw [hbad_norm, h1m_eq, abs_mul, abs_of_pos (by linarith : 0 < 2 * p0)]
    calc 2 * p0 * |Real.cos φ - Real.cos φstar|
        ≤ 2 * 1 * (π / 2 ^ bCat) := by
          have h1 : |Real.cos φ - Real.cos φstar| ≤ π / 2 ^ bCat := le_trans hcos_diff hdiff_φ
          have h2 : 0 ≤ |Real.cos φ - Real.cos φstar| := abs_nonneg _
          nlinarith
      _ = 2 * π / 2 ^ bCat := by ring
  have hbad_sq : (1 - p0) * ‖aaBadAmp d nFlat bCat‖ ^ 2 ≤ (2 * π / 2 ^ bCat) ^ 2 := by
    have hsq : ‖aaBadAmp d nFlat bCat‖ ^ 2 ≤ (2 * π / 2 ^ bCat) ^ 2 :=
      sq_le_sq' (by
        linarith [norm_nonneg (aaBadAmp d nFlat bCat),
          show (0 : ℝ) < 2 * π / 2 ^ bCat by positivity]) hbad_le
    nlinarith [sq_nonneg ‖aaBadAmp d nFlat bCat‖]
  dsimp only [aaSuccessProb]
  linarith

theorem aaSuccessProb_pos (d nFlat bCat : ℕ) (hd_pos : 0 < d) (hd_le : d ≤ 2 ^ nFlat)
    (hd_half : 2 ^ nFlat ≤ 2 * d) (hb : 16 ≤ bCat) :
    0 < aaSuccessProb d nFlat bCat := by
  have hge := aaSuccessProb_ge d nFlat bCat hd_pos hd_le hd_half hb
  have hpi : π < 4 := Real.pi_lt_four
  have h2b : (65536 : ℝ) ≤ 2 ^ bCat := by
    have : 2 ^ 16 ≤ 2 ^ bCat := Nat.pow_le_pow_right (by omega) hb
    exact_mod_cast this
  have hfrac : 2 * π / 2 ^ bCat < 1 := by
    rw [div_lt_one (by positivity)]; linarith
  have hsq : (2 * π / 2 ^ bCat) ^ 2 < 1 := by
    nlinarith [show (0 : ℝ) ≤ 2 * π / 2 ^ bCat by positivity]
  linarith

end PreparePrimitives

/-! ## Section 3A: Uniform Sizing, Register Slicing, Atomic Embeddings & 1-Step AA `PREPARE` -/

section SizingAndAA

variable {Var : Type} {n : ℕ}

/-- Contiguous sub-register slice `r[off .. off + k)`. -/
def regSlice {m : ℕ} (r : QRegister m n) (off k : ℕ) (hk : off + k ≤ m) : QRegister k n :=
  ⟨⟨fun i ↦ r ⟨off + i.val, by omega⟩, fun i j h ↦ by
    have h1 := congrArg Fin.val (r.wires.injective h); dsimp at h1; exact Fin.ext (by omega)⟩⟩

@[simp]
theorem regSlice_apply {m : ℕ} (r : QRegister m n) (off k : ℕ) (hk : off + k ≤ m) (i : Fin k) :
    regSlice r off k hk i = r ⟨off + i.val, by omega⟩ := rfl

theorem regSlice_image_subset {m : ℕ} (r : QRegister m n) (off k : ℕ) (hk : off + k ≤ m) :
    (regSlice r off k hk).image ⊆ r.image := fun q hm ↦ by
  rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩
  exact ⟨⟨off + i.val, by omega⟩, rfl⟩

theorem regSlice_disjoint {m : ℕ} (r : QRegister m n) (o₁ k₁ o₂ k₂ : ℕ)
    (h1 : o₁ + k₁ ≤ m) (h2 : o₂ + k₂ ≤ m) (hsep : o₁ + k₁ ≤ o₂ ∨ o₂ + k₂ ≤ o₁) :
    (regSlice r o₁ k₁ h1).DisjointWires (regSlice r o₂ k₂ h2) := by
  rw [QRegister.disjoint_iff]; intro i j heq
  have hval := congrArg Fin.val (r.wires.injective heq); dsimp at hval; omega

/-- Single wire `r[idx]`. -/
def wireAt {m : ℕ} (r : QRegister m n) (idx : ℕ) (hi : idx < m) : Wire n := r ⟨idx, hi⟩

theorem wireAt_mem_image {m : ℕ} (r : QRegister m n) (idx : ℕ) (hi : idx < m) :
    wireAt r idx hi ∈ r.image := (QRegister.mem_image _ _).mpr ⟨⟨idx, hi⟩, rfl⟩

theorem wireAt_not_mem_regSlice {m : ℕ} (r : QRegister m n) (idx off k : ℕ)
    (hi : idx < m) (hk : off + k ≤ m) (hsep : idx < off ∨ off + k ≤ idx) :
    wireAt r idx hi ∉ (regSlice r off k hk).image := fun hm ↦ by
  rw [QRegister.mem_image] at hm; rcases hm with ⟨i, h⟩
  have hval := congrArg Fin.val (r.wires.injective h); dsimp at hval; omega

theorem wireAt_ne_wireAt {m : ℕ} (r : QRegister m n) (i j : ℕ) (hi : i < m) (hj : j < m)
    (hne : i ≠ j) : wireAt r i hi ≠ wireAt r j hj := fun h ↦
  hne (congrArg Fin.val (r.wires.injective h))

/-- Push forward a sub-register along a parent register embedding `rParent : QRegister k n`. -/
def regMap {k w : ℕ} (rParent : QRegister k n) (rSub : QRegister w k) : QRegister w n :=
  ⟨rSub.wires.trans rParent.wires⟩

@[simp]
theorem regMap_apply {k w : ℕ} (rParent : QRegister k n) (rSub : QRegister w k) (i : Fin w) :
    regMap rParent rSub i = rParent (rSub i) := rfl

theorem regMap_image_subset {k w : ℕ} (rParent : QRegister k n) (rSub : QRegister w k) :
    (regMap rParent rSub).image ⊆ rParent.image := fun q hm ↦ by
  rw [QRegister.mem_image] at hm ⊢; rcases hm with ⟨i, rfl⟩; exact ⟨rSub i, rfl⟩

theorem regNat_regMap {k w : ℕ} (rParent : QRegister k n) (rSub : QRegister w k)
    (β : BitAssignment n) :
    regNat (regMap rParent rSub) β = regNat rSub (basisBits k (localIdx rParent β)) := by
  unfold regNat localIdx; congr 1; apply congrArg (basisBits w).symm; funext i
  simp [regMap]

/-- Restricting `writeReg β rParent α` to `rParent` recovers `α`. -/
theorem basisBits_localIdx_writeReg {k : ℕ} (rParent : QRegister k n)
    (β : BitAssignment n) (α : BitAssignment k) :
    basisBits k (localIdx rParent (writeReg β rParent α)) = α := by
  unfold localIdx; rw [Equiv.apply_symm_apply]; funext i; exact writeReg_apply_reg β rParent α i

/-- Embedding a single-wire Hadamard gate along `rParent : QRegister k n`. -/
theorem embedUnitary_H {k : ℕ} (rParent : QRegister k n) (w : Wire k) :
    rParent.embedUnitary (Circuit.H w).eval = (Circuit.H (rParent w)).eval := by
  apply unitary_ext_ket; intro β
  rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket, ket_H]
  let α := basisBits k (localIdx rParent β)
  have hαw : α w = β (rParent w) := by simp [α]
  let a0 := (basisBits k).symm (Function.update α w 0)
  let a1 := (basisBits k).symm (Function.update α w 1)
  have hne : a0 ≠ a1 := fun h ↦ by
    have h1 := congrFun ((basisBits k).symm.injective h) w
    simp at h1
  have hentry : ∀ l : Fin (2 ^ k), (Circuit.H w).eval.1 l (localIdx rParent β) =
      if l = a0 then sqrtHalf else if l = a1 then sqrtHalf * bitSign (α w) else 0 := fun l ↦ by
    have hk := congrFun (ket_H w α) l
    rw [show ((Circuit.H w).eval.1 *ᵥ ket α) l = (Circuit.H w).eval.1 l (localIdx rParent β) from by
      simp [α, ket, basisState, Matrix.col_apply]] at hk
    rw [hk]
    simp only [Pi.smul_apply, Pi.add_apply, smul_eq_mul, ket, basisState, Pi.single_apply]
    change sqrtHalf * ((if l = a0 then 1 else 0) + bitSign (α w) * (if l = a1 then 1 else 0)) = _
    by_cases h0 : l = a0
    · have h1 : l ≠ a1 := by rwa [h0]
      rw [ite_eq_left h0, ite_eq_right h1, ite_eq_left h0]; ring
    · by_cases h1 : l = a1
      · rw [ite_eq_right h0, ite_eq_left h1, ite_eq_right h0, ite_eq_left h1]; ring
      · rw [ite_eq_right h0, ite_eq_right h1, ite_eq_right h0, ite_eq_right h1]; ring
  simp_rw [hentry]
  have hsum : (∑ l : Fin (2 ^ k),
      (if l = a0 then sqrtHalf else if l = a1 then sqrtHalf * bitSign (α w) else 0) •
        ket (writeReg β rParent (basisBits k l))) =
      sqrtHalf • ket (writeReg β rParent (basisBits k a0)) +
      (sqrtHalf * bitSign (α w)) • ket (writeReg β rParent (basisBits k a1)) := by
    have hraw := Finset.sum_eq_add a0 a1 hne
      (f := fun l : Fin (2 ^ k) ↦
        (if l = a0 then sqrtHalf else if l = a1 then sqrtHalf * bitSign (α w) else 0) •
          ket (writeReg β rParent (basisBits k l)))
      (s := Finset.univ)
      (fun l _ hl ↦ by simp [hl.1, hl.2])
      (fun h ↦ absurd (Finset.mem_univ a0) h)
      (fun h ↦ absurd (Finset.mem_univ a1) h)
    rw [hraw]; simp [hne.symm]
  rw [hsum, hαw, smul_add, smul_smul]
  have hwr : ∀ b : ZMod 2,
    writeReg β rParent (Function.update α w b) = Function.update β (rParent w) b := fun b ↦ by
    funext q
    by_cases hq : q ∈ rParent.image
    · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      rw [writeReg_apply_reg]
      by_cases hi : i = w
      · subst hi; simp
      · have hne' : rParent i ≠ rParent w := fun h ↦ hi (rParent.wires.injective h)
        rw [Function.update_of_ne hi, Function.update_of_ne hne']; simp [α]
    · have hnot : q ∉ Set.range rParent.wires :=
        fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
      have hne' : q ≠ rParent w := fun h ↦ hnot ⟨w, h.symm⟩
      rw [writeReg_apply_of_not_mem _ _ _ _ hnot, Function.update_of_ne hne']
  simp only [a0, a1, Equiv.apply_symm_apply, hwr]

/-- Embedding parallel Hadamards `regHCirc` along `rParent : QRegister k n`. -/
theorem embedUnitary_regHCirc {k : ℕ} (rParent : QRegister k n) :
    ∀ {w : ℕ} (r : QRegister w k),
      rParent.embedUnitary (regHCirc r).eval = (regHCirc (regMap rParent r)).eval
  | 0, _ => by simp [regHCirc]
  | _ + 1, r => by
      simp only [regHCirc, Circuit.eval_seq, QRegister.embedUnitary_mul, embedUnitary_H]
      have htail : regTail (regMap rParent r) = regMap rParent (regTail r) := rfl
      rw [htail, embedUnitary_regHCirc rParent (regTail r), regMap_apply]

/-- Embedding a single-wire controlled bit-flip involution along `rParent : QRegister k n`. -/
theorem embedUnitary_invol_bitFlip {k : ℕ} (rParent : QRegister k n) (w : Wire k)
    (p : BitAssignment k → Prop) [DecidablePred p]
    (hp : ∀ α b, p (Function.update α w b) ↔ p α)
    (f_k : BitAssignment k → BitAssignment k)
    (hf_k : ∀ α, f_k α = Function.update α w (α w + if p α then 1 else 0))
    (hinvol_k : ∀ α, f_k (f_k α) = α)
    (f_n : BitAssignment n → BitAssignment n)
    (hf_n : ∀ β,
      f_n β = Function.update β (rParent w) (β (rParent w) +
      if p (basisBits k (localIdx rParent β)) then 1 else 0))
    (hinvol_n : ∀ β, f_n (f_n β) = β) :
    rParent.embedUnitary (involUnitary f_k hinvol_k) = involUnitary f_n hinvol_n := by
  apply unitary_ext_ket; intro β
  rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket, involUnitary_mulVec_ket]
  let α := basisBits k (localIdx rParent β)
  let target := (basisBits k).symm (f_k α)
  have hentry : ∀ l : Fin (2 ^ k), (involUnitary f_k hinvol_k).1 l (localIdx rParent β) =
      if l = target then 1 else 0 := fun l ↦ by
    have hk := congrFun (involUnitary_mulVec_ket f_k hinvol_k α) l
    rw [show ((involUnitary f_k hinvol_k).1 *ᵥ ket α) l =
      (involUnitary f_k hinvol_k).1 l (localIdx rParent β) from by
      simp [α, ket, basisState, Matrix.col_apply]] at hk
    rw [hk]; simp [ket, basisState, Pi.single_apply, target]
  simp_rw [hentry]
  rw [Finset.sum_eq_single target]
  · simp only [↓reduceIte, one_smul, target, Equiv.apply_symm_apply, hf_k, hf_n]
    apply congrArg ket; funext q
    by_cases hq : q ∈ rParent.image
    · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      rw [writeReg_apply_reg]
      by_cases hi : i = w
      · subst hi; simp [α]
      · have hne : rParent i ≠ rParent w := fun h ↦ hi (rParent.wires.injective h)
        rw [Function.update_of_ne hi, Function.update_of_ne hne]; simp [α]
    · have hnot : q ∉ Set.range rParent.wires :=
        fun ⟨i, hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
      have hne : q ≠ rParent w := fun h ↦ hnot ⟨w, h.symm⟩
      rw [writeReg_apply_of_not_mem _ _ _ _ hnot, Function.update_of_ne hne]
  · intro l _ hl; simp [hl]
  · simp

/-- Embedding a single-wire diagonal phase unitary along `rParent : QRegister k n`. -/
theorem embedUnitary_diagPhaseBit {k : ℕ} (rParent : QRegister k n) (w : Wire k)
    (z : ℂ) (hz : star z * z = 1) :
    rParent.embedUnitary
      (diagPhaseUnitary (fun α : BitAssignment k ↦ if α w = 1 then z else 1)
        (fun α ↦ by split_ifs <;> first | exact hz | simp)) =
    diagPhaseUnitary (fun β : BitAssignment n ↦ if β (rParent w) = 1 then z else 1)
      (fun β ↦ by split_ifs <;> first | exact hz | simp) := by
  apply unitary_ext_ket; intro β
  rw [QRegister.embedUnitary_val, embedMatrix_mulVec_ket, diagPhaseUnitary_mulVec_ket]
  let a := localIdx rParent β
  let α := basisBits k a
  have hαw : α w = β (rParent w) := by simp [α, a]
  have hentry : ∀ l : Fin (2 ^ k),
      (diagPhaseUnitary (fun α : BitAssignment k ↦ if α w = 1 then z else 1)
        (fun α ↦ by split_ifs <;> first | exact hz | simp)).1 l a =
      if l = a then (if β (rParent w) = 1 then z else 1) else 0 := fun l ↦ by
    have hk := congrFun (diagPhaseUnitary_mulVec_ket
      (fun α : BitAssignment k ↦ if α w = 1 then z else 1)
      (fun α ↦ by split_ifs <;> first | exact hz | simp) α) l
    rw [show ((diagPhaseUnitary (fun α : BitAssignment k ↦ if α w = 1 then z else 1)
        (fun α ↦ by split_ifs <;> first | exact hz | simp)).1 *ᵥ ket α) l =
        (diagPhaseUnitary (fun α : BitAssignment k ↦ if α w = 1 then z else 1)
        (fun α ↦ by split_ifs <;> first | exact hz | simp)).1 l a from by
      simp [α, ket, basisState, Matrix.col_apply]] at hk
    have hs : (basisBits k).symm α = a := by simp [α]
    rw [hk, hαw]
    simp only [Pi.smul_apply, smul_eq_mul, ket, basisState, Pi.single_apply, hs]
    by_cases hl : l = a <;> simp [hl]
  change ∑ l : Fin (2 ^ k), (diagPhaseUnitary (fun α : BitAssignment k ↦ if α w = 1 then z else 1)
      (fun α ↦ by split_ifs <;> first | exact hz | simp)).1 l a •
      ket (writeReg β rParent (basisBits k l)) = _
  simp_rw [hentry]
  rw [Finset.sum_eq_single a]
  · simp only [↓reduceIte]
    congr 1; apply congrArg ket; funext q
    by_cases hq : q ∈ rParent.image
    · rw [QRegister.mem_image] at hq; rcases hq with ⟨i, rfl⟩
      rw [writeReg_apply_reg]; simp [a, localIdx]
    · exact writeReg_apply_of_not_mem β rParent _ q (fun ⟨i,
        hi⟩ ↦ hq ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))
  · intro l _ hl; simp [hl]
  · simp

/-- Uniform sizing parameters (`1,894` qubits Reiher `M=350`, `2,072` qubits Li `M=450`). -/
def thcD (N M : ℕ) : ℕ := N + M * (M + 1) / 2
/-- Bit-width `max 1 (Nat.clog 2 (thcD N M))` of the flat THC index register. -/
def thcNFlat (N M : ℕ) : ℕ := max 1 (Nat.clog 2 (thcD N M))
/-- Bit-width `max 1 (Nat.clog 2 (N + M))` of the spatial-orbital index register. -/
def thcAOrb (N M : ℕ) : ℕ := max 1 (Nat.clog 2 (N + M))
/-- SelectSwap low-address split width for flat QROAM. -/
def thcRFlat (N M : ℕ) : ℕ := min 5 (thcNFlat N M - 1)
/-- High-address bit-width `thcNFlat - thcRFlat` for flat QROAM. -/
def thcDHiFlat (N M : ℕ) : ℕ := thcNFlat N M - thcRFlat N M
/-- Uncomputation SelectSwap log-width for flat QROAM phase fixup. -/
def thcRuFlat (N M : ℕ) : ℕ := min 6 (thcNFlat N M - 1)
/-- High-address bit-width for flat QROAM phase fixup. -/
def thcDHiUFlat (N M : ℕ) : ℕ := thcNFlat N M - (thcRuFlat N M + 1)
/-- Uncomputation SelectSwap log-width for angle QROM phase fixup. -/
def thcRuAng (N M : ℕ) : ℕ := min 4 (thcAOrb N M - 1)
/-- High-address bit-width for angle QROM phase fixup. -/
def thcDHiUAng (N M : ℕ) : ℕ := thcAOrb N M - (thcRuAng N M + 1)
/-- Phase-gradient catalyst bit-width `max beth 16`. -/
def thcBCat (beth : ℕ) : ℕ := max beth 16

/-- Raw block-encoding ancilla qubit count. -/
def thcBlockAncillasRaw (N M aleph : ℕ) : ℕ := thcNFlat N M + 1 + aleph + 3
/-- Output word width of the flat alias-sampling QROAM table. -/
def thcWQroam (N M aleph : ℕ) : ℕ := 4 * thcAOrb N M + aleph + 4
/-- Scratch pool size required during flat QROAM. -/
def thcPoolQroam (N M aleph : ℕ) : ℕ :=
  (2 ^ thcRFlat N M - 1) * thcWQroam N M aleph +
    2 ^ (thcRuFlat N M + 1) + thcDHiFlat N M + 1
/-- Scratch pool size required during SELECT. -/
def thcScrSel (N M beth : ℕ) : ℕ :=
  1 + 1 + (N - 1) * (beth - 1) +
    (2 ^ (thcRuAng N M + 1) + thcAOrb N M + ((beth - 1) + 1))
/-- Shared middle-stage scratch pool size. -/
def thcPoolMid (N M aleph beth : ℕ) : ℕ :=
  max (thcPoolQroam N M aleph) (1 + max (aleph + 1) (thcScrSel N M beth))
/-- Scratch ancilla requirement for 1-step amplitude amplification. -/
def thcNeedAA (N M beth : ℕ) : ℕ :=
  max (2 * thcNFlat N M + 1) (2 * thcBCat beth)
/-- Raw clean scratch ancilla qubit count. -/
def thcScratchAncillasRaw (N M aleph beth : ℕ) : ℕ :=
  max (thcNeedAA N M beth) (thcWQroam N M aleph + thcPoolMid N M aleph beth)
/-- Raw phase-gradient catalyst qubit count. -/
def thcCatalystQubitsRaw (beth : ℕ) : ℕ := thcBCat beth

/-- Exact computable per-step `T`-count upper bound for `thcCandidateProgramRaw`. -/
def thcStepTCostRaw (N M aleph beth : ℕ) : ℕ :=
  let d := thcD N M
  let nFlat := thcNFlat N M
  let aOrb := thcAOrb N M
  let rFlat := thcRFlat N M
  let dHiFlat := thcDHiFlat N M
  let ruFlat := thcRuFlat N M
  let dHiUFlat := thcDHiUFlat N M
  let ruAng := thcRuAng N M
  let dHiUAng := thcDHiUAng N M
  let bCat := thcBCat beth
  let wQ := thcWQroam N M aleph
  let κ := 2 ^ rFlat
  let K_hi := (d + κ - 1) / κ
  let K_pad := K_hi * κ
  let ku := 2 ^ (ruFlat + 1)
  let kuA := 2 ^ (ruAng + 1)
  let prepT := 2 * (12 * nFlat + 8 * (nFlat - 1) + 8 * (bCat - 1))
  let qroamT := 4 * (K_hi - 1 + dHiFlat) + 4 * (κ - 1) * wQ +
    (4 * (ku - 2) + 4 * ((K_pad + ku - 1) / ku - 1 + dHiUFlat)) +
    (4 * (ku - 2) + 4 * ((d + ku - 1) / ku - 1 + dHiUFlat))
  let aliasT := 2 * (4 * aleph) + 2 * (4 * (2 * aOrb + 2))
  let selT := 2 * (8 * aOrb + 16 +
    (8 * N + 4 * (N + M - 1 + aOrb) + 16 * (N - 1) * (beth - 1) +
      (4 * (kuA - 2) + 4 * ((N + M + kuA - 1) / kuA - 1 + dHiUAng)))) + 4
  prepT + qroamT + aliasT + selT

theorem thcNFlat_pos (N M : ℕ) : 1 ≤ thcNFlat N M := le_max_left _ _
theorem thcAOrb_pos (N M : ℕ) : 1 ≤ thcAOrb N M := le_max_left _ _
theorem thcBCat_ge (beth : ℕ) : 16 ≤ thcBCat beth := le_max_right _ _
theorem thcBCat_ge_beth (beth : ℕ) : beth ≤ thcBCat beth := le_max_left _ _

theorem thcD_le_two_pow_nFlat (N M : ℕ) : thcD N M ≤ 2 ^ thcNFlat N M :=
  le_trans (Nat.le_pow_clog (by omega) (thcD N M))
    (Nat.pow_le_pow_right (by omega) (le_max_right 1 _))

theorem two_pow_nFlat_le_two_mul_thcD {N M : ℕ} (hN : 0 < N) :
    2 ^ thcNFlat N M ≤ 2 * thcD N M := by
  have hd_pos : 1 ≤ thcD N M := by unfold thcD; omega
  by_cases hd1 : thcD N M = 1
  · simp [thcNFlat, hd1]
  · have hge2 : 1 < thcD N M := by omega
    have hclog_pos : 1 ≤ Nat.clog 2 (thcD N M) := by
      by_contra h0; push Not at h0
      have hcz : Nat.clog 2 (thcD N M) = 0 := by omega
      have hle := Nat.le_pow_clog (by omega : 1 < 2) (thcD N M)
      rw [hcz, _root_.pow_zero] at hle; omega
    have hn : thcNFlat N M = Nat.clog 2 (thcD N M) := max_eq_right hclog_pos
    rw [hn]
    have hlt : 2 ^ (Nat.clog 2 (thcD N M) - 1) < thcD N M :=
      Nat.pow_pred_clog_lt_self (by omega : 1 < 2) hge2
    have hpow : 2 ^ Nat.clog 2 (thcD N M) = 2 * 2 ^ (Nat.clog 2 (thcD N M) - 1) := by
      conv_lhs => rw [show Nat.clog 2 (thcD N M) = (Nat.clog 2 (thcD N M) - 1) + 1 by omega,
        pow_succ']
    omega

theorem thcOrb_le_two_pow_aOrb (N M : ℕ) : N + M ≤ 2 ^ thcAOrb N M :=
  le_trans (Nat.le_pow_clog (by omega) (N + M))
    (Nat.pow_le_pow_right (by omega) (le_max_right 1 _))

/-- Disjointness-tagged bundle of the `mBlock = (nFlat_m1 + 1) + 1 + aleph + 3` active ancilla
registers. -/
structure PrepRegs (nFlat_m1 aleph k : ℕ) where
  /-- Flat LCU index register. -/
  rIdx : QRegister (nFlat_m1 + 1) k
  /-- Amplitude-amplification validity flag wire. -/
  wOk : Wire k
  /-- Uniform `aleph`-bit alias-sampling coin register. -/
  rCoin : QRegister aleph k
  /-- First spin selector wire `σ`. -/
  wSigma : Wire k
  /-- Second spin selector wire `τ`. -/
  wTau : Wire k
  /-- Branch swap wire selecting `μ/σ` vs `ν/τ`. -/
  wSw : Wire k
  /-- Disjointness partition tag assigning each wire to a distinct register slot. -/
  tag : Wire k → ℕ
  ht_idx : ∀ i, tag (rIdx i) = 0
  ht_ok : tag wOk = 1
  ht_coin : ∀ i, tag (rCoin i) = 2
  ht_sigma : tag wSigma = 3
  ht_tau : tag wTau = 4
  ht_sw : tag wSw = 5

namespace PrepRegs

variable {nFlat_m1 aleph k : ℕ}

/-- Finset of all active wires owned by `PrepRegs`. -/
def wPrep (P : PrepRegs nFlat_m1 aleph k) : Finset (Wire k) :=
  P.rIdx.image ∪ {P.wOk} ∪ P.rCoin.image ∪ {P.wSigma} ∪ {P.wTau} ∪ {P.wSw}

theorem ok_not_mem_idx (P : PrepRegs nFlat_m1 aleph k) : P.wOk ∉ P.rIdx.image :=
  THCSelectRegs.not_mem_of_tag P.tag _ _ P.ht_ok P.ht_idx (by decide)

theorem idx_mem_W (P : PrepRegs nFlat_m1 aleph k) (i : Fin (nFlat_m1 + 1)) :
    P.rIdx i ∈ P.wPrep := by
  simp only [wPrep, Finset.mem_union]
  exact Or.inl (Or.inl (Or.inl (Or.inl (Or.inl ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩)))))

theorem ok_mem_W (P : PrepRegs nFlat_m1 aleph k) : P.wOk ∈ P.wPrep := by
  simp [wPrep]

theorem coin_mem_W (P : PrepRegs nFlat_m1 aleph k) (i : Fin aleph) : P.rCoin i ∈ P.wPrep := by
  simp only [wPrep, Finset.mem_union]
  exact Or.inl (Or.inl (Or.inl (Or.inr ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))))

theorem sigma_mem_W (P : PrepRegs nFlat_m1 aleph k) : P.wSigma ∈ P.wPrep := by
  simp [wPrep]

theorem tau_mem_W (P : PrepRegs nFlat_m1 aleph k) : P.wTau ∈ P.wPrep := by
  simp [wPrep]

theorem sw_mem_W (P : PrepRegs nFlat_m1 aleph k) : P.wSw ∈ P.wPrep := by
  simp [wPrep]

/-- Map `PrepRegs` along any register embedding `rActive : QRegister k n`. -/
noncomputable def map (P : PrepRegs nFlat_m1 aleph k) (rActive : QRegister k n) :
    PrepRegs nFlat_m1 aleph n where
  rIdx := regMap rActive P.rIdx
  wOk := rActive P.wOk
  rCoin := regMap rActive P.rCoin
  wSigma := rActive P.wSigma
  wTau := rActive P.wTau
  wSw := rActive P.wSw
  tag := fun q ↦ if h : ∃ i : Fin k, rActive i = q then P.tag (Classical.choose h) else 6
  ht_idx := fun i ↦ by
    have h : ∃ j : Fin k, rActive j = rActive (P.rIdx i) := ⟨P.rIdx i, rfl⟩
    change (if h' : ∃ j : Fin k,
      rActive j = rActive (P.rIdx i) then P.tag (Classical.choose h') else 6) = 0
    rw [dite_eq_left h, rActive.wires.injective (Classical.choose_spec h), P.ht_idx]
  ht_ok := by
    have h : ∃ j : Fin k, rActive j = rActive P.wOk := ⟨P.wOk, rfl⟩
    rw [dite_eq_left h, rActive.wires.injective (Classical.choose_spec h), P.ht_ok]
  ht_coin := fun i ↦ by
    have h : ∃ j : Fin k, rActive j = rActive (P.rCoin i) := ⟨P.rCoin i, rfl⟩
    change (if h' : ∃ j : Fin k,
      rActive j = rActive (P.rCoin i) then P.tag (Classical.choose h') else 6) = 2
    rw [dite_eq_left h, rActive.wires.injective (Classical.choose_spec h), P.ht_coin]
  ht_sigma := by
    have h : ∃ j : Fin k, rActive j = rActive P.wSigma := ⟨P.wSigma, rfl⟩
    rw [dite_eq_left h, rActive.wires.injective (Classical.choose_spec h), P.ht_sigma]
  ht_tau := by
    have h : ∃ j : Fin k, rActive j = rActive P.wTau := ⟨P.wTau, rfl⟩
    rw [dite_eq_left h, rActive.wires.injective (Classical.choose_spec h), P.ht_tau]
  ht_sw := by
    have h : ∃ j : Fin k, rActive j = rActive P.wSw := ⟨P.wSw, rfl⟩
    rw [dite_eq_left h, rActive.wires.injective (Classical.choose_spec h), P.ht_sw]

theorem map_W_subset (P : PrepRegs nFlat_m1 aleph k) (rActive : QRegister k n) :
    (P.map rActive).wPrep ⊆ rActive.image := fun q hq ↦ by
  simp only [wPrep, map, Finset.mem_union, Finset.mem_singleton] at hq
  rcases hq with (((((h | rfl) | h) | rfl) | rfl) | rfl)
  · exact regMap_image_subset rActive P.rIdx h
  · exact (QRegister.mem_image _ _).mpr ⟨P.wOk, rfl⟩
  · exact regMap_image_subset rActive P.rCoin h
  · exact (QRegister.mem_image _ _).mpr ⟨P.wSigma, rfl⟩
  · exact (QRegister.mem_image _ _).mpr ⟨P.wTau, rfl⟩
  · exact (QRegister.mem_image _ _).mpr ⟨P.wSw, rfl⟩

end PrepRegs

/-- Exact 1-step Phase-Gradient AA + Hadamard unitary on `PrepRegs` (`V_AA`). -/
noncomputable def prepFlatAAUnitary {nFlat_m1 aleph k : ℕ}
    (P : PrepRegs nFlat_m1 aleph k) (d m_aa bCat : ℕ) : Unitary (2 ^ k) :=
  let z : ℂ := Complex.exp (2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat)
  have hz : star z * z = 1 := by
    have hr : star z = Complex.exp (-(2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat)) := by
      dsimp only [z]; rw [Complex.star_def, ← Complex.exp_conj]; congr 1
      simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
    rw [hr, ← Complex.exp_add]; simp
  let H_idx := (regHCirc P.rIdx).eval
  let U_lt := ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx
  let U_ez := eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx
  let D_ok := diagPhaseUnitary (fun β : BitAssignment k ↦ if β P.wOk = 1 then z else 1)
    (fun β ↦ by split_ifs <;> first | exact hz | simp)
  let H_rest :=
    (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval
  H_rest * U_lt * H_idx * (U_ez * D_ok * U_ez) * H_idx * (U_lt * D_ok * U_lt) * H_idx

/-- Exact inverse `V_AA⁻¹` using negated phase angle `mInv = (2^bCat - m_aa % 2^bCat) % 2^bCat`. -/
noncomputable def prepFlatAAInvUnitary {nFlat_m1 aleph k : ℕ}
    (P : PrepRegs nFlat_m1 aleph k) (d m_aa bCat : ℕ) : Unitary (2 ^ k) :=
  let mInv := (2 ^ bCat - m_aa % 2 ^ bCat) % 2 ^ bCat
  let z : ℂ := Complex.exp (2 * π * Complex.I * (mInv : ℂ) / 2 ^ bCat)
  have hz : star z * z = 1 := by
    have hr : star z = Complex.exp (-(2 * π * Complex.I * (mInv : ℂ) / 2 ^ bCat)) := by
      dsimp only [z]; rw [Complex.star_def, ← Complex.exp_conj]; congr 1
      simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
    rw [hr, ← Complex.exp_add]; simp
  let H_idx := (regHCirc P.rIdx).eval
  let U_lt := ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx
  let U_ez := eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx
  let D_ok := diagPhaseUnitary (fun β : BitAssignment k ↦ if β P.wOk = 1 then z else 1)
    (fun β ↦ by split_ifs <;> first | exact hz | simp)
  let H_rest :=
    (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval
  H_idx * (U_lt * D_ok * U_lt) * H_idx * (U_ez * D_ok * U_ez) * H_idx * U_lt * H_rest

theorem circuit_eval_comm_disjoint {k : ℕ} (C₁ C₂ : Circuit k)
    (hdisj : Disjoint C₁.support C₂.support) : C₁.eval * C₂.eval = C₂.eval * C₁.eval := by
  induction C₁ with
  | identity => simp
  | gate g wires =>
      apply Subtype.ext; simp only [Submonoid.coe_mul, Circuit.eval]
      exact (circuit_comm_embedMatrix wires C₂
        (fun q hq hm ↦ Finset.disjoint_left.mp hdisj hm hq) g.eval.1).symm
  | seq A B ihA ihB =>
      simp only [Circuit.support_seq, Finset.disjoint_union_left] at hdisj
      simp only [Circuit.eval_seq]
      calc B.eval * A.eval * C₂.eval = B.eval * (A.eval * C₂.eval) := by simp [mul_assoc]
        _ = B.eval * (C₂.eval * A.eval) := by rw [ihA hdisj.1]
        _ = (B.eval * C₂.eval) * A.eval := by simp [mul_assoc]
        _ = C₂.eval * (B.eval * A.eval) := by rw [ihB hdisj.2]; simp [mul_assoc]

theorem prepFlatAAInvUnitary_eq_inv {nFlat_m1 aleph k : ℕ}
    (P : PrepRegs nFlat_m1 aleph k) (d m_aa bCat : ℕ) :
    prepFlatAAInvUnitary P d m_aa bCat = (prepFlatAAUnitary P d m_aa bCat)⁻¹ := by
  symm; apply inv_eq_of_mul_eq_one_right
  unfold prepFlatAAUnitary prepFlatAAInvUnitary
  dsimp only
  have hH_idx2 : (regHCirc P.rIdx).eval * (regHCirc P.rIdx).eval = 1 := regHCirc_mul_self P.rIdx
  have hU_lt2 : ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx *
      ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx = 1 := by
    apply unitary_ext_ket; intro β
    simp [ltConstUnitary, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, involUnitary_mulVec_ket,
      ltConstFn_invol _ _ _ P.ok_not_mem_idx]
  have hU_ez2 : eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx *
      eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx = 1 := by
    apply unitary_ext_ket; intro β
    simp [eqZeroUnitary, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, involUnitary_mulVec_ket,
      eqZeroFn_invol _ _ P.ok_not_mem_idx]
  have hH_w2 : ∀ w : Wire k, (Circuit.H w).eval * (Circuit.H w).eval = 1 := fun w ↦ by
    have h1 := regHCirc_mul_self (QRegister.singleton w)
    simpa [regHCirc, Circuit.eval_seq] using h1
  have hH_rest2 :
      (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval *
      (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval = 1 :=
        by
    have hc_sg : Disjoint (regHCirc P.rCoin).support (Circuit.H P.wSigma).support :=
      Finset.disjoint_left.mpr fun q hq1 hq2 ↦ by
        simp only [Circuit.H, Circuit.support_single, Finset.mem_singleton] at hq2; subst hq2
        exact THCSelectRegs.not_mem_of_tag P.tag _ _ P.ht_sigma P.ht_coin (by decide)
          (support_regHCirc P.rCoin hq1)
    have hc_ta : Disjoint (regHCirc P.rCoin).support (Circuit.H P.wTau).support :=
      Finset.disjoint_left.mpr fun q hq1 hq2 ↦ by
        simp only [Circuit.H, Circuit.support_single, Finset.mem_singleton] at hq2; subst hq2
        exact THCSelectRegs.not_mem_of_tag P.tag _ _ P.ht_tau P.ht_coin (by decide)
          (support_regHCirc P.rCoin hq1)
    have hc_sw : Disjoint (regHCirc P.rCoin).support (Circuit.H P.wSw).support :=
      Finset.disjoint_left.mpr fun q hq1 hq2 ↦ by
        simp only [Circuit.H, Circuit.support_single, Finset.mem_singleton] at hq2; subst hq2
        exact THCSelectRegs.not_mem_of_tag P.tag _ _ P.ht_sw P.ht_coin (by decide)
          (support_regHCirc P.rCoin hq1)
    have hsg_ta : Disjoint (Circuit.H P.wSigma).support (Circuit.H P.wTau).support := by
      simp [Circuit.H,
        THCSelectRegs.ne_of_tag P.tag _ _ P.ht_sigma P.ht_tau (by decide)]
    have hsg_sw : Disjoint (Circuit.H P.wSigma).support (Circuit.H P.wSw).support := by
      simp [Circuit.H,
        THCSelectRegs.ne_of_tag P.tag _ _ P.ht_sigma P.ht_sw (by decide)]
    have hta_sw : Disjoint (Circuit.H P.wTau).support (Circuit.H P.wSw).support := by
      simp [Circuit.H,
        THCSelectRegs.ne_of_tag P.tag _ _ P.ht_tau P.ht_sw (by decide)]
    have h3 : (Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval *
        (Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval = 1 := by
      simp only [Circuit.eval_seq]
      have h12 :
        (Circuit.H P.wSw).eval * (Circuit.H P.wTau).eval = (Circuit.H P.wTau).eval *
        (Circuit.H P.wSw).eval :=
        (circuit_eval_comm_disjoint _ _ hta_sw).symm
      have h13 :
        (Circuit.H P.wSw).eval * (Circuit.H P.wSigma).eval = (Circuit.H P.wSigma).eval *
        (Circuit.H P.wSw).eval :=
        (circuit_eval_comm_disjoint _ _ hsg_sw).symm
      have h23 :
        (Circuit.H P.wTau).eval * (Circuit.H P.wSigma).eval = (Circuit.H P.wSigma).eval *
        (Circuit.H P.wTau).eval :=
        (circuit_eval_comm_disjoint _ _ hsg_ta).symm
      set A := (Circuit.H P.wSw).eval; set B := (Circuit.H P.wTau).eval;
      set C := (Circuit.H P.wSigma).eval
      calc A * B * C * (A * B * C)
          = A * B * (C * A) * (B * C) := by simp [mul_assoc]
        _ = A * B * (A * C) * (B * C) := by rw [← h13]
        _ = (A * A) * B * C * (B * C) :=
          by rw [mul_assoc A B, ← mul_assoc B A, ← h12]; simp [mul_assoc]
        _ = B * (C * B) * C := by rw [hH_w2 P.wSw, one_mul]; simp [mul_assoc]
        _ = B * (B * C) * C := by rw [← h23]
        _ = (B * B) * (C * C) := by simp [mul_assoc]
        _ = 1 := by rw [hH_w2 P.wTau, hH_w2 P.wSigma, one_mul]
    have hc3 :
      Disjoint (regHCirc P.rCoin).support
      (Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).support := by
      simp only [Circuit.support_seq, Finset.disjoint_union_right]
      exact ⟨hc_sg, hc_ta, hc_sw⟩
    have hc3_comm := circuit_eval_comm_disjoint _ _ hc3
    simp only [Circuit.eval_seq]
    set X := (Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval
    set Y := (regHCirc P.rCoin).eval
    calc X * Y * (X * Y) = X * (Y * X) * Y := by simp [mul_assoc]
      _ = X * (X * Y) * Y := by rw [hc3_comm]
      _ = (X * X) * (Y * Y) := by simp [mul_assoc]
      _ = 1 := by rw [h3, regHCirc_mul_self P.rCoin, one_mul]
  have hD_norm : ∀ (m : ℕ) (β : BitAssignment k),
      star (if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ bCat) else 1) *
      (if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ bCat) else 1) = 1 :=
        fun m β ↦ by
    split_ifs
    · have hr : star (Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ bCat)) =
          Complex.exp (-(2 * π * Complex.I * (m : ℂ) / 2 ^ bCat)) := by
        rw [Complex.star_def, ← Complex.exp_conj]; congr 1
        simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
      rw [hr, ← Complex.exp_add]; simp
    · simp
  have hD_mul :
      diagPhaseUnitary (fun β : BitAssignment k ↦
        if β P.wOk = 1 then Complex.exp (2 * π * Complex.I *
          (m_aa : ℂ) / 2 ^ bCat) else 1) (hD_norm m_aa) *
      diagPhaseUnitary (fun β : BitAssignment k ↦
        if β P.wOk = 1 then Complex.exp (2 * π * Complex.I *
          (((2 ^ bCat - m_aa % 2 ^ bCat) % 2 ^ bCat : ℕ) : ℂ) / 2 ^ bCat) else 1)
        (hD_norm ((2 ^ bCat - m_aa % 2 ^ bCat) % 2 ^ bCat)) = 1 := by
    apply unitary_ext_ket; intro β
    simp only [Submonoid.coe_mul, Submonoid.coe_one, Matrix.one_mulVec, ← Matrix.mulVec_mulVec,
      diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, smul_smul]
    by_cases h1 : β P.wOk = 1
    · rw [ite_eq_left h1, ite_eq_left h1, ← Complex.exp_add]
      have h2pos : 0 < 2 ^ bCat := Nat.two_pow_pos bCat
      have hmod : ∃ q : ℕ, m_aa + (2 ^ bCat - m_aa % 2 ^ bCat) % 2 ^ bCat = q * 2 ^ bCat := by
        by_cases hm0 : m_aa % 2 ^ bCat = 0
        · refine ⟨m_aa / 2 ^ bCat, ?_⟩
          have hdiv := Nat.div_add_mod m_aa (2 ^ bCat)
          rw [hm0] at hdiv
          rw [hm0, Nat.sub_zero, Nat.mod_self, add_zero]
          rw [mul_comm]; omega
        · have hlt : 2 ^ bCat - m_aa % 2 ^ bCat < 2 ^ bCat := by omega
          rw [Nat.mod_eq_of_lt hlt]
          refine ⟨m_aa / 2 ^ bCat + 1, ?_⟩
          have hdiv := Nat.div_add_mod m_aa (2 ^ bCat)
          have hmlt := Nat.mod_lt m_aa h2pos
          rw [Nat.add_mul, one_mul, mul_comm (m_aa / 2 ^ bCat)]; omega
      rcases hmod with ⟨q, hq⟩
      have h2ne : (2 : ℂ) ^ bCat ≠ 0 := pow_ne_zero _ (by norm_num)
      have hsum :
        2 * π * Complex.I * (((2 ^ bCat - m_aa % 2 ^ bCat) % 2 ^ bCat : ℕ) : ℂ) / 2 ^ bCat +
          2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat =
          (q : ℂ) * (2 * π * Complex.I) := by
        have hqC :
          (m_aa : ℂ) + (((2 ^ bCat - m_aa % 2 ^ bCat) % 2 ^ bCat : ℕ) : ℂ) = (q : ℂ) *
          (2 : ℂ) ^ bCat := by
          exact_mod_cast hq
        rw [add_comm, ← add_div, ← mul_add, hqC]; field_simp [h2ne]
      rw [hsum, Complex.exp_nat_mul_two_pi_mul_I, one_smul]
    · rw [ite_eq_right h1, ite_eq_right h1, one_mul, one_smul]
  set Hi := (regHCirc P.rIdx).eval
  set Ul := ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx
  set Ue := eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx
  set Hr := (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval
  set D1 := diagPhaseUnitary (fun β : BitAssignment k ↦
    if β P.wOk = 1 then Complex.exp (2 * π * Complex.I *
      (m_aa : ℂ) / 2 ^ bCat) else 1) (hD_norm m_aa)
  set D2 := diagPhaseUnitary (fun β : BitAssignment k ↦
    if β P.wOk = 1 then Complex.exp (2 * π * Complex.I *
      (((2 ^ bCat - m_aa % 2 ^ bCat) % 2 ^ bCat : ℕ) : ℂ) / 2 ^ bCat) else 1)
    (hD_norm ((2 ^ bCat - m_aa % 2 ^ bCat) % 2 ^ bCat))
  have h1 : Hr * Ul * Hi * (Ue * D1 * Ue) * Hi * (Ul * D1 * Ul) * Hi *
      (Hi * (Ul * D2 * Ul) * Hi * (Ue * D2 * Ue) * Hi * Ul * Hr) = 1 := by
    calc Hr * Ul * Hi * (Ue * D1 * Ue) * Hi * (Ul * D1 * Ul) * Hi *
          (Hi * (Ul * D2 * Ul) * Hi * (Ue * D2 * Ue) * Hi * Ul * Hr)
        = Hr * Ul * Hi * (Ue * D1 * Ue) * Hi * (Ul * D1 * (Ul * ((Hi * Hi) * Ul))) * D2 * Ul * Hi *
          (Ue * D2 * Ue) * Hi * Ul * Hr := by
            simp only [mul_assoc]
      _ = Hr * Ul * Hi * (Ue * D1 * Ue) * Hi * (Ul * (D1 * D2) * Ul) * Hi * (Ue * D2 * Ue) * Hi *
        Ul * Hr := by
            rw [hH_idx2, one_mul, hU_lt2, mul_one]; simp only [mul_assoc]
      _ = Hr * Ul * Hi * (Ue * D1 * (Ue * ((Hi * (Ul * Ul) * Hi) * Ue))) * D2 * Ue * Hi * Ul * Hr :=
        by
            rw [hD_mul, mul_one]; simp only [mul_assoc]
      _ = Hr * Ul * Hi * (Ue * (D1 * D2) * Ue) * Hi * Ul * Hr := by
            rw [hU_lt2, mul_one, hH_idx2, one_mul, hU_ez2, mul_one]; simp only [mul_assoc]
      _ = Hr * (Ul * ((Hi * (Ue * Ue) * Hi) * Ul)) * Hr := by
            rw [hD_mul, mul_one]; simp only [mul_assoc]
      _ = Hr * Hr := by
            rw [hU_ez2, mul_one, hH_idx2, one_mul, hU_lt2, mul_one]
      _ = 1 := hH_rest2
  exact h1

/-- Embedding `prepFlatAAUnitary` along `rActive : QRegister k n` equals `prepFlatAAUnitary` on
`P.map rActive`! -/
theorem embedUnitary_prepFlatAAUnitary {nFlat_m1 aleph k : ℕ}
    (rActive : QRegister k n) (P : PrepRegs nFlat_m1 aleph k) (d m_aa bCat : ℕ) :
    rActive.embedUnitary (prepFlatAAUnitary P d m_aa bCat) =
      prepFlatAAUnitary (P.map rActive) d m_aa bCat := by
  unfold prepFlatAAUnitary
  dsimp only
  simp only [QRegister.embedUnitary_mul, embedUnitary_regHCirc, Circuit.eval_seq, embedUnitary_H]
  have hlt : rActive.embedUnitary (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx) =
      ltConstUnitary (P.map rActive).wOk (P.map rActive).rIdx d (P.map rActive).ok_not_mem_idx := by
    apply embedUnitary_invol_bitFlip rActive P.wOk (fun α ↦ regNat P.rIdx α < d)
    · intro α b
      have h : regNat P.rIdx (Function.update α P.wOk b) = regNat P.rIdx α := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits (nFlat_m1 + 1)).symm; funext i
        exact Function.update_of_ne
          (QRegister.ne_apply_of_not_mem_image P.rIdx P.wOk P.ok_not_mem_idx i).symm b α
      rw [h]
    · intro α; rfl
    · intro β; unfold ltConstFn; rw [← regNat_regMap rActive P.rIdx β]; rfl
  have hez : rActive.embedUnitary (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx) =
      eqZeroUnitary (P.map rActive).rIdx (P.map rActive).wOk (P.map rActive).ok_not_mem_idx := by
    apply embedUnitary_invol_bitFlip rActive P.wOk (fun α ↦ regNat P.rIdx α = 0)
    · intro α b
      have h : regNat P.rIdx (Function.update α P.wOk b) = regNat P.rIdx α := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits (nFlat_m1 + 1)).symm; funext i
        exact Function.update_of_ne
          (QRegister.ne_apply_of_not_mem_image P.rIdx P.wOk P.ok_not_mem_idx i).symm b α
      rw [h]
    · intro α; rfl
    · intro β; unfold eqZeroFn; rw [← regNat_regMap rActive P.rIdx β]; rfl
  have hz : star (Complex.exp (2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat)) *
      Complex.exp (2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat) = 1 := by
    have hr : star (Complex.exp (2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat)) =
        Complex.exp (-(2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat)) := by
      rw [Complex.star_def, ← Complex.exp_conj]; congr 1
      simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
    rw [hr, ← Complex.exp_add]; simp
  have hD : rActive.embedUnitary
      (diagPhaseUnitary (fun α : BitAssignment k ↦
        if α P.wOk = 1 then Complex.exp (2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat) else 1) _) =
      diagPhaseUnitary (fun β : BitAssignment n ↦
        if β (P.map rActive).wOk = 1 then Complex.exp (2 * π * Complex.I *
          (m_aa : ℂ) / 2 ^ bCat) else 1) _ :=
    embedUnitary_diagPhaseBit rActive P.wOk _ hz
  rw [hlt, hez, hD]; rfl

/-- Helper `< d` sub-circuit of `prepFlatAA` / `prepFlatAAInv`. -/
def prepAALt (v : Var) {nFlat_m1 aleph mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n) (rScr : QRegister mScr n)
    (hscr_lt : 2 * (nFlat_m1 + 1) + 1 ≤ mScr) (hP_scr : Disjoint P.wPrep rScr.image) (d : ℕ) :
    DynamicCircuit Var n :=
  ltConstAnyDyn v (wireAt rScr 0 (by omega)) P.wOk P.rIdx
    (regSlice rScr 1 (nFlat_m1 + 1) (by omega)) (regSlice rScr (nFlat_m1 + 2) (nFlat_m1 +
      1) (by omega)) d
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i)
        (regSlice_image_subset rScr 1 (nFlat_m1 + 1) (by omega) ((QRegister.mem_image _ _).mpr ⟨j,
          heq.symm⟩)))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i)
        (regSlice_image_subset rScr (nFlat_m1 + 2) (nFlat_m1 +
          1) (by omega) ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩)))
    (regSlice_disjoint rScr 1 (nFlat_m1 + 1) (nFlat_m1 + 2) (nFlat_m1 +
      1) (by omega) (by omega) (Or.inl (by omega)))
    (fun hm ↦ by
      rw [QRegister.mem_image] at hm
      rcases hm with ⟨i, hi⟩
      exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i)
        (hi ▸ wireAt_mem_image rScr 0 (by omega)))
    (wireAt_not_mem_regSlice rScr 0 1 (nFlat_m1 + 1) (by omega) (by omega) (Or.inl (by omega)))
    (wireAt_not_mem_regSlice rScr 0 (nFlat_m1 + 2) (nFlat_m1 +
      1) (by omega) (by omega) (Or.inl (by omega)))
    P.ok_not_mem_idx
    (fun hm ↦
      Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr 1 (nFlat_m1 +
      1) (by omega) hm))
    (fun hm ↦
      Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr (nFlat_m1 +
      2) (nFlat_m1 + 1) (by omega) hm))
    (fun heq ↦ Finset.disjoint_left.mp hP_scr P.ok_mem_W (heq ▸ wireAt_mem_image rScr 0 (by omega)))

/-- Helper `== 0` sub-circuit of `prepFlatAA` / `prepFlatAAInv`. -/
def prepAAEz (v : Var) {nFlat_m1 aleph mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n) (rScr : QRegister mScr n)
    (hscr_lt : 2 * (nFlat_m1 + 1) + 1 ≤ mScr) (hP_scr : Disjoint P.wPrep rScr.image) :
    DynamicCircuit Var n :=
  eqZeroDyn v P.rIdx P.wOk (regSlice rScr 0 nFlat_m1 (by omega)) P.ok_not_mem_idx
    (fun hm ↦
      Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr 0 nFlat_m1
      (by omega) hm))
    (by
      rw [QRegister.disjoint_iff]
      intro i j heq
      exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i)
        (regSlice_image_subset rScr 0 nFlat_m1 (by omega) ((QRegister.mem_image _ _).mpr ⟨j,
          heq.symm⟩)))

/-- Helper catalytic phase sub-circuit of `prepFlatAA` / `prepFlatAAInv`. -/
def prepAAAdd (v : Var) {nFlat_m1 aleph bCat_m1 mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n) (rScr : QRegister mScr n) (rCat : QRegister (bCat_m1 + 1) n)
    (hscr_add : 2 * (bCat_m1 + 1) ≤ mScr) (hP_scr : Disjoint P.wPrep rScr.image)
    (hsc : rScr.DisjointWires rCat) (m : ℕ) : DynamicCircuit Var n :=
  ctrlAddConstDyn v P.wOk rCat (wireAt rScr 0 (by omega))
    (regSlice rScr 1 (bCat_m1 + 1) (by omega)) (regSlice rScr (bCat_m1 + 2) bCat_m1 (by omega))
    (fun hm ↦
      Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr 1 (bCat_m1 +
      1) (by omega) hm))
    (by rw [QRegister.disjoint_iff]; intro i j heq; exact hsc.ne ⟨1 + j.val, by omega⟩ i heq.symm)
    (by
      rw [QRegister.disjoint_iff]; intro i j heq
      exact hsc.ne ⟨bCat_m1 + 2 + j.val,
        by omega⟩ i heq.symm)
    (regSlice_disjoint rScr 1 (bCat_m1 + 1) (bCat_m1 +
      2) bCat_m1 (by omega) (by omega) (Or.inl (by omega)))
    (fun hm ↦ by
      rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩; exact hsc.ne ⟨0, by omega⟩ i hi.symm)
    (wireAt_not_mem_regSlice rScr 0 1 (bCat_m1 + 1) (by omega) (by omega) (Or.inl (by omega)))
    (wireAt_not_mem_regSlice rScr 0 (bCat_m1 + 2) bCat_m1 (by omega) (by omega) (Or.inl (by omega)))
    m

/-- `0`-`TOFF` dynamic circuit implementing `prepFlatAAUnitary P d m_aa (bCat_m1 + 1)`. -/
def prepFlatAA (v : Var) {nFlat_m1 aleph bCat_m1 mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n)
    (rScr : QRegister mScr n) (rCat : QRegister (bCat_m1 + 1) n)
    (hscr_lt : 2 * (nFlat_m1 + 1) + 1 ≤ mScr) (hscr_add : 2 * (bCat_m1 + 1) ≤ mScr)
    (hP_scr : Disjoint P.wPrep rScr.image) (_hP_cat : Disjoint P.wPrep rCat.image)
    (hsc : rScr.DisjointWires rCat) (d m_aa : ℕ) : DynamicCircuit Var n :=
  let hlt := prepAALt v P rScr hscr_lt hP_scr d
  let hez := prepAAEz v P rScr hscr_lt hP_scr
  let hadd := prepAAAdd v P rScr rCat hscr_add hP_scr hsc m_aa
  let cH_idx : DynamicCircuit Var n := .circuit (regHCirc P.rIdx)
  let cH_rest : DynamicCircuit Var n :=
    .circuit (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw)
  .seq cH_idx (.seq (.seq hlt (.seq hadd hlt))
    (.seq cH_idx (.seq (.seq hez (.seq hadd hez))
      (.seq cH_idx (.seq hlt cH_rest)))))

/-- `0`-`TOFF` dynamic circuit implementing `prepFlatAAInvUnitary P d m_aa (bCat_m1 + 1)`. -/
def prepFlatAAInv (v : Var) {nFlat_m1 aleph bCat_m1 mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n)
    (rScr : QRegister mScr n) (rCat : QRegister (bCat_m1 + 1) n)
    (hscr_lt : 2 * (nFlat_m1 + 1) + 1 ≤ mScr) (hscr_add : 2 * (bCat_m1 + 1) ≤ mScr)
    (hP_scr : Disjoint P.wPrep rScr.image) (_hP_cat : Disjoint P.wPrep rCat.image)
    (hsc : rScr.DisjointWires rCat) (d m_aa : ℕ) : DynamicCircuit Var n :=
  let mInv := (2 ^ (bCat_m1 + 1) - m_aa % 2 ^ (bCat_m1 + 1)) % 2 ^ (bCat_m1 + 1)
  let hlt := prepAALt v P rScr hscr_lt hP_scr d
  let hez := prepAAEz v P rScr hscr_lt hP_scr
  let hadd := prepAAAdd v P rScr rCat hscr_add hP_scr hsc mInv
  let cH_idx : DynamicCircuit Var n := .circuit (regHCirc P.rIdx)
  let cH_rest : DynamicCircuit Var n :=
    .circuit (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw)
  .seq cH_rest (.seq hlt (.seq cH_idx
    (.seq (.seq hez (.seq hadd hez))
      (.seq cH_idx (.seq (.seq hlt (.seq hadd hlt)) cH_idx)))))

theorem count_prepFlatAA_t_le (v : Var) {nFlat_m1 aleph bCat_m1 mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n) (rScr : QRegister mScr n) (rCat : QRegister (bCat_m1 + 1) n)
    (h1 h2 h3 h4 h5) (d m_aa : ℕ) :
    (prepFlatAA v P rScr rCat h1 h2 h3 h4 h5 d m_aa).count PrimitiveGate.T ≤
      12 * (nFlat_m1 + 1) + 8 * nFlat_m1 + 8 * bCat_m1 := by
  have hlt : (prepAALt v P rScr h1 h3 d).count PrimitiveGate.T ≤ 4 * (nFlat_m1 + 1) :=
    count_ltConstAnyDyn_t_le v _ P.wOk P.rIdx _ _ d
  have hez : (prepAAEz v P rScr h1 h3).count PrimitiveGate.T = 4 * nFlat_m1 :=
    count_eqZeroDyn_t v P.rIdx P.wOk _ _ _ _
  have hadd : (prepAAAdd v P rScr rCat h2 h3 h5 m_aa).count PrimitiveGate.T = 4 * bCat_m1 :=
    count_ctrlAddConstDyn_t v P.wOk rCat _ _ _ _ _ _ _ _ _ _ m_aa
  have hH_rest :
    (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).count
    PrimitiveGate.T = 0 := by
    simp [count_regHCirc_t, Circuit.count]
  unfold prepFlatAA
  simp only [DynamicCircuit.count, count_regHCirc_t, hez, hadd, hH_rest, add_zero, zero_add]
  omega

theorem count_prepFlatAA_toff (v : Var) {nFlat_m1 aleph bCat_m1 mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n) (rScr : QRegister mScr n) (rCat : QRegister (bCat_m1 + 1) n)
    (h1 h2 h3 h4 h5) (d m_aa : ℕ) :
    (prepFlatAA v P rScr rCat h1 h2 h3 h4 h5 d m_aa).count PrimitiveGate.TOFF = 0 := by
  unfold prepFlatAA prepAALt prepAAEz prepAAAdd
  simp [count_ltConstAnyDyn_toff, count_eqZeroDyn_toff, count_ctrlAddConstDyn_toff,
    count_regHCirc_toff, Circuit.H, Circuit.single, Circuit.count_gate]

theorem count_prepFlatAAInv_t_le (v : Var) {nFlat_m1 aleph bCat_m1 mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n) (rScr : QRegister mScr n) (rCat : QRegister (bCat_m1 + 1) n)
    (h1 h2 h3 h4 h5) (d m_aa : ℕ) :
    (prepFlatAAInv v P rScr rCat h1 h2 h3 h4 h5 d m_aa).count PrimitiveGate.T ≤
      12 * (nFlat_m1 + 1) + 8 * nFlat_m1 + 8 * bCat_m1 := by
  have hlt : (prepAALt v P rScr h1 h3 d).count PrimitiveGate.T ≤ 4 * (nFlat_m1 + 1) :=
    count_ltConstAnyDyn_t_le v _ P.wOk P.rIdx _ _ d
  have hez : (prepAAEz v P rScr h1 h3).count PrimitiveGate.T = 4 * nFlat_m1 :=
    count_eqZeroDyn_t v P.rIdx P.wOk _ _ _ _
  have hadd : (prepAAAdd v P rScr rCat h2 h3 h5
      ((2 ^ (bCat_m1 + 1) - m_aa % 2 ^ (bCat_m1 + 1)) % 2 ^ (bCat_m1 + 1))).count PrimitiveGate.T =
      4 * bCat_m1 :=
    count_ctrlAddConstDyn_t v P.wOk rCat _ _ _ _ _ _ _ _ _ _ _
  have hH_rest :
    (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).count
    PrimitiveGate.T = 0 := by
    simp [count_regHCirc_t, Circuit.count]
  unfold prepFlatAAInv
  simp only [DynamicCircuit.count, count_regHCirc_t, hez, hadd, hH_rest, add_zero, zero_add]
  omega

theorem count_prepFlatAAInv_toff (v : Var) {nFlat_m1 aleph bCat_m1 mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n) (rScr : QRegister mScr n) (rCat : QRegister (bCat_m1 + 1) n)
    (h1 h2 h3 h4 h5) (d m_aa : ℕ) :
    (prepFlatAAInv v P rScr rCat h1 h2 h3 h4 h5 d m_aa).count PrimitiveGate.TOFF = 0 := by
  unfold prepFlatAAInv prepAALt prepAAEz prepAAAdd
  simp [count_ltConstAnyDyn_toff, count_eqZeroDyn_toff, count_ctrlAddConstDyn_toff,
    count_regHCirc_toff, Circuit.H, Circuit.single, Circuit.count_gate]

/-- Helper: `PreservesOutside {out}` for single-wire bit-flip involutions. -/
theorem preservesOutside_invol_bitFlip (out : Wire n)
    (f : BitAssignment n → BitAssignment n) (hf : ∀ β, f (f β) = β)
    (hother : ∀ β q, q ≠ out → f β q = β q) :
    PreservesOutside {out} (involUnitary f hf) := fun q hq o ↦ by
  have hne : q ≠ out := fun h ↦ hq (Finset.mem_singleton.mpr h)
  apply matrix_ext_ket; intro β
  simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, involUnitary_mulVec_ket,
    hother β q hne]
  split_ifs <;> simp [involUnitary_mulVec_ket]

/-- Helper: `CleanCatSim` for the 4 building blocks of `prepFlatAA` / `prepFlatAAInv`. -/
theorem cleanCatSim_prepFlatAA_and_inv [DecidableEq Var] (v : Var) {nFlat_m1 aleph bCat_m1 mScr : ℕ}
    (P : PrepRegs nFlat_m1 aleph n) (rScr : QRegister mScr n) (rCat : QRegister (bCat_m1 + 1) n)
    (hscr_lt : 2 * (nFlat_m1 + 1) + 1 ≤ mScr) (hscr_add : 2 * (bCat_m1 + 1) ≤ mScr)
    (hP_scr : Disjoint P.wPrep rScr.image) (hP_cat : Disjoint P.wPrep rCat.image)
    (hsc : rScr.DisjointWires rCat) (d m_aa : ℕ) :
    CleanCatSim v rScr rCat (P.wPrep ∪ rCat.image ∪ rScr.image)
      (prepFlatAAUnitary P d m_aa (bCat_m1 + 1))
      (prepFlatAA v P rScr rCat hscr_lt hscr_add hP_scr hP_cat hsc d m_aa) ∧
    CleanCatSim v rScr rCat (P.wPrep ∪ rCat.image ∪ rScr.image)
      (prepFlatAAInvUnitary P d m_aa (bCat_m1 + 1))
      (prepFlatAAInv v P rScr rCat hscr_lt hscr_add hP_scr hP_cat hsc d m_aa) := by
  let W_all := P.wPrep ∪ rCat.image ∪ rScr.image
  have hH_idx : CleanCatSim v rScr rCat W_all (regHCirc P.rIdx).eval (.circuit (regHCirc P.rIdx)) :=
    CleanCatSim.of_circuit_disjoint v rScr rCat W_all (regHCirc P.rIdx)
      (Finset.disjoint_left.mpr fun q hq hm ↦ by
        have h1 := support_regHCirc P.rIdx hq
        rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, rfl⟩
        exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i) hm)
      (fun q hq hm ↦ by
        have h1 := support_regHCirc P.rIdx hq
        rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, rfl⟩
        exact Finset.disjoint_left.mp hP_cat (P.idx_mem_W i) hm)
      (fun q hq ↦ by
        have h1 := support_regHCirc P.rIdx hq
        rw [QRegister.mem_image] at h1; rcases h1 with ⟨i, rfl⟩
        exact Finset.mem_union_left _ (Finset.mem_union_left _ (P.idx_mem_W i)))
  have hH_rest : CleanCatSim v rScr rCat W_all
      (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval
      (.circuit
        (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw)) := by
    have hsubW :
      (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).support ⊆
      P.wPrep :=
      fun q hq ↦ by
        simp only [Circuit.support_seq, Circuit.H, Circuit.support_single, Finset.mem_union,
          Finset.mem_singleton] at hq
        rcases hq with h1 | (rfl | (rfl | rfl))
        · have hc := support_regHCirc P.rCoin h1
          rw [QRegister.mem_image] at hc; rcases hc with ⟨i, rfl⟩; exact P.coin_mem_W i
        · exact P.sigma_mem_W
        · exact P.tau_mem_W
        · exact P.sw_mem_W
    exact CleanCatSim.of_circuit_disjoint v rScr rCat W_all _
      (Finset.disjoint_left.mpr fun q hq hm ↦ Finset.disjoint_left.mp hP_scr (hsubW hq) hm)
      (fun q hq hm ↦ Finset.disjoint_left.mp hP_cat (hsubW hq) hm)
      (fun q hq ↦ Finset.mem_union_left _ (Finset.mem_union_left _ (hsubW hq)))
  have hlt_cc : CleanCatSim v rScr rCat W_all (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx)
      (prepAALt v P rScr hscr_lt hP_scr d) := by
    unfold prepAALt
    have hsim := cleanSim_ltConstAnyDyn v (wireAt rScr 0 (by omega)) P.wOk P.rIdx
      (regSlice rScr 1 (nFlat_m1 + 1) (by omega)) (regSlice rScr (nFlat_m1 + 2) (nFlat_m1 +
        1) (by omega))
      d
      (by
        rw [QRegister.disjoint_iff]
        intro i j heq
        exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i)
          (regSlice_image_subset rScr 1 (nFlat_m1 +
            1) (by omega) ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩)))
      (by
        rw [QRegister.disjoint_iff]
        intro i j heq
        exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i)
          (regSlice_image_subset rScr (nFlat_m1 + 2) (nFlat_m1 +
            1) (by omega) ((QRegister.mem_image _ _).mpr ⟨j, heq.symm⟩)))
      (regSlice_disjoint rScr 1 (nFlat_m1 + 1) (nFlat_m1 + 2) (nFlat_m1 +
        1) (by omega) (by omega) (Or.inl (by omega)))
      (fun hm ↦ by
        rw [QRegister.mem_image] at hm
        rcases hm with ⟨i, hi⟩
        exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i)
          (hi ▸ wireAt_mem_image rScr 0 (by omega)))
      (wireAt_not_mem_regSlice rScr 0 1 (nFlat_m1 + 1) (by omega) (by omega) (Or.inl (by omega)))
      (wireAt_not_mem_regSlice rScr 0 (nFlat_m1 + 2) (nFlat_m1 +
        1) (by omega) (by omega) (Or.inl (by omega)))
      P.ok_not_mem_idx
      (fun hm ↦
        Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr 1 (nFlat_m1 +
        1) (by omega) hm))
      (fun hm ↦
        Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr (nFlat_m1 +
        2) (nFlat_m1 + 1) (by omega) hm))
      (fun heq ↦
        Finset.disjoint_left.mp hP_scr P.ok_mem_W (heq ▸ wireAt_mem_image rScr 0 (by omega)))
    have hpres : PreservesOutside {P.wOk} (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx) :=
      preservesOutside_invol_bitFlip P.wOk _ _ (fun β q hq ↦ Function.update_of_ne hq _ _)
    have hcat : CatEquiv rCat (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx)
        (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx) :=
      CatEquiv.of_invol_disjoint rCat _ _
        (fun β i ↦ Function.update_of_ne
          (fun h ↦ Finset.disjoint_left.mp hP_cat P.ok_mem_W ((QRegister.mem_image _ _).mpr ⟨i,
            h⟩)) _ _)
        (fun β bits ↦ by
          have hidx_eq : regNat P.rIdx (writeReg β rCat bits) = regNat P.rIdx β := by
            unfold regNat localIdx; congr 1; apply congrArg (basisBits (nFlat_m1 + 1)).symm;
            funext i
            exact writeReg_apply_of_not_mem β rCat bits (P.rIdx i)
              (fun ⟨j,
                hj⟩ ↦ Finset.disjoint_left.mp hP_cat (P.idx_mem_W i) ((QRegister.mem_image _ _).mpr
                ⟨j, hj⟩))
          have hok_not : P.wOk ∉ Set.range rCat.wires :=
            fun ⟨j,
              hj⟩ ↦ Finset.disjoint_left.mp hP_cat P.ok_mem_W ((QRegister.mem_image _ _).mpr ⟨j,
              hj⟩)
          funext q; unfold ltConstFn
          by_cases hq : q = P.wOk
          · subst hq
            rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _ hok_not,
              writeReg_apply_of_not_mem _ _ _ _ hok_not, Function.update_self, hidx_eq]
          · rw [Function.update_of_ne hq]
            by_cases hm : q ∈ rCat.image
            · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
              rw [writeReg_apply_reg, writeReg_apply_reg]
            · have hnot : q ∉ Set.range rCat.wires :=
                fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
              rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot,
                Function.update_of_ne hq])
    have hcomm_big :
      (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx).1 * rScr.basisOutcomeProjector 0 =
        rScr.basisOutcomeProjector 0 * (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx).1 :=
      hpres.comm_reg_projector rScr (Finset.disjoint_singleton_right.mpr
        (fun hm ↦ Finset.disjoint_left.mp hP_scr P.ok_mem_W hm)) 0
    have hcc0 := CleanCatSim.of_cleanSim_catEquiv v _ rCat {P.wOk} hsim hcat hpres
      (hpres.comm_reg_projector _ (Finset.disjoint_singleton_right.mpr fun hm ↦ by
        rw [QRegister.mem_image] at hm; rcases hm with ⟨idx, hi⟩
        revert hi; refine Fin.addCases (fun i hi ↦ ?_) (fun jc hi ↦ ?_) idx
        · exact Finset.disjoint_left.mp hP_scr P.ok_mem_W
            (regSlice_image_subset rScr 1 (nFlat_m1 +
              1) (by omega) ((QRegister.mem_image _ _).mpr ⟨i,
              by simpa [QRegister.concat_apply_left] using hi⟩))
        · revert hi; refine Fin.addCases (fun _ hi ↦ ?_) (fun j hi ↦ ?_) jc
          · have hi' : wireAt rScr 0 (by omega) = P.wOk := by
              simpa only [QRegister.concat_apply_right, QRegister.concat_apply_left,
                QRegister.singleton_apply] using hi
            exact Finset.disjoint_left.mp hP_scr P.ok_mem_W (hi' ▸ wireAt_mem_image rScr 0
              (by omega))
          · exact Finset.disjoint_left.mp hP_scr P.ok_mem_W
              (regSlice_image_subset rScr (nFlat_m1 + 2) (nFlat_m1 +
                1) (by omega) ((QRegister.mem_image _ _).mpr ⟨j,
                by simpa [QRegister.concat_apply_right] using hi⟩))) 0)
    exact (hcc0.expand_scr (fun q hm ↦ by
        rw [QRegister.mem_image] at hm; rcases hm with ⟨idx, rfl⟩
        refine Fin.addCases (fun i ↦ ?_) (fun jc ↦ ?_) idx
        · exact regSlice_image_subset rScr 1 (nFlat_m1 + 1) (by omega)
            ((QRegister.mem_image _ _).mpr ⟨i, by simp [QRegister.concat_apply_left]⟩)
        · refine Fin.addCases (fun _ ↦ ?_) (fun j ↦ ?_) jc
          · simpa [QRegister.concat_apply_right,
              QRegister.concat_apply_left] using wireAt_mem_image rScr 0 (by omega)
          · exact regSlice_image_subset rScr (nFlat_m1 + 2) (nFlat_m1 + 1) (by omega)
              ((QRegister.mem_image _ _).mpr ⟨j, by simp [QRegister.concat_apply_right]⟩))
      (fun q hq _ hm ↦ by
        rw [Finset.mem_singleton] at hm; subst hm;
        exact Finset.disjoint_left.mp hP_scr P.ok_mem_W hq)
      hcomm_big).mono (Finset.singleton_subset_iff.mpr
        (Finset.mem_union_left _ (Finset.mem_union_left _ P.ok_mem_W)))
  have hez_cc : CleanCatSim v rScr rCat W_all (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx)
      (prepAAEz v P rScr hscr_lt hP_scr) := by
    unfold prepAAEz
    have hsim :=
      cleanSim_eqZeroDyn v P.rIdx P.wOk (regSlice rScr 0 nFlat_m1 (by omega)) P.ok_not_mem_idx
      (fun hm ↦
        Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr 0 nFlat_m1
        (by omega) hm))
      (by
        rw [QRegister.disjoint_iff]
        intro i j heq
        exact Finset.disjoint_left.mp hP_scr (P.idx_mem_W i)
          (regSlice_image_subset rScr 0 nFlat_m1 (by omega) ((QRegister.mem_image _ _).mpr ⟨j,
            heq.symm⟩)))
    have hpres : PreservesOutside {P.wOk} (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx) :=
      preservesOutside_invol_bitFlip P.wOk _ _ (fun β q hq ↦ Function.update_of_ne hq _ _)
    have hcat : CatEquiv rCat (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx)
        (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx) :=
      CatEquiv.of_invol_disjoint rCat _ _
        (fun β i ↦ Function.update_of_ne
          (fun h ↦ Finset.disjoint_left.mp hP_cat P.ok_mem_W ((QRegister.mem_image _ _).mpr ⟨i,
            h⟩)) _ _)
        (fun β bits ↦ by
          have hidx_eq : regNat P.rIdx (writeReg β rCat bits) = regNat P.rIdx β := by
            unfold regNat localIdx; congr 1; apply congrArg (basisBits (nFlat_m1 + 1)).symm;
            funext i
            exact writeReg_apply_of_not_mem β rCat bits (P.rIdx i)
              (fun ⟨j,
                hj⟩ ↦ Finset.disjoint_left.mp hP_cat (P.idx_mem_W i) ((QRegister.mem_image _ _).mpr
                ⟨j, hj⟩))
          have hok_not : P.wOk ∉ Set.range rCat.wires :=
            fun ⟨j,
              hj⟩ ↦ Finset.disjoint_left.mp hP_cat P.ok_mem_W ((QRegister.mem_image _ _).mpr ⟨j,
              hj⟩)
          funext q; unfold eqZeroFn
          by_cases hq : q = P.wOk
          · subst hq
            rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _ hok_not,
              writeReg_apply_of_not_mem _ _ _ _ hok_not, Function.update_self, hidx_eq]
          · rw [Function.update_of_ne hq]
            by_cases hm : q ∈ rCat.image
            · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
              rw [writeReg_apply_reg, writeReg_apply_reg]
            · have hnot : q ∉ Set.range rCat.wires :=
                fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
              rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot,
                Function.update_of_ne hq])
    have hcomm_big :
      (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx).1 * rScr.basisOutcomeProjector 0 =
        rScr.basisOutcomeProjector 0 * (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx).1 :=
      hpres.comm_reg_projector rScr (Finset.disjoint_singleton_right.mpr
        (fun hm ↦ Finset.disjoint_left.mp hP_scr P.ok_mem_W hm)) 0
    have hcc0 := CleanCatSim.of_cleanSim_catEquiv v _ rCat {P.wOk} hsim hcat hpres
      (hpres.comm_reg_projector _ (Finset.disjoint_singleton_right.mpr fun hm ↦
        Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr 0 nFlat_m1
          (by omega) hm)) 0)
    exact (hcc0.expand_scr (regSlice_image_subset rScr 0 nFlat_m1 (by omega))
      (fun q hq _ hm ↦ by
        rw [Finset.mem_singleton] at hm; subst hm;
        exact Finset.disjoint_left.mp hP_scr P.ok_mem_W hq)
      hcomm_big).mono (Finset.singleton_subset_iff.mpr
        (Finset.mem_union_left _ (Finset.mem_union_left _ P.ok_mem_W)))
  have hadd_cc : ∀ (m : ℕ), CleanCatSim v rScr rCat W_all
      (diagPhaseUnitary (fun β : BitAssignment n ↦
        if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (bCat_m1 + 1)) else 1)
        (fun β ↦ by
          split_ifs
          · have hr : star (Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (bCat_m1 + 1))) =
                Complex.exp (-(2 * π * Complex.I * (m : ℂ) / 2 ^ (bCat_m1 + 1))) := by
              rw [Complex.star_def, ← Complex.exp_conj]; congr 1
              simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
            rw [hr, ← Complex.exp_add]; simp
          · simp))
      (prepAAAdd v P rScr rCat hscr_add hP_scr hsc m) := fun m ↦ by
    unfold prepAAAdd
    have h0 := cleanCatSim_ctrlAddConstDyn v P.wOk rCat (wireAt rScr 0 (by omega))
      (regSlice rScr 1 (bCat_m1 + 1) (by omega)) (regSlice rScr (bCat_m1 + 2) bCat_m1 (by omega))
      (fun hm ↦ Finset.disjoint_left.mp hP_cat P.ok_mem_W hm)
      (fun h ↦ Finset.disjoint_left.mp hP_scr P.ok_mem_W (h ▸ wireAt_mem_image rScr 0 (by omega)))
      (fun hm ↦
        Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr 1 (bCat_m1 +
        1) (by omega) hm))
      (fun hm ↦
        Finset.disjoint_left.mp hP_scr P.ok_mem_W (regSlice_image_subset rScr (bCat_m1 +
        2) bCat_m1 (by omega) hm))
      (by rw [QRegister.disjoint_iff]; intro i j heq; exact hsc.ne ⟨1 + j.val, by omega⟩ i heq.symm)
      (by
        rw [QRegister.disjoint_iff]; intro i j heq
        exact hsc.ne ⟨bCat_m1 + 2 + j.val,
          by omega⟩ i heq.symm)
      (regSlice_disjoint rScr 1 (bCat_m1 + 1) (bCat_m1 +
        2) bCat_m1 (by omega) (by omega) (Or.inl (by omega)))
      (fun hm ↦ by
        rw [QRegister.mem_image] at hm; rcases hm with ⟨i, hi⟩
        exact hsc.ne ⟨0,
          by omega⟩ i hi.symm)
      (wireAt_not_mem_regSlice rScr 0 1 (bCat_m1 + 1) (by omega) (by omega) (Or.inl (by omega)))
      (wireAt_not_mem_regSlice rScr 0 (bCat_m1 +
        2) bCat_m1 (by omega) (by omega) (Or.inl (by omega)))
      m
    refine (h0.expand_scr (fun q hm ↦ ?_) (fun q hq hnot hm ↦ ?_) ?_).mono (fun q hq ↦ ?_)
    · rw [QRegister.mem_image] at hm; rcases hm with ⟨idx, rfl⟩
      refine Fin.addCases (fun a ↦ ?_) (fun j ↦ ?_) idx
      · refine Fin.addCases (fun _ ↦ ?_) (fun j ↦ ?_) a
        · exact (QRegister.mem_image _ _).mpr ⟨⟨0, by omega⟩, by
            simp only [QRegister.concat_apply_left, QRegister.singleton_apply, wireAt]⟩
        · exact (QRegister.mem_image _ _).mpr ⟨⟨1 + j.val, by omega⟩, by
            simp only [QRegister.concat_apply_left, QRegister.concat_apply_right, regSlice_apply]⟩
      · exact (QRegister.mem_image _ _).mpr ⟨⟨bCat_m1 + 2 + j.val, by omega⟩, by
          simp only [QRegister.concat_apply_right, regSlice_apply]⟩
    · rcases Finset.mem_union.mp hm with hc | hs
      · rw [QRegister.mem_image] at hq hc; rcases hq with ⟨i, rfl⟩; rcases hc with ⟨j, hj⟩
        exact hsc.ne i j hj.symm
      · exact hnot hs
    · apply comm_projector_of_ket; intro β
      rw [diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul, ket_reg_projector_zero]
      split_ifs <;> simp
    · rcases Finset.mem_union.mp hq with hc | hs
      · exact Finset.mem_union_left _ (Finset.mem_union_right _ hc)
      · exact Finset.mem_union_right _ (by
          rw [QRegister.mem_image] at hs; rcases hs with ⟨idx, rfl⟩
          refine Fin.addCases (fun a ↦ ?_) (fun j ↦ ?_) idx
          · refine Fin.addCases (fun _ ↦ ?_) (fun j ↦ ?_) a
            · exact (QRegister.mem_image _ _).mpr ⟨⟨0, by omega⟩, by
                simp only [QRegister.concat_apply_left, QRegister.singleton_apply, wireAt]⟩
            · exact (QRegister.mem_image _ _).mpr ⟨⟨1 + j.val, by omega⟩, by
                simp only [QRegister.concat_apply_left, QRegister.concat_apply_right,
                  regSlice_apply]⟩
          · exact (QRegister.mem_image _ _).mpr ⟨⟨bCat_m1 + 2 + j.val, by omega⟩, by
              simp only [QRegister.concat_apply_right, regSlice_apply]⟩)
  have hD_norm : ∀ (m : ℕ) (β : BitAssignment n),
      star (if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (bCat_m1 +
        1)) else 1) *
      (if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (bCat_m1 + 1)) else 1) =
        1 := fun m β ↦ by
    split_ifs
    · have hr : star (Complex.exp (2 * π * Complex.I * (m : ℂ) / 2 ^ (bCat_m1 + 1))) =
          Complex.exp (-(2 * π * Complex.I * (m : ℂ) / 2 ^ (bCat_m1 + 1))) := by
        rw [Complex.star_def, ← Complex.exp_conj]; congr 1
        simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
      rw [hr, ← Complex.exp_add]; simp
    · simp
  constructor
  · have hfwd := hH_idx.seq hsc ((hlt_cc.seq hsc ((hadd_cc m_aa).seq hsc hlt_cc)).seq hsc
      (hH_idx.seq hsc ((hez_cc.seq hsc ((hadd_cc m_aa).seq hsc hez_cc)).seq hsc
        (hH_idx.seq hsc (hlt_cc.seq hsc hH_rest)))))
    have hU :
      (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval *
        ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx * (regHCirc P.rIdx).eval *
        (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx *
          (diagPhaseUnitary (fun β : BitAssignment n ↦
            if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (m_aa : ℂ) / 2 ^ (bCat_m1 +
              1)) else 1) (hD_norm m_aa)) *
          eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx) * (regHCirc P.rIdx).eval *
        (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx *
          (diagPhaseUnitary (fun β : BitAssignment n ↦
            if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (m_aa : ℂ) / 2 ^ (bCat_m1 +
              1)) else 1) (hD_norm m_aa)) *
          ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx) * (regHCirc P.rIdx).eval =
        prepFlatAAUnitary P d m_aa (bCat_m1 + 1) := rfl
    rw [← hU]
    simpa only [prepFlatAA, mul_assoc] using hfwd
  · let mInv := (2 ^ (bCat_m1 + 1) - m_aa % 2 ^ (bCat_m1 + 1)) % 2 ^ (bCat_m1 + 1)
    have hinv := hH_rest.seq hsc (hlt_cc.seq hsc (hH_idx.seq hsc
      ((hez_cc.seq hsc ((hadd_cc mInv).seq hsc hez_cc)).seq hsc
        (hH_idx.seq hsc ((hlt_cc.seq hsc ((hadd_cc mInv).seq hsc hlt_cc)).seq hsc hH_idx)))))
    have hU : (regHCirc P.rIdx).eval *
        (ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx *
          (diagPhaseUnitary (fun β : BitAssignment n ↦
            if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (mInv : ℂ) / 2 ^ (bCat_m1 +
              1)) else 1) (hD_norm mInv)) *
          ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx) * (regHCirc P.rIdx).eval *
        (eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx *
          (diagPhaseUnitary (fun β : BitAssignment n ↦
            if β P.wOk = 1 then Complex.exp (2 * π * Complex.I * (mInv : ℂ) / 2 ^ (bCat_m1 +
              1)) else 1) (hD_norm mInv)) *
          eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx) * (regHCirc P.rIdx).eval *
        ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx *
        (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval =
        prepFlatAAInvUnitary P d m_aa (bCat_m1 + 1) := rfl
    rw [← hU]
    simpa only [prepFlatAAInv, mul_assoc] using hinv

/-- State obtained by setting `rIdx := x`, `wOk := ok`, `rCoin := j`, `wSigma := σ`, `wTau := τ`,
`wSw := sw`. -/
noncomputable def writePrepState {nFlat_m1 aleph k : ℕ} (P : PrepRegs nFlat_m1 aleph k)
    (β : BitAssignment k)
    (x : Fin (2 ^ (nFlat_m1 + 1))) (ok : ZMod 2) (j : Fin (2 ^ aleph))
    (σ τ sw : ZMod 2) : BitAssignment k :=
  Function.update (Function.update (Function.update (Function.update
    (writeReg (writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x)) P.rCoin (basisBits aleph j))
    P.wOk ok) P.wSigma σ) P.wTau τ) P.wSw sw

/-- Exact closed-form state prepared by `prepFlatAAUnitary` from `|0⟩` on all `PrepRegs` wires! -/
theorem ket_prepFlatAA_zero {nFlat_m1 aleph bCat k : ℕ}
    (P : PrepRegs nFlat_m1 aleph k) (d : ℕ) (hd : d ≤ 2 ^ (nFlat_m1 + 1))
    (β : BitAssignment k)
    (hidx0 : ∀ i, β (P.rIdx i) = 0) (hok0 : β P.wOk = 0)
    (hcoin0 : ∀ i, β (P.rCoin i) = 0) (hsg0 : β P.wSigma = 0)
    (hta0 : β P.wTau = 0) (hsw0 : β P.wSw = 0) :
    (prepFlatAAUnitary P d (aaAngleInt d (nFlat_m1 + 1) bCat) bCat).1 *ᵥ ket β =
      (sqrtHalf ^ ((nFlat_m1 + 1) + aleph + 3)) •
        ∑ x : Fin (2 ^ (nFlat_m1 + 1)),
          (if x.val < d then aaGoodAmp d (nFlat_m1 + 1) bCat
           else aaBadAmp d (nFlat_m1 + 1) bCat) •
          ∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
            ket (writePrepState P β x (if x.val < d then 1 else 0) j σ τ sw) := by
  let m_aa := aaAngleInt d (nFlat_m1 + 1) bCat
  let z : ℂ := Complex.exp (2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat)
  have hz_eq : z = Complex.exp (Complex.I * (aaPhase d (nFlat_m1 + 1) bCat : ℂ)) := by
    dsimp only [z, aaPhase, m_aa]; congr 1; push_cast; ring
  have hz_norm : star z * z = 1 := by
    have hr : star z = Complex.exp (-(2 * π * Complex.I * (m_aa : ℂ) / 2 ^ bCat)) := by
      dsimp only [z]; rw [Complex.star_def, ← Complex.exp_conj]; congr 1
      simp [map_div₀, map_mul, map_pow, map_ofNat, Complex.conj_ofReal]; ring
    rw [hr, ← Complex.exp_add]; simp
  let H_idx := (regHCirc P.rIdx).eval
  let U_lt := ltConstUnitary P.wOk P.rIdx d P.ok_not_mem_idx
  let U_ez := eqZeroUnitary P.rIdx P.wOk P.ok_not_mem_idx
  let D_ok := diagPhaseUnitary (fun γ : BitAssignment k ↦ if γ P.wOk = 1 then z else 1)
    (fun γ ↦ by split_ifs <;> first | exact hz_norm | simp)
  let H_rest :=
    (regHCirc P.rCoin ;;ᶜ Circuit.H P.wSigma ;;ᶜ Circuit.H P.wTau ;;ᶜ Circuit.H P.wSw).eval
  have hok_not_idx : P.wOk ∉ Set.range P.rIdx.wires :=
    fun ⟨i, hi⟩ ↦ P.ok_not_mem_idx ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
  have hwr_ok : ∀ x : Fin (2 ^ (nFlat_m1 + 1)),
    writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x) P.wOk = 0 :=
    fun x ↦ by rw [writeReg_apply_of_not_mem _ _ _ _ hok_not_idx, hok0]
  have hwr_nat : ∀ x : Fin (2 ^ (nFlat_m1 + 1)),
      regNat P.rIdx (writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x)) = x.val := fun x ↦ by
    unfold regNat localIdx; congr 1
    have hfun : (fun i ↦
      writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x) (P.rIdx i)) = basisBits (nFlat_m1 + 1) x := by
      funext i; exact writeReg_apply_reg _ _ _ i
    rw [hfun, Equiv.symm_apply_apply]
  -- Step 1: (U_lt * D_ok * U_lt) on ket γ with γ wOk = 0
  have hstep1 : ∀ γ : BitAssignment k, γ P.wOk = 0 →
      (U_lt * D_ok * U_lt).1 *ᵥ ket γ = (if regNat P.rIdx γ < d then z else 1) • ket γ :=
        fun γ hγ0 ↦ by
    simp only [U_lt, D_ok, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ltConstUnitary,
      involUnitary_mulVec_ket, ltConstFn, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul,
      Function.update_self, hγ0, zero_add]
    have hnat : ∀ b, regNat P.rIdx (Function.update γ P.wOk b) = regNat P.rIdx γ := fun b ↦ by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits (nFlat_m1 + 1)).symm; funext i
      exact Function.update_of_ne
        (QRegister.ne_apply_of_not_mem_image P.rIdx P.wOk P.ok_not_mem_idx i).symm b γ
    by_cases hlt : regNat P.rIdx γ < d
    · rw [ite_eq_left hlt, ite_eq_left rfl, hnat, ite_eq_left hlt, Function.update_idem,
        CharTwo.add_self_eq_zero, ← hγ0, Function.update_eq_self, ite_eq_left hlt]
    · rw [ite_eq_right hlt, ite_eq_right zero_ne_one, hnat, ite_eq_right hlt, Function.update_idem,
        add_zero, ← hγ0, Function.update_eq_self, ite_eq_right hlt]
  -- Step 2: (U_ez * D_ok * U_ez) on ket γ with γ wOk = 0
  have hstep2 : ∀ γ : BitAssignment k, γ P.wOk = 0 →
      (U_ez * D_ok * U_ez).1 *ᵥ ket γ = ket γ + (z - 1) • (P.rIdx.basisOutcomeProjector 0 *ᵥ
        ket γ) := fun γ hγ0 ↦ by
    simp only [U_ez, D_ok, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, eqZeroUnitary,
      involUnitary_mulVec_ket, eqZeroFn, diagPhaseUnitary_mulVec_ket, Matrix.mulVec_smul,
      Function.update_self, hγ0, zero_add, ket_reg_projector_zero]
    have hnat : ∀ b, regNat P.rIdx (Function.update γ P.wOk b) = regNat P.rIdx γ := fun b ↦ by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits (nFlat_m1 + 1)).symm; funext i
      exact Function.update_of_ne
        (QRegister.ne_apply_of_not_mem_image P.rIdx P.wOk P.ok_not_mem_idx i).symm b γ
    have hall_iff : regNat P.rIdx γ = 0 ↔ ∀ i, γ (P.rIdx i) = 0 := by
      constructor
      · intro h0 i
        have htb := regNat_testBit P.rIdx γ i
        rw [h0] at htb; exact (bit_cases (γ (P.rIdx i))).elim id (fun h ↦ by simp [h] at htb)
      · intro hall; apply Nat.eq_of_testBit_eq; intro j
        by_cases hj : j < nFlat_m1 + 1
        · have htb := regNat_testBit P.rIdx γ ⟨j, hj⟩; rw [hall ⟨j, hj⟩] at htb; simpa using htb
        · have hlt : regNat P.rIdx γ < 2 ^ j :=
            lt_of_lt_of_le (regNat_lt P.rIdx γ) (Nat.pow_le_pow_right (by omega) (by omega))
          simp [Nat.testBit_lt_two_pow hlt]
    by_cases hz0 : regNat P.rIdx γ = 0
    · rw [ite_eq_left hz0, ite_eq_left rfl, hnat, ite_eq_left hz0, ite_eq_left (hall_iff.mp hz0),
        Function.update_idem, CharTwo.add_self_eq_zero, ← hγ0, Function.update_eq_self]
      module
    · rw [ite_eq_right hz0, ite_eq_right zero_ne_one, hnat, ite_eq_right hz0,
        ite_eq_right (fun h ↦ hz0 (hall_iff.mpr h)),
        Function.update_idem, add_zero, ← hγ0, Function.update_eq_self]
      simp
  -- Step 3: H_idx * (U_ez * D_ok * U_ez) * H_idx on ket (writeReg β P.rIdx (basisBits x))
  have hstep3 : ∀ x : Fin (2 ^ (nFlat_m1 + 1)),
      (H_idx * (U_ez * D_ok * U_ez) * H_idx).1 *ᵥ ket (writeReg β P.rIdx (basisBits (nFlat_m1 +
        1) x)) =
        ket (writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x)) +
        ((z - 1) * (sqrtHalf ^ (nFlat_m1 + 1)) ^ 2) •
          ∑ y : Fin (2 ^ (nFlat_m1 + 1)), ket (writeReg β P.rIdx (basisBits (nFlat_m1 + 1) y)) :=
            fun x ↦ by
    let γx := writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x)
    have hγx_ok : γx P.wOk = 0 := hwr_ok x
    have hH_stay : ∀ v : Fin (2 ^ k) → ℂ,
        (∀ a : Fin (2 ^ k), basisBits k a P.wOk ≠ 0 → v a = 0) →
        (U_ez * D_ok * U_ez).1 *ᵥ v = v + (z - 1) • (P.rIdx.basisOutcomeProjector 0 *ᵥ v) :=
          fun v hv ↦ by
      have hv_sum : v = ∑ a : Fin (2 ^ k), v a • ket (basisBits k a) := by
        funext b; simp [Finset.sum_apply, ket, basisState, Pi.single_apply]
      conv_lhs => rw [hv_sum]
      conv_rhs => rw [hv_sum]
      rw [Matrix.mulVec_sum, Matrix.mulVec_sum, Finset.smul_sum, ← Finset.sum_add_distrib]
      refine Finset.sum_congr rfl fun a _ ↦ ?_
      rw [Matrix.mulVec_smul, Matrix.mulVec_smul]
      by_cases ha : basisBits k a P.wOk = 0
      · rw [hstep2 (basisBits k a) ha, smul_add, smul_comm (v a) (z - 1)]
      · rw [hv a ha, zero_smul, zero_smul, zero_smul, smul_zero, add_zero]
    have hH_ok0 : ∀ a : Fin (2 ^ k), basisBits k a P.wOk ≠ 0 → (H_idx.1 *ᵥ ket γx) a = 0 :=
      fun a ha ↦ by
      have hcomm := (PreservesOutside.of_circuit (regHCirc P.rIdx)) P.wOk
        (fun hm ↦ P.ok_not_mem_idx (support_regHCirc P.rIdx hm)) 0
      have h1 := congrFun (congrArg (fun M ↦ M *ᵥ ket γx) hcomm) a
      simp only [← Matrix.mulVec_mulVec, ket_singleton_projector, Fin.val_zero, Nat.cast_zero,
        hγx_ok, ↓reduceIte] at h1
      have h2 :
        ((QRegister.singleton P.wOk).basisOutcomeProjector 0 *ᵥ (H_idx.1 *ᵥ ket γx)) a = 0 := by
        change ∑ b,
          (QRegister.singleton P.wOk).basisOutcomeProjector 0 a b * (H_idx.1 *ᵥ ket γx) b = 0
        refine Finset.sum_eq_zero fun b _ ↦ ?_
        have hk := congrFun (ket_singleton_projector P.wOk 0 (basisBits k b)) a
        rw [← single_eq_ket, Matrix.mulVec_single_one, Matrix.col_apply] at hk
        simp only [Fin.val_zero, Nat.cast_zero] at hk
        rw [hk]
        by_cases hb : basisBits k b P.wOk = 0
        · rw [ite_eq_left hb]; simp only [Pi.single_apply]
          have hne : a ≠ b := fun h ↦ ha (h ▸ hb)
          simp [hne]
        · rw [ite_eq_right hb]; simp
      rw [h1, h2]
    have hwr0 : writeReg γx P.rIdx (fun _ ↦ 0) = β := by
      funext q
      by_cases hm : q ∈ P.rIdx.image
      · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩; rw [writeReg_apply_reg, hidx0 i]
      · have hnot : q ∉ Set.range P.rIdx.wires :=
          fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
        dsimp only [γx]
        rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot]
    have hsplit_m :
      (H_idx * (U_ez * D_ok * U_ez) * H_idx).1 = H_idx.1 * (U_ez * D_ok * U_ez).1 * H_idx.1 := by
      simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hsplit_m, ← Matrix.mulVec_mulVec, ← Matrix.mulVec_mulVec]
    change H_idx.1 *ᵥ (U_ez * D_ok * U_ez).1 *ᵥ H_idx.1 *ᵥ ket γx = _
    rw [hH_stay (H_idx.1 *ᵥ ket γx) hH_ok0, Matrix.mulVec_add, Matrix.mulVec_smul,
      Matrix.mulVec_mulVec,
        show H_idx.1 * H_idx.1 = 1 from congrArg Subtype.val (regHCirc_mul_self P.rIdx),
      Matrix.one_mulVec, ket_proj_regHCirc _ P.rIdx γx, hwr0, Matrix.mulVec_smul,
      ket_regHCirc_zero P.rIdx β hidx0, smul_smul, smul_smul]
    congr 2; ring
  -- Combine Steps 1-3 on ket β!
  have hsh_sq : (sqrtHalf ^ (nFlat_m1 + 1)) ^ 2 = ((2 ^ (nFlat_m1 + 1) : ℝ) : ℂ)⁻¹ := by
    rw [← pow_mul, mul_comm, pow_mul, sq, sqrtHalf_mul_sqrtHalf, one_div, inv_pow]
    push_cast; rfl
  have hcard_lt : ((Finset.univ : Finset (Fin (2 ^ (nFlat_m1 + 1)))).filter (fun x ↦
    x.val < d)).card = d :=
    card_fin_lt (2 ^ (nFlat_m1 + 1)) d hd
  have hcard_ge : ((Finset.univ : Finset (Fin (2 ^ (nFlat_m1 + 1)))).filter (fun x ↦
    ¬ x.val < d)).card =
      2 ^ (nFlat_m1 + 1) - d := card_fin_not_lt (2 ^ (nFlat_m1 + 1)) d hd
  have hsum_c : (∑ x : Fin (2 ^ (nFlat_m1 + 1)), (if x.val < d then z else 1)) =
      (2 ^ (nFlat_m1 + 1) : ℂ) + (d : ℂ) * (z - 1) := by
    rw [Finset.sum_ite, Finset.sum_const, Finset.sum_const, hcard_lt, hcard_ge]
    simp only [nsmul_eq_mul, mul_one]
    have hsub : ((2 ^ (nFlat_m1 + 1) - d : ℕ) : ℂ) = (2 ^ (nFlat_m1 + 1) : ℂ) - (d : ℂ) := by
      rw [Nat.cast_sub hd]; push_cast; rfl
    rw [hsub]; ring
  have haa_core : (H_idx * (U_ez * D_ok * U_ez) * H_idx * (U_lt * D_ok * U_lt) * H_idx).1 *ᵥ ket β =
      (sqrtHalf ^ (nFlat_m1 + 1)) •
        ∑ x : Fin (2 ^ (nFlat_m1 + 1)),
          (if x.val < d then aaGoodAmp d (nFlat_m1 + 1) bCat else aaBadAmp d (nFlat_m1 + 1) bCat) •
            ket (writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x)) := by
    have h1 : ((U_lt * D_ok * U_lt) * H_idx).1 *ᵥ ket β =
        (sqrtHalf ^ (nFlat_m1 + 1)) •
          ∑ x : Fin (2 ^ (nFlat_m1 + 1)),
            (if x.val < d then z else 1) • ket (writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x)) :=
              by
      rw [Submonoid.coe_mul, ← Matrix.mulVec_mulVec, ket_regHCirc_zero P.rIdx β hidx0,
        Matrix.mulVec_smul, Matrix.mulVec_sum]
      congr 1; refine Finset.sum_congr rfl fun x _ ↦ ?_
      rw [hstep1 _ (hwr_ok x), hwr_nat x]
    rw [show (H_idx * (U_ez * D_ok * U_ez) * H_idx * (U_lt * D_ok * U_lt) * H_idx).1 =
        (H_idx * (U_ez * D_ok * U_ez) * H_idx).1 * ((U_lt * D_ok * U_lt) * H_idx).1 by
          simp only [Submonoid.coe_mul, Matrix.mul_assoc],
      ← Matrix.mulVec_mulVec, h1, Matrix.mulVec_smul, Matrix.mulVec_sum]
    congr 1
    simp_rw [Matrix.mulVec_smul, hstep3, smul_add, Finset.sum_add_distrib, smul_smul]
    rw [← Finset.sum_smul, ← Finset.sum_mul, hsum_c, hsh_sq, Finset.smul_sum,
      ← Finset.sum_add_distrib]
    refine Finset.sum_congr rfl fun x _ ↦ ?_
    rw [← add_smul]; congr 1
    have h2ne : ((2 ^ (nFlat_m1 + 1) : ℝ) : ℂ) ≠ 0 := by positivity
    unfold aaGoodAmp aaBadAmp
    rw [← hz_eq]
    by_cases hx : x.val < d
    · rw [ite_eq_left hx, ite_eq_left hx]; push_cast; field_simp [h2ne]; ring
    · rw [ite_eq_right hx, ite_eq_right hx]; push_cast; field_simp [h2ne]; ring
  -- Step 4: Apply U_lt then H_rest!
  have hrest_ket : ∀ x : Fin (2 ^ (nFlat_m1 + 1)),
      (H_rest * U_lt).1 *ᵥ ket (writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x)) =
        (sqrtHalf ^ (aleph + 3)) •
          ∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
            ket (writePrepState P β x (if x.val < d then 1 else 0) j σ τ sw) := fun x ↦ by
    let γx := writeReg β P.rIdx (basisBits (nFlat_m1 + 1) x)
    let γ1 := Function.update γx P.wOk (if x.val < d then 1 else 0)
    have hUlt : U_lt.1 *ᵥ ket γx = ket γ1 := by
      simp [U_lt, ltConstUnitary, involUnitary_mulVec_ket, ltConstFn, γx, γ1, hwr_ok x, hwr_nat x]
    have hcoin1 : ∀ i, γ1 (P.rCoin i) = 0 := fun i ↦ by
      dsimp only [γ1, γx]
      rw [Function.update_of_ne (THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_coin i) P.ht_ok
        (by decide)),
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨j, hj⟩ ↦
          THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_idx j) (P.ht_coin i) (by decide) hj), hcoin0 i]
    have hsg1 : ∀ j : Fin (2 ^ aleph), writeReg γ1 P.rCoin (basisBits aleph j) P.wSigma = 0 :=
      fun j ↦ by
      dsimp only [γ1, γx]
      rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦
            THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_coin i) P.ht_sigma (by decide) hi),
        Function.update_of_ne (THCSelectRegs.ne_of_tag P.tag _ _ P.ht_sigma P.ht_ok (by decide)),
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦
            THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_idx i) P.ht_sigma (by decide) hi), hsg0]
    have hta1 : ∀ (j : Fin (2 ^ aleph)) (σ : ZMod 2),
        Function.update (writeReg γ1 P.rCoin (basisBits aleph j)) P.wSigma σ P.wTau = 0 :=
          fun j σ ↦ by
      dsimp only [γ1, γx]
      rw [Function.update_of_ne (THCSelectRegs.ne_of_tag P.tag _ _ P.ht_tau P.ht_sigma (by decide)),
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦
            THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_coin i) P.ht_tau (by decide) hi),
        Function.update_of_ne (THCSelectRegs.ne_of_tag P.tag _ _ P.ht_tau P.ht_ok (by decide)),
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦
            THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_idx i) P.ht_tau (by decide) hi), hta0]
    have hsw1 : ∀ (j : Fin (2 ^ aleph)) (σ τ : ZMod 2),
        Function.update (Function.update (writeReg γ1 P.rCoin
          (basisBits aleph j)) P.wSigma σ) P.wTau τ P.wSw = 0 := fun j σ τ ↦ by
      dsimp only [γ1, γx]
      rw [Function.update_of_ne (THCSelectRegs.ne_of_tag P.tag _ _ P.ht_sw P.ht_tau (by decide)),
        Function.update_of_ne (THCSelectRegs.ne_of_tag P.tag _ _ P.ht_sw P.ht_sigma (by decide)),
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦
            THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_coin i) P.ht_sw (by decide) hi),
        Function.update_of_ne (THCSelectRegs.ne_of_tag P.tag _ _ P.ht_sw P.ht_ok (by decide)),
        writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦
            THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_idx i) P.ht_sw (by decide) hi), hsw0]
    have hH_sum : ∀ (w : Wire k) (δ : BitAssignment k), δ w = 0 →
        (Circuit.H w).eval.1 *ᵥ ket δ = sqrtHalf • ∑ b : ZMod 2, ket (Function.update δ w b) :=
          fun w δ h0 ↦ by
      rw [ket_H, h0]; simp only [bitSign, ↓reduceIte, one_smul]
      congr 1
      have h2 : (∑ b : ZMod 2, ket (Function.update δ w b)) =
          ket (Function.update δ w 0) + ket (Function.update δ w 1) := by
        rw [show (Finset.univ : Finset (ZMod 2)) = {0, 1} by decide, Finset.sum_pair zero_ne_one]
      exact h2.symm
    have hwr_comm : ∀ j : Fin (2 ^ aleph),
        writeReg γ1 P.rCoin (basisBits aleph j) =
          Function.update (writeReg γx P.rCoin (basisBits aleph j)) P.wOk (if x.val <
            d then 1 else 0) := fun j ↦ by
      funext q
      by_cases hq : q = P.wOk
      · subst hq; dsimp only [γ1]
        rw [Function.update_self, writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i, hi⟩ ↦
          THCSelectRegs.ne_of_tag P.tag _ _ (P.ht_coin i) P.ht_ok (by decide) hi),
            Function.update_self]
      · rw [Function.update_of_ne hq]
        by_cases hm : q ∈ P.rCoin.image
        · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩;
          rw [writeReg_apply_reg, writeReg_apply_reg]
        · have hnot : q ∉ Set.range P.rCoin.wires :=
            fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
          dsimp only [γ1]
          rw [writeReg_apply_of_not_mem _ _ _ _ hnot, writeReg_apply_of_not_mem _ _ _ _ hnot,
            Function.update_of_ne hq]
    rw [Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
    change H_rest.1 *ᵥ (U_lt.1 *ᵥ ket γx) = _
    rw [hUlt]
    simp only [H_rest, Circuit.eval_seq, Submonoid.coe_mul, ← Matrix.mulVec_mulVec]
    rw [ket_regHCirc_zero P.rCoin γ1 hcoin1]
    simp only [Matrix.mulVec_smul, Matrix.mulVec_sum]
    simp_rw [hH_sum P.wSigma _ (hsg1 _), Matrix.mulVec_smul, Matrix.mulVec_sum,
      hH_sum P.wTau _ (hta1 _ _), Matrix.mulVec_smul, Matrix.mulVec_sum,
      hH_sum P.wSw _ (hsw1 _ _ _), ← Finset.smul_sum, smul_smul, hwr_comm]
    rw [show sqrtHalf ^ aleph * (sqrtHalf * (sqrtHalf * sqrtHalf)) = sqrtHalf ^ (aleph + 3) by ring]
    rfl
  -- Final assembly
  rw [show (prepFlatAAUnitary P d m_aa bCat).1 =
      (H_rest * U_lt).1 * (H_idx * (U_ez * D_ok * U_ez) * H_idx * (U_lt * D_ok * U_lt) * H_idx).1 by
        unfold prepFlatAAUnitary; dsimp only [H_rest, U_lt, H_idx, U_ez, D_ok, z]
        simp only [Submonoid.coe_mul, Matrix.mul_assoc],
    ← Matrix.mulVec_mulVec, haa_core, Matrix.mulVec_smul, Matrix.mulVec_sum]
  simp_rw [Matrix.mulVec_smul, hrest_ket, smul_comm _ (sqrtHalf ^ (aleph + 3)), ← Finset.smul_sum,
    smul_smul, ← pow_add, add_assoc]

end SizingAndAA

/-! ## Section 3B: Catalytic QROAM Lifting, Classical Extraction & Active Block-Encoding Proof -/

section ActiveBlockEncoding

variable {Var : Type} {n : ℕ}

/-- If `U` preserves every wire outside `W` and `q ∉ W`, then `(U *ᵥ ket β) a = 0` whenever `a`
disagrees with `β` at `q`. -/
theorem PreservesOutside.ket_coeff_eq_zero {W : Finset (Wire n)} {U : Unitary (2 ^ n)}
    (hpres : PreservesOutside W U) {q : Wire n} (hq : q ∉ W)
    (β : BitAssignment n) (a : Fin (2 ^ n)) (hne : basisBits n a q ≠ β q) :
    (U.1 *ᵥ ket β) a = 0 := by
  have hcomm := congrFun (congrArg (fun M ↦ M *ᵥ ket β) (hpres q hq (bitFin2 (β q)))) a
  simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton, ↓reduceIte] at hcomm
  have hP :
    ((QRegister.singleton q).basisOutcomeProjector (bitFin2 (β q)) *ᵥ (U.1 *ᵥ ket β)) a = 0 := by
    change ∑ b,
      (QRegister.singleton q).basisOutcomeProjector (bitFin2 (β q)) a b * (U.1 *ᵥ ket β) b = 0
    refine Finset.sum_eq_zero fun b _ ↦ ?_
    have hk :=
      congrFun (ket_reg_projector (QRegister.singleton q) (bitFin2 (β q)) (basisBits n b)) a
    rw [← single_eq_ket, Matrix.mulVec_single_one, Matrix.col_apply, localIdx_singleton] at hk
    rw [hk]
    by_cases hb : bitFin2 (β q) = bitFin2 (basisBits n b q)
    · rw [ite_eq_left hb]; simp only [Pi.single_apply]
      have hne_ab : a ≠ b := fun h ↦ by
        subst h
        rcases bit_cases (β q) with h1 | h1 <;> rcases bit_cases (basisBits n a q) with h2 | h2
        · exact hne (h2.trans h1.symm)
        · simp [h1, h2, bitFin2] at hb
        · simp [h1, h2, bitFin2] at hb
        · exact hne (h2.trans h1.symm)
      simp [hne_ab]
    · rw [ite_eq_right hb]; simp
  rw [hcomm, hP]

/-- Conjugating a `PreservesOutside W` unitary by `xorLoadUnitary rOut f` (where `rOut` is disjoint
from `W`
and `f` depends only on wires outside `W` and outside `rOut`) preserves `PreservesOutside W`! -/
theorem PreservesOutside.conj_xorLoad {W : Finset (Wire n)} {U : Unitary (2 ^ n)}
    (hpres : PreservesOutside W U) {w : ℕ} (rOut : QRegister w n)
    (f : BitAssignment n → Fin w → ZMod 2)
    (hf : ∀ β₁ β₂, (∀ q, q ∉ rOut.image → β₁ q = β₂ q) → f β₁ = f β₂)
    (hf_W : ∀ β₁ β₂, (∀ q, q ∉ W → β₁ q = β₂ q) → f β₁ = f β₂)
    (_hdisj : Disjoint rOut.image W) :
    PreservesOutside W (xorLoadUnitary rOut f hf * U * xorLoadUnitary rOut f hf) := by
  intro q hq o
  apply matrix_ext_ket; intro β
  let Ux := xorLoadUnitary rOut f hf
  let γ := xorLoadFn rOut f β
  have hv_sum : U.1 *ᵥ ket γ = ∑ a : Fin (2 ^ n), (U.1 *ᵥ ket γ) a • ket (basisBits n a) := by
    funext b; simp [Finset.sum_apply, ket, basisState, Pi.single_apply]
  have hact : (Ux * U * Ux).1 *ᵥ ket β =
      ∑ a : Fin (2 ^ n), (U.1 *ᵥ ket γ) a • ket (xorLoadFn rOut f (basisBits n a)) := by
    simp only [Ux, Submonoid.coe_mul, ← Matrix.mulVec_mulVec, xorLoadUnitary,
      involUnitary_mulVec_ket, γ]
    conv_lhs => rw [hv_sum]
    rw [Matrix.mulVec_sum]
    refine Finset.sum_congr rfl fun a _ ↦ ?_
    rw [Matrix.mulVec_smul, involUnitary_mulVec_ket]
  have hterm : ∀ a : Fin (2 ^ n), (U.1 *ᵥ ket γ) a ≠ 0 →
      xorLoadFn rOut f (basisBits n a) q = β q := fun a hne0 ↦ by
    have hag_out : ∀ p, p ∉ W → basisBits n a p = γ p := fun p hp ↦ by
      by_contra hne; exact hne0 (hpres.ket_coeff_eq_zero hp γ a hne)
    have hf_eq : f (basisBits n a) = f β := by
      rw [hf_W (basisBits n a) γ hag_out]
      exact hf γ β (fun p hp ↦ xorLoadFn_apply_outside rOut f β p hp)
    by_cases hm : q ∈ rOut.image
    · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
      rw [xorLoadFn_apply_reg, hag_out (rOut i) hq,
        show γ (rOut i) = β (rOut i) + f β i from xorLoadFn_apply_reg _ _ _ _,
        hf_eq, add_assoc, CharTwo.add_self_eq_zero, add_zero]
    · rw [xorLoadFn_apply_outside rOut f _ q hm, hag_out q hq]
      exact xorLoadFn_apply_outside rOut f β q hm
  simp only [← Matrix.mulVec_mulVec, ket_reg_projector, localIdx_singleton]
  by_cases ho : o = bitFin2 (β q)
  · rw [ite_eq_left ho, hact, Matrix.mulVec_sum]
    refine Finset.sum_congr rfl fun a _ ↦ ?_
    rw [Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton]
    by_cases h0 : (U.1 *ᵥ ket γ) a = 0
    · simp [h0]
    · rw [hterm a h0, ite_eq_left ho]
  · rw [ite_eq_right ho, Matrix.mulVec_zero, hact, Matrix.mulVec_sum]
    symm; refine Finset.sum_eq_zero fun a _ ↦ ?_
    rw [Matrix.mulVec_smul, ket_reg_projector, localIdx_singleton]
    by_cases h0 : (U.1 *ᵥ ket γ) a = 0
    · simp [h0]
    · rw [hterm a h0, ite_eq_right ho, smul_zero]

/-- Catalytic lift of `cleanSim_qroamSelectSwap_extra` for any catalytic `P_mid` preserving `ctrl,
rAddr, rOut`! -/
theorem cleanCatSim_qroamSelectSwap_extra [DecidableEq Var] (v : Var)
    {r dHi ru dHi_u w extra b_cat : ℕ}
    (hsplit : r + dHi = (ru + 1) + dHi_u) (hdu_le : dHi_u ≤ dHi)
    (ctrl : Wire n) (rAddr : QRegister (r + dHi) n)
    (rOut : QRegister w n) (rTrash : QRegister ((2 ^ r - 1) * w) n)
    (rOh : QRegister (2 ^ (ru + 1)) n) (rAncHi : QRegister dHi n) (anc : Wire n)
    (rExtra : QRegister extra n) (rCat : QRegister b_cat n)
    (hca : ctrl ∉ rAddr.image) (hco : ctrl ∉ rOut.image) (hct : ctrl ∉ rTrash.image)
    (hcoh : ctrl ∉ rOh.image) (hcah : ctrl ∉ rAncHi.image) (hcanc : ctrl ≠ anc)
    (hcex : ctrl ∉ rExtra.image) (hccat : ctrl ∉ rCat.image)
    (hao : rAddr.DisjointWires rOut) (hat : rAddr.DisjointWires rTrash)
    (haoh : rAddr.DisjointWires rOh) (haah : rAddr.DisjointWires rAncHi) (haanc : anc ∉ rAddr.image)
    (haex : rAddr.DisjointWires rExtra) (hacat : rAddr.DisjointWires rCat)
    (hot : rOut.DisjointWires rTrash) (hooh : rOut.DisjointWires rOh)
    (hoah : rOut.DisjointWires rAncHi) (hoanc : anc ∉ rOut.image)
    (hoex : rOut.DisjointWires rExtra) (hocat : rOut.DisjointWires rCat)
    (htoh : rTrash.DisjointWires rOh) (htah : rTrash.DisjointWires rAncHi)
      (htanc : anc ∉ rTrash.image)
    (htex : rTrash.DisjointWires rExtra) (_htcat : rTrash.DisjointWires rCat)
    (hohah : rOh.DisjointWires rAncHi) (hohanc : anc ∉ rOh.image)
    (hohex : rOh.DisjointWires rExtra) (_hohcat : rOh.DisjointWires rCat)
    (hahanc : anc ∉ rAncHi.image) (hahex : rAncHi.DisjointWires rExtra)
      (_hahcat : rAncHi.DisjointWires rCat)
    (hancex : anc ∉ rExtra.image) (_hanccat : anc ∉ rCat.image)
    (_hexcat : rExtra.DisjointWires rCat)
    (K : ℕ) (table : ℕ → Fin w → ZMod 2)
    (W_mid : Finset (Wire n)) (U_mid_eff : Unitary (2 ^ n)) (P_mid : DynamicCircuit Var n)
    (hc_W : ctrl ∉ W_mid) (ha_W : Disjoint rAddr.image W_mid) (ho_W : Disjoint rOut.image W_mid)
    (hpres_eff : PreservesOutside W_mid U_mid_eff)
    (hmid :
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
      CleanCatSim v (rTrash.concat rRest h_tr) rCat W_mid U_mid_eff P_mid) :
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
    CleanCatSim v (rOut.concat rTR h_o_tr) rCat W_mid (U_xOut * U_mid_eff * U_xOut)
      (qroamSelectSwap v hsplit hdu_le ctrl rAddr rOut rTrash rOh rAncHi anc
        hca hco hct hcoh hcah hcanc hao hat haoh haah haanc hot hooh hoah hoanc
        htoh htah htanc hohah hohanc hahanc K table P_mid) := by
  intro h_ah_s rAA h_oh_aa rRest0 h_r0_ex rRest h_tr rTR h_or h_o_tr f_out hf_out U_xOut
  rcases hmid with ⟨hmid_s, hmid_c, U_mid_full, hsim_mid, hpres_mid, hcat_mid⟩
  have hf_W : ∀ β₁ β₂, (∀ q, q ∉ W_mid → β₁ q = β₂ q) → f_out β₁ = f_out β₂ := fun β₁ β₂ heq ↦ by
    have hc : β₁ ctrl = β₂ ctrl := heq ctrl hc_W
    have hr : regNat rAddr β₁ = regNat rAddr β₂ := by
      unfold regNat localIdx; congr 1; apply congrArg (basisBits (r + dHi)).symm; funext i
      exact heq (rAddr i) (Finset.disjoint_left.mp ha_W ((QRegister.mem_image _ _).mpr ⟨i, rfl⟩))
    simp only [f_out, hc, hr]
  have hpres_full := hpres_mid.conj_xorLoad rOut f_out hf_out hf_W ho_W
  have hpres_eff' := hpres_eff.conj_xorLoad rOut f_out hf_out hf_W ho_W
  have hcomm_out_full : (U_xOut * U_mid_full * U_xOut).1 * rOut.basisOutcomeProjector 0 =
      rOut.basisOutcomeProjector 0 * (U_xOut * U_mid_full * U_xOut).1 :=
    hpres_full.comm_reg_projector rOut ho_W 0
  have hsim_all :=
    cleanSim_qroamSelectSwap_extra v hsplit hdu_le ctrl rAddr rOut rTrash rOh rAncHi anc rExtra
    hca hco hct hcoh hcah hcanc hcex hao hat haoh haah haanc haex hot hooh hoah hoanc hoex
    htoh htah htanc htex hohah hohanc hohex hahanc hahex hancex K table
    hsim_mid hcomm_out_full
  have hUx_cat : CatEquiv rCat U_xOut U_xOut :=
    CatEquiv.of_xorLoad_disjoint rCat rOut f_out hf_out hocat (fun β bits ↦ by
      have hc : writeReg β rCat bits ctrl = β ctrl :=
        writeReg_apply_of_not_mem β rCat bits ctrl (fun ⟨j,
          hj⟩ ↦ hccat ((QRegister.mem_image _ _).mpr ⟨j, hj⟩))
      have hr : regNat rAddr (writeReg β rCat bits) = regNat rAddr β := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits (r + dHi)).symm; funext i
        exact writeReg_apply_of_not_mem β rCat bits (rAddr i) (fun ⟨j, hj⟩ ↦ hacat.ne i j hj.symm)
      simp only [f_out, hc, hr])
  have hUx_comm_tr :
    U_xOut.1 * rTR.basisOutcomeProjector 0 = rTR.basisOutcomeProjector 0 * U_xOut.1 := by
    apply comm_projector_of_ket; intro β
    rw [show U_xOut = xorLoadUnitary rOut f_out hf_out from rfl, xorLoadUnitary,
      involUnitary_mulVec_ket, ket_reg_projector_zero]
    have hbit : ∀ i, xorLoadFn rOut f_out β (rTR i) = β (rTR i) := fun i ↦
      xorLoadFn_apply_outside rOut f_out β (rTR i) (h_o_tr.apply_not_mem_left i)
    simp [hbit]
  have hP_cat_split : (rOut.concat rTR h_o_tr).basisOutcomeProjector 0 =
      rOut.basisOutcomeProjector 0 * rTR.basisOutcomeProjector 0 :=
    basisOutcomeProjector_concat rOut rTR h_o_tr
  have hcomm_out_eff : (U_xOut * U_mid_eff * U_xOut).1 * rOut.basisOutcomeProjector 0 =
      rOut.basisOutcomeProjector 0 * (U_xOut * U_mid_eff * U_xOut).1 :=
    hpres_eff'.comm_reg_projector rOut ho_W 0
  have hcomm_tr_eff : (U_xOut * U_mid_eff * U_xOut).1 * rTR.basisOutcomeProjector 0 =
      rTR.basisOutcomeProjector 0 * (U_xOut * U_mid_eff * U_xOut).1 := by
    simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hUx_comm_tr, ← Matrix.mul_assoc U_mid_eff.1, hmid_s, Matrix.mul_assoc,
      ← Matrix.mul_assoc U_xOut.1, hUx_comm_tr, Matrix.mul_assoc]
  have hcomm_all_eff :
    (U_xOut * U_mid_eff * U_xOut).1 * (rOut.concat rTR h_o_tr).basisOutcomeProjector 0 =
      (rOut.concat rTR h_o_tr).basisOutcomeProjector 0 * (U_xOut * U_mid_eff * U_xOut).1 := by
    rw [hP_cat_split, ← Matrix.mul_assoc, hcomm_out_eff, Matrix.mul_assoc, hcomm_tr_eff,
      ← Matrix.mul_assoc]
  have hcomm_cat_eff : (U_xOut * U_mid_eff * U_xOut).1 * rCat.basisOutcomeProjector 0 =
      rCat.basisOutcomeProjector 0 * (U_xOut * U_mid_eff * U_xOut).1 := by
    simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    rw [hUx_cat.1, ← Matrix.mul_assoc U_mid_eff.1, hmid_c, Matrix.mul_assoc,
      ← Matrix.mul_assoc U_xOut.1, hUx_cat.1, Matrix.mul_assoc]
  have hUx_comm_V : ∀ V : Unitary (2 ^ b_cat),
      U_xOut.1 * (rCat.embedUnitary V).1 = (rCat.embedUnitary V).1 * U_xOut.1 := fun V ↦ by
    apply matrix_ext_ket; intro β
    rw [← Matrix.mulVec_mulVec, ← Matrix.mulVec_mulVec, QRegister.embedUnitary_val,
      show U_xOut = xorLoadUnitary rOut f_out hf_out from rfl, xorLoadUnitary,
      involUnitary_mulVec_ket, embedMatrix_mulVec_ket, embedMatrix_mulVec_ket, Matrix.mulVec_sum]
    have hloc : localIdx rCat (xorLoadFn rOut f_out β) = localIdx rCat β := by
      unfold localIdx; congr 1; funext i
      exact xorLoadFn_apply_outside rOut f_out β (rCat i) (hocat.apply_not_mem_left i)
    rw [hloc]
    refine Finset.sum_congr rfl fun l _ ↦ ?_
    rw [Matrix.mulVec_smul, involUnitary_mulVec_ket]
    congr 1; apply congrArg ket
    have hf_wr : f_out (writeReg β rCat (basisBits b_cat l)) = f_out β := by
      have hc : writeReg β rCat (basisBits b_cat l) ctrl = β ctrl :=
        writeReg_apply_of_not_mem β rCat _ ctrl (fun ⟨j,
          hj⟩ ↦ hccat ((QRegister.mem_image _ _).mpr ⟨j, hj⟩))
      have hr : regNat rAddr (writeReg β rCat (basisBits b_cat l)) = regNat rAddr β := by
        unfold regNat localIdx; congr 1; apply congrArg (basisBits (r + dHi)).symm; funext i
        exact writeReg_apply_of_not_mem β rCat _ (rAddr i) (fun ⟨j, hj⟩ ↦ hacat.ne i j hj.symm)
      simp only [f_out, hc, hr]
    funext q
    by_cases hqc : q ∈ rCat.image
    · rw [QRegister.mem_image] at hqc; rcases hqc with ⟨i, rfl⟩
      rw [writeReg_apply_reg,
        xorLoadFn_apply_outside rOut f_out _ (rCat i) (hocat.apply_not_mem_left i),
        writeReg_apply_reg]
    · have hnotc : q ∉ Set.range rCat.wires :=
        fun ⟨i, hi⟩ ↦ hqc ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
      rw [writeReg_apply_of_not_mem _ _ _ _ hnotc]
      by_cases hqo : q ∈ rOut.image
      · rw [QRegister.mem_image] at hqo; rcases hqo with ⟨i, rfl⟩
        rw [xorLoadFn_apply_reg, xorLoadFn_apply_reg, writeReg_apply_of_not_mem _ _ _ _ hnotc,
          hf_wr]
      · rw [xorLoadFn_apply_outside rOut f_out _ q hqo, xorLoadFn_apply_outside rOut f_out _ q hqo,
          writeReg_apply_of_not_mem _ _ _ _ hnotc]
  have hP_tr_out : rTR.basisOutcomeProjector 0 * rOut.basisOutcomeProjector 0 =
      rOut.basisOutcomeProjector 0 * rTR.basisOutcomeProjector 0 :=
    basisOutcomeProjector_comm rTR rOut
  have hP_cat_out : rCat.basisOutcomeProjector 0 * rOut.basisOutcomeProjector 0 =
      rOut.basisOutcomeProjector 0 * rCat.basisOutcomeProjector 0 :=
    basisOutcomeProjector_comm rCat rOut
  have hV_comm_out : ∀ V : Unitary (2 ^ b_cat),
      (rCat.embedUnitary V).1 * rOut.basisOutcomeProjector 0 =
        rOut.basisOutcomeProjector 0 * (rCat.embedUnitary V).1 := fun V ↦ by
    rw [QRegister.embedUnitary_val]
    exact rCat.embedMatrix_comm_of_disjoint rOut (QRegister.disjoint_comm.mp hocat) V.1 (compProj 0)
  refine ⟨hcomm_all_eff, hcomm_cat_eff, U_xOut * U_mid_full * U_xOut, hsim_all, hpres_full,
    fun V hV ↦ ?_⟩
  rw [hP_cat_split]
  set Po := rOut.basisOutcomeProjector 0
  set Ptr := rTR.basisOutcomeProjector 0
  set Pcat := rCat.basisOutcomeProjector 0
  set Wv := (rCat.embedUnitary V).1
  have hUxW : U_xOut.1 * Wv = Wv * U_xOut.1 := hUx_comm_V V
  have hUxCat : U_xOut.1 * Pcat = Pcat * U_xOut.1 := hUx_cat.1
  have hmid_cat : U_mid_full.1 * Wv * (Ptr * Pcat) = Wv * U_mid_eff.1 * (Ptr * Pcat) :=
    hcat_mid V hV
  calc (U_xOut * U_mid_full * U_xOut).1 * Wv * (Po * Ptr * Pcat)
      = U_xOut.1 * U_mid_full.1 * (U_xOut.1 * Wv) * (Po * Ptr * Pcat) := by
          simp only [Submonoid.coe_mul, Matrix.mul_assoc]
    _ = U_xOut.1 * U_mid_full.1 * Wv * (U_xOut.1 * Po) * (Ptr * Pcat) := by
          rw [hUxW]; simp only [Matrix.mul_assoc]
    _ = U_xOut.1 * (U_mid_full.1 * Wv * (Ptr * Pcat)) * (U_xOut.1 * Po) := by
          have h1 : (U_xOut.1 * Po) * (Ptr * Pcat) = (Ptr * Pcat) * (U_xOut.1 * Po) := by
            calc (U_xOut.1 * Po) * (Ptr * Pcat)
                = U_xOut.1 * (Po * Ptr) * Pcat := by simp only [Matrix.mul_assoc]
              _ = (U_xOut.1 * Ptr) * (Po * Pcat) :=
                by rw [← hP_tr_out]; simp only [Matrix.mul_assoc]
              _ = Ptr * (U_xOut.1 * Pcat) * Po :=
                by rw [hUx_comm_tr, ← hP_cat_out]; simp only [Matrix.mul_assoc]
              _ = (Ptr * Pcat) * (U_xOut.1 * Po) := by rw [hUxCat]; simp only [Matrix.mul_assoc]
          calc U_xOut.1 * U_mid_full.1 * Wv * (U_xOut.1 * Po) * (Ptr * Pcat)
              = U_xOut.1 * U_mid_full.1 * Wv * ((U_xOut.1 * Po) * (Ptr * Pcat)) :=
                by simp only [Matrix.mul_assoc]
            _ = U_xOut.1 * U_mid_full.1 * Wv * ((Ptr * Pcat) * (U_xOut.1 * Po)) := by rw [h1]
            _ = U_xOut.1 * (U_mid_full.1 * Wv * (Ptr * Pcat)) * (U_xOut.1 * Po) :=
              by simp only [Matrix.mul_assoc]
    _ = U_xOut.1 * (Wv * U_mid_eff.1 * (Ptr * Pcat)) * (U_xOut.1 * Po) := by
          rw [hmid_cat]
    _ = Wv * (U_xOut.1 * U_mid_eff.1 * (Ptr * Pcat) * (U_xOut.1 * Po)) := by
          calc U_xOut.1 * (Wv * U_mid_eff.1 * (Ptr * Pcat)) * (U_xOut.1 * Po)
              = (U_xOut.1 * Wv) * U_mid_eff.1 * (Ptr * Pcat) * (U_xOut.1 * Po) :=
                by simp only [Matrix.mul_assoc]
            _ = (Wv * U_xOut.1) * U_mid_eff.1 * (Ptr * Pcat) * (U_xOut.1 * Po) := by rw [hUxW]
            _ = Wv * (U_xOut.1 * U_mid_eff.1 * (Ptr * Pcat) * (U_xOut.1 * Po)) :=
              by simp only [Matrix.mul_assoc]
    _ = Wv * (U_xOut * U_mid_eff * U_xOut).1 * (Po * Ptr * Pcat) := by
          have h2 : (Ptr * Pcat) * (U_xOut.1 * Po) = U_xOut.1 * (Po * Ptr * Pcat) := by
            calc (Ptr * Pcat) * (U_xOut.1 * Po)
                = Ptr * (Pcat * U_xOut.1) * Po := by simp only [Matrix.mul_assoc]
              _ = (Ptr * U_xOut.1) * (Pcat * Po) := by rw [← hUxCat]; simp only [Matrix.mul_assoc]
              _ = U_xOut.1 * (Ptr * Po) * Pcat :=
                by rw [← hUx_comm_tr, hP_cat_out]; simp only [Matrix.mul_assoc]
              _ = U_xOut.1 * (Po * Ptr * Pcat) := by rw [hP_tr_out]; simp only [Matrix.mul_assoc]
          calc Wv * (U_xOut.1 * U_mid_eff.1 * (Ptr * Pcat) * (U_xOut.1 * Po))
              = Wv * (U_xOut.1 * U_mid_eff.1 * ((Ptr * Pcat) * (U_xOut.1 * Po))) :=
                by simp only [Matrix.mul_assoc]
            _ = Wv * (U_xOut.1 * U_mid_eff.1 * (U_xOut.1 * (Po * Ptr * Pcat))) := by rw [h2]
            _ = Wv * (U_xOut * U_mid_eff * U_xOut).1 * (Po * Ptr * Pcat) := by
                simp only [Submonoid.coe_mul, Matrix.mul_assoc]

/-- Bundled classical THC data extracted from `IsRoundedRaw` (for `0 < N` and `0 < lamRep`),
containing exact integer alias tables, Givens angles, and packed QROAM table! -/
structure THCPreparedData {N M : ℕ} (h1eMod : Matrix (Fin N) (Fin N) ℝ)
    (chi : Fin M → Fin N → ℝ) (zeta : Matrix (Fin M) (Fin M) ℝ) (aleph beth : ℕ) where
  /-- Quantized Givens angle integers for two-body leaf vectors `χ`. -/
  kChi : Fin M → Fin N → ℤ
  /-- One-body eigenvalues `t_ℓ` of the shifted one-body matrix. -/
  t : Fin N → ℝ
  /-- Quantized Givens angle integers for one-body eigenbasis vectors `u`. -/
  kU : Fin N → Fin N → ℤ
  /-- Represented THC LCU 1-norm `λ`. -/
  lamRep : ℝ
  /-- Exact energy offset `c` absorbed by the block encoding. -/
  offset : ℝ
  /-- Primary flat index returned by each alias-table bucket. -/
  selfIdx : Fin (thcD N M) → Fin (thcD N M)
  /-- Alternate flat index returned by each alias-table bucket. -/
  altIdx : Fin (thcD N M) → Fin (thcD N M)
  /-- Alias-table keep thresholds in `[0, 2^aleph]`. -/
  keep : Fin (thcD N M) → ℕ
  /-- Exact integer weights summing to `d * 2^aleph`. -/
  weightNat : Fin (thcD N M) → ℕ
  hchi : ∀ μ, chi μ = givensVec beth (kChi μ)
  hTp : thcShiftedOneBodyRaw h1eMod chi zeta =
    ∑ ℓ : Fin N, t ℓ • vecMulVec (givensVec beth (kU ℓ)) (givensVec beth (kU ℓ))
  hoff : offset = (∑ ℓ : Fin N, t ℓ) - (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, zeta μ ν
  hlam_eq : lamRep = ∑ ℓ : Fin N, |t ℓ| + (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν|
  hlam_pos : 0 < lamRep
  hkeep : ∀ s, keep s < 2 ^ aleph
  halias : ∀ idx : Fin (thcD N M),
    (∑ s : Fin (thcD N M), if selfIdx s = idx then 2 ^ aleph - keep s else 0) +
    (∑ s : Fin (thcD N M), if altIdx s = idx then keep s else 0) = weightNat idx
  hweight_eq : ∀ idx : Fin (thcD N M),
    let q := lamRep / (((thcD N M : ℕ) : ℝ) * 2 ^ aleph)
    (weightNat idx : ℝ) * q =
      if h1 : idx.val < N then |t ⟨idx.val, h1⟩|
      else
        let p := (triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold thcD at this; omega⟩).1
        if p.1 = p.2 then (2 : ℝ)⁻¹ * |zeta p.1 p.2| else |zeta p.1 p.2|

namespace THCPreparedData

variable {N M aleph beth : ℕ} {h1eMod : Matrix (Fin N) (Fin N) ℝ}
  {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}

/-- Orbital index `μ` of flat term `idx` (`0..N-1` for 1-body, `N..N+M-1` for 2-body). -/
noncomputable def orbMu (idx : Fin (thcD N M)) : ℕ :=
  if h1 : idx.val < N then idx.val
  else N + (triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold thcD at this; omega⟩).1.1.val

/-- Orbital index `ν` of flat term `idx` (`0` for 1-body, `N..N+M-1` for 2-body). -/
noncomputable def orbNu (idx : Fin (thcD N M)) : ℕ :=
  if _h1 : idx.val < N then 0
  else N + (triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold thcD at this; omega⟩).1.2.val

theorem orbMu_lt (idx : Fin (thcD N M)) : orbMu idx < N + M := by
  unfold orbMu; split_ifs with h1
  · omega
  · have := (triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold thcD at this; omega⟩).1.1.isLt;
    omega

theorem orbNu_lt (_hN : 0 < N) (idx : Fin (thcD N M)) : orbNu idx < N + M := by
  unfold orbNu; split_ifs with h1
  · omega
  · have := (triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold thcD at this; omega⟩).1.2.isLt;
    omega

/-- `1` for 1-body terms (`idx < N`), `0` for 2-body terms (`idx ≥ N`). -/
def is1b (idx : Fin (thcD N M)) : ZMod 2 :=
  if idx.val < N then 1 else 0

/-- Sign bit of flat term `idx`: `-t_ℓ` (`1` if `0 ≤ t_ℓ`) for 1-body, `+ζ_{μν}` (`0` if `0 ≤
ζ_{μν}`) for 2-body! -/
noncomputable def sgn (D : THCPreparedData h1eMod chi zeta aleph beth) (idx : Fin (thcD N M)) :
    ZMod 2 :=
  if h1 : idx.val < N then
    if 0 ≤ D.t ⟨idx.val, h1⟩ then 1 else 0
  else
    let p := (triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold thcD at this; omega⟩).1
    if 0 ≤ zeta p.1 p.2 then 0 else 1

/-- Combined `(N + M)`-entry Givens angle table (`0..N-1` = `kU`, `N..N+M-1` = `kChi`). -/
def anglesTable (D : THCPreparedData h1eMod chi zeta aleph beth) (k : ℕ) : Fin N → ℤ :=
  if h1 : k < N then D.kU ⟨k, h1⟩
  else if h2 : k - N < M then D.kChi ⟨k - N, h2⟩
  else 0

theorem anglesTable_1b (D : THCPreparedData h1eMod chi zeta aleph beth) (ℓ : Fin N) :
    D.anglesTable ℓ.val = D.kU ℓ := by
  unfold anglesTable; rw [dite_eq_left ℓ.isLt]

theorem anglesTable_2b (D : THCPreparedData h1eMod chi zeta aleph beth) (μ : Fin M) :
    D.anglesTable (N + μ.val) = D.kChi μ := by
  unfold anglesTable
  have h1 : ¬ (N + μ.val < N) := by omega
  have h2 : N + μ.val - N < M := by have := μ.isLt; omega
  rw [dite_eq_right h1, dite_eq_left h2]
  congr 1; apply Fin.ext; dsimp; omega

/-- Effective flat term index after alias comparison `j < keep s`. -/
noncomputable def effIdx (D : THCPreparedData h1eMod chi zeta aleph beth) (x j : ℕ) (hx : x <
    thcD N M) :
    Fin (thcD N M) :=
  if j < D.keep ⟨x, hx⟩ then D.altIdx ⟨x, hx⟩ else D.selfIdx ⟨x, hx⟩

/-- Effective orbital index `μ` after alias comparison. -/
noncomputable def effMu (D : THCPreparedData h1eMod chi zeta aleph beth) (x j : ℕ) : ℕ :=
  if hx : x < thcD N M then orbMu (D.effIdx x j hx) else 0

/-- Effective orbital index `ν` after alias comparison. -/
noncomputable def effNu (D : THCPreparedData h1eMod chi zeta aleph beth) (x j : ℕ) : ℕ :=
  if hx : x < thcD N M then orbNu (D.effIdx x j hx) else 0

/-- Effective one-body flag bit after alias comparison. -/
noncomputable def eff1b (D : THCPreparedData h1eMod chi zeta aleph beth) (x j : ℕ) : ZMod 2 :=
  if hx : x < thcD N M then is1b (D.effIdx x j hx) else 0

/-- Effective coefficient sign bit after alias comparison. -/
noncomputable def effSgn (D : THCPreparedData h1eMod chi zeta aleph beth) (x j : ℕ) : ZMod 2 :=
  if hx : x < thcD N M then D.sgn (D.effIdx x j hx) else 0

/-- Packed `(4 * aOrb + aleph + 4)`-bit QROAM alias row for flat index `x`. -/
noncomputable def qroamTable (D : THCPreparedData h1eMod chi zeta aleph beth) (x : ℕ)
    (b : Fin (thcWQroam N M aleph)) : ZMod 2 :=
  let aOrb := thcAOrb N M
  if hx : x < thcD N M then
    let s := D.selfIdx ⟨x, hx⟩
    let a := D.altIdx ⟨x, hx⟩
    let k := D.keep ⟨x, hx⟩
    if b.val < aOrb then if (orbMu s).testBit b.val then 1 else 0
    else if b.val < 2 * aOrb then if (orbNu s).testBit (b.val - aOrb) then 1 else 0
    else if b.val = 2 * aOrb then is1b s
    else if b.val = 2 * aOrb + 1 then D.sgn s
    else if b.val < 3 * aOrb + 2 then if (orbMu a).testBit (b.val - (2 * aOrb + 2)) then 1 else 0
    else if b.val < 4 * aOrb + 2 then if (orbNu a).testBit (b.val - (3 * aOrb + 2)) then 1 else 0
    else if b.val = 4 * aOrb + 2 then is1b a
    else if b.val = 4 * aOrb + 3 then D.sgn a
    else if k.testBit (b.val - (4 * aOrb + 4)) then 1 else 0
  else 0

end THCPreparedData

/-- Extract `THCPreparedData` from roundedness when `0 < N` and `0 < lamRep`. -/
noncomputable def extractTHCData {N M aleph beth : ℕ}
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (hzeta : zeta.IsSymm) (hN : 0 < N)
    (kChi : Fin M → Fin N → ℤ) (hchi : ∀ μ, chi μ = givensVec beth (kChi μ))
    (t : Fin N → ℝ) (kU : Fin N → Fin N → ℤ)
    (hTp : thcShiftedOneBodyRaw h1eMod chi zeta =
      ∑ ℓ : Fin N, t ℓ • vecMulVec (givensVec beth (kU ℓ)) (givensVec beth (kU ℓ)))
    (h1b_q : ∀ ℓ, ∃ j : ℕ, |t ℓ| = j * ((∑ ℓ', |t ℓ'| + (2 : ℝ)⁻¹ * ∑ μ, ∑ ν, |zeta μ ν|) /
      (((thcD N M : ℕ) : ℝ) * 2 ^ aleph)))
    (h2b_lt_q : ∀ μ ν, μ < ν → ∃ j : ℕ, |zeta μ ν| = j * ((∑ ℓ', |t ℓ'| + (2 : ℝ)⁻¹ * ∑ μ, ∑ ν,
      |zeta μ ν|) /
      (((thcD N M : ℕ) : ℝ) * 2 ^ aleph)))
    (h2b_diag_q : ∀ μ, ∃ j : ℕ, |zeta μ μ| = 2 * j * ((∑ ℓ', |t ℓ'| + (2 : ℝ)⁻¹ * ∑ μ, ∑ ν,
      |zeta μ ν|) /
      (((thcD N M : ℕ) : ℝ) * 2 ^ aleph)))
    (hlam_pos : 0 < ∑ ℓ : Fin N, |t ℓ| + (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν|) :
    THCPreparedData h1eMod chi zeta aleph beth := by
  let lamRep := ∑ ℓ : Fin N, |t ℓ| + (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν|
  let d := thcD N M
  let q := lamRep / (((d : ℕ) : ℝ) * 2 ^ aleph)
  have hd_pos : 0 < d := by unfold d thcD; omega
  have hq_pos : 0 < q := by dsimp only [q]; positivity
  let weightNat : Fin d → ℕ := fun idx ↦
    if h1 : idx.val < N then Classical.choose (h1b_q ⟨idx.val, h1⟩)
    else
      let p := (triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold d thcD at this; omega⟩)
      if hlt : p.1.1 < p.1.2 then Classical.choose (h2b_lt_q p.1.1 p.1.2 hlt)
      else Classical.choose (h2b_diag_q p.1.1)
  have hwt_eq : ∀ idx : Fin d, (weightNat idx : ℝ) * q =
      if h1 : idx.val < N then |t ⟨idx.val, h1⟩|
      else
        let p := (triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold d thcD at this; omega⟩).1
        if p.1 = p.2 then (2 : ℝ)⁻¹ * |zeta p.1 p.2| else |zeta p.1 p.2| := fun idx ↦ by
    dsimp only [weightNat]
    by_cases h1 : idx.val < N
    · rw [dite_eq_left h1, dite_eq_left h1]
      exact (Classical.choose_spec (h1b_q ⟨idx.val, h1⟩)).symm
    · rw [dite_eq_right h1, dite_eq_right h1]
      set p := triEquiv M ⟨idx.val - N, by have := idx.isLt; unfold d thcD at this; omega⟩
      have hle : p.1.1 ≤ p.1.2 := p.2
      by_cases heq : p.1.1 = p.1.2
      · have hnotlt : ¬ (p.1.1 < p.1.2) := by omega
        rw [dite_eq_right hnotlt, ite_eq_left heq]
        have hspec := Classical.choose_spec (h2b_diag_q p.1.1)
        rw [← heq]; dsimp only [q, lamRep, d] at hspec ⊢; linarith
      · have hlt : p.1.1 < p.1.2 := lt_of_le_of_ne hle heq
        rw [dite_eq_left hlt, ite_eq_right heq]
        exact (Classical.choose_spec (h2b_lt_q p.1.1 p.1.2 hlt)).symm
  have hsum_wt : ∑ idx : Fin d, weightNat idx = d * 2 ^ aleph := by
    have hsumR : (∑ idx : Fin d, (weightNat idx : ℝ)) * q = lamRep := by
      rw [Finset.sum_mul]
      have hsplit : (∑ idx : Fin d, (weightNat idx : ℝ) * q) =
          (∑ ℓ : Fin N, |t ℓ|) +
          (∑ u : Fin (M * (M + 1) / 2),
            let p := (triEquiv M u).1
            if p.1 = p.2 then (2 : ℝ)⁻¹ * |zeta p.1 p.2| else |zeta p.1 p.2|) := by
        let e : Fin N ⊕ Fin (M * (M + 1) / 2) ≃ Fin d :=
          { toFun := fun
              | Sum.inl ℓ => ⟨ℓ.val, by unfold d thcD; omega⟩
              | Sum.inr u => ⟨N + u.val, by unfold d thcD; omega⟩
            invFun := fun idx ↦
              if h : idx.val < N then Sum.inl ⟨idx.val, h⟩
              else Sum.inr ⟨idx.val - N, by have := idx.isLt; unfold d thcD at this; omega⟩
            left_inv := fun s ↦ by
              cases s with
              | inl ℓ => simp [ℓ.isLt]
              | inr u =>
                  have h : ¬ (N + u.val < N) := by omega
                  simp only [h, ↓reduceDIte]; congr 1; apply Fin.ext; dsimp; omega
            right_inv := fun idx ↦ by
              by_cases h : idx.val < N
              · simp [h]
              · simp only [h, ↓reduceDIte]; apply Fin.ext; dsimp; omega }
        rw [← Equiv.sum_comp e, Fintype.sum_sum_type]
        congr 1
        · refine Finset.sum_congr rfl fun ℓ _ ↦ ?_
          rw [hwt_eq]; simp [e, ℓ.isLt]
        · refine Finset.sum_congr rfl fun u _ ↦ ?_
          rw [hwt_eq]
          have hnot : ¬ (N + u.val < N) := by omega
          simp only [e, Equiv.coe_fn_mk, hnot, ↓reduceDIte, Nat.add_sub_cancel_left]
      rw [hsplit]
      have htri := sum_upper_tri_eq (M := M) (f := fun μ ν ↦ |zeta μ ν|)
      have h2eq : (∑ u : Fin (M * (M + 1) / 2),
            let p := (triEquiv M u).1
            if p.1 = p.2 then (2 : ℝ)⁻¹ * |zeta p.1 p.2| else |zeta p.1 p.2|) =
          (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, |zeta μ ν| := by
        rw [← htri, Finset.mul_sum]
        refine Finset.sum_congr rfl fun u _ ↦ ?_
        set p := (triEquiv M u).1
        by_cases heq : p.1 = p.2
        · simp [heq]
        · have hsym : zeta p.2 p.1 = zeta p.1 p.2 := congrFun (congrFun hzeta p.1) p.2
          simp only [heq, ↓reduceIte, hsym]; ring
      rw [h2eq]
    have hmul : (∑ idx : Fin d, (weightNat idx : ℝ)) = ((d : ℕ) : ℝ) * 2 ^ aleph := by
      have h1 : (∑ idx : Fin d, (weightNat idx : ℝ)) * q = (((d : ℕ) : ℝ) * 2 ^ aleph) * q := by
        rw [hsumR]; dsimp only [q]; field_simp [show ((d : ℕ) : ℝ) * 2 ^ aleph ≠ 0 by positivity]
      exact mul_right_cancel₀ hq_pos.ne' h1
    have hnat : ((∑ idx : Fin d, weightNat idx : ℕ) : ℝ) = ((d * 2 ^ aleph : ℕ) : ℝ) := by
      push_cast; exact hmul
    exact Nat.cast_injective hnat
  have halias_ex := vose_alias_exists (Nat.two_pow_pos aleph) weightNat hsum_wt
  exact
    { kChi := kChi
      t := t
      kU := kU
      lamRep := lamRep
      offset := (∑ ℓ : Fin N, t ℓ) - (2 : ℝ)⁻¹ * ∑ μ : Fin M, ∑ ν : Fin M, zeta μ ν
      selfIdx := Classical.choose halias_ex
      altIdx := Classical.choose (Classical.choose_spec halias_ex)
      keep := Classical.choose (Classical.choose_spec (Classical.choose_spec halias_ex))
      weightNat := weightNat
      hchi := hchi
      hTp := hTp
      hoff := rfl
      hlam_eq := rfl
      hlam_pos := hlam_pos
      hkeep := (Classical.choose_spec (Classical.choose_spec (Classical.choose_spec halias_ex))).1
      halias := (Classical.choose_spec (Classical.choose_spec (Classical.choose_spec halias_ex))).2
      hweight_eq := hwt_eq }

/-- Canonical active register layout on `k_act = 2 * N + thcBlockAncillasRaw N M aleph` wires. -/
def activePrepRegs (N M aleph : ℕ) :
    PrepRegs (thcNFlat N M - 1) aleph (2 * N + thcBlockAncillasRaw N M aleph) :=
  let nFlat := thcNFlat N M
  let k_act := 2 * N + thcBlockAncillasRaw N M aleph
  let rAll : QRegister k_act k_act := QRegister.block 0 k_act (by omega)
  have hn : 1 ≤ nFlat := thcNFlat_pos N M
  have hba : thcBlockAncillasRaw N M aleph = nFlat + 1 + aleph + 3 := rfl
  { rIdx := regSlice rAll (2 * N) ((nFlat - 1) + 1) (by omega)
    wOk := wireAt rAll (2 * N + nFlat) (by omega)
    rCoin := regSlice rAll (2 * N + nFlat + 1) aleph (by omega)
    wSigma := wireAt rAll (2 * N + nFlat + 1 + aleph) (by omega)
    wTau := wireAt rAll (2 * N + nFlat + 1 + aleph + 1) (by omega)
    wSw := wireAt rAll (2 * N + nFlat + 1 + aleph + 2) (by omega)
    tag := fun q ↦
      if q.val < 2 * N then 10
      else if q.val < 2 * N + nFlat then 0
      else if q.val = 2 * N + nFlat then 1
      else if q.val < 2 * N + nFlat + 1 + aleph then 2
      else if q.val = 2 * N + nFlat + 1 + aleph then 3
      else if q.val = 2 * N + nFlat + 1 + aleph + 1 then 4
      else 5
    ht_idx := fun i ↦ by
      have hi := i.isLt
      have hv : (regSlice rAll (2 * N) (nFlat - 1 + 1) (by omega) i).val = 2 * N + i.val := by
        simp [regSlice_apply, rAll]
      rw [hv]; split_ifs <;> omega
    ht_ok := by
      have hv : (wireAt rAll (2 * N + nFlat) (by omega)).val = 2 * N + nFlat :=
        by simp [wireAt, rAll]
      rw [hv]; split_ifs <;> omega
    ht_coin := fun i ↦ by
      have hi := i.isLt
      have hv :
        (regSlice rAll (2 * N + nFlat + 1) aleph (by omega) i).val = 2 * N + nFlat + 1 + i.val := by
        simp [regSlice_apply, rAll]
      rw [hv]; split_ifs <;> omega
    ht_sigma := by
      have hv :
        (wireAt rAll (2 * N + nFlat + 1 + aleph) (by omega)).val = 2 * N + nFlat + 1 + aleph := by
        simp [wireAt, rAll]
      rw [hv]; split_ifs <;> omega
    ht_tau := by
      have hv :
        (wireAt rAll (2 * N + nFlat + 1 + aleph + 1) (by omega)).val = 2 * N + nFlat + 1 + aleph +
        1 := by
        simp [wireAt, rAll]
      rw [hv]; split_ifs <;> omega
    ht_sw := by
      have hv :
        (wireAt rAll (2 * N + nFlat + 1 + aleph + 2) (by omega)).val = 2 * N + nFlat + 1 + aleph +
        2 := by
        simp [wireAt, rAll]
      rw [hv]; split_ifs <;> omega }

/-- System register `0 .. 2*N - 1` inside the active space `k_act = 2 * N + mBlock`. -/
def activeSysReg (N M aleph : ℕ) : QRegister (2 * N) (2 * N + thcBlockAncillasRaw N M aleph) :=
  QRegister.block 0 (2 * N) (by omega)

/-- Block-ancilla register `2*N .. 2*N + mBlock - 1` inside the active space. -/
def activeBlockReg (N M aleph : ℕ) :
    QRegister (thcBlockAncillasRaw N M aleph) (2 * N + thcBlockAncillasRaw N M aleph) :=
  QRegister.block (2 * N) (thcBlockAncillasRaw N M aleph) le_rfl

/-- Exact action of the middle SELECT unitary on an active basis state `β`. -/
noncomputable def selActiveKet {N M aleph beth : ℕ}
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth)
    (β : BitAssignment (2 * N + thcBlockAncillasRaw N M aleph)) :
    Fin (2 ^ (2 * N + thcBlockAncillasRaw N M aleph)) → ℂ :=
  let P_act := activePrepRegs N M aleph
  let rSys := activeSysReg N M aleph
  if β P_act.wOk = 0 then
    bitSign (β P_act.wSw) • ket β
  else
    let x := regNat P_act.rIdx β
    let j := regNat P_act.rCoin β
    let R0 := orbReflOp N (givensVec beth (D.anglesTable (D.effMu x j))) (bitFin2 (β P_act.wSigma))
    let R1 := if D.eff1b x j = 1 then 1
              else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x j))) (bitFin2
                (β P_act.wTau))
    bitSign (D.effSgn x j) •
      (rSys.embedMatrix (if β P_act.wSw = 0 then R1 * R0 else R0 * R1) *ᵥ
        ket (Function.update β P_act.wSw (β P_act.wSw + 1)))

/-- Matrix of the active SELECT operator (defined column-by-column via `selActiveKet`). -/
noncomputable def selActiveMat {N M aleph beth : ℕ}
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    Operator (2 ^ (2 * N + thcBlockAncillasRaw N M aleph)) :=
  Matrix.of fun a b ↦ selActiveKet D (basisBits _ b) a

theorem selActiveMat_mulVec_ket {N M aleph beth : ℕ}
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth)
    (β : BitAssignment (2 * N + thcBlockAncillasRaw N M aleph)) :
    selActiveMat D *ᵥ ket β = selActiveKet D β := by
  funext a
  simp [selActiveMat, ket, basisState, Matrix.col_apply]

theorem activeSysReg_disjoint_prep (N M aleph : ℕ) (q : Wire (2 * N +
    thcBlockAncillasRaw N M aleph))
    (hq : q ∈ (activePrepRegs N M aleph).wPrep) :
    q ∉ (activeSysReg N M aleph).image := fun hm ↦ by
  rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
  have hlt : (activeSysReg N M aleph i).val < 2 * N := by simp [activeSysReg, i.isLt]
  have hge : 2 * N ≤ (activeSysReg N M aleph i).val := by
    simp only [PrepRegs.wPrep, activePrepRegs, Finset.mem_union, Finset.mem_singleton] at hq
    rcases hq with (((((h | h) | h) | h) | h) | h)
    · rw [QRegister.mem_image] at h; rcases h with ⟨j, hj⟩
      have := congrArg Fin.val hj;
      simp only [regSlice_apply, QRegister.block_apply_val, zero_add] at this; omega
    · have := congrArg Fin.val h; simp only [wireAt, QRegister.block_apply_val, zero_add] at this;
      omega
    · rw [QRegister.mem_image] at h; rcases h with ⟨j, hj⟩
      have := congrArg Fin.val hj;
      simp only [regSlice_apply, QRegister.block_apply_val, zero_add] at this; omega
    · have := congrArg Fin.val h; simp only [wireAt, QRegister.block_apply_val, zero_add] at this;
      omega
    · have := congrArg Fin.val h; simp only [wireAt, QRegister.block_apply_val, zero_add] at this;
      omega
    · have := congrArg Fin.val h; simp only [wireAt, QRegister.block_apply_val, zero_add] at this;
      omega
  omega

/-- `selActiveMat D` is Hermitian (`(selActiveMat D)ᴴ = selActiveMat D`) and self-inverse (`M * M =
1`)! -/
theorem selActiveMat_herm_and_sq {N M aleph beth : ℕ} (hN : 0 < N)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    (selActiveMat D)ᴴ = selActiveMat D ∧ selActiveMat D * selActiveMat D = 1 := by
  let P_act := activePrepRegs N M aleph
  let rSys := activeSysReg N M aleph
  have hnot_sys : ∀ w, w ∈ P_act.wPrep → w ∉ Set.range rSys.wires := fun w hw ⟨i, hi⟩ ↦
    activeSysReg_disjoint_prep N M aleph w hw ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
  have hR_hs : ∀ (k : ℕ) (σ : Fin 2),
      (orbReflOp N (givensVec beth (D.anglesTable k)) σ)ᴴ =
        orbReflOp N (givensVec beth (D.anglesTable k)) σ ∧
      orbReflOp N (givensVec beth (D.anglesTable k)) σ *
        orbReflOp N (givensVec beth (D.anglesTable k)) σ = 1 :=
    fun k σ ↦ orbReflOp_givens_herm_sq hN beth (D.anglesTable k) σ
  have hsq : selActiveMat D * selActiveMat D = 1 := by
    apply matrix_ext_ket; intro β
    rw [← Matrix.mulVec_mulVec, Matrix.one_mulVec, selActiveMat_mulVec_ket]
    unfold selActiveKet; dsimp only
    by_cases hok : β P_act.wOk = 0
    · rw [ite_eq_left hok, Matrix.mulVec_smul, selActiveMat_mulVec_ket]
      unfold selActiveKet; dsimp only; rw [ite_eq_left hok, smul_smul]
      rcases bit_cases (β (activePrepRegs N M aleph).wSw) with h | h <;> simp [bitSign, h]
    · rw [ite_eq_right hok, Matrix.mulVec_smul, embedMatrix_mulVec_ket, Matrix.mulVec_sum]
      set x := regNat P_act.rIdx β
      set j := regNat P_act.rCoin β
      set R0 :=
        orbReflOp N (givensVec beth (D.anglesTable (D.effMu x j))) (bitFin2 (β P_act.wSigma))
      set R1 :=
        if D.eff1b x j =
        1 then 1 else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x j))) (bitFin2
        (β P_act.wTau))
      let M1 := if β P_act.wSw = 0 then R1 * R0 else R0 * R1
      let M2 := if β P_act.wSw = 0 then R0 * R1 else R1 * R0
      have hM2M1 : M2 * M1 = 1 := by
        have h0 := (hR_hs (D.effMu x j) (bitFin2 (β P_act.wSigma))).2
        have h1 : R1 * R1 = 1 := by
          dsimp only [R1]; split_ifs
          · simp
          · exact (hR_hs (D.effNu x j) (bitFin2 (β P_act.wTau))).2
        dsimp only [M1, M2]; split_ifs
        · calc R0 * R1 * (R1 * R0) = R0 * (R1 * R1) * R0 := by simp [Matrix.mul_assoc]
            _ = R0 * R0 := by rw [h1, Matrix.mul_one]
            _ = 1 := h0
        · calc R1 * R0 * (R0 * R1) = R1 * (R0 * R0) * R1 := by simp [Matrix.mul_assoc]
            _ = R1 * R1 := by rw [h0, Matrix.mul_one]
            _ = 1 := h1
      have hterm : ∀ l : Fin (2 ^ (2 * N)),
          selActiveMat D *ᵥ ket (writeReg (Function.update β P_act.wSw (β P_act.wSw +
            1)) rSys (basisBits (2 * N) l)) =
            bitSign (D.effSgn x j) • (rSys.embedMatrix M2 *ᵥ ket (writeReg β rSys (basisBits (2 *
              N) l))) := fun l ↦ by
        let γ := writeReg (Function.update β P_act.wSw (β P_act.wSw + 1)) rSys (basisBits (2 * N) l)
        have hγ_prep : ∀ w, w ∈ P_act.wPrep → w ≠ P_act.wSw → γ w = β w := fun w hw hne ↦ by
          dsimp only [γ]
          rw [writeReg_apply_of_not_mem _ _ _ _ (hnot_sys w hw), Function.update_of_ne hne]
        have hγ_sw : γ P_act.wSw = β P_act.wSw + 1 := by
          dsimp only [γ]
          rw [writeReg_apply_of_not_mem _ _ _ _ (hnot_sys P_act.wSw P_act.sw_mem_W),
            Function.update_self]
        have hγ_ok : γ P_act.wOk ≠ 0 := by
          rw [hγ_prep P_act.wOk P_act.ok_mem_W
            (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_ok P_act.ht_sw (by decide))]
          exact hok
        have hγ_idx : regNat P_act.rIdx γ = x := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits _).symm; funext i
          exact hγ_prep (P_act.rIdx i) (P_act.idx_mem_W i)
            (THCSelectRegs.ne_of_tag P_act.tag _ _ (P_act.ht_idx i) P_act.ht_sw (by decide))
        have hγ_coin : regNat P_act.rCoin γ = j := by
          unfold regNat localIdx; congr 1; apply congrArg (basisBits _).symm; funext i
          exact hγ_prep (P_act.rCoin i) (P_act.coin_mem_W i)
            (THCSelectRegs.ne_of_tag P_act.tag _ _ (P_act.ht_coin i) P_act.ht_sw (by decide))
        have hγ_sg : γ P_act.wSigma = β P_act.wSigma :=
          hγ_prep P_act.wSigma P_act.sigma_mem_W
            (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_sigma P_act.ht_sw (by decide))
        have hγ_ta : γ P_act.wTau = β P_act.wTau :=
          hγ_prep P_act.wTau P_act.tau_mem_W
            (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_tau P_act.ht_sw (by decide))
        have hγ_upd :
          Function.update γ P_act.wSw (γ P_act.wSw + 1) = writeReg β rSys (basisBits (2 * N) l) :=
          by
          funext q
          by_cases hqw : q = P_act.wSw
          · subst hqw
            rw [Function.update_self, hγ_sw, add_assoc, CharTwo.add_self_eq_zero, add_zero,
              writeReg_apply_of_not_mem _ _ _ _ (hnot_sys P_act.wSw P_act.sw_mem_W)]
          · rw [Function.update_of_ne hqw]
            by_cases hm : q ∈ rSys.image
            · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩
              dsimp only [γ]; rw [writeReg_apply_reg, writeReg_apply_reg]
            · have hnot : q ∉ Set.range rSys.wires :=
                fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
              dsimp only [γ]
              rw [writeReg_apply_of_not_mem _ _ _ _ hnot, Function.update_of_ne hqw,
                writeReg_apply_of_not_mem _ _ _ _ hnot]
        rw [selActiveMat_mulVec_ket]
        change (if γ P_act.wOk = 0 then bitSign (γ P_act.wSw) • ket γ
          else
            let x' := regNat P_act.rIdx γ
            let j' := regNat P_act.rCoin γ
            let R0' :=
              orbReflOp N (givensVec beth (D.anglesTable (D.effMu x' j'))) (bitFin2
              (γ P_act.wSigma))
            let R1' := if D.eff1b x' j' = 1 then 1
                       else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x' j'))) (bitFin2
                         (γ P_act.wTau))
            bitSign (D.effSgn x' j') •
              (rSys.embedMatrix (if γ P_act.wSw = 0 then R1' * R0' else R0' * R1') *ᵥ
                ket (Function.update γ P_act.wSw (γ P_act.wSw + 1)))) = _
        dsimp only
        rw [ite_eq_right hγ_ok, hγ_idx, hγ_coin, hγ_sg, hγ_ta, hγ_upd, hγ_sw]
        congr 2
        dsimp only [M2]
        rcases bit_cases (β P_act.wSw) with hs | hs
        · rw [hs]; simp only [zero_add, one_ne_zero, ↓reduceIte]; rfl
        · rw [hs]; simp only [one_ne_zero, CharTwo.add_self_eq_zero, ↓reduceIte]; rfl
      have hsum_eq : (∑ l : Fin (2 ^ (2 * N)),
          (M1 l (localIdx rSys (Function.update β P_act.wSw (β P_act.wSw + 1)))) •
            (selActiveMat D *ᵥ ket (writeReg (Function.update β P_act.wSw (β P_act.wSw +
              1)) rSys (basisBits (2 * N) l)))) =
          bitSign (D.effSgn x j) • (rSys.embedMatrix M2 *ᵥ (rSys.embedMatrix M1 *ᵥ ket β)) := by
        have hloc_eq :
          localIdx rSys (Function.update β P_act.wSw (β P_act.wSw + 1)) = localIdx rSys β := by
          unfold localIdx; congr 1; funext i
          exact Function.update_of_ne (fun h ↦ hnot_sys P_act.wSw P_act.sw_mem_W ⟨i, h⟩) _ _
        rw [hloc_eq, embedMatrix_mulVec_ket, Matrix.mulVec_sum, Finset.smul_sum]
        refine Finset.sum_congr rfl fun l _ ↦ ?_
        rw [hterm l, Matrix.mulVec_smul, smul_comm]
      simp_rw [Matrix.mulVec_smul]
      rw [hsum_eq, smul_smul, Matrix.mulVec_mulVec, ← QRegister.embedMatrix_mul, hM2M1,
        QRegister.embedMatrix_one, Matrix.one_mulVec]
      rcases bit_cases (D.effSgn x j) with hs | hs <;> simp [hs, bitSign]
  have hherm : (selActiveMat D)ᴴ = selActiveMat D := by
    ext a b
    rw [Matrix.conjTranspose_apply]
    simp only [selActiveMat, Matrix.of_apply]
    let α := basisBits _ a
    let β := basisBits _ b
    have hbitSign_star : ∀ s : ZMod 2, star (bitSign s) = bitSign s := fun s ↦ by
      rcases bit_cases s with h | h <;> simp [h, bitSign]
    by_cases hokβ : β P_act.wOk = 0
    · by_cases hokα : α P_act.wOk = 0
      · unfold selActiveKet; dsimp only
        rw [ite_eq_left hokα, ite_eq_left hokβ]
        simp only [Pi.smul_apply, smul_eq_mul, ket, basisState, Pi.single_apply,
          star_mul, hbitSign_star, Equiv.symm_apply_apply]
        by_cases hab : b = a
        · subst hab; simp
        · have hba : a ≠ b := Ne.symm hab; simp [hab, hba]
      · unfold selActiveKet; dsimp only
        rw [ite_eq_right hokα, ite_eq_left hokβ, embedMatrix_mulVec_ket]
        simp only [Pi.smul_apply, smul_eq_mul, Finset.sum_apply, star_mul, ket, basisState,
          Pi.single_apply, Equiv.symm_apply_apply]
        have hne_ab : a ≠ b := fun h ↦ hokα (by subst h; exact hokβ)
        rw [ite_eq_right hne_ab, mul_zero]
        set R0α :=
          orbReflOp N (givensVec beth (D.anglesTable (D.effMu (regNat P_act.rIdx α)
          (regNat P_act.rCoin α)))) (bitFin2 (α P_act.wSigma))
        set R1α := if D.eff1b (regNat P_act.rIdx α) (regNat P_act.rCoin α) = 1 then 1
                   else orbReflOp N (givensVec beth (D.anglesTable (D.effNu (regNat P_act.rIdx α)
                     (regNat P_act.rCoin α)))) (bitFin2 (α P_act.wTau))
        set Mα : Operator (2 ^ (2 * N)) := if α P_act.wSw = 0 then R1α * R0α else R0α * R1α
        have hsum0 : (∑ l : Fin (2 ^ (2 * N)),
            Mα l (localIdx rSys (Function.update α P_act.wSw (α P_act.wSw + 1))) *
              (if b = (basisBits _).symm (writeReg (Function.update α P_act.wSw (α P_act.wSw +
                1)) rSys (basisBits (2 * N) l)) then (1 : ℂ) else 0)) = 0 :=
          Finset.sum_eq_zero fun l _ ↦ by
            have hne :
              b ≠ (basisBits _).symm (writeReg (Function.update α P_act.wSw (α P_act.wSw +
              1)) rSys (basisBits (2 * N) l)) := by
              intro heq
              have h1 := congrFun (congrArg (basisBits _) heq) P_act.wOk
              rw [Equiv.apply_symm_apply,
                writeReg_apply_of_not_mem _ _ _ _ (hnot_sys P_act.wOk P_act.ok_mem_W),
                Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_ok P_act.ht_sw
                  (by decide))] at h1
              exact hokα (h1.symm.trans hokβ)
            simp [hne]
        change star (∑ l : Fin (2 ^ (2 * N)),
              Mα l (localIdx rSys (Function.update α P_act.wSw (α P_act.wSw + 1))) *
                (if b = (basisBits _).symm (writeReg (Function.update α P_act.wSw (α P_act.wSw +
                  1)) rSys (basisBits (2 * N) l)) then (1 : ℂ) else 0)) *
            star (bitSign (D.effSgn (regNat P_act.rIdx α) (regNat P_act.rCoin α))) = 0
        rw [hsum0, star_zero, zero_mul]
    · by_cases hokα : α P_act.wOk = 0
      · unfold selActiveKet; dsimp only
        rw [ite_eq_left hokα, ite_eq_right hokβ, embedMatrix_mulVec_ket]
        simp only [Pi.smul_apply, smul_eq_mul, Finset.sum_apply, ket, basisState, Pi.single_apply,
          Equiv.symm_apply_apply]
        have hne_ba : b ≠ a := fun h ↦ hokβ (by subst h; exact hokα)
        rw [ite_eq_right hne_ba, mul_zero, star_zero]
        set R0β :=
          orbReflOp N (givensVec beth (D.anglesTable (D.effMu (regNat P_act.rIdx β)
          (regNat P_act.rCoin β)))) (bitFin2 (β P_act.wSigma))
        set R1β := if D.eff1b (regNat P_act.rIdx β) (regNat P_act.rCoin β) = 1 then 1
                   else orbReflOp N (givensVec beth (D.anglesTable (D.effNu (regNat P_act.rIdx β)
                     (regNat P_act.rCoin β)))) (bitFin2 (β P_act.wTau))
        set Mβ : Operator (2 ^ (2 * N)) := if β P_act.wSw = 0 then R1β * R0β else R0β * R1β
        have hsum0 : (∑ l : Fin (2 ^ (2 * N)),
            Mβ l (localIdx rSys (Function.update β P_act.wSw (β P_act.wSw + 1))) *
              (if a = (basisBits _).symm (writeReg (Function.update β P_act.wSw (β P_act.wSw +
                1)) rSys (basisBits (2 * N) l)) then (1 : ℂ) else 0)) = 0 :=
          Finset.sum_eq_zero fun l _ ↦ by
            have hne :
              a ≠ (basisBits _).symm (writeReg (Function.update β P_act.wSw (β P_act.wSw +
              1)) rSys (basisBits (2 * N) l)) := by
              intro heq
              have h1 := congrFun (congrArg (basisBits _) heq) P_act.wOk
              rw [Equiv.apply_symm_apply,
                writeReg_apply_of_not_mem _ _ _ _ (hnot_sys P_act.wOk P_act.ok_mem_W),
                Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_ok P_act.ht_sw
                  (by decide))] at h1
              exact hokβ (h1.symm.trans hokα)
            simp [hne]
        change 0 = bitSign (D.effSgn (regNat P_act.rIdx β) (regNat P_act.rCoin β)) *
            (∑ l : Fin (2 ^ (2 * N)),
              Mβ l (localIdx rSys (Function.update β P_act.wSw (β P_act.wSw + 1))) *
                (if a = (basisBits _).symm (writeReg (Function.update β P_act.wSw (β P_act.wSw +
                  1)) rSys (basisBits (2 * N) l)) then (1 : ℂ) else 0))
        rw [hsum0, mul_zero]
      · -- Both α and β have wOk ≠ 0
        unfold selActiveKet; dsimp only
        rw [ite_eq_right hokα, ite_eq_right hokβ]
        simp only [Pi.smul_apply, smul_eq_mul, embedMatrix_mulVec_ket, Finset.sum_apply, star_mul,
          hbitSign_star]
        set R0α :=
          orbReflOp N (givensVec beth (D.anglesTable (D.effMu (regNat P_act.rIdx α)
          (regNat P_act.rCoin α)))) (bitFin2 (α P_act.wSigma))
        set R1α := if D.eff1b (regNat P_act.rIdx α) (regNat P_act.rCoin α) = 1 then 1
                   else orbReflOp N (givensVec beth (D.anglesTable (D.effNu (regNat P_act.rIdx α)
                     (regNat P_act.rCoin α)))) (bitFin2 (α P_act.wTau))
        set Mα : Operator (2 ^ (2 * N)) := if α P_act.wSw = 0 then R1α * R0α else R0α * R1α
        set R0β :=
          orbReflOp N (givensVec beth (D.anglesTable (D.effMu (regNat P_act.rIdx β)
          (regNat P_act.rCoin β)))) (bitFin2 (β P_act.wSigma))
        set R1β := if D.eff1b (regNat P_act.rIdx β) (regNat P_act.rCoin β) = 1 then 1
                   else orbReflOp N (givensVec beth (D.anglesTable (D.effNu (regNat P_act.rIdx β)
                     (regNat P_act.rCoin β)))) (bitFin2 (β P_act.wTau))
        set Mβ : Operator (2 ^ (2 * N)) := if β P_act.wSw = 0 then R1β * R0β else R0β * R1β
        change star (∑ l : Fin (2 ^ (2 * N)),
            Mα l (localIdx rSys (Function.update α P_act.wSw (α P_act.wSw + 1))) *
              ket (writeReg (Function.update α P_act.wSw (α P_act.wSw + 1)) rSys (basisBits (2 *
                N) l)) b) *
            bitSign (D.effSgn (regNat P_act.rIdx α) (regNat P_act.rCoin α)) =
          bitSign (D.effSgn (regNat P_act.rIdx β) (regNat P_act.rCoin β)) *
            ∑ l : Fin (2 ^ (2 * N)),
              Mβ l (localIdx rSys (Function.update β P_act.wSw (β P_act.wSw + 1))) *
                ket (writeReg (Function.update β P_act.wSw (β P_act.wSw + 1)) rSys (basisBits (2 *
                  N) l)) a
        by_cases hmatch : (∀ q,
          q ∉ rSys.image → q ≠ P_act.wSw → α q = β q) ∧ α P_act.wSw = β P_act.wSw + 1
        · rcases hmatch with ⟨hrest, hsw_opp⟩
          have hidx_eq : regNat P_act.rIdx α = regNat P_act.rIdx β := by
            unfold regNat localIdx; congr 1; apply congrArg (basisBits _).symm; funext i
            exact hrest (P_act.rIdx i) (activeSysReg_disjoint_prep N M aleph _ (P_act.idx_mem_W i))
              (THCSelectRegs.ne_of_tag P_act.tag _ _ (P_act.ht_idx i) P_act.ht_sw (by decide))
          have hcoin_eq : regNat P_act.rCoin α = regNat P_act.rCoin β := by
            unfold regNat localIdx; congr 1; apply congrArg (basisBits _).symm; funext i
            exact hrest (P_act.rCoin i) (activeSysReg_disjoint_prep N M aleph _
              (P_act.coin_mem_W i))
              (THCSelectRegs.ne_of_tag P_act.tag _ _ (P_act.ht_coin i) P_act.ht_sw (by decide))
          have hsg_eq : α P_act.wSigma = β P_act.wSigma :=
            hrest P_act.wSigma (activeSysReg_disjoint_prep N M aleph _ P_act.sigma_mem_W)
              (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_sigma P_act.ht_sw (by decide))
          have hta_eq : α P_act.wTau = β P_act.wTau :=
            hrest P_act.wTau (activeSysReg_disjoint_prep N M aleph _ P_act.tau_mem_W)
              (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_tau P_act.ht_sw (by decide))
          have hwr_b :
            writeReg (Function.update α P_act.wSw (α P_act.wSw + 1)) rSys (basisBits (2 *
            N) (localIdx rSys β)) = β := by
            funext q
            by_cases hm : q ∈ rSys.image
            · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩; rw [writeReg_apply_reg];
              simp [localIdx]
            · have hnot : q ∉ Set.range rSys.wires :=
                fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
              rw [writeReg_apply_of_not_mem _ _ _ _ hnot]
              by_cases hqs : q = P_act.wSw
              · subst hqs;
                rw [Function.update_self, hsw_opp, add_assoc, CharTwo.add_self_eq_zero, add_zero]
              · rw [Function.update_of_ne hqs, hrest q hm hqs]
          have hwr_a :
            writeReg (Function.update β P_act.wSw (β P_act.wSw + 1)) rSys (basisBits (2 *
            N) (localIdx rSys α)) = α := by
            funext q
            by_cases hm : q ∈ rSys.image
            · rw [QRegister.mem_image] at hm; rcases hm with ⟨i, rfl⟩; rw [writeReg_apply_reg];
              simp [localIdx]
            · have hnot : q ∉ Set.range rSys.wires :=
                fun ⟨i, hi⟩ ↦ hm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
              rw [writeReg_apply_of_not_mem _ _ _ _ hnot]
              by_cases hqs : q = P_act.wSw
              · subst hqs; rw [Function.update_self, hsw_opp]
              · rw [Function.update_of_ne hqs, (hrest q hm hqs).symm]
          have hlocα :
            localIdx rSys (Function.update α P_act.wSw (α P_act.wSw + 1)) = localIdx rSys α := by
            unfold localIdx; congr 1; funext i
            exact Function.update_of_ne (fun h ↦ hnot_sys P_act.wSw P_act.sw_mem_W ⟨i, h⟩) _ _
          have hlocβ :
            localIdx rSys (Function.update β P_act.wSw (β P_act.wSw + 1)) = localIdx rSys β := by
            unfold localIdx; congr 1; funext i
            exact Function.update_of_ne (fun h ↦ hnot_sys P_act.wSw P_act.sw_mem_W ⟨i, h⟩) _ _
          have hsumL : (∑ l : Fin (2 ^ (2 * N)),
              Mα l (localIdx rSys (Function.update α P_act.wSw (α P_act.wSw + 1))) *
                ket (writeReg (Function.update α P_act.wSw (α P_act.wSw + 1)) rSys (basisBits (2 *
                  N) l)) b) =
              Mα (localIdx rSys β) (localIdx rSys α) := by
            rw [hlocα, Finset.sum_eq_single (localIdx rSys β)]
            · rw [hwr_b]; simp [ket, basisState, β]
            · intro l _ hl
              have hne :
                b ≠ (basisBits _).symm (writeReg (Function.update α P_act.wSw (α P_act.wSw +
                1)) rSys (basisBits (2 * N) l)) := by
                intro heq; apply hl; apply (basisBits (2 * N)).injective
                funext i; rw [localIdx, Equiv.apply_symm_apply]
                have h1 := congrFun (congrArg (basisBits _) heq) (rSys i)
                rw [Equiv.apply_symm_apply, writeReg_apply_reg] at h1; exact h1.symm
              simp [ket, basisState, hne]
            · simp
          have hsumR : (∑ l : Fin (2 ^ (2 * N)),
              Mβ l (localIdx rSys (Function.update β P_act.wSw (β P_act.wSw + 1))) *
                ket (writeReg (Function.update β P_act.wSw (β P_act.wSw + 1)) rSys (basisBits (2 *
                  N) l)) a) =
              Mβ (localIdx rSys α) (localIdx rSys β) := by
            rw [hlocβ, Finset.sum_eq_single (localIdx rSys α)]
            · rw [hwr_a]; simp [ket, basisState, α]
            · intro l _ hl
              have hne :
                a ≠ (basisBits _).symm (writeReg (Function.update β P_act.wSw (β P_act.wSw +
                1)) rSys (basisBits (2 * N) l)) := by
                intro heq; apply hl; apply (basisBits (2 * N)).injective
                funext i; rw [localIdx, Equiv.apply_symm_apply]
                have h1 := congrFun (congrArg (basisBits _) heq) (rSys i)
                rw [Equiv.apply_symm_apply, writeReg_apply_reg] at h1; exact h1.symm
              simp [ket, basisState, hne]
            · simp
          rw [hsumL, hsumR, mul_comm (star _)]
          have hR0_eq : R0α = R0β := by dsimp only [R0α, R0β]; rw [hidx_eq, hcoin_eq, hsg_eq]
          have hR1_eq : R1α = R1β := by dsimp only [R1α, R1β]; rw [hidx_eq, hcoin_eq, hta_eq]
          rw [hidx_eq, hcoin_eq]
          congr 1
          have hR0h : R0βᴴ = R0β := (hR_hs _ _).1
          have hR1h : R1βᴴ = R1β :=
            by dsimp only [R1β]; split_ifs <;> first | simp | exact (hR_hs _ _).1
          have h10 : (R1β * R0β)ᴴ = R0β * R1β := by rw [Matrix.conjTranspose_mul, hR0h, hR1h]
          have h01 : (R0β * R1β)ᴴ = R1β * R0β := by rw [Matrix.conjTranspose_mul, hR0h, hR1h]
          dsimp only [Mα, Mβ]; rw [hR0_eq, hR1_eq]
          rcases bit_cases (β P_act.wSw) with hs | hs
          · have hαs : α P_act.wSw = 1 := by rw [hsw_opp, hs, zero_add]
            rw [ite_eq_right (by rw [hαs]; exact one_ne_zero), ite_eq_left hs]
            have h := congrFun (congrFun h01 (localIdx rSys α)) (localIdx rSys β)
            simpa [Matrix.conjTranspose_apply] using h
          · have hαs : α P_act.wSw = 0 := by rw [hsw_opp, hs, CharTwo.add_self_eq_zero]
            rw [ite_eq_left hαs, ite_eq_right (by rw [hs]; exact one_ne_zero)]
            have h := congrFun (congrFun h10 (localIdx rSys α)) (localIdx rSys β)
            simpa [Matrix.conjTranspose_apply] using h
        · have hsumL0 : (∑ l : Fin (2 ^ (2 * N)),
              Mα l (localIdx rSys (Function.update α P_act.wSw (α P_act.wSw + 1))) *
                ket (writeReg (Function.update α P_act.wSw (α P_act.wSw + 1)) rSys (basisBits (2 *
                  N) l)) b) = 0 :=
            Finset.sum_eq_zero fun l _ ↦ by
              have hne :
                b ≠ (basisBits _).symm (writeReg (Function.update α P_act.wSw (α P_act.wSw +
                1)) rSys (basisBits (2 * N) l)) := by
                intro heq; apply hmatch
                have hfun := congrArg (basisBits _) heq
                rw [Equiv.apply_symm_apply] at hfun
                constructor
                · intro q hqm hqs
                  have h1 := congrFun hfun q
                  rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                    hi⟩ ↦ hqm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)),
                    Function.update_of_ne hqs] at h1
                  exact h1.symm
                · have h1 := congrFun hfun P_act.wSw
                  rw [writeReg_apply_of_not_mem _ _ _ _ (hnot_sys P_act.wSw P_act.sw_mem_W),
                    Function.update_self] at h1
                  dsimp only [β]
                  rw [h1, add_assoc, CharTwo.add_self_eq_zero, add_zero]
              simp [ket, basisState, hne]
          have hsumR0 : (∑ l : Fin (2 ^ (2 * N)),
              Mβ l (localIdx rSys (Function.update β P_act.wSw (β P_act.wSw + 1))) *
                ket (writeReg (Function.update β P_act.wSw (β P_act.wSw + 1)) rSys (basisBits (2 *
                  N) l)) a) = 0 :=
            Finset.sum_eq_zero fun l _ ↦ by
              have hne :
                a ≠ (basisBits _).symm (writeReg (Function.update β P_act.wSw (β P_act.wSw +
                1)) rSys (basisBits (2 * N) l)) := by
                intro heq; apply hmatch
                have hfun := congrArg (basisBits _) heq
                rw [Equiv.apply_symm_apply] at hfun
                constructor
                · intro q hqm hqs
                  have h1 := congrFun hfun q
                  rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                    hi⟩ ↦ hqm ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)),
                    Function.update_of_ne hqs] at h1
                  exact h1
                · have h1 := congrFun hfun P_act.wSw
                  rw [writeReg_apply_of_not_mem _ _ _ _ (hnot_sys P_act.wSw P_act.sw_mem_W),
                    Function.update_self] at h1
                  exact h1
              simp [ket, basisState, hne]
          rw [hsumL0, hsumR0, star_zero, zero_mul, mul_zero]
  exact ⟨hherm, hsq⟩

/-- Active SELECT unitary `U_sel_active : Unitary (2 ^ (2 * N + mBlock))`. -/
noncomputable def selActiveUnitary {N M aleph beth : ℕ} (hN : 0 < N)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    Unitary (2 ^ (2 * N + thcBlockAncillasRaw N M aleph)) :=
  ⟨selActiveMat D, by
    have ⟨hh, hsq⟩ := selActiveMat_herm_and_sq hN D
    rw [Matrix.mem_unitaryGroup_iff']
    rw [Matrix.star_eq_conjTranspose, hh, hsq]⟩

/-- Full active block-encoding unitary `U_thc_active = V_AA⁻¹ * U_sel_active * V_AA`! -/
noncomputable def thcActiveUnitary {N M aleph beth : ℕ} (hN : 0 < N)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    Unitary (2 ^ (2 * N + thcBlockAncillasRaw N M aleph)) :=
  let P_act := activePrepRegs N M aleph
  let V :=
    prepFlatAAUnitary P_act (thcD N M) (aaAngleInt (thcD N M) (thcNFlat N M) (thcBCat beth))
    (thcBCat beth)
  V⁻¹ * selActiveUnitary hN D * V

/-- `thcActiveUnitary` is self-inverse / Hermitian (`Uᴴ = U`)! -/
theorem thcActiveUnitary_herm {N M aleph beth : ℕ} (hN : 0 < N)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    (thcActiveUnitary hN D).1ᴴ = (thcActiveUnitary hN D).1 := by
  unfold thcActiveUnitary
  dsimp only
  set V := prepFlatAAUnitary (activePrepRegs N M aleph) (thcD N M)
    (aaAngleInt (thcD N M) (thcNFlat N M) (thcBCat beth)) (thcBCat beth)
  have hVinv : V⁻¹.1 = V.1ᴴ := by rw [← Matrix.star_eq_conjTranspose, ← Unitary.coe_star]; rfl
  have hS : (selActiveUnitary hN D).1ᴴ = (selActiveUnitary hN D).1 :=
    (selActiveMat_herm_and_sq hN D).1
  simp only [Submonoid.coe_mul, Matrix.conjTranspose_mul, hVinv, Matrix.conjTranspose_conjTranspose,
    hS, Matrix.mul_assoc]

set_option maxHeartbeats 800000 in
-- Matrix entry expansion across PREPARE, SELECT, and PREPARE† layers.
/-- Modular helper: exact expansion of `(thcActiveUnitary hN D).1 a b` on the `|0⟩_{mBlock}`
subspace! -/
theorem thcActiveUnitary_entry_expand {N M aleph beth : ℕ} (hN : 0 < N)
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (D : THCPreparedData h1eMod chi zeta aleph beth)
    (a b : Fin (2 ^ (2 * N + thcBlockAncillasRaw N M aleph)))
    (hα0 : ∀ i, basisBits _ a (activeBlockReg N M aleph i) = 0)
    (hβ0 : ∀ i, basisBits _ b (activeBlockReg N M aleph i) = 0) :
    let d := thcD N M
    let nFlat := thcNFlat N M
    let bCat := thcBCat beth
    let a_sys := localIdx (activeSysReg N M aleph) (basisBits _ a)
    let b_sys := localIdx (activeSysReg N M aleph) (basisBits _ b)
    (thcActiveUnitary hN D).1 a b =
      (sqrtHalf ^ (nFlat + aleph + 3)) ^ 2 *
        ∑ x : Fin (2 ^ ((nFlat - 1) + 1)),
          star (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
            1) bCat) *
          (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
            1) bCat) *
          ∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
            if x.val < d then
              let R0 :=
                orbReflOp N (givensVec beth (D.anglesTable (D.effMu x.val j.val))) (bitFin2 σ)
              let R1 := if D.eff1b x.val j.val = 1 then 1
                        else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x.val j.val)))
                          (bitFin2 τ)
              bitSign (D.effSgn x.val j.val) *
                (if sw = 0 then R1 * R0 else R0 * R1) a_sys b_sys
            else
              bitSign sw * (if a_sys = b_sys then 1 else 0) := by
  intro d nFlat bCat a_sys b_sys
  let P_act := activePrepRegs N M aleph
  let rSys := activeSysReg N M aleph
  let rBlk := activeBlockReg N M aleph
  let V := prepFlatAAUnitary P_act d (aaAngleInt d nFlat bCat) bCat
  let αb := basisBits _ a
  let βb := basisBits _ b
  have hn_eq : (nFlat - 1) + 1 = nFlat := by have := thcNFlat_pos N M; omega
  have hd_le : d ≤ 2 ^ nFlat := thcD_le_two_pow_nFlat N M
  have hblk_to_prep : ∀ γ : BitAssignment (2 * N + thcBlockAncillasRaw N M aleph),
      (∀ i, γ (rBlk i) = 0) →
        (∀ i, γ (P_act.rIdx i) = 0) ∧ γ P_act.wOk = 0 ∧
        (∀ i, γ (P_act.rCoin i) = 0) ∧ γ P_act.wSigma = 0 ∧
        γ P_act.wTau = 0 ∧ γ P_act.wSw = 0 := fun γ hall ↦ by
    have hge : ∀ w : Wire (2 * N + thcBlockAncillasRaw N M aleph), 2 * N ≤ w.val → γ w = 0 :=
      fun w hw ↦ by
      have hlt : w.val - 2 * N < thcBlockAncillasRaw N M aleph := by have := w.isLt; omega
      have heq : rBlk ⟨w.val - 2 * N, hlt⟩ = w :=
        by apply Fin.ext; simp [rBlk, activeBlockReg]; omega
      rw [← heq]; exact hall _
    refine ⟨fun i ↦ hge _ (by simp [P_act, activePrepRegs, regSlice_apply]),
      hge _ (by simp [P_act, activePrepRegs, wireAt]),
      fun i ↦ hge _ (by simp [P_act, activePrepRegs, regSlice_apply]; omega),
      hge _ (by simp [P_act, activePrepRegs, wireAt]; omega),
      hge _ (by simp [P_act, activePrepRegs, wireAt]; omega),
      hge _ (by simp [P_act, activePrepRegs, wireAt]; omega)⟩
  have hαp := hblk_to_prep αb hα0
  have hβp := hblk_to_prep βb hβ0
  have hlhs_dot : (thcActiveUnitary hN D).1 a b =
      ∑ c, star ((V.1 *ᵥ ket αb) c) * (selActiveMat D *ᵥ (V.1 *ᵥ ket βb)) c := by
    have hVinv : V⁻¹.1 = V.1ᴴ := by rw [← Matrix.star_eq_conjTranspose, ← Unitary.coe_star]; rfl
    have h1 : (thcActiveUnitary hN D).1 a b = (V.1ᴴ * (selActiveMat D * V.1)) a b := by
      unfold thcActiveUnitary
      simp only [Submonoid.coe_mul, Matrix.mul_assoc]
      change (V⁻¹.1 * (selActiveMat D * V.1)) a b = _
      rw [hVinv]
    rw [h1, Matrix.mul_apply]
    refine Finset.sum_congr rfl fun c _ ↦ ?_
    have hL : V.1ᴴ a c = star ((V.1 *ᵥ ket αb) c) := by
      rw [Matrix.conjTranspose_apply, ket, basisState, Matrix.mulVec_single_one, Matrix.col_apply]
      simp only [αb, Equiv.symm_apply_apply]
    have hR : (selActiveMat D * V.1) c b = (selActiveMat D *ᵥ (V.1 *ᵥ ket βb)) c := by
      rw [Matrix.mulVec_mulVec, ket, basisState, Matrix.mulVec_single_one, Matrix.col_apply]
      simp only [βb, Equiv.symm_apply_apply]
    rw [hL, hR]
  rw [hlhs_dot]
  have hd_le' : d ≤ 2 ^ ((thcNFlat N M - 1) + 1) := by simpa [nFlat, hn_eq] using hd_le
  have hVα := ket_prepFlatAA_zero P_act d hd_le' αb
    hαp.1 hαp.2.1 hαp.2.2.1 hαp.2.2.2.1 hαp.2.2.2.2.1 hαp.2.2.2.2.2 (bCat := bCat)
  have hVβ := ket_prepFlatAA_zero P_act d hd_le' βb
    hβp.1 hβp.2.1 hβp.2.2.1 hβp.2.2.2.1 hβp.2.2.2.2.1 hβp.2.2.2.2.2 (bCat := bCat)
  have hnot_sys : ∀ w, w ∈ P_act.wPrep → w ∉ Set.range rSys.wires := fun w hw ⟨i, hi⟩ ↦
    activeSysReg_disjoint_prep N M aleph w hw ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)
  have hdot_ket : ∀ (v : Fin (2 ^ (2 * N + thcBlockAncillasRaw N M aleph)) → ℂ)
      (γ : BitAssignment (2 * N + thcBlockAncillasRaw N M aleph)),
      (∑ c, star (ket γ c) * v c) = v ((basisBits _).symm γ) := fun v γ ↦ by
    rw [Finset.sum_eq_single ((basisBits _).symm γ)]
    · simp [ket, basisState]
    · intro c _ hc; simp [ket, basisState, hc]
    · simp
  have heval_pt : ∀ (x : Fin (2 ^ ((nFlat - 1) + 1))) (j : Fin (2 ^ aleph)) (σ τ sw : ZMod 2),
      (selActiveMat D *ᵥ (V.1 *ᵥ ket βb))
        ((basisBits _).symm (writePrepState P_act αb x (if x.val < d then 1 else 0) j σ τ sw)) =
      sqrtHalf ^ (nFlat + aleph + 3) *
        (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
          1) bCat) *
        (if x.val < d then
          let R0 := orbReflOp N (givensVec beth (D.anglesTable (D.effMu x.val j.val))) (bitFin2 σ)
          let R1 := if D.eff1b x.val j.val = 1 then 1
                    else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x.val j.val)))
                      (bitFin2 τ)
          bitSign (D.effSgn x.val j.val) *
            (if sw = 0 then R0 * R1 else R1 * R0) a_sys b_sys
        else
          bitSign sw * (if a_sys = b_sys then 1 else 0)) := fun x j σ τ sw ↦ by
    have hVβ' : V.1 *ᵥ ket βb = (sqrtHalf ^ (nFlat + aleph + 3)) •
        ∑ x' : Fin (2 ^ ((nFlat - 1) + 1)),
          (if x'.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
            1) bCat) •
          ∑ j' : Fin (2 ^ aleph), ∑ σ' : ZMod 2, ∑ τ' : ZMod 2, ∑ sw' : ZMod 2,
            ket (writePrepState P_act βb x' (if x'.val < d then 1 else 0) j' σ' τ' sw') := by
      have hVeq : V = prepFlatAAUnitary P_act d (aaAngleInt d ((thcNFlat N M - 1) + 1) bCat) bCat :=
        by
        dsimp only [V]; congr 2; exact hn_eq.symm
      rw [hVeq, hVβ]; congr 2; exact congrArg (· + aleph + 3) hn_eq
    rw [hVβ', Matrix.mulVec_smul, Pi.smul_apply, smul_eq_mul, mul_assoc]
    congr 1
    simp only [Matrix.mulVec_sum, Matrix.mulVec_smul, Finset.sum_apply, Pi.smul_apply, smul_eq_mul,
      selActiveMat_mulVec_ket]
    set target := writePrepState P_act αb x (if x.val < d then 1 else 0) j σ τ sw
    have hwp_idx : ∀ γ x' ok' j' σ' τ' sw',
        regNat P_act.rIdx (writePrepState P_act γ x' ok' j' σ' τ' sw') = x'.val :=
          fun γ x' ok' j' σ' τ' sw' ↦ by
      unfold regNat localIdx; congr 1
      have hf : (fun i ↦
        writePrepState P_act γ x' ok' j' σ' τ' sw' (P_act.rIdx i)) = basisBits _ x' := by
        funext i; unfold writePrepState
        rw [Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _
          (P_act.ht_idx i) P_act.ht_sw (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ (P_act.ht_idx i) P_act.ht_tau
            (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _
            (P_act.ht_idx i) P_act.ht_sigma (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ (P_act.ht_idx i) P_act.ht_ok
            (by decide)),
          writeReg_apply_of_not_mem _ _ _ _ (fun ⟨k, hk⟩ ↦
            THCSelectRegs.ne_of_tag P_act.tag _ _ (P_act.ht_coin k) (P_act.ht_idx i)
              (by decide) hk),
          writeReg_apply_reg]
      rw [hf, Equiv.symm_apply_apply]
    have hwp_coin : ∀ γ x' ok' j' σ' τ' sw',
        regNat P_act.rCoin (writePrepState P_act γ x' ok' j' σ' τ' sw') = j'.val :=
          fun γ x' ok' j' σ' τ' sw' ↦ by
      unfold regNat localIdx; congr 1
      have hf : (fun i ↦
        writePrepState P_act γ x' ok' j' σ' τ' sw' (P_act.rCoin i)) = basisBits _ j' := by
        funext i; unfold writePrepState
        rw [Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _
          (P_act.ht_coin i) P_act.ht_sw (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _
            (P_act.ht_coin i) P_act.ht_tau (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _
            (P_act.ht_coin i) P_act.ht_sigma (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ (P_act.ht_coin i) P_act.ht_ok
            (by decide)),
          writeReg_apply_reg]
      rw [hf, Equiv.symm_apply_apply]
    have hwp_ok : ∀ γ x' ok' j' σ' τ' sw',
      writePrepState P_act γ x' ok' j' σ' τ' sw' P_act.wOk = ok' :=
      fun γ x' ok' j' σ' τ' sw' ↦ by
        unfold writePrepState
        rw [Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_ok P_act.ht_sw
          (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_ok P_act.ht_tau
            (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_ok P_act.ht_sigma
            (by decide)),
          Function.update_self]
    have hwp_sg : ∀ γ x' ok' j' σ' τ' sw',
      writePrepState P_act γ x' ok' j' σ' τ' sw' P_act.wSigma = σ' :=
      fun γ x' ok' j' σ' τ' sw' ↦ by
        unfold writePrepState
        rw [Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_sigma P_act.ht_sw
          (by decide)),
          Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_sigma P_act.ht_tau
            (by decide)),
          Function.update_self]
    have hwp_ta : ∀ γ x' ok' j' σ' τ' sw',
      writePrepState P_act γ x' ok' j' σ' τ' sw' P_act.wTau = τ' :=
      fun γ x' ok' j' σ' τ' sw' ↦ by
        unfold writePrepState
        rw [Function.update_of_ne (THCSelectRegs.ne_of_tag P_act.tag _ _ P_act.ht_tau P_act.ht_sw
          (by decide)),
          Function.update_self]
    have hwp_sw : ∀ γ x' ok' j' σ' τ' sw',
      writePrepState P_act γ x' ok' j' σ' τ' sw' P_act.wSw = sw' :=
      fun γ x' ok' j' σ' τ' sw' ↦ by unfold writePrepState; rw [Function.update_self]
    have hwp_sys : ∀ γ x' ok' j' σ' τ' sw',
        localIdx rSys (writePrepState P_act γ x' ok' j' σ' τ' sw') = localIdx rSys γ :=
      fun γ x' ok' j' σ' τ' sw' ↦ by
        unfold localIdx; congr 1; funext i; unfold writePrepState
        rw [Function.update_of_ne (fun h ↦ hnot_sys P_act.wSw P_act.sw_mem_W ⟨i, h⟩),
          Function.update_of_ne (fun h ↦ hnot_sys P_act.wTau P_act.tau_mem_W ⟨i, h⟩),
          Function.update_of_ne (fun h ↦ hnot_sys P_act.wSigma P_act.sigma_mem_W ⟨i, h⟩),
          Function.update_of_ne (fun h ↦ hnot_sys P_act.wOk P_act.ok_mem_W ⟨i, h⟩),
          writeReg_apply_of_not_mem _ _ _ _ (fun ⟨k,
            hk⟩ ↦ hnot_sys (P_act.rCoin k) (P_act.coin_mem_W k) ⟨i, hk.symm⟩),
          writeReg_apply_of_not_mem _ _ _ _ (fun ⟨k,
            hk⟩ ↦ hnot_sys (P_act.rIdx k) (P_act.idx_mem_W k) ⟨i, hk.symm⟩)]
    have hwp_upd_sw : ∀ γ x' ok' j' σ' τ' sw' sw2,
        Function.update (writePrepState P_act γ x' ok' j' σ' τ' sw') P_act.wSw sw2 =
          writePrepState P_act γ x' ok' j' σ' τ' sw2 := fun γ x' ok' j' σ' τ' sw' sw2 ↦ by
      unfold writePrepState; rw [Function.update_idem]
    have hsel_pt : ∀ x' j' σ' τ' sw',
        selActiveKet D (writePrepState P_act βb x' (if x'.val < d then 1 else 0) j' σ' τ' sw')
          ((basisBits _).symm target) =
        if x' = x ∧ j' = j ∧ σ' = σ ∧ τ' = τ then
          if x.val < d then
            if sw' = sw + 1 then
              let R0 :=
                orbReflOp N (givensVec beth (D.anglesTable (D.effMu x.val j.val))) (bitFin2 σ)
              let R1 := if D.eff1b x.val j.val = 1 then 1
                        else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x.val j.val)))
                          (bitFin2 τ)
              bitSign (D.effSgn x.val j.val) * (if sw = 0 then R0 * R1 else R1 * R0) a_sys b_sys
            else 0
          else
            if sw' = sw then bitSign sw * (if a_sys = b_sys then 1 else 0) else 0
        else 0 := fun x' j' σ' τ' sw' ↦ by
      unfold selActiveKet; dsimp only
      rw [hwp_ok, hwp_idx, hwp_coin, hwp_sg, hwp_ta, hwp_sw, hwp_upd_sw]
      by_cases hx' : x'.val < d
      · rw [ite_eq_left hx', ite_eq_right one_ne_zero, Pi.smul_apply, smul_eq_mul,
          embedMatrix_mulVec_ket, Finset.sum_apply,
          show activeSysReg N M aleph = rSys from rfl]
        have hloc' : localIdx rSys (writePrepState P_act βb x' 1 j' σ' τ' (sw' + 1)) = b_sys :=
          hwp_sys _ _ _ _ _ _ _
        rw [hloc']
        set R0' := orbReflOp N (givensVec beth (D.anglesTable (D.effMu x'.val j'.val))) (bitFin2 σ')
        set R1' := if D.eff1b x'.val j'.val = 1 then 1
                   else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x'.val j'.val)))
                     (bitFin2 τ')
        set M' : Operator (2 ^ (2 * N)) := if sw' = 0 then R1' * R0' else R0' * R1'
        by_cases hall : x' = x ∧ j' = j ∧ σ' = σ ∧ τ' = τ ∧ sw' + 1 = sw
        · rcases hall with ⟨rfl, rfl, rfl, rfl, hsw_eq⟩
          have hsw' : sw' = sw + 1 :=
            by rw [← hsw_eq, add_assoc, CharTwo.add_self_eq_zero, add_zero]
          rw [ite_eq_left ⟨rfl, rfl, rfl, rfl⟩, ite_eq_left hx', ite_eq_left hsw']
          have hwr_t :
            writeReg (writePrepState P_act βb x' 1 j' σ' τ' sw) rSys (basisBits (2 * N) a_sys) =
            target := by
            funext q
            by_cases hlt : q.val < 2 * N
            · have hq : q = rSys ⟨q.val, hlt⟩ := by apply Fin.ext; simp [rSys, activeSysReg]
              rw [hq, writeReg_apply_reg]
              have hts :=
                congrFun (congrArg (basisBits (2 * N)) (hwp_sys αb x' (if x'.val <
                d then 1 else 0) j' σ' τ' sw)) ⟨q.val, hlt⟩
              simpa [target, a_sys, localIdx] using hts.symm
            · have hnot : q ∉ Set.range rSys.wires := fun ⟨i, hi⟩ ↦ by
                have := congrArg Fin.val hi; simp [rSys, activeSysReg] at this; omega
              rw [writeReg_apply_of_not_mem _ _ _ _ hnot]
              dsimp only [target]
              rw [ite_eq_left hx']
              unfold writePrepState
              by_cases h1 : q = P_act.wSw; · simp [h1]
              rw [Function.update_of_ne h1, Function.update_of_ne h1]
              by_cases h2 : q = P_act.wTau; · simp [h2]
              rw [Function.update_of_ne h2, Function.update_of_ne h2]
              by_cases h3 : q = P_act.wSigma; · simp [h3]
              rw [Function.update_of_ne h3, Function.update_of_ne h3]
              by_cases h4 : q = P_act.wOk; · simp [h4]
              rw [Function.update_of_ne h4, Function.update_of_ne h4]
              by_cases h5 : q ∈ P_act.rCoin.image
              · rw [QRegister.mem_image] at h5; rcases h5 with ⟨i, rfl⟩;
                rw [writeReg_apply_reg, writeReg_apply_reg]
              rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                hi⟩ ↦ h5 ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)),
                writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                  hi⟩ ↦ h5 ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))]
              by_cases h6 : q ∈ P_act.rIdx.image
              · rw [QRegister.mem_image] at h6; rcases h6 with ⟨i, rfl⟩;
                rw [writeReg_apply_reg, writeReg_apply_reg]
              rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                hi⟩ ↦ h6 ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)),
                writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                  hi⟩ ↦ h6 ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))]
              have hltb : q.val - 2 * N < thcBlockAncillasRaw N M aleph := by have := q.isLt; omega
              have hqblk : q = rBlk ⟨q.val - 2 * N, hltb⟩ :=
                by apply Fin.ext; simp [rBlk, activeBlockReg]; omega
              rw [hqblk]; dsimp only [βb, αb, rBlk]; rw [hβ0 _, hα0 _]
          rw [Finset.sum_eq_single a_sys]
          · rw [hsw_eq, hwr_t];
            simp only [Pi.smul_apply, smul_eq_mul, ket, basisState, Pi.single_apply, ↓reduceIte,
              mul_one]
            congr 1; dsimp only [M', R0', R1']
            rcases bit_cases sw with hs | hs
            · simp [hsw', hs, zero_add, one_ne_zero]
            · simp [hsw', hs, one_ne_zero, CharTwo.add_self_eq_zero]
          · intro l _ hl
            have hne :
              (basisBits _).symm target ≠
              (basisBits _).symm (writeReg (writePrepState P_act βb x' 1 j' σ' τ' (sw' +
              1)) rSys (basisBits (2 * N) l)) := by
              intro heq; apply hl; apply (basisBits (2 * N)).injective; funext i
              have h1 := congrFun ((basisBits _).symm.injective heq) (rSys i)
              rw [writeReg_apply_reg] at h1
              have hts :=
                congrFun (congrArg (basisBits (2 * N)) (hwp_sys αb x' (if x'.val <
                d then 1 else 0) j' σ' τ' sw)) i
              rw [← h1]; simpa [target, a_sys, localIdx] using hts
            simp [ket, basisState, hne]
          · simp
        · have hsum0 : (∑ l : Fin (2 ^ (2 * N)),
              (M' l b_sys •
                ket (writeReg (writePrepState P_act βb x' 1 j' σ' τ' (sw' + 1)) rSys (basisBits (2 *
                  N) l)))
                ((basisBits _).symm target)) = 0 :=
            Finset.sum_eq_zero fun l _ ↦ by
              have hne :
                (basisBits _).symm target ≠
                (basisBits _).symm (writeReg (writePrepState P_act βb x' 1 j' σ' τ' (sw' +
                1)) rSys (basisBits (2 * N) l)) := by
                intro heq; apply hall
                have hfun := (basisBits _).symm.injective heq
                have heq_w : ∀ w,
                  w ∈ P_act.wPrep → target w = writePrepState P_act βb x' 1 j' σ' τ' (sw' + 1) w :=
                  fun w hw ↦ by
                  have := congrFun hfun w;
                  rwa [writeReg_apply_of_not_mem _ _ _ _ (hnot_sys w hw)] at this
                have hx_eq : x' = x := Fin.ext (by
                  have h1 := hwp_idx αb x (if x.val < d then 1 else 0) j σ τ sw
                  have h2 := hwp_idx βb x' 1 j' σ' τ' (sw' + 1)
                  have hreg :
                    regNat P_act.rIdx target =
                    regNat P_act.rIdx (writePrepState P_act βb x' 1 j' σ' τ' (sw' + 1)) :=
                    congrArg Fin.val (congrArg (basisBits (thcNFlat N M - 1 + 1)).symm
                      (funext fun i ↦ heq_w (P_act.rIdx i) (P_act.idx_mem_W i)))
                  dsimp only [target] at hreg; rw [← h1, ← h2, hreg])
                have hj_eq : j' = j := Fin.ext (by
                  have h1 := hwp_coin αb x (if x.val < d then 1 else 0) j σ τ sw
                  have h2 := hwp_coin βb x' 1 j' σ' τ' (sw' + 1)
                  have hreg :
                    regNat P_act.rCoin target =
                    regNat P_act.rCoin (writePrepState P_act βb x' 1 j' σ' τ' (sw' + 1)) :=
                    congrArg Fin.val (congrArg (basisBits aleph).symm
                      (funext fun i ↦ heq_w (P_act.rCoin i) (P_act.coin_mem_W i)))
                  dsimp only [target] at hreg; rw [← h1, ← h2, hreg])
                have hsg_eq : σ' = σ := by
                  have h1 := heq_w P_act.wSigma P_act.sigma_mem_W
                  dsimp only [target] at h1; rw [hwp_sg, hwp_sg] at h1; exact h1.symm
                have hta_eq : τ' = τ := by
                  have h1 := heq_w P_act.wTau P_act.tau_mem_W
                  dsimp only [target] at h1; rw [hwp_ta, hwp_ta] at h1; exact h1.symm
                have hsw_eq : sw' + 1 = sw := by
                  have h1 := heq_w P_act.wSw P_act.sw_mem_W
                  dsimp only [target] at h1; rw [hwp_sw, hwp_sw] at h1; exact h1.symm
                exact ⟨hx_eq, hj_eq, hsg_eq, hta_eq, hsw_eq⟩
              simp [ket, basisState, hne]
          change bitSign (D.effSgn x'.val j'.val) *
              (∑ l : Fin (2 ^ (2 * N)),
                (M' l b_sys •
                  ket (writeReg (writePrepState P_act βb x' 1 j' σ' τ' (sw' +
                    1)) rSys (basisBits (2 * N) l)))
                  ((basisBits _).symm target)) = _
          rw [hsum0, mul_zero]
          by_cases hc : x' = x ∧ j' = j ∧ σ' = σ ∧ τ' = τ
          · rcases hc with ⟨rfl, rfl, rfl, rfl⟩
            rw [ite_eq_left ⟨rfl, rfl, rfl, rfl⟩, ite_eq_left hx']
            have hne_sw : sw' ≠ sw + 1 :=
              fun h ↦ hall ⟨rfl, rfl, rfl, rfl, by rw [h, add_assoc, CharTwo.add_self_eq_zero,
              add_zero]⟩
            rw [ite_eq_right hne_sw]
          · rw [ite_eq_right hc]
      · rw [ite_eq_right hx', ite_eq_left rfl, Pi.smul_apply, smul_eq_mul]
        by_cases hall : x' = x ∧ j' = j ∧ σ' = σ ∧ τ' = τ ∧ sw' = sw
        · rcases hall with ⟨rfl, rfl, rfl, rfl, rfl⟩
          rw [ite_eq_left ⟨rfl, rfl, rfl, rfl⟩, ite_eq_right hx', ite_eq_left rfl]
          congr 1
          by_cases hab_sys : a_sys = b_sys
          · rw [ite_eq_left hab_sys]
            have hteq : target = writePrepState P_act βb x' 0 j' σ' τ' sw' := by
              funext q
              by_cases hlt : q.val < 2 * N
              · have hq : q = rSys ⟨q.val, hlt⟩ := by apply Fin.ext; simp [rSys, activeSysReg]
                have haq :=
                  congrFun (congrArg (basisBits (2 * N)) (hwp_sys αb x' (if x'.val <
                  d then 1 else 0) j' σ' τ' sw')) ⟨q.val, hlt⟩
                have hbq :=
                  congrFun (congrArg (basisBits (2 * N)) (hwp_sys βb x' 0 j' σ' τ' sw')) ⟨q.val,
                  hlt⟩
                rw [hq]; simp only [localIdx, Equiv.apply_symm_apply] at haq hbq
                dsimp only [target]
                rw [haq, hbq]
                simpa [a_sys, b_sys, rSys,
                  localIdx] using congrFun (congrArg (basisBits (2 * N)) hab_sys) ⟨q.val, hlt⟩
              · dsimp only [target]; rw [ite_eq_right hx']; unfold writePrepState
                by_cases h1 : q = P_act.wSw; · simp [h1]
                rw [Function.update_of_ne h1, Function.update_of_ne h1]
                by_cases h2 : q = P_act.wTau; · simp [h2]
                rw [Function.update_of_ne h2, Function.update_of_ne h2]
                by_cases h3 : q = P_act.wSigma; · simp [h3]
                rw [Function.update_of_ne h3, Function.update_of_ne h3]
                by_cases h4 : q = P_act.wOk; · simp [h4]
                rw [Function.update_of_ne h4, Function.update_of_ne h4]
                by_cases h5 : q ∈ P_act.rCoin.image
                · rw [QRegister.mem_image] at h5; rcases h5 with ⟨i, rfl⟩;
                  rw [writeReg_apply_reg, writeReg_apply_reg]
                rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                  hi⟩ ↦ h5 ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)),
                  writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                    hi⟩ ↦ h5 ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))]
                by_cases h6 : q ∈ P_act.rIdx.image
                · rw [QRegister.mem_image] at h6; rcases h6 with ⟨i, rfl⟩;
                  rw [writeReg_apply_reg, writeReg_apply_reg]
                rw [writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                  hi⟩ ↦ h6 ((QRegister.mem_image _ _).mpr ⟨i, hi⟩)),
                  writeReg_apply_of_not_mem _ _ _ _ (fun ⟨i,
                    hi⟩ ↦ h6 ((QRegister.mem_image _ _).mpr ⟨i, hi⟩))]
                have hltb : q.val - 2 * N < thcBlockAncillasRaw N M aleph := by
                  have := q.isLt; omega
                have hqblk : q = rBlk ⟨q.val - 2 * N, hltb⟩ :=
                  by apply Fin.ext; simp [rBlk, activeBlockReg]; omega
                rw [hqblk]; dsimp only [αb, βb, rBlk]; rw [hα0 _, hβ0 _]
            rw [hteq]; simp [ket, basisState]
          · rw [ite_eq_right hab_sys]
            have hne :
              (basisBits _).symm target ≠
              (basisBits _).symm (writePrepState P_act βb x' 0 j' σ' τ' sw') := by
              intro heq; apply hab_sys
              have hfun := (basisBits _).symm.injective heq
              dsimp only [a_sys, b_sys]
              rw [show activeSysReg N M aleph = rSys from rfl,
                ← hwp_sys αb x' (if x'.val < d then 1 else 0) j' σ' τ' sw',
                ← hwp_sys βb x' 0 j' σ' τ' sw']
              dsimp only [target] at hfun; rw [hfun]
            simp [ket, basisState, hne]
        · have hne :
            (basisBits _).symm target ≠
            (basisBits _).symm (writePrepState P_act βb x' 0 j' σ' τ' sw') := by
            intro heq; apply hall
            have hfun := (basisBits _).symm.injective heq
            have hx_eq : x' = x := Fin.ext (by
              have h1 := hwp_idx αb x (if x.val < d then 1 else 0) j σ τ sw
              have h2 := hwp_idx βb x' 0 j' σ' τ' sw'
              dsimp only [target] at hfun; rw [hfun] at h1; exact h2.symm.trans h1)
            have hj_eq : j' = j := Fin.ext (by
              have h1 := hwp_coin αb x (if x.val < d then 1 else 0) j σ τ sw
              have h2 := hwp_coin βb x' 0 j' σ' τ' sw'
              dsimp only [target] at hfun; rw [hfun] at h1; exact h2.symm.trans h1)
            have hsg_eq : σ' = σ := by
              have h1 := hwp_sg αb x (if x.val < d then 1 else 0) j σ τ sw
              have h2 := hwp_sg βb x' 0 j' σ' τ' sw'
              dsimp only [target] at hfun; rw [hfun] at h1; exact h2.symm.trans h1
            have hta_eq : τ' = τ := by
              have h1 := hwp_ta αb x (if x.val < d then 1 else 0) j σ τ sw
              have h2 := hwp_ta βb x' 0 j' σ' τ' sw'
              dsimp only [target] at hfun; rw [hfun] at h1; exact h2.symm.trans h1
            have hsw_eq : sw' = sw := by
              have h1 := hwp_sw αb x (if x.val < d then 1 else 0) j σ τ sw
              have h2 := hwp_sw βb x' 0 j' σ' τ' sw'
              dsimp only [target] at hfun; rw [hfun] at h1; exact h2.symm.trans h1
            exact ⟨hx_eq, hj_eq, hsg_eq, hta_eq, hsw_eq⟩
          simp only [ket, basisState, Pi.single_apply, hne, ↓reduceIte, mul_zero]
          by_cases hc : x' = x ∧ j' = j ∧ σ' = σ ∧ τ' = τ
          · rcases hc with ⟨rfl, rfl, rfl, rfl⟩
            rw [ite_eq_left ⟨rfl, rfl, rfl, rfl⟩, ite_eq_right hx', ite_eq_right (fun h ↦ hall ⟨rfl,
              rfl, rfl, rfl, h⟩)]
          · rw [ite_eq_right hc]
    simp_rw [hsel_pt]
    rw [Finset.sum_eq_single x]
    · congr 1
      rw [Finset.sum_eq_single j]
      · rw [Finset.sum_eq_single σ]
        · rw [Finset.sum_eq_single τ]
          · by_cases hx : x.val < d
            · simp only [true_and, hx, ↓reduceIte]
              rw [Finset.sum_eq_single (sw + 1)]
              · simp
              · intro sw' _ hne; simp [hne]
              · simp
            · simp only [true_and, hx, ↓reduceIte]
              rw [Finset.sum_eq_single sw]
              · simp
              · intro sw' _ hne; simp [hne]
              · simp
          · intro τ' _ hne; simp [hne]
          · simp
        · intro σ' _ hne; simp [hne]
        · simp
      · intro j' _ hne; simp [hne]
      · simp
    · intro x' _ hne; simp [hne]
    · simp
  rw [show V.1 *ᵥ ket αb = (sqrtHalf ^ (nFlat + aleph + 3)) •
      ∑ x : Fin (2 ^ ((nFlat - 1) + 1)),
        (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
          1) bCat) •
        ∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
          ket (writePrepState P_act αb x (if x.val < d then 1 else 0) j σ τ sw) by
    have hVeq : V = prepFlatAAUnitary P_act d (aaAngleInt d ((thcNFlat N M - 1) + 1) bCat) bCat :=
      by
      dsimp only [V]; congr 2; exact hn_eq.symm
    rw [hVeq, hVα]; congr 2; exact congrArg (· + aleph + 3) hn_eq]
  simp only [Pi.smul_apply, Finset.sum_apply, smul_eq_mul, star_mul', star_sum]
  have hsh_star' : star (sqrtHalf ^ (nFlat + aleph + 3)) = sqrtHalf ^ (nFlat + aleph + 3) := by
    rw [star_pow]; congr 1; dsimp [sqrtHalf]; simp
  rw [hsh_star']
  have hinner_dot : ∀ x : Fin (2 ^ ((nFlat - 1) + 1)),
      (∑ c, (∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
          star (ket (writePrepState P_act αb x (if x.val < d then 1 else 0) j σ τ sw) c)) *
        (selActiveMat D *ᵥ (V.1 *ᵥ ket βb)) c) =
      ∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
        (selActiveMat D *ᵥ (V.1 *ᵥ ket βb))
          ((basisBits _).symm (writePrepState P_act αb x (if x.val < d then 1 else 0) j σ τ sw)) :=
            fun x ↦ by
    simp_rw [Finset.sum_mul]
    rw [Finset.sum_comm]; refine Finset.sum_congr rfl fun j _ ↦ ?_
    rw [Finset.sum_comm]; refine Finset.sum_congr rfl fun σ _ ↦ ?_
    rw [Finset.sum_comm]; refine Finset.sum_congr rfl fun τ _ ↦ ?_
    rw [Finset.sum_comm]; refine Finset.sum_congr rfl fun sw _ ↦ ?_
    exact hdot_ket _ _
  simp_rw [mul_assoc, ← Finset.mul_sum, Finset.sum_mul, mul_assoc]
  rw [sq, mul_assoc]
  apply congrArg (sqrtHalf ^ (nFlat + aleph + 3) * ·)
  rw [Finset.sum_comm, Finset.mul_sum]
  refine Finset.sum_congr rfl fun x _ ↦ ?_
  rw [← Finset.mul_sum, hinner_dot x]
  simp_rw [heval_pt]
  have hpull : ∀ f : Fin (2 ^ aleph) → ZMod 2 → ZMod 2 → ZMod 2 → ℂ,
      (∑ j, ∑ σ, ∑ τ, ∑ sw, (sqrtHalf ^ (nFlat + aleph + 3) *
        (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
          1) bCat)) * f j σ τ sw) =
      (sqrtHalf ^ (nFlat + aleph + 3) *
        (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
          1) bCat)) *
        (∑ j, ∑ σ, ∑ τ, ∑ sw, f j σ τ sw) := fun f ↦ by
    simp_rw [← Finset.mul_sum]
  rw [hpull]
  have hreord : ∀ (A B C S : ℂ), A * ((B * C) * S) = B * (A * (C * S)) := fun _ _ _ _ ↦ by ring
  rw [hreord]
  apply congrArg (sqrtHalf ^ (nFlat + aleph + 3) * ·)
  apply congrArg (star (if x.val < d then aaGoodAmp d ((nFlat - 1) +
    1) bCat else aaBadAmp d ((nFlat - 1) + 1) bCat) * ·)
  apply congrArg ((if x.val < d then aaGoodAmp d ((nFlat - 1) +
    1) bCat else aaBadAmp d ((nFlat - 1) + 1) bCat) * ·)
  refine Finset.sum_congr rfl fun j _ ↦ Finset.sum_congr rfl fun σ _ ↦
    Finset.sum_congr rfl fun τ _ ↦ ?_
  rw [show (Finset.univ : Finset (ZMod 2)) = {0, 1} by decide, Finset.sum_pair zero_ne_one,
    Finset.sum_pair zero_ne_one]
  by_cases hx : x.val < d
  · simp only [hx, ↓reduceIte, one_ne_zero]; ring
  · simp [hx]

set_option maxHeartbeats 600000 in
-- Alias-table recombination and Jordan-Wigner Hamiltonian identity.
/-- **MASTER BLOCK-ENCODING THEOREM:**
`thcActiveUnitary` is a self-inverse `(lamRep / p_ok, mBlock)`-qubitized block encoding of
`thcHamRaw - offset • 1` with ZERO synthesis error (`0` approximation error)! -/
theorem isQubitizedBlockEncoding_thcActiveUnitary {N M aleph beth : ℕ}
    {h1eMod : Matrix (Fin N) (Fin N) ℝ} {chi : Fin M → Fin N → ℝ} {zeta : Matrix (Fin M) (Fin M) ℝ}
    (hzeta : zeta.IsSymm) (hN : 0 < N)
    (D : THCPreparedData h1eMod chi zeta aleph beth) :
    let d := thcD N M
    let nFlat := thcNFlat N M
    let bCat := thcBCat beth
    let p_ok := aaSuccessProb d nFlat bCat
    let α := D.lamRep / p_ok
    let P_blk := (activeBlockReg N M aleph).basisOutcomeProjector 0
    let sysH := (activeSysReg N M aleph).embedMatrix
      (thcHamRaw h1eMod chi zeta - (D.offset : ℂ) • (1 : Operator (2 ^ (2 * N))))
    0 < α ∧ (thcActiveUnitary hN D).1ᴴ = (thcActiveUnitary hN D).1 ∧
      P_blk * (thcActiveUnitary hN D).1 * P_blk = (α : ℂ)⁻¹ • (P_blk * sysH * P_blk) := by
  intro d nFlat bCat p_ok α P_blk sysH
  have hd_pos : 0 < d := by unfold d thcD; omega
  have hd_le : d ≤ 2 ^ nFlat := thcD_le_two_pow_nFlat N M
  have hd_half : 2 ^ nFlat ≤ 2 * d := two_pow_nFlat_le_two_mul_thcD hN
  have hb_ge : 16 ≤ bCat := thcBCat_ge beth
  have hpok_pos : 0 < p_ok := aaSuccessProb_pos d nFlat bCat hd_pos hd_le hd_half hb_ge
  have hα_pos : 0 < α := div_pos D.hlam_pos hpok_pos
  refine ⟨hα_pos, thcActiveUnitary_herm hN D, ?_⟩
  let rSys := activeSysReg N M aleph
  let rBlk := activeBlockReg N M aleph
  have hn_eq : (nFlat - 1) + 1 = nFlat := by have := thcNFlat_pos N M; omega
  ext a b
  let αb := basisBits _ a
  let βb := basisBits _ b
  have hP_entry : ∀ (Mat : Operator (2 ^ (2 * N + thcBlockAncillasRaw N M aleph))),
      (P_blk * Mat * P_blk) a b =
        if (∀ i, αb (rBlk i) = 0) ∧ (∀ i, βb (rBlk i) = 0) then Mat a b else 0 := fun Mat ↦ by
    have h1 : (P_blk * Mat * P_blk) a b = (P_blk *ᵥ (Mat *ᵥ (P_blk *ᵥ ket βb))) a := by
      rw [Matrix.mulVec_mulVec, Matrix.mulVec_mulVec]
      simp [ket, basisState, βb, Matrix.col_apply]
    rw [h1, show P_blk = rBlk.basisOutcomeProjector 0 from rfl, ket_reg_projector_zero]
    by_cases hβ0 : ∀ i, βb (rBlk i) = 0
    · rw [ite_eq_left hβ0]
      have hproj_a : ∀ v : Fin _ → ℂ, (rBlk.basisOutcomeProjector 0 *ᵥ v) a = if ∀ i,
        αb (rBlk i) = 0 then v a else 0 := fun v ↦ by
        change ∑ c, rBlk.basisOutcomeProjector 0 a c * v c = _
        have hdiag : ∀ c, rBlk.basisOutcomeProjector 0 a c = if c = a ∧ ∀ i,
          αb (rBlk i) = 0 then 1 else 0 := fun c ↦ by
          have hk := congrFun (ket_reg_projector_zero rBlk (basisBits _ c)) a
          rw [← single_eq_ket, Matrix.mulVec_single_one, Matrix.col_apply] at hk
          rw [hk]
          by_cases hc : ∀ i, basisBits _ c (rBlk i) = 0
          · rw [ite_eq_left hc]; simp only [Pi.single_apply]
            by_cases hca : a = c
            · subst hca; simp [αb, hc]
            · simp [hca, Ne.symm hca]
          · rw [ite_eq_right hc]; simp only [Pi.zero_apply]
            by_cases hca : c = a
            · subst hca; simp [αb, hc]
            · simp [hca]
        simp_rw [hdiag]
        by_cases hα0 : ∀ i, αb (rBlk i) = 0 <;> simp [hα0]
      rw [hproj_a]
      by_cases hα0 : ∀ i, αb (rBlk i) = 0
      · rw [ite_eq_left hα0, ite_eq_left ⟨hα0, hβ0⟩]
        simp [ket, basisState, βb, Matrix.col_apply]
      · rw [ite_eq_right hα0, ite_eq_right (fun h ↦ hα0 h.1)]
    · rw [ite_eq_right hβ0, Matrix.mulVec_zero, Matrix.mulVec_zero, Pi.zero_apply,
        ite_eq_right (fun h ↦ hβ0 h.2)]
  rw [hP_entry, Matrix.smul_apply, hP_entry]
  by_cases hboth : (∀ i, αb (rBlk i) = 0) ∧ (∀ i, βb (rBlk i) = 0)
  · rw [ite_eq_left hboth, ite_eq_left hboth]
    rcases hboth with ⟨hα0, hβ0⟩
    have hrhs_sys : sysH a b =
        (thcHamRaw h1eMod chi zeta - (D.offset : ℂ) • (1 : Operator (2 ^ (2 * N))))
          (localIdx rSys αb) (localIdx rSys βb) := by
      have h1 : sysH a b = (sysH *ᵥ ket βb) a := by
        simp [ket, basisState, βb, Matrix.col_apply]
      rw [h1]; dsimp only [sysH]
      rw [embedMatrix_mulVec_ket, Finset.sum_apply]
      have hwr : writeReg βb rSys (basisBits (2 * N) (localIdx rSys αb)) = αb := by
        funext q
        by_cases hlt : q.val < 2 * N
        · have heq : q = rSys ⟨q.val, hlt⟩ := by apply Fin.ext; simp [rSys, activeSysReg]
          rw [heq, writeReg_apply_reg]; simp [localIdx]
        · have hnot : q ∉ Set.range rSys.wires := fun ⟨i, hi⟩ ↦ by
            have := congrArg Fin.val hi; simp [rSys, activeSysReg] at this; omega
          rw [writeReg_apply_of_not_mem _ _ _ _ hnot]
          have hltb : q.val - 2 * N < thcBlockAncillasRaw N M aleph := by have := q.isLt; omega
          have hqblk : q = rBlk ⟨q.val - 2 * N, hltb⟩ :=
            by apply Fin.ext; simp [rBlk, activeBlockReg]; omega
          rw [hqblk, hα0 _, hβ0 _]
      rw [Finset.sum_eq_single (localIdx rSys αb)]
      · rw [show activeSysReg N M aleph = rSys from rfl, hwr]; simp [ket, basisState, αb]
      · intro l _ hl
        have hne : a ≠ (basisBits _).symm (writeReg βb rSys (basisBits (2 * N) l)) := by
          intro heq; apply hl; apply (basisBits (2 * N)).injective
          funext i; rw [localIdx, Equiv.apply_symm_apply]
          have h1 := congrFun (congrArg (basisBits _) heq) (rSys i)
          rw [Equiv.apply_symm_apply, writeReg_apply_reg] at h1; exact h1.symm
        rw [show activeSysReg N M aleph = rSys from rfl]
        simp [ket, basisState, hne]
      · simp
    rw [smul_eq_mul, hrhs_sys]
    let a_sys := localIdx rSys αb
    let b_sys := localIdx rSys βb
    rw [thcActiveUnitary_entry_expand hN D a b hα0 hβ0]
    -- Now kill x ≥ d (∑ sw, bitSign sw = 0) and simplify x < d via Vose alias +
    -- thc_centering_identity!
    have hbad_zero : ∀ x : Fin (2 ^ ((nFlat - 1) + 1)), ¬ (x.val < d) →
        (∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
          bitSign sw * (if a_sys = b_sys then (1 : ℂ) else 0)) = 0 := fun x _ ↦ by
      refine Finset.sum_eq_zero fun j _ ↦ Finset.sum_eq_zero fun σ _ ↦ Finset.sum_eq_zero fun τ _ ↦
        ?_
      rw [show (Finset.univ : Finset (ZMod 2)) = {0, 1} by decide, Finset.sum_pair zero_ne_one]
      simp only [bitSign, ↓reduceIte, one_ne_zero]; split_ifs <;> ring
    -- Collapse the x-sum to Fin d!
    let termVal : Fin d → ℂ := fun idx ↦
      ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
        let R0 :=
          orbReflOp N (givensVec beth (D.anglesTable (THCPreparedData.orbMu idx))) (bitFin2 σ)
        let R1 := if THCPreparedData.is1b idx = 1 then 1
                  else orbReflOp N (givensVec beth (D.anglesTable (THCPreparedData.orbNu idx)))
                    (bitFin2 τ)
        bitSign (D.sgn idx) * (if sw = 0 then R1 * R0 else R0 * R1) a_sys b_sys
    have hx_sum :
        (∑ x : Fin (2 ^ ((nFlat - 1) + 1)),
          star (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
            1) bCat) *
          (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
            1) bCat) *
          ∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
            if x.val < d then
              let R0 :=
                orbReflOp N (givensVec beth (D.anglesTable (D.effMu x.val j.val))) (bitFin2 σ)
              let R1 := if D.eff1b x.val j.val = 1 then 1
                        else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x.val j.val)))
                          (bitFin2 τ)
              bitSign (D.effSgn x.val j.val) * (if sw = 0 then R1 * R0 else R0 * R1) a_sys b_sys
            else bitSign sw * (if a_sys = b_sys then 1 else 0)) =
        (‖aaGoodAmp d nFlat bCat‖ ^ 2 : ℂ) * ∑ idx : Fin d, (D.weightNat idx : ℂ) * termVal idx :=
          by
      have hnorm : star (aaGoodAmp d ((nFlat - 1) + 1) bCat) * aaGoodAmp d ((nFlat - 1) + 1) bCat =
          (‖aaGoodAmp d nFlat bCat‖ ^ 2 : ℂ) := by
        rw [hn_eq, mul_comm, Complex.star_def, Complex.mul_conj, Complex.normSq_eq_norm_sq];
        push_cast; rfl
      have hfilt : (∑ x : Fin (2 ^ ((nFlat - 1) + 1)),
          star (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
            1) bCat) *
          (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
            1) bCat) *
          ∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
            if x.val < d then
              let R0 :=
                orbReflOp N (givensVec beth (D.anglesTable (D.effMu x.val j.val))) (bitFin2 σ)
              let R1 := if D.eff1b x.val j.val = 1 then 1
                        else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x.val j.val)))
                          (bitFin2 τ)
              bitSign (D.effSgn x.val j.val) * (if sw = 0 then R1 * R0 else R0 * R1) a_sys b_sys
            else bitSign sw * (if a_sys = b_sys then 1 else 0)) =
          ∑ x : Fin d,
            (‖aaGoodAmp d nFlat bCat‖ ^ 2 : ℂ) *
              ∑ j : Fin (2 ^ aleph), termVal (D.effIdx x.val j.val x.isLt) := by
        rw [← Finset.sum_filter_add_sum_filter_not Finset.univ (fun x : Fin (2 ^ ((nFlat - 1) +
          1)) ↦ x.val < d)]
        have hzero2 : (∑ x ∈ Finset.univ.filter (fun x : Fin (2 ^ ((nFlat - 1) + 1)) ↦ ¬ x.val < d),
            star (if x.val < d then aaGoodAmp d ((nFlat - 1) +
              1) bCat else aaBadAmp d ((nFlat - 1) + 1) bCat) *
            (if x.val < d then aaGoodAmp d ((nFlat - 1) + 1) bCat else aaBadAmp d ((nFlat - 1) +
              1) bCat) *
            ∑ j : Fin (2 ^ aleph), ∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
              if x.val < d then
                let R0 :=
                  orbReflOp N (givensVec beth (D.anglesTable (D.effMu x.val j.val))) (bitFin2 σ)
                let R1 := if D.eff1b x.val j.val = 1 then 1
                          else orbReflOp N (givensVec beth (D.anglesTable (D.effNu x.val j.val)))
                            (bitFin2 τ)
                bitSign (D.effSgn x.val j.val) * (if sw = 0 then R1 * R0 else R0 * R1) a_sys b_sys
              else bitSign sw * (if a_sys = b_sys then 1 else 0)) = 0 :=
          Finset.sum_eq_zero fun x hx ↦ by
            have hnot : ¬ x.val < d := (Finset.mem_filter.mp hx).2
            simp only [hnot, ↓reduceIte, hbad_zero x hnot, mul_zero]
        rw [hzero2, add_zero]
        refine Finset.sum_bij (fun x hx ↦ (⟨x.val,
          (Finset.mem_filter.mp hx).2⟩ : Fin d)) ?_ ?_ ?_ ?_
        · intro _ _; exact Finset.mem_univ _
        · intro x₁ _ x₂ _ h; exact Fin.ext (Fin.mk.inj h)
        · intro s _
          exact ⟨⟨s.val, lt_of_lt_of_le s.isLt (by simpa [hn_eq] using hd_le)⟩,
            Finset.mem_filter.mpr ⟨Finset.mem_univ _, s.isLt⟩, by ext; rfl⟩
        · intro x hx
          have hlt : x.val < d := (Finset.mem_filter.mp hx).2
          have hlt' : x.val < thcD N M := hlt
          simp only [ite_eq_left hlt, hnorm, THCPreparedData.effMu, THCPreparedData.effNu,
            THCPreparedData.eff1b, THCPreparedData.effSgn, dite_eq_left hlt']
          rfl
      rw [hfilt, ← Finset.mul_sum]
      congr 1
      -- Re-index ∑ x : Fin d, ∑ j : Fin (2^aleph), termVal (effIdx x j) = ∑ idx : Fin d, weightNat
      -- idx * termVal idx!
      have hreidx : (∑ x : Fin d, ∑ j : Fin (2 ^ aleph), termVal (D.effIdx x.val j.val x.isLt)) =
          ∑ idx : Fin d, (D.weightNat idx : ℂ) * termVal idx := by
        have hinner : ∀ x : Fin d,
            (∑ j : Fin (2 ^ aleph), termVal (D.effIdx x.val j.val x.isLt)) =
              ((D.keep x : ℂ) * termVal (D.altIdx x) + ((2 ^ aleph - D.keep x : ℕ) : ℂ) *
                termVal (D.selfIdx x)) := fun x ↦ by
          rw [← Finset.sum_filter_add_sum_filter_not Finset.univ (fun j : Fin (2 ^ aleph) ↦
            j.val < D.keep x)]
          congr 1
          · have h1 : ∀ j ∈ Finset.univ.filter (fun j : Fin (2 ^ aleph) ↦ j.val < D.keep x),
                termVal (D.effIdx x.val j.val x.isLt) = termVal (D.altIdx x) := fun j hj ↦ by
              simp [THCPreparedData.effIdx, (Finset.mem_filter.mp hj).2]
            rw [Finset.sum_congr rfl h1, Finset.sum_const,
              card_fin_lt (2 ^ aleph) (D.keep x) (le_of_lt (D.hkeep x)),
              nsmul_eq_mul]
          · have h2 : ∀ j ∈ Finset.univ.filter (fun j : Fin (2 ^ aleph) ↦ ¬ j.val < D.keep x),
                termVal (D.effIdx x.val j.val x.isLt) = termVal (D.selfIdx x) := fun j hj ↦ by
              simp [THCPreparedData.effIdx, (Finset.mem_filter.mp hj).2]
            rw [Finset.sum_congr rfl h2, Finset.sum_const,
              card_fin_not_lt (2 ^ aleph) (D.keep x) (le_of_lt (D.hkeep x)),
              nsmul_eq_mul]
        simp_rw [hinner, Finset.sum_add_distrib]
        have hpart : ∀ (idx : Fin d), (D.weightNat idx : ℂ) =
            (∑ x : Fin d, if D.selfIdx x = idx then ((2 ^ aleph - D.keep x : ℕ) : ℂ) else 0) +
            (∑ x : Fin d, if D.altIdx x = idx then (D.keep x : ℂ) else 0) := fun idx ↦ by
          have h := D.halias idx
          have hC : ((D.weightNat idx : ℕ) : ℂ) =
              (((∑ x : Fin d, if D.selfIdx x = idx then 2 ^ aleph - D.keep x else 0) +
                (∑ x : Fin d, if D.altIdx x = idx then D.keep x else 0) : ℕ) : ℂ) := by rw [h]
          rw [hC]; push_cast; rfl
        simp_rw [hpart, add_mul, Finset.sum_add_distrib, Finset.sum_mul]
        rw [add_comm]
        congr 1
        · rw [Finset.sum_comm]
          refine Finset.sum_congr rfl fun x _ ↦ ?_
          rw [Finset.sum_eq_single (D.selfIdx x)]
          · simp
          · intro idx _ hne; simp [hne.symm]
          · simp
        · rw [Finset.sum_comm]
          refine Finset.sum_congr rfl fun x _ ↦ ?_
          rw [Finset.sum_eq_single (D.altIdx x)]
          · simp
          · intro idx _ hne; simp [hne.symm]
          · simp
      exact hreidx
    rw [hx_sum]
    -- Compute the scalar prefactor!
    have hsh_all : (sqrtHalf ^ (nFlat + aleph + 3)) ^ 2 =
        ((2 ^ nFlat : ℝ) : ℂ)⁻¹ * ((2 ^ aleph : ℝ) : ℂ)⁻¹ * (8 : ℂ)⁻¹ := by
      rw [← pow_mul, mul_comm, pow_mul, sq, sqrtHalf_mul_sqrtHalf, one_div, inv_pow]
      push_cast; rw [pow_add, pow_add]; norm_num; ring
    let q : ℝ := D.lamRep / (((d : ℕ) : ℝ) * 2 ^ aleph)
    have hpref : (sqrtHalf ^ (nFlat + aleph + 3)) ^ 2 * (‖aaGoodAmp d nFlat bCat‖ ^ 2 : ℂ) =
        (α : ℂ)⁻¹ * (q : ℂ) * (8 : ℂ)⁻¹ := by
      rw [hsh_all]
      have hd_ne : (d : ℂ) ≠ 0 := by exact_mod_cast hd_pos.ne'
      have h2n_ne : (2 : ℂ) ^ nFlat ≠ 0 := pow_ne_zero _ (by norm_num)
      have h2a_ne : (2 : ℂ) ^ aleph ≠ 0 := pow_ne_zero _ (by norm_num)
      have hlam_ne : (D.lamRep : ℂ) ≠ 0 := by exact_mod_cast D.hlam_pos.ne'
      have hpok_eq : (p_ok : ℂ) = (d : ℂ) / (2 : ℂ) ^ nFlat * (‖aaGoodAmp d nFlat bCat‖ ^ 2 : ℂ) :=
        by
        dsimp only [p_ok, aaSuccessProb]; push_cast; rfl
      have hα_eq : (α : ℂ) = (D.lamRep : ℂ) / (p_ok : ℂ) := by dsimp only [α]; push_cast; rfl
      have hq_eq : (q : ℂ) = (D.lamRep : ℂ) / ((d : ℂ) * (2 : ℂ) ^ aleph) :=
        by dsimp only [q]; push_cast; rfl
      rw [hα_eq, hq_eq, hpok_eq]
      field_simp [hd_ne, h2n_ne, h2a_ne, hlam_ne]
      push_cast; ring
    rw [← mul_assoc, hpref, mul_assoc (α : ℂ)⁻¹, mul_assoc (α : ℂ)⁻¹]
    congr 1
    -- Remaining identity: q * 8⁻¹ * ∑ idx : Fin d, weightNat idx * termVal idx = (thcHamRaw -
    -- offset • 1) a_sys b_sys!
    have hcenter := congrFun (congrFun
      (thc_centering_identity h1eMod chi zeta hzeta D.t (fun ℓ ↦ givensVec beth (D.kU ℓ)) D.hTp)
      a_sys) b_sys
    rw [← D.hoff] at hcenter
    rw [show (thcHamRaw h1eMod chi zeta - (D.offset : ℂ) • (1 : Operator (2 ^ (2 *
      N)))) a_sys b_sys =
        ((-(2 : ℂ)⁻¹) • (∑ ℓ : Fin N, ∑ σ : Fin 2,
          (D.t ℓ : ℂ) • orbReflOp N (givensVec beth (D.kU ℓ)) σ) +
          (8 : ℂ)⁻¹ • (∑ σ : Fin 2, ∑ τ : Fin 2, ∑ μ : Fin M, ∑ ν : Fin M,
            (zeta μ ν : ℂ) • (orbReflOp N (chi μ) σ *
              orbReflOp N (chi ν) τ))) a_sys b_sys from hcenter]
    rw [mul_comm (q : ℂ) (8 : ℂ)⁻¹, mul_assoc, Finset.mul_sum]
    have hsplit_idx : (∑ idx : Fin d, (q : ℂ) * ((D.weightNat idx : ℂ) * termVal idx)) =
        (∑ ℓ : Fin N, ((|D.t ℓ| : ℝ) : ℂ) * termVal ⟨ℓ.val, by unfold d thcD; omega⟩) +
        (∑ u : Fin (M * (M + 1) / 2),
          let p := (triEquiv M u).1
          ((if p.1 = p.2 then (2 : ℝ)⁻¹ * |zeta p.1 p.2| else |zeta p.1 p.2| : ℝ) : ℂ) *
            termVal ⟨N + u.val, by unfold d thcD; omega⟩) := by
      let e : Fin N ⊕ Fin (M * (M + 1) / 2) ≃ Fin d :=
        { toFun := fun
            | Sum.inl ℓ => ⟨ℓ.val, by unfold d thcD; omega⟩
            | Sum.inr u => ⟨N + u.val, by unfold d thcD; omega⟩
          invFun := fun idx ↦
            if h : idx.val < N then Sum.inl ⟨idx.val, h⟩
            else Sum.inr ⟨idx.val - N, by have := idx.isLt; unfold d thcD at this; omega⟩
          left_inv := fun s ↦ by
            cases s with
            | inl ℓ => simp [ℓ.isLt]
            | inr u =>
                have h : ¬ (N + u.val < N) := by omega
                simp only [h, ↓reduceDIte]; congr 1; apply Fin.ext; dsimp; omega
          right_inv := fun idx ↦ by
            by_cases h : idx.val < N
            · simp [h]
            · simp only [h, ↓reduceDIte]; apply Fin.ext; dsimp; omega }
      rw [← Equiv.sum_comp e, Fintype.sum_sum_type]
      congr 1
      · refine Finset.sum_congr rfl fun ℓ _ ↦ ?_
        have hw := D.hweight_eq ⟨ℓ.val, by unfold thcD; omega⟩
        simp only [ℓ.isLt, ↓reduceDIte] at hw
        have hw' : (D.weightNat ⟨ℓ.val, by unfold thcD; omega⟩ : ℝ) * q = |D.t ℓ| := by
          simpa [q, d] using hw
        have hwC : (q : ℂ) * (D.weightNat ⟨ℓ.val,
          by unfold thcD; omega⟩ : ℂ) = ((|D.t ℓ| : ℝ) : ℂ) := by
          rw [mul_comm]; exact_mod_cast hw'
        rw [← mul_assoc]; exact congrArg (· * _) hwC
      · refine Finset.sum_congr rfl fun u _ ↦ ?_
        have hw := D.hweight_eq ⟨N + u.val, by unfold thcD; omega⟩
        have hnot : ¬ (N + u.val < N) := by omega
        simp only [hnot, ↓reduceDIte, Nat.add_sub_cancel_left] at hw
        have hw' : (D.weightNat ⟨N + u.val, by unfold thcD; omega⟩ : ℝ) * q =
            (if (triEquiv M u).1.1 = (triEquiv M u).1.2 then (2 : ℝ)⁻¹ *
              |zeta (triEquiv M u).1.1 (triEquiv M u).1.2|
              else |zeta (triEquiv M u).1.1 (triEquiv M u).1.2|) := by
          simpa [q, d] using hw
        have hwC : (q : ℂ) * (D.weightNat ⟨N + u.val, by unfold thcD; omega⟩ : ℂ) =
            ((if (triEquiv M u).1.1 = (triEquiv M u).1.2 then (2 : ℝ)⁻¹ *
              |zeta (triEquiv M u).1.1 (triEquiv M u).1.2|
              else |zeta (triEquiv M u).1.1 (triEquiv M u).1.2| : ℝ) : ℂ) := by
          rw [mul_comm]; exact_mod_cast hw'
        rw [← mul_assoc]; exact congrArg (· * _) hwC
    rw [hsplit_idx, mul_add]
    simp only [Matrix.add_apply, Matrix.smul_apply, smul_eq_mul, Matrix.sum_apply]
    congr 1
    · -- 1-body term!
      rw [Finset.mul_sum, Finset.mul_sum]
      refine Finset.sum_congr rfl fun ℓ _ ↦ ?_
      have h1b_t : termVal ⟨ℓ.val, by unfold d thcD; omega⟩ =
          4 * bitSign (if 0 ≤ D.t ℓ then 1 else 0) *
            ∑ σ : Fin 2, orbReflOp N (givensVec beth (D.kU ℓ)) σ a_sys b_sys := by
        dsimp only [termVal]
        have hmu : THCPreparedData.orbMu (N := N) (M := M) ⟨ℓ.val, by unfold thcD; omega⟩ = ℓ.val :=
          by
          unfold THCPreparedData.orbMu; rw [dite_eq_left ℓ.isLt]
        have his : THCPreparedData.is1b (N := N) (M := M) ⟨ℓ.val, by unfold thcD; omega⟩ = 1 := by
          unfold THCPreparedData.is1b; rw [ite_eq_left ℓ.isLt]
        have hsgn : D.sgn ⟨ℓ.val, by unfold thcD; omega⟩ = if 0 ≤ D.t ℓ then 1 else 0 := by
          unfold THCPreparedData.sgn; rw [dite_eq_left ℓ.isLt]
        simp only [hmu, his, hsgn, ↓reduceIte, D.anglesTable_1b, one_mul, mul_one]
        have hsw_pair : ∀ σ : ZMod 2,
            (∑ τ : ZMod 2, ∑ sw : ZMod 2,
              bitSign (if 0 ≤ D.t ℓ then 1 else 0) *
                orbReflOp N (givensVec beth (D.kU ℓ)) (bitFin2 σ) a_sys b_sys) =
            4 * bitSign (if 0 ≤ D.t ℓ then 1 else 0) *
              orbReflOp N (givensVec beth (D.kU ℓ)) (bitFin2 σ) a_sys b_sys := fun σ ↦ by
          rw [show (Finset.univ : Finset (ZMod 2)) = {0, 1} by decide, Finset.sum_pair zero_ne_one,
            Finset.sum_pair zero_ne_one]
          ring
        have hσ_eq : (∑ σ : ZMod 2, ∑ τ : ZMod 2, ∑ sw : ZMod 2,
            bitSign (if 0 ≤ D.t ℓ then 1 else 0) *
              (if sw = 0 then orbReflOp N (givensVec beth (D.kU ℓ)) (bitFin2 σ)
               else orbReflOp N (givensVec beth (D.kU ℓ)) (bitFin2 σ)) a_sys b_sys) =
            ∑ σ : ZMod 2, 4 * bitSign (if 0 ≤ D.t ℓ then 1 else 0) *
              orbReflOp N (givensVec beth (D.kU ℓ)) (bitFin2 σ) a_sys b_sys :=
          Finset.sum_congr rfl fun σ _ ↦ by simp only [ite_self]; exact hsw_pair σ
        rw [hσ_eq, ← Finset.mul_sum]
        apply congrArg (4 * bitSign (if 0 ≤ D.t ℓ then 1 else 0) * ·)
        rw [show (Finset.univ : Finset (ZMod 2)) = {0, 1} by decide, Finset.sum_pair zero_ne_one,
          Fin.sum_univ_two]
        simp [bitFin2, ZMod.val_one]
      rw [h1b_t]
      have hsgn_abs : ((|D.t ℓ| : ℝ) : ℂ) * bitSign (if 0 ≤ D.t ℓ then 1 else 0) = -(D.t ℓ : ℂ) :=
        by
        by_cases h0 : 0 ≤ D.t ℓ
        · simp [h0, abs_of_nonneg h0, bitSign]
        · simp [h0, abs_of_neg (lt_of_not_ge h0), bitSign]
      set S_orb := ∑ σ : Fin 2, orbReflOp N (givensVec beth (D.kU ℓ)) σ a_sys b_sys
      have hsc :
        (8 : ℂ)⁻¹ * (((|D.t ℓ| : ℝ) : ℂ) * (4 * bitSign (if 0 ≤ D.t ℓ then 1 else 0) * S_orb)) =
          (2 : ℂ)⁻¹ * (((|D.t ℓ| : ℝ) : ℂ) * bitSign (if 0 ≤ D.t ℓ then 1 else 0)) * S_orb :=
            by ring
      rw [hsc, hsgn_abs]
      dsimp only [S_orb]
      rw [Finset.mul_sum, Finset.mul_sum]
      refine Finset.sum_congr rfl fun σ _ ↦ by ring
    · -- 2-body term!
      congr 1
      have h2b_term : ∀ u : Fin (M * (M + 1) / 2),
          let p := (triEquiv M u).1
          ((if p.1 = p.2 then (2 : ℝ)⁻¹ * |zeta p.1 p.2| else |zeta p.1 p.2| : ℝ) : ℂ) *
            termVal ⟨N + u.val, by unfold d thcD; omega⟩ =
          if p.1 = p.2 then
            ∑ σ : Fin 2, ∑ τ : Fin 2,
              (zeta p.1 p.2 : ℂ) * (orbReflOp N (chi p.1) σ * orbReflOp N (chi p.2) τ) a_sys b_sys
          else
            (∑ σ : Fin 2, ∑ τ : Fin 2,
              (zeta p.1 p.2 : ℂ) * (orbReflOp N (chi p.1) σ *
              orbReflOp N (chi p.2) τ) a_sys b_sys) +
            (∑ σ : Fin 2, ∑ τ : Fin 2,
              (zeta p.2 p.1 : ℂ) * (orbReflOp N (chi p.2) σ *
              orbReflOp N (chi p.1) τ) a_sys b_sys) := fun u ↦ by
        set p := (triEquiv M u).1
        have hnot : ¬ (N + u.val < N) := by omega
        have hmu : THCPreparedData.orbMu (N := N) (M := M) ⟨N + u.val,
          by unfold thcD; omega⟩ = N + p.1.val := by
          unfold THCPreparedData.orbMu; simp [hnot, p]
        have hnu : THCPreparedData.orbNu (N := N) (M := M) ⟨N + u.val,
          by unfold thcD; omega⟩ = N + p.2.val := by
          unfold THCPreparedData.orbNu; simp [hnot, p]
        have his : THCPreparedData.is1b (N := N) (M := M) ⟨N + u.val, by unfold thcD; omega⟩ = 0 :=
          by
          unfold THCPreparedData.is1b; simp [hnot]
        have hsgn : D.sgn ⟨N + u.val, by unfold thcD; omega⟩ = if 0 ≤ zeta p.1 p.2 then 0 else 1 :=
          by
          unfold THCPreparedData.sgn; simp [hnot, p]
        have htval : termVal ⟨N + u.val, by unfold d thcD; omega⟩ =
            bitSign (if 0 ≤ zeta p.1 p.2 then 0 else 1) *
              ((∑ σ : Fin 2, ∑ τ : Fin 2,
                (orbReflOp N (chi p.1) σ * orbReflOp N (chi p.2) τ) a_sys b_sys) +
               (∑ σ : Fin 2, ∑ τ : Fin 2,
                 (orbReflOp N (chi p.2) σ * orbReflOp N (chi p.1) τ) a_sys b_sys)) := by
          dsimp only [termVal]
          simp only [hmu, hnu, his, hsgn, zero_ne_one, ↓reduceIte, D.anglesTable_2b, ← D.hchi]
          have hsw_s : ∀ σ τ : ZMod 2,
              (∑ sw : ZMod 2, bitSign (if 0 ≤ zeta p.1 p.2 then 0 else 1) *
                (if sw = 0 then orbReflOp N (chi p.2) (bitFin2 τ) *
                  orbReflOp N (chi p.1) (bitFin2 σ)
                 else orbReflOp N (chi p.1) (bitFin2 σ) *
                   orbReflOp N (chi p.2) (bitFin2 τ)) a_sys b_sys) =
              bitSign (if 0 ≤ zeta p.1 p.2 then 0 else 1) *
                ((orbReflOp N (chi p.1) (bitFin2 σ) *
                  orbReflOp N (chi p.2) (bitFin2 τ)) a_sys b_sys +
                 (orbReflOp N (chi p.2) (bitFin2 τ) *
                   orbReflOp N (chi p.1) (bitFin2 σ)) a_sys b_sys) := fun σ τ ↦ by
            rw [show (Finset.univ : Finset (ZMod 2)) = {0, 1} by decide,
              Finset.sum_pair zero_ne_one]
            simp only [↓reduceIte, one_ne_zero]; ring
          rw [Finset.sum_congr rfl fun σ _ ↦ Finset.sum_congr rfl fun τ _ ↦ hsw_s σ τ]
          simp_rw [← Finset.mul_sum]
          apply congrArg (bitSign (if 0 ≤ zeta p.1 p.2 then 0 else 1) * ·)
          simp_rw [Finset.sum_add_distrib]
          have hpair : ∀ f : Fin 2 → Fin 2 → ℂ,
              (∑ σ : ZMod 2, ∑ τ : ZMod 2, f (bitFin2 σ) (bitFin2 τ)) =
              ∑ σ : Fin 2, ∑ τ : Fin 2, f σ τ := fun f ↦ by
            rw [show (Finset.univ : Finset (ZMod 2)) = {0, 1} by decide,
              Finset.sum_pair zero_ne_one,
              Finset.sum_pair zero_ne_one, Finset.sum_pair zero_ne_one, Fin.sum_univ_two,
                Fin.sum_univ_two, Fin.sum_univ_two]
            simp [bitFin2, ZMod.val_one]
          rw [hpair (fun σ τ ↦ (orbReflOp N (chi p.1) σ * orbReflOp N (chi p.2) τ) a_sys b_sys),
            hpair (fun σ τ ↦ (orbReflOp N (chi p.2) τ * orbReflOp N (chi p.1) σ) a_sys b_sys)]
          apply congrArg (_ + ·)
          exact Finset.sum_comm
        have hsgn_z :
          ((|zeta p.1 p.2| : ℝ) : ℂ) * bitSign (if 0 ≤ zeta p.1 p.2 then 0 else 1) =
          (zeta p.1 p.2 : ℂ) := by
          by_cases h0 : 0 ≤ zeta p.1 p.2
          · simp [h0, abs_of_nonneg h0, bitSign]
          · simp [h0, abs_of_neg (lt_of_not_ge h0), bitSign]
        dsimp only
        rw [htval]
        by_cases heq : p.1 = p.2
        · rw [ite_eq_left heq, ite_eq_left heq, Complex.ofReal_mul, Complex.ofReal_inv,
            Complex.ofReal_ofNat]
          rw [heq] at hsgn_z ⊢
          have hdiag2 : ∀ (A B S : ℂ), (2 : ℂ)⁻¹ * A * (B * (S + S)) = (A * B) * S :=
            fun _ _ _ ↦ by ring
          rw [hdiag2, hsgn_z, Finset.mul_sum]
          refine Finset.sum_congr rfl fun σ _ ↦ by rw [Finset.mul_sum]
        · rw [ite_eq_right heq, ite_eq_right heq, ← mul_assoc, hsgn_z, mul_add]
          have hsym : zeta p.2 p.1 = zeta p.1 p.2 := congrFun (congrFun hzeta p.1) p.2
          rw [hsym]
          congr 1 <;>
            (rw [Finset.mul_sum]; refine Finset.sum_congr rfl fun σ _ ↦ by rw [Finset.mul_sum])
      simp_rw [h2b_term]
      rw [sum_upper_tri_eq (M := M) (f := fun μ ν ↦
        ∑ σ : Fin 2, ∑ τ : Fin 2,
          (zeta μ ν : ℂ) * (orbReflOp N (chi μ) σ * orbReflOp N (chi ν) τ) a_sys b_sys)]
      -- Swap ∑ μ, ∑ ν, ∑ σ, ∑ τ  ==>  ∑ σ, ∑ τ, ∑ μ, ∑ ν!
      conv_lhs => arg 2; ext μ; rw [Finset.sum_comm]
      rw [Finset.sum_comm]
      conv_lhs => arg 2; ext σ; arg 2; ext μ; rw [Finset.sum_comm]
      conv_lhs => arg 2; ext σ; rw [Finset.sum_comm]
  · rw [ite_eq_right hboth, ite_eq_right hboth, smul_zero]

end ActiveBlockEncoding

end QuantumComputation.Specs.THC
