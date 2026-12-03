import Haus.RuleLang.Proofs.Loaded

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

/-- What `load` returns: its definitions well formed, the functions evaluation calls those the checks read, every type's rule well formed. -/
theorem load_spec {input : Text} {R : Rules} (h : load input = .ok R) :
    ∃ ds env, parseFile input = .ok ds ∧ R.fns = env.fns ∧ EnvOk env ∧
      ((∀ d ∈ ds, d.LitsOk) → FnLits env) ∧ ∀ T ∈ R.types, T.Ok (∀ d ∈ ds, d.LitsOk) R.fns := by
  unfold load at h
  obtain ⟨ds, hds, h⟩ := bind_ok h
  obtain ⟨⟨env, ts⟩, hdefs, h⟩ := bind_ok h
  obtain ⟨_, _, h⟩ := bind_ok h
  cases h
  obtain ⟨henv, _, hfl, hts⟩ := loadDefs_ok _ _ ds [] [] [] env ts ⟨List.nodup_nil, fun _ h => (by cases h)⟩ hdefs
  refine ⟨ds, env, hds, rfl, henv, fun hl => hfl hl (fun _ _ h => (by cases h)), fun T hT => ?_⟩
  rcases hts T hT with hT | ⟨envT, ⟨more, rfl⟩, henvT, hok⟩
  · cases hT
  · rw [fns_append]
    refine (hok.weaken fun hl => ⟨hl, fun f F hm => ?_⟩).append _
    exact hfl hl (fun _ _ h => (by cases h)) f F (List.mem_append_right _ hm)

/-! ## Goal 1 and 2, as stated on `load` -/

/--
**Every pattern that loads is well formed.** For every compiled `s is p`,
the automaton is that of a core pattern with no tag inside a repetition,
every range of every set written low to high from a character, its tags
distinct and below the tag count matching is run with; and for a tag
pattern, the same without the tags.
-/
theorem load_patterns {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ T ∈ R.types, (∀ A m, T.tagRule = some (A, m) → TagOk A) ∧ ∀ bc ∈ T.cases, ∀ c, CCond.is c ∈ bc.2 → c.Ok := by
  obtain ⟨ds, env, _, _, _, _, hts⟩ := load_spec h
  exact fun T hT => ⟨(hts T hT).tag, (hts T hT).is⟩

/--
**Every condition that loads is kinded**, by the rules `HasKind` states
(the ones the 64-bit claim rests on), with the functions evaluation calls;
given that the file's text literals are within the string limit of core §7,
which the parser checks (`basicString`), not proven here.
-/
theorem load_kinds {input : Text} {R : Rules} (h : load input = .ok R)
    (hlits : ∀ ds, parseFile input = .ok ds → ∀ d ∈ ds, d.LitsOk) :
    ∀ T ∈ R.types, ∀ bc ∈ T.cases, ∀ e m, CCond.expr e m ∈ bc.2 → ∃ Γ, HasKind R.fns Γ e .bool := by
  obtain ⟨ds, env, hds, _, _, _, hts⟩ := load_spec h
  exact fun T hT => (hts T hT).expr (hlits ds hds)

/-- **The functions agree**: the functions a loaded rule's conditions call are the ones its checks read, each name once. -/
theorem load_agreeFns {input : Text} {R : Rules} (h : load input = .ok R) :
    ∃ env, R.fns = env.fns ∧ AgreeFns env R.fns := by
  obtain ⟨ds, env, _, hfns, henv, _, _⟩ := load_spec h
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
    ∀ T ∈ R.types,
      (∀ A m, T.tagRule = some (A, m) → ∃ e : Core, A = e.auto ∧ ∀ w, A.run 0 w ≠ none ↔ Accepts e w) ∧
      ∀ bc ∈ T.cases, ∀ c, CCond.is c ∈ bc.2 →
        ∃ e : Core, c.auto = e.auto ∧ ∀ w, c.auto.run c.tags w ≠ none ↔ Accepts e w := by
  intro T hT
  obtain ⟨htag, his⟩ := load_patterns h T hT
  refine ⟨fun A m hA => ?_, fun bc hbc c hc => ?_⟩
  · obtain ⟨e, rfl, hst, _, _⟩ := htag A m hA
    exact ⟨e, rfl, run_ne_none_iff e hst 0⟩
  · obtain ⟨e, hA, hst, _⟩ := his bc hbc c hc
    exact ⟨e, hA, fun w => by rw [hA]; exact run_ne_none_iff e hst c.tags w⟩

/--
**Captures are those of the one reading.** For a rule author: every pattern
that loads is unambiguous (no text has two readings), so when it matches,
each capture's text is fixed by the text alone: the offsets matching reports
are those of the one reading, whichever path the matcher kept.
-/
theorem load_captures {input : Text} {R : Rules} (h : load input = .ok R) :
    ∀ T ∈ R.types, ∀ bc ∈ T.cases, ∀ c, CCond.is c ∈ bc.2 →
      ∃ e : Core, c.auto = e.auto ∧ Unambiguous e.numbered ∧
        ∀ w cs, c.auto.run c.tags w = some cs → ∀ u, Reads e.numbered u → Ev.text u = w → cs = capsOf c.tags u := by
  intro T hT bc hbc c hc
  obtain ⟨e, hA, hst, hsets, hnd, hlt, hamb, -⟩ := (load_patterns h T hT).2 bc hbc c hc
  have hun : Unambiguous e.numbered := (ambiguous_eq_false_iff e hst hsets).mp (hA ▸ hamb)
  refine ⟨e, hA, hun, fun w cs hrun => ?_⟩
  rw [hA] at hrun
  exact run_captures e hst c.tags hnd hlt hun w cs hrun

end Haus.RuleLang
