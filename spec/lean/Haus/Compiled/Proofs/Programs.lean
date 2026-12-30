import Haus.Compiled.Proofs.Inlined

/-!
# What a program computes (rules.md §7.2)

`Prog.sem` is what every value of a program is, for given arguments and
captures. `ProgOk` is what a program always is: one value for each key, the
interval, the literal and the constant of each made from its operands'.
`Den`: a value of the program is an expression with its calls written out,
in its interval, as a literal and in what it computes.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Values -/

/-- A string literal as the text it is, whichever number it has. -/
def V.plain : V → V
  | .tlit _ s n => .text s n
  | v => v

/-- A value as they come: a text with its length, a literal of the file's table. -/
def VOk (D : FileSt) : V → Prop
  | .text s n => n = s.length
  | .tlit i s n => D.strs[i]? = some (s, n)
  | _ => True

theorem plain_int (v : V) : v.plain.int? = v.int? := by cases v <;> rfl
theorem plain_isTrue (v : V) : v.plain.isTrue = v.isTrue := by cases v <;> rfl
theorem plain_absent (v : V) : v.plain = .absent ↔ v = .absent := by cases v <;> simp [V.plain]
theorem plain_compare (a b : V) : a.plain.compare b.plain = a.compare b := by
  cases a <;> cases b <;> rfl

/-- Two texts are equal by their characters: by number for two literals, by length first for others (rules.md §7.2). -/
theorem textEq_plain {D : FileSt} (hD : TabsOk D) {a b : V} (ha : VOk D a) (hb : VOk D b) (op : CmpOp) :
    (match textEq a b with
      | some e => V.bool (match op with | .eq => e | .ne => !e | _ => false)
      | none => .bool (op.ord (a.compare b))) = .bool (a.plain.cmp op b.plain) := by
  have text : ∀ (s t : String) (n m : Nat), n = s.length → m = t.length → (n == m && s == t) = (s == t) := by
    intro s t n m h1 h2
    subst h1 h2
    by_cases h : s = t
    · subst h; simp
    · simp [h]
  cases a <;> cases b <;> try rfl
  all_goals simp only [VOk] at ha hb
  · simp only [textEq, V.plain, V.cmp, text _ _ _ _ ha hb]; cases op <;> rfl
  · simp only [textEq, V.plain, V.cmp, text _ _ _ _ ha (hD.len _ _ _ hb)]; cases op <;> rfl
  · simp only [textEq, V.plain, V.cmp, text _ _ _ _ (hD.len _ _ _ ha) hb]; cases op <;> rfl
  · rename_i i s n j t m
    have : (i == j) = (s == t) := by
      have e1 := hD.len _ _ _ ha; have e2 := hD.len _ _ _ hb
      subst e1 e2
      by_cases h : s = t
      · subst h
        have h1 := (hD.ids s i).mpr ha; have h2 := (hD.ids s j).mpr hb
        rw [h1] at h2; cases h2; simp
      · have : i ≠ j := by rintro rfl; rw [ha] at hb; cases hb; exact h rfl
        rw [beq_eq_false_iff_ne.mpr this, beq_eq_false_iff_ne.mpr h]
    simp only [textEq, V.plain, V.cmp, this]; cases op <;> rfl

theorem keys_num {D : FileSt} {ls : List ELit} {key : List (Bool × DNum × Nat)} (h : Keys D ls key) (d : DNum) :
    (∃ i, (true, d, i) ∈ key) ↔ ∃ x, .num x ∈ ls ∧ x.dnum = d := by
  induction h with
  | nil => simp
  | @cons l k ls ks h1 _ ih =>
    cases l with
    | num x =>
      cases h1
      simp only [List.mem_cons, Prod.mk.injEq, true_and, ELit.num.injEq]
      constructor
      · rintro ⟨i, ⟨rfl, _⟩ | h⟩
        · exact ⟨x, .inl rfl, rfl⟩
        · obtain ⟨y, h2, h3⟩ := ih.mp ⟨i, h⟩; exact ⟨y, .inr h2, h3⟩
      · rintro ⟨y, rfl | h, h2⟩
        · exact ⟨0, .inl ⟨h2.symm, rfl⟩⟩
        · obtain ⟨i, h3⟩ := ih.mpr ⟨y, h, h2⟩; exact ⟨i, .inr h3⟩
    | str s =>
      obtain ⟨j, rfl, _⟩ := h1
      simp only [List.mem_cons, Prod.mk.injEq, Bool.true_eq_false, false_and, false_or, reduceCtorEq]
      exact ih

theorem keys_str {D : FileSt} {ls : List ELit} {key : List (Bool × DNum × Nat)} (h : Keys D ls key) (i : Nat) :
    (∃ d, (false, d, i) ∈ key) ↔ ∃ s, .str s ∈ ls ∧ D.strIds[s]? = some i := by
  induction h with
  | nil => simp
  | @cons l k ls ks h1 _ ih =>
    cases l with
    | num x =>
      cases h1
      simp only [List.mem_cons, Prod.mk.injEq, Bool.false_eq_true, false_and, false_or, reduceCtorEq]
      exact ih
    | str s =>
      obtain ⟨j, rfl, hj⟩ := h1
      simp only [List.mem_cons, Prod.mk.injEq, true_and, ELit.str.injEq]
      constructor
      · rintro ⟨d, ⟨_, rfl⟩ | h⟩
        · exact ⟨s, .inl rfl, hj⟩
        · obtain ⟨y, h2, h3⟩ := ih.mp ⟨d, h⟩; exact ⟨y, .inr h2, h3⟩
      · rintro ⟨y, rfl | h, h2⟩
        · rw [hj] at h2; cases h2; exact ⟨_, .inl ⟨rfl, rfl⟩⟩
        · obtain ⟨d, h3⟩ := ih.mpr ⟨y, h, h2⟩; exact ⟨d, .inr h3⟩

/-- Looking a value up in a set is trying every literal of it (rules.md §7.4). -/
theorem set_plain {D : FileSt} (hD : TabsOk D) {ls : Array ELit} {i : Nat} (hs : HasSet D ls i) {get : Nat → V} {a : Nat}
    (ha : VOk D (get a)) : (Op.set a i ls.size).run D.psets get = .bool (ls.toList.any (get a).plain.isLit) := by
  obtain ⟨S, key, h1, h2, h3⟩ := hs
  have hk : lookupSteps ls.size = lookupSteps key.length := by rw [← h3.length, Array.length_toList]
  simp only [Op.run, h1, hk]
  congr 1
  rw [Bool.eq_iff_iff, List.any_eq_true]
  have ints : ∀ n, S.ints.has (lookupSteps key.length) n = true ↔ ∃ x, ELit.num x ∈ ls.toList ∧ x.dnum.int? = some n := by
    intro n
    rw [h2.ints]
    constructor
    · rintro ⟨d, i, a, b⟩
      obtain ⟨x, h4, rfl⟩ := (keys_num h3 d).mp ⟨i, a⟩; exact ⟨x, h4, b⟩
    · rintro ⟨x, a, b⟩
      obtain ⟨i, h4⟩ := (keys_num h3 x.dnum).mpr ⟨x, a, rfl⟩; exact ⟨_, i, h4, b⟩
  have nums : ∀ {v : V}, (∀ s, v.isLit (.str s) = false) → ∀ n : Option Int, (∀ d, v.isLit (.num d) = true ↔ ∃ k, n = some k ∧ d.dnum.int? = some k) →
      ((match n with | some n => S.ints.has (lookupSteps key.length) n | none => false) = true ↔ ∃ x ∈ ls.toList, v.isLit x = true) := by
    intro v h4 n h5
    cases n with
    | none =>
      simp only [Bool.false_eq_true, false_iff]
      rintro ⟨x, _, h⟩
      cases x with
      | num d => obtain ⟨k, h, _⟩ := (h5 d).mp h; cases h
      | str s => rw [h4] at h; cases h
    | some k =>
      simp only [ints]
      constructor
      · rintro ⟨x, a, b⟩; exact ⟨_, a, (h5 x).mpr ⟨k, rfl, b⟩⟩
      · rintro ⟨x, a, h⟩
        cases x with
        | num d => obtain ⟨k', h, h'⟩ := (h5 d).mp h; cases h; exact ⟨d, a, h'⟩
        | str s => rw [h4] at h; cases h
  have eqs : ∀ (n m : Option Int), (n.isSome && n == m) = true ↔ ∃ k, n = some k ∧ m = some k := by
    intro n m; cases n <;> cases m <;> simp
    exact eq_comm
  cases hv : get a with
  | text s n =>
    simp only [V.plain, h2.strs]
    constructor
    · rintro ⟨i, d, h4, h5⟩
      obtain ⟨s', h6, h7⟩ := (keys_str h3 i).mp ⟨d, h4⟩
      cases hD.inj _ _ _ h5 h7
      exact ⟨_, h6, by simp [V.isLit]⟩
    · rintro ⟨x, h4, h5⟩
      cases x with
      | num d => simp [V.isLit, V.int?] at h5
      | str s' =>
        have : s = s' := by simpa [V.isLit] using h5
        subst this
        have : ∃ i, D.strIds[s]? = some i := by
          clear h2 h1 h5 nums ints hk
          generalize ls.toList = l at h3 h4
          induction h3 with
          | nil => cases h4
          | @cons l k ls ks h6 _ ih =>
            rcases List.mem_cons.mp h4 with rfl | h4
            · obtain ⟨j, _, h7⟩ := h6; exact ⟨j, h7⟩
            · exact ih h4
        obtain ⟨i, hi⟩ := this
        obtain ⟨d, h6⟩ := (keys_str h3 i).mpr ⟨s, h4, hi⟩
        exact ⟨i, d, h6, hi⟩
  | tlit j s n =>
    rw [hv] at ha
    have e := hD.len _ _ _ ha
    subst e
    simp only [V.plain, h2.ids, keys_str h3]
    constructor
    · rintro ⟨s', h4, h5⟩
      cases hD.inj _ _ _ h5 ((hD.ids s j).mpr ha)
      exact ⟨_, h4, by simp [V.isLit]⟩
    · rintro ⟨x, h4, h5⟩
      cases x with
      | num d => simp [V.isLit, V.int?] at h5
      | str s' =>
        have : s = s' := by simpa [V.isLit] using h5
        subst this
        exact ⟨s, h4, (hD.ids s j).mpr ha⟩
  | dec d =>
    simp only [V.plain, h2.decs, keys_num h3]
    constructor
    · rintro ⟨x, h4, h5⟩; exact ⟨_, h4, by simp [V.isLit, h5]⟩
    · rintro ⟨x, h4, h5⟩
      cases x with
      | num x => exact ⟨x, h4, (by simpa [V.isLit] using h5 : d = _).symm⟩
      | str s => cases h5
  | flt x =>
    cases x with
    | rat n m =>
      simp only [V.plain]
      by_cases hm : (n % (m : Int) == 0) = true
      · rw [hm, Bool.true_and]
        refine nums (v := .flt (.rat n m)) (fun _ => rfl) (some (n / m)) fun d => ?_
        simp only [V.isLit, hm, Bool.true_and, beq_iff_eq, Option.some.injEq, exists_eq_left']
        exact eq_comm
      · simp only [Bool.not_eq_true] at hm
        rw [hm, Bool.false_and]
        simp only [Bool.false_eq_true, false_iff]
        rintro ⟨x, _, h⟩
        cases x <;> simp [V.isLit, hm] at h
    | nan | inf _ =>
      simp only [V.plain]
      refine nums (fun _ => rfl) none fun d => ?_
      simp [V.isLit]
  | int k => exact nums (fun _ => rfl) (some k) fun d => eqs (some k) d.dnum.int?
  | lit n d => exact nums (fun _ => rfl) n fun d => eqs n d.dnum.int?
  | bool b => exact nums (fun _ => rfl) none fun d => eqs none d.dnum.int?
  | size n => exact nums (fun _ => rfl) none fun d => eqs none d.dnum.int?
  | absent => exact nums (fun _ => rfl) none fun d => eqs none d.dnum.int?

/-! ## Programs -/

theorem run_congr {sets : Array PSet} {get get' : Nat → V} {o : Op} (h : ∀ a ∈ o.operands, get a = get' a) :
    o.run sets get = o.run sets get' := by
  cases o <;> simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at h <;>
    simp only [Op.run, h]

/-- What a value is, from those before it: an argument or a capture as given, an operation done, a literal. -/
def VInfo.at (sets : Array PSet) (lam : Key → V) (vs : Array V) (v : VInfo) : V :=
  match v.key with
  | .op o => o.run sets (vs[·]!)
  | .arg i => lam (.arg i)
  | .cap i => lam (.cap i)
  | _ => v.const.getD .absent

/-- **What the values of a program are**, `lam` the arguments and captures given. -/
def Prog.sem (sets : Array PSet) (lam : Key → V) (P : Prog) : Array V :=
  P.vals.foldl (fun vs v => vs.push (v.at sets lam vs)) #[]

def Prog.iv (P : Prog) (a : Nat) : Option Iv := P.vals[a]!.iv
def Prog.const (P : Prog) (a : Nat) : Option V := P.vals[a]!.const
/-- The integer of a number literal among the values. -/
def Prog.lit (P : Prog) (a : Nat) : Option Int :=
  match P.vals[a]!.key, P.vals[a]!.const with
  | .num _, some (.lit n _) => n
  | _, _ => none

/-- What an operation says of its operand: its set is one of the file, and `len` counts characters just when it is of an argument. -/
def OpOk (D : FileSt) (P : Prog) : Op → Prop
  | .set _ s _ => ∃ S, D.psets[s]? = some S
  | .len a arg => arg = P.isArg a
  | .cmp _ a b u => u = (P.isU64 a || P.isU64 b)
  | .range a _ _ u => u = P.isU64 a
  | _ => True

/-- What is known of the value `i` is made from what it is and from its operands. -/
def InfoOk (D : FileSt) (P : Prog) (i : Nat) (v : VInfo) : Prop :=
  match v.key with
  | .op o => (∀ a ∈ o.operands, a < i) ∧ v.iv = o.interval P.iv P.lit ∧
      v.const = (if o.operands.all fun a => (P.const a).isSome then some (o.run D.psets fun a => (P.const a).getD .absent) else none) ∧
      v.origin = (o.origin fun a => P.vals[a]!.origin) ∧ OpOk D P o
  | .num d => v.iv = d.int?.map Iv.point ∧ v.const = some (.lit d.int? d) ∧ v.origin = none
  | .str id => v.iv = none ∧ v.origin = none ∧ ∃ s, D.strs[id]? = some (s, s.length) ∧ v.const = some (.tlit id s s.length)
  | .arg _ | .cap _ => v.const = none

/-- What a program always is. -/
structure ProgOk (D : FileSt) (P : Prog) : Prop where
  ids : ∀ k (i : Nat), P.ids[k]? = some i ↔ ∃ v, P.vals[i]? = some v ∧ v.key = k
  info : ∀ (i : Nat) v, P.vals[i]? = some v → InfoOk D P i v
  /-- Every operation's interval has been checked, a shared one's too. -/
  fits : P.unfit = none → ∀ (i : Nat) v o, P.vals[i]? = some v → v.key = .op o → IvFits v.iv

/-- A program only grows. -/
def Prog.Le (P P' : Prog) : Prop := P.vals.size ≤ P'.vals.size ∧ ∀ (i : Nat) v, P.vals[i]? = some v → P'.vals[i]? = some v

theorem Prog.Le.refl (P : Prog) : P.Le P := ⟨Nat.le_refl _, fun _ _ h => h⟩
theorem Prog.Le.trans {A B C : Prog} (h : A.Le B) (h' : B.Le C) : A.Le C :=
  ⟨Nat.le_trans h.1 h'.1, fun i v hv => h'.2 i v (h.2 i v hv)⟩

theorem getElem?_of_lt {α : Type} [Inhabited α] {a : Array α} {i : Nat} (h : i < a.size) : a[i]? = some a[i]! := by simp [h]
theorem lt_of_getElem? {α : Type} {a : Array α} {i : Nat} {x : α} (h : a[i]? = some x) : i < a.size :=
  (Array.getElem?_eq_some_iff.mp h).1

theorem Prog.Le.get {P P' : Prog} (h : P.Le P') {i : Nat} (hi : i < P.vals.size) : P'.vals[i]! = P.vals[i]! :=
  getElem!_of_getElem? (h.2 i _ (getElem?_of_lt hi))

theorem Prog.sem_size (sets : Array PSet) (lam : Key → V) (P : Prog) : (P.sem sets lam).size = P.vals.size := by
  have := (foldl_push (fun vs (v : VInfo) => v.at sets lam vs) P.vals.toList #[]).1
  rw [Array.foldl_toList] at this
  simpa [Prog.sem] using this

theorem ProgOk.operand {D : FileSt} {P : Prog} (h : ProgOk D P) {i : Nat} (hi : i < P.vals.size) {o : Op}
    (ho : P.vals[i]!.key = .op o) : ∀ a ∈ o.operands, a < i := by
  have := h.info i _ (getElem?_of_lt hi)
  unfold InfoOk at this
  rw [ho] at this; exact this.1

/-- Each value is made from its operands' values. -/
theorem ProgOk.sem_node {D : FileSt} {P : Prog} (h : ProgOk D P) (lam : Key → V) {i : Nat} (hi : i < P.vals.size) :
    (P.sem D.psets lam)[i]! = P.vals[i]!.at D.psets lam (P.sem D.psets lam) := by
  obtain ⟨ys, h1, h2⟩ := (foldl_push (fun vs (v : VInfo) => v.at D.psets lam vs) P.vals.toList #[]).2.2 i (by simpa using hi)
  rw [Array.foldl_toList] at h1 h2
  have e : P.vals.toList[i]! = P.vals[i]! := by simp [hi]
  rw [e] at h2
  simp only [Array.size_empty, Nat.zero_add] at h1 h2
  rw [show P.sem D.psets lam = Array.foldl (fun vs v => vs.push (v.at D.psets lam vs)) #[] P.vals from rfl, h2]
  unfold VInfo.at
  split
  · next o ho => exact run_congr fun a ha => h1 a (h.operand hi ho a ha)
  all_goals rfl

/-- What a program was before it grew is as it was. -/
theorem ProgOk.sem_le {D : FileSt} {P P' : Prog} (h : ProgOk D P) (h' : ProgOk D P') (hl : P.Le P') (lam : Key → V) :
    ∀ i, i < P.vals.size → (P'.sem D.psets lam)[i]! = (P.sem D.psets lam)[i]! := by
  intro i
  induction i using Nat.strongRecOn with
  | _ i ih =>
  intro hi
  rw [h.sem_node lam hi, h'.sem_node lam (Nat.lt_of_lt_of_le hi hl.1), hl.get hi]
  unfold VInfo.at
  split
  · next o ho => exact run_congr fun a ha => ih a (h.operand hi ho a ha) (Nat.lt_trans (h.operand hi ho a ha) hi)
  all_goals rfl

/-- A value that is a literal, or made of literals, is what was worked out when the schema was loaded. -/
theorem ProgOk.sem_const {D : FileSt} {P : Prog} (h : ProgOk D P) (lam : Key → V) : ∀ i, i < P.vals.size → ∀ c,
    P.const i = some c → (P.sem D.psets lam)[i]! = c := by
  intro i
  induction i using Nat.strongRecOn with
  | _ i ih =>
  intro hi c hc
  have hio := h.info i _ (getElem?_of_lt hi)
  rw [h.sem_node lam hi]
  unfold Prog.const at hc
  unfold InfoOk at hio
  unfold VInfo.at
  split at hio
  · next o ho =>
    rw [ho]
    dsimp only
    rw [hio.2.2.1] at hc
    split at hc
    · next ha =>
      cases hc
      refine run_congr fun a h2 => ?_
      have h3 := List.all_eq_true.mp ha a h2
      obtain ⟨c, h4⟩ := Option.isSome_iff_exists.mp h3
      rw [ih a (hio.1 a h2) (Nat.lt_trans (hio.1 a h2) hi) c h4, h4]; rfl
    · cases hc
  · next d hd => rw [hd]; dsimp only; rw [hc]; rfl
  · next d hd => rw [hd]; dsimp only; rw [hc]; rfl
  · next hd => rw [hio] at hc; cases hc
  · next hd => rw [hio] at hc; cases hc

/-- Every value of a program is a text with its length, or a literal of the file's table. -/
theorem ProgOk.sem_ok {D : FileSt} {P : Prog} (h : ProgOk D P) {lam : Key → V} (hl : ∀ k, VOk D (lam k)) :
    ∀ i, i < P.vals.size → VOk D (P.sem D.psets lam)[i]! := by
  intro i
  induction i using Nat.strongRecOn with
  | _ i ih =>
  intro hi
  have hio := h.info i _ (getElem?_of_lt hi)
  rw [h.sem_node lam hi]
  unfold InfoOk at hio
  unfold VInfo.at
  split at hio
  · next o ho =>
    rw [ho]
    have kid : ∀ a ∈ o.operands, VOk D (P.sem D.psets lam)[a]! := fun a h2 => ih a (hio.1 a h2) (Nat.lt_trans (hio.1 a h2) hi)
    dsimp only
    cases o with
    | dflt a d =>
      simp only [Op.run]
      split
      · exact kid d (by simp [Op.operands])
      · exact kid a (by simp [Op.operands])
    | ite c a b =>
      simp only [Op.run]
      split
      · exact kid a (by simp [Op.operands])
      · exact kid b (by simp [Op.operands])
    | len a | neg a | bin _ a b => simp only [Op.run]; split <;> trivial
    | cmp _ a b => simp only [Op.run]; split <;> trivial
    | _ => trivial
  · next d hd => rw [hd]; dsimp only; rw [hio.2.1]; trivial
  · next d hd => rw [hd]; obtain ⟨_, _, s, h1, h2⟩ := hio; dsimp only; rw [h2]; exact h1
  · next hd => rw [hd]; exact hl _
  · next hd => rw [hd]; exact hl _

/-- A new value, unless the program has it. -/
theorem add_prog {D : FileSt} {P : Prog} {v : VInfo} (h : ProgOk D P) (hv : P.ids[v.key]? = none → InfoOk D P P.vals.size v)
    (hf : P.unfit = none → ∀ o, v.key = .op o → IvFits v.iv) {r : Nat} {P' : Prog} (ha : P.add v = (r, P')) :
    ProgOk D P' ∧ P.Le P' ∧ P'.unfit = P.unfit ∧ ∃ w, P'.vals[r]? = some w ∧ w.key = v.key ∧ (P.ids[v.key]? = none → w = v) := by
  unfold Prog.add at ha
  rw [Std.HashMap.get?_eq_getElem?] at ha
  cases hs : P.ids[v.key]? with
  | some i =>
    rw [hs] at ha
    cases ha
    obtain ⟨w, h1, h2⟩ := (h.ids _ _).mp hs
    exact ⟨h, .refl _, rfl, w, h1, h2, fun h => by cases h⟩
  | none =>
    rw [hs] at ha
    cases ha
    have hv := hv hs
    have hle : P.Le { P with ids := P.ids.insert v.key P.vals.size, vals := P.vals.push v } :=
      ⟨by simp, fun i w hw => getElem?_push_some hw⟩
    have old : ∀ {a}, a < P.vals.size → (P.vals.push v)[a]! = P.vals[a]! := fun ha => getElem!_push_lt ha
    have info : ∀ i w, i ≤ P.vals.size → InfoOk D P i w → InfoOk D { P with ids := P.ids.insert v.key P.vals.size, vals := P.vals.push v } i w := by
      intro i w hi hw
      unfold InfoOk at hw ⊢
      split at hw
      · next o ho =>
        obtain ⟨h1, h2, h3, h4, h5⟩ := hw
        have e : ∀ a ∈ o.operands, (P.vals.push v)[a]! = P.vals[a]! := fun a ha => old (Nat.lt_of_lt_of_le (h1 a ha) hi)
        refine ⟨h1, h2.trans ?_, h3.trans ?_, h4.trans ?_, ?_⟩
        · cases o <;> simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at e <;>
            try (first | rfl | (simp only [Op.interval, Prog.iv, Prog.lit, e]; done))
          rename_i op _ _
          cases op <;> simp only [Op.interval, Prog.iv, Prog.lit, e]
        · have e1 : (o.operands.all fun a => (P.const a).isSome) = o.operands.all fun a => ((P.vals.push v)[a]!.const).isSome := by
            rw [Bool.eq_iff_iff, List.all_eq_true, List.all_eq_true]
            exact forall_congr' fun a => forall_congr' fun ha => by rw [e a ha]; rfl
          have e2 : (o.run D.psets fun a => (P.const a).getD .absent) = o.run D.psets fun a => ((P.vals.push v)[a]!.const).getD .absent :=
            run_congr fun a ha => by simp only [Prog.const, e a ha]
          rw [e1, e2]; rfl
        · cases o <;> simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at e <;>
            simp only [Op.origin, e]
        · cases o <;> simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at e <;>
            simp only [OpOk, Prog.isArg, Prog.isU64, e] at h5 ⊢ <;> exact h5
      all_goals exact hw
    refine ⟨⟨fun k i => ?_, fun i w hw => ?_, fun hu i w o hw ho => ?_⟩, hle, rfl, v, by simp, rfl, fun _ => rfl⟩
    · dsimp only
      rw [Std.HashMap.getElem?_insert]
      split
      · next he =>
        rw [beq_iff_eq] at he; subst he
        constructor
        · intro h; cases h; exact ⟨v, by simp, rfl⟩
        · rintro ⟨w, h1, h2⟩
          rw [Array.getElem?_push] at h1
          split at h1
          · next hi => rw [hi]
          · have := (h.ids _ _).mpr ⟨w, h1, h2⟩; rw [hs] at this; cases this
      · next he =>
        rw [h.ids]
        refine exists_congr fun w => and_congr_left fun hk => ?_
        rw [Array.getElem?_push]
        split
        · next hi =>
          subst hi
          constructor
          · intro h; have := lt_of_getElem? h; omega
          · intro h; cases h; exact absurd (beq_iff_eq.mpr hk) he
        · exact Iff.rfl
    · dsimp only at hw
      rw [Array.getElem?_push] at hw
      split at hw
      · next hi => subst hi; cases hw; exact info _ _ (Nat.le_refl _) hv
      · exact info _ _ (Nat.le_of_lt (lt_of_getElem? hw)) (h.info i w hw)
    · dsimp only at hw
      rw [Array.getElem?_push] at hw
      split at hw
      · cases hw; exact hf hu o ho
      · exact h.fits hu i w o hw ho

/-- What is known of an operation, from its operands. -/
def Prog.made (sets : Array PSet) (P : Prog) (o : Op) : VInfo where
  key := .op o
  iv := o.interval P.iv P.lit
  origin := o.origin fun a => P.vals[a]!.origin
  const := if o.operands.all fun a => (P.const a).isSome then some (o.run sets fun a => (P.const a).getD .absent) else none

theorem Prog.op_new {sets : Array PSet} {P : Prog} {o : Op} (h : P.ids[Key.op o]? = none) :
    P.op sets o = (match o.interval P.iv P.lit with
      | some x => if x.fits || P.unfit.isSome then P else { P with unfit := some "an integer expression may not fit 64 bits" }
      | none => P).add (P.made sets o) := by
  unfold Prog.op
  rw [Std.HashMap.get?_eq_getElem?, h]
  simp only
  rfl

/-- An operation: checked once, when the program first has it; a shared one was checked then. -/
theorem op_prog {D : FileSt} {P P' : Prog} {o : Op} {r : Nat} (h : ProgOk D P) (ho : ∀ a ∈ o.operands, a < P.vals.size)
    (hs : OpOk D P o) (ha : P.op D.psets o = (r, P')) :
    ProgOk D P' ∧ P.Le P' ∧ (∃ w, P'.vals[r]? = some w ∧ w.key = .op o) ∧ (P'.unfit = none ↔ P.unfit = none ∧ IvFits (P'.iv r)) := by
  cases hi : P.ids[Key.op o]? with
  | some i =>
    unfold Prog.op at ha
    rw [Std.HashMap.get?_eq_getElem?, hi] at ha
    cases ha
    obtain ⟨w, h1, h2⟩ := (h.ids _ _).mp hi
    refine ⟨h, .refl _, ⟨w, h1, h2⟩, fun hu => ⟨hu, ?_⟩, fun h => h.1⟩
    rw [Prog.iv, getElem!_of_getElem? h1]; exact h.fits hu _ w o h1 h2
  | none =>
    rw [Prog.op_new hi] at ha
    have info : InfoOk D P P.vals.size (P.made D.psets o) := ⟨ho, rfl, rfl, rfl, hs⟩
    have hiv : (P.made D.psets o).iv = o.interval P.iv P.lit := rfl
    have hkey : (P.made D.psets o).key = .op o := rfl
    generalize P.made D.psets o = w at ha info hiv hkey
    rw [← hiv] at ha
    -- The check changes the flag only.
    have go : ∀ {P1 : Prog}, P1.vals = P.vals → P1.ids = P.ids → (P1.unfit = none ↔ P.unfit = none ∧ IvFits w.iv) →
        P1.add w = (r, P') →
        ProgOk D P' ∧ P.Le P' ∧ (∃ w, P'.vals[r]? = some w ∧ w.key = .op o) ∧ (P'.unfit = none ↔ P.unfit = none ∧ IvFits (P'.iv r)) := by
      intro P1 e1 e2 e3 ha
      obtain ⟨v1, i1, u1⟩ := P1
      dsimp only at e1 e2 e3
      subst e1 e2
      have h1 : ProgOk D ⟨P.vals, P.ids, u1⟩ := ⟨h.ids, h.info, fun hu => h.fits (e3.mp hu).1⟩
      obtain ⟨g1, g2, g3, w', g4, g5, g6⟩ := add_prog h1 (fun _ => info) (fun hu _ _ => (e3.mp hu).2) ha
      refine ⟨g1, g2, ⟨w', g4, g5.trans hkey⟩, ?_⟩
      rw [g3, Prog.iv, getElem!_of_getElem? g4, g6 (by rw [hkey]; exact hi)]
      exact e3
    generalize hwi : w.iv = iv at ha go
    cases iv with
    | none => exact go rfl rfl ⟨fun h => ⟨h, fun _ h => (by cases h)⟩, fun h => h.1⟩ ha
    | some x =>
      by_cases hc : (x.fits || P.unfit.isSome) = true
      · simp only [hc, ↓reduceIte] at ha
        refine go rfl rfl ⟨fun h => ⟨h, fun y hy => ?_⟩, fun h => h.1⟩ ha
        cases hy; rw [h] at hc; simpa using hc
      · dsimp only at ha
        rw [ite_eq_right hc] at ha
        refine go (P1 := { P with unfit := some "an integer expression may not fit 64 bits" }) rfl rfl ⟨fun h => (by cases h), fun h => ?_⟩ ha
        rw [h.2 x rfl] at hc; simp at hc

/-- What the number `i` of a set says of its literals: whether the whole numbers among them fit 64 bits. -/
theorem HasSet.fits {D : FileSt} {ls : Array ELit} {i : Nat} (hs : HasSet D ls i) :
    ∃ S, D.psets[i]? = some S ∧ (S.fits = true ↔ ∀ d n, .num d ∈ ls.toList → d.dnum.int? = some n → (Iv.point n).fits = true) := by
  obtain ⟨S, key, h1, h2, h3⟩ := hs
  refine ⟨S, h1, h2.fits.trans ⟨fun h d n hd hn => ?_, fun h d i n hd hn => ?_⟩⟩
  · obtain ⟨i, h4⟩ := (keys_num h3 d.dnum).mpr ⟨d, hd, rfl⟩; exact h _ i n h4 hn
  · obtain ⟨x, h4, rfl⟩ := (keys_num h3 d).mp ⟨i, hd⟩; exact h x n h4 hn

/-- The check of a set changes the flag only. -/
theorem checkSet_same (P : Prog) (v : Nat) (S : Option PSet) : (P.checkSet v S).vals = P.vals ∧ (P.checkSet v S).ids = P.ids := by
  unfold Prog.checkSet; split <;> exact ⟨rfl, rfl⟩

theorem checkSet_prog {D : FileSt} {P : Prog} {ls : Array ELit} {v i : Nat} (h : ProgOk D P) (hs : HasSet D ls i) :
    ProgOk D (P.checkSet v D.psets[i]?) ∧ P.Le (P.checkSet v D.psets[i]?) ∧
      ((P.checkSet v D.psets[i]?).unfit = none ↔ P.unfit = none ∧ SetFits (P.iv v) ls.toList) := by
  obtain ⟨S, h1, h2⟩ := hs.fits
  have key : (P.checkSet v D.psets[i]?).unfit = none ↔ P.unfit = none ∧ SetFits (P.iv v) ls.toList := by
    have e : (P.vals.getD v default).iv = P.iv v := by simp [Prog.iv, Array.getElem!_eq_getD]
    unfold Prog.checkSet SetFits
    rw [h1, e, ← h2]
    cases hu : P.unfit <;> cases P.iv v <;> cases hf : S.fits <;> simp [hu, hf]
  obtain ⟨e1, e2⟩ := checkSet_same P v D.psets[i]?
  generalize P.checkSet v D.psets[i]? = P1 at key e1 e2 ⊢
  obtain ⟨v1, i1, u1⟩ := P1
  dsimp only at e1 e2 key
  subst e1 e2
  exact ⟨⟨h.ids, h.info, fun hu => h.fits (key.mp hu).1⟩, .refl P, key⟩

theorem num_prog {D : FileSt} {P P' : Prog} {d : Dec} {free : Bool} {r : Nat} (h : ProgOk D P) (ha : P.num d free = (r, P')) :
    ProgOk D P' ∧ P.Le P' ∧ (∃ w, P'.vals[r]? = some w ∧ w.key = .num d.dnum) ∧
      (P'.unfit = none ↔ P.unfit = none ∧ (free = true ∨ d.Fits)) := by
  unfold Prog.num at ha
  have go : ∀ {P1 : Prog}, P1.vals = P.vals → P1.ids = P.ids → (P1.unfit = none ↔ P.unfit = none ∧ (free = true ∨ d.Fits)) →
      P1.add { key := .num d.dnum, iv := d.dnum.int?.map Iv.point, const := some (.lit d.dnum.int? d.dnum) } = (r, P') →
      ProgOk D P' ∧ P.Le P' ∧ (∃ w, P'.vals[r]? = some w ∧ w.key = .num d.dnum) ∧
        (P'.unfit = none ↔ P.unfit = none ∧ (free = true ∨ d.Fits)) := by
    intro P1 e1 e2 e3 ha
    have h1 : ProgOk D P1 := by
      obtain ⟨v1, i1, u1⟩ := P1
      dsimp only at e1 e2 e3
      subst e1 e2
      exact ⟨h.ids, h.info, fun hu => h.fits (e3.mp hu).1⟩
    obtain ⟨g1, g2, g3, w, g4, g5, _⟩ := add_prog h1 (fun _ => by unfold InfoOk; exact ⟨rfl, rfl, rfl⟩) (fun _ o ho => by cases ho) ha
    exact ⟨g1, by unfold Prog.Le at g2 ⊢; rw [e1] at g2; exact g2, ⟨w, g4, g5⟩, by rw [g3, e3]⟩
  split at ha
  · next hc =>
    refine go rfl rfl ⟨fun hu => ⟨hu, ?_⟩, fun h => h.1⟩ ha
    rw [hu] at hc
    simp only [Option.isSome_none, Bool.or_false, Bool.or_eq_true] at hc
    rcases hc with (hc | hc) | hc
    · exact .inl hc
    · exact .inr (.inl hc)
    · exact .inr (.inr hc)
  · next hc =>
    refine go (P1 := { P with unfit := some "a number literal that doesn't fit 64 bits" }) rfl rfl ⟨fun hu => (by cases hu), fun hu => ?_⟩ ha
    simp only [Bool.or_eq_true, not_or] at hc
    rcases hu.2 with h1 | h1 | h1
    · exact absurd h1 hc.1.1.1
    · exact absurd h1 hc.1.1.2
    · exact absurd h1 hc.2

theorem str_prog {D : FileSt} {P P' : Prog} {id : Nat} {s : String} {r : Nat} (h : ProgOk D P) (hs : D.strs[id]? = some (s, s.length))
    (ha : P.str id (s, s.length) = (r, P')) :
    ProgOk D P' ∧ P.Le P' ∧ (∃ w, P'.vals[r]? = some w ∧ w.key = .str id) ∧ P'.unfit = P.unfit := by
  obtain ⟨g1, g2, g3, w, g4, g5, _⟩ := add_prog h (fun _ => by unfold InfoOk; exact ⟨rfl, rfl, s, hs, rfl⟩) (fun _ o ho => by cases ho) ha
  exact ⟨g1, g2, ⟨w, g4, g5⟩, g3⟩

end Haus.Compiled
