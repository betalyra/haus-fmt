import Haus.Compiled.Proofs.Building

/-!
# The work of the warnings (core §14, "Types without a value")

`compileTypes_runs`: all of `compileTypes`, its warnings included, takes at
most a constant number of steps for each definition, parameter, node, member,
argument, imported name and unknown attribute written, and for each entry of
the load cost. The part that `buildTypes_runs` leaves is `uninhabited`: its
graph has a place for each node of each instance and for each case that is
written there, and at most two edges for each member and argument
(`Waits.More`); a place is ready at most twice (`settle_takes`); and the
instances' nodes and members were all charged for (`instances_paid`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type}

/-! ## A node is part of at most one other -/

theorem Nest.parts_le {parts : Nat → List Nat} : ∀ {h lo v : Nat}, Nest parts h lo v → total (fun u => (parts u).length) (v + 1 - lo) lo ≤ v - lo
  | h + 1, lo, v, ht => by
    have l := ht.le
    unfold Nest at ht
    have key : ∀ (as : List Nat) (lo hi : Nat), Tiles (Nest parts h) as lo hi → total (fun u => (parts u).length) (hi - lo) lo + as.length ≤ hi - lo := by
      intro as
      induction as with
      | nil => intro lo hi ht; cases ht; simp [total]
      | cons a as ih =>
        intro lo hi ⟨t1, t2⟩
        have l1 := t1.le; have l2 := t2.le fun _ _ h => Nest.le h
        have h1 := Nest.parts_le t1
        have h2 := ih _ _ t2
        have e : hi - lo = (a + 1 - lo) + (hi - (a + 1)) := by omega
        have e' : lo + (a + 1 - lo) = a + 1 := by omega
        rw [e, total_add, e']
        simp only [List.length_cons]; omega
    have h1 := key _ _ _ ht
    have e : v + 1 - lo = (v - lo) + 1 := by omega
    have e' : lo + (v - lo) = v := by omega
    rw [e, total_add, e']
    simp only [total]; omega

theorem Resolved.Good.parts_le {R : Resolved} (h : R.Good) {k : Nat} (hk : k < R.defs.size) : total (fun v => (R.nodes[v]!).parts.length) (R.defs[k]!).count (R.defs[k]!).base ≤ (R.defs[k]!).count := by
  have hd := h.upto.defs k hk
  have := hd.root.1; have := hd.root.2
  have h1 := hd.nest.parts_le
  have e : (R.defs[k]!).base + (R.defs[k]!).count - 1 + 1 - (R.defs[k]!).base = (R.defs[k]!).count := by omega
  rw [e] at h1; omega

/-! ## The graph -/

/-- The places, edges and ready places. -/
def Waits.load (W : Waits) : Nat := W.users.size + edgesOf W.users + edgesOf W.next + W.ready.length

/-- `W'` is `W` with at most `k` places, edges and ready places more. -/
structure Waits.More (k : Nat) (W W' : Waits) : Prop where
  load : W'.load ≤ W.load + k
  next : W.next.size = W.users.size → W'.next.size = W'.users.size
  need : W.need.size = W.users.size → W'.need.size = W'.users.size
  users : W.users.size ≤ W'.users.size

theorem Waits.More.refl {k : Nat} (W : Waits) : More k W W := ⟨Nat.le_add_right _ _, id, id, Nat.le_refl _⟩
theorem Waits.More.trans {k m : Nat} {W W' W'' : Waits} (h : More k W W') (h' : More m W' W'') : More (k + m) W W'' :=
  ⟨by have := h.load; have := h'.load; omega, fun h0 => h'.next (h.next h0), fun h0 => h'.need (h.need h0), Nat.le_trans h.users h'.users⟩
theorem Waits.More.mono {k m : Nat} {W W' : Waits} (h : More k W W') (hk : k ≤ m) : More m W W' := ⟨by have := h.load; omega, h.next, h.need, h.users⟩

theorem Waits.leadTo_more (W : Waits) (p t : Nat) : More 1 W (W.leadTo p t) := by
  obtain ⟨users, next, need, ready, cases⟩ := W
  exact ⟨by have := edgesOf_modify next p t; simp only [load, leadTo]; omega, by simp [leadTo], by simp [leadTo], Nat.le_refl _⟩

theorem Waits.waitFor_more (W : Waits) (p t : Nat) : More 2 W (W.waitFor p t) := by
  obtain ⟨users, next, need, ready, cases⟩ := W
  exact ⟨by have := edgesOf_modify next p t; have := edgesOf_modify users t p; simp only [load, waitFor, Array.size_modify]; omega, by simp [waitFor], by simp [waitFor], by simp [waitFor]⟩

theorem Waits.isReady_more (W : Waits) (p : Nat) : More 1 W (W.isReady p) := ⟨by simp only [load, isReady, List.length_cons]; omega, id, id, Nat.le_refl _⟩

theorem Waits.setNeed_more (W : Waits) (p n : Nat) : More 0 W { W with need := W.need.set! p n } := ⟨Nat.le_refl _, id, fun h => by simpa using h, Nat.le_refl _⟩

theorem waitArgs_takes (T : Types) (base : Array Nat) (i q : Nat) : ∀ (as : List Nat) (W : Waits), StepsLe (waitArgs T base i q as W : M σ _) as.length (W.More (2 * as.length))
  | [], W => .pure (.refl W)
  | a :: as, W => by
    unfold waitArgs
    exact (StepsLe.tick ((waitArgs_takes T base i q as _).imp fun W' h => ((W.waitFor_more _ _).trans h).mono (by simp only [List.length_cons]; omega))).le (by simp; omega)

theorem ownCases_takes (T : Types) (base : Array Nat) (i : Nat) : ∀ (cs : List CCase) (W : Waits), StepsLe (ownCases T base i cs W : M σ _) (cs.length + (cs.map CCase.own).sum) (W.More (3 * (cs.map CCase.own).sum))
  | [], W => .pure (.refl W)
  | c :: cs, W => by
    obtain ⟨users, next, need, ready, cases⟩ := W
    unfold ownCases
    refine (StepsLe.tick (m := c.own + (cs.length + (cs.map CCase.own).sum)) ?_).le (by simp only [List.length_cons, List.map_cons, List.sum_cons]; omega)
    split
    · exact ((ownCases_takes T base i cs _).mono (Nat.le_add_left _ _)) fun W' h => h.mono (by simp only [List.map_cons, List.sum_cons]; omega)
    · next hc =>
      simp only [Bool.or_eq_true, not_or, Bool.not_eq_true] at hc
      have e : c.own = c.args.size := by unfold CCase.own; rw [hc.1]; rfl
      have hpos : 0 < c.args.size := by have := hc.2; simp only [Array.isEmpty, decide_eq_false_iff_not] at this; omega
      rw [e]
      refine ((waitArgs_takes T base i users.size c.args.toList _).le (by simp)).bind fun W1 h1 => (ownCases_takes T base i cs W1).imp fun W2 h2 => ?_
      have h0 : Waits.More 1 { users, next, need, ready, cases } { users := users.push #[], next := next.push #[], need := need.push 0, ready, cases := cases.insert (c.args[0]!, i) users.size } :=
        ⟨by simp only [Waits.load, edgesOf_push, Array.size_push]; simp; omega, by simp, by simp, by simp⟩
      refine ((h0.trans h1).trans h2).mono ?_
      simp only [List.map_cons, List.sum_cons, e, Array.length_toList]; omega

/-- What a node takes: itself, its members, and the arguments of the cases written there. -/
def placeCost (T : Types) (v : Nat) : Nat := 1 + (T.shapes[v]!).len + (T.shapes[v]!).own

theorem casesAt_takes (T : Types) (base : Array Nat) (i : Nat) : ∀ (m v : Nat) (W : Waits), StepsLe (casesAt T base i m v W : M σ _) (total (placeCost T) m v) (W.More (3 * total (placeCost T) m v))
  | 0, _, W => .pure (.refl W)
  | m + 1, v, W => by
    unfold casesAt
    simp only [total, placeCost]
    split
    · next cl cs ix hs =>
      simp only [hs, Shape.len, Shape.own]
      refine (StepsLe.tick ((ownCases_takes T base i cs.toList W).bind fun W1 h1 => (casesAt_takes T base i m (v + 1) W1).imp fun W2 h2 => (h1.trans h2).mono ?_)).le ?_
      · omega
      · rw [Array.length_toList]; omega
    · exact (StepsLe.tick ((casesAt_takes T base i m (v + 1) W).imp fun W2 h2 => h2.mono (by omega))).le (by omega)

/-- What an instance takes. -/
def instCost (T : Types) (i : Inst) : Nat := 1 + total (placeCost T) (T.defs[i.d]!).count (T.defs[i.d]!).base

theorem allCases_takes (T : Types) (base : Array Nat) : ∀ (is : List Inst) (i : Nat) (W : Waits), StepsLe (allCases T base is i W : M σ _) (is.map (instCost T)).sum (W.More (3 * (is.map (instCost T)).sum))
  | [], _, W => .pure (.refl W)
  | inst :: is, i, W => by
    unfold allCases
    simp only [List.map_cons, List.sum_cons]
    exact (StepsLe.tick ((casesAt_takes T base i _ _ W).bind fun W1 h1 => (allCases_takes T base is (i + 1) W1).imp fun W2 h2 => (h1.trans h2).mono (by simp only [instCost]; omega))).le (by simp only [instCost]; omega)

theorem fieldWaits_takes (T : Types) (base : Array Nat) (i p : Nat) : ∀ (fs : List CField) (W : Waits), StepsLe (fieldWaits T base i p fs W : M σ _) fs.length (W.More (2 * fs.length))
  | [], W => .pure (.refl W)
  | f :: fs, W => by
    have h0 : W.More 2 (if f.optional then W.leadTo p (T.placeOf base ⟨f.ty, f.env.getD i⟩) else W.waitFor p (T.placeOf base ⟨f.ty, f.env.getD i⟩)) := by
      split
      · exact (W.leadTo_more _ _).mono (by omega)
      · exact W.waitFor_more _ _
    unfold fieldWaits
    exact (StepsLe.tick ((fieldWaits_takes T base i p fs _).imp fun W' h => (h0.trans h).mono (by simp only [List.length_cons]; omega))).le (by simp; omega)

theorem caseWaits_takes (i p : Nat) (closed : Bool) : ∀ (cs : List CCase) (W : Waits), StepsLe (caseWaits i p closed cs W : M σ _) cs.length (W.More (2 * cs.length))
  | [], W => .pure (.refl W)
  | c :: cs, W => by
    obtain ⟨users, next, need, ready, cases⟩ := W
    unfold caseWaits
    refine (StepsLe.tick (m := cs.length) ?_).le (by simp; omega)
    split
    · exact (caseWaits_takes i p closed cs _).imp fun W' h => ((Waits.isReady_more _ _).trans h).mono (by simp only [List.length_cons]; omega)
    · refine (caseWaits_takes i p closed cs _).imp fun W' h => (Waits.More.trans (k := 2) ?_ h).mono (by simp only [List.length_cons]; omega)
      refine ⟨?_, by simp, by simp, by simp⟩
      have := edgesOf_modify next p (cases.getD (c.args[0]!, c.env.getD i) 0)
      have := edgesOf_modify users (cases.getD (c.args[0]!, c.env.getD i) 0) p
      simp only [Waits.load, Array.size_modify]; omega

theorem placeWaits_takes (T : Types) (base : Array Nat) (inst : Inst) (i p v : Nat) (W : Waits) :
    StepsLe (placeWaits T base inst i p v W : M σ _) (T.shapes[v]!).len (W.More (4 + 2 * (T.shapes[v]!).len)) := by
  unfold placeWaits
  split
  · exact .pure ((W.isReady_more _).mono (by omega))
  · exact .pure ((W.waitFor_more _ _).mono (by omega))
  · exact .pure ((W.waitFor_more _ _).mono (by omega))
  · exact .pure ((W.waitFor_more _ _).mono (by omega))
  · exact .pure (((W.leadTo_more _ _).trans (Waits.isReady_more _ _)).mono (by omega))
  · exact .pure ((((W.waitFor_more _ _).trans (Waits.waitFor_more _ _ _)).trans (Waits.setNeed_more _ _ _)).mono (by omega))
  · cases T.shapes[v]! with
    | record cl fs ix rq =>
      simp only [Shape.len]
      refine ((fieldWaits_takes T base i p fs.toList W).bind (m := 0) fun W1 h1 => .pure ?_).le (by simp)
      split
      · exact (h1.trans (W1.isReady_more _)).mono (by simp only [Array.length_toList]; omega)
      · exact h1.mono (by simp only [Array.length_toList]; omega)
    | _ => exact .pure (.refl W)
  · cases T.shapes[v]! with
    | variant cl cs ix =>
      simp only [Shape.len]
      refine ((caseWaits_takes i p cl cs.toList W).bind (m := 0) fun W1 h1 => .pure ?_).le (by simp)
      have h2 := h1.trans (W1.setNeed_more p 1)
      split
      · exact h2.mono (by simp only [Array.length_toList]; omega)
      · exact (h2.trans (Waits.isReady_more _ _)).mono (by simp only [Array.length_toList]; omega)
    | _ => exact .pure (.refl W)

theorem instWaits_takes (T : Types) (base : Array Nat) (inst : Inst) (i : Nat) : ∀ (m p v : Nat) (W : Waits), StepsLe (instWaits T base inst i m p v W : M σ _) (total (placeCost T) m v) (W.More (4 * total (placeCost T) m v))
  | 0, _, _, W => .pure (.refl W)
  | m + 1, p, v, W => by
    unfold instWaits
    simp only [total]
    exact (StepsLe.tick ((placeWaits_takes T base inst i p v W).bind fun W1 h1 => (instWaits_takes T base inst i m (p + 1) (v + 1) W1).imp fun W2 h2 => (h1.trans h2).mono (by simp only [placeCost]; omega))).le
      (by simp only [placeCost]; omega)

theorem allWaits_takes (T : Types) (base : Array Nat) : ∀ (is : List Inst) (i : Nat) (W : Waits), StepsLe (allWaits T base is i W : M σ _) (is.map (instCost T)).sum (W.More (4 * (is.map (instCost T)).sum))
  | [], _, W => .pure (.refl W)
  | inst :: is, i, W => by
    unfold allWaits
    simp only [List.map_cons, List.sum_cons]
    exact (StepsLe.tick ((instWaits_takes T base inst i _ _ _ W).bind fun W1 h1 => (allWaits_takes T base is (i + 1) W1).imp fun W2 h2 => (h1.trans h2).mono (by simp only [instCost]; omega))).le (by simp only [instCost]; omega)

/-! ## The places with a value -/

/-- The places that still wait. -/
def lacking (need : Array Nat) : Nat := total (fun q => if need[q]! = 0 then 0 else 1) need.size 0

theorem lacking_le (need : Array Nat) : lacking need ≤ need.size := by
  have := total_le (f := fun q => if need[q]! = 0 then 0 else 1) (g := fun _ => 1) need.size 0 fun q _ _ => by split <;> omega
  rw [total_const] at this; unfold lacking; omega

/-- A place gets ready when it stops waiting, so once. -/
theorem serve_takes : ∀ (qs : List Nat) (need : Array Nat) (ready : List Nat), StepsLe (serve qs need ready : M σ _) qs.length fun r => r.2.length + lacking r.1 ≤ ready.length + lacking need
  | [], _, _ => .pure (Nat.le_refl _)
  | q :: qs, need, ready => by
    unfold serve
    refine (StepsLe.tick (m := qs.length) ?_).le (by simp; omega)
    split
    · exact serve_takes qs need ready
    · next n hn =>
      have hq : q < need.size := by
        refine Decidable.byContradiction fun hc => ?_
        rw [getElem!_neg need q hc] at hn; cases hn
      refine (serve_takes qs _ _).imp fun r h => Nat.le_trans h ?_
      have h1 := total_set (f := fun q => if need[q]! = 0 then 0 else 1) (f' := fun u => if (need.set! q n)[u]! = 0 then 0 else 1) (u := q)
        (fun v hv => by simp only [state_set hq, ite_eq_right hv]) need.size 0 (Nat.zero_le _) (by omega)
      simp only [state_set hq, ite_true, hn] at h1
      have e : (need.set! q n).size = need.size := by simp
      unfold lacking
      rw [e]
      simp only [state_set hq]
      by_cases h0 : n = 0
      · subst h0; simp at h1 ⊢; omega
      · simp [h0] at h1 ⊢; omega

/-- The edges of the places that weren't taken yet. -/
def edgesLeft (users : Array (Array Nat)) (has : Array Bool) : Nat := total (fun p => if has[p]! then 0 else (users[p]!).size) users.size 0

theorem settle_takes (users : Array (Array Nat)) : ∀ (m : Nat) (ready : List Nat) (need : Array Nat) (has : Array Bool), ready.length + lacking need ≤ m → has.size = users.size →
    StepsLe (settle users m ready need has : M σ _) (ready.length + lacking need + edgesLeft users has) fun _ => True
  | m, [], _, _, _, _ => by unfold settle; exact .pure trivial
  | 0, _ :: _, _, _, h, _ => by simp only [List.length_cons] at h; omega
  | m + 1, p :: ready, need, has, h, hs => by
    simp only [List.length_cons] at h ⊢
    unfold settle
    split
    · exact (StepsLe.tick (settle_takes users m ready need has (by omega) hs)).le (by omega)
    · next hp =>
      have hl : edgesLeft users (has.set! p true) + (users[p]!).size ≤ edgesLeft users has := by
        by_cases hlt : p < users.size
        · have get : ∀ u : Nat, (has.set! p true)[u]! = if u = p then true else has[u]! := fun u => by
            by_cases hu : u = p
            · subst hu; simp [hs, hlt]
            · simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds, ite_eq_right hu]
              rw [Array.getElem?_setIfInBounds_ne (Ne.symm hu)]
          have h1 := total_set (f := fun p => if has[p]! then 0 else (users[p]!).size) (f' := fun u => if (has.set! p true)[u]! then 0 else (users[u]!).size) (u := p)
            (fun v hv => by simp only [get, ite_eq_right hv]) users.size 0 (Nat.zero_le _) (by omega)
          simp only [get, ite_true, ite_eq_right hp] at h1
          unfold edgesLeft
          simp only [get]; omega
        · have e : users[p]! = #[] := getElem!_neg users p hlt
          have e' : has.set! p true = has := by rw [Array.set!_eq_setIfInBounds, Array.setIfInBounds_eq_of_size_le (by omega)]
          rw [e, e']; exact Nat.le_refl _
      refine (StepsLe.tick (((serve_takes (users[p]!).toList need ready).le (k' := (users[p]!).size) (by simp)).bind (m := ready.length + lacking need + edgesLeft users (has.set! p true)) fun r hr =>
        (settle_takes users m r.2 r.1 _ (by omega) (by simpa using hs)).le (by omega))).le (by omega)

/-! ## The first places of the instances -/

/-- The nodes of the instances `is`. -/
def nodesOf (defs : Array TDef) (is : List Inst) : Nat := (is.map fun i => (defs[i.d]!).count).sum

/-- Each instance has a range of places of its own: a sum over one place in each is at most one over all. -/
theorem basesOf_takes (defs : Array TDef) : ∀ (is : List Inst) (n : Nat) (base : Array Nat), StepsLe (basesOf defs is n base : M σ _) is.length fun r =>
    r.2 = n + nodesOf defs is ∧ (∀ j, j < base.size → r.1[j]! = base[j]!) ∧
    ∀ f off : Nat → Nat, (∀ j i, is[j]? = some i → off (base.size + j) < (defs[i.d]!).count) → total (fun j => f (r.1[j]! + off j)) is.length base.size ≤ total f (nodesOf defs is) n
  | [], n, base => .pure ⟨rfl, fun _ _ => rfl, fun _ _ _ => Nat.le_refl _⟩
  | i :: is, n, base => by
    unfold basesOf
    refine (StepsLe.tick ((basesOf_takes defs is _ _).imp fun r h => ?_)).le (by simp; omega)
    obtain ⟨h1, h2, h3⟩ := h
    simp only [Array.size_push] at h2 h3
    refine ⟨by rw [h1]; simp only [nodesOf, List.map_cons, List.sum_cons]; omega, fun j hj => by rw [h2 j (by omega), push_lt hj], fun f off ho => ?_⟩
    have e : r.1[base.size]! = n := by rw [h2 _ (Nat.lt_succ_self _), push_size]
    have h4 := h3 f off fun j i hj => by have := ho (j + 1) i (by simpa using hj); rw [Nat.add_assoc, Nat.add_comm 1]; exact this
    have h5 := ho 0 i rfl
    have h6 := total_part f (m := (defs[i.d]!).count) (v := n) (m' := 1) (v' := n + off base.size) (Nat.le_add_right _ _) (by simp only [Nat.add_zero] at h5; omega)
    have e' : nodesOf defs (i :: is) = (defs[i.d]!).count + nodesOf defs is := by simp [nodesOf]
    rw [e', total_add, List.length_cons, total, e]
    simp only [total] at h6
    omega

/-- The place of the type of the instance `i`. -/
def Types.rootAt (T : Types) (base : Array Nat) (i : Nat) : Nat := T.placeOf base ⟨(T.defs[(T.insts[i]!).d]!).root, i⟩

theorem emptyInsts_takes (T : Types) (base : Array Nat) (has : Array Bool) (f : Nat → Nat) : ∀ (is : List Inst) (i : Nat) (out : Array (Nat × Nat)), (∀ j x, is[j]? = some x → T.insts[i + j]! = x) →
    StepsLe (emptyInsts T base has is i out : M σ _) is.length fun r => (r.toList.map fun p => f p.2).sum ≤ (out.toList.map fun p => f p.2).sum + total (fun j => f (T.rootAt base j)) is.length i
  | [], _, _, _ => .pure (Nat.le_refl _)
  | x :: is, i, out, h => by
    have e : T.insts[i]! = x := h 0 x rfl
    unfold emptyInsts
    refine (StepsLe.tick ((emptyInsts_takes T base has f is (i + 1) _ fun j y hj => by have := h (j + 1) y (by simpa using hj); rw [← this]; congr 1; omega).imp fun r hr => ?_)).le (by simp; omega)
    simp only [List.length_cons, total]
    have e' : f (T.placeOf base ⟨(T.defs[x.d]!).root, i⟩) = f (T.rootAt base i) := by unfold Types.rootAt; rw [e]
    split at hr
    · omega
    · simp only [Array.toList_push, List.map_append, List.sum_append, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, e'] at hr; omega

theorem tellEmpty_takes (T : Types) (next : Array (Array Nat)) (comp sizes : Array Nat) : ∀ (es : List (Nat × Nat)) (told : Std.HashSet Nat), StepsLe (tellEmpty T next comp sizes es told : M σ Unit) (es.map fun e => 1 + (next[e.2]!).size).sum fun _ => True
  | [], _ => .pure trivial
  | (d, r) :: es, told => by
    unfold tellEmpty
    simp only [List.map_cons, List.sum_cons]
    exact StepsLe.tick (.ite (.warn (tellEmpty_takes T next comp sizes es _)) (tellEmpty_takes T next comp sizes es _))

/-! ## All of it -/

/-- **The warning for types without a value** takes a constant number of steps for each node of each instance, each member of it and each argument of its cases. -/
theorem uninhabited_takes (T : Types) (hroot : ∀ i ∈ T.insts, (T.defs[i.d]!).root - (T.defs[i.d]!).base < (T.defs[i.d]!).count) :
    StepsLe (uninhabited T : M σ Unit) (2 * T.insts.size + 10 * nodesOf T.defs T.insts.toList + 58 * (T.insts.toList.map (instCost T)).sum) fun _ => True := by
  generalize hA : (T.insts.toList.map (instCost T)).sum = A
  generalize hP : nodesOf T.defs T.insts.toList = P
  unfold uninhabited
  refine ((basesOf_takes T.defs T.insts.toList 0 (Array.mkEmpty T.insts.size)).bind (m := T.insts.size + 10 * P + 58 * A) fun r hr => ?_).le (by simp; omega)
  obtain ⟨base, n⟩ := r
  obtain ⟨h1, _, h3⟩ := hr
  dsimp only at h1 h3 ⊢
  rw [hP, Nat.zero_add] at h1
  subst h1
  refine (StepsLe.tick (m := T.insts.size + 9 * n + 58 * A) ?_).le (by omega)
  refine ((allCases_takes T base T.insts.toList 0 _).bind (m := T.insts.size + 9 * n + 57 * A) fun W1 hW1 => ?_).le (by omega)
  refine ((allWaits_takes T base T.insts.toList 0 W1).bind (m := T.insts.size + 9 * n + 56 * A) fun W2 hW2 => ?_).le (by omega)
  have hW := hW1.trans hW2
  rw [hA] at hW
  have edges0 : edgesOf (Array.replicate n #[]) = 0 := by
    rw [edgesOf_total]
    have : total (fun u => ((Array.replicate n (#[] : Array Nat))[u]!).size) (Array.replicate n (#[] : Array Nat)).size 0 ≤ total (fun _ => 0) (Array.replicate n (#[] : Array Nat)).size 0 := total_le _ _ fun u _ hu => by
      rw [getElem!_pos _ u (by omega)]; simp
    rw [total_const] at this; omega
  have hload := hW.load
  have hnext := hW.next (by simp)
  have hneed := hW.need (by simp)
  have husers := hW.users
  simp only [Waits.load, edges0, Array.size_replicate, List.length_nil] at hload husers
  obtain ⟨users, next, need, ready, cases⟩ := W2
  dsimp only at hload hnext hneed husers ⊢
  have hlack := lacking_le need
  refine (StepsLe.tick (m := T.insts.size + 8 * n + 49 * A) ?_).le (by omega)
  refine ((settle_takes users (users.size + ready.length) ready need (Array.replicate users.size false) (by omega) (by simp)).bind (m := T.insts.size + 7 * n + 42 * A) fun has _ => ?_).le ?_
  rotate_left
  · have : edgesLeft users (Array.replicate users.size false) ≤ edgesOf users := by
      rw [edgesOf_total]; exact total_le _ _ fun u _ _ => by split <;> omega
    omega
  refine ((emptyInsts_takes T base has (fun r => 1 + (next[r]!).size) T.insts.toList 0 #[] fun j x hj => ?_).bind (m := 7 * n + 42 * A) fun empty he => ?_).le (by rw [Array.length_toList]; omega)
  · rw [Nat.zero_add]; exact getElem!_of (by rw [← Array.getElem?_toList]; exact hj)
  have h4 := h3 (fun r => 1 + (next[r]!).size) (fun j => (T.defs[(T.insts[j]!).d]!).root - (T.defs[(T.insts[j]!).d]!).base) fun j i hj => by
    have hj' : (Array.mkEmpty (α := Nat) T.insts.size).size + j = j := by simp
    have e : T.insts[j]! = i := getElem!_of (by rw [← Array.getElem?_toList]; exact hj)
    rw [hj', e]
    exact hroot i (Array.mem_toList_iff.mp (List.mem_of_getElem? hj))
  have h5 : (empty.toList.map fun p => 1 + (next[p.2]!).size).sum ≤ n + edgesOf next := by
    have e : (Array.mkEmpty (α := Nat) T.insts.size).size = 0 := by simp
    have e' : total (fun r => 1 + (next[r]!).size) n 0 = 1 * n + total (fun r => (next[r]!).size) n 0 := by rw [total_sum, total_const]
    rw [e, hP, e'] at h4
    have h6 := total_part (fun r => (next[r]!).size) (m := next.size) (v := 0) (m' := n) (v' := 0) (Nat.le_refl _) (by omega)
    rw [← edgesOf_total] at h6
    refine Nat.le_trans he ?_
    show 0 + total (fun j => 1 + (next[T.rootAt base j]!).size) T.insts.toList.length 0 ≤ _
    rw [Nat.zero_add]
    refine Nat.le_trans h4 ?_
    omega
  refine .ite (.pure trivial) ?_
  refine ((scc_takes next).bind (m := 3 * n + 14 * A) fun comp hc => ?_).le (by omega)
  refine ((sizesOf_takes users.size comp).bind (m := 2 * n + 7 * A) fun sizes _ => ?_).le (by rw [hc.1]; omega)
  exact (tellEmpty_takes T next comp sizes empty.toList {}).le (by omega)

/-- **… which is at most 186 for each entry that the instances were charged for.** -/
theorem Laid.uninhabited_takes {R : Resolved} {S F : Array Follow} {defs : Array TDef} {st st' : TSt} {closed : Array Nat} {shapes : Array Shape} (h : Laid R S F defs st st' closed shapes) :
    StepsLe (uninhabited (Laid.types R defs st' closed shapes) : M σ Unit) (186 * sizesIn defs st') fun _ => True := by
  obtain ⟨count, hF⟩ := h.shapes
  have hR := h.made.known.good
  -- Every instance is of a definition that is there.
  have hd : ∀ i ∈ st'.insts.toList, i.d < R.defs.size := fun i hi => by
    obtain ⟨j, hj, he⟩ := List.getElem_of_mem hi
    have hj' : j < st'.insts.size := by simpa using hj
    have e : st'.insts[j]! = i := by rw [getElem!_pos st'.insts j hj']; simpa using he
    rw [← e, (h.headed.same j).1]
    exact (h.made.ok.insts j (by rw [← h.headed.insts]; exact hj')).d
  have cost : ∀ i ∈ st'.insts.toList, instCost (Laid.types R defs st' closed shapes) i ≤ 3 * (defs[i.d]!).size := fun i hi => by
    have hk := hd i hi
    obtain ⟨d1, d2, _, _⟩ := h.made.defs.same _ hk
    have h1 := h.sized _ hk
    have h2 := hR.parts_le hk
    have h3 := hR.root hk
    have h4 : total (fun v => (shapes[v]!).own) (R.defs[i.d]!).count (R.defs[i.d]!).base ≤ (R.defs[i.d]!).count := Nat.le_trans (total_le _ _ fun v _ _ => hF.own v) h2
    have e : instCost (Laid.types R defs st' closed shapes) i = 1 + total (fun v => 1 + (shapes[v]!).len + (shapes[v]!).own) (R.defs[i.d]!).count (R.defs[i.d]!).base := by
      unfold instCost; dsimp only [Laid.types]; rw [d1, d2]; rfl
    rw [e, total_sum, total_sum, total_const]
    have := h3.1; have := h3.2
    omega
  have size : ∀ i ∈ st'.insts.toList, 1 ≤ (defs[i.d]!).size ∧ (defs[i.d]!).count ≤ (defs[i.d]!).size := fun i hi => by
    have hk := hd i hi
    have h1 := h.sized _ hk
    have h3 := hR.root hk
    rw [(h.made.defs.same _ hk).2.1]
    have := h3.1; have := h3.2
    omega
  refine (Compiled.uninhabited_takes _ fun i hi => ?_).le ?_
  · have hk := hd i (Array.mem_toList_iff.mpr hi)
    obtain ⟨d1, d2, d3, _⟩ := h.made.defs.same _ hk
    dsimp only [Laid.types]
    rw [d1, d2, d3]
    have h3 := hR.root hk
    have := h3.1; have := h3.2
    omega
  · have s1 := sum_map_le st'.insts.toList cost
    rw [sum_map_mul] at s1
    have s2 := sum_map_le st'.insts.toList fun i hi => (size i hi).2
    have s3 := sum_map_le st'.insts.toList fun i hi => (size i hi).1
    rw [sum_map_one, Array.length_toList] at s3
    have e1 : nodesOf (Laid.types R defs st' closed shapes).defs (Laid.types R defs st' closed shapes).insts.toList = (st'.insts.toList.map fun i => (defs[i.d]!).count).sum := rfl
    have e2 : (Laid.types R defs st' closed shapes).insts = st'.insts := rfl
    rw [e1, e2]
    unfold sizesIn
    omega

theorem tellAttrs_takes (u : Nat) : ∀ as : List Attr, StepsLe (tellAttrs u as : M σ Unit) as.length fun _ => True
  | [] => .pure trivial
  | a :: as => by unfold tellAttrs; exact (StepsLe.tick (.warn (tellAttrs_takes u as))).le (by simp; omega)

theorem tellUnits_takes : ∀ (us : List SUnit) (u : Nat), StepsLe (tellUnits us u : M σ Unit) (typeWeight us) fun _ => True
  | [], _ => .pure trivial
  | unit :: us, u => by
    unfold tellUnits
    refine (StepsLe.tick ((tellAttrs_takes u unit.file.unknownAttrs.toList).bind fun _ _ => tellUnits_takes us (u + 1))).le ?_
    simp only [typeWeight, List.map_cons, List.sum_cons, File.typeWeight, Array.length_toList]; omega

/--
**The work of compiling the types** (core §14, "The work of loading"): at
most 6401 steps for each definition, parameter, node, member, argument,
imported name and unknown attribute written, and 456 for each entry of the
load cost, whether loading ends or fails; and no loop ends by its fuel.
-/
theorem compileTypes_runs {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) (lenient : Bool) {s : LoadSt TSt} (h0 : s.data = {}) (hc : s.cost ≤ loadBudget) :
    Exec (compileTypes units lenient) s (fun T t => (∃ F, T.sound F = true) ∧ t.work ≤ s.work + 6401 * allWeight units + 456 * t.entries + 1 ∧ t.cost ≤ loadBudget)
      (fun e t => e.code ≠ .outOfFuel ∧ t.work ≤ s.work + 6401 * allWeight units + 456 * t.entries + 1 ∧ t.cost ≤ loadBudget) := by
  unfold compileTypes
  refine Exec.bind ((buildTypes_runs hp lenient h0 hc).mono ?_ fun e t h => ⟨h.1, by have := h.2.work; omega, h.2.cost⟩)
  rintro ⟨T, S⟩ t ⟨⟨⟨R, F, defs, st, st', closed, shapes, he, hl, _, hs⟩, _⟩, hpaid⟩
  have hw := hpaid.work
  dsimp only at he hs ⊢
  subst he
  refine Exec.takes hl.uninhabited_takes (fun e u he hu => ⟨he, by have := hu.work; have := hu.entries; omega, by rw [hu.cost]; exact hpaid.cost⟩) fun _ u _ hu => ?_
  have h1 := hu.work; have h2 := hu.entries
  have ew : typeWeight units.toList = allWeight units := rfl
  refine Exec.takes (tellUnits_takes units.toList 0) (fun e v he hv => ⟨he, by have := hv.work; have := hv.entries; omega, by rw [hv.cost, hu.cost]; exact hpaid.cost⟩) fun _ v _ hv => ?_
  exact Exec.pure ⟨⟨S, hl.sound⟩, by have := hv.work; have := hv.entries; omega, by rw [hv.cost, hu.cost]; exact hpaid.cost⟩

/-- The definitions that are compiled are written in the files. -/
theorem compileTypes_defs {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) {lenient : Bool} {s t : LoadSt TSt} {T : Types} (h0 : s.data = {}) (hc : s.cost ≤ loadBudget) (h : compileTypes units lenient s = .ok T t) : T.defs.size ≤ allWeight units := by
  unfold compileTypes at h
  simp only [Bind.bind, EStateM.bind] at h
  cases hb : buildTypes units lenient s with
  | error e t1 => rw [hb] at h; cases h
  | ok r t1 =>
    have h1 := ((buildTypes_runs hp lenient h0 hc).ok hb).1.2.1
    rw [hb] at h
    dsimp only at h
    split at h
    · split at h
      · cases h; exact h1
      · cases h
    · cases h

end Haus.Compiled
