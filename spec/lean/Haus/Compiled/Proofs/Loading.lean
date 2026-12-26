import Haus.Compiled.Proofs.Waiting
import Haus.Compiled.Proofs.Weighing

/-!
# The work of loading, against the text (core §14, "The work of loading")

`compileTypes_text`: compiling the types of a schema takes at most a constant
number of steps for each character of its files and for each entry of its
load cost, whether it ends or fails. It is `compileTypes_runs` (the steps
against what the files hold) and `parse_weighs` (what they hold against their
text) together.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

theorem Def.typeWeight_le (d : Def) : d.typeWeight ≤ d.weight := by
  cases d <;> simp only [Def.typeWeight, Def.weight, TypeDef.weight] <;> omega

/-- The types of a file are a part of what it holds. -/
theorem File.typeWeight_le (f : File) : f.typeWeight ≤ f.weight := by
  have h := sum_map_le (f := Def.typeWeight) (g := Def.weight) f.defs.toList fun d _ => d.typeWeight_le
  have e : sumOf (fun i : Import => 1 + i.names.size) f.imports = (f.imports.toList.map Import.weight).sum := rfl
  simp only [File.typeWeight, File.weight, e]
  unfold sumOf
  omega

/-- The files of a schema are what the parser gives for these texts, one after the other. -/
def FromTexts (texts : List Text) (units : List SUnit) : Prop := Each (fun t u => parse t = .ok u.file) texts units

/-- The characters of the files, and one for each. -/
def textSize (texts : List Text) : Nat := (texts.map fun t => t.length + 1).sum

theorem FromTexts.parsed : ∀ {texts : List Text} {units : List SUnit}, FromTexts texts units → ∀ u ∈ units, u.file.Parsed
  | [], [], _, _, h => nomatch h
  | _ :: _, u :: _, ⟨h1, h2⟩, v, hv => by
    rcases List.mem_cons.mp hv with rfl | hv
    · exact parse_parsed h1
    · exact FromTexts.parsed h2 v hv

theorem FromTexts.weight : ∀ {texts : List Text} {units : List SUnit}, FromTexts texts units → (units.map fun u => u.file.weight).sum ≤ 8 * textSize texts
  | [], [], _ => Nat.le_refl _
  | t :: ts, u :: us, ⟨h1, h2⟩ => by
    have := parse_weighs h1
    have := FromTexts.weight h2
    simp only [textSize, List.map_cons, List.sum_cons] at *; omega

/--
**Compiling the types is linear in the files and the load cost**: at most
51,208 steps for each character, and 456 for each entry, which weighs 32; no
loop ends by its fuel. That is so whether loading ends or fails.
-/
theorem compileTypes_text {texts : List Text} {units : Array SUnit} (ht : FromTexts texts units.toList) (lenient : Bool) {s : LoadSt TSt} (h0 : s.data = {}) (hc : s.cost ≤ loadBudget) :
    Exec (compileTypes units lenient) s (fun _ t => t.work ≤ s.work + 51208 * textSize texts + 456 * t.entries + 1)
      (fun e t => e.code ≠ .outOfFuel ∧ t.work ≤ s.work + 51208 * textSize texts + 456 * t.entries + 1) := by
  have h1 : allWeight units ≤ 8 * textSize texts :=
    Nat.le_trans (sum_map_le units.toList fun u _ => u.file.typeWeight_le) ht.weight
  exact (compileTypes_runs (fun u hu => ht.parsed u (Array.mem_toList_iff.mpr hu)) lenient h0 hc).mono (fun _ _ h => by have := h.2.1; omega) fun _ _ h => ⟨h.1, by have := h.2.1; omega⟩

end Haus.Compiled
