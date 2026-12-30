import Haus.RuleLang.Parse
import Haus.RuleLang.Pattern
import Haus.RuleLang.Interval
import Haus.RuleLang.Eval
import Std.Data.HashSet
-- For its `@[csimp]` lemma: the compiled code checks ambiguity with `Auto.ambiguousFast`.
import Haus.RuleLang.Proofs.AmbiguityFast
-- The ambiguity check loading runs (`Core.ambiguityCheck`, the masked pair search, proven `ambiguous`).
import Haus.RuleLang.Proofs.MaskedSearch
-- For their `@[csimp]` lemmas: the compiled code builds automata with `Core.autoFast` and runs the
-- masked search on bit rows (`Auto.maskedCF`).
import Haus.RuleLang.Proofs.AutoFast
import Haus.RuleLang.Proofs.MaskedFast

/-!
# Loading a rules file (draft, "Compiling a schema with rules")

`load` parses the whole file (any syntax error first), then checks the
definitions in source order; within one definition the steps run in the
draft's order, each over the whole definition:

2. **Place**: a rule only on a variant written directly as the type,
   without parameters; each clause names a case of it, once; the binder
   fits the case; `by` has a clause; there is an `ok` and a `bad`.
3. **Scope and kinds**: names defined before use; kinds (`Kind`) of every
   expression. A function's parameters take the kinds of its arguments at
   its first call, where its body is checked; every later call passes the
   same kinds, or is `rule-invalid` (rules.md §6.4). `KindM` keeps the
   table of the functions called so far, with their kinds, through all the
   definitions in source order, so each body is checked once;
   captures neither in a repetition nor bound twice, and those that may be
   absent used only under `has` or `??`; ranges and counts the right way
   round; integer captures of digits only and never empty.
4. **Size** (`PatFacts`, `sizeForm`, `depthForm`), computed bottom-up
   without expanding anything: a function's size and depth are affine in
   its arguments'. The limits of the draft's table.
5. **Intervals** (`ivOf`): every integer expression within 64 bits;
   capture ranges evaluated, never empty.
6. **Patterns**: expanded (`expand`), the position automaton built, and
   ambiguity decided (`Auto.ambiguous`: first a node with two empty
   readings, `Core.emp`, then the masked pair search, `Core.ambiguityCheck`,
   both proven to give its verdict); a tag pattern accepts only tags.
   A tag clause's pattern goes through steps 3 to 6 as an `is` pattern does,
   and its named patterns' conditions count toward the condition nodes
   (rules.md §4.3, §7.4).
7. **Examples**: each `ok` and `bad` value fits the type's shape (`fits`);
   they are not run here (draft: only tools and tests run them).

Unused functions are reported after every definition. The result is the
compiled rules (`Rules`), which `Haus.RuleLang.Check` runs on values.
-/

namespace Haus.RuleLang
open Haus

/-! ## What the checks know -/

/-- The kind of an expression (draft, "Number kinds"). -/
inductive Kind where
  | int
  | text
  | bool
  | bytes
  /-- A compared-only number of the named type (`Int`, `UInt64`, `Decimal`, `Float32`, `Float64`). -/
  | cmp (t : String)
  deriving Repr, DecidableEq, Inhabited

/-- What a name stands for in a condition: an argument, a capture or a parameter. -/
structure Var where
  kind : Kind
  /-- An integer's interval (step 5). -/
  iv : Option Iv := none
  capture : Bool := false
  /-- A capture on every reading of its pattern. -/
  present : Bool := true
  deriving Inhabited

/-- A capture as matching reports it: its tag and whether it is an integer. -/
structure CapInfo where
  name : String
  tag : Nat
  int : Bool
  deriving Repr, Inhabited

/-- A check run after the match, in post-order (draft, "Checking a value", step 4). -/
inductive PostCheck where
  /-- The range of the integer capture with tag `k`. -/
  | range (k : Nat) (lo hi : Int)
  /-- The conditions of the named pattern whose marker is tag `k`, over its captures. -/
  | conds (k : Nat) (scope : List CapInfo) (conds : List (Expr × Option String))
  deriving Inhabited

def PostCheck.shift (n : Nat) : PostCheck → PostCheck
  | .range k lo hi => .range (k + n) lo hi
  | .conds k scope cs => .conds (k + n) (scope.map fun c => { c with tag := c.tag + n }) cs

def Core.shift (n : Nat) : Core → Core
  | .eps => .eps
  | .sym i s => .sym i s
  | .seq a b => .seq (a.shift n) (b.shift n)
  | .alt a b => .alt (a.shift n) (b.shift n)
  | .opt a => .opt (a.shift n)
  | .star a => .star (a.shift n)
  | .tag k a => .tag (k + n) (a.shift n)

theorem Core.shift_zero : ∀ (e : Core), e.shift 0 = e
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp [Core.shift, Core.shift_zero a, Core.shift_zero b]
  | .opt a | .star a => by simp [Core.shift, Core.shift_zero a]
  | .tag k a => by simp [Core.shift, Core.shift_zero a]

/-- `Core.shift`, without copying the pattern when nothing moves. The compiled code runs it (`shift_eq_fast`). -/
def Core.shiftFast (n : Nat) (e : Core) : Core := if n = 0 then e else e.shift n

@[csimp] theorem shift_eq_fast : @Core.shift = @Core.shiftFast := by
  funext n e
  unfold Core.shiftFast
  split
  · next h => subst h; exact Core.shift_zero e
  · rfl

/-- What the limits read of a pattern, computed without expanding it (step 4). -/
structure PatFacts where
  nodes : Nat
  positions : Nat
  /-- Captures and named-pattern markers. -/
  caps : Nat
  depth : Nat
  /-- The longest text, `none` for no longest. -/
  longest : Option Nat
  /-- The length-first bound: the longest text, or less where a `len` bound applies. -/
  bound : Option Nat
  nullable : Bool
  /-- Every position reads digits only. -/
  digits : Bool
  /-- Nodes of the named patterns' conditions inside, each use counted. -/
  condNodes : Nat
  /-- A capture or a named pattern with conditions inside. -/
  tagged : Bool
  deriving Inhabited

structure FnEntry where
  params : List String
  body : Expr
  /-- Nodes after inlining: a constant and a coefficient per parameter. -/
  size : Nat × List Nat
  /-- Nesting after inlining: a constant and, per parameter, the depth it stands at (none: unused). -/
  depth : Nat × List (Option Nat)
  deriving Inhabited

structure PatEntry where
  /-- As the body of a reference: the marker included, the reference's own level not. -/
  facts : PatFacts
  /-- The body expanded, tags numbered from 0 (the marker first). -/
  core : Core
  checks : List PostCheck
  deriving Inhabited

inductive Entry where
  | cls (s : CharSet)
  | pat (p : PatEntry)
  | fn (f : FnEntry)
  deriving Inhabited

/-- The definitions so far, newest first. -/
abbrev Env := List (String × Entry)

def Env.fn? (env : Env) (f : String) : Option FnEntry :=
  match env.lookup f with
  | some (.fn F) => some F
  | _ => none

def Env.fns (env : Env) : Fns :=
  env.reverse.filterMap fun (n, e) => match e with
    | .fn F => some (n, F.params, F.body)
    | _ => none

/-- A class: built-in or defined. -/
def Env.class? (env : Env) (n : String) : Option CharSet :=
  match builtinClass? n with
  | some s => some s
  | none => match env.lookup n with
    | some (.cls s) => some s
    | _ => none

/-! ## Limits (draft, the limits table) -/

def maxPositions : Nat := 1024
def maxTaggedPositions : Nat := 256
def maxCount : Nat := 255
def maxNodes : Nat := 65536
def maxCaptures : Nat := 32
def maxDigits : Nat := 18
def maxCondNodes : Nat := 4096
def maxIsPerClause : Nat := 256
def maxFnParams : Nat := 32
def maxCharsRuns : Nat := 4096
def maxNesting : Nat := 128
def maxExamples : Nat := 64

mutual
def Binder.depth : Binder → Nat
  | .mk _ subs => subsDepth subs
def subsDepth : List Sub → Nat
  | [] => 0
  | .bind b :: rest => max (1 + b.depth) (subsDepth rest)
  | _ :: rest => subsDepth rest
end

/--
The load budget `B` of one file (rules.md §7.8): the most the pattern uses
of a file (its `is` conditions, tag clauses and named patterns' definitions)
may cost together, each use `N + P · (P + R)` (`useCost`). This is the one
place to change it. Loading reads it through `LoadEval.budget`, whose
default it is, so tests can load with a smaller one.
-/
def loadBudget : Nat := 2 ^ 24

/-- The characters of a text (`by`, `otherwise`), after escapes (rules.md §4.1, §7.1). -/
def maxTextLength : Nat := 512

/-! ## Small helpers -/

/-- Unbounded lengths: `none` is no bound. -/
def addO : Option Nat → Option Nat → Option Nat
  | some a, some b => some (a + b)
  | _, _ => none

def maxO : Option Nat → Option Nat → Option Nat
  | some a, some b => some (max a b)
  | _, _ => none

def minO : Option Nat → Option Nat → Option Nat
  | some a, some b => some (min a b)
  | some a, none | none, some a => some a
  | none, none => none

def mulO (m : Nat) : Option Nat → Option Nat
  | some a => some (m * a)
  | none => if m == 0 then some 0 else none

/-- The longest text of `p*` (or `p*n..`): 0 when `p` reads only the empty text, else none. -/
def starO : Option Nat → Option Nat
  | some 0 => some 0
  | _ => none

/-- A depth that may be absent (an unused parameter). -/
def omax : Option Nat → Option Nat → Option Nat
  | some a, some b => some (max a b)
  | some a, none | none, some a => some a
  | none, none => none

def check (b : Bool) (code : ErrCode) (reason : String) : Load Unit :=
  if b then .ok () else .error ⟨code, reason⟩

/-- `"a".."f"`: one character each, of one kind, in order. -/
def rangeOk (lo hi : String) : Bool :=
  match lo.toList, hi.toList with
  | [a], [b] =>
    let sameKind := (isDigit a && isDigit b) || ('a' ≤ a && a ≤ 'z' && 'a' ≤ b && b ≤ 'z')
      || (isUpper a && isUpper b) || (a.toNat ≥ 128 && b.toNat ≥ 128)
    sameKind && a ≤ b
  | _, _ => false

def rangeSet (lo hi : String) : CharSet :=
  [((lo.toList.headD ' ').toNat, (hi.toList.headD ' ').toNat)]

/-- A literal, possibly negated: what `*` takes and compared-only numbers compare with. -/
def isLit : Expr → Option Int
  | .num n => some n
  | .neg (.num n) => some (-(n : Int))
  | _ => none

/-- A float's literal is an integer the float type holds exactly. -/
def litFits (t : String) (n : Int) : Bool :=
  if t == "Float64" then n.natAbs ≤ 2 ^ 53 else if t == "Float32" then n.natAbs ≤ 2 ^ 24 else true

/-! ## Sizes of expressions (step 4) -/

def vadd (a b : List Nat) : List Nat := List.zipWith (· + ·) a b

def unitVec (n i : Nat) : List Nat := (List.range n).map fun j => if j == i then 1 else 0

/--
The node count of `e` as an affine form in the parameters `ps` (draft:
"every expression node and every literal of a set counts 1; `has(x)` and
`x ?? d` count 1 each; a call contributes its body with each parameter
replaced by its argument, and no node of its own; an argument whose parameter
the body doesn't use counts once, as written"). Parentheses are no node;
`len(x)` counts one, like an operator; a negative literal `-5` counts one
(`-x` and `-(5)` are a unary minus: one node and its operand).
-/
def sizeForm (env : Env) (ps : List String) : Expr → Nat × List Nat
  | .num _ | .str _ | .dflt _ _ => (1, List.replicate ps.length 0)
  | .var x => match ps.idxOf? x with
    | some i => (0, unitVec ps.length i)
    | none => (1, List.replicate ps.length 0)
  | .paren a => sizeForm env ps a
  | .neg (.num _) => (1, List.replicate ps.length 0)
  | .neg a | .not a => let (c, k) := sizeForm env ps a; (c + 1, k)
  | .bin _ a b | .cmp _ a b | .and a b | .or a b =>
    let (c, k) := sizeForm env ps a
    let (c', k') := sizeForm env ps b
    (c + c' + 1, vadd k k')
  | .range a lo hi | .ite a lo hi =>
    let (c, k) := sizeForm env ps a
    let (c', k') := sizeForm env ps lo
    let (c'', k'') := sizeForm env ps hi
    (c + c' + c'' + 1, vadd k (vadd k' k''))
  | .set a ls => let (c, k) := sizeForm env ps a; (c + 1 + ls.length, k)
  | .call "has" [.var _] => (1, List.replicate ps.length 0)
  | .call "len" [a] => let (c, k) := sizeForm env ps a; (c + 1, k)
  | .call f as =>
    let forms := as.attach.map fun ⟨a, _⟩ => sizeForm env ps a
    match env.fn? f with
    | some F =>
      -- A parameter used k times takes its argument k times; an unused one, once. (With a
      -- wrong number of arguments, which step 3 rejects first: an argument beyond the
      -- parameters counts once, and a parameter without one counts as a name.)
      let js := List.range (max F.params.length as.length)
      let coeff (j : Nat) := max 1 (F.size.2.getD j 0)
      let form (j : Nat) := forms.getD j (1, List.replicate ps.length 0)
      let c := F.size.1 + (js.map fun j => coeff j * (form j).1).sum
      let ks := js.foldl (fun s j => vadd s ((form j).2.map (coeff j * ·))) (List.replicate ps.length 0)
      (c, ks)
    | none =>
      -- `len(…)`: one node and its argument.
      forms.foldl (fun (c, k) (c', k') => (c + c', vadd k k')) (1, List.replicate ps.length 0)
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/--
The nesting of `e` after inlining, as a form in the parameters: a constant
and, per parameter, the depth it stands at (draft: "groups, captures,
parentheses, `not`, unary `-` and `if` each count one level; a call, of a
function or of `len`, counts one level together with its arguments; an
argument whose parameter the body doesn't use counts at the call, as written;
`has(x)` none"). The form's own entry for a parameter is `none` while the
expression doesn't use it.
-/
def depthForm (env : Env) (ps : List String) : Expr → Nat × List (Option Nat)
  | .num _ | .str _ | .dflt _ _ => (0, List.replicate ps.length none)
  | .var x => match ps.idxOf? x with
    | some i => (0, (List.range ps.length).map fun j => if j == i then some 0 else none)
    | none => (0, List.replicate ps.length none)
  | .neg (.num _) => (0, List.replicate ps.length none)
  | .paren a | .neg a | .not a => let (d, ds) := depthForm env ps a; (d + 1, ds.map (·.map (· + 1)))
  | .bin _ a b | .cmp _ a b | .and a b | .or a b =>
    let (d, ds) := depthForm env ps a
    let (d', ds') := depthForm env ps b
    (max d d', List.zipWith omax ds ds')
  | .range a lo hi =>
    let (d, ds) := depthForm env ps a
    let (d', ds') := depthForm env ps lo
    let (d'', ds'') := depthForm env ps hi
    (max d (max d' d''), List.zipWith omax ds (List.zipWith omax ds' ds''))
  | .ite c a b =>
    let (d, ds) := depthForm env ps c
    let (d', ds') := depthForm env ps a
    let (d'', ds'') := depthForm env ps b
    (max d (max d' d'') + 1, (List.zipWith omax ds (List.zipWith omax ds' ds'')).map (·.map (· + 1)))
  | .set a _ => depthForm env ps a
  | .call "has" [.var _] => (0, List.replicate ps.length none)
  | .call "len" [a] => let (d, ds) := depthForm env ps a; (d + 1, ds.map (·.map (· + 1)))
  | .call f as =>
    let forms := as.attach.map fun ⟨a, _⟩ => depthForm env ps a
    let none' := List.replicate ps.length (none : Option Nat)
    match env.fn? f with
    | some F =>
      -- 1 + max(D_f, max over parameters j of (d_j + depth of argument j)), where an
      -- unused parameter's argument stands at the call itself (d_j = 0). (With a wrong
      -- number of arguments, which step 3 rejects first: an argument beyond the
      -- parameters stands at the call, and a parameter without one counts as a name.)
      let js := List.range (max F.params.length as.length)
      let dj (j : Nat) := (F.depth.2.getD j none).getD 0
      let form (j : Nat) := forms.getD j (0, none')
      let c := 1 + js.foldl (fun m j => max m (dj j + (form j).1)) F.depth.1
      let ks := js.foldl (fun s j => List.zipWith omax s ((form j).2.map (·.map (· + dj j + 1)))) none'
      (c, ks)
    | none =>
      let (c, ks) := forms.foldl (fun (c, k) (c', k') => (max c c', List.zipWith omax k k')) (0, none')
      (c + 1, ks.map (·.map (· + 1)))
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

def exprNodes (env : Env) (e : Expr) : Nat := (sizeForm env [] e).1
def exprDepth (env : Env) (e : Expr) : Nat := (depthForm env [] e).1

/-! ## Facts of patterns (step 4) -/

/-- One position reading `s`. -/
def oneFacts (s : CharSet) : PatFacts :=
  ⟨1, 1, 0, 0, some 1, some 1, false, s.within digitSet, 0, false⟩

def zeroFacts : PatFacts := ⟨0, 0, 0, 0, some 0, some 0, true, true, 0, false⟩

def seqFacts (fs : List PatFacts) : PatFacts :=
  fs.foldl (fun a f => ⟨a.nodes + f.nodes, a.positions + f.positions, a.caps + f.caps, max a.depth f.depth,
    addO a.longest f.longest, addO a.bound f.bound, a.nullable && f.nullable, a.digits && f.digits,
    a.condNodes + f.condNodes, a.tagged || f.tagged⟩) { zeroFacts with nodes := 1 }

def altFacts : List PatFacts → PatFacts
  | [] => zeroFacts
  | f :: fs => fs.foldl (fun a f => ⟨a.nodes + f.nodes, a.positions + f.positions, a.caps + f.caps,
    max a.depth f.depth, maxO a.longest f.longest, maxO a.bound f.bound, a.nullable || f.nullable,
    a.digits && f.digits, a.condNodes + f.condNodes, a.tagged || f.tagged⟩) { f with nodes := f.nodes + 1 }

/-- The facts of a pattern in the definitions `env`. -/
def patFacts (env : Env) : Pat → PatFacts
  | .lit s => ⟨1 + s.length, s.length, 0, 0, some s.length, some s.length, s.isEmpty, s.all isDigit, 0, false⟩
  | .range lo hi => oneFacts (rangeSet lo hi)
  | .name n => match env.class? n with
    | some s => oneFacts s
    | none => match env.lookup n with
      | some (.pat P) => { P.facts with depth := P.facts.depth + 1 }
      | _ => zeroFacts
  | .group p => let f := patFacts env p; { f with depth := f.depth + 1 }
  | .seq ps => seqFacts (ps.attach.map fun ⟨p, _⟩ => patFacts env p)
  | .alt ps => altFacts (ps.attach.map fun ⟨p, _⟩ => patFacts env p)
  | .opt p => let f := patFacts env p; { f with nodes := f.nodes + 1, nullable := true }
  | .star p =>
    let f := patFacts env p
    { f with nodes := f.nodes + 1, nullable := true, longest := starO f.longest, bound := starO f.longest }
  | .count p lo (some hi) =>
    let f := patFacts env p
    { f with nodes := 1 + hi * f.nodes + (hi - lo), positions := hi * f.positions, caps := hi * f.caps,
             longest := mulO hi f.longest, bound := mulO hi f.bound, nullable := lo == 0 || f.nullable,
             condNodes := hi * f.condNodes }
  | .count p lo none =>
    let f := patFacts env p
    { f with nodes := 1 + lo * f.nodes + 1 + f.nodes, positions := (lo + 1) * f.positions,
             caps := (lo + 1) * f.caps, longest := starO f.longest, bound := starO f.longest,
             nullable := lo == 0 || f.nullable, condNodes := (lo + 1) * f.condNodes }
  | .cap _ p r =>
    let f := patFacts env p
    -- A range's ends are counted as conditions (rules.md §7.4), in this step, before step 5 evaluates them.
    let (rd, rn) := match r with
      | some (lo, hi) => (max (exprDepth env lo) (exprDepth env hi), exprNodes env lo + exprNodes env hi)
      | none => (0, 0)
    { f with nodes := f.nodes + 1, caps := f.caps + 1, depth := 1 + max f.depth rd, tagged := true,
             condNodes := f.condNodes + rn }
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The top-level captures on every reading of a pattern (the others may be absent). -/
def present : Pat → List String
  | .cap x p _ => x :: present p
  | .group p => present p
  | .seq ps => ps.attach.flatMap fun ⟨p, _⟩ => present p
  | .alt [] => []
  | .alt (p :: ps) =>
    let first := present p
    ps.attach.foldl (fun acc ⟨q, _⟩ => acc.filter (present q).contains) first
  | _ => []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The integer captures' bodies and the counts written in a pattern itself (not in named patterns it uses). -/
def ownLimits (env : Env) : Pat → Load Unit
  | .group p | .opt p | .star p => ownLimits env p
  | .count p lo hi => do
    check (lo ≤ maxCount && (hi.getD 0) ≤ maxCount) .tooLarge s!"a count over {maxCount}"
    ownLimits env p
  | .cap _ p r => do
    if r.isSome then
      match (patFacts env p).longest with
      | some n => check (n ≤ maxDigits) .tooLarge s!"an integer capture of more than {maxDigits} digits"
      | none => tooLarge s!"an integer capture of more than {maxDigits} digits"
    ownLimits env p
  | .seq ps | .alt ps => ps.attach.forM fun ⟨p, _⟩ => ownLimits env p
  | _ => pure ()
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The limits of one `is` (or a named pattern as if used alone), from its facts. -/
def patLimits (env : Env) (f : PatFacts) (p : Pat) : Load Unit := do
  ownLimits env p
  check (f.nodes ≤ maxNodes) .tooLarge s!"a pattern of more than {maxNodes} nodes"
  check (f.positions ≤ maxPositions) .tooLarge s!"a pattern of more than {maxPositions} positions"
  check (!f.tagged || f.positions ≤ maxTaggedPositions) .tooLarge
    s!"a pattern with captures of more than {maxTaggedPositions} positions"
  check (f.caps ≤ maxCaptures) .tooLarge s!"more than {maxCaptures} captures"
  check (f.depth ≤ maxNesting) .tooLarge s!"nested deeper than {maxNesting} levels"

/-! ## The load cost (D2, counted in step 4, before any automaton is built)

One use of a pattern (an `is`, a tag clause's pattern) costs
`N + P · (P + R)` (D11): `N` its nodes as §7.2 counts them (`patFacts`'
`nodes`, named patterns inlined), `P` its positions as §7.3 counts them
(`patFacts`' `positions`), `R` the sum over its positions of the ranges of that
position's set: one for a literal code point or a range, a set's ranges
after merging (a `chars` set as defined, a built-in one as it is). The load
cost of a file is the sum over its uses, each use counted (a named pattern
used twice counts twice); over the budget it is `rule-too-large`. -/

/-- The ranges of a set, sorted, with overlapping or adjacent ranges joined. -/
def CharSet.merged (s : CharSet) : CharSet :=
  ((s.mergeSort fun a b => a.1 ≤ b.1).foldl (fun (acc : CharSet) (r : Nat × Nat) => match acc with
    | (lo, hi) :: rest => if r.1 ≤ hi + 1 then (lo, max hi r.2) :: rest else r :: acc
    | [] => [r]) []).reverse

/-- `R` of an expanded pattern: its positions' ranges after merging. -/
def Core.ranges (e : Core) : Nat := (e.sets.map fun s => s.merged.length).sum

/-- `R` of a pattern, computed as `patFacts` computes `P`, without expanding it. -/
def patRanges (env : Env) : Pat → Nat
  | .lit s => s.length
  | .range _ _ => 1
  | .name n => match env.class? n with
    | some s => s.merged.length
    | none => match env.lookup n with
      | some (.pat P) => P.core.ranges
      | _ => 0
  | .group p | .opt p | .star p | .cap _ p _ => patRanges env p
  | .seq ps | .alt ps => (ps.attach.map fun ⟨p, _⟩ => patRanges env p).sum
  | .count p _ (some hi) => hi * patRanges env p
  | .count p lo none => (lo + 1) * patRanges env p
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The cost of one use of the pattern `p`: `N + P · (P + R)` (rules.md §7.8, D11). -/
def useCost (env : Env) (p : Pat) : Nat :=
  let f := patFacts env p
  f.nodes + f.positions * (f.positions + patRanges env p)

/-- The cost of a type's rule: its tag clause's pattern and every `is` of its case clauses. -/
def ruleCost (env : Env) (clauses : List Clause) : Nat :=
  (clauses.map fun
    | .tag p _ => useCost env p
    | .case _ conds => (conds.map fun cd => match cd.body with
      | .is _ p => useCost env p
      | .expr _ => 0).sum).sum

/-! ## Texts (rules.md §4.1): `by` and `otherwise` -/

/--
A text holds at least one character other than a space, no control character
(C0, DEL, C1), neither U+2028 nor U+2029, and no bidirectional control.
-/
def textOk (s : String) : Bool :=
  s.toList.any (· != ' ') && s.toList.all fun c => !(isRawControl c || isBidi c)

/-- The `otherwise` texts of conditions. -/
def condTexts (cs : List Cond) : List String := cs.filterMap (·.msg)

/-- The texts of a rule: its `by` and every `otherwise`, in source order. -/
def ruleTexts (r : Rule) : List String :=
  r.source :: r.clauses.flatMap fun
    | .tag _ m => m.toList
    | .case _ cs => condTexts cs

/-- Step 3's check of texts (`rule-invalid`) and step 4's (`rule-too-large`). -/
def textsChars (ts : List String) : Load Unit :=
  check (ts.all textOk) .invalid "a text that is empty or has only spaces, or one with a control or bidirectional character, U+2028 or U+2029"

def textsLength (ts : List String) : Load Unit :=
  check (ts.all (·.length ≤ maxTextLength)) .tooLarge s!"a text of more than {maxTextLength} characters"

/-! ## Scope and kinds (step 3) -/

/--
The functions called so far: each with the kinds its first call fixed for its
parameters, and its body's kind. One entry per function (rules.md §6.4).
-/
abbrev KState := List ((String × List Kind) × Kind)

abbrev KindM := StateT KState Load

def bad {α : Type} (reason : String) : KindM α := throw ⟨.invalid, reason⟩

def need (b : Bool) (reason : String) : KindM Unit := if b then pure () else bad reason

/--
The kind of `e` with the names `ctx`. A call's arguments are kinded first;
at a function's first call its body is checked with its arguments' kinds,
and a later call must pass the same kinds.
-/
def kindOf (env : Env) : Nat → List (String × Var) → Expr → KindM Kind
  | 0, _, _ => bad "expressions nested too deep"
  | n + 1, ctx, e =>
    let k := kindOf env n ctx
    match e with
    | .num _ => pure .int
    | .str _ => pure .text
    | .var x => match ctx.lookup x with
      | some v => do
        need (!v.capture || v.present) s!"the capture {x} may be absent: write has({x}) or {x} ?? …"
        pure v.kind
      | none => bad s!"{x} is not defined here"
    | .paren a => k a
    | .neg a => do need ((← k a) == .int) "- on a non-integer"; pure .int
    | .bin op a b => do
      need ((← k a) == .int && (← k b) == .int) "arithmetic on integers only"
      match op with
      | .mul => need ((isLit a).isSome || (isLit b).isSome) "* by a literal only"
      | .div | .mod => need (match b with | .num m => m > 0 | _ => false) "div and mod by a positive literal only"
      | _ => pure ()
      pure .int
    | .cmp op a b => do
      let ka ← k a
      let kb ← k b
      let ok := match ka, kb with
        | .int, .int => true
        | .text, .text => op == .eq || op == .ne
        | .cmp t, .cmp t' => t == t'
        | .cmp t, _ => (isLit b).any (litFits t)
        | _, .cmp t => (isLit a).any (litFits t)
        | _, _ => false
      need ok "a comparison of two different kinds"
      pure .bool
    | .range a lo hi => do
      match ← k a with
      | .int => need ((← k lo) == .int && (← k hi) == .int) "a range of integers needs integer ends"
      | .cmp t =>
        let ok := (isLit lo).any (litFits t) && (isLit hi).any (litFits t)
        need ok "a range on a compared-only number has literal ends"
      | _ => bad "in a..b on a non-number"
      pure .bool
    | .set a ls => do
      let ok := match ← k a with
        | .int => ls.all fun | .num _ => true | _ => false
        | .text => ls.all fun | .str _ => true | _ => false
        | .cmp t => ls.all fun | .num m => litFits t m | _ => false
        | _ => false
      need ok "a set of literals of another kind"
      pure .bool
    | .not a => do need ((← k a) == .bool) "not on a non-condition"; pure .bool
    | .and a b | .or a b => do
      need ((← k a) == .bool && (← k b) == .bool) "and/or on a non-condition"; pure .bool
    | .ite c a b => do
      need ((← k c) == .bool) "if on a non-condition"
      let ka ← k a
      need (ka == (← k b) && (ka == .int || ka == .bool)) "if chooses between two integers or two conditions"
      pure ka
    | .dflt x d => match ctx.lookup x, d with
      | some v, .num _ => do need (v.capture && v.kind == .int) s!"{x} ?? needs an integer capture"; pure .int
      | some v, .str _ => do need (v.capture && v.kind == .text) s!"{x} ?? needs a text capture"; pure .text
      | none, _ => bad s!"{x} is not defined here"
    | .call "has" as => match as with
      | [.var x] => match ctx.lookup x with
        | some v => do need v.capture "has(…) takes a capture"; pure .bool
        | none => bad s!"{x} is not defined here"
      | _ => bad "has(…) takes one capture"
    | .call "len" as => match as with
      | [a] => do
        let ka ← k a
        need (ka == .text || ka == .bytes) "len(…) of a text or bytes"
        pure .int
      | _ => bad "len(…) takes one argument"
    | .call f as => match env.fn? f with
      | some F => do
        need (as.length == F.params.length) s!"{f} takes {F.params.length} arguments"
        let ks ← as.mapM k
        match (← get).lookup (f, ks) with
        | some r => pure r
        | none =>
          need ((← get).all (·.1.1 != f)) s!"{f} was called before with arguments of other kinds"
          let r ← kindOf env n (F.params.zip (ks.map fun kd => ({ kind := kd } : Var))) F.body
          modify ((((f, ks), r)) :: ·)
          pure r
      | none => bad s!"{f} is not a function defined before"

/-! ### Looking up functions, faster (R1-M4)

`kindOf` finds a function with `Env.fn?`, a walk down the definitions,
newest first, at every call it checks: through a chain of `n` functions
(`fn f_i(x) = f_(i−1)(x)`) that is `n²/2` steps. The compiled code runs
`kindOfFast` (`kindOf_eq_fast`): `kindOf` with the definitions looked up
in an index made for each expression it is called on, in chunks of 1, 2,
4, … definitions, each chunk indexed when a lookup first reaches it
(`Thunk`), so the index costs at most twice the walk to the oldest
function the expression reaches, once. -/

/-- The first entry of each name of `seg`, in a hash map. -/
def segIndex (seg : Env) : Std.HashMap String Entry :=
  seg.foldr (fun (p : String × Entry) m => m.insert p.1 p.2) {}

theorem segIndex_get (seg : Env) (g : String) : (segIndex seg)[g]? = seg.lookup g := by
  induction seg with
  | nil => simp [segIndex]
  | cons p seg ih =>
    obtain ⟨n, e⟩ := p
    simp only [segIndex, List.foldr_cons] at ih ⊢
    rw [Std.HashMap.getElem?_insert, ih, List.lookup_cons]
    by_cases h : n = g
    · subst h; simp
    · have h1 : (n == g) = false := by simpa using h
      have h2 : (g == n) = false := by simpa using Ne.symm h
      simp [h1, h2]

/-- A chunk: the index of a segment of the definitions, and the definitions after it, computed when first needed. -/
abbrev Chunk := Thunk (Std.HashMap String Entry × Env)

/-- `k + 1` chunks of `rest`: segments of `size`, `2 · size`, …, the last one everything left. -/
def mkChunks : Nat → Nat → Thunk Env → List Chunk
  | 0, _, rest => [Thunk.mk fun _ => (segIndex rest.get, [])]
  | k + 1, size, rest =>
    let t : Chunk := Thunk.mk fun _ => (segIndex (rest.get.take size), rest.get.drop size)
    t :: mkChunks k (2 * size) (Thunk.mk fun _ => t.get.2)

/-- A name looked up through the chunks, in order. -/
def findIn : List Chunk → String → Option Entry
  | [], _ => none
  | t :: ts, g => match t.get.1[g]? with
    | some e => some e
    | none => findIn ts g

theorem lookup_take_none {g : String} : ∀ (l : Env) (n : Nat), (l.take n).lookup g = none →
    l.lookup g = (l.drop n).lookup g
  | [], _, _ => by simp
  | _ :: _, 0, _ => by simp
  | (m, e) :: l, n + 1, h => by
    show (match g == m with | true => some e | false => l.lookup g) = (l.drop n).lookup g
    have h' : (match g == m with | true => some e | false => (l.take n).lookup g) = none := h
    cases hgm : (g == m) with
    | true => rw [hgm] at h'; cases h'
    | false => rw [hgm] at h'; exact lookup_take_none l n h'

theorem lookup_take_some {g : String} {e : Entry} : ∀ (l : Env) (n : Nat), (l.take n).lookup g = some e →
    l.lookup g = some e
  | [], _, h => by simp at h
  | _ :: _, 0, h => by simp at h
  | (m, e') :: l, n + 1, h => by
    show (match g == m with | true => some e' | false => l.lookup g) = some e
    have h' : (match g == m with | true => some e' | false => (l.take n).lookup g) = some e := h
    cases hgm : (g == m) with
    | true => rw [hgm] at h'; exact h'
    | false => rw [hgm] at h'; exact lookup_take_some l n h'

theorem findIn_mkChunks (g : String) : ∀ (k size : Nat) (rest : Thunk Env),
    findIn (mkChunks k size rest) g = rest.get.lookup g
  | 0, _, rest => by
    show (match (segIndex rest.get)[g]? with | some e => some e | none => findIn [] g) = _
    rw [segIndex_get]
    cases rest.get.lookup g <;> rfl
  | k + 1, size, rest => by
    show (match (segIndex (rest.get.take size))[g]? with
      | some e => some e
      | none => findIn (mkChunks k (2 * size) (Thunk.mk fun _ => rest.get.drop size)) g) = _
    rw [segIndex_get]
    cases he : (rest.get.take size).lookup g with
    | some e => exact (lookup_take_some _ _ he).symm
    | none =>
      show findIn (mkChunks k (2 * size) (Thunk.mk fun _ => rest.get.drop size)) g = _
      rw [findIn_mkChunks g k (2 * size), lookup_take_none _ _ he]
      rfl

/-- The definitions, chunked for lookups: 63 chunks, of 1, 2, 4, … definitions. -/
def fnIndex (env : Env) : List Chunk := mkChunks 62 1 (Thunk.mk fun _ => env)

/-- `Env.fn?`, through the chunks. -/
def fnLook (cs : List Chunk) (f : String) : Option FnEntry :=
  match findIn cs f with
  | some (.fn F) => some F
  | _ => none

theorem fnLook_fnIndex (env : Env) (f : String) : fnLook (fnIndex env) f = env.fn? f := by
  simp only [fnLook, fnIndex, findIn_mkChunks, Env.fn?, Thunk.get]

/-- `kindOf`, with the functions found by `look` instead of `Env.fn?`. -/
def kindOfL (look : String → Option FnEntry) : Nat → List (String × Var) → Expr → KindM Kind
  | 0, _, _ => bad "expressions nested too deep"
  | n + 1, ctx, e =>
    let k := kindOfL look n ctx
    match e with
    | .num _ => pure .int
    | .str _ => pure .text
    | .var x => match ctx.lookup x with
      | some v => do
        need (!v.capture || v.present) s!"the capture {x} may be absent: write has({x}) or {x} ?? …"
        pure v.kind
      | none => bad s!"{x} is not defined here"
    | .paren a => k a
    | .neg a => do need ((← k a) == .int) "- on a non-integer"; pure .int
    | .bin op a b => do
      need ((← k a) == .int && (← k b) == .int) "arithmetic on integers only"
      match op with
      | .mul => need ((isLit a).isSome || (isLit b).isSome) "* by a literal only"
      | .div | .mod => need (match b with | .num m => m > 0 | _ => false) "div and mod by a positive literal only"
      | _ => pure ()
      pure .int
    | .cmp op a b => do
      let ka ← k a
      let kb ← k b
      let ok := match ka, kb with
        | .int, .int => true
        | .text, .text => op == .eq || op == .ne
        | .cmp t, .cmp t' => t == t'
        | .cmp t, _ => (isLit b).any (litFits t)
        | _, .cmp t => (isLit a).any (litFits t)
        | _, _ => false
      need ok "a comparison of two different kinds"
      pure .bool
    | .range a lo hi => do
      match ← k a with
      | .int => need ((← k lo) == .int && (← k hi) == .int) "a range of integers needs integer ends"
      | .cmp t =>
        let ok := (isLit lo).any (litFits t) && (isLit hi).any (litFits t)
        need ok "a range on a compared-only number has literal ends"
      | _ => bad "in a..b on a non-number"
      pure .bool
    | .set a ls => do
      let ok := match ← k a with
        | .int => ls.all fun | .num _ => true | _ => false
        | .text => ls.all fun | .str _ => true | _ => false
        | .cmp t => ls.all fun | .num m => litFits t m | _ => false
        | _ => false
      need ok "a set of literals of another kind"
      pure .bool
    | .not a => do need ((← k a) == .bool) "not on a non-condition"; pure .bool
    | .and a b | .or a b => do
      need ((← k a) == .bool && (← k b) == .bool) "and/or on a non-condition"; pure .bool
    | .ite c a b => do
      need ((← k c) == .bool) "if on a non-condition"
      let ka ← k a
      need (ka == (← k b) && (ka == .int || ka == .bool)) "if chooses between two integers or two conditions"
      pure ka
    | .dflt x d => match ctx.lookup x, d with
      | some v, .num _ => do need (v.capture && v.kind == .int) s!"{x} ?? needs an integer capture"; pure .int
      | some v, .str _ => do need (v.capture && v.kind == .text) s!"{x} ?? needs a text capture"; pure .text
      | none, _ => bad s!"{x} is not defined here"
    | .call "has" as => match as with
      | [.var x] => match ctx.lookup x with
        | some v => do need v.capture "has(…) takes a capture"; pure .bool
        | none => bad s!"{x} is not defined here"
      | _ => bad "has(…) takes one capture"
    | .call "len" as => match as with
      | [a] => do
        let ka ← k a
        need (ka == .text || ka == .bytes) "len(…) of a text or bytes"
        pure .int
      | _ => bad "len(…) takes one argument"
    | .call f as => match look f with
      | some F => do
        need (as.length == F.params.length) s!"{f} takes {F.params.length} arguments"
        let ks ← as.mapM k
        match (← get).lookup (f, ks) with
        | some r => pure r
        | none =>
          need ((← get).all (·.1.1 != f)) s!"{f} was called before with arguments of other kinds"
          let r ← kindOfL look n (F.params.zip (ks.map fun kd => ({ kind := kd } : Var))) F.body
          modify ((((f, ks), r)) :: ·)
          pure r
      | none => bad s!"{f} is not a function defined before"

theorem kindOfL_eq (env : Env) (look : String → Option FnEntry) (hl : ∀ f, look f = env.fn? f) :
    ∀ n, kindOfL look n = kindOf env n
  | 0 => by funext ctx e; simp only [kindOfL, kindOf]
  | n + 1 => by
    have ih := kindOfL_eq env look hl n
    funext ctx e
    simp only [kindOfL, kindOf, ih, hl]

/-- `kindOf` with the functions looked up in `fnIndex`. -/
def kindOfFast (env : Env) (n : Nat) (ctx : List (String × Var)) (e : Expr) : KindM Kind :=
  kindOfL (fnLook (fnIndex env)) n ctx e

@[csimp] theorem kindOf_eq_fast : @kindOf = @kindOfFast := by
  funext env n ctx e
  simp only [kindOfFast, kindOfL_eq env _ (fnLook_fnIndex env)]

/-- A condition's kind must be a condition. -/
def condKind (env : Env) (fuel : Nat) (ctx : List (String × Var)) (e : Expr) : KindM Unit := do
  need ((← kindOf env fuel ctx e) == .bool) "a condition that isn't true or false"

/-- Step 3 for a function's body at its definition: its names are its parameters and earlier functions. -/
def scopeFn (env : Env) (ps : List String) : Expr → Load Unit
  | .num _ | .str _ => pure ()
  | .var x => check (ps.contains x) .invalid s!"{x} is not a parameter"
  | .dflt _ _ => invalid "?? applies to captures only"
  | .paren a | .neg a | .not a | .set a _ => scopeFn env ps a
  | .bin op a b => do
    scopeFn env ps a
    scopeFn env ps b
    match op with
    | .mul => check ((isLit a).isSome || (isLit b).isSome) .invalid "* by a literal only"
    | .div | .mod => check (match b with | .num m => m > 0 | _ => false) .invalid "div and mod by a positive literal only"
    | _ => pure ()
  | .cmp _ a b | .and a b | .or a b => do scopeFn env ps a; scopeFn env ps b
  | .range a b c | .ite a b c => do scopeFn env ps a; scopeFn env ps b; scopeFn env ps c
  | .call "has" _ => invalid "has(…) applies to captures only"
  | .call f as => do
    if f == "len" then check (as.length == 1) .invalid "len(…) takes one argument"
    else match env.fn? f with
      | some F => check (as.length == F.params.length) .invalid s!"{f} takes {F.params.length} arguments"
      | none => invalid s!"{f} is not a function defined before"
    as.attach.forM fun ⟨a, _⟩ => scopeFn env ps a
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/--
Step 3 for a pattern: its names, ranges, counts and captures. `rep`: inside
a repetition; `bound`: the names bound so far. The captures it declares at
its top level (not those of named patterns it uses), with whether each is an
integer.
-/
def scopePat (env : Env) (fuel : Nat) (rep : Bool) (bound : List String) : Pat → KindM (List (String × Bool))
  | .lit _ => pure []
  | .range lo hi => do need (rangeOk lo hi) s!"\"{lo}\"..\"{hi}\" is not a range of one kind, in order"; pure []
  | .name n =>
    if (env.class? n).isSome then pure []
    else match env.lookup n with
      | some (.pat P) => do
        need (!rep || !P.facts.tagged) s!"{n} has captures or conditions and stands in a repetition"
        pure []
      | some _ => bad s!"{n} is not a pattern or character set"
      | none => bad s!"{n} is not defined before"
  | .group p | .opt p => scopePat env fuel rep bound p
  | .star p => scopePat env fuel true bound p
  | .count p lo hi => do
    need (hi.all (lo ≤ ·)) "a count whose end is below its start"
    scopePat env fuel true bound p
  | .cap x p r => do
    need (!rep) s!"the capture {x} stands in a repetition"
    need (!bound.contains x) s!"{x} is bound twice"
    let inner ← scopePat env fuel rep (x :: bound) p
    if let some (lo, hi) := r then
      let f := patFacts env p
      need f.digits s!"the integer capture {x} reads more than digits"
      need (!f.nullable) s!"the integer capture {x} can be empty"
      need ((← kindOf env fuel [] lo) == .int && (← kindOf env fuel [] hi) == .int) s!"the range of {x} isn't two integers"
    pure ((x, r.isSome) :: inner)
  | .seq ps | .alt ps =>
    ps.attach.foldlM (fun acc ⟨p, _⟩ => do return acc ++ (← scopePat env fuel rep (bound ++ acc.map (·.1)) p)) []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The names a pattern's captures make visible after it: integers or texts, present or possibly absent. -/
def captureVars (p : Pat) (caps : List (String × Bool)) : List (String × Var) :=
  let always := present p
  caps.map fun (x, int) => (x, { kind := if int then .int else .text, capture := true, present := always.contains x })

/-! ### Step 3 of patterns, faster (R1-M4)

`scopePat` looks a capture's name up in the list of the names bound so far,
and `captureVars` each capture in the list of those present: captures
nested `n` deep take `n²/2` steps in each. The compiled code runs the same
with the names in hash sets (`scopePat_eq_fast`, `captureVars_eq_fast`). -/

/-- `scopePat` with the names bound so far also in `bset`, for the test whether a capture's name is bound. -/
def scopePatS (env : Env) (fuel : Nat) (rep : Bool) (bound : List String) (bset : Std.HashSet String) :
    Pat → KindM (List (String × Bool))
  | .lit _ => pure []
  | .range lo hi => do need (rangeOk lo hi) s!"\"{lo}\"..\"{hi}\" is not a range of one kind, in order"; pure []
  | .name n =>
    if (env.class? n).isSome then pure []
    else match env.lookup n with
      | some (.pat P) => do
        need (!rep || !P.facts.tagged) s!"{n} has captures or conditions and stands in a repetition"
        pure []
      | some _ => bad s!"{n} is not a pattern or character set"
      | none => bad s!"{n} is not defined before"
  | .group p | .opt p => scopePatS env fuel rep bound bset p
  | .star p => scopePatS env fuel true bound bset p
  | .count p lo hi => do
    need (hi.all (lo ≤ ·)) "a count whose end is below its start"
    scopePatS env fuel true bound bset p
  | .cap x p r => do
    need (!rep) s!"the capture {x} stands in a repetition"
    need (!bset.contains x) s!"{x} is bound twice"
    let inner ← scopePatS env fuel rep (x :: bound) (bset.insert x) p
    if let some (lo, hi) := r then
      let f := patFacts env p
      need f.digits s!"the integer capture {x} reads more than digits"
      need (!f.nullable) s!"the integer capture {x} can be empty"
      need ((← kindOf env fuel [] lo) == .int && (← kindOf env fuel [] hi) == .int) s!"the range of {x} isn't two integers"
    pure ((x, r.isSome) :: inner)
  | .seq ps | .alt ps =>
    ps.attach.foldlM (fun acc ⟨p, _⟩ => do
      return acc ++ (← scopePatS env fuel rep (bound ++ acc.map (·.1)) (bset.insertMany (acc.map (·.1))) p)) []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

theorem foldlM_congr_mem {m : Type → Type} [Monad m] {α β : Type} :
    ∀ (l : List α) (f g : β → α → m β), (∀ a ∈ l, ∀ b, f b a = g b a) → ∀ b, l.foldlM f b = l.foldlM g b
  | [], _, _, _, _ => rfl
  | a :: l, f, g, h, b => by
    simp only [List.foldlM_cons, h a List.mem_cons_self b]
    congr 1; funext b'
    exact foldlM_congr_mem l f g (fun a' ha' => h a' (List.mem_cons_of_mem _ ha')) b'

theorem scopePatS_eq (env : Env) (fuel : Nat) : ∀ (n : Nat) (p : Pat), sizeOf p < n →
    ∀ (rep : Bool) (bound : List String) (bset : Std.HashSet String), (∀ x, bset.contains x = bound.contains x) →
      scopePatS env fuel rep bound bset p = scopePat env fuel rep bound p
  | 0, _, h => absurd h (Nat.not_lt_zero _)
  | n + 1, p, hp => by
    intro rep bound bset hb
    have ih := scopePatS_eq env fuel n
    cases p with
    | lit s => rw [scopePat, scopePatS]
    | range lo hi => rw [scopePat, scopePatS]
    | name m => rw [scopePat, scopePatS]
    | group q => rw [scopePat, scopePatS]; exact ih q (by simp at hp; omega) rep bound bset hb
    | opt q => rw [scopePat, scopePatS]; exact ih q (by simp at hp; omega) rep bound bset hb
    | star q => rw [scopePat, scopePatS]; exact ih q (by simp at hp; omega) true bound bset hb
    | count q lo hi =>
      rw [scopePat, scopePatS, ih q (by simp at hp; omega) true bound bset hb]
    | cap x q r =>
      rw [scopePat, scopePatS, hb x, ih q (by simp at hp; omega) rep (x :: bound) (bset.insert x) (fun y => by
        rw [Std.HashSet.contains_insert, hb y, List.contains_cons, Bool.beq_comm])]
    | seq ps =>
      rw [scopePat, scopePatS]
      refine foldlM_congr_mem _ _ _ (fun ⟨q, hq⟩ _ acc => ?_) []
      have hs : sizeOf q < n := by have := List.sizeOf_lt_of_mem hq; simp at hp; omega
      simp only
      rw [ih q hs rep _ _ (fun y => by
        rw [Std.HashSet.contains_insertMany_list, hb y, List.contains_append])]
    | alt ps =>
      rw [scopePat, scopePatS]
      refine foldlM_congr_mem _ _ _ (fun ⟨q, hq⟩ _ acc => ?_) []
      have hs : sizeOf q < n := by have := List.sizeOf_lt_of_mem hq; simp at hp; omega
      simp only
      rw [ih q hs rep _ _ (fun y => by
        rw [Std.HashSet.contains_insertMany_list, hb y, List.contains_append])]

/-- `scopePat`, its bound names also in a hash set. -/
def scopePatFast (env : Env) (fuel : Nat) (rep : Bool) (bound : List String) (p : Pat) :
    KindM (List (String × Bool)) :=
  scopePatS env fuel rep bound (Std.HashSet.ofList bound) p

@[csimp] theorem scopePat_eq_fast : @scopePat = @scopePatFast := by
  funext env fuel rep bound p
  exact (scopePatS_eq env fuel (sizeOf p + 1) p (Nat.lt_succ_self _) rep bound _
    (fun x => Std.HashSet.contains_ofList)).symm

/-- `captureVars` with the names present in a hash set. -/
def captureVarsFast (p : Pat) (caps : List (String × Bool)) : List (String × Var) :=
  let always := Std.HashSet.ofList (present p)
  caps.map fun (x, int) => (x, { kind := if int then .int else .text, capture := true, present := always.contains x })

@[csimp] theorem captureVars_eq_fast : @captureVars = @captureVarsFast := by
  funext p caps
  simp only [captureVars, captureVarsFast, Std.HashSet.contains_ofList]

/-! ## Intervals (step 5) -/

def fitsOrFail (a : Iv) : Load Iv :=
  if a.fits then .ok a else invalid "an integer expression may not fit 64 bits"

/--
The check of `x in { ls }`, `i` the interval of `x`: an integer has one, and
then every number of the set must fit 64 bits, as one beside it in a
comparison must (rules.md §6.5).
-/
def setFits (i : Option Iv) (ls : List Lit) : Load Unit :=
  check (i.isNone || ls.all fun | .num m => (Iv.point m).fits | .str _ => true) .invalid "a set's number doesn't fit 64 bits"

/-- The interval of an integer expression (none for others), checking that every integer within it fits 64 bits. -/
def ivOf (env : Env) : Nat → List (String × Var) → Expr → Load (Option Iv)
  | 0, _, _ => invalid "expressions nested too deep"
  | n + 1, ctx, e =>
    let k := ivOf env n ctx
    match e with
    | .num m => some <$> fitsOrFail (.point m)
    | .str _ => pure none
    | .var x => pure ((ctx.lookup x).bind (·.iv))
    | .paren a => k a
    | .neg a => do
      match ← k a with
      | some i => some <$> fitsOrFail i.neg
      | none => pure none
    | .bin op a b => do
      let ia ← k a
      let ib ← k b
      match ia, ib with
      | some x, some y =>
        let r := match op with
          | .add => x.add y
          | .sub => x.sub y
          | .mul => match isLit b, isLit a with
            | some c, _ => x.scale c
            | none, some c => y.scale c
            | none, none => ⟨0, 0⟩
          | .div => match b with
            | .num c => x.fdiv c
            | _ => ⟨0, 0⟩
          | .mod => match b with
            | .num c => Iv.fmod c
            | _ => ⟨0, 0⟩
        some <$> fitsOrFail r
      | _, _ => pure none
    | .cmp _ a b | .and a b | .or a b => do let _ ← k a; let _ ← k b; pure none
    | .range a lo hi => do let _ ← k a; let _ ← k lo; let _ ← k hi; pure none
    | .not a => do let _ ← k a; pure none
    | .set a ls => do let i ← k a; setFits i ls; pure none
    | .ite c a b => do
      let _ ← k c
      match ← k a, ← k b with
      | some x, some y => pure (some (x.hull y))
      | _, _ => pure none
    | .dflt x d => match (ctx.lookup x).bind (·.iv), d with
      | some i, .num m => do let p ← fitsOrFail (.point m); pure (some (i.hull p))
      | _, _ => pure none
    | .call "has" _ => pure none
    | .call "len" as => do let _ ← as.mapM k; pure (some .len)
    | .call f as => match env.fn? f with
      | some F => do
        let ivs ← as.mapM k
        ivOf env n (F.params.zip (ivs.map fun i => ({ kind := .int, iv := i } : Var))) F.body
      | none => pure none

/--
What loading evaluates, in steps 5 and 6: a capture range's end as a
constant (`const`), and the interval of a range's end or a condition
(`iv`). The model's are `evalConst` and `ivOf` (`LoadEval.std`, the only
instance). Loading takes them as a parameter so that the proofs can say
what it evaluates: `load` gives the same result with an evaluator that
refuses every expression over the limits of §7.4 and §7.5
(`Proofs/LoadSized.lean`), so nothing is evaluated before step 4 has
checked its size.

It also carries the load budget (`budget`, `loadBudget` unless a test
gives a smaller one): loading compares the file's load cost with it.
-/
class LoadEval where
  const : Env → Nat → Expr → Option Int
  iv : Env → Nat → List (String × Var) → Expr → Load (Option Iv)
  budget : Nat := loadBudget

instance LoadEval.std : LoadEval := { const := fun env fuel e => evalConst env.fns fuel e, iv := ivOf }

/-- The integer ranges of the captures written in `p` (not inside named patterns): fit 64 bits and not empty. -/
def capRanges [LoadEval] (env : Env) (fuel : Nat) : Pat → Load Unit
  | .group p | .opt p | .star p | .count p _ _ => capRanges env fuel p
  | .cap x p r => do
    if let some (lo, hi) := r then
      let _ ← LoadEval.iv env fuel [] lo
      let _ ← LoadEval.iv env fuel [] hi
      match LoadEval.const env fuel lo, LoadEval.const env fuel hi with
      | some a, some b => check (a ≤ b) .invalid s!"the range of {x} is empty"
      | _, _ => invalid s!"the range of {x} is not constant"
    capRanges env fuel p
  | .seq ps | .alt ps => ps.attach.forM fun ⟨p, _⟩ => capRanges env fuel p
  | _ => pure ()
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The interval of a capture: its declared range. -/
def capIv [LoadEval] (env : Env) (fuel : Nat) : Pat → List (String × Iv)
  | .group p | .opt p | .star p | .count p _ _ => capIv env fuel p
  | .cap x p r =>
    let here := match r with
      | some (lo, hi) => match LoadEval.const env fuel lo, LoadEval.const env fuel hi with
        | some a, some b => [(x, (⟨a, b⟩ : Iv))]
        | _, _ => []
      | none => []
    here ++ capIv env fuel p
  | .seq ps | .alt ps => ps.attach.flatMap fun ⟨p, _⟩ => capIv env fuel p
  | _ => []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-! ## Expanding patterns (step 6) -/

/-- Builds `a b …` and `a | b | …` from lists. -/
def Core.seqs : List Core → Core
  | [] => .eps
  | [a] => a
  | a :: as => .seq a (Core.seqs as)

def Core.alts : List Core → Core
  | [] => .eps
  | [a] => a
  | a :: as => .alt a (Core.alts as)

/-- What expanding a pattern gives: the core pattern, the post-order checks, the top-level captures, the next free tag. -/
structure Expanded where
  core : Core
  checks : List PostCheck
  caps : List CapInfo
  next : Nat

/--
Expands `p` with tags numbered from `k`: classes become sets, named
patterns their bodies (tags shifted), counts copies. The checks come in
post-order: a capture's range after the checks inside it, a named pattern's
conditions after its body's.
-/
def expand [LoadEval] (env : Env) (fuel : Nat) (k : Nat) : Pat → Expanded
  | .lit s => ⟨Core.lit s.toList, [], [], k⟩
  | .range lo hi => ⟨.sym 0 (rangeSet lo hi), [], [], k⟩
  | .name n => match env.class? n with
    | some s => ⟨.sym 0 s, [], [], k⟩
    | none => match env.lookup n with
      | some (.pat P) => ⟨P.core.shift k, P.checks.map (·.shift k), [], k + P.facts.caps⟩
      | _ => ⟨.eps, [], [], k⟩
  | .group p => expand env fuel k p
  | .opt p => let x := expand env fuel k p; { x with core := .opt x.core }
  | .star p => let x := expand env fuel k p; { x with core := .star x.core }
  | .count p lo hi => let x := expand env fuel k p; { x with core := Core.count x.core lo hi }
  | .cap name p r =>
    let x := expand env fuel (k + 1) p
    let range := match r with
      | some (lo, hi) => match LoadEval.const env fuel lo, LoadEval.const env fuel hi with
        | some a, some b => [PostCheck.range k a b]
        | _, _ => []
      | none => []
    ⟨.tag k x.core, x.checks ++ range, ⟨name, k, r.isSome⟩ :: x.caps, x.next⟩
  | .seq ps =>
    let (cs, checks, caps, next) := ps.attach.foldl (fun (cs, checks, caps, next) ⟨p, _⟩ =>
      let x := expand env fuel next p
      (cs ++ [x.core], checks ++ x.checks, caps ++ x.caps, x.next)) ([], [], [], k)
    ⟨Core.seqs cs, checks, caps, next⟩
  | .alt ps =>
    let (cs, checks, caps, next) := ps.attach.foldl (fun (cs, checks, caps, next) ⟨p, _⟩ =>
      let x := expand env fuel next p
      (cs ++ [x.core], checks ++ x.checks, caps ++ x.caps, x.next)) ([], [], [], k)
    ⟨Core.alts cs, checks, caps, next⟩
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/--
`expand` without appending each part's results to the lists so far, which
takes time quadratic in the parts of a sequence (62,000 `""`): the parts'
results are put in front and joined once. The compiled code runs it
(`expand_eq_fast`).
-/
def expandFast [LoadEval] (env : Env) (fuel : Nat) (k : Nat) : Pat → Expanded
  | .lit s => ⟨Core.lit s.toList, [], [], k⟩
  | .range lo hi => ⟨.sym 0 (rangeSet lo hi), [], [], k⟩
  | .name n => match env.class? n with
    | some s => ⟨.sym 0 s, [], [], k⟩
    | none => match env.lookup n with
      | some (.pat P) => ⟨P.core.shift k, P.checks.map (·.shift k), [], k + P.facts.caps⟩
      | _ => ⟨.eps, [], [], k⟩
  | .group p => expandFast env fuel k p
  | .opt p => let x := expandFast env fuel k p; { x with core := .opt x.core }
  | .star p => let x := expandFast env fuel k p; { x with core := .star x.core }
  | .count p lo hi => let x := expandFast env fuel k p; { x with core := Core.count x.core lo hi }
  | .cap name p r =>
    let x := expandFast env fuel (k + 1) p
    let range := match r with
      | some (lo, hi) => match LoadEval.const env fuel lo, LoadEval.const env fuel hi with
        | some a, some b => [PostCheck.range k a b]
        | _, _ => []
      | none => []
    ⟨.tag k x.core, x.checks ++ range, ⟨name, k, r.isSome⟩ :: x.caps, x.next⟩
  | .seq ps =>
    let (cs, checks, caps, next) := ps.attach.foldl (fun (cs, checks, caps, next) ⟨p, _⟩ =>
      let x := expandFast env fuel next p
      (x.core :: cs, x.checks :: checks, x.caps :: caps, x.next)) ([], [], [], k)
    ⟨Core.seqs cs.reverse, checks.reverse.flatten, caps.reverse.flatten, next⟩
  | .alt ps =>
    let (cs, checks, caps, next) := ps.attach.foldl (fun (cs, checks, caps, next) ⟨p, _⟩ =>
      let x := expandFast env fuel next p
      (x.core :: cs, x.checks :: checks, x.caps :: caps, x.next)) ([], [], [], k)
    ⟨Core.alts cs.reverse, checks.reverse.flatten, caps.reverse.flatten, next⟩
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The parts' fold of `expand` and of `expandFast`, when they expand each part alike. -/
theorem foldl_parts {β : Type} (g h : Nat → β → Expanded)
    (f1 : List Core × List PostCheck × List CapInfo × Nat → β → List Core × List PostCheck × List CapInfo × Nat)
    (f2 : List Core × List (List PostCheck) × List (List CapInfo) × Nat → β →
      List Core × List (List PostCheck) × List (List CapInfo) × Nat)
    (hf1 : ∀ cs ch ca n b, f1 (cs, ch, ca, n) b =
      (cs ++ [(g n b).core], ch ++ (g n b).checks, ca ++ (g n b).caps, (g n b).next))
    (hf2 : ∀ cs ch ca n b, f2 (cs, ch, ca, n) b =
      ((h n b).core :: cs, (h n b).checks :: ch, (h n b).caps :: ca, (h n b).next)) :
    ∀ (l : List β), (∀ b ∈ l, ∀ n, g n b = h n b) →
      ∀ cs ch ca cs' ch' ca' n, cs = cs'.reverse → ch = ch'.reverse.flatten → ca = ca'.reverse.flatten →
        l.foldl f1 (cs, ch, ca, n) =
          let r := l.foldl f2 (cs', ch', ca', n)
          (r.1.reverse, r.2.1.reverse.flatten, r.2.2.1.reverse.flatten, r.2.2.2)
  | [], _, _, _, _, _, _, _, _, h1, h2, h3 => by subst h1 h2 h3; rfl
  | b :: l, hgh, cs, ch, ca, cs', ch', ca', n, h1, h2, h3 => by
    subst h1 h2 h3
    simp only [List.foldl_cons, hf1, hf2, hgh b List.mem_cons_self n]
    exact foldl_parts g h f1 f2 hf1 hf2 l (fun b' hb' => hgh b' (List.mem_cons_of_mem _ hb')) _ _ _
      ((h n b).core :: cs') ((h n b).checks :: ch') ((h n b).caps :: ca') (h n b).next
      (by simp) (by simp) (by simp)

theorem expand_eq_fast_lt [LoadEval] (env : Env) (fuel : Nat) :
    ∀ (n : Nat) (p : Pat) (k : Nat), sizeOf p < n → expand env fuel k p = expandFast env fuel k p
  | 0, _, _, h => absurd h (Nat.not_lt_zero _)
  | n + 1, p, k, h => by
    have ih : ∀ (q : Pat) (k : Nat), sizeOf q < sizeOf p → expand env fuel k q = expandFast env fuel k q :=
      fun q k hq => expand_eq_fast_lt env fuel n q k (by omega)
    cases p with
    | lit s => simp only [expand, expandFast]
    | range lo hi => simp only [expand, expandFast]
    | name m => simp only [expand, expandFast]
    | group q => rw [expand, expandFast, ih q k (by simp)]
    | opt q => rw [expand, expandFast, ih q k (by simp)]
    | star q => rw [expand, expandFast, ih q k (by simp)]
    | count q lo hi => rw [expand, expandFast, ih q k (by simp; omega)]
    | cap name q r =>
      unfold expand expandFast
      rw [ih q (k + 1) (by simp; omega)]
    | seq ps =>
      rw [expand, expandFast]
      rw [foldl_parts (fun n (b : {x // x ∈ ps}) => expand env fuel n b.1)
        (fun n (b : {x // x ∈ ps}) => expandFast env fuel n b.1) _ _ ?hf1 ?hf2
        ps.attach (fun b _ n => ih b.1 n (by have := List.sizeOf_lt_of_mem b.2; simp; omega)) [] [] [] [] [] [] k
        rfl rfl rfl]
      case hf1 => intros; rfl
      case hf2 => intros; rfl
    | alt ps =>
      rw [expand, expandFast]
      rw [foldl_parts (fun n (b : {x // x ∈ ps}) => expand env fuel n b.1)
        (fun n (b : {x // x ∈ ps}) => expandFast env fuel n b.1) _ _ ?hf1 ?hf2
        ps.attach (fun b _ n => ih b.1 n (by have := List.sizeOf_lt_of_mem b.2; simp; omega)) [] [] [] [] [] [] k
        rfl rfl rfl]
      case hf1 => intros; rfl
      case hf2 => intros; rfl

@[csimp] theorem expand_eq_fast : @expand = @expandFast := by
  funext _ env fuel k p
  exact expand_eq_fast_lt env fuel _ p k (Nat.lt_succ_self _)

/-! ## Compiled rules -/

/-- `s is p`, compiled. -/
structure IsC where
  arg : String
  auto : Auto
  tags : Nat
  /-- Length first: a longer text is rejected before matching. -/
  bound : Option Nat
  checks : List PostCheck
  /-- The captures the clause's later conditions see. -/
  caps : List CapInfo
  msg : Option String
  deriving Inhabited

inductive CCond where
  | is (c : IsC)
  | expr (e : Expr) (msg : Option String)
  deriving Inhabited

/-- A type's rule, compiled: its clauses per case, and its tag pattern. -/
structure CType where
  name : String
  /-- The tag clause, compiled as an `is` on the tag, without length first (`bound` is none). -/
  tagRule : Option IsC
  cases : List (Binder × List CCond)
  deriving Inhabited

structure Rules where
  fns : Fns
  types : List CType
  /-- Fuel for evaluating expressions. -/
  fuel : Nat
  deriving Inhabited

/-- `len(c) <= n`, the one form a length-first bound is read from. -/
def lenBound (c : String) : Expr → Option Nat
  | .cmp .le (.call "len" [.var x]) (.num n) => if x == c then some n else none
  | _ => none

/-- The smallest `len(c) <= n` bound among conditions, for a capture spanning the whole text. -/
def condsBound (c : String) (es : List Expr) : Option Nat :=
  es.foldl (fun b e => minO b (lenBound c e)) none

/-- The `len` bound of a pattern that is exactly `{c: …}`, from the conditions `es` (rules.md §9.2). -/
def wholeBound (p : Pat) (es : List Expr) : Option Nat :=
  match p with
  | .cap c _ _ => condsBound c es
  | _ => none

/--
Compiles a pattern: expands it, builds its automaton, rejects it when
ambiguous. A node with two empty readings is an ambiguity found before the
automaton is built (`Core.emp`, rules.md §9.6), so `glushkov` never
multiplies sets of empty readings; `Proofs.EmptyReadings` proves the verdict
is `ambiguous`'s. Ambiguity is then decided by the masked pair search of
§9.6 (`Core.ambiguityCheck`, at most `2 (P + 1)²` row operations), which is
`ambiguous` on every pattern (`ambiguityCheck_eq`).
-/
def compilePat [LoadEval] (env : Env) (fuel : Nat) (p : Pat) (k : Nat := 0) : Load Expanded × Auto :=
  let x := expand env fuel k p
  -- With two empty readings at a node, no automaton is built (its empty lists could be 2ⁿ long).
  if x.core.emp.isNone then (invalid "the pattern is ambiguous: some text has two readings", default)
  else
    (if x.core.ambiguityCheck then invalid "the pattern is ambiguous: some text has two readings" else .ok x,
     x.core.auto)

/--
`compilePat` building the automaton once, for the check and the match, and
taking the automaton of `""` for a pattern without positions or tags
(`auto_plain`). The compiled code runs it (`compilePat_eq_fast`).
-/
def compilePatFast [LoadEval] (env : Env) (fuel : Nat) (p : Pat) (k : Nat := 0) : Load Expanded × Auto :=
  let x := expand env fuel k p
  if x.core.emp.isNone then (invalid "the pattern is ambiguous: some text has two readings", default)
  else if x.core.plainB then
    (if plainAuto.masked then invalid "the pattern is ambiguous: some text has two readings" else .ok x, plainAuto)
  else
    let A := x.core.auto
    (if x.core.ambiguityCheckOn A then invalid "the pattern is ambiguous: some text has two readings" else .ok x, A)

@[csimp] theorem compilePat_eq_fast : @compilePat = @compilePatFast := by
  funext _ env fuel p k
  unfold compilePat compilePatFast
  simp only
  by_cases he : (expand env fuel k p).core.emp.isNone = true
  · simp only [he, ↓reduceIte]
  · simp only [he, Bool.false_eq_true, ↓reduceIte]
    by_cases h : (expand env fuel k p).core.plainB = true
    · simp only [h, ↓reduceIte, ambiguityCheck_plain _ h, auto_plain _ h]
    · simp only [h, Bool.false_eq_true, ↓reduceIte, ambiguityCheckOn_auto]
      rfl

/-! ## Definitions -/

def condExprs (cs : List Cond) : List Expr :=
  cs.filterMap fun c => match c.body with
    | .expr e => some e
    | .is _ _ => none

/--
A `chars` definition, a character set (step 3), merged into its maximal
runs once, where it is defined (rules.md §7.8, §9.6): a use takes the
merged set, so `chars c_i = c_(i-1) | c_(i-1)` stays as small as `c0`
(its items' ranges are not copied into it again at each step).
-/
def loadClass (env : Env) (items : List CItem) : Load CharSet :=
  if items.isEmpty then invalid "a character set has at least one item"
  else do
    let raw ← items.foldlM (fun acc item => match item with
      | .char s => match s.toList with
        | [c] => .ok (acc ++ [(c.toNat, c.toNat)])
        | _ => invalid "a character of a character set is one character"
      | .range lo hi => if rangeOk lo hi then .ok (acc ++ rangeSet lo hi) else invalid "a range of one kind, in order"
      | .name n => match env.class? n with
        | some s => .ok (acc ++ s)
        | none => invalid s!"{n} is not a character set defined before") []
    check (raw.length ≤ maxCharsRuns) .tooLarge s!"a character set expands to more than {maxCharsRuns} runs"
    return CharSet.merged raw

/-- One item of a class: its set. -/
def itemSet (env : Env) : CItem → Load CharSet
  | .char s => match s.toList with
    | [c] => .ok [(c.toNat, c.toNat)]
    | _ => invalid "a character of a character set is one character"
  | .range lo hi => if rangeOk lo hi then .ok (rangeSet lo hi) else invalid "a range of one kind, in order"
  | .name n => match env.class? n with
    | some s => .ok s
    | none => invalid s!"{n} is not a character set defined before"

/--
`loadClass` without copying the set so far at each item, which takes time
quadratic in the items: the items' sets, joined once, then merged. The
compiled code runs it (`loadClass_eq_fast`).
-/
def loadClassFast (env : Env) (items : List CItem) : Load CharSet :=
  if items.isEmpty then invalid "a character set has at least one item"
  else do
    let ss ← items.mapM (itemSet env)
    let raw := ss.flatten
    check (raw.length ≤ maxCharsRuns) .tooLarge s!"a character set expands to more than {maxCharsRuns} runs"
    return CharSet.merged raw

theorem foldlM_itemSet (env : Env) : ∀ (items : List CItem) (acc : CharSet),
    items.foldlM (fun acc item => (acc ++ ·) <$> itemSet env item) acc =
      (fun ss => acc ++ ss.flatten) <$> items.mapM (itemSet env)
  | [], acc => by simp [List.mapM_nil]
  | a :: l, acc => by
    simp only [List.foldlM_cons, List.mapM_cons]
    cases itemSet env a with
    | error e => rfl
    | ok s =>
      show List.foldlM _ (acc ++ s) l = _
      rw [foldlM_itemSet env l (acc ++ s)]
      cases l.mapM (itemSet env) with
      | error e => rfl
      | ok ss => show Except.ok _ = Except.ok _; simp

@[csimp] theorem loadClass_eq_fast : @loadClass = @loadClassFast := by
  funext env items
  have hstep : (fun (acc : CharSet) (item : CItem) => match item with
      | .char s => match s.toList with
        | [c] => .ok (acc ++ [(c.toNat, c.toNat)])
        | _ => invalid "a character of a character set is one character"
      | .range lo hi => if rangeOk lo hi then .ok (acc ++ rangeSet lo hi) else invalid "a range of one kind, in order"
      | .name n => match env.class? n with
        | some s => .ok (acc ++ s)
        | none => invalid s!"{n} is not a character set defined before") =
      fun acc item => (acc ++ ·) <$> itemSet env item := by
    funext acc item
    cases item with
    | char s => simp only [itemSet]; split <;> rfl
    | range lo hi => simp only [itemSet]; split <;> rfl
    | name n => simp only [itemSet]; split <;> rfl
  unfold loadClass loadClassFast
  split
  · rfl
  · rw [hstep, foldlM_itemSet]
    cases items.mapM (itemSet env) <;> rfl

/-- A function definition (step 3: scope only; its kinds are fixed at its first call, where its body is checked). -/
def loadFn (env : Env) (ps : List String) (body : Expr) : Load FnEntry := do
  check (ps.eraseDups.length == ps.length) .invalid "a parameter named twice"
  scopeFn env ps body
  check (ps.length ≤ maxFnParams) .tooLarge s!"more than {maxFnParams} parameters on a function"
  return ⟨ps, body, sizeForm env ps body, depthForm env ps body⟩

/-- A named pattern (steps 3–6, as if used alone: `s is p`, its marker included, the reference level not). -/
def loadPat [LoadEval] (env : Env) (fuel : Nat) (tbl : KState) (spent : Nat) (body : Pat) (conds : List Cond) :
    Load (PatEntry × KState) := do
  -- Step 3
  let (ctx, tbl) ← (do
      let ctx := captureVars body (← scopePat env fuel false [] body)
      for c in conds do
        match c.body with
        | .is _ _ => bad "is stands only on a bound String argument, not in a named pattern's where"
        | .expr e => condKind env fuel ctx e
      pure ctx : KindM _).run tbl
  textsChars (condTexts conds)
  -- Step 4
  let es := condExprs conds
  let own := es.foldl (fun n e => n + exprNodes env e) 0
  let bf := patFacts env body
  let hasConds := !conds.isEmpty
  let spans := wholeBound body es
  let facts := { bf with
    caps := bf.caps + (if hasConds then 1 else 0)
    bound := minO bf.bound spans
    condNodes := bf.condNodes + own
    tagged := bf.tagged || hasConds }
  -- As if used alone, but the nesting is the body's own: the reference level of `s is p`
  -- is not counted here, so a body 128 levels deep loads (and a use of it is too deep).
  patLimits env facts body
  check (facts.condNodes ≤ maxCondNodes) .tooLarge s!"conditions of more than {maxCondNodes} nodes"
  for e in es do check (exprDepth env e ≤ maxNesting) .tooLarge s!"nested deeper than {maxNesting} levels"
  textsLength (condTexts conds)
  -- The load cost (rules.md §7.8): the definition is built for its ambiguity check, so it counts as a use.
  check (spent + useCost env body ≤ LoadEval.budget) .tooLarge
    s!"the patterns of this schema cost more than the load budget of {LoadEval.budget}"
  -- Step 5
  capRanges env fuel body
  let ivs := capIv env fuel body
  let ctx5 := ctx.map fun (x, v) => (x, { v with iv := ivs.lookup x })
  for e in es do let _ ← LoadEval.iv env fuel ctx5 e
  -- Step 6
  let start := if hasConds then 1 else 0
  let (x, _) := compilePat env fuel body start
  let x ← x
  if hasConds then
    let scope := x.caps
    let cs := conds.filterMap fun c => match c.body with
      | .expr e => some (e, c.msg)
      | .is _ _ => none
    return (⟨facts, .tag 0 x.core, x.checks ++ [.conds 0 scope cs]⟩, tbl)
  return (⟨facts, x.core, x.checks⟩, tbl)

/-! ## Types -/

/-- The scalar types a binder may name (draft, "Binders"). -/
def scalarKind? : String → Option Kind
  | "String" => some .text
  | "Bytes" => some .bytes
  | "Int8" | "Int16" | "Int32" | "Int64" | "UInt8" | "UInt16" | "UInt32" => some .int
  | "Int" | "UInt64" | "Decimal" | "Float32" | "Float64" => some (.cmp "")
  | _ => none

def Ty.strip : Ty → Ty
  | .paren t => t.strip
  | t => t

/-- A type definition of the file: name, parameters, body. -/
abbrev Types := List (String × List String × Ty)

/-- The types of the prelude, which every file may name without defining them. -/
def preludeTypes : List String :=
  ["String", "Bytes", "Bool", "Decimal", "Int", "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32",
   "UInt64", "Float32", "Float64", "Any", "Array", "Map", "Maybe", "Result", "Secret", "Stream"]

/-- The type names a type names, spreads included. -/
def Ty.names : Ty → List String
  | .var _ => []
  | .ref n as => n :: as.attach.flatMap fun ⟨a, _⟩ => a.names
  | .record _ ms ks => (ms.filterMap fun | .spread n => some n | _ => none) ++ ks.attach.flatMap fun ⟨k, _⟩ => k.names
  | .variant _ as ks => (as.filterMap fun | .spread n => some n | _ => none) ++ ks.attach.flatMap fun ⟨k, _⟩ => k.names
  | .paren t => t.names
termination_by t => sizeOf t
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The parameters a type names that aren't among `ps`, the parameters its definition has. -/
def Ty.strays (ps : List String) : Ty → List String
  | .var p => if ps.contains p then [] else [p]
  | .ref _ as => as.attach.flatMap fun ⟨a, _⟩ => a.strays ps
  | .record _ _ ks => ks.attach.flatMap fun ⟨k, _⟩ => k.strays ps
  | .variant _ _ ks => ks.attach.flatMap fun ⟨k, _⟩ => k.strays ps
  | .paren t => t.strays ps
termination_by t => sizeOf t
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/--
The first name the file doesn't define that the names `todo` reach, through
the types of the file they name, each looked at once (`seen`): a type, or a
parameter a reached type doesn't have. `fuel` is the names there are to
look at.
-/
def reachUndefined (types : Types) : Nat → List String → List String → Option String
  | 0, _, _ => none
  | _ + 1, [], _ => none
  | n + 1, x :: todo, seen =>
    if seen.contains x || preludeTypes.contains x then reachUndefined types n todo seen
    else match types.lookup x with
      | some (ps, body) => match (body.strays ps).head? with
        | some p => some p
        | none => reachUndefined types n (todo ++ body.names) (x :: seen)
      | none => some x

/--
A type with a rule whose shape reaches a type the file doesn't define, or a
parameter the type doesn't have (`closed < T tring >`), directly or through
the types it names: `rule-invalid` in a runner, in the first step (rules.md
Appendix A, "What a runner leaves out"). `ps`: the type's parameters.
-/
def undefinedOf (types : Types) (ps : List String) (body : Ty) : Option String :=
  let fuel := body.names.length + types.foldl (fun n (_, _, t) => n + t.names.length) 0 + 1
  match (body.strays ps).head? with
  | some p => some p
  | none => reachUndefined types fuel body.names []

/-! ### Without the fuel, for the compiled code

`undefinedOf` adds up the names of every type of the file for its fuel, at
each type with a rule, which takes time quadratic in the types.
`reachUndefinedRun` is `reachUndefined` by recursion on what is left to
look at (`left`): the names still to do, and those of the types not looked
at yet. Each step lowers it, so `undefinedOf`'s fuel, which is more, never
runs out (`reachUndefined_eq_run`); the compiled code runs
`undefinedOfFast` (`undefinedOf_eq_fast`).
-/

/-- The names of the types whose names aren't in `seen`. -/
def namesLeft (seen : List String) : Types → Nat
  | [] => 0
  | (n, _, t) :: types => (if seen.contains n then 0 else t.names.length) + namesLeft seen types

theorem namesLeft_cons_le (x : String) (seen : List String) :
    ∀ types : Types, namesLeft (x :: seen) types ≤ namesLeft seen types
  | [] => Nat.le_refl _
  | (n, _, t) :: types => by
    have := namesLeft_cons_le x seen types
    simp only [namesLeft, List.contains_cons]
    by_cases h1 : (n == x) = true <;> simp only [h1, Bool.true_or, Bool.false_or, ite_true] <;> split <;> omega

/-- Looking at a type `x` not seen yet takes its names off what is left. -/
theorem namesLeft_lookup {x : String} {seen : List String} (hx : seen.contains x = false) :
    ∀ {types : Types} {ps : List String} {body : Ty}, types.lookup x = some (ps, body) →
      body.names.length + namesLeft (x :: seen) types ≤ namesLeft seen types
  | [], _, _, h => by simp at h
  | (n, ps', t) :: types, ps, body, h => by
    simp only [List.lookup_cons] at h
    simp only [namesLeft, List.contains_cons]
    by_cases hn : (x == n) = true
    · simp only [hn, Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      have hnx : n = x := (beq_iff_eq.mp hn).symm
      subst hnx
      have := namesLeft_cons_le n seen types
      have hx' : n ∉ seen := by simpa using hx
      simp [hx']
      omega
    · have hnx : (n == x) = false := by
        simp only [Bool.not_eq_true] at hn; rw [beq_eq_false_iff_ne] at hn ⊢; exact fun h => hn h.symm
      simp only [hn] at h
      have := namesLeft_lookup hx h
      simp only [hnx, Bool.false_or]
      omega

/-- `reachUndefined` without fuel. -/
def reachUndefinedRun (types : Types) (todo seen : List String) : Option String :=
  match todo with
  | [] => none
  | x :: todo =>
    if _h : seen.contains x || preludeTypes.contains x then reachUndefinedRun types todo seen
    else match _hl : types.lookup x with
      | some (ps, body) => match (body.strays ps).head? with
        | some p => some p
        | none => reachUndefinedRun types (todo ++ body.names) (x :: seen)
      | none => some x
termination_by todo.length + namesLeft seen types
decreasing_by
  · simp only [List.length_cons]; omega
  · have := namesLeft_lookup (by simp only [Bool.or_eq_true, not_or] at _h; simpa using _h.1) _hl
    simp; omega

theorem reachUndefined_eq_run (types : Types) :
    ∀ fuel todo seen, todo.length + namesLeft seen types < fuel →
      reachUndefined types fuel todo seen = reachUndefinedRun types todo seen
  | 0, _, _, h => absurd h (Nat.not_lt_zero _)
  | _ + 1, [], _, _ => by rw [reachUndefinedRun]; rfl
  | n + 1, x :: todo, seen, hf => by
    rw [reachUndefined, reachUndefinedRun]
    split
    · next h =>
      exact reachUndefined_eq_run types n todo seen (by simp at hf; omega)
    · next h =>
      have hx : seen.contains x = false := by simp only [Bool.or_eq_true, not_or] at h; simpa using h.1
      cases hl : types.lookup x with
      | none => simp only
      | some v =>
        obtain ⟨ps, body⟩ := v
        have := namesLeft_lookup hx hl
        simp only
        split
        · rfl
        · exact reachUndefined_eq_run types n _ _ (by simp at hf ⊢; omega)

theorem namesLeft_nil_le : ∀ (types : Types) (k : Nat),
    namesLeft [] types + k ≤ types.foldl (fun n (_, _, t) => n + t.names.length) k
  | [], _ => by simp [namesLeft]
  | (n, ps, t) :: types, k => by
    have := namesLeft_nil_le types (k + t.names.length)
    simp only [namesLeft, List.foldl_cons, List.contains_nil, Bool.false_eq_true, ite_false] at this ⊢
    omega

/-- `undefinedOf` without counting the names of every type. -/
def undefinedOfFast (types : Types) (ps : List String) (body : Ty) : Option String :=
  match (body.strays ps).head? with
  | some p => some p
  | none => reachUndefinedRun types body.names []

@[csimp] theorem undefinedOf_eq_fast : @undefinedOf = @undefinedOfFast := by
  funext types ps body
  unfold undefinedOf undefinedOfFast
  split
  · rfl
  · exact reachUndefined_eq_run types _ _ _ (by have := namesLeft_nil_le types 0; omega)

/--
A variant's cases with their argument types, its spreads copied in where
they are written (core §9); none when a spread names no variant of the file
or the spreads go deeper than `fuel` (a cycle, which core §14 rejects).
-/
def spreadCases (types : Types) : Nat → List Alt → List Ty → Option (List (String × List Ty))
  | 0, _, _ => none
  | _ + 1, [], _ => some []
  | n + 1, .case t k :: as, ks => do
    let rest ← spreadCases types (n + 1) as (ks.drop k)
    return (t, ks.take k) :: rest
  | n + 1, .spread s :: as, ks => do
    let copied ← match types.lookup s with
      | some (_, body) => match body.strip with
        | .variant _ as' ks' => spreadCases types n as' ks'
        | _ => none
      | none => none
    let rest ← spreadCases types (n + 1) as ks
    return copied ++ rest
termination_by n as => (n, as.length)

/-- The case `tag` of a closed variant with that one case, its spreads counted (rules.md §4.2). -/
def oneCase? (types : Types) (ty : Ty) (tag : String) : Option (List Ty) :=
  match ty.strip with
  | .ref n [] => match types.lookup n with
    | some (_, body) => match body with
      | .variant true as ks =>
        match spreadCases types (types.length + 1) as ks with
        | some [(t, args)] => if t == tag then some args else none
        | _ => none
      | _ => none
    | none => none
  | _ => none

/-- Step 2 for a binder: it fits the case's argument types. The names it binds, with their types. -/
def binderFits (types : Types) : Nat → Binder → List Ty → Load (List (String × String))
  | 0, _, _ => invalid "binders nested too deep"
  | n + 1, .mk tag subs, args => do
    check (subs.length == args.length) .invalid s!"the binder {tag} has {subs.length} arguments, the case {args.length}"
    (subs.zip args).foldlM (fun acc (s, ty) => match s with
      | .skip => .ok acc
      | .name x => match ty.strip with
        | .ref t [] => if (scalarKind? t).isSome then .ok (acc ++ [(x, t)])
            else invalid s!"{x} names an argument of type {t}: only String, Bytes and numbers can be named"
        | _ => invalid s!"{x} names an argument that isn't a scalar: write _"
      | .bind b => match oneCase? types ty b.tag with
        | some ks => do return acc ++ (← binderFits types n b ks)
        | none => invalid s!"{b.tag}(…) goes only into a closed variant with that one case") []

/-- The variable of a named argument of type `t`. -/
def argVar (t : String) : Var :=
  match scalarKind? t with
  | some (.cmp _) => { kind := .cmp t }
  | some k => { kind := k, iv := Iv.ofType? t }
  | none => { kind := .text }

/-! ## Examples (step 7): the shape -/

/-- A whole number by spelling: digits with an optional `-`, no fraction or exponent (core §15). -/
def wholeLit (s : String) : Option Int :=
  let whole (ds : List Char) : Bool := ds != [] && ds.all isDigit && (ds.head? != some '0' || ds == ['0'])
  match s.toList with
  | '-' :: ds => if whole ds then some (-(digitsValue 10 ds : Int)) else none
  | ds => if whole ds then some (digitsValue 10 ds : Int) else none

/-- Whether a value fits a type (the prelude's types, the file's types; parameters take any value). -/
def fits (types : Types) : Nat → Ty → Value → Bool
  | 0, _, _ => true
  | n + 1, ty, v =>
    let fit := fits types n
    match ty, v with
    | .paren t, v => fit t v
    | .var _, _ => true
    | .ref "String" [], .str _ => true
    | .ref "Bytes" [], .bytes _ => true
    | .ref "Int" [], .num s => (wholeLit s).isSome
    | .ref "UInt64" [], .num s => (wholeLit s).any fun i => 0 ≤ i && i < 2 ^ 64
    | .ref "Decimal" [], .num _ => true
    | .ref "Float32" [], .num _ | .ref "Float64" [], .num _ => true
    | .ref "Float32" [], .variant t [] | .ref "Float64" [], .variant t [] =>
      t == "NaN" || t == "Infinity" || t == "NegInfinity"
    | .ref "Bool" [], .variant t [] => t == "True" || t == "False"
    | .ref "Maybe" [_], .variant "None" [] => true
    | .ref "Maybe" [a], .variant "Some" [x] => fit a x
    | .ref "Result" [a, _], .variant "Ok" [x] => fit a x
    | .ref "Result" [_, b], .variant "Err" [x] => fit b x
    | .ref "Array" [a], .arr xs => xs.attach.all fun ⟨x, _⟩ => fit a x
    | .ref "Map" [a], .record fs => fs.attach.all fun ⟨(_, x), _⟩ => fit a x
    | .ref "Any" [], _ => true
    | .ref "Secret" [a], x => fit a x
    | .ref t [], .num s =>
      match Iv.ofType? t with
      | some i => (wholeLit s).any fun x => i.lo ≤ x && x ≤ i.hi
      | none => match types.lookup t with
        | some (_, body) => fit body (.num s)
        | none => false
    | .ref t _, v =>
      if ["String", "Bytes", "Int", "UInt64", "Decimal", "Float32", "Float64", "Bool", "Maybe", "Result",
          "Array", "Map", "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32"].contains t then false
      else match types.lookup t with
        | some (_, body) => fit body v
        | none => true
    | .record closed ms ks, .record fs =>
      let fields := (ms.filterMap fun | .field k o => some (k, o) | .spread _ => none).zip ks
      let spreads := ms.any fun | .spread _ => true | _ => false
      fields.all (fun ((k, o), t) => match fs.lookup k with
        | some x => fit t x
        | none => o)
        && (spreads || !closed || fs.all fun (k, _) => fields.any (·.1.1 == k))
    | .variant closed as ks, .variant t xs =>
      match (caseArgs as ks).lookup t with
      | some ts => ts.length == xs.length && (ts.zip xs).all fun (a, x) => fit a x
      | none => !closed || as.any fun | .spread _ => true | _ => false
    | _, _ => false
termination_by n => n

/--
A type definition with a rule: steps 2–7. `tbl`: the functions called so
far, with their kinds; `spent`: the load cost of the uses before this rule.
-/
def loadType [LoadEval] (env : Env) (types : Types) (fuel : Nat) (tbl : KState) (spent : Nat) (name : String)
    (ps : List String) (body : Ty) (r : Rule) : Load (CType × KState) := do
  -- Step 2: place
  -- A variant written directly, whose shape reaches only types the file defines (Appendix A: a runner).
  let cases ← match body, undefinedOf types ps body with
    | .variant _cl as ks, none => pure (caseArgs as ks)
    | _, u => invalid (match u with
      | some n => s!"the type reaches {n}, which this file doesn't define"
      | none => "a rule stands only on a variant written directly as the type")
  check ps.isEmpty .invalid "a rule on a type with parameters"
  check (!r.clauses.isEmpty) .invalid "by without a clause"
  check (r.examples.any (·.ok)) .invalid "a rule needs an ok example"
  check (r.examples.any (!·.ok)) .invalid "a rule needs a bad example"
  -- Beside a tag clause, which rejects every payload, no clause for a case with one can be reached.
  let tagged := r.clauses.any (· matches .tag _ _)
  let mut seen : List String := []
  let mut binds : List (List (String × String)) := []
  for c in r.clauses do
    match c with
    | .case b _ =>
      check (!seen.contains b.tag) .invalid s!"two clauses for the case {b.tag}"
      seen := b.tag :: seen
      match cases.lookup b.tag with
      | some args =>
        check (!tagged || args.isEmpty) .invalid s!"the tag clause rejects every {b.tag}(…): this clause can't be reached"
        binds := binds ++ [← binderFits types (fuel + 1) b args]
      | none => invalid s!"the type has no case {b.tag}"
    | .tag _ _ =>
      check (!seen.contains "") .invalid "two tag clauses"
      seen := "" :: seen
      binds := binds ++ [[]]
  -- Step 3: scope and kinds
  let ((), tbl) ← (do
      for (c, bs) in r.clauses.zip binds do
        match c with
        | .tag p _ => let _ ← scopePat env fuel false [] p
        | .case _ conds =>
          need (bs.map (·.1)).Nodup s!"a name bound twice in a binder"
          let mut ctx : List (String × Var) := bs.map fun (x, t) => (x, argVar t)
          for cd in conds do
            match cd.body with
            | .is x p =>
              match ctx.lookup x with
              | some v => need (!v.capture && v.kind == .text) s!"is stands only on a bound String argument"
              | none => bad s!"{x} is not bound"
              let caps ← scopePat env fuel false (ctx.map (·.1)) p
              ctx := ctx ++ captureVars p caps
            | .expr e => condKind env fuel ctx e
      : KindM Unit).run tbl
  textsChars (ruleTexts r)
  -- Step 4: size
  for c in r.clauses do
    match c with
    | .tag p _ =>
      let f := patFacts env p
      patLimits env f p
      check (f.condNodes ≤ maxCondNodes) .tooLarge s!"conditions of more than {maxCondNodes} nodes"
    | .case b conds =>
      check (b.depth ≤ maxNesting) .tooLarge s!"binder nested deeper than {maxNesting} levels"
      let mut nodes := 0
      let mut isCount := 0
      for cd in conds do
        match cd.body with
        | .is _ p =>
          isCount := isCount + 1
          check (isCount ≤ maxIsPerClause) .tooLarge s!"more than {maxIsPerClause} 'is' conditions in one clause"
          let f := patFacts env p
          patLimits env f p
          nodes := nodes + f.condNodes
        | .expr e =>
          check (exprDepth env e ≤ maxNesting) .tooLarge s!"nested deeper than {maxNesting} levels"
          nodes := nodes + exprNodes env e
      check (nodes ≤ maxCondNodes) .tooLarge s!"conditions of more than {maxCondNodes} nodes"
  check ((r.examples.filter (·.ok)).length ≤ maxExamples && (r.examples.filter (!·.ok)).length ≤ maxExamples)
    .tooLarge s!"more than {maxExamples} examples of one kind"
  textsLength (ruleTexts r)
  -- The load cost (rules.md §7.8): this rule's uses on top of the file's so far, before any automaton is built.
  check (spent + ruleCost env r.clauses ≤ LoadEval.budget) .tooLarge
    s!"the patterns of this schema cost more than the load budget of {LoadEval.budget}"
  -- Step 5: intervals
  for (c, bs) in r.clauses.zip binds do
    match c with
    | .tag p _ => capRanges env fuel p
    | .case _ conds =>
      let mut ctx : List (String × Var) := bs.map fun (x, t) => (x, argVar t)
      for cd in conds do
        match cd.body with
        | .is _ p =>
          capRanges env fuel p
          let ivs := capIv env fuel p
          ctx := ctx ++ (captureVars p ((expand env fuel 0 p).caps.map fun c => (c.name, c.int))).map
            fun (x, v) => (x, { v with iv := ivs.lookup x })
        | .expr e => let _ ← LoadEval.iv env fuel ctx e
  -- Step 6: patterns
  let mut tagRule : Option IsC := none
  let mut compiled : List (Binder × List CCond) := []
  for c in r.clauses do
    match c with
    | .tag p msg =>
      let (x, A) := compilePat env fuel p
      let x ← x
      check A.onlyTags .invalid "a tag pattern accepts a text that isn't a tag"
      tagRule := some ⟨"", A, x.next, none, x.checks, [], msg⟩
    | .case b conds =>
      let es := condExprs conds
      let mut out : List CCond := []
      for cd in conds do
        match cd.body with
        | .expr e => out := out ++ [.expr e cd.msg]
        | .is x p =>
          let (ex, A) := compilePat env fuel p
          let ex ← ex
          out := out ++ [.is ⟨x, A, ex.next, minO (patFacts env p).bound (wholeBound p es), ex.checks, ex.caps, cd.msg⟩]
      compiled := compiled ++ [(b, out)]
  -- Step 7: examples
  for e in r.examples do
    check (fits types (fuel + 1) body e.value) .invalid "an example that doesn't fit the type"
  return (⟨name, tagRule, compiled⟩, tbl)

/-! ## Files -/

/-- Every function called anywhere in the file. -/
def calls : Expr → List String
  | .call f as => f :: as.attach.flatMap fun ⟨a, _⟩ => calls a
  | .paren a | .neg a | .not a | .set a _ => calls a
  | .bin _ a b | .cmp _ a b | .and a b | .or a b => calls a ++ calls b
  | .range a b c | .ite a b c => calls a ++ calls b ++ calls c
  | _ => []
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

def patCalls : Pat → List String
  | .group p | .opt p | .star p | .count p _ _ => patCalls p
  | .cap _ p r => patCalls p ++ (match r with | some (lo, hi) => calls lo ++ calls hi | none => [])
  | .seq ps | .alt ps => ps.attach.flatMap fun ⟨p, _⟩ => patCalls p
  | _ => []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

def condCalls (c : Cond) : List String :=
  match c.body with
  | .is _ p => patCalls p
  | .expr e => calls e

def defCalls : Def → List String
  | .fn _ _ body => calls body
  | .pat _ body conds => patCalls body ++ conds.flatMap condCalls
  | .type _ _ _ (some r) => r.clauses.flatMap fun
    | .case _ cs => cs.flatMap condCalls
    | .tag p _ => patCalls p
  | _ => []

/-- A name defined twice (classes, patterns and functions share one namespace). -/
def fresh (env : Env) (n : String) : Load Unit :=
  check (env.lookup n).isNone .invalid s!"{n} is defined twice"

/--
Loads the definitions in order. The table of the functions called so far
(`KState`) goes from one definition to the next: a function's first call
fixes its parameters' kinds for the whole file (rules.md §6.4). So does the
load cost spent so far (`spent`).
-/
def loadDefs [LoadEval] (types : Types) (fuel : Nat) :
    Env → List CType → List String → KState → Nat → List Def → Load (Env × List CType)
  | env, acc, _, _, _, [] => .ok (env, acc)
  | env, acc, seenTypes, tbl, spent, d :: ds => do
    match d with
    | .cls n items =>
      fresh env n
      let s ← loadClass env items
      loadDefs types fuel ((n, .cls s) :: env) acc seenTypes tbl spent ds
    | .fn n ps body =>
      fresh env n
      let F ← loadFn env ps body
      loadDefs types fuel ((n, .fn F) :: env) acc seenTypes tbl spent ds
    | .pat n body conds =>
      fresh env n
      let P ← loadPat env fuel tbl spent body conds
      loadDefs types fuel ((n, .pat P.1) :: env) acc seenTypes P.2 (spent + useCost env body) ds
    | .type n ps body r =>
      check (!seenTypes.contains n) .invalid s!"the type {n} is defined twice"
      match r with
      | some r =>
        let t ← loadType env types fuel tbl spent n ps body r
        loadDefs types fuel env (acc ++ [t.1]) (n :: seenTypes) t.2 (spent + ruleCost env r.clauses) ds
      | none => loadDefs types fuel env (acc ++ [⟨n, none, []⟩]) (n :: seenTypes) tbl spent ds
    | .imp => loadDefs types fuel env acc seenTypes tbl spent ds

/--
`loadDefs` for the compiled code: the types loaded so far last first, and
the names of the definitions and of the types so far in hash sets, so that
a file of many definitions doesn't copy the list of types or look through
the names for each one (`loadDefs_eq_fast`).
-/
def loadDefsGo [LoadEval] (types : Types) (fuel : Nat) :
    Env → Std.HashSet String → List CType → Std.HashSet String → KState → Nat → List Def → Load (Env × List CType)
  | env, _, racc, _, _, _, [] => .ok (env, racc.reverse)
  | env, names, racc, seenTypes, tbl, spent, d :: ds => do
    match d with
    | .cls n items =>
      check (!names.contains n) .invalid s!"{n} is defined twice"
      let s ← loadClass env items
      loadDefsGo types fuel ((n, .cls s) :: env) (names.insert n) racc seenTypes tbl spent ds
    | .fn n ps body =>
      check (!names.contains n) .invalid s!"{n} is defined twice"
      let F ← loadFn env ps body
      loadDefsGo types fuel ((n, .fn F) :: env) (names.insert n) racc seenTypes tbl spent ds
    | .pat n body conds =>
      check (!names.contains n) .invalid s!"{n} is defined twice"
      let P ← loadPat env fuel tbl spent body conds
      loadDefsGo types fuel ((n, .pat P.1) :: env) (names.insert n) racc seenTypes P.2 (spent + useCost env body) ds
    | .type n ps body r =>
      check (!seenTypes.contains n) .invalid s!"the type {n} is defined twice"
      match r with
      | some r =>
        let t ← loadType env types fuel tbl spent n ps body r
        loadDefsGo types fuel env names (t.1 :: racc) (seenTypes.insert n) t.2 (spent + ruleCost env r.clauses) ds
      | none => loadDefsGo types fuel env names (⟨n, none, []⟩ :: racc) (seenTypes.insert n) tbl spent ds
    | .imp => loadDefsGo types fuel env names racc seenTypes tbl spent ds

def loadDefsFast [LoadEval] (types : Types) (fuel : Nat) (env : Env) (acc : List CType) (seenTypes : List String)
    (tbl : KState) (spent : Nat) (ds : List Def) : Load (Env × List CType) :=
  loadDefsGo types fuel env (Std.HashSet.ofList (env.map (·.1))) acc.reverse (Std.HashSet.ofList seenTypes) tbl
    spent ds

theorem lookup_isSome_eq (env : Env) (x : String) : (env.lookup x).isSome = (env.map (·.1)).contains x := by
  induction env with
  | nil => rfl
  | cons e env ih =>
    obtain ⟨n, v⟩ := e
    simp only [List.lookup_cons, List.map_cons, List.contains_cons]
    by_cases h : (x == n) = true
    · simp [h]
    · simp only [Bool.not_eq_true] at h
      simp [h, ih]

theorem loadDefsGo_eq [LoadEval] (types : Types) (fuel : Nat) :
    ∀ (ds : List Def) (env : Env) (names : Std.HashSet String) (racc : List CType) (seenH : Std.HashSet String)
      (seenL : List String) (tbl : KState) (spent : Nat),
      (∀ x, names.contains x = (env.lookup x).isSome) → (∀ x, seenH.contains x = seenL.contains x) →
      loadDefsGo types fuel env names racc seenH tbl spent ds = loadDefs types fuel env racc.reverse seenL tbl spent ds
  | [], _, _, _, _, _, _, _, _, _ => rfl
  | d :: ds, env, names, racc, seenH, seenL, tbl, spent, hn, hs => by
    have hins : ∀ n (e : Entry) x, (names.insert n).contains x = (((n, e) :: env).lookup x).isSome := by
      intro n e x
      rw [Std.HashSet.contains_insert, hn, lookup_isSome_eq, lookup_isSome_eq]
      rw [Bool.beq_comm]; simp
    have hsins : ∀ n x, (seenH.insert n).contains x = (n :: seenL).contains x := by
      intro n x
      rw [Std.HashSet.contains_insert, hs]
      by_cases h : n = x <;> simp [h, Ne.symm]
    have hfresh : ∀ n, (!names.contains n) = (env.lookup n).isNone := by
      intro n; rw [hn]; cases env.lookup n <;> rfl
    cases d with
    | cls n items =>
      simp only [loadDefsGo, loadDefs, fresh, hfresh]
      congr 1; funext _; congr 1; funext s
      exact loadDefsGo_eq types fuel ds _ _ _ _ _ _ _ (hins n _) hs
    | fn n ps body =>
      simp only [loadDefsGo, loadDefs, fresh, hfresh]
      congr 1; funext _; congr 1; funext F
      exact loadDefsGo_eq types fuel ds _ _ _ _ _ _ _ (hins n _) hs
    | pat n body conds =>
      simp only [loadDefsGo, loadDefs, fresh, hfresh]
      congr 1; funext _; congr 1; funext P
      exact loadDefsGo_eq types fuel ds _ _ _ _ _ _ _ (hins n _) hs
    | type n ps body r =>
      simp only [loadDefsGo, loadDefs, hs]
      congr 1; funext _
      cases r with
      | some r =>
        simp only
        congr 1; funext t
        rw [loadDefsGo_eq types fuel ds _ _ _ _ _ _ _ hn (hsins n), List.reverse_cons]
      | none =>
        simp only
        rw [loadDefsGo_eq types fuel ds _ _ _ _ _ _ _ hn (hsins n), List.reverse_cons]
    | imp => exact loadDefsGo_eq types fuel ds _ _ _ _ _ _ _ hn hs

@[csimp] theorem loadDefs_eq_fast : @loadDefs = @loadDefsFast := by
  funext inst types fuel env acc seenTypes tbl spent ds
  unfold loadDefsFast
  rw [loadDefsGo_eq types fuel ds env _ acc.reverse _ seenTypes tbl spent
    (fun x => by rw [Std.HashSet.contains_ofList, lookup_isSome_eq]) (fun x => Std.HashSet.contains_ofList),
    List.reverse_reverse]

/--
The load cost of a file's definitions (rules.md §7.8): what `loadDefs` adds
to `spent`, read off the definitions `env` it returns. Names are defined
once and only after the definitions they name, so each use sees in `env`
the entries it saw when it was loaded. A compile adds it to the schema's
cost so far (D2 revised: one budget per schema, shared by its files).
-/
def defsCost (env : Env) (ds : List Def) : Nat :=
  (ds.map fun
    | .pat _ body _ => useCost env body
    | .type _ _ _ (some r) => ruleCost env r.clauses
    | _ => 0).sum

/-! ## Text literals -/

/-- The text literals of an expression (`"…"` and the default of `x ?? "…"`). -/
def Expr.texts : Expr → List String
  | .str s => [s]
  | .dflt _ (.str s) => [s]
  | .call _ as => as.attach.flatMap fun ⟨a, _⟩ => a.texts
  | .paren a | .neg a | .not a | .set a _ => a.texts
  | .bin _ a b | .cmp _ a b | .and a b | .or a b => a.texts ++ b.texts
  | .range a b c | .ite a b c => a.texts ++ b.texts ++ c.texts
  | _ => []
termination_by e => sizeOf e
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

/-- The text literals of a pattern: those of its capture ranges' ends. -/
def Pat.texts : Pat → List String
  | .cap _ p r => p.texts ++ (match r with | some (lo, hi) => lo.texts ++ hi.texts | none => [])
  | .group p | .opt p | .star p | .count p _ _ => p.texts
  | .seq ps | .alt ps => ps.attach.flatMap fun ⟨p, _⟩ => p.texts
  | _ => []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

def Cond.texts (cd : Cond) : List String :=
  match cd.body with
  | .is _ p => p.texts
  | .expr e => e.texts

/-- The text literals of a definition's expressions: function bodies, conditions, capture ranges. -/
def Def.texts : Def → List String
  | .fn _ _ body => body.texts
  | .pat _ body conds => body.texts ++ conds.flatMap Cond.texts
  | .type _ _ _ (some r) => r.clauses.flatMap fun
    | .tag p _ => p.texts
    | .case _ conds => conds.flatMap Cond.texts
  | _ => []

/--
Every text literal of the file's expressions is within the string limit of
core §7. The parser's `basicString` already rejects a longer string with the
same code, so this check never fires and changes no verdict. It is here so
that the proofs read the limit off `load`, which the kinds and the 64-bit
intervals of `len` rest on, instead of off the parser.
-/
def checkTexts (ds : List Def) : Load Unit :=
  let limit := ({} : Limits).maxTextLength
  check ((ds.flatMap Def.texts).all (·.length ≤ limit)) .syntax s!"string longer than {limit} characters"

/-- Every function of the file is called somewhere in it: the first one that isn't is `rule-invalid`. -/
def checkCalled (ds : List Def) : Load Unit := do
  let called := ds.flatMap defCalls
  for d in ds do
    if let .fn n _ _ := d then
      check (called.contains n) .invalid s!"the function {n} is never called"

/--
`checkCalled` with the names called in a hash set: looking each function up
in the list of calls takes time quadratic in the functions (R1-M4). The
compiled code runs it (`checkCalled_eq_fast`).
-/
def checkCalledFast (ds : List Def) : Load Unit := do
  let called := Std.HashSet.ofList (ds.flatMap defCalls)
  for d in ds do
    if let .fn n _ _ := d then
      check (called.contains n) .invalid s!"the function {n} is never called"

@[csimp] theorem checkCalled_eq_fast : @checkCalled = @checkCalledFast := by
  funext ds
  simp only [checkCalled, checkCalledFast, Std.HashSet.contains_ofList]

/-- **Loading a rules file**: its compiled rules, or the first error (draft, "Which error is reported first"). -/
def load [LoadEval] (input : Text) : Load Rules := do
  let ds ← parseFile input
  checkTexts ds
  let types : Types := ds.filterMap fun
    | .type n ps body _ => some (n, ps, body)
    | _ => none
  let fuel := 4 * input.length + 64
  let (env, ts) ← loadDefs types fuel [] [] [] [] 0 ds
  checkCalled ds
  return ⟨env.fns, ts, fuel⟩

end Haus.RuleLang
