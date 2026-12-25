import Haus.Compiled.Proofs.Needs

/-!
# A clause runs (rules.md §9.1, §9.2, §7.4, §7.5)

A clause that is loaded keeps in places what its conditions need. `refItems`
says what it decides, from the values of its program and nothing else:
each condition by its value, in source order. `items_run`: the clause that
runs decides just that, and `itemsOps` and `itemsChars` bound its steps.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Steps -/

/-- `x` gives `a` after `n` steps, whenever the meter allows them. -/
def Gives {α : Type} (x : DM α) (a : α) (n : Nat) : Prop :=
  ∀ m : Met, m.steps + n ≤ m.bound → x m = .ok a { m with steps := m.steps + n }

theorem Gives.pure {α : Type} (a : α) : Gives (pure a : DM α) a 0 := fun _ _ => rfl

theorem Gives.spend (n : Nat) : Gives (spend n) () n := by
  intro m h
  simp only [Compiled.spend, bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, set, throw, throwThe,
    MonadExceptOf.throw]
  rw [ite_eq_right (by omega)]; rfl

theorem Gives.bind {α β : Type} {x : DM α} {f : α → DM β} {a : α} {b : β} {n k : Nat} (h : Gives x a n) (h' : Gives (f a) b k) :
    Gives (x >>= f) b (n + k) := by
  intro m hm
  simp only [Bind.bind, EStateM.bind, h m (by omega)]
  have := h' { m with steps := m.steps + n } (by simp only [Met.bound] at hm ⊢; omega)
  rw [this]; simp [Nat.add_assoc]

/-! ## What a clause decides -/

/-- The first condition that isn't true, its message. -/
def refConds (sem : Array V) (dflt : String) : List (Root × Option String) → Option String
  | [] => none
  | (r, msg) :: cs => if sem[r.2]!.isTrue then refConds sem dflt cs else some (msg.getD dflt)

/-- The checks after a match (rules.md §9.2). -/
def refChecks (sem : Array V) (msg : Option String) (w : Array Char) (at_ : Array (Option Nat)) : List UCheck → Option String
  | [] => none
  | .range t lo hi :: chs =>
    if rangeFails lo hi (capVal w at_ t true) then some (msg.getD outOfRange)
    else refChecks sem msg w at_ chs
  | .conds u :: chs =>
    if (at_.getD (2 * u.tag) none).isNone then refChecks sem msg w at_ chs
    else (refConds sem (msg.getD doesNotHold) u.conds.toList).or (refChecks sem msg w at_ chs)

/-- `s is p` (rules.md §9.2). -/
def refIs (sem : Array V) (arg : Nat) (M : Matcher) (bound : Option Nat) (checks : List UCheck) (msg : Option String) : Option String :=
  match sem[arg]! with
  | .text s len =>
    if bound.any (len > ·) then some s!"longer than {bound.getD 0} characters"
    else match (M.run s.toList).1 with
      | none => some (msg.getD noMatch)
      | some at_ => refChecks sem msg s.toList.toArray at_ checks
  | _ => some (msg.getD noMatch)

/-- The conditions of a clause in source order; one that names a float that is a NaN fails (rules.md §6.6). -/
def refItems (sem : Array V) : List CItem' → List Matcher → Option String
  | [], _ => none
  | .expr r floats msg :: its, ms =>
    if !(floats.any fun a => sem[a]! == .flt .nan) && sem[r.2]!.isTrue then refItems sem its ms else some (msg.getD doesNotHold)
  | .is arg _ bound checks _ msg :: its, ms => (refIs sem arg (ms.headD default) bound checks.toList msg).or (refItems sem its ms.tail)

/-! ## What it may take -/

/-- What the operations found for a condition count as. -/
def condOps (vals : Array VInfo) (r : Root) : Nat := (r.1.toList.map fun v => (opAt vals v).weight).sum
def checkOps (vals : Array VInfo) : UCheck → Nat
  | .range _ _ _ => 1
  | .conds u => 1 + u.caps.size + (u.conds.toList.map fun c => condOps vals c.1).sum
def itemOps (vals : Array VInfo) : CItem' → Nat
  | .expr r floats _ => condOps vals r + floats.size
  | .is _ _ _ checks caps _ => 1 + (checks.toList.map (checkOps vals)).sum + caps.size

/-- The steps that the operations found for a condition take for the characters they read. -/
def condChars (vals : Array VInfo) (sem : Array V) (r : Root) : Nat := (r.1.toList.map fun v => (opAt vals v).perChar * (opAt vals v).chars (sem[·]!)).sum
def checkChars (vals : Array VInfo) (sem : Array V) : UCheck → Nat
  | .range _ _ _ => 0
  | .conds u => (u.conds.toList.map fun c => condChars vals sem c.1).sum

/-- The steps of the match of `s is p`. -/
def matchSteps (sem : Array V) (arg : Nat) (M : Matcher) : Nat := match sem[arg]! with | .text s _ => (M.run s.toList).2 | _ => 0

def itemsChars (vals : Array VInfo) (sem : Array V) : List CItem' → List Matcher → Nat
  | [], _ => 0
  | .expr r _ _ :: its, ms => condChars vals sem r + itemsChars vals sem its ms
  | .is arg _ _ checks _ _ :: its, ms =>
    matchSteps sem arg (ms.headD default) + (checks.toList.map (checkChars vals sem)).sum + itemsChars vals sem its ms.tail

/-! ## What loading knows of a clause's conditions -/

/-- The operations found for a condition whose value is `r.2`: all it needs that `s` doesn't have. -/
structure CondFacts (P : Prog) (s s' : Array Bool) (r : Root) : Prop where
  lt : r.2 < P.vals.size
  ops : ∀ v ∈ r.1, ∃ o, P.IsOp v o
  sorted : r.1.toList.Pairwise (· < ·)
  closed : ∀ v ∈ r.1, ∀ o, P.vals[v]!.key = .op o → ∀ a ∈ o.operands, ∀ o', P.vals[a]!.key = .op o' → s[a]! = true ∨ a ∈ r.1
  whole : ∀ o, P.vals[r.2]!.key = .op o → s[r.2]! = true ∨ r.2 ∈ r.1
  mem : ∀ v : Nat, s'[v]! = true ↔ s[v]! = true ∨ v ∈ r.1
  within : ∀ L : Key → Prop, Within P L r.2 → ∀ v ∈ r.1, Within P L v

/-- The keys of captures. -/
def capKeys (P : Prog) (caps : Array (Nat × Bool × Nat)) (k : Key) : Prop := ∃ c ∈ caps, k = P.vals[c.2.2]!.key

/-- Captures are values of their own. -/
def CapVals (P : Prog) (caps : Array (Nat × Bool × Nat)) : Prop := ∀ c ∈ caps, c.2.2 < P.vals.size ∧ ∃ i, P.vals[c.2.2]!.key = .cap i

/-- An argument that a name of `L` binds. -/
def ArgOf (P : Prog) (L : Key → Prop) (a : Nat) : Prop := a < P.vals.size ∧ ∃ i, P.vals[a]!.key = .arg i ∧ L (.arg i)

/-- The conditions of one use of a named pattern rest on its captures `L` alone. -/
def CondsFacts (P : Prog) (L : Key → Prop) : Array Bool → List (Root × Option String) → Array Bool → Prop
  | s, [], s' => s' = s
  | s, c :: cs, s' => Within P L c.1.2 ∧ ∃ s1, CondFacts P s s1 c.1 ∧ CondsFacts P L s1 cs s'

/-- The checks of a match: `Lf` are the names of the clause, which no use's conditions rest on. -/
def ChecksFacts (P : Prog) (Lf : Key → Prop) : Array Bool → List UCheck → Array Bool → Prop
  | s, [], s' => s' = s
  | s, .range _ _ _ :: chs, s' => ChecksFacts P Lf s chs s'
  | s, .conds u :: chs, s' => CapVals P u.caps ∧ (∀ k, Lf k → ¬ capKeys P u.caps k) ∧
      (∀ v, s[v]! = true → Within P (capKeys P u.caps) v → (P.const v).isSome = true) ∧
      ∃ s1, CondsFacts P (capKeys P u.caps) s u.conds.toList s1 ∧ ChecksFacts P Lf s1 chs s'

/-- The conditions of a clause: `L` are the names bound so far, `Lf` all of them. -/
def ItemsFacts (P : Prog) (Lf : Key → Prop) : (Key → Prop) → Array Bool → List CItem' → Prop
  | _, _, [] => True
  | L, s, .expr r floats _ :: its => (∀ k, L k → Lf k) ∧ Within P L r.2 ∧ (∀ a ∈ floats, ArgOf P L a) ∧
      ∃ s1, CondFacts P s s1 r ∧ ItemsFacts P Lf L s1 its
  | L, s, .is arg _ _ checks caps _ :: its => ArgOf P L arg ∧ CapVals P caps ∧
      ∃ s1, ChecksFacts P Lf s checks.toList s1 ∧ ItemsFacts P Lf (fun k => L k ∨ capKeys P caps k) s1 its

/-- A capture has what its match took. -/
def CapsAre (sem : Array V) (w : Array Char) (at_ : Array (Option Nat)) (caps : Array (Nat × Bool × Nat)) : Prop :=
  ∀ c ∈ caps, sem[c.2.2]! = capVal w at_ c.1 c.2.1

/-- Every capture of every match of the clause has what it took. -/
def MatchesAre (sem : Array V) : List CItem' → List Matcher → Prop
  | [], _ => True
  | .expr _ _ _ :: its, ms => MatchesAre sem its ms
  | .is arg _ _ checks caps _ :: its, ms => (∀ s len at_ n, sem[arg]! = .text s len → (ms.headD default).run s.toList = (some at_, n) →
      CapsAre sem s.toList.toArray at_ caps ∧ ∀ u, UCheck.conds u ∈ checks → CapsAre sem s.toList.toArray at_ u.caps) ∧
      MatchesAre sem its ms.tail

/-! ## The run -/

section
variable {D : FileSt} {P : Prog} {q : Placed} {sets : Array PSet} {lam : Key → V}

/-- Setting: the program, the places all of a clause's values have at the end, and the sets of the file. -/
structure Setting (D : FileSt) (P : Prog) (q : Placed) (sets : Array PSet) : Prop where
  prog : ProgOk D P
  placed : PlacedOk P.vals q
  same : ∀ (i : Nat) T, D.psets[i]? = some T → sets[i]? = some T

/-- What rests on nothing is worked out when the schema is loaded. -/
theorem const_of_within (hP : ProgOk D P) {v : Nat} (h : Within P (fun _ => False) v) : (P.const v).isSome = true := by
  induction h with
  | arg _ _ h | cap _ _ h => exact h.elim
  | @num v d h1 h2 =>
    have := hP.info v _ (getElem?_of_lt h1)
    unfold InfoOk at this; rw [h2] at this
    rw [Prog.const, this.2.1]; rfl
  | @str v i h1 h2 =>
    have := hP.info v _ (getElem?_of_lt h1)
    unfold InfoOk at this; rw [h2] at this
    obtain ⟨_, _, s, _, h⟩ := this
    rw [Prog.const, h]; rfl
  | @op v o h1 h2 _ ih =>
    have := hP.info v _ (getElem?_of_lt h1)
    unfold InfoOk at this; rw [h2] at this
    rw [Prog.const, this.2.2.1, ite_eq_left (List.all_eq_true.mpr fun a ha => ih a ha)]; rfl

theorem Within.both {L L' : Key → Prop} {v : Nat} (h : Within P L v) (h' : Within P L' v) : Within P (fun k => L k ∧ L' k) v := by
  induction h with
  | arg h1 h2 h3 =>
    refine .arg h1 h2 ⟨h3, ?_⟩
    cases h' with
    | arg _ h _ => rw [h2] at h; cases h; assumption
    | cap _ h _ | num _ h | str _ h | op _ h _ => rw [h2] at h; cases h
  | cap h1 h2 h3 =>
    refine .cap h1 h2 ⟨h3, ?_⟩
    cases h' with
    | cap _ h _ => rw [h2] at h; cases h; assumption
    | arg _ h _ | num _ h | str _ h | op _ h _ => rw [h2] at h; cases h
  | num h1 h2 => exact .num h1 h2
  | str h1 h2 => exact .str h1 h2
  | op h1 h2 _ ih => exact .op h1 h2 fun a ha => ih a ha (h'.kids h2 a ha)

theorem const_of_disjoint (hP : ProgOk D P) {L L' : Key → Prop} (hd : ∀ k, L k → ¬ L' k) {v : Nat} (h : Within P L v) (h' : Within P L' v) :
    (P.const v).isSome = true := const_of_within hP ((h.both h').mono fun k hk => hd k hk.1 hk.2)

/-- The operation of a value, as its place computes it. -/
theorem Setting.op (S : Setting D P q sets) (lam : Key → V) {v : Nat} {o : Op} (h : P.IsOp v o) :
    opAt P.vals v = o ∧ (P.sem D.psets lam)[v]! = o.run sets ((P.sem D.psets lam)[·]!) := by
  refine ⟨by rw [opAt, h.2], ?_⟩
  rw [S.prog.sem_node lam h.1, VInfo.at, h.2]
  have hi := S.prog.info v _ (getElem?_of_lt h.1)
  unfold InfoOk at hi; rw [h.2] at hi
  cases o with
  | set a s k =>
    obtain ⟨T, hT⟩ := hi.2.2.2.2
    simp only [Op.run, hT, S.same _ _ hT]
  | _ => rfl

/-- What is in place: literals from the start; of the values within `L`, names, and the operations that `s` has. -/
def Ready (P : Prog) (L : Key → Prop) (s : Array Bool) (G : Nat → Prop) : Prop :=
  ∀ v, Within P L v → (P.const v).isSome = true ∨ (∀ o, P.vals[v]!.key ≠ .op o) ∨ s[v]! = true → G v

/-- **A condition runs**: it is true exactly when its value is, and it takes a step for each operation and for each character read. -/
theorem cond_run (S : Setting D P q sets) {s s' : Array Bool} {r : Root} (F : CondFacts P s s' r) {L : Key → Prop} (hw : Within P L r.2)
    {G : Nat → Prop} (hG : Ready P L s G) {vs : Array V} (hs : vs.size = q.init.size) (hv : InPlace q vs (P.sem D.psets lam) G)
    {p p' : Placed} {msg : Option String} {floats : Array Nat} {rc : RCond} (hp : PlacedOk P.vals p) (hc : p.cond P.vals r msg floats = (p', rc))
    (hq : p'.Le q) (hf : ∀ a ∈ floats, G a ∧ p.Has a) :
    ∃ vs' n, Gives (rc.run sets vs) (!(floats.any fun a => (P.sem D.psets lam)[a]! == .flt .nan) && (P.sem D.psets lam)[r.2]!.isTrue, vs') n ∧
      n ≤ condOps P.vals r + floats.size + condChars P.vals (P.sem D.psets lam) r ∧
      vs'.size = q.init.size ∧ InPlace q vs' (P.sem D.psets lam) (fun v => G v ∨ v ∈ live P.vals r.1.toList) := by
  obtain ⟨_, c2, c3, c4, _, c6, c7⟩ := cond_ok hp (fun v hv => by obtain ⟨o, h⟩ := F.ops v hv; exact ⟨o, h.2⟩) hc
  obtain ⟨d1, d2⟩ := c7 q hq
  have hlive : ∀ v ∈ live P.vals r.1.toList, v ∈ r.1 ∧ P.const v = none := by
    intro v hv
    obtain ⟨h1, h2⟩ := List.mem_filter.mp hv
    exact ⟨Array.mem_toList_iff.mp h1, Option.isNone_iff_eq_none.mp h2⟩
  have need : ∀ a, Within P L a → ((∀ o, P.vals[a]!.key ≠ .op o) ∨ s[a]! = true ∨ a ∈ r.1) → G a ∨ a ∈ live P.vals r.1.toList := by
    intro a ha h
    cases hcn : P.const a with
    | some c => exact .inl (hG a ha (.inl (by rw [hcn]; rfl)))
    | none =>
      rcases h with h | h | h
      · exact .inl (hG a ha (.inr (.inl h)))
      · exact .inl (hG a ha (.inr (.inr h)))
      · exact .inr (List.mem_filter.mpr ⟨Array.mem_toList_iff.mpr h, Option.isNone_iff_eq_none.mpr hcn⟩)
  have opn : ∀ a : Nat, (∃ o, P.vals[a]!.key = .op o) ∨ ∀ o, P.vals[a]!.key ≠ .op o := by
    intro a
    by_cases h : ∃ o, P.vals[a]!.key = .op o
    · exact .inl h
    · exact .inr fun o ho => h ⟨o, ho⟩
  obtain ⟨vs', e1, e2, e3⟩ := run_ops S.placed (sets := sets) (sem := P.sem D.psets lam) (live P.vals r.1.toList) (G := G) (vs := vs) (n := 0) hs hv
    (fun v hv => by
      obtain ⟨h1, _⟩ := hlive v hv
      obtain ⟨o, ho⟩ := F.ops v h1
      obtain ⟨h2, h3⟩ := c4 v hv
      refine ⟨h2.le hq, fun a ha => (h3 a ha).le hq, ?_⟩
      rw [(S.op lam ho).1]; exact (S.op lam ho).2)
    (fun l1 v l2 he a ha => by
      have hv : v ∈ live P.vals r.1.toList := by rw [he]; simp
      obtain ⟨h1, _⟩ := hlive v hv
      obtain ⟨o, ho⟩ := F.ops v h1
      rw [(S.op lam ho).1] at ha
      have hlt := S.prog.operand ho.1 ho.2 a ha
      have hwa := (F.within L hw v h1).kids ho.2 a ha
      have : G a ∨ a ∈ live P.vals r.1.toList := by
        refine need a hwa ?_
        rcases opn a with ⟨o', ho'⟩ | h
        · exact .inr (F.closed v h1 o ho.2 a ha o' ho')
        · exact .inl h
      refine this.imp id fun h => ?_
      -- Found in order: an operand is before what needs it.
      have hso : (live P.vals r.1.toList).Pairwise (· < ·) := F.sorted.filter _
      rw [he] at h hso
      rcases List.mem_append.mp h with h | h
      · exact h
      · rcases List.mem_cons.mp h with rfl | h
        · omega
        · have := (List.pairwise_cons.mp (List.pairwise_append.mp hso).2.1).1 a h; omega)
  have hroot : vs'[rc.root]! = (P.sem D.psets lam)[r.2]! := by
    obtain ⟨i, hi⟩ := c3.le hq
    rw [d2, Placed.at_eq hi]
    refine e3 r.2 i (need r.2 hw ?_) hi
    rcases opn r.2 with ⟨o, ho⟩ | h
    · exact .inr (F.whole o ho)
    · exact .inl h
  have hfl : (rc.floats.any fun a => vs'[a]! == .flt .nan) = floats.any fun a => (P.sem D.psets lam)[a]! == .flt .nan := by
    rw [c6, Array.any_map]
    rw [Bool.eq_iff_iff, Array.any_eq_true', Array.any_eq_true']
    refine exists_congr fun a => and_congr_right fun ha => ?_
    obtain ⟨h1, h2⟩ := hf a ha
    obtain ⟨i, hi⟩ := h2.le (c2.trans hq)
    simp only [Function.comp_apply, ← Placed.at_le hq (h2.le c2), Placed.at_eq hi, e3 a i (.inl h1) hi]
  refine ⟨vs', (0 + ((live P.vals r.1.toList).map (opSteps P.vals (P.sem D.psets lam))).sum + rc.floats.size) + 0, ?_, ?_, e2, e3⟩
  · unfold RCond.run
    rw [← Array.foldl_toList, d1, e1]
    dsimp only
    refine Gives.bind (Gives.spend _) ?_
    rw [hroot, hfl]
    exact Gives.pure _
  · rw [c6, Array.size_map]
    have : ((live P.vals r.1.toList).map (opSteps P.vals (P.sem D.psets lam))).sum ≤
        (r.1.toList.map fun v => (opAt P.vals v).weight).sum +
          (r.1.toList.map fun v => (opAt P.vals v).perChar * (opAt P.vals v).chars ((P.sem D.psets lam)[·]!)).sum := by
      generalize r.1.toList = l
      induction l with
      | nil => simp [live]
      | cons v l ih =>
        simp only [live] at ih ⊢
        rw [List.filter_cons]
        split <;> simp only [List.map_cons, List.sum_cons, opSteps] at ih ⊢ <;> omega
    simp only [condOps, condChars] at this ⊢
    omega

/-- What is worked out when the schema is loaded rests on nothing. -/
theorem within_of_const (hP : ProgOk D P) (L : Key → Prop) : ∀ v, v < P.vals.size → (P.const v).isSome = true → Within P L v := by
  intro v
  induction v using Nat.strongRecOn with
  | _ v ih =>
  intro hv hc
  have hi := hP.info v _ (getElem?_of_lt hv)
  unfold InfoOk at hi
  split at hi
  · next o ho =>
    refine .op hv ho fun a ha => ih a (hi.1 a ha) (Nat.lt_trans (hi.1 a ha) hv) ?_
    rw [Prog.const, hi.2.2.1] at hc
    split at hc
    · next h => exact List.all_eq_true.mp h a ha
    · cases hc
  · next d hd => exact .num hv hd
  · next d hd => exact .str hv hd
  · rw [Prog.const, hi] at hc; cases hc
  · rw [Prog.const, hi] at hc; cases hc

/-- In place: literals, and of what rests on the clause's names `Lf` the operations that `s` has. -/
def Had (P : Prog) (Lf : Key → Prop) (s : Array Bool) (G : Nat → Prop) : Prop :=
  ∀ v, Within P Lf v → (P.const v).isSome = true ∨ s[v]! = true → G v

/-- In place: the names `L`. -/
def Leaves (P : Prog) (L : Key → Prop) (G : Nat → Prop) : Prop := ∀ v, Within P L v → (∀ o, P.vals[v]!.key ≠ .op o) → G v

theorem Had.ready {L Lf : Key → Prop} {s : Array Bool} {G : Nat → Prop} (h : Had P Lf s G) (hl : Leaves P L G) (hs : ∀ k, L k → Lf k) :
    Ready P L s G := by
  intro v hv hr
  rcases hr with hr | hr | hr
  · exact h v (hv.mono hs) (.inl hr)
  · exact hl v hv hr
  · exact h v (hv.mono hs) (.inr hr)

theorem live_of {r : Root} {v : Nat} (hv : v ∈ r.1) (hc : P.const v = none) : v ∈ live P.vals r.1.toList :=
  List.mem_filter.mpr ⟨Array.mem_toList_iff.mpr hv, Option.isNone_iff_eq_none.mpr hc⟩

theorem Had.step {Lf : Key → Prop} {s s' : Array Bool} {G : Nat → Prop} {r : Root} (h : Had P Lf s G) (F : CondFacts P s s' r) :
    Had P Lf s' fun v => G v ∨ v ∈ live P.vals r.1.toList := by
  intro v hv hr
  cases hc : P.const v with
  | some c => exact .inl (h v hv (.inl (by rw [hc]; rfl)))
  | none =>
    rcases hr with hr | hr
    · rw [hc] at hr; cases hr
    · rcases (F.mem v).mp hr with h1 | h1
      · exact .inl (h v hv (.inr h1))
      · exact .inr (live_of h1 hc)

/-- What only a use of a named pattern needs, no other condition does: it rests on that use's captures. -/
theorem Had.other (hP : ProgOk D P) {Lf LU : Key → Prop} (hd : ∀ k, Lf k → ¬ LU k) : ∀ {cs : List (Root × Option String)} {s s' : Array Bool}
    {G : Nat → Prop}, Had P Lf s G → CondsFacts P LU s cs s' → Had P Lf s' G := by
  intro cs
  induction cs with
  | nil => intro s s' G h F; rw [show s' = s from F]; exact h
  | cons c cs ih =>
    intro s s' G h F
    obtain ⟨hw, s1, F1, F2⟩ := F
    refine ih (fun v hv hr => ?_) F2
    rcases hr with hr | hr
    · exact h v hv (.inl hr)
    · rcases (F1.mem v).mp hr with h1 | h1
      · exact h v hv (.inr h1)
      · exact h v hv (.inl (const_of_disjoint hP hd hv (F1.within _ hw v h1)))

/-- Conditions renumbered one after the other. -/
def PlacedConds (vals : Array VInfo) : Placed → List (Root × Option String) → List RCond → Placed → Prop
  | p, [], [], p' => p' = p
  | p, c :: cs, rc :: rcs, p' => ∃ p1, p.cond vals c.1 c.2 #[] = (p1, rc) ∧ PlacedConds vals p1 cs rcs p'
  | _, _, _, _ => False

theorem placedConds_ok {vals : Array VInfo} : ∀ (cs : List (Root × Option String)) {p p' : Placed} {out out' : Array RCond},
    cs.foldl (fun (p, out) (r, msg) => let (p, rc) := p.cond vals r msg #[]; (p, out.push rc)) (p, out) = (p', out') →
    ∃ rcs, out'.toList = out.toList ++ rcs ∧ PlacedConds vals p cs rcs p' := by
  intro cs
  induction cs with
  | nil => intro p p' out out' h; cases h; exact ⟨[], by simp, rfl⟩
  | cons c cs ih =>
    intro p p' out out' h
    rw [List.foldl_cons] at h
    cases hc : p.cond vals c.1 c.2 #[] with
    | mk p1 rc =>
    simp only [hc] at h
    obtain ⟨rcs, h1, h2⟩ := ih h
    exact ⟨rc :: rcs, by rw [h1]; simp, p1, hc, h2⟩

theorem CondsFacts.ops {L : Key → Prop} : ∀ {cs : List (Root × Option String)} {s s' : Array Bool}, CondsFacts P L s cs s' →
    ∀ c ∈ cs, ∀ v ∈ c.1.1, ∃ o, P.vals[v]!.key = .op o := by
  intro cs
  induction cs with
  | nil => intro s s' _ c hc; cases hc
  | cons c cs ih =>
    intro s s' h c' hc'
    obtain ⟨_, s1, F, h⟩ := h
    rcases List.mem_cons.mp hc' with rfl | hc'
    · intro v hv; obtain ⟨o, ho⟩ := F.ops v hv; exact ⟨o, ho.2⟩
    · exact ih h c' hc'

theorem placedConds_le {vals : Array VInfo} : ∀ {cs : List (Root × Option String)} {rcs : List RCond} {p p' : Placed}, PlacedOk vals p →
    (∀ c ∈ cs, ∀ v ∈ c.1.1, ∃ o, vals[v]!.key = .op o) → PlacedConds vals p cs rcs p' → PlacedOk vals p' ∧ p.Le p' := by
  intro cs
  induction cs with
  | nil =>
    intro rcs p p' hp _ h
    cases rcs with
    | nil => rw [show p' = p from h]; exact ⟨hp, .refl _⟩
    | cons _ _ => exact h.elim
  | cons c cs ih =>
    intro rcs p p' hp ho h
    cases rcs with
    | nil => exact h.elim
    | cons rc rcs =>
      obtain ⟨p1, h1, h2⟩ := h
      obtain ⟨a1, a2, _⟩ := cond_ok hp (ho c List.mem_cons_self) h1
      obtain ⟨b1, b2⟩ := ih a1 (fun c hc => ho c (List.mem_cons_of_mem _ hc)) h2
      exact ⟨b1, a2.trans b2⟩

theorem conds_run (S : Setting D P q sets) (dflt : String) {L Lf : Key → Prop} : ∀ {cs : List (Root × Option String)} {rcs : List RCond} {p p' : Placed}
    {s s' : Array Bool} {G : Nat → Prop} {vs : Array V}, CondsFacts P L s cs s' → Ready P L s G → vs.size = q.init.size →
    InPlace q vs (P.sem D.psets lam) G → PlacedOk P.vals p → PlacedConds P.vals p cs rcs p' → p'.Le q → Had P Lf s G →
    ∃ vs' n, Gives (runConds sets dflt rcs vs) (refConds (P.sem D.psets lam) dflt cs, vs') n ∧
      n ≤ (cs.map fun c => condOps P.vals c.1).sum + (cs.map fun c => condChars P.vals (P.sem D.psets lam) c.1).sum ∧ vs'.size = q.init.size ∧
      (refConds (P.sem D.psets lam) dflt cs = none → ∃ G' : Nat → Prop, (∀ v, G v → G' v) ∧ InPlace q vs' (P.sem D.psets lam) G' ∧ Had P Lf s' G') := by
  intro cs
  induction cs with
  | nil =>
    intro rcs p p' s s' G vs F hG hs hv hp hc hq hh
    cases rcs with
    | nil => exact ⟨vs, 0, Gives.pure _, Nat.zero_le _, hs, fun _ => ⟨G, fun _ h => h, hv, by rw [show s' = s from F]; exact hh⟩⟩
    | cons _ _ => exact hc.elim
  | cons c cs ih =>
    intro rcs p p' s s' G vs F hG hs hv hp hc hq hh
    cases rcs with
    | nil => exact hc.elim
    | cons rc rcs =>
      obtain ⟨p1, h1, h2⟩ := hc
      obtain ⟨hw, s1, F1, F2⟩ := F
      obtain ⟨a1, a2, _, _, a5, _⟩ := cond_ok hp (fun v hv => by obtain ⟨o, h⟩ := F1.ops v hv; exact ⟨o, h.2⟩) h1
      obtain ⟨b1, b2⟩ := placedConds_le a1 F2.ops h2
      obtain ⟨vs1, n1, c1, c2, c3, c4⟩ := cond_run S (lam := lam) F1 hw hG hs hv hp h1 (b2.trans hq) (by simp)
      simp only [Array.size_empty] at c2
      unfold runConds refConds
      by_cases hok : (P.sem D.psets lam)[c.1.2]!.isTrue = true
      · have hG1 : Ready P L s1 fun v => G v ∨ v ∈ live P.vals c.1.1.toList := by
          intro v hv hr
          cases hcn : P.const v with
          | some x => exact .inl (hG v hv (.inl (by rw [hcn]; rfl)))
          | none =>
            rcases hr with hr | hr | hr
            · rw [hcn] at hr; cases hr
            · exact .inl (hG v hv (.inr (.inl hr)))
            · rcases (F1.mem v).mp hr with h | h
              · exact .inl (hG v hv (.inr (.inr h)))
              · exact .inr (live_of h hcn)
        obtain ⟨vs2, n2, d1, d2, d3, d4⟩ := ih F2 hG1 c3 c4 a1 h2 hq (hh.step F1)
        rw [hok] at c1
        rw [ite_eq_left hok]
        refine ⟨vs2, n1 + n2, c1.bind (by simpa using d1), ?_, d3, fun h => ?_⟩
        · simp only [List.map_cons, List.sum_cons]; omega
        · obtain ⟨G', e1, e2, e3⟩ := d4 h
          exact ⟨G', fun v hv => e1 v (.inl hv), e2, e3⟩
      · have hok' : (P.sem D.psets lam)[c.1.2]!.isTrue = false := by simpa using hok
        rw [hok'] at c1 ⊢
        refine ⟨vs1, n1 + 0, c1.bind (by simpa [a5] using Gives.pure _), ?_, c3, fun h => by cases h⟩
        simp only [List.map_cons, List.sum_cons]; omega

/-- Captures put in their places. -/
theorem putCaps_ok (hq : PlacedOk P.vals q) {sem : Array V} {w : Array Char} {at_ : Array (Option Nat)} : ∀ (caps : List (Nat × Bool × Nat)) {G : Nat → Prop}
    {vs : Array V}, vs.size = q.init.size → InPlace q vs sem G → (∀ c ∈ caps, q.Has c.2.2 ∧ sem[c.2.2]! = capVal w at_ c.1 c.2.1) →
    ((caps.map fun c => (⟨c.1, c.2.1, q.at c.2.2⟩ : RCap)).foldl (fun vs x => vs.set! x.dst (capVal w at_ x.tag x.int)) vs).size = q.init.size ∧
    InPlace q ((caps.map fun c => (⟨c.1, c.2.1, q.at c.2.2⟩ : RCap)).foldl (fun vs x => vs.set! x.dst (capVal w at_ x.tag x.int)) vs) sem
      fun v => G v ∨ ∃ c ∈ caps, v = c.2.2 := by
  intro caps
  induction caps with
  | nil => intro G vs hs hv _; exact ⟨hs, fun v i h => hv v i (by simpa using h)⟩
  | cons c caps ih =>
    intro G vs hs hv hc
    obtain ⟨⟨i, hi⟩, h2⟩ := hc c List.mem_cons_self
    have hv' : InPlace q (vs.set! i (capVal w at_ c.1 c.2.1)) sem fun v => G v ∨ v = c.2.2 := by
      intro v j h hj
      by_cases hij : i = j
      · subst hij
        rw [getElem!_set_eq (by rw [hs]; exact (hq.get _ _ hi).1), ← h2, hq.inj _ _ _ hj hi]
      · rw [getElem!_set_ne hij]
        rcases h with h | rfl
        · exact hv v j h hj
        · rw [hi] at hj; cases hj; exact absurd rfl hij
    obtain ⟨k1, k2⟩ := ih (vs := vs.set! i (capVal w at_ c.1 c.2.1)) (by simpa using hs) hv' (fun c' h => hc c' (List.mem_cons_of_mem _ h))
    simp only [List.map_cons, List.foldl_cons, Placed.at_eq hi]
    refine ⟨k1, fun v j h hj => k2 v j ?_ hj⟩
    rcases h with h | ⟨c', h, rfl⟩
    · exact .inl (.inl h)
    · rcases List.mem_cons.mp h with rfl | h
      · exact .inl (.inr rfl)
      · exact .inr ⟨c', h, rfl⟩

theorem caps_ok {vals : Array VInfo} {p p' : Placed} {caps : Array (Nat × Bool × Nat)} {rcs : Array RCap} (hp : PlacedOk vals p)
    (h : p.caps vals caps = (p', rcs)) : PlacedOk vals p' ∧ p.Le p' ∧ (∀ c ∈ caps, p'.Has c.2.2) ∧
      ∀ q, p'.Le q → rcs.toList = caps.toList.map fun c => (⟨c.1, c.2.1, q.at c.2.2⟩ : RCap) := by
  unfold Placed.caps at h
  cases h
  have e : caps.foldl (fun p (x : Nat × Bool × Nat) => p.put vals x.2.2) p = (caps.toList.map (·.2.2)).foldl (Placed.put vals) p := by
    rw [List.foldl_map, Array.foldl_toList]
  obtain ⟨h1, h2, h3⟩ := puts_ok (vals := vals) (caps.toList.map (·.2.2)) hp
  rw [← e] at h1 h2 h3
  refine ⟨h1, h2, fun c hc => h3 _ (List.mem_map.mpr ⟨c, Array.mem_toList_iff.mpr hc, rfl⟩), fun q hq => ?_⟩
  rw [Array.toList_map]
  refine List.map_congr_left fun c hc => ?_
  have := h3 _ (List.mem_map.mpr ⟨c, hc, rfl⟩)
  simp only [Placed.at_le hq this]

/-- Checks renumbered one after the other. -/
def PlacedChecks (vals : Array VInfo) : Placed → List UCheck → List RCheck → Placed → Prop
  | p, [], [], p' => p' = p
  | p, .range t lo hi :: chs, rch :: rchs, p' => rch = .range t lo hi ∧ PlacedChecks vals p chs rchs p'
  | p, .conds u :: chs, rch :: rchs, p' => ∃ p1 rcaps p2 rconds, p.caps vals u.caps = (p1, rcaps) ∧ p1.conds vals u.conds = (p2, rconds) ∧
      rch = .conds u.tag rcaps rconds ∧ PlacedChecks vals p2 chs rchs p'
  | _, _, _, _ => False

theorem placedChecks_ok {vals : Array VInfo} : ∀ (chs : List UCheck) {p p' : Placed} {out out' : Array RCheck},
    chs.foldl (Placed.check vals) (p, out) = (p', out') → ∃ rchs, out'.toList = out.toList ++ rchs ∧ PlacedChecks vals p chs rchs p' := by
  intro chs
  induction chs with
  | nil => intro p p' out out' h; cases h; exact ⟨[], by simp, rfl⟩
  | cons ch chs ih =>
    intro p p' out out' h
    rw [List.foldl_cons] at h
    cases ch with
    | range t lo hi =>
      obtain ⟨rchs, h1, h2⟩ := ih h
      exact ⟨.range t lo hi :: rchs, by rw [h1]; simp, rfl, h2⟩
    | conds u =>
      unfold Placed.check at h
      dsimp only at h
      cases h1 : p.caps vals u.caps with
      | mk p1 rcaps =>
      rw [h1] at h
      dsimp only at h
      cases h2 : p1.conds vals u.conds with
      | mk p2 rconds =>
      rw [h2] at h
      obtain ⟨rchs, h3, h4⟩ := ih h
      exact ⟨.conds u.tag rcaps rconds :: rchs, by rw [h3]; simp, p1, rcaps, p2, rconds, h1, h2, rfl, h4⟩

theorem conds_placed {vals : Array VInfo} {p p' : Placed} {cs : Array (Root × Option String)} {rcs : Array RCond} (h : p.conds vals cs = (p', rcs)) :
    PlacedConds vals p cs.toList rcs.toList p' := by
  unfold Placed.conds at h
  rw [← Array.foldl_toList] at h
  obtain ⟨l, h1, h2⟩ := placedConds_ok cs.toList h
  rw [show rcs.toList = l by simpa using h1]; exact h2

theorem placedChecks_le {Lf : Key → Prop} : ∀ {chs : List UCheck} {rchs : List RCheck} {p p' : Placed} {s s' : Array Bool}, PlacedOk P.vals p →
    ChecksFacts P Lf s chs s' → PlacedChecks P.vals p chs rchs p' → PlacedOk P.vals p' ∧ p.Le p' := by
  intro chs
  induction chs with
  | nil =>
    intro rchs p p' s s' hp _ h
    cases rchs with
    | nil => rw [show p' = p from h]; exact ⟨hp, .refl _⟩
    | cons _ _ => exact h.elim
  | cons ch chs ih =>
    intro rchs p p' s s' hp F h
    cases rchs with
    | nil => cases ch <;> exact h.elim
    | cons rch rchs =>
      cases ch with
      | range t lo hi => exact ih hp F h.2
      | conds u =>
        obtain ⟨p1, rcaps, p2, rconds, h1, h2, _, h4⟩ := h
        obtain ⟨_, _, _, s1, F1, F2⟩ := F
        obtain ⟨a1, a2, _⟩ := caps_ok hp h1
        obtain ⟨b1, b2⟩ := placedConds_le a1 F1.ops (conds_placed h2)
        obtain ⟨c1, c2⟩ := ih b1 F2 h4
        exact ⟨c1, (a2.trans b2).trans c2⟩

/-- A value is found by what it is. -/
theorem key_inj (hP : ProgOk D P) {v w : Nat} (hv : v < P.vals.size) (hw : w < P.vals.size) (h : P.vals[v]!.key = P.vals[w]!.key) : v = w := by
  have h1 := (hP.ids _ _).mpr ⟨_, getElem?_of_lt hv, rfl⟩
  have h2 := (hP.ids _ _).mpr ⟨_, getElem?_of_lt hw, rfl⟩
  rw [h, h2] at h1; cases h1; rfl

theorem checks_run (S : Setting D P q sets) (msg : Option String) (w : Array Char) (at_ : Array (Option Nat)) {Lf : Key → Prop} : ∀ {chs : List UCheck}
    {rchs : List RCheck} {p p' : Placed} {s s' : Array Bool} {G : Nat → Prop} {vs : Array V}, ChecksFacts P Lf s chs s' →
    vs.size = q.init.size → InPlace q vs (P.sem D.psets lam) G → PlacedOk P.vals p → PlacedChecks P.vals p chs rchs p' → p'.Le q → Had P Lf s G →
    (∀ u, UCheck.conds u ∈ chs → CapsAre (P.sem D.psets lam) w at_ u.caps) →
    ∃ vs' n, Gives (runChecks sets msg w at_ rchs vs) (refChecks (P.sem D.psets lam) msg w at_ chs, vs') n ∧
      n ≤ (chs.map (checkOps P.vals)).sum + (chs.map (checkChars P.vals (P.sem D.psets lam))).sum ∧ vs'.size = q.init.size ∧
      (refChecks (P.sem D.psets lam) msg w at_ chs = none →
        ∃ G' : Nat → Prop, (∀ v, G v → G' v) ∧ InPlace q vs' (P.sem D.psets lam) G' ∧ Had P Lf s' G') := by
  intro chs
  induction chs with
  | nil =>
    intro rchs p p' s s' G vs F hs hv hp hc hq hh _
    cases rchs with
    | nil => exact ⟨vs, 0, Gives.pure _, Nat.zero_le _, hs, fun _ => ⟨G, fun _ h => h, hv, by rw [show s' = s from F]; exact hh⟩⟩
    | cons _ _ => exact hc.elim
  | cons ch chs ih =>
    intro rchs p p' s s' G vs F hs hv hp hc hq hh hcaps
    cases rchs with
    | nil => cases ch <;> exact hc.elim
    | cons rch rchs =>
      cases ch with
      | range t lo hi =>
        obtain ⟨rfl, hc⟩ := hc
        unfold runChecks refChecks
        cases hb : rangeFails lo hi (capVal w at_ t true) with
        | true =>
          refine ⟨vs, 1 + 0, (Gives.spend 1).bind (Gives.pure _), ?_, hs, fun h => by cases h⟩
          simp only [List.map_cons, List.sum_cons, checkOps]; omega
        | false =>
          obtain ⟨vs', n, d1, d2, d3, d4⟩ := ih F hs hv hp hc hq hh (fun u hu => hcaps u (List.mem_cons_of_mem _ hu))
          refine ⟨vs', 1 + n, (Gives.spend 1).bind d1, ?_, d3, d4⟩
          simp only [List.map_cons, List.sum_cons, checkOps, checkChars]; omega
      | conds u =>
        obtain ⟨p1, rcaps, p2, rconds, h1, h2, rfl, h4⟩ := hc
        obtain ⟨hcv, hdis, hfresh, s1, F1, F2⟩ := F
        obtain ⟨a1, a2, a3, a4⟩ := caps_ok hp h1
        have h2' := conds_placed h2
        obtain ⟨b1, b2⟩ := placedConds_le a1 F1.ops h2'
        obtain ⟨c1, c2⟩ := placedChecks_le b1 F2 h4
        have hq1 : p1.Le q := (b2.trans c2).trans hq
        unfold runChecks refChecks
        by_cases hskip : (at_.getD (2 * u.tag) none).isNone = true
        · obtain ⟨vs', n, d1, d2, d3, d4⟩ := ih F2 hs hv b1 h4 hq (hh.other S.prog hdis F1) (fun u hu => hcaps u (List.mem_cons_of_mem _ hu))
          refine ⟨vs', 1 + n, (Gives.spend 1).bind ?_, ?_, d3, fun h => ?_⟩
          · simp only [hskip, ↓reduceIte]; exact d1
          · simp only [List.map_cons, List.sum_cons, checkOps, checkChars]; omega
          · simp only [hskip, ↓reduceIte] at h; exact d4 h
        · have hcp := putCaps_ok S.placed (w := w) (at_ := at_) (sem := P.sem D.psets lam) u.caps.toList hs hv
            (fun c hc => ⟨(a3 c (Array.mem_toList_iff.mp hc)).le hq1, hcaps u List.mem_cons_self c (Array.mem_toList_iff.mp hc)⟩)
          rw [← a4 q hq1, Array.foldl_toList] at hcp
          obtain ⟨e1, e2⟩ := hcp
          have hh2 : Had P Lf s fun v => G v ∨ ∃ c ∈ u.caps.toList, v = c.2.2 := fun v hv hr => .inl (hh v hv hr)
          have hready : Ready P (capKeys P u.caps) s fun v => G v ∨ ∃ c ∈ u.caps.toList, v = c.2.2 := by
            intro v hv hr
            have hcn : ∀ (h : (P.const v).isSome = true), G v := fun h => hh v (within_of_const S.prog Lf v hv.lt h) (.inl h)
            rcases hr with hr | hr | hr
            · exact .inl (hcn hr)
            · cases hv with
              | arg h5 h6 h7 => 
                obtain ⟨c, hc, h8⟩ := h7
                obtain ⟨_, i, h9⟩ := hcv c hc
                rw [h9] at h8; cases h8
              | cap h5 h6 h7 =>
                obtain ⟨c, hc, h8⟩ := h7
                exact .inr ⟨c, Array.mem_toList_iff.mpr hc, key_inj S.prog h5 (hcv c hc).1 (h6.trans h8)⟩
              | num h5 h6 => exact .inl (hcn (const_of_within S.prog (.num h5 h6)))
              | str h5 h6 => exact .inl (hcn (const_of_within S.prog (.str h5 h6)))
              | op _ h6 _ => exact absurd h6 (hr _)
            · exact .inl (hcn (hfresh v hr hv))
          obtain ⟨vs1, n1, f1, f2, f3, f4⟩ := conds_run S (lam := lam) (msg.getD doesNotHold) (Lf := Lf) F1 hready e1 e2 a1 h2' (c2.trans hq) hh2
          have hsz : rcaps.size = u.caps.size := by
            have := congrArg List.length (a4 q hq1); simpa using this
          simp only [hskip]
          cases hr : refConds (P.sem D.psets lam) (msg.getD doesNotHold) u.conds.toList with
          | some m =>
            rw [hr] at f1
            refine ⟨vs1, 1 + (rcaps.size + (n1 + 0)), (Gives.spend 1).bind ((Gives.spend _).bind (f1.bind (Gives.pure _))), ?_, f3, fun h => by cases h⟩
            simp only [List.map_cons, List.sum_cons, checkOps, checkChars]; omega
          | none =>
            rw [hr] at f1
            obtain ⟨G1, g1, g2, g3⟩ := f4 hr
            obtain ⟨vs', n, d1, d2, d3, d4⟩ := ih F2 f3 g2 b1 h4 hq g3 (fun u hu => hcaps u (List.mem_cons_of_mem _ hu))
            refine ⟨vs', 1 + (rcaps.size + (n1 + n)), (Gives.spend 1).bind ((Gives.spend _).bind (f1.bind d1)), ?_, d3, fun h => ?_⟩
            · simp only [List.map_cons, List.sum_cons, checkOps, checkChars]; omega
            · obtain ⟨G', i1, i2, i3⟩ := d4 h
              exact ⟨G', fun v hv => i1 v (g1 v (.inl hv)), i2, i3⟩

/-- Conditions of a clause renumbered one after the other, each match with the next matcher. -/
def PlacedItems (vals : Array VInfo) : Placed → List CItem' → List Matcher → List RItem → Placed → Prop
  | p, [], _, [], p' => p' = p
  | p, .expr r floats msg :: its, ms, it :: rits, p' => ∃ p1 rc, p.cond vals r msg floats = (p1, rc) ∧ it = .expr rc ∧ PlacedItems vals p1 its ms rits p'
  | p, .is arg _ bound checks caps msg :: its, ms, it :: rits, p' => ∃ p1 cs p2 rcaps, checks.toList.foldl (Placed.check vals) (p, #[]) = (p1, cs) ∧
      p1.caps vals caps = (p2, rcaps) ∧
      it = .is { arg := p2.at arg, matcher := ms.headD default, bound, checks := cs, caps := rcaps, msg } ∧ PlacedItems vals p2 its ms.tail rits p'
  | _, _, _, _, _ => False

theorem placedItems_ok {vals : Array VInfo} : ∀ (its : List CItem') {p p' : Placed} {ms ms' : List Matcher} {out out' : Array RItem},
    its.foldl (Placed.item vals) (p, ms, out) = (p', ms', out') → ∃ rits, out'.toList = out.toList ++ rits ∧ PlacedItems vals p its ms rits p' := by
  intro its
  induction its with
  | nil => intro p p' ms ms' out out' h; cases h; exact ⟨[], by simp, rfl⟩
  | cons it its ih =>
    intro p p' ms ms' out out' h
    rw [List.foldl_cons] at h
    cases it with
    | expr r floats msg =>
      unfold Placed.item at h
      dsimp only at h
      cases h1 : p.cond vals r msg floats with
      | mk p1 rc =>
      rw [h1] at h
      obtain ⟨rits, h2, h3⟩ := ih h
      exact ⟨.expr rc :: rits, by rw [h2]; simp, p1, rc, h1, rfl, h3⟩
    | is arg B bound checks caps msg =>
      unfold Placed.item at h
      dsimp only at h
      rw [← Array.foldl_toList] at h
      cases h1 : checks.toList.foldl (Placed.check vals) (p, #[]) with
      | mk p1 cs =>
      rw [h1] at h
      dsimp only at h
      cases h2 : p1.caps vals caps with
      | mk p2 rcaps =>
      rw [h2] at h
      obtain ⟨rits, h3, h4⟩ := ih h
      exact ⟨_ :: rits, by rw [h3]; simp, p1, cs, p2, rcaps, h1, h2, rfl, h4⟩

theorem placedItems_le {Lf : Key → Prop} : ∀ {its : List CItem'} {rits : List RItem} {ms : List Matcher} {p p' : Placed} {s : Array Bool} {L : Key → Prop},
    PlacedOk P.vals p → ItemsFacts P Lf L s its → PlacedItems P.vals p its ms rits p' → PlacedOk P.vals p' ∧ p.Le p' := by
  intro its
  induction its with
  | nil =>
    intro rits ms p p' s L hp _ h
    cases rits with
    | nil => rw [show p' = p from h]; exact ⟨hp, .refl _⟩
    | cons _ _ => exact h.elim
  | cons it its ih =>
    intro rits ms p p' s L hp F h
    cases rits with
    | nil => cases it <;> exact h.elim
    | cons rit rits =>
      cases it with
      | expr r floats msg =>
        obtain ⟨p1, rc, h1, _, h2⟩ := h
        obtain ⟨_, _, _, s1, F1, F2⟩ := F
        obtain ⟨a1, a2, _⟩ := cond_ok hp (fun v hv => by obtain ⟨o, h⟩ := F1.ops v hv; exact ⟨o, h.2⟩) h1
        obtain ⟨b1, b2⟩ := ih a1 F2 h2
        exact ⟨b1, a2.trans b2⟩
      | is arg B bound checks caps msg =>
        obtain ⟨p1, cs, p2, rcaps, h1, h2, _, h3⟩ := h
        obtain ⟨_, _, s1, F1, F2⟩ := F
        obtain ⟨rchs, _, h4⟩ := placedChecks_ok _ h1
        obtain ⟨a1, a2⟩ := placedChecks_le hp F1 h4
        obtain ⟨b1, b2, _⟩ := caps_ok a1 h2
        obtain ⟨c1, c2⟩ := ih b1 F2 h3
        exact ⟨c1, (a2.trans b2).trans c2⟩

/--
**A clause decides what its conditions' values say** (rules.md §9.1–§9.3),
in at most a step for each operation of its program, and the steps of §7.5
for the characters it reads.
-/
theorem items_run (S : Setting D P q sets) {Lf : Key → Prop} : ∀ {its : List CItem'} {rits : List RItem} {ms : List Matcher} {p p' : Placed}
    {s : Array Bool} {L : Key → Prop} {G : Nat → Prop} {vs : Array V}, ItemsFacts P Lf L s its → vs.size = q.init.size →
    InPlace q vs (P.sem D.psets lam) G → PlacedOk P.vals p → PlacedItems P.vals p its ms rits p' → p'.Le q → Had P Lf s G → Leaves P L G →
    (∀ a, ArgOf P L a → p.Has a) → MatchesAre (P.sem D.psets lam) its ms →
    ∃ n, Gives (runItems sets rits vs) (refItems (P.sem D.psets lam) its ms) n ∧
      n ≤ (its.map (itemOps P.vals)).sum + itemsChars P.vals (P.sem D.psets lam) its ms := by
  intro its
  induction its with
  | nil =>
    intro rits ms p p' s L G vs F hs hv hp hc hq hh hl ha hm
    cases rits with
    | nil => exact ⟨0, Gives.pure _, Nat.zero_le _⟩
    | cons _ _ => exact hc.elim
  | cons it its ih =>
    intro rits ms p p' s L G vs F hs hv hp hc hq hh hl ha hm
    cases rits with
    | nil => cases it <;> exact hc.elim
    | cons rit rits =>
      have argG : ∀ a, ArgOf P L a → G a := by
        rintro a ⟨h1, i, h2, h3⟩
        exact hl a (.arg h1 h2 h3) fun o ho => by rw [h2] at ho; cases ho
      cases it with
      | expr r floats msg =>
        obtain ⟨p1, rc, h1, rfl, h2⟩ := hc
        obtain ⟨hsub, hw, hfl, s1, F1, F2⟩ := F
        obtain ⟨a1, a2, _, _, a5, _⟩ := cond_ok hp (fun v hv => by obtain ⟨o, h⟩ := F1.ops v hv; exact ⟨o, h.2⟩) h1
        obtain ⟨b1, b2⟩ := placedItems_le a1 F2 h2
        obtain ⟨vs1, n1, c1, c2, c3, c4⟩ := cond_run S (lam := lam) F1 hw (hh.ready hl hsub) hs hv hp h1 (b2.trans hq)
          (fun a h => ⟨argG a (hfl a h), ha a (hfl a h)⟩)
        unfold runItems refItems
        cases hb : (!(floats.any fun a => (P.sem D.psets lam)[a]! == .flt .nan) && (P.sem D.psets lam)[r.2]!.isTrue) with
        | true =>
          rw [hb] at c1
          obtain ⟨n2, d1, d2⟩ := ih F2 c3 c4 a1 h2 hq (hh.step F1) (fun v hv ho => .inl (hl v hv ho)) (fun a h => (ha a h).le a2) hm
          refine ⟨n1 + n2, c1.bind d1, ?_⟩
          simp only [List.map_cons, List.sum_cons, itemOps, itemsChars]; omega
        | false =>
          rw [hb] at c1
          refine ⟨n1 + 0, c1.bind (by rw [a5]; exact Gives.pure _), ?_⟩
          simp only [List.map_cons, List.sum_cons, itemOps, itemsChars]; omega
      | is arg B bound checks caps msg =>
        obtain ⟨p1, cs, p2, rcaps, h1, h2, rfl, h3⟩ := hc
        obtain ⟨harg, hcv, s1, F1, F2⟩ := F
        obtain ⟨rchs, h4, h5⟩ := placedChecks_ok _ h1
        have h4 : cs.toList = rchs := by simpa using h4
        obtain ⟨a1, a2⟩ := placedChecks_le hp F1 h5
        obtain ⟨b1, b2, b3, b4⟩ := caps_ok a1 h2
        obtain ⟨c1, c2⟩ := placedItems_le b1 F2 h3
        have hq2 := c2.trans hq
        have hq1 := b2.trans hq2
        have hargv : vs[p2.at arg]! = (P.sem D.psets lam)[arg]! := by
          obtain ⟨i, hi⟩ := (ha arg harg).le (a2.trans b2)
          rw [Placed.at_eq hi]; exact hv arg i (argG arg harg) (hq2.place _ _ hi)
        obtain ⟨hm1, hm2⟩ := hm
        have hsz : rcaps.size = caps.size := by
          have := congrArg List.length (b4 q hq2); simpa using this
        -- What the match decides, alone.
        have key : ∃ vs1 n1, Gives (RIs.run { arg := p2.at arg, matcher := ms.headD default, bound, checks := cs, caps := rcaps, msg } sets vs)
            (refIs (P.sem D.psets lam) arg (ms.headD default) bound checks.toList msg, vs1) n1 ∧
            n1 ≤ itemOps P.vals (.is arg B bound checks caps msg) + matchSteps (P.sem D.psets lam) arg (ms.headD default) +
              (checks.toList.map (checkChars P.vals (P.sem D.psets lam))).sum ∧ vs1.size = q.init.size ∧
            (refIs (P.sem D.psets lam) arg (ms.headD default) bound checks.toList msg = none →
              ∃ G' : Nat → Prop, (∀ v, G v → G' v) ∧ (∀ c ∈ caps, G' c.2.2) ∧ InPlace q vs1 (P.sem D.psets lam) G' ∧ Had P Lf s1 G') := by
          unfold RIs.run refIs matchSteps
          simp only [hargv]
          cases hsem : (P.sem D.psets lam)[arg]! with
          | text t len =>
            dsimp only
            by_cases hbd : (bound.any (len > ·)) = true
            · refine ⟨vs, 1 + 0, (Gives.spend 1).bind (by simp only [hbd, ↓reduceIte]; exact Gives.pure _), ?_, hs, fun h => ?_⟩
              · simp only [itemOps]; omega
              · simp only [hbd, ↓reduceIte] at h; cases h
            · simp only [Bool.not_eq_true] at hbd
              simp only [hbd, Bool.false_eq_true, ↓reduceIte]
              cases hrun : (ms.headD default).run t.toList with
              | mk at' n =>
              dsimp only
              cases at' with
              | none =>
                refine ⟨vs, 1 + (n + 0), (Gives.spend 1).bind ((Gives.spend _).bind (Gives.pure _)), ?_, hs, fun h => by cases h⟩
                simp only [itemOps]; omega
              | some at_ =>
                obtain ⟨hc1, hc2⟩ := hm1 t len at_ n hsem hrun
                obtain ⟨vs1, n1, d1, d2, d3, d4⟩ := checks_run S (lam := lam) msg t.toList.toArray at_ (Lf := Lf) F1 hs hv hp h5 hq1 hh
                  (fun u hu => hc2 u (Array.mem_toList_iff.mp hu))
                rw [← h4] at d1
                dsimp only
                cases hr : refChecks (P.sem D.psets lam) msg t.toList.toArray at_ checks.toList with
                | some m =>
                  rw [hr] at d1
                  refine ⟨vs1, 1 + (n + (n1 + 0)), (Gives.spend 1).bind ((Gives.spend _).bind (d1.bind (Gives.pure _))), ?_, d3, fun h => by cases h⟩
                  simp only [itemOps]; omega
                | none =>
                  rw [hr] at d1
                  obtain ⟨G1, g1, g2, g3⟩ := d4 hr
                  have hcp := putCaps_ok S.placed (w := t.toList.toArray) (at_ := at_) (sem := P.sem D.psets lam) caps.toList d3 g2
                    (fun c hc => ⟨(b3 c (Array.mem_toList_iff.mp hc)).le hq2, hc1 c (Array.mem_toList_iff.mp hc)⟩)
                  rw [← b4 q hq2, Array.foldl_toList] at hcp
                  refine ⟨_, 1 + (n + (n1 + (rcaps.size + 0))), (Gives.spend 1).bind ((Gives.spend _).bind (d1.bind ((Gives.spend _).bind (Gives.pure _)))), ?_, hcp.1, fun _ => ?_⟩
                  · simp only [itemOps]; omega
                  · exact ⟨_, fun v hv => .inl (g1 v hv), fun c hc => .inr ⟨c, Array.mem_toList_iff.mpr hc, rfl⟩, hcp.2, fun v hv hr => .inl (g3 v hv hr)⟩
          | _ =>
            refine ⟨vs, 0, Gives.pure _, Nat.zero_le _, hs, fun h => by cases h⟩
        obtain ⟨vs1, n1, k1, k2, k3, k4⟩ := key
        unfold runItems refItems
        cases hr : refIs (P.sem D.psets lam) arg (ms.headD default) bound checks.toList msg with
        | some m =>
          rw [hr] at k1
          refine ⟨n1 + 0, k1.bind (Gives.pure _), ?_⟩
          simp only [List.map_cons, List.sum_cons, itemsChars]; omega
        | none =>
          rw [hr] at k1
          obtain ⟨G', g1, g2, g3, g4⟩ := k4 hr
          have hl' : Leaves P (fun k => L k ∨ capKeys P caps k) G' := by
            intro v hv ho
            cases hv with
            | arg e1 e2 e3 =>
              rcases e3 with e3 | ⟨c, hc, e3⟩
              · exact g1 v (hl v (.arg e1 e2 e3) ho)
              · obtain ⟨_, i, e4⟩ := hcv c hc
                rw [e4] at e3; cases e3
            | cap e1 e2 e3 =>
              rcases e3 with e3 | ⟨c, hc, e3⟩
              · exact g1 v (hl v (.cap e1 e2 e3) ho)
              · rw [key_inj S.prog e1 (hcv c hc).1 (e2.trans e3)]; exact g2 c hc
            | num e1 e2 => exact g1 v (hl v (.num e1 e2) ho)
            | str e1 e2 => exact g1 v (hl v (.str e1 e2) ho)
            | op _ e2 _ => exact absurd e2 (ho _)
          have ha' : ∀ a, ArgOf P (fun k => L k ∨ capKeys P caps k) a → p2.Has a := by
            intro a h
            obtain ⟨e1, i, e2, e3⟩ := h
            rcases e3 with e3 | ⟨c, hc, e3⟩
            · exact (ha a ⟨e1, i, e2, e3⟩).le (a2.trans b2)
            · obtain ⟨_, j, e4⟩ := hcv c hc
              rw [e4] at e3; cases e3
          obtain ⟨n2, d1, d2⟩ := ih F2 k3 g3 b1 h3 hq g4 hl' ha' hm2
          refine ⟨n1 + n2, k1.bind d1, ?_⟩
          simp only [List.map_cons, List.sum_cons, itemsChars]; omega

end

end Haus.Compiled
