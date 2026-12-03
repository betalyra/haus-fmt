import Haus.RuleLang.Pattern

/-!
# Glushkov's sets read what the pattern reads

`glushkov e` lists the edges of the position automaton: `first`, `follow`,
`last`, and the tag sequences of the empty text. A **path** through them
(`Path`) is an event list: the tags of the first edge, a position reading
a character, the tags of the next edge, …, and the tags of the final edge.

**The theorem** (`reads_iff_path`): for a pattern whose positions are
numbered once and with no tag inside a repetition (both as loading builds
every pattern), the event lists the pattern reads (`Reads`) are exactly the
paths of its automaton. So the automaton's sets match the meaning, tag for
tag: this is the base of every claim about matching, captures and ambiguity.
-/

namespace Haus.RuleLang
open Haus

/-! ## What the proofs read off a core pattern -/

/-- The character positions of a pattern, left to right. -/
def Core.positions : Core → List Nat
  | .eps => []
  | .sym i _ => [i]
  | .seq a b | .alt a b => a.positions ++ b.positions
  | .opt a | .star a | .tag _ a => a.positions

/-- No tag anywhere inside. -/
def Core.Untagged : Core → Prop
  | .eps | .sym _ _ => True
  | .seq a b | .alt a b => a.Untagged ∧ b.Untagged
  | .opt a | .star a => a.Untagged
  | .tag _ _ => False

/-- No tag inside a repetition (draft: a capture, or a named pattern with captures or conditions, never stands in one). -/
def Core.StarsUntagged : Core → Prop
  | .eps | .sym _ _ => True
  | .seq a b | .alt a b => a.StarsUntagged ∧ b.StarsUntagged
  | .opt a | .tag _ a => a.StarsUntagged
  | .star a => a.Untagged

/-- Every position `i` reads the set `σ i`. -/
def Core.SetsAt (σ : Nat → CharSet) : Core → Prop
  | .eps => True
  | .sym i s => σ i = s
  | .seq a b | .alt a b => a.SetsAt σ ∧ b.SetsAt σ
  | .opt a | .star a | .tag _ a => a.SetsAt σ

/-! ## Paths -/

/-- The events of a tag sequence. -/
def tagEvs (t : List Nat) : List Ev := t.map .tg

@[simp] theorem tagEvs_nil : tagEvs [] = [] := rfl

@[simp] theorem tagEvs_append (t t' : List Nat) : tagEvs (t ++ t') = tagEvs t ++ tagEvs t' := by
  simp [tagEvs]

@[simp] theorem tagEvs_cons (k : Nat) (t : List Nat) : tagEvs (k :: t) = .tg k :: tagEvs t := rfl

/-- An automaton, as relations: the edges out of a state (the start `none` or a position), the final tag sequences, and what a position reads. -/
structure Edges where
  out : Option Nat → Nat → List Nat → Prop
  fin : Option Nat → List Nat → Prop
  ok : Nat → Char → Prop

/-- `Path E s u`: `u` is the rest of a path from state `s` to the end. -/
inductive Path (E : Edges) : Option Nat → List Ev → Prop
  | fin {s : Option Nat} {t : List Nat} : E.fin s t → Path E s (tagEvs t)
  | step {s : Option Nat} {q : Nat} {t : List Nat} {c : Char} {u : List Ev} :
      E.out s q t → E.ok q c → Path E (some q) u → Path E s (tagEvs t ++ .chr q c :: u)

/-- Glushkov's sets as an automaton, with `σ` giving each position's set. -/
def Gl.edges (σ : Nat → CharSet) (g : Gl) : Edges where
  out
    | none, q, t => (q, t) ∈ g.first
    | some p, q, t => (p, q, t) ∈ g.follow
  fin
    | none, t => t ∈ g.empty
    | some p, t => (p, t) ∈ g.last
  ok q c := (σ q).mem c = true

/-- A path from a position stays a path in a larger automaton, or in one that agrees on the positions it can reach. -/
theorem Path.restrict {E E' : Edges} (P : Nat → Prop)
    (hout : ∀ p q t, P p → E.out (some p) q t → P q ∧ E'.out (some p) q t)
    (hfin : ∀ p t, P p → E.fin (some p) t → E'.fin (some p) t)
    (hok : ∀ q c, E.ok q c → E'.ok q c) :
    ∀ {s u}, Path E s u → ∀ p, s = some p → P p → Path E' (some p) u := by
  intro s u h
  induction h with
  | fin hf => intro p hs hp; subst hs; exact .fin (hfin _ _ hp hf)
  | step ho hk _ ih =>
    intro p hs hp; subst hs
    obtain ⟨hq, ho'⟩ := hout _ _ _ hp ho
    exact .step ho' (hok _ _ hk) (ih _ rfl hq)

/-- `Path.restrict` without a condition on the positions. -/
theorem Path.lift {E E' : Edges}
    (hout : ∀ p q t, E.out (some p) q t → E'.out (some p) q t)
    (hfin : ∀ p t, E.fin (some p) t → E'.fin (some p) t)
    (hok : ∀ q c, E.ok q c → E'.ok q c) {s : Option Nat} {u : List Ev}
    (h : Path E s u) (p : Nat) (hs : s = some p) : Path E' (some p) u :=
  Path.restrict (fun _ => True) (fun p q t _ h => ⟨trivial, hout p q t h⟩) (fun p t _ h => hfin p t h) hok h p hs
    trivial

theorem tagEvs_eq_append_chr {t t' : List Nat} {q : Nat} {c : Char} {u : List Ev} :
    tagEvs t ≠ tagEvs t' ++ .chr q c :: u := by
  intro h
  have : Ev.chr q c ∈ tagEvs t := by rw [h]; simp
  simp [tagEvs] at this

/-! ## Glushkov's sets, one constructor at a time -/

def Gl.seqOf (A B : Gl) : Gl :=
  { empty := A.empty.flatMap fun t => B.empty.map (t ++ ·)
    first := A.first ++ A.empty.flatMap fun t => B.first.map fun (q, t') => (q, t ++ t')
    last := B.last ++ A.last.flatMap fun (p, t) => B.empty.map fun t' => (p, t ++ t')
    follow := A.follow ++ B.follow ++ cross A.last B.first }

def Gl.altOf (A B : Gl) : Gl := ⟨dedup (A.empty ++ B.empty), A.first ++ B.first, A.last ++ B.last, A.follow ++ B.follow⟩

def Gl.optOf (A : Gl) : Gl := { A with empty := dedup ([] :: A.empty) }

def Gl.starOf (A : Gl) : Gl := ⟨[[]], A.first, A.last, A.follow ++ cross A.last A.first⟩

def Gl.tagOf (k : Nat) (A : Gl) : Gl :=
  { empty := A.empty.map fun t => 2 * k :: t ++ [2 * k + 1]
    first := A.first.map fun (q, t) => (q, 2 * k :: t)
    last := A.last.map fun (p, t) => (p, t ++ [2 * k + 1])
    follow := A.follow }

theorem glushkov_seq (a b : Core) : glushkov (.seq a b) = Gl.seqOf (glushkov a) (glushkov b) := rfl
theorem glushkov_alt (a b : Core) : glushkov (.alt a b) = Gl.altOf (glushkov a) (glushkov b) := rfl
theorem glushkov_opt (a : Core) : glushkov (.opt a) = Gl.optOf (glushkov a) := rfl
theorem glushkov_star (a : Core) : glushkov (.star a) = Gl.starOf (glushkov a) := rfl
theorem glushkov_tag (k : Nat) (a : Core) : glushkov (.tag k a) = Gl.tagOf k (glushkov a) := rfl

theorem mem_cross {ls fs : List (Nat × List Nat)} {p q : Nat} {t : List Nat} :
    (p, q, t) ∈ cross ls fs ↔ ∃ t1 t2, (p, t1) ∈ ls ∧ (q, t2) ∈ fs ∧ t = t1 ++ t2 := by
  simp only [cross, List.mem_flatMap, List.mem_map, Prod.exists, Prod.mk.injEq]
  constructor
  · rintro ⟨p', t1, h1, q', t2, h2, rfl, rfl, rfl⟩; exact ⟨t1, t2, h1, h2, rfl⟩
  · rintro ⟨t1, t2, h1, h2, rfl⟩; exact ⟨p, t1, h1, q, t2, h2, rfl, rfl, rfl⟩

theorem mem_dedup {α : Type} [BEq α] [LawfulBEq α] {x : α} {xs : List α} : x ∈ dedup xs ↔ x ∈ xs :=
  List.mem_eraseDups

section
variable {A B : Gl}

theorem seq_empty {t : List Nat} :
    t ∈ (Gl.seqOf A B).empty ↔ ∃ t1 t2, t1 ∈ A.empty ∧ t2 ∈ B.empty ∧ t = t1 ++ t2 := by
  simp only [Gl.seqOf, List.mem_flatMap, List.mem_map]
  constructor
  · rintro ⟨t1, h1, t2, h2, rfl⟩; exact ⟨t1, t2, h1, h2, rfl⟩
  · rintro ⟨t1, t2, h1, h2, rfl⟩; exact ⟨t1, h1, t2, h2, rfl⟩

theorem seq_first {q : Nat} {t : List Nat} :
    (q, t) ∈ (Gl.seqOf A B).first ↔
      (q, t) ∈ A.first ∨ ∃ t1 t2, t1 ∈ A.empty ∧ (q, t2) ∈ B.first ∧ t = t1 ++ t2 := by
  simp only [Gl.seqOf, List.mem_append, List.mem_flatMap, List.mem_map, Prod.exists, Prod.mk.injEq]
  constructor
  · rintro (h | ⟨t1, h1, q', t2, h2, rfl, rfl⟩)
    · exact .inl h
    · exact .inr ⟨t1, t2, h1, h2, rfl⟩
  · rintro (h | ⟨t1, t2, h1, h2, rfl⟩)
    · exact .inl h
    · exact .inr ⟨t1, h1, q, t2, h2, rfl, rfl⟩

theorem seq_last {p : Nat} {t : List Nat} :
    (p, t) ∈ (Gl.seqOf A B).last ↔
      (p, t) ∈ B.last ∨ ∃ t1 t2, (p, t1) ∈ A.last ∧ t2 ∈ B.empty ∧ t = t1 ++ t2 := by
  simp only [Gl.seqOf, List.mem_append, List.mem_flatMap, List.mem_map, Prod.exists, Prod.mk.injEq]
  constructor
  · rintro (h | ⟨p', t1, h1, t2, h2, rfl, rfl⟩)
    · exact .inl h
    · exact .inr ⟨t1, t2, h1, h2, rfl⟩
  · rintro (h | ⟨t1, t2, h1, h2, rfl⟩)
    · exact .inl h
    · exact .inr ⟨p, t1, h1, t2, h2, rfl, rfl⟩

theorem seq_follow {p q : Nat} {t : List Nat} :
    (p, q, t) ∈ (Gl.seqOf A B).follow ↔
      (p, q, t) ∈ A.follow ∨ (p, q, t) ∈ B.follow ∨
        ∃ t1 t2, (p, t1) ∈ A.last ∧ (q, t2) ∈ B.first ∧ t = t1 ++ t2 := by
  simp only [Gl.seqOf, List.mem_append, mem_cross, or_assoc]

theorem tag_empty {k : Nat} {t : List Nat} :
    t ∈ (Gl.tagOf k A).empty ↔ ∃ t1, t1 ∈ A.empty ∧ t = 2 * k :: t1 ++ [2 * k + 1] := by
  simp only [Gl.tagOf, List.mem_map]
  constructor
  · rintro ⟨t1, h, rfl⟩; exact ⟨t1, h, rfl⟩
  · rintro ⟨t1, h, rfl⟩; exact ⟨t1, h, rfl⟩

theorem tag_first {k q : Nat} {t : List Nat} :
    (q, t) ∈ (Gl.tagOf k A).first ↔ ∃ t1, (q, t1) ∈ A.first ∧ t = 2 * k :: t1 := by
  simp only [Gl.tagOf, List.mem_map, Prod.exists, Prod.mk.injEq]
  constructor
  · rintro ⟨q', t1, h, rfl, rfl⟩; exact ⟨t1, h, rfl⟩
  · rintro ⟨t1, h, rfl⟩; exact ⟨q, t1, h, rfl, rfl⟩

theorem tag_last {k p : Nat} {t : List Nat} :
    (p, t) ∈ (Gl.tagOf k A).last ↔ ∃ t1, (p, t1) ∈ A.last ∧ t = t1 ++ [2 * k + 1] := by
  simp only [Gl.tagOf, List.mem_map, Prod.exists, Prod.mk.injEq]
  constructor
  · rintro ⟨p', t1, h, rfl, rfl⟩; exact ⟨t1, h, rfl⟩
  · rintro ⟨t1, h, rfl⟩; exact ⟨p, t1, h, rfl, rfl⟩

end

/-! ## The positions the sets name -/

/-- Every edge of `glushkov e` starts and ends at positions of `e`. -/
theorem glushkov_positions (e : Core) :
    (∀ q t, (q, t) ∈ (glushkov e).first → q ∈ e.positions) ∧
    (∀ p t, (p, t) ∈ (glushkov e).last → p ∈ e.positions) ∧
    (∀ p q t, (p, q, t) ∈ (glushkov e).follow → p ∈ e.positions ∧ q ∈ e.positions) := by
  induction e with
  | eps => simp [glushkov]
  | sym i s => simp [glushkov, Core.positions]
  | seq a b iha ihb =>
    obtain ⟨fa, la, wa⟩ := iha
    obtain ⟨fb, lb, wb⟩ := ihb
    simp only [glushkov_seq, Core.positions, List.mem_append]
    refine ⟨fun q t h => ?_, fun p t h => ?_, fun p q t h => ?_⟩
    · rcases seq_first.mp h with h | ⟨_, _, _, h, _⟩
      · exact .inl (fa _ _ h)
      · exact .inr (fb _ _ h)
    · rcases seq_last.mp h with h | ⟨_, _, h, _, _⟩
      · exact .inr (lb _ _ h)
      · exact .inl (la _ _ h)
    · rcases seq_follow.mp h with h | h | ⟨_, _, h1, h2, _⟩
      · exact ⟨.inl (wa _ _ _ h).1, .inl (wa _ _ _ h).2⟩
      · exact ⟨.inr (wb _ _ _ h).1, .inr (wb _ _ _ h).2⟩
      · exact ⟨.inl (la _ _ h1), .inr (fb _ _ h2)⟩
  | alt a b iha ihb =>
    obtain ⟨fa, la, wa⟩ := iha
    obtain ⟨fb, lb, wb⟩ := ihb
    simp only [glushkov_alt, Gl.altOf, Core.positions, List.mem_append]
    refine ⟨fun q t h => ?_, fun p t h => ?_, fun p q t h => ?_⟩
    · rcases h with h | h
      · exact .inl (fa _ _ h)
      · exact .inr (fb _ _ h)
    · rcases h with h | h
      · exact .inl (la _ _ h)
      · exact .inr (lb _ _ h)
    · rcases h with h | h
      · exact ⟨.inl (wa _ _ _ h).1, .inl (wa _ _ _ h).2⟩
      · exact ⟨.inr (wb _ _ _ h).1, .inr (wb _ _ _ h).2⟩
  | opt a ih => exact ih
  | star a ih =>
    obtain ⟨fa, la, wa⟩ := ih
    simp only [glushkov_star, Gl.starOf, Core.positions, List.mem_append, mem_cross]
    refine ⟨fa, la, fun p q t h => ?_⟩
    rcases h with h | ⟨_, _, h1, h2, _⟩
    · exact wa _ _ _ h
    · exact ⟨la _ _ h1, fa _ _ h2⟩
  | tag k a ih =>
    obtain ⟨fa, la, wa⟩ := ih
    simp only [Core.positions]
    refine ⟨fun q t h => ?_, fun p t h => ?_, fun p q t h => wa p q t h⟩
    · obtain ⟨_, h, _⟩ := tag_first.mp h; exact fa _ _ h
    · obtain ⟨_, h, _⟩ := tag_last.mp h; exact la _ _ h

/-- Without tags, the empty text is read with no tags. -/
theorem glushkov_empty_untagged : ∀ (e : Core), e.Untagged → ∀ t ∈ (glushkov e).empty, t = []
  | .eps, _, t, h => by simpa [glushkov] using h
  | .sym _ _, _, t, h => by simp [glushkov] at h
  | .seq a b, ⟨ha, hb⟩, t, h => by
    obtain ⟨t1, t2, h1, h2, rfl⟩ := seq_empty.mp h
    rw [glushkov_empty_untagged a ha t1 h1, glushkov_empty_untagged b hb t2 h2]; rfl
  | .alt a b, ⟨ha, hb⟩, t, h => by
    rw [glushkov_alt, Gl.altOf] at h
    rcases List.mem_append.mp (mem_dedup.mp h) with h | h
    · exact glushkov_empty_untagged a ha t h
    · exact glushkov_empty_untagged b hb t h
  | .opt a, ha, t, h => by
    rw [glushkov_opt, Gl.optOf] at h
    rcases List.mem_cons.mp (mem_dedup.mp h) with h | h
    · exact h
    · exact glushkov_empty_untagged a ha t h
  | .star _, _, t, h => by simpa [glushkov] using h
  | .tag _ _, h, _, _ => h.elim

/-! ## The theorem, one constructor at a time -/

section
variable {σ : Nat → CharSet}

theorem eps_iff {u : List Ev} : Path (Gl.edges σ (glushkov .eps)) none u ↔ u = [] := by
  constructor
  · rintro (⟨h⟩ | ⟨h⟩)
    · simp [Gl.edges, glushkov] at h; subst h; rfl
    · simp [Gl.edges, glushkov] at h
  · rintro rfl; exact .fin (t := []) (by simp [Gl.edges, glushkov])

theorem sym_iff {i : Nat} {s : CharSet} {u : List Ev} :
    Path (Gl.edges σ (glushkov (.sym i s))) none u ↔ ∃ c, (σ i).mem c = true ∧ u = [.chr i c] := by
  constructor
  · rintro (⟨h⟩ | ⟨h, hk, hu⟩)
    · simp [Gl.edges, glushkov] at h
    · simp only [Gl.edges, glushkov, List.mem_cons, Prod.mk.injEq, List.not_mem_nil, or_false] at h
      obtain ⟨rfl, rfl⟩ := h
      rcases hu with ⟨h'⟩ | ⟨h', _, _⟩
      · simp only [Gl.edges, glushkov, List.mem_cons, Prod.mk.injEq, List.not_mem_nil, or_false] at h'
        obtain ⟨-, rfl⟩ := h'
        exact ⟨_, hk, rfl⟩
      · simp [Gl.edges, glushkov] at h'
  · rintro ⟨c, hc, rfl⟩
    exact .step (t := []) (by simp [Gl.edges, glushkov]) hc (.fin (t := []) (by simp [Gl.edges, glushkov]))

/-! ### Sequences -/

theorem seq_fwd {A B : Gl} {u₂ : List Ev} (h₂ : Path (Gl.edges σ B) none u₂) :
    ∀ {s u₁}, Path (Gl.edges σ A) s u₁ → Path (Gl.edges σ (Gl.seqOf A B)) s (u₁ ++ u₂) := by
  -- B's paths from a position are paths of the sequence.
  have lift : ∀ {s v}, Path (Gl.edges σ B) s v → ∀ q, s = some q → Path (Gl.edges σ (Gl.seqOf A B)) (some q) v :=
    fun h q hs => Path.lift (E := Gl.edges σ B) (E' := Gl.edges σ (Gl.seqOf A B))
      (fun p q t h => seq_follow.mpr (.inr (.inl h)))
      (fun p t h => seq_last.mpr (.inl h)) (fun _ _ h => h) h q hs
  intro s u₁ h₁
  induction h₁ with
  | @fin s t hf =>
    cases h₂ with
    | @fin _ t' hf' =>
      rw [← tagEvs_append]
      refine .fin ?_
      cases s with
      | none => exact seq_empty.mpr ⟨t, t', hf, hf', rfl⟩
      | some p => exact seq_last.mpr (.inr ⟨t, t', hf, hf', rfl⟩)
    | @step _ q t' c v ho hk hv =>
      rw [← List.append_assoc, ← tagEvs_append]
      refine .step ?_ hk (lift hv q rfl)
      cases s with
      | none => exact seq_first.mpr (.inr ⟨t, t', hf, ho, rfl⟩)
      | some p => exact seq_follow.mpr (.inr (.inr ⟨t, t', hf, ho, rfl⟩))
  | @step s q t c v ho hk _ ih =>
    rw [List.append_assoc, List.cons_append]
    refine .step ?_ hk ih
    cases s with
    | none => exact seq_first.mpr (.inl ho)
    | some p => exact seq_follow.mpr (.inl ho)

theorem seq_bwd {a b : Core} (hnd : (a.positions ++ b.positions).Nodup) {u : List Ev}
    (h : Path (Gl.edges σ (Gl.seqOf (glushkov a) (glushkov b))) none u) :
    ∃ u₁ u₂, u = u₁ ++ u₂ ∧ Path (Gl.edges σ (glushkov a)) none u₁ ∧ Path (Gl.edges σ (glushkov b)) none u₂ := by
  obtain ⟨fa, la, wa⟩ := glushkov_positions a
  obtain ⟨fb, lb, wb⟩ := glushkov_positions b
  have disj : ∀ p, p ∈ a.positions → p ∈ b.positions → False := fun p ha hb =>
    (List.nodup_append.mp hnd).2.2 p ha p hb rfl
  -- From a position of `b`, a path of the sequence is a path of `b`.
  have down : ∀ {s v}, Path (Gl.edges σ (Gl.seqOf (glushkov a) (glushkov b))) s v →
      ∀ q, s = some q → q ∈ b.positions → Path (Gl.edges σ (glushkov b)) (some q) v := by
    refine Path.restrict (E := Gl.edges σ (Gl.seqOf (glushkov a) (glushkov b))) (E' := Gl.edges σ (glushkov b)) (· ∈ b.positions) (fun p q t hp h => ?_) (fun p t hp h => ?_) (fun _ _ h => h)
    · rcases seq_follow.mp h with h | h | ⟨_, _, h1, _, _⟩
      · exact (disj p (wa _ _ _ h).1 hp).elim
      · exact ⟨(wb _ _ _ h).2, h⟩
      · exact (disj p (la _ _ h1) hp).elim
    · rcases seq_last.mp h with h | ⟨_, _, h1, _, _⟩
      · exact h
      · exact (disj p (la _ _ h1) hp).elim
  -- From a position of `a`: a path of `a` to its end, then a path of `b`.
  have split : ∀ {s v}, Path (Gl.edges σ (Gl.seqOf (glushkov a) (glushkov b))) s v →
      ∀ p, s = some p → p ∈ a.positions →
        ∃ v₁ v₂, v = v₁ ++ v₂ ∧ Path (Gl.edges σ (glushkov a)) (some p) v₁ ∧
          Path (Gl.edges σ (glushkov b)) none v₂ := by
    intro s v h
    induction h with
    | @fin s t hf =>
      rintro p rfl hp
      rcases seq_last.mp hf with h | ⟨t1, t2, h1, h2, rfl⟩
      · exact (disj p hp (lb _ _ h)).elim
      · exact ⟨tagEvs t1, tagEvs t2, tagEvs_append _ _, .fin h1, .fin h2⟩
    | @step s q t c v ho hk hv ih =>
      rintro p rfl hp
      rcases seq_follow.mp ho with h | h | ⟨t1, t2, h1, h2, rfl⟩
      · obtain ⟨v₁, v₂, rfl, h₁, h₂⟩ := ih q rfl (wa _ _ _ h).2
        exact ⟨tagEvs t ++ .chr q c :: v₁, v₂, by simp, .step h hk h₁, h₂⟩
      · exact (disj p hp (wb _ _ _ h).1).elim
      · exact ⟨tagEvs t1, tagEvs t2 ++ .chr q c :: v, by simp, .fin h1,
          .step h2 hk (down hv q rfl (fb _ _ h2))⟩
  cases h with
  | @fin _ t hf =>
    obtain ⟨t1, t2, h1, h2, rfl⟩ := seq_empty.mp hf
    exact ⟨tagEvs t1, tagEvs t2, tagEvs_append _ _, .fin h1, .fin h2⟩
  | @step _ q t c v ho hk hv =>
    rcases seq_first.mp ho with h | ⟨t1, t2, h1, h2, rfl⟩
    · obtain ⟨v₁, v₂, rfl, h₁, h₂⟩ := split hv q rfl (fa _ _ h)
      exact ⟨tagEvs t ++ .chr q c :: v₁, v₂, by simp, .step h hk h₁, h₂⟩
    · exact ⟨tagEvs t1, tagEvs t2 ++ .chr q c :: v, by simp, .fin h1,
        .step h2 hk (down hv q rfl (fb _ _ h2))⟩

/-! ### Alternatives -/

theorem alt_fwd {A B : Gl} {u : List Ev} (left : Bool)
    (h : Path (Gl.edges σ (if left then A else B)) none u) : Path (Gl.edges σ (Gl.altOf A B)) none u := by
  have lift : ∀ {s v}, Path (Gl.edges σ (if left then A else B)) s v → ∀ q, s = some q →
      Path (Gl.edges σ (Gl.altOf A B)) (some q) v :=
    fun h q hs => Path.lift (E := Gl.edges σ (if left then A else B)) (E' := Gl.edges σ (Gl.altOf A B))
      (fun p q t h => by cases left <;> simp_all [Gl.edges, Gl.altOf])
      (fun p t h => by cases left <;> simp_all [Gl.edges, Gl.altOf]) (fun _ _ h => h) h q hs
  cases h with
  | fin hf => exact .fin (by cases left <;> simp_all [Gl.edges, Gl.altOf, mem_dedup])
  | step ho hk hv => exact .step (by cases left <;> simp_all [Gl.edges, Gl.altOf]) hk (lift hv _ rfl)

theorem alt_bwd {a b : Core} (hnd : (a.positions ++ b.positions).Nodup) {u : List Ev}
    (h : Path (Gl.edges σ (Gl.altOf (glushkov a) (glushkov b))) none u) :
    Path (Gl.edges σ (glushkov a)) none u ∨ Path (Gl.edges σ (glushkov b)) none u := by
  obtain ⟨fa, la, wa⟩ := glushkov_positions a
  obtain ⟨fb, lb, wb⟩ := glushkov_positions b
  have disj : ∀ p, p ∈ a.positions → p ∈ b.positions → False := fun p ha hb =>
    (List.nodup_append.mp hnd).2.2 p ha p hb rfl
  have downA : ∀ {s v}, Path (Gl.edges σ (Gl.altOf (glushkov a) (glushkov b))) s v →
      ∀ q, s = some q → q ∈ a.positions → Path (Gl.edges σ (glushkov a)) (some q) v := by
    refine Path.restrict (E := Gl.edges σ (Gl.altOf (glushkov a) (glushkov b))) (E' := Gl.edges σ (glushkov a)) (· ∈ a.positions) (fun p q t hp h => ?_) (fun p t hp h => ?_) (fun _ _ h => h)
    · rcases List.mem_append.mp h with h | h
      · exact ⟨(wa _ _ _ h).2, h⟩
      · exact (disj p hp (wb _ _ _ h).1).elim
    · rcases List.mem_append.mp h with h | h
      · exact h
      · exact (disj p hp (lb _ _ h)).elim
  have downB : ∀ {s v}, Path (Gl.edges σ (Gl.altOf (glushkov a) (glushkov b))) s v →
      ∀ q, s = some q → q ∈ b.positions → Path (Gl.edges σ (glushkov b)) (some q) v := by
    refine Path.restrict (E := Gl.edges σ (Gl.altOf (glushkov a) (glushkov b))) (E' := Gl.edges σ (glushkov b)) (· ∈ b.positions) (fun p q t hp h => ?_) (fun p t hp h => ?_) (fun _ _ h => h)
    · rcases List.mem_append.mp h with h | h
      · exact (disj p (wa _ _ _ h).1 hp).elim
      · exact ⟨(wb _ _ _ h).2, h⟩
    · rcases List.mem_append.mp h with h | h
      · exact (disj p (la _ _ h) hp).elim
      · exact h
  cases h with
  | fin hf =>
    rcases List.mem_append.mp (mem_dedup.mp hf) with h | h
    · exact .inl (.fin h)
    · exact .inr (.fin h)
  | step ho hk hv =>
    rcases List.mem_append.mp ho with h | h
    · exact .inl (.step h hk (downA hv _ rfl (fa _ _ h)))
    · exact .inr (.step h hk (downB hv _ rfl (fb _ _ h)))

/-! ### Options -/

theorem opt_iff {A : Gl} {u : List Ev} :
    Path (Gl.edges σ (Gl.optOf A)) none u ↔ u = [] ∨ Path (Gl.edges σ A) none u := by
  -- The two automata agree on every position.
  have same : ∀ {B B' : Gl}, B.first = B'.first → B.last = B'.last → B.follow = B'.follow →
      ∀ {s v}, Path (Gl.edges σ B) s v → ∀ q, s = some q → Path (Gl.edges σ B') (some q) v := by
    intro B B' _ hl hw s v h q hs
    exact Path.lift (E := Gl.edges σ B) (E' := Gl.edges σ B') (fun p q t h => by simp_all [Gl.edges])
      (fun p t h => by simp_all [Gl.edges]) (fun _ _ h => h) h q hs
  constructor
  · intro h
    cases h with
    | fin hf =>
      rcases List.mem_cons.mp (mem_dedup.mp hf) with rfl | h
      · exact .inl rfl
      · exact .inr (.fin h)
    | step ho hk hv => exact .inr (.step ho hk (same (B := Gl.optOf A) (B' := A) rfl rfl rfl hv _ rfl))
  · rintro (rfl | h)
    · exact .fin (t := []) (mem_dedup.mpr (List.mem_cons_self ..))
    · cases h with
      | fin hf => exact .fin (mem_dedup.mpr (List.mem_cons_of_mem _ hf))
      | step ho hk hv => exact .step ho hk (same (B := A) (B' := Gl.optOf A) rfl rfl rfl hv _ rfl)

/-! ### Repetitions -/

theorem star_fwd {a : Core} (ha : a.Untagged) {v : List Ev}
    (hv : Path (Gl.edges σ (Gl.starOf (glushkov a))) none v) :
    ∀ {s u}, Path (Gl.edges σ (glushkov a)) s u → Path (Gl.edges σ (Gl.starOf (glushkov a))) s (u ++ v) := by
  intro s u h
  induction h with
  | @fin s t hf =>
    cases s with
    | none =>
      rw [glushkov_empty_untagged a ha t hf]; exact hv
    | some p =>
      cases hv with
      | fin hf' =>
        simp only [Gl.edges, Gl.starOf, List.mem_singleton] at hf'
        subst hf'
        rw [tagEvs_nil, List.append_nil]
        exact .fin (show (Gl.edges σ (Gl.starOf (glushkov a))).fin (some p) t from hf)
      | @step _ q t' c w ho hk hw =>
        rw [← List.append_assoc, ← tagEvs_append]
        exact .step (by simp only [Gl.edges, Gl.starOf, List.mem_append, mem_cross]; exact .inr ⟨t, t', hf, ho, rfl⟩) hk hw
  | @step s q t c w ho hk _ ih =>
    rw [List.append_assoc, List.cons_append]
    refine .step ?_ hk ih
    cases s with
    | none => exact ho
    | some p => exact List.mem_append_left _ ho

theorem star_bwd {a : Core} (ih : ∀ u, Path (Gl.edges σ (glushkov a)) none u → Reads a u) {u : List Ev}
    (h : Path (Gl.edges σ (Gl.starOf (glushkov a))) none u) : Reads (.star a) u := by
  have split : ∀ {s v}, Path (Gl.edges σ (Gl.starOf (glushkov a))) s v → ∀ p, s = some p →
      ∃ v₁ v₂, v = v₁ ++ v₂ ∧ Path (Gl.edges σ (glushkov a)) (some p) v₁ ∧ Reads (.star a) v₂ := by
    intro s v h
    induction h with
    | @fin s t hf =>
      rintro p rfl
      exact ⟨tagEvs t, [], by simp, .fin hf, .stop⟩
    | @step s q t c v ho hk hv ih' =>
      rintro p rfl
      obtain ⟨v₁, v₂, rfl, h₁, h₂⟩ := ih' q rfl
      simp only [Gl.edges, Gl.starOf, List.mem_append, mem_cross] at ho
      rcases ho with h | ⟨t1, t2, h1, h2, rfl⟩
      · exact ⟨tagEvs t ++ .chr q c :: v₁, v₂, by simp, .step h hk h₁, h₂⟩
      · refine ⟨tagEvs t1, (tagEvs t2 ++ .chr q c :: v₁) ++ v₂, by simp, .fin h1, .more ?_ h₂⟩
        exact ih _ (.step h2 hk h₁)
  cases h with
  | fin hf =>
    simp only [Gl.edges, Gl.starOf, List.mem_singleton] at hf
    subst hf; exact .stop
  | @step _ q t c v ho hk hv =>
    obtain ⟨v₁, v₂, rfl, h₁, h₂⟩ := split hv q rfl
    have := Reads.more (ih _ (.step ho hk h₁)) h₂
    simpa using this

/-! ### Tags -/

theorem tag_fwd {k : Nat} {A : Gl} :
    ∀ {s u}, Path (Gl.edges σ A) s u → ∀ p, s = some p →
      Path (Gl.edges σ (Gl.tagOf k A)) (some p) (u ++ [.tg (2 * k + 1)]) := by
  intro s u h
  induction h with
  | @fin s t hf =>
    rintro p rfl
    have : tagEvs t ++ [Ev.tg (2 * k + 1)] = tagEvs (t ++ [2 * k + 1]) := by simp
    rw [this]; exact .fin (tag_last.mpr ⟨t, hf, rfl⟩)
  | step ho hk _ ih =>
    rintro p rfl
    rw [List.append_assoc, List.cons_append]
    exact .step ho hk (ih _ rfl)

theorem tag_bwd {k : Nat} {A : Gl} :
    ∀ {s u}, Path (Gl.edges σ (Gl.tagOf k A)) s u → ∀ p, s = some p →
      ∃ v, u = v ++ [.tg (2 * k + 1)] ∧ Path (Gl.edges σ A) (some p) v := by
  intro s u h
  induction h with
  | @fin s t hf =>
    rintro p rfl
    obtain ⟨t1, h1, rfl⟩ := tag_last.mp hf
    exact ⟨tagEvs t1, by simp, .fin h1⟩
  | @step s q t c v ho hk _ ih =>
    rintro p rfl
    obtain ⟨v', rfl, hv'⟩ := ih q rfl
    exact ⟨tagEvs t ++ .chr q c :: v', by simp, .step ho hk hv'⟩

theorem tag_iff {k : Nat} {A : Gl} {u : List Ev} :
    Path (Gl.edges σ (Gl.tagOf k A)) none u ↔
      ∃ v, u = .tg (2 * k) :: v ++ [.tg (2 * k + 1)] ∧ Path (Gl.edges σ A) none v := by
  constructor
  · intro h
    cases h with
    | @fin _ t hf =>
      obtain ⟨t1, h1, rfl⟩ := tag_empty.mp hf
      exact ⟨tagEvs t1, by simp, .fin h1⟩
    | @step _ q t c v ho hk hv =>
      obtain ⟨t1, h1, rfl⟩ := tag_first.mp ho
      obtain ⟨v', rfl, hv'⟩ := tag_bwd hv q rfl
      exact ⟨tagEvs t1 ++ .chr q c :: v', by simp, .step h1 hk hv'⟩
  · rintro ⟨v, rfl, h⟩
    cases h with
    | @fin _ t hf =>
      have : Ev.tg (2 * k) :: tagEvs t ++ [Ev.tg (2 * k + 1)] = tagEvs (2 * k :: t ++ [2 * k + 1]) := by simp
      rw [this]; exact .fin (tag_empty.mpr ⟨t, hf, rfl⟩)
    | @step _ q t c w ho hk hw =>
      have : Ev.tg (2 * k) :: (tagEvs t ++ Ev.chr q c :: w) ++ [Ev.tg (2 * k + 1)] =
          tagEvs (2 * k :: t) ++ Ev.chr q c :: (w ++ [Ev.tg (2 * k + 1)]) := by simp
      rw [this]; exact .step (tag_first.mpr ⟨t, ho, rfl⟩) hk (tag_fwd hw q rfl)

end

/-! ## The theorem -/

/--
**Glushkov's construction is correct.** For a pattern whose positions are
numbered once, where each position `i` reads `σ i`, and with no tag inside
a repetition: the event lists it reads are exactly the paths of its
position automaton, tags included.

For a rule author: the automaton built at load is the pattern, not an
approximation of it. Every way the pattern reads a text is one path, and
every path is a way to read a text.
-/
theorem reads_iff_path {σ : Nat → CharSet} :
    ∀ (e : Core), e.positions.Nodup → e.SetsAt σ → e.StarsUntagged →
      ∀ u, Reads e u ↔ Path (Gl.edges σ (glushkov e)) none u
  | .eps, _, _, _, u => by
    rw [eps_iff]
    exact ⟨fun h => by cases h; rfl, fun h => h ▸ .eps⟩
  | .sym i s, _, hs, _, u => by
    rw [sym_iff]
    simp only [Core.SetsAt] at hs; subst hs
    constructor
    · intro h; cases h with | sym hc => exact ⟨_, hc, rfl⟩
    · rintro ⟨c, hc, rfl⟩; exact .sym hc
  | .seq a b, hnd, ⟨hsa, hsb⟩, ⟨hta, htb⟩, u => by
    have ndA := (List.nodup_append.mp hnd).1
    have ndB := (List.nodup_append.mp hnd).2.1
    have iha := reads_iff_path a ndA hsa hta
    have ihb := reads_iff_path b ndB hsb htb
    rw [glushkov_seq]
    constructor
    · intro h; cases h with
      | seq h1 h2 => exact seq_fwd ((ihb _).mp h2) ((iha _).mp h1)
    · intro h
      obtain ⟨u₁, u₂, rfl, h₁, h₂⟩ := seq_bwd hnd h
      exact .seq ((iha _).mpr h₁) ((ihb _).mpr h₂)
  | .alt a b, hnd, ⟨hsa, hsb⟩, ⟨hta, htb⟩, u => by
    have iha := reads_iff_path a (List.nodup_append.mp hnd).1 hsa hta
    have ihb := reads_iff_path b (List.nodup_append.mp hnd).2.1 hsb htb
    rw [glushkov_alt]
    constructor
    · intro h; cases h with
      | altL h => exact alt_fwd true (by simpa using (iha _).mp h)
      | altR h => exact alt_fwd false (by simpa using (ihb _).mp h)
    · intro h
      rcases alt_bwd hnd h with h | h
      · exact .altL ((iha _).mpr h)
      · exact .altR ((ihb _).mpr h)
  | .opt a, hnd, hs, ht, u => by
    have iha := reads_iff_path a hnd hs ht
    rw [glushkov_opt, opt_iff]
    constructor
    · intro h; cases h with
      | none => exact .inl rfl
      | some h => exact .inr ((iha _).mp h)
    · rintro (rfl | h)
      · exact .none
      · exact .some ((iha _).mpr h)
  | .star a, hnd, hs, ht, u => by
    have iha := reads_iff_path a hnd hs (untagged_starsUntagged ht)
    rw [glushkov_star]
    constructor
    · intro h
      -- Induction on the iterations.
      generalize he : Core.star a = e at h
      induction h with
      | stop => exact .fin (t := []) (by simp [Gl.edges, Gl.starOf])
      | more h1 _ _ ih2 =>
        cases he
        exact star_fwd ht (ih2 rfl) ((iha _).mp h1)
      | _ => cases he
    · exact star_bwd (fun u h => (iha u).mpr h)
  | .tag k a, hnd, hs, ht, u => by
    have iha := reads_iff_path a hnd hs ht
    rw [glushkov_tag, tag_iff]
    constructor
    · intro h; cases h with
      | tag h => exact ⟨_, rfl, (iha _).mp h⟩
    · rintro ⟨v, rfl, h⟩; exact .tag ((iha _).mpr h)
where
  untagged_starsUntagged : ∀ {e : Core}, e.Untagged → e.StarsUntagged
    | .eps, _ | .sym _ _, _ => trivial
    | .seq a b, ⟨ha, hb⟩ | .alt a b, ⟨ha, hb⟩ =>
      ⟨untagged_starsUntagged (e := a) ha, untagged_starsUntagged (e := b) hb⟩
    | .opt a, h => untagged_starsUntagged (e := a) h
    | .star _, h => h
    | .tag _ _, h => h.elim

end Haus.RuleLang
