import Haus.Packages.Reads

/-!
# Name isolation (R5, P6)

Resolving `@org/name` from an importer looks only at the packages given
explicitly with that name (`candidates_from`): by their directory, or in a
folder when none is given by its directory. No `node_modules` directory or
ambient filesystem path is searched (`candidates_tree_indep`: `candidates`
does not inspect the tree or open any file).
-/

namespace Haus.Packages

/-- No package with this name is given by its directory. -/
def NoneByDir (env : Env) (name : String) : Prop := ∀ g ∈ env.given, g.byDir = true → g.name ≠ name

/--
**Where a package is found** (R5, §13.3 "Resolution"): every candidate for
`name` is a package given explicitly with that name (by its directory, or in
a folder when none is given by its directory).
-/
theorem candidates_from {env : Env} {imp : Importer} {name : String} :
    Triple env (fun _ => True) (candidates imp name)
      (fun ds _ => ∀ d ∈ ds,
        ∃ g ∈ env.given, g.name = name ∧ g.dir = d.1 ∧ (g.byDir = true ∨ NoneByDir env name))
      (fun _ => True) := by
  unfold candidates
  refine Triple.bind_modify (fun _ => True) (fun _ _ => True.intro) ?_
  apply Triple.bind_ask
  dsimp only
  split
  · rename_i hne
    refine Triple.pure fun _ _ d hd => ?_
    simp only [List.mem_map, List.mem_filter, Bool.and_eq_true, beq_iff_eq] at hd
    obtain ⟨g, ⟨hg, hb, hn⟩, rfl⟩ := hd
    exact ⟨g, hg, hn, rfl, Or.inl hb⟩
  rename_i hempty
  have hnone : NoneByDir env name := by
    intro g hg hb hn
    have he : (env.given.filter fun g => g.byDir && g.name == name).isEmpty = true := by simpa using hempty
    have : g ∈ env.given.filter fun g => g.byDir && g.name == name := List.mem_filter.mpr ⟨hg, by simp [hb, hn]⟩
    rw [List.isEmpty_iff.mp he] at this
    simp at this
  split
  · apply Triple.bind_ask
    exact Triple.bind_fail fun _ _ => True.intro
  · refine Triple.pure fun _ _ d hd => ?_
    simp only [List.mem_map, List.mem_filter, Bool.and_eq_true, beq_iff_eq] at hd
    obtain ⟨g, ⟨hg, -, hn⟩, rfl⟩ := hd
    exact ⟨g, hg, hn, rfl, Or.inr hnone⟩

/--
**Tree independence** (R5): finding candidates for `@org/name` never looks
at the file tree and reads no file — two environments with the same `given`
and `broken` give the exact same result and state.
-/
theorem candidates_tree_indep {env env' : Env} {s : St} {imp : Importer} {name : String}
    (hg : env'.given = env.given) (hb : env'.broken = env.broken) :
    go (candidates imp name) env' s = go (candidates imp name) env s := by
  unfold candidates
  simp only [go_bind, go_modify, go_ask, hg]
  split
  · rfl
  · split
    · simp only [go_bind, go_ask, go_fail, hb]
    · rfl

end Haus.Packages
