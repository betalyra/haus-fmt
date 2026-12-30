import Haus
import Lean.Elab.Command
import Lean.Util.CollectAxioms

/-!
# The main theorems, and what they rest on

`lake env lean Axioms.lean`, after `lake build`, fails when one of these
theorems is gone or rests on anything but Lean's own three axioms
(`propext`, `Classical.choice`, `Quot.sound`): a `sorry`, a `native_decide`
or an axiom of the model. It prints a line for each.
-/

open Lean Elab Command

/-- Each of these is a theorem that rests on Lean's own axioms only. -/
elab "#rests_on_lean " names:ident* : command => do
  for name in names do
    let n ← liftCoreM (realizeGlobalConstNoOverloadWithInfo name)
    match (← getEnv).find? n with
    | some (.thmInfo _) =>
      let used ← liftCoreM (collectAxioms n)
      let bad := used.filter fun a => !(a == ``propext || a == ``Classical.choice || a == ``Quot.sound)
      if bad.isEmpty then IO.println s!"ok {n}" else throwErrorAt name "{n} rests on {bad.toList}"
    | _ => throwErrorAt name "{n} is no theorem"

-- The data format.
#rests_on_lean
  Haus.parse_correct Haus.RoundTrip.parse_canonical Haus.RoundTrip.canonical_eq_iff Haus.Linear.parseC_cost

-- No raw control character but tab, LF and CR, no separator that an editor starts a line at, no bidi control.
#rests_on_lean
  Haus.Grammar.File.noLineSep Haus.parse_noLineSep Haus.parse_controls Haus.parse_noBidi

-- Streams: one that starts with `#haus` ends there, whatever follows and however it is cut.
#rests_on_lean
  Haus.Stream.Bytes.read_directive Haus.Stream.Bytes.read_pieces Haus.Stream.readWith_directive Haus.Stream.readWith_correct Haus.Stream.readL_correct

-- JSON text: counted before it is parsed, it reads back, and an error has a place in it; what is made faster gives the same results.
#rests_on_lean
  Haus.JSON.parse_write_iff Haus.JSON.parseText_too_long Haus.JSON.parse_error_within Haus.JSON.overLimit_none Haus.numberPrefix_eq_fast Haus.Built.num_eq

-- Writing with a schema: no field that a closed record doesn't list, and a decoded value as it is.
#rests_on_lean
  Haus.Schema.decode_listed Haus.Schema.listed_closed Haus.Schema.encodeWith_closed Haus.Schema.schemaBased_round_trip

-- Memory: what a parser and a decoder give is linear in the text, whatever the schema is.
#rests_on_lean
  Haus.Compiled.parse_pieces Haus.Compiled.decode_pieces Haus.Compiled.decode_text_pieces

-- Memory: what a loaded schema holds of its types, and the matcher of a pattern.
#rests_on_lean
  Haus.Compiled.compileTypes_pieces Haus.Compiled.loadUnits_typePieces Haus.Compiled.loadText_typePieces
  Haus.Compiled.make_pieces Haus.Compiled.use_matcher

-- The loops over conditions end by themselves.
#rests_on_lean
  Haus.Compiled.kindOf_ends Haus.Compiled.valueOf_ends Haus.Compiled.segment_ends Haus.Compiled.loadFn_counts Haus.Compiled.kindOf_counts

-- Reading a schema file: linear work, and the place after a value.
#rests_on_lean
  Haus.Compiled.parseC_eq Haus.Compiled.parseC_work Haus.Compiled.Parse.valueLen_ok

-- The compiled schema: loading.
#rests_on_lean
  Haus.Compiled.parse_parsed Haus.Compiled.parse_weighs
  Haus.Compiled.buildTypes_runs Haus.Compiled.compileTypes_runs Haus.Compiled.compileTypes_text Haus.Compiled.compileTypes_sound
  Haus.Compiled.loadChars_costs Haus.Compiled.loadFn_costs Haus.Compiled.loadPat_costs Haus.Compiled.loadDefs_text
  Haus.Compiled.valueLoop_same Haus.Compiled.useChecks_runs Haus.Compiled.loadPat_fits Haus.Compiled.loadRule_runs Haus.Compiled.loadRules_runs
  Haus.Compiled.loadUnits_runs Haus.Compiled.loadUnits_linear Haus.Compiled.loadUnits_constant Haus.Compiled.loadText_linear
  Haus.Compiled.loadText_too_large

-- The compiled schema: everything written counts, and what is built was counted.
#rests_on_lean
  Haus.Compiled.written_le Haus.Compiled.coreSize_le Haus.Compiled.use_once Haus.Compiled.FileEnv.paid
  Haus.Compiled.ENode.count_pos Haus.Compiled.resolveExp_count
  Haus.Compiled.TNode.written_pos Haus.Compiled.compileTypes_once

-- The compiled schema: what its rules mean, and what checking takes.
#rests_on_lean
  Haus.Compiled.loadRules_counts Haus.Compiled.loadRules_means Haus.Compiled.loadRules_decides
  Haus.Compiled.loadRule_ambiguous
  Haus.Compiled.takes_nests Haus.Compiled.stdOk Haus.Compiled.Schema.decode_within Haus.Compiled.decode_text_within Haus.Packages.loadAll_within

-- Resolving imports: within the limits of all a build's files, the same in every order, with more folders or an error, blind to other files.
#rests_on_lean
  Haus.Packages.texts_le Haus.Packages.entries_le Haus.Packages.count_le Haus.Packages.reads_nodup Haus.Packages.reads_allowed
  Haus.Packages.resolveIn_walk Haus.Packages.resolveIn_walk_error Haus.Packages.resolveIn_addFolders Haus.Packages.resolveIn_other_files
  Haus.Packages.one_id_one_file
