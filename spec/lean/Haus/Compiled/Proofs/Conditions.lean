import Haus.Compiled.Proofs.Clauses

/-!
# The conditions of a clause, compiled and written (rules.md §7.2, §8.2)

`Sized` is a run of `sizeItem` over the conditions of a clause, with what
its names came to stand for. `sized_ok`: the clause's program computes what
the conditions mean with their calls written out (`mItems`), its operations
are counted, and its 64-bit check finds nothing exactly when it had found
nothing and every condition passes the check (`MItem.Fits`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## What leaves the tables as they are -/

theorem forIn_data {σ α β : Type} {f : α → β → M σ (ForInStep β)} (hf : ∀ a b s r s', f a b s = .ok r s' → s'.data = s.data) :
    ∀ (l : List α) (b b' : β) (s s' : LoadSt σ), (forIn l b f : M σ β) s = .ok b' s' → s'.data = s.data := by
  intro l
  induction l with
  | nil => intro b b' s s' h; rw [List.forIn_nil] at h; obtain ⟨_, rfl⟩ := pure_ok h; rfl
  | cons a l ih =>
    intro b b' s s' h
    rw [List.forIn_cons] at h
    obtain ⟨r, t, h1, h2⟩ := bind_ok h
    have e := hf _ _ _ _ _ h1
    cases r with
    | done c => obtain ⟨_, rfl⟩ := pure_ok h2; exact e
    | yield c => exact (ih _ _ _ _ h2).trans e

theorem chargePairs_data {σ : Type} {n u o : Nat} {s s' : LoadSt σ} {a : Unit} (h : chargePairs n u o s = .ok a s') : s'.data = s.data := by
  simp only [chargePairs, bind, EStateM.bind, get, getThe, MonadStateOf.get, EStateM.get, overBudget, set,
    throw, throwThe, MonadExceptOf.throw] at h
  split at h
  · cases h
  · cases h; rfl

theorem constant_data {body : Array RNode} {free : Array Bool} {weight unit off : Nat} {r : Option Int × Option String} {t t' : LoadSt FileSt}
    (h : constant body free weight unit off t = .ok r t') : t'.data = t.data := by
  unfold constant at h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  obtain ⟨⟨v, P, c⟩, t2, h3, h4⟩ := bind_ok h2
  obtain ⟨_, rfl⟩ := pure_ok h4
  exact (valueLoop_data _ h3).trans (charge_data h1)

theorem sizePat_data {env : Env} {f : PFacts} {caps : Array Cap} {off : Nat} {ranges : Array (Option (Int × Int))} {e : Option String} {k : Nat}
    {t t' : LoadSt FileSt} (h : sizePat env f caps off t = .ok (ranges, e, k) t') : t'.data = t.data ∧ ranges.size = caps.size ∧
      ∀ j, j < caps.size → (ranges.getD j none).isSome = caps[j]!.range.isSome := by
  unfold sizePat at h
  replace h := tooLarge_ite h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
  obtain ⟨_, t2', ht, h4⟩ := bind_ok h4
  obtain ⟨a, t3, h5, h6⟩ := bind_ok h4
  obtain ⟨rfl, rfl⟩ := get_ok h5
  obtain ⟨⟨out, unfit⟩, t4, h7, h8⟩ := bind_ok h6
  obtain ⟨b, t5, h9, h10⟩ := bind_ok h8
  obtain ⟨rfl, rfl⟩ := get_ok h9
  obtain ⟨h11, rfl⟩ := pure_ok h10
  simp only [Prod.mk.injEq] at h11
  obtain ⟨rfl, -, -⟩ := h11
  have e1 := charge_data h1
  have e2 := (tick_ok ht).trans (chargePairs_data h3)
  have e3 : t5.data = t3.data := by
    rw [← Array.forIn_toList] at h7
    refine forIn_data ?_ _ _ _ _ _ h7
    intro c st s r s' hf
    cases hr : c.range with
    | none => rw [hr] at hf; obtain ⟨_, rfl⟩ := pure_ok hf; rfl
    | some lh =>
      rw [hr] at hf
      dsimp only at hf
      obtain ⟨⟨x, ex⟩, s1, g1, g2⟩ := bind_ok hf
      obtain ⟨⟨y, ey⟩, s2, g3, g4⟩ := bind_ok g2
      have := (constant_data g3).trans (constant_data g1)
      dsimp only at g4
      split at g4
      · split at g4 <;> (obtain ⟨_, rfl⟩ := pure_ok g4; exact this)
      · obtain ⟨_, rfl⟩ := pure_ok g4; exact this
  have key := forIn_array_inv (Inv := fun pre (st : Array (Option (Int × Int)) × Option String) => st.1.toList.map Option.isSome = pre.map (fun c : Cap => c.range.isSome)) ?_ rfl h7
  · refine ⟨e3.trans (e2.trans e1), ?_, fun j hj => ?_⟩
    · have := congrArg List.length key; simpa using this
    · have h12 := congrArg (·[j]?) key
      have hs : out.size = caps.size := by have := congrArg List.length key; simpa using this
      simp only [List.getElem?_map, Array.getElem?_toList] at h12
      rw [getElem?_of_lt hj, Array.getElem?_eq_getElem (by omega)] at h12
      simp only [Option.map_some, Option.some.injEq] at h12
      rw [← h12, Array.getD_eq_getD_getElem?, Array.getElem?_eq_getElem (by omega)]; rfl
  · intro pre c st s r s' hi hf
    cases hr : c.range with
    | none => rw [hr] at hf; obtain ⟨rfl, _⟩ := pure_ok hf; exact ⟨_, rfl, by simp [hi, hr]⟩
    | some lh =>
      rw [hr] at hf
      dsimp only at hf
      obtain ⟨⟨x, ex⟩, s1, g1, g2⟩ := bind_ok hf
      obtain ⟨⟨y, ey⟩, s2, g3, g4⟩ := bind_ok g2
      dsimp only at g4
      split at g4
      · split at g4 <;> (obtain ⟨rfl, _⟩ := pure_ok g4; exact ⟨_, rfl, by simp [hi, hr]⟩)
      · obtain ⟨rfl, _⟩ := pure_ok g4; exact ⟨_, rfl, by simp [hi, hr]⟩

theorem buildPat_data {env : Env} {p : Pat} {ranges : Array (Option (Int × Int))} {first : Nat} {B : Built} {t t' : LoadSt FileSt}
    (h : buildPat env p ranges first t = .ok B t') : t'.data = t.data := by
  unfold buildPat at h
  have key : ∀ (ns : List PNode) (cores : Array Core) (next : Nat) (checks : Array PCheck) (caps : Array Nat) (t : LoadSt FileSt),
      buildPat.go env ranges ns cores next checks caps t = .ok B t' → t'.data = t.data := by
    intro ns
    induction ns with
    | nil => intro cores next checks caps t h; unfold buildPat.go at h; obtain ⟨_, rfl⟩ := pure_ok h; rfl
    | cons n ns ih =>
      intro cores next checks caps t h
      unfold buildPat.go at h
      obtain ⟨_, t1, h1, h2⟩ := bind_ok h
      obtain ⟨⟨a, b, c⟩, t2, h3, h4⟩ := bind_ok h2
      have e : t2.data = t1.data := by
        cases n with
        | lit s => obtain ⟨_, t3, h5, h6⟩ := bind_ok h3; obtain ⟨_, rfl⟩ := pure_ok h6; exact tick_ok h5
        | name n =>
          unfold buildNode at h3
          dsimp only at h3
          cases hf : env.find? n with
          | none => rw [hf] at h3; obtain ⟨_, rfl⟩ := pure_ok h3; rfl
          | some x =>
            rw [hf] at h3
            cases x with
            | chars _ _ _ => obtain ⟨_, rfl⟩ := pure_ok h3; rfl
            | pat q => obtain ⟨_, t3, h5, h6⟩ := bind_ok h3; obtain ⟨_, rfl⟩ := pure_ok h6; exact tick_ok h5
        | _ => obtain ⟨_, rfl⟩ := pure_ok h3; rfl
      exact (ih _ _ _ _ _ h4).trans (e.trans (tick_ok h1))
  exact key _ _ _ _ _ _ h

theorem segmentLoop_data {σ : Type} {P : Prog} : ∀ (n : Nat) {todo : List Nat} {found found' : Array Nat} {seen seen' : Array Bool} {t t' : LoadSt σ},
    segmentLoop P n todo found seen t = .ok (found', seen') t' → t'.data = t.data := by
  intro n
  induction n with
  | zero => intro todo found found' seen seen' t t' h; cases todo <;> unfold segmentLoop at h <;> cases h; rfl
  | succ n ih =>
    intro todo found found' seen seen' t t' h
    cases todo with
    | nil => unfold segmentLoop at h; cases h; rfl
    | cons v todo =>
      unfold segmentLoop at h
      obtain ⟨_, t6, k1, k2⟩ := bind_ok h
      have e := tick_ok k1
      split at k2
      · exact (ih k2).trans e
      · generalize P.vals[v]!.key = k at k2
        cases k <;> exact (ih k2).trans e

theorem root_data {c c' : CSt} {r : Nat} {R : Root} {t t' : LoadSt FileSt} (h : c.root r t = .ok (R, c') t') : t'.data = t.data := by
  unfold CSt.root at h
  obtain ⟨⟨f, s⟩, t4, g1, g2⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok g2
  unfold segment at g1
  obtain ⟨⟨f', s'⟩, t5, g3, g4⟩ := bind_ok g1
  obtain ⟨_, t6, ht, g4⟩ := bind_ok g4
  obtain ⟨_, rfl⟩ := pure_ok g4
  exact (tick_ok ht).trans (segmentLoop_data _ g3)

theorem useConds_data {slots : Array Nat} {unit off : Nat} : ∀ {pcs : List PCond} {c c' : CSt} {calls : Calls}
    {roots roots' : Array (Root × Option String)} {t t' : LoadSt FileSt}, useConds slots unit off pcs c calls roots t = .ok (roots', c') t' →
    t'.data = t.data := by
  intro pcs
  induction pcs with
  | nil => intro c c' calls roots roots' t t' h; obtain ⟨_, rfl⟩ := pure_ok h; rfl
  | cons pc pcs ih =>
    intro c c' calls roots roots' t t' h
    unfold useConds at h
    obtain ⟨⟨r, P, calls1⟩, t1, h2, h3⟩ := bind_ok h
    obtain ⟨⟨R, c1⟩, t2, h4, h5⟩ := bind_ok h3
    exact (ih h5).trans ((root_data h4).trans (valueLoop_data _ h2))

theorem useChecks_data {origin : Option Nat} {unit off : Nat} : ∀ {chs : List PCheck} {c c' : CSt} {out out' : Array UCheck}
    {t t' : LoadSt FileSt}, useChecks origin unit off chs c out t = .ok (out', c') t' → t'.data = t.data := by
  intro chs
  induction chs with
  | nil => intro c c' out out' t t' h; obtain ⟨_, rfl⟩ := pure_ok h; rfl
  | cons ch chs ih =>
    intro c c' out out' t t' h
    cases ch with
    | range _ _ _ =>
      unfold useChecks at h
      obtain ⟨_, t1, h2, h3⟩ := bind_ok h; exact (ih h3).trans (tick_ok h2)
    | conds tg caps cs =>
      unfold useChecks at h
      obtain ⟨_, t1, h2, h3⟩ := bind_ok h
      dsimp only at h3
      obtain ⟨⟨roots, c2⟩, t2, h4, h5⟩ := bind_ok h3
      exact (ih h5).trans ((useConds_data h4).trans (tick_ok h2))

theorem addCaps_size {origin : Option Nat} : ∀ (ivs : List (Option Iv)) {c c' : CSt} {vs vs' : Array Nat}, c.addCaps origin ivs vs = (vs', c') →
    vs'.size = vs.size + ivs.length := by
  intro ivs
  induction ivs with
  | nil => intro c c' vs vs' h; cases h; rfl
  | cons iv ivs ih =>
    intro c c' vs vs' h
    unfold CSt.addCaps at h
    dsimp only at h
    rw [ih h]; simp; omega

/-! ## The run -/

/-- The captures written in a pattern, as they are once it is built. -/
def ownCaps (B : Built) (ranges : Array (Option (Int × Int))) (caps : Array Cap) : List MCap :=
  (List.range caps.size).map fun j => (B.caps[j]!, capIv (ranges.getD j none), caps[j]!.name)

/-- A name, what it stands for and its interval. -/
abbrev Bind := String × Key × Option Iv

/-- The names that captures bind, from the capture `lo` on. -/
def bindsOf (lo : Nat) (caps : List MCap) : List Bind := caps.mapIdx fun j c => (c.2.2, .cap (lo + j), c.2.1)

/-- A run of `sizeItem` over conditions, each step written out, and the names bound on the way. -/
def Sized (D : FileSt) (env : Env) : List KItem → SizeSt → SizeSt → List Bind → Prop
  | [], sz, sz', b => sz' = sz ∧ b = []
  | .expr body free _ fs msg off :: its, sz, sz', b => ∃ t t1 t2 v P calls R st', t.data = D ∧
      valueOf sz.st.P sz.calls body free sz.slots env.unit off true t = .ok (v, P, calls) t1 ∧
      CSt.root { sz.st with P } v t1 = .ok (R, st') t2 ∧
      Sized D env its { unfit := sz.unfit, st := { st' with ops := st'.ops + fs.size }, slots := sz.slots, calls,
                        out := sz.out.push (.expr R (fs.map fun a => sz.slots[a]!) msg) } sz' b
  | .is a p facts caps bound msg off :: its, sz, sz', b => ∃ t t1 t2 t3 t4 t5 ranges e k B vs st1 checks st2 b', t.data = D ∧
      sizePat env facts caps off t = .ok (ranges, e, k) t1 ∧ buildPat env p ranges 0 t2 = .ok B t3 ∧
      B.checks.foldl (fun n ch => n + ch.ops) caps.size ≤ facts.ops ∧
      ({ sz.st with ops := sz.st.ops + facts.ops + 1 } : CSt).addCaps (some a) ((ownCaps B ranges caps).map fun c : MCap => c.2.1) #[] = (vs, st1) ∧ t4.data = D ∧
      useChecks (some a) env.unit off B.checks.toList st1 #[] t4 = .ok (checks, st2) t5 ∧
      Sized D env its { unfit := sz.unfit <|> e, st := st2, slots := sz.slots ++ vs, calls := sz.calls,
                        out := sz.out.push (.is sz.slots[a]! B bound checks ((ownCaps B ranges caps).mapIdx fun j (c : MCap) => (c.1, c.2.1.isSome, vs[j]!)).toArray msg) } sz' b' ∧
      b = bindsOf sz.st.caps (ownCaps B ranges caps) ++ b'

theorem sizeItem_sized {D : FileSt} {env : Env} {isTag : Bool} {it : KItem} {its : List KItem} {sz sz1 sz' : SizeSt} {b' : List Bind} {t t' : LoadSt FileSt}
    (ht : t.data = D) (h : sizeItem env isTag sz it t = .ok sz1 t') (hr : Sized D env its sz1 sz' b') :
    t'.data = D ∧ ∃ b, Sized D env (it :: its) sz sz' b := by
  cases it with
  | expr body free w fs msg off =>
    unfold sizeItem at h
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    obtain ⟨⟨v, P, calls⟩, t2, h3, h4⟩ := bind_ok h2
    obtain ⟨⟨R, st'⟩, t3, h5, h6⟩ := bind_ok h4
    obtain ⟨rfl, rfl⟩ := pure_ok h6
    have e1 := (charge_data h1).trans ht
    have e2 := (valueLoop_data _ h3).trans e1
    have e3 := root_data h5
    exact ⟨e3.trans e2, b', t1, t2, t3, v, P, calls, R, st', e1, h3, h5, hr⟩
  | is a p facts caps bound msg off =>
    have key : ∀ {t : LoadSt FileSt}, t.data = D → (do
        let (ranges, e, _) ← sizePat env facts caps off
        if sz.st.ops + facts.ops + 1 > maxOps isTag then tooLarge env.unit off s!"more than {maxOps isTag} operations for one value"
        let B ← buildPat env p ranges
        if B.checks.foldl (fun n ch => n + ch.ops) caps.size > facts.ops then
          throw { code := .outOfFuel, reason := "operations of a match", unit := env.unit, off }
        let st := { sz.st with ops := sz.st.ops + facts.ops + 1 }
        let (vs, st) := st.addCaps (some a) ((List.range caps.size).map fun i => capIv (ranges.getD i none)) #[]
        let own := (caps.zip vs).mapIdx fun i (c, v) => (B.caps[i]!, c.range.isSome, v)
        let (checks, st) ← useChecks (some a) env.unit off B.checks.toList st #[]
        let out := sz.out.push (.is sz.slots[a]! B bound checks own msg)
        return { unfit := sz.unfit <|> e, st, slots := sz.slots ++ vs, calls := sz.calls, out } : RM SizeSt) t = .ok sz1 t' →
        t'.data = D ∧ ∃ b, Sized D env (.is a p facts caps bound msg off :: its) sz sz' b := by
      intro t ht h
      obtain ⟨⟨ranges, e, k⟩, t1, h1, h2⟩ := bind_ok h
      replace h2 := tooLarge_ite h2
      obtain ⟨B, t2, h3, h4⟩ := bind_ok h2
      obtain ⟨d1, d2, d3⟩ := sizePat_data h1
      have e2 := (buildPat_data h3).trans (d1.trans ht)
      split at h4
      · cases h4
      · next hle =>
        dsimp only at h4
        cases ha : CSt.addCaps (some a) ((List.range caps.size).map fun i => capIv (ranges.getD i none)) { sz.st with ops := sz.st.ops + facts.ops + 1 } #[] with
        | mk vs st1 =>
        rw [ha] at h4
        dsimp only at h4
        obtain ⟨⟨checks, st2⟩, t3, h5, h6⟩ := bind_ok h4
        obtain ⟨rfl, rfl⟩ := pure_ok h6
        have hown : (ownCaps B ranges caps).map (fun c : MCap => c.2.1) = (List.range caps.size).map fun i => capIv (ranges.getD i none) := by
          simp [ownCaps, List.map_map, Function.comp_def]
        have hsz : vs.size = caps.size := by simpa using addCaps_size _ ha
        have eown : ((ownCaps B ranges caps).mapIdx fun j (c : MCap) => (c.1, c.2.1.isSome, vs[j]!)).toArray =
            (caps.zip vs).mapIdx fun i (c, v) => (B.caps[i]!, c.range.isSome, v) := by
          refine Array.ext (by simp [ownCaps, hsz]) fun j hj1 hj2 => ?_
          have hj : j < caps.size := by simpa [ownCaps] using hj1
          have := d3 j hj
          rw [getElem!_pos caps j hj] at this
          simp only [List.getElem_toArray, List.getElem_mapIdx, ownCaps, List.getElem_map, List.getElem_range, Array.getElem_mapIdx, Array.getElem_zip,
            capIv, Option.isSome_map, this, Prod.mk.injEq, true_and]
          rw [getElem!_pos vs j (by omega)]
        refine ⟨(useChecks_data h5).trans e2, bindsOf sz.st.caps (ownCaps B ranges caps) ++ b', t, t1, t1, t2, t2, t3, ranges, e, k, B, vs, st1, checks, st2, b', ht, h1, h3, by omega, by rw [hown]; exact ha, e2, h5, ?_, rfl⟩
        rw [eown]; exact hr
    unfold sizeItem at h
    dsimp only at h
    split at h
    · obtain ⟨_, t1, h1, h2⟩ := bind_ok h
      exact key ((charge_data h1).trans ht) h2
    · exact key ht h

/-! ## What the run gives -/

section
variable {D : FileSt} {call : Nat → List Inl → Inl} {str : Nat → String} {κ : String → Kind} {may : String → Bool}
  {ι : String → Option Iv} {A : (Key → V) → (String → V) → Prop} {env : Env}

/--
The conditions of a clause after the steps of scope and kinds: each condition
is resolved over the names bound before it, `names`; the first `nA` of
those are the arguments its binder names.
-/
def ItemsAre (κ : String → Kind) (may : String → Bool) (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) (nA : Nat) :
    List String → List KItem → Prop
  | _, [] => True
  | names, .expr body free _ fs _ _ :: its => (∃ x, BodyIs κ may D call str names body free x) ∧ (∀ a ∈ fs, a < nA) ∧ ItemsAre κ may D call str nA names its
  | names, .is a _ _ caps _ _ _ :: its => a < nA ∧ ItemsAre κ may D call str nA (names ++ caps.toList.map (·.name)) its

/-- The conditions `ms` are what is written, their calls written out; the checks of a match are those of its pattern expanded. -/
def Mean (κ : String → Kind) (may : String → Bool) (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) (env : Env) :
    List String → List KItem → List MItem → Prop
  | _, [], [] => True
  | names, .expr body free _ fs msg _ :: its, .expr x fl msg' :: ms =>
    BodyIs κ may D call str names body free x ∧ fl = fs.toList.map (names[·]!) ∧ msg' = msg ∧ Mean κ may D call str env names its ms
  | names, .is a p _ caps bound msg _ :: its, .is arg bound' checks mcaps msg' :: ms =>
    arg = names[a]! ∧ bound' = bound ∧ msg' = msg ∧
      (∃ ranges B t t', buildPat env p ranges 0 t = .ok B t' ∧ Alike (CheckIs D call str) B.checks.toList checks ∧ mcaps = ownCaps B ranges caps) ∧
      Mean κ may D call str env (names ++ caps.toList.map (·.name)) its ms
  | _, _, _ => False

def itemRoots : CItem' → List Root
  | .expr r _ _ => [r]
  | .is _ _ _ checks _ _ => checks.toList.flatMap usedRoots

/-- The numbers of the captures of a clause's conditions, in order. -/
def itemNos (P : Prog) : CItem' → List Nat
  | .expr _ _ _ => []
  | .is _ _ _ checks caps _ => caps.toList.map (capNo P) ++ useNos P checks.toList

/-- Every use of a pattern in the clause is built of patterns whose checks have a meaning. -/
def PatsMean (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) (env : Env) : Prop :=
  ∀ p ranges first B t t', buildPat env p ranges first t = .ok B t' → ∃ ms, Alike (CheckIs D call str) B.checks.toList ms

/-- The captures a condition binds. -/
def KItem.caps : KItem → List Cap
  | .is _ _ _ caps _ _ _ => caps.toList
  | .expr _ _ _ _ _ _ => []

/-- In every use of a named pattern a capture has what its match took. -/
def UsesAre (sem : Array V) : List CItem' → List Matcher → Prop
  | [], _ => True
  | .expr _ _ _ :: its, ms => UsesAre sem its ms
  | .is arg _ _ checks _ _ :: its, ms => (∀ s len at_ n, sem[arg]! = .text s len → (ms.headD default).run s.toList = (some at_, n) →
      ∀ u, UCheck.conds u ∈ checks → CapsAre sem s.toList.toArray at_ u.caps) ∧ UsesAre sem its ms.tail

/--
Where the characters of a clause's captures come from: `s is p` matches one
of the first `nA` names, the arguments, and what its captures and those of
its uses hold are texts of that argument, or integers.
-/
def ItemsOrg (P : Prog) (slots : Array Nat) (nA : Nat) : List CItem' → Prop
  | [] => True
  | .expr _ _ _ :: its => ItemsOrg P slots nA its
  | .is arg _ _ checks caps _ :: its => (∃ a, a < nA ∧ arg = slots[a]! ∧ CapsOrg P (some a) caps ∧ ∀ u, UCheck.conds u ∈ checks.toList → CapsOrg P (some a) u.caps) ∧
      ItemsOrg P slots nA its

theorem ItemsOrg.slots {P : Prog} {slots slots' : Array Nat} {nA : Nat} (h : ∀ a, a < nA → slots'[a]! = slots[a]!) :
    ∀ {its : List CItem'}, ItemsOrg P slots' nA its → ItemsOrg P slots nA its := by
  intro its
  induction its with
  | nil => intro _; trivial
  | cons it its ih =>
    intro hi
    cases it with
    | expr _ _ _ => exact ih hi
    | is arg B bound checks caps msg =>
      obtain ⟨⟨a, h1, h2, h3⟩, h4⟩ := hi
      exact ⟨⟨a, h1, by rw [← h a h1]; exact h2, h3⟩, ih h4⟩

/-- What stands for the names is an argument or a capture. -/
def LeafAt (P : Prog) (L : Key → Prop) (v : Nat) : Prop := v < P.vals.size ∧ ((∃ i, P.vals[v]!.key = .arg i ∧ L (.arg i)) ∨ ∃ i, P.vals[v]!.key = .cap i ∧ L (.cap i))

theorem LeafAt.within {P : Prog} {L : Key → Prop} {v : Nat} (h : LeafAt P L v) : Within P L v := by
  obtain ⟨h1, ⟨i, h2, h3⟩ | ⟨i, h2, h3⟩⟩ := h
  · exact .arg h1 h2 h3
  · exact .cap h1 h2 h3

theorem LeafAt.grow {P P' : Prog} {L L' : Key → Prop} {v : Nat} (h : LeafAt P L v) (hle : P.Le P') (hL : ∀ k, L k → L' k) : LeafAt P' L' v := by
  obtain ⟨h1, h2⟩ := h
  refine ⟨Nat.lt_of_lt_of_le h1 hle.1, ?_⟩
  rw [hle.get h1]
  exact h2.imp (fun ⟨i, a, b⟩ => ⟨i, a, hL _ b⟩) fun ⟨i, a, b⟩ => ⟨i, a, hL _ b⟩

theorem plain_flt (v : V) : (v.plain == .flt .nan) = (v == .flt .nan) := by cases v <;> rfl
theorem capVal_plain (w : Array Char) (at_ : Array (Option Nat)) (t : Nat) (i : Bool) : (capVal w at_ t i).plain = capVal w at_ t i := by
  unfold capVal; split
  · dsimp only; split <;> rfl
  · rfl
theorem capVal_ok (w : Array Char) (at_ : Array (Option Nat)) (t : Nat) (i : Bool) : VOk D (capVal w at_ t i) := by
  unfold capVal; split
  · dsimp only; split
    · trivial
    · simp [VOk]
  · trivial

theorem refConds_eq {P' : Prog} {lam : Key → V} {ρ : String → V} {dflt : String} : ∀ {cs : List (Root × Option String)} {xs : List (Inl × Option String)},
    Alike (fun c x => (P'.sem D.psets lam)[c.1.2]!.plain = x.1.eval ρ ∧ x.2 = c.2) cs xs → refConds (P'.sem D.psets lam) dflt cs = mConds ρ dflt xs := by
  intro cs xs h
  induction h with
  | nil => rfl
  | @cons c x cs xs h1 _ ih =>
    obtain ⟨r, msg⟩ := c; obtain ⟨x, m⟩ := x
    simp only at h1
    unfold refConds mConds
    rw [← h1.1, plain_isTrue, h1.2, ih]

theorem sem_leaf {P' : Prog} (hP : ProgOk D P') (lam : Key → V) {v : Nat} {k : Key} (hv : v < P'.vals.size) (hk : P'.vals[v]!.key = k)
    (h : (∃ i, k = .arg i) ∨ ∃ i, k = .cap i) : (P'.sem D.psets lam)[v]! = lam k := by
  rw [hP.sem_node lam hv, VInfo.at]
  rcases h with ⟨i, rfl⟩ | ⟨i, rfl⟩ <;> rw [hk]

theorem refChecks_eq {P' : Prog} (hP : ProgOk D P') {lam : Key → V} (hl : ∀ k, VOk D (lam k)) {msg : Option String} {w : Array Char} {at_ : Array (Option Nat)} :
    ∀ {chs : List UCheck} {ms : List MCheck}, Alike (UseIs D P') chs ms → (∀ u, UCheck.conds u ∈ chs → CapVals P' u.caps ∧ CapsAre (P'.sem D.psets lam) w at_ u.caps) →
    refChecks (P'.sem D.psets lam) msg w at_ chs = mChecks msg w at_ ms := by
  intro chs ms h
  induction h with
  | nil => intro _; rfl
  | @cons c m chs ms h1 _ ih =>
    intro hc
    have ih := ih fun u hu => hc u (List.mem_cons_of_mem _ hu)
    cases c with
    | range t lo hi =>
      cases m with
      | conds _ _ _ => exact h1.elim
      | range t' lo' hi' => obtain ⟨rfl, rfl, rfl⟩ := h1; unfold refChecks mChecks; rw [ih]
    | conds u =>
      cases m with
      | range _ _ _ => exact h1.elim
      | conds t mcaps xs =>
        obtain ⟨rfl, h2, h3, h4⟩ := h1
        obtain ⟨h5, h6⟩ := hc u List.mem_cons_self
        unfold refChecks mChecks
        rw [ih]
        have hm : CapsMatch P' lam (capVals w at_ mcaps) u.caps.toList mcaps := by
          have key : ∀ (cs : List (Nat × Bool × Nat)) (l : List MCap), cs.map (fun c => (c.1, c.2.1)) = l.map (fun m => (m.1, m.2.1.isSome)) →
              (∀ c ∈ cs, c ∈ u.caps) → (∀ m ∈ l, capOf mcaps m.2.2 = some m) → CapsMatch P' lam (capVals w at_ mcaps) cs l := by
            intro cs
            induction cs with
            | nil => intro l h _ _; cases l with | nil => exact .nil | cons _ _ => simp at h
            | cons c cs ih =>
              intro l h hm hl
              cases l with
              | nil => simp at h
              | cons m l =>
                simp only [List.map_cons, List.cons.injEq, Prod.mk.injEq] at h
                refine .cons ⟨h.1.1, h.1.2, ?_⟩ (ih l h.2 (fun c hc => hm c (List.mem_cons_of_mem _ hc)) fun m hm => hl m (List.mem_cons_of_mem _ hm))
                have hcm := hm c List.mem_cons_self
                obtain ⟨g1, i, g2⟩ := h5 c hcm
                rw [g2, ← sem_leaf hP lam g1 g2 (.inr ⟨i, rfl⟩), h6 c hcm, capVal_plain, capVals, hl m List.mem_cons_self]
                obtain ⟨a, b, d⟩ := m
                simp only at h ⊢
                rw [h.1.1, h.1.2]
          refine key _ _ h3 (fun c hc => Array.mem_toList_iff.mp hc) fun m hm => ?_
          obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hm
          exact capOf_get h2 j m hj
        rw [refConds_eq (h4 lam _ hl hm)]

/--
**The conditions of a clause are compiled as written** (rules.md §6.4,
§6.5, §7.2): the values of the program decide what `mItems` decides on the
conditions with their calls written out; the check has found nothing exactly
when it had found nothing and each of them passes it; and every operation is
counted.
-/
theorem sized_ok (hA : ∀ lam ρ, A lam ρ → ∀ k, VOk D (lam k) ∧ (lam k).plain = lam k) (hpm : PatsMean D call str env) {nA : Nat} :
    ∀ {its : List KItem} {names : List String} {sz sz' : SizeSt} {b : List Bind}, Sized D env its sz sz' b → CInv D sz.st →
    sz.slots.size = names.length → NamesAre D κ ι A sz.st.P names sz.slots → CallsOk κ may ι A D call str sz.st.P sz.calls →
    ItemsAre κ may D call str nA names its → nA ≤ names.length →
    (∀ j, j < nA → ∃ i, sz.st.P.vals[sz.slots[j]!]!.key = .arg i) → (∀ x ∈ b, ι x.1 = x.2.2 ∧ ∀ lam ρ, A lam ρ → (lam x.2.1).plain = ρ x.1) →
    (∀ x ∈ b, κ x.1 = .int ∨ κ x.1 = .bool → x.2.2.isSome = true) →
    ∃ new ms, sz'.out.toList = sz.out.toList ++ new ∧ Mean κ may D call str env names its ms ∧ StepOk D sz.st sz'.st (new.flatMap itemRoots) ∧
      FoundLt sz'.st.P (new.flatMap itemRoots) ∧ (∀ P', sz'.st.P.Le P' → sz.st.ops + (new.map (itemOps P'.vals)).sum ≤ sz'.st.ops) ∧
      (sz'.st.P.unfit = none ↔ sz.st.P.unfit = none ∧ ∀ m ∈ ms, m.Fits κ ι) ∧
      ((∀ x ∈ b, ∃ i, x.2.1 = .cap i ∧ sz.st.caps ≤ i ∧ i < sz'.st.caps) ∧ (b.map (·.2.1)).Nodup) ∧
      (∀ (Lf L : Key → Prop), (∀ k, L k → Lf k) → (∀ x ∈ b, Lf x.2.1) → (∀ i, sz.st.caps ≤ i → i < sz'.st.caps → Lf (.cap i) → ∃ x ∈ b, x.2.1 = .cap i) →
        (∀ j, j < names.length → LeafAt sz.st.P L sz.slots[j]!) → (∀ j, j < nA → ∃ i, sz.st.P.vals[sz.slots[j]!]!.key = .arg i) →
        ∀ P', ProgOk D P' → sz'.st.P.Le P' → ItemsFacts P' Lf L sz.st.seen new) ∧
      (∀ P', sz'.st.P.Le P' → new.flatMap (itemNos P') = List.range' sz.st.caps (sz'.st.caps - sz.st.caps)) ∧
      (∀ P', ProgOk D P' → sz'.st.P.Le P' → ∀ lam ρ, A lam ρ → ∀ Ms, MatchesAre (P'.sem D.psets lam) new Ms →
        refItems (P'.sem D.psets lam) new Ms = mItems ρ ms Ms) ∧
      (∀ P', ProgOk D P' → sz'.st.P.Le P' → ∀ lam ρ, A lam ρ → ∀ Ms, MatchEnv ρ ms Ms → UsesAre (P'.sem D.psets lam) new Ms →
        MatchesAre (P'.sem D.psets lam) new Ms) ∧
      (∀ P', sz'.st.P.Le P' → ItemsOrg P' sz.slots nA new) ∧
      (∀ x ∈ b, ∀ P', ProgOk D P' → sz'.st.P.Le P' → ∃ a, a < nA ∧
        (∃ bd chs caps msg t, MItem.is names[a]! bd chs caps msg ∈ ms ∧ (t, x.2.2, x.1) ∈ caps) ∧
        ∀ v, v < P'.vals.size → P'.vals[v]!.key = x.2.1 → P'.vals[v]!.origin = if x.2.2.isSome then none else some a) ∧
      ∀ m ∈ ms, ∀ c ∈ m.caps, (∃ x ∈ b, x.1 = c.2.2 ∧ x.2.2 = c.2.1) ∧ ∃ it ∈ its, ∃ c' ∈ it.caps, c'.name = c.2.2 ∧ c'.range.isSome = c.2.1.isSome := by
  intro its
  induction its with
  | nil =>
    intro names sz sz' b hs h _ _ _ _ _ _ _ _
    obtain ⟨rfl, rfl⟩ := hs
    exact ⟨[], [], by simp, trivial, ⟨h, .refl h.prog, Nat.le_refl _, fun _ _ => rfl⟩, by simp [FoundLt, foundIn], by simp, by simp, by simp,
      fun _ _ _ _ _ _ _ _ _ _ => trivial, by simp, fun _ _ _ _ _ _ _ _ => rfl, fun _ _ _ _ _ _ _ _ _ => trivial, fun _ _ => trivial, by simp, by simp⟩
  | cons it its ih =>
    intro names sz sz' b hs h hsl hn hC hi hnA harg0 hb hbk
    cases it with
    | expr body free wt fs msg off =>
      obtain ⟨t, t1, t2, v, P, calls, R, st', ht, h1, h2, hrest⟩ := hs
      obtain ⟨⟨x, hx⟩, hfs, hi⟩ := hi
      obtain ⟨k0, k1, k2, k3, k4, k5, k6, k7, k8, k9, k10⟩ := condition_ok (fun lam ρ h k => (hA lam ρ h k).1) ht h hC hx hn h1 h2
      have hinv : CInv D { st' with ops := st'.ops + fs.size } := ⟨k1.prog, k1.size, k1.caps, k1.seen⟩
      obtain ⟨new, ms, l1, l2, l3, l4, l5, l6, ⟨l7, l7n⟩, l8, l9, l10, l11, l13, l14, l12⟩ := ih hrest hinv hsl (hn.grow k2) k3 hi hnA
        (fun j hj => by obtain ⟨i, g3⟩ := harg0 j hj; exact ⟨i, by dsimp only; rw [k2.le.get (hn j (by omega)).lt]; exact g3⟩) hb hbk
      have hRlt : ∀ v ∈ R.1.toList, v < st'.P.vals.size := fun v hv => by
        obtain ⟨o, ho⟩ := k6.ops v (Array.mem_toList_iff.mp hv); exact ho.1
      dsimp only at l3 l4 l5 l6 l7 l8 l9
      refine ⟨.expr R (fs.map fun a => sz.slots[a]!) msg :: new, .expr x (fs.toList.map (names[·]!)) msg :: ms, by rw [l1]; simp, ⟨hx, rfl, rfl, l2⟩,
        ⟨l3.inv, k2.trans l3.grown, by rw [← k7]; exact l3.caps, fun P' hP' => ?_⟩, ?_, ?_, ?_, ⟨by rw [← k7]; exact l7, l7n⟩, ?_, ?_, ?_, fun P' hP' hle lam ρ ha Ms hM hU => l11 P' hP' hle lam ρ ha Ms hM hU, l13, fun x hx P' hP' hle => ?_, fun m hm c hc => ?_⟩
      · rw [l3.steps P' hP']
        dsimp only
        rw [k9]
        simp only [foundIn, List.flatMap_cons, itemRoots, List.flatMap_append, List.flatMap_nil, List.foldl_append, List.append_nil]
        rw [addReads_grow k1.prog (l3.grown.le.trans hP') _ _ hRlt]
      · intro v hv
        simp only [foundIn, List.flatMap_cons, itemRoots, List.flatMap_append, List.flatMap_nil, List.append_nil, List.mem_append] at hv
        rcases hv with hv | hv
        · exact Nat.lt_of_lt_of_le (hRlt v hv) l3.grown.le.1
        · exact l4 v hv
      · intro P' hP'
        have := l5 P' hP'
        have : condOps P'.vals R = condOps st'.P.vals R := condOps_grow (l3.grown.le.trans hP') hRlt
        simp only [List.map_cons, List.sum_cons, itemOps, Array.size_map]; omega
      · rw [l6, k5]; simp only [List.forall_mem_cons, MItem.Fits]
        constructor
        · rintro ⟨⟨a, b⟩, c⟩; exact ⟨a, b, c⟩
        · rintro ⟨a, b, c⟩; exact ⟨⟨a, b⟩, c⟩
      · intro Lf L hL hLb hLi hleaf harg P' hP' hle
        have hle1 := l3.grown.le.trans hle
        refine ⟨hL, (k10 L fun j hj => (hleaf j hj).within).le hle1, fun a ha => ?_, st'.seen, k6.grow k1.prog hle1, ?_⟩
        · obtain ⟨j, hj, rfl⟩ := Array.mem_map.mp ha
          have hjn := hfs j hj
          obtain ⟨g1, g2⟩ := hleaf j (by omega)
          obtain ⟨i, g3⟩ := harg j hjn
          have g4 := k2.le.trans hle1
          refine ⟨Nat.lt_of_lt_of_le g1 g4.1, i, by rw [g4.get g1]; exact g3, ?_⟩
          rcases g2 with ⟨i', g5, g6⟩ | ⟨i', g5, _⟩
          · rw [g3] at g5; cases g5; exact g6
          · rw [g3] at g5; cases g5
        · refine l8 Lf L hL hLb (by rw [k7]; exact hLi) (fun j hj => (hleaf j hj).grow k2.le fun _ h => h) (fun j hj => ?_) P' hP' hle
          obtain ⟨i, g3⟩ := harg j hj
          exact ⟨i, by rw [k2.le.get (hleaf j (by omega)).1]; exact g3⟩
      · intro P' hle; simp only [List.flatMap_cons, itemNos, List.nil_append]; rw [l9 P' hle, k7]
      · intro P' hP' hle lam ρ ha Ms hM
        have hle1 := l3.grown.le.trans hle
        have hr := (k4.le k1.prog hP' hle1).val lam ρ ha
        have hf : ((fs.map fun a => sz.slots[a]!).any fun a => (P'.sem D.psets lam)[a]! == .flt .nan) = (fs.toList.map (names[·]!)).any fun n => ρ n == .flt .nan := by
          rw [Array.any_map, ← Array.any_toList, List.any_map]
          rw [Bool.eq_iff_iff, List.any_eq_true, List.any_eq_true]
          refine exists_congr fun a => and_congr_right fun ha' => ?_
          have hj := hfs a (Array.mem_toList_iff.mp ha')
          have := ((hn a (by omega)).le h.prog hP' (k2.le.trans hle1)).val lam ρ ha
          simp only [Function.comp_apply]
          rw [show ρ names[a]! = Inl.eval ρ (.var names[a]!) from rfl, ← this, plain_flt]
        unfold refItems mItems
        rw [hf, ← hr, plain_isTrue, l10 P' hP' hle lam ρ ha Ms hM]
      · obtain ⟨a, g1, ⟨bd, chs, caps, msg', t, g2, g3⟩, g4⟩ := l14 x hx P' hP' hle
        exact ⟨a, g1, ⟨bd, chs, caps, msg', t, List.mem_cons_of_mem _ g2, g3⟩, g4⟩
      · rcases List.mem_cons.mp hm with rfl | hm
        · cases hc
        · obtain ⟨g1, it, g2, g3⟩ := l12 m hm c hc
          exact ⟨g1, it, List.mem_cons_of_mem _ g2, g3⟩
    | is a p facts caps bound msg off =>
      obtain ⟨t, t1, t2, t3, t4, t5, ranges, e, k, B, vs, st1, checks, st2, b', ht, h1, h2, hle0, hac, ht4, huc, hrest, rfl⟩ := hs
      obtain ⟨ha, hi⟩ := hi
      obtain ⟨mchs, hmch⟩ := hpm p ranges 0 B t2 t3 h2
      generalize hmc : ownCaps B ranges caps = mcaps at *
      have hnames : mcaps.map (·.2.2) = caps.toList.map (·.name) := by
        rw [← hmc]
        refine List.ext_getElem (by simp [ownCaps]) fun j h1 h2 => ?_
        have : j < caps.size := by simpa using h2
        simp [ownCaps, this]
      have hinv0 : CInv D ({ sz.st with ops := sz.st.ops + facts.ops + 1 } : CSt) := ⟨h.prog, h.size, h.caps, h.seen⟩
      have hbind : ∀ (j : Nat) (m : MCap), mcaps[j]? = some m → (m.2.2, Key.cap (sz.st.caps + j), m.2.1) ∈ bindsOf sz.st.caps mcaps := by
        intro j m hj
        refine List.mem_iff_getElem?.mpr ⟨j, ?_⟩
        rw [bindsOf, List.getElem?_mapIdx, hj]; rfl
      obtain ⟨a1, a2, a3, a4, a5, a6, a7, _⟩ := addCaps_ok _ hinv0 hac
      rw [List.length_map] at a7
      obtain ⟨b1, b2, b3, b4⟩ := addCaps_names (A := A) (ι := ι) (κ := κ) (mcaps := mcaps) hinv0 hac
        (fun m hm => by obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hm; exact (hb _ (List.mem_append_left _ (hbind j m hj))).1)
        (fun m hm => by obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hm; exact hbk _ (List.mem_append_left _ (hbind j m hj)))
        (fun lam ρ hl j m hj => (hb _ (List.mem_append_left _ (hbind j m hj))).2 lam ρ hl)
      dsimp only at a2 a3 a4 a5 a6 a7 b2 b3
      obtain ⟨c0, chs, c1, c2, c3, c4, c5, c6, c7, c8, c9⟩ := useChecks_ok ht4 a1 hmch huc
      have hchs : checks.toList = chs := by simpa using c1
      have g1 := a2.trans c2.grown
      -- The names so far, and those of the captures.
      have hslots : ∀ j, j < names.length → (sz.slots ++ vs)[j]! = sz.slots[j]! := by
        intro j hj; have : j < sz.slots.size := by omega
        rw [Array.getElem!_eq_getD, Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.getD_eq_getD_getElem?, Array.getElem?_append_left this]
      have hslots2 : ∀ j, (sz.slots ++ vs)[names.length + j]! = vs[j]! := by
        intro j
        rw [Array.getElem!_eq_getD, Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.getD_eq_getD_getElem?, Array.getElem?_append_right (by omega), hsl, Nat.add_sub_cancel_left]
      have hnm : ∀ j, j < names.length → (names ++ caps.toList.map (·.name))[j]! = names[j]! := by
        intro j hj; simp [List.getElem_append_left, hj, Nat.lt_add_right]
      have hnm2 : ∀ j, j < mcaps.length → (names ++ caps.toList.map (·.name))[names.length + j]! = (mcaps.map (·.2.2))[j]! := by
        intro j hj; rw [hnames]
        rw [List.getElem!_eq_getElem?_getD, List.getElem!_eq_getElem?_getD, List.getElem?_append_right (by omega), Nat.add_sub_cancel_left]
      have hlen : (names ++ caps.toList.map (·.name)).length = names.length + mcaps.length := by rw [List.length_append, ← hnames, List.length_map]
      have hn' : NamesAre D κ ι A st2.P (names ++ caps.toList.map (·.name)) (sz.slots ++ vs) := by
        intro j hj
        rw [hlen] at hj
        by_cases hlt : j < names.length
        · rw [hslots j hlt, hnm j hlt]; exact hn.grow g1 j hlt
        · obtain ⟨j', rfl⟩ : ∃ j', j = names.length + j' := ⟨j - names.length, by omega⟩
          rw [hslots2, hnm2 j' (by omega)]
          exact b2.grow c2.grown j' (by rw [List.length_map]; omega)
      obtain ⟨new, ms, l1, l2, l3, l4, l5, l6, ⟨l7, l7n⟩, l8, l9, l10, l11, l13, l14, l12⟩ := ih hrest c2.inv (by rw [hlen]; simp [hsl, b1]) hn' (hC.grow g1) hi (by omega)
        (fun j hj => by obtain ⟨i, g3⟩ := harg0 j hj; exact ⟨i, by dsimp only; rw [hslots j (by omega), g1.le.get (hn j (by omega)).lt]; exact g3⟩)
        (fun x hx => hb x (List.mem_append_right _ hx)) (fun x hx => hbk x (List.mem_append_right _ hx))
      dsimp only at l3 l4 l5 l6 l7 l8 l9 l10
      have hcapsle := c2.caps
      have hcapsle2 := l3.caps
      -- The captures written in the pattern, in the program.
      obtain ⟨own, hown⟩ : ∃ own : Array (Nat × Bool × Nat), own = (mcaps.mapIdx fun j (c : MCap) => (c.1, c.2.1.isSome, vs[j]!)).toArray := ⟨_, rfl⟩
      rw [← hown] at l1
      have hownget : ∀ (j : Nat) c, own[j]? = some c → ∃ m, mcaps[j]? = some m ∧ c = (m.1, m.2.1.isSome, vs[j]!) := by
        intro j c hj
        rw [hown, List.getElem?_toArray, List.getElem?_mapIdx] at hj
        cases hm : mcaps[j]? with
        | none => rw [hm] at hj; cases hj
        | some m => rw [hm] at hj; cases hj; exact ⟨m, rfl, rfl⟩
      have hownmem : ∀ c ∈ own, ∃ (j : Nat) (m : MCap), mcaps[j]? = some m ∧ c = (m.1, m.2.1.isSome, vs[j]!) := fun c hc => by
        obtain ⟨j, hj⟩ := Array.mem_iff_getElem?.mp hc
        obtain ⟨m, h1, h2⟩ := hownget j c hj; exact ⟨j, m, h1, h2⟩
      have hownsz : own.size = mcaps.length := by rw [hown]; simp
      have hcapsize : caps.size = mcaps.length := by rw [← hmc]; simp [ownCaps]
      have hroots : (CItem'.is sz.slots[a]! B bound checks own msg :: new).flatMap itemRoots = chs.flatMap usedRoots ++ new.flatMap itemRoots := by
        simp only [List.flatMap_cons, itemRoots, hchs]
      have hcv : ∀ {P'}, st2.P.Le P' → CapVals P' own := by
        intro P' hle c hc
        obtain ⟨j, m, hj, rfl⟩ := hownmem c hc
        obtain ⟨g3, g4⟩ := b3 j m hj
        have g5 := c2.grown.le.trans hle
        exact ⟨Nat.lt_of_lt_of_le g3 g5.1, _, by rw [g5.get g3]; exact g4⟩
      refine ⟨.is sz.slots[a]! B bound checks own msg :: new, .is names[a]! bound mchs mcaps msg :: ms, by rw [l1]; simp,
        ⟨rfl, rfl, rfl, ⟨ranges, B, t2, t3, h2, hmch, hmc.symm⟩, l2⟩, ⟨l3.inv, g1.trans l3.grown, by omega, fun P' hP' => ?_⟩, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
      · rw [hroots, l3.steps P' hP']
        rw [c2.steps P' (l3.grown.le.trans hP'), a6]
        simp only [foundIn, List.flatMap_append, List.foldl_append]
      · rw [hroots]
        intro v hv
        simp only [foundIn, List.flatMap_append, List.mem_append] at hv
        rcases hv with hv | hv
        · exact Nat.lt_of_lt_of_le (c3 v hv) l3.grown.le.1
        · exact l4 v hv
      · -- Its operations: the match, its captures and checks, and the conditions of its uses.
        intro P' hP'
        have hcount : (checks.toList.map (checkOps P'.vals)).sum + own.size ≤ facts.ops + usedOps P'.vals chs := by
          have key : ∀ {chs : List UCheck} {pcs : List PCheck}, Alike (fun u (pc : PCheck) => checkOps P'.vals u = pc.ops + ((usedRoots u).map (condOps P'.vals)).sum) chs pcs →
              ∀ n, (chs.map (checkOps P'.vals)).sum + n = pcs.foldl (fun n ch => n + ch.ops) n + usedOps P'.vals chs := by
            intro chs pcs h
            induction h with
            | nil => intro n; simp [usedOps]
            | @cons u pc chs pcs h1 _ ih =>
              intro n
              rw [List.map_cons, List.sum_cons, List.foldl_cons, h1]
              have := ih (n + pc.ops)
              simp only [usedOps, List.flatMap_cons, List.map_append, List.sum_append] at this ⊢
              omega
          have hal : Alike (fun u (pc : PCheck) => checkOps P'.vals u = pc.ops + ((usedRoots u).map (condOps P'.vals)).sum) chs B.checks.toList := by
            have h9 := c9 st2.P c2.inv.prog (.refl _)
            clear key hP' c4 c5 c6 c7 c8 c3 c2 hroots hchs c1 c9 huc h2 hle0
            generalize B.checks.toList = pcs at hmch
            induction hmch generalizing chs with
            | nil => cases h9; exact .nil
            | @cons pc m pcs ms h1 _ ih =>
              cases h9 with
              | @cons u _ chs _ h2 h3 =>
              refine .cons ?_ (ih _ h3)
              cases h1 with
              | range => cases u with | range _ _ _ => rfl | conds _ => exact h2.elim
              | @conds tg caps cs mcaps xs may e1 e2 e3 =>
                cases u with
                | range _ _ _ => exact h2.elim
                | conds u =>
                  obtain ⟨_, _, h4, _⟩ := h2
                  have h5 : u.caps.size = caps.size := by
                    have a := congrArg List.length h4; have b := congrArg List.length e1
                    simp at a b; omega
                  simp only [checkOps, PCheck.ops, usedRoots, h5, List.map_map]
                  rfl
          have := key hal caps.size
          rw [Array.foldl_toList] at this
          rw [hchs]; omega
        have := l5 P' hP'
        have := c4 P' (l3.grown.le.trans hP')
        simp only [List.map_cons, List.sum_cons, itemOps]; omega
      · rw [l6, c5, a3]; simp only [List.forall_mem_cons, MItem.Fits]
        constructor
        · rintro ⟨⟨a, b⟩, c⟩; exact ⟨a, b, c⟩
        · rintro ⟨a, b, c⟩; exact ⟨⟨a, b⟩, c⟩
      · have hfirst : ∀ x ∈ bindsOf sz.st.caps mcaps, ∃ i, x.2.1 = .cap i ∧ sz.st.caps ≤ i ∧ i < sz.st.caps + mcaps.length := by
          intro x hx
          obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hx
          rw [bindsOf, List.getElem?_mapIdx] at hj
          cases hm : mcaps[j]? with
          | none => rw [hm] at hj; cases hj
          | some m =>
            rw [hm] at hj; cases hj
            have := (List.getElem?_eq_some_iff.mp hm).1
            exact ⟨_, rfl, by omega, by omega⟩
        refine ⟨fun x hx => ?_, ?_⟩
        · rcases List.mem_append.mp hx with hx | hx
          · obtain ⟨i, e1, e2, e3⟩ := hfirst x hx; exact ⟨i, e1, e2, by omega⟩
          · obtain ⟨i, e1, e2, e3⟩ := l7 x hx; exact ⟨i, e1, by omega, e3⟩
        · rw [List.map_append]
          refine List.nodup_append.mpr ⟨?_, l7n, fun k hk k' hk' hkk => ?_⟩
          · rw [List.nodup_iff_pairwise_ne, List.pairwise_iff_getElem]
            intro i j hi hj hij he
            simp only [bindsOf, List.getElem_map, List.getElem_mapIdx, Key.cap.injEq] at he
            omega
          · obtain ⟨x, hx, rfl⟩ := List.mem_map.mp hk
            obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hk'
            obtain ⟨i, e1, _, e3⟩ := hfirst x hx
            obtain ⟨i', e4, e5, _⟩ := l7 y hy
            rw [e1, e4] at hkk; cases hkk; omega
      · intro Lf L hL hLb hLi hleaf harg P' hP' hle
        have hle1 := l3.grown.le.trans hle
        have hle2 := g1.le.trans hle1
        refine ⟨?_, hcv hle1, st2.seen, ?_, ?_⟩
        · obtain ⟨g3, g4⟩ := hleaf a (by omega)
          obtain ⟨i, g5⟩ := harg a ha
          refine ⟨Nat.lt_of_lt_of_le g3 hle2.1, i, by rw [hle2.get g3]; exact g5, ?_⟩
          rcases g4 with ⟨i', g6, g7⟩ | ⟨i', g6, _⟩
          · rw [g5] at g6; cases g6; exact g7
          · rw [g5] at g6; cases g6
        · rw [hchs, ← a4]
          refine c6 Lf (fun i h1 h2 h3 => ?_) P' hP' hle1
          obtain ⟨x, hx, hxi⟩ := hLi i (by omega) (by omega) h3
          rcases List.mem_append.mp hx with hx | hx
          · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hx
            rw [bindsOf, List.getElem?_mapIdx] at hj
            cases hm : mcaps[j]? with
            | none => rw [hm] at hj; cases hj
            | some m =>
              rw [hm] at hj; cases hj
              have := (List.getElem?_eq_some_iff.mp hm).1
              simp only [Key.cap.injEq] at hxi; omega
          · obtain ⟨i', e1, e2, _⟩ := l7 x hx
            rw [e1] at hxi; cases hxi; omega
        · have hkeys : ∀ k, capKeys P' own k → ∃ j m, mcaps[j]? = some m ∧ k = .cap (sz.st.caps + j) := by
            rintro k ⟨c, hc, rfl⟩
            obtain ⟨j, m, hj, rfl⟩ := hownmem c hc
            obtain ⟨g3, g4⟩ := b3 j m hj
            exact ⟨j, m, hj, by rw [(c2.grown.le.trans hle1).get g3]; exact g4⟩
          refine l8 Lf _ (fun k hk => ?_) (fun x hx => hLb x (List.mem_append_right _ hx)) (fun i h1 h2 h3 => ?_) (fun j hj => ?_) (fun j hj => ?_) P' hP' hle
          · rcases hk with hk | hk
            · exact hL k hk
            · obtain ⟨j, m, hj, rfl⟩ := hkeys k hk
              exact hLb _ (List.mem_append_left _ (hbind j m hj))
          · obtain ⟨x, hx, hxi⟩ := hLi i (by omega) h2 h3
            rcases List.mem_append.mp hx with hx | hx
            · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hx
              rw [bindsOf, List.getElem?_mapIdx] at hj
              cases hm : mcaps[j]? with
              | none => rw [hm] at hj; cases hj
              | some m =>
                rw [hm] at hj; cases hj
                have := (List.getElem?_eq_some_iff.mp hm).1
                simp only [Key.cap.injEq] at hxi; omega
            · exact ⟨x, hx, hxi⟩
          · rw [hlen] at hj
            by_cases hlt : j < names.length
            · rw [hslots j hlt]; exact (hleaf j hlt).grow g1.le fun _ h => .inl h
            · obtain ⟨j', rfl⟩ : ∃ j', j = names.length + j' := ⟨j - names.length, by omega⟩
              rw [hslots2]
              have hj' : j' < mcaps.length := by omega
              obtain ⟨g3, g4⟩ := b3 j' _ (List.getElem?_eq_getElem hj')
              refine ⟨Nat.lt_of_lt_of_le g3 c2.grown.le.1, .inr ⟨_, by rw [c2.grown.le.get g3]; exact g4, .inr ?_⟩⟩
              have hjo : j' < own.size := by omega
              obtain ⟨m, h3, h4⟩ := hownget j' own[j'] (by simp)
              exact ⟨own[j'], Array.getElem_mem _, by rw [h4]; simp only; rw [(c2.grown.le.trans hle1).get g3]; exact g4.symm⟩
          · rw [hslots j (by omega)]
            obtain ⟨i, g3⟩ := harg j hj
            exact ⟨i, by rw [g1.le.get (hleaf j (by omega)).1]; exact g3⟩
      · intro P' hle
        have hle1 := l3.grown.le.trans hle
        have e1 : own.toList.map (capNo P') = List.range' sz.st.caps mcaps.length := by
          refine List.ext_getElem (by simp [hownsz]) fun j hj1 hj2 => ?_
          have hj : j < own.size := by simpa using hj1
          obtain ⟨m, h3, h4⟩ := hownget j own[j] (by simp)
          obtain ⟨g3, g4⟩ := b3 j m h3
          have h8 : own[j].2.2 = vs[j]! := by rw [h4]
          simp only [List.getElem_map, Array.getElem_toList, List.getElem_range', capNo, h8, (c2.grown.le.trans hle1).get g3, g4]
          omega
        simp only [List.flatMap_cons, itemNos, hchs]
        rw [e1, c8 P' hle1, l9 P' hle, a7, List.range'_append_1,
          show List.range' st2.caps (sz'.st.caps - st2.caps) = List.range' (sz.st.caps + (mcaps.length + (st2.caps - (sz.st.caps + mcaps.length)))) (sz'.st.caps - st2.caps) by
            congr 1; omega, List.range'_append_1]
        congr 1; omega
      · intro P' hP' hle lam ρ hl Ms hM
        have hle1 := l3.grown.le.trans hle
        obtain ⟨hM1, hM2⟩ := hM
        unfold refItems mItems
        rw [l10 P' hP' hle lam ρ hl Ms.tail hM2]
        congr 1
        -- The argument, the same text.
        have hav := ((hn a (by omega)).le h.prog hP' (g1.le.trans hle1)).val lam ρ hl
        obtain ⟨i, g3⟩ := harg0 a ha
        have hle2 := g1.le.trans hle1
        have g4 := (hn a (by omega)).lt
        have hs := sem_leaf hP' lam (Nat.lt_of_lt_of_le g4 hle2.1) (by rw [hle2.get g4]; exact g3) (.inl ⟨i, rfl⟩)
        rw [hs, (hA lam ρ hl _).2] at hav
        have hav : lam (.arg i) = ρ names[a]! := hav
        have hcaps : ∀ u, UCheck.conds u ∈ checks.toList → CapVals P' u.caps := by
          intro u hu c hc
          rw [hchs] at hu
          obtain ⟨g5, i', g6, _⟩ := (c7 u hu).1 c hc
          exact ⟨Nat.lt_of_lt_of_le g5 hle1.1, i', by rw [hle1.get g5]; exact g6⟩
        unfold refIs mIs
        rw [hs, ← hav]
        cases hv : lam (.arg i) with
        | text s len =>
          dsimp only
          cases hr : (Ms.headD default).run s.toList with
          | mk at' n =>
          cases at' with
          | none => rfl
          | some at_ =>
            dsimp only
            obtain ⟨_, hM3⟩ := hM1 s len at_ n (hs.trans hv) hr
            rw [refChecks_eq hP' (fun k => (hA lam ρ hl k).1) (by rw [hchs]; exact c9 P' hP' hle1)
              (fun u hu => ⟨hcaps u hu, hM3 u (Array.mem_toList_iff.mp hu)⟩)]
        | _ => rfl
      · intro P' hP' hle lam ρ hl Ms hM hU
        have hle1 := l3.grown.le.trans hle
        obtain ⟨hM1, hM2⟩ := hM
        obtain ⟨hU1, hU2⟩ := hU
        refine ⟨fun s len at_ n h3 h4 => ⟨fun c hc => ?_, hU1 s len at_ n h3 h4⟩, l11 P' hP' hle lam ρ hl Ms.tail hM2 hU2⟩
        obtain ⟨j, m, hj, rfl⟩ := hownmem c hc
        obtain ⟨g3, g4⟩ := b3 j m hj
        have g5 := c2.grown.le.trans hle1
        have hsv := sem_leaf hP' lam (Nat.lt_of_lt_of_le g3 g5.1) (by rw [g5.get g3]; exact g4) (.inr ⟨_, rfl⟩)
        have hbm := (hb _ (List.mem_append_left _ (hbind j m hj))).2 lam ρ hl
        rw [(hA lam ρ hl _).2] at hbm
        have hav := ((hn a (by omega)).le h.prog hP' (g1.le.trans hle1)).val lam ρ hl
        rw [h3] at hav
        exact hsv.trans (hbm.trans (hM1 s len at_ n hav.symm h4 m (List.mem_of_getElem? hj)))
      · intro P' hle
        have hle1 := l3.grown.le.trans hle
        refine ⟨⟨a, ha, rfl, CapsOrg.grow (c2.grown.le.trans hle1) fun c hc => ?_, fun u hu => (c7 u (by rw [← hchs]; exact hu)).2.grow hle1⟩,
          ItemsOrg.slots (fun j hj => hslots j (by omega)) (l13 P' hle)⟩
        obtain ⟨j, m, hj, rfl⟩ := hownmem c hc
        exact ⟨(b3 j m hj).1, ⟨_, (b3 j m hj).2⟩, b4 j m hj⟩
      · intro x hx P' hP' hle
        have hle1 := l3.grown.le.trans hle
        rcases List.mem_append.mp hx with hx | hx
        · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp hx
          rw [bindsOf, List.getElem?_mapIdx] at hj
          cases hm : mcaps[j]? with
          | none => rw [hm] at hj; cases hj
          | some m =>
            rw [hm] at hj; cases hj
            obtain ⟨g3, g4⟩ := b3 j m hm
            have g5 := c2.grown.le.trans hle1
            refine ⟨a, ha, ⟨_, _, _, _, m.1, List.mem_cons_self, List.mem_of_getElem? hm⟩, fun v hv hk => ?_⟩
            have : v = vs[j]! := key_inj hP' hv (Nat.lt_of_lt_of_le g3 g5.1) (by rw [hk, g5.get g3, g4])
            rw [this, g5.get g3]; exact b4 j m hm
        · obtain ⟨a', g1, ⟨bd, chs', caps', msg', t, g2, g3⟩, g4⟩ := l14 x hx P' hP' hle
          exact ⟨a', g1, ⟨bd, chs', caps', msg', t, by rw [← hnm a' (by omega)]; exact List.mem_cons_of_mem _ g2, g3⟩, g4⟩
      · intro m hm c hc
        rcases List.mem_cons.mp hm with rfl | hm
        · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp (show c ∈ mcaps from hc)
          refine ⟨⟨_, List.mem_append_left _ (hbind j c hj), rfl, rfl⟩, _, List.mem_cons_self, caps[j]!, ?_, ?_⟩
          · have hjl := (List.getElem?_eq_some_iff.mp hj).1
            rw [getElem!_pos caps j (by omega)]; exact Array.mem_toList_iff.mpr (Array.getElem_mem _)
          · have hjl : j < caps.size := by have := (List.getElem?_eq_some_iff.mp hj).1; omega
            have h3 := (sizePat_data h1).2.2 j hjl
            rw [← hmc] at hj
            simp only [ownCaps, List.getElem?_map, List.getElem?_range hjl, Option.map_some, Option.some.injEq] at hj
            subst hj
            exact ⟨rfl, by rw [← h3]; simp [capIv]⟩
        · obtain ⟨⟨x, g0, g1⟩, it, g2, g3⟩ := l12 m hm c hc
          exact ⟨⟨x, List.mem_append_right _ g0, g1⟩, it, List.mem_cons_of_mem _ g2, g3⟩

end

end Haus.Compiled
