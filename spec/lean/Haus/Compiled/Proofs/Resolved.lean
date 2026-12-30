import Haus.Compiled.Proofs.FileCounts
import Haus.Compiled.Proofs.Meaning

/-!
# Names resolved (rules.md §3.4, §7.2)

`resolveExp` puts numbers for names: of slots, functions, strings and sets.
What the tables of a file (`FileSt`) hold for those numbers is `FileOk`, and
it only grows (`FileLe`). `resolveExp_ok`: each node that `resolveExp`
gives reads the node that is written (`Reads`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## The monad -/

theorem tick_ok {σ : Type} {n : Nat} {s s' : LoadSt σ} {a : Unit} (h : tick n s = .ok a s') : s'.data = s.data := by
  cases h; rfl

theorem charge_data {σ : Type} {n u o : Nat} {s s' : LoadSt σ} {a : Unit} (h : charge n u o s = .ok a s') : s'.data = s.data := by
  simp only [charge, bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, overBudget, set,
    throw, throwThe, MonadExceptOf.throw] at h
  split at h
  · cases h
  · cases h; rfl

theorem get_ok {σ : Type} {s s' a : LoadSt σ} (h : (get : M σ (LoadSt σ)) s = .ok a s') : a = s ∧ s' = s := by
  cases h; exact ⟨rfl, rfl⟩

theorem modify_ok {σ : Type} {f : LoadSt σ → LoadSt σ} {s s' : LoadSt σ} {a : Unit} (h : (modify f : M σ Unit) s = .ok a s') :
    s' = f s := by
  cases h; rfl

theorem need_same {σ : Type} {b : Bool} {u o : Nat} {r : String} {s s' : LoadSt σ} {a : Unit}
    (h : (if b then pure () else badRule u o r : M σ Unit) s = .ok a s') : b = true ∧ s' = s := by
  cases b
  · cases h
  · cases h; exact ⟨rfl, rfl⟩

theorem guard_ok {σ α β : Type} {c : Prop} [Decidable c] {unit off : Nat} {reason : String} {f : α → M σ β} {g : M σ β}
    {s s' : LoadSt σ} {x : β} (h : (if c then ((badRule unit off reason : M σ α) >>= f) else g) s = .ok x s') :
    ¬ c ∧ g s = .ok x s' := by
  by_cases hc : c
  · rw [ite_eq_left hc] at h; exact (badRule_bind h).elim
  · rw [ite_eq_right hc] at h; exact ⟨hc, h⟩

/-! ## The tables of a file -/

/-- The key a set has: numbers by their value, strings by their number. -/
def KeyOf (D : FileSt) (l : ELit) (k : Bool × DNum × Nat) : Prop :=
  match l with
  | .num d => k = (true, d.dnum, 0)
  | .str s => ∃ i, k = (false, .zero, i) ∧ D.strIds[s]? = some i

/-- A set made ready holds the literals of its key. -/
structure SetOk (D : FileSt) (S : PSet) (key : List (Bool × DNum × Nat)) : Prop where
  ints : ∀ n, S.ints.has (lookupSteps key.length) n = true ↔ ∃ d i, (true, d, i) ∈ key ∧ d.int? = some n
  decs : ∀ d, S.decs.has (lookupSteps key.length) d = true ↔ ∃ i, (true, d, i) ∈ key
  ids : ∀ i, S.ids.has (lookupSteps key.length) i = true ↔ ∃ d, (false, d, i) ∈ key
  strs : ∀ s, S.strs.has (lookupSteps key.length) s = true ↔ ∃ i d, (false, d, i) ∈ key ∧ D.strIds[s]? = some i
  fits : S.fits = true ↔ ∀ d i n, (true, d, i) ∈ key → d.int? = some n → (RuleLang.Iv.point n).fits = true

/-- What the tables of a file always hold. -/
structure TabsOk (D : FileSt) : Prop where
  ids : ∀ (s : String) i, D.strIds[s]? = some i ↔ D.strs[i]? = some (s, s.length)
  len : ∀ (i : Nat) (s : String) n, D.strs[i]? = some (s, n) → n = s.length
  sets : ∀ (key : Array (Bool × DNum × Nat)) i, D.setIds[key]? = some i → ∃ S, D.psets[i]? = some S ∧ SetOk D S key.toList ∧
    ∀ d i, (false, d, i) ∈ key → ∃ s : String, D.strIds[s]? = some i

/-- The tables only grow; of a function, only its kinds are found. -/
structure FileLe (D D' : FileSt) : Prop where
  strs : ∀ (i : Nat) x, D.strs[i]? = some x → D'.strs[i]? = some x
  ids : ∀ (s : String) i, D.strIds[s]? = some i → D'.strIds[s]? = some i
  psets : ∀ (i : Nat) S, D.psets[i]? = some S → D'.psets[i]? = some S
  size : D.fns.size ≤ D'.fns.size
  fns : ∀ (f : Nat) F, D.fns[f]? = some F → ∃ F', D'.fns[f]? = some F' ∧ F'.body = F.body ∧ F'.arity = F.arity ∧
    ∀ k, F.kinds = some k → F'.kinds = some k ∧ F'.free = F.free

theorem FileLe.refl (D : FileSt) : FileLe D D :=
  ⟨fun _ _ h => h, fun _ _ h => h, fun _ _ h => h, Nat.le_refl _, fun _ F h => ⟨F, h, rfl, rfl, fun _ h => ⟨h, rfl⟩⟩⟩

theorem FileLe.trans {A B C : FileSt} (h : FileLe A B) (h' : FileLe B C) : FileLe A C where
  strs i x hx := h'.strs i x (h.strs i x hx)
  ids s i hx := h'.ids s i (h.ids s i hx)
  psets i S hx := h'.psets i S (h.psets i S hx)
  size := Nat.le_trans h.size h'.size
  fns f F hF := by
    obtain ⟨F', h1, h2, h3, h4⟩ := h.fns f F hF
    obtain ⟨F'', h5, h6, h7, h8⟩ := h'.fns f F' h1
    refine ⟨F'', h5, h6.trans h2, h7.trans h3, fun k hk => ?_⟩
    obtain ⟨h9, h10⟩ := h4 k hk
    obtain ⟨h11, h12⟩ := h8 k h9
    exact ⟨h11, h12.trans h10⟩

theorem KeyOf.mono {D D' : FileSt} (h : FileLe D D') {l : ELit} {k : Bool × DNum × Nat} (hk : KeyOf D l k) : KeyOf D' l k := by
  cases l with
  | num d => exact hk
  | str s => obtain ⟨i, h1, h2⟩ := hk; exact ⟨i, h1, h.ids s i h2⟩

theorem getElem?_push_some {α : Type} {a : Array α} {i : Nat} {x y : α} (h : a[i]? = some x) : (a.push y)[i]? = some x := by
  have : i < a.size := (Array.getElem?_eq_some_iff.mp h).1
  rw [Array.getElem?_push_lt this]; rw [Array.getElem?_eq_some_iff] at h; obtain ⟨_, h⟩ := h; rw [h]

/-- What only the functions of a file have changed. -/
theorem TabsOk.congr {D D' : FileSt} (h : TabsOk D) (h1 : D'.strs = D.strs) (h2 : D'.strIds = D.strIds) (h3 : D'.setIds = D.setIds)
    (h4 : D'.psets = D.psets) : TabsOk D' := by
  refine ⟨by rw [h1, h2]; exact h.ids, by rw [h1]; exact h.len, ?_⟩
  rw [h2, h3, h4]
  intro key i hi
  obtain ⟨S, a, b, c⟩ := h.sets key i hi
  exact ⟨S, a, ⟨b.ints, b.decs, b.ids, by rw [h2]; exact b.strs, b.fits⟩, c⟩

theorem strId_ok {s : String} {t t' : LoadSt FileSt} {i : Nat} (hD : TabsOk t.data) (h : strId s t = .ok i t') :
    TabsOk t'.data ∧ FileLe t.data t'.data ∧ t'.data.strs[i]? = some (s, s.length) ∧ t'.data.fns = t.data.fns := by
  unfold strId at h
  obtain ⟨a, t1, h0, h1⟩ := bind_ok h
  clear h
  obtain ⟨rfl, rfl⟩ := get_ok h0
  have h := h1
  clear h1
  rw [Std.HashMap.get?_eq_getElem?] at h
  cases hs : t1.data.strIds[s]? with
  | some j =>
    rw [hs] at h
    obtain ⟨rfl, rfl⟩ := pure_ok h
    exact ⟨hD, .refl _, (hD.ids s j).mp hs, rfl⟩
  | none =>
    rw [hs] at h
    cases h
    dsimp only
    have hle : FileLe t1.data { t1.data with strs := t1.data.strs.push (s, s.length), strIds := t1.data.strIds.insert s t1.data.strs.size } := by
      refine ⟨fun i x h => getElem?_push_some h, fun u i h => ?_, fun _ _ h => h, Nat.le_refl _,
        fun _ F h => ⟨F, h, rfl, rfl, fun _ h => ⟨h, rfl⟩⟩⟩
      rw [Std.HashMap.getElem?_insert]
      split
      · next he => rw [beq_iff_eq] at he; subst he; rw [hs] at h; cases h
      · exact h
    refine ⟨⟨fun u i => ?_, fun i u n h => ?_, fun key i h => ?_⟩, hle, by simp, rfl⟩
    · dsimp only
      rw [Std.HashMap.getElem?_insert]
      split
      · next he =>
        rw [beq_iff_eq] at he; subst he
        constructor
        · intro h; cases h; simp
        · intro h
          rw [Array.getElem?_push] at h
          split at h
          · next hi => rw [hi]
          · rw [← hD.ids, hs] at h; cases h
      · next he =>
        rw [hD.ids, Array.getElem?_push]
        split
        · next hi =>
          subst hi
          constructor
          · intro h; have := (Array.getElem?_eq_some_iff.mp h).1; omega
          · intro h; simp only [Option.some.injEq, Prod.mk.injEq] at h; exact absurd h.1 (by simpa using he)
        · exact Iff.rfl
    · dsimp only at h
      rw [Array.getElem?_push] at h
      split at h
      · cases h; rfl
      · exact hD.len i u n h
    · obtain ⟨S, h1, h2, h3⟩ := hD.sets key i h
      refine ⟨S, h1, ⟨h2.ints, h2.decs, h2.ids, fun u => ?_, h2.fits⟩, fun d i hk => ?_⟩
      · rw [h2.strs]
        constructor
        · rintro ⟨i, d, a1, a2⟩; exact ⟨i, d, a1, hle.ids _ _ a2⟩
        · rintro ⟨i, d, a1, a2⟩
          obtain ⟨u', hu⟩ := h3 d i (by simpa using a1)
          have h4 := hle.ids _ _ hu
          dsimp only at a2
          refine ⟨i, d, a1, ?_⟩
          rw [Std.HashMap.getElem?_insert] at a2
          split at a2
          · cases a2
            have := (Array.getElem?_eq_some_iff.mp ((hD.ids _ _).mp hu)).1
            omega
          · exact a2
      · obtain ⟨u, hu⟩ := h3 d i hk
        exact ⟨u, hle.ids _ _ hu⟩

/-- The keys of a list of literals. -/
inductive Keys (D : FileSt) : List ELit → List (Bool × DNum × Nat) → Prop
  | nil : Keys D [] []
  | cons {l : ELit} {k : Bool × DNum × Nat} {ls : List ELit} {ks : List (Bool × DNum × Nat)} :
      KeyOf D l k → Keys D ls ks → Keys D (l :: ls) (k :: ks)

theorem Keys.mono {D D' : FileSt} (h : FileLe D D') {ls : List ELit} {ks : List (Bool × DNum × Nat)} (hk : Keys D ls ks) :
    Keys D' ls ks := by
  induction hk with
  | nil => exact .nil
  | cons h1 _ ih => exact .cons (h1.mono h) ih

theorem Keys.congr {D D' : FileSt} (h : D'.strIds = D.strIds) {ls : List ELit} {ks : List (Bool × DNum × Nat)} (hk : Keys D ls ks) :
    Keys D' ls ks := by
  induction hk with
  | nil => exact .nil
  | @cons l k _ _ h1 _ ih =>
    refine .cons ?_ ih
    cases l with
    | num d => exact h1
    | str s => obtain ⟨i, a, b⟩ := h1; exact ⟨i, a, by rw [h]; exact b⟩

theorem litKeys_ok : ∀ {ls : List ELit} {key key' : Array (Bool × DNum × Nat)} {t t' : LoadSt FileSt}, TabsOk t.data →
    litKeys ls key t = .ok key' t' →
    TabsOk t'.data ∧ FileLe t.data t'.data ∧ (∃ ks, key'.toList = key.toList ++ ks ∧ Keys t'.data ls ks) ∧ t'.data.fns = t.data.fns := by
  intro ls
  induction ls with
  | nil =>
    intro key key' t t' hD h
    obtain ⟨rfl, rfl⟩ := pure_ok h
    exact ⟨hD, .refl _, ⟨[], by simp, .nil⟩, rfl⟩
  | cons l ls ih =>
    intro key key' t t' hD h
    cases l with
    | num d =>
      obtain ⟨h1, h2, ⟨ks, h3, h5⟩, h4⟩ := ih hD h
      exact ⟨h1, h2, ⟨_ :: ks, by rw [h3]; simp, .cons rfl h5⟩, h4⟩
    | str s =>
      obtain ⟨i, t1, h0, h⟩ := bind_ok h
      obtain ⟨a1, a2, a3, a4⟩ := strId_ok hD h0
      obtain ⟨h1, h2, ⟨ks, h3, h5⟩, h4⟩ := ih a1 h
      exact ⟨h1, a2.trans h2, ⟨_ :: ks, by rw [h3]; simp, .cons ⟨i, rfl, h2.ids _ _ ((a1.ids s i).mpr a3)⟩ h5⟩, h4.trans a4⟩

theorem Keys.length {D : FileSt} {ls : List ELit} {ks : List (Bool × DNum × Nat)} (h : Keys D ls ks) : ls.length = ks.length := by
  induction h with
  | nil => rfl
  | cons _ _ ih => simp [ih]

theorem keys_nums {D : FileSt} {ls : List ELit} {ks : List (Bool × DNum × Nat)} (h : Keys D ls ks) (d : DNum) :
    d ∈ setNums ls ↔ ∃ i, (true, d, i) ∈ ks := by
  induction h with
  | nil => simp [setNums]
  | @cons l k ls ks h1 _ ih =>
    cases l with
    | num x =>
      cases h1
      simp only [setNums, List.filterMap_cons, List.mem_cons, Prod.mk.injEq, true_and] at ih ⊢
      rw [ih]
      constructor
      · rintro (rfl | ⟨i, h⟩)
        · exact ⟨0, .inl ⟨rfl, rfl⟩⟩
        · exact ⟨i, .inr h⟩
      · rintro ⟨i, ⟨rfl, _⟩ | h⟩
        · exact .inl rfl
        · exact .inr ⟨i, h⟩
    | str s =>
      obtain ⟨j, rfl, _⟩ := h1
      simpa [setNums] using ih

theorem keys_strs {D : FileSt} (hi : ∀ (s : String) (s' : String) i, D.strIds[s]? = some i → D.strIds[s']? = some i → s = s')
    {ls : List ELit} {ks : List (Bool × DNum × Nat)} (h : Keys D ls ks) (s : String) :
    s ∈ setStrs ls ↔ ∃ i d, (false, d, i) ∈ ks ∧ D.strIds[s]? = some i := by
  induction h with
  | nil => simp [setStrs]
  | @cons l k ls ks h1 _ ih =>
    cases l with
    | num x =>
      cases h1
      simpa [setStrs] using ih
    | str u =>
      obtain ⟨j, rfl, hj⟩ := h1
      simp only [setStrs, List.filterMap_cons, List.mem_cons, Prod.mk.injEq, true_and] at ih ⊢
      rw [ih]
      constructor
      · rintro (rfl | ⟨i, d, h, h2⟩)
        · exact ⟨j, _, .inl ⟨rfl, rfl⟩, hj⟩
        · exact ⟨i, d, .inr h, h2⟩
      · rintro ⟨i, d, ⟨_, rfl⟩ | h, h2⟩
        · exact .inl (hi _ _ _ h2 hj)
        · exact .inr ⟨i, d, h, h2⟩

/-- **The sorted sets hold the literals of their key**, and a lookup of as many rounds as it counts finds them. -/
theorem PSet.of_ok {D : FileSt} (hi : ∀ (s : String) (s' : String) i, D.strIds[s]? = some i → D.strIds[s']? = some i → s = s')
    {ls : List ELit} {ks : List (Bool × DNum × Nat)} (h : Keys D ls ks) : SetOk D (.of ls ks) ks := by
  have hl := h.length
  have ln : (setNums ls).length ≤ ks.length := hl ▸ List.length_filterMap_le _ _
  refine ⟨fun n => ?_, fun d => ?_, fun i => ?_, fun s => ?_, ?_⟩
  rotate_left 4
  · dsimp only [PSet.of]
    simp only [List.all_eq_true, List.mem_filterMap]
    constructor
    · exact fun hf d i n h1 h2 => hf n ⟨d, (keys_nums h d).mpr ⟨i, h1⟩, h2⟩
    · rintro hf n ⟨d, h1, h2⟩; obtain ⟨i, h3⟩ := (keys_nums h d).mp h1; exact hf d i n h3 h2
  · dsimp only [PSet.of]
    rw [Sorted.has_iff (Nat.le_trans (List.length_filterMap_le _ _) ln), List.mem_filterMap]
    constructor
    · rintro ⟨d, h1, h2⟩; obtain ⟨i, h3⟩ := (keys_nums h d).mp h1; exact ⟨d, i, h3, h2⟩
    · rintro ⟨d, i, h1, h2⟩; exact ⟨d, (keys_nums h d).mpr ⟨i, h1⟩, h2⟩
  · dsimp only [PSet.of]; rw [Sorted.has_iff ln]; exact keys_nums h d
  · dsimp only [PSet.of]
    rw [Sorted.has_iff (by rw [setStrIds]; exact List.length_filterMap_le _ _), setStrIds, List.mem_filterMap]
    constructor
    · rintro ⟨⟨b, d, j⟩, h1, h2⟩
      cases b <;> simp at h2
      subst h2; exact ⟨d, h1⟩
    · rintro ⟨d, h1⟩; exact ⟨_, h1, rfl⟩
  · dsimp only [PSet.of]; rw [Sorted.has_iff (hl ▸ List.length_filterMap_le _ _)]; exact keys_strs hi h s

/-- What the set with the number `i` holds: the literals `ls`. -/
def HasSet (D : FileSt) (ls : Array ELit) (i : Nat) : Prop :=
  ∃ S key, D.psets[i]? = some S ∧ SetOk D S key ∧ Keys D ls.toList key

theorem TabsOk.inj {D : FileSt} (h : TabsOk D) (s s' : String) (i : Nat) (h1 : D.strIds[s]? = some i)
    (h2 : D.strIds[s']? = some i) : s = s' := by
  have a := (h.ids s i).mp h1; have b := (h.ids s' i).mp h2
  rw [a] at b; cases b; rfl

theorem setId_ok {ls : Array ELit} {t t' : LoadSt FileSt} {i : Nat} (hD : TabsOk t.data) (h : setId ls t = .ok i t') :
    TabsOk t'.data ∧ FileLe t.data t'.data ∧ HasSet t'.data ls i ∧ t'.data.fns = t.data.fns := by
  unfold setId at h
  obtain ⟨_, t1, h0, h1⟩ := bind_ok h
  clear h
  have e0 := tick_ok h0
  obtain ⟨key, t2, h2, h3⟩ := bind_ok h1
  obtain ⟨a1, a2, ⟨ks, a3, a4⟩, a5⟩ := litKeys_ok (by rw [e0]; exact hD) h2
  rw [e0] at a2 a5
  have a3 : key.toList = ks := by simpa using a3
  obtain ⟨a, t3, h4, h5⟩ := bind_ok h3
  obtain ⟨rfl, rfl⟩ := get_ok h4
  clear h0 h1 h2 h3 h4
  rw [Std.HashMap.get?_eq_getElem?] at h5
  cases hs : t3.data.setIds[key]? with
  | some j =>
    rw [hs] at h5
    obtain ⟨rfl, rfl⟩ := pure_ok h5
    obtain ⟨S, b1, b2, _⟩ := a1.sets key _ hs
    exact ⟨a1, a2, ⟨S, ks, b1, a3 ▸ b2, a4⟩, a5⟩
  | none =>
    rw [hs] at h5
    cases h5
    have b1 : SetOk t3.data (.of ls.toList key.toList) key.toList := PSet.of_ok a1.inj (by rw [a3]; exact a4)
    have b2 : ∀ d i, (false, d, i) ∈ key → ∃ s : String, t3.data.strIds[s]? = some i := by
      have key : ∀ {ls : List ELit} {ks : List (Bool × DNum × Nat)}, Keys t3.data ls ks → ∀ d i, (false, d, i) ∈ ks →
          ∃ s : String, t3.data.strIds[s]? = some i := by
        intro ls ks hk
        induction hk with
        | nil => intro d i h; cases h
        | @cons l k ls ks h1 _ ih =>
          intro d i h
          rcases List.mem_cons.mp h with h | h
          · subst h
            cases l with
            | num d => cases h1
            | str s => obtain ⟨j, h2, h3⟩ := h1; cases h2; exact ⟨s, h3⟩
          · exact ih d i h
      intro d i hi
      exact key a4 d i (by rw [← a3]; simpa using hi)
    dsimp only
    refine ⟨⟨a1.ids, a1.len, fun key' i h => ?_⟩, a2.trans ⟨fun _ _ h => h, fun _ _ h => h, fun i S h => getElem?_push_some h,
      Nat.le_refl _, fun _ F h => ⟨F, h, rfl, rfl, fun _ h => ⟨h, rfl⟩⟩⟩, ⟨_, ks, Array.getElem?_push_size, ⟨?_, ?_, ?_, ?_, ?_⟩, ?_⟩, a5⟩
    · dsimp only at h
      rw [Std.HashMap.getElem?_insert] at h
      split at h
      · next he =>
        rw [beq_iff_eq] at he; subst he; cases h
        exact ⟨_, Array.getElem?_push_size, ⟨b1.ints, b1.decs, b1.ids, b1.strs, b1.fits⟩, b2⟩
      · obtain ⟨S, c1, c2, c3⟩ := a1.sets key' i h
        exact ⟨S, getElem?_push_some c1, ⟨c2.ints, c2.decs, c2.ids, c2.strs, c2.fits⟩, c3⟩
    · rw [← a3]; exact b1.ints
    · rw [← a3]; exact b1.decs
    rotate_left 2
    · rw [← a3]; exact b1.fits
    rotate_left 1
    · rw [← a3]; exact b1.ids
    · rw [← a3]; exact b1.strs
    · refine Keys.congr ?_ a4; rfl

/-! ## Nodes -/

/-- The fraction-free number literal at a place of a written expression. -/
def Exp.NumAt (e : Exp) (a : Nat) : Prop := ∃ d, e[a]! = .num d ∧ d.frac = false

/-- The literal that `*`, `div` and `mod` ask for where they are written. -/
def BinWritten (e : Exp) (op : BinOp) (a b : Nat) : Prop :=
  match op with
  | .mul => e.NumAt a ∨ e.NumAt b
  | .div | .mod => ∃ d, e[b]! = .num d ∧ d.frac = false ∧ d.neg = false ∧ 0 < d.digits
  | _ => True

/-- The resolved node reads the written one: its names stand for their numbers. -/
def Reads (sc : Scope) (D : FileSt) (e : Exp) : ENode → RNode → Prop
  | .num d, .num d' => d = d'
  | .str s, .str i => D.strs[i]? = some (s, s.length)
  | .var x, .slot i | .var x, .name i => sc.slots[x]? = some i
  | .dflt x d, .dflt i d' j => sc.slots[x]? = some i ∧ d = d' ∧ (∀ s, d = .str s → D.strs[j]? = some (s, s.length)) ∧ sc.inFn = false
  | .has as, .has i => sc.inFn = false ∧ ∃ a x, as.toList = [a] ∧ e[a]! = .var x ∧ sc.slots[x]? = some i
  | .len as, .len a => as.toList = [a]
  | .call f as, .call k as' => as = as' ∧ sc.fns[f]? = some k ∧ ∃ F, D.fns[k]? = some F ∧ as.size = F.arity
  | .paren a, .paren a' | .neg a, .neg a' | .not a, .not a' => a = a'
  | .bin o a b, .bin o' a' b' => o = o' ∧ a = a' ∧ b = b' ∧ BinWritten e o a b
  | .cmp o a b, .cmp o' a' b' => o = o' ∧ a = a' ∧ b = b'
  | .set a ls, .set a' ls' i => a = a' ∧ ls = ls' ∧ HasSet D ls i
  | .range a b c, .range a' b' c' | .ite a b c, .ite a' b' c' => a = a' ∧ b = b' ∧ c = c'
  | .and a b, .and a' b' | .or a b, .or a' b' => a = a' ∧ b = b'
  | _, _ => False

theorem HasSet.mono {D D' : FileSt} (h : FileLe D D') (hD : TabsOk D') {ls : Array ELit} {i : Nat}
    (hs : HasSet D ls i) : HasSet D' ls i := by
  obtain ⟨S, key, h1, h2, h3⟩ := hs
  refine ⟨S, key, h.psets _ _ h1, ⟨h2.ints, h2.decs, h2.ids, fun s => ?_, h2.fits⟩, h3.mono h⟩
  rw [h2.strs]
  constructor
  · rintro ⟨i, d, a, b⟩; exact ⟨i, d, a, h.ids _ _ b⟩
  · rintro ⟨i, d, a, b⟩
    -- The string with that number is one of the literals, known before.
    have : ∃ s' : String, D.strIds[s']? = some i := by
      clear h2 b h1
      generalize ls.toList = l at h3
      induction h3 with
      | nil => cases a
      | @cons l k ls ks h4 _ ih =>
        rcases List.mem_cons.mp a with a | a
        · subst a
          cases l with
          | num d => cases h4
          | str s => obtain ⟨j, h5, h6⟩ := h4; cases h5; exact ⟨s, h6⟩
        · exact ih a
    obtain ⟨s', hs'⟩ := this
    have h4 := hD.inj s s' i b (h.ids _ _ hs')
    subst h4; exact ⟨i, d, a, hs'⟩

theorem Reads.mono {D D' : FileSt} (h : FileLe D D') (hD : TabsOk D') {sc : Scope} {e : Exp} {n : ENode} {r : RNode}
    (hr : Reads sc D e n r) : Reads sc D' e n r := by
  cases n <;> cases r <;> simp only [Reads] at hr ⊢ <;> try first | exact hr | exact h.strs _ _ hr
  · exact ⟨hr.1, hr.2.1, fun s hs => h.strs _ _ (hr.2.2.1 s hs), hr.2.2.2⟩
  · obtain ⟨h1, h2, F, h3, h4⟩ := hr
    obtain ⟨F', h5, _, h6, _⟩ := h.fns _ _ h3
    exact ⟨h1, h2, F', h5, by rw [h6]; exact h4⟩
  · exact ⟨hr.1, hr.2.1, hr.2.2.mono h hD⟩

/-- What the kinds and the values of a function rest on. -/
def Fn.core (F : Fn) : Array RNode × Nat × Array Bool × Option (Array Kind × Kind) := (F.body, F.arity, F.free, F.kinds)

/-- The functions are the same, but for which are called. -/
def FnsSame (D D' : FileSt) : Prop := ∀ f : Nat, (D'.fns[f]?).map Fn.core = (D.fns[f]?).map Fn.core

theorem FnsSame.of_eq {D D' : FileSt} (h : D'.fns = D.fns) : FnsSame D D' := fun f => by rw [h]
theorem FnsSame.trans {A B C : FileSt} (h : FnsSame A B) (h' : FnsSame B C) : FnsSame A C := fun f => (h' f).trans (h f)

/-- Of the nodes before, a node changes at most the name in its `has(x)`. -/
def Renamed (sc : Scope) (e : Exp) (out out' : Array RNode) : Prop :=
  out' = out ∨ ∃ a k x, out' = out.set! a (.name k) ∧ e[a]! = .var x ∧ sc.slots[x]? = some k

theorem slotOf_ok {sc : Scope} {x : String} {unit off : Nat} {r : String} {t t' : LoadSt FileSt} {i : Nat}
    (h : (match sc.slots.get? x with | some i => pure i | none => badRule unit off r : RM Nat) t = .ok i t') :
    sc.slots[x]? = some i ∧ t' = t := by
  rw [Std.HashMap.get?_eq_getElem?] at h
  cases hs : sc.slots[x]? with
  | some j => rw [hs] at h; obtain ⟨rfl, rfl⟩ := pure_ok h; exact ⟨rfl, rfl⟩
  | none => rw [hs] at h; cases h

theorem resolveNode_ok {sc : Scope} {e : Exp} {unit off : Nat} {out out' : Array RNode} {n : ENode} {r : RNode} {w : Nat}
    {t t' : LoadSt FileSt} (hD : TabsOk t.data) (hf : ∀ (f : String) k, sc.fns[f]? = some k → k < t.data.fns.size)
    (h : resolveNode sc e unit off out n t = .ok (out', r, w) t') :
    TabsOk t'.data ∧ FileLe t.data t'.data ∧ FnsSame t.data t'.data ∧ Reads sc t'.data e n r ∧ Renamed sc e out out' := by
  have same : ∀ {o' r' w'} {t t' : LoadSt FileSt}, (pure (o', r', w') : RM (Array RNode × RNode × Nat)) t = .ok (out', r, w) t' →
      o' = out' ∧ r' = r ∧ t = t' := by
    intro o' r' w' t t' h
    obtain ⟨h1, h2⟩ := pure_ok h
    simp only [Prod.mk.injEq] at h1
    exact ⟨h1.1, h1.2.1, h2⟩
  have refl := And.intro hD (And.intro (FileLe.refl t.data) (FnsSame.of_eq (D := t.data) rfl))
  unfold resolveNode at h
  dsimp only at h
  cases n with
  | num d => obtain ⟨rfl, rfl, rfl⟩ := same h; exact ⟨refl.1, refl.2.1, refl.2.2, rfl, .inl rfl⟩
  | str s =>
    obtain ⟨i, t1, h1, h2⟩ := bind_ok h
    obtain ⟨rfl, rfl, rfl⟩ := same h2
    obtain ⟨a1, a2, a3, a4⟩ := strId_ok hD h1
    exact ⟨a1, a2, .of_eq a4, a3, .inl rfl⟩
  | var x =>
    obtain ⟨i, t1, h1, h2⟩ := bind_ok h
    obtain ⟨rfl, rfl, rfl⟩ := same h2
    obtain ⟨h3, rfl⟩ := slotOf_ok h1
    exact ⟨refl.1, refl.2.1, refl.2.2, h3, .inl rfl⟩
  | dflt x d =>
    dsimp only at h
    split at h
    · cases h
    · next hc =>
      obtain ⟨i, t1, h1, h2⟩ := bind_ok h
      obtain ⟨h3, rfl⟩ := slotOf_ok h1
      cases d with
      | num d =>
        obtain ⟨rfl, rfl, rfl⟩ := same h2
        exact ⟨refl.1, refl.2.1, refl.2.2, ⟨h3, rfl, fun _ h => (by cases h), by simpa using hc⟩, .inl rfl⟩
      | str s =>
        obtain ⟨j, t2, h4, h5⟩ := bind_ok h2
        obtain ⟨rfl, rfl, rfl⟩ := same h5
        obtain ⟨a1, a2, a3, a4⟩ := strId_ok hD h4
        exact ⟨a1, a2, .of_eq a4, ⟨h3, rfl, fun s h => by cases h; exact a3, by simpa using hc⟩, .inl rfl⟩
  | has as =>
    dsimp only at h
    split at h
    · cases h
    · next hc =>
      cases ha : as.toList with
      | nil => rw [ha] at h; cases h
      | cons a l =>
        cases l with
        | cons b l => rw [ha] at h; cases h
        | nil =>
          rw [ha] at h
          dsimp only at h
          cases hx : e[a]! with
          | var x =>
            rw [hx] at h
            obtain ⟨i, t1, h1, h2⟩ := bind_ok h
            obtain ⟨h3, rfl⟩ := slotOf_ok h1
            obtain ⟨rfl, rfl, rfl⟩ := same h2
            exact ⟨refl.1, refl.2.1, refl.2.2, ⟨by simpa using hc, a, x, ha, hx, h3⟩, .inr ⟨a, i, x, rfl, hx, h3⟩⟩
          | _ => rw [hx] at h; cases h
  | len as =>
    dsimp only at h
    cases ha : as.toList with
    | nil => rw [ha] at h; cases h
    | cons a l =>
      cases l with
      | cons b l => rw [ha] at h; cases h
      | nil => rw [ha] at h; obtain ⟨rfl, rfl, rfl⟩ := same h; exact ⟨refl.1, refl.2.1, refl.2.2, ha, .inl rfl⟩
  | call f as =>
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    have e1 := tick_ok h1
    rw [Std.HashMap.get?_eq_getElem?] at h2
    cases hk : sc.fns[f]? with
    | none => rw [hk] at h2; cases h2
    | some k =>
      rw [hk] at h2
      obtain ⟨a, t2, h3, h4⟩ := bind_ok h2
      obtain ⟨rfl, rfl⟩ := get_ok h3
      rw [← e1] at hD hf ⊢
      clear refl
      have hlt := hf f k hk
      split at h4
      · cases h4
      · next hs =>
        have hF : t2.data.fns[k]? = some t2.data.fns[k]! := by simp [hlt]
        generalize t2.data.fns[k]! = F at *
        have hs : as.size = F.arity := by simpa using hs
        split at h4
        · obtain ⟨_, t3, h5, h6⟩ := bind_ok h4
          obtain ⟨rfl, rfl, rfl⟩ := same h6
          have e2 := modify_ok h5
          subst e2
          have hget : ∀ f, (t2.data.fns.modify k fun F => { F with called := true })[f]? =
              (t2.data.fns[f]?).map fun F => if f = k then { F with called := true } else F := by
            intro f; rw [Array.getElem?_modify]
            by_cases hfk : k = f
            · subst hfk; simp
            · simp [hfk, Ne.symm hfk]
          have hle : FileLe t2.data { t2.data with fns := t2.data.fns.modify k fun F => { F with called := true } } := by
            refine ⟨fun _ _ h => h, fun _ _ h => h, fun _ _ h => h, by simp, fun f F hF => ?_⟩
            dsimp only
            rw [hget, hF]
            refine ⟨_, rfl, ?_⟩
            split <;> exact ⟨rfl, rfl, fun _ h => ⟨h, rfl⟩⟩
          refine ⟨hD.congr rfl rfl rfl rfl, hle, fun f => ?_, ?_, .inl rfl⟩
          · dsimp only
            rw [hget, Option.map_map]
            congr 1
            funext F
            simp only [Function.comp_apply]
            split <;> rfl
          · obtain ⟨F', a1, _, a3, _⟩ := hle.fns k F hF
            exact ⟨rfl, hk, F', a1, by rw [a3]; exact hs⟩
        · obtain ⟨rfl, rfl, rfl⟩ := same h4
          exact ⟨hD, .refl _, .of_eq rfl, ⟨rfl, hk, F, hF, hs⟩, .inl rfl⟩
  | paren a | neg a | not a => obtain ⟨rfl, rfl, rfl⟩ := same h; exact ⟨refl.1, refl.2.1, refl.2.2, rfl, .inl rfl⟩
  | and a b | or a b => obtain ⟨rfl, rfl, rfl⟩ := same h; exact ⟨refl.1, refl.2.1, refl.2.2, ⟨rfl, rfl⟩, .inl rfl⟩
  | cmp o a b | range a b c | ite a b c =>
    obtain ⟨rfl, rfl, rfl⟩ := same h; exact ⟨refl.1, refl.2.1, refl.2.2, ⟨rfl, rfl, rfl⟩, .inl rfl⟩
  | set a ls =>
    obtain ⟨i, t1, h1, h2⟩ := bind_ok h
    obtain ⟨rfl, rfl, rfl⟩ := same h2
    obtain ⟨a1, a2, a3, a4⟩ := setId_ok hD h1
    exact ⟨a1, a2, .of_eq a4, ⟨rfl, rfl, a3⟩, .inl rfl⟩
  | bin op a b =>
    have num : ∀ a : Nat, (match e[a]! with | ENode.num d => !d.frac | _ => false) = true → e.NumAt a := by
      intro a h
      cases hd : e[a]! <;> rw [hd] at h <;> try cases h
      exact ⟨_, hd, by simpa using h⟩
    have posi : ∀ b : Nat, (match e[b]! with | ENode.num d => !d.frac && !d.neg && decide (d.digits > 0) | _ => false) = true →
        ∃ d, e[b]! = ENode.num d ∧ d.frac = false ∧ d.neg = false ∧ 0 < d.digits := by
      intro b h
      cases hd : e[b]! <;> rw [hd] at h <;> try cases h
      simp only [Bool.and_eq_true, Bool.not_eq_true', decide_eq_true_eq] at h
      exact ⟨_, rfl, h.1.1, h.1.2, h.2⟩
    cases op with
    | add | sub => obtain ⟨rfl, rfl, rfl⟩ := same h; exact ⟨refl.1, refl.2.1, refl.2.2, ⟨rfl, rfl, rfl, trivial⟩, .inl rfl⟩
    | mul =>
      obtain ⟨hc, h1⟩ := guard_ok h
      obtain ⟨rfl, rfl, rfl⟩ := same h1
      refine ⟨refl.1, refl.2.1, refl.2.2, ⟨rfl, rfl, rfl, ?_⟩, .inl rfl⟩
      simp only [Bool.not_eq_true', Bool.not_eq_false, Bool.or_eq_true] at hc
      exact hc.imp (num a) (num b)
    | div | mod =>
      obtain ⟨hc, h1⟩ := guard_ok h
      obtain ⟨rfl, rfl, rfl⟩ := same h1
      refine ⟨refl.1, refl.2.1, refl.2.2, ⟨rfl, rfl, rfl, ?_⟩, .inl rfl⟩
      simp only [Bool.not_eq_true', Bool.not_eq_false] at hc
      exact posi b hc

theorem getElem!_push_lt {α : Type} [Inhabited α] {a : Array α} {x : α} {i : Nat} (h : i < a.size) : (a.push x)[i]! = a[i]! := by
  simp [h, Nat.lt_succ_of_lt h, Array.getElem_push_lt h]

theorem getElem!_set_ne {α : Type} [Inhabited α] {a : Array α} {x : α} {i j : Nat} (h : i ≠ j) : (a.set! i x)[j]! = a[j]! := by
  simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds, Array.getElem?_setIfInBounds_ne h]

theorem getElem!_set_eq {α : Type} [Inhabited α] {a : Array α} {x : α} {i : Nat} (h : i < a.size) : (a.set! i x)[i]! = x := by
  simp [h]

theorem getElem!_push_eq {α : Type} [Inhabited α] {a : Array α} {x : α} : (a.push x)[a.size]! = x := by
  simp

theorem resolveNodes_ok {sc : Scope} {e : Exp} {unit off : Nat} : ∀ {ns : List ENode} {out body : Array RNode} {w w' : Nat}
    {t t' : LoadSt FileSt}, TabsOk t.data → (∀ (f : String) k, sc.fns[f]? = some k → k < t.data.fns.size) →
    ns = e.toList.drop out.size → out.size ≤ e.size → (∀ i, i < out.size → Reads sc t.data e e[i]! out[i]!) →
    resolveNodes sc e unit off ns out w t = .ok (body, w') t' →
    TabsOk t'.data ∧ FileLe t.data t'.data ∧ FnsSame t.data t'.data ∧ body.size = e.size ∧
      ∀ i, i < e.size → Reads sc t'.data e e[i]! body[i]! := by
  intro ns
  induction ns with
  | nil =>
    intro out body w w' t t' hD hf hns hle hr h
    obtain ⟨h1, rfl⟩ := pure_ok h
    cases h1
    have : e.size = out.size := by
      have := congrArg List.length hns
      simp at this; omega
    exact ⟨hD, .refl _, .of_eq rfl, this.symm, by rw [this]; exact hr⟩
  | cons n ns ih =>
    intro out body w w' t t' hD hf hns hle hr h
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    obtain ⟨⟨out', r, w1⟩, t2, h3, h4⟩ := bind_ok h2
    have e1 := tick_ok h1
    obtain ⟨a1, a2, a3, a4, a5⟩ := resolveNode_ok (by rw [e1]; exact hD) (by rw [e1]; exact hf) h3
    rw [e1] at a2 a3
    have hlt : out.size < e.size := by
      have := congrArg List.length hns
      simp at this; omega
    have hn : e[out.size]! = n := by
      have := congrArg List.head? hns
      simp [List.head?_drop, hlt] at this
      simp [hlt, this]
    have hs : out'.size = out.size := by rcases a5 with rfl | ⟨a, k, x, rfl, _⟩ <;> simp
    obtain ⟨b1, b2, b3, b4, b5⟩ := ih (out := out'.push r) a1
      (fun f k hk => Nat.lt_of_lt_of_le (hf f k hk) a2.size)
      (by rw [Array.size_push, hs, ← List.drop_drop, ← hns]; rfl)
      (by rw [Array.size_push, hs]; exact hlt)
      (by
        intro i hi
        rw [Array.size_push] at hi
        by_cases hi' : i < out'.size
        · rw [getElem!_push_lt hi']
          have old := (hr i (by omega)).mono a2 a1
          rcases a5 with rfl | ⟨a, k, x, rfl, hx, hk⟩
          · exact old
          · by_cases ha : a = i
            · subst ha
              rw [hs] at hi'
              rw [hx]
              rw [getElem!_set_eq hi']; exact hk
            · rw [getElem!_set_ne ha]; exact old
        · have : i = out'.size := by omega
          subst this
          rw [getElem!_push_eq, hs, hn]; exact a4) h4
    exact ⟨b1, a2.trans b2, a3.trans b3, b4, b5⟩

/-- The nodes of a body are a tree: what `bodyOk` checks. -/
structure Tree (body : Array RNode) : Prop where
  pos : 0 < body.size
  last : body[body.size - 1]!.isName = false
  kids : ∀ i, i < body.size → ∀ a ∈ body[i]!.kids, a < i ∧ body[a]!.isName = false
  once : ∀ i j a, i < body.size → j < body.size → a ∈ body[i]!.kids → a ∈ body[j]!.kids → i = j
  used : ∀ i, i + 1 < body.size → body[i]!.isName = true ∨ ∃ j, i < j ∧ j < body.size ∧ i ∈ body[j]!.kids

theorem all_mapIdx {α : Type} [Inhabited α] {b : Array α} {f : Nat → α → Bool} (h : (b.mapIdx f).all id = true) :
    ∀ i, i < b.size → f i b[i]! = true := by
  intro i hi
  rw [Array.all_eq_true] at h
  have := h i (by simpa using hi)
  simpa [hi] using this

/-- What marking does: a mark stays, a part gets one, and a part marked before clears the flag. -/
theorem markKids_ok : ∀ (as : List Nat) (st : Array Bool × Bool), (∀ a ∈ as, a < st.1.size) →
    (markKids st as).1.size = st.1.size ∧ (∀ a : Nat, (markKids st as).1[a]! = true ↔ st.1[a]! = true ∨ a ∈ as) ∧
    ((markKids st as).2 = true → st.2 = true ∧ ∀ a ∈ as, st.1[a]! = false) := by
  intro as
  induction as with
  | nil => intro st _; exact ⟨rfl, by simp [markKids], fun h => ⟨h, by simp⟩⟩
  | cons a as ih =>
    intro st h
    obtain ⟨h1, h2, h3⟩ := ih (st.1.set! a true, st.2 && !st.1[a]!) (fun b hb => by simpa using h b (List.mem_cons_of_mem _ hb))
    have ha := h a List.mem_cons_self
    refine ⟨by rw [markKids, List.foldl_cons]; exact h1.trans (by simp), fun b => ?_, fun hb => ?_⟩
    · rw [markKids, List.foldl_cons]
      refine (h2 b).trans ?_
      dsimp only
      by_cases hab : a = b
      · subst hab; rw [getElem!_set_eq ha]; simp
      · rw [getElem!_set_ne hab]; simp [Ne.symm hab]
    · rw [markKids, List.foldl_cons] at hb
      obtain ⟨h4, h5⟩ := h3 hb
      simp only [Bool.and_eq_true, Bool.not_eq_true'] at h4
      refine ⟨h4.1, fun b hb => ?_⟩
      rcases List.mem_cons.mp hb with rfl | hb
      · exact h4.2
      · have := h5 b hb
        by_cases hab : a = b
        · subst hab; exact h4.2
        · dsimp only at this; rwa [getElem!_set_ne hab] at this

theorem markAll_ok : ∀ (ns : List RNode) (st : Array Bool × Bool), (∀ n ∈ ns, ∀ a ∈ n.kids, a < st.1.size) →
    (∀ a : Nat, (ns.foldl (fun st n => markKids st n.kids) st).1[a]! = true ↔ st.1[a]! = true ∨ ∃ n ∈ ns, a ∈ n.kids) ∧
    ((ns.foldl (fun st n => markKids st n.kids) st).2 = true → st.2 = true ∧ (∀ n ∈ ns, ∀ a ∈ n.kids, st.1[a]! = false) ∧
      ns.Pairwise fun n m => ∀ a ∈ n.kids, a ∉ m.kids) := by
  intro ns
  induction ns with
  | nil => intro st _; exact ⟨by simp, fun h => ⟨h, by simp, .nil⟩⟩
  | cons n ns ih =>
    intro st h
    obtain ⟨h1, h2, h3⟩ := markKids_ok n.kids st (h n List.mem_cons_self)
    obtain ⟨h4, h5⟩ := ih (markKids st n.kids) (fun m hm a ha => by rw [h1]; exact h m (List.mem_cons_of_mem _ hm) a ha)
    rw [List.foldl_cons]
    refine ⟨fun a => ?_, fun hk => ?_⟩
    · rw [h4, h2]; simp [or_assoc]
    · obtain ⟨h6, h7, h8⟩ := h5 hk
      obtain ⟨h9, h10⟩ := h3 h6
      refine ⟨h9, fun m hm a ha => ?_, .cons (fun m hm a ha ha' => ?_) h8⟩
      · rcases List.mem_cons.mp hm with rfl | hm
        · exact h10 a ha
        · have := h7 m hm a ha
          cases hs : st.1[a]! with
          | false => rfl
          | true => rw [(h2 a).mpr (.inl hs)] at this; cases this
      · have := h7 m hm a ha'
        rw [(h2 a).mpr (.inr ha)] at this; cases this

theorem getElem!_toList {α : Type} [Inhabited α] {a : Array α} {i : Nat} (h : i < a.size) : a[i]! = a.toList[i]'(by simpa using h) := by
  simp [h]

theorem bodyOk_tree {body : Array RNode} (h : bodyOk body = true) : Tree body := by
  unfold bodyOk at h
  simp only [Bool.and_eq_true, decide_eq_true_eq] at h
  obtain ⟨⟨⟨⟨h1, h0⟩, h2⟩, h3⟩, h4⟩ := h
  have kids : ∀ i, i < body.size → ∀ a ∈ body[i]!.kids, a < i ∧ body[a]!.isName = false := by
    intro i hi a ha
    have := all_mapIdx h3 i hi
    rw [List.all_eq_true] at this
    simpa using this a ha
  rw [← Array.foldl_toList] at h0 h4
  obtain ⟨m1, m2⟩ := markAll_ok body.toList (Array.replicate body.size false, true) (by
    intro n hn a ha
    obtain ⟨j, hj, rfl⟩ := List.mem_iff_getElem.mp hn
    have hj' : j < body.size := by simpa using hj
    rw [← getElem!_toList hj'] at ha
    have := (kids j hj' a ha).1
    simp; omega)
  obtain ⟨-, -, m3⟩ := m2 h0
  have lt : ∀ i j a, i < j → j < body.size → a ∈ body[i]!.kids → a ∈ body[j]!.kids → False := by
    intro i j a hij hj ha ha'
    rw [List.pairwise_iff_getElem] at m3
    rw [getElem!_toList (by omega)] at ha
    rw [getElem!_toList hj] at ha'
    exact m3 i j (by simpa using Nat.lt_trans hij hj) (by simpa using hj) hij a ha ha'
  refine ⟨h1, by rw [back!_eq] at h2; simpa using h2, kids, fun i j a hi hj ha ha' => ?_, fun i hi => ?_⟩
  · rcases Nat.lt_trichotomy i j with h | h | h
    · exact (lt i j a h hj ha ha').elim
    · exact h
    · exact (lt j i a h hi ha' ha).elim
  · have h5 := all_mapIdx h4 i (by omega)
    simp only [Bool.or_eq_true, beq_iff_eq] at h5
    rcases h5 with (h5 | h5) | h5
    · right
      rcases (m1 i).mp h5 with h | ⟨n, h6, h7⟩
      · simp [Array.getElem!_eq_getD, Array.getD] at h
      · obtain ⟨j, hj, rfl⟩ := List.mem_iff_getElem.mp h6
        have hj' : j < body.size := by simpa using hj
        rw [← getElem!_toList hj'] at h7
        exact ⟨j, (kids j hj' i h7).1, hj', h7⟩
    · exact .inl h5
    · omega

/-- **Names resolved** (rules.md §3.4): every node reads the one written at its place, and the nodes are a tree. -/
theorem resolveExp_ok {sc : Scope} {e : Exp} {unit off : Nat} {body : Array RNode} {w : Nat} {t t' : LoadSt FileSt}
    (hD : TabsOk t.data) (hf : ∀ (f : String) k, sc.fns[f]? = some k → k < t.data.fns.size)
    (h : resolveExp sc e unit off t = .ok (body, w) t') :
    TabsOk t'.data ∧ FileLe t.data t'.data ∧ FnsSame t.data t'.data ∧ body.size = e.size ∧ Tree body ∧
      ∀ i, i < e.size → Reads sc t'.data e e[i]! body[i]! := by
  unfold resolveExp at h
  obtain ⟨⟨b, w'⟩, t1, h1, h2⟩ := bind_ok h
  dsimp only at h2
  split at h2
  · next hb =>
    obtain ⟨h3, rfl⟩ := pure_ok h2
    cases h3
    obtain ⟨a1, a2, a3, a4, a5⟩ := resolveNodes_ok hD hf (by simp) (by simp) (by simp) h1
    exact ⟨a1, a2, a3, a4, bodyOk_tree (Bool.and_eq_true _ _ ▸ hb).1, a5⟩
  · cases h2

end Haus.Compiled
