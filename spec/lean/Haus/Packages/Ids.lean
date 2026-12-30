import Haus.Packages.Folders

/-!
# One id, one file (spec §13.3, "Identity")

The id of a type in a file outside a package starts with the file's path
from the root, without `.schema.haus` at its end (`fileId`). An entry file
`order` and a file `order.schema.haus` beside it would share one; so an
import that reaches a file with the entry file's id is an `import-cycle`
(`isEntry`).

`one_id_one_file`: two different files outside packages that a successful
run loads never have the same id. The files loaded are the run's targets
(`St.finished`): the entry file, and those reached from it by relative
imports. It asks of the tree what a file system gives: a name in a directory
is not empty and has no `/` (`Tree.Named`).

The ids of packages start with `@` (`Class.typeId`), and two packages of a
run differ in the name (`Classes.distinct`, `typeId_injective`); those of
standard modules start with `std/`; a file's starts with `./`
(`fileId_start`).
-/

namespace Haus.Packages

/-- The names in the tree are names: none is empty, none has a `/`. -/
def Tree.Named (t : Tree) : Prop := ∀ e ∈ t.entries, ∀ n ∈ e.1, n ≠ "" ∧ '/' ∉ n.toList

theorem fileId_start (base p : Path) : "./".toList <+: (fileId base p).toList := by
  unfold fileId; simp only [String.toList_append]; exact List.prefix_append _ _

/-! ## The id of a file that is imported -/

theorem joined_injective : ∀ {a b : List String}, a ≠ [] → b ≠ [] → (∀ n ∈ a, n ≠ "" ∧ '/' ∉ n.toList) → (∀ n ∈ b, n ≠ "" ∧ '/' ∉ n.toList) →
    "/".intercalate a = "/".intercalate b → a = b
  | [], _, h, _, _, _, _ => absurd rfl h
  | _ :: _, [], _, h, _, _, _ => absurd rfl h
  | [x], [y], _, _, _, _, h => by simpa using h
  | [x], y :: z :: r, _, _, hx, _, h => by
    rw [String.intercalate_singleton, String.intercalate_cons_cons] at h
    exact absurd (by rw [h]; simp) (hx x (by simp)).2
  | x :: z :: r, [y], _, _, _, hy, h => by
    rw [String.intercalate_singleton, String.intercalate_cons_cons] at h
    exact absurd (by rw [← h]; simp) (hy y (by simp)).2
  | x :: z :: r, y :: w :: q, _, _, hx, hy, h => by
    rw [String.intercalate_cons_cons, String.intercalate_cons_cons] at h
    have h := congrArg String.toList h
    simp only [String.toList_append, List.append_assoc] at h
    obtain ⟨h1, h2⟩ := append_cons_cancel (x := '/') (hx x (by simp)).2 (hy y (by simp)).2 (by simpa using h)
    have := joined_injective (a := z :: r) (b := w :: q) (by simp) (by simp) (fun n hn => hx n (List.mem_cons_of_mem _ hn))
      (fun n hn => hy n (List.mem_cons_of_mem _ hn)) (String.toList_inj.mp (by simpa using h2))
    rw [String.toList_inj.mp h1, this]

/-- What the walk of a relative import reaches is the directory it starts from, with the names walked. -/
theorem walkNames_ok {t : Tree} : ∀ {names : List String} {d r : Path}, walkNames t d names = .ok r → r = d ++ names
  | [], d, r, h => by unfold walkNames at h; cases h; simp
  | n :: rest, d, r, h => by
    unfold walkNames at h
    split at h
    · cases h
    · cases h
    · rw [walkNames_ok h]; simp
    · split at h
      · next hr => cases h; rw [List.isEmpty_iff.mp hr]
      · cases h

/-- What a relative import leads to is inside the root, below it. -/
theorem fileTarget_below {t : Tree} {base p : Path} {path : String} {r : Path} (h : fileTarget t base p path = .ok r) : ∃ l, l ≠ [] ∧ r = base ++ l := by
  unfold fileTarget at h
  dsimp only at h
  split at h
  · cases h
  · next hb =>
    obtain ⟨d, hd⟩ : base <+: _ := List.isPrefixOf_iff_prefix.mp (by simpa only [Bool.not_eq_true', Bool.not_eq_false] using hb)
    rw [walkNames_ok h, ← hd, List.append_assoc]
    refine ⟨_, ?_, rfl⟩
    intro e
    have e := (List.append_eq_nil_iff.mp e).2
    have all : ∀ {f : String → Bool} {l : List String}, l.dropWhile f = [] → ∀ x ∈ l, f x = true := by
      intro f l
      induction l with
      | nil => simp
      | cons a l ih =>
        intro h
        rw [List.dropWhile_cons] at h
        split at h
        · next ha => exact List.forall_mem_cons.mpr ⟨ha, ih h⟩
        · cases h
    have := all e _ (show (splitPath path).getLastD "" ++ ".schema.haus" ∈ fileComps path by unfold fileComps; simp)
    simp only [Bool.or_eq_true, beq_iff_eq] at this
    rcases this with h | h <;> have h := congrArg (·.toList.length) h <;> simp at h

theorem endsWith_iff {s x : String} : s.endsWith x = true ↔ x.toList <:+ s.toList := by
  have := String.Slice.endsWith_string_iff (pat := x) (s := s.toSlice)
  rwa [String.copy_toSlice] at this

theorem fileId_schema {base l : Path} (hl : l ≠ []) (hs : l.getLast?.any (·.endsWith ".schema.haus") = true) :
    (fileId base (base ++ l)).toList ++ ".schema.haus".toList = "./".toList ++ ("/".intercalate l).toList := by
  have hsuf : ".schema.haus".toList <:+ ("/".intercalate l).toList := by
    obtain ⟨n, hn, he⟩ : ∃ n, l.getLast? = some n ∧ n.endsWith ".schema.haus" = true := by
      cases hg : l.getLast? with
      | none => rw [hg] at hs; simp at hs
      | some n => rw [hg] at hs; exact ⟨n, rfl, by simpa using hs⟩
    have h1 : ".schema.haus".toList <:+ n.toList := endsWith_iff.mp he
    have h2 : l = l.dropLast ++ [n] := by
      rw [List.getLast?_eq_some_getLast hl] at hn
      cases hn; exact (List.dropLast_concat_getLast hl).symm
    refine h1.trans ?_
    by_cases hd : l.dropLast = []
    · rw [h2, hd]; simp
    · rw [h2, String.intercalate_append_of_ne_nil hd (by simp), String.intercalate_singleton, String.toList_append]
      exact List.suffix_append _ _
  have hshow : showPath ((base ++ l).drop base.length) = "/".intercalate l := by
    unfold showPath; simp [hl]
  unfold fileId
  rw [hshow]
  generalize "/".intercalate l = s at hsuf ⊢
  have he : s.endsWith ".schema.haus" = true := endsWith_iff.mpr hsuf
  obtain ⟨x, hx⟩ := hsuf
  simp only [he, ↓reduceIte, String.toList_append]
  have : (s.dropEnd ".schema.haus".length).toString.toList = x := by
    show (s.dropEnd ".schema.haus".length).copy.toList = x
    rw [String.toList_copy_dropEnd, ← hx, List.length_append, show ".schema.haus".length = ".schema.haus".toList.length from rfl, Nat.add_sub_cancel,
      List.take_left]
  rw [this, List.append_assoc, hx]

/-- Two imported files with one id are one file. -/
theorem fileId_injective {base l m : Path} (hl : l ≠ []) (hm : m ≠ []) (hln : ∀ n ∈ l, n ≠ "" ∧ '/' ∉ n.toList) (hmn : ∀ n ∈ m, n ≠ "" ∧ '/' ∉ n.toList)
    (hls : l.getLast?.any (·.endsWith ".schema.haus") = true) (hms : m.getLast?.any (·.endsWith ".schema.haus") = true)
    (h : fileId base (base ++ l) = fileId base (base ++ m)) : l = m := by
  have h1 := fileId_schema (base := base) hl hls
  have h2 := fileId_schema (base := base) hm hms
  rw [h, h2] at h1
  exact (joined_injective hm hl hmn hln (String.toList_inj.mp (List.append_cancel_left h1))).symm

/-! ## The files of a run -/

/-- What is known of a file that a run loads: it is the first one, or an import led to it. -/
def Imported (V : View) (T₀ : Target) (T : Target) : Prop :=
  T = T₀ ∨ ∀ q, T = .file q → isEntry V.base V.entry q = false ∧ V.tree.kindAt? q = some .file ∧
    q.getLast?.any (·.endsWith ".schema.haus") = true ∧ ∃ l, l ≠ [] ∧ q = V.base ++ l

theorem Reach.imported {V : View} {κ : Core} (hg : Good V 0 κ) {T₀ T : Target} (h₀ : T₀ ∈ κ.finished) (h : Reach V T₀ T) :
    T ∈ κ.finished ∧ Imported V T₀ T := by
  induction h with
  | refl => exact ⟨h₀, .inl rfl⟩
  | @tail T T' _ hl ih =>
    refine ⟨hg.loads ih.1 hl, .inr fun q hq => ?_⟩
    subst hq
    obtain ⟨importer, imps, hs, imp, hi, hr⟩ := hl
    have himp := (hg.local_ T ih.1).imports hs imp hi
    unfold ImpOk at himp
    unfold Res at hr
    split at himp
    · rename_i heq; rw [heq] at hr; exact hr.elim
    · rename_i path heq
      rw [heq] at hr
      split at himp
      · exact himp.elim
      · obtain ⟨real, h1, -, h3, h4, h5, -⟩ := himp
        obtain ⟨real', h1', e⟩ := hr
        cases e
        rw [h1] at h1'; cases h1'
        exact ⟨h5, h4, h3, fileTarget_below h1⟩
    · rename_i name major heq
      rw [heq] at hr
      obtain ⟨_, _, _, _, e⟩ := hr
      cases e

/--
**One id, one file** (§13.3): two different files outside packages that a
successful run loads, the entry file and what relative imports reach, never
have the same id. `base` is the root of the build.
-/
theorem one_id_one_file {t : Tree} {c : Config} {root : Path} {w : Walk} {S : St} (ht : t.Named) (h : runIn t c root w = (.ok (), S))
    {real base : Path} (hr : t.realPath root = .ok real) (hb : baseRes t c.root root real = .ok base)
    {p q : Path} (hp : .file p ∈ S.finished) (hq : .file q ∈ S.finished) (he : fileId base p = fileId base q) : p = q := by
  obtain ⟨g, b, s₁, real', base', e, s₂, r, hg, hr', hb', he', hl⟩ := runIn_load h
  rw [hr] at hr'; cases hr'
  rw [hb] at hb'; cases hb'
  -- The state that loading starts from has no targets.
  have gA := givenPackages_ok (env := { tree := t, config := c }) (κ := ({} : St).core) {} ⟨Tr.empty, rfl⟩
  rw [hg] at gA
  obtain ⟨⟨htr, hcore⟩, -⟩ := gA
  have eA := entryTarget_at (env := { tree := t, config := c, given := g, broken := b }) (κ := s₁.core)
    (real := real) (base := base) (gs := g) s₁ ⟨Tr.of_view htr rfl rfl, rfl⟩
  rw [he'] at eA
  obtain ⟨⟨htr₂, hcore₂⟩, hres⟩ := eA
  have hcore₂ : s₂.core = Core.empty := hcore₂.trans hcore
  generalize henv : ({ tree := t, config := c, given := e.2, broken := b, base, entry := real } : Env) = env at hl
  have htr₃ : Tr env.view s₂ := by subst henv; exact Tr.of_view htr₂ rfl rfl
  have gB := load_good (w := w) (c.limits.files + 1) e.1 s₂.core s₂ ⟨htr₃, hcore₂ ▸ Good.empty, Grows.refl _⟩
  rw [hl] at gB
  obtain ⟨⟨-, hgood, -⟩, hret⟩ := gB
  have rB := load_reach (T₀ := e.1) (w := w) (c.limits.files + 1) e.1 Reach.refl s₂
    ⟨htr₃, fun T h => by rw [hcore₂] at h; simp [Core.empty] at h⟩
  rw [hl] at rB
  have key : ∀ x, .file x ∈ S.finished → x = real ∨ isEntry base real x = false ∧ ∃ l, l ≠ [] ∧ x = base ++ l ∧
      (∀ n ∈ l, n ≠ "" ∧ '/' ∉ n.toList) ∧ l.getLast?.any (·.endsWith ".schema.haus") = true := by
    intro x hx
    rcases (Reach.imported hgood hret.1 (rB.2 _ hx)).2 with h1 | h1
    · left
      rcases hres with ⟨-, h2⟩ | ⟨_, _, _, _, h2⟩ <;> rw [h2] at h1 <;> cases h1
      rfl
    · right
      obtain ⟨h1, h2, h3, l, h4, h5⟩ := h1 x rfl
      subst henv
      subst h5
      refine ⟨h1, l, h4, rfl, fun n hn => ?_, ?_⟩
      · obtain ⟨y, hy, hye⟩ := List.mem_map.mp (kindAt_file_mem h2)
        exact ht y hy n (by rw [hye]; exact List.mem_append_right _ hn)
      · rw [List.getLast?_append, List.getLast?_eq_some_getLast h4, Option.some_or, ← List.getLast?_eq_some_getLast h4] at h3; exact h3
  have clash : ∀ {x : Path}, isEntry base real x = false → fileId base x ≠ fileId base real := by
    intro x h1 h2; unfold isEntry at h1; simp [h2] at h1
  rcases key p hp with rfl | ⟨h1, l, l1, rfl, l2, l3⟩ <;> rcases key q hq with rfl | ⟨h2, m, m1, rfl, m2, m3⟩
  · rfl
  · exact absurd he.symm (clash h2)
  · exact absurd he (clash h1)
  · rw [fileId_injective l1 m1 l2 m2 l3 m3 he]

end Haus.Packages
