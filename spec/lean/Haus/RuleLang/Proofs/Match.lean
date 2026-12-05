import Haus.RuleLang.Proofs.Auto

/-!
# The matcher: acceptance and captures

`Auto.run` reads the text once and keeps, per live position, the capture
vector of one path that reaches it (`Auto.step`). The theorem `run_ne_none_iff`: `run` finds a match exactly
when the pattern accepts the text.

It rests on two facts about each step, `LiveOk`: every live entry is the
end of a genuine path prefix with its capture vector, and every path
prefix over the text read so far ends at a live position. The first also
says what `run` returns: the tag offsets of one path over the text
(`run_sound`), which `Haus.RuleLang.Proofs.Captures` builds on.
-/

namespace Haus.RuleLang
open Haus

/-! ## Texts and tag offsets of event lists -/

@[simp] theorem Ev.text_nil : Ev.text [] = [] := rfl
@[simp] theorem Ev.text_chr (i : Nat) (c : Char) (u : List Ev) : Ev.text (.chr i c :: u) = c :: Ev.text u := rfl
@[simp] theorem Ev.text_tg (t : Nat) (u : List Ev) : Ev.text (.tg t :: u) = Ev.text u := rfl

@[simp] theorem Ev.text_append : ∀ (u v : List Ev), Ev.text (u ++ v) = Ev.text u ++ Ev.text v
  | [], _ => rfl
  | .chr _ c :: u, v => by simp [Ev.text_append u v]
  | .tg _ :: u, v => by simp [Ev.text_append u v]

@[simp] theorem Ev.text_tagEvs (t : List Nat) : Ev.text (tagEvs t) = [] := by
  induction t with
  | nil => rfl
  | cons _ _ ih => simpa using ih

/-- The capture vector after the events `u`, starting at offset `i`: each tag set to the offset it is crossed at. -/
def capsAfter : Caps → Nat → List Ev → Caps
  | cs, _, [] => cs
  | cs, i, .chr _ _ :: u => capsAfter cs (i + 1) u
  | cs, i, .tg t :: u => capsAfter (cs.set! t (some i)) i u

theorem capsAfter_append : ∀ (cs : Caps) (i : Nat) (u v : List Ev),
    capsAfter cs i (u ++ v) = capsAfter (capsAfter cs i u) (i + (Ev.text u).length) v
  | _, _, [], _ => rfl
  | cs, i, .chr _ _ :: u, v => by
    simp only [List.cons_append, capsAfter, Ev.text_chr, List.length_cons]
    rw [capsAfter_append]; congr 1; omega
  | cs, i, .tg _ :: u, v => by
    simp only [List.cons_append, capsAfter, Ev.text_tg]
    rw [capsAfter_append]

theorem setTags_eq (cs : Caps) (t : List Nat) (i : Nat) : setTags cs t i = capsAfter cs i (tagEvs t) := by
  induction t generalizing cs with
  | nil => rfl
  | cons k t ih => exact ih _

/-! ## Path prefixes -/

/-- `Pre E s ρ`: `ρ` is a path from the start whose last event is the character read at `s` (or empty, at the start). -/
inductive Pre (E : Edges) : Option Nat → List Ev → Prop
  | start : Pre E none []
  | step {s : Option Nat} {q : Nat} {t : List Nat} {c : Char} {ρ : List Ev} :
      Pre E s ρ → E.out s q t → E.ok q c → Pre E (some q) (ρ ++ tagEvs t ++ [.chr q c])

theorem Pre.path {E : Edges} {s : Option Nat} {ρ : List Ev} (h : Pre E s ρ) :
    ∀ {v}, Path E s v → Path E none (ρ ++ v) := by
  induction h with
  | start => intro v hv; exact hv
  | step _ ho hk ih =>
    intro v hv
    have := ih (Path.step ho hk hv)
    simpa using this

theorem Pre.text_none {E : Edges} {s : Option Nat} {ρ : List Ev} (h : Pre E s ρ) (hs : Ev.text ρ = []) : s = none := by
  cases h with
  | start => rfl
  | step => simp at hs

/-! ## One step -/

/-- The invariant of matching after reading `pre`: the live entries are exactly the ends of path prefixes over `pre`, each with its capture vector. -/
def LiveOk (A : Auto) (init : Caps) (pre : List Char) (live : List (Option Nat × Caps)) : Prop :=
  (∀ s cs, (s, cs) ∈ live → ∃ ρ, Pre A.edges s ρ ∧ Ev.text ρ = pre ∧ cs = capsAfter init 0 ρ) ∧
  (∀ s ρ, Pre A.edges s ρ → Ev.text ρ = pre → ∃ cs, (s, cs) ∈ live)

theorem foldl_preserve {α β : Type} (P : α → Prop) (f : α → β → α) :
    ∀ (l : List β) (a : α), P a → (∀ a x, x ∈ l → P a → P (f a x)) → P (l.foldl f a)
  | [], _, h, _ => h
  | x :: l, a, h, hf => foldl_preserve P f l _ (hf a x (List.mem_cons_self ..) h)
      (fun a y hy => hf a y (List.mem_cons_of_mem _ hy))

theorem foldl_reaches {α β : Type} (Q : α → Prop) (f : α → β → α) (x : β)
    (hmono : ∀ a y, Q a → Q (f a y)) (hx : ∀ a, Q (f a x)) :
    ∀ (l : List β) (a : α), x ∈ l → Q (l.foldl f a)
  | [], _, h => absurd h List.not_mem_nil
  | y :: l, a, h => by
    simp only [List.foldl_cons]
    rcases List.mem_cons.mp h with rfl | h
    · exact foldl_preserve Q f l _ (hx a) (fun a z _ h => hmono a z h)
    · exact foldl_reaches Q f x hmono hx l _ h

theorem step_ok (A : Auto) (init : Caps) (pre : List Char) (c : Char) (live : List (Option Nat × Caps))
    (h : LiveOk A init pre live) : LiveOk A init (pre ++ [c]) (A.step c pre.length live) := by
  obtain ⟨hsound, hcomplete⟩ := h
  let Good : Option Nat × Caps → Prop := fun x =>
    ∃ p cs, (p, cs) ∈ live ∧ ∃ q t, (q, t) ∈ A.out p ∧ (A.sets.getD q []).mem c = true ∧
      x = (some q, setTags cs t pre.length)
  -- Every entry the step makes is good.
  have good : ∀ x ∈ A.step c pre.length live, Good x := by
    simp only [Auto.step, List.mem_reverse]
    refine foldl_preserve (fun acc => ∀ x ∈ acc, Good x) _ live [] (by simp) ?_
    rintro acc ⟨p, cs⟩ hpc hacc
    refine foldl_preserve (fun acc => ∀ x ∈ acc, Good x) _ (A.out p) acc hacc ?_
    rintro acc ⟨q, t⟩ hqt hacc x hx
    split at hx
    · next hok =>
      rcases List.mem_cons.mp hx with rfl | hx
      · simp only [Bool.and_eq_true] at hok
        exact ⟨p, cs, hpc, q, t, hqt, hok.1, rfl⟩
      · exact hacc x hx
    · exact hacc x hx
  -- Every position an edge of a live entry reaches is live after the step.
  have reach : ∀ p cs q t, (p, cs) ∈ live → (q, t) ∈ A.out p → (A.sets.getD q []).mem c = true →
      ∃ cs', (some q, cs') ∈ A.step c pre.length live := by
    intro p cs q t hpc hqt hok
    simp only [Auto.step, List.mem_reverse]
    let Q : List (Option Nat × Caps) → Prop := fun acc => ∃ cs', (some q, cs') ∈ acc
    have inner_mono : ∀ (p : Option Nat) (cs : Caps) acc (y : Nat × List Nat),
        Q acc → Q ((fun acc (q, t) =>
          if (A.sets.getD q []).mem c && !acc.any (·.1 == some q) then (some q, setTags cs t pre.length) :: acc
          else acc) acc y) := by
      rintro p cs acc ⟨q', t'⟩ ⟨cs', h⟩
      simp only
      split
      · exact ⟨cs', List.mem_cons_of_mem _ h⟩
      · exact ⟨cs', h⟩
    refine foldl_reaches Q _ (p, cs) ?_ ?_ live [] hpc
    · rintro acc ⟨p', cs'⟩ hq
      exact foldl_preserve Q _ (A.out p') acc hq (fun acc y _ h => inner_mono p' cs' acc y h)
    · intro acc
      refine foldl_reaches Q _ (q, t) (fun acc y h => inner_mono p cs acc y h) ?_ (A.out p) acc hqt
      intro acc
      simp only
      split
      · exact ⟨_, List.mem_cons_self ..⟩
      · next hno =>
        simp only [hok, Bool.true_and, Bool.not_eq_true', Bool.not_eq_false, List.any_eq_true,
          beq_iff_eq] at hno
        obtain ⟨⟨s', cs'⟩, hm, rfl⟩ := hno
        exact ⟨cs', hm⟩
  refine ⟨fun s cs hm => ?_, fun s ρ hρ ht => ?_⟩
  · obtain ⟨p, cs₀, hpc, q, t, hqt, hok, he⟩ := good _ hm
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl⟩ := he
    obtain ⟨ρ, hρ, ht, rfl⟩ := hsound p cs₀ hpc
    refine ⟨ρ ++ tagEvs t ++ [.chr q c], .step hρ hqt hok, by simp [ht], ?_⟩
    rw [capsAfter_append, capsAfter_append, ht, setTags_eq]
    simp [capsAfter]
  · cases hρ with
    | start => simp at ht
    | @step s₀ q t c' ρ₀ hρ₀ hqt hok =>
      simp only [Ev.text_append, Ev.text_tagEvs, List.append_nil, Ev.text_chr, Ev.text_nil] at ht
      obtain ⟨ht₀, hc⟩ := List.append_inj' ht rfl
      simp only [List.cons.injEq, and_true] at hc
      subst hc
      obtain ⟨cs₀, hm⟩ := hcomplete s₀ ρ₀ hρ₀ ht₀
      exact reach s₀ cs₀ q t hm hqt hok

/-! ## The whole text -/

theorem go_sound (A : Auto) (init : Caps) :
    ∀ (w pre : List Char) (live : List (Option Nat × Caps)) (cs : Caps), LiveOk A init pre live →
      A.go w pre.length live = some cs →
      ∃ u, Path A.edges none u ∧ Ev.text u = pre ++ w ∧ cs = capsAfter init 0 u
  | [], pre, live, cs, h, hgo => by
    simp only [Auto.go] at hgo
    obtain ⟨⟨s, cs₀⟩, hm, hf⟩ := List.exists_of_findSome?_eq_some hgo
    simp only [Option.map_eq_some_iff] at hf
    obtain ⟨t, ht, rfl⟩ := hf
    obtain ⟨ys, hys⟩ := List.head?_eq_some_iff.mp ht
    obtain ⟨ρ, hρ, htext, rfl⟩ := h.1 s cs₀ hm
    refine ⟨ρ ++ tagEvs t, hρ.path (.fin (by show t ∈ A.finals s; rw [hys]; exact List.mem_cons_self ..)),
      by simp [htext], ?_⟩
    rw [capsAfter_append, setTags_eq, htext, Nat.zero_add]
  | c :: w, pre, live, cs, h, hgo => by
    simp only [Auto.go] at hgo
    split at hgo
    · simp at hgo
    · next next _ =>
      have h' := step_ok A init pre c live h
      have hl : pre.length + 1 = (pre ++ [c]).length := by simp
      rw [hl] at hgo
      obtain ⟨u, hu, ht, hc⟩ := go_sound A init w (pre ++ [c]) _ cs h' hgo
      exact ⟨u, hu, by simp [ht], hc⟩

theorem go_complete (A : Auto) (init : Caps) :
    ∀ (w pre : List Char) (live : List (Option Nat × Caps)), LiveOk A init pre live →
      (∃ s ρ v, Pre A.edges s ρ ∧ Ev.text ρ = pre ∧ Path A.edges s v ∧ Ev.text v = w) →
      A.go w pre.length live ≠ none
  | [], pre, live, h, ⟨s, ρ, v, hρ, ht, hv, hw⟩ => by
    obtain ⟨cs, hm⟩ := h.2 s ρ hρ ht
    cases hv with
    | @fin _ t hf =>
      simp only [Auto.go, ne_eq, List.findSome?_eq_none_iff]
      intro hnone
      have := hnone (s, cs) hm
      cases hfin : A.finals s with
      | nil => have hf' : t ∈ A.finals s := hf; rw [hfin] at hf'; exact absurd hf' List.not_mem_nil
      | cons t' ts => simp [hfin] at this
    | step => simp at hw
  | c :: w, pre, live, h, ⟨s, ρ, v, hρ, ht, hv, hw⟩ => by
    cases hv with
    | fin => simp at hw
    | @step _ q t c' v' ho hk hv' =>
      simp only [Ev.text_append, Ev.text_tagEvs, Ev.text_chr, List.nil_append, List.cons.injEq] at hw
      obtain ⟨rfl, hw⟩ := hw
      have h' := step_ok A init pre c' live h
      have hq : Pre A.edges (some q) (ρ ++ tagEvs t ++ [.chr q c']) := .step hρ ho hk
      obtain ⟨cs, hm⟩ := h'.2 (some q) _ hq (by simp [ht])
      simp only [Auto.go]
      split
      · next hnil => rw [hnil] at hm; exact absurd hm List.not_mem_nil
      · have hl : pre.length + 1 = (pre ++ [c']).length := by simp
        rw [hl]
        exact go_complete A init w (pre ++ [c']) _ h' ⟨some q, _, v', hq, by simp [ht], hv', hw⟩

theorem liveOk_start (A : Auto) (init : Caps) : LiveOk A init [] [(none, init)] := by
  refine ⟨fun s cs hm => ?_, fun s ρ hρ ht => ?_⟩
  · simp only [List.mem_singleton, Prod.mk.injEq] at hm
    obtain ⟨rfl, rfl⟩ := hm
    exact ⟨[], .start, rfl, rfl⟩
  · rw [hρ.text_none ht]; exact ⟨init, List.mem_singleton_self _⟩

/-- `run` only reports a genuine path over the text, with the tag offsets of that path. -/
theorem run_sound (A : Auto) (tags : Nat) (w : List Char) (cs : Caps) (h : A.run tags w = some cs) :
    ∃ u, Path A.edges none u ∧ Ev.text u = w ∧ cs = capsAfter (Array.replicate (2 * tags) none) 0 u := by
  have := go_sound A _ w [] _ cs (liveOk_start A _) h
  simpa using this

/-- `run` finds every text some path reads. -/
theorem run_complete (A : Auto) (tags : Nat) (w : List Char) (h : ∃ u, Path A.edges none u ∧ Ev.text u = w) :
    A.run tags w ≠ none := by
  obtain ⟨u, hu, rfl⟩ := h
  exact go_complete A _ _ [] _ (liveOk_start A _) ⟨none, [], u, .start, rfl, hu, rfl⟩

/-! ## The theorems -/

/--
**The matcher is sound and complete for acceptance.** For a pattern with no
tag inside a repetition (as loading builds every pattern), `run` finds a
match for `w` exactly when the pattern accepts `w`, whatever the number of
tags it is given.

For a rule author: `s is p` holds exactly for the texts `p` describes;
matching in one pass loses nothing and adds nothing.
-/
theorem run_ne_none_iff (e : Core) (hst : e.StarsUntagged) (tags : Nat) (w : List Char) :
    e.auto.run tags w ≠ none ↔ Accepts e w := by
  rw [← accepts_numbered]
  constructor
  · intro h
    obtain ⟨cs, hcs⟩ := Option.ne_none_iff_exists'.mp h
    obtain ⟨u, hu, ht, _⟩ := run_sound _ tags w cs hcs
    exact ⟨u, (reads_iff_auto e hst u).mpr hu, ht⟩
  · rintro ⟨u, hu, ht⟩
    exact run_complete _ tags w ⟨u, (reads_iff_auto e hst u).mp hu, ht⟩

end Haus.RuleLang
