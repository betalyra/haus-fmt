import Haus.Json.Base64
import Haus.Json.NumberPrefix
import Haus.Canonical
import Haus.Linear.KeySet

/-!
# JSON text (spec §16)

`JSON.parse L t` reads JSON text (RFC 8259) restricted to I-JSON (RFC 7493),
as §16 says: no duplicate member names, no unpaired surrogates in `\u`
escapes. The input is already decoded UTF-8 (`Text`, Unicode scalar
values), as for the haus parser. Numbers keep their exact text: nothing is
rounded through a binary float.

`JSON.write j` writes JSON compactly, with members in the order given. It
escapes every control character, bidi control and line or paragraph
separator (`mustEscape`), as §16 requires of every writer.

The reader is shared by the three forms. It accepts DEL, C1 and bidi
controls raw, as the schema-based reader and the import must; with
`strict`, which the self-describing reader sets, its string lexer rejects
them where it meets them, so the error is the first one in the text.

An error has a code (spec §17): the JSON category's, or the syntax and
limit codes that name the same mistake in haus (`control-character`,
`text-too-long`, …). An error in the text also has its place (§8), as the
characters left of the text there, like the haus parser's: `Error.place`
makes it a line and a column, once, so reading stays linear.
`Haus.Json.Places` proves that every error of `parse` has one, in the text or
at its end.

Limits (§16, "Limits"):

- the text, or a line of JSON Lines, at most `maxTextLength` characters
  without a leading byte order mark, counted before it is parsed
  (`parseText`). What it holds has no other limit of length;
- a number token, as written, at most `maxNumberLength` characters, with an
  exponent at most `maxExponent`;
- JSON nesting at most `4 · maxDepth + 1` for schema-based JSON (`parse`),
  one more for self-describing JSON, which adds the envelope
  (`hausJsonDepth`), and `maxDepth` for the import (`parseDepth L L.maxDepth`).
  The depth of the haus value that results is checked by the mappings
  (`JSON.overLimit`).

Time is linear (§7.1): member names are kept in a trie (`Linear.KeySet`), as
the haus parser keeps keys, and a wrong number is read once (`numberPrefix`).

A leading byte order mark is ignored (§16, as in haus). `parseLines` reads
JSON Lines (§16, "Streams").

`Haus.Json.TextRoundTrip` proves that `parse` reads back what `write` writes,
for exactly the values `parse` returns (well formed, within the limits), and
the same for JSON Lines.
-/

namespace Haus.JSON
open Haus

/-! ## Limits on numbers -/

/-- The exponent of a literal, as a magnitude: `1.5e-7` has 7. -/
def exponentOf (lit : Text) : Nat :=
  match lit.dropWhile (fun c => c != 'e' && c != 'E') with
  | _ :: e => digitsValue 10 (e.filter isDigit)
  | [] => 0

/--
**A haus number within the limits** (§7): a haus literal can hold it. Its
literal has at most `maxNumberLength` characters and its exponent is at most
`maxExponent`. An integer's normalized literal is decimal, and every integer
a haus literal can hold has a decimal form within the number limit (a hex
literal has at most `maxHexDigits` hex digits), so no other form is needed.
-/
def numberFits (L : Limits) (lit : Text) : Bool :=
  lit.length ≤ L.maxNumberLength && exponentOf lit ≤ L.maxExponent

/-- **A JSON number token within the limits** (§16), as written. -/
def tokenFits (L : Limits) (lit : Text) : Bool :=
  lit.length ≤ L.maxNumberLength && exponentOf lit ≤ L.maxExponent

/-- JSON nesting schema-based JSON and a self-describing value allow (§16): `4 · d + 1`. -/
def jsonDepth (L : Limits) : Nat := 4 * L.maxDepth + 1

/-- JSON nesting a self-describing JSON text allows (§16): one more, for the envelope. -/
def hausJsonDepth (L : Limits) : Nat := jsonDepth L + 1

#guard numberFits {} ("9".toList ++ List.replicate 999 '9')
#guard !numberFits {} ("0.".toList ++ List.replicate 999 '1') && !numberFits {} ("1".toList ++ List.replicate 1000 '0')
-- The largest hex integer a haus literal can hold fits; a longer integer doesn't, whatever its hex form.
#guard numberFits {} (Nat.toDigits 10 (16 ^ 829 - 1)) && numberFits {} ('-' :: Nat.toDigits 10 (16 ^ 829 - 1))
#guard !numberFits {} (Nat.toDigits 10 (10 ^ 1000))
#guard numberFits {} "1e6144".toList && !numberFits {} "1e6145".toList && numberFits {} "1E-6144".toList
#guard !tokenFits {} ("1".toList ++ List.replicate 1000 '0') && tokenFits {} "1E-6144".toList

/-! ## Reading -/

/-- An error of the JSON readers: the code of the mistake (spec §17), why, and where in the text. -/
structure Error where
  code : Code
  reason : String
  /--
  Characters left of the text where the error is (§8): of the text the reader
  was given, in JSON Lines of the line's (`readHausJsonLinesAt` makes it the
  stream's). None for an error in what the JSON says, whose place is a path
  (§16.3, "Places").
  -/
  remaining : Option Nat
  deriving Repr

/-- An error at the start of `t`, a suffix of the text. -/
def Error.at (code : Code) (reason : String) (t : Text) : Error := ⟨code, reason, some t.length⟩

/-- An error in what the JSON says, not in its text: an envelope that isn't one, a value over a limit. -/
def Error.inValue (code : Code) (reason : String) : Error := ⟨code, reason, none⟩

/-- Line and column (§8: 1-based, in characters, a byte order mark being one) where `remaining` characters of `input` are left. -/
def lineColumn (input : Text) (remaining : Nat) : Nat × Nat :=
  let before := input.take (input.length - remaining)
  (before.count '\n' + 1, (before.reverse.takeWhile (· != '\n')).length + 1)

/-- The line and column of an error in the text `input`, if it is one in the text. -/
def Error.place (input : Text) (e : Error) : Option (Nat × Nat) := e.remaining.map (lineColumn input)

def isWs (c : Char) : Bool := c == ' ' || c == '\t' || c == '\n' || c == '\r'

def skipWs (t : Text) : Text := t.dropWhile isWs

/-- Four hex digits. -/
def hex4 : Text → Option (Nat × Text)
  | a :: b :: c :: d :: r =>
    if [a, b, c, d].all isHexDigit then some (digitsValue 16 [a, b, c, d], r) else none
  | _ => none

def isHigh (n : Nat) : Bool := 0xD800 ≤ n && n ≤ 0xDBFF
def isLow (n : Nat) : Bool := 0xDC00 ≤ n && n ≤ 0xDFFF

/--
A character the self-describing reader rejects raw (§16, "JSON that is
read"): a control character (below U+0020, DEL, U+0080–U+009F) or a bidi
control (§4). Only haus tools write that form, and they escape them. The
separators U+2028 and U+2029, which haus text refuses, are read raw: JSON
allows them (RFC 8259).
-/
def strictRejects (c : Char) : Bool := (isRawControl c && !isLineSep c) || isBidi c

/--
A character every JSON writer escapes (§16, "JSON that is written"): one
the strict reader rejects raw, so that written JSON can't display
differently from what it holds, and the line and paragraph separators
U+2028 and U+2029, so that JSON Lines can be split at any line break
software knows. Readers accept the separators raw, so this is more than
`strictRejects`.
-/
def mustEscape (c : Char) : Bool := strictRejects c || isLineSep c

/--
A string's characters after the opening quote, up to the closing one.
`q` is the text from the opening quote on, where an unterminated string is an
error; `acc` holds the characters read, reversed, and `n` how many; `fuel` more
than `maxTextLength` is enough. With `strict`
(the self-describing reader, §16), a raw character that `strictRejects` is an
error where it stands: DEL and C1 `control-character`, a bidi control
`bidi-control`. Without it, only C0 is (RFC 8259).

An error is at its character, an escape's at its own backslash: that of the
second `\u` when the high surrogate before it is fine (§8).
-/
def strChars (L : Limits) (strict : Bool) (q : Text) : Nat → Text → List Char → Nat → Except Error (String × Text)
  | 0, t, _, _ => .error (.at .textTooLong "string too long" t)
  | fuel + 1, t, acc, n =>
    if n > L.maxTextLength then .error (.at .textTooLong s!"string longer than {L.maxTextLength} characters" t) else
    match t with
    | [] => .error (.at .unterminatedString "unterminated string" q)
    | '"' :: r => .ok (String.ofList acc.reverse, r)
    | '\\' :: c :: r =>
      let one (ch : Char) := strChars L strict q fuel r (ch :: acc) (n + 1)
      match c with
      | '"' => one '"'
      | '\\' => one '\\'
      | '/' => one '/'
      | 'b' => one (Char.ofNat 8)
      | 'f' => one (Char.ofNat 12)
      | 'n' => one '\n'
      | 'r' => one '\r'
      | 't' => one '\t'
      | 'u' =>
        match hex4 r with
        | none => .error (.at .invalidUnicodeEscape "invalid \\u escape" t)
        | some (h, r) =>
          if isHigh h then
            match r with
            | '\\' :: 'u' :: r' =>
              match hex4 r' with
              | some (l, r'') =>
                if isLow l then
                  strChars L strict q fuel r'' (Char.ofNat (0x10000 + (h - 0xD800) * 0x400 + (l - 0xDC00)) :: acc) (n + 1)
                else .error (.at .unpairedSurrogate "unpaired surrogate" t)
              | none => .error (.at .invalidUnicodeEscape "invalid \\u escape" r)
            | _ => .error (.at .unpairedSurrogate "unpaired surrogate" t)
          else if isLow h then .error (.at .unpairedSurrogate "unpaired surrogate" t)
          else strChars L strict q fuel r (Char.ofNat h :: acc) (n + 1)
      | _ => .error (.at .invalidEscape "invalid escape" t)
    -- A `\` at the end: an escape without its character, as in haus.
    | ['\\'] => .error (.at .invalidEscape "invalid escape" t)
    | c :: r =>
      if c.toNat < 0x20 then .error (.at .controlCharacter "control character in a string" t)
      else if strict && strictRejects c then
        if isBidi c then .error (.at .bidiControl "raw bidirectional control character in a string (write it as a \\u escape)" t)
        else .error (.at .controlCharacter "raw control character in a string (write it as a \\u escape)" t)
      else strChars L strict q fuel r (c :: acc) (n + 1)

def isNumberChar (c : Char) : Bool := isDigit c || c == '-' || c == '+' || c == '.' || c == 'e' || c == 'E'

/-- The limit a number token is outside (§16): its length, else its exponent. -/
def tokenCode (L : Limits) (lit : Text) : Code :=
  if lit.length > L.maxNumberLength then .numberTooLong else .exponentTooLarge

/--
The code of number characters that aren't a JSON number (`9e9999e`): the
limit the JSON number they start with is outside, if it is (a reader that
reads that number first finds it first), else `json-syntax`.
-/
def numberCode (L : Limits) (lit : Text) : Code :=
  match numberPrefix lit with
  | some k => if tokenFits L (lit.take k) then .jsonSyntax else tokenCode L (lit.take k)
  | none => .jsonSyntax

/--
Where the error is in number characters that aren't a JSON number (§8). The
number ends where the grammar ends it, and what follows is the token found:
the second `1` in `01`, the second `.` in `1.5.5`. One that breaks off, with
no digit where the grammar needs one (`-`, `1.`, `1e+`), is wrong from its
first character, the start of `t`. Reads on from the place `s`.
-/
def numberStop (t : Text) : NumberAt → Text → Text
  | s, [] => if s.ends then [] else t
  | s, c :: r =>
    match s.next c with
    | .off => if s.ends then c :: r else t
    | s' => numberStop t s' r

/-- The place of `numberCode`'s error: a number outside a limit is at its first character (§8). -/
def numberErrorAt (L : Limits) (lit t : Text) : Text :=
  if numberCode L lit == .jsonSyntax then numberStop t .start t else t

/-- A number: its text, checked against RFC 8259 and the limits. -/
def number (L : Limits) (t : Text) : Except Error (JSON × Text) :=
  let lit := t.takeWhile isNumberChar
  if !isJsonNumber lit then .error (.at (numberCode L lit) "invalid number" (numberErrorAt L lit t))
  else if !tokenFits L lit then .error (.at (tokenCode L lit) "number outside the limits" t)
  else .ok (.num (String.ofList lit), t.dropWhile isNumberChar)

/-- A literal word: `true`, `false`, `null`. -/
def word (w : String) (j : JSON) (t : Text) : Except Error (JSON × Text) :=
  if w.toList.isPrefixOf t then .ok (j, t.drop w.length) else .error (.at .jsonSyntax "invalid value" t)

mutual
/-- A value after whitespace. `fuel` bounds the recursion (the text's length is enough), `depth` the nesting left. -/
def value (L : Limits) (strict : Bool) : Nat → Nat → Text → Except Error (JSON × Text)
  | 0, _, t => .error (.at .outOfFuel "out of fuel" t)
  | fuel + 1, depth, t =>
    match t with
    | '{' :: r =>
      if depth = 0 then .error (.at .nestingTooDeep "nested too deeply" t) else
      match skipWs r with
      | '}' :: r' => .ok (.obj [], r')
      | r' => members L strict fuel (depth - 1) r' [] .empty
    | '[' :: r =>
      if depth = 0 then .error (.at .nestingTooDeep "nested too deeply" t) else
      match skipWs r with
      | ']' :: r' => .ok (.arr [], r')
      | r' => items L strict fuel (depth - 1) r' []
    | '"' :: r => (strChars L strict t (L.maxTextLength + 2) r [] 0).map fun (s, r') => (.str s, r')
    | 't' :: _ => word "true" (.bool true) t
    | 'f' :: _ => word "false" (.bool false) t
    | 'n' :: _ => word "null" .null t
    | c :: _ => if c == '-' || isDigit c then number L t else .error (.at .jsonSyntax "invalid value" t)
    | [] => .error (.at .jsonSyntax "unexpected end" t)

/-- Array elements from the first one; `acc` reversed. -/
def items (L : Limits) (strict : Bool) : Nat → Nat → Text → List JSON → Except Error (JSON × Text)
  | 0, _, t, _ => .error (.at .outOfFuel "out of fuel" t)
  | fuel + 1, depth, t, acc => do
    let (x, r) ← value L strict fuel depth t
    match skipWs r with
    | ',' :: r' => items L strict fuel depth (skipWs r') (x :: acc)
    | ']' :: r' => .ok (.arr (x :: acc).reverse, r')
    | r => .error (.at .jsonSyntax "expected , or ]" r)

/-- Object members from the first one; `acc` reversed, `keys` the trie of the names so far (`Linear.KeysOf`). -/
def members (L : Limits) (strict : Bool) : Nat → Nat → Text → List (String × JSON) → Linear.KeySet →
    Except Error (JSON × Text)
  | 0, _, t, _, _ => .error (.at .outOfFuel "out of fuel" t)
  | fuel + 1, depth, t, acc, keys =>
    match t with
    | '"' :: r => do
      let (k, r) ← strChars L strict t (L.maxTextLength + 2) r [] 0
      if keys.mem (Linear.keyBits k.toList) then .error (.at .duplicateKey s!"duplicate member name \"{msgText k}\"" t) else
      match skipWs r with
      | ':' :: r =>
        let (x, r) ← value L strict fuel depth (skipWs r)
        match skipWs r with
        | ',' :: r' => members L strict fuel depth (skipWs r') ((k, x) :: acc) (keys.insert (Linear.keyBits k.toList))
        | '}' :: r' => .ok (.obj ((k, x) :: acc).reverse, r')
        | r => .error (.at .jsonSyntax "expected , or }" r)
      | r => .error (.at .jsonSyntax "expected :" r)
    | _ => .error (.at .jsonSyntax "expected a member name" t)
end

/-- A byte order mark: ignored at the start of the text (§16). -/
def dropBom : Text → Text
  | '\uFEFF' :: t => t
  | t => t

/--
One JSON text, whitespace around it, nesting at most `depth`; no byte order
mark. `strict` as for `strChars`. Its characters are counted before it is
parsed: one over the text limit is `text-too-long`, whatever else is wrong
with it (§7.2, §16).
-/
def parseText (L : Limits) (strict : Bool) (depth : Nat) (t : Text) : Except Error JSON :=
  if t.length > L.maxTextLength then .error (.at .textTooLong s!"a text of more than {L.maxTextLength} characters" t)
  else do
    let (j, r) ← value L strict (2 * t.length + 4) depth (skipWs t)
    if skipWs r = [] then .ok j else .error (.at .jsonSyntax "text after the value" (skipWs r))

/-- The limits with the text limit raised, if it must be, so that a reader takes a text as long as `t`. -/
def textLimits (L : Limits) (t : Text) : Limits := { L with maxTextLength := max L.maxTextLength t.length }

/-- JSON text nested at most `depth`, after an optional byte order mark. -/
def parseDepth (L : Limits) (depth : Nat) (t : Text) : Except Error JSON := parseText L false depth (dropBom t)

/--
**Reading JSON text** for schema-based JSON (§16): one value, with
whitespace around it, within the limits `L`, nested at most `4 · d + 1`. A
leading byte order mark is ignored, and isn't counted.
-/
def parse (L : Limits) (t : Text) : Except Error JSON := parseDepth L (jsonDepth L) t

/--
Lines of a JSON Lines text: split at line feeds, a CR at the end of one
dropped, also of the last (§16). A line feed after the last value doesn't
start another line, but a CR alone after it does: an empty one.
-/
def lines (t : Text) : List Text :=
  let ls := t.splitOn '\n'
  (if ls.getLast? = some [] then ls.dropLast else ls).map fun l => if l.getLast? = some '\r' then l.dropLast else l

/--
**JSON Lines** (§16, "Streams"): one JSON text per line. A missing line feed
after the last value and CR LF line ends are accepted, an empty line is an
error, and a byte order mark is ignored only at the start of the stream. The
text limit is each line's, its line end not counted.
-/
def parseLines (L : Limits) (t : Text) : Except Error (List JSON) :=
  (lines (dropBom t)).mapM fun l =>
    if l.isEmpty then .error (.at .jsonSyntax "empty line" l) else parseText L false (jsonDepth L) l

/-! ## Writing -/

/-- Four lowercase hex digits: a number below U+10000 in a `\u` escape. -/
def hex4Of (n : Nat) : Text :=
  [Bytes.hexChar (n / 4096 % 16), Bytes.hexChar (n / 256 % 16), Bytes.hexChar (n / 16 % 16), Bytes.hexChar (n % 16)]

/--
One character of a string: `"` and `\` escaped, and every character that
`mustEscape`s (as `\n`, `\r`, `\t` or `\uXXXX`); everything else as itself.
-/
def escape (c : Char) : Text :=
  match c with
  | '"' => ['\\', '"']
  | '\\' => ['\\', '\\']
  | '\n' => ['\\', 'n']
  | '\r' => ['\\', 'r']
  | '\t' => ['\\', 't']
  | c => if mustEscape c then '\\' :: 'u' :: hex4Of c.toNat else [c]

def writeString (s : String) : Text := '"' :: s.toList.flatMap escape ++ ['"']

mutual
/-- **Writing JSON**, compactly: no whitespace, members in the order given. -/
def write : JSON → Text
  | .null => "null".toList
  | .bool true => "true".toList
  | .bool false => "false".toList
  | .num t => t.toList
  | .str s => writeString s
  | .arr xs => '[' :: writeItems xs ++ [']']
  | .obj ms => '{' :: writeMembers ms ++ ['}']

def writeItems : List JSON → Text
  | [] => []
  | [x] => write x
  | x :: xs => write x ++ ',' :: writeItems xs

def writeMembers : List (String × JSON) → Text
  | [] => []
  | [(k, x)] => writeString k ++ ':' :: write x
  | (k, x) :: ms => writeString k ++ ':' :: write x ++ ',' :: writeMembers ms
end

/-! ## Tests -/

private def rt (s : String) : Option String :=
  match parse {} s.toList with
  | .ok j => some (String.ofList (write j))
  | .error _ => none

#guard rt " { \"a\" : [1, -0.5E+3, true, false, null], \"b\": \"x\\u00e9\\ud83d\\ude00\\n\" } " ==
  some "{\"a\":[1,-0.5E+3,true,false,null],\"b\":\"xé😀\\n\"}"
#guard rt "\"\\u0000\\u001f\\/\"" == some "\"\\u0000\\u001f/\""
-- DEL, C1 and bidi controls are read raw and written escaped.
#guard rt "\"a\u007F\u0085\u202Eb\"" == some "\"a\\u007f\\u0085\\u202eb\"" && rt "\"\\u2066\"" == some "\"\\u2066\""
-- U+2028 and U+2029 are read raw, also by the strict reader, and written escaped.
#guard rt "\"a\u2028b\u2029\"" == some "\"a\\u2028b\\u2029\""
#guard (parseText {} true (jsonDepth {}) "\"a\u2028b\u2029\"".toList).toOption.isSome
#guard rt "{\"a\": 1, \"a\": 2}" == none
#guard rt "\"\\ud83d\"" == none && rt "\"\\ude00\"" == none && rt "\"\\ud83dx\"" == none
#guard rt "[1,]" == none && rt "NaN" == none && rt "01" == none && rt "1." == none && rt "+1" == none
#guard rt "[1] [2]" == none && rt "" == none && rt "\"a\nb\"" == none && rt "tru" == none
#guard rt "\uFEFF1" == some "1" && rt "\uFEFF\uFEFF1" == none
#guard rt ("\"" ++ String.ofList (List.replicate 3 'x') ++ "\"") == some "\"xxx\""
#guard (parse { maxDepth := 1 } "[[[[[1]]]]]".toList).toOption.isSome
#guard (parse { maxDepth := 1 } "[[[[[[1]]]]]]".toList).toOption.isNone
#guard (parseDepth { maxDepth := 1 } 1 "[[1]]".toList).toOption.isNone

private def jl (s : String) : Option (List String) :=
  (parseLines {} s.toList).toOption.map (·.map fun j => String.ofList (write j))

#guard jl "1\n[2]\n" == some ["1", "[2]"] && jl "1\r\n2" == some ["1", "2"] && jl "" == some []
#guard jl "\uFEFF1\n2\n" == some ["1", "2"] && jl "1\n\uFEFF2\n" == none
#guard jl "\uFEFF" == some [] && jl "\r" == none && jl "\uFEFF\r" == none && jl "1\n\r" == none && jl "1\r" == some ["1"]
#guard jl "1\n\n2\n" == none && jl "\n" == none && jl "[1,\n2]\n" == none
#guard rt "1e6145" == none

/-- The code and the place of the error, a text nested at most 5 deep. -/
private def errorAt (s : String) (L : Limits := { maxDepth := 1 }) : Option (Code × Option (Nat × Nat)) :=
  match parse L s.toList with
  | .error e => some (e.code, e.place s.toList)
  | .ok _ => none

private def syntaxAt (s : String) (l c : Nat) : Bool := errorAt s == some (.jsonSyntax, some (l, c))

-- Places (§8). A number that breaks off is wrong from its first character.
#guard syntaxAt "[-]" 1 2 && syntaxAt "[-x]" 1 2 && syntaxAt "-Infinity" 1 1 && syntaxAt "1." 1 1 && syntaxAt "[1.x]" 1 2
#guard syntaxAt "[-0.e1]" 1 2 && syntaxAt "[1e]" 1 2 && syntaxAt "[1e+]" 1 2 && syntaxAt "[1.5E-" 1 2 && syntaxAt "[1,\n -1.]" 2 2
-- One that is complete ends where the grammar ends it, and what follows is the token found.
#guard syntaxAt "[01]" 1 3 && syntaxAt "[-01]" 1 4 && syntaxAt "[1x]" 1 3 && syntaxAt "[1-]" 1 3 && syntaxAt "[1.5.5]" 1 5
#guard syntaxAt "1e5e" 1 4 && syntaxAt "1e+5+" 1 5 && syntaxAt "[+1]" 1 2 && syntaxAt "[.5]" 1 2
#guard errorAt "[1e99999e]" == some (.exponentTooLarge, some (1, 2)) && errorAt " 1e99999" == some (.exponentTooLarge, some (1, 2))
-- An escape is at its own backslash.
#guard errorAt "\"\\u" == some (.invalidUnicodeEscape, some (1, 2)) && errorAt "\"a\\u12\"" == some (.invalidUnicodeEscape, some (1, 3))
#guard errorAt "\"\\ud83d\\u12\"" == some (.invalidUnicodeEscape, some (1, 8)) && errorAt "\"😀\\x\"" == some (.invalidEscape, some (1, 3))
#guard errorAt "\"\\ud83d\"" == some (.unpairedSurrogate, some (1, 2)) && errorAt "\"\\ud83d\\u0041\"" == some (.unpairedSurrogate, some (1, 2))
#guard errorAt "\"a\\udc00\"" == some (.unpairedSurrogate, some (1, 3)) && errorAt "[\"a\\" == some (.invalidEscape, some (1, 4))
-- A string, a name, a bracket too deep, the text.
#guard errorAt "[\"a" == some (.unterminatedString, some (1, 2)) && errorAt "[\"a\n\"]" == some (.controlCharacter, some (1, 4))
#guard errorAt "{\"a\": 1,\n \"\\u0061\": 2}" == some (.duplicateKey, some (2, 2))
#guard errorAt "[[[[[ [1]]]]]]" == some (.nestingTooDeep, some (1, 7))
#guard errorAt "\uFEFF1    " { maxTextLength := 4 } == some (.textTooLong, some (1, 2))
-- Any other syntax error is at the token found, or at the end.
#guard syntaxAt "" 1 1 && syntaxAt " \n " 2 2 && syntaxAt "[1 2]" 1 4 && syntaxAt "[1,]" 1 4 && syntaxAt "{\"a\" 1}" 1 6
#guard syntaxAt "{a: 1}" 1 2 && syntaxAt "[tru]" 1 2 && syntaxAt "[truex]" 1 6 && syntaxAt "[1}" 1 3 && syntaxAt "{\"a\": 1" 1 8
#guard syntaxAt "\"😀\" x" 1 5 && syntaxAt "\uFEFF\uFEFF1" 1 2

private def codeOf (s : String) : Option Code :=
  match parse {} s.toList with
  | .error e => some e.code
  | .ok _ => none

-- Error codes (spec §17).
#guard codeOf "[1," == some .jsonSyntax && codeOf "01" == some .jsonSyntax && codeOf "\"\\" == some .invalidEscape
#guard codeOf "\"\\ud83d\"" == some .unpairedSurrogate && codeOf "{\"a\": 1, \"a\": 2}" == some .duplicateKey
#guard codeOf "1e6145" == some .exponentTooLarge && codeOf "9e9999e" == some .exponentTooLarge && codeOf "1e5e" == some .jsonSyntax
#guard codeOf "-" == some .jsonSyntax && codeOf ("1" ++ "".pushn '0' 1000 ++ ".") == some .numberTooLong
#guard codeOf "\"a" == some .unterminatedString && codeOf "\"\\u12\"" == some .invalidUnicodeEscape

-- The text limit (§16): whitespace counts, a byte order mark doesn't, and it comes before any other error.
private def codeWithin (n : Nat) (s : String) : Option Code :=
  match parse { maxTextLength := n } s.toList with
  | .error e => some e.code
  | .ok _ => none
#guard codeWithin 5 "\"xxx\"" == none && codeWithin 4 "\"xxx\"" == some .textTooLong
#guard codeWithin 5 "\uFEFF1    " == none && codeWithin 4 "1    " == some .textTooLong && codeWithin 4 "x    " == some .textTooLong
-- It is each line's in JSON Lines, a CR LF not counted.
#guard (parseLines { maxTextLength := 3 } "[1]\r\n[2]\n[3]".toList).toOption.isSome
#guard match parseLines { maxTextLength := 3 } "1\n[2] \n".toList with | .error e => e.code == .textTooLong | .ok _ => false

end Haus.JSON
