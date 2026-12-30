import Haus.Compiled.Proofs.Binding

/-!
# The rules of a file mean what is written (rules.md §6, §7.2, §8, §9)

`loadRules_means`: for every type with a rule in a file whose rules load,
each clause that runs decides what its conditions say as they are written,
their calls written out, on the values of the names its binder binds.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

section
variable {D : FileSt} {call : Nat → List Inl → Inl} {str : Nat → String}

/-! ## A clause -/

/-- Names that are distinct have kinds. -/
theorem kinds_exist (l : List (String × Kind × Bool)) (h : (l.map (·.1)).Nodup) : ∃ (κ : String → Kind) (may : String → Bool), ∀ x ∈ l, κ x.1 = x.2.1 ∧ may x.1 = x.2.2 := by
  refine ⟨fun n => ((l.find? fun y => y.1 == n).map (·.2.1)).getD .int, fun n => ((l.find? fun y => y.1 == n).map (·.2.2)).getD false, fun x hx => ?_⟩
  have : l.find? (fun y => y.1 == x.1) = some x := by
    induction l with
    | nil => cases hx
    | cons y l ih =>
      rw [List.map_cons, List.nodup_cons] at h
      rw [List.find?_cons]
      rcases List.mem_cons.mp hx with rfl | hx
      · simp
      · have : y.1 ≠ x.1 := fun he => h.1 (he ▸ List.mem_map.mpr ⟨_, hx, rfl⟩)
        rw [beq_eq_false_iff_ne.mpr this]; exact ih h.2 hx
  dsimp only
  rw [this]; exact ⟨rfl, rfl⟩

theorem ItemsWritten.move {D' : FileSt} {call' : Nat → List Inl → Inl} {str' : Nat → String} {κ : String → Kind} {may : String → Bool} {callN : String → List Inl → Inl} {nA : Nat}
    (hl : FileLe D D') (hD : FileOk D') (S : Sem D' call' str') (h1 : ∀ f, f < D.fns.size → call' f = call f) (h2 : ∀ i, (∃ x, D.strs[i]? = some x) → str' i = str i) :
    ∀ {its : List KItem} {L : List String} {cds : List Cond}, ItemsWritten κ may D call str callN nA L cds its → ItemsWritten κ may D' call' str' callN nA L cds its := by
  intro its
  induction its with
  | nil => intro L cds h; cases cds with | nil => trivial | cons _ _ => exact h.elim
  | cons it its ih =>
    intro L cds h
    cases cds with
    | nil => cases it <;> exact h.elim
    | cons cd cds =>
      cases it with
      | expr _ _ _ _ _ _ => obtain ⟨⟨e, g1, g2⟩, g3, g4, g5⟩ := h; exact ⟨⟨e, g1, g2.move hl hD S h1 h2⟩, g3, g4, ih g5⟩
      | is _ _ _ _ _ _ _ => obtain ⟨g1, g2, g3, g4⟩ := h; exact ⟨g1, g2, g3, ih g4⟩

theorem bindArgs_ok {unit off : Nat} : ∀ {bs : List Bound} {k k' : Names} {L : List String} {fl fl' : Std.HashMap String Nat} {t t' : LoadSt FileSt}, NamesOk k L →
    (∀ x ∈ L, k.taken.contains x = true) → (∀ (x : String) a, fl[x]? = some a → a < L.length) → bindArgs unit off bs k fl t = .ok (k', fl') t' →
    t'.data = t.data ∧ NamesOk k' (L ++ bs.map (·.name)) ∧ (∀ x ∈ L ++ bs.map (·.name), k'.taken.contains x = true) ∧
      (∀ (x : String) a, fl'[x]? = some a → a < L.length + bs.length) ∧
      ∀ {κ : String → Kind} {may : String → Bool}, KindsAre κ may k.slots L → (∀ b ∈ bs, κ b.name = b.kind ∧ may b.name = false) → KindsAre κ may k'.slots (L ++ bs.map (·.name)) := by
  intro bs
  induction bs with
  | nil => intro k k' L fl fl' t t' hk ht hf h; obtain ⟨h1, rfl⟩ := pure_ok h; cases h1; exact ⟨rfl, by simpa using hk, by simpa using ht, by simpa using hf, fun h _ => by simpa using h⟩
  | cons b bs ih =>
    intro k k' L fl fl' t t' hk ht hf h
    unfold bindArgs at h
    obtain ⟨hc, h2⟩ := guard_ok h
    have hb : b.name ∉ L := by
      intro hm
      obtain ⟨i, hi⟩ := List.mem_iff_getElem?.mp hm
      have := (hk.get b.name i).mpr hi
      rw [Std.HashMap.contains_eq_isSome_getElem?, this] at hc; exact hc rfl
    have h1 := hk.bind hb { name := b.name, kind := b.kind }
    obtain ⟨g1, g2, g3, g4, g5⟩ := ih (L := L ++ [b.name]) (k := { k.bind b.name { name := b.name, kind := b.kind } with taken := k.taken.insert b.name })
      ⟨h1.size, h1.nodup, h1.get⟩ (fun x hx => by
        rcases List.mem_append.mp hx with hx | hx
        · simp [ht x hx]
        · rw [List.mem_singleton] at hx; simp [hx]) (fun x a hx => by
        rw [List.length_append]
        split at hx
        · rw [Std.HashMap.getElem?_insert] at hx
          split at hx
          · cases hx; rw [hk.size]; simp
          · have := hf x a hx; simp; omega
        · have := hf x a hx; simp; omega) h2
    rw [List.append_assoc] at g2 g3 g5
    refine ⟨g1, g2, g3, fun x a hx => by have := g4 x a hx; simp at this ⊢; omega, fun {κ may} hκ hbs => g5 (hκ.bind hk ?_) fun b' hb' => hbs b' (List.mem_cons_of_mem _ hb')⟩
    obtain ⟨e1, e2⟩ := hbs b List.mem_cons_self
    exact ⟨e1, by rw [e2]; rfl⟩

/-- A name that isn't among these. -/
theorem fresh_name (l : List String) : ∃ n : String, n ∉ l := by
  refine ⟨String.ofList (List.replicate ((l.map String.length).sum + 1) 'a'), fun h => ?_⟩
  have : ∀ (l : List String) s, s ∈ l → s.length ≤ (l.map String.length).sum := by
    intro l
    induction l with
    | nil => intro s h; cases h
    | cons x l ih =>
      intro s h
      rw [List.map_cons, List.sum_cons]
      rcases List.mem_cons.mp h with rfl | h
      · omega
      · have := ih s h; omega
  have := this l _ h
  simp at this
  omega

/-- The conditions of a clause as they are written: those of a case clause; of a tag clause, that the tag matches its pattern. -/
def ClauseWritten (callN : String → List Inl → Inl) (names : List String) (bs : Array Bound) : Clause → List MItem → Prop
  | .case _ conds _, ms => names = bs.toList.map (·.name) ∧ WrittenAs callN conds.toList ms
  | .tag _ msg _, ms => ∃ n checks caps, names = [n] ∧ ms = [.is n none checks caps msg]

/-- What scope and kinds know of a clause. -/
def KcOk (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) (callN : String → List Inl → Inl) (kc : KClause) : Prop :=
  ∃ (names : List String) (κ : String → Kind) (may : String → Bool), (kc.clause.args kc.binds).length = names.length ∧ (clauseNames names kc.items.toList).Nodup ∧
    (∀ (j : Nat) b, (kc.clause.args kc.binds)[j]? = some b → κ names[j]! = b.kind) ∧
    (∀ it ∈ kc.items.toList, ∀ c ∈ it.caps, κ c.name = (capSlot c).kind) ∧
    match kc.clause with
    | .case _ conds _ => names = kc.binds.toList.map (·.name) ∧ ItemsWritten κ may D call str callN names.length names conds.toList kc.items.toList
    | .tag p msg _ => ∃ n f caps off, names = [n] ∧ kc.items = #[.is 0 p f caps none msg off]

theorem KcOk.move {D' : FileSt} {call' : Nat → List Inl → Inl} {str' : Nat → String} {callN : String → List Inl → Inl}
    (hl : FileLe D D') (hD : FileOk D') (S : Sem D' call' str') (h1 : ∀ f, f < D.fns.size → call' f = call f) (h2 : ∀ i, (∃ x, D.strs[i]? = some x) → str' i = str i)
    {kc : KClause} (h : KcOk D call str callN kc) : KcOk D' call' str' callN kc := by
  obtain ⟨names, κ, may, g1, g2, k1, k2, g3⟩ := h
  refine ⟨names, κ, may, g1, g2, k1, k2, ?_⟩
  cases hc : kc.clause with
  | case b conds off => rw [hc] at g3; exact ⟨g3.1, g3.2.move hl hD S h1 h2⟩
  | tag p msg off => rw [hc] at g3; exact g3

theorem kindClause_means {env : Env} {callN : String → List Inl → Inl} {c : Clause} {bs : Array Bound} {items : Array KItem} {t t' : LoadSt FileSt}
    (hM : Means t.data call callN env.fns) (h : kindClause env c bs t = .ok items t') :
    Means t'.data call callN env.fns ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧
      KcOk t'.data call (strOf t'.data) callN { clause := c, binds := bs, items } := by
  cases c with
  | tag p msg off =>
    simp only [kindClause] at h
    obtain ⟨⟨facts, caps, taken⟩, t1, h1, h⟩ := bind_ok h
    obtain ⟨rfl, rfl⟩ := pure_ok h
    obtain ⟨a1, a2, a3, a4, _, _⟩ := scopePat_names hM.file hM.fns.lt h1
    obtain ⟨n, hn⟩ := fresh_name (caps.toList.map (·.name))
    have hnd : ((n, Kind.text, false) :: caps.toList.map fun c => (c.name, (capSlot c).kind, !c.present)).map (·.1) = n :: caps.toList.map (·.name) := by
      rw [List.map_cons, List.map_map]; rfl
    obtain ⟨κ, may, hκ⟩ := kinds_exist _ (by rw [hnd]; exact List.nodup_cons.mpr ⟨hn, a4⟩)
    refine ⟨hM.grow a1 a2 a3, a2, a3, [n], κ, may, rfl, ?_, fun j b hb => ?_, fun it hit c hc => ?_, n, _, caps, off, rfl, rfl⟩
    · simp only [clauseNames, KItem.caps, List.flatMap_cons, List.flatMap_nil, List.append_nil, List.singleton_append, List.nodup_cons]
      exact ⟨hn, a4⟩
    · cases j with
      | zero => cases hb; exact (hκ _ List.mem_cons_self).1
      | succ j => simp [Clause.args] at hb
    · simp only [List.mem_singleton] at hit; subst hit
      exact (hκ _ (List.mem_cons_of_mem _ (List.mem_map.mpr ⟨c, hc, rfl⟩))).1
  | case b conds off =>
    simp only [kindClause] at h
    obtain ⟨⟨k, floats⟩, t1, h1, h2⟩ := bind_ok h
    obtain ⟨g1, g2, g3, g4, g5⟩ := bindArgs_ok (L := []) (k := {}) (fl := {}) ⟨rfl, .nil, by simp⟩ (by simp) (by simp) h1
    simp only [List.nil_append, List.length_nil, Nat.zero_add] at g2 g3 g4 g5
    obtain ⟨_, t2, hk, h2⟩ := bind_ok h2
    have hk := tick_ok hk
    rw [← g1] at hM ⊢
    rw [← hk] at hM ⊢
    obtain ⟨a1, a2, a3, new, a4, a5, a6⟩ := kindConds_ok (nA := bs.toList.length) g4 hM g2 g3 (fun j hj hlt => by
      rw [g2.size, List.length_map] at hlt; omega) h2
    have a4 : items.toList = new := by simpa using a4
    refine ⟨a1, a2, a3, bs.toList.map (·.name), ?_⟩
    obtain ⟨κ, may, hκ⟩ := kinds_exist (bs.toList.map (fun b => (b.name, b.kind, false)) ++
      (new.flatMap KItem.caps).map fun c => (c.name, (capSlot c).kind, !c.present)) (by
        have e : ∀ (l : List KItem), (l.flatMap KItem.caps).map (·.name) = l.flatMap fun it => it.caps.map (·.name) := by
          intro l; rw [List.map_flatMap]
        rw [List.map_append, List.map_map, List.map_map]
        have := a5
        rw [clauseNames, ← e] at this
        exact this)
    refine ⟨κ, may, by simp [Clause.args], by dsimp only; rw [a4]; exact a5, fun j b hb => ?_, fun it hit c hc => ?_, rfl, ?_⟩
    · have hb : bs.toList[j]? = some b := hb
      have : (bs.toList.map (·.name))[j]! = b.name := by rw [List.getElem!_eq_getElem?_getD, List.getElem?_map, hb]; rfl
      rw [this]
      exact (hκ _ (List.mem_append_left _ (List.mem_map.mpr ⟨b, List.mem_of_getElem? hb, rfl⟩))).1
    · dsimp only at hit
      rw [a4] at hit
      exact (hκ _ (List.mem_append_right _ (List.mem_map.mpr ⟨c, List.mem_flatMap.mpr ⟨it, hit, hc⟩, rfl⟩))).1
    dsimp only
    rw [a4, List.length_map]
    refine a6 (g5 (fun i x h => by simp at h) fun b hb => ?_) fun c hc => ?_
    · exact hκ _ (List.mem_append_left _ (List.mem_map.mpr ⟨b, hb, rfl⟩))
    · exact hκ _ (List.mem_append_right _ (List.mem_map.mpr ⟨c, hc, rfl⟩))

/--
**What a clause that has loaded does** (rules.md §6, §9.1). `sc` is the clause
compiled, `names` the names its binder binds (for a tag clause one, the
tag), `ms` its conditions as written, their calls written out, `κ` and `ι`
the kinds and intervals of all names: the arguments' by their types, the
captures' by their ranges. The 64-bit check has found nothing exactly when
each of `ms` passes it. Whatever `finish` makes of it with the matchers `Ms`, run
on values `vs` that hold the arguments, gives the message of the first of
`ms` that isn't true, or none, in at most `sc.st.ops` steps, less one for
each nested binder (`Clause.nested`), and those of `itemsChars`.
-/
def ClauseMeans (D : FileSt) (callN : String → List Inl → Inl) (sc : SClause) : Prop :=
  ∃ (names : List String) (ms : List MItem) (κ : String → Kind) (ι : String → Option Iv), (sc.clause.args sc.binds).length = names.length ∧
    ClauseWritten callN names sc.binds sc.clause ms ∧ (∀ (j : Nat) b, (sc.clause.args sc.binds)[j]? = some b → κ names[j]! = b.kind ∧ ι names[j]! = b.iv) ∧
    (∀ m ∈ ms, ∀ c ∈ m.caps, κ c.2.2 = (if c.2.1.isSome then .int else .text) ∧ ι c.2.2 = c.2.1) ∧
    (sc.st.P.unfit = none ↔ ∀ m ∈ ms, m.Fits κ ι) ∧ Tallied D sc.st sc.out.toList sc.named (sc.clause.args sc.binds) ∧
    (names ++ ms.flatMap fun m => m.caps.map (·.2.2)).Nodup ∧ (∀ arg bd chs caps msg, MItem.is arg bd chs caps msg ∈ ms → ∃ a, a < names.length ∧ arg = names[a]!) ∧
    ∀ {Ms : Array Matcher} {takes : (Nat → Option Nat) → Takes} {cl : RClause} {t1 t2 : LoadSt FileSt}, finish sc.st sc.out Ms sc.named takes t1 = .ok cl t2 →
      ∃ place : Nat → Nat, cl.takes = takes (fun v => if (placesRead cl.items cl.init.size)[place v]! then some (place v) else none) ∧ cl.ops = sc.st.ops ∧
        (cl.names = names.length ∧ (names.length = 0 → Quiet cl)) ∧
        (∀ j, j < names.length → place sc.named[j]! < cl.init.size ∧ cl.init[place sc.named[j]!]! = .absent) ∧
        (∀ j, j < names.length → place sc.named[j]! = j) ∧
        ∀ {sets : Array PSet}, (∀ (i : Nat) T, D.psets[i]? = some T → sets[i]? = some T) → ∀ (ρ : String → V) (vs : Array V),
          (∀ n, VOk D (ρ n) ∧ (ρ n).plain = ρ n) → MatchEnv ρ ms Ms.toList → vs.size = cl.init.size →
          (∀ j, j < names.length → vs[place sc.named[j]!]! = ρ names[j]!) →
          (∀ i, (∀ j, j < names.length → i ≠ place sc.named[j]!) → vs[i]! = cl.init[i]!) →
          ∃ lam n, (∀ j, j < names.length → lam (.arg j) = ρ names[j]!) ∧ Gives (cl.run sets vs) (mItems ρ ms Ms.toList) n ∧
            sc.clause.nested + n ≤ sc.st.ops + itemsChars sc.st.P.vals (sc.st.P.sem D.psets lam) sc.out.toList Ms.toList ∧
            ((∀ (j : Nat) b, (sc.clause.args sc.binds)[j]? = some b → b.reads = false → (ρ names[j]!).chars = 0) → CapsText ρ ms →
              ∀ v, v < sc.st.P.vals.size → (∀ a, sc.st.P.vals[v]!.origin = some a → a < names.length) ∧
                ((sc.st.P.sem D.psets lam)[v]!).chars ≤ orgLen sc.st.P (fun a => (ρ names[a]!).chars) v)

/-- `s is p` is written on a name that the binder binds. -/
theorem mean_args {κ : String → Kind} {may : String → Bool} {env : Env} {nA : Nat} : ∀ {its : List KItem} {names : List String} {ms : List MItem},
    ItemsAre κ may D call str nA names its → Mean κ may D call str env names its ms → nA ≤ names.length →
    ∀ arg bd chs caps msg, MItem.is arg bd chs caps msg ∈ ms → ∃ a, a < nA ∧ arg = names[a]! := by
  intro its
  induction its with
  | nil => intro names ms _ h _ _ _ _ _ _ hm; cases ms with | nil => cases hm | cons _ _ => exact h.elim
  | cons it its ih =>
    intro names ms hi h hle arg bd chs caps' msg' hm
    cases ms with
    | nil => cases hm
    | cons m ms =>
      cases it with
      | expr _ _ _ _ _ _ =>
        cases m with
        | is _ _ _ _ _ => exact h.elim
        | expr _ _ _ =>
          rcases List.mem_cons.mp hm with hm | hm
          · cases hm
          · exact ih hi.2.2 h.2.2.2 hle _ _ _ _ _ hm
      | is a p facts caps bound msg off =>
        cases m with
        | expr _ _ _ => exact h.elim
        | is _ _ _ mcaps _ =>
          obtain ⟨h1, _, _, _, h⟩ := h
          rcases List.mem_cons.mp hm with hm | hm
          · cases hm; exact ⟨a, hi.1, h1⟩
          · obtain ⟨a', g1, g2⟩ := ih hi.2 h (by rw [List.length_append]; omega) _ _ _ _ _ hm
            refine ⟨a', g1, ?_⟩
            rw [g2, List.getElem!_eq_getElem?_getD, List.getElem!_eq_getElem?_getD, List.getElem?_append_left (by omega)]

/-- The captures of a clause's conditions as written have the names of those in its patterns. -/
theorem mean_names {κ : String → Kind} {may : String → Bool} {env : Env} : ∀ {its : List KItem} {names : List String} {ms : List MItem},
    Mean κ may D call str env names its ms → ms.flatMap (fun m => m.caps.map (·.2.2)) = its.flatMap fun it => it.caps.map (·.name) := by
  intro its
  induction its with
  | nil => intro names ms h; cases ms with | nil => rfl | cons _ _ => exact h.elim
  | cons it its ih =>
    intro names ms h
    cases ms with
    | nil => cases it <;> exact h.elim
    | cons m ms =>
      cases it with
      | expr _ _ _ _ _ _ =>
        cases m with
        | is _ _ _ _ _ => exact h.elim
        | expr _ _ _ => rw [List.flatMap_cons, List.flatMap_cons, ih h.2.2.2]; rfl
      | is a p facts caps bound msg off =>
        cases m with
        | expr _ _ _ => exact h.elim
        | is _ _ _ mcaps _ =>
          obtain ⟨_, _, _, ⟨ranges, B, _, _, _, _, rfl⟩, h⟩ := h
          rw [List.flatMap_cons, List.flatMap_cons, ih h]
          congr 1
          refine List.ext_getElem (by simp [MItem.caps, ownCaps, KItem.caps]) fun j h1 h2 => ?_
          have : j < caps.size := by simpa [KItem.caps] using h2
          simp [MItem.caps, ownCaps, KItem.caps, this]

theorem sizeClause_means {env : Env} {callN : String → List Inl → Inl} {tdOff : Nat} {kc : KClause} {sc : SClause} {t t' : LoadSt FileSt} (ht : t.data = D)
    (hp : PatsOk D call str env.pats) (hk : KcOk D call str callN kc)
    (hb : ∀ b ∈ kc.binds, b.kind = .int ∨ b.kind = .bool → b.reads = false) (h : sizeClause env tdOff kc t = .ok sc t') :
    t'.data = D ∧ sc.clause = kc.clause ∧ sc.binds = kc.binds ∧ ((sc.unfit = none → sc.st.P.unfit = none) ∧ sc.st.ops ≤ maxOps (sc.clause matches .tag _ _ _)) ∧ ClauseMeans D callN sc := by
  obtain ⟨names, κ, may, g1, g2, k1, k2, g3⟩ := hk
  have hsc : sc.clause = kc.clause ∧ sc.binds = kc.binds ∧ (sc.unfit = none → sc.st.P.unfit = none) ∧ sc.st.ops ≤ maxOps (sc.clause matches .tag _ _ _) := by
    unfold sizeClause at h
    dsimp only at h
    obtain ⟨sz, t1, _, h2⟩ := bind_ok h
    obtain ⟨hle, h2⟩ := tooLarge_guard h2
    obtain ⟨rfl, _⟩ := pure_ok h2
    refine ⟨rfl, rfl, fun hu => ?_, Nat.le_of_not_gt hle⟩
    dsimp only at hu ⊢
    cases hz : sz.unfit with
    | none => rw [hz] at hu; simpa using hu
    | some e => rw [hz] at hu; simp at hu
  obtain ⟨e1, e2, e3⟩ := hsc
  have hi : ItemsAre κ may D call str names.length names kc.items.toList ∧ (∀ ms, Mean κ may D call str env names kc.items.toList ms → ClauseWritten callN names kc.binds kc.clause ms) := by
    cases hc : kc.clause with
    | case b conds off =>
      rw [hc] at g3
      exact ⟨g3.2.are, fun ms hm => ⟨g3.1, written_of g3.2 hm⟩⟩
    | tag p msg off =>
      rw [hc] at g3
      obtain ⟨n, f, caps, off', rfl, g4⟩ := g3
      rw [g4]
      refine ⟨⟨by simp, trivial⟩, fun ms hm => ?_⟩
      cases ms with
      | nil => exact hm.elim
      | cons m ms =>
        cases m with
        | expr _ _ _ => exact hm.elim
        | is arg bound checks mcaps msg' =>
          obtain ⟨h1, h2, h3, _, h4⟩ := hm
          cases ms with
          | cons _ _ => exact h4.elim
          | nil => exact ⟨n, checks, mcaps, rfl, by rw [h1, h2, h3]; rfl⟩
  obtain ⟨h1, ms, ι, h2, h3, h4, h7, h6, h5⟩ := clause_ok (patsMean_of hp) ht h g1 hi.1 g2 (fun j b hj hkd => by
      rw [k1 j b hj] at hkd
      cases hc : kc.clause with
      | case b' conds off => rw [hc] at hj; exact hb b (Array.mem_toList_iff.mp (List.mem_of_getElem? hj)) hkd
      | tag p msg off =>
        rw [hc] at hj
        cases j with
        | zero => cases hj; simp at hkd
        | succ j => simp [Clause.args] at hj) (fun it hit c hc hkd => by
      rw [k2 it hit c hc] at hkd
      cases hr : c.range.isSome with
      | true => rfl
      | false => simp [capSlot, hr] at hkd)
  refine ⟨h1, e1, e2, e3, names, ms, κ, ι, by rw [e1, e2]; exact g1, by rw [e1, e2]; exact hi.2 ms h2, by rw [e1, e2]; exact fun j b hb => ⟨k1 j b hb, h3 j b hb⟩, fun m hm c hc => ?_, h4,
    by rw [e1, e2]; exact h7, by rw [mean_names h2]; exact g2, mean_args hi.1 h2 (Nat.le_refl _), by rw [e1, e2]; exact h5⟩
  obtain ⟨g4, it, g5, c', g6, g7, g8⟩ := h6 m hm c hc
  exact ⟨by rw [← g7, k2 it g5 c' g6, ← g8]; rfl, g4⟩

/-! ## A rule -/

theorem bindersOf_data {T : Types} {unit off : Nat} : ∀ (n : Nat) {b : Binder} {args : Array Nat} {path : List Nat} {through : List (Option Nat)} {acc acc' : Array Bound}
    {t t' : LoadSt FileSt}, bindersOf T unit off n b args path through acc t = .ok acc' t' → t'.data = t.data := by
  intro n
  induction n with
  | zero => intro b args path through acc acc' t t' h; unfold bindersOf at h; cases h
  | succ n ih =>
    intro b args path through acc acc' t t' h
    obtain ⟨tag, subs⟩ := b
    unfold bindersOf at h
    dsimp only at h
    replace h := badRule_ite h
    obtain ⟨st, t1, h1, h2⟩ := bind_ok h
    obtain ⟨_, rfl⟩ := pure_ok h2
    refine forIn_data (fun s st0 u r u' hr => ?_) _ _ _ _ _ h1
    obtain ⟨_, u1, k1, k2⟩ := bind_ok hr
    have e := tick_ok k1
    cases s with
    | skip => obtain ⟨_, rfl⟩ := pure_ok k2; exact e
    | name x =>
      dsimp only at k2
      cases hb : boundOf T.nodes[args[st0.2]!]! with
      | none => rw [hb] at k2; exact (badRule_bind k2).elim
      | some y => rw [hb] at k2; obtain ⟨_, rfl⟩ := pure_ok k2; exact e
    | bind b =>
      dsimp only at k2
      generalize T.nodes[args[st0.2]!]! = nd at k2
      cases nd with
      | prim p =>
        cases p with
        | uuid =>
          dsimp only at k2
          generalize (b.tag, b.subs) = bt at k2
          split at k2
          · split at k2
            · obtain ⟨_, rfl⟩ := pure_ok k2; exact e
            · obtain ⟨_, rfl⟩ := pure_ok k2; exact e
            · exact (badRule_bind k2).elim
          · exact (badRule_bind k2).elim
        | _ => exact (badRule_bind k2).elim
      | named e' as =>
        dsimp only at k2
        by_cases ha : (!as.isEmpty) = true
        · rw [ite_eq_left ha] at k2; exact (badRule_bind k2).elim
        · rw [ite_eq_right ha] at k2
          generalize (T.nodes[T.defs[e']!.root]!, T.shapes[T.defs[e']!.root]!) = sh at k2
          split at k2
          · have k3 := badRule_ite k2
            obtain ⟨_, u2, k4, k5⟩ := bind_ok k3
            obtain ⟨_, rfl⟩ := pure_ok k5; exact (ih k4).trans e
          · exact (badRule_bind k2).elim
      | _ => exact (badRule_bind k2).elim

/-- Two clauses that aren't for the same: two cases, or a case and the tag. -/
def Apart : Clause → Clause → Prop
  | .case b _ _, .case b' _ _ => b.tag ≠ b'.tag
  | .tag _ _ _, .tag _ _ _ => False
  | _, _ => True

/-- What a clause binds: the names its binder writes, in order, on the arguments of the case it is for; a tag clause none. -/
def ClauseBinds (T : Types) (k : Nat) (c : Clause) (bs : Array Bound) : Prop :=
  match c with
  | .case b _ _ => ∃ cc, T.case? k b.tag = some cc ∧ (∀ x ∈ bs, BoundAt T cc.args [] [] x) ∧ bs.toList.map (·.path) = b.paths ∧ bs.toList.map (·.name) = b.names
  | .tag _ _ _ => bs = #[]

theorem Alike.snoc {α β : Type} {R : α → β → Prop} {as : List α} {bs : List β} {a : α} {b : β} (h : Alike R as bs) (h' : R a b) :
    Alike R (as ++ [a]) (bs ++ [b]) := h.append (.cons h' .nil)

set_option maxHeartbeats 1000000 in
/-- Step 1 of a rule: it stands on a variant, no two of its clauses are for the same, and each binds what its binder writes. -/
theorem placeRule_ok {T : Types} {unit k : Nat} {td : TypeDef} {r : Rule} {t t' : LoadSt FileSt} {binds : Array (Array Bound)}
    (h : placeRule T unit k td r t = .ok binds t') : t'.data = t.data ∧ (∃ closed ms, T.nodes[T.defs[k]!.root]! = .variant closed ms) ∧
      r.clauses.toList.Pairwise Apart ∧ Alike (ClauseBinds T k) r.clauses.toList binds.toList := by
  unfold placeRule at h
  dsimp only at h
  match hn : T.nodes[T.defs[k]!.root]! with
  | .variant closed written =>
    simp only [hn] at h
    replace h := badRule_ite h
    replace h := badRule_ite h
    replace h := badRule_ite h
    replace h := badRule_ite h
    replace h := badRule_ite h
    obtain ⟨st, t2, h1, h⟩ := bind_ok h
    obtain ⟨rfl, rfl⟩ := pure_ok h
    rw [← Array.forIn_toList] at h1
    have := forIn_state (Inv := fun pre (st : Std.HashSet String × Bool × Array (Array Bound)) (s : LoadSt FileSt) => s.data = t.data ∧ pre.Pairwise Apart ∧
      (∀ b cs o, Clause.case b cs o ∈ pre → st.1.contains b.tag = true) ∧ (∀ p m o, Clause.tag p m o ∈ pre → st.2.1 = true) ∧
      Alike (ClauseBinds T k) pre st.2.2.toList) ?_ _ [] _ _ _ _ ⟨rfl, .nil, by simp, by simp, .nil⟩ h1
    · exact ⟨this.1, ⟨_, _, rfl⟩, by simpa using this.2.1, by simpa using this.2.2.2.2⟩
    · intro pre c st s r s' ⟨i1, i2, i3, i4, i5⟩ hr
      obtain ⟨_, s1, k1, hr⟩ := bind_ok hr
      have e1 := (tick_ok k1).trans i1
      cases c with
      | case b conds off =>
        obtain ⟨hc, hr⟩ := guard_ok hr
        cases ha : (T.case? k b.tag).filter (·.env.isNone) with
        | none => rw [ha] at hr; exact (badRule_bind hr).elim
        | some cc =>
          rw [ha] at hr
          replace hr := badRule_ite hr
          obtain ⟨bs, s2, k2, hr⟩ := bind_ok hr
          obtain ⟨rfl, rfl⟩ := pure_ok hr
          have hcc : T.case? k b.tag = some cc := (Option.filter_eq_some_iff.mp ha).1
          refine ⟨_, rfl, (bindersOf_data _ k2).trans e1, List.pairwise_append.mpr ⟨i2, by simp, fun x hx y hy => ?_⟩, fun b' cs o hm => ?_, fun p m o hm => ?_, ?_⟩
          · rw [List.mem_singleton] at hy; subst hy
            cases x with
            | tag _ _ _ => trivial
            | case b' cs o => intro he; exact hc (by rw [← he]; exact i3 b' cs o hx)
          · dsimp only
            rcases List.mem_append.mp hm with hm | hm
            · simp [i3 b' cs o hm]
            · rw [List.mem_singleton] at hm; cases hm; simp
          · rcases List.mem_append.mp hm with hm | hm
            · exact i4 p m o hm
            · rw [List.mem_singleton] at hm; cases hm
          · dsimp only
            rw [Array.toList_push]
            obtain ⟨new, g1, g2, g3, g4⟩ := bindersOf_ok _ k2
            have g1 : bs.toList = new := by simpa using g1
            exact i5.snoc ⟨cc, hcc, fun x hx => g2 x (by rw [← g1]; exact Array.mem_toList_iff.mpr hx), by rw [g1, g3]; simp, by rw [g1, g4]⟩
      | tag p msg off =>
        obtain ⟨hc, hr⟩ := guard_ok hr
        obtain ⟨rfl, rfl⟩ := pure_ok hr
        refine ⟨_, rfl, e1, List.pairwise_append.mpr ⟨i2, by simp, fun x hx y hy => ?_⟩, fun b' cs o hm => ?_, fun _ _ _ _ => rfl, ?_⟩
        · rw [List.mem_singleton] at hy; subst hy
          cases x with
          | case _ _ _ => trivial
          | tag p' m' o' => exact hc (i4 p' m' o' hx)
        · rcases List.mem_append.mp hm with hm | hm
          · exact i3 b' cs o hm
          · rw [List.mem_singleton] at hm; cases hm
        · dsimp only
          rw [Array.toList_push]
          exact i5.snoc rfl
  | .param _ | .prim _ | .wrap _ _ | .result _ _ | .named _ _ | .record _ _ =>
    simp only [hn] at h; cases h

/-- What has its characters read is of a kind that says so, for every name of a clause. -/
theorem ClauseBinds.reads {T : Types} {k : Nat} {c : Clause} {bs : Array Bound} (h : ClauseBinds T k c bs) :
    ∀ b ∈ bs, b.kind = .int ∨ b.kind = .bool → b.reads = false := by
  cases c with
  | tag _ _ _ => rw [show bs = #[] from h]; simp
  | case b _ _ =>
    obtain ⟨_, _, h, _⟩ := h
    intro x hx
    obtain ⟨_, _, _, _, _, _, h⟩ := h x hx
    exact h.reads

/--
The clause `c` of a rule that has loaded: `cl` is what runs for it, made by
`finish` of a clause that means what is written (`ClauseMeans`) and passes
the 64-bit check, with the matchers of its patterns (`patClause`).
-/
def ClauseIn (D : FileSt) (env : Env) (callN : String → List Inl → Inl) (R : TRule) (c : Clause) : Prop :=
  ∃ (sc : SClause) (Ms : Array Matcher) (steps : Std.HashMap Nat Nat) (widths : Array Nat) (takes : (Nat → Option Nat) → Takes) (cl : RClause) (t1 t2 t3 : LoadSt FileSt),
    sc.clause = c ∧ ClauseMeans D callN sc ∧ sc.st.P.unfit = none ∧ patClause env sc t1 = .ok (Ms, steps, widths) t2 ∧
    finish sc.st sc.out Ms sc.named takes t2 = .ok cl t3 ∧
    match c with
    | .tag _ _ _ => R.tag = some cl
    | .case b _ _ => R.cases[b.tag]? = some cl ∧ takes = fun place =>
        (b.takes (fun i => (place sc.named[i]!).map fun dst => .name dst sc.binds[i]!.reads) 0).1

theorem patClause_data {env : Env} {sc : SClause} {r : Array Matcher × Std.HashMap Nat Nat × Array Nat} {t t' : LoadSt FileSt}
    (h : patClause env sc t = .ok r t') : t'.data = t.data := by
  unfold patClause at h
  dsimp only at h
  obtain ⟨⟨a, b, c⟩, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok h2
  · rw [← Array.forIn_toList] at h1
    refine forIn_data (fun it st s r s' hr => ?_) _ _ _ _ _ h1
    obtain ⟨_, s1, k1, k2⟩ := bind_ok hr
    have e := tick_ok k1
    cases it with
    | expr _ _ _ => obtain ⟨_, rfl⟩ := pure_ok k2; exact e
    | is a B _ _ _ _ =>
      dsimp only at k2
      obtain ⟨⟨A, w⟩, s2, k3, k4⟩ := bind_ok k2
      have e2 := (autoOf_data k3).trans e
      dsimp only at k4
      cases hcl : sc.clause with
      | case _ _ _ =>
        rw [hcl] at k4
        obtain ⟨_, rfl⟩ := pure_ok k4; exact e2
      | tag _ _ _ =>
        rw [hcl] at k4
        obtain ⟨_, rfl⟩ := pure_ok (badRule_ite k4); exact e2

/-- Step 6 leaves the tables alone, and passes only when the tag takes no more steps for each character than the limit. -/
theorem ownSteps_ok {rule : TRule} {unit : Nat} {cs : Array Clause} {t t' : LoadSt FileSt} {u : Unit} (h : ownSteps rule unit cs t = .ok u t') :
    t'.data = t.data ∧ ((∃ p m o, Clause.tag p m o ∈ cs) → rule.tagSteps ≤ maxSteps) := by
  unfold ownSteps at h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok h2
  rw [← Array.forIn_toList] at h1
  have key := forIn_mem (Inv := fun pre (_ : PUnit) (s : LoadSt FileSt) => s.data = t.data ∧ ((∃ p m o, Clause.tag p m o ∈ pre) → rule.tagSteps ≤ maxSteps))
    (fun pre c _ b s r s' ⟨i1, i2⟩ hr => by
      cases c with
      | case b conds off =>
        obtain ⟨rfl, rfl⟩ := pure_ok (tooLarge_ite hr)
        refine ⟨_, rfl, i1, fun ⟨p, m, o, hm⟩ => i2 ⟨p, m, o, ?_⟩⟩
        rcases List.mem_append.mp hm with hm | hm
        · exact hm
        · cases List.mem_singleton.mp hm
      | tag p m o =>
        have hle : rule.tagSteps ≤ maxSteps := by
          by_cases hc : rule.tagSteps > maxSteps
          · dsimp only at hr; rw [ite_eq_left hc] at hr; obtain ⟨_, _, hr, _⟩ := bind_ok hr; cases hr
          · omega
        obtain ⟨rfl, rfl⟩ := pure_ok (tooLarge_ite hr)
        exact ⟨_, rfl, i1, fun _ => hle⟩) ⟨rfl, by simp⟩ h1
  exact ⟨key.1, fun ⟨p, m, o, hm⟩ => key.2 ⟨p, m, o, Array.mem_toList_iff.mpr hm⟩⟩

theorem finish_data {c : CSt} {items : Array CItem'} {Ms : Array Matcher} {named : Array Nat} {takes : (Nat → Option Nat) → Takes} {cl : RClause} {t t' : LoadSt FileSt}
    (h : finish c items Ms named takes t = .ok cl t') : t'.data = t.data := by
  unfold finish at h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok h2; exact tick_ok h1

/-- The clauses of a rule added to it one after the other, the tables of the file being `D`. -/
inductive Added (D : FileSt) (env : Env) (st : TRule × Array Nat) : List SClause → TRule × Array Nat → Prop
  | nil : Added D env st [] st
  | snoc {l : List SClause} {st1 st2 : TRule × Array Nat} {sc : SClause} {s s' : LoadSt FileSt} :
      Added D env st l st1 → s.data = D → addClause env st1 sc s = .ok st2 s' → Added D env st (l ++ [sc]) st2

/-- The operations of a rule's tag clause, and of its longest case clause (rules.md §7.4). -/
def tagOps (l : List SClause) : Nat := l.foldl (fun n sc => if sc.clause matches .tag _ _ _ then sc.st.ops else n) 0
def caseOps (l : List SClause) : Nat := l.foldl (fun n sc => if sc.clause matches .tag _ _ _ then n else max n sc.st.ops) 0

theorem tagOps_le {l : List SClause} {m : Nat} (h : ∀ sc ∈ l, (∃ p m o, sc.clause = .tag p m o) → sc.st.ops ≤ m) : tagOps l ≤ m := by
  have key : ∀ (l : List SClause) (n : Nat), n ≤ m → (∀ sc ∈ l, (∃ p m o, sc.clause = .tag p m o) → sc.st.ops ≤ m) →
      l.foldl (fun n sc => if sc.clause matches .tag _ _ _ then sc.st.ops else n) n ≤ m := by
    intro l
    induction l with
    | nil => intro n hn _; exact hn
    | cons x l ih =>
      intro n hn h
      rw [List.foldl_cons]
      refine ih _ ?_ fun y hy => h y (List.mem_cons_of_mem _ hy)
      cases hx : x.clause with
      | tag p m o => exact h x List.mem_cons_self ⟨p, m, o, hx⟩
      | case _ _ _ => exact hn
  exact key l 0 (Nat.zero_le _) h

theorem caseOps_le {l : List SClause} {m : Nat} (h : ∀ sc ∈ l, (∃ b cs o, sc.clause = .case b cs o) → sc.st.ops ≤ m) : caseOps l ≤ m := by
  have key : ∀ (l : List SClause) (n : Nat), n ≤ m → (∀ sc ∈ l, (∃ b cs o, sc.clause = .case b cs o) → sc.st.ops ≤ m) →
      l.foldl (fun n sc => if sc.clause matches .tag _ _ _ then n else max n sc.st.ops) n ≤ m := by
    intro l
    induction l with
    | nil => intro n hn _; exact hn
    | cons x l ih =>
      intro n hn h
      rw [List.foldl_cons]
      refine ih _ ?_ fun y hy => h y (List.mem_cons_of_mem _ hy)
      cases hx : x.clause with
      | tag _ _ _ => exact hn
      | case b cs o => exact Nat.max_le.mpr ⟨hn, h x List.mem_cons_self ⟨b, cs, o, hx⟩⟩
  exact key l 0 (Nat.zero_le _) h

/-- What the loading of a rule `R` of the definition `k` of the types `T` has made of its clauses. -/
structure RuleParts (D : FileSt) (env : Env) (callN : String → List Inl → Inl) (T : Types) (k : Nat) (r : Rule) (R : TRule) : Prop where
  root : ∃ closed ms, T.nodes[T.defs[k]!.root]! = .variant closed ms
  apart : r.clauses.toList.Pairwise Apart
  /-- Step 6 for the tag; the steps for an argument are compared with those of the types inside (`stepsOk`). -/
  tagSteps : (∃ p m o, Clause.tag p m o ∈ r.clauses) → R.tagSteps ≤ maxSteps
  made : ∃ (compiled : List SClause) (st : TRule × Array Nat), compiled.map (·.clause) = r.clauses.toList ∧
    (∀ sc ∈ compiled, ClauseBinds T k sc.clause sc.binds ∧ ClauseMeans D callN sc ∧ sc.st.P.unfit = none) ∧
    (tagOps compiled ≤ maxTagOps ∧ caseOps compiled ≤ maxCaseOps) ∧ Added D env ({ d := k, ops := R.ops }, #[]) compiled st ∧
    R.ops = max (tagOps compiled) (caseOps compiled) ∧ R.tag = st.1.tag ∧ R.cases = st.1.cases ∧ R.args = st.1.args ∧ R.tagSteps = st.1.tagSteps

theorem addClause_data {env : Env} {st st' : TRule × Array Nat} {sc : SClause} {t t' : LoadSt FileSt} (h : addClause env st sc t = .ok st' t') : t'.data = t.data := by
  unfold addClause at h
  obtain ⟨_, t1, h1, h⟩ := bind_ok h
  dsimp only at h
  cases hc : sc.clause <;> rw [hc] at h <;> obtain ⟨_, t2, h2, h⟩ := bind_ok h <;> obtain ⟨_, rfl⟩ := pure_ok h <;>
    exact (finish_data h2).trans (patClause_data h1)

/-- A clause more leaves the rule the definition's. -/
theorem Added.d {D : FileSt} {env : Env} {st st' : TRule × Array Nat} {l : List SClause} (h : Added D env st l st') : st'.1.d = st.1.d := by
  induction h with
  | nil => rfl
  | @snoc _ _ _ sc _ _ _ _ k0 ih =>
    unfold addClause at k0
    obtain ⟨_, t1, h1, h⟩ := bind_ok k0
    dsimp only at h
    cases hc : sc.clause <;> rw [hc] at h <;> obtain ⟨_, t2, h2, h⟩ := bind_ok h <;> obtain ⟨rfl, _⟩ := pure_ok h <;> exact ih

/-- A clause more leaves the rule its operations. -/
theorem Added.ops {D : FileSt} {env : Env} {st st' : TRule × Array Nat} {l : List SClause} (h : Added D env st l st') : st'.1.ops = st.1.ops := by
  induction h with
  | nil => rfl
  | @snoc _ _ _ sc _ _ _ _ k0 ih =>
    unfold addClause at k0
    obtain ⟨_, t1, h1, h⟩ := bind_ok k0
    dsimp only at h
    cases hc : sc.clause <;> rw [hc] at h <;> obtain ⟨_, t2, h2, h⟩ := bind_ok h <;> obtain ⟨rfl, _⟩ := pure_ok h <;> exact ih

/-- What the loading of a rule makes, step by step (rules.md §8.2). -/
theorem loadRule_parts {env : Env} {callN : String → List Inl → Inl} {T : Types} {k : Nat} {td : TypeDef} {r : Rule} {R : TRule} {t t' : LoadSt FileSt}
    (hM : Means t.data call callN env.fns) (hp : PatsOk t.data call (strOf t.data) env.pats) (h : loadRule env T k td r t = .ok R t') :
    Means t'.data call callN env.fns ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ R.d = k ∧ RuleParts t'.data env callN T k r R := by
  unfold loadRule at h
  dsimp only at h
  obtain ⟨binds, t1, h1, h⟩ := bind_ok h
  obtain ⟨e1, hroot, hap, hbinds⟩ := placeRule_ok h1
  have hsz := placeRule_size h1
  obtain ⟨kinded, t2, h2, h⟩ := bind_ok h
  obtain ⟨_, t3, h3, h⟩ := bind_ok h
  obtain ⟨_, t4, h4, h⟩ := bind_ok h
  obtain ⟨compiled, t5, h5, h⟩ := bind_ok h
  rw [← e1] at hM hp ⊢
  -- Scope and kinds, clause by clause; the tables grow.
  rw [← Array.forIn_toList] at h2
  have k2 := forIn_state (Inv := fun pre (ks : Array KClause) (s : LoadSt FileSt) => Means s.data call callN env.fns ∧ FileLe t1.data s.data ∧
      s.data.fns.size = t1.data.fns.size ∧ ks.toList.map (fun kc => (kc.clause, kc.binds)) = pre ∧ ∀ kc ∈ ks, KcOk s.data call (strOf s.data) callN kc) ?_
      _ [] _ _ _ _ ⟨hM, .refl _, rfl, rfl, by simp⟩ h2
  case refine_1 =>
    rintro pre ⟨c, bs⟩ ks s x s' ⟨i1, i2, i3, i4, i5⟩ hr
    obtain ⟨items, s1, k1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    obtain ⟨a1, a2, a3, a4⟩ := kindClause_means i1 k1
    refine ⟨_, rfl, a1, i2.trans a2, a3.trans i3, by simp [i4], fun kc hkc => ?_⟩
    rcases Array.mem_push.mp hkc with hkc | rfl
    · exact (i5 kc hkc).move a2 a1.file a1.sem (fun _ _ => rfl) fun i hi => strOf_le a2 hi
    · exact a4
  obtain ⟨m1, m2, m3, m4, m5⟩ := k2
  have e4 : t4.data = t2.data := (textsShort_data h4).trans (textsOk_data h3)
  have hp2 : PatsOk t2.data call (strOf t2.data) env.pats := fun q P hP ch hch => by
    obtain ⟨m, hm⟩ := hp q P hP ch hch
    exact ⟨m, hm.move m2 m1.file m1.sem (fun _ _ => rfl) fun i hi => strOf_le m2 hi⟩
  have hkb : ∀ kc ∈ kinded, ClauseBinds T k kc.clause kc.binds := by
    intro kc hkc
    have hm : (kc.clause, kc.binds) ∈ r.clauses.toList.zip binds.toList := by
      rw [← Array.toList_zip, ← show _ = (r.clauses.zip binds).toList from m4]
      exact List.mem_map.mpr ⟨kc, Array.mem_toList_iff.mpr hkc, rfl⟩
    obtain ⟨i, hi⟩ := List.mem_iff_getElem?.mp hm
    obtain ⟨h1, h2⟩ := List.getElem?_zip_eq_some.mp hi
    exact hbinds.get.2 i _ _ h1 h2
  have hcl : kinded.toList.map (·.clause) = r.clauses.toList := by
    have := congrArg (List.map Prod.fst) m4
    rw [List.map_map] at this
    rw [show (fun kc : KClause => kc.clause) = Prod.fst ∘ fun kc => (kc.clause, kc.binds) from rfl, this, List.nil_append, Array.toList_zip,
      List.map_fst_zip (by simp [hsz])]
  -- Sizes: each clause compiled, the tables as they are.
  rw [← Array.forIn_toList] at h5
  have k5 := forIn_mem (Inv := fun pre (cs : Array SClause) (s : LoadSt FileSt) => s.data = t2.data ∧ cs.toList.map (·.clause) = pre.map (·.clause) ∧
      ∀ sc ∈ cs, ClauseBinds T k sc.clause sc.binds ∧ ((sc.unfit = none → sc.st.P.unfit = none) ∧ sc.st.ops ≤ maxOps (sc.clause matches .tag _ _ _)) ∧ ClauseMeans t2.data callN sc) (fun pre kc hkc cs s x s' ⟨i1, i2, i3⟩ hr => by
    obtain ⟨sc, s1, k1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    have hb := hkb kc (Array.mem_toList_iff.mp hkc)
    obtain ⟨a1, a2, a5, a3, a4⟩ := sizeClause_means i1 hp2 (m5 kc (Array.mem_toList_iff.mp hkc)) hb.reads k1
    refine ⟨_, rfl, a1, by simp [i2, a2], fun sc' hsc => ?_⟩
    rcases Array.mem_push.mp hsc with hsc | rfl
    · exact i3 sc' hsc
    · exact ⟨by rw [a2, a5]; exact hb, a3, a4⟩) ⟨e4, rfl, by simp⟩ h5
  obtain ⟨n1, n2, n3⟩ := k5
  rw [hcl] at n2
  generalize hun : Array.foldl (fun (u : Option String) (sc : SClause) => u <|> sc.unfit) none compiled = un at h
  cases un with
  | some e => exact (badRule_bind h).elim
  | none =>
    have hunf : ∀ sc ∈ compiled, sc.unfit = none := by
      rw [← Array.foldl_toList] at hun
      have key : ∀ (l : List SClause) (u : Option String), l.foldl (fun (u : Option String) (sc : SClause) => u <|> sc.unfit) u = none → u = none ∧ ∀ sc ∈ l, sc.unfit = none := by
        intro l
        induction l with
        | nil => intro u h; exact ⟨h, by simp⟩
        | cons sc l ih =>
          intro u h
          obtain ⟨g1, g2⟩ := ih _ h
          cases u with
          | some _ => simp at g1
          | none => exact ⟨rfl, fun x hx => by
              rcases List.mem_cons.mp hx with rfl | hx
              · simpa using g1
              · exact g2 x hx⟩
      exact fun sc hsc => (key _ _ hun).2 sc (Array.mem_toList_iff.mpr hsc)
    obtain ⟨st, t6, h6, h⟩ := bind_ok h
    obtain ⟨_, t7, h7, h⟩ := bind_ok h
    obtain ⟨rfl, rfl⟩ := pure_ok h
    obtain ⟨e7, hts⟩ := ownSteps_ok h7
    rw [← Array.forIn_toList] at h6
    have k6 := forIn_mem (Inv := fun pre (st : TRule × Array Nat) (s : LoadSt FileSt) => s.data = t2.data ∧
        Added t2.data env ({ d := k, ops := max (tagOps compiled.toList) (caseOps compiled.toList) }, #[]) pre st) (fun pre sc hsc st s x s' ⟨i1, i2⟩ hr => by
      obtain ⟨st1, s1, k1, hr⟩ := bind_ok hr
      obtain ⟨rfl, rfl⟩ := pure_ok hr
      exact ⟨_, rfl, (addClause_data k1).trans i1, .snoc i2 i1 k1⟩) ⟨n1, by unfold tagOps caseOps; rw [Array.foldl_toList, Array.foldl_toList]; exact .nil⟩ h6
    obtain ⟨o1, o2⟩ := k6
    rw [e7, o1]
    refine ⟨m1, m2, m3, o2.d, hroot, hap, hts, compiled.toList, st, n2, fun sc hsc => ?_, ⟨tagOps_le fun sc hsc hc => ?_, caseOps_le fun sc hsc hc => ?_⟩, by rw [o2.ops]; exact o2, o2.ops, rfl, rfl, rfl, rfl⟩
    obtain ⟨g1, g2, g3⟩ := n3 sc (Array.mem_toList_iff.mp hsc)
    · exact ⟨g1, g3, g2.1 (hunf sc (Array.mem_toList_iff.mp hsc))⟩
    · obtain ⟨p, m, o, hc⟩ := hc
      have := (n3 sc (Array.mem_toList_iff.mp hsc)).2.1.2
      rw [hc] at this; exact this
    · obtain ⟨b, cs, o, hc⟩ := hc
      have := (n3 sc (Array.mem_toList_iff.mp hsc)).2.1.2
      rw [hc] at this; exact this

/-- **The rule of a type means what is written**: each of its clauses does (`ClauseIn`). -/
theorem RuleParts.means {D : FileSt} {env : Env} {callN : String → List Inl → Inl} {T : Types} {k : Nat} {r : Rule} {R : TRule}
    (h : RuleParts D env callN T k r R) : ∀ c ∈ r.clauses, ClauseIn D env callN R c := by
  obtain ⟨compiled, st, n2, n3, _, ha, _, r1, r2, _, _⟩ := h.made
  have key : ∀ {pre : List SClause} {st0 st : TRule × Array Nat}, Added D env st0 pre st → (∀ sc ∈ pre, sc ∈ compiled) →
      (pre.map (·.clause)).Pairwise Apart → ∀ sc ∈ pre, ClauseIn D env callN st.1 sc.clause := by
    intro pre st0 st ha
    induction ha with
    | nil => intro _ _ sc h; cases h
    | @snoc pre st1 st2 sc s s' _ hs k0 ih =>
      intro hsub hpw sc' hsc'
      have i2 := ih fun x hx => hsub x (List.mem_append_left _ hx)
      obtain ⟨_, g3, g4⟩ := n3 sc (hsub sc (by simp))
      rw [List.map_append] at hpw
      obtain ⟨p1, _, p3⟩ := List.pairwise_append.mp hpw
      unfold addClause at k0
      dsimp only at k0
      obtain ⟨⟨Ms, steps, ws⟩, s1, k1, hr⟩ := bind_ok k0
      dsimp only at hr
      cases hc : sc.clause with
      | tag p msg off =>
        rw [hc] at hr
        obtain ⟨cl, s2, k2, hr⟩ := bind_ok hr
        obtain ⟨rfl, rfl⟩ := pure_ok hr
        rcases List.mem_append.mp hsc' with hsc' | hsc'
        · obtain ⟨sc0, Ms0, st0, w0, tk0, cl0, u1, u2, u3, q1, q2, q3, q4, q5, q6⟩ := i2 p1 sc' hsc'
          refine ⟨sc0, Ms0, st0, w0, tk0, cl0, u1, u2, u3, q1, q2, q3, q4, q5, ?_⟩
          have := p3 sc'.clause (List.mem_map.mpr ⟨sc', hsc', rfl⟩) sc.clause (by simp)
          rw [hc] at this
          cases hc' : sc'.clause with
          | tag _ _ _ => rw [hc'] at this; exact this.elim
          | case _ _ _ => rw [hc'] at q6; exact q6
        · rw [List.mem_singleton] at hsc'; subst hsc'
          rw [hc]
          exact ⟨sc', Ms, steps, ws, _, cl, _, _, _, hc, g3, g4, k1, k2, rfl⟩
      | case b conds off =>
        rw [hc] at hr
        obtain ⟨cl, s2, k2, hr⟩ := bind_ok hr
        obtain ⟨rfl, rfl⟩ := pure_ok hr
        rcases List.mem_append.mp hsc' with hsc' | hsc'
        · obtain ⟨sc0, Ms0, st0, w0, tk0, cl0, u1, u2, u3, q1, q2, q3, q4, q5, q6⟩ := i2 p1 sc' hsc'
          refine ⟨sc0, Ms0, st0, w0, tk0, cl0, u1, u2, u3, q1, q2, q3, q4, q5, ?_⟩
          have := p3 sc'.clause (List.mem_map.mpr ⟨sc', hsc', rfl⟩) sc.clause (by simp)
          rw [hc] at this
          cases hc' : sc'.clause with
          | tag _ _ _ => rw [hc'] at q6; exact q6
          | case b' _ _ =>
            rw [hc'] at this q6
            refine ⟨?_, q6.2⟩
            dsimp only
            rw [Std.HashMap.getElem?_insert]
            have hne : (b.tag == b'.tag) = false := beq_eq_false_iff_ne.mpr (Ne.symm this)
            rw [hne]; exact q6.1
        · rw [List.mem_singleton] at hsc'; subst hsc'
          rw [hc]
          exact ⟨sc', Ms, steps, ws, _, cl, _, _, _, hc, g3, g4, k1, k2, by simp, rfl⟩
  intro c hc
  have hc' : c ∈ compiled.map (·.clause) := by rw [n2]; exact Array.mem_toList_iff.mpr hc
  obtain ⟨sc, hsc, rfl⟩ := List.mem_map.mp hc'
  obtain ⟨sc0, Ms0, st0, w0, tk0, cl0, u1, u2, u3, q1, q2, q3, q4, q5, q6⟩ := key ha (fun _ h => h) (by rw [n2]; exact h.apart) sc hsc
  exact ⟨sc0, Ms0, st0, w0, tk0, cl0, u1, u2, u3, q1, q2, q3, q4, q5, by rw [r1, r2]; exact q6⟩

/-! ## A file -/

theorem loadChars_data {env : Env} {items : Array CItem} {off : Nat} {S : CharSet} {t t' : LoadSt FileSt} (h : loadChars env items off t = .ok S t') :
    t'.data = t.data := by
  unfold loadChars at h
  dsimp only at h
  obtain ⟨⟨parts, runs⟩, t1, h1, h⟩ := bind_ok h
  obtain ⟨_, t2, h2, h⟩ := bind_ok h
  obtain ⟨_, t3, h3, h⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok h
  refine (tick_ok h3).trans ((charge_data h2).trans ?_)
  rw [← Array.forIn_toList] at h1
  refine forIn_data (fun it st s r s' hr => ?_) _ _ _ _ _ h1
  obtain ⟨_, s1, k1, hr⟩ := bind_ok hr
  have e := tick_ok k1
  have fin : ∀ {st' : Array CharSet × Nat} {s s' : LoadSt FileSt}, (pure (ForInStep.yield st') : RM (ForInStep (Array CharSet × Nat))) s = .ok r s' → s'.data = s.data := by
    intro st' s s' h; obtain ⟨_, rfl⟩ := pure_ok h; rfl
  cases it with
  | char c =>
    match hc : c.toList with
    | [x] => simp only [hc] at hr; exact (fin hr).trans e
    | [] => simp only [hc] at hr; exact (badRule_bind hr).elim
    | _ :: _ :: _ => simp only [hc] at hr; exact (badRule_bind hr).elim
  | range a b =>
    cases hc : runOf a b with
    | some r' => simp only [hc] at hr; exact (fin hr).trans e
    | none => simp only [hc] at hr; exact (badRule_bind hr).elim
  | name n =>
    cases hf : env.find? n with
    | none => simp only [hf] at hr; exact (badRule_bind hr).elim
    | some x => cases x with
      | chars S k d => simp only [hf] at hr; exact (fin hr).trans e
      | pat q => simp only [hf] at hr; exact (badRule_bind hr).elim

theorem stepsOk_data {T : Types} {own : Own} {uuid : Nat} {r : TRule} {off : Nat} {t t' : LoadSt FileSt} {a : Unit} (h : stepsOk T own uuid r off t = .ok a t') :
    t'.data = t.data := by
  unfold stepsOk at h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok h2
  rw [← Array.forIn_toList] at h1
  refine forIn_data (fun a b s r s' hr => ?_) _ _ _ _ _ h1
  obtain ⟨_, s1, k1, hr⟩ := bind_ok hr
  obtain ⟨_, rfl⟩ := pure_ok (tooLarge_ite hr); exact tick_ok k1

/--
A rule of a file, loaded after the definitions `ds`: the type `d` is one of
them, and its rule is made of clauses that mean what is written
(`RuleParts`), the functions being those defined before it. `D` are the tables of the file when it was loaded.
-/
def RuleMeans (T : Types) (D' : FileSt) (ds : List Def) (R : TRule) : Prop :=
  ∃ (pre : List Def) (d : TypeDef) (r : Rule) (env : Env) (D : FileSt), pre ++ [.type d] <+: ds ∧ d.rule = some r ∧ FileLe D D' ∧
    RuleParts D env (callsOf pre) T R.d r R

/-- No steps are taken away. -/
def OwnLe (a b : Own) : Prop := ∀ k, a.getD k 0 ≤ b.getD k 0

/-- The steps of a rule's arguments are among those that its type takes. -/
def Covered (own : Own) (R : TRule) : Prop := ∀ a ∈ R.args, a.steps ≤ own.getD (R.d, a.path) 0

theorem own_fold (id : Nat) : ∀ (args : List ArgSteps) (own : Own),
    OwnLe own (args.foldl (fun (own : Own) a => if a.steps > 0 then own.insert (id, a.path) (own.getD (id, a.path) 0 + a.steps) else own) own) ∧
    ∀ a ∈ args, a.steps ≤ (args.foldl (fun (own : Own) a => if a.steps > 0 then own.insert (id, a.path) (own.getD (id, a.path) 0 + a.steps) else own) own).getD (id, a.path) 0 := by
  intro args
  induction args with
  | nil => intro own; exact ⟨fun _ => Nat.le_refl _, by simp⟩
  | cons a args ih =>
    intro own
    rw [List.foldl_cons]
    obtain ⟨own1, ho⟩ : ∃ own1 : Own, own1 = if a.steps > 0 then own.insert (id, a.path) (own.getD (id, a.path) 0 + a.steps) else own := ⟨_, rfl⟩
    rw [← ho]
    obtain ⟨h1, h2⟩ := ih own1
    have h3 : OwnLe own own1 ∧ a.steps ≤ own1.getD (id, a.path) 0 := by
      rw [ho]
      split
      · refine ⟨fun k => ?_, ?_⟩
        · rw [Std.HashMap.getD_insert]
          split
          · next he => rw [beq_iff_eq] at he; subst he; omega
          · exact Nat.le_refl _
        · rw [Std.HashMap.getD_insert_self]; omega
      · exact ⟨fun _ => Nat.le_refl _, by omega⟩
    refine ⟨fun k => Nat.le_trans (h3.1 k) (h1 k), fun b hb => ?_⟩
    rcases List.mem_cons.mp hb with rfl | hb
    · exact Nat.le_trans h3.2 (h1 _)
    · exact h2 b hb

/-- What the definitions `ds` of a file leave. -/
structure DefsMean (T : Types) (own0 : Own) (D : FileSt) (ds : List Def) (st : Defined) : Prop where
  means : ∃ call, Means D call (callsOf ds) st.fns ∧ PatsOk D call (strOf D) st.defs
  rules : ∀ R ∈ st.rules, RuleMeans T D ds R
  grown : OwnLe own0 st.own
  covered : ∀ R ∈ st.rules, Covered st.own R

theorem RuleMeans.more {T : Types} {D' D'' : FileSt} {ds : List Def} {R : TRule} (h : RuleMeans T D' ds R) (hl : FileLe D' D'') (d : Def) : RuleMeans T D'' (ds ++ [d]) R := by
  obtain ⟨pre, t, r, env, D, h1, h2, h3, h4⟩ := h
  exact ⟨pre, t, r, env, D, h1.trans (List.prefix_append _ _), h2, h3.trans hl, h4⟩

theorem loadTypeRule_means {T : Types} {own0 : Own} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {k : Nat} {d : TypeDef} {ds : List Def} {st st' : Defined} {t t' : LoadSt FileSt}
    (h : DefsMean T own0 t.data ds st) (hr : loadTypeRule T u file skip ids k d st t = .ok st' t') : DefsMean T own0 t'.data (ds ++ [.type d]) st' := by
  have hcalls : callsOf (ds ++ [.type d]) = callsOf ds := callsOf_other ds fun _ _ _ _ h => by cases h
  have key : ∀ {t t' : LoadSt FileSt}, DefsMean T own0 t.data ds st → (match d.rule with
      | none => return st
      | some r => do
        let some id := ids.get? k | badRule u d.off "the type isn't resolved"
        let { names, fns, defs, taken, rules, pats, own } := st
        let R ← loadRule { unit := u, names, fns, pats := defs } T id d r
        let own := R.args.foldl (fun (own : Own) a => if a.steps > 0 then own.insert (id, a.path) (own.getD (id, a.path) 0 + a.steps) else own) own
        let closed := T.closed[id]!
        for e in r.examples do
          let got := decode T {} ⟨T.defs[id]!.root, closed - 1⟩ e.value {}
          tick (1 + decodeSteps got)
          match got with
          | .ok _ _ => pure ()
          | .error x _ => badRule u e.off s!"an example that is no value of the type: {x.reason} at {x.place}"
        return { names, fns, defs, taken, rules := rules.push { R with sets := #[] }, pats, own } : RM Defined) t = .ok st' t' →
      DefsMean T own0 t'.data (ds ++ [.type d]) st' := by
    intro t t' h hr
    obtain ⟨call, hM, hp⟩ := h.means
    cases hd : d.rule with
    | none =>
      simp only [hd] at hr
      obtain ⟨rfl, rfl⟩ := pure_ok hr
      exact ⟨⟨call, by rw [hcalls]; exact hM, hp⟩, fun R hR => (h.rules R hR).more (.refl _) _, h.grown, h.covered⟩
    | some r =>
      cases hi : ids.get? k with
      | none => simp only [hd, hi] at hr; cases hr
      | some id =>
        simp only [hd, hi] at hr
        obtain ⟨R, t1, hR, hr⟩ := bind_ok hr
        obtain ⟨_, t3, h3, hr⟩ := bind_ok hr
        obtain ⟨rfl, rfl⟩ := pure_ok hr
        obtain ⟨a1, a2, a3, a5, a4⟩ := loadRule_parts (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM hp hR
        have e3 : t3.data = t1.data := by
          rw [← Array.forIn_toList] at h3
          refine forIn_data (fun x b s r s' hr => ?_) _ _ _ _ _ h3
          obtain ⟨_, s1, k1, hr⟩ := bind_ok hr
          have e := tick_ok k1
          generalize decode T {} _ x.value {} = dec at hr
          cases dec with
          | ok _ _ => obtain ⟨_, rfl⟩ := pure_ok hr; exact e
          | error _ _ => exact (badRule_bind hr).elim
        rw [e3]
        have hown := own_fold id R.args.toList st.own
        rw [Array.foldl_toList] at hown
        refine ⟨⟨call, by rw [hcalls]; exact a1, fun q P hP ch hch => ?_⟩, fun R' hR' => ?_, fun k => Nat.le_trans (h.grown k) (hown.1 k), fun R' hR' => ?_⟩
        · obtain ⟨m, hm⟩ := hp q P hP ch hch
          exact ⟨m, hm.move a2 a1.file a1.sem (fun _ _ => rfl) fun i hi => strOf_le a2 hi⟩
        · rcases Array.mem_push.mp hR' with hR' | rfl
          · exact (h.rules R' hR').more a2 _
          · subst a5; exact ⟨ds, d, r, _, t1.data, List.prefix_rfl, hd, .refl _, ⟨a4.root, a4.apart, a4.tagSteps, a4.made⟩⟩
        · rcases Array.mem_push.mp hR' with hR' | rfl
          · exact fun a ha => Nat.le_trans (h.covered R' hR' a ha) (hown.1 _)
          · intro a ha
            dsimp only at ha ⊢
            rw [a5]; exact hown.2 a (Array.mem_toList_iff.mpr ha)
  unfold loadTypeRule at hr
  split at hr
  · split at hr
    · exact (badRule_bind hr).elim
    · exact key h hr
  · exact key h hr

theorem loadDef_means {T : Types} {own0 : Own} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {k : Nat} {d : Def} {ds : List Def} {st st' : Defined} {t t' : LoadSt FileSt}
    (h : DefsMean T own0 t.data ds st) (hr : loadDef T u file skip ids k d st t = .ok st' t') : DefsMean T own0 t'.data (ds ++ [d]) st' := by
  obtain ⟨call, hM, hp⟩ := h.means
  cases d with
  | chars n off items =>
    simp only [loadDef] at hr
    obtain ⟨S, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    rw [loadChars_data h1]
    exact ⟨⟨call, by rw [callsOf_other ds fun _ _ _ _ h => by cases h]; exact hM, hp⟩, fun R hR => (h.rules R hR).more (.refl _) _, h.grown, h.covered⟩
  | fn n off params body =>
    simp only [loadDef] at hr
    obtain ⟨i, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    obtain ⟨a1, call', a2, a3⟩ := loadFn_means (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM h1
    refine ⟨⟨call', a2, fun q P hP ch hch => ?_⟩, fun R hR => (h.rules R hR).more a1 _, h.grown, h.covered⟩
    obtain ⟨m, hm⟩ := hp q P hP ch hch
    exact ⟨m, hm.move a1 a2.file a2.sem a3 fun i hi => strOf_le a1 hi⟩
  | pat n off body conds =>
    simp only [loadDef] at hr
    obtain ⟨⟨P, use⟩, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    obtain ⟨a1, a2, a3, a4⟩ := loadPat_means (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM hp h1
    refine ⟨⟨call, by rw [callsOf_other ds fun _ _ _ _ h => by cases h]; exact a1, fun q P' hP ch hch => ?_⟩, fun R hR => (h.rules R hR).more a2 _, h.grown, h.covered⟩
    dsimp only at hP
    rw [Array.getElem?_push] at hP
    split at hP
    · cases hP; exact a4 ch hch
    · obtain ⟨m, hm⟩ := hp q P' hP ch hch
      exact ⟨m, hm.move a2 a1.file a1.sem (fun _ _ => rfl) fun i hi => strOf_le a2 hi⟩
  | type d => exact loadTypeRule_means h hr

theorem loadDefs_means {T : Types} {own0 : Own} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} : ∀ (ds pre : List Def) (k : Nat) (st st' : Defined) (t t' : LoadSt FileSt),
    DefsMean T own0 t.data pre st → loadDefs T u file skip ids ds k st t = .ok st' t' → DefsMean T own0 t'.data (pre ++ ds) st'
  | [], pre, k, st, st', t, t', h, hr => by
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    simpa using h
  | d :: ds, pre, k, st, st', t, t', h, hr => by
    unfold loadDefs at hr
    obtain ⟨_, t1, h1, hr⟩ := bind_ok hr
    rw [← tick_ok h1] at h
    have key : ∀ {taken : Std.HashSet String} {t : LoadSt FileSt}, t.data = t1.data → (loadDef T u file skip ids k d { st with taken := taken } >>= fun st =>
        loadDefs T u file skip ids ds (k + 1) st) t = .ok st' t' → DefsMean T own0 t'.data (pre ++ d :: ds) st' := by
      intro taken t ht hr
      obtain ⟨st1, t2, h2, hr⟩ := bind_ok hr
      rw [← ht] at h
      have h3 := loadDef_means (st := { st with taken := taken }) ⟨h.means, h.rules, h.grown, h.covered⟩ h2
      have h4 := loadDefs_means ds (pre ++ [d]) (k + 1) st1 st' _ _ h3 hr
      simpa using h4
    dsimp only at hr
    cases hn : d.named with
    | none => simp only [hn] at hr; exact key rfl hr
    | some x =>
      simp only [hn] at hr
      obtain ⟨_, t2, h2, hr2⟩ := bind_ok hr
      obtain ⟨_, rfl⟩ := need_same (by unfold need at h2; exact h2)
      exact key rfl hr2

/-- What the loading of the rules of a file makes, rule by rule; its tables start empty, as `loadUnits` starts each file. -/
theorem loadRules_parts {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {own own' : Own} {t t' : LoadSt FileSt} {rules : Array TRule} {pats : Array (String × Use)} (ht : t.data = {})
    (h : loadRules T u file skip ids own t = .ok (rules, pats, own') t') :
    OwnLe own own' ∧ (∀ R ∈ rules, Covered own' R) ∧ ∀ R ∈ rules, ∃ (pre : List Def) (d : TypeDef) (r : Rule) (env : Env) (D : FileSt), pre ++ [.type d] <+: file.defs.toList ∧ d.rule = some r ∧
      (∀ (i : Nat) S, D.psets[i]? = some S → R.sets[i]? = some S) ∧ RuleParts D env (callsOf pre) T R.d r R := by
  unfold loadRules at h
  obtain ⟨st, t1, h1, h⟩ := bind_ok h
  have h0 : DefsMean T own t.data [] { own } := by
    rw [ht]
    refine ⟨⟨fun _ _ => default, ⟨⟨⟨by simp, by simp, by simp⟩, by simp, by simp⟩, ⟨by simp, by simp⟩, ⟨by simp, by simp⟩⟩, fun q P hP => by simp at hP⟩, by simp, fun _ => Nat.le_refl _, by simp⟩
  have hd := loadDefs_means file.defs.toList [] 0 { own } st _ _ h0 h1
  obtain ⟨a, t2, h2, h4⟩ := bind_ok h
  obtain ⟨rfl, rfl⟩ := get_ok h2
  obtain ⟨_, _, _, h5⟩ := bind_ok h4
  obtain ⟨h3, -⟩ := pure_ok h5
  simp only [Prod.mk.injEq] at h3
  obtain ⟨rfl, rfl, rfl⟩ := h3
  rw [List.nil_append] at hd
  refine ⟨hd.grown, fun R hR => ?_, ?_⟩
  · obtain ⟨R', hR', rfl⟩ := Array.mem_map.mp hR; exact hd.covered R' hR'
  intro R hR
  obtain ⟨R', hR', rfl⟩ := Array.mem_map.mp hR
  obtain ⟨pre, d, r, env, D, g1, g2, g3, g4⟩ := hd.rules R' hR'
  exact ⟨pre, d, r, env, D, g1, g2, fun i S hS => g3.psets i S hS, ⟨g4.root, g4.apart, g4.tagSteps, g4.made⟩⟩

/--
**The rules of a file mean what is written** (rules.md §6.4, §7.2, §9.4).
For every type with a rule in a file whose rules load, each clause that runs
(`ClauseIn`) decides what its conditions say, with every function call written
out as the function's body with its arguments (`callsOf`, the functions
defined before the type); so sharing equal calls and operations, working out
what is made of literals, and leaving out what no condition needs change no
result. Its 64-bit check accepts a clause exactly when it accepts these
conditions. The tables start empty, as `loadUnits` starts each file.
-/
theorem loadRules_means {T : Types} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {own own' : Own} {t t' : LoadSt FileSt} {rules : Array TRule} {pats : Array (String × Use)} (ht : t.data = {})
    (h : loadRules T u file skip ids own t = .ok (rules, pats, own') t') :
    ∀ R ∈ rules, ∃ (pre : List Def) (d : TypeDef) (r : Rule) (env : Env) (D : FileSt), pre ++ [.type d] <+: file.defs.toList ∧ d.rule = some r ∧
      (∀ (i : Nat) S, D.psets[i]? = some S → R.sets[i]? = some S) ∧ ∀ c ∈ r.clauses, ClauseIn D env (callsOf pre) R c := by
  intro R hR
  obtain ⟨pre, d, r, env, D, h1, h2, h3, h4⟩ := (loadRules_parts ht h).2.2 R hR
  exact ⟨pre, d, r, env, D, h1, h2, h3, h4.means⟩

end

end Haus.Compiled
