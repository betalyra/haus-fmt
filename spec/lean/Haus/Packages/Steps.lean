import Haus.Packages.Isolation

/-!
# The resolver's steps as functions of the tree (a step of R3)

Every step of the resolver but `load`, `classify` and `countFile` returns a
value that depends only on the tree and the run's settings without the walk
order (`View`), whatever state it starts from, as long as its caches tell
the truth (`Tr`): `Pure env x v`, `x` returns `a` only when `v = some a`,
and fails only when `v = none` or a limit of all the build's files together
ends the run (`St.refused`; `Haus.Packages.Together` says when), keeping the
caches truthful and leaving the files, copies, classes, count and the
targets finished (`Core`) alone.
The caches (`St.manifests`, `St.npm`) hold what reading the file again
would give, so a hit and a miss return the same.

So two runs that walk the imports in different orders see the same at each
step, which is what the proofs of R3 (`Haus.Packages.Walk`) build on.
-/

namespace Haus.Packages

/-- The run's settings without the walk order: all that the steps other than `load` see. -/
structure View where
  tree : Tree
  limits : Limits
  checkVersions : Bool
  given : List Given
  broken : List String
  base : Path

def Env.view (e : Env) : View :=
  ⟨e.tree, e.config.limits, e.config.checkVersions, e.given, e.broken, e.base⟩

section
variable (e : Env)
theorem Env.view_tree : e.view.tree = e.tree := rfl
theorem Env.view_limits : e.view.limits = e.config.limits := rfl
theorem Env.view_checkVersions : e.view.checkVersions = e.config.checkVersions := rfl
theorem Env.view_given : e.view.given = e.given := rfl
theorem Env.view_broken : e.view.broken = e.broken := rfl
theorem Env.view_base : e.view.base = e.base := rfl
end

/-- Rewrites the parts of `env.view` to those of `env`. -/
macro "view" : tactic => `(tactic| simp only [Env.view_tree, Env.view_limits,
  Env.view_checkVersions, Env.view_given, Env.view_broken, Env.view_base])

/-! ## The values -/

/-- What `openFile p limit` reads: the bytes of a regular file within the limit. -/
def fileBytes (t : Tree) (p : Path) (limit : Nat) : Option (List UInt8) :=
  match t.at? p with
  | some (.file bs) => if bs.length > limit then none else some bs
  | _ => none

/-- What `openPackageFile dir name limit` gives: `some none` if there is no such entry. -/
def pkgFile (t : Tree) (dir : Path) (name : String) (limit : Nat) : Option (Option (List UInt8)) :=
  match t.childKind? dir name with
  | none => some none
  | some .file => (fileBytes t (dir ++ [name]) limit).map some
  | some _ => none

def parseManifest? (bytes : List UInt8) : Option Manifest :=
  match parseManifest bytes "" with
  | .ok m => some m
  | .error _ => none

/-- What `manifestOf dir` gives. -/
def manifestV (V : View) (dir : Path) : Option (Option Manifest) :=
  (pkgFile V.tree dir "package.haus" V.limits.manifest).bind fun
    | none => some none
    | some bytes => (parseManifest? bytes).map some

/-- What `packageJsonOf dir` gives. -/
def packageJsonV (V : View) (dir : Path) : Option (Option NpmInfo) :=
  (pkgFile V.tree dir "package.json" V.limits.packageJson).map fun
    | none => none
    | some bytes => parseNpm bytes

/-- What `lenientNpm dir` gives: a `package.json` that can't be read gives no version. -/
def lenientNpmV (V : View) (dir : Path) : Option NpmInfo := (packageJsonV V dir).getD none

/-- What `candidates importer name` gives. -/
def candV (V : View) (name : String) : Option (List (Path × String)) :=
  let byDir := V.given.filter fun g => g.byDir && g.name == name
  if (!byDir.isEmpty) = true then some (byDir.map fun g => (g.dir, g.shown)) else
  let inFolders := (V.given.filter fun g => !g.byDir && g.name == name).map fun g => (g.dir, g.shown)
  if inFolders.isEmpty = true then none else some inFolders

/-- What `decodeScan bytes` gives. -/
def decodeV (bytes : List UInt8) : Option Scanned :=
  (utf8 bytes).bind fun t =>
    match scan t with
    | .ok s => some s
    | .error _ => none

/-- Whether `checkNames imp types` passes. -/
def namesOk (imp : Import) (types : List String) : Prop := ∀ n ∈ imp.names, n ∈ types

instance (imp : Import) (types : List String) : Decidable (namesOk imp types) :=
  inferInstanceAs (Decidable (∀ n ∈ imp.names, n ∈ types))

/-! ## Truthful caches, and the core of a state -/

/-- The caches hold what reading the file again would give. -/
structure Tr (V : View) (s : St) : Prop where
  manifests : ∀ d m, (d, m) ∈ s.manifests → manifestV V d = some (some m)
  npm : ∀ p r, (p, r) ∈ s.npm → ∃ bs, fileBytes V.tree p V.limits.packageJson = some bs ∧ parseNpm bs = r

/-- What the steps other than `load`, `classify` and `countFile` leave alone. -/
structure Core where
  files : List (Path × Option (List String))
  copies : List (Path × Loading)
  classes : Classes
  count : Nat
  finished : List Target

def St.core (s : St) : Core := ⟨s.files, s.copies, s.classes, s.count, s.finished⟩

theorem Tr.empty {V : View} : Tr V ({} : St) := ⟨by simp, by simp⟩

/-- A state with truthful caches and the core `κ`. -/
abbrev At (env : Env) (κ : Core) (s : St) : Prop := Tr env.view s ∧ s.core = κ

/--
`x` returns `a` only when `v = some a`, and fails only when `v = none` or the
build is over a limit of all its files together (`St.refused`), from every
state with truthful caches, keeping them truthful and the core of the state
as it was (also when it fails).
-/
def Pure {α} (env : Env) (x : M α) (v : Option α) : Prop :=
  ∀ κ, Triple env (At env κ) x (fun r s => At env κ s ∧ v = some r) (fun s => At env κ s ∧ (v = none ∨ s.refused.isSome))

namespace Pure
variable {α β γ δ : Type} {env : Env}

theorem ret {a : α} : Pure env (Pure.pure a : M α) (some a) := fun _ => Triple.pure fun _ h => ⟨h, rfl⟩

/-- A step that ends the build only where its value says so is one that may also end it over a limit. -/
theorem of_exact {x : M α} {v : Option α}
    (h : ∀ κ, Triple env (At env κ) x (fun r s => At env κ s ∧ v = some r) (fun s => At env κ s ∧ v = none)) : Pure env x v :=
  fun κ => Triple.mono (h κ) (fun _ h => h) (fun _ _ h => h) (fun _ h => ⟨h.1, Or.inl h.2⟩)

theorem bind {x : M α} {f : α → M β} {v : Option α} {w : α → Option β}
    (hx : Pure env x v) (hf : ∀ a, v = some a → Pure env (f a) (w a)) : Pure env (x >>= f) (v.bind w) := by
  intro κ s hs
  rw [go_bind]
  have := hx κ s hs
  revert this
  rcases go x env s with ⟨r, s'⟩
  cases r with
  | error e => exact fun ⟨h1, h2⟩ => ⟨h1, h2.imp (fun h2 => by rw [h2]; rfl) id⟩
  | ok a => intro ⟨h1, h2⟩; subst h2; exact hf a rfl κ s' h1

theorem ite {c : Prop} [Decidable c] {x y : M α} {v : Option α} (h1 : c → Pure env x v) (h2 : ¬c → Pure env y v) :
    Pure env (if c then x else y) v := by
  split
  · exact h1 ‹_›
  · exact h2 ‹_›

theorem ite2 {c : Prop} [Decidable c] {x y : M α} {v w : Option α} (h1 : c → Pure env x v)
    (h2 : ¬c → Pure env y w) : Pure env (if c then x else y) (if c then v else w) := by
  split
  · exact h1 ‹_›
  · exact h2 ‹_›

theorem ite2bind {c : Prop} [Decidable c] {x y : M α} {v w : Option β} {f : β → Option α}
    (h1 : c → Pure env x (v.bind f)) (h2 : ¬c → Pure env y (w.bind f)) :
    Pure env (if c then x else y) ((if c then v else w).bind f) := by
  split
  · exact h1 ‹_›
  · exact h2 ‹_›

theorem congr {x : M α} {v w : Option α} (h : Pure env x v) (e : v = w) : Pure env x w := e ▸ h

theorem fail {c : Code} {m : String} : Pure env (Haus.Packages.fail c m : M α) none :=
  fun _ => Triple.fail fun _ h => ⟨h, Or.inl rfl⟩

theorem throw {e : Err} : Pure env (MonadExcept.throw e : M α) none := fun _ => Triple.throw fun _ h => ⟨h, Or.inl rfl⟩

theorem bind_look {g : Tree → δ} {f : δ → M β} {w : Option β} (h : Pure env (f (g env.tree)) w) :
    Pure env (look g >>= f) w := fun κ => Triple.bind_look (h κ)

theorem bind_cfg {f : Config → M β} {w : Option β} (h : Pure env (f env.config) w) : Pure env (cfg >>= f) w :=
  fun κ => Triple.bind_cfg (h κ)

theorem bind_ask {g : Env → δ} {f : δ → M β} {w : Option β} (h : Pure env (f (g env)) w) :
    Pure env (ask g >>= f) w := fun κ => Triple.bind_ask (h κ)

theorem bind_get {f : St → M β} {w : Option β} (h : ∀ s, Tr env.view s → Pure env (f s) w) :
    Pure env (get >>= f) w := by
  intro κ s hs; rw [go_bind]; exact h s hs.1 κ s hs

theorem bind_modify {g : St → St} {f : Unit → M β} {w : Option β}
    (hg : ∀ s, Tr env.view s → Tr env.view (g s) ∧ (g s).core = s.core) (h : Pure env (f ()) w) :
    Pure env (modify g >>= f) w := by
  intro κ s hs; rw [go_bind]
  obtain ⟨h1, h2⟩ := hg s hs.1
  exact h κ (g s) ⟨h1, h2.trans hs.2⟩

theorem bind_pure {a : α} {f : α → M β} {w : Option β} (h : Pure env (f a) w) : Pure env (Pure.pure a >>= f) w := by
  intro κ s hs; rw [go_bind]; exact h κ s hs

theorem bind_throw' {e : Err} {f : α → M β} : Pure env (MonadExcept.throw e >>= f) none := by
  intro κ s hs; rw [go_bind]; exact ⟨hs, Or.inl rfl⟩

theorem bind_fail {c : Code} {m : String} {f : α → M β} : Pure env (Haus.Packages.fail c m >>= f) none := by
  intro κ s hs; rw [go_bind]; exact ⟨hs, Or.inl rfl⟩

/-- `x`, with its error replaced by `d`, unless the build is over a limit. -/
theorem tryCatch_pure {x : M α} {v : Option α} {d : α} (hx : Pure env x v) :
    Pure env (tryCatch x fun e => do endIfRefused e; (Pure.pure d : M α)) (some (v.getD d)) := fun κ =>
  Triple.tryCatch (Triple.mono (hx κ) (fun _ h => h) (fun _ _ h => ⟨h.1, by rw [h.2]; rfl⟩) (fun _ h => h))
    fun _ => Triple.bind (Triple.mono Triple.endIfRefused (fun _ h => h) (fun _ _ h => h) (fun _ h => ⟨h.1.1, Or.inr h.2⟩)) fun _ => Triple.pure fun _ h => ⟨h.1.1, by rw [h.1.2.resolve_right h.2]; rfl⟩
/-- A pure step in a proof about a predicate of the core. -/
theorem triple {x : M α} {v : Option α} {I : Core → Prop} (h : Pure env x v) :
    Triple env (fun s => Tr env.view s ∧ I s.core) x (fun r s => (Tr env.view s ∧ I s.core) ∧ v = some r)
      (fun s => (Tr env.view s ∧ I s.core) ∧ (v = none ∨ s.refused.isSome)) := by
  intro s hs
  have := h s.core s ⟨hs.1, rfl⟩
  revert this
  rcases go x env s with ⟨r, s'⟩
  cases r with
  | error e => intro ⟨⟨h1, h2⟩, h3⟩; exact ⟨⟨h1, h2 ▸ hs.2⟩, h3⟩
  | ok a => intro ⟨⟨h1, h2⟩, h3⟩; exact ⟨⟨h1, h2 ▸ hs.2⟩, h3⟩

end Pure

/-! ## Each step -/

section
variable {env : Env}

theorem Tree.at?_append (t : Tree) (d : Path) (n : String) : t.at? (d ++ [n]) = t.child? d n := by
  simp [Tree.at?]

theorem Pure.openSized {p : Path} {limit : Nat} {tl : Nat → Err} :
    Pure env (openSized p limit tl) (fileBytes env.tree p limit) := by
  refine Pure.of_exact fun κ => ?_
  unfold Haus.Packages.openSized
  apply Triple.bind_read
  split
  · rename_i bs heq
    have hv : fileBytes env.tree p limit = if bs.length > limit then none else some bs := by simp [fileBytes, heq]
    rw [hv]
    apply Triple.bind_get'
    intro s₀ _
    have last : Triple env (fun s => Tr env.view s ∧ s.core = κ)
        (if bs.length > limit then (MonadExcept.throw (tl bs.length) : M Unit) >>= fun _ => pure bs else pure bs)
        (fun r s => (Tr env.view s ∧ s.core = κ) ∧ (if bs.length > limit then none else some bs) = some r)
        (fun s => (Tr env.view s ∧ s.core = κ) ∧ (if bs.length > limit then none else some bs) = none) := by
      split
      · rename_i hgt
        exact Triple.bind_throw fun _ h => ⟨h, by simp⟩
      · rename_i hgt
        exact Triple.pure fun _ h => ⟨h, by simp⟩
    dsimp only
    split
    · exact Triple.bind_modify _ (fun s h => ⟨⟨h.1.manifests, h.1.npm⟩, h.2⟩) last
    · exact last
  · rename_i hne
    exact Triple.fail fun _ hs => ⟨hs, by
      unfold fileBytes; split
      · rename_i bs h; exact absurd h (hne bs)
      · rfl⟩

/-- Counting ends only a build that is over a limit of all its files together. -/
theorem Pure.count {i : Counted} {n : Nat} : Pure env (count i n) (some ()) := by
  intro κ
  unfold Haus.Packages.count
  apply Triple.bind_get'
  intro s₀ _
  split
  · exact Triple.pure fun _ h => ⟨h, rfl⟩
  · apply Triple.bind_cfg
    dsimp only
    split
    · exact Triple.bind_modify (fun s => At env κ s ∧ s.refused.isSome) (fun _ h => ⟨⟨⟨h.1.manifests, h.1.npm⟩, h.2⟩, rfl⟩)
        (Triple.fail fun _ h => ⟨h.1, Or.inr h.2⟩)
    · exact Triple.modify fun _ h => ⟨⟨⟨h.1.manifests, h.1.npm⟩, h.2⟩, rfl⟩

theorem Pure.listDir {d : Path} : Pure env (listDir d) (some ()) := by
  unfold Haus.Packages.listDir
  exact Pure.bind_look (Pure.bind_cfg Pure.count)

theorem Pure.listDirs : ∀ {ds : List Path}, Pure env (listDirs ds) (some ())
  | [] => Pure.ret
  | _ :: _ => Pure.bind Pure.listDir fun _ _ => Pure.listDirs

theorem Pure.openFile {p : Path} {limit : Nat} {tl : Nat → Err} :
    Pure env (openFile p limit tl) (fileBytes env.tree p limit) := by
  unfold Haus.Packages.openFile
  refine Pure.congr (Pure.bind Pure.openSized fun _ _ => Pure.bind_cfg (Pure.bind Pure.count fun _ _ => Pure.ret)) ?_
  cases fileBytes env.tree p limit <;> rfl

theorem Pure.openPackageFile {dir : Path} {name : String} {limit : Nat} {code : Code} {owner : String} :
    Pure env (openPackageFile dir name limit code owner) (pkgFile env.tree dir name limit) := by
  unfold Haus.Packages.openPackageFile pkgFile
  refine Pure.bind (v := some ()) (w := fun _ => _) Pure.listDir fun _ _ => ?_
  apply Pure.bind_look
  rcases h : env.tree.childKind? dir name with _ | ⟨_ | _ | _ | _⟩ <;> dsimp only <;> first
    | exact Pure.ret
    | exact Pure.fail
    | exact Pure.congr (Pure.bind Pure.openFile fun _ _ => Pure.ret) (by cases fileBytes env.tree (dir ++ [name]) limit <;> rfl)

theorem parseManifest?_eq (bytes : List UInt8) (owner : String) :
    parseManifest? bytes = match parseManifest bytes owner with
      | .ok m => some m
      | .error _ => none := by
  unfold parseManifest? parseManifest
  rcases utf8 bytes with _ | t
  · rfl
  try dsimp only
  rcases Parser.parse {} t with e | vs
  · rfl
  try dsimp only
  rcases vs with _ | ⟨v, _ | ⟨w, rest⟩⟩
  · rfl
  · cases v <;> try rfl
    rename_i fs
    try dsimp only
    generalize List.lookup "name" fs = a
    generalize List.lookup "version" fs = b
    rcases a with _ | x <;> rcases b with _ | y <;> try rfl
    · cases x <;> rfl
    · cases x <;> cases y <;> try rfl
      rename_i n v
      by_cases h1 : isPackageName n <;> by_cases h3 : reservedName n <;> by_cases h2 : isSemver v <;> simp [h1, h2, h3]
  · cases v <;> rfl

theorem Pure.manifestOf {dir : Path} {shown : String} : Pure env (manifestOf dir shown) (manifestV env.view dir) := by
  unfold Haus.Packages.manifestOf
  apply Pure.bind_get
  intro s htr
  split
  · rename_i m hm
    exact Pure.congr Pure.ret (htr.manifests dir m (lookup_mem hm)).symm
  · apply Pure.bind_cfg
    unfold manifestV
    refine Pure.bind Pure.openPackageFile fun r hr => ?_
    cases r with
    | none => exact Pure.ret
    | some bytes =>
      dsimp only
      rw [parseManifest?_eq bytes shown]
      cases hpm : parseManifest bytes shown with
      | error e => exact Pure.bind_throw' 
      | ok m =>
        refine Pure.bind_pure (Pure.bind_modify (fun s h => ⟨⟨fun d m' hd => ?_, h.npm⟩, rfl⟩) Pure.ret)
        rcases List.mem_cons.mp hd with e | hd
        · cases e
          simp [manifestV, hr, parseManifest?_eq bytes shown, hpm]
        · exact h.manifests d m' hd

theorem pkgFile_of_fileBytes {t : Tree} {d : Path} {n : String} {limit : Nat} {bs : List UInt8}
    (h : fileBytes t (d ++ [n]) limit = some bs) : pkgFile t d n limit = some (some bs) := by
  unfold fileBytes at h
  rw [Tree.at?_append] at h
  unfold pkgFile Tree.childKind?
  split at h
  · rename_i bs' he
    rw [he]
    simp only [Option.map_some, Entry.kind]
    unfold fileBytes
    rw [Tree.at?_append, he]
    simp only at h ⊢
    rw [h]; rfl
  · simp at h

theorem Pure.packageJsonOf {dir : Path} {owner : String} :
    Pure env (packageJsonOf dir owner) (packageJsonV env.view dir) := by
  unfold Haus.Packages.packageJsonOf
  apply Pure.bind_get
  intro s htr
  split
  · rename_i r hr
    obtain ⟨bs, hb, hp⟩ := htr.npm _ r (lookup_mem hr)
    refine Pure.congr Pure.ret ?_
    unfold packageJsonV
    rw [pkgFile_of_fileBytes hb]
    simp [hp]
  · apply Pure.bind_cfg
    unfold packageJsonV
    rw [Option.map_eq_bind]
    refine Pure.bind Pure.openPackageFile fun r hr => ?_
    cases r with
    | none => exact Pure.ret
    | some bytes =>
      dsimp only
      refine Pure.bind_modify (fun s h => ⟨⟨h.manifests, fun p r hp => ?_⟩, rfl⟩) Pure.ret
      rcases List.mem_cons.mp hp with e | hp
      · cases e
        refine ⟨bytes, ?_, rfl⟩
        unfold pkgFile at hr
        unfold fileBytes Tree.childKind? at *
        rw [Tree.at?_append]
        split at hr
        · simp at hr
        · rename_i hk
          simp only [Option.map_eq_some_iff] at hk
          obtain ⟨e, he, _⟩ := hk
          rw [he]
          rw [Tree.at?_append, he] at hr
          revert hr
          cases e <;> simp_all
          intro h1 h2; subst h2; exact h1
        · simp at hr
      · exact h.npm p r hp

theorem Pure.lenientNpm {dir : Path} {owner : String} :
    Pure env (lenientNpm dir owner) (some (lenientNpmV env.view dir)) := by
  unfold Haus.Packages.lenientNpm lenientNpmV
  exact Pure.tryCatch_pure Pure.packageJsonOf

theorem Pure.decodeScan {bytes : List UInt8} {what : String} : Pure env (decodeScan bytes what) (decodeV bytes) := by
  unfold Haus.Packages.decodeScan decodeV
  split <;> rename_i h <;> rw [h]
  · exact Pure.fail
  · rename_i t
    show Pure env _ (match scan t with | .ok s => some s | .error _ => none)
    split <;> rename_i h <;> rw [h]
    · exact Pure.ret
    · exact Pure.fail

theorem Pure.checkNames {imp : Import} {types : List String} {what : String} :
    Pure env (checkNames imp types what) (if namesOk imp types then some () else none) := by
  unfold Haus.Packages.checkNames
  split
  · rename_i n hn
    have : ¬ namesOk imp types := fun h => by
      have := List.find?_some hn
      simp only [decide_eq_true_eq] at this
      exact this (h n (List.mem_of_find?_eq_some hn))
    rw [ite_eq_right_of_eq_false _ _ (eq_false this)]
    exact Pure.fail
  · rename_i hn
    have : namesOk imp types := fun n h => by
      have := List.find?_eq_none.mp (by
        cases e : imp.names.find? (· ∉ types) with
        | none => rfl
        | some x => exact absurd e (hn x)) n h
      simpa using this
    rw [ite_eq_left_of_eq_true _ _ (eq_true this)]
    exact Pure.ret

theorem Pure.noteImports {k : Nat} : Pure env (noteImports k) (some ()) :=
  fun _ => Triple.modify fun _ h => ⟨⟨⟨h.1.manifests, h.1.npm⟩, h.2⟩, rfl⟩

theorem if_pos' {c : Prop} {inst : Decidable c} (h : c) {α : Sort _} {a b : α} : @ite α c inst a b = a := by
  cases inst
  · contradiction
  · rfl
theorem if_neg' {c : Prop} {inst : Decidable c} (h : ¬c) {α : Sort _} {a b : α} : @ite α c inst a b = b := by
  cases inst
  · rfl
  · contradiction

theorem Pure.candidates {imp : Importer} {name : String} :
    Pure env (candidates imp name) (candV env.view name) := by
  unfold Haus.Packages.candidates candV
  refine Pure.bind_modify (fun s h => ⟨⟨h.manifests, h.npm⟩, rfl⟩) ?_
  apply Pure.bind_ask
  dsimp only
  view
  refine Pure.ite2 (fun _ => Pure.ret) (fun _ => ?_)
  refine Pure.ite2 (fun _ => Pure.bind_ask Pure.bind_fail) (fun _ => Pure.ret)

end

end Haus.Packages
