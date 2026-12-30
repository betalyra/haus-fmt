import Haus.Compiled.Proofs.Running

/-!
# A clause compiled (rules.md §8.2, step 3)

What `sizeItem` makes of the conditions of a clause, one after the other:
each condition a value of the clause's program that is what is written
(`Den`), and what the run needs to know of the operations found for it
(`ItemsFacts`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- Two lists alike, element by element. -/
inductive Alike {α β : Type} (R : α → β → Prop) : List α → List β → Prop
  | nil : Alike R [] []
  | cons {a : α} {b : β} {as : List α} {bs : List β} : R a b → Alike R as bs → Alike R (a :: as) (b :: bs)

theorem Alike.imp {α β : Type} {R R' : α → β → Prop} (h : ∀ a b, R a b → R' a b) {as : List α} {bs : List β} (ha : Alike R as bs) : Alike R' as bs := by
  induction ha with
  | nil => exact .nil
  | cons h1 _ ih => exact .cons (h _ _ h1) ih

section
variable {D : FileSt}

/-! ## Facts keep when the program grows -/

theorem Prog.IsOp.grow {P P' : Prog} (h : P.Le P') {v : Nat} {o : Op} (ho : P.IsOp v o) : P'.IsOp v o :=
  ⟨Nat.lt_of_lt_of_le ho.1 h.1, by rw [h.get ho.1]; exact ho.2⟩

theorem CondFacts.grow {P P' : Prog} (hP : ProgOk D P) (h : P.Le P') {s s' : Array Bool} {r : Root} (F : CondFacts P s s' r) :
    CondFacts P' s s' r := by
  refine ⟨Nat.lt_of_lt_of_le F.lt h.1, fun v hv => ?_, F.sorted, fun v hv o ho a ha o' ho' => ?_, fun o ho => ?_, F.mem, fun L hL v hv => ?_⟩
  · obtain ⟨o, ho⟩ := F.ops v hv; exact ⟨o, ho.grow h⟩
  · obtain ⟨o1, h1⟩ := F.ops v hv
    rw [h.get h1.1] at ho
    have := Nat.lt_trans (hP.operand h1.1 ho a ha) h1.1
    rw [h.get this] at ho'
    exact F.closed v hv o ho a ha o' ho'
  · rw [h.get F.lt] at ho; exact F.whole o ho
  · exact (F.within L (hL.back hP h F.lt) v hv).le h

theorem CondFacts.seen {P : Prog} {s s1 s' : Array Bool} {r : Root} (h : ∀ v : Nat, s1[v]! = s[v]!) (F : CondFacts P s s' r) : CondFacts P s1 s' r :=
  ⟨F.lt, F.ops, F.sorted, fun v hv o ho a ha o' ho' => by rw [h]; exact F.closed v hv o ho a ha o' ho', fun o ho => by rw [h]; exact F.whole o ho,
    fun v => by rw [h]; exact F.mem v, F.within⟩

/-! ## The state while a clause is compiled -/

/-- What is always so of it. -/
structure CInv (D : FileSt) (c : CSt) : Prop where
  prog : ProgOk D c.P
  size : c.seen.size ≤ c.P.vals.size
  caps : ∀ (v i : Nat), v < c.P.vals.size → c.P.vals[v]!.key = .cap i → i < c.caps
  seen : ∀ v : Nat, c.seen[v]! = true → v < c.P.vals.size

/-- The operations found for conditions, one after the other. -/
def foundIn (rs : List Root) : List Nat := rs.flatMap fun r => r.1.toList

theorem addReads_grow {P P' : Prog} (hP : ProgOk D P) (h : P.Le P') : ∀ (vs : List Nat) (steps : Std.HashMap Nat Nat), (∀ v ∈ vs, v < P.vals.size) →
    vs.foldl (addReads P') steps = vs.foldl (addReads P) steps := by
  intro vs
  induction vs with
  | nil => intro _ _; rfl
  | cons v vs ih =>
    intro steps hv
    have hlt := hv v List.mem_cons_self
    have e : addReads P' steps v = addReads P steps v := by
      unfold addReads
      rw [h.get hlt]
      cases hk : P.vals[v]!.key with
      | op o =>
        dsimp only
        have : ∀ a ∈ o.operands, P'.vals[a]!.origin = P.vals[a]!.origin := fun a ha => by
          rw [h.get (Nat.lt_trans (hP.operand hlt hk a ha) hlt)]
        have e2 : (o.reads fun a => P'.vals[a]!.origin) = o.reads fun a => P.vals[a]!.origin := by
          cases o <;> simp only [Op.reads, Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at this ⊢ <;>
            simp only [List.filterMap_cons, List.filterMap_nil, this]
        rw [e2]
      | _ => rfl
    rw [List.foldl_cons, List.foldl_cons, e]
    exact ih _ fun w hw => hv w (List.mem_cons_of_mem _ hw)

theorem condOps_grow {P P' : Prog} (h : P.Le P') {R : Root} (hv : ∀ v ∈ R.1.toList, v < P.vals.size) : condOps P'.vals R = condOps P.vals R := by
  unfold condOps
  congr 1
  refine List.map_congr_left fun v hm => ?_
  rw [opAt, opAt, h.get (hv v hm)]

/-- What a condition needs is found once. -/
theorem root_ok {c c' : CSt} {r : Nat} {R : Root} {t t' : LoadSt FileSt} (h : CInv D c) (hr : r < c.P.vals.size)
    (hc : c.root r t = .ok (R, c') t') : t'.data = t.data ∧ R.2 = r ∧ c'.P = c.P ∧ c'.caps = c.caps ∧ CInv D c' ∧ CondFacts c.P c.seen c'.seen R ∧
      c'.ops = c.ops + condOps c.P.vals R ∧ c'.steps = R.1.toList.foldl (addReads c.P) c.steps := by
  unfold CSt.root at hc
  obtain ⟨⟨found, seen⟩, t1, h1, h2⟩ := bind_ok hc
  obtain ⟨h3, rfl⟩ := pure_ok h2
  cases h3
  obtain ⟨g1, g2⟩ := growSeen_ok c.seen c.P.vals.size h.size
  obtain ⟨N, e⟩ := segment_ok h.prog g1 hr h1
  have F : CondFacts c.P (growSeen c.seen c.P.vals.size) seen (found, r) := by
    refine ⟨hr, fun v hv => ?_, N.sorted, fun v hv o ho a ha o' ho' => (N.mem a).mp (N.closed v hv o ho a ha o' ho'), fun o ho => (N.mem r).mp (N.whole o ho), N.mem, N.within⟩
    obtain ⟨o, ho, _⟩ := N.ops v hv; exact ⟨o, ho⟩
  refine ⟨e, rfl, rfl, rfl, ⟨h.prog, by dsimp only; rw [N.size]; exact Nat.le_refl _, h.caps, fun v hv => ?_⟩, F.seen fun v => (g2 v).symm, rfl, by rw [Array.foldl_toList]⟩
  rcases (N.mem v).mp hv with hv | hv
  · rw [g2] at hv; exact h.seen v hv
  · obtain ⟨o, ho, _⟩ := N.ops v hv; exact ho.1

/-- New captures are new values, one for each. -/
theorem addCaps_ok {origin : Option Nat} : ∀ (ivs : List (Option Iv)) {c c' : CSt} {vs vs' : Array Nat}, CInv D c →
    c.addCaps origin ivs vs = (vs', c') → CInv D c' ∧ Grown D c.P c'.P ∧ c'.P.unfit = c.P.unfit ∧ c'.seen = c.seen ∧ c'.ops = c.ops ∧ c'.steps = c.steps ∧
      c'.caps = c.caps + ivs.length ∧ ∃ new, vs'.toList = vs.toList ++ new ∧ new.length = ivs.length ∧
        ∀ (j : Nat) (iv : Option Iv), ivs[j]? = some iv → ∃ v w, new[j]? = some v ∧ c.P.vals.size ≤ v ∧ c'.P.vals[v]? = some w ∧
          w.key = .cap (c.caps + j) ∧ w.iv = iv ∧ w.origin = if iv.isSome then none else origin := by
  intro ivs
  induction ivs with
  | nil =>
    intro c c' vs vs' h hc
    cases hc
    exact ⟨h, .refl h.prog, rfl, rfl, rfl, rfl, rfl, [], by simp, rfl, fun j iv h => by simp at h⟩
  | cons iv ivs ih =>
    intro c c' vs vs' h hc
    unfold CSt.addCaps at hc
    cases hv : c.cap iv origin with
    | mk v c1 =>
    rw [hv] at hc
    unfold CSt.cap at hv
    dsimp only at hv
    cases ha : c.P.add { key := .cap c.caps, iv, origin := if iv.isSome then none else origin } with
    | mk v1 P1 =>
    rw [ha] at hv
    simp only [Prod.mk.injEq] at hv
    obtain ⟨rfl, rfl⟩ := hv
    have hnew : c.P.ids[Key.cap c.caps]? = none := by
      cases hi : c.P.ids[Key.cap c.caps]? with
      | none => rfl
      | some i =>
        obtain ⟨w, h1, h2⟩ := (h.prog.ids _ _).mp hi
        have := h.caps i c.caps (lt_of_getElem? h1) (by rw [getElem!_of_getElem? h1]; exact h2)
        omega
    obtain ⟨g1, g2, g3, w, g4, g5, g6⟩ := add_prog h.prog (v := { key := .cap c.caps, iv, origin := if iv.isSome then none else origin })
      (fun _ => by unfold InfoOk; rfl) (fun _ o ho => by cases ho) ha
    have hw := g6 hnew
    subst hw
    have hsz : c.P.vals.size ≤ v1 ∧ ∀ u, u < P1.vals.size → u < c.P.vals.size ∨ u = v1 := by
      unfold Prog.add at ha
      rw [Std.HashMap.get?_eq_getElem?, hnew] at ha
      cases ha
      exact ⟨Nat.le_refl _, fun u hu => by simp at hu; omega⟩
    have h1 : CInv D { P := P1, caps := c.caps + 1, seen := c.seen, ops := c.ops, steps := c.steps } := by
      refine ⟨g1, Nat.le_trans h.size g2.1, fun u i hu hk => ?_, fun u hu => Nat.lt_of_lt_of_le (h.seen u hu) g2.1⟩
      rcases hsz.2 u hu with hu' | rfl
      · rw [g2.get hu'] at hk; have := h.caps u i hu' hk; simp only; omega
      · rw [getElem!_of_getElem? g4] at hk; cases hk; simp
    obtain ⟨k1, k2, k3, k4, k5, k6, k7, new, k8, k9, k10⟩ := ih h1 hc
    have g : Grown D c.P P1 := ⟨h.prog, g1, g2, fun hu => by rw [← g3]; exact hu, fun ho => ho.grow h.prog g2 fun u o hu hn hk => (by
      rcases hsz.2 u hu with hu' | rfl
      · exact absurd hu' hn
      · rw [getElem!_of_getElem? g4] at hk; cases hk), fun u i hu hk => by
      rcases hsz.2 u hu with hu' | rfl
      · exact hu'
      · rw [getElem!_of_getElem? g4] at hk; cases hk⟩
    refine ⟨k1, g.trans k2, k3.trans g3, k4, k5, k6, by rw [k7, List.length_cons]; simp only; omega, v1 :: new, by rw [k8]; simp, by simp [k9], fun j iv' hj => ?_⟩
    cases j with
    | zero =>
      simp only [List.getElem?_cons_zero, Option.some.injEq] at hj
      subst hj
      exact ⟨v1, _, rfl, hsz.1, k2.le.2 _ _ g4, rfl, rfl, rfl⟩
    | succ j =>
      simp only [List.getElem?_cons_succ] at hj
      obtain ⟨v, w, l1, l2, l3, l4, l5, l6⟩ := k10 j iv' hj
      exact ⟨v, w, by simpa using l1, Nat.le_trans g2.1 l2, l3, by rw [l4]; simp only; congr 1; omega, l5, l6⟩

end

/-! ## Conditions of a use -/

/-- A condition whose names are `names`, resolved, its kinds known: it is `x` with its calls written out. -/
def BodyIs (κ : String → Kind) (may : String → Bool) (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) (names : List String)
    (body : Array RNode) (free : Array Bool) (x : Inl) : Prop :=
  ∃ nf slotsK ks, Checked κ may D call str nf names.length body slotsK ks free (fun j => .var names[j]!) ∧
    x = rootInl call str (fun j => .var names[j]!) body

section
variable {D : FileSt} {call : Nat → List Inl → Inl} {str : Nat → String} {κ : String → Kind} {may : String → Bool}
  {ι : String → Option Iv} {A : (Key → V) → (String → V) → Prop}

/-- The values of names: what stands for each in the program. -/
def NamesAre (D : FileSt) (κ : String → Kind) (ι : String → Option Iv) (A : (Key → V) → (String → V) → Prop) (P : Prog) (names : List String) (slots : Array Nat) : Prop :=
  ∀ j, j < names.length → Den D κ ι A P slots[j]! (.var names[j]!)

theorem NamesAre.grow {P P' : Prog} (g : Grown D P P') {names : List String} {slots : Array Nat} (h : NamesAre D κ ι A P names slots) :
    NamesAre D κ ι A P' names slots := fun j hj => (h j hj).le g.old g.new g.le

/-- A condition makes no captures. -/
def NoCaps (P P' : Prog) : Prop := ∀ (v i : Nat), v < P'.vals.size → P'.vals[v]!.key = .cap i → v < P.vals.size ∧ P.vals[v]!.key = .cap i

theorem NoCaps.trans {P Q R : Prog} (h : NoCaps P Q) (h' : NoCaps Q R) : NoCaps P R := fun v i hv hk =>
  let ⟨a, b⟩ := h' v i hv hk; h v i a b

theorem add_caps {P P' : Prog} {v : VInfo} {r : Nat} (hk : ∀ i, v.key ≠ .cap i) (h : P.add v = (r, P')) : NoCaps P P' := by
  unfold Prog.add at h
  split at h
  · cases h; exact fun _ _ a b => ⟨a, b⟩
  · cases h
    intro u i hu hk'
    dsimp only at hu hk'
    by_cases hlt : u < P.vals.size
    · rw [getElem!_push_lt hlt] at hk'; exact ⟨hlt, hk'⟩
    · have : u = P.vals.size := by simp at hu; omega
      subst this; rw [getElem!_push_eq] at hk'; exact absurd hk' (hk i)

theorem op_caps {sets : Array PSet} {P P' : Prog} {o : Op} {r : Nat} (h : P.op sets o = (r, P')) : NoCaps P P' := by
  cases hi : P.ids[Key.op o]? with
  | some i =>
    unfold Prog.op at h
    rw [Std.HashMap.get?_eq_getElem?, hi] at h
    cases h; exact fun _ _ a b => ⟨a, b⟩
  | none =>
    rw [Prog.op_new hi] at h
    have key : ∀ {P1 : Prog}, P1.vals = P.vals → P1.add (P.made sets o) = (r, P') → NoCaps P P' := by
      intro P1 e h
      have := add_caps (fun i hk => by cases hk) h
      unfold NoCaps at this ⊢; rw [e] at this; exact this
    split at h
    · split at h
      · exact key rfl h
      · exact key (P1 := { P with unfit := some "an integer expression may not fit 64 bits" }) rfl h
    · exact key rfl h

theorem num_caps {P P' : Prog} {d : Dec} {free : Bool} {r : Nat} (h : P.num d free = (r, P')) : NoCaps P P' := by
  unfold Prog.num at h
  dsimp only at h
  split at h
  · exact add_caps (fun i hk => by cases hk) h
  · exact fun v i a b => add_caps (P := { P with unfit := some "a number literal that doesn't fit 64 bits" }) (fun i hk => by cases hk) h v i a b

theorem str_caps {P P' : Prog} {id : Nat} {s : String × Nat} {r : Nat} (h : P.str id s = (r, P')) : NoCaps P P' :=
  add_caps (fun i hk => by cases hk) h

theorem nodeValue_caps {psets : Array PSet} {strs : Array (String × Nat)} {P P' : Prog} {slots vals : Array Nat} {free : Bool} {n : RNode} {r : Nat}
    (h : nodeValue psets strs P slots vals free n = (r, P')) : NoCaps P P' := by
  have refl : NoCaps P P := fun _ _ a b => ⟨a, b⟩
  cases n with
  | num d => exact num_caps h
  | str id => exact str_caps h
  | slot _ | name _ | paren _ | call _ _ => cases h; exact refl
  | dflt i d id =>
    simp only [nodeValue] at h
    cases hl : litValue strs P id d with
    | mk dv P1 =>
    rw [hl] at h
    refine NoCaps.trans ?_ (op_caps h)
    cases d with
    | num d => exact num_caps hl
    | str s => exact str_caps hl
  | set a ls s =>
    simp only [nodeValue] at h
    have := op_caps h
    unfold NoCaps at this ⊢; rw [(checkSet_same P vals[a]! psets[s]?).1] at this; exact this
  | _ => exact op_caps h

theorem valueLoop_caps {unit off : Nat} {counted : Bool} : ∀ (m : Nat) {frs : List VFrame} {P P' : Prog} {calls calls' : Calls} {r : Nat}
    {t t' : LoadSt FileSt}, valueLoop unit off counted m frs P calls t = .ok (r, P', calls') t' → NoCaps P P' := by
  intro m
  induction m with
  | zero => intro frs P P' calls calls' r t t' h; unfold valueLoop at h; cases h
  | succ m ih =>
    intro frs P P' calls calls' r t t' h
    cases frs with
    | nil => unfold valueLoop at h; cases h
    | cons fr rest =>
      unfold valueLoop at h
      obtain ⟨_, t1, _, h2⟩ := bind_ok h
      split at h2
      · obtain ⟨d, t2, _, h4⟩ := bind_ok h2
        dsimp only at h4
        generalize RNode.call? _ = c at h4
        cases c with
        | some fa =>
          obtain ⟨_, t3, _, h6⟩ := bind_ok h4
          generalize Std.HashMap.get? calls _ = g at h6
          cases g with
          | some _ => exact ih h6
          | none =>
            dsimp only at h6
            split at h6
            · obtain ⟨_, t4, _, h8⟩ := bind_ok h6; exact ih h8
            · exact ih h6
        | none => exact (nodeValue_caps rfl).trans (ih h4)
      · split at h2
        · obtain ⟨h3, _⟩ := pure_ok h2
          cases h3; exact fun _ _ a b => ⟨a, b⟩
        · exact ih h2

/-- One condition: its value found, what it needs counted. -/
theorem condition_ok {c c' : CSt} {calls calls' : Calls} {body : Array RNode} {free : Array Bool} {slots : Array Nat} {unit off : Nat} {counted : Bool}
    {names : List String} {x : Inl} {v : Nat} {P : Prog} {R : Root} {t t1 t' : LoadSt FileSt} (hA : ∀ lam ρ, A lam ρ → ∀ k, VOk D (lam k))
    (ht : t.data = D) (h : CInv D c) (hC : CallsOk κ may ι A D call str c.P calls) (hb : BodyIs κ may D call str names body free x)
    (hn : NamesAre D κ ι A c.P names slots) (h1 : valueOf c.P calls body free slots unit off counted t = .ok (v, P, calls') t1)
    (h2 : CSt.root { c with P } v t1 = .ok (R, c') t') :
    t'.data = D ∧ CInv D c' ∧ Grown D c.P c'.P ∧ CallsOk κ may ι A D call str c'.P calls' ∧ Den D κ ι A c'.P R.2 x ∧
      (c'.P.unfit = none ↔ c.P.unfit = none ∧ x.Fits κ ι) ∧ CondFacts c'.P c.seen c'.seen R ∧ c'.caps = c.caps ∧
      c'.ops = c.ops + condOps c'.P.vals R ∧ c'.steps = R.1.toList.foldl (addReads c'.P) c.steps ∧
      ∀ L : Key → Prop, (∀ j, j < names.length → Within c.P L slots[j]!) → Within c'.P L R.2 := by
  obtain ⟨nf, slotsK, ks, C, rfl⟩ := hb
  obtain ⟨k1, k2, k3, k4, k5, k6⟩ := valueOf_ok hA ht h.prog hC C hn (fun _ _ => trivial) h1
  have hinv : CInv D { c with P } := by
    refine ⟨k2.new, Nat.le_trans h.size k2.le.1, fun u i hu hk => ?_, fun u hu => Nat.lt_of_lt_of_le (h.seen u hu) k2.le.1⟩
    obtain ⟨a, b⟩ := valueLoop_caps _ h1 u i hu hk
    exact h.caps u i a b
  obtain ⟨l1, l2, l3, l4, l5, l6, l7, l8⟩ := root_ok hinv k4.lt h2
  dsimp only at l3 l4 l6 l7 l8
  subst l2
  rw [l3]
  exact ⟨l1.trans k1, l5, k2, k3, k4, k5, l6, l4, l7, l8, k6⟩

end

/-! ## What a clause means -/

/-- A capture: its tag, the range of an integer one, and its name. -/
abbrev MCap := Nat × Option Iv × String

/-- What is checked after a match, written out: ranges, and the conditions of each use of a named pattern on that use's captures. -/
inductive MCheck where
  | range (tag : Nat) (lo hi : Int)
  | conds (tag : Nat) (caps : List MCap) (conds : List (Inl × Option String))

/-- A condition of a clause, its calls written out. -/
inductive MItem where
  | expr (x : Inl) (floats : List String) (msg : Option String)
  | is (arg : String) (bound : Option Nat) (checks : List MCheck) (caps : List MCap) (msg : Option String)

/-- The captures a condition binds. -/
def MItem.caps : MItem → List MCap
  | .is _ _ _ caps _ => caps
  | .expr _ _ _ => []

def capOf (caps : List MCap) (x : String) : Option MCap := caps.find? fun c => c.2.2 == x
/-- The kinds, intervals and values of the captures of one pattern, by their names. -/
def capKind (caps : List MCap) (x : String) : Kind := match capOf caps x with | some (_, some _, _) => .int | _ => .text
def capIvs (caps : List MCap) (x : String) : Option Iv := (capOf caps x).bind (·.2.1)
def capVals (w : Array Char) (at_ : Array (Option Nat)) (caps : List MCap) (x : String) : V :=
  match capOf caps x with | some (tag, iv, _) => capVal w at_ tag iv.isSome | none => .absent

def mConds (ρ : String → V) (dflt : String) : List (Inl × Option String) → Option String
  | [] => none
  | (x, msg) :: cs => if (x.eval ρ).isTrue then mConds ρ dflt cs else some (msg.getD dflt)

/-- The checks after a match, in post-order (rules.md §9.2). -/
def mChecks (msg : Option String) (w : Array Char) (at_ : Array (Option Nat)) : List MCheck → Option String
  | [] => none
  | .range t lo hi :: chs => if rangeFails lo hi (capVal w at_ t true) then some (msg.getD outOfRange) else mChecks msg w at_ chs
  | .conds t caps cs :: chs =>
    if (at_.getD (2 * t) none).isNone then mChecks msg w at_ chs
    else (mConds (capVals w at_ caps) (msg.getD doesNotHold) cs).or (mChecks msg w at_ chs)

/-- `s is p`: length first, the match, then its checks (rules.md §9.2). -/
def mIs (v : V) (M : Matcher) (bound : Option Nat) (checks : List MCheck) (msg : Option String) : Option String :=
  match v with
  | .text s len =>
    if bound.any (len > ·) then some s!"longer than {bound.getD 0} characters"
    else match (M.run s.toList).1 with
      | none => some (msg.getD noMatch)
      | some at_ => mChecks msg s.toList.toArray at_ checks
  | _ => some (msg.getD noMatch)

/--
**What the conditions of a clause decide** (rules.md §9.1), `ρ` the values of
the names of the clause: in source order, the message of the first that
isn't true, each evaluated by what is written, its calls written out. One
that names a float that is a NaN fails (§6.6).
-/
def mItems (ρ : String → V) : List MItem → List Matcher → Option String
  | [], _ => none
  | .expr x floats msg :: its, ms =>
    if !(floats.any fun n => ρ n == .flt .nan) && (x.eval ρ).isTrue then mItems ρ its ms else some (msg.getD doesNotHold)
  | .is arg bound checks _ msg :: its, ms => (mIs (ρ arg) (ms.headD default) bound checks msg).or (mItems ρ its ms.tail)

/-- `ρ` gives the captures of each match what they took. -/
def MatchEnv (ρ : String → V) : List MItem → List Matcher → Prop
  | [], _ => True
  | .expr _ _ _ :: its, ms => MatchEnv ρ its ms
  | .is arg _ _ caps _ :: its, ms => (∀ s len at_ n, ρ arg = .text s len → (ms.headD default).run s.toList = (some at_, n) →
      ∀ c ∈ caps, ρ c.2.2 = capVal s.toList.toArray at_ c.1 c.2.1.isSome) ∧ MatchEnv ρ its ms.tail

/-- The 64-bit check on every condition, its calls written out (rules.md §6.5). -/
def MCheck.Fits : MCheck → Prop
  | .range _ _ _ => True
  | .conds _ caps cs => ∀ c ∈ cs, c.1.Fits (capKind caps) (capIvs caps)
def MItem.Fits (κ : String → Kind) (ι : String → Option Iv) : MItem → Prop
  | .expr x _ _ => x.Fits κ ι
  | .is _ _ checks _ _ => ∀ c ∈ checks, c.Fits

/-- A check of an expanded pattern is `m`: its conditions, resolved and with their kinds, are those of `m` with their calls written out. -/
inductive CheckIs (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) : PCheck → MCheck → Prop
  | range {t : Nat} {lo hi : Int} : CheckIs D call str (.range t lo hi) (.range t lo hi)
  | conds {t : Nat} {caps : Array (Nat × Option Iv)} {cs : Array PCond} {mcaps : List MCap} {xs : List (Inl × Option String)} {may : String → Bool} :
      mcaps.map (fun c => (c.1, c.2.1)) = caps.toList → (mcaps.map (·.2.2)).Nodup →
      Alike (fun (pc : PCond) x => BodyIs (capKind mcaps) may D call str (mcaps.map (·.2.2)) pc.body pc.free x.1 ∧ x.2 = pc.msg) cs.toList xs →
      CheckIs D call str (.conds t caps cs) (.conds t mcaps xs)

/-! ## Uses compiled -/

section
variable {D : FileSt} {call : Nat → List Inl → Inl} {str : Nat → String}

/-- The captures in the program stand for those written. -/
def CapsMatch (P : Prog) (lam : Key → V) (ρ : String → V) (caps : List (Nat × Bool × Nat)) (mcaps : List MCap) : Prop :=
  Alike (fun c m => c.1 = m.1 ∧ c.2.1 = m.2.1.isSome ∧ (lam P.vals[c.2.2]!.key).plain = ρ m.2.2) caps mcaps

/-- A use's check in the program is `m`: each condition's value is what the condition written out has. -/
def UseIs (D : FileSt) (P : Prog) : UCheck → MCheck → Prop
  | .range t lo hi, .range t' lo' hi' => t = t' ∧ lo = lo' ∧ hi = hi'
  | .conds u, .conds t mcaps xs => u.tag = t ∧ (mcaps.map (·.2.2)).Nodup ∧ u.caps.toList.map (fun c => (c.1, c.2.1)) = mcaps.map (fun m => (m.1, m.2.1.isSome)) ∧
      ∀ lam ρ, (∀ k, VOk D (lam k)) → CapsMatch P lam ρ u.caps.toList mcaps →
        Alike (fun c x => (P.sem D.psets lam)[c.1.2]!.plain = x.1.eval ρ ∧ x.2 = c.2) u.conds.toList xs
  | _, _ => False

theorem Alike.get {α β : Type} {R : α → β → Prop} {as : List α} {bs : List β} (h : Alike R as bs) : as.length = bs.length ∧
    ∀ (i : Nat) a b, as[i]? = some a → bs[i]? = some b → R a b := by
  induction h with
  | nil => exact ⟨rfl, fun i a b h => by simp at h⟩
  | cons h1 _ ih =>
    refine ⟨by simp [ih.1], fun i a b ha hb => ?_⟩
    cases i with
    | zero => simp at ha hb; subst ha hb; exact h1
    | succ i => exact ih.2 i a b (by simpa using ha) (by simpa using hb)

theorem Alike.append {α β : Type} {R : α → β → Prop} {as as' : List α} {bs bs' : List β} (h : Alike R as bs) (h' : Alike R as' bs') :
    Alike R (as ++ as') (bs ++ bs') := by
  induction h with
  | nil => exact h'
  | cons h1 _ ih => exact .cons h1 ih

theorem valueLoop_data {unit off : Nat} {counted : Bool} : ∀ (m : Nat) {frs : List VFrame} {P P' : Prog} {calls calls' : Calls} {r : Nat}
    {t t' : LoadSt FileSt}, valueLoop unit off counted m frs P calls t = .ok (r, P', calls') t' → t'.data = t.data := by
  intro m
  induction m with
  | zero => intro frs P P' calls calls' r t t' h; unfold valueLoop at h; cases h
  | succ m ih =>
    intro frs P P' calls calls' r t t' h
    cases frs with
    | nil => unfold valueLoop at h; cases h
    | cons fr rest =>
      unfold valueLoop at h
      obtain ⟨_, t1, h1, h2⟩ := bind_ok h
      have e1 := tick_ok h1
      split at h2
      · obtain ⟨d, t2, h3, h4⟩ := bind_ok h2
        obtain ⟨rfl, rfl⟩ := get_ok h3
        dsimp only at h4
        generalize RNode.call? _ = c at h4
        cases c with
        | some fa =>
          obtain ⟨_, t3, h5, h6⟩ := bind_ok h4
          have e2 := (tick_ok h5).trans e1
          generalize Std.HashMap.get? calls _ = g at h6
          cases g with
          | some _ => exact (ih h6).trans e2
          | none =>
            dsimp only at h6
            split at h6
            · obtain ⟨_, t4, h7, h8⟩ := bind_ok h6; exact (ih h8).trans ((charge_data h7).trans e2)
            · exact (ih h6).trans e2
        | none => exact (ih h4).trans e1
      · split at h2
        · obtain ⟨_, rfl⟩ := pure_ok h2; exact e1
        · exact (ih h2).trans e1

/-- What compiling some of a clause's conditions leaves of the state. -/
structure StepOk (D : FileSt) (c c' : CSt) (rs : List Root) : Prop where
  inv : CInv D c'
  grown : Grown D c.P c'.P
  caps : c.caps ≤ c'.caps
  steps : ∀ P', c'.P.Le P' → c'.steps = (foundIn rs).foldl (addReads P') c.steps

/-- The operations found are values of the program. -/
def FoundLt (P : Prog) (rs : List Root) : Prop := ∀ v ∈ foundIn rs, v < P.vals.size

theorem useConds_ok {slots : Array Nat} {unit off : Nat} {κ : String → Kind} {may : String → Bool} {ι : String → Option Iv} {A : (Key → V) → (String → V) → Prop}
    {names : List String} (hA : ∀ lam ρ, A lam ρ → ∀ k, VOk D (lam k)) : ∀ {pcs : List PCond} {xs : List (Inl × Option String)} {c c' : CSt} {calls : Calls}
    {roots roots' : Array (Root × Option String)} {t t' : LoadSt FileSt}, t.data = D → CInv D c → CallsOk κ may ι A D call str c.P calls →
    Alike (fun (pc : PCond) x => BodyIs κ may D call str names pc.body pc.free x.1 ∧ x.2 = pc.msg) pcs xs → NamesAre D κ ι A c.P names slots →
    useConds slots unit off pcs c calls roots t = .ok (roots', c') t' →
    t'.data = D ∧ ∃ new, roots'.toList = roots.toList ++ new ∧ StepOk D c c' (new.map (·.1)) ∧ FoundLt c'.P (new.map (·.1)) ∧ c'.caps = c.caps ∧
      (∀ P', c'.P.Le P' → c'.ops = c.ops + (new.map fun r => condOps P'.vals r.1).sum) ∧ (c'.P.unfit = none ↔ c.P.unfit = none ∧ ∀ x ∈ xs, x.1.Fits κ ι) ∧
      (∀ L : Key → Prop, (∀ j, j < names.length → Within c.P L slots[j]!) → ∀ P', ProgOk D P' → c'.P.Le P' → CondsFacts P' L c.seen new c'.seen) ∧
      ∀ P', ProgOk D P' → c'.P.Le P' → Alike (fun (r : Root × Option String) x => Den D κ ι A P' r.1.2 x.1 ∧ x.2 = r.2) new xs := by
  intro pcs
  induction pcs with
  | nil =>
    intro xs c c' calls roots roots' t t' ht h hC hx hn hr
    cases hx
    obtain ⟨h1, rfl⟩ := pure_ok hr
    cases h1
    exact ⟨ht, [], by simp, ⟨h, .refl h.prog, Nat.le_refl _, fun _ _ => rfl⟩, by simp [FoundLt, foundIn], rfl, by simp, by simp, fun _ _ _ _ _ => rfl,
      fun _ _ _ => .nil⟩
  | cons pc pcs ih =>
    intro xs c c' calls roots roots' t t' ht h hC hx hn hr
    cases hx with
    | @cons _ x _ xs h1 hx =>
    unfold useConds at hr
    obtain ⟨⟨r, P, calls1⟩, t1, h2, h3⟩ := bind_ok hr
    obtain ⟨⟨R, c1⟩, t2, h4, h5⟩ := bind_ok h3
    obtain ⟨k0, k1, k2, k3, k4, k5, k6, k7, k8, k9, k10⟩ := condition_ok (κ := κ) (may := may) (ι := ι) (A := A) hA ht h hC h1.1 hn h2 h4
    obtain ⟨l0, new, l1, l2, l3, l4, l5, l6, l7, l8⟩ := ih k0 k1 k3 hx (hn.grow k2) h5
    refine ⟨l0, (R, pc.msg) :: new, by rw [l1]; simp, ⟨l2.inv, k2.trans l2.grown, by rw [← k7]; exact l2.caps, fun P' hP' => ?_⟩, ?_, l4.trans k7, ?_, ?_, ?_, ?_⟩
    · have hlt : ∀ v ∈ R.1.toList, v < c1.P.vals.size := fun v hv => by
        obtain ⟨o, ho⟩ := k6.ops v (Array.mem_toList_iff.mp hv); exact ho.1
      rw [l2.steps P' hP', k9]
      simp only [foundIn, List.map_cons, List.flatMap_cons, List.foldl_append]
      rw [addReads_grow k1.prog (l2.grown.le.trans hP') _ _ hlt]
    · intro v hv
      simp only [foundIn, List.map_cons, List.flatMap_cons, List.mem_append] at hv
      rcases hv with hv | hv
      · obtain ⟨o, ho⟩ := k6.ops v (Array.mem_toList_iff.mp hv); exact Nat.lt_of_lt_of_le ho.1 l2.grown.le.1
      · exact l3 v hv
    · intro P' hP'
      rw [l5 P' hP', k8, List.map_cons, List.sum_cons, condOps_grow (l2.grown.le.trans hP') fun v hv => ?_]
      · dsimp only; omega
      · obtain ⟨o, ho⟩ := k6.ops v (Array.mem_toList_iff.mp hv); exact ho.1
    · rw [l6, k5]; simp only [List.forall_mem_cons]; constructor
      · rintro ⟨⟨a, b⟩, c⟩; exact ⟨a, b, c⟩
      · rintro ⟨a, b, c⟩; exact ⟨⟨a, b⟩, c⟩
    · intro L hL P' hP' hle
      have hle1 := l2.grown.le.trans hle
      exact ⟨(k10 L hL).le hle1, c1.seen, k6.grow k1.prog hle1, l7 L (fun j hj => (hL j hj).le k2.le) P' hP' hle⟩
    · intro P' hP' hle
      exact .cons ⟨k4.le k1.prog hP' (l2.grown.le.trans hle), h1.2⟩ (l8 P' hP' hle)

/-- A name among distinct ones is its own capture. -/
theorem capOf_get : ∀ {caps : List MCap}, (caps.map (·.2.2)).Nodup → ∀ (j : Nat) m, caps[j]? = some m → capOf caps m.2.2 = some m := by
  intro caps
  induction caps with
  | nil => intro _ j m h; simp at h
  | cons c caps ih =>
    intro hn j m h
    rw [List.map_cons, List.nodup_cons] at hn
    unfold capOf
    rw [List.find?_cons]
    cases j with
    | zero => simp only [List.getElem?_cons_zero, Option.some.injEq] at h; subst h; simp
    | succ j =>
      simp only [List.getElem?_cons_succ] at h
      have : c.2.2 ≠ m.2.2 := fun he => hn.1 (he ▸ List.mem_map.mpr ⟨m, List.mem_of_getElem? h, rfl⟩)
      have : (c.2.2 == m.2.2) = false := by simpa using this
      rw [this]
      exact ih hn.2 j m h

/-- Captures from the `lo`-th on, as they come. -/
def CapsFrom (P : Prog) (lo hi : Nat) (caps : Array (Nat × Bool × Nat)) : Prop :=
  ∀ c ∈ caps, c.2.2 < P.vals.size ∧ ∃ i, P.vals[c.2.2]!.key = .cap i ∧ lo ≤ i ∧ i < hi

theorem CapsFrom.grow {P P' : Prog} (h : P.Le P') {lo hi : Nat} {caps : Array (Nat × Bool × Nat)} (hc : CapsFrom P lo hi caps) :
    CapsFrom P' lo hi caps := fun c hm => by
  obtain ⟨h1, h2⟩ := hc c hm
  exact ⟨Nat.lt_of_lt_of_le h1 h.1, by rw [h.get h1]; exact h2⟩

/-- What was there before the captures rests on none of them. -/
theorem fresh_const {c : CSt} {P' : Prog} (h : CInv D c) (hle : c.P.Le P') {hi : Nat} {caps : Array (Nat × Bool × Nat)}
    (hc : CapsFrom P' c.caps hi caps) {v : Nat} (hv : v < c.P.vals.size) (hw : Within P' (capKeys P' caps) v) : (P'.const v).isSome = true := by
  have key : ∀ {u}, Within c.P (capKeys P' caps) u → Within c.P (fun _ => False) u := by
    intro u hu
    induction hu with
    | arg a b d => obtain ⟨x, hx, e⟩ := d; obtain ⟨_, i, h1, _⟩ := hc x hx; rw [h1] at e; cases e
    | cap a b d =>
      obtain ⟨x, hx, e⟩ := d
      obtain ⟨_, i, h1, h2, _⟩ := hc x hx
      rw [h1] at e; cases e
      have := h.caps _ _ a b; omega
    | num a b => exact .num a b
    | str a b => exact .str a b
    | op a b _ ih => exact .op a b ih
  have := const_of_within h.prog (key (hw.back h.prog hle hv))
  rw [Prog.const, hle.get hv]; exact this

theorem addCaps_names {origin : Option Nat} {mcaps : List MCap} {c c' : CSt} {vs : Array Nat} {A : (Key → V) → (String → V) → Prop} {ι : String → Option Iv}
    {κ : String → Kind} (h : CInv D c) (hc : c.addCaps origin (mcaps.map (·.2.1)) #[] = (vs, c')) (hι : ∀ m ∈ mcaps, ι m.2.2 = m.2.1)
    (hκ : ∀ m ∈ mcaps, κ m.2.2 = .int ∨ κ m.2.2 = .bool → m.2.1.isSome = true)
    (hA : ∀ lam ρ, A lam ρ → ∀ (j : Nat) m, mcaps[j]? = some m → (lam (.cap (c.caps + j))).plain = ρ m.2.2) :
    vs.size = mcaps.length ∧ NamesAre D κ ι A c'.P (mcaps.map (·.2.2)) vs ∧
      (∀ (j : Nat) m, mcaps[j]? = some m → vs[j]! < c'.P.vals.size ∧ c'.P.vals[vs[j]!]!.key = .cap (c.caps + j)) ∧
      ∀ (j : Nat) m, mcaps[j]? = some m → c'.P.vals[vs[j]!]!.origin = if m.2.1.isSome then none else origin := by
  obtain ⟨g1, g2, _, _, _, _, g7, new, g8, g9, g10⟩ := addCaps_ok _ h hc
  have hnew : vs.toList = new := by simpa using g8
  have hget : ∀ (j : Nat) m, mcaps[j]? = some m → ∃ w, c'.P.vals[vs[j]!]? = some w ∧ w.key = .cap (c.caps + j) ∧ w.iv = m.2.1 ∧
      w.origin = if m.2.1.isSome then none else origin := by
    intro j m hj
    obtain ⟨v, w, h1, _, h3, h4, h5, h6⟩ := g10 j m.2.1 (by rw [List.getElem?_map, hj]; rfl)
    have : vs[j]! = v := by rw [← hnew] at h1; exact getElem!_of_getElem? (by simpa using h1)
    exact ⟨w, by rw [this]; exact h3, h4, h5, h6⟩
  refine ⟨by rw [← Array.length_toList, hnew, g9, List.length_map], fun j hj => ?_, fun j m hj => ?_, fun j m hj => ?_⟩
  · rw [List.length_map] at hj
    obtain ⟨w, h1, h2, h3, h4⟩ := hget j mcaps[j] (List.getElem?_eq_getElem hj)
    have e : (mcaps.map (·.2.2))[j]! = mcaps[j].2.2 := by simp [hj]
    have hw := getElem!_of_getElem? h1
    have hlt := lt_of_getElem? h1
    refine ⟨hlt, fun hk => by rw [hw, h4, ite_eq_left (hκ _ (List.getElem_mem hj) (by rw [e] at hk; exact hk))], by rw [Prog.iv, hw, h3, e]; exact (hι _ (List.getElem_mem hj)).symm, by rw [Prog.lit, hw, h2]; rfl, fun lam ρ ha => ?_⟩
    rw [g1.prog.sem_node lam hlt, hw, VInfo.at, h2, e]
    exact hA lam ρ ha j _ (List.getElem?_eq_getElem hj)
  · obtain ⟨w, h1, h2, _⟩ := hget j m hj
    exact ⟨lt_of_getElem? h1, by rw [getElem!_of_getElem? h1]; exact h2⟩
  · obtain ⟨w, h1, _, _, h4⟩ := hget j m hj
    rw [getElem!_of_getElem? h1]; exact h4

def usedRoots : UCheck → List Root
  | .range _ _ _ => []
  | .conds u => u.conds.toList.map (·.1)
def usedOps (vals : Array VInfo) (chs : List UCheck) : Nat := ((chs.flatMap usedRoots).map (condOps vals)).sum

/-- The numbers of the captures of uses, in order. -/
def capNo (P : Prog) (c : Nat × Bool × Nat) : Nat := match P.vals[c.2.2]!.key with | .cap i => i | _ => 0
def useNos (P : Prog) (chs : List UCheck) : List Nat := chs.flatMap fun | .range _ _ _ => [] | .conds u => u.caps.toList.map (capNo P)

/-- The captures of a use are texts of the argument that is matched, or integers. -/
def CapsOrg (P : Prog) (origin : Option Nat) (caps : Array (Nat × Bool × Nat)) : Prop :=
  ∀ c ∈ caps, c.2.2 < P.vals.size ∧ (∃ i, P.vals[c.2.2]!.key = .cap i) ∧ P.vals[c.2.2]!.origin = if c.2.1 then none else origin

theorem CapsOrg.grow {P P' : Prog} (h : P.Le P') {origin : Option Nat} {caps : Array (Nat × Bool × Nat)} (hc : CapsOrg P origin caps) :
    CapsOrg P' origin caps := fun c hm => by
  obtain ⟨h1, h2⟩ := hc c hm
  exact ⟨Nat.lt_of_lt_of_le h1 h.1, by rw [h.get h1]; exact h2⟩

theorem useChecks_ok {origin : Option Nat} {unit off : Nat} : ∀ {chs : List PCheck} {ms : List MCheck} {c c' : CSt} {out out' : Array UCheck}
    {t t' : LoadSt FileSt}, t.data = D → CInv D c → Alike (CheckIs D call str) chs ms → useChecks origin unit off chs c out t = .ok (out', c') t' →
    t'.data = D ∧ ∃ new, out'.toList = out.toList ++ new ∧ StepOk D c c' (new.flatMap usedRoots) ∧ FoundLt c'.P (new.flatMap usedRoots) ∧
      (∀ P', c'.P.Le P' → c'.ops = c.ops + usedOps P'.vals new) ∧ (c'.P.unfit = none ↔ c.P.unfit = none ∧ ∀ m ∈ ms, m.Fits) ∧
      (∀ Lf : Key → Prop, (∀ i, c.caps ≤ i → i < c'.caps → ¬ Lf (.cap i)) → ∀ P', ProgOk D P' → c'.P.Le P' → ChecksFacts P' Lf c.seen new c'.seen) ∧
      (∀ u, UCheck.conds u ∈ new → CapsFrom c'.P c.caps c'.caps u.caps ∧ CapsOrg c'.P origin u.caps) ∧
      (∀ P', c'.P.Le P' → useNos P' new = List.range' c.caps (c'.caps - c.caps)) ∧
      ∀ P', ProgOk D P' → c'.P.Le P' → Alike (UseIs D P') new ms := by
  intro chs
  induction chs with
  | nil =>
    intro ms c c' out out' t t' ht h hm hr
    cases hm
    obtain ⟨h1, rfl⟩ := pure_ok hr
    cases h1
    exact ⟨ht, [], by simp, ⟨h, .refl h.prog, Nat.le_refl _, fun _ _ => rfl⟩, by simp [FoundLt, foundIn], by simp [usedOps], by simp, fun _ _ _ _ _ => rfl,
      by simp, by simp [useNos], fun _ _ _ => .nil⟩
  | cons ch chs ih =>
    intro ms c c' out out' t t' ht h hm hr
    cases hm with
    | @cons _ m _ ms h1 hm =>
    cases h1 with
    | @range tg lo hi =>
      unfold useChecks at hr
      obtain ⟨_, t1, h2, h3⟩ := bind_ok hr
      obtain ⟨k0, new, k1, k2, k3, k4, k5, k6, k7, k9, k8⟩ := ih ((tick_ok h2).trans ht) h hm h3
      refine ⟨k0, .range tg lo hi :: new, by rw [k1]; simp, k2, k3, k4, ?_, k6, fun u hu => k7 u (by simpa using hu), fun P' hle => by simpa [useNos] using k9 P' hle, fun P' hP' hle => .cons ⟨rfl, rfl, rfl⟩ (k8 P' hP' hle)⟩
      rw [k5]; simp [MCheck.Fits]
    | @conds tg caps cs mcaps xs may e1 e2 e3 =>
      unfold useChecks at hr
      obtain ⟨_, t1, h2, h3⟩ := bind_ok hr
      have ht1 := (tick_ok h2).trans ht
      cases ha : c.addCaps origin (caps.toList.map (·.2)) #[] with
      | mk vs c1 =>
      rw [ha] at h3
      dsimp only at h3
      obtain ⟨⟨roots, c2⟩, t2, h4, h5⟩ := bind_ok h3
      have eivs : caps.toList.map (·.2) = mcaps.map (·.2.1) := by rw [← e1, List.map_map]; rfl
      rw [eivs] at ha
      have hsize : caps.size = mcaps.length := by rw [← Array.length_toList, ← e1, List.length_map]
      obtain ⟨a1, a2, a3, a4, a5, a6, a7, _⟩ := addCaps_ok _ h ha
      rw [List.length_map] at a7
      -- What the names of the pattern stand for.
      let A : (Key → V) → (String → V) → Prop := fun lam ρ => (∀ k, VOk D (lam k)) ∧ ∀ (j : Nat) m, mcaps[j]? = some m → (lam (.cap (c.caps + j))).plain = ρ m.2.2
      have hι : ∀ m ∈ mcaps, capIvs mcaps m.2.2 = m.2.1 := by
        intro m hm'
        obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hm'
        rw [capIvs, capOf_get e2 j m hj]; rfl
      have hκ : ∀ m ∈ mcaps, capKind mcaps m.2.2 = .int ∨ capKind mcaps m.2.2 = .bool → m.2.1.isSome = true := by
        intro m hm' hk
        obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hm'
        obtain ⟨a, iv, n⟩ := m
        rw [capKind, capOf_get e2 j _ hj] at hk
        cases iv with
        | some _ => rfl
        | none => simp at hk
      obtain ⟨b1, b2, b3, b4⟩ := addCaps_names (A := A) (ι := capIvs mcaps) (κ := capKind mcaps) h ha hι hκ (fun lam ρ h => h.2)
      obtain ⟨k0, new1, k1, k2, k3, k4, k5, k6, k7, k8⟩ := useConds_ok (κ := capKind mcaps) (may := may) (ι := capIvs mcaps) (A := A)
        (fun lam ρ h => h.1) ht1 a1 (fun f args r hr => by simp at hr) e3 b2 h4
      obtain ⟨l0, new, l1, l2, l3, l4, l5, l6, l7, l9, l8⟩ := ih k0 k2.inv hm h5
      -- The captures of this use.
      obtain ⟨own, hown⟩ : ∃ own, own = (caps.zip vs).map fun ((tag, iv), v) => (tag, iv.isSome, v) := ⟨_, rfl⟩
      have hownl : ∀ (j : Nat) c', own[j]? = some c' → ∃ m, mcaps[j]? = some m ∧ c' = (m.1, m.2.1.isSome, vs[j]!) := by
        intro j c' hj
        subst hown
        obtain ⟨hlt, he⟩ := Array.getElem?_eq_some_iff.mp hj
        have h1 : j < caps.size ∧ j < vs.size := by simp at hlt; omega
        have h2 : (mcaps.map fun c => (c.1, c.2.1))[j]? = caps.toList[j]? := by rw [e1]
        rw [List.getElem?_map, List.getElem?_eq_getElem (show j < mcaps.length by omega), List.getElem?_eq_getElem (show j < caps.toList.length by simpa using h1.1)] at h2
        simp only [Option.map_some, Option.some.injEq, Array.getElem_toList] at h2
        refine ⟨mcaps[j]'(by omega), List.getElem?_eq_getElem _, ?_⟩
        rw [← he]
        simp [← h2, h1.2]
      have hownlen : own.toList.length = mcaps.length := by rw [hown]; simp [hsize, b1]
      have hfrom : CapsFrom c1.P c.caps c1.caps own := by
        intro x hx
        obtain ⟨j, hj⟩ := Array.mem_iff_getElem?.mp hx
        obtain ⟨m, h1, rfl⟩ := hownl j x hj
        obtain ⟨h2, h3⟩ := b3 j m h1
        have := (List.getElem?_eq_some_iff.mp h1).1
        exact ⟨h2, _, h3, by omega, by omega⟩
      have hg12 := k2.grown.trans l2.grown
      have heq : (UCheck.conds { tag := tg, caps := own, conds := roots } :: new).flatMap usedRoots = new1.map (·.1) ++ new.flatMap usedRoots := by
        simp only [List.flatMap_cons, usedRoots]; rw [show roots.toList = new1 by simpa using k1]
      have hroots : roots.toList = new1 := by simpa using k1
      refine ⟨l0, .conds { tag := tg, caps := own, conds := roots } :: new, by rw [l1, hown]; simp, ⟨l2.inv, a2.trans hg12, ?_, fun P' hP' => ?_⟩, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
      · have := l2.caps; omega
      · rw [heq, l2.steps P' hP', k2.steps P' (l2.grown.le.trans hP'), a6]
        simp only [foundIn, List.flatMap_append, List.foldl_append]
      · rw [heq]
        intro v hv
        simp only [foundIn, List.flatMap_append, List.mem_append] at hv
        rcases hv with hv | hv
        · exact Nat.lt_of_lt_of_le (k3 v hv) l2.grown.le.1
        · exact l3 v hv
      · intro P' hP'
        rw [usedOps, heq, l4 P' hP', k5 P' (l2.grown.le.trans hP'), a5]
        simp only [usedOps, List.map_append, List.sum_append, List.map_map]
        have : (new1.map (condOps P'.vals ∘ (·.1))) = new1.map fun r => condOps P'.vals r.1 := rfl
        rw [this]; omega
      · rw [l5, k6, a3]; simp only [List.forall_mem_cons, MCheck.Fits]
        constructor
        · rintro ⟨⟨a, b⟩, c⟩; exact ⟨a, b, c⟩
        · rintro ⟨a, b, c⟩; exact ⟨⟨a, b⟩, c⟩
      · intro Lf hLf P' hP' hle
        have hle1 := hg12.le.trans hle
        have hf' := hfrom.grow hle1
        have hlc := l2.caps
        refine ⟨fun x hx => ?_, fun k hk hck => ?_, fun v hv hw => ?_, c2.seen, ?_, l6 Lf (fun i h1 h2 => hLf i (by omega) h2) P' hP' hle⟩
        · obtain ⟨h1, i, h2, _⟩ := hf' x hx; exact ⟨h1, i, h2⟩
        · obtain ⟨x, hx, rfl⟩ := hck
          obtain ⟨_, i, h2, h3, h4⟩ := hf' x hx
          rw [h2] at hk
          exact hLf i h3 (by omega) hk
        · exact fresh_const h (a2.le.trans hle1) hf' (h.seen v hv) hw
        · rw [hroots, ← a4]
          have hkeys : ∀ k, capKeys P' own k ↔ capKeys c1.P own k := by
            intro k
            refine exists_congr fun x => and_congr_right fun hx => ?_
            rw [hle1.get (hfrom x hx).1]
          have := k7 (capKeys P' own) (fun j hj => ?_) P' hP' (l2.grown.le.trans hle)
          · exact this
          · rw [List.length_map] at hj
            obtain ⟨h1, h2⟩ := b3 j _ (List.getElem?_eq_getElem hj)
            refine .cap h1 h2 ((hkeys _).mpr ?_)
            have hj' : j < own.toList.length := by rw [hownlen]; exact hj
            obtain ⟨m, h3, h4⟩ := hownl j own[j] (by simp)
            exact ⟨own[j], Array.getElem_mem _, by rw [h4]; exact h2.symm⟩
      · intro u hu
        rcases List.mem_cons.mp hu with hu | hu
        · cases hu
          refine ⟨fun x hx => ?_, CapsOrg.grow hg12.le fun x hx => ?_⟩
          · obtain ⟨h1, i, h2, h3, h4⟩ := hfrom.grow hg12.le x hx
            exact ⟨h1, i, h2, h3, by have := l2.caps; omega⟩
          · obtain ⟨j, hj⟩ := Array.mem_iff_getElem?.mp hx
            obtain ⟨m, h1, rfl⟩ := hownl j x hj
            exact ⟨(b3 j m h1).1, ⟨_, (b3 j m h1).2⟩, b4 j m h1⟩
        · refine ⟨?_, (l7 u hu).2⟩
          intro x hx
          obtain ⟨h1, i, h2, h3, h4⟩ := (l7 u hu).1 x hx
          exact ⟨h1, i, h2, by omega, h4⟩
      · intro P' hle
        have hle1 := hg12.le.trans hle
        have e : own.toList.map (capNo P') = List.range' c.caps mcaps.length := by
          refine List.ext_getElem (by rw [List.length_map, hownlen, List.length_range']) fun j hj1 hj2 => ?_
          rw [List.length_map] at hj1
          obtain ⟨m, h3, h4⟩ := hownl j own[j] (by simp)
          obtain ⟨h6, h7⟩ := b3 j m h3
          have h8 : own[j].2.2 = vs[j]! := by rw [h4]
          simp only [List.getElem_map, Array.getElem_toList, List.getElem_range', capNo, h8, hle1.get h6, h7]
          omega
        have hlc := l2.caps
        rw [useNos, List.flatMap_cons]
        dsimp only
        rw [e]
        have := l9 P' hle
        rw [useNos] at this
        rw [this, show c2.caps = c.caps + mcaps.length by omega, List.range'_append_1]
        congr 1; omega
      · intro P' hP' hle
        have hle1 := hg12.le.trans hle
        refine .cons ⟨rfl, e2, ?_, fun lam ρ hl hcm => ?_⟩ (l8 P' hP' hle)
        · refine List.ext_getElem? fun j => ?_
          rw [List.getElem?_map, List.getElem?_map]
          cases hj : own.toList[j]? with
          | none =>
            rw [List.getElem?_eq_none_iff] at hj
            rw [List.getElem?_eq_none (by omega)]; rfl
          | some x =>
            obtain ⟨m, h1, rfl⟩ := hownl j x (by simpa using hj)
            rw [h1]; rfl
        · rw [hroots]
          have hA' : A lam ρ := by
            refine ⟨hl, fun j m hj => ?_⟩
            obtain ⟨h1, h2⟩ := hcm.get
            have hjl := (List.getElem?_eq_some_iff.mp hj).1
            obtain ⟨x, hx⟩ : ∃ x, own.toList[j]? = some x := ⟨_, List.getElem?_eq_getElem (by omega)⟩
            obtain ⟨m', h3, h4⟩ := hownl j x (by simpa using hx)
            rw [hj] at h3; cases h3
            have h5 := (h2 j x m hx hj).2.2
            obtain ⟨h6, h7⟩ := b3 j m hj
            rw [h4] at h5
            rw [hle1.get h6, h7] at h5
            exact h5
          exact (k8 P' hP' (l2.grown.le.trans hle)).imp fun r x h => ⟨h.1.val lam ρ hA', h.2⟩

end

end Haus.Compiled
