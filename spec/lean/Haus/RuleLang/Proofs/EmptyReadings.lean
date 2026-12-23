import Haus.RuleLang.Proofs.Ambiguity

/-!
# At most one empty reading per node (rules.md §9.6, D11)

`compilePat` rejects a pattern when `Core.emp` finds a node with two
different readings of the empty text, before building its automaton, and
otherwise asks `ambiguous`. This file proves that the extra test changes no
verdict (`emp_compile_verdict`), and that after it every node's `empty`
list in `glushkov` has at most one entry (`emp_glushkov_empty`), so the
build never multiplies sets of empty readings (the `({c1: ""} | "") … "a"`
case: `2ⁿ` sequences before, one now).

* `exists_reads`: a pattern whose sets are not empty reads some event list.
* `emp_reads`: a pattern whose `emp` is `t` reads the empty text with the
  tags `t`.
* `emp_none_two`: a pattern with a node of two empty readings has two
  different readings of one text: any reading of the rest around either.
* `emp_none_ambiguous`: hence `ambiguous` is true for it.

The hypothesis that every set has a character (`Core.SetsNonempty`) is
needed: with an empty set, `({c: ""} | "") X` reads no text at all, so it
is unambiguous, though its first part has two empty readings. Loading never
builds an empty set (`loadClass` rejects an empty item list, and every
literal, range and built-in class has a character), and `Proofs.LoadPatterns`
/ `Proofs.EndToEnd` (`load_masked_eq`) discharge `Core.SetsNonempty` end to
end from `load`.
-/

namespace Haus.RuleLang
open Haus

/-- Every set of `e` has a character. -/
def Core.SetsNonempty (e : Core) : Prop := ∀ s ∈ e.sets, ∃ c, s.mem c = true

theorem setsNonempty_of_ne_nil {e : Core} (hsets : e.SetsOk) (hne : ∀ s ∈ e.sets, s ≠ []) : e.SetsNonempty := by
  intro s hs
  match s, hs, hne s hs with
  | r :: rest, hs, _ =>
    obtain ⟨hle, c, hc⟩ := hsets _ hs r List.mem_cons_self
    exact ⟨c, by simp only [CharSet.mem, List.any_cons, Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq]; omega⟩

/-- A pattern whose sets have characters reads some event list. -/
theorem exists_reads : ∀ (e : Core), e.SetsNonempty → ∃ u, Reads e u
  | .eps, _ => ⟨[], .eps⟩
  | .sym i s, h => by
    obtain ⟨c, hc⟩ := h s (by simp [Core.sets])
    exact ⟨_, .sym (i := i) hc⟩
  | .seq a b, h => by
    obtain ⟨u, hu⟩ := exists_reads a fun s hs => h s (by simp [Core.sets, hs])
    obtain ⟨v, hv⟩ := exists_reads b fun s hs => h s (by simp [Core.sets, hs])
    exact ⟨_, .seq hu hv⟩
  | .alt a b, h => by
    obtain ⟨u, hu⟩ := exists_reads a fun s hs => h s (by simp [Core.sets, hs])
    exact ⟨_, .altL hu⟩
  | .opt _, _ => ⟨[], .none⟩
  | .star _, _ => ⟨[], .stop⟩
  | .tag _ a, h => by
    obtain ⟨u, hu⟩ := exists_reads a h
    exact ⟨_, .tag hu⟩

theorem tagEvs_ne_nil {t : List Nat} (h : t ≠ []) : tagEvs t ≠ [] := by
  simpa [tagEvs] using h

/-- A pattern whose `emp` is `t` reads the empty text, crossing `t`. -/
theorem emp_reads : ∀ (e : Core) {t : List Nat}, e.emp = some (some t) → Reads e (tagEvs t)
  | .eps, t, h => by simp only [Core.emp, Option.some.injEq] at h; subst h; exact .eps
  | .sym _ _, _, h => by simp [Core.emp] at h
  | .seq a b, t, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some x =>
      cases hb : b.emp with
      | none => cases x <;> simp [Core.emp, ha, hb] at h
      | some y =>
        cases x with
        | none => cases y <;> simp [Core.emp, ha, hb] at h
        | some ta =>
          cases y with
          | none => simp [Core.emp, ha, hb] at h
          | some tb =>
            simp only [Core.emp, ha, hb, Option.some.injEq] at h
            subst h
            rw [tagEvs_append]
            exact .seq (emp_reads a ha) (emp_reads b hb)
  | .alt a b, t, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some x =>
      cases hb : b.emp with
      | none => cases x <;> simp [Core.emp, ha, hb] at h
      | some y =>
        cases x with
        | none =>
          cases y with
          | none => simp [Core.emp, ha, hb] at h
          | some tb =>
            simp only [Core.emp, ha, hb, Option.some.injEq] at h
            subst h; exact .altR (emp_reads b hb)
        | some ta =>
          cases y with
          | none =>
            simp only [Core.emp, ha, hb, Option.some.injEq] at h
            subst h; exact .altL (emp_reads a ha)
          | some tb =>
            simp only [Core.emp, ha, hb] at h
            split at h
            · simp only [Option.some.injEq] at h; subst h; exact .altL (emp_reads a ha)
            · cases h
  | .opt a, t, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some x =>
      cases x with
      | none => simp only [Core.emp, ha, Option.some.injEq] at h; subst h; exact .none
      | some ta =>
        simp only [Core.emp, ha] at h
        split at h
        · simp only [Option.some.injEq] at h; subst h; exact .none
        · cases h
  | .star a, t, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some x =>
      cases x with
      | none => simp only [Core.emp, ha, Option.some.injEq] at h; subst h; exact .stop
      | some ta =>
        simp only [Core.emp, ha] at h
        split at h
        · simp only [Option.some.injEq] at h; subst h; exact .stop
        · cases h
  | .tag k a, t, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some x =>
      cases x with
      | none => simp [Core.emp, ha] at h
      | some ta =>
        simp only [Core.emp, ha, Option.map_some, Option.some.injEq] at h
        subst h
        have : tagEvs (2 * k :: ta ++ [2 * k + 1]) = .tg (2 * k) :: tagEvs ta ++ [.tg (2 * k + 1)] := by
          simp [tagEvs]
        rw [this]
        exact .tag (emp_reads a ha)

/-- Two different readings of one text. -/
def TwoReadings (e : Core) : Prop := ∃ u v, Reads e u ∧ Reads e v ∧ Ev.text u = Ev.text v ∧ u ≠ v

theorem twoReadings_seqL {a b : Core} (h : TwoReadings a) (hb : ∃ w, Reads b w) : TwoReadings (.seq a b) := by
  obtain ⟨u, v, hu, hv, ht, hne⟩ := h
  obtain ⟨w, hw⟩ := hb
  exact ⟨u ++ w, v ++ w, .seq hu hw, .seq hv hw, by simp [ht], fun h => hne (List.append_cancel_right h)⟩

theorem twoReadings_seqR {a b : Core} (ha : ∃ w, Reads a w) (h : TwoReadings b) : TwoReadings (.seq a b) := by
  obtain ⟨u, v, hu, hv, ht, hne⟩ := h
  obtain ⟨w, hw⟩ := ha
  exact ⟨w ++ u, w ++ v, .seq hw hu, .seq hw hv, by simp [ht], fun h => hne (List.append_cancel_left h)⟩

/-- **A node with two empty readings is an ambiguity**: the whole pattern has two different readings of one text. -/
theorem emp_none_two : ∀ (e : Core), e.SetsNonempty → e.emp = none → TwoReadings e
  | .eps, _, h | .sym _ _, _, h => by simp [Core.emp] at h
  | .seq a b, hs, h => by
    have hsa : a.SetsNonempty := fun s h' => hs s (by simp [Core.sets, h'])
    have hsb : b.SetsNonempty := fun s h' => hs s (by simp [Core.sets, h'])
    cases ha : a.emp with
    | none => exact twoReadings_seqL (emp_none_two a hsa ha) (exists_reads b hsb)
    | some x =>
      cases hb : b.emp with
      | none => exact twoReadings_seqR (exists_reads a hsa) (emp_none_two b hsb hb)
      | some y => cases x <;> cases y <;> simp [Core.emp, ha, hb] at h
  | .alt a b, hs, h => by
    have hsa : a.SetsNonempty := fun s h' => hs s (by simp [Core.sets, h'])
    have hsb : b.SetsNonempty := fun s h' => hs s (by simp [Core.sets, h'])
    cases ha : a.emp with
    | none =>
      obtain ⟨u, v, hu, hv, ht, hne⟩ := emp_none_two a hsa ha
      exact ⟨u, v, .altL hu, .altL hv, ht, hne⟩
    | some x =>
      cases hb : b.emp with
      | none =>
        obtain ⟨u, v, hu, hv, ht, hne⟩ := emp_none_two b hsb hb
        exact ⟨u, v, .altR hu, .altR hv, ht, hne⟩
      | some y =>
        cases x with
        | none => cases y <;> simp [Core.emp, ha, hb] at h
        | some ta =>
          cases y with
          | none => simp [Core.emp, ha, hb] at h
          | some tb =>
            simp only [Core.emp, ha, hb] at h
            split at h
            · cases h
            · next hne =>
              refine ⟨_, _, .altL (emp_reads a ha), .altR (emp_reads b hb), by simp, fun h' => ?_⟩
              exact hne (by simpa using Auto.tagEvs_inj h')
  | .opt a, hs, h => by
    cases ha : a.emp with
    | none =>
      obtain ⟨u, v, hu, hv, ht, hne⟩ := emp_none_two a hs ha
      exact ⟨u, v, .some hu, .some hv, ht, hne⟩
    | some x =>
      cases x with
      | none => simp [Core.emp, ha] at h
      | some ta =>
        simp only [Core.emp, ha] at h
        split at h
        · cases h
        · next hne =>
          have hne' : ta ≠ [] := fun h' => hne (by simp [h'])
          exact ⟨[], _, .none, .some (emp_reads a ha), by simp, fun h' => tagEvs_ne_nil hne' h'.symm⟩
  | .star a, hs, h => by
    cases ha : a.emp with
    | none =>
      obtain ⟨u, v, hu, hv, ht, hne⟩ := emp_none_two a hs ha
      exact ⟨u ++ [], v ++ [], .more hu .stop, .more hv .stop, by simp [ht], by simpa using hne⟩
    | some x =>
      cases x with
      | none => simp [Core.emp, ha] at h
      | some ta =>
        simp only [Core.emp, ha] at h
        split at h
        · cases h
        · next hne =>
          have hne' : ta ≠ [] := fun h' => hne (by simp [h'])
          refine ⟨[], tagEvs ta ++ [], .stop, .more (emp_reads a ha) .stop, by simp, fun h' => ?_⟩
          exact tagEvs_ne_nil hne' (by simpa using h'.symm)
  | .tag k a, hs, h => by
    cases ha : a.emp with
    | none =>
      obtain ⟨u, v, hu, hv, ht, hne⟩ := emp_none_two a hs ha
      exact ⟨_, _, .tag hu, .tag hv, by simp [ht], fun h' => hne (by simpa using h')⟩
    | some x => simp [Core.emp, ha] at h

/-- Numbering the positions changes no empty reading. -/
theorem number_emp : ∀ (e : Core) (n : Nat), (e.number n).1.emp = e.emp
  | .eps, _ | .sym _ _, _ => rfl
  | .seq a b, n | .alt a b, n => by simp only [Core.number, Core.emp]; rw [number_emp a, number_emp b]
  | .opt a, n | .star a, n | .tag _ a, n => by simp only [Core.number, Core.emp]; rw [number_emp a n]

/-- **The test before the automaton is an ambiguity the search would find**. -/
theorem emp_none_ambiguous (e : Core) (hst : e.StarsUntagged) (hsets : e.SetsOk) (hne : e.SetsNonempty)
    (h : e.emp = none) : e.auto.ambiguous = true := by
  cases ha : e.auto.ambiguous with
  | true => rfl
  | false =>
    have hun := (ambiguous_eq_false_iff e hst hsets).mp ha
    have hne' : e.numbered.SetsNonempty := by
      intro s hs; rw [Core.numbered, number_sets] at hs; exact hne s hs
    obtain ⟨u, v, hu, hv, ht, huv⟩ := emp_none_two e.numbered hne' (by rw [Core.numbered, number_emp]; exact h)
    exact absurd (hun u v hu hv ht) huv

/--
**The test changes no verdict**: `compilePat`'s condition, the test for two
empty readings before `ambiguous`, is `ambiguous`, on every pattern loading
builds whose sets have characters.
-/
theorem emp_compile_verdict (e : Core) (hst : e.StarsUntagged) (hsets : e.SetsOk) (hne : e.SetsNonempty) :
    (e.emp.isNone || e.auto.ambiguous) = e.auto.ambiguous := by
  cases h : e.emp with
  | none => simp [emp_none_ambiguous e hst hsets hne h]
  | some _ => simp

/-! ## After the test, every `empty` list has at most one entry -/

theorem eraseDups_single {α : Type} [BEq α] [LawfulBEq α] (a : α) : [a].eraseDups = [a] := by
  simp [List.eraseDups_cons]

theorem eraseDups_pair {α : Type} [BEq α] [LawfulBEq α] (a : α) : [a, a].eraseDups = [a] := by
  simp [List.eraseDups_cons]

/--
**One empty reading per node**: when `emp` finds none twice, `glushkov`'s
`empty` list is exactly the one reading (or none), at every node, so a
sequence's product of empty lists has at most one entry too.
-/
theorem emp_glushkov_empty : ∀ (e : Core) {x : Option (List Nat)}, e.emp = some x → (glushkov e).empty = x.toList
  | .eps, x, h => by simp only [Core.emp, Option.some.injEq] at h; subst h; rfl
  | .sym _ _, x, h => by simp only [Core.emp, Option.some.injEq] at h; subst h; rfl
  | .seq a b, x, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some xa =>
      cases hb : b.emp with
      | none => cases xa <;> simp [Core.emp, ha, hb] at h
      | some xb =>
        rw [glushkov_seq]
        simp only [Gl.seqOf, emp_glushkov_empty a ha, emp_glushkov_empty b hb]
        cases xa <;> cases xb <;> simp only [Core.emp, ha, hb, Option.some.injEq] at h <;> subst h <;> rfl
  | .alt a b, x, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some xa =>
      cases hb : b.emp with
      | none => cases xa <;> simp [Core.emp, ha, hb] at h
      | some xb =>
        rw [glushkov_alt]
        simp only [Gl.altOf, emp_glushkov_empty a ha, emp_glushkov_empty b hb, dedup]
        cases xa with
        | none =>
          cases xb <;> simp only [Core.emp, ha, hb, Option.some.injEq] at h <;> subst h <;>
            simp [List.eraseDups_cons]
        | some ta =>
          cases xb with
          | none => simp only [Core.emp, ha, hb, Option.some.injEq] at h; subst h; simp [List.eraseDups_cons]
          | some tb =>
            simp only [Core.emp, ha, hb] at h
            split at h
            · next he =>
              simp only [Option.some.injEq] at h; subst h
              have : ta = tb := by simpa using he
              subst this
              simp [List.eraseDups_cons]
            · cases h
  | .opt a, x, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some xa =>
      rw [glushkov_opt]
      simp only [Gl.optOf, emp_glushkov_empty a ha, dedup]
      cases xa with
      | none => simp only [Core.emp, ha, Option.some.injEq] at h; subst h; simp [List.eraseDups_cons]
      | some ta =>
        simp only [Core.emp, ha] at h
        split at h
        · next he =>
          simp only [Option.some.injEq] at h; subst h
          have : ta = [] := by simpa using he
          subst this
          simp [List.eraseDups_cons]
        · cases h
  | .star a, x, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some xa =>
      rw [glushkov_star]
      cases xa with
      | none => simp only [Core.emp, ha, Option.some.injEq] at h; subst h; rfl
      | some ta =>
        simp only [Core.emp, ha] at h
        split at h
        · simp only [Option.some.injEq] at h; subst h; rfl
        · cases h
  | .tag k a, x, h => by
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at h
    | some xa =>
      rw [glushkov_tag]
      simp only [Core.emp, ha, Option.some.injEq] at h
      subst h
      simp only [Gl.tagOf, emp_glushkov_empty a ha]
      cases xa <;> rfl

theorem emp_glushkov_length {e : Core} {x : Option (List Nat)} (h : e.emp = some x) :
    (glushkov e).empty.length ≤ 1 := by
  rw [emp_glushkov_empty e h]; cases x <;> simp

/-! ## Examples -/

-- `({c1: ""} | "") ({c2: ""} | "") "a"`: the first part already has two empty readings.
#guard
  let part (k : Nat) : Core := .alt (.tag k .eps) .eps
  (Core.seq (part 0) (.seq (part 1) (.sym 0 [(97, 97)]))).emp == none
-- `({c: ""})? "a"`: two empty readings of the option (with and without the tag).
#guard (Core.seq (.opt (.tag 0 .eps)) (.sym 0 [(97, 97)])).emp == none
-- `("" | "")`: one empty reading (the same, untagged, twice).
#guard (Core.alt .eps .eps).emp == some (some [])
-- `{c: ""} "a"`: one empty reading of the capture, none of the whole.
#guard (Core.seq (.tag 0 .eps) (.sym 0 [(97, 97)])).emp == some none

end Haus.RuleLang
