import Haus.Packages.Compile
import Haus.Compiled.Proofs.Checking

/-!
# Checking with a schema of several files (core §9 item 8, §14)

`loadAll_within`: `Schema.decode_within` for a schema that is loaded from a
tree of files, with the files it imports and the packages it reaches: each
of them is read by `Compiled.parse` (`schemaUnits_parsed`).
-/

set_option autoImplicit false

namespace Haus.Packages
open Haus

theorem mapM_mem {ε α β : Type} {f : α → Except ε β} : ∀ {as : List α} {bs : List β}, as.mapM f = .ok bs → ∀ b ∈ bs, ∃ a, f a = .ok b
  | [], bs, h, b, hb => by simp only [List.mapM_nil] at h; cases h; cases hb
  | a :: as, bs, h, b, hb => by
    rw [List.mapM_cons] at h
    obtain ⟨b', h1, h⟩ := Compiled.except_bind h
    obtain ⟨bs', h2, h⟩ := Compiled.except_bind h
    cases h
    rcases List.mem_cons.mp hb with rfl | hb
    · exact ⟨a, h1⟩
    · exact mapM_mem h2 b hb

/-- Every file of a schema is what the parser gives for a text. -/
theorem schemaUnits_parsed {tree : Tree} {base : Path} {o : Outcome} {units : Array Compiled.SUnit} (h : schemaUnits tree base o = .ok units) : ∀ u ∈ units, u.file.Parsed := by
  unfold schemaUnits at h
  dsimp only at h
  obtain ⟨apps, h1, h⟩ := Compiled.except_bind h
  obtain ⟨pkgs, h2, h⟩ := Compiled.except_bind h
  cases h
  intro u hu
  -- Each is read from its bytes: valid UTF-8, parsed, its imports found.
  rcases List.mem_append.mp (by simpa using hu : u ∈ apps ++ pkgs) with hu | hu
  · obtain ⟨p, h⟩ := mapM_mem h1 u hu
    split at h
    · split at h
      · split at h
        · cases h
        · next file hf =>
          obtain ⟨imports, _, h⟩ := Compiled.except_bind h
          cases h
          exact Compiled.parse_parsed hf
      · cases h
    · cases h
  · obtain ⟨c, h⟩ := mapM_mem h2 u hu
    split at h
    · split at h
      · cases h
      · next file hf =>
        obtain ⟨imports, _, h⟩ := Compiled.except_bind h
        cases h
        exact Compiled.parse_parsed hf
    · cases h

/-- **Checking takes at most 225 steps for each value and 65 for each character** with a schema of any number of files and packages. -/
theorem loadAll_within {tree : Tree} {base : Path} {o : Outcome} {S : Compiled.Schema} (h : loadAll tree base o = .ok S) {name : String} {p : Compiled.Pos} {stream : Bool}
    (hp : S.typeOf name = some (p, stream)) (v : Value) :
    (∀ e, (S.decode p v).1 = .error e → e.code ≠ .stepBudget) ∧ (S.decode p v).2.steps ≤ 225 * (Compiled.measure v).1 + 65 * (Compiled.measure v).2 := by
  unfold loadAll at h
  obtain ⟨_, _, h⟩ := Compiled.except_bind h
  dsimp only at h
  split at h
  · cases h
  · obtain ⟨units, hu, h⟩ := Compiled.except_bind h
    split at h
    · next S' hl =>
      cases h
      unfold Compiled.load at hl
      split at hl
      · next S'' _ he => cases hl; exact Compiled.Schema.decode_within (schemaUnits_parsed hu) (Nat.zero_le _) he hp v
      · cases hl
    · cases h

end Haus.Packages
