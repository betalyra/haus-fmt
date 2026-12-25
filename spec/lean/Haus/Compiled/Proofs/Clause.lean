import Haus.Compiled.Proofs.Conditions

/-!
# A clause, loaded and run (rules.md §7.2, §9.1)

`clause_ok`: a clause that `sizeClause` compiled and `finish` renumbered,
run on the values of its arguments, decides what its conditions mean with
their calls written out (`mItems`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Compiling it -/

theorem sizeItems_sized {D : FileSt} {env : Env} {isTag : Bool} {tdOff : Nat} : ∀ {its : List KItem} {sz sz' : SizeSt} {t t' : LoadSt FileSt}, t.data = D →
    sizeItems env isTag tdOff its sz t = .ok sz' t' → t'.data = D ∧ ∃ b, Sized D env its sz sz' b := by
  intro its
  induction its with
  | nil => intro sz sz' t t' ht h; obtain ⟨rfl, rfl⟩ := pure_ok h; exact ⟨ht, [], rfl, rfl⟩
  | cons it its ih =>
    intro sz sz' t t' ht h
    unfold sizeItems at h
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    obtain ⟨sz1, t2, h3, h4⟩ := bind_ok h2
    have h5 := tooLarge_ite h4
    have e1 := (tick_ok h1).trans ht
    -- The state of the tables after the condition, whatever follows.
    obtain ⟨e2, _⟩ := sizeItem_sized (its := []) (sz' := sz1) (b' := []) e1 h3 ⟨rfl, rfl⟩
    obtain ⟨e3, b, h6⟩ := ih e2 h5
    exact ⟨e3, (sizeItem_sized e1 h3 h6).2⟩

section
variable {D : FileSt}

/-- The arguments' values: the i-th is the i-th argument. -/
theorem argVals_ok : ∀ (bs : List Bound) (i : Nat) {P P' : Prog} {vs vs' : Array Nat}, ProgOk D P → (∀ v k, v < P.vals.size → P.vals[v]!.key = k → ∃ j, k = .arg j ∧ j < i) →
    argVals bs i P vs = (vs', P') → ProgOk D P' ∧ P.Le P' ∧ P'.unfit = P.unfit ∧ (∀ v k, v < P'.vals.size → P'.vals[v]!.key = k → ∃ j, k = .arg j ∧ j < i + bs.length) ∧
      ∃ new, vs'.toList = vs.toList ++ new ∧ new.length = bs.length ∧ ∀ (j : Nat) b, bs[j]? = some b → ∃ v w, new[j]? = some v ∧ P'.vals[v]? = some w ∧
        w.key = .arg (i + j) ∧ w.iv = b.iv ∧ w.origin = if b.reads then some (i + j) else none := by
  intro bs
  induction bs with
  | nil => intro i P P' vs vs' h hk hc; cases hc; exact ⟨h, .refl _, rfl, hk, [], by simp, rfl, by simp⟩
  | cons b bs ih =>
    intro i P P' vs vs' h hk hc
    unfold argVals at hc
    cases ha : P.add { key := .arg i, iv := b.iv, origin := if b.reads then some i else none, u64 := b.kind == .cmp .uint64 } with
    | mk v1 P1 =>
    rw [ha] at hc
    dsimp only at hc
    have hnew : P.ids[Key.arg i]? = none := by
      cases hi : P.ids[Key.arg i]? with
      | none => rfl
      | some u =>
        obtain ⟨w, h1, h2⟩ := (h.ids _ _).mp hi
        obtain ⟨j, h3, h4⟩ := hk u _ (lt_of_getElem? h1) rfl
        rw [getElem!_of_getElem? h1, h2] at h3; cases h3; omega
    obtain ⟨g1, g2, g3, w, g4, g5, g6⟩ := add_prog h (v := { key := .arg i, iv := b.iv, origin := if b.reads then some i else none, u64 := b.kind == .cmp .uint64 })
      (fun _ => by unfold InfoOk; rfl) (fun _ o ho => by cases ho) ha
    have hw := g6 hnew
    subst hw
    have hk1 : ∀ v k, v < P1.vals.size → P1.vals[v]!.key = k → ∃ j, k = .arg j ∧ j < i + 1 := by
      intro v k hv hvk
      by_cases hv' : v < P.vals.size
      · rw [g2.get hv'] at hvk; obtain ⟨j, h1, h2⟩ := hk v k hv' hvk; exact ⟨j, h1, by omega⟩
      · unfold Prog.add at ha
        rw [Std.HashMap.get?_eq_getElem?, hnew] at ha
        cases ha
        have : v = P.vals.size := by simp at hv; omega
        subst this
        rw [show (P.vals.push _)[P.vals.size]! = _ from getElem!_push_eq] at hvk
        exact ⟨i, hvk.symm, by omega⟩
    obtain ⟨k1, k2, k3, k4, new, k5, k6, k7⟩ := ih (i + 1) g1 hk1 hc
    refine ⟨k1, g2.trans k2, k3.trans g3, fun v k hv hvk => ?_, v1 :: new, by rw [k5]; simp, by simp [k6], fun j b' hj => ?_⟩
    · obtain ⟨j, h1, h2⟩ := k4 v k hv hvk; exact ⟨j, h1, by rw [List.length_cons]; omega⟩
    · cases j with
      | zero => simp only [List.getElem?_cons_zero, Option.some.injEq] at hj; subst hj; exact ⟨v1, _, rfl, k2.2 _ _ g4, rfl, rfl, rfl⟩
      | succ j =>
        simp only [List.getElem?_cons_succ] at hj
        obtain ⟨v, w, l1, l2, l3, l4, l5⟩ := k7 j b' hj
        have e : i + 1 + j = i + (j + 1) := by omega
        rw [e] at l3 l5
        exact ⟨v, w, by simpa using l1, l2, l3, l4, l5⟩

theorem progOk_empty : ProgOk D {} := by
  refine ⟨fun k i => ?_, fun i v h => by simp at h, fun _ i v o h => by simp at h⟩
  simp

/-! ## The captures of uses -/

/-- What the captures of the uses of a clause took, by their numbers; `av` gives the text of each match. -/
def useVals (P : Prog) (av : Nat → V) : List CItem' → List Matcher → List (Nat × V)
  | [], _ => []
  | .expr _ _ _ :: its, ms => useVals P av its ms
  | .is arg _ _ checks _ _ :: its, ms => (match av arg with
      | .text s _ => match ((ms.headD default).run s.toList).1 with
        | some at_ => checks.toList.flatMap fun | .range _ _ _ => [] | .conds u => u.caps.toList.map fun c => (capNo P c, capVal s.toList.toArray at_ c.1 c.2.1)
        | none => []
      | _ => []) ++ useVals P av its ms.tail

theorem lookup_of_nodup {l : List (Nat × V)} (h : (l.map (·.1)).Nodup) {k : Nat} {v : V} (hm : (k, v) ∈ l) : l.lookup k = some v := by
  induction l with
  | nil => cases hm
  | cons x l ih =>
    rw [List.map_cons, List.nodup_cons] at h
    rw [List.lookup_cons]
    rcases List.mem_cons.mp hm with rfl | hm
    · simp
    · have : k ≠ x.1 := fun he => h.1 (he ▸ List.mem_map.mpr ⟨_, hm, rfl⟩)
      rw [beq_eq_false_iff_ne.mpr this]; exact ih h.2 hm

theorem useVals_keys (P : Prog) (av : Nat → V) : ∀ (its : List CItem') (ms : List Matcher),
    ((useVals P av its ms).map (·.1)).Sublist (its.flatMap (itemNos P)) := by
  intro its
  induction its with
  | nil => intro ms; exact List.Sublist.refl _
  | cons it its ih =>
    intro ms
    cases it with
    | expr _ _ _ => simpa only [useVals, List.flatMap_cons, itemNos, List.nil_append] using ih ms
    | is arg B bound checks caps msg =>
      simp only [useVals, List.map_append, List.flatMap_cons, itemNos]
      refine List.Sublist.append (List.Sublist.trans ?_ (List.sublist_append_right _ _)) (ih _)
      have e : ∀ (l : List UCheck) (w : Array Char) (at_ : Array (Option Nat)), (l.flatMap fun | .range _ _ _ => [] | .conds u => u.caps.toList.map fun c => (capNo P c, capVal w at_ c.1 c.2.1)).map (·.1) = useNos P l := by
        intro l w at_
        induction l with
        | nil => rfl
        | cons c l ih =>
          simp only [useNos, List.flatMap_cons, List.map_append] at ih ⊢
          rw [ih]
          cases c with
          | range _ _ _ => rfl
          | conds u => simp only [List.map_map]; rfl
      cases av arg with
      | text s len =>
        dsimp only
        cases ((ms.headD default).run s.toList).1 with
        | none => exact List.nil_sublist _
        | some at_ => dsimp only; rw [e]; exact List.Sublist.refl _
      | _ => exact List.nil_sublist _

/-- The captures of every use can be given at once: each has a number of its own. -/
theorem uses_exist {P : Prog} (hP : ProgOk D P) {Lf : Key → Prop} {lam : Key → V} {av : Nat → V} : ∀ {its : List CItem'} {ms : List Matcher} {s : Array Bool} {L : Key → Prop},
    ItemsFacts P Lf L s its → (∀ a, ArgOf P Lf a → (P.sem D.psets lam)[a]! = av a) → (∀ k, L k → Lf k ∨ ∃ i, k = .cap i) →
    (∀ i v, (i, v) ∈ useVals P av its ms → ¬ Lf (.cap i) → lam (.cap i) = v) → UsesAre (P.sem D.psets lam) its ms := by
  intro its
  induction its with
  | nil => intro ms s L _ _ _ _; trivial
  | cons it its ih =>
    intro ms s L F ha hL hl
    cases it with
    | expr r floats msg =>
      obtain ⟨_, _, _, s1, _, F2⟩ := F
      exact ih F2 ha hL hl
    | is arg B bound checks caps msg =>
      obtain ⟨harg, hcv, s1, F1, F2⟩ := F
      refine ⟨fun t len at_ n h1 h2 u hu c hc => ?_, ih F2 ha (fun k hk => ?_) fun i v hm hn => hl i v (List.mem_append_right _ hm) hn⟩
      · have hargf : ArgOf P Lf arg := by
          obtain ⟨g1, i, g2, g3⟩ := harg
          rcases hL _ g3 with h | ⟨_, h⟩
          · exact ⟨g1, i, g2, h⟩
          · cases h
        have hav := ha arg hargf
        rw [h1] at hav
        -- The facts of this use.
        have key : ∀ {chs : List UCheck} {s s' : Array Bool}, ChecksFacts P Lf s chs s' → UCheck.conds u ∈ chs → CapVals P u.caps ∧ ∀ k, Lf k → ¬ capKeys P u.caps k := by
          intro chs
          induction chs with
          | nil => intro s s' _ h; cases h
          | cons ch chs ih =>
            intro s s' F h
            cases ch with
            | range _ _ _ => exact ih F (by simpa using h)
            | conds u' =>
              obtain ⟨g1, g2, _, _, _, g3⟩ := F
              rcases List.mem_cons.mp h with h | h
              · cases h; exact ⟨g1, g2⟩
              · exact ih g3 h
        obtain ⟨g1, g2⟩ := key F1 (Array.mem_toList_iff.mpr hu)
        obtain ⟨g3, i, g4⟩ := g1 c hc
        have hno : capNo P c = i := by rw [capNo, g4]
        rw [sem_leaf hP lam g3 g4 (.inr ⟨i, rfl⟩)]
        refine hl i _ (List.mem_append_left _ ?_) fun hf => g2 _ hf ⟨c, hc, g4.symm⟩
        rw [← hav]
        dsimp only
        rw [h2]
        refine List.mem_flatMap.mpr ⟨_, Array.mem_toList_iff.mpr hu, ?_⟩
        exact List.mem_map.mpr ⟨c, Array.mem_toList_iff.mpr hc, by rw [hno]⟩
      · rcases hk with hk | ⟨c, hc, rfl⟩
        · exact hL k hk
        · obtain ⟨_, i, g4⟩ := hcv c hc; exact .inr ⟨i, g4⟩

/-! ## Whose characters a value has (rules.md §7.5) -/

/-- The characters of the argument that the characters of the value `v` come from; `L` gives those of each argument. -/
def orgLen (P : Prog) (L : Nat → Nat) (v : Nat) : Nat := (P.vals[v]!.origin).elim 0 L

/-- `ρ` gives each capture no more characters than the text it is taken from has, and an integer one none. -/
def CapsText (ρ : String → V) (ms : List MItem) : Prop :=
  ∀ arg bd chs caps msg, MItem.is arg bd chs caps msg ∈ ms → ∀ t iv n, (t, iv, n) ∈ caps → (ρ n).chars ≤ if iv.isSome then 0 else (ρ arg).chars

theorem capVal_chars (s : String) (at_ : Array (Option Nat)) (t : Nat) (i : Bool) :
    (capVal s.toList.toArray at_ t i).chars ≤ if i then 0 else s.length := by
  unfold capVal
  split
  · dsimp only
    cases i
    · simp only [Bool.false_eq_true, ↓reduceIte, V.chars, Array.length_toList, Array.size_extract, List.size_toArray, String.length_toList]
      omega
    · simp [V.chars]
  · simp [V.chars]

/-- What a capture of a use took is a text of the argument it was matched with, or an integer. -/
theorem useVals_chars {P : Prog} {av : Nat → V} {slots : Array Nat} {nA : Nat} (hav : ∀ a, VOk D (av a)) :
    ∀ {its : List CItem'} {ms : List Matcher} {i : Nat} {v : V}, ItemsOrg P slots nA its → (i, v) ∈ useVals P av its ms →
      ∃ (a u : Nat) (int : Bool), a < nA ∧ u < P.vals.size ∧ P.vals[u]!.key = .cap i ∧ P.vals[u]!.origin = (if int then none else some a) ∧
        v.chars ≤ if int then 0 else (av slots[a]!).chars := by
  intro its
  induction its with
  | nil => intro ms i v _ h; cases h
  | cons it its ih =>
    intro ms i v ho h
    cases it with
    | expr _ _ _ => exact ih ho h
    | is arg B bound checks caps msg =>
      obtain ⟨⟨a, h1, h2, _, h3⟩, h4⟩ := ho
      rcases List.mem_append.mp h with h | h
      · cases hv : av arg with
        | text s len =>
          rw [hv] at h; dsimp only at h
          cases hr : ((ms.headD default).run s.toList).1 with
          | none => rw [hr] at h; cases h
          | some at_ =>
            rw [hr] at h
            obtain ⟨u, hu, h⟩ := List.mem_flatMap.mp h
            cases u with
            | range _ _ _ => cases h
            | conds u =>
              obtain ⟨c, hc, h⟩ := List.mem_map.mp h
              cases h
              obtain ⟨g1, ⟨j, g2⟩, g3⟩ := h3 u hu c (Array.mem_toList_iff.mp hc)
              refine ⟨a, c.2.2, c.2.1, h1, g1, by rw [capNo, g2], g3, ?_⟩
              have hl := hav arg
              rw [hv] at hl
              rw [← h2, hv]
              have := capVal_chars s at_ c.1 c.2.1
              simp only [V.chars]
              rw [show len = s.length from hl]; exact this
        | _ => rw [hv] at h; cases h
      · exact ih h4 h

theorem itemNos_org {P : Prog} {slots : Array Nat} {nA : Nat} : ∀ {its : List CItem'} {i : Nat}, ItemsOrg P slots nA its → i ∈ its.flatMap (itemNos P) →
    ∃ (a u : Nat) (int : Bool), a < nA ∧ u < P.vals.size ∧ P.vals[u]!.key = .cap i ∧ P.vals[u]!.origin = if int then none else some a := by
  intro its
  induction its with
  | nil => intro i _ h; cases h
  | cons it its ih =>
    intro i ho h
    rw [List.flatMap_cons] at h
    cases it with
    | expr _ _ _ => exact ih ho (by simpa [itemNos] using h)
    | is arg B bound checks caps msg =>
      obtain ⟨⟨a, h1, _, h2, h3⟩, h4⟩ := ho
      have own : ∀ (cs : Array (Nat × Bool × Nat)), CapsOrg P (some a) cs → i ∈ cs.toList.map (capNo P) → ∃ (a u : Nat) (int : Bool), a < nA ∧ u < P.vals.size ∧
          P.vals[u]!.key = .cap i ∧ P.vals[u]!.origin = if int then none else some a := by
        intro cs hcs h
        obtain ⟨c, hc, rfl⟩ := List.mem_map.mp h
        obtain ⟨g1, ⟨j, g2⟩, g3⟩ := hcs c (Array.mem_toList_iff.mp hc)
        exact ⟨a, c.2.2, c.2.1, h1, g1, by rw [capNo, g2], g3⟩
      rcases List.mem_append.mp h with h | h
      · rcases List.mem_append.mp h with h | h
        · exact own caps h2 h
        · obtain ⟨u, hu, h⟩ := List.mem_flatMap.mp h
          cases u with
          | range _ _ _ => cases h
          | conds u => exact own u.caps (h3 u hu) h
      · exact ih h4 h

/--
**A value has no more characters than the argument they come from** (rules.md
§7.5): what an operation reads of a value it can read only of a text or number
of an argument, or of a capture of it. Kinds see to that (`Orgs`): `if`
chooses between integers and conditions only.
-/
theorem chars_le {P : Prog} (hP : ProgOk D P) (ho : Orgs P) {lam : Key → V} {L : Nat → Nat} {nA : Nat}
    (hl : ∀ v, v < P.vals.size → (∃ i, P.vals[v]!.key = .arg i) ∨ (∃ i, P.vals[v]!.key = .cap i) →
      (∀ a, P.vals[v]!.origin = some a → a < nA) ∧ (lam P.vals[v]!.key).chars ≤ orgLen P L v) :
    ∀ v, v < P.vals.size → (∀ a, P.vals[v]!.origin = some a → a < nA) ∧ ((P.sem D.psets lam)[v]!).chars ≤ orgLen P L v := by
  intro v
  induction v using Nat.strongRecOn with
  | _ v ih =>
  intro hv
  have hi := hP.info v _ (getElem?_of_lt hv)
  rw [hP.sem_node lam hv]
  unfold InfoOk at hi
  unfold VInfo.at
  cases hk : P.vals[v]!.key with
  | arg i => have := hl v hv (.inl ⟨i, hk⟩); rw [hk] at this; exact this
  | cap i => have := hl v hv (.inr ⟨i, hk⟩); rw [hk] at this; exact this
  | num d =>
    rw [hk] at hi
    refine ⟨fun a ha => (by rw [hi.2.2] at ha; cases ha), ?_⟩
    dsimp only; rw [hi.2.1]; exact Nat.zero_le _
  | str d =>
    rw [hk] at hi
    obtain ⟨_, h2, s, _, h3⟩ := hi
    refine ⟨fun a ha => (by rw [h2] at ha; cases ha), ?_⟩
    dsimp only; rw [h3]; exact Nat.zero_le _
  | op o =>
    rw [hk] at hi
    obtain ⟨h1, _, _, h4, _⟩ := hi
    have hs : ∀ a ∈ o.operands, a < P.vals.size := fun a ha => Nat.lt_trans (h1 a ha) hv
    dsimp only
    cases o with
    | dflt a d =>
      have ha := ih a (h1 a (by simp [Op.operands])) (hs a (by simp [Op.operands]))
      have hd := ih d (h1 d (by simp [Op.operands])) (hs d (by simp [Op.operands]))
      have hd0 := (ho v _ hv hk).2 a d rfl
      simp only [Op.origin] at h4
      refine ⟨by rw [h4]; exact ha.1, ?_⟩
      simp only [Op.run, orgLen, h4]
      split
      · have := hd.2; rw [orgLen, hd0] at this; exact Nat.le_trans this (Nat.zero_le _)
      · exact ha.2
    | ite c a b =>
      have ha := ih a (h1 a (by simp [Op.operands])) (hs a (by simp [Op.operands]))
      have hb := ih b (h1 b (by simp [Op.operands])) (hs b (by simp [Op.operands]))
      obtain ⟨ha0, hb0⟩ := (ho v _ hv hk).1 c a b rfl
      simp only [Op.origin] at h4
      refine ⟨fun a ha => (by rw [h4] at ha; cases ha), ?_⟩
      simp only [Op.run]
      split
      · have := ha.2; rw [orgLen, ha0] at this; exact Nat.le_trans this (Nat.zero_le _)
      · have := hb.2; rw [orgLen, hb0] at this; exact Nat.le_trans this (Nat.zero_le _)
    | len a | neg a | bin _ a b =>
      simp only [Op.origin] at h4
      refine ⟨fun a ha => (by rw [h4] at ha; cases ha), ?_⟩
      simp only [Op.run]; split <;> exact Nat.zero_le _
    | cmp _ a b _ =>
      simp only [Op.origin] at h4
      refine ⟨fun a ha => (by rw [h4] at ha; cases ha), ?_⟩
      simp only [Op.run]; split <;> exact Nat.zero_le _
    | _ =>
      simp only [Op.origin] at h4
      exact ⟨fun a ha => (by rw [h4] at ha; cases ha), Nat.zero_le _⟩

/--
What loading knows of the characters a clause's conditions read, `n` the
number of names its binder binds (rules.md §7.5): the steps it has added up
are those of the operations found, whose characters come from the arguments.
-/
structure Tallied (D : FileSt) (c : CSt) (its : List CItem') (named : Array Nat) (args : List Bound) : Prop where
  prog : ProgOk D c.P
  steps : c.steps = (foundIn (its.flatMap itemRoots)).foldl (addReads c.P) {}
  found : FoundLt c.P (its.flatMap itemRoots)
  items : ItemsOrg c.P named args.length its
  args : ∀ (j : Nat) b, args[j]? = some b → named[j]! < c.P.vals.size ∧ c.P.vals[named[j]!]!.key = .arg j ∧
    c.P.vals[named[j]!]!.origin = if b.reads then some j else none

/-- A clause whose conditions take nothing: what they say was worked out when the schema was loaded. -/
def Quiet (cl : RClause) : Prop := ∀ it ∈ cl.items, ∃ rc, it = .expr rc ∧ rc.ops = #[] ∧ rc.floats = #[]

/-- What rests on no name rests on literals. -/
theorem within_none {D : FileSt} {P : Prog} (hP : ProgOk D P) {L : Key → Prop} (hL : ∀ k, ¬ L k) {v : Nat} (h : Within P L v) : (P.const v).isSome = true := by
  induction h with
  | arg _ _ h3 => exact absurd h3 (hL _)
  | cap _ _ h3 => exact absurd h3 (hL _)
  | num h1 h2 =>
    have h3 := hP.info _ _ (getElem?_of_lt h1)
    unfold InfoOk at h3; rw [h2] at h3
    rw [Prog.const, h3.2.1]; rfl
  | str h1 h2 =>
    have h3 := hP.info _ _ (getElem?_of_lt h1)
    unfold InfoOk at h3; rw [h2] at h3
    obtain ⟨_, _, _, _, h3⟩ := h3
    rw [Prog.const, h3]; rfl
  | op h1 h2 _ ih =>
    have h3 := hP.info _ _ (getElem?_of_lt h1)
    unfold InfoOk at h3; rw [h2] at h3
    rw [Prog.const, h3.2.2.1, ite_eq_left (List.all_eq_true.mpr ih)]; rfl

/-- The conditions of a clause that binds no name take nothing. -/
theorem items_quiet {D : FileSt} {P : Prog} (hP : ProgOk D P) {Lf : Key → Prop} : ∀ {its : List CItem'} {rits : List RItem} {ms : List Matcher} {p p' : Placed}
    {s : Array Bool} {L : Key → Prop}, (∀ k, ¬ L k) → ItemsFacts P Lf L s its → PlacedOk P.vals p → PlacedItems P.vals p its ms rits p' →
    ∀ it ∈ rits, ∃ rc, it = .expr rc ∧ rc.ops = #[] ∧ rc.floats = #[] := by
  intro its
  induction its with
  | nil =>
    intro rits ms p p' s L _ _ _ hc it hit
    cases rits with
    | nil => cases hit
    | cons _ _ => exact hc.elim
  | cons i its ih =>
    intro rits ms p p' s L hL F hp hc it hit
    cases rits with
    | nil => cases hit
    | cons ri rits =>
      cases i with
      | is arg B bound checks caps msg => obtain ⟨⟨_, i, _, h⟩, _⟩ := F; exact absurd h (hL _)
      | expr r floats msg =>
        obtain ⟨_, F2, F3, s1, F4, F5⟩ := F
        obtain ⟨p1, rc, c1, rfl, c3⟩ := hc
        obtain ⟨d1, _, _, _, _, d6, d7⟩ := cond_ok hp (fun v hv => by obtain ⟨o, h⟩ := F4.ops v hv; exact ⟨o, h.2⟩) c1
        rcases List.mem_cons.mp hit with rfl | hit
        · have hf : floats = #[] := by
            rw [Array.eq_empty_iff_size_eq_zero]
            apply Classical.byContradiction
            intro h
            obtain ⟨_, i, _, h⟩ := F3 floats[0] (Array.getElem_mem (by omega))
            exact hL _ h
          refine ⟨rc, rfl, ?_, by rw [d6, hf]; simp⟩
          have hl : live P.vals r.1.toList = [] := by
            refine List.filter_eq_nil_iff.mpr fun v hv => ?_
            have := within_none hP hL (F4.within L F2 v (Array.mem_toList_iff.mp hv))
            rw [Prog.const] at this
            simp [Option.isSome_iff_ne_none.mp this]
          have := (d7 p1 (.refl _)).1
          rw [hl] at this
          exact Array.toList_eq_nil_iff.mp (by simpa using this)
        · exact ih hL F5 d1 c3 it hit

theorem Quiet.run {cl : RClause} (h : Quiet cl) (sets : Array PSet) (vs : Array V) : ∃ r, Gives (cl.run sets vs) r 0 := by
  have key : ∀ (its : List RItem) (vs : Array V), (∀ it ∈ its, ∃ rc, it = .expr rc ∧ rc.ops = #[] ∧ rc.floats = #[]) → ∃ r, Gives (runItems sets its vs) r 0 := by
    intro its
    induction its with
    | nil => intro vs _; exact ⟨none, .pure _⟩
    | cons it its ih =>
      intro vs hi
      obtain ⟨rc, rfl, h1, h2⟩ := hi it List.mem_cons_self
      obtain ⟨r, hr⟩ := ih vs fun x hx => hi x (List.mem_cons_of_mem _ hx)
      have hc : Gives (rc.run sets vs) (!(rc.floats.any fun a => vs[a]! == .flt .nan) && (vs[rc.root]!).isTrue, vs) 0 := by
        unfold RCond.run
        rw [h1, h2]
        show Gives _ _ (0 + 0)
        exact Gives.bind (Gives.spend 0) (.pure _)
      unfold runItems
      generalize (!(rc.floats.any fun a => vs[a]! == .flt .nan) && (vs[rc.root]!).isTrue) = b at hc
      cases b with
      | true => exact ⟨r, show Gives _ _ (0 + 0) from hc.bind hr⟩
      | false => exact ⟨some (rc.msg.getD doesNotHold), show Gives _ _ (0 + 0) from hc.bind (.pure _)⟩
  exact key cl.items.toList vs fun it hit => h it (Array.mem_toList_iff.mp hit)

/-! ## The clause -/

variable {call : Nat → List Inl → Inl} {str : Nat → String} {κ : String → Kind} {may : String → Bool} {ι : String → Option Iv} {env : Env}

/-- The names of a clause: of its arguments, then the captures of its matches. -/
def clauseNames (names : List String) (its : List KItem) : List String :=
  names ++ its.flatMap fun it => it.caps.map (·.name)

/-- The intervals of the names a run binds. -/
theorem sized_names : ∀ {its : List KItem} {sz sz' : SizeSt} {b : List Bind}, Sized D env its sz sz' b →
    b.map (·.1) = its.flatMap fun it => it.caps.map (·.name) := by
  intro its
  induction its with
  | nil => intro sz sz' b h; obtain ⟨_, rfl⟩ := h; rfl
  | cons it its ih =>
    intro sz sz' b h
    cases it with
    | expr _ _ _ _ _ _ => obtain ⟨_, _, _, _, _, _, _, _, _, _, _, h⟩ := h; rw [List.flatMap_cons, ih h]; rfl
    | is a p facts caps bound msg off =>
      obtain ⟨_, _, _, _, _, _, ranges, _, _, B, _, _, _, _, b', _, _, _, _, _, _, _, h, rfl⟩ := h
      rw [List.map_append, List.flatMap_cons, ih h]
      congr 1
      refine List.ext_getElem (by simp [bindsOf, ownCaps, KItem.caps]) fun j h1 h2 => ?_
      have : j < caps.size := by simpa [KItem.caps] using h2
      simp [bindsOf, ownCaps, KItem.caps, this]

/-- What a run binds are the captures of its patterns, an interval for each that is an integer. -/
theorem sized_ranges : ∀ {its : List KItem} {sz sz' : SizeSt} {b : List Bind}, Sized D env its sz sz' b →
    ∀ x ∈ b, ∃ it ∈ its, ∃ c ∈ it.caps, c.name = x.1 ∧ c.range.isSome = x.2.2.isSome := by
  intro its
  induction its with
  | nil => intro sz sz' b h x hx; obtain ⟨_, rfl⟩ := h; cases hx
  | cons it its ih =>
    intro sz sz' b h x hx
    cases it with
    | expr _ _ _ _ _ _ =>
      obtain ⟨_, _, _, _, _, _, _, _, _, _, _, h⟩ := h
      obtain ⟨it, h1, h2⟩ := ih h x hx; exact ⟨it, List.mem_cons_of_mem _ h1, h2⟩
    | is a p facts caps bound msg off =>
      obtain ⟨_, _, _, _, _, _, ranges, _, _, B, _, _, _, _, b', _, hp, _, _, _, _, _, h, rfl⟩ := h
      rcases List.mem_append.mp hx with hx | hx
      · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hx
        rw [bindsOf, List.getElem?_mapIdx, ownCaps, List.getElem?_map] at hj
        by_cases hjl : j < caps.size
        · rw [List.getElem?_range hjl] at hj
          cases hj
          refine ⟨_, List.mem_cons_self, caps[j]!, ?_, rfl, ?_⟩
          · rw [getElem!_pos caps j hjl]; exact Array.mem_toList_iff.mpr (Array.getElem_mem _)
          · simp only [capIv, Option.isSome_map]; exact ((sizePat_data hp).2.2 j hjl).symm
        · rw [List.getElem?_eq_none (by simp; omega)] at hj; cases hj
      · obtain ⟨it, h1, h2⟩ := ih h x hx; exact ⟨it, List.mem_cons_of_mem _ h1, h2⟩

theorem find_name {l : List (String × Option Iv × Key)} (h : (l.map (·.1)).Nodup) {x : String × Option Iv × Key} (hx : x ∈ l) :
    l.find? (fun y => y.1 == x.1) = some x := by
  induction l with
  | nil => cases hx
  | cons y l ih =>
    rw [List.map_cons, List.nodup_cons] at h
    rw [List.find?_cons]
    rcases List.mem_cons.mp hx with rfl | hx
    · simp
    · have : y.1 ≠ x.1 := fun he => h.1 (he ▸ List.mem_map.mpr ⟨_, hx, rfl⟩)
      rw [beq_eq_false_iff_ne.mpr this]; exact ih h.2 hx

/-- Values without a place get the next ones, in order. -/
theorem puts_at {vals : Array VInfo} : ∀ (l : List Nat) {p : Placed}, l.Nodup → (∀ v ∈ l, p.place[v]? = none) →
    ∀ (j v : Nat), l[j]? = some v → (l.foldl (Placed.put vals) p).place[v]? = some (p.init.size + j) := by
  intro l
  induction l with
  | nil => intro p _ _ j v h; simp at h
  | cons w l ih =>
    intro p hn hp j v h
    rw [List.nodup_cons] at hn
    have hw := hp w List.mem_cons_self
    have e : p.put vals w = { place := p.place.insert w p.init.size, init := p.init.push (vals[w]!.const.getD .absent) } := by
      unfold Placed.put
      rw [ite_eq_right (by rw [Std.HashMap.contains_eq_isSome_getElem?, hw]; simp)]
    rw [List.foldl_cons, e]
    have hrest : ∀ u ∈ l, (p.place.insert w p.init.size)[u]? = none := by
      intro u hu
      rw [Std.HashMap.getElem?_insert]
      have : w ≠ u := fun he => hn.1 (he ▸ hu)
      rw [ite_eq_right (by simpa using this)]
      exact hp u (List.mem_cons_of_mem _ hu)
    cases j with
    | zero =>
      simp only [List.getElem?_cons_zero, Option.some.injEq] at h; subst h
      have keep : ∀ (l : List Nat) (q : Placed), q.place[w]? = some p.init.size → (l.foldl (Placed.put vals) q).place[w]? = some p.init.size := by
        intro l
        induction l with
        | nil => intro q h; exact h
        | cons u l ih =>
          intro q h
          refine ih _ ?_
          unfold Placed.put
          split
          · exact h
          · next hc =>
            dsimp only
            rw [Std.HashMap.getElem?_insert]
            split
            · next he =>
              rw [beq_iff_eq] at he; subst he
              rw [Std.HashMap.contains_eq_isSome_getElem?, h] at hc; simp at hc
            · exact h
      exact keep l _ (by simp)
    | succ j =>
      rw [ih hn.2 hrest j v (by simpa using h)]
      simp; omega

theorem find_key {b : List Bind} (h : (b.map (·.2.1)).Nodup) {x : Bind} (hx : x ∈ b) : b.find? (fun y => y.2.1 == x.2.1) = some x := by
  induction b with
  | nil => cases hx
  | cons y b ih =>
    rw [List.map_cons, List.nodup_cons] at h
    rw [List.find?_cons]
    rcases List.mem_cons.mp hx with rfl | hx
    · simp
    · have : y.2.1 ≠ x.2.1 := fun he => h.1 (he ▸ List.mem_map.mpr ⟨x, hx, rfl⟩)
      rw [beq_eq_false_iff_ne.mpr this]; exact ih h.2 hx

/--
**A clause runs as it is written** (rules.md §6, §7.2, §9.1, §9.4).

`names` are the names its binder binds (for a tag clause one, the tag), and
`hi` says that its conditions `its` are resolved over them, with their kinds
known; `kindClause` gives both, and `hnd`, that no name is bound twice.
Then there are the conditions `ms` with their calls written out, such that:

* `ι` has the intervals of the names: the arguments' and the captures' ranges;
* the program's 64-bit check has found nothing exactly when each of `ms`
  passes the check of §6.5, with the intervals of the names;
* the clause that `finish` makes, on values `vs` that hold the arguments,
  gives the message of the first condition of `ms` that isn't true, by the
  values `ρ` of the names, or none; its operations are at most those that
  loading counted, and with the steps of `itemsChars` they are all it takes.

`ρ` gives the captures what their matches took (`MatchEnv`).
-/
theorem clause_ok (hpm : PatsMean D call str env) {tdOff : Nat} {kc : KClause} {sc : SClause} {names : List String} {t t' : LoadSt FileSt}
    (ht : t.data = D) (h : sizeClause env tdOff kc t = .ok sc t') (hlen : (kc.clause.args kc.binds).length = names.length)
    (hi : ItemsAre κ may D call str names.length names kc.items.toList) (hnd : (clauseNames names kc.items.toList).Nodup)
    (hκa : ∀ (j : Nat) b, (kc.clause.args kc.binds)[j]? = some b → κ names[j]! = .int ∨ κ names[j]! = .bool → b.reads = false)
    (hκc : ∀ it ∈ kc.items.toList, ∀ c ∈ it.caps, κ c.name = .int ∨ κ c.name = .bool → c.range.isSome = true) :
    t'.data = D ∧ ∃ ms ι, Mean κ may D call str env names kc.items.toList ms ∧
      (∀ (j : Nat) b, (kc.clause.args kc.binds)[j]? = some b → ι names[j]! = b.iv) ∧ (sc.st.P.unfit = none ↔ ∀ m ∈ ms, m.Fits κ ι) ∧
      Tallied D sc.st sc.out.toList sc.named (kc.clause.args kc.binds) ∧
      (∀ m ∈ ms, ∀ c ∈ m.caps, ι c.2.2 = c.2.1 ∧ ∃ it ∈ kc.items.toList, ∃ c' ∈ it.caps, c'.name = c.2.2 ∧ c'.range.isSome = c.2.1.isSome) ∧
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
              n ≤ sc.st.ops + itemsChars sc.st.P.vals (sc.st.P.sem D.psets lam) sc.out.toList Ms.toList ∧
              ((∀ (j : Nat) b, (kc.clause.args kc.binds)[j]? = some b → b.reads = false → (ρ names[j]!).chars = 0) → CapsText ρ ms →
                ∀ v, v < sc.st.P.vals.size → (∀ a, sc.st.P.vals[v]!.origin = some a → a < names.length) ∧
                  ((sc.st.P.sem D.psets lam)[v]!).chars ≤ orgLen sc.st.P (fun a => (ρ names[a]!).chars) v) := by
  unfold sizeClause at h
  dsimp only at h
  generalize hargs : kc.clause.args kc.binds = args at *
  cases hav : argVals args 0 {} #[] with
  | mk named P0 =>
  rw [hav] at h
  dsimp only at h
  obtain ⟨sz, t3, h1, h2⟩ := bind_ok h
  replace h2 := tooLarge_ite h2
  obtain ⟨rfl, rfl⟩ := pure_ok h2
  dsimp only
  obtain ⟨a1, _, a3, a4, new0, a5, a6, a7⟩ := argVals_ok args 0 progOk_empty (fun v k hv => by simp at hv) hav
  have hnamed : named.toList = new0 := by simpa using a5
  have hnsz : named.size = names.length := by rw [← Array.length_toList, hnamed, a6, hlen]
  obtain ⟨hd, b, hs⟩ := sizeItems_sized ht h1
  -- What each name stands for.
  have hnv : ∀ (j : Nat) c, args[j]? = some c → named[j]! < P0.vals.size ∧ P0.vals[named[j]!]!.key = .arg j ∧ P0.iv named[j]! = c.iv ∧
      P0.vals[named[j]!]!.origin = if c.reads then some j else none := by
    intro j c hj
    obtain ⟨v, w, l1, l2, l3, l4, l5⟩ := a7 j c hj
    have e : named[j]! = v := by rw [← hnamed] at l1; exact getElem!_of_getElem? (by simpa using l1)
    rw [e]
    exact ⟨lt_of_getElem? l2, by rw [getElem!_of_getElem? l2, l3, Nat.zero_add], by rw [Prog.iv, getElem!_of_getElem? l2, l4],
      by rw [getElem!_of_getElem? l2, l5, Nat.zero_add]⟩
  have hargj : ∀ j, j < names.length → ∃ c, args[j]? = some c := fun j hj => ⟨_, List.getElem?_eq_getElem (by omega)⟩
  -- The intervals of all names, by name.
  let all : List (String × Option Iv × Key) := (names.zip args).map (fun x => (x.1, x.2.iv, .arg 0)) ++ b.map fun x => (x.1, x.2.2, x.2.1)
  have hall : (all.map (·.1)).Nodup := by
    have e : all.map (·.1) = clauseNames names kc.items.toList := by
      simp only [all, List.map_append, List.map_map, clauseNames]
      rw [← sized_names hs]
      congr 1
      refine List.ext_getElem (by simp [hlen]) fun j h1 h2 => by simp
    rw [e]; exact hnd
  let ι : String → Option Iv := fun n => (all.find? fun y => y.1 == n).bind (·.2.1)
  have hιa : ∀ (j : Nat) c, args[j]? = some c → ι names[j]! = c.iv := by
    intro j c hj
    have hjl := (List.getElem?_eq_some_iff.mp hj).1
    have hm : (names[j]!, c.iv, Key.arg 0) ∈ all := by
      refine List.mem_append_left _ (List.mem_map.mpr ⟨(names[j]!, c), List.mem_iff_getElem?.mpr ⟨j, ?_⟩, rfl⟩)
      rw [List.getElem?_zip_eq_some]
      exact ⟨by simp [show j < names.length by omega], hj⟩
    simp only [ι]; rw [find_name hall hm]; rfl
  have hιb : ∀ x ∈ b, ι x.1 = x.2.2 := by
    intro x hx
    have hm : (x.1, x.2.2, x.2.1) ∈ all := List.mem_append_right _ (List.mem_map.mpr ⟨x, hx, rfl⟩)
    simp only [ι]; rw [find_name hall hm]; rfl
  let A : (Key → V) → (String → V) → Prop := fun lam ρ => (∀ k, VOk D (lam k) ∧ (lam k).plain = lam k) ∧
    (∀ j, j < names.length → lam (.arg j) = ρ names[j]!) ∧ ∀ x ∈ b, lam x.2.1 = ρ x.1
  have hinv : CInv D ({ P := P0, ops := match kc.clause with | .case b _ _ => nestedCount 130 b | .tag _ _ _ => 0 } : CSt) :=
    ⟨a1, Nat.zero_le _, fun v i hv hk => (by obtain ⟨j, h, _⟩ := a4 v _ hv rfl; rw [hk] at h; cases h), fun v hv => (by simp at hv)⟩
  have hnames : NamesAre D κ ι A P0 names named := by
    intro j hj
    obtain ⟨c, hc⟩ := hargj j hj
    obtain ⟨l1, l2, l3, l4⟩ := hnv j c hc
    refine ⟨l1, fun hk => by rw [l4, hκa j c hc hk]; rfl, by rw [l3]; exact (hιa j c hc).symm, by rw [Prog.lit, l2]; rfl, fun lam ρ ha => ?_⟩
    rw [sem_leaf a1 lam l1 l2 (.inl ⟨j, rfl⟩), (ha.1 _).2, ha.2.1 j hj]; rfl
  have harg0 : ∀ j, j < names.length → P0.vals[named[j]!]!.key = .arg j := fun j hj => by
    obtain ⟨c, hc⟩ := hargj j hj; exact (hnv j c hc).2.1
  obtain ⟨new, ms, l1, l2, l3, l4, l5, l6, ⟨l7, l7n⟩, l8, l9, l10, l11, l13, l14, l12⟩ := sized_ok (κ := κ) (may := may) (ι := ι) (A := A) (nA := names.length)
    (fun lam ρ h => h.1) hpm hs hinv hnsz hnames (fun f args r hr => by simp at hr) hi (Nat.le_refl _) (fun j hj => ⟨j, harg0 j hj⟩)
    (fun x hx => ⟨hιb x hx, fun lam ρ h => by rw [(h.1 _).2]; exact h.2.2 x hx⟩)
    (fun x hx hk => by
      obtain ⟨it, g1, c, g2, g3, g4⟩ := sized_ranges hs x hx
      rw [← g4]; exact hκc it g1 c g2 (by rw [g3]; exact hk))
  have l1 : sz.out.toList = new := by simpa using l1
  dsimp only at l3 l5 l6 l8 l9
  replace l5 := l5 _ (.refl _)
  have hP := l3.inv.prog
  have hle := l3.grown.le
  have hO : Orgs sz.st.P := l3.grown.orgs fun v o hv hk => (by obtain ⟨j, h, _⟩ := a4 v _ hv rfl; rw [hk] at h; cases h)
  have hT : Tallied D sz.st sz.out.toList named args := by
    refine ⟨hP, by rw [l1]; exact l3.steps _ (.refl _), by rw [l1]; exact l4, by rw [l1, hlen]; exact l13 _ (.refl _), fun j c hj => ?_⟩
    obtain ⟨g1, g2, _, g3⟩ := hnv j c hj
    exact ⟨Nat.lt_of_lt_of_le g1 hle.1, by rw [hle.get g1]; exact g2, by rw [hle.get g1]; exact g3⟩
  refine ⟨hd, ms, ι, l2, hιa, by rw [l6, a3]; simp, hT, fun m hm c hc => ?_, ?_⟩
  · obtain ⟨⟨x, g1, g2, g3⟩, g4⟩ := l12 m hm c hc
    exact ⟨by rw [← g2, ← g3]; exact hιb x g1, g4⟩
  intro Ms takes cl t1 t2 hf
  unfold finish at hf
  obtain ⟨_, t4, _, hf⟩ := bind_ok hf
  dsimp only at hf
  rw [← Array.foldl_toList, ← Array.foldl_toList] at hf
  cases hit : sz.out.toList.foldl (Placed.item sz.st.P.vals) (named.toList.foldl (Placed.put sz.st.P.vals) {}, Ms.toList, #[]) with
  | mk q rest =>
  obtain ⟨ms', out⟩ := rest
  rw [hit] at hf
  obtain ⟨rfl, _⟩ := pure_ok hf
  dsimp only
  obtain ⟨p1, p2, p3⟩ := puts_ok (vals := sz.st.P.vals) named.toList (p := {}) ⟨fun v i h => by simp at h, fun v w i h => by simp at h⟩
  obtain ⟨rits, q1, q2⟩ := placedItems_ok _ hit
  have q1 : out.toList = rits := by simpa using q1
  rw [l1] at q2
  let L0 : Key → Prop := fun k => ∃ j, j < names.length ∧ k = .arg j
  let Lf : Key → Prop := fun k => L0 k ∨ ∃ x ∈ b, x.2.1 = k
  have hnl : ∀ j, j < names.length → named[j]! < sz.st.P.vals.size ∧ sz.st.P.vals[named[j]!]!.key = .arg j := by
    intro j hj
    have := (hnames j hj).lt
    exact ⟨Nat.lt_of_lt_of_le this hle.1, by rw [hle.get this]; exact harg0 j hj⟩
  have F := l8 Lf L0 (fun k hk => .inl hk) (fun x hx => .inr ⟨x, hx, rfl⟩) (fun i _ _ hi => by
      rcases hi with ⟨j, _, hj⟩ | hi
      · cases hj
      · exact hi) (fun j hj => ⟨(hnames j hj).lt, .inl ⟨j, harg0 j hj, j, hj, rfl⟩⟩) (fun j hj => ⟨j, harg0 j hj⟩) sz.st.P hP (.refl _)
  obtain ⟨r1, r2⟩ := placedItems_le p1 F q2
  have hhas : ∀ j, j < names.length → ∃ i, q.place[named[j]!]? = some i := fun j hj =>
    (p3 named[j]! (by simp [show j < named.size by omega])).le r2
  refine ⟨q.at, rfl, rfl, ⟨hnsz, fun h0 it hit => ?_⟩, fun j hj => ?_, fun j hj => ?_, ?_⟩
  · refine items_quiet hP (L := L0) (fun k ⟨j, h, _⟩ => by omega) F p1 q2 it ?_
    rw [← q1]; exact Array.mem_toList_iff.mpr hit
  · obtain ⟨i, hi⟩ := hhas j hj
    obtain ⟨g1, g2⟩ := r1.get _ _ hi
    rw [Placed.at_eq hi]
    refine ⟨g1, g2.trans ?_⟩
    obtain ⟨g3, g4⟩ := hnl j hj
    have h3 := hP.info _ _ (getElem?_of_lt g3)
    unfold InfoOk at h3
    rw [g4] at h3
    rw [h3]; rfl
  · have hnd : named.toList.Nodup := by
      rw [List.nodup_iff_pairwise_ne, List.pairwise_iff_getElem]
      intro i j hi hj hij he
      have e1 : named[i]! = named.toList[i] := by simp [show i < named.size by simpa using hi]
      have e2 : named[j]! = named.toList[j] := by simp [show j < named.size by simpa using hj]
      have h3 := (hnl i (by simp at hi; omega)).2
      rw [e1, he, ← e2, (hnl j (by simp at hj; omega)).2] at h3
      cases h3; omega
    have := puts_at (vals := sz.st.P.vals) named.toList (p := {}) hnd (by simp) j named[j]! (by simp [show j < named.size by omega])
    rw [Placed.at_eq (r2.place _ _ this)]; simp
  intro sets hsets ρ vs hρ hM hvs hva hvi
  -- The captures' values: of the clause by name, of the uses by number.
  let av : Nat → V := fun a => match sz.st.P.vals[a]!.key with | .arg j => ρ names[j]! | _ => .absent
  let lam : Key → V := fun k => match k with
    | .arg j => ρ names[j]!
    | .cap i => match b.find? fun x => x.2.1 == .cap i with
      | some x => ρ x.1
      | none => ((useVals sz.st.P av new Ms.toList).lookup i).getD .absent
    | _ => .absent
  have huv : ∀ i v, (i, v) ∈ useVals sz.st.P av new Ms.toList → VOk D v ∧ v.plain = v := by
    have : ∀ (its : List CItem') (ms : List Matcher) i v, (i, v) ∈ useVals sz.st.P av its ms → VOk D v ∧ v.plain = v := by
      intro its
      induction its with
      | nil => intro ms i v h; cases h
      | cons it its ih =>
        intro ms i v h
        cases it with
        | expr _ _ _ => exact ih ms i v h
        | is arg B bound checks caps msg =>
          rcases List.mem_append.mp h with h | h
          · cases hv : av arg with
            | text s len =>
              rw [hv] at h; dsimp only at h
              cases hr : ((ms.headD default).run s.toList).1 with
              | none => rw [hr] at h; cases h
              | some at_ =>
                rw [hr] at h
                obtain ⟨u, _, h⟩ := List.mem_flatMap.mp h
                cases u with
                | range _ _ _ => cases h
                | conds u =>
                  obtain ⟨c, _, h⟩ := List.mem_map.mp h
                  cases h; exact ⟨capVal_ok _ _ _ _, capVal_plain _ _ _ _⟩
            | _ => rw [hv] at h; cases h
          · exact ih _ i v h
    exact this new Ms.toList
  have hlamb : ∀ x ∈ b, lam x.2.1 = ρ x.1 := by
    intro x hx
    obtain ⟨i, h3, _⟩ := l7 x hx
    have hf : b.find? (fun y => y.2.1 == .cap i) = some x := by
      rw [← h3]; exact find_key l7n hx
    rw [h3]; simp only [lam]; rw [hf]
  have hlamk : ∀ k, VOk D (lam k) ∧ (lam k).plain = lam k := by
    intro k
    cases k with
    | arg j => exact hρ _
    | cap i =>
      simp only [lam]
      cases hf : b.find? fun x => x.2.1 == .cap i with
      | some x => exact hρ _
      | none =>
        cases hl : (useVals sz.st.P av new Ms.toList).lookup i with
        | none => exact ⟨trivial, rfl⟩
        | some v => exact huv i v (by
            have := List.lookup_eq_some_iff.mp hl
            obtain ⟨l1, l2, h, _⟩ := this
            rw [h]; simp)
    | _ => exact ⟨trivial, rfl⟩
  have hAl : A lam ρ := ⟨hlamk, fun j _ => rfl, hlamb⟩
  have hargs' : ∀ a, ArgOf sz.st.P Lf a → (sz.st.P.sem D.psets lam)[a]! = av a := by
    rintro a ⟨g1, i, g2, _⟩
    rw [sem_leaf hP lam g1 g2 (.inl ⟨i, rfl⟩)]; simp only [lam, av, g2]
  have hU : UsesAre (sz.st.P.sem D.psets lam) new Ms.toList := by
    refine uses_exist hP F hargs' (fun k hk => .inl (.inl hk)) fun i v hm hn => ?_
    have hnf : b.find? (fun x => x.2.1 == .cap i) = none := by
      rw [List.find?_eq_none]
      intro x hx he
      exact hn (.inr ⟨x, hx, by simpa using he⟩)
    have hnod : ((useVals sz.st.P av new Ms.toList).map (·.1)).Nodup := by
      refine (useVals_keys sz.st.P av new Ms.toList).nodup ?_
      rw [l9 sz.st.P (.refl _)]; exact List.nodup_range'
    simp only [lam]
    rw [hnf]; dsimp only; rw [lookup_of_nodup hnod hm]; rfl
  have hMA := l11 sz.st.P hP (.refl _) lam ρ hAl Ms.toList hM hU
  have S : Setting D sz.st.P q sets := ⟨hP, r1, hsets⟩
  -- What is in place at the start: the arguments, and the literals.
  have hstart : InPlace q vs (sz.st.P.sem D.psets lam) fun v => (∃ j, j < names.length ∧ v = named[j]!) ∨ (v < sz.st.P.vals.size ∧ (sz.st.P.const v).isSome = true) := by
    intro v i hv hvi'
    rcases hv with ⟨j, hj, rfl⟩ | ⟨g1, hc⟩
    · obtain ⟨g1, g2⟩ := hnl j hj
      have := hva j hj
      rw [Placed.at_eq hvi'] at this
      rw [this, sem_leaf hP lam g1 g2 (.inl ⟨j, rfl⟩)]
    · obtain ⟨c, hc⟩ := Option.isSome_iff_exists.mp hc
      rw [hvi i fun j hj he => ?_, (r1.get v i hvi').2, hP.sem_const lam v g1 c hc]
      · rw [show sz.st.P.vals[v]!.const = some c from hc]; rfl
      · obtain ⟨u, hu⟩ := hhas j hj
        rw [Placed.at_eq hu] at he
        subst he
        have e := r1.inj _ _ _ hvi' hu
        have h3 := hP.info v _ (getElem?_of_lt g1)
        unfold InfoOk at h3
        rw [show sz.st.P.vals[v]!.key = .arg j by rw [e]; exact (hnl j hj).2] at h3
        rw [Prog.const, h3] at hc; cases hc
  obtain ⟨n, g1, g2⟩ := items_run S (lam := lam) (ms := Ms.toList) F hvs hstart p1 q2 (.refl _)
    (fun v hv hr => .inr ⟨hv.lt, hr.resolve_right (by simp)⟩)
    (fun v hv ho => by
      cases hv with
      | arg e1 e2 e3 =>
        obtain ⟨j, hj, e3⟩ := e3; cases e3
        exact .inl ⟨_, hj, key_inj hP e1 (hnl _ hj).1 (e2.trans (hnl _ hj).2.symm)⟩
      | cap _ _ e3 => obtain ⟨j, _, e3⟩ := e3; cases e3
      | num e1 e2 => exact .inr ⟨e1, const_of_within hP (.num e1 e2)⟩
      | str e1 e2 => exact .inr ⟨e1, const_of_within hP (.str e1 e2)⟩
      | op _ e2 _ => exact absurd e2 (ho _))
    (fun a ha => by
      obtain ⟨e1, i, e2, j, hj, e3⟩ := ha
      cases e3
      rw [key_inj hP e1 (hnl _ hj).1 (e2.trans (hnl _ hj).2.symm)]
      exact p3 _ (by simp [show i < named.size by omega])) hMA
  refine ⟨lam, n, fun _ _ => rfl, ?_, ?_, fun hr hct => chars_le hP hO fun v hv hk => ?_⟩
  · unfold RClause.run
    rw [q1, ← l10 sz.st.P hP (.refl _) lam ρ hAl Ms.toList hMA]; exact g1
  · rw [l1]; omega
  · rcases hk with ⟨i, hk⟩ | ⟨i, hk⟩
    · -- An argument: one that the binder binds.
      have hv0 := l3.grown.args v i hv hk
      dsimp only at hv0
      obtain ⟨j, h3, h4⟩ := a4 v _ hv0 rfl
      rw [← hle.get hv0, hk] at h3; cases h3
      have hj : i < names.length := by omega
      obtain ⟨c, hc⟩ := hargj i hj
      obtain ⟨g1, g2, g3⟩ := hT.args i c hc
      have e : v = named[i]! := key_inj hP hv g1 (hk.trans g2.symm)
      rw [orgLen, hk, e, g3]
      show _ ∧ (ρ names[i]!).chars ≤ _
      cases hcr : c.reads with
      | true => exact ⟨fun a ha => by simp at ha; omega, Nat.le_refl _⟩
      | false => exact ⟨fun a ha => by simp at ha, by rw [hr i c hc hcr]; exact Nat.zero_le _⟩
    · rw [orgLen, hk]
      simp only [lam]
      cases hf : b.find? fun x => x.2.1 == .cap i with
      | some x =>
        have hx := List.mem_of_find?_eq_some hf
        have hxi : x.2.1 = .cap i := by simpa using List.find?_some hf
        obtain ⟨a, g1, ⟨bd, chs, caps, msg, t, g2, g3⟩, g4⟩ := l14 x hx sz.st.P hP (.refl _)
        rw [g4 v hv (by rw [hk, hxi])]
        have := hct _ _ _ _ _ g2 _ _ _ g3
        cases hs : x.2.2.isSome with
        | true => rw [hs] at this; exact ⟨fun a ha => by simp at ha, this⟩
        | false => rw [hs] at this; exact ⟨fun a' ha => by simp at ha; omega, this⟩
      | none =>
        cases hl : (useVals sz.st.P av new Ms.toList).lookup i with
        | none =>
          refine ⟨?_, Nat.zero_le _⟩
          intro a ha
          have hi := l3.inv.caps v i hv hk
          obtain ⟨a', u, int, g1, g2, g3, g4⟩ := itemNos_org (l13 _ (.refl _)) (i := i) (by
            rw [l9 _ (.refl _)]; exact List.mem_range'.mpr ⟨i, by simp; omega, by simp⟩)
          rw [key_inj hP hv g2 (hk.trans g3.symm), g4] at ha
          cases int <;> simp at ha
          omega
        | some w =>
          have hm : (i, w) ∈ useVals sz.st.P av new Ms.toList := by
            obtain ⟨l1, l2, h, _⟩ := List.lookup_eq_some_iff.mp hl
            rw [h]; simp
          have hav' : ∀ a, VOk D (av a) := by
            intro a; simp only [av]; split
            · exact (hρ _).1
            · trivial
          obtain ⟨a, u, int, g1, g2, g3, g4, g5⟩ := useVals_chars hav' (l13 _ (.refl _)) hm
          have e : v = u := key_inj hP hv g2 (hk.trans g3.symm)
          have ha : av named[a]! = ρ names[a]! := by simp only [av, (hnl a g1).2]
          rw [ha] at g5
          rw [e, g4]
          cases int with
          | true => exact ⟨fun a ha => by simp at ha, g5⟩
          | false => exact ⟨fun a' ha => by simp at ha; omega, g5⟩

/-- A condition that loads has the kinds its places ask for, in every part (rules.md §6.1). -/
theorem BodyIs.wk {names : List String} {body : Array RNode} {free : Array Bool} {x : Inl} (h : BodyIs κ may D call str names body free x) :
    x.WK κ may := by
  obtain ⟨nf, slotsK, ks, C, rfl⟩ := h
  exact (kinded_inl C.file C.sem nf C.wf C.kinded C.slots _ (by have := C.wf.tree.pos; omega)).2 C.wf.tree.last

/--
**Every integer that checking computes fits 64 bits** (rules.md §6.5), for a
condition that loading compiled and that passes the check: with the program's
flag unset every condition passes it (`clause_ok`). `E` says that the names
have values of their kinds, in their intervals, which a value of the type
has, and a capture whose range was checked before (§9.2); `hv`, that those
intervals fit 64 bits, as the types' ranges do and those of captures, whose
ends were checked themselves. `hs` is as in `Inl.Short`. A bare literal is
left out: compared with a compared-only number it may have any size.
-/
theorem condition_intsFit {names : List String} {body : Array RNode} {free : Array Bool} {x : Inl} (h : BodyIs κ may D call str names body free x)
    (hf : x.Fits κ ι) {ρ : String → V} (E : EnvHas κ may ι ρ) (hv : ∀ n, κ n = .int → IvFits (ι n)) (hs : x.Short ρ) {y : Inl} (hy : y ∈ x.parts)
    (hk : y.kind κ = .int) (hn : ¬ y.isNum) {n : Int} (he : (y.eval ρ).int? = some n) : Iv.i64.mem n :=
  eval_fits E hv h.wk hf hs hy hk hn he

end

end Haus.Compiled
