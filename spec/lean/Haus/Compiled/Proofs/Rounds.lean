import Haus.Compiled.Proofs.FileLoading
import Haus.Compiled.Proofs.Makes

/-!
# The loops over conditions end by themselves (rules.md §7.2, §9.6)

`kindOf`, `valueOf` and `segment` are loops with a number of rounds given
beforehand; to run out of them would be `out-of-fuel`, a bug and no answer.
Each round takes a step, so a loop that ran out took at least that many
steps (`kindLoop_rounds`, `valueLoop_rounds`, `segmentLoop_rounds`); and the
bounds on their steps are lower. So none runs out: `kindOf_ends`,
`valueOf_ends`, `segment_ends`, in every state that loading comes to
(`FnsFit`, `KindsCounted`: `loadFn` and `kindOf` keep them).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

variable {σ α β : Type}

/-- If `x` ends by its fuel, it took `m` steps at least. -/
def OutAfter (m : Nat) (x : M σ α) : Prop := ∀ s, Exec x s (fun _ _ => True) fun e t => e.code = .outOfFuel → s.work + m ≤ t.work

/-- `x` never ends by its fuel, and its steps only go up. -/
def NoFuel (x : M σ α) : Prop := ∀ s, Exec x s (fun _ t => s.work ≤ t.work) fun e _ => e.code ≠ .outOfFuel

theorem NoFuel.pure {a : α} : NoFuel (Pure.pure a : M σ α) := fun _ => Exec.pure (Nat.le_refl _)
theorem NoFuel.throw {e : Err} (h : e.code ≠ .outOfFuel) : NoFuel (throw e : M σ α) := fun _ => Exec.throw h
theorem NoFuel.charge {n u o : Nat} : NoFuel (Compiled.charge n u o : M σ Unit) := fun s => by
  unfold Compiled.charge
  refine Exec.get ?_
  split
  · exact Exec.throw nofun
  · exact Nat.le_refl s.work

theorem OutAfter.after {m : Nat} {x : M σ α} {f : α → M σ β} (hx : NoFuel x) (hf : ∀ a, OutAfter m (f a)) : OutAfter m (x >>= f) := fun s =>
  Exec.bind ((hx s).mono (fun a t h => (hf a t).mono (fun _ _ h => h) fun _ _ g he => Nat.le_trans (Nat.add_le_add_right h m) (g he)) fun _ _ h he => (h he).elim)
theorem OutAfter.tick {m n : Nat} {f : Unit → M σ β} (hf : OutAfter m (f ())) : OutAfter (m + n) (Compiled.tick n >>= f) := fun s =>
  (show Exec (f ()) { s with work := s.work + n } _ _ from (hf _).mono (fun _ _ h => h) fun _ _ g he => by have := g he; dsimp only at this; omega)
theorem OutAfter.mono {m m' : Nat} {x : M σ α} (h : OutAfter m x) (hm : m' ≤ m) : OutAfter m' x := fun s => (h s).mono (fun _ _ h => h) fun _ _ g he => by have := g he; omega
theorem OutAfter.pure {m : Nat} {a : α} : OutAfter m (Pure.pure a : M σ α) := fun _ => Exec.pure trivial
theorem OutAfter.throw {m : Nat} {e : Err} (h : e.code ≠ .outOfFuel) : OutAfter m (throw e : M σ α) := fun _ => Exec.throw fun he => (h he).elim
theorem OutAfter.get {m : Nat} {f : LoadSt σ → M σ β} (h : ∀ s, OutAfter m (f s)) : OutAfter m (MonadState.get >>= f) := fun s => Exec.get (h s s)
theorem OutAfter.ite {m : Nat} {c : Prop} [Decidable c] {x y : M σ α} (hx : OutAfter m x) (hy : OutAfter m y) : OutAfter m (if c then x else y) := by split <;> assumption

/-! ## Kinds -/

/-- The first expression lies at the bottom: a frame that is no function's. -/
def Grounded : List KFrame → Prop
  | [] => False
  | [fr] => fr.fn = none
  | _ :: fr :: rest => Grounded (fr :: rest)

theorem Grounded.under {fr : KFrame} {rest : List KFrame} {f : Nat} (h : Grounded (fr :: rest)) (hf : fr.fn = some f) : Grounded rest := by
  cases rest with
  | nil => unfold Grounded at h; rw [hf] at h; cases h
  | cons => exact h

theorem Grounded.same {fr fr' : KFrame} {rest : List KFrame} (h : Grounded (fr :: rest)) (hf : fr'.fn = fr.fn) : Grounded (fr' :: rest) := by
  cases rest with
  | nil => unfold Grounded at *; rw [hf]; exact h
  | cons => exact h

theorem badRule_noFuel {u o : Nat} {r : String} : NoFuel (badRule u o r : M σ α) := .throw nofun

theorem next_noFuel {fr : KFrame} {u o : Nat} {call : Kind} {r : RNode} : NoFuel (fr.next u o call r) := by
  unfold KFrame.next
  dsimp only
  split
  · exact .throw nofun
  · exact .pure

theorem kindLoop_rounds (u o : Nat) : ∀ (m : Nat) (frs : List KFrame), Grounded frs → OutAfter m (kindLoop u o m frs)
  | 0, _, _ => fun s => by unfold kindLoop; exact Exec.throw fun _ => Nat.le_refl _
  | m + 1, [], h => h.elim
  | m + 1, fr :: rest, h => by
    have go : ∀ (call : Kind) (r : RNode), OutAfter m (fr.next u o call r >>= fun fr => kindLoop u o m (fr :: rest)) := by
      intro call r s
      refine Exec.bind ((next_runs.and (next_noFuel s)).mono ?_ ?_)
      · rintro fr' t ⟨⟨h1, h2, _⟩, _⟩
        subst h1; exact kindLoop_rounds u o m _ (h.same h2) _
      · rintro e t ⟨_, ht⟩ he
        exact (ht he).elim
    unfold kindLoop
    refine .tick (n := 1) ?_
    split
    · split
      · refine (OutAfter.tick ?_).mono (Nat.le_add_right _ _)
        intro s
        refine Exec.get ?_
        dsimp only
        split
        · exact (OutAfter.ite (.after badRule_noFuel fun _ => go _ _) (go _ _) : OutAfter m _) s
        · exact kindLoop_rounds u o m (_ :: fr :: rest) h s
      · exact (OutAfter.tick (go _ _)).mono (Nat.le_add_right _ _)
    · dsimp only
      split
      · exact .pure
      · next f hf => exact .after (x := (modify _ : RM Unit)) (fun s => show s.work ≤ s.work from Nat.le_refl _) fun x => kindLoop_rounds u o m _ (h.under hf)

/-- What going through all bodies takes is counted when the functions are defined, so that no condition adds it up again. -/
def KindsCounted (D : FileSt) : Prop := toFindAll D ≤ D.fnNodes

/-- **Finding a kind ends**: `kindOf` never runs out of its rounds. -/
theorem kindOf_ends {n k : Nat} {body : Array RNode} (hb : BodyFits n k body) (slots : Array Slot) (u o : Nat) {s : LoadSt FileSt} (hs : FnsFit s.data) (hn : n ≤ s.data.fns.size) (hc : KindsCounted s.data) :
    Exec (kindOf body slots u o) s (fun _ _ => True) fun e _ => e.code ≠ .outOfFuel := by
  have ht : OnTop s.data { fn := none, body, slots, free := Array.replicate body.size false } [] :=
    ⟨show ∀ r ∈ body, ∀ f as, r.call? = some (f, as) → f < s.data.fns.size from fun r hr f as hc => Nat.lt_of_lt_of_le (hb.calls r hr f as hc) hn, rfl⟩
  unfold kindOf
  refine Exec.get (((kindLoop_runs u o _ _ [] (stepsOf body + 1) s hs ht (.inl (Nat.le_refl _))).and (kindLoop_rounds u o _ _ (by exact rfl) s)).mono (fun _ _ _ => trivial) ?_)
  rintro e t ⟨⟨h1, _⟩, h2⟩ he
  have h2 := h2 he
  simp only [owed, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil] at h1
  rw [bodySteps_eq] at h2
  unfold KindsCounted at hc
  unfold unkinded at h1
  omega

/-! ## Programs -/

/-- The first expression lies at the bottom: a frame that is no call's. -/
def Footed : List VFrame → Prop
  | [] => False
  | [fr] => fr.call = none
  | _ :: fr :: rest => Footed (fr :: rest)

theorem valueLoop_rounds (u o : Nat) (counted : Bool) : ∀ (m : Nat) (frs : List VFrame) (P : Prog) (calls : Calls), Footed frs → OutAfter m (valueLoop u o counted m frs P calls)
  | 0, _, _, _, _ => fun s => by unfold valueLoop; exact Exec.throw fun _ => Nat.le_refl _
  | m + 1, [], _, _, h => h.elim
  | m + 1, fr :: rest, P, calls, h => by
    have go : ∀ (r : Nat) (P : Prog), OutAfter m (valueLoop u o counted m (fr.next r :: rest) P calls) := fun r P =>
      valueLoop_rounds u o counted m _ P calls (by cases rest <;> exact h)
    unfold valueLoop
    refine .tick (n := 1) ?_
    split
    · intro s
      refine Exec.get ?_
      dsimp only
      split
      · refine ((OutAfter.tick ?_).mono (Nat.le_add_right _ _) : OutAfter m _) s
        split
        · exact go _ _
        · split
          · exact .after .charge fun _ => valueLoop_rounds u o counted m _ P calls h
          · exact valueLoop_rounds u o counted m _ P calls h
      · exact go _ _ s
    · dsimp only
      split
      · exact .pure
      · next c hc =>
        refine valueLoop_rounds u o counted m _ P _ ?_
        cases rest with
        | nil => unfold Footed at h; rw [hc] at h; cases h
        | cons => exact h

/--
**Compiling an expression ends**: `valueOf` never runs out of its rounds, as
the body of each call was charged before it is compiled, within the budget.
-/
theorem valueOf_ends {n k : Nat} {body : Array RNode} (hb : BodyFits n k body) (P : Prog) (calls : Calls) (free : Array Bool) (slots : Array Nat) (u o : Nat) {s : LoadSt FileSt}
    (hs : FnsFit s.data) (hn : n ≤ s.data.fns.size) (hc : s.cost ≤ loadBudget) : Exec (valueOf P calls body free slots u o) s (fun _ _ => True) fun e _ => e.code ≠ .outOfFuel := by
  have hr : Exec (valueOf P calls body free slots u o) s (fun _ _ => True) fun e t => e.code = .outOfFuel → s.work + (bodySteps body + 2 + 1000 * loadBudget) ≤ t.work :=
    valueLoop_rounds u o true _ _ P calls (by exact rfl) s
  have hw := (valueLoop_runs u o (bodySteps body + 2 + 1000 * loadBudget) { call := none, body, free, slots } [] P calls (stepsOf body + 1) s hs
    ⟨fun r hr f as hc => Nat.lt_of_lt_of_le (hb.calls r hr f as hc) hn, rfl⟩ (.inl (Nat.le_refl _))).and (valueLoop_later u o true (bodySteps body + 2 + 1000 * loadBudget) [{ call := none, body, free, slots }] P calls s)
  refine (hr.and hw).mono (fun _ _ _ => trivial) ?_
  rintro e t ⟨h1, ⟨h2, _⟩, h3, _⟩ he
  have h1 := h1 he
  have h4 := h3.cost hc
  simp only [List.map_nil, List.sum_nil] at h2
  rw [bodySteps_eq] at h1
  unfold LoadSt.cost entryWeight at h4
  omega

/-! ## What a condition needs -/

theorem segmentLoop_rounds (P : Prog) : ∀ (m : Nat) (todo : List Nat) (found : Array Nat) (seen : Array Bool), OutAfter m (segmentLoop P m todo found seen : M σ _)
  | m, [], _, _ => by unfold segmentLoop; exact .pure
  | 0, _ :: _, _, _ => fun s => by unfold segmentLoop; exact Exec.throw fun _ => Nat.le_refl _
  | m + 1, v :: todo, found, seen => by
    unfold segmentLoop
    refine .tick (n := 1) (.ite (segmentLoop_rounds P m _ _ _) ?_)
    split
    · exact segmentLoop_rounds P m _ _ _
    · exact segmentLoop_rounds P m _ _ _

theorem notSeen_le (seen : Array Bool) : notSeen seen ≤ seen.size := by
  have := total_le (f := fun v => if seen[v]! then 0 else 1) (g := fun _ => 1) seen.size 0 fun u _ _ => by split <;> omega
  rw [total_const] at this; unfold notSeen; omega

/-- **What a condition needs is found**: `segment` never runs out of its rounds, for a table of the values that are there. -/
theorem segment_ends (P : Prog) (seen : Array Bool) (root : Nat) (s : LoadSt σ) (hs : seen.size = P.vals.size) (hP : ∀ v, seen.size ≤ v → ∀ o, P.vals[v]!.key ≠ .op o) :
    Exec (segment P seen root) s (fun _ _ => True) fun e _ => e.code ≠ .outOfFuel := by
  unfold segment
  refine Exec.bind (((segmentLoop_runs P (4 * P.vals.size + 2) [root] #[] seen s hP).and (segmentLoop_rounds P _ _ _ _ s)).mono (fun _ _ _ => Exec.tick fun _ _ => Exec.pure trivial) ?_)
  rintro e t ⟨h1, h2⟩ he
  have h2 := h2 he
  have h3 := h1.work
  have h4 := notSeen_le seen
  simp only [List.length_cons, List.length_nil] at h3
  omega

/-! ## The state they are run in -/

theorem KindsCounted.empty : KindsCounted {} := by simp [KindsCounted, toFindAll]

/-- What a part of loading leaves of the count, when it ends. -/
def KeepsCount (x : RM α) : Prop := ∀ s, KindsCounted s.data → Exec x s (fun _ t => KindsCounted t.data) fun _ _ => True

theorem KeepsCount.pure {a : α} : KeepsCount (Pure.pure a) := fun _ h => Exec.pure h
theorem KeepsCount.throw {e : Err} : KeepsCount (throw e : RM α) := fun _ _ => Exec.throw trivial
theorem KeepsCount.bind {x : RM α} {f : α → RM β} (hx : KeepsCount x) (hf : ∀ a, KeepsCount (f a)) : KeepsCount (x >>= f) := fun s h =>
  Exec.bind ((hx s h).mono (fun a t h => hf a t h) fun _ _ h => h)
theorem KeepsCount.tick {n : Nat} {f : Unit → RM β} (hf : KeepsCount (f ())) : KeepsCount (Compiled.tick n >>= f) := fun s h => Exec.tick fun t ht => hf t (by rw [ht.data]; exact h)
theorem KeepsCount.get {f : LoadSt FileSt → RM β} (hf : ∀ s, KeepsCount (f s)) : KeepsCount (MonadState.get >>= f) := fun s h => Exec.get (hf s s h)
theorem KeepsCount.ite {c : Prop} [Decidable c] {x y : RM α} (hx : KeepsCount x) (hy : KeepsCount y) : KeepsCount (if c then x else y) := by split <;> assumption

/-- A step that leaves the functions, but for what is no part of the count. -/
theorem KeepsCount.modify {u : LoadSt FileSt → α × LoadSt FileSt} (h1 : ∀ s, (u s).2.data.fnNodes = s.data.fnNodes) (h2 : ∀ s, toFindAll (u s).2.data ≤ toFindAll s.data) : KeepsCount (modifyGet u : RM α) := fun s h => by
  show KindsCounted (u s).2.data
  unfold KindsCounted at *; rw [h1]; exact Nat.le_trans (h2 s) h

theorem toFindAll_modify (D : FileSt) (f : Nat) (g : Fn → Fn) (h : ∀ F, (g F).toFind ≤ F.toFind) : toFindAll { D with fns := D.fns.modify f g } ≤ toFindAll D :=
  piecesOf_modify Fn.toFind D.fns f g (m := 0) h

theorem strId_counts (x : String) : KeepsCount (strId x) := by
  unfold strId
  refine .get fun s => ?_
  split
  · exact .pure
  · exact .modify (fun _ => rfl) fun _ => Nat.le_refl _

theorem litKeys_counts : ∀ (ls : List ELit) (key : Array (Bool × DNum × Nat)), KeepsCount (litKeys ls key)
  | [], _ => .pure
  | .num _ :: ls, _ => by unfold litKeys; exact litKeys_counts ls _
  | .str _ :: ls, _ => by unfold litKeys; exact .bind (strId_counts _) fun _ => litKeys_counts ls _

theorem setId_counts (ls : Array ELit) : KeepsCount (setId ls) := by
  unfold setId
  refine .tick (.bind (litKeys_counts _ _) fun key => .get fun s => ?_)
  split
  · exact .pure
  · exact .modify (fun _ => rfl) fun _ => Nat.le_refl _

theorem badRule_counts {u o : Nat} {r : String} : KeepsCount (badRule u o r : RM α) := .throw

theorem resolveNode_counts (sc : Scope) (e : Exp) (u o : Nat) (out : Array RNode) (n : ENode) : KeepsCount (resolveNode sc e u o out n) := by
  have mark : ∀ k : Nat, KeepsCount (modify fun s : LoadSt FileSt => { s with data := { s.data with fns := s.data.fns.modify k fun F => { F with called := true } } } : RM Unit) := fun k =>
    .modify (u := fun s => ((), { s with data := { s.data with fns := s.data.fns.modify k fun F => { F with called := true } } })) (fun _ => rfl) fun s => toFindAll_modify s.data k _ fun F => Nat.le_refl _
  unfold resolveNode
  dsimp only
  repeat' with_reducible first
    | exact .pure | exact badRule_counts | exact .throw | exact strId_counts _ | exact setId_counts _ | exact mark _
    | refine .tick ?_ | refine .get fun _ => ?_ | refine .bind ?_ fun _ => ?_ | refine .ite ?_ ?_ | split | dsimp only

theorem resolveNodes_counts (sc : Scope) (e : Exp) (u o : Nat) : ∀ (ns : List ENode) (out : Array RNode) (w : Nat), KeepsCount (resolveNodes sc e u o ns out w)
  | [], _, _ => .pure
  | n :: ns, out, w => by unfold resolveNodes; exact .tick (.bind (resolveNode_counts sc e u o out n) fun _ => resolveNodes_counts sc e u o ns _ _)

theorem resolveExp_counts (sc : Scope) (e : Exp) (u o : Nat) : KeepsCount (resolveExp sc e u o) := by
  unfold resolveExp
  exact .bind (resolveNodes_counts sc e u o _ _ _) fun _ => .ite .pure .throw

theorem bindParams_counts (u o : Nat) : ∀ (ps : List String) (slots : Std.HashMap String Nat) (i : Nat), KeepsCount (bindParams u o ps slots i)
  | [], _, _ => .pure
  | p :: ps, slots, i => by
    unfold bindParams need
    exact .tick (.bind (.ite .pure badRule_counts) fun _ => bindParams_counts u o ps _ _)

/-- **Defining a function** counts its body. -/
theorem loadFn_counts (env : Env) (name : String) (o : Nat) (ps : Array String) (e : Exp) : KeepsCount (loadFn env name o ps e) := by
  unfold loadFn
  refine .bind (bindParams_counts _ _ _ _ _) fun slots => .bind (resolveExp_counts _ _ _ _) fun r => ?_
  obtain ⟨body, w⟩ := r
  intro s h
  show KindsCounted { s.data with fnNodes := s.data.fnNodes + bodySteps body + 1, fns := s.data.fns.push _ }
  unfold KindsCounted toFindAll at *
  simp only [Array.toList_push, List.map_append, List.sum_append, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, Fn.toFind, Option.isNone_none, ↓reduceIte, bodySteps_eq]
  omega

theorem kindLoop_counts (u o : Nat) : ∀ (m : Nat) (frs : List KFrame), KeepsCount (kindLoop u o m frs)
  | 0, _ => by unfold kindLoop; exact .throw
  | m + 1, [] => by unfold kindLoop; exact .throw
  | m + 1, fr :: rest => by
    have next : ∀ (call : Kind) (r : RNode), KeepsCount (fr.next u o call r) := fun call r => by
      unfold KFrame.next
      dsimp only
      split
      · exact badRule_counts
      · exact .pure
    unfold kindLoop
    refine .tick ?_
    split
    · split
      · refine .tick (.get fun s => ?_)
        dsimp only
        split
        · exact .ite (.bind badRule_counts fun _ => .bind (next _ _) fun _ => kindLoop_counts u o m _) (.bind (next _ _) fun _ => kindLoop_counts u o m _)
        · exact kindLoop_counts u o m _
      · exact .tick (.bind (next _ _) fun _ => kindLoop_counts u o m _)
    · dsimp only
      split
      · exact .pure
      · next f _ =>
        refine .bind (.modify (u := fun s => ((), { s with data := { s.data with fns := s.data.fns.modify f fun F => { F with kinds := some (fr.slots.map (·.kind), fr.kinds.back!), free := fr.free } } })) (fun _ => rfl) fun s =>
          toFindAll_modify s.data f _ fun F => by simp [Fn.toFind]) fun _ => kindLoop_counts u o m _

/-- **Finding a kind** counts the body of a function found once off. -/
theorem kindOf_counts (body : Array RNode) (slots : Array Slot) (u o : Nat) : KeepsCount (kindOf body slots u o) := by
  unfold kindOf
  exact .get fun _ => kindLoop_counts _ _ _ _

end Haus.Compiled
