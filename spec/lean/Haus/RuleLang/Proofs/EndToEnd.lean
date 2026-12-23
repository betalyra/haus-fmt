import Haus.RuleLang.Proofs.Loaded
import Haus.RuleLang.Proofs.MaskedSearch

/-!
# End to end: what every loaded rule guarantees

The phase-2 theorems (matching, captures, ambiguity, intervals) hold under
hypotheses about the patterns and expressions. Here they are discharged for
everything `load` accepts, and stated in terms of what `load` returns (the
compiled `Rules`) and what `checkCase` runs on a value: the automaton of an
`s is p` (`c.auto.run c.tags`, inside `runIs`), the tag rule's automaton
(`A.run 0`), and the condition expressions (`evalExpr R.fns R.fuel`).
-/

namespace Haus.RuleLang
open Haus

/-- What `load` returns: its definitions well formed, their text literals within the limit, the functions evaluation calls those the checks read, every type's rule well formed. -/
theorem load_spec {input : Text} {R : Rules} (h : load input = .ok R) :
    ∃ ds env, parseFile input = .ok ds ∧ (∀ d ∈ ds, d.LitsOk) ∧ R.fns = env.fns ∧ EnvOk env ∧
      FnLits env ∧ ∀ T ∈ R.types, T.Ok True R.fns := by
  unfold load at h
  obtain ⟨ds, hds, h⟩ := bind_ok h
  obtain ⟨_, hlits, h⟩ := bind_ok h
  have hl := checkTexts_ok hlits
  obtain ⟨⟨env, ts⟩, hdefs, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  cases h
  obtain ⟨henv, _, hfl, hts⟩ := loadDefs_ok _ _ ds [] [] [] [] 0 env ts ⟨List.nodup_nil, fun _ h => (by cases h)⟩
    (fun _ _ h => (by cases h)) (fun _ _ _ h => (by cases h)) hl hdefs
  have hfl' := hfl hl (fun _ _ h => (by cases h))
  refine ⟨ds, env, hds, hl, rfl, henv, hfl', fun T hT => ?_⟩
  rcases hts T hT with hT | ⟨envT, ⟨more, rfl⟩, henvT, hok⟩
  · cases hT
  · rw [fns_append]
    refine (hok.weaken fun _ => ⟨hl, fun f F hm => ?_⟩).append _
    exact hfl' f F (List.mem_append_right _ hm)

/-! ## Goal 1 and 2, as stated on `load` -/

/-- A compiled pattern of a type's rule: its tag clause's, or an `s is p` of a case clause. -/
def CType.HasPat (T : CType) (c : IsC) : Prop := T.tagRule = some c ∨ ∃ bc ∈ T.cases, CCond.is c ∈ bc.2

/--
**Every pattern that loads is well formed.** For every compiled `s is p`,
and the tag clause's pattern, the automaton is that of a core pattern with
no tag inside a repetition, every range of every set written low to high
from a character, its tags distinct and below the tag count matching is run
with, not ambiguous; every capture range it checks is on a capture of at
most 18 characters.
-/
theorem load_patterns {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ T ∈ R.types, ∀ c, T.HasPat c → c.Ok := by
  obtain ⟨ds, env, _, _, _, _, _, hts⟩ := load_spec h
  rintro T hT c (hc | ⟨bc, hbc, hc⟩)
  · exact (hts T hT).tag c hc
  · exact (hts T hT).is bc hbc c hc

/--
**Every condition that loads is kinded**, by the rules `HasKind` states
(the ones the 64-bit claim rests on), with the functions evaluation calls.
-/
theorem load_kinds {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ T ∈ R.types, ∀ bc ∈ T.cases, ∀ e m, CCond.expr e m ∈ bc.2 → ∃ Γ, HasKind R.fns Γ e .bool := by
  obtain ⟨ds, env, _, _, _, _, _, hts⟩ := load_spec h
  exact fun T hT => (hts T hT).expr trivial

/-- **The functions agree**: the functions a loaded rule's conditions call are the ones its checks read, each name once. -/
theorem load_agreeFns {input : Text} {R : Rules} (h : load input = .ok R) :
    ∃ env, R.fns = env.fns ∧ AgreeFns env R.fns := by
  obtain ⟨ds, env, _, _, hfns, henv, _, _⟩ := load_spec h
  exact ⟨env, hfns, hfns ▸ agreeFns henv.nodup⟩

/-! ## End to end -/

/--
**Matching is exact.** For a rule author: in every rule that loads, `s is p`
holds exactly for the texts the pattern describes. The automaton checking
runs (`runIs`, one pass over the text) accepts a text exactly when the
pattern, expanded (named patterns inlined, counts written out), reads it;
nothing is lost and nothing is added. The same holds for a tag pattern.
-/
theorem load_run_iff {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ T ∈ R.types, ∀ c, T.HasPat c →
      ∃ e : Core, c.auto = e.auto ∧ ∀ w, c.auto.run c.tags w ≠ none ↔ Accepts e w := by
  intro T hT c hc
  obtain ⟨e, hA, hst, _⟩ := load_patterns h T hT c hc
  exact ⟨e, hA, fun w => by rw [hA]; exact run_ne_none_iff e hst c.tags w⟩

/--
**Captures are those of the one reading.** For a rule author: every pattern
that loads is unambiguous (no text has two readings), so when it matches,
each capture's text is fixed by the text alone: the offsets matching reports
are those of the one reading, whichever path the matcher kept.
-/
theorem load_captures {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ T ∈ R.types, ∀ c, T.HasPat c →
      ∃ e : Core, c.auto = e.auto ∧ Unambiguous e.numbered ∧
        ∀ w cs, c.auto.run c.tags w = some cs → ∀ u, Reads e.numbered u → Ev.text u = w → cs = capsOf c.tags u := by
  intro T hT c hc
  obtain ⟨e, hA, hst, hsets, _, hnd, hlt, hamb, -⟩ := load_patterns h T hT c hc
  have hun : Unambiguous e.numbered := (ambiguous_eq_false_iff e hst hsets).mp (hA ▸ hamb)
  refine ⟨e, hA, hun, fun w cs hrun => ?_⟩
  rw [hA] at hrun
  exact run_captures e hst c.tags hnd hlt hun w cs hrun

/--
**The masked ambiguity search is exact for every loaded pattern.**
Every pattern `load` accepts has non-empty well-formed sets (`Core.SetsNonempty`)
and no tag inside a repetition, discharging the `SetsNonempty` hypothesis of
`auto_masked_eq` and `emp_compile_verdict` end to end from `load`.
-/
theorem load_masked_eq {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ T ∈ R.types, ∀ c, T.HasPat c →
      ∃ e : Core, c.auto = e.auto ∧ e.SetsNonempty ∧
        c.auto.masked = c.auto.ambiguous ∧ c.auto.masked = false := by
  intro T hT c hc
  obtain ⟨e, hA, hst, hsets, hne, _, _, hamb, -⟩ := load_patterns h T hT c hc
  have hm := auto_masked_eq e hst hsets hne
  exact ⟨e, hA, hne, by rw [hA]; exact hm, by rw [hA, hm, ← hA]; exact hamb⟩

end Haus.RuleLang
