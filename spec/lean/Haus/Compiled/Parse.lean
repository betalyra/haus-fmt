import Haus.Parser
import Std.Data.HashSet
import Haus.Packages.Names
import Haus.Compiled.Syntax

/-!
# Reading a schema file (core §14, `grammar.ebnf`, rules.md §3)

`parse` reads the whole text of a schema file, its imports, types and rules,
into a `File`, or gives the first syntax error in source order (rules.md
§8.1), with its place. It is one parser for what `Haus.SchemaFile.parse`
(types) and `Haus.RuleLang.parseFile` (rules) read apart.

Strings and example values are read by the data parser (`Parser.basicString`,
`Parser.value`), so they follow the haus grammar exactly. Nesting is limited
while reading: 128 levels of a type (`type-too-deep`, core §14) and 128 of a
pattern, an expression or a binder (`rule-too-large`, rules.md §7.6), so the
parser may recurse for nesting; it loops over everything else, and gathers
nodes in flat arrays (`Haus.Compiled.Syntax`).

The parser keeps the offset of what is left beside it, so that every place
is known where it is read and nothing is ever measured from the start again
(core §14, "The work of loading").

Like the other parsers of the model, every function is total: recursion
takes fuel, in proportion to the text, and running out is a bug
(`out-of-fuel`), not an answer.
-/

namespace Haus.Compiled
open Haus

namespace Parse

/-- What is left of the text, its offset, and what is being gathered. -/
structure St where
  rest : Text
  off : Nat
  /-- The nodes of the expression being read. -/
  es : Array ENode := #[]
  /-- The nodes of the pattern being read. -/
  ps : Array PNode := #[]
  /-- The nodes of the type being read. -/
  ts : Array TNode := #[]
  /-- The captures, parameters and binder names read, with their places (rules.md §3.1). -/
  locals : Array (String × Nat) := #[]
  unknownAttrs : Array Attr := #[]

abbrev P := EStateM Err St

def failAt {α : Type} (code : Code) (reason : String) (off : Nat) : P α := throw { code, reason, off }
def fail {α : Type} (code : Code) (reason : String) : P α := do failAt code reason (← get).off

/-- What stands at the start of `t`, for a message. -/
def found (t : Text) : String :=
  match t with
  | c :: _ => if isIdentChar c then s!"'{msgText (String.ofList (t.takeWhile isIdentChar))}'" else Parser.describe t
  | [] => "end of file"

def expected {α : Type} (what : String) (code : Code := .schemaSyntax) : P α := do
  fail code s!"expected {what}, found {found (← get).rest}"

/-- Goes `k` characters on. -/
def adv (k : Nat) : P Unit := modify fun s => { s with rest := s.rest.drop k, off := s.off + k }

/-! ## Blanks -/

inductive Ws where
  | blank
  | line
  | comment (depth start : Nat)

/--
Skips blanks, line breaks and comments (`ws`, the data grammar's, with the
codes of core §4), counting: the text after them and its offset.
-/
def wsGo : Ws → Text → Nat → Except Err (Text × Nat)
  | .blank, ' ' :: r, o | .blank, '\t' :: r, o | .blank, '\n' :: r, o => wsGo .blank r (o + 1)
  | .blank, '\r' :: '\n' :: r, o => wsGo .blank r (o + 2)
  | .blank, '\r' :: _, o => .error { code := .loneCarriageReturn, reason := "carriage return without a line feed", off := o }
  | .blank, '/' :: '/' :: r, o => wsGo .line r (o + 2)
  | .blank, '/' :: '*' :: r, o => wsGo (.comment 1 o) r (o + 2)
  | .blank, '/' :: _, o => .error { code := .straySlash, reason := "unexpected '/' (comments are // or /* */)", off := o }
  | .blank, t, o => .ok (t, o)
  | .line, [], o => .ok ([], o)
  | .line, '\n' :: r, o => wsGo .blank r (o + 1)
  | .line, '\r' :: '\n' :: r, o => wsGo .blank r (o + 2)
  | .line, c :: r, o =>
    if c == '\r' then .error { code := .loneCarriageReturn, reason := "carriage return without a line feed", off := o }
    else if isBidi c then .error { code := .bidiControl, reason := "raw bidirectional control character in comment", off := o }
    else if isRawControl c && c != '\t' then
      .error { code := .controlCharacter, reason := "raw control character in comment", off := o }
    else wsGo .line r (o + 1)
  | .comment _ start, [], _ => .error { code := .unterminatedComment, reason := "unterminated block comment", off := start }
  | .comment d start, '/' :: '*' :: r, o => wsGo (.comment (d + 1) start) r (o + 2)
  | .comment d start, '*' :: '/' :: r, o => if d ≤ 1 then wsGo .blank r (o + 2) else wsGo (.comment (d - 1) start) r (o + 2)
  | .comment d start, c :: r, o =>
    if isBidi c then .error { code := .bidiControl, reason := "raw bidirectional control character in comment", off := o }
    else if isRawControl c && c != '\t' && c != '\n' && !(c == '\r' && r.head? == some '\n') then
      .error (if c == '\r' then { code := .loneCarriageReturn, reason := "carriage return without a line feed", off := o }
        else { code := .controlCharacter, reason := "raw control character in comment", off := o })
    else wsGo (.comment d start) r (o + 1)

def ws : P Unit := do
  let s ← get
  match s.rest with
  | c :: _ =>
    if c == ' ' || c == '\n' || c == '\t' || c == '\r' || c == '/' then
      match wsGo .blank s.rest s.off with
      | .ok (r, o) => set { s with rest := r, off := o }
      | .error e => throw e
  | [] => pure ()

/-! ## Words, punctuation, numbers, strings -/

def isStart (c : Char) : Bool := isUpper c || isLowerStart c

/-- The word at the start of `t`: `[A-Za-z_][A-Za-z0-9_]*`, or `""`. -/
def wordAt (t : Text) : String :=
  match t with
  | c :: _ => if isStart c then String.ofList (t.takeWhile isIdentChar) else ""
  | [] => ""

def startsWith (w t : Text) : Bool := match w, t with
  | [], _ => true
  | _ :: _, [] => false
  | a :: w, b :: t => a == b && startsWith w t

/-- Whether the word `w` stands at the start of `t`, whole. -/
def hasWord (w : String) (t : Text) : Bool :=
  let l := w.toList
  startsWith l t && !((t.drop l.length).head?.any isIdentChar)

/-- After blanks, whether the word `w` comes next. -/
def isWord (w : String) : P Bool := do ws; return hasWord w (← get).rest

def keyword (w : String) : P Unit := do
  if ← isWord w then adv w.length else expected s!"'{w}'"

/-- After blanks, whether the character `c` comes next. -/
def isNext (c : Char) : P Bool := do
  ws
  match (← get).rest with
  | d :: _ => return c == d
  | [] => return false

def punct (c : Char) : P Unit := do
  if ← isNext c then adv 1 else expected s!"'{c}'"

/-- After blanks, whether `..` comes next. -/
def isDots : P Bool := do
  ws
  match (← get).rest with
  | '.' :: '.' :: _ => return true
  | _ => return false

/-- A name (rules.md §3.1): `[a-z_][A-Za-z0-9_]*`, not `_`, a word, `import` or a built-in character set. -/
def name (what : String) : P String := do
  ws
  let t := (← get).rest
  match t with
  | c :: _ =>
    if isLowerStart c then
      let w := wordAt t
      if w != "_" && !RuleLang.reserved w then adv w.length; return w
    expected what
  | [] => expected what

/-- A type name or tag. -/
def upperName (what : String) : P String := do
  ws
  let t := (← get).rest
  match t with
  | c :: _ => if isUpper c then let w := wordAt t; adv w.length; return w else expected what
  | [] => expected what

/-- After a number: not a letter, a digit, a `_`, or a `.` that doesn't start `..` (rules.md §3.2). -/
def endsNumber : Text → Bool
  | c :: r => !(isIdentChar c || (c == '.' && r.head? != some '.'))
  | [] => true

/-- `nat`: a count, or a literal without its fraction. -/
def nat : P Nat := do
  match Parser.lexInt (← get).rest with
  | some (ds, r) =>
    if !endsNumber r then expected "a whole number (decimal, no leading zeros, no fraction)"
    let n := ds.length
    if n > 1000 then fail .numberTooLong "a number of more than 1000 characters"
    modify fun s => { s with rest := r, off := s.off + n }
    return digitsValue 10 (ds.filter (· != '_'))
  | none => expected "a whole number"

/-- `decnum ::= nat [ "." [0-9] ( "_"? [0-9] )* ]`, its sign given. -/
def decnum (neg : Bool) : P Dec := do
  match Parser.lexInt (← get).rest with
  | some (ds, r) =>
    let (fs, r) : Text × Text := match r with
      | '.' :: r' => match Parser.digits isDigit r' with
        | some (fs, r'') => (fs, r'')
        | none => ([], r)
      | _ => ([], r)
    if !endsNumber r then expected "a number (decimal, no leading zeros, no exponent)"
    let n := ds.length + (if fs.isEmpty then 0 else fs.length + 1)
    if n > 1000 then fail .numberTooLong "a number of more than 1000 characters"
    modify fun s => { s with rest := r, off := s.off + n }
    let fd := fs.filter (· != '_')
    return { neg, digits := digitsValue 10 (ds.filter (· != '_') ++ fd), scale := fd.length }
  | none => expected "a number"

/-- The characters of a basic string that closes, its first quote read: up to and with the closing one. -/
def stringLen : Text → Nat → Nat
  | '\\' :: _ :: r, n => stringLen r (n + 2)
  | '"' :: _, n => n + 1
  | _ :: r, n => stringLen r (n + 1)
  | [], n => n

/-- A basic string at the start of what is left. -/
def basicString : P String := do
  let s ← get
  match (Parser.basicString {}).run s.rest with
  | .ok (x, r) => set { s with rest := r, off := s.off + stringLen (s.rest.drop 1) 1 }; return x
  | .error e => throw { code := e.code, reason := e.reason, off := s.off + (s.rest.length - e.remaining) }

/-- After blanks, a basic string. -/
def str : P String := do
  ws
  match (← get).rest with
  | '"' :: _ => basicString
  | _ => expected "a string"

/-! ## Haus values: examples and the arguments of attributes -/

inductive VMode where
  | plain
  | string
  | block
  | line
  | comment (depth : Nat)

/-- The characters of brackets that close, `d` open: up to and with the last closing one. -/
def balanced : VMode → Nat → Text → Nat → Nat
  | _, _, [], n => n
  | .plain, d, '"' :: '"' :: '"' :: r, n => balanced .block d r (n + 3)
  | .plain, d, '"' :: r, n => balanced .string d r (n + 1)
  | .plain, d, '/' :: '/' :: r, n => balanced .line d r (n + 2)
  | .plain, d, '/' :: '*' :: r, n => balanced (.comment 1) d r (n + 2)
  | .plain, d, c :: r, n =>
    if c == '(' || c == '[' || c == '{' then balanced .plain (d + 1) r (n + 1)
    else if c == ')' || c == ']' || c == '}' then if d ≤ 1 then n + 1 else balanced .plain (d - 1) r (n + 1)
    else balanced .plain d r (n + 1)
  | .string, d, '\\' :: _ :: r, n => balanced .string d r (n + 2)
  | .string, d, c :: r, n => balanced (if c == '"' then .plain else .string) d r (n + 1)
  | .block, d, '\\' :: _ :: r, n => balanced .block d r (n + 2)
  | .block, d, '"' :: '"' :: '"' :: r, n => balanced .plain d r (n + 3)
  | .block, d, _ :: r, n => balanced .block d r (n + 1)
  | .line, d, c :: r, n => balanced (if c == '\n' then .plain else .line) d r (n + 1)
  | .comment k, d, '/' :: '*' :: r, n => balanced (.comment (k + 1)) d r (n + 2)
  | .comment k, d, '*' :: '/' :: r, n => balanced (if k ≤ 1 then .plain else .comment (k - 1)) d r (n + 2)
  | .comment k, d, _ :: r, n => balanced (.comment k) d r (n + 1)

def blockLen : Text → Nat → Nat
  | '\\' :: _ :: r, n => blockLen r (n + 2)
  | '"' :: '"' :: '"' :: _, n => n + 3
  | _ :: r, n => blockLen r (n + 1)
  | [], n => n

/-- The length of the haus value at the start of `t`, which the data parser has read. -/
def valueLen (t : Text) : Nat :=
  match t with
  | '"' :: '"' :: '"' :: r => blockLen r 3
  | '"' :: r => stringLen r 1
  | 'x' :: '"' :: r => stringLen r 2
  | c :: _ =>
    if c == '{' || c == '[' then balanced .plain 0 t 0
    else if isUpper c then
      let w := (t.takeWhile isIdentChar).length
      let r := t.dropWhile isIdentChar
      let b := (r.takeWhile isBlank).length
      match r.dropWhile isBlank with
      | r'@('(' :: _) | r'@('{' :: _) => w + b + balanced .plain 0 r' 0
      | _ => w
    else match Parser.lexNumber t with
      | some n => n.literal.length
      | none => 0
  | [] => 0

/-- A haus value (core §3.2, §7), read by the data parser with the default limits. -/
def value (fuel : Nat) : P Value := do
  let s ← get
  match (Parser.value {} fuel ({} : Limits).maxDepth).run s.rest with
  | .ok (v, r) => set { s with rest := r, off := s.off + valueLen s.rest }; return v
  | .error e => throw { code := e.code, reason := e.reason, off := s.off + (s.rest.length - e.remaining) }

/-! ## Expressions (rules.md §3.3) -/

/-- The fixed nesting limit of types, patterns, expressions and binders (core §14, rules.md §7.6). -/
def maxNesting : Nat := 128

/-- One level more of a pattern, an expression or a binder, at `off`. -/
def deeper (d off : Nat) : P Unit :=
  if d + 1 > maxNesting then failAt .ruleTooLarge s!"nested deeper than {maxNesting} levels" off else pure ()

/-- Adds a node of an expression: its index. -/
def pushE (n : ENode) : P Nat := modifyGet fun s => (s.es.size, { s with es := s.es.push n })

/-- `literal ::= "-"? decnum | basic_string`: an element of a set or a default. -/
def lit : P ELit := do
  ws
  match (← get).rest with
  | '"' :: _ => return .str (← basicString)
  | '-' :: c :: _ => if isDigit c then adv 1; return .num (← decnum true) else expected "a literal"
  | c :: _ => if isDigit c then return .num (← decnum false) else expected "a literal"
  | [] => expected "a literal"

/-- `literal ( "," literal )* "}"`, after the `{`. -/
def lits : Nat → Array ELit → P (Array ELit)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    let acc := acc.push (← lit)
    if ← isNext ',' then adv 1; lits n acc
    else punct '}'; return acc

mutual
/-- `expr ::= "if" expr "then" expr "else" expr | disj`, `d` levels deep. -/
def expr : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    if ← isWord "if" then
      deeper d (← get).off
      adv 2
      let c ← expr n (d + 1)
      keyword "then"
      let a ← expr n (d + 1)
      keyword "else"
      let b ← expr n (d + 1)
      pushE (.ite c a b)
    else disjRest n d (← conjRest n d (← neg n d))

def disjRest : Nat → Nat → Nat → P Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, a => do
    if ← isWord "or" then
      adv 2
      let b ← conjRest n d (← neg n d)
      disjRest n d (← pushE (.or a b))
    else return a

def conjRest : Nat → Nat → Nat → P Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, a => do
    if ← isWord "and" then
      adv 3
      let b ← neg n d
      conjRest n d (← pushE (.and a b))
    else return a

/-- `neg ::= "not" neg | cmp` -/
def neg : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    if ← isWord "not" then
      deeper d (← get).off
      adv 3
      pushE (.not (← neg n (d + 1)))
    else cmp n d

def cmp : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let a ← sum n d
    ws
    let op (k : Nat) (o : RuleLang.CmpOp) : P Nat := do adv k; pushE (.cmp o a (← sum n d))
    match (← get).rest with
    | '=' :: '=' :: _ => op 2 .eq
    | '!' :: '=' :: _ => op 2 .ne
    | '<' :: '=' :: _ => op 2 .le
    | '>' :: '=' :: _ => op 2 .ge
    | '<' :: _ => op 1 .lt
    | '>' :: _ => op 1 .gt
    | t =>
      if hasWord "in" t then
        adv 2
        if ← isNext '{' then
          adv 1
          let ls ← lits n #[]
          return ← pushE (.set a ls)
        let lo ← sum n d
        if ← isDots then adv 2 else expected "'..'"
        pushE (.range a lo (← sum n d))
      else return a

/-- `sum ::= term ( ( "+" | "-" ) term )*` -/
def sum : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do sumRest n d (← termRest n d (← unary n d))

def sumRest : Nat → Nat → Nat → P Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, a => do
    ws
    match (← get).rest with
    | '+' :: _ => adv 1; sumRest n d (← pushE (.bin .add a (← termRest n d (← unary n d))))
    | '-' :: _ => adv 1; sumRest n d (← pushE (.bin .sub a (← termRest n d (← unary n d))))
    | _ => return a

def termRest : Nat → Nat → Nat → P Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, a => do
    ws
    match (← get).rest with
    | '*' :: _ => adv 1; termRest n d (← pushE (.bin .mul a (← unary n d)))
    | t =>
      if hasWord "div" t then adv 3; termRest n d (← pushE (.bin .div a (← unary n d)))
      else if hasWord "mod" t then adv 3; termRest n d (← pushE (.bin .mod a (← unary n d)))
      else return a

def unary : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    ws
    let s ← get
    match s.rest with
    | '-' :: _ =>
      adv 1
      ws
      -- A minus whose operand is a number literal itself is a negative literal (§6.2).
      if (← get).rest.head?.any isDigit then pushE (.num (← decnum true))
      else
        deeper d s.off
        pushE (.neg (← unary n (d + 1)))
    | '(' :: _ =>
      deeper d s.off
      adv 1
      let e ← expr n (d + 1)
      punct ')'
      pushE (.paren e)
    | '"' :: _ => pushE (.str (← basicString))
    | c :: _ =>
      if isDigit c then return ← pushE (.num (← decnum false))
      let w := wordAt s.rest
      if w == "len" || w == "has" then
        adv w.length
        if !(← isNext '(') then expected s!"'(' after {w}"
        deeper d s.off
        adv 1
        let as ← args n (d + 1)
        return ← pushE (if w == "len" then .len as else .has as)
      let x ← name "an expression"
      if ← isNext '(' then
        deeper d s.off
        adv 1
        let as ← args n (d + 1)
        return ← pushE (.call x as)
      match (← get).rest with
      | '?' :: '?' :: _ => adv 2; pushE (.dflt x (← lit))
      | _ => pushE (.var x)
    | [] => expected "an expression"

/-- `[ expr ( "," expr )* ] ")"`, after the `(`. -/
def args : Nat → Nat → P (Array Nat)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    if ← isNext ')' then adv 1; return #[]
    argsRest n d #[← expr n d]

def argsRest : Nat → Nat → Array Nat → P (Array Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    if ← isNext ',' then
      adv 1
      let e ← expr n d
      argsRest n d (acc.push e)
    else punct ')'; return acc
end

/-- Reads one expression with `p`: its nodes, the whole last. -/
def exprOf (p : P Nat) : P Exp := do
  modify fun s => { s with es := #[] }
  let _ ← p
  modifyGet fun s => (s.es, { s with es := #[] })

/-! ## Patterns -/

/-- Whether a pattern part starts here: a string, `(`, `{`, or a `pname`. -/
def startsPart (t : Text) : Bool :=
  match t with
  | c :: _ =>
    if c == '"' || c == '(' || c == '{' then true
    else if isLowerStart c then
      let w := wordAt t
      w != "_" && w != "import" && !RuleLang.keywords.contains w
    else false
  | [] => false

def pushP (n : PNode) : P Nat := modifyGet fun s => (s.ps.size, { s with ps := s.ps.push n })

def local' (x : String) (off : Nat) : P Unit := modify fun s => { s with locals := s.locals.push (x, off) }

mutual
/-- `pattern ::= pseq ( "|" pseq )*`, `d` levels deep. -/
def pattern : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let ps ← alts n d #[← pseq n d]
    if ps.size == 1 then return ps[0]! else pushP (.alt ps)

def alts : Nat → Nat → Array Nat → P (Array Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    if ← isNext '|' then
      adv 1
      let p ← pseq n d
      alts n d (acc.push p)
    else return acc

/-- `pseq ::= prep ( ws1 prep )*`: between two parts stands a blank or a comment (rules.md §3.2). -/
def pseq : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let ps ← parts n d #[← prep n d]
    if ps.size == 1 then return ps[0]! else pushP (.seq ps)

def parts : Nat → Nat → Array Nat → P (Array Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    let before ← get
    ws
    let s ← get
    if startsPart s.rest then
      if s.off == before.off then expected "a blank or a comment between two parts of a pattern"
      let p ← prep n d
      parts n d (acc.push p)
    else return acc

/-- `prep ::= pprim [ "?" | "*" [ nat [ ".." [ nat ] ] ] ]`, with no blanks inside. -/
def prep : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let p ← prim n d
    match (← get).rest with
    | '?' :: _ => adv 1; pushP (.opt p)
    | '*' :: r =>
      adv 1
      if r.head?.any isDigit then
        let lo ← nat
        match (← get).rest with
        | '.' :: '.' :: r' =>
          adv 2
          if r'.head?.any isDigit then
            let hi ← nat
            pushP (.count p lo (some hi))
          else pushP (.count p lo none)
        | _ => pushP (.count p lo (some lo))
      else pushP (.star p)
    | _ => return p

def prim : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    ws
    let s ← get
    match s.rest with
    | '"' :: _ =>
      let a ← basicString
      match (← get).rest with
      | '.' :: '.' :: r =>
        adv 2
        if r.head? == some '"' then
          let b ← basicString
          pushP (.range a b)
        else expected "a string after '..' (no blanks inside \"a\"..\"f\")"
      | _ => pushP (.lit a)
    | '(' :: _ =>
      deeper d s.off
      adv 1
      let p ← pattern n (d + 1)
      punct ')'
      pushP (.group p)
    | '{' :: _ =>
      deeper d s.off
      adv 1
      ws
      let o := (← get).off
      let x ← name "a capture name"
      local' x o
      punct ':'
      let p ← pattern n (d + 1)
      if ← isWord "in" then
        adv 2
        let lo ← exprOf (sum n (d + 1))
        if ← isDots then adv 2 else expected "'..'"
        let hi ← exprOf (sum n (d + 1))
        punct '}'
        pushP (.cap x p (some (lo, hi)))
      else
        punct '}'
        pushP (.cap x p none)
    | t =>
      if startsPart t then
        let w := wordAt t
        adv w.length
        pushP (.name w)
      else expected "a pattern"
end

/-- Reads one pattern: its nodes, the whole last. -/
def patOf (n : Nat) : P Pat := do
  modify fun s => { s with ps := #[] }
  let _ ← pattern n 0
  modifyGet fun s => (s.ps, { s with ps := #[] })

/-! ## Attributes (core §14) -/

/-- `value ( "," value )* [","] ")"`, after `(`: the arguments. -/
def attrArgs (fuel start : Nat) : Nat → Array Value → P (Array Value)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    ws
    match (← get).rest with
    | ')' :: _ =>
      if acc.isEmpty then failAt .attributeArguments "an attribute's ( … ) needs at least one value; write the attribute without parentheses" start
      adv 1; return acc
    | [] => failAt .unclosedBracket "unclosed '(' of an attribute" start
    | _ =>
      let acc := acc.push (← value fuel)
      ws
      match (← get).rest with
      | ',' :: _ => adv 1; attrArgs fuel start n acc
      | ')' :: _ => adv 1; return acc
      | _ => fail .missingComma "expected ',' or ')' in the attribute's arguments"

/--
The text of a `@deprecated` (core §9 item 2): like those of rules, at least one
character other than a space and at most 512, none of them a control or bidirectional character, U+2028 or
U+2029, so that tools can show it whole.
-/
def adviceOk (s : String) : Bool := s.length ≤ 512 && s.toList.any (· != ' ') && s.toList.all fun c => !(isRawControl c || isBidi c)

/--
The attributes before a type, field or tag: whether one is `@deprecated`,
and where the first is. One this version defines takes the arguments it
defines, once; any other is accepted as it is and kept for a warning.
-/
def attributes (fuel : Nat) : Nat → Bool → Option Nat → P (Bool × Option Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, dep, first => do
    if !(← isNext '@') then return (dep, first)
    let start := (← get).off
    adv 1
    let w := wordAt (← get).rest
    if w == "" || !isLowerStart (w.toList.headD ' ') then expected "an attribute name after '@', like @deprecated"
    adv w.length
    let after := (← get).off
    ws
    let as ← match (← get).rest with
      | '(' :: _ =>
        if (← get).off != after then failAt .attributeSpace s!"no space is allowed between @{msgText w} and '('" after
        adv 1
        attrArgs fuel start n #[]
      | _ => pure #[]
    if w == "deprecated" then
      if dep then failAt .attributeTwice "@deprecated appears twice here" start
      match as.toList with
      | [] => pure ()
      | [.str t] =>
        if !adviceOk t then
          failAt .attributeArguments "the text of @deprecated has at least one character other than a space, at most 512, and no control or bidirectional character, U+2028 or U+2029" start
      | _ => failAt .attributeArguments "@deprecated takes no argument or one string: @deprecated or @deprecated(\"use email\")" start
      attributes fuel n true (first <|> some start)
    else
      modify fun s => { s with unknownAttrs := s.unknownAttrs.push ⟨w, start⟩ }
      attributes fuel n dep (first <|> some start)

/-! ## Types (core §14) -/

/--
Whether a word can be a type parameter: no schema keyword (`open`, kept for
later versions, included), no word of the rule language and no built-in
character set.
-/
def isParamWord (w : String) : Bool := w != "" && w != "closed" && w != "open" && !RuleLang.reserved w

def startsAtom (t : Text) : Bool :=
  match t with
  | c :: _ =>
    if isUpper c then true
    else if isLowerStart c then let w := wordAt t; w == "closed" || isParamWord w
    else c == '(' || c == '{' || c == '<'
  | [] => false

def pushT (n : TNode) : P Nat := modifyGet fun s => (s.ts.size, { s with ts := s.ts.push n })

def typeDeeper (d off : Nat) : P Unit :=
  if d + 1 > maxNesting then failAt .typeTooDeep s!"types nested deeper than {maxNesting} levels" off else pure ()

/-- A field key: an identifier, or a quoted string with the escapes of data. -/
def fieldKey (what : String) : P String := do
  ws
  let t := (← get).rest
  match t with
  | '"' :: _ => basicString
  | c :: _ => if isLowerStart c then let w := wordAt t; adv w.length; return w else expected what
  | [] => expected what

/-- `...Name`, after the `...`: one token, so nothing may come between. -/
def spreadName : P (String × Nat) := do
  let s ← get
  match s.rest with
  | c :: _ =>
    let w := wordAt s.rest
    if isUpper c then adv w.length; return (w, s.off)
    else if isLowerStart c then
      fail .rowParameter s!"row parameters (...{msgText w}) aren't supported; spread a named type instead: ...UserEvent"
    else if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '/' then
      fail .schemaSyntax "...Name is one word: nothing may come between '...' and the type name (...UserEvent)"
    else expected "a type name after '...': ...UserEvent"
  | [] => expected "a type name after '...': ...UserEvent"

def isSpread : P Bool := do
  ws
  match (← get).rest with
  | '.' :: '.' :: '.' :: _ => return true
  | _ => return false

mutual
/-- `Name atom*`, or one atom, `d` levels deep. -/
def type : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    ws
    let s ← get
    if s.rest.head?.any isUpper then
      let w := wordAt s.rest
      adv w.length
      let as ← atoms n d #[]
      pushT (.app w s.off as)
    else atom n d

def atoms : Nat → Nat → Array Nat → P (Array Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    ws
    if startsAtom (← get).rest then
      let a ← atom n d
      atoms n d (acc.push a)
    else return acc

def atom : Nat → Nat → P Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    ws
    let s ← get
    match s.rest with
    | c :: _ =>
      let w := wordAt s.rest
      if isUpper c then adv w.length; pushT (.app w s.off #[])
      else if w == "closed" then
        adv 6
        ws
        let s ← get
        match s.rest with
        | '{' :: _ => typeDeeper d s.off; adv 1; record n (d + 1) true
        | '<' :: _ => typeDeeper d s.off; adv 1; variant n (d + 1) true s.off
        | _ => expected "a record { … } or a variant < … > after 'closed'"
      else if w == "_" then
        fail .underscoreType "types are open by default, so there is no _: write < > for any tag, or use a type parameter"
      else if isLowerStart c && isParamWord w then adv w.length; pushT (.param w s.off)
      else if c == '(' then
        typeDeeper d s.off
        adv 1
        let t ← type n (d + 1)
        punct ')'
        return t
      else if c == '{' then typeDeeper d s.off; adv 1; record n (d + 1) false
      else if c == '<' then typeDeeper d s.off; adv 1; variant n (d + 1) false s.off
      else expected "a type"
    | [] => expected "a type"

/-- The members of a record, after the `{`. -/
def record : Nat → Nat → Bool → P Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, closed => do
    if ← isNext '|' then fail .schemaSyntax "{| … |} is gone: write closed { … } for a closed record"
    let ms ← members n d #[]
    pushT (.record closed ms)

def members : Nat → Nat → Array Mem → P (Array Mem)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, ms => do
    if ← isNext '}' then adv 1; return ms
    let (dep, first) ← attributes n n false none
    let m ← if ← isSpread then do
        if let some a := first then
          failAt .attributeOnSpread "attributes can't be put on a spread: the fields it copies keep their own" a
        adv 3
        let (w, o) ← spreadName
        pure (Mem.spread w o)
      else do
        let k ← fieldKey (if first.isNone then "a field name, ...Name or '}'" else "a field name after the attribute")
        let optional ← isNext '?'
        if optional then adv 1
        punct ':'
        let t ← type n d
        pure (Mem.field k optional t dep)
    if ← isNext ',' then adv 1; members n d (ms.push m)
    else if ← isNext '}' then adv 1; return ms.push m
    else expected "',' or '}'"

/-- `< alt | … >`, after the `<`; a leading `|` is allowed, before an alternative. -/
def variant : Nat → Nat → Bool → Nat → P Nat
  | 0, _, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, closed, start => do
    if ← isNext '|' then
      adv 1
      if ← isNext '>' then expected "a tag or ...Name after '|'"
    let as ← cases n d #[]
    pushT (.variant closed as start)

def cases : Nat → Nat → Array Alt → P (Array Alt)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, as => do
    if ← isNext '>' then adv 1; return as
    let (dep, first) ← attributes n n false none
    let what := if first.isNone then "a tag, ...Name or '>'" else "a tag after the attribute"
    let a ← if ← isSpread then do
        if let some a := first then
          failAt .attributeOnSpread "attributes can't be put on a spread: the tags it copies keep their own" a
        adv 3
        let (w, o) ← spreadName
        pure (Alt.spread w o)
      else do
        let tag ← upperName what
        let ts ← atoms n d #[]
        pure (Alt.case tag ts dep)
    if ← isNext '>' then adv 1; return as.push a
    punct '|'
    if ← isNext '>' then expected "a tag or ...Name after '|'"
    cases n d (as.push a)
end

/-! ## Rules (rules.md §3.3, §4) -/

/-- Whether a condition `name is pattern` starts here. -/
def startsIs (t : Text) : Bool :=
  match t with
  | c :: _ =>
    if isLowerStart c then
      let w := wordAt t
      w != "_" && !RuleLang.reserved w && match wsGo .blank (t.drop w.length) 0 with
        | .ok (r, _) => hasWord "is" r
        | .error _ => false
    else false
  | [] => false

def cond (n : Nat) : P Cond := do
  ws
  let s ← get
  let body ← if startsIs s.rest then do
      let x ← name "a name"
      keyword "is"
      pure (CondBody.is x (← patOf n))
    else pure (.expr (← exprOf (expr n 0)))
  let msg ← if ← isWord "otherwise" then do adv 9; pure (some (← str)) else pure none
  return ⟨body, msg, s.off⟩

/-- Conditions separated by commas, one allowed after the last: they end where `stop` holds after a comma. -/
def conds (n : Nat) (stop : String → Bool) : Nat → Array Cond → P (Array Cond)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    let c ← cond n
    if ← isNext ',' then
      adv 1
      ws
      let t := (← get).rest
      if t.isEmpty || t.head? == some '@' || stop (wordAt t) then return acc.push c
      conds n stop k (acc.push c)
    else return acc.push c

mutual
/-- `binder ::= tag [ "(" sub ( "," sub )* ")" ]`, `d` binders around it. -/
def binder : Nat → Nat → P Binder
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let tag ← upperName "a tag"
    if ← isNext '(' then
      adv 1
      return .mk tag (← subs n d [])
    return .mk tag []

def subs : Nat → Nat → List Sub → P (List Sub)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    ws
    let s ← get
    let x ← match s.rest with
      | c :: _ =>
        if isUpper c then do
          deeper d s.off
          pure (Sub.bind (← binder n (d + 1)))
        else if wordAt s.rest == "_" then do adv 1; pure Sub.skip
        else do
          let x ← name "a name, '_' or a binder"
          local' x s.off
          pure (Sub.name x)
      | [] => expected "a name, '_' or a binder"
    if ← isNext ',' then adv 1; subs n d (x :: acc)
    else punct ')'; return (x :: acc).reverse
end

def clauseEnd (w : String) : Bool := w == "where" || w == "ok" || w == "bad"
def defStart (w : String) : Bool := w == "type" || w == "fn" || w == "pattern" || w == "chars" || w == "import"

/-- A clause, after `where`. -/
def clause (n off : Nat) : P Clause := do
  if ← isWord "tag" then
    adv 3
    keyword "is"
    let p ← patOf n
    let msg ← if ← isWord "otherwise" then do adv 9; pure (some (← str)) else pure none
    return .tag p msg off
  let b ← binder n 0
  punct ':'
  return .case b (← conds n clauseEnd n #[]) off

/--
The code of an error in an example's value: its own for a comment,
whitespace, a string or a limit (rules.md §8.1, core §14); that it is no haus
value otherwise is `schema-syntax`.
-/
def exampleCode (c : Code) : Code :=
  match c with
  | .expectedValue | .missingComma | .payloadNewline | .unexpectedCloser | .unclosedBracket | .nullLiteral | .booleanLiteral
  | .bareIdentifier | .expectedKey | .uppercaseKey | .blockStringKey | .missingColon | .duplicateKey | .emptyPayload
  | .invalidNumber | .unterminatedBytes | .bytesNotHex | .bytesOddDigits => .schemaSyntax
  | c => c

/-- The value of an example. -/
def exampleValue (fuel : Nat) : P Value := fun s => match value fuel s with
  | .error e s => .error { e with code := exampleCode e.code } s
  | r => r

/-- `( "ok" | "bad" ) value ( "," value )*`, as many as follow (rules.md §4.4). -/
def examples (n : Nat) : Nat → Option Bool → Array Example → P (Array Example)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | k + 1, some ok, acc => do
    ws
    let off := (← get).off
    let v ← exampleValue n
    let acc := acc.push ⟨ok, v, off⟩
    if ← isNext ',' then
      adv 1
      ws
      let t := (← get).rest
      if t.isEmpty || t.head? == some ',' || hasWord "ok" t || hasWord "bad" t then
        fail .schemaSyntax "a comma after an example's last value"
      examples n k (some ok) acc
    else examples n k none acc
  | k + 1, none, acc => do
    if ← isWord "ok" then adv 2; examples n k (some true) acc
    else if ← isWord "bad" then adv 3; examples n k (some false) acc
    else return acc

def clauses (n : Nat) : Nat → Array Clause → P (Array Clause)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    if ← isWord "where" then
      let off := (← get).off
      adv 5
      let c ← clause n off
      clauses n k (acc.push c)
    else return acc

/-- `rule ::= "by" basic_string clause* example+`, after `by`. -/
def rule (n off : Nat) : P Rule := do
  let source ← str
  let cs ← clauses n n #[]
  let es ← examples n (2 * n) none #[]
  if es.isEmpty then expected "an example (ok or bad)"
  return ⟨source, off, cs, es⟩

/-! ## Definitions, imports, files -/

/-- `( param )*` -/
def params : Nat → Array String → P (Array String)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    ws
    let t := (← get).rest
    match t with
    | c :: _ =>
      if isLowerStart c then
        let w := wordAt t
        if isParamWord w then
          if c == '_' then expected "a type parameter (starting with a lowercase letter)" .invalidParameter
          adv w.length
          return ← params k (acc.push w)
      return acc
    | [] => return acc

/-- A type definition, after `type` at `off`. -/
def typeDef (n off : Nat) (dep : Bool) : P Def := do
  let nm ← upperName "a type name (starting with a capital letter)"
  let ps ← params n #[]
  punct '='
  ws
  let direct := (← get).rest.head? != some '('
  modify fun s => { s with ts := #[] }
  let _ ← type n 0
  let body ← modifyGet fun s => (s.ts, { s with ts := #[] })
  ws
  let o := (← get).off
  let r ← if ← isWord "by" then do adv 2; pure (some (← rule n o)) else pure none
  return .type { name := nm, off, params := ps, body, direct, rule := r, deprecated := dep }

def fnParams : Nat → Array String → P (Array String)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    ws
    let o := (← get).off
    let x ← name "a parameter"
    local' x o
    if ← isNext ',' then adv 1; fnParams k (acc.push x) else punct ')'; return acc.push x

def fnDef (n off : Nat) : P Def := do
  let f ← name "a function name"
  punct '('
  let xs ← if ← isNext ')' then do adv 1; pure #[] else fnParams n #[]
  punct '='
  return .fn f off xs (← exprOf (expr n 0))

def patDef (n off : Nat) : P Def := do
  let p ← name "a pattern name"
  punct '='
  let body ← patOf n
  if ← isWord "where" then
    adv 5
    return .pat p off body (← conds n defStart n #[])
  return .pat p off body #[]

/-- `citem ::= basic_string [ ".." basic_string ] | pname` -/
def citem : P CItem := do
  ws
  let t := (← get).rest
  match t with
  | '"' :: _ =>
    let a ← basicString
    match (← get).rest with
    | '.' :: '.' :: r =>
      adv 2
      if r.head? == some '"' then return .range a (← basicString) else expected "a string after '..'"
    | _ => return .char a
  | c :: _ =>
    if isLowerStart c && startsPart t then
      let w := wordAt t
      adv w.length
      return .name w
    else expected "a character, a range or a character set"
  | [] => expected "a character, a range or a character set"

def citems : Nat → Array CItem → P (Array CItem)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do if ← isNext '|' then adv 1; citems k (acc.push (← citem)) else return acc

def charsDef (n off : Nat) : P Def := do
  let c ← name "a character set name"
  punct '='
  return .chars c off (← citems n #[← citem])

/--
The module of an import: `std/` and an identifier, or `@…` up to the first
blank or `(`, or `.…` with the characters of a path. What it names is
checked where imports are resolved (core §13.3).
-/
def module : P String := do
  ws
  let t := (← get).rest
  let bad {α : Type} : P α := expected "a module like std/time, @org/name or ./file"
  match t with
  | 's' :: 't' :: 'd' :: '/' :: c :: _ =>
    if isLowerStart c then
      let w := (t.drop 4).takeWhile isIdentChar
      adv (4 + w.length)
      return "std/" ++ String.ofList w
    else bad
  | c :: r =>
    let m := r.takeWhile (if c == '@' then fun c => !(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '(')
      else Packages.isPathChar)
    if (c == '@' || c == '.') && !m.isEmpty then adv (1 + m.length); return String.ofList (c :: m) else bad
  | [] => bad

def importNames : Nat → Array (String × Nat) → P (Array (String × Nat))
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    if ← isNext ')' then
      if acc.isEmpty then expected "a type name (an import names at least one type)" .unknownImport
      adv 1; return acc
    let o := (← get).off
    let x ← upperName "a type name"
    if ← isNext ')' then importNames k (acc.push (x, o))
    else punct ','; importNames k (acc.push (x, o))

def importDef (n off : Nat) : P Import := do
  let m ← module
  punct '('
  return ⟨m, off, ← importNames n #[]⟩

/-- The imports of a file, then its definitions, in order: an import after a definition is an error, at its `import` (core §14). -/
def items (n : Nat) : Nat → File → P File
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, f => do
    ws
    if (← get).rest.isEmpty then return f
    let (dep, first) ← attributes n n false none
    ws
    let s ← get
    let off := s.off
    if hasWord "type" s.rest then
      adv 4
      let d ← typeDef n off dep
      items n k { f with defs := f.defs.push d }
    else if first.isSome then
      expected "a type definition after the attribute (attributes go before a type, a field or a tag)"
    else if hasWord "import" s.rest then
      if !f.defs.isEmpty then fail .schemaSyntax "an import after a definition: the imports of a file come first"
      adv 6
      let i ← importDef n off
      items n k { f with imports := f.imports.push i }
    else if hasWord "fn" s.rest then
      adv 2
      let d ← fnDef n off
      items n k { f with defs := f.defs.push d }
    else if hasWord "pattern" s.rest then
      adv 7
      let d ← patDef n off
      items n k { f with defs := f.defs.push d }
    else if hasWord "chars" s.rest then
      adv 5
      let d ← charsDef n off
      items n k { f with defs := f.defs.push d }
    else expected "a definition (type, fn, pattern or chars) or an import"

end Parse

/-- `parse` for the text `t` after a byte order mark or none, `o` characters. -/
def parseFrom (t : Text) (o : Nat) : Except Err File :=
  if Parse.startsWith "#haus".toList t then
    .error { code := .versionDirective, off := o,
             reason := "this file starts with a #haus version directive: it needs a newer version of haus" }
  else
    let fuel := 16 * (t.length + 2)
    match Parse.items fuel fuel {} { rest := t, off := o } with
    | .error e _ => .error e
    | .ok f s =>
      let global := f.defs.foldl (fun (m : Std.HashSet String) d => match d with
        | .chars n _ _ | .fn n _ _ _ | .pat n _ _ _ => m.insert n
        | .type _ => m) {}
      match s.locals.find? fun x => global.contains x.1 with
      | some (x, o) => .error { code := .schemaSyntax, off := o, reason := s!"{x} names a definition and can't name a capture, parameter or binder" }
      | none => .ok { f with unknownAttrs := s.unknownAttrs }

/--
**A schema file's imports and definitions**, or its first syntax error
(core §14, rules.md §8.1). A capture, parameter or binder named like a
character set, pattern or function of the file, also one defined after it,
is a syntax error, found once the whole file is read (rules.md §3.1).
-/
def parse (input : Text) : Except Err File :=
  match input with
  | '\uFEFF' :: r => parseFrom r 1
  | r => parseFrom r 0

/-- The line and column of the offsets `offs`, given in rising order: one pass over the text (core §8). -/
def locate (t : Text) (offs : List Nat) : List (Nat × Nat) := go t 0 1 1 offs
where
  go : Text → Nat → Nat → Nat → List Nat → List (Nat × Nat)
    | [], _, l, c, offs => offs.map fun _ => (l, c)
    | ch :: t, o, l, c, offs =>
      let here := (offs.takeWhile (· ≤ o)).map fun _ => (l, c)
      let later := offs.dropWhile (· ≤ o)
      if later.isEmpty then here
      else here ++ if ch == '\n' then go t (o + 1) (l + 1) 1 later else go t (o + 1) l (c + 1) later

end Haus.Compiled
