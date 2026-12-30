import Haus.Parser
import Haus.RuleLang.Syntax
import Std.Data.HashSet

/-!
# The rule language: parsing (draft, "Grammar (provisional)")

`parseFile` reads a whole rules file into its definitions, or returns the
first syntax error in source order (draft, "Which error is reported
first": the whole file is parsed before any check runs). Every error here is
`schema-syntax`; nesting is never a syntax error (it is a limit, checked on
load), so the parser has no depth limit of its own beyond its fuel.

Whitespace, comments, strings and example values are read by the data
parser's own functions (`Parser.ws`, `Parser.basicString`, `Parser.value`),
so they follow the haus grammar exactly. A type's shape is read by a small
reader of the core schema grammar (`ty`), which stops at the rule
language's words.

Where the draft's grammar writes no `ws` (expressions, call arguments), any
whitespace is allowed between tokens. Between two parts of a pattern at least
one blank or comment stands. Only `p*n..m`, `"a".."f"`, class
ranges and a negative literal (`-5` in a set or a default) are single
tokens without blanks.

Like the data parser, every function is total: recursion takes fuel,
proportional to the input, and running out is a bug, not an answer.
Loops gather their lists last first and reverse them once at the end, so
that reading takes time linear in the input.
-/

namespace Haus.RuleLang.Parse
open Haus Parser

/-- `found 'x'` for a message. -/
def found (t : Text) : String := describe t

def expected {α : Type} (what : String) : P α := do
  fail .schemaSyntax s!"expected {what}, found {found (← get)}"

/-- The word at the start of `t`: `[A-Za-z_][A-Za-z0-9_]*`, or `""`. -/
def wordAt (t : Text) : String :=
  match t with
  | c :: _ => if isUpper c || isLowerStart c then String.ofList (t.takeWhile isIdentChar) else ""
  | [] => ""

/-- After `ws`, the next word (not consumed). -/
def peekWord : P String := do ws; return wordAt (← get)

def isWord (w : String) : P Bool := do return (← peekWord) == w

/-- The word `w` (after `ws`). -/
def keyword (w : String) : P Unit := do
  if ← isWord w then skip w.length else expected s!"'{w}'"

/-- After `ws`, whether the text `s` comes next (not consumed). -/
def isNextStr (s : String) : P Bool := do ws; return s.toList.isPrefixOf (← get)

/-- After `ws`, the character `c`. -/
def punct (c : Char) : P Unit := do
  ws
  match ← get with
  | d :: r => if c == d then set r else expected s!"'{c}'"
  | [] => expected s!"'{c}'"

def isNext (c : Char) : P Bool := do ws; return (← get).head? == some c

/-- A name (`[a-z_][A-Za-z0-9_]*`, after `ws`): not `_` and not a reserved word (`import` included). -/
def name (what : String) : P String := do
  ws
  let t ← get
  let w := wordAt t
  match t with
  | c :: _ =>
    if isLowerStart c && w != "_" && !reserved w then skip w.length; return w
    else expected what
  | [] => expected what

/-- A type name or tag `[A-Z][A-Za-z0-9_]*`, after `ws`. -/
def tagName (what : String) : P String := do
  ws
  match ← get with
  | c :: _ => if isUpper c then return String.ofList (← takeWhile isIdentChar) else expected what
  | [] => expected what

/--
A decimal integer of the rule language, haus `int`: `0` or
`[1-9]("_"?[0-9])*`. It may not run into a letter, a digit, `_` or a `.` that
doesn't start `..`: `p*01`, `1_`, `1.5`, `0x1`, `2in` and `0..5otherwise` are
syntax errors (rules.md §3.2).
-/
def nat : P Nat := do
  match lexInt (← get) with
  | some (ds, r) =>
    if r.head?.any isIdentChar || (r.head? == some '.' && (r.drop 1).head? != some '.') then
      expected "a whole number (decimal, no leading zeros)"
    else if ds.length > 1000 then
      -- rules.md §3.2: at most 1000 characters, its `_` counted, as a number literal of the core.
      fail .numberTooLong "a number of more than 1000 characters"
    else
      set r
      return digitsValue 10 (ds.filter (· != '_'))
  | none => expected "a whole number"

/-- A basic string (after `ws`): its text. -/
def str : P String := do
  ws
  match ← get with
  | '"' :: _ => basicString {}
  | _ => expected "a string"

/-- `"-"? number | basic_string`: a literal of a set or a default. -/
def lit : P Lit := do
  ws
  match ← get with
  | '"' :: _ => return .str (← basicString {})
  | '-' :: r@(c :: _) => if isDigit c then set r; return .num (-(← nat : Int)) else expected "a literal"
  | c :: _ => if isDigit c then return .num (← nat) else expected "a literal"
  | [] => expected "a literal"

/-! ## Expressions -/

mutual
/-- `expr ::= "if" expr "then" expr "else" expr | disj` -/
def expr : Nat → P Expr
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    if ← isWord "if" then
      skip 2
      let c ← expr n
      keyword "then"
      let a ← expr n
      keyword "else"
      return .ite c a (← expr n)
    else disj n

/-- `disj ::= conj ( "or" conj )*` -/
def disj : Nat → P Expr
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do disjRest n (← conj n)

def disjRest : Nat → Expr → P Expr
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, a => do
    if ← isWord "or" then skip 2; disjRest n (.or a (← conj n)) else return a

/-- `conj ::= neg ( "and" neg )*` -/
def conj : Nat → P Expr
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do conjRest n (← neg n)

def conjRest : Nat → Expr → P Expr
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, a => do
    if ← isWord "and" then skip 3; conjRest n (.and a (← neg n)) else return a

/-- `neg ::= "not" neg | cmp` -/
def neg : Nat → P Expr
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    if ← isWord "not" then skip 3; return .not (← neg n) else cmp n

/-- `cmp ::= sum [ cmpop sum | "in" ( sum ".." sum | "{" literal ( "," literal )* "}" ) ]` -/
def cmp : Nat → P Expr
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    let a ← sum n
    ws
    match ← get with
    | '=' :: '=' :: r => set r; return .cmp .eq a (← sum n)
    | '!' :: '=' :: r => set r; return .cmp .ne a (← sum n)
    | '<' :: '=' :: r => set r; return .cmp .le a (← sum n)
    | '>' :: '=' :: r => set r; return .cmp .ge a (← sum n)
    | '<' :: r => set r; return .cmp .lt a (← sum n)
    | '>' :: r => set r; return .cmp .gt a (← sum n)
    | _ =>
      if ← isWord "in" then
        skip 2
        if ← isNext '{' then
          skip
          return .set a (← lits n [])
        let lo ← sum n
        if ← isNextStr ".." then skip 2 else expected "'..'"
        return .range a lo (← sum n)
      else return a

/-- `literal ( "," literal )* "}"`, after the `{`. An empty set is a syntax error. -/
def lits : Nat → List Lit → P (List Lit)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    let l ← lit
    if ← isNext ',' then skip; lits n (l :: acc)
    else punct '}'; return (l :: acc).reverse

/-- `sum ::= term ( ( "+" | "-" ) term )*` -/
def sum : Nat → P Expr
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do sumRest n (← term n)

def sumRest : Nat → Expr → P Expr
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, a => do
    ws
    match ← get with
    | '+' :: r => set r; sumRest n (.bin .add a (← term n))
    | '-' :: r => set r; sumRest n (.bin .sub a (← term n))
    | _ => return a

/-- `term ::= unary ( ( "*" | "div" | "mod" ) unary )*` -/
def term : Nat → P Expr
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do termRest n (← unary n)

def termRest : Nat → Expr → P Expr
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, a => do
    ws
    match ← get with
    | '*' :: r => set r; termRest n (.bin .mul a (← unary n))
    | _ =>
      let w ← peekWord
      if w == "div" then skip 3; termRest n (.bin .div a (← unary n))
      else if w == "mod" then skip 3; termRest n (.bin .mod a (← unary n))
      else return a

/--
`unary ::= "-" unary | number | basic_string | "(" expr ")" | ident [ "(" args ")" | "??" default ]`,
and the built-in calls `len(…)` and `has(…)`, which stand only as calls.
-/
def unary : Nat → P Expr
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    ws
    let t ← get
    match t with
    | '-' :: r => set r; return .neg (← unary n)
    | '(' :: r => set r; let e ← expr n; punct ')'; return .paren e
    | '"' :: _ => return .str (← basicString {})
    | c :: _ =>
      if isDigit c then return .num (← nat)
      let w := wordAt t
      if w == "len" || w == "has" then
        skip w.length
        if ← isNext '(' then skip; return .call w (← args n) else expected "'(' after len or has"
      let x ← name "an expression"
      if ← isNext '(' then skip; return .call x (← args n)
      if ← isNextStr "??" then skip 2; return .dflt x (← lit)
      return .var x
    | [] => expected "an expression"

/-- `[ expr ( "," expr )* ] ")"`, after the `(`. -/
def args : Nat → P (List Expr)
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    if ← isNext ')' then skip; return []
    argsRest n [← expr n]

def argsRest : Nat → List Expr → P (List Expr)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    if ← isNext ',' then skip; argsRest n ((← expr n) :: acc)
    else punct ')'; return acc.reverse
end

/-! ## Patterns -/

/--
Whether a pattern part (`prep`) starts here: a string, `(`, `{`, or a name
or class (`pname`: not `_`, a word, or `import`, so a named pattern ends
where an import follows; rules.md §3.3).
-/
def startsPart (t : Text) : Bool :=
  match t with
  | c :: _ =>
    if c == '"' || c == '(' || c == '{' then true
    else if isLowerStart c then
      let w := wordAt t
      w != "_" && w != "import" && (!keywords.contains w)
    else false
  | [] => false

mutual
/-- `pattern ::= pseq ( ws "|" ws pseq )*` -/
def pattern : Nat → P Pat
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    let p ← pseq n
    match ← alts n [p] with
    | [q] => return q
    | ps => return .alt ps

def alts : Nat → List Pat → P (List Pat)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    if ← isNext '|' then skip; alts n ((← pseq n) :: acc) else return acc.reverse

/-- `pseq ::= prep ( ws1 prep )*`: between two parts stands a blank or a comment. -/
def pseq : Nat → P Pat
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    let p ← prep n
    match ← parts n [p] with
    | [q] => return q
    | ps => return .seq ps

def parts : Nat → List Pat → P (List Pat)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    if startsPart (← get) then expected "a blank or a comment between two parts of a pattern"
    ws
    if startsPart (← get) then parts n ((← prep n) :: acc) else return acc.reverse

/-- `prep ::= pprim [ "?" | "*" [ nat [ ".." [ nat ] ] ] ]`, with no blanks inside. -/
def prep : Nat → P Pat
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    let p ← prim n
    match ← get with
    | '?' :: r => set r; return .opt p
    | '*' :: r =>
      set r
      match r with
      | c :: _ =>
        if isDigit c then
          let lo ← nat
          match ← get with
          | '.' :: '.' :: r' =>
            set r'
            match r' with
            | d :: _ => if isDigit d then return .count p lo (some (← nat)) else return .count p lo none
            | [] => return .count p lo none
          | _ => return .count p lo (some lo)
        else return .star p
      | [] => return .star p
    | _ => return p

/-- `pprim ::= basic_string [ ".." basic_string ] | ident | "(" pattern ")" | "{" ident ":" pattern [ "in" sum ".." sum ] "}"` -/
def prim : Nat → P Pat
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    ws
    let t ← get
    match t with
    | '"' :: _ =>
      let s ← basicString {}
      match ← get with
      | '.' :: '.' :: r =>
        set r
        match r with
        | '"' :: _ => return .range s (← basicString {})
        | _ => expected "a string after '..' (no blanks inside \"a\"..\"f\")"
      | _ => return .lit s
    | '(' :: r =>
      set r
      let p ← pattern n
      punct ')'
      return .group p
    | '{' :: r =>
      set r
      let x ← name "a capture name"
      punct ':'
      let p ← pattern n
      if ← isWord "in" then
        skip 2
        let lo ← sum n
        if ← isNextStr ".." then skip 2 else expected "'..'"
        let hi ← sum n
        punct '}'
        return .cap x p (some (lo, hi))
      punct '}'
      return .cap x p none
    | _ =>
      if startsPart t then
        let w := wordAt t
        skip w.length
        return .name w
      else expected "a pattern"
end

/-! ## Shapes (the core schema grammar, `type`) -/

/-- A lowercase word that can be a type parameter here: not `closed` or `open`, a word of the rule language or `import`. -/
def isParamWord (w : String) : Bool :=
  w != "" && w != "closed" && w != "open" && w != "_" && !reserved w

/-- Whether a type atom starts here. -/
def startsAtom (t : Text) : Bool :=
  match t with
  | c :: _ =>
    if isUpper c then true
    else if isLowerStart c then let w := wordAt t; w == "closed" || isParamWord w
    else c == '(' || c == '{' || c == '<'
  | [] => false

/-- A record field's key: an identifier or a quoted string. -/
def fieldKey : P String := do
  ws
  match ← get with
  | '"' :: _ => basicString {}
  | t@(c :: _) =>
    if isLowerStart c then let w := wordAt t; skip w.length; return w else expected "a field name"
  | [] => expected "a field name"

/-- `...Name`, after the `...`: one token. -/
def spreadName : P String := do
  match ← get with
  | c :: _ => if isUpper c then return String.ofList (← takeWhile isIdentChar) else expected "a type name after '...'"
  | [] => expected "a type name after '...'"

mutual
/-- `Name atom*`, or one atom. -/
def tyApp : Nat → P Ty
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    ws
    match ← get with
    | c :: _ =>
      if isUpper c then
        let head := String.ofList (← takeWhile isIdentChar)
        return .ref head (← tyAtoms n [])
      else tyAtom n
    | [] => tyAtom n

def tyAtoms : Nat → List Ty → P (List Ty)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    ws
    if startsAtom (← get) then tyAtoms n ((← tyAtom n) :: acc) else return acc.reverse

/-- A name, a parameter, `( type )`, or a record or variant, `closed` or not. -/
def tyAtom : Nat → P Ty
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    ws
    let t ← get
    let w := wordAt t
    match t with
    | c :: r =>
      if isUpper c then return .ref (String.ofList (← takeWhile isIdentChar)) []
      else if w == "closed" then
        skip 6
        ws
        match ← get with
        | '{' :: r' => set r'; tyRecord n true [] []
        | '<' :: r' => set r'; tyVariant n true
        | _ => expected "a record { … } or a variant < … > after 'closed'"
      else if isLowerStart c && isParamWord w then skip w.length; return .var w
      else if c == '(' then
        set r
        let inner ← tyApp n
        punct ')'
        return .paren inner
      else if c == '{' then set r; tyRecord n false [] []
      else if c == '<' then set r; tyVariant n false
      else expected "a type"
    | [] => expected "a type"

/-- The members of a record, after the `{`. -/
def tyRecord : Nat → Bool → List Member → List Ty → P Ty
  | 0, _, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, closed, ms, ks => do
    if ← isNext '}' then skip; return .record closed ms.reverse ks.reverse
    let (ms, ks) ← if ← isNextStr "..." then do
        skip 3
        pure (.spread (← spreadName) :: ms, ks)
      else do
        let k ← fieldKey
        let optional ← isNext '?'
        if optional then skip
        punct ':'
        let ty ← tyApp n
        pure (.field k optional :: ms, ty :: ks)
    if ← isNext ',' then skip; tyRecord n closed ms ks
    else if ← isNext '}' then skip; return .record closed ms.reverse ks.reverse
    else expected "',' or '}'"

/-- `< alt | … >`, after the `<`; a leading `|` is allowed, before an alternative. -/
def tyVariant : Nat → Bool → P Ty
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, closed => do
    if ← isNext '|' then
      skip
      if ← isNext '>' then expected "a tag or ...Name after '|'"
    let (as, ks) ← tyAlts n [] []
    return .variant closed as ks

def tyAlts : Nat → List Alt → List Ty → P (List Alt × List Ty)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, as, ks => do
    if ← isNext '>' then skip; return (as.reverse, ks.reverse)
    ws
    let t ← get
    let (as, ks) ← match t with
      | c :: _ =>
        if isUpper c then do
          let tag := String.ofList (← takeWhile isIdentChar)
          let args ← tyAtoms n []
          pure (.case tag args.length :: as, args.reverse ++ ks)
        else if t.take 3 == ['.', '.', '.'] then do
          skip 3
          pure (.spread (← spreadName) :: as, ks)
        else expected "a tag, ...Name or '>'"
      | [] => expected "a tag, ...Name or '>'"
    if ← isNext '>' then skip; return (as.reverse, ks.reverse)
    punct '|'
    if ← isNext '>' then expected "a tag or ...Name after '|'"
    tyAlts n as ks
end

/-! ## Conditions, clauses, rules -/

/-- `ws` as a function on text: the text after it (or the text itself when `ws` fails). -/
def afterWs (t : Text) : Text :=
  match ws.run t with
  | .ok ((), r) => r
  | .error _ => t

/-- Whether a condition `name is pattern` starts here (after `ws`). -/
def startsIs (t : Text) : Bool :=
  let w := wordAt t
  match t with
  | c :: _ => isLowerStart c && w != "_" && !reserved w && wordAt (afterWs (t.drop w.length)) == "is"
  | [] => false

/-- `cond ::= ( ident "is" pattern | expr ) [ "otherwise" basic_string ]` -/
def cond (n : Nat) : P Cond := do
  ws
  let body ← if startsIs (← get) then do
      let x ← name "a name"
      keyword "is"
      pure (CondBody.is x (← pattern n))
    else pure (.expr (← expr n))
  if ← isWord "otherwise" then
    skip 9
    return ⟨body, some (← str)⟩
  return ⟨body, none⟩

/--
Conditions separated by commas, with an optional comma after the last:
the list ends where `stop` holds for the next word after a comma.
-/
def conds (n : Nat) (stop : String → Bool) : Nat → List Cond → P (List Cond)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    let c ← cond n
    if ← isNext ',' then
      skip
      ws
      let t ← get
      if t.isEmpty || stop (wordAt t) || t.head? == some '@' then return (c :: acc).reverse
      conds n stop k (c :: acc)
    else return (c :: acc).reverse

mutual
/-- `binder ::= tag [ "(" sub ( "," sub )* ")" ]` -/
def binder : Nat → P Binder
  | 0 => fail .outOfFuel "out of fuel"
  | n + 1 => do
    let tag ← tagName "a tag"
    if ← isNext '(' then
      skip
      return .mk tag (← subs n [])
    return .mk tag []

def subs : Nat → List Sub → P (List Sub)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    ws
    let t ← get
    let s ← match t with
      | c :: _ =>
        if isUpper c then do pure (Sub.bind (← binder n))
        else if wordAt t == "_" then do skip; pure Sub.skip
        else do pure (Sub.name (← name "a name, '_' or a binder"))
      | [] => expected "a name, '_' or a binder"
    if ← isNext ',' then skip; subs n (s :: acc)
    else punct ')'; return (s :: acc).reverse
end

/-- Words that end a clause's conditions after a trailing comma. -/
def clauseEnd (w : String) : Bool := w == "where" || w == "ok" || w == "bad"

/-- Words that start a definition. -/
def defStart (w : String) : Bool :=
  w == "type" || w == "fn" || w == "pattern" || w == "chars" || w == "import"

/-- A clause, after `where`. -/
def clause (n : Nat) : P Clause := do
  if ← isWord "tag" then
    skip 3
    keyword "is"
    let p ← pattern n
    if ← isWord "otherwise" then skip 9; return .tag p (some (← str))
    return .tag p none
  let b ← binder n
  punct ':'
  return .case b (← conds n clauseEnd n [])

/--
`( "ok" | "bad" ) value ( "," value )*`, as many as follow; each value is one
example (rules.md §4.4). `kind` is `some ok` where a value of that kind comes
next (after `ok`, `bad` or a comma), `none` between examples. A comma after
the last value is `schema-syntax`: one at the end of the file, before
another comma, `ok` or `bad`, is caught here; one before anything else fails
as a value. A value is read with the file's fuel `n` (see `parseFile`), more
than the data parser's `4 * (length + 1)` for the rest of the file.
-/
def examples (n : Nat) : Nat → Option Bool → List Example → P (List Example)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | k + 1, some ok, acc => do
    ws
    let v ← value {} n ({} : Limits).maxDepth
    if ← isNext ',' then
      skip 1
      let w ← peekWord
      let t ← get
      if t.isEmpty || t.head? == some ',' || w == "ok" || w == "bad" then
        fail .schemaSyntax "a comma after an example's last value"
      examples n k (some ok) (⟨ok, v⟩ :: acc)
    else examples n k none (⟨ok, v⟩ :: acc)
  | k + 1, none, acc => do
    let w ← peekWord
    if w == "ok" || w == "bad" then
      skip w.length
      examples n k (some (w == "ok")) acc
    else return acc.reverse

/-- `rule ::= "by" basic_string clause* example+`, after `by`. -/
def rule (n : Nat) : P Rule := do
  let source ← str
  let rec clauses : Nat → List Clause → P (List Clause)
    | 0, _ => fail .outOfFuel "out of fuel"
    | k + 1, acc => do
      if ← isWord "where" then skip 5; clauses k ((← clause n) :: acc) else return acc.reverse
  let cs ← clauses n []
  let es ← examples n (2 * n) none []
  if es.isEmpty then expected "an example (ok or bad)"
  return ⟨source, cs, es⟩

/-! ## Definitions and files -/

/-- `( param )*`: lowercase names. -/
def params : Nat → List String → P (List String)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    ws
    let t ← get
    let w := wordAt t
    match t with
    | c :: _ => if isLowerStart c && isParamWord w then skip w.length; params k (w :: acc) else return acc.reverse
    | [] => return acc.reverse

/-- `type Name params = type [ rule ]`, after `type`. -/
def typeDef (n : Nat) : P Def := do
  let nm ← tagName "a type name (starting with a capital letter)"
  let ps ← params n []
  punct '='
  let body ← tyApp n
  if ← isWord "by" then skip 2; return .type nm ps body (some (← rule n))
  return .type nm ps body none

/-- `fn name(param, …) = expr`, after `fn`. -/
def fnDef (n : Nat) : P Def := do
  let f ← name "a function name"
  punct '('
  let rec ps : Nat → List String → P (List String)
    | 0, _ => fail .outOfFuel "out of fuel"
    | k + 1, acc => do
      let x ← name "a parameter"
      if ← isNext ',' then skip; ps k (x :: acc) else punct ')'; return (x :: acc).reverse
  let xs ← if ← isNext ')' then do skip; pure [] else ps n []
  punct '='
  return .fn f xs (← expr n)

/-- `pattern name = pattern [ where cond, … ]`, after `pattern`. -/
def patDef (n : Nat) : P Def := do
  let p ← name "a pattern name"
  punct '='
  let body ← pattern n
  if ← isWord "where" then
    skip 5
    return .pat p body (← conds n defStart n [])
  return .pat p body []

/-- `citem ::= basic_string [ ".." basic_string ] | ident` -/
def citem : P CItem := do
  ws
  let t ← get
  match t with
  | '"' :: _ =>
    let s ← basicString {}
    match ← get with
    | '.' :: '.' :: r =>
      set r
      match r with
      | '"' :: _ => return .range s (← basicString {})
      | _ => expected "a string after '..'"
    | _ => return .char s
  | _ =>
    if startsPart t && t.head? != some '(' && t.head? != some '{' then
      let w := wordAt t
      skip w.length
      return .name w
    else expected "a character, a range or a character set"

/-- `chars name = citem ( "|" citem )*`, after `chars`. -/
def classDef (n : Nat) : P Def := do
  let c ← name "a character set name"
  punct '='
  let first ← citem
  let rec more : Nat → List CItem → P (List CItem)
    | 0, _ => fail .outOfFuel "out of fuel"
    | k + 1, acc => do if ← isNext '|' then skip; more k ((← citem) :: acc) else return acc.reverse
  return .cls c (← more n [first])

/-- `@name` or `@name(value, …)`: read and dropped (attributes change nothing here); values as in `examples`. -/
def attr (n : Nat) : P Unit := do
  skip
  let w := wordAt (← get)
  if w == "" || !isLowerStart (w.toList.headD ' ') then expected "an attribute name"
  skip w.length
  if (← get).head? == some '(' then
    skip
    let rec vals : Nat → P Unit
      | 0 => fail .outOfFuel "out of fuel"
      | k + 1 => do
        ws
        let _ ← value {} n ({} : Limits).maxDepth
        if ← isNext ',' then skip; vals k else punct ')'
    vals n

/-- `import module ( Name, … )`, after `import`: read and dropped. -/
def importDef (n : Nat) : P Def := do
  ws
  let m ← takeWhile fun c => !(isBlank c || c == '\n' || c == '\r' || c == '(')
  if m.isEmpty then expected "a module"
  punct '('
  let rec names : Nat → P Unit
    | 0 => fail .outOfFuel "out of fuel"
    | k + 1 => do
      let _ ← tagName "a type name"
      if ← isNext ',' then skip; names k else punct ')'
  names n
  return .imp

/-- The definitions of a file, newest first: an import after another definition is an error. -/
def defs (n : Nat) : Nat → List Def → P (List Def)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    ws
    let t ← get
    if t.isEmpty then return acc.reverse
    if t.head? == some '@' then
      attr n
      ws
      if (← peekWord) != "type" then expected "a type definition after the attribute"
      defs n k acc
    else
      let w := wordAt t
      if w == "type" then skip 4; defs n k ((← typeDef n) :: acc)
      else if w == "fn" then skip 2; defs n k ((← fnDef n) :: acc)
      else if w == "pattern" then skip 7; defs n k ((← patDef n) :: acc)
      else if w == "chars" then skip 5; defs n k ((← classDef n) :: acc)
      else if w == "import" then
        if acc.head?.any (! · matches .imp) then fail .schemaSyntax "an import after a definition: the imports of a file come first"
        skip 6; defs n k ((← importDef n) :: acc)
      else expected "a definition (type, fn, pattern or chars)"

end Parse

/-- The capture names written in a pattern. -/
def Pat.captures : Pat → List String
  | .cap x p _ => x :: p.captures
  | .group p | .opt p | .star p | .count p _ _ => p.captures
  | .seq ps | .alt ps => ps.attach.flatMap fun ⟨p, _⟩ => p.captures
  | _ => []
termination_by p => sizeOf p
decreasing_by all_goals (simp_wf; try (have := List.sizeOf_lt_of_mem ‹_›; omega)); all_goals omega

def Cond.captures (c : Cond) : List String :=
  match c.body with
  | .is _ p => p.captures
  | .expr _ => []

mutual
/-- The names a binder binds, nested binders included. -/
def Binder.names : Binder → List String
  | .mk _ subs => Sub.names subs

def Sub.names : List Sub → List String
  | [] => []
  | .name x :: ss => x :: Sub.names ss
  | .bind b :: ss => b.names ++ Sub.names ss
  | .skip :: ss => Sub.names ss
end

/-- The capture, parameter and binder names a definition writes. -/
def Def.localNames : Def → List String
  | .fn _ ps _ => ps
  | .pat _ body conds => body.captures ++ conds.flatMap Cond.captures
  | .type _ _ _ (some r) => r.clauses.flatMap fun
    | .case b cs => b.names ++ cs.flatMap Cond.captures
    | .tag p _ => p.captures
  | _ => []

/--
A rules file's definitions, or its first syntax error (always
`schema-syntax`). Classes, patterns and functions share one namespace with
the reserved words: a capture, parameter or binder named like any class,
pattern or function of the file is a syntax error too, checked once the
whole file is parsed (draft, decisions of the Lean clean room).
-/
def parseFile (input : Text) : Load (List Def) :=
  let t := match input with
    | '﻿' :: r => r
    | r => r
  let fuel := 16 * (t.length + 2)
  match (Parse.defs fuel fuel []).run' t with
  | .ok ds =>
    -- In a hash set: a list would make the check quadratic in the definitions (R1-M4).
    let global := Std.HashSet.ofList <| ds.filterMap fun
      | .pat n _ _ | .cls n _ | .fn n _ _ => some n
      | _ => none
    match (ds.flatMap Def.localNames).find? global.contains with
    | some x => .error ⟨.syntax, s!"{x} names a definition and can't name a capture, parameter or binder"⟩
    | none => .ok ds
  | .error e => .error ⟨if e.code == .numberTooLong then .numberTooLong else .syntax, e.reason⟩

end Haus.RuleLang
