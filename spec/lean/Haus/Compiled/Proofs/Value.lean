import Haus.Compiled.Proofs.Cost

/-!
# The rule of a value means what is written (rules.md §4.2, §9.1)

`RuleParts.decides`: the clause of a case, run on the arguments of a value as
`TRule.check` runs it, decides what its conditions say as they are written,
each name being the part of the value that its place in the binder says.
That a name which no condition reads takes no work (rules.md §7.4) changes
nothing: a clause gives the same whatever stands in a place that it doesn't
read (`run_unread`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang Haus.Schema

/-! ## What a clause doesn't read -/

/-- `vs` and `vs'` have the same in every place that is read. -/
def Alikes (read : Array Bool) (vs vs' : Array V) : Prop :=
  vs.size = vs'.size ∧ read.size = vs.size ∧ ∀ a : Nat, read[a]! = true → vs[a]! = vs'[a]!

/-- The place `a` is marked, if there is such a place. -/
def Marked (read : Array Bool) (a : Nat) : Prop := a < read.size → read[a]! = true

theorem Alikes.at {read : Array Bool} {vs vs' : Array V} (h : Alikes read vs vs') {a : Nat} (ha : Marked read a) : vs[a]! = vs'[a]! := by
  by_cases hlt : a < read.size
  · exact h.2.2 a (ha hlt)
  · have h1 := h.1
    have h2 := h.2.1
    rw [getElem!_neg vs a (by omega), getElem!_neg vs' a (by omega)]

theorem Alikes.set {read : Array Bool} {vs vs' : Array V} (h : Alikes read vs vs') (d : Nat) (v : V) : Alikes read (vs.set! d v) (vs'.set! d v) := by
  refine ⟨by simp [h.1], by simp [h.2.1], fun a ha => ?_⟩
  have := h.2.2 a ha
  have hs := h.1
  simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds, Array.getElem?_setIfInBounds] at this ⊢
  by_cases hd : d = a
  · simp [hd, hs]
  · simp [hd, this]

theorem opChars_congr {get get' : Nat → V} {o : Op} (h : ∀ a ∈ o.operands, get a = get' a) : o.chars get = o.chars get' := by
  have key : ∀ (l : List Nat) (n : Nat), (∀ a ∈ l, get a = get' a) → l.foldl (fun n a => max n (get a).chars) n = l.foldl (fun n a => max n (get' a).chars) n := by
    intro l
    induction l with
    | nil => intro n _; rfl
    | cons a l ih => intro n h; rw [List.foldl_cons, List.foldl_cons, h a List.mem_cons_self]; exact ih _ fun b hb => h b (List.mem_cons_of_mem _ hb)
  unfold Op.chars
  split
  all_goals first | exact key _ 0 h | rfl

theorem ops_unread {read : Array Bool} {sets : Array PSet} : ∀ (ops : List ROp) (vs vs' : Array V) (n : Nat), (∀ o ∈ ops, ∀ a ∈ o.op.operands, Marked read a) → Alikes read vs vs' →
    Alikes read (ops.foldl (ROp.run sets) (vs, n)).1 (ops.foldl (ROp.run sets) (vs', n)).1 ∧ (ops.foldl (ROp.run sets) (vs, n)).2 = (ops.foldl (ROp.run sets) (vs', n)).2 := by
  intro ops
  induction ops with
  | nil => intro vs vs' n _ h; exact ⟨h, rfl⟩
  | cons o ops ih =>
    intro vs vs' n hm h
    have ho : ∀ a ∈ o.op.operands, vs[a]! = vs'[a]! := fun a ha => h.at (hm o List.mem_cons_self a ha)
    rw [List.foldl_cons, List.foldl_cons]
    simp only [ROp.run]
    rw [opChars_congr (get := fun a => vs[a]!) (get' := fun a => vs'[a]!) ho, run_congr (get := fun a => vs[a]!) (get' := fun a => vs'[a]!) ho]
    exact ih _ _ _ (fun p hp => hm p (List.mem_cons_of_mem _ hp)) (h.set _ _)

/-- Two computations that give the same, on places alike. -/
def RunsAlike {α : Type} (read : Array Bool) (x y : DM (α × Array V)) : Prop :=
  ∀ m, match x m, y m with
    | .ok a m1, .ok b m2 => a.1 = b.1 ∧ Alikes read a.2 b.2 ∧ m1 = m2
    | .error e m1, .error e' m2 => e = e' ∧ m1 = m2
    | _, _ => False

theorem RunsAlike.pure {α : Type} {read : Array Bool} (a : α) {vs vs' : Array V} (h : Alikes read vs vs') : RunsAlike read (Pure.pure (a, vs)) (Pure.pure (a, vs')) :=
  fun _ => ⟨rfl, h, rfl⟩

theorem RunsAlike.spend {α : Type} {read : Array Bool} (n : Nat) {f g : DM (α × Array V)} (h : RunsAlike read f g) :
    RunsAlike read (Compiled.spend n >>= fun _ => f) (Compiled.spend n >>= fun _ => g) := by
  intro m
  simp only [Bind.bind, EStateM.bind]
  cases Compiled.spend n m with
  | ok _ m1 => exact h m1
  | error e m1 => exact ⟨rfl, rfl⟩

theorem RunsAlike.bind {α β : Type} {read : Array Bool} {x y : DM (α × Array V)} {f g : α × Array V → DM (β × Array V)} (h : RunsAlike read x y)
    (h' : ∀ a vs vs', Alikes read vs vs' → RunsAlike read (f (a, vs)) (g (a, vs'))) : RunsAlike read (x >>= f) (y >>= g) := by
  intro m
  have h1 := h m
  simp only [Bind.bind, EStateM.bind]
  cases hx : x m with
  | error e m1 =>
    cases hy : y m with
    | error e' m2 => rw [hx, hy] at h1; exact h1
    | ok b m2 => rw [hx, hy] at h1; exact h1.elim
  | ok a m1 =>
    cases hy : y m with
    | error e' m2 => rw [hx, hy] at h1; exact h1.elim
    | ok b m2 =>
      rw [hx, hy] at h1
      obtain ⟨a, vs⟩ := a
      obtain ⟨b, vs'⟩ := b
      obtain ⟨rfl, h2, rfl⟩ := h1
      exact h' a vs vs' h2 m1

/-- What a condition reads is marked. -/
def CondMarked (read : Array Bool) (c : RCond) : Prop := (∀ o ∈ c.ops.toList, ∀ a ∈ o.op.operands, Marked read a) ∧ Marked read c.root ∧ ∀ a ∈ c.floats, Marked read a

theorem cond_unread {read : Array Bool} {sets : Array PSet} {c : RCond} (hc : CondMarked read c) {vs vs' : Array V} (h : Alikes read vs vs') :
    RunsAlike read (c.run sets vs) (c.run sets vs') := by
  unfold RCond.run
  rw [← Array.foldl_toList, ← Array.foldl_toList]
  obtain ⟨h1, h2⟩ := ops_unread (sets := sets) c.ops.toList vs vs' 0 hc.1 h
  generalize c.ops.toList.foldl (ROp.run sets) (vs, 0) = a at h1 h2
  generalize c.ops.toList.foldl (ROp.run sets) (vs', 0) = b at h1 h2
  obtain ⟨a1, a2⟩ := a
  obtain ⟨b1, b2⟩ := b
  dsimp only at h1 h2 ⊢
  subst h2
  have hf : (c.floats.any fun a => a1[a]! == .flt .nan) = c.floats.any fun a => b1[a]! == .flt .nan := by
    rw [Bool.eq_iff_iff, Array.any_eq_true', Array.any_eq_true']
    exact exists_congr fun a => and_congr_right fun ha => by rw [h1.at (hc.2.2 a ha)]
  rw [hf, h1.at hc.2.1]
  exact RunsAlike.spend _ (RunsAlike.pure _ h1)

theorem conds_unread {read : Array Bool} {sets : Array PSet} {dflt : String} : ∀ (cs : List RCond) (vs vs' : Array V), (∀ c ∈ cs, CondMarked read c) → Alikes read vs vs' →
    RunsAlike read (runConds sets dflt cs vs) (runConds sets dflt cs vs') := by
  intro cs
  induction cs with
  | nil => intro vs vs' _ h; exact RunsAlike.pure _ h
  | cons c cs ih =>
    intro vs vs' hc h
    unfold runConds
    refine (cond_unread (hc c List.mem_cons_self) h).bind fun ok vs vs' h => ?_
    dsimp only
    cases ok
    · exact RunsAlike.pure _ h
    · exact ih _ _ (fun d hd => hc d (List.mem_cons_of_mem _ hd)) h

theorem putCaps_unread {read : Array Bool} {w : Array Char} {at_ : Array (Option Nat)} {caps : Array RCap} {vs vs' : Array V} (h : Alikes read vs vs') :
    Alikes read (putCaps w at_ caps vs) (putCaps w at_ caps vs') := by
  unfold putCaps
  rw [← Array.foldl_toList, ← Array.foldl_toList]
  generalize caps.toList = l
  induction l generalizing vs vs' with
  | nil => exact h
  | cons c l ih => rw [List.foldl_cons, List.foldl_cons]; exact ih (h.set _ _)

/-- What a check after a match reads is marked. -/
def CheckMarked (read : Array Bool) : RCheck → Prop
  | .range _ _ _ => True
  | .conds _ _ conds => ∀ c ∈ conds.toList, CondMarked read c

theorem checks_unread {read : Array Bool} {sets : Array PSet} {msg : Option String} {w : Array Char} {at_ : Array (Option Nat)} : ∀ (chs : List RCheck) (vs vs' : Array V),
    (∀ c ∈ chs, CheckMarked read c) → Alikes read vs vs' → RunsAlike read (runChecks sets msg w at_ chs vs) (runChecks sets msg w at_ chs vs') := by
  intro chs
  induction chs with
  | nil => intro vs vs' _ h; exact RunsAlike.pure _ h
  | cons ch chs ih =>
    intro vs vs' hc h
    have ih := fun vs vs' h => ih vs vs' (fun d hd => hc d (List.mem_cons_of_mem _ hd)) h
    cases ch with
    | range t lo hi =>
      unfold runChecks
      refine RunsAlike.spend _ ?_
      cases rangeFails lo hi (capVal w at_ t true)
      · exact ih _ _ h
      · exact RunsAlike.pure _ h
    | conds t caps conds =>
      unfold runChecks
      refine RunsAlike.spend _ ?_
      cases (at_.getD (2 * t) none).isNone
      · refine RunsAlike.spend _ ((conds_unread _ _ _ (hc _ List.mem_cons_self) (putCaps_unread h)).bind fun r vs vs' h => ?_)
        dsimp only
        cases r with
        | some m => exact RunsAlike.pure _ h
        | none => exact ih _ _ h
      · exact ih _ _ h

/-- What a condition of a clause reads is marked. -/
def ItemMarked (read : Array Bool) : RItem → Prop
  | .expr c => CondMarked read c
  | .is i => Marked read i.arg ∧ ∀ c ∈ i.checks.toList, CheckMarked read c

theorem is_unread {read : Array Bool} {sets : Array PSet} {i : RIs} (hi : ItemMarked read (.is i)) {vs vs' : Array V} (h : Alikes read vs vs') :
    RunsAlike read (i.run sets vs) (i.run sets vs') := by
  unfold RIs.run
  rw [← h.at hi.1]
  cases vs[i.arg]! with
  | text s len =>
    dsimp only
    refine RunsAlike.spend _ ?_
    cases i.bound.any (len > ·)
    · refine RunsAlike.spend _ ?_
      cases (i.matcher.run s.toList).1 with
      | none => exact RunsAlike.pure _ h
      | some at_ =>
        refine (checks_unread _ _ _ hi.2 h).bind fun r vs vs' h => ?_
        dsimp only
        cases r with
        | some m => exact RunsAlike.pure _ h
        | none => exact RunsAlike.spend _ (RunsAlike.pure _ (putCaps_unread h))
    · exact RunsAlike.pure _ h
  | _ => exact RunsAlike.pure _ h

/-- **A clause gives the same whatever stands in the places that it doesn't read.** -/
theorem items_unread {read : Array Bool} {sets : Array PSet} : ∀ (its : List RItem) (vs vs' : Array V), (∀ it ∈ its, ItemMarked read it) → Alikes read vs vs' →
    runItems sets its vs = runItems sets its vs' := by
  -- The places are only for what follows.
  have next : ∀ {α : Type} {x y : DM (α × Array V)} {f : α × Array V → DM (Option String)}, RunsAlike read x y → (∀ a vs vs', Alikes read vs vs' → f (a, vs) = f (a, vs')) →
      (x >>= f) = (y >>= f) := by
    intro α x y f h h'
    funext m
    have h1 := h m
    simp only [Bind.bind, EStateM.bind]
    cases hx : x m with
    | error e m1 =>
      cases hy : y m with
      | error e' m2 => rw [hx, hy] at h1; obtain ⟨rfl, rfl⟩ := h1; rfl
      | ok b m2 => rw [hx, hy] at h1; exact h1.elim
    | ok a m1 =>
      cases hy : y m with
      | error e' m2 => rw [hx, hy] at h1; exact h1.elim
      | ok b m2 =>
        rw [hx, hy] at h1
        obtain ⟨a, vs⟩ := a
        obtain ⟨b, vs'⟩ := b
        obtain ⟨rfl, h2, rfl⟩ := h1
        exact congrFun (h' a vs vs' h2) m1
  intro its
  induction its with
  | nil => intro vs vs' _ _; rfl
  | cons it its ih =>
    intro vs vs' hm h
    have ih := fun vs vs' h => ih vs vs' (fun d hd => hm d (List.mem_cons_of_mem _ hd)) h
    cases it with
    | expr e =>
      unfold runItems
      refine next (cond_unread (hm _ List.mem_cons_self) h) fun ok vs vs' h => ?_
      dsimp only
      cases ok
      · rfl
      · exact ih _ _ h
    | is i =>
      unfold runItems
      refine next (is_unread (hm _ List.mem_cons_self) h) fun r vs vs' h => ?_
      dsimp only
      cases r with
      | some _ => rfl
      | none => exact ih _ _ h

/-! ## The marks -/

/-- Marks are only added, and leave as many places. -/
def MarksLe (r r' : Array Bool) : Prop := r'.size = r.size ∧ ∀ a, Marked r a → Marked r' a

theorem MarksLe.refl (r : Array Bool) : MarksLe r r := ⟨rfl, fun _ h => h⟩
theorem MarksLe.trans {a b c : Array Bool} (h : MarksLe a b) (h' : MarksLe b c) : MarksLe a c := ⟨h'.1.trans h.1, fun i hi => h'.2 i (h.2 i hi)⟩

theorem mark_le (r : Array Bool) (a : Nat) : MarksLe r (r.set! a true) ∧ Marked (r.set! a true) a := by
  refine ⟨⟨by simp, fun i hi hlt => ?_⟩, fun hlt => ?_⟩
  · have hlt : i < r.size := by simpa using hlt
    have := hi hlt
    by_cases h : a = i
    · subst h; simp [hlt]
    · simpa [hlt, h, Array.getElem_setIfInBounds] using this
  · have hlt : a < r.size := by simpa using hlt
    simp [hlt]

theorem marks_le : ∀ (l : List Nat) (r : Array Bool), MarksLe r (l.foldl (fun r a => r.set! a true) r) ∧ ∀ a ∈ l, Marked (l.foldl (fun r a => r.set! a true) r) a := by
  intro l
  induction l with
  | nil => intro r; exact ⟨.refl r, by simp⟩
  | cons a l ih =>
    intro r
    obtain ⟨h1, h2⟩ := mark_le r a
    obtain ⟨h3, h4⟩ := ih (r.set! a true)
    rw [List.foldl_cons]
    refine ⟨h1.trans h3, fun b hb => ?_⟩
    rcases List.mem_cons.mp hb with rfl | hb
    · exact h3.2 _ h2
    · exact h4 b hb

theorem CondMarked.le {r r' : Array Bool} (h : MarksLe r r') {c : RCond} (hc : CondMarked r c) : CondMarked r' c :=
  ⟨fun o ho a ha => h.2 a (hc.1 o ho a ha), h.2 _ hc.2.1, fun a ha => h.2 a (hc.2.2 a ha)⟩

theorem ItemMarked.le {r r' : Array Bool} (h : MarksLe r r') {it : RItem} (hi : ItemMarked r it) : ItemMarked r' it := by
  cases it with
  | expr c => exact CondMarked.le h hi
  | is i =>
    refine ⟨h.2 _ hi.1, fun ch hch => ?_⟩
    have := hi.2 ch hch
    cases ch with
    | range _ _ _ => trivial
    | conds _ _ conds => exact fun c hc => (this c hc).le h

theorem condMarks_ok (r : Array Bool) (c : RCond) : MarksLe r (c.marks r) ∧ CondMarked (c.marks r) c := by
  unfold RCond.marks
  dsimp only
  rw [← Array.foldl_toList, ← Array.foldl_toList]
  have ops : ∀ (l : List ROp) (r : Array Bool), MarksLe r (l.foldl (fun read o => o.op.operands.foldl (fun read a => read.set! a true) read) r) ∧
      ∀ o ∈ l, ∀ a ∈ o.op.operands, Marked (l.foldl (fun read o => o.op.operands.foldl (fun read a => read.set! a true) read) r) a := by
    intro l
    induction l with
    | nil => intro r; exact ⟨.refl r, by simp⟩
    | cons o l ih =>
      intro r
      obtain ⟨h1, h2⟩ := marks_le o.op.operands r
      obtain ⟨h3, h4⟩ := ih (o.op.operands.foldl (fun read a => read.set! a true) r)
      rw [List.foldl_cons]
      refine ⟨h1.trans h3, fun p hp a ha => ?_⟩
      rcases List.mem_cons.mp hp with rfl | hp
      · exact h3.2 a (h2 a ha)
      · exact h4 p hp a ha
  obtain ⟨h1, h2⟩ := ops c.ops.toList r
  generalize c.ops.toList.foldl (fun read o => o.op.operands.foldl (fun read a => read.set! a true) read) r = r1 at h1 h2
  obtain ⟨h3, h4⟩ := mark_le r1 c.root
  obtain ⟨h5, h6⟩ := marks_le c.floats.toList (r1.set! c.root true)
  exact ⟨h1.trans (h3.trans h5), fun o ho a ha => h5.2 a (h3.2 a (h2 o ho a ha)), h5.2 _ h4, fun a ha => h6 a (Array.mem_toList_iff.mpr ha)⟩

/-- Marks added one after the other. -/
theorem foldMarks {α : Type} {f : Array Bool → α → Array Bool} {P : Array Bool → α → Prop} (hf : ∀ r a, MarksLe r (f r a) ∧ P (f r a) a)
    (hP : ∀ {r r' a}, MarksLe r r' → P r a → P r' a) : ∀ (l : List α) (r : Array Bool), MarksLe r (l.foldl f r) ∧ ∀ a ∈ l, P (l.foldl f r) a := by
  intro l
  induction l with
  | nil => intro r; exact ⟨.refl r, by simp⟩
  | cons a l ih =>
    intro r
    obtain ⟨h1, h2⟩ := hf r a
    obtain ⟨h3, h4⟩ := ih (f r a)
    rw [List.foldl_cons]
    refine ⟨h1.trans h3, fun b hb => ?_⟩
    rcases List.mem_cons.mp hb with rfl | hb
    · exact hP h3 h2
    · exact h4 b hb

theorem itemMarks_ok (r : Array Bool) (it : RItem) : MarksLe r (it.marks r) ∧ ItemMarked (it.marks r) it := by
  cases it with
  | expr c => exact condMarks_ok r c
  | is i =>
    unfold RItem.marks
    dsimp only
    rw [← Array.foldl_toList]
    obtain ⟨h1, h2⟩ := mark_le r i.arg
    obtain ⟨h3, h4⟩ := foldMarks (P := CheckMarked) (f := fun read ch => match ch with
        | .range _ _ _ => read
        | .conds _ _ conds => conds.foldl RCond.marks read) (fun r ch => by
      cases ch with
      | range _ _ _ => exact ⟨.refl r, trivial⟩
      | conds t caps conds =>
        dsimp only
        rw [← Array.foldl_toList]
        exact foldMarks condMarks_ok (fun h hc => hc.le h) conds.toList r) (fun {r r' ch} h hc => by
      cases ch with
      | range _ _ _ => trivial
      | conds _ _ conds => exact fun c hm => (hc c hm).le h) i.checks.toList (r.set! i.arg true)
    exact ⟨h1.trans h3, h3.2 _ h2, h4⟩

theorem placesRead_ok (items : Array RItem) (n : Nat) : (placesRead items n).size = n ∧ ∀ it ∈ items.toList, ItemMarked (placesRead items n) it := by
  unfold placesRead
  rw [← Array.foldl_toList]
  obtain ⟨h1, h2⟩ := foldMarks itemMarks_ok (fun h hi => hi.le h) items.toList (Array.replicate n false)
  exact ⟨h1.1.trans (by simp), h2⟩

/-- `run_unread` for the clause that runs, on places alike where it reads. -/
theorem run_unread {cl : RClause} {sets : Array PSet} {vs vs' : Array V} (h1 : vs.size = cl.init.size) (h2 : vs'.size = cl.init.size)
    (h : ∀ a : Nat, (placesRead cl.items cl.init.size)[a]! = true → vs[a]! = vs'[a]!) : cl.run sets vs = cl.run sets vs' := by
  obtain ⟨g1, g2⟩ := placesRead_ok cl.items cl.init.size
  exact items_unread _ _ _ g2 ⟨h1.trans h2.symm, g1.trans h1.symm, h⟩

/-! ## A case clause on a value -/

variable {D : FileSt}

/-- Two clauses for one case are one. -/
theorem case_unique {l : List Clause} (h : l.Pairwise Apart) {b b' : Binder} {cs cs' : Array Cond} {o o' : Nat} (h1 : Clause.case b cs o ∈ l)
    (h2 : Clause.case b' cs' o' ∈ l) (ht : b.tag = b'.tag) : Clause.case b cs o = .case b' cs' o' := by
  induction l with
  | nil => cases h1
  | cons c l ih =>
    rw [List.pairwise_cons] at h
    rcases List.mem_cons.mp h1 with h1 | h1 <;> rcases List.mem_cons.mp h2 with h2 | h2
    · exact h1.trans h2.symm
    · have := h.1 _ h2; rw [← h1] at this; exact absurd ht this
    · have := h.1 _ h1; rw [← h2] at this; exact absurd ht.symm this
    · exact ih h.2 h1 h2

/-- What a clause gives on the values `fill` puts in place is what it gives a value, with a step for each nested binder. The clause of a case without payload takes nothing. -/
theorem RClause.check_gives {c : RClause} {sets : Array PSet} {xs : List Typed} {r : Option String} {n : Nat} (h0 : xs = [] → c.names = 0 ∧ c.takes = .nil)
    (h : Gives (c.run sets (fill c.takes xs.toArray c.init)) r n) : Gives (c.check sets xs) r (c.takes.nests + n) := by
  unfold RClause.check
  cases xs with
  | nil =>
    obtain ⟨h1, h2⟩ := h0 rfl
    rw [h2] at h ⊢
    simpa [h1, Takes.nests, fill] using h
  | cons x xs => exact (Gives.spend _).bind h

/--
**The clause of a case decides what is written, on the parts of the value**
(rules.md §4.2, §6, §9.1). For a rule that has loaded, its clause `b` with
the conditions `conds`: `bs` are the names that the binder `b` writes, in
order, each with its place in the case and what its type there makes it
(`BoundAt`, `boundOf`). For any arguments `xs`, `fill` puts each name's part
of the value where the clause expects it, so that the clause, run as
`RClause.check` runs it (`RClause.check_gives`), gives the message of the first condition that isn't
true as it is written (`mItems` of `ms`, `WrittenAs`), or none. `ρ` are the
values of the names: of the binder's, what a condition reads of the part at
its place (`ofTyped`); of a capture, what its match took (`MatchEnv`). A name
that no condition reads is left out by `fill`, which changes nothing.
-/
theorem RuleParts.decides {env : Env} {callN : String → List Inl → Inl} {T : Types} {k : Nat} {r : Rule} {R : TRule} (h : RuleParts D env callN T k r R)
    (hsets : ∀ (i : Nat) S, D.psets[i]? = some S → R.sets[i]? = some S) {b : Binder} {conds : Array Cond} {o : Nat} (hc : Clause.case b conds o ∈ r.clauses) :
    ∃ (cl : RClause) (bs : Array Bound) (Ms : List Matcher), R.cases[b.tag]? = some cl ∧ ClauseBinds T k (.case b conds o) bs ∧
      ∀ xs : List Typed, ∃ ms ρ n, WrittenAs callN conds.toList ms ∧ (∀ x ∈ bs, ρ x.name = ofTyped x.reads (argAt xs.toArray x.path)) ∧ MatchEnv ρ ms Ms ∧
        Gives (cl.run R.sets (fill cl.takes xs.toArray cl.init)) (mItems ρ ms Ms) n := by
  obtain ⟨_, _, _, _, _, cl, _, _, _, _, _, _, _, _, hcl, _⟩ := h.means _ hc
  obtain ⟨compiled, st, c1, c2, _, c4, _, _, r2, _⟩ := h.made
  have hcl' := hcl
  rw [r2] at hcl'
  obtain ⟨sc, h1, b', cs, o', h2, h6, steps, ⟨Ms, ws, t, t1, t2, t3, h3, h4⟩, _⟩ := (c4.madeOf ⟨rfl, rfl, rfl⟩).cases _ cl hcl'
  have hm : sc.clause ∈ r.clauses.toList := by rw [← c1]; exact List.mem_map.mpr ⟨sc, h1, rfl⟩
  rw [h2] at hm
  have he := case_unique h.apart (Array.mem_toList_iff.mpr hc) hm h6.symm
  cases he
  obtain ⟨g0, g1, _⟩ := c2 sc h1
  rw [h2] at g0
  refine ⟨cl, sc.binds, Ms.toList, hcl, g0, fun xs => ?_⟩
  obtain ⟨_, _, _, hpaths, _⟩ := g0
  obtain ⟨place, k1, _, _, k3, k4⟩ := g1.cost h3 h4
  have hargs : (sc.clause.args sc.binds) = sc.binds.toList := by rw [h2]; rfl
  rw [hargs] at k3 k4
  simp only [Array.length_toList] at k3 k4
  have hlen : b.paths.length = sc.binds.size := by rw [← hpaths]; simp
  have hpj : ∀ j, j < sc.binds.size → b.paths[j]? = some sc.binds[j]!.path := fun j hj => by rw [← hpaths]; simp [hj]
  -- What `fill` gives, and what it would give if every name were read.
  obtain ⟨tk, htk⟩ : ∃ tk : Nat → Option Take, tk = fun i =>
    ((if (placesRead cl.items cl.init.size)[place sc.named[i]!]! then some (place sc.named[i]!) else none).map fun dst => Take.name dst sc.binds[i]!.reads) := ⟨_, rfl⟩
  have hfill : fill cl.takes xs.toArray cl.init = putNames tk (argAt xs.toArray) b.paths 0 cl.init := by
    rw [k1, htk]
    refine (fill_takes (fun i t ht => ?_) b 0 xs.toArray cl.init).1
    dsimp only at ht
    split at ht
    · cases ht; exact ⟨_, _, rfl⟩
    · cases ht
  have htks : ∀ i d r, i < sc.binds.size → tk i = some (.name d r) → (placesRead cl.items cl.init.size)[i]! = true ∧ d = i := by
    intro i d r hi ht
    rw [htk] at ht
    dsimp only at ht
    rw [(k3 i hi).2.2] at ht
    split at ht
    · next hr => cases ht; exact ⟨hr, rfl⟩
    · cases ht
  obtain ⟨p1, p2, p3⟩ := putNames_ok (take := tk) (get := argAt xs.toArray) b.paths 0 cl.init (fun i j d r r' _ hi _ hj h1 h2 => by
    have e1 := (htks i d r (by omega) h1).2
    have e2 := (htks j d r' (by omega) h2).2
    omega)
  rw [← hfill] at p1 p2 p3
  obtain ⟨all, hall⟩ : ∃ all, all = putNames (fun i => some (.name i sc.binds[i]!.reads)) (argAt xs.toArray) b.paths 0 cl.init := ⟨_, rfl⟩
  obtain ⟨q1, q2, q3⟩ := putNames_ok (take := fun i => some (.name i sc.binds[i]!.reads)) (get := argAt xs.toArray) b.paths 0 cl.init (fun i j d r r' _ _ _ _ h1 h2 => by
    cases h1; cases h2; rfl)
  rw [← hall] at q1 q2 q3
  let a : Nat → V := fun j => if j < sc.binds.size then ofTyped sc.binds[j]!.reads (argAt xs.toArray sc.binds[j]!.path) else .absent
  have hallj : ∀ j, j < sc.binds.size → all[j]! = a j := fun j hj => by
    simp only [a]; rw [ite_eq_left hj]
    exact q2 j _ j _ (hpj j hj) (by rw [Nat.zero_add]) (k3 j hj).1
  obtain ⟨res, n, g4, _, names, ms, ρ, d1, d2, d3, rfl⟩ := k4 hsets a all (fun j => by
      simp only [a]; split
      · exact ⟨(ofTyped_ok _ _).1, (ofTyped_ok (D := D) _ _).2.1⟩
      · exact ⟨trivial, rfl⟩)
    (fun j b' hj hb => by
      simp only [a]; split
      · have : sc.binds[j]! = b' := by rw [Array.getElem?_toList] at hj; exact getElem!_of_getElem? hj
        rw [this, hb]; exact ofTyped_quiet _
      · rfl) q1 hallj (fun i hi => q3 i fun j r hj ht => by cases ht; omega)
  rw [h2] at d1
  obtain ⟨d0, d1⟩ := d1
  refine ⟨ms, ρ, n, d1, fun x hx => ?_, d3, ?_⟩
  · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp (Array.mem_toList_iff.mpr hx)
    have hjl : j < sc.binds.size := by simpa using (List.getElem?_eq_some_iff.mp hj).1
    have e : sc.binds[j]! = x := by rw [Array.getElem?_toList] at hj; exact getElem!_of_getElem? hj
    have := d2 j (by rw [d0]; simpa using hjl)
    rw [d0] at this
    have en : (sc.binds.toList.map (·.name))[j]! = x.name := by
      rw [List.getElem!_eq_getElem?_getD, List.getElem?_map, hj]; rfl
    rw [en] at this
    rw [this]; simp only [a]; rw [ite_eq_left hjl, e]
  · rw [run_unread p1 q1 fun j hr => ?_]
    · exact g4
    · by_cases hj : j < sc.binds.size
      · rw [hallj j hj]
        simp only [a]; rw [ite_eq_left hj]
        refine p2 j _ j _ (hpj j hj) ?_ (k3 j hj).1
        rw [Nat.zero_add, htk]
        dsimp only
        rw [(k3 j hj).2.2, ite_eq_left hr]; rfl
      · rw [p3 j fun i r hi ht => ?_, q3 j fun i r hi ht => ?_]
        · cases ht; omega
        · rw [Nat.zero_add] at ht
          have := (htks i j r (by omega) ht).2; omega

/--
**The rules of a file, on values, mean what is written** (`RuleParts.decides`
for `loadRules`): for every type with a rule in a file whose rules load, each
of its case clauses, run on the arguments of a value as decoding runs it.
-/
theorem loadRules_decides {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {own own' : Own} {t t' : LoadSt FileSt} {rules : Array TRule} {pats : Array (String × Use)} (ht : t.data = {})
    (h : loadRules T u file skip ids own t = .ok (rules, pats, own') t') :
    ∀ R ∈ rules, ∃ (pre : List Def) (d : TypeDef) (r : Rule), pre ++ [.type d] <+: file.defs.toList ∧ d.rule = some r ∧
      ∀ b conds o, Clause.case b conds o ∈ r.clauses →
        ∃ (cl : RClause) (bs : Array Bound) (Ms : List Matcher), R.cases[b.tag]? = some cl ∧ ClauseBinds T R.d (.case b conds o) bs ∧
          ∀ xs : List Typed, ∃ ms ρ n, WrittenAs (callsOf pre) conds.toList ms ∧ (∀ x ∈ bs, ρ x.name = ofTyped x.reads (argAt xs.toArray x.path)) ∧ MatchEnv ρ ms Ms ∧
            Gives (cl.run R.sets (fill cl.takes xs.toArray cl.init)) (mItems ρ ms Ms) n := by
  intro R hR
  obtain ⟨pre, d, r, env, D, h1, h2, h3, h4⟩ := (loadRules_parts ht h).2.2 R hR
  exact ⟨pre, d, r, h1, h2, fun b conds o hc => h4.decides h3 hc⟩

end Haus.Compiled
