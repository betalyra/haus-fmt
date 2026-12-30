import Haus.Stream.Directive

/-!
# The stream reader over bytes, item by item (core §4, §6, §7.1, §7.2)

A reader that is given **bytes**, in pieces cut anywhere. It is one function
of a state and a byte (`byte`), and a piece is its bytes one after the
other (`push`), so what it gives cannot depend on how the input is cut
(`push_append`), nor on what a piece holds after an item
(`push_out_prefix`).

* **UTF-8** is decoded a byte at a time (`decode1`): at most 3 bytes of a
  character whose end hasn't come are kept, and nothing from the first
  invalid byte on.
* **The scan** (`St.char`) finds where an item ends: at a top-level comma,
  or early: at the `s` of a `#haus` with which the stream starts, at a line
  break in a string, at the first character that isn't blank after an opening
  `"""`, or at a bracket that doesn't fit. It takes the tokens as the parser
  does.
* **The item** is then parsed on its own. For one item the reader reports
  `text-too-long` first, when more characters than the limit stand before
  the place where it ends, then `invalid-utf8`, then what the parser finds.

What it holds is the characters of the open item, at most one more than the
text limit (`held_le`), the 3 bytes, and the open brackets: so at most 4
bytes for each character of the limit and a constant, however long the
stream and whatever its bytes are.
-/

namespace Haus.Stream.Bytes
open Haus

/-! ## UTF-8, a byte at a time (Unicode §3.9, Table 3-7) -/

/-- The continuation bytes read so far of an unfinished character, and what it needs next. -/
structure Partial where
  /-- Its bits so far. -/
  bits : Nat
  /-- How many bytes are missing, 1 to 3. -/
  need : Nat
  /-- The range its next byte must lie in. -/
  lo : Nat
  hi : Nat
  deriving Repr, DecidableEq, Inhabited

inductive Utf8 where
  | char (c : Char)
  | more (p : Partial)
  | bad
  deriving Repr, Inhabited

/-- One byte, after the bytes of `p`. -/
def decode1 (p : Option Partial) (b : UInt8) : Utf8 :=
  let b := b.toNat
  match p with
  | none =>
    if b < 0x80 then .char (Char.ofNat b)
    else if 0xC2 ≤ b && b ≤ 0xDF then .more ⟨b - 0xC0, 1, 0x80, 0xBF⟩
    else if b == 0xE0 then .more ⟨0, 2, 0xA0, 0xBF⟩
    else if b == 0xED then .more ⟨0xD, 2, 0x80, 0x9F⟩
    else if 0xE1 ≤ b && b ≤ 0xEF then .more ⟨b - 0xE0, 2, 0x80, 0xBF⟩
    else if b == 0xF0 then .more ⟨0, 3, 0x90, 0xBF⟩
    else if 0xF1 ≤ b && b ≤ 0xF3 then .more ⟨b - 0xF0, 3, 0x80, 0xBF⟩
    else if b == 0xF4 then .more ⟨4, 3, 0x80, 0x8F⟩
    else .bad
  | some p =>
    if p.lo ≤ b && b ≤ p.hi then
      let bits := p.bits * 64 + (b - 0x80)
      if p.need ≤ 1 then .char (Char.ofNat bits) else .more ⟨bits, p.need - 1, 0x80, 0xBF⟩
    else .bad

/-! ## The scan -/

inductive Mode where
  /-- Between tokens. -/
  | top
  /-- One quote read, and two: a string, an empty one, or a block string's opening. -/
  | quote1
  | quote2
  /-- After an opening `"""`, on its line. -/
  | opening
  /-- A carriage return on that line: part of its line break only before a line feed. -/
  | openingCr
  | string
  | escaped
  | bytes
  /-- In a block string, after `q` quotes in a row. -/
  | block (q : Nat)
  | blockEscaped
  /-- A slash read: a comment's first, or none. -/
  | slash
  | line
  /-- In a block comment, `depth` nested; the last character is a `/` or a `*` that may begin a pair. -/
  | comment (depth : Nat) (last : Option Char)
  deriving Repr, DecidableEq, Inhabited

structure Options where
  /-- The limits of parsing an item. -/
  limits : Limits := {}
  /-- The text limit: characters of one item (core §7.2). -/
  maxText : Nat := 16 * 1024 * 1024
  /-- Every value, the last too, must be followed by a comma (core §6). -/
  strict : Bool := false

/-- An error: its code and message, and its place as line and column (core §8). -/
structure Err where
  code : Code
  reason : String
  line : Nat
  column : Nat
  deriving Repr, Inhabited

/-- What the reader holds. -/
structure St where
  /-- The bytes of a character whose end hasn't come. -/
  part : Option Partial := none
  /-- The characters of the open item, the last first, and how many. -/
  held : Text := []
  count : Nat := 0
  mode : Mode := .top
  brackets : List Char := []
  /-- The last two characters at the top, the last first: whether an `x` starts a byte string. -/
  prev : Option Char := none
  prev2 : Option Char := none
  /-- The place of the first character of the item; the first item of the stream is parsed as a file is. -/
  line : Nat := 1
  column : Nat := 1
  first : Bool := true
  /-- Nothing has been read yet: a byte order mark is skipped here. -/
  start : Bool := true
  /-- The values read so far. -/
  out : Array Value := #[]
  /-- The first error: nothing is read after it. -/
  error : Option Err := none
  deriving Inhabited

/-- The place of the character after `t`, which starts at line `l`, column `c`. -/
def placeAfter (t : Text) (l c : Nat) : Nat × Nat :=
  t.foldl (fun (l, c) ch => if ch == '\n' then (l + 1, 1) else (l, c + 1)) (l, c)

/--
The item parsed: `t` its text and the character that ended it. An item that
isn't the stream's first is no start of a file: a byte order mark or `#haus`
there is a character like any other. So is a byte order mark at the start of
the first: `byte` has skipped the stream's own.
-/
def St.parse (o : Options) (s : St) (t : Text) : Except Err (List Value) :=
  match Parser.parse o.limits (if s.first && t.head? != some '\uFEFF' then t else ' ' :: t) with
  | .ok vs => .ok vs
  | .error e =>
    let (l, c) := placeAfter (t.take (t.length - e.remaining)) s.line s.column
    .error ⟨e.code, e.reason, l, c⟩

/-- Ends the stream at an error: nothing of the item is kept. -/
def St.stop (s : St) (e : Err) : St := { s with held := [], count := 0, brackets := [], part := none, error := some e }

def St.tooLong (o : Options) (s : St) : St :=
  s.stop ⟨.textTooLong, s!"a value of more than {o.maxText} characters", s.line, s.column⟩

/-- The item ends early, `held` up to and with the character that ended it. -/
def St.early (o : Options) (s : St) (held : Text) : St :=
  match s.parse o held.reverse with
  | .error e => s.stop e
  -- Never: what ended the item is an error to the parser too (core §6).
  | .ok _ => s.stop ⟨.outOfFuel, "an item that ended early without an error", s.line, s.column⟩

/-- A top-level comma ends the item: its value, or its error. -/
def St.comma (o : Options) (s : St) : St :=
  let t := (',' :: s.held).reverse
  match s.parse o t with
  | .error e => s.stop e
  | .ok vs =>
    let (l, c) := placeAfter t s.line s.column
    { out := s.out ++ vs, line := l, column := c, first := false, start := false }

/-- A character of the item: held, and counted against the limit (core §7.2). -/
def St.take (o : Options) (s : St) (c : Char) (mode : Mode) : St :=
  if s.count + 1 > o.maxText then s.tooLong o
  else { s with held := c :: s.held, count := s.count + 1, mode }

/--
Whether `c` is the `s` of a `#haus` with which the stream starts: the rest is
written for a later version (core §10), which may have no commas, so the item
ends here. A byte order mark isn't held (`byte`).
-/
def St.directive (s : St) (c : Char) : Bool := c == 's' && s.first && s.held == ['u', 'a', 'h', '#']

/-- A character between tokens. -/
def St.topChar (o : Options) (s : St) (c : Char) : St :=
  let s' := { s with prev := some c, prev2 := s.prev }
  if s.directive c then s.early o (c :: s.held)
  else if c == '"' then
    let byteString := s.prev == some 'x' && !s.prev2.any isIdentChar
    s'.take o c (if byteString then .bytes else .quote1)
  else if c == '/' then s'.take o c .slash
  else if c == '(' || c == '[' || c == '{' then { s' with brackets := c :: s.brackets }.take o c .top
  else if c == ')' || c == ']' || c == '}' then
    match s.brackets with
    | b :: rest =>
      if (b == '(' && c == ')') || (b == '[' && c == ']') || (b == '{' && c == '}') then
        { s' with brackets := rest }.take o c .top
      else s.early o (c :: s.held)
    | [] => s.early o (c :: s.held)
  else if c == ',' && s.brackets.isEmpty then s.comma o
  else s'.take o c .top

/-- One character of the stream (core §6, "Items"). -/
def St.char (o : Options) (s : St) (c : Char) : St :=
  match s.mode with
  | .top => s.topChar o c
  | .quote1 =>
    if c == '"' then s.take o c .quote2
    else if c == '\n' then s.early o (c :: s.held)
    else s.take o c (if c == '\\' then .escaped else .string)
  | .quote2 => if c == '"' then s.take o c .opening else s.topChar o c
  | .opening =>
    if c == ' ' || c == '\t' then s.take o c .opening
    else if c == '\n' then s.take o c (.block 0)
    -- Whether it is part of the line break, the next character says: only then is it counted.
    else if c == '\r' then { s with held := c :: s.held, count := s.count + 1, mode := .openingCr }
    else s.early o (c :: s.held)
  | .openingCr => if c == '\n' then s.take o c (.block 0) else s.early o s.held
  | .string =>
    if c == '\n' then s.early o (c :: s.held)
    else s.take o c (if c == '"' then .top else if c == '\\' then .escaped else .string)
  | .escaped => if c == '\n' then s.early o (c :: s.held) else s.take o c .string
  | .bytes => if c == '\n' then s.early o (c :: s.held) else s.take o c (if c == '"' then .top else .bytes)
  | .block q =>
    s.take o c (if c == '"' then (if q == 2 then .top else .block (q + 1)) else if c == '\\' then .blockEscaped else .block 0)
  | .blockEscaped => s.take o c (.block 0)
  | .slash =>
    if c == '/' then s.take o c .line
    else if c == '*' then s.take o c (.comment 1 none)
    else s.topChar o c
  | .line => s.take o c (if c == '\n' then .top else .line)
  | .comment d last =>
    if last == some '/' && c == '*' then s.take o c (.comment (d + 1) none)
    else if last == some '*' && c == '/' then s.take o c (if d ≤ 1 then .top else .comment (d - 1) none)
    else s.take o c (.comment d (if c == '/' || c == '*' then some c else none))

/-- An invalid byte: it is no character and ends no item (core §4, §6). -/
def St.invalid (o : Options) (s : St) : St :=
  match s.mode with
  -- The carriage return before it is no line break, and ended the item.
  | .openingCr => s.early o s.held
  | _ =>
    let (l, c) := placeAfter s.held.reverse s.line s.column
    s.stop ⟨.invalidUtf8, "invalid UTF-8", l, c⟩

/-- **One byte.** After an error nothing is read. -/
def byte (o : Options) (s : St) (b : UInt8) : St :=
  if s.error.isSome then s
  else match decode1 s.part b with
    | .more p => { s with part := some p }
    | .bad => { s with part := none }.invalid o
    | .char c =>
      let s := { s with part := none }
      if s.start then
        let s := { s with start := false }
        if c == '\uFEFF' then { s with column := 2 } else s.char o c
      else s.char o c

/-- **A piece**: its bytes, one after the other. -/
def push (o : Options) (s : St) (piece : List UInt8) : St := piece.foldl (byte o) s

/--
The end of the stream: the text after the last comma is an item, or nothing
(only blanks and comments); in strict mode a value there is
`stream-truncated`, at the end (core §6).
-/
def finish (o : Options) (s : St) : St :=
  if s.error.isSome then s
  else if s.part.isSome then { s with part := none }.invalid o
  else match s.mode with
    | .openingCr => s.early o s.held
    | _ =>
      let t := s.held.reverse
      match s.parse o t with
      | .error e => s.stop e
      | .ok [] => { s with held := [], count := 0, brackets := [], mode := .top }
      | .ok vs =>
        if o.strict then
          let (l, c) := placeAfter t s.line s.column
          s.stop ⟨.streamTruncated, "the last value isn't followed by a comma, so it may be cut off", l, c⟩
        else { s with held := [], count := 0, brackets := [], mode := .top, out := s.out ++ vs }

/-- A stream read whole, whatever its pieces: its values, and the error that ended it, if any. -/
def read (o : Options) (pieces : List (List UInt8)) : Array Value × Option Err :=
  let s := finish o (pieces.foldl (push o) {})
  (s.out, s.error)

/-! ## What holds of it -/

/-- **The cut doesn't matter**: two pieces are read as one. -/
theorem push_append (o : Options) (s : St) (a b : List UInt8) : push o (push o s a) b = push o s (a ++ b) := by
  simp [push]

theorem foldl_push (o : Options) : ∀ (pieces : List (List UInt8)) (s : St),
    pieces.foldl (push o) s = push o s pieces.flatten
  | [], s => rfl
  | p :: ps, s => by rw [List.foldl_cons, foldl_push o ps, List.flatten_cons, push_append]

/-- **What a reader gives doesn't depend on how its input is cut** (core §6, "In order"). -/
theorem read_pieces (o : Options) (pieces : List (List UInt8)) : read o pieces = read o [pieces.flatten] := by
  simp only [read, foldl_push, List.flatten_cons, List.flatten_nil, List.append_nil]

/-- After an error the reader reads nothing. -/
theorem byte_error {o : Options} {s : St} (h : s.error.isSome) (b : UInt8) : byte o s b = s := by
  simp [byte, h]

/-! ### Memory (core §7.1, "Memory of readers") -/

/-- What is held of the open item: as many characters as were counted, at most one over the limit. -/
def St.Bounded (o : Options) (s : St) : Prop := s.held.length = s.count ∧ s.count ≤ o.maxText + 1

theorem bounded_stop (o : Options) (s : St) (e : Err) : (s.stop e).Bounded o := by
  simp [St.Bounded, St.stop]

theorem bounded_early (o : Options) (s : St) (t : Text) : (s.early o t).Bounded o := by
  unfold St.early; split <;> exact bounded_stop o s _

theorem bounded_comma (o : Options) (s : St) : (s.comma o).Bounded o := by
  unfold St.comma
  dsimp only
  split
  · exact bounded_stop o s _
  · simp [St.Bounded]

theorem bounded_take {o : Options} {s : St} (h : s.Bounded o) (c : Char) (m : Mode) : (s.take o c m).Bounded o := by
  unfold St.take
  split
  · exact bounded_stop o s _
  · next hc => exact ⟨by simp [h.1], by simp only; omega⟩

theorem bounded_topChar {o : Options} {s : St} (h : s.Bounded o) (c : Char) : (s.topChar o c).Bounded o := by
  unfold St.topChar
  dsimp only
  repeat' split
  all_goals first
    | exact bounded_early o s _
    | exact bounded_comma o s
    | (refine bounded_take ?_ _ _; exact h)

/-- The carriage return after an opening `"""` is held before it is counted against the limit: one more, and only then. -/
theorem bounded_char {o : Options} {s : St} (h : s.Bounded o) (hc : s.count ≤ o.maxText ∨ s.mode = .openingCr) (c : Char) :
    (s.char o c).Bounded o := by
  unfold St.char
  split
  case h_4 hm =>
    repeat' split
    all_goals first
      | exact bounded_early o s _
      | exact bounded_take h _ _
      | exact ⟨by simp [h.1], by have : s.count ≤ o.maxText := by { rcases hc with h | h; exact h; simp [hm] at h }; simp only; omega⟩
  all_goals repeat' split
  all_goals first
    | exact bounded_early o s _
    | exact bounded_take h _ _
    | exact bounded_topChar h _

/-- The invariant of a reader: bounded, and over the limit only in the one place that waits for the next character. -/
def St.Ok (o : Options) (s : St) : Prop := s.Bounded o ∧ (s.count ≤ o.maxText ∨ s.mode = .openingCr)

theorem ok_stop (o : Options) (s : St) (e : Err) : (s.stop e).Ok o := ⟨bounded_stop o s e, .inl (by simp [St.stop])⟩
theorem ok_early (o : Options) (s : St) (t : Text) : (s.early o t).Ok o := by
  unfold St.early; split <;> exact ok_stop o s _
theorem ok_comma (o : Options) (s : St) : (s.comma o).Ok o := by
  refine ⟨bounded_comma o s, .inl ?_⟩
  unfold St.comma; dsimp only; split
  · simp [St.stop]
  · simp
theorem ok_take {o : Options} {s : St} (h : s.Bounded o) (c : Char) (m : Mode) : (s.take o c m).Ok o := by
  refine ⟨bounded_take h c m, .inl ?_⟩
  unfold St.take; split
  · simp [St.tooLong, St.stop]
  · simp only; omega
theorem ok_topChar {o : Options} {s : St} (h : s.Bounded o) (c : Char) : (s.topChar o c).Ok o := by
  unfold St.topChar
  dsimp only
  repeat' split
  all_goals first
    | exact ok_early o s _
    | exact ok_comma o s
    | (refine ok_take ?_ _ _; exact h)

theorem ok_char {o : Options} {s : St} (h : s.Ok o) (c : Char) : (s.char o c).Ok o := by
  refine ⟨bounded_char h.1 h.2 c, ?_⟩
  unfold St.char
  split
  case h_4 =>
    repeat' split
    all_goals first
      | exact (ok_early o s _).2
      | exact (ok_take h.1 _ _).2
      | exact .inr rfl
  all_goals repeat' split
  all_goals first
    | exact (ok_early o s _).2
    | exact (ok_take h.1 _ _).2
    | exact (ok_topChar h.1 _).2

theorem ok_byte {o : Options} {s : St} (h : s.Ok o) (b : UInt8) : (byte o s b).Ok o := by
  unfold byte
  split
  · exact h
  · split
    · exact h
    · unfold St.invalid
      split
      · exact ok_early o _ _
      · exact ok_stop o _ _
    · dsimp only
      repeat' split
      all_goals first
        | exact h
        | exact ok_char (s := { s with part := none, start := false }) h _
        | exact ok_char (s := { s with part := none }) h _

/--
**The reader's memory is bounded** (core §7.1): after any bytes, however
many, it holds at most one character more than the text limit, beside the
bytes of one unfinished character and the open brackets.
-/
theorem held_le (o : Options) (bs : List UInt8) : (push o {} bs).held.length ≤ o.maxText + 1 := by
  have : ∀ (bs : List UInt8) (s : St), s.Ok o → (push o s bs).Ok o := by
    intro bs
    induction bs with
    | nil => intro s h; exact h
    | cons b bs ih => intro s h; exact ih _ (ok_byte h b)
  obtain ⟨⟨h1, h2⟩, _⟩ := this bs {} ⟨⟨rfl, Nat.zero_le _⟩, .inl (Nat.zero_le _)⟩
  omega

/-! ### A stream of a later version (core §6, §10) -/

/-- The bytes of a stream's start: `#haus`, after a byte order mark or none. -/
def directiveStart (bom : Bool) : List UInt8 := (if bom then [0xEF, 0xBB, 0xBF] else []) ++ [0x23, 0x68, 0x61, 0x75, 0x73]

/-- After its fifth character the reader has ended the stream, at the `#`. -/
theorem push_directive (o : Options) (h : 4 ≤ o.maxText) (bom : Bool) :
    (push o {} (directiveStart bom)).out = #[] ∧ ∃ reason, (push o {} (directiveStart bom)).error =
      some ⟨.versionDirective, reason, 1, if bom then 2 else 1⟩ := by
  have h1 : ¬ 0 + 1 > o.maxText := by omega
  have h2 : ¬ 0 + 1 + 1 > o.maxText := by omega
  have h3 : ¬ 0 + 1 + 1 + 1 > o.maxText := by omega
  have h4 : ¬ 0 + 1 + 1 + 1 + 1 > o.maxText := by omega
  have hp := (Parser.parse_directive o.limits ['#', 'h', 'a', 'u', 's'] (List.prefix_refl _)).1
  cases bom <;> simp [push, directiveStart, byte, decode1, St.char, St.topChar, St.take, St.directive, St.early, St.parse, St.stop, hp, h1, h2, h3, h4] <;>
    exact ⟨rfl, rfl, rfl⟩

/--
**The version directive in streams** (core §6, §10): for every text limit of
at least 4 characters, a stream that starts with `#haus`, after a byte order
mark or none, gives no value and the error `version-directive` at the `#`,
whatever bytes follow and however it is cut into pieces.
-/
theorem read_directive (o : Options) (h : 4 ≤ o.maxText) (bom : Bool) (rest : List UInt8) (pieces : List (List UInt8))
    (hp : pieces.flatten = directiveStart bom ++ rest) :
    (read o pieces).1 = #[] ∧ ∃ reason, (read o pieces).2 = some ⟨.versionDirective, reason, 1, if bom then 2 else 1⟩ := by
  obtain ⟨h1, reason, h2⟩ := push_directive o h bom
  -- After an error nothing is read.
  have stay : ∀ (bs : List UInt8) (s : St), s.error.isSome → push o s bs = s := by
    intro bs
    induction bs with
    | nil => exact fun _ _ => rfl
    | cons b bs ih => exact fun s hs => by rw [push, List.foldl_cons, byte_error hs]; exact ih s hs
  rw [read_pieces, hp]
  simp only [read, List.foldl_cons, List.foldl_nil]
  rw [← push_append, stay rest _ (by rw [h2]; rfl)]
  have hf : finish o (push o {} (directiveStart bom)) = push o {} (directiveStart bom) := by simp [finish, h2]
  rw [hf]
  exact ⟨h1, reason, h2⟩

/-! ## Examples (core §4, §6, §7.2) -/

private def codeOf (limit : Nat) (bs : List UInt8) (strict : Bool := false) : Nat × Option (Code × Nat × Nat) :=
  let r := read { maxText := limit, strict } [bs]
  (r.1.size, r.2.map fun e => (e.code, e.line, e.column))
private def txt (s : String) : List UInt8 := s.toUTF8.toList

#guard codeOf 100 (txt "1, [2, 3], \"a,b\"") == (3, none)
#guard codeOf 100 (txt "1, 2") true == (1, some (.streamTruncated, 1, 5))
#guard codeOf 100 (txt "1, 2, // c\n") true == (2, none)
#guard codeOf 100 (txt "\"\"\"a\", 2,") == (0, some (.blockStringOpening, 1, 4))
#guard codeOf 100 (txt "[1}, 2,") == (0, some (.unexpectedCloser, 1, 3))
#guard codeOf 100 (txt "[1 2}, 3,") == (0, some (.missingComma, 1, 4))
#guard codeOf 100 (txt "[1 2], " ++ [0xFF]) == (0, some (.missingComma, 1, 4))
#guard codeOf 100 (txt "[1 2 " ++ [0xFF]) == (0, some (.invalidUtf8, 1, 6))
#guard codeOf 100 (txt "\"\"\"" ++ [0xFF]) == (0, some (.invalidUtf8, 1, 4))
#guard codeOf 5 (txt "1,\n 1234567") == (1, some (.textTooLong, 1, 3))
#guard codeOf 5 (txt "[1}xxxx") == (0, some (.unexpectedCloser, 1, 3))
#guard codeOf 5 (txt "12345" ++ [0xFF]) == (0, some (.invalidUtf8, 1, 6))
#guard codeOf 5 (txt "123456" ++ [0xFF]) == (0, some (.textTooLong, 1, 1))
#guard codeOf 5 (txt "12345,") == (1, none)
#guard codeOf 100 (txt "\uFEFF1, 2") == (2, none)
#guard codeOf 100 (txt "\uFEFF\uFEFF1") == (0, some (.expectedValue, 1, 2))
#guard codeOf 100 (txt "\uFEFF\uFEFF,") == (0, some (.expectedValue, 1, 2))
#guard codeOf 100 (txt "1, \uFEFF2") == (1, some (.expectedValue, 1, 4))
#guard codeOf 100 (txt "Tax\"\"\"\n\"\"\"") == (0, some (.missingComma, 1, 4))
#guard codeOf 100 (txt "x\"00\", x\"ab cd\"") == (2, none)
#guard codeOf 100 [0x22, 0xE2, 0x82, 0xAC, 0x22] == (1, none) && codeOf 100 [0x22, 0xE2, 0x82] == (0, some (.invalidUtf8, 1, 2))
-- A stream of a later version ends at the `s` of `#haus` (§6, §10).
#guard codeOf 10 (txt "#haus 2\naaaaaaaaaaaaaaaaaaaa") == (0, some (.versionDirective, 1, 1))
#guard codeOf 4 (txt "#haus") == (0, some (.versionDirective, 1, 1)) && codeOf 3 (txt "#haus") == (0, some (.textTooLong, 1, 1))
#guard codeOf 64 (txt "\uFEFF#haus 2 }") == (0, some (.versionDirective, 1, 2)) && codeOf 64 (txt "#haus" ++ [0xFF]) == (0, some (.versionDirective, 1, 1))
#guard codeOf 64 (txt "#hau" ++ [0xFF]) == (0, some (.invalidUtf8, 1, 5)) && codeOf 64 (txt "#hau, 1") == (0, some (.expectedValue, 1, 1))
#guard codeOf 10 (txt " #haus 2 aaaaaaaaaaaa") == (0, some (.textTooLong, 1, 1)) && codeOf 10 (txt "1, #haus 2 aaaaaaaaaaaa") == (1, some (.textTooLong, 1, 3))
#guard codeOf 100 (txt "1,,2") == (1, some (.expectedValue, 1, 3))

end Haus.Stream.Bytes
