import Haus.Compiled.Proofs.FileLoading
import Haus.Compiled.Proofs.OnceTypes

/-!
# Loading a schema takes linear work (core §14, "The work of loading")

`loadUnits_linear`: for every schema, whether it loads or not, loading takes
at most a constant times the characters of its files and its load cost
together, with the logarithm of sorting the literals of its sets and the
operations of its conditions. `loadUnits_constant`, `loadText_linear`: for
files within the text limit (core §13.3) that logarithm is a constant too.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Parts that build something of their own -/

theorem Exec.building {σ τ α : Type} {d : τ} {x : M τ α} {s : LoadSt σ} {Q : α × τ → LoadSt σ → Prop} {E : Err → LoadSt σ → Prop}
    (h : Exec x { entries := s.entries, pairs := s.pairs, work := s.work, warnings := s.warnings, warned := s.warned, noted := s.noted, data := d }
      (fun a t => Q (a, t.data) { entries := t.entries, pairs := t.pairs, work := t.work, warnings := t.warnings, warned := t.warned, noted := t.noted, data := s.data })
      (fun e t => E e { entries := t.entries, pairs := t.pairs, work := t.work, warnings := t.warnings, warned := t.warned, noted := t.noted, data := s.data })) : Exec (Compiled.building d x) s Q E := by
  unfold Exec Compiled.building at *
  dsimp only
  cases hx : x { entries := s.entries, pairs := s.pairs, work := s.work, warnings := s.warnings, warned := s.warned, noted := s.noted, data := d } <;> rw [hx] at h <;> exact h

theorem Exec.map {σ α β : Type} {f : α → β} {x : M σ α} {s : LoadSt σ} {Q : β → LoadSt σ → Prop} {E : Err → LoadSt σ → Prop} (h : Exec x s (fun a t => Q (f a) t) E) : Exec (f <$> x) s Q E := by
  unfold Exec at *
  simp only [Functor.map, EStateM.map]
  cases hx : x s <;> rw [hx] at h <;> exact h

/-- A loop whose rounds take a step each. -/
theorem forIn'_ticks {σ β γ : Type} : ∀ (xs : List γ) (f : (a : γ) → a ∈ xs → β → M σ (ForInStep β)) (b : β) (s : LoadSt σ), (∀ a h b s, Exec (f a h b) s (fun r t => (∃ b', r = .yield b') ∧ Took 1 s t) fun _ _ => False) →
    Exec (forIn' xs b f) s (fun _ t => Took xs.length s t) fun _ _ => False
  | [], f, b, s, _ => by rw [List.forIn'_nil]; exact Exec.pure (.refl _ _)
  | x :: xs, f, b, s, h => by
    rw [List.forIn'_cons]
    refine Exec.bind ((h x List.mem_cons_self b s).mono ?_ fun _ _ h => h)
    rintro r t ⟨⟨b', rfl⟩, ht⟩
    exact (forIn'_ticks xs _ b' t fun a ha b s => h a (List.mem_cons_of_mem _ ha) b s).mono (fun _ _ g => (ht.trans g).mono (by rw [List.length_cons]; omega)) fun _ _ h => h

/-! ## The whole -/

/-- The logarithm that loading files of the weight `W` needs at most, for sorting (`segment`). -/
def sortSteps (W : Nat) : Nat := 4 + lookupSteps (97 * W + 2000 * 2 ^ 24)

/-- So far at most `C` steps, with `rest` still to come, and `K` for each entry and pair charged. -/
def SoFar {σ : Type} (K C rest : Nat) (t : LoadSt σ) : Prop := t.work + rest ≤ C + K * (t.entries + t.pairs)

theorem SoFar.settled {K C k rest rest' : Nat} {s t : LoadSt FileSt} (h : SoFar K C rest s) (h0 : s.data = {}) (g : Settled K k 0 s t) (hr : k + rest' ≤ rest) : SoFar K C rest' t := by
  have h1 := g.work
  have h2 : unkinded s.data = 0 := by rw [h0]; rfl
  unfold SoFar charged at *; omega

theorem SoFar.lost {K C k rest : Nat} {s t : LoadSt FileSt} (h : SoFar K C rest s) (h0 : s.data = {}) (g : Lost K k s t) (hr : k ≤ rest) : SoFar K C 0 t := by
  have h1 := g.work
  have h2 : unkinded s.data = 0 := by rw [h0]; rfl
  unfold SoFar charged at *; omega

theorem SoFar.mono {σ : Type} {K C rest rest' : Nat} {t : LoadSt σ} (h : SoFar K C rest t) (hr : rest' ≤ rest) : SoFar K C rest' t := by unfold SoFar at *; omega

theorem defSets_weight {d : Def} {W : Nat} (h : d.weight ≤ W) : DefSets (lookupSteps W) (97 * W) d := by
  cases d with
  | type td =>
    intro r hr
    simp only [Def.weight, hr, ruleWeight] at h
    refine ⟨Nat.mul_le_mul_left _ (by omega), fun c hc => ?_⟩
    have h1 := sumOf_mem Clause.weight hc
    have h2 : c.weight ≤ W := by unfold Rule.weight at h; omega
    cases c with
    | tag p m o => simp only [Clause.weight] at h2; exact patSets_weight (p := p) (by omega)
    | case b cs o =>
      simp only [Clause.weight] at h2
      intro c hc
      have h3 := sumOf_mem Cond.weight hc
      have h4 : c.body.weight ≤ c.weight := by unfold Cond.weight; omega
      cases hb : c.body with
      | is x q => rw [hb] at h4; exact patSets_weight (Nat.le_trans h4 (by omega))
      | expr e => rw [hb] at h4; exact expSets_weight (Nat.le_trans h4 (by omega))
  | chars => trivial
  | fn n o ps e => exact defFits_weight (d := .fn n o ps e) h fun _ h => by cases h
  | pat n o p cs => exact defFits_weight (d := .pat n o p cs) h fun _ h => by cases h

/-- What the files of a schema hold. -/
def heldBySchema (units : Array SUnit) : Nat := sumOf (fun u : SUnit => u.file.weight) units

/-- What loading may take that no entry pays: a constant and a logarithm for what the files hold. -/
def loadRate (W : Nat) : Nat := defRate (lookupSteps W) (sortSteps W) + 6533

/--
**Loading a schema**, against what its files hold: every step of `loadUnits`,
from the names of the types to the last example, whether it ends or fails.
-/
theorem loadUnits_runs (std : Thunk StdRules) {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) (lenient : Bool) {W : Nat} (hW : heldBySchema units ≤ W) :
    Exec (loadUnits std units lenient) { data := () } (fun S t => t.work ≤ W * loadRate W + 1 + perEntry (sortSteps W) * (t.entries + t.pairs) ∧ S.work = t.work ∧ S.entries = t.entries ∧ S.pairs = t.pairs ∧ S.types.pieces ≤ 3160 * W + 1050 * t.entries + 4)
      fun _ t => t.work ≤ W * loadRate W + 1 + perEntry (sortSteps W) * (t.entries + t.pairs) := by
  generalize hA : sortSteps W = A
  generalize hR : defRate (lookupSteps W) A = R
  generalize hK : perEntry A = K
  have hK1 : 456 ≤ K := by rw [← hK]; exact Nat.le_trans (by decide) perEntry_le
  have hC : W * loadRate W + 1 = 6401 * W + 1 + (W + (W * R + 131 * W)) := by
    unfold loadRate
    rw [hA, hR, Nat.mul_add]; omega
  rw [hC]
  generalize hCe : 6401 * W + 1 + (W + (W * R + 131 * W)) = C
  have hall : allWeight units ≤ W := Nat.le_trans (sum_map_le units.toList fun u _ => u.file.typeWeight_le) hW
  have small : ∀ k : Nat, 456 * k ≤ K * k := fun k => Nat.mul_le_mul_right _ hK1
  have more : ∀ a b : Nat, K * a ≤ K * (a + b) := fun a b => Nat.mul_le_mul_left _ (Nat.le_add_right _ _)
  -- What has to be shown at an end.
  have fin : ∀ {σ : Type} {t : LoadSt σ}, SoFar K C 0 t → t.work ≤ C + K * (t.entries + t.pairs) := fun h => h
  unfold loadUnits
  -- 1. The types.
  refine Exec.bind (Exec.building (((compileTypes_runs hp lenient (s := { data := {} }) rfl (by decide)).known).mono ?_ ?_))
  rotate_left
  · rintro _ t ⟨_, h1, _⟩
    refine fin (t := { t with data := () }) ?_
    unfold SoFar
    have := small t.entries; have := more t.entries t.pairs
    dsimp only at h1 ⊢; omega
  rintro T t1 ⟨⟨_, h1, hc1⟩, e1⟩
  have hpieces := compileTypes_pieces hp (s := { data := {} }) rfl (by decide) e1
  have hdefs := compileTypes_defs hp (s := { data := {} }) rfl (by decide) e1
  have w1 : SoFar K C (W + (W * R + 131 * W)) t1 := by
    unfold SoFar
    have := small t1.entries; have := more t1.entries t1.pairs
    dsimp only at h1; omega
  dsimp only
  -- 2. The places of the types.
  rw [Std.Legacy.Range.forIn'_eq_forIn'_range']
  refine Exec.bind ((forIn'_ticks _ _ _ _ fun i hi b s => ?_).mono ?_ fun _ _ h => h.elim)
  · exact Exec.tick fun t ht => Exec.pure ⟨⟨_, rfl⟩, ht⟩
  intro ids t2 ht2
  have hlen : (List.range' 0 (Std.Legacy.Range.size [0:T.defs.size])).length ≤ W := by simp [Std.Legacy.Range.size]; omega
  have w2 : SoFar K C (W * R + 131 * W) t2 := by
    have := ht2.work; have := ht2.entries; have := ht2.pairs
    unfold SoFar at *
    dsimp only at *
    simp_all only
    omega
  have hc2 : t2.cost ≤ loadBudget := ht2.later.cost hc1
  -- 3. The rules, file by file.
  have hzip : units.zipIdx.toList.map (fun x => x.1.file.weight) = units.toList.map fun u => u.file.weight := by
    rw [Array.toList_zipIdx, show (fun x : SUnit × Nat => x.1.file.weight) = (fun u : SUnit => u.file.weight) ∘ Prod.fst from rfl, ← List.map_map]
    simp
  have hsum : (units.zipIdx.toList.map fun x => x.1.file.weight).sum ≤ W := by rw [hzip]; exact hW
  rw [← Array.forIn_toList]
  refine Exec.bind ((Exec.forInG (E := fun _ t => t.work ≤ C + K * (t.entries + t.pairs))
    (fun pre (st : Std.HashMap Nat TRule × Array TRule × Array (Array (String × Use)) × Own) (t : LoadSt Unit) => (t.cost ≤ loadBudget ∧ t1.entries ≤ t.entries) ∧ RulesFit (pre.map fun x : SUnit × Nat => x.1.file.weight).sum st.2.1 ∧
      ∃ post, units.zipIdx.toList = pre ++ post ∧ SoFar K C ((post.map fun x : SUnit × Nat => x.1.file.weight).sum * R + 131 * W) t) units.zipIdx.toList ?_ units.zipIdx.toList [] ({}, #[], #[], {}) t2 rfl
      ⟨⟨hc2, Nat.le_of_eq ht2.entries.symm⟩, ⟨Nat.le_refl 0, by simp⟩, units.zipIdx.toList, rfl, w2.mono (Nat.add_le_add_right (Nat.mul_le_mul_right _ hsum) _)⟩).mono ?_ fun _ _ h => h)
  · rintro pre ⟨unit, i⟩ post ⟨rules, all, pats, own⟩ t hx ⟨⟨i1, i5⟩, i2, post', i3, i4⟩
    obtain rfl : post' = (unit, i) :: post := List.append_cancel_left (i3.symm.trans hx)
    have hu : unit.file.weight ≤ W := by
      have : unit.file.weight ≤ (units.zipIdx.toList.map fun x => x.1.file.weight).sum := by rw [hx]; simp only [List.map_append, List.map_cons, List.sum_append_nat, List.sum_cons]; omega
      omega
    have hsumd : sumOf Def.weight unit.file.defs ≤ unit.file.weight := by unfold File.weight; omega
    have hle : sumOf Def.weight unit.file.defs * R ≤ unit.file.weight * R := Nat.mul_le_mul_right _ hsumd
    simp only [List.map_cons, List.sum_cons, Nat.add_mul] at i4
    let s1 : LoadSt FileSt := { entries := t.entries, pairs := t.pairs, work := t.work, warnings := t.warnings, warned := t.warned, noted := t.noted, data := {} }
    have run := loadRules_runs (T := T) (u := i) (file := unit.file) (skip := unit.skip) (ids := ids[i]!) (L := lookupSteps W) (A := A) (N := 97 * W) (by rw [← hA]; exact Nat.le_refl _)
      (fun d hd => defSets_weight (Nat.le_trans (sumOf_mem Def.weight hd) (Nat.le_trans hsumd hu))) own (s := s1) rfl i1
    rw [hR, hK] at run
    have ws : SoFar K C (unit.file.weight * R + (post.map fun x : SUnit × Nat => x.1.file.weight).sum * R + 131 * W) s1 := i4
    dsimp only
    refine Exec.bind (Exec.map (Exec.building (run.mono ?_ ?_)))
    · rintro ⟨rs, ps, own'⟩ v ⟨g1, g2⟩
      have wv : SoFar K C ((post.map fun x : SUnit × Nat => x.1.file.weight).sum * R + 131 * W) v := ws.settled rfl g1 (by omega)
      dsimp only at g2 ⊢
      rw [← Array.forIn_toList]
      -- The table of the rules takes no counted step.
      have ins : ∀ (l : List TRule) (m : Std.HashMap Nat TRule) (z : LoadSt Unit), Exec (ForIn.forIn l m fun r (m : Std.HashMap Nat TRule) => (pure (.yield (m.insert r.d r)) : M Unit _)) z (fun _ z' => z' = z) fun _ _ => False := by
        intro l
        induction l with
        | nil => intro m z; rw [List.forIn_nil]; exact Exec.pure rfl
        | cons r l ih => intro m z; rw [List.forIn_cons]; exact Exec.bind (Exec.pure (ih _ z))
      refine Exec.bind ((ins rs.toList rules _).mono ?_ fun _ _ h => h.elim)
      rintro m z rfl
      refine Exec.pure ⟨_, rfl, ⟨g1.later.cost i1, Nat.le_trans i5 g1.later.entries⟩, ⟨?_, fun R' hR' => ?_⟩, post, by simpa using hx, wv⟩
      · dsimp only
        rw [Array.toList_append, sum_append, sum_append]
        simp only [List.map_cons, List.map_nil, List.sum_cons, List.sum_nil]
        exact Nat.add_le_add i2.1 (Nat.le_trans g2.1 hsumd)
      · rcases Array.mem_append.mp hR' with hR' | hR'
        · exact i2.2 R' hR'
        · exact g2.2 R' hR'
    · intro _ v g
      exact fin (ws.lost rfl g (by omega))
  rintro ⟨rules, all, pats, own⟩ t3 ⟨⟨hc3, hent⟩, hall3, post, hpost, w3⟩
  obtain rfl : post = [] := by simpa using hpost
  simp only [List.map_nil, List.sum_nil, Nat.zero_mul, Nat.zero_add] at w3
  dsimp only at hall3 ⊢
  -- 4. The steps of all the rules together.
  let s3 : LoadSt FileSt := { entries := t3.entries, pairs := t3.pairs, work := t3.work, warnings := t3.warnings, warned := t3.warned, noted := t3.noted, data := {} }
  have w3' : SoFar K C (131 * W) s3 := w3
  have hargs : (all.toList.map fun r => 131 * r.args.size).sum ≤ 131 * W := by
    have h2 : ∀ l : List TRule, (l.map fun r => 131 * r.args.size).sum = 131 * (l.map fun r => r.args.size).sum := by
      intro l
      induction l with
      | nil => rfl
      | cons r l ih => simp only [List.map_cons, List.sum_cons, ih]; omega
    rw [h2]
    exact Nat.mul_le_mul_left _ (Nat.le_trans hall3.1 hsum)
  have hK2 : 1000 ≤ K := by rw [← hK]; exact perEntry_le
  refine Exec.bind (Exec.building ?_)
  rw [← Array.forIn_toList]
  have run : Costs 0 (do
      ForIn.forIn all.toList PUnit.unit fun r _ => do
        stepsOk T own (if r.args.any (·.through.contains none) then uuidSteps std else 0) r T.defs[r.d]!.off
        pure (ForInStep.yield PUnit.unit)
      pure () : RM Unit) ((all.toList.map fun r => 131 * r.args.size).sum + 0) := by
    refine (Costs.forIn (c := fun r : TRule => 131 * r.args.size) (fun _ => True) (fun r hr b _ => ?_) trivial).bind fun _ _ => .pure trivial
    exact Costs.le (k := 131 * r.args.size + 0) ((stepsOk_costs own _ r _ fun a ha => hall3.2 r (Array.mem_toList_iff.mp hr) a ha).bind fun _ _ => .pure ⟨_, rfl, trivial⟩) (Nat.le_refl _)
  refine (run s3 ⟨fun i F hF => by simp [s3] at hF, fun i F hF => by simp [s3] at hF⟩ (Nat.zero_le _)).mono ?_ ?_
  · rintro _ v ⟨_, g⟩
    have wv : SoFar K C 0 v := w3'.settled rfl (g.settled hK2 0) (by omega)
    have hv := (g.settled hK2 0).later.entries
    exact Exec.get (Exec.pure ⟨fin (t := v) wv, rfl, rfl, rfl, by show T.pieces ≤ 3160 * W + 1050 * v.entries + 4; dsimp only [s3] at hent hpieces hv; omega⟩)
  · intro _ v g
    exact fin (t := v) (w3'.lost rfl (g.lost hK2) (by omega))

/-! ## Against the text -/

/-- What `loadUnits_runs` allows, for the weight `8 · X` of files with `X` characters. -/
theorem linear_bound (X e p w : Nat) (h : w ≤ 8 * X * loadRate (8 * X) + 1 + perEntry (sortSteps (8 * X)) * (e + p)) : w ≤ 791840 * (sortSteps (8 * X) + 2) * (X + e + p) + 1 := by
  have hL : lookupSteps (8 * X) ≤ sortSteps (8 * X) := Nat.le_trans (lookupSteps_mono (by omega)) (Nat.le_add_left _ _)
  unfold loadRate at h
  generalize sortSteps (8 * X) = A at h hL ⊢
  have h1 : defRate (lookupSteps (8 * X)) A + 6533 ≤ 98980 * (A + 2) := by unfold defRate; omega
  have h2 := Nat.mul_le_mul_left (8 * X) h1
  have h3 : 8 * X * (98980 * (A + 2)) = 791840 * (A + 2) * X := by
    rw [show 791840 = 8 * 98980 from rfl, Nat.mul_assoc 8 98980, Nat.mul_right_comm 8 _ X]
  have h4 : perEntry A * (e + p) ≤ 791840 * (A + 2) * (e + p) := Nat.mul_le_mul_right _ (by unfold perEntry; omega)
  rw [Nat.add_assoc X, Nat.mul_add]; omega

/--
**Loading takes linear work** (core §14, "The work of loading"), for files of
any length, but for one logarithm: `A = sortSteps (8 · characters)` is that of
sorting (core §7.1), for the literals of a set and the operations a condition
needs. At most `791840 · (A + 2)` steps for each character, file, entry and
pair, and one more, whether loading ends or fails.
-/
theorem loadUnits_linear (std : Thunk StdRules) {texts : List Text} {units : Array SUnit} (ht : FromTexts texts units.toList) (lenient : Bool) :
    let bound := fun (e p : Nat) => 791840 * (sortSteps (8 * textSize texts) + 2) * (textSize texts + e + p) + 1
    Exec (loadUnits std units lenient) { data := () } (fun S t => t.work ≤ bound t.entries t.pairs ∧ S.work = t.work ∧ S.entries = t.entries ∧ S.pairs = t.pairs) fun _ t => t.work ≤ bound t.entries t.pairs :=
  (loadUnits_runs std (fun u hu => ht.parsed u (Array.mem_toList_iff.mpr hu)) lenient (W := 8 * textSize texts) ht.weight).mono (fun _ _ h => ⟨linear_bound _ _ _ _ h.1, h.2.1, h.2.2.1, h.2.2.2.1⟩) fun _ _ h => linear_bound _ _ _ _ h

/--
**Loading a schema takes at most a constant times its characters and its load
cost**, whether it loads or not, when its files have at most 2²⁵ characters,
one more counted for each file: a build has at most 2²⁴ bytes of text (core
§13.3).
-/
theorem loadUnits_constant (std : Thunk StdRules) {texts : List Text} {units : Array SUnit} (ht : FromTexts texts units.toList) (hl : textSize texts ≤ 2 ^ 25) (lenient : Bool) :
    Exec (loadUnits std units lenient) { data := () } (fun S t => t.work ≤ 34049120 * (textSize texts + t.cost) + 1 ∧ S.work = t.work ∧ S.cost = t.cost) fun _ t => t.work ≤ 34049120 * (textSize texts + t.cost) + 1 := by
  have hA : sortSteps (8 * textSize texts) ≤ 41 := by
    have h1 : lookupSteps (2 ^ 36) = 37 := by decide +kernel
    have h2 : lookupSteps (97 * (8 * textSize texts) + 2000 * 2 ^ 24) ≤ lookupSteps (2 ^ 36) := lookupSteps_mono (by omega)
    unfold sortSteps; omega
  have key : ∀ t : LoadSt Unit, t.work ≤ 791840 * (sortSteps (8 * textSize texts) + 2) * (textSize texts + t.entries + t.pairs) + 1 → t.work ≤ 34049120 * (textSize texts + t.cost) + 1 := fun t h => by
    refine Nat.le_trans h (Nat.succ_le_succ (Nat.mul_le_mul (by omega) ?_))
    unfold LoadSt.cost entryWeight; omega
  refine (loadUnits_linear std ht lenient).mono ?_ fun _ t h => key t h
  rintro S t ⟨h1, h2, h3, h4⟩
  exact ⟨key t h1, h2, by unfold Schema.cost LoadSt.cost; rw [h3, h4]⟩

/-- `loadUnits_constant` for a schema given as one text that loads, within the text limit: `S.work` counts every step that loading it took. -/
theorem loadText_linear {text : Text} (hl : text.length ≤ 2 ^ 24) {S : Compiled.Schema} (h : loadText text = .ok S) : S.work ≤ 34049120 * (text.length + 1 + S.cost) + 1 := by
  unfold loadText loadTextWith at h
  obtain ⟨file, h1, h⟩ := except_bind h
  obtain ⟨imports, _, h⟩ := except_bind h
  unfold load at h
  split at h
  · next S' s' h3 =>
    cases h
    have ht : FromTexts [text] (#[({ id := "./schema", file, imports } : SUnit)]).toList := ⟨(readText_ok h1).2, trivial⟩
    have := (loadUnits_constant stdRules ht (by simp only [textSize, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil]; omega) false).ok h3
    obtain ⟨g1, g2, g3⟩ := this
    simp only [textSize, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, Nat.add_zero] at g1
    rw [g2, g3]; exact g1
  · cases h

/--
**The types a loaded schema holds** (core §7.1, §14): definitions, nodes,
members, instances with their arguments, terms and names are at most
`25280 · (characters + files) + 1050 · entries + 4` pieces, for files of any
length. What is shared counts once (`Haus/Compiled/Pieces.lean`).
-/
theorem loadUnits_typePieces (std : Thunk StdRules) {texts : List Text} {units : Array SUnit} (ht : FromTexts texts units.toList) {lenient : Bool} {S : Compiled.Schema} {t : LoadSt Unit}
    (h : loadUnits std units lenient { data := () } = .ok S t) : S.types.pieces ≤ 25280 * textSize texts + 1050 * S.entries + 4 := by
  obtain ⟨_, _, h1, _, h2⟩ := (loadUnits_runs std (fun u hu => ht.parsed u (Array.mem_toList_iff.mpr hu)) lenient (W := 8 * textSize texts) ht.weight).ok h
  rw [h1]; omega

/-- The same for a schema given as one text that loads: at most `25280 · (n + 1 + cost) + 4` pieces. -/
theorem loadText_typePieces {text : Text} {S : Compiled.Schema} (h : loadText text = .ok S) : S.types.pieces ≤ 25280 * (text.length + 1 + S.cost) + 4 := by
  unfold loadText loadTextWith at h
  obtain ⟨file, h1, h⟩ := except_bind h
  obtain ⟨imports, _, h⟩ := except_bind h
  unfold load at h
  split at h
  · next S' s' h3 =>
    cases h
    have ht : FromTexts [text] (#[({ id := "./schema", file, imports } : SUnit)]).toList := ⟨(readText_ok h1).2, trivial⟩
    have := loadUnits_typePieces stdRules ht h3
    simp only [textSize, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, Nat.add_zero] at this
    unfold Schema.cost entryWeight; omega
  · cases h

end Haus.Compiled
