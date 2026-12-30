import Haus.Compiled.Parse
import Haus.Linear.Parser

/-!
# The parser of schema files, with its steps counted (core §14, "The work of loading")

`Count.parseC` is `Haus.Compiled.parse`, line by line, in a monad that counts
steps next to the result; `Proofs/ParseAgrees.lean` proves that it returns
what `parse` returns, and `Proofs/ParseWorkRules.lean` that its steps are linear in
the text.

**What is counted.** One step for each `do` line that runs (`bind`): so each
round of a loop, each call and each constant number of tests on what comes
next. That covers what takes constant time: going on in the text (what is
left is a place in the array that the text is), adding an element to an array
that nothing else holds, comparing what comes next with a fixed word, and the length
of a string that was read. Beside that, what reads more:

* The text of a `@deprecated`: 512 steps, as a longer one is refused by its
  length.
* `ws`: a step for each round (`wsRounds`), at most one for each character.
* `word`, `test`, `isTest`: a word that is read before it is known what it
  is, a step for each of its characters, for `isTest` also for the blanks and
  comments after it.
* `nat`, `decnum`: the lexer's steps (`Haus.Linear`), and three for each
  character for the underscores, the value and the length.
* `basicString`, `value`: the steps of the data parser as `Haus.Linear` counts
  them (its duplicate keys found in a trie, which gives the same answer), and
  those of counting the characters read (`stringLen`, `valueLen`).
* An error's message: a step for each character left at most, once, as an
  error ends the parser.
* `fileCost`: after the last definition, the check that no capture, parameter
  or binder has the name of a definition, a step for each character of these
  names (a hash table).

As everywhere in the model, an operation on numbers is one step (numbers have
at most 1000 characters).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

namespace Count
open Parse (St Ws hasWord wordAt endsNumber startsPart startsAtom startsIs isParamWord maxNesting adviceOk clauseEnd defStart exampleCode stringLen balanced blockLen valueLen)

/-- A part of the parser, with the steps it takes. -/
def C (α : Type) : Type := St → EStateM.Result Err St α × Nat

variable {α β : Type}

/-- One step for each line of a `do` block. -/
instance : Monad C where
  pure a := fun s => (.ok a s, 0)
  bind x f := fun s => match x s with
    | (.ok a t, n) => ((f a t).1, n + 1 + (f a t).2)
    | (.error e t, n) => (.error e t, n + 1)

instance : MonadStateOf St C where
  get := fun s => (.ok s s, 0)
  set s := fun _ => (.ok () s, 0)
  modifyGet f := fun s => (.ok (f s).1 (f s).2, 0)

/-- A part of the parser whose steps are given apart. -/
def lift (x : Parse.P α) (cost : St → Nat) : C α := fun s => (x s, cost s)

def tick (n : Nat) : C Unit := fun s => (.ok () s, n)
def fail (code : Code) (reason : String) : C α := lift (Parse.fail code reason) fun _ => 1
def failAt (code : Code) (reason : String) (off : Nat) : C α := lift (Parse.failAt code reason off) fun _ => 1
def expected (what : String) (code : Code := .schemaSyntax) : C α := lift (Parse.expected what code) fun s => s.rest.length + 1
def adv (k : Nat) : C Unit := lift (Parse.adv k) fun _ => 1

/-- The rounds of `wsGo`. -/
def wsRounds : Ws → Text → Nat
  | .blank, ' ' :: r | .blank, '\t' :: r | .blank, '\n' :: r => wsRounds .blank r + 1
  | .blank, '\r' :: '\n' :: r => wsRounds .blank r + 1
  | .blank, '\r' :: _ => 1
  | .blank, '/' :: '/' :: r => wsRounds .line r + 1
  | .blank, '/' :: '*' :: r => wsRounds (.comment 1 0) r + 1
  | .blank, _ => 1
  | .line, [] => 1
  | .line, '\n' :: r => wsRounds .blank r + 1
  | .line, '\r' :: '\n' :: r => wsRounds .blank r + 1
  | .line, c :: r => if c == '\r' || isBidi c || isRawControl c && c != '\t' then 1 else wsRounds .line r + 1
  | .comment _ _, [] => 1
  | .comment d o, '/' :: '*' :: r => wsRounds (.comment (d + 1) o) r + 1
  | .comment d o, '*' :: '/' :: r => (if d ≤ 1 then wsRounds .blank r else wsRounds (.comment (d - 1) o) r) + 1
  | .comment d o, c :: r =>
    if isBidi c || isRawControl c && c != '\t' && c != '\n' && !(c == '\r' && r.head? == some '\n') then 1 else wsRounds (.comment d o) r + 1

def ws : C Unit := lift Parse.ws fun s => wsRounds .blank s.rest

/-- The word at the start of `t`, read. -/
def word (t : Text) : C String := fun s => (.ok (wordAt t) s, (wordAt t).length + 1)

/-- The word at the start of `t` where it starts with a small letter or `_`: what `startsAtom` and `startsPart` read. -/
def lowWord (t : Text) : Nat := if t.head?.any isLowerStart then (wordAt t).length else 0

/-- A question whose answer rests on the word at the start of `t`. -/
def test (p : Text → Bool) (t : Text) : C Bool := fun s => (.ok (p t) s, lowWord t + 1)

/-- Whether `name is` comes: the word, and what follows it up to the next. -/
def isTest (t : Text) : C Bool := fun s =>
  (.ok (startsIs t) s, lowWord t + 1 +
    if t.head?.any isLowerStart && wordAt t != "_" && !RuleLang.reserved (wordAt t) then wsRounds .blank (t.drop (wordAt t).length) else 0)

/-- The characters of a lexed whole number, three times. -/
def intSteps (t : Text) : Nat := match Parser.lexInt t with
  | some (ds, _) => 3 * ds.length
  | none => 0

def nat : C Nat := lift Parse.nat fun s => Linear.lexIntCost s.rest + intSteps s.rest + s.rest.length * (if (Parse.nat s matches .error _ _) then 1 else 0) + 1

/-- The fraction's digits read, and three times what it has. -/
def fracSteps (t : Text) : Nat := match Parser.lexInt t with
  | some (_, '.' :: r) => Linear.digitsCost isDigit r + match Parser.digits isDigit r with
    | some (fs, _) => 3 * fs.length
    | none => 0
  | _ => 0

def decnum (neg : Bool) : C Dec := lift (Parse.decnum neg) fun s =>
  Linear.lexIntCost s.rest + intSteps s.rest + fracSteps s.rest + s.rest.length * (if (Parse.decnum neg s matches .error _ _) then 1 else 0) + 1

def basicString : C String := lift Parse.basicString fun s => Linear.basicStringCost s.rest + stringLen (s.rest.drop 1) 1 + 1

/--
The steps of `valueLen`: the characters it counts; for a tag also the word and
the blanks after it, each looked at twice; for a number the lexer's.
-/
def valueLenCost (t : Text) : Nat :=
  valueLen t + 1 + match t with
    | c :: _ =>
      if isUpper c then 2 * (t.takeWhile isIdentChar).length + 2 * ((t.dropWhile isIdentChar).takeWhile isBlank).length + 2
      else if c == '-' || isDigit c then Linear.lexNumberCost t else 0
    | [] => 0

/-- A value; its characters are counted only when it is one. -/
def value (fuel : Nat) : C Value := lift (Parse.value fuel) fun s =>
  Linear.cost (Linear.valueC {} fuel ({} : Limits).maxDepth) s.rest + match Parse.value fuel s with
    | .ok _ _ => valueLenCost s.rest
    | .error _ _ => 1

def exampleValue (fuel : Nat) : C Value := lift (Parse.exampleValue fuel) fun s => (value fuel s).2 + 1

def isWord (w : String) : C Bool := do ws; return hasWord w (← get).rest

def keyword (w : String) : C Unit := do
  if ← isWord w then adv w.length else expected s!"'{w}'"

def isNext (c : Char) : C Bool := do
  ws
  match (← get).rest with
  | d :: _ => return c == d
  | [] => return false

def punct (c : Char) : C Unit := do
  if ← isNext c then adv 1 else expected s!"'{c}'"

def isDots : C Bool := do
  ws
  match (← get).rest with
  | '.' :: '.' :: _ => return true
  | _ => return false

def name (what : String) : C String := do
  ws
  let t := (← get).rest
  match t with
  | c :: _ =>
    if isLowerStart c then
      let w ← word t
      if w != "_" && !RuleLang.reserved w then adv w.length; return w
    expected what
  | [] => expected what

def upperName (what : String) : C String := do
  ws
  let t := (← get).rest
  match t with
  | c :: _ => if isUpper c then let w ← word t; adv w.length; return w else expected what
  | [] => expected what

def str : C String := do
  ws
  match (← get).rest with
  | '"' :: _ => basicString
  | _ => expected "a string"

def deeper (d off : Nat) : C Unit :=
  if d + 1 > maxNesting then failAt .ruleTooLarge s!"nested deeper than {maxNesting} levels" off else pure ()

def pushE (n : ENode) : C Nat := modifyGet fun s => (s.es.size, { s with es := s.es.push n })

def lit : C ELit := do
  ws
  match (← get).rest with
  | '"' :: _ => return .str (← basicString)
  | '-' :: c :: _ => if isDigit c then adv 1; return .num (← decnum true) else expected "a literal"
  | c :: _ => if isDigit c then return .num (← decnum false) else expected "a literal"
  | [] => expected "a literal"

def lits : Nat → Array ELit → C (Array ELit)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, acc => do
    let acc := acc.push (← lit)
    if ← isNext ',' then adv 1; lits n acc
    else punct '}'; return acc

mutual
def expr : Nat → Nat → C Nat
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

def disjRest : Nat → Nat → Nat → C Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, a => do
    if ← isWord "or" then
      adv 2
      let b ← conjRest n d (← neg n d)
      disjRest n d (← pushE (.or a b))
    else return a

def conjRest : Nat → Nat → Nat → C Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, a => do
    if ← isWord "and" then
      adv 3
      let b ← neg n d
      conjRest n d (← pushE (.and a b))
    else return a

def neg : Nat → Nat → C Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    if ← isWord "not" then
      deeper d (← get).off
      adv 3
      pushE (.not (← neg n (d + 1)))
    else cmp n d

def cmp : Nat → Nat → C Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let a ← sum n d
    ws
    let op (k : Nat) (o : RuleLang.CmpOp) : C Nat := do adv k; pushE (.cmp o a (← sum n d))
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

def sum : Nat → Nat → C Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do sumRest n d (← termRest n d (← unary n d))

def sumRest : Nat → Nat → Nat → C Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, a => do
    ws
    match (← get).rest with
    | '+' :: _ => adv 1; sumRest n d (← pushE (.bin .add a (← termRest n d (← unary n d))))
    | '-' :: _ => adv 1; sumRest n d (← pushE (.bin .sub a (← termRest n d (← unary n d))))
    | _ => return a

def termRest : Nat → Nat → Nat → C Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, a => do
    ws
    match (← get).rest with
    | '*' :: _ => adv 1; termRest n d (← pushE (.bin .mul a (← unary n d)))
    | t =>
      if hasWord "div" t then adv 3; termRest n d (← pushE (.bin .div a (← unary n d)))
      else if hasWord "mod" t then adv 3; termRest n d (← pushE (.bin .mod a (← unary n d)))
      else return a

def unary : Nat → Nat → C Nat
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
      let w ← word s.rest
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

def args : Nat → Nat → C (Array Nat)
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    if ← isNext ')' then adv 1; return #[]
    argsRest n d #[← expr n d]

def argsRest : Nat → Nat → Array Nat → C (Array Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    if ← isNext ',' then
      adv 1
      let e ← expr n d
      argsRest n d (acc.push e)
    else punct ')'; return acc
end

def exprOf (p : C Nat) : C Exp := do
  modify fun s => { s with es := #[] }
  let _ ← p
  modifyGet fun s => (s.es, { s with es := #[] })

def pushP (n : PNode) : C Nat := modifyGet fun s => (s.ps.size, { s with ps := s.ps.push n })

def local' (x : String) (off : Nat) : C Unit := modify fun s => { s with locals := s.locals.push (x, off) }

mutual
def pattern : Nat → Nat → C Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let ps ← alts n d #[← pseq n d]
    if ps.size == 1 then return ps[0]! else pushP (.alt ps)

def alts : Nat → Nat → Array Nat → C (Array Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    if ← isNext '|' then
      adv 1
      let p ← pseq n d
      alts n d (acc.push p)
    else return acc

def pseq : Nat → Nat → C Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let ps ← parts n d #[← prep n d]
    if ps.size == 1 then return ps[0]! else pushP (.seq ps)

def parts : Nat → Nat → Array Nat → C (Array Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    let before ← get
    ws
    let s ← get
    if ← test startsPart s.rest then
      if s.off == before.off then expected "a blank or a comment between two parts of a pattern"
      let p ← prep n d
      parts n d (acc.push p)
    else return acc

def prep : Nat → Nat → C Nat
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

def prim : Nat → Nat → C Nat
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
      if ← test startsPart t then
        let w ← word t
        adv w.length
        pushP (.name w)
      else expected "a pattern"
end

def patOf (n : Nat) : C Pat := do
  modify fun s => { s with ps := #[] }
  let _ ← pattern n 0
  modifyGet fun s => (s.ps, { s with ps := #[] })

def attrArgs (fuel start : Nat) : Nat → Array Value → C (Array Value)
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

def attributes (fuel : Nat) : Nat → Bool → Option Nat → C (Bool × Option Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, dep, first => do
    if !(← isNext '@') then return (dep, first)
    let start := (← get).off
    adv 1
    let w ← word (← get).rest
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
        tick 512
        if !adviceOk t then
          failAt .attributeArguments "the text of @deprecated has at least one character other than a space, at most 512, and no control or bidirectional character, U+2028 or U+2029" start
      | _ => failAt .attributeArguments "@deprecated takes no argument or one string: @deprecated or @deprecated(\"use email\")" start
      attributes fuel n true (first <|> some start)
    else
      modify fun s => { s with unknownAttrs := s.unknownAttrs.push ⟨w, start⟩ }
      attributes fuel n dep (first <|> some start)

def pushT (n : TNode) : C Nat := modifyGet fun s => (s.ts.size, { s with ts := s.ts.push n })

def typeDeeper (d off : Nat) : C Unit :=
  if d + 1 > maxNesting then failAt .typeTooDeep s!"types nested deeper than {maxNesting} levels" off else pure ()

def fieldKey (what : String) : C String := do
  ws
  let t := (← get).rest
  match t with
  | '"' :: _ => basicString
  | c :: _ => if isLowerStart c then let w ← word t; adv w.length; return w else expected what
  | [] => expected what

def spreadName : C (String × Nat) := do
  let s ← get
  match s.rest with
  | c :: _ =>
    let w ← word s.rest
    if isUpper c then adv w.length; return (w, s.off)
    else if isLowerStart c then
      fail .rowParameter s!"row parameters (...{msgText w}) aren't supported; spread a named type instead: ...UserEvent"
    else if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '/' then
      fail .schemaSyntax "...Name is one word: nothing may come between '...' and the type name (...UserEvent)"
    else expected "a type name after '...': ...UserEvent"
  | [] => expected "a type name after '...': ...UserEvent"

def isSpread : C Bool := do
  ws
  match (← get).rest with
  | '.' :: '.' :: '.' :: _ => return true
  | _ => return false

mutual
def type : Nat → Nat → C Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    ws
    let s ← get
    if s.rest.head?.any isUpper then
      let w ← word s.rest
      adv w.length
      let as ← atoms n d #[]
      pushT (.app w s.off as)
    else atom n d

def atoms : Nat → Nat → Array Nat → C (Array Nat)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    ws
    if ← test startsAtom (← get).rest then
      let a ← atom n d
      atoms n d (acc.push a)
    else return acc

def atom : Nat → Nat → C Nat
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    ws
    let s ← get
    match s.rest with
    | c :: _ =>
      let w ← word s.rest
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

def record : Nat → Nat → Bool → C Nat
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, closed => do
    if ← isNext '|' then fail .schemaSyntax "{| … |} is gone: write closed { … } for a closed record"
    let ms ← members n d #[]
    pushT (.record closed ms)

def members : Nat → Nat → Array Mem → C (Array Mem)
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

def variant : Nat → Nat → Bool → Nat → C Nat
  | 0, _, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, closed, start => do
    if ← isNext '|' then
      adv 1
      if ← isNext '>' then expected "a tag or ...Name after '|'"
    let as ← cases n d #[]
    pushT (.variant closed as start)

def cases : Nat → Nat → Array Alt → C (Array Alt)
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

def cond (n : Nat) : C Cond := do
  ws
  let s ← get
  let body ← if ← isTest s.rest then do
      let x ← name "a name"
      keyword "is"
      pure (CondBody.is x (← patOf n))
    else pure (.expr (← exprOf (expr n 0)))
  let msg ← if ← isWord "otherwise" then do adv 9; pure (some (← str)) else pure none
  return ⟨body, msg, s.off⟩

def conds (n : Nat) (stop : String → Bool) : Nat → Array Cond → C (Array Cond)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    let c ← cond n
    if ← isNext ',' then
      adv 1
      ws
      let t := (← get).rest
      let w ← word t
      if t.isEmpty || t.head? == some '@' || stop w then return acc.push c
      conds n stop k (acc.push c)
    else return acc.push c

mutual
def binder : Nat → Nat → C Binder
  | 0, _ => fail .outOfFuel "out of fuel"
  | n + 1, d => do
    let tag ← upperName "a tag"
    if ← isNext '(' then
      adv 1
      return .mk tag (← subs n d [])
    return .mk tag []

def subs : Nat → Nat → List Sub → C (List Sub)
  | 0, _, _ => fail .outOfFuel "out of fuel"
  | n + 1, d, acc => do
    ws
    let s ← get
    let x ← match s.rest with
      | c :: _ =>
        if isUpper c then do
          deeper d s.off
          pure (Sub.bind (← binder n (d + 1)))
        else if (← word s.rest) == "_" then do adv 1; pure Sub.skip
        else do
          let x ← name "a name, '_' or a binder"
          local' x s.off
          pure (Sub.name x)
      | [] => expected "a name, '_' or a binder"
    if ← isNext ',' then adv 1; subs n d (x :: acc)
    else punct ')'; tick (acc.length + 1); return (x :: acc).reverse
end

def clause (n off : Nat) : C Clause := do
  if ← isWord "tag" then
    adv 3
    keyword "is"
    let p ← patOf n
    let msg ← if ← isWord "otherwise" then do adv 9; pure (some (← str)) else pure none
    return .tag p msg off
  let b ← binder n 0
  punct ':'
  return .case b (← conds n clauseEnd n #[]) off

def examples (n : Nat) : Nat → Option Bool → Array Example → C (Array Example)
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

def clauses (n : Nat) : Nat → Array Clause → C (Array Clause)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    if ← isWord "where" then
      let off := (← get).off
      adv 5
      let c ← clause n off
      clauses n k (acc.push c)
    else return acc

def rule (n off : Nat) : C Rule := do
  let source ← str
  let cs ← clauses n n #[]
  let es ← examples n (2 * n) none #[]
  if es.isEmpty then expected "an example (ok or bad)"
  return ⟨source, off, cs, es⟩

def params : Nat → Array String → C (Array String)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    ws
    let t := (← get).rest
    match t with
    | c :: _ =>
      if isLowerStart c then
        let w ← word t
        if isParamWord w then
          if c == '_' then expected "a type parameter (starting with a lowercase letter)" .invalidParameter
          adv w.length
          return ← params k (acc.push w)
      return acc
    | [] => return acc

def typeDef (n off : Nat) (dep : Bool) : C Def := do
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

def fnParams : Nat → Array String → C (Array String)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    ws
    let o := (← get).off
    let x ← name "a parameter"
    local' x o
    if ← isNext ',' then adv 1; fnParams k (acc.push x) else punct ')'; return acc.push x

def fnDef (n off : Nat) : C Def := do
  let f ← name "a function name"
  punct '('
  let xs ← if ← isNext ')' then do adv 1; pure #[] else fnParams n #[]
  punct '='
  return .fn f off xs (← exprOf (expr n 0))

def patDef (n off : Nat) : C Def := do
  let p ← name "a pattern name"
  punct '='
  let body ← patOf n
  if ← isWord "where" then
    adv 5
    return .pat p off body (← conds n defStart n #[])
  return .pat p off body #[]

def citem : C CItem := do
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
    if isLowerStart c && (← test startsPart t) then
      let w ← word t
      adv w.length
      return .name w
    else expected "a character, a range or a character set"
  | [] => expected "a character, a range or a character set"

def citems : Nat → Array CItem → C (Array CItem)
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do if ← isNext '|' then adv 1; citems k (acc.push (← citem)) else return acc

def charsDef (n off : Nat) : C Def := do
  let c ← name "a character set name"
  punct '='
  return .chars c off (← citems n #[← citem])

def module : C String := do
  ws
  let t := (← get).rest
  let bad {α : Type} : C α := expected "a module like std/time, @org/name or ./file"
  match t with
  | 's' :: 't' :: 'd' :: '/' :: c :: _ =>
    if isLowerStart c then
      let w := (t.drop 4).takeWhile isIdentChar
      tick (2 * w.length); adv (4 + w.length)
      return "std/" ++ String.ofList w
    else bad
  | c :: r =>
    let m := r.takeWhile (if c == '@' then fun c => !(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '(')
      else Packages.isPathChar)
    tick (2 * m.length)
    if (c == '@' || c == '.') && !m.isEmpty then adv (1 + m.length); return String.ofList (c :: m) else bad
  | [] => bad

def importNames : Nat → Array (String × Nat) → C (Array (String × Nat))
  | 0, _ => fail .outOfFuel "out of fuel"
  | k + 1, acc => do
    if ← isNext ')' then
      if acc.isEmpty then expected "a type name (an import names at least one type)" .unknownImport
      adv 1; return acc
    let o := (← get).off
    let x ← upperName "a type name"
    if ← isNext ')' then importNames k (acc.push (x, o))
    else punct ','; importNames k (acc.push (x, o))

def importDef (n off : Nat) : C Import := do
  let m ← module
  punct '('
  return ⟨m, off, ← importNames n #[]⟩

def items (n : Nat) : Nat → File → C File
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

end Count

/-- The characters of the names in `ns`, and one more for each. -/
def namesSize (ns : List String) : Nat := (ns.map fun n => n.length + 1).sum

/-- The name of a definition that isn't a type. -/
def Def.others : Def → List String
  | .chars n _ _ | .fn n _ _ _ | .pat n _ _ _ => [n]
  | .type _ => []

/-- The steps of the last check: the names of the definitions, then those of captures, parameters and binders. -/
def fileCost (f : File) (s : Parse.St) : Nat :=
  f.defs.size + namesSize (f.defs.toList.flatMap Def.others) + namesSize (s.locals.toList.map (·.1)) + 1

/-- `parseFrom`, with its steps. -/
def parseFromC (t : Text) (o : Nat) : Except Err File × Nat :=
  if Parse.startsWith "#haus".toList t then
    (.error { code := .versionDirective, off := o,
              reason := "this file starts with a #haus version directive: it needs a newer version of haus" }, 6)
  else
    let fuel := 16 * (t.length + 2)
    match Count.items fuel fuel {} { rest := t, off := o } with
    | (.error e _, n) => (.error e, n + 6)
    | (.ok f s, n) =>
      let global := f.defs.foldl (fun (m : Std.HashSet String) d => match d with
        | .chars n _ _ | .fn n _ _ _ | .pat n _ _ _ => m.insert n
        | .type _ => m) {}
      (match s.locals.find? fun x => global.contains x.1 with
      | some (x, o) => .error { code := .schemaSyntax, off := o, reason := s!"{x} names a definition and can't name a capture, parameter or binder" }
      | none => .ok { f with unknownAttrs := s.unknownAttrs }, n + 6 + fileCost f s)

/-- **`parse`, with its steps.** -/
def parseC (input : Text) : Except Err File × Nat :=
  match input with
  | '\uFEFF' :: r => parseFromC r 1
  | r => parseFromC r 0

-- What it takes for a text of 107 characters.
#guard (parseC "type Name = < Name(String) > by \"a name\" where Name(s): s is lower*1.., len(s) <= 9 ok Name(\"a\") bad Name(\"\")".toList).2 ≤ 20 * 107

end Haus.Compiled
