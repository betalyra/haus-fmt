import Haus.Compiled.Proofs.KindWork

/-!
# The work of compiling conditions (rules.md §7.2)

`valueOf_costs`: the value of an expression takes its own steps once, and the
body of each distinct call its steps, which the nodes charged for it pay
(`counted`). `constant_costs`: the end of a capture's range is paid by its
charge. `segment_costs`: the operations a value needs, those found before left
out, with the logarithm of sorting them.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

def VFrame.left (fr : VFrame) : Nat := ((fr.body.toList.drop fr.at_).map RNode.steps).sum + 1
def VFrame.lookNow (fr : VFrame) : Nat := match fr.body[fr.at_]? with
  | some r => r.look
  | none => 0
/-- What a frame takes once its node has been looked at. -/
def VFrame.after (fr : VFrame) : Nat := fr.left - fr.lookNow

theorem VFrame.left_next {fr : VFrame} (h : fr.at_ < fr.body.size) (r : Nat) : fr.left = fr.body[fr.at_].steps + (fr.next r).left := by
  unfold VFrame.left VFrame.next
  dsimp only
  rw [List.drop_eq_getElem_cons (by simpa using h)]
  simp only [List.map_cons, List.sum_cons, Array.getElem_toList]; omega

theorem VFrame.left_end {fr : VFrame} (h : ¬fr.at_ < fr.body.size) : fr.left = 1 ∧ fr.after = 1 := by
  have h1 : fr.left = 1 := by unfold VFrame.left; rw [List.drop_eq_nil_of_le (by rw [Array.length_toList]; omega)]; rfl
  refine ⟨h1, ?_⟩
  unfold VFrame.after VFrame.lookNow
  rw [Array.getElem?_eq_none (by omega), h1]; rfl

/-- The calls in a body are of functions that are there. -/
def CallsIn (D : FileSt) (body : Array RNode) : Prop := ∀ r ∈ body, ∀ f as, r.call? = some (f, as) → f < D.fns.size

/-- The call that a frame is at: the function and the values of its arguments. -/
def VFrame.callNow (fr : VFrame) : Option (Nat × Array Nat) := (fr.body[fr.at_]?).bind fun r => r.call?.map fun c => (c.1, c.2.map fun a => fr.vals[a]!)

/-- The frames under that of the call `c`. -/
def Under (D : FileSt) : Nat × Array Nat → List VFrame → Prop
  | _, [] => False
  | c, fr :: rest => fr.callNow = some c ∧ CallsIn D fr.body ∧ match fr.call with
    | none => rest = []
    | some c' => Under D c' rest

def Stacked (D : FileSt) (fr : VFrame) (rest : List VFrame) : Prop := CallsIn D fr.body ∧ match fr.call with
  | none => rest = []
  | some c => Under D c rest

theorem valueLoop_runs (u o : Nat) : ∀ (m : Nat) (fr : VFrame) (rest : List VFrame) (P : Prog) (calls : Calls) (cred : Nat) (s : LoadSt FileSt), FnsFit s.data → Stacked s.data fr rest →
    (fr.left ≤ cred ∨ fr.after ≤ cred ∧ ∀ c, fr.callNow = some c → calls.get? c ≠ none) →
    Exec (valueLoop u o true m (fr :: rest) P calls) s
      (fun _ t => t.work + 1000 * (s.entries + s.pairs) ≤ s.work + cred + (rest.map VFrame.after).sum + 1000 * (t.entries + t.pairs) ∧ t.data = s.data)
      (fun _ t => t.work + 1000 * (s.entries + s.pairs) ≤ s.work + cred + (rest.map VFrame.after).sum + 1000 * (t.entries + t.pairs) ∧ t.data = s.data)
  | 0, fr, rest, P, calls, cred, s, _, _, _ => by
    unfold valueLoop
    exact Exec.throw ⟨by omega, rfl⟩
  | m + 1, fr, rest, P, calls, cred, s, hs, ht, hc => by
    unfold valueLoop
    refine Exec.tick fun t1 h1 => ?_
    have w1 := h1.work; have x1 := h1.entries; have y1 := h1.pairs
    by_cases h : fr.at_ < fr.body.size
    · rw [dite_eq_left h]
      have hnow : fr.body[fr.at_]? = some fr.body[fr.at_] := Array.getElem?_eq_getElem h
      have hlook := fr.body[fr.at_].look_steps
      have hafter : fr.after = fr.left - fr.body[fr.at_].look := by unfold VFrame.after VFrame.lookNow; rw [hnow]
      have hle : fr.body[fr.at_].steps ≤ fr.left := by have := VFrame.left_next h 0; omega
      -- The frame, one node on.
      have go : ∀ (cred' : Nat) (t : LoadSt FileSt) (r : Nat) (P : Prog), t.data = s.data → t.entries = s.entries → t.pairs = s.pairs → t.work + cred' ≤ s.work + cred → fr.left - fr.body[fr.at_].steps ≤ cred' →
          Exec (valueLoop u o true m (fr.next r :: rest) P calls) t
            (fun _ t => t.work + 1000 * (s.entries + s.pairs) ≤ s.work + cred + (rest.map VFrame.after).sum + 1000 * (t.entries + t.pairs) ∧ t.data = s.data)
            (fun _ t => t.work + 1000 * (s.entries + s.pairs) ≤ s.work + cred + (rest.map VFrame.after).sum + 1000 * (t.entries + t.pairs) ∧ t.data = s.data) := by
        intro cred' t r P e1 e2 e3 hw hl
        have hn := VFrame.left_next h r
        refine (valueLoop_runs u o m (fr.next r) rest P calls cred' t (by rw [e1]; exact hs) (by rw [e1]; exact ht) (.inl (by omega))).mono ?_ ?_ <;>
          (rintro _ v ⟨g1, g2⟩; rw [e2, e3] at g1; exact ⟨by omega, g2.trans e1⟩)
      refine Exec.get ?_
      dsimp only
      split
      · next f as hcall =>
        have hl : fr.body[fr.at_].look = 1 + as.size := by unfold RNode.look; rw [hcall]
        have hst : fr.body[fr.at_].steps = 2 * (1 + as.size) := by cases hn : fr.body[fr.at_] <;> rw [hn] at hcall <;> cases hcall; simp only [RNode.steps]; omega
        have hcn : fr.callNow = some (f, as.map fun a => fr.vals[a]!) := by unfold VFrame.callNow; rw [hnow]; simp only [Option.bind_some, hcall, Option.map_some]
        refine Exec.tick fun t2 h2 => ?_
        have w2 := h2.work
        have ed : t2.data = s.data := h2.data.trans h1.data
        have ee : t2.entries = s.entries := h2.entries.trans h1.entries
        have ep : t2.pairs = s.pairs := h2.pairs.trans h1.pairs
        cases hg : calls.get? (f, as.map fun a => fr.vals[a]!) with
        | some r =>
          refine go (cred - (1 + as.size)) t2 r P ed ee ep ?_ ?_
          · rcases hc with hc | hc <;> omega
          · rcases hc with hc | hc <;> omega
        | none =>
          dsimp only
          have hc : fr.left ≤ cred := hc.resolve_right fun hc => hc.2 _ hcn hg
          have hf : f < s.data.fns.size := ht.1 _ (Array.getElem_mem h) f as hcall
          obtain ⟨F, hF⟩ : ∃ F, s.data.fns[f]? = some F := ⟨_, Array.getElem?_eq_getElem hf⟩
          have hsm := hs.small f F hF
          rw [h1.data, getElem!_of hF]
          simp only [ite_true]
          refine Exec.charge (fun _ _ => ⟨by rw [ee, ep]; omega, ed⟩) fun _ => ?_
          refine (valueLoop_runs u o m _ (fr :: rest) P calls (stepsOf F.body + 1) { t2 with entries := t2.entries + F.weight } (by dsimp only; rw [ed]; exact hs) ?_ (.inl (Nat.le_refl _))).mono ?_ ?_
          · dsimp only
            rw [ed]
            exact ⟨fun r hr g bs hg => Nat.lt_trans (hs.below f F hF r hr g bs hg) hf, hcn, ht.1, ht.2⟩
          all_goals
            rintro _ v ⟨g1, g2⟩
            dsimp only at g1 g2
            simp only [List.map_cons, List.sum_cons] at g1
            rw [ee, ep] at g1
            exact ⟨by omega, g2.trans ed⟩
      · next hcall =>
        have hl : fr.body[fr.at_].look = 0 := by unfold RNode.look; rw [hcall]
        have := fr.body[fr.at_].steps_pos
        refine go (cred - 1) t1 _ _ h1.data h1.entries h1.pairs ?_ ?_
        · rcases hc with hc | hc <;> omega
        · rcases hc with hc | hc <;> omega
    · rw [dite_eq_right h]
      obtain ⟨l1, l2⟩ := VFrame.left_end h
      have hcred : 1 ≤ cred := by rcases hc with hc | hc <;> omega
      dsimp only
      have h2 := ht.2
      cases hf : fr.call with
      | none => exact Exec.pure ⟨by rw [x1, y1]; omega, h1.data⟩
      | some c =>
        rw [hf] at h2
        dsimp only at h2 ⊢
        cases rest with
        | nil => exact h2.elim
        | cons fr2 rest =>
          obtain ⟨a1, a2, a3⟩ := h2
          refine (valueLoop_runs u o m fr2 rest P _ fr2.after t1 (by rw [h1.data]; exact hs) (by rw [h1.data]; exact ⟨a2, a3⟩) (.inr ⟨Nat.le_refl _, fun c' hc' => ?_⟩)).mono ?_ ?_
          · rw [a1] at hc'; cases hc'
            simp
          all_goals
            rintro _ v ⟨g1, g2⟩
            rw [x1, y1] at g1
            simp only [List.map_cons, List.sum_cons]
            exact ⟨by omega, g2.trans h1.data⟩

/-- What a program charges is within the budget, and stays. -/
theorem valueLoop_later (u o : Nat) (c : Bool) : ∀ (m : Nat) (frs : List VFrame) (P : Prog) (calls : Calls) (s : LoadSt FileSt), Exec (valueLoop u o c m frs P calls) s (fun _ t => Later s t ∧ t.pairs = s.pairs) fun _ t => Later s t ∧ t.pairs = s.pairs
  | 0, _, _, _, _ => by unfold valueLoop; exact Exec.throw ⟨.refl _, rfl⟩
  | _ + 1, [], _, _, _ => by unfold valueLoop; exact Exec.throw ⟨.refl _, rfl⟩
  | m + 1, fr :: rest, P, calls, s => by
    unfold valueLoop
    refine Exec.tick fun t1 h1 => ?_
    have go : ∀ {frs P calls} {t : LoadSt FileSt}, Later s t → t.pairs = s.pairs → Exec (valueLoop u o c m frs P calls) t (fun _ v => Later s v ∧ v.pairs = s.pairs) fun _ v => Later s v ∧ v.pairs = s.pairs :=
      fun h e => (valueLoop_later u o c m _ _ _ _).mono (fun _ _ g => ⟨h.trans g.1, g.2.trans e⟩) fun _ _ g => ⟨h.trans g.1, g.2.trans e⟩
    split
    · refine Exec.get ?_
      dsimp only
      split
      · refine Exec.tick fun t2 h2 => ?_
        have h := h1.later.trans h2.later
        have e := h2.pairs.trans h1.pairs
        split
        · exact go h e
        · cases c with
          | false => exact go h e
          | true => exact Exec.charge (fun _ _ => ⟨h, e⟩) fun hb => go (h.trans (.charge hb)) e
      · exact go h1.later h1.pairs
    · dsimp only
      split
      · exact Exec.pure ⟨h1.later, h1.pairs⟩
      · exact go h1.later h1.pairs

/-- **The value of an expression**: its steps once; the calls it makes pay for theirs. -/
theorem valueOf_costs {n k : Nat} {body : Array RNode} (h : BodyFits n k body) (P : Prog) (calls : Calls) (free : Array Bool) (slots : Array Nat) (u o : Nat) : Costs n (valueOf P calls body free slots u o) (k + 1) := fun s hs hn => by
  have hl : VFrame.left { call := none, body, free, slots } ≤ k + 1 := by
    have := h.steps; show stepsOf body + 1 ≤ _; omega
  have ht : Stacked s.data { call := none, body, free, slots } [] := ⟨fun r hr f as hc => Nat.lt_of_lt_of_le (h.calls r hr f as hc) hn, rfl⟩
  unfold valueOf
  refine ((valueLoop_runs u o _ _ [] P calls (k + 1) s hs ht (.inl hl)).and (valueLoop_later _ _ _ _ _ _ _ _)).mono ?_ ?_
  · rintro _ t ⟨⟨h1, h2⟩, h3, _⟩
    simp only [List.map_nil, List.sum_nil] at h1
    exact ⟨trivial, by rw [h2]; omega, by rw [h2]; exact hs, by rw [h2]; exact Nat.le_refl _, h3⟩
  · rintro _ t ⟨⟨h1, h2⟩, h3, _⟩
    have := h3.entries; have := h3.pairs
    simp only [List.map_nil, List.sum_nil] at h1
    unfold Spent; omega

/-- **An end of a capture's range**: its charge pays for all of it. -/
theorem constant_costs {n k : Nat} {body : Array RNode} (h : BodyFits n k body) (free : Array Bool) {w : Nat} (hp : 1 ≤ stepsOf body) (hw : stepsOf body ≤ 300 * w) (u o : Nat) : Costs n (constant body free w u o) 0 := by
  unfold constant
  exact Costs.charge (((valueOf_costs (k := 300 * w) ⟨hw, h.calls⟩ {} {} free #[] u o).bind (m := 0) fun _ _ => .pure trivial).le (by omega))

/-! ## What a condition's result needs -/

/-- The values that aren't found yet, among those there are. -/
def notSeen (seen : Array Bool) : Nat := total (fun v => if seen[v]! then 0 else 1) seen.size 0

theorem segmentLoop_runs {σ : Type} (P : Prog) : ∀ (m : Nat) (todo : List Nat) (found : Array Nat) (seen : Array Bool) (s : LoadSt σ), (∀ v, seen.size ≤ v → ∀ o, P.vals[v]!.key ≠ .op o) →
    Exec (segmentLoop P m todo found seen) s
      (fun r t => Took (todo.length + 4 * (r.1.size - found.size)) s t ∧ found.size ≤ r.1.size ∧ r.2.size = seen.size ∧ r.1.size + notSeen r.2 = found.size + notSeen seen)
      (fun _ t => Took (todo.length + 4 * notSeen seen) s t)
  | m, [], found, seen, s, _ => by unfold segmentLoop; exact Exec.pure ⟨.refl _ _, Nat.le_refl _, rfl, rfl⟩
  | 0, _ :: _, found, seen, s, _ => by unfold segmentLoop; exact Exec.throw (.refl _ _)
  | m + 1, v :: todo, found, seen, s, hP => by
    unfold segmentLoop
    refine Exec.tick fun t ht => ?_
    have plain : Exec (segmentLoop P m todo found seen) t
        (fun r t => Took ((v :: todo).length + 4 * (r.1.size - found.size)) s t ∧ found.size ≤ r.1.size ∧ r.2.size = seen.size ∧ r.1.size + notSeen r.2 = found.size + notSeen seen)
        (fun _ t => Took ((v :: todo).length + 4 * notSeen seen) s t) :=
      (segmentLoop_runs P m todo found seen t hP).mono (fun _ _ h => ⟨(ht.trans h.1).mono (by rw [List.length_cons]; omega), h.2⟩) fun _ _ h => (ht.trans h).mono (by rw [List.length_cons]; omega)
    split
    · exact plain
    · next hv =>
      split
      · next op ho =>
        have hlt : v < seen.size := Nat.lt_of_not_le fun hc => hP v hc op ho
        have get : ∀ u : Nat, (seen.set! v true)[u]! = if u = v then true else seen[u]! := fun u => by
          by_cases hu : u = v
          · subst hu; simp [hlt]
          · simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds, ite_eq_right hu]
            rw [Array.getElem?_setIfInBounds_ne (Ne.symm hu)]
        have hsz : (seen.set! v true).size = seen.size := by simp
        have hn : notSeen (seen.set! v true) + 1 = notSeen seen := by
          have h1 := total_set (f := fun u => if seen[u]! then 0 else 1) (f' := fun u => if (seen.set! v true)[u]! then 0 else 1) (u := v)
            (fun w hw => by simp only [get, ite_eq_right hw]) seen.size 0 (Nat.zero_le _) (by omega)
          simp only [get, ite_true, ite_eq_right hv] at h1
          unfold notSeen
          rw [hsz]; simp only [get]; omega
        have hops : ((op.operands.filter fun a => !seen[a]!).reverse ++ todo).length ≤ 3 + todo.length := by
          have h1 := (List.filter_sublist (p := fun a => !seen[a]!) (l := op.operands)).length_le
          have h2 : op.operands.length ≤ 3 := by cases op <;> simp [Op.operands]
          rw [List.length_append, List.length_reverse]; omega
        refine (segmentLoop_runs P m _ (found.push v) (seen.set! v true) t (by rw [hsz]; exact hP)).mono ?_ ?_
        · rintro r t' ⟨g1, g2, g3, g4⟩
          rw [Array.size_push] at g1 g2 g4
          exact ⟨(ht.trans g1).mono (by simp only [List.length_cons]; omega), by omega, g3.trans hsz, by omega⟩
        · intro _ t' g1
          exact (ht.trans g1).mono (by simp only [List.length_cons]; omega)
      · exact plain

/-- **What a value needs**: the operations it finds pay, each once in a clause, and the logarithm of sorting them. -/
theorem segment_runs {σ : Type} (P : Prog) (seen : Array Bool) (root : Nat) (s : LoadSt σ) (hP : ∀ v, seen.size ≤ v → ∀ o, P.vals[v]!.key ≠ .op o) :
    Exec (segment P seen root) s
      (fun r t => Took (1 + r.1.size * (4 + lookupSteps r.1.size)) s t ∧ r.2.size = seen.size ∧ r.1.size + notSeen r.2 = notSeen seen)
      (fun _ t => Took (1 + 4 * notSeen seen) s t) := by
  unfold segment
  refine Exec.bind ((segmentLoop_runs P _ [root] #[] seen s hP).mono ?_ fun _ _ h => h)
  rintro ⟨found, seen'⟩ t ⟨h1, _, h3, h4⟩
  refine Exec.tick fun t' ht => Exec.pure ?_
  have e : (found.toList.mergeSort (· ≤ ·)).toArray.size = found.size := by simp
  dsimp only at h1 h3 h4 ⊢
  rw [e]
  exact ⟨(h1.trans ht).mono (by simp only [List.length_cons, List.length_nil, Nat.mul_add]; simp; omega), h3, by simpa using h4⟩

end Haus.Compiled
