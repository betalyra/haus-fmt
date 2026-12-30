import Haus.Stream.Cost
import Haus.Stream.Limited

/-!
# Streams in bounded memory (spec §7 "Memory", rule `limits.memory.stream-reader`)

Spec §7: a stream reader holds at most the value limit, one chunk and its
scanner's state, whatever the length of the stream, and never the values it
has returned. This file proves it for the buffer of `Haus.Stream.Cost`
(`Buf`), with the value limit of `Haus.Stream.Limited`.

**The limited reader.** `Buf.pushL` is `Buf.push` that stops as soon as the
current value's text, counted as §7 counts it (`valueChars`: the first
value's without a byte order mark), is over the limit (`Buf.over`). It looks
after each chunk; the bindings look before each character, which holds less.
The values found (`Buf.pieces`) are handed to the caller as they are found:
the reader holds `Buf.bytes`, its scanner's state (`St`: a mode and a bracket
depth) and counters.

**What is proven.**

* `readL_memory`: after any chunks, the buffer holds at most
  `maxValueLength + 3 + c` characters, `c` the longest chunk: whatever the
  stream's length. Between chunks, a reader that goes on holds at most
  `maxValueLength + 3`: the current value's text (a byte order mark and
  `maxValueLength` characters) and two characters the scanner looks ahead
  at; so the buffer it scans while a chunk arrives holds at most
  `maxValueLength + 3` and the chunk.
* `readL_correct`: the limited reader stops only where the spec's answer
  (`readWith`, `Haus.Stream.Limited`) no longer depends on what it hasn't
  kept. It is `Buf.push` on a first part `cs₁` of the chunks; if it stopped,
  then for any text after it, `readWith` gives the values of the pieces
  already handed out, then their first error or `value-too-long` at the
  start of the current value (`stopWith`): its place counts from the current
  value's first character, over a text `u` that is a prefix of what came
  after the scanned part. If it never stopped, it is the reader of
  `Haus.Stream.Cost` (so `splitB_view`, `readWith`).

So the rules of §6 and §7 (the value limit counted from the comma, with the
first value's byte order mark left out; the text after the last comma
counted too; strict mode; `value-too-long` at the start of the value) can be
met in bounded memory. A change to `readWith` that needs more breaks
`stop_sound`: not counting the text after the last comma when it holds no
value (the reader would have to wait for the end of the stream to know),
checking strict mode before the value limit, or placing `value-too-long`
anywhere but at the start of the value (the reader would need all of it).
-/

namespace Haus.Stream
open Haus Parser

/-! ## Lists -/

theorem length_le_dropBom (t : Text) : t.length ≤ (dropBom t).length + 1 := by
  unfold dropBom; split <;> simp

theorem length_le_valueChars (first : Bool) (t : Text) : t.length ≤ valueChars first t + 1 := by
  cases first
  · simp [valueChars]
  · simpa [valueChars] using length_le_dropBom t

theorem valueChars_append (first : Bool) {q : Text} (hq : q ≠ []) (x : Text) :
    valueChars first (q ++ x) = valueChars first q + x.length := by
  obtain ⟨a, q', rfl⟩ := List.exists_cons_of_ne_nil hq
  cases first
  · simp [valueChars]; omega
  · by_cases ha : a = '﻿'
    · subst ha; simp [valueChars, dropBom]
    · simp [valueChars, dropBom, ha]; omega

theorem valueChars_nil (first : Bool) : valueChars first [] = 0 := by
  cases first <;> rfl

theorem valueChars_prefix (first : Bool) {a b : Text} (h : a <+: b) : valueChars first a ≤ valueChars first b := by
  obtain ⟨t, rfl⟩ := h
  by_cases ha : a = []
  · subst ha; rw [valueChars_nil]; exact Nat.zero_le _
  · rw [valueChars_append first ha]; exact Nat.le_add_right _ _

theorem glue_length (ps : List Text) (r : Text) : (glue ps r).length = (ps.map (·.length + 1)).sum + r.length := by
  induction ps with
  | nil => simp [glue]
  | cons p ps ih => simp only [glue, List.length_append, List.length_cons, ih, List.map_cons, List.sum_cons]; omega

theorem after_glue (ps : List Text) (res : Res) : after ps res = (glue ps (restOf res)).length := by
  rw [glue_length]; rfl

/-! ## Scanning: the current value's text is kept -/

/-- The current value's text is the start of the next piece, or of the text after the last comma. -/
theorem scan_prefix {f : Bool} {s : St} {c t : Text} :
    ∀ {ps res}, scan f s c t = (ps, res) → (∃ q qs, ps = q :: qs ∧ c <+: q) ∨ (ps = [] ∧ c <+: restOf res) := by
  fun_induction scan f s c t with
  | case1 s c => intro ps res h; simp at h; obtain ⟨rfl, rfl⟩ := h; exact .inr ⟨rfl, by simp [restOf]⟩
  | case2 s c x r _ =>
    intro ps res h; simp at h; obtain ⟨rfl, rfl⟩ := h; exact .inr ⟨rfl, List.prefix_append _ _⟩
  | case3 s c x r k s'' _ ih =>
    intro ps res h
    rcases ih h with ⟨q, qs, rfl, hq⟩ | ⟨rfl, hr⟩
    · exact .inl ⟨q, qs, rfl, (List.prefix_append _ _).trans hq⟩
    · exact .inr ⟨rfl, (List.prefix_append _ _).trans hr⟩
  | case4 s c x r _ _ =>
    intro ps res h; simp only [Prod.mk.injEq] at h; obtain ⟨rfl, -⟩ := h
    exact .inl ⟨c, _, rfl, List.prefix_refl _⟩
  | case5 s c x r _ =>
    intro ps res h; simp at h; obtain ⟨rfl, rfl⟩ := h; exact .inr ⟨rfl, List.prefix_append _ _⟩

/-- What scanning found, joined by commas, is the start of the text scanned (all of it, unless it stopped at an unbalanced bracket). -/
theorem scan_glue_prefix {f : Bool} {s : St} {c t : Text} :
    ∀ {ps res}, scan f s c t = (ps, res) → glue ps (restOf res) <+: c ++ t := by
  fun_induction scan f s c t with
  | case1 s c => intro ps res h; simp at h; obtain ⟨rfl, rfl⟩ := h; simp [glue, restOf]
  | case2 s c x r _ => intro ps res h; simp at h; obtain ⟨rfl, rfl⟩ := h; simp [glue, restOf]
  | case3 s c x r k s'' _ ih =>
    intro ps res h
    have := ih h
    simpa using this
  | case4 s c x r hcut ih =>
    intro ps res h
    obtain ⟨rfl, -⟩ := step_cut hcut
    simp only [Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    have := ih (Prod.ext rfl rfl)
    simp only [List.nil_append] at this
    simp only [glue]
    exact (List.prefix_append_right_inj c).2 (List.cons_prefix_cons.2 ⟨rfl, this⟩)
  | case5 s c x r _ => intro ps res h; simp at h; obtain ⟨rfl, rfl⟩ := h; simp [glue, restOf]

/-- The rest of the stream after a reader that is waiting: scanned to its end. -/
theorem finish_push_ok (rd : Reader) (e : Text) {s : St} {cur buf : Text} (h : rd.res = .ok s cur buf) :
    (rd.push e).finish = ⟨rd.pieces ++ (scan true s cur (buf ++ e)).1, (scan true s cur (buf ++ e)).2⟩ := by
  have ha := scan_append s cur (buf ++ e) true []
  simp only [List.append_nil] at ha
  rw [Reader.finish, push_push, List.append_nil, ha]
  have hp : rd.push e = ⟨rd.pieces ++ (scan false s cur (buf ++ e)).1, (scan false s cur (buf ++ e)).2⟩ := by
    simp [Reader.push, h]
  rw [hp]
  generalize scan false s cur (buf ++ e) = x
  obtain ⟨ps, res⟩ := x
  cases res <;> simp [Reader.close, resume]

/-! ## A stream of a later version -/

/--
**The version directive** (§6, §10): a stream that starts with `#haus`, after
a byte order mark or none, gives no value and the error `version-directive`,
at the `#` of its first item `p`, whatever follows, for every limit of at
least 4 characters.
-/
theorem readWith_directive (o : Options) (L : Limits) (cs : List Text) (h : startsLater o cs.flatten = true) :
    ∃ p, "#haus".toList <+: p ∧ readWith o L cs = ([], some (directiveError p)) := by
  unfold readWith
  rw [h]
  simp only [↓reduceIte]
  unfold startsLater at h
  simp only [Bool.and_eq_true] at h
  have h := List.isPrefixOf_iff_prefix.mp h.2
  -- The first item, up to its comma, starts as the stream does.
  obtain ⟨q, hq, hs⟩ : ∃ q, "#haus".toList <+: dropBom q ∧ ∀ {ps res}, scan true St₀ [] cs.flatten = (ps, res) →
      (∃ x xs, ps = x :: xs ∧ q <+: x) ∨ (ps = [] ∧ q <+: restOf res) := by
    generalize cs.flatten = t at h ⊢
    have go : ∀ (c r : Text), scan true St₀ c ("#haus".toList ++ r) = scan true St₀ (c ++ "#haus".toList) r := by
      intro c r
      show scan true St₀ c ('#' :: 'h' :: 'a' :: 'u' :: 's' :: r) = _
      rw [scan]; simp only [step]; simp
      rw [scan]; simp only [step]; simp
      rw [scan]; simp only [step]; simp
      rw [scan]; simp only [step]; simp
      rw [scan]; simp only [step]; simp
    unfold dropBom at h
    split at h
    · next t =>
      obtain ⟨r, rfl⟩ := h
      refine ⟨'\uFEFF' :: "#haus".toList, List.prefix_refl _, fun hx => scan_prefix (f := true) (s := St₀) (c := '\uFEFF' :: "#haus".toList) (t := r) ?_⟩
      rw [← hx, ← List.nil_append ('\uFEFF' :: "#haus".toList), ← List.singleton_append, ← List.append_assoc, ← go]
      conv => rhs; rw [scan]
      simp [step]
    · obtain ⟨r, rfl⟩ := h
      exact ⟨"#haus".toList, List.prefix_refl _, fun hx => scan_prefix (f := true) (s := St₀) (c := "#haus".toList) (t := r) (by rw [← hx, go, List.nil_append])⟩
  have item : ∀ x, q <+: x → ∃ p, "#haus".toList <+: p ∧ parsePiece L true x = .error (directiveError p) := by
    rintro x ⟨r, rfl⟩
    unfold parsePiece
    simp only [Bool.not_true, Bool.false_and, Bool.false_eq_true, ↓reduceIte]
    unfold dropBom at hq
    split at hq
    · next q => exact ⟨q ++ r, hq.trans (List.prefix_append _ _), (parse_directive L (q ++ r) (hq.trans (List.prefix_append _ _))).2⟩
    · exact ⟨q ++ r, hq.trans (List.prefix_append _ _), (parse_directive L (q ++ r) (hq.trans (List.prefix_append _ _))).1⟩
  rw [read_chunks]
  unfold read
  rw [split_single]
  rcases hs (Prod.ext rfl rfl) with ⟨x, xs, h1, h2⟩ | ⟨h1, h2⟩
  · obtain ⟨p, h3, h4⟩ := item x h2
    exact ⟨p, h3, by simp only [h1, decode, h4]⟩
  · obtain ⟨p, h3, h4⟩ := item _ h2
    refine ⟨p, h3, ?_⟩
    simp only [h1]
    generalize (scan true St₀ [] cs.flatten).2 = res at h4
    cases res <;> simp only [restOf] at h4 <;> simp only [decode, h4]

/-! ## The value limit, after some of the pieces -/

/--
What `decodeWith` gives when the pieces `ps` are followed by a value over the
limit: their values until the first error, else `value-too-long` at `r`
characters before the end.
-/
def stopWith (o : Options) (L : Limits) : Bool → List Text → Nat → List Value × Option Error
  | first, p :: ps, r =>
    if o.maxValueLength < valueChars first p then
      ([], some (tooLongError o (valueChars first p + 1 + (ps.map (·.length + 1)).sum + r))) else
    match parsePiece L first p with
    | .ok [v] => let x := stopWith o L false ps r; (v :: x.1, x.2)
    | .ok _ => ([], some (.at .expectedValue "expected a value before ','" p))
    | .error e => ([], some e)
  | _, [], r => ([], some (tooLongError o r))

/-- Pieces `ps`, then a value whose start `c` is over the limit: `stopWith`, at the start of that value. -/
theorem decodeWith_stop (o : Options) (L : Limits) (qs : List Text) (res : Res) (c : Text) :
    ∀ (first : Bool) (ps : List Text),
      o.maxValueLength < valueChars (first && ps.isEmpty) c →
      ((∃ q qs', qs = q :: qs' ∧ c <+: q) ∨ (qs = [] ∧ c <+: restOf res)) →
      decodeWith o L first (ps ++ qs) res = stopWith o L first ps (valueChars (first && ps.isEmpty) (glue qs (restOf res)))
  | first, [], h, hq => by
    simp only [List.isEmpty_nil, Bool.and_true, List.nil_append] at h ⊢
    rcases hq with ⟨q, qs', rfl, hcq⟩ | ⟨rfl, hcr⟩
    · have hq : q ≠ [] := by rintro rfl; rw [List.prefix_nil.mp hcq, valueChars_nil] at h; omega
      have hl := valueChars_prefix first hcq
      have e : valueChars first q + 1 + after qs' res = valueChars first (glue (q :: qs') (restOf res)) := by
        rw [glue, valueChars_append first hq, after_glue]; simp; omega
      have hlt := Nat.lt_of_lt_of_le h hl
      simp only [decodeWith, stopWith, hlt, ↓reduceIte, e]
    · have hl := valueChars_prefix first hcr
      have hlt := Nat.lt_of_lt_of_le h hl
      simp only [decodeWith, stopWith, glue, hlt, ↓reduceIte]
  | first, p :: ps, h, hq => by
    simp only [List.isEmpty_cons, Bool.and_false, List.cons_append] at h ⊢
    simp only [decodeWith, stopWith]
    by_cases hp : o.maxValueLength < valueChars first p
    · have e : after (ps ++ qs) res = (ps.map (·.length + 1)).sum + valueChars false (glue qs (restOf res)) := by
        simp [after_glue, glue_length, valueChars, List.map_append, List.sum_append]; omega
      simp only [hp, ↓reduceIte, e, Nat.add_assoc]
    · simp only [hp, ↓reduceIte]
      rcases hpp : parsePiece L first p with e | (_ | ⟨v, _ | ⟨w, ws⟩⟩)
      · rfl
      · rfl
      · have := decodeWith_stop o L qs res c false ps (by simpa using h) hq
        simp only [Bool.false_and] at this
        simp only [this]
      · rfl

/-! ## The limited reader -/

/-- The current value's text is over the value limit (§7), and the reader hasn't stopped at an unbalanced bracket. -/
def Buf.over (o : Options) (b : Buf) : Prop := b.stop = none ∧ o.maxValueLength < valueChars b.pieces.isEmpty b.cur

instance (o : Options) (b : Buf) : Decidable (b.over o) := by unfold Buf.over; infer_instance

/-- Receives a chunk, unless the current value is over the limit: then it has stopped (with `value-too-long`). -/
def Buf.pushL (o : Options) (b : Buf) (chunk : Text) : Buf := if b.over o then b else b.push chunk

/-- The longest chunk. -/
def maxChunk (cs : List Text) : Nat := cs.foldr (fun c n => max c.length n) 0

/-- What the reader holds after a chunk: unless it has stopped, the current value starts the buffer, and at most two characters wait to be scanned. -/
structure Buf.Held (b : Buf) : Prop where
  ok : b.Ok
  start0 : b.stop = none → b.start = 0
  ahead : b.stop = none → b.bytes.length ≤ b.pos + 2

theorem Buf.held_empty : Buf.Held {} := ⟨⟨Nat.le_refl _, Nat.zero_le _⟩, fun _ => rfl, fun _ => by simp⟩

/-- A push keeps `Held`, and the buffer grows by at most the chunk (by nothing once stopped). -/
theorem Buf.push_held {b : Buf} (hb : b.Held) (c : Text) :
    (b.push c).Held ∧ (b.push c).bytes.length ≤ b.bytes.length + c.length ∧
      (b.stop ≠ none → (b.push c).bytes = b.bytes) := by
  unfold Buf.push
  split
  · rename_i t h
    exact ⟨⟨⟨hb.ok.1, hb.ok.2⟩, fun h' => by simp [h] at h', fun h' => by simp [h] at h'⟩, by simp, fun _ => rfl⟩
  · rename_i hs
    generalize hb1 : ({ b with bytes := b.bytes ++ c, steps := b.steps + c.length } : Buf) = b1
    have hok : b1.Ok := by subst hb1; exact ⟨hb.ok.1, by simp; have := hb.ok.2; omega⟩
    have e1 : b1.bytes.length = b.bytes.length + c.length := by subst hb1; simp
    obtain ⟨-, -, -, j4, j5, -⟩ := Buf.scan_facts b1
    obtain ⟨⟨k1, k2⟩, -, -⟩ := Buf.scan_ok b1 hok
    generalize hb2 : b1.scan false = b2 at j4 j5 k1 k2
    refine ⟨?_, ?_, fun h => absurd hs h⟩
    · unfold Buf.drain
      split
      · rename_i hd
        refine ⟨⟨k1, k2⟩, fun h => ?_, j4⟩
        rcases hd with hd | hd
        · simp [h] at hd
        · exact hd
      · rename_i hd
        simp only [not_or, Bool.not_eq_true, Option.isSome_eq_false_iff, Option.isNone_iff_eq_none] at hd
        have := j4 hd.1
        exact ⟨⟨by simp, by simp; omega⟩, fun _ => rfl, fun _ => by simp; omega⟩
    · unfold Buf.drain
      split
      · exact Nat.le_of_eq (by rw [j5, e1])
      · simp only [List.length_drop, j5, e1]; omega

theorem Buf.cur_length (b : Buf) (hb : b.Ok) : b.cur.length = b.pos - b.start := by
  simp only [Buf.cur, List.length_take, List.length_drop]
  have := hb.2
  rw [Nat.min_eq_left (by omega)]

/-- **Between chunks**, a reader that goes on holds the limit, a byte order mark and two characters of lookahead. -/
theorem Buf.held_between {o : Options} {b : Buf} (hb : b.Held) (hs : b.stop = none) (hn : ¬ b.over o) :
    b.bytes.length ≤ o.maxValueLength + 3 := by
  have h1 := hb.ahead hs
  have h2 := Buf.cur_length b hb.ok
  have h3 := length_le_valueChars b.pieces.isEmpty b.cur
  have h4 : valueChars b.pieces.isEmpty b.cur ≤ o.maxValueLength := Nat.not_lt.mp fun h => hn ⟨hs, h⟩
  rw [hb.start0 hs] at h2
  omega

theorem Buf.pushL_held {o : Options} {b : Buf} {M : Nat} (hb : b.Held) (hm : b.bytes.length ≤ o.maxValueLength + 3 + M)
    (c : Text) : (b.pushL o c).Held ∧ (b.pushL o c).bytes.length ≤ o.maxValueLength + 3 + max M c.length := by
  unfold Buf.pushL
  split
  · exact ⟨hb, by omega⟩
  · rename_i hn
    obtain ⟨h1, h2, h3⟩ := Buf.push_held hb c
    refine ⟨h1, ?_⟩
    by_cases hs : b.stop = none
    · have := Buf.held_between hb hs hn
      omega
    · rw [h3 hs]; omega

theorem Buf.foldl_pushL_held (o : Options) (cs : List Text) {b : Buf} {M : Nat} (hb : b.Held)
    (hm : b.bytes.length ≤ o.maxValueLength + 3 + M) :
    (cs.foldl (Buf.pushL o) b).Held ∧ (cs.foldl (Buf.pushL o) b).bytes.length ≤ o.maxValueLength + 3 + max M (maxChunk cs) := by
  induction cs generalizing b M with
  | nil => simpa [maxChunk] using And.intro hb hm
  | cons c cs ih =>
    obtain ⟨h1, h2⟩ := Buf.pushL_held hb hm c
    obtain ⟨h3, h4⟩ := ih h1 h2
    refine ⟨h3, ?_⟩
    simp only [List.foldl_cons, maxChunk, List.foldr_cons] at h4 ⊢
    omega

/--
**The stream reader holds bounded memory.** After any chunks `cs`, however
many and however long the stream, the buffer holds at most the value limit,
3 more characters and the longest chunk; and between chunks a reader that
goes on (it hasn't stopped at an error) holds at most the value limit and 3.
The buffer it scans while a chunk `c` arrives, `bytes ++ c`, then holds at
most the limit, 3 and `c`.
-/
theorem readL_memory (o : Options) (cs : List Text) :
    (cs.foldl (Buf.pushL o) {}).bytes.length ≤ o.maxValueLength + 3 + maxChunk cs ∧
    ((cs.foldl (Buf.pushL o) {}).stop = none → ¬ (cs.foldl (Buf.pushL o) {}).over o →
      ∀ c : Text, ((cs.foldl (Buf.pushL o) {}).bytes ++ c).length ≤ o.maxValueLength + 3 + c.length) := by
  obtain ⟨h1, h2⟩ := Buf.foldl_pushL_held o cs (M := 0) Buf.held_empty (by simp)
  refine ⟨by simpa using h2, fun hs hn c => ?_⟩
  have := Buf.held_between h1 hs hn
  simp only [List.length_append]
  omega

/-! ## The limited reader stops only where the answer is known -/

theorem Buf.foldl_pushL_over (o : Options) (cs : List Text) {b : Buf} (h : b.over o) : cs.foldl (Buf.pushL o) b = b := by
  induction cs with
  | nil => rfl
  | cons c cs ih => simp only [List.foldl_cons, Buf.pushL, h, ↓reduceIte, ih]

/-- The limited reader is `Buf.push` on the first chunks, stopped after the first chunk that leaves the current value over the limit. -/
theorem Buf.foldl_pushL (o : Options) (cs : List Text) (b : Buf) :
    ∃ cs₁ cs₂, cs = cs₁ ++ cs₂ ∧ cs.foldl (Buf.pushL o) b = cs₁.foldl Buf.push b ∧
      (cs₂ ≠ [] → (cs₁.foldl Buf.push b).over o) := by
  induction cs generalizing b with
  | nil => exact ⟨[], [], rfl, rfl, fun h => absurd rfl h⟩
  | cons c cs ih =>
    by_cases h : b.over o
    · refine ⟨[], c :: cs, rfl, ?_, fun _ => h⟩
      simp only [List.foldl_cons, Buf.pushL, h, ↓reduceIte, Buf.foldl_pushL_over o cs h, List.foldl_nil]
    · obtain ⟨cs₁, cs₂, rfl, h1, h2⟩ := ih (b.push c)
      refine ⟨c :: cs₁, cs₂, rfl, ?_, h2⟩
      simp only [List.foldl_cons, Buf.pushL, h, ↓reduceIte, h1]

/--
**Stopping is sound.** If after the chunks `cs₁` the current value is over
the limit, then whatever text follows (`cs₂`), the spec's reader `readWith`
gives the values of the pieces found so far, then their first error or
`value-too-long` at the start of the current value: `r` characters before
the end, counted from the value's first character over a text `u` that
follows its scanned part in the input. (A stream of a later version gives
`version-directive` instead, `readWith_directive`, and what was read tells
which it is, `startsLater_known`.)
-/
theorem stop_sound (o : Options) (L : Limits) (cs₁ cs₂ : List Text) (hover : (cs₁.foldl Buf.push {}).over o)
    (hd : startsLater o (cs₁ ++ cs₂).flatten = false) :
    ∃ u, u <+: (cs₁.foldl Buf.push {}).bytes.drop (cs₁.foldl Buf.push {}).pos ++ cs₂.flatten ∧
      readWith o L (cs₁ ++ cs₂) = stopWith o L true (cs₁.foldl Buf.push {}).pieces
        (valueChars (cs₁.foldl Buf.push {}).pieces.isEmpty ((cs₁.foldl Buf.push {}).cur ++ u)) := by
  have hv := (foldl_push_view cs₁ {} ⟨Nat.le_refl _, Nat.zero_le _⟩).1
  generalize hb : cs₁.foldl Buf.push {} = b at hover hv ⊢
  obtain ⟨hs, hm⟩ := hover
  have hr : (cs₁.foldl Reader.push {}).res = .ok b.st b.cur (b.bytes.drop b.pos) := by
    rw [show ({} : Reader) = ({} : Buf).view from rfl, ← hv]; simp [Buf.view, hs]
  have hp : (cs₁.foldl Reader.push {}).pieces = b.pieces := by
    rw [show ({} : Reader) = ({} : Buf).view from rfl, ← hv]; simp [Buf.view]
  have hsplit : split (cs₁ ++ cs₂) =
      ⟨b.pieces ++ (scan true b.st b.cur (b.bytes.drop b.pos ++ cs₂.flatten)).1,
        (scan true b.st b.cur (b.bytes.drop b.pos ++ cs₂.flatten)).2⟩ := by
    unfold split; rw [List.foldl_append, foldl_finish, finish_push_ok _ _ hr, hp]
  unfold readWith
  rw [hd, hsplit]
  simp only [Bool.false_eq_true, ↓reduceIte]
  generalize hX : scan true b.st b.cur (b.bytes.drop b.pos ++ cs₂.flatten) = X
  obtain ⟨ps, res⟩ := X
  have hpre := scan_prefix hX
  have hglue := scan_glue_prefix hX
  have hc : b.cur <+: glue ps (restOf res) := by
    rcases hpre with ⟨q, qs, rfl, hq⟩ | ⟨rfl, hr⟩
    · exact hq.trans (List.prefix_append _ _)
    · exact hr
  obtain ⟨u, hu⟩ := hc
  refine ⟨u, ?_, ?_⟩
  · rw [← hu] at hglue; exact (List.prefix_append_right_inj _).1 hglue
  · have := decodeWith_stop o L ps res b.cur true b.pieces (by simpa using hm) hpre
    simp only [Bool.true_and] at this
    simp only [this, hu]

/-- Once a value is over the limit, what was read tells whether the stream is one of a later version, whatever follows. -/
theorem startsLater_known (o : Options) (cs₁ cs₂ : List Text) (hover : (cs₁.foldl Buf.push {}).over o) :
    startsLater o (cs₁ ++ cs₂).flatten = startsLater o cs₁.flatten := by
  unfold startsLater
  by_cases h4 : o.maxValueLength < 4
  · simp [Nat.not_le.mpr h4]
  -- It has five characters at least, a byte order mark not counted.
  have hlen : 5 ≤ (dropBom cs₁.flatten).length := by
    have hv := (foldl_push_view cs₁ {} ⟨Nat.le_refl _, Nat.zero_le _⟩).1
    generalize hb : cs₁.foldl Buf.push {} = b at hover hv
    obtain ⟨hs, hm⟩ := hover
    have hr : (cs₁.foldl Reader.push {}).res = .ok b.st b.cur (b.bytes.drop b.pos) := by
      rw [show ({} : Reader) = ({} : Buf).view from rfl, ← hv]; simp [Buf.view, hs]
    have hp : (cs₁.foldl Reader.push {}).pieces = b.pieces := by
      rw [show ({} : Reader) = ({} : Buf).view from rfl, ← hv]; simp [Buf.view]
    have hsplit : split cs₁ =
        ⟨b.pieces ++ (scan true b.st b.cur (b.bytes.drop b.pos ++ [])).1, (scan true b.st b.cur (b.bytes.drop b.pos ++ [])).2⟩ := by
      have := finish_push_ok _ [] hr
      rw [hp] at this
      rw [← this]; unfold split Reader.finish; rw [push_push, List.append_nil]
    generalize hX : scan true b.st b.cur (b.bytes.drop b.pos ++ []) = X at hsplit
    obtain ⟨ps, res⟩ := X
    have hc : b.cur <+: glue ps (restOf res) := by
      rcases scan_prefix hX with ⟨q, qs, rfl, hq⟩ | ⟨rfl, hr⟩
      · exact hq.trans (List.prefix_append _ _)
      · exact hr
    have hg : glue (b.pieces ++ ps) (restOf res) <+: cs₁.flatten := by
      rw [split_chunks, split_single] at hsplit
      have h1 : scan true St₀ [] cs₁.flatten = (b.pieces ++ ps, res) := by
        injection hsplit with h1 h2; exact Prod.ext h1 h2
      simpa using scan_glue_prefix h1
    have h5 : o.maxValueLength < (dropBom cs₁.flatten).length := by
      cases hq : b.pieces with
      | nil =>
        rw [hq] at hm hg
        exact Nat.lt_of_lt_of_le hm (valueChars_prefix true (hc.trans hg))
      | cons q qs =>
        rw [hq] at hm hg
        have h1 := hg.length_le
        have h2 := hc.length_le
        have h3 := length_le_dropBom cs₁.flatten
        simp only [List.cons_append, glue, List.length_append, List.length_cons, glue_length, List.map_append, List.sum_append, valueChars,
          List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte] at h1 h2 hm
        omega
    omega
  have e : dropBom (cs₁ ++ cs₂).flatten = dropBom cs₁.flatten ++ cs₂.flatten := by
    rw [List.flatten_append]
    cases hf : cs₁.flatten with
    | nil => rw [hf] at hlen; simp [dropBom] at hlen
    | cons c t => by_cases hc : c = '\uFEFF' <;> simp [dropBom, hc]
  rw [e]
  congr 1
  rw [Bool.eq_iff_iff, List.isPrefixOf_iff_prefix, List.isPrefixOf_iff_prefix]
  exact ⟨fun h => List.prefix_of_prefix_length_le h (List.prefix_append _ _) hlen, fun h => h.trans (List.prefix_append _ _)⟩

/--
**The limited reader meets the spec.** It is `Buf.push` on a first part
`cs₁` of the chunks. If it stopped (the current value is over the limit),
`readWith` on all the chunks is `stopWith` on the pieces it found, at the
start of the current value (`stop_sound`), whatever came after; or, when what
was read starts with `#haus`, no value and `version-directive`. If it didn't,
it read all the chunks as `Buf.push` does, and finishing gives `split`, from
which `readWith` decodes.
-/
theorem readL_correct (o : Options) (L : Limits) (cs : List Text) :
    ∃ cs₁ cs₂, cs = cs₁ ++ cs₂ ∧ cs.foldl (Buf.pushL o) {} = cs₁.foldl Buf.push {} ∧
      ((cs.foldl (Buf.pushL o) {}).over o →
        if startsLater o cs₁.flatten then ∃ p, "#haus".toList <+: p ∧ readWith o L cs = ([], some (directiveError p))
        else ∃ u, u <+: (cs.foldl (Buf.pushL o) {}).bytes.drop (cs.foldl (Buf.pushL o) {}).pos ++ cs₂.flatten ∧
          readWith o L cs = stopWith o L true (cs.foldl (Buf.pushL o) {}).pieces
            (valueChars (cs.foldl (Buf.pushL o) {}).pieces.isEmpty ((cs.foldl (Buf.pushL o) {}).cur ++ u))) ∧
      (¬ (cs.foldl (Buf.pushL o) {}).over o →
        cs₂ = [] ∧ ((cs.foldl (Buf.pushL o) {}).finish).view = split cs) := by
  obtain ⟨cs₁, cs₂, rfl, h1, h2⟩ := Buf.foldl_pushL o cs {}
  refine ⟨cs₁, cs₂, rfl, h1, fun ho => ?_, fun hn => ?_⟩
  · rw [h1] at ho ⊢
    rw [← startsLater_known o cs₁ cs₂ ho]
    split
    · next hd => exact readWith_directive o L _ hd
    · next hd => exact stop_sound o L cs₁ cs₂ ho (by simpa using hd)
  · have hc : cs₂ = [] := by
      cases cs₂ with
      | nil => rfl
      | cons d ds => exact (hn (by rw [h1]; exact h2 (List.cons_ne_nil d ds))).elim
    subst hc
    refine ⟨rfl, ?_⟩
    rw [h1, List.append_nil]
    exact splitB_view cs₁

end Haus.Stream
