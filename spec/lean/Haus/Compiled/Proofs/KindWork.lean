import Haus.Compiled.Proofs.RuleWork

/-!
# The work of finding kinds (rules.md §6.1, §6.4)

`kindOf_costs`: finding the kind of an expression takes a constant number of
steps for each of its nodes and arguments. The body of a function is checked
at its first call only, with the steps the function holds since it was
defined (`unkinded`). The functions whose bodies are being checked are all
different, as each calls only functions before it (`OnCall`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- What a frame still takes: its nodes, and its end. -/
def KFrame.left (fr : KFrame) : Nat := ((fr.body.toList.drop fr.at_).map RNode.steps).sum + 1

/-- What a look at a call takes; it is looked at twice when its function's body has to be checked first. -/
def RNode.look (r : RNode) : Nat := match r.call? with
  | some (_, as) => 1 + as.size
  | none => 0

theorem RNode.look_steps (r : RNode) : 2 * r.look ≤ r.steps := by cases r <;> simp only [RNode.look, RNode.call?, RNode.steps] <;> omega

def KFrame.lookNow (fr : KFrame) : Nat := match fr.body[fr.at_]? with
  | some r => r.look
  | none => 0

/-- What a frame takes once its node has been looked at. -/
def KFrame.after (fr : KFrame) : Nat := fr.left - fr.lookNow

theorem KFrame.left_next {fr fr' : KFrame} (h : fr.at_ < fr.body.size) (hb : fr'.body = fr.body) (ha : fr'.at_ = fr.at_ + 1) : fr.left = fr.body[fr.at_].steps + fr'.left := by
  unfold KFrame.left
  rw [hb, ha, List.drop_eq_getElem_cons (by simpa using h)]
  simp only [List.map_cons, List.sum_cons, Array.getElem_toList]; omega

theorem KFrame.left_end {fr : KFrame} (h : ¬fr.at_ < fr.body.size) : fr.left = 1 ∧ fr.after = 1 := by
  have h1 : fr.left = 1 := by unfold KFrame.left; rw [List.drop_eq_nil_of_le (by rw [Array.length_toList]; omega)]; rfl
  refine ⟨h1, ?_⟩
  unfold KFrame.after KFrame.lookNow
  rw [Array.getElem?_eq_none (by omega), h1]; rfl

/-- What the body of a frame is: an expression whose functions are there, or the body of a function whose kinds aren't found yet. -/
def InFile (D : FileSt) (fr : KFrame) : Prop := match fr.fn with
  | none => ∀ r ∈ fr.body, ∀ f as, r.call? = some (f, as) → f < D.fns.size
  | some f => ∃ F, D.fns[f]? = some F ∧ F.kinds = none ∧ F.body = fr.body

/-- The frames under the body of the function `g`: the first is at a call of it, and so on. -/
def OnCall (D : FileSt) : Nat → List KFrame → Prop
  | _, [] => False
  | g, fr :: rest => (∃ as, (fr.body[fr.at_]?).bind RNode.call? = some (g, as)) ∧ InFile D fr ∧ match fr.fn with
    | none => rest = []
    | some f => g < f ∧ OnCall D f rest

def OnTop (D : FileSt) (fr : KFrame) (rest : List KFrame) : Prop := InFile D fr ∧ match fr.fn with
  | none => rest = []
  | some f => OnCall D f rest

/-- What the functions on the stack hold. -/
def owed (frs : List KFrame) : Nat := (frs.map fun fr => match fr.fn with
  | none => 0
  | some _ => stepsOf fr.body + 1).sum

theorem toFind_get {D : FileSt} {f : Nat} {F : Fn} (h : D.fns[f]? = some F) (hk : F.kinds = none) : (D.fns[f]!).toFind = stepsOf F.body + 1 := by
  rw [getElem!_of h]; unfold Fn.toFind; rw [hk]; rfl

theorem owed_from {D : FileSt} : ∀ (rest : List KFrame) (g : Nat), OnCall D g rest → owed rest ≤ total (fun i => (D.fns[i]!).toFind) (D.fns.size - (g + 1)) (g + 1)
  | [], _, h => h.elim
  | fr :: rest, g, ⟨_, h1, h2⟩ => by
    unfold InFile at h1
    cases hf : fr.fn with
    | none =>
      rw [hf] at h2; dsimp only at h2; subst h2
      simp [owed, hf]
    | some f =>
      rw [hf] at h1 h2; dsimp only at h1 h2
      obtain ⟨F, e1, e2, e3⟩ := h1
      have hlt := (Array.getElem?_eq_some_iff.mp e1).1
      have h3 := owed_from rest f h2.2
      have h4 := total_part (fun i => (D.fns[i]!).toFind) (m := D.fns.size - (g + 1)) (v := g + 1) (m' := (D.fns.size - (f + 1)) + 1) (v' := f) (by omega) (by omega)
      have e : owed (fr :: rest) = stepsOf fr.body + 1 + owed rest := by simp only [owed, List.map_cons, List.sum_cons, hf]
      simp only [total, toFind_get e1 e2, e3] at h4
      omega

/-- The functions on the stack are all different, so what they hold is held. -/
theorem owed_le {D : FileSt} {fr : KFrame} {rest : List KFrame} (h : OnTop D fr rest) : owed (fr :: rest) ≤ toFindAll D := by
  obtain ⟨h1, h2⟩ := h
  have e : toFindAll D = total (fun i => (D.fns[i]!).toFind) D.fns.size 0 := total_array Fn.toFind D.fns
  unfold InFile at h1
  cases hf : fr.fn with
  | none =>
    rw [hf] at h2; dsimp only at h2; subst h2
    simp [owed, hf]
  | some f =>
    rw [hf] at h1 h2; dsimp only at h1 h2
    obtain ⟨F, e1, e2, e3⟩ := h1
    have hlt := (Array.getElem?_eq_some_iff.mp e1).1
    have h3 := owed_from rest f h2
    have h4 := total_part (fun i => (D.fns[i]!).toFind) (m := D.fns.size) (v := 0) (m' := (D.fns.size - (f + 1)) + 1) (v' := f) (by omega) (by omega)
    have e' : owed (fr :: rest) = stepsOf fr.body + 1 + owed rest := by simp only [owed, List.map_cons, List.sum_cons, hf]
    simp only [total, toFind_get e1 e2, e3] at h4
    omega

/-- The kinds of the function `f` found: the others are as they were. -/
theorem OnCall.found {D D' : FileSt} (hs : D'.fns.size = D.fns.size) {f : Nat} (h : ∀ j, f < j → D'.fns[j]? = D.fns[j]?) : ∀ {rest : List KFrame} {g : Nat}, f ≤ g → OnCall D g rest → OnCall D' g rest
  | [], _, _, hc => hc
  | fr :: rest, g, hg, ⟨h1, h2, h3⟩ => by
    refine ⟨h1, ?_, ?_⟩
    · unfold InFile at *
      cases hf : fr.fn with
      | none => rw [hf] at h2; dsimp only at h2 ⊢; rw [hs]; exact h2
      | some k => rw [hf] at h2 h3; dsimp only at h2 h3 ⊢; rw [h k (by have := h3.1; omega)]; exact h2
    · cases hf : fr.fn with
      | none => rw [hf] at h3; exact h3
      | some k => rw [hf] at h3; dsimp only at h3 ⊢; exact ⟨h3.1, OnCall.found hs h (by have := h3.1; omega) h3.2⟩

/-- Nothing charged, and the functions are still as they have to be. -/
structure Uncharged (s t : LoadSt FileSt) : Prop where
  entries : t.entries = s.entries
  pairs : t.pairs = s.pairs
  fit : FnsFit t.data
  size : t.data.fns.size = s.data.fns.size

theorem next_runs {fr : KFrame} {u o : Nat} {call : Kind} {r : RNode} {s : LoadSt FileSt} :
    Exec (fr.next u o call r) s (fun fr' t => t = s ∧ fr'.fn = fr.fn ∧ fr'.body = fr.body ∧ fr'.at_ = fr.at_ + 1) (fun _ t => t = s) := by
  unfold KFrame.next
  dsimp only
  split
  · exact Exec.throw rfl
  · exact Exec.pure ⟨rfl, rfl, rfl, rfl⟩

theorem kindLoop_runs (u o : Nat) : ∀ (m : Nat) (fr : KFrame) (rest : List KFrame) (cred : Nat) (s : LoadSt FileSt), FnsFit s.data → OnTop s.data fr rest →
    (fr.left ≤ cred ∨ fr.after ≤ cred ∧ ∀ f as, (fr.body[fr.at_]?).bind RNode.call? = some (f, as) → ∃ F, s.data.fns[f]? = some F ∧ F.kinds ≠ none) →
    Exec (kindLoop u o m (fr :: rest)) s
      (fun _ t => t.work + unkinded t.data + owed (fr :: rest) ≤ s.work + unkinded s.data + cred + (rest.map KFrame.after).sum ∧ Uncharged s t)
      (fun _ t => t.work + owed (fr :: rest) ≤ s.work + unkinded s.data + cred + (rest.map KFrame.after).sum ∧ t.entries = s.entries ∧ t.pairs = s.pairs)
  | 0, fr, rest, cred, s, _, ht, _ => by
    have := owed_le ht
    unfold kindLoop
    exact Exec.throw ⟨by unfold unkinded; omega, rfl, rfl⟩
  | m + 1, fr, rest, cred, s, hs, ht, hc => by
    have ho := owed_le ht
    have hu : unkinded s.data = 2 * toFindAll s.data := rfl
    unfold kindLoop
    refine Exec.tick fun t1 h1 => ?_
    have w1 := h1.work
    by_cases h : fr.at_ < fr.body.size
    · rw [dite_eq_left h]
      have hnow : fr.body[fr.at_]? = some fr.body[fr.at_] := Array.getElem?_eq_getElem h
      have hlook := fr.body[fr.at_].look_steps
      have hafter : fr.after = fr.left - fr.body[fr.at_].look := by unfold KFrame.after KFrame.lookNow; rw [hnow]
      -- The frame, one node on.
      have go : ∀ (cred' : Nat) (t : LoadSt FileSt) (call : Kind), t.data = s.data → t.entries = s.entries → t.pairs = s.pairs → t.work + cred' ≤ s.work + cred → fr.left - fr.body[fr.at_].steps ≤ cred' →
          Exec (fr.next u o call fr.body[fr.at_] >>= fun fr => kindLoop u o m (fr :: rest)) t
            (fun _ t => t.work + unkinded t.data + owed (fr :: rest) ≤ s.work + unkinded s.data + cred + (rest.map KFrame.after).sum ∧ Uncharged s t)
            (fun _ t => t.work + owed (fr :: rest) ≤ s.work + unkinded s.data + cred + (rest.map KFrame.after).sum ∧ t.entries = s.entries ∧ t.pairs = s.pairs) := by
        intro cred' t call e1 e2 e3 hw hl
        refine Exec.bind (next_runs.mono ?_ ?_)
        · rintro fr' t' ⟨rfl, f1, f2, f3⟩
          have hn := KFrame.left_next h f2 f3
          have ht' : OnTop t'.data fr' rest := by unfold OnTop InFile at *; rw [e1, f1, f2]; exact ht
          have eo : owed (fr' :: rest) = owed (fr :: rest) := by simp only [owed, List.map_cons, f1, f2]
          refine (kindLoop_runs u o m fr' rest cred' t' (by rw [e1]; exact hs) ht' (.inl (by omega))).mono ?_ ?_
          · rintro _ v ⟨g1, g2⟩
            rw [eo, e1] at g1
            exact ⟨by omega, g2.entries.trans e2, g2.pairs.trans e3, g2.fit, by rw [g2.size, e1]⟩
          · rintro _ v ⟨g1, g2, g3⟩
            rw [eo, e1] at g1
            exact ⟨by omega, g2.trans e2, g3.trans e3⟩
        · rintro _ _ rfl
          exact ⟨by omega, e2, e3⟩
      split
      · next f as hcall =>
        have hl : fr.body[fr.at_].look = 1 + as.size := by unfold RNode.look; rw [hcall]
        have hst : fr.body[fr.at_].steps = 2 * (1 + as.size) := by cases hn : fr.body[fr.at_] <;> rw [hn] at hcall <;> cases hcall; simp only [RNode.steps]; omega
        have hle : fr.body[fr.at_].steps ≤ fr.left := by have := KFrame.left_next (fr' := { fr with at_ := fr.at_ + 1 }) h rfl rfl; omega
        -- The function is there, before the one whose body this is.
        have hthere : f < s.data.fns.size ∧ ∀ g, fr.fn = some g → f < g := by
          have h2 := ht.1
          unfold InFile at h2
          cases hf : fr.fn with
          | none => rw [hf] at h2; exact ⟨h2 _ (Array.getElem_mem h) f as hcall, nofun⟩
          | some g =>
            rw [hf] at h2
            obtain ⟨G, e1, _, e3⟩ := h2
            have h4 := hs.below g G e1 fr.body[fr.at_] (by rw [e3]; exact Array.getElem_mem h) f as hcall
            have := (Array.getElem?_eq_some_iff.mp e1).1
            exact ⟨by omega, fun g' hg' => by cases hg'; exact h4⟩
        refine Exec.tick fun t2 h2 => Exec.get ?_
        have w2 := h2.work
        have ed : t2.data = s.data := h2.data.trans h1.data
        have ee : t2.entries = s.entries := h2.entries.trans h1.entries
        have ep : t2.pairs = s.pairs := h2.pairs.trans h1.pairs
        obtain ⟨F, hF⟩ : ∃ F, s.data.fns[f]? = some F := ⟨_, Array.getElem?_eq_getElem hthere.1⟩
        dsimp only
        rw [ed, getElem!_of hF]
        cases hk : F.kinds with
        | some p =>
          obtain ⟨ps, r⟩ := p
          dsimp only
          refine Exec.ite (fun _ => Exec.bind (Exec.throw ⟨?_, ee, ep⟩)) fun _ => go (cred - (1 + as.size)) t2 r ed ee ep ?_ ?_
          · rcases hc with hc | hc <;> omega
          · rcases hc with hc | hc <;> omega
          · rcases hc with hc | hc <;> omega
        | none =>
          dsimp only
          have hc : fr.left ≤ cred := hc.resolve_right fun hc => by
            obtain ⟨G, g1, g2⟩ := hc.2 f as (by rw [hnow]; exact hcall)
            rw [hF] at g1; cases g1; exact g2 hk
          refine (kindLoop_runs u o m _ (fr :: rest) (stepsOf F.body + 1) t2 (by rw [ed]; exact hs) ?_ (.inl (Nat.le_refl _))).mono ?_ ?_
          · rw [ed]
            refine ⟨⟨F, hF, hk, rfl⟩, ⟨as, by rw [hnow]; exact hcall⟩, ht.1, ?_⟩
            have h3 := ht.2
            cases hf : fr.fn with
            | none => rw [hf] at h3; exact h3
            | some g => rw [hf] at h3; exact ⟨hthere.2 g hf, h3⟩
          · rintro _ v ⟨g1, g2⟩
            rw [ed] at g1
            simp only [owed, List.map_cons, List.sum_cons] at g1 ⊢
            exact ⟨by omega, g2.entries.trans ee, g2.pairs.trans ep, g2.fit, by rw [g2.size, ed]⟩
          · rintro _ v ⟨g1, g2, g3⟩
            rw [ed] at g1
            simp only [owed, List.map_cons, List.sum_cons] at g1 ⊢
            exact ⟨by omega, g2.trans ee, g3.trans ep⟩
      · next hcall =>
        have hl : fr.body[fr.at_].look = 0 := by unfold RNode.look; rw [hcall]
        have hst : 1 + fr.body[fr.at_].literals ≤ fr.body[fr.at_].steps := by cases hn : fr.body[fr.at_] <;> simp only [RNode.literals, RNode.steps] <;> omega
        have hle : fr.body[fr.at_].steps ≤ fr.left := by have := KFrame.left_next (fr' := { fr with at_ := fr.at_ + 1 }) h rfl rfl; omega
        refine Exec.tick fun t2 h2 => ?_
        have w2 := h2.work
        refine go (cred - (1 + fr.body[fr.at_].literals)) t2 .bool (h2.data.trans h1.data) (h2.entries.trans h1.entries) (h2.pairs.trans h1.pairs) ?_ ?_
        · rcases hc with hc | hc <;> omega
        · rcases hc with hc | hc <;> omega
    · rw [dite_eq_right h]
      obtain ⟨l1, l2⟩ := KFrame.left_end h
      have hcred : 1 ≤ cred := by rcases hc with hc | hc <;> omega
      dsimp only
      have h2 := ht.2
      have h3 := ht.1
      unfold InFile at h3
      cases hf : fr.fn with
      | none =>
        dsimp only
        refine Exec.pure ⟨?_, h1.entries, h1.pairs, by rw [h1.data]; exact hs, by rw [h1.data]⟩
        have : owed (fr :: rest) ≤ 0 := by rw [hf] at h2; dsimp only at h2; subst h2; simp [owed, hf]
        rw [h1.data]; omega
      | some f =>
        rw [hf] at h2 h3
        dsimp only at h2 h3 ⊢
        obtain ⟨F, e1, e2, e3⟩ := h3
        have hlt := (Array.getElem?_eq_some_iff.mp e1).1
        cases rest with
        | nil => exact h2.elim
        | cons fr2 rest =>
          obtain ⟨⟨as, a1⟩, a2, a3⟩ := h2
          let g : Fn → Fn := fun F => { F with kinds := some (fr.slots.map (·.kind), fr.kinds.back!), free := fr.free }
          let D' : FileSt := { t1.data with fns := t1.data.fns.modify f g }
          have hsz : D'.fns.size = s.data.fns.size := by show (t1.data.fns.modify f g).size = _; rw [Array.size_modify, h1.data]
          have get : ∀ j : Nat, D'.fns[j]? = if f = j then (s.data.fns[j]?).map g else s.data.fns[j]? := fun j => by
            show (t1.data.fns.modify f g)[j]? = _; rw [Array.getElem?_modify, h1.data]
          have same : ∀ (j : Nat) G, D'.fns[j]? = some G → ∃ G', s.data.fns[j]? = some G' ∧ G.body = G'.body ∧ G.weight = G'.weight := fun j G hG => by
            rw [get] at hG
            split at hG
            · cases hx : s.data.fns[j]? with
              | none => rw [hx] at hG; cases hG
              | some G' => rw [hx] at hG; cases hG; exact ⟨G', rfl, rfl, rfl⟩
            · exact ⟨G, hG, rfl, rfl⟩
          have hfit : FnsFit D' := ⟨fun j G hG => by obtain ⟨G', b1, b2, b3⟩ := same j G hG; rw [b2, b3]; exact hs.small j G' b1,
            fun j G hG => by obtain ⟨G', b1, b2, _⟩ := same j G hG; rw [b2]; exact hs.below j G' b1⟩
          have hall : toFindAll D' + (stepsOf F.body + 1) = toFindAll s.data := by
            have x1 : toFindAll D' = total (fun i => (D'.fns[i]!).toFind) D'.fns.size 0 := total_array Fn.toFind D'.fns
            have x2 : toFindAll s.data = total (fun i => (s.data.fns[i]!).toFind) s.data.fns.size 0 := total_array Fn.toFind s.data.fns
            have x3 : (D'.fns[f]!).toFind = 0 := by
              have : D'.fns[f]? = some (g F) := by rw [get, ite_eq_left rfl, e1]; rfl
              rw [getElem!_of this]; rfl
            have x4 := total_set (f := fun i => (s.data.fns[i]!).toFind) (f' := fun i => (D'.fns[i]!).toFind) (u := f) (fun v hv => by
              by_cases hvs : v < s.data.fns.size
              · rw [getElem!_of (a := s.data.fns[v]) (by rw [get, ite_eq_right (Ne.symm hv)]; exact Array.getElem?_eq_getElem hvs), getElem!_pos s.data.fns v hvs]
              · rw [getElem!_neg _ v (by rw [hsz]; exact hvs), getElem!_neg _ v hvs]) s.data.fns.size 0 (Nat.zero_le _) (by omega)
            rw [x1, x2, hsz]
            rw [x3, toFind_get e1 e2] at x4; omega
          have hu' : unkinded D' = 2 * toFindAll D' := rfl
          have others : ∀ j, f < j → D'.fns[j]? = s.data.fns[j]? := fun j hj => by rw [get, ite_eq_right (by omega)]
          have hcall2 := OnCall.found hsz others (Nat.le_refl f) (rest := fr2 :: rest) ⟨⟨as, a1⟩, a2, a3⟩
          have key := kindLoop_runs u o m fr2 rest fr2.after { t1 with data := D' } hfit (by
              refine ⟨hcall2.2.1, ?_⟩
              have h5 := hcall2.2.2
              cases hf2 : fr2.fn with
              | none => rw [hf2] at h5; exact h5
              | some k => rw [hf2] at h5; exact h5.2)
            (.inr ⟨Nat.le_refl _, fun f' as' hc' => by
              rw [a1] at hc'; cases hc'
              exact ⟨g F, by show D'.fns[f]? = _; rw [get, ite_eq_left rfl, e1]; rfl, by simp [g]⟩⟩)
          show Exec (kindLoop u o m (fr2 :: rest)) { t1 with data := D' } _ _
          have eo : owed (fr :: fr2 :: rest) = stepsOf F.body + 1 + owed (fr2 :: rest) := by
            show (match fr.fn with | none => 0 | some _ => stepsOf fr.body + 1) + owed (fr2 :: rest) = _
            rw [hf, e3]
          refine key.mono ?_ ?_
          · rintro _ v ⟨g1, g2⟩
            dsimp only at g1
            rw [eo]
            simp only [List.map_cons, List.sum_cons]
            exact ⟨by omega, g2.entries.trans h1.entries, g2.pairs.trans h1.pairs, g2.fit, g2.size.trans hsz⟩
          · rintro _ v ⟨g1, g2, g3⟩
            dsimp only at g1
            rw [eo]
            simp only [List.map_cons, List.sum_cons]
            exact ⟨by omega, g2.trans h1.entries, g3.trans h1.pairs⟩

/-- **The kind of an expression**: its steps once; functions pay for their own bodies. -/
theorem kindOf_costs {n k : Nat} {body : Array RNode} (h : BodyFits n k body) (slots : Array Slot) (u o : Nat) : Costs n (kindOf body slots u o) (k + 1) := fun s hs hn => by
  have hl : KFrame.left { fn := none, body, slots, free := Array.replicate body.size false } ≤ k + 1 := by
    have := h.steps; show stepsOf body + 1 ≤ _; omega
  have ht : OnTop s.data { fn := none, body, slots, free := Array.replicate body.size false } [] :=
    ⟨show ∀ r ∈ body, ∀ f as, r.call? = some (f, as) → f < s.data.fns.size from fun r hr f as hc => Nat.lt_of_lt_of_le (h.calls r hr f as hc) hn, rfl⟩
  unfold kindOf
  refine Exec.get ((kindLoop_runs u o _ _ [] (k + 1) s hs ht (.inl hl)).mono ?_ ?_)
  · rintro _ t ⟨h1, h2⟩
    have h3 := h2.entries; have h4 := h2.pairs
    simp only [owed, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil] at h1
    exact ⟨trivial, by rw [h3, h4]; omega, h2.fit, by rw [h2.size]; exact Nat.le_refl _, .same h3 h4⟩
  · rintro _ t ⟨h1, h3, h4⟩
    simp only [owed, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil] at h1
    unfold Spent
    rw [h3, h4]; omega

end Haus.Compiled
