import Haus.Compiled.Types
import Haus.Compiled.Program

/-!
# Loading the rules of a file (rules.md §8)

`loadRules` checks a file's character sets, functions, named patterns and
types with rules, in source order, each in the steps of rules.md §8.2, and
gives each rule in the form a value is checked with (`TRule`): programs of
operations and matchers, made ready.

Within a definition every step runs over the whole of it before the next:
place; scope and kinds; sizes, where everything the definition costs is
charged before it is done (rules.md §7.2, §7.3), and its programs are
compiled; intervals, whose first error `Prog.unfit` has kept; patterns; and
the examples.
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## What a loaded rule is -/

/-- An operation and where its value goes. -/
structure ROp where
  dst : Nat
  op : Op
  deriving Repr, Inhabited

/-- A condition: the operations it needs that none before it made, in order, and the value that decides. -/
structure RCond where
  ops : Array ROp
  root : Nat
  /-- The `Float32` and `Float64` arguments it names: a NaN fails it (rules.md §6.6). -/
  floats : Array Nat := #[]
  msg : Option String
  deriving Inhabited

/-- Where a capture's text or number goes: its tag, whether it is an integer, and its value's place. -/
structure RCap where
  tag : Nat
  int : Bool
  dst : Nat
  deriving Repr, Inhabited

/-- What is checked after a match, in post-order (rules.md §9.2). -/
inductive RCheck where
  | range (tag : Nat) (lo hi : Int)
  | conds (tag : Nat) (caps : Array RCap) (conds : Array RCond)
  deriving Inhabited

/-- `s is p`. -/
structure RIs where
  arg : Nat
  matcher : Matcher
  bound : Option Nat
  checks : Array RCheck
  caps : Array RCap
  msg : Option String
  deriving Inhabited

inductive RItem where
  | is (i : RIs)
  | expr (c : RCond)
  deriving Inhabited

mutual
/--
What a binder takes of a value's arguments: the places of the names that a
condition reads, and whether it reads their characters (`Bound.reads`); and
the nested binders.
-/
inductive Take where
  | name (dst : Nat) (reads : Bool)
  | nest (t : Takes)
inductive Takes where
  | nil
  | cons (i : Nat) (t : Take) (rest : Takes)
end

instance : Inhabited Take := ⟨.name 0 false⟩
instance : Inhabited Takes := ⟨.nil⟩

/-- A clause: the values it starts with (the literals in their places), what its binder takes, and its conditions. -/
structure RClause where
  init : Array V := #[]
  takes : Takes := .nil
  items : Array RItem := #[]
  /-- The operations of its program (rules.md §7.4). -/
  ops : Nat := 0
  /-- How many names its binder binds. -/
  names : Nat := 0
  deriving Inhabited

/-- An argument a case clause binds: its place, the types whose nested binders lead to it, and the steps the clause takes for each of its characters. -/
structure ArgSteps where
  tag : String
  path : List Nat
  /-- The definitions of the nested binders on the way, the outermost first; none for `std/uuid`'s `Uuid`. -/
  through : List (Option Nat)
  steps : Nat
  /-- Those of every rule that reads it (rules.md §7.5), known once all files are read. -/
  total : Nat := 0
  deriving Repr, Inhabited

/-- A use of a pattern (rules.md §7.3), as the compile report has it. -/
structure Use where
  nodes : Nat
  positions : Nat
  runs : Nat
  width : Nat
  deriving Repr, Inhabited

/-- A type's rule, loaded. -/
structure TRule where
  d : Nat
  tag : Option RClause := none
  /-- The steps for each character of the tag, in its tag clause. -/
  tagSteps : Nat := 0
  cases : Std.HashMap String RClause := {}
  /-- The operations of its longest clause (rules.md §7.4): each is limited on its own. -/
  ops : Nat := 0
  args : Array ArgSteps := #[]
  /-- The places of its case clauses, by their tags. -/
  offs : Std.HashMap String Nat := {}
  uses : Array Use := #[]
  /-- The sets of its file, by the numbers its operations use. -/
  sets : Array PSet := #[]
  deriving Inhabited

/-! ## Limits (rules.md §7.1) -/

/-- The operations of a tag clause and of a case clause, each on its own (rules.md §7.4). -/
def maxTagOps : Nat := 32
def maxCaseOps : Nat := 96
def maxOps (isTag : Bool) : Nat := if isTag then maxTagOps else maxCaseOps
def maxSteps : Nat := 64
def maxDigits : Nat := 18
def maxTextLength : Nat := 512

def tooLarge {σ α : Type} (unit off : Nat) (reason : String) : M σ α := throw { code := .ruleTooLarge, reason, unit, off }

/-! ## Texts (rules.md §4.1) -/

/-- A text holds no control character, no bidirectional control, neither U+2028 nor U+2029. -/
def textOk (s : String) : Bool := s.toList.all fun c => !(isRawControl c || isBidi c || isLineSep c)

def textsOk (ts : Array String) (unit off : Nat) : RM Unit := do
  for t in ts do
    tick t.length
    need (textOk t) unit off "a text with a control or bidirectional character, U+2028 or U+2029"

def textsShort (ts : Array String) (unit off : Nat) : RM Unit := do
  for t in ts do
    if t.length > maxTextLength then tooLarge unit off s!"a text of more than {maxTextLength} characters"

/-! ## Patterns: scope and kinds -/

/-- An end of a capture's range, resolved. -/
structure End where
  body : Array RNode
  free : Array Bool
  weight : Nat
  deriving Inhabited

/-- A capture written in a pattern. -/
structure Cap where
  name : String
  node : Nat
  /-- It may be absent: it stands in an option or an alternative of the pattern (rules.md §5.4). -/
  present : Bool
  range : Option (End × End)
  /-- The longest text of an integer capture is over 18 characters. -/
  long : Bool := false
  deriving Inhabited

/-- A condition of a named pattern: its slots are the pattern's captures. -/
structure PCond where
  body : Array RNode
  free : Array Bool
  root : Nat := 0
  msg : Option String
  deriving Inhabited

/-- A check after a match, before it is part of a clause's program. -/
inductive PCheck where
  | range (tag : Nat) (lo hi : Int)
  /-- A use of a named pattern with conditions: its captures (their tags, and the interval of an integer one). -/
  | conds (tag : Nat) (caps : Array (Nat × Option Iv)) (conds : Array PCond)
  deriving Inhabited

/-- The operations of a check (rules.md §7.4), but for those of its conditions. -/
def PCheck.ops : PCheck → Nat
  | .range _ _ _ => 1
  | .conds _ caps _ => 1 + caps.size

def PCheck.shift (n : Nat) : PCheck → PCheck
  | .range t lo hi => .range (t + n) lo hi
  | .conds t caps cs => .conds (t + n) (caps.map fun (t, iv) => (t + n, iv)) cs

/-- A named pattern, as a use of it needs it. -/
structure PDef where
  facts : PFacts
  core : Core
  checks : Array PCheck
  deriving Inhabited

inductive Entry where
  | chars (s : CharSet) (runs : Nat) (digits : Bool)
  | pat (p : Nat)
  deriving Inhabited

/-- The definitions of a file before the one being loaded. -/
structure Env where
  unit : Nat
  names : Std.HashMap String Entry := {}
  fns : Std.HashMap String Nat := {}
  pats : Array PDef := #[]

def charsEntry (s : CharSet) : Entry := .chars s s.length (s.all fun r => 48 ≤ r.1 && r.2 ≤ 57)

def Env.find? (env : Env) (n : String) : Option Entry :=
  match builtinClass? n with
  | some s => some (charsEntry s)
  | none => env.names.get? n

/--
The facts of a node, from those of the nodes before it (rules.md §7.3). A
name that isn't defined and a part that isn't there count nothing:
`scopeNode` rejects the one, and the reader never writes the other.
-/
def nodeFacts (env : Env) (facts : Array PFacts) : PNode → PFacts
  | .lit s =>
    let n := s.length
    { PFacts.unit with nodes := sat (1 + n), positions := sat n, runs := sat n, nullable := n == 0,
                       digits := s.toList.all isDigit, longest := some n, bound := some n }
  | .range a b => PFacts.one 1 ((runOf a b).any fun (x, y) => 48 ≤ x && y ≤ 57)
  | .name n => match env.find? n with
    | some (.chars _ runs digits) => PFacts.one (sat runs) digits
    | some (.pat q) => env.pats[q]!.facts
    | none => default
  | .group a => facts[a]!
  | .opt a => facts[a]!.opt
  | .star a => facts[a]!.star
  | .count a lo hi => facts[a]!.count lo hi
  | .seq as =>
    let f := as.foldl (fun (f : PFacts) a => f.seq facts[a]!) PFacts.unit
    { f with nodes := sat (f.nodes + 1) }
  | .alt as =>
    let f : PFacts := match as.toList with
      | [] => default
      | a :: as => as.foldl (fun (f : PFacts) a => f.alt facts[a]!) facts[a]!
    { f with nodes := sat (f.nodes + 1) }
  | .cap _ a r =>
    let f := facts[a]!
    { f with nodes := sat (f.nodes + 1), tagged := true, tags := sat (f.tags + 1),
             ops := sat (f.ops + 1 + (if r.isSome then 1 else 0)) }

/--
Scope and kinds of the node `i`: `rep` and `opt` say whether it stands in a
repetition, and in an option or alternative; `facts` are those of the nodes
before it. The captures and the names bound, those of the node added.
-/
def scopeNode (env : Env) (rep opt : Array Bool) (off : Nat) (facts : Array PFacts) (caps : Array Cap)
    (bound : Std.HashSet String) (i : Nat) (n : PNode) : RM (Array Cap × Std.HashSet String) := do
  let bad {α : Type} (reason : String) : RM α := badRule env.unit off reason
  let need (b : Bool) (reason : String) : RM Unit := if b then pure () else bad reason
  match n with
  | .lit s => tick s.length; return (caps, bound)
  | .range a b =>
    need (runOf a b).isSome s!"\"{msgText a}\"..\"{msgText b}\" is not a range of one kind, in order"
    return (caps, bound)
  | .name n => match env.find? n with
    | some (.chars _ _ _) => return (caps, bound)
    | some (.pat q) =>
      need (!(rep[i]! && env.pats[q]!.facts.tagged)) s!"{n} has captures or conditions and stands in a repetition"
      return (caps, bound)
    | none => bad s!"{n} is no character set or pattern defined before"
  | .group _ | .opt _ | .star _ | .seq _ | .alt _ => return (caps, bound)
  | .count _ lo hi =>
    need (hi.all (lo ≤ ·)) "a count whose end is below its start"
    return (caps, bound)
  | .cap x a r =>
    need (!rep[i]!) s!"the capture {x} stands in a repetition"
    need (!bound.contains x) s!"{x} is bound twice"
    let bound := bound.insert x
    let f := facts[a]!
    let range ← match r with
      | none => pure none
      | some (lo, hi) => do
        need f.digits s!"the integer capture {x} reads more than digits"
        need (!f.nullable) s!"the integer capture {x} can be empty"
        let one (e : Exp) : RM End := do
          let (body, weight) ← resolveExp { slots := {}, fns := env.fns } e env.unit off
          let (k, free) ← kindOf body #[] env.unit off
          need (k == .int) s!"the range of {x} isn't two integers"
          return { body, free, weight }
        let lo ← one lo
        let hi ← one hi
        pure (some (lo, hi))
    let long := r.isSome && !(f.longest.any (· ≤ maxDigits))
    return (caps.push { name := x, node := i, present := !opt[i]!, range, long }, bound)

/-- From the whole to its parts: the nodes that stand in a repetition, and those in an option or alternative. -/
def scopeMarks (p : Pat) : RM (Array Bool × Array Bool) := do
  let mut rep : Array Bool := Array.replicate p.size false
  let mut opt : Array Bool := Array.replicate p.size false
  for k in [0:p.size] do
    tick
    let i := p.size - 1 - k
    let r := rep[i]!
    let o := opt[i]!
    let mark (st : Array Bool × Array Bool) (a : Nat) (r o : Bool) : Array Bool × Array Bool := (st.1.set! a r, st.2.set! a o)
    (rep, opt) := match p[i]! with
      | .lit _ | .range _ _ | .name _ => (rep, opt)
      | .group a | .cap _ a _ => mark (rep, opt) a r o
      | .opt a => mark (rep, opt) a r true
      | .star a | .count a _ _ => mark (rep, opt) a true true
      | .seq as => as.foldl (fun st a => mark st a r o) (rep, opt)
      | .alt as => as.foldl (fun st a => mark st a r true) (rep, opt)
  return (rep, opt)

/--
Scope and kinds of a pattern (rules.md §8.2): its names, ranges, counts and
captures, `bound` the names bound before. The facts of each of its nodes,
its captures in source order, and the set of names bound after it.
-/
def scopePat (env : Env) (p : Pat) (bound : Std.HashSet String) (off : Nat) : RM (Array PFacts × Array Cap × Std.HashSet String) := do
  let (rep, opt) ← scopeMarks p
  go rep opt p.toList 0 (Array.mkEmpty p.size) #[] bound
where
  /-- The nodes from `i` on, in order. -/
  go (rep opt : Array Bool) : List PNode → Nat → Array PFacts → Array Cap → Std.HashSet String →
      RM (Array PFacts × Array Cap × Std.HashSet String)
    | [], _, facts, caps, bound => return (facts, caps, bound)
    | n :: ns, i, facts, caps, bound => do
      tick
      let (caps, bound) ← scopeNode env rep opt off facts caps bound i n
      let f := nodeFacts env facts n
      go rep opt ns (i + 1) (facts.push f) caps bound

/-! ## Patterns: sizes and expansion -/

/--
What a use of a pattern costs (rules.md §7.2, §7.3), charged before anything
is built: its nodes, its positions against its runs, the conditions and
ranges of the named patterns in it, and its own ranges, whose values are
worked out. The ranges, the first integer that doesn't fit, and the entries
of its own ranges.
-/
def sizePat (env : Env) (f : PFacts) (caps : Array Cap) (off : Nat) : RM (Array (Option (Int × Int)) × Option String × Nat) := do
  if caps.any (·.long) then tooLarge env.unit off s!"an integer capture of more than {maxDigits} digits"
  charge (f.nodes + f.condEntries) env.unit off
  chargePairs f.pairs env.unit off
  -- Its core is made of the nodes charged here, when the whole needs them.
  tick f.nodes
  let mut out : Array (Option (Int × Int)) := Array.mkEmpty caps.size
  let mut unfit : Option String := none
  let before := (← get).entries
  for c in caps do
    match c.range with
    | none => out := out.push none
    | some (lo, hi) =>
      let (a, e) ← constant lo.body lo.free lo.weight env.unit off
      let (b, e') ← constant hi.body hi.free hi.weight env.unit off
      unfit := unfit <|> e <|> e'
      match a, b with
      | some a, some b =>
        if a > b then unfit := unfit <|> some s!"the range of {c.name} is empty"
        out := out.push (some (a, b))
      | _, _ => unfit := unfit <|> some s!"the range of {c.name} is not constant"; out := out.push (some (0, 0))
  return (out, unfit, (← get).entries - before)

/-- A named pattern's core for a use of it: its tags numbered from `n`. -/
def shiftTags (n : Nat) : Core → Core
  | .eps => .eps
  | .sym i s => .sym i s
  | .seq a b => .seq (shiftTags n a) (shiftTags n b)
  | .alt a b => .alt (shiftTags n a) (shiftTags n b)
  | .opt a => .opt (shiftTags n a)
  | .star a => .star (shiftTags n a)
  | .tag k a => .tag (k + n) (shiftTags n a)

/-- An expanded pattern: its core, the checks after a match in post-order, and the tag of each capture written in it. -/
structure Built where
  core : Core
  checks : Array PCheck
  caps : Array Nat
  tags : Nat
  deriving Inhabited

/-- The core of a node, from those of the nodes before it (rules.md §5.5); `t` is the first tag it may use. -/
def nodeCore (env : Env) (cores : Array Core) (t : Nat) : PNode → Core
  | .lit s => litC s
  | .range a b => .sym 0 [(runOf a b).getD (0, 0)]
  | .name n => match env.find? n with
    | some (.chars s _ _) => .sym 0 s
    | some (.pat q) => let P := env.pats[q]!; if t == 0 then P.core else shiftTags t P.core
    | none => .eps
  | .group a => cores[a]!
  | .opt a => optC cores[a]!
  | .star a => starC cores[a]!
  | .count a lo hi => countC cores[a]! lo hi
  | .seq as => seqsC (as.map fun a => cores[a]!)
  | .alt as => altsC (as.map fun a => cores[a]!)
  | .cap _ a _ => .tag t cores[a]!

/-- The next free tag, the checks after a match and the tags of the captures, those of a node added. -/
def buildNode (env : Env) (ranges : Array (Option (Int × Int))) (next : Nat) (checks : Array PCheck) (caps : Array Nat) :
    PNode → RM (Nat × Array PCheck × Array Nat)
  | .lit s => do tick s.length; return (next, checks, caps)
  | .name n => match env.find? n with
    | some (.pat q) => do
      let P := env.pats[q]!
      tick
      return (next + P.facts.tags, checks ++ P.checks.map (·.shift next), caps)
    | _ => return (next, checks, caps)
  | .cap _ _ _ => do
    let checks := match ranges.getD caps.size none with
      | some (lo, hi) => checks.push (.range next lo hi)
      | none => checks
    return (next + 1, checks, caps.push next)
  | _ => return (next, checks, caps)

/-- Expands a pattern (rules.md §5.5), its cost charged before, its tags numbered from `first`. -/
def buildPat (env : Env) (p : Pat) (ranges : Array (Option (Int × Int))) (first : Nat := 0) : RM Built :=
  go p.toList (Array.mkEmpty p.size) first #[] #[]
where
  /-- The nodes in order; `next` is the next free tag. -/
  go : List PNode → Array Core → Nat → Array PCheck → Array Nat → RM Built
    | [], cores, next, checks, caps => return { core := cores.back!, checks, caps, tags := next }
    | n :: ns, cores, next, checks, caps => do
      tick
      let c := nodeCore env cores next n
      let (next, checks, caps) ← buildNode env ranges next checks caps n
      go ns (cores.push c) next checks caps

/-! ### Only what the whole needs

A `p*0` is the empty text, and counts as one node whatever `p` is (rules.md
§7.3), so nothing pays for `p`: `("a"*0..99999999999)*0` costs next to nothing.
The compiled code makes the core of a node only when the whole needs it, and a
`p*0` needs none; `buildPat_eq_later`: the same core, checks and tags. The nodes
that are made are those that were charged, whose steps `sizePat` counts. -/

/-- `nodeCore`, made when it is needed. -/
def nodeLater (env : Env) (cores : Array (Thunk Core)) (t : Nat) : PNode → Thunk Core
  | .lit s => Thunk.mk fun _ => litC s
  | .range a b => Thunk.mk fun _ => .sym 0 [(runOf a b).getD (0, 0)]
  | .name n => Thunk.mk fun _ => nodeCore env #[] t (.name n)
  | .group a => cores[a]!
  | .opt a => let c := cores[a]!; Thunk.mk fun _ => optC c.get
  | .star a => let c := cores[a]!; Thunk.mk fun _ => starC c.get
  | .count a lo hi =>
    if lo == 0 && hi == some 0 then Thunk.pure .eps
    else let c := cores[a]!; Thunk.mk fun _ => countC c.get lo hi
  | .seq as => let cs := as.map fun a => cores[a]!; Thunk.mk fun _ => seqsC (cs.map Thunk.get)
  | .alt as => let cs := as.map fun a => cores[a]!; Thunk.mk fun _ => altsC (cs.map Thunk.get)
  | .cap _ a _ => let c := cores[a]!; Thunk.mk fun _ => .tag t c.get

def buildLaterGo (env : Env) (ranges : Array (Option (Int × Int))) : List PNode → Array (Thunk Core) → Nat → Array PCheck → Array Nat → RM Built
  | [], cores, next, checks, caps => return { core := cores.back!.get, checks, caps, tags := next }
  | n :: ns, cores, next, checks, caps => do
    tick
    let c := nodeLater env cores next n
    let (next, checks, caps) ← buildNode env ranges next checks caps n
    buildLaterGo env ranges ns (cores.push c) next checks caps

def buildPatLater (env : Env) (p : Pat) (ranges : Array (Option (Int × Int))) (first : Nat := 0) : RM Built :=
  buildLaterGo env ranges p.toList (Array.mkEmpty p.size) first #[] #[]

theorem get_later (cores : Array (Thunk Core)) (a : Nat) : (cores[a]!).get = (cores.map Thunk.get)[a]! := by
  by_cases h : a < cores.size
  · rw [getElem!_pos cores a h, getElem!_pos (cores.map Thunk.get) a (by simpa using h)]; simp
  · rw [getElem!_neg cores a h, getElem!_neg (cores.map Thunk.get) a (by simpa using h)]; rfl

theorem countC_zero (c : Core) : countC c 0 (some 0) = .eps := by cases c <;> rfl

theorem nodeLater_get (env : Env) (cores : Array (Thunk Core)) (t : Nat) (n : PNode) : (nodeLater env cores t n).get = nodeCore env (cores.map Thunk.get) t n := by
  cases n with
  | lit | range | name => rfl
  | group a => exact get_later cores a
  | opt a => exact congrArg optC (get_later cores a)
  | star a => exact congrArg starC (get_later cores a)
  | cap x a r => exact congrArg (Core.tag t) (get_later cores a)
  | count a lo hi =>
    simp only [nodeLater, nodeCore]
    split
    · next h =>
      simp only [Bool.and_eq_true, beq_iff_eq] at h
      obtain ⟨rfl, rfl⟩ := h
      exact (countC_zero _).symm
    · exact congrArg (countC · lo hi) (get_later cores a)
  | seq as =>
    show seqsC ((as.map fun a => cores[a]!).map Thunk.get) = _
    rw [Array.map_map]; exact congrArg seqsC (Array.map_congr_left fun a _ => get_later cores a)
  | alt as =>
    show altsC ((as.map fun a => cores[a]!).map Thunk.get) = _
    rw [Array.map_map]; exact congrArg altsC (Array.map_congr_left fun a _ => get_later cores a)

theorem buildLaterGo_eq (env : Env) (ranges : Array (Option (Int × Int))) : ∀ (ns : List PNode) (cores : Array (Thunk Core)) (next : Nat) (checks : Array PCheck) (caps : Array Nat),
    buildLaterGo env ranges ns cores next checks caps = buildPat.go env ranges ns (cores.map Thunk.get) next checks caps
  | [], cores, next, checks, caps => by
    simp only [buildLaterGo, buildPat.go, Array.back!, get_later, Array.size_map]
  | n :: ns, cores, next, checks, caps => by
    simp only [buildLaterGo, buildPat.go, buildLaterGo_eq env ranges ns, Array.map_push, nodeLater_get]

@[csimp] theorem buildPat_eq_later : @buildPat = @buildPatLater := by
  funext env p ranges first
  simp only [buildPat, buildPatLater, buildLaterGo_eq]
  simp

/-- The tags of a pattern, in order, before `acc`. -/
def tagList : Core → List Nat → List Nat
  | .eps, acc | .sym _ _, acc => acc
  | .seq a b, acc | .alt a b, acc => tagList a (tagList b acc)
  | .opt a, acc | .star a, acc => tagList a acc
  | .tag k a, acc => k :: tagList a acc

/-- Every tag once, and below `n`: one pass with a table. -/
def tagsOkB (e : Core) (n : Nat) : Bool :=
  ((tagList e []).foldl (fun (a : Array Bool × Bool) t => (a.1.set! t true, a.2 && t < n && !(a.1.getD t true)))
    (Array.replicate n false, true)).2

/--
The automaton of an expanded pattern, and its width; `.error true` for an
ambiguous one (rules.md §5.5, §9.6). The pattern's well-formedness, which
the theorems about the automaton ask for (no tag in a repetition, every set
a list of proper runs with a character in it, sorted and apart, every tag
once and below the number of tags), is checked here, in linear time; `.error false`, which
never comes, would say that it isn't.
-/
def patAuto (B : Built) : Except Bool (Auto × Nat) :=
  if B.core.emp.isNone then .error true
  else
    let A := B.core.auto
    if !(B.core.starsUntaggedB && (B.core.setsOkB && B.core.sets.all Auto.sortedB) && tagsOkB B.core B.tags) then .error false
    else
      let r := pairSearch A
      if r.1 then .error true else .ok (A, degeneracy1 r.2.2 r.2.1.seenF)

/-- `patAuto` while loading: its work is that of rules.md §9.6 on rows, in words of 64 bits. -/
def autoOf (B : Built) (unit off : Nat) : RM (Auto × Nat) := do
  match patAuto B with
  | .ok r => tick ((r.1.size + 1) * (r.1.size + 1)); return r
  | .error true => badRule unit off "the pattern is ambiguous: some text has two readings"
  | .error false => throw { code := .outOfFuel, reason := "a pattern that isn't well formed", unit, off }

/-! ## The program of a clause -/

/-- A clause's program while it is compiled. -/
structure CSt where
  P : Prog := {}
  /-- The next number of a capture: each use of a pattern has its own. -/
  caps : Nat := 0
  /-- The operations found so far, and whether each value is one of them. -/
  seen : Array Bool := #[]
  ops : Nat := 0
  steps : Std.HashMap Nat Nat := {}

abbrev Root := Array Nat × Nat

/-- The steps for each character of the arguments, with those of the value `v` (rules.md §7.5). -/
def addReads (P : Prog) (steps : Std.HashMap Nat Nat) (v : Nat) : Std.HashMap Nat Nat :=
  match P.vals[v]!.key with
  | .op o => (o.reads fun a => P.vals[a]!.origin).foldl (fun s a => s.insert a (s.getD a 0 + o.perChar)) steps
  | _ => steps

/-- `seen` for a program of `n` values: a value made since isn't needed yet. -/
def growSeen (seen : Array Bool) (n : Nat) : Array Bool := (List.range (n - seen.size)).foldl (fun s _ => s.push false) seen

/-- What the values `vs` count as operations (rules.md §7.4). -/
def Prog.weight (P : Prog) (vs : List Nat) : Nat := (vs.map fun v => (opAt P.vals v).weight).sum

/-- The values a condition's root needs that nothing before it did: counted, and what they read added up. -/
def CSt.root (c : CSt) (r : Nat) : RM (Root × CSt) := do
  let { P, caps, seen, ops, steps } := c
  let (found, seen) ← segment P (growSeen seen P.vals.size) r
  let steps := found.foldl (addReads P) steps
  return ((found, r), { P, caps, seen, ops := ops + P.weight found.toList, steps })

/-- A named pattern's conditions, for one use of it: its captures are new values. -/
structure UseConds where
  tag : Nat
  caps : Array (Nat × Bool × Nat)
  conds : Array (Root × Option String)
  deriving Inhabited

inductive UCheck where
  | range (tag : Nat) (lo hi : Int)
  | conds (u : UseConds)
  deriving Inhabited

/-- The value of a new capture. -/
def CSt.cap (c : CSt) (iv : Option Iv) (origin : Option Nat) : Nat × CSt :=
  let { P, caps, seen, ops, steps } := c
  let (v, P) := P.add { key := .cap caps, iv, origin := if iv.isSome then none else origin }
  (v, { P, caps := caps + 1, seen, ops, steps })

/-- New captures, with the interval of each integer one: their values after `vs`. -/
def CSt.addCaps (origin : Option Nat) : List (Option Iv) → CSt → Array Nat → Array Nat × CSt
  | [], c, vs => (vs, c)
  | iv :: ivs, c, vs => let (v, c) := c.cap iv origin; c.addCaps origin ivs (vs.push v)

/-- The conditions of one use of a named pattern, compiled; `slots` are the values of its captures. -/
def useConds (slots : Array Nat) (unit off : Nat) : List PCond → CSt → Calls → Array (Root × Option String) →
    RM (Array (Root × Option String) × CSt)
  | [], c, _, roots => return (roots, c)
  | pc :: pcs, c, calls, roots => do
    let { P, caps, seen, ops, steps } := c
    let (r, P, calls) ← valueOf P calls pc.body pc.free slots unit off (counted := false)
    let (root, c) ← CSt.root { P, caps, seen, ops, steps } r
    useConds slots unit off pcs c calls (roots.push (root, pc.msg))

/-- The checks of a use, their conditions compiled into the clause's program; their entries are the use's, charged before. -/
def useChecks (origin : Option Nat) (unit off : Nat) : List PCheck → CSt → Array UCheck → RM (Array UCheck × CSt)
  | [], c, out => return (out, c)
  | .range t lo hi :: chs, c, out => do
    tick
    useChecks origin unit off chs c (out.push (.range t lo hi))
  | .conds t caps conds :: chs, c, out => do
    tick
    let (slots, c) := c.addCaps origin (caps.toList.map (·.2)) #[]
    let (roots, c) ← useConds slots unit off conds.toList c {} #[]
    let own := (caps.zip slots).map fun ((tag, iv), v) => (tag, iv.isSome, v)
    useChecks origin unit off chs c (out.push (.conds { tag := t, caps := own, conds := roots }))

/-- What a clause's items are before the values are renumbered. -/
inductive CItem' where
  | is (arg : Nat) (built : Built) (bound : Option Nat) (checks : Array UCheck) (caps : Array (Nat × Bool × Nat)) (msg : Option String)
  | expr (root : Root) (floats : Array Nat) (msg : Option String)

/-- The values a clause needs so far: the place of each, and what each place starts with. -/
structure Placed where
  place : Std.HashMap Nat Nat := {}
  init : Array V := #[]
  deriving Inhabited

/-- The place of a value. -/
def Placed.at (p : Placed) (v : Nat) : Nat := p.place.getD v 0

/-- A place for the value `v`, if it has none: it starts with the value of a literal. -/
def Placed.put (vals : Array VInfo) (p : Placed) (v : Nat) : Placed :=
  if p.place.contains v then p
  else { place := p.place.insert v p.init.size, init := p.init.push (vals[v]!.const.getD .absent) }

/-- The operation `v` renumbered, after `ops`; none for one that is worked out when the schema is loaded. -/
def Placed.op (vals : Array VInfo) (st : Placed × Array ROp) (v : Nat) : Placed × Array ROp :=
  if vals[v]!.const.isSome then st
  else match vals[v]!.key with
    | .op o =>
      let p := (o.operands.foldl (Placed.put vals) st.1).put vals v
      (p, st.2.push { dst := p.at v, op := o.map p.at })
    | _ => st

/-- A condition renumbered. -/
def Placed.cond (vals : Array VInfo) (p : Placed) (r : Root) (msg : Option String) (floats : Array Nat) : Placed × RCond :=
  let (p, ops) := r.1.foldl (Placed.op vals) (p.put vals r.2, #[])
  (p, { ops, root := p.at r.2, msg, floats := floats.map p.at })

/-- The conditions of a named pattern renumbered. -/
def Placed.conds (vals : Array VInfo) (p : Placed) (cs : Array (Root × Option String)) : Placed × Array RCond :=
  cs.foldl (fun (p, out) (r, msg) => let (p, rc) := p.cond vals r msg #[]; (p, out.push rc)) (p, #[])

/-- Captures renumbered. -/
def Placed.caps (vals : Array VInfo) (p : Placed) (cs : Array (Nat × Bool × Nat)) : Placed × Array RCap :=
  let p := cs.foldl (fun p (_, _, v) => p.put vals v) p
  (p, cs.map fun (tag, int, v) => { tag, int, dst := p.at v })

/-- A check of a match renumbered. -/
def Placed.check (vals : Array VInfo) (st : Placed × Array RCheck) : UCheck → Placed × Array RCheck
  | .range t lo hi => (st.1, st.2.push (.range t lo hi))
  | .conds u =>
    let (p, caps) := st.1.caps vals u.caps
    let (p, conds) := p.conds vals u.conds
    (p, st.2.push (.conds u.tag caps conds))

/-- A condition of a clause renumbered: a match takes the next of the matchers. -/
def Placed.item (vals : Array VInfo) (st : Placed × List Matcher × Array RItem) : CItem' → Placed × List Matcher × Array RItem
  | .expr r floats msg =>
    let (p, rc) := st.1.cond vals r msg floats
    (p, st.2.1, st.2.2.push (.expr rc))
  | .is arg _ bound checks caps msg =>
    let (p, cs) := checks.foldl (Placed.check vals) (st.1, #[])
    let (p, caps) := p.caps vals caps
    (p, st.2.1.tail, st.2.2.push (.is { arg := p.at arg, matcher := st.2.1.headD default, bound, checks := cs, caps, msg }))

/-- The places a condition reads, marked: those of its operands, of its value and of the floats it names. -/
def RCond.marks (read : Array Bool) (c : RCond) : Array Bool :=
  let read := c.ops.foldl (fun read o => o.op.operands.foldl (fun read a => read.set! a true) read) read
  c.floats.foldl (fun read a => read.set! a true) (read.set! c.root true)

/-- The places a condition of a clause reads, those of the named patterns it uses included. -/
def RItem.marks (read : Array Bool) : RItem → Array Bool
  | .expr c => c.marks read
  | .is i => i.checks.foldl (fun read ch => match ch with
    | .range _ _ _ => read
    | .conds _ _ conds => conds.foldl RCond.marks read) (read.set! i.arg true)

/-- Per place of a clause of `n` places, whether one of its conditions reads it. -/
def placesRead (items : Array RItem) (n : Nat) : Array Bool := items.foldl RItem.marks (Array.replicate n false)

/--
The clause as it runs: only the values its conditions need, renumbered from
0, so that a value is checked in arrays as small as its program. `takes` is
given the place of each of the binder's names that a condition reads: one
that none reads takes no work (rules.md §7.4).
-/
def finish (c : CSt) (items : Array CItem') (matchers : Array Matcher) (names : Array Nat) (takes : (Nat → Option Nat) → Takes) :
    RM RClause := do
  tick items.size
  let vals := c.P.vals
  let p := names.foldl (Placed.put vals) {}
  let (p, _, out) := items.foldl (Placed.item vals) (p, matchers.toList, #[])
  let read := placesRead out p.init.size
  return { init := p.init, items := out, ops := c.ops, names := names.size, takes := takes fun v => if read[p.at v]! then some (p.at v) else none }

/-! ## Length first (rules.md §9.2) -/

/-- `len(c) <= n`, written exactly so: `c` and `n`. -/
def lenBound (e : Exp) : Option (String × Nat) :=
  if e.size == 4 then match e[0]!, e[1]!, e[2]!, e[3]! with
    | .var y, .len #[0], .num d, .cmp .le 1 2 => if !d.frac && !d.neg then some (y, d.digits) else none
    | _, _, _, _ => none
  else none

/-- Per name, the least `n` of the conditions `len(c) <= n`: found once for all patterns of a clause. -/
def lenBounds (conds : Array Cond) : Std.HashMap String Nat := conds.foldl (fun m c => match c.body with
  | .expr e => match lenBound e with
    | some (x, n) => m.insert x (min n (m.getD x n))
    | none => m
  | .is _ _ => m) {}

/-- The least `len(c) <= n` of the conditions, when the pattern is exactly `{c: …}`. -/
def wholeBound (p : Pat) (lens : Std.HashMap String Nat) : Len :=
  match p.back? with
  | some (.cap x _ _) => lens.get? x
  | _ => none

/-! ## Definitions -/

/-- What loading the rules of a file gives. -/
structure FileRules where
  rules : Array TRule := #[]
  /-- The named patterns' uses, by name (rules.md §7.3: as if used alone). -/
  pats : Array (String × Use) := #[]
  deriving Inhabited

def loadChars (env : Env) (items : Array CItem) (off : Nat) : RM CharSet := do
  let bad {α : Type} (reason : String) : RM α := badRule env.unit off reason
  let mut parts : Array CharSet := Array.mkEmpty items.size
  let mut runs := 0
  for it in items do
    tick
    let s ← match it with
      | .char s => match s.toList with
        | [c] => pure [(c.toNat, c.toNat)]
        | _ => bad "a character of a character set is one character"
      | .range a b => match runOf a b with
        | some r => pure [r]
        | none => bad s!"\"{msgText a}\"..\"{msgText b}\" is not a range of one kind, in order"
      | .name n => match env.find? n with
        | some (.chars s _ _) => pure s
        | _ => bad s!"{n} is not a character set defined before"
    parts := parts.push s
    runs := match it with
      | .name n => match env.find? n with
        | some (.chars _ k _) => sat (runs + k)
        | _ => runs
      | _ => sat (runs + 1)
  -- The runs of its items, before they are copied or merged (rules.md §7.2).
  charge runs env.unit off
  -- Sorting takes a logarithm more than the runs.
  tick (runs * lookupSteps runs)
  return mergeRuns (parts.toList.flatten)

/-- The parameters of a function by their names, the `i`-th and those after it: distinct (rules.md §6.4). -/
def bindParams (unit off : Nat) : List String → Std.HashMap String Nat → Nat → RM (Std.HashMap String Nat)
  | [], slots, _ => return slots
  | p :: ps, slots, i => do
    tick
    need (!slots.contains p) unit off s!"the parameter {p} is named twice"
    bindParams unit off ps (slots.insert p i) (i + 1)

def loadFn (env : Env) (name : String) (off : Nat) (params : Array String) (body : Exp) : RM Nat := do
  let slots ← bindParams env.unit off params.toList {} 0
  let (body, weight) ← resolveExp { slots, fns := env.fns, inFn := true } body env.unit off
  modifyGet fun s => (s.data.fns.size, { s with data := { s.data with fnNodes := s.data.fnNodes + body.size + 1, fns := s.data.fns.push { name, off, arity := params.size, body, weight } } })

def condTexts (cs : Array Cond) : Array String := cs.filterMap (·.msg)

/-- The captures of a pattern as slots of a condition. -/
def capSlot (c : Cap) : Slot := { name := c.name, kind := if c.range.isSome then .int else .text, capture := true, present := c.present }

/-- The names bound so far, each with its slot, and every name that is taken. -/
structure Names where
  slots : Array Slot := #[]
  names : Std.HashMap String Nat := {}
  taken : Std.HashSet String := {}
  deriving Inhabited

/-- A name more. -/
def Names.bind (k : Names) (name : String) (s : Slot) : Names :=
  let { slots, names, taken } := k
  { names := names.insert name slots.size, slots := slots.push s, taken }

/-- The captures of a pattern bound, which `scopePat` found distinct from every name before them. -/
def Names.caps (k : Names) (caps : Array Cap) (taken : Std.HashSet String) : Names :=
  { caps.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k with taken }

/-- The conditions of a named pattern, in scope and with their kinds, each with its nodes as written. -/
def patConds (env : Env) (k : Names) : List Cond → Array (PCond × Nat) → RM (Array (PCond × Nat))
  | [], cs => return cs
  | c :: conds, cs => match c.body with
    | .is _ _ => badRule env.unit c.off "is stands only on a bound String argument, not in a named pattern's where"
    | .expr e => do
      let (b, weight) ← resolveExp { slots := k.names, fns := env.fns } e env.unit c.off
      let (kd, free) ← kindOf b k.slots env.unit c.off
      need (kd == .bool) env.unit c.off "a condition that isn't true or false"
      patConds env k conds (cs.push ({ body := b, free, msg := c.msg }, weight))

def capIv (r : Option (Int × Int)) : Option Iv := r.map fun (a, b) => ⟨a, b⟩

/-- A named pattern (rules.md §8.2), as if it were used alone. -/
def loadPat (env : Env) (off : Nat) (body : Pat) (conds : Array Cond) : RM (PDef × Use) := do
  -- 2. Scope and kinds.
  let (facts, caps, taken) ← scopePat env body {} off
  let cs ← patConds env (Names.caps {} caps taken) conds.toList #[]
  textsOk (condTexts conds) env.unit off
  -- 3. Size.
  let f := facts.back!
  textsShort (condTexts conds) env.unit off
  let (ranges, unfit, own) ← sizePat env f caps off
  let before := (← get).entries
  let mut P : Prog := {}
  let mut vs : Array Nat := #[]
  for i in [0:caps.size] do
    let (v, P') := P.add { key := .cap i, iv := capIv (ranges.getD i none) }
    P := P'
    vs := vs.push v
  let mut calls : Calls := {}
  for (c, weight) in cs do
    charge weight env.unit off
    let (_, P', calls') ← valueOf P calls c.body c.free vs env.unit off
    P := P'
    calls := calls'
  let condEntries := (← get).entries - before
  -- 4. Intervals.
  if let some e := unfit <|> P.unfit then badRule env.unit off e
  -- 5. Ambiguity. Its marker is tag 0, when it has conditions.
  let marked := !conds.isEmpty
  let B ← buildPat env body ranges (if marked then 1 else 0)
  let (_, width) ← autoOf B env.unit off
  let checks := if marked then
      B.checks.push (.conds 0 (B.caps.mapIdx fun i t => (t, capIv (ranges.getD i none))) (cs.map (·.1)))
    else B.checks
  let facts := { f with
    bound := Len.min f.bound (wholeBound body (lenBounds conds))
    tagged := f.tagged || marked
    condEntries := sat (f.condEntries + own + condEntries)
    ops := sat (f.ops + (if marked then 1 else 0))
    tags := sat (f.tags + (if marked then 1 else 0)) }
  return ({ facts, core := if marked then .tag 0 B.core else B.core, checks },
          { nodes := f.nodes, positions := f.positions, runs := f.runs, width })

/-! ## Binders (rules.md §4.2) -/

/-- A name a binder binds: its place in the value, and what it is. -/
structure Bound where
  name : String
  path : List Nat
  through : List (Option Nat)
  kind : Kind
  iv : Option Iv := none
  /-- A `String`, an `Int`, a `UInt64` or a `Decimal`: rules read its characters. -/
  reads : Bool := false
  deriving Inhabited

/-- What a name may be bound to: the type of an argument, written as one of these. -/
def boundOf (n : Node) : Option (Kind × Option Iv × Bool) :=
  match n with
  | .prim .string => some (.text, none, true)
  | .prim .bytes => some (.bytes, none, false)
  | .prim .decimal => some (.cmp .decimal, none, true)
  | .prim (.int .int) => some (.cmp .int, none, true)
  | .prim (.int (.unsigned 64)) => some (.cmp .uint64, none, true)
  | .prim (.int k) => some (.int, Iv.ofType? k.name, false)
  | .prim (.float .f32) => some (.cmp .f32, none, false)
  | .prim (.float .f64) => some (.cmp .f64, none, false)
  | .wrap .array _ | .wrap .map _ => some (.coll, none, false)
  | _ => none

/-- A binder on the arguments of a case: the names it binds, in source order. Binders nest at most 128 deep, as they are read. -/
def bindersOf (T : Types) (unit off : Nat) : Nat → Binder → Array Nat → List Nat → List (Option Nat) → Array Bound → RM (Array Bound)
  | 0, _, _, _, _, _ => badRule unit off "binders nested too deep"
  | n + 1, .mk tag subs, args, path, through, acc => do
    let bad {α : Type} (reason : String) : RM α := badRule unit off reason
    if subs.length != args.size then bad s!"the binder {tag} has {subs.length} arguments, the case {args.size}"
    let mut acc := acc
    let mut i := 0
    for s in subs do
      tick
      let ty := T.nodes[args[i]!]!
      match s with
      | .skip => pure ()
      | .name x => match boundOf ty with
        | some (kind, iv, reads) => acc := acc.push { name := x, path := path ++ [i], through, kind, iv, reads }
        | none => bad s!"{x} names an argument that is no String, Bytes, number, array or map: write _"
      | .bind b =>
        let no {α : Type} : RM α := bad s!"{b.tag}(…) goes only into a type defined as a closed variant with that one case"
        match ty with
        | .prim .uuid =>
          let ("Uuid", [s]) := (b.tag, b.subs) | no
          match s with
          | .name x => acc := acc.push { name := x, path := path ++ [i, 0], through := through ++ [none], kind := .text, reads := true }
          | .skip => pure ()
          | .bind _ => no
        | .named e as =>
          if !as.isEmpty then no
          let d := T.defs[e]!
          let (.variant _ _, .variant true cases _) := (T.nodes[d.root]!, T.shapes[d.root]!) | no
          if !d.direct || cases.size != 1 || cases[0]!.tag != b.tag then no
          acc ← bindersOf T unit off n b cases[0]!.args (path ++ [i]) (through ++ [some e]) acc
        | _ => no
      i := i + 1
    return acc

/-- How many binders a binder nests: reaching the value of each is an operation (rules.md §7.4). -/
def nestedCount : Nat → Binder → Nat
  | 0, _ => 0
  | n + 1, .mk _ subs => subs.foldl (fun k s => match s with | .bind b => k + 1 + nestedCount n b | _ => k) 0

mutual
/-- What a binder takes, its names in the order `bindersOf` gives them: `take k` is what is done with the k-th, none if nothing reads it. -/
def Binder.takes (take : Nat → Option Take) : Binder → Nat → Takes × Nat
  | .mk _ subs, k => subsTakes take subs 0 k
/-- `Binder.takes` for its arguments from the `i`-th on. -/
def subsTakes (take : Nat → Option Take) : List Sub → Nat → Nat → Takes × Nat
  | [], _, k => (.nil, k)
  | .skip :: ss, i, k => subsTakes take ss (i + 1) k
  | .name _ :: ss, i, k =>
    let (rest, k') := subsTakes take ss (i + 1) (k + 1)
    (match take k with | some t => .cons i t rest | none => rest, k')
  | .bind b :: ss, i, k =>
    let (inner, k) := b.takes take k
    let (rest, k) := subsTakes take ss (i + 1) k
    (.cons i (.nest inner) rest, k)
end

/-! ## Types with a rule -/

/-- The case of the definition `d`, a variant, that a tag is, spreads included: the lookup that decoding makes. -/
def Types.case? (T : Types) (d : Nat) (tag : String) : Option CCase :=
  match T.shapes[T.defs[d]!.root]! with
  | .variant _ cases index => ((T.syms.get? tag).bind (index.get? ·)).map (cases[·]!)
  | _ => none

/-- The steps for each character of an argument: a type's own, and those of the types around which its binders lead (rules.md §7.5). -/
def totalSteps (own : Std.HashMap (Nat × List Nat) Nat) (uuid : Nat) (a : ArgSteps) : Nat :=
  go a.through (a.path.drop 1) a.steps
where
  go : List (Option Nat) → List Nat → Nat → Nat
    | [], _, n => n
    | t :: ts, path, n =>
      go ts (path.drop 1) (n + match t with
        | some e => own.getD (e, path) 0
        | none => uuid)

/-- What a clause has resolved to after the step of kinds. -/
inductive KItem where
  | is (arg : Nat) (p : Pat) (facts : PFacts) (caps : Array Cap) (bound : Len) (msg : Option String) (off : Nat)
  | expr (body : Array RNode) (free : Array Bool) (weight : Nat) (floats : Array Nat) (msg : Option String) (off : Nat)
  deriving Inhabited

/-- The names written in a condition (rules.md §6.6), those of its calls' arguments included. -/
def namesIn (e : Exp) : Std.HashSet String :=
  e.foldl (fun s n => match n with | .var x | .dflt x _ => s.insert x | _ => s) {}

/-- Step 1 of a rule, its place (rules.md §8.2): what each of its clauses binds. -/
def placeRule (T : Types) (unit k : Nat) (td : TypeDef) (r : Rule) : RM (Array (Array Bound)) := do
  let badAt {α : Type} (off : Nat) (reason : String) : RM α := badRule unit off reason
  let d := T.defs[k]!
  -- 1. Place.
  let .variant _ _ := T.nodes[d.root]! | badAt td.off "a rule stands only on a variant written directly as the type"
  if !td.direct || d.stream then badAt td.off "a rule stands only on a variant written directly as the type"
  if d.arity != 0 then badAt td.off "a rule on a type with parameters"
  if r.clauses.isEmpty then badAt td.off "by without a clause"
  if !r.examples.any (·.ok) then badAt td.off "a rule needs an ok example"
  if !r.examples.any (!·.ok) then badAt td.off "a rule needs a bad example"
  let mut seen : Std.HashSet String := {}
  let mut tagSeen := false
  let mut binds : Array (Array Bound) := #[]
  for c in r.clauses do
    tick
    match c with
    | .case b _ off =>
      if seen.contains b.tag then badAt off s!"two clauses for the case {msgText b.tag}"
      seen := seen.insert b.tag
      -- A case that a spread copied is no case of this type's own.
      match (T.case? k b.tag).filter (·.env.isNone) with
      | some c => binds := binds.push (← bindersOf T unit off 130 b c.args [] [] #[])
      | none => badAt off s!"the type has no case {msgText b.tag}"
    | .tag _ _ off =>
      if tagSeen then badAt off "two tag clauses"
      tagSeen := true
      binds := binds.push #[]
  return binds

/-- A clause whose scope and kinds are checked, and what its binder binds. -/
structure KClause where
  clause : Clause
  binds : Array Bound
  items : Array KItem
  deriving Inhabited

/-- The names of a clause's binder, distinct, and which of them are floats. -/
def bindArgs (unit off : Nat) : List Bound → Names → Std.HashMap String Nat → RM (Names × Std.HashMap String Nat)
  | [], k, floats => return (k, floats)
  | b :: bs, k, floats => do
    if k.names.contains b.name then badRule unit off s!"{b.name} is bound twice"
    let floats := if b.kind == .cmp .f32 || b.kind == .cmp .f64 then floats.insert b.name k.slots.size else floats
    let k := k.bind b.name { name := b.name, kind := b.kind }
    bindArgs unit off bs { k with taken := k.taken.insert b.name } floats

/-- The conditions of a case clause, in scope and with their kinds; `lens` are the bounds of `lenBounds` over all of them. -/
def kindConds (env : Env) (lens : Std.HashMap String Nat) (floats : Std.HashMap String Nat) : List Cond → Names → Array KItem → RM (Array KItem)
  | [], _, items => return items
  | cd :: conds, k, items => do
    tick
    match cd.body with
    | .is x p =>
      let some a := k.names.get? x | badRule env.unit cd.off s!"{x} is not bound"
      let s := k.slots[a]!
      if s.capture || s.kind != .text then badRule env.unit cd.off "is stands only on a bound String argument"
      let { slots, names, taken } := k
      let (facts, caps, taken) ← scopePat env p taken cd.off
      let f := facts.back!
      kindConds env lens floats conds (Names.caps { slots, names } caps taken)
        (items.push (.is a p f caps (Len.min f.bound (wholeBound p lens)) cd.msg cd.off))
    | .expr e =>
      let (b, weight) ← resolveExp { slots := k.names, fns := env.fns } e env.unit cd.off
      let (kd, free) ← kindOf b k.slots env.unit cd.off
      if kd != .bool then badRule env.unit cd.off "a condition that isn't true or false"
      let fs := if floats.isEmpty then #[] else (namesIn e).toArray.filterMap floats.get?
      kindConds env lens floats conds k (items.push (.expr b free weight fs cd.msg cd.off))

/-- Step 2 of a clause, scope and kinds (rules.md §8.2). -/
def kindClause (env : Env) (c : Clause) (bs : Array Bound) : RM (Array KItem) := do
  match c with
  | .tag p msg off =>
    let (facts, caps, _) ← scopePat env p {} off
    return #[.is 0 p facts.back! caps none msg off]
  | .case _ conds off =>
    let (k, floats) ← bindArgs env.unit off bs.toList {} {}
    tick conds.size
    kindConds env (lenBounds conds) floats conds.toList k #[]

/-- A clause compiled: its program, its conditions, the places of the names its binder binds, and the first integer that doesn't fit. -/
structure SClause extends KClause where
  st : CSt
  out : Array CItem'
  named : Array Nat
  unfit : Option String

/-- A clause while its conditions are compiled: `slots` are the places of its names so far. -/
structure SizeSt where
  unfit : Option String := none
  st : CSt
  slots : Array Nat
  calls : Calls := {}
  out : Array CItem' := #[]

/-- One condition of a clause, its cost charged before its work, compiled into the clause's program (rules.md §7.2, §8.2). -/
def sizeItem (env : Env) (isTag : Bool) (sz : SizeSt) : KItem → RM SizeSt
  | .is a p facts caps bound msg off => do
    let unit := env.unit
    let { unfit, st, slots, calls, out } := sz
    -- `s is p` is a node; a tag clause has none of its own (rules.md §7.2).
    if !isTag then charge 1 unit off
    let (ranges, e, _) ← sizePat env facts caps off
    if st.ops + facts.ops + 1 > maxOps isTag then tooLarge unit off s!"more than {maxOps isTag} operations for one value"
    let B ← buildPat env p ranges
    -- The operations counted before are those that are there: `outOfFuel`, which never comes, would say that they aren't.
    if B.checks.foldl (fun n ch => n + ch.ops) caps.size > facts.ops then
      throw { code := .outOfFuel, reason := "operations of a match", unit, off }
    let st := { st with ops := st.ops + facts.ops + 1 }
    let (vs, st) := st.addCaps (some a) ((List.range caps.size).map fun i => capIv (ranges.getD i none)) #[]
    let own := (caps.zip vs).mapIdx fun i (c, v) => (B.caps[i]!, c.range.isSome, v)
    let (checks, st) ← useChecks (some a) unit off B.checks.toList st #[]
    let out := out.push (.is slots[a]! B bound checks own msg)
    return { unfit := unfit <|> e, st, slots := slots ++ vs, calls, out }
  | .expr b free weight fs msg off => do
    let unit := env.unit
    let { unfit, st, slots, calls, out } := sz
    charge weight unit off
    let (v, P, calls) ← valueOf st.P calls b free slots unit off
    let (root, st) ← { st with P }.root v
    let out := out.push (.expr root (fs.map fun a => slots[a]!) msg)
    return { unfit, st := { st with ops := st.ops + fs.size }, slots, calls, out }

/-- The names a binder binds, as values of the program from the `i`-th argument on. -/
def argVals : List Bound → Nat → Prog → Array Nat → Array Nat × Prog
  | [], _, P, vs => (vs, P)
  | b :: bs, i, P, vs =>
    let (v, P) := P.add { key := .arg i, iv := b.iv, origin := if b.reads then some i else none, u64 := b.kind == .cmp .uint64 }
    argVals bs (i + 1) P (vs.push v)

/-- What a clause starts from: the names of its binder, or the tag, as its one text. -/
def Clause.args (c : Clause) (bs : Array Bound) : List Bound := match c with
  | .case _ _ _ => bs.toList
  | .tag _ _ _ => [{ name := "", path := [], through := [], kind := .text, reads := true }]

/-- The conditions of a clause in source order. -/
def sizeItems (env : Env) (isTag : Bool) (tdOff : Nat) : List KItem → SizeSt → RM SizeSt
  | [], sz => return sz
  | it :: its, sz => do
    tick
    let sz ← sizeItem env isTag sz it
    if sz.st.ops > maxOps isTag then tooLarge env.unit tdOff s!"more than {maxOps isTag} operations for one value"
    sizeItems env isTag tdOff its sz

/-- Step 3 of a clause, its size (rules.md §7.2, §8.2): every cost charged before its work, its program compiled. -/
def sizeClause (env : Env) (tdOff : Nat) (kc : KClause) : RM SClause := do
  let { clause := c, binds := bs, items } := kc
  let nested := match c with | .case b _ _ => nestedCount 130 b | .tag _ _ _ => 0
  let (named, P) := argVals (c.args bs) 0 {} #[]
  let sz ← sizeItems env (c matches .tag _ _ _) tdOff items.toList { st := { P, ops := nested }, slots := named }
  if sz.st.ops > maxOps (c matches .tag _ _ _) then
    tooLarge env.unit tdOff s!"more than {maxOps (c matches .tag _ _ _)} operations for one value"
  return { clause := c, binds := bs, items, st := sz.st, out := sz.out, named, unfit := sz.unfit <|> sz.st.P.unfit }

/-- Step 5 of a clause (rules.md §8.2): its automata, its matchers, the steps for each character of its arguments, and the widths of its uses. -/
def patClause (env : Env) (sc : SClause) : RM (Array Matcher × Std.HashMap Nat Nat × Array Nat) := do
  let unit := env.unit
  let badAt {α : Type} (off : Nat) (reason : String) : RM α := badRule unit off reason
  let { clause := c, st, out := items, .. } := sc
  let mut widths : Array Nat := #[]
  let off := match c with | .case _ _ o | .tag _ _ o => o
  let mut matchers : Array Matcher := #[]
  let mut steps := st.steps
  for it in items do
    tick
    if let .is a B _ _ _ _ := it then
      let (A, width) ← autoOf B unit off
      if c matches .tag _ _ _ then
        if !A.onlyTags then badAt off "a tag pattern accepts a text that isn't a tag"
      let origin := (st.P.vals[a]!.origin).getD 0
      steps := steps.insert origin (steps.getD origin 0 + 2 * width)
      matchers := matchers.push (Matcher.make A B.tags)
      widths := widths.push width
  for (_, n) in steps do
    if n > maxSteps then tooLarge unit off s!"more than {maxSteps} steps for each character of an argument"
  return (matchers, steps, widths)

/-- The pattern of an `is` or a tag clause, and its facts. -/
def KItem.use? : KItem → Option (Pat × PFacts)
  | .is _ p f _ _ _ _ => some (p, f)
  | .expr _ _ _ _ _ _ => none

/-- The counts of the uses of a rule's patterns, as rules.md §7.3 has them, and their widths, in source order. -/
def usesOf (kinded : Array KClause) (widths : Array Nat) : Array Use :=
  ((kinded.toList.flatMap fun kc => kc.items.toList.filterMap KItem.use?).mapIdx fun i (_, f) =>
    { nodes := f.nodes, positions := f.positions, runs := f.runs, width := widths[i]! }).toArray

/-- The arguments a case clause binds, with the steps it takes for each of their characters. -/
def argSteps (tag : String) (bs : Array Bound) (steps : Std.HashMap Nat Nat) : Array ArgSteps :=
  bs.mapIdx fun i x => { tag, path := x.path, through := x.through, steps := steps.getD i 0 }

/-- Step 5 for one clause, and the clause as it runs, in the rule; the widths of its uses after those before. -/
def addClause (env : Env) (st : TRule × Array Nat) (sc : SClause) : RM (TRule × Array Nat) := do
  let (rule, widths) := st
  let (matchers, steps, ws) ← patClause env sc
  match sc.clause with
  | .tag _ _ _ =>
    let cl ← finish sc.st sc.out matchers sc.named fun _ => .nil
    return ({ rule with tag := some cl, tagSteps := steps.getD 0 0 }, widths ++ ws)
  | .case b _ _ =>
    let cl ← finish sc.st sc.out matchers sc.named fun place =>
      (b.takes (fun i => (place sc.named[i]!).map fun dst => .name dst sc.binds[i]!.reads) 0).1
    return ({ rule with cases := rule.cases.insert b.tag cl, args := rule.args ++ argSteps b.tag sc.binds steps }, widths ++ ws)

/-- A type's rule (rules.md §8.2), all but its examples. -/
def loadRule (env : Env) (T : Types) (k : Nat) (td : TypeDef) (r : Rule) : RM TRule := do
  let unit := env.unit
  let badAt {α : Type} (off : Nat) (reason : String) : RM α := badRule unit off reason
  -- 1. Place.
  let binds ← placeRule T unit k td r
  -- 2. Scope and kinds.
  let mut kinded : Array KClause := #[]
  for (c, bs) in r.clauses.zip binds do
    let items ← kindClause env c bs
    kinded := kinded.push { clause := c, binds := bs, items }
  let texts := r.clauses.foldl (fun ts c => match c with
    | .tag _ m _ => ts ++ m.toArray
    | .case _ cs _ => ts ++ condTexts cs) #[r.source]
  textsOk texts unit r.off
  -- 3. Size.
  textsShort texts unit r.off
  let mut compiled : Array SClause := #[]
  for kc in kinded do
    let sc ← sizeClause env td.off kc
    compiled := compiled.push sc
  let tagOps := compiled.foldl (fun n sc => if sc.clause matches .tag _ _ _ then sc.st.ops else n) 0
  let caseOps := compiled.foldl (fun n sc => if sc.clause matches .tag _ _ _ then n else max n sc.st.ops) 0
  -- 4. Intervals.
  if let some e := compiled.foldl (fun (u : Option String) sc => u <|> sc.unfit) none then badAt td.off e
  -- 5. Patterns, then the steps for each character.
  let mut st : TRule × Array Nat := ({ d := k, ops := max tagOps caseOps }, #[])
  for sc in compiled do st ← addClause env st sc
  let (rule, widths) := st
  let offs := r.clauses.foldl (fun (m : Std.HashMap String Nat) c => match c with | .case b _ off => m.insert b.tag off | .tag _ _ _ => m) {}
  return { rule with uses := usesOf kinded widths, offs }

end Haus.Compiled
