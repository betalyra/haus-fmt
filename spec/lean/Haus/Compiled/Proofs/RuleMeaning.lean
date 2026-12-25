import Haus.Compiled.Proofs.Kinded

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
    rw [← g1] at hM ⊢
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
`ms` that isn't true, or none, in at most `sc.st.ops` steps and those of
`itemsChars`.
-/
def ClauseMeans (D : FileSt) (callN : String → List Inl → Inl) (sc : SClause) : Prop :=
  ∃ (names : List String) (ms : List MItem) (κ : String → Kind) (ι : String → Option Iv), (sc.clause.args sc.binds).length = names.length ∧
    ClauseWritten callN names sc.binds sc.clause ms ∧ (∀ (j : Nat) b, (sc.clause.args sc.binds)[j]? = some b → κ names[j]! = b.kind ∧ ι names[j]! = b.iv) ∧
    (∀ m ∈ ms, ∀ c ∈ m.caps, κ c.2.2 = (if c.2.1.isSome then .int else .text) ∧ ι c.2.2 = c.2.1) ∧
    (sc.st.P.unfit = none ↔ ∀ m ∈ ms, m.Fits κ ι) ∧
    ∀ {Ms : Array Matcher} {takes : (Nat → Nat) → Takes} {cl : RClause} {t1 t2 : LoadSt FileSt}, finish sc.st sc.out Ms sc.named takes t1 = .ok cl t2 →
      ∃ place : Nat → Nat, cl.takes = takes place ∧ cl.ops = sc.st.ops ∧ (∀ j, j < names.length → place sc.named[j]! < cl.init.size) ∧
        (∀ i j, i < names.length → j < names.length → place sc.named[i]! = place sc.named[j]! → i = j) ∧
        ∀ {sets : Array PSet}, (∀ (i : Nat) T, D.psets[i]? = some T → sets[i]? = some T) → ∀ (ρ : String → V) (vs : Array V),
          (∀ n, VOk D (ρ n) ∧ (ρ n).plain = ρ n) → MatchEnv ρ ms Ms.toList → vs.size = cl.init.size →
          (∀ j, j < names.length → vs[place sc.named[j]!]! = ρ names[j]!) →
          (∀ i, (∀ j, j < names.length → i ≠ place sc.named[j]!) → vs[i]! = cl.init[i]!) →
          ∃ lam n, (∀ j, j < names.length → lam (.arg j) = ρ names[j]!) ∧ Gives (cl.run sets vs) (mItems ρ ms Ms.toList) n ∧
            n ≤ sc.st.ops + itemsChars sc.st.P.vals (sc.st.P.sem D.psets lam) sc.out.toList Ms.toList

theorem sizeClause_means {env : Env} {callN : String → List Inl → Inl} {tdOff : Nat} {kc : KClause} {sc : SClause} {t t' : LoadSt FileSt} (ht : t.data = D)
    (hp : PatsOk D call str env.pats) (hk : KcOk D call str callN kc) (h : sizeClause env tdOff kc t = .ok sc t') :
    t'.data = D ∧ sc.clause = kc.clause ∧ (sc.unfit = none → sc.st.P.unfit = none) ∧ ClauseMeans D callN sc := by
  obtain ⟨names, κ, may, g1, g2, k1, k2, g3⟩ := hk
  have hsc : sc.clause = kc.clause ∧ sc.binds = kc.binds ∧ (sc.unfit = none → sc.st.P.unfit = none) := by
    unfold sizeClause at h
    dsimp only at h
    obtain ⟨sz, t1, _, h2⟩ := bind_ok h
    obtain ⟨rfl, _⟩ := pure_ok h2
    refine ⟨rfl, rfl, fun hu => ?_⟩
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
  obtain ⟨h1, ms, ι, h2, h3, h4, h6, h5⟩ := clause_ok (patsMean_of hp) ht h g1 hi.1 g2
  refine ⟨h1, e1, e3, names, ms, κ, ι, by rw [e1, e2]; exact g1, by rw [e1, e2]; exact hi.2 ms h2, by rw [e1, e2]; exact fun j b hb => ⟨k1 j b hb, h3 j b hb⟩, fun m hm c hc => ?_, h4, h5⟩
  obtain ⟨g4, it, g5, c', g6, g7, g8⟩ := h6 m hm c hc
  exact ⟨by rw [← g7, k2 it g5 c' g6, ← g8]; rfl, g4⟩

/-! ## A rule -/

theorem forIn_state {σ α β : Type} {f : α → β → M σ (ForInStep β)} (Inv : List α → β → LoadSt σ → Prop)
    (hf : ∀ pre a b s r s', Inv pre b s → f a b s = .ok r s' → ∃ b', r = .yield b' ∧ Inv (pre ++ [a]) b' s') :
    ∀ (l pre : List α) (b b' : β) (s s' : LoadSt σ), Inv pre b s → (forIn l b f : M σ β) s = .ok b' s' → Inv (pre ++ l) b' s'
  | [], pre, b, b', s, s', h, hr => by
    rw [List.forIn_nil] at hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    simpa using h
  | a :: l, pre, b, b', s, s', h, hr => by
    rw [List.forIn_cons] at hr
    obtain ⟨r, t, h1, hr⟩ := bind_ok hr
    obtain ⟨c, rfl, h2⟩ := hf pre a b s r t h h1
    have := forIn_state Inv hf l (pre ++ [a]) c b' t s' h2 hr
    simpa using this

/-- `forIn_state` from the start, for the elements of the list. -/
theorem forIn_mem {σ α β : Type} {f : α → β → M σ (ForInStep β)} {l : List α} (Inv : List α → β → LoadSt σ → Prop)
    (hf : ∀ pre a, a ∈ l → ∀ b s r s', Inv pre b s → f a b s = .ok r s' → ∃ b', r = .yield b' ∧ Inv (pre ++ [a]) b' s')
    {b b' : β} {s s' : LoadSt σ} (h : Inv [] b s) (hr : (forIn l b f : M σ β) s = .ok b' s') : Inv l b' s' := by
  have key : ∀ (l' pre : List α) (b : β) (s : LoadSt σ), (∀ a ∈ l', a ∈ l) → Inv pre b s → (forIn l' b f : M σ β) s = .ok b' s' → Inv (pre ++ l') b' s' := by
    intro l'
    induction l' with
    | nil => intro pre b s _ h hr; rw [List.forIn_nil] at hr; obtain ⟨rfl, rfl⟩ := pure_ok hr; simpa using h
    | cons a l' ih =>
      intro pre b s hm h hr
      rw [List.forIn_cons] at hr
      obtain ⟨r, t, h1, hr⟩ := bind_ok hr
      obtain ⟨c, rfl, h2⟩ := hf pre a (hm a List.mem_cons_self) b s r t h h1
      have := ih (pre ++ [a]) c t (fun x hx => hm x (List.mem_cons_of_mem _ hx)) h2 hr
      simpa using this
  simpa using key l [] b s (fun _ h => h) h hr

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
          generalize T.shapes[T.defs[e']!.root]! = sh at k2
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

set_option maxHeartbeats 1000000 in
theorem placeRule_apart {T : Types} {unit k : Nat} {td : TypeDef} {r : Rule} {t t' : LoadSt FileSt} {binds : Array (Array Bound)}
    (h : placeRule T unit k td r t = .ok binds t') : t'.data = t.data ∧ r.clauses.toList.Pairwise Apart := by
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
    obtain ⟨_, t1, h0, h⟩ := bind_ok h
    obtain ⟨st, t2, h1, h⟩ := bind_ok h
    obtain ⟨rfl, rfl⟩ := pure_ok h
    have e0 : t1.data = t.data := by
      rw [← Array.forIn_toList] at h0
      refine forIn_data (fun a b s r s' hr => ?_) _ _ _ _ _ h0
      obtain ⟨_, s1, k1, k2⟩ := bind_ok hr
      split at k2 <;> (obtain ⟨_, rfl⟩ := pure_ok k2; exact tick_ok k1)
    rw [← Array.forIn_toList] at h1
    have := forIn_state (Inv := fun pre (st : Std.HashSet String × Bool × Array (Array Bound)) (s : LoadSt FileSt) => s.data = t1.data ∧ pre.Pairwise Apart ∧
      (∀ b cs o, Clause.case b cs o ∈ pre → st.1.contains b.tag = true) ∧ ∀ p m o, Clause.tag p m o ∈ pre → st.2.1 = true) ?_ _ [] _ _ _ _ ⟨rfl, .nil, by simp, by simp⟩ h1
    · exact ⟨this.1.trans e0, by simpa using this.2.1⟩
    · intro pre c st s r s' ⟨i1, i2, i3, i4⟩ hr
      obtain ⟨_, s1, k1, hr⟩ := bind_ok hr
      have e1 := (tick_ok k1).trans i1
      cases c with
      | case b conds off =>
        obtain ⟨hc, hr⟩ := guard_ok hr
        generalize Std.HashMap.get? _ b.tag = a at hr
        cases a with
        | none => exact (badRule_bind hr).elim
        | some args =>
          obtain ⟨_, s2, k2, hr⟩ := bind_ok hr
          obtain ⟨rfl, rfl⟩ := pure_ok hr
          refine ⟨_, rfl, (bindersOf_data _ k2).trans e1, List.pairwise_append.mpr ⟨i2, by simp, fun x hx y hy => ?_⟩, fun b' cs o hm => ?_, fun p m o hm => ?_⟩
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
      | tag p msg off =>
        obtain ⟨hc, hr⟩ := guard_ok hr
        obtain ⟨rfl, rfl⟩ := pure_ok hr
        refine ⟨_, rfl, e1, List.pairwise_append.mpr ⟨i2, by simp, fun x hx y hy => ?_⟩, fun b' cs o hm => ?_, fun _ _ _ _ => rfl⟩
        · rw [List.mem_singleton] at hy; subst hy
          cases x with
          | case _ _ _ => trivial
          | tag p' m' o' => exact hc (i4 p' m' o' hx)
        · rcases List.mem_append.mp hm with hm | hm
          · exact i3 b' cs o hm
          · rw [List.mem_singleton] at hm; cases hm
  | .param _ | .prim _ | .wrap _ _ | .result _ _ | .named _ _ | .record _ _ =>
    simp only [hn] at h; cases h

/--
The clause `c` of a rule that has loaded: `cl` is what runs for it, made by
`finish` of a clause that means what is written (`ClauseMeans`) and passes
the 64-bit check, with the matchers of its patterns (`patClause`).
-/
def ClauseIn (D : FileSt) (env : Env) (callN : String → List Inl → Inl) (R : TRule) (c : Clause) : Prop :=
  ∃ (sc : SClause) (Ms : Array Matcher) (steps : Std.HashMap Nat Nat) (widths : Array Nat) (takes : (Nat → Nat) → Takes) (cl : RClause) (t1 t2 t3 : LoadSt FileSt),
    sc.clause = c ∧ ClauseMeans D callN sc ∧ sc.st.P.unfit = none ∧ patClause env sc t1 = .ok (Ms, steps, widths) t2 ∧
    finish sc.st sc.out Ms sc.named takes t2 = .ok cl t3 ∧
    match c with
    | .tag _ _ _ => R.tag = some cl
    | .case b _ _ => R.cases[b.tag]? = some cl ∧ takes = fun place => (takesOf (fun i => place sc.named[i]!) (2 ^ 21) b.subs 0 0).1

theorem patClause_data {env : Env} {sc : SClause} {r : Array Matcher × Std.HashMap Nat Nat × Array Nat} {t t' : LoadSt FileSt}
    (h : patClause env sc t = .ok r t') : t'.data = t.data := by
  unfold patClause at h
  dsimp only at h
  obtain ⟨⟨a, b, c⟩, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
  obtain ⟨_, rfl⟩ := pure_ok h4
  have e1 : t1.data = t.data := by
    rw [← Array.forIn_toList] at h1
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
  have e2 : t2.data = t1.data := by
    have key : ∀ {β : Type} {l : List (Nat × Nat)} {f : Nat × Nat → PUnit → RM (ForInStep PUnit)} {b b' : PUnit} {s s' : LoadSt FileSt},
        (∀ a b s r s', f a b s = .ok r s' → s'.data = s.data) → (forIn l b f : RM PUnit) s = .ok b' s' → s'.data = s.data := by
      intro β l f b b' s s' hf h; exact forIn_data hf _ _ _ _ _ h
    rw [Std.HashMap.forIn_eq_forIn_toList] at h3
    refine key (β := Unit) (fun a b s r s' hr => ?_) h3
    obtain ⟨_, rfl⟩ := pure_ok (tooLarge_ite hr); rfl
  exact e2.trans e1

theorem finish_data {c : CSt} {items : Array CItem'} {Ms : Array Matcher} {named : Array Nat} {takes : (Nat → Nat) → Takes} {cl : RClause} {t t' : LoadSt FileSt}
    (h : finish c items Ms named takes t = .ok cl t') : t'.data = t.data := by
  unfold finish at h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok h2; exact tick_ok h1

/-- **The rule of a type means what is written**: each of its clauses does (`ClauseIn`). -/
theorem loadRule_means {env : Env} {callN : String → List Inl → Inl} {T : Types} {k : Nat} {td : TypeDef} {r : Rule} {R : TRule} {t t' : LoadSt FileSt}
    (hM : Means t.data call callN env.fns) (hp : PatsOk t.data call (strOf t.data) env.pats) (h : loadRule env T k td r t = .ok R t') :
    Means t'.data call callN env.fns ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ ∀ c ∈ r.clauses, ClauseIn t'.data env callN R c := by
  unfold loadRule at h
  dsimp only at h
  obtain ⟨binds, t1, h1, h⟩ := bind_ok h
  obtain ⟨e1, hap⟩ := placeRule_apart h1
  have hsz := placeRule_size h1
  obtain ⟨kinded, t2, h2, h⟩ := bind_ok h
  obtain ⟨_, t3, h3, h⟩ := bind_ok h
  obtain ⟨_, t4, h4, h⟩ := bind_ok h
  obtain ⟨compiled, t5, h5, h⟩ := bind_ok h
  replace h := tooLarge_ite h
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
  have hcl : kinded.toList.map (·.clause) = r.clauses.toList := by
    have := congrArg (List.map Prod.fst) m4
    rw [List.map_map] at this
    rw [show (fun kc : KClause => kc.clause) = Prod.fst ∘ fun kc => (kc.clause, kc.binds) from rfl, this, List.nil_append, Array.toList_zip,
      List.map_fst_zip (by simp [hsz])]
  -- Sizes: each clause compiled, the tables as they are.
  rw [← Array.forIn_toList] at h5
  have k5 := forIn_mem (Inv := fun pre (cs : Array SClause) (s : LoadSt FileSt) => s.data = t2.data ∧ cs.toList.map (·.clause) = pre.map (·.clause) ∧
      ∀ sc ∈ cs, (sc.unfit = none → sc.st.P.unfit = none) ∧ ClauseMeans t2.data callN sc) (fun pre kc hkc cs s x s' ⟨i1, i2, i3⟩ hr => by
    obtain ⟨sc, s1, k1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    obtain ⟨a1, a2, a3, a4⟩ := sizeClause_means i1 hp2 (m5 kc (Array.mem_toList_iff.mp hkc)) k1
    refine ⟨_, rfl, a1, by simp [i2, a2], fun sc' hsc => ?_⟩
    rcases Array.mem_push.mp hsc with hsc | rfl
    · exact i3 sc' hsc
    · exact ⟨a3, a4⟩) ⟨e4, rfl, by simp⟩ h5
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
    obtain ⟨⟨rule, widths⟩, t6, h6, h⟩ := bind_ok h
    obtain ⟨rfl, rfl⟩ := pure_ok h
    rw [← Array.forIn_toList] at h6
    -- What runs for each clause, two never for the same.
    have k6 := forIn_mem (Inv := fun pre (st : TRule × Array Nat) (s : LoadSt FileSt) => s.data = t2.data ∧
        ((pre.map (·.clause)).Pairwise Apart → ∀ sc ∈ pre, ClauseIn t2.data env callN st.1 sc.clause)) (fun pre sc hsc st s x s' ⟨i1, i2⟩ hr => by
      obtain ⟨⟨Ms, steps, ws⟩, s1, k1, hr⟩ := bind_ok hr
      have g1 := (patClause_data k1).trans i1
      obtain ⟨g2, g3⟩ := n3 sc (Array.mem_toList_iff.mp hsc)
      have g4 := g2 (hunf sc (Array.mem_toList_iff.mp hsc))
      dsimp only at hr
      cases hc : sc.clause with
      | tag p msg off =>
        rw [hc] at hr
        obtain ⟨cl, s2, k2, hr⟩ := bind_ok hr
        obtain ⟨rfl, rfl⟩ := pure_ok hr
        refine ⟨_, rfl, (finish_data k2).trans g1, fun hpw sc' hsc' => ?_⟩
        rw [List.map_append] at hpw
        obtain ⟨p1, _, p3⟩ := List.pairwise_append.mp hpw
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
        refine ⟨_, rfl, (finish_data k2).trans g1, fun hpw sc' hsc' => ?_⟩
        rw [List.map_append] at hpw
        obtain ⟨p1, _, p3⟩ := List.pairwise_append.mp hpw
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
          exact ⟨sc', Ms, steps, ws, _, cl, _, _, _, hc, g3, g4, k1, k2, by simp, rfl⟩) ⟨n1, fun _ => by simp⟩ h6
    obtain ⟨o1, o2⟩ := k6
    rw [o1]
    refine ⟨m1, m2, m3, fun c hc => ?_⟩
    have hc' : c ∈ compiled.toList.map (·.clause) := by rw [n2]; exact Array.mem_toList_iff.mpr hc
    obtain ⟨sc, hsc, rfl⟩ := List.mem_map.mp hc'
    exact o2 (by rw [n2]; exact hap) sc hsc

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
them, and each clause of its rule means what is written, the functions being
those defined before it. `D` are the tables of the file when it was loaded.
-/
def RuleMeans (D' : FileSt) (ds : List Def) (R : TRule) : Prop :=
  ∃ (pre : List Def) (d : TypeDef) (r : Rule) (env : Env) (D : FileSt), pre ++ [.type d] <+: ds ∧ d.rule = some r ∧ FileLe D D' ∧
    ∀ c ∈ r.clauses, ClauseIn D env (callsOf pre) R c

/-- What the definitions `ds` of a file leave. -/
structure DefsMean (D : FileSt) (ds : List Def) (st : Defined) : Prop where
  means : ∃ call, Means D call (callsOf ds) st.fns ∧ PatsOk D call (strOf D) st.defs
  rules : ∀ R ∈ st.rules, RuleMeans D ds R

theorem RuleMeans.more {D' D'' : FileSt} {ds : List Def} {R : TRule} (h : RuleMeans D' ds R) (hl : FileLe D' D'') (d : Def) : RuleMeans D'' (ds ++ [d]) R := by
  obtain ⟨pre, t, r, env, D, h1, h2, h3, h4⟩ := h
  exact ⟨pre, t, r, env, D, h1.trans (List.prefix_append _ _), h2, h3.trans hl, h4⟩

theorem loadTypeRule_means {T : Types} {std : Thunk StdRules} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {k : Nat} {d : TypeDef} {ds : List Def} {st st' : Defined} {t t' : LoadSt FileSt}
    (h : DefsMean t.data ds st) (hr : loadTypeRule T std u file skip ids k d st t = .ok st' t') : DefsMean t'.data (ds ++ [.type d]) st' := by
  have hcalls : callsOf (ds ++ [.type d]) = callsOf ds := callsOf_other ds fun _ _ _ _ h => by cases h
  have key : ∀ {t t' : LoadSt FileSt}, DefsMean t.data ds st → (match d.rule with
      | none => return st
      | some r => do
        let some id := ids.get? k | badRule u d.off "the type isn't resolved"
        let { names, fns, defs, taken, rules, pats, own } := st
        let R ← loadRule { unit := u, names, fns, pats := defs } T id d r
        let own := R.args.foldl (fun (own : Own) a => if a.steps > 0 then own.insert (id, a.path) a.steps else own) own
        stepsOk T own (if R.args.any (·.through.contains none) then uuidSteps std else 0) R r.off
        let closed := T.closed[id]!
        for e in r.examples do
          tick
          match decode T {} ⟨T.defs[id]!.root, closed - 1⟩ e.value {} with
          | .ok _ _ => pure ()
          | .error x _ => badRule u e.off s!"an example that is no value of the type: {x.reason} at {x.place}"
        return { names, fns, defs, taken, rules := rules.push { R with sets := #[] }, pats, own } : RM Defined) t = .ok st' t' →
      DefsMean t'.data (ds ++ [.type d]) st' := by
    intro t t' h hr
    obtain ⟨call, hM, hp⟩ := h.means
    cases hd : d.rule with
    | none =>
      simp only [hd] at hr
      obtain ⟨rfl, rfl⟩ := pure_ok hr
      exact ⟨⟨call, by rw [hcalls]; exact hM, hp⟩, fun R hR => (h.rules R hR).more (.refl _) _⟩
    | some r =>
      cases hi : ids.get? k with
      | none => simp only [hd, hi] at hr; cases hr
      | some id =>
        simp only [hd, hi] at hr
        obtain ⟨R, t1, hR, hr⟩ := bind_ok hr
        obtain ⟨_, t2, h2, hr⟩ := bind_ok hr
        obtain ⟨_, t3, h3, hr⟩ := bind_ok hr
        obtain ⟨rfl, rfl⟩ := pure_ok hr
        obtain ⟨a1, a2, a3, a4⟩ := loadRule_means (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM hp hR
        have e3 : t3.data = t1.data := by
          refine Eq.trans ?_ (stepsOk_data h2)
          rw [← Array.forIn_toList] at h3
          refine forIn_data (fun x b s r s' hr => ?_) _ _ _ _ _ h3
          obtain ⟨_, s1, k1, hr⟩ := bind_ok hr
          have e := tick_ok k1
          generalize decode T {} _ x.value {} = dec at hr
          cases dec with
          | ok _ _ => obtain ⟨_, rfl⟩ := pure_ok hr; exact e
          | error _ _ => exact (badRule_bind hr).elim
        rw [e3]
        refine ⟨⟨call, by rw [hcalls]; exact a1, fun q P hP ch hch => ?_⟩, fun R' hR' => ?_⟩
        · obtain ⟨m, hm⟩ := hp q P hP ch hch
          exact ⟨m, hm.move a2 a1.file a1.sem (fun _ _ => rfl) fun i hi => strOf_le a2 hi⟩
        · rcases Array.mem_push.mp hR' with hR' | rfl
          · exact (h.rules R' hR').more a2 _
          · exact ⟨ds, d, r, _, t1.data, List.prefix_rfl, hd, .refl _, a4⟩
  unfold loadTypeRule at hr
  split at hr
  · split at hr
    · exact (badRule_bind hr).elim
    · exact key h hr
  · exact key h hr

theorem loadDef_means {T : Types} {std : Thunk StdRules} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {k : Nat} {d : Def} {ds : List Def} {st st' : Defined} {t t' : LoadSt FileSt}
    (h : DefsMean t.data ds st) (hr : loadDef T std u file skip ids k d st t = .ok st' t') : DefsMean t'.data (ds ++ [d]) st' := by
  obtain ⟨call, hM, hp⟩ := h.means
  cases d with
  | chars n off items =>
    simp only [loadDef] at hr
    obtain ⟨S, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    rw [loadChars_data h1]
    exact ⟨⟨call, by rw [callsOf_other ds fun _ _ _ _ h => by cases h]; exact hM, hp⟩, fun R hR => (h.rules R hR).more (.refl _) _⟩
  | fn n off params body =>
    simp only [loadDef] at hr
    obtain ⟨i, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    obtain ⟨a1, call', a2, a3⟩ := loadFn_means (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM h1
    refine ⟨⟨call', a2, fun q P hP ch hch => ?_⟩, fun R hR => (h.rules R hR).more a1 _⟩
    obtain ⟨m, hm⟩ := hp q P hP ch hch
    exact ⟨m, hm.move a1 a2.file a2.sem a3 fun i hi => strOf_le a1 hi⟩
  | pat n off body conds =>
    simp only [loadDef] at hr
    obtain ⟨⟨P, use⟩, t1, h1, hr⟩ := bind_ok hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    obtain ⟨a1, a2, a3, a4⟩ := loadPat_means (env := { unit := u, names := st.names, fns := st.fns, pats := st.defs }) hM hp h1
    refine ⟨⟨call, by rw [callsOf_other ds fun _ _ _ _ h => by cases h]; exact a1, fun q P' hP ch hch => ?_⟩, fun R hR => (h.rules R hR).more a2 _⟩
    dsimp only at hP
    rw [Array.getElem?_push] at hP
    split at hP
    · cases hP; exact a4 ch hch
    · obtain ⟨m, hm⟩ := hp q P' hP ch hch
      exact ⟨m, hm.move a2 a1.file a1.sem (fun _ _ => rfl) fun i hi => strOf_le a2 hi⟩
  | type d => exact loadTypeRule_means h hr

theorem loadDefs_means {T : Types} {std : Thunk StdRules} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} : ∀ (ds pre : List Def) (k : Nat) (st st' : Defined) (t t' : LoadSt FileSt),
    DefsMean t.data pre st → loadDefs T std u file skip ids ds k st t = .ok st' t' → DefsMean t'.data (pre ++ ds) st'
  | [], pre, k, st, st', t, t', h, hr => by
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    simpa using h
  | d :: ds, pre, k, st, st', t, t', h, hr => by
    unfold loadDefs at hr
    obtain ⟨_, t1, h1, hr⟩ := bind_ok hr
    rw [← tick_ok h1] at h
    have key : ∀ {taken : Std.HashSet String} {t : LoadSt FileSt}, t.data = t1.data → (loadDef T std u file skip ids k d { st with taken := taken } >>= fun st =>
        loadDefs T std u file skip ids ds (k + 1) st) t = .ok st' t' → DefsMean t'.data (pre ++ d :: ds) st' := by
      intro taken t ht hr
      obtain ⟨st1, t2, h2, hr⟩ := bind_ok hr
      rw [← ht] at h
      have h3 := loadDef_means (st := { st with taken := taken }) ⟨h.means, h.rules⟩ h2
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
theorem loadRules_means {T : Types} {std : Thunk StdRules} {u : Nat} {file : File} {skip : Std.HashSet Nat}
    {ids : Std.HashMap Nat Nat} {own own' : Own} {t t' : LoadSt FileSt} {rules : Array TRule} {pats : Array (String × Use)} (ht : t.data = {})
    (h : loadRules T std u file skip ids own t = .ok (rules, pats, own') t') :
    ∀ R ∈ rules, ∃ (pre : List Def) (d : TypeDef) (r : Rule) (env : Env) (D : FileSt), pre ++ [.type d] <+: file.defs.toList ∧ d.rule = some r ∧
      (∀ (i : Nat) S, D.psets[i]? = some S → R.sets[i]? = some S) ∧ ∀ c ∈ r.clauses, ClauseIn D env (callsOf pre) R c := by
  unfold loadRules at h
  obtain ⟨st, t1, h1, h⟩ := bind_ok h
  have h0 : DefsMean t.data [] { own } := by
    rw [ht]
    refine ⟨⟨fun _ _ => default, ⟨⟨⟨by simp, by simp, by simp⟩, by simp, by simp⟩, ⟨by simp, by simp⟩, ⟨by simp, by simp⟩⟩, fun q P hP => by simp at hP⟩, by simp⟩
  have hd := loadDefs_means file.defs.toList [] 0 { own } st _ _ h0 h1
  obtain ⟨a, t2, h2, h4⟩ := bind_ok h
  obtain ⟨rfl, rfl⟩ := get_ok h2
  obtain ⟨_, _, _, h5⟩ := bind_ok h4
  obtain ⟨h3, -⟩ := pure_ok h5
  simp only [Prod.mk.injEq] at h3
  obtain ⟨rfl, rfl, -⟩ := h3
  rw [List.nil_append] at hd
  intro R hR
  obtain ⟨R', hR', rfl⟩ := Array.mem_map.mp hR
  obtain ⟨pre, d, r, env, D, g1, g2, g3, g4⟩ := hd.rules R' hR'
  exact ⟨pre, d, r, env, D, g1, g2, fun i S hS => g3.psets i S hS, g4⟩

end

end Haus.Compiled
