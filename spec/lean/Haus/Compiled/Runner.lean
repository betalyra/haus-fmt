import Haus.Compiled.Report
import Haus.Correct

/-!
# The batch runner's answers (rules.md Appendix A)

A rules file is a schema file loaded by itself (`runnerLoad`): its imports
are read for their syntax only, and an error of core §14 in its types is
only noted. A type that doesn't resolve is left out, and one with a rule
that reaches it, or that is defined twice, is `rule-invalid`; the file's
other types are compiled and its rules loaded by the same `load` as any
schema's. Every line of a case file is answered by the functions a value is
decoded and checked with.
-/

namespace Haus.Compiled
open Haus

/-- A rules file, loaded: every type it defines, and the compiled schema. -/
structure Batch where
  names : Std.HashSet String
  schema : Schema
  deriving Inhabited

/-- What a runner calls an error of reading the file: comments, blanks, strings and a text over the limit are `schema-syntax` too. -/
def runnerCode (c : Code) : Code :=
  match c with
  | .numberTooLong | .ruleTooLarge | .typeTooDeep | .versionDirective => c
  | _ => .schemaSyntax

/--
The file with the definitions whose types don't resolve marked, found one
after the other, and the first error: one that names a type or parameter
that isn't there is left out, so that what reaches it is found next; one
that is wrong in another way (`type R = R`) stays, as `Any`.
-/
def unresolved : Nat → SUnit → Option Err → SUnit × Option Err
  | 0, unit, e => (unit, e)
  | n + 1, unit, first =>
    match compileTypes #[unit] true { data := {} } with
    | .ok _ s => (unit, first <|> s.noted)
    | .error e _ => match e.defn with
      | none => (unit, first)
      | some k =>
        if unit.skip.contains k || unit.stub.contains k then (unit, first)
        else
          let missing := e.code == .unknownType || e.code == .unknownParameter || e.code == .duplicateType
          unresolved n (if missing then { unit with skip := unit.skip.insert k } else { unit with stub := unit.stub.insert k })
            (first <|> some e)

def runnerLoad (text : Text) : Except Code Batch :=
  match readText text with
  | .error e => .error (runnerCode e.code)
  | .ok file =>
    let file := { file with imports := #[] }
    let (unit, noted) := unresolved (2 * file.defs.size + 1) { id := "./schema", file, imports := #[] } none
    match load stdRules #[unit] true with
    | .error e => .error e.code
    | .ok S => .ok { schema := { S with noted }, names := file.defs.foldl (fun m d => match d with | .type d => m.insert d.name | _ => m) {} }

def noType : String := "not a type of these rules"

def Batch.rule? (B : Batch) (type : String) : Option TRule :=
  (B.schema.types.defs.findIdx? (·.name == type)).bind B.schema.rules.get?

/-- A check run by itself, without the meter's words: the message of a rejection. -/
def verdictOf (x : DM (Option String)) (chars : Nat) : Option String :=
  match x { values := 1, chars } with
  | .ok r _ => r
  | .error e _ => some s!"({e.code.name})"

/-- `TYPE HEX`: the value `TYPE(s)`, by the type's rule only. -/
def Batch.case (B : Batch) (type s : String) : Option String :=
  if !B.names.contains type then some noType
  else match B.rule? type with
    | some r => verdictOf (r.check type [.str s]) (s.length + type.length)
    | none => none

/-- `@TYPE HEX`: the value without payload whose tag is `s`, by the type's tag clause only. -/
def Batch.tag (B : Batch) (type s : String) : Option String :=
  if !B.names.contains type then some noType
  else match B.rule? type with
    | some r => verdictOf (r.checkTag s) s.length
    | none => none

/-- What an `=TYPE HEX` line gives. -/
inductive Whole where
  | ok
  | no (message : String)
  | at (place message : String)
  | err (code : String)
  deriving Repr, DecidableEq, Inhabited

/-- `=TYPE HEX`: haus text, one value, decoded with the type, every rule included. -/
def Batch.whole (B : Batch) (type s : String) : Whole :=
  if !B.names.contains type then .no noType
  else match B.schema.noted with
    | some e => .err e.code.name
    | none => match B.schema.typeOf type with
      | none => .err Code.wrongArity.name
      | some (p, _) => match Parser.parseTextDocument {} s.toList with
        | .error e => .err e.code.name
        | .ok v => match (B.schema.decode p v).1 with
          | .ok _ => .ok
          | .error e =>
            if e.code == .ruleRejected && e.rule.isSome then
              if e.path.isEmpty && (e.rule.bind fun d => B.schema.types.defs[d]?.map (·.name)) == some type then .no e.reason
              else .at e.place e.reason
            else .err e.code.name

end Haus.Compiled
