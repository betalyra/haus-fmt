import Haus.Compiled.Meter
import Haus.RuleLang.Proofs.MaskedFast
import Haus.RuleLang.Proofs.AutoFast

/-!
# Patterns: cost, automaton, width, matching (rules.md §5, §7.3, §7.5, §9.6)

A pattern is counted before it is expanded: `PFacts` gives its nodes `N`,
positions `P` and runs `R` by arithmetic (rules.md §7.3). Only when the
budget has room for `32 N + P (P + R)` is it expanded (`Core`) and its
position automaton built and checked for ambiguity, with the functions of
`Haus.RuleLang` and the theorems about them: `Core.auto` (the edges are
Glushkov's), `Core.emp` (at most one empty reading for each node) and the
masked pair search.

The search leaves behind the pairs of positions that some text reaches
together. They are the co-live graph of rules.md §7.5, and `width` is its
degeneracy plus one.

`Matcher` is the automaton as matching uses it: for each state, its targets'
runs in an interval tree, so that the targets that read a character are
found by a lookup, never by trying each edge (rules.md §9.6), and a path
keeps the tags it crossed in a list that paths share.
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Character sets -/

/-- Runs sorted, with overlapping and adjacent ones joined: the maximal runs of a set. -/
def mergeRuns (s : CharSet) : CharSet :=
  ((s.mergeSort fun a b => a.1 ≤ b.1).foldl (fun (acc : CharSet) (r : Nat × Nat) => match acc with
    | (lo, hi) :: rest => if r.1 ≤ hi + 1 then (lo, max hi r.2) :: rest else r :: acc
    | [] => [r]) []).reverse

/-- `"a".."f"` (rules.md §5.1): one character each, of one kind, in order. -/
def runOf (lo hi : String) : Option (Nat × Nat) :=
  match lo.toList, hi.toList with
  | [a], [b] =>
    let same := (isDigit a && isDigit b) || ('a' ≤ a && a ≤ 'z' && 'a' ≤ b && b ≤ 'z')
      || (isUpper a && isUpper b) || (a.toNat ≥ 128 && b.toNat ≥ 128)
    if same && a ≤ b then some (a.toNat, b.toNat) else none
  | _, _ => none

/-! ## What is counted of a pattern (rules.md §5.4, §7.2, §7.3, §9.2) -/

/-- A length that may have no bound. -/
abbrev Len := Option Nat

def Len.add : Len → Len → Len
  | some a, some b => some (sat (a + b))
  | _, _ => none
def Len.max : Len → Len → Len
  | some a, some b => some (Nat.max a b)
  | _, _ => none
def Len.min : Len → Len → Len
  | some a, some b => some (Nat.min a b)
  | some a, none | none, some a => some a
  | none, none => none
def Len.times (m : Nat) : Len → Len
  | some a => some (sat (m * a))
  | none => if m == 0 then some 0 else none
def Len.star : Len → Len
  | some 0 => some 0
  | _ => none

/-- The facts of a pattern, computed bottom up without expanding it, saturating. -/
structure PFacts where
  /-- `N`, its nodes. -/
  nodes : Nat
  /-- `P`, its positions. -/
  positions : Nat
  /-- `R`, the runs of its positions' sets. -/
  runs : Nat
  nullable : Bool
  /-- Every literal, range and character set in it holds only digits, as written. -/
  digits : Bool
  /-- The longest text it accepts. -/
  longest : Len
  /-- The bound of length first (rules.md §9.2): the longest text, or less. -/
  bound : Len
  /-- A capture or a named pattern with conditions inside. -/
  tagged : Bool
  /-- The entries of the conditions and ranges it brings with it (rules.md §7.2). -/
  condEntries : Nat
  /-- The operations it brings with it: captures, ranges, uses of named patterns with conditions. -/
  ops : Nat
  /-- Its captures and its uses of named patterns with conditions: the tags its automaton crosses. -/
  tags : Nat
  deriving Repr

/-- `P × (P + R)`: what checking a use for ambiguity costs. -/
def PFacts.pairs (f : PFacts) : Nat := f.positions * (f.positions + f.runs)

def PFacts.unit : PFacts :=
  { nodes := 0, positions := 0, runs := 0, nullable := true, digits := true, longest := some 0, bound := some 0,
    tagged := false, condEntries := 0, ops := 0, tags := 0 }

/-- For a part that isn't there, which no pattern that is read has: a node, like every other part. -/
instance : Inhabited PFacts := ⟨{ PFacts.unit with nodes := 1 }⟩

def PFacts.one (runs : Nat) (digits : Bool) : PFacts :=
  { PFacts.unit with nodes := 1, positions := 1, runs, nullable := false, digits, longest := some 1, bound := some 1 }

/-- Both parts, one after the other; the node around them is not counted. -/
def PFacts.seq (a b : PFacts) : PFacts :=
  { nodes := sat (a.nodes + b.nodes), positions := sat (a.positions + b.positions), runs := sat (a.runs + b.runs),
    nullable := a.nullable && b.nullable, digits := a.digits && b.digits, longest := a.longest.add b.longest,
    bound := a.bound.add b.bound, tagged := a.tagged || b.tagged, condEntries := sat (a.condEntries + b.condEntries),
    ops := sat (a.ops + b.ops), tags := sat (a.tags + b.tags) }

def PFacts.alt (a b : PFacts) : PFacts :=
  { a.seq b with nullable := a.nullable || b.nullable, longest := Len.max a.longest b.longest, bound := Len.max a.bound b.bound }

def PFacts.opt (a : PFacts) : PFacts := { a with nodes := sat (a.nodes + 1), nullable := true }
def PFacts.star (a : PFacts) : PFacts :=
  { a with nodes := sat (a.nodes + 1), nullable := true, longest := Len.star a.longest, bound := Len.star a.longest }

/--
`p*lo..hi`, `p*lo..` (rules.md §7.3): `m` copies, the last `m − n` in options;
or `n`, and a star of one more. `p*0` counts like `p*1`, so that every part
that is written counts at least once. Its conditions are counted as often (a
repetition has none: `scopeNode`).
-/
def PFacts.count (a : PFacts) (lo : Nat) : Option Nat → PFacts
  | some hi =>
    { a with nodes := sat (1 + max 1 hi * a.nodes + (hi - lo)), positions := sat (max 1 hi * a.positions), runs := sat (max 1 hi * a.runs),
             condEntries := sat (max 1 hi * a.condEntries),
             nullable := lo == 0 || a.nullable, longest := Len.times hi a.longest, bound := Len.times hi a.bound }
  | none =>
    { a with nodes := sat (1 + lo * a.nodes + 1 + a.nodes), positions := sat ((lo + 1) * a.positions),
             runs := sat ((lo + 1) * a.runs), condEntries := sat ((lo + 1) * a.condEntries),
             nullable := lo == 0 || a.nullable, longest := Len.star a.longest,
             bound := Len.star a.longest }

/-! ## Expanding (rules.md §5.5) -/

/-- `a b`, without the parts that read only the empty text without a tag: the same readings. -/
def seqC : Core → Core → Core
  | .eps, b => b
  | a, .eps => a
  | a, b => .seq a b

/-- The parts `cs[lo], …, cs[hi-1]` one after the other, as a balanced tree; `hi - lo` rounds are enough. -/
def seqTree (cs : Array Core) : Nat → Nat → Nat → Core
  | 0, _, _ => .eps
  | f + 1, lo, hi =>
    if hi ≤ lo then .eps
    else if hi == lo + 1 then cs[lo]!
    else let mid := (lo + hi) / 2; seqC (seqTree cs f lo mid) (seqTree cs f mid hi)

def seqsC (cs : Array Core) : Core := seqTree cs cs.size 0 cs.size

def altTree (cs : Array Core) : Nat → Nat → Nat → Core
  | 0, _, _ => .eps
  | f + 1, lo, hi =>
    if hi ≤ lo + 1 then cs[lo]!
    else
      let mid := (lo + hi) / 2
      match altTree cs f lo mid, altTree cs f mid hi with
      | .eps, .eps => .eps
      | a, b => .alt a b

def altsC (cs : Array Core) : Core := altTree cs cs.size 0 cs.size

def optC : Core → Core
  | .eps => .eps
  | a => .opt a
def starC : Core → Core
  | .eps => .eps
  | a => .star a

/-- `n` copies of `p`, halved: `p*n` has the depth of `p` and `log n` levels more; `n` rounds are enough. -/
def copiesC (p : Core) : Nat → Nat → Core
  | 0, _ => .eps
  | f + 1, n =>
    if n == 0 then .eps else if n == 1 then p
    else let h := copiesC p f (n / 2); let two := seqC h h; if n % 2 == 1 then seqC two p else two

/-- `(p (p …)?)?`, `n` copies nested in options. -/
def upToC (p : Core) : Nat → Core
  | 0 => .eps
  | 1 => optC p
  | n + 1 => optC (seqC p (upToC p n))

def countC (p : Core) (lo : Nat) (hi : Option Nat) : Core :=
  match p with
  | .eps => .eps
  | p => match hi with
    | some hi => seqC (copiesC p lo lo) (upToC p (hi - lo))
    | none => seqC (copiesC p lo lo) (starC p)

def litC (s : String) : Core := seqsC (s.toList.toArray.map fun c => .sym 0 [(c.toNat, c.toNat)])

/-! ## The automaton, ambiguity and width -/

/--
`Auto.maskedGoF` with the state it ends in: the pairs of positions found.
-/
def pairsGo (A : Auto) (C : Auto.MCtx) : Nat → Auto.MStateF → Bool × Auto.MStateF
  | 0, st => (true, st)
  | _ + 1, st@⟨_, _, _, _, [], _⟩ => (false, st)
  | fuel + 1, ⟨seenN, seenF, taken, full, (p, q) :: work, rows⟩ =>
    let rows := rows + (if p != q then 2 else 1)
    if A.stopsAtF C p q then (true, ⟨seenN, seenF, taken, full, work, rows⟩)
    else pairsGo A C fuel ((C.tgt A p).foldl (A.takeRowF C q) ⟨seenN, seenF, taken, full, work, rows⟩)

/-- The masked pair search of rules.md §9.6: whether the pattern is ambiguous, and the pairs of positions reached. -/
def pairSearch (A : Auto) : Bool × Auto.MStateF × Nat :=
  let C := Auto.mctx A
  let r := pairsGo A C ((A.size + 1) * (A.size + 1) + 2)
    ⟨Array.replicate C.n 0, Array.replicate (C.n * C.n) false, Array.replicate ((C.n + 1) * C.n) false,
     Array.replicate C.n false, [(none, none)], 0⟩
  (r.1, r.2, C.n)

theorem pairsGo_fst (A : Auto) (C : Auto.MCtx) : ∀ fuel st, (pairsGo A C fuel st).1 = (A.maskedGoF C fuel st).1
  | 0, _ => rfl
  | _ + 1, ⟨_, _, _, _, [], _⟩ => rfl
  | fuel + 1, ⟨seenN, seenF, taken, full, (p, q) :: work, rows⟩ => by
    simp only [pairsGo, Auto.maskedGoF]
    split
    · rfl
    · exact pairsGo_fst A C fuel _

/-- The verdict is that of the search proven to be the ambiguity of rules.md §5.5 (`Auto.masked`). -/
theorem pairSearch_fst (A : Auto) : (pairSearch A).1 = A.masked := by
  rw [Auto.masked_eq_fast]
  exact pairsGo_fst A _ _ _

/-- Whether `x` and `y` are different and joined, in the table `adj` of a graph on `n` vertices. -/
def joined (n : Nat) (adj : Array Bool) (x y : Nat) : Bool := x != y && adj.getD (x * n + y) false

/-- `x` is taken away: if `y` is left and its neighbour, `y` has one neighbour fewer, and goes to the bucket for that. -/
def lowerOne (n : Nat) (adj : Array Bool) (gone : Array Bool) (x : Nat) :
    Array Nat × Array (List Nat) → Nat → Array Nat × Array (List Nat)
  | (deg, buckets), y =>
    if joined n adj x y && !gone.getD y true then
      let k := deg.getD y 0 - 1
      (deg.set! y k, buckets.modify k (y :: ·))
    else (deg, buckets)

/--
The rounds of `degeneracy1`: `deg` the neighbours left of each vertex,
`buckets` the vertices waiting by that number, `gone` those taken away,
`left` how many aren't, `most` the largest number met, `b` the bucket looked
at. A round empties a place of a bucket or goes to the next one; taking a
vertex away can move `b` back by one.
-/
def peelGo (n : Nat) (adj : Array Bool) (vs : List Nat) :
    Nat → Array Nat → Array (List Nat) → Array Bool → Nat → Nat → Nat → Nat
  | 0, _, _, _, _, most, _ => most
  | fuel + 1, deg, buckets, gone, left, most, b =>
    if left == 0 then most
    else match buckets.getD b [] with
      | [] => peelGo n adj vs fuel deg buckets gone left most (b + 1)
      | x :: rest =>
        let buckets := buckets.set! b rest
        if gone.getD x true || deg.getD x 0 != b then peelGo n adj vs fuel deg buckets gone left most b
        else
          let gone := gone.set! x true
          let (deg, buckets) := vs.foldl (lowerOne n adj gone x) (deg, buckets)
          peelGo n adj vs fuel deg buckets gone (left - 1) (max most b) (b - 1)

/--
The degeneracy plus one of a graph on `n` vertices, `adj` its symmetric
table: the vertex with the fewest neighbours left is taken away again and
again; the largest number met, plus one (rules.md §7.5). Vertices wait in
buckets by their number of neighbours; one whose number has fallen since is
skipped in its old bucket.
-/
def degeneracy1 (n : Nat) (adj : Array Bool) : Nat :=
  let vs := List.range n
  let deg := (Array.range n).map fun x => vs.countP (joined n adj x)
  let buckets := vs.foldl (fun (bs : Array (List Nat)) x => bs.modify (deg.getD x 0) (x :: ·)) (Array.replicate (n + 1) [])
  peelGo n adj vs (3 * n + n * n + 2) deg buckets (Array.replicate n false) n 0 0 + 1

#guard degeneracy1 0 #[] == 1
#guard degeneracy1 3 #[true, true, false, true, true, true, false, true, true] == 2
#guard degeneracy1 4 (Array.replicate 16 true) == 4

/-! ## Matching with a lookup (rules.md §9.6) -/

/-- A balanced tree of runs in the order of their starts; `top` is the largest end in it. -/
inductive Runs where
  | leaf
  | node (l : Runs) (lo hi : Nat) (target : Nat) (tags : List Nat) (top : Nat) (r : Runs)
  deriving Inhabited

namespace Runs

def top : Runs → Nat
  | leaf => 0
  | node _ _ _ _ _ t _ => t

def toList : Runs → List (Nat × Nat × Nat × List Nat)
  | leaf => []
  | node l lo hi q g _ r => l.toList ++ (lo, hi, q, g) :: r.toList

/-- The tree of `rs[lo..hi)`; `hi - lo` rounds are enough. -/
def build (rs : Array (Nat × Nat × Nat × List Nat)) : Nat → Nat → Nat → Runs
  | 0, _, _ => leaf
  | f + 1, lo, hi =>
    if hi ≤ lo then leaf
    else
      let mid := (lo + hi) / 2
      let (a, b, q, g) := rs[mid]!
      let l := build rs f lo mid
      let r := build rs f (mid + 1) hi
      node l a b q g (max b (max l.top r.top)) r

/-- The targets whose run holds `c`, before `acc`: a part of the tree that ends below `c`, or starts above it, isn't entered. -/
def find (c : Nat) : Runs → List (Nat × List Nat) → List (Nat × List Nat)
  | leaf, acc => acc
  | node l lo hi q g t r, acc =>
    if t < c then acc
    else
      let acc := if lo ≤ c then (let acc := r.find c acc; if c ≤ hi then (q, g) :: acc else acc) else acc
      l.find c acc

/-- A tree whose runs stand in the order of their starts and whose `top`s are no smaller than any end below them. -/
def Ok : Runs → Prop
  | leaf => True
  | node l lo hi _ _ t r =>
    l.Ok ∧ r.Ok ∧ hi ≤ t ∧ (∀ x ∈ l.toList, x.1 ≤ lo ∧ x.2.1 ≤ t) ∧ (∀ x ∈ r.toList, lo ≤ x.1 ∧ x.2.1 ≤ t)

/-- The run `x` holds `c`. -/
def holds (c : Nat) (x : Nat × Nat × Nat × List Nat) : Bool := x.1 ≤ c && c ≤ x.2.1

/-- **The lookup finds exactly the targets that read `c`**: what trying every run would find, in order. -/
theorem find_eq (c : Nat) : ∀ (t : Runs), t.Ok → ∀ acc,
    t.find c acc = (t.toList.filter (holds c)).map (fun x => (x.2.2.1, x.2.2.2)) ++ acc
  | leaf, _, _ => rfl
  | node l lo hi q g t r, ⟨hl, hr, hh, h1, h2⟩, acc => by
    simp only [find, toList, List.filter_append, List.filter_cons, List.map_append, List.append_assoc]
    split
    · next ht =>
      have e1 : l.toList.filter (holds c) = [] := List.filter_eq_nil_iff.mpr fun x hx => by
        have := (h1 x hx).2; simp [holds]; omega
      have e2 : r.toList.filter (holds c) = [] := List.filter_eq_nil_iff.mpr fun x hx => by
        have := (h2 x hx).2; simp [holds]; omega
      have e3 : holds c (lo, hi, q, g) = false := by simp [holds]; omega
      simp [e1, e2, e3]
    · rw [find_eq c l hl]
      congr 1
      split
      · next hlo =>
        rw [find_eq c r hr]
        by_cases hc : c ≤ hi <;> simp [holds, hlo, hc]
      · next hlo =>
        have e2 : r.toList.filter (holds c) = [] := List.filter_eq_nil_iff.mpr fun x hx => by
          have := (h2 x hx).1; simp [holds]; omega
        simp [e2, holds, hlo]

end Runs

/-- The targets of a state as runs, sorted by their starts. -/
def runsOf (A : Auto) (out : List (Nat × List Nat)) : Runs :=
  let rs := (out.flatMap fun (q, g) => (A.sets.getD q []).map fun (lo, hi) => (lo, hi, q, g))
  let rs := (rs.mergeSort fun a b => a.1 ≤ b.1).toArray
  Runs.build rs rs.size 0 rs.size

/-- The automaton as matching uses it. State 0 is the start, `p + 1` position `p`. -/
structure Matcher where
  /-- Per state its targets' runs, made when first needed; states with the same targets share them. -/
  next : Array (Thunk Runs)
  /-- Per state, the tags crossed at the end of the text, if it is final. -/
  final : Array (Option (List Nat))
  tags : Nat
  deriving Inhabited

/-- The next state's runs: those made for a state with the same targets, or new ones. -/
def Matcher.share (A : Auto) (st : Std.HashMap (List (Nat × List Nat)) (Thunk Runs) × Array (Thunk Runs)) (s : Nat) :
    Std.HashMap (List (Nat × List Nat)) (Thunk Runs) × Array (Thunk Runs) :=
  let (shared, next) := st
  let out := A.out (Auto.unNum s)
  match shared.get? out with
  | some r => (shared, next.push r)
  | none =>
    let r := Thunk.mk fun _ => runsOf A out
    (shared.insert out r, next.push r)

def Matcher.make (A : Auto) (tags : Nat) : Matcher :=
  { next := ((List.range (A.size + 1)).foldl (Matcher.share A) ({}, Array.mkEmpty (A.size + 1))).2
    final := (Array.range (A.size + 1)).map fun s => (A.finals (Auto.unNum s)).head?
    tags }

namespace Matcher

/-- The tags crossed on a path, with their offsets, the last first; paths share what they have in common. -/
abbrev Trail := List (Nat × Nat)

def cross (trail : Trail) (tags : List Nat) (i : Nat) : Trail := tags.foldl (fun t g => (g, i) :: t) trail

/--
One character: each live state looks up its targets that read it. In an
unambiguous pattern no two paths enter one state, so none is tested for it
(rules.md §9.6).
-/
def step (m : Matcher) (c : Nat) (i : Nat) (live : List (Nat × Trail)) : List (Nat × Trail) :=
  live.foldl (fun acc (s, trail) =>
    ((m.next.getD s (Thunk.pure .leaf)).get.find c []).foldl (fun acc (q, g) => (q + 1, cross trail g i) :: acc) acc) []

/--
The rest of the text, from offset `i`, and the steps taken with the `n`
before: one for each live state looked up and one for each target entered
(rules.md §7.5). It stops as soon as no state is live.
-/
def go (m : Matcher) : List Char → Nat → List (Nat × Trail) → Nat → Option Trail × Nat
  | [], i, live, n => (live.findSome? fun (s, trail) => (m.final.getD s none).map fun g => cross trail g i, n)
  | c :: w, i, live, n =>
    let next := m.step c.toNat i live
    let n := n + live.length + next.length
    match next with
    | [] => (none, n)
    | next => m.go w (i + 1) next n

/--
**The match**: the text read once; the offset of each tag on its one path,
or none if the text isn't accepted; and the steps taken.
-/
def run (m : Matcher) (w : List Char) : Option (Array (Option Nat)) × Nat :=
  let (r, n) := m.go w 0 [(0, [])] 0
  (r.map fun trail =>
    trail.foldl (fun (a : Array (Option Nat)) (g, i) => a.set! g (some i)) (Array.replicate (2 * m.tags) none), n)

end Matcher

end Haus.Compiled
