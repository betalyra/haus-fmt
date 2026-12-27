import Haus.Compiled.Load

/-!
# The pieces of a loaded schema (core §7.1, §14 "The work of loading")

A **piece** is what an implementation has to hold something for: an entry of
an array or a table, a node of a tree, a number of a list. The functions here
count them on what `load` returns, the structures themselves.

**What is shared counts once.** A text (a name, a key, a message, a literal)
is one piece wherever it is referred to: its characters are those of the
files, where it stands once. So a field that a spread copies is one entry
with a reference to its key; the arguments of a case that is copied are those
of the case. An implementation that copies these texts or arguments with
each entry holds more than is counted here, and more than the load cost pays
for: core §14 asks for references. The one text that is made new is a type's
id (`TDef.id`), the file's id with the type's name: for a file with a long id
an implementation keeps the two apart, or pays the id for each type. The sets
of the rules of a file are one table that all of them share (`TRule.sets`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

/-- The sum of `f` over an array. -/
def piecesOf {α : Type} (f : α → Nat) (xs : Array α) : Nat := (xs.toList.map f).sum

/-! ## Types -/

def Member.pieces : Member → Nat
  | .case _ _ args _ => 1 + args.size
  | _ => 1

/-- A node of the types as written, with its arguments or its members. -/
def Node.pieces : Node → Nat
  | .named _ args => 1 + args.size
  | .record _ ms | .variant _ ms => 1 + piecesOf Member.pieces ms
  | _ => 1

/-- The members of a node after its spreads, and the entries of their table. The arguments of a case are the node's. -/
def Shape.pieces : Shape → Nat
  | .none => 1
  | .record _ fs index _ => 1 + fs.size + index.size
  | .variant _ cs index => 1 + cs.size + index.size

/-- An instance, its arguments, and what the names in it stand for. -/
def Inst.pieces (i : Inst) : Nat := 1 + i.args.size + i.refs.size

/-- The compiled types: definitions, nodes, members, instances, terms and names. -/
def Types.pieces (T : Types) : Nat :=
  T.defs.size + piecesOf Node.pieces T.nodes + T.owner.size + piecesOf Shape.pieces T.shapes +
    piecesOf Inst.pieces T.insts + T.terms.size + T.closed.size + T.syms.size

/-! ## Patterns -/

/-- A tree of runs: its nodes, each with the numbers of its tags. -/
def Runs.pieces : Runs → Nat
  | .leaf => 0
  | .node l _ _ _ tags _ r => 1 + tags.length + l.pieces + r.pieces

/--
A matcher, with every tree made (they are made when first needed): its
states, the runs of each state's targets, the tags of each. States with the
same targets share one tree; here it counts for each of them.
-/
def Matcher.pieces (m : Matcher) : Nat :=
  piecesOf (fun t : Thunk Runs => 1 + t.get.pieces) m.next + piecesOf (fun f : Option (List Nat) => 1 + (f.getD []).length) m.final

/-! ## Rules -/

def RCond.pieces (c : RCond) : Nat := 1 + piecesOf (fun o : ROp => 1 + o.op.operands.length) c.ops + c.floats.size

def RCheck.pieces : RCheck → Nat
  | .range _ _ _ => 1
  | .conds _ caps cs => 1 + caps.size + piecesOf RCond.pieces cs

def RItem.pieces : RItem → Nat
  | .expr c => 1 + c.pieces
  | .is i => 1 + i.matcher.pieces + piecesOf RCheck.pieces i.checks + i.caps.size

mutual
def Take.pieces : Take → Nat
  | .name _ _ => 0
  | .nest t => t.pieces
/-- What a binder takes: an entry for each name that is read, and for each nested binder. -/
def Takes.pieces : Takes → Nat
  | .nil => 0
  | .cons _ t rest => 1 + t.pieces + rest.pieces
end

def RClause.pieces (c : RClause) : Nat := 1 + c.init.size + c.takes.pieces + piecesOf RItem.pieces c.items

/-- An argument with the places on the way to it, at most 130. -/
def ArgSteps.pieces (a : ArgSteps) : Nat := 1 + a.path.length + a.through.length

/-- A rule without the sets of its file, which all rules of the file share. -/
def TRule.pieces (r : TRule) : Nat :=
  1 + (match r.tag with | some c => c.pieces | none => 0) + (r.cases.toList.map fun x => 1 + x.2.pieces).sum + piecesOf ArgSteps.pieces r.args +
    r.offs.size + r.uses.size

def PSet.pieces (s : PSet) : Nat := 1 + s.ints.elems.size + s.decs.elems.size + s.strs.elems.size + s.ids.elems.size

/-- The rules of a loaded schema, their sets apart. -/
def Schema.rulePieces (S : Schema) : Nat := (S.rules.toList.map fun x => 1 + x.2.pieces).sum

end Haus.Compiled
