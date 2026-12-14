import Haus.RuleLang.Syntax

/-!
# Patterns: meaning, position automaton, matching, ambiguity (draft, "Meaning"; "Compiling", step 6; "Checking a value")

A pattern after loading is a `Core`: classes resolved to sets, named
patterns inlined, counts expanded, every character position numbered once
(`number`), and every capture and named pattern with conditions a numbered
`tag`. A tag `k` is crossed twice: its opening `2k` and its closing
`2k + 1`.

**Meaning.** `Reads e u` says that `e` reads the event list `u`: the
positions it passes, each with the character it reads there, and the tags
it crosses, in order. The text of `u` is its characters (`Ev.text`). A
pattern accepts a text when it reads some event list with that text, and it
is **unambiguous** when no two different event lists have the same text
(`Unambiguous`). An event list is exactly a path of the draft's position
automaton: its positions are the states, and the tags between two positions
are the edge's tag sequence, so two paths that differ in an edge, or in the
final tag sequence, are two different event lists, and two ways with the
same triple are one list (`("" | "")`, `("a"*)*`). The captures of a text
are read off its one event list (`Ev.offsets`).

**The automaton** (`glushkov`, `Auto`): Glushkov's construction with tags
on the edges, as sets of triples: `first` (start → position), `follow`
(position → position) and `last` (position → end), each with the tags
crossed, and `empty`, the tag sequences of the readings of the empty text.
`p*` reads the empty text once. Tags never stand inside a repetition (the
load checks reject it), which is what makes the star's edges tag-free.

**Matching** (`Auto.run`) keeps one capture vector per live position and
reads the text once; **ambiguity** (`Auto.ambiguous`) searches the pairs of
states `(p, q)`, `p = q` included, with a flag for "the two paths have
differed", exactly the draft's definition.
-/

namespace Haus.RuleLang
open Haus

/-! ## Core patterns and their meaning -/

/-- A pattern after loading. -/
inductive Core where
  /-- The empty text. -/
  | eps
  /-- Position `i`, reading one character of `s`. -/
  | sym (i : Nat) (s : CharSet)
  | seq (a b : Core)
  | alt (a b : Core)
  | opt (a : Core)
  | star (a : Core)
  /-- A capture or a named pattern with conditions, numbered `k`. -/
  | tag (k : Nat) (a : Core)
  deriving Repr, Inhabited

/-- What a reading passes: a position reading a character, or a tag (`2k` opens `k`, `2k + 1` closes it). -/
inductive Ev where
  | chr (i : Nat) (c : Char)
  | tg (t : Nat)
  deriving Repr, DecidableEq, Inhabited

/-- `Reads e u`: the pattern `e` reads the event list `u`. -/
inductive Reads : Core → List Ev → Prop
  | eps : Reads .eps []
  | sym {i : Nat} {s : CharSet} {c : Char} : s.mem c = true → Reads (.sym i s) [.chr i c]
  | seq {a b : Core} {u v : List Ev} : Reads a u → Reads b v → Reads (.seq a b) (u ++ v)
  | altL {a b : Core} {u : List Ev} : Reads a u → Reads (.alt a b) u
  | altR {a b : Core} {u : List Ev} : Reads b u → Reads (.alt a b) u
  | none {a : Core} : Reads (.opt a) []
  | some {a : Core} {u : List Ev} : Reads a u → Reads (.opt a) u
  | stop {a : Core} : Reads (.star a) []
  | more {a : Core} {u v : List Ev} : Reads a u → Reads (.star a) v → Reads (.star a) (u ++ v)
  | tag {k : Nat} {a : Core} {u : List Ev} : Reads a u → Reads (.tag k a) (.tg (2 * k) :: u ++ [.tg (2 * k + 1)])

/-- The text of an event list. -/
def Ev.text : List Ev → List Char
  | [] => []
  | .chr _ c :: u => c :: Ev.text u
  | .tg _ :: u => Ev.text u

/-- Whether `e` accepts the text `w`. -/
def Accepts (e : Core) (w : List Char) : Prop := ∃ u, Reads e u ∧ Ev.text u = w

/-- No text has two readings (draft, "Every pattern must be unambiguous"). -/
def Unambiguous (e : Core) : Prop := ∀ u v, Reads e u → Reads e v → Ev.text u = Ev.text v → u = v

/-- The offset (in characters) at which each tag is crossed: `offsets u t`, or none. -/
def Ev.offsets (u : List Ev) (t : Nat) : Option Nat :=
  let rec go : List Ev → Nat → Option Nat
    | [], _ => none
    | .chr _ _ :: u, i => go u (i + 1)
    | .tg t' :: u, i => if t' == t then some i else go u i
  go u 0

/-! ## Building core patterns -/

/-- A literal: one position per character (positions numbered later). -/
def Core.lit (cs : List Char) : Core :=
  match cs with
  | [] => .eps
  | [c] => .sym 0 [(c.toNat, c.toNat)]
  | c :: r => .seq (.sym 0 [(c.toNat, c.toNat)]) (Core.lit r)

/-- `p p … p` (`n` copies). -/
def Core.copies (p : Core) : Nat → Core
  | 0 => .eps
  | 1 => p
  | n + 1 => .seq p (Core.copies p n)

/-- `(p (p (…)?)?)?`: up to `n` more copies, nested, so that a text has one reading. -/
def Core.upTo (p : Core) : Nat → Core
  | 0 => .eps
  | 1 => .opt p
  | n + 1 => .opt (.seq p (Core.upTo p n))

/-- `p*n..m` (`hi = some m`) or `p*n..` (`hi = none`): `n` copies, then nested options or a star. -/
def Core.count (p : Core) (lo : Nat) : Option Nat → Core
  | some hi => if hi ≤ lo then Core.copies p lo else
      if lo == 0 then Core.upTo p (hi - lo) else .seq (Core.copies p lo) (Core.upTo p (hi - lo))
  | none => if lo == 0 then .star p else .seq (Core.copies p lo) (.star p)

/-- Numbers the positions from `n` on, left to right: the pattern and the next free number. -/
def Core.number : Core → Nat → Core × Nat
  | .eps, n => (.eps, n)
  | .sym _ s, n => (.sym n s, n + 1)
  | .seq a b, n => let (a, n) := a.number n; let (b, n) := b.number n; (.seq a b, n)
  | .alt a b, n => let (a, n) := a.number n; let (b, n) := b.number n; (.alt a b, n)
  | .opt a, n => let (a, n) := a.number n; (.opt a, n)
  | .star a, n => let (a, n) := a.number n; (.star a, n)
  | .tag k a, n => let (a, n) := a.number n; (.tag k a, n)

/-- The sets of the positions, in order. -/
def Core.sets : Core → List CharSet
  | .eps => []
  | .sym _ s => [s]
  | .seq a b | .alt a b => a.sets ++ b.sets
  | .opt a | .star a | .tag _ a => a.sets

/-! ## At most one empty reading per node (rules.md §9.6)

`glushkov` keeps, at every node, the set of the tag sequences of its
readings of the empty text, and a sequence multiplies its parts' sets:
`({c1: ""} | "") … ({cn: ""} | "") "a"` has `2ⁿ` of them before the
ambiguity search starts. But a part with two different empty readings
makes the whole pattern ambiguous (`Proofs.EmptyReadings`: any reading
through that part reads the same text with either), so the loader first
computes, bottom up, the one empty reading of each node and stops at the
first node with two (`Core.emp`): linear in the nodes, and afterwards
every `empty` list of `glushkov` has at most one entry. -/

/--
The empty reading of a pattern, computed bottom up: `some none` when it
doesn't read the empty text, `some (some t)` when it reads it once, crossing
the tags `t`, and `none` when some part of it reads the empty text in two
different ways (two different tag sequences, or a repetition of a part that
crosses tags on the empty text).
-/
def Core.emp : Core → Option (Option (List Nat))
  | .eps => some (some [])
  | .sym _ _ => some none
  | .seq a b => match a.emp, b.emp with
    | some (some t), some (some t') => some (some (t ++ t'))
    | some _, some _ => some none
    | _, _ => none
  | .alt a b => match a.emp, b.emp with
    | some (some t), some (some t') => if t == t' then some (some t) else none
    | some (some t), some none => some (some t)
    | some none, some (some t') => some (some t')
    | some none, some none => some none
    | _, _ => none
  | .opt a => match a.emp with
    | some (some t) => if t.isEmpty then some (some []) else none
    | some none => some (some [])
    | none => none
  | .star a => match a.emp with
    | some (some t) => if t.isEmpty then some (some []) else none
    | some none => some (some [])
    | none => none
  | .tag k a => match a.emp with
    | some x => some (x.map fun t => 2 * k :: t ++ [2 * k + 1])
    | none => none

/-! ## The position automaton -/

/--
Tag sequences, as sets: duplicates removed. Only the readings of the empty
text need it (`("" | "")`): positions are numbered once, and two parts of a
sequence have tags of their own, so `first`, `last` and the products of
`seq` never repeat an entry when `empty` doesn't; `follow` can (`("a"*)*`),
and `groupFollow` removes its repeats.
-/
def dedup {α : Type} [BEq α] (xs : List α) : List α := xs.eraseDups

/-- Glushkov's sets, with the tags crossed. -/
structure Gl where
  /-- The tag sequences of the readings of the empty text. -/
  empty : List (List Nat)
  /-- `(q, t)`: a reading can start at position `q`, crossing `t` before it. -/
  first : List (Nat × List Nat)
  /-- `(p, t)`: a reading can end at position `p`, crossing `t` after it. -/
  last : List (Nat × List Nat)
  /-- `(p, q, t)`: position `q` can follow `p`, crossing `t` between them. -/
  follow : List (Nat × Nat × List Nat)
  deriving Inhabited

/-- `(p, q, t ++ t')` for every `(p, t)` and `(q, t')`. -/
def cross (ls fs : List (Nat × List Nat)) : List (Nat × Nat × List Nat) :=
  ls.flatMap fun (p, t) => fs.map fun (q, t') => (p, q, t ++ t')

def glushkov : Core → Gl
  | .eps => ⟨[[]], [], [], []⟩
  | .sym i _ => ⟨[], [(i, [])], [(i, [])], []⟩
  | .seq a b =>
    let A := glushkov a
    let B := glushkov b
    { empty := A.empty.flatMap fun t => B.empty.map (t ++ ·)
      first := A.first ++ A.empty.flatMap fun t => B.first.map fun (q, t') => (q, t ++ t')
      last := B.last ++ A.last.flatMap fun (p, t) => B.empty.map fun t' => (p, t ++ t')
      follow := A.follow ++ B.follow ++ cross A.last B.first }
  | .alt a b =>
    let A := glushkov a
    let B := glushkov b
    ⟨dedup (A.empty ++ B.empty), A.first ++ B.first, A.last ++ B.last, A.follow ++ B.follow⟩
  | .opt a =>
    let A := glushkov a
    { A with empty := dedup ([] :: A.empty) }
  | .star a =>
    let A := glushkov a
    ⟨[[]], A.first, A.last, A.follow ++ cross A.last A.first⟩
  | .tag k a =>
    let A := glushkov a
    { empty := A.empty.map fun t => 2 * k :: t ++ [2 * k + 1]
      first := A.first.map fun (q, t) => (q, 2 * k :: t)
      last := A.last.map fun (p, t) => (p, t ++ [2 * k + 1])
      follow := A.follow }

/-! ### The edges, top down (rules.md §9.6, the note's part 1; D11)

`glushkov` adds `last(a) × first(b)` at each sequence and `last(a) ×
first(a)` at each star, and appends its parts' lists: `N × P` copies for a
pattern of many last positions followed by thousands of `""`, `P²` per level
for nested stars, `P³` for `"a"* "b"* …`. The loader builds the edges
instead from `after(n)`, the positions (with the tags crossed on the way)
that may follow the end of node `n`, computed top down, one list of at most
`P` entries per node (a row): the targets of a position `p` are
`after(p)`. `Core.fl` is `glushkov` without its edges (bottom up: empty
readings, first and last), `Core.followTD` the edges top down;
`Proofs.FollowTD` proves they are `glushkov`'s, entry for entry as sets. -/

/-- `glushkov`'s empty readings, first and last, without its edges. -/
def Core.fl : Core → Gl
  | .eps => ⟨[[]], [], [], []⟩
  | .sym i _ => ⟨[], [(i, [])], [(i, [])], []⟩
  | .seq a b =>
    let A := a.fl
    let B := b.fl
    { empty := A.empty.flatMap fun t => B.empty.map (t ++ ·)
      first := A.first ++ A.empty.flatMap fun t => B.first.map fun (q, t') => (q, t ++ t')
      last := B.last ++ A.last.flatMap fun (p, t) => B.empty.map fun t' => (p, t ++ t')
      follow := [] }
  | .alt a b =>
    let A := a.fl
    let B := b.fl
    ⟨dedup (A.empty ++ B.empty), A.first ++ B.first, A.last ++ B.last, []⟩
  | .opt a =>
    let A := a.fl
    { A with empty := dedup ([] :: A.empty) }
  | .star a =>
    let A := a.fl
    ⟨[[]], A.first, A.last, []⟩
  | .tag k a =>
    let A := a.fl
    { empty := A.empty.map fun t => 2 * k :: t ++ [2 * k + 1]
      first := A.first.map fun (q, t) => (q, 2 * k :: t)
      last := A.last.map fun (p, t) => (p, t ++ [2 * k + 1])
      follow := [] }

/-- What may follow the end of `a` in `a b`: `first(b)`, and what follows `a b` through `b`'s empty reading. -/
def afterSeq (B : Gl) (aft : List (Nat × List Nat)) : List (Nat × List Nat) :=
  B.first ++ B.empty.flatMap fun te => aft.map fun (q, t) => (q, te ++ t)

/-- What may follow the end of `a` in `{k: a}`: what follows the capture, crossing its close first. -/
def afterTag (k : Nat) (aft : List (Nat × List Nat)) : List (Nat × List Nat) :=
  aft.map fun (q, t) => (q, (2 * k + 1) :: t)

/-- The edges out of the positions of `e`, given `after(e)`: the specification of `Core.flw`'s second part. -/
def Core.followTD : Core → List (Nat × List Nat) → List (Nat × Nat × List Nat)
  | .eps, _ => []
  | .sym i _, aft => aft.map fun (q, t) => (i, q, t)
  | .seq a b, aft => a.followTD (afterSeq b.fl aft) ++ b.followTD aft
  | .alt a b, aft => a.followTD aft ++ b.followTD aft
  | .opt a, aft => a.followTD aft
  | .star a, aft => a.followTD (a.fl.first ++ aft)
  | .tag k a, aft => a.followTD (afterTag k aft)

/--
One pass that computes `Core.fl` bottom up and returns, for the top-down
pass, a function from `after(e)` and the edges found so far to the edges:
each node's `fl` is computed once, and the edges are put in front of an
accumulator, never copied.
-/
def Core.flw : Core → Gl × (List (Nat × List Nat) → List (Nat × Nat × List Nat) → List (Nat × Nat × List Nat))
  | .eps => (⟨[[]], [], [], []⟩, fun _ acc => acc)
  | .sym i _ => (⟨[], [(i, [])], [(i, [])], []⟩, fun aft acc => aft.map (fun (q, t) => (i, q, t)) ++ acc)
  | .seq a b =>
    let (A, fa) := a.flw
    let (B, fb) := b.flw
    ({ empty := A.empty.flatMap fun t => B.empty.map (t ++ ·)
       first := A.first ++ A.empty.flatMap fun t => B.first.map fun (q, t') => (q, t ++ t')
       last := B.last ++ A.last.flatMap fun (p, t) => B.empty.map fun t' => (p, t ++ t')
       follow := [] },
     fun aft acc => fa (afterSeq B aft) (fb aft acc))
  | .alt a b =>
    let (A, fa) := a.flw
    let (B, fb) := b.flw
    (⟨dedup (A.empty ++ B.empty), A.first ++ B.first, A.last ++ B.last, []⟩, fun aft acc => fa aft (fb aft acc))
  | .opt a =>
    let (A, fa) := a.flw
    ({ A with empty := dedup ([] :: A.empty) }, fa)
  | .star a =>
    let (A, fa) := a.flw
    (⟨[[]], A.first, A.last, []⟩, fun aft acc => fa (A.first ++ aft) acc)
  | .tag k a =>
    let (A, fa) := a.flw
    ({ empty := A.empty.map fun t => 2 * k :: t ++ [2 * k + 1]
       first := A.first.map fun (q, t) => (q, 2 * k :: t)
       last := A.last.map fun (p, t) => (p, t ++ [2 * k + 1])
       follow := [] },
     fun aft acc => fa (afterTag k aft) acc)

/-- The position automaton of a numbered pattern with `size` positions. -/
structure Auto where
  size : Nat
  sets : Array CharSet
  empty : List (List Nat)
  first : List (Nat × List Nat)
  /-- Per position: the edges out of it, each once. -/
  follow : Array (List (Nat × List Nat))
  /-- Per position: the final tag sequences, each once. -/
  last : Array (List (List Nat))
  deriving Inhabited

/-- The edges grouped by source, each triple once. -/
def groupFollow (size : Nat) (es : List (Nat × Nat × List Nat)) : Array (List (Nat × List Nat)) :=
  let bySource := es.foldl (fun (acc : Array (List (Nat × List Nat))) (p, q, t) =>
    if p < size then acc.modify p ((q, t) :: ·) else acc) (Array.replicate size [])
  bySource.map fun out =>
    -- Untagged edges are deduplicated with a table of targets; tagged ones (few) by comparison.
    let (_, kept) := out.reverse.foldl (fun ((seen : Array Bool), (kept : List (Nat × List Nat))) (q, t) =>
      if t.isEmpty then
        if seen.getD q false then (seen, kept) else (seen.set! q true, (q, t) :: kept)
      else if kept.contains (q, t) then (seen, kept) else (seen, (q, t) :: kept)) (Array.replicate size false, [])
    kept.reverse

/--
The automaton of a core pattern: its positions numbered from 0, then
Glushkov's sets, the edges built top down (`Core.flw`; `Proofs.FollowTD`:
the same edges as `glushkov`'s).
-/
def Core.auto (e : Core) : Auto :=
  let (e, size) := e.number 0
  let (g, edges) := e.flw
  { size
    sets := e.sets.toArray
    empty := g.empty
    first := g.first
    follow := groupFollow size (edges [] [])
    last := g.last.foldl (fun (acc : Array (List (List Nat))) (p, t) =>
      if p < size then acc.modify p fun ts => if ts.contains t then ts else ts ++ [t] else acc)
      (Array.replicate size []) }

/-! ## Matching -/

/-- The offset of each tag on the path, or none. -/
abbrev Caps := Array (Option Nat)

def setTags (cs : Caps) (ts : List Nat) (i : Nat) : Caps := ts.foldl (fun cs t => cs.set! t (some i)) cs

namespace Auto

/-- The edges out of a state: the start (`none`) or a position. -/
def out (A : Auto) : Option Nat → List (Nat × List Nat)
  | none => A.first
  | some p => A.follow.getD p []

/-- The final tag sequences of a state. -/
def finals (A : Auto) : Option Nat → List (List Nat)
  | none => A.empty
  | some p => A.last.getD p []

/--
One character `c` at offset `i`: every live state follows its edges to the
positions that read `c`, setting the edges' tags at `i`. A position reached
twice keeps the first path (in an unambiguous pattern only one can lead
to a match: draft, "at most one path enters each position").
-/
def step (A : Auto) (c : Char) (i : Nat) (live : List (Option Nat × Caps)) : List (Option Nat × Caps) :=
  let next := live.foldl (fun (acc : List (Option Nat × Caps)) (p, cs) =>
    (A.out p).foldl (fun acc (q, t) =>
      if (A.sets.getD q []).mem c && !acc.any (·.1 == some q) then (some q, setTags cs t i) :: acc
      else acc) acc) []
  next.reverse

/-- `step`'s test whether a position is reached already: a table of the positions reached, past it the list. -/
def reachedIn (acc : List (Option Nat × Caps)) (seen : Array Bool) (q : Nat) : Bool :=
  if q < seen.size then seen.getD q false else acc.any (·.1 == some q)

/-- One edge of `stepFast`: `step`'s, with the positions reached also in a table. -/
def stepEdge (A : Auto) (c : Char) (i : Nat) (cs : Caps) :
    List (Option Nat × Caps) × Array Bool → Nat × List Nat → List (Option Nat × Caps) × Array Bool
  | (acc, seen), (q, t) =>
    if !reachedIn acc seen q && (A.sets.getD q []).mem c then ((some q, setTags cs t i) :: acc, seen.set! q true)
    else (acc, seen)

/--
`step` without looking through the states reached so far for each edge,
which takes time quadratic in the live states: a table of the positions
reached. The compiled code runs it (`step_eq_stepFast`).
-/
def stepFast (A : Auto) (c : Char) (i : Nat) (live : List (Option Nat × Caps)) : List (Option Nat × Caps) :=
  (live.foldl (fun accSeen (p, cs) => (A.out p).foldl (A.stepEdge c i cs) accSeen)
    ([], Array.replicate A.size false)).1.reverse

/-- The table agrees with the list on the positions it has. -/
def SeenOk (acc : List (Option Nat × Caps)) (seen : Array Bool) : Prop :=
  ∀ q, q < seen.size → seen.getD q false = acc.any (·.1 == some q)

theorem reachedIn_eq {acc : List (Option Nat × Caps)} {seen : Array Bool} (h : SeenOk acc seen) (q : Nat) :
    reachedIn acc seen q = acc.any (·.1 == some q) := by
  by_cases hq : q < seen.size
  · simp only [reachedIn, hq, ↓reduceIte]; exact h q hq
  · simp only [reachedIn, hq, ↓reduceIte]

theorem stepEdges_eq (A : Auto) (c : Char) (i : Nat) (cs : Caps) :
    ∀ (es : List (Nat × List Nat)) (acc : List (Option Nat × Caps)) (seen : Array Bool), SeenOk acc seen →
      (es.foldl (A.stepEdge c i cs) (acc, seen)).1 =
        es.foldl (fun acc (q, t) =>
          if (A.sets.getD q []).mem c && !acc.any (·.1 == some q) then (some q, setTags cs t i) :: acc
          else acc) acc ∧
      SeenOk (es.foldl (A.stepEdge c i cs) (acc, seen)).1 (es.foldl (A.stepEdge c i cs) (acc, seen)).2
  | [], _, _, h => ⟨rfl, h⟩
  | (q, t) :: es, acc, seen, h => by
    simp only [List.foldl_cons, stepEdge, reachedIn_eq h, Bool.and_comm (!_)]
    split
    · refine stepEdges_eq A c i cs es _ _ ?_
      intro q' hq'
      simp only [Array.size_set!] at hq'
      simp only [Array.set!_eq_setIfInBounds, Array.getD_eq_getD_getElem?, Array.getElem?_setIfInBounds,
        List.any_cons]
      by_cases hqq : q = q'
      · subst hqq; simp [hq']
      · have := h q' hq'
        simp only [Array.getD_eq_getD_getElem?] at this
        simp [hqq, this]
    · exact stepEdges_eq A c i cs es _ _ h

@[csimp] theorem step_eq_stepFast : @step = @stepFast := by
  funext A c i live
  unfold step stepFast
  dsimp only
  congr 1
  suffices ∀ (acc : List (Option Nat × Caps)) (seen : Array Bool), SeenOk acc seen →
      (live.foldl (fun accSeen (p, cs) => (A.out p).foldl (A.stepEdge c i cs) accSeen) (acc, seen)).1 =
        live.foldl (fun (acc : List (Option Nat × Caps)) (p, cs) =>
          (A.out p).foldl (fun acc (q, t) =>
            if (A.sets.getD q []).mem c && !acc.any (·.1 == some q) then (some q, setTags cs t i) :: acc
            else acc) acc) acc by
    exact (this [] (Array.replicate A.size false) (fun q h => by simp at h ⊢; simp [h])).symm
  induction live with
  | nil => intro _ _ _; rfl
  | cons x live ih =>
    intro acc seen h
    obtain ⟨p, cs⟩ := x
    simp only [List.foldl_cons]
    obtain ⟨h1, h2⟩ := stepEdges_eq A c i cs (A.out p) acc seen h
    rw [← h1]
    exact ih _ _ h2

/-- Reads the rest of the text from offset `i`: the capture vector of the accepting path, if any. -/
def go (A : Auto) : List Char → Nat → List (Option Nat × Caps) → Option Caps
  | [], i, live => live.findSome? fun (p, cs) => (A.finals p).head?.map (setTags cs · i)
  | c :: w, i, live =>
    match A.step c i live with
    | [] => none
    | next => A.go w (i + 1) next

/-- **Matching**: one pass over the text; the tags' offsets on its path, or none. -/
def run (A : Auto) (tags : Nat) (w : List Char) : Option Caps :=
  A.go w 0 [(none, Array.replicate (2 * tags) none)]

/-! ## Ambiguity -/

/-- A state as a number: 0 the start, `p + 1` position `p`. -/
def stateNum : Option Nat → Nat
  | none => 0
  | some p => p + 1

/-- Two paths ending here can accept with readings that differ (`d`: they differed before). -/
def endsTwo (A : Auto) (p q : Option Nat) (d : Bool) : Bool :=
  (A.finals p).any fun t => (A.finals q).any fun t' => d || t != t'

/-- The pair state two edges lead to; with `d'` the order doesn't matter, so the smaller comes first. -/
def pairOf (d : Bool) : (Nat × List Nat) → (Nat × List Nat) → Option Nat × Option Nat × Bool
  | (p', t), (q', t') =>
    let d' := d || p' != q' || t != t'
    if d' && q' < p' then (some q', some p', d') else (some p', some q', d')

/--
The pair states that one character leads to from `(p, q, d)`: every pair
of edges whose targets share a character. The definition; `pairStep`
computes the same states without trying every pair.
-/
def pairStepSpec (A : Auto) (p q : Option Nat) (d : Bool) : List (Option Nat × Option Nat × Bool) :=
  (A.out p).flatMap fun e => (A.out q).filterMap fun e' =>
    if (A.sets.getD e.1 []).meets (A.sets.getD e'.1 []) then some (pairOf d e e') else none

/--
The pairs `(i, j)` whose sets `xs[i]` and `ys[j]` share a code point, each
once: one sweep over all their ranges sorted by start, pairing each range
with the other side's ranges still open (the interval join), so pairs of
disjoint sets cost nothing.
-/
def meetingPairs (xs ys : Array CharSet) : List (Nat × Nat) :=
  let ranges (side : Bool) (ss : Array CharSet) : List (Nat × Nat × Bool × Nat) :=
    ss.toList.zipIdx.flatMap fun (s, i) => s.map fun (lo, hi) => (lo, hi, side, i)
  let events := (ranges false xs ++ ranges true ys).mergeSort (fun a b => a.1 ≤ b.1)
  let (_, _, pairs) := events.foldl (fun (open1, open2, ps) (lo, hi, side, i) =>
    let open1 := open1.filter fun (h, _) => lo ≤ h
    let open2 := open2.filter fun (h, _) => lo ≤ h
    if side then (open1, (hi, i) :: open2, open1.map (fun (_, j) => (j, i)) ++ ps)
    else ((hi, i) :: open1, open2, open2.map (fun (_, j) => (i, j)) ++ ps))
    (([] : List (Nat × Nat)), ([] : List (Nat × Nat)), ([] : List (Nat × Nat)))
  let sorted := pairs.mergeSort (fun a b => a.1 < b.1 || (a.1 == b.1 && a.2 ≤ b.2))
  (sorted.foldl (fun (acc : List (Nat × Nat)) x => if acc.head? == some x then acc else x :: acc) []).reverse

/-- `pairStepSpec`, computed with `meetingPairs`. -/
def pairStep (A : Auto) (p q : Option Nat) (d : Bool) : List (Option Nat × Option Nat × Bool) :=
  let es := (A.out p).toArray
  let es' := (A.out q).toArray
  let sets (xs : Array (Nat × List Nat)) := xs.map fun e => A.sets.getD e.1 []
  (meetingPairs (sets es) (sets es')).filterMap fun (i, j) =>
    match es[i]?, es'[j]? with
    | some e, some e' => some (pairOf d e e')
    | _, _ => none

/-- The index of a pair state in the table of seen states. -/
def pairIndex (A : Auto) (p q : Option Nat) (d : Bool) : Nat :=
  (stateNum p * (A.size + 1) + stateNum q) * 2 + (if d then 1 else 0)

/-- The search over the pair states reachable from `work`; true when two paths can end differently. -/
def search (A : Auto) : Nat → List (Option Nat × Option Nat × Bool) → Array Bool → Bool
  | 0, _, _ => true -- never reached: the fuel is the number of pair states
  | _, [], _ => false
  | fuel + 1, (p, q, d) :: work, seen =>
    if A.endsTwo p q d then true
    else
      let (seen, work) := (A.pairStep p q d).foldl (fun (seen, work) s@(p', q', d') =>
        let i := A.pairIndex p' q' d'
        if seen.getD i true then (seen, work) else (seen.set! i true, s :: work)) (seen, work)
      A.search fuel work seen

/--
**Ambiguity** (draft, Compiling step 6): some text is accepted along two
paths that differ in at least one edge or in their final tag sequence.
-/
def ambiguous (A : Auto) : Bool :=
  let states := 2 * (A.size + 1) * (A.size + 1)
  A.search (states + 1) [(none, none, false)] ((Array.replicate states false).set! (A.pairIndex none none false) true)

/-! ### The search, faster

`pairStep` sorts the ranges of both states' edges for every pair state the
search visits, which takes seconds at 1024 positions. The compiled code
runs `ambiguousFast` instead (`ambiguous_eq_ambiguousFast`,
`Haus.RuleLang.Proofs.AmbiguityFast`): the same search over the same pair
states, each unordered pair once, stopping at the first that can end two
ways, but stepping with a table, computed once, of which positions' sets
meet (rules.md §9.6, the note). A state with many edges still steps with
`pairStep`, whose interval join is then the faster.
-/

/-- Which positions' sets meet: each position's set numbered among the distinct sets, and a table of those that meet. -/
structure MeetTable where
  /-- Per position, the number of its set among the distinct sets. -/
  ids : Array Nat
  /-- The number of distinct sets. -/
  k : Nat
  /-- Whether distinct sets `a` and `b` meet, at `a * k + b`. -/
  meet : Array Bool

/-- The table of `sets`: the pairs of distinct sets that meet, by `meetingPairs`. -/
def MeetTable.build (sets : Array CharSet) : MeetTable :=
  let distinct := sets.toList.eraseDups
  let k := distinct.length
  { ids := sets.map distinct.idxOf
    k
    meet := (meetingPairs distinct.toArray distinct.toArray).foldl
      (fun (m : Array Bool) (a, b) => m.set! (a * k + b) true) (Array.replicate (k * k) false) }

/-- Whether the sets of positions `x` and `y` meet; false for a position the table doesn't have. -/
def MeetTable.meets (T : MeetTable) (x y : Nat) : Bool :=
  match T.ids[x]?, T.ids[y]? with
  | some a, some b => T.meet.getD (a * T.k + b) false
  | _, _ => false

/-- `pairStepSpec` with the table, for states with few edges; `pairStep` for the others. -/
def pairStepFast (A : Auto) (T : MeetTable) (p q : Option Nat) (d : Bool) : List (Option Nat × Option Nat × Bool) :=
  let es := A.out p
  let es' := A.out q
  if es.length * es'.length ≤ 1024 then
    es.flatMap fun e => es'.filterMap fun e' => if T.meets e.1 e'.1 then some (pairOf d e e') else none
  else A.pairStep p q d

/-- `search`, stepping with `next`. -/
def searchWith (A : Auto) (next : Option Nat → Option Nat → Bool → List (Option Nat × Option Nat × Bool)) :
    Nat → List (Option Nat × Option Nat × Bool) → Array Bool → Bool
  | 0, _, _ => true
  | _, [], _ => false
  | fuel + 1, (p, q, d) :: work, seen =>
    if A.endsTwo p q d then true
    else
      let (seen, work) := (next p q d).foldl (fun (seen, work) s@(p', q', d') =>
        let i := A.pairIndex p' q' d'
        if seen.getD i true then (seen, work) else (seen.set! i true, s :: work)) (seen, work)
      A.searchWith next fuel work seen

/-- Every range is written low to high and every edge leads to a position: what `ambiguousFast` needs. -/
def wellFormed (A : Auto) : Bool :=
  A.sets.all (·.all fun r => r.1 ≤ r.2) && A.first.all (·.1 < A.size) && A.follow.all (·.all (·.1 < A.size))

/-- `ambiguous`, stepping with the table (`pairStepFast`); `ambiguous` itself for an automaton not `wellFormed`. -/
def ambiguousFast (A : Auto) : Bool :=
  if A.wellFormed then
    let T := MeetTable.build A.sets
    let states := 2 * (A.size + 1) * (A.size + 1)
    A.searchWith (A.pairStepFast T) (states + 1) [(none, none, false)]
      ((Array.replicate states false).set! (A.pairIndex none none false) true)
  else A.ambiguous

/-- Every text the automaton accepts is a tag, `[A-Z][A-Za-z0-9_]*` (draft, step 6). -/
def onlyTags (A : Auto) : Bool :=
  let ident : CharSet := [(48, 57), (65, 90), (95, 95), (97, 122)]
  A.empty.isEmpty
    && A.first.all (fun (q, _) => (A.sets.getD q []).within upperSet)
    && A.follow.all (·.all fun (q, _) => (A.sets.getD q []).within ident)

end Auto

end Haus.RuleLang
