import Haus.Json.Data

/-!
# The longest JSON number a text starts with

`numberPrefix t` is the length of the longest prefix of `t` that is a JSON
number (`isJsonNumber`). It says what the JSON reader calls an error in a run
of number characters (`JSON.numberCode`).

Trying every prefix takes quadratic time (spec §7.1), so what runs is
`numberPrefixFast`: it reads the text once, keeps its place in the number
grammar (`NumberAt`) and remembers the last place where a number may end.
`numberPrefix_eq_fast` proves the two equal.
-/

namespace Haus

/-- The length of the longest prefix of `t` that is a JSON number, if one is. -/
def numberPrefix (t : Text) : Option Nat :=
  (List.range (t.length + 1)).reverse.find? fun k => isJsonNumber (t.take k)

/-- A place in a JSON number: what was read last. `off`: it is no number. -/
inductive NumberAt
  | start | minus | zero | int | dot | frac | exp | sign | digits | off

namespace NumberAt

/-- The first digit of the integer part. -/
def first (c : Char) : NumberAt := if c == '0' then zero else if isDigit c then int else off

/-- An `e` after the integer part or the fraction. -/
def expAt (c : Char) : NumberAt := if c == 'e' || c == 'E' then exp else off

/-- The place after one more character. -/
def next : NumberAt → Char → NumberAt
  | start, c => if c == '-' then minus else first c
  | minus, c => first c
  | zero, c => if c == '.' then dot else expAt c
  | int, c => if isDigit c then int else if c == '.' then dot else expAt c
  | dot, c => if isDigit c then frac else off
  | frac, c => if isDigit c then frac else expAt c
  | exp, c => if c == '+' || c == '-' then sign else if isDigit c then digits else off
  | sign, c | digits, c => if isDigit c then digits else off
  | off, _ => off

/-- Whether a number may end here. -/
def ends : NumberAt → Bool
  | zero | int | frac | digits => true
  | _ => false

/-- Whether `t` completes a number from here. -/
def completes : NumberAt → Text → Bool
  | start, t => isJsonNumber t
  | minus, t => isIntDigits (t.takeWhile isDigit) && jsonTail (t.dropWhile isDigit)
  | zero, t => jsonTail t
  | int, t => jsonTail (t.dropWhile isDigit)
  | dot, t => t.takeWhile isDigit != [] && jsonTail.jsonExp (t.dropWhile isDigit)
  | frac, t => jsonTail.jsonExp (t.dropWhile isDigit)
  | exp, t =>
    let ds := match t with
      | '+' :: d => d
      | '-' :: d => d
      | d => d
    ds != [] && ds.all isDigit
  | sign, t => t != [] && t.all isDigit
  | digits, t => t.all isDigit
  | off, _ => false

theorem completes_nil (s : NumberAt) : s.completes [] = s.ends := by cases s <;> rfl

theorem jsonExp_cons (c : Char) (r : Text) : jsonTail.jsonExp (c :: r) = (expAt c).completes r := by
  unfold expAt
  by_cases h : (c == 'e' || c == 'E') = true
  · simp only [jsonTail.jsonExp, h, Bool.true_and, ↓reduceIte, completes]; rfl
  · simp only [jsonTail.jsonExp, h, Bool.false_and, Bool.false_eq_true, ↓reduceIte, completes]

theorem jsonTail_cons (c : Char) (r : Text) :
    jsonTail (c :: r) = (if c == '.' then dot else expAt c).completes r := by
  by_cases h : c = '.'
  · subst h; rfl
  · rw [ite_eq_right (by simpa using h), ← jsonExp_cons]
    unfold jsonTail
    split
    · rename_i heq; cases heq; exact absurd rfl h
    · rfl

/-- After a leading `0`, no digit follows. -/
theorem jsonTail_digit {c : Char} (h : isDigit c = true) (r : Text) : jsonTail (c :: r) = false := by
  have h1 : c ≠ '.' := by rintro rfl; exact absurd h (by decide)
  have h2 : c ≠ 'e' := by rintro rfl; exact absurd h (by decide)
  have h3 : c ≠ 'E' := by rintro rfl; exact absurd h (by decide)
  rw [jsonTail_cons]
  simp [expAt, h1, h2, h3, completes]

theorem intPart_cons (c : Char) (r : Text) :
    (isIntDigits ((c :: r).takeWhile isDigit) && jsonTail ((c :: r).dropWhile isDigit)) = (first c).completes r := by
  unfold first
  by_cases h0 : c = '0'
  · subst h0
    have hd : isDigit '0' = true := by decide
    simp only [List.takeWhile_cons, List.dropWhile_cons, hd, ↓reduceIte, beq_self_eq_true, completes]
    cases r with
    | nil => rfl
    | cons d r =>
      by_cases h : isDigit d = true
      · rw [jsonTail_digit h]; simp [h, isIntDigits]
      · simp [h, isIntDigits]
  · by_cases h : isDigit c = true
    · have hi : isIntDigits (c :: r.takeWhile isDigit) = true := by
        unfold isIntDigits
        split
        · rename_i heq; cases heq
        · rfl
        · rename_i heq; cases heq
          simp [h, h0, List.all_takeWhile]
      simp [h, h0, hi, completes]
    · simp [h, h0, isIntDigits, completes]

/-- One character on. -/
theorem completes_cons (s : NumberAt) (c : Char) (r : Text) : s.completes (c :: r) = (s.next c).completes r := by
  cases s with
  | start =>
    by_cases h : c = '-'
    · subst h; rfl
    · have : dropMinus (c :: r) = c :: r := by
        unfold dropMinus; split
        · rename_i heq; cases heq; exact absurd rfl h
        · rfl
      simp only [completes, isJsonNumber, this, next, beq_iff_eq, h, ↓reduceIte]
      exact intPart_cons c r
  | minus => exact intPart_cons c r
  | zero => exact jsonTail_cons c r
  | int =>
    by_cases h : isDigit c = true
    · simp [completes, next, h]
    · simp only [completes, next, List.dropWhile_cons, h, Bool.false_eq_true, ↓reduceIte]; exact jsonTail_cons c r
  | dot =>
    by_cases h : isDigit c = true
    · simp [completes, next, h]
    · simp [completes, next, h]
  | frac =>
    by_cases h : isDigit c = true
    · simp [completes, next, h]
    · simp only [completes, next, List.dropWhile_cons, h, Bool.false_eq_true, ↓reduceIte]; exact jsonExp_cons c r
  | exp =>
    by_cases h1 : c = '+'
    · subst h1; rfl
    by_cases h2 : c = '-'
    · subst h2; rfl
    by_cases h : isDigit c = true <;> simp [completes, next, h1, h2, h]
  | sign => by_cases h : isDigit c = true <;> simp [completes, next, h]
  | digits => by_cases h : isDigit c = true <;> simp [completes, next, h]
  | off => rfl

end NumberAt

/-- Reads on from the place `s`, after `k` characters: `best` is the last length at which a number ended. -/
def numberPrefixFrom : NumberAt → Nat → Option Nat → Text → Option Nat
  | s, k, best, [] => if s.ends then some k else best
  | s, k, best, c :: r => numberPrefixFrom (s.next c) (k + 1) (if s.ends then some k else best) r

def numberPrefixFast (t : Text) : Option Nat := numberPrefixFrom .start 0 none t

theorem numberPrefixFrom_eq (t : Text) : ∀ (s : NumberAt) (k : Nat) (best : Option Nat),
    numberPrefixFrom s k best t =
      (((List.range (t.length + 1)).reverse.find? fun i => s.completes (t.take i)).map (· + k)).or best := by
  induction t with
  | nil =>
    intro s k best
    have h : (List.range ([] : Text).length.succ).reverse = [0] := rfl
    rw [show ([] : Text).length + 1 = ([] : Text).length.succ from rfl, h]
    simp only [numberPrefixFrom, List.find?_cons, List.take_nil, s.completes_nil, List.find?_nil]
    cases s.ends <;> simp
  | cons c r ih =>
    intro s k best
    have hr : (List.range ((c :: r).length + 1)).reverse =
        (List.range (r.length + 1)).reverse.map (· + 1) ++ [0] := by
      rw [List.length_cons, List.range_succ_eq_map, List.reverse_cons, List.map_reverse]
    have hf : (fun i => s.completes ((c :: r).take i)) ∘ (· + 1) = fun i => (s.next c).completes (r.take i) := by
      funext i; simp [List.take_succ_cons, s.completes_cons]
    rw [numberPrefixFrom, ih, hr, List.find?_append, List.find?_map, hf]
    simp only [List.find?_cons, List.take_zero, s.completes_nil, List.find?_nil]
    cases (List.range (r.length + 1)).reverse.find? fun i => (s.next c).completes (r.take i) with
    | none => cases s.ends <;> simp
    | some i => simp; omega

/-- Reading the text once finds the longest prefix that is a number. -/
@[csimp] theorem numberPrefix_eq_fast : @numberPrefix = @numberPrefixFast := by
  funext t
  rw [numberPrefixFast, numberPrefixFrom_eq]
  simp [numberPrefix, NumberAt.completes]

#guard ["", "-", "x", ".5", "e1"].all (numberPrefix ·.toList == none)
#guard numberPrefix "01".toList == some 1 && numberPrefix "-12.".toList == some 3 && numberPrefix "1.5e".toList == some 3
#guard numberPrefix "1.5e+".toList == some 3 && numberPrefix "1.5e+07-".toList == some 7 && numberPrefix "1e5".toList == some 3

end Haus
