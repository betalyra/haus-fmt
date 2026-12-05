import Haus.RuleLang.Pattern

/-!
# The pattern engine against its meaning, by enumeration

`readings e alpha L` lists the event lists `e` reads (`Reads`) whose text
has at most `L` characters of the alphabet `alpha`: a computable slice of
the meaning, for patterns without tags under a star (the only ones loading
produces; then an iteration that reads the empty text adds no event, so
only iterations that read a character need listing).

`engineCase` compares the automaton with it on one pattern, for every text
up to `L` characters: acceptance (`Auto.run`), the capture offsets of the
one reading when there is one, and ambiguity (`Auto.ambiguous`: a text with
two readings must make it true; the converse can need longer texts, so a
true answer without a witness within `L` is counted as unconfirmed, not as
a failure). `haus-rulelang --engine SEED COUNT` runs it on random patterns.
-/

namespace Haus.RuleLang
open Haus

def textLen (u : List Ev) : Nat := (Ev.text u).length

/-- The event lists of `e` with texts of at most `L` characters over `alpha`, each once. -/
def readings (alpha : List Char) : Core → Nat → List (List Ev)
  | .eps, _ => [[]]
  | .sym i s, L => if L = 0 then [] else (alpha.filter s.mem).map fun c => [.chr i c]
  | .seq a b, L =>
    dedup ((readings alpha a L).flatMap fun u => (readings alpha b (L - textLen u)).map (u ++ ·))
  | .alt a b, L => dedup (readings alpha a L ++ readings alpha b L)
  | .opt a, L => dedup ([] :: readings alpha a L)
  | .star a, L =>
    let once := (readings alpha a L).filter (textLen · > 0)
    let rec iter : Nat → Nat → List (List Ev)
      | 0, _ => [[]]
      | fuel + 1, left => dedup ([] :: once.flatMap fun u =>
          if textLen u ≤ left then (iter fuel (left - textLen u)).map (u ++ ·) else [])
    iter L L
  | .tag k a, L => (readings alpha a L).map fun u => .tg (2 * k) :: u ++ [.tg (2 * k + 1)]

/-- Every text over `alpha` of at most `L` characters. -/
def texts (alpha : List Char) : Nat → List (List Char)
  | 0 => [[]]
  | n + 1 => [] :: alpha.flatMap fun c => (texts alpha n).map (c :: ·)

/-- The tag offsets of a reading, as the matcher reports them. -/
def capsOf (tags : Nat) (u : List Ev) : Caps :=
  ((List.range (2 * tags)).map (Ev.offsets u)).toArray

/-- The largest tag number in a pattern, plus one. -/
def Core.tagCount : Core → Nat
  | .eps | .sym _ _ => 0
  | .seq a b | .alt a b => max a.tagCount b.tagCount
  | .opt a | .star a => a.tagCount
  | .tag k a => max (k + 1) a.tagCount

/-- The outcome of comparing the engine with the meaning on one pattern. -/
inductive Outcome where
  | agree
  /-- Ambiguous for the check, but no text within the bound has two readings. -/
  | unconfirmed
  | fail (why : String)
  deriving Repr, Inhabited

def engineCase (alpha : List Char) (L : Nat) (e : Core) : Outcome :=
  let (e, _) := e.number 0
  let A := e.auto
  let tags := e.tagCount
  let rs := readings alpha e L
  let byText := (texts alpha L).map fun w => (w, rs.filter (Ev.text · == w))
  let twoReadings := byText.find? (·.2.length ≥ 2)
  let amb := A.ambiguous
  match twoReadings with
  | some (w, _) => if amb then .agree else .fail s!"\"{String.ofList w}\" has two readings, the check finds no ambiguity"
  | none =>
    let bad := byText.find? fun (w, us) =>
      match A.run tags w, us with
      | none, [] => false
      | some cs, [u] => !amb && cs != capsOf tags u
      | _, _ => true
    match bad with
    | some (w, us) => .fail s!"\"{String.ofList w}\": {us.length} readings, the matcher says {repr (A.run tags w)}"
    | none => if amb then .unconfirmed else .agree

/-! ## Random patterns -/

/-- A linear congruential generator: the next state. -/
def lcg (s : Nat) : Nat := (s * 6364136223846793005 + 1442695040888963407) % 2 ^ 64

/-- A random pattern of depth at most `d`, tags numbered from `k` (none under a star); the next state and tag. -/
def genCore : Nat → Nat → Nat → Bool → Core × Nat × Nat
  | 0, s, k, _ => (.sym 0 [(97, 97)], lcg s, k)
  | d + 1, s, k, tags =>
    let s := lcg s
    let pick := (s / 65536) % (if tags then 10 else 9)
    match pick with
    | 0 => (.eps, s, k)
    | 1 => (.sym 0 [(97, 97)], s, k)
    | 2 => (.sym 0 [(98, 98)], s, k)
    | 3 => (.sym 0 [(97, 98)], s, k)
    | 4 => let (a, s, k) := genCore d s k tags; let (b, s, k) := genCore d s k tags; (.seq a b, s, k)
    | 5 => let (a, s, k) := genCore d s k tags; let (b, s, k) := genCore d s k tags; (.alt a b, s, k)
    | 6 => let (a, s, k) := genCore d s k tags; (.opt a, s, k)
    | 7 => let (a, s, k) := genCore d s k false; (.star a, s, k)
    | 8 => let (a, s, k) := genCore d s k tags; let (b, s, k) := genCore d s k tags; (.seq a b, s, k)
    | _ => let (a, s, k') := genCore d s (k + 1) tags; (.tag k a, s, k')

end Haus.RuleLang
