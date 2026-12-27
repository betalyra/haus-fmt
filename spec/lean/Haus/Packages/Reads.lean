import Haus.Packages.Run

/-!
# What the resolver reads (R7) and how much (R4)

One invariant (`Inv`, with `K` for the searches) holds of every state of
every run, proven a function at a time with `Triple` (`Haus.Packages.Run`),
`load` by induction on its fuel, from the empty state (`runIn_K`):

- **The read set** (R7, P1, F6–F8), `reads_allowed`: every file opened is
  `Allowed`: a package's own `package.haus`, `schema.haus` or
  `package.json` (a regular file directly in a directory with a
  `package.haus`, never through a link: `PkgFile`), or a schema file (a
  regular file whose real path ends in `.schema.haus`, or the root:
  `SchemaFile`).
- **Each file once** (R4, P3), `reads_nodup`; so at most as many as the tree
  has files (`reads_length_le`).
- **The limits** (R4): `count_le`, at most `Limits.files` schema files, the
  root included; `openFile_spec`, the bytes of every file opened are within
  the limit its caller gives (`Limits.manifest` for `package.haus`,
  `Limits.schemaFile`, `Limits.packageJson`), or the run fails before using
  them.
- **Bounded lookups** (R4, F9), `lookups_le`: the searches for a package
  are at most the imports of the schema files loaded, at most the files
  loaded times the most imports in one file (`lookups_le_files`). The
  invariant has room for `j` more searches than imports noted (`K env root
  j`): an import's search comes after its file's imports are noted.
-/

namespace Haus.Packages

/-- A directory with a `package.haus` that is a regular file: a package's directory. -/
def PkgDir (t : Tree) (d : Path) : Prop := t.childKind? d "package.haus" = some .file

/--
A package's own file: its `package.haus`, `schema.haus` or `package.json`,
directly in a package's directory (not through a link), a regular file.
-/
def PkgFile (t : Tree) (p : Path) : Prop :=
  ∃ dir name, p = dir ++ [name] ∧ (name = "package.haus" ∨ name = "schema.haus" ∨ name = "package.json") ∧
    t.childKind? dir name = some .file ∧ PkgDir t dir

/-- A schema file: a regular file whose real path ends in `.schema.haus`, or the root's real path. -/
def SchemaFile (t : Tree) (root : Path) (p : Path) : Prop :=
  t.kindAt? p = some .file ∧ (p.getLast?.any (·.endsWith ".schema.haus") = true ∨ t.realPath root = .ok p)

/-- What the resolver may open (R7). -/
def Allowed (t : Tree) (root : Path) (p : Path) : Prop :=
  PkgFile t p ∨ SchemaFile t root p

/-- What holds of every state of a run (R4, R7). -/
structure Inv (t : Tree) (c : Config) (root : Path) (s : St) : Prop where
  nodup : s.reads.Nodup
  allowed : ∀ p ∈ s.reads, Allowed t root p
  manifests : ∀ d m, (d, m) ∈ s.manifests → PkgDir t d
  count : s.count ≤ c.limits.files
  scanned : s.scanned ≤ s.count
  imports : s.imports ≤ s.scanned * s.widest

/-- The invariant, with room for `j` more searches for packages than the imports noted so far (R4). -/
def K (env : Env) (root : Path) (j : Nat) (s : St) : Prop :=
  Inv env.tree env.config root s ∧ s.lookups + j ≤ s.imports

theorem K.congr {env : Env} {root : Path} {j : Nat} {s s' : St} (h : K env root j s)
    (hr : s'.reads = s.reads) (hm : s'.manifests = s.manifests) (hc : s'.count = s.count)
    (hsc : s'.scanned = s.scanned) (hi : s'.imports = s.imports) (hw : s'.widest = s.widest)
    (hl : s'.lookups = s.lookups) : K env root j s' := by
  obtain ⟨⟨hn, ha, hm', hc', hsc', hi'⟩, hl'⟩ := h
  exact ⟨⟨hr ▸ hn, hr ▸ ha, hm ▸ hm', hc ▸ hc', hsc ▸ hc ▸ hsc', hi ▸ hsc ▸ hw ▸ hi'⟩, hl ▸ hi ▸ hl'⟩

/-- A step that changes none of what `K` is about. -/
macro "kframe" : tactic => `(tactic| exact fun _ h => K.congr h rfl rfl rfl rfl rfl rfl rfl)

/-- A `modify` that changes none of what `K` is about. -/
macro "tmod" : tactic => `(tactic| refine Triple.bind_modify' (fun _ h => K.congr h rfl rfl rfl rfl rfl rfl rfl) ?_)

/-- Ends a program whose remaining steps are `pure`, `match` and `if`, keeping the invariant. -/
macro "tstep" : tactic => `(tactic| first
  | (with_reducible apply Triple.pure; intro _ h; exact h)
  | with_reducible apply Triple.bind_pure
  | with_reducible apply Triple.bind_look
  | with_reducible apply Triple.bind_ask
  | with_reducible apply Triple.bind_cfg
  | with_reducible exact Triple.bind_fail fun _ h => h
  | with_reducible exact Triple.fail fun _ h => h
  | with_reducible exact Triple.bind_throw fun _ h => h
  | with_reducible exact Triple.throw fun _ h => h
  | (with_reducible apply Triple.bind_get'; intro _ _)
  | split
  | dsimp only
  | (apply Triple.pure; intro _ h; exact h)
  | exact Triple.bind_fail fun _ h => h)

macro "tdone" : tactic => `(tactic| repeat tstep)

section
variable {env : Env} {root : Path} {j : Nat} {w : Walk}

/-- Counting changes nothing but what is counted and refused. -/
theorem count_frame {P : St → Prop} (hP : ∀ s c r, P s → P { s with counted := c, refused := r }) {i : Counted} {n : Nat} :
    Triple env P (count i n) (fun _ => P) P := by
  unfold count
  apply Triple.bind_get'
  intro s₀ _
  split
  · exact Triple.pure fun _ h => h
  · apply Triple.bind_cfg
    dsimp only
    split
    · exact Triple.bind_modify' (fun s h => hP s s.counted _ h) (Triple.fail fun _ h => h)
    · exact Triple.modify fun s h => hP s _ s.refused h

theorem listDir_frame {P : St → Prop} (hP : ∀ s c r, P s → P { s with counted := c, refused := r }) {d : Path} :
    Triple env P (listDir d) (fun _ => P) P := by
  unfold listDir
  apply Triple.bind_look
  apply Triple.bind_cfg
  exact count_frame hP

theorem listDirs_frame {P : St → Prop} (hP : ∀ s c r, P s → P { s with counted := c, refused := r }) :
    ∀ ds : List Path, Triple env P (listDirs ds) (fun _ => P) P
  | [] => Triple.pure fun _ h => h
  | _ :: ds => Triple.bind (listDir_frame hP) fun _ => listDirs_frame hP ds

theorem K.count {s : St} (c : List (Counted × Nat)) (r : Option (Counted × Nat)) (h : K env root j s) :
    K env root j { s with counted := c, refused := r } := K.congr h rfl rfl rfl rfl rfl rfl rfl

theorem listDir_spec {d : Path} : Triple env (K env root j) (listDir d) (fun _ => K env root j) (K env root j) :=
  listDir_frame fun _ => K.count

theorem listDirs_spec {ds : List Path} : Triple env (K env root j) (listDirs ds) (fun _ => K env root j) (K env root j) :=
  listDirs_frame (fun _ => K.count) ds

theorem endIfRefused_spec {P : St → Prop} {e : Err} : Triple env P (endIfRefused e) (fun _ => P) P := by
  unfold endIfRefused; tdone

theorem openSized_spec {p : Path} {limit : Nat} {tl : Nat → Err} (hp : Allowed env.tree root p) :
    Triple env (K env root j) (openSized p limit tl) (fun bs s => K env root j s ∧ bs.length ≤ limit) (K env root j) := by
  unfold openSized
  apply Triple.bind_read
  split
  · rename_i bs _
    apply Triple.bind_get
    intro s₀
    dsimp only
    have last : ∀ P : St → Prop, (∀ s, P s → K env root j s) →
        Triple env P (if bs.length > limit then (throw (tl bs.length) : M Unit) >>= fun _ => pure bs else pure bs)
          (fun bs s => K env root j s ∧ bs.length ≤ limit) (K env root j) := by
      intro P hP
      split
      · exact Triple.bind (Triple.throw hP) fun _ => Triple.pure fun _ h => h
      · exact Triple.pure fun s hs => ⟨hP s hs, by omega⟩
    split
    · rename_i hnew
      refine Triple.bind_modify (K env root j) ?_ (last _ fun _ h => h)
      rintro s ⟨⟨⟨hn, ha, hm, hc, hsc, hi⟩, hl⟩, rfl⟩
      refine ⟨⟨?_, ?_, hm, hc, hsc, hi⟩, hl⟩
      · exact List.nodup_append.mpr ⟨hn, List.nodup_cons.mpr ⟨by simp, List.nodup_nil⟩, fun a ha b hb => by
          simp at hb; subst hb; rintro rfl; exact hnew ha⟩
      · intro q hq
        rcases List.mem_append.mp hq with hq | hq
        · exact ha q hq
        · simp at hq; subst hq; exact hp
    · exact last _ fun _ h => h.1
  · exact Triple.fail fun _ h => h

theorem openFile_spec {p : Path} {limit : Nat} {tl : Nat → Err} (hp : Allowed env.tree root p) :
    Triple env (K env root j) (openFile p limit tl) (fun bs s => K env root j s ∧ bs.length ≤ limit) (K env root j) := by
  unfold openFile
  refine Triple.bind (openSized_spec hp) fun bs => ?_
  apply Triple.pre_and; intro hbs
  apply Triple.bind_cfg
  exact Triple.bind (count_frame fun _ => K.count) fun _ => Triple.pure fun _ h => ⟨h, hbs⟩

/-- Reading a file loads no schema file and scans none. -/
theorem openFile_counted {p : Path} {limit : Nat} {tl : Nat → Err} :
    Triple env (fun s => s.scanned < s.count) (openFile p limit tl) (fun _ s => s.scanned < s.count) (fun _ => True) := by
  unfold openFile openSized
  refine Triple.bind (R := fun _ s => s.scanned < s.count) ?_ fun bs => ?_
  · apply Triple.bind_read
    split
    · apply Triple.bind_get'; intro _ _
      dsimp only
      split
      · refine Triple.bind_modify (fun s => s.scanned < s.count) (fun _ h => h) ?_
        split
        · exact Triple.bind_throw fun _ _ => True.intro
        · exact Triple.pure fun _ h => h
      · split
        · exact Triple.bind_throw fun _ _ => True.intro
        · exact Triple.pure fun _ h => h
    · exact Triple.fail fun _ _ => True.intro
  · apply Triple.bind_cfg
    exact Triple.bind (Triple.mono (count_frame (P := fun s => s.scanned < s.count) fun _ _ _ h => h) (fun _ h => h) (fun _ _ h => h)
      fun _ _ => True.intro) fun _ => Triple.pure fun _ h => h

theorem openPackageFile_counted {dir : Path} {name : String} {limit : Nat} {code : Code} {owner : String} :
    Triple env (fun s => s.scanned < s.count) (openPackageFile dir name limit code owner) (fun _ s => s.scanned < s.count) (fun _ => True) := by
  unfold openPackageFile
  refine Triple.bind (Triple.mono (listDir_frame (P := fun s => s.scanned < s.count) fun _ _ _ h => h) (fun _ h => h) (fun _ _ h => h)
    fun _ _ => True.intro) fun _ => ?_
  apply Triple.bind_look
  split
  · exact Triple.pure fun _ h => h
  · exact Triple.bind openFile_counted fun _ => Triple.pure fun _ h => h
  · exact Triple.fail fun _ _ => True.intro
  · exact Triple.fail fun _ _ => True.intro

theorem openPackageFile_spec {dir : Path} {name : String} {limit : Nat} {code : Code} {owner : String}
    (hname : name = "package.haus" ∨ name = "schema.haus" ∨ name = "package.json")
    (hdir : name = "package.haus" ∨ PkgDir env.tree dir) :
    Triple env (K env root j) (openPackageFile dir name limit code owner)
      (fun r s => K env root j s ∧ (r.isSome → env.tree.childKind? dir name = some .file)) (K env root j) := by
  unfold openPackageFile
  refine Triple.bind listDir_spec fun _ => ?_
  apply Triple.bind_look
  split
  · exact Triple.pure fun s hs => ⟨hs, by simp⟩
  · rename_i heq
    refine Triple.bind (openFile_spec ?_) fun bs => Triple.pure fun s hs => ⟨hs.1, fun _ => heq⟩
    rcases hdir with rfl | h
    · exact Or.inl ⟨dir, _, rfl, hname, heq, heq⟩
    · exact Or.inl ⟨dir, name, rfl, hname, heq, h⟩
  · exact Triple.fail fun _ h => h
  · exact Triple.fail fun _ h => h

/-- A schema file is counted before it is read, and scanned after it. -/
theorem openFile_after {p : Path} {limit : Nat} {tl : Nat → Err} (hp : Allowed env.tree root p) :
    Triple env (fun s => K env root j s ∧ s.scanned < s.count) (openFile p limit tl)
      (fun _ s => K env root j s ∧ s.scanned < s.count) (K env root j) :=
  Triple.mono (Triple.and (openFile_spec hp) openFile_counted) (fun _ h => h) (fun _ _ h => ⟨h.1.1, h.2⟩) (fun _ h => h)

theorem openPackageFile_after {dir : Path} {name : String} {limit : Nat} {code : Code} {owner : String}
    (hname : name = "package.haus" ∨ name = "schema.haus" ∨ name = "package.json")
    (hdir : name = "package.haus" ∨ PkgDir env.tree dir) :
    Triple env (fun s => K env root j s ∧ s.scanned < s.count) (openPackageFile dir name limit code owner)
      (fun _ s => K env root j s ∧ s.scanned < s.count) (K env root j) :=
  Triple.mono (Triple.and (openPackageFile_spec hname hdir) openPackageFile_counted) (fun _ h => h) (fun _ _ h => ⟨h.1.1, h.2⟩) (fun _ h => h)

theorem manifestOf_spec {dir : Path} {shown : String} :
    Triple env (K env root j) (manifestOf dir shown)
      (fun r s => K env root j s ∧ (r.isSome → PkgDir env.tree dir)) (K env root j) := by
  unfold manifestOf
  apply Triple.bind_get'
  intro s₀ h₀
  split
  · rename_i m hm
    exact Triple.pure fun s hs => ⟨hs, fun _ => h₀.1.manifests dir m (lookup_mem hm)⟩
  · apply Triple.bind_cfg
    refine Triple.bind (openPackageFile_spec (Or.inl rfl) (Or.inl rfl)) fun r => ?_
    split
    · exact Triple.pure fun s hs => ⟨hs.1, by simp⟩
    · apply Triple.pre_and
      intro hpk
      have hdir : PkgDir env.tree dir := hpk rfl
      dsimp only
      split
      · refine Triple.bind_pure ?_
        refine Triple.bind_modify' ?_ (Triple.pure fun s hs => ⟨hs, fun _ => hdir⟩)
        rintro s ⟨⟨hn, ha, hm, hc, hsc, hi⟩, hl⟩
        refine ⟨⟨hn, ha, ?_, hc, hsc, hi⟩, hl⟩
        intro d m' hd
        rcases List.mem_cons.mp hd with hd | hd
        · cases hd; exact hdir
        · exact hm d m' hd
      · exact Triple.bind_throw fun _ h => h

theorem packageJsonOf_spec {dir : Path} {owner : String} (hd : PkgDir env.tree dir) :
    Triple env (K env root j) (packageJsonOf dir owner) (fun _ => K env root j) (K env root j) := by
  unfold packageJsonOf
  apply Triple.bind_get'
  intro s₀ _
  split
  · exact Triple.pure fun _ h => h
  · apply Triple.bind_cfg
    refine Triple.bind (openPackageFile_spec (Or.inr (Or.inr rfl)) (Or.inr hd)) fun r => ?_
    split
    · exact Triple.pure fun _ h => h.1
    · exact Triple.bind_modify' (fun _ h => ⟨K.congr h.1 rfl rfl rfl rfl rfl rfl rfl, h.2⟩) (Triple.pure fun _ h => h.1)

theorem candidates_spec {imp : Importer} {name : String} :
    Triple env (K env root (j + 1)) (candidates imp name) (fun _ => K env root j) (K env root j) := by
  unfold candidates
  refine Triple.bind_modify (K env root j) (fun s h => ?_) ?_
  · obtain ⟨hi, hl⟩ := h
    exact ⟨⟨hi.nodup, hi.allowed, hi.manifests, hi.count, hi.scanned, hi.imports⟩, by simp; omega⟩
  apply Triple.bind_ask
  dsimp only
  tdone

theorem K.weaken {s : St} {k : Nat} (h : K env root (j + k) s) : K env root j s :=
  ⟨h.1, by have := h.2; omega⟩

/-- A target whose files may be read: an application file is a schema file. -/
def GoodTarget (env : Env) (root : Path) : Target → Prop
  | .file p => SchemaFile env.tree root p
  | .copy _ => True

theorem checkNames_spec {P : St → Prop} {imp : Import} {types : List String} {what : String} :
    Triple env P (checkNames imp types what) (fun _ => P) P := by
  unfold checkNames; tdone

theorem decodeScan_spec {P E : St → Prop} {bytes : List UInt8} {what : String} (hE : ∀ s, P s → E s) :
    Triple env P (decodeScan bytes what) (fun _ => P) E := by
  unfold decodeScan
  split
  · exact Triple.fail hE
  · split
    · exact Triple.pure fun _ h => h
    · exact Triple.fail hE

theorem resolveImport_spec {loadFn : Target → M Loaded} {importer : Importer} {imp : Import}
    (hload : ∀ T j, GoodTarget env root T → Triple env (K env root j) (loadFn T) (fun _ => K env root j) (K env root j)) :
    Triple env (K env root (j + 1)) (resolveImport loadFn importer imp) (fun _ => K env root j) (K env root j) := by
  unfold resolveImport
  split
  · exact Triple.pure fun _ h => K.weaken h
  · refine Triple.mono (P := K env root j) ?_ (fun _ h => K.weaken h) (fun _ _ h => h) (fun _ h => h)
    split
    · tdone
    · rename_i p
      apply Triple.bind_ask
      apply Triple.bind_look
      refine Triple.bind listDirs_spec fun _ => ?_
      apply Triple.bind_look
      split
      · tdone
      rename_i real _
      apply Triple.bind_look
      split
      · tdone
      split
      · tdone
      apply Triple.bind_look
      split
      · tdone
      rename_i hkind
      refine Triple.bind (hload _ j ⟨by simpa using hkind, Or.inl (by simpa using ‹¬(!Option.any _ (List.getLast? real)) = true›)⟩) fun r => ?_
      exact Triple.bind checkNames_spec fun _ => by tdone
  · rename_i name major
    refine Triple.bind candidates_spec fun cands => ?_
    refine Triple.bind (Triple.forIn (fun _ _ => K env root j) ?_ fun _ _ h => h) fun r => by tdone
    intro c rest b _
    dsimp only
    refine Triple.bind manifestOf_spec fun m => ?_
    apply Triple.pre_and; intro _
    repeat (first
      | tstep
      | refine Triple.bind (hload (.copy _) j trivial) fun _ => ?_
      | refine Triple.bind checkNames_spec fun _ => ?_)

theorem countFile_spec {what : String} :
    Triple env (K env root j) (countFile what) (fun _ s => K env root j s ∧ s.scanned < s.count) (K env root j) := by
  unfold countFile
  apply Triple.bind_cfg
  apply Triple.bind_get
  intro s₀
  dsimp only
  split
  · exact Triple.bind_fail fun _ h => h.1
  · rename_i hle
    refine Triple.modify fun s ⟨⟨⟨hn, ha, hm, hc, hsc, hi⟩, hl⟩, e⟩ => ?_
    subst e
    exact ⟨⟨⟨hn, ha, hm, by simp; omega, by simp; omega, hi⟩, hl⟩, by simp; omega⟩

theorem noteImports_spec {k : Nat} {E : St → Prop} :
    Triple env (fun s => K env root j s ∧ s.scanned < s.count) (noteImports k) (fun _ => K env root (j + k)) E := by
  unfold noteImports
  refine Triple.modify fun s ⟨⟨⟨hn, ha, hm, hc, hsc, hi⟩, hl⟩, hlt⟩ => ?_
  refine ⟨⟨hn, ha, hm, hc, by simp; omega, ?_⟩, by simp; omega⟩
  simp only
  have h1 : s.imports ≤ s.scanned * max s.widest k :=
    Nat.le_trans hi (Nat.mul_le_mul_left _ (Nat.le_max_left _ _))
  have h2 : k ≤ max s.widest k := Nat.le_max_right _ _
  rw [Nat.succ_mul]
  omega

theorem classify_spec {c : Class} :
    Triple env (K env root j) (classify c) (fun _ => K env root j) (K env root j) := by
  unfold classify
  apply Triple.bind_get'
  intro s₀ _
  split
  · tmod; tdone
  · tdone

theorem lenientNpm_spec {dir : Path} {owner : String} (hd : PkgDir env.tree dir) :
    Triple env (K env root j) (lenientNpm dir owner) (fun _ => K env root j) (K env root j) := by
  unfold lenientNpm
  exact Triple.tryCatch (packageJsonOf_spec hd) fun _ => Triple.bind endIfRefused_spec fun _ => Triple.pure fun _ h => h

theorem copyNpm_spec {config : Config} {dir : Path} {owner : String} (hd : PkgDir env.tree dir) :
    Triple env (K env root j) (copyNpm config dir owner) (fun _ => K env root j) (K env root j) := by
  unfold copyNpm
  split
  · exact lenientNpm_spec hd
  · exact Triple.pure fun _ h => h

theorem checkVersion_spec {P : St → Prop} {config : Config} {m : Manifest} {npm : Option NpmInfo} {owner : String} :
    Triple env P (checkVersion config m npm owner) (fun _ => P) P := by
  unfold checkVersion; tdone

theorem givenVersion_spec {config : Config} {m : Manifest} {sub : Path} {shown : String} (hd : PkgDir env.tree sub) :
    Triple env (K env root j) (givenVersion config m sub shown) (fun _ => K env root j) (K env root j) := by
  unfold givenVersion
  split
  · exact Triple.bind (lenientNpm_spec hd) fun _ => checkVersion_spec
  · exact Triple.pure fun _ h => h

theorem checkNoFiles_spec {P : St → Prop} {m : Manifest} {sc : Scanned} :
    Triple env P (checkNoFiles m sc) (fun _ => P) P := by
  unfold checkNoFiles; tdone

theorem load_spec : ∀ (n : Nat) (T : Target) (j : Nat), GoodTarget env root T →
    Triple env (K env root j) (load w n T) (fun _ => K env root j) (K env root j)
  | 0, _, _, _ => by unfold load; tdone
  | n + 1, .file p, j, hT => by
    unfold load
    apply Triple.bind_get'
    intro s₀ _
    dsimp only
    split
    · tdone
    · tdone
    tmod
    apply Triple.bind_cfg
    refine Triple.bind countFile_spec fun _ => ?_
    refine Triple.bind (openFile_after (Or.inr hT)) fun bytes => ?_
    refine Triple.bind (decodeScan_spec fun _ h => h.1) fun sc => ?_
    refine Triple.bind (Triple.mono noteImports_spec (fun _ h => h)
      (fun _ _ h => by rwa [← (w.perm _).length_eq] at h) (fun _ h => h)) fun _ => ?_
    refine Triple.bind (R := fun _ => K env root j)
      (Triple.forIn (fun rest _ => K env root (j + rest.length)) ?_ fun _ _ h => h) fun _ => ?_
    · intro imp rest b _
      exact Triple.bind (Triple.mono
        (resolveImport_spec (j := j + rest.length) (importer := .app p) (fun T j hT => load_spec n T j hT))
        (fun _ h => h) (fun _ _ h => h) (fun _ h => K.weaken h))
        fun _ => Triple.pure fun _ h => h
    · tmod; tdone
  | n + 1, .copy dir, j, hT => by
    unfold load
    apply Triple.bind_get'
    intro s₀ _
    dsimp only
    split
    · tdone
    · tdone
    tmod
    apply Triple.bind_cfg
    refine Triple.bind manifestOf_spec fun m => ?_
    apply Triple.pre_and; intro hm
    split
    next =>
      have hdir : PkgDir env.tree dir := hm rfl
      repeat (first
        | with_reducible refine Triple.bind (copyNpm_spec hdir) fun _ => ?_
        | with_reducible refine Triple.bind checkVersion_spec fun _ => ?_
        | with_reducible refine Triple.bind (Triple.mono checkNoFiles_spec (fun _ h => h) (fun _ _ h => h)
            (fun _ h => K.weaken h)) fun _ => ?_
        | tstep
        | with_reducible refine (Triple.bind (openPackageFile_after (Or.inr (Or.inl rfl)) (Or.inr hdir)) fun _ => ?_)
        | with_reducible exact Triple.bind_fail fun _ h => h.1
        | with_reducible exact Triple.fail fun _ h => h.1
        | with_reducible refine Triple.bind countFile_spec fun _ => ?_
        | with_reducible refine (Triple.bind (decodeScan_spec (P := fun s => K env root j s ∧ s.scanned < s.count)
            fun _ h => h.1) fun _ => ?_)
        | with_reducible refine Triple.bind (Triple.mono noteImports_spec (fun _ h => h)
            (fun _ _ h => by rwa [← (w.perm _).length_eq] at h) (fun _ h => h)) fun _ => ?_
        | with_reducible exact Triple.bind_fail fun _ h => K.weaken h
        | with_reducible refine (Triple.bind (R := fun _ => K env root j)
            (Triple.forIn (fun rest _ => K env root (j + rest.length)) ?_ fun _ _ h => K.weaken h) fun _ => ?_)
        | (intro imp rest b _; refine (Triple.bind (Triple.mono (resolveImport_spec (j := j + rest.length)
             (importer := .pkg _ _) (fun T j hT => load_spec n T j hT))
             (fun _ h => h) (fun _ _ h => h) (fun _ h => K.weaken h)) fun _ => ?_))
        | with_reducible refine Triple.bind classify_spec fun _ => ?_
        | tmod)
    next => tdone

theorem givenPackages_spec :
    Triple env (K env root j) givenPackages (fun _ => K env root j) (K env root j) := by
  unfold givenPackages
  apply Triple.bind_cfg
  refine Triple.bind (Triple.forIn (fun _ _ => K env root j) ?_ fun _ _ h => h) fun _ => ?_
  · intro d rest b _
    repeat (first
      | with_reducible refine (Triple.bind manifestOf_spec fun _ => ?_)
      | with_reducible refine (Triple.bind (givenVersion_spec (‹Option.isSome (some _) = true → PkgDir _ _› rfl)) fun _ => ?_)
      | (apply Triple.pre_and; intro _)
      | tstep)
  · dsimp only
    refine Triple.bind (Triple.forIn (fun _ _ => K env root j) ?_ fun _ _ h => h) fun _ => ?_
    · intro d rest b _
      repeat (first
        | with_reducible refine (Triple.bind (Triple.forIn (fun _ _ => K env root j) ?_ fun _ _ h => h) fun _ => ?_)
        | (intro n rest b _)
        | with_reducible refine (Triple.bind listDir_spec fun _ => ?_)
        | with_reducible refine (Triple.bind endIfRefused_spec fun _ => ?_)
        | refine (Triple.bind (R := fun _ => K env root j) (Triple.tryCatch (R := K env root j) ?_ fun _ => ?_) fun _ => ?_)
        | with_reducible refine (Triple.bind manifestOf_spec fun _ => ?_)
        | with_reducible refine (Triple.bind (givenVersion_spec (‹Option.isSome (some _) = true → PkgDir _ _› rfl))
            fun _ => ?_)
        | (apply Triple.pre_and; intro _)
        | tstep)
    · tdone

/-- `baseOf` reads no file and changes nothing of the state. -/
theorem baseOf_spec {P : St → Prop} {real : Path} : Triple env P (baseOf root real) (fun _ => P) P := by
  unfold baseOf; tdone

/-- Comparing the entry file's package with a copy given by its directory reads only their own files. -/
theorem checkEntryCopies_spec {dir : Path} {shown : String} {m : Manifest} {gs : List Given} (hd : PkgDir env.tree dir) :
    Triple env (K env root j) (checkEntryCopies dir shown m gs) (fun _ => K env root j) (K env root j) := by
  unfold checkEntryCopies
  apply Triple.bind_cfg
  refine Triple.bind (Triple.forIn (fun _ _ => K env root j) ?_ fun _ _ h => h) fun _ => ?_
  · intro g rest b _
    dsimp only
    split
    · refine Triple.bind manifestOf_spec fun gm => ?_
      apply Triple.pre_and; intro hgm
      split
      · rename_i gm'
        have hgd : PkgDir env.tree g.dir := hgm rfl
        refine Triple.bind (Triple.mono (openPackageFile_spec (Or.inr (Or.inl rfl)) (Or.inr hd))
          (fun _ h => h) (fun _ _ h => h.1) (fun _ h => h)) fun _ => ?_
        refine Triple.bind (Triple.mono (openPackageFile_spec (Or.inr (Or.inl rfl)) (Or.inr hgd))
          (fun _ h => h) (fun _ _ h => h.1) (fun _ h => h)) fun _ => ?_
        tdone
      · tdone
    · tdone
  · tdone

/-- The first target reads only a package's own files, and is the entry file or a package's copy. -/
theorem entryTarget_spec {real base : Path} {gs : List Given} :
    Triple env (K env root j) (entryTarget real base gs)
      (fun r s => K env root j s ∧ (r.1 = .file real ∨ ∃ d, r.1 = .copy d)) (K env root j) := by
  unfold entryTarget
  refine Triple.bind listDirs_spec fun _ => ?_
  apply Triple.bind_look
  split
  · exact Triple.pure fun _ h => ⟨h, Or.inl rfl⟩
  · rename_i dir _
    dsimp only
    refine Triple.bind manifestOf_spec fun mo => ?_
    apply Triple.pre_and; intro hmo
    split
    · exact Triple.bind (checkEntryCopies_spec (hmo rfl)) fun _ => Triple.pure fun _ h => ⟨h, Or.inr ⟨dir, rfl⟩⟩
    · tdone

theorem main_spec : Triple env (K env root 0) (main root w) (fun _ => K env root 0) (K env root 0) := by
  unfold main
  refine Triple.bind givenPackages_spec fun r => ?_
  dsimp only
  refine Triple.withReader ?_
  apply Triple.bind_look
  split
  · rename_i real hreal
    apply Triple.bind_pure
    apply Triple.bind_look
    split
    · tdone
    · rename_i hkind
      refine Triple.bind baseOf_spec fun base => ?_
      refine Triple.bind entryTarget_spec fun entry => Triple.pre_and fun he => ?_
      apply Triple.bind_cfg
      have hT : GoodTarget { env with given := entry.2, base } root entry.1 := by
        rcases he with he | ⟨d, he⟩ <;> rw [he]
        · exact ⟨by simpa using hkind, Or.inr hreal⟩
        · trivial
      exact Triple.bind (Triple.withReader (load_spec _ _ 0 hT)) fun _ => Triple.pure fun _ h => h
  · intro s hs
    rw [go_bind]
    exact hs

end

/-! ## A whole run -/

/-- A whole run: its result and its last state. -/
def runIn (t : Tree) (c : Config) (root : Path) (w : Walk := .file) : Except Err Unit × St :=
  go (main root w) { tree := t, config := c } {}

theorem resolveIn_runIn (t : Tree) (c : Config) (root : Path) : resolveIn t c root = Outcome.of (runIn t c root) := rfl

theorem runIn_K (t : Tree) (c : Config) (root : Path) : K { tree := t, config := c } root 0 (runIn t c root).2 :=
  Triple.final main_spec ⟨⟨List.nodup_nil, by simp, by simp, Nat.zero_le _, Nat.le_refl _, Nat.le_refl _⟩, Nat.le_refl _⟩

theorem runIn_inv (t : Tree) (c : Config) (root : Path) : Inv t c root (runIn t c root).2 := (runIn_K t c root).1

/-- **Each file is read at most once** (R4, §13.3 "Files and limits"): the files a run opens are distinct. -/
theorem reads_nodup (t : Tree) (c : Config) (root : Path) : (resolveIn t c root).reads.Nodup :=
  (runIn_inv t c root).nodup

/--
**The read set** (R7, P1): every file a run opens is a package's own file
(its `package.haus`, `schema.haus` or `package.json`, a regular file directly
in a directory with a `package.haus`, never through a link), or a schema file
(a regular file whose real path ends in `.schema.haus`, or the root).
-/
theorem reads_allowed (t : Tree) (c : Config) (root : Path) : ∀ p ∈ (resolveIn t c root).reads, Allowed t root p :=
  (runIn_inv t c root).allowed

/-- At most 256 schema files (by default) are loaded, the root included (R4, §13.3): `countFile` fails first. -/
theorem count_le (t : Tree) (c : Config) (root : Path) : (runIn t c root).2.count ≤ c.limits.files :=
  (runIn_inv t c root).count

/--
**Bounded lookups** (R4, P3): the searches for a package (`candidates`) are
at most the imports of the schema files loaded, so at most the number of
files loaded times the most imports in one file.
-/
theorem lookups_le (t : Tree) (c : Config) (root : Path) :
    (runIn t c root).2.lookups ≤ (runIn t c root).2.imports ∧
    (runIn t c root).2.imports ≤ (runIn t c root).2.count * (runIn t c root).2.widest := by
  obtain ⟨⟨_, _, _, _, hsc, hi⟩, hl⟩ := runIn_K t c root
  exact ⟨by omega, Nat.le_trans hi (Nat.mul_le_mul_right _ hsc)⟩

theorem lookups_le_files (t : Tree) (c : Config) (root : Path) :
    (runIn t c root).2.lookups ≤ c.limits.files * (runIn t c root).2.widest := by
  have ⟨h1, h2⟩ := lookups_le t c root
  exact Nat.le_trans h1 (Nat.le_trans h2 (Nat.mul_le_mul_right _ (count_le t c root)))

theorem kindAt_file_mem {t : Tree} {p : Path} (h : t.kindAt? p = some .file) : p ∈ t.entries.map (·.1) := by
  unfold Tree.kindAt? Tree.at? at h
  rcases hp : p.getLast? with _ | n
  · simp [hp, Entry.kind] at h
  · simp only [hp] at h
    unfold Tree.child? at h
    split at h
    · unfold Tree.get? at h
      split at h
      · simp [Entry.kind] at h
      · obtain ⟨e, he, -⟩ := Option.map_eq_some_iff.mp h
        obtain ⟨⟨q, e'⟩, hq, rfl⟩ := Option.map_eq_some_iff.mp he
        have hq' := List.find?_some hq
        have hmem := List.mem_of_find?_eq_some hq
        simp only [beq_iff_eq] at hq'
        have hpd : p.dropLast ++ [n] = p := by
          have hne : p ≠ [] := by rintro rfl; simp at hp
          rw [List.getLast?_eq_some_getLast hne] at hp
          cases hp
          exact List.dropLast_concat_getLast hne
        exact List.mem_map.mpr ⟨_, hmem, by rw [hq', hpd]⟩
    · simp at h

theorem Allowed.file {t : Tree} {root p : Path} (h : Allowed t root p) : t.kindAt? p = some .file := by
  rcases h with ⟨dir, name, rfl, -, hk, -⟩ | ⟨hk, -⟩
  · simpa [Tree.kindAt?, Tree.at?, Tree.childKind?] using hk
  · exact hk

/-- A run opens at most as many files as the tree has entries (R4). -/
theorem reads_length_le (t : Tree) (c : Config) (root : Path) :
    (resolveIn t c root).reads.length ≤ t.entries.length := by
  have := (reads_nodup t c root).length_le_of_subset (l₂ := t.entries.map (·.1))
    fun p hp => kindAt_file_mem (reads_allowed t c root p hp).file
  simpa using this

end Haus.Packages
