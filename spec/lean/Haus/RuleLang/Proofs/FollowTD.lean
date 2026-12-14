import Haus.RuleLang.Proofs.Glushkov

/-!
# The edges top down are Glushkov's (rules.md §9.6, the note's part 1; D11)

`Core.auto` builds the edges with `Core.flw`: `Core.fl` (Glushkov's empty
readings, first and last) bottom up, and the edges from `after(n)` top
down (`Core.followTD`), one list per node, each edge put in front of an
accumulator. This file proves that this is Glushkov's construction:

* `fl_empty`, `fl_first`, `fl_last`: `Core.fl` is `glushkov` without its edges;
* `flw_fst`, `flw_snd`: the one pass computes `fl` and `followTD`;
* `mem_followTD`: an edge of `followTD e aft` is an edge of `glushkov e`, or
  a last position of `e` followed by an entry of `aft`, the tags joined;
* `mem_followTD_nil`: with nothing after the whole pattern, exactly
  `glushkov`'s edges (as sets: the lists may differ in order and repeats,
  which `groupFollow` removes).

No hypothesis is needed: the identities hold for every core pattern.
-/

namespace Haus.RuleLang
open Haus

theorem fl_eq : ∀ (e : Core), e.fl.empty = (glushkov e).empty ∧ e.fl.first = (glushkov e).first ∧
    e.fl.last = (glushkov e).last
  | .eps | .sym _ _ => ⟨rfl, rfl, rfl⟩
  | .seq a b => by
    obtain ⟨ha1, ha2, ha3⟩ := fl_eq a
    obtain ⟨hb1, hb2, hb3⟩ := fl_eq b
    simp [Core.fl, glushkov, ha1, ha2, ha3, hb1, hb2, hb3]
  | .alt a b => by
    obtain ⟨ha1, ha2, ha3⟩ := fl_eq a
    obtain ⟨hb1, hb2, hb3⟩ := fl_eq b
    simp [Core.fl, glushkov, ha1, ha2, ha3, hb1, hb2, hb3]
  | .opt a => by
    obtain ⟨ha1, ha2, ha3⟩ := fl_eq a
    simp [Core.fl, glushkov, ha1, ha2, ha3]
  | .star a => by
    obtain ⟨ha1, ha2, ha3⟩ := fl_eq a
    simp [Core.fl, glushkov, ha2, ha3]
  | .tag k a => by
    obtain ⟨ha1, ha2, ha3⟩ := fl_eq a
    simp [Core.fl, glushkov, ha1, ha2, ha3]

theorem fl_empty (e : Core) : e.fl.empty = (glushkov e).empty := (fl_eq e).1
theorem fl_first (e : Core) : e.fl.first = (glushkov e).first := (fl_eq e).2.1
theorem fl_last (e : Core) : e.fl.last = (glushkov e).last := (fl_eq e).2.2

/-- The one pass computes `fl` and, given `after(e)`, `followTD` in front of the accumulator. -/
theorem flw_spec : ∀ (e : Core), e.flw.1 = e.fl ∧ ∀ aft acc, e.flw.2 aft acc = e.followTD aft ++ acc
  | .eps => ⟨rfl, fun _ _ => rfl⟩
  | .sym _ _ => ⟨rfl, fun _ _ => rfl⟩
  | .seq a b => by
    obtain ⟨ha1, ha2⟩ := flw_spec a
    obtain ⟨hb1, hb2⟩ := flw_spec b
    refine ⟨?_, fun aft acc => ?_⟩
    · simp only [Core.flw, Core.fl, ha1, hb1]
    · simp only [Core.flw, Core.followTD, ha2, hb2, hb1, List.append_assoc]
  | .alt a b => by
    obtain ⟨ha1, ha2⟩ := flw_spec a
    obtain ⟨hb1, hb2⟩ := flw_spec b
    refine ⟨?_, fun aft acc => ?_⟩
    · simp only [Core.flw, Core.fl, ha1, hb1]
    · simp only [Core.flw, Core.followTD, ha2, hb2, List.append_assoc]
  | .opt a => by
    obtain ⟨ha1, ha2⟩ := flw_spec a
    refine ⟨?_, fun aft acc => ?_⟩
    · simp only [Core.flw, Core.fl, ha1]
    · simp only [Core.flw, Core.followTD, ha2]
  | .star a => by
    obtain ⟨ha1, ha2⟩ := flw_spec a
    refine ⟨?_, fun aft acc => ?_⟩
    · simp only [Core.flw, Core.fl, ha1]
    · simp only [Core.flw, Core.followTD, ha2, ha1]
  | .tag k a => by
    obtain ⟨ha1, ha2⟩ := flw_spec a
    refine ⟨?_, fun aft acc => ?_⟩
    · simp only [Core.flw, Core.fl, ha1]
    · simp only [Core.flw, Core.followTD, ha2]

theorem flw_fst (e : Core) : e.flw.1 = e.fl := (flw_spec e).1
theorem flw_snd (e : Core) (aft : List (Nat × List Nat)) (acc : List (Nat × Nat × List Nat)) :
    e.flw.2 aft acc = e.followTD aft ++ acc := (flw_spec e).2 aft acc

/-- An edge of `g`, or a last position of `g` followed by an entry of `aft`. -/
def Follows (g : Gl) (aft : List (Nat × List Nat)) (p q : Nat) (t : List Nat) : Prop :=
  (p, q, t) ∈ g.follow ∨ ∃ tl t', (p, tl) ∈ g.last ∧ (q, t') ∈ aft ∧ t = tl ++ t'

theorem mem_afterSeq {B : Gl} {aft : List (Nat × List Nat)} {q : Nat} {t : List Nat} :
    (q, t) ∈ afterSeq B aft ↔ (q, t) ∈ B.first ∨ ∃ te t', te ∈ B.empty ∧ (q, t') ∈ aft ∧ t = te ++ t' := by
  simp only [afterSeq, List.mem_append, List.mem_flatMap, List.mem_map, Prod.exists, Prod.mk.injEq]
  constructor
  · rintro (h | ⟨te, hte, q', t', h, rfl, rfl⟩)
    · exact .inl h
    · exact .inr ⟨te, t', hte, h, rfl⟩
  · rintro (h | ⟨te, t', hte, h, rfl⟩)
    · exact .inl h
    · exact .inr ⟨te, hte, q, t', h, rfl, rfl⟩

theorem mem_afterTag {k : Nat} {aft : List (Nat × List Nat)} {q : Nat} {t : List Nat} :
    (q, t) ∈ afterTag k aft ↔ ∃ t', (q, t') ∈ aft ∧ t = (2 * k + 1) :: t' := by
  simp only [afterTag, List.mem_map, Prod.exists, Prod.mk.injEq]
  constructor
  · rintro ⟨q', t', h, rfl, rfl⟩; exact ⟨t', h, rfl⟩
  · rintro ⟨t', h, rfl⟩; exact ⟨q, t', h, rfl, rfl⟩

/-- **The edges top down**: those of `glushkov e`, and the last positions of `e` followed by `aft`. -/
theorem mem_followTD : ∀ (e : Core) (aft : List (Nat × List Nat)) (p q : Nat) (t : List Nat),
    (p, q, t) ∈ e.followTD aft ↔ Follows (glushkov e) aft p q t
  | .eps, aft, p, q, t => by simp [Core.followTD, Follows, glushkov]
  | .sym i _, aft, p, q, t => by
    simp only [Core.followTD, Follows, glushkov, List.mem_map, Prod.exists, Prod.mk.injEq, List.not_mem_nil,
      List.mem_singleton, false_or]
    constructor
    · rintro ⟨q', t', h, rfl, rfl, rfl⟩; exact ⟨[], t', ⟨rfl, rfl⟩, h, rfl⟩
    · rintro ⟨tl, t', ⟨rfl, rfl⟩, h, ht⟩; subst ht; exact ⟨q, _, h, rfl, rfl, rfl⟩
  | .seq a b, aft, p, q, t => by
    simp only [Core.followTD, List.mem_append, mem_followTD a, mem_followTD b, Follows, glushkov_seq, seq_follow,
      seq_last, mem_afterSeq, fl_first, fl_empty]
    constructor
    · rintro ((h | ⟨tl, t', hl, (hf | ⟨te, t'', he, ha, rfl⟩), rfl⟩) | (h | ⟨tl, t', hl, ha, rfl⟩))
      · exact .inl (.inl h)
      · exact .inl (.inr (.inr ⟨tl, t', hl, hf, rfl⟩))
      · exact .inr ⟨tl ++ te, t'', .inr ⟨tl, te, hl, he, rfl⟩, ha, by simp⟩
      · exact .inl (.inr (.inl h))
      · exact .inr ⟨tl, t', .inl hl, ha, rfl⟩
    · rintro ((h | h | ⟨t1, t2, hl, hf, rfl⟩) | ⟨tl, t', (hl | ⟨t1, t2, hl, he, rfl⟩), ha, rfl⟩)
      · exact .inl (.inl h)
      · exact .inr (.inl h)
      · exact .inl (.inr ⟨t1, t2, hl, .inl hf, rfl⟩)
      · exact .inr (.inr ⟨tl, t', hl, ha, rfl⟩)
      · exact .inl (.inr ⟨t1, t2 ++ t', hl, .inr ⟨t2, t', he, ha, rfl⟩, by simp⟩)
  | .alt a b, aft, p, q, t => by
    simp only [Core.followTD, List.mem_append, mem_followTD a, mem_followTD b, Follows, glushkov_alt, Gl.altOf]
    constructor
    · rintro ((h | ⟨tl, t', hl, ha, rfl⟩) | (h | ⟨tl, t', hl, ha, rfl⟩))
      · exact .inl (.inl h)
      · exact .inr ⟨tl, t', .inl hl, ha, rfl⟩
      · exact .inl (.inr h)
      · exact .inr ⟨tl, t', .inr hl, ha, rfl⟩
    · rintro ((h | h) | ⟨tl, t', (hl | hl), ha, rfl⟩)
      · exact .inl (.inl h)
      · exact .inr (.inl h)
      · exact .inl (.inr ⟨tl, t', hl, ha, rfl⟩)
      · exact .inr (.inr ⟨tl, t', hl, ha, rfl⟩)
  | .opt a, aft, p, q, t => by
    simp only [Core.followTD, mem_followTD a, Follows, glushkov_opt, Gl.optOf]
  | .star a, aft, p, q, t => by
    simp only [Core.followTD, mem_followTD a, Follows, glushkov_star, Gl.starOf, List.mem_append, mem_cross,
      fl_first]
    constructor
    · rintro (h | ⟨tl, t', hl, (hf | ha), rfl⟩)
      · exact .inl (.inl h)
      · exact .inl (.inr ⟨tl, t', hl, hf, rfl⟩)
      · exact .inr ⟨tl, t', hl, ha, rfl⟩
    · rintro ((h | ⟨t1, t2, hl, hf, rfl⟩) | ⟨tl, t', hl, ha, rfl⟩)
      · exact .inl h
      · exact .inr ⟨t1, t2, hl, .inl hf, rfl⟩
      · exact .inr ⟨tl, t', hl, .inr ha, rfl⟩
  | .tag k a, aft, p, q, t => by
    simp only [Core.followTD, mem_followTD a, Follows, glushkov_tag, Gl.tagOf, mem_afterTag]
    have hl : ∀ tl, (p, tl) ∈ (glushkov a).last.map (fun (p, t) => (p, t ++ [2 * k + 1])) ↔
        ∃ t1, (p, t1) ∈ (glushkov a).last ∧ tl = t1 ++ [2 * k + 1] := by
      intro tl
      simp only [List.mem_map, Prod.exists, Prod.mk.injEq]
      constructor
      · rintro ⟨p', t1, h, rfl, rfl⟩; exact ⟨t1, h, rfl⟩
      · rintro ⟨t1, h, rfl⟩; exact ⟨p, t1, h, rfl, rfl⟩
    simp only [hl]
    constructor
    · rintro (h | ⟨tl, t', hl, ⟨t'', ha, rfl⟩, rfl⟩)
      · exact .inl h
      · exact .inr ⟨tl ++ [2 * k + 1], t'', ⟨tl, hl, rfl⟩, ha, by simp⟩
    · rintro (h | ⟨tl, t', ⟨t1, hl, rfl⟩, ha, rfl⟩)
      · exact .inl h
      · exact .inr ⟨t1, (2 * k + 1) :: t', hl, ⟨t', ha, rfl⟩, by simp⟩

/-- **With nothing after the pattern, the edges top down are exactly Glushkov's.** -/
theorem mem_followTD_nil (e : Core) (p q : Nat) (t : List Nat) :
    (p, q, t) ∈ e.followTD [] ↔ (p, q, t) ∈ (glushkov e).follow := by
  rw [mem_followTD]; simp [Follows]

/-- The edges `Core.auto` stores come from the one pass: Glushkov's, as sets. -/
theorem mem_flw_nil (e : Core) (p q : Nat) (t : List Nat) :
    (p, q, t) ∈ e.flw.2 [] [] ↔ (p, q, t) ∈ (glushkov e).follow := by
  rw [flw_snd, List.append_nil, mem_followTD_nil]

end Haus.RuleLang
