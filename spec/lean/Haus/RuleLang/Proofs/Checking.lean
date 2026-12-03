import Haus.RuleLang.Check
import Haus.RuleLang.Proofs.LoadKinds
import Haus.RuleLang.Proofs.LoadFuel

/-!
# Checking a value: what it computes, and the names it reads

`PostFits` states that every integer the checks after a match compute (a
named pattern's conditions, for the parts that took part) fits 64 bits;
`postChecks_ranges` what passing them says of the capture ranges. More
functions after the ones a kinded expression calls change neither its
value nor its integers (`eval_append`, `intsFit_append`): a rule is checked
with the functions of the whole file, while its load read those defined
before it. `EnvRel` and `IvsOk` are the two halves of `Agree` that loading
and checking give separately.
-/

namespace Haus.RuleLang
open Haus

/-! ## What checking a value computes -/

/-- Every integer the checks after a match compute (a named pattern's conditions, for the parts that took part) fits 64 bits, and their fuel is enough. -/
def PostFits (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) : List PostCheck → Prop
  | [] => True
  | .range k lo hi :: rest =>
    if tookPart caps k then
      match capVal w caps ⟨"", k, true⟩ with
      | .int v => if lo ≤ v && v ≤ hi then PostFits R w caps msg rest else True
      | _ => True
    else PostFits R w caps msg rest
  | .conds k scope cs :: rest =>
    if tookPart caps k then
      let env := scope.map fun c => (c.name, capVal w caps c)
      (∀ ec ∈ cs, IntsFit R.fns R.fuel env ec.1 ∧ Enough R.fns R.fuel env ec.1) ∧
        (cs.find? (fun (e, _) => !(evalExpr R.fns R.fuel env e).isTrue) = none → PostFits R w caps msg rest)
    else PostFits R w caps msg rest

/-- What `postChecks` passing says: every range check of a part that took part holds. -/
theorem postChecks_ranges (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) :
    ∀ (L : List PostCheck), postChecks R w caps msg L = none →
      ∀ k lo hi, PostCheck.range k lo hi ∈ L → tookPart caps k = true →
        ∃ v, capVal w caps ⟨"", k, true⟩ = .int v ∧ lo ≤ v ∧ v ≤ hi
  | [], _, _, _, _, h, _ => by cases h
  | c :: L, hp, k, lo, hi, hm, ht => by
    have tail := fun h' hm' => postChecks_ranges R w caps msg L h' k lo hi hm' ht
    cases c with
    | range k' lo' hi' =>
      simp only [postChecks] at hp
      split at hp
      · next htk =>
        split at hp
        · next v hv =>
          split at hp
          · next hin =>
            rcases List.mem_cons.mp hm with he | hm'
            · cases he
              simp only [Bool.and_eq_true, decide_eq_true_eq] at hin
              exact ⟨v, hv, hin⟩
            · exact tail hp hm'
          · cases hp
        · cases hp
      · next htk =>
        rcases List.mem_cons.mp hm with he | hm'
        · cases he; exact absurd ht htk
        · exact tail hp hm'
    | conds k' scope cs =>
      simp only [postChecks] at hp
      have hm' : PostCheck.range k lo hi ∈ L := by
        rcases List.mem_cons.mp hm with he | hm'
        · cases he
        · exact hm'
      split at hp
      · split at hp
        · cases hp
        · exact tail hp hm'
      · exact tail hp hm'


/-! ## More functions after the ones an expression calls change nothing -/

theorem lookup_append_some {fns more : Fns} {f : String} {pb : List String × Expr} (h : fns.lookup f = some pb) :
    (fns ++ more).lookup f = some pb := by
  rw [List.lookup_append, h]; rfl

theorem eval_append (fns more : Fns) :
    ∀ (m : Nat) (Γ : List (String × Kind)) (vs : List (String × Val)) (e : Expr) (k : Kind),
      HasKind fns Γ e k → evalExpr (fns ++ more) m vs e = evalExpr fns m vs e
  | 0, _, _, _, _, _ => rfl
  | m + 1, Γ, vs, e, k, hk => by
    have ih := eval_append fns more m
    cases hk with
    | num | str _ | var _ | dfltNum _ | dfltStr _ _ | has => simp only [evalExpr]
    | paren ha => simp only [evalExpr]; exact ih _ _ _ _ ha
    | neg ha | not ha | set ha => simp only [evalExpr]; rw [ih _ _ _ _ ha]
    | add ha hb | sub ha hb | mul ha hb _ | cmp ha hb | and ha hb | or ha hb =>
      simp only [evalExpr]; rw [ih _ _ _ _ ha, ih _ _ _ _ hb]
    | div ha _ | mod ha _ => simp only [evalExpr]; rw [ih _ _ _ _ ha, ih Γ _ _ _ (.num (Γ := Γ))]
    | range ha hb hc => simp only [evalExpr]; rw [ih _ _ _ _ ha, ih _ _ _ _ hb, ih _ _ _ _ hc]
    | ite hc ha hb => simp only [evalExpr]; rw [ih _ _ _ _ hc, ih _ _ _ _ ha, ih _ _ _ _ hb]
    | len ha _ => rw [eval_len, eval_len, ih _ _ _ _ ha]
    | @call _ f as ps body ks _ h1 h2 hf hl ha hb =>
      rw [eval_call _ _ _ _ _ h1 h2, eval_call _ _ _ _ _ h1 h2, hf, lookup_append_some hf]
      have hargs : as.map (evalExpr (fns ++ more) m vs) = as.map (evalExpr fns m vs) := by
        apply List.map_congr_left
        intro a hmem
        obtain ⟨j, haj⟩ := List.mem_iff_getElem?.mp hmem
        have : j < ks.length := by have := (List.getElem?_eq_some_iff.mp haj).1; omega
        exact ih _ _ _ _ (ha j a ks[j] haj (List.getElem?_eq_getElem _))
      dsimp only
      rw [hargs]
      exact ih _ _ _ _ hb

theorem intsFit_append (fns more : Fns) :
    ∀ (m : Nat) (Γ : List (String × Kind)) (vs : List (String × Val)) (e : Expr) (k : Kind),
      HasKind fns Γ e k → IntsFit fns m vs e → IntsFit (fns ++ more) m vs e
  | 0, _, _, _, _, _, _ => trivial
  | m + 1, Γ, vs, e, k, hk, hf => by
    have ih := intsFit_append fns more m
    have node : ∀ z, evalExpr (fns ++ more) (m + 1) vs e = .int z → Iv.i64.mem z := by
      rw [eval_append fns more (m + 1) Γ vs e k hk]; exact hf.1
    cases hk with
    | num | str _ | var _ | dfltNum _ | dfltStr _ _ | has => exact ⟨node, trivial⟩
    | paren ha => exact ⟨node, ih _ _ _ _ ha hf.2⟩
    | neg ha | not ha | set ha => exact ⟨node, ih _ _ _ _ ha hf.2⟩
    | add ha hb | sub ha hb | mul ha hb _ | cmp ha hb | and ha hb | or ha hb =>
      exact ⟨node, ih _ _ _ _ ha hf.2.1, ih _ _ _ _ hb hf.2.2⟩
    | div ha _ | mod ha _ => exact ⟨node, ih _ _ _ _ ha hf.2.1, ih Γ _ _ _ (.num (Γ := Γ)) hf.2.2⟩
    | range ha hb hc => exact ⟨node, ih _ _ _ _ ha hf.2.1, ih _ _ _ _ hb hf.2.2.1, ih _ _ _ _ hc hf.2.2.2⟩
    | ite hc ha hb => exact ⟨node, ih _ _ _ _ hc hf.2.1, ih _ _ _ _ ha hf.2.2.1, ih _ _ _ _ hb hf.2.2.2⟩
    | len ha _ => exact ⟨node, ih _ _ _ _ ha hf.2⟩
    | @call _ f as ps body ks _ h1 h2 hfl hl ha hb =>
      rw [intsFit_call _ _ _ _ _ h1 h2] at hf ⊢
      rw [hfl] at hf
      rw [lookup_append_some hfl]
      have hka : ∀ a ∈ as, ∃ ka, HasKind fns Γ a ka := by
        intro a hmem
        obtain ⟨j, haj⟩ := List.mem_iff_getElem?.mp hmem
        have : j < ks.length := by have := (List.getElem?_eq_some_iff.mp haj).1; omega
        exact ⟨_, ha j a ks[j] haj (List.getElem?_eq_getElem _)⟩
      have hargs : as.map (evalExpr (fns ++ more) m vs) = as.map (evalExpr fns m vs) := by
        apply List.map_congr_left
        intro a hmem
        obtain ⟨ka, hka⟩ := hka a hmem
        exact eval_append fns more m _ _ _ _ hka
      refine ⟨node, fun a hmem => ?_, ?_⟩
      · obtain ⟨ka, hka⟩ := hka a hmem
        exact ih _ _ _ _ hka (hf.2.1 a hmem)
      · dsimp only
        rw [hargs]
        exact ih _ _ _ _ hb hf.2.2

/-! ## Names and values -/

/-- A value goes with what loading knows of its name: its kind, and its interval for an integer. -/
def Holds (var : Var) (v : Val) : Prop := ValOk v var.kind ∧ ∀ z I, v = .int z → var.iv = some I → I.mem z

/-- Every name checking binds is one loading knew, with a value that holds. -/
def EnvRel (ctx : List (String × Var)) (env : List (String × Val)) : Prop :=
  ∀ x v, env.lookup x = some v → ∃ var, ctx.lookup x = some var ∧ Holds var v

/-- Every integer name has an interval, and every interval fits 64 bits. -/
def IvsOk (ctx : List (String × Var)) : Prop :=
  (∀ x var, ctx.lookup x = some var → var.kind = .int → ∃ I, var.iv = some I) ∧
  ∀ x var J, ctx.lookup x = some var → var.iv = some J → J.fits = true

theorem agree_of {ctx : List (String × Var)} {env : List (String × Val)} (hr : EnvRel ctx env) (hi : IvsOk ctx) :
    Agree (kinds ctx) ctx env where
  vals x v k hv hk := by
    obtain ⟨var, hvar, hh⟩ := hr x v hv
    rw [lookup_kinds, hvar] at hk
    cases hk
    exact hh.1
  ivs x hk := by
    rw [lookup_kinds] at hk
    cases hvar : ctx.lookup x with
    | none => rw [hvar] at hk; cases hk
    | some var =>
      rw [hvar] at hk
      obtain ⟨I, hI⟩ := hi.1 x var hvar (Option.some.inj hk)
      exact ⟨I, by simpa using hI⟩
  mem x z I hv hI := by
    obtain ⟨var, hvar, hh⟩ := hr x _ hv
    rw [hvar] at hI
    exact hh.2 z I rfl hI

theorem IvsOk.fits {ctx : List (String × Var)} (hi : IvsOk ctx) :
    ∀ x J, (ctx.lookup x).bind (·.iv) = some J → J.fits = true := by
  intro x J h
  cases hvar : ctx.lookup x with
  | none => rw [hvar] at h; cases h
  | some var => rw [hvar] at h; exact hi.2 x var J hvar h

theorem lookup_append_of_some {β : Type} {l l' : List (String × β)} {x : String} {b : β} (h : l.lookup x = some b) :
    (l ++ l').lookup x = some b := by
  rw [List.lookup_append, h]; rfl

theorem lookup_append_of_none {β : Type} {l l' : List (String × β)} {x : String} (h : l.lookup x = none) :
    (l ++ l').lookup x = l'.lookup x := by
  rw [List.lookup_append, h]; rfl

theorem IvsOk.append {ctx ctx' : List (String × Var)} (h : IvsOk ctx) (h' : IvsOk ctx') : IvsOk (ctx ++ ctx') := by
  refine ⟨fun x var hv hk => ?_, fun x var J hv hJ => ?_⟩
  · cases hl : ctx.lookup x with
    | some v0 => rw [lookup_append_of_some hl] at hv; cases hv; exact h.1 x _ hl hk
    | none => rw [lookup_append_of_none hl] at hv; exact h'.1 x var hv hk
  · cases hl : ctx.lookup x with
    | some v0 => rw [lookup_append_of_some hl] at hv; cases hv; exact h.2 x _ J hl hJ
    | none => rw [lookup_append_of_none hl] at hv; exact h'.2 x var J hv hJ

theorem lookup_none_of_not_mem {β : Type} : ∀ {l : List (String × β)} {x : String}, x ∉ l.map (·.1) → l.lookup x = none
  | [], _, _ => rfl
  | (y, b) :: l, x, h => by
    simp only [List.map_cons, List.mem_cons, not_or] at h
    simp only [List.lookup_cons]
    have : (x == y) = false := by simpa using h.1
    rw [this]
    exact lookup_none_of_not_mem h.2

theorem mem_keys_of_lookup {β : Type} {l : List (String × β)} {x : String} {b : β} (h : l.lookup x = some b) :
    x ∈ l.map (·.1) :=
  List.mem_map.mpr ⟨(x, b), mem_of_lookup h, rfl⟩

/-- New names, bound after the ones loading knew. -/
theorem EnvRel.append {ctx ctx' : List (String × Var)} {env env' : List (String × Val)} (h : EnvRel ctx env)
    (h' : EnvRel ctx' env') (hd : ∀ x ∈ env'.map (·.1), x ∉ ctx.map (·.1)) : EnvRel (ctx ++ ctx') (env ++ env') := by
  intro x v hv
  cases hl : env.lookup x with
  | some v0 =>
    rw [lookup_append_of_some hl] at hv; cases hv
    obtain ⟨var, hvar, hh⟩ := h x _ hl
    exact ⟨var, lookup_append_of_some hvar, hh⟩
  | none =>
    rw [lookup_append_of_none hl] at hv
    obtain ⟨var, hvar, hh⟩ := h' x v hv
    exact ⟨var, by rw [lookup_append_of_none (lookup_none_of_not_mem (hd x (mem_keys_of_lookup hv)))]; exact hvar, hh⟩

/-- Two lists with the same keys, in order: a lookup finds the same element in both. -/
theorem lookup_map_pair {α β γ : Type} (key : α → String) (f : α → β) (g : α → γ) :
    ∀ (l : List α) (x : String) (b : β), (l.map fun a => (key a, f a)).lookup x = some b →
      ∃ a ∈ l, b = f a ∧ (l.map fun a => (key a, g a)).lookup x = some (g a)
  | [], _, _, h => by cases h
  | a :: l, x, b, h => by
    simp only [List.map_cons, List.lookup_cons] at h ⊢
    split at h
    · next he => cases h; exact ⟨a, List.mem_cons_self, rfl, by simp⟩
    · next he =>
      obtain ⟨a', ha', hb, hg⟩ := lookup_map_pair key f g l x b h
      exact ⟨a', List.mem_cons_of_mem _ ha', hb, by simpa [he] using hg⟩

/-! ## Lists of checks -/

/-- The checks of `L₁ ++ L₂`: those of `L₂` run only when `L₁`'s pass. -/
theorem postFits_append (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) (L₂ : List PostCheck) :
    ∀ L₁, PostFits R w caps msg L₁ → (postChecks R w caps msg L₁ = none → PostFits R w caps msg L₂) →
      PostFits R w caps msg (L₁ ++ L₂)
  | [], _, h => h rfl
  | .range k lo hi :: L₁, h₁, h₂ => by
    simp only [List.cons_append, PostFits, postChecks] at h₁ h₂ ⊢
    split
    · next ht =>
      simp only [ht, ↓reduceIte] at h₁ h₂
      split
      · next v hv =>
        rw [hv] at h₁ h₂
        simp only at h₁ h₂
        split
        · next hin =>
          simp only [hin, ↓reduceIte] at h₁ h₂
          exact postFits_append R w caps msg L₂ L₁ h₁ h₂
        · trivial
      · trivial
    · next ht =>
      simp only [ht, ↓reduceIte, Bool.false_eq_true] at h₁ h₂
      exact postFits_append R w caps msg L₂ L₁ h₁ h₂
  | .conds k scope cs :: L₁, h₁, h₂ => by
    simp only [List.cons_append, PostFits, postChecks] at h₁ h₂ ⊢
    split
    · next ht =>
      simp only [ht, ↓reduceIte] at h₁ h₂
      refine ⟨h₁.1, fun hf => ?_⟩
      rw [hf] at h₂
      exact postFits_append R w caps msg L₂ L₁ (h₁.2 hf) h₂
    · next ht =>
      simp only [ht, ↓reduceIte, Bool.false_eq_true] at h₁ h₂
      exact postFits_append R w caps msg L₂ L₁ h₁ h₂

/-- The capture vector seen from tag `n` on: what a named pattern's checks, shifted by `n`, read. -/
def unshift (caps : Caps) (n : Nat) : Caps := (caps.toList.drop (2 * n)).toArray

theorem getD_unshift (caps : Caps) (n i : Nat) : (unshift caps n).getD i none = caps.getD (i + 2 * n) none := by
  simp only [unshift, Array.getD_eq_getD_getElem?, List.getElem?_toArray, List.getElem?_drop, Array.getElem?_toList]
  rw [Nat.add_comm]

theorem tookPart_unshift (caps : Caps) (n k : Nat) : tookPart (unshift caps n) k = tookPart caps (k + n) := by
  simp only [tookPart, getD_unshift]
  congr 2; omega

theorem capVal_unshift (w : List Char) (caps : Caps) (n : Nat) (c : CapInfo) :
    capVal w (unshift caps n) c = capVal w caps { c with tag := c.tag + n } := by
  simp only [capVal, getD_unshift]
  have h1 : 2 * c.tag + 2 * n = 2 * (c.tag + n) := by omega
  have h2 : 2 * c.tag + 1 + 2 * n = 2 * (c.tag + n) + 1 := by omega
  rw [h1, h2]

@[simp] theorem shift_range (k n : Nat) (lo hi : Int) : (PostCheck.range k lo hi).shift n = .range (k + n) lo hi := rfl
@[simp] theorem shift_conds (k n : Nat) (scope : List CapInfo) (cs : List (Expr × Option String)) :
    (PostCheck.conds k scope cs).shift n = .conds (k + n) (scope.map fun c => { c with tag := c.tag + n }) cs := rfl

theorem postChecks_shift (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) (n : Nat) :
    ∀ L, postChecks R w caps msg (L.map (·.shift n)) = postChecks R w (unshift caps n) msg L
  | [] => rfl
  | .range k lo hi :: L => by
    simp only [List.map_cons, shift_range, postChecks, tookPart_unshift, capVal_unshift,
      postChecks_shift R w caps msg n L]
  | .conds k scope cs :: L => by
    have he : (scope.map fun c => ({ c with tag := c.tag + n } : CapInfo)).map (fun c => (c.name, capVal w caps c)) =
        scope.map fun c => (c.name, capVal w (unshift caps n) c) := by
      simp [List.map_map, capVal_unshift]
    simp only [List.map_cons, shift_conds, postChecks, tookPart_unshift, postChecks_shift R w caps msg n L, he]

theorem postFits_shift (R : Rules) (w : List Char) (caps : Caps) (msg : Option String) (n : Nat) :
    ∀ L, PostFits R w (unshift caps n) msg L → PostFits R w caps msg (L.map (·.shift n))
  | [], _ => trivial
  | .range k lo hi :: L, h => by
    simp only [List.map_cons, shift_range, PostFits, tookPart_unshift, capVal_unshift] at h ⊢
    split
    · next ht =>
      simp only [ht, ↓reduceIte] at h
      split
      · next v hv =>
        rw [hv] at h
        simp only at h
        split
        · next hin => simp only [hin, ↓reduceIte] at h; exact postFits_shift R w caps msg n L h
        · trivial
      · trivial
    · next ht => simp only [ht, ↓reduceIte, Bool.false_eq_true] at h; exact postFits_shift R w caps msg n L h
  | .conds k scope cs :: L, h => by
    have he : (scope.map fun c => ({ c with tag := c.tag + n } : CapInfo)).map (fun c => (c.name, capVal w caps c)) =
        scope.map fun c => (c.name, capVal w (unshift caps n) c) := by
      simp [List.map_map, capVal_unshift]
    simp only [List.map_cons, shift_conds, PostFits, tookPart_unshift] at h ⊢
    rw [he]
    split
    · next ht =>
      simp only [ht, ↓reduceIte] at h
      exact ⟨h.1, fun hf => postFits_shift R w caps msg n L (h.2 hf)⟩
    · next ht => simp only [ht, ↓reduceIte, Bool.false_eq_true] at h; exact postFits_shift R w caps msg n L h

/-- Every integer a list of checks computes fits 64 bits, and its fuel is enough, with the functions `fns` or more after them and the fuel `fuel`. -/
def ChecksFit (fns : Fns) (fuel : Nat) (L : List PostCheck) : Prop :=
  ∀ (R : Rules) (more : Fns), R.fns = fns ++ more → R.fuel = fuel →
    ∀ w caps msg, w.length ≤ maxText → PostFits R w caps msg L

theorem ChecksFit.nil (fns : Fns) (fuel : Nat) : ChecksFit fns fuel [] := fun _ _ _ _ _ _ _ _ => trivial

theorem ChecksFit.append {fns : Fns} {fuel : Nat} {L₁ L₂ : List PostCheck} (h₁ : ChecksFit fns fuel L₁)
    (h₂ : ChecksFit fns fuel L₂) : ChecksFit fns fuel (L₁ ++ L₂) := fun R more hR hf w caps msg hw =>
  postFits_append R w caps msg L₂ L₁ (h₁ R more hR hf w caps msg hw) fun _ => h₂ R more hR hf w caps msg hw

theorem ChecksFit.shift {fns : Fns} {fuel : Nat} {L : List PostCheck} (h : ChecksFit fns fuel L) (n : Nat) :
    ChecksFit fns fuel (L.map (·.shift n)) := fun R more hR hf w caps msg hw =>
  postFits_shift R w caps msg n L (h R more hR hf w _ msg hw)

theorem ChecksFit.more {fns : Fns} {fuel : Nat} {L : List PostCheck} (h : ChecksFit fns fuel L) (more : Fns) :
    ChecksFit (fns ++ more) fuel L := fun R more' hR => h R (more ++ more') (by rw [hR, List.append_assoc])

theorem ChecksFit.range (fns : Fns) (fuel k : Nat) (lo hi : Int) : ChecksFit fns fuel [.range k lo hi] := by
  intro R _ _ _ w caps msg _
  simp only [PostFits]
  split
  · split
    · split <;> trivial
    · trivial
  · trivial

/-! ## An integer capture's own value, before its range check -/

theorem char_le_toNat {c d : Char} (h : c ≤ d) : c.toNat ≤ d.toNat := h

/-- A digit's value is below 16, whatever the character. -/
theorem hexValue_le (c : Char) : hexValue c ≤ 15 := by
  unfold hexValue
  split
  · next h =>
    simp only [isDigit, Bool.and_eq_true, decide_eq_true_eq] at h
    have := char_le_toNat h.2; have : '9'.toNat = 57 := rfl; have : '0'.toNat = 48 := rfl; omega
  · split
    · next h1 h2 =>
      simp only [Bool.and_eq_true, decide_eq_true_eq] at h2
      have := char_le_toNat h2.2; have : 'f'.toNat = 102 := rfl; have : 'a'.toNat = 97 := rfl; omega
    · split
      · next h3 =>
        simp only [Bool.and_eq_true, decide_eq_true_eq] at h3
        have := char_le_toNat h3.2; have : 'F'.toNat = 70 := rfl; have : 'A'.toNat = 65 := rfl; omega
      · omega

theorem foldl_digits_le : ∀ (s : List Char) (a : Nat),
    s.foldl (fun n c => n * 10 + hexValue c) a + 2 ≤ (a + 2) * 10 ^ s.length
  | [], a => by simp
  | c :: s, a => by
    simp only [List.foldl_cons, List.length_cons]
    have ih := foldl_digits_le s (a * 10 + hexValue c)
    have hc := hexValue_le c
    have : (a * 10 + hexValue c + 2) * 10 ^ s.length ≤ (a + 2) * 10 ^ (s.length + 1) := by
      rw [Nat.pow_succ, Nat.mul_comm (10 ^ s.length) 10, ← Nat.mul_assoc]
      exact Nat.mul_le_mul_right _ (by omega)
    omega

/-- A text of `n` characters spells, in decimal, less than `2 · 10ⁿ`. -/
theorem digitsValue_lt (s : List Char) : digitsValue 10 s + 2 ≤ 2 * 10 ^ s.length := by
  have := foldl_digits_le s 0
  simpa [digitsValue] using this

/-- Every capture range `L` checks reads a value that fits 64 bits: a binding computes it without overflow. -/
def CapsFit (w : List Char) (caps : Caps) (L : List PostCheck) : Prop :=
  ∀ k lo hi, PostCheck.range k lo hi ∈ L → ∀ v, capVal w caps ⟨"", k, true⟩ = .int v → Iv.i64.mem v

/-- An integer capture at offsets at most `maxDigits` apart has a value that fits 64 bits. -/
theorem capVal_fits {w : List Char} {caps : Caps} {k : Nat}
    (h : ∀ o o', caps.getD (2 * k) none = some o → caps.getD (2 * k + 1) none = some o' → o' ≤ o + maxDigits) :
    ∀ v, capVal w caps ⟨"", k, true⟩ = .int v → Iv.i64.mem v := by
  intro v hv
  unfold capVal at hv
  split at hv
  · next o o' ho ho' =>
    simp only [ite_true, Val.int.injEq] at hv
    subst hv
    have hle := h o o' ho ho'
    have hd := digitsValue_lt ((w.drop o).take (o' - o))
    have hlen : ((w.drop o).take (o' - o)).length ≤ maxDigits := by
      rw [List.length_take]; have : o' - o ≤ maxDigits := by omega
      exact Nat.le_trans (Nat.min_le_left _ _) this
    have hp : 10 ^ ((w.drop o).take (o' - o)).length ≤ 10 ^ maxDigits := Nat.pow_le_pow_right (by omega) hlen
    have h18 : (10 : Nat) ^ maxDigits = 1000000000000000000 := rfl
    simp only [Iv.mem, Iv.i64]
    omega
  · cases hv

end Haus.RuleLang
